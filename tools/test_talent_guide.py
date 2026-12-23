# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Talent Guide (TalentGuide.lua): the next levelling talent to highlight on WoW Forever.
#   - on retail the module registers nothing (no frame, no event, no order data)
#   - the generated orders are current with their sources (the generator checks the trees)
#   - NextPick follows the order, accepts an alternative as the step, leaves the player's own
#     points alone (optional steps give way, last first), answers nothing when a read fails
#   - the build followed is the one the player picked, else the one closest to the talents they
#     had when the talent window first showed them (the class default with none), never changed after
#   - on by default (JustAC.lua); the player's untick wins
#   - the tooltip says why: the build, how it was picked, the key talent coming up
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


def check_followed(fv):
    """With no pick of the player's own: the build closest to the talents taken."""
    fv.execute("""
        profile = {}
        have, unreadable, configID = {}, {}, 1
        C_ClassTalents = { GetActiveConfigID = function() return configID end }
        C_Traits = {
            GetConfigInfo = function() return { treeIDs = { 10 } } end,
            GetTreeNodes = function()
                local nodes, seen = {}, {}
                for _, order in pairs(LibStub("JustAC-SpellDB").TALENT_ORDERS[class]) do
                    for _, step in ipairs(type(order) == "table" and order or {}) do
                        for _, n in ipairs({ step[1], unpack(step.alt or {}) }) do
                            if not seen[n] then seen[n] = true; nodes[#nodes + 1] = n end
                        end
                    end
                end
                return nodes
            end,
            GetNodeInfo = function(_, n)
                if unreadable[n] then error("unreadable") end
                return { isVisible = not hidden, ranksPurchased = have[n] or 0, canPurchaseRank = true, maxRanks = 5 }
            end,
        }
        function followed()
            local _, _, tree, why = LibStub("JustAC-TalentGuide").Builds()
            return tree, why
        end
        -- Follow each build a point at a time; list every point where another build is followed
        -- although the points so far are not that build's own first points too.
        function replay()
            local bad = {}
            for token, byTree in pairs(LibStub("JustAC-SpellDB").TALENT_ORDERS) do
                class = token
                local function firstPoints(order, n)
                    local list = {}
                    for _, step in ipairs(order) do
                        for _ = 1, step[2] do
                            if #list < n then list[#list + 1] = step[1] end
                        end
                    end
                    return table.concat(list, ",")
                end
                for tree, order in pairs(byTree) do
                    if type(order) == "table" then
                        have = {}
                        local n = 0
                        for _, step in ipairs(order) do
                            for _ = 1, step[2] do
                                have[step[1]] = (have[step[1]] or 0) + 1
                                n = n + 1
                                local got = followed()
                                if got ~= tree and firstPoints(byTree[got], n) ~= firstPoints(order, n) then
                                    bad[#bad + 1] = token .. " " .. tree .. " at " .. n .. " -> " .. got
                                end
                            end
                        end
                    end
                end
            end
            have = {}
            return table.concat(bad, "; ")
        end
    """)
    followed = fv.globals().followed
    check("a build's first points lead to it", fv.globals().replay(), "")

    first = fv.eval('LibStub("JustAC-SpellDB").TALENT_ORDERS.WARRIOR.fury[1]')
    CRUELTY = {first[1]: first[2]}

    def taken(cls, have):
        fv.execute("char = {}; class = '%s'; have = { %s }" % (cls, ", ".join("[%d] = %d" % kv for kv in have.items())))
        return followed()
    check("no talents: the class default", taken("DRUID", {}), ("feral", "default"))
    check("balance begun", taken("DRUID", {104923: 3}), ("balance", "closest"))
    check("bear begun", taken("DRUID", {104938: 5, 104943: 2, 104940: 3}), ("feral_bear", "closest"))
    check("a talent no build takes first: where it comes soonest", taken("DRUID", {104922: 2}), ("restoration", "closest"))
    check("cruelty first: fury, though arms takes it late", taken("WARRIOR", CRUELTY), ("fury", "closest"))
    check("one spare point in Ferocity is no bear", taken("DRUID", {104938: 5, 104939: 5, 104923: 3}),
          ("feral", "default"))
    # Settled once, when the talent window first shows the talents; nothing taken later changes it.
    def later(have):
        fv.execute("have = { %s }" % ", ".join("[%d] = %d" % kv for kv in have.items()))
        return followed()
    taken("DRUID", {104923: 3})
    check("window not opened yet: nothing settled", fv.eval("char.talentBuild"), None)
    fv.execute("""
        shown, windowConfig = true, 1
        PlayerSpellsFrame = { TalentsFrame = { GetConfigID = function() return windowConfig end,
            GetTalentButtonByNodeID = function() end, IsVisible = function() return shown end } }
    """)
    fv.execute("profile.highlightNextTalent = false")
    taken("DRUID", {104923: 3})
    check("highlight off: nothing settled", fv.eval("char.talentBuild"), None)
    fv.execute("profile.highlightNextTalent = true")
    check("window open: settled on balance", taken("DRUID", {104923: 3}), ("balance", "closest"))
    check("many points elsewhere: still balance", later({104923: 3, 104938: 5, 104939: 5, 104943: 2}), ("balance", "closest"))
    check("respec: still balance", later({}), ("balance", "closest"))
    check("window open, no talents: settled on the default", taken("DRUID", {}), ("feral", "default"))
    check("then balance talents: still the default", later({104923: 5, 104925: 3}), ("feral", "default"))
    fv.execute("profile.talentBuild = { DRUID = 'restoration' }")
    check("the player's pick wins over the settled build", followed(), ("restoration", "chosen"))
    fv.execute("profile = { highlightNextTalent = true }; char = { talentBuild = 'gone' }")
    check("a settled build the data no longer has: settled again", followed(), ("balance", "closest"))
    fv.execute("char = {}; unreadable = { [104938] = true }")
    check("a talent cannot be read: the default, not settled", (followed(), fv.eval("char.talentBuild")),
          (("feral", "default"), None))
    fv.execute("unreadable = {}; hidden = true")
    check("every talent hidden: the default, not settled", (followed(), fv.eval("char.talentBuild")),
          (("feral", "default"), None))
    fv.execute("hidden = false; configID = nil")
    check("no active config: settled on what the window shows", (followed(), fv.eval("char.talentBuild")),
          (("balance", "closest"), "balance"))
    fv.execute("char = {}; windowConfig = nil")
    check("no talents loaded: the default, not settled", (followed(), fv.eval("char.talentBuild")),
          (("feral", "default"), None))
    fv.execute("configID = 1; PlayerSpellsFrame = nil; have = {}")


def check_tooltip(fv):
    """The highlighted talent's tooltip lines."""
    fv.execute("""
        LibStub:NewLibrary("AceLocale-3.0").GetLocale = function()
            return setmetatable({}, { __index = function(_, k)
                return (k == "Talent Guide Next" or k == "Talent Guide Key") and k .. ": %s" or k
            end })
        end
        LibStub:NewLibrary("JustAC-RotationImport").PlayStyleChoices = function()
            return { choices = { { key = "feral", name = "Feral" } } }
        end
        local names = { [1] = "One", [3] = "Three", [4] = "Four" }
        C_Spell = { GetSpellName = function(id) return names[id] end }
        local window = { GetTalentButtonByNodeID = function(_, n)
            return { GetSpellID = function() return n end }
        end }
        function why(pick) return table.concat(LibStub("JustAC-TalentGuide")._WhyLines(window, pick), " / ") end
        -- 1 is highlighted; 2 is already held; 3 is optional; 4 is the first single-rank talent left.
        order = { { 1, 5 }, { 2, 1 }, { 3, 1, opt = true }, { 4, 1 }, { 5, 1 } }
        ranks = { [1] = 0, [2] = 1, [3] = 0, [4] = 0, [5] = 0 }
        most = { [1] = 5, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }
        function key(from) return LibStub("JustAC-TalentGuide").KeyTalent(order, order[from], function(n) return ranks[n], most[n] end) end
    """)
    key = fv.globals().key
    check("key talent: the next single-rank one, not held, not optional", key(1), 4)
    check("key talent: only after the highlighted step", key(4), 5)
    check("key talent: none left", key(5), None)
    fv.execute("order[5] = { 5, 1, alt = { 6 } }; ranks[6], most[6] = 1, 1")
    check("key talent: not when its alternative is held", key(4), None)
    why = fv.eval("function(w, k, opt) return why({ tree = 'feral', how = w, key = k, step = { 1, 5, opt = opt } }) end")
    check("why: closest build", why("closest", 4, None),
          "Talent Guide Next: Feral / Talent Guide Closest / Talent Guide Key: Four")
    check("why: default build", why("default", None, True),
          "Talent Guide Next: Feral / Talent Guide Default / Talent Guide Optional")
    check("why: the player's own pick", why("chosen", None, None), "Talent Guide Next: Feral / Talent Guide Chosen")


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
    check("stat line, three ranks", stat_line("ROGUE", "combat"), "AGILITY > STRENGTH > STAMINA")
    check("stat line, a shared rank", stat_line("PRIEST", "shadow"), "SPIRIT = INTELLECT > STAMINA")
    fv.execute('LibStub("JustAC-SpellDB").TALENT_ORDERS.WARLOCK.demonology.stats = nil')
    check("stat line, a build with none", stat_line("WARLOCK", "demonology"), None)
    # The switch: the profile's own value, on by default.
    on = fv.eval('LibStub("JustAC-TalentGuide").IsEnabled')
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    check("on by default", "\n        highlightNextTalent = true," in core, True)
    fv.execute("profile.highlightNextTalent = true")
    check("ticked: on", on(), True)
    fv.execute("profile.highlightNextTalent = false")
    check("unticked: off", on(), False)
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

    check_followed(fv)
    check_tooltip(fv)

    if failures:
        print("FAIL")
        for f in failures:
            print("  " + f)
        sys.exit(1)
    print("OK: talent guide (retail gate, generated data, next pick)")


if __name__ == "__main__":
    main()
