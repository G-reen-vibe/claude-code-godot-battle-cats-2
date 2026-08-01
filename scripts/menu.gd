extends Control

## Start screen. Built in code rather than laid out by hand in the scene file
## because it is a plain stack of labelled rows, and a loop describing them is
## easier to keep honest than forty nodes of TSCN.

const ROWS := [
	{"key": "match_time", "label": "Match length", "unit": "s", "min": 30.0, "max": 300.0, "step": 10.0,
		"hint": "How long before a draw is called."},
	{"key": "money_rate", "label": "Income", "unit": "$/s", "min": 8.0, "max": 90.0, "step": 2.0,
		"hint": "Higher means more units on the field and faster learning."},
	{"key": "max_units", "label": "Units per side", "unit": "", "min": 4.0, "max": 20.0, "step": 1.0,
		"hint": "The field cap. Raise for bigger battles, lower for speed."},
	{"key": "novelty_weight", "label": "Novelty reward", "unit": "", "min": 0.0, "max": 15.0, "step": 0.5,
		"hint": "Pressure to behave unlike anything seen before. This is what\nmakes the lineages diverge; at 0 they all converge."},
	{"key": "lab_lanes", "label": "Lab lanes per tower", "unit": "", "min": 2.0, "max": 20.0, "step": 1.0,
		"hint": "Parallel design evaluations per workshop. Every tower in the\nleague gets this many, so total cost scales with arena count."},
	{"key": "speed", "label": "Starting speed", "unit": "x", "min": 1.0, "max": 16.0, "step": 1.0,
		"hint": "Physics stays identical at every speed; it just costs more."},
	{"key": "arena_count", "label": "Arenas", "unit": "", "min": 1.0, "max": 8.0, "step": 1.0,
		"hint": "Blue plays all of them at once, each against a different\nopponent. More arenas = more experience per second and less\noverfitting to one rival."},
	{"key": "prune_interval", "label": "Retire weakest every", "unit": " m", "min": 0.0, "max": 200.0, "step": 10.0,
		"hint": "Matches between retiring the least threatening opponent and\nrebuilding it from a strong one. 0 disables."},
	{"key": "migration_rate", "label": "Design migration", "unit": "", "min": 0.0, "max": 0.5, "step": 0.01,
		"hint": "Chance per match that one design moves between workshops.\nKeep low: heavy migration collapses the league into one\nstrategy, and then it teaches blue nothing."},
	{"key": "n_slots", "label": "Designs per tower", "unit": "", "min": 4.0, "max": 16.0, "step": 1.0,
		"hint": "How many distinct machines each side develops. Resizes the\npicker's brain, so changing it starts training over."},
	{"key": "entropy_target", "label": "Entropy penalty", "unit": "", "min": 0.0, "max": 1.0, "step": 0.02,
		"hint": "How hard the picker is pushed to keep every design in use.\nAt 0 it may settle on a favourite and ignore the rest."},
	{"key": "lab_weight", "label": "Proving-ground weight", "unit": "", "min": 0.0, "max": 3.0, "step": 0.1,
		"hint": "Lab results vs battle results when ranking designs. The lab is\nclean and plentiful, the arena is noisy and real. At 0, only\nbattles count and evolution slows to a crawl."},
	{"key": "tower_hp", "label": "Tower health", "unit": "", "min": 600.0, "max": 8000.0, "step": 200.0,
		"hint": "Lower for decisive matches, higher for long sieges."},
	{"key": "max_parts", "label": "Max parts per machine", "unit": "", "min": 3.0, "max": 14.0, "step": 1.0,
		"hint": "Complexity ceiling for an evolved design."},
	{"key": "creature_lifetime", "label": "Unit lifetime", "unit": "s", "min": 15.0, "max": 120.0, "step": 5.0,
		"hint": "How long a machine survives before it is recalled."},
]

var spins: Dictionary = {}
var status: Label
var continue_box: CheckBox


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	var bg := ColorRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.color = Color(0.055, 0.063, 0.094)
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(bg)

	var scroll := ScrollContainer.new()
	scroll.set_anchors_preset(Control.PRESET_FULL_RECT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	add_child(scroll)

	var centre := CenterContainer.new()
	centre.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	centre.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(centre)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 8)
	col.custom_minimum_size = Vector2(640, 0)
	centre.add_child(col)

	col.add_child(_title("NEURAL CREATURE SIEGE", 30, Color(0.88, 0.93, 1.0)))
	col.add_child(_title(
		"Two towers evolve creatures out of thirty parts and fight with them.\n"
		+ "Nobody is playing; you are watching two learning systems argue.",
		13, Color(0.60, 0.66, 0.76)))
	col.add_child(_spacer(10))

	for row in ROWS:
		col.add_child(_make_row(row))

	col.add_child(_spacer(8))
	continue_box = CheckBox.new()
	continue_box.text = "Continue from saved training"
	continue_box.button_pressed = GameConfig.continue_training and GameConfig.has_save()
	continue_box.disabled = not GameConfig.has_save()
	col.add_child(continue_box)

	status = Label.new()
	status.add_theme_font_size_override("font_size", 12)
	status.add_theme_color_override("font_color", Color(0.55, 0.62, 0.72))
	col.add_child(status)
	_refresh_status()

	col.add_child(_spacer(6))
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 10)
	col.add_child(buttons)

	var start := Button.new()
	start.text = "  Start  "
	start.custom_minimum_size = Vector2(200, 44)
	start.pressed.connect(_on_start)
	buttons.add_child(start)

	var reset := Button.new()
	reset.text = "  Reset settings  "
	reset.custom_minimum_size = Vector2(170, 44)
	reset.pressed.connect(_on_reset_settings)
	buttons.add_child(reset)

	var wipe := Button.new()
	wipe.text = "  Wipe all learning  "
	wipe.custom_minimum_size = Vector2(200, 44)
	wipe.add_theme_color_override("font_color", Color(1.0, 0.62, 0.55))
	wipe.pressed.connect(_on_wipe)
	buttons.add_child(wipe)

	start.grab_focus()


func _title(text: String, size: int, col: Color) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return l


func _spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(0, h)
	return c


func _make_row(row: Dictionary) -> Control:
	var box := VBoxContainer.new()
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 12)
	box.add_child(line)

	var name_label := Label.new()
	name_label.text = row["label"]
	name_label.custom_minimum_size = Vector2(190, 0)
	name_label.add_theme_color_override("font_color", Color(0.85, 0.89, 0.96))
	line.add_child(name_label)

	var spin := SpinBox.new()
	spin.min_value = row["min"]
	spin.max_value = row["max"]
	spin.step = row["step"]
	spin.value = GameConfig.get_value(row["key"])
	spin.custom_minimum_size = Vector2(110, 0)
	spin.suffix = row["unit"]
	line.add_child(spin)
	spins[row["key"]] = spin

	var hint := Label.new()
	hint.text = row["hint"]
	hint.add_theme_font_size_override("font_size", 11)
	hint.add_theme_color_override("font_color", Color(0.48, 0.54, 0.64))
	box.add_child(hint)
	return box


func _refresh_status() -> void:
	if GameConfig.has_save():
		status.text = "Saved training found (%.0f KB). Unchecking the box above starts fresh\nwithout deleting it; Wipe removes it permanently." % GameConfig.save_size_kb()
	else:
		status.text = "No saved training — this will be a fresh start."


func _apply() -> void:
	for row in ROWS:
		GameConfig.set_value(row["key"], float(spins[row["key"]].value))
	GameConfig.continue_training = continue_box.button_pressed


func _on_start() -> void:
	_apply()
	get_tree().change_scene_to_file("res://main.tscn")


func _on_reset_settings() -> void:
	GameConfig.defaults()
	for row in ROWS:
		spins[row["key"]].value = GameConfig.get_value(row["key"])
	continue_box.button_pressed = GameConfig.has_save()


## Two-step, because there is no undo and a run can represent hours of training.
var _wipe_armed := false

func _on_wipe() -> void:
	if not GameConfig.has_save():
		status.text = "Nothing to wipe."
		return
	if not _wipe_armed:
		_wipe_armed = true
		status.text = "Press again to permanently delete all saved training."
		return
	_wipe_armed = false
	var ok := GameConfig.wipe_training()
	continue_box.button_pressed = false
	continue_box.disabled = true
	status.text = "Training wiped — both towers start from nothing." if ok \
		else "Could not remove the save file."
