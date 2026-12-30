# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Render-path regressions: one slot resolve per icon, item usability, the eating probe,
the Sustain slot on an empty defensive queue, the interaction-mode memo, and the interrupt
tracker's per-cast state. Loads the real Lua from UI/.

Run: python tools/test_render_fixes.py
"""
from pathlib import Path

from lupa.lua51 import LuaRuntime  # type: ignore[import-not-found]

from test_ui_render_hotpath import PRELUDE, extract_show_defensive_icon

ROOT = Path(__file__).resolve().parent.parent
RENDERER = (ROOT / "UI" / "UIRenderer.lua").read_text(encoding="utf-8").replace("\r\n", "\n")


def block(start_marker: str, end_marker: str = "\nend") -> str:
    start = RENDERER.index(start_marker)
    end = RENDERER.index(end_marker, start)
    if end_marker == "\nend":
        end += len(end_marker)
    return RENDERER[start:end]


def test_range_reuses_resolved_slot() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        calls = { ability = 0, action = 0, spell = 0 }
        actionRange, spellRange, melee = nil, nil, {}
        BlizzardAPI = {
            IsMeleeSwingSpell = function(id) return melee[id] == true end,
            AbilityInRange = function() calls.ability = calls.ability + 1; return abilityRange end,
            ActionInRange = function(slot)
                calls.action = calls.action + 1
                if not slot then return nil end
                return actionRange
            end,
            SpellInRange = function() calls.spell = calls.spell + 1; return spellRange end,
        }
    """ + block("local function CheckSpellRange(") + "\nCheck = CheckSpellRange")
    lua.execute("""
        -- Slot in hand: the button verdict, no second resolve through AbilityInRange.
        actionRange = false
        assert(Check(100, 7) == true and calls.ability == 0 and calls.spell == 0)
        actionRange = true
        assert(Check(100, 7) == false)
        -- Unreadable button: the spell range decides, as AbilityInRange does.
        actionRange, spellRange = nil, false
        assert(Check(100, 7) == true and calls.ability == 0)
        -- Resolved, no slot: spell range only.
        calls.action, calls.spell = 0, 0
        assert(Check(100, false) == true and calls.spell == 1 and calls.ability == 0)
        spellRange = nil
        assert(Check(100, false) == false, "unknown range is not out of range")
        -- Not resolved by the caller: AbilityInRange owns the lookup.
        abilityRange = false
        assert(Check(100) == true and calls.ability == 1)
        -- Melee-swing spells keep AbilityInRange's own branch even with a slot in hand.
        melee[6603] = true
        actionRange, abilityRange = true, false
        assert(Check(6603, 7) == true and calls.ability == 2)
        -- Items: direct slot only.
        actionRange = false
        assert(Check(-5512, 3, true) == true and Check(-5512, false, true) == false)
    """)
    print("Range colour: a resolved slot is reused; melee-swing and unresolved spells unchanged")


def test_slotless_item_usability() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        VS_GREYED, VS_NO_RESOURCES, VS_NORMAL, VS_ACTIVE_CAST, VS_UNAVAILABLE = 1, 2, 3, 4, 5
        USABILITY_UPDATE_INTERVAL = 0.08
        TINT_OUT_OF_COMBAT = false
        function GetTime() return 10 end
        asked = {}
        slotUsable = false
        C_ActionBar_IsUsableAction = function() return slotUsable, false end
        BlizzardAPI = { IsSpellUsable = function(id) asked[#asked + 1] = id; return false, false end }
    """ + block("local function ResolveVisualState(") + "\nResolve = ResolveVisualState")
    lua.execute("""
        local icon = {}
        assert(Resolve(icon, -5512, false, false, false, false, true, true, false, 10) == VS_NORMAL,
            "an item with no bar slot is drawn usable")
        assert(#asked == 0, "an item id must never reach the spell usability read")
        assert(icon.cachedIsUsable == true and icon.cachedNotEnoughResources == false)
        assert(Resolve({}, -5512, false, false, false, false, true, true, 4, 10) == VS_UNAVAILABLE,
            "an item on a bar slot keeps the slot verdict")
        assert(Resolve({}, 100, false, false, false, false, true, true, false, 10) == VS_UNAVAILABLE
            and asked[1] == 100, "spells still ask the spell usability read")
    """)
    print("Queue item with no bar slot: usable, never asked as a spell")


def test_eating_probe_needs_food_icon() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        CHANNEL_EARLY_UNGREY = 0.1
        probes, eating = 0, true
        combo = false
        function LibStub() return { IsComboRecovery = function() return combo end } end
        function GetTime() return 10 end
        function UnitChannelInfo() return nil end
        function UnitCastingInfo() return nil end
        BlizzardAPI = { IsSecretValue = function() return false end }
        SpellDB = {
            IsEatingForBuff = function() probes = probes + 1; return eating end,
            GetPrecombatBuffCategory = function(id) if id == 900 then return "food" end end,
        }
        function icon(shown, itemID)
            return { isItem = itemID ~= nil, itemID = itemID, itemCastSpellID = itemID and 5000 + itemID,
                     IsShown = function() return shown end }
        end
    """ + block("local function ResolvePlayerCastState(") + "\nResolve = ResolvePlayerCastState")
    lua.execute("""
        local profile = {}
        assert(Resolve(profile, {}) == false and probes == 0, "no icons: no aura fetch")
        assert(Resolve(profile, { icon(true, nil), icon(true, 800), icon(false, 900) }) == false
            and probes == 0, "no shown food icon: no aura fetch")
        local channeling, channelID = Resolve(profile, { icon(true, 800), icon(true, 900) })
        assert(channeling == true and channelID == 5900 and probes == 1, "eating greys around the food")
        combo = true
        assert(Resolve(profile, { icon(true, 900) }) == false and probes == 2,
            "food offered beside a running drink is not greyed around")
        combo, eating = false, false
        assert(Resolve(profile, { icon(true, 900) }) == false and probes == 3)
        assert(Resolve({ greyOutWhileCasting = false }, { icon(true, 900) }) == false and probes == 3)
    """)
    print("Eating grey-out: the aura probe runs only while a food icon is shown")


def test_casting_feedback_is_one_toggle() -> None:
    # The casting border follows the grey-out toggle on both surfaces; the retired
    # showCastingHighlight key is no longer read anywhere it would drive the border.
    overlay = (ROOT / "UI" / "UINameplateOverlay.lua").read_text(encoding="utf-8")
    for name, src in (("UIRenderer", RENDERER), ("UINameplateOverlay", overlay)):
        assert "local showCastingHighlight = profile.greyOutWhileCasting ~= false" in src, name
        assert "profile.showCastingHighlight" not in src, name
    main = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = main.index("local function MigrateMergedToggles(")
    end = main.index("\nend", start) + len("\nend")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(main[start:end] + "\nMigrate = MigrateMergedToggles")
    lua.execute("""
        local p = { showCastingHighlight = false }
        Migrate(p)
        assert(p.greyOutWhileCasting == false and p.showCastingHighlight == nil,
            "a saved highlight off turns the merged toggle off")
        p = { showCastingHighlight = true }
        Migrate(p)
        assert(p.greyOutWhileCasting == nil and p.showCastingHighlight == nil,
            "a saved highlight on leaves the merged toggle at its default")
        p = { greyOutWhileCasting = false }
        Migrate(p)
        assert(p.greyOutWhileCasting == false, "a saved grey-out off stays off")
    """)
    print("Casting Feedback: one toggle drives grey-out and border; a saved highlight off carries over")


def test_sustain_slot_on_empty_queue() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        UIRenderer = {}
        rendered, cleared, faded, hidden, claim = 0, 0, 0, 0, false
        function GetTime() return 10 end
        function LibStub() return nil end
        function EditingPanel() return editing end
        function FadeOutOrHide(frame) faded = faded + 1; frame.shown = false end
        function ClearMaintenanceSlot(icon) cleared = cleared + 1; if icon then icon._maintShown = false end end
        UIRenderer.HideDefensiveIcon = function() hidden = hidden + 1 end
        UIRenderer.RenderMaintenanceSlot = function(_, icon)
            rendered = rendered + 1
            icon._maintShown = claim
        end
        function frame(shown)
            return { shown = shown, IsShown = function(self) return self.shown end,
                     Show = function(self) self.shown = true end }
        end
    """ + block("local function ShowDefensiveFrame(", "\n--- A slot's spell (interrupt or Threat button)"))
    lua.execute("""
        local addon = {
            defensiveIcons = { {}, {} }, maintenanceIcon = {}, defensiveFrame = frame(true),
            db = { profile = { defensives = { enabled = true } } },
        }
        -- Empty ranked queue, nothing claims the slot: the cluster hides as before.
        UIRenderer.HideDefensiveIcons(addon)
        assert(hidden == 2 and rendered == 1 and cleared == 0 and faded == 1)
        assert(addon.defensiveFrame.shown == false)
        -- A claim of its own (upkeep, escape, pet heal): the slot renders and the detached
        -- container comes back for it.
        claim = true
        UIRenderer.HideDefensiveIcons(addon)
        assert(rendered == 2 and cleared == 0 and addon.defensiveFrame.shown == true)
        UIRenderer.HideDefensiveIcons(addon)
        assert(faded == 1, "a live slot keeps the container shown")
        -- Defensives off: the slot clears with the cluster, whatever would claim it.
        addon.db.profile.defensives.enabled = false
        UIRenderer.HideDefensiveIcons(addon)
        assert(rendered == 3 and cleared == 1 and addon.defensiveFrame.shown == false)
        -- Edit Mode: the empty detached frame stays up so it can be placed.
        addon.db.profile.defensives.enabled, claim, editing = true, false, true
        UIRenderer.HideDefensiveIcons(addon)
        assert(addon.defensiveFrame.shown == true, "shown while the game's Edit Mode is open")
        -- No slot icon (not built): nothing to render, nothing breaks.
        addon.maintenanceIcon, editing = nil, false
        addon.db.profile.defensives.enabled = true
        UIRenderer.HideDefensiveIcons(addon)
        assert(rendered == 4 and cleared == 2)
    """)
    print("Sustain slot: rendered on its own claims when the ranked defensive queue is empty")


def test_undrawable_entry_is_not_a_suggestion() -> None:
    """An entry whose icon the client has not loaded yet draws nothing: no placeholder row, and
    the caller is told nothing was drawn so the bars do not span an empty cluster."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        UIRenderer = {}
        undrawable, kept = {}, {}
        function GetTime() return 10 end
        function LibStub() return nil end
        function EditingPanel() return false end
        function FadeOutOrHide(frame) frame.shown = false end
        function ClearMaintenanceSlot() end
        UIRenderer.ShowDefensiveIcon = function(_, id, _, icon) icon.currentID = (not undrawable[id]) and id or nil end
        UIRenderer.HideDefensiveIcon = function(icon, keepSlot) icon.currentID = nil; kept[#kept + 1] = keepSlot and true or false end
        UIRenderer.RenderMaintenanceSlot = function() end
    """ + block("local function ShowDefensiveFrame(", "\n--- A slot's spell (interrupt or Threat button)"))
    lua.execute("""
        local addon = { defensiveIcons = { {}, {}, {} }, db = { profile = { defensives = { enabled = true } } } }
        undrawable[9] = true
        local drawn = UIRenderer.ShowDefensiveIcons(addon, { { spellID = 9 } })
        assert(drawn == 0, "nothing drawn is reported")
        assert(#kept == 3 and not kept[1] and not kept[2] and not kept[3], "no placeholder row around nothing")
        kept = {}
        drawn = UIRenderer.ShowDefensiveIcons(addon, { { spellID = 9 }, { spellID = 2 } })
        assert(drawn == 1 and addon.defensiveIcons[2].currentID == 2, "the drawable entry shows")
        assert(#kept == 2 and kept[1] and kept[2], "the other slots pad the row")
        kept = {}
        drawn = UIRenderer.ShowDefensiveIcons(addon, { { spellID = 1 }, { spellID = 2 }, { spellID = 3 } })
        assert(drawn == 3 and #kept == 0, "a full row hides nothing")
        -- Set to show now: the slots stay with nothing to suggest, and so does a detached frame.
        kept = {}
        addon.defensiveFrame = { shown = false, IsShown = function(self) return self.shown end,
                                 Show = function(self) self.shown = true end }
        drawn = UIRenderer.ShowDefensiveIcons(addon, {}, true)
        assert(drawn == 0 and #kept == 3 and kept[1] and kept[2] and kept[3], "empty slots stay")
        assert(addon.defensiveFrame.shown, "and their frame")
        kept = {}
        UIRenderer.ShowDefensiveIcons(addon, {}, false)
        assert(#kept == 3 and not kept[1] and not addon.defensiveFrame.shown, "not asked for: hidden")
    """)
    print("Defensive row: an entry that cannot be drawn yet leaves no empty placeholder row")


def test_empty_slot_drops_the_wait() -> None:
    """A slot that showed WAIT and then empties must lose the timer icon and tag."""
    body = block("local function RenderQueueIcon(", "\n-- Reused ctx tables for RenderSpellQueue")
    start = body.rindex("\n    else\n        ClearExecuteCue(icon)")
    empty = body[start + len("\n    else\n"):body.rindex("\n    end\nend")]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        cleared = 0
        function ClearExecuteCue() end
        function ClearIconState(icon) cleared = cleared + 1; icon.spellID, icon.isWaitingSpell = nil, nil end
        function Empty(icon, ctx)
    """ + empty + """
        end
        local function Icon(t) t.IsShown = function() return true end; return t end
        local wait = Icon({ isWaitingSpell = true })
        Empty(wait, {})
        assert(cleared == 1 and not wait.isWaitingSpell, "the wait is cleared")
        Empty(wait, {})
        assert(cleared == 1, "an already empty slot is left alone")
        Empty(Icon({ spellID = 5 }), {})
        assert(cleared == 2, "a spell is cleared as before")
    """)


def test_empty_queue_keeps_the_panel() -> None:
    """Nothing to suggest is not a reason to hide the panel: the defensive row and bars sit on it."""
    at = RENDERER.index('    local displayMode = profile.displayMode or "queue"\n', RENDERER.index("function UIRenderer.RenderSpellQueue("))
    show = RENDERER[at:RENDERER.index("    local frameStateChanged", at)]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        visible, hiddenHere, editing = true, false, false
        function EditingPanel() return editing end
        BlizzardAPI = { HiddenInContent = function() return hiddenHere end }
        SpellQueue = { ShouldShowQueue = function() return visible end }
        function Shown(mode, nothingToPress)
            local profile = { displayMode = mode }
    """ + show + """
            return shouldShowFrame
        end
        assert(Shown("queue") == true and Shown("both") == true, "empty: the panel stays")
        assert(not Shown("queue", true), "dead, a vehicle or paused: hidden")
        assert(not Shown("disabled") and not Shown("overlay"), "display mode")
        visible = false
        assert(not Shown("queue"), "a visibility rule still hides it")
        visible, hiddenHere = true, true
        assert(not Shown("queue"), "Show in still hides it")
        editing = true
        assert(Shown("queue", true), "Edit Mode shows it for placing")
    """)
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    assert "RenderSpellQueue(self, EMPTY_QUEUE, true)" in core, "the suppressed pass says so"


def test_defensive_row_is_up() -> None:
    engine = (ROOT / "DefensiveEngine.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    at = engine.index("local function DefensiveRowIsUp(")
    body = engine[at:engine.index("-- Show or hide nameplate overlay defensive icons", at)]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        math_min = math.min
        function HideDefensiveIconFrames() hidden = true end
        function ResizeHealthBars(_, n) bars = n end
        UIRenderer = { ShowDefensiveIcons = function(_, q, keep) kept = keep; return #q end }
        local addon = { defensiveIcons = { {} }, GetProfile = function() return { defensives = { maxIcons = 3 } } end }
    """ + body + """
        local up = DefensiveRowIsUp
        assert(up({}, false, false) and up({ displayMode = "always" }, false, false), "always")
        assert(not up({ displayMode = "combatOnly" }, true, false) and up({ displayMode = "combatOnly" }, false, true))
        assert(not up({ displayMode = "healthBased" }, false, true) and up({ displayMode = "healthBased" }, true, false))
        ApplyMainPanelQueue(addon, {}, true)
        assert(kept and bars == 3 and not hidden, "empty but up: slots and full-width bars")
        ApplyMainPanelQueue(addon, {}, false)
        assert(hidden and bars == 0, "empty and not asked for: hidden")
    """)


def test_intro_tip_waits_for_an_icon() -> None:
    factory = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    at = factory.index("function UIFrameFactory.ShowIntroTip(")
    guard = factory[at:factory.index("local tip = CreateFrame", at)] + "return true end"
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("UIFrameFactory = {}; function InCombatLockdown() return false end\n" + guard + """
        local icon = { spellID = 1, IsVisible = function() return true end }
        assert(UIFrameFactory.ShowIntroTip({ spellIcons = { icon } }) == true)
        icon.spellID = nil
        assert(UIFrameFactory.ShowIntroTip({ spellIcons = { icon } }) == false, "an empty slot: nothing to point at")
    """)


def test_interaction_mode_reapplied_after_rebuild() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        UIRenderer = {}
        function widget()
            return { click = true, motion = true, _defVisible = true, shown = true,
                     SetMouseClickEnabled = function(self, on) self.click = on end,
                     SetMouseMotionEnabled = function(self, on) self.motion = on end,
                     EnableMouse = function(self, on) self.click, self.motion = on, on end,
                     IsProtected = function(self) return self.docked == true end,
                     SetShown = function(self, on) self.shown = on end,
                     RegisterForClicks = function() end, Show = function() end, Hide = function() end }
        end
        function state(w) return (w.click and "click" or "") .. (w.motion and "hover" or "") end
        isInCombat, lockdown, edit = false, false, false
        function InCombatLockdown() return lockdown end
        function EditingPanel() return edit and not (isInCombat or lockdown) end
        UIFrameFactory = { ShowHandlesForEditMode = function() end }
    """ + block("local function SetMouse(") + "\n" + block("function UIRenderer.ResetInteractionMode()", "\nfunction UIRenderer.RenderSpellQueue("))
    lua.execute("""
        local profile = { panelInteraction = "clickthrough", maxIcons = 1 }
        local addon = { mainFrame = widget(), spellIcons = { widget() }, defensiveIcons = { widget() },
                        defensiveFrame = widget() }
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "" and state(addon.defensiveFrame) == "")
        -- A rebuild hands back fresh, mouse-enabled surfaces under the same mode.
        addon.spellIcons, addon.defensiveIcons, addon.defensiveFrame = { widget() }, { widget() }, widget()
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "clickhover", "the memo holds while nothing was rebuilt")
        UIRenderer.ResetInteractionMode()
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "" and state(addon.defensiveIcons[1]) == ""
            and state(addon.defensiveFrame) == "", "rebuilt surfaces get the mode back")

        -- What each state of the panel takes: clicks only unlocked and out of combat.
        addon = { mainFrame = widget(), grabTab = widget(), spellIcons = { widget() },
                  defensiveIcons = { widget(), widget() }, maintenanceIcon = widget(), interruptIcon = widget() }
        addon.defensiveIcons[2]._defVisible = false
        local function check(icon, panel, why)
            UIRenderer.ApplyInteractionMode(addon, profile)
            for _, w in ipairs({ addon.spellIcons[1], addon.defensiveIcons[1], addon.maintenanceIcon,
                                 addon.interruptIcon }) do
                assert(state(w) == icon, why .. ": icon " .. state(w))
            end
            assert(state(addon.defensiveIcons[2]) == "", why .. ": a hidden defensive never takes the mouse")
            assert(state(addon.mainFrame) == panel and state(addon.grabTab) == panel, why .. ": panel")
            assert(addon.grabTab.shown == (panel ~= ""), why .. ": handle")
        end
        profile.panelInteraction, profile.tooltipMode = "unlocked", "always"
        check("clickhover", "clickhover", "unlocked")
        isInCombat = true
        check("hover", "", "unlocked in combat: tooltips only")
        isInCombat, profile.panelInteraction = false, "locked"
        check("hover", "", "locked: tooltips only")
        edit = true
        check("clickhover", "clickhover", "Edit Mode moves a locked panel")
        edit, profile.tooltipMode = false, "never"
        check("", "", "locked with no tooltips: nothing to hover for")
        profile.tooltipMode, isInCombat = "outOfCombat", true
        check("", "", "locked, tooltips out of combat only, in combat")
        profile.tooltipMode, isInCombat = nil, false
        check("hover", "", "and back")
        isInCombat = true
        check("", "", "unset reads the default, out of combat only: nothing to hover for in combat")
        isInCombat = false
        profile.panelInteraction = "unlocked"
        -- Docked to a protected frame: combat lockdown refuses the change, so it waits.
        profile.panelInteraction = "locked"; UIRenderer.ApplyInteractionMode(addon, profile)
        for _, w in ipairs({ addon.mainFrame, addon.spellIcons[1] }) do w.docked = true end
        isInCombat, lockdown, profile.panelInteraction = true, true, "clickthrough"
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "hover" and state(addon.interruptIcon) == "", "docked: untouched in lockdown")
        isInCombat, lockdown = false, false
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "", "written once the fight ends")
        -- A held drag is not cut off.
        addon.isDragging, profile.panelInteraction = true, "unlocked"
        UIRenderer.ApplyInteractionMode(addon, profile)
        assert(state(addon.spellIcons[1]) == "", "unchanged while dragging")
    """)
    factory = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8")
    start = factory.index("function UIFrameFactory.UpdateFrameSize(")
    body = factory[start:factory.index("\nend", start)]
    assert "UIRenderer.ResetInteractionMode()" in body, "the frame rebuild must drop the memo"
    # A paused display has no render pass to apply it, in combat or out.
    assert "\n        UIRenderer.ApplyInteractionMode(addon, profile)\n" in body, \
        "the frame rebuild applies the mode itself, unconditionally"
    # Startup rebuilds the queue icons directly, after the main frame is made: the mode is
    # applied where the buttons are born, and the main frame's mouse is on before it is applied.
    start = factory.index("function UIFrameFactory.CreateSpellIcons(")
    icons = factory[start:factory.index("\nend\n", start)]
    assert "UIRenderer.ResetInteractionMode()" in icons and "UIRenderer.ApplyInteractionMode(addon, profile)" in icons, \
        "new queue icons get the interaction mode back"
    start = factory.index("function UIFrameFactory.CreateMainFrame(")
    main = factory[start:factory.index("\nend\n", start)]
    assert main.index("addon.mainFrame:EnableMouse(true)") < main.index("UIFrameFactory.UpdateFrameSize(addon)"), \
        "the main frame's mouse is enabled before the mode is applied, not after"
    print("Interaction mode: re-applied to icons and the detached frame after a rebuild")


def test_defensive_glow_arbitrated_once() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(extract_show_defensive_icon(RENDERER))
    lua.execute("""
        skipped, glows = nil, 0
        UIRenderer.UpdateDefensiveVisualState = function(_, _, skipGlow) skipped = skipGlow end
        UIRenderer.ResolveGlowMode = function() return "none" end
        function ApplyDefensiveGlow() glows = glows + 1 end
        local texture = { SetTexture = function() end, Show = function() end,
                          SetDesaturation = function() end, SetVertexColor = function() end }
        local addon = { db = { profile = { showFlash = false, showOffGcdDot = false,
            textOverlays = { hotkey = { show = false } }, defensives = { glowMode = "none" } } } }
        UIRenderer.ShowDefensiveIcon(addon, 101, false, { iconTexture = texture }, true)
        assert(skipped == true and glows == 1, "one glow arbitration per shown defensive icon")
    """)
    start = RENDERER.index("function UIRenderer.UpdateDefensiveVisualState(")
    body = RENDERER[start:RENDERER.index("\nend", start)]
    assert "if UIAnimations and not skipGlow then" in body
    print("Defensive icon: the glow is arbitrated once, after its flags are set")


WOW_STUBS = """
    libs = {}
    LibStub = setmetatable({
        NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end,
    }, { __call = function(_, name) return libs[name] end })
    now = 100
    function GetTime() return now end
    frames = {}
    function object()
        local o = { scripts = {}, shown = false, events = {} }
        setmetatable(o, { __index = function() return function() end end })
        function o:Show() self.shown = true end
        function o:Hide() self.shown = false end
        function o:IsShown() return self.shown end
        function o:SetScript(key, fn) self.scripts[key] = fn end
        function o:RegisterEvent(event) self.events[event] = true end
        function o:RegisterUnitEvent(event, unit) self.events[event] = unit end
        function o:CreateTexture() return object() end
        function o:CreateAnimationGroup() return object() end
        function o:CreateAnimation() return object() end
        function o:GetFrameLevel() return 0 end
        function o:SetTimerDuration() self.drives = (rawget(self, "drives") or 0) + 1 end
        return o
    end
    function CreateFrame() local f = object(); frames[#frames + 1] = f; return f end
    function fire(event)
        for _, f in ipairs(frames) do
            if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, "target") end
        end
    end
    casting = nil
    function UnitCastingInfo() return casting end
    function UnitChannelInfo() return nil end
    function UnitCastingDuration() return duration end
    Enum = { StatusBarTimerDirection = { ElapsedTime = 0, RemainingTime = 1 },
             StatusBarInterpolation = { Immediate = 0 } }
    childWalks = 0
    plate = { GetNumChildren = function() return 0 end,
              GetChildren = function() childWalks = childWalks + 1 end }
    C_NamePlate = { GetNamePlateForUnit = function() return plate end }
    onCooldown = {}
    libs["JustAC-BlizzardAPI"] = {
        GetTargetCastInterruptState = function() return false, true, false end,
        IsSecretValue = function() return false end,
        GetProfile = function() return {} end,
        IsTargetInterruptWorthy = function() return true end,
        IsTargetCCImmune = function() return false end,
        IsUnitCrowdControlled = function() return false end,
        IsSpellTypeValidForTarget = function() return true end,
        IsSpellUsable = function() return true end,
        AbilityInRange = function() return true end,
    }
    libs["JustAC-SpellDB"] = { IsInterruptOnCooldown = function(id) return onCooldown[id] == true end,
                               CurrentInterruptID = function(entry) return entry.spellID end }
"""


def tracker_runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(WOW_STUBS)
    lua.execute((ROOT / "UI" / "UIAnimations.lua").read_text(encoding="utf-8"))
    lua.execute((ROOT / "UI" / "CastInterruptTracker.lua").read_text(encoding="utf-8"))
    lua.execute("""
        Tracker = libs["JustAC-CastInterruptTracker"]
        Anim = libs["JustAC-UIAnimations"]
        kicks = { { spellID = 1766, type = "kick" } }
        function evaluate() now = now + 0.1; return Tracker.EvaluateInterrupt(kicks, "kickPrefer", now) end
    """)
    return lua


def test_cast_bar_rearms_per_cast() -> None:
    lua = tracker_runtime()
    lua.execute("""
        duration = io.stdout   -- any userdata stands in for the engine's duration object
        local icon = { cachedIconSize = 45, GetFrameLevel = function() return 0 end }
        Anim.ShowInterruptCastBar(icon)
        local bar = icon.InterruptCastBar
        assert(bar and bar.drives == 1 and bar.shown, "armed on first show")
        Anim.ShowInterruptCastBar(icon)
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 1, "same cast: armed once, not per pass")

        -- Tab to a second caster with the icon still up: the bar must follow the new cast.
        local before = Tracker.GetCastEpoch()
        fire("PLAYER_TARGET_CHANGED")
        assert(Tracker.GetCastEpoch() ~= before)
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 2, "a new target re-arms the bar")
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 2)

        -- The same mob starts its next cast (or channel) while the icon stays up.
        fire("UNIT_SPELLCAST_START")
        Anim.ShowInterruptCastBar(icon)
        fire("UNIT_SPELLCAST_CHANNEL_START")
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 4, "each cast the target starts re-arms the bar")

        -- The icon hidden without a disarm (the overlay's re-anchor) and shown on a new cast.
        fire("UNIT_SPELLCAST_START")
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 5)

        -- No duration object yet: the bar hides and the next pass retries.
        fire("UNIT_SPELLCAST_START")
        duration = nil
        Anim.ShowInterruptCastBar(icon)
        assert(bar.shown == false and icon._castBarArmed == false)
        duration = io.stdout
        Anim.ShowInterruptCastBar(icon)
        assert(bar.drives == 6 and bar.shown)

        Anim.HideInterruptCastBar(icon)
        assert(bar.shown == false and icon._castBarArmed == false)
    """)
    print("Interrupt cast bar: armed once per cast, re-armed on a new target or a new cast")


def test_interrupt_suppression_is_per_target() -> None:
    lua = tracker_runtime()
    lua.execute("""
        casting = "Fireball"
        assert(evaluate().shouldShow == true, "a casting target gets the kick")

        -- A crowd control just landed on this target: the cue stands down for it.
        Tracker.NotifyCCApplied()
        assert(evaluate().shouldShow == false)
        -- A different target mid-cast is a different question.
        fire("PLAYER_TARGET_CHANGED")
        local result = evaluate()
        assert(result.shouldShow == true and result.spellID == 1766,
            "the suppress window must not follow the player to a new target")

        -- Same for the after-kick debounce: the kick went on cooldown on the old target.
        onCooldown[1766] = true
        assert(evaluate().shouldShow == false)
        local sinceKick = Tracker.DebugSuppression()
        assert(sinceKick < 1, "the kick stamped its debounce")
        fire("PLAYER_TARGET_CHANGED")
        sinceKick = Tracker.DebugSuppression()
        assert(sinceKick > 1, "a new target clears the after-kick debounce")

        -- Without a target change the window still holds.
        onCooldown[1766] = false
        Tracker.NotifyCCApplied()
        assert(evaluate().shouldShow == false and evaluate().shouldShow == false)
    """)
    print("Interrupt cue: the after-kick and after-CC windows end with the target they describe")


def test_cast_bar_lookup_waits_for_a_cast() -> None:
    lua = tracker_runtime()
    lua.execute("""
        casting = nil
        for _ = 1, 5 do assert(evaluate().shouldShow == false) end
        assert(childWalks == 0, "no nameplate child walk while the target is not casting")
        casting = "Fireball"
        assert(evaluate().shouldShow == true and childWalks == 1)
    """)
    print("Interrupt tracker: the cast-bar frame walk runs only once a cast is confirmed")


def test_legacy_tooltip_opt_out() -> None:
    """A profile from before tooltipMode that turned tooltips off keeps them off. AceDB copies
    the defaults into the profile table itself (rawset), so the migration sees tooltipMode
    already filled with the default, as here."""
    main = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = main.index("    -- Migrate legacy tooltip settings")
    chunk = main[start:main.index("    -- Nil legacy keys", start)]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("function Migrate(profile)\n" + chunk + "\nprofile.showTooltips = nil\nend")
    for legacy, saved, want in ((False, None, "never"), (None, None, "outOfCombat"),
                                (True, None, "outOfCombat"), (None, "always", "always")):
        profile = lua.table_from({"tooltipMode": saved or "outOfCombat"})
        profile.showTooltips = legacy
        lua.globals().Migrate(profile)
        assert profile.tooltipMode == want, (legacy, saved, profile.tooltipMode)
    print("Tooltips: a legacy opt-out migrates to Never; everything else keeps its value")


def main() -> None:
    test_range_reuses_resolved_slot()
    test_slotless_item_usability()
    test_eating_probe_needs_food_icon()
    test_casting_feedback_is_one_toggle()
    test_sustain_slot_on_empty_queue()
    test_undrawable_entry_is_not_a_suggestion()
    test_empty_slot_drops_the_wait()
    test_empty_queue_keeps_the_panel()
    test_defensive_row_is_up()
    test_intro_tip_waits_for_an_icon()
    test_interaction_mode_reapplied_after_rebuild()
    test_defensive_glow_arbitrated_once()
    test_cast_bar_rearms_per_cast()
    test_interrupt_suppression_is_per_target()
    test_cast_bar_lookup_waits_for_a_cast()
    test_legacy_tooltip_opt_out()


if __name__ == "__main__":
    main()
