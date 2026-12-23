# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The pre-combat row on WoW Forever: a cure for the player's own poison, disease, curse or magic
debuff, and the rank of a party buff a low-level member can take. Loads the real PrecombatEngine.lua,
SpellDB.lua and generated Forever data.

Run: python tools/test_cures_and_low_level_buffs.py
"""
from test_precombat_preparation import ROOT, new_runtime, seq

STONEFORM, SHATTER = 20594, 1299026


def runtime(cls, known, forever=True):
    lua, _ = new_runtime(forever, precombat=False)
    lua.execute(f"""
        playerClass="{cls}"; combat=false; restricted=false
        for _, id in ipairs({{ {",".join(map(str, known))} }}) do known[id]=true end
        mounted, stealthed, dead, unusable, cooling, blocked, breaks = false, false, false, {{}}, {{}}, {{}}, {{}}
        debuffs, denied, levels = {{}}, false, {{ party1 = 60, party2 = 60 }}
        unitAuras, sent = {{}}, nil
        SPELL_FAILED_LOWLEVEL = "Ziel zu niedrig"
        function InCombatLockdown() return combat end
        function IsMounted() return mounted end
        function IsStealthed() return stealthed end
        resting = true
        function IsResting() return resting end
        function UnitInVehicle() return false end
        function UnitIsDeadOrGhost(unit) return unit == "player" and dead end
        function UnitExists(unit) return levels[unit] ~= nil end
        function UnitLevel(unit) return levels[unit] end
        function UnitIsVisible() return true end
        function UnitIsPlayer() return true end
        function UnitCanAssist() return true end
        function UnitIsConnected() return true end
        function UnitIsUnit(a, b) return a == b end
        local B = LibStub("JustAC-BlizzardAPI")
        B.AreAurasSecret = function() return restricted end
        B.IsSpellUsable = function(id, open) assert(open == false); return not unusable[id], noMana == true end
        B.IsSpellReady = function(id) return not cooling[id] end
        B.GetGroupContext = function() return grouped and "party" or "solo" end
        SpellDB.BreaksForm = function(id) return breaks[id] == true end
        LibStub:NewLibrary("JustAC-SpellQueue").IsSpellBlacklisted = function(id) return blocked[id] == true end
        C_Spell = C_Spell or {{}}
        C_Spell.IsSpellInRange = function() return true end
        C_UnitAuras.GetUnitAuras = function(unit, filter)
            if denied then error("denied") end
            if filter ~= "HARMFUL" then return {{}} end
            assert(unit == "player")
            return debuffs
        end
        C_UnitAuras.GetUnitAuraBySpellID = function(unit, id)
            return unitAuras[unit] and unitAuras[unit][id] or nil
        end
        local RI = LibStub("JustAC-RotationImport", true)
        if RI then
            RI.RankBase = function(id)
                for _, r1 in ipairs({{ 1243, 21562 }}) do
                    for _, g in ipairs(SpellDB.CLASS_MAINTAINED_BUFFS.PRIEST) do
                        for _, rank in ipairs(g.memberAuraIDs[r1] or {{}}) do if rank == id then return r1 end end
                    end
                end
                return id
            end
            RI.HighestKnownRank = function(id)
                for _, groups in pairs(SpellDB.CLASS_MAINTAINED_BUFFS) do
                    for _, g in ipairs(groups) do
                        local chain = g.memberAuraIDs and g.memberAuraIDs[id]
                        if chain then
                            for i = #chain, 1, -1 do if known[chain[i]] then return chain[i] end end
                            return nil
                        end
                    end
                end
                return known[id] and id or nil
            end
        end
    """)
    lua.execute((ROOT / "PrecombatEngine.lua").read_text(encoding="utf-8"))   # after the stubs it localizes
    lua.execute("""
        P = LibStub("JustAC-PrecombatEngine")
        function Debuff(kind, left) return { dispelName = kind, duration = left and 60 or 0, expirationTime = left and now + left or 0 } end
        function Offer(settings) P.ClearCache(); return P.GetMissingClassBuffs(false, 90, false, settings, false) end
    """)
    return lua, lambda: seq(lua.globals().Offer())


def test_cures():
    cases = (
        ("PALADIN", [1152], "Poison", [1152]), ("PALADIN", [1152, 4987], "Poison", [4987]),
        ("PALADIN", [1152], "Magic", []), ("PALADIN", [1152, 4987], "Magic", [4987]),
        ("PALADIN", [1152, 4987], "Curse", []),
        ("DRUID", [8946], "Poison", [8946]), ("DRUID", [8946, 2893], "Poison", [2893]),
        ("DRUID", [2782], "Curse", [2782]), ("DRUID", [2782, 2893], "Disease", []),
        ("PRIEST", [528, 552], "Disease", [552]), ("PRIEST", [527], "Magic", [527]),
        ("PRIEST", [527, 988], "Magic", [988]),
        ("SHAMAN", [526, 2870], "Poison", [526]), ("SHAMAN", [526, 2870], "Disease", [2870]),
        ("MAGE", [475], "Curse", [475]),
        # A racial where the class has no cure, and only then.
        ("WARRIOR", [STONEFORM], "Poison", [STONEFORM]), ("WARRIOR", [STONEFORM], "Curse", []),
        ("ROGUE", [SHATTER], "Curse", [SHATTER]), ("PALADIN", [1152, STONEFORM], "Poison", [1152]),
    )
    for cls, known, kind, want in cases:
        lua, offer = runtime(cls, known)
        assert offer() == [], (cls, "nothing to cure")
        lua.execute(f"debuffs = {{ Debuff('{kind}', 40) }}")
        assert offer() == want, (cls, known, kind, offer(), want)
        assert [i for i in want if not lua.globals().P.offeredCures[i]] == [], "the bar and the click are told"
        lua.execute("debuffs = {}")
        assert offer() == [] and lua.globals().P.offeredCures is None

    # Several debuffs: one press each, one press for both where a spell takes both.
    lua, offer = runtime("DRUID", [2782, 2893])
    lua.execute("debuffs = { Debuff('Curse', 40), Debuff(nil, 40), Debuff('Poison', 40), Debuff('Curse', 90) }")
    assert offer() == [2782, 2893]
    lua, offer = runtime("PALADIN", [4987])
    lua.execute("debuffs = { Debuff('Poison', 40), Debuff('Disease', 40), Debuff('Magic') }")
    assert offer() == [4987], "and a debuff with no time limit counts"

    # Not worth a press, or not possible.
    for setup in ("debuffs = { Debuff('Poison', 4) }", "combat = true", "mounted = true", "stealthed = true",
                  "dead = true", "restricted = true", "denied = true", "blocked[8946] = true",
                  "unusable[8946] = true", "cooling[8946] = true", "debuffs = { secretAuraID }",
                  "debuffs = { { dispelName = secretAuraID, duration = 60, expirationTime = now + 40 } }"):
        lua, offer = runtime("DRUID", [8946])
        lua.execute("debuffs = { Debuff('Poison', 40) }")
        assert offer() == [8946]
        lua.execute(setup)
        assert offer() == [], setup
    # A time that cannot be read is not a reason to leave the debuff on.
    lua, offer = runtime("DRUID", [8946])
    lua.execute("debuffs = { { dispelName = 'Poison', duration = secretAuraID, expirationTime = secretAuraID } }")
    assert offer() == [8946]
    # The cure leaves the form by itself, though the form refuses it.
    lua.execute("unusable[8946] = true; breaks[8946] = true")
    assert offer() == [8946]
    lua.execute("noMana = true")
    assert offer() == [], "but it still costs mana"
    # Abolish keeps curing: no second one while it runs. Out of mana, the racial.
    lua, offer = runtime("DRUID", [2893, 8946])
    lua.execute("debuffs = { Debuff('Poison', 40) }; auraByID[2893] = { duration = 8, expirationTime = now + 6 }")
    assert offer() == []
    lua, offer = runtime("PRIEST", [528, STONEFORM])
    lua.execute("debuffs = { Debuff('Disease', 40) }; unusable[528] = true")
    assert offer() == [STONEFORM]
    # Retail is unchanged.
    lua, offer = runtime("DRUID", [8946, 2782], forever=False)
    lua.execute("debuffs = { Debuff('Poison', 40) }")
    assert 8946 not in offer()


def test_cure_leads_the_row():
    lua, offer = runtime("DRUID", [8946, 1126, 8936])
    lua.execute((ROOT / "DefensiveEngine.lua").read_text(encoding="utf-8"))
    lua.execute("""
        resting = false
        debuffs = { Debuff("Poison", 40) }
        P.IsOfferingNow = function() return true end
        P.GetMissingBuffItems = function() return { 5000 } end
        DE = LibStub("JustAC-DefensiveEngine")
        profile = { precombatBuffs = { stealth = false, topoffHeal = false },
            defensives = { enabled = true, displayMode = "combatOnly", maxIcons = 4, classSpells = {} } }
        function Row(max)
            profile.defensives.maxIcons = max
            P.ClearCache()
            local ids = {}
            for i, e in ipairs(DE.GetDefensiveSpellQueue({ GetProfile = function() return profile end }, false, false)) do
                ids[i] = e.spellID
                if e.spellID == 8946 then assert(e.precombat, "clickable") end
            end
            return ids
        end
    """)
    row = lambda n: seq(lua.globals().Row(n))
    assert row(4) == [8946, 5000, 1126], row(4)
    assert row(1) == [8946], "one icon: the cure takes it"


FORT = [1243, 1244, 1245, 2791, 10937, 10938]   # levels 1, 12, 24, 36, 48, 60


def test_low_level_members():
    def party(known=FORT, setup=""):
        lua, offer = runtime("PRIEST", known)
        lua.execute(f"""grouped, resting = true, false
            auraByID[{known[-1]}] = {{ duration = 1800, expirationTime = now + 1700 }}
            {setup}""")
        target = lua.eval("P.GetBuffTarget")
        return lua, offer, target
    lua, offer, target = party()
    assert offer() == [10938] and target(10938) == "party1", "the top rank where it fits"
    for level, rank in ((60, 10938), (50, 10938), (49, 10937), (38, 10937), (37, 2791), (14, 1245), (13, 1244), (2, 1244), (1, 1243)):
        lua.execute(f"levels = {{ party1 = {level} }}")
        assert offer() == [rank], (level, offer(), rank)
        assert target(rank) == "party1"
    assert lua.eval("SpellDB.MAINTAINED_BUFF_MEMBERS[1244]"), "the click casts it at that member"
    # Any rank on them is enough.
    lua.execute("levels = { party1 = 20 }; unitAuras = { party1 = { [1244] = {} } }")
    assert offer() == []
    # A rank never learned is not offered; with none that fits, on to the next member.
    lua, offer, target = party([10937, 10938], "levels = { party1 = 10, party2 = 60 }")
    assert offer() == [10938] and target(10938) == "party2"
    lua.execute("levels = { party1 = 10 }")
    assert offer() == [], "no endless offer"
    # An unknown level keeps the top rank.
    for level in ("secretAuraID", "-1", "0"):
        lua, offer, target = party(setup=f"levels = {{ party1 = {level} }}")
        assert offer() == [10938], level

    # The game's refusal tightens the assumed gap: rank 48 on level 38 fails, so 10 is too wide.
    def refuse(lua, spell, unit, text="SPELL_FAILED_LOWLEVEL", landed=False):
        lua.execute(f"P.NoteBuffTried({spell}, '{unit}')")
        if landed:
            lua.execute(f"P.NoteBuffLanded({spell})")
        lua.execute(f"P.NoteErrorLine({text})")
    lua, offer, target = party(setup="levels = { party1 = 38 }")
    assert offer() == [10937]
    refuse(lua, 10937, "party1", "'something else'")
    assert offer() == [10937]
    refuse(lua, 10937, "party1", landed=True)
    assert offer() == [10937], "a cast that landed was not refused"
    refuse(lua, 10937, "party1")
    assert offer() == [2791], "the next rank down"
    lua.execute("levels = { party1 = 39 }")
    assert offer() == [10937], "nine levels has not been refused"
    # No line without a try, and a refusal that the levels do not explain teaches nothing.
    lua, offer, target = party(setup="levels = { party1 = 60 }")
    lua.execute("P.NoteErrorLine(SPELL_FAILED_LOWLEVEL)")
    refuse(lua, 10938, "party1")
    assert offer() == [10938]
    # The player's own refusal path still works on its own string.
    lua, offer, target = party(setup="auraByID = {}; SPELL_FAILED_AURA_BOUNCED = 'staerker'; levels = {}")
    assert offer() == [10938]
    refuse(lua, 10938, "player", "SPELL_FAILED_AURA_BOUNCED")
    assert offer() == []


if __name__ == "__main__":
    test_cures()
    test_cure_leads_the_row()
    test_low_level_members()
    print("precombat row: cures for the player's own debuffs, and party buffs at a rank the member can take")
