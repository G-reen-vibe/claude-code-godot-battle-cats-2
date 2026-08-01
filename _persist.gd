extends SceneTree

## Temporary probe: save a league mid-run, load it back, confirm it survives.

var mgr = null
var second = null
var phase := 0
var saved := {}
var failures := 0


func _initialize() -> void:
	GameConfig.arena_count = 4
	GameConfig.match_time = 20.0
	GameConfig.lab_lanes = 1
	GameConfig.continue_training = false
	var scene: PackedScene = load("res://main.tscn")
	mgr = scene.instantiate()
	root.add_child(mgr)


func check(label: String, ok: bool, detail: String) -> void:
	if not ok:
		failures += 1
	print("PERSIST [%s] %-42s %s" % ["PASS" if ok else "FAIL", label, detail])


func _process(_delta: float) -> bool:
	if phase == 0:
		if mgr == null or mgr.total_matches < 12:
			return false
		saved = {"matches": mgr.total_matches, "sides": Array(mgr.side_record),
			"pairing": Array(mgr.pairing), "wins": [], "updates": []}
		for p in mgr.policies:
			saved["wins"].append([p.wins, p.draws, p.losses,
				Array(p.side_wins), Array(p.side_losses), Array(p.side_draws)])
			saved["updates"].append(p.ppo.updates_done)
		mgr.save_state()
		print("PERSIST saved at %d matches: %s" % [mgr.total_matches, mgr.status_line])
		root.remove_child(mgr)
		mgr.queue_free()
		mgr = null
		phase = 1
		return false

	if phase == 1:
		GameConfig.continue_training = true
		var scene: PackedScene = load("res://main.tscn")
		second = scene.instantiate()
		root.add_child(second)
		phase = 2
		return false

	if phase == 2 and second != null and second.arenas.size() > 0:
		print("PERSIST reload: %s" % second.status_line)
		check("match count restored", second.total_matches == int(saved["matches"]),
			"%d vs %d" % [second.total_matches, int(saved["matches"])])
		check("side record restored", Array(second.side_record) == saved["sides"],
			"%s vs %s" % [str(Array(second.side_record)), str(saved["sides"])])
		check("pairing restored", Array(second.pairing) == saved["pairing"],
			"%s vs %s" % [str(Array(second.pairing)), str(saved["pairing"])])
		var recs_ok := true
		var upd_ok := true
		for i in second.policies.size():
			var p = second.policies[i]
			var want: Array = saved["wins"][i]
			if [p.wins, p.draws, p.losses, Array(p.side_wins),
					Array(p.side_losses), Array(p.side_draws)] != want:
				recs_ok = false
			if p.ppo.updates_done != int(saved["updates"][i]):
				upd_ok = false
		check("per-policy records restored (both sides)", recs_ok, "")
		check("ppo update counts restored", upd_ok, "")
		var seated := true
		for i in second.arenas.size():
			if second.arenas[i].blue != second.policies[i] \
					or second.arenas[i].red != second.policies[second.pairing[i]]:
				seated = false
		check("arenas reseated from the loaded pairing", seated, "")
		print("PERSIST === %d failure(s) ===" % failures)
		quit()
	return false
