class_name Creature
extends Node2D

## A genome brought to life: rigid bodies pinned together, actuated by simple
## servos. It has no brain of its own — the intelligence sits in the tower that
## chose to build it and in the evolutionary search that shaped the recipe.

var team: int = 0
var slot: int = 0
var is_challenger: bool = false
var genome: Genome = null
var manager: Node = null
var dir: float = 1.0

var parts: Array[CreaturePart] = []
var joints: Array[PinJoint2D] = []
var part_joints: Dictionary = {}        # part instance_id -> Array[PinJoint2D]
var core: CreaturePart = null
var heart_count: int = 0
var drive_mass: float = 1.0
var initial_hp: float = 1.0
var power: float = 1.0                  # actuator multiplier from batteries
var shielding: float = 0.0              # fraction of incoming damage absorbed
var grounded: bool = false              # any part touching anything this tick
var lab: bool = false                   # under isolated test: no stall/expiry rules

var alive: bool = true
var age: float = 0.0
var clock: float = 0.0
var start_x: float = 0.0
var start_y: float = 0.0
var max_advance: float = 0.0
var damage_dealt: float = 0.0
var damage_to_tower: float = 0.0
var ranged_damage: float = 0.0
var max_height: float = 0.0
var kills: int = 0
var height_sum: float = 0.0
var height_n: int = 0
var incoming: Dictionary = {}           # attacker instance_id -> damage taken
var death_reason: String = ""
var _stall_timer: float = 0.0           # seconds since it last made progress
var _combat_timer: float = 999.0        # seconds since it last traded damage
var engaged_time: float = 0.0           # seconds spent actually in a fight


func build(g: Genome, p_team: int, origin: Vector2, mgr: Node,
		ground_y: float = GameConst.GROUND_Y) -> void:
	genome = g
	team = p_team
	manager = mgr
	dir = GameConst.team_dir(team)
	start_x = origin.x
	start_y = origin.y
	position = Vector2.ZERO

	var n := g.parts.size()
	var centers := PackedVector2Array()
	var rots := PackedFloat32Array()
	centers.resize(n)
	rots.resize(n)
	var anchors := PackedVector2Array()
	anchors.resize(n)

	for i in range(n):
		var gene: Dictionary = g.parts[i]
		var d: Dictionary = GameConst.PART_DEFS[gene["type"]]
		if i == 0:
			centers[0] = origin
			rots[0] = 0.0
			anchors[0] = origin
			continue

		var pi := int(gene["parent"])
		var pgene: Dictionary = g.parts[pi]
		var pdef: Dictionary = GameConst.PART_DEFS[pgene["type"]]

		# mirror the whole layout for the right-hand team
		var world_ang: float = float(gene["ang"]) if dir > 0.0 else PI - float(gene["ang"])
		var my_rot: float = world_ang + float(gene["rot"]) * dir

		var p_hl: float = float(pgene["len"]) * 0.5
		var p_ht: float = (p_hl if pdef["round"] else float(pgene["thick"]) * 0.5)
		var rel_p: float = world_ang - rots[pi]
		var r_par: float = p_hl if pdef["round"] else (p_hl * absf(cos(rel_p)) + p_ht * absf(sin(rel_p)))

		var attach: Vector2 = centers[pi] + Vector2(r_par * float(gene["dist"]), 0.0).rotated(world_ang)

		var c_hl: float = float(gene["len"]) * 0.5
		var c_ht: float = (c_hl if d["round"] else float(gene["thick"]) * 0.5)
		var rel_c: float = world_ang - my_rot
		var r_child: float = c_hl if d["round"] else (c_hl * absf(cos(rel_c)) + c_ht * absf(sin(rel_c)))

		centers[i] = attach + Vector2(r_child, 0.0).rotated(world_ang)
		rots[i] = my_rot
		# wheels pivot about their axle, everything else about where it meets
		anchors[i] = centers[i] if d["round"] and int(d["motor"]) == GameConst.M_SPIN else attach

	# lift the whole assembly so nothing spawns buried in the terrain
	var lowest := -1.0e9
	for i in range(n):
		var gene2: Dictionary = g.parts[i]
		var d2: Dictionary = GameConst.PART_DEFS[gene2["type"]]
		var hl: float = float(gene2["len"]) * 0.5
		var ht: float = (hl if d2["round"] else float(gene2["thick"]) * 0.5)
		lowest = maxf(lowest, centers[i].y + sqrt(hl * hl + ht * ht))
	var overlap: float = lowest - (ground_y - 8.0)
	if overlap > 0.0:
		var shift := Vector2(0.0, -overlap)
		for i in range(n):
			centers[i] += shift
			anchors[i] += shift

	# instantiate bodies
	for i in range(n):
		var gene: Dictionary = g.parts[i]
		var part := CreaturePart.new()
		part.setup(gene, team, self, lab)
		part.position = centers[i]
		part.rotation = rots[i]
		part.name = "P%d" % i
		add_child(part)
		parts.append(part)
		part_joints[part.get_instance_id()] = []
		if gene["type"] == GameConst.MENDER:
			heart_count += 1
	core = parts[0]
	# Anchor the origin to where the machine actually *is*, in the same frame
	# the per-tick measurements use. Mixing the caller's local origin with a
	# global centroid silently offsets every distance and height by the parent
	# node's position.
	var c0 := Vector2.ZERO
	for pp in parts:
		c0 += pp.global_position
	c0 /= float(parts.size())
	start_x = c0.x
	start_y = c0.y
	drive_mass = maxf(0.5, g.total_mass())
	initial_hp = 0.0
	for pp in parts:
		initial_hp += pp.max_hp
	power = 1.0 + 0.0
	shielding = 0.0

	# pin them together
	for i in range(1, n):
		var gene: Dictionary = g.parts[i]
		var pi := int(gene["parent"])
		var j := PinJoint2D.new()
		j.position = anchors[i]
		j.softness = 0.0
		j.disable_collision = true
		add_child(j)
		j.node_a = j.get_path_to(parts[pi])
		j.node_b = j.get_path_to(parts[i])
		joints.append(j)
		part_joints[parts[pi].get_instance_id()].append(j)
		part_joints[parts[i].get_instance_id()].append(j)

		parts[i].parent_part = parts[pi]
		parts[i].rest_rel_angle = rots[i] - rots[pi]


# ------------------------------------------------------------------- driving

func _physics_process(delta: float) -> void:
	if not alive:
		return
	clock += delta
	age += delta

	if heart_count > 0:
		var regen := GameConst.MEND_RATE * heart_count * delta
		for p in parts:
			if is_instance_valid(p) and p.alive:
				p.heal(regen / float(parts.size()))

	var cx := 0.0
	var cy := 0.0
	var live := 0
	for p in parts:
		if not is_instance_valid(p) or not p.alive:
			continue
		live += 1
		cx += p.global_position.x
		cy += p.global_position.y
		_drive(p, delta)

	if live == 0:
		_die("dismantled")
		return
	cx /= float(live)
	cy /= float(live)

	height_sum += GameConst.GROUND_Y - cy
	height_n += 1
	max_height = maxf(max_height, start_y - cy)
	var advance := (cx - start_x) * dir
	if advance > max_advance + GameConst.STALL_PROGRESS:
		max_advance = advance
		_stall_timer = 0.0
	else:
		max_advance = maxf(max_advance, advance)
		_stall_timer += delta
	_combat_timer += delta
	if _combat_timer < 2.0:
		engaged_time += delta

	if core == null or not is_instance_valid(core) or not core.alive:
		_die("core destroyed")
	elif lab:
		if cy > start_y + 900.0:
			_die("fell out of lane")
	elif cy > start_y + 900.0 or cx < -260.0 or cx > GameConst.ARENA_RIGHT + 260.0:
		# Relative to where this machine started, not to absolute world y.
		# Arenas are stacked 1700 apart, so an absolute floor of 1400 sat above
		# every arena but the first and killed their creatures on spawn.
		_die("out of bounds")
	elif age > GameConfig.creature_lifetime:
		_die("expired")
	elif _stall_timer > GameConst.STALL_TIMEOUT and _combat_timer > GameConst.STALL_COMBAT_GRACE:
		# it is neither advancing nor fighting; the tower stops sustaining it
		_die("stalled")


func _drive(p: CreaturePart, delta: float) -> void:
	if p.drag > 0.0:
		_apply_drag(p, delta)
	if p.buoyancy > 0.0:
		# straight up in world space, never rotated with the part
		p.apply_central_force(Vector2(0.0, -GameConst.BUOYANCY_K * p.buoyancy * p.area / 1000.0))
	match p.motor:
		GameConst.M_SPIN:
			var target := dir * p.amp * GameConst.WHEEL_MAX_SPIN
			var max_t := GameConst.WHEEL_TORQUE * drive_mass * p.half_len
			var t := clampf(GameConst.WHEEL_KP * (target - p.angular_velocity), -1.0, 1.0) * max_t
			p.apply_torque(t)
			_react(p, -t * GameConst.REACTION)
		GameConst.M_OSC:
			if p.parent_part == null or not is_instance_valid(p.parent_part) or not p.parent_part.alive:
				return
			var swing := dir * GameConst.LEG_SWING * p.amp * sin(TAU * p.freq * clock + p.phase)
			var target_rel := p.rest_rel_angle + swing
			var cur_rel := p.rotation - p.parent_part.rotation
			var err := wrapf(target_rel - cur_rel, -PI, PI)
			var rel_av := p.angular_velocity - p.parent_part.angular_velocity
			var max_t2 := GameConst.LEG_TORQUE * drive_mass * p.half_len
			var t2 := clampf(GameConst.LEG_KP * err - GameConst.LEG_KD * rel_av, -1.0, 1.0) * max_t2
			p.apply_torque(t2)
			_react(p, -t2 * GameConst.REACTION)
		GameConst.M_JET:
			var f := Vector2(GameConst.JET_FORCE * drive_mass * p.amp * power, 0.0).rotated(p.global_rotation)
			p.apply_central_force(f)

		GameConst.M_WING:
			# A wing is a limb that beats fast against strongly anisotropic air
			# resistance. The lift is not scripted: _apply_drag resists motion
			# across the blade far more than along it, so flapping down really
			# does push the creature up. Flap the wrong way and you go nowhere.
			if p.parent_part == null or not is_instance_valid(p.parent_part) or not p.parent_part.alive:
				return
			var sw := dir * GameConst.WING_SWING * p.amp * sin(TAU * p.freq * GameConst.WING_FLAP_RATE * clock + p.phase)
			var tgt := p.rest_rel_angle + sw
			var cur := p.rotation - p.parent_part.rotation
			var e := wrapf(tgt - cur, -PI, PI)
			var rav := p.angular_velocity - p.parent_part.angular_velocity
			var mt := GameConst.WING_TORQUE * drive_mass * p.half_len * power
			var tw := clampf(GameConst.LEG_KP * e - GameConst.LEG_KD * rav, -1.0, 1.0) * mt
			p.apply_torque(tw)
			_react(p, -tw * GameConst.REACTION)

		GameConst.M_ROTOR:
			# helicopter: spin hard, get lift along the rotor's own -y
			var rt := GameConst.ROTOR_TORQUE * drive_mass * p.half_len * power
			var spin := clampf(GameConst.WHEEL_KP * (dir * GameConst.ROTOR_SPIN * p.amp - p.angular_velocity),
				-1.0, 1.0) * rt
			p.apply_torque(spin)
			_react(p, -spin * GameConst.REACTION)
			var lift := GameConst.ROTOR_LIFT * (p.area / 1000.0) * absf(p.angular_velocity) * p.amp
			# Thrust follows the HUB, not the blade. Rotating it by the blade's
			# own orientation points it somewhere new every frame, so it
			# averages to nothing and the machine never leaves the ground.
			var hub: CreaturePart = p.parent_part
			if hub == null or not is_instance_valid(hub) or not hub.alive:
				hub = core
			if hub != null and is_instance_valid(hub):
				# The `dir` on the lift is what keeps a mirrored rotor pointing at
				# the sky. Mirroring a layout maps every angle to PI minus itself,
				# and rotating a vector by PI-a is the *negative* of reflecting it
				# — a reflection reverses handedness, a rotation cannot. That is
				# harmless for every other motor here because they all thrust
				# along their own local x, where the two sign errors cancel. This
				# is the one force built along local y, so it came out inverted:
				# a right-hand helicopter drove itself into the ground.
				p.apply_central_force(
					Vector2(0.0, -lift * dir).rotated(hub.global_rotation + p.rest_rel_angle))

		GameConst.M_CRAWL:
			p.motor_clock += delta
			var period := 1.0 / maxf(p.freq, 0.15)
			if p.motor_clock >= period:
				p.motor_clock -= period
				var imp := Vector2(GameConst.CRAWL_IMPULSE * drive_mass * p.amp * power, 0.0)
				p.apply_central_impulse(imp.rotated(p.global_rotation))
				if p.parent_part != null and is_instance_valid(p.parent_part) and p.parent_part.alive:
					p.parent_part.apply_central_impulse(-imp.rotated(p.global_rotation) * 0.5)

		GameConst.M_HOP:
			# a leg that stamps. Only fires while touching something, so it
			# cannot be used as a free-floating reaction drive.
			p.motor_clock += delta
			var hp_period := maxf(GameConst.HOP_MIN_PERIOD, 1.0 / maxf(p.freq, 0.15))
			if p.motor_clock >= hp_period and p.touching:
				p.motor_clock = 0.0
				p.apply_central_impulse(
					Vector2(GameConst.HOP_IMPULSE * drive_mass * p.amp * power, 0.0).rotated(p.global_rotation))

		GameConst.M_SPINNER:
			# a blade on a motor: needs no ground contact, so it works in the
			# air and while pinned against a tower
			var st := GameConst.SPINNER_TORQUE * drive_mass * p.half_len * power
			var sp := clampf(GameConst.WHEEL_KP * (dir * GameConst.SPINNER_SPIN * p.amp * p.spin_dir - p.angular_velocity),
				-1.0, 1.0) * st
			p.apply_torque(sp)
			_react(p, -sp * GameConst.REACTION * 0.5)

		GameConst.M_GUN:
			p.motor_clock += delta
			if p.motor_clock >= float(GameConst.SHOT_PERIOD[p.shot]) / maxf(p.freq, 0.4):
				p.motor_clock = 0.0
				_fire(p)

		GameConst.M_MEND:
			pass                       # handled in bulk above

		GameConst.M_HOOK:
			# grabs whatever it is touching and kills its momentum, which is how
			# a slow machine stops a fast one instead of being run over
			if p.touching and p.hooked != null and is_instance_valid(p.hooked) \
					and p.hooked.alive:
				p.hooked.linear_velocity *= 1.0 - GameConst.HOOK_BRAKE * delta * 4.0

		GameConst.M_GYRO:
			# keeps the machine the right way up, which is what makes tall and
			# top-heavy designs viable at all
			if core == null or not is_instance_valid(core) or not core.alive:
				return
			var ang := wrapf(core.rotation, -PI, PI)
			var gt := clampf(-GameConst.GYRO_KP * ang - GameConst.GYRO_KD * core.angular_velocity,
				-1.0, 1.0) * GameConst.GYRO_TORQUE * drive_mass * p.amp * power
			core.apply_torque(gt)


## Air resistance that is much stronger across a part than along it. Wings,
## balloons and shields have it; blocks do not. This is what makes flapping and
## gliding emerge rather than being special-cased.
func _apply_drag(p: CreaturePart, delta: float) -> void:
	var v := p.linear_velocity
	if not is_finite(v.x) or not is_finite(v.y):
		return
	var sp := v.length()
	if sp < 1.0:
		return
	var axis := Vector2.RIGHT.rotated(p.global_rotation)
	var across := v - axis * v.dot(axis)
	var a_sp := across.length()
	if a_sp < 0.5:
		return
	var f := -across * a_sp * p.drag * p.half_len * GameConst.DRAG_K
	# Quadratic drag under an explicit integrator will happily overshoot, flip
	# sign and blow up to infinity. Cap the force so one step can never remove
	# more than half the velocity it is opposing.
	var max_f := p.mass * a_sp / maxf(delta, 1.0e-5) * 0.5
	if f.length() > max_f:
		f = f.normalized() * max_f
	p.apply_central_force(f)


func _fire(p: CreaturePart) -> void:
	if manager == null or not is_instance_valid(manager) or not manager.has_method("spawn_projectile"):
		return
	# a lobbed shell is aimed upward so it arcs over whatever is in the way
	var elev: float = float(GameConst.SHOT_ELEVATION[p.shot]) * dir
	var aim := Vector2.RIGHT.rotated(p.global_rotation + elev)
	manager.spawn_projectile(team, p.global_position + aim * (p.half_len + 12.0),
		aim * float(GameConst.SHOT_SPEED[p.shot]), self, p.shot)


func _react(p: CreaturePart, torque: float) -> void:
	var par := p.parent_part
	if par != null and is_instance_valid(par) and par.alive:
		par.apply_torque(torque)


# ------------------------------------------------------------------ bookkeeping

func credit_damage(amount: float, to_tower: bool, ranged: bool = false) -> void:
	damage_dealt += amount
	_combat_timer = 0.0
	if to_tower:
		damage_to_tower += amount
	if ranged:
		ranged_damage += amount


func record_incoming(attacker: Node, amount: float) -> void:
	if attacker == null or not is_instance_valid(attacker):
		return
	# keyed by instance id, not by reference: attackers can die before we do
	var key := attacker.get_instance_id()
	incoming[key] = float(incoming.get(key, 0.0)) + amount
	_combat_timer = 0.0


func on_part_destroyed(p: CreaturePart) -> void:
	if p.ptype == GameConst.CHARGE and manager != null and is_instance_valid(manager) \
			and manager.has_method("explode"):
		manager.explode(p.global_position, team)
	var key := p.get_instance_id()
	if part_joints.has(key):
		for j in part_joints[key]:
			if is_instance_valid(j):
				j.node_a = NodePath()
				j.node_b = NodePath()
				j.queue_free()
				joints.erase(j)
		part_joints.erase(key)
	for other in parts:
		if is_instance_valid(other) and other.parent_part == p:
			other.parent_part = null
	parts.erase(p)
	p.queue_free()
	if p == core:
		core = null


## Called when the match ends while this creature is still alive: it still
## earned whatever it earned, so report it before the arena is cleared.
func retire() -> void:
	_die("recalled")


func _die(reason: String) -> void:
	if not alive:
		return
	alive = false
	death_reason = reason
	_award_kill()
	if manager != null and is_instance_valid(manager):
		manager.on_creature_died(self)
	queue_free()


## Whoever ground us down the most gets the kill.
func _award_kill() -> void:
	var best_id := 0
	var best_amount := 0.0
	for key in incoming.keys():
		var amount := float(incoming[key])
		if amount > best_amount and is_instance_id_valid(key):
			best_amount = amount
			best_id = key
	if best_id != 0 and best_amount > 8.0:
		var who = instance_from_id(best_id)
		if who != null and is_instance_valid(who):
			who.kills += 1


func centroid() -> Vector2:
	var c := Vector2.ZERO
	var n := 0
	for p in parts:
		if is_instance_valid(p) and p.alive:
			c += p.global_position
			n += 1
	return c / float(maxi(n, 1))


## Fraction of original structure still standing. Destroyed parts leave the
## list, so their loss has to be remembered separately or a creature that sheds
## everything would read as undamaged.
func total_hp_fraction() -> float:
	var cur := 0.0
	for p in parts:
		if is_instance_valid(p):
			cur += maxf(p.hp, 0.0)
	return clampf(cur / maxf(initial_hp, 1.0), 0.0, 1.0)


func live_mass() -> float:
	var m := 0.0
	for p in parts:
		if is_instance_valid(p) and p.alive:
			m += p.mass
	return m


## Behaviour characterisation used by the novelty search.
func behaviour() -> PackedFloat32Array:
	var b := PackedFloat32Array()
	b.resize(6)
	b[0] = clampf(max_advance / GameConst.FIELD_WIDTH, 0.0, 1.2)
	b[1] = clampf(damage_dealt / 400.0, 0.0, 1.5)
	b[2] = clampf(damage_to_tower / 400.0, 0.0, 1.5)
	b[3] = clampf(age / GameConst.CREATURE_MAX_AGE, 0.0, 1.0)
	b[4] = clampf((height_sum / float(maxi(height_n, 1))) / 200.0, -0.5, 1.5)
	b[5] = clampf(genome.total_mass() / 10.0, 0.0, 1.5)
	return b
