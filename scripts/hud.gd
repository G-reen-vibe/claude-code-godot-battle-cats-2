extends Control

## Read-only telemetry. Everything here is derived from the live agents so you
## can watch the picker's action distribution and the workshop's search at once.

@onready var top_bar: Label = $TopBar
@onready var left_panel: Label = $LeftPanel
@onready var right_panel: Label = $RightPanel
@onready var bottom_bar: Label = $BottomBar

const BAR_W := 8


static func _bar(frac: float) -> String:
	var n := int(round(clampf(frac, 0.0, 1.0) * BAR_W))
	return "#".repeat(n) + ".".repeat(BAR_W - n)


func refresh(mgr: Node) -> void:
	if top_bar == null:
		return
	var blue: PickerAgent = mgr.blue
	var wr := 100.0 * float(mgr.blue_record[0]) / float(maxi(mgr.total_matches, 1))
	top_bar.text = "NEURAL CREATURE SIEGE   %d arenas   speed x%d   BLUE %d-%d-%d (%.0f%% win)   %s\n%s   retired %d   migrations %d   lab runs %d" % [
		mgr.arenas.size(), int(mgr.time_scale), mgr.blue_record[0], mgr.blue_record[1],
		mgr.blue_record[2], wr, mgr.status_line, mgr.last_match_summary,
		mgr.prunes, mgr.migrations, mgr.lab.runs_done]
	left_panel.text = _brain_panel(mgr, blue, "BLUE (plays every arena)")
	right_panel.text = _league_panel(mgr)
	bottom_bar.text = "[space] pause   [1-5] speed   [ [ ] ] switch arena   [C] recentre   [S] save   [H] hide UI   [G] proving ground   [esc] menu"


## The champion's workbench, in full.
func _brain_panel(mgr: Node, a: PickerAgent, title: String) -> String:
	var arena: Arena = mgr.arenas[mgr.focus]
	var t: Tower = arena.towers[0]
	var evo: Evolver = a.evo
	var lines: Array[String] = []
	lines.append("%s   arena %d" % [title, mgr.focus + 1])
	lines.append("$%4d  hp %4d/%d  units %d   t %4.1f/%.0f" % [
		int(t.money), int(t.hp), int(t.max_hp), arena.creatures_of(0).size(),
		arena.match_time, GameConfig.match_time])
	lines.append("ppo: upd %d  ent %.3f  floor %.2f  H %.2f  KL %+.3f" % [
		a.ppo.updates_done, a.ppo.ent_coef, a.ppo.explore_floor,
		a.ppo.last_entropy, a.ppo.last_kl])
	lines.append("workshop: gen %d  kept %d  reseeded %d  usageH %.2f/%.2f" % [
		evo.generation, evo.promotions, evo.culls,
		a.usage_entropy(), log(float(GameConfig.n_slots))])
	lines.append(" #  pick      use%  gen  best cost pt sig    fit  recipe")
	for i in GameConfig.n_slots:
		var p := a.last_probs[i] if i < a.last_probs.size() else 0.0
		var marker := ">" if a.last_action == i else " "
		lines.append("%s%d %s %3.0f%% %s" % [
			marker, i, _bar(p), a._usage_share(i) * 100.0, evo.summary(i)])
	return "\n".join(lines)


## Every opponent at a glance, so a stale or dominant one is obvious.
func _league_panel(mgr: Node) -> String:
	var lines: Array[String] = []
	lines.append("THE LEAGUE   (blue faces all of them at once)")
	lines.append("arena  opp W-D-L   winrate  gen  best design")
	for i in mgr.arenas.size():
		var a: Arena = mgr.arenas[i]
		var r: PickerAgent = mgr.reds[i]
		var played := r.wins + r.losses + r.draws
		var wr := 100.0 * float(r.wins) / float(maxi(played, 1))
		var best := 0
		for k in GameConfig.n_slots:
			if r.evo.best_lab(k) > r.evo.best_lab(best):
				best = k
		lines.append("%s %d   %3d-%3d-%3d  %4.0f%%  %4d  %s" % [
			">" if i == mgr.focus else " ", i + 1, r.wins, r.draws, r.losses, wr,
			r.evo.generation, r.evo.active_genome(best).describe()])
	lines.append("")
	lines.append("hp this match:")
	for i in mgr.arenas.size():
		var a: Arena = mgr.arenas[i]
		lines.append("  %d  blue %4d  red %4d   %4.1fs" % [
			i + 1, int(a.towers[0].hp), int(a.towers[1].hp), a.match_time])
	return "\n".join(lines)
