# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Custom priority lists: one per spec on Retail; on Forever one per class, or per tree once
the player chooses one in Play Style.

Loads the real SpellDB.lua on both clients and checks SpellDB.GetCustomListKey and
SpellDB.EnsureCustomList: the key, a chosen tree starting from a copy of the list last used
(or the class list), automatic never making tree lists, and that the source is copied, never
moved.

Run: python tools/test_custom_list_key.py
"""
from pathlib import Path

from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
C_Spell = {}
C_SpecializationInfo = { GetSpecialization = function() return 1 end }
playerClass = "WARRIOR"
function UnitClass() return "Warrior", playerClass end
GetTime = function() return 0 end
"""


def load(forever):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    if forever:
        lua.execute("WOW_PROJECT_CAMELOT = 18; WOW_PROJECT_ID = 18")
        lua.execute("""chosen = nil
            LibStub:NewLibrary("JustAC-RotationImport").GetChosenTree = function() return chosen end""")
    lua.execute((ROOT / "SpellDB.lua").read_text(encoding="utf-8"))
    return lua


def check(expected, actual, what):
    assert expected == actual, f"{what}: expected {expected!r}, got {actual!r}"


def main():
    retail = load(False)
    check("WARRIOR_1", retail.eval("(LibStub('JustAC-SpellDB').GetCustomListKey())"), "retail: the spec key")

    lua = load(True)
    run = lua.execute
    key = lua.eval("function(p) local S = LibStub('JustAC-SpellDB'); S.EnsureCustomList(p); return (S.GetCustomListKey()) end")
    run("profile = { customQueue = { WARRIOR_F = { enabled = true, spells = { 1, 2 }, leadMode = 'safe' } } }")
    g = lua.globals()

    check("WARRIOR_F", key(g.profile), "automatic Play Style: the class list")
    check(None, g.profile.customQueueLastTree, "the class list is not remembered as a tree")
    check(None, lua.eval("profile.customQueue['WARRIOR_F:arms']"), "automatic makes no tree lists")

    run("chosen = 'arms'")
    check("WARRIOR_F:arms", key(g.profile), "a chosen tree: its own list")
    check("1,2", lua.eval("table.concat(profile.customQueue['WARRIOR_F:arms'].spells, ',')"),
          "the first chosen tree starts from the class list")
    check(True, lua.eval("profile.customQueue['WARRIOR_F:arms'].enabled"), "...in use if it was")
    check("safe", lua.eval("profile.customQueue['WARRIOR_F:arms'].leadMode"), "...with its settings")
    run("table.insert(profile.customQueue['WARRIOR_F:arms'].spells, 3)")
    check(2, lua.eval("#profile.customQueue.WARRIOR_F.spells"), "copied, never moved or shared")

    run("chosen = 'fury'")
    check("WARRIOR_F:fury", key(g.profile), "another chosen tree")
    check("1,2,3", lua.eval("table.concat(profile.customQueue['WARRIOR_F:fury'].spells, ',')"),
          "a new chosen tree starts from the list last used")
    run("profile.customQueue['WARRIOR_F:fury'].spells = { 9 }")
    run("chosen = 'arms'")
    key(g.profile)
    check("1,2,3", lua.eval("table.concat(profile.customQueue['WARRIOR_F:arms'].spells, ',')"),
          "going back finds the tree's own list unchanged")
    run("chosen = nil")
    check("WARRIOR_F", key(g.profile), "back to automatic: the class list again")
    check("1,2", lua.eval("table.concat(profile.customQueue.WARRIOR_F.spells, ',')"),
          "the class list is untouched by the tree lists")
    check("WARRIOR_F", key(None), "no profile: just the key")

    print("Custom list key: per spec on Retail; on Forever per class, per chosen tree, copied on first use")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
