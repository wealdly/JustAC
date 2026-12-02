# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Cooldown state in BlizzardAPI/CooldownTracking.lua, run outside the game against the real file:
# the GCD look-ahead after our own cast, the one own-cooldown probe per readiness read, and
# which events drop the base cooldown cache and the damage baseline.
#
# Run: python tools/test_cooldown_state.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

from wow_stubs import toggle_attacks_lua

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
B.IsSecretValue = function(v) return v == "secret" end
B.Unsecret = function(v) if v == "secret" then return nil end return v end
forever = false
B.IsForever = function() return forever end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function geterrorhandler() return function(e) error(e) end end
now = 100
function GetTime() return now end
inCombat = false
function InCombatLockdown() return inCombat end
-- Event frames, and the scratch Cooldown widget that turns a duration object into a plain
-- shown / hidden answer.
local frames = {}
function CreateFrame(kind)
    local f = { events = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:RegisterUnitEvent(e) self.events[e] = true end
    function f:SetScript(_, fn) self.script = fn end
    function f:Hide() end
    if kind == "Cooldown" then
        function f:SetCooldownFromDurationObject(d) self.shown = d ~= nil and d.left > 0 end
        function f:SetCooldown() self.shown = false end
        function f:IsShown() if shownSecret then return "secret" end return self.shown end
    end
    frames[#frames + 1] = f
    return f
end
function Fire(event, ...)
    for _, f in ipairs(frames) do
        if f.events[event] and f.script then f.script(f, event, ...) end
    end
end
-- Duration objects are { left = seconds }: gcd is the GCD reference's (61304), own[spellID]
-- a spell's own cooldown with the GCD left out. cooldownInfo[spellID] is the flag table.
gcd, own, cooldownInfo = nil, {}, {}
C_Spell = {
    DoesSpellExist = function(id) return id == 61304 end,
    GetSpellCooldown = function(id) return cooldownInfo[id] end,
    GetSpellCooldownDuration = function(id, ignoreGCD)
        if ignoreGCD then return own[id] end
        if id == 61304 then return gcd end
    end,
}
B.IsDurationBelowSeconds = function(d, s) return d.left <= s end
baseCdMs = {}
function GetSpellBaseCooldown(id) return baseCdMs[id] end
shapeshiftForm = 1
function GetShapeshiftForm() return shapeshiftForm end
-- The sheet: a wand at 20 a shot every 2s (10 a second).
function UnitAttackSpeed() return 2, nil, 2 end
function UnitRangedDamage() return 2, 20, 20 end
function UnitDamage() return 10, 10 end
function UnitLevel() return 5 end
function GetSpellBonusDamage() return 0 end
"""


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(toggle_attacks_lua('LibStub:NewLibrary("JustAC-SpellDB")'))
    lua.execute((ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8"))
    B = lua.eval('LibStub("JustAC-BlizzardAPI")')
    g = lua.globals()
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    def at(t):
        g.now = t

    def ready(spell):
        return B.IsSpellReady(spell)[0]

    # The look-ahead memo is dropped by our own cast. An ability with a second of its own
    # cooldown left is not ready while no GCD runs; the press that starts one makes it the
    # press for the GCD's end at once, not a memo's length later.
    lua.execute("cooldownInfo[100] = { isActive = true, isOnGCD = false }; own[100] = { left = 1.0 }")
    at(100)
    check(ready(100) is False, "no GCD running: a second of cooldown is not ready")
    at(100.03)
    lua.execute("gcd = { left = 1.5 }")
    check(ready(100) is False, "without a cast of ours the memo stands for its 0.1s")
    B.NoteCastGCD(200)
    check(ready(100) is True, "our cast started a GCD: the look-ahead is read again")
    at(100.06)
    lua.execute("own[100] = { left = 5 }")
    check(ready(100) is True, "the per-spell memo stands between casts")
    B.NoteCastGCD("secret")
    check(ready(100) is False, "any cast of ours drops it, an unreadable id too")
    at(100.3)
    lua.execute("gcd = nil; own[100] = { left = 1.0 }")
    check(ready(100) is False, "no GCD again: literal readiness")

    # One own-cooldown probe per readiness read (Forever in combat: flags only, timers secret).
    lua.execute("""
        local B = LibStub("JustAC-BlizzardAPI")
        local probe = B.IsSpellOnCooldown
        probes = 0
        B.IsSpellOnCooldown = function(id) probes = probes + 1; return probe(id) end
        forever = true
        gcd = { left = 1.0 }
        cooldownInfo[300] = { isActive = true, isOnGCD = true, duration = "secret", startTime = "secret" }
        own[300] = { left = 30 }
        cooldownInfo[301] = { isActive = true, duration = "secret", startTime = "secret" }
        cooldownInfo[302] = { isActive = true, isOnGCD = true, duration = "secret", startTime = "secret" }
    """)
    at(200)
    check(ready(300) is False and g.probes == 1, ("a cooldown under the GCD is probed once", g.probes))
    g.probes = 0
    check(ready(301) is True and g.probes == 1, ("an unflagged lockout is still probed", g.probes))
    g.probes = 0
    check(ready(302) is True and g.probes == 1, ("GCD only: ready on the first probe", g.probes))
    lua.execute("forever = false")

    # Retail 12.1.7: the widget's shown state is secret. The threshold gate answers instead, and
    # when that cannot either, the cooldown flags do. Never an error, never "on cooldown" by doubt.
    lua.execute("""
        local B = LibStub("JustAC-BlizzardAPI")
        shownSecret = true
        below = B.IsDurationBelowSeconds
        own[500], own[501] = { left = 30 }, { left = 0 }
        cooldownInfo[500] = { isActive = true, isOnGCD = true, duration = "secret", startTime = "secret" }
        cooldownInfo[501] = { isActive = true, isOnGCD = true, duration = "secret", startTime = "secret" }
        gcd = { left = 1.0 }
    """)
    at(250)
    check(B.IsSpellOnCooldown(500) is True and B.IsSpellOnCooldown(501) is False, "secret shown state: the threshold gate")
    check(ready(500) is False and ready(501) is True, "readiness through it, a cooldown under the GCD included")
    check(B.IsGlobalCooldownRunning() is True, "GCD running")
    check(B.CooldownEndsWithin(500, 10) is False and B.CooldownEndsWithin(501, 10) is True, "ends within")
    lua.execute("LibStub('JustAC-BlizzardAPI').IsDurationBelowSeconds = function() return nil end")
    lua.execute("cooldownInfo[502] = { isActive = true, isOnGCD = false }; own[502] = { left = 9 }")
    lua.execute("cooldownInfo[503] = { isActive = false }; own[503] = { left = 0 }")
    lua.execute("cooldownInfo[504] = { isActive = 'secret' }; own[504] = { left = 9 }")
    at(260)
    check([B.IsSpellOnCooldown(i) for i in (500, 502, 503, 504)] == [False, True, False, False], "then the flags")
    # Under a GCD the flags cannot tell: our own cast and the base cooldown do, until seen ready.
    lua.execute("""
        baseCdMs[505] = 30000
        own[505] = { left = 30 }
        cooldownInfo[505] = { isActive = true, isOnGCD = true, duration = "secret", startTime = "secret" }
    """)
    B.GetBaseCooldownSeconds(505)
    B.NoteOwnCast(505)
    at(261)
    check(B.IsSpellOnCooldown(505) is True and ready(505) is False, "our cast a second ago: on cooldown under the GCD")
    lua.execute("cooldownInfo[505].isActive, cooldownInfo[505].isOnGCD = false, nil")
    at(263)
    check(ready(505) is True, "a reset: the flags show no cooldown")
    lua.execute("cooldownInfo[505].isActive, cooldownInfo[505].isOnGCD = true, true")
    at(264)
    check(ready(505) is True, "and the next GCD does not bring the old cast back")
    B.NoteOwnCast(505)
    at(295)
    check(B.IsSpellOnCooldown(505) is False, "past its base cooldown")
    # The same closure on WoW Forever: a wand shot flags every spell, so the flag alone is no cooldown.
    lua.execute("""
        forever = true
        LibStub("JustAC-BlizzardAPI").GetSwingWindow = function() end
        baseCdMs[506], baseCdMs[507] = 0, 8000
        for id = 506, 507 do
            own[id] = { left = 8 }
            cooldownInfo[id] = { isActive = true, duration = "secret", startTime = "secret" }
        end
    """)
    B.GetBaseCooldownSeconds(506); B.GetBaseCooldownSeconds(507)
    check(ready(506) is True and ready(507) is False, "no cooldown of its own: ready; with one and no cast seen: the flag")
    B.NoteOwnCast(507)
    at(298)
    check(ready(507) is False and B.CooldownEndsWithin(507, 4) is False and B.CooldownEndsWithin(507, 6) is True, "cast 3s ago, 8s cooldown")
    at(304)
    check(ready(507) is True, "over: a shot's flag does not hold it back")
    lua.execute("forever = false")
    # The flags come before the gate: a gate that calls every cooldown over (12.1.7) changes nothing.
    lua.execute("LibStub('JustAC-BlizzardAPI').IsDurationBelowSeconds = function() return true end")
    check(B.IsSpellOnCooldown(502) is True and B.IsSpellOnCooldown(503) is False, "flags before a wrong gate")
    lua.execute("LibStub('JustAC-BlizzardAPI').IsDurationBelowSeconds = function() return nil end")
    at(296)
    check(B.IsGlobalCooldownRunning() is None and B.CooldownEndsWithin(502, 10) is None, "unknown stays unknown")
    check(B.IsDurationObjectActive(lua.eval("own[500]")) is None, "unreadable is nil")
    lua.execute("shownSecret = false; LibStub('JustAC-BlizzardAPI').IsDurationBelowSeconds = below; gcd = nil")

    # Base cooldowns move with talents only; the damage baseline also with a level and a real
    # form change. A form event that changes no form drops neither.
    lua.execute("forever = true; baseCdMs[400] = 30000")
    check(B.GetBaseCooldownSeconds(400) == 30, "base cooldown read and cached")
    lua.execute("baseCdMs[400] = 45000")

    def baseline_after(event, why, expect_kept):
        g.inCombat = False
        B.RefreshDamageBaseline()
        check(B.GetAutoAttackDPS(5019, True) == 10, "baseline populated: " + why)
        g.inCombat = True
        g.Fire(event)
        g.inCombat = False
        kept = B.GetAutoAttackDPS(5019, True) == 10
        check(kept == expect_kept, why)

    baseline_after("UPDATE_SHAPESHIFT_FORM", "the first form event counts as a change", False)
    baseline_after("UPDATE_SHAPESHIFT_FORM", "a form event with the same form keeps the baseline", True)
    g.shapeshiftForm = 2
    baseline_after("UPDATE_SHAPESHIFT_FORM", "a real form change drops the baseline", False)
    baseline_after("UPDATE_SHAPESHIFT_FORMS", "a rebuilt form list alone drops nothing", True)
    baseline_after("UPDATE_SHAPESHIFT_FORM", "after a rebuild the next form event counts", False)
    g.shapeshiftForm = "secret"
    baseline_after("UPDATE_SHAPESHIFT_FORM", "an unreadable form counts as a change", False)
    baseline_after("UPDATE_SHAPESHIFT_FORM", "and keeps counting while unreadable", False)
    check(B.PeekBaseCooldownSeconds(400) == 30, "form changes keep the base cooldown cache")
    baseline_after("PLAYER_LEVEL_UP", "a level drops the baseline", False)
    check(B.PeekBaseCooldownSeconds(400) == 30, "a level keeps the base cooldown cache")
    baseline_after("PLAYER_TALENT_UPDATE", "talents drop the baseline", False)
    check(B.PeekBaseCooldownSeconds(400) == 30, "until it is read again the last value stands")
    check(B.GetBaseCooldownSeconds(400) == 45, "talents drop the base cooldown cache")
    check(B.PeekBaseCooldownSeconds(400) == 45, "and the new value replaces it")

    for why in bad:
        print("  FAIL", why)
    print("cooldown state: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
