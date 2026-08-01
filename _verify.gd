extends SceneTree

## Temporary verification of the league invariants.

var mgr = null
var checked_initial := false
var seen := 0
var failures := 0
var reshuffles_seen := 0


func _initialize() -> void:
	GameConfig.arena_count = 5
	GameConfig.pairing_interval = 20
	GameConfig.prune_interval = 0
	GameConfig.match_time = 25.0
	GameConfig.lab_lanes = 2
	var scene: PackedScene = load("res://main.tscn")
	mgr = scene.instantiate()
	root.add_child(mgr)


func check(label: String, ok: bool, detail: String) -> void:
	if not ok:
		failures += 1
	print("VERIFY [%s] %-46s %s" % ["PASS" if ok else "FAIL", label, detail])


func check_invariants(tag: String) -> void:
	var n: int = mgr.policies.size()
	var blue_seats := {}
	var red_seats := {}
	var self_play := 0
	for i in mgr.arenas.size():
		var a = mgr.arenas[i]
		blue_seats[a.blue] = int(blue_seats.get(a.blue, 0)) + 1
		red_seats[a.red] = int(red_seats.get(a.red, 0)) + 1
		if a.blue == a.red:
			self_play += 1
		if a.blue != mgr.policies[i]:
			check("%s: arena %d blue is policy %d" % [tag, i, i], false, "mismatch")
	var every_both := true
	for p in mgr.policies:
		if int(blue_seats.get(p, 0)) != 1 or int(red_seats.get(p, 0)) != 1:
			every_both = false
	check("%s: every policy holds 1 blue + 1 red seat" % tag, every_both,
		"%d policies, %d arenas" % [n, mgr.arenas.size()])
	check("%s: nobody is paired against itself" % tag, self_play == 0,
		"%d self-pairings" % self_play)


func _process(_delta: float) -> bool:
	if mgr == null or mgr.arenas.size() == 0:
		return false
	if not checked_initial:
		checked_initial = true
		var pairs: Array = []
		for i in mgr.arenas.size():
			pairs.append("a%d: P%d vs P%d" % [i, i, mgr.pairing[i]])
		print("VERIFY seating -> %s" % ", ".join(pairs))
		check_invariants("initial")

	if mgr.reshuffles > reshuffles_seen:
		reshuffles_seen = mgr.reshuffles
		check_invariants("after reshuffle %d" % reshuffles_seen)

	if mgr.total_matches > seen:
		seen = mgr.total_matches
	if seen >= 70:
		print("VERIFY --- after %d matches ---" % seen)
		var all_both := true
		var all_learning := true
		for i in mgr.policies.size():
			var p = mgr.policies[i]
			var nb: int = p.side_wins[0] + p.side_losses[0] + p.side_draws[0]
			var nr: int = p.side_wins[1] + p.side_losses[1] + p.side_draws[1]
			if nb == 0 or nr == 0:
				all_both = false
			if p.ppo.updates_done == 0:
				all_learning = false
			print("VERIFY   P%d  blue-side matches %2d  red-side matches %2d  ppo updates %2d  buf %3d  gen %d" % [
				i, nb, nr, p.ppo.updates_done, p.ppo.obs_buf.size(), p.evo.generation])
		check("every policy played BOTH sides", all_both, "")
		check("every policy ran PPO updates", all_learning, "")
		check("reshuffles happened", reshuffles_seen > 0, "%d" % reshuffles_seen)
		print("VERIFY === %d failure(s) ===" % failures)
		quit()
	return false
