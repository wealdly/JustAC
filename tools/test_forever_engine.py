# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The Forever half of RotationImport, run outside the game against the real file: which
# talent tree gets installed, that every rank of a chain finds the entry, and that the
# pool additions offer the rank the player would press. The talent and spell reads are
# stubbed - they are the game's answers, and the point is what the module does with them.
#
# Run: python tools/test_forever_engine.py
import sys
from pathlib import Path

from wow_stubs import LuaRuntime

SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent / "RotationImport.lua"

PRELUDE = r"""
libs = {}
LibStub = setmetatable({ NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end },
    { __call = function(_, name) return libs[name] end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
libs["JustAC-SpellDB"] = { GetSpecKey = function() return specKey, "WARRIOR" end, CLASS_GAPCLOSER_DEFAULTS = {},
    IsForever = function() return true end,
    FOREVER_TREE_GEAR = { WARRIOR_F = { protection = { {4, 64} } } } }
shield = nil        -- true / false / nil (unreadable)
profile = {}
libs["JustAC-BlizzardAPI"] = { ResolveSpellID = function(id) return id end,
    GetProfile = function() return profile end,
    HasEquippedItemClass = function(classID, mask)
        assert(classID == 4 and mask == 64)
        return shield
    end }
fighting = false
function UnitAffectingCombat() return fighting end
known = {}
function IsPlayerSpell(id) return known[id] == true end
form = 0
function GetShapeshiftFormID() return form end
spent = {}          -- groupID -> points
groups = {}         -- { {groupID=, displayName=} }
C_SpecializationInfo = { GetSpecialization = function() return 1 end,
    GetSpecializationInfo = function() return 1491 end }
C_ClassTalents = { GetActiveConfigID = function() return 7 end,
    GetTraitTreeForSpec = function() return 99 end }
C_Traits = { GetGroupDisplayInfoByTreeID = function() return groups end,
    GetGroupCurrencyInfo = function(_, ids)
        local out = {}
        for i, id in ipairs(ids) do out[i] = { traitNodeGroupID = id, currencyInfos = { { spent = spent[id] or 0 } } } end
        return out
    end }
specKey = "WARRIOR_F"
"""

DATA = r"""
local RI = LibStub("JustAC-RotationImport")
RI.RegisterForever({
  WARRIOR_F = {
    default = "arms",
    arms = { st = { {id=78,gates={}}, {id=772,gates={},delegated=true} } },
    fury = { st = { {id=23881,gates={}} } },
    protection = { st = { {id=23922,gates={}} } },
  },
  DRUID_F = {
    default = "feral",
    feral = { st = { {id=5221,gates={}} } },
    feral_bear = { st = { {id=6807,gates={}} } },
  },
}, { [78] = {78, 284, 285} }, {
  WARRIOR_F = { 78, 772, 23881, 20554 },   -- class abilities (rank 1) + a damage racial
}, { [78] = 6, [772] = 0 })
return RI
"""


# An entry whose top-level "known" condition fails is left out of the list: the spellbook
# decides it, so shown it would be a wait that never clears.
def known_conditions():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute("specKey = 'MAGE_F'; C_SpellBook = { IsSpellKnown = function(id) return known[id] == true end }")
    lua.execute(SRC.read_text(encoding="utf-8"))
    RI = lua.execute("""
        local RI = LibStub("JustAC-RotationImport")
        RI.RegisterForever({ MAGE_F = { default = "frost", frost = { st = {
            {id=5143,gates={{t="known",id=400588},{t="buff",id=400589,dur=15}}},   -- needs an engraving
            {id=116,gates={}},                                                      -- Frostbolt
            {id=133,gates={{t="known",id=116,neg=true}}},                           -- Fireball until then
            {id=2136,gates={{t="any",g={{t="known",id=999},{t="hit"}}}}},           -- nested: the fight decides
        } } } }, { [116] = {116, 205} }, { MAGE_F = { 116, 133, 5143, 2136 } }, {})
        return RI
    """)
    bad = []

    def ids():
        got = RI.GetRotation("st")
        return [got[i] for i in range(1, len(got) + 1)] if got is not None else []

    lua.execute("known = { [133] = true, [5143] = true, [2136] = true }")
    RI.InvalidateLookup()
    if ids() != [133, 2136]:
        bad.append("before Frostbolt: Fireball stays, the engraving spell is left out: %s" % ids())
    lua.execute("known[205] = true")   # Frostbolt learned, at rank 2 only
    RI.InvalidateLookup()
    if ids() != [116, 2136] and ids() != [205, 2136]:
        bad.append("Frostbolt known at any rank: Fireball is left out, not kept as a wait: %s" % ids())
    lua.execute("known[400588] = true")
    RI.InvalidateLookup()
    if 5143 not in ids():
        bad.append("with the engraving its spell is listed again: %s" % ids())
    return bad


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(SRC.read_text(encoding="utf-8"))
    RI = lua.execute(DATA)
    g = lua.globals()
    bad = []

    def check(cond, why):
        if not cond:
            bad.append(why)

    # No points spent: the class default.
    check(RI.GetForeverTree() == "arms", "no talents -> default tree")
    # Any rank finds the entry; the rank-1 entry is the one returned.
    check(RI.GetEntry(285, "st") is not None, "rank 3 id finds the rank-1 entry")
    rec = RI.GetEntry(284, "st")
    check(rec is not None and rec.rank == 1, "rank 2 shares rank-1's priority")
    check(RI.RankBase(285) == 78 and RI.RankBase(999) == 999, "RankBase maps ranks, passes others")
    check(RI.GetPushbackDamageCooldown(285) == 6 and RI.GetPushbackDamageCooldown(772) == 0
          and RI.GetPushbackDamageCooldown(999) is None, "pushback cooldown resolves ranks and unknowns")
    # Highest KNOWN rank, not highest existing.
    g.known = lua.eval("{[78]=true,[284]=true}")
    check(RI.HighestKnownRank(78) == 284, "highest known rank")
    check(RI.HighestKnownRank(285) == 284, "from any rank of the chain")
    g.known = lua.eval("{}")
    check(RI.HighestKnownRank(78) is None, "nothing known -> nil")
    # The bar pool admits class abilities (any rank) and damage racials, nothing else.
    check(RI.IsClassAbility(285) is True, "a rank-3 class ability is a class ability")
    check(RI.IsClassAbility(20554) is True, "a damage racial joins the pool")
    check(RI.IsClassAbility(2580) is False, "a tracking spell on the bar (Find Minerals) does not")
    # Insertable: every entry incl. delegated (Forever), offered at the known rank.
    g.known = lua.eval("{[78]=true,[284]=true,[772]=true}")
    RI.InvalidateLookup()
    ins = list(RI.GetInsertable().values())
    check(ins == [284, 772], "insertable = known ranks, delegated included: %s" % ins)
    # Points decide the tree, re-read on invalidation.
    g.groups = lua.eval("{ {groupID=1, displayName='Arms'}, {groupID=2, displayName='Fury'} }")
    g.spent = lua.eval("{[1]=3, [2]=5}")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "fury", "most points spent wins")
    check(RI.GetEntry(23881, "st") is not None and RI.GetEntry(78, "st") is None,
          "only the installed tree's entries resolve")
    # A localized client names its trees in its own language: the skill line id decides. English
    # names still work where the id is unknown.
    for groups, want, why in (
            ("{ {groupID=1, skillLineID=26, displayName='Waffen'}, {groupID=2, skillLineID=256, displayName='Furor'} }",
             "fury", "German names"),
            ("{ {groupID=1, skillLineID=26, displayName='Оружие'}, {groupID=2, skillLineID=256, displayName='Неистовство'} }",
             "fury", "Cyrillic names"),
            ("{ {groupID=1, skillLineID=9001, displayName='Arms'}, {groupID=2, skillLineID=9002, displayName='Fury'} }",
             "fury", "unknown ids fall back to the name")):
        g.groups = lua.eval(groups)
        RI.InvalidateLookup()
        check(RI.GetForeverTree() == want, "%s (got %s)" % (why, RI.GetForeverTree()))
        choices = RI.PlayStyleChoices()
        check([c.key for c in choices.choices.values()] == ["arms", "fury"], "%s: both trees offered" % why)
    # A tree whose own attacks need gear the player is not wearing is skipped: points say what
    # the player is building, gear says how they fight. Unreadable gear rules nothing out.
    g.groups = lua.eval("{ {groupID=1, displayName='Arms'}, {groupID=2, displayName='Fury'}, "
                        "{groupID=3, displayName='Protection'} }")
    for shield, spent, want, why in (
            ("true", "{[3]=5}", "protection", "shield worn: the shield tree"),
            ("nil", "{[3]=5}", "protection", "unreadable gear rules nothing out"),
            ("false", "{[3]=5}", "arms", "no shield, only shield-tree points: the class default"),
            ("false", "{[2]=2, [3]=5}", "fury", "no shield: most points among the trees gear allows"),
            ("false", "{[1]=6, [3]=5}", "arms", "another tree leads anyway"),
            ("true", "{[2]=2, [3]=5}", "protection", "shield worn: most points wins")):
        g.shield = lua.eval(shield)
        g.spent = lua.eval(spent)
        RI.OnGearChanged()
        RI.InvalidateLookup()
        check(RI.GetForeverTree() == want, "%s (got %s)" % (why, RI.GetForeverTree()))
    # Gear changes re-pick, but never during a fight: the gear read then is the one from before
    # it, whichever path re-picks the tree meanwhile, and the change applies when the fight ends.
    g.shield = lua.eval("true")
    g.spent = lua.eval("{[3]=5}")
    RI.OnGearChanged()
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "protection" and RI.OnGearChanged() is False, "same gear: no re-pick")
    g.shield = lua.eval("false")
    g.fighting = True
    check(RI.OnGearChanged() is False and RI.GetForeverTree() == "protection", "a swap in combat keeps the list")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "protection", "and so does a talent or spell change during that fight")
    g.fighting = False
    check(RI.OnGearChanged() is True and RI.GetForeverTree() == "arms", "the swap applies when the fight ends")
    check(RI.OnGearChanged() is False, "nothing left to apply: no re-pick")
    g.shield = lua.eval("true")
    check(RI.OnGearChanged() is True and RI.GetForeverTree() == "protection", "out of combat it applies at once")
    # The player's own choice (the Play Style option) comes before points and gear; a value the
    # data does not have is ignored. Automatic is still reported for the option's label.
    g.shield = lua.eval("false")
    g.spent = lua.eval("{[1]=6, [3]=5}")
    RI.OnGearChanged()
    for style, want, why in (("{WARRIOR_F='fury'}", "fury", "a chosen tree beats points"),
                             ("{WARRIOR_F='protection'}", "protection", "a chosen tree beats gear"),
                             ("{WARRIOR_F='default'}", "arms", "'default' is not a tree"),
                             ("{WARRIOR_F='holy'}", "arms", "a tree the class lacks is ignored"),
                             ("{DRUID_F='feral'}", "arms", "another class's choice does not apply"),
                             ("nil", "arms", "no choice: automatic")):
        g.profile = lua.eval("{playStyle=%s}" % style)
        RI.InvalidateLookup()
        check(RI.GetForeverTree() == want, "%s (got %s)" % (why, RI.GetForeverTree()))
    g.profile = lua.eval("{playStyle={WARRIOR_F='fury'}}")
    RI.InvalidateLookup()
    s = RI.PlayStyleChoices()
    check([c.key for c in s.choices.values()] == ["arms", "fury", "protection"] and s.choices[1].name == "Arms",
          "choices are the game's trees, in its order, with its names")
    check(s.automatic == "Arms" and s.specKey == "WARRIOR_F" and s.chosen == "fury",
          "automatic is named beside the choice in effect")
    check(s.following == "Fury" and s.reason == "chosen" and s.ruledOut is None, "following: your choice")
    # Why the automatic pick is what it is: the most points, the gear, or no points yet.
    g.profile = lua.eval("{}")
    for shield, spent, following, reason, ruled_out in (
            ("true", "{[3]=5}", "Protection", "points", None),
            ("false", "{[3]=5}", "Arms", "gear", "Protection"),
            ("false", "{[2]=2, [3]=5}", "Fury", "gear", "Protection"),
            ("false", "{}", "Arms", "default", None)):
        g.shield, g.spent = lua.eval(shield), lua.eval(spent)
        RI.OnGearChanged()
        RI.InvalidateLookup()
        s = RI.PlayStyleChoices()
        check((s.following, s.reason, s.ruledOut) == (following, reason, ruled_out),
              "%s / %s: got %s" % (shield, spent, (s.following, s.reason, s.ruledOut)))
        check(RI.GetForeverTree() == following.lower(), "the read-out names the installed tree")
    g.profile = lua.eval("{playStyle={WARRIOR_F='fury'}}")
    g.shield, g.spent = lua.eval("false"), lua.eval("{[1]=6, [3]=5}")
    RI.OnGearChanged()
    RI.InvalidateLookup()
    check(RI.PlayStyleChoices() is not None, "the class has trees to choose between")
    check(RI.OnGearChanged() is False, "a chosen tree does not follow gear")
    g.profile = lua.eval("{}")
    g.shield = lua.eval("nil")
    g.spent = lua.eval("{}")
    # A tree name the data lacks falls back to its first word, then the default.
    g.specKey = "DRUID_F"
    g.groups = lua.eval("{ {groupID=3, displayName='Feral Combat'} }")
    g.spent = lua.eval("{[3]=4}")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral", "'Feral Combat' -> feral")
    g.form = 5
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "feral in bear form -> feral_bear")
    g.profile = lua.eval("{playStyle={DRUID_F='feral'}}")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "a chosen Feral still follows Bear Form")
    s = RI.PlayStyleChoices()
    check(s.automatic == "Feral Combat" and s.chosen == "feral" and s.following == "Feral Combat" and s.bearForm is True,
          "the bear list is named as the Feral tree, in Bear Form")
    g.profile = lua.eval("{}")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "automatic again: still the bear list in Bear Form")
    # Form changes re-pick only when the cat / bear choice flips.
    check(RI.OnFormChanged() is False, "still in bear form -> no re-pick")
    g.form = 1
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral", "leaving bear form -> feral")
    check(RI.OnFormChanged() is False, "still in cat form -> no re-pick")
    g.form = 8
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear",
          "entering Dire Bear form -> feral_bear")
    g.form = 5
    check(RI.OnFormChanged() is False, "Bear and Dire Bear share the installed list")
    # A tree that leads with a form the character has not learned (Cat Form at 20) is skipped by
    # the automatic pick: a levelling Feral druid in caster form follows the class default, its
    # bear list in Bear Form, and Feral once Cat Form is learned.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_L = {
            default = "balance",
            balance = { st = { {id=8921,gates={}}, {id=5176,gates={}} } },
            feral = { st = { {id=768,gates={{t="buff",id=768,neg=true}},form=true}, {id=1082,gates={}} } },
            feral_bear = { st = { {id=6807,gates={}} } },
        } }, {}, {}, {})
    """)
    g.specKey = "DRUID_L"
    g.groups = lua.eval("{ {groupID=1, displayName='Balance'}, {groupID=3, displayName='Feral Combat'} }")
    g.spent = lua.eval("{[3]=6}")
    g.form = 0
    g.profile = lua.eval("{}")
    lua.execute("known[768] = nil")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "balance", "Feral points, Cat Form not learned, caster form -> the caster list")
    s = RI.PlayStyleChoices()
    check(s.reason == "form" and s.ruledOut == "Feral Combat", ("the read-out names the unlearned form", s.reason, s.ruledOut))
    g.form = 5
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "Bear Form needs no Cat Form: the bear list")
    g.form = 0
    lua.execute("known[768] = true")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral", "Cat Form learned -> the Feral list")
    g.profile = lua.eval("{playStyle={DRUID_L='feral'}}")
    lua.execute("known[768] = nil")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral", "a chosen Feral is the player's: kept")
    g.profile = lua.eval("{}")
    lua.execute("known[768] = nil")
    # No points yet and the class default (Feral) needs Cat Form: the first playable tree.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_N = {
            default = "feral",
            balance = { st = { {id=8921,gates={}}, {id=5176,gates={}} } },
            feral = { st = { {id=768,gates={{t="buff",id=768,neg=true}},form=true}, {id=1082,gates={}} } },
            feral_bear = { st = { {id=6807,gates={}} } },
        } }, {}, {}, {})
    """)
    g.specKey = "DRUID_N"
    g.spent = lua.eval("{}")
    g.form = 0
    lua.execute("known[768] = nil")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "balance", "no points, the Feral default unplayable -> the first playable tree")
    s = RI.PlayStyleChoices()
    check(s.reason == "form", ("the read-out says why the default is not followed", s.reason))
    lua.execute("known[768] = true")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral", "Cat Form learned: the class default again")
    lua.execute("known[768] = nil")
    # Between Bear Form (10) and Cat Form (20) Feral has a caster-form list of its own: it opens and
    # shifts into Bear Form, where the bear list takes over.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_C = {
            default = "feral",
            balance = { st = { {id=8921,gates={}}, {id=5176,gates={}} } },
            feral = { st = { {id=768,gates={{t="buff",id=768,neg=true}},form=true}, {id=1082,gates={}} } },
            feral_bear = { st = { {id=6807,gates={}} } },
            feral_caster = { st = { {id=8921,gates={}}, {id=5487,gates={},form=true}, {id=5176,gates={}} } },
        } }, {}, {}, {})
    """)
    g.specKey = "DRUID_C"
    g.groups = lua.eval("{ {groupID=1, displayName='Balance'}, {groupID=3, displayName='Feral Combat'} }")

    def follows(setup, tree, label):
        lua.execute("known[768], known[5487] = nil, nil; " + setup)
        RI.InvalidateLookup()
        check(RI.GetForeverTree() == tree, (label, RI.GetForeverTree()))

    g.spent = lua.eval("{[3]=2}")
    follows("", "balance", "Bear Form not learned: the caster trees, never a list that cannot shift")
    follows("known[5487] = true", "feral_caster", "Feral points at 11: open in caster form, then shift")
    s = RI.PlayStyleChoices()
    check(s.following == "Feral Combat" and s.reason == "points" and not s.bearForm and len(list(s.choices.values())) == 2,
          ("one Feral choice, one name", s.following, s.reason))
    check(RI.GetEntry(5487, "st").form is True and RI.GetEntry(5176, "st").form is None, "the entry says which press is the form")
    g.form, g.fighting = 5, True
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "shifted: the bear list")
    # Still in Bear Form after the kill: the next pull opens with Wrath, which leaves the form.
    g.fighting = False
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "between fights in Bear Form: the opener")
    check(RI.OnFormChanged() is False, "settled between fights: no re-pick every build")
    lua.execute("""
        hostile, within = true, true
        function UnitCanAttack() return hostile end
        LibStub("JustAC-SpellDB").IsTargetWithin = function(yards) assert(yards == 5); return within end
    """)
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "an enemy in melee reach: stay a bear")
    check(RI.OnFormChanged() is False, "settled beside it")
    g.within = None
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "reach unknown: the opener")
    g.within, g.hostile = True, False
    check(RI.OnFormChanged() is False, "a friendly target in reach is no reason to stay")
    g.within, g.hostile = False, True
    check(RI.OnFormChanged() is False, "an enemy out of reach: the opener")
    # Mana for Wrath but not for the shift back would strand the player in caster form. The real
    # affordability helpers, with mana in points of 300.
    sq = (Path(__file__).resolve().parent.parent / "SpellQueue.lua").read_text(encoding="utf-8")
    lua.execute("""
        libs["JustAC-SpellQueue"] = {}
        local SpellQueue = libs["JustAC-SpellQueue"]
        costs, mana = { [5176] = 30, [5487] = 120 }, 300
        known[5176] = true
        C_Spell = { GetSpellPowerCost = function(id) return costs[id] and { { type = 0, cost = costs[id] } } or {} end }
        function UnitPowerMax() return 300 end
        local DISCRETE_POWER
        local BlizzardAPI = { IsSecretValue = function() return false end,
            IsUnitPowerBelow = function(_, pct, power)
                assert(power == 0, "mana, whatever the form's own power")
                if mana == nil then return nil end
                return 100 * mana / 300 < pct
            end }
    """ + sq[sq.index("SpellQueue._continuousCost = {}"):sq.index("-- displayID -> rank of each resource wait this build")])
    check(RI.OnFormChanged() is False, "plenty of mana: the opener")
    g.mana = 120
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "Wrath alone is affordable, the shift back is not: stay a bear")
    check(RI.OnFormChanged() is False, "settled while mana is short")
    g.mana = 150
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "enough for both: the opener")
    g.mana = None
    check(RI.OnFormChanged() is False, "mana unreadable: the opener")
    lua.execute("costs[5487] = nil; libs['JustAC-SpellQueue']._continuousCost = {}; mana = 20")
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "the form's cost unreadable: the cast alone decides")
    g.mana = 30
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "and it is affordable again")
    lua.execute("libs['JustAC-SpellQueue'] = nil")
    # Rage left from the last kill is lost by leaving the form; it drains, so the opener comes back.
    lua.execute("""
        rage = 40
        libs["JustAC-BlizzardAPI"].IsUnitPowerBelow = function(unit, pct, power)
            assert(unit == "player" and power == 1)
            if rage == nil then return nil end
            return rage < pct
        end
    """)
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "40 rage banked: stay a bear")
    check(RI.OnFormChanged() is False, "settled on the rage")
    g.rage = 39
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "drained below it: the opener")
    g.rage = None
    check(RI.OnFormChanged() is False, "rage unreadable: the opener")
    lua.execute("libs['JustAC-BlizzardAPI'].IsUnitPowerBelow = nil")
    lua.execute("LibStub('JustAC-SpellDB').HasStrongTankSignal = function() return tanking end; tanking = true")
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "the group's tank stays a bear between pulls")
    g.tanking = False
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "not tanking: the opener")
    lua.execute("known[8921] = true")
    before = list(RI.AttacksBeforeForm("st", lua.table()).values())
    check(before == [8921], ("cast before the form: Moonfire, not the Wrath behind it", before))
    g.fighting = True
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "attacked in Bear Form: the bear list")
    check(RI.OnFormChanged() is False, "settled in the fight")
    check(len(RI.AttacksBeforeForm("st", lua.table())) == 0, "the bear list has no form press")
    g.form = 0
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_caster", "back in caster form: open again")
    check(RI.OnFormChanged() is False, "no re-pick while the form holds")
    # The shapeshift event can come before the form id changes: asked again later, it catches up.
    g.form = 0
    check(RI.OnFormChanged() is False, "the event, with the form id still the old one")
    g.form = 5
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "the next queue build sees Bear Form")
    g.form = 0
    RI.InvalidateLookup()
    follows("known[5487] = true; known[768] = true", "feral", "Cat Form learned: the cat list")
    g.spent = lua.eval("{[1]=2}")
    follows("known[5487] = true", "balance", "Balance points keep the Balance list")
    # Cat Form takes the cat list whatever the tree, as Bear Form takes the bear list, and leaving it
    # returns to the tree's own.
    follows("known[5487] = true; known[768] = true", "balance", "Balance in caster form")
    check(RI.OnFormChanged() is False, "settled in caster form")
    g.form = 1
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral", "Balance in Cat Form: the cat list")
    check(RI.GetTalentTree() == "balance", "and the character is still Balance")
    s = RI.PlayStyleChoices()
    check(s.following == "Feral Combat" and s.catForm is True and s.bearForm is False and s.automatic == "Balance",
          ("the panel: the cat list for the form, automatic is the build's own tree", s.following, s.catForm, s.automatic))
    check(RI.OnFormChanged() is False, "settled as a cat")
    g.form = 5
    g.fighting = True
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "cat to bear")
    g.form = 1
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral", "and back to cat")
    g.form = 3
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "balance", "Travel Form: the tree's own list")
    check(RI.OnFormChanged() is False, "settled in Travel Form")
    # Is there an opener to enter stealth for? Only a learned attack the followed list keeps for stealth.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ ROGUE_T = {
            default = "combat",
            combat = { st = { {id=20554,gates={{t="stealth",neg=true}}}, {id=703,gates={{t="stealth"}}}, {id=1752,gates={}} } },
            subtlety = { st = { {id=703,gates={{t="debuff",id=703,neg=true}}}, {id=1752,gates={}} } },
        }, SUB_T = {
            default = "subtlety",
            combat = { st = { {id=8676,gates={{t="stealth"}}}, {id=703,gates={{t="stealth"}}} } },
            subtlety = { st = { {id=703,gates={{t="debuff",id=703,neg=true}}}, {id=1752,gates={}} } },
        }, CAT_T = {
            default = "feral",
            feral = { st = { {id=6785,gates={{t="buff",id=5215}}}, {id=1082,gates={}} } },
        } }, {}, {}, {})
    """)
    for spec, opener, stealth in (("ROGUE_T", 703, 1784), ("SUB_T", 703, 1784), ("CAT_T", 6785, 5215)):   # SUB_T: gated in another tree only
        g.specKey, g.form = spec, 0
        lua.execute("known = {}; known[20554] = true; known[1752] = true; known[1082] = true")
        RI.InvalidateLookup()
        check(RI.KnowsStealthOpener(stealth) is False, (spec, "no stealth attack learned yet"))
        lua.execute("known[%d] = true" % opener)
        RI.InvalidateLookup()
        check(RI.KnowsStealthOpener(stealth) is True, (spec, "opener learned"))
    # A group's tank who leaves Bear Form to heal is asked back into Bear Form, not into Cat Form.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_T = {
            default = "feral",
            balance = { st = { {id=5176,gates={}} } },
            feral = { st = { {id=768,gates={},form=true}, {id=1082,gates={}} } },
            feral_bear = { st = { {id=5487,gates={{t="known",id=9634,neg=true}},form=true}, {id=9634,gates={},form=true}, {id=6807,gates={}} } },
            feral_caster = { st = { {id=8921,gates={}}, {id=5487,gates={},form=true}, {id=5176,gates={}} } },
        } }, {}, {}, {})
    """)
    g.specKey, g.form, g.fighting, g.tanking = "DRUID_T", 0, True, True
    g.spent = lua.eval("{[3]=2}")
    follows("known[5487] = true; known[768] = true", "feral_bear", "a group's tank in caster form: the bear list, which leads with Bear Form")
    check(RI.OnFormChanged() is False, "settled: no re-pick every build")
    check(RI.PlayStyleChoices().bearForm is False, "the panel does not say Bear Form to a druid outside it")
    g.form = 1
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral", "a tank who took Cat Form plays it")
    g.form, g.tanking = 0, False
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral", "not tanking: Cat Form")
    g.tanking = True
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear", "given the tank role: the next build follows it")
    g.form = 3
    check(RI.OnFormChanged() is False and RI.GetForeverTree() == "feral_bear", "Travel Form: still back to the bear")
    g.form = 0
    follows("known[9634] = true; known[768] = true", "feral_bear", "only Dire Bear Form reads as known")
    follows("known[9634] = nil; known[768] = true", "feral", "no bear form learned: the cat list")
    follows("known[5487] = true", "feral_caster", "before Cat Form: its caster list, which shifts by itself")
    g.spent = lua.eval("{[1]=2}")
    follows("known[5487] = true; known[768] = true", "balance", "a Balance druid's list is not the tank's")
    g.tanking, g.specKey, g.form = False, "DRUID_C", 3
    check(RI.PlayStyleChoices().catForm is False and RI.GetTalentTree() == "balance", "no form to name")
    g.form, g.fighting = 0, False
    g.spent = lua.eval("{}")
    follows("known[5487] = true", "feral_caster", "no points at 10: the class default, in the part that can be played")
    g.profile = lua.eval("{playStyle={DRUID_C='feral'}}")
    follows("known[5487] = true", "feral_caster", "a chosen Feral follows it too")
    follows("", "feral", "a chosen Feral without either form is the player's: kept")
    g.profile = lua.eval("{}")
    # What follows the shift: the bear list's form abilities, highest known rank first in list order.
    lua.execute("""
        bit = bit or { band = function(a, b) return math.floor(a) & math.floor(b) end }
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_S = {
            default = "feral",
            feral = { st = { {id=768,gates={},form=true}, {id=1082,gates={}} } },
            feral_bear = { st = { {id=5229,gates={}}, {id=770,gates={}}, {id=779,gates={{t="known",id=407995,neg=true}}}, {id=6807,gates={}} },
                           aoe = { {id=779,gates={}}, {id=6807,gates={}} } },
            feral_caster = { st = { {id=8921,gates={}}, {id=5487,gates={},form=true}, {id=5176,gates={}} } },
        } }, {}, {}, {}, {}, {}, { [8921]=1073741824, [5229]=144, [779]=144, [6807]=144, [1082]=1 })
    """)
    g.specKey = "DRUID_S"

    def after(setup, spell, context="st"):
        lua.execute("known = setmetatable({[5487]=true}, nil); " + setup)
        RI.InvalidateLookup()
        presses = RI.PressesAfterForm(spell, context)
        return None if presses is None else list(presses.values())

    check(after("known[6807]=true; known[770]=true", 5487) == [6807], "Maul; Faerie Fire needs no form")
    check(after("known[6807]=true; known[779]=true; known[5229]=true", 5487) == [5229, 779, 6807], "the bear list's order")
    check(after("known[6807]=true; known[779]=true", 5487, "aoe") == [779, 6807], "the context's own list")
    check(after("known[6807]=true", 5176) is None and after("known[6807]=true", 8921) is None, "only a form press has any")
    check(after("known[768]=true; known[1082]=true", 768) == [1082], "Cat Form: its own list's cat attacks")
    g.specKey = "DRUID_C"
    check(RI.ParentTree("feral_caster") == "feral" and RI.ParentTree("feral_bear") == "feral"
          and RI.ParentTree("balance") == "balance" and RI.ParentTree(None) is None, "parts name their talent tree")
    lua.execute("known[768], known[5487] = nil, nil")
    # Form masks: in a form a spell's mask leaves out, an unlisted spell is left out (Moonfire in
    # Bear Form leaves the form); listed spells, other forms and caster form are untouched.
    lua.execute("""
        bit = bit or { band = function(a, b) return math.floor(a) & math.floor(b) end }
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_M = {
            default = "balance",
            balance = { st = { {id=8921,gates={}}, {id=5176,gates={}} } },
            feral_bear = { st = { {id=6807,gates={}} } },
        } }, {}, {}, {}, {}, {}, { [8921] = 1073741824, [6807] = 144 })
    """)
    g.specKey = "DRUID_M"
    g.groups = lua.eval("{ {groupID=1, displayName='Balance'} }")
    g.spent = lua.eval("{[1]=5}")
    g.form = 5
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "Bear Form takes the bear list whatever the tree (Balance points)")
    check(RI.IsLeftOut(8921, "st") is True, "unlisted Moonfire in Bear Form: left out (it leaves the form)")
    check(RI.IsLeftOut(6807, "st") is False, "listed Maul in Bear Form: offered")
    g.form = 0
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "balance", "caster form: the Balance list again")
    check(RI.IsLeftOut(8921, "st") is False, "caster form: Moonfire is not left out")
    # The shapeshift itself re-picks, from any installed tree: no talent change is needed.
    g.form = 5
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral_bear",
          "entering Bear Form from the Balance list -> the bear list")
    check(RI.OnFormChanged() is False, "still in Bear Form -> no re-pick")
    g.form = 0
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "balance",
          "leaving Bear Form -> the Balance list again")
    g.form = 31
    check(RI.OnFormChanged() is False, "a form that is not Bear Form re-picks nothing")
    g.specKey = "WARRIOR_F"
    check(RI.OnFormChanged() is False, "a class with no bear list never re-picks on a stance")
    g.specKey = "DRUID_M"
    RI.InvalidateLookup()
    check(RI.IsLeftOut(8921, "st") is False, "Moonkin Form casts Moonfire")
    # An ability only a real shapeshift casts (Claw) is out in any form that cannot cast it, no form
    # included, though the list names it. Stance and stealth abilities are not in that data.
    lua.execute("""
        LibStub("JustAC-RotationImport").RegisterForever({ DRUID_P = {
            default = "feral",
            feral = { st = { {id=768,form=true,gates={}}, {id=1082,gates={}}, {id=8921,gates={}}, {id=1680,gates={}} } },
        } }, { [1082] = {1082, 3029} }, {}, {}, {}, {},
        { [1082] = 1, [8921] = 1073741824, [1680] = 262144 }, { 1082 })
    """)
    g.specKey = "DRUID_P"
    for form, out, why in ((None, True, "no form"), (0, True, "no form, read as 0"), (3, True, "Travel Form"),
                           (1, False, "Cat Form")):
        g.form = form
        RI.InvalidateLookup()
        check(RI.IsLeftOut(1082, "st") is out and RI.IsLeftOut(3029, "st") is out, f"listed Claw, any rank: {why}")
        check(RI.IsLeftOut(768, "st") is False, f"the form press itself stays: {why}")
        check(RI.IsLeftOut(1680, "st") is False, f"a listed stance ability is left to the game's verdict: {why}")
    g.form = None
    check(RI.IsLeftOut(8921, "st") is False, "listed Moonfire needs no form")
    lua.execute("savedFormID = GetShapeshiftFormID; GetShapeshiftFormID = function() error('denied') end")
    check(RI.IsLeftOut(1082, "st") is False, "a form that cannot be read leaves nothing out")
    lua.execute("GetShapeshiftFormID = savedFormID")
    # Back to the Feral druid in Bear Form for the cases below.
    g.specKey = "DRUID_F"
    g.groups = lua.eval("{ {groupID=3, displayName='Feral Combat'} }")
    g.spent = lua.eval("{[3]=4}")
    g.form = 5
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "feral_bear", "restored: Feral druid in Bear Form")
    g.form = None
    check(RI.OnFormChanged() is True and RI.GetForeverTree() == "feral",
          "no shapeshift form -> feral")
    lua.execute("GetShapeshiftFormID = nil")
    check(RI.OnFormChanged() is False, "missing form API leaves the non-bear list installed")
    # Unregistered key: retail behaviour untouched.
    g.specKey = "MONK_1"
    check(RI.HasRotation() is False, "no data -> no rotation")

    generated = SRC.parent / "Data" / "Forever" / "Rotations.lua"
    lua.execute(generated.read_text(encoding="utf-8"))
    check(RI.GetPushbackDamageCooldown(8042) == 6 and RI.GetPushbackDamageCooldown(8044) == 6,
          "generated Earth Shock cooldown resolves both ranks")
    check(RI.GetPushbackDamageCooldown(120) is None, "ten-second cooldown remains excluded")
    # Wide-only: listed for cleave/AoE but absent from the single-target list.
    g.specKey = "WARRIOR_F"
    g.groups = lua.eval("{ {groupID=1, displayName='Arms'} }")
    g.spent = lua.eval("{[1]=5}")
    RI.InvalidateLookup()
    check(RI.IsWideOnly(12292) is True, "generated Arms data: Sweeping Strikes is wide-only")
    check(RI.IsWideOnly(772) is False and RI.IsWideOnly(78) is False,
          "generated Arms data: Rend and Heroic Strike are single-target entries")
    check(RI.IsWideOnly(999999) is False, "an unlisted spell is not wide-only")
    # Left out: a class ability the tree's list deliberately drops is kept out, not a filler.
    check(RI.IsLeftOut(1715, "st") is False, "generated Arms data: Arms keeps its Hamstring")
    hamstring_ranks = list(RI.RankChain(1715).values())
    g.groups = lua.eval("{ {groupID=1, displayName='Fury'} }")
    RI.InvalidateLookup()
    check(RI.GetForeverTree() == "fury", "Fury installed")
    check(all(RI.IsLeftOut(r, ctx) is True for r in hamstring_ranks for ctx in ("st", "cleave", "aoe")),
          "generated Fury data: every Hamstring rank is left out in every context")
    check(RI.IsLeftOut(23881, "st") is False and RI.IsLeftOut(999999, "st") is False,
          "a listed or unknown spell is not left out")
    # The shipped druid data: a cat attack waits for its form. Rake, not Claw: the case above
    # registered Claw by hand, and this must fail when the generated list does not arrive.
    g.specKey = "DRUID_F"
    g.groups = lua.eval("{ {groupID=3, displayName='Feral Combat'} }")
    g.spent = lua.eval("{[3]=11}")
    lua.execute("druidFormID, druidPlayerSpell = GetShapeshiftFormID, IsPlayerSpell")
    lua.execute("GetShapeshiftFormID = function() return form end; IsPlayerSpell = function() return true end")
    for form, out in ((None, True), (1, False)):
        g.form = form
        RI.InvalidateLookup()
        check(RI.GetForeverTree() == "feral" and RI.GetEntry(1822, "st") is not None, "generated cat list installed")
        check(RI.IsLeftOut(1822, "st") is out, f"generated Feral data: Rake left out = {out} in form {form}")
        check(RI.IsLeftOut(768, "st") is False, f"generated Feral data: Cat Form stays, form {form}")
        check(RI.IsLeftOut(417141, "st") is out, f"generated Feral data: Berserk left out = {out} in form {form}")
    lua.execute("GetShapeshiftFormID, IsPlayerSpell = druidFormID, druidPlayerSpell")
    g.specKey = "WARRIOR_F"
    g.groups = lua.eval("{ {groupID=1, displayName='Fury'} }")
    g.spent = lua.eval("{[1]=5}")
    RI.InvalidateLookup()
    # Closed list: named means listed by the installed tree in some context, any rank.
    check(RI.IsNamed(23881) is True, "generated Fury data: Bloodthirst is named")
    check(RI.IsNamed(20230) is False, "generated Fury data: Retaliation is named nowhere")
    check(RI.IsNamed(12294) is False, "generated Fury data: Arms' Mortal Strike is not Fury's")
    g.specKey = "MONK_1"
    RI.InvalidateLookup()
    check(RI.IsWideOnly(6343) is False, "no data -> not wide-only")
    check(RI.IsLeftOut(1715, "st") is False, "no data -> not left out")
    check(RI.IsNamed(20230) is True, "no data (retail) -> every spell counts as named")

    bad.extend(known_conditions())
    for why in bad:
        print("  FAIL", why)
    print("forever engine: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
