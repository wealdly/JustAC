# Click hardware events: down and up are two distinct events

## The model

WoW's protected-action system meters casts by **hardware events**, not by
"clicks". Every physical input transition is its own hardware event:

- mouse button **down** = one hardware event
- mouse button **up** = a second hardware event

Each hardware event is allowed to trigger one secure action. A single physical
click therefore carries **two** sanctioned action opportunities. This is fully
within the rules - each action is backed by its own genuine input transition,
so it is not automation; it is the same mechanism Blizzard's own press-and-hold
casting uses.

## What a MOUSE click actually resolves

The two-hardware-events model above is real, but it does **not** give a mouse
click two secure actions. Traced through `Blizzard_FrameXML/SecureTemplates.lua`
(`SecureActionButton_OnClick`): the button acts on ONE phase, the press or the release.

- Blizzard's own action buttons pass `isSecureAction = true` for a mouse click, which forces
  `useOnKeyDown` false: they act on the release.
- An add-on's button gets neither flag (the source says so: it cannot tell an add-on's click from
  a key press), so it follows the button's `useOnKeyDown` attribute and, without one, the
  `ActionButtonUseKeyDown` setting. That setting is on by default, so a plain add-on button casts
  on the PRESS, before a drag can begin.

```lua
isSecureMousePress = not isKeyPress and isSecureAction                  -- nil for an add-on button
useOnKeyDown       = not isSecureMousePress and (ShouldUseOnKeyDown(self) or ...)
clickAction        = (down and useOnKeyDown) or (not down and not useOnKeyDown)
```

The overlay layers therefore set `useOnKeyDown = false`: the action fires **once, on the release,
reading `type1`**, as on the game's own buttons. `typerelease1` is *not* consulted: that needs
`OnActionButtonPressAndHoldRelease`, reached through the `pressAndHoldAction` attribute or the
`ActionButtonUseKeyHeldSpell` CVar. Source reading; not measured in game.

Consequences for this codebase:

- `RegisterForClicks("AnyDown", "AnyUp")` on the overlay layers is still correct.
  It guarantees the button receives whichever phase resolves, and costs nothing:
  the press is a no-op for the secure action, and it does **not** double-fire.
- A press/release split is **not** available as a mouse-click fallback. Chaining
  two actions onto one mouse click means a secure macro, full stop.

All attributes must be set out of combat (secure frame rules apply as usual).

## Chaining two actions

Use a secure macro: `type1="macro"` + `macrotext` with two slash lines. One
hardware event may run a multi-line macro, and per the section above this is the
only option for mouse-driven buttons. Keybound buttons can additionally use the
`useOnKeyDown` / press-and-hold paths, which is what the split above was written
for - it applies to key presses, not clicks.

## Current usage in JustAC

`UI/UIPrecombatOverlay.lua` (`ConfigureLayer`) chains two actions in two places,
both via macrotext:

- **Recuperate**: `/cancelaura` + `/cast`. A damage tick can interrupt
  Recuperate's heal-over-time while its 30s active aura (and animation) keeps
  running - the stale aura must be cancelled before a re-cast lands.
- **Weapon enhancements** (oil / whetstone / weightstone): `/use <bag> <slot>` +
  `/use 16`. Using the item only arms an "apply to which item?" cursor; the
  enchant lands when a weapon slot is used while it's held. `/use 16` is
  `INVSLOT_MAINHAND` - `SecureCmdItemParse` matches a bare number as a slot, so
  `SecureCmdUseItem` routes it to `UseInventoryItem(16)`, consuming the cursor.

Item actions resolve a current unlocked bag stack rather than using an item ID.
The overlay rechecks at `PreClick`, follows bag/lock changes, and disarms while
no unlocked matching stack exists. This keeps asynchronous bag sorting from
leaving an action pointed at a moved or locked stack. Both weapon-enhancement
steps still run in the same secure macro. Item clicks also wait while a merchant
or bank interaction is open, because bag-slot use would sell or deposit the
item instead of consuming it. Spell clicks remain available.

Both must stay macros: these layers are mouse-driven, and per "What a MOUSE
click actually resolves" a press/release split would simply never fire its
release half. If a macro path regresses, debug the macro - do not reach for
`typerelease1`.
