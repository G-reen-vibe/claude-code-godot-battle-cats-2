class_name Evolver
extends RefCounted

## The workshop. Ten independent design lineages, each running a (mu + lambda)
## evolutionary algorithm with truncation selection and elitism.
##
## This started life as a (1+1) hill-climber, and the `evolve` test showed it
## losing to random sampling on an equal budget (6948 px vs 8549 px). One
## champion plus one mutant is a very local search: it keeps no memory of good
## alternatives, and a single unlucky promotion throws away the best thing the
## lineage ever found. Best-of-N random beats that easily, and a search that
## cannot beat random is not a search.
##
## Three properties make the population version work:
##
##   1. ELITISM. Survivors keep their measured score and are only displaced by
##      something that actually scored higher, so the best design a lineage has
##      ever found is never lost to one bad mutation.
##   2. SCORES STAY COMPARABLE ACROSS TIME, because the proving ground is
##      deterministic (measured: sd = 0 px over 6 repeats of one genome). That
##      is what makes retaining a score honest, and it means one run per genome
##      is enough — doubling how many designs we can afford to look at.
##   3. THE WHOLE POPULATION IS RE-SCORED TOGETHER every cycle, so the novelty
##      and diversity terms are consistent within a ranking instead of frozen
##      at whatever the archive happened to look like when a member was born.

const POP := 6                       # survivors kept per lineage
const LAMBDA := 6                    # offspring bred per cycle
const SIGMA_MIN := 0.25
const SIGMA_MAX := 2.20
const ARCHIVE_MAX := 400
const NOVELTY_K := 8

## Deliberately small: these exist to stop the ten lineages collapsing onto one
## shape, and must never be large enough to pay for a real loss of function.
## Novelty has to be strong enough to separate lineages and weak enough that it
## never pays for a loss of function. At 6.0 the selection test caught a jammed
## car beating a working one purely for being unusual; 2.5 keeps quality in
## charge while still driving them apart. The start screen exposes this — push
## it up for wilder variety, down for pure performance.
const NOVELTY_W := 2.5
const DISTINCT_W := 1.5
## Quality at which a design earns its full diversity bonus.
const QUALITY_REF := 6.0

var slots: Array[Dictionary] = []
var archive: Array = []              # PackedFloat32Array behaviour vectors
var rng := RandomNumberGenerator.new()

var generation: int = 0
var promotions: int = 0              # cycles where the lineage's best changed
var rejections: int = 0
var stale_reports: int = 0
var restarts: int = 0

## Cycles without a new best before a lineage is given fresh blood.
const STAGNATION_LIMIT := 10
## A lineage this far below the best one, and this long without progress, is not
## a niche — it is a wasted search slot.
const CULL_STAGNATION := 16
const CULL_RATIO := 0.5
const CROSSOVER_RATE := 0.25

## Slots reseeded since the picker last looked. Its learned preference for a
## slot is meaningless once that slot holds a different machine, so the policy
## has to be told to forget it.
var pending_resets: Array[int] = []
var culls: int = 0


## A workshop is not tied to a side — the policy that owns it plays both — so
## the only thing it needs at birth is its seed. This used to take a leading
## team argument, which silently swallowed the seed every caller was passing and
## left every workshop randomised.
func _init(seed_value: int = 0) -> void:
	if seed_value != 0:
		rng.seed = seed_value
	else:
		rng.randomize()
	for i in GameConfig.n_slots:
		var seed_genome := Genome.random_new(rng)
		var pop: Array = [_member(seed_genome)]
		for k in POP - 1:
			pop.append(_member(Genome.random_new(rng)))
		slots.append({
			"pop": pop,
			"champ": seed_genome,        # mirror of pop[0], for callers and saves
			"sigma": 1.0,
			"cycles": 0,
			"best_seen": -1.0e9,
			"stagnant": 0,
			"uses": 0,
			"promotions": 0,
			"rated": false,
			"champ_rating": 0.0,
			"verdict": "",
		})


static func _member(g: Genome) -> Dictionary:
	return {"g": g, "lab": 0.0, "lab_n": 0, "battle": PackedFloat32Array(),
		"bc": PackedFloat32Array(), "score": 0.0, "fresh": true}


# ---------------------------------------------------------------- selection

## What the tower builds when it picks this slot: the best design we have.
func active_genome(i: int) -> Genome:
	var pop: Array = slots[i]["pop"]
	return pop[0]["g"]


func active_is_challenger(i: int) -> bool:
	return bool((slots[i]["pop"] as Array)[0]["fresh"])


func cost_of(i: int) -> float:
	return active_genome(i).cost()


# ------------------------------------------------------------- lab feedback

## The next genome in this lineage still needing a proving-ground run, or null
## when the whole population has been measured and is ready to be ranked.
func lab_wanted(i: int) -> Genome:
	for m in (slots[i]["pop"] as Array):
		if int(m["lab_n"]) < GameConst.LAB_TRIALS:
			return m["g"]
	return null


## One quality function for every lineage, weighting each measured capability
## equally. Nothing here says "this lineage should fly" — differentiation comes
## from the novelty term in _cycle(), which rewards behaviour the shared archive
## has not seen, so once one lineage occupies a region of behaviour space the
## others score better by going somewhere else.
func quality(m: Dictionary) -> float:
	var hp := GameConst.LAB_TARGET_HP
	var dist := clampf(float(m.get("advance", 0.0)) / GameConst.LAB_CAP, 0.0, 1.0)
	var height := clampf(float(m.get("height", 0.0)) / 400.0, 0.0, 1.0)
	var dmg := clampf(float(m.get("dmg", 0.0)) / hp, 0.0, 1.0)
	var air := clampf(float(m.get("air", 0.0)) / hp, 0.0, 1.0)
	var ranged := clampf(float(m.get("ranged", 0.0)) / hp, 0.0, 1.0)
	var integ := clampf(float(m.get("integrity", 0.0)), 0.0, 1.0)
	# Integrity SCALES what you achieved rather than being worth points on its
	# own. Added as a sixth equal term it meant an inert block that never took a
	# scratch scored the same as a machine that crossed the field and fought —
	# surviving is only worth anything in proportion to what you did with it.
	return 6.0 * (dist + height + dmg + air + ranged) * (0.4 + 0.6 * integ)


func report_lab(i: int, genome: Genome, score: float, metrics: Dictionary = {}) -> void:
	# Defensive: a result can only ever belong to a real lineage. Anything else
	# is a stale or mis-tagged run and must not be allowed to corrupt state.
	if i < 0 or i >= slots.size():
		stale_reports += 1
		return
	if not metrics.is_empty():
		score = quality(metrics)
	var pop: Array = slots[i]["pop"]
	for m in pop:
		if m["g"] == genome:
			var n := int(m["lab_n"])
			m["lab"] = (float(m["lab"]) * float(n) + score) / float(n + 1)
			m["lab_n"] = n + 1
			m["bc"] = _lab_bc(genome, score, metrics)
			_archive_push(m["bc"])
			if lab_wanted(i) == null:
				_cycle(i)
			return
	stale_reports += 1


## What the machine DID, not what it is made of. Novelty is measured in this
## space, so it has to span every axis we want lineages to separate along —
## anything left out here is an axis they cannot diversify on.
static func _lab_bc(g: Genome, _score: float, m: Dictionary) -> PackedFloat32Array:
	var hp := GameConst.LAB_TARGET_HP
	var bc := PackedFloat32Array()
	bc.resize(7)
	bc[0] = clampf(float(m.get("advance", 0.0)) / GameConst.LAB_CAP, 0.0, 1.0)
	bc[1] = clampf(float(m.get("height", 0.0)) / 400.0, 0.0, 1.0)
	bc[2] = clampf(float(m.get("dmg", 0.0)) / hp, 0.0, 1.0)
	bc[3] = clampf(float(m.get("air", 0.0)) / hp, 0.0, 1.0)
	bc[4] = clampf(float(m.get("ranged", 0.0)) / hp, 0.0, 1.0)
	bc[5] = clampf(float(m.get("integrity", 0.0)), 0.0, 1.0)
	bc[6] = clampf(g.cost() / 220.0, 0.0, 1.0)
	return bc


# ---------------------------------------------------------- battle feedback

## Battle results are a bonus, not the clock. They are noisy and expensive, so
## they refine the ranking of designs the lab has already vetted rather than
## driving the search.
func report(i: int, genome: Genome, creature: Creature) -> Dictionary:
	var pop: Array = slots[i]["pop"]
	slots[i]["uses"] = int(slots[i]["uses"]) + 1
	for m in pop:
		if m["g"] == genome:
			var b: PackedFloat32Array = m["battle"]
			b.append(task_fitness(creature))
			if b.size() > 4:
				b = b.slice(b.size() - 4)
			m["battle"] = b
			return {"fitness": _mean(b)}
	stale_reports += 1
	return {}


func task_fitness(c: Creature) -> float:
	# No flat survival term: rewarding age rewards sitting at the spawn doing
	# nothing, which was worth about as much as crawling a few hundred pixels.
	# Only time spent actually trading damage counts.
	return (0.020 * minf(c.max_advance, GameConst.FIELD_WIDTH)
		+ 0.050 * c.damage_dealt
		+ 0.200 * c.damage_to_tower
		+ 3.000 * float(c.kills)
		+ 0.150 * c.engaged_time
		- 0.020 * c.genome.cost())


# ------------------------------------------------------------------- cycling

## Rank everything together, keep the best POP, breed LAMBDA more.
func _cycle(i: int) -> void:
	var s := slots[i]
	var pop: Array = s["pop"]

	# Diversity credit is gated on being functional. Added flat, novelty can
	# outbid a real loss of capability — a jammed machine wins simply for being
	# unusual, which is the classic way novelty search eats itself. Scaling the
	# bonus by how well the design actually works keeps niching among things
	# that do something, and denies it to junk.
	for m in pop:
		var base: float = GameConfig.lab_weight * float(m["lab"]) \
			+ GameConst.BATTLE_W * _mean(m["battle"])
		var earned: float = clampf(base / QUALITY_REF, 0.0, 1.0)
		m["score"] = base + earned * (
			GameConfig.novelty_weight * novelty(m["bc"])
			+ DISTINCT_W * distinctness(m["g"]))
	pop.sort_custom(func(a, b): return float(a["score"]) > float(b["score"]))

	# Two different questions, two different orderings. Novelty decides who stays
	# in the gene pool, but it must NOT decide which machine the tower fields:
	# ranking the champion by composite score let a more novel but weaker design
	# hold the top slot, so a lineage could go on improving while the reported
	# best sat flat for eighty generations and the tower kept building the worse
	# machine. Capability alone picks the champion.
	var best_i := 0
	for k in range(pop.size()):
		if float(pop[k]["lab"]) > float(pop[best_i]["lab"]):
			best_i = k
	if best_i != 0:
		var tmp = pop[0]
		pop[0] = pop[best_i]
		pop[best_i] = tmp

	# Keep the best outright, then fill the rest of the elite by tournament
	# rather than by strict rank. Pure truncation freezes on a plateau: once
	# every survivor is a near-copy of the champion, every parent is the same
	# genome and no offspring can ever be more than a small perturbation of it.
	# Letting weaker-but-different members survive sometimes restores the
	# neutral drift a rugged landscape needs to be crossed at all.
	var survivors: Array = [pop[0]]
	var remaining: Array = pop.slice(1)
	while survivors.size() < POP and not remaining.is_empty():
		var a := rng.randi_range(0, remaining.size() - 1)
		var b := rng.randi_range(0, remaining.size() - 1)
		var pick: int = a if float(remaining[a]["score"]) >= float(remaining[b]["score"]) else b
		survivors.append(remaining[pick])
		remaining.remove_at(pick)
	var fresh_survivors := 0
	for m in survivors:
		if bool(m["fresh"]):
			fresh_survivors += 1
		m["fresh"] = false

	var best: Dictionary = survivors[0]
	var best_lab_now: float = float(best["lab"])
	if s["champ"] != best["g"]:
		promotions += 1
		s["promotions"] = int(s["promotions"]) + 1
	else:
		rejections += 1
	s["verdict"] = "%+.1f" % (float(best["score"]) - float(s["champ_rating"]))
	s["champ"] = best["g"]
	s["champ_rating"] = best["score"]
	s["rated"] = true

	# Step-size control keys off whether an offspring beat the lineage's BEST,
	# not whether one merely survived truncation. With mu=6 and lambda=4 an
	# offspring displaces the weakest incumbent almost every cycle, so counting
	# survivors read as constant success: sigma ratcheted to its maximum and
	# stayed there, every child became a near-random genome, and the champion
	# was never refined. Measured effect: 80 generations with the best score
	# unchanged to two decimal places, on every lineage.
	var improved: bool = best_lab_now > float(s["best_seen"]) + 1.0e-4
	var sigma := float(s["sigma"])
	if improved:
		s["best_seen"] = best_lab_now
		s["stagnant"] = 0
		sigma = minf(SIGMA_MAX, sigma * 1.15)
	else:
		s["stagnant"] = int(s["stagnant"]) + 1
		sigma = maxf(SIGMA_MIN, sigma * 0.85)

	# Refining forever inside a dead end is its own trap, so a lineage that has
	# not improved for a long stretch gets fresh blood and a reset step size.
	# The elite best is never discarded, only its weakest company.
	if int(s["stagnant"]) >= STAGNATION_LIMIT:
		s["stagnant"] = 0
		sigma = 1.0
		restarts += 1
		for k in range(maxi(1, survivors.size() - 2), survivors.size()):
			survivors[k] = _member(Genome.random_new(rng))
	s["sigma"] = sigma

	for k in LAMBDA:
		survivors.append(_member(_breed(survivors, sigma)))
	s["pop"] = survivors
	s["cycles"] = int(s["cycles"]) + 1
	generation += 1
	_maybe_cull(i)


## Replace a lineage that is going nowhere. Rather than restart it at random,
## reseed it from directions that have already shown promise: a recombination of
## the two strongest lineages, a bold mutant of the strongest, and some fresh
## blood so the pool does not simply converge on the current leader.
func _maybe_cull(i: int) -> void:
	var s := slots[i]
	if int(s["stagnant"]) < CULL_STAGNATION:
		return
	var best_elsewhere := -1.0e9
	var best_j := -1
	var second_j := -1
	for j in GameConfig.n_slots:
		if j == i:
			continue
		var v := best_lab(j)
		if v > best_elsewhere:
			best_elsewhere = v
			second_j = best_j
			best_j = j
		elif second_j < 0 or v > best_lab(second_j):
			second_j = j
	if best_j < 0 or best_lab(i) >= CULL_RATIO * best_elsewhere:
		return                      # merely converged, not wasted

	var pop: Array = []
	var strong: Genome = active_genome(best_j)
	if second_j >= 0:
		pop.append(_member(Genome.crossover(strong, active_genome(second_j), rng)))
	pop.append(_member(strong.mutate(rng, 1.4)))
	while pop.size() < POP:
		pop.append(_member(Genome.random_new(rng)))
	s["pop"] = pop
	s["sigma"] = 1.0
	s["stagnant"] = 0
	s["best_seen"] = -1.0e9
	s["champ"] = pop[0]["g"]
	s["champ_rating"] = 0.0
	s["verdict"] = "reseeded"
	culls += 1
	pending_resets.append(i)


## Binary tournament, so good designs get more offspring without the lineage
## collapsing onto the single current best. A quarter of offspring are made by
## recombining two survivors instead of perturbing one, which lets a lineage
## adopt a whole working subsystem rather than having to rediscover it.
func _breed(survivors: Array, sigma: float) -> Genome:
	var top := mini(POP, survivors.size())
	var pa: Dictionary = _tournament(survivors, top)
	if top >= 2 and rng.randf() < CROSSOVER_RATE:
		var pb: Dictionary = _tournament(survivors, top)
		if pb["g"] != pa["g"]:
			var child := Genome.crossover(pa["g"], pb["g"], rng)
			return child.mutate(rng, sigma * 0.5)
	return (pa["g"] as Genome).mutate(rng, sigma)


func _tournament(survivors: Array, top: int) -> Dictionary:
	var a: Dictionary = survivors[rng.randi_range(0, top - 1)]
	var b: Dictionary = survivors[rng.randi_range(0, top - 1)]
	return a if float(a["score"]) >= float(b["score"]) else b


static func _mean(a: PackedFloat32Array) -> float:
	if a.is_empty():
		return 0.0
	var m := 0.0
	for v in a:
		m += v
	return m / float(a.size())


## Take over most of another workshop's designs — used when a retired opponent
## is rebuilt from a strong sibling. It starts on proven machines instead of
## from nothing, but keeps some randomness so it is not simply a clone.
func adopt_from(other: Evolver, fraction: float) -> void:
	var take := int(round(float(GameConfig.n_slots) * clampf(fraction, 0.0, 1.0)))
	for i in GameConfig.n_slots:
		var pop: Array = []
		if i < take:
			pop.append(_member((other.active_genome(i) as Genome).clone()))
			pop.append(_member((other.active_genome(i) as Genome).mutate(rng, 0.8)))
		while pop.size() < POP:
			pop.append(_member(Genome.random_new(rng)))
		var s := slots[i]
		s["pop"] = pop
		s["champ"] = pop[0]["g"]
		s["champ_rating"] = 0.0
		s["best_seen"] = -1.0e9
		s["stagnant"] = 0
		s["sigma"] = 1.0


## Accept a single design from another workshop, dropped into the weakest slot
## as a competitor rather than as a replacement — it still has to earn its keep.
func receive_design(g: Genome) -> void:
	if g == null:
		return
	var worst := 0
	for i in GameConfig.n_slots:
		if best_lab(i) < best_lab(worst):
			worst = i
	var pop: Array = slots[worst]["pop"]
	pop[pop.size() - 1] = _member(g.clone())


# ------------------------------------------------------------------ novelty

func _archive_push(bc: PackedFloat32Array) -> void:
	if bc.is_empty():
		return
	if archive.size() < ARCHIVE_MAX:
		archive.append(bc)
	else:
		archive[rng.randi_range(0, archive.size() - 1)] = bc


func novelty(bc: PackedFloat32Array) -> float:
	if bc.is_empty() or archive.size() < NOVELTY_K:
		return 0.0
	var dists := PackedFloat32Array()
	for other in archive:
		var o: PackedFloat32Array = other
		if o.size() != bc.size():
			continue
		var s := 0.0
		for i in range(bc.size()):
			var d: float = bc[i] - o[i]
			s += d * d
		dists.append(sqrt(s))
	if dists.size() < NOVELTY_K:
		return 0.0
	dists.sort()
	var acc := 0.0
	for i in NOVELTY_K:
		acc += dists[i]
	return acc / float(NOVELTY_K)


## How structurally unlike the other nine lineages this recipe is.
func distinctness(g: Genome) -> float:
	var mine := g.features()
	var nearest := 1.0e9
	for j in GameConfig.n_slots:
		var other: Genome = slots[j]["champ"]
		if other == g:
			continue
		nearest = minf(nearest, Genome.feature_distance(mine, other.features()))
	return clampf(nearest, 0.0, 1.5)


# ------------------------------------------------------- picker-facing views

func slot_features(i: int, money: float, usage_share: float) -> PackedFloat32Array:
	var g := active_genome(i)
	var f := g.features()
	var out := PackedFloat32Array()
	out.resize(GameConst.SLOT_OBS)
	for k in 9:
		out[k] = f[k]
	out[9] = tanh(float(slots[i]["champ_rating"]) / 40.0)
	out[10] = usage_share
	out[11] = 1.0 if g.cost() <= money else 0.0
	return out


func best_lab(i: int) -> float:
	var pop: Array = slots[i]["pop"]
	return float(pop[0]["lab"])


func summary(i: int) -> String:
	var s := slots[i]
	var g := active_genome(i)
	return "g%-3d %5.1f $%3d %2d %.2f %+6.1f %s" % [
		int(s["cycles"]), best_lab(i), int(round(g.cost())),
		g.parts.size(), float(s["sigma"]), float(s["champ_rating"]), g.describe()]


# --------------------------------------------------------------- persistence

func to_dict() -> Dictionary:
	var out: Array = []
	for s in slots:
		var members: Array = []
		for m in (s["pop"] as Array):
			members.append({"g": (m["g"] as Genome).to_dict(), "lab": m["lab"],
				"lab_n": m["lab_n"], "score": m["score"]})
		out.append({"pop": members, "sigma": s["sigma"], "cycles": s["cycles"],
			"uses": s["uses"], "promotions": s["promotions"],
			"champ_rating": s["champ_rating"], "rated": s["rated"],
			"best_seen": s["best_seen"]})
	return {"slots": out, "generation": generation, "promotions": promotions,
		"rejections": rejections}


func load_dict(d: Dictionary) -> bool:
	var arr: Array = d.get("slots", [])
	if arr.size() != GameConfig.n_slots:
		return false
	for i in GameConfig.n_slots:
		var src: Dictionary = arr[i]
		var pop: Array = []
		for raw in src.get("pop", []):
			var m := _member(Genome.from_dict(raw["g"]))
			m["lab"] = float(raw.get("lab", 0.0))
			m["lab_n"] = int(raw.get("lab_n", 0))
			m["score"] = float(raw.get("score", 0.0))
			m["fresh"] = false
			pop.append(m)
		if pop.is_empty():
			return false
		var s := slots[i]
		s["pop"] = pop
		s["champ"] = pop[0]["g"]
		s["sigma"] = float(src.get("sigma", 1.0))
		s["cycles"] = int(src.get("cycles", 0))
		s["best_seen"] = float(src.get("best_seen", -1.0e9))
		s["stagnant"] = 0
		s["uses"] = int(src.get("uses", 0))
		s["promotions"] = int(src.get("promotions", 0))
		s["champ_rating"] = float(src.get("champ_rating", 0.0))
		s["rated"] = bool(src.get("rated", false))
		s["verdict"] = ""
	generation = int(d.get("generation", 0))
	promotions = int(d.get("promotions", 0))
	rejections = int(d.get("rejections", 0))
	return true
