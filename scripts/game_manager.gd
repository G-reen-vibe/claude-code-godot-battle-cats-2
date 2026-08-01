extends Node2D

## The league.
##
## A population of N policies playing N arenas. Arena i seats policy i on blue;
## its red seat is policy `pairing[i]`, where the pairing is a random derangement
## — a permutation with no fixed point — so nobody ever fights itself.
##
## Because a derangement is a bijection, every policy holds exactly one blue seat
## and exactly one red seat at any moment, against two different opponents. Three
## things fall out of that, and all three were missing when one shared brain
## played blue in every arena against a fixed set of dedicated opponents:
##
##   1. EVERY POLICY LEARNS BOTH SIDES. A brain that only ever plays the left is
##      free to bake handedness into its policy, and nothing ever tests it. Here
##      each one submits a blue trajectory and a red trajectory per round, so the
##      side-invariance the observation encoding promises is actually exercised.
##   2. NOBODY IS ONLY EVER AN OPPONENT. Dedicated sparring partners are a
##      curriculum, not a population; they are measured only by how much trouble
##      they give the champion, and improve for no other reason.
##   3. THE TRAINING BUDGET IS EVEN. Update compute is shared round-robin across
##      brains, so a brain seated in N arenas while its opponents sit in one was
##      collecting N times the experience on the same slice of compute.
##
## The pairing is reshuffled periodically so a matchup cannot be memorised, the
## weakest policy is retired and rebuilt from a strong one, and designs migrate
## between workshops at a deliberately low rate: enough to spread a genuinely
## good idea, not enough to collapse the population onto a single strategy.

const USER_SAVE_PATH := "user://neural_siege.save"

@onready var cam: Camera2D = $Camera2D
@onready var hud: Control = $HUD/Root

## The population. Index i is the policy seated on blue in arena i.
var policies: Array[PickerAgent] = []
## Arena i's red seat holds policies[pairing[i]]. A derangement, so pairing[i] != i.
var pairing: PackedInt32Array = PackedInt32Array()
var arenas: Array[Arena] = []
var lab: ProvingGround = null

var running: bool = true
var time_scale: float = 1.0
var headless: bool = false
var status_line: String = "ready"
var last_match_summary: String = ""
var focus: int = 0                  # which arena the camera is watching

var total_matches: int = 0
## Wins by the left-hand seat, draws, wins by the right-hand seat, across the
## whole league. With every policy playing both sides equally often this is a
## direct read on whether the field is handed: it should sit near even, and a
## persistent lean means the arena is doing the winning, not the policies.
var side_record: PackedInt32Array = PackedInt32Array([0, 0, 0])
var prunes: int = 0
var reshuffles: int = 0
var migrations: int = 0
var _lab_cursor: int = 0
var _hud_timer: float = 0.0
var _update_turn: int = 0
var _saved_on_exit: bool = false
var _panning: bool = false


func _ready() -> void:
	randomize()
	process_mode = Node.PROCESS_MODE_ALWAYS
	headless = DisplayServer.get_name() == "headless"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("slots="):
			GameConfig.n_slots = int(a.substr(6))
		if a.begins_with("arenas="):
			GameConfig.arena_count = int(a.substr(7))

	lab = ProvingGround.new()
	lab.run_finished.connect(_on_lab_run)
	add_child(lab)

	for i in maxi(GameConfig.arena_count, 1):
		policies.append(PickerAgent.new(i + 1))
	pairing = _new_pairing()
	for i in policies.size():
		var a := Arena.new()
		a.league = self
		add_child(a)
		a.setup(i)
		arenas.append(a)
	_seat_all()

	if GameConfig.continue_training:
		_load_if_present()
	# A league is roughly arena_count times the physics of a single match, so the
	# old headless 6x would be ~30x the original load. Speed is honest work now.
	# Requesting more than the machine can deliver is now safe: the step cap
	# turns the excess into "runs as fast as it can" instead of a stall.
	var hs := 8.0 if headless else GameConfig.speed
	for a in OS.get_cmdline_user_args():
		if a.begins_with("hs="):
			hs = float(a.substr(3))
	_set_speed(hs)
	_focus_arena(0)


## Every brain in the league needs proving-ground time.
func all_brains() -> Array:
	var out: Array = []
	for p in policies:
		out.append(p)
	return out


## A random derangement of 0..n-1, built with Sattolo's algorithm: it draws
## uniformly from the permutations that form a single n-cycle, and an n-cycle
## can have no fixed point, so nobody is ever paired against itself.
##
## The alternative — shuffle and retry until no index maps to itself — works but
## has no bound on how long it takes; this is one pass and cannot fail.
##
## A population of one has no legal derangement. That degenerates to self-play,
## which is a coherent thing to want and the only option available.
func _new_pairing() -> PackedInt32Array:
	var n := policies.size()
	var p := PackedInt32Array()
	p.resize(n)
	for i in n:
		p[i] = i
	for i in range(n - 1, 0, -1):
		var j := randi() % i          # strictly below i, which is what makes it a cycle
		var t := p[i]
		p[i] = p[j]
		p[j] = t
	return p


## Point every arena at its policies and start the round fresh. Seats are new
## dictionaries because a seat holds one match in progress, and the match a
## reseated arena was part-way through no longer means anything.
func _seat_all() -> void:
	for i in arenas.size():
		var a: Arena = arenas[i]
		a.blue = policies[i]
		a.red = policies[pairing[i]]
		a.blue_seat = PickerAgent.new_seat()
		a.red_seat = PickerAgent.new_seat()
		a.start_match()


func _reshuffle_pairing() -> void:
	if policies.size() < 3:
		return                        # only one derangement exists below this
	pairing = _new_pairing()
	_seat_all()
	reshuffles += 1
	status_line = "reshuffled the pairing"


func _physics_process(delta: float) -> void:
	if not running:
		return
	_pump_lab()
	for a in arenas:
		a.tick(delta)


func _process(delta: float) -> void:
	# Training is spread across frames and across brains, so no single frame
	# carries the cost of a whole update.
	var brains := all_brains()
	_update_turn = (_update_turn + 1) % brains.size()
	var p: PPO = brains[_update_turn].ppo
	if p.updating:
		p.update_step()
	elif p.ready():
		p.begin_update()

	if headless:
		if Engine.get_frames_drawn() % 600 == 0:
			var bodies := 0
			for a in arenas:
				for side in 2:
					for c in a.creatures[side]:
						if is_instance_valid(c): bodies += c.parts.size()
			var labb := 0
			for r in lab.lanes:
				if r != null and is_instance_valid(r["creature"]): labb += r["creature"].parts.size()
			print("   [load] arena bodies %d   lab bodies %d   total %d" % [bodies, labb, bodies + labb])
		return                      # nothing to draw, so do not build the panels
	_hud_timer -= delta / maxf(time_scale, 0.001)
	if _hud_timer <= 0.0:
		_hud_timer = 0.15
		if hud != null and hud.has_method("refresh"):
			hud.refresh(self)


func _pump_lab() -> void:
	if lab == null or lab.pending() >= GameConfig.total_lab_lanes():
		return
	var brains := all_brains()
	var total := brains.size() * GameConfig.n_slots
	for n in GameConfig.total_lab_lanes():
		_lab_cursor = (_lab_cursor + 1) % total
		var b := _lab_cursor / GameConfig.n_slots
		var slot := _lab_cursor % GameConfig.n_slots
		var want: Genome = brains[b].evo.lab_wanted(slot)
		if want != null:
			lab.submit(b, slot, want)
			return


func _on_lab_run(brain_i: int, slot: int, g: Genome, score: float, metrics: Dictionary) -> void:
	var brains := all_brains()
	if brain_i >= 0 and brain_i < brains.size():
		brains[brain_i].evo.report_lab(slot, g, score, metrics)


## Called by an arena when a match ends, so the league can keep score.
func report_match(a: Arena) -> void:
	total_matches += 1
	side_record[0 if a.last_result > 0 else (2 if a.last_result < 0 else 1)] += 1
	var winner := "draw"
	if a.last_result > 0:
		winner = "P%d (blue)" % a.index
	elif a.last_result < 0:
		winner = "P%d (red)" % pairing[a.index]
	last_match_summary = "arena %d: %s" % [a.index, winner]
	# Reshuffling and pruning both restart every arena, so they must not run in
	# the same breath — the reseating would throw away a round that has only
	# just been set up.
	if GameConfig.prune_interval > 0 and total_matches % GameConfig.prune_interval == 0:
		_prune_worst()
	elif GameConfig.pairing_interval > 0 and total_matches % GameConfig.pairing_interval == 0:
		_reshuffle_pairing()
	if randf() < GameConfig.migration_rate:
		_migrate()
	if headless and total_matches % arenas.size() == 0:
		var decided := side_record[0] + side_record[2]
		var lean := 100.0 * float(side_record[0]) / float(maxi(decided, 1))
		print("m%-4d %-20s | sides %dB %dD %dR (blue %.0f%% of decided) | prunes %d shuffles %d migr %d | lab %d gen %d" % [
			total_matches, last_match_summary, side_record[0], side_record[1],
			side_record[2], lean, prunes, reshuffles, migrations,
			lab.runs_done, policies[0].evo.generation])


## Retire the weakest policy and rebuild it from the strongest. Every policy is
## now measured the same way — points per match over both seats — because they
## all do the same job. There is no separate notion of "an opponent" to rank.
func _prune_worst() -> void:
	if policies.size() < 3:
		return                        # nothing left to face once one is rebuilt
	var worst := 0
	var best := 0
	for i in policies.size():
		if policies[i].strength() < policies[worst].strength():
			worst = i
		if policies[i].strength() > policies[best].strength():
			best = i
	if worst == best:
		return
	# The seed has to move with the match count, or every rebuild in a run would
	# start the same workshop over again.
	var fresh := PickerAgent.new(total_matches * 131 + worst + 7)
	# Inherit most of the strong sibling's workshop but keep a fresh picker: it
	# starts from proven machines instead of nothing, while still having to work
	# out its own way of using them rather than becoming a copy.
	fresh.evo.adopt_from(policies[best].evo, 0.6)
	policies[worst] = fresh
	# A rebuilt policy is a new opponent for whoever was facing it, so redraw the
	# pairing rather than dropping the newcomer into the retired one's fixtures.
	pairing = _new_pairing()
	_seat_all()
	prunes += 1
	status_line = "retired policy %d, reseeded from %d" % [worst, best]


## Move one proven design between two random workshops. Deliberately rare: the
## whole point of a league is that its members think differently.
func _migrate() -> void:
	var brains := all_brains()
	if brains.size() < 2:
		return
	var a := randi() % brains.size()
	var b := randi() % brains.size()
	if a == b:
		return
	var slot := randi() % GameConfig.n_slots
	brains[b].evo.receive_design(brains[a].evo.active_genome(slot))
	migrations += 1


# ------------------------------------------------------------------- camera

func _focus_arena(i: int) -> void:
	focus = clampi(i, 0, maxi(arenas.size() - 1, 0))
	cam.position = Vector2(1200.0, 300.0 + arenas[focus].y_offset)
	cam.zoom = Vector2(0.62, 0.62)
	status_line = "watching arena %d of %d" % [focus + 1, arenas.size()]


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE:
				running = not running
				get_tree().paused = not running
				status_line = "paused" if not running else "running"
			KEY_1: _set_speed(1.0)
			KEY_2: _set_speed(2.0)
			KEY_3: _set_speed(4.0)
			KEY_4: _set_speed(8.0)
			KEY_5: _set_speed(16.0)
			KEY_BRACKETLEFT: _focus_arena(focus - 1)
			KEY_BRACKETRIGHT: _focus_arena(focus + 1)
			KEY_C: _focus_arena(focus)
			KEY_H: hud.visible = not hud.visible
			KEY_G: lab.visible = not lab.visible
			KEY_S: save_state()
			KEY_ESCAPE:
				save_state()
				get_tree().change_scene_to_file("res://menu.tscn")
	elif event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			cam.zoom = (cam.zoom * 1.12).clamp(Vector2(0.05, 0.05), Vector2(3.0, 3.0))
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			cam.zoom = (cam.zoom / 1.12).clamp(Vector2(0.05, 0.05), Vector2(3.0, 3.0))
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = event.pressed
	elif event is InputEventMouseMotion and _panning:
		cam.position -= event.relative / cam.zoom


func _set_speed(s: float) -> void:
	time_scale = s
	GameConst.set_speed(s)
	status_line = "speed x%d (step %.1f ms)" % [int(s), GameConst.effective_step() * 1000.0]


# --------------------------------------------------------------- persistence

func save_state() -> void:
	var data: Array = []
	for p in policies:
		data.append(p.to_dict())
	var f := FileAccess.open(USER_SAVE_PATH, FileAccess.WRITE)
	if f == null:
		status_line = "save failed"
		return
	f.store_var({"version": 3, "matches": total_matches, "policies": data,
		"pairing": pairing, "sides": side_record}, true)
	f.close()
	status_line = "saved"


func _load_if_present(verbose: bool = false) -> void:
	if not FileAccess.file_exists(USER_SAVE_PATH):
		if verbose:
			status_line = "no save found"
		return
	var f := FileAccess.open(USER_SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var data = f.get_var(true)
	f.close()
	if typeof(data) != TYPE_DICTIONARY or int(data.get("version", 0)) != 3:
		status_line = "save was for a different configuration - starting fresh"
		return
	# A save holding a different number of policies describes a different league;
	# loading the overlap would leave the rest untrained and the standings
	# meaningless, so take all of it or none.
	var pd: Array = data.get("policies", [])
	if pd.size() != policies.size():
		status_line = "save had %d policies, this league has %d - starting fresh" % [
			pd.size(), policies.size()]
		return
	for i in policies.size():
		if not policies[i].load_dict(pd[i]):
			status_line = "save was for a different configuration - starting fresh"
			return
	var pr: PackedInt32Array = data.get("pairing", PackedInt32Array())
	if pr.size() == policies.size() and _is_derangement(pr):
		pairing = pr
	var sr: PackedInt32Array = data.get("sides", PackedInt32Array())
	if sr.size() == 3:
		side_record = sr
	total_matches = int(data.get("matches", 0))
	_seat_all()
	status_line = "loaded league of %d" % policies.size()


## A saved pairing is only usable if it is still a bijection with no fixed point.
## A corrupt or hand-edited one would otherwise seat a policy against itself, or
## leave a policy holding two red seats and none on blue.
func _is_derangement(p: PackedInt32Array) -> bool:
	var n := p.size()
	if n == 1:
		return true                   # self-play is the only option at this size
	var seen := {}
	for i in n:
		if p[i] < 0 or p[i] >= n or p[i] == i or seen.has(p[i]):
			return false
		seen[p[i]] = true
	return true


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		if not _saved_on_exit and not policies.is_empty():
			_saved_on_exit = true
			save_state()
