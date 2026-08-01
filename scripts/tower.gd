class_name Tower
extends StaticBody2D

## A fortress that prints money, crafts creatures and defends itself with a
## short-range kinetic beam. The beam does not just deal damage — it hits with
## a large impulse, so anything light gets thrown across the field.

@export var team: int = 0
@export var body_size: Vector2 = Vector2(130.0, 260.0)

var hp: float = GameConst.TOWER_HP
var max_hp: float = GameConst.TOWER_HP
var money: float = GameConst.MONEY_START
var manager: Node = null

var _beam_cd: float = 0.0
var _beam_fx: float = 0.0
var _beam_to: Vector2 = Vector2.ZERO
var total_damage_taken: float = 0.0   # cumulative this match; pickers read deltas
var money_spent: float = 0.0


var lab: bool = false
## Lab targets hit far harder than arena towers: the point of the proving
## ground is to create a survivability gradient in six seconds, and a beam that
## cannot strip an unarmoured part makes armour unmeasurable.
var beam_scale: float = 1.0
## Lab targets engage only at contact range. At the arena's 320 px the beam
## locks onto whatever protrudes furthest and shoves the machine back before it
## can close, so every forward-mounted weapon measured as useless — the probe
## was ranking parts by how far they stick out, not by what they do.
var beam_range: float = GameConst.BEAM_RANGE
## Damage and knockback are separable, and in the lab they need to be: armour is
## only measurable if the beam hurts, but a full-strength shove just ranks parts
## by mass, since anything light is pushed out of contact before it can work.
var beam_push: float = 1.0

func _ready() -> void:
	if lab:
		collision_layer = GameConst.L_LAB
		collision_mask = GameConst.L_LAB_UNIT
	else:
		collision_layer = GameConst.L_TOWER_0 if team == 0 else GameConst.L_TOWER_1
		collision_mask = GameConst.L_UNIT_0 | GameConst.L_UNIT_1
	reset()


func reset() -> void:
	hp = GameConfig.tower_hp
	max_hp = GameConfig.tower_hp
	money = GameConst.MONEY_START
	money_spent = 0.0
	total_damage_taken = 0.0
	_beam_cd = 0.0
	_beam_fx = 0.0
	queue_redraw()


func muzzle() -> Vector2:
	return global_position + Vector2(GameConst.team_dir(team) * body_size.x * 0.5, -body_size.y * 0.30)


func tick(delta: float) -> void:
	money = minf(GameConst.MONEY_MAX, money + GameConfig.money_rate * delta)
	_beam_cd -= delta
	if _beam_fx > 0.0:
		_beam_fx -= delta
		queue_redraw()
	if _beam_cd <= 0.0:
		_fire_beam()


func can_afford(cost: float) -> bool:
	return money >= cost


func spend(cost: float) -> void:
	money -= cost
	money_spent += cost


func take_damage(amount: float) -> void:
	if hp <= 0.0:
		return
	hp = maxf(0.0, hp - amount)
	total_damage_taken += amount
	queue_redraw()


func _fire_beam() -> void:
	if manager == null or not is_instance_valid(manager):
		return
	var origin := muzzle()
	var best: CreaturePart = null
	var best_d := beam_range
	for entry in manager.creatures_of(1 - team):
		var c: Creature = entry
		if not is_instance_valid(c):
			continue
		for p in c.parts:
			if not is_instance_valid(p) or not p.alive:
				continue
			var d := origin.distance_to(p.global_position)
			if d < best_d:
				best_d = d
				best = p
	if best == null:
		return

	_beam_cd = GameConst.BEAM_COOLDOWN
	_beam_fx = 0.16
	_beam_to = best.global_position
	var hit_pos := best.global_position

	# Gather first, strike second: take_damage() can destroy a part, which
	# mutates the creature's part list out from under an in-flight loop.
	var struck: Array[CreaturePart] = []
	for entry in manager.creatures_of(1 - team):
		var c: Creature = entry
		if not is_instance_valid(c):
			continue
		for p in c.parts:
			if not is_instance_valid(p) or not p.alive:
				continue
			if p == best or hit_pos.distance_to(p.global_position) <= GameConst.BEAM_SPLASH:
				struck.append(p)

	# heavy-force kinetic strike: damage plus a serious shove
	for p in struck:
		if not is_instance_valid(p) or not p.alive:
			continue
		var falloff := 1.0 if p == best else 0.45
		var push := (p.global_position - origin).normalized()
		if push == Vector2.ZERO:
			push = Vector2(GameConst.team_dir(team), 0.0)
		push = (push + Vector2(0.0, -0.35)).normalized()
		p.apply_central_impulse(push * GameConst.BEAM_IMPULSE * falloff * beam_push)
		p.take_damage(GameConst.BEAM_DAMAGE * falloff * beam_scale, null)
	queue_redraw()


func _draw() -> void:
	var tint: Color = GameConst.TEAM_COLORS[team]
	var r := Rect2(-body_size.x * 0.5, -body_size.y * 0.5, body_size.x, body_size.y)
	draw_rect(r, Color(0.12, 0.13, 0.17))
	draw_rect(r, tint.darkened(0.25), false, 3.0)

	# crenellations
	var step := body_size.x / 4.0
	for i in 4:
		if i % 2 == 0:
			continue
		draw_rect(Rect2(r.position.x + step * i, r.position.y - 14.0, step, 14.0), tint.darkened(0.35))

	# hp bar
	var frac := clampf(hp / max_hp, 0.0, 1.0)
	var bw := body_size.x + 20.0
	var bar := Rect2(-bw * 0.5, -body_size.y * 0.5 - 42.0, bw, 14.0)
	draw_rect(bar, Color(0.08, 0.08, 0.10))
	draw_rect(Rect2(bar.position, Vector2(bar.size.x * frac, bar.size.y)),
		Color(0.35, 0.85, 0.45).lerp(Color(0.95, 0.30, 0.25), 1.0 - frac))
	draw_rect(bar, Color(0, 0, 0, 0.6), false, 1.0)

	# beam flash
	if _beam_fx > 0.0:
		var a := clampf(_beam_fx / 0.16, 0.0, 1.0)
		var from := to_local(muzzle())
		var to := to_local(_beam_to)
		draw_line(from, to, Color(tint.r, tint.g, tint.b, a), 7.0)
		draw_line(from, to, Color(1, 1, 1, a * 0.9), 2.0)
		draw_circle(to, GameConst.BEAM_SPLASH * 0.5 * a, Color(1, 1, 1, a * 0.25))
