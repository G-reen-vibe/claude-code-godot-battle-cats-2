class_name GameConst
extends RefCounted

## Central tuning + the part catalogue that creature recipes are stitched from.
## Everything a designer would want to fiddle with lives here.

# ---------------------------------------------------------------- part types
##
## Thirty parts in three groups. The design rule throughout: a part is
## different from its neighbours because of what it does in *space* — how far it
## reaches, how high it gets, how hard it is to push, what it blocks — not
## because it carries a bigger number or a different damage label. There is no
## power, no heat, no ammunition and no resource bookkeeping; everything a part
## does, it does through mass, geometry and contact.
##
## Counters are therefore geometric and emerge on their own:
##   an anchored bulwark stops a ground rush but cannot chase anything;
##   a flyer goes straight over the bulwark but is helpless against reach;
##   a mast-and-spear rig gets height but is slow and top-heavy;
##   a mortar lobs over the bulwark but a bolter's flat shot is blocked by it;
##   a harpoon drags a flyer out of the sky but is useless against ground.

const CORE := 0
# --- movement -------------------------------------------------------------
const WHEEL := 1
const TREAD := 2
const LEG := 3
const HOPPER := 4
const CRAWLER := 5
const WING := 6
const ROTOR := 7
const GLIDER := 8
const BLADDER := 9
const JET := 10
# --- combat ---------------------------------------------------------------
const SPIKE := 11
const BLADE := 12
const SPEAR := 13
const FLAIL := 14
const HAMMER := 15
const SPINNER := 16
const RAM := 17
const MORTAR := 18
const BOLTER := 19
const HARPOON := 20
const CHARGE := 21
# --- utility --------------------------------------------------------------
const PLATE := 22
const BULWARK := 23
const ANCHOR := 24
const MAST := 25
const GYRO := 26
const MENDER := 27
const BRACE := 28
const HOOK := 29
const BALLAST := 30
const N_PART_TYPES := 31

# behaviour kinds
const M_NONE := 0
const M_SPIN := 1        # driven wheel/tread against the ground
const M_OSC := 2         # limb on an angle servo
const M_JET := 3         # constant force along its own axis
const M_WING := 4        # flapping surface working against anisotropic drag
const M_ROTOR := 5       # continuous spin, lift along its hub
const M_CRAWL := 6       # periodic linear shove
const M_HOP := 7         # periodic hard shove, only while touching something
const M_SPINNER := 8     # free-spinning blade
const M_GUN := 9         # fires a projectile
const M_GYRO := 10       # torques the machine upright
const M_MEND := 11       # repairs the machine over time
const M_HOOK := 12       # brakes whatever it touches

# projectile flavours
const SHOT_FLAT := 0     # fast, flat, stopped by anything solid in the way
const SHOT_ARC := 1      # lobbed, clears blockers, slow
const SHOT_TETHER := 2   # drags what it hits back towards the firer

const PART_DEFS := {
	CORE: {"name": "core", "abbr": "co", "cost": 16.0, "density": 1.10, "hp": 2.40,
		"dmg": 0.15, "tangent": 0.10, "grav": 1.0, "fric": 0.70, "bounce": 0.05,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.94, 0.94, 1.00),
		"lmin": 26.0, "lmax": 46.0, "tmin": 22.0, "tmax": 40.0},

	# ---- movement --------------------------------------------------------
	WHEEL: {"name": "wheel", "abbr": "wh", "cost": 15.0, "density": 0.80, "hp": 1.20,
		"dmg": 0.20, "tangent": 0.35, "grav": 1.0, "fric": 1.80, "bounce": 0.05,
		"drag": 0.0, "motor": M_SPIN, "round": true, "color": Color(0.90, 0.70, 0.25),
		"lmin": 18.0, "lmax": 58.0, "tmin": 8.0, "tmax": 8.0},
	TREAD: {"name": "tread", "abbr": "td", "cost": 16.0, "density": 1.50, "hp": 1.80,
		"dmg": 0.22, "tangent": 0.30, "grav": 1.0, "fric": 3.20, "bounce": 0.01,
		"drag": 0.0, "motor": M_SPIN, "round": true, "color": Color(0.72, 0.60, 0.30),
		"lmin": 20.0, "lmax": 44.0, "tmin": 8.0, "tmax": 8.0},
	LEG: {"name": "leg", "abbr": "lg", "cost": 6.0, "density": 0.90, "hp": 1.50,
		"dmg": 0.15, "tangent": 0.30, "grav": 1.0, "fric": 1.40, "bounce": 0.05,
		"drag": 0.0, "motor": M_OSC, "round": false, "color": Color(0.38, 0.78, 0.52),
		"lmin": 20.0, "lmax": 78.0, "tmin": 7.0, "tmax": 16.0},
	HOPPER: {"name": "hopper", "abbr": "hp", "cost": 10.0, "density": 1.00, "hp": 1.20,
		"dmg": 0.20, "tangent": 0.15, "grav": 1.0, "fric": 1.30, "bounce": 0.25,
		"drag": 0.0, "motor": M_HOP, "round": false, "color": Color(0.50, 0.85, 0.35),
		"lmin": 20.0, "lmax": 60.0, "tmin": 10.0, "tmax": 26.0},
	CRAWLER: {"name": "crawler", "abbr": "cr", "cost": 5.0, "density": 1.20, "hp": 1.70,
		"dmg": 0.15, "tangent": 0.15, "grav": 1.0, "fric": 1.60, "bounce": 0.02,
		"drag": 0.0, "motor": M_CRAWL, "round": false, "color": Color(0.62, 0.72, 0.42),
		"lmin": 16.0, "lmax": 46.0, "tmin": 8.0, "tmax": 20.0},
	WING: {"name": "wing", "abbr": "wg", "cost": 7.0, "density": 0.35, "hp": 1.80,
		"dmg": 0.10, "tangent": 0.55, "grav": 1.0, "fric": 0.40, "bounce": 0.05,
		"drag": 3.4, "motor": M_WING, "round": false, "color": Color(0.62, 0.86, 0.95),
		"lmin": 30.0, "lmax": 96.0, "tmin": 4.0, "tmax": 12.0},
	ROTOR: {"name": "rotor", "abbr": "ro", "cost": 22.0, "density": 0.45, "hp": 0.65,
		"dmg": 0.60, "tangent": 0.80, "grav": 1.0, "fric": 0.30, "bounce": 0.05,
		"drag": 0.6, "motor": M_ROTOR, "round": false, "color": Color(0.55, 0.95, 0.85),
		"lmin": 36.0, "lmax": 110.0, "tmin": 4.0, "tmax": 10.0},
	GLIDER: {"name": "glider", "abbr": "gl", "cost": 3.0, "density": 0.30, "hp": 1.00,
		"dmg": 0.08, "tangent": 0.20, "grav": 1.0, "fric": 0.30, "bounce": 0.05,
		"drag": 5.0, "motor": M_NONE, "round": false, "color": Color(0.80, 0.92, 0.80),
		"lmin": 34.0, "lmax": 104.0, "tmin": 3.0, "tmax": 8.0},
	BLADDER: {"name": "bladder", "abbr": "bl", "cost": 22.0, "density": 0.12, "hp": 0.45,
		"buoyancy": 1.0,
		"dmg": 0.05, "tangent": 0.05, "grav": 1.0, "fric": 0.30, "bounce": 0.40,
		"drag": 0.9, "motor": M_NONE, "round": true, "color": Color(0.80, 0.50, 0.92),
		"lmin": 24.0, "lmax": 66.0, "tmin": 8.0, "tmax": 8.0},
	JET: {"name": "jet", "abbr": "jt", "cost": 9.0, "density": 1.00, "hp": 2.20,
		"dmg": 0.10, "tangent": 0.10, "grav": 1.0, "fric": 0.50, "bounce": 0.10,
		"drag": 0.0, "motor": M_JET, "round": false, "color": Color(0.38, 0.66, 0.97),
		"lmin": 16.0, "lmax": 38.0, "tmin": 10.0, "tmax": 22.0},

	# ---- combat ----------------------------------------------------------
	SPIKE: {"name": "spike", "abbr": "sp", "cost": 4.0, "density": 0.90, "hp": 1.60,
		"dmg": 4.20, "tangent": 0.35, "grav": 1.0, "fric": 0.40, "bounce": 0.10,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.97, 0.52, 0.20),
		"lmin": 16.0, "lmax": 36.0, "tmin": 5.0, "tmax": 12.0},
	BLADE: {"name": "blade", "abbr": "bd", "cost": 8.0, "density": 1.15, "hp": 1.30,
		"dmg": 3.20, "tangent": 1.60, "grav": 1.0, "fric": 0.35, "bounce": 0.10,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.88, 0.34, 0.40),
		"lmin": 22.0, "lmax": 58.0, "tmin": 5.0, "tmax": 12.0},
	SPEAR: {"name": "spear", "abbr": "sr", "cost": 11.0, "density": 0.55, "hp": 1.50,
		"dmg": 3.80, "tangent": 0.20, "grav": 1.0, "fric": 0.35, "bounce": 0.05,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.95, 0.75, 0.55),
		"lmin": 70.0, "lmax": 150.0, "tmin": 4.0, "tmax": 9.0},
	FLAIL: {"name": "flail", "abbr": "fl", "cost": 17.0, "density": 3.00, "hp": 1.60,
		"dmg": 3.00, "tangent": 0.90, "grav": 1.0, "fric": 0.50, "bounce": 0.25,
		"drag": 0.0, "motor": M_NONE, "round": true, "color": Color(0.66, 0.36, 0.30),
		"lmin": 20.0, "lmax": 46.0, "tmin": 8.0, "tmax": 8.0},
	HAMMER: {"name": "hammer", "abbr": "hm", "cost": 20.0, "density": 4.20, "hp": 2.20,
		"dmg": 2.60, "tangent": 0.15, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.55, 0.45, 0.42),
		"lmin": 18.0, "lmax": 40.0, "tmin": 14.0, "tmax": 32.0},
	SPINNER: {"name": "spinner", "abbr": "sn", "cost": 16.0, "density": 1.20, "hp": 0.90,
		"dmg": 3.00, "tangent": 1.70, "grav": 1.0, "fric": 0.35, "bounce": 0.15,
		"drag": 0.0, "motor": M_SPINNER, "round": false, "color": Color(1.00, 0.45, 0.25),
		"lmin": 26.0, "lmax": 92.0, "tmin": 5.0, "tmax": 14.0},
	RAM: {"name": "ram", "abbr": "rm", "cost": 17.0, "density": 2.20, "hp": 2.60,
		"dmg": 2.40, "tangent": 0.10, "grav": 1.0, "fric": 0.45, "bounce": 0.02,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.78, 0.52, 0.38),
		"lmin": 22.0, "lmax": 56.0, "tmin": 16.0, "tmax": 38.0},
	MORTAR: {"name": "mortar", "abbr": "mt", "cost": 24.0, "density": 1.40, "hp": 1.70,
		"dmg": 0.30, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_GUN, "round": false, "color": Color(0.70, 0.60, 0.95),
		"lmin": 22.0, "lmax": 48.0, "tmin": 14.0, "tmax": 30.0, "shot": SHOT_ARC},
	BOLTER: {"name": "bolter", "abbr": "bo", "cost": 18.0, "density": 1.30, "hp": 1.60,
		"dmg": 0.30, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_GUN, "round": false, "color": Color(0.55, 0.70, 0.95),
		"lmin": 20.0, "lmax": 44.0, "tmin": 10.0, "tmax": 22.0, "shot": SHOT_FLAT},
	HARPOON: {"name": "harpoon", "abbr": "hr", "cost": 15.0, "density": 1.30, "hp": 1.60,
		"dmg": 0.30, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_GUN, "round": false, "color": Color(0.90, 0.80, 0.45),
		"lmin": 20.0, "lmax": 44.0, "tmin": 10.0, "tmax": 22.0, "shot": SHOT_TETHER},
	CHARGE: {"name": "charge", "abbr": "ch", "cost": 8.0, "density": 0.90, "hp": 1.50,
		"dmg": 0.50, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.20,
		"drag": 0.0, "motor": M_NONE, "round": true, "color": Color(0.95, 0.85, 0.30),
		"lmin": 18.0, "lmax": 44.0, "tmin": 8.0, "tmax": 8.0},

	# ---- utility ---------------------------------------------------------
	PLATE: {"name": "plate", "abbr": "pl", "cost": 10.0, "density": 1.50, "hp": 3.20,
		"dmg": 0.22, "tangent": 0.10, "grav": 1.0, "fric": 0.50, "bounce": 0.02,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.44, 0.49, 0.58),
		"lmin": 18.0, "lmax": 54.0, "tmin": 14.0, "tmax": 34.0},
	BULWARK: {"name": "bulwark", "abbr": "bw", "cost": 14.0, "density": 1.20, "hp": 3.60,
		"dmg": 0.18, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.02,
		"drag": 0.4, "motor": M_NONE, "round": false, "color": Color(0.60, 0.80, 1.00),
		"lmin": 60.0, "lmax": 150.0, "tmin": 8.0, "tmax": 20.0},
	ANCHOR: {"name": "anchor", "abbr": "an", "cost": 9.0, "density": 4.50, "hp": 3.00,
		"dmg": 0.30, "tangent": 0.10, "grav": 1.0, "fric": 3.60, "bounce": 0.00,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.34, 0.36, 0.40),
		"lmin": 20.0, "lmax": 46.0, "tmin": 16.0, "tmax": 36.0},
	MAST: {"name": "mast", "abbr": "ms", "cost": 11.0, "density": 0.45, "hp": 1.70,
		"dmg": 0.10, "tangent": 0.10, "grav": 1.0, "fric": 0.50, "bounce": 0.02,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.80, 0.78, 0.66),
		"lmin": 60.0, "lmax": 170.0, "tmin": 6.0, "tmax": 14.0},
	GYRO: {"name": "gyro", "abbr": "gy", "cost": 10.0, "density": 1.60, "hp": 2.00,
		"dmg": 0.10, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_GYRO, "round": true, "color": Color(0.85, 0.90, 0.55),
		"lmin": 18.0, "lmax": 40.0, "tmin": 8.0, "tmax": 8.0},
	MENDER: {"name": "mender", "abbr": "md", "cost": 11.0, "density": 1.20, "hp": 2.90,
		"dmg": 0.10, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_MEND, "round": false, "color": Color(0.95, 0.30, 0.55),
		"lmin": 18.0, "lmax": 34.0, "tmin": 16.0, "tmax": 28.0},
	BRACE: {"name": "brace", "abbr": "br", "cost": 2.0, "density": 0.85, "hp": 1.40,
		"dmg": 0.10, "tangent": 0.10, "grav": 1.0, "fric": 0.60, "bounce": 0.05,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.55, 0.60, 0.72),
		"lmin": 14.0, "lmax": 70.0, "tmin": 8.0, "tmax": 30.0},
	HOOK: {"name": "hook", "abbr": "hk", "cost": 6.0, "density": 1.10, "hp": 1.80,
		"dmg": 0.55, "tangent": 0.40, "grav": 1.0, "fric": 2.60, "bounce": 0.00,
		"drag": 0.0, "motor": M_HOOK, "round": false, "color": Color(0.85, 0.62, 0.30),
		"lmin": 18.0, "lmax": 52.0, "tmin": 6.0, "tmax": 16.0},
	BALLAST: {"name": "ballast", "abbr": "bt", "cost": 3.0, "density": 3.60, "hp": 3.40,
		"dmg": 1.30, "tangent": 0.10, "grav": 1.0, "fric": 0.80, "bounce": 0.00,
		"drag": 0.0, "motor": M_NONE, "round": false, "color": Color(0.40, 0.42, 0.46),
		"lmin": 14.0, "lmax": 34.0, "tmin": 12.0, "tmax": 30.0},
}

const REF_AREA := 576.0            # 24x24 px, the price reference

# ------------------------------------------------------------------- damage
## Damage is momentum-based: impulse = reduced_mass * closing_speed.
const HP_PER_AREA := 0.50          # base hit points per px^2 of part area
const DAMAGE_K := 0.060             # impulse -> damage conversion
const IMPACT_THRESHOLD := 110.0     # impulse below this is a nudge, not a hit
const HIT_COOLDOWN := 0.12         # per attacker/defender pair, seconds
const WORLD_DMG := 0.30            # how much the terrain hurts on hard landings
const MAX_HIT_DAMAGE := 260.0      # sanity clamp against solver explosions

## Sustained-pressure ("grinding") damage. Momentum alone cannot model a siege:
## a creature parked against a tower with its motors driving has zero closing
## speed. The solver already knows how hard each contact is being pressed, so
## anything beyond a few times the part's own weight starts doing work.
const PRESSURE_FLOOR := 1.5        # x the part's own weight before it counts
const PRESSURE_MIN_N := 260.0      # ...but never less than this many newtons
const PRESSURE_K := 0.030          # excess newtons -> damage per second
const PRESSURE_CAP := 12000.0      # newtons, clamp against solver spikes

# -------------------------------------------------------------- locomotion
## Actuator strength scales with the mass of the *whole* creature, not the
## part: a motor has to move the machine it is bolted to. Without this a leg
## can never lift its own chassis and nothing ever learns to walk.
## Flight, hopping, spinning weapons and guns. Each of these is a different way
## to solve "get across the field and hurt something", which is the point: with
## only wheels and legs on offer the search has exactly one good answer and
## every lineage finds it.
const WHEEL_MAX_SPIN := 26.0
const WHEEL_TORQUE := 700.0
const WHEEL_KP := 3.0
const LEG_SWING := 1.15
const LEG_TORQUE := 7500.0
const LEG_KP := 7.0
const LEG_KD := 0.6
const JET_FORCE := 800.0
const REACTION := 0.35
const WING_FLAP_RATE := 2.2
const WING_SWING := 1.35
const WING_TORQUE := 8000.0
const DRAG_K := 0.00260
## Lift per 1000 px^2 of envelope. Buoyancy scales with the volume displaced,
## not with the mass of the balloon, so a big bladder can carry a real machine
## instead of merely holding itself up.
const BUOYANCY_K := 1500.0
const ROTOR_SPIN := 46.0
const ROTOR_TORQUE := 900.0
const ROTOR_LIFT := 300.0
const CRAWL_IMPULSE := 210.0
const HOP_IMPULSE := 340.0
const HOP_MIN_PERIOD := 0.45
const SPINNER_SPIN := 40.0
const SPINNER_TORQUE := 1400.0
const GYRO_KP := 9.0
const GYRO_KD := 2.2
const GYRO_TORQUE := 700.0
const MEND_RATE := 5.0             # hp/sec restored to the whole machine
const HOOK_BRAKE := 0.55           # fraction of an enemy's momentum killed
const CHARGE_RADIUS := 190.0
const CHARGE_DAMAGE := 340.0
const CHARGE_IMPULSE := 1400.0

## Shot flavours. This is where the wall/siege counter actually lives: a flat
## bolt is stopped by anything solid between you and the target, while a lobbed
## shell goes over it and lands behind. Neither is "stronger"; they simply
## occupy different space.
const SHOT_SPEED := {SHOT_FLAT: 1400.0, SHOT_ARC: 780.0, SHOT_TETHER: 1150.0}
const SHOT_GRAVITY := {SHOT_FLAT: 0.05, SHOT_ARC: 0.95, SHOT_TETHER: 0.20}
const SHOT_ELEVATION := {SHOT_FLAT: 0.0, SHOT_ARC: -0.62, SHOT_TETHER: -0.12}
const SHOT_PERIOD := {SHOT_FLAT: 0.75, SHOT_ARC: 1.6, SHOT_TETHER: 1.5}
const SHOT_DMG := {SHOT_FLAT: 3.2, SHOT_ARC: 4.2, SHOT_TETHER: 1.4}
const TETHER_PULL := 900.0         # impulse dragging a hit target back
const PROJECTILE_SIZE := 11.0
const PROJECTILE_DENSITY := 3.4
const CANNON_LIFETIME := 3.0

# ------------------------------------------------------------------ towers
const TOWER_HP := 2400.0
const TOWER_DMG := 0.90            # how much running into a tower hurts you
const TOWER_TOUGH := 1.0
const BEAM_RANGE := 320.0
const BEAM_COOLDOWN := 1.50
const BEAM_DAMAGE := 34.0
const BEAM_IMPULSE := 950.0        # the "heavy force" part of the beam
const BEAM_SPLASH := 70.0

# ------------------------------------------------------------------- economy
const MONEY_START := 220.0
const MONEY_RATE := 30.0
const MONEY_MAX := 620.0

# --------------------------------------------------------------- match flow
const MATCH_TIME := 100.0
const MAX_UNITS := 10
const CREATURE_MAX_AGE := 55.0
const STALL_TIMEOUT := 12.0        # no forward progress for this long...
const STALL_COMBAT_GRACE := 4.0    # ...and not fighting either -> it dies
const STALL_PROGRESS := 20.0       # px of advance that counts as progress
const DECISION_INTERVAL := 0.5
const SPAWN_LIFT := 60.0

# ------------------------------------------------------------------- arena
const GROUND_Y := 700.0
## Two tower-heights above the ground. Without a lid a bladder simply
## accelerates upward for ever and leaves the match, and the proving ground has
## to enforce the same limit or it would keep rewarding altitude the arena
## cannot use.
const CEILING_Y := 180.0
const FLIGHT_HEADROOM := GROUND_Y - CEILING_Y
const ARENA_LEFT := 0.0
const ARENA_RIGHT := 2400.0
const TOWER_LEFT_X := 300.0
const TOWER_RIGHT_X := 2100.0
const SPAWN_LEFT_X := 415.0
const SPAWN_RIGHT_X := 1985.0
const FIELD_WIDTH := 1570.0

# --------------------------------------------------------------- collision
const L_WORLD := 1
const L_UNIT_0 := 2
const L_UNIT_1 := 4
const L_TOWER_0 := 8
const L_TOWER_1 := 16
const L_LAB := 32                  # proving-ground floor
const L_LAB_UNIT := 64             # creatures under isolated test

# ---------------------------------------------------------- proving ground
## A quiet strip of ground far above the arena where a recipe can be measured
## on its own. Battle results are a terrible selection signal on their own: one
## evaluation costs up to 55s, and what a creature achieves depends mostly on
## which enemy it happened to meet. The lab gives a cheap, dense, low-variance
## answer to "can this thing actually move", which is the prerequisite for
## everything else and the gradient the search was missing.
## Far enough up that the whole rig clears the arena. Twelve lanes at LAB_SPACING
## apart span 5720 px, so at -3000 the lower lanes landed at y = +120..+2720 —
## straight through the battlefield, which is where the stray walls and the
## training creatures drifting across the arena were coming from.
const LAB_Y := -26000.0
const LAB_LANES := 12
## Lanes need real headroom. At 520 apart a balloon rose ~280 px and struck the
## underside of the lane above, so every flying design measured as a failure and
## the search could never see the difference between "cannot fly" and "flew into
## the ceiling". This is the reason nothing ever left the ground.
const LAB_SPACING := 1500.0
const LAB_TIME := 6.0              # seconds per evaluation
## Distance beyond this earns nothing. Crossing the whole arena field takes
## 1570 px, so 2400 px in six seconds is already comfortably faster than the
## game can use. Without a ceiling the search just optimises raw speed and
## breeds fragile rockets that fly off the map.
const LAB_CAP := 4000.0
const LAB_TRIALS := 1              # the lab is deterministic; one run is enough
const LAB_W := 1.0                 # weight of lab score in fitness
const BATTLE_W := 1.0              # weight of battle score in fitness

## Differentiation between lineages is NOT assigned. Every lineage is scored by
## the same quality function below; what pushes them apart is the novelty reward
## (distance from behaviours already in the shared archive) plus the picker's
## entropy penalty keeping all ten in circulation. Hand-written niche weights
## were tried and removed: they produced variety, but the variety was the
## author's, not the search's.
##
## Quality weights every measured capability equally, so no strategy is
## preferred a priori. Each term is normalised to roughly 0..1.
const LAB_TARGET_X := 1200.0
const LAB_TARGET_HP := 1200.0
const LAB_BEAM_SCALE := 3.0
const LAB_BEAM_PUSH := 1.0
const LAB_BEAM_RANGE := 150.0
## A second target that hovers out of reach. Anti-air is only a real strategy if
## it can be measured, and the only way to touch this one is to get height, grow
## reach, or shoot.
const LAB_AIR_X := 1800.0
const LAB_AIR_Y := -250.0

# ------------------------------------------------------------------ brains
const N_SLOTS := 10                # designs each tower keeps on the workbench
const N_ACTIONS := N_SLOTS + 1     # ... plus "hold and save"
const ACT_HOLD := N_SLOTS
const GLOBAL_OBS := 20
const SLOT_OBS := 12
const OBS_DIM := GLOBAL_OBS + N_SLOTS * SLOT_OBS

const TEAM_COLORS := [Color(0.35, 0.75, 1.00), Color(1.00, 0.55, 0.35)]

# --------------------------------------------------------------- utilities

const BASE_TICKS := 60

## Run the world faster WITHOUT changing the simulation.
##
## Engine.time_scale alone is a trap: Godot scales the physics *step size* by
## it, not the number of steps. At time_scale 8 the solver integrates in 133 ms
## chunks, which is a completely different and much worse simulation — bodies
## tunnel through terrain and legged locomotion stops working entirely (a
## reference walker measured 1800 px at 1x and 12 px at 8x). Anything learned
## from it is learned about a broken world.
##
## Raising physics_ticks_per_second in step keeps the integration step pinned at
## 1/60 s and buys the speed honestly, by doing proportionally more work.
static func set_speed(s: float) -> void:
	Engine.time_scale = s
	Engine.physics_ticks_per_second = int(round(BASE_TICKS * s))
	# Deliberately small and NOT scaled with speed. Letting this grow turns a
	# missed step budget into a spiral: the engine tries to catch up by running
	# dozens of physics steps inside one frame, which pushes the frame even
	# further behind. Measured at 4x speed it collapsed from 203 FPS to 6.
	# Capped low, an overloaded machine simply runs game time slower than asked
	# while staying smooth and responsive, which is a far better failure mode.
	Engine.max_physics_steps_per_frame = 2


## The integration step the physics solver is actually using, in seconds.
static func effective_step() -> float:
	return Engine.time_scale / float(maxi(Engine.physics_ticks_per_second, 1))
static var _mat_cache: Dictionary = {}

static func part_area(gene: Dictionary) -> float:
	var d: Dictionary = PART_DEFS[gene["type"]]
	if d["round"]:
		var r: float = gene["len"] * 0.5
		return PI * r * r
	return gene["len"] * gene["thick"]

static func part_cost(gene: Dictionary) -> float:
	var d: Dictionary = PART_DEFS[gene["type"]]
	return maxf(1.0, float(d["cost"]) * pow(part_area(gene) / REF_AREA, 0.7))

static func material_for(ptype: int) -> PhysicsMaterial:
	if _mat_cache.has(ptype):
		return _mat_cache[ptype]
	var d: Dictionary = PART_DEFS[ptype]
	var m := PhysicsMaterial.new()
	m.friction = d["fric"]
	m.bounce = d["bounce"]
	_mat_cache[ptype] = m
	return m

static func unit_layer(team: int) -> int:
	return L_UNIT_0 if team == 0 else L_UNIT_1

## Units collide with the world, with enemy units and with the *enemy* tower.
## Allies pass through each other so big pushes stay readable instead of
## turning into a knot of pin joints.
static func unit_mask(team: int) -> int:
	if team == 0:
		return L_WORLD | L_UNIT_1 | L_TOWER_1
	return L_WORLD | L_UNIT_0 | L_TOWER_0

static func team_dir(team: int) -> float:
	return 1.0 if team == 0 else -1.0

static func spawn_x(team: int) -> float:
	return SPAWN_LEFT_X if team == 0 else SPAWN_RIGHT_X

static func enemy_tower_x(team: int) -> float:
	return TOWER_RIGHT_X if team == 0 else TOWER_LEFT_X
