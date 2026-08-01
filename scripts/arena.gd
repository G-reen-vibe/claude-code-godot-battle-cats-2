class_name Arena
extends Node2D

## One battlefield: terrain, two towers, its own units and its own match clock.
##
## Several of these run at once, stacked vertically and far enough apart that
## nothing in one can touch another. They share the physics world but not any
## space, which is much cheaper than giving each its own viewport and world.
##
## Both seats hold members of the same population. Arena i always seats policy i
## on blue; red is drawn from a shuffled pairing of the same policies, so every
## policy plays one match as the left-hand side and one as the right-hand side
## simultaneously, against a different opponent in each. Nothing here is special
## to a side — see GameManager for how the pairing is built.

const HEIGHT_PITCH := 1700.0

var index: int = 0
var blue: PickerAgent = null
var red: PickerAgent = null
var blue_seat: Dictionary = {}
var red_seat: Dictionary = {}

var towers: Array[Tower] = []
var units_root: Node2D
var creatures: Array = [[], []]
var kills: PackedInt32Array = PackedInt32Array([0, 0])
var best_front: PackedFloat32Array = PackedFloat32Array([0.0, 0.0])
var projectiles: Array = []

var match_time: float = 0.0
var matches: int = 0
var last_result: int = 0
var y_offset: float = 0.0
var league: Node = null


func setup(i: int) -> void:
	index = i
	y_offset = float(i) * HEIGHT_PITCH
	position = Vector2(0.0, y_offset)
	_build_terrain()
	units_root = Node2D.new()
	add_child(units_root)
	for side in 2:
		var t := Tower.new()
		t.team = side
		t.manager = self
		t.body_size = Vector2(130.0, 260.0)
		t.position = Vector2(
			GameConst.TOWER_LEFT_X if side == 0 else GameConst.TOWER_RIGHT_X, 570.0)
		add_child(t)
		var col := CollisionShape2D.new()
		var r := RectangleShape2D.new()
		r.size = t.body_size
		col.shape = r
		t.add_child(col)
		towers.append(t)


func _build_terrain() -> void:
	var body := StaticBody2D.new()
	body.collision_layer = GameConst.L_WORLD
	body.collision_mask = GameConst.L_UNIT_0 | GameConst.L_UNIT_1
	var mat := PhysicsMaterial.new()
	mat.friction = 1.0
	mat.bounce = 0.0
	body.physics_material_override = mat
	add_child(body)
	# ground, lid two tower-heights up, and walls to keep everything boxed in
	_slab(body, Vector2(1200.0, GameConst.GROUND_Y + 350.0), Vector2(3000.0, 700.0))
	_slab(body, Vector2(1200.0, GameConst.CEILING_Y - 60.0), Vector2(3000.0, 120.0))
	_slab(body, Vector2(-60.0, 400.0), Vector2(120.0, 1400.0))
	_slab(body, Vector2(2460.0, 400.0), Vector2(120.0, 1400.0))

	var fill := Polygon2D.new()
	fill.color = Color(0.109804, 0.129412, 0.145098)
	fill.polygon = PackedVector2Array([Vector2(-400, GameConst.GROUND_Y),
		Vector2(2800, GameConst.GROUND_Y), Vector2(2800, GameConst.GROUND_Y + 260),
		Vector2(-400, GameConst.GROUND_Y + 260)])
	add_child(fill)
	var edge := Polygon2D.new()
	edge.color = Color(0.290196, 0.392157, 0.360784)
	edge.polygon = PackedVector2Array([Vector2(-400, GameConst.GROUND_Y),
		Vector2(2800, GameConst.GROUND_Y), Vector2(2800, GameConst.GROUND_Y + 7),
		Vector2(-400, GameConst.GROUND_Y + 7)])
	add_child(edge)


func _slab(body: StaticBody2D, at: Vector2, size: Vector2) -> void:
	var col := CollisionShape2D.new()
	var r := RectangleShape2D.new()
	r.size = size
	col.shape = r
	col.position = at
	body.add_child(col)


# ----------------------------------------------------------------- the match

func start_match() -> void:
	for side in 2:
		for entry in creatures[side].duplicate():
			var c: Creature = entry
			if is_instance_valid(c) and c.alive:
				c.retire()
	for c in units_root.get_children():
		c.queue_free()
	projectiles.clear()
	creatures = [[], []]
	kills = PackedInt32Array([0, 0])
	best_front = PackedFloat32Array([0.0, 0.0])
	match_time = 0.0
	for t in towers:
		t.reset()
	blue.reset_seat(blue_seat)
	red.reset_seat(red_seat)


func tick(delta: float) -> void:
	match_time += delta
	for t in towers:
		t.tick(delta)
	_tick_projectiles(delta)
	for side in 2:
		var best := 0.0
		for entry in creatures[side]:
			var c: Creature = entry
			if is_instance_valid(c) and c.alive:
				best = maxf(best, clampf(c.max_advance / GameConst.FIELD_WIDTH, 0.0, 1.2))
		best_front[side] = maxf(best_front[side], best)
	# Both sides read the world before either changes it, so neither seat gets to
	# see the other's new unit before choosing its own.
	blue.step(delta, self, 0, blue_seat)
	red.step(delta, self, 1, red_seat)
	blue.commit(self, 0, blue_seat)
	red.commit(self, 1, red_seat)

	if towers[0].hp <= 0.0 or towers[1].hp <= 0.0 \
			or match_time >= GameConfig.match_time:
		_finish()


func _finish() -> void:
	var l := towers[0].hp
	var r := towers[1].hp
	var outcome := 0
	if r <= 0.0 and l > 0.0:
		outcome = 1
	elif l <= 0.0 and r > 0.0:
		outcome = -1
	elif l > 0.0 or r > 0.0:
		outcome = 1 if l > r else (-1 if r > l else 0)
	last_result = outcome
	matches += 1
	blue.end_match(self, 0, blue_seat, outcome)
	red.end_match(self, 1, red_seat, -outcome)
	if league != null and is_instance_valid(league):
		league.report_match(self)
	start_match()


# ------------------------------------------------------------------- world

func spawn_creature(side: int, slot: int) -> bool:
	var brain: PickerAgent = blue if side == 0 else red
	var tower := towers[side]
	var g: Genome = brain.evo.active_genome(slot)
	var cost := g.cost()
	if not tower.can_afford(cost) or creatures[side].size() >= GameConfig.max_units:
		return false
	tower.spend(cost)
	var c := Creature.new()
	c.slot = slot
	units_root.add_child(c)
	c.build(g, side, Vector2(GameConst.spawn_x(side),
		GameConst.GROUND_Y - GameConst.SPAWN_LIFT), self)
	creatures[side].append(c)
	return true


func on_creature_died(c: Creature) -> void:
	creatures[c.team].erase(c)
	if c.death_reason == "core destroyed" or c.death_reason == "dismantled":
		kills[1 - c.team] += 1
	var brain: PickerAgent = blue if c.team == 0 else red
	brain.evo.report(c.slot, c.genome, c)


func spawn_projectile(side: int, pos: Vector2, vel: Vector2, owner: Node,
		kind: int = 0) -> void:
	var b := CreaturePart.make_projectile(side, owner, false, kind)
	b.position = pos - global_position
	units_root.add_child(b)
	b.linear_velocity = vel
	projectiles.append({"b": b, "t": GameConst.CANNON_LIFETIME})


func explode(at: Vector2, side: int) -> void:
	for entry in creatures_of(1 - side):
		var c: Creature = entry
		for p in c.parts:
			if not is_instance_valid(p) or not p.alive:
				continue
			var d := at.distance_to(p.global_position)
			if d > GameConst.CHARGE_RADIUS:
				continue
			var falloff := 1.0 - d / GameConst.CHARGE_RADIUS
			var push := (p.global_position - at).normalized()
			if push == Vector2.ZERO:
				push = Vector2.UP
			p.apply_central_impulse(push * GameConst.CHARGE_IMPULSE * falloff)
			p.take_damage(GameConst.CHARGE_DAMAGE * falloff, null)


func _tick_projectiles(delta: float) -> void:
	for i in range(projectiles.size() - 1, -1, -1):
		var e: Dictionary = projectiles[i]
		e["t"] = float(e["t"]) - delta
		var b = e["b"]
		if float(e["t"]) <= 0.0 or not is_instance_valid(b) or not b.alive:
			if is_instance_valid(b):
				b.queue_free()
			projectiles.remove_at(i)


func creatures_of(side: int) -> Array:
	var out: Array = []
	for c in creatures[side]:
		if is_instance_valid(c) and c.alive:
			out.append(c)
	return out


func mean_progress(side: int) -> float:
	var live := creatures_of(side)
	if live.is_empty():
		return 0.0
	var s := 0.0
	for c in live:
		s += clampf((c.centroid().x - c.start_x) * c.dir / GameConst.FIELD_WIDTH, -0.2, 1.2)
	return s / float(live.size())


func frontline(side: int) -> float:
	var best := 0.0
	for c in creatures_of(side):
		best = maxf(best, clampf((c.centroid().x - c.start_x) * c.dir / GameConst.FIELD_WIDTH, 0.0, 1.2))
	return best


func team_mass(side: int) -> float:
	var m := 0.0
	for c in creatures_of(side):
		m += c.live_mass()
	return m


func threat_distance(side: int) -> float:
	var tower := towers[side]
	var best := 1.0e9
	for c in creatures_of(1 - side):
		best = minf(best, absf(c.centroid().x - tower.global_position.x))
	if best > 1.0e8:
		return 1.0
	return clampf(best / GameConst.FIELD_WIDTH, 0.0, 1.0)
