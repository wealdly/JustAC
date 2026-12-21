# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Character keys of the bundled AceDB-3.0, run from the real library file. Retail keeps
# "Name - Realm". Forever uses "First Surname", where AceDB 33 and older used "First - Realm";
# the library does not carry settings over from the older key, so CarryOverForeverKey in JustAC.lua
# copies them before the database opens.
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
CORE = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
LIBS = ("LibStub/LibStub.lua", "CallbackHandler-1.0/CallbackHandler-1.0.lua", "AceDB-3.0/AceDB-3.0.lua")

# What AceDB 33 saved: one character with its own profile, spec profiles and a finished first run.
OLD_SAVE = """
    JustACDB = {
        profileKeys = {["%(key)s"] = "%(key)s"},
        profiles = {["%(key)s"] = {iconSize = 55}},
        char = {["%(key)s"] = {firstRun = false, specProfiles = {"Tank"}}},
    }
"""
RETAIL_KEY = "Aldo - Area 52"
FOREVER_OLD_KEY = "Aldo - Realm 7 PvE"
FOREVER_KEY = "Aldo Marsh"


def client(forever, save="", rules="", carry=False, default=False, dock=None):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        strmatch, strlenutf8 = string.match, string.len
        geterrorhandler = function() return error end
        securecallfunction = function(f, ...) return f(...) end
        CreateFrame = function()
            return {RegisterEvent = function() end, SetScript = function(_, _, fn) logout = fn end}
        end
        UnitClass = function() return "Mage", "MAGE" end
        UnitRace = function() return "Human", "Human" end
        UnitFactionGroup = function() return "Alliance", "Alliance" end
        GetLocale = function() return "enUS" end
        GetCurrentRegion = function() return 1 end
        GetCurrentRegionName = function() return "US" end
    """)
    if forever:
        lua.execute("""
            local active = {%s}
            Enum = {GameRule = {HardcoreRuleset = 1, RPRuleset = 2, PvPRuleset = 3}}
            C_GameRules = {IsGameRuleActive = function(rule) return active[rule] or false end}
            RegionalUniqueNamesEnabled = function() return true end
            UnitNameUnmodified = function() return "Aldo", "Marsh" end
            UnitName = UnitNameUnmodified
            GetRealmName = function() return "Realm 7 PvE" end
        """ % rules)
    else:
        # Retail has the API too; it answers false there.
        lua.execute("""
            RegionalUniqueNamesEnabled = function() return false end
            UnitNameUnmodified = function() return "Aldo", nil end
            UnitName = UnitNameUnmodified
            GetRealmName = function() return "Area 52" end
        """)
    for lib in LIBS:
        lua.execute((ROOT / "Libs" / lib).read_text(encoding="utf-8"))
    lua.execute(save)
    lua.execute("""
        JustACGlobal = JustACGlobal or {}
        CopyTable = function(t)
            local copy = {}
            for k, v in pairs(t) do copy[k] = type(v) == "table" and CopyTable(v) or v end
            return copy
        end
    """)
    steps = ["CarryOverForeverKey(JustACDB)"] if carry else []
    if dock:  # "before" or "after" the carry-over
        steps.insert(0 if dock == "before" else 1, "KeepPreDockPosition(JustACDB, JustACGlobal)")
    for step in steps:
        start = CORE.index("local function %s(" % step.split("(")[0])
        if step.startswith("CarryOver"):
            start = CORE.index("local function OldForeverKey(")   # its helper, defined just before
        end = CORE.index("\nend", CORE.index("local function %s(" % step.split("(")[0])) + len("\nend")
        lua.execute(CORE[start:end] + "\n" + step)
    lua.execute("""
        db = LibStub("AceDB-3.0"):New("JustACDB", {
            profile = {
                iconSize = 42, targetFrameAnchor = "AUTO",
                framePosition = {point = "BOTTOM", x = 416, y = 356},
            },
            char = {firstRun = true, specProfiles = {}},
        }, %s)
    """ % ("true" if default else "nil"))
    return lua


def log_out(lua):
    """What the client writes on logout: AceDB's own cleanup, then both tables as Lua source."""
    lua.execute("""
        logout({}, "PLAYER_LOGOUT")
        function dump(v)
            if type(v) ~= "table" then return type(v) == "string" and ("%q"):format(v) or tostring(v) end
            local out = {}
            for k, x in pairs(v) do out[#out + 1] = "[" .. dump(k) .. "]=" .. dump(x) end
            return "{" .. table.concat(out, ",") .. "}"
        end
    """)
    return "JustACDB = %s; JustACGlobal = %s" % (lua.eval("dump(JustACDB)"), lua.eval("dump(JustACGlobal)"))


def position(lua):
    return tuple(lua.eval("db.profile." + k) for k in (
        "targetFrameAnchor", "framePosition.point", "framePosition.x", "framePosition.y"))


OLD_POSITION = ("DISABLED", "CENTER", 0, -150)
NEW_POSITION = ("AUTO", "BOTTOM", 416, 356)


def test_retail_key_and_settings_unchanged():
    lua = client(False, OLD_SAVE % {"key": RETAIL_KEY})
    assert lua.eval("db.keys.char") == RETAIL_KEY
    assert lua.eval("db.keys.realm") == "Area 52"
    assert lua.eval("db:GetCurrentProfile()") == RETAIL_KEY
    assert lua.eval("db.profile.iconSize") == 55
    assert lua.eval("db.char.firstRun") is False
    assert lua.eval("db.char.specProfiles[1]") == "Tank"


def test_forever_key():
    for rules, realm in (("", "PvE"), ("[3] = true", "PvP"), ("[2] = true", "RP"),
                         ("[2] = true, [3] = true", "RP-PvP"), ("[1] = true", "Hardcore")):
        lua = client(True, rules=rules)
        assert lua.eval("db.keys.char") == FOREVER_KEY
        assert lua.eval("db.keys.realm") == realm, (rules, lua.eval("db.keys.realm"))


def test_forever_new_key_settings_kept():
    lua = client(True, OLD_SAVE % {"key": FOREVER_KEY})
    assert lua.eval("db:GetCurrentProfile()") == FOREVER_KEY
    assert lua.eval("db.profile.iconSize") == 55
    assert lua.eval("db.char.specProfiles[1]") == "Tank"


def test_library_does_not_carry_over_forever_old_key():
    lua = client(True, OLD_SAVE % {"key": FOREVER_OLD_KEY})
    # The character starts on a new default profile with new character data...
    assert lua.eval("db:GetCurrentProfile()") == FOREVER_KEY
    assert lua.eval("db.profile.iconSize") == 42
    assert lua.eval("db.char.firstRun") is True
    assert lua.eval("db.char.specProfiles[1]") is None
    # ...and the old data stays in the saved variables, its profile still selectable.
    assert lua.eval('JustACDB.char["%s"].specProfiles[1]' % FOREVER_OLD_KEY) == "Tank"
    lua.execute('db:SetProfile("%s")' % FOREVER_OLD_KEY)
    assert lua.eval("db.profile.iconSize") == 55


def test_carry_over_old_key():
    lua = client(True, OLD_SAVE % {"key": FOREVER_OLD_KEY}, carry=True)
    assert lua.eval("db.keys.char") == FOREVER_KEY
    assert lua.eval("db:GetCurrentProfile()") == FOREVER_OLD_KEY
    assert lua.eval("db.profile.iconSize") == 55
    assert lua.eval("db.char.firstRun") is False
    assert lua.eval("db.char.specProfiles[1]") == "Tank"
    # A copy: the old entries stay, and later changes do not reach them.
    lua.execute('db.char.specProfiles[1] = "Healer"')
    assert lua.eval('JustACDB.char["%s"].specProfiles[1]' % FOREVER_OLD_KEY) == "Tank"
    assert lua.eval('JustACDB.profileKeys["%s"]' % FOREVER_OLD_KEY) == FOREVER_OLD_KEY


def test_carry_over_keeps_the_old_profile_choice():
    # The saved choice wins over "use default profile", as it did under the old key.
    lua = client(True, OLD_SAVE % {"key": FOREVER_OLD_KEY}, carry=True, default=True)
    assert lua.eval("db:GetCurrentProfile()") == FOREVER_OLD_KEY


def test_carry_over_leaves_new_key_alone():
    save = OLD_SAVE % {"key": FOREVER_OLD_KEY} + """
        JustACDB.profileKeys["Aldo Marsh"] = "Mine"
        JustACDB.profiles.Mine = {iconSize = 60}
    """
    lua = client(True, save, carry=True)
    assert lua.eval("db:GetCurrentProfile()") == "Mine"
    assert lua.eval("db.char.specProfiles[1]") is None


def test_carry_over_without_anything_to_carry():
    for save in ("", "JustACDB = {}", OLD_SAVE % {"key": "Other - Realm 7 PvE"},
                 OLD_SAVE % {"key": "Aldo - Other Realm"}):
        lua = client(True, save, carry=True)
        assert lua.eval("db:GetCurrentProfile()") == FOREVER_KEY, save
        assert lua.eval("db.profile.iconSize") == 42, save
    # No character data under the old key: the profile choice still carries over.
    lua = client(True, OLD_SAVE % {"key": FOREVER_OLD_KEY} + "JustACDB.char = nil", carry=True)
    assert lua.eval("db.profile.iconSize") == 55


def test_carry_over_when_the_realm_name_is_blank():
    # Forever's GetRealmName answers "" in some sessions, so the old key may be "Aldo - ".
    blank = 'GetRealmName = function() return "" end;'
    for save, why in ((OLD_SAVE % {"key": "Aldo - "}, "saved blank, read now"),
                      (OLD_SAVE % {"key": "Aldo - "} + blank, "blank both times"),
                      (OLD_SAVE % {"key": FOREVER_OLD_KEY} + blank, "saved with a realm, blank now")):
        lua = client(True, save, carry=True)
        assert (lua.eval("db.profile.iconSize"), lua.eval("db.char.specProfiles[1]")) == (55, "Tank"), why
    # The realm's own entry before the blank one; two realms and a blank name now: no guess.
    both = OLD_SAVE % {"key": FOREVER_OLD_KEY} + 'JustACDB.profileKeys["Aldo - "] = "Wrong"'
    assert client(True, both, carry=True).eval("db.profile.iconSize") == 55
    two = OLD_SAVE % {"key": FOREVER_OLD_KEY} + 'JustACDB.profileKeys["Aldo - Other"] = "Other";' + blank
    assert client(True, two, carry=True).eval("db:GetCurrentProfile()") == FOREVER_KEY


def test_carry_over_character_data_without_a_profile_choice():
    # Another character deleted the profile this one used: AceDB drops the choice, not the data.
    lua = client(True, OLD_SAVE % {"key": FOREVER_OLD_KEY} + "JustACDB.profileKeys = {}", carry=True)
    assert lua.eval("db:GetCurrentProfile()") == FOREVER_KEY
    assert lua.eval("db.char.specProfiles[1]") == "Tank"


def test_carry_over_never_touches_retail():
    lua = client(False, OLD_SAVE % {"key": RETAIL_KEY}, carry=True)
    assert lua.eval("db:GetCurrentProfile()") == RETAIL_KEY
    lua.execute("n = 0; for _ in pairs(JustACDB.profileKeys) do n = n + 1 end")
    assert lua.eval("n") == 1


def test_carry_over_runs_before_the_database_opens():
    init = CORE[CORE.index("function JustAC:OnInitialize()"):]
    assert init.index("CarryOverForeverKey(_G.JustACDB)") < init.index("AceDB:New(")


def test_logins_with_the_position_migration():
    old_forever = OLD_SAVE % {"key": FOREVER_OLD_KEY}
    for order in ("before", "after"):
        # Fresh install, both clients: the new defaults, and the same again next login.
        for forever, key in ((False, RETAIL_KEY), (True, FOREVER_KEY)):
            lua = client(forever, carry=True, dock=order)
            for _ in range(2):
                assert lua.eval("db:GetCurrentProfile()") == key
                assert (lua.eval("db.profile.iconSize"), position(lua)) == (42, NEW_POSITION)
                lua = client(forever, log_out(lua), carry=True, dock=order)

        # Existing characters, Retail and old Forever: same profile, old position, old choices.
        for forever, key in ((False, RETAIL_KEY), (True, FOREVER_OLD_KEY)):
            lua = client(forever, OLD_SAVE % {"key": key}, carry=True, dock=order)
            assert lua.eval("db:GetCurrentProfile()") == key
            assert (lua.eval("db.profile.iconSize"), position(lua)) == (55, OLD_POSITION)
            assert lua.eval("db.char.specProfiles[1]") == "Tank"

        # The player then changes everything both migrations wrote; the next login keeps it.
        lua = client(True, old_forever, carry=True, dock=order)
        lua.execute("""
            db:SetProfile("Mine")
            db.char.specProfiles[1] = "Healer"
            db.profile.iconSize = 60
        """)
        assert position(lua) == NEW_POSITION  # a profile made afterwards gets the new defaults
        lua = client(True, log_out(lua), carry=True, dock=order)
        assert lua.eval("db:GetCurrentProfile()") == "Mine"
        assert (lua.eval("db.profile.iconSize"), position(lua)) == (60, NEW_POSITION)
        assert lua.eval("db.char.specProfiles[1]") == "Healer"

        # Re-docking the carried-over profile sticks too.
        lua = client(True, old_forever, carry=True, dock=order)
        lua.execute('db.profile.targetFrameAnchor = "AUTO"')
        lua = client(True, log_out(lua), carry=True, dock=order)
        assert position(lua) == ("AUTO",) + OLD_POSITION[1:]

        # An account whose position migration already ran in 6.15.0, then updates.
        lua = client(True, old_forever + "JustACGlobal = {positionDefaults = 2}", carry=True, dock=order)
        assert (lua.eval("db.profile.iconSize"), position(lua)) == (55, NEW_POSITION)


def main():
    for test in (test_retail_key_and_settings_unchanged, test_forever_key,
                 test_forever_new_key_settings_kept,
                 test_library_does_not_carry_over_forever_old_key,
                 test_carry_over_old_key, test_carry_over_keeps_the_old_profile_choice,
                 test_carry_over_leaves_new_key_alone, test_carry_over_without_anything_to_carry,
                 test_carry_over_when_the_realm_name_is_blank,
                 test_carry_over_character_data_without_a_profile_choice,
                 test_carry_over_never_touches_retail,
                 test_logins_with_the_position_migration,
                 test_carry_over_runs_before_the_database_opens):
        test()
    print("AceDB keys: Retail unchanged, Forever by full name, old Forever key carried over")


if __name__ == "__main__":
    main()
