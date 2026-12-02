# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""KillTime (display-only kill-time estimate): the band, learning from solo kills, and the
lognormal remaining-time and landing odds. Loads the real KillTime.lua and generated
Data/Forever/KillTime.lua.

Run: python tools/test_kill_time.py
"""
import math
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        local libs = {}
        LibStub = setmetatable({}, { __call = function(_, name) return libs[name] end })
        function LibStub:NewLibrary(name) libs[name] = libs[name] or {}; return libs[name] end
        secret = {}
        now, grouped, enemies, inCombat = 100, false, 1, true
        units = { player = { level = 20, guid = "Player-1" } }
        function GetTime() return now end
        local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
        B.IsSecretValue = function(v) return rawequal(v, secret) end
        B.IsForever = function() return true end
        B.IsGrouped = function() return grouped end
        B.GetEngagedEnemyCount = function() return enemies end
        local S = LibStub:NewLibrary("JustAC-SpellDB")
        S.IsForever = function() return true end
        local RI = LibStub:NewLibrary("JustAC-RotationImport")
        tree = "arms"
        RI.GetTalentTree = function() return tree end
        RI.GetForeverTree = function() return followed or tree end
        local function u(unit) return units[unit] or {} end
        function UnitExists(unit) return units[unit] ~= nil end
        function UnitCanAttack(_, unit) return u(unit).hostile == true end
        function UnitIsDead(unit) return u(unit).dead == true end
        function UnitIsPlayer(unit) return unit == "player" end
        function UnitClassification(unit) return u(unit).class end
        function UnitLevel(unit) return u(unit).level end
        function UnitGUID(unit) return u(unit).guid end
        function UnitAffectingCombat() return inCombat end
        frames = {}
        function CreateFrame()
            local f = { events = {} }
            function f:RegisterEvent(e) self.events[e] = true end
            function f:SetScript(_, fn) self.fn = fn end
            frames[#frames + 1] = f
            return f
        end
        function Fire(event, a, b) for _, f in ipairs(frames) do if f.events[event] then f.fn(f, event, a, b) end end end
        function Target(level, class, guid)
            units.target = { level = level, class = class or "normal", hostile = true, guid = guid or ("Creature-" .. level) }
        end
    """)
    lua.execute((ROOT / "Data" / "Forever" / "KillTime.lua").read_text(encoding="utf-8"))
    lua.execute((ROOT / "KillTime.lua").read_text(encoding="utf-8"))
    K = lua.eval('LibStub("JustAC-KillTime")')
    count = 0

    def check(cond, label):
        nonlocal count
        assert cond, label
        count += 1

    slope = K.Slope(20)
    check(abs(math.log(4) / slope - 11.0) < 0.3, "level 20 quarter line near 11 below")

    # The band: regular, solo, by the slope; unknown otherwise.
    lua.execute('Target(20)')
    est = K.Estimate()
    check(est.gap == 0 and abs(est.share - 1) < 1e-9 and not est.insignificant, "even level: regular")
    check(est.learned == 0 and est.typical == K.PRIOR_SECONDS, "no kills yet: the prior")
    lua.execute('Target(8)')
    check(K.Estimate().insignificant, "12 below at level 20: insignificant")
    lua.execute('Target(11)')
    check(not K.Estimate().insignificant, "9 below at level 20: not yet")
    lua.execute('Target(8, "elite")')
    check(K.Estimate() is None, "an elite is unknown here")
    lua.execute('Target(8); grouped = true')
    check(K.Estimate() is None, "grouped is unknown here")
    lua.execute('grouped = nil')
    check(K.Estimate() is None, "unread group state is unknown")
    lua.execute('grouped = false; units.target.level = secret')
    check(K.Estimate() is None, "a secret level is unknown")
    lua.execute('Target(25)')
    check(K.Estimate().share == 1, "a higher level counts as even")

    # Learning: a solo kill of one regular enemy, normalized to an even kill.
    def kill(level, seconds, guid=None):
        g = guid or "Creature-%d-%d" % (level, int(lua.eval("now")))
        lua.execute('Target(%d, "normal", "%s"); Fire("PLAYER_REGEN_DISABLED"); now = now + %g; '
                    'Fire("PARTY_KILL", "Me", "%s"); Fire("PLAYER_REGEN_ENABLED"); now = now + 30'
                    % (level, g, seconds, g))

    kill(15, 6.0)
    samples = lua.eval('JustACGlobal.killTime["Player-1"].samples')
    check(abs(samples[1] - 6.0 * math.exp(5 * slope)) < 1e-6, "normalized to an even kill")
    for i in range(4):
        kill(20, 10.0 + i)
    typical, n = K.TypicalEven(20)
    check(n == 5, "five kills learned")
    expected = sorted([6.0 * math.exp(5 * slope), 10.0, 11.0, 12.0, 13.0])[2]
    check(abs(typical - expected) < 1e-9, "median of the five")
    # Not learned: a pack, a group, an elite, a kill never engaged, a secret victim.
    lua.execute('enemies = 2')
    kill(20, 30.0)
    lua.execute('enemies = 1; grouped = true')
    kill(20, 30.0)
    lua.execute('grouped = false')
    lua.execute('Target(20, "elite", "Creature-E"); Fire("PLAYER_REGEN_DISABLED"); now = now + 40; '
                'Fire("PARTY_KILL", "Me", "Creature-E"); Fire("PLAYER_REGEN_ENABLED")')
    check(not K.OnKill("Creature-never"), "a kill never engaged")
    check(not K.OnKill(lua.eval("secret")), "a secret victim")
    check(K.TypicalEven(20)[1] == 5, "none of those were learned")
    # A target swap in combat engages the new target; out of combat it does not.
    lua.execute('inCombat = true; Target(20, "normal", "Creature-S"); Fire("PLAYER_TARGET_CHANGED"); now = now + 9; '
                'Fire("PARTY_KILL", "Me", "Creature-S"); Fire("PLAYER_REGEN_ENABLED")')
    check(K.TypicalEven(20)[1] == 6, "the swapped-to target was learned")
    # A new level band or talent tree starts over.
    lua.execute('units.player.level = 25')
    check(K.TypicalEven(25)[1] == 0, "a new level band resets")
    # A druid's list changes with every shapeshift; the learned kills belong to the talent tree.
    lua.execute("""LibStub("JustAC-RotationImport").ParentTree = function(k)
        if k == "feral_bear" or k == "feral_caster" then return "feral" end return k end
        units.player.level = 20; tree = "feral_caster" """)
    for _ in range(5):
        kill(20, 12.0)
    lua.execute('tree = "feral_bear"')
    check(K.TypicalEven(20)[1] == 5, "shapeshifting keeps the learned kills")
    lua.execute('tree = "balance"')
    for _ in range(5):
        kill(20, 12.0)
    lua.execute('followed = "feral"')
    check(K.TypicalEven(20)[1] == 5, "a Balance druid in Cat Form is still Balance")
    lua.execute('followed = nil')
    lua.execute('units.player.level = 20; tree = "fury"')
    check(K.TypicalEven(20)[1] == 0, "a new tree resets")

    # Lognormal remaining time and landing odds.
    phi = K._Phi
    for x in (-2.5, -1, 0, 0.7, 2.2):
        check(abs(phi(x) - 0.5 * (1 + math.erf(x / math.sqrt(2)))) < 2e-7, "Phi(%g)" % x)
    median, sigma = 4.0, K.SIGMA
    check(abs(K.Remaining(median, 0) - median * math.exp(sigma * sigma / 2)) < 1e-9, "remaining at the pull is the mean")
    check(K.Remaining(median, 2) < K.Remaining(median, 0), "less left after two seconds")
    check(abs(K.AliveOdds(median, 0, 0) - 1) < 1e-9, "alive now")
    check(abs(K.AliveOdds(median, median, 0) - 0.5) < 1e-6, "even odds at the median")
    check(K.AliveOdds(median, 3.5, 0) < 0.75, "a 3.5 s shot on a 4 s typical kill misses the 3 in 4 line")

    lua.execute('tree = "arms"; Target(8)')
    text = K.Describe(3.5)
    check(text is not None and "band=insignificant" in text and "lands3.5s=" in text, "describe line")
    print("kill time: %d checks passed" % count)


if __name__ == "__main__":
    main()
