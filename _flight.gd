extends SceneTree

## Temporary probe: run the reference copter both ways and print everything the
## lab measures, not just distance.

var lab: ProvingGround = null
var results: Array = []
var submitted := false
const REPS := 16


func _initialize() -> void:
	GameConfig.lab_lanes = 12
	GameConfig.arena_count = 0
	var holder := Node2D.new()
	root.add_child(holder)
	lab = ProvingGround.new()
	holder.add_child(lab)
	lab.run_finished.connect(_on_run)


func copter() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 34, 24, -1, 0, 0))
	g.parts.append(_gene(GameConst.ROTOR, 100, 6, 0, -1.57, 1.57, 1.0))
	g.parts.append(_gene(GameConst.GYRO, 24, 24, 0, 1.57, 0, 1.0))
	g.parts.append(_gene(GameConst.JET, 26, 14, 0, 0.0, 0, 1.0))
	g.sanitize()
	return g


func _gene(t: int, ln: float, th: float, parent: int, ang: float, rot: float,
		amp := 1.0, freq := 1.5, phase := 0.0) -> Dictionary:
	return {"type": t, "len": ln, "thick": th, "parent": parent, "ang": ang,
		"rot": rot, "dist": 1.0, "amp": amp, "freq": freq, "phase": phase}


func _on_run(_team: int, slot: int, _g: Genome, _score: float, m: Dictionary) -> void:
	results.append({"slot": slot, "adv": float(m.get("advance", 0.0)),
		"h": float(m.get("height", 0.0)), "died": bool(m.get("died", false)),
		"why": str(m.get("reason", ""))})


func _process(_delta: float) -> bool:
	if not submitted:
		submitted = true
		var g := copter()
		for r in REPS:
			lab.submit(0, 0, g, false, false)     # clean lane, left-to-right
			lab.submit(0, 1, g, false, true)      # clean lane, right-to-left
		return false
	if results.size() < REPS * 2:
		return false
	for s in 2:
		var adv := 0.0
		var h := 0.0
		var n := 0
		var each: Array = []
		for r in results:
			if int(r["slot"]) == s:
				adv += float(r["adv"])
				h += float(r["h"])
				n += 1
				each.append("%.0f/%.0f" % [float(r["adv"]), float(r["h"])])
		print("FLIGHT %-14s advance %8.1f   max height %7.1f   (%d runs)  adv/h each: %s" % [
			"left-to-right" if s == 0 else "right-to-left",
			adv / float(maxi(n, 1)), h / float(maxi(n, 1)), n, ", ".join(each)])
	quit()
	return false
