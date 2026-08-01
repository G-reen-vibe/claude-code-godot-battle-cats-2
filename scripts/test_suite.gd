extends Node2D

## Algorithm test suite.
##
##   godot --headless --path . res://test.tscn -- [physics|selection|evolve|all]
##
## The point is to answer "is this search actually competitive?" with numbers
## instead of vibes. Each stage isolates a different link in the chain:
##
##   physics    reference designs behave the way we believe they do, and the
##              measurement discriminates between good and bad ones at all
##   selection  the (1+1) rule keeps the better of two *known* genomes
##   evolve     hill-climbing beats random sampling on an equal budget
##
## `evolve` is the one that matters. A search that cannot beat random sampling
## of the same number of genomes is not a search, it is an expensive shuffle.
##
## The end-to-end "can it learn to beat a strong fixed opponent" test lives in
## benchmark.tscn, because it needs the whole game running.

const EV_GENS := 25              # generations per lineage in the evolve test
const REF_REPS := 3

var lab: ProvingGround
var suite := "all"
var stage := 0
var failures := 0

# pump state
var mode := ""                   # "" | "batch" | "drive"
var batch_scores: Array = []
## Distance travelled, kept per repetition rather than overwritten like
## batch_metrics is, so a noisy measurement can be averaged instead of read off
## whichever repetition happened to finish last.
var batch_advances: Array = []
var batch_left := 0
var batch_done := Callable()
var drive_evo: Evolver = null
var drive_slots: Array = []
var drive_target := 0
var drive_done := Callable()
var inflight: Dictionary = {}
var rng := RandomNumberGenerator.new()

# evolve-test bookkeeping
var ev_start: Array[float] = []
var ev_climb: Array[float] = []
var ev_rand: Array[float] = []
var ev_budget := 25
var last_metrics_txt := {}
var batch_metrics := {}
var epoch: int = 0                 # bumped whenever the harness changes mode
var run_epoch: Dictionary = {}     # lab slot tag -> epoch that submitted it


# ------------------------------------------------------------ reference set

func _gene(type: int, l: float, th: float, parent: int, ang: float, rot: float,
		amp := 1.0, freq := 1.5, phase := 0.0) -> Dictionary:
	return {"type": type, "len": l, "thick": th, "parent": parent, "ang": ang,
		"rot": rot, "dist": 1.0, "amp": amp, "freq": freq, "phase": phase}


func ref_car() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 44, 26, -1, 0, 0))
	g.parts.append(_gene(GameConst.WHEEL, 40, 8, 0, 2.36, 0))
	g.parts.append(_gene(GameConst.WHEEL, 40, 8, 0, 0.785, 0))
	g.sanitize()
	return g


func ref_walker() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 40, 30, -1, 0, 0))
	g.parts.append(_gene(GameConst.LEG, 55, 12, 0, 1.9, 0, 1.0, 1.8, 0.0))
	g.parts.append(_gene(GameConst.LEG, 55, 12, 0, 1.25, 0, 1.0, 1.8, PI))
	g.sanitize()
	return g


func rusher() -> Genome:
	return Genome.reference_rusher()


func ref_jammed() -> Genome:
	var g := ref_car()
	g.parts.append(_gene(GameConst.BRACE, 60, 40, 2, 1.57, 0))
	g.sanitize()
	return g


## A helicopter and a gun platform. These exist so the suite can tell "evolution
## has not discovered flight yet" apart from "flight does not work", which are
## very different problems with very different fixes.
func ref_copter() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 34, 24, -1, 0, 0))
	g.parts.append(_gene(GameConst.ROTOR, 100, 6, 0, -1.57, 1.57, 1.0))
	g.parts.append(_gene(GameConst.GYRO, 24, 24, 0, 1.57, 0, 1.0))
	g.parts.append(_gene(GameConst.JET, 26, 14, 0, 0.0, 0, 1.0))
	g.sanitize()
	return g


func ref_gunship() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 40, 28, -1, 0, 0))
	g.parts.append(_gene(GameConst.WHEEL, 36, 8, 0, 2.36, 0))
	g.parts.append(_gene(GameConst.WHEEL, 36, 8, 0, 0.785, 0))
	g.parts.append(_gene(GameConst.BOLTER, 40, 20, 0, 0.0, 0, 1.0, 3.0))
	g.sanitize()
	return g


## Can anything actually get airborne? A balloon that only lifts its own weight
## is decoration, and a rocket with thrust/weight below 1 can never leave the
## ground however many you bolt on.
func ref_balloon() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 26, 22, -1, 0, 0))
	g.parts.append(_gene(GameConst.BLADDER, 66, 8, 0, -1.57, 0))
	g.parts.append(_gene(GameConst.BLADDER, 66, 8, 0, -2.2, 0))
	g.parts.append(_gene(GameConst.BLADDER, 66, 8, 0, -0.9, 0))
	g.sanitize()
	return g


func ref_rocket() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 26, 22, -1, 0, 0))
	g.parts.append(_gene(GameConst.JET, 38, 22, 0, -1.57, 0, 1.0))
	g.parts.append(_gene(GameConst.JET, 38, 22, 0, -2.0, 0, 1.0))
	g.sanitize()
	return g


func ref_inert() -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 40, 30, -1, 0, 0))
	g.parts.append(_gene(GameConst.BRACE, 50, 30, 0, 1.57, 0))
	g.sanitize()
	return g


# ------------------------------------------------------------------- harness

func _ready() -> void:
	rng.randomize()
	var ts := 30.0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("ts="):
			ts = float(a.substr(3))
	GameConst.set_speed(ts)
	print("  (speed x%.0f, %d ticks/s, integration step %.4f s)" % [
		ts, Engine.physics_ticks_per_second, GameConst.effective_step()])
	var args := OS.get_cmdline_user_args()
	if args.size() > 0:
		suite = args[0]
	GameConfig.lab_lanes = 12
	GameConfig.arena_count = 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("slots="):
			GameConfig.n_slots = int(a.substr(6))
	lab = ProvingGround.new()
	add_child(lab)
	lab.run_finished.connect(_on_run)
	print("=== algorithm test suite: %s ===" % suite)
	_advance()


func _check(label: String, ok: bool, detail: String) -> void:
	if not ok:
		failures += 1
	print("  [%s] %-40s %s" % ["PASS" if ok else "FAIL", label, detail])


func _measure(genomes: Array, reps: int, cb: Callable, clean: bool = false,
		mirrored: bool = false) -> void:
	batch_scores = []
	batch_advances = []
	for i in genomes.size():
		batch_scores.append(PackedFloat32Array())
		batch_advances.append(PackedFloat32Array())
	batch_left = genomes.size() * reps
	batch_done = cb
	mode = "batch"
	epoch += 1
	run_epoch.clear()
	for r in reps:
		for i in genomes.size():
			run_epoch[i] = epoch
			lab.submit(0, i, genomes[i], clean, mirrored)


## Measure every design both ways, COUNTERBALANCED, and hand the caller two
## arrays per design: the left-to-right runs and the right-to-left ones.
##
## Which lane a run draws is not incidental. Lanes sit 1500 px apart, and while
## a stable design lands within a pixel of itself in any of them, a chaotic one
## like the copter varies by a factor of four — the lane is a tiny perturbation
## and the machine amplifies it. Worse, lane assignment is deterministic: the
## queue drains into lanes in order, so a given slot draws the same handful of
## lanes every time and two slots never share one.
##
## So neither "one batch each way" nor pairing by lane can work — the two
## directions occupy disjoint lanes either way, and the lane difference swamps
## the direction difference. What does work is running the pair twice with the
## order reversed. Direction A takes the first slot in one batch and the second
## slot in the other, so each direction ends up measured over exactly the same
## multiset of lanes and the lane cancels out of the comparison.
func _measure_both_ways(genomes: Array, reps: int, cb: Callable,
		clean: bool = false) -> void:
	var half: int = maxi(reps / 2, 1)
	_measure_into(genomes, half, func(_m: Array):
		# batch A: slot i went left-to-right, slot n+i went right-to-left
		var a_first: Array = batch_advances.duplicate(true)
		_measure_into(genomes, half, func(_m2: Array):
			# batch B: the same slots, the other way round
			var out: Array = []
			for i in genomes.size():
				var j: int = genomes.size() + i
				var l2r := PackedFloat32Array(a_first[i])
				var r2l := PackedFloat32Array(a_first[j])
				for v in batch_advances[j]:
					l2r.append(v)
				for v in batch_advances[i]:
					r2l.append(v)
				out.append({"l2r": l2r, "r2l": r2l})
			cb.call(out)
		, clean, true)
	, clean, false)


func _measure_into(genomes: Array, reps: int, cb: Callable, clean: bool,
		swapped: bool) -> void:
	var n: int = genomes.size()
	batch_scores = []
	batch_advances = []
	for i in n * 2:
		batch_scores.append(PackedFloat32Array())
		batch_advances.append(PackedFloat32Array())
	batch_left = n * 2 * reps
	batch_done = cb
	mode = "batch"
	epoch += 1
	run_epoch.clear()
	for r in reps:
		for i in n:
			var j: int = n + i
			run_epoch[i] = epoch
			run_epoch[j] = epoch
			# `mirrored` used to be accepted by _measure and then dropped on the
			# floor, so every "right-to-left" measurement was in fact another
			# left-to-right one and the handedness check was comparing a run
			# against a repeat of itself.
			lab.submit(0, i, genomes[i], clean, swapped)
			lab.submit(0, j, genomes[i], clean, not swapped)


## Drive only the listed slots, and count *their* completed comparisons — the
## evolver's global generation counter is incremented by every slot, so waiting
## on it would let an unrelated lineage end the test before the slot under
## examination had been judged at all.
func _drive(e: Evolver, slots: Array, cycles: int, cb: Callable) -> void:
	drive_evo = e
	drive_slots = slots
	# Absolute, not relative. Comparing a relative count against the running
	# total meant every block after the first completed instantly without
	# advancing a single generation, so a progress trace showed eight copies of
	# the same snapshot and looked exactly like a frozen search.
	var lowest := 1 << 30
	for i in slots:
		lowest = mini(lowest, int(e.slots[i]["cycles"]))
	drive_target = lowest + cycles
	drive_done = cb
	inflight = {}
	mode = "drive"
	epoch += 1
	run_epoch.clear()


func _drive_progress() -> int:
	var lowest := 1 << 30
	for i in drive_slots:
		lowest = mini(lowest, int(drive_evo.slots[i]["cycles"]))
	return lowest


func _on_run(_team: int, slot: int, g: Genome, score: float, _m: Dictionary) -> void:
	# Runs finish asynchronously, so a batch that has already been reported can
	# still have creatures in the lanes. Drop anything issued before the current
	# stage began rather than filing it against whatever is running now.
	if int(run_epoch.get(slot, -1)) != epoch:
		return
	if mode == "batch":
		batch_metrics[slot] = _m
		var prev: String = last_metrics_txt.get(slot, "")
		last_metrics_txt[slot] = prev + "[lane %d %.0fpx %.1fs %s] " % [
			int(_m.get("lane", -1)), float(_m.get("advance", 0.0)),
			float(_m.get("t", 0.0)), str(_m.get("reason", ""))]
		var a: PackedFloat32Array = batch_scores[slot]
		a.append(score)
		batch_scores[slot] = a
		if slot < batch_advances.size():
			var adv: PackedFloat32Array = batch_advances[slot]
			adv.append(float(_m.get("advance", 0.0)))
			batch_advances[slot] = adv
		batch_left -= 1
		if batch_left <= 0:
			mode = ""
			var means: Array[float] = []
			for e in batch_scores:
				means.append(Evolver._mean(e))
			batch_done.call(means)
	elif mode == "drive":
		inflight.erase(slot)
		drive_evo.report_lab(slot, g, score, _m)


func _physics_process(_delta: float) -> void:
	if mode != "drive" or drive_evo == null:
		return
	if _drive_progress() >= drive_target:
		mode = ""
		var cb := drive_done
		drive_done = Callable()
		cb.call()
		return
	# keep every lineage busy; one evaluation in flight per slot
	for i in drive_slots:
		if inflight.has(i):
			continue
		var want := drive_evo.lab_wanted(i)
		if want != null:
			inflight[i] = true
			run_epoch[i] = epoch
			lab.submit(0, i, want)


func _advance() -> void:
	stage += 1
	match stage:
		1:
			if suite in ["all", "physics"]: _test_physics()
			else: _advance()
		2:
			if suite in ["all", "selection"]: _test_selection([], 0)
			else: _advance()
		3:
			if suite in ["all", "evolve"]: _test_evolve()
			else: _advance()
		4:
			if suite in ["all", "diversity"]: _test_diversity()
			else: _advance()
		5:
			if suite in ["balance"]: _test_balance()
			else: _advance()
		6:
			if suite in ["stagnation"]: _test_stagnation()
			else: _advance()
		7:
			if suite in ["fingerprint"]: _test_fingerprint()
			else: _advance()
		8:
			if suite in ["symmetry", "all"]: _test_symmetry()
			else: _advance()
		_:
			print("")
			print("=== %d failure(s) ===" % failures)
			get_tree().quit(1 if failures > 0 else 0)


# ------------------------------------------- 1. does measurement discriminate?

func _test_physics() -> void:
	print("")
	print("[1] reference designs, %.0fs per run, %d reps" % [GameConst.LAB_TIME, REF_REPS])
	var names := ["car", "copter", "balloon", "rocket", "gunship", "rusher", "jammed", "inert"]
	var gs: Array = [ref_car(), ref_copter(), ref_balloon(), ref_rocket(),
		ref_gunship(), rusher(), ref_jammed(), ref_inert()]
	# clean lanes: this stage asks whether each mechanism works, not how it
	# copes under fire
	_measure(gs, REF_REPS, func(m: Array):
		for i in names.size():
			var mi: Dictionary = batch_metrics.get(i, {})
			print("      %-8s score %5.1f   adv %5.0f  high %4.0f  dmg %4.0f  rngd %4.0f" % [
				names[i], m[i], float(mi.get("advance", 0.0)), float(mi.get("height", 0.0)),
				float(mi.get("dmg", 0.0)), float(mi.get("ranged", 0.0))])
		var lo: float = m[0]
		var hi: float = m[0]
		for v in m:
			lo = minf(lo, v); hi = maxf(hi, v)
		_check("car beats inert", m[0] > m[7] + 1.0, "%.1f vs %.1f" % [m[0], m[7]])
		_check("rusher beats inert", m[5] > m[7] + 1.0, "%.1f vs %.1f" % [m[3], m[7]])
		_check("jammed car worse than car", m[6] < m[0], "%.1f vs %.1f" % [m[6], m[0]])
		_check("flight works (copter leaves ground)",
			float(batch_metrics.get(1, {}).get("height", 0.0)) > 150.0,
			"copter height %.0f px" % float(batch_metrics.get(1, {}).get("height", 0.0)))
		_check("cannons work (gunship lands ranged hits)",
			float(batch_metrics.get(4, {}).get("ranged", 0.0)) > 1.0,
			"ranged damage %.0f" % float(batch_metrics.get(4, {}).get("ranged", 0.0)))
		_check("measurement discriminates", hi - lo > 3.0, "spread %.1f" % (hi - lo))
		_test_repeatability())


## How noisy is one lab evaluation? This decides how many runs a genome needs
## before its score can be trusted, which is the single biggest lever on how
## many genomes the search can afford to look at.
func _test_repeatability() -> void:
	print("")
	print("[1b] repeatability: same genome, 6 runs")
	var g := ref_car()
	var same: Array = []
	for i in 6:
		same.append(g)
	_measure(same, 1, func(m: Array):
		var mu := _mean_of(m)
		var sd := 0.0
		for v in m:
			sd += (v - mu) * (v - mu)
		sd = sqrt(sd / float(maxi(m.size() - 1, 1)))
		var cv := sd / maxf(absf(mu), 1e-6)
		var txt := ""
		for v in m:
			txt += "%.0f " % (v * 100.0)
		print("      runs: %s" % txt)
		print("      mean %.0f px, sd %.0f px, cv %.3f" % [mu * 100.0, sd * 100.0, cv])
		_check("lab is repeatable (cv < 0.10)", cv < 0.10, "cv %.3f" % cv)
		_advance())


# ---------------------------------------------------------- 2. selection rule

func _test_selection(acc: Array, idx: int) -> void:
	var cases := [
		{"name": "keeps car over jammed car", "a": ref_car(), "b": ref_jammed(), "want": "champ"},
		{"name": "takes car over inert", "a": ref_inert(), "b": ref_car(), "want": "chal"},
		{"name": "takes rusher over inert", "a": ref_inert(), "b": rusher(), "want": "chal"},
	]
	if idx == 0:
		print("")
		print("[2] does selection keep the better genome?")
	if idx >= cases.size():
		for r in acc:
			_check(r["n"], r["ok"], r["d"])
		_advance()
		return
	var c: Dictionary = cases[idx]
	var e := Evolver.new(0)
	# seed the lineage with exactly the two genomes under test
	e.slots[0]["pop"] = [Evolver._member(c["a"]), Evolver._member(c["b"])]
	e.slots[0]["champ"] = c["a"]
	var champ_before: Genome = c["a"]
	_drive(e, [0], 1, func():
		var got := "champ" if e.active_genome(0) == champ_before else "chal"
		acc.append({"n": c["name"], "ok": got == c["want"],
			"d": "%s kept (verdict %s)" % [got, e.slots[0]["verdict"]]})
		_test_selection(acc, idx + 1))


# --------------------------------------------------- 3. is the search working?

func _test_evolve() -> void:
	print("")
	print("[3] hill-climb vs equal-budget random search")
	print("      %d independent lineages, %d generations each" % [GameConfig.n_slots, EV_GENS])
	var e := Evolver.new(0)
	# baseline: how good are the starting champions?
	var starts: Array = []
	for i in GameConfig.n_slots:
		starts.append(e.slots[i]["champ"])
	_measure(starts, 2, func(_m0: Array):
		var q := Evolver.new(0)
		for i in GameConfig.n_slots:
			ev_start.append(q.quality(batch_metrics.get(i, {})))
		var runs_before := lab.runs_done
		_drive(e, range(GameConfig.n_slots), EV_GENS, func():
			for i in GameConfig.n_slots:
				ev_climb.append(e.best_lab(i))
			# equal budget: random search gets exactly as many evaluations as
			# the climber actually spent, per lineage
			ev_budget = int(round(float(lab.runs_done - runs_before) / float(GameConfig.n_slots)))
			print("      budget   %d lab evaluations per lineage" % ev_budget)
			_evolve_control())
	)


## Control: for each lineage, sample EV_GENS fresh random genomes and keep the
## best. Same number of evaluations the hill-climber was allowed.
func _evolve_control() -> void:
	var gs: Array = []
	for i in ev_budget:
		gs.append(Genome.random_new(rng))
	_measure(gs, 1, func(_m: Array):
		var q := Evolver.new(0)
		var best := -1.0e9
		for i in ev_budget:
			best = maxf(best, q.quality(batch_metrics.get(i, {})))
		ev_rand.append(best)
		if ev_rand.size() < GameConfig.n_slots:
			_evolve_control()
		else:
			_evolve_report())


func _evolve_report() -> void:
	var ms := _mean_of(ev_start)
	var mc := _mean_of(ev_climb)
	var mr := _mean_of(ev_rand)
	var improved := 0
	for i in ev_climb.size():
		if ev_climb[i] > ev_start[i] + 0.5:
			improved += 1
	print("      start    %6.1f      (niche score, mean of %d random champions)" % [ms, ev_start.size()])
	print("      random   %6.1f      (best of %d sampled, mean of %d lineages)" % [
		mr, ev_budget, ev_rand.size()])
	print("      climbed  %6.1f      after %d generations" % [mc, EV_GENS])
	print("      lineages that improved: %d / %d" % [improved, ev_climb.size()])
	_check("search improves on its start", mc > ms + 1.0, "%.1f -> %.1f" % [ms, mc])
	_check("most lineages improve", improved >= ev_climb.size() / 2,
		"%d / %d" % [improved, ev_climb.size()])
	_check("search beats equal-budget random", mc > mr, "%.1f vs %.1f" % [mc, mr])
	_advance()


# ------------------------------------------- 4. did they become different things?

const DIV_GENS := 40

func _test_diversity() -> void:
	print("")
	print("[4] what do the ten lineages actually evolve into? (%d generations)" % DIV_GENS)
	var e := Evolver.new(0)
	_drive(e, range(GameConfig.n_slots), DIV_GENS, func():
		var champs: Array = []
		for i in GameConfig.n_slots:
			champs.append(e.active_genome(i))
		_measure(champs, 1, func(_m: Array):
			print("      slot niche   adv  high   dmg   air  rngd  cost  recipe")
			var sigs := {}
			var best_height := 0.0
			var total_ranged := 0.0
			var total_dmg := 0.0
			for i in GameConfig.n_slots:
				var mm: Dictionary = batch_metrics.get(i, {})
				var g: Genome = champs[i]
				print("      %2d  %-6s %5.0f %5.0f %5.0f %5.0f %5.0f %5.0f  %s" % [
					i, "", float(mm.get("advance", 0.0)),
					float(mm.get("height", 0.0)), float(mm.get("dmg", 0.0)),
					float(mm.get("air", 0.0)), float(mm.get("ranged", 0.0)),
					g.cost(), g.describe()])
				sigs[g.describe()] = true
				best_height = maxf(best_height, float(mm.get("height", 0.0)))
				total_ranged += float(mm.get("ranged", 0.0))
				total_dmg += float(mm.get("dmg", 0.0))
			# structural spread across lineages
			var far := 0.0
			var near := 1.0e9
			for a in GameConfig.n_slots:
				for b in range(a + 1, GameConfig.n_slots):
					var d := Genome.feature_distance(champs[a].features(), champs[b].features())
					far = maxf(far, d)
					near = minf(near, d)
			print("      distinct recipes %d/%d, pairwise feature distance %.2f..%.2f" % [
				sigs.size(), GameConfig.n_slots, near, far])
			_check("lineages are structurally distinct",
				sigs.size() >= maxi(2, GameConfig.n_slots * 7 / 10),
				"%d distinct of %d" % [sigs.size(), GameConfig.n_slots])
			_check("something learned to leave the ground", best_height > 80.0,
				"best height %.0f px" % best_height)
			_check("something learned to attack", total_dmg > 40.0,
				"total target damage %.0f" % total_dmg)
			_advance()))


# --------------------------------------------- 5. is every part worth its cost?

## Each part is bolted (twice) onto a controlled chassis and measured against
## that chassis bare. Movement parts are tested on an inert core — they have to
## produce motion from nothing. Everything else is tested on a working two-wheel
## chassis, because a weapon or a plate is only meaningful on something that can
## already reach the enemy.
##
## "value" is the quality the part adds. A part with value at or below zero is
## dead weight and needs fixing, not repricing.
var bal_types: Array = []
var bal_base_static := 0.0
var bal_base_mobile := 0.0

func _chassis(mobile: bool) -> Genome:
	var g := Genome.new()
	g.parts.append(_gene(GameConst.CORE, 34, 26, -1, 0, 0))
	if mobile:
		g.parts.append(_gene(GameConst.WHEEL, 38, 8, 0, 2.36, 0))
		g.parts.append(_gene(GameConst.WHEEL, 38, 8, 0, 0.785, 0))
	g.sanitize()
	return g


## Mounting angle matters enormously: a jet aimed at the sky measures as a dead
## part when it is really just pointed the wrong way. Each part is probed in the
## orientation it is actually for.
static func _probe_angle(t: int) -> float:
	match t:
		GameConst.BLADDER, GameConst.ROTOR:
			return -1.57                    # lift straight up
		GameConst.WING:
			return 0.0                      # out to the side, to sweep air
		GameConst.WHEEL, GameConst.TREAD, GameConst.LEG, GameConst.HOPPER:
			return 1.57                     # down onto the ground
		GameConst.CRAWLER:
			return 2.26                     # down and back, to shove forward
	if t in Genome.MELEE or t in Genome.RANGED or t == GameConst.JET \
			or t == GameConst.GLIDER:
		return -0.22                        # forward, tipped up off the ground
	return 2.6                              # utility: tucked behind


func _test_balance() -> void:
	print("")
	print("[5] per-part value against a controlled chassis (2 of each part)")
	bal_types = []
	var probes: Array = [_chassis(false), _chassis(true)]
	for t in range(1, GameConst.N_PART_TYPES):
		var mobile: bool = not (t in Genome.GROUND_DRIVE or t in Genome.AIR_DRIVE)
		var g := _chassis(mobile)
		var d: Dictionary = GameConst.PART_DEFS[t]
		var ln: float = (float(d["lmin"]) + float(d["lmax"])) * 0.5
		var th: float = (float(d["tmin"]) + float(d["tmax"])) * 0.5
		var a := _probe_angle(t)
		# The second copy is offset away from the ground, not blindly +0.5: for a
		# forward-facing weapon that offset points it into the dirt, where it
		# ploughs and stops the machine, and the part reads as useless.
		var a2: float = a - 0.35 if (t in Genome.MELEE or t in Genome.RANGED) else a + 0.5
		g.parts.append(_gene(t, ln, th, 0, a, 0, 1.0, 2.0, 0.0))
		g.parts.append(_gene(t, ln, th, 0, a2, 0, 1.0, 2.0, PI))
		g.sanitize()
		probes.append(g)
		bal_types.append(t)
	_measure(probes, 1, func(_m: Array):
		var e := Evolver.new(0)
		bal_base_static = e.quality(batch_metrics.get(0, {}))
		bal_base_mobile = e.quality(batch_metrics.get(1, {}))
		print("      chassis baselines: inert %.2f, wheeled %.2f" % [
			bal_base_static, bal_base_mobile])
		print("      part      grp  cost  value  val/cost   what it added")
		var rows: Array = []
		for k in bal_types.size():
			var t: int = bal_types[k]
			var d: Dictionary = GameConst.PART_DEFS[t]
			var mm: Dictionary = batch_metrics.get(k + 2, {})
			var mobile: bool = not (t in Genome.GROUND_DRIVE or t in Genome.AIR_DRIVE)
			var base: float = bal_base_mobile if mobile else bal_base_static
			var value: float = e.quality(mm) - base
			var probe := probes[k + 2] as Genome
			var extra: float = probe.cost() - (_chassis(mobile) as Genome).cost()
			rows.append({"t": t, "n": d["name"], "grp": ("mob" if mobile else "drv"),
				"cost": extra, "value": value, "vpc": value / maxf(extra, 1.0),
				"m": mm})
		rows.sort_custom(func(a, b): return float(a["vpc"]) > float(b["vpc"]))
		var dead := 0
		for r in rows:
			var mm: Dictionary = r["m"]
			if float(r["value"]) <= 0.0:
				dead += 1
			print("      %-9s %s %5.0f %+6.2f %+8.3f   adv %4.0f high %4.0f dmg %4.0f rng %4.0f intg %.2f" % [
				r["n"], r["grp"], float(r["cost"]), float(r["value"]), float(r["vpc"]),
				float(mm.get("advance", 0.0)), float(mm.get("height", 0.0)),
				float(mm.get("dmg", 0.0)), float(mm.get("ranged", 0.0)),
				float(mm.get("integrity", 0.0))])
		# The lab target shoots back now, so defensive parts have something to
		# survive and every part can be judged on the same footing.
		# Some parts exist to enable or to deny, not to achieve. A brace extends
		# reach for something else, a bulwark blocks a lane, an anchor refuses to
		# be pushed. None of that shows up in a solo time trial against a fixed
		# target — you need an opponent contesting the same ground. They are
		# reported, not asserted on, because the probe genuinely cannot see them.
		var POSITIONAL := [GameConst.BRACE, GameConst.BALLAST, GameConst.BULWARK,
			GameConst.ANCHOR, GameConst.MAST]
		var judged: Array = []
		var positional: Array[String] = []
		for r in rows:
			if int(r["t"]) in POSITIONAL:
				positional.append("%s %+.2f" % [r["n"], float(r["value"])])
			else:
				judged.append(r)
		var dead_judged := 0
		var dead_names: Array[String] = []
		for r in judged:
			if float(r["value"]) <= 0.0:
				dead_judged += 1
				dead_names.append(str(r["n"]))
		var vals: Array = []
		for r in judged:
			vals.append(float(r["vpc"]))
		vals.sort()
		var best: float = vals[vals.size() - 1]
		var worst: float = vals[0]
		print("      value/cost range: %.3f .. %.3f" % [worst, best])
		print("      enabling/denial parts (solo probe cannot score these): %s" % ", ".join(positional))
		if dead_judged > 0:
			print("      not earning their cost: %s" % ", ".join(dead_names))
		_check("every achievement part earns its cost", dead_judged == 0,
			"%d of %d add nothing" % [dead_judged, judged.size()])
		_advance())


# ------------------------------------------ 6. do stuck lineages ever recover?

## Watches every lineage's best score over many generations. A lineage that
## flatlines while its neighbours climb is the symptom to hunt: it means the
## search has stopped exploring rather than found an optimum.
const STAG_GENS := 80
var stag_hist: Array = []

func _test_stagnation() -> void:
	print("")
	print("[6] per-lineage progress over %d generations" % STAG_GENS)
	var e := Evolver.new(0)
	stag_hist = []
	for i in GameConfig.n_slots:
		stag_hist.append([])
	_stag_step(e, 0)


func _stag_step(e: Evolver, done_blocks: int) -> void:
	if done_blocks >= 8:
		print("      lineage | best score every %d generations" % (STAG_GENS / 8))
		var stuck := 0
		for i in GameConfig.n_slots:
			var row: Array = stag_hist[i]
			var txt := ""
			for v in row:
				txt += "%6.2f" % float(v)
			var gain: float = float(row[row.size() - 1]) - float(row[0])
			var sig: float = float(e.slots[i]["sigma"])
			if gain < 0.5:
				stuck += 1
			print("      %2d      |%s   gain %+5.2f  sigma %.2f%s" % [
				i, txt, gain, sig, "   <-- STUCK" if gain < 0.5 else ""])
		_check("no lineage flatlines", stuck == 0, "%d of %d never improved" % [
			stuck, GameConfig.n_slots])
		_advance()
		return
	_drive(e, range(GameConfig.n_slots), STAG_GENS / 8, func():
		for i in GameConfig.n_slots:
			(stag_hist[i] as Array).append(e.best_lab(i))
		_stag_step(e, done_blocks + 1))


# ------------------------------------------------- 7. behavioural fingerprint

## Exact measurements of known designs. The proving ground is deterministic, so
## these numbers must not move by a single pixel when the only thing that
## changed was how fast the code runs. This is the regression gate for
## performance work: optimise freely, but the fingerprint has to match.
func _test_fingerprint() -> void:
	print("")
	print("[7] behavioural fingerprint (must be bit-identical across optimisations)")
	var names := ["car", "copter", "balloon", "rocket", "gunship", "rusher", "jammed", "inert"]
	var gs: Array = [ref_car(), ref_copter(), ref_balloon(), ref_rocket(),
		ref_gunship(), rusher(), ref_jammed(), ref_inert()]
	_measure(gs, 1, func(m: Array):
		for i in names.size():
			var mm: Dictionary = batch_metrics.get(i, {})
			print("      %-8s adv %10.4f  high %9.4f  dmg %9.4f  air %9.4f  rng %9.4f  int %.6f" % [
				names[i], float(mm.get("advance", 0.0)), float(mm.get("height", 0.0)),
				float(mm.get("dmg", 0.0)), float(mm.get("air", 0.0)),
				float(mm.get("ranged", 0.0)), float(mm.get("integrity", 0.0))])
		_advance())


# ----------------------------------------------- 8. is the field even-handed?

## A brain trained on the left will be asked to play the right. If a design
## travels further one way than the other, every opponent in the league is
## fighting uphill and the champion's win rate is measuring handedness rather
## than skill.
var sym_normal: Array = []

## Repetitions per direction. These have to carry a *statistical* comparison,
## Repetitions per direction. Split in half between the two orderings that make
## the comparison counterbalanced, so this wants to stay even.
const SYM_REPS := 12
## Designs slower than this barely move, so a percentage difference between two
## of their runs is a division by almost nothing. They are still run and
## printed — they just cannot carry the verdict.
const SYM_MIN_ADVANCE := 200.0
## How many standard errors a gap has to clear before it counts as handedness
## rather than noise. Deliberately generous, because the failure this is here to
## catch — a motor whose mirrored form thrusts the wrong way — moves a design by
## multiples of its own spread, not by a few percent.
const SYM_SIGMA := 2.5
## And how large the gap has to be in plain terms, as a fraction of the further
## of the two distances, before it is worth caring about at all.
const SYM_MIN_REL := 0.10


## A design that behaves the same played left-to-right and right-to-left has no
## business behaving differently, and a difference here means the field, not the
## design, is deciding matches.
##
## The measurement is counterbalanced across lanes — see _measure_both_ways for
## why that is the only arrangement that works here.
##
## What comes back is then judged on two bars, because either alone misreads one
## of these designs. The gap must be big enough to matter: the car repeats to
## under a pixel, so its sub-pixel difference sits many standard errors from
## zero and still means nothing. And it must be big enough to be real: the
## copter's spread is wide enough that a moderate gap is unremarkable.
func _test_symmetry() -> void:
	print("")
	print("[8] same designs played left-to-right vs right-to-left (%d runs each)" % SYM_REPS)
	var gs: Array = [ref_car(), ref_copter(), rusher(), ref_walker()]
	_measure_both_ways(gs, SYM_REPS, func(res: Array):
		var names := ["car", "copter", "rusher", "walker"]
		var worst := 0.0
		var worst_name := "none"
		for i in gs.size():
			var la: PackedFloat32Array = res[i]["l2r"]
			var ra: PackedFloat32Array = res[i]["r2l"]
			var a := Evolver._mean(la)
			var b := Evolver._mean(ra)
			var se := sqrt(_var_of(la) / maxf(float(la.size()), 1.0)
				+ _var_of(ra) / maxf(float(ra.size()), 1.0))
			var rel: float = absf(a - b) / maxf(maxf(a, b), 1.0)
			var sigmas: float = absf(a - b) / maxf(se, 1.0e-3)
			var counts: bool = maxf(a, b) >= SYM_MIN_ADVANCE and la.size() >= 4
			var handed: bool = counts and rel >= SYM_MIN_REL and sigmas >= SYM_SIGMA
			if handed and rel > worst:
				worst = rel
				worst_name = names[i]
			print("      %-8s L>R %7.1f +-%6.1f   R>L %7.1f +-%6.1f   diff %5.1f%%  %4.1f sigma%s" % [
				names[i], a, sqrt(_var_of(la)), b, sqrt(_var_of(ra)),
				rel * 100.0, sigmas,
				("   HANDED" if handed else ("" if counts else "   (not judged)"))])
		_check("field is even-handed", worst_name == "none",
			"worst %s (%.1f%%)" % [worst_name, worst * 100.0])
		_advance()
	, false)


## Population variance. Used to size the noise band the symmetry check judges
## against, so a chaotic design is not mistaken for a handed one.
static func _var_of(a) -> float:
	var n: int = a.size()
	if n < 2:
		return 0.0
	var m := 0.0
	for v in a:
		m += float(v)
	m /= float(n)
	var s := 0.0
	for v in a:
		var d := float(v) - m
		s += d * d
	return s / float(n)


static func _mean_of(a: Array) -> float:
	if a.is_empty():
		return 0.0
	var s := 0.0
	for v in a:
		s += float(v)
	return s / float(a.size())
