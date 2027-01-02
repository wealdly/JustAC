# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Three-valued and/or over nested gate groups, checked outside the game.
#
# GateVerdict is the one place a gate's true / false / cannot-tell answer is decided, and
# the group half of it is pure logic: no combat state, just how an unknown member moves
# through an `any` or an `all`. That half is worth failing a commit over, so it runs here
# rather than only via /jac inspect. The group cases use two leaves that need next to nothing:
# a stealth gate (one stubbed global) and a dot gate, which cannot tell unless something says
# the DoT should not be started. The other leaves run on stubbed reads: that shows what a leaf
# makes of an answer (unreadable included), not what the live game answers. The burst hold,
# cooldown readiness and tank lift checks next to them load their own functions.
#
# Run: python tools/test_gate_groups.py

import re
import sys
from pathlib import Path

from wow_stubs import LuaRuntime

SRC = Path(__file__).resolve().parent.parent / "SpellQueue.lua"

# The reads behind the leaves, stubbed; later cases add to them or replace them. Lua resolves
# globals at call time, so a branch the cases never reach needs nothing behind it.
PRELUDE = """
SpellQueue = SpellQueue or {}
stealthed = false
function IsStealthed() return stealthed end
ctx = { strict = false }
-- The swing leaf: Forever's swing tracker, stubbed. swingRem[type] = seconds to the next
-- auto attack (nil = unknown: not swinging / retail).
swingRem = {}
-- The buff leaf: buffUp = the window reads up (our own cast inside its duration);
-- hasPick = retail's game pick exists.
buffUp, hasPick = false, false
-- The cast leaf: castMs[id] = the live cast time GetSpellInfo reports (a table = secret).
castMs, castSecret = {}, {}
-- The DoT time-left leaf: timeBelow = DotTracker's answer; asked = the seconds it was asked.
timeBelow, askedSeconds = nil, nil
DotTracker = { IsTimeLeftBelow = function(_, s) askedSeconds = s; return timeBelow end }
BlizzardAPI = { GetSwingRemaining = function(t) return swingRem[t] end,
                IsBuffWindowActive = function() return buffUp end,
                HasGamePick = function() return hasPick end,
                GetDisplaySpellID = function(id) return id == 1 and 2 or id end,
                IsSecretValue = function(v) return rawequal(v, castSecret) end,
                -- The shared cast-time read: plain seconds, nil when unknown or secret.
                GetCastSeconds = function(id)
                    local ms = castMs[id]
                    if type(ms) ~= "number" then return nil end
                    return ms / 1000
                end }
"""


def extract(name, text):
    """The named local function, up to the `end` in its own column."""
    start = text.index("local function %s(" % name)
    indent = len(text[:start].split("\n")[-1])
    m = re.compile(r"^%send$" % (" " * indent), re.M).search(text, start)
    assert m, name
    return text[start:m.end()].replace("local function", "function", 1)


# Gate types the queue deliberately has no evaluator for. Anything else appearing in the
# generated data without a branch in GateVerdict is a gate that silently does nothing -
# which is how a cooldown condition sat inert for as long as it did.
#
# `dot` is here for a measured reason, not an unfinished one. GateVerdict names the type only
# to block a DoT that should not be started (DotWontStart, no game pick); whether the DoT is up
# it never answers. Answering that on Retail needs a live aura instance on the target, and
# 12.1.0 closed every route to one in combat. Measured in game 2026-09-22, Feral, bleeds up on
# the target the whole time:
#
#   instance list      works out of combat (an id, and the duration object answers
#                      "below 30% left" outright) - DENIED in combat
#   lookup by spell    nil in combat with four bleeds tracked on that target; the call
#                      requires a non-secret aura and in combat there is no such thing
#   aura container     renders only: every region, font string and cooldown handed to it
#                      is marked with secret aspects, so nothing reads back
#
# The duration object itself is NOT restricted - only every handle to one is. Zero
# confirmed instances in 38 samples. Do not re-litigate without an API change.
UNEVALUATED = {"dot"}
# Forever gate types with no evaluator: `tick` (time to the next energy tick) needs an
# energy-tick model the probes have not yet shown is measurable. No shipped list carries one
# today; one that did would answer "no opinion" and never block, the documented fail-open
# direction - listed so it is a decision, not drift.
PENDING = {"tick"}
DATA = (Path("SimcRotations.lua"), Path("Forever") / "Rotations.lua")


def check_automatic_burst():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        SpellQueue={}
        b={inCombat=true,sinkCooldowns=true,contextOrder='simc',ctxEnemies=1,profile={}}
        boss=false; classification='normal'; selfBuff=true; seconds=180
        pick=false; target=true
        function UnitClassification() return classification end
        function IsLiveAttackableTarget() return target end
        SpellDB={
            IsPureSelfAura=function() return selfBuff end,
            IsDelayedPayoff=function() return delayed end,
            IsTargetDot=function() return targetDot end,
            GainsOverTime=function() return overTime end,
            IsAreaDot=function() return areaDot end,
            GetSpecKey=function() return 'ROGUE_F' end,
            GetThreatRole=function() return threatRole end,
            IsTankTree=function(_, tree) return tree == 'protection' end,
            IsPlayerTank=function() return tree == 'protection' end,
            IsEarlyArmorTree=function(_, tree) return tree == 'arms' end,
        }
        RotationImport={GetForeverTree=function() return tree end}
        BlizzardAPI={
            HasGamePick=function() return pick end,
            IsSecretValue=function(v) return v==secret end,
            IsTargetBoss=function() return boss end,
            GetTargetLevelDelta=function() return levelDelta end,
            PeekBaseCooldownSeconds=function() return seconds end,
            GetDisplaySpellID=function(id) return id end,
            IsGrouped=function() return grouped end,
            IsFightEnding=function(n, pct) return n == 1 and pct == 35 and below35 end,
        }
        DOT_MIN_TARGET_PCT = 35
        levelDelta = nil; grouped = false
        secret={}
    """ + extract("IsWorthwhileFight", SRC.read_text(encoding="utf-8"))
        + "\n" + extract("IsEliteFoughtAlone", SRC.read_text(encoding="utf-8"))
        + "\n" + extract("HoldAutomaticBurst", SRC.read_text(encoding="utf-8")))
    cases = [
        ("", True),
        ("classification='trivial'", True),
        ("classification='minus'", True),
        ("classification='rare'", True),
        ("classification='elite'", False),
        ("classification='rareelite'", False),
        ("classification='worldboss'", False),
        ("boss=true", False), ("boss=nil", True), ("boss=secret", True),
        ("classification=secret", True), ("classification=nil", True),
        ("b.ctxEnemies=2", False), ("b.ctxEnemies=0", True),
        ("b.ctxEnemies=nil", True), ("b.ctxEnemies=secret", True),
        ("pick=true", False), ("target=false", True),
        ("b.inCombat=false", True), ("b.sinkCooldowns=false", False),
        ("b.inCombat=false;classification='elite'", False),
        ("b.inCombat=false;b.ctxEnemies=3", True),
        ("b.contextOrder='off'", False), ("SpellQueue._rotationIsCustom=true", False),
        ("selfBuff=false", False), ("selfBuff=nil", False), ("selfBuff=secret", False),
        # A pure buff on the pet (Bestial Wrath) is held like one on the player; not when the
        # self-buff read is secret.
        ("selfBuff=false;SpellDB.IsPurePetAura=function() return true end", True),
        ("selfBuff=false;SpellDB.IsPurePetAura=function() return true end;classification='elite'", False),
        ("selfBuff=secret;SpellDB.IsPurePetAura=function() return true end", False),
        ("seconds=119", False), ("seconds=120", True),
        ("seconds=0", False), ("seconds=secret", False),
        ("BlizzardAPI.PeekBaseCooldownSeconds=function() error('denied') end", False),
        ("b.profile.burstTriggers={ROGUE_F={1259799}}", False),
        # A slow payoff on the target alone (Bane of Doom, an armor reduction such as Sunder
        # Armor) waits for a target that lasts, whatever its cooldown or aura shape. A pack of
        # trash does not make that one target live longer.
        ("delayed=true;selfBuff=false;seconds=0", True),
        ("delayed=true;selfBuff=false;classification='elite'", False),
        ("delayed=true;selfBuff=false;levelDelta=-1", True),
        ("delayed=true;selfBuff=false;levelDelta=-2", True),
        ("delayed=true;selfBuff=false;levelDelta=1", False),
        ("delayed=true;selfBuff=false;levelDelta=5", False),
        ("delayed=true;selfBuff=false;levelDelta=0", True),
        ("delayed=true;selfBuff=false;levelDelta=-1;classification='elite'", False),
        ("delayed=true;selfBuff=false;boss=true", False),
        ("delayed=true;selfBuff=false;b.ctxEnemies=2", True),
        ("delayed=true;selfBuff=false;b.ctxEnemies=2;classification='elite'", False),
        ("delayed=false;selfBuff=false;levelDelta=-1", False),
        ("delayed=false;selfBuff=false;levelDelta=1", False),
        ("delayed=true;selfBuff=false;SpellQueue._rotationIsCustom=true", False),
        ("delayed=true;selfBuff=false;b.contextOrder='off'", False),
        # A threat-building armor reduction is not held in a tank tree in a group; alone, or in
        # any other tree, it waits like the rest (Sunder Armor's threat buys a solo tank nothing,
        # and as damage it does not repay its rage on an ordinary target).
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';grouped=true", False),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection'", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';grouped=nil", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';classification='elite'", False),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='arms'", False),
        # Not in a short group fight: the target dies before the reduction repays its press. A
        # grouped tank keeps it, and an elite is no short fight.
        ("delayed=true;selfBuff=false;threatRole='boost';tree='arms';grouped=true;SpellQueue._shortGroupTarget=true", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='arms';grouped=true;SpellQueue._shortGroupTarget=false", False),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';grouped=true;SpellQueue._shortGroupTarget=true", False),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='fury'", True),
        ("delayed=true;selfBuff=false;threatRole=nil;tree='arms'", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree=nil", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='fury';classification='elite'", False),
        ("delayed=true;selfBuff=false;threatRole='taunt';tree='protection'", True),
        # A normal target fought this long is no quick trash kill.
        ("delayed=true;selfBuff=false;b.now=100;targetFightStartedAt=81", True),
        ("delayed=true;selfBuff=false;levelDelta=-1;b.now=100;targetFightStartedAt=81", True),
        ("delayed=true;selfBuff=false;b.now=100;targetFightStartedAt=80", False),
        ("delayed=true;selfBuff=false;b.now=100;targetFightStartedAt=80;b.inCombat=false", True),
        # Damage a minute away (Bane of Doom): time already spent on the target proves nothing.
        ("delayed=true;targetDot=true;selfBuff=false;b.now=100;targetFightStartedAt=40", True),
        ("delayed=true;targetDot=true;selfBuff=false;b.ctxTargetWorthwhile=true", True),
        # Only a boss, or an elite fought alone, outlasts it; a higher level or a group elite does not.
        ("delayed=true;targetDot=true;selfBuff=false;classification='elite'", False),
        ("delayed=true;targetDot=true;selfBuff=false;classification='elite';grouped=true", True),
        ("delayed=true;targetDot=true;selfBuff=false;classification='elite';grouped=nil", True),
        ("delayed=true;targetDot=true;selfBuff=false;levelDelta=1", True),
        ("delayed=true;targetDot=true;selfBuff=false;levelDelta=5", True),
        ("delayed=true;targetDot=true;selfBuff=false;b.ctxEnemies=3", True),
        ("delayed=true;targetDot=true;selfBuff=false;boss=true", False),
        ("delayed=true;targetDot=true;selfBuff=false;boss=true;grouped=true", False),
        ("delayed=true;targetDot=true;selfBuff=false;boss=true;target=false", True),
        # Time spent on an ordinary target does not release a long cooldown; a cached verdict
        # that counted that time does not either.
        ("seconds=180;b.now=100;targetFightStartedAt=60", True),
        ("seconds=180;b.now=100;targetFightStartedAt=60;b.ctxWorthwhile=true", True),
        ("seconds=180;b.now=100;targetFightStartedAt=60;classification='elite'", False),
        # A long cooldown is kept for the fights that need it: a regular target three or more
        # levels above releases it, a smaller gap or an unknown level does not.
        ("levelDelta=3", False), ("levelDelta=5", False),
        ("levelDelta=2", True), ("levelDelta=1", True), ("levelDelta=0", True), ("levelDelta=-3", True),
        ("levelDelta=3;SpellQueue._lowValueTarget=true", True),
        ("levelDelta=3;target=false", True),
        # "Prioritize Your Own Targets": a low-value target is never worthwhile.
        ("SpellQueue._lowValueTarget=true;classification='elite'", True),
        ("SpellQueue._lowValueTarget=true;delayed=true;selfBuff=false;boss=true", True),
        ("SpellQueue._lowValueTarget=true;b.profile.burstTriggers={ROGUE_F={1259799}}", False),
        # A resource paid out over time (Bloodrage) waits out a confirmed dying last enemy, even
        # on an elite; any other fight, or an unconfirmed one, offers it as before.
        ("overTime=true;selfBuff=false;b.ctxDying=true;classification='elite'", True),
        ("overTime=true;selfBuff=false;b.ctxDying=false", False),
        ("overTime=true;selfBuff=false;b.ctxDying=nil", False),
        ("overTime=false;selfBuff=false;b.ctxDying=true", False),
        # A slow payoff waits out a confirmed dying last enemy in every tree, grouped tank and
        # early-armor tree included, even on an elite.
        ("delayed=true;selfBuff=false;b.ctxDying=true;classification='elite'", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';grouped=true;b.ctxDying=true", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='arms';b.ctxDying=true", True),
        ("delayed=true;selfBuff=false;threatRole='boost';tree='protection';grouped=true;b.ctxDying=nil", False),
        # Area damage over time (Consecration) waits once the last enemy is below the damage
        # over time line, an elite too; above it, with others around, or unknown, it is offered.
        ("areaDot=true;selfBuff=false;below35=true;classification='elite'", True),
        ("areaDot=true;selfBuff=false;below35=false", False),
        ("areaDot=true;selfBuff=false;below35=true;b.ctxEnemies=2", False),
        ("areaDot=false;selfBuff=false;below35=true", False),
    ]
    for setup, expected in cases:
        lua.execute("""
            b={inCombat=true,sinkCooldowns=true,contextOrder='simc',ctxEnemies=1,profile={}}
            boss=false;classification='normal';selfBuff=true;seconds=180;delayed=false;overTime=false
            levelDelta=nil;threatRole=nil;tree=nil;targetDot=false;grouped=false;areaDot=false;below35=false
            LONG_FIGHT_SECONDS=20;targetFightStartedAt=nil
            pick=false;target=true;SpellQueue._rotationIsCustom=false;SpellQueue._lowValueTarget=nil
            BlizzardAPI.PeekBaseCooldownSeconds=function() return seconds end
            SpellDB.IsPurePetAura=nil
        """ + setup)
        assert lua.eval("HoldAutomaticBurst(1259799,b)") == expected, setup
    print("Automatic burst hold: %d cases passed" % len(cases))
    return 0


def check_dying_long_casts():
    """WoW Forever, target below 20%: a cast longer than the global cooldown sinks."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    source = SRC.read_text(encoding="utf-8")
    lua.execute("""
        RANK_SINK, ARCH_UNK, ARCH_MISS, GEOM_PEN, ROLE_PEN, UNHASTED_GCD_SECONDS = 9, 3, 4, 1, 1, 1.5
        castTimes, pick, secret, gcd = {}, false, {}, nil
        BlizzardAPI = {
            HasGamePick = function() return pick end,
            IsSecretValue = function(v) return v == secret end,
            GetCachedSpellInfo = function(id) return {castTime = castTimes[id]} end,
            GetSpellGCD = function() return gcd end,
        }
        SpellDB = {}
        function ResolveBurstTriggers() return nil end
        function pattern() return nil end
    """ + extract("IsLongCast", source) + "\n" + extract("ContextRank", source))
    cases = [
        ("castTimes[1]=2000", True, 9, "long cast on a dying target sinks"),
        ("castTimes[1]=2000", False, 3, "long cast on a healthy target keeps its rank"),
        ("castTimes[1]=1500", True, 3, "a cast no longer than the GCD keeps its rank"),
        ("castTimes[1]=0", True, 3, "an instant keeps its rank"),
        ("castTimes[1]=secret", True, 3, "a hidden cast time is not a long cast"),
        ("castTimes[1]=nil", True, 3, "an unknown cast time is not a long cast"),
        ("castTimes[1]=2000; pick=true", True, 3, "retail (game pick): unchanged"),
        ("castTimes[1]=1400; gcd=1.304", True, 9, "longer than a hasted 1.304s GCD: sinks"),
        ("castTimes[1]=1600; gcd=2", True, 3, "within the spell's own measured GCD: keeps its rank"),
    ]
    bad = 0
    for setup, dying, want, why in cases:
        lua.execute("castTimes, pick, gcd = {}, false, nil; " + setup)
        got = lua.eval("ContextRank(1, nil, nil, nil, false, false, %s)" % ("true" if dying else "false"))
        if got != want:
            bad += 1
            print("  FAIL dying long cast: got %s, want %s  (%s)" % (got, want, why))
    print("Dying long casts: %d cases, %d failure(s)" % (len(cases), bad))
    return bad


def check_forever_lockout_readiness():
    """WoW Forever: isActive with isOnGCD unset after a wand shot is a lockout, not a cooldown."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    text = (SRC.parent / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8")
    start = text.index("function BlizzardAPI.IsSpellReady(")
    end = text.index("\nend\n", start) + len("\nend\n")
    lua.execute("""
        BlizzardAPI = {}
        seenReadyAt = {}
        function EstimatedCooldownLeft() return nil end
        forever, ownCooldown, cdInfo = true, false, nil
        C_Spell = { GetSpellCooldownDuration = function() end }
        function C_Spell_GetSpellCooldown() return cdInfo end
        function Unsecret() return nil end
        function ReadyByGCDEnd() return false end
        shotLockout = false
        function ShotLockoutOnly() return shotLockout end
        function GetTime() return 0 end
        BlizzardAPI.IsForever = function() return forever end
        BlizzardAPI.IsSpellOnCooldown = function() return ownCooldown end
    """ + text[start:end])
    cases = [
        ("", True, "Forever lockout without an own cooldown: ready"),
        ("ownCooldown = true", False, "Forever own cooldown under the lockout: not ready"),
        ("ownCooldown = true; shotLockout = true", True, "a cooldown that is the shot's lockout: ready"),
        ("forever = false", False, "retail: isActive still means a real cooldown"),
        ("C_Spell.GetSpellCooldownDuration = nil", False, "no ignore-GCD read: unchanged"),
        ("cdInfo = {isActive = false}", True, "nothing active: ready"),
    ]
    bad = 0
    for setup, want, why in cases:
        lua.execute("""forever, ownCooldown = true, false
            C_Spell.GetSpellCooldownDuration = function() end
            cdInfo = {isActive = true}
            shotLockout = false
        """ + setup)
        got = lua.eval("(BlizzardAPI.IsSpellReady(585))")
        if got != want:
            bad += 1
            print("  FAIL lockout readiness: got %s, want %s  (%s)" % (got, want, why))
    print("Forever lockout readiness: %d cases, %d failure(s)" % (len(cases), bad))
    # One threshold question on the duration object: "does it end within N seconds?"
    start = text.index("function BlizzardAPI.CooldownEndsWithin(")
    end = text.index("\nend\n", start) + len("\nend\n")
    lua.execute("""
        active, below = false, nil
        function DurationObjectActive() return active end
        BlizzardAPI.IsDurationBelowSeconds = function() return below end
        C_Spell.GetSpellCooldownDuration = function() return {} end
    """ + text[start:end])
    within = [
        ("active = false", True, "no cooldown of its own"),
        ("active, below = true, true", True, "ends within the window"),
        ("active, below = true, false", False, "a longer cooldown"),
        ("active, below = true, nil", None, "unanswerable stays unknown"),
        ("C_Spell.GetSpellCooldownDuration = nil", None, "no duration read"),
    ]
    for setup, want, why in within:
        lua.execute("""active, below = false, nil
            C_Spell.GetSpellCooldownDuration = function() return {} end
        """ + setup)
        got = lua.eval("BlizzardAPI.CooldownEndsWithin(585, 1.5)")
        if got != want:
            bad += 1
            print("  FAIL cooldown ends within: got %s, want %s  (%s)" % (got, want, why))
    return bad


def check_tank_lift():
    """A threat entry (tank=) ranks just ahead of the list's filler with a strong tank signal only."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    text = SRC.read_text(encoding="utf-8")
    lua.execute("""
        SIMC_UNRANKED, CONTEXT_STRIDE = 1000, 10000
        function ContextRank() return 1 end
        rankState = {simcMode = true}
    """ + extract("rankOf", text))
    cases = [
        ("rankState.tankLift = false", "rankOf(7386, {rank = 10, tank = 9}) > rankOf(772, {rank = 9})",
         "no signal: the list's order"),
        ("rankState.tankLift = true", "rankOf(7386, {rank = 10, tank = 9}) < rankOf(772, {rank = 9})",
         "a strong tank signal: just ahead of the filler"),
        ("rankState.tankLift = true", "rankOf(7386, {rank = 10, tank = 9}) > rankOf(23922, {rank = 6})",
         "still behind an attack on a cooldown"),
        ("rankState.tankLift = true", "rankOf(772, {rank = 9}) == 10000 + 9", "an entry without tank= keeps its rank"),
    ]
    bad = 0
    for setup, expression, why in cases:
        lua.execute(setup)
        if lua.eval(expression) is not True:
            bad += 1
            print("  FAIL tank lift: %s  (%s)" % (expression, why))
    print("Tank lift: %d cases, %d failure(s)" % (len(cases), bad))
    return bad


def check_coverage():
    emitted = set()
    for name in DATA:
        path = SRC.parent / "Data" / name
        if path.exists():
            emitted |= set(re.findall(r't="([a-z]+)"', path.read_text(encoding="utf-8")))
    handled = set(re.findall(r't == "([a-z]+)"', SRC.read_text(encoding="utf-8")))
    missing = sorted(emitted - handled - UNEVALUATED - PENDING)
    if missing:
        print("  FAIL gate types in the data with no evaluator: %s" % ", ".join(missing))
    return 1 if missing else 0


def check_ready_by_next_press():
    """The shared readiness helper itself, not a stub: the look-ahead rescues only a confirmed
    'not ready', on Forever only, and an unreadable cooldown is no answer."""
    text = SRC.read_text(encoding="utf-8")
    start = text.index("function SpellQueue._ReadyByNextPress(")
    end = text.index("\nend\n", start) + len("\nend\n")
    bad = 0
    cases = [
        # (IsSpellReady, its reason, game pick, ends by next press) -> answer
        ((True, "isOnGCD (GCD only)", False, None), True),
        ((False, "isOnGCD flag (real cooldown)", False, True), True),
        ((False, "isOnGCD flag (real cooldown)", False, None), False),
        ((False, "isOnGCD flag (real cooldown)", False, False), False),
        ((False, "isOnGCD flag (real cooldown)", True, True), False),   # Retail: no rescue
        ((True, "cooldown query failed (fail-open)", False, None), None),
        ((True, "no cooldown API", False, None), None),
    ]
    for (ready, why, pick, ends), want in cases:
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("SpellQueue = {}; BlizzardAPI = { CooldownEndsWithin = function() end }")
        g = lua.globals()
        g.readyV, g.whyV, g.pickV, g.endsV = ready, why, pick, ends
        lua.execute("""
            function BlizzardAPI.IsSpellReady() return readyV, whyV end
            function BlizzardAPI.HasGamePick() return pickV end
            function SpellQueue._CooldownEndsByNextPress() return endsV end
        """)
        lua.execute(text[start:end])
        got = lua.eval("SpellQueue._ReadyByNextPress(1)")
        if got != want:
            bad += 1
            print("  FAIL ready-by-next-press %r got %s, want %s" % ((ready, why, pick, ends), got, want))
    return bad


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(extract("CompareOp", SRC.read_text(encoding="utf-8")))
    lua.execute(extract("ResourceGateHolds", SRC.read_text(encoding="utf-8")))
    lua.execute(extract("IsStackPayoffContext", SRC.read_text(encoding="utf-8")))
    lua.execute(extract("DotFloorExempt", SRC.read_text(encoding="utf-8")))
    lua.execute(extract("DotWontStart", SRC.read_text(encoding="utf-8")))
    rests = next(l for l in SRC.read_text(encoding="utf-8").splitlines() if l.startswith("local RESTS_BELOW"))
    lua.execute(rests.replace("local ", "", 1))
    lua.execute(extract("ThresholdGateBlocks", SRC.read_text(encoding="utf-8")))
    lua.execute(extract("GateVerdict", SRC.read_text(encoding="utf-8")))
    lua.execute("castOnlyBuffSeen = {}")
    run = lua.eval("function(src) return assert(load(src))() end")
    lua.execute("""
        enemies, occupied = 0, nil
        BlizzardAPI.IsSecretValue = function() return false end
        BlizzardAPI.GetEngagedEnemyCount = function() return enemies end
        BlizzardAPI.IsTotemSlotOccupied = function() return occupied end
    """)
    signal_cases = 0
    # The full Sunder stack pays on an elite or a boss only, whatever the group or level gap.
    lua.execute("""
        stackClass = 'normal'
        UnitClassification = function() return stackClass end
        BlizzardAPI.IsGrouped = function() return true end
        BlizzardAPI.GetContentType = function() return 'dungeon' end
        BlizzardAPI.GetTargetLevelDelta = function() return 3 end
    """)
    for cls, expected in (("normal", False), ("rare", False), ("trivial", False),
                          ("elite", True), ("rareelite", True), ("worldboss", True)):
        lua.globals().stackClass = cls
        assert run("return IsStackPayoffContext()") is expected, ("stack payoff", cls)
        signal_cases += 1
    lua.execute("UnitClassification = function() error('denied') end")
    assert run("return IsStackPayoffContext()") is False, "unreadable classification: no stacking"
    signal_cases += 1
    # Distance: "within" may be unsettled (no opinion); "beyond" (neg) needs a settled read.
    lua.execute("SpellDB = SpellDB or {}; withinRead = nil; SpellDB.IsTargetWithin = function() return withinRead end")
    for read, near, beyond in ((True, True, False), (False, False, True), (None, None, False)):
        lua.globals().withinRead = read
        assert run('return GateVerdict({t="near",n=5}, ctx)') is near, ("near", read)
        assert run('return GateVerdict({t="near",n=5,neg=true}, ctx)') is beyond, ("beyond", read)
        signal_cases += 2
    # A gap closer in flight (Charge, Intercept): "beyond" is the distance being closed, not
    # proof. The landing predicate always gets a number (nil would clear the landing).
    lua.execute("""
        now, landing, fleeing = 100, false, nil
        function GetTime() return now end
        SpellQueue._LandingInFlight = function(t)
            assert(type(t) == "number", "the landing check always gets the time")
            return landing
        end
        SpellQueue._FleeingNearby = function() return fleeing end
    """)
    for landing in (False, True):
        lua.globals().landing = landing
        for read, near, beyond in ((True, True, False), (False, False, not landing), (None, None, False)):
            lua.globals().withinRead = read
            assert run('return GateVerdict({t="near",n=5}, ctx)') is near, ("near in flight", landing, read)
            assert run('return GateVerdict({t="near",n=5,neg=true}, ctx)') is beyond, ("beyond", landing, read)
            assert run('return GateVerdict({t="near",n=8,neg=true}, ctx)') is beyond, ("beyond 8", landing, read)
            signal_cases += 3
    # Thunder Clap's single-target gate: beyond melee reach, or an enemy fleeing.
    tc_gate = 'return GateVerdict({t="any",g={{t="near",n=5,neg=true},{t="flee"}}}, ctx)'
    lua.globals().withinRead = False
    for landing, flee, expected in ((True, True, True), (True, None, False),
                                    (False, None, True), (False, True, True)):
        lua.globals().landing, lua.globals().fleeing = landing, flee
        assert run(tc_gate) is expected, ("Thunder Clap gate", landing, flee)
        signal_cases += 1
    # The real landing state (SpellQueueForever.lua), against a yards-aware range read.
    forever = (SRC.parent / "SpellQueueForever.lua").read_text(encoding="utf-8")
    l_start = forever.index("-- Look-ahead: a spell that carries the player to the target")
    l_end = forever.index("--- A melee-reach ability", l_start)
    lua.execute("""
        distance = 6
        SpellDB.IsTargetWithin = function(yards) return distance <= yards end
        SpellDB.LandsAtTarget = function(id) return id == 100 end
        SpellDB.GetEnergize = function() return nil end
    """ + forever[l_start:l_end])
    beyond5 = 'return GateVerdict({t="near",n=5,neg=true}, ctx)'
    lua.execute("now = 100; SpellQueue.NoteLandingCast(100)")
    assert run(beyond5) is False, "Charge in flight at 6 yards: not beyond"
    lua.execute("distance = 4")
    assert run("return SpellQueue._LandingInFlight(GetTime())") is False, "arrived: the landing clears"
    lua.execute("distance = 6")
    assert run(beyond5) is True, "back out at 6 yards after landing: beyond again"
    lua.execute("SpellQueue.NoteLandingCast(100); now = 103.01")
    assert run(beyond5) is True, "a Charge that never landed stops counting after 3 s"
    signal_cases += 4
    lua.execute("""
        SpellQueue._LandingInFlight, SpellQueue.NoteLandingCast = nil, nil
        SpellQueue._ClearLanding, SpellQueue._PendingGain = nil, nil
        SpellQueue._FleeingNearby, fleeing = nil, nil
        function GetTime() return 0 end
        SpellDB.IsTargetWithin = function() return withinRead end
    """)
    for count in (0, 1, 2, 3, 4, 5):
        lua.globals().enemies = count
        assert run('return GateVerdict({t="targets",op=">=",n=4}, ctx)') == (count >= 4)
        # No visible engaged enemy (zero) reads as one: single-target comparisons hold.
        assert run('return GateVerdict({t="targets",op="<",n=3}, ctx)') == (max(count, 1) < 3)
        assert run('return GateVerdict({t="targets",op="<=",n=1}, ctx)') == (max(count, 1) <= 1)
        assert run('return GateVerdict({t="targets",op="=",n=1}, ctx)') == (max(count, 1) == 1)
        assert run('return GateVerdict({t="targets",op=">=",n=2}, ctx)') == (count >= 2)
        assert run('return GateVerdict({t="any",g={{t="targets",op=">=",n=3},{t="unconfirmed"}}}, ctx)') == (count >= 3)
        signal_cases += 2
    for occupied, expected in ((None, False), (True, False), (False, True)):
        lua.globals().occupied = occupied
        assert run('return GateVerdict({t="totem",slot=2,neg=true}, ctx)') == expected
        signal_cases += 1
    for strict in (True, False):
        lua.globals().ctx.strict = strict
        assert run('return GateVerdict({t="unconfirmed"}, ctx)') is False
        signal_cases += 1
    lua.globals().ctx.strict = False
    # In a group: a confirmed read only. Unknown is not a group (Vanish must never be a guess).
    for grouped, expected in ((True, True), (False, False), (None, False)):
        lua.globals().grouped = grouped
        lua.execute("BlizzardAPI.IsGrouped = function() return grouped end")
        assert run('return GateVerdict({t="group"}, ctx)') is expected, grouped
        assert run('return GateVerdict({t="group",neg=true}, ctx)') is (not expected), grouped
        signal_cases += 2
    # A short group fight gives the turn to the spell the gate names (Earth Shock over Flame
    # Shock), but only while that spell is on offer: kept back as an interrupt, nothing changes.
    for grouped, short, free, expected in (
            (True, False, True, True), (True, True, True, False), (True, True, False, True),
            (False, False, True, False), (False, True, True, False), (None, True, True, False)):
        lua.globals().grouped = grouped
        lua.globals().SpellQueue._ShortFightGoesTo = lua.eval("function(id) return id == 8042 and yields end")
        lua.globals().yields = short and free
        assert run('return GateVerdict({t="group",short=8042}, ctx)') is expected, (grouped, short, free)
        assert run('return GateVerdict({t="group",short=8042,neg=true}, ctx)') is (not expected), (grouped, short, free)
        assert run('return GateVerdict({t="group"}, ctx)') is (grouped is True), "a plain group gate ignores it"
        signal_cases += 3
    lua.execute("SpellQueue._ShortFightGoesTo = nil")
    # Being hit (Fire Blast's "a cast would not finish as planned"): the fallback on our own hits,
    # never unknown. The window test asked first (SpellQueue._CastWouldBeHit) is in test_foresight.py.
    lua.execute("beingHit = nil; SpellQueue._BeingHit = function() return beingHit end")
    for hit, expected in ((True, True), (False, False), (None, False)):
        lua.globals().beingHit = hit
        assert run('return GateVerdict({t="hit"}, ctx)') is expected, ("hit", hit)
        signal_cases += 1
    lua.execute("fleeing = nil; SpellQueue._FleeingNearby = function() return fleeing end")
    for flee, expected in ((True, True), (False, False), (None, False)):
        lua.globals().fleeing = flee
        assert run('return GateVerdict({t="flee"}, ctx)') is expected, ("flee", flee)
        signal_cases += 1
    lua.execute("SpellQueue._FleeingNearby = nil")
    assert run('return GateVerdict({t="flee"}, ctx)') is False, "no flee signal: nobody fleeing"
    signal_cases += 1
    lua.execute("SpellQueue._BeingHit = nil")
    assert run('return GateVerdict({t="hit"}, ctx)') is False, "no hit signal: not being hit"
    signal_cases += 1
    # Known: at any rank. A learned rank 2 can leave rank 1 unknown to the spellbook read, and a
    # gate names rank 1 (Frost's Fireball stands in only until Frostbolt is learned).
    lua.execute("""
        knownIDs, highest = {}, nil
        savedBook, savedImport = C_SpellBook, RotationImport
        C_SpellBook = { IsSpellKnown = function(id) return knownIDs[id] == true end }
        RotationImport = { HighestKnownRank = function() return highest end }
    """)
    for setup, expected, why in (("knownIDs, highest = {}, nil", False, "no rank learned"),
                                 ("knownIDs, highest = {[116]=true}, 116", True, "rank 1 learned"),
                                 ("knownIDs, highest = {[205]=true}, 205", True, "only rank 2 reads known")):
        lua.execute(setup)
        assert run('return GateVerdict({t="known",id=116}, ctx)') is expected, why
        assert run('return GateVerdict({t="known",id=116,neg=true}, ctx)') is (not expected), why
        signal_cases += 2
    lua.execute("C_SpellBook, RotationImport = savedBook, savedImport")
    print(f"Forever signal gates: {signal_cases} cases passed")
    lua.execute("gateCtx={}; BlizzardAPI.IsForever=function() return not hasPick end")
    source = SRC.read_text(encoding="utf-8")
    start = source.index("local PROC_CONTEXT_GATES =")
    end = source.index("\n--- Every evaluable SimC gate", start)
    lua.execute(source[start:end] + "\n"
                + extract("SimcGateBlocks", source))
    preference = '{{t="resource",res="combo_points",op=">=",n=5}}'
    both = "function(...) local a, b = SimcGateBlocks(...); return {a, b} end"
    blocks = lua.eval(both)
    gates = lua.eval(f"function() return {preference} end")()
    upper = lua.eval('function() return {{t="resource",res="combo_points",op="<=",n=1}} end')()
    for pick in (False, True):
        lua.globals().hasPick = pick
        # The imported preference holds in both clients and names points as the shortfall.
        assert list(blocks(gates, 2, "combo_points", 5, False).values()) == [True, True]
        assert list(blocks(gates, 5, "combo_points", 5, False).values()) == [False, False]
        # An explicit hold replaces it; an unknown count never blocks.
        assert list(blocks(gates, 2, "combo_points", 5, True).values()) == [False, False]
        assert list(blocks(gates, None, "combo_points", 5, False).values()) == [False, False]
        # A point cap lowers "at least N": 0 leaves the minimum cost the queue checks
        # separately, a positive cap becomes the new target.
        assert list(blocks(gates, 2, "combo_points", 5, False, 0).values()) == [False, False]
        assert list(blocks(gates, 2, "combo_points", 5, False, 3).values()) == [True, True]
        assert list(blocks(gates, 3, "combo_points", 5, False, 3).values()) == [False, False]
        # An upper bound is not a pooling preference: blocks, but is not a points shortfall.
        assert list(blocks(upper, 3, "combo_points", 5, False, 0).values()) == [True, False]
    lua.execute("hasPick=false; enemies=2")
    assert run('return (SimcGateBlocks({{t="targets",op=">=",n=3}},nil,nil,nil,false))') is True
    lua.execute("enemies=3")
    assert run('return (SimcGateBlocks({{t="targets",op=">=",n=3}},nil,nil,nil,false))') is False
    # The proc veto (third return) is worked out only when the caller asks for it: only an
    # entry showing a proc reads it. The first two returns do not depend on the ask.
    veto = lua.eval("""function(ask)
        local a, b, c = SimcGateBlocks({{t="targets",op=">=",n=3}}, nil, nil, nil, false, nil, nil, nil, nil, ask)
        return {a, b, c}
    end""")
    lua.execute("enemies=2")
    assert list(veto(True).values()) == [True, False, True], "a confirmed target-count veto holds over a proc"
    assert list(veto(None).values()) == [True, False, False], "not asked: not evaluated"
    lua.execute("enemies=3")
    assert list(veto(True).values()) == [False, False, False]
    print("Resource pooling policy: 21 checks passed")

    ON = '{t="stealth"}'            # holds only while stealthed
    OFF = '{t="stealth",neg=true}'  # holds only while NOT stealthed
    UNK = '{t="dot",id=1}'          # nothing says it should not start: the canonical unknown
    cases = [
        # stealthed, gate, expected
        (True,  'any', [ON, UNK],   True,  "one member holding settles an `any`"),
        (True,  'any', [OFF, UNK],  None,  "an unknown member keeps `any` undecided"),
        (True,  'any', [OFF, OFF],  False, "`any` fails only when every member fails"),
        (True,  'all', [ON, ON],    True,  "`all` holds when every member holds"),
        (True,  'all', [ON, UNK],   None,  "an unknown member keeps `all` undecided"),
        (True,  'all', [OFF, UNK],  False, "one member failing settles an `all`"),
        (False, 'any', [ON, OFF],   True,  "the stub really does flip the leaves"),
        (True,  'any', [],          None,  "an empty group decides nothing"),
    ]
    bad = 0
    for stealthed, kind, members, want, why in cases:
        lua.execute("stealthed = %s" % str(stealthed).lower())
        gate = '{t="%s",g={%s}}' % (kind, ",".join(members))
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL %-5s %-28s got %s, want %s  (%s)"
                  % (kind, "".join(members) or "{}", got, want, why))
    # nesting: a group inside a group is answered the same way
    lua.execute("stealthed = true")
    nested = '{t="any",g={{t="all",g={%s,%s}},%s}}' % (OFF, ON, ON)
    got = run("return GateVerdict(%s, ctx)" % nested)
    if got is not True:
        bad += 1
        print("  FAIL nested: got %s, want True  (%s)" % (got, nested))
    # The swing leaf (Forever): main hand by default, `ranged` picks the ranged timer.
    swing = [
        ("{[0]=0.3}", '{t="swing",op="<",n=0.4}', True, "seal just before the main-hand swing"),
        ("{[0]=0.9}", '{t="swing",op="<",n=0.4}', False, "too early for it"),
        ("{[2]=1.5}", '{t="swing",op=">",n=1,ranged=true}', True, "Aimed Shot with time to spare"),
        ("{[0]=1.5}", '{t="swing",op=">",n=1,ranged=true}', None, "ranged timer unknown"),
        ("{}", '{t="swing",op="<",n=0.4}', None, "not swinging: no opinion"),
    ]
    for rem, gate, want, why in swing:
        lua.execute("swingRem = %s" % rem)
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL swing %s rem=%s got %s, want %s  (%s)" % (gate, rem, got, want, why))
    # The cast leaf (Forever): the live cast time of the highest known rank (id 1 shows as 2).
    cast = [
        ("{[2]=0}", '{t="cast",id=1,op="<=",n=1.5}', True, "a proc made it instant (read at its rank)"),
        ("{[2]=3000}", '{t="cast",id=1,op="<=",n=1.5}', False, "full cast"),
        ("{[2]=1500}", '{t="cast",id=1,op="<",n=1.5}', False, "Slam at 1.5s: not shortened"),
        ("{[2]=1000}", '{t="cast",id=1,op="<",n=1.5}', True, "Improved Slam"),
        ("{[1]=0}", '{t="cast",id=1,op="<=",n=1.5}', None, "the rank shown is unreadable: no opinion"),
        ("{[2]=castSecret}", '{t="cast",id=1,op="<=",n=1.5}', None, "secret: no opinion"),
    ]
    for ms, gate, want, why in cast:
        lua.execute("castMs = %s" % ms)
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL cast %s ms=%s got %s, want %s  (%s)" % (gate, ms, got, want, why))
    # The DoT time-left leaf (Forever): my DoT's time left against N, or a spell's cast time.
    dot = [
        ("true", "{}", '{t="debuff",id=1079,op=">",n=3}', False, 3, "Rip under 3s: no Bite"),
        ("false", "{}", '{t="debuff",id=1079,op=">",n=3}', True, 3, "Rip with time: Bite"),
        ("true", "{}", '{t="debuff",id=703,op="<",n=1}', True, 1, "Garrote running out"),
        ("nil", "{}", '{t="debuff",id=1079,op=">",n=3}', None, 3, "unknown: no opinion"),
        ("true", "{[2]=2000}", '{t="debuff",id=980,op="<=",ncast=1}', True, 2, "against the cast time"),
        ("true", "{}", '{t="debuff",id=980,op="<=",ncast=1}', None, None, "cast time unknown"),
    ]
    for below, ms, gate, want, asked, why in dot:
        lua.execute("timeBelow, askedSeconds, castMs = %s, nil, %s" % (below, ms))
        got = run("return GateVerdict(%s, ctx)" % gate)
        got_asked = lua.eval("askedSeconds")
        if got != want or got_asked != asked:
            bad += 1
            print("  FAIL dot %s got %s/%s, want %s/%s  (%s)" % (gate, got, got_asked, want, asked, why))
    # A "buff down" gate in the sinking (non-strict) reading: only a provably-up buff on a
    # client with no game pick blocks (Battle Shout must sink while the shout is up).
    buff = [
        ("true", "false", False, "Forever, shout up: blocks"),
        ("false", "false", None, "Forever, shout down: no opinion"),
        ("true", "true", None, "retail: unchanged, no opinion"),
    ]
    for up, pick, want, why in buff:
        lua.execute("buffUp, hasPick = %s, %s" % (up, pick))
        got = run('return GateVerdict({t="buff",id=6673,dur=180,neg=true}, ctx)')
        if got != want:
            bad += 1
            print("  FAIL buff up=%s pick=%s got %s, want %s  (%s)" % (up, pick, got, want, why))
    # A DoT gate on a dying target (Forever): a confirmed low, non-boss target blocks.
    lua.execute("""
DOT_MIN_TARGET_PCT = 35
function UnitExists() return true end
BlizzardAPI.IsUnitHealthBelow = function(_, pct) return targetBelow[pct] end
BlizzardAPI.IsTargetBoss = function() return isBoss end
""")
    dot = [
        ("{[35]=true}", "false", "false", False, "Forever, target under 35%: no new DoT"),
        ("{[35]=false}", "false", "false", None, "healthy target: no opinion"),
        ("{}", "false", "false", None, "health unreadable: no opinion"),
        ("{[35]=true}", "true", "false", None, "a boss low on health: keep DoTs going"),
        ("{[35]=true}", "false", "true", None, "retail (game pick): unchanged"),
    ]
    # A DoT that also hits hard up front (Moonfire) is never blocked on a dying target.
    lua.execute("SpellDB = { IsFrontalDot = function(id) return id == 8921 end }")
    lua.execute("targetBelow, isBoss, hasPick = {[35]=true}, false, false")
    got = run('return GateVerdict({t="dot",id=8921}, ctx)')
    if got is not None:
        bad += 1
        print("  FAIL dot: Moonfire on a dying target got %s, want None (its hit still lands)" % got)
    lua.execute("SpellDB = nil")
    for below, boss, pick, want, why in dot:
        lua.execute("targetBelow, isBoss, hasPick = %s, %s, %s" % (below, boss, pick))
        got = run('return GateVerdict({t="dot",id=772}, ctx)')
        if got != want:
            bad += 1
            print("  FAIL dot below=%s boss=%s pick=%s got %s, want %s  (%s)" % (below, boss, pick, got, want, why))
    # An elite keeps its DoTs going like a boss: that share of its health outlasts them.
    lua.execute("targetBelow, isBoss, hasPick = {[35]=true}, false, false; "
                "UnitClassification = function() return eliteClass end")
    for cls, want in (("elite", None), ("rareelite", None), ("worldboss", None),
                      ("normal", False), ("rare", False)):
        lua.globals().eliteClass = cls
        got = run('return GateVerdict({t="dot",id=772}, ctx)')
        if got != want:
            bad += 1
            print("  FAIL dot on a dying %s target: got %s, want %s" % (cls, got, want))
    lua.execute("UnitClassification = function() error('denied') end")
    if run('return GateVerdict({t="dot",id=772}, ctx)') is not False:
        bad += 1
        print("  FAIL dot: an unreadable classification must keep the dying-target floor")
    # A short group fight (grouped, normal target, no pack): no over-time DoT on a healthy
    # target, while one with a big upfront hit still goes out.
    lua.execute("""SpellDB = { IsFrontalDot = function(id) return id == 8921 end }
targetBelow, isBoss, hasPick = {[35]=false}, false, false""")
    group = [
        ("true", 772, False, "short group fight: Rend skipped"),
        ("true", 8921, None, "short group fight: Moonfire's hit still lands"),
        ("false", 772, None, "solo or worthwhile fight: no opinion"),
    ]
    for short, sid, want, why in group:
        lua.execute("shortGroupFight = %s" % short)
        got = run('return GateVerdict({t="dot",id=%d}, ctx)' % sid)
        if got != want:
            bad += 1
            print("  FAIL group dot %s: got %s, want %s  (%s)" % (sid, got, want, why))
    lua.execute("shortGroupFight, SpellDB = false, nil")
    # A fast solo fight (one regular enemy at or below my level): a new DoT starts only early,
    # and only a spell that is mostly its hit skips the higher floor.
    lua.execute("""FAST_DOT_MIN_TARGET_PCT = 70
SpellDB = { IsFrontalDot = function(id) return id == 8921 or id == 348 end,
            IsMostlyUpfrontDot = function(id) return id == 8921 end }
isBoss, hasPick = false, false""")
    fast = [
        ("true", "{[70]=true,[35]=false}", 772, False, "fast fight, target under 70%: no new Rend"),
        ("true", "{[70]=false,[35]=false}", 772, None, "fast fight, target still healthy: no opinion"),
        ("true", "{}", 772, None, "fast fight, health unreadable: no opinion"),
        ("true", "{[70]=true,[35]=false}", 348, False, "fast fight: a one-third hit (Immolate) is not exempt"),
        ("true", "{[70]=true,[35]=true}", 8921, None, "fast fight: a spell that is mostly its hit still goes out"),
        ("false", "{[70]=true,[35]=false}", 772, None, "not a fast fight: only the 35% rule applies"),
        ("false", "{[70]=true,[35]=true}", 348, None, "not a fast fight: a frontal spell keeps its exemption"),
    ]
    for fastFight, below, sid, want, why in fast:
        lua.execute("fastSoloFight, targetBelow = %s, %s" % (fastFight, below))
        got = run('return GateVerdict({t="dot",id=%d}, ctx)' % sid)
        if got != want:
            bad += 1
            print("  FAIL fast dot %s: got %s, want %s  (%s)" % (sid, got, want, why))
    # A DoT that already ran on this target may be renewed; the ordinary floor still applies.
    lua.execute("ranOnTarget = true; DotTracker.HasRunOnTarget = function() return ranOnTarget end")
    renew = [
        ("true", "{[70]=true,[35]=false}", None, "fast fight: a DoT that ran out is renewed"),
        ("true", "{[70]=true,[35]=true}", False, "renewal still stops on a dying target"),
        ("false", "{[70]=true,[35]=false}", False, "first application in a fast fight stays blocked"),
    ]
    for ran, below, want, why in renew:
        lua.execute("fastSoloFight, ranOnTarget, targetBelow = true, %s, %s" % (ran, below))
        got = run('return GateVerdict({t="dot",id=772}, ctx)')
        if got != want:
            bad += 1
            print("  FAIL renew ran=%s: got %s, want %s  (%s)" % (ran, got, want, why))
    # On a dying target a frontal DoT keeps its exemption only if instant or mostly its hit.
    lua.execute("fastSoloFight, ranOnTarget, targetBelow = false, false, {[70]=true,[35]=true}")
    dying = [
        ("{[348]=2000}", 348, False, "hard-cast Immolate: most of it would be lost"),
        ("{[348]=0}", 348, None, "made instant: the hit is free to take"),
        ("{}", 348, None, "cast time unknown: keeps the exemption"),
        ("{[8921]=2000}", 8921, None, "a cast that is mostly its hit still pays"),
    ]
    for ms, sid, want, why in dying:
        lua.execute("castMs = %s" % ms)
        got = run('return GateVerdict({t="dot",id=%d}, ctx)' % sid)
        if got != want:
            bad += 1
            print("  FAIL dying frontal %s ms=%s: got %s, want %s  (%s)" % (sid, ms, got, want, why))
    lua.execute("castMs, targetBelow, shortGroupFight = {[348]=2000}, {[35]=false}, true")
    if run('return GateVerdict({t="dot",id=348}, ctx)') is not None:
        bad += 1
        print("  FAIL short group fight: a hard-cast frontal DoT on a healthy target still goes out")
    lua.execute("castMs, shortGroupFight = {}, false; DotTracker.HasRunOnTarget = nil")
    lua.execute("hasPick = true; fastSoloFight, targetBelow = true, {[70]=true}")
    if run('return GateVerdict({t="dot",id=772}, ctx)') is not None:
        bad += 1
        print("  FAIL fast dot: retail (game pick) must be unchanged")
    lua.execute("fastSoloFight, hasPick, SpellDB = false, false, nil")
    # Waiting for time on a DoT the queue will not start is met (Ferocious Bite waits on Rip):
    # on a dying target or in a short group fight; never on a healthy target, a boss, or
    # in the strict (leading) reading, where the time left decides as before.
    wait = [
        ("{[35]=true}", "false", "false", "nil", True, "dying target, no Rip: Bite spends"),
        ("{[35]=false}", "false", "false", "nil", False, "healthy target: Bite waits on Rip"),
        ("{[35]=true}", "true", "false", "nil", False, "a boss: Rip still goes out, Bite waits"),
        ("{[35]=false}", "false", "true", "nil", True, "short group fight: Rip never starts"),
        ("{[35]=true}", "false", "false", "true", False, "strict reading: unchanged"),
    ]
    for below, boss, short, strict, want, why in wait:
        lua.execute("timeBelow, targetBelow, isBoss, shortGroupFight = true, %s, %s, %s" % (below, boss, short))
        got = run('return GateVerdict({t="debuff",id=1079,op=">",n=3}, {strict=%s})' % strict)
        if got != want:
            bad += 1
            print("  FAIL dot wait: got %s, want %s  (%s)" % (got, want, why))
    lua.execute("targetBelow, isBoss, shortGroupFight = {}, false, false")
    # A cast-only stack requirement (Maelstrom Weapon) applies once the buff has been seen this
    # session; a player who cannot gain it (no rune) keeps a normal full-length cast.
    lua.execute("""
castOnlyBuffSeen, playerStacks = {}, 0
function StackAtLeast(unit, id, k)
    if unit == "player" and playerStacks ~= nil then return playerStacks >= k end
    return nil
end
function StackHolds(unit, g) return StackAtLeast(unit, g.id, g.n) end
BlizzardAPI.GetAuraStackAtLeast = function() return true end
""")
    maelstrom = '{t="stack",id=408505,op=">=",n=5,required=true,castOnly=true}'
    cast_only = [
        ("playerStacks = 0", maelstrom, True, "never seen: no rune, a normal cast"),
        ("playerStacks = 2", maelstrom, False, "seen: the five-stack requirement applies"),
        ("playerStacks = 0", maelstrom, False, "seen earlier this session: still required"),
        ("playerStacks = 5", maelstrom, True, "five stacks: instant cast"),
        ("castOnlyBuffSeen, playerStacks = {}, 0",
         '{t="stack",id=408505,op=">=",n=5,required=true}', False, "not cast-only: never waived"),
        ("castOnlyBuffSeen, playerStacks = {}, nil",
         maelstrom, False, "unreadable stacks: the requirement stays"),
        ("castOnlyBuffSeen, playerStacks = {}, 0",
         '{t="stack",id=408505,op=">=",n=5,required=true,castOnly=true,tgt=true}', False,
         "a target stack is never waived"),
        # Generator rule 10: stacks unreadable in combat, so the instant cast they make stands in.
        ("castOnlyBuffSeen, playerStacks = {[408505]=true}, nil; castMs = {[403]=0}",
         '{t="any",g={%s,{t="cast",id=403,op="<=",n=0,required=true}}}' % maelstrom, True,
         "stacks unreadable, Lightning Bolt instant: five stacks"),
        ("castOnlyBuffSeen, playerStacks = {[408505]=true}, nil; castMs = {[403]=2500}",
         '{t="any",g={%s,{t="cast",id=403,op="<=",n=0,required=true}}}' % maelstrom, False,
         "stacks unreadable, a full cast: not yet"),
        ("castOnlyBuffSeen, playerStacks = {[408505]=true}, nil; castMs = {}",
         '{t="any",g={%s,{t="cast",id=403,op="<=",n=0,required=true}}}' % maelstrom, False,
         "both unreadable: still required"),
    ]
    for setup, gate, want, why in cast_only:
        lua.execute(setup)
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL cast-only %s: got %s, want %s  (%s)" % (setup, got, want, why))
    # The latch lasts only as long as the buff's source can: a gear change releases it, so a
    # shaman who drops the engraving gets Lightning Bolt back as a normal full-length cast, and
    # one who still has it is noted again with the next stack.
    queue_src = SRC.read_text(encoding="utf-8")
    gear_start = queue_src.index("function SpellQueue.OnEquipmentChanged(")
    lua.execute("wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end end")
    lua.execute(queue_src[gear_start:queue_src.index("\nend", gear_start) + len("\nend")])
    # The gear handler's full rotation invalidation releases it as well; a target swap's
    # (keepSetupIfUnchanged) does not.
    full_start = queue_src.index("function SpellQueue.InvalidateRotationCache(")
    lua.execute(queue_src[full_start:queue_src.index("\nend", full_start) + len("\nend")])
    bolt ='{t="any",g={%s,{t="cast",id=403,op="<=",n=0,required=true}}}' % maelstrom
    for setup, want, why in (
        ("castOnlyBuffSeen, playerStacks = {[408505]=true}, 0; castMs = {[403]=2500}", False,
         "seen this session, no stacks, a full cast: held"),
        ("SpellQueue.OnEquipmentChanged()", True, "gear changed and no stacks confirmed: a normal cast again"),
        ("playerStacks = 1", False, "a stack seen again: the requirement is back"),
        ("playerStacks = 0", False, "and it stays"),
        ("SpellQueue.InvalidateRotationCache(true)", False, "a target swap keeps what was seen"),
        ("SpellQueue.InvalidateRotationCache()", True, "a full invalidation (gear, talents) releases it"),
        ("playerStacks = 1", False, "and a stack seen again brings the requirement back"),
    ):
        lua.execute(setup)
        got = run("return GateVerdict(%s, ctx)" % bolt)
        if got != want:
            bad += 1
            print("  FAIL cast-only release %s: got %s, want %s  (%s)" % (setup, got, want, why))
    # Target stacks unreadable: my own counted applications answer (Sunder Armor).
    lua.execute("ownStacks = nil; DotTracker.GetOwnStacks = function() return ownStacks end")
    sunder = '{t="stack",id=7386,op="<",n=1,tgt=true}'
    own = [
        ("nil", sunder, None, "never sundered here: no opinion"),
        ("0", sunder, True, "known gone: apply it"),
        ("2", sunder, False, "two of mine up: not below one"),
        ("5", '{t="stack",id=7386,op=">=",n=5,tgt=true}', True, "five counted"),
    ]
    for stacks, gate, want, why in own:
        lua.execute("ownStacks = %s" % stacks)
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL own stacks %s: got %s, want %s  (%s)" % (stacks, got, want, why))
    # On an elite the applicator's own "below one" gate asks for the full stack, through one
    # scratch gate kept on the context table (this runs per entry per build: no table per call).
    lua.execute("""
        savedDB, savedClass, savedExists = SpellDB, UnitClassification, UnitExists
        SpellDB = { IsDelayedPayoff = function() return true end, GetStackingMax = function() return 5 end }
        UnitClassification = function() return 'elite' end
        UnitExists = function() return true end
        ctx.stackApplicator, ownStacks = 7386, 2
        sunderGate = {t="stack",id=7386,op="<",n=1,tgt=true}
    """)
    full = run("return GateVerdict(sunderGate, ctx)")
    scratch = lua.eval("ctx.stackScratch")
    again = run("return GateVerdict(sunderGate, ctx)")
    if not (full is True and again is True and scratch is not None
            and lua.eval("ctx.stackScratch == ...", scratch) and lua.eval("ctx.stackScratch.n") == 5
            and lua.eval("sunderGate.n") == 1):
        bad += 1
        print("  FAIL full-stack gate: got %s/%s, scratch n=%s, source n=%s" % (
            full, again, lua.eval("ctx.stackScratch and ctx.stackScratch.n"), lua.eval("sunderGate.n")))
    lua.execute("ownStacks = 5")
    if run("return GateVerdict(sunderGate, ctx)") is not False:
        bad += 1
        print("  FAIL full-stack gate: five of mine up should not ask for more")
    lua.execute("SpellDB, UnitClassification, UnitExists = savedDB, savedClass, savedExists; "
                "ctx.stackApplicator = nil")
    lua.execute("DotTracker.GetOwnStacks = nil")
    lua.execute("BlizzardAPI.IsUnitHealthBelow = nil")
    # Life Tap's "starved" leaf (Forever): among the build's known mana spells none usable and
    # one short of mana. NoteManaStarved and the scan are the real functions, the game's answers
    # are stubbed. The scan runs when a build's first `starved` gate asks, never before.
    src = SRC.read_text(encoding="utf-8")
    scan_start = src.index("function SpellQueue._ScanManaStarved(")
    scan = src[scan_start:src.index("\nend", scan_start) + len("\nend")]
    lua.execute("""
manaCostCache = {}
cost = {}         -- spellID -> mana cost
usableOf = {}     -- spellID -> { usable, notEnough }
known = {}
function IsPlayerSpell(id) return known[id] == true end
C_Spell = { GetSpellPowerCost = function(id) return cost[id] and { { type = 0, cost = cost[id] } } or {} end }
BlizzardAPI.IsSecretValue = function() return false end
usableReads = 0
BlizzardAPI.IsSpellUsable = function(id)
    usableReads = usableReads + 1
    local u = usableOf[id] or {true, false}; return u[1], u[2]
end
""" + extract("CostsMana", src) + "\n" + extract("NoteManaStarved", src) + "\n" + scan)
    starved = [
        # pick, known/cost/usable setup, expected verdict
        ("false", "known={[686]=true,[348]=true,[1454]=true}; cost={[686]=25,[348]=25}; "
                  "usableOf={[686]={false,true},[348]={false,true}}", True,
         "Shadow Bolt and Immolate short of mana: starved (Life Tap's own cost is health)"),
        ("false", "known={[686]=true,[348]=true}; cost={[686]=25,[348]=25}; "
                  "usableOf={[686]={false,true},[348]={true,false}}", False, "one mana spell affordable"),
        ("false", "known={[686]=true}; cost={[686]=25}; usableOf={[686]={false,false}}", None,
         "unusable for another reason (moving, no target): no opinion"),
        ("false", "known={}; cost={}; usableOf={}", None, "nothing that costs mana: no opinion"),
        ("true", "known={[686]=true}; cost={[686]=25}; usableOf={[686]={false,true}}", None,
         "retail (game pick): never asked"),
    ]
    for pick, setup, want, why in starved:
        lua.execute("hasPick = %s; manaCostCache = {}; %s" % (pick, setup))
        lua.execute("usableReads = 0; NoteManaStarved({686, 348, 1454})")
        if lua.eval("usableReads") != 0:
            bad += 1
            print("  FAIL starved: the list was scanned before any gate asked  (%s)" % why)
        got = run('return GateVerdict({t="starved"}, ctx)')
        if got != want:
            bad += 1
            print("  FAIL starved got %s, want %s  (%s)" % (got, want, why))
        reads = lua.eval("usableReads")
        if run('return GateVerdict({t="starved"}, ctx)') != want or lua.eval("usableReads") != reads:
            bad += 1
            print("  FAIL starved: a second gate in the same build scanned the list again  (%s)" % why)
    # The cd leaf on Forever: a spell not learned yet reads as unavailable (on cooldown), so
    # "Serpent Sting while Aimed Shot is on cooldown" holds for a hunter without Aimed Shot.
    # readyNext = the queue's shared "ready for the next press" answer (GCD look-ahead): a
    # cooldown that ends by then reads as over in the gate too, as the spell reads in the queue.
    lua.execute("""
        onCd, readyNext = {}, {}
        BlizzardAPI.IsSpellOnCooldown = function(id) return onCd[id] == true end
        SpellQueue._ReadyByNextPress = function(id) return readyNext[id] end
    """)
    cd = [
        # pick, known, on cd, ready by next press, gate, expected
        ("false", "{}", "{}", "{}", '{t="cd",id=19434,neg=true}', True, "Forever, Aimed Shot not learned: counts as on cooldown"),
        ("false", "{[19434]=true}", "{}", "{}", '{t="cd",id=19434,neg=true}', False, "learned and ready: not on cooldown"),
        ("false", "{[19434]=true}", "{[19434]=true}", "{}", '{t="cd",id=19434,neg=true}', True, "learned and on cooldown"),
        ("false", "{}", "{}", "{}", '{t="cd",id=19434}', False, "not learned: never 'ready'"),
        ("true", "{}", "{}", "{}", '{t="cd",id=19434,neg=true}', False, "retail (game pick): unchanged"),
        ("false", "{[19434]=true}", "{[19434]=true}", "{[19434]=true}", '{t="cd",id=19434,neg=true}', False,
         "Forever, cooldown ends by the next press: over, as the queue reads it"),
        ("false", "{[19434]=true}", "{[19434]=true}", "{[19434]=true}", '{t="cd",id=19434}', True,
         "Forever, ends by the next press: the 'ready' side holds too"),
        ("true", "{}", "{[19434]=true}", "{[19434]=true}", '{t="cd",id=19434,neg=true}', False,
         "retail, ends within the GCD: over"),
        ("true", "{}", "{[19434]=true}", "{[19434]=false}", '{t="cd",id=19434,neg=true}', True,
         "retail, still running after the GCD: on cooldown"),
        ("true", "{}", "{[19434]=true}", "{}", '{t="cd",id=19434,neg=true}', True,
         "retail, unknown look-ahead: the literal read stands"),
    ]
    for pick, known, oncd, ready, gate, want, why in cd:
        lua.execute("hasPick = %s; known = %s; onCd = %s; readyNext = %s" % (pick, known, oncd, ready))
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL cd %s got %s, want %s  (%s)" % (gate, got, want, why))
    # Health and power thresholds with the engine's curve technique working, and blocked (a
    # future patch): blocked, each resource is read where it rests (mana plentiful, rage empty,
    # the player's health full); energy and the target's health keep "no opinion".
    lua.execute("""
        powerBelow, healthBelow, gateAvail = nil, nil, true
        SpellQueue.PowerGateThreshold = function(g) return g.n, 0 end
        BlizzardAPI.IsUnitPowerBelow = function() return powerBelow end
        BlizzardAPI.IsUnitHealthBelow = function() return healthBelow end
        BlizzardAPI.IsThresholdGateAvailable = function() return gateAvail end
        UnitExists = function() return true end
        UnitCanAttack = function() return true end
        stealthed = true
    """)
    threshold = [
        # setup, gate, expected, why
        ("powerBelow=true", '{t="power",res="mana",op="<",n=10,ispct=true}', True, "readable: below holds"),
        ("powerBelow=false", '{t="power",res="mana",op="<",n=10,ispct=true}', False, "readable: above blocks"),
        ("powerBelow=nil", '{t="power",res="mana",op="<",n=10,ispct=true}', None,
         "a one-off unknown read: no opinion, as before"),
        ("gateAvail=false", '{t="power",res="mana",op="<",n=10,ispct=true}', False,
         "blocked: mana plentiful, Life Tap's low-mana condition is not met"),
        ("gateAvail=false", '{t="power",res="mana",op=">=",n=20,ispct=true}', True,
         "blocked: a mana floor for spending holds"),
        ("gateAvail=false", '{t="power",res="rage",op=">=",n=90}', False,
         "blocked: rage empty, no rage dump"),
        ("gateAvail=false", '{t="power",res="rage",op="<",n=10}', True,
         "blocked: rage empty, Bloodrage's condition holds"),
        ("gateAvail=false", '{t="power",res="energy",op="<",n=59}', None,
         "blocked: energy keeps no opinion (Adrenaline Rush)"),
        ("gateAvail=false", '{t="health",op=">",pct=50}', True, "blocked: the player's health reads full"),
        ("gateAvail=false", '{t="execute",op="<",pct=20}', None,
         "blocked: the target's health keeps no opinion (the game's usability decides Execute)"),
        ("gateAvail=false",
         '{t="any",g={{t="power",res="mana",op="<",n=10,ispct=true},{t="stealth"}}}', True,
         "an any group's readable branch still decides"),
        ("gateAvail=false",
         '{t="power",res="energy",op="<",n=50,required=true}', False, "required: unchanged"),
    ]
    for setup, gate, want, why in threshold:
        lua.execute("powerBelow, healthBelow, gateAvail = nil, nil, true; " + setup)
        got = run("return GateVerdict(%s, ctx)" % gate)
        if got != want:
            bad += 1
            print("  FAIL threshold %s got %s, want %s  (%s)" % (gate, got, want, why))
    lua.execute("stealthed = false; gateAvail = true")
    bad += check_coverage()
    bad += check_automatic_burst()
    bad += check_dying_long_casts()
    bad += check_forever_lockout_readiness()
    bad += check_tank_lift()
    bad += check_ready_by_next_press()
    print("gate groups: %d case(s), %d failure(s)" % (len(cases) + 2 + len(swing) + len(buff) + len(dot) + len(starved) + len(cd) + len(threshold), bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
