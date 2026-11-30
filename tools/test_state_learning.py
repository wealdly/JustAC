# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""State that is learned, latched or remembered in BlizzardAPI/StateHelpers.lua.

Loads the whole real file under Lua 5.1 with stubbed client reads and checks, on both clients:
  * the defensive item latch is in-combat evidence only and is released when combat ends;
  * one crowd-control attempt records one immunity sighting however many "Immune" replies
    follow, and a later inference never reopens the count;
  * a cast-time crowd control still learns from the reply at the end of its cast, never
    across a target change or from the same spell sent somewhere else;
  * a delayed crowd control is no attempt: it opens no window and arms no check;
  * a target change expires the threshold memo, seconds and percent thresholds keep separate
    curves, the target's creature type is stored once per target while the read stays live,
    and the ability range read resolves the action bar scanner once.

Run: python tools/test_state_learning.py
"""
from pathlib import Path

from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent
SOURCE = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")

STUBS = """
    secret = {}
    now, inCombat = 100, false
    function GetTime() return now end
    function wipe(t) for k in pairs(t) do t[k] = nil end return t end
    function strsplit(sep, text)
        local parts = {}
        for part in (text .. sep):gmatch("(.-)%" .. sep) do parts[#parts + 1] = part end
        return unpack(parts)
    end
    function geterrorhandler() return function(e) error(e) end end
    function IsSecretValue(v) return rawequal(v, secret) end

    -- Frames: every registered frame gets the events it asked for.
    frames = {}
    function CreateFrame()
        local f = { events = {}, scripts = {} }
        function f:RegisterEvent(e) self.events[e] = true end
        function f:RegisterUnitEvent(e) self.events[e] = true end
        function f:SetScript(name, fn) self.scripts[name] = fn end
        frames[#frames + 1] = f
        return f
    end
    function Fire(event, ...)
        for _, f in ipairs(frames) do
            if f.events[event] and f.scripts.OnEvent then f.scripts.OnEvent(f, event, ...) end
        end
    end
    timers = {}
    C_Timer = { After = function(delay, fn) timers[#timers + 1] = fn end }
    function RunTimers()
        local due = timers
        timers = {}
        for _, fn in ipairs(due) do fn() end
        return #due
    end

    -- Units.
    target = { guid = "Creature-0-1-2-3-4242-0000A", name = "Wolf", type = "Beast" }
    hostile = {}
    health = { target = 0.5, player = 1 }
    nameCalls = 0
    function UnitGUID(u) if u == "target" then return target.guid end end
    function UnitName(u) if u == "target" then nameCalls = nameCalls + 1; return target.name end end
    function UnitCreatureType(u) if u == "target" then return target.type end end
    function UnitExists(u) return u == "target" or hostile[u] == true end
    function UnitCanAttack() return true end
    function UnitIsUnit(a, b) return a == b end
    function UnitAffectingCombat() return inCombat end
    function UnitCastingInfo() return nil end
    function UnitChannelInfo() return nil end
    C_CreatureInfo = {
        GetCreatureTypeIDs = function() return { 1, 3 } end,
        GetCreatureTypeInfo = function(id) return { name = id == 1 and "Beast" or "Demon" } end,
    }
    SPELL_FAILED_IMMUNE, IMMUNE = "Immune", "Immune."

    -- Items: the cooldown is unreadable in combat, as on Retail.
    C_Item = {
        GetItemCount = function() return 1 end,
        GetItemCooldown = function()
            if inCombat then return secret, secret end
            return 0, 0
        end,
        GetItemSpell = function() return "Healthstone", 6262 end,
    }

    -- Threshold curves: piecewise linear, evaluated by the stubbed engine reads.
    Enum = { LuaCurveType = { Linear = 1 } }
    curvesBuilt = 0
    C_CurveUtil = { CreateCurve = function()
        curvesBuilt = curvesBuilt + 1
        local c = { points = {} }
        function c:SetType() end
        function c:AddPoint(x, y) self.points[#self.points + 1] = { x, y } end
        function c:Evaluate(x)
            local p = self.points
            if x <= p[1][1] then return p[1][2] end
            for i = 2, #p do
                if x <= p[i][1] then
                    local a, b = p[i - 1], p[i]
                    if b[1] == a[1] then return b[2] end
                    return a[2] + (b[2] - a[2]) * (x - a[1]) / (b[1] - a[1])
                end
            end
            return p[#p][2]
        end
        return c
    end }
    function UnitHealthPercent(unit, _, curve) return curve:Evaluate(health[unit]) end

    -- Modules.
    scannerLookups, slotRange = 0, true
    C_ActionBar = { IsActionInRange = function() return slotRange end }
    local scanner = { GetDirectSlotForSpell = function() return 7 end }
    local abilities = {
        [100] = { kind = "cc", mech = 12, reach = "ranged" },                  -- instant stun
        [118] = { kind = "cc", mech = 17, reach = "ranged" },                  -- cast-time
        [192058] = { kind = "cc", mech = 12, reach = "ranged", delayed = true },
    }
    local spellDB = { GetInterruptAbility = function(id) return abilities[id] end }
    BlizzardAPI = {
        IsSecretValue = IsSecretValue,
        IsForever = function() return forever end,
        IsSecretZero = function(v) if IsSecretValue(v) then return nil end return v == 0 end,
        ResolveBaseSpellID = function(id) return id end,
    }
    LibStub = setmetatable({ NewLibrary = function() return {} end }, { __call = function(_, name)
        if name == "JustAC-BlizzardAPI" then return BlizzardAPI end
        if name == "JustAC-SpellDB" then return spellDB end
        if name == "JustAC-ActionBarScanner" then
            scannerLookups = scannerLookups + 1
            return scanner
        end
    end })

    function Sightings(mech)
        local db = JustACGlobal and JustACGlobal.ccImmuneMechs
        return db and db[4242 * 100 + mech] or 0
    end
    function Retarget() BlizzardAPI.RefreshTargetCreatureType(); Fire("PLAYER_TARGET_CHANGED") end
    function Sent(id) Fire("UNIT_SPELLCAST_SENT", "player", target.name, "cast", id) end
    function Succeeded(id) Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast", id) end
    function Immune() Fire("UNIT_COMBAT", "target", "IMMUNE", "", 0, 1) end
"""


def check_item_latch(lua):
    lua.execute("""
        local B = BlizzardAPI
        inCombat = true
        assert(B.CheckDefensiveItemState(5512) == true, "an unused item is offered")
        B.NoteDefensiveItemUse(6262)
        local usable, has, onCooldown = B.CheckDefensiveItemState(5512)
        assert(usable == false and has == true and onCooldown == true, "used in combat: on cooldown")
        -- Combat ends with no out-of-combat evaluation of the item (In Combat Only display).
        inCombat = false
        B.NotePlayerLeftCombat()
        inCombat = true
        assert(B.CheckDefensiveItemState(5512) == true, "the next fight does not inherit the latch")
        inCombat = false
        B.NoteDefensiveItemUse(6262)
        inCombat = true
        assert(B.CheckDefensiveItemState(5512) == true, "a use out of combat is not latched")
        inCombat = false
    """)


def check_one_sighting_per_attempt(lua):
    lua.execute("""
        local B = BlizzardAPI
        JustACGlobal = nil
        now = 200
        Retarget()
        Fire("UNIT_SPELLCAST_START", "target")
        Sent(100); Succeeded(100)
        B.NotifyCCCastOnTarget(100)
        Immune()
        assert(Sightings(12) == 1, "the engine's Immune is one sighting")
        Immune(); Immune()
        Fire("UI_ERROR_MESSAGE", 50, "Immune")
        assert(Sightings(12) == 1, "more replies inside the window add nothing")
        assert(RunTimers() == 1, "the cast-continued check was armed")
        assert(B.GetCCImmuneSignal() == "cast-continued@mech12")
        Immune()
        assert(Sightings(12) == 1, "an inference never reopens the count")
        now = now + 30
        Sent(100); Immune()
        assert(Sightings(12) == 1, "nor does a second press on the same target")
        Retarget()
        Sent(100); Immune()
        assert(Sightings(12) == 2, "the same mob type on a new target is the second sighting")
        -- An inference first still leaves room for the engine's word.
        Retarget()
        Fire("UNIT_SPELLCAST_START", "target")
        Sent(100); B.NotifyCCCastOnTarget(100); RunTimers()
        assert(Sightings(12) == 2, "cast-continued alone never reaches disk")
        Immune()
        assert(Sightings(12) == 3, "the engine's word after an inference counts once")
    """)


def check_cast_time_cc(lua):
    lua.execute("""
        local B = BlizzardAPI
        JustACGlobal = nil
        now = 300
        Retarget()
        Sent(118)
        now = now + 1.8
        Immune()
        assert(Sightings(17) == 0, "a reply outside the window teaches nothing")
        Succeeded(118)
        Immune()
        assert(Sightings(17) == 1 and B.GetCCImmuneSignal() == "unit-combat@mech17",
               "the cast completing restarts the window")

        -- A target change mid-cast: the completed cast says nothing about the new target.
        Retarget()
        Sent(118)
        now = now + 1
        Retarget()
        now = now + 0.8
        Succeeded(118); Immune()
        assert(Sightings(17) == 1 and B.GetCCImmuneSignal() == nil, "no learning across a target change")

        -- The same spell sent at a hostile mouseover is not the attempt on the target.
        Sent(118)
        hostile.mouseover = true
        UnitIsUnit = function() return false end
        now = now + 2
        Sent(118)
        now = now + 1.8
        Succeeded(118); Immune()
        assert(Sightings(17) == 1, "a cast sent elsewhere does not restart the window")
        hostile.mouseover = nil
        UnitIsUnit = function(a, b) return a == b end

        -- Another spell completing leaves the attempt alone.
        Retarget()
        Sent(118)
        now = now + 1.8
        Succeeded(100); Immune()
        assert(Sightings(17) == 1, "only the attempt's own cast restarts the window")

        -- The cast-continued check for a cast-time CC, from the caller's completed spell.
        Retarget()
        Fire("UNIT_SPELLCAST_START", "target")
        Sent(118)
        now = now + 1.8
        B.NotifyCCCastOnTarget()
        assert(RunTimers() == 0, "no spell given: the stale window arms nothing, as before")
        B.NotifyCCCastOnTarget(118)
        assert(RunTimers() == 1 and B.GetCCImmuneSignal() == "cast-continued@mech17",
               "the completed cast arms the check")
    """)


def check_delayed_cc(lua):
    lua.execute("""
        local B = BlizzardAPI
        JustACGlobal = nil
        now = 400
        Retarget()
        Fire("UNIT_SPELLCAST_START", "target")
        Sent(192058); Succeeded(192058)
        B.NotifyCCCastOnTarget(192058)
        assert(RunTimers() == 0 and B.GetCCImmuneSignal() == nil,
               "a delayed CC does not arm the cast-continued check")
        Immune()
        Fire("UI_ERROR_MESSAGE", 50, "Immune")
        assert(Sightings(12) == 0 and B.GetCCImmuneSignal() == nil,
               "it opens no window: an Immune meanwhile is some other hit")
        -- An earlier attempt's own window is left alone.
        Retarget()
        Sent(100)
        now = now + 1
        Sent(192058); Succeeded(192058)
        Immune()
        assert(Sightings(12) == 1 and B.GetCCImmuneSignal() == "unit-combat@mech12",
               "a delayed CC does not close the window of the attempt before it")
        Retarget()
        Fire("UNIT_SPELLCAST_START", "target")
        Sent(100); B.NotifyCCCastOnTarget(100)
        assert(RunTimers() == 1, "an instant CC on the same target still arms it")
    """)


def check_memos(lua):
    lua.execute("""
        local B = BlizzardAPI
        now = 500
        health.target = 0.1
        assert(B.IsUnitHealthBelow("target", 20) == true)
        health.target = 0.9
        assert(B.IsUnitHealthBelow("target", 20) == true, "inside the window the memo answers")
        Fire("PLAYER_TARGET_CHANGED")
        assert(B.IsUnitHealthBelow("target", 20) == false, "a new target is read fresh")
        health.target = 0.1
        Fire("PLAYER_REGEN_DISABLED")
        assert(B.IsUnitHealthBelow("target", 20) == false, "other events leave the window alone")

        -- Seconds and percent thresholds share the cache without sharing keys.
        local dur = { left = 3, frac = 0.5 }
        function dur:EvaluateRemainingDuration(curve) return curve:Evaluate(self.left) end
        function dur:EvaluateRemainingPercent(curve) return curve:Evaluate(self.frac) end
        local before = curvesBuilt
        assert(B.IsDurationBelowSeconds(dur, 5) == true)
        assert(B.IsDurationBelowPercent(dur, 5) == false, "5 percent is not 5 seconds")
        dur.left = 8
        assert(B.IsDurationBelowSeconds(dur, 5) == false)
        assert(B.IsDurationBelowSeconds(dur, 5.04) == false and curvesBuilt == before + 2,
               "one curve per threshold, reused")
        assert(B.IsDurationBelowPercent(dur, 0) == false)
        dur.left = 0.5
        assert(B.IsDurationBelowSeconds(dur, 0.03) == false and curvesBuilt == before + 4,
               "a seconds threshold that rounds to zero is not the zero percent curve")
        assert(B.IsDurationBelowSeconds(dur, 0) == nil and B.IsDurationBelowSeconds(dur, nil) == nil)

        -- Creature type: stored once per target, read live every call.
        JustACGlobal = nil
        target.name, target.type = "Wolf", "Beast"
        Retarget()
        assert(JustACGlobal.creatureTypeCache.Wolf == 1)
        local calls = nameCalls
        for _ = 1, 3 do assert(B.GetTargetCreatureTypeID() == 1) end
        assert(nameCalls == calls, "the stored pair is not rewritten")
        target.type = "Demon"
        for _ = 1, 3 do assert(B.GetTargetCreatureTypeID() == 3, "the type is still read live") end
        assert(nameCalls == calls + 1 and JustACGlobal.creatureTypeCache.Wolf == 3,
               "a changed type is stored once")
        target.type = secret
        assert(B.GetTargetCreatureTypeID() == 3, "an unreadable type falls back to the stored name")
        target.type = "Beast"

        -- Ability range: the scanner is resolved once; the button's verdict still wins.
        scannerLookups = 0
        assert(B.AbilityInRange(133) == true)
        slotRange = false
        assert(B.AbilityInRange(133) == false and B.AbilityInRange(116, "target") == false)
        assert(scannerLookups == 1, "one module lookup")
        slotRange = true
    """)


def main():
    for forever in (False, True):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(STUBS)
        lua.globals().forever = forever
        lua.execute("assert(loadstring(...))()", SOURCE)
        check_item_latch(lua)
        check_one_sighting_per_attempt(lua)
        check_cast_time_cc(lua)
        check_delayed_cc(lua)
        check_memos(lua)
    print("state learning: both clients passed the item latch release, one sighting per attempt, "
          "cast-time and delayed crowd control, target-change memo expiry, threshold keys, "
          "creature type storage and the range module lookup")


if __name__ == "__main__":
    main()
