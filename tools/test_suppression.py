# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# When neither surface advises (JustAC:UpdateAlternateControlState), and when a reminder to buff
# up is worth showing (PrecombatEngine ReadyingForFight), and the first-run intro, run outside the game.
#
# Run: python tools/test_suppression.py
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def cut(rel, start, end):
    text = (ROOT / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
    at = text.index(start)
    return text[at:text.index(end, at)]


def check_suppression():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        secret = {}
        JustAC = { db = { profile = {} } }
        BlizzardAPI = { IsSecretValue = function(v) return rawequal(v, secret) end }
        function UnitIsDeadOrGhost() return dead end
        function UnitIsFeignDeath() return feign end
        function UnitHasVehicleUI() return vehicle end
        function HasVehicleActionBar() return false end
        function IsPossessBarVisible() return possess end
        C_PetBattles = { IsInBattle = function() return battle end }
        function Hidden(setup)
            dead, feign, vehicle, possess, battle = false, false, false, false, false
            JustAC.db.profile.isManualMode = false
            loadstring = loadstring or load
            loadstring(setup)()
            JustAC:UpdateAlternateControlState()
            return JustAC.playerInAlternateControl
        end
    """ + cut("JustAC.lua", "local function PlayerIsDead()", "\n--- Pause or resume the display."))
    hidden = lua.globals().Hidden
    for setup, want in (
        ("", False), ("dead = true", True), ("dead, feign = true, true", False), ("dead = secret", False),
        ("dead, feign = true, secret", True), ("vehicle = true", True), ("possess = true", True),
        ("battle = true", True), ("JustAC.db.profile.isManualMode = true", True), ("C_PetBattles = nil", False),
    ):
        assert hidden(setup) is want, setup


def check_readying():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        state = {}
        function ReadableBool(v) if v == "secret" then return nil end return v and true or false end
        function IsMounted() return state.mounted end
        function IsFlying() return state.flying end
        function UnitOnTaxi() return state.taxi end
        function IsResting() return state.resting end
        function UnitInVehicle() return state.vehicle end
        function UnitIsDeadOrGhost() return state.dead end
        function Ready(key, value) state = {}; if key then state[key] = value end return ReadyingForFight() end
    """ + cut("PrecombatEngine.lua", "ReadyingForFight = function()", "\n--- The player's stealth"))
    ready = lua.globals().Ready
    assert ready(None, None) is True, "standing in the world"
    for key in ("mounted", "flying", "taxi", "resting", "vehicle", "dead"):
        assert ready(key, True) is False, key


def check_intro():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        timers, shows = {}, 0
        UIFrameFactory = { ShowIntroTip = function() shows = shows + 1; return visible end }
        JustAC = {}
        function JustAC:ScheduleRepeatingTimer(f) timers[#timers + 1] = f; return #timers end
        function JustAC:CancelTimer(id) timers[id] = false end
        function Tick() for _, f in ipairs(timers) do if f then f() end end end
        function Start(firstRun, characters, intro)
            timers, shows, visible = {}, 0, false
            JustAC.introSession = nil
            local sv = { char = {} }
            for i = 1, characters do sv.char["c" .. i] = {} end
            JustAC.db = { global = { intro = intro }, char = { firstRun = firstRun }, sv = sv }
            JustAC:StartIntro()
            return JustAC.db.global.intro
        end
    """ + cut("JustAC.lua", "function JustAC:StartIntro()", "\n--- Lock/unlock the panel"))
    g = lua.globals()
    assert g.Start(True, 1, None) == "pending", "a new account: pending"
    lua.execute("Tick()")
    assert g.JustAC.introSession is None and g.JustAC.db["global"].intro == "pending", \
        "panel not on screen yet: nothing is held back, still pending"
    lua.execute("visible = true; Tick(); Tick()")
    assert g.JustAC.introSession is True and g.JustAC.db["global"].intro == "done" and g.shows == 2, \
        "shown once: that session holds the other prompts, and it is done"
    assert g.Start(True, 2, None) == "done", "another character already saved: not a new account"
    assert g.Start(False, 1, None) == "done", "not a first run: not a new account"
    assert g.Start(True, 1, "done") == "done" and len(g.timers) == 0, "done stays done"


if __name__ == "__main__":
    check_suppression()
    check_readying()
    check_intro()
    print("suppression: dead, vehicle, possession, pet battle, paused; buff reminders only where a fight could start")
