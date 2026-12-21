# Client compatibility: retail and WoW Forever in one addon

Goal: one branch, one release, both clients. The shared engine (queue, renderer, gates,
trackers, options, probes) is most of the addon; what differs is data and a short list of
client behaviours. Separate branches would turn every shared fix into a merge, so they are
not the plan.

## Rules

1. **One client predicate.** `SpellDB.IsForever()` (and `BlizzardAPI.IsForever()`, which
   delegates). `BlizzardAPI.HasGamePick()` is derived from it (`not IsForever()`): use it
   where the question is whether Assisted Combat supplies a pick. Nothing else tests the client.
2. **Gate where everything routes through.** A guard in the one function every consumer
   reaches (example: `RotationImport.RegisterForever`) beats a guard at each caller, and it
   survives regenerating the data.
3. **Data per client, one gate per file.** `Data/Forever/Defaults.lua` returns unless Forever;
   `Data/Forever/Rotations.lua` registers through the gated `RegisterForever`. Shared tables
   are merged into, never replaced, and retail never builds `<CLASS>_F` keys.
4. **Retail behaviour stays exactly as before unless a change is meant for both.** Universal
   changes must be intentional; client-specific changes are gated.
5. **The same id can be a different spell.** Shared tables keyed by Retail ids (interrupts,
   soothes) apply on Forever too: 99 is Demoralizing Roar there, 5938 Shiv has no dispel,
   and the GCD dummy 61304 does not exist (`BlizzardAPI.GetGCDReferenceSpell()` reads
   1283885 there instead). Retract or replace such ids in the Forever
   defaults, and check a shared id against the Forever data before relying on it.
6. **Every leak is a test.** `tools/test_forever_defaults.py` loads the real SpellDB,
   RotationImport, Forever lists and Forever defaults as retail and asserts nothing Forever
   registers there. `tools/test_forever_dots.py` checks the DoT tracker on both clients.
7. **Pick a signal by whether it reads, not by client.** Use each client's reads while they
   work, but give every one a fallback that answers unknown, never a wrong verdict, when it
   closes. A read Retail loses is expected to close on Forever too: test the Forever path with
   it closed in the same change (example: [threshold fallbacks](SECRET_VALUE_THRESHOLD_GATES.md#if-blizzard-closes-it---fallbacks-in-order)).
8. **Saved-data keys differ by client and by AceDB version.** Retail: `Name - Realm`. Forever:
   `First Surname` from AceDB 38, `First - Realm` up to 33 (36 and 37 briefly used the ruleset
   name). LibStub shares the newest copy, so another addon could switch the key before JustAC
   bundled 40. The library carries nothing over; `CarryOverForeverKey` in `JustAC.lua` copies
   the `First - Realm` entry once. A library update that changes the key again needs the same
   check: `tools/test_acedb_keys.py` runs the bundled file.

## Current workflow

- Combat signals: the [current reference](FOREVER_COMBAT_SIGNALS_REFERENCE.md) lists
  existing bridges; the [research log](FOREVER_COMBAT_SIGNALS.md) holds unverified next
  experiments. Source
  annotations alone are not combat validation.
  The [2026-11-18 mob-profile capture](FOREVER_COMBAT_SIGNALS.md#6-target-profile-and-kill-time-probe-2026-11-18)
  recorded plain GUIDs in and out of combat on two Forever NPC types; maximum
  health remained secret in both states. Older Retail GUID restrictions must
  not be treated as a universal Forever rule. Every read still needs call and
  secrecy guards; dungeon/group behavior was not established by that capture.

- Prefer existing capability helpers; this document does not prescribe a new
  capability module or client-specific TOC split.
- Use the [two-client refresh workflow](DEV_TOOLING.md#two-client-update-check-and-refresh)
  for source/data checks and authorized deployment verification.

## Forever rotation source review

The current vendored source and local adaptations are described under
[Lists](FOREVER_ENGINE_DESIGN.md#lists); pinned revision and license live with
`tools/forever-apl-src/`. Local healer pins live in `tools/simc-apl-forever/`.
Check those inputs and the current generator before interpreting the old design.

When evaluating alternatives, verify client/level/talent coverage, priority-list
semantics, maintenance, reproducibility, license and redistribution terms.
Compare actual imported decisions against supported live signals and general
play scenarios. Do not adopt Retail IDs/assumptions, infer unknown combat state,
or claim optimal execution from a simulator result. Document attribution,
revision and adaptations before adoption.

Future rank handling must account for intentional downranking for utility
effects, not only maximum damage. See
[intentional downranking](FOREVER_ENGINE_DESIGN.md#intentional-downranking-future-requirement)
before changing rank normalization or explicit player spell selection.

## Historical: review of 2026-10-07 (branch `forever` vs its base 4b0a2f1)

Kept for provenance. The `forever` branch has since merged into `main`; read current code,
not this table, for present behavior.

Fixed - retail behaviour that had changed by accident:

| What | Effect on retail | Fix |
|---|---|---|
| Forever rank chains registered on retail | 131 retail spell ids resolved through Forever ranks (displayed rank, static lookups, override resolution, saved-setting matching; Polymorph resolved to Polymorph: Pig) | `RegisterForever` returns unless Forever |
| DoT hit check (UNIT_COMBAT) on retail | Any miss within 0.4s of a DoT cast - our white swings, a party member's parry - wiped the DoT's timer; any IMMUNE flagged it sunk for the fight | Registered on Forever only |
| Per-target DoT records on retail | PvP targets (plain GUIDs) had records restored across swaps | Forever only |
| Remembered buff expiry on retail | A buff consumed early read as up until its old expiry | Forever only |
| Rotation rebuilt on every bar change | Wasted work on retail | No-game-pick only |
| "Wasted presses last" sunk ordering | Retail's sunk tail reordered | No-game-pick only |
| Maintained-buff aura ids in the latch index | Extra latch keys on retail | Forever only |
| `/startattack` counted as a macro command | `/startattack` + `/cast X` scored X as the second command, changing which macro supplied the hotkey | Attack lines no longer move the count |
| Unbound button's slot pre-empted the hotkey search | A bound copy reachable only through a transform was missed | The unbound slot is used only when no bound button is found |

Fixed - Forever-side bugs found on the way: oversized rank chains (every nameless spell of a
class collapsed into one 100+ "rank" chain), the Cooldown Manager lookup sharing state with
maintenance-slot entries, and two `x and x.f()` expressions that read a missing module as
"down".

Intended universal changes (apply on both clients):

- `C_SpecializationInfo.*` instead of the deprecated globals (aliases on retail).
- Queue icons tint by usability out of combat too.
- An unbound button's slot answers usability, range and cooldown.
- `/startattack` in a macro maps to Attack; Attack hides while auto-attacking.
- Attack also hides behind a lead whose hotkey macro contains `/startattack` (that press
  starts the swing); Attack as the lead stays. `/jac inspect validate` lists ranged spell
  macros with `/startattack` when a wand or Auto Shot is known: each press stops the auto-repeat.
- Saved settings (blacklist, pins, holds, hotkey overrides) match across ranks (a no-op on
  retail).
- Priority-list tie order keeps the incoming order.
