# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Town Mode: in a city or inn, out of combat and with no enemy targeted, a speed ability the
player can use leads the damage queue and the rest follows it. Loads the real SpellQueueTown.lua.

Run: python tools/test_town_mode.py
"""
import re
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
TRAVEL, DASH, DASH2, WOLF, CHEETAH, PACK, SPRINT, SPRINT3 = 783, 1850, 9821, 2645, 5118, 13159, 2983, 11305
SKYSIGHT, SKYSIGHT_BUFF = 1259686, 1259688
WOLF_TALENTED = 1238640


def runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        forever, cls, secret = true, "DRUID", {}
        resting, enemy, moving, mounted, taxi, stealthed, outdoors = true, false, true, false, false, false, true
        form, known, auras, unusable, cooling, blocked, aurasSecret = 0, {}, {}, {}, {}, {}, false
        ranks = { [1850] = { 1850, 9821 }, [2983] = { 2983, 8696, 11305 } }
        for _, c in pairs({ ranks[1850], ranks[2983] }) do for _, id in ipairs(c) do ranks[id] = c end end
        local libs = {}
        LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
            { __call = function(_, n) return libs[n] end })
        SQ = LibStub:NewLibrary("JustAC-SpellQueue")
        SQ._IsLiveAttackableTarget = function() return enemy end
        SQ.IsSpellBlacklisted = function(id) return blocked[id] == true end
        local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
        B.IsForever = function() return forever end
        B.IsSecretValue = function(v) return rawequal(v, secret) end
        B.AreAurasSecret = function() return aurasSecret end
        B.IsSpellAvailable = function(id) return known[id] == true end
        B.IsSpellUsable = function(id) return not unusable[id] end
        B.IsSpellReady = function(id) return not cooling[id] end
        castTime, replaced = {}, {}
        B.GetDisplaySpellID = function(id) return replaced[id] or id end
        B.GetCachedSpellInfo = function(id) return { castTime = castTime[id] or 0 } end
        LibStub:NewLibrary("JustAC-SpellDB").IsMoveCastableNow = function(_, info) return info.castTime == 0 end
        local RI = LibStub:NewLibrary("JustAC-RotationImport")
        RI.RankChain = function(id) return forever and ranks[id] or nil end
        RI.HighestKnownRank = function(id)
            local c = ranks[id] or { id }
            for i = #c, 1, -1 do if known[c[i]] then return c[i] end end
        end
        C_UnitAuras = { GetPlayerAuraBySpellID = function(id) return auras[id] end }
        function UnitClass() return "", cls end
        function IsResting() return resting end
        function IsPlayerMoving() return moving end
        function IsMounted() return mounted end
        function UnitOnTaxi() return taxi end
        function IsStealthed() return stealthed end
        function IsOutdoors() return outdoors end
        function GetShapeshiftFormID() return form end
        now, last, attacks = 0, {}, { 11, 12 }
        -- One build as the queue makes it: take the old boost off, build (an empty build keeps
        -- the last queue), then the Town stage. Returns the finished queue.
        function Build(fields)
            local b = { inCombat = false, maxIcons = 4, profile = { townMode = true } }
            for k, v in pairs(fields or {}) do b[k] = v end
            SQ._EndTownBoost(last)
            if #attacks > 0 then
                wipe(last)
                for i, id in ipairs(attacks) do last[i] = id end
            end
            SQ._StageTown(b, last)
            for i, id in ipairs(last) do if rawequal(id, secret) then last[i] = "secret" end end
            return table.concat(last, ",")
        end
    """)
    lua.execute((ROOT / "SpellQueueTown.lua").read_text(encoding="utf-8"))
    return lua


def check_class(cls, known, want, forever=True, setup=""):
    lua = runtime()
    lua.execute("cls = '%s'; forever = %s; %s; %s" % (
        cls, str(forever).lower(), "".join("known[%d] = true;" % k for k in known), setup))
    got = lua.globals().Build()
    want = ",".join(map(str, want + [11, 12]))
    assert got == want, (cls, known, setup, got, want)


def check_queue_call():
    """Where the real GetCurrentSpellQueue calls it: the boost comes off before the stages and
    before the channel hold, and goes on after everything else."""
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    body = source[source.index("function SpellQueue.GetCurrentSpellQueue()"):]
    body = body[:body.index("\nend\n")]
    hold = body[body.index("if BlizzardAPI.IsPlayerChanneling and"):body.index("    local now = GetTime()")]
    assert "_EndTownBoost(lastSpellIDs)" in hold, "a fishing cast does not hold the speed ability"
    build = body.index("_EndTownBoost(lastSpellIDs)", body.index("    local now = GetTime()"))
    assert body.index("lastQueueUpdate < throttleInterval") < build < body.index("_StagePrimary(b)")
    assert body.index("_StageMissingBar(b, lastSpellIDs)") < body.index("_StageTown(b, lastSpellIDs)")
    assert "\nSpellQueue._IsLiveAttackableTarget = IsLiveAttackableTarget\n" in source, "what Town Mode asks"


def main():
    check_queue_call()
    # Each class's speed ability; the queue alone for a class without one, or one not learned yet.
    check_class("DRUID", [TRAVEL], [TRAVEL])
    check_class("DRUID", [], [])
    check_class("SHAMAN", [WOLF], [WOLF])
    check_class("HUNTER", [CHEETAH], [CHEETAH])
    check_class("ROGUE", [2983, 8696, SPRINT3], [SPRINT3])   # the highest rank known
    check_class("WARRIOR", [], [])
    check_class("DRUID", [TRAVEL], [TRAVEL], forever=False)
    check_class("SHAMAN", [WOLF], [WOLF], forever=False)
    check_class("ROGUE", [SPRINT], [SPRINT], forever=False)
    check_class("HUNTER", [CHEETAH], [], forever=False)
    # In Cat Form: Dash, then Travel Form while it is cooling down. Out of it, Dash cannot be cast.
    check_class("DRUID", [TRAVEL, DASH, DASH2], [DASH2], setup="form = 1")
    check_class("DRUID", [TRAVEL, DASH], [TRAVEL], setup="form = 1; cooling[1850] = true")
    check_class("DRUID", [TRAVEL, DASH, DASH2], [TRAVEL])
    check_class("DRUID", [TRAVEL, DASH], [TRAVEL], setup="form = 5")
    # The racial: any class, after the class's own, with a short cast that walking would break.
    cast = "castTime[%d] = 500; " % SKYSIGHT
    check_class("WARRIOR", [SKYSIGHT], [SKYSIGHT], setup=cast + "moving = false")
    check_class("WARRIOR", [SKYSIGHT], [], setup=cast)
    check_class("ROGUE", [SPRINT, SKYSIGHT], [SPRINT], setup=cast + "moving = false")
    check_class("ROGUE", [SPRINT, SKYSIGHT], [SKYSIGHT], setup=cast + "moving = false; cooling[2983] = true")
    check_class("ROGUE", [SPRINT, SKYSIGHT], [], setup="auras[%d] = {}" % SKYSIGHT_BUFF)
    check_class("WARRIOR", [SKYSIGHT], [], forever=False, setup="moving = false")
    # Never one that cannot be pressed here, or that the player hid.
    check_class("DRUID", [TRAVEL], [], setup="outdoors = false")
    check_class("SHAMAN", [WOLF], [], setup="outdoors = false")
    # Forever's Ghost Wolf: a cast walking would break, until its talent makes it instant, indoors too.
    check_class("SHAMAN", [WOLF], [], setup="castTime[2645] = 3000")
    check_class("SHAMAN", [WOLF], [WOLF], setup="castTime[2645] = 3000; moving = false")
    for where in ("true", "false"):
        check_class("SHAMAN", [WOLF], [WOLF_TALENTED],
                    setup="castTime[2645] = 3000; replaced[2645] = 1238640; outdoors = " + where)
    check_class("SHAMAN", [WOLF], [WOLF], forever=False, setup="outdoors = false")
    check_class("SHAMAN", [WOLF], [], setup="unusable[2645] = true")
    check_class("ROGUE", [SPRINT], [], setup="cooling[2983] = true")
    check_class("ROGUE", [SPRINT], [], setup="blocked[2983] = true")
    # Nothing while already fast, stealthed, or when the auras cannot be read.
    for fast in ("mounted = true", "taxi = true", "form = 3", "form = 4", "form = 27", "form = 16",
                 "form = secret", "auras[783] = {}", "stealthed = true", "aurasSecret = true", "auras[9821] = secret"):
        check_class("DRUID", [TRAVEL], [], setup=fast)
    check_class("HUNTER", [CHEETAH], [], setup="auras[%d] = {}" % PACK)
    check_class("ROGUE", [SPRINT], [], setup="auras[%d] = {}" % SPRINT3)

    # Where it steps aside: the queue as built.
    for field in ("{ inCombat = true }", "{ profile = { townMode = false } }"):
        lua = runtime()
        lua.execute("known[783] = true")
        assert lua.eval("Build(%s)" % field) == "11,12", field
    for state in ("resting = false", "resting = secret", "enemy = true"):
        lua = runtime()
        lua.execute("known[783] = true; " + state)
        assert lua.globals().Build() == "11,12", state

    # The queue keeps its length limit, lists the ability once, and copes with a hidden id.
    lua = runtime()
    build, run = lua.globals().Build, lua.execute
    run("known[783] = true; attacks = { 11, 12, 13, 14 }")
    assert build() == "783,11,12,13", "trimmed to the icons shown"
    run("attacks = { 11, 783, 12 }")
    assert build() == "783,11,12", "moved up, not repeated"
    run("attacks = { secret, 12 }")
    assert build() == "783,secret,12"

    # Nothing to attack with: the ability stands alone, steady over builds, and goes with the town.
    lua = runtime()
    build, run = lua.globals().Build, lua.execute
    run("known[783] = true; attacks = {}")
    assert [build(), build(), build()] == ["783"] * 3
    run("resting = false")
    assert build() == "", "a build that finds nothing does not keep it after town"
    run("resting = true; attacks = { 11 }")
    assert build() == "783,11"
    run("attacks = {}")
    assert build() == "783,11", "the kept queue is not eaten away"
    assert lua.eval("Build({ profile = { townMode = false } })") == "11", "turned off while it shows"
    assert build() == "783,11"
    assert lua.eval("(function() SQ._EndTownBoost(last); return table.concat(last, ',') end)()") == "11", "a fishing cast"

    # Wired in: after the library it extends, off by default, rebuilt on entering an inn.
    toc = (ROOT / "JustAC.toc").read_text(encoding="utf-8")
    assert toc.index("SpellQueue.lua") < toc.index("SpellQueueTown.lua")
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    assert "\n        townMode = false," in core, "off by default"
    assert 'RegisterEvent("PLAYER_UPDATE_RESTING"' in core, "entering or leaving an inn rebuilds the queue"
    panel = (ROOT / "Options" / "StandardQueue.lua").read_text(encoding="utf-8")
    assert re.search(r"p\.townMode\s*= D\.townMode", panel), "the page's reset covers it"
    print("town mode: a speed ability leads the queue in town, the rest of the queue follows")


if __name__ == "__main__":
    main()
