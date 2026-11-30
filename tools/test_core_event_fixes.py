# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Core event plumbing in JustAC.lua, FormCache.lua and KeyPressDetector.lua:
#   * the out-of-combat action bar throttle swallows events, never their invalidation
#   * a bar page change reaches the scanner ahead of that throttle
#   * the in-combat aura wake is paired with a build that can run
#   * a profile switch lets the Forever list be picked again
#   * the player's cast start reaches the DoT tracker
#   * the form list is refreshed on invalidation, not on every poll
#   * the first slot's press hold does not depend on the flash option
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
CORE = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")


def method(name):
    start = CORE.index("function JustAC:%s(" % name)
    return CORE[start:CORE.index("\nend", start) + len("\nend")]


def bar_runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    state = CORE[CORE.index("local OOC_ACTIONBAR_THROTTLE"):]
    state = state[:state.index("local lastPartyLowCount")]
    start = CORE.index("--- Run the invalidation for every bar change noted since the last one")
    handler = CORE[start:CORE.index("function JustAC:OnSpecialBarChanged()")]
    start = CORE.index("    -- Replay the invalidation of bar events the out-of-combat throttle swallowed.")
    replay = CORE[start:CORE.index("    -- Early exit: skip all work if UI is completely hidden")]
    lua.execute("""
        now, combat, gamePick = 10, false, true
        function GetTime() return now end
        function UnitAffectingCombat() return combat end
        function wipe(t) for k in pairs(t) do t[k] = nil end end
        log = {}
        local function note(text) log[#log + 1] = text end
        JustAC = {}
        function JustAC:InvalidateCaches(flags)
            note(flags.macros and "hotkeys+macros" or "hotkeys")
        end
        function JustAC:ForceUpdate() note("wake") end
        MacroParser = {InvalidateMacroSlot = function(slot) note("macro slot " .. slot) end}
        BlizzardAPI = {
            InvalidateSlotUsabilityCache = function() note("usability") end,
            HasGamePick = function() return gamePick end,
        }
        ActionBarScanner = {
            InvalidateAssistedSlot = function() note("assisted") end,
            OnBarPageChanged = function() note("page state") end,
        }
        SpellQueue = {InvalidateRotationCache = function(keep) note("pool " .. tostring(keep)) end}
        function Take()
            local text = table.concat(log, ", ")
            log = {}
            return text
        end
    """)
    lua.execute("local spellQueueDirty, defensiveQueueDirty = false, false\n" + state + handler + """
        function Tick()
""" + replay + """
        end
        function Dirty() return spellQueueDirty, defensiveQueueDirty end
        function Clean() spellQueueDirty, defensiveQueueDirty = false, false end
    """)
    return lua


def test_swallowed_bar_event_is_replayed():
    lua = bar_runtime()
    take = lua.globals().Take
    lua.execute("JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 1)")
    assert take() == "macro slot 1, hotkeys, usability, assisted, wake"
    # A second event inside the window: only the dirty flags, as before.
    lua.execute("now = 10.1; JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 2)")
    assert take() == ""
    assert tuple(lua.eval("Dirty()")) == (True, True)
    lua.execute("Clean(); now = 10.2; Tick()")
    assert take() == "", "the window is still open"
    # Window closed: that slot's parse and the shared caches are dropped once.
    lua.execute("now = 10.3; Tick()")
    assert take() == "macro slot 2, hotkeys, usability, assisted, wake"
    lua.execute("now = 10.4; Tick()")
    assert take() == "", "replayed once"
    # The replay counts as a processed event, so churn still costs one pass per window.
    lua.execute("JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 3)")
    assert take() == ""
    lua.execute("now = 10.6; Tick()")
    assert take() == "macro slot 3, hotkeys, usability, assisted, wake"


def test_next_processed_event_carries_swallowed_slots():
    lua = bar_runtime()
    take = lua.globals().Take
    lua.execute("gamePick = false")
    lua.execute("JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 1)")
    assert take() == "macro slot 1, hotkeys, usability, assisted, pool true, wake"
    lua.execute("now = 10.1; JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 7)")
    lua.execute("now = 10.2; JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 7)")
    assert take() == ""
    lua.execute("now = 10.4; JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 9)")
    text = take()
    assert "macro slot 7" in text and "macro slot 9" in text and text.count("macro slot") == 2
    assert text.endswith("hotkeys, usability, assisted, pool true, wake")
    lua.execute("now = 10.7; Tick()")
    assert take() == "", "nothing left to replay"


def test_page_change_reaches_the_scanner_ahead_of_the_throttle():
    lua = bar_runtime()
    take = lua.globals().Take
    lua.execute("JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', 1)")
    take()
    lua.execute("now = 10.1; JustAC:OnActionBarChanged('ACTIONBAR_PAGE_CHANGED')")
    assert take() == "page state", "the page state is dropped even when the event is swallowed"
    # With no single slot, the replay drops every macro parse.
    lua.execute("now = 10.3; Tick()")
    assert take() == "hotkeys+macros, usability, assisted, wake"
    # Safe before the scanner has the hook.
    lua.execute("ActionBarScanner.OnBarPageChanged = nil; now = 11; JustAC:OnActionBarChanged('ACTIONBAR_PAGE_CHANGED')")
    assert take() == "hotkeys+macros, usability, assisted, wake"


def test_bar_events_in_combat_are_never_swallowed():
    lua = bar_runtime()
    take = lua.globals().Take
    lua.execute("combat = true")
    for slot in (1, 2):
        lua.execute("Clean(); JustAC:OnActionBarChanged('ACTIONBAR_SLOT_CHANGED', %d)" % slot)
        assert take() == "macro slot %d, hotkeys, usability, assisted" % slot
        assert tuple(lua.eval("Dirty()")) == (True, False), "dirty flag only, no immediate wake"


def test_aura_wake_can_build():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, combat, forced, flushed = 5, true, 0, 0
        function GetTime() return now end
        function UnitAffectingCombat() return combat end
        function GetPrecombatEngine() return nil end
        AURA_CACHE_FLAGS = {auras = true}
        SpellQueue = {ForceUpdate = function() forced = forced + 1 end}
        JustAC = {updateTimeLeft = 0.04, lastAuraInvalidation = 0}
        function JustAC:MarkQueueDirty() end
        function JustAC:InvalidateCaches() flushed = flushed + 1 end
    """)
    lua.execute(method("OnUnitAura"))
    lua.execute("JustAC:OnUnitAura('UNIT_AURA', 'player', {})")
    assert lua.eval("JustAC.updateTimeLeft") == 0 and lua.eval("forced") == 1
    # Still bounded by the aura invalidation window.
    lua.execute("now = 5.05; JustAC.updateTimeLeft = 0.04; JustAC:OnUnitAura('UNIT_AURA', 'player', {})")
    assert lua.eval("JustAC.updateTimeLeft") == 0.04 and lua.eval("forced") == 1
    # Out of combat the wake is left to the dirty flag.
    lua.execute("now = 6; combat = false; JustAC:OnUnitAura('UNIT_AURA', 'player', {})")
    assert lua.eval("flushed") == 2 and lua.eval("forced") == 1


def test_profile_switch_repicks_the_list():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        order = {}
        JustAC = setmetatable({}, {__index = function(_, key)
            if key:find("Frame$") then return nil end   -- no frames built: layout is skipped
            return function() end
        end})
        SpellQueue = {InvalidateRotationCache = function(keep) order[#order + 1] = "pool " .. tostring(keep) end}
        function LibStub(name)
            if name == "JustAC-RotationImport" then
                return {InvalidateLookup = function() order[#order + 1] = "lookup" end}
            end
        end
    """)
    lua.execute(method("RefreshConfig"))
    lua.execute("JustAC:RefreshConfig()")
    assert lua.eval("table.concat(order, ', ')") == "lookup, pool nil"


def test_cast_start_reaches_the_dot_tracker():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("JustAC = {}; sent = {}; guids = {}; "
                "DotTracker = {NoteCastSent = function(id, guid) sent[#sent + 1] = id; guids[#guids + 1] = guid end}")
    lua.execute(method("OnSpellcastSent"))
    lua.execute("JustAC:OnSpellcastSent('UNIT_SPELLCAST_SENT', 'player', 'Target', 'guid', 172)")
    lua.execute("JustAC:OnSpellcastSent('UNIT_SPELLCAST_SENT', 'pet', 'Target', 'guid', 999)")
    assert list(lua.globals().sent.values()) == [172], "the player's casts only"
    assert list(lua.globals().guids.values()) == ["guid"], "with the cast's own id, so queued casts keep apart"
    lua.execute("DotTracker = {}; JustAC:OnSpellcastSent('UNIT_SPELLCAST_SENT', 'player', 'Target', 'guid', 172)")


def form_runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute((ROOT / "Libs" / "LibStub" / "LibStub.lua").read_text(encoding="utf-8"))
    lua.execute("""
        now = 100
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end end
        forms = {{spellID = 768, active = false}, {spellID = 5487, active = true}, {spellID = 783, active = false}}
        names = {[768] = "Cat Form", [5487] = "Bear Form", [783] = "Travel Form", [24858] = "Moonkin Form"}
        formReads, nameReads = 0, 0
        local B = LibStub:NewLibrary("JustAC-BlizzardAPI", 1)
        function B.GetNumShapeshiftForms() return #forms end
        function B.GetShapeshiftFormInfo(index)
            formReads = formReads + 1
            local form = forms[index]
            if not form then return nil end
            return "icon", form.active, true, form.spellID
        end
        function B.GetSpellInfo(spellID)
            nameReads = nameReads + 1
            if names[spellID] then return {name = names[spellID]} end
        end
        C_SpellBook = {GetNumSpellBookSkillLines = function() return 0 end}
        C_Spell = {GetOverrideSpell = function(spellID) return spellID end}
    """)
    lua.execute((ROOT / "FormCache.lua").read_text(encoding="utf-8"))
    lua.execute("F = LibStub('JustAC-FormCache')")
    return lua


def test_form_list_is_not_rebuilt_on_every_poll():
    lua = form_runtime()
    assert lua.eval("F.GetActiveForm()") == 2 and lua.eval("F.GetActiveFormName()") == "Bear Form"
    assert lua.eval("F.GetFormIDBySpellID(783)") == 3
    # Polls inside the list window read the active stance only: no names, no list walk.
    for step in range(1, 9):
        lua.execute("now = 100 + %d * 0.11; formReads, nameReads = 0, 0" % step)
        assert lua.eval("F.GetActiveForm()") == 2
        assert lua.eval("formReads") == 2 and lua.eval("nameReads") == 0, step
    # A form change is seen on the next poll, with its name.
    lua.execute("forms[2].active = false; forms[1].active = true; now = now + 0.11")
    assert lua.eval("F.GetActiveForm()") == 1 and lua.eval("F.GetActiveFormName()") == "Cat Form"
    lua.execute("forms[1].active = false; now = now + 0.11")
    assert lua.eval("F.GetActiveForm()") == 0 and lua.eval("F.GetActiveFormName()") == ""


def test_form_list_follows_invalidation_count_and_backstop():
    lua = form_runtime()
    assert lua.eval("F.GetFormIDBySpellID(24858)") is None
    # The form events invalidate: the changed list is read at once.
    lua.execute("forms[3].spellID = 24858; F.InvalidateCache(); F.InvalidateSpellMapping()")
    assert lua.eval("F.GetFormIDBySpellID(24858)") == 3
    assert lua.eval("F.GetFormIDBySpellID(783)") is None
    # A changed stance count needs no event.
    lua.execute("forms[3] = nil; now = now + 0.11; F.InvalidateSpellMapping()")
    assert lua.eval("F.GetFormIDBySpellID(24858)") is None
    # A change no event announced is still picked up by the backstop.
    lua.execute("forms[1].spellID = 783; F.InvalidateSpellMapping(); now = now + 0.11")
    assert lua.eval("F.GetFormIDBySpellID(783)") is None, "inside the list window"
    lua.execute("now = now + 1.0; F.InvalidateSpellMapping()")
    assert lua.eval("F.GetFormIDBySpellID(783)") == 1


def test_form_name_is_retried_until_loaded():
    lua = form_runtime()
    lua.execute("names[5487] = nil")
    assert lua.eval("F.GetActiveFormName()") == ""
    lua.execute("names[5487] = 'Bear Form'; now = now + 0.11")
    assert lua.eval("F.GetActiveFormName()") == "Bear Form", "retried on the next poll, not a second later"
    lua.execute("now = now + 0.11; nameReads = 0")
    lua.eval("F.GetActiveForm()")
    assert lua.eval("nameReads") == 0, "complete again: back to the slow cadence"


def key_runtime(show_flash):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute((ROOT / "Libs" / "LibStub" / "LibStub.lua").read_text(encoding="utf-8"))
    lua.execute("""
        now, flashes = 50, 0
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end end
        function IsShiftKeyDown() return false end
        function IsControlKeyDown() return false end
        function IsAltKeyDown() return false end
        function IsMouseButtonDown() return false end
        function IsKeyDown() return true end
        function InCombatLockdown() return false end
        frame = {scripts = {}}
        function frame:SetPropagateKeyboardInput() end
        function frame:SetScript(name, handler) self.scripts[name] = handler end
        function CreateFrame() return frame end
        LibStub:NewLibrary("JustAC-UIAnimations", 1).StartFlash = function() flashes = flashes + 1 end
        icon = {spellID = 100, normalizedHotkey = "F"}
        function icon:IsShown() return true end
        LibStub:NewLibrary("JustAC-UIFrameFactory", 1).icons = {[icon] = true}
        LibStub:NewLibrary("JustAC-BlizzardAPI", 1).GetDisplaySpellID = function(id) return id end
        addon = {db = {profile = {}}}
    """)
    lua.execute("addon.db.profile.showFlash = %s" % ("true" if show_flash else "false"))
    lua.execute((ROOT / "KeyPressDetector.lua").read_text(encoding="utf-8"))
    lua.execute("K = LibStub('JustAC-KeyPressDetector'); K.Create(addon)")
    return lua


def test_press_hold_does_not_depend_on_the_flash_option():
    for show_flash in (False, True):
        lua = key_runtime(show_flash)
        lua.execute("frame.scripts.OnKeyDown(frame, 'f')")
        assert lua.eval("icon.lastPressTime") == 50, show_flash
        assert lua.eval("flashes") == (1 if show_flash else 0), show_flash
        assert lua.eval("icon.hotkeyHeld") is True
        # A key no icon shows stamps nothing.
        lua.execute("icon.lastPressTime = nil; frame.scripts.OnKeyDown(frame, 'g')")
        assert lua.eval("icon.lastPressTime") is None
        # A completed cast (macro, click) feeds the same hold.
        lua.execute("now = 51; K.FlashSpell(addon, 100)")
        assert lua.eval("icon.lastPressTime") == 51, show_flash
        assert lua.eval("flashes") == (2 if show_flash else 0), show_flash
        lua.execute("icon.lastPressTime = nil; K.FlashSpell(addon, 200)")
        assert lua.eval("icon.lastPressTime") is None


def main():
    for test in (test_swallowed_bar_event_is_replayed, test_next_processed_event_carries_swallowed_slots,
                 test_page_change_reaches_the_scanner_ahead_of_the_throttle,
                 test_bar_events_in_combat_are_never_swallowed, test_aura_wake_can_build,
                 test_profile_switch_repicks_the_list, test_cast_start_reaches_the_dot_tracker,
                 test_form_list_is_not_rebuilt_on_every_poll,
                 test_form_list_follows_invalidation_count_and_backstop,
                 test_form_name_is_retried_until_loaded,
                 test_press_hold_does_not_depend_on_the_flash_option):
        test()
    print("core events: bar throttle replay, page change, aura wake, profile switch, cast start, "
          "form list cadence and press hold passed")


if __name__ == "__main__":
    main()
