# Hunter, Mage and Warlock - WoW Forever guide references

researched 2026-10-07

Scope: WoW Forever (camelot) beta, level cap 30. Every guide found is a
**level 30 beta** guide; no source has a tested level 60 rotation yet (several
show a "Level 60" tab that is a placeholder or a projected talent tree only).
All rotation lists below are paraphrased summaries, not guide text.

Site key used in the tables:
- IV = icy-veins.com/wow-forever (WebFetch 403; read via built-in browser)
- MOB = mobalytics.gg/wow-forever (WebFetch 403; read via built-in browser)
- TBC = wowtbc.gg/warcraftforever (WebFetch OK; short priority lists only)
- MGG = method.gg/wow-forever (WebFetch OK; leveling guides per class)
- WT = warcrafttavern.com/forever (WebFetch OK; class overview pages)
- WGG = wow.gg/guides/*-forever-overview (WebFetch OK; dated 2026-09-19, uses
  some talent names that differ from the current beta - see Gaps)

Cross-class facts that matter for a suggestion engine:
- Pets (hunter and warlock) now scale with the player's stats (IV, MOB, WT).
- DoTs can crit (warlock; also Ignite/Frostfire DoT for mage) (IV, MOB).
- Haste does not speed up warlock DoTs or drains, only casts (IV warlock overview).
- Blizzard blue post 2026-09-23: Auto Shot and wands are meant to have a 0.5 s
  cast before each shot; a bug made it shorter, fix promised for a following
  beta build (us.forums.blizzard.com/en/wow/t/2359185).
- "Legacy" account perk (Talented rank 5) can grant up to 5 extra talent points
  at 30; every guide gives a separate recommendation for those points.

**Fire: Scorch left to the player (JustAC, 2026-11-23).** The Fire list stacked Fire
Vulnerability with Scorch once Improved Scorch was taken. Simulated at level 30 (pull model,
wand rule), leaving it out was 8 to 15% faster on ordinary targets with Improved Scorch 3/3 and
equal on elites, and 35 to 40% faster at 1/3 or 2/3, where a stack lands one cast in three. No
change at 20 and 25. Combustion no longer waits for five stacks.

**Fire: Fireball fills, not Frostfire Bolt (JustAC, 2026-11-24).** The guides name Frostfire
Bolt the filler from 40, but the client data gives it about half Fireball's damage: at 50, 182 at
81% of spell power against 374 at 100%, a 3 second cast against 3.5 (its tooltip reads the same
value). No Fire talent closes the gap; only Frost talents (Frigid Power, Piercing Ice, Ice
Barrier) add to it alone. Simulated at 40 to 60 (`average` gear, 3 batches of 300), Fireball
filling was never slower and 1 to 18% faster, solo and grouped, most on elites and bosses.
Frostfire Bolt against a fire-resistant enemy is left to the player. Not checked in game.

**Left to the player (JustAC, 2026-11-22).** The automatic lists offer only what they name
(tools/test_closed_lists.py). Damaging abilities no list names, and why:
- Hunter: Explosive Trap (placed at your feet, so where the fight happens is yours); Black Arrow
  (50, beyond the guides' levels; revisit when one covers it). Pet abilities are the pet's.
- Mage: Felfire (60, no guide or sim names it).
- Warlock: Soul Fire (48, guides use it only as Decimation's execute, which no list models yet).

---

## Hunter - Beast Mastery

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/beast-mastery-hunter-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Single target: Hunter's Mark before combat, pet attacks first, maintain Serpent Sting, Summon Hawk on cooldown keeping two hawks, Aimed Shot on cooldown, Arcane Shot when two hawks will stay up 6+ seconds, Immolation Trap in melee range.
- 2-7 targets: Multi-Shot and Explosive Trap on cooldown, hawks, Arcane Shot as above, Volley. 8+: Explosive Trap, Volley, Multi-Shot while moving.
- Leveling (Icy Veins beast mastery leveling guide, updated 2026-11-16, read 2026-11-24 in a browser): Hunter's Mark before combat, pet attacks first, Serpent Sting, Summon Hawk on cooldown (two hawks), Aimed Shot on cooldown, Auto Shot; Arcane Shot only when mana is capped; Bestial Wrath and Rapid Fire saved for elites.
- JustAC (2026-11-24): no change. Simulated at 10 to 50 with a cat: Arcane Shot held to 80% mana up to 13% slower (elites at 20 and 30); Summon Hawk before Serpent Sting within 2%.
- JustAC (2026-11-26): Bestial Wrath joins the list after the Serpent Sting and Auto Shot opener. It is held for worthwhile fights like every long cooldown (an elite, a boss, a pack, a target three or more levels above); its buff is on the pet, so the hold now covers pet buffs too. Simulated at 40 and 60, average and behind gear: no change on ordinary targets, 5 to 8% faster on solo elites, 2 to 11% on dungeon elites and bosses. Not checked in game.
- Solo levelling (Gladius Gaming on Mobalytics, https://mobalytics.gg/wow-forever/classes/forever-solo-hunter-gladius-gaming, dated 2026-12-17, read 2026-12-22 in a browser; its author says anything past 30 comes from before launch): Hunter's Mark and pet first, Aimed Shot on cooldown or Multi-Shot on more than one target, a new hawk only as one is about to expire (two up), Scorpid Sting on hard hitters or Serpent Sting for damage, Bestial Wrath on cooldown.
- JustAC (2026-12-22, simulated): Multi-Shot now goes ahead of Aimed Shot in the Beast Mastery and Marksmanship cleave and aoe lists (they share a 6 s cooldown, so the entry listed second is not reached while standing still). Not checked in game. Average gear, 20 s pull, levels 20/30/40/60. Beast Mastery: two targets +23/+23/+17/+7%, three +40/+42/+36/+20%. Marksmanship: two +27/+25/+8/-1%, three +46/+45/+13/+5%. Worst cases, two targets for 12 s at 60: -1 to -5%. Damage is summed over the targets.
- JustAC (2026-12-22, simulated, no change): recasting a hawk only as one expires, with Arcane Shot between, is 0.8 to 2.4% faster than a hawk on every cooldown (solo elites at 40, 50 and 60). Too little for the hawk tracking it needs. Arcane Shot alone instead of hawks: 2.5% slower to 5% faster; the simulated hawk is fitted at level 30, so this does not judge hawks at 60.
- JustAC (2026-12-27, simulated with average gear): in a short group fight Arcane Shot takes the shared cooldown from Summon Hawk, whose damage is spread over 18 seconds: 38 to 49% more damage in 4 seconds, 19 to 23% in 9, at 40 and 60 (rerun 2026-12-28 on the corrected simulator). Alone, on elites and bosses and in longer fights the hawk keeps its place. Marksmanship and Survival are unchanged. Open: Survival's Hunter's Mark in short group fights needs a test that starts at range.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/beast-mastery-hunter-ranged-dps-pve-guide | spec guide (leveling + rotation) | updated 2026-10-05, level 30 | OK (browser) |
| IV | https://www.icy-veins.com/wow-forever/hunter-class-overview | class changes overview | added 2026-09-12 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/beast-mastery-hunter-guide | spec guide | 2026-10-01, level 30 (60 tab = placeholder) | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/hunter-leveling-guide | leveling guide (BM) | 2026-10-01, 1-30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/guides/hunter-class-overview | class changes overview | 2026-09-18 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/beast-mastery-hunter/ | priority list | "Level 30 (Beta)" | OK |
| MGG | https://www.method.gg/wow-forever/wow-forever-hunter-leveling-guide-and-talents | leveling guide | 2026-10-04 | OK |
| WT | https://www.warcrafttavern.com/forever/guides/hunter/ | class overview | level 20/30 beta | OK |
| WGG | https://wow.gg/guides/hunter-beast-mastery-forever-overview | spec overview | 2026-09-19 | OK |

**Rotation (single target)**

IV (leveling/solo framing, level 30):
1. Hunter's Mark on the target before the pull.
2. Send pet in first (abilities on autocast); let it build threat.
3. Serpent Sting once the pet has hit the target.
4. Summon Hawk on cooldown, aiming to keep 2 hawks out.
5. Aimed Shot on cooldown.
6. Auto Shot continuously.
7. Disengage if you pull threat off the pet.
8. Arcane Shot only when mana is capped AND both hawks will still be up for more than ~6 s.
9. Keep Auto Shotting to the kill; Mend Pet as needed.

TBC (short priority, raid-flavoured):
1. Aspect of the Hawk up. 2. Trueshot Aura. 3. Hunter's Mark kept up.
4. Rapid Fire + Bestial Wrath + on-use trinkets together. 5. Intimidation.
6. Serpent Sting kept up. 7. Summon Hawk if fewer than 2 active.
8. Aimed Shot. 9. Auto Shot.

MOB: Hunter's Mark, pet in, then Summon Hawk immediately and again 6 s later so
2 are up; Auto Shot then Serpent Sting / Aimed Shot / Multi-Shot between shots.
Intimidation (level 30) early in the fight for pet threat. Arcane Shot only in
the window where both hawks are up and the first has not expired.

MOB leveling guide disagrees on order: it says the second hawk is only worth
casting if the target will live a while, and that the Arcane Shot/hawk shared
cooldown is why Arcane Shot is mostly dropped.

WGG: hawks on durable targets, Arcane Shot instead on low-health targets
(burst finish); Bestial Wrath when the pet can attack for the full buff.

Disagreements: TBC has Bestial Wrath/Trueshot Aura which a level 30 BM cannot
have (BW needs 31 points); its list is a projection. IV and MOB agree on the
"2 hawks, Arcane Shot only in spare windows" rule.

**AoE**: IV/MOB/MGG: Multi-Shot replaces Aimed Shot (they share a cooldown -
see Forever changes). Explosive Trap and Frost Trap in combat (MOB group
section). Bear pet Swipe for pet AoE threat (IV).

**Opener**: Hunter's Mark pre-pull -> pet attack -> wait for pet threat -> Serpent Sting / Summon Hawk (IV, MOB).

**Upkeep**
- Aspect of the Hawk in combat (Deadly Aspects talent procs a 30% haste buff
  for 12 s off Hawk - IV); Aspect of the Cheetah out of combat/travel (no
  mounts before 40); never fight in Cheetah.
- Hunter's Mark on main target; Serpent Sting on targets that live.
- Pet: tame at 10. Happiness and loyalty still exist - feed the pet (IV, MOB).
  Pets are Ferocity/Cunning/Tenacity, no type damage modifier, each family has
  a unique ability; abilities still learned by taming (IV). Suggested pets:
  Bear (Swipe cleave, 5 s cd) (IV); Boar (Charge, easy diet) then Tallstrider
  (Dust Cloud armor pen) (MOB). Mend Pet / Revive Pet (Improved Revive Pet
  talent for in-combat revive).
- Trueshot Aura only if specced (MM tree).

**Defensives**: Feign Death (threat reset; pet still gets attacked) - MGG lists
it at level 30. Disengage (threat drop). Concussive Shot / Wing Clip to kite;
Freezing Trap on one of two attackers; Frost Trap slow. Intimidation (pet stun,
level 30 talent). Health potions/bandages. Aspect of the Monkey dodge doubled (noted
2026-10-07, source not recorded).

**Forever-specific changes**
- **Summon Hawk** (BM talent, level 25 per IV and MGG): summons a hawk for
  18 s, max 2 at once, **shares its cooldown with Arcane Shot** (MOB: 6 s cd).
  Unleashed Fury / Ferocity also buff hawks.
- **Abilities no longer clip Auto Shot**; you still must stand still to shoot
  (IV overview). Intended 0.5 s pre-shot cast (blue post, see top).
- **Aimed Shot is baseline** (learned level 20 per MGG/IV) and **shares its
  cooldown with Multi-Shot** (IV overview; WGG gives 6 s shared cd).
- Traps usable in combat (30 s cooldown; Frost and Fire traps separate).
- Aspect of the Beast now grants melee attack power.
- Official (Blizzard deep dive 2026-09-30; dev notes 2026-10-01): Arcane Shot does not
  share Aimed Shot's cooldown; Disengage threat drop doubled; Scorpid Sting reduces hit;
  every pet learns Bite or Claw; Aggressive pet mode restored (Oct 1). BM: Summon Hawk is
  the 16-pt talent (instant damage, then the hawk attacks for 18 s); Intimidation gives the
  pet 100% crit.
- New/changed BM talents: Deadly Aspects (Hawk-aspect haste proc), Focused Fire
  (+dmg while pet is out), Pathfinding, Improved Revive Pet, Bestial Swiftness.
- Trainer milestones (MOB): 10 Tame Beast, 18 Multi-Shot, 26 Rapid Fire.

**Gaps**: no tested level 60 BM rotation; no dead-zone handling detail beyond
"Raptor Strike / Mongoose Bite if they reach you"; Bestial Wrath timing only
from TBC projection; Summon Hawk exact cooldown only from MOB/WGG (IV does not
state it).

---

## Hunter - Marksmanship

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/marksmanship-hunter-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Single target: Hunter's Mark, Sniper Shot, Aimed Shot, Serpent Sting, Arcane Shot (each on cooldown), Immolation Trap in melee range.
- 2-7 targets: Multi-Shot, Explosive Trap, Sniper Shot, Arcane Shot (only at 3 or fewer), Volley. 8+: Explosive Trap, Volley, Multi-Shot while moving.
- Leveling (Icy Veins marksmanship leveling guide, updated 2026-11-16, read 2026-11-24 in a browser): Hunter's Mark before combat, pet in first, Serpent Sting (Rapid Killing wants it on the target when it dies), Sniper Shot when the Rapid Killing buff is up and otherwise Aimed Shot, Summon Hawk on cooldown, Aimed Shot on cooldown, Auto Shot; Arcane Shot only when mana is capped; Rapid Fire saved for elites.
- JustAC (2026-11-24): Sniper Shot now leads only while Rapid Killing's next-shot buff (415407) is up. Simulated with no Rapid Killing (the simulator lacks it): kills 2 to 11% faster at 40 to 60, one row 1.7% slower (60 against a level 61 target). Serpent Sting without its Aimed and Multi-Shot waits was mixed (4 to 13% faster at 20, 40 and 50, up to 5.7% slower at 30); dropping mana gates is not judged from the simulator, which starts every fight on full mana.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/marksmanship-hunter-ranged-dps-pve-guide | spec guide | updated 2026-10-05, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/marksmanship-hunter-guide | spec guide | 2026-10-01, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/marksmanship-hunter/ | priority list | "Level 30 (Beta)" | OK |
| WGG | https://wow.gg/guides/hunter-marksmanship-forever-overview | spec overview | 2026-09-19 | OK |
| kami-labs | https://kami-labs.fr/en/wow-forever/build-chasseur-precision-wow-forever/ | talent build | 2026-09-14 (pre-beta) | OK |
| (shared) | IV / MOB hunter class overviews, WT, MGG (see BM table) | | | OK |

**Rotation (single target)**

IV (level 30): Hunter's Mark pre-pull -> pet in -> Serpent Sting once pet has
aggro -> Aimed Shot on cooldown -> Auto Shot -> Disengage on threat -> Arcane
Shot only when mana capped -> Auto Shot to kill. Mend Pet and Serpent Sting are
the efficient mana uses.

TBC: 1. Aspect of the Hawk. 2. Trueshot Aura. 3. Hunter's Mark. 4. Rapid Fire
with on-use items. 5. Serpent Sting kept up. 6. Sniper Shot. 7. Aimed Shot.
8. Auto Shot.

MOB: pet in, Hunter's Mark, max range; Auto Shot then Serpent Sting / Aimed
Shot / Arcane Shot, Multi-Shot from 18. Keeping Serpent Sting up matters with
Rapid Killing because a kill under your sting grants the next-shot buff for the
following mob.

WGG: Serpent Sting on durable targets (Rapid Recuperation mana); alternate
Aimed Shot and Multi-Shot on their shared cd; Sniper Shot only when you have
time and space for the long cast.

**AoE**: Multi-Shot (shares cd with Aimed). IV's level 30 MM build (21 MM
points with Lone Wolf + Trueshot Aura) is explicitly a dungeon-AoE build; it
says the BM build is better for general play at 30. Explosive/Frost Trap.

**Opener**: same as BM. Rapid Fire on harder targets but it pulls threat off
the pet (MOB).

**Upkeep**: Aspect of the Hawk; Hunter's Mark; Serpent Sting (also feeds
Rapid Killing / Rapid Recuperation); Trueshot Aura; pet OR no pet with Lone
Wolf (+20% damage while no pet is active; does not combine with Focused Fire -
WGG). Pet on Defensive stance (MOB).

**Defensives**: as BM - Feign Death, Disengage, Scatter Shot (WGG lists a 4 s
disorient), Concussive Shot, Wing Clip, Freezing/Frost Trap.

**Forever-specific changes**
- **Sniper Shot** - MM capstone. Conflicts: IV MM guide says a 4 s
  **cooldown**; IV overview and WGG say a **4 s cast time**, WGG adds a 15 s
  cooldown and 8-35 yd range; kami-labs (pre-beta) describes +160 ranged damage
  and +10 yd range on the next 3 shots. Not usable at 30 without Legacy points
  per IV (needs deep MM). Blizzard deep dive (2026-09-30): 31-pt, 4 s cast, 15 s
  cooldown, 45 yd.
- **Lone Wolf** (11-pt MM talent): +20% damage with no pet. Trueshot Aura is the
  21-pt talent (deep dive).
- **Rapid Killing**: Rapid Fire cd -1 min; a kill under your Serpent Sting
  grants +10% damage on the next shot within 20 s (MOB overview).
- **Rapid Recuperation**: Serpent Sting hits and consuming Rapid Killing grant
  temporary in-cast mana regen (MOB overview).
- **Careful Aim**: AP from Intellect.
- Lethal Shots reworked into Lethal Attacks (applies beyond ranged).
- Removed: Improved Hunter's Mark, Improved Scorpid Sting, others (MOB, kami).
- Shared hunter changes (Aimed Shot baseline + Multi-Shot shared cd, no Auto
  Shot clipping, in-combat traps) as in BM.

**Gaps**: Sniper Shot numbers disagree between sources; no source covers the
level 60 Aimed/Multi/Arcane/Sniper interaction with a tested sequence;
Rapid Killing proc window handling not in any priority list.

---

## Hunter - Survival

### Launch rotation (Icy Veins, added 2026-11-06)

Source: https://www.icy-veins.com/wow-forever/survival-hunter-melee-dps-pve-rotation-cooldowns-abilities (read 2026-11-16; rechecked 2026-11-26 after its 2026-11-20 post-launch update: ranged, multi-target and melee rotations unchanged).
Paraphrased priority; the beta-era notes below are historical.

- Ranged: Hunter's Mark, Serpent Sting (do not reapply early), Aimed Shot and Arcane Shot on cooldown; multi-target Multi-Shot, Explosive Trap, Volley.
- Melee: Hunter's Mark, pre-cast Aimed Shot before running in, Serpent Sting on the way, Immolation Trap once in melee and on cooldown, Summon Hawk keeping two, then Raptor Strike, Mongoose Bite and Strider Kick on cooldown.
- Leveling (Icy Veins survival leveling guide, updated 2026-11-20, read 2026-11-24 in a browser): Hunter's Mark before combat, pet in, Serpent Sting, Arcane Shot, then Raptor Strike and Mongoose Bite in melee, Strider Kick and back to range for Arcane Shot.
- JustAC (2026-11-24): no change. The weave between range and melee is positioning, which stays with the player; the list already leads with the ranged shots out of melee and the melee attacks in range. The simulator's Survival fight is melee only, so it cannot judge the weave.
- JustAC (2026-11-26): Rapid Fire joins the list after the Serpent Sting and Auto Shot opener, held for worthwhile fights like every long cooldown (Forever's Rapid Fire also speeds melee). Simulated at 40 and 60: no change on ordinary targets, 1 to 9% faster on elites and dungeon fights; one case (level 60, behind gear, solo elite) 1.1% slower. Not checked in game.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/survival-hunter-melee-dps-pve-guide | spec guide | updated 2026-10-05, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/survival-hunter-guide | spec guide | 2026-10-01, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/survival-hunter/ | priority list | "Level 30 (Beta)" | OK |
| WGG | https://wow.gg/guides/hunter-survival-forever-overview | spec overview | 2026-09-19 (older talent names) | OK |
| (shared) | IV / MOB hunter class overviews | | | OK |

**Rotation (single target)**

IV melee (level 30, fully Survival-specced; ranged is still better before that):
1. Hunter's Mark pre-pull. 2. Pet in. 3. Serpent Sting after pet aggro.
4. Run in; Raptor Strike on cooldown. 5. Mongoose Bite whenever usable.
6. Strider Kick on cooldown. 7. Disengage on threat.
IV ranged fallback for SV: same as MM list (Aimed Shot, Auto Shot, Arcane Shot if spare mana).

TBC: 1. Aspect of the Beast. 2. Hunter's Mark. 3. Rapid Fire with on-use
items. 4. Mongoose Bite when Expose Prey has activated it. 5. Immolation Trap
kept up. 6. Strider Kick. 7. Raptor Strike.

MOB: open at range (Aimed Shot, Auto Shot, Serpent Sting/Arcane Shot,
Multi-Shot), deliberately pull the mob to you, then Raptor Strike + Strider
Kick, Mongoose Bite and Counterattack when they light up; Deterrence to boost
parries/Counterattack (5 min cd, save for multi-pulls). Says a two-hander
probably beats dual wield at 30 despite Predator's Edge.

WGG (older build naming): Hunter's Mark, "Runner's Strike" on cd, Mongoose Bite
via marked-target procs, Raptor Strike, Counterattack after parry.

Disagreement: IV uses Aspect of the Hawk in its text; TBC uses Aspect of the
Beast for melee (Beast is the new melee-AP aspect). IV says melee only beats
ranged at 30 when fully specced; MOB recommends the melee build anyway.

**AoE**: no SV-specific AoE; traps (Explosive/Frost) in combat, Multi-Shot at range.

**Opener**: Hunter's Mark -> pet -> ranged shots -> close to melee.

**Upkeep**: Hunter's Mark (required for Expose Prey procs); Serpent Sting;
Immolation Trap (TBC); Aspect of the Beast in melee; tracking active with
Improved Tracking (MOB build).

**Defensives**: Deterrence (5 min cd, MOB); Feign Death; Disengage;
Survival Tactics (+hit on traps and Feign Death); Survivalist's Discipline
(-20% trap and Deterrence cd).

**Forever-specific changes**
- Survival is now a **melee spec**; Classic-style melee weaving removed
  (IV: you specialise into ranged or melee).
- **Strider Kick** (level 30 talent per IV): 100% weapon damage melee kick. Deep dive
  (2026-09-30): 21-pt talent, +30% run speed for 3 s. Counterattack is the 16-pt talent;
  Lacerating Strikes is the 31-pt capstone and can crit. Deflection parry lowered (Oct 1).
- **Expose Prey**: attacks on a Hunter's Marked target have a chance to make
  Mongoose Bite usable for 5 s (no dodge needed).
- **Lacerating Strikes**: Mongoose Bite applies a 21 s bleed (40% of the hit).
- **Predator's Edge** (melee crit damage + off-hand damage), **Savage Strikes**,
  **Resourcefulness** (cheaper traps/melee, crit-proc mana regen).
- **Aspect of the Beast** now baseline melee AP aspect.
- Mongoose Bite trained at 16 (MOB).

**Gaps**: no defensive/kiting guidance specific to melee SV; no confirmed
cooldown for Strider Kick; WGG names (Runner's Strike, Expose Weakness, Rending
Strikes) appear to be an older build of the same talents.

- **Default queue (2026-11-20, no change):** Wing Clip stays as the melee filler while Strider Kick is unavailable. Dropping it was 11% slower on regular targets at 40 and 60 and 12 to 22% faster on elites, so it is not clearly better. Simulation of 2026-11-20 (client 1.60.1, `behind` gear, 4 batches of 300, not checked in game). A narrower condition for long fights is untested.
- JustAC (2026-12-19): Volley at three or more enemies, ahead of Raptor Strike, as on the other two trees. Simulated: 35 to 43% more damage on three enemies at 40 and 60, 48 to 85% on four and five (rerun 2026-12-28; 29 to 37% and 44 to 82% before). Not checked in game.

---

## Mage - Arcane

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/arcane-mage-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Arcane Fire single target: open with Pyroblast; Pyroblast at 3 Heating Up, Fire Blast on cooldown until then, Arcane Wrath on cooldown, Arcane Missiles with Missile Barrage, Arcane Blast filler.
- AoE: open with Flamestrike, Blink in, Arcane Explosion on cooldown, Presence of Mind Flamestrike when the first one ends, then Arcane Explosion.
- JustAC (2026-11-26): Arcane Power joins the list first, held for worthwhile fights like every long cooldown. Simulated at 40 and 60: no change on ordinary targets, 7 to 8% faster on a level 60 solo elite, 3 to 19% on dungeon elites and bosses. Not checked in game.
- JustAC (2026-12-27, simulated with average gear): the AoE list no longer recasts Flamestrike while its own 8 second burn runs, unless the target is confirmed beyond 10 yards. Before, Flamestrike had no condition and nothing under it was ever reached; now it opens and Arcane Explosion follows, as the guides play it. Rerun 2026-12-28, on packs of four an ally holds beside you, 30 to 60: 44 to 78% more damage over 10 seconds, 22 to 56% over 20; packs that die one by one fall 11 to 27% sooner (elites 13 to 30%). From 20 yards nothing changes. When an ally has already pulled, the opener is the cast with the most early damage for its cast time (Arcane Blast over Fireball, enemy on the ally: 114 to 117% more damage in 4 seconds at 30 and 40, 0 to 5% in 9; at 60 the simulator ranks by untalented cast times, so whether the queue opens with Arcane Blast or a talented Frostbolt there is open); on the mage's own pull it lost 20% at 30 (2026-12-27, not rerun), so the biggest cast still opens there.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/arcane-mage-ranged-dps-pve-guide | spec guide | updated 2026-09-24, level 30 | OK (browser) |
| IV | https://www.icy-veins.com/wow-forever/mage-class-overview | class changes overview | updated 2026-09-28 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/arcane-mage-guide | spec guide | 2026-09-24, level 25-30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/guides/mage-class-overview | class changes overview | 2026-09-18 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/arcane-mage/ | priority list | "Level 30 (Beta)" | OK |
| MGG | https://www.method.gg/wow-forever/wow-forever-mage-leveling-guide-and-talents | leveling guide (Frost) | 2026-09-29 | OK |
| WT | https://www.warcrafttavern.com/forever/guides/mage/ | class overview | level 20/30 beta | OK |
| WGG | https://wow.gg/guides/mage-arcane-forever-overview | spec overview | 2026-09-19 | OK |

**Rotation (single target)**

IV (level 30, mana-efficiency framing):
1. Solo: pull with Frostbolt (snare).
2. Arcane Blast (first cast in a group).
3. After 2-3 Arcane Blasts, spend the stacks with Fire Blast.
4. Repeat; wand low-health targets.
5. Arcane Missiles whenever Missile Barrage procs (overrides the above).

MOB (25+): spam Arcane Blast until Missile Barrage, then Arcane Missiles; repeat.
Presence of Mind (30) for an instant Arcane Blast finish. Improved Channeling
lets you stand and cast through melee. Optional rank 1 Frostbolt opener.

TBC (projected): 1. Mage Armor or Molten Armor. 2. Arcane Power with on-use
items. 3. Arcane Missiles on Missile Barrage. 4. Frostbolt at 4 Arcane Blast
stacks (keep blasting instead on short fights with spare mana). 5. Arcane
Blast. 6. Fire Blast / Arcane Explosion while moving.

WGG: build to 4 stacks (fewer if the fight ends or you must move), finish with
Arcane Missiles or an off-school spell, take free Missile Barrage casts when
mana is tight, never let the 8 s stack buff fall off unspent.

Disagreement: stack-dump spell and stack count differ - Fire Blast after 2-3
(IV), Frostbolt at 4 (TBC), Arcane Missiles or any spell at up to 4 (WGG), or
just keep blasting (MOB).

**AoE**: Arcane Explosion when 3+ (IV); tanked mobs: spam Arcane Explosion.
Solo AoE: gather -> Frost Nova -> Flamestrike -> Cone of Cold -> kite with
Arcane Explosion. Arcane Blast stacks buff the next AoE spell (Blizzard /
Arcane Explosion).

**Opener**: Frostbolt (solo) or Arcane Blast; Arcane Power + on-use (TBC).

**Upkeep**: Arcane Intellect; Mage Armor (regen) or Frost Armor (melee
threat); mana gems conjured in downtime; Evocation (IV frost guide: 8 min cd,
use regularly in dungeons). Do not keep Mana Shield up by default (IV).

**Defensives**: Mana Shield only when needed; Frost Nova + Blink; Fire/Frost
Ward vs casters; Improved Channeling (pushback protection); Polymorph; Counterspell.

**Forever-specific changes**
- **Arcane Blast** (talent, level 20 per IV): each cast adds a stack (max 4,
  8 s, removed by casting another damage spell) that buffs other spells by 10%
  and raises Arcane Blast's cost by 175%.
- **Missile Barrage** (talent, level 25): 40% chance from Arcane Blast, 20%
  from Fireball/Frostbolt/Frostfire Bolt, to make the next Arcane Missiles free,
  half duration, missile every 0.5 s.
- Arcane Meditation 50% in-cast regen; Arcane Mind adds 100% crit damage to
  Arcane; Arcane Impact = +crit to all Arcane; Arcane Focus = +5% hit; Arcane
  Geometry +6 yd range; Arcane Shielding (Mana Shield efficiency, Mage Armor resist).
- Spec is non-functional before 25 (MOB: level as Frost and respec).
- Arcane Intellect lasts 60 min; Teleport: Dalaran at 50 (kami-labs, 2026-09-26).

**Gaps**: no source gives a tested mana-threshold rule for when to stop
blasting; Evocation/gem timing only in general terms; Arcane Power at 30 not
covered by IV/MOB.

- **Default queue (2026-11-20):** Evocation and Arcane Missiles on a Missile Barrage proc no longer ask for the Heating Up talent, which the source list requires of its whole single-target branch. Without it an Arcane mage cast Arcane Blast until the mana was gone. Kills are 62% faster at 60 and long fights 20 to 65% faster; short low-level fights are unchanged. Simulation of 2026-11-20 (client 1.60.1, `behind` gear, 4 batches of 300, not checked in game). The other Heating Up entries (Pyroblast, Fire Blast, Presence of Mind, Arcane Wrath) keep the talent condition.

---

## Mage - Fire

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/fire-mage-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Frostfire Bolt build: open with Pyroblast, Scorch to 5 Improved Scorch (Pyroblast earlier on 3 Heating Up), Pyroblast at 3 Heating Up, Fire Blast on cooldown until then, Frostfire Bolt filler, Scorch to maintain the debuff.
- Deep Fire (Combustion) build: the same opener; Arcane Blast kept up, Arcane Missiles with Missile Barrage, Fireball filler, Scorch upkeep.
- AoE (both, only without aggro): open with Flamestrike, Blink in, Blast Wave on cooldown, Cone of Cold, a new Flamestrike before the last one's 8 seconds end, Arcane Explosion.
- JustAC (2026-12-27, simulated with average gear): the AoE list does not recast Flamestrike over its own burn, as for Arcane. Rerun 2026-12-28, on packs of four an ally holds beside you, 30 to 60: 37 to 70% more damage over 10 seconds, 7 to 36% over 20; packs that die one by one fall 11 to 34% sooner (elites 13 to 26%). Putting Arcane Explosion above Flamestrike instead lost 13% at 60 over 20 seconds (2026-12-27, not rerun).

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/fire-mage-ranged-dps-pve-guide | spec guide | updated 2026-09-24, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/fire-mage-guide | spec guide | 2026-09-24, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/fire-mage/ | priority list | "Level 30 (Beta)" | OK |
| WGG | https://wow.gg/guides/mage-fire-forever-overview | spec overview | 2026-09-19 (older talent names) | OK |
| (shared) | IV / MOB mage class overviews, MGG, WT (see Arcane table) | | | OK |

**Rotation (single target)**

IV (level 30):
1. Open with Pyroblast (Fireball before 20).
2. Fireball as filler.
3. Fire Blast to finish non-trivial mobs and to spend the Wake of Fire buff.
4. Wand to finish at low level.

MOB (level 30, Improved Scorch + Hot Streak): open Fireball, then spam Scorch
(fast crits, builds the 5-stack debuff), Pyroblast once Hot Streak is at 3
stacks. Early levels: Frostbolt (rank 1) opener to chill, then Fireball.

TBC (projected 60): 1. Molten Armor. 2. Keep 5 Improved Scorch stacks.
3. Pyroblast at 3 stacks of "Heating Up" (TBC's name for the Hot Streak stack).
4. Frostfire Bolt. 5. Fire Blast while moving.

WGG (older naming "Firestarter"): build stacks via Fireball/Scorch/Fire Blast
crits, Pyroblast when the cast window allows, Scorch stacks on long targets,
Fire Blast while moving.

Disagreement: IV ignores Scorch at 30 (Scorch only at 22, Improved Scorch is
"60 talent"); MOB makes Scorch the filler. All agree Pyroblast is the Hot
Streak spender. MOB wrongly calls the Hot Streak effect a cooldown reduction;
IV overview: it cuts Pyroblast cast time 25% per stack (to 4.5/3/1.5 s).

**AoE**: tanked mobs: Flamestrike > Blast Wave > Arcane Explosion (IV). Solo:
gather -> Frost Nova -> Flamestrike -> Cone of Cold -> kite with Arcane
Explosion -> Blast Wave for extra slow. Blizzard also usable (MOB).

**Opener**: Pyroblast (IV); Frostbolt or Fireball (MOB, solo leveling).

**Upkeep**: Arcane Intellect; Frost Armor (melee) or Mage Armor; Improved
Scorch debuff (personal, 5 stacks, 30 s per WGG); Hot Streak stacks; Molten
Armor (TBC only - not confirmed by IV/MOB at 30).

**Defensives**: Mana Shield, Fire/Frost Ward, Frost Nova, Blink, Ice Armor
(30, MGG), Counterspell, Polymorph. Burning Soul / Flame Throwing reduce
pushback and add range (IV).

**Forever-specific changes**
- **Hot Streak** (1-pt talent, available by 30): non-periodic crits from
  Fireball, Frostfire Bolt, Fire Blast, Scorch give a stack (15 s, max 3); each
  stack -25% Pyroblast cast time; consumed by Pyroblast. Renamed **Heating Up** on
  Oct 1, buff 20 s (dev notes).
- Combustion has 3 charges (4 earlier in beta, back to 3 on Oct 1); Ignite no longer
  double-dips (kami-labs 2026-09-26, dev notes; Med).
- **Wake of Fire** (first-row talent, from 10): Fire Blast cd -2 s; killing a
  non-trivial mob gives the next Fire Blast +50% crit (IV) / +25% (MOB) - feeds
  Hot Streak.
- **Frostfire Bolt** (baseline, **level 40** per IV Fire guide): damage + slow +
  short DoT, uses whichever school the target resists less; benefits from
  Fire and Frost talents; expected to replace Fireball.
- **Incineration**: +crit for Fire Blast, Ice Lance, Arcane Blast, Scorch.
- DoTs crit, so Ignite matters more.

**Gaps**: Wake of Fire crit value disagrees (50% vs 25%); no tested
Fireball-vs-Scorch filler data; Combustion at 60 only from WGG (older build).

---

## Mage - Frost

### Launch rotation (Icy Veins, updated 2026-11-09)

Source: https://www.icy-veins.com/wow-forever/frost-mage-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Pre-pull: Arcane Intellect, Ice or Mage Armor, Ice Barrier, pre-cast Frostbolt.
- Single target: Cone of Cold batched with Frostbolt at 5 Winter's Chill, Ice Lance batched at 1 Fingers of Frost (or on frozen targets with Frostbite), Ice Barrier when Frigid Power has 3 seconds or less, otherwise Frostbolt.
- 3+ targets: Cone of Cold on cooldown, Cold Snap to reset it, Blizzard filler.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/frost-mage-ranged-dps-pve-guide | spec guide (ST + AoE) | updated 2026-10-01, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/frost-mage-guide | spec guide, ST + AoE-farm variants | 2026-09-24, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/frost-mage/ | priority list | "Level 30 (Beta)" | OK |
| MGG | https://www.method.gg/wow-forever/wow-forever-mage-leveling-guide-and-talents | leveling guide (Frost recommended) | 2026-09-29 | OK |
| WGG | https://wow.gg/guides/mage-frost-forever-overview | spec overview | 2026-09-19 | OK |
| (shared) | IV / MOB mage class overviews, WT | | | OK |

**Rotation (single target)**

IV (level 30), re-evaluated every cast:
1. Frostbolt as the constant cast.
2. Fingers of Frost proc (gained on cast, so you see it immediately): cancel the
   current cast and Ice Lance.
3. Frostbite freeze from a Frostbolt hit: do NOT cancel; queue Ice Lance right
   after the Frostbolt in flight finishes (Ice Lance snapshots frozen state
   when not in melee).
4. Keep Ice Lancing while the target stays frozen.
5. Frost Nova for extra Shatter damage and space; Fire Blast as finisher on a
   non-frozen low target.

MOB: spam Frostbolt; Ice Lance on Frostbite freezes; Frost Nova at melee range
then Ice Lance; Fire Blast or moving Ice Lance to finish.

TBC (projected): 1. Molten Armor. 2. Ice Lance on Fingers of Frost.
3. Arcane Missiles on Missile Barrage (Frostbolt can proc it). 4. Frostbolt.
5. Ice Lance while moving.

WGG/MGG: Frostbolt -> freeze (Frostbite / Frost Nova / FoF) -> Ice Lance,
Shatter for crit; Counterspell (24).

One quote: IV says to start the next Frostbolt "before you know if the enemy will be frozen" (Icy Veins).

**AoE** (IV):
- 3+ targets: Cone of Cold (fishes FoF/Frostbite) -> Ice Lance un-frozen
  targets with FoF -> Ice Lance frozen targets -> Frost Nova for more freezes.
- 5+ targets: Cone of Cold on cd, Blizzard between, Arcane Explosion if you
  have aggro and cannot channel.
MOB AoE-farm build (Improved Blizzard, Permafrost, Ice Block, Arctic Reach):
gather with wand/Ice Lance -> Frost Nova -> Blink away -> Blizzard on the
front edge of the pack -> recast at the front -> Ice Block when gathered, then
Frost Nova + Blink -> finish with Frost Nova / Cone of Cold / Arcane Explosion
/ Flamestrike. Avoid caster packs.

**Opener**: Frostbolt from range (all sources); keep a rank 1 Frostbolt bound
for cheap slows/finishes (IV).

**Upkeep**: Arcane Intellect; Frost Armor / Ice Armor (melee, chill can proc
Frostbite) or Mage Armor (regen); Evocation (8 min cd, use in dungeons);
conjured water/food/gems in downtime.

**Defensives**: Ice Block, Ice Barrier (absorb + pushback protection), Cold
Snap (WGG), Frost Nova + Blink (Blink breaks stuns/roots), Mana Shield (pre-pull
for AoE), Fire/Frost Ward, Polymorph (one target per mage), Counterspell.
Ice Block is reachable by 30 in MOB builds.

**Forever-specific changes**
- **Ice Lance** (talent, reachable at level 20 per MGG): instant, no cd, +300%
  damage to frozen targets (or with FoF).
- **Fingers of Frost** (talent at 21 points, i.e. level 30): chill effects have
  a chance to make the next spell(s) treat the target as frozen; works on
  freeze-immune targets (bosses), feeds Shatter. Conflict: IV overview = 30%
  chance, 2 spells, 15 s; MOB = 15/30% by rank, 1 spell; WGG = rank 1 one cast;
  IV spec guide = consumed by any spell cast.
- **Frostbite**: chance to freeze from chill (Frostbolt hit); Ice Lance window.
- **Shatter**: +50% crit vs frozen at 3 points, no longer needs Improved Frost Nova.
- **Winter's Chill**: now only buffs Frostbolt and Ice Lance; never resisted (Oct 1).
- **Ice Block**: 5 min cooldown, reset by Cold Snap (kami-labs 2026-09-26).
- **Improved Blizzard** slow reduced (45-40%, 1.5 s); overall Frost slows nerfed.
- **Elemental Precision**: +5% hit (Fire/Frost), 5 ranks.
- **Frostfire Bolt** baseline at 40 (see Fire).

**Gaps**: Fingers of Frost charge count and chance conflict; nothing tested at
60 on bosses where freezes break immediately (IV warns freeze is unreliable
in groups).

- **Default queue (2026-11-29):** Fireball follows Frostbolt in the Frost list, offered only until Frostbolt is learned at 4. Frost is also the list with no talent points, it named nothing a level 1 to 3 mage knows, and the lists are closed, so those levels were offered only Attack. Found by reading the code and running `RotationImport.lua` against the generated data; not checked in game. It is a general rule in the generator (core rule 11, `early_level_fallback`), not a Mage entry, and `tools/test_closed_lists.py` now checks every tree at every level. Leveling guides: Icy Veins has per-spec pages (`frost-mage-leveling`, `fire-mage-leveling`, `arcane-mage-leveling`, updated 2026-11-17 and 11-19) that the tables above do not list yet.

---

## Warlock - Affliction

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/affliction-warlock-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Bane of Doom if the target lives 60+ seconds, otherwise Bane of Agony; Corruption, Siphon Life and Immolate kept up with refreshes timed to expiry; Shadow Bolt only on Nightfall procs; Life Tap when needed (ideally while moving); Wrack as the channelled filler, interrupted for refreshes and Nightfall.
- AoE sections not extracted (tabbed content).
- Leveling (Icy Veins affliction leveling guide, updated 2026-11-16, read 2026-11-24 in a browser): Curse of the Elements against durable enemies; Immolate can be precast on the pull; Bane of Agony and Corruption when the enemy survives them; Siphon Life only on long fights; finish with the wand; Life Tap between applications.
- JustAC (2026-11-24): no change. Simulated at 10 to 50: without Curse of the Elements 1 to 7% faster at 20 and 30 but 6 to 12% slower at 40 and 50; Immolate first mixed (9% faster to 8% slower); Siphon Life is not in the simulator's build, so dropping it changed nothing.
- JustAC (2026-12-27, simulated with average gear): Rain of Fire comes before the curses, banes and damage over time spells at three or more enemies (under Hellfire, which stays first in reach), and the damage racials no longer wait there for curses the pack list never reaches. Rerun 2026-12-28 with Hellfire simulated, group packs of four at 30 to 60: from 20 yards 50 to 71% more damage over 10 seconds, 5 to 16% over 20; beside the pack 45 to 86% and 7 to 20%. Where the pack runs at the warlock, Rain of Fire starts channelling before Hellfire is in reach and delays it: in a group 39% less, 18% more and 10% less damage over 10 seconds at 30, 40 and 60, and ordinary packs with a party share of health fall 24 to 43% later at 30, 13% sooner to 5% later at 40, 12% later at 60 (elites 20% later, 7% sooner, 6% later). Alone, on three ordinary enemies with full health: 8 to 15% later at 30, 27 to 34% sooner at 40 and 60; with half the health 18 to 23% later, 5 to 6% sooner, 1 to 8% later. Not checked in game.
- JustAC (2026-12-28, simulated, all three trees at 30, 40 and 60; not adopted): two ways to stop Rain of Fire delaying Hellfire when the pack runs at the warlock. (A) Rain of Fire waits while the pack is on its way: group packs fall 9 to 46% sooner and nothing changes while an ally holds them, but Demonology at 60 does 40% less damage in a fixed 10 seconds, and alone against three full-health enemies most packs at 40 and 60 fall 6 to 47% later (mana runs out before Rain of Fire). (B) Rain of Fire below the curses: the same gains and losses, and 24 to 49% less damage over 10 seconds on a pack an ally holds. The simulator delays Hellfire until the pack arrives (2.9 seconds from 20 yards); in game it is offered from 10 yards, so the wait should be shorter.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/affliction-warlock-ranged-dps-pve-guide | spec guide | updated 2026-10-02, level 30 | OK (browser) |
| IV | https://www.icy-veins.com/wow-forever/warlock-class-overview | class changes overview | updated 2026-10-02 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/affliction-warlock-guide | spec guide | 2026-10-06, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/guides/warlock-class-overview | class changes overview | 2026-09-18 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/affliction-warlock/ | priority list | "Level 30 (Beta)" | OK |
| MGG | https://www.method.gg/wow-forever/wow-forever-warlock-leveling-guide-and-talents | leveling guide (all specs) | 2026-09-30 | OK |
| WT | https://www.warcrafttavern.com/forever/guides/warlock/ | class overview | level 20/30 beta | OK |
| WGG | https://wow.gg/guides/warlock-affliction-forever-overview | spec overview | 2026-09-19 (older names) | OK |

**Rotation (single target)**

IV (level 30):
1. Demon in first.
2. Curse of the Elements or Curse of Recklessness on bosses/elites (group-dependent).
3. Pre-cast Immolate if not tag-racing (otherwise after Corruption).
4. Bane of Agony if the target lives long enough (ramps up; lowest threat).
5. Siphon Life if the target lives 20+ s.
6. Corruption (instant with 5/5 Improved Corruption).
7. Drain Life when you need health.
8. Shadow Bolt only on Nightfall (Shadow Trance) procs.
9. Wand when DoTs will finish it; Drain Soul to finish when shards needed.
10. Life Tap when health allows. Do not clip DoTs.

MOB (level 30): demon in (Succubus from 20, Voidwalker for safety); curse;
Amplify Curse + Bane of Agony together (macro, every 3 min) on long targets;
Bane of Agony; Corruption and Immolate on elites/high-HP; Shadow Bolt or wand
filler; Nightfall procs; Drain Life for health; Drain Soul for shards.

TBC (projected 60): 1. Spellstone. 2. Demonic Sacrifice the Imp. 3. Assigned
curse (default Curse of Shadow). 4. Amplify Curse + Bane of Agony + on-use.
5. Shadow Bolt on Nightfall. 6. Bane of Agony up. 7. Corruption up. 8. Siphon
Life up. 9. Wrack as filler. 10. Life Tap (ideally while moving).

MGG: Immolate -> Corruption -> Bane of Agony -> wand or Drain Life to finish.

WGG (older names): prime with DoTs, then channel drains (empowered per effect
on target), Nightfall Shadow Bolts while moving.

Disagreements: Siphon Life at 30 - IV spec guide and MGG say yes (level 30);
IV class overview says not available to a normal level 30. Immolate order
varies (first in IV/MGG, after Corruption in MOB). Filler at 60: Wrack (TBC) vs
drains (WGG).

**AoE**: spread Corruption + Bane of Agony; Rain of Fire when mobs die fast;
Hellfire at 30 (self-damage, huge threat) (IV).

**Opener**: pet in -> curse -> Immolate pre-cast -> Bane of Agony -> Corruption.

**Upkeep**: Demon Skin -> Demon Armor (20); curse (CoE / CoR; Curse of
Tongues from 26 vs casters); Bane of Agony; Corruption; Immolate; Siphon Life;
soul shards (Drain Soul from 10); Healthstone; pet health (Health Funnel).
Pet: Succubus = most damage, Voidwalker = tank, Felhunter (30) = interrupt and
dispel, Imp = least (runs out of mana). Pets unlocked by class quests at 2/10/20/30.

**Defensives**: Healthstone, Soulstone (pre-applied; MOB: on healer in groups),
Fear (+ fear juggling with curses, MOB), Howl of Terror, Death Coil (WT, WGG),
Voidwalker Sacrifice (MGG), Drain Life, Shadow Ward, Banish (28).

**Forever-specific changes**
- **Curse of Agony -> Bane of Agony; Curse of Doom -> Bane of Doom**: banes are
  not curses, so Bane of Agony + Curse of the Elements/Recklessness coexist on
  one target (IV, MOB, WGG).
- **DoTs can crit**; **Pandemic** = +100% DoT/drain crit damage (not duration).
- **Nightfall** (level 25-26 per MOB): Corruption, Drain Life, Drain Soul can
  proc Shadow Trance (instant Shadow Bolt).
- Improved Corruption also +10% Corruption damage; Malediction, Malevolence,
  Improved Bane of Agony, Suppression (hit + threat), Amplify Curse buffs Bane.
- **Wrack** (deep talent): 6 s shadow DoT that buffs your other shadow DoTs 10%.
- Improved Drains / Soul Siphon / Soul Harvesting (drain-centric playstyle; Soul
  Harvest gives mana regen while casting after a Drain Soul kill, MOB 2026-09-18).
- Portal of Summoning is new for the class (MOB overview, 2026-09-18).
- Life Tap now scales with Spirit.
- Felhunter at 30; demons have a Move To command (100 yd).
- Spellstone reworked into a weapon oil (trained 36); Firestone oil (28).
- JustAC (2026-12-19): Rain of Fire at three or more enemies, ahead of Wrack, as on the other two trees. Simulated on three enemies: 65% more damage at 30, 132% at 60. Rerun 2026-12-28: with every enemy within 10 yards the list now channels Hellfire and never reaches Rain of Fire (the simulator lacked Hellfire before); where Hellfire is not offered, Rain of Fire adds 52% at 30, 80% at 40 and 125% at 60. Not checked in game.

**Gaps**: no tested 60 priority; Wrack vs drain filler unresolved; Death Coil
level not stated by any spec guide.

---

### Solo and duo leveling (guides read 2027-01-02, simulated the same day)

Read: [Icy Veins Affliction](https://www.icy-veins.com/wow-forever/affliction-warlock-leveling) and
[Demonology](https://www.icy-veins.com/wow-forever/demonology-warlock-leveling) leveling (2026-12-17),
[Maxroll](https://maxroll.gg/wow-forever/class-guides/warlock-leveling-guide) (2026-12-08),
[Warcraft Tavern](https://www.warcrafttavern.com/forever/guides/warlock-leveling/) (2026-12-23),
[Method](https://www.method.gg/wow-forever/wow-forever-warlock-leveling-guide-and-talents) (2026-12-10),
classicwowforever.com (2026-12-23) and talentsforever.com. None gives tested timing for the first
spell against the demon's threat.

Where they agree: the demon goes in first; Bane of Agony and Corruption next; Curse of the Elements
and Siphon Life only on enemies that last; Immolate is conditional, and its hit up front can pull
the enemy; wand before about 30, Drain Life as the Affliction filler from about 30; Wrack last.
Warcraft Tavern opens with Bane of Agony because it starts slowly and leaves the demon the threat.

MythicSim, 4 batches of 200 to 300 fights, average gear, voidwalker, enemy never on the player
unless said. Kill time against the shipped list; regular enemies one below to one above:

| Change | Regular enemies, solo | Elite, solo |
|---|---|---|
| No Curse of the Elements, Affliction 20 to 60 | 0 to 8% faster | 1% faster to 4% slower |
| The same, Destruction 20 to 60 | 5 to 8% faster | 2% faster to 6% slower |
| The same, Demonology 20 to 60 | 6% faster to 4% slower | 2 to 5% slower |
| Curse of the Elements after the damage over time | 0 to 4% faster | 4% faster to 7% slower |
| Drain Life over Shadow Bolt, Affliction 32 to 38 | 4 to 9% faster | 9 to 13% faster |
| The same at 30 | even to 2% slower, less rest after | 5% slower |
| The same at 20 | 6 to 11% slower | 12% slower |
| The same from 40 | no change: Wrack fills | no change |
| Siphon Life before Immolate | even to 2% slower | 1% either way |
| Life Tap at 40% mana instead of 10% | no change | 1% faster to 6% slower |

- In a group's fight of 5 to 12 seconds, Affliction without Curse of the Elements does 9 to 57% more
  damage: the curse is the first press and the fight is over before it pays.
- First spell: Immolate cast while the demon walks in kills regular enemies 5 to 13% faster than
  Bane of Agony first (14 to 60), if the demon keeps the enemy. An enemy that comes to the warlock
  costs 3 to 19% (22 to 38). The simulator has no demon threat, so which happens is not known.
- The hold on damage over time in short group fights stays: at 5 seconds it wins at 10, 20 and 60
  and is even at 30 and 40; at 12 seconds it loses 4 to 9% at 20 to 40.

By level and kind of enemy (same day, same setup; group runs with an imp, a tank and the player's
share of the health):

- Curse of the Elements follows the kind of enemy, not its level. Regular enemies from three below
  to four above, solo, 20 to 40: 1 to 8% faster without it at every gap. Dungeon elites: 3 to 8%
  faster without it for Affliction and Destruction, mixed for Demonology (8% faster to 3% slower).
  Dungeon bosses from 30: 1 to 7% slower without it; raid boss at 60: 7 to 10% slower. At 20 a
  dungeon boss is 1 to 2% faster without it (Demonology 3% slower). That is the line Bane of Doom
  already uses (a boss, or an elite fought alone). Other casters' gain from the curse is not counted.
- Drain Life over Shadow Bolt at 32 and 38 wins on every kind: grouped regular 15 to 23%, dungeon
  elite 8%, dungeon boss 13%, solo enemies two to four above 7 to 20%. At 30: grouped regular 15%
  faster, dungeon elite even, dungeon boss 4% slower.
- Immolate first against Bane of Agony first: regular enemies three below to four above 5 to 15%
  faster; solo elites 2% slower to 5% faster.

Built from this (2027-01-02): Curse of the Elements held like Bane of Doom (`DELAYED_PAYOFF`); Drain
Life as Affliction's filler from Siphon Life to Wrack, behind an instant Shadow Bolt and yielding to the
wand at low mana; on any enemy fought alone with the demon out a Bane opens (`petPull` entries,
`SpellQueue._PetPulls`): Bane of Agony, on elites after a ready Amplify Curse. Ordinary enemies were added
the same day by the player's choice, for a calmer pull. What it costs there against the strongest cast
(MythicSim, even level, a voidwalker holding the enemy): kills 11 to 17% slower at 10 to 40 for Demonology
and 9 to 17% for Destruction, 0 to 5% from 50; Affliction 13 to 15% at 10, 12, 20 and 40 and about even at
14, 18, 24, 30, 50 and 60. With an imp and the enemy on the warlock Affliction loses up to 30% (at 40).
Elites are unchanged.

Soul Shards (2027-01-02, the player's request): with fewer than three carried, Drain Soul leads once the
target is low, in every tree (`reagent` entries, `SpellQueue._ReagentWanted`). Client text: a kill by it
always gives a shard, its damage sometimes does, never from a trivial enemy; shards do not stack. Not on
bosses, trivial enemies or someone else's. The count is plain in combat and kept until the bags change.
Go simulator (MythicSim has no Drain Soul), solo Affliction at 10, 20, 30 and 60: regular enemies 4 to 6%
slower at 10 and even from 20; elites 3 to 15% slower. A Nightfall Shadow Bolt still goes first.
The bench leaves `reagent` entries out, as the queue does for a stocked warlock.

In game (level 11, solo, session `20270102-105036-1`, 18 pulls, build before these changes): the low-health
read answers in combat, but ordinary enemies were under 20% in only 10 pulls and mostly for 1.3 to 1.8 s
(0.3 to 3.8 s over all), often one press at most. With the Imp the enemy turned on the warlock
within about a second and stayed; with the Voidwalker (last 5 pulls) it usually went back after about 2 s.
The player opened with Bane of Agony on 11 pulls where the queue offered Immolate or Corruption; once in
combat 48 of 60 presses matched slot 1. Slot 1 changed 1.9 times per press.

## Warlock - Demonology

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/demonology-warlock-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Bane as for Affliction; Searing Pain when Demonic Brand is missing from the demon's target; Immolate and Corruption timed to expiry; Life Tap when needed; Shadow Bolt filler.
- AoE sections not extracted (tabbed content).
- JustAC (2026-12-27, simulated with average gear): Rain of Fire comes before the curses, banes and damage over time spells at three or more enemies (under Hellfire, which stays first in reach), and the damage racials no longer wait there for curses the pack list never reaches. Rerun 2026-12-28 with Hellfire simulated, group packs of four at 30 to 60: from 20 yards 66 to 113% more damage over 10 seconds, 8 to 29% over 20; beside the pack Hellfire leads either way (0% and 5 to 10%). Where the pack runs at the warlock, Rain of Fire starts channelling before Hellfire is in reach and delays it: in a group 53% less, 24% less and 68% more damage over 10 seconds at 30, 40 and 60, and ordinary packs with a party share of health fall 47 to 71%, 18 to 32% and 10 to 39% later (elites 30, 10 and 14% later). Alone, on three ordinary enemies with full health: 3 to 23% later at 30, 6 to 26% sooner at 40 and 60; with half the health 12 to 45% later. Not checked in game.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/demonology-warlock-ranged-dps-pve-guide | spec guide | updated 2026-10-02, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/demonology-warlock-guide | spec guide | 2026-10-06, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/demonology-warlock/ | priority list | "Level 30 (Beta)" | OK |
| WGG | https://wow.gg/guides/warlock-demonology-forever-overview | spec overview | 2026-09-19 (older names) | OK |
| (shared) | IV / MOB warlock overviews, MGG, WT | | | OK |

**Rotation (single target)**

IV (level 30):
1. Demon out and Soul Link active (pre-pull).
2. Demon in first.
3. Curse (CoE / CoR) on bosses/elites.
4. Immolate pre-cast if not tag-racing.
5. Bane of Agony if the target lives.
6. Corruption (even hard-cast without Improved Corruption).
7. Drain Life / Healthstone for health (Drain Life also heals pet via Demonic Energies).
8. Wand when DoTs/pet will finish; Drain Soul for shards.
9. Life Tap (pet gets equal mana via Demonic Energies).

MOB (level 30, Demonic Brand build): Soul Link + Demon Armor pre-pull; curse;
**Searing Pain on the main target every 10 s to keep Demonic Brand up**, with
the Succubus attacking that target; Bane of Agony; Corruption; Immolate;
Shadow Bolt or wand filler; Drain Life; Drain Soul.

TBC (projected 60): 1. Spellstone. 2. Demonic Sacrifice the Imp. 3. Summon
Succubus. 4. Soul Link. 5. Curse (default Curse of Shadow). 6. Bane of Doom if
the target lives 1+ min. 7. Soul Fire under 35% with Decimation active.
8. Shadow Bolt. 9. Life Tap (while moving).

MGG: Immolate + Bane of Agony, Shadow Bolt and wand; Searing Pain when
available; Soul Fire finishes once Decimation is talented.

Disagreement: Demonic Brand upkeep (MOB) is not in IV's list although IV's
build takes the talent.

**AoE**: spread Corruption + Bane of Agony; Rain of Fire; Hellfire at 30
(threat, self-damage).

**Opener**: Soul Link + pet -> curse -> Immolate -> Bane of Agony -> Corruption
(IV); Searing Pain for Brand first (MOB).

**Upkeep**: Soul Link (drops if pet dies); Demonic Brand (10 s); Demon Armor;
curse; Bane of Agony / Corruption / Immolate; pet alive (Health Funnel,
Demonic Energies heal); Demonic Sacrifice + Demonic Pact buff at 60.
Pet: Succubus/Incubus main (Improved Sayaad); Voidwalker tank.

**Defensives**: Soul Link (30% damage to pet), Fel Domination + Master
Summoner (fast resummon), Healthstone, Soulstone, Fear, Death Coil, Voidwalker
Sacrifice, Demonic Aegis.

**Forever-specific changes**
- **Soul Link** reachable at 30 (21 Demo points).
- **Demonic Energies**: your spell damage heals the pet (15% at 2 pts); Life
  Tap mana also goes to the pet.
- **Demonic Brand**: Searing Pain makes less threat and brands the target; pet
  attacks on it deal extra damage/threat.
- **Demonic Sacrifice** reworked: Imp = +15% Shadow, Succubus = +15% Fire
  (IV); WGG says duration now 2 h. **Demonic Pact**: the sacrifice buff stays
  when you summon a different demon.
- **Decimation**: big Soul Fire cd reduction; Shadow Bolt/Searing Pain on a
  target under 35% gives a fast, shard-free Soul Fire.
- **Demonic Knowledge**: spell damage scaled from your level while a demon is out.
- Incubus is a separate summon from Succubus (same kit).
- Pets scale with warlock stats.
- Also new or changed: Fel Vitality, Improved Felhunter; Voidwalker Sacrifice scales with
  healing (MOB overview 2026-09-18, foreverchanges.pro build 70245; Med).

**Gaps**: no tested Soul Fire/Decimation execute rotation; Sacrifice-vs-Soul
Link choice at 60 unresolved.

- **Default queue (2026-11-20, no change):** Searing Pain applies Demonic Brand, which only pays through the demon's attacks. With no demon out the entry repeats for nothing; the lists have no condition for a pet, and the tree is not played without one, so Searing Pain stays in the Demonology list and having a demon out is left to the player.

---

## Warlock - Destruction

### Launch rotation (Icy Veins, added 2026-11-04)

Source: https://www.icy-veins.com/wow-forever/destruction-warlock-ranged-dps-pve-rotation-cooldowns-abilities (read 2026-11-16).
Paraphrased priority; the beta-era notes below are historical.

- Bane as for Affliction; Immolate and Corruption timed to expiry; Conflagrate on cooldown while Immolate is up; Shadowburn only when the Shadow and Flame fire-damage buff is missing or under 3 seconds (not an execute); Incinerate filler; Life Tap when health allows.
- AoE sections not extracted (tabbed content).
- JustAC (2026-11-24): no change. Simulated at 10 to 50: without Curse of the Elements up to 3.5% faster on regular targets but up to 10.5% slower on elites; Immolate first 3 to 12% faster on elites but 17 to 18% slower on regular targets at 40; without Corruption mixed (4% faster to 9% slower).
- JustAC (2026-12-27, simulated with average gear): Rain of Fire comes before the curses, banes and damage over time spells at three or more enemies (under Hellfire, which stays first in reach), and the damage racials no longer wait there for curses the pack list never reaches. Rerun 2026-12-28 with Hellfire simulated, group packs of four at 30 to 60: from 20 yards 58 to 97% more damage over 10 seconds, 7 to 22% over 20; beside the pack Hellfire leads either way (0% and 4 to 10%). Where the pack runs at the warlock, Rain of Fire starts channelling before Hellfire is in reach and delays it: in a group 53, 23 and 27% less damage over 10 seconds at 30, 40 and 60, and ordinary packs with a party share of health fall 70 to 84%, 16 to 32% and 36% later (elites 34, 12 and 16% later). Alone, on three ordinary enemies with full health: 25 to 28% later at 30, 18 to 26% sooner at 40 and 60; with half the health 12 to 52% later. Not checked in game.

**Sources**

| site | URL | guide type | stated date / level | fetch |
|---|---|---|---|---|
| IV | https://www.icy-veins.com/wow-forever/destruction-warlock-ranged-dps-pve-guide | spec guide | updated 2026-10-02, level 30 | OK (browser) |
| MOB | https://mobalytics.gg/wow-forever/classes/destruction-warlock-guide | spec guide | 2026-10-06, level 30 | OK (browser) |
| TBC | https://wowtbc.gg/warcraftforever/class-guides/destruction-warlock/ | priority list | "Level 30 (Beta)" | OK |
| WGG | https://wow.gg/guides/warlock-destruction-forever-overview | spec overview | 2026-09-19 (older names) | OK |
| (shared) | IV / MOB warlock overviews, MGG, WT | | | OK |

**Rotation (single target)**

IV (level 30):
1. Demon in first.
2. Curse (CoE / CoR) on bosses/elites.
3. Pre-cast Shadow Bolt, then Immolate so both land together.
4. Immolate (only DoT to manage).
5. Shadow Bolt (or wand) filler.
6. Searing Pain when a faster cast is needed (high threat).
7. Conflagrate near the end of Immolate or when the target must die now
   (it still consumes Immolate at 30).
8. Shadowburn on a dying target (shard refunded if it dies within 8 s); on
   cooldown if shards are capped.
9. Drain Soul instead of Shadowburn when shards are needed.
10. Stop casting when pet + DoT will finish; Life Tap when health allows.

MOB: Demon Armor, Healthstone, Soulstone on healer; curse; Bane of Agony on
long targets; Immolate; Corruption only with 5/5 Improved Corruption; Drain
Life for health; wand filler; Drain Soul for shards.

TBC (projected 60): 1. Firestone. 2. Demonic Sacrifice the Succubus.
3. Curse (default CoE). 4. Keep Shadow and Flame buff up via Shadowburn.
5. Searing Pain under 35% to trigger Decimation. 6. Soul Fire under 35% with
Decimation. 7. Immolate up. 8. Bane of Doom if target lives 1+ min.
9. Conflagrate. 10. Incinerate. 11. Life Tap.

MGG: Immolate, Shadow Bolt/wand; Shadowburn from 24 before death; Conflagrate
from 29.

WGG: keep Immolate up; Conflagrate while Immolate persists (Shadow and Flame
rank 5) or before it expires at lower ranks; Shadowburn on dying targets or
while moving; Imp is the standard pet.

Disagreements: Conflagrate level 25 (IV) vs 29 (MGG); MOB rotation omits
Shadow Bolt and Conflagrate; pet choice Succubus (IV/MOB) vs Imp (WGG) vs
"sim pending" (TBC).

**AoE**: **Bane of Havoc** on a second tough target (15% of damage dealt to
others is copied to it; one target per warlock; cannot coexist with Bane of
Agony on the same target); put Havoc on a high-HP mob every pack; Rain of
Fire; Hellfire at 30 (Havoc also copies Hellfire damage).

**Opener**: Shadow Bolt pre-cast -> Immolate (IV).

**Upkeep**: Immolate; curse; Bane of Havoc on second target; Demon Armor;
Firestone weapon oil (28); soul shards for Shadowburn.

**Defensives**: Molten Skin talent (up to -10% damage taken), Healthstone,
Soulstone, Fear, Death Coil, Voidwalker, Shadow Ward.

**Forever-specific changes**
- **Bane of Havoc** (talent, level 28-30): 5 min bane, 15% damage transfer.
- **Conflagrate** (talent, 25-29) still consumes Immolate at 30; **Shadow and
  Flame** (deeper) gives a chance to keep Immolate and to refund Shadowburn's
  shard, and makes Conflagrate buff Shadow / Shadowburn buff Fire damage.
- **Incinerate**: new 31-pt capstone, +25% vs Immolated targets.
- **Bane** talent also cuts Incinerate cast; **Ruin** +100% crit damage;
  **Agonizing Flames** (+10% Destruction damage, Searing Pain crit);
  **Fire and Brimstone** (Conflagrate crit); **Cataclysm** (mana);
  **Destructive Reach** (+20% range); Aftermath dazes on Conflagrate.
- Improved Shadow Bolt now a personal vulnerability (WGG).
- Hellfire can crit (dev notes, Oct 1).

**Gaps**: no tested Incinerate/Conflagrate/Shadow and Flame priority at 60;
Soul Fire use for Destruction only from TBC.

---

## Sources not usable

| source | reason |
|---|---|
| icy-veins.com, mobalytics.gg via WebFetch | HTTP 403; content read through the built-in browser instead |
| wowhead.com/forever guides | no Forever class guides found by search; wowhead hosts a Forever spell DB (wow.gg links wowhead.com/forever/spell=75) which may help ID lookups, not a guide |
| mythicsim.com/wow-forever | no Forever hunter/mage/warlock pages found by search |
| warcraft.wiki.gg, world-of-warcraft-forever.wiki | only retail/Wrath pages (e.g. Fingers of Frost) surfaced; no Forever-specific spell pages found |
| reddit | no relevant Forever rotation threads surfaced in search |
| eu.forums.blizzard.com/.../what-happened-to-auto-shot-for-hunters/612553 | not about Forever (retail action bar issue) |
| us.forums.blizzard.com/en/wow/t/2359185 | usable only as a fact (Auto Shot 0.5 s cast bug, 2026-09-23); not a guide |
| zockify.com/forever/hunter (and mage/warlock) | placeholder: "builds coming soon", change list only (confirms dead zone kept, Aimed Shot baseline, in-combat traps) |
| kami-labs.fr MM build | pre-beta (2026-09-14) talent summary, no rotation; Sniper Shot text likely outdated |
| wow.gg *-forever-overview pages | used, but dated 2026-09-19 and use talent names that differ from current beta guides (Runner's Strike, Expose Weakness, Rending Strikes, Firestarter, Drain Hope, Devastation, Fel Energies) - treat as an older build; the fetch model may also have misread |
| wowtbc.gg rotations | used, but labelled "Level 30 (Beta)" while listing spells not available at 30 (Molten Armor, Incinerate, Bane of Doom, Wrack, Spellstone, Bestial Wrath) - projected 60 lists, not tested |
