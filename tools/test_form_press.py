# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""A form or stance press from the cast event to the icon, through the real code of each module:

- JustAC tells the queue about a form press that landed, and the queue keeps what it showed until the
  game reports the new form;
- a gap closer behind the player's stance macro goes from the engine through the queue's gap closer
  stage to the icon's face and click, and is gone from the next build that does not offer it.

Run: python tools/test_form_press.py
"""
from pathlib import Path

from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent
QUEUE = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")


def function(source, start):
    """The source of one top-level function."""
    at = source.index(start)
    return source[at:source.index("\nend\n", at) + len("\nend\n")]


def runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        libs = {}
        LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
            { __call = function(_, n) return libs[n] end })
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        now, formID = 100, 0
        GetTime = function() return now end
        GetShapeshiftFormID = function() return formID end
        UnitAffectingCombat = function() return false end
        BlizzardAPI = LibStub:NewLibrary("JustAC-BlizzardAPI")
        BlizzardAPI.IsForever = function() return true end
        BlizzardAPI.HasGamePick = function() return false end
        BlizzardAPI.IsSecretValue = function() return false end
        BlizzardAPI.GetDisplaySpellID = function(id) return id end
        SpellQueue = LibStub:NewLibrary("JustAC-SpellQueue")
        SpellQueue._lastCtx = {}
        LibStub:NewLibrary("JustAC-FormCache").GetFormIDBySpellID = function(id) if id == 5487 then return 1 end end
    """)
    lua.execute((ROOT / "SpellQueueBars.lua").read_text(encoding="utf-8"))
    return lua


def check_settling():
    lua = runtime()
    # The head of the real queue call, up to where the build itself starts.
    head = function(QUEUE, "function SpellQueue.GetCurrentSpellQueue()")
    head = head[:head.index("    wipe(filterResultCache)")] + "    builds = builds + 1\n    return lastSpellIDs\nend\n"
    lua.execute("""
        builds, lastSpellIDs, lastQueueUpdate, lastShouldShowQueue = 0, { 5487 }, 0, false
        BlizzardAPI.GetProfile = function() return {} end
        EvaluateQueueVisibility = function() return true end
    """ + head)
    addon = function((ROOT / "JustAC.lua").read_text(encoding="utf-8"), "function JustAC:OnSpellcastSucceeded(")
    lua.execute("JustAC = { ForceUpdateAll = function() end }\n" + addon)

    def builds(at, pressed=None):
        lua.globals().now = at
        if pressed:
            lua.execute("JustAC:OnSpellcastSucceeded('UNIT_SPELLCAST_SUCCEEDED', 'player', 'guid', %d)" % pressed)
        before = lua.globals().builds
        assert list(lua.globals().SpellQueue.GetCurrentSpellQueue().values()) in ([5487], []), "the queue it had"
        return lua.globals().builds - before

    assert builds(101) == 1, "no press: every call builds"
    assert builds(102, 5487) == 0 and builds(102.2) == 0, "Bear Form landed, still reported as no form: kept"
    lua.globals().formID = 5
    assert builds(102.29) == 1, "reported: a build for the new form"
    assert builds(103, 8921) == 1, "any other spell builds at once"
    assert builds(104, 5487) == 0 and builds(104.4) == 1, "a form that never moves holds it only briefly"
    lua.execute("lastSpellIDs = {}")
    assert builds(105, 5487) == 1, "nothing to keep"


def check_closer():
    lua = runtime()
    lua.execute("""
        C_SpellBook = { IsSpellInSpellBook = function() return true end }
        Enum = { SpellBookSpellBank = { Player = 0 } }
        UnitExists = function() return true end
        UnitIsDead = function() return false end
        UnitCanAttack = function() return true end
        UnitPowerType = function() return 1 end
        UnitLevel = function() return 20 end
        IsStealthed = function() return false end
        stance, usable, hidden = 2, false, nil
        for name, fn in pairs({
            ResolveSpellID = function(id) return id end, IsSpellReady = function() return true end,
            IsSpellUsable = function() return usable, false end, AbilityInRange = function() return true end,
            IsUnitPowerBelow = function() return true end, GetNumShapeshiftForms = function() return 2 end,
            GetShapeshiftFormInfo = function(i) return 1, i == stance, true, i == 1 and 2457 or 71 end,
        }) do BlizzardAPI[name] = fn end
        SpellQueue.IsSpellBlacklisted = function(id) return id == hidden end
        SpellQueue._ContinuousCost = function() return nil end
        libs["JustAC-FormCache"].GetActiveForm = function() return stance end
        LibStub:NewLibrary("JustAC-ActionBarScanner").GetShiftMacroHotkey = function(id, form)
            if id == 100 and form == 2457 then return "F1", false end
        end
        local DB = LibStub:NewLibrary("JustAC-SpellDB")
        SpellQueue._EnemyRunsIn = function() return false end
        SpellDB = DB   -- the queue's own local
        DB.GetSpecKey = function() return "WARRIOR_F" end
        DB.CLASS_GAPCLOSER_DEFAULTS = { WARRIOR_F = { 100 } }
        DB.IsTargetWithin = function() return within end
        BlizzardAPI.MarkResolvedIDs = function(list, set) for _, id in ipairs(list) do set[id] = true end end
        within = false
        addon = { db = { profile = { gapClosers = { enabled = true } } } }
        function addon:GetProfile() return self.db.profile end
        cachedAddon = addon
        displacedPrimary, syntheticProcs, gcSuppressScratch, pinnedAlwaysShow = {}, {}, {}, {}
    """)
    lua.execute((ROOT / "GapCloserEngine.lua").read_text(encoding="utf-8"))
    lua.execute("cachedGapCloserEngine = libs['JustAC-GapCloserEngine']\n"
                + function(QUEUE, "function SpellQueue._StageGapCloser(b)"))
    stage = lua.eval("""function(change)
        now = now + 10
        load(change)()
        local b = { spellCount = 1, maxIcons = 4, recommendedSpells = { 78 }, addedSpellIDs = { [78] = true } }
        SpellQueue._StageGapCloser(b)
        local lead = b.recommendedSpells[1]
        local face, key = SpellQueue.GetShiftFace(lead)
        return lead, face, key, SpellQueue.GetClickedSpell(lead), b.addedSpellIDs[100] == true
    end""")
    assert stage("") == (2457, 100, "F1", 100, True), "the stance press, shown as Charge with the macro's key"
    assert stage("usable = true") == (100, None, None, 100, True), "in the stance: Charge itself, no stale face"
    assert lua.eval("SpellQueue.GetClickedSpell(2457)") == 2457, "the stance is itself again"
    assert stage("usable = false")[0] == 2457
    assert stage("within = true")[:4] == (78, None, None, 78), "in melee: no closer"
    assert lua.eval("SpellQueue._closerShift") is None, "and nothing kept from the last build"
    assert stage("within = false; hidden = 100")[0] == 78, "a click that hides it hides Charge, and the offer goes"
    icons = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8")
    menu = icons[icons.index("function UIFrameFactory.OpenPanelMenu("):]
    menu = menu[:menu.index("\nend\n")]
    assert "ClickedSpell(shownSpell)" in menu and "addon:ToggleSpellBlacklist(spellID)" in menu, \
        "the menu is about what the icon shows"


if __name__ == "__main__":
    check_settling()
    check_closer()
    print("form press: kept until the game reports the form; a closer behind a stance macro, engine to icon")
