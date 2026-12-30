# JustAC - Just Assisted Combat

A World of Warcraft addon that shows what to press next, with your keybinds, so you can follow a good rotation without hunting for buttons. It runs on Retail and on WoW Forever from the same download.

- **Retail:** by default the first slot is Blizzard's Assisted Combat pick, and the queue after it follows the priority you choose.
- **WoW Forever:** there is no Assisted Combat, so JustAC builds the whole queue from a priority for every class and talent tree.

## Installation

1. Install from [CurseForge](https://www.curseforge.com/wow/addons/just-assisted-combat), or extract to `Interface\AddOns\JustAC`.
2. Retail only: turn on Assisted Combat in the Game Menu, Edit Mode, Combat section.
3. Type `/jac` to open the options.

## Features

### Where it shows

- **Main Queue:** a panel you drag by its handle, or dock to the target frame. Icon count, size, spacing and direction are yours to set.
- **Nameplate Queue:** the same queue on your target's nameplate, with its own settings. It shows only while that nameplate is on screen, so keep the Main Queue on too if you want it everywhere.
- Run either or both. **Show in** picks the content each appears in: open world, delves and scenarios, dungeons, raids, PvP.
- Optional player, pet and target health bars, and a resource bar with segments for combo points, runes, chi, holy power, soul shards or essence.

### Damage queue

- **Priority:** on Retail the queue follows the game's order, the SimulationCraft order or your own list; on WoW Forever, your talent tree's priority or your own list. Either way it adapts to the fight: area abilities rise for a pack, procs come first, and abilities you cannot use right now (out of range, wrong form, missing their proc) move back.
- **Damage over time** steps back while it ticks and returns as it runs out.
- **Burst-Ready Cue:** your major cooldown glows orange and moves up when a burst window is called for, not just when it is off cooldown. You can edit which cooldowns get it on the DPS Queue tab, under Burst.
- **Gap-Closers:** melee get an azure movement cue when the target is out of reach.
- **On the Move:** while you keep moving, attacks you can cast on the move go ahead of spells that need you to stand still. On by default for ranged and healers, and for every class on WoW Forever.
- **Town Mode** (off by default, under Display > Main Queue): in a city or inn, with no enemy targeted, the first icon shows a speed ability you can use, and your normal queue follows it: Travel Form, Ghost Wolf or Sprint, and on WoW Forever also Dash in Cat Form, Aspect of the Cheetah and the Skysight racial. Missing class buffs, such as Mark of the Wild or Arcane Intellect, are offered there too, in the defensive row.
- **Fishing** (WoW Forever): with a fishing pole in hand, Fishing leads the queue while you stand still out of combat with no enemy targeted, after a lure from your bags when the pole has none. Hide Fishing to turn it off.
- **Rotation Guide** (WoW Forever, shamans for now): a page to read at your own pace, listing what to press for one enemy and for a pack at your level, with the reason on hover. Open it with `/jac guide` or from the right-click menu.
- **Mana Conservation:** against a single enemy, a free attack can lead ahead of a mana-costing one when your mana is running low. Off by default on Retail, Solo Only on WoW Forever.
- **Prioritize Your Own Targets** (off by default): enemies other players tagged that are not fighting you stop counting as extra targets. On WoW Forever, long cooldowns and burst also wait for an enemy you get credit for, and damage over time is held on enemies others tagged. Openers are never held.
- A suggested spell that is on none of your action bars dims and reads "drag": drag its icon onto a bar to place it (out of combat, panel unlocked), or right-click it to stop the reminder.
- On WoW Forever, an attack that must come from behind, such as Shred or Backstab, reads "flank" and waits second until one lands. Then it leads until the enemy looks at you again.
- A dot marks abilities you can cast while moving, and optionally abilities that do not trigger the global cooldown. Spells, trinkets and on-use items are all supported. While you cast, every icon but the first greys out; a channel greys them all.

### Your own list

- The **DPS Queue** tab shows each order as a list, one line per ability with what it waits for. Looking at a tab never changes the queue; **Use This Order** does, and a green dot marks the one in use.
- Start your own list with **Copy to My List**, then drag rows to reorder, click a row for its settings, and undo your last ten changes. When your abilities change, **Update My List** adds the new ones without reordering.
- **Order** decides how strictly the queue follows the list: **Adapt to the fight** (default), **My order, unavailable last**, or **Exactly as written**.
- Per ability: **Always Show** keeps it from being filtered out, and **Hold Until** keeps it at the back until it is fully charged (except with Exactly as written).
- **Who leads** (Retail): the first slot is the game's pick by default. **Fill the gaps** lets the queue use it only while the game has nothing to suggest; **Replace with my list** gives it to your list's first ready ability. On WoW Forever your list always leads.
- Talent variants of an ability are recognised, so a list survives a talent swap.
- **`/jac why <spell>`** explains why an ability is or is not showing right now.

### Disruption slot

The slot before the damage queue, for anything that stops what the enemy is doing. Each part can be turned on or off.

- **Interrupts** when your target casts something you can interrupt.
- **Crowd control** on unimportant casts, saving your interrupt for dangerous ones. It knows which crowd control works on which creature type and remembers immune targets.
- **Enrage cleanses** (Soothe, Tranquilizing Shot, Shiv and the like) with a cyan glow.
- Works with the default nameplates and with nameplate addons that keep a compatible cast bar.

### Defensives

- **Your defensive list:** self-heals and major cooldowns in one list with defaults for every spec. Pet summon, revive and heal have lists of their own.
- The order follows how much trouble you are in: damage reduction while you take damage, big heals after a real hit, immunities only when you are close to dying.
- **Emergency heals wait until you need them:** immunities, big instant heals and potions sit at the end with a WAIT tag while you are healthy. Set a button's Wait until below to Never to keep it live. Damage-reduction cooldowns stay live, since a wall is pressed before the hit lands.
- **Help Your Group:** party-wide cooldowns (Rallying Cry, Darkness, Anti-Magic Zone and the like) when the group could use them.
- Picks your best healing potion, holds absorb shields while they last, and shows form-locked druid defensives only in that form.
- **Sustain slot**, for what keeps you contributing:
  - **Tank Mitigation Buff** (Retail): your mitigation buff (Ignore Pain, Shield of the Righteous, Ironfur, Demon Spikes, Bone Shield) with its time left and a warning before it drops. Keep Blizzard's Cooldown Manager on with its Tracked Bars visible in Edit Mode for exact timing. Brewmaster is not covered yet.
  - **Crowd Control Escape** (experimental, opt-in): while you are stunned, rooted or feared, the button that breaks it, if you have one ready.
  - **Pet Heal Reminder** (Hunters, and Warlocks on WoW Forever): your pet heal when your pet is badly hurt, in combat too.
- A caution triangle marks a defensive or heal that would take you out of your form, such as Regrowth in Bear Form.

### Healers

JustAC is not a healing addon; keep yours. It covers the other half of the job:

- A damage priority for every healer spec, with your heals filtered out, so the time between heals still does damage.
- **Hide Melee Suggestions** (per spec, opt-in) for healers who stay at range.
- **Group heal suggestions:** area heals when several allies are hurt, and your biggest save (Tranquility, Aura Mastery, Healing Tide, Divine Hymn and the like) when the group is in serious trouble.

### Preparation

Out of combat, the defensive icons show what you are **missing but own**, as icons you can click:

- Flasks, food, augment runes, weapon enchants, poisons, shields, imbues and group buffs. A group buff is offered again when a party member is missing it.
- Class preparation: on Retail, your spec's druid form, Shadowform and Paladin weapon rites; on WoW Forever, Righteous Fury, Shadowform, Moonkin Form, Battle Shout, a missing Paladin seal or a missing aspect. Form reminders never replace an active form or ask you to shift while mounted.
- A self-heal reminder when you are hurt between pulls (on by default). On WoW Forever it can also offer food or a bandage, and your best drink when your mana is low; it never repeats what you are already eating or drinking.
- On WoW Forever, a cure when a poison, disease, curse or magic effect on you is one you can remove. A click casts it on you.
- Timed buffs are offered again out of combat once they could run out during your next fight.
- Covers every expansion's consumables, so levelling characters are covered too.

### Keybinds and overrides

- Finds your keybind for every suggestion across all action bars, including macros with conditions and transformed spells. Gamepad button icons for Xbox, PlayStation and generic controllers.
- Right-click an icon (out of combat, panel unlocked) for its menu: your own key label, never suggest this, lock the panel, options. Icons flash when you press their key.
- **Overrides** tab: everything set on one spell or item. Hide a spell (or right-click it in the queue), change its queue settings, or on Retail take it off your action bars so the game stops suggesting it; **Put back on action bars** returns it to the same slots. Macros are never touched.

## WoW Forever

WoW Forever has no Assisted Combat, so JustAC builds the queue itself. The order comes from a priority for every class and talent tree, adapted from the MythicSim Forever presets and tuned for levelling. These are general priorities, meant to be good in most ordinary fights rather than perfect in a few. The queue suggests what the priority uses plus your weapon attacks (Attack, Auto Shot, wand, Throw); anything it leaves out, such as forms and self buffs, stays with you.

What is different on WoW Forever:

- **Play Style** (top of DPS Queue > General): which talent tree the queue follows. Automatic follows your talent points, skips a tree whose attacks need gear you are not wearing (Protection without a shield, for example), and druids follow their caster or bear priority by form. On Automatic you keep one list for the class; each tree you choose keeps its own, starting from a copy of your current one.
- **The built-in priority** plans your pull, saves long cooldowns for elites, bosses and packs, and picks between your wand and your spells by learning from the game's damage meter what each really deals. Your own list leads the queue when it is in use, but does none of that.
- **Spell ranks:** the queue shows the rank on your bars, with its keybind.
- **WAIT** leads when every ability is unavailable (with Order set to Adapt to the fight), with the waiting abilities behind it.
- **Shared resources:** a cheaper ability never spends the rage, energy or mana a higher-priority one is waiting for; while everything waits, the first slot shows what comes next.
- **Ranged and melee:** Auto Shot and Attack trade places as you move in and out of melee range, and Throw or a ranged weapon leads while the enemy is beyond melee reach.
- **Damage over time** is timed from your own casts and skipped on a target about to die. Solo against one ordinary enemy at or below your level, it is offered only early in the fight.
- **Finishers** on normal enemies ask for fewer combo points as the enemy weakens; bosses and elites keep the full target.
- **Swing timers:** Heroic Strike, Cleave, Raptor Strike and Maul show a bar filling to the swing they wait for; Attack, Auto Shot and wands show their swing timer.
- **Rear attacks** such as Backstab and Shred are left out while you are not in stealth and the enemy is targeting you or has not picked a target yet; they return once it turns to a tank or pet.
- **Resource presses** such as Life Tap, Evocation and Innervate come forward when you cannot afford your spells.
- **Threat Button** (WoW Forever, on by default, Disruption tab): in a group or with your pet out, a magenta button for a threat drop when you are about to pull aggro, or a taunt when you are tanking and losing it.
- **Highlight Next Talent** (General): with a talent point to spend, the next talent of your leveling build glows in the talent window, and the character sheet numbers the attributes the build wants most. **Leveling Build** picks the build, in the options or at the bottom left of the talent window. Until you pick one, it follows the build closest to the talents you already have, or the recommended one if you have none; that is settled once and never changes on its own. The talent's tooltip says why it is highlighted. It never spends a point for you. On by default.
- **Cooldown Manager** (General): turn it on, then **Track Your Rotation's Buffs** adds the buffs and damage over time your rotation uses, which makes their timing exact. JustAC offers this once on its own, only for buffs it uses, and can keep the Cooldown Manager's panels hidden so nothing new appears on your screen.
- Settings that only apply to Retail are hidden.

## Glow colors

The game's own proc and Assisted Combat glows are unchanged. JustAC adds its own colors so you can tell at a glance what a suggestion is for:

| Color | Meaning |
|---|---|
| Native gold | Proc, or an emergency heal that is ready now |
| Native blue-white | Assisted Combat's pick (Retail) |
| Green | Defensive or healing suggestion |
| Azure blue | Movement or gap-closer |
| White | Crowd-control escape |
| Soft blue | Tank mitigation upkeep |
| Red | Interrupt an enemy cast |
| Cyan | Cleanse an enemy enrage |
| Orange | Burst window or execute |
| Violet | Buff or enchantment preparation |
| Magenta | Threat Button (WoW Forever) |

## Settings

| Tab | What it holds |
|---|---|
| **General** | Minimap button, Show Advanced Settings, and Blizzard UI integration: the Cooldown Manager (with buff tracking on WoW Forever) and, on Retail, the action-bar highlight |
| **Display** | Main Queue, Nameplate Queue, and Shared Behavior (highlights, markers, icon labels, keyboard or gamepad keybinds) |
| **DPS Queue** | Play Style (WoW Forever), priority lists, ordering and queue content, plus Burst and Gap-Closers tabs |
| **Defensive Queue** | Defensive lists, Help Your Group, the Sustain slot, and Preparation |
| **Disruption** | The Disruption slot: interrupts, crowd control, enrage cleanses, the dangerous-cast warning and, on WoW Forever, the Threat Button |
| **Overrides** | Everything set on one spell or item, and Situational Sets |
| **Profiles** | Profiles, with automatic switching per spec on Retail |

Each page shows the essentials. Tick **Show Advanced Settings** on General to see every setting, including fine tuning (Shared Behavior and Burst appear only then). It is saved for your whole account, and settings you changed keep working either way.

Translated into German, French, Italian, Russian, Spanish (Spain and Mexico), Portuguese (Brazil), Korean, and Simplified and Traditional Chinese.

## Commands

```text
/jac                          - Open options
/jac toggle                   - Pause or resume the display
/jac reset                    - Unlock and undock the panel and move it to its default spot near the target frame
/jac enable                   - Re-enable the addon for the current spec (Retail)
/jac profile [name|list]      - Switch or list profiles
/jac find [spell]             - Find a spell on your action bars
/jac why <spell>              - Explain why an ability is or is not showing
/jac cdm track-hidden         - Track hidden Cooldown Manager buffs in a JustAC layout
/jac cdm undo                 - Restore this spec's previous Cooldown Manager layout
/jac hud                      - Toggle the diagnostic HUD
/jac debug                    - Toggle debug mode
/jac inspect [topic]          - Run a diagnostic, or list them all
/jac help                     - List these commands
```

If something stops working after a game patch, these diagnostics tell "the game changed" apart from "the addon broke":

| Command | Answers |
|---|---|
| `/jac inspect validate` | Did a game rule change, or did one of the addon's techniques stop giving its known-correct answer? |
| `/jac inspect errors` | Is the addon taking Lua errors or blocked actions? Run it after a fight |
| `/jac inspect secrecy` | Which combat values are readable right where you are standing |

## Technical notes

- Built for the game's secret-value rules rather than patched around them, and `/jac inspect validate` self-tests each technique, so a patch that changes the rules reports itself.
- No external spell databases: spell data is generated per patch from client data exports by the scripts in `tools/`.
- Light on your CPU: event driven, with cached lookups and other players' events filtered out early.

## Acknowledgments and credits

### Libraries

- **[Ace3](https://www.wowace.com/projects/ace3)** by the WoWAce community: AceAddon, AceDB, AceConfig, AceConsole, AceEvent, AceTimer and AceGUI.
- **[LibStub](https://www.wowace.com/projects/libstub)** by Kaelten, Cladhaire, ckknight, Mikk, Ammo, Nevcairiel and joshborke. Public domain.
- **[CallbackHandler-1.0](https://www.wowace.com/projects/callbackhandler)**, maintained by Nevcairiel and the Ace3 team.
- **[LibSharedMedia-3.0](https://www.curseforge.com/wow/addons/libsharedmedia-3-0)** by Elkano and funkehdude, for alert sounds from SharedMedia packs.
- **[AceGUI-3.0-SharedMediaWidgets](https://www.curseforge.com/wow/addons/ace-gui-3-0-shared-media-widgets)** by Yssaril.
- Optional: **[Masque](https://github.com/SFX-WoW/Masque)** by StormFX, to skin JustAC's icons like the rest of your UI.

### Priority lists and data

- **WoW Forever priorities** adapt the MIT-licensed presets of the [MythicSim Forever engine](https://github.com/sage3648/mythicsim-forever-engine), pinned to the revision in `tools/forever-apl-src/UPSTREAM_COMMIT`; the mirror's `presets/catalog.json` records its application-data source revision. JustAC maps them to the conditions it can check, filters spells by what WoW Forever can learn and keeps its own healer damage-filler pins. The MIT license and notice are included, and every generated list carries the full license. Revisions and changes are recorded in [CLIENT_COMPAT.md](Documentation/CLIENT_COMPAT.md#forever-rotation-source-review).
- **WoW Forever distance items:** the four reference items used to bracket target distance (Voodoo Charm and Curative Animal Salve at 5 yards, Treant and Wildkin Muisek Vessels at 10 yards) and their yardages come from the Classic Era/Forever list in [LibRangeCheck-3.0](https://github.com/WeakAuras/LibRangeCheck-3.0) by mitch0 and the WoWUIDev community (MIT license, revision `3f9e454`). The library is not embedded; JustAC uses two items per distance, requires both to agree, and counts a negative answer only for a live attackable target. See [Data/RangeReferences.lua](Data/RangeReferences.lua).
- **Retail priorities** derive from the [SimulationCraft project and its contributors](https://github.com/simulationcraft/simc) under GPL-3.0, adapted to the conditions JustAC can check, with JustAC's own healer damage-filler lists. Source revisions and refresh steps are recorded in [DEV_TOOLING.md](Documentation/DEV_TOOLING.md#two-client-update-check-and-refresh).
- **Blizzard Entertainment**, for the Assisted Combat system that the Retail queue is built on.
- Everyone who shares knowledge on wowace.com, CurseForge, GitHub and the forums that help addon developers learn.

## License

GNU General Public License v3 (GPL-3.0-or-later). See [LICENSE](LICENSE).

The embedded libraries keep their own licenses, marked in `Libs/`: Ace3, LibStub and CallbackHandler are public domain or BSD-style, LibSharedMedia-3.0 is public domain, and AceGUI-3.0-SharedMediaWidgets is GPL v2 or later.

*JustAC is not affiliated with or endorsed by Blizzard Entertainment.*
