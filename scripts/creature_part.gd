class_name CreaturePart
extends RigidBody2D

## One limb/plate/wheel of a creature.
##
## All combat damage in the game is produced right here, from momentum:
##   impulse = reduced_mass * closing_speed_at_the_contact_point
## which is then scaled by the attacker's lethality and the victim's toughness.
## Nothing has an "attack stat" — a spike is deadly because it is light, hard
## and gets swung fast, and armour survives because it is heavy and tough.

var ptype: int = GameConst.BRACE
var team: int = 0
var creature: Node = null            # owning Creature (untyped: avoids a cycle)
var lab: bool = false                # under isolated test rather than in battle

var hp: float = 10.0
var max_hp: float = 10.0
var dmg_mult: float = 1.0
var tangent: float = 0.1
var toughness: float = 1.0

var half_len: float = 10.0
var half_thick: float = 10.0
var is_round: bool = false
var base_color: Color = Color.WHITE

# motor state, driven by Creature
var motor: int = GameConst.M_NONE
var amp: float = 0.0
var freq: float = 1.0
var phase: float = 0.0
var rest_rel_angle: float = 0.0
var parent_part: CreaturePart = null
var drag: float = 0.0                # anisotropic air resistance
var buoyancy: float = 0.0            # lift per 1000 px^2 of envelope
var area: float = 100.0
var motor_clock: float = 0.0         # for periodic actuators
var spin_dir: float = 1.0
var touching: bool = false           # in contact with anything this tick
var projectile: bool = false
var shot: int = GameConst.SHOT_FLAT
var hooked: CreaturePart = null      # what a hook is currently gripping
var is_projectile_tether: bool = false
var life: float = 0.0                # projectiles only

var alive: bool = true
var _cooldowns: Dictionary = {}      # instance_id -> seconds left


func setup(gene: Dictionary, p_team: int, owner_creature: Node, in_lab: bool = false) -> void:
	lab = in_lab
	var d: Dictionary = GameConst.PART_DEFS[gene["type"]]
	ptype = int(gene["type"])
	team = p_team
	creature = owner_creature

	var area_v := GameConst.part_area(gene)
	var area := area_v
	self.area = area_v
	is_round = d["round"]
	half_len = float(gene["len"]) * 0.5
	half_thick = (half_len if is_round else float(gene["thick"]) * 0.5)

	max_hp = maxf(4.0, GameConst.HP_PER_AREA * area * float(d["hp"]))
	hp = max_hp
	dmg_mult = d["dmg"]
	tangent = d["tangent"]
	toughness = maxf(0.2, float(d["hp"]))
	base_color = d["color"]

	motor = int(d["motor"])
	drag = float(d.get("drag", 0.0))
	buoyancy = float(d.get("buoyancy", 0.0))
	shot = int(d.get("shot", GameConst.SHOT_FLAT))
	amp = float(gene["amp"])
	freq = float(gene["freq"])
	phase = float(gene["phase"])

	mass = maxf(0.02, float(d["density"]) * area / 1000.0)
	gravity_scale = d["grav"]
	physics_material_override = GameConst.material_for(ptype)
	can_sleep = false
	contact_monitor = true
	max_contacts_reported = 6
	continuous_cd = RigidBody2D.CCD_MODE_CAST_SHAPE
	if lab:
		# isolated: sees only the proving-ground floor, never the battle
		collision_layer = GameConst.L_LAB_UNIT
		collision_mask = GameConst.L_LAB
	else:
		collision_layer = GameConst.unit_layer(team)
		collision_mask = GameConst.unit_mask(team)

	var col := CollisionShape2D.new()
	if is_round:
		var c := CircleShape2D.new()
		c.radius = half_len
		col.shape = c
	else:
		var r := RectangleShape2D.new()
		r.size = Vector2(half_len * 2.0, half_thick * 2.0)
		col.shape = r
	add_child(col)


## A cannon shell. Deliberately not special-cased: it is an ordinary part, so it
## deals damage through the same momentum rules as a swung blade, and it can be
## shot down or blocked by armour like anything else.
static func make_projectile(p_team: int, owner: Node, in_lab: bool, kind: int = 0) -> CreaturePart:
	var b := CreaturePart.new()
	var r := GameConst.PROJECTILE_SIZE
	b.projectile = true
	b.lab = in_lab
	b.team = p_team
	b.creature = owner
	b.ptype = GameConst.SPIKE
	b.is_projectile_tether = kind == GameConst.SHOT_TETHER
	b.is_round = true
	b.half_len = r
	b.half_thick = r
	b.area = PI * r * r
	b.max_hp = 12.0
	b.hp = 12.0
	b.shot = kind
	b.dmg_mult = float(GameConst.SHOT_DMG[kind])
	b.tangent = 0.1
	b.toughness = 0.6
	b.base_color = Color(1.0, 0.92, 0.55)
	b.mass = GameConst.PROJECTILE_DENSITY * b.area / 1000.0
	b.gravity_scale = float(GameConst.SHOT_GRAVITY[kind])
	b.can_sleep = false
	b.contact_monitor = true
	b.max_contacts_reported = 4
	b.continuous_cd = RigidBody2D.CCD_MODE_CAST_SHAPE
	if in_lab:
		b.collision_layer = GameConst.L_LAB_UNIT
		b.collision_mask = GameConst.L_LAB
	else:
		b.collision_layer = GameConst.unit_layer(p_team)
		b.collision_mask = GameConst.unit_mask(p_team)
	var col := CollisionShape2D.new()
	var cs := CircleShape2D.new()
	cs.radius = r
	col.shape = cs
	b.add_child(col)
	return b


func _ready() -> void:
	queue_redraw()


func _draw() -> void:
	var team_tint: Color = GameConst.TEAM_COLORS[team]
	var body_col: Color = base_color.lerp(team_tint, 0.28)
	if is_round:
		draw_circle(Vector2.ZERO, half_len, body_col)
		draw_arc(Vector2.ZERO, half_len, 0.0, TAU, 20, body_col.darkened(0.5), 2.0)
		# spoke so rotation is legible
		draw_line(Vector2.ZERO, Vector2(half_len * 0.85, 0.0), body_col.darkened(0.55), 2.0)
	else:
		var r := Rect2(-half_len, -half_thick, half_len * 2.0, half_thick * 2.0)
		if ptype == GameConst.SPIKE:
			var pts := PackedVector2Array([
				Vector2(-half_len, -half_thick), Vector2(half_len, 0.0),
				Vector2(-half_len, half_thick)])
			draw_colored_polygon(pts, body_col)
			draw_polyline(pts + PackedVector2Array([pts[0]]), body_col.darkened(0.5), 1.5)
		elif ptype == GameConst.BLADE or ptype == GameConst.SPINNER:
			var pts2 := PackedVector2Array([
				Vector2(-half_len, -half_thick), Vector2(half_len, -half_thick * 0.25),
				Vector2(half_len, half_thick * 0.25), Vector2(-half_len, half_thick)])
			draw_colored_polygon(pts2, body_col)
			draw_polyline(pts2 + PackedVector2Array([pts2[0]]), body_col.darkened(0.5), 1.5)
		else:
			draw_rect(r, body_col)
			draw_rect(r, body_col.darkened(0.5), false, 2.0)
	if ptype == GameConst.CORE:
		draw_circle(Vector2.ZERO, minf(half_len, half_thick) * 0.45, team_tint)
	elif ptype == GameConst.BOLTER or ptype == GameConst.MORTAR:
		draw_rect(Rect2(half_len * 0.4, -half_thick * 0.35, half_len * 0.9, half_thick * 0.7),
			body_col.darkened(0.45))
	elif ptype == GameConst.GYRO:
		draw_arc(Vector2.ZERO, half_len * 0.55, 0.0, TAU, 14, body_col.darkened(0.5), 3.0)
	elif ptype == GameConst.CHARGE:
		draw_circle(Vector2.ZERO, half_len * 0.4, Color(0.2, 0.1, 0.1))
	elif ptype == GameConst.ANCHOR or ptype == GameConst.BALLAST:
		draw_rect(Rect2(-half_len * 0.35, -half_thick * 0.5, half_len * 0.7, half_thick * 1.0),
			body_col.darkened(0.55))


func _refresh_tint() -> void:
	var f := clampf(hp / max_hp, 0.0, 1.0)
	self_modulate = Color(1.0, 1.0, 1.0).lerp(Color(1.0, 0.30, 0.25), 1.0 - f)


## Momentum-based contact resolution. Runs on both bodies independently, so
## each one only ever damages itself — no cross-body write races.
func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if not alive:
		return
	var dt: float = state.step
	if not _cooldowns.is_empty():
		for k in _cooldowns.keys():
			var t: float = _cooldowns[k] - dt
			if t <= 0.0:
				_cooldowns.erase(k)
			else:
				_cooldowns[k] = t

	var n := state.get_contact_count()
	touching = n > 0
	if n == 0:
		return
	var my_lv := state.linear_velocity
	var my_av := state.angular_velocity
	var my_c := global_position

	for i in n:
		var obj := state.get_contact_collider_object(i)
		if obj == null:
			continue
		var oid := obj.get_instance_id()
		var other_part: CreaturePart = obj as CreaturePart
		if motor == GameConst.M_HOOK and other_part != null and other_part.team != team:
			hooked = other_part
		if is_projectile_tether and other_part != null and other_part.team != team:
			# a harpoon does little damage; its job is to drag things down and
			# back, which is what makes it the answer to something airborne
			var pull := (my_c - other_part.global_position).normalized()
			if pull != Vector2.ZERO:
				other_part.apply_central_impulse(pull * GameConst.TETHER_PULL)
		var tower := obj as Tower
		if other_part != null and other_part.team == team:
			continue

		var other_dmg := GameConst.WORLD_DMG
		var other_tan := 0.05
		var other_mass := 1.0e9
		var v_other := Vector2.ZERO

		var cp := state.get_contact_local_position(i)
		var nrm := state.get_contact_local_normal(i)

		if other_part != null:
			other_dmg = other_part.dmg_mult
			other_tan = other_part.tangent
			other_mass = other_part.mass
			var r_o := cp - other_part.global_position
			v_other = other_part.linear_velocity + Vector2(-r_o.y, r_o.x) * other_part.angular_velocity
		elif tower != null:
			other_dmg = GameConst.TOWER_DMG

		# --- sustained pressure ------------------------------------------
		# A creature parked against a wall with its motors driving has no
		# closing speed at all, so momentum alone would make sieging
		# impossible. The solver already knows how hard the contact is being
		# pressed; anything beyond a few times the part's own weight grinds.
		var force := state.get_contact_impulse(i).length() / maxf(dt, 1.0e-5)
		var floor_n := maxf(GameConst.PRESSURE_FLOOR * mass * 980.0, GameConst.PRESSURE_MIN_N)
		var excess := minf(force - floor_n, GameConst.PRESSURE_CAP)
		if excess > 0.0:
			var attacker_p: Node = other_part.owner_creature() if other_part != null else null
			take_damage(excess * GameConst.PRESSURE_K * other_dmg / toughness * dt, attacker_p)
			if tower != null and tower.team != team:
				var td := excess * GameConst.PRESSURE_K * dmg_mult / GameConst.TOWER_TOUGH * dt
				tower.take_damage(td)
				if creature != null:
					creature.credit_damage(td, true, projectile)

		# --- impact ------------------------------------------------------
		if _cooldowns.has(oid):
			continue
		var r_s := cp - my_c
		var v_self := my_lv + Vector2(-r_s.y, r_s.x) * my_av
		var rel := v_self - v_other
		var vn := absf(rel.dot(nrm))
		var vt := absf(rel.dot(Vector2(-nrm.y, nrm.x)))

		# A weapon strikes with the momentum of the whole machine behind it, not
		# with its own mass. Pin joints transmit force, so a spike on a charging
		# chassis carries the chassis's momentum — using the part's own 0.18 kg
		# made every weapon hit softer than simply ramming with the hull, which
		# is why the balance probe showed weapons as dead weight.
		var my_eff := effective_mass()
		var their_eff := other_part.effective_mass() if other_part != null else other_mass
		var reduced := my_eff if their_eff > 1.0e8 else (my_eff * their_eff) / (my_eff + their_eff)

		# damage taken by me: their lethality, their slicing profile
		var eff_in := vn + other_tan * vt
		var raw_in := reduced * eff_in - GameConst.IMPACT_THRESHOLD
		# damage I deal: my lethality, my slicing profile
		var eff_out := vn + tangent * vt
		var raw_out := reduced * eff_out - GameConst.IMPACT_THRESHOLD

		if raw_in <= 0.0 and raw_out <= 0.0:
			continue
		_cooldowns[oid] = GameConst.HIT_COOLDOWN

		if raw_in > 0.0:
			var d_in := minf(raw_in * GameConst.DAMAGE_K * other_dmg / toughness, GameConst.MAX_HIT_DAMAGE)
			var attacker: Node = other_part.owner_creature() if other_part != null else null
			take_damage(d_in, attacker)

		if raw_out > 0.0 and tower != null and tower.team != team:
			var d_out := minf(
				raw_out * GameConst.DAMAGE_K * dmg_mult / GameConst.TOWER_TOUGH,
				GameConst.MAX_HIT_DAMAGE)
			tower.take_damage(d_out)
			if creature != null:
				creature.credit_damage(d_out, true, projectile)


## Mass that actually shows up in a collision: the whole machine when this part
## is bolted to one, its own mass when it is a loose projectile.
func effective_mass() -> float:
	if creature != null and is_instance_valid(creature) and not projectile:
		return maxf(creature.live_mass(), mass)
	return mass


## The owning creature, or null if it has already been freed.
func owner_creature() -> Node:
	if creature != null and is_instance_valid(creature):
		return creature
	return null


func take_damage(amount: float, attacker: Node = null) -> void:
	if not alive or amount <= 0.0:
		return
	if creature != null and is_instance_valid(creature):
		amount *= 1.0 - creature.shielding
	hp -= amount
	_refresh_tint()
	if creature != null:
		creature.record_incoming(attacker, amount)
	if attacker != null and is_instance_valid(attacker):
		attacker.credit_damage(amount, false)
	if hp <= 0.0:
		alive = false
		if creature != null:
			creature.on_part_destroyed(self)


func heal(amount: float) -> void:
	if not alive:
		return
	var before := hp
	hp = minf(max_hp, hp + amount)
	if hp != before:
		_refresh_tint()
