# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Real Forever entries and queue assembly, with controlled readiness and range.
from pathlib import Path

from wow_stubs import LuaRuntime, toggle_attacks_lua

from test_gate_groups import extract
from test_buff_refresh_window import buff_window_lua

ROOT = Path(__file__).resolve().parent.parent


def aura_clock_source(root):
    """AuraClock.lua for a harness without a real LibStub: the library becomes global AuraClock."""
    shim = ("do local LibStub = setmetatable({NewLibrary = function() AuraClock = {}; return AuraClock end},"
            " {__call = function() return nil end})\n")
    return shim + (root / "AuraClock.lua").read_text(encoding="utf-8") + "\nend\n"


def forever_stages_body():
    """SpellQueueForever.lua without its header, which captures SpellQueue.lua's file-locals."""
    text = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    return text[text.index("-- Unabsorbed hits on the player"):]

PRELUDE = r"""
local RI = {}
function LibStub(name)
    if name == "JustAC-SpellDB" then return SpellDB end
    return RI
end
function RI.RegisterForever(data, chains, _, damageCooldowns, estimates)
    classes, rankBases, rankChains, pushbackDamage = data, {}, chains, damageCooldowns
    damageEstimates = estimates
    for base, chain in pairs(chains) do
        for _, id in ipairs(chain) do rankBases[id] = base end
    end
end
function RI.RankBase(id) return rankBases[id] or id end
function RI.RankChain(id) return rankChains[RI.RankBase(id)] end
function RI.IsWideOnly(id) return wideOnly ~= nil and wideOnly[RI.RankBase(id)] == true end
function RI.IsLeftOut(id, ctx) return leftOut ~= nil and leftOut[ctx or "st"] ~= nil and leftOut[ctx or "st"][RI.RankBase(id)] == true end
function RI.IsNamed(id) return named == nil or named[RI.RankBase(id)] == true end
function RI.GetPushbackDamageCooldown(id) return pushbackDamage[RI.RankBase(id)] end
function RI.GetDirectDamageEstimate(id) if unpriced[id] then return nil end return damageEstimates[id] end
RotationImport = RI
function wipe(t) for k in pairs(t) do t[k] = nil end end
SpellQueue = { IsSpellBlacklisted = function(id) return blacklisted[id] == true end }
SpellQueue._OneGCD = function() return 1.5 end
-- The time until the next press (SpellQueue._NextActWindow): actWindow, recorded per call.
SpellQueue._NextActWindow = function(id, now) return actWindow end
SpellQueue._CooldownEndsByNextPress = function(id, now)
    return BlizzardAPI.CooldownEndsWithin(id, SpellQueue._NextActWindow(id, now))
end
SpellQueue.WAIT_SENTINEL = -999999999
AUTO_ATTACK_SPELL = 6603
SpellDB = {
    GetSpecKey = function() return specKey end,
    NEXT_SWING_SPELLS = {[78]=true,[845]=true,[2973]=true,[14260]=true,[6807]=true},
}
FOREVER_REAR_ATTACKS = {}
LEAD_BARRED_PENALTY = 100000
FOREVER_PULLS, FOREVER_RANGED_FILLERS = {}, {}
FOREVER_TARGET_SETUP = {}
function SpellDB.RegisterCategories(t)
    FOREVER_REAR_ATTACKS, FOREVER_PULLS, FOREVER_RANGED_FILLERS =
        t.foreverRear, t.foreverPull, t.foreverRanged
    FOREVER_TARGET_SETUP = t.foreverTargetSetup
end
function SpellDB.IsForever() return forever end
function SpellDB.IsChanneled() return false end
function SpellDB.CarriedCount() return 9 end
function StaticLookup(t, id) return t[RI.RankBase(id)] end
function IsStealthed() return stealthed end
function IsPlayerSpell(id) return talents[id] == true end
BlizzardAPI = {
    HasActionablePet = function() return false end,
    IsForever = function() return forever end,
    HasGamePick = function() return not forever end,
    AbilityInRange = function(id) return ranges[RI.RankBase(id)] end,
    IsSpellReady = function(id) return not cooldown[RI.RankBase(id)] end,
    -- cdLeft (seconds, 0 for an inactive own cooldown) answers like the real read; else briefWait.
    CooldownEndsWithin = function(id, s)
        -- The first question in a build is the rescue's (the time until the next press); the
        -- wait order asks again about two GCDs.
        if windowSeen[RI.RankBase(id)] == nil then windowSeen[RI.RankBase(id)] = s end
        windowLast[RI.RankBase(id)] = s
        local left = cdLeft[RI.RankBase(id)]
        if left ~= nil then return left == 0 or left <= s end
        return briefWait[RI.RankBase(id)]
    end,
    IsSpellUsable = function(id)
        local base = RI.RankBase(id)
        return not unusable[base] and not starved[base], starved[base] == true
    end,
    GetDisplaySpellID = function(id) return id end,
    RunningAutoSwing = function() end,
    IsSpellLoCLocked = function(id) return locked[RI.RankBase(id)] == true end,
    IsSpellProcced = function(id) return procs[RI.RankBase(id)] == true end,
    GetClassResourcePoints = function()
        resourceReads = resourceReads + 1
        return points, maximum, resourceName
    end,
    IsSecretValue = function(value) return value == secret end,
    IsPrimaryPowerCapped = function() return capped end,
    SafeUnitIsUnit = function() return targetingMe end,
    GetActionBarUsability = function() return true, false end,
    IsBuffWindowActive = function(id) return buffs[id] == true end,
    GetDirectSpellHit = function(id) return hits[id] end,
    GetCachedSpellInfo = function(id) return {castTime = castTimes[RI.RankBase(id)] or 0} end,
}
function UnitExists(unit)
    if unit == "targettarget" then return targetOfTarget ~= false end
    return targetExists
end
function UnitCanAttack() return hostile end
function UnitIsDeadOrGhost() return targetDead end
function NoteManaStarved() end
function ClaimSpellID(id, added) added[id] = true; return id end
-- Damage racials are on every list; a character knows its own race's alone (`racial`), or none.
RACIALS = {[20554]=true, [20572]=true, [1259799]=true, [1259812]=true, [1259813]=true,
    [1259817]=true, [1259821]=true, [1259823]=true}
function PassesSpellFilters(id)
    return not filtered[RotationImport.RankBase(id)] and (not RACIALS[id] or id == racial)
end
PassesRotationFilters = PassesSpellFilters
function IsSpenderSpell(id) return specKey == "ROGUE_F" end
function IsConfirmedOutOfRange(id) return BlizzardAPI.AbilityInRange(id) == false end
function SimcBuffWindowActive() return false end
function GateInPickWindows() return false end
function HasPositiveBuffGate() return false end
function SimcNegativeBuffBlocks() return false end
function DotGateBlocks() return false end
function RotationImport.GetEntry(id)
    local base = RotationImport.RankBase(id)
    for i, e in ipairs(entries) do
        if e.id == base then return {rank = i, gates = e.gates, delegated = e.delegated, w = e.w, form = e.form,
            petPull = e.petPull, reagent = e.reagent} end
    end
end
function rankOf(id, rec) return rec and rec.rank or 999 end
function AppendRankedBucket(bucket, ranks, count, queue, size, maxIcons)
    local order = {}
    for i = 1, count do order[i] = i end
    table.sort(order, function(a, b)
        if ranks[a] == ranks[b] then return a < b end
        return ranks[a] < ranks[b]
    end)
    for _, i in ipairs(order) do
        if size == maxIcons then break end
        size = size + 1; queue[size] = bucket[i]
    end
    return size
end
function Reset()
    if SpellQueue.ResetNearMeleeHint then SpellQueue.ResetNearMeleeHint() end
    forever, specKey, stacks = true, "SHAMAN_F", 0
    targetExists, hostile = true, true
    targetDead = false
    cachedGapCloserEngine = nil
    wideOnly = {}
    leftOut = nil
    named = nil
    activityAt = nil
    ranges, cooldown, unusable, starved, locked, filtered, blacklisted, procs =
        {[403] = true, [8042] = true}, {}, {}, {}, {}, {}, {}, {}
    SpellQueue._rotationIsCustom = false
    points = nil
    maximum, resourceName, resourceReads = 5, "combo_points", 0
    capped, minimum, costAura, hasCostAura = false, 1, 0, false
    stealthed, targetingMe, talents, buffs = false, false, {[8042] = true}, {}
    SpellQueue._behindTarget = nil
    targetOfTarget = nil
    hits, unpriced, briefWait, cdLeft = {}, {}, {}, {}
    actWindow, windowSeen, windowLast = 1.5, {}, {}
    castTimes = {[403] = 1500, [585] = 1500, [8092] = 1500, [14914] = 3500}
    secret = {}
    resourcePowerTypes = {combo_points=4, holy_power=9, chi=12, soul_shard=7,
        runes=5, essence=19, arcane_charges=16}
    C_Spell = {GetSpellPowerCost=function(id)
        if id == 2098 then return {{type=resourcePowerTypes[resourceName], minCost=minimum,
            cost=5, requiredAuraID=costAura, hasRequiredAura=hasCostAura}} end
        return {}
    end}
    maxChargeGated, holdPoints, holdPctVal, holdPctType = {}, {}, {}, {}
    entries = classes.SHAMAN_F.enhancement.st
    proccedSpells, normalSpells, proccedRank, normalRank = {}, {}, {}, {}
    cooldownSpells, sunkSet, unavailableTier, formEntryBase, pinnedAlwaysShow, displacedPrimary = {}, {}, {}, {}, {}, {}
    b = {
        profile = {}, blacklist = {}, addedSpellIDs = {}, recommendedSpells = {},
        spellCount = 0, maxIcons = 4, effectiveBypassProcs = false,
        contextOrder = "simc", sinkCooldowns = true, inCombat = false, ctxPointCap = nil, now = 100,
    }
    SpellQueue._b = b
    finisher = {[2098] = true}
    pool = {8042, 403}
end
"""


def create_runtime(real_gates=False):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(toggle_attacks_lua('SpellDB'))
    lua.execute(buff_window_lua("BlizzardAPI"))
    lua.execute((ROOT / "Data" / "Forever" / "Rotations.lua").read_text(encoding="utf-8"))
    lua.execute((ROOT / "Data" / "SpellCategories.lua").read_text(encoding="utf-8"))
    db_source = (ROOT / "SpellDB.lua").read_text(encoding="utf-8")
    for name in ("GetForeverRearRequirement", "IsForeverRangedFiller",
                 "GetForeverTargetSetupPolicy"):
        start_db = db_source.index(f"function SpellDB.{name}(")
        end_db = db_source.index("\nend", start_db) + len("\nend")
        lua.execute(db_source[start_db:end_db])
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    start = source.index("function SpellQueue._IsTargetSetupOpener(")
    end = source.index("\n--- Largest icon count", start)
    tail_start = source.index("function SpellQueue._StageTail(")
    tail_end = source.index("\nend", tail_start) + len("\nend")
    wait_start = source.index("function SpellQueue._StageForeverWait(")
    wait_end = source.index("\nfunction SpellQueue._StageFinalize(", wait_start)
    helpers = "\n".join(extract(name, source) for name in (
        "ProcPriorityEnabled", "ClaimSpellID", "HeldByUserHold", "HasUserHold", "CompareOp", "ResourceGateHolds", "MissingMinimumResource",
        "IsBarGreyedOut", "IsRearAttackBlocked", "IsLiveAttackableTarget", "IsStackPayoffContext", "DotFloorExempt", "DotWontStart",
        "GateVerdict", "GatesConfirmed", "ProcGateBlocks", "SimcGateBlocks", "TieredSpenderType", "PointGateCap",
        "IsUnusableNonResource", "SimcPowerType", "ThresholdGateBlocks", "StackAtLeast", "StackHolds",
        "PlaceQueueSpell"
    ))
    helpers = """
        local gateCtx, tieredSpenderCache = {}, {}
        rankState = {}
        castOnlyBuffSeen = {}
        SpellQueue._noPointCost, SpellQueue._NO_POINT_COST_SECONDS = {}, 5
        GetTime = GetTime or function() return 0 end
        local lastCtx = {}
        pushbackDebug = lastCtx
        local EFFICIENCY_ATTACKS = {5019, 75, AUTO_ATTACK_SPELL}
        local DISCRETE_POWER = {[4]=true,[9]=true,[12]=true,[7]=true,
            [5]=true,[19]=true,[16]=true}
        PROC_CONTEXT_GATES = {dot=true,known=true,near=true,prev=true,stealth=true,
            targets=true,totem=true,unconfirmed=true}
    """ + helpers
    lua.execute(helpers + """
        SpellQueue.IsUnusableNonResource = IsUnusableNonResource
        SpellQueue._GateVerdict = GateVerdict
        SpellQueue._SimcGateBlocks = SimcGateBlocks
    """ + ("" if real_gates else """
        local realVerdict = GateVerdict
        GateVerdict = function(g, ctx)
            if g.t == "stack" then return stacks >= g.n end
            if g.t == "cd" then return false end
            return realVerdict(g, ctx)
        end
    """) + """
        SpellDB.IsPureSelfAura = function(id)
            return finisher[RotationImport.RankBase(id)] ~= true
        end
        SpellDB.IsTargetDot = function() return false end
        SpellDB.IsOffensiveSpell = function() return true end
        local reset = Reset
        Reset = function()
            reset()
            wipe(tieredSpenderCache)
            wipe(SpellQueue._noPointCost)
        end
        LONG_FIGHT_SECONDS = LONG_FIGHT_SECONDS or 20
        Upkeep = { DRAINING_POWER = {[1]=true, [6]=true} }
    """ + aura_clock_source(ROOT) + source[source.index("local spellbookProcState ="):source.index("\n--- Profile-distance rank")] \
        + source[start:end] \
        + source[source.index("local function PushbackRead("):source.index("--- Stage G - burst-ready cue")] \
        + forever_stages_body() + """
        function Build()
            CategorizeAndAssembleRotation(AddSpellbookProcs(pool, b), b)
            return b.recommendedSpells
        end
        local cachedRotationList
        local lastCtx, pickWindowsBuf = {}, {}
        BlizzardAPI.GetEffectiveOrdering = function() return b.contextOrder end
        RotationImport.HasRotation = function() return true end
        SpellQueue.FilterHealerTail = function(list) return list end
    """ + source[tail_start:tail_end] + """
        function BuildStage()
            cachedRotationList = pool
            SpellQueue._StageTail(b)
            return b.recommendedSpells
        end
    """ + source[wait_start:wait_end])
    power_start = source.index("function SpellQueue.PowerGateThreshold(")
    power_end = source.index("\nend", power_start) + len("\nend")
    lua.execute(source[power_start:power_end])
    close_start = source.index("function SpellQueue._TooClose(")
    lua.execute(source[close_start:source.index("\nend", close_start) + len("\nend")])
    far_start = source.index("SpellQueue._formAttacks = {}")
    lua.execute(source[far_start:source.index("\nend", far_start) + len("\nend")])
    return lua


def check_target_setup_openers():
    lua = create_runtime(real_gates=True)
    lua.execute("""
        now=100;combat=false;restricted=false;visible=true;targetGUID="Creature-A"
        auraList={};batchReads=0;indexReads=0;messages={};denyList=false
        function GetTime() return now end
        function UnitAffectingCombat() return combat end
        function UnitIsVisible() return visible end
        function UnitGUID() return targetGUID end
        function issecretvalue(value) return value==secret end
        function issecrettable(value) return value==secretList end
        function geterrorhandler()
            return function(message) messages[#messages+1]=message end
        end
        BlizzardAPI.AreAurasSecret=function() return restricted end
        C_UnitAuras={
            GetUnitAuras=function(unit,filter)
                assert(unit=="target" and filter=="HARMFUL")
                batchReads=batchReads+1
                if denyList then error("target aura access denied") end
                return auraList
            end,
            GetAuraDataByIndex=function()
                indexReads=indexReads+1
                error("must not fall back after a denied batch")
            end,
        }
        local oldLibStub=LibStub
        local libs={}
        LibStub=setmetatable({
            NewLibrary=function(_,name) libs[name]=libs[name] or {};return libs[name] end,
        }, {__call=function(_,name,...)
            if libs[name] then return libs[name] end
            if name=="JustAC-BlizzardAPI" then return BlizzardAPI end
            return oldLibStub(name,...)
        end})
    """)
    lua.execute((ROOT / "PrecombatEngine.lua").read_text(encoding="utf-8"))
    lua.execute("""
        P=LibStub("JustAC-PrecombatEngine")
        baseReady=BlizzardAPI.IsSpellReady
        function SetupOpener()
            Reset();P.ClearCache()
            now=100;combat=false;restricted=false;visible=true;targetGUID="Creature-A"
            auraList={};batchReads=0;indexReads=0;denyList=false;secretList=nil;messages={}
            BlizzardAPI.IsSpellReady=baseReady
            specKey="HUNTER_F"
            pool={1978,75,1130,2973,3044}
            entries={{id=1978},{id=75},{id=1130},{id=2973},{id=3044}}
            ranges[1978],ranges[75],ranges[1130],ranges[3044]=true,true,true,true
        end
        function BuildOpener(primary)
            b.addedSpellIDs={};b.recommendedSpells={};b.spellCount=0
            if primary then
                b.spellCount=1;b.recommendedSpells[1]=primary;b.addedSpellIDs[primary]=true
            end
            Build()
            b.spellCount=#b.recommendedSpells
            return b.recommendedSpells
        end
    """)
    setup, build = lua.globals().SetupOpener, lua.globals().BuildOpener
    setup()
    ranks = list(lua.globals().RotationImport.RankChain(1130).values())
    for rank in ranks:
        for size in (1, 4):
            setup()
            lua.execute(f"pool[3]={rank};b.maxIcons={size}")
            queue = list(build().values())
            assert queue[0] == rank and len(queue) == size, (rank, size, queue)
            assert lua.globals().b.targetSetupID == rank
            assert len(queue) == len(set(queue)), "promoted setup is not duplicated"
        for aura_rank in ranks:
            setup()
            lua.execute(f"pool[3]={rank};auraList={{{{spellId={aura_rank},sourceUnit='party1'}}}}")
            assert build()[1] != rank, "any caster's existing Mark satisfies the whole family"
            assert lua.globals().b.targetSetupID is None

    controls = (
        "b.inCombat=true;combat=true", "b.contextOrder='off'", "b.sinkCooldowns=false",
        "SpellQueue._rotationIsCustom=true", "forever=false",
        "targetExists=false", "hostile=false", "targetDead=true",
        "cooldown[1130]=true", "unusable[1130]=true", "starved[1130]=true",
        "locked[1130]=true", "blacklisted[1130]=true", "filtered[1130]=true",
        "holdPoints[1130]=5;points=0", "ranges[1130]=false", "ranges[1130]=nil",
        "BlizzardAPI.IsSpellReady=function(id) if id~=1130 then return baseReady(id) end end",
        "entries[3].gates={{t='known',id=999999}}",
        "visible=false", "restricted=true", "visible=secret", "restricted=secret",
        "auraList=secret", "auraList={{spellId=secret}}", "auraList={secret}",
        "auraList={{spellId=1130},{spellId=secret}}", "auraList={{}}",
        "auraList=nil", "denyList=true",
        "secretList=setmetatable({}, {__len=function() error('secret list length') end});auraList=secretList",
    )
    for control in controls:
        setup()
        lua.execute(control)
        build()
        assert lua.globals().b.targetSetupID is None, control
        if control == "denyList=true":
            assert len(lua.globals().messages) == 1 and lua.globals().indexReads == 0

    for size in (1, 4):
        setup()
        lua.execute(f"b.maxIcons={size}")
        queue = list(build(999).values())
        assert queue[0] == 1130 and len(queue) == size, "setup precedes a pre-filled lead slot"
        if size > 1:
            assert queue[1] == 999, "the previous lead shifts rather than disappearing"
    setup()
    lua.execute("b.contextOrder='ac';b.profile.orderProcsFirst=false")
    assert build()[1] == 1130, "target setup is not a proc promotion"
    setup()
    queue = list(build(1130).values())
    assert queue[0] == 1130 and queue.count(1130) == 1, "an existing setup lead stays deduplicated"

    setup()
    lua.execute("""
        FOREVER_TARGET_SETUP[900001]={auraIDs={900101,900102}}
        rankBases[900002]=900001
        specKey="WARLOCK_F";pool={1978,900002,3044}
        entries={{id=1978},{id=900001},{id=3044}}
        ranges[900001]=true;b.maxIcons=1
    """)
    assert build()[1] == 900002, "target setup is not coupled to Hunter, Mark or matching cast/aura IDs"
    lua.execute("auraList={{spellId=900102}};P.InvalidateTargetDebuffs()")
    assert build()[1] == 1978, "another registered aura family also suppresses its setup promotion"
    lua.execute("auraList={};P.InvalidateTargetDebuffs();b.inCombat=true;combat=true")
    assert build()[1] == 1978, "the generalized target-setup policy remains precombat-only"
    lua.execute("FOREVER_TARGET_SETUP[900001]=nil;rankBases[900002]=nil")

    for forever in (True, False):
        setup()
        lua.globals().forever = forever
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is False
        build()
        reads = lua.globals().batchReads
        assert reads == 1, "a build reuses the bounded complete snapshot"
        lua.execute("auraList={{spellId=1130}}")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is False
        lua.execute("P.InvalidateTargetDebuffs()")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is True
        lua.execute("auraList={};targetGUID='Creature-B'")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is False
        lua.execute("auraList={{spellId=1130}};now=now+0.21")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is True
        lua.execute("combat=true")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is None
        lua.execute("combat=false;auraList={}")
        assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is False

    source = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    start = source.index("function JustAC:OnUnitAura(")
    end = source.index("\nend", start) + len("\nend")
    lua.execute("JustAC={MarkQueueDirty=function() dirty=true end}")
    lua.execute('function GetPrecombatEngine() return LibStub("JustAC-PrecombatEngine", true) end; AURA_CACHE_FLAGS={auras=true}')
    lua.execute(source[start:end])
    setup()
    assert build()[1] == 1130
    lua.execute("auraList={{spellId=1130}};JustAC:OnUnitAura('UNIT_AURA','target',{})")
    assert lua.globals().dirty and build()[1] != 1130, "application invalidates the opener immediately"
    lua.execute("auraList={};JustAC:OnUnitAura('UNIT_AURA','target',{})")
    assert build()[1] == 1130, "confirmed removal restores target setup"
    lua.execute("""
        P.InvalidateTargetDebuffs()
        C_UnitAuras.GetUnitAuras=nil
        C_UnitAuras.GetAuraDataByIndex=function(_,index)
            indexReads=indexReads+1
            if index<=40 then return {spellId=999} end
        end
    """)
    assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is None, \
        "a capped index scan cannot establish absence"
    lua.execute("P.InvalidateTargetDebuffs();C_UnitAuras.GetAuraDataByIndex=function() end")
    assert lua.globals().P.GetTargetDebuffState(lua.table_from(ranks)) is False
    print("Target setup: independent class/cast/aura policy, all Mark ranks, aura safety, full queues and both clients passed")


def check_wide_only_sinks():
    lua = create_runtime()
    for setup, sunk, why in (
        ("", False, "without wide-only data the unlisted ability still fills the lead"),
        ("wideOnly[6343]=true", True, "a cleave/AoE-only ability sinks at single target"),
        ("wideOnly[6343]=true;b.simcCtx='cleave'", False, "in cleave context it is ranked normally"),
        ("wideOnly[6343]=true;b.contextOrder='off'", False, "exact ordering is preserved"),
        ("wideOnly[6343]=true;SpellQueue._rotationIsCustom=true", False, "custom lists are preserved"),
        ("wideOnly[6343]=true;pinnedAlwaysShow[6343]=true", False, "an Always Show pin is preserved"),
    ):
        lua.execute("""
            Reset()
            b.inCombat=true;b.leadMode='mylist';b.simcCtx='st'
            entries={{id=78}}
            pool={6343,78}
            cooldown[78]=true
        """ + setup)
        queue = lua.globals().Build()
        assert bool(lua.globals().sunkSet[6343]) == sunk, why
        if not sunk:
            assert queue[1] == 6343, (why, queue[1])
    print("Wide-only abilities: single-target sink, cleave, exact, custom and pinned passed")


def check_left_out():
    lua = create_runtime()
    for setup, shown, why in (
        ("", True, "without left-out data an unlisted ability still fills the queue"),
        ("leftOut={st={[1715]=true}}", False, "a left-out ability is not offered at all"),
        ("leftOut={aoe={[1715]=true}}", True, "left out only in another context: offered here"),
        ("leftOut={st={[1715]=true}};b.contextOrder='off'", True, "exact ordering is preserved"),
        ("leftOut={st={[1715]=true}};SpellQueue._rotationIsCustom=true", True, "custom lists are preserved"),
        ("leftOut={st={[1715]=true}};pinnedAlwaysShow[1715]=true", True, "an Always Show pin is preserved"),
    ):
        lua.execute("""
            Reset()
            b.inCombat=true;b.leadMode='mylist';b.simcCtx='st'
            entries={{id=78}}
            pool={1715,78}
            cooldown[78]=true
        """ + setup)
        queue = lua.globals().Build()
        ids = [queue[i] for i in range(1, 10) if queue[i] is not None]
        assert (1715 in ids) == shown, (why, ids)
    print("Left-out abilities: kept out, other context, exact, custom and pinned passed")


def check_closed_list():
    """A Forever list is closed: a ready class ability the tree names nowhere never fills in while
    the listed rotation waits. Weapon attacks stay; custom, exact order and pins keep it."""
    lua = create_runtime()
    for setup, shown, why in (
        ("", True, "without list data (retail) an unlisted ability still fills the queue"),
        ("named={[78]=true}", False, "an ability the tree names nowhere is not offered"),
        ("named={[78]=true,[1715]=true}", True, "named in some list: offered"),
        ("named={[78]=true};b.contextOrder='off'", True, "exact ordering is preserved"),
        ("named={[78]=true};SpellQueue._rotationIsCustom=true", True, "custom lists are preserved"),
        ("named={[78]=true};pinnedAlwaysShow[1715]=true", True, "an Always Show pin is preserved"),
    ):
        lua.execute("""
            Reset()
            b.inCombat=true;b.leadMode='mylist';b.simcCtx='st'
            entries={{id=78}}
            pool={1715,78}
            cooldown[78]=true
        """ + setup)
        queue = lua.globals().Build()
        ids = [queue[i] for i in range(1, 10) if queue[i] is not None]
        assert (1715 in ids) == shown, (why, ids)
    lua.execute("Reset(); named={}")
    g = lua.globals()
    check = g.SpellQueue._IsLeftOut
    b = g.b
    assert check(2764, 2764, b) is False, "Throw (a weapon attack) stays unlisted"
    assert check(6603, 6603, b) is False, "Attack stays unlisted"
    assert check(100, 100, b) is True, "Charge is the gap closer feature's, not the damage list's"
    lua.execute("named={[1715]=true}")
    assert check(7372, 1715, b) is False, "the pool entry's own rank keeps a named spell"
    print("Closed list: unnamed abilities kept out; weapons, exact, custom and pinned kept")


def check_trash_burst_wait():
    lua = create_runtime()
    for setup, should_wait in (
        ("", True),
        ("procs[1259799]=true", True),
        ("b.ctxEnemies=0", True),
        # Before the pull only a next-swing lead waits: the cooling-down opener leads itself.
        ("b.inCombat=false;b.ctxEnemies=0", "lead"),
        ("b.inCombat=false;targetExists=false;b.ctxEnemies=0", "lead"),
        ("b.inCombat=false;targetDead=true;b.ctxEnemies=0", "lead"),
        ("b.inCombat=false;b.ctxEnemies=3", "lead"),
        ("classification='elite'", False),
        ("b.inCombat=false;classification='elite'", False),
        ("b.ctxEnemies=3", False),
        ("SpellQueue._rotationIsCustom=true", False),
        ("pinnedAlwaysShow[1259799]=true", False),
        ("holdPoints[1259799]=0", False),
        ("b.profile.burstTriggers={SHAMAN_F={1259799}}", False),
    ):
        lua.execute("""
            Reset()
            classification='normal'
            function UnitClassification() return classification end
            BlizzardAPI.IsTargetBoss=function() return false end
            BlizzardAPI.PeekBaseCooldownSeconds=function(id)
                if id==1259799 then return 180 end
                return 0
            end
            b.inCombat=true;b.ctxEnemies=1;b.leadMode='mylist'
            entries={{id=403}}
            racial=1259799;pool={403,1259799}
            cooldown[403]=true
        """ + setup)
        queue = lua.globals().Build()
        lua.globals().b.spellCount = len(queue)
        lua.globals().SpellQueue._StageForeverWait(lua.globals().b)
        if should_wait == "lead":
            assert queue[1] == 403 and queue[2] == 1259799, setup
        elif should_wait:
            assert queue[1] == lua.globals().SpellQueue.WAIT_SENTINEL, setup
            assert queue[2] == 403 and queue[3] == 1259799, setup
        else:
            assert queue[1] == 1259799, setup
    print("Trash burst fallback: wait, proc veto, elites, packs and explicit overrides passed")


def check_positioning_openers():
    lua = create_runtime()
    setup = """
        specKey='WARLOCK_F'
        pool={1459,686,172}
        entries={{id=1459},{id=686},{id=172}}
        ranges[686],ranges[172]=false,false
        SpellDB.IsPureSelfAura=function(id) return id==1459 end
        C_Spell.IsSpellHarmful=function(id) return id==686 or id==172 end
    """
    cases = [
        ("", [686, 172, 1459]),
        ("b.maxIcons=1", [686]),
        ("ranges[686]=nil", [686, 172, 1459]),
        ("ranges[172]=true", [686, 172, 1459]),
        ("b.contextOrder='ac'", [686, 172, 1459]),
        ("cooldown[686]=true", [172, 1459, 686]),
        ("unusable[686]=true", [172, 1459, 686]),
        ("starved[686]=true", [172, 1459, 686]),
        ("locked[686]=true", [172, 1459, 686]),
        ("filtered[686]=true", [172, 1459]),
        ("blacklisted[686]=true", [172, 1459]),
        ("b.inCombat=true", [1459, 686, 172]),
        ("forever=false", [1459, 686, 172]),
        ("SpellQueue._rotationIsCustom=true", [1459, 686, 172]),
        ("b.contextOrder='off'", [1459, 686, 172]),
        ("targetExists=false", [1459, 686, 172]),
        ("hostile=false", [1459, 686, 172]),
        ("targetDead=true", [1459, 686, 172]),
        ("C_Spell.IsSpellHarmful=nil", [1459, 686, 172]),
        ("C_Spell.IsSpellHarmful=function() error('denied') end", [1459, 686, 172]),
        ("C_Spell.IsSpellHarmful=function() return secret end", [1459, 686, 172]),
        ("b.spellCount=1; b.recommendedSpells={999}", [999, 686, 172, 1459]),
        ("procs[1459]=true", [1459, 686, 172]),
    ]
    for extra, expected in cases:
        lua.execute("Reset(); " + setup + extra)
        queue = lua.globals().Build()
        actual = list(queue.values())
        assert actual == expected, (extra, actual, expected)
    print(f"Pre-pull positioning: {len(cases)} cases preserve attacks over self buffs, safety gates and explicit ordering")


def check_pet_pull():
    """An enemy fought alone with a pet out: an entry marked petPull (the warlock's Banes, which start
    slowly) opens instead of the biggest hardcast. In a group, without a pet, or with either unknown,
    the hardcast opens."""
    lua = create_runtime(real_gates=True)
    setup = """
        specKey='WARLOCK_F'
        pool={980,348,686}
        entries={{id=980,petPull=true},{id=348},{id=686}}
        castTimes[348],castTimes[686]=2000,3000
        damageEstimates[348],damageEstimates[686]=true,true
        hits[348],hits[686]=200,100
        ranges[980],ranges[348],ranges[686]=true,true,true
        SpellDB.IsPureSelfAura,SpellDB.IsDelayedPayoff=function() return false end,nil
        C_Spell.IsSpellHarmful=function() return true end
        classification,grouped,pet,petDead='elite',false,true,false
        function UnitClassification() return classification end
        function UnitIsDead(unit) assert(unit=='pet'); return petDead end
        BlizzardAPI.IsGrouped=function() return grouped end
        BlizzardAPI.HasActionablePet=function() return pet end
    """
    bane, hardcast = [980, 348, 686], [348, 980, 686]
    cases = [
        ("", bane, "the Bane opens, then the list's order"),
        ("classification='normal'", bane, "a regular enemy too"),
        ("targetExists=false", bane, "no target yet: the next pull's opener, unchanged by targeting"),
        ("classification=secret", bane, "the kind of enemy does not matter"),
        ("grouped=true", hardcast, "in a group"),
        ("grouped=nil", hardcast, "an unknown group state"),
        ("pet=false", hardcast, "no pet out"),
        ("petDead=true", hardcast, "a dead pet"),
        ("petDead=secret", hardcast, "an unreadable pet"),
        ("cooldown[980]=true", [348, 686, 980], "a Bane that cannot be pressed does not open"),
        ("entries[1].petPull=nil", hardcast, "only an entry the list marks"),
        ("b.inCombat=true", [980, 348, 686], "in combat the list's order"),
        ("b.inCombat=true; b.pullByOther=true; entries={entries[2],entries[1],entries[3]}", bane,
         "the pet's own pull still opens with it"),
        ("pool={348,603,980}; entries={{id=348},{id=603,petPull=true},{id=980,petPull=true}}; ranges[603]=true",
         [603, 348, 980], "of two marked the list's first"),
        ("forever=false; b.inCombat=true", [980, 348, 686], "Retail has no such rule"),
    ]
    for extra, expected, label in cases:
        lua.execute("Reset(); " + setup + extra)
        actual = list(lua.globals().Build().values())
        assert actual == expected, (label, actual, expected)
    # On an ordinary enemy the automatic hold keeps Bane of Doom and Amplify Curse back.
    held = """classification='normal'
        SpellDB.IsDelayedPayoff=function(id) return id==603 end
        SpellDB.IsTargetDot=function(id) return id==603 or id==980 end
        SpellDB.IsPureSelfAura=function(id) return id==18288 end
        BlizzardAPI.PeekBaseCooldownSeconds=function(id) return id==18288 and 180 or 0 end
        BlizzardAPI.IsTargetBoss=function() return false end"""
    # Amplify Curse, with the shipped entries of the trees that list it. As in the client: My List Leads holds back a
    # delegated entry, and a self buff is not harmful, so it gets no pull cue of its own.
    for tree in ("affliction", "destruction"):
        for extra, expected, label in (
            ("", 18288, "Amplify Curse goes before the Bane it raises"),
            ("b.inCombat=true; b.pullByOther=true", 18288, "on the pet's own pull too"),
            ("cooldown[18288]=true", 980, "on cooldown it does not hold the Bane back"),
            ("pool={686,348,980}", 980, "nor untalented"),
            ("pool={686,348,980,18288,603}", 603, "Bane of Doom is listed first and opens"),
            ("pool={686,348,980,18288,603}; " + held, 980, "a regular enemy: both are held, Bane of Agony opens"),
            ("pool={686,348,980,18288,603}; " + held + "; targetExists=false", 980,
             "no target yet: still held"),
        ):
            lua.execute("Reset(); " + setup + "b.leadMode='mylist'; pool={686,348,980,18288};"
                        "entries=classes.WARLOCK_F." + tree + ".st;"
                        "C_Spell.IsSpellHarmful=function(id) return id ~= 18288 end;" + extra)
            actual = list(lua.globals().Build().values())
            assert actual[0] == expected, (tree, label, actual)
    lookup = (ROOT / "RotationImport.lua").read_text(encoding="utf-8")
    assert "petPull = e.petPull" in lookup[lookup.index("local function BuildLookup("):], "the lookup keeps the mark"
    print(f"Pet pull: {len(cases)} cases passed")


def check_shard_finisher():
    """Drain Soul (a Soul Shard from the kill) finishes an enemy while few shards are carried, in
    every warlock tree's shipped list; with enough of them, or no shard to gain, it is left out."""
    lua = create_runtime(real_gates=True)
    setup = """
        specKey='WARLOCK_F'; b.inCombat=true; b.leadMode='mylist'
        pool={686,1120,172}
        castTimes[686]=3000
        ranges[686],ranges[1120],ranges[172]=true,true,true
        SpellDB.IsPureSelfAura=function() return false end
        SpellDB.IsChanneled=function(id) return id==1120 end
        RotationImport.IsBarredByKnown=function() return false end
        shards,low,boss,trivial,tapped=2,true,false,false,false
        SpellDB.CarriedCount=function(id) assert(id==6265); return shards end
        BlizzardAPI.IsUnitHealthBelow=function(unit, pct)
            if unit=='target' and pct==20 then return low end
            return false
        end
        BlizzardAPI.IsTargetBoss=function() return boss end
        function UnitIsTrivial() return trivial end
        function UnitIsTapDenied() return tapped end
    """
    cases = [
        ("", "lead", "few shards and a dying enemy"),
        ("shards=0", "lead", "none left"),
        ("shards=3", "out", "enough carried"),
        ("low=false", "wait", "a healthy enemy: behind the spells for now"),
        ("low=nil", "wait", "unreadable health is not low"),
        ("boss=true", "out", "a boss at low health still has a long fight left"),
        ("trivial=true", "out", "a trivial enemy gives none"),
        ("tapped=true", "out", "nor does someone else's"),
        ("trivial=secret; tapped=secret", "lead", "unreadable: a wrong guess costs one channel"),
        ("UnitIsTrivial=function() error('denied') end", "lead", "a refused read too"),
        ("shards=9; pinnedAlwaysShow[1120]=true", "wait", "an Always Show pin is the player's: shown, not promoted"),
        ("shards=9; SpellQueue._rotationIsCustom=true", "wait", "nor in a custom list"),
        ("pinnedAlwaysShow[1120]=true", "wait", "nor a pin with few"),
        ("cooldown[1120]=true", "wait", "not ready"),
    ]
    for tree in ("affliction", "demonology", "destruction"):
        for extra, want, label in cases:
            lua.execute("Reset(); " + setup
                        + "entries=classes.WARLOCK_F." + tree + ".st;" + extra)
            ids = list(lua.globals().Build().values())
            got = ("lead" if ids[0] == 1120 else "wait" if 1120 in ids else "out")
            assert got == want, (tree, label, ids)
    # A custom list keeps its order whatever is carried, on a healthy enemy and a dying one.
    for state in ("shards=0; low=false", "shards=0", "shards=9"):
        lua.execute("Reset(); " + setup + "entries=classes.WARLOCK_F.affliction.st; pool={1120,686,1949};"
                    "ranges[1949]=true; SpellQueue._rotationIsCustom=true;" + state)
        ids = list(lua.globals().Build().values())
        custom = custom if state != "shards=0; low=false" else ids
        assert ids == custom and ids.index(1120) < ids.index(1949), (state, ids)
    lookup = (ROOT / "RotationImport.lua").read_text(encoding="utf-8")
    assert "reagent = e.reagent" in lookup[lookup.index("local function BuildLookup("):], "the lookup keeps it"
    print(f"Soul Shard finisher: {len(cases)} cases on each of 3 trees passed")


def check_too_close():
    """An attack inside its own minimum range (Throw, Shoot Bow, hunter shots, Charge: 8 yards) is out
    of range because the enemy is near: walking in cannot bring it into reach, so it is no pull cue."""
    lua = create_runtime()
    rogue = """
        specKey='ROGUE_F'
        pool={1752,2764}
        entries={{id=1752}}
        starved[1752]=true
        ranges[1752],ranges[2764]=true,false
        SpellDB.IsPureSelfAura=function() return false end
        SpellDB.LandsAtTarget=function(id) return id==100 end
        C_Spell.IsSpellHarmful=function() return true end
        distance=3
        SpellDB.IsTooClose=function(id)
            return (id==2764 or id==1978 or id==100) and distance ~= nil and distance <= 8
        end
        SpellDB.IsTargetWithin=function(yards) return distance and distance <= yards end
    """
    hunter = rogue + "specKey='HUNTER_F'; pool={1978,1495}; entries={{id=1978},{id=1495}}; starved={};"
    warrior = rogue + """specKey='WARRIOR_F'; pool={772,100}; entries={{id=772},{id=100}};
        starved={}; ranges={[772]=true,[100]=false};"""
    cases = [
        (rogue, [1752, 2764], "before the pull, in melee and short of energy: the strike, not Throw"),
        (rogue + "distance=40", [2764, 1752], "beyond its reach Throw stays the cue to walk in"),
        (rogue + "distance=nil", [2764, 1752], "an unknown distance changes nothing"),
        (rogue + "b.inCombat=true", [1752, 2764], "in combat too"),
        (rogue + "b.inCombat=true; ranges[2764]=nil", [1752, 2764], "an unreadable range in melee"),
        (rogue + "b.inCombat=true; ranges[2764]=true", [1752, 2764],
         "moving with the enemy, both reach: melee swings go on, a throw only interrupts them"),
        (rogue + "b.inCombat=true; ranges[2764]=true; SpellQueue._rotationIsCustom=true", [2764, 1752],
         "a custom list keeps its order while the game allows the throw"),
        (rogue + "b.inCombat=true; ranges[2764]=nil; SpellQueue._rotationIsCustom=true", [2764, 1752],
         "a custom list keeps its order on an unreadable range"),
        (rogue + "b.inCombat=true; ranges[2764]=nil; starved={}; entries={{id=2764},{id=1752}}; forever=false",
         [2764, 1752], "retail keeps its order on an unreadable range"),
        (rogue + "b.inCombat=true; ranges[2764]=true; distance=7", [2764, 1752],
         "past melee reach, a throw the game allows is the press"),
        (rogue + "b.inCombat=true; ranges[2764]=true; distance=20", [2764, 1752], "a runner still gets Throw"),
        (rogue + "b.sinkCooldowns=false; b.contextOrder='off'", [1752, 2764], "exact order is unchanged"),
        (hunter + "ranges={[1978]=false,[1495]=true}", [1495, 1978], "a hunter's shot too close yields to melee"),
        (hunter + "ranges={[1978]=true,[1495]=true}", [1978, 1495], "a shot the game allows keeps its place"),
        (hunter + "ranges={[1978]=false,[1495]=false}; distance=40", [1978, 1495], "far away the shot stays the cue"),
        (warrior, [772, 100], "Charge inside its minimum range is not the pull"),
    ]
    for setup, expected, label in cases:
        lua.execute("Reset(); " + setup)
        actual = list(lua.globals().Build().values())
        assert actual == expected, (label, actual, expected)
    print(f"Inside the minimum range: {len(cases)} cases passed")


def check_buff_before_reach():
    """A melee cue still out of reach yields to a missing long self-buff the list ranks above it."""
    lua = create_runtime(real_gates=True)
    setup = """
        specKey='PALADIN_F'
        pool={20154,407778,6603}
        entries={{id=20154,gates={{t="buff",id=20154,dur=30,neg=true}}},{id=407778,gates={}}}
        ranges={[407778]=false}
        melee={[407778]=true,[1752]=true}
        SpellQueue._IsMeleeReach=function(id) return melee[id] == true end
        SpellDB.LandsAtTarget=function(id) return id==100 end
        SpellDB.IsPureSelfAura=function(id) return id==20154 end
        IsSpenderSpell=function(id) return id==20154 end
        C_Spell.IsSpellHarmful=function(id) return id~=20154 and id~=6603 end
    """
    seal, strike, attack = 20154, 407778, 6603
    cases = [
        ("", [seal, strike, attack], "the seal goes up on the way in"),
        ("ranges[407778]=true", [strike, seal, attack], "in reach, the attack keeps the front"),
        ("ranges[407778]=nil", [strike, seal, attack], "an unknown range keeps the front"),
        ("melee={}", [strike, seal, attack], "a ranged attack out of range stays the cue"),
        ("cooldown[20154]=true", [strike, attack, seal], "a buff that cannot be pressed yields"),
        ("starved[20154]=true", [strike, attack, seal], "a buff that cannot be paid for yields"),
        ("entries[1].gates[1].dur=10", [strike, seal, attack], "a short rotation buff is not upkeep"),
        ("entries={entries[2],entries[1]}", [strike, seal, attack], "a buff the list ranks lower yields"),
        ("pool={20154,407778,1752,100}; entries[3]={id=1752}; entries[4]={id=100}; "
         "ranges[1752]=false; ranges[100]=true", [100, seal, strike, 1752],
         "Charge still leads; every melee cue goes behind the buff in list order"),
        ("pool={407778,2764}; entries={{id=407778},{id=2764}}; ranges[2764]=true", [strike, 2764],
         "with no buff to press a thrown weapon does not pass the melee cue"),
        ("SpellQueue._rotationIsCustom=true; b.inCombat=false", [seal, attack, strike], "a custom list is unchanged"),
        ("forever=false", [seal, attack, strike], "retail is unchanged"),
        ("b.inCombat=true", [seal, attack, strike], "in combat the list order is unchanged"),
    ]
    for extra, expected, label in cases:
        lua.execute("Reset(); " + setup + extra)
        actual = list(lua.globals().Build().values())
        assert actual == expected, (label, actual, expected)
    print(f"Buff before an out-of-reach melee cue: {len(cases)} cases passed")


def check_charge_before_ranged_pull():
    lua = create_runtime()
    setup = """
        specKey='WARRIOR_F'
        pool={772,7918,100}
        entries={{id=772},{id=7918},{id=100}}
        ranges[772],ranges[7918],ranges[100]=false,true,true
        castTimes[7918]=1000
        damageEstimates[7918]=40
        SpellDB.IsPureSelfAura=function() return false end
        SpellDB.LandsAtTarget=function(id) return id==100 end
        C_Spell.IsSpellHarmful=function() return true end
    """
    cases = [
        ("", [100, 7918, 772], "Charge leads a ranged pull that would leave it unusable"),
        ("pool={772,7918}; entries={{id=772},{id=7918}}", [7918, 772], "without Charge the shot still opens"),
        ("ranges[100]=false", [7918, 772, 100], "out of range Charge does not lead the pull"),
        ("ranges[100]=nil", [100, 7918, 772], "unknown range keeps Charge first"),
        ("unusable[100]=true", [7918, 772, 100], "unusable Charge (in combat) never leads"),
        ("cooldown[100]=true", [7918, 772, 100], "Charge on cooldown never leads"),
        ("b.inCombat=true; ranges[772]=true", [772, 7918, 100], "in combat the list order is kept"),
        ("named={[772]=true,[7918]=true}", [7918, 772],
         "a closed list leaves Charge to the gap closer feature"),
    ]
    for extra, expected, label in cases:
        lua.execute("Reset(); " + setup + extra)
        actual = list(lua.globals().Build().values())
        assert actual == expected, (label, actual, expected)
    print(f"Charge before ranged pull: {len(cases)} cases passed")


def check_queue_fast_paths():
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        rankSortIdx={}
        function wipe(t) for k in pairs(t) do t[k]=nil end end
        sortCalls=0
        local sort=table.sort
        table.sort=function(...) sortCalls=sortCalls+1;return sort(...) end
    """)
    start = source.index("local sortRanks\n")
    end = source.index("\n--- Categorize rotation spells", start)
    lua.execute(source[start:end] + """
        local q={99}
        assert(AppendRankedBucket({1,2},{2,1},2,q,1,1)==1 and q[1]==99)
        assert(AppendRankedBucket({},{},0,q,1,4)==1)
        assert(AppendRankedBucket({42},{9},1,q,1,4)==2 and q[2]==42)
        assert(sortCalls==0, 'full, empty and singleton buckets must not sort')
        q={}
        assert(AppendRankedBucket({10,11,12},{2,1,1},3,q,0,2)==2)
        assert(q[1]==11 and q[2]==12 and sortCalls==1, 'stable ties and cap')
    """)
    for client in (True, False):
        for value in (True, False, None):
            lua = create_runtime()
            lua.globals().testClient = client
            lua.globals().dotValue = value
            lua.execute("""
                Reset()
                forever=testClient
                b.inCombat=true
                entries={{id=403},{id=8042}}
                dotReads=0
                DotTracker={IsDotActiveOnCurrentTarget=function()
                    dotReads=dotReads+1;return dotValue
                end}
                Build()
                assert(dotReads==2, 'at most one lazy DoT read per spell')
                b.addedSpellIDs={};b.recommendedSpells={};b.spellCount=0
                dotValue=false
                Build()
                assert(dotReads==4, 'memo must be cleared between categorization passes')
                b.addedSpellIDs={};b.recommendedSpells={};b.spellCount=0
                procs={[403]=true,[8042]=true}
                Build()
                assert(dotReads==4, 'proc promotion must not introduce DoT reads')
            """)
    lua = create_runtime()
    start = source.index("function SpellQueue._IsForeverOpener(")
    end = source.index("\n--- Largest icon count", start)
    lua.execute("""
        Reset();holdReads=0
        function HasUserHold() holdReads=holdReads+1;return false end
        function HeldByUserHold() return false end
    """ + source[start:end] + """
        CategorizeAndAssembleRotation(pool,b)
        assert(holdReads==2, 'one hold-setting lookup per admitted spell')
    """)
    print("Queue fast paths: skipped sorts, stable ties and fresh tri-state DoT reads passed")


def check_spellbook_proc_pipeline():
    cases = [
        ("", [2098, 1752]),
        ("b.profile.orderProcsFirst=false", [1752, 2098]),
        ("b.bypassProcs=true", [1752, 2098]),
        ("b.profile.defensives={spellSettings={[2098]={procPriority=false}}}", [1752, 2098]),
        ("b.profile.defensives={spellSettings={[11299]={procPriority=false}}}", [1752, 2098]),
        ("entries[2].gates={{t='targets',op='>=',n=3}}", [1752, 2098]),
        ("entries[2].gates={{t='stack',id=1,op='>=',n=5}}", [2098, 1752]),
        ("entries[2].gates={{t='buff',id=5171,neg=true,dur=5}};buffs[5171]=true;forever=true",
         [1752, 2098]),
        ("holdPoints[2098]=6; points=2", [1752, 2098]),
        ("locked[2098]=true", [1752, 2098]),
        ("points=0", [1752, 2098]),
        ("cooldown[2098]=true", [1752, 2098]),
        ("pool={1752}", [2098, 1752]),
        ("pool={1752};cooldown[2098]=true", [1752]),
        ("pool={1752};starved[2098]=true", [1752]),
        ("pool={1752};unusable[2098]=true", [1752]),
        ("pool={1752};ranges[2098]=false;b.sinkCooldowns=false", [1752]),
        ("pool={1752};entries[2].gates={{t='targets',op='>=',n=3}}", [1752]),
        ("SpellQueue._rotationIsCustom=true;b.contextOrder='off';b.profile.orderProcsFirst=false",
         [1752, 2098]),
    ]
    for client in (True, False):
        for extra, expected in cases:
            lua = create_runtime()
            lua.globals().client = client
            lua.execute("""
                Reset();forever=client;specKey='ROGUE_F';b.inCombat=true;points=5
                b.effectiveBypassProcs=false
                entries={{id=1752},{id=2098}}
                pool={1752,2098}
                BlizzardAPI.GetEngagedEnemyCount=function() return 1 end
                ActionBarScanner={
                    GetSpellbookProccedSpells=function() return {2098} end,
                    GetSpellHotkey=function() return '1' end,
                }
            """ + extra)
            # StageTail computes this from the master/profile switches.
            lua.execute("b.effectiveBypassProcs=b.bypassProcs or b.profile.orderProcsFirst==false")
            actual = list(lua.globals().Build().values())
            assert actual == expected, (client, extra, actual, expected)

    lua = create_runtime()
    lua.execute("""
        Reset();b.inCombat=true;b.ctxEnemies=1
        classification='normal'
        function UnitClassification() return classification end
        BlizzardAPI.IsTargetBoss=function() return false end
        BlizzardAPI.PeekBaseCooldownSeconds=function(id) return 180 end
        racial=1259799;pool={403,1259799};entries={{id=403},{id=1259799}}
        ActionBarScanner={
            GetSpellbookProccedSpells=function() return {1259799} end,
            GetSpellHotkey=function() return '1' end,
        }
    """)
    assert list(lua.globals().Build().values()) == [403, 1259799]
    assert lua.globals().b.automaticBurstHeld
    print(f"Spellbook proc pipeline: {len(cases) * 2} cross-client cases and automatic burst hold passed")


def check_shared_proc_stage():
    cases = [
        ("", [11299, 1752]),
        ("b.profile.orderProcsFirst=false", [1752, 11299]),
        ("b.bypassProcs=true", [1752, 11299]),
        ("b.profile.defensives={spellSettings={[2098]={procPriority=false}}}", [1752, 11299]),
        ("b.profile.defensives={spellSettings={[11299]={procPriority=false}}}", [1752, 11299]),
        ("entries[2].gates={{t='targets',op='>=',n=3}}", [1752, 11299]),
        ("pool=nil", [11299]),
        ("pool=nil;cooldown[2098]=true", []),
    ]
    for client in (True, False):
        for extra, expected in cases:
            lua = create_runtime()
            lua.globals().client = client
            lua.execute("""
                Reset();forever=client;specKey='ROGUE_F';b.inCombat=true;points=5
                entries={{id=1752},{id=2098}}
                pool={1752,2098}
                BlizzardAPI.GetDisplaySpellID=function(id)
                    if RotationImport.RankBase(id)==2098 then return 11299 end
                    return id
                end
                BlizzardAPI.GetEngagedEnemyCount=function() return 1 end
                ActionBarScanner={
                    GetSpellbookProccedSpells=function() return {2098,11299} end,
                    GetSpellHotkey=function() return '1' end,
                }
            """ + extra)
            actual = list(lua.globals().BuildStage().values())
            assert actual == expected, (client, extra, actual, expected)
            assert lua.globals().b.spellCount == len(actual)
    print(f"Shared tail stage: {len(cases) * 2} cross-client rank, settings and absent-rotation cases passed")


def check_priest_wand_fallback():
    lua = create_runtime(real_gates=True)
    for tree in ("shadow", "discipline", "holy"):
        for setup, expected, description in (
            ("", 585, "ready Smite precedes Shoot while Pain is active"),
            ("cooldown[585]=true", 5019, "Shoot remains a fallback when Smite is unavailable"),
            ("pool={5019,585,589};b.contextOrder='off'", 5019, "explicit order is preserved"),
        ):
            lua.execute(f"""
                Reset();specKey='PRIEST_F';entries=classes.PRIEST_F.{tree}.st
                pool={{589,585,5019}};b.inCombat=true;b.leadMode='mylist'
                DotTracker={{IsDotActiveOnCurrentTarget=function(id) return id==589 end}}
                {setup}
                Build()
            """)
            actual = lua.globals().b.recommendedSpells[1]
            assert actual == expected, (tree, description, actual, expected)
    lua.execute("""
        Reset();specKey='PRIEST_F';entries=classes.PRIEST_F.shadow.st
        pool={5019,585,8092};b.inCombat=true;b.leadMode='mylist'
        Build()
        assert(b.recommendedSpells[1]==8092, 'Shadow abilities retain priority over leveling Smite')
    """)
    print("Priest wand fallback: ready Smite, unavailable fallback, Shadow priority and explicit order passed")


def check_next_swing_priority():
    lua = create_runtime()
    cooldown = (ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8")
    start = cooldown.index("local function IsAttackChecked(")
    end = cooldown.index("\nlocal damageBaseline,", start)
    lua.execute("local IsSecretValue=BlizzardAPI.IsSecretValue\n" + cooldown[start:end])
    lua.execute("""
        errors=0
        function geterrorhandler() return function() errors=errors+1 end end
        function SetupHunter()
            Reset();specKey='HUNTER_F';b.inCombat=true;b.leadMode='mylist'
            entries=classes.HUNTER_F.beast_mastery.st
            pool={1978,75,1130,2973,3044}
            ranges={[1978]=true,[75]=true,[1130]=true,[3044]=true}
            queued, running = {}, {[75]=2}
            C_Spell.IsCurrentSpell=function(id) return queued[id] end
            swingFar=false
            SpellQueue._SwingFarOff=function() return swingFar end
            meleeReach={}
            SpellQueue._IsMeleeReach=function(id) return meleeReach[id] == true end
            C_Spell.IsAutoRepeatSpell=function(id) return running[id]==2 end
            DotTracker={IsDotActiveOnCurrentTarget=function(id) return id==1978 or id==1130 end}
        end
        function HunterLead()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            b.foreverWaiting = nil
            wipe(sunkSet);wipe(unavailableTier)
            Build()
            b.spellCount=#b.recommendedSpells
            SpellQueue._StageForeverWait(b)
            return b.recommendedSpells[1]
        end
    """)
    for setup, expected, why in (
        ("", 3044, "ready Arcane Shot leads while next-swing reach is unknown"),
        ("ranges[2973]=false", 3044, "ready Arcane Shot leads outside melee"),
        ("procs[2973]=true", 3044, "a proc does not bypass unknown melee reach"),
        # In melee the shots sit inside their minimum range and read out of range.
        ("ranges[2973]=true;ranges[3044]=false", 2973, "confirmed melee admits Raptor Strike"),
        ("ranges[2973]=true", 3044, "a ranged tree keeps a castable shot ahead of melee"),
        ("ranges[2973]=true;queued[2973]=true", 3044, "queued Raptor Strike yields to an actionable shot"),
        ("ranges[2973]=true;queued[2973]=true;procs[2973]=true", 3044,
         "a proc cannot re-promote an already queued next-swing ability"),
        ("ranges[2973]=true;queued[2973]=true;pool={2973,1495};ranges[1495]=true", 1495,
         "queued Raptor Strike yields to usable melee abilities too"),
        ("pool={2973};ranges[2973]=true;queued[2973]=true", 2973,
         "a queued next-swing attack alone holds slot 1 with its swing timer, not WAIT"),
        ("pool={2973};ranges[2973]=true;queued[2973]=false", 2973,
         "the native queue clearing immediately restores the next-swing suggestion"),
        ("pool={2973,1495};ranges[2973]=true;ranges[1495]=true", 2973,
         "a ready next-swing attack keeps its rank"),
        ("pool={2973};ranges[2973]=false;b.landingMelee=true;meleeReach[2973]=true", 2973,
         "a charge in flight: the melee attack ranks for arrival instead of waiting"),
        ("pool={1495};ranges[1495]=false;unusable[1495]=true;b.landingMelee=true;meleeReach[1495]=true", 1495,
         "a charge in flight: a not-yet-usable melee lead keeps slot 1 with its tint, not WAIT"),
        ("pool={1495};ranges[1495]=true;unusable[1495]=true;b.landingMelee=false", -999999999,
         "landed, nothing usable: WAIT as before"),
        ("pool={2973};ranges[2973]=false;unusable[2973]=true;b.landingMelee=true;meleeReach[2973]=true", 2973,
         "a charge in flight: even a next-swing lead keeps slot 1 (the swing starts on arrival)"),
        ("pool={2973};ranges[2973]=false;b.landingMelee=false;meleeReach[2973]=true", -999999999,
         "no charge in flight: out of reach still waits"),
        ("pool={3044,2973};ranges[3044]=false;ranges[2973]=false;b.landingMelee=true;meleeReach[2973]=true",
         2973, "a ranged spell keeps its own out-of-range reading during the charge"),
        ("pool={2973,1495};ranges[2973]=true;ranges[1495]=true;b.ctxDying=true;swingFar=true", 1495,
         "dying target, swing more than a GCD away: the instant finishes first"),
        ("pool={2973,1495};ranges[2973]=true;ranges[1495]=true;b.ctxDying=true;swingFar=false", 2973,
         "dying target, swing close: the next-swing attack keeps its rank"),
        ("pool={2973,1495};ranges[2973]=true;ranges[1495]=true;b.ctxDying=false;swingFar=true", 2973,
         "a healthy target keeps the next-swing attack"),
        ("pool={2973,1495};entries={{id=2973},{id=1495}};ranges[2973]=true;ranges[1495]=true;"
         "b.ctxDying=true;swingFar=true;SpellQueue._rotationIsCustom=true", 1495,
         "a custom list too: a swing that lands after the kill sinks"),
        ("pool={2973,1495};entries={{id=2973},{id=1495}};ranges[2973]=true;ranges[1495]=true;"
         "b.ctxDying=true;swingFar=true;SpellQueue._rotationIsCustom=true;b.contextOrder='off'", 2973,
         "Order Exact keeps a custom list literal"),
        ("pool={2973};ranges[2973]=false", -999999999, "in combat an out-of-reach melee lead waits"),
        ("b.inCombat=false;pool={2973};ranges[2973]=false", -999999999,
         "before the pull an out-of-reach next-swing lead waits"),
        ("b.inCombat=false;pool={2973};ranges[2973]=nil", -999999999,
         "before the pull a next-swing lead of unknown reach waits"),
        ("b.inCombat=false;pool={3044};ranges[3044]=false", 3044,
         "before the pull an out-of-reach opener leads with its range tint, not WAIT"),
        ("pool={3044};ranges[3044]=false;b.ctxOutOfMelee=true;cachedGapCloserEngine={InFlight=function() return true end}",
         3044, "a gap closer in flight shows the next ability, not WAIT"),
        ("pool={2973};ranges[2973]=false;b.ctxOutOfMelee=true;cachedGapCloserEngine={InFlight=function() return true end}",
         -999999999, "a next-swing lead still waits while the gap closer is in flight"),
        ("pool={3044};ranges[3044]=false;b.ctxOutOfMelee=false;cachedGapCloserEngine={InFlight=function() return true end}",
         -999999999, "once in melee the flight window no longer lifts WAIT"),
        ("pool={3044};ranges[3044]=false;b.ctxOutOfMelee=true;cachedGapCloserEngine={InFlight=function() return false end}",
         -999999999, "out of melee without a gap closer in flight still waits"),
        ("b.inCombat=false;pool={3044};ranges[3044]=nil", 3044,
         "before the pull an opener of unknown reach leads, not WAIT"),
        ("pool={2973,3044};entries={{id=2973},{id=3044}};SpellQueue._rotationIsCustom=true", 3044,
         "a custom list too: a next-swing attack with melee unconfirmed sinks"),
        ("pool={2973,3044};entries={{id=2973},{id=3044}};ranges[2973]=true;SpellQueue._rotationIsCustom=true",
         2973, "custom ordering is preserved once it can land"),
        ("pool={2973,3044};entries={{id=2973},{id=3044}};b.contextOrder='off'", 2973,
         "exact ordering is preserved"),
        ("pool={2973,3044};entries={{id=2973},{id=3044}};b.sinkCooldowns=false", 2973,
         "unavailable-last opt-out is preserved"),
        ("pool={2973,3044};entries={{id=2973},{id=3044}};forever=false", 2973,
         "Retail gains no next-swing policy"),
    ):
        lua.execute("SetupHunter(); " + setup)
        actual = lua.globals().HunterLead()
        assert actual == expected, (why, actual, expected)
    for spell in (78, 845, 6807, 14260):
        lua.execute(f"SetupHunter();pool={{{spell},3044}};entries={{{{id={spell}}},{{id=3044}}}}")
        assert lua.globals().HunterLead() == 3044, ("shared next-swing melee admission", spell)
    # A queued next-swing attack is never displaced by another one (Cleave queued, Heroic Strike
    # ready): pressing the second would only swap it for the first.
    lua.execute("SetupHunter();pool={845,78};entries={{id=845},{id=78}};"
                "ranges[845],ranges[78]=true,true;queued[845]=true")
    assert lua.globals().HunterLead() == 845, "the queued Cleave keeps its swing"
    assert 78 not in list(lua.eval("b.recommendedSpells").values())[:1], "Heroic Strike does not lead over it"
    lua.execute("SetupHunter();pool={845,78};entries={{id=845},{id=78}};ranges[845],ranges[78]=true,true")
    assert lua.globals().HunterLead() == 845, "with nothing queued the list's order stands"
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    for name in ("_ClearSituationMemory", "OnTargetChanged"):
        start = source.index(f"function SpellQueue.{name}(")
        lua.execute(source[start:source.index("\nend", start) + len("\nend")])
    # With the queue hidden out of combat no build runs there, so this reset is the only one:
    # it clears what an out-of-combat build would (the fight clocks, the weapon comparison's
    # memory).
    lua.execute("""
        targetFightStartedAt, combatStartedAt = 5, 5
        local resets, real = 0, SpellQueue._ResetWeaponPhase
        SpellQueue._ResetWeaponPhase = function() resets = resets + 1; return real() end
        SpellQueue._ClearSituationMemory()
        SpellQueue._ResetWeaponPhase = real
        assert(targetFightStartedAt == nil and combatStartedAt == nil, 'the fight clocks restart')
        assert(resets == 1, 'the weapon comparison forgets the last fight')
    """)
    lua.execute("""
        BlizzardAPI.IsSpellAvailable=function(id) return id==75 end
        BlizzardAPI.GetCachedSpellInfo=function() return shotInfo end
        BlizzardAPI.GetMeleeActivityTime=function() return activityAt end
        SpellDB.IsTargetWithin=function(yards)
            if yards==5 then return meleeRead end
            return outerRead
        end
        function SetupHint()
            SetupHunter()
            shotInfo={minRange=8,maxRange=35}
            meleeRead,outerRead=nil,nil
        end
        function LoseShootingRange()
            ranges[75],ranges[1978],ranges[3044]=false,false,false
            b.now=b.now+0.1
        end
    """)
    for setup, hint, expected, why in (
        ("", True, 2973, "a shooting-range loss cues the ready next swing"),
        ("queued[2973]=true", True, 2973, "a pending swing holds slot 1 with its swing timer"),
        ("cooldown[2973]=true", True, -999999999, "a positioning hint does not bypass cooldown"),
        ("starved[2973]=true", True, -999999999, "a positioning hint does not bypass resources"),
        ("unusable[2973]=true", True, -999999999, "a positioning hint does not bypass cast conditions"),
        ("ranges[2973]=false", True, -999999999, "the ability's confirmed rejection wins"),
        ("meleeRead=false", False, -999999999, "confirmed non-melee reach clears the hint"),
        ("outerRead=false", False, -999999999, "confirmed beyond-maximum range clears the hint"),
        ("ranges[75]=nil", False, -999999999, "unknown shooting range clears the hint"),
        ("ranges[75]=secret", False, -999999999, "secret shooting range clears the hint"),
        ("shotInfo.minRange=0", False, -999999999, "a zero-minimum weapon cannot imply approach"),
        ("shotInfo.minRange=secret", False, -999999999, "secret endpoints cannot support the hint"),
        ("shotInfo.maxRange=nil", False, -999999999, "unknown maximum cannot support the hint"),
        ("SpellQueue.OnTargetChanged()", False, -999999999, "a new target needs a new transition"),
        ("SpellQueue._ClearSituationMemory()", False, -999999999, "combat reset clears history"),
        ("b.now=103.01", False, -999999999, "a stale positive does not create a transition"),
        ("SpellQueue._rotationIsCustom=true", True, 2973, "a custom list reads the hint too: its melee sink needs it"),
        ("b.contextOrder='off'", False, None, "exact ordering does not use the hint"),
        ("b.sinkCooldowns=false", False, None, "unavailable-last opt-out does not use the hint"),
        ("forever=false", False, None, "Retail does not use the hint"),
        ("targetDead=true", False, None, "dead targets clear history"),
        ("hostile=false", False, None, "friendly targets clear history"),
        ("targetExists=false", False, None, "target loss clears history"),
        ("b.inCombat=false", False, None, "out-of-combat builds clear history"),
    ):
        lua.execute("SetupHint();HunterLead();LoseShootingRange();" + setup)
        actual = lua.globals().HunterLead()
        assert lua.globals().b.nearMeleeHint == hint, (why, "hint")
        if expected is not None:
            assert actual == expected, (why, actual, expected)
    lua.execute("""
        SetupHint();HunterLead();LoseShootingRange()
        assert(HunterLead()==2973)
        for cycle=1,3 do
            queued[2973]=true
            assert(HunterLead()==2973)
            queued[2973]=false;cooldown[2973]=true
            for seconds=1,6 do
                b.now=b.now+1
                assert(HunterLead()==SpellQueue.WAIT_SENTINEL)
            end
            cooldown[2973]=false
            assert(HunterLead()==2973,
                'continuous close-range hints must survive cooldown and restore the next swing')
        end
    """)
    lua.execute("""
        SetupHint();LoseShootingRange();HunterLead()
        assert(not b.nearMeleeHint, 'starting out of shooting range is not a transition')
        outerRead=true;HunterLead()
        assert(b.nearMeleeHint, 'a compatible current range bracket supports a near cue')
        SetupHint();HunterLead();LoseShootingRange()
        assert(HunterLead()==2973)
        b.now=103.1;assert(HunterLead()==2973, 'observations include their three-second boundary')
        b.now=103.11;assert(HunterLead()==2973, 'fresh consistent readings renew the hint')
        b.now=106.12;HunterLead()
        assert(not b.nearMeleeHint, 'a stale observation gap expires the hint')
        b.now=106.13;HunterLead()
        assert(not b.nearMeleeHint, 'negative readings alone cannot restart an expired episode')
        SetupHint();HunterLead();LoseShootingRange();HunterLead()
        ranges[75]=nil;HunterLead();ranges[75]=false;HunterLead()
        assert(not b.nearMeleeHint, 'unknown range interrupts continuity instead of rearming')
        SetupHint();HunterLead();LoseShootingRange();HunterLead()
        ranges[75],ranges[3044]=true,true
        assert(HunterLead()==3044 and not b.nearMeleeHint, 'restored shooting range clears the hint')
        assert(ranges[2973]==nil, 'the hint does not fabricate an ability-range verdict')
    """)
    for setup, hint, expected, why in (
        ("", True, 2973, "fresh melee activity arms a melee-start pull without a shooting transition"),
        ("queued[2973]=true", True, 2973, "a pending next swing holds slot 1 with its swing timer"),
        ("cooldown[2973]=true", True, -999999999, "activity cannot bypass cooldown"),
        ("starved[2973]=true", True, -999999999, "activity cannot bypass resources"),
        ("unusable[2973]=true", True, -999999999, "activity cannot bypass usability"),
        ("activityAt=b.now-3", True, 2973, "activity includes the freshness boundary"),
        ("activityAt=b.now-3.01", False, -999999999, "stale activity cannot arm the cue"),
        ("activityAt=b.now+0.01", False, -999999999, "future activity cannot arm the cue"),
        ("activityAt=secret", False, -999999999, "secret activity remains unknown"),
        ("meleeRead=false", False, -999999999, "confirmed non-melee beats recent activity"),
        ("outerRead=false", False, -999999999, "confirmed beyond-maximum beats recent activity"),
        ("ranges[75]=true", False, None, "restored shooting range beats recent activity"),
        ("ranges[75]=nil", True, 2973, "activity does not require readable shooting range"),
        ("BlizzardAPI.IsSpellAvailable=function() return false end", True, 2973,
         "melee classes without a ranged weapon can use activity"),
        ("SpellQueue._rotationIsCustom=true", True, 2973, "a custom list reads activity too"),
        ("b.contextOrder='off'", False, None, "exact ordering does not use activity"),
        ("b.sinkCooldowns=false", False, None, "unavailable-last opt-out does not use activity"),
        ("forever=false", False, None, "Retail does not use activity"),
        ("targetDead=true", False, None, "dead targets do not use activity"),
        ("hostile=false", False, None, "friendly targets do not use activity"),
        ("targetExists=false", False, None, "target loss does not use activity"),
        ("b.inCombat=false", False, None, "out-of-combat ordering does not use activity"),
    ):
        lua.execute("BlizzardAPI.IsSpellAvailable=function(id) return id==75 end;"
                    "SetupHint();LoseShootingRange();activityAt=b.now;" + setup)
        actual = lua.globals().HunterLead()
        assert lua.globals().b.nearMeleeHint == hint, (why, "activity hint")
        if expected is not None:
            assert actual == expected, (why, actual, expected)
    lua.execute("""
        BlizzardAPI.IsSpellAvailable=function(id) return id==75 end
        SetupHint();LoseShootingRange();activityAt=b.now
        queueProbeEnabled=true;queueProbeEntries={}
        assert(HunterLead()==2973 and SpellQueue._nearMeleeState.source=='melee-activity')
        local probe=queueProbeEntries[2973]
        assert(probe and probe:find('bucket=normal',1,true)
            and probe:find('usable=true',1,true) and probe:find('notEnough=false',1,true)
            and probe:find('meleeUnconfirmed=false',1,true)
            and probe:find('nearMeleeHint=true',1,true),
            'ready melee activity must be visible in the queue decision reason')
        queueProbeEnabled=false
        assert(SpellQueue._nearMeleeState.hintAt==nil, 'activity must not seed a persistent range-loss episode')
        b.now=b.now+3.01
        assert(HunterLead()==SpellQueue.WAIT_SENTINEL and not b.nearMeleeHint)
        b.now=b.now+0.01
        assert(HunterLead()==SpellQueue.WAIT_SENTINEL, 'negative range alone cannot renew expired activity')
        activityAt=b.now
        assert(HunterLead()==2973)
        for cycle=1,3 do
            queued[2973]=true
            assert(HunterLead()==2973)
            queued[2973]=false;cooldown[2973]=true
            for seconds=1,6 do
                b.now=b.now+1;activityAt=b.now
                assert(HunterLead()==SpellQueue.WAIT_SENTINEL)
            end
            cooldown[2973]=false
            assert(HunterLead()==2973, 'fresh melee swings restore a ready next swing after each cooldown')
        end
        assert(ranges[2973]==nil, 'activity never fabricates actual range')
    """)
    for spell in (78, 845, 6807, 14260):
        lua.execute(f"SetupHint();LoseShootingRange();activityAt=b.now;pool={{{spell},3044}};"
                    f"entries={{{{id={spell}}},{{id=3044}}}}")
        assert lua.globals().HunterLead() == spell, ("shared melee activity ordering", spell)
    lua.execute("""
        local oldStub=LibStub
        LibStub=setmetatable({NewLibrary=function() return {} end},
            {__call=function(_,name)
                if name=='JustAC-BlizzardAPI' then return BlizzardAPI end
                return oldStub(name)
            end})
        activityFrames={}
        function CreateFrame()
            local f={events={},RegisterEvent=function(self,event) self.events[event]=true end,
                RegisterUnitEvent=function(self,event) self.events[event]=true end,
                SetScript=function(self,_,fn) self.callback=fn end}
            activityFrames[#activityFrames+1]=f
            return f
        end
        function FireActivityEvent(event,...)
            for _,f in ipairs(activityFrames) do if f.events[event] then f.callback(f,event,...) end end
        end
        function GetTime() return b.now end
        function UnitGUID() return 'melee-target' end
        savedReady=BlizzardAPI.IsSpellReady
    """)
    lua.execute((ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8"))
    lua.execute("""
        BlizzardAPI.IsSpellReady=savedReady
        SetupHint();LoseShootingRange();queued[6603]=true
        assert(HunterLead()==SpellQueue.WAIT_SENTINEL, 'melee-start repro has no shooting transition')
        b.inCombat=false;FireActivityEvent('PLAYER_SWING',2,0)
        b.inCombat=true;SpellQueue.ResetNearMeleeHint()
        assert(HunterLead()==2973, 'real tracker retains an opening swing across combat entry')
        for cycle=1,3 do
            queued[2973]=true;assert(HunterLead()==2973)
            queued[2973]=false;cooldown[2973]=true
            for seconds=1,6 do
                b.now=b.now+1
                if seconds%2==0 then FireActivityEvent('PLAYER_SWING',2,0) end
                assert(HunterLead()==SpellQueue.WAIT_SENTINEL)
            end
            cooldown[2973]=false
            assert(HunterLead()==2973, 'real swing events recover the melee-start queue after cooldown')
        end
        FireActivityEvent('PLAYER_TARGET_CHANGED');SpellQueue.OnTargetChanged()
        assert(HunterLead()==SpellQueue.WAIT_SENTINEL, 'a target swap cannot inherit real melee activity')
        assert(ranges[2973]==nil, 'real activity never changes effective ability range')
    """)
    print("Near-melee hints: cooldown cycles, continuous observations, gaps, brackets, queued state and range/reset controls passed")
    print("Next-swing priority: real queued-state reader, Hunter shots, melee admission and explicit settings passed")


def check_resource_wait_lead():
    """A priority list holds on a shared resource: a lower-priority spender does not take the rage
    a higher-priority one waits on, so the next press on rage is its highest-priority wait. A wait
    blocked by its own condition holds nothing and trails the waits that clear on their own."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        function GetTime() return 100 end
        rageCost = {[12294]=30, [78]=15, [772]=10, [6343]=20}
        function Setup()
            Reset();specKey='WARRIOR_F';b.inCombat=true;b.leadMode='mylist'
            entries={{id=12294,gates={}},{id=78,gates={}}}
            pool={12294,78}; ranges={[12294]=true,[78]=true}; talents={}
            starved[12294], starved[78] = true, true
            C_Spell.GetSpellPowerCost=function(id) return {{type=1, cost=rageCost[id] or 0}} end
            wipe(SpellQueue._continuousCost)
            IsSpenderSpell = function() return true end
        end
        function Lead()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            wipe(sunkSet);wipe(unavailableTier)
            Build()
            return b.recommendedSpells[1]
        end
    """)
    for setup, expected, why in (
        ("", 12294, "both wait on rage: Mortal Strike ranks higher, so it is the next press"),
        ("entries[2].gates={{t='known',id=999}}", 12294,
         "a Heroic Strike blocked by its own condition does not jump the wait"),
        ("starved[78]=nil", 12294, "Heroic Strike holds its rage for Mortal Strike, which ranks above it"),
        ("starved[78]=nil; cooldown[12294]=true", 78, "a higher spender on cooldown holds nothing"),
        ("starved[78]=nil; starved[12294]=nil", 12294, "both affordable: priority as ever"),
        # A lead-barred spender (delegated: only the game can time it) short of its cost is ranked
        # as it will sort once affordable, behind every entry the list can time: it holds nothing.
        ("entries[1].delegated=true; starved[78]=nil", 78,
         "a lead-barred wait does not hold back a cheaper spender the list can time"),
        ("entries[1].delegated=true", 78,
         "both short of rage: the wait the list can time is the next press"),
        # Three targets: Thunder Clap above Heroic Strike gets its rage first.
        ("entries={{id=6343,gates={}},{id=78,gates={}}};pool={6343,78};ranges[6343]=true;"
         "starved[6343]=true;starved[78]=nil", 6343, "Thunder Clap waits on rage: Heroic Strike holds"),
        # Thunder Clap held at one target (its own condition) never heads the waits, even when
        # listed first: waiting does not make it the next press.
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=12294,gates={}},{id=78,gates={}}};"
         "pool={6343,12294,78};ranges[6343]=true;starved[6343]=true", 12294,
         "a condition-blocked wait trails the waits that clear on their own"),
        # Offered only when its conditions hold (w): holding them and short of rage, Heroic
        # Strike is a cost wait like any other and heads the waits over a blocked Thunder Clap.
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=78,w=true,gates={}}};"
         "pool={6343,78};ranges[6343]=true;starved[6343]=true", 78,
         "a w entry whose conditions hold waits on its cost"),
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=78,w=true,gates={{t='known',id=998}}}};"
         "pool={6343,78};ranges[6343]=true;starved[6343]=true", 6343,
         "a w entry whose conditions fail trails even a condition wait"),
        # Range unknown while unaffordable: the target's melee distance answers for a melee attack.
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=78,gates={}}};"
         "pool={6343,78};ranges[6343]=true;ranges[78]=nil;starved[6343]=true;"
         "SpellDB.IsTargetWithin=function() return true end;"
         "SpellQueue._IsMeleeReach=function(id) return id==78 end;"
         "SpellDB.NEXT_SWING_SPELLS={[78]=true};BlizzardAPI.IsForever=function() return true end", 78,
         "unknown range in melee distance: Heroic Strike's reach is confirmed"),
    ):
        lua.execute("Setup(); " + setup)
        actual = lua.eval("Lead()")
        assert actual == expected, (why, actual, expected)
    # The walk records the rank each ready entry was sorted with, and a wait's rank as it will
    # sort once it clears, lead-barred penalty included: the slot 2 forecast compares the two.
    lua.execute("Setup(); starved[78]=nil; starved[12294]=nil; entries[1].delegated=true;"
                "wipe(SpellQueue._placedRank); wipe(SpellQueue._cooldownRank); Lead()")
    assert lua.eval("SpellQueue._placedRank[78]") == 2, "a ready entry: its sort rank"
    assert lua.eval("SpellQueue._placedRank[12294]") == 100001, "a ready lead-barred entry: rank plus penalty"
    lua.execute("Setup(); starved[78]=nil; starved[12294]=nil; entries[1].delegated=true; cooldown[12294]=true;"
                "wipe(SpellQueue._placedRank); wipe(SpellQueue._cooldownRank); Lead()")
    assert lua.eval("SpellQueue._cooldownRank[12294]") == 100001, "a lead-barred cooldown wait carries the penalty"
    assert lua.eval("SpellQueue._placedRank[12294]") is None, "a wait is not a placed entry"
    # Both wait on a cooldown. One confirmed to outlast the reserve window (two GCDs, 3 s here)
    # trails a wait that may clear sooner, whatever the list order; unknown keeps its place.
    both = "starved[78]=nil; starved[12294]=nil; cooldown[12294]=true; cooldown[78]=true; actWindow=0;"
    for setup, expected, why in (
        ("cdLeft[12294]=40; cdLeft[78]=2", 78, "a long cooldown trails the wait that ends sooner"),
        ("cdLeft[12294]=2.5; cdLeft[78]=2", 12294, "both inside the window: list order"),
        ("cdLeft[12294]=40; cdLeft[78]=50", 12294, "both long: list order"),
        ("cdLeft[78]=2", 12294, "an unknown cooldown length keeps its place"),
        ("cdLeft[12294]=40; cdLeft[78]=2; forever=false", 12294, "with a game pick the order is unchanged"),
        ("cdLeft[12294]=40; cdLeft[78]=2; b.contextOrder='off'", 12294, "exact order is unchanged"),
        # A cooldown still clears by waiting, however long: it stays ahead of a wait on a condition.
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=12294,gates={}}}; pool={6343,12294};"
         "ranges[6343]=true; cdLeft[12294]=40", 12294, "a long cooldown leads a condition-blocked wait"),
        ("entries={{id=6343,gates={{t='known',id=999}}},{id=12294,gates={}}}; pool={6343,12294};"
         "ranges[6343]=true; cdLeft[12294]=4", 12294, "so does one a few seconds away"),
    ):
        lua.execute("Setup(); " + both + setup)
        actual = lua.eval("Lead()")
        assert actual == expected, (why, actual, expected)
    lua.execute("Setup(); " + both + "cdLeft[12294]=40; cdLeft[78]=2; Lead()")
    assert lua.eval("unavailableTier[12294]") == 2 and lua.eval("unavailableTier[78]") is None
    assert lua.eval("windowLast[12294]") == 3, "asked against two GCDs, the reserve's own window"
    print("Resource wait lead: lower spenders hold for a higher rage wait; condition waits trail")


def check_point_cost_cache():
    """The cost table is read per entry per build and the read allocates. A spell read with no
    point-resource row is not read again for a few seconds; a point row, a secret row or a failed
    read is never remembered."""
    lua = create_runtime()
    lua.execute("""
        Reset()
        clock, reads = 100, {}
        function GetTime() return clock end
        rows = {
            [1752] = {{type=3, cost=45, minCost=45}},
            [2098] = {{type=3, cost=35, minCost=35}, {type=4, cost=5, minCost=1, requiredAuraID=0}},
            [53] = {{type=secret, cost=40}},
        }
        C_Spell = {GetSpellPowerCost=function(id)
            reads[id] = (reads[id] or 0) + 1
            if id == 99 then error('denied') end
            return rows[id] or {}
        end}
        wipe(SpellQueue._noPointCost)
        function Missing(id, count) return MissingMinimumResource(id, count, 'combo_points') end
    """)
    run = lua.eval("function(src) return assert(load(src))() end")
    reads = lua.eval("function(id) return reads[id] or 0 end")
    assert run("return Missing(1752, 0)") is False and run("return Missing(1752, 0)") is False
    assert reads(1752) == 1, "an energy-only cost is read once"
    assert run("return TieredSpenderType(1752)") is None and reads(1752) == 1, "both readers share the answer"
    assert run("return Missing(7, 0)") is False and run("return Missing(7, 0)") is False and reads(7) == 1, \
        "an empty cost table is read once"
    lua.execute("clock = clock + SpellQueue._NO_POINT_COST_SECONDS")
    assert run("return Missing(1752, 0)") is False and reads(1752) == 2, "the answer expires and is read again"
    assert run("return Missing(2098, 0)") is True and run("return Missing(2098, 3)") is False
    assert reads(2098) == 2, "a spell with a point cost is read every time"
    assert run("return Missing(53, 0)") is False and run("return Missing(53, 0)") is False and reads(53) == 2, \
        "a secret row cannot rule a point cost out: never remembered"
    assert run("return Missing(99, 0)") is False and run("return Missing(99, 0)") is False and reads(99) == 2, \
        "a failed read is never remembered"
    assert run("return Missing(1752, nil)") is False and reads(1752) == 2, "no point count: no read"
    lua.execute("wipe(SpellQueue._noPointCost); reads = {}")
    assert run("return TieredSpenderType(1752)") is None and run("return TieredSpenderType(1752)") is None
    assert reads(1752) == 1, "the tiered-spender reader remembers it too"
    assert run("return TieredSpenderType(2098)") == 4 and run("return TieredSpenderType(2098)") == 4
    assert reads(2098) == 1, "a tiered spender keeps its own lasting answer"
    print("Point cost reads: remembered briefly without a point row, never on a point, secret or failed read")


def check_instant_when_hit():
    """Frost's Fire Blast ("a cast would not finish as planned"): leads over Frostbolt while you
    are being hit or the target is confirmed nearly dead; otherwise Frostbolt leads."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        function GetTime() return 100 end
        function Setup()
            Reset();specKey='MAGE_F';b.inCombat=true;b.leadMode='mylist'
            entries=classes.MAGE_F.frost.st
            pool={2136,116}; ranges={[2136]=true,[116]=true}; talents={}
            beingHit, health = false, nil
            SpellQueue._BeingHit = function() return beingHit end
            BlizzardAPI.IsUnitHealthBelow = function() return health end
        end
        function Lead()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            wipe(sunkSet);wipe(unavailableTier)
            Build()
            return b.recommendedSpells[1]
        end
    """)
    for setup, expected, why in (
        ("", 116, "at range, not hit: Frostbolt"),
        ("beingHit=true", 2136, "being hit: the instant avoids pushback"),
        ("health=true", 2136, "target nearly dead: the instant finishes it"),
        ("health=nil; beingHit=false", 116, "unreadable health is not dying"),
        ("beingHit=true; cooldown[2136]=true", 116, "Fire Blast on cooldown: Frostbolt"),
    ):
        lua.execute("Setup(); " + setup)
        actual = lua.eval("Lead()")
        assert actual == expected, (why, actual, expected)
    # Fireball is on the real Frost list only until Frostbolt is learned ("known" condition).
    # Once it is, the entry is left out, not kept behind Frostbolt as a wait that never clears.
    ri = (ROOT / "RotationImport.lua").read_text(encoding="utf-8")
    barred = ri[ri.index("local function BarredByKnown(e)"):ri.index("function RotationImport.GetRotationGated(")]
    lua.execute("""
        RotationImport.HighestKnownRank = function(id) return IsPlayerSpell(id) and id or nil end
    """ + barred + """
        function Queued(id)
            Lead()
            for _, queued in pairs(b.recommendedSpells) do if queued == id then return true end end
            return false
        end
    """)
    lua.execute("Setup(); pool={2136,116,133}; ranges[133]=true; talents={[116]=true}")
    assert lua.eval("Queued(116)") is True and lua.eval("Queued(133)") is False, \
        "Frostbolt learned: Fireball is left out of the Frost queue"
    lua.execute("Setup(); pool={133}; ranges[133]=true; talents={}")
    assert lua.eval("Queued(133)") is True, "before Frostbolt: Fireball is the list's attack"
    print("Instant when hit: Fire Blast leads while being hit or on a dying target; Frostbolt otherwise")


def check_confirmed_offer():
    """A `w` entry's "spell learned OR target dying" holds only when confirmed: the execute
    alternative is required, so an unreadable target health is not dying. The entry is made up
    for the test: the shipped Hamstring no longer has the dying-target alternative."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        function GetTime() return 100 end
        function Setup()
            Reset();specKey='WARRIOR_F';b.inCombat=true;b.leadMode='mylist'
            entries={{id=1715,w=true,gates={{t="any",g={{t="known",id=12294},
                                                       {t="execute",op="<",pct=20,required=true}}}}},
                     {id=772,gates={}}}
            pool={1715,772}; ranges={[1715]=true,[772]=true}; talents={}
            health=nil
            BlizzardAPI.IsUnitHealthBelow=function() return health end
        end
        function Lead()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            wipe(sunkSet);wipe(unavailableTier)
            Build()
            return b.recommendedSpells[1]
        end
    """)
    for setup, expected, why in (
        ("", 772, "health unknown: the condition is not confirmed, so Hamstring waits"),
        ("health=false", 772, "a healthy target and no main spender: Hamstring waits"),
        ("health=true", 1715, "a dying target confirms it: Hamstring finishes"),
        ("talents[12294]=true", 1715, "a main spender learned confirms it"),
        ("entries[1].gates[1].g[2].required=nil", 1715, "without required an unknown health leaks open"),
    ):
        lua.execute("Setup(); " + setup)
        actual = lua.eval("Lead()")
        assert actual == expected, (why, actual, expected)
    print("Confirmed offers: an unreadable dying check keeps Hamstring held; confirmed conditions release it")


def check_buff_upkeep():
    lua = create_runtime(real_gates=True)
    lua.execute("""
        function GetTime() return 100 end
        function SetupShout()
            Reset();specKey='WARRIOR_F';b.inCombat=true;b.leadMode='mylist'
            entries={{id=6673,gates={{t="buff",id=6673,dur=180,neg=true}}},{id=772,gates={}}}
            pool={6673,772}
            ranges={[6673]=true,[772]=true}
            buffs, remaining, castAge = {[6673]=true}, {[6673]=100}, {}
            BlizzardAPI.GetBuffWindowRemaining=function(id) return remaining[id] end
            BlizzardAPI.GetOwnCastAge=function(id) return castAge[id] end
            BlizzardAPI.IsSpellAvailable=function() return true end
            C_Spell.GetSpellPowerCost=function(id) return {{type=costType[id] or 1, cost=10}} end
            costType={}
            combatStartedAt=90
            b.now=100;b.ctxDying=true;b.ctxEnemies=1
        end
        function Queue()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            wipe(sunkSet);wipe(unavailableTier)
            AuraClock.BeginQueueHolds()
            Build()
            AuraClock.EndQueueHolds()
            b.spellCount=#b.recommendedSpells
            return table.concat(b.recommendedSpells, ",")
        end
        function FightEnd()
            Queue()
            SpellQueue._StageFightEndRefresh(b, pool)
            return table.concat(b.recommendedSpells, ",")
        end
    """)
    for setup, expected, why in (
        ("", "772", "a shout with more than the fight horizon left leaves the queue"),
        ("remaining[6673]=10", "772,6673", "inside the horizon it stays sunk"),
        ("remaining[6673]=nil", "772,6673", "unknown time left stays sunk: never hidden on a guess"),
        ("buffs[6673]=false", "6673,772", "a missing shout leads at its rank"),
        ("SpellQueue._rotationIsCustom=false;b.sinkCooldowns=false", "6673,772",
         "unavailable-last opt-out keeps the exact order"),
    ):
        lua.execute("SetupShout(); " + setup)
        assert lua.eval("Queue()") == expected, (why, lua.eval("Queue()"), expected)
    # The sunk shout carries its aura to the icon: the aura id for the engine pass-through and
    # its full duration, so the icon reads the plain window when it draws.
    lua.execute("SetupShout(); remaining[6673]=10; Queue()")
    kind, aura, dur = lua.eval("AuraClock.Resolve(6673, true)")
    assert kind == "buff" and aura == 6673 and dur == 180
    lua.execute("SetupShout(); remaining[6673]=nil; Queue()")
    kind, aura, dur = lua.eval("AuraClock.Resolve(6673, true)")
    assert kind == "buff" and aura == 6673, "unknown time left: still held, drawn by the engine or not at all"
    assert lua.eval("AuraClock.Resolve(6673, false)") is None, "queue holds are for queue icons only"
    assert lua.eval("AuraClock.Resolve(772, true)") is None, "an entry no aura holds draws its own cooldown"
    for setup, lead, why in (
        ("", 772, "dying last target, shout up with 100s left: not needed, no refresh"),
        ("remaining[6673]=10", 6673, "dying last target, shout nearly out: leftover rage refreshes it"),
        ("remaining[6673]=nil", 6673, "unknown time left: refresh, as before"),
        ("buffs[6673]=false;remaining[6673]=nil", 6673, "shout missing: refresh"),
        ("castAge[6673]=30;remaining[6673]=10", 6673, "cast before this fight, nearly out: refresh"),
        ("castAge[6673]=30", 772, "cast before this fight, plenty left: no refresh"),
        ("castAge[6673]=5", 772, "already cast this fight: no GCD spent"),
        ("b.ctxDying=false", 772, "a healthy target keeps the rotation"),
        ("b.ctxEnemies=2", 772, "more enemies: the fight is not ending"),
        ("b.ctxEnemies=nil", 772, "unknown enemy count"),
        ("starved[6673]=true", 772, "not affordable now"),
        ("costType[6673]=0", 772, "mana does not drain out of combat: the pull checklist covers it"),
        ("cooldown[6673]=true", 772, "not ready"),
        ("blacklisted[6673]=true", 772, "blacklist honored"),
        ("entries[1].gates[1].dur=10", 772, "a short rotation buff is not upkeep"),
        ("b.inCombat=false", 772, "out of combat"),
        ("combatStartedAt=nil", 772, "unknown fight start"),
        ("SpellQueue._rotationIsCustom=true", 772, "custom order"),
    ):
        lua.execute("SetupShout(); " + setup)
        actual = lua.eval("FightEnd()")
        assert int(actual.split(",")[0]) == lead, (why, actual, lead)
    print("Buff upkeep: hidden while up beyond the fight horizon, aura clock carried, end-of-fight refresh passed")


def main():
    check_next_swing_priority()
    check_confirmed_offer()
    check_instant_when_hit()
    check_resource_wait_lead()
    check_point_cost_cache()
    check_buff_upkeep()
    check_pet_pull()
    check_shard_finisher()
    check_too_close()
    check_buff_before_reach()
    check_priest_wand_fallback()
    check_queue_fast_paths()
    check_spellbook_proc_pipeline()
    check_shared_proc_stage()
    check_wide_only_sinks()
    check_left_out()
    check_closed_list()
    check_trash_burst_wait()
    lua = create_runtime()
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    cases = [
        ("", [403, 8042], "OOC bolt leads without Maelstrom stacks"),
        ("pool = {10414, 15208}", [15208, 10414], "highest-rank entries use the same opener"),
        ("b.inCombat = true", [8042, 403], "combat retains the five-stack gate"),
        ("b.inCombat = true; talents = {}; pool = {6603, 403}", [403, 6603],
         "before Earth Shock is learned the bolt is cast in combat"),
        ("b.inCombat = true; pool = {6603, 403}", [6603, 403],
         "once it is learned the bolt waits behind a press that works"),
        ("b.inCombat = true; stacks = 5", [403, 8042], "combat instant bolt keeps imported rank"),
        ("forever = false", [8042, 403], "retail has no opener exception"),
        ("SpellQueue._rotationIsCustom = true", [8042, 403], "custom list retains combat gates"),
        ("b.contextOrder = 'off'", [8042, 403], "exact source order unchanged"),
        ("b.contextOrder = 'ac'", [8042, 403], "non-theorycraft ordering unchanged"),
        ("ranges[403] = false", [403, 8042], "out-of-range bolt remains the pull cue"),
        ("ranges[403] = nil", [403, 8042], "unknown range retains the pull cue"),
        ("cooldown[403] = true", [8042, 403], "cooldown prevents promotion"),
        # A wait that ends within one global cooldown keeps the entry's place (Forever).
        ("b.inCombat = true; stacks = 5; cooldown[403] = true", [8042, 403], "a real cooldown sinks"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; briefWait[403] = true", [403, 8042],
         "a brief wait keeps its place"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; briefWait[403] = false", [8042, 403],
         "a longer wait still sinks"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; briefWait[403] = nil", [8042, 403],
         "an unanswerable wait still sinks"),
        ("forever = false; b.inCombat = true; stacks = 5; cooldown[403] = true; briefWait[403] = true",
         [8042, 403], "retail ordering unchanged"),
        # The window is the time until the next press (no GCD running: 0), not a whole GCD.
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = 0; cdLeft[403] = 0.5",
         [8042, 403], "no GCD running: a cooldown still running at the next press sinks"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = 0; cdLeft[403] = 0",
         [403, 8042], "window 0, own cooldown inactive (GCD only): keeps its place"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = 0.949; cdLeft[403] = 0.9",
         [403, 8042], "a cooldown ending before the GCD does keeps its place"),
        ("b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = 0.949; cdLeft[403] = 1.4",
         [8042, 403], "a cooldown ending after the GCD sinks until it ends"),
        ("forever = false; b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = 0; cdLeft[403] = 0",
         [8042, 403], "retail ordering unchanged with a zero window"),
        ("unusable[403] = true", [8042, 403], "unusable bolt never leads"),
        ("starved[403] = true", [8042, 403], "unaffordable bolt never leads"),
        ("locked[403] = true", [8042, 403], "school lockout prevents promotion"),
        ("filtered[403] = true", [8042], "queue filters still apply"),
        ("blacklisted[403] = true", [8042], "blacklist still applies"),
        ("hostile = false", [8042, 403], "friendly targets have no pull override"),
        ("targetExists = false; ranges[403] = nil", [403, 8042], "no target still previews the pull"),
        ("targetExists = false; hostile = false; ranges[403] = nil", [403, 8042], "absent target needs no hostility verdict"),
        ("targetExists = false; ranges[403] = nil; cooldown[403] = true", [8042, 403], "no-target preview still requires readiness"),
        ("targetExists = false; ranges[403] = nil; starved[403] = true", [8042, 403], "no-target preview still requires affordability"),
        ("targetExists = false; ranges[403] = nil; b.inCombat = true", [8042, 403], "target loss in combat does not waive stacks"),
        ("targetExists = false; ranges[403] = nil; SpellQueue._rotationIsCustom = true", [8042, 403], "no-target custom list unchanged"),
        ("targetExists = false; ranges[403] = nil; forever = false", [8042, 403], "no-target retail unchanged"),
        ("pool = {8042}", [8042], "never injects an omitted or unknown bolt"),
        ("procs[8042] = true", [8042, 403], "real proc priority retained"),
        ("b.maxIcons = 1", [403], "opener works with one visible icon"),
        ("b.sinkCooldowns = false", [403, 8042], "opener preference independent of sinking"),
        ("""entries = {
            {id=8042, gates={}},
            {id=403, gates={{t='stack',id=408505,op='>=',n=5},{t='cd',id=17364}}}
        }""", [8042, 403], "additional requirements are not waived"),
    ]
    for cls in ("DRUID", "ROGUE", "WARRIOR", "HUNTER", "MAGE", "PRIEST", "PALADIN", "WARLOCK"):
        cases.append((f"specKey = '{cls}_F'", [403, 8042], f"{cls} opener follows its list, not its class"))
    cases.extend([
        ("castTimes[403] = 0", [8042, 403], "an instant gains nothing from the pre-pull window"),
        ("castTimes[403] = nil", [8042, 403], "unknown cast time is not a hardcast"),
        ("unpriced[403] = true", [8042, 403], "an unpriced spell is not an opener"),
        ("entries = {{id=8042, gates={}}, {id=403, gates={{t='stack',id=408505,op='>=',n=5}}}}",
         [8042, 403], "a stack requirement not marked castOnly is never waived"),
        ("entries = {{id=8042, gates={}}, {id=403, gates={{t='stack',id=408505,op='>=',n=5,castOnly=true}}}}",
         [403, 8042], "a castOnly requirement is waived before the pull"),
        ("entries = {{id=8042, gates={}}, {id=403, gates={{t='any',g={{t='stack',id=408505,op='>=',n=5,"
         "castOnly=true},{t='cast',id=403,op='<=',n=0,required=true}}}}}}",
         [403, 8042], "the stacks-or-instant group is the same castOnly requirement"),
    ])
    priest = "specKey = 'PRIEST_F'; pool = {589, 585}; entries = {{id=589}, {id=585}}; "
    cases.extend([
        (priest, [585, 589], "Priest opens with Smite"),
        (priest + "pool = {591, 589}", [591, 589], "higher Smite ranks share the opener"),
        (priest + "b.inCombat = true", [589, 585], "Shadow Word: Pain leads once in combat"),
        # The kill landed and combat lingers with no live target: the next pull's opener already.
        (priest + "b.inCombat = true; b.betweenPulls = true", [585, 589],
         "between pulls in combat (no live target): Smite opens the next pull"),
        # The pet or a group member pulled and holds the target, nothing has hit the player and the
        # player has not attacked yet: still the opener (a warlock's Corruption, not the list's
        # first instant).
        (priest + "b.inCombat = true; b.pullByOther = true", [585, 589],
         "pull by another in combat: Smite still opens"),
        # In combat the fight is on: out of range is never the press for now (no walk-in cue).
        (priest + "b.inCombat = true; b.pullByOther = true; ranges[585] = false; ranges[589] = true",
         [589, 585], "pull by another: an out-of-range opener does not lead"),
        (priest + "cooldown[585] = true", [589, 585], "unready Smite never leads"),
        (priest + "forever = false", [589, 585], "retail has no Smite opener"),
    ])
    nukes = (priest + "pool = {589, 585, 14914, 8092}; "
             "entries = {{id=589}, {id=585}, {id=14914}, {id=8092}}; "
             "hits = {[585]=40, [14914]=90, [8092]=70}; ")
    # One cast opens the pull; the other candidates keep their list rank, so slot 2 names what
    # follows the opener once the fight starts (Shadow Word: Pain, first on the list).
    cases.extend([
        (nukes, [14914, 589, 585, 8092], "biggest estimated hit opens; the list follows"),
        (nukes + "hits[14914] = 60", [8092, 589, 585, 14914], "a bigger faster hit beats a slower cast"),
        (nukes + "hits[14914] = nil", [585, 589, 14914, 8092],
         "one unknown estimate: the best-ranked candidate opens"),
        (nukes + "cooldown[8092] = true", [14914, 589, 585, 8092], "an unready nuke never opens"),
        (nukes + "b.inCombat = true", [589, 585, 14914, 8092], "combat order returns after the pull"),
    ])
    rogue = """
        specKey = "ROGUE_F"; b.inCombat = true; pool = {2098,1752}
        entries = {{id=2098,gates={{t="resource",res="combo_points",op=">=",n=5}}},{id=1752}}
        starved[2098], starved[1752] = true, true
    """
    cases.extend([
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true""",
         [1752], "detected rear attack is left out, not sunk where it still showed"),
        ("""pool={11281,1752}; entries={{id=53},{id=1752}}; targetingMe=true""",
         [1752], "higher Backstab ranks share the rear requirement"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; stealthed=true""",
         [53, 1752], "stealth opener keeps priority"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=false""",
         [1752], "a tank-held target may still face you: placed second by _StageFlank (test_flank.py)"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=false; SpellQueue._behindTarget=true""",
         [53, 1752], "behind it, proven: rear attack priority"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=false; targetOfTarget=false""",
         [1752], "an enemy with no target out of stealth: it turns to face you, left out"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=false; targetOfTarget=false; stealthed=true""",
         [53, 1752], "an unaware enemy from stealth: the opener"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=nil""",
         [1752], "unknown target-of-target: not hidden, but not the lead either (_StageFlank)"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; stealthed=nil""",
         [53, 1752], "unknown stealth state fails open"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; stealthed=secret""",
         [53, 1752], "secret stealth state fails open"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; forever=false""",
         [53, 1752], "retail rear attacks unchanged"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; capped=true""",
         [1752], "full-energy promotion cannot bypass rear gate"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; procs[53]=true""",
         [1752], "proc promotion cannot bypass rear gate"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; starved[1752]=true""",
         [1752], "blocked rear attack is left out beside an energy-starved builder"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; targetingMe=true; b.sinkCooldowns=false""",
         [53, 1752], "unavailable-last opt-out retains source order"),
        ("""pool={9830,1082}; entries={{id=5221},{id=1082}}; targetingMe=true""",
         [1082], "Shred ranks are left out while the enemy faces you"),
        ("""pool={5221,1082}; entries={{id=5221},{id=1082}}; targetingMe=true; buffs[1213171]=true""",
         [5221, 1082], "detected Shred set bonus waives the rear gate"),
        ("""pool={703,1752}; entries={{id=703},{id=1752}}; targetingMe=true; talents[14082]=true""",
         [703, 1752], "Dirty Deeds waives Garrote rear gate"),
        (rogue + "points=0", [1752, 2098], "builder leads at zero points even while energy-starved"),
        (rogue + "points=2", [1752, 2098], "imported five-point preference waits for the builder"),
        (rogue + "points=2; b.ctxPointCap=0", [2098, 1752], "dying target lowers the preference to the minimum"),
        (rogue + "points=0; b.ctxPointCap=0", [1752, 2098], "dying target still requires the actual minimum"),
        (rogue + "points=2; b.ctxPointCap=3", [1752, 2098], "normal mob waits for three points"),
        (rogue + "points=3; b.ctxPointCap=3", [2098, 1752], "normal mob finisher at three points"),
        (rogue + "points=2; b.ctxPointCap=2", [2098, 1752], "wounded normal mob finisher at two points"),
        (rogue + "points=4; b.ctxPointCap=3; entries[1].gates[1].op='>'; entries[1].gates[1].n=4",
         [2098, 1752], "strict gate above the cap uses the cap"),
        (rogue + "points=2; b.ctxPointCap=3; entries[1].gates[1].n=2", [2098, 1752], "cap never raises a lower source target"),
        (rogue + "points=2; b.ctxPointCap=0; forever=false", [1752, 2098], "retail keeps its preference on a dying target"),
        (rogue + "points=2; b.ctxPointCap=0; finisher[2098]=nil", [1752, 2098], "non-damage finishers keep their preference"),
        (rogue + "points=2; b.ctxPointCap=0; entries[1].gates[2]={t='stack',id=1,op='>=',n=1}",
         [1752, 2098], "another blocking gate stays blocking: a condition wait trails the builder"),
        (rogue + "points=5", [2098, 1752], "met finisher requirement preserves source order"),
        (rogue + "points=nil", [2098, 1752], "unknown points never infer a missing prerequisite"),
        (rogue + "points=0; forever=false", [1752, 2098], "retail tail shares prerequisite ordering"),
        (rogue + "points=0; b.sinkCooldowns=false", [2098, 1752], "unavailable-last opt-out unchanged"),
        (rogue + "points=2; holdPoints[2098]=2", [2098, 1752], "satisfied explicit hold replaces imported threshold"),
        (rogue + "points=0; holdPoints[2098]=2", [1752, 2098], "unmet explicit points hold is a prerequisite"),
        (rogue + "points=0; holdPoints[2098]=2; b.contextOrder='ac'", [1752, 2098], "points hold works without theorycraft ordering"),
        (rogue + "points=0; holdPoints[2098]=2; b.contextOrder='off'", [2098, 1752], "points hold retains exact source order"),
        (rogue + "points=0; holdPoints[2098]=2; entries[1].gates=nil; SpellQueue._rotationIsCustom=true",
         [1752, 2098], "custom list without imported gates honors point prerequisites"),
        (rogue + "points=0; b.spellCount=1; b.recommendedSpells={999}", [999, 1752, 2098],
         "existing primary slot stays ahead of reordered unavailable tail"),
        (rogue + """points=0; entries[1].gates={{t="any",g={
            {t="resource",res="combo_points",op=">=",n=5},{t="buff",id=5171}}}}""",
         [1752, 2098], "actual cost applies independently of imported OR preferences"),
        (rogue + """points=0; entries[1].gates={{t="all",g={
            {t="resource",res="combo_points",op=">=",n=5},{t="buff",id=5171}}}}""",
         [1752, 2098], "confirmed missing AND prerequisite demotes the finisher"),
        (rogue + "points=0; starved[1752]=nil", [1752, 2098], "affordable builder still leads"),
        (rogue + "points=0; entries[1].gates={{t='resource',res='combo_points',op='<=',n=1}}",
         [1752, 2098], "actual minimum still applies despite imported upper bound"),
        (rogue + "points=5; entries[1].gates={{t='resource',res='combo_points',op='<=',n=1}}",
         [1752, 2098], "an imported upper bound is no points shortfall, but still a condition wait"),
        (rogue + "points=0; entries[1].gates={{t='resource',res='combo_points',op='<=',n=1,deficit=true}}",
         [1752, 2098], "deficit prerequisite uses current maximum"),
        (rogue + "points=0; maximum=nil; entries[1].gates={{t='resource',res='combo_points',op='<=',n=1,deficit=true}}",
         [1752, 2098], "known minimum does not require a maximum read"),
        (rogue + "points=0; entries[1].gates[1].res='chi'",
         [1752, 2098], "actual cost uses the player's resource rather than imported token"),
        (rogue + "points=0; ranges[1752]=false",
         [2098, 1752], "out-of-range builder trails a missing-resource finisher"),
        (rogue + "points=0; starved[2098]=nil; procs[2098]=true",
         [1752, 2098], "proc cannot bypass a confirmed actual minimum"),
        (rogue + "points=2; starved[2098]=nil; procs[2098]=true",
         [2098, 1752], "proc may override an unmet imported resource preference"),
        (rogue + "points=0; starved[2098]=nil; minimum=0; procs[2098]=true",
         [2098, 1752], "free proc with zero minimum remains usable"),
        (rogue + "points=0; minimum=nil; entries[1].gates=nil", [2098, 1752], "missing minimum remains unknown"),
        (rogue + "points=0; minimum=nil", [1752, 2098], "imported points gate still applies without a minimum"),
        (rogue + "points=0; costAura=123; hasCostAura=false; entries[1].gates=nil",
         [2098, 1752], "inactive conditional cost is ignored"),
        (rogue + "points=0; costAura=123; hasCostAura=true",
         [1752, 2098], "active conditional cost applies"),
        (rogue + "points=0; b.inCombat=false; capped=true; starved[2098]=nil; starved[1752]=nil; unusable[2098]=true",
         [1752, 2098], "precombat capped energy cannot promote a zero-point finisher"),
        (rogue + "points=2; starved[2098]=nil; starved[1752]=true",
         [1752, 2098], "imported preference keeps a short finisher behind the energy-starved builder"),
        (rogue + "points=2; starved[2098]=nil; starved[1752]=true; b.ctxPointCap=0",
         [2098, 1752], "affordable two-point finisher leads on a dying target"),
        (rogue + "points=2; b.contextOrder='ac'",
         [2098, 1752], "actual minimum applies outside theorycraft ordering"),
        (rogue + "points=nil; unusable[2098]=true; starved[2098]=nil",
         [1752, 2098], "unknown count uses confirmed structural unusability before energy wait"),
        (rogue + "points=nil; unusable[2098]=true; starved[2098]=nil; forever=false",
         [1752, 2098], "retail unavailable tail shares usability fallback"),
        (rogue + "points=nil; starved[2098]=nil",
         [2098, 1752], "usable consumer leads without an exact count"),
        (rogue + "points=nil; C_Spell=nil",
         [2098, 1752], "unknown counts and minimums retain priority order"),
        (rogue + "points=2; forever=false; starved[2098]=nil; starved[1752]=nil",
         [1752, 2098], "retail retains its imported five-point preference"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='targets',op='>=',n=2}}},{id=1752}};
            procs[2098]=true; points=5;
            BlizzardAPI.GetEngagedEnemyCount=function() return 1 end""",
         [1752, 2098], "proc cannot bypass an unmet target-count gate"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='targets',op='>=',n=2}}},{id=1752}};
            procs[2098]=true; points=5; BlizzardAPI.GetEngagedEnemyCount=nil""",
         [2098, 1752], "unknown target count does not veto a confirmed proc"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='stack',id=1,op='>=',n=5}}},{id=1752}};
            procs[2098]=true; points=5; stacks=0""",
         [2098, 1752], "proc glow may override a stack priority preference"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='buff',id=5171,neg=true,dur=5}}},{id=1752}};
            procs[2098]=true; points=5; buffs[5171]=true""",
         [1752, 2098], "proc cannot bypass a confirmed active exclusion buff"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='dot',id=1}}},{id=1752}};
            procs[2098]=true; points=5;
            BlizzardAPI.IsUnitHealthBelow=function() return true end""",
         [1752, 2098], "proc cannot bypass a confirmed short-lived target gate"),
        ("""pool={2098,1752}; entries={{id=2098,gates={{t='totem',slot=1}}},{id=1752}};
            procs[2098]=true; points=5;
            BlizzardAPI.IsTotemSlotOccupied=function() return false end""",
         [1752, 2098], "proc cannot bypass a confirmed totem-state gate"),
    ])
    for rear, builder in ((703, 1752), (6785, 1082), (8676, 1752), (9005, 1082)):
        cases.append(("pool={%d,%d}; entries={{id=%d},{id=%d}}; targetingMe=true" % (rear, builder, rear, builder),
                      [builder], f"rear-required spell {rear} shares the gate"))
    for resource in ("combo_points", "holy_power", "chi", "soul_shard", "runes", "essence", "arcane_charges"):
        for retail in (False, True):
            cases.append((rogue + f"""points=0; resourceName='{resource}';
                entries[1].gates[1].res=resourceName; forever={str(not retail).lower()}""",
                [1752, 2098], f"{resource} prerequisite shares logic, retail={retail}"))
    cases.append((rogue + """points=0.5; resourceName='soul_shard';
        entries[1].gates[1].res=resourceName; entries[1].gates[1].n=1""",
        [1752, 2098], "fractional shards retain exact prerequisite comparisons"))
    for setup, expected, description in cases:
        lua.execute("Reset(); " + setup)
        actual = list(lua.globals().Build().values())
        assert actual == expected, f"{description}: got {actual}, expected {expected}"
        assert lua.globals().resourceReads <= 1, f"{description}: duplicate class-resource read"
    # The cooldown rescue asks about the time until the next press, exactly as given.
    for window in (0, 0.949, 1.5):
        lua.execute(f"Reset(); b.inCombat = true; stacks = 5; cooldown[403] = true; actWindow = {window}")
        lua.globals().Build()
        seen = lua.eval("windowSeen[403]")
        assert seen == window, ("window passed to CooldownEndsWithin", seen, window)
    # The starved-spender rescue asks _AffordableWithin about the same window (Forever only).
    lua.execute("""
        realAffordableWithin = SpellQueue._AffordableWithin
        SpellQueue._AffordableWithin = function(id, s)
            affordSeen[RotationImport.RankBase(id)] = s
            return false
        end
    """)
    for window in (0, 0.949, 1.5):
        lua.execute(f"Reset(); affordSeen = {{}}; {rogue} actWindow = {window}")
        lua.globals().Build()
        seen = lua.eval("affordSeen[1752]")
        assert seen == window, ("window passed to _AffordableWithin", seen, window)
    lua.execute(f"Reset(); affordSeen = {{}}; {rogue} forever = false")
    lua.globals().Build()
    assert lua.eval("next(affordSeen)") is None, "retail never asks _AffordableWithin"
    lua.execute("SpellQueue._AffordableWithin = realAffordableWithin")
    # A pull candidate that does not open is recorded with the list rank it was sorted at, not
    # the opener boost: the slot 2 forecast compares a returning cooldown against that key.
    lua.execute("Reset(); " + nukes + "wipe(SpellQueue._placedRank)")
    lua.globals().Build()
    placed = {k: lua.eval("SpellQueue._placedRank[%d]" % k) for k in (589, 585, 14914, 8092)}
    assert placed[14914] < 0, ("the opener keeps its boosted key", placed)
    assert (placed[589], placed[585], placed[8092]) == (1, 2, 4), ("demoted candidates: list rank", placed)
    wait = lua.globals().SpellQueue.WAIT_SENTINEL
    wait_cases = [
        (rogue + "points=0", [wait, 1752, 2098], "all-starved queue shows WAIT before missing-point finisher"),
        (rogue + "points=2; b.ctxPointCap=2", [wait, 2098, 1752], "eligible finisher still waits for energy"),
        (rogue + "points=0; ranges[1752]=false; ranges[2098]=false", [wait, 2098, 1752], "all-out-of-range queue shows WAIT"),
        (rogue + "points=0; b.inCombat=false", [1752, 2098], "live OOC target: the opener leads, not WAIT"),
        (rogue + "points=0; b.inCombat=false; targetExists=false", [1752, 2098], "no-target OOC preview unchanged"),
        (rogue + "points=0; b.inCombat=false; hostile=false", [1752, 2098], "friendly OOC target unchanged"),
        (rogue + "points=0; b.inCombat=false; targetDead=true", [1752, 2098], "dead OOC target unchanged"),
        (rogue + "points=0; b.inCombat=false; targetDead=secret", [1752, 2098], "unknown alive status does not show OOC WAIT"),
        (rogue + "points=0; forever=false", [1752, 2098], "retail does not gain synthetic WAIT"),
        (rogue + "points=0; b.contextOrder='off'", [2098, 1752], "exact source order unchanged"),
        (rogue + "points=0; b.sinkCooldowns=false", [2098, 1752], "unavailable-last opt-out unchanged"),
        (rogue + "points=0; starved[1752]=nil", [1752, 2098], "usable builder removes WAIT"),
        ("""specKey='HUNTER_F'; pool={1978,3044,2973};
            entries={{id=1978},{id=3044},{id=2973}};
            ranges[1978]=false; ranges[3044]=false; ranges[2973]=nil; b.inCombat=true""",
         [wait, 1978, 3044, 2973], "unknown next-swing reach cannot replace WAIT when ranged attacks are too close"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=true""",
         [2764, 2098, 1752], "unranked Throw at range leads sunk melee instead of WAIT"),
        (rogue + """points=0; pool[3]=2764; starved={}; capped=true;
            ranges[1752]=false; ranges[2098]=false; ranges[2764]=true; b.inCombat=true""",
         [2764, 2098, 1752], "full-energy melee promotion cannot displace in-range Throw"),
        (rogue + """points=0; pool[3]=2764; starved={}; procs[1752]=true;
            ranges[1752]=false; ranges[2098]=false; ranges[2764]=true; b.inCombat=true""",
         [2764, 2098, 1752], "real proc glow cannot promote out-of-range melee over Throw"),
        (rogue + """points=0; pool[3]=2764; starved={}; capped=true;
            ranges[1752]=false; ranges[2098]=false; ranges[2764]=true;
            cooldown[2764]=true; b.inCombat=true""",
         [wait, 2764, 2098, 1752], "WAIT during Throw cooldown rather than out-of-range full-energy melee"),
        (rogue + """points=0; pool[3]=2764; starved={}; capped=true;
            ranges[1752]=true; ranges[2098]=true; ranges[2764]=false; b.inCombat=true""",
         [1752, 2098, 2764], "melee promotion returns when target enters range"),
        (rogue + """points=0; pool[3]=2764; starved={}; capped=true;
            ranges[1752]=false; ranges[2098]=false; ranges[2764]=true;
            b.sinkCooldowns=false; b.inCombat=true""",
         [1752, 2764, 2098], "unavailable-last opt-out retains full-energy promotion"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=true; b.maxIcons=1; b.inCombat=false""",
         [2764], "single-icon OOC queue recommends eligible Throw, not WAIT"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=true; cooldown[2764]=true""",
         [wait, 2764, 2098, 1752], "Throw on cooldown waits ahead of wasted melee presses"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=true; cooldown[2764]=true;
            b.ctxOutOfMelee=true""",
         [2764, 2098, 1752], "cooling Throw keeps repeat-shot plan when melee is confirmed out"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=true; cooldown[2764]=true;
            b.ctxOutOfMelee=true; b.maxIcons=1""",
         [2764], "single icon retains cooling Throw"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; starved[1752]=nil""",
         [1752, 2764, 2098], "ready alternative takes precedence over cooling Throw"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=false;
            cooldown[2764]=true; b.ctxOutOfMelee=true""",
         [wait, 1752, 2098, 2764], "blocked-range Throw cannot replace WAIT"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=nil;
            cooldown[2764]=true; b.ctxOutOfMelee=true""",
         [wait, 1752, 2764, 2098], "unknown-range Throw cannot replace WAIT"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; unusable[2764]=true""",
         [wait, 1752, 2098, 2764], "uncastable Throw cannot replace WAIT"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; targetDead=true; b.inCombat=true""",
         [wait, 1752, 2764, 2098], "dead target cannot retain cooling Throw"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; forever=false""",
         [1752, 2764, 2098], "Retail never retains cooling ranged fillers"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; locked[2764]=true""",
         [wait, 1752, 2764, 2098], "locked Throw cannot replace WAIT"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; holdPoints[2764]=2""",
         [wait, 1752, 2098, 2764], "explicit point hold blocks cooling Throw continuity"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; starved[2764]=true""",
         [wait, 1752, 2764, 2098], "resource shortage blocks ranged continuity"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=true;
            cooldown[2764]=true; b.ctxOutOfMelee=true; b.contextOrder='off'""",
         [2098, 1752, 2764], "exact source order ignores ranged continuity"),
        (rogue + """points=0; pool[3]=2764; starved[1752]=nil;
            ranges[2764]=false""",
         [1752, 2098, 2764], "usable melee leads Throw inside its minimum range"),
        (rogue + """points=0; pool[3]=2764; ranges[2764]=false""",
         [wait, 1752, 2098, 2764], "blocked Throw cannot fill an energy-starved melee gap"),
        (rogue + """points=0; pool[3]=2764; ranges[1752]=false;
            ranges[2098]=false; ranges[2764]=false""",
         [wait, 2098, 1752, 2764], "Throw outside its range does not prevent WAIT"),
        (rogue + "points=2; b.ctxPointCap=2; starved[2098]=nil", [2098, 1752], "affordable consumer removes WAIT"),
        (rogue + "points=0; b.maxIcons=1", [wait], "one-icon queue shows WAIT"),
        (rogue + "points=0; b.maxIcons=2", [wait, 1752], "WAIT respects icon limit"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; SpellQueue._behindTarget=true;
            cooldown[53]=true; cooldown[1752]=true; b.inCombat=true""",
         [wait, 53, 1752], "cooldown-only queue shows WAIT"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; SpellQueue._behindTarget=true;
            points=0; holdPoints[53]=2; holdPoints[1752]=2; b.inCombat=true""",
         [wait, 53, 1752], "all-held queue shows WAIT"),
        (rogue + "points=0; b.spellCount=1; b.recommendedSpells={999}", [999, 1752, 2098], "early injected suggestion prevents WAIT"),
        ("pool={}; entries={}", [], "empty pool never synthesizes WAIT"),
        ("""pool={53,1752}; entries={{id=53},{id=1752}}; SpellQueue._behindTarget=true; targetingMe=true;
            specKey='ROGUE_F'; starved[1752]=true; b.inCombat=true""", [wait, 1752], "rear-blocked attack does not count as actionable"),
    ]
    for filler in (75, 2480, 5019, 7918, 7919):
        spec = "HUNTER_F" if filler == 75 else "PRIEST_F" if filler == 5019 else "WARRIOR_F"
        other = 2973 if filler == 75 else 589 if filler == 5019 else 78
        wait_cases.append((f"""specKey='{spec}'; pool={{{filler},{other}}};
            entries={{{{id={other}}}}}; ranges[{other}]=false;
            ranges[{filler}]=true; cooldown[{filler}]=true; b.ctxOutOfMelee=true""",
            [filler, other], f"{spec} ranged weapon filler {filler} retains its cooldown plan"))
    for setup, expected, description in wait_cases:
        lua.execute("Reset(); " + setup)
        queue = lua.globals().Build()
        lua.globals().b.spellCount = len(queue)
        lua.globals().SpellQueue._StageForeverWait(lua.globals().b)
        actual = [queue[i] for i in range(1, lua.globals().b.spellCount + 1)]
        assert actual == expected, f"{description}: got {actual}, expected {expected}"
    lua.execute("Reset(); " + rogue + """points=0; pool[3]=2764; ranges[2764]=true;
        cooldown[2764]=true; b.ctxOutOfMelee=true;
        queueProbeEnabled=true; queueProbeEntries={}""")
    assert lua.globals().Build()[1] == 2764
    assert lua.globals().queueProbeEntries[2764].startswith("bucket=rangedWait ")
    assert lua.globals().sunkSet[2764], "cooling filler must remain barred from burst injection"
    lua.execute("queueProbeEnabled=false")
    lua.execute("Reset(); " + rogue + "points=0")
    queue = lua.globals().Build()
    lua.globals().b.spellCount = len(queue) + 1
    queue[len(queue) + 1] = 999
    lua.globals().SpellQueue._StageForeverWait(lua.globals().b)
    assert queue[1] != wait, "later actionable burst injection prevents WAIT"
    print(f"Forever WAIT: {len(wait_cases)} cases and late-injection check passed")
    lua.execute("""
        function SpellbookProcCount(b)
            pool = {}
            return #Build()
        end
        SpellDB.IsOffensiveSpell = function() return true end
        ActionBarScanner = {
            GetSpellbookProccedSpells = function() return {2098} end,
            GetSpellHotkey = function() return "1" end,
        }
        Reset(); unusable[2098]=true
    """)
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 0, "spellbook proc must not inject unusable finisher"
    lua.execute("Reset(); starved[2098]=true")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 0, "spellbook proc must not inject unaffordable finisher"
    lua.execute("Reset(); ranges[2098]=false")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 0, "spellbook proc must not inject out-of-range spell"
    assert not lua.globals().b.addedSpellIDs[2098], "range rejection must release the spell for tail sinking"
    lua.execute("Reset(); ranges[2098]=nil")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 1, "unknown range does not reject spellbook proc"
    lua.execute("Reset()")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 1, "usable spellbook proc remains available"
    for spec, spell in (("ROGUE_F", 53), ("DRUID_F", 5221)):
        lua.execute(f"""Reset(); specKey='{spec}'; targetingMe=true;
            ActionBarScanner.GetSpellbookProccedSpells=function() return {{{spell}}} end""")
        assert lua.globals().SpellbookProcCount(lua.globals().b) == 0, f"{spec} rear gate vetoes spellbook proc"
        assert not lua.globals().b.addedSpellIDs[spell]
        lua.execute("stealthed=true")
        assert lua.globals().SpellbookProcCount(lua.globals().b) == 1, f"{spec} stealth preserves spellbook proc"
    lua.execute("""Reset(); specKey='WARRIOR_F';
        ActionBarScanner.GetSpellbookProccedSpells=function() return {7384} end;
        BlizzardAPI.GetActionBarUsability=function() return false,false end""")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 0, "greyed reactive attack vetoes spellbook proc"
    lua.execute("BlizzardAPI.GetActionBarUsability=function() return nil,nil end")
    assert lua.globals().SpellbookProcCount(lua.globals().b) == 1, "unknown bar state preserves spellbook proc"
    # The spellbook proc scanner above is a global Reset() leaves in place, and Procs first
    # now always adds glowing procs: clear it so the Warrior proc stays out of the Rogue build.
    lua.execute("ActionBarScanner = nil; Reset(); " + rogue + "points=5")
    assert list(lua.globals().Build().values()) == [2098, 1752]
    lua.execute("points=0; b.addedSpellIDs={}; b.recommendedSpells={}; unavailableTier={}")
    assert list(lua.globals().Build().values()) == [1752, 2098], "spending points must immediately surface the builder"
    lua.execute("Reset()")
    bolt = next(e for e in lua.globals().entries.values() if e.id == 403)
    assert len(bolt.gates) == 1 and bolt.gates[1].t == "any" and bolt.gates[1].g[1].t == "stack",         "imported stack gates were not mutated"
    for points, expected in ((0, [5221, 22568]), (2, [5221, 22568]), (3, [22568, 5221])):
        lua.execute(f"""Reset(); specKey='DRUID_F'; points={points}; b.ctxPointCap=3;
            pool={{22568,5221}}; finisher={{[RotationImport.RankBase(22568)]=true}}; stealthed=true;
            entries={{{{id=RotationImport.RankBase(22568),gates={{{{t='resource',res='combo_points',op='>=',n=5}}}}}},
                {{id=5221}}}};
            C_Spell.GetSpellPowerCost=function(id)
                if id==22568 then return {{{{type=4,minCost=1,cost=5,
                    requiredAuraID=0,hasRequiredAura=false}}}} end
                return {{}}
            end""")
        actual = list(lua.globals().Build().values())
        assert actual == expected, ("Feral finisher shares point-cap/minimum-cost policy", points, actual, expected)
    print("Cross-class: Rogue/Feral early rear procs, Warrior reactive usability, ranged fillers and Feral finishers passed")
    print(f"Forever openers and prerequisites: {len(cases)} cases, spend transition and 5 early-proc checks passed")


def check_damage_racials():
    """Elune's Light on a druid's lists: held on an ordinary enemy, first on an elite, and in a
    melee tree only within a step of reach."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        RotationImport.HighestKnownRank = function(id) return id end
        SpellDB.IsPureSelfAura = function(id) return id == 1259799 or id == 417141 end
        SpellDB.IsTargetWithin = function(y) if dist then return dist <= y end end
        BlizzardAPI.PeekBaseCooldownSeconds = function(id) return (id == 1259799 or id == 417141) and 180 or 0 end
        BlizzardAPI.IsTargetBoss = function() return false end
        BlizzardAPI.GetTargetLevelDelta = function() return 0 end
        BlizzardAPI.IsUnitPowerBelow = function() return false end
        BlizzardAPI.IsUnitHealthBelow = function() return false end
        function UnitClassification() return class end
        function Order(tree, where, kind, yards)
            Reset(); specKey, racial, class, dist = 'DRUID_F', where, kind, yards
            entries = classes.DRUID_F[tree].st
            filtered[768], filtered[5487], filtered[9634] = true, true, true   -- already in the form
            pool = {}
            for i, e in ipairs(entries) do pool[i] = e.id end
            for _, id in ipairs({8921, 5176, 2912, 5570, 779, 6807, 407995, 1328617}) do ranges[id] = true end
            b.inCombat, b.ctxEnemies, b.maxIcons, b.now = true, 1, 20, 100
            local queue = Build()
            for i, id in ipairs(queue) do if id == (racial or 1259799) then return sunkSet[id] and "held" or i end end
            return "absent"
        end
    """)
    order = lua.globals().Order
    for tree, racial, kind, yards, want in (
        ("feral_bear", 1259799, "normal", 3, "held"), ("feral_bear", 1259799, "elite", 3, 1),
        ("feral_bear", 1259799, "elite", 25, "held"), ("feral_bear", 1259799, "elite", None, 1),
        ("feral", 417141, "normal", 3, "held"), ("feral", 417141, "elite", 25, "held"),
        ("feral", 417141, "elite", 3, 1),
        ("balance", 1259799, "normal", 25, "held"), ("balance", 1259799, "elite", 25, 1),
        ("balance", None, "elite", 25, "absent"),
    ):
        got = order(tree, racial, kind, yards)
        assert got == want, (tree, racial, kind, yards, got, want)
    # The long cooldowns added 2026-12-19, on the real lists and the real self / ally buff data.
    defaults = (ROOT / "Data" / "Forever" / "Defaults.lua").read_text(encoding="utf-8")
    table = defaults[defaults.index("local PET_AURAS = {"):]
    lua.execute(table[:table.index("\n}") + 2].replace("local ", "", 1))
    lua.execute("""
        SpellDB.IsPureSelfAura = function(id) return id == 14751 or id == 13877 end   -- C_Spell.IsSelfBuff
        SpellDB.IsPurePetAura = function(id) return PET_AURAS[id] == true end
        BlizzardAPI.IsSpellOnCooldown = function(id) return cooldown[id] == true end
        SpellQueue._ReadyByNextPress = function(id) return cooldown[id] ~= true end
        C_SpellBook = C_SpellBook or {}; C_SpellBook.IsSpellKnown = function() return true end
        BlizzardAPI.PeekBaseCooldownSeconds = function(id)
            return ({[14751] = 180, [10060] = 180, [13877] = 120})[id] or 0
        end
        function Where(key, tree, context, spell, kind, enemies, onCooldown)
            Reset(); specKey, class, dist = key, kind, 3
            entries = classes[key][tree][context]
            pool = {}
            for i, e in ipairs(entries) do pool[i] = e.id; ranges[e.id] = true end
            if onCooldown then cooldown[onCooldown] = true end
            b.inCombat, b.ctxEnemies, b.maxIcons, b.now = true, enemies, 20, 100
            local queue = Build()
            for i, id in ipairs(queue) do if id == spell then return sunkSet[id] and "held" or i end end
            return "absent"
        end
    """)
    where = lua.globals().Where
    for spell in (14751, 10060):
        assert where("PRIEST_F", "discipline", "st", spell, "normal", 1) == "held", (spell, "kept for a hard fight")
        assert where("PRIEST_F", "discipline", "st", spell, "elite", 1) not in ("held", "absent"), spell
    assert where("PRIEST_F", "shadow", "st", 14751, "elite", 1, 8092) in ("held", "absent"), "with Mind Blast ready only"
    assert where("ROGUE_F", "combat", "aoe", 13877, "normal", 2) not in ("held", "absent"), "two enemies release it"
    # Swift Judgement judges the seal that is up: under Seal of Fury it taunts, so it is not offered.
    for seal, offered in ((20154, True), (1311649, False)):
        lua.execute("""
            local reset = Reset
            function Reset() reset(); buffs[%d] = true end
        """ % seal)
        got = where("PALADIN_F", "protection", "st", 1310994, "elite", 1, 20271)
        assert (got not in ("held", "absent")) is offered, ("Swift Judgement", seal, got)
    print("Damage racials: held on ordinary enemies, first on elites, melee trees in reach passed")


def check_tank_form_press():
    """A group's tank in caster form, the shipped bear list: the form press is first, near or far."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        RotationImport.HighestKnownRank = function(id) return id end
        RotationImport.AttacksBeforeForm = function() return {} end
        BlizzardAPI.IsUnitPowerBelow = function() return nil end
        BlizzardAPI.IsUnitHealthBelow = function() return false end
        function FirstPress(known, melee)
            Reset(); specKey = 'DRUID_F'
            IsPlayerSpell = function(id) return id == known end
            entries = classes.DRUID_F.feral_bear.st
            pool = {}
            for _, e in ipairs(entries) do
                if not e.form or e.id == known then pool[#pool + 1] = e.id end
                if not e.form then unusable[e.id] = true end
            end
            if melee ~= nil then for _, id in ipairs({779, 6807, 407995, 1328617}) do ranges[id] = melee end end
            b.inCombat, b.ctxEnemies, b.maxIcons, b.now = true, 1, 8, 100
            return Build()[1]
        end
    """)
    for known in (5487, 9634):
        for melee in (True, False, None):
            first = lua.globals().FirstPress(known, melee)
            assert first == known, ("tank in caster form", known, melee, first)
    print("Tank in caster form: Bear Form, or Dire Bear Form, first passed")


def check_feral_caster_opener():
    """Feral before Cat Form, the shipped list: Wrath before the pull, then Moonfire, then Bear
    Form; Wrath again when the mana for the form is missing."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        function Setup()
            Reset(); specKey='DRUID_F'
            entries = classes.DRUID_F.feral_caster.st
            pool = {}
            for i, e in ipairs(entries) do pool[i] = e.id end
            ranges = {[8921]=true, [5176]=true}
            castTimes[5176] = 1500
            IsSpenderSpell = function() return true end   -- all three cost mana
        end
        RotationImport.AttacksBeforeForm = function() return {8921} end
        function Order() return table.concat(Build(), ",") end
    """)
    for setup, expected, why in (
        ("", "5176,8921,5487", "before the pull: the hard cast opens"),
        ("b.inCombat=true", "8921,5487,5176", "the fight started: Moonfire, then the form"),
        ("b.inCombat=true; filtered[8921]=true", "5487,5176", "Moonfire already up: shift now"),
        ("b.inCombat=true; filtered[8921]=true; starved[5487]=true", "5176,5487", "no mana for the form: keep casting"),
        # A step beyond casting range is not melee: the form must not lead as the melee attack.
        ("ranges[8921]=false; ranges[5176]=false", "5176,8921,5487", "too far before the pull: Wrath stays"),
        ("b.inCombat=true; ranges[8921]=false; ranges[5176]=false", "8921,5487,5176",
         "too far in the fight: the casts and the form all wait"),
        ("b.inCombat=true; filtered[8921]=true; ranges[8921]=false; ranges[5176]=false", "5487,5176",
         "the same with Moonfire up"),
    ):
        lua.execute("Setup(); " + setup)
        actual = lua.eval("Order()")
        assert actual == expected, (why, actual, expected)
        far = "ranges[8921]=false" in setup
        assert bool(lua.eval("sunkSet[5487]")) == (far or "starved" in setup), (why, "the form press waits when too far")
    print("Feral caster opener: Wrath, Moonfire, Bear Form, and Wrath without the mana passed")


def check_cat_form_before_cat_attacks():
    """The shipped cat list outside Cat Form: its attacks are left out (RotationImport.IsLeftOut),
    so Cat Form leads, and waits there when its mana is short. Left in, Claw took its place."""
    lua = create_runtime(real_gates=True)
    lua.execute("""
        CAT = {[1079]=true, [5221]=true, [1082]=true}
        function Setup(inForm)
            Reset(); specKey='DRUID_F'; hostile=true
            entries = classes.DRUID_F.feral.st
            pool = {768, 1079, 5221, 1082}
            for id in pairs(CAT) do ranges[id] = true end
            IsSpenderSpell = function() return true end   -- mana for the form, energy for the attacks
            SpellQueue._ContinuousCost = function() return nil end
            BlizzardAPI.IsUnitPowerBelow = function() return false end
            BlizzardAPI.IsUnitHealthBelow = function() return false end
            if inForm then filtered[768] = true else leftOut = {st = CAT} end
            b.ctxEnemies, b.maxIcons, b.now = 1, 6, 100
        end
        function Order() return table.concat(Build(), ",") end
    """)
    for combat in ("true", "false"):
        for starved in ("", "starved[768]=true"):
            lua.execute(f"Setup(false); b.inCombat={combat}; {starved}")
            assert lua.eval("Order()") == "768", ("out of form", combat, starved)
            assert bool(lua.eval("sunkSet[768]")) == bool(starved), "the form waits only on its mana"
        lua.execute(f"Setup(true); b.inCombat={combat}")
        assert "1082" in lua.eval("Order()"), ("in Cat Form Claw is back", combat)
    print("Cat Form before the cat attacks, with and without its mana, passed")


if __name__ == "__main__":
    check_damage_racials()
    check_cat_form_before_cat_attacks()
    check_tank_form_press()
    check_feral_caster_opener()
    check_target_setup_openers()
    check_positioning_openers()
    check_charge_before_ranged_pull()
    main()
