extends Node2D

## The league.
##
## One blue brain plays every arena at once, each against a different opponent.
## That does two things: it multiplies the experience the shared learner gathers
## per second of wall clock, and — more importantly — it stops the learner
## overfitting to one adversary's quirks, which is the standard failure of naive
## self-play.
##
## Opponents learn too, so this is a coevolving population rather than a fixed
## curriculum. The weakest opponent is periodically retired and rebuilt, and
## designs migrate between workshops at a deliberately low rate: enough to
## spread a genuinely good idea, not enough to make every tower converge on the
## same one. A league whose members all play alike teaches the champion nothing.

const USER_SAVE_PATH := "user://neural_siege.save"

@onready var cam: Camera2D = $Camera2D
@onready var hud: Control = $HUD/Root

var blue: PickerAgent
var reds: Array[PickerAgent] = []
var arenas: Array[Arena] = []
var lab: ProvingGround = null

var running: bool = true
var time_scale: float = 1.0
var headless: bool = false
var status_line: String = "ready"
var last_match_summary: String = ""
var focus: int = 0                  # which arena the camera is watching

var total_matches: int = 0
var blue_record: PackedInt32Array = PackedInt32Array([0, 0, 0])
var prunes: int = 0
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

	blue = PickerAgent.new(1)
	for i in GameConfig.arena_count:
		var r := PickerAgent.new(i + 2)
		reds.append(r)
		var a := Arena.new()
		a.blue = blue
		a.red = r
		a.blue_seat = PickerAgent.new_seat()
		a.red_seat = PickerAgent.new_seat()
		a.league = self
		add_child(a)
		a.setup(i)
		a.start_match()
		arenas.append(a)

	if GameConfig.continue_training:
		_load_if_present()
	# A league is roughly arena_count times the physics of a single match, so the
	# old headless 6x would be ~30x the original load. Speed is honest work now.
	_set_speed(2.0 if headless else GameConfig.speed)
	_focus_arena(0)


## Every brain in the league needs proving-ground time, not just the champion.
func all_brains() -> Array:
	var out: Array = [blue]
	for r in reds:
		out.append(r)
	return out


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
	blue_record[0 if a.last_result > 0 else (2 if a.last_result < 0 else 1)] += 1
	last_match_summary = "arena %d: %s" % [a.index,
		("BLUE" if a.last_result > 0 else ("RED %d" % a.index if a.last_result < 0 else "draw"))]
	if GameConfig.prune_interval > 0 and total_matches % GameConfig.prune_interval == 0:
		_prune_worst()
	if randf() < GameConfig.migration_rate:
		_migrate()
	if headless and total_matches % arenas.size() == 0:
		var wr := 100.0 * float(blue_record[0]) / float(maxi(total_matches, 1))
		print("m%-4d %-18s | blue %dW %dD %dL (%.0f%%) | prunes %d migr %d | lab %d gen %d" % [
			total_matches, last_match_summary, blue_record[0], blue_record[1],
			blue_record[2], wr, prunes, migrations, lab.runs_done, blue.evo.generation])


## Retire the opponent least able to trouble blue and rebuild it from a strong
## sibling. A league of pushovers stops being a curriculum.
func _prune_worst() -> void:
	if reds.size() < 2:
		return
	var worst := 0
	var best := 0
	for i in reds.size():
		if _red_strength(i) < _red_strength(worst):
			worst = i
		if _red_strength(i) > _red_strength(best):
			best = i
	if worst == best:
		return
	var fresh := PickerAgent.new(total_matches + worst + 7)
	# Inherit most of the strong sibling's workshop but keep a fresh picker: it
	# starts from proven machines instead of nothing, while still having to work
	# out its own way of using them rather than becoming a copy.
	fresh.evo.adopt_from(reds[best].evo, 0.6)
	reds[worst] = fresh
	arenas[worst].red = fresh
	arenas[worst].red_seat = PickerAgent.new_seat()
	arenas[worst].start_match()
	prunes += 1
	status_line = "retired opponent %d, reseeded from %d" % [worst, best]


func _red_strength(i: int) -> float:
	var r: PickerAgent = reds[i]
	var played := r.wins + r.losses + r.draws
	if played < 3:
		return 0.5
	return float(r.wins) / float(played)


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
	var reds_data: Array = []
	for r in reds:
		reds_data.append(r.to_dict())
	var f := FileAccess.open(USER_SAVE_PATH, FileAccess.WRITE)
	if f == null:
		status_line = "save failed"
		return
	f.store_var({"version": 2, "matches": total_matches,
		"blue": blue.to_dict(), "reds": reds_data}, true)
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
	if typeof(data) != TYPE_DICTIONARY or int(data.get("version", 0)) != 2:
		status_line = "save was for a different configuration - starting fresh"
		return
	if not blue.load_dict(data.get("blue", {})):
		status_line = "save was for a different configuration - starting fresh"
		return
	var rd: Array = data.get("reds", [])
	for i in mini(rd.size(), reds.size()):
		reds[i].load_dict(rd[i])
	total_matches = int(data.get("matches", 0))
	status_line = "loaded league"


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		if not _saved_on_exit and blue != null:
			_saved_on_exit = true
			save_state()
