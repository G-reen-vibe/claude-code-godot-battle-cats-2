class_name PPO
extends RefCounted

## Clipped-surrogate PPO over a masked categorical policy, written out by hand.
##
## The update is sliced: begin_update() prepares the batch and update_step()
## consumes one minibatch, so training never stalls a frame for long.

var actor: MLP
var critic: MLP
var n_act: int
var n_obs: int

var gamma: float = 0.995
var lam: float = 0.95
var clip_eps: float = 0.2
var ent_coef: float = 0.02
var vf_coef: float = 0.5
var horizon: int = 192
var epochs: int = 3
var minibatch: int = 32

# rollout buffer: what seats are filling right now
var obs_buf: Array = []            # PackedFloat32Array
var mask_buf: Array = []           # PackedFloat32Array
var act_buf: PackedInt32Array = PackedInt32Array()
var logp_buf: PackedFloat32Array = PackedFloat32Array()
var adv_buf: PackedFloat32Array = PackedFloat32Array()
var ret_buf: PackedFloat32Array = PackedFloat32Array()

# training set: what the update in progress is sweeping over. Held separately
# so that episodes finishing mid-update land in a clean rollout buffer instead
# of being wiped when the update ends. A brain seated in two arenas submits
# often enough that the old shared buffer threw away a real share of them.
var _t_obs: Array = []
var _t_mask: Array = []
var _t_act: PackedInt32Array = PackedInt32Array()
var _t_logp: PackedFloat32Array = PackedFloat32Array()
var _t_adv: PackedFloat32Array = PackedFloat32Array()
var _t_ret: PackedFloat32Array = PackedFloat32Array()

# update state
var updating: bool = false
var _perm: PackedInt32Array = PackedInt32Array()
var _epoch: int = 0
var _cursor: int = 0

# diagnostics
var last_entropy: float = 0.0
var last_kl: float = 0.0
var last_value_loss: float = 0.0
var last_policy_loss: float = 0.0
var updates_done: int = 0

## Uniform probability mass reserved for exploration, spread over the legal
## actions. Adjusted by PickerAgent to track design-usage entropy.
var explore_floor: float = 0.22
var soft_entropy: float = 0.0        # entropy of the network's own distribution

var _probs: PackedFloat32Array       # mixture: what we sample and score
var _soft: PackedFloat32Array        # raw softmax: what the gradient flows into
var _dlogits: PackedFloat32Array
var _dv: PackedFloat32Array
var _rng := RandomNumberGenerator.new()


func _init(p_obs: int, p_act: int, hidden: int = 48) -> void:
	n_obs = p_obs
	n_act = p_act
	actor = MLP.new(p_obs, hidden, p_act, 6.0e-4, 0.05)
	critic = MLP.new(p_obs, hidden, 1, 1.2e-3, 1.0)
	_probs = MLP._alloc(p_act)
	_soft = MLP._alloc(p_act)
	_dlogits = MLP._alloc(p_act)
	_dv = MLP._alloc(1)
	_rng.randomize()


## Evaluate the policy for one observation.
##
## `_soft` is the raw masked softmax. `_probs` is the distribution we actually
## act on: the softmax mixed with a uniform floor over the legal actions,
##
##     pi(a) = (1 - eps) * softmax(a) + eps / n_legal
##
## The floor is the part that makes "no design is ever abandoned" a *guarantee*
## rather than a hope. A plain entropy bonus is ~500x weaker than the policy
## gradient once advantages are normalised, so it can slow a collapse but not
## prevent one; with a floor of eps, every legal recipe keeps at least
## eps/n_legal of the probability mass forever, no matter what the network
## wants. It is part of the policy, not a hack bolted on at sampling time: the
## stored log-prob and the gradient below both go through the mixture, so the
## importance ratios stay exactly correct.
func _policy(logits: PackedFloat32Array, mask: PackedFloat32Array) -> float:
	var maxv := -1.0e30
	var n_legal := 0
	for a in n_act:
		if mask[a] > 0.5:
			n_legal += 1
			if logits[a] > maxv:
				maxv = logits[a]
	if n_legal == 0:
		# nothing legal: fall back to uniform so we never divide by zero
		for a in n_act:
			_soft[a] = 1.0 / float(n_act)
			_probs[a] = _soft[a]
		return log(float(n_act))

	var sum := 0.0
	for a in n_act:
		if mask[a] > 0.5:
			var e := exp(clampf(logits[a] - maxv, -60.0, 0.0))
			_soft[a] = e
			sum += e
		else:
			_soft[a] = 0.0
	var inv := 1.0 / maxf(sum, 1.0e-12)
	var floor_each := explore_floor / float(n_legal)
	var ent := 0.0
	soft_entropy = 0.0
	for a in n_act:
		_soft[a] *= inv
		if _soft[a] > 1.0e-9:
			soft_entropy -= _soft[a] * log(_soft[a])
		_probs[a] = (1.0 - explore_floor) * _soft[a] + (floor_each if mask[a] > 0.5 else 0.0)
		if _probs[a] > 1.0e-9:
			ent -= _probs[a] * log(_probs[a])
	return ent


## Sample an action. Returns {action, logp, value, entropy, probs}.
func act(obs: PackedFloat32Array, mask: PackedFloat32Array) -> Dictionary:
	var logits := actor.forward(obs)
	var ent := _policy(logits, mask)
	var r := _rng.randf()
	var acc := 0.0
	var chosen := -1
	for a in n_act:
		acc += _probs[a]
		if r <= acc and _probs[a] > 0.0:
			chosen = a
			break
	if chosen < 0:
		for a in range(n_act - 1, -1, -1):
			if mask[a] > 0.5:
				chosen = a
				break
	if chosen < 0:
		chosen = n_act - 1
	var v := critic.forward(obs)[0]
	return {
		"action": chosen,
		"logp": log(maxf(_probs[chosen], 1.0e-9)),
		"value": v,
		"entropy": ent,
		"probs": PackedFloat32Array(_probs),
	}


## One brain can be seated in several arenas at once. Each seat collects its own
## trajectory and submits it whole, because GAE is a backwards recursion along a
## single episode — interleaving two arenas' transitions in one buffer and
## sweeping over it would propagate advantages across matches that have nothing
## to do with each other.
static func new_trajectory() -> Dictionary:
	return {"obs": [], "mask": [], "act": PackedInt32Array(),
		"logp": PackedFloat32Array(), "val": PackedFloat32Array(),
		"rew": PackedFloat32Array(), "done": PackedFloat32Array()}


static func record(t: Dictionary, obs: PackedFloat32Array, mask: PackedFloat32Array,
		action: int, logp: float, value: float, reward: float, done: float) -> void:
	(t["obs"] as Array).append(obs)
	(t["mask"] as Array).append(mask)
	var a: PackedInt32Array = t["act"]; a.append(action); t["act"] = a
	var l: PackedFloat32Array = t["logp"]; l.append(logp); t["logp"] = l
	var v: PackedFloat32Array = t["val"]; v.append(value); t["val"] = v
	var r: PackedFloat32Array = t["rew"]; r.append(reward); t["rew"] = r
	var d: PackedFloat32Array = t["done"]; d.append(done); t["done"] = d


## Fold a finished episode into the training buffer, computing its advantages
## along its own timeline.
func submit(t: Dictionary, last_value: float) -> void:
	var n: int = (t["obs"] as Array).size()
	if n == 0:
		return
	var rew: PackedFloat32Array = t["rew"]
	var val: PackedFloat32Array = t["val"]
	var done: PackedFloat32Array = t["done"]
	var adv := PackedFloat32Array()
	var ret := PackedFloat32Array()
	adv.resize(n)
	ret.resize(n)
	var gae := 0.0
	var next_v := last_value
	for i in range(n - 1, -1, -1):
		var nonterminal := 1.0 - done[i]
		var delta := rew[i] + gamma * next_v * nonterminal - val[i]
		gae = delta + gamma * lam * nonterminal * gae
		adv[i] = gae
		ret[i] = gae + val[i]
		next_v = val[i]
	for i in n:
		obs_buf.append((t["obs"] as Array)[i])
		mask_buf.append((t["mask"] as Array)[i])
		act_buf.append((t["act"] as PackedInt32Array)[i])
		logp_buf.append((t["logp"] as PackedFloat32Array)[i])
		adv_buf.append(adv[i])
		ret_buf.append(ret[i])


func ready() -> bool:
	return not updating and obs_buf.size() >= horizon


func begin_update() -> bool:
	var n := obs_buf.size()
	if n < minibatch or updating:
		return false
	# Hand the whole rollout over to the update and start a fresh buffer, so a
	# match that ends while this is running keeps its experience.
	_t_obs = obs_buf
	_t_mask = mask_buf
	_t_act = act_buf
	_t_logp = logp_buf
	_t_adv = adv_buf
	_t_ret = ret_buf
	obs_buf = []
	mask_buf = []
	act_buf = PackedInt32Array()
	logp_buf = PackedFloat32Array()
	adv_buf = PackedFloat32Array()
	ret_buf = PackedFloat32Array()

	var mean := 0.0
	for i in n:
		mean += _t_adv[i]
	mean /= float(n)
	var var_sum := 0.0
	for i in n:
		var d := _t_adv[i] - mean
		var_sum += d * d
	var sd := sqrt(var_sum / float(n)) + 1.0e-6
	for i in n:
		_t_adv[i] = (_t_adv[i] - mean) / sd

	_perm = PackedInt32Array()
	_perm.resize(n)
	for i in n:
		_perm[i] = i
	_shuffle()
	_epoch = 0
	_cursor = 0
	updating = true
	last_kl = 0.0
	last_entropy = 0.0
	last_value_loss = 0.0
	last_policy_loss = 0.0
	return true


func _shuffle() -> void:
	for i in range(_perm.size() - 1, 0, -1):
		var j := _rng.randi_range(0, i)
		var t := _perm[i]
		_perm[i] = _perm[j]
		_perm[j] = t


## Consume one minibatch. Returns true when the whole update has finished.
func update_step() -> bool:
	if not updating:
		return true
	var n := _perm.size()
	var stop := mini(_cursor + minibatch, n)
	var count := stop - _cursor
	if count <= 0:
		return _advance_epoch()

	actor.zero_grad()
	critic.zero_grad()
	var kl := 0.0
	var ent_sum := 0.0
	var vloss := 0.0
	var ploss := 0.0

	for k in range(_cursor, stop):
		var idx := _perm[k]
		var obs: PackedFloat32Array = _t_obs[idx]
		var mask: PackedFloat32Array = _t_mask[idx]
		var a := _t_act[idx]
		var adv := _t_adv[idx]
		var ret := _t_ret[idx]
		var old_logp := _t_logp[idx]

		var logits := actor.forward(obs)
		var hid := PackedFloat32Array(actor.h)
		var ent := _policy(logits, mask)
		var p_a := maxf(_probs[a], 1.0e-9)
		var new_logp := log(p_a)
		var ratio := exp(clampf(new_logp - old_logp, -12.0, 12.0))

		var use_grad := true
		if adv >= 0.0:
			if ratio > 1.0 + clip_eps:
				use_grad = false
		else:
			if ratio < 1.0 - clip_eps:
				use_grad = false
		var dobj_dlogp := (adv * ratio) if use_grad else 0.0

		# d log pi(a) / d z_j for the mixture pi = (1-eps)*softmax + eps*uniform.
		# The uniform part is constant in z, so only the softmax term survives:
		#   d pi(a)/dz_j = (1-eps) * s_a * (delta_aj - s_j)
		# which collapses to the textbook (delta_aj - s_j) when eps = 0.
		#
		# Note the consequence: for an action the network had all but written
		# off, s_a is tiny, so `chain` is small and a sample that only happened
		# because the floor forced it teaches the policy comparatively little.
		# That is the honest derivative, not an approximation. What keeps it
		# workable is the entropy bonus below acting on the softmax itself, so
		# s_a never actually collapses to zero while usage is being monitored.
		var soft_a := _soft[a]
		var chain := (1.0 - explore_floor) * soft_a / p_a
		for j in n_act:
			if mask[j] <= 0.5:
				_dlogits[j] = 0.0
				continue
			var indicator := 1.0 if j == a else 0.0
			var sj := _soft[j]
			var g := -dobj_dlogp * chain * (indicator - sj)
			# entropy bonus applied to the network's own distribution
			if sj > 1.0e-9:
				g += ent_coef * sj * (log(sj) + soft_entropy)
			_dlogits[j] = clampf(g, -10.0, 10.0)
		actor.backward(obs, hid, _dlogits)

		var v := critic.forward(obs)[0]
		var diff := v - ret
		_dv[0] = clampf(vf_coef * diff, -10.0, 10.0)
		critic.backward(obs, critic.h, _dv)

		kl += old_logp - new_logp
		ent_sum += ent
		vloss += 0.5 * diff * diff
		ploss += -adv * ratio

	var scale := 1.0 / float(count)
	actor.adam_step(scale)
	critic.adam_step(scale)

	last_kl = kl * scale
	last_entropy = ent_sum * scale
	last_value_loss = vloss * scale
	last_policy_loss = ploss * scale

	_cursor = stop
	if _cursor >= n:
		return _advance_epoch()
	return false


func _advance_epoch() -> bool:
	_epoch += 1
	_cursor = 0
	if _epoch >= epochs:
		_clear()
		updating = false
		updates_done += 1
		return true
	_shuffle()
	return false


## Release the finished training set. The live rollout buffer is untouched —
## anything that arrived during the update is still waiting there.
func _clear() -> void:
	_t_obs = []
	_t_mask = []
	_t_act = PackedInt32Array()
	_t_logp = PackedFloat32Array()
	_t_adv = PackedFloat32Array()
	_t_ret = PackedFloat32Array()


func to_dict() -> Dictionary:
	return {"actor": actor.to_dict(), "critic": critic.to_dict(),
		"ent_coef": ent_coef, "explore_floor": explore_floor, "updates": updates_done}


func load_dict(d: Dictionary) -> bool:
	var ok := actor.load_dict(d.get("actor", {})) and critic.load_dict(d.get("critic", {}))
	if ok:
		ent_coef = float(d.get("ent_coef", ent_coef))
		explore_floor = float(d.get("explore_floor", explore_floor))
		updates_done = int(d.get("updates", 0))
	return ok
