class_name GameConfig
extends RefCounted

## Runtime-adjustable settings, chosen on the start screen.
##
## Everything in GameConst is a fixed property of the simulation; everything
## here is a knob a person might reasonably want to turn between runs without
## editing code. Static vars persist across scene changes, so the menu writes
## them once and the game reads them from then on.

const SAVE_PATH := "user://neural_siege.save"

static var match_time: float = 60.0
static var money_rate: float = 30.0
static var max_units: int = 20
static var novelty_weight: float = 2
static var lab_lanes: int = 6
static var speed: float = 1.0
static var continue_training: bool = false

## How many distinct designs each tower keeps on its workbench. This resizes the
## picker's observation vector and action space, so changing it invalidates a
## saved brain — the loader detects the mismatch and starts fresh.
static var n_slots: int = 10
## Fraction of maximum design-usage entropy the picker is pushed to maintain.
## Higher keeps every design in circulation; lower lets it specialise.
static var entropy_target: float = 0.6
## Weight of proving-ground results against arena results when ranking designs.
## The lab is clean, cheap and plentiful; the arena is noisy, slow and real.
static var lab_weight: float = 1.0
static var tower_hp: float = 1000.0
static var max_parts: int = 10
static var creature_lifetime: float = 80.0
## Arenas running at once, which is also the size of the population: arena i
## seats policy i on blue, and red is a shuffled pairing of the same policies,
## so every policy plays both sides at once against two different opponents.
static var arena_count: int = 5
## Matches between reshuffling which policy faces which. Low enough that nobody
## settles into beating one specific opponent, high enough that a matchup lasts
## long enough to teach something.
static var pairing_interval: int = 40
## Matches between retiring the weakest policy. 0 disables pruning.
static var prune_interval: int = 20
## Chance per finished match that one design moves between two workshops. Kept
## low on purpose — heavy migration collapses the league into one strategy.
static var migration_rate: float = 0.04


## Proving-ground lanes are configured PER WORKSHOP. The population has one
## workshop per policy and they all share the lab, so a fixed total would divide
## evolution speed by the number of arenas the moment you added any.
static func total_lab_lanes() -> int:
	return lab_lanes * maxi(arena_count, 1)


static func n_actions() -> int:
	return n_slots + 1


static func act_hold() -> int:
	return n_slots


static func obs_dim() -> int:
	return GameConst.GLOBAL_OBS + n_slots * GameConst.SLOT_OBS


## Static vars are not reachable through Object.get(), so the menu goes through
## these rather than duplicating the field list.
static func get_value(key: String) -> float:
	match key:
		"match_time": return match_time
		"money_rate": return money_rate
		"max_units": return float(max_units)
		"novelty_weight": return novelty_weight
		"lab_lanes": return float(lab_lanes)
		"speed": return speed
		"n_slots": return float(n_slots)
		"entropy_target": return entropy_target
		"lab_weight": return lab_weight
		"tower_hp": return tower_hp
		"max_parts": return float(max_parts)
		"creature_lifetime": return creature_lifetime
		"arena_count": return float(arena_count)
		"pairing_interval": return float(pairing_interval)
		"prune_interval": return float(prune_interval)
		"migration_rate": return migration_rate
	return 0.0


static func set_value(key: String, v: float) -> void:
	match key:
		"match_time": match_time = v
		"money_rate": money_rate = v
		"max_units": max_units = int(v)
		"novelty_weight": novelty_weight = v
		"lab_lanes": lab_lanes = int(v)
		"speed": speed = v
		"n_slots": n_slots = int(v)
		"entropy_target": entropy_target = v
		"lab_weight": lab_weight = v
		"tower_hp": tower_hp = v
		"max_parts": max_parts = int(v)
		"creature_lifetime": creature_lifetime = v
		"arena_count": arena_count = int(v)
		"pairing_interval": pairing_interval = int(v)
		"prune_interval": prune_interval = int(v)
		"migration_rate": migration_rate = v


static func defaults() -> void:
	match_time = 60.0
	money_rate = 30.0
	max_units = 20
	novelty_weight = 2
	lab_lanes = 6
	speed = 1.0
	continue_training = false
	n_slots = 10
	entropy_target = 0.6
	lab_weight = 1.0
	tower_hp = 1000.0
	max_parts = 10
	creature_lifetime = 80.0
	arena_count = 5
	pairing_interval = 40
	prune_interval = 20
	migration_rate = 0.04


static func has_save() -> bool:
	return FileAccess.file_exists(SAVE_PATH)


## Delete everything the towers have learned: both pickers and all twenty
## design lineages. There is no undo, which is why the menu asks first.
static func wipe_training() -> bool:
	if not has_save():
		return false
	var err := DirAccess.remove_absolute(ProjectSettings.globalize_path(SAVE_PATH))
	return err == OK


static func save_size_kb() -> float:
	if not has_save():
		return 0.0
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return 0.0
	var n := f.get_length()
	f.close()
	return float(n) / 1024.0
