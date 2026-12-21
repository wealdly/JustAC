# Forever combat signals: current reference

What JustAC reads in combat today, what it does when a read closes, and which routes are
closed. Dated measurements, source audits, the capture routine, open experiments and the
interrupt/CC review are in the [research log](FOREVER_COMBAT_SIGNALS.md); read it only for a named question.

**Existing** means a JustAC consumer exists, not that every class/context was tested.
**Candidate** means source supports an experiment, not a usable combat signal.
**Display-only** means the engine can render the answer but Lua cannot branch on it.

## High-value foundations already used

| Mechanism | Question answered | Existing consumer / important limit |
|---|---|---|
| Curve evaluation plus `BlizzardAPI.IsSecretZero` | Below a configured health/resource threshold? | Health bands, execute and power gates. Boundaries come from behavior, not desired numeric resolution. |
| Scratch Cooldown shown state | Is this duration active? | Cooldown, totem and GCD readers. A duration handle does not bypass aura-access restrictions. |
| Live Blizzard class-resource point state | How many discrete points are active? | `GetClassResourcePoints`. Only matching, updating resource bars count; hidden bars can freeze. Availability differs by client and class. |
| Full-power animation / low-health vignette | Resource capped / coarse low-health warning? | Existing fallback helpers. Absence of an animation is not general proof of an uncapped or healthy state. |
| Combat Audio Alerts party membership | Is a supported party unit below the configured alert threshold? | Existing party-health bridge. One configured threshold, roster/liveness checks, no reading or inverting stored health/frequency. |
| Cooldown Manager tracked-aura state | Is the tracked buff/DoT active? | `MaintenanceTracker` bridge. Viewer must stay populated; a family entry need not identify its member spell. |
| `PLAYER_SWING` | Swing phase and observed swing duration? | Own swing tracker. Haste change alone does not identify which buff caused it. |
| Swing/spell/action range checks | Is this attack in reach? | Range gates. Nil or `checksRange=false` means unknown. Swing range says nothing about facing. |
| Usability plus insufficient-power flag | Unaffordable, or unusable for another reason? | Queue filtering. Does not uniquely identify a proc, stance, missing buff or rear-position failure. |
| Cooldown `isActive`, charge metadata, overlay glow | Engine readiness / spell activation cue? | Existing readiness/proc helpers. GCD and charge-recharge state must not be conflated. |
| LoC count and spell LoC cooldown | Player control lost / this spell locked out? | Existing defensive lockout helpers. Do not remove the whole queue during CC. |

Implementation: [StateHelpers](../BlizzardAPI/StateHelpers.lua),
[CooldownTracking](../BlizzardAPI/CooldownTracking.lua),
[SecretValues](../BlizzardAPI/SecretValues.lua),
[MaintenanceTracker](../MaintenanceTracker.lua).
Contracts: [swing API][swing], [cooldown fields][spellshared],
[action usability events][action], [overlay events][overlay].

Range consumers use `BlizzardAPI.AbilityInRange`: a verified direct action slot,
then the same ability's spell-range fallback. Item slots use `ActionInRange`.
Forever Attack and next-swing abilities retain their measured exception: raw
spell/action positives cannot replace confirmed melee evidence. Unknown remains
unknown; targeted interrupts may fail open, while player-centered AoE still needs
distance proof. `SpellDB.IsTargetWithin` is a separate distance-bracket reader,
using vetted on-target references with readable min/max metadata for the known
rank. All radii share one frame snapshot, invalidated on target and spell changes.
On Forever the snapshot also adds, from the 2026-11-16 measurements in the [research log](FOREVER_COMBAT_SIGNALS.md):
curated 5-yard references whose live maximum is 0 or missing (zero minimum, not
next-swing) as melee probes; the `RegisterRangeItems` tiers (5 and 10 yards, two
items each, used once cached, both must agree); and `CheckInteractDistance`
index 3 (true proves within 8, false proves beyond melee). Item and interaction
reads require a live attackable target. Swing range folds into the same bounds,
and any within/beyond contradiction makes every radius unknown for that snapshot.
`/jac inspect range` prints the sources, raw and effective reads, resolved probe endpoints
and any contradiction.
Automatic ranked priorities normally require confirmed melee reach for next-swing
abilities. When that reach is unknown, losing a known ranged weapon's range within
three seconds of a positive reading can cue a ready next-swing ability. Fresh,
continuous out-of-shooting-range observations maintain that cue through queued
swings and cooldowns, so the ability can lead again when ready. A gap longer than
three seconds expires it; negative readings alone cannot restart an expired cue.
A compatible current range bracket within that weapon's maximum can also support
and renew the cue. This is an ordering hint, not proof of movement direction,
melee reach or castability: the target could instead have retreated past maximum
range. It never changes range colouring or `AbilityInRange`, and a confirmed melee
or beyond-maximum verdict takes precedence. Unknown weapon range, restored shooting
range, invalid targets, target/combat/spell/spec changes and explicit ordering
settings clear the hint. Queue diagnostics label it `nearMeleeHint`.
Fresh main-hand or off-hand `PLAYER_SWING` activity can independently supply an
ordering cue for melee-start pulls. The shared tracker binds activity to the
current target-change epoch, requires a live hostile target and an enabled melee
autoattack when queried, and clears on target/world/equipment changes, attack stop
or combat exit. It preserves an opening swing delivered just before combat entry.
This observes the selected target, not an attributed victim.
The activity cue expires three seconds after the last event; unchanged negative
shooting reads cannot latch or renew it. Fresh events can renew it through queued
and cooldown cycles. Confirmed non-melee/beyond-maximum range or restored shooting
range takes precedence. Without a ranged weapon, or with unknown shooting range,
fresh activity alone can support this ordering cue. The Research companion's capture records
`source=melee-activity` and `activityAge` separately from the shooting-range cue.
`RunningAutoSwing` also recognizes their native `IsCurrentSpell` queued state, so
queue sorting and the swing-bar display agree. A queued next-swing ability trails
actionable attacks and does not by itself suppress WAIT when nothing can be pressed.
The positioning hint adds no estimated next-swing queue window and does not rewrite
custom lists or settings.

### Pre-pull target setup

Automatic ranked Forever queues promote curated non-pulling target debuffs before
damaging openers. Hunter's Mark is the initial policy; all of its ranks share one
debuff family. The queue is not class- or spell-specific: additional verified
policies register their cast ID and equivalent aura IDs through the
`foreverTargetSetup` input to `SpellDB.RegisterCategories`, with rank-aware lookup.
Non-damage alone does not establish that a debuff is safe before a pull.
The ability must pass the normal filters, gates, holds, lockout,
readiness and resource checks and have confirmed range to a live hostile target.
The promotion reserves slot 1 before queue truncation, including one-icon displays
and a pre-filled opener slot. Custom lists, exact ordering and disabling
Unavailable last retain their existing ordering. Combat priorities are unchanged.

`PrecombatEngine.GetTargetDebuffState` requires an out-of-combat, visible target,
readable GUID, unrestricted auras and a complete readable `HARMFUL` enumeration.
Any caster's matching rank satisfies the policy. Denied calls, hidden identities,
secret tables, partial indexed scans and unavailable APIs return unknown, never
missing. It does not interpret an untracked cast or a by-spell nil as absence.
The 0.2-second snapshot is invalidated on target aura updates, target changes,
combat edges and checklist cache resets. This is target setup in the DPS queue,
not a self-buff in Preparation.

## Fragile signals: what happens if they are blocked (2026-11-27)

Two techniques carry much of the combat picture and could be closed by a patch: the engine's
threshold curve (health, power and duration questions answered through `UnitHealthPercent` /
`UnitPowerPercent` / duration objects and the zero test) and the Cooldown Manager viewer items
(`isActive`, cooldown ids, aura instance ids). Validate's `tech.*` and `viewer.*` probes ride every
standard capture as the `canaryTech` and `canary` keys, so the analyzer's baseline comparison
reports a block; this records what the queue does then.

- **Threshold curve blocked.** The player's own power reads secret in combat on Forever
  (1173 of 1173 reads), so there is no plain fallback. A player health read that cannot be
  answered (`IsThresholdGateAvailable() == false`) marks the technique blocked, and then each
  resource is read where it rests: mana plentiful (Life Tap, Evocation and Innervate wait for
  the readable `starved` branch), rage empty (no Heroic Strike or Cleave rage dumps; Bloodrage
  still fires), the player's health full. Energy and the target's health keep "no opinion"
  (Adrenaline Rush still fires; the game's own usability decides Execute). A one-off unknown
  read keeps "no opinion". Chosen by simulation (`forever_sim_bench.py --blocked-thresholds`,
  every tree at levels 20, 40 and 60, 276 scenarios, mean kill-time change against normal):
  every condition open +7.5% (casters +12 to +37%), every condition not met +5.4%
  (Marksmanship +27%, Retribution +18%, Fury +18%), health and power read full +2.7%
  (warriors +15%), this rule +0.5%. Re-run 2026-11-27 after the adversarial review fixed the
  bench (`starved` read live, `required` gates not met when blocked, queue placement) and the
  simulator (Ice Lance by rank): this rule +0.3% mean. The caster elite worst case (+19 to
  +23%) was the bench reading `starved` as always false; it is now 0 to 2%. The one real cost
  is Feral (+8%, worst +14%): Shifting Power's energy condition is `required`, so it never
  fires while blocked. The pet-heal cue needs a positive read. Validate says percentage Hold
  Until settings cannot hold.
  Lost with no replacement: execute-range ordering, the fight-ending guard, the global
  cooldown look-ahead (more first-slot changes), the reserve-for-priority hold, the drink
  suggestion and efficiency mode.
- **Cooldown Manager blocked.** Every viewer read is protected: an erroring frame is "no
  answer", never a failed queue build. A viewer's "inactive" counts only after one of its
  items has read active this session, so a viewer frozen or never wired up cannot report
  every aura down (which would re-offer DoTs and buffs right after each cast). Fallbacks:
  target DoTs and debuffs on our cast plus data duration with miss and immune matching; our
  own buffs on form, swing speed, remembered expiry, then cast plus data duration. A creature
  wrongly learned immune is forgotten when our cast on it lands with no immune result, not
  only when the icon shows the DoT. Procs we never cast have no cast to time from, and the
  queue does not give an unreadable proc window "no opinion": on Forever an entry whose
  top-level positive buff condition is not confirmed up (`HasPositiveBuffGate`), like a
  `delegated` entry, sorts after every entry the queue can time (`leadBarred`,
  `LEAD_BARRED_PENALTY`). That is already how an untracked proc behaves with the Cooldown
  Manager working, since nothing else reads such a buff in combat; a block extends it to procs
  the player tracks there. What lifts such an entry is the game's button glow
  (`IsSpellProcced` puts a glowing spell in the proc bucket, `ProcGateBlocks` cannot hold it
  back; Procs first is on by default and adds glowing procs by itself). Glow matched the proc in
  Retail testing (maintainer, 2026-11-27); on Forever the standard capture records glow events
  but none has been seen yet. Simulated after the review's fixes (`--placement`, 276
  scenarios), the queue's placement against proc entries leading while their proc is up (a
  glow or a tracked proc): Arcane 38% slower (worst 13 to 58%), Marksmanship 4% faster (its
  gated Sniper Shot never fires in the simulator, which lacks Rapid Killing), Frost 4% and Fury
  3% slower, every other tree unchanged. So for Arcane the glow, or tracking Missile Barrage in
  the Cooldown Manager, is worth about a third of kill time; a mage capture should confirm the
  glow on Forever. Superseded: an earlier version of this section said "no opinion stays" from
  a bench arm that did not match the queue, and its Arcane 20 and Frost 40 gains (-30 to -40%)
  were artifacts (the simulator's Ice Lance used its level 60 damage at every level; Arcane
  Missiles spam won only because the bench does not charge mana). Still uncovered: "not during" conditions on a proc that lights
  no button (Clearcasting). Accepted: procs we never cast lose their ordering and
  their "not during" conditions; shields and seals used up early (Ice Barrier, Shield Block,
  seals if Judgement consumes them) read up until their data duration ends; dispels and early
  fall-off are unseen until the timer ends.

## Other high-value API findings

| Item | Opportunity | Required verification |
|---|---|---|
| `UnitHasEffectivelyTankAura("player")` | Better tank context alongside assigned role | [Blizzard's role helper][tank] uses it first. Identity secrecy applies; measure form/stance/aura transitions. Never override player configuration. |
| `C_Spell.IsActiveSpell(id, unit)` | Direct active-toggle state, possibly replacing a heuristic | [Contract][toggle] explicitly covers toggles and carries aura/identity secrecy. Not a general buff-presence API or bypass. |
| Pet happiness and food compatibility | Out-of-combat hunter feeding reminder | Implemented 2026-11-16 (`DefensiveEngine` `AppendPrecombatPetFeed`): saved hunter captures read `C_PetInfo.GetPetHappiness` plain (level 3 at 125% damage, 1 at 75%), and nil without a hunter pet. Feed Pet is offered out of combat below happy, not while the pet eats (effect 1539). Still open: diet and inventory (no check that suitable food is in the bags). |
| `UnitHealthPercent(..., usePredicted=true, curve)` | Compare a behavior-specific predicted-health threshold with the existing actual-health gate | Source exposes the switch but does not define the prediction horizon/composition here. Current JustAC deliberately passes false. Do not call this incoming-heal coverage or replace current health bands without measurement. |
| Duration predicates | Potentially simplify the scratch-Cooldown reader | `HasSecretValues` is contracted NeverSecret; `IsActive`/`HasExpired` are not. Existing Retail evidence records secret `IsZero`. Re-test only a concrete client/build difference, not absence of annotations. |
| Event-timed `isOnGCD` | More reliable readiness evidence | [Field documentation][spellshared] says not to trust it except when responding to `SPELL_UPDATE_COOLDOWN`. Compare event-time and ticker-time transitions before changing shared readiness. |

## Closed routes and false positives

- **AuraContainer is display-only.** Its Shown state is explicitly secret and its
  preallocated pool masks aura count. Do not try to read count/visibility back
  into a queue gate. See the [hard limit](AURA_CONTAINER_12.1.md#the-hard-limit-display-only-permanently).
- **Direct secret-boolean reads remain closed unless independently measured plain.**
  `SetAlphaFromBoolean` renders one; it does not promise a readable alpha or
  shown-state result. Never pass a boolean directly to the numeric zero-gate.
  The engine numeric-selector composition in the [research log](FOREVER_COMBAT_SIGNALS.md#highest-value-new-angle-an-engine-selected-numeric-boolean) is a separate, unverified test.
- **Secret-argument annotations are not call-access permission.**
  Inspect `Requires*`, `HasRestrictions`, result secrecy and actual taint behavior
  separately. A callable function can still return a secret or no result.
- **`UNIT_COMBAT` lacks attacker/spell attribution** and its amount is explicitly
  secret. Feedback alone cannot prove our DoT landed or identify a reactive proc.
- **Combat Audio Alerts cast speech has no persistent interruptibility verdict**
  in the inspected `ProcessCastState` path. Do not hook its secret-processing
  methods or invert speech timing into hidden cast information.
- **Shared curse-family activity does not distinguish its members.** The previous
  Forever capture found secret instance identity. Do not resurrect tooltip/aura
  identity reads just because the family entry's active state is plain.
- **A plain value can still be stale.** Hidden UI, pooled items, disabled CVars,
  unit replacement, delayed updates and edit previews need explicit checks.
  Never write fields or replace handlers on Blizzard's secret-processing frames.

Older sections of [FOREVER_PROBE_PLAN.md](FOREVER_PROBE_PLAN.md),
[AURA_IDENTITY_12.0.md](AURA_IDENTITY_12.0.md) and
[SECRET_VALUE_THRESHOLD_GATES.md](SECRET_VALUE_THRESHOLD_GATES.md) contain
historical hypotheses or earlier-build access results. In particular, a remembered
plain aura instance does not authorize a new denied aura call. The recorded
secret `IsZero` result in the [signal matrix](12.0_COMPATIBILITY.md) is evidence;
an unannotated method in generated docs is not contrary evidence.

[action]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_APIDocumentationGenerated/ActionBarFrameDocumentation.lua#L1035
[overlay]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_APIDocumentationGenerated/SpellActivationOverlayDocumentation.lua#L28
[spellshared]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_APIDocumentationGenerated/SpellSharedDocumentation.lua#L19
[swing]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_APIDocumentationGenerated/SwingTimerDocumentation.lua#L10
[tank]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_SharedXML/UnitUtil.lua#L109
[toggle]: https://github.com/Gethe/wow-ui-source/blob/9dc84f0d3bbae1768ac3405b3716000bd93eda06/Interface/AddOns/Blizzard_APIDocumentationGenerated/SpellDocumentation.lua#L659
