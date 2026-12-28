# Local changes to the WoW Forever simulator

Since 2026-12-28 the bench runs its fights in [MythicSim](../mythicsim-patches/README.md). This simulator still
supplies its items, character sheet (`wowsimcli spells`) and ids, and runs the options MythicSim lacks.

`local.patch` holds the changes `tools/forever_sim_bench.py` and `tools/forever_sim_sweep.py`
rely on that are not upstream. They live only in a working copy of the simulator, so this
folder is the copy that survives a fresh checkout.

- Simulator: https://github.com/gunba/wow-forever-sim (MIT License, Copyright (c) 2024 wowsims
  team). The patch is a derived work of that code and stays under its MIT License.
- Base revision: `8a956cdd4edb51560c02c3a330f93e4b9b2459f7`.

Apply and build (from the simulator checkout; the protocol code and the rank tables are generated, not in the patch).
Checked on 2026-12-28 from a clean checkout of the base revision: same damage as the working copy to the last digit.

    git apply <JustAC>/tools/forever-sim-patches/local.patch
    protoc -I=./proto --go_out=./sim/core ./proto/*.proto
    python <JustAC>/tools/forever-sim-patches/gen_class_ranks.py --sim .
    python <JustAC>/tools/forever-sim-patches/gen_pet_levelstats.py --sim . --db <vmangos world database as SQLite>
    python tools/database/compile_forever_equipment.py
    go run ./tools/database/gen_db -outDir=./assets -gen=db
    go build -tags=with_db -o wowsimcli.exe ./cmd/wowsimcli

The two database lines rebuild the simulator's item database (`assets/db_inputs/forever_equipment.json`,
`assets/database/db.json` and `db.bin`) with the caster weapon rows below; those three files are generated,
not in the patch.

Server-side tuning the client rows do not carry yet is a multiplier in the class's `tuning_local.go` or
`hotfixes_local.go`. Now only the mage's (2026-12-22). When the rank tables come from a client that carries it,
remove the multiplier, or the change counts twice; `python tools/forever_sim_client_check.py --sim <checkout>`
shows which it is.

Then `python tools/forever_sim_sweep.py --sim <checkout>` shows, per class, tree and level, whether
the simulator presses what the generated list names, flags damage far from the client's, and lists
any action pressed over and over for no damage (an aura check that never matches what the simulator
applies).

`druid-shift.patch` is separate: apply it after `local.patch`, in a throwaway copy only. It makes the
tank druid start in caster form with Wrath and Moonfire, and puts a ranged puller in melee when the
target arrives, so a list can cast first and shift into Bear Form. It breaks the ordinary
`feral_bear` runs, which start in the form. Used for the Feral caster-form list (2026-12-02).

## What it changes

| Change | Why | Status |
|---|---|---|
| `sim/core/sim.go` Cleanup keeps the kill time as the iteration's duration in a fight sized by health | The simulator overwrote it with the nominal 600 s, so fight length, damage per second and aura uptimes were unusable. The bench timed fights by counting target swings: 2 s steps, and slow whenever the target's attacks were slowed (Thunder Clap, 20%) | Verified against the swing clock on a run with no slow (within 0.2 s). The first version of this change cut every fight to the first iteration's length; every bench report now prints the largest difference between the two clocks so that cannot hide |
| `sim/core/pull_model_local.go` (with hooks in `unit.go`, `pet.go`, `spell.go`, `sim.go`): a pull model, on only when the environment variable `WOWSIM_PULL_MODEL` is `1` (the bench sets it) | A simulated fight started at time zero with the target already swinging and a pet already on the target. In game a fight starts when the first attack lands: a caster's opening cast is free, the target has to run to a caster, a pet has to run to the target | Checked against six level 15 hunter fights logged in game (a boar, target one level below): 11 to 15 s, hunter 251 and pet 105 damage a fight; the model gives 12.0 s, 264 and 93 (without it 10.9 s, 237 and 126). The 7 yards a second approach speed is ASSUMED |
| `sim/priest/power_word_shield.go`: Power Word: Shield from the client rank data (absorb by level, mana, 30 s, Weakened Soul 15 s), registered for every priest | Upstream it was commented out, so every simulated priest was pushed back by every hit. The simulator already skips pushback for a hit whose damage is fully absorbed | The bench casts it before each pull (PREPULL). Improved Power Word: Shield's 5% a point is ASSUMED unchanged |
| `pull_model_local.go`, with hooks in `cast.go`, `environment.go`, `target.go`: the fight clock can start at the first harmful hard cast instead of the first landed effect (`WOWSIM_PULL_CLOCK=cast`; default `land`; the bench's `--clock`) | Under the landed clock a 2.5 to 3.5 s cast opener costs nothing while an instant opener gains nothing, which favours cast-time openers in a comparison | 2026-11-27: Arcane 20 with no wand, even target 25.2 s landed against 28.2 s cast; unchanged runs identical. A caster with a wand fires a pull shot that lands first, so both clocks start there and the option changes nothing |
| Mage Arcane Blast uses the rank the level has | It used the level 60 rank's 218-254 at every level: about seven times too hard at 30 | Client ranks at 20/30/40/50/60 |
| Mage Ice Lance (`ice_lance.go`) uses the damage and mana of the rank the level has; the coefficient stays the simulator's .10 | It used the level 60 rank's 136-161 at every level: about four times the client's damage at 20 to 33 and three times at 34 to 41, so Frost runs pressing it were too fast (2026-11-27: Frost 40, list order, even target 21.1 s before, 23.7 s after) | Client ranks at 20/28/34/42/48/56. NOT applied: the client's 8 s category cooldown (category 19, shared with Fire Blast); guides say Ice Lance has none, and the game is unmeasured |
| Hunter Serpent Sting (`serpent_sting.go`) takes its base damage per tick from the client ranks | The Era values (2, 6, 12, 22, 34, 48, 64, 83, 111) were 14 to 33% below the client's 3, 7, 14, 26, 40, 58, 75, 100, 135; the 3% of ranged attack power per tick is unchanged | 2026-11-27: Beast Mastery 20 and 40 about 1% faster; other classes identical |
| Shaman Earth Shock, Frost Shock and Flame Shock (`earth_shock.go`, `frost_shock.go`, `flame_shock.go`, helper `clientTick` in `level_ranks.go`) and druid Starfire (`starfire.go`) take their damage from the client ranks, as Lightning Bolt and Chain Lightning already did | The beta values were well below client 1.60.1.71139: Earth Shock 22 to 45% from rank 3, Frost Shock 30 to 45%, Flame Shock's hit and ticks up to half from rank 2 (ticks now 7, 12, 24, 42, 64, 80), Starfire 23 to 28% at every rank. Coefficients and mana are unchanged (they already matched) | 2026-11-27, even target and elite: Elemental 20 and 40 4 to 17% faster, Enhancement 5 to 12%, Balance 40 8 to 11% (Balance 20 and Arms unchanged). Checked and already right once the Forever overrides count: Frostbolt, Smite, Arcane Wrath, Fireball, Wrath |
| Hunter Arcane Shot (`arcane_shot.go`) takes its base damage from the client ranks; the 10% of ranged attack power is unchanged | The values used (20, 26, 39, 65, 94, 134, 170, 217) were 20 to 26% below client 1.60.1.71139 (25, 35, 50, 85, 120, 175, 220, 280) | 2026-11-27: Marksmanship and Beast Mastery at 20 up to 3% faster, at 40 up to 2%; Survival 40 unchanged. A sweep of every other hand damage table against the client ranks (druid, hunter, mage, priest, shaman, warlock, warrior) found them within a few percent at each rank's top level. Searing Totem's bolt (3606 to 10436) matches the client too |
| Hunter Aimed Shot (`aimed_shot.go`) takes its flat bonus from the client ranks (40, 70, 115, 185, 260, 350); priest Holy Fire (`holy_fire.go`) its hit at the caster's level; warlock Shadowburn (`shadowburn.go`) rank 1 is learned at 20 | Aimed Shot's values (20 to 166) were about half the client's at every rank. They arrived in one squashed commit with no comment, and no client modifier on Aimed Shot's class mask (131072) lowers its damage (only Barrage, Precision and Improved Aimed Shot raise it), so the client value is taken. Holy Fire's hand values were 5 to 7% off either way. Shadowburn rank 1 is level 20 in SpellLevels, not 15 | 2026-11-27: Marksmanship 20 and 40 1 to 4% faster; Holy priest 20 about 2% slower (the client's level 20 Holy Fire is lower), 40 unchanged; Destruction 15, 20, 40 and Arms unchanged |
| Hunter server hotfixes (`hotfixes_local.go`, with hooks in `arcane_shot.go`, `summon_hawk.go`, `hunters_mark.go`, `talents.go`, `volley.go`, `hawk.go`, `strider_kick.go`, `hunter.go`). 2026-12-04: Arcane Shot base damage x0.70, Hunter's Mark x90/143 at every rank (16, 37, 62, 90), Lone Wolf 15%, Volley 30 s cooldown, hawk damage x0.75, Strider Kick on Aimed Shot and Multi-Shot's shared 6 s cooldown. 2026-11-10: Arcane Shot and Summon Hawk cost 11% of base mana at every rank; hawk melee damage x1.80. 2026-11-25: hawks +5% crit | The 2026-12-04 values are server-side: client 1.60.1.71309 still carries the old ones (Arcane Shot rank 8: 280; Hunter's Mark rank 4: 143). The mana cost is in the client (SpellPower PowerCostPct 11). The hawk fit is in the simulator's 2026-11-01 base, before the 11-10 and 11-25 hotfixes. Values from Blizzard's hotfix notes. Remove each line once a client build carries it | ASSUMED: "approximately" percentages taken as written; Arcane Shot's cut is to base damage, not its 10% of ranged attack power; Hunter's Mark lower ranks rounded to whole attack power; Strider Kick joins the 6 s category and keeps its own 8 s; both hawk multipliers apply to the whole swing; the hawk crit fix is 5 points. NOT applied: Trueshot Aura (90 at max rank, was 100), because no bench run has it. 2026-12-06 (12-04 changes alone), levels 20/40/60, average gear: Beast Mastery 20 and Marksmanship 20 to 60 kill 2 to 7% slower; Survival's list unchanged (it fights in melee); the JustAC list's standing against the presets moves by 5 points or less |
| Shaman Maelstrom Weapon (`shaman/talents.go`), hotfix of 2026-11-10: 20% cast time and mana per stack at every rank, 6/7/8/9/10 procs a minute by rank | The 10 a minute at every rank was fitted to logs from before the hotfix (20 a minute) | 2026-12-06: Enhancement kill times unchanged to 0.1 s at 20 (no talent), 40 and 60 (the list presses Lightning Bolt about 0.3 times a fight) |
| Balance druid, hotfix of 2026-11-25 (`druid/starfire.go`, `talents.go`, `forms.go`): Starlight Wrath cuts Starfire's cast time 0.1 s a point and Improved Starfire no longer does; Moon and Stars makes Starfire resist pushback (50% a point); Eclipse +7/13/20% Wrath crit; Moonfury's +2% a point removed (Dreamstate, mana only, not modelled); Moonkin Form +10% Arcane and Nature damage | All in client 1.60.1.71309 (16814 mask Wrath and Starfire, 16850 effect now a dummy, 16821 effect 3, 408248 effect 4, trait 134397 now Dreamstate, 24905 effect 3) | ASSUMED: Moon and Stars at 50% a point from the notes (the client row shows 100). 2026-12-06: Balance 40 and 60 kill 17 to 27% faster on both the JustAC list and the preset; the list stays 0 to 6% behind the preset |
| Warlock (`warlock/imp.go`, `talents.go`, `wrack.go`): imp Firebolt ranks 1 to 4 from the client (6/11/15/18 with per-level growth) after the 2026-11-10 increase; Soul Siphon counts only Corruption, Siphon Life and Bane of Agony; Wrack from the client ranks (25.2 + 1.75 a level from 40, coefficient .2002, 6 x 1 s) without its old 10% bonus, and while it channels those three damage over time effects tick twice as fast (each Wrack tick lands a remaining tick early); Intensity (2026-11-23) gives its class-mask Destruction spells 70% pushback resistance at 3/3 | Hotfixes of 2026-11-10 and 2026-11-23; the Wrack and Intensity values are in client 1.60.1.71309 (and 71139) | ASSUMED: Wrack's growth applies as Incinerate's does; the tick acceleration lands on Wrack's ticks and leftover time is lost at the channel's end; Bane of Doom does not count for Soul Siphon; 70 is Intensity's 3-rank total. 2026-12-06: Affliction and Destruction 20 kill 2 to 6% faster (imp), 40 and 60 unchanged to 0.1 s; Demonology 20 closer to the preset by 1 to 4 points |
| `sim/planner/expected_generated.go`: creature health, damage and armor from client ExpectedStat 1.60.1.71309 (was 70374), written by the table's own generator logic for that table only (the item table is untouched) | Hotfix of 2026-12-01: outdoor creatures deal 20% more damage; the client table carries it (auto-attack damage x1.20 at every level, health and armor unchanged). The bench takes target swings from this table | The 10% for level 50+ dungeons is not in the table and not modelled. NOT applied either: Sweeping Strikes keeping charges with one target, Fingers of Frost rolling on Blizzard waves (area only) |
| Class tuning of 2026-12-04 and 2026-12-07 for Rogue (`rogue/tuning_local.go`, with hooks in `eviscerate.go`, `sinister_strike.go`, `rupture.go`, `garrote.go`, `poisons.go`, `hemorrhage.go`, `mutilate.go`): Eviscerate x1.11, Deadly Poison x1.35, Instant Poison x1.20, Garrote x1.18, Rupture x1.18; Aggression 10/20/30% on Eviscerate and Sinister Strike; Hemorrhage 145% weapon damage (210% with a dagger) and 40% more Rupture and Garrote damage; Mutilate at 100% weapon damage with 50% more on a poisoned target, on the client's flat 44/63/88 a hand | Server-side: client 1.60.1.71309 still carries the old values (Hemorrhage 100/145% and 15%, Mutilate 90% and 20%). Mutilate was on beta values before (75% with 23/33/48/67 flat). Values from Blizzard's tuning post; it does not say which change lands on which day. Remove each line once a client build carries it | ASSUMED: the Eviscerate 11% multiplies the talents' sum; Backstab keeps 2% a point of Aggression (the post names only Eviscerate and Sinister Strike; it gives 5/10/15% as the old value where the client row has 2% a point); Hemorrhage raised no Garrote damage before. NOT applied: Boot Knife and Death Mark (not in the simulator). 2026-12-06 sweep, even target, gear `behind`: Subtlety 40 to 60 kills 23 to 31% faster, Combat 40 to 60 4 to 9%, Assassination 1 to 2% (its list presses Mutilate about 0.3 times a fight: at 40 to 59 Energy Sinister Strike is affordable and Mutilate is not; without Sinister Strike the list kills 10 to 19% faster at 40 to 60, average gear) |
| The same tuning for Shadow priest (`priest/talents.go`, `mind_flay.go`: Shadow Weaving 3% a stack, Improved Mind Flay 18/25% a tick), Paladin (`paladin/sof.go`, `holy_shield.go`, `righteous_fury.go`: Seal of Fury, Judgement of Fury and Holy Shield damage x0.82, Seal of Fury absorbs 100% of its damage, Improved Righteous Fury 4% a point), bear Druid (`druid/lacerate.go`, `maul.go`, `mangle.go`, `talents.go`: Lacerate 20% weapon damage a stack, threat multipliers Lacerate 1.5 and 2.3 on its bleed, Maul 1.2, Primal Bite 2.1, Thick Hide 1/2/3, Natural Reaction 2% dodge a point) and Shaman (`shaman/talents.go`: Maelstrom Weapon 1/3/5/7/9% spell hit and 3% Lightning Bolt damage a point per stack, Lightning Mastery on a 2 minute cooldown) | Server-side, not in client 1.60.1.71309. Values from Blizzard's tuning post | ASSUMED: the 18% applies to the whole hit; Maelstrom's spell hit is passive and its damage adds per stack; Thick Hide's "per level" is the armor per defense coefficient. NOT applied: Righteous Fury's threat (the post's old value, 33% of all threat, is not the client's 90% of Holy threat), the Holy paladin changes (healing), Call of Thunder's mana cut (no such talent in the simulator). 2026-12-06 sweep: bear 30 to 60 kills 8 to 18% faster, Shadow 40 to 60 3 to 9%, Enhancement 40 to 60 4 to 6%, Protection paladin 60 4% slower; other trees of these classes unchanged |
| `sim/core/wand.go`, `attack.go`: a wand auto attack for casters, on for warlock, priest (shadow, smite) and mage; a channel stops it like a cast; Wand Specialization adds 13% a rank | The engine had no wand. Until 2026-11-23 only the warlock had it, so every earlier priest and mage run compared casts with no wand | Model ASSUMED, not measured (the file's header lists each assumption) |
| `sim/core/spell_rank.go` and `sim/<class>/level_ranks_generated.go` (every class; from `gen_class_ranks.py`): every rank of every learnable ability from the client spell tables. Rogue, druid, hunter and warlock register spells from them; mage, priest and shaman read the values of a few spells | Rogue attacks, feral Maul, Shred, Swipe and Claw, hunter melee attacks and pet abilities and warlock demons, curses and armors existed only at levels 25, 40, 50 and 60: a character of another level pressed nothing | Level 60 results unchanged (compared old and new binaries); values at 25, 40 and 50 agree with the old tables except where listed below |
| Hunter pet body and warlock demon stats by level, from `sim/core/pet_levelstats_generated.go` (`gen_pet_levelstats.py`, the vmangos `pet_levelstats` table) | The pet had level 60 stats at every owner level; demons had stats at four levels | The simulator's own level 60 pet and its demon rows at 25, 40, 50 and 60 are rows of that Classic table, so its other levels are the same data. The hunter pet's base hit is linear in level, as Classic's formula is. Demon weapon damage, which the table lacks, is interpolated. Whether WoW Forever changed these curves is not measured |
| Druid: forms not registered before they are learned; Bear Form below 40; Classic-ruleset paw damage by level | A level 5 druid fought in Cat Form with level 60 numbers | Linear paw scaling is the Classic rule; the level 60 anchor is the simulator's |
| `sim/core/crit_levels_local.go`; every class reads crit per agility and spell crit per intellect for its level | Only the warrior did. The level 60 rate understated low-level crit several times over (a level 10 priest: 0.1273% per intellect against 0.0168%) | From the client's PlayerExpectedStat, already in the simulator |
| `sim/core/gcd.go`, `character.go`, `cast.go`: a cast whose time is up completes before another cast starts (`completeDueHardcast`) | A cast ending at the same instant as its global cooldown completes inside the global cooldown action; a wand shot at that instant let the rotation start the next cast first, which overwrote the finished one, so it never landed (2026-11-24: a level 10 priest's Mind Blast landed in 9% of fights, kills 14.4 s, 11.2 s once fixed) | Checked in the combat log of a level 10 fight. `TestStunCastLifecycleCallbacks` and the upstream class tests fail with and without the change |
| `sim/shaman/level_ranks.go`, `lightning_bolt.go`, `chain_lightning.go`: Lightning Bolt and Chain Lightning damage and spell power coefficient from the generated client ranks | The hand tables came from earlier clients: by client 71037 Chain Lightning rank 1 was 215 at 0.714 (here 85 to 97 at 0.571) and Lightning Bolt ranks 3 to 5 had risen (52, 73, 109). Mana cost and cast time stay the simulator's, which records deliberate changes to them | The sweep's damage check flagged Chain Lightning at 40 (133 a cast against the client's 348); nothing flagged after |
| `sim/paladin/hammer_of_the_righteous.go` (registered in `paladin.go`): Hammer of the Righteous from level 40 | The simulator had no action for it, so every Protection run at 40 and above failed | Client 71037 spell 407632: Holy damage of three times the main hand's damage per second on the target and up to three more, 6% of base mana, a 6 s cooldown. ASSUMED: weapon damage per second includes attack power as the white swing does; threat is the damage's; its own cooldown (the Crusader Strike it names does not exist in Forever) |
| `sim/paladin/hammer_of_wrath.go`: Hammer of Wrath's cast restarts the melee swing (instant with 2/2 Instrument of Law, so no reset then) | The simulator's Forever rule (`cast.go`) names this spell but skips every ranged special, which is how the spell is registered, so auto attacks ran through the cast | The client row (24275) has no Do Not Reset Combat Timers flag; not measured in game. 2026-12-22: pressing it is worth 1 to 2 points less than before at 44 to 60, still 7 to 14% faster kills than leaving it out on regular targets |
| `sim/warrior/shield_block.go`, `warrior.go`, `tank_warrior/tank_warrior.go`: Shield Block registered for every warrior and pressable by a rotation | It was registered only for the tank spec (the bench runs Protection as the general warrior spec) and only as a major cooldown that never fires, so no list could press it | Unchanged spell: 10 rage, 5 s cooldown, 7 s or two blocks in Forever. With it, Protection's blocks refund rage (Shield Specialization) and open Revenge |
| `sim/warrior/warrior.go`, `heroic_strike_cleave.go`: one pending next-swing slot for Heroic Strike and Cleave | Each queued attack waits out a reaction delay; during it the other could queue as well and replace it when its own delay ended, so a list with Cleave above Heroic Strike never landed a Cleave on a pack | The queue never displaces a queued next-swing attack; pressing both remains possible in game |
| Warrior Spearing Strike and Mortal Strike (`warrior/spearing_strike.go`, `mortal_strike.go`), tuning of 2026-12-15: Spearing Strike is free, generates 15 rage, 15 s cooldown, 75% weapon damage (was 40%) and 75% more against Giants and Dragonkin; Mortal Strike deals 150% of the sum of weapon damage and its flat bonus | The simulator predates the tuning | Values from client 1.60.1.71542. The rage is granted on a miss too, as the official simulator models it. ASSUMED: Mortal Strike's 150% also multiplies its flat bonus, as Backstab's multiplier does here. NOT applied: the Enrage rework (Fury) and the other changes of that day. 2026-12-19: dropping the rage and cooldown conditions from Arms' Spearing Strike kills 7 to 14% faster at 30 to 50 and 2 to 5% at 60 on one target |
| Feral cat attacks (`druid/claw.go`, `shred.go`, `rake.go`, `rip.go`, `ferocious_bite.go`): Claw 140% weapon damage (was 110%), Shred 200% (was 155%), and Rake, Rip and Ferocious Bite (ranks 2 and up) at the client's damage per rank, a fifth to a quarter higher | The simulator held older client values | Values from client 1.60.1.71542. ASSUMED: Ferocious Bite's damage spread is scaled with its base. Unchanged: the attack power shares of Rake and Rip, and every bear attack |

## Refresh of 2026-12-28

Rows of the table above that this replaces: the hunter hotfixes, Arcane Shot and Serpent Sting shares, the
rogue tuning multipliers, the attack power shares of Rake and Rip, and every caster rank table taken at its level cap.

| Change | Source |
|---|---|
| Every class's spells against client 1.60.1.71542 with `tools/forever_sim_client_check.py`: 311 mismatches (per rank and level) before, 22 after. The commonest fault: a rank dealt its level-cap damage from the level it is learned, usually 1 to 6% too much and up to 31%. Largest single faults: Sniper Shot and Frost Shock at about half damage; Arcane Shot, Eviscerate, Garrote and Rupture with their December tuning counted twice; Frostbrand at its top rank's 169 at every level; Slam, Shifting Power, Chain Lightning and Pummel with old cooldowns, cast times or costs | Client rows; tests in each class's `*_local_test.go` |
| Rogue: Cheap Shot (26) and Shank (24, with Venom as its buff), poison ranks by level, attack power shares, Preparation's list, Ghostly Strike's opener window. A stealthed rogue stands behind the target until the opener lands (`stealth.go`); before, a fight from the front never cast Garrote | Client rows; attack power shares EV-0086, Preparation EV-0269, Blade Flurry's copy EV-0233 |
| Warlock: Hellfire (new), Rain of Fire's growth, roll to hit and resistance, Drain Life ranks. Wrack and Bane of Havoc register under the client's ids: under the old ones a JustAC list never cast them | Client rows; EV-0142, EV-0229 |
| Hunter: Summon Hawk's dive and body, tamed pet attack power, Focus and speed, Volley, Serpent Sting and trap shares | Client rows; EV-0073, EV-0074, EV-0302. ASSUMED below 60 for the hawk's body |
| Druid, shaman, priest, paladin, mage: rank growth, Lightning Overload, Lava Burst, Rake, Rip and Bite shares; Blizzard, Hurricane, Arcane Explosion, Blast Wave and Flamestrike roll to hit; a missed Wrath grants no Eclipse charge | Client rows; EV-0029, EV-0040, EV-0137. Eclipse itself was already simulated |
| Shaman: every weapon imbue takes the highest rank learned. Before, all four had ranks only at 25, 40, 50 and 60, so at other levels the weapon had none | Client rows |
| Mage tuning of 2026-12-22 (`mage/tuning_local.go`): base damage of Pyroblast +11%, Fire Blast +9%, Fireball +13%, Scorch +12%, Arcane Missiles +13%, Arcane Blast +14%, Arcane Wrath +19% | Blizzard, us.forums.blizzard.com/en/wow/t/2457893; not in the rows of client 71542. Build 71619 carries the same raises for every rank, which confirms the ones ASSUMED here |
| Live weapon values (`tools/database/import_forever_live_weapons.py`, `assets/db_inputs/forever_live_weapons.json`): 66 weapons. All 16 shared wands dealt about two thirds of what they do in game, about half of the bows and guns five thirds, some caster staves lacked their spell power. 23 weapons of another item level (level 60 honor and rare gear) are listed as skipped | MythicSim engine's item data, revision 02a5dd8769; 16 of them compared with public tooltips, all equal |
| Group fights (`core/group_fights_local.go`, `WOWSIM_WAND_WAITS`): packs that die one by one, damage over time conditions that follow a new target, a wand that waits for the opening cast | The bench's `--mobs-die`, `--fight-seconds` and `--pull` need it |
| `wowsimcli spells` and its `--probe`: what a character can press, and what each spell deals with fixed dice | `forever_sim_bench.py` and the client check |

The 22 that remain: Holy Shield's and Lightning Shield's hit and crit rules (6 and 7 rows) and Blade Flurry's copy (1), kept as
the simulator's server behaviour; Judgement of Command's roll to hit (5) and Mutilate's off-hand bonus (3) need
a combat log.

Not modelled: the client's current talent trees (seven classes' trees here are older than the game's: all but
hunter and warlock, so partial talents of those classes are approximations), Ravage, Death Mark, Starshards,
warlock health loss that kills, stuns on ordinary targets, moving enemies.

Still failing in the simulator's own suite, before and after these changes: the stored-result tests of most
class specs (their gear names items the database lacks, or their stored numbers predate the local changes) and
`sim/core/simsignals`; the `_restoration` packages of druid and shaman do not build. Run the tests with `-tags=with_db`.

### Past conclusions, checked again

Each entry of every single-target list was dropped in turn, on the simulator before and after this refresh:
levels 20, 40 and 60, an even target solo, an ordinary enemy and an elite in a group (4 batches of 200; "changed"
means at least 2%, with the 95% interval clear of zero). Of 2,367 results 16 reversed, and 37 more went from no
clear effect, or already negative, to a cost. The guides carry the figures unless given here.

- Changed: Cheap Shot and Slice and Dice in the rogue lists (`warrior-rogue.md`); Hurricane is worth about three
  times the damage, not seven (`druid-shaman.md`); Hellfire now comes before Rain of Fire on packs close by.
- Unchanged, new figures: Blade Flurry, Volley, and Multi-Shot ahead of Aimed Shot (Marksmanship, three enemies: 10%
  more damage at 40, 5% at 60). Enhancement's Earth Shock still leads short group fights: 16 to 30% less without it.
- Fireball (Fire) and Shadow Bolt (Affliction, Demonology) cost damage in most group fights of about 4 s and pay by
  6.6 to 10 s (at 60 Affliction's already at 4 s, and Fireball breaks even there). Solo, Fireball now costs 3.5% at 20 and
  still pays at 40 and 60. The simulator's group kills are that short, so this is no reason to
  change a list.
- Other changes, not followed up: Shred, Devouring Plague and Bane of Agony on level 20 elites, Holy Fire at 40,
  Premeditation, Ambush at 20 for Assassination, Immolate at 40, and Holy Shield
  on ordinary group enemies at 40 (it now costs 24% of a 2 s fight).
- Not run again: every other dated figure in the guides. Do not reuse a kill time from before this date.
  Most moved by less than 20%, but rogues by -45 to +249% (the largest in group fights of a few seconds) and bears,
  mages, priests, warlocks, Restoration druids and Protection paladins by 25% or more somewhere. The order of two
  lists held far more often than not.

### Sources and licences

| Project | Revision | Licence | Used for |
|---|---|---|---|
| github.com/gunba/wow-forever-sim | 8a956cdd4e (2026-11-01, its last) | MIT, Copyright (c) 2024 wowsims team | The base. Its author has retired it |
| github.com/wowsims/forever | 3081201d8 (2026-12-27) | MIT, Copyright (c) 2022 wowsims team | Shank, Hellfire's burn, hawk and pet body, the EV measurements. Level 60 only |
| github.com/sage3648/mythicsim-forever-engine | 02a5dd8769 (2026-12-27) | MIT | Live weapon values; spell miss by level; the cross-check below |

Searched on 2026-12-27 and not used: a dozen front ends and copies of the second project (not independent
evidence), and guides (copyrighted: facts only). No theorycraft spreadsheet for WoW Forever was found.

### Cross-check against MythicSim (2026-12-28)

The third project is a separate engine in Rust with levels 10 to 60, current talents, items and tuning. With the
same list, the same weapon values, no talents and enemies that die by health, the two agree on kill time:

| | 20 | 40 | 60 |
|---|---|---|---|
| Shadow priest | 0% | 0% | -1% |
| Combat rogue | +2% | +4% | -1% |

(MythicSim against this simulator.) Before the weapon values were corrected it was up to 18%. MythicSim needed
[local changes](../mythicsim-patches/README.md) for this.

Then every tree at 20, 40 and 60 with the same talents mapped by name, average gear, a solo fight against an even
target, two batches of 200 fights (MythicSim's kill time against this simulator's; two batches leave several
percent of noise). Of 87 comparisons 56 are within 10% and 69 within 15%; the median gap is 6%. Known reasons for
the larger gaps:

- **Mages, Balance and Restoration druids and Elemental shamans are 3 to 34% faster in MythicSim.** This simulator
  pushes a cast back by the full step even when it has only just begun. In game the push is never more than the
  time the cast has run ([measured 2026-11-16](../../Documentation/FOREVER_COMBAT_SIGNALS.md)), which is what
  MythicSim now does. How much of the gap that explains was not separated.
- **Protection paladin at 40 and 60 is 11 to 20% slower in MythicSim.** The client gives Hammer of the Righteous and
  Holy Strike one shared cooldown (category 2404). MythicSim follows it; this simulator lets both be used.
- Feral cat at 20 and 40 (+15%), bear at 60 (-20%), Holy paladin at 40 (-17%), Combat rogue at 60 (-16%)
  and Discipline at 20 (+16%) are not explained.

So a result from one simulator is never compared with a result from the other, and a rotation choice made here
that turns on casters being hit, or on the hammer, should be run again in MythicSim.

### How far to trust it

No measured fight above level 19 exists in this project, and none compares two lists. Solo kill times are within
about 25% for a Protection warrior at 14 to 16 and a warlock at 4 to 9; hunters at 15 came out 20 to 40% too fast
before the pet changes above. Everything else ranks lists only. A group's kill time is too short (3.9 s simulated,
6.6 s measured): use `--fight-seconds` there.

## Changes from logs and official notes (2026-12-13)

Each of these replaces a Classic value with one that has a source on WoW Forever: an official note, or
a measurement on combat logs published by the public Forever simulator (github.com/wowsims/forever,
MIT License, Copyright (c) 2022 wowsims team; its `docs/evidence/EV-<n>-*.md` files list the Warcraft
Logs reports). Data copied from that project keeps its revision and evidence ids beside each value.
Before and after are the bench's level 60 even-target fight, 20,000 iterations, same seed.

| Change | Source | Before and after |
|---|---|---|
| Chance-on-hit weapon rates (`sim/common/itemhelpers/forever_weapon_ppm.json` and `.go`, used by `weaponprocs.go` and four weapons in `item_effects.go`): 207 rates by item, 125 "measured" and 82 "observed" (a log fit that project has not validated yet). On the Forever ruleset a weapon with a row uses it; a weapon without one keeps its Classic rate, which is then an unverified carry-over. `tools/database/import_forever_weapon_ppm.py <weapon_procs.go> --revision <sha>` rewrites the file | That project's `tools/database/overrides/weapon_procs.go` at revision 31e3d704. Of the 59 weapons the simulator implements that have a row, 41 differed by more than 15% and the median Classic rate was 0.59 of the logged one. Carry-over rows of that table (not measured) are not imported | Arms warrior, the same two-hander carrying each proc: Gravestone War Axe (0.5 to 1.9 a minute) 209.2 to 214.3 damage per second (+2.4%); Lord General's Sword (1.0 to 2.0) +1.0%; Volcanic Hammer (1.0 to 0.5, observed) -3.2%. A weapon with no row: unchanged |
| Estimated item effects (`tools/forever_weights/item_effects.py`, `tools/forever_tanks/itemfx.go`): a proc with no client rate uses the logged rate of its item where there is one and is otherwise assumed at 2 a minute (was 1); an effect with neither a rate nor a chance gets that assumed rate (it used to proc on every hit) | The median of the 207 logged rates is 1.95. The client's ProcChance of 100 or 101 is a placeholder: the three such weapons with a logged rate proc 2.0 to 4.05 times a minute. The 2 a minute is still an ASSUMPTION for an unlogged item | Not run: the weights generator needs the benchmark files (`artifacts/`), which this checkout does not have |
| Stamina gives 15 health a point after the first 20 (`sim/core/character.go`, applied in `environment.go` once the ruleset is known); pets unchanged | Blizzard hotfix notes, 2026-12-01: "Stamina now provides 15 health per point (was 10 health per point) of Stamina above 20 points of Stamina". Logs: EV-0245 (199 of 302 level 60 players at exactly 15 after the change, none at 10; pet health the same before and after) | No damage change (the Arms fight is identical to the last digit). A level 60 warrior test character with 518 Stamina: 6,690 to 9,180 health |
| Caster weapons (`tools/database/import_forever_caster_weapons.py`, `assets/db_inputs/forever_caster_weapons.json`, applied by `compile_forever_equipment.py`): spell power of 2.0 times the item budget, or healing of 3.76 times the budget with a third as much spell damage, and weapon damage cut to 2/3 (one hand) or 29/39 (two hand). 32 weapons of the simulator's database: 14 from the client's ItemSparse flags (Flags_4 0x100, 0x200, 0x400), 18 from the public project's item rows where the row equals the formula exactly; 4 more differ and are listed as unresolved in the file. The bench does the same for the custom items it builds, random-suffix copies included, where the client export has the weapon's flags (`caster_weapon_bonus` in `tools/forever_sim_bench.py`) | Blizzard hotfix notes, 2026-11-17: Whiteout Staff and Crackling Staff have spell power from weapon damage (the figure was not read from the note; the formula gives 74). That project's R-0029, R-0030 and EV-0112 (150 weapons match their in-game tooltips). The simulator's own vendor exports, read in game, show the same values (Premier High Warlord's War Staff: 94 spell power, 45.7 damage per second) | Frost mage 60 with the bench's Crackling Staff: 178.5 to 192.8 damage per second (+8.0%), kills 26.2 s to 24.5 s. The same mage with Ironbark Staff from the simulator's database: +11.3% |
| Spirit regenerates Spirit/4 mana a second below 50 Spirit and 6.25 + Spirit/8 from 50 (`sim/core/mana.go`). Mage and priest set their own Classic formula, which now gives way to this one on Forever (`registerSpiritRegen` in `sim/mage/mage.go` and `sim/priest/priest.go`) | EV-0253: the Blizzard Profile API's `mana_regen` for twelve characters with no MP5 gear, seven of them at 29 to 45 Spirit in six classes | At 30 Spirit 10.0 to 7.5 mana a second; a priest at 36 Spirit 10.75 to 9.0. Shadow priest 10 and 20: damage and kill times identical (19.0 and 33.4 damage per second), because the fight is cast from start to end and Spirit gives nothing inside the five-second rule (the result's Spirit regeneration line reads 0). The change shows only in time spent recovering between fights, which the bench does not run |
| A druid in Cat or Bear Form rolls chance-on-hit weapons on white swings only (`WeaponChanceOnHitWhiteOnly` and `RollsWeaponChanceOnHit` in `sim/core`, set in `sim/druid/druid.go`). Maul counts as a special although it also carries the white-swing bit. Enchants and equip procs are untouched, and so is a weapon whose proc is written without the shared helper (Sulfuron Hammer). The rate was already priced on the form's speed (`ppmProc`) | EV-0155: one roll a white swing (8,018 procs on 70,330 swings) and none on Maul (0 of 7,193 hits) or Swipe (2 of 28,568); EV-0022 counts the same on Claw and Lacerate. That project's owner calls it a game bug that may be fixed (its ruling R-0056, ONE source), so drop the rule if a later log shows form specials rolling | Feral cat 60 with Thrash Blade's proc (rate unchanged): 268.5 to 268.3 damage per second, inside the noise. Small, because the cat's white swings are most of its hits |

Classic values nobody has measured on WoW Forever, left as they are and UNVERIFIED (no log analysis of
the hit table was found anywhere; raid logs since 2026-12-09 could settle them):

- Dual-wield miss: +19% on white swings (`sim/core/spell_outcome.go`, `missChance += 0.19`). Guides give
  "about 27 to 29%" against a boss and disagree; the character panel does not show it.
- Glancing blows: 10% + 2% a point of skill gap, damage 55 to 75% against a target three levels up
  (`sim/core/target.go`, `BaseGlanceChance` and `GlanceMultiplierMin/Max`). Blizzard said weapon skill
  "works as it always has"; a beta known issue said the glancing penalty against higher-level targets
  was wrong and no fix note was found.
- Crit suppression: 0.2% a point of skill gap plus 1.8% against a target three levels up, and spell
  crit suppression of 0.3% and 2.1% at two and three levels up (`sim/core/target.go`,
  `MeleeCritSuppression`, `SpellCritSuppression`). The public project's only evidence for the split is
  from Classic Era logs, and its attack table has no spell crit term.
- Also unmeasured: boss dodge 6.5% and parry 14%, the normalisation speeds (2.4, 1.7, 3.3, 2.8), and
  whether a 1% spell miss always remains.

Checked on 2026-11-27 and left as they are:

- Pets below level 25: the bodies already follow the Classic server table (`pet_levelstats`) at every level. Only demon weapon damage is interpolated and a hunter pet's hit is Classic's linear formula. The client tables carry no pet or creature damage by level, so there is nothing better to use.
- Bane of Agony's 50/100/150% ramp: the client rows carry a flat base per tick, but every rank also has an aura 271 (damage taken from the caster) with zero points on its own class mask (1024, Agony itself) and a dummy aura. That is the shape of a server-scripted ramp, so a ramp is supported, but its size is not in the data. The assumed thirds stay until a tick is measured in game.
- Ice Lance's 8 s category cooldown (see the Ice Lance row) and Holy Fire's damage over time, which already matched.

## Bench-side choices that go with these changes (tools/forever_sim_bench.py)

- The queue's wand-or-cast rule: a caster's single-target cast-time spell is pressed over the
  wand only while its paper damage per second, pushed back by the expected hits once the target
  is on the caster, beats the wand's (`--no-weapon-rule` turns it off). Wand Specialization (13%
  a rank) counts, and a priest's or mage's derived talent build takes its two ranks first, as
  the levelling guides do; the simulator's presets are level 60 builds that reach it last.

- A warlock fights beside an imp and a hunter beside a cat from level 10 unless `--pet` says
  otherwise. Without a demon, a Demonology list cast Searing Pain without end.
- The hunter pet swings every 2.0 s (`petAttackSpeed: Two`). Left out, the simulator's option
  reads as its first value, a 1.0 s swing, and in Forever a faster pet keeps its full hit: that
  doubled the pet's white damage in every pet run before 2026-11-23 (53% of a level 60 hunter's
  damage; 40% with the 2.0 s swing). With the Classic table and this swing the pet is 40 to 48%
  of the damage at 10 to 60 and a hunter still kills about twice as fast as other classes at 10
  to 30. That matches two damage sources, but no Forever pet damage has been measured in game.
- A rogue casts Stealth a second before every pull, in every arm, so Ambush and Garrote can open: the
  simulator counts a stealthed rogue as behind the target until the opener lands (2026-12-27).
- An entry cast to keep up an aura the simulator does not have is left out, not cast forever.
- The rank tables exist for every class but the bench reads them as simulator ids only for
  rogue, druid, hunter and warlock, whose code registers spells from them.

`tools/forever_sim_sweep.py` also compares each spell's simulated damage per cast with the
client's spell data (the rank the level has, five combo points for a finisher whose duration grows
with them; physical attacks are left out, their attack power scaling being server-side) and lists
any that is far off (the check that would have caught Arcane Blast
and the druid's Claw). 2026-11-23: nothing flagged; 1 of 164 tree-levels fails (the enhancement
shaman at level 5).

## Where the client data disagreed with the simulator's old bracket values

The client value was taken unless noted:

- Shred at 25: bonus 24 became 22 (the level 30 rank was skipped before).
- Demoralizing Roar: ranks are learned at 10/20/32/42/52, not 10/20/30/40/50.
- Wing Clip at 50: rank 2, not rank 3. Lightning Breath at 40: rank 4, not rank 3.
- Curse of the Elements at 40: 60 resistance and 8%, not 75 and 10%.
- Incinerate at 40 and 50: the old values were those nine levels after learning the rank.
- NOT changed, still the simulator's values: Primal Bite (client ranks at 40/50/60). Rake, Rip and Ferocious Bite were left here at first (client about 1.25 times the simulator) and now take the client values (see the feral cat row above). Imp Firebolt ranks 1 to 4 now take the client values (2026-12-06, after the 2026-11-10 hotfix raised them).

## Still not at every level

- `core.FaerieFireAura` and `core.DemoralizingRoarAura` are the top rank at every level.
- The simulator has no Bash, Pounce or Ravage.

## Regenerate the patch after changing the working copy

    export GIT_INDEX_FILE=$(mktemp -u)      # a scratch index: the checkout's own index is not touched
    git read-tree HEAD
    git add -u -- . ':(exclude)assets/database' ':(exclude)assets/db_inputs/forever_equipment.json'
    git add -- $(git ls-files --others --exclude-standard | grep -E '\.(go|py|json)$' | grep -v '_generated\.go$')
    git diff --cached HEAD > local.patch
    unset GIT_INDEX_FILE

The excluded files are generated (see the two database lines under "Apply and build").
