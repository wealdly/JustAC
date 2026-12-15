# Documentation index

Use this as a router, not a reading list. Read the relevant section of one
reference first; inspect code/source when implementation facts are needed.
Current version, interfaces and load order live in [JustAC.toc](../JustAC.toc);
module versions, constants, exports and cache invalidation live in code.

## Working references

| Question | Read |
|---|---|
| Contributor rules | [AGENTS.md](../AGENTS.md) |
| Player features, configuration and source credits | [Project README](../README.md) |
| CurseForge description copy | [CurseForge_JustAC.md](CurseForge_JustAC.md) |
| Shared Retail/Forever rules | [CLIENT_COMPAT.md](CLIENT_COMPAT.md#rules) |
| Lua static checks | [DEV_TOOLING.md](DEV_TOOLING.md#lua-static-analysis) |
| Offline regression tests | [DEV_TOOLING.md](DEV_TOOLING.md#regression-tests) |
| Runtime test sync | [DEV_TOOLING.md](DEV_TOOLING.md#runtime-test-sync) |
| Data refresh | [DEV_TOOLING.md](DEV_TOOLING.md#two-client-update-check-and-refresh) |
| Core principles for lists and queues; refining a Forever list: rules, evidence grades, open candidates | [FOREVER_DPS_PRINCIPLES.md](FOREVER_DPS_PRINCIPLES.md) |
| Forever list sources, generator, damage-only queue and gates (sections 5 to 7 are current; the rest is the 2026-10-07 design) | [FOREVER_ENGINE_DESIGN.md](FOREVER_ENGINE_DESIGN.md#5-data) |
| Forever priority lists, interrupt and soothe tables | [DEV_TOOLING.md](DEV_TOOLING.md#changing-a-forever-priority-list) |
| Forever rotation guides (launch summaries per tree) | [forever-guides/README.md](forever-guides/README.md) |
| Every settings control: where it sits, what it saves, defaults per client (generated: `python tools/gen_options_map.py`) | [OPTIONS_MAP.md](OPTIONS_MAP.md) |
| Lua patterns, modules, options and compile limits | [STYLE_GUIDE_JUSTAC.md](STYLE_GUIDE_JUSTAC.md#module-system-libstub); read only the needed section |
| Secrecy and combat signals | [Current combat-signal reference](FOREVER_COMBAT_SIGNALS_REFERENCE.md) first, then the relevant topic below; [12.0 signal notes](12.0_COMPATIBILITY.md#combat-safe-signal-reference) are historical and must be reverified |
| Aura call denial and engine-driven display | [AURA_CONTAINER_12.1.md](AURA_CONTAINER_12.1.md) |
| Specific aura identity and measured dead ends | [AURA_IDENTITY_12.0.md](AURA_IDENTITY_12.0.md) |
| Duration readiness | [SECRET_VALUE_READINESS_PROBE.md](SECRET_VALUE_READINESS_PROBE.md) |
| Health/power/duration/stack thresholds | [SECRET_VALUE_THRESHOLD_GATES.md](SECRET_VALUE_THRESHOLD_GATES.md), especially The Scope Rule |
| Assisted Combat API | [ASSISTED_COMBAT_API_DEEP_DIVE.md](ASSISTED_COMBAT_API_DEEP_DIVE.md) |
| Macros and binds | [MACRO_PARSING_DEEP_DIVE.md](MACRO_PARSING_DEEP_DIVE.md) |
| Click protection | [CLICK_HARDWARE_EVENTS.md](CLICK_HARDWARE_EVENTS.md) |

These are references, not promises that every old statement applies to the
installed client. Use dated/contextual evidence and matching-client source;
update the owning reference when a measurement changes a conclusion.

## Active research, not verified behavior

[FOREVER_COMBAT_SIGNALS.md](FOREVER_COMBAT_SIGNALS.md) is the research log: the temporary
shared capture, dated measurements, open experiments and the interrupt/CC review. Current
consumers, fallbacks and closed routes are in the
[current reference](FOREVER_COMBAT_SIGNALS_REFERENCE.md). The numeric-selector boolean bridge and other new
candidates still require in-game controls on each client.

Do not promote a candidate because a mock passes, an API is callable, or a single
false/empty sample is plain. Require repeated positive/negative transitions,
liveness, correct subject and explicit unknown/error handling.

## Historical plans and research

Open these only for a named question, prior decision or contradictory evidence.
They are not task queues or current implementation inventories. They are kept
local only (listed in [.gitignore](../.gitignore)), so a fresh clone does not have them,
except the tracked FOREVER_CONSOLE_COMMANDS, INSIGNIFICANT_TARGET_PLAN and UI_REPLACEMENT_COMPAT_PLAN.

| Document | Scope / caution |
|---|---|
| [12.0_COMPATIBILITY.md](12.0_COMPATIBILITY.md) | Historical launch-era status and signal notes; claims and code suggestions require current verification |
| [FOREVER_PROBE_PLAN.md](FOREVER_PROBE_PLAN.md) | Early port probes and dated captures; old branch/status assumptions |
| [PROBE_PLAN_68887.md](PROBE_PLAN_68887.md) | Build-68887 hypotheses; current interrupt/CC corrections are in active research |
| [MIDNIGHT_POST_LAUNCH_RESEARCH.md](MIDNIGHT_POST_LAUNCH_RESEARCH.md) | Launch-era API research, with some later corrections |
| [AURA_DETECTION_ALTERNATIVES.md](AURA_DETECTION_ALTERNATIVES.md) | Earlier aura techniques; later denial/identity references take precedence |
| [FOREVER_DEAD_CODE.md](FOREVER_DEAD_CODE.md) | Historical inventory, not permission to delete shared Retail paths |
| [FOREVER_CONSOLE_COMMANDS.md](FOREVER_CONSOLE_COMMANDS.md) | Macro conditionals, handler-less slash commands and console names the Forever client reports; untested leads |
| [PRIORITY_AUDIT_2026-07-19.md](PRIORITY_AUDIT_2026-07-19.md) | Single-pass audit with unverified findings; leads only, not current task guidance |
| [HEAL_MODE_PLAN.md](HEAL_MODE_PLAN.md) | Design proposal, not proof that listed features are absent or implemented |
| [KILL_TIME_ESTIMATE_PLAN.md](KILL_TIME_ESTIMATE_PLAN.md) | Design proposal (2026-11-26): graded expected kill time and one damage-over-time payback rule; the estimate is built display only ([KillTime.lua](../KillTime.lua), shown in `/jac why`), no queue rule reads it |
| [INSIGNIFICANT_TARGET_PLAN.md](INSIGNIFICANT_TARGET_PLAN.md) | Design proposal (2026-12-01): no setup presses on a mob that dies in a quarter of an even kill; the band is computed display only; nothing skips or gates on it |
| [SAFE_LEAD_PLAN.md](SAFE_LEAD_PLAN.md) | Ordering rationale; verify actual queue behavior in code |
| [UI_REPLACEMENT_COMPAT_PLAN.md](UI_REPLACEMENT_COMPAT_PLAN.md) | Compatibility plan for a full UI-replacement suite (2026-09); Phase 1 implemented, nothing exercised in game; verify in code |
| [ASSISTED_COMBAT_DATA_PLAN.md](ASSISTED_COMBAT_DATA_PLAN.md) | Data-audit history; read tools for current output and flags |

## Maintenance

- Keep durable rules in the root instructions, operational detail in its owning
  reference, and dated evidence in research. Link instead of duplicating tables.
- Do not maintain copied module versions, warning totals, file counts, API
  exports or current build labels. Verify the source of truth when needed.
- Preserve historical measurements with their client/build/context; mark stale
  conclusions rather than silently treating them as current.
- Documentation and contributor instructions are excluded from addon packages
  by [.pkgmeta](../.pkgmeta). Package exclusion does not mean Git exclusion.
