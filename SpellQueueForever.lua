-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: WoW Forever context stages of the queue build: the pushback model, the enemy swing and
-- arrival predictions, the flee signal, a pull by another, the weapon filler comparison, the
-- near-melee hint, the opt-in mana-efficiency finish, the filler for a target holding its range,
-- the slot 2 forecast, attacks from behind, the next-swing lead, the charge look-ahead and the pull that reaches.
-- Extends the JustAC-SpellQueue library. Loaded by JustAC.toc after SpellQueue.lua, whose
-- shared build state it captures once below. A separate file keeps SpellQueue.lua's main
-- chunk under Lua 5.1's 200-local cap.
local SUBMAJOR, SUBMINOR = "JustAC-SpellQueue-Forever", 1
local Sub = LibStub:NewLibrary(SUBMAJOR, SUBMINOR)
if not Sub then return end
local SpellQueue = LibStub("JustAC-SpellQueue", true)
if not SpellQueue then return end
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local SpellDB = LibStub("JustAC-SpellDB", true)
local RotationImport = LibStub("JustAC-RotationImport", true)

-- Hot path cache
local GetTime = GetTime
local UnitExists = UnitExists
local UnitCanAttack = UnitCanAttack
local UnitClassification = UnitClassification ---@diagnostic disable-line: undefined-global
local UnitGUID = UnitGUID ---@diagnostic disable-line: undefined-global
local UnitDetailedThreatSituation = UnitDetailedThreatSituation ---@diagnostic disable-line: undefined-global
local UnitAffectingCombat = UnitAffectingCombat ---@diagnostic disable-line: undefined-global
local wipe = wipe
local type = type
local ipairs = ipairs

-- SpellQueue.lua build state and helpers
local AUTO_ATTACK_SPELL = SpellQueue._AUTO_ATTACK_SPELL
local LEAD_BARRED_PENALTY = SpellQueue._LEAD_BARRED_PENALTY
local syntheticProcs = SpellQueue._syntheticProcs
local displacedPrimary = SpellQueue._displacedPrimary
local sunkSet = SpellQueue._sunkSet
local lastCtx = SpellQueue._lastCtx
local PassesRotationFilters = SpellQueue._PassesRotationFilters
local HeldByUserHold = SpellQueue._HeldByUserHold
local IsLiveAttackableTarget = SpellQueue._IsLiveAttackableTarget
local CostsMana = SpellQueue._CostsMana
local PlaceQueueSpell = SpellQueue._PlaceQueueSpell
local PushbackRead = SpellQueue._PushbackRead
local PushbackReady = SpellQueue._PushbackReady

-- Unabsorbed hits on the player (UNIT_COMBAT WOUND) in the last Hits.WINDOW give a hit rate;
-- absorbed hits never push (measured). Pushback per cast, measured on Forever 2026-11-16:
-- each hit pushes the next Hits.STEPS second, never more than the cast's progress so far.
-- A fifth push was not observed, so expected pushback stops at four. Pushback resistance
-- (Concentration Aura, talents) is not seen.
local Hits = { times = {}, WINDOW = 3, STEPS = { 1.0, 0.8, 0.6, 0.4 } }

local function Recent(at, now, window)
    return at ~= nil and now ~= nil and now >= at and now - at <= window
end

function Hits.Prune(now)
    local times = Hits.times
    while times[1] and not Recent(times[1], now, Hits.WINDOW) do table.remove(times, 1) end
end

--- Record an unabsorbed hit on the player. Returns true when no other hit is in the window.
function SpellQueue.NoteIncomingHit()
    local now = GetTime()
    Hits.Prune(now)
    Hits.times[#Hits.times + 1] = now
    return #Hits.times == 1
end

--- Record a hit a shield fully absorbed. Hits are being absorbed now, whoever's shield it is
--- (Power Word: Shield, Ice Barrier, a party member's): the unabsorbed hits remembered from
--- before it no longer predict pushback, so they are forgotten, and the first unabsorbed hit
--- after the shield breaks counts again. Before this, up to Hits.WINDOW seconds after shielding
--- a cast was still priced as pushed back. Returns true when a remembered hit was dropped.
function SpellQueue.NoteAbsorbedHit()
    if #Hits.times == 0 then return false end
    wipe(Hits.times)
    return true
end

--- Unabsorbed hits per second over the last window.
function Hits.Rate(now)
    if not now then return 0 end
    Hits.Prune(now)
    return #Hits.times / Hits.WINDOW
end

--- Are you being hit (an unabsorbed hit in the last Hits.WINDOW seconds)? Our own observation
--- (UNIT_COMBAT), so true or false, never unknown: casts started now expect pushback.
function SpellQueue._BeingHit(now)
    now = now or (GetTime and GetTime())
    if not now then return false end
    return Hits.Rate(now) > 0
end

-- An enemy near you started to flee: the creature emote "%s attempts to run away in fear!".
-- Measured on Forever 1.60.1 (51 emotes, 2026-11-23 and 24 captures): the text is plain in
-- combat, open world and dungeons; it names no unit (the sender GUID arrives empty, and in a
-- dungeon the sender's name is secret), so which enemy and how far are unknown. Inference, from
-- the player's report: while you are in combat, a fleeing enemy is usually one you were fighting
-- and still beside you, so a point-blank attack (Thunder Clap) reaches it for a moment. Cheap
-- when wrong: one global cooldown and its rage. English text only; other clients never match.
local FLEE_SUFFIX = "attempts to run away in fear!"
local FLEE_WINDOW = 4   -- seconds: the enemy runs out of reach soon after; Thunder Clap's cooldown is 6
local fleeAt

--- A creature emote arrived. Returns true when it was a flee, noted while you are in combat.
function SpellQueue.NoteMonsterEmote(text)
    if BlizzardAPI.IsSecretValue(text) or type(text) ~= "string" then return false end
    if text:sub(-#FLEE_SUFFIX) ~= FLEE_SUFFIX then return false end
    local ok, inCombat = pcall(UnitAffectingCombat, "player")
    if not ok or BlizzardAPI.IsSecretValue(inCombat) or inCombat ~= true then return false end
    fleeAt = GetTime()
    return true
end

--- Did an enemy near you start to flee in the last FLEE_WINDOW seconds?
function SpellQueue._FleeingNearby(now)
    now = now or (GetTime and GetTime())
    if not (fleeAt and now) then return false end
    if now < fleeAt or now - fleeAt > FLEE_WINDOW then
        fleeAt = nil
        return false
    end
    return true
end

--- Expected pushback seconds for a cast of `cast` seconds at `rate` hits per second. The first
--- push is capped by the cast's progress: for a hit anywhere in the cast it averages
--- min(1, t) over t in [0, cast]. A pushed cast stays open longer, so the hits are counted once
--- more over the pushed length.
function Hits.Pushback(hits, first)
    local seconds = 0
    for i, step in ipairs(Hits.STEPS) do
        if hits <= 0 then break end
        if i == 1 then step = first end
        seconds = seconds + step * math.min(1, hits)
        hits = hits - 1
    end
    return seconds
end
function Hits.Expected(cast, rate)
    if rate <= 0 then return 0 end
    local first
    if cast >= 1 then first = (cast - 0.5) / cast else first = cast / 2 end
    return Hits.Pushback(rate * (cast + Hits.Pushback(rate * cast, first)), first)
end
SpellQueue._ExpectedPushback = Hits.Expected   -- tests

function SpellQueue.ResetPushback()
    wipe(Hits.times)
    if SpellQueue._ResetForesight then SpellQueue._ResetForesight() end
end

-- What is about to happen: the enemy's next swing at the player, the target's arrival in melee
-- and its death. Each prediction is scored against what then happened, and the capture records
-- the scores (Debug: foresight), so their accuracy is measured. The swing and the arrival feed
-- the window test further down (would a cast be hit before it finishes); the death estimate
-- and the time-left band are shadow only, read by nothing but the capture.
--   Next swing: an enemy swings on its weapon's timer, so the gap between its last two swings
--     is when the next is due (level 6 mage captures, 2026-11-30: 1.7-2.8s, steady in a fight).
--     A gap outside FORESEE.SWING_MIN..SWING_MAX is a second enemy or a pause: no prediction.
--     basis 2 = the last two gaps agree; basis 1 = one gap so far.
--   Arrival: the target's distance is bracketed by range checks (SpellDB). Two bracket
--     crossings give its closing speed, slows and the player's own movement included, and the
--     distance left over that speed is when it reaches melee. Unknown with fewer than two
--     crossings, an implausible speed, or samples too far apart to time a crossing.
-- First scores (level 7 mage, 2026-11-30, six approaches): the melee read turned true 0.39-0.63s
-- before a call made for 5 yards, every time 1.5-1.95 yards early at the speed measured, so the
-- read answers at about 6.75 yards (the enemy's own reach counts). The first swing then landed
-- 0.77-1.46s after arrival (five scored). Swings, from 56 recorded gaps: two agreeing gaps
-- (basis 2) called the next swing within 0.31s every time it came (8 of 8); one gap alone
-- (basis 1) was within 0.3s only 2 times in 9, so basis 1 is recorded but not to be trusted.
local FORESEE = { SWING_MIN = 1.0, SWING_MAX = 4.0, AGREE = 0.20, STALE = 0.5,
                  SPEED_MIN = 2, SPEED_MAX = 15, SAMPLE_GAP = 0.5, CROSS_MIN = 0.2, MELEE = 6.75 }
local foresee = {}   -- swing: lastAt, gap, nextAt, basis, absorbed, err, errBasis, scored
-- guid, within, crossed, at, sampleAt, speed, arriveAt, madeAt, err, lead, arrivedAt, swingAfter
local approach = {}
-- The target's death: an ESTIMATE of a hidden value (threshold scope rule), needed to tell
-- whether a press lands before the target dies. Two health lines (FORESEE.HEALTH_HIGH, HEALTH_LOW;
-- the low one is the fight-ending line): the time between crossing them is how fast it is
-- dying, and the low line over that rate is when it should be dead. A band, not a number:
-- known only below the low line, unknown when both lines fall in one build or it heals back.
-- No decision reads it yet, and the scope rule allows an estimate only where a decision needs
-- one, so it is tracked ONLY while a diagnostic capture runs (Capturing): the capture is what
-- measures whether it is good enough to decide by. That gate goes when a rule moves onto it.
local death = {}     -- guid, sampleAt, wasHigh, wasLow, highAt, rate, dieAt, madeAt, err, lead, scored
FORESEE.HEALTH_HIGH, FORESEE.HEALTH_LOW, FORESEE.DEATH_STALE = 50, 20, 1.0

local debugCommands
local function Capturing()
    if debugCommands == nil then debugCommands = LibStub("JustAC-DebugCommands", true) or false end
    return debugCommands and debugCommands._diagnosticSession ~= nil
end

local function TrackDeath(now, guid, live)
    if not Capturing() then
        if death.guid then wipe(death) end
        return
    end
    if guid ~= death.guid then
        wipe(death)
        death.guid = guid
    end
    if not live then
        if death.dieAt and not death.scored then
            local ok, dead = pcall(UnitIsDead, "target")
            if ok and not BlizzardAPI.IsSecretValue(dead) and dead == true then
                death.err, death.lead, death.scored = now - death.dieAt, death.dieAt - death.madeAt, true
            end
        end
        return
    end
    local fresh = death.sampleAt ~= nil and now - death.sampleAt <= FORESEE.SAMPLE_GAP
    death.sampleAt = now
    local high = BlizzardAPI.IsUnitHealthBelow("target", FORESEE.HEALTH_HIGH)
    local low = BlizzardAPI.IsUnitHealthBelow("target", FORESEE.HEALTH_LOW)
    if high == true and death.wasHigh == false and fresh then death.highAt = now end
    if low == true and death.wasLow == false and fresh then
        local elapsed = death.highAt and (now - death.highAt)
        if elapsed and elapsed >= FORESEE.CROSS_MIN then
            death.rate = (FORESEE.HEALTH_HIGH - FORESEE.HEALTH_LOW) / elapsed
            death.dieAt, death.madeAt = now + FORESEE.HEALTH_LOW / death.rate, now
        end
    elseif low == false and death.wasLow == true then
        death.rate, death.dieAt = nil, nil   -- healed back over the line
    end
    if high ~= nil then death.wasHigh = high end
    if low ~= nil then death.wasLow = low end
end

--- Seconds until the target is expected to be dead, or nil when it cannot be told.
function SpellQueue._TargetDeath(now)
    now = now or GetTime()
    if not death.dieAt or death.scored or now > death.dieAt + FORESEE.DEATH_STALE then return nil end
    return math.max(0, death.dieAt - now)
end

--- An enemy swung at the player (any outcome: the swing happened and its timer restarted).
--- `absorbed`: true when a shield soaked the hit, false when it landed, nil when the swing never
--- connected (a miss says nothing about the shield, so what was known stands). Absorbed hits
--- push no cast back (measured), so while the last hit was absorbed the swing timer prices
--- nothing (SpellQueue._ExpectedCastPushback).
function SpellQueue.NoteEnemySwing(absorbed)
    local now = GetTime()
    if absorbed ~= nil then foresee.absorbed = absorbed == true end
    if foresee.nextAt then
        foresee.err, foresee.errBasis = now - foresee.nextAt, foresee.basis
        foresee.scored = (foresee.scored or 0) + 1
    end
    if approach.arrivedAt and not approach.swingAfter then approach.swingAfter = now - approach.arrivedAt end
    local gap = foresee.lastAt and (now - foresee.lastAt)
    if gap and gap >= FORESEE.SWING_MIN and gap <= FORESEE.SWING_MAX then
        if foresee.gap and math.abs(gap - foresee.gap) <= FORESEE.AGREE * foresee.gap then
            foresee.basis = 2
        else
            foresee.basis = 1
        end
        foresee.gap, foresee.nextAt = gap, now + gap
    else
        foresee.gap, foresee.nextAt, foresee.basis = nil, nil, nil
    end
    foresee.lastAt = now
end

--- Seconds until the enemy's next swing and its basis (1 or 2), or nil when it cannot be told:
--- no steady gap yet, or the predicted moment passed without a swing.
function SpellQueue._NextEnemySwing(now)
    now = now or GetTime()
    if not foresee.nextAt or now > foresee.nextAt + FORESEE.STALE then return nil end
    return math.max(0, foresee.nextAt - now), foresee.basis
end

--- Seconds until the target reaches melee, or nil when it cannot be told.
function SpellQueue._TargetArrival(now)
    now = now or GetTime()
    if not approach.arriveAt or approach.arrivedAt or now > approach.arriveAt + FORESEE.STALE then return nil end
    return math.max(0, approach.arriveAt - now)
end

local function ForeseeNumber(v, fmt)
    if type(v) == "number" then return string.format(fmt, v) end
    return "none"
end

--- The predictions and their scores, as text. For the diagnostic capture: built when asked,
--- never on the build path.
function SpellQueue.DebugForesight()
    local f = ForeseeNumber
    local hit, why = false, "none"
    if SpellQueue._CastWouldBeHit then hit, why = SpellQueue._CastWouldBeHit() end
    return string.format("swing{gap=%s basis=%s err=%s errBasis=%s scored=%s} arrive{speed=%s lead=%s err=%s swingAfter=%s} cast{hit=%s by=%s} death{rate=%s lead=%s err=%s}",
        f(foresee.gap, "%.2f"), tostring(foresee.basis or "none"), f(foresee.err, "%+.2f"),
        tostring(foresee.errBasis or "none"), tostring(foresee.scored or 0),
        f(approach.speed, "%.1f"), f(approach.lead, "%.2f"), f(approach.err, "%+.2f"), f(approach.swingAfter, "%.2f"),
        tostring(hit), tostring(why),
        f(death.rate, "%.1f"), f(death.lead, "%.2f"), f(death.err, "%+.2f"))
end

local shadowBuild   -- the last build with a live target: what DebugTimeLeft reads

-- Time left: ONE rough band, in seconds, for how long the target will live, from the best
-- evidence there is. SHADOW ONLY: the queue's rules still use their own tests (dying, fast solo
-- fight, short group fight, worthwhile fight); this is logged beside them so a capture shows
-- where one shared estimate would decide differently, before any rule moves onto it.
--   "death"      the death estimate above (the last seconds of a fight);
--   "low"/"half" a health line crossed, and how long the target took to get there: at that
--                pace the rest takes in proportion (it assumes the fight began near full health);
--   "fastSolo"   solo against one enemy of the player's level or lower (FORESEE.FAST_FIGHT, from
--                level 6-7 mage captures: whole fights of 8-18s), less the time already spent;
--   "shortGroup" a group fight that is not worth a slow payoff;
--   "worthwhile" a pack, boss, elite, tougher enemy, or a target that has already lasted.
FORESEE.FAST_FIGHT, FORESEE.LONG_FIGHT = { 4, 20 }, 20
FORESEE.PAYBACK = { cast = 1.5, mid = 6, long = 20 }   -- a cast; a short damage over time; a slow payoff
local LEFT_BUCKETS = { 1.5, 3, 6, 12, 20 }

--- low, high (seconds; high may be math.huge), basis; or nil, nil, "unknown".
function SpellQueue._TimeLeft(b, now)
    now = now or b.now or GetTime()
    local left = SpellQueue._TargetDeath(now)
    if left then return left * 0.5, left * 1.5 + 0.5, "death" end
    local age = b.targetFightAge
    if type(age) == "number" and age > 0 then
        local high, low = FORESEE.HEALTH_HIGH, FORESEE.HEALTH_LOW
        if death.wasLow == true then
            return 0, 1.5 * age * low / (100 - low), "low"
        elseif death.wasHigh == true then
            return 0.5 * age * low / (100 - low), 1.5 * age * high / (100 - high), "half"
        end
    end
    if lastCtx.fastSoloFight == true then
        local spent = type(age) == "number" and age or 0
        return math.max(0, FORESEE.FAST_FIGHT[1] - spent), math.max(2, FORESEE.FAST_FIGHT[2] - spent), "fastSolo"
    end
    if lastCtx.shortGroupFight == true then return 0, FORESEE.LONG_FIGHT, "shortGroup" end
    if b.ctxTargetWorthwhile == true then return FORESEE.LONG_FIGHT, math.huge, "worthwhile" end
    return nil, nil, "unknown"
end

local function LeftBucket(seconds)
    for _, edge in ipairs(LEFT_BUCKETS) do
        if seconds < edge then return "<" .. edge end
    end
    return ">=" .. LEFT_BUCKETS[#LEFT_BUCKETS]
end

--- Does a payback of `seconds` fit the band: "yes" (even at its low end), "no" (not even at its
--- high end) or "maybe"?
local function Fits(low, high, seconds)
    if low >= seconds then return "yes" end
    if high < seconds then return "no" end
    return "maybe"
end

--- The shared time-left band beside today's verdicts, as text, or nil without a live target.
--- For the diagnostic capture: built when asked, never on the build path.
function SpellQueue.DebugTimeLeft()
    local b = shadowBuild
    if not b then return nil end
    local low, high, why = SpellQueue._TimeLeft(b, GetTime())
    local band, fits = "low=none high=none", "cast=unknown mid=unknown long=unknown"
    if low then
        local P = FORESEE.PAYBACK
        band = "low=" .. LeftBucket(low) .. " high=" .. LeftBucket(high)
        fits = string.format("cast=%s mid=%s long=%s", Fits(low, high, P.cast), Fits(low, high, P.mid),
            Fits(low, high, P.long))
    end
    return string.format("left{%s by=%s} fits{%s} today{dying=%s fast=%s shortGroup=%s worthwhile=%s target=%s}",
        band, why, fits, tostring(b.ctxDying), tostring(lastCtx.fastSoloFight), tostring(lastCtx.shortGroupFight),
        tostring(b.ctxWorthwhile), tostring(b.ctxTargetWorthwhile))
end

--- Once per build: follow the target's distance bracket and score the arrival prediction.
function SpellQueue._TrackApproach(b)
    if not (BlizzardAPI.IsForever() and SpellDB and SpellDB.GetTargetDistanceBounds) then return end
    local now = b.now or GetTime()
    local ok, guid = pcall(UnitGUID, "target")
    local named = ok and not BlizzardAPI.IsSecretValue(guid) and type(guid) == "string"
    local live = named and IsLiveAttackableTarget()
    if named then TrackDeath(now, guid, live) end
    if not live then
        wipe(approach)
        shadowBuild = nil
        return
    end
    shadowBuild = b
    if guid ~= approach.guid then
        wipe(approach)
        approach.guid = guid
    end
    local within = SpellDB.GetTargetDistanceBounds()
    local fresh = approach.sampleAt ~= nil and now - approach.sampleAt <= FORESEE.SAMPLE_GAP
    approach.sampleAt = now
    if within and within <= FORESEE.MELEE then
        if not approach.arrivedAt then
            approach.arrivedAt = now
            if approach.arriveAt then
                approach.err, approach.lead = now - approach.arriveAt, approach.arriveAt - approach.madeAt
            end
        end
    elseif within and approach.within and within < approach.within and fresh then
        -- Crossed into a tighter bracket between two builds: the target is `within` yards away now.
        local elapsed = approach.at and (now - approach.at)
        if elapsed and elapsed >= FORESEE.CROSS_MIN then
            local speed = (approach.crossed - within) / elapsed
            if speed >= FORESEE.SPEED_MIN and speed <= FORESEE.SPEED_MAX then
                approach.speed = speed
                approach.arriveAt, approach.madeAt = now + (within - FORESEE.MELEE) / speed, now
            else
                approach.speed, approach.arriveAt = nil, nil
            end
        end
        approach.crossed, approach.at = within, now
    elseif within and approach.within and within > approach.within then
        -- It backed off (or the player did): what was timed no longer holds.
        approach.crossed, approach.at, approach.speed, approach.arriveAt, approach.arrivedAt = nil, nil, nil, nil, nil
        approach.swingAfter = nil
    end
    if within then approach.within = within end
end

--- Combat began or ended (SpellQueue.ResetPushback, called on both): the swing timer followed,
--- the approach timed so far and the scores are done with.
function SpellQueue._ResetForesight()
    wipe(foresee)
    wipe(approach)
    wipe(death)
    shadowBuild = nil
end
SpellQueue._FORESEE = FORESEE   -- tests

-- The window test: would a cast started at the next press be hit before it finishes?
-- A press starts when the global cooldown ends and lands a cast time later; an enemy swing
-- inside that window pushes the cast back (Hits.STEPS, the first never more than the cast's
-- progress). The answer rests on the first of these that is known:
--   "swing"   the enemy's swing timer (two agreeing gaps), for a cast its gap leaves a usable
--             window to start (FORESEE.REACT): hit only if a swing falls inside the window, so
--             a cast that fits before the next swing costs nothing, even mid-fight;
--   "arrival" a target attacking the player is closing or has just arrived and has not swung:
--             its first swing is expected FORESEE.FIRST_SWING after arrival (the earliest
--             measured), so the cast is priced as hit before that first hit lands;
--   "recent"  neither: hits in the last Hits.WINDOW seconds, as before.
-- Inference (principle 2): confirmed inputs (our own hit events, the game's range checks, the
-- target's target) tied by measured timings; unknown falls back; a call expires FORESEE.STALE
-- after its moment; wrong, it costs one early instant or one pushed cast.
-- MARGIN: a cast "fits" before a predicted swing only with this much to spare, the largest
-- error a two-gap prediction has shown (0.31s). It also keeps two enemies whose swings happen
-- to alternate evenly (gaps near 1.5s) from ever reading as a gap a cast fits in.
FORESEE.FIRST_SWING, FORESEE.FIRST_SWING_WAIT, FORESEE.STANDARD_CAST, FORESEE.MARGIN = 0.75, 2.0, 1.5, 0.3
-- REACT: the swing timer speaks only for a cast the gap leaves this long to START, after its
-- cast time and the margin. A shorter window cannot be acted on, and showing it flipped slot 1
-- once per enemy swing (level 8 mage, 2026-11-30: a 2.4s swing left a 1.5s cast 0.6s, and
-- about 9 of 88 slot-1 changes were that flicker). An enemy swinging faster than that keeps
-- the steady three-second rule; only a slow hitter opens a window worth offering a cast in.
FORESEE.REACT = 0.7
local windowAt, windowStart, windowOnMe
-- The cast the "hit" condition asks about: the longest single-target cast the list can offer
-- now (SpellQueue._NoteListCasts; never under FORESEE.STANDARD_CAST). The condition has no spell of its
-- own, and the entry it guards gives way to the list's filler, which at higher ranks is a
-- 2.5-3s cast: judged by a 1.5s cast, a filler that could not fit was offered after each swing.
local gateCast = FORESEE.STANDARD_CAST
local gateCastList, gateCastCount

--- Once per build, cheap after the first: the longest single-target cast in the spells the
--- list can offer now, recomputed when that list changes (a new rank, a respec, a talent).
function SpellQueue._NoteListCasts(rotationList)
    if type(rotationList) ~= "table" then return end
    if rotationList == gateCastList and #rotationList == gateCastCount then return end
    gateCastList, gateCastCount = rotationList, #rotationList
    gateCast = FORESEE.STANDARD_CAST
    if not (BlizzardAPI.GetCastSeconds and SpellDB and SpellDB.GetArch) then return end
    for _, source in ipairs(rotationList) do
        local id = type(source) == "number" and source > 0 and BlizzardAPI.GetDisplaySpellID(source)
        if id and SpellDB.GetArch(id) == "st" and not SpellDB.IsTargetDot(id) and not SpellDB.IsChanneled(id) then
            local cast = BlizzardAPI.GetCastSeconds(id)
            if type(cast) == "number" and not BlizzardAPI.IsSecretValue(cast)
               and cast > gateCast and cast <= FORESEE.SWING_MAX then
                gateCast = cast
            end
        end
    end
end

local function WindowReads(now)
    if windowAt == now then return end
    windowAt = now
    windowStart = now + ((BlizzardAPI.GetGCDRemaining and BlizzardAPI.GetGCDRemaining(now)) or 0)
    windowOnMe = BlizzardAPI.SafeUnitIsUnit ~= nil and BlizzardAPI.SafeUnitIsUnit("targettarget", "player") == true
end

--- When the arriving target's first swing at the player is expected, or nil. `due`: it has
--- arrived and that moment has passed with no swing yet, so the swing may land at any instant
--- until FORESEE.FIRST_SWING_WAIT gives up on it.
local function FirstHitAt(now)
    if approach.swingAfter or not windowOnMe then return nil end
    if approach.arrivedAt then
        if now - approach.arrivedAt > FORESEE.FIRST_SWING_WAIT then return nil end
        local first = approach.arrivedAt + FORESEE.FIRST_SWING
        return math.max(now, first), now >= first
    end
    local left = SpellQueue._TargetArrival(now)
    if left then return now + left + FORESEE.FIRST_SWING, false end
    return nil
end

--- Seconds of pushback a cast of `cast` seconds started at the next press should expect, what
--- the answer rests on ("swing", "arrival" or "recent"; "instant" for no cast time), and
--- whether a hit is expected inside the window at all. The seconds are what the hit costs (never
--- more than the cast's progress when it lands); the verdict also counts a swing within
--- FORESEE.MARGIN of the finish, where the prediction's own error decides which side it falls.
function SpellQueue._ExpectedCastPushback(cast, now)
    if not (type(cast) == "number" and cast > 0) then return 0, "instant", false end
    now = now or GetTime()
    WindowReads(now)
    local start, finish = windowStart, windowStart + cast
    local left, basis = SpellQueue._NextEnemySwing(now)
    if left and basis == 2 and not foresee.absorbed
       and foresee.gap - cast - FORESEE.MARGIN >= FORESEE.REACT then
        local at, seconds, n = now + left, 0, 0
        if foresee.nextAt <= now and start <= now + FORESEE.MARGIN then
            -- Overdue and not yet seen: it lands any instant, early in a cast started now.
            at = start + FORESEE.MARGIN
        else
            while at <= start do at = at + foresee.gap end
        end
        while at < finish + FORESEE.MARGIN and n < #Hits.STEPS do
            n = n + 1
            local push = Hits.STEPS[n]
            if n == 1 then push = math.min(push, math.max(0, at - start)) end
            seconds, finish = seconds + push, finish + push
            at = at + foresee.gap
        end
        return seconds, "swing", n > 0
    end
    local first, due = FirstHitAt(now)
    if first and (due or first < finish + FORESEE.MARGIN) then
        -- Due any instant: priced as a hit well into the cast, the costly case.
        if due then return math.min(Hits.STEPS[1], cast), "arrival", true end
        return math.min(Hits.STEPS[1], math.max(0, first - start)), "arrival", true
    end
    -- Nothing predicted inside the window. A hit lately (another enemy, or one whose timer is
    -- not known) still counts, exactly as before: a prediction never clears the hit memory.
    if SpellQueue._BeingHit(now) ~= true then
        if first then return 0, "arrival", false end
        return 0, "recent", false
    end
    return Hits.Expected(cast, Hits.Rate(now)), "recent", true
end

--- Would the list's longest cast (or one of `cast` seconds) started at the next press be hit?
--- The "being hit" condition of the lists (gate "hit") and its basis.
function SpellQueue._CastWouldBeHit(cast, now)
    now = now or GetTime()
    WindowReads(now)
    local _, why, hit = SpellQueue._ExpectedCastPushback(cast or gateCast, now)
    -- No prediction: the hit memory itself is the verdict, as it always was.
    if why == "recent" then return SpellQueue._BeingHit(now) == true, why end
    return hit, why
end
-- End of what is about to happen.

-- Pull by another: the pet or a group member engaged first, so combat began before the player
-- pressed anything. While the target attacks someone else and nothing hits the player, nothing
-- pushes a cast back, as before a pull, so the pre-pull opener still holds
-- (SpellQueue._IsForeverOpener): without this the first slot switched from the opener (a
-- warlock's Corruption) to the list's first instant the moment the pet's pull began combat, with
-- no press between. It ends at the player's first cast of any kind in combat (or a finished
-- harmful one before it), so a pet tanking the whole fight never lets hardcasts jump the list.
-- A buff or Life Tap between pulls is no attack.
-- Unknown at a reload in combat, which counts as attacked.
local attackedSinceFight = (InCombatLockdown ~= nil and InCombatLockdown() == true) or false

function SpellQueue.NoteFightEnded()
    attackedSinceFight = false
    SpellQueue._behindTarget = nil
end

--- The player started (`started`) or finished a cast. In combat any cast is the player joining in:
--- an area spell on the ground or around the player may not read as harmful. Out of combat only a
--- finished harmful cast counts, so a buff, Life Tap or a cast cancelled before the pull is not an
--- attack. A verdict that cannot be read counts as an attack.
function SpellQueue.NotePlayerCast(spellID, started)
    if not started then SpellQueue._NoteRangedPull(spellID) end
    if attackedSinceFight then return end
    if InCombatLockdown() then
        attackedSinceFight = true
        return
    end
    if started then return end
    if not (C_Spell and C_Spell.IsSpellHarmful) then
        attackedSinceFight = true
        return
    end
    local ok, harmful = pcall(C_Spell.IsSpellHarmful, spellID)
    if not ok or BlizzardAPI.IsSecretValue(harmful) or harmful ~= false then attackedSinceFight = true end
end

--- True while another's pull keeps the opener: the target attacks someone (confirmed) who is not
--- the player, the player is not being hit and has not attacked since the last fight. Every
--- unknown answers false.
function SpellQueue._IsPullByOther(now)
    if attackedSinceFight or not BlizzardAPI.IsForever() then return false end
    local ok, exists = pcall(UnitExists, "targettarget")
    if not ok or BlizzardAPI.IsSecretValue(exists) or exists ~= true then return false end
    if BlizzardAPI.SafeUnitIsUnit("targettarget", "player") ~= false then return false end
    return SpellQueue._BeingHit(now) == false
end

--- Is someone else of ours already fighting this ordinary target (a short group fight)? In combat
--- that is the build's own answer; before our combat begins the target must also read as fighting.
--- A pet's pull fought alone is not one. Every unknown answers false.
function SpellQueue._AllyFightBegun(b)
    if SpellQueue._shortGroupTarget ~= true then return false end
    if b.pullByOther == true then return true end
    if b.inCombat ~= false then return false end
    local ok, fighting = pcall(UnitAffectingCombat, "target")
    if not ok or BlizzardAPI.IsSecretValue(fighting) or fighting ~= true then return false end
    return SpellQueue._IsPullByOther(b.now)
end
-- End of pull by another.

-- The weapon the comparison chose against this target (in combat). It stays chosen while
-- its moment-to-moment reads waver; target change, leaving combat or a real exclusion ends it.
local weaponPhaseID
-- Mana was confirmed below the conserve threshold against this target. It stays so until combat
-- ends or the target changes (SpellQueue._ResetWeaponPhase), so a level hovering at the
-- threshold does not flip the filler back and forth.
local weaponManaLow

function SpellQueue._ResetWeaponPhase()
    weaponPhaseID, weaponManaLow = nil, nil
end

local EFFICIENCY_ATTACKS = {}   -- wand, Auto Shot, melee: SpellDB's toggle attacks, in its order
if SpellDB and SpellDB.TOGGLE_ATTACK_IDS then EFFICIENCY_ATTACKS = SpellDB.TOGGLE_ATTACK_IDS end

--- The toggle attack's row (SpellDB.GetToggleAttack), or nil.
local function ToggleAttack(id)
    if not (SpellDB and SpellDB.GetToggleAttack) then return nil end
    return SpellDB.GetToggleAttack(id)
end
local EFFICIENCY_SAFE_HEALTH_PCT = 80
local EFFICIENCY_DEFAULT_MANA_PCT = 40
local EFFICIENCY_DEFAULT_RECOVERY_SECONDS = 10
local efficiencyDetails = {}

local function EfficiencyRead(fn, ...)
    if not fn then return nil end
    local ok, value = pcall(fn, ...)
    if ok and not BlizzardAPI.IsSecretValue(value) then return value end
    return nil
end

local function EfficiencyFreeAttack(id, b)
    if SpellQueue.IsSpellBlacklisted(id, b.blacklist) then return false, "blacklisted" end
    if SpellQueue.IsCasterSuppressedPick(id, b.profile) then return false, "caster filler" end
    if EfficiencyRead(C_SpellBook.IsSpellKnown, id) ~= true then return false, "not learned or unknown" end
    if EfficiencyRead(BlizzardAPI.HasRequiredAttackWeapon, id) ~= true then
        return false, "required weapon missing or unknown"
    end
    if SpellQueue.IsHeldByHold(id) then return false, "held" end
    if EfficiencyRead(BlizzardAPI.IsSpellReady, id) ~= true then return false, "not ready or unknown" end
    if EfficiencyRead(BlizzardAPI.IsSpellUsable, id, false) ~= true then return false, "unusable or unknown" end
    if not (C_Spell and C_Spell.GetSpellPowerCost) then return false, "costs unavailable" end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, id)
    if not ok then return false, "costs denied" end
    if BlizzardAPI.IsSecretValue(costs) then return false, "costs secret" end
    -- The API documents nil for no resource cost as well as unknown spells;
    -- learned, ready and usable were confirmed above.
    if costs == nil then return true, "eligible" end
    if type(costs) ~= "table" then return false, "costs unknown" end
    for _, cost in ipairs(costs) do
        if BlizzardAPI.IsSecretValue(cost) or type(cost) ~= "table"
           or BlizzardAPI.IsSecretValue(cost.cost) or type(cost.cost) ~= "number"
           or cost.cost ~= 0 then return false, "not confirmed free" end
    end
    return true, "eligible"
end

local function EfficiencyCandidate(b)
    local mode = b.profile.efficiencyMode
    if mode == nil or mode == "off" then return nil, "off" end
    if mode ~= "solo" and mode ~= "always" then return nil, "invalid mode" end
    if SpellQueue._rotationIsCustom or b.contextOrder == "off" then return nil, "explicit order" end
    if not b.inCombat then return nil, "out of combat" end
    if b.ctxEnemies ~= 1 then return nil, "enemy count not exactly one" end
    if b.ctxArch == "aoe" or b.ctxArch == "cleave" then return nil, "multi-target context" end
    if EfficiencyRead(UnitExists, "target") ~= true
       or EfficiencyRead(UnitCanAttack, "player", "target") ~= true then return nil, "no confirmed hostile target" end
    if EfficiencyRead(BlizzardAPI.IsTargetBoss) ~= false then return nil, "boss or unknown" end
    if EfficiencyRead(UnitClassification, "target") ~= "normal" then return nil, "not a normal target" end
    if EfficiencyRead(UnitIsPVP, "player") ~= false
       or EfficiencyRead(UnitIsPVPFreeForAll, "player") ~= false
       or EfficiencyRead(UnitIsPlayer, "target") ~= false
       or EfficiencyRead(UnitPlayerControlled, "target") ~= false
       or EfficiencyRead(UnitIsDeadOrGhost, "player") ~= false
       or EfficiencyRead(UnitIsDeadOrGhost, "target") ~= false then return nil, "unsafe or unreadable units" end
    if mode == "solo" and (BlizzardAPI.IsGrouped() ~= false
       or EfficiencyRead(IsInInstance) ~= false) then return nil, "not solo open world" end
    if EfficiencyRead(BlizzardAPI.IsUnitHealthBelow, "player", EFFICIENCY_SAFE_HEALTH_PCT) ~= false then
        return nil, "health unsafe or unknown"
    end
    local pct = b.profile.efficiencyManaThreshold
    if pct == nil then pct = EFFICIENCY_DEFAULT_MANA_PCT end
    if type(pct) ~= "number" or not (pct >= 10 and pct <= 80) then return nil, "invalid mana threshold" end
    local seconds = b.profile.efficiencyRecoverySeconds
    if seconds == nil then seconds = EFFICIENCY_DEFAULT_RECOVERY_SECONDS end
    if type(seconds) ~= "number" or not (seconds >= 5 and seconds <= 60) then
        return nil, "invalid recovery threshold"
    end
    local full, source, baseFull = BlizzardAPI.GetManaRecoveryEstimate()
    lastCtx.efficiencyRecoverySource = source
    lastCtx.efficiencyFullSeconds, lastCtx.efficiencyBaseFullSeconds = full, baseFull
    if source == "no mana" then return nil, "no mana resource" end
    if b.ctxDying then
        lastCtx.efficiencyResourceDecision = "dying target"
    elseif source == "readable" then
        lastCtx.efficiencyResourceDecision = "recovery estimate"
        if full < seconds then return nil, "fast mana recovery" end
    elseif source == "no combat regeneration" then
        lastCtx.efficiencyResourceDecision = "no combat regeneration"
    else
        lastCtx.efficiencyResourceDecision = "mana threshold fallback"
        local below = EfficiencyRead(BlizzardAPI.IsUnitPowerBelow, "player", pct, Enum.PowerType.Mana)
        lastCtx.efficiencyManaBelow = below
        if below == false then return nil, "mana at or above threshold" end
        if below ~= true then return nil, "mana threshold unreadable" end
    end
    local lead = b.recommendedSpells[1]
    if not lead or lead <= 0 or syntheticProcs[lead] or not SpellDB or SpellDB.GetArch(lead) ~= "st"
       or not SpellDB.IsOffensiveSpell(lead) or not CostsMana(lead)
       or EfficiencyRead(BlizzardAPI.IsSpellProcced, lead) ~= false then return nil, "preserve leading ability" end
    -- Native rotation feeds can omit auto attacks. Learned/actionable checks,
    -- not rotation membership, establish whether a free finisher is available.
    local candidate, candidateRank, candidateRange, candidateWaiting
    wipe(efficiencyDetails)
    for _, id in ipairs(EFFICIENCY_ATTACKS) do
        local eligible, reason = EfficiencyFreeAttack(id, b)
        if eligible then
            local range = EfficiencyRead(BlizzardAPI.AbilityInRange, id, "target")
            local running
            if id == AUTO_ATTACK_SPELL then
                running = EfficiencyRead(C_Spell.IsCurrentSpell, id)
            else
                running = EfficiencyRead(C_Spell.IsAutoRepeatSpell, id)
            end
            local waiting = range == true and running == true
            local rangeText = "unknown"
            if range == true then rangeText = "in range"
            elseif range == false then rangeText = "out of range" end
            -- A running wand or Auto Shot is never displaced: starting melee would cancel it.
            -- Running melee still yields to an in-range ranged attack.
            local rank = 3
            if waiting and id == AUTO_ATTACK_SPELL then rank = 2
            elseif waiting then rank = 0
            elseif range == true then rank = 1
            elseif range == false then rank = 4 end
            reason = reason .. ": " .. rangeText
            if running == true then reason = reason .. ", running" end
            if not candidateRank or rank < candidateRank then
                candidate, candidateRank, candidateRange, candidateWaiting = id, rank, rangeText, waiting
            end
        end
        efficiencyDetails[#efficiencyDetails + 1] = id .. "=" .. reason
    end
    lastCtx.efficiencyCandidates = table.concat(efficiencyDetails, "; ")
    lastCtx.efficiencyRange = candidateRange
    if candidateWaiting then return candidate, "wait for auto attack" end
    if candidate then return candidate, "conserve mana" end
    return nil, "no confirmed free attack"
end

function SpellQueue._StageEfficiency(b)
    b.efficiencyWaiting = nil
    lastCtx.efficiencyManaBelow = nil
    lastCtx.efficiencyRecoverySource, lastCtx.efficiencyResourceDecision = nil, nil
    lastCtx.efficiencyFullSeconds, lastCtx.efficiencyBaseFullSeconds = nil, nil
    lastCtx.efficiencyCandidates, lastCtx.efficiencyRange = nil, nil
    local id, reason = EfficiencyCandidate(b)
    lastCtx.efficiencyReason, lastCtx.efficiencyID = reason, id
    if not id then return end
    b.efficiencyWaiting = reason == "wait for auto attack"
    if b.efficiencyWaiting then SpellQueue._waitSpell = id end   -- see SpellQueue.GetWaitSpell
    local queue = b.recommendedSpells
    if b.primarySpellID and queue[1] == b.primarySpellID then
        displacedPrimary[b.primarySpellID] = true
    end
    local position
    for i = 1, b.spellCount do
        if queue[i] == id then position = i; break end
    end
    local display = id
    if b.efficiencyWaiting then
        display = SpellQueue.WAIT_SENTINEL
    end
    PlaceQueueSpell(b, display, 1, position)
    b.addedSpellIDs[id] = true
end

--- The spell's current mana cost: 0 when it costs none, nil when any cost row is unreadable.
--- Not cached: free-cast effects (Clearcasting, Inner Focus) change it.
local function ManaCost(spellID)
    if not (C_Spell and C_Spell.GetSpellPowerCost) then return nil end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or BlizzardAPI.IsSecretValue(costs) or type(costs) ~= "table" then return nil end
    local total = 0
    for i = 1, #costs do
        local c = costs[i]
        if BlizzardAPI.IsSecretValue(c) or type(c) ~= "table" or BlizzardAPI.IsSecretValue(c.type) then
            return nil
        end
        if c.type == 0 then
            local cost = c.cost
            if BlizzardAPI.IsSecretValue(cost) or type(cost) ~= "number" or not (cost >= 0) then return nil end
            total = total + cost
        end
    end
    return total
end

local function HasRequiredStack(gates)
    for _, gate in ipairs(gates or {}) do
        if (gate.t == "stack" and gate.required) or (gate.g and HasRequiredStack(gate.g)) then return true end
    end
    return false
end

local NEAR_MELEE_HINT_SECONDS = 3

function SpellQueue._UpdateNearMeleeHint(b)
    local state, now = SpellQueue._nearMeleeState, b.now
    b.nearMeleeHint = false
    state.activityAt, state.source = nil, nil
    -- Every list reads it: the melee-unconfirmed sink relies on it.
    if not BlizzardAPI.IsForever() or not b.inCombat or not now
       or b.contextOrder == "off" or not b.sinkCooldowns
       or not IsLiveAttackableTarget()
       or PushbackRead(SpellDB.IsTargetWithin, 5) ~= nil then
        SpellQueue.ResetNearMeleeHint()
        return
    end
    for _, id in ipairs(EFFICIENCY_ATTACKS) do
        if id ~= AUTO_ATTACK_SPELL and PushbackRead(BlizzardAPI.IsSpellAvailable, id) == true then
            local info = PushbackRead(BlizzardAPI.GetCachedSpellInfo, id)
            if type(info) == "table"
               and not BlizzardAPI.IsSecretValue(info.minRange)
               and not BlizzardAPI.IsSecretValue(info.maxRange)
               and type(info.minRange) == "number" and info.minRange > 0
               and type(info.maxRange) == "number" and info.maxRange > info.minRange then
                local range = PushbackRead(BlizzardAPI.AbilityInRange, id)
                if type(range) ~= "boolean" then
                    SpellQueue.ResetNearMeleeHint()
                    SpellQueue._UseMeleeActivity(b, state, now)
                    return
                end
                if range == false and PushbackRead(SpellDB.IsTargetWithin, info.maxRange) == false then
                    SpellQueue.ResetNearMeleeHint()
                    return
                end
                if state.id ~= id then SpellQueue.ResetNearMeleeHint() end
                if range == true then
                    state.hintAt = nil
                elseif PushbackRead(SpellDB.IsTargetWithin, info.maxRange) == true
                   or ((state.inRange == true or state.hintAt ~= nil)
                       and state.observedAt and now >= state.observedAt
                       and now - state.observedAt <= NEAR_MELEE_HINT_SECONDS) then
                    -- Ordering cue only: this could also be a target retreating past maximum range.
                    state.hintAt = now
                else
                    state.hintAt = nil
                end
                state.id, state.inRange, state.observedAt = id, range, now
                if state.hintAt and now >= state.hintAt
                   and now - state.hintAt <= NEAR_MELEE_HINT_SECONDS then
                    b.nearMeleeHint = true
                    state.source = "shooting-range"
                end
                if range == false then SpellQueue._UseMeleeActivity(b, state, now) end
                return
            end
        end
    end
    SpellQueue.ResetNearMeleeHint()
    SpellQueue._UseMeleeActivity(b, state, now)
end

--- Recent melee activity keeps the near-melee hint (a module function: no closure per build).
function SpellQueue._UseMeleeActivity(b, state, now)
    local at = PushbackRead(BlizzardAPI.GetMeleeActivityTime)
    if type(at) == "number" and now >= at and now - at <= NEAR_MELEE_HINT_SECONDS then
        state.activityAt, state.source = at, "melee-activity"
        b.nearMeleeHint = true
    end
end

-- A ranged shot fired this recently was fired at a target in range: the game fires only then.
local SHOT_IN_RANGE_SECONDS = 0.5

--- Did the ranged weapon id just fire (within SHOT_IN_RANGE_SECONDS)?
local function JustFired(id, now)
    local toggle = ToggleAttack(id)
    if not (toggle and toggle.swing == 2) then return false end
    local start = BlizzardAPI.GetSwingWindow and BlizzardAPI.GetSwingWindow(2)
    return type(start) == "number" and now - start >= 0 and now - start <= SHOT_IN_RANGE_SECONDS
end

function SpellQueue._PrepareWeaponFillers(rotationList, b)
    local fillers = SpellQueue._weaponFillers
    wipe(fillers.ids)
    wipe(fillers.ranks)
    wipe(fillers.dps)
    fillers.count, fillers.leadRank = 0, nil
    b.weaponFillerID, b.weaponFillerDPS, b.weaponFillerRunning = nil, nil, nil
    lastCtx.weaponReason = "no eligible weapon comparison"
    lastCtx.weaponLead, lastCtx.weaponID, lastCtx.weaponSpellDPS, lastCtx.weaponDPS = nil, nil, nil, nil
    if not BlizzardAPI.IsForever() or SpellQueue._rotationIsCustom or b.contextOrder == "off"
       or b.spellCount ~= 0 or not (RotationImport and SpellDB and IsLiveAttackableTarget())
       or not BlizzardAPI.GetDirectSpellDPS or not BlizzardAPI.GetAutoAttackDPS
       or b.ctxArch == "aoe" or b.ctxArch == "cleave"
       or (b.inCombat and b.ctxEnemies ~= 1 and b.ctxEnemies ~= 0)
       or PushbackRead(BlizzardAPI.IsTargetBoss) ~= false
       or PushbackRead(UnitIsPlayer, "target") ~= false
       or PushbackRead(UnitPlayerControlled, "target") ~= false then return end
    if not b.inCombat and BlizzardAPI.RefreshDamageBaseline then BlizzardAPI.RefreshDamageBaseline() end
    local best, bestDPS, bestRunning
    if not b.inCombat then weaponPhaseID, weaponManaLow = nil, nil end
    -- Wand wins equal DPS; melee never asks the player to move into reach.
    local phasePending   -- the phase weapon passed every real exclusion but not its momentary reads
    for _, id in ipairs(EFFICIENCY_ATTACKS) do
        -- The phase weapon was confirmed in range against this target: a range read that is
        -- unknown for a moment does not drop it, nor one that reads out of range right after it
        -- fired (the wand's button reddened for a frame 34 ms after a shot, 2026-11-20 capture);
        -- out of range with no shot since does.
        local range = PushbackRead(BlizzardAPI.AbilityInRange, id)
        if not SpellQueue.IsSpellBlacklisted(id, b.blacklist)
           and PassesRotationFilters(id, b.profile, id)
           and PushbackRead(BlizzardAPI.IsSpellAvailable, id) == true
           and (range == true or (id == weaponPhaseID and (range == nil or JustFired(id, b.now or GetTime()))))
           and not (BlizzardAPI.IsSpellLoCLocked and BlizzardAPI.IsSpellLoCLocked(id))
           and not HeldByUserHold(id, id, true) then
            if id == weaponPhaseID then phasePending = true end
            local running = BlizzardAPI.RunningAutoSwing(id)
            local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
            if usable == true and not notEnough
               and (running == 0 or running == 2 or PushbackReady(id)) then
                if id == weaponPhaseID then phasePending = false end
                local dps = PushbackRead(BlizzardAPI.GetAutoAttackDPS, id, true)
                if type(dps) == "number" and dps > 0
                   and (not bestDPS or dps > bestDPS) then
                    best, bestDPS, bestRunning = id, dps, running
                end
            end
        end
    end
    -- The phase weapon still passes every real exclusion; only its moment-to-moment reads
    -- (usable, running, between shots) wavered, so it stays the choice for this target, even
    -- when another weapon is ready that moment: just after each wand shot Shoot reads a real
    -- cooldown, and melee in reach took slot 1 for one frame (2026-11-20 priest capture, twice,
    -- 26 and 35 ms after a shot). Another weapon takes over only by beating it when both read ready.
    if phasePending then
        local dps = PushbackRead(BlizzardAPI.GetAutoAttackDPS, weaponPhaseID, true)
        if type(dps) == "number" and dps > 0 then
            best, bestDPS, bestRunning = weaponPhaseID, dps, BlizzardAPI.RunningAutoSwing(weaponPhaseID)
        end
    end
    if b.inCombat and best then weaponPhaseID = best end
    lastCtx.weaponDPS = bestDPS
    if not best then lastCtx.weaponReason = "weapon unavailable or damage unknown"; return end
    if b.inCombat and b.ctxEnemies == 0 and bestRunning ~= 2 then return end
    -- A cast's cycle is its cast time (longer while being hit, for pushback) plus the time
    -- base regeneration needs to earn its mana back; the weapon spends none. An unreadable
    -- cost or regeneration rate leaves the mana part out, never estimated.
    -- While mana is confirmed at or above the conserve threshold a cast is priced on damage
    -- alone (pushback still counts): its mana is there to spend, and the spell leads when it
    -- is simply ahead. Below it, or with mana unreadable, the mana part and the margin apply.
    local pct = b.profile.efficiencyManaThreshold
    if type(pct) ~= "number" or not (pct >= 10 and pct <= 80) then pct = EFFICIENCY_DEFAULT_MANA_PCT end
    local below = PushbackRead(BlizzardAPI.IsUnitPowerBelow, "player", pct, Enum.PowerType.Mana)
    if below == true and b.inCombat then weaponManaLow = true end
    fillers.manaPlenty = below == false and not weaponManaLow
    local hitRate = Hits.Rate(b.now)
    local regen = not fillers.manaPlenty and BlizzardAPI.GetBaselineManaRegen and BlizzardAPI.GetBaselineManaRegen()
    local bestToggle = ToggleAttack(best)
    local instantStops = bestToggle ~= nil and bestToggle.instantStops == true
    for _, source in ipairs(rotationList) do
        if type(source) == "number" and source > 0 then
            local id = BlizzardAPI.GetDisplaySpellID(source)
            if id and SpellDB.GetArch and SpellDB.GetArch(id) == "st"
               and not SpellDB.IsTargetDot(id) and not SpellDB.IsChanneled(id) then
                -- base: the cast time, never shorter than the spell's own GCD (an instant counts
                -- one GCD); pushback lengthens only the cast part.
                local dps = PushbackRead(BlizzardAPI.GetDirectSpellDPS, id, nil, true)
                local base, cast
                if dps and BlizzardAPI.GetSpellCycleSeconds then
                    base, cast = BlizzardAPI.GetSpellCycleSeconds(id)
                end
                -- Net damage: melee swings and Auto Shot keep going through an instant, so an
                -- instant is not their alternative and keeps the list's order. A cast delays them,
                -- and the wand stops for any cast and its global cooldown: those are weighed.
                if base and cast == 0 and not instantStops then base = nil end
                if base then
                    local cycle = base
                    if cast > 0 then cycle = cycle + (SpellQueue._ExpectedCastPushback(cast, b.now)) end
                    local cost = regen and ManaCost(id)
                    if cost then cycle = cycle + cost / regen end
                    fillers.dps[id] = dps * base / cycle
                end
            end
        end
    end
    lastCtx.weaponHitRate, lastCtx.weaponManaRegen = hitRate, regen
    if not next(fillers.dps) then lastCtx.weaponReason = "no comparable spell filler"; return end
    b.weaponFillerID, b.weaponFillerDPS = best, bestDPS
    b.weaponFillerRunning = bestRunning
end

--- Does the comparable cast id beat the chosen weapon this build: with mana to spare, by being
--- ahead at all; conserving, by at least 20%? nil when id is not a comparable cast or no weapon.
function SpellQueue._SpellBeatsWeapon(id, b)
    local fillers = SpellQueue._weaponFillers
    local dps = fillers.dps[id]
    if not (dps and b.weaponFillerID and b.weaponFillerDPS) then return nil end
    if fillers.manaPlenty then return dps > b.weaponFillerDPS end
    return dps >= b.weaponFillerDPS * 1.20
end

function SpellQueue._AddWeaponFiller(id, rank, ready, rec, b)
    local auto = ToggleAttack(id) ~= nil
    local fillers = SpellQueue._weaponFillers
    local dps = fillers.dps[id]
    if not auto and not rec and RotationImport.GetEntry then rec = RotationImport.GetEntry(id, b.simcCtx) end
    if not auto and (not dps or syntheticProcs[id]
       or PushbackRead(BlizzardAPI.IsSpellProcced, id) ~= false
       or (rec and HasRequiredStack(rec.gates))) then return false end
    if not ready and BlizzardAPI.RunningAutoSwing(id) == nil
       and not (b.weaponFillerRunning == 2 and RotationImport.GetPushbackDamageCooldown
                and RotationImport.GetPushbackDamageCooldown(id) == 0) then return false end
    local score = LEAD_BARRED_PENALTY + rank
    if auto then
        score = 2 * LEAD_BARRED_PENALTY + rank
        if id == b.weaponFillerID then score = LEAD_BARRED_PENALTY end
    else
        if SpellQueue._SpellBeatsWeapon(id, b) then score = rank end
        if not fillers.leadRank or rank < fillers.leadRank then
            fillers.leadRank = rank
            lastCtx.weaponLead, lastCtx.weaponSpellDPS = id, dps
        end
    end
    fillers.count = fillers.count + 1
    fillers.ids[fillers.count], fillers.ranks[fillers.count] = id, score
    return true
end

-- A short-cooldown interrupt that also deals damage (Earth Shock) is reserved for interrupting,
-- so the automatic queue leaves it out. It may fill as damage only where holding it buys
-- nothing: outside instances, on a live non-elite creature that is not casting and has not
-- cast since it was selected. Every unknown read keeps it reserved.
local FREE_INTERRUPT_TARGETS = { normal = true, rare = true, trivial = true, minus = true }

function SpellQueue._InterruptFreeForDamage(spellID)
    if not (BlizzardAPI.IsForever() and SpellDB and SpellDB.IsInterruptTypeSpell and RotationImport
            and RotationImport.GetPushbackDamageCooldown and BlizzardAPI.GetTargetCastInterruptState
            and BlizzardAPI.HasTargetCastSinceSelected) then return false end
    if SpellDB.IsInterruptTypeSpell(spellID) ~= true then return false end
    local cooldown = RotationImport.GetPushbackDamageCooldown(spellID)
    if not cooldown or cooldown >= 10 then return false end
    -- The event-cached reads first: they cost nothing, the unit reads below each a call.
    if BlizzardAPI.GetTargetCastInterruptState() ~= false
       or BlizzardAPI.HasTargetCastSinceSelected() ~= false then
        return false
    end
    if not IsLiveAttackableTarget() then return false end
    if PushbackRead(IsInInstance) ~= false
       or PushbackRead(UnitIsPlayer, "target") ~= false
       or PushbackRead(UnitPlayerControlled, "target") ~= false
       or PushbackRead(BlizzardAPI.IsTargetBoss) ~= false
       or FREE_INTERRUPT_TARGETS[PushbackRead(UnitClassification, "target") or ""] ~= true then
        return false
    end
    return true
end

--- Can this be pressed right now: off cooldown, usable, affordable and not out of range?
--- Only plain positive answers count.
function SpellQueue._PressableNow(id)
    if BlizzardAPI.IsSpellReady(id) ~= true then return false end
    local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
    if usable ~= true or notEnough == true then return false end
    return BlizzardAPI.AbilityInRange(id) ~= false
end

-- A target that holds its range (a caster or an archer) is never slowed into melee, so an
-- attack whose extra value is its slow (Frostbolt) is worth less than a stronger one that does
-- not slow (Fireball). Evidence only, per target (by GUID, measured plain in Forever's open world;
-- a secret one is no evidence), in combat: the target
-- casting while out of melee reach, or a lone target the threat read confirms is attacking the
-- player still hitting them from out of reach after a few seconds. A hit alone is no evidence:
-- another mob may have landed it. A target that reaches melee, or no evidence, keeps the list's
-- own order: the slow is what a melee mob closing on a ranged player is worth slowing for.
local HOLD_RANGE_AFTER = 3
local holdGUID, holdSince, holdConfirmed

-- From the cast events: the client keeps an enemy cast's name secret, in combat and out
-- (measured on build 70245), so reading it would never see one.
local function TargetCasting()
    return BlizzardAPI.GetTargetCastInterruptState ~= nil
        and BlizzardAPI.GetTargetCastInterruptState() == true
end

function SpellQueue._TargetHoldsRange(b)
    if not b.inCombat then holdGUID, holdSince, holdConfirmed = nil, nil, false; return false end
    local ok, guid = pcall(UnitGUID, "target")
    if not ok or BlizzardAPI.IsSecretValue(guid) or type(guid) ~= "string" then return false end
    if guid ~= holdGUID then holdGUID, holdSince, holdConfirmed = guid, b.now, false end
    local within = SpellDB.IsTargetWithin and SpellDB.IsTargetWithin(5)
    if within == true then
        holdSince, holdConfirmed = b.now, false
        return false
    end
    if within == false and not holdConfirmed then
        if TargetCasting() then
            holdConfirmed = true
        elseif b.ctxEnemies == 1 and b.now - holdSince >= HOLD_RANGE_AFTER and SpellQueue._BeingHit(b.now)
           and PushbackRead(UnitDetailedThreatSituation, "player", "target") == true then
            holdConfirmed = true
        end
    end
    return holdConfirmed
end

--- Whole damage per second of one cast (its hit plus any damage over time that follows), from
--- the data model: nil when unknown.
local function WholeSpellDPS(id)
    local hit = PushbackRead(BlizzardAPI.GetDirectSpellHit, id, nil, true)
    local cycle = BlizzardAPI.GetSpellCycleSeconds and BlizzardAPI.GetSpellCycleSeconds(id)
    if type(hit) ~= "number" or type(cycle) ~= "number" or cycle <= 0 then return nil end
    return hit / cycle
end

--- A spell the tree names but does not itself rank in this context: no entry here, or one its
--- own "known" condition bars for good (Fireball on the Frost list once Frostbolt is learned).
--- An entry the list does rank keeps the list's order. The list stays closed: a spell the tree
--- names nowhere (another tree's attack) or drops on purpose is never chosen here.
--- Not SpellQueue._IsLeftOut: it leaves a barred entry out, and that entry is this stage's pick.
local function Unranked(id, b)
    if not (RotationImport and RotationImport.GetEntry) then return true end
    if RotationImport.IsNamed and not RotationImport.IsNamed(id) then return false end
    if RotationImport.IsLeftOut and RotationImport.IsLeftOut(id, b.simcCtx) then return false end
    local rec = RotationImport.GetEntry(id, b.simcCtx)
    if not rec then return true end
    return RotationImport.IsBarredByKnown ~= nil and RotationImport.IsBarredByKnown(rec)
end

--- Against a target holding its range, the first slowing attack in the queue gives its place to
--- the strongest pool attack that does not slow and the list does not rank here (Unranked; the
--- list's own order stands when it ranks both), ready, castable and in range now.
function SpellQueue._StageRangedFiller(b, rotationList)
    lastCtx.holdsRange, lastCtx.rangedSwap = nil, nil
    -- "Exactly as written" keeps the list's order, as every other ordering stage does.
    if not BlizzardAPI.IsForever() or SpellQueue._rotationIsCustom or b.spellCount == 0
       or b.contextOrder == "off"
       or not (SpellDB.IsSlowingAttack and BlizzardAPI.GetDirectSpellHit and rotationList) then return end
    local holds = SpellQueue._TargetHoldsRange(b)
    lastCtx.holdsRange = holds
    if not holds then return end
    local queue = b.recommendedSpells
    local slowAt
    for i = 1, b.spellCount do
        local id = queue[i]
        if type(id) == "number" and id > 0 and not sunkSet[id] and SpellDB.IsSlowingAttack(id) then
            slowAt = i
            break
        end
    end
    if not slowAt then return end
    local slowDPS = WholeSpellDPS(queue[slowAt])
    if not slowDPS then return end
    local best, bestDPS
    for _, source in ipairs(rotationList) do
        local id = type(source) == "number" and source > 0 and BlizzardAPI.GetDisplaySpellID(source)
        if id and not SpellDB.IsSlowingAttack(id) and Unranked(id, b)
           and not SpellQueue.IsSpellBlacklisted(id, b.blacklist)
           and PassesRotationFilters(id, b.profile, source) and not HeldByUserHold(id, id, true)
           and PushbackReady(id) and PushbackRead(BlizzardAPI.AbilityInRange, id) == true then
            local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
            local dps = usable == true and not notEnough and WholeSpellDPS(id)
            if dps and dps > slowDPS and (not bestDPS or dps > bestDPS) then best, bestDPS = id, dps end
        end
    end
    if not best then return end
    -- The slow attack heads the queue only because a running weapon out-damages it (a wait
    -- will stand there): the swap may take that place only by beating the weapon too.
    -- Otherwise casting it stops the wand, the weapon leads again, and slot 1 flips per press.
    if slowAt == 1 and b.toggleLeadWait and queue[1] == b.toggleLeadNext
       and SpellQueue._SpellBeatsWeapon(best, b) ~= true then return end
    -- Out of its old place, then into the slow attack's.
    for i = 1, b.spellCount do
        if queue[i] == best then
            for k = i, b.spellCount - 1 do queue[k] = queue[k + 1] end
            queue[b.spellCount] = nil
            b.spellCount = b.spellCount - 1
            if i < slowAt then slowAt = slowAt - 1 end
            break
        end
    end
    PlaceQueueSpell(b, best, slowAt)
    lastCtx.rangedSwap = best
end

-- Sort keys for the slot 2 forecast (SpellQueue._StageNextPress).
-- Both sides of the comparison are the walk's own sort keys (list rank within its context
-- bucket, plus its penalties), never the bare list index. The weapon comparison is appended
-- after every normal entry, so a score in it keys above any of theirs.
local function FillerKey(score)
    return 4 * LEAD_BARRED_PENALTY + score
end

--- Where a wait held only by its cooldown will sort once ready: a comparable cast joins the
--- weapon comparison (ahead of the weapon only when it beats it), anything else, a lead-barred
--- entry included, the normal bucket.
local function ReadyRank(id, rank, b)
    local beats = SpellQueue._SpellBeatsWeapon(id, b)
    if beats == nil or rank >= LEAD_BARRED_PENALTY then return rank end
    if beats then return FillerKey(rank) end
    return FillerKey(LEAD_BARRED_PENALTY + rank)
end

--- Slot 2's own sort key. An entry whose key is not known here (a proc, a wait on a condition)
--- is never displaced by the forecast; an unlisted one always can be.
local function ForecastRank(id, b)
    local rank = SpellQueue._cooldownRank[id]
    if rank then return ReadyRank(id, rank, b) end
    if id == b.weaponFillerID then return FillerKey(LEAD_BARRED_PENALTY) end
    local fillers = SpellQueue._weaponFillers
    for i = 1, fillers.count or 0 do
        if fillers.ids[i] == id then return FillerKey(fillers.ranks[i]) end
    end
    rank = SpellQueue._placedRank[id] or SpellQueue._waitRank[id]
    if rank then return rank end
    if not (RotationImport and RotationImport.GetEntry and RotationImport.GetEntry(id, b.simcCtx)) then
        return math.huge
    end
    return -math.huge
end

--- The opener on a fresh target: the best-ranked queued entry whose condition is its own debuff
--- missing from the target (Shadow Word: Pain), ready within two GCDs, and where it sits.
local function FreshTargetOpener(b)
    local queue, best, bestAt, bestRank = b.recommendedSpells, nil, nil, nil
    for i = 2, b.spellCount do
        local id = queue[i]
        local rec = type(id) == "number" and id > 0 and RotationImport.GetEntry(id, b.simcCtx)
        if rec and rec.gates and (not bestRank or rec.rank < bestRank) then
            local base = RotationImport.RankBase(id)
            for _, g in ipairs(rec.gates) do
                if g.t == "debuff" and g.neg and g.id and RotationImport.RankBase(g.id) == base then
                    if BlizzardAPI.CooldownEndsWithin(id, 2 * SpellQueue._OneGCD()) ~= false then
                        best, bestAt, bestRank = id, i, rec.rank
                    end
                    break
                end
            end
        end
    end
    return best, bestAt
end

--- Slot 2 forecasts the next press: what will lead once the player can act again after
--- pressing slot 1, which is after any GCD running now plus the longer of slot 1's cast and a
--- GCD. A spell waiting only on its cooldown that will be ready by then, and that the queue
--- ranks above slot 2's choice, takes slot 2; against a weapon in slot 2 it must also beat the
--- weapon by the comparison's own rule. Slot 1 is untouched. (2026-11-20 captures: slot 2
--- named the next press on 40 of 55 presses of slot 1; 9 misses were Mind Blast ending its
--- cooldown during Smite's cast while slot 2 showed the wand.)
function SpellQueue._StageNextPress(b)
    lastCtx.nextPressID = nil
    if not BlizzardAPI.IsForever() or SpellQueue._rotationIsCustom or b.contextOrder == "off"
       or (b.spellCount or 0) < 2 or not BlizzardAPI.CooldownEndsWithin
       or not (RotationImport and RotationImport.GetEntry and RotationImport.RankBase) then return end
    local queue = b.recommendedSpells
    -- Closing on the target (its execute range) with another enemy engaged: the next lead comes
    -- after the kill, the opener on a fresh target. Slot 2 names it so the change is expected;
    -- it never asks for a target switch, the kill makes it. (2026-11-20/22 captures: 38 of 224
    -- first-slot changes were Shadow Word: Pain leading on the next mob right after a kill.)
    if b.inCombat and b.ctxExecute == true and (b.ctxEnemies or 0) >= 2 then
        local opener, at = FreshTargetOpener(b)
        if opener then
            if at > 2 then PlaceQueueSpell(b, opener, 2, at) end
            lastCtx.nextPressID, b.nextPressID = opener, opener
            return
        end
    end
    if b.spellCount < 3 then return end
    local lead, second = queue[1], queue[2]
    if type(lead) ~= "number" or lead <= 0 or sunkSet[lead] or type(second) ~= "number" or second <= 0 then return end
    local best, bestAt, bestRank = nil, nil, ForecastRank(second, b)
    local horizon
    for i = 3, b.spellCount do
        local id = queue[i]
        local rank = type(id) == "number" and SpellQueue._cooldownRank[id]
        if rank then rank = ReadyRank(id, rank, b) end
        if rank and rank < bestRank then
            if not horizon then
                local cast = BlizzardAPI.GetCastSeconds and BlizzardAPI.GetCastSeconds(lead) or 0
                horizon = BlizzardAPI.GetGCDRemaining(b.now) + math.max(SpellQueue._OneGCD(), cast)
            end
            if BlizzardAPI.CooldownEndsWithin(id, horizon) == true then best, bestAt, bestRank = id, i, rank end
        end
    end
    if not best then return end
    PlaceQueueSpell(b, best, 2, bestAt)
    lastCtx.nextPressID, b.nextPressID = best, best
end

-- Attacks from behind (Backstab, Shred): the client tells nobody which way an enemy faces, and an
-- enemy that stops attacking you has not turned its back (2026-12-28 capture: 6 of 7 "must be
-- behind" errors came while the target was on someone else, up to 2 seconds of presses each time).
-- So such an attack has to be proven before it leads. SpellQueue._behindTarget is set when one
-- lands and cleared when the target looks at you, when the game says you are not behind it, on a
-- new target and when the fight ends. Until then the attack from the front leads, and the one from
-- behind stands second with the word "flank" on it: get behind the target, then press this. Being
-- wrong costs one weaker attack.

--- The player's cast succeeded. A rear attack that landed out of any exemption proves the position.
function SpellQueue.NoteRearAttack(spellID)
    if BlizzardAPI.IsSecretValue(spellID) or type(spellID) ~= "number" then return end
    local requirement = SpellDB.GetForeverRearRequirement(spellID)
    if not requirement then return end
    if requirement.talent and PushbackRead(C_SpellBook.IsSpellKnown, requirement.talent) ~= false then return end
    if requirement.aura and BlizzardAPI.IsBuffWindowActive(requirement.aura) then return end
    SpellQueue._behindTarget = true
end

--- The game's red error text. Returns true when it says you are not behind the target and the queue
--- had you there. Compared with the client's own string, so it holds in every language.
function SpellQueue.NoteErrorText(text)
    if not SpellQueue._behindTarget or BlizzardAPI.IsSecretValue(text) then return false end
    local notBehind = _G.SPELL_FAILED_NOT_BEHIND
    if type(notBehind) ~= "string" or text ~= notBehind then return false end
    SpellQueue._behindTarget = nil
    return true
end

--- Slot 2 names the attack from behind that would lead if you were there. Only then: behind a
--- better press (Rake, Rip) there is nothing to move for yet.
function SpellQueue._StageFlank(b)
    SpellQueue._flankShown = nil
    if not b.flankID or b.maxIcons < 2 then return end
    local lead = b.recommendedSpells[1]
    if type(lead) ~= "number" or lead <= 0 then return end
    local rank = SpellQueue._placedRank[lead] or SpellQueue._waitRank[lead] or SpellQueue._cooldownRank[lead]
    if rank and rank < 0 then rank = rank + LEAD_BARRED_PENALTY end   -- a pull cue's lift is no list rank
    if not rank and SpellQueue._procRank[lead] then rank = SpellQueue._procRank[lead] - LEAD_BARRED_PENALTY end
    if not rank or b.flankRank >= rank then return end
    local at   -- already in the queue's tail when pinned
    for i = 2, b.spellCount do
        if b.recommendedSpells[i] == b.flankID then at = i; break end
    end
    PlaceQueueSpell(b, b.flankID, 2, at)
    sunkSet[b.flankID] = sunkSet[lead]   -- while the lead only waits, so does this: WAIT still leads
    SpellQueue._flankShown = b.flankID
end

--- Does the display tag this queued spell "flank"?
function SpellQueue.NeedsFlank(spellID)
    return spellID ~= nil and spellID == SpellQueue._flankShown
end
-- End of attacks from behind.

-- A next-swing attack (Heroic Strike) costs no global cooldown: queued now, it lands on the
-- coming swing and the GCD ability is still pressed the moment it is ready. So a lead that cannot
-- be pressed yet (a wait, or a cooldown or cost due by the next press kept in place by the
-- "soon" rules) does not hold slot 1 over a next-swing attack that is either pressable now or
-- already queued; a queued one is in progress, the next thing that happens, shown with its swing
-- timer.
-- It moves up to slot 1 and the waiting lead follows it.
function SpellQueue._StageSwingPress(b)
    if not (b.inCombat and BlizzardAPI.IsForever() and SpellDB and SpellDB.NEXT_SWING_SPELLS) then return end
    local queue, count = b.recommendedSpells, b.spellCount or 0
    local lead = queue[1]
    if type(lead) ~= "number" or lead <= 0 or SpellDB.NEXT_SWING_SPELLS[lead] then return end
    local pressable = SpellQueue._PressableNow(lead)
    local queuedID = b.queuedSwingID
    if queuedID then
        for j = 2, count do
            if queue[j] == queuedID then queuedID = nil; break end
        end
        -- Cut off the end of a full queue: it comes back in, first unless the lead can be
        -- pressed during the swing. One the walk did not accept (hidden, an inactive set, left
        -- out of the list) stays out, and a pressable lead is never replaced. Either way no
        -- other next-swing attack moves up: pressing it would only replace the queued one.
        if queuedID then
            if b.addedSpellIDs[queuedID] then
                if not pressable then
                    PlaceQueueSpell(b, queuedID, 1)
                elseif b.maxIcons >= 2 then
                    PlaceQueueSpell(b, queuedID, 2)
                end
            end
            return
        end
    end
    if count < 2 or pressable then return end
    for j = 2, count do
        local id = queue[j]
        if type(id) == "number" and SpellDB.NEXT_SWING_SPELLS[id] then
            local queued = BlizzardAPI.RunningAutoSwing(id) == 0
            if queued or (not sunkSet[id] and SpellQueue._PressableNow(id)) then
                for k = j, 2, -1 do queue[k] = queue[k - 1] end
                queue[1] = id
                return
            end
        end
    end
end

-- Look-ahead: a spell that carries the player to the target (SpellDB.LandsAtTarget: Charge,
-- Intercept, Feral Charge) means melee reach is coming. From our own successful cast until the
-- real melee reading confirms arrival, the target changes, or LANDING_WINDOW passes, the queue
-- orders melee abilities as they will rank on arrival instead of reshuffling as we land.
-- Ordering only: range tints still show the game's own reading. A target change is the
-- PLAYER_TARGET_CHANGED event (SpellQueue.OnTargetChanged), not a GUID comparison: the target's
-- GUID can be secret in combat (plain in Forever's open world, unverified in instances), and the
-- charge itself starts that combat.
local landing = {}
local LANDING_WINDOW = 3

function SpellQueue.NoteLandingCast(spellID)
    if not (SpellDB and SpellDB.LandsAtTarget and SpellDB.LandsAtTarget(spellID)) then return end
    landing.at = GetTime()
    -- What the carrier pays on arrival (Charge: rage), from the spell data.
    landing.gainType, landing.gain = nil, nil
    if SpellDB.GetEnergize then landing.gainType, landing.gain = SpellDB.GetEnergize(spellID) end
end

--- A resource gain due on landing, while the carrier is in flight: amount of powerType, or nil.
function SpellQueue._PendingGain(powerType, now)
    if landing.gainType ~= powerType or not SpellQueue._LandingInFlight(now) then return nil end
    return landing.gain
end

--- The look-ahead ends: the target changed (SpellQueue.OnTargetChanged), or it is spent.
function SpellQueue._ClearLanding()
    landing.at, landing.gainType, landing.gain = nil, nil, nil
end

function SpellQueue._LandingInFlight(now)
    local at = landing.at
    if not at then return false end
    if not now or now < at or now - at > LANDING_WINDOW
       or (SpellDB.IsTargetWithin and SpellDB.IsTargetWithin(5) == true) then
        SpellQueue._ClearLanding()
        return false
    end
    return true
end

--- A melee-reach ability: Attack or a next-swing attack, or one whose range the client reports
--- as melee (no maximum, or 5 yards or less). Ranged spells keep their own reading.
function SpellQueue._IsMeleeReach(spellID)
    if BlizzardAPI.IsMeleeSwingSpell and BlizzardAPI.IsMeleeSwingSpell(spellID) then return true end
    local info = BlizzardAPI.GetCachedSpellInfo and BlizzardAPI.GetCachedSpellInfo(spellID)
    if type(info) ~= "table" then return false end
    local maxRange = info.maxRange
    if BlizzardAPI.IsSecretValue(maxRange) then return false end
    return maxRange == nil or (type(maxRange) == "number" and maxRange <= 5)
end

-- The pull from range. Before a fight a closer that only moves the player (Dash, Sprint) waits behind
-- an attack that is ready and already reaches: that starts the fight and the enemy does the running,
-- where Dash would spend a long cooldown. When the enemy is confirmed out of melee and no attack on
-- offer reaches (Claw does not, and a bear before a pull has no rage for any), one the list holds only
-- as a slow payoff (Faerie Fire on an ordinary enemy) is the pull:
-- nothing else can be pressed, so its global cooldown displaces nothing (2026-12-25 capture, level
-- 21 cat: it was left off the queue at range and pressed by hand). A closer that carries the player
-- in (Charge) still leads.
function SpellQueue._StageReachingPull(b)
    local queue, closer = b.recommendedSpells, b.movingCloser
    if b.inCombat == false and BlizzardAPI.IsForever() and not SpellQueue._rotationIsCustom
       and b.contextOrder ~= "off" and IsLiveAttackableTarget() then
        local first = 1
        if closer and queue[1] == closer then first = 2 end
        local pullAt, outOfReachAt, unknown
        for i = first, b.spellCount do
            local id = queue[i]
            if type(id) == "number" and id > 0 and not sunkSet[id]
               and PushbackRead(C_Spell.IsSpellHarmful, id) == true then
                local reach = PushbackRead(BlizzardAPI.AbilityInRange, id)
                if reach == true then
                    pullAt = i
                    break
                elseif reach == false then
                    outOfReachAt = outOfReachAt or i
                else
                    unknown = true
                end
            end
        end
        local heldPull = b.heldPullID
        if heldPull and b.ctxOutOfMelee == true and not (pullAt or unknown)
           and PushbackRead(C_Spell.IsSpellHarmful, heldPull) == true then
            pullAt = outOfReachAt or first
            local position
            for i = first, b.spellCount do
                if queue[i] == heldPull then position = i; break end
            end
            sunkSet[heldPull] = nil
            PlaceQueueSpell(b, heldPull, pullAt, position)
        end
        if first == 2 and pullAt then
            for i = 1, pullAt - 1 do queue[i] = queue[i + 1] end
            queue[pullAt] = closer
        end
    end
    if closer then
        b.maxIcons = b.maxIcons - 1
        while b.spellCount > b.maxIcons do
            queue[b.spellCount] = nil
            b.spellCount = b.spellCount - 1
        end
    end
end

-- After the player's own pull from range the enemy runs to them, so a closer that only moves the
-- player has nothing to close (_StageGapCloser does not offer it), unless it runs at someone else.
local RUN_IN_SECONDS = 4      -- 30 yards at a running enemy's 7 to 8 yards a second
local PULL_AND_TARGET = 0.5   -- one macro press casts and targets: that target change is the pull's own
local rangedPullAt

--- The player finished a harmful cast: a pull from range when no fight was on.
function SpellQueue._NoteRangedPull(spellID)
    if InCombatLockdown() or not (C_Spell and C_Spell.IsSpellHarmful) then return end
    if PushbackRead(C_Spell.IsSpellHarmful, spellID) ~= true or SpellQueue._IsMeleeReach(spellID)
       or (SpellDB.LandsAtTarget and SpellDB.LandsAtTarget(spellID)) then return end
    rangedPullAt = GetTime()
end

--- A new target: the enemy running in was the last one.
function SpellQueue._ClearRunIn()
    if not Recent(rangedPullAt, GetTime(), PULL_AND_TARGET) then rangedPullAt = nil end
end

function SpellQueue._EnemyRunsIn(now)
    if not Recent(rangedPullAt, now, RUN_IN_SECONDS) then return false end
    return not (PushbackRead(UnitExists, "targettarget") == true
        and BlizzardAPI.SafeUnitIsUnit("targettarget", "player") == false)
end
