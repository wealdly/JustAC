# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Talent Guide (TalentGuide.lua): the next levelling talent to highlight on WoW Forever.
#   - on retail the module registers nothing (no frame, no event, no order data)
#   - the generated orders are current with their sources (the generator checks the trees)
#   - NextPick follows the order, accepts an alternative as the step, leaves the player's own
#     points alone (optional steps give way, last first), answers nothing when a read fails
#   - the build followed is the class default until the player picks another
#   - left alone, the highlight is on only for a character first seen below level 10
#
# Run: python tools/test_talent_guide.py
import subprocess
import sys
from pathlib import Path

from lupa.lua51 import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
function CreateFrame() error("retail must not create a frame") end
LibStub:NewLibrary("JustAC-SpellDB").IsForever = function() return false end
"""

FOREVER_PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local frame = setmetatable({}, { __index = function() return function() end end })
function CreateFrame() return frame end
function wipe(t) for k in pairs(t) do t[k] = nil end end
class, profile = "DRUID", {}
function UnitClass() return "", class end
LibStub:NewLibrary("JustAC-SpellDB").IsForever = function() return true end
level, char = 30, {}
function UnitLevel() return level end
LibStub:NewLibrary("JustAC-BlizzardAPI").GetProfile = function() return profile end
LibStub("JustAC-BlizzardAPI").GetAddon = function() return { db = { profile = profile, char = char } } end
"""

# A small order over made-up nodes: A or B, then C, then two optional steps, then G.
A, B, C, D, E, F, G, OWN = 1, 2, 3, 4, 5, 6, 7, 9
HARNESS = """
local TG = LibStub("JustAC-TalentGuide")
local order = {
    { 1, 5, alt = { 2 } },
    { 3, 3 },
    { 4, 1, opt = true, alt = { 5 } },
    { 6, 2, opt = true },
    { 7, 1 },
}
-- have: node -> ranks; buyable: node -> true; unreadable: node -> true
function pick(have, buyable, spent, unreadable, gone)
    local node, step = TG.NextPick(order, function(n)
        if unreadable[n] then return nil end
        if gone and gone[n] then return false end
        return have[n] or 0, buyable[n] == true
    end, spent)
    return node, step and step.opt == true
end
function others(have, buyable, spent)
    local _, _, list = TG.NextPick(order, function(n) return have[n] or 0, buyable[n] == true end, spent)
    return list and table.concat(list, ",")
end
"""

failures = []


def check(name, got, want):
    if got != want:
        failures.append("%s: got %r, want %r" % (name, got, want))


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    orders = (ROOT / "Data" / "Forever" / "TalentOrders.lua").read_text(encoding="utf-8")

    # Retail: the data file registers nothing and the module makes no frame (CreateFrame raises).
    lua.execute(orders)
    lua.execute((ROOT / "TalentGuide.lua").read_text(encoding="utf-8"))
    check("retail: no order data", lua.eval('LibStub("JustAC-SpellDB").TALENT_ORDERS'), None)
    check("retail: no refresh entry point", lua.eval('LibStub("JustAC-TalentGuide").Refresh'), None)

    # The generated file matches its sources.
    fresh = subprocess.run([sys.executable, str(ROOT / "tools" / "gen_forever_talents.py"), "--print"],
                           capture_output=True, text=True, encoding="utf-8")
    check("generator runs", fresh.returncode, 0)
    check("generated orders are current", fresh.stdout.strip(), orders.strip())

    # Every build has its play-style line (the Leveling Build tooltips), in TalentGuide.lua.
    guide = (ROOT / "TalentGuide.lua").read_text(encoding="utf-8")
    for path in sorted((ROOT / "tools" / "forever-talent-orders").glob("*.txt")):
        cls, _, tree = path.stem.partition("_")
        key = 'L["Talent Build %s %s"]' % (cls.title(), tree.replace("_", " ").title())
        check("play-style line for %s" % path.stem, "%s = %s" % (tree, key) in guide, True)

    lua.execute(HARNESS)
    pick = lua.globals().pick

    def run(have, buyable, unreadable=(), gone=()):
        return pick(lua.table_from(have), lua.table_from({n: True for n in buyable}),
                    sum(have.values()), lua.table_from({n: True for n in unreadable}),
                    lua.table_from({n: True for n in gone}))

    check("fresh character: the first step", run({}, [A, B, OWN])[0], A)
    check("alternative started: finish it", run({B: 3}, [A, B, OWN])[0], B)
    check("alternative taken: the step is done", run({B: 5}, [A, C])[0], C)
    check("nothing can be bought: no highlight", run({A: 5}, [])[0], None)
    check("a read failed: no highlight", run({A: 5}, [C], unreadable=[G])[0], None)
    # A talent the game removed drops out; the rest of the order still stands.
    check("a later talent is gone: the order still stands", run({A: 5}, [C], gone=[G])[0], C)
    check("a step's talent is gone: its alternative leads", run({}, [B, OWN], gone=[A])[0], B)
    check("a whole step is gone: the next step", run({}, [C, OWN], gone=[A, B])[0], C)

    upto = {A: 5, C: 3}
    later = [D, E, F, G]
    check("optional step is offered", run(upto, later), (D, True))
    check("its alternative fills it", run({**upto, E: 1}, later)[0], F)

    # The player's own points come out of the optional steps, last first.
    check("2 own points: the last optional step gives way", run({**upto, OWN: 2}, later)[0], D)
    check("3 own points: every optional step gives way", run({**upto, OWN: 3}, later)[0], G)

    # The other talent of a step is offered only while the step is untouched: one or the other.
    def alts(have, buyable):
        return lua.globals().others(lua.table_from(have), lua.table_from({n: True for n in buyable}),
                                    sum(have.values()))
    check("untouched step: the alternative is offered too", alts({}, [A, B, OWN]), "2")
    check("started step: no alternative", alts({A: 2}, [A, B, OWN]), "")
    check("alternative not buyable: not offered", alts({}, [A, OWN]), "")
    check("a step with no alternative", alts({A: 5}, [C]), "")

    check("order complete: no highlight", run({A: 5, C: 3, D: 1, F: 2, G: 1}, [OWN])[0], None)

    # Forever: the build followed is the class default until the player picks another, and a
    # stored pick the data no longer has falls back to the default.
    fv = LuaRuntime(unpack_returned_tuples=True)
    fv.execute(FOREVER_PRELUDE)
    fv.execute(orders)
    fv.execute((ROOT / "TalentGuide.lua").read_text(encoding="utf-8"))
    builds = fv.eval("""function()
        local class, trees, current = LibStub("JustAC-TalentGuide").Builds()
        return class, trees and table.concat(trees, ","), current
    end""")
    check("druid: default build first, default followed", builds(), ("DRUID", "feral,balance,feral_bear,restoration", "feral"))
    fv.execute("profile.talentBuild = { DRUID = 'balance' }")
    check("druid: the chosen build is followed", builds()[2], "balance")
    fv.execute("profile.talentBuild = { DRUID = 'survival' }")
    check("druid: a pick with no build falls back", builds()[2], "feral")
    # Stat priority: best first, two that share a rank joined by "="; nil for a build with none.
    stat_line = fv.eval('LibStub("JustAC-TalentGuide").StatLine')
    check("stat line, three ranks", stat_line("DRUID", "feral"), "AGILITY > STRENGTH > STAMINA")
    check("stat line, a shared rank", stat_line("PRIEST", "shadow"), "SPIRIT = INTELLECT > STAMINA")
    check("stat line, a build with none", stat_line("WARLOCK", "demonology"), None)
    # Left alone, the highlight is on only for a character first seen below level 10, and stays
    # on as it levels; the player's own tick or untick wins.
    on = fv.eval('LibStub("JustAC-TalentGuide").IsEnabled')
    check("level 30, never seen low: off", on(), False)
    fv.execute("level = 6")
    check("level 6: on", on(), True)
    fv.execute("level = 31")
    check("the same character later: still on", on(), True)
    fv.execute("profile.highlightNextTalent = false")
    check("unticked: off", on(), False)
    fv.execute("profile.highlightNextTalent = true; char = {}")
    check("ticked on an older character: on", on(), True)
    fv.execute("class = 'MAGE'")
    check("mage: default first", builds(), ("MAGE", "frost,fire", "frost"))

    # Reading the talents: hidden or unlisted reads as gone (false); listed but unreadable stays
    # unknown (nil), so the guide stops rather than skipping a step it cannot see.
    fv.execute("""
        C_Traits = {
            GetConfigInfo = function() return { treeIDs = { 10 } } end,
            GetTreeNodes = function() return { 1, 2, 3, 4 } end,
            GetNodeInfo = function(_, n)
                if n == 1 then return { isVisible = true, ranksPurchased = 2, canPurchaseRank = true } end
                if n == 2 then return { isVisible = false, ranksPurchased = 0 } end
                if n == 3 then error("unreadable") end
                return { isVisible = true }
            end,
        }
        local TG = LibStub("JustAC-TalentGuide")
        spentRead = TG._ReadNodes(1)
        function readNode(n) local r, c = TG._ReadNode(n); return tostring(r) .. "/" .. tostring(c) end
    """)
    check("read: spent", fv.eval("spentRead"), 2)
    check("read: listed", fv.eval("readNode(1)"), "2/true")
    check("read: hidden is gone", fv.eval("readNode(2)"), "false/nil")
    check("read: failed read stays unknown", fv.eval("readNode(3)"), "nil/nil")
    check("read: no ranks stays unknown", fv.eval("readNode(4)"), "nil/nil")
    check("read: unlisted is gone", fv.eval("readNode(99)"), "false/nil")

    if failures:
        print("FAIL")
        for f in failures:
            print("  " + f)
        sys.exit(1)
    print("OK: talent guide (retail gate, generated data, next pick)")


if __name__ == "__main__":
    main()
