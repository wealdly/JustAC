# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The Forever swing tracker and attack-speed buff inference (BlizzardAPI/CooldownTracking.lua),
# run outside the game against the real file with PLAYER_SWING events fired through it. The
# event payload is the game's measured behaviour (plain duration + type, inter-swing gaps
# matching the duration); what is tested is the tracker built on it.
#
# Run: python tools/test_forever_swing.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

from wow_stubs import toggle_attacks_lua

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
B.IsSecretValue = function(v) return v == "secret" end
B.Unsecret = function(v) return v end
B.ResolveBaseSpellID = function() return nil end
B.IsForever = function() return true end
-- Slice and Dice: rank 1 5171, rank 3 6774 (the rank the player casts).
local RI = LibStub:NewLibrary("JustAC-RotationImport")
RI.RankBase = function(id) if id == 6774 then return 5171 end return id end
-- Battle Shout ranks 1-2, for the aura memory below.
RI.RankChain = function(id) if id == 6673 or id == 5242 then return { 6673, 5242 } end end
-- Player auras by id: { auraInstanceID, expirationTime }. aurasSecret = combat on Forever.
auras, aurasSecret = {}, true
B.AreAurasSecret = function() return aurasSecret end
C_UnitAuras = { GetPlayerAuraBySpellID = function(id) if not aurasSecret then return auras[id] end end }
local SDB = LibStub:NewLibrary("JustAC-SpellDB")
SDB.HASTE_BUFFS = { [5171] = { swing = 0, max = 40 } }
SDB.NEXT_SWING_SPELLS = { [2973] = true, [14260] = true, [78] = true, [6807] = true }
SDB.StaticLookup = function(t, id) return t[id] end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
now = 100
function GetTime() return now end
local frames = {}
function CreateFrame()
    local f = { events = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:RegisterUnitEvent(e) self.events[e] = true end
    function f:SetScript(_, fn) self.script = fn end
    frames[#frames + 1] = f
    return f
end
function Fire(event, ...)
    for _, f in ipairs(frames) do
        if f.events[event] and f.script then f.script(f, event, ...) end
    end
end
-- The cooldown read is captured when the file loads; tests set cdStub to answer it.
C_Spell = { GetSpellCooldown = function(id) if cdStub then return cdStub(id) end end }
inCombat = false
function InCombatLockdown() return inCombat end
function UnitAttackSpeed() return 2.0, nil end
function UnitRangedDamage() return 3.0 end
"""


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(toggle_attacks_lua('LibStub:NewLibrary("JustAC-SpellDB")'))
    lua.execute((ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8"))
    B = lua.eval('LibStub("JustAC-BlizzardAPI")')
    g = lua.globals()
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    def at(t):
        g.now = t

    lua.execute("""
        spellCurrent, spellRepeat, actionCurrent, actionRepeat = false, false, false, false
        C_Spell.IsCurrentSpell = function() return spellCurrent end
        C_Spell.IsAutoRepeatSpell = function() return spellRepeat end
        local scanner = LibStub:NewLibrary("JustAC-ActionBarScanner")
        scanner.GetDirectSlotForSpell = function() return directSlot end
        C_ActionBar = {
            IsCurrentAction=function(slot) assert(slot==1);return actionCurrent end,
            IsAutoRepeatAction=function(slot) assert(slot==1);return actionRepeat end,
        }
        errors = 0
        function geterrorhandler() return function() errors=errors+1 end end
    """)
    for setup, spell, expected, why in (
        ("directSlot=1;actionCurrent=true", 5019, 2, "wand action checked"),
        ("actionCurrent=false;actionRepeat=true", 5019, 2, "wand auto-repeat action checked"),
        ("actionRepeat=false", 5019, None, "stopped wand"),
        ("actionCurrent='secret';actionRepeat=nil", 5019, None, "unknown action state"),
        ("actionCurrent=true;directSlot=nil", 5019, None, "off-bar wand needs spell evidence"),
        ("spellRepeat=true", 5019, 2, "off-bar running wand"),
        ("spellRepeat=false;directSlot=1", 585, None, "ordinary casts are not auto attacks"),
        ("actionCurrent=true", 75, 2, "Auto Shot shares action fallback"),
        ("spellCurrent=true", 6603, 0, "melee running state unchanged"),
        ("LibStub('JustAC-BlizzardAPI').IsForever=function() return false end", 5019, None,
         "Retail unchanged"),
    ):
        lua.execute(setup)
        check(B.RunningAutoSwing(spell) == expected, why)
    lua.execute("""
        LibStub("JustAC-BlizzardAPI").IsForever=function() return true end
        C_ActionBar.IsCurrentAction=function() error("denied") end
        actionRepeat=false
    """)
    check(B.RunningAutoSwing(5019) is None and g.errors == 1, "denied action read is reported")
    for state, expected in ((True, 0), (False, None), (None, None), ("secret", None)):
        g.spellCurrent = state
        check(B.RunningAutoSwing(2973) == expected, "Raptor Strike queued state: " + str(state))
    lua.execute("spellCurrent=true")
    check(B.RunningAutoSwing(14260) == 0, "higher Raptor Strike ranks share queued-swing state")
    check(B.RunningAutoSwing(78) == 0, "Heroic Strike uses the same queued-swing reader")
    check(B.RunningAutoSwing(6807) == 0, "Maul uses the same queued-swing reader")
    lua.execute("C_Spell.IsCurrentSpell=function() error('queued state denied') end")
    check(B.RunningAutoSwing(2973) is None and g.errors == 2, "denied queued read is reported")
    lua.execute("C_Spell.IsCurrentSpell=function() return spellCurrent end")
    lua.execute("""
        C_ActionBar.IsCurrentAction=function() return true end
        local scanner=LibStub("JustAC-ActionBarScanner")
        scanner.GetDirectSlotForSpell=function() error("macro is not a direct slot") end
        scanner.GetAutoAttackSlotForSpell=function() return pureMacroSlot end
        pureMacroSlot=1
    """)
    check(B.RunningAutoSwing(5019) == 2, "proven pure macro can supply the running checkmark")
    lua.execute("pureMacroSlot=nil")
    check(B.RunningAutoSwing(5019) is None, "rejected mixed macro cannot supply running state")
    lua.execute("C_ActionBar=nil;spellCurrent=false;spellRepeat=false")
    check(B.RunningAutoSwing(5019) is None, "absent action API stays unknown")

    check(B.GetSwingRemaining(0) is None, "no swing yet -> unknown")
    # The game's melee check (PLAYER_SWING_RANGE_UPDATE: swingType, inRange, hasTarget).
    check(B.IsTargetInSwingRange(0) is None, "no range event yet -> unknown")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, false, true)')
    check(B.IsTargetInSwingRange(0) is False, "target out of swing range")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, true, true)')
    check(B.IsTargetInSwingRange(0) is True, "walked into melee")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, true, false)')
    check(B.IsTargetInSwingRange(0) is None, "target gone -> unknown, not 'in range'")
    lua.execute("""
        liveRange = false
        C_SwingTimer = { IsTargetWithinSwingRange = function() return liveRange end }
    """)
    check(B.IsTargetInSwingRange(0) is False, "live OOC range without a range event")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, false, true); liveRange = true')
    check(B.IsTargetInSwingRange(0) is True, "live range overrides a stale event")
    lua.execute("liveRange = false")
    check(B.IsTargetInSwingRange(0) is False, "walking back out updates without an event")
    lua.execute("liveRange = nil")
    check(B.IsTargetInSwingRange(0) is False, "nil direct API preserves a valid out-of-range event")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, true, true)')
    check(B.IsTargetInSwingRange(0) is True, "event updates OOC range when direct API stays nil")
    lua.execute('Fire("PLAYER_TARGET_CHANGED")')
    check(B.IsTargetInSwingRange(0) is None, "target switch clears the previous target's range")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, false, true)')
    check(B.IsTargetInSwingRange(0) is False, "new target's event restores range evidence")
    lua.execute('Fire("PLAYER_SWING_RANGE_UPDATE", 0, false, false)')
    check(B.IsTargetInSwingRange(0) is None, "checksRange=false is not out-of-range evidence")
    lua.execute("C_SwingTimer = nil")
    lua.execute('Fire("PLAYER_ENTERING_WORLD")')          # base speeds read out of combat
    g.inCombat = True
    at(100); lua.execute('Fire("PLAYER_SWING", 2.0, 0)')
    at(100.5)
    check(abs(B.GetSwingRemaining(0) - 1.5) < 1e-9, "1.5s to the next main-hand swing")
    check(abs(B.GetSwingHaste(0) - 1.0) < 1e-9, "normal speed = 1.0")
    check(B.GetSwingRemaining(2) is None, "ranged untouched")
    w = B.GetSwingWindow(0)
    check(w == (100, 102.0), "swing window = last swing .. the swing a queued Heroic Strike waits for")
    at(103.0)
    check(B.GetSwingRemaining(0) == 0, "overdue swing clamps to 0")
    at(105.0)
    check(B.GetSwingRemaining(0) is None, "a whole extra round without a swing -> not swinging")

    # Slice and Dice cast at rank 3; its window is judged by the swings AFTER the cast.
    at(110); lua.execute('Fire("PLAYER_SWING", 2.0, 0)')
    at(110.2); B.NoteOwnCast(6774)
    check(B.IsBuffWindowActive(5171, 6) is True, "fresh cast, no later swing yet: base window")
    t = 111.8
    while t < 120:                                             # 25% faster, swing after swing
        at(t); lua.execute('Fire("PLAYER_SWING", 1.6, 0)')
        t += 1.6
    at(120)
    check(B.IsBuffWindowActive(5171, 6) is True, "swings show the speed-up: up past its 6s base")
    check(abs(B.GetSwingHaste(0) - 1.25) < 1e-9, "haste ratio 1.25")
    at(126)
    check(B.IsBuffWindowActive(5171, 6) is False, "stopped swinging: no evidence, base window over")
    at(121); lua.execute('Fire("PLAYER_SWING", 2.0, 0)')     # speed back to normal
    at(121.5)
    check(B.IsBuffWindowActive(5171, 6) is False, "speed gone: fell off / cancelled")
    at(160)
    check(B.IsBuffWindowActive(5171, 6) is False, "past its maximum: plain window (expired)")

    # Battle Shout cast before a /reload: no cast memory, but the aura read out of combat
    # (rank 2 on the player) carries its expiry into the fight.
    g.aurasSecret = False
    lua.execute("auras[5242] = { auraInstanceID = 1, expirationTime = 300 }")
    at(240)
    check(B.IsBuffWindowActive(6673, 180) is True, "out of combat: rank-2 aura found by rank 1")
    g.aurasSecret = True
    at(280)
    check(B.IsBuffWindowActive(6673, 180) is True, "in combat after a reload: up from the remembered expiry")
    at(301)
    check(B.IsBuffWindowActive(6673, 180) is False, "past the remembered expiry: down")
    g.aurasSecret = False
    lua.execute("auras[5242] = nil")
    at(250)
    check(B.IsBuffWindowActive(6673, 180) is False, "readable and absent: gone, memory dropped")
    g.aurasSecret = True
    check(B.IsBuffWindowActive(6673, 180) is False, "dropped memory stays dropped in combat")

    # Auto Shot switched on: the bar is seeded before the first shot. Its cooldown kept running
    # while off, so the first shot is due when that ends, or 0.5s in (measured), whichever is later.
    at(400); lua.execute('Fire("PLAYER_SWING", 2.0, 2)')       # a real shot
    at(400.5); lua.execute('Fire("STOP_AUTOREPEAT_SPELL")')
    check(B.GetSwingWindow(2) is None, "switched off: no ranged window")
    at(401); lua.execute('Fire("START_AUTOREPEAT_SPELL")')
    check(B.GetSwingWindow(2) == (400, 402.0), "back on within the cooldown: due when it ends")
    at(410); lua.execute('Fire("STOP_AUTOREPEAT_SPELL")')
    at(411); lua.execute('Fire("START_AUTOREPEAT_SPELL")')
    w = B.GetSwingWindow(2)
    check(w and abs(w[0] - 409.5) < 1e-6 and abs(w[1] - 411.5) < 1e-6, "on after a long pause: due 0.5s later")
    at(411.3); lua.execute('Fire("PLAYER_SWING", 2.0, 2)')     # the real first shot replaces it
    check(B.GetSwingWindow(2) == (411.3, 413.3), "the shot itself takes over")

    # A wand shot's lockout reads as each GCD spell's own cooldown for a moment, longer than one
    # GCD: it is the shot's lockout, not the spell's cooldown, while the shot has just fired.
    lua.execute("""
        ownCd = {}
        local B = LibStub("JustAC-BlizzardAPI")
        -- In combat the timer fields are secret: the file's Unsecret turns them into nil.
        cdStub = function(id) return { isActive = ownCd[id] ~= nil, isOnGCD = nil } end
        C_Spell.GetSpellCooldownDuration = function(id) return ownCd[id] end
        C_Spell.GetSpellInfo = function() return nil end
        B.IsDurationBelowSeconds = function(d, s) return d.left <= s end
        B.IsSpellOnCooldown = function(id) return ownCd[id] ~= nil end
        B.CooldownEndsWithin = function(id, s) local d = ownCd[id]; return d == nil or d.left <= s end
    """)
    def ready(sid):
        return B.IsSpellReady(sid)[0]
    at(420); lua.execute('Fire("PLAYER_SWING", 1.565, 2)')
    at(420.04)
    lua.execute("ownCd[594] = { left = 1.525 }; ownCd[8092] = { left = 0.9 }; ownCd[34433] = { left = 30 }")
    check(ready(594) is True, "Shadow Word: Pain under the shot's lockout: ready")
    check(ready(8092) is True, "Mind Blast whose own cooldown ends inside it: ready too")
    check(ready(34433) is False, "a cooldown longer than the shot is the spell's own")
    lua.execute("cdStub = function(id) return { isActive = ownCd[id] ~= nil, isOnGCD = false } end")
    check(ready(8092) is True, "the same lockout reported as a real cooldown (isOnGCD false): ready")
    check(ready(34433) is False, "a real cooldown longer than the shot still is one")
    lua.execute("cdStub = function(id) return { isActive = ownCd[id] ~= nil, isOnGCD = nil } end")
    at(420.5)
    lua.execute("ownCd[594] = { left = 1.065 }")
    check(ready(594) is False, "long after the shot the reading is the spell's own again")
    # The queue's "soon" rescue still covers it: with the wand shot in progress the time until
    # the next press is one GCD (SpellQueue._NextActWindow), and the 1.065s left ends inside it.
    queue_src = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    w_start = queue_src.index("local UNHASTED_GCD_SECONDS = 1.5")
    w_end = queue_src.index("\nend\n", queue_src.index("function SpellQueue._NextActWindow(")) + len("\nend\n")
    lua.execute("""
        local BlizzardAPI = LibStub("JustAC-BlizzardAPI")
        BlizzardAPI.GetGCDLength = function() return nil end
        BlizzardAPI.GetGCDRemaining = function() return 0 end
        local UnitCastingInfo = function() return nil end
        local SpellQueue = {}
    """ + queue_src[w_start:w_end] + """
        NextActWindow = SpellQueue._NextActWindow
    """)
    window = lua.eval("NextActWindow(594, 420.5)")
    check(window == 1.5, f"wand shot in progress: the window is one GCD, got {window}")
    check(B.CooldownEndsWithin(594, window) is True,
          "Shadow Word: Pain keeps its place under the shot's lockout")

    lua.execute("""
        inCombat=false
        function UnitAttackSpeed() return 2,nil,2 end
        function UnitRangedDamage() return 2,20,20 end
        function UnitDamage() return 10,10 end
        function UnitLevel() return 5 end
        function GetSpellBonusDamage() return 0 end
    """)
    for event in ("PLAYER_EQUIPMENT_CHANGED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED",
                  "PLAYER_LEVEL_UP", "UPDATE_SHAPESHIFT_FORM", "PLAYER_TALENT_UPDATE"):
        B.RefreshDamageBaseline()
        check(B.GetAutoAttackDPS(5019, True) == 10, f"baseline populated before {event}")
        lua.execute("inCombat=true")
        g.Fire(event)
        check(B.GetAutoAttackDPS(5019, True) is None, f"{event} invalidates combat baseline")
        lua.execute("inCombat=false")

    lua.execute("""
        targetExists,targetHostile,targetDead=true,true,false
        spellCurrent=true
        function UnitExists(unit) assert(unit=='target');return targetExists end
        function UnitCanAttack(source,unit)
            assert(source=='player' and unit=='target');return targetHostile
        end
        function UnitIsDeadOrGhost(unit) assert(unit=='target');return targetDead end
        Fire("PLAYER_TARGET_CHANGED")
    """)
    check(B.GetMeleeActivityTime() is None, "enabled autoattack alone is not melee activity")
    at(500); g.Fire("PLAYER_SWING", 2.0, 2)
    check(B.GetMeleeActivityTime() is None, "ranged swings cannot create melee activity")
    g.Fire("PLAYER_SWING", 2.0, 0)
    check(B.GetMeleeActivityTime() == 500, "main-hand activity is bound to the current hostile target")
    g.Fire("PLAYER_REGEN_DISABLED")
    check(B.GetMeleeActivityTime() == 500, "combat entry preserves the immediately preceding opener")
    for event in ("PLAYER_TARGET_CHANGED", "PLAYER_LEAVE_COMBAT", "PLAYER_REGEN_ENABLED",
                  "PLAYER_EQUIPMENT_CHANGED", "PLAYER_ENTERING_WORLD"):
        g.Fire("PLAYER_SWING", 2.0, 0)
        g.Fire(event)
        check(B.GetMeleeActivityTime() is None, event + " clears melee activity")
    at(501); g.Fire("PLAYER_SWING", 2.0, 1)
    check(B.GetMeleeActivityTime() == 501, "off-hand activity shares the cue")
    for field in ("targetExists", "targetHostile", "targetDead"):
        g.targetExists, g.targetHostile, g.targetDead = True, True, False
        g.Fire("PLAYER_SWING", 2.0, 0)
        if field == "targetDead": setattr(g, field, True)
        else: setattr(g, field, False)
        check(B.GetMeleeActivityTime() is None, field + " cannot preserve melee activity outside a live hostile target")
    for state in ("secret", False, None):
        g.targetExists = state
        g.Fire("PLAYER_SWING", 2.0, 0)
        check(B.GetMeleeActivityTime() is None, "unreadable/missing target cannot create activity")
    g.targetExists, g.targetHostile, g.targetDead = True, True, False
    g.Fire("PLAYER_SWING", 2.0, 0)
    g.targetExists = "secret"
    check(B.GetMeleeActivityTime() is None, "secret target liveness at query invalidates old activity")
    g.targetExists = True
    g.Fire("PLAYER_SWING", 2.0, 0)
    g.spellCurrent = False
    check(B.GetMeleeActivityTime() is None, "a stopped melee autoattack invalidates activity")
    g.spellCurrent = True
    check(B.GetMeleeActivityTime() is None, "enabling autoattack cannot revive old activity")
    g.Fire("PLAYER_SWING", 2.0, 0)
    at(502)
    g.Fire("PLAYER_SWING", "secret", 0)
    g.Fire("PLAYER_SWING", 2.0, "secret")
    check(B.GetMeleeActivityTime() == 501, "secret swing payloads cannot refresh activity")
    lua.execute("LibStub('JustAC-BlizzardAPI').IsForever=function() return false end")
    check(B.GetMeleeActivityTime() is None, "Retail gains no activity cue")
    lua.execute("LibStub('JustAC-BlizzardAPI').IsForever=function() return true end")
    before = g.errors
    lua.execute("function UnitCanAttack() error('target hostility denied') end")
    g.Fire("PLAYER_SWING", 2.0, 0)
    check(B.GetMeleeActivityTime() is None and g.errors == before + 1, "denied target validity is reported and unknown")

    # A fight that ends with Slice and Dice still running: the sheet then shows the buffed
    # speed, which is not taken for the base (the next pull would read the buff as down).
    lua.execute("""
        attackSpeed = 2.0
        function UnitAttackSpeed() return attackSpeed, nil, 2 end
        timers = {}
        C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        inCombat, aurasSecret = false, true
    """)
    at(700); g.Fire("PLAYER_ENTERING_WORLD")
    g.inCombat = True
    at(701); B.NoteOwnCast(6774)
    at(702); g.Fire("PLAYER_SWING", 1.6, 0)
    check(B.IsBuffWindowActive(5171, 6) is True, "Slice and Dice up by its swings")
    g.inCombat = False
    g.attackSpeed = 1.6
    at(705); g.Fire("PLAYER_REGEN_ENABLED")
    g.inCombat = True
    at(706); g.Fire("PLAYER_SWING", 1.6, 0)
    at(706.1)
    check(abs(B.GetSwingHaste(0) - 1.25) < 1e-9, "combat end under the buff keeps the clean base")
    check(B.IsBuffWindowActive(5171, 6) is True, "chained pull: the buff still reads up")
    check(lua.eval("#timers") == 0, "a kept base needs no further read")
    # Out of combat the aura reads plainly: once it is gone the base follows the sheet again.
    g.inCombat = False
    g.aurasSecret = False
    g.attackSpeed = 2.2
    at(710); g.Fire("UNIT_ATTACK_SPEED")
    g.Fire("PLAYER_SWING", 2.2, 0)
    check(abs(B.GetSwingHaste(0) - 1.0) < 1e-9, "a plainly absent buff lets the base be read")
    # The buff plainly on the player with no cast of ours remembered (after a reload): held.
    lua.execute("auras[5171] = { auraInstanceID = 7 }")
    g.attackSpeed = 1.7
    at(800); g.Fire("UNIT_ATTACK_SPEED")
    g.Fire("PLAYER_SWING", 2.2, 0)
    check(abs(B.GetSwingHaste(0) - 1.0) < 1e-9, "a buff seen on the player holds the base")
    # New gear under the buff: the old base belongs to other gear, so it is unknown until a
    # clean read, which is asked for again.
    g.Fire("PLAYER_EQUIPMENT_CHANGED")
    g.Fire("PLAYER_SWING", 1.7, 0)
    check(B.GetSwingHaste(0) is None and lua.eval("#timers") == 1,
          "equipment change under the buff: base unknown, one re-read scheduled")
    g.Fire("UNIT_ATTACK_SPEED")
    check(lua.eval("#timers") == 1, "a pending re-read is not scheduled twice")
    lua.execute("auras[5171] = nil; attackSpeed = 2.4; timers[1]()")
    check(abs(B.GetSwingHaste(0) - 2.4 / 1.7) < 1e-9, "the re-read takes the base once the buff is gone")

    # A weapon swapped in combat (1.8 to 2.7), the fight ending under Slice and Dice: the base
    # read before the fight is the other weapon's, so it is unknown from the swap until a
    # clean read, and the buff is judged by its cast window meanwhile.
    lua.execute("timers = {}")
    g.attackSpeed = 1.8
    at(900); g.Fire("UNIT_ATTACK_SPEED")
    g.inCombat, g.aurasSecret = True, True
    g.Fire("PLAYER_SWING", 1.8, 0)
    check(abs(B.GetSwingHaste(0) - 1.0) < 1e-9, "the first weapon's base")
    g.attackSpeed = 2.7
    at(901); g.Fire("PLAYER_EQUIPMENT_CHANGED")
    g.Fire("PLAYER_SWING", 2.7, 0)
    check(B.GetSwingHaste(0) is None, "a weapon swapped in combat: base unknown")
    at(902); B.NoteOwnCast(6774)
    at(903); g.Fire("PLAYER_SWING", 2.7 / 1.3, 0)
    check(B.IsBuffWindowActive(5171, 6) is True, "the buff reads up by its cast, not the old weapon's base")
    g.inCombat = False
    g.attackSpeed = 2.7 / 1.3
    at(905); g.Fire("PLAYER_REGEN_ENABLED")
    check(lua.eval("#timers") == 1, "combat end under the buff after a swap: a clean read is asked for")
    g.inCombat = True
    at(906); g.Fire("PLAYER_SWING", 2.7 / 1.3, 0)
    at(906.1)
    check(B.GetSwingHaste(0) is None, "chained pull after the swap: no base from the other weapon")
    check(B.IsBuffWindowActive(5171, 6) is True, "chained pull after the swap: the buff still reads up")
    g.inCombat, g.aurasSecret = False, False
    g.attackSpeed = 2.7
    at(950); lua.execute("if timers[1] then timers[1]() end")
    g.Fire("PLAYER_SWING", 2.7, 0)
    check(abs(B.GetSwingHaste(0) - 1.0) < 1e-9, "the new weapon's base is read once the buff is gone")

    for why in bad:
        print("  FAIL", why)
    print("forever swing: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
