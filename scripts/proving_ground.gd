class_name ProvingGround
extends Node2D

## A quiet strip of ground, far above the arena, where one recipe at a time can
## be measured on its own.
##
## Why this exists: battle results are a terrible signal to run an evolutionary
## search on. A single evaluation costs up to 55 seconds, and what a creature
## achieves depends mostly on which enemy it happened to bump into, so the
## variance swamps the difference between designs. The search was not broken so
## much as blind — it was being asked to hill-climb on noise.
##
## The lab answers the cheap, dense, near-deterministic question underneath all
## of it: *can this thing actually move?* Six seconds, no enemies, no beam, no
## traffic. That is the gradient the search was missing, and it costs a fraction
## of a battle evaluation, so we can afford hundreds of them per match.
##
## Lanes run on their own collision layer, so nothing here can ever touch the
## real fight.

signal run_finished(team: int, slot: int, genome: Genome, score: float, metrics: Dictionary)

const LANE_LENGTH := 7000.0

var lanes: Array = []                # one entry per lane, or null when free
var queue: Array = []                # pending {team, slot, genome}
var runs_done: int = 0
var floor_body: StaticBody2D = null
var _shots: Array = []


func _ready() -> void:
	position = Vector2(0.0, GameConst.LAB_Y)
	# The lab is a measuring instrument, not part of the show. Hiding it costs
	# nothing (visibility never touches physics) and guarantees it can never
	# appear in the arena no matter how far the camera is zoomed out.
	visible = false
	_build_floor()
	lanes.resize(GameConfig.total_lab_lanes())
	for i in GameConfig.total_lab_lanes():
		lanes[i] = null


func _build_floor() -> void:
	floor_body = StaticBody2D.new()
	floor_body.collision_layer = GameConst.L_LAB
	floor_body.collision_mask = GameConst.L_LAB_UNIT
	var mat := PhysicsMaterial.new()
	mat.friction = 1.0
	mat.bounce = 0.0
	floor_body.physics_material_override = mat
	add_child(floor_body)
	for i in GameConfig.total_lab_lanes():
		var y := float(i) * GameConst.LAB_SPACING
		var col := CollisionShape2D.new()
		var rect := RectangleShape2D.new()
		rect.size = Vector2(LANE_LENGTH, 120.0)
		col.shape = rect
		col.position = Vector2(LANE_LENGTH * 0.5 - 400.0, y + 60.0)
		floor_body.add_child(col)
		var lid := CollisionShape2D.new()
		var lr := RectangleShape2D.new()
		lr.size = Vector2(LANE_LENGTH, 120.0)
		lid.shape = lr
		lid.position = Vector2(LANE_LENGTH * 0.5 - 400.0,
			y - GameConst.FLIGHT_HEADROOM - 60.0)
		floor_body.add_child(lid)


## Total vertical extent of the rig, used to keep it clear of the battlefield.
func span_height() -> float:
	return float(GameConfig.total_lab_lanes()) * GameConst.LAB_SPACING


func lane_origin(i: int) -> Vector2:
	return Vector2(0.0, GameConst.LAB_Y + float(i) * GameConst.LAB_SPACING - 40.0)


func free_lanes() -> int:
	var n := 0
	for l in lanes:
		if l == null:
			n += 1
	return n


func submit(team: int, slot: int, genome: Genome, clean: bool = false,
		mirrored: bool = false) -> void:
	queue.append({"team": team, "slot": slot, "genome": genome, "clean": clean,
		"mirrored": mirrored})


func pending() -> int:
	return queue.size()


## Lab creatures, so the targets can find something to shoot at. Lanes are 1500
## apart and the beam reaches 320, so a target can only ever hit its own lane.
func creatures_of(team: int) -> Array:
	var out: Array = []
	if team != 0:
		return out
	for run in lanes:
		if run == null:
			continue
		var c = run["creature"]
		if is_instance_valid(c) and c.alive:
			out.append(c)
	return out


func _physics_process(delta: float) -> void:
	# A target that shoots back is what makes plate, bulwark, anchor and mender
	# measurable at all. Against an inert post they are indistinguishable from
	# dead weight, because there is nothing for them to survive.
	for run in lanes:
		if run == null:
			continue
		var tg = run.get("target")
		if is_instance_valid(tg):
			tg.tick(delta)

	for i in range(_shots.size() - 1, -1, -1):
		var e: Dictionary = _shots[i]
		e["t"] = float(e["t"]) - delta
		var b = e["b"]
		if float(e["t"]) <= 0.0 or not is_instance_valid(b) or not b.alive:
			if is_instance_valid(b):
				b.queue_free()
			_shots.remove_at(i)

	# start whatever fits
	for i in GameConfig.total_lab_lanes():
		if lanes[i] != null or queue.is_empty():
			continue
		_start(i, queue.pop_front())

	# advance and retire
	for i in GameConfig.total_lab_lanes():
		var run = lanes[i]
		if run == null:
			continue
		run["t"] += delta
		# a flattened target stops being a wall, and stops inflating the damage
		# metric with hits on something that is already rubble
		var tg = run.get("target")
		if is_instance_valid(tg) and tg.hp <= 0.0:
			tg.queue_free()
		var c = run["creature"]          # untyped: it may already be freed
		if not is_instance_valid(c) or not c.alive:
			_finish(i, run, true)
		elif run["t"] >= GameConst.LAB_TIME:
			_finish(i, run, false)


## Where a run begins. A mirrored run starts at the far end and drives the other
## way, so that the same design can be measured as a right-hand machine.
func _lane_start_x(mirrored: bool) -> float:
	return (LANE_LENGTH - 800.0) if mirrored else 0.0


## Place something a given distance *in front of* the start, in whichever
## direction this run is travelling.
##
## The targets used to sit at fixed absolute x while only the creature's start
## was mirrored, so a mirrored run met its target after 4400 px instead of 1200
## — a different course entirely. Every mirrored measurement, including the
## handedness test built on top of them, was comparing two unlike things.
func _ahead(distance: float, mirrored: bool) -> float:
	return _lane_start_x(mirrored) + (-distance if mirrored else distance)


## A breakable target partway down each lane. Without something to hit, the lab
## can only ever measure locomotion, and any niche built around attacking is
## invisible to the search. Because it is destructible rather than solid, it
## also stops being a wall: a strong attacker smashes through and keeps going, a
## flyer goes over, and a weakling is simply stopped by it.
func _spawn_target(i: int, mirrored: bool) -> Tower:
	var t := Tower.new()
	t.lab = true
	t.team = 1
	t.manager = self
	t.beam_scale = GameConst.LAB_BEAM_SCALE
	t.beam_range = GameConst.LAB_BEAM_RANGE
	t.beam_push = GameConst.LAB_BEAM_PUSH
	t.body_size = Vector2(46.0, 130.0)
	add_child(t)
	t.hp = GameConst.LAB_TARGET_HP
	t.max_hp = GameConst.LAB_TARGET_HP
	var o := lane_origin(i) - global_position
	t.position = Vector2(_ahead(GameConst.LAB_TARGET_X, mirrored), o.y + 40.0 - 65.0)
	var col := CollisionShape2D.new()
	var r := RectangleShape2D.new()
	r.size = t.body_size
	col.shape = r
	t.add_child(col)
	return t


## A target that hovers out of reach of anything on wheels. The only ways to
## touch it are height, reach, or a shot — which is exactly what makes anti-air
## a distinct strategy rather than a stat.
func _spawn_air_target(i: int, mirrored: bool) -> Tower:
	var t := Tower.new()
	t.lab = true
	t.team = 1
	t.body_size = Vector2(70.0, 44.0)
	add_child(t)
	t.hp = GameConst.LAB_TARGET_HP
	t.max_hp = GameConst.LAB_TARGET_HP
	var o := lane_origin(i) - global_position
	t.position = Vector2(_ahead(GameConst.LAB_AIR_X, mirrored), o.y + GameConst.LAB_AIR_Y)
	var col := CollisionShape2D.new()
	var r := RectangleShape2D.new()
	r.size = t.body_size
	col.shape = r
	t.add_child(col)
	return t


func _start(i: int, job: Dictionary) -> void:
	var c := Creature.new()
	c.lab = true
	c.slot = job["slot"]
	add_child(c)
	# A mirrored run builds the machine as the right-hand side and starts it at
	# the far end, so it travels the other way. Same design, same lane, opposite
	# handedness — which is what a symmetric field has to deliver.
	var mirror: bool = job.get("mirrored", false)
	var origin := lane_origin(i) - position
	origin.x = _lane_start_x(mirror)
	c.build(job["genome"], 1 if mirror else 0, origin, self, origin.y + 40.0)
	lanes[i] = {
		"creature": c, "genome": job["genome"], "slot": job["slot"],
		"team": job["team"], "t": 0.0,
		"target": (null if job.get("clean", false) else _spawn_target(i, mirror)),
		"air": (null if job.get("clean", false) else _spawn_air_target(i, mirror)),
		"parts_total": (job["genome"] as Genome).parts.size(),
	}


## The lab score is simply how far it got, in units of 100 px, which puts it on
## the same numeric scale as the battle fitness it is blended with. Falling
## apart is its own punishment: a dismantled creature stops advancing.
func _finish(i: int, run: Dictionary, died: bool) -> void:
	var c = run["creature"]              # untyped: it may already be freed
	var advance := 0.0
	var height := 0.0
	var dmg := 0.0
	var ranged := 0.0
	var parts_left := 0
	var hp_frac := 0.0
	if is_instance_valid(c):
		advance = c.max_advance
		height = c.max_height
		dmg = c.damage_to_tower
		ranged = c.ranged_damage
		parts_left = c.parts.size()
		hp_frac = c.total_hp_fraction()
		c.queue_free()
	var air_dmg := 0.0
	var at = run.get("air")
	if is_instance_valid(at):
		air_dmg = GameConst.LAB_TARGET_HP - at.hp
		at.queue_free()
	var tgt = run.get("target")
	if is_instance_valid(tgt):
		tgt.queue_free()
	lanes[i] = null
	runs_done += 1
	# Structure remaining, measured in hit points rather than part count. Counting
	# parts punishes every addition equally — bolt on anything and the surviving
	# *fraction* falls — which made armour look identical to ballast.
	var integrity := hp_frac
	var score := minf(advance, GameConst.LAB_CAP) / 100.0 + 2.0 * integrity
	run_finished.emit(run["team"], run["slot"], run["genome"], score, {
		"advance": advance, "height": height, "parts": parts_left,
		"died": died, "speed": advance / GameConst.LAB_TIME,
		"lane": i, "t": run["t"], "reason": (run.get("why", "") if died else "timeup"),
		"dmg": minf(dmg, GameConst.LAB_TARGET_HP), "air": air_dmg,
		"ranged": minf(ranged, GameConst.LAB_TARGET_HP), "integrity": integrity,
		"cost": (run["genome"] as Genome).cost(),
	})


## A creature that dies mid-run reports here before it frees itself, so its
## distance is banked while the object is still readable.
## Cannons must work in the lab too, otherwise a ranged design measures as
## useless and the gunner niche can never be discovered.
func spawn_projectile(p_team: int, pos: Vector2, vel: Vector2, owner: Node, kind: int = 0) -> void:
	var b := CreaturePart.make_projectile(p_team, owner, true, kind)
	b.position = pos - global_position
	add_child(b)
	b.linear_velocity = vel
	_shots.append({"b": b, "t": GameConst.CANNON_LIFETIME})


func explode(at: Vector2, _team: int) -> void:
	for run in lanes:
		if run == null:
			continue
		for key in ["target", "air"]:
			var tg = run.get(key)
			if not is_instance_valid(tg):
				continue
			var d: float = at.distance_to(tg.global_position)
			if d <= GameConst.CHARGE_RADIUS:
				tg.take_damage(GameConst.CHARGE_DAMAGE * (1.0 - d / GameConst.CHARGE_RADIUS))


func on_creature_died(c: Creature) -> void:
	for i in GameConfig.total_lab_lanes():
		var run = lanes[i]
		if run != null and run["creature"] == c:
			run["why"] = c.death_reason
			_finish(i, run, true)
			return


func clear() -> void:
	for i in GameConfig.total_lab_lanes():
		var run = lanes[i]
		if run != null:
			var c = run["creature"]
			if is_instance_valid(c):
				c.queue_free()
			for k in ["target", "air"]:
				var tg = run.get(k)
				if is_instance_valid(tg):
					tg.queue_free()
			lanes[i] = null
	queue.clear()
