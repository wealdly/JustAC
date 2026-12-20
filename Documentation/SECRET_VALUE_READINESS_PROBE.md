# Secret-Value Readiness Probe (WoW 12.0)

**Status:** in use as of 2026-07-07, validated in combat on Feral Druid.
**Underpins:** the SimC gate layer (cooldown / buff-window / dot conditions) that
refines Blizzard's Assisted Combat fixed queue.

> **Closed on Retail 12.1.7 (build 71240, 2026-12-02).** `Cooldown:IsShown()` came back a secret
> boolean after `SetCooldownFromDurationObject`, and the branch on it threw in `IsSpellOnCooldown`.
> The generated API docs did not change; only play showed it. `DurationObjectActive` now treats a
> secret shown state as no answer and asks `IsDurationBelowSeconds(durObj, 0.1)`
> ([threshold gates](SECRET_VALUE_THRESHOLD_GATES.md)); `IsSpellOnCooldown` then falls back to the
> `isActive` and `isOnGCD` flags. Where the widget still answers plainly it is used as before.
> Measured in combat on 71240 (`/jac inspect threshold durprobe`, druid, 10:48): the widget secret for all six
> spells, `isActive` plain (true for Thrash and Lunar Beam, false for the rest), so the last step
> works. Measured again at 10:50 with the gate printed: Thrash `isActive=true`, `isOnGCD=nil`, gate
> "ready". At 10:57 the gate agreed with the flags for all six spells (Thrash and Lunar Beam on
> cooldown), and a known secret zero read empty, so the gate works on 12.1.7. The one disagreement is
> unexplained; the last 0.1 s of Thrash's cooldown, which the gate counts as over, would do it.
> `IsSpellOnCooldown` asks the flags first on Retail, the gate under a running GCD (not captured
> yet), then the player's own cast plus base cooldown. `IsSecretZeroReadable()` guards the gate.
> `GetAuraDuration` is denied in combat (it throws), as documented since 12.1.0.

> This technique relies on engine behaviour that is almost certainly *not* an
> intended public contract. Assume Blizzard may close it in any patch. This doc
> exists so a future maintainer can recognise the closure, prove it with one
> command, and fall back cleanly.

## The problem

In 12.0, combat turns resources, aura durations, aura stacks, and **cooldown
remaining** into *secret values*: `issecretvalue(v)` is true and the value cannot be
read, compared, or branched on. A rotation helper that wants to gate an ability on
"is this on cooldown?" or "is my buff up?" has no readable number to test.

## The technique

A `DurationObject` (from `C_Spell.GetSpellCooldownDuration`,
`C_UnitAuras.GetAuraDuration`, etc.) carries a *secret* remaining time. But when it is
fed to a native **Cooldown** widget via `SetCooldownFromDurationObject`, the engine
drives that widget's **shown state** from the duration, and `Cooldown:IsShown()` is a
plain widget boolean - *not* a secret value. So we recover a branchable
"active / not active" without ever touching the secret number.

```lua
-- BlizzardAPI/CooldownTracking.lua : WidgetShown (called by DurationObjectActive)
scratchCooldown:SetCooldownFromDurationObject(durObj)   -- engine drives shown state
local active = scratchCooldown:IsShown()                -- plain boolean
scratchCooldown:SetCooldown(0, 0)                        -- reset for reuse
```

The scratch frame lives under a **hidden** holder so it never renders. Each probe
sets -> reads -> resets, so the read always reflects the duration object just fed in.

### What we get / don't get

- **Get:** the boolean "on cooldown?" / "aura active?" - enough to evaluate a gate.
- **Do NOT get:** the remaining *time* (still secret) **by this route**. See below.

> **SUPERSEDED 2026-08-10 for thresholds.** This section used to say `dot.remains < N`
> was out of reach. That is true of the shown-state boolean here, but a *threshold* on
> the remaining time IS now reachable - the engine evaluates a curve against the secret
> duration and the zero-gate reads the result. `EvaluateRemainingDuration` even takes
> seconds directly. See
> [SECRET_VALUE_THRESHOLD_GATES.md](SECRET_VALUE_THRESHOLD_GATES.md).
> The exact number remains out of reach, deliberately - see that doc's scope rule.

### Where it's used

- **cd gate** - `BlizzardAPI.IsSpellOnCooldown(id)` via
  `GetSpellCooldownDuration(id, true)` (the `true` excludes the GCD, so "on a real
  cooldown" is distinguished from "just the GCD").
- **totem slots and the GCD** - `IsTotemSlotOccupied` (`GetTotemDuration`) and the GCD
  readers in `BlizzardAPI/CooldownTracking.lua`.
- No longer used for buff windows or DoTs: `GetAuraDuration` is denied while auras are secret (12.1.0), so
  `IsBuffWindowActive` reads form, the Cooldown Manager, swing haste, aura presence, then the
  cast window, and `DotTracker` uses the [threshold gates](SECRET_VALUE_THRESHOLD_GATES.md).

## Verifying it (and detecting closure)

`/jac inspect threshold durprobe [spell]` dumps the probe next to the numeric API. In combat the
numeric `startTime` reads **SECRET** while the probe still reads correctly:

```
Cooldown (ignore-GCD duration object -> IsShown):
  Tiger's Fury (5217)   probe=ON-CD   startTime SECRET   isActive=true   secrecy=2
  Rip (1079)            probe=ready   startTime SECRET   isActive=false
Self-buffs present (aura duration object -> IsShown):
  Tiger's Fury (5217)   probe=ACTIVE
```

**Run this after every patch.** If the technique has been closed you will see one of:

- `probe=nil` everywhere -> the API surface changed (`SetCooldownFromDurationObject`
  gone/renamed, or `GetSpellCooldownDuration` no longer returns a duration object).
- probe **disagrees** with reality (ON-CD when ready, or never ACTIVE) -> the engine
  stopped driving the widget's shown state from the duration, or `IsShown()` itself
  became secret-tainted.

## If Blizzard closes it - fallbacks (in order)

1. **`C_Spell.GetSpellCooldown(id).isActive`** - a separate boolean that is
   **NeverSecret** (readable in combat, validated 2026-07-07). Cheapest cd-ready
   signal, but it does not distinguish a real cooldown from the GCD, so it is coarser
   than the ignore-GCD probe. In use on Retail since 12.1.7, with `isOnGCD` (see the note at the top).
2. **`C_Secrets.GetSpellCooldownSecrecy(id)` / power-secrecy predicates** - ask the
   engine up front which inputs are secret this combat and take the readable path
   where one exists (not every spell/spec is secret).
3. **Local cast-time + duration DB** - the approach this replaced. Time each window
   from `UNIT_SPELLCAST_SUCCEEDED` and look the length up in a generated
   `Data/AuraDurations.lua`. The generator is retained at `tools/gen_aura_durations.py`;
   the runtime tracker is recoverable from git history (removed 2026-07-07 in the commit
   that introduced this probe). Approximate - drifts, can't see external refreshes - but
   needs no probe.
4. **Pandemic-pool hook** - for `dot.refreshable` specifically, hook OnShow/OnHide of
   Blizzard's CooldownViewer pandemic-icon pool frames, which the engine shows exactly
   on real pandemic enter/exit. Turns a secret threshold into an event edge.
5. **Delegate to AC** - fail open. Drop the gate and let the ability surface in priority
   order; Blizzard's Assisted Combat pick (position 1) still reads the real state
   engine-side, so the queue degrades to "AC order" rather than breaking.

## Related engine techniques (secret-safe toolbox)

Surveyed from native-frame trackers; useful if new secret-value problems appear:

- **`StatusBar:SetTimerDuration(durObj, ...)`** - engine-driven bar fill/drain from a
  duration object; motion is computed engine-side, never resampled in Lua.
- **`C_DurationUtil.CreateDurationTextBinding()`** - binds a FontString countdown to a
  duration object, so the number ticks without the addon reading the remaining time.
- **StatusBar threshold fill** - `SetMinMaxValues(n-1, n)` + `SetValue(secretValue)`:
  below N fills 0% (bar hidden), at N fills 100% (bar shown). A native "resource >= N" /
  "at max stacks" *display* detector - but visual only; you cannot branch on it, so a
  resource gate still delegates to AC.
- **`AssistedCombatManager.lastNextCastSpellID`** - Blizzard's already-computed pick as a
  plain table field; read it instead of calling `GetNextCastSpell` on a ticker to avoid
  taint/throttle.
