class_name PickerAgent
extends RefCounted

## The tower's brain. Every DECISION_INTERVAL it looks at the battlefield *and*
## at fixed-width descriptors of the ten recipes currently on the workbench,
## then either commissions one of them or holds onto its money. Picking a recipe
## it cannot yet pay for means "bank towards this one".
##
## Trained with PPO. Keeping all ten designs in circulation takes three things,
## in descending order of how much they actually matter:
##
##   1. NOT MASKING ON AFFORDABILITY (see build_mask). This is the big one. Hard
##      -masking unaffordable recipes lets cheap ones drain the bank on sight,
##      so expensive ones sit at ~1% legality and are structurally unreachable.
##   2. A UNIFORM FLOOR INSIDE THE POLICY (see PPO.explore_floor), which makes
##      minimum coverage a guarantee rather than a hope.
##   3. AN ENTROPY BONUS, which only nudges: once advantages are normalised it
##      is orders of magnitude weaker than the policy gradient.
##
## 2 and 3 are both driven by a closed loop on measured design usage, so they
## relax on their own once coverage is healthy.

const USAGE_DECAY := 0.985
const ENT_MIN := 0.004
const ENT_MAX := 0.25


## The exploration floor is the thing that actually guarantees coverage; the
## entropy bonus only nudges. Both are driven off measured design usage, and
## the steps are big enough to matter within a handful of matches rather than
## the ~30 it took a x1.08 nudge to move the coefficient one order of magnitude.
const FLOOR_MIN := 0.08
const FLOOR_MAX := 0.40
const FLOOR_STEP := 0.03
const ENT_UP := 1.25
const ENT_DOWN := 0.96

var ppo: PPO
var evo: Evolver

var usage: PackedFloat32Array = PackedFloat32Array()
var spawn_counts: PackedInt32Array = PackedInt32Array()
var last_probs: PackedFloat32Array = PackedFloat32Array()
var last_action: int = GameConfig.act_hold()


# reward watermarks

var reward_ema: float = 0.0
var match_return: float = 0.0
var wins: int = 0
var losses: int = 0
var draws: int = 0
## The same record split by which end of the field it was earned on. A policy
## now plays both, so the totals average the two and cannot tell you whether it
## is genuinely strong or merely comfortable on one side.
var side_wins: PackedInt32Array = PackedInt32Array([0, 0])
var side_losses: PackedInt32Array = PackedInt32Array([0, 0])
var side_draws: PackedInt32Array = PackedInt32Array([0, 0])
var holds: int = 0
var builds: int = 0
var saves: int = 0   # decisions spent banking for something not yet affordable
var slots_reseeded: int = 0


func _init(p_seed: int = 0) -> void:
	ppo = PPO.new(GameConfig.obs_dim(), GameConfig.n_actions(), 48)
	evo = Evolver.new(p_seed)
	usage.resize(GameConfig.n_slots)
	usage.fill(1.0 / float(GameConfig.n_slots))
	spawn_counts.resize(GameConfig.n_slots)
	spawn_counts.fill(0)
	last_probs.resize(GameConfig.n_actions())
	last_probs.fill(1.0 / float(GameConfig.n_actions()))



# ------------------------------------------------------------- observations

func _usage_share(i: int) -> float:
	var total := 0.0
	for v in usage:
		total += v
	return usage[i] / maxf(total, 1.0e-6)


func usage_entropy() -> float:
	var total := 0.0
	for v in usage:
		total += v
	var e := 0.0
	for v in usage:
		var p := v / maxf(total, 1.0e-6)
		if p > 1.0e-9:
			e -= p * log(p)
	return e


func build_obs(mgr: Node, team: int) -> PackedFloat32Array:
	var obs := MLP._alloc(GameConfig.obs_dim())
	var own: Tower = mgr.towers[team]
	var foe: Tower = mgr.towers[1 - team]
	var mine: Array = mgr.creatures_of(team)
	var theirs: Array = mgr.creatures_of(1 - team)

	obs[0] = clampf(own.money / 300.0, 0.0, 2.5)
	obs[1] = clampf(foe.money / 300.0, 0.0, 2.5)
	obs[2] = own.hp / own.max_hp
	obs[3] = foe.hp / foe.max_hp
	obs[4] = float(mine.size()) / float(GameConfig.max_units)
	obs[5] = float(theirs.size()) / float(GameConfig.max_units)
	obs[6] = mgr.mean_progress(team)
	obs[7] = mgr.mean_progress(1 - team)
	obs[8] = mgr.frontline(team)
	obs[9] = mgr.frontline(1 - team)
	obs[10] = clampf(mgr.team_mass(team) / 40.0, 0.0, 2.0)
	obs[11] = clampf(mgr.team_mass(1 - team) / 40.0, 0.0, 2.0)
	obs[12] = clampf(mgr.match_time / GameConfig.match_time, 0.0, 1.0)
	obs[13] = mgr.threat_distance(team)
	obs[14] = mgr.threat_distance(1 - team)
	obs[15] = tanh(reward_ema)

	var affordable := 0
	var cheapest := 1.0e9
	for i in GameConfig.n_slots:
		var c := evo.cost_of(i)
		cheapest = minf(cheapest, c)
		if own.can_afford(c):
			affordable += 1
	obs[16] = float(affordable) / float(GameConfig.n_slots)
	obs[17] = clampf(cheapest / maxf(own.money, 1.0), 0.0, 3.0)
	obs[18] = usage_entropy() / log(float(GameConfig.n_slots))
	obs[19] = 1.0

	var base := GameConst.GLOBAL_OBS
	for i in GameConfig.n_slots:
		var f := evo.slot_features(i, own.money, _usage_share(i))
		for k in GameConst.SLOT_OBS:
			obs[base + k] = f[k]
		base += GameConst.SLOT_OBS
	return obs


## Legality is about *space on the field*, not about the bank balance.
##
## Masking out anything unaffordable looks sensible and is a trap: cheap recipes
## get built the instant money appears, which pins the bank below the price of
## the expensive ones permanently. Those slots then sit at ~1% legality, never
## get picked, never get evaluated, and never improve — a rich-get-poorer
## spiral that no amount of entropy bonus can escape, because exploration mass
## is only ever spread over *legal* actions.
##
## So an unaffordable recipe stays selectable, and choosing it means "bank
## money towards this". That is cost management, which is the skill the tower
## is supposed to be learning anyway.
func build_mask(mgr: Node, team: int) -> PackedFloat32Array:
	var mask := MLP._alloc(GameConfig.n_actions())
	var live: Array = mgr.creatures_of(team)
	var room: bool = live.size() < GameConfig.max_units
	for i in GameConfig.n_slots:
		mask[i] = 1.0 if room else 0.0
	mask[GameConfig.act_hold()] = 1.0
	return mask


## A reseeded slot holds a different machine, so the policy's learned preference
## for that action is stale — and confidently so. Reset just that action's output
## weights and its usage history; hidden layer, critic and other actions stand.
func _drain_slot_resets() -> void:
	if evo.pending_resets.is_empty():
		return
	for i in evo.pending_resets:
		ppo.actor.reset_output(i)
		usage[i] = 1.0 / float(GameConfig.n_slots)
		spawn_counts[i] = 0
		slots_reseeded += 1
	evo.pending_resets.clear()


# --------------------------------------------------------------------- seats

## A brain can be seated in several arenas at once. Everything that is *about
## the brain* — the policy, the workshop, usage statistics — is shared; every
## thing that is *about one match in progress* lives here, one per arena.
static func new_seat() -> Dictionary:
	return {"timer": 0.0, "pending": false, "obs": null, "mask": null,
		"action": 0, "logp": 0.0, "value": 0.0, "reward": 0.0,
		"own_taken": 0.0, "foe_taken": 0.0, "kills": 0, "losses": 0, "front": 0.0,
		"traj": PPO.new_trajectory(), "return": 0.0, "decided": false}


func reset_seat(seat: Dictionary) -> void:
	seat["timer"] = 0.0
	seat["pending"] = false
	seat["decided"] = false
	seat["reward"] = 0.0
	seat["own_taken"] = 0.0
	seat["foe_taken"] = 0.0
	seat["kills"] = 0
	seat["losses"] = 0
	seat["front"] = 0.0
	seat["return"] = 0.0
	seat["traj"] = PPO.new_trajectory()


# ------------------------------------------------------------------ rewards

func _drain_reward(arena: Node, side: int, seat: Dictionary) -> float:
	var own: Tower = arena.towers[side]
	var foe: Tower = arena.towers[1 - side]
	var r := 0.0
	r += (foe.total_damage_taken - float(seat["foe_taken"])) * 0.020
	r -= (own.total_damage_taken - float(seat["own_taken"])) * 0.020
	seat["foe_taken"] = foe.total_damage_taken
	seat["own_taken"] = own.total_damage_taken

	var k: int = arena.kills[side]
	var l: int = arena.kills[1 - side]
	r += float(k - int(seat["kills"])) * 0.60
	r -= float(l - int(seat["losses"])) * 0.15
	seat["kills"] = k
	seat["losses"] = l

	var front: float = arena.best_front[side]
	if front > float(seat["front"]):
		r += (front - float(seat["front"])) * 1.5
		seat["front"] = front
	return r


# ------------------------------------------------------------------ acting

## Phase one of a tick: look at the world and choose, but change nothing.
##
## Deciding and acting are separate calls because both seats in an arena run off
## the same clock, so they always decide on the same tick. Whoever went first
## used to spawn its unit before the other built its observation, handing the
## second mover a systematically fresher picture of the field every single
## decision. Splitting the two phases means both sides read the same world.
func step(delta: float, arena: Node, side: int, seat: Dictionary) -> void:
	_drain_slot_resets()
	seat["reward"] = float(seat["reward"]) + _drain_reward(arena, side, seat)
	seat["timer"] = float(seat["timer"]) - delta
	if float(seat["timer"]) > 0.0:
		return
	seat["timer"] = float(seat["timer"]) + GameConst.DECISION_INTERVAL
	_decide(arena, side, seat)
	seat["decided"] = true


## Phase two: carry out whatever step() settled on. The two sides never
## interact here — spawn room and the bank are both per-side — so the order
## these are called in carries no advantage.
func commit(arena: Node, side: int, seat: Dictionary) -> void:
	if not bool(seat["decided"]):
		return
	seat["decided"] = false
	var action := int(seat["action"])
	if action == GameConfig.act_hold():
		holds += 1
	elif arena.spawn_creature(side, action):
		builds += 1
		for i in GameConfig.n_slots:
			usage[i] *= USAGE_DECAY
		usage[action] += 1.0 - USAGE_DECAY
		spawn_counts[action] += 1
	else:
		saves += 1


func _decide(arena: Node, side: int, seat: Dictionary) -> void:
	if bool(seat["pending"]):
		PPO.record(seat["traj"], seat["obs"], seat["mask"], int(seat["action"]),
			float(seat["logp"]), float(seat["value"]), float(seat["reward"]), 0.0)
		seat["return"] = float(seat["return"]) + float(seat["reward"])
		reward_ema = lerpf(reward_ema, float(seat["reward"]), 0.05)
		seat["reward"] = 0.0

	var obs := build_obs(arena, side)
	var mask := build_mask(arena, side)
	var res := ppo.act(obs, mask)
	last_probs = res["probs"]
	last_action = int(res["action"])

	seat["obs"] = obs
	seat["mask"] = mask
	seat["action"] = last_action
	seat["logp"] = float(res["logp"])
	seat["value"] = float(res["value"])
	seat["pending"] = true


## Close this seat's episode and hand its trajectory to the shared learner.
func end_match(arena: Node, side: int, seat: Dictionary, outcome: int) -> void:
	seat["reward"] = float(seat["reward"]) + _drain_reward(arena, side, seat)
	var terminal := 0.0
	if outcome > 0:
		terminal = 12.0 + 8.0 * (1.0 - clampf(arena.match_time / GameConfig.match_time, 0.0, 1.0))
		wins += 1
		side_wins[side] += 1
	elif outcome < 0:
		terminal = -12.0
		losses += 1
		side_losses[side] += 1
	else:
		var own: Tower = arena.towers[side]
		var foe: Tower = arena.towers[1 - side]
		terminal = 6.0 * ((own.hp - foe.hp) / maxf(GameConfig.tower_hp, 1.0))
		terminal += 4.0 * (arena.best_front[side] - arena.best_front[1 - side])
		draws += 1
		side_draws[side] += 1
	seat["reward"] = float(seat["reward"]) + terminal

	if bool(seat["pending"]):
		PPO.record(seat["traj"], seat["obs"], seat["mask"], int(seat["action"]),
			float(seat["logp"]), float(seat["value"]), float(seat["reward"]), 1.0)
		seat["return"] = float(seat["return"]) + float(seat["reward"])
		seat["pending"] = false
	match_return = float(seat["return"])
	ppo.submit(seat["traj"], 0.0)
	reset_seat(seat)
	_adapt_entropy()


func _adapt_entropy() -> void:
	var target := GameConfig.entropy_target * log(float(GameConfig.n_slots))
	if usage_entropy() < target:
		ppo.ent_coef = minf(ENT_MAX, ppo.ent_coef * ENT_UP)
		ppo.explore_floor = minf(FLOOR_MAX, ppo.explore_floor + FLOOR_STEP)
	else:
		ppo.ent_coef = maxf(ENT_MIN, ppo.ent_coef * ENT_DOWN)
		ppo.explore_floor = maxf(FLOOR_MIN, ppo.explore_floor - FLOOR_STEP * 0.5)


# ------------------------------------------------------------------ standings

func played() -> int:
	return wins + losses + draws


## Points-per-match over both seats, on 0..1. A draw counts half, which stops a
## policy that has learned to stall from reading the same as one that loses.
## Below a handful of matches there is nothing to measure, so it reports par.
func strength() -> float:
	var n := played()
	if n < 4:
		return 0.5
	return (float(wins) + 0.5 * float(draws)) / float(n)


## The same figure for one end of the field. Comparing the two is the cheapest
## check that the arena is not handed: a policy that plays both sides equally
## often should score about the same on each.
func side_strength(side: int) -> float:
	var n := side_wins[side] + side_losses[side] + side_draws[side]
	if n < 4:
		return 0.5
	return (float(side_wins[side]) + 0.5 * float(side_draws[side])) / float(n)


# --------------------------------------------------------------- persistence

func to_dict() -> Dictionary:
	return {
		"ppo": ppo.to_dict(), "evo": evo.to_dict(), "usage": usage,
		"spawns": spawn_counts, "wins": wins, "losses": losses, "draws": draws,
		"side_wins": side_wins, "side_losses": side_losses, "side_draws": side_draws,
		"reward_ema": reward_ema,
	}


## All or nothing. A save made with a different number of designs has a
## differently-shaped brain, and applying half of it left the usage histogram
## sized for the old configuration — which then reported a design-usage entropy
## higher than the new slot count can mathematically produce.
func load_dict(d: Dictionary) -> bool:
	var ok := ppo.load_dict(d.get("ppo", {}))
	ok = evo.load_dict(d.get("evo", {})) and ok
	if not ok:
		return false
	var u: PackedFloat32Array = d.get("usage", PackedFloat32Array())
	if u.size() == GameConfig.n_slots:
		usage = u
	var sp: PackedInt32Array = d.get("spawns", PackedInt32Array())
	if sp.size() == GameConfig.n_slots:
		spawn_counts = sp
	wins = int(d.get("wins", 0))
	losses = int(d.get("losses", 0))
	draws = int(d.get("draws", 0))
	# Packed arrays copy on assignment, so each of these has to be restored by
	# name rather than through a loop over references.
	var sw: PackedInt32Array = d.get("side_wins", PackedInt32Array())
	if sw.size() == 2:
		side_wins = sw
	var sl: PackedInt32Array = d.get("side_losses", PackedInt32Array())
	if sl.size() == 2:
		side_losses = sl
	var sd: PackedInt32Array = d.get("side_draws", PackedInt32Array())
	if sd.size() == 2:
		side_draws = sd
	reward_ema = float(d.get("reward_ema", 0.0))
	return ok
