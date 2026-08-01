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
	var focused: PickerAgent = mgr.arenas[mgr.focus].blue
	# Share of *decided* matches won from the left-hand seat. Draws are excluded
	# because they say nothing about handedness, and there are enough of them to
	# drag the figure toward 0% if they are counted as losses. 50% is even.
	var decided: int = mgr.side_record[0] + mgr.side_record[2]
	var lean := 100.0 * float(mgr.side_record[0]) / float(maxi(decided, 1))
	top_bar.text = "NEURAL CREATURE SIEGE   %d policies   speed x%d   sides %dB %dD %dR (blue %.0f%% of decided)   %s\n%s   retired %d   reshuffles %d   migrations %d   lab runs %d" % [
		mgr.policies.size(), int(mgr.time_scale), mgr.side_record[0],
		mgr.side_record[1], mgr.side_record[2], lean, mgr.status_line,
		mgr.last_match_summary, mgr.prunes, mgr.reshuffles, mgr.migrations,
		mgr.lab.runs_done]
	left_panel.text = _brain_panel(mgr, focused, "P%d (blue here, red in arena %d)" % [
		mgr.focus, _red_seat_of(mgr, mgr.focus)])
	right_panel.text = _league_panel(mgr)
	bottom_bar.text = "[space] pause   [1-5] speed   [ [ ] ] switch arena   [C] recentre   [S] save   [H] hide UI   [G] proving ground   [esc] menu"


## Which arena a policy is currently playing its red match in. The pairing is a
## bijection, so this always exists and is always unique.
func _red_seat_of(mgr: Node, policy_index: int) -> int:
	for i in mgr.arenas.size():
		if mgr.pairing[i] == policy_index:
			return i
	return policy_index


## The focused arena's blue policy and its workbench, in full.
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


## The whole population at a glance. The two per-side rates are the useful pair:
## a gap between them is either a policy that has only learned one end of the
## field, or a field that is not even.
func _league_panel(mgr: Node) -> String:
	var lines: Array[String] = []
	lines.append("THE POPULATION   (each plays one blue seat and one red seat)")
	lines.append("policy  W-D-L    pts   asB   asR  gen  best design")
	for i in mgr.policies.size():
		var p: PickerAgent = mgr.policies[i]
		var best := 0
		for k in GameConfig.n_slots:
			if p.evo.best_lab(k) > p.evo.best_lab(best):
				best = k
		lines.append("%sP%-4d %3d-%3d-%3d %4.0f%% %4.0f%% %4.0f%% %4d  %s" % [
			">" if i == mgr.focus else " ", i, p.wins, p.draws, p.losses,
			p.strength() * 100.0, p.side_strength(0) * 100.0,
			p.side_strength(1) * 100.0, p.evo.generation,
			p.evo.active_genome(best).describe()])
	lines.append("")
	lines.append("this round:")
	for i in mgr.arenas.size():
		var a: Arena = mgr.arenas[i]
		lines.append("  %sarena %d  P%d %4d  vs  P%d %4d   %4.1fs" % [
			">" if i == mgr.focus else " ", i, i, int(a.towers[0].hp),
			mgr.pairing[i], int(a.towers[1].hp), a.match_time])
	return "\n".join(lines)
