class_name Genome
extends RefCounted

## A creature recipe: a small tree of parts. Part 0 is the core; every other
## part hangs off an earlier one, which keeps the structure acyclic and makes
## mutation trivially safe.
##
## Gene fields:
##   type    part type id (GameConst.*)
##   len     length along the part's own +x axis (diameter for round parts)
##   thick   thickness across it
##   parent  index of the part it is pinned to (-1 for the core)
##   ang     attachment direction in creature space, 0 = towards the enemy
##   rot     extra rotation of the part relative to that direction
##   amp     motor amplitude 0..1
##   freq    motor frequency in Hz
##   phase   motor phase offset

const MAX_PARTS := 14  # hard ceiling; GameConfig.max_parts is the live limit

var parts: Array[Dictionary] = []
var _cost_cache: float = -1.0
var _feat_cache: PackedFloat32Array = PackedFloat32Array()
var _mass_cache: float = -1.0


static func _clampf_gene(v: float, lo: float, hi: float) -> float:
	return clampf(v, lo, hi)


## Where a fresh part tends to get bolted on. This is a manufacturing prior,
## not a constraint — mutation can rotate anything anywhere afterwards. It just
## means generation zero contains a few things that can actually walk, which
## gives the search a gradient to climb instead of a flat wall of dead sculpture.
static func _prior_angle(rng: RandomNumberGenerator, ptype: int) -> float:
	match ptype:
		GameConst.WHEEL, GameConst.TREAD, GameConst.LEG, GameConst.HOPPER, \
		GameConst.ANCHOR, GameConst.BALLAST:
			return rng.randfn(PI * 0.5, 0.7)          # downward (+y is down)
		GameConst.CRAWLER:
			# shoves along its own axis, so it has to lean back to push forward
			return rng.randfn(PI * 0.72, 0.4)
		GameConst.SPIKE, GameConst.BLADE, GameConst.SPEAR, GameConst.RAM, \
		GameConst.JET, GameConst.MORTAR, GameConst.BOLTER, GameConst.HARPOON, \
		GameConst.HOOK, GameConst.BULWARK:
			return rng.randfn(0.0, 0.9)               # forward
		GameConst.BLADDER, GameConst.ROTOR, GameConst.MAST:
			return rng.randfn(-PI * 0.5, 0.6)         # upward
		GameConst.WING:
			# out to the side, so a flap sweeps through air rather than ground
			return (rng.randfn(0.0, 0.5) if rng.randf() < 0.5 else rng.randfn(PI, 0.5))
		_:
			return rng.randf_range(-PI, PI)


static func _make_gene(rng: RandomNumberGenerator, ptype: int, parent: int) -> Dictionary:
	var d: Dictionary = GameConst.PART_DEFS[ptype]
	return {
		"type": ptype,
		"len": rng.randf_range(d["lmin"], d["lmax"]),
		"thick": rng.randf_range(d["tmin"], d["tmax"]),
		"parent": parent,
		"ang": _prior_angle(rng, ptype),
		"rot": rng.randf_range(-0.9, 0.9),
		"dist": rng.randf_range(0.75, 1.05),
		"amp": rng.randf_range(0.35, 1.0),
		"freq": rng.randf_range(0.5, 3.2),
		"phase": rng.randf_range(0.0, TAU),
	}


## A known-strong hand-built design: two driven wheels, a spike on the nose and
## a thruster. Used as the fixed opponent in the benchmark and as a reference
## point in the test suite, so both measure progress against the same yardstick.
static func reference_rusher() -> Genome:
	var g := Genome.new()
	var mk := func(t: int, l: float, th: float, p: int, a: float, r: float) -> Dictionary:
		return {"type": t, "len": l, "thick": th, "parent": p, "ang": a,
			"rot": r, "dist": 1.0, "amp": 1.0, "freq": 1.5, "phase": 0.0}
	g.parts.append(mk.call(GameConst.CORE, 44.0, 26.0, -1, 0.0, 0.0))
	g.parts.append(mk.call(GameConst.WHEEL, 40.0, 8.0, 0, 2.36, 0.0))
	g.parts.append(mk.call(GameConst.WHEEL, 40.0, 8.0, 0, 0.785, 0.0))
	g.parts.append(mk.call(GameConst.SPIKE, 40.0, 10.0, 0, 0.0, 0.0))
	g.parts.append(mk.call(GameConst.JET, 34.0, 20.0, 0, 0.35, 0.0))
	g.sanitize()
	return g


static func random_new(rng: RandomNumberGenerator) -> Genome:
	var g := Genome.new()
	g.parts.append(_make_gene(rng, GameConst.CORE, -1))
	var extra := rng.randi_range(2, 4)
	for i in extra:
		var t := rng.randi_range(1, GameConst.N_PART_TYPES - 1)
		var parent := rng.randi_range(0, g.parts.size() - 1)
		g.parts.append(_make_gene(rng, t, parent))
	g.sanitize()
	return g


func clone() -> Genome:
	var g := Genome.new()
	for p in parts:
		g.parts.append(p.duplicate())
	return g


## Force every gene back into the legal envelope for its type.
## Any structural edit invalidates the derived caches.
func _invalidate() -> void:
	_cost_cache = -1.0
	_mass_cache = -1.0
	_feat_cache = PackedFloat32Array()


func sanitize() -> void:
	_invalidate()
	if parts.is_empty():
		parts.append({
			"type": GameConst.CORE, "len": 34.0, "thick": 30.0, "parent": -1,
			"ang": 0.0, "rot": 0.0, "dist": 1.0, "amp": 0.0, "freq": 1.0, "phase": 0.0,
		})
	parts[0]["type"] = GameConst.CORE
	parts[0]["parent"] = -1
	for i in range(parts.size()):
		var p: Dictionary = parts[i]
		p["type"] = clampi(int(p["type"]), 0, GameConst.N_PART_TYPES - 1)
		if i > 0 and p["type"] == GameConst.CORE:
			p["type"] = GameConst.BRACE
		var d: Dictionary = GameConst.PART_DEFS[p["type"]]
		p["len"] = _clampf_gene(p["len"], d["lmin"], d["lmax"])
		p["thick"] = _clampf_gene(p["thick"], d["tmin"], d["tmax"])
		if i > 0:
			p["parent"] = clampi(int(p["parent"]), 0, i - 1)
		p["ang"] = wrapf(p["ang"], -PI, PI)
		p["rot"] = wrapf(p["rot"], -PI, PI)
		p["dist"] = _clampf_gene(p["dist"], 0.55, 1.15)
		p["amp"] = _clampf_gene(p["amp"], 0.0, 1.0)
		p["freq"] = _clampf_gene(p["freq"], 0.15, 4.0)
		p["phase"] = wrapf(p["phase"], 0.0, TAU)


func cost() -> float:
	if _cost_cache >= 0.0:
		return _cost_cache
	var c := 0.0
	for p in parts:
		c += GameConst.part_cost(p)
	_cost_cache = c
	return c


func total_mass() -> float:
	if _mass_cache >= 0.0:
		return _mass_cache
	var m := 0.0
	for p in parts:
		var d: Dictionary = GameConst.PART_DEFS[p["type"]]
		m += float(d["density"]) * GameConst.part_area(p) / 1000.0
	_mass_cache = m
	return m


## Rough radius of the assembled creature, used as a shape descriptor.
func span() -> float:
	var s := 0.0
	var reach := PackedFloat32Array()
	reach.resize(parts.size())
	reach[0] = maxf(parts[0]["len"], parts[0]["thick"]) * 0.5
	for i in range(1, parts.size()):
		var p: Dictionary = parts[i]
		reach[i] = reach[int(p["parent"])] + p["len"] * 0.5 + p["thick"] * 0.25
		s = maxf(s, reach[i])
	return maxf(s, reach[0])


func count_of(ptype: int) -> int:
	var n := 0
	for p in parts:
		if p["type"] == ptype:
			n += 1
	return n


## Fixed-width descriptor handed to the picker network. This is the bridge
## between "what the workshop built" and "what the tower can reason about".
func features() -> PackedFloat32Array:
	if not _feat_cache.is_empty():
		return _feat_cache
	var f := PackedFloat32Array()
	f.resize(9)
	f[0] = float(parts.size()) / float(maxi(GameConfig.max_parts, 1))
	f[1] = clampf(cost() / 220.0, 0.0, 2.0)
	f[2] = clampf(total_mass() / 10.0, 0.0, 2.0)
	f[3] = clampf(span() / 220.0, 0.0, 2.0)
	f[4] = float(count_in(GROUND_DRIVE)) / 4.0
	f[5] = float(count_in(AIR_DRIVE)) / 4.0
	f[6] = float(count_in(MELEE)) / 4.0
	f[7] = float(count_in(RANGED)) / 4.0
	f[8] = float(count_in(UTILITY)) / 4.0
	_feat_cache = f
	return f


## Twenty part types would not fit in the picker's fixed-width descriptor one
## slot each, so they are summarised by what they are *for*.
const GROUND_DRIVE := [GameConst.WHEEL, GameConst.TREAD, GameConst.LEG,
	GameConst.HOPPER, GameConst.CRAWLER]
const AIR_DRIVE := [GameConst.WING, GameConst.ROTOR, GameConst.GLIDER,
	GameConst.BLADDER, GameConst.JET]
const MELEE := [GameConst.SPIKE, GameConst.BLADE, GameConst.SPEAR,
	GameConst.FLAIL, GameConst.HAMMER, GameConst.SPINNER, GameConst.RAM]
const RANGED := [GameConst.MORTAR, GameConst.BOLTER, GameConst.HARPOON, GameConst.CHARGE]
const UTILITY := [GameConst.PLATE, GameConst.BULWARK, GameConst.ANCHOR,
	GameConst.MAST, GameConst.GYRO, GameConst.MENDER, GameConst.BRACE,
	GameConst.HOOK, GameConst.BALLAST]


func count_in(types: Array) -> int:
	var n := 0
	for p in parts:
		if int(p["type"]) in types:
			n += 1
	return n


static func feature_distance(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	var s := 0.0
	for i in range(mini(a.size(), b.size())):
		var d := a[i] - b[i]
		s += d * d
	return sqrt(s)


# ------------------------------------------------------------------ mutation

func _mutate_numbers(rng: RandomNumberGenerator, sigma: float) -> void:
	var n := rng.randi_range(1, maxi(1, parts.size() / 2 + 1))
	for k in n:
		var i := rng.randi_range(0, parts.size() - 1)
		var p: Dictionary = parts[i]
		var d: Dictionary = GameConst.PART_DEFS[p["type"]]
		p["len"] += rng.randfn(0.0, sigma * 0.16 * (float(d["lmax"]) - float(d["lmin"]) + 1.0))
		p["thick"] += rng.randfn(0.0, sigma * 0.16 * (float(d["tmax"]) - float(d["tmin"]) + 1.0))
		p["ang"] += rng.randfn(0.0, sigma * 0.45)
		p["rot"] += rng.randfn(0.0, sigma * 0.40)
		p["dist"] += rng.randfn(0.0, sigma * 0.10)
		p["amp"] += rng.randfn(0.0, sigma * 0.22)
		p["freq"] += rng.randfn(0.0, sigma * 0.45)
		p["phase"] += rng.randfn(0.0, sigma * 0.9)


## Every part type is equally reachable by every lineage. An earlier version
## gave each lineage a shortlist to rummage through, which found rotors faster
## but meant the search was being steered at a pre-chosen subset rather than
## exploring the space — the differences between lineages were mine, not the
## algorithm's.
func _pick_type(rng: RandomNumberGenerator) -> int:
	return rng.randi_range(1, GameConst.N_PART_TYPES - 1)


## Graft a limb from one machine onto another. Mutation alone can only explore
## the neighbourhood of a single design; recombination lets a lineage inherit a
## working subsystem — a drive train, a weapon mount — wholesale from something
## that already proved it works, which is the point of a genetic algorithm as
## opposed to a hill climber.
static func crossover(a: Genome, b: Genome, rng: RandomNumberGenerator) -> Genome:
	var g := a.clone()
	if b.parts.size() < 2:
		return g
	# a whole subtree of b, in index order so parents always precede children
	var root := rng.randi_range(1, b.parts.size() - 1)
	var taken: Array[int] = [root]
	for j in range(root + 1, b.parts.size()):
		if int(b.parts[j]["parent"]) in taken:
			taken.append(j)
	var attach := rng.randi_range(0, g.parts.size() - 1)
	var remap: Dictionary = {}
	for j in taken:
		if g.parts.size() >= GameConfig.max_parts:
			break
		var part: Dictionary = (b.parts[j] as Dictionary).duplicate()
		part["parent"] = attach if j == root else int(remap[int(b.parts[j]["parent"])])
		remap[j] = g.parts.size()
		g.parts.append(part)
	g.sanitize()
	return g


func mutate(rng: RandomNumberGenerator, sigma: float) -> Genome:
	var g := clone()
	var roll := rng.randf()
	if roll < 0.30 and g.parts.size() < GameConfig.max_parts:
		# graft a new part onto a random existing one
		var t := _pick_type(rng)
		var parent := rng.randi_range(0, g.parts.size() - 1)
		g.parts.append(_make_gene(rng, t, parent))
	elif roll < 0.46 and g.parts.size() > 2:
		# amputate a leaf (never orphan anything)
		var leaves: Array[int] = []
		for i in range(1, g.parts.size()):
			var is_leaf := true
			for j in range(1, g.parts.size()):
				if int(g.parts[j]["parent"]) == i:
					is_leaf = false
					break
			if is_leaf:
				leaves.append(i)
		if not leaves.is_empty():
			var victim: int = leaves[rng.randi_range(0, leaves.size() - 1)]
			g.parts.remove_at(victim)
			for j in range(1, g.parts.size()):
				var pp := int(g.parts[j]["parent"])
				if pp > victim:
					g.parts[j]["parent"] = pp - 1
				elif pp == victim:
					g.parts[j]["parent"] = 0
	elif roll < 0.62 and g.parts.size() > 1:
		# retool a part into a different type, keeping where it sits
		var i := rng.randi_range(1, g.parts.size() - 1)
		var nt := _pick_type(rng)
		var keep: Dictionary = g.parts[i]
		var fresh := _make_gene(rng, nt, int(keep["parent"]))
		fresh["ang"] = keep["ang"]
		fresh["rot"] = keep["rot"]
		fresh["dist"] = keep["dist"]
		g.parts[i] = fresh
	elif roll < 0.70 and g.parts.size() > 2:
		# re-plumb an attachment
		var i := rng.randi_range(1, g.parts.size() - 1)
		g.parts[i]["parent"] = rng.randi_range(0, i - 1)

	g._mutate_numbers(rng, sigma)
	g.sanitize()
	return g


# --------------------------------------------------------------- persistence

func to_dict() -> Dictionary:
	return {"parts": parts.duplicate(true)}


static func from_dict(d: Dictionary) -> Genome:
	var g := Genome.new()
	var raw: Array = d.get("parts", [])
	for p in raw:
		g.parts.append((p as Dictionary).duplicate())
	g.sanitize()
	return g


## Compact "co+2wh+bd" style summary for the HUD recipe column.
func describe() -> String:
	var counts: Dictionary = {}
	var order: Array[String] = []
	for p in parts:
		var n: String = GameConst.PART_DEFS[p["type"]]["abbr"]
		if not counts.has(n):
			order.append(n)
		counts[n] = int(counts.get(n, 0)) + 1
	var bits: Array[String] = []
	for k in order:
		var c: int = counts[k]
		bits.append(k if c == 1 else "%d%s" % [c, k])
	return "+".join(bits)
