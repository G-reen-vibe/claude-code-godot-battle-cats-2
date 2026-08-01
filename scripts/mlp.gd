class_name MLP
extends RefCounted

## Tiny dense network: input -> tanh hidden -> linear output, with Adam.
## Deliberately hand-rolled and flat (PackedFloat32Array) so a full PPO update
## costs a few million multiply-adds and can be sliced across frames.
##
## NOTE: PackedArrays are copy-on-write value types in GDScript, so every
## in-place write below goes through a *member* variable. Nothing that mutates
## a tensor is factored out into a helper that takes it as an argument.

var n_in: int
var n_hid: int
var n_out: int

var W1: PackedFloat32Array
var b1: PackedFloat32Array
var W2: PackedFloat32Array
var b2: PackedFloat32Array

var gW1: PackedFloat32Array
var gb1: PackedFloat32Array
var gW2: PackedFloat32Array
var gb2: PackedFloat32Array

var mW1: PackedFloat32Array
var vW1: PackedFloat32Array
var mb1: PackedFloat32Array
var vb1: PackedFloat32Array
var mW2: PackedFloat32Array
var vW2: PackedFloat32Array
var mb2: PackedFloat32Array
var vb2: PackedFloat32Array

var h: PackedFloat32Array          # last hidden activation
var out: PackedFloat32Array        # last output
var _dh: PackedFloat32Array

var lr: float = 6.0e-4
var beta1: float = 0.9
var beta2: float = 0.999
var eps: float = 1.0e-8
var step_count: int = 0


func _init(p_in: int, p_hid: int, p_out: int, p_lr: float = 6.0e-4, out_scale: float = 1.0) -> void:
	n_in = p_in
	n_hid = p_hid
	n_out = p_out
	lr = p_lr

	W1 = _alloc(n_hid * n_in)
	b1 = _alloc(n_hid)
	W2 = _alloc(n_out * n_hid)
	b2 = _alloc(n_out)
	gW1 = _alloc(n_hid * n_in)
	gb1 = _alloc(n_hid)
	gW2 = _alloc(n_out * n_hid)
	gb2 = _alloc(n_out)
	mW1 = _alloc(n_hid * n_in); vW1 = _alloc(n_hid * n_in)
	mb1 = _alloc(n_hid); vb1 = _alloc(n_hid)
	mW2 = _alloc(n_out * n_hid); vW2 = _alloc(n_out * n_hid)
	mb2 = _alloc(n_out); vb2 = _alloc(n_out)
	h = _alloc(n_hid)
	out = _alloc(n_out)
	_dh = _alloc(n_hid)

	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var s1 := sqrt(6.0 / float(n_in + n_hid))
	for i in range(W1.size()):
		W1[i] = rng.randf_range(-s1, s1)
	var s2 := sqrt(6.0 / float(n_hid + n_out)) * out_scale
	for i in range(W2.size()):
		W2[i] = rng.randf_range(-s2, s2)


static func _alloc(n: int) -> PackedFloat32Array:
	var a := PackedFloat32Array()
	a.resize(n)
	a.fill(0.0)
	return a


func forward(x: PackedFloat32Array) -> PackedFloat32Array:
	var base := 0
	for j in n_hid:
		var s := b1[j]
		for i in n_in:
			s += W1[base + i] * x[i]
		h[j] = tanh(s)
		base += n_in
	base = 0
	for o in n_out:
		var s2 := b2[o]
		for j in n_hid:
			s2 += W2[base + j] * h[j]
		out[o] = s2
		base += n_hid
	return out


## Accumulate gradients for one sample. `hid` must be the hidden activation
## produced by forward() for that same `x`.
func backward(x: PackedFloat32Array, hid: PackedFloat32Array, dout: PackedFloat32Array) -> void:
	_dh.fill(0.0)
	var base := 0
	for o in n_out:
		var g := dout[o]
		if g != 0.0:
			gb2[o] += g
			for j in n_hid:
				gW2[base + j] += g * hid[j]
				_dh[j] += g * W2[base + j]
		base += n_hid
	base = 0
	for j in n_hid:
		var hv := hid[j]
		var dz := _dh[j] * (1.0 - hv * hv)
		if dz != 0.0:
			gb1[j] += dz
			for i in n_in:
				gW1[base + i] += dz * x[i]
		base += n_in


## Wipe one output unit back to its initial state, leaving the shared hidden
## layer intact. Used when a design slot is reseeded: the policy's learned
## opinion of that action refers to a machine that no longer exists, but
## everything the network knows about reading the battlefield still holds.
func reset_output(o: int) -> void:
	if o < 0 or o >= n_out:
		return
	var rng := RandomNumberGenerator.new()
	rng.randomize()
	var scale := sqrt(6.0 / float(n_hid + n_out)) * 0.05
	var base := o * n_hid
	for j in n_hid:
		W2[base + j] = rng.randf_range(-scale, scale)
		mW2[base + j] = 0.0
		vW2[base + j] = 0.0
	b2[o] = 0.0
	mb2[o] = 0.0
	vb2[o] = 0.0


func zero_grad() -> void:
	gW1.fill(0.0)
	gb1.fill(0.0)
	gW2.fill(0.0)
	gb2.fill(0.0)


## `scale` is normally 1/batch_size.
func adam_step(scale: float) -> void:
	step_count += 1
	var bc1 := 1.0 - pow(beta1, float(step_count))
	var bc2 := 1.0 - pow(beta2, float(step_count))
	var k := lr

	for i in range(W1.size()):
		var g := clampf(gW1[i] * scale, -5.0, 5.0)
		mW1[i] = beta1 * mW1[i] + (1.0 - beta1) * g
		vW1[i] = beta2 * vW1[i] + (1.0 - beta2) * g * g
		W1[i] -= k * (mW1[i] / bc1) / (sqrt(vW1[i] / bc2) + eps)
	for i in range(b1.size()):
		var g2 := clampf(gb1[i] * scale, -5.0, 5.0)
		mb1[i] = beta1 * mb1[i] + (1.0 - beta1) * g2
		vb1[i] = beta2 * vb1[i] + (1.0 - beta2) * g2 * g2
		b1[i] -= k * (mb1[i] / bc1) / (sqrt(vb1[i] / bc2) + eps)
	for i in range(W2.size()):
		var g3 := clampf(gW2[i] * scale, -5.0, 5.0)
		mW2[i] = beta1 * mW2[i] + (1.0 - beta1) * g3
		vW2[i] = beta2 * vW2[i] + (1.0 - beta2) * g3 * g3
		W2[i] -= k * (mW2[i] / bc1) / (sqrt(vW2[i] / bc2) + eps)
	for i in range(b2.size()):
		var g4 := clampf(gb2[i] * scale, -5.0, 5.0)
		mb2[i] = beta1 * mb2[i] + (1.0 - beta1) * g4
		vb2[i] = beta2 * vb2[i] + (1.0 - beta2) * g4 * g4
		b2[i] -= k * (mb2[i] / bc1) / (sqrt(vb2[i] / bc2) + eps)


func to_dict() -> Dictionary:
	return {
		"n_in": n_in, "n_hid": n_hid, "n_out": n_out, "lr": lr, "t": step_count,
		"W1": W1, "b1": b1, "W2": W2, "b2": b2,
		"mW1": mW1, "vW1": vW1, "mb1": mb1, "vb1": vb1,
		"mW2": mW2, "vW2": vW2, "mb2": mb2, "vb2": vb2,
	}


func load_dict(d: Dictionary) -> bool:
	if int(d.get("n_in", -1)) != n_in or int(d.get("n_hid", -1)) != n_hid \
			or int(d.get("n_out", -1)) != n_out:
		return false
	W1 = d["W1"]; b1 = d["b1"]; W2 = d["W2"]; b2 = d["b2"]
	mW1 = d["mW1"]; vW1 = d["vW1"]; mb1 = d["mb1"]; vb1 = d["vb1"]
	mW2 = d["mW2"]; vW2 = d["vW2"]; mb2 = d["mb2"]; vb2 = d["vb2"]
	step_count = int(d.get("t", 0))
	return true
