# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The defensive queue's calls: an entry is lit when the situation asks for it, and with nothing
# called the row is simply unlit. Calls come from the situation (health band, enemies attacking the player, a
# dangerous target attacking you, the last enemy nearly dead) by data-derived category; the
# player's own "wait until below" wins; with the situation unknown, being hurt lights what is usable.
#
# Run: python tools/test_defensive_call.py

import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

from test_forever_defaults import load
from test_self_lockout import setup

ROOT = Path(__file__).resolve().parent.parent

SHIELD_WALL, DEMO_SHOUT, STONEFORM = 871, 1160, 20594

STUBS = """
    attackers, band, healthPct, ending, targetOnMe, classification, delta = 1, 4, 100, false, true, "normal", 0
    Enum = Enum or {}
    Enum.PowerType = { Rage = 1, Energy = 3, Mana = 0 }
    function UnitPowerType() return 1 end
    function UnitIsDeadOrGhost() return false end
    function UnitCanAttack() return true end
    function UnitClassification() return classification end
    local B = BlizzardAPI
    B.GetPlayerAttackerCount = function() return attackers end
    B.GetHealthBand = function() return band end
    B.IsUnitHealthBelow = function(_, pct)
        if healthPct == nil then return nil end
        return healthPct < pct
    end
    B.GetPlayerHealthPercentSafe = function() return nil end
    B.GetLowHealthState = function() return false end
    B.IsActivelyTakingDamage = function() return false end
    B.IsFightEnding = function() return ending end
    B.SafeUnitIsUnit = function(a, b) if a == "targettarget" then return targetOnMe end return false end
    B.IsTargetBoss = function() return false end
    B.GetTargetLevelDelta = function() return delta end
    engaged, grouped, petOut, within = 1, false, false, true
    B.GetEngagedEnemyCount = function() return engaged end
    B.IsGrouped = function() return grouped end
    local realUnitExists = UnitExists
    function UnitExists(u)
        if u == "pet" then return petOut end
        if realUnitExists then return realUnitExists(u) end
        return false
    end
    SpellDB.IsTargetWithin = function() return within end
    profile.defensives.displayMode = "always"
    profile.defensives.classSpells.WARRIOR_F = { defensiveSpells = { 871, 1160, 20594 }, groupHelpSpells = {} }
    inCombat = true
    function Build()
        now = now + 0.5
        wipe(rotationFilterCache)
        DE._ResolveHealthState()
        local isLow = band ~= nil and band <= 2
        local out = {}
        for _, e in ipairs(DE.GetDefensiveSpellQueue(addon, isLow, inCombat)) do
            local id = tostring(e.spellID)
            if e.called then id = id .. "*" end
            if e.waiting then id = id .. "~" end
            out[#out + 1] = id
        end
        return table.concat(out, ",")
    end
"""


def nothing_available_tests(check_value):
    """A character with no defensive it can press (a new character, an emptied list, no stored
    lists yet) gets an empty queue on both clients, at full and at low health, with no error."""
    for forever in (True, False):
        for cls in ("WARRIOR", "PRIEST", "HUNTER"):
            lua = load(forever)
            lua.execute("function InCombatLockdown() return inCombat end; function ResolveBaseSpellID(id) return id end")
            setup(lua, cls)
            lua.execute(STUBS)
            lua.execute("""
                local specKey, playerClass = SpellDB.GetSpecKey()
                key = specKey or playerClass
                function Both()
                    local full = Build()
                    band, healthPct = 1, 10
                    local low = Build()
                    band, healthPct = 4, 100
                    return full .. "|" .. low
                end
            """)
            who = "%s %s" % ("Forever" if forever else "Retail", cls.lower())
            # First load with nothing learned: the default list is seeded, none of it is known.
            lua.execute("""
                BlizzardAPI.IsSpellAvailable = function() return false end
                profile.defensives.classSpells = nil
                DE.InitializeDefensiveSpells(addon)
            """)
            check_value(True, lua.eval("#profile.defensives.classSpells[key].defensiveSpells > 0"),
                        who + ": the default list is still seeded")
            check_value("|", lua.eval("Both()"), who + ": nothing known gives an empty queue")
            lua.execute("profile.defensives.classSpells[key] = { defensiveSpells = {}, groupHelpSpells = {} }")
            check_value("|", lua.eval("Both()"), who + ": emptied lists give an empty queue")
            lua.execute("profile.defensives.classSpells[key] = nil")
            check_value("|", lua.eval("Both()"), who + ": no stored lists give an empty queue")
            check_value(None, lua.eval("DE.GetEmergencyHealID(addon)"), who + ": no emergency heal to offer")


def queue_tests(lua, check):
    lua.execute(STUBS)
    # Single target at full health: nothing is called for.
    check("871,1160,20594", "full health, one attacker: nothing lit")
    # Unknown inputs leave today's order and no call flags.
    lua.execute("attackers = nil")
    check("871,1160,20594", "attacker count unknown (Retail): the queue as before")
    lua.execute("attackers = 1; band = nil")
    check("871,1160,20594", "health band unknown: the queue as before")
    check_reason = lua.eval("DE.GetCallInfo():find('reason=health unknown', 1, true) ~= nil")
    check("871,1160,20594" if check_reason else "reason not recorded", "health unknown: reason recorded")
    # The low-health screen warning alone is not a health reading: still no WAIT.
    lua.execute("BlizzardAPI.GetLowHealthState = function() return true end")
    check("871*,1160*,20594*", "only the low-health warning: hurt, so what is usable is lit")
    lua.execute("BlizzardAPI.GetLowHealthState = function() return false end")
    lua.execute("band = 4; inCombat = false")
    check("871,1160,20594", "out of combat, full health: nothing lit")
    lua.execute("inCombat = true")

    # Several enemies on you: enemy mitigation is called and leads; walls are not.
    lua.execute("attackers = 2")
    check("1160*,871,20594", "two attackers: Demoralizing Shout leads, lit")
    # A dangerous target attacking you counts like a pack.
    lua.execute("now = now + 5; attackers = 1; classification = 'elite'")
    check("1160*,871,20594", "elite attacking you: enemy mitigation called")
    lua.execute("now = now + 5; targetOnMe = false")
    check("871,1160,20594", "elite attacking someone else: not your danger")
    lua.execute("now = now + 5; targetOnMe = true; classification = 'normal'; delta = 3")
    check("1160*,871,20594", "three levels above you: dangerous")
    lua.execute("now = now + 5; delta = 2")
    check("871,1160,20594", "two levels above you: ordinary")
    lua.execute("delta = 0")

    # A pack on your side, only one of it on you: area enemy mitigation protects the others.
    lua.execute("now = now + 5; grouped, engaged = true, 5")
    check("1160*,871,20594", "grouped, five engaged, one on you: Demoralizing Shout")
    lua.execute("now = now + 5; within = nil")
    check("871,1160,20594", "grouped pack, distance unknown: not called")
    lua.execute("now = now + 5; within = false")
    check("871,1160,20594", "grouped pack, target beyond its radius: not called")
    lua.execute("now = now + 5; within = true; engaged = 2")
    check("871,1160,20594", "grouped, two engaged: below the pack size")
    lua.execute("now = now + 5; engaged = 5; grouped = false")
    check("871,1160,20594", "solo without a pet: the engaged count does not count")
    lua.execute("now = now + 5; petOut = true")
    check("1160*,871,20594", "solo with a pet holding a pack: called")
    lua.execute("now = now + 5; petOut, engaged = false, 1")

    # Hurt (below 80): everything but the wall; enemy mitigation needs an attacker.
    lua.execute("now = now + 5; band, healthPct = 3, 70")
    check("1160*,20594*,871", "hurt, one attacker: mitigation and the rest, wall unlit")
    lua.execute("now = now + 5; attackers = 0")
    check("20594*,871,1160", "hurt, nobody on you: enemy mitigation not called")
    lua.execute("attackers = 1; band, healthPct = 2, 40")
    check("871*,1160*,20594*", "badly hurt: the wall is called too")
    lua.execute("now = now + 5; band, healthPct = 3, 70; classification = 'elite'")
    check("871*,1160*,20594*", "hurt in a dangerous fight: the wall is called")
    lua.execute("classification = 'normal'")
    # The last enemy nearly dead: no call outside emergencies.
    lua.execute("now = now + 5; ending = true")
    check("871,1160,20594", "last enemy nearly dead: nothing lit")
    lua.execute("ending = false; band, healthPct = 4, 100")

    # A call outlives its condition by three seconds, then ends.
    lua.execute("now = now + 5; attackers = 2")
    check("1160*,871,20594", "pack: called")
    lua.execute("attackers = 1")
    check("1160*,871,20594", "pack gone: the call holds a moment")
    lua.execute("now = now + 3")
    check("871,1160,20594", "...and then ends")
    # Pressing it ends the call at once: the enemy debuff is held while it runs.
    lua.execute("now = now + 5; attackers = 2")
    check("1160*,871,20594", "pack again: called")
    lua.execute('DE.NoteSpellcastSent("Me", "d1", 1160); DE.NoteSpellcastSucceeded("d1")')
    check("871,20594,1160", "pressed: held, unlit")
    lua.execute("now = now + 50; attackers = 1")

    # The player's own setting wins.
    lua.execute("profile.defensives.spellSettings = { [871] = { waitBelow = 'off' } }")
    check("871*,1160,20594", "wait until below Off: always called")
    lua.execute("profile.defensives.spellSettings = { [871] = { waitBelow = 40 } }")
    check("1160,20594,871~", "a level above your health: waits")
    lua.execute("band, healthPct = 2, 30")
    check("871*,1160*,20594*", "below the level: called")
    lua.execute("profile.defensives.spellSettings = {}; band, healthPct = 4, 100")

    # Show when low: only what is called for.
    lua.execute("now = now + 5; profile.defensives.displayMode = 'healthBased'")
    check("", "show when low, nothing called: empty")
    lua.execute("attackers = 2")
    check("1160*", "show when low, a pack: enemy mitigation shows")
    lua.execute("now = now + 5; attackers = 1; profile.defensives.displayMode = 'always'")

    # One icon: the first in order, unlit.
    lua.execute("profile.defensives.maxIcons = 1")
    check("871", "one icon: the first, unlit")
    lua.execute("profile.defensives.maxIcons = 4")


def escalation_tests(lua, check_value):
    """Taking damage at 60% reads one band worse; that holds between hits instead of flickering."""
    lua.execute("""
        taking, big = false, false
        BlizzardAPI.IsActivelyTakingDamage = function() return taking end
        BlizzardAPI.HasBigDefensive = function() return big end
        band, healthPct = 3, 60
        function Low(after) now = now + after; return DE._ResolveHealthState() end
    """)
    ev = lua.eval
    check_value(False, ev("Low(10)"), "60%, not being hit: not low")
    lua.execute("taking = true")
    check_value(True, ev("Low(1)"), "60% and dropping: low")
    lua.execute("taking = false")
    check_value(True, ev("Low(4)"), "between hits: still low")
    check_value(False, ev("Low(2)"), "no hit for a while: over")
    lua.execute("taking = true; Low(1); taking = false; big = true")
    check_value(False, ev("Low(1)"), "a major defensive is up: over at once")
    lua.execute("big = false")
    check_value(False, ev("Low(0.5)"), "and stays over until the next hit")
    lua.execute("taking = true; Low(1); taking, band = false, 4; Low(1); band = 3")
    check_value(False, ev("Low(1)"), "healed up: over")
    lua.execute("band, healthPct = 4, 100")


def form_tests(lua, check):
    """In a form, a heal that works in it comes before one that would leave it."""
    lua.execute(STUBS)
    lua.execute("""
        bit = bit or { band = function(a, b) return math.floor(a / b) % 2 * b end }   -- b is one bit
        BlizzardAPI.PeekBaseCooldownSeconds = function(id) return id == 22842 and 180 or 0 end
        profile.defensives.classSpells.DRUID_F = { defensiveSpells = { 22812, 774, 5185, 99, 22842 }, groupHelpSpells = {} }
        profile.defensives.maxIcons = 5
        band, healthPct = 3, 70
        function GetShapeshiftFormID() return form end
    """)
    check("22812*,774*,99*,22842*,5185~", "no form: the health order")
    lua.execute("form = 5")
    check("22812*,22842*,774*,99*,5185~", "Bear Form: Frenzied Regeneration before the heals that leave it")
    lua.execute("now = now + 5; band, healthPct = 1, 15")
    check("22812*,22842*,774*,5185*,99*", "badly hurt: then the other heals, not behind Demoralizing Roar")
    lua.execute("now = now + 5; profile.defensives.spellSettings = { [22842] = { waitBelow = 10 } }")
    check("22812*,774*,5185*,99*,22842~", "it waits by your setting: the heals lead")
    lua.execute("now = now + 5; profile.defensives.spellSettings = {}; form = nil")
    lua.execute("function GetShapeshiftFormID() error('denied') end")
    check("22812*,774*,5185*,99*,22842*", "form unreadable: the health order")


ATTACKER_PRELUDE = """
    secret = {}
    function IsSecretValue(v) return rawequal(v, secret) end
    t = 100
    function GetTime() return t end
    plates = {}
    function UnitExists(u)
        local p = plates[tonumber(u:match("nameplate(%d+)"))]
        if p == nil then return false end
        if p.exists ~= nil then return p.exists end
        return true
    end
    function UnitCanAttack(_, u) return plates[tonumber(u:match("(%d+)"))].hostile end
    function UnitAffectingCombat(u) return plates[tonumber(u:match("(%d+)"))].combat end
    forever, platesOff = true, false
    BlizzardAPI = {
        IsForever = function() return forever end,
        EnemyNameplatesOff = function() return platesOff end,
        SafeUnitIsUnit = function(a) return plates[tonumber(a:match("(%d+)"))].onMe end,
    }
    NAMEPLATE_UNITS, NAMEPLATE_TARGETS = {}, {}
    for i = 1, 40 do
        NAMEPLATE_UNITS[i] = "nameplate" .. i
        NAMEPLATE_TARGETS[i] = "nameplate" .. i .. "target"
    end
    function P(hostile, combat, onMe) return { hostile = hostile, combat = combat, onMe = onMe } end
    function Count() t = t + 0.3 return BlizzardAPI.GetPlayerAttackerCount() end
"""


def attacker_tests(check_value):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(ATTACKER_PRELUDE)
    src = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")
    start = src.index("local ATTACKER_FALL_SECONDS")
    end = src.index("\nend\n", src.index("function BlizzardAPI.GetPlayerAttackerCount(")) + len("\nend\n")
    lua.execute(src[start:end])
    ev = lua.eval

    lua.execute("plates = { P(true, true, true), P(true, true, false), P(false, true, true), P(true, false, true) }")
    check_value(1, ev("Count()"), "only hostile, in-combat plates targeting you count")
    lua.execute("plates[2].onMe = true")
    check_value(2, ev("Count()"), "a rise is taken at once")
    lua.execute("plates[2].onMe = false")
    check_value(2, ev("Count()"), "a fall waits")
    lua.execute("t = t + 2")
    check_value(1, ev("Count()"), "...two seconds")
    lua.execute("plates[2].onMe = nil")
    check_value(None, ev("Count()"), "an unreadable comparison: unknown")
    lua.execute("plates[2].onMe = false; plates[2].combat = secret")
    check_value(None, ev("Count()"), "an unreadable combat read: unknown")
    lua.execute("plates[2].combat = true; platesOff = true")
    check_value(None, ev("Count()"), "nameplates off: unknown, not zero")
    lua.execute("platesOff = false; forever = false")
    check_value(None, ev("Count()"), "off Forever: unknown")
    lua.execute("forever = true; plates = {}")
    check_value(0, ev("Count()"), "no plates after unknown: zero at once")
    # A fight that ended unread does not carry its count into the next one.
    lua.execute("plates = { P(true, true, true), P(true, true, true) }")
    check_value(2, ev("Count()"), "a pack of two")
    lua.execute("t = t + 30; plates = { P(true, true, true) }")
    check_value(1, ev("Count()"), "next fight, one attacker: not held at the old two")


PROBE_PRELUDE = """
    secret = {}
    DebugCommands = {}
    function IsSecret(v) return rawequal(v, secret) end
    t, fighting = 100, true
    function GetTime() return t end
    rows = {}
    function emit(kind, text) rows[#rows + 1] = kind .. " " .. text end
    function UnitAffectingCombat() return fighting end
    function UnitExists(u) return u == "nameplate1" or u == "nameplate2" end
    function UnitCanAttack() return true end
    function UnitClassification() return "elite" end
    info = "known=true reason=nil attackers=1 dangerous=true danger=target ending=false band=4 anyLit=true queue=1:1160=true,2:871=false"
    listed = { [1160] = true }
    position = { [1160] = { 1, true } }
    local DE = {
        GetCallInfo = function() return info end,
        IsListedDefensive = function(_, id) return listed[id] == true end,
        QueuePosition = function(id)
            local p = position[id]
            if p then return p[1], p[2] end
        end,
    }
    local B = {
        SafeUnitIsUnit = function(a) return a == "nameplate1target" or a == "targettarget" end,
        GetTargetLevelDelta = function() return 0 end,
        GetAddon = function() return {} end,
    }
    function LibStub(name)
        if name == "JustAC-DefensiveEngine" then return DE end
        if name == "JustAC-BlizzardAPI" then return B end
    end
"""


def probe_tests(check_value):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PROBE_PRELUDE)
    src = (ROOT / "Debug" / "Research" / "Signals.lua").read_text(encoding="utf-8")
    start = src.index("function DebugCommands._DefensiveProbe(")
    end = src.index("\nend", start) + len("\nend")
    lua.execute(src[start:end])
    lua.execute("probe = DebugCommands._DefensiveProbe(emit)")
    ev = lua.eval

    lua.execute("probe.tick(t)")
    check_value(1, ev("#rows"), "probe: the first slot in combat is recorded")
    row = ev("rows[1]")
    for part in ("defensive event=slot from=start to=1160 lit=true", "raw=1 agree=true",
                 "class=elite", "danger=target"):
        check_value(True, part in row, f"probe: slot row has {part}")
    lua.execute("t = t + 0.05; probe.tick(t)")
    check_value(1, ev("#rows"), "probe: no row without a change")
    lua.execute("info = info:gsub('queue=.*', 'queue=1:871=false,2:1160=false'):gsub('anyLit=true', 'anyLit=false'); t = t + 0.2; probe.tick(t)")
    check_value(True, "event=slot from=1160/true to=871 lit=false" in ev("rows[2]"), "probe: change to an unlit row")
    lua.execute("fighting = false; t = t + 0.2; probe.tick(t)")
    check_value(2, ev("#rows"), "probe: nothing out of combat")
    lua.execute("fighting = true")
    # A press: the queue as the press was sent, not after it rebuilt.
    lua.execute('probe.event("UNIT_SPELLCAST_SENT", "player", 1160)')
    lua.execute("position[1160] = { 3, false }")
    lua.execute('probe.event("UNIT_SPELLCAST_SUCCEEDED", "player", 1160)')
    press = ev("rows[#rows]")
    check_value(True, "event=press spell=1160 pos=1 called=true combat=true" in press,
                "probe: press row uses the queue as sent")
    lua.execute('n = #rows; probe.event("UNIT_SPELLCAST_SUCCEEDED", "player", 78)')
    check_value(True, ev("#rows == n"), "probe: an unlisted spell writes nothing")
    lua.execute('probe.event("UNIT_SPELLCAST_SUCCEEDED", "player", secret)')
    check_value(True, ev("#rows == n"), "probe: a secret spell id writes nothing")


def main():
    lua = load(True)
    setup(lua, "WARRIOR")
    bad, cases = [], 0

    def check(want, why):
        nonlocal cases
        cases += 1
        got = lua.eval("Build()")
        if got != want:
            bad.append("  FAIL %-62s got %r, want %r" % (why, got, want))

    def check_value(want, got, why):
        nonlocal cases
        cases += 1
        if got != want:
            bad.append("  FAIL %-62s got %r, want %r" % (why, got, want))

    check_value(4, lua.eval(f"SpellDB.GetDefenseTier({SHIELD_WALL})"), "data: Shield Wall is a wall")
    check_value(45, lua.eval(f"SpellDB.GetEnemyMitigationDuration({DEMO_SHOUT})"),
                "data: Demoralizing Shout weakens the enemy")
    check_value(3, lua.eval(f"SpellDB.GetDefenseTier({STONEFORM})"), "data: Stoneform is untiered")
    queue_tests(lua, check)
    escalation_tests(lua, check_value)
    druid = load(True)
    setup(druid, "DRUID")
    warrior, lua = lua, druid
    form_tests(lua, check)
    lua = warrior
    attacker_tests(check_value)
    probe_tests(check_value)
    nothing_available_tests(check_value)
    # The engine's capture helpers, on the real build.
    lua.execute("attackers = 2; profile.defensives.displayMode = 'always'; now = now + 10")
    lua.eval("Build()")
    check_value(True, lua.eval("DE.GetCallInfo():find('danger=pack', 1, true) ~= nil"),
                "call info names the danger source")
    check_value(1, lua.eval("(DE.QueuePosition(1160))"), "QueuePosition finds the lit entry")
    check_value(True, lua.eval("DE.IsListedDefensive(addon, 1160)"), "a listed defensive")
    check_value(False, lua.eval("DE.IsListedDefensive(addon, 78)"), "an unlisted spell")
    for line in bad:
        print(line)
    print("defensive call: %d case(s), %d failure(s)" % (cases, len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
