-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: KillTime - how long the current target will likely take to kill (WoW Forever).
--
-- DISPLAY ONLY: shown in /jac why and the diagnostic capture; no queue rule reads it yet
-- (Documentation/KILL_TIME_ESTIMATE_PLAN.md, INSIGNIFICANT_TARGET_PLAN.md).
--
-- The estimate is an inference from plain reads only, never health: the target's level and
-- classification, the player's level and group state, and the player's own recorded kills.
--   * Typical even-level kill (Tref): the median of this character's recent solo kills of
--     regular mobs with one enemy engaged, each normalized to an even-level kill; until
--     MIN_SAMPLES exist, PRIOR_SECONDS. Kept per character, reset when the level band or the
--     Forever talent tree changes (gear and talents move it).
--   * At level gap g (mob minus player, at most 0) a kill takes exp(slope * g) of Tref, slope
--     from Data/Forever/KillTime.lua (client creature health, scaled to recorded kills).
--   * Kill times spread lognormally around that (SIGMA, from the recorded kills).
--   * Insignificant: a kill expected to take at most a quarter of an even one.
-- Unknown (nil) whenever an input is: a non-regular target (elite, boss), a group, an unread
-- level or classification.
local KillTime = LibStub:NewLibrary("JustAC-KillTime", 1)
if not KillTime then return end

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local SpellDB = LibStub("JustAC-SpellDB", true)

local GetTime = GetTime
local pcall = pcall
local math_exp, math_log, math_sqrt, math_min, math_floor = math.exp, math.log, math.sqrt, math.min, math.floor
local UnitExists, UnitCanAttack, UnitIsDead, UnitIsPlayer = UnitExists, UnitCanAttack, UnitIsDead, UnitIsPlayer
local UnitClassification, UnitLevel, UnitGUID = UnitClassification, UnitLevel, UnitGUID
local UnitAffectingCombat = UnitAffectingCombat

local SIGMA = 0.46                 -- spread of recorded solo kills around the fit (2026-12-01)
local PRIOR_SECONDS = 17           -- typical even-level kill before any are learned (the plan's prior)
local MIN_SAMPLES, MAX_SAMPLES = 5, 20
local LEVEL_BAND = 5               -- learned kills reset every five player levels
local INSIGNIFICANT_SHARE = 0.25   -- a quarter of an even kill
local ENGAGED_CAP = 16
local REGULAR = { normal = true, rare = true, trivial = true, minus = true }

KillTime.SIGMA, KillTime.PRIOR_SECONDS, KillTime.MIN_SAMPLES = SIGMA, PRIOR_SECONDS, MIN_SAMPLES
KillTime.INSIGNIFICANT_SHARE = INSIGNIFICANT_SHARE

local function IsSecret(v)
    return BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(v) or false
end

--- A plain result of fn(...), or nil when the call fails or the result is secret.
local function Plain(fn, ...)
    if not fn then return nil end
    local ok, v = pcall(fn, ...)
    if not ok or IsSecret(v) then return nil end
    return v
end

local function Solo()
    return BlizzardAPI and BlizzardAPI.IsGrouped and BlizzardAPI.IsGrouped() == false
end

--- More than one enemy engaged (a pack): true, false, or nil when the count cannot tell.
local function Pack()
    local n = BlizzardAPI and Plain(BlizzardAPI.GetEngagedEnemyCount)
    if type(n) ~= "number" or n < 1 then return nil end
    return n > 1
end

function KillTime.Slope(level)
    local t = SpellDB and SpellDB.KILL_TIME_SLOPE
    return t and t[level] or nil
end

--- Level gap and player level for a regular, live, hostile NPC unit; nil otherwise or unknown.
local function ReadUnit(unit)
    if Plain(UnitExists, unit) ~= true or Plain(UnitCanAttack, "player", unit) ~= true then return nil end
    if Plain(UnitIsDead, unit) ~= false or Plain(UnitIsPlayer, unit) ~= false then return nil end
    if not REGULAR[Plain(UnitClassification, unit) or ""] then return nil end
    local mob, me = Plain(UnitLevel, unit), Plain(UnitLevel, "player")
    if type(mob) ~= "number" or mob < 1 or type(me) ~= "number" or me < 1 then return nil end
    return mob - me, me
end

local function CurrentTree()
    local RI = LibStub("JustAC-RotationImport", true)
    -- By talent tree, not by the list followed: a druid's list changes with every shapeshift, and
    -- the learned kills would start over each time.
    local tree = RI and RI.GetTalentTree and Plain(RI.GetTalentTree)
    if type(tree) == "string" then return RI.ParentTree and RI.ParentTree(tree) or tree end
    return nil
end

--- This character's learned kills (created or reset as needed), or nil when unreadable.
local function Store(level)
    local guid = Plain(UnitGUID, "player")
    if type(guid) ~= "string" then return nil end
    if type(_G.JustACGlobal) ~= "table" then _G.JustACGlobal = {} end
    local all = _G.JustACGlobal.killTime
    if type(all) ~= "table" then
        all = {}
        _G.JustACGlobal.killTime = all
    end
    local band, tree = math_floor(level / LEVEL_BAND), CurrentTree()
    local mine = all[guid]
    if type(mine) ~= "table" or mine.band ~= band or mine.tree ~= tree or type(mine.samples) ~= "table" then
        mine = { band = band, tree = tree, samples = {} }
        all[guid] = mine
    end
    return mine
end

--- Typical even-level kill in seconds for this character now, and how many kills it rests on
--- (0: the prior).
function KillTime.TypicalEven(level)
    local s = level and Store(level)
    local samples = s and s.samples
    if not samples or #samples < MIN_SAMPLES then return PRIOR_SECONDS, 0 end
    local sorted = {}
    for i = 1, #samples do sorted[i] = samples[i] end
    table.sort(sorted)
    local n = #sorted
    local median = (n % 2 == 1) and sorted[(n + 1) / 2] or (sorted[n / 2] + sorted[n / 2 + 1]) / 2
    return median, n
end

-- Kill recording: engaged at the pull (or on a target swap in combat), closed by PARTY_KILL
-- (its victim GUID is plain). Our own clock, never health.
local engaged, engagedN = {}, 0

local function Engage(unit)
    if engagedN >= ENGAGED_CAP then return end
    local guid = Plain(UnitGUID, unit)
    if type(guid) ~= "string" or engaged[guid] then return end
    local gap, level = ReadUnit(unit)
    if not gap or not Solo() or Pack() == true then return end
    engaged[guid] = { at = GetTime(), gap = gap, level = level }
    engagedN = engagedN + 1
end

--- PARTY_KILL: record the kill when it stayed a solo fight against one enemy.
function KillTime.OnKill(victimGUID)
    if victimGUID == nil or IsSecret(victimGUID) then return false end
    local e = engaged[victimGUID]
    if not e then return false end
    engaged[victimGUID] = nil
    engagedN = engagedN - 1
    if not Solo() or Pack() == true then return false end
    local seconds = GetTime() - e.at
    local slope = KillTime.Slope(e.level)
    if seconds <= 0 or not slope then return false end
    local s = Store(e.level)
    if not s then return false end
    local samples = s.samples
    samples[#samples + 1] = seconds * math_exp(-slope * math_min(e.gap, 0))
    while #samples > MAX_SAMPLES do table.remove(samples, 1) end
    return true
end

function KillTime.OnCombatStart()
    Engage("target")
end

function KillTime.OnTargetChanged()
    if Plain(UnitAffectingCombat, "player") == true then Engage("target") end
end

function KillTime.OnCombatEnd()
    for k in pairs(engaged) do engaged[k] = nil end
    engagedN = 0
end

-- Standard normal distribution function (Abramowitz and Stegun 7.1.26, error under 1.5e-7).
local function Phi(x)
    local z = x < 0 and -x or x
    local t = 1 / (1 + 0.3275911 * z / math_sqrt(2))
    local y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t
        + 0.254829592) * t * math_exp(-(z * z) / 2)
    local cdf = 0.5 * (1 + y)
    if x < 0 then return 1 - cdf end
    return cdf
end
KillTime._Phi = Phi

local function Survival(t, median)
    if t <= 0 then return 1 end
    return 1 - Phi((math_log(t) - math_log(median)) / SIGMA)
end

--- Expected seconds left after `age` seconds of a fight whose kill time is lognormal around
--- `median`: E[T - age | T > age].
function KillTime.Remaining(median, age)
    age = age or 0
    local mu = math_log(median)
    local mean = math_exp(mu + SIGMA * SIGMA / 2)
    if age <= 0 then return mean end
    local tail = Survival(age, median)
    if tail < 1e-9 then return 0 end
    local partial = mean * Phi((mu + SIGMA * SIGMA - math_log(age)) / SIGMA)
    return (partial - age * tail) / tail
end

--- Odds the target is still alive `seconds` from now, given it has lived `age` seconds.
function KillTime.AliveOdds(median, seconds, age)
    age = age or 0
    local now = Survival(age, median)
    if now <= 1e-9 then return 0 end
    return Survival(age + seconds, median) / now
end

--- The current target's estimate, or nil when unknown:
--- { gap, level, share, insignificant, median (expected kill, s), typical, learned (kills), age }.
function KillTime.Estimate()
    local gap, level = ReadUnit("target")
    if not gap or not Solo() then return nil end
    local slope = KillTime.Slope(level)
    if not slope then return nil end
    local typical, learned = KillTime.TypicalEven(level)
    local share = math_exp(slope * math_min(gap, 0))
    local guid = Plain(UnitGUID, "target")
    local e = type(guid) == "string" and engaged[guid] or nil
    return { gap = gap, level = level, share = share, insignificant = share <= INSIGNIFICANT_SHARE,
             median = typical * share, typical = typical, learned = learned,
             age = e and (GetTime() - e.at) or nil }
end

--- One line for the capture and /jac why, or nil without an estimate. `landSeconds` (optional)
--- adds the odds a press landing that far ahead still finds the target alive, read as at the
--- pull (the once-per-target answer the plan proposes).
function KillTime.Describe(landSeconds)
    local est = KillTime.Estimate()
    if not est then return nil end
    local text = string.format("gap=%d share=%.2f band=%s kill=%.1fs typical=%.1fs(%s) left=%.1fs",
        est.gap, est.share, est.insignificant and "insignificant" or "regular", est.median, est.typical,
        est.learned > 0 and (est.learned .. " kills") or "prior", KillTime.Remaining(est.median, est.age))
    if landSeconds then
        text = text .. string.format(" lands%.1fs=%d%%", landSeconds,
            math_floor(KillTime.AliveOdds(est.median, landSeconds, 0) * 100 + 0.5))
    end
    return text
end

if BlizzardAPI and BlizzardAPI.IsForever and BlizzardAPI.IsForever() then
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_REGEN_DISABLED")
    f:RegisterEvent("PLAYER_REGEN_ENABLED")
    f:RegisterEvent("PLAYER_TARGET_CHANGED")
    f:RegisterEvent("PARTY_KILL")
    f:SetScript("OnEvent", function(_, event, _, victimGUID)
        if event == "PARTY_KILL" then
            KillTime.OnKill(victimGUID)
        elseif event == "PLAYER_REGEN_DISABLED" then
            KillTime.OnCombatStart()
        elseif event == "PLAYER_REGEN_ENABLED" then
            KillTime.OnCombatEnd()
        else
            KillTime.OnTargetChanged()
        end
    end)
end
