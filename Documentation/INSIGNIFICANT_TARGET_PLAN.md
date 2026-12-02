# Insignificant targets: no setup on a kill that ends first (design proposal, 2026-12-01)

Status: proposal, not implemented. Evidence grade: model (simulator) for the rule; recorded
kills at levels 4 to 19 for the band, projected from client data above that. Nothing here is
measured as a queue change in game.
Builds on the [graded kill-time estimate](KILL_TIME_ESTIMATE_PLAN.md), which it needs. That
estimate and the band are built display only (2026-12-01): `/jac why <spell>` shows the current
target's band, expected kill, time left and the odds that spell lands; nothing skips or gates yet.

## Problem

Against a mob far below the player ("farming"), a kill takes one or two presses. Every press
that pays off later is lost: a stacking debuff, a damage over time, a stance swap, a short
self-buff. The shipped lists still press them. In the simulator, at level 20 against a level 8
mob, Arms presses Bloodrage, Sunder Armor and Rend while white swings do the killing, and
Shadow cannot kill any faster than about 4.5 s at 20 to 38 levels below because its opening
presses take that long.

Today's fast-fight rules (`fastSoloFight`, the 35% dying-target floor, Sunder Armor stacking
only on elites and bosses, long cooldowns held for long fights) narrow this but never remove a
setup press outright.

## One concept at every level: "insignificant"

A fixed level gap cannot mean the same thing at every level:

- The client's expected creature health (ExpectedStat, build 1.60.1.70374) falls slowly at high
  levels: a mob 10 below has 33% of an even mob's health at level 20 but 67% at level 60.
- The game's grey line (`UnitQuestTrivialLevelRange`, a server value; not in the client files
  and not yet logged) marks "no experience", not "dies fast".
- Recorded solo kills (levels 9 to 18) fall far faster than the client health table: about 15%
  per level below (`exp(0.165 * gap)`), 4.3 s at 6 below against 17.4 s at even level. The
  simulator, which uses the client table, does not reproduce this.

So the band is defined by expected kill time, relative to an even kill:

**A target is insignificant when its expected kill time is at most a quarter of an even-level
kill of a regular enemy: `exp(k * gap) <= 1/4`** (gap = mob level minus player level), so the
line is `ln 4 / k` levels below. The estimate is `KillTime.Remaining()` from the kill-time plan;
this rule only reads its ratio, so it does not depend on the learned even-kill time.

**Refit (2026-12-01)** on the recorded solo kills of regular mobs with one enemy engaged:

| Kills used | k (one intercept per class and level band) | Spread (sigma) | Quarter line |
|---|---|---|---|
| 101 with the mob's own level (levels 4 to 19; mage, rogue, warrior, 11 unlabelled) | 0.173 | 0.46 | 8.0 below |
| 308, adding older kills at the middle of the mob's level range | 0.155 | 0.46 | 9.0 below |

By band, k runs 0.12 to 0.21 (line 6.6 to 11.7 below); by class, 0.13 (mage, warrior) to 0.23
(rogue). The deepest recorded gap is 8 below (2 kills), so the line itself is at the edge of the
data. 207 older kills lack the mob's own level, 134 are grouped and 36 are packs.

**Projection above level 19 (model, until kills there exist).** Recorded kills fell with the
gap at about the slope of the client's expected creature health (ExpectedStat, build
1.60.1.70374): the health slope over gaps 0 to 10 averages 0.143 at levels 9 to 19, the kill
slope 0.155 to 0.173, a factor of 1.08 to 1.21. Projected `k(L)` is that factor times the health
slope at level L:

| Level | 10 | 15 | 20 | 25 | 30 | 35 | 40 | 45 | 50 | 55 | 60 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Quarter line, levels below | 7 to 8 | 9 to 10 | 10 to 12 | 13 to 15 | 17 to 19 | 21 to 23 | 25 to 28 | 28 to 31 | 30 to 34 | 28 to 31 | 28 to 31 |

The runtime would carry this as one table generated from ExpectedStat and the fitted factor,
replaced level band by level band as recorded kills arrive.

A "minor" band (half an even kill) was benched too and gave mixed results (up to 45% slower for
some trees); it is not proposed.

By kind:

| Kind | In the band? |
|---|---|
| Normal, rare | Yes, by the line above |
| Trivial, minus | Yes, counted as normal (they have less health, so this errs safe) |
| Elite, rare elite | No. At the assumed 3x health (unmeasured) an elite needs `exp(k * gap) <= 1/12`; leave them out until elite kills are recorded |
| Boss, skull level | Never |
| Any target while grouped | No, until group kills are measured (your share of a group kill is smaller and unmeasured) |
| Unknown level, kind or group state | No: unknown stays outside the band |

Every input is plain in and out of combat (level, classification, group state). Health is not
used: maximum health reads secret even out of combat on Forever
([measured 2026-11-18](FOREVER_COMBAT_SIGNALS.md#6-target-profile-and-kill-time-probe-2026-11-18)).

## The rule

On an insignificant target:

1. a generated list entry marked `setup` is not offered, and
2. a paid ranged weapon shot is offered only if, at the pull, the target is very likely (3 in 4)
   to still be alive when it lands. Decided once per target and held until the target changes.

**Setup** is decided by the generator from client spell data, once, as a flag on the entry:

- An entry is setup when its press deals no damage of its own (buffs, debuffs, stance or form
  swaps, cooldowns), or only damage over time.
- Not setup, though it deals no damage itself:
  1. **A resource press**: it gains power on the press, over its aura, or on the hits a proc
     aura triggers (Bloodrage, Reckless Swings, Enrage, Cheap Shot's combo points).
  2. **A form or stance a kept attack needs**: an attack kept on this list can be cast only in
     that form (SpellShapeshift). Cat Form for the cat attacks, Berserker Stance for Whirlwind,
     Battle Stance for Overpower. The generator already requires this reason of every form entry
     (`form_swaps_need_reason`), so it is the same rule applied to the attacks that remain.
  3. **A press that enables a kept attack**: it raises block, dodge or parry chance (aura types
     47, 49, 51) and a kept attack needs the "defense" caster state those set
     (SpellAuraRestrictions `CasterAuraState` 1). Shield Block for Revenge. Protection paladin
     has no such attack, so its Holy Shield is setup (dropping it was 13 to 20% faster).
  4. **A buff on yourself that outlasts any fight** (two minutes or more, on you or your party
     including you: Battle Shout). It is upkeep, normally renewed between pulls.
- Damage the effect rows do not show counts as damage, read from client data (Spell.csv
  descriptions with the effect type, no hand list):
  - a dummy, script or summon effect whose description says the press deals damage ("causing",
    "deals", "inflicts" or "attacks" ... "damage"): Execute, Holy Shock, Fire Nova, Searing and
    Magma Totem (Strength of Earth Totem's text names no damage, so it is setup);
  - a script effect aimed at an enemy with no aura of its own: Judgement, which unleashes the
    seal;
  - a dummy buff on yourself whose description adds damage to your melee attacks: a seal. A buff
    that raises other spells' damage (Combustion, Eureka) is not one.
  - Damage over time only is checked first: Rip, Rupture and Bane of Agony describe "damage over"
    time and stay setup.

**A paid ranged weapon shot** costs mana and needs a bow, gun or crossbow equipped
(SpellEquippedItems: Aimed Shot, Arcane Shot, Multi-Shot, Sniper Shot; not Auto Shot, which is
free, nor a wand's Shoot, a different weapon). It delays the auto shot
([net damage](FOREVER_DPS_PRINCIPLES.md#net-damage-adding-to-or-displacing-the-auto-attack)),
and against an insignificant target the auto shot and the pet often kill before it lands: in the
simulator Aimed Shot and Arcane Shot landed on dead targets for 0 to 1 damage.

It is offered for a target only if, at the pull, the kill-time estimate gives at least 3 in 4
odds that the target is still alive when it lands (its cast time, at least 0, plus 0.5 s of
travel): `P(T > n) >= 3/4` for a lognormal kill time `T` around the learned typical kill (sigma
0.46, the recorded-kill spread). This is hard limit 3 under an estimate. The odds are higher than
even because the shot also costs mana: at even odds, two Marksmanship cases fired an Aimed Shot that
killed 0.6 s sooner but cost more drinking than it saved (below). 3 in 4 was picked after even odds
failed; it is a tuned threshold, not derived.

**Decided once per target, for a stable queue.** Rechecking the odds as the fight goes on (`P(T > t
+ n | T > t)` at elapsed time `t`) is a little faster on the bench, but it drops a shot from the
queue partway through a fight with no event behind it, only time passing: in the bench drafts,
Arcane Shot would show for the first 2 to 4.5 s of most deep-gap fights and then vanish. That is the
flip the [stable output](FOREVER_DPS_PRINCIPLES.md#stable-followable-output) principle rules out, so
the answer is read once when the target is engaged and held until the target changes. Shot cooldowns
(6 to 10 s) outlast these kills, so each shot fires at most once on a target either way.

Not proposed, because the bench found them worse:

- Instants first, or the cheapest press first: neutral or worse (up to 144% slower for Shadow).
- Spending no mana at all on an insignificant target: casters up to 600% slower, hunters up to
  38% slower including drinking.
- The landing check on every press: instant melee strikes are often the killing blow (rogues,
  Fury, Feral up to 850% slower on sub-second kills). On cast-time spells: Arcane, Frost,
  Balance and Elemental 5 to 38% slower, since a wand is a much weaker fallback than an auto
  shot and a pet.

Custom lists keep their order: the player owns them (hard limit 4). The flag lives only in the
generated data.

## Evidence (simulator, 2026-12-01)

`forever_sim_bench.py`, `--draft` with the rule applied to every generated list, all 28 trees,
levels 10 to 60 at the band's start and five levels deeper, normal mobs, `average` gear, 3
batches of 300. Mana users judged by kill plus drinking ("sustained"), others by kill time.
"Sure" means the 95% intervals do not overlap (5% for sustained, which has no interval).

The full rule (both parts), 11 cases per tree (7 for Assassination and Subtlety, 10 for bear
Feral):

| Result | Trees |
|---|---|
| Faster in every case | Beast Mastery and Marksmanship (up to 57% sustained), Destruction (15 to 59%), Discipline, Holy and Shadow priest (9 to 74% sustained) |
| Faster, no sure loss | Assassination, Combat (17 to 50%), Demonology (up to 31%), Arms (6 to 36% from level 30), Fury (one gain, 22%), Protection warrior (8 to 11% at level 60), bear Feral (one gain) |
| Faster, one or two small losses | Affliction (9 faster; one 17% loss at 40), Enhancement (8 faster; one 5% loss), Balance (5 faster; two losses within 7%), Survival (6 faster; one 33% loss on a 0.4 s kill), Subtlety (3 faster; one 33% loss on a 1.2 s kill) |
| Unchanged (nothing to drop) | Arcane, Fire, Frost, every paladin tree, Feral, Restoration druid, Elemental, Restoration shaman |

The simulator's kill lengths at a given gap are longer than recorded kills (see the problem
above), so these are results at a kill length, not at a gap.

How the losses of the first rounds were fixed, each on the bench:

- **Protection warrior** at 20 to 30 (16 to 36% slower): dropping Shield Block cut Revenge casts
  by a third. Rule 3 keeps it; no loss since.
- **Hunters** at the deepest gaps (up to 74% more time including drinking): shots landing on dead
  targets. The landing check on paid weapon shots; faster in all 22 cases since.
- **Fury** at 50 (12 and 67% slower): dropping Berserker Stance also removed Whirlwind. Rule 2
  keeps a form a kept attack needs; no loss since.

### Calibrated run (2026-12-01)

The runs above used the client health share for lower-level targets. Recorded kills fall with the
gap at 1.08 to 1.21 times the client health slope (see the band), and the simulator's even-level
kills already match recorded ones (about 13 s at level 10 and 18 s at 20 against 11 to 21 s
recorded at 4 to 19), so only the shape needed calibrating. `forever_sim_bench.py
--kill-projection 1.15` sets each lower-level target's health so the kill falls at the projected
slope. The gaps are the projected band start at each level and five levels deeper (8 and 9 below
at 10; 11 and 16 at 20; 18 and 23 at 30; 26 and 31 at 40; 32 and 37 at 50; 29 and 34 at 60).
Same rule, all 28 trees, exact landing check:

| Result | Trees |
|---|---|
| Faster in every case | Beast Mastery, Marksmanship (up to 57% sustained), Discipline, Holy and Shadow priest (up to 62%), Destruction (up to 51%) |
| Faster, no sure loss | Survival (10 of 12), Combat, Subtlety (up to 43%), Affliction (10 of 12), Demonology, Arms, Fury, Protection warrior, Protection paladin (up to 31%), both Feral trees, Enhancement |
| One sure loss | Balance (7 faster; 10% slower once at level 40), Assassination (5 faster; 8% slower once at 60) |
| Unchanged | every mage tree, Holy and Retribution paladin, Restoration druid, Elemental, Restoration shaman |

**The landing check read from an estimate** (hunters, 36 cases, kill plus drinking against the
shipped list). The estimate knows the typical kill at the level and gap and its spread, as
`KillTime.Remaining()` would; the typical kill is the rule's own (in game the estimate learns from
kills made under the rule; learning from the shipped list's longer kills overstates the time left
and shots start late).

| Landing check | Faster by over 5% | Slower by over 5% |
|---|---|---|
| Exact remaining time (the simulator's) | 34 | 0 |
| Estimate, shot allowed while the expected remaining time exceeds its landing | 28 | 3 (Beast Mastery at 20, 15%; Marksmanship at 30 and 40, 61% and 32%) |
| Estimate, even odds the target is alive when it lands | 29 | 2 (the same Marksmanship cases) |
| Estimate, 3 in 4 odds, rechecked as the fight goes on | 33 | 0 (the other 3 within 5%) |
| Estimate, 3 in 4 odds, decided once per target at the pull (proposed) | 30 | 0 |

Two fixes got there. Arcane Shot was outside the check (arcane school, so a physical-school test
missed it) and landed on dead targets; the ranged-weapon test from SpellEquippedItems covers it.
The last two losses were an Aimed Shot that killed 0.6 s sooner for 75 mana, more drinking than it
saved; the estimate cannot see damage already in flight, and the 3 in 4 odds keep that shot back.

Deciding once per target costs some of the gain where a shot approved at the pull later goes out on
a dying target (Beast Mastery at 40, 26 below: 25% faster rechecked, about even decided once;
Marksmanship at 30, 18 below: 44% against 8%) and never adds a loss. Chosen for stability.

To rerun: `python tools/report_forever_setup.py --draft-out <file>` lists what the rule marks on
every list (67 lists: 199 setup entries, 28 landing checks) and writes the bench draft, with the
landing check as the bench's draft-only gate `{t="bench_lands", n=<seconds>}`; then
`forever_sim_bench.py --justac-only --draft <file> --kill-projection 1.15` at the band's gaps
(an estimated landing check is the draft-only gate `{t="bench_before", n=<seconds>}`, the fight
time after which the estimate says the shot no longer lands). The tool reproduces the
final bench draft except Holy Shield (see rule 3). `tools/test_forever_setup.py` holds the
classifications.

## Parts

- Generator: one `setup` flag per entry, from the data rules above (`report_forever_setup.py`
  `classify` is the reference), and a `shot` flag on paid ranged weapon shots.
- Runtime: one check where entries are offered: flagged entry, insignificant target, skip; and
  the landing check for paid weapon shots, read from the kill-time estimate once when the target is
  engaged and held until it changes. Both read `KillTime` (kill-time plan), so they ship after that
  estimate. Neither changes the queue mid-fight: the band and the landing answer change only on a
  new target.
- Removes nothing yet. Once the band exists, `fastSoloFight`'s first-application floor overlaps
  it below the line; that overlap is for the kill-time plan's payback rule to settle.

## Before implementation

1. **Kill-time fit across levels:** refit at levels 4 to 19 done (above); levels 20 to 60 run on
   the projection until recorded kills exist there.
2. **Generator data rules:** done in the dry-run tool (scripted damage, damage summons, seals
   from client data); moving them into the generator is part of implementation.
3. **Calibrated bench:** done (above), against the projected kill slope; rerun against recorded
   kills as they arrive above level 19. The estimated landing check, decided once per target at
   3 in 4 odds, has no hunter loss.
4. **In game:** a capture showing the band in `/jac why` before it skips anything, and
   `UnitQuestTrivialLevelRange` logged for comparison with the grey line.

## Open questions

- The quarter line is a choice. A fixed press count (about two presses) would track the same
  idea more directly but needs the player's damage per press, which the kill-time estimate
  does not carry.
- Packs of insignificant mobs: area damage already leads when several are engaged; whether a
  pack should count as one longer fight is open.
- Walking between mobs is most of the time per kill when farming and is not modelled. Killing
  from range or on the move would matter more than anything in the list order.
