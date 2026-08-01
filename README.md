# Neural Creature Siege

A Battle-Cats-shaped tower war where **nobody is playing**. Two towers face each
other across a 2D physics arena. Each one runs a neural picker that decides what
to build, and a workshop of ten creature recipes that mutate over time. The
creatures themselves are ragdolls of pinned rigid bodies — no scripted attacks,
no attack stats. **All damage comes out of the physics**: momentum on impact and
contact force under sustained pressure. A spike hurts because it is light, hard,
and gets swung fast.

Godot **4.7**. No assets, no addons — open the folder and press F5.

---

## Running it

```
godot --path .                    # play/watch
godot --headless --path .         # train with no window, 8x speed, prints per-match stats
```

| key | |
|---|---|
| `space` | pause |
| `1` `2` `3` `4` `5` | speed ×1 ×2 ×4 ×8 ×16 |
| `R` | restart the current match |
| `S` / `L` | save / load brains + recipes (`user://neural_siege.save`) |
| `C` | recentre camera, `H` hide UI |
| wheel / middle-drag | zoom / pan |

Brains and recipes are saved automatically on any exit — closing the window or a
headless run hitting `--quit-after` — and loaded on start, so training
accumulates across sessions. Leave a headless trainer running, then open the
window later to watch what it came up with.

---

## The damage model

`scripts/creature_part.gd` is where the game actually lives. Every part runs its
own `_integrate_forces` and resolves each contact with two terms.

**Impact** — the closing speed at the contact point, including the rotational
component, so a spinning wheel grinds and a swinging blade slices:

```
impulse = reduced_mass * (normal_speed + tangent_factor * tangential_speed)
damage  = k * (impulse - threshold) * attacker.lethality / victim.toughness
```

**Pressure** — momentum alone cannot model a siege: a creature parked against a
tower with its motors driving has *zero* closing speed. The solver already knows
how hard each contact is being pressed, so anything beyond ~1.5× the part's own
weight does work:

```
force  = solver_contact_impulse / dt
damage = k2 * (force - floor) * attacker.lethality / victim.toughness   per second
```

Each body only ever damages *itself*, using the other body's lethality — so both
sides of a collision resolve independently with no cross-body write races, and
the numbers are automatically symmetric in the physical sense. Resting on the
ground stays under the floor and produces nothing, so nothing rots while
standing still. Hard landings hurt (the terrain has a lethality of its own), and
a creature that leans hard on the enemy tower grinds it down at roughly 100
damage/second while the tower's own hardness chews back through it.

Towers are static bodies, so they can't report contacts; parts that hit an enemy
tower damage it using their own lethality on the way past.

Each tower also has a **heavy-force beam**: on a cooldown it picks the nearest
enemy part in range and hits it with damage *plus* a ~950 N·s impulse, with
splash. Light creatures get thrown across the field.

---

## Start screen

`menu.tscn` is the entry point. Match length, income, units per side, novelty
reward, proving-ground lanes, starting speed, designs per tower, entropy
penalty, proving-ground weight, tower health, max parts per machine and unit
lifetime are all adjustable, plus **continue from saved training**, **reset
settings** and **wipe all learning** (two-step, since a save can be hours of
work). Escape from a match returns here.

Changing *designs per tower* reshapes the picker's observation vector and action
space, so a save made at a different count cannot be applied. Loading is
all-or-nothing: applying half of it once left the usage histogram sized for the
old configuration, which then reported a design-usage entropy higher than the
new slot count can mathematically produce.

## Balance

`godot --headless --path . res://test.tscn -- balance` bolts two of every part
onto a controlled chassis and measures what it adds. Movement parts are probed
on an inert core (they have to produce motion from nothing); everything else on
a working two-wheel chassis. Costs in the catalogue are derived from that table
rather than guessed.

Three measurement bugs had to be fixed before the numbers meant anything: the
lab target had only 350 HP so a bare chassis already destroyed it and every
weapon read negative; jets and wings were being probed pointing at the sky; and
the second copy of each forward weapon was mounted at `angle + 0.5`, which aims
it into the ground where it ploughs.

The pass then found the real problem: **a weapon was striking with its own mass
rather than the machine's**. A spike on a charging chassis hit with 0.18 kg, so
ramming with the bare hull out-damaged every weapon in the catalogue. Parts now
collide with `effective_mass()` — the whole machine when bolted to one.

```
chassis ram damage   419 -> 110      flail   321 -> 369
hopper advance        36 -> 238 px   harpoon 271 -> 204 + 177 ranged
dead parts        21/30 -> 2/25
```

Two limits remain, both properties of the probe rather than verdicts:

- **`charge` and `spike` still do not earn their cost.** Both reach the target
  and are focused down by the beam faster than they contribute.
- **Five parts cannot be scored at all** — `brace`, `ballast`, `bulwark`,
  `anchor`, `mast`. They exist to enable or to deny: a brace extends reach for
  something else, a bulwark blocks a lane, an anchor refuses to be pushed. None
  of that appears in a solo time trial against a fixed target; it needs an
  opponent contesting the same ground. The suite reports them rather than
  asserting on them, and says why.

## Genetic operators

Beyond mutation and (mu+lambda) truncation, three things do the heavy lifting:

**Crossover.** A quarter of offspring are made by grafting a whole subtree —
a drive train, a weapon mount — from one survivor onto another, then mutating
lightly. Mutation alone can only explore the neighbourhood of one design; this
lets a lineage inherit a working subsystem wholesale instead of rediscovering it.

**Neutral drift.** The single best is kept outright; the rest of the elite is
filled by tournament rather than strict rank. Pure truncation freezes on a
plateau — once every survivor is a near-copy of the champion, every parent is
the same genome and no offspring can be more than a small perturbation of it.

**Lineage culling.** A lineage that has gone `CULL_STAGNATION` cycles without a
new best *and* sits below half the best lineage's score is not a niche, it is a
wasted search slot. It gets reseeded from directions that already showed
promise: a recombination of the two strongest lineages, a bold mutant of the
strongest, and fresh blood so the pool does not merely converge on the leader.

Culling has a consequence on the other side of the system. The picker has spent
matches learning an opinion about that slot, and that opinion now refers to a
machine which no longer exists — it is confidently wrong. `MLP.reset_output()`
wipes just that action's output weights and Adam moments, leaving the shared
hidden layer, the critic and every other action untouched, and the slot's usage
history is cleared with it.

### Two ranking bugs this exposed

**The tower was fielding the wrong machine.** `pop[0]` was ranked by composite
score (capability + novelty), and that same slot is what the tower builds. A
lineage that found a better machine would keep building a worse-but-more-novel
one, improving invisibly while the arena saw a useless design. Novelty now
decides who *breeds*; capability alone decides who is *fielded*.

**Step size read the wrong signal.** It counted "did any offspring survive
truncation", but with mu=6 and lambda=6 an offspring displaces the weakest
incumbent nearly every cycle. That read as constant success, so sigma ratcheted
to its ceiling and stayed there: every child became a near-random genome and the
champion was never refined. It now keys off beating the lineage's *best*.

`-- stagnation` traces every lineage's best score over 80 generations and fails
if any flatlines, which is what caught both.

## Testing the algorithm

```
godot --headless --path . res://test.tscn -- all        # physics | selection | evolve | all
godot --headless --path . -- benchmark                  # fixed-opponent win rate
```

These exist because "it looks like it's learning" is not evidence, and twice it
was wrong. Each stage isolates one link in the chain:

| stage | question |
|---|---|
| `physics` | do reference designs behave as believed, and does the measurement discriminate at all? |
| `physics 1b` | how repeatable is one evaluation? (answer: sd = 2 px, cv 0.001) |
| `selection` | does the rule keep the better of two *known* genomes? |
| `evolve` | does the search beat random sampling on an **equal evaluation budget**? |
| `benchmark` | can the whole stack learn to beat a fixed, known-strong opponent? |

`evolve` is the one that matters. A search that cannot beat best-of-N random on
the same budget is not a search, and the first two versions of this code could
not. `benchmark` is the only non-circular measure of the whole stack: in
self-play both sides move, so a flat win rate tells you nothing.

A benchmark run against the fixed rusher, rolling 10-match window:

```
match       1     2     3     4     5     6     8    10    12    14
win rate   0%    0%    0%    0%   20%   17%   12%   20%   40%   60%
mean best 1180  1644  1639  1853  1756  2135  2444  2490  2490  2490   px
```

Note that `mean best` plateaus at 2490 px from match 9 while the win rate keeps
climbing 22% -> 60%. That is the design working as intended: once the lab
objective saturates, further gains have to come from the battle term and the
picker. From match 11 on, BLUE finishes at full health while ORANGE bleeds, so
it is winning by reaching the enemy tower rather than by outlasting it.

### What the tests caught

**`Engine.time_scale` was corrupting the physics.** Godot scales the physics
*step size* by `time_scale`, not the number of steps. All headless training ran
at 8x, i.e. **133 ms integration steps** — a completely different and far worse
simulation. Bodies tunnelled through terrain and legged locomotion stopped
working outright:

```
time_scale   integration step   reference car
    1            16.7 ms            1800 px
    8           133   ms            1097 px
   60          1000   ms              17 px   (falls through the floor)
```

Every fitness number the evolution had ever seen was measured in a broken world.
`GameConst.set_speed()` now raises `physics_ticks_per_second` in step with
`time_scale`, pinning the integration step at 1/60 s and buying speed honestly
by doing proportionally more work. Results are now identical at 1x, 8x and 30x.

**The (1+1) hill-climber lost to random search.** Measured, on equal budget:

```
                            best distance / 6 s     vs equal-budget random
(1+1) hill-climber                6948 px           loses  (8549 px)
(mu + lambda) population         19770 px           wins   (7800 px)
```

**Rechenberg's 1/5 rule was inverted** — shrinking the mutation step on success
and growing it on failure, so a stuck lineage took ever wilder shots instead of
settling down.

**Seeding a lineage from one genome** handed best-of-N random an unfair head
start; initial populations are now independent draws.

---

## The two-part AI

The user-facing question — "how does a tower connect what it built to how well
it did?" — is answered by making the workshop's output a **fixed-width tensor**
that the picker sees every time it thinks.

### 1. The picker (PPO, `scripts/ppo.gd` + `scripts/picker_agent.gd`)

Every 0.5 s each tower observes a **140-number** vector:

* **20 globals** — own/enemy money, tower HP, unit counts, mean and leading
  frontline position for both sides, live mass on the field, match clock, how
  close the enemy is to our door, our own reward EMA, how many recipes we can
  currently afford, the cheapest one as a fraction of our bank, and the current
  usage entropy.
* **10 × 12 recipe descriptors** — for each slot: part count, cost, mass, span,
  and counts of wheels / legs / edges / armour / lift, plus its running fitness,
  its recent usage share, and an affordability flag.

Output is 11 logits: build slot 0–9, or **hold and bank money**. Actions are
masked only when the field is full — *not* on affordability. Picking a recipe
you cannot yet pay for means banking towards it. That distinction turned out to
matter enormously; see "Keeping all ten designs alive" below.

Trained with clipped-surrogate PPO — hand-rolled MLPs (`scripts/mlp.gd`) with
Adam, GAE(λ=0.95), γ=0.995, 3 epochs of minibatches. The update is **sliced
across frames** (one minibatch per frame, alternating between the two agents) so
training never stalls the simulation.

Reward: +0.02 per point of damage put on the enemy tower, −0.02 per point taken,
+0.6 per kill, −0.15 per unit lost, +1.5 per fraction of field newly taken, and a
terminal ±12 for the win (bonus for winning fast). Draws are scored on tower HP
*and* territory, so even the very first stalemate-heavy matches carry signal.

### Keeping all ten designs alive

Three mechanisms, in descending order of how much they actually matter:

**1. No affordability masking.** Masking unaffordable recipes is the obvious
implementation and it is a trap. Cheap recipes get built the instant money
appears, which pins the bank below the price of expensive ones *permanently*.
Measured on the masked build: expensive slots were legal **3 times out of 200
decisions**. They were not being ignored by the policy — they were unreachable,
and being unreachable they never got evaluated, so they never improved either.
No entropy bonus can escape that, because exploration mass is only ever spread
over legal actions. Letting the tower save up instead fixed coverage outright.

**2. A uniform floor inside the policy.** The distribution actually sampled is

    pi(a) = (1 - eps) * softmax(a) + eps / n_legal

so every legal recipe keeps at least `eps / n_legal` of the mass no matter what
the network wants. It is part of the policy, not a sampling-time hack: the
stored log-prob and the gradient both go through the mixture, so the importance
ratios stay exact. `eps` is driven by a closed loop on measured usage entropy.

**3. The entropy bonus**, which only nudges. Once advantages are normalised it
is orders of magnitude weaker than the policy gradient — enough to slow a
collapse, nowhere near enough to prevent one.

### 2. The workshop (`scripts/evolver.gd` + `scripts/proving_ground.gd`)

Ten independent lineages, each running a **(mu + lambda) evolutionary algorithm**
with truncation selection and elitism (mu = 6 survivors, lambda = 4 offspring).

Selection runs on the **proving ground**: a strip of ground far above the arena,
on its own collision layer, where a recipe gets six seconds alone to show
whether it can move. This exists because battle results are a terrible signal to
run a search on — one evaluation costs up to 55 s and what a creature achieves
depends mostly on which enemy it happened to meet, so variance swamps the
difference between designs. The lab is cheap, dense and *deterministic*
(measured sd = 2 px over six repeats), which is what lets a population retain
scores across generations honestly. In a typical match the lab supplies ~200
measurements against the arena's ~10.

Battle results still count — they are blended into each member's score — but
they refine a ranking the lab has already established rather than driving it.

Three rules keep the bookkeeping honest, because creatures live up to 55 s and
several builds of the same lineage are in the air at once:

1. **Scores are filed by genome identity.** A creature credits the exact recipe
   object that produced it, however long ago that was. A result for a recipe
   that has since been retired is *dropped*, not mis-filed.
2. **Champion and challenger are measured in the same era.** Builds alternate
   between the two, so both face the same enemies, economy and opposing designs.
   Comparing a fresh mutant against a stale number from twenty generations ago
   is meaningless in a co-evolving game.
3. **Nobody is judged on partial data.** A comparison only runs once *both*
   sides have a full sample, and promotion needs a margin scaled to the noise
   actually observed (`max(1.0, 0.5 * pooled_SE)`), so a lucky run cannot
   unseat a working design.

```
measure every unscored member in the lab
rank the whole population together (lab + battle + novelty + distinctness)
keep the best mu, breed lambda more by binary tournament
Rechenberg 1/5: offspring succeeding -> bolder steps; failing -> refine
```

What the tower builds when it picks a slot is always that lineage's current
best, so the descriptor the picker network reads is exactly the machine it gets.

Mutation operators on the recipe tree: graft a new part, amputate a leaf, retool
a part into a different type in place, re-plumb an attachment, and Gaussian
jitter on every continuous gene — all scaled by that slot's sigma.

**Anti-convergence.** Fitness is
`task + 0.8 × novelty + 0.8 × distinctness`. Both terms are deliberately small:
a full-length field crossing is worth ~31 fitness, so diversity can never
contribute more than about 4 % of that. They exist to stop the ten slots
collapsing onto one shape, and must never be large enough to pay for a real
loss of function — a structural bonus big enough to outweigh "it stopped
moving" will happily preserve a mutation that jams a wheel.

* **novelty** — mean distance to the 8 nearest neighbours in a shared archive of
  400 *behaviour* vectors (advance, damage dealt, tower damage, lifetime, mean
  height, mass). Rewards doing something that hasn't been seen.
* **distinctness** — distance from this slot's descriptor to the *nearest other
  slot's champion*. Directly penalises ten slots collapsing onto one design.

Task fitness rewards exactly the goals you'd want: forward progress, damage to
units, damage to the enemy tower (heaviest), kills, survival time, minus cost.

---

## Parts — thirty, in three groups

The design rule throughout: a part differs from its neighbours by what it does
in **space** — how far it reaches, how high it gets, how hard it is to push,
what it blocks — not by carrying a bigger number or a different damage label.
There is no power, no heat, no ammunition and no resource bookkeeping. Damage
has no types; everything hurts through the same momentum and contact-force
rules, so a heavier, faster or better-aimed hit is simply a better hit.

**Movement (10)** — `wheel` fast on flat, `tread` slow with enormous grip,
`leg` walks, `hopper` leaps, `crawler` low and stable, `wing` flaps, `rotor`
hovers, `glider` passive lift, `bladder` buoyancy, `jet` raw thrust.

**Combat (11)** — `spike` cheap piercer, `blade` slices on tangential motion,
`spear` very long reach, `flail` heavy head on a long arm, `hammer` dense and
blunt, `spinner` motorised blade, `ram` armoured nose, `mortar` lobs, `bolter`
fires flat, `harpoon` drags what it hits, `charge` detonates when destroyed.

**Utility (9)** — `plate` armour, `bulwark` wide blocker, `anchor` enormous
mass, `mast` raises other parts high, `gyro` keeps upright, `mender` repairs,
`brace` cheap structure, `hook` grips and kills momentum, `ballast` dense low
weight.

## Counters are geometric, not statistical

Adding parts alone does not create strategy — that was tried and it did not
work. Counters have to come from the physics:

- an **anchored bulwark** stops a ground rush, but cannot chase anything
- a **flyer** goes straight over the bulwark, but is helpless against reach
- a **mast-and-spear** rig gets height, but is slow and top-heavy
- a **mortar** lobs over the bulwark; a **bolter**'s flat shot is blocked by it
- a **harpoon** drags a flyer out of the sky, and does almost nothing to ground

None of those is "stronger". They occupy different space. The lab measures
distance, height, ground-target damage, *air*-target damage (a second target
hovers out of reach of anything on wheels), ranged damage, integrity and cost,
and each of the eight strategies — `rush · flyer · brute · wall · siege ·
swarm · lancer · skirm` — weights them differently.

Mutation is **niche-aware**: with thirty types on the shelf a blind graft finds
any particular one about one time in thirty, so a lineage needing a rotor can
search a very long time without ever holding one. Half of all grafts are drawn
from that strategy's shortlist. This biases *where* the search looks, never
which results are kept — a bad rotor is still discarded.

Forty generations from random seeds:

```
slot niche   adv  high   dmg  rngd  cost  recipe
  0  rush   1784     0   350     0    76  co+wh+sp          minimal spike car
  4  siege  1760     0   350   350    78  co+bo+wh          bolter platform, target maxed at range
  5  swarm  1156     0   164     0    45  co+cr+wh          cheapest thing that works
  9  flyer  1125   110   150     0   204  co+jt+td+2sn+ms+ch+gy
distinct recipes 10/10, pairwise feature distance 0.36..1.44
```

## Files

```
project.godot            Godot 4.7 project
main.tscn                the whole scene: arena, both towers, camera, HUD
scripts/
  game_const.gd          part catalogue + every tuning constant
  genome.gd              creature recipe: tree, cost, mutation, descriptors
  creature.gd            genome -> rigid bodies + joints, motor servos, stats
  creature_part.gd       one body; the momentum damage model
  tower.gd               HP, money, kinetic beam, drawing
  mlp.gd                 flat 2-layer network + Adam
  ppo.gd                 masked-categorical PPO, sliced update
  picker_agent.gd        observation encoding, reward shaping, adaptive entropy
  evolver.gd             10-slot (1+1) ES, novelty archive, distinctness
  game_manager.gd        match loop, spawning, input, save/load
  hud.gd                 telemetry panels
```

Everything worth tuning is a `const` in `scripts/game_const.gd` — arena
geometry, part stats, damage constants, actuator strength, economy, match
length, and the network/observation sizes.

---

## What to expect when you run it

Generation zero is mostly dead sculpture. Random recipes get a light
*manufacturing prior* (wheels and legs tend to be bolted on facing down, blades
and thrusters facing forward) purely so the search starts on a slope instead of a
flat wall — mutation is free to rotate anything anywhere afterwards.

Creatures that neither advance nor fight for 12 s are recalled ("stalled"),
which keeps the field clear and makes the search cycle fast. Because the two
towers co-evolve, the natural equilibrium is a scrum at midfield —
breakthroughs come from a slot finding something the other side's current
designs can't stop.

A representative headless run (`godot --headless --path .`), per tower:

```
match              1      2      3      4      6      8     11     14
mean champ rating  +7.4   +7.3  +11.5  +10.0  +13.4  +12.3  +14.4  +14.6
builds of the least-used design    0      1      1      1      4      6      8      9
designs unused this match          3      0      0      0      0      0      0      0
usage entropy (max 2.30)         2.16   2.14   2.05   2.00   2.01   2.06   2.03   2.04
exploration floor                0.21   0.19   0.17   0.16   0.13   0.10   0.08   0.08
mutants kept / rejected          1/2    1/7   3/12   5/18   8/27   9/39  10/58  12/69
```

Champion quality roughly doubles, every design gets built every match, and the
acceptance rate settles near 15% — a hill-climber whose comparison is broken
sits near 50%, because it is just flipping coins. The exploration floor lowering
itself from 0.21 to 0.08 is the coverage controller reporting that it is no
longer needed.

Watch the entropy coefficient: it climbs from 0.020 as the picker starts
favouring a few slots, and settles back once usage spreads out again — that is
the controller doing its job, and it is the reason no slot is ever abandoned.

The HUD shows, per tower: money and HP, the PPO's update count / entropy
coefficient / measured entropy / KL / value loss, the workshop's generation and
promotion count, and a live row per slot with the picker's current probability
bar, usage share, whether that slot is showing its champion or a challenger, the
cost, part count, sigma, fitness, and the recipe itself.
# claude-code-godot-battle-cats-2
