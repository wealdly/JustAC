# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The macro parser reads a macro as the client does (Blizzard_ChatFrameBase: the command is the
line's first word; /castsequence, /castrandom and /userandom hold comma lists in ;-branches) and
answers which key a spell is on, not what would fire this moment. Loads the real MacroParser.lua.

Run: python tools/test_macro_parser.py
"""
from pathlib import Path

from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = """
local stub; stub = setmetatable({}, { __index = function() return stub end, __call = function() return nil end })
setmetatable(_G, { __index = function() return stub end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
local libs = {}
LibStub = setmetatable({ libs = libs, NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
inCombat, stealthed, form, learned, ranks = false, false, 0, {}, {}
names = { rend = 772, ["improved rend"] = 12286, other = 999 }
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
B.GetDebugMode = function() return false end
B.GetSpellInfo = function() return nil end
B.IsSpellAvailable = function() error("[known] asks what is learned, not what can be pressed") end
LibStub:NewLibrary("JustAC-FormCache").GetActiveForm = function() return form end
LibStub:NewLibrary("JustAC-RotationImport").HighestKnownRank = function(id) return ranks[id] end
C_Spell = { GetOverrideSpell = function() return nil end,
            GetSpellInfo = function(n) if names[n] then return { spellID = names[n] } end end }
C_SpecializationInfo = { GetSpecialization = function() return 0 end }
C_SpellBook = { FindBaseSpellByID = function(id) return id end }
GetTime = function() return 100 end
function UnitAffectingCombat() return inCombat end
function IsStealthed() return stealthed end
function IsPlayerSpell(id) return learned[id] == true end
function IsSpellKnown(id) return false end
body = ""
-- The client settles [known:] itself: here, only the passive talent "mastery" has no spell to look up.
function SecureCmdOptionParse(text) if text == "[known:mastery] 1" then return "1" end end
function GetActionText() return "M" end
function GetActionInfo() return "macro", 1, "" end
function GetMacroInfo(i) if i == 1 then return "M", 0, body end end
function GetNumMacros() return 1, 0 end
"""

BANE = """#showtooltip
/petattack [nocombat,harm]
/castsequence [@mouseover,harm,nodead][] reset=target/combat Bane of Agony, !Shoot, null"""


CHARGE = ("#showtooltip\n/use [mod,@player]Regrowth;[help,nodead]Rejuvenation;"
          "[form:1/3,known:Feral Charge]Feral Charge;[@player]Rejuvenation")


def check_swapped_spell(lua, parser, found):
    """A form can swap a spell for another id and name (Forever: Feral Charge 1238122 is 16979,
    "Feral Charge (Bear)", in Bear Form). The macro keeps the plain name, and still holds it."""
    lua.execute("""
        kept = { learned = learned, names = names, ask = SecureCmdOptionParse, form = form }
        local B = LibStub.libs["JustAC-BlizzardAPI"]
        kept.info = B.GetSpellInfo
        spellNames = { [1238122] = "Feral Charge", [16979] = "Feral Charge (Bear)" }
        B.GetSpellInfo = function(id) return spellNames[id] and { name = spellNames[id] } end
        learned, form = { [1238122] = true }, 1
        SecureCmdOptionParse = function(text) return text == "[known:feral charge] 1" and "1" or nil end
    """)
    def held(spell_id, name):
        parser.InvalidateMacroCache()
        return parser.ParseMacroForSpell(CHARGE, spell_id, name)[0]
    # The client answers the plain name with the spell shown now, which is never learned itself.
    lua.execute('names = { ["feral charge"] = 16979 }')
    assert held(1238122, "Feral Charge"), "[known:] is the client's to answer when the id it gives is not learned"
    lua.execute("SecureCmdOptionParse = function() return nil end")
    assert not held(1238122, "Feral Charge"), "the client says not learned"
    # The queue asks for the shown id; the client may name no base for a swap an aura makes.
    lua.execute('names = { ["feral charge"] = 1238122 }')
    assert not held(16979, "Feral Charge (Bear)"), "nothing links the two"
    lua.execute("""LibStub.libs["JustAC-BlizzardAPI"].GetShownBase = function(id) if id == 16979 then return 1238122 end end""")
    assert held(16979, "Feral Charge (Bear)"), "the base it was resolved from is what the macro names"
    lua.execute("""
        local B = LibStub.libs["JustAC-BlizzardAPI"]
        B.GetShownBase, B.GetSpellInfo = nil, kept.info
        learned, names, SecureCmdOptionParse, form = kept.learned, kept.names, kept.ask, kept.form
    """)
    parser.InvalidateMacroCache()


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    parser = lua.eval('LibStub.libs["JustAC-MacroParser"]')
    g = lua.globals()

    def read(body, spell="X"):
        """None when the macro does not hold the spell, else its modifiers."""
        parser.InvalidateMacroCache()
        ok, modifiers = parser.ParseMacroForSpell(body, 100, spell)
        return dict(modifiers.items()) if ok else None

    def found(body, spell="X"):
        return read(body, spell) is not None

    # /castsequence: the reset clause, and branches with their own conditions.
    for body, spell, expected, why in (
        (BANE, "Bane of Agony", True, "the spell right after reset= is in the sequence"),
        (BANE, "Shoot", True, "a later entry, with its repeat marker"),
        (BANE, "Corruption", False, "a spell the macro does not name"),
        ("/castsequence reset=3 Maul, Swipe", "Maul", True, "reset by seconds"),
        ("/castsequence reset=3 Maul, Swipe", "Swipe", True, "the second entry"),
        ("/castsequence reset=3, Maul, Swipe", "Maul", True, "a comma after the reset clause"),
        ("/castsequence reset=target/combat/5 Maul", "Maul", True, "several reset conditions"),
        ("/castsequence Maul, Swipe", "Maul", True, "no reset clause"),
        ("/castsequence [nomod] reset=5 Maul, Swipe", "Maul", True, "conditions before the reset clause"),
        ("/castsequence [mod:shift] reset=5 Maul, Swipe; [nomod] Claw, Rake", "Swipe", True, "an earlier branch"),
        ("/castsequence [mod:shift] reset=5 Maul, Swipe; [nomod] reset=3 Claw, Rake", "Claw", True, "a later branch"),
    ):
        assert found(body, spell) is expected, (why, body, spell)
    branches = "/castsequence [mod:shift] Maul, Swipe; [nomod] Claw, Rake"
    assert read(branches, "Maul") == {"mod": "shift"}, "a branch keeps its own conditions"
    assert read(branches, "Rake") == {"nomod": True}, "and the next branch keeps its own"

    # A shift macro: the form on the first press, the spell on the next. Bear Form is form 1. The
    # answer is the modifier the key needs ("" for none), or None.
    lua.execute("""for n, id in pairs({ wrath = 5176, swipe = 779, maul = 6807, shred = 5221, claw = 1082,
        growl = 6795, bash = 5211 }) do names[n] = id; learned[id] = true end""")

    def shifts(body, spell="Maul", now=0, form=("Bear Form", 1)):
        parser.InvalidateMacroCache()
        g.body, g.form = body, now
        mods = parser.ShiftsThenCasts(5, 5487, form[0], form[1], 6807, spell)
        g.form = 0
        return None if mods is None else (mods.mod or "")

    for body, expected, why in (
        ("#showtooltip Maul\n/cast [nostance:1] Bear Form; Maul", "", "one line, two branches"),
        ("/cast [noform:1] Bear Form\n/cast Maul", "", "two lines: in the form the first is skipped"),
        ("/cast !Bear Form\n/cast Maul", "", "! does nothing in the form it names"),
        ("/cast [stance:1] Maul; Bear Form", "", "the spell's branch first"),
        ("/startattack\n/use 13\n/cast [nostance:1] Bear Form; Maul", "", "attack and trinket lines are passed over"),
        ("/cast [mod:shift] Bear Form; [nostance:1] Bear Form; Maul", "", "a modifier branch is not a plain press"),
        ("/cast [nostance:1] Bear Form;\n/cast Maul", "", "an empty branch casts nothing"),
        ("/cast [nostance:1] Bear Form; [mod:ctrl] Maul; Swipe", "ctrl", "the modifier the macro names"),
        ("/cast [nostance:1] Bear Form; [mod] Maul; Swipe", "any", "any modifier"),
        ("/cast [nostance:1] Bear Form; [modifier] Maul; Swipe", "any", "the long word for any modifier"),
        ("/cast [nostance:1] Bear Form; [modifier:ctrl] Maul; Swipe", "ctrl", "the long word with a key"),
        ("/cast [help] Wrath; [nostance:1,harm] Bear Form; Maul", "", "pressed against an enemy"),
        ("/cast Bear Form\n/cast Maul", None, "in the form the first line leaves it again"),
        ("/cast Bear Form", None, "the spell is not there"),
        ("/cast [stance:1] Maul", None, "nothing shifts"),
        ("/cast Maul", None, "nor here"),
        ("/cast [mod:shift] Bear Form; Maul", None, "the form needs a modifier and the spell none: not the same press"),
        ("/cast [nostance:1] Bear Form; Swipe", None, "another spell follows"),
        ("/cast [nostance:1] Bear Form; Swipe\n/cast Maul", None, "another spell is cast first"),
        ("/cast [nostance:1] Wrath; Maul", None, "the first press casts something else"),
        ("/castsequence Bear Form, Maul", None, "a sequence depends on past presses"),
        ("/cancelform\n/cast [nostance:1] Bear Form; Maul", None, "leaves the form on every press"),
        ("/cancelform [form:1]\n/cast [nostance:1] Bear Form; Maul", None, "leaves it in the form"),
    ):
        assert shifts(body) == expected, (why, body, shifts(body))
    assert shifts("/cast [nostance:1] Bear Form; Maul", now=1) is None, "already in the form: nothing to shift into"

    # The druid's own macros (Forever, 2026-12-02): one key shifts, then casts, and a modifier picks
    # the other ability. Dire Bear Form is not learned yet, so its line does nothing.
    m1 = ("#showtooltip\n/cancelform [noform:1]\n/use [noform:1]Dire Bear Form\n"
          "/use [noform:1]Bear Form;[mod]Swipe;Maul")
    assert shifts(m1) == "" and shifts(m1, "Swipe") == "any", "M1: the key for Maul, the modified key for Swipe"
    assert shifts(m1, now=3) == "", "from Cat Form too"
    assert shifts(m1, "Lacerate") is None, "not on that key"
    cat = "#showtooltip\n/cancelform [noform:3]\n/use [noform:3]Cat Form;[mod][stealth]Shred;Claw"
    assert shifts(cat, "Claw", form=("Cat Form", 3)) == "", "M4: out of stealth the plain key is Claw"
    assert shifts(cat, "Shred", form=("Cat Form", 3)) == "any", "and Shred needs the modifier"
    kick = ("/cancelform [noform:1]\n/use [noform:1]Dire Bear Form\n/use [noform:1]Bear Form;[mod]Bash;Feral Charge")
    assert shifts(kick) is None, "the interrupt key is not an attack key"
    pull = ("/cancelform [noharm][nomod,noform:1]\n/use [harm,nomod,noform:1]Dire Bear Form\n"
            "/use [mod,harm]Faerie Fire;[mod,@mouseover,help,nodead][mod]Thorns;[harm,noform:1]Bear Form;[harm]Growl;"
            "[@mouseover,help,nodead][]Mark of the Wild")
    assert shifts(pull, "Growl") == "" and shifts(pull) is None, "Pull: shift, then Growl"
    # The same druid at level 13 (2026-12-02): key 2 was shown for Bear Form and did nothing, its
    # /stopmacro ends the press until Primal Bite is learned; key 1 shifts and went unrecognized,
    # since the unlearned Dire Bear Form has no name to look up and its [known] read as met.
    lua.execute("""names.enrage = 5229; learned[5229] = true
        names["primal bite"], names.lacerate = nil, nil
        GetSpellBaseCooldown = function(id) return 60000, id == 5229 and 0 or 1500 end""")
    m1 = ("#showtooltip [mod]Swipe;Maul\n/startattack [harm,nodead]\n/use [form:1]Enrage\n/cancelform [noform:1]\n"
          "/use [noform:1,known:Dire Bear Form]Dire Bear Form;[noform:1]Bear Form;[mod]Swipe;Maul")
    m2 = ("#showtooltip [mod]Lacerate;Primal Bite\n/stopmacro [nomod,noknown:Primal Bite][mod,noknown:Lacerate]\n"
          "/cancelform [noform:1]\n"
          "/use [noform:1,known:Dire Bear Form]Dire Bear Form;[noform:1]Bear Form;[mod]Lacerate;Primal Bite")
    assert shifts(m1) == "" and shifts(m1, "Enrage") == "" and shifts(m1, "Swipe") == "any", "key 1 shifts, then attacks"
    assert found(m1, "Bear Form") and not found(m2, "Bear Form"), "only key 1 reaches Bear Form"
    assert shifts(m2, "Primal Bite") is None, "key 2 is stopped"
    lua.execute('names["primal bite"] = 407995; learned[407995] = true')
    assert found(m2, "Bear Form") and shifts(m2, "Primal Bite") == "", "until Primal Bite is learned"
    assert shifts(m2, "Lacerate") is None, "with the modifier it still stops"

    # /stopmacro: what is below it only counts for a press it lets through.
    for body, expected, why in (
        ("/stopmacro\n/cast X", None, "always"),
        ("/cast X\n/stopmacro\n/cast Maul", {}, "below the spell"),
        ("/stopmacro [mod]\n/cast X", {}, "the plain press goes on"),
        ("/stopmacro [nomod]\n/cast [mod:shift] X", {"mod": "shift"}, "the modified press goes on"),
        ("/stopmacro [mod:shift]\n/cast [mod:shift] X", None, "that press stops"),
        ("/stopmacro [channeling]\n/cast X", {}, "what happens in the fight does not take the key away"),
        ("/stopmacro [combat]\n/cast X", {}, "nor does combat"),
        ("/stopmacro [form:2]\n/cast X", {}, "another form"),
    ):
        assert read(body) == expected, (why, body, read(body))
    # A warrior's: a spell that takes no global cooldown does not end the press, so the stance key
    # still reaches Charge. Only a confirmed zero counts, and a stance is never passed over.
    lua.execute("""for n, id in pairs({ bloodrage = 2687, charge = 100, ["heroic strike"] = 78,
        ["battle stance"] = 2457, ["defensive stance"] = 71 }) do names[n] = id; learned[id] = true end
        gcds = { [2687] = 0, [78] = 0, [2457] = 0, [71] = 0, [779] = 1500 }
        GetSpellBaseCooldown = function(id) return 60000, gcds[id] end
        local stances = { [2457] = 1, [71] = 2 }
        LibStub.libs["JustAC-FormCache"].GetFormIDBySpellID = function(id) return stances[id] end""")

    def charges(body, now=2, exact=True):
        parser.InvalidateMacroCache()
        g.body, g.form = body, now
        mods = parser.ShiftsThenCasts(5, 2457, "Battle Stance", 1, 100, "Charge", exact)
        g.form = 0
        return mods is not None

    rage_first = "/startattack\n/use [form:2]Battle Stance\n/use [form:1]Bloodrage\n/use [form:1]Charge"
    assert charges(rage_first), "Bloodrage and Charge go out on one press"
    assert charges("/cast [nostance:1] Battle Stance; Charge"), "the common macro"
    assert not charges("/cast Charge"), "a plain button never swaps"
    assert not charges("/use [form:2]Battle Stance\n/use [form:1]Swipe\n/use [form:1]Charge"), \
        "a spell on the global cooldown ends the press"
    assert not charges("/use [form:2]Battle Stance\n/use [form:1]Defensive Stance\n/use [form:1]Charge"), \
        "a stance on the way leaves the stance Charge needs"
    lua.execute("gcds[2687] = nil")
    assert not charges(rage_first), "its global cooldown unknown: not claimed"
    lua.execute("gcds[2687] = 0")
    fight = "/cast [combat,nostance:1] Battle Stance\n/cast Charge"
    assert not charges(fight), "out of combat that line does nothing"
    g.inCombat = True
    assert charges(fight) and not charges("/cast [nocombat,nostance:1] Battle Stance; Charge"), "and in combat it does"
    g.inCombat = False
    assert charges("/cast [nocombat,nostance:1] Battle Stance; [nocombat] Charge; Intercept"), "the pull half of one key"
    # A condition that is not read is taken as met, which is not good enough for an offer.
    for guess in ("/cast [btn:2,nostance:1] Battle Stance; [btn:2] Charge; Heroic Strike",
                  "/cast [group,nostance:1] Battle Stance; Charge",
                  "/cast [nostance:1] Battle Stance; [@focus,harm] Charge"):
        assert not charges(guess) and charges(guess, exact=False), guess
    assert charges("/cast [@target,harm,nodead,nostance:1] Battle Stance; [harm] Charge"), "the target is the target"
    g.body = ""

    # /castrandom and /userandom hold comma lists too.
    assert found("/castrandom Maul, X") and found("/userandom [nomod] X, Maul"), "random lists are read"

    # The command is the line's first word.
    for body in ("/say /use X", "/run print(1) -- /cast X", "#show /cast X", "/cast[nomod] X"):
        assert not found(body), (body, "only mentions a command")
    assert found("  /cast X") and found("/CAST X") and found("/use [mod][]X"), "real commands are read"

    # A group needing no modifier decides.
    assert read("/use [mod][]X") == {}, "a plain press also casts it"
    assert read("/cast [mod:shift][nomod] X") == {"nomod": True}, "the plain group decides"
    assert read("/cast [][mod:shift] X") == {}, "in either order"
    assert read("/cast [mod:shift][mod:alt] X") == {"mod": "shift"}, "only modified: the first one shows"

    # Combat and stealth change what fires now, not the key.
    for body in ("/cast [combat] X; Y", "/cast [nocombat] X; Y", "/cast [stealth] X; Y", "/cast [nostealth] X; Y"):
        for combat, stealth in ((False, False), (True, False), (False, True)):
            g.inCombat, g.stealthed = combat, stealth
            assert found(body), (body, combat, stealth)
    g.inCombat, g.stealthed = False, False
    g.body = "/cast [combat] X; Y"
    parser.InvalidateMacroCache()
    assert parser.GetMacroSpellInfo(1, 100, "X") is not None, "found out of combat"
    g.inCombat = True
    assert parser.GetMacroSpellInfo(1, 100, "X") is not None, "and still found in combat"
    g.inCombat = False
    g.form = 1
    assert found("/cast [form:1] X") and not found("/cast [form:2] X"), "a form still decides the bar"
    g.form = 0

    # [known] and [noknown]: learned at any rank, lists, and names that cannot be resolved.
    lua.execute("learned = {[772] = true}")
    for condition, expected, why in (
        ("known:rend", True, "learned"),
        ("noknown:rend", False, "learned, so noknown fails"),
        ("known:772", True, "by spell id"),
        ("known:other/rend", True, "a list holds when any entry does"),
        ("noknown:other/rend", False, "and noknown fails when any entry does"),
        ("known:other", False, "not learned"),
        ("noknown:other", True, "not learned, so noknown holds"),
        ("known:no such spell", False, "an unresolved name is the client's to answer"),
        ("noknown:no such spell", True, "either way"),
        ("known:mastery", True, "a passive talent it knows"),
        ("noknown:mastery", False, "either way"),
    ):
        assert found(f"/cast [{condition}] X") is expected, (condition, why)
    lua.execute("ask = SecureCmdOptionParse; SecureCmdOptionParse = function() error('denied') end")
    assert found("/cast [known:no such spell] X") and found("/cast [noknown:no such spell] X"), "no answer proves nothing"
    lua.execute("SecureCmdOptionParse = ask")
    lua.execute("learned, ranks = {}, {[772] = 6546}")
    assert found("/cast [known:772] X"), "a higher rank learned counts for rank 1"
    lua.execute("ranks = {}; learned = {[12286] = true}")
    assert found("/cast [known:improved rend] X"), "a passive talent counts"
    check_swapped_spell(lua, parser, found)
    # [equipped] and [worn]: the key follows the gear. Macros take any case; the query (exact
    # here on purpose) gets the client's own spelling of the type.
    lua.execute("""worn = {Shields = true}
Enum = {ItemClass = {Weapon = 2, Armor = 4}, ItemWeaponSubclass = {Dagger = 15}, ItemArmorSubclass = {Shield = 6},
        SpellBookSpellBank = {Player = 0, Pet = 1}}
C_Item = {IsEquippedItemType = function(t) return worn[t] == true end,
          GetItemSubClassInfo = function(c, s)
              if c == 4 and s == 6 then return "Shields" end
              if c == 2 and s == 15 then return "Daggers" end
          end}""")
    for condition, expected, why in (
        ("equipped:Shields", True, "a shield is on"),
        ("worn:Shields", True, "worn is the same conditional"),
        ("noequipped:Shields", False, "so its negation fails"),
        ("noworn:Shields", False, "under either name"),
        ("equipped:Daggers", False, "nothing of that type is on"),
        ("noequipped:Daggers", True, "so its negation holds"),
        ("equipped:Daggers/Shields", True, "a list holds when any entry does"),
        ("noequipped:Daggers/Shields", False, "and its negation fails when any entry does"),
        ("equipped: Shields ", True, "spaces around the type"),
        ("equipped:shields", True, "lowercase works, as it does in a macro"),
        ("noequipped:shields", False, "for the negation too"),
        ("equipped:SHIELDS", True, "any case"),
        ("equipped:no such type", True, "an unrecognized type proves nothing"),
        ("noequipped:no such type", True, "either way"),
    ):
        assert found(f"/cast [{condition}] X") is expected, (condition, why)
    assert found("/cast [equipped:Shields] X; Y") and not found("/cast [equipped:Shields] Y; [noequipped:Shields] X"), \
        "only the branch the worn gear selects holds the key"
    assert found("/CAST [Equipped:Shields] x"), "the command, the condition's name and the spell are case-free"
    assert found("/castsequence RESET=target X, Y", "Y") and found("/castsequence Reset=5 X, Y"), "so is reset="
    lua.execute('C_Item.IsEquippedItemType = function() error("unreadable") end')
    assert found("/cast [equipped:Shields] X") and found("/cast [noequipped:Shields] X"), "an unreadable answer blocks nothing"
    print("Macro parser: commands, branches, modifier fallback, combat, stealth, known and equipped read as the client does")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
