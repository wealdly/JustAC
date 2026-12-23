-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- DefensiveEngine.lua - Defensive spell system: health-based queue, proc detection, potions

local DefensiveEngine = LibStub:NewLibrary("JustAC-DefensiveEngine", 5)
if not DefensiveEngine then return end

-- Hot path cache
local GetTime = GetTime
local UnitAffectingCombat = UnitAffectingCombat
local wipe = wipe
local ipairs = ipairs
local pairs = pairs
local next = next
local pcall = pcall
local math_min = math.min

-- Module references (resolved at load time - DefensiveEngine loads after all deps in TOC)
local BlizzardAPI       = LibStub("JustAC-BlizzardAPI", true)
local ActionBarScanner  = LibStub("JustAC-ActionBarScanner", true)
local SpellQueue         = LibStub("JustAC-SpellQueue", true)
local SpellDB            = LibStub("JustAC-SpellDB", true)
local UIRenderer         = LibStub("JustAC-UIRenderer", true)
local UIHealthBar        = LibStub("JustAC-UIHealthBar", true)
local UINameplateOverlay = LibStub("JustAC-UINameplateOverlay", true)

--------------------------------------------------------------------------------
-- Pooled tables - avoid GC pressure on hot paths
--------------------------------------------------------------------------------

local lastHealthUpdate = 0
local HEALTH_UPDATE_THROTTLE = 0.1  -- 100ms minimum between defensive queue updates


-- What each surface's damage queue already shows (see FillExclusions).
local dpsQueueExclusions, overlayExclusions = {}, {}
local defensiveAlreadyAdded = {}
-- Pooled tables for GetUsableDefensiveSpells (avoids per-call allocations)
local usableResults = {}
local usableAddedHere = {}
local proccedBuffer = {}    -- procced spells (highest priority)
local nonProccedBuffer = {} -- castable non-procced spells in user list order
local unusableBuffer = {}   -- on-CD or resource-starved spells (de-prioritized to end)

-- Per-tick evaluation memo, keyed by list entry (positive spell / negative item).
-- One rebuild evaluates the defensive list up to FOUR times (procs pass + full pass,
-- x two surfaces); every pass re-ran the same per-spell C-call battery. GetTime() is
-- frame-stable, so a stamp makes passes 2-4 pure table reads. Grows only to the set
-- of entries ever seen (list-sized) - no wipe needed.
local defensiveEvalMemo = {}

-- Queue entry pooling: each surface owns a persistent results array; entry tables
-- cycle through a shared free list instead of being allocated per pass (~30-40 fresh
-- tables per rebuild otherwise, at up to 10Hz). Discipline: a table is either in
-- exactly one results array or in the pool - ReleaseResults at the start of a
-- surface's build recycles only that surface's previous entries.
local mainResultsBuf = {}
local overlayResultsBuf = {}
local entryPool = {}

local function ReleaseResults(results)
    for i = #results, 1, -1 do
        entryPool[#entryPool + 1] = results[i]
        results[i] = nil
    end
end

-- Append a fully-specified entry; nil clears stale fields from a recycled table.
local function PushEntry(results, spellID, isItem, isProcced, unusable, noResources, precombat, topoff)
    local n = #entryPool
    local e
    if n > 0 then e = entryPool[n]; entryPool[n] = nil else e = {} end
    e.spellID, e.isItem, e.isProcced = spellID, isItem, isProcced
    e.unusable, e.noResources = unusable, noResources
    e.precombat, e.topoff = precombat, topoff
    e.waiting, e.storedID = nil, nil
    e.called = nil
    results[#results + 1] = e
    return e
end

-- Build counters (for /jac inspect perf diagnostic)
local defensiveBuildCount = 0
local defensiveResetTime = GetTime()

-- MaintenanceTracker loads before this file (TOC); PrecombatEngine after, so it is
-- resolved lazily once, not per rebuild.
local MaintenanceTracker = LibStub("JustAC-MaintenanceTracker", true)
local PrecombatEngineRef


-- Forward declarations for functions referenced before definition
local AppendUsableSpells
local ResolveHealthState

-- Spell list type configuration - maps restoreKey (used by Options) to
-- the profile listKey and SpellDB defaults table name.
local SPELL_LIST_CONFIG = {
    { listKey = "defensiveSpells", restoreKey = "defensive", defaultsKey = "CLASS_DEFENSIVE_DEFAULTS" },
    { listKey = "petHealSpells",   restoreKey = "petheal",   defaultsKey = "CLASS_PETHEAL_DEFAULTS" },
    { listKey = "petRezSpells",    restoreKey = "petrez",    defaultsKey = "CLASS_PET_REZ_DEFAULTS" },
    -- Healer specs only: ResolveDefaults returns nil for every other spec, so
    -- the list is never created and the heal pass below finds nothing.
    { listKey = "groupHealSpells", restoreKey = "groupheal", defaultsKey = "CLASS_GROUPHEAL_DEFAULTS" },
    -- Party-wide buttons for DPS and tanks (see "group help" in GetDefensiveSpellQueue).
    -- keepEmpty: this list has no on/off of its own, so emptying it IS turning it off, and
    -- seeding an empty one would switch it back on at the next login or spec change.
    { listKey = "groupHelpSpells", restoreKey = "grouphelp", defaultsKey = "CLASS_GROUP_HELP_DEFAULTS",
      keepEmpty = true },
}

--- Per-spell proc-priority pin (profile.defensives.spellSettings[id].procPriority,
--- default true). Options (Controls.ProcPriority) keys it on the STORED id (the base spell the
--- player picked); this engine used to read it on the talent-RESOLVED id only, so a
--- pin on Victory Rush was invisible once talents morphed it into Impending Victory -
--- the checkbox "did nothing at all" (user-reported). Read the stored id first, then
--- the resolved form, so either write is honoured. SpellQueue already reads stored.
local function ProcPriorityEnabled(profile, storedID, resolvedID)
    local ss = profile and profile.defensives and profile.defensives.spellSettings
    if not ss then return true end
    local s = ss[storedID] or (resolvedID and ss[resolvedID])
    return not s or s.procPriority ~= false
end

--- The SpellDB defaults-table name for a profile listKey, so the Options tab can seed a
--- list on demand from the SAME config the login seed uses (no second copy to drift).
function DefensiveEngine.DefaultsKeyForList(listKey)
    for _, cfg in ipairs(SPELL_LIST_CONFIG) do
        if cfg.listKey == listKey then return cfg.defaultsKey end
    end
    return nil
end

-- Copy a source spell list into dest[listKey], used by init/restore.
local function CopySpellList(dest, listKey, source)
    dest[listKey] = {}
    for i, spellID in ipairs(source) do
        dest[listKey][i] = spellID
    end
end

-- Append the Emergency Potion sentinel to the defensive list unless it is already present.
-- It is deliberately NOT in CLASS_DEFENSIVE_DEFAULTS - those are spell ids and this is an
-- item tile - so anything that rebuilds the list from those defaults drops it. Shared by the
-- login seed AND Restore Class Defaults so the two cannot disagree about whether the
-- tile counts as "default"; restoring defaults used to wipe it.
local function EnsureEmergencyPotion(cs)
    if not (SpellDB and SpellDB.EMERGENCY_POTION) then return end
    cs.defensiveSpells = cs.defensiveSpells or {}
    for i = 1, #cs.defensiveSpells do
        if cs.defensiveSpells[i] == SpellDB.EMERGENCY_POTION then return end
    end
    cs.defensiveSpells[#cs.defensiveSpells + 1] = SpellDB.EMERGENCY_POTION
end

--- Record that the player deliberately removed the Emergency Potion tile from the current
--- spec's defensive list, so the seed in InitializeDefensiveSpells stops re-adding it.
--- Called only from the tile's own Remove button - nothing else may set this, or a lost
--- tile becomes permanent again.
function DefensiveEngine.MarkEmergencyPotionRemoved(addon)
    local profile = addon and addon.GetProfile and addon:GetProfile()
    local def = profile and profile.defensives
    if not (def and def.classSpells) then return end
    local specKey, playerClass
    if SpellDB and SpellDB.GetSpecKey then specKey, playerClass = SpellDB.GetSpecKey() end
    local cs = def.classSpells[specKey or playerClass]
    if cs then cs.emergencyPotionRemoved = true end
end

-- Hide the defensive icon frames.
local function HideDefensiveIconFrames(addon)
    if addon.defensiveIcons and #addon.defensiveIcons > 0 and UIRenderer and UIRenderer.HideDefensiveIcons then
        UIRenderer.HideDefensiveIcons(addon)
    end
end

-- Resize both player and pet health bars to match visible defensive icon count.
-- (The target bar hugs the queue at a fixed gap and is not defensive-count-driven.)
local function ResizeHealthBars(addon, count)
    if UIHealthBar and UIHealthBar.ResizeToCount then UIHealthBar.ResizeToCount(addon, count) end
    if UIHealthBar and UIHealthBar.ResizePetToCount then UIHealthBar.ResizePetToCount(addon, count) end
    -- The power pair anchors to the outermost health bar, which the calls above may
    -- have just moved (e.g. the count-0 fallback position) - follow it, instead of
    -- floating over the empty cluster spot.
    if UIHealthBar and UIHealthBar.ReanchorPower then UIHealthBar.ReanchorPower(addon) end
end

--- Does the row's display mode ask for it now? It then keeps its slots even with nothing to suggest.
local function DefensiveRowIsUp(def, isLow, inCombat)
    local mode = def.displayMode or "always"
    if mode == "healthBased" then return isLow == true end
    if mode == "combatOnly" then return inCombat == true end
    return true
end

-- Show or hide main-panel defensive icons based on a resolved queue.
local function ApplyMainPanelQueue(addon, defensiveQueue, rowIsUp)
    if #defensiveQueue > 0 or rowIsUp then
        local drawn
        if addon.defensiveIcons and #addon.defensiveIcons > 0 and UIRenderer and UIRenderer.ShowDefensiveIcons then
            drawn = UIRenderer.ShowDefensiveIcons(addon, defensiveQueue, rowIsUp)
        end
        if drawn == 0 and not rowIsUp then
            -- Nothing could be drawn yet (icons not loaded): the row is empty, so are the bars.
            ResizeHealthBars(addon, 0)
            return
        end
        -- The cluster is padded with empty slots up to maxIcons (see ShowDefensiveIcons),
        -- so the health bar spans the full cluster width, not just the filled count.
        local def = addon:GetProfile() and addon:GetProfile().defensives
        local maxDefIcons = math_min((def and def.maxIcons) or 4, 7)
        ResizeHealthBars(addon, maxDefIcons)
    else
        HideDefensiveIconFrames(addon)
        ResizeHealthBars(addon, 0)
    end
end

-- Show or hide nameplate overlay defensive icons based on a resolved queue.
local function ApplyOverlayQueue(addon, npoQueue)
    if #npoQueue > 0 then
        UINameplateOverlay.RenderDefensives(addon, npoQueue)
    else
        UINameplateOverlay.HideDefensiveIcons(addon)
    end
end

--- Ally-low counts for the heal surface: how many party members are HURT enough
--- to be worth an area heal, and how many are in actual danger.
--- DIRECT per-ally threshold gates first - exact percentages, no accessibility
--- CVar, party1-4 only. The alert-key path stays as the fallback for clients
--- where the gate can't answer; its count includes the player, and it has only
--- ONE threshold, so the urgent count comes back nil there and callers must not
--- treat that as zero.
--- @return number|nil lowCount, number|nil urgentCount
local HEAL_LOW_PCT, HEAL_URGENT_PCT = 80, 50
local GetAllyLowCounts

--- "The party is taking a beating": two allies below the low line, or one below the
--- urgent line. Meant for allies only - the player's own health is the personal list's job -
--- but the alert-key fallback (GetAllyLowCounts) counts the player among the low. The
--- party read is a workaround the game can block, and an unreadable count is "no": this
--- only ever ADDS buttons, so failing closed hides an extra, never a defensive.
local function PartyHurting(healing)
    if BlizzardAPI.IsGrouped() ~= true then return false end
    local low, urgent = GetAllyLowCounts(healing)
    return (low or 0) >= 2 or (urgent or 0) >= 1
end

-- Per-frame memo. Every rebuild asks this - up to three times (the group-heal pass, the
-- group-help pass, the emergency slot) for each of the two surfaces - and each miss is
-- three unit queries per party member on top of the health reads. GetTime is fixed within
-- a frame, so both surfaces' builds in one update share one answer.
local allyLowAt, allyLowPct, allyUrgentPct, allyLow, allyUrgent = -1, nil, nil, nil, nil

local function CountAllyLow(lowPct, urgentPct)
    if BlizzardAPI.GetPartyBelowCount then
        local low = BlizzardAPI.GetPartyBelowCount(lowPct)
        if low ~= nil then
            -- Skip the urgent scan when nobody is even hurt. The urgent threshold
            -- is BELOW the low one, so "below urgent" implies "below low" - a zero
            -- low count proves a zero urgent count without asking. Halves the gate
            -- calls in the common case (a healthy party, every rebuild).
            if low == 0 and urgentPct <= lowPct then return 0, 0 end
            return low, BlizzardAPI.GetPartyBelowCount(urgentPct)
        end
    end
    if BlizzardAPI.GetPartyLowCount then
        return BlizzardAPI.GetPartyLowCount(), nil
    end
    return nil, nil
end

GetAllyLowCounts = function(healing)
    if not BlizzardAPI then return nil, nil end
    local lowPct    = (healing and healing.lowThreshold) or HEAL_LOW_PCT
    local urgentPct = (healing and healing.urgentThreshold) or HEAL_URGENT_PCT
    local now = GetTime()
    if now ~= allyLowAt or lowPct ~= allyLowPct or urgentPct ~= allyUrgentPct then
        allyLowAt, allyLowPct, allyUrgentPct = now, lowPct, urgentPct
        allyLow, allyUrgent = CountAllyLow(lowPct, urgentPct)
    end
    return allyLow, allyUrgent
end

-- Player health resolves to a BAND, not a boolean. Players think about defensives
-- in grades - "chip damage, use a wall" is a different decision from "I am about
-- to die, press the bubble" - and the threshold gates finally make the middle
-- grade knowable. Ascending boundaries; band 1 is the worst.
--
-- GRACEFUL DEGRADATION IS THE POINT HERE. Three sources, tried in order, each
-- coarser than the last, and NONE of them is assumed present:
--   1. threshold gates      - all three boundaries, exactly.
--   2. exact percent        - unrestricted contexts only, same three boundaries.
--   3. LowHealthFrame       - the vignette. An ESTIMATE, and it only knows one
--                             level (~35%), so by itself it answers MAJOR and
--                             never claims to see PANIC or MITIGATE.
--                             That is honest: a band it cannot measure must not
--                             be guessed at.
-- If the gate layer is ever blocked, this file keeps working exactly as it did
-- before the layer existed. Nothing downstream may assume band 3 is reachable.
local HEALTH_BANDS = { 25, 50, 80 }
local BAND_PANIC, BAND_MAJOR, BAND_MITIGATE, BAND_HEALTHY = 1, 2, 3, 4
local healthBand, healthBandSource = BAND_HEALTHY, "none"
local healthBandEscalated = false
-- The "taking damage" signal drops out between hits (about once a second), so the escalation it
-- causes is held this long past the last one: without the hold every hit re-sorted the row.
local ESCALATION_HOLD_SECONDS = 5
local escalatedUntil = 0

--- Which band + which source answered, for /jac inspect. Diagnostics only - which
--- is why the escalation suffix is composed HERE and not stored: the resolve path
--- runs every combat rebuild and must not allocate a string for a label nobody
--- reads unless the probe is open.
function DefensiveEngine.GetHealthBandInfo()
    return healthBand, healthBandEscalated and (healthBandSource .. "+dmg") or healthBandSource,
        HEALTH_BANDS
end

ResolveHealthState = function()
    local isLow
    healthBand, healthBandSource, healthBandEscalated = BAND_HEALTHY, "none", false
    -- Dead or a ghost: zero health reads as the panic band, and nothing here can help.
    if UnitIsDeadOrGhost("player") then return false end
    -- 1) DIRECT: one call, short-circuiting at the first boundary it crosses, so a
    -- healthy player costs three gates and a dying one costs one. nil if ANY
    -- boundary could not be answered - a partial band is not a band.
    if BlizzardAPI and BlizzardAPI.GetHealthBand then
        local band = BlizzardAPI.GetHealthBand("player", HEALTH_BANDS)
        if band then
            healthBand, healthBandSource = band, "gate"
            isLow = band <= BAND_MAJOR
        end
    end
    -- 2) The exact percent, where the client still hands one over.
    if isLow == nil and BlizzardAPI and BlizzardAPI.GetPlayerHealthPercentSafe then
        local pct, estimated = BlizzardAPI.GetPlayerHealthPercentSafe()
        if pct and estimated == false then
            -- `<`, not `<=`: the gate path asks "below N%", and a player sitting
            -- exactly on a boundary must land in the same band either way.
            healthBand = BAND_HEALTHY
            for i = 1, #HEALTH_BANDS do
                if pct < HEALTH_BANDS[i] then healthBand = i break end
            end
            healthBandSource = "percent"
            isLow = healthBand <= BAND_MAJOR
        end
    end
    -- 3) The vignette. ONE level: Blizzard's frame has a single 35% threshold and no
    -- critical tier, so this rung can reach BAND_MAJOR and never BAND_PANIC. It used to
    -- claim a second level by reading the frame's pulse alpha, which was the animation's
    -- phase rather than a severity - see GetLowHealthState.
    if isLow == nil then
        local low = BlizzardAPI and BlizzardAPI.GetLowHealthState
            and BlizzardAPI.GetLowHealthState()
        healthBand = (low == true and BAND_MAJOR) or BAND_HEALTHY
        healthBandSource = "vignette"
        isLow = healthBand <= BAND_MAJOR
    end
    -- Escalation (validated in combat 2026-07-24): hurt while STILL taking
    -- unabsorbed hits promotes the band by one - a stable 30% and a dropping
    -- 30% are different emergencies. The signal is suppressed while any absorb is
    -- up, so a shielded player never starts one (one already held runs out).
    -- A major defensive already rolling is the same kind of "already mitigated" as
    -- an absorb, so it blocks escalation too. The engine classifies it: only the COUNT
    -- of BIG_DEFENSIVE auras is read, never an aura's identity. That worked in combat on
    -- 12.0.7, but since 12.1.0 the aura list itself is denied while auras are secret, so
    -- there this answers nil. nil = couldn't tell, so escalate as before rather than
    -- silently swallowing a real emergency.
    -- By ONE band, not straight to critical, so the middle band escalates too: 60%
    -- and dropping asks for a major, not just a wall.
    if healthBand >= BAND_HEALTHY or not UnitAffectingCombat("player") then
        escalatedUntil = 0
        return isLow
    end
    local now = GetTime()
    if BlizzardAPI and BlizzardAPI.IsActivelyTakingDamage and BlizzardAPI.IsActivelyTakingDamage() then
        escalatedUntil = now + ESCALATION_HOLD_SECONDS
    end
    if healthBand > BAND_PANIC and now < escalatedUntil then
        if BlizzardAPI.HasBigDefensive and BlizzardAPI.HasBigDefensive("player") == true then
            escalatedUntil = 0
        else
            healthBand = healthBand - 1
            healthBandEscalated = true
            isLow = healthBand <= BAND_MAJOR
        end
    end
    return isLow
end
DefensiveEngine._ResolveHealthState = function() return ResolveHealthState() end   -- tests


--------------------------------------------------------------------------------
-- Spell list access
--------------------------------------------------------------------------------

-- Returns the spell list for a given type (any listKey in SPELL_LIST_CONFIG)
-- for the current player class+spec from the per-spec nested structure.
-- Resolution order: specKey ("CLASS_N"; "CLASS_F" on WoW Forever) → class fallback ("CLASS").
function DefensiveEngine.GetClassSpellList(addon, listKey)
    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return nil end

    local specKey, playerClass
    if SpellDB and SpellDB.GetSpecKey then
        specKey, playerClass = SpellDB.GetSpecKey()
    end
    if not playerClass then return nil end

    local classSpells = profile.defensives.classSpells
    if not classSpells then return nil end

    -- Try spec-specific first, then class fallback (legacy data)
    if specKey and classSpells[specKey] and classSpells[specKey][listKey] then
        return classSpells[specKey][listKey]
    end
    if classSpells[playerClass] and classSpells[playerClass][listKey] then
        return classSpells[playerClass][listKey]
    end
    return nil
end

local function PetNeedsRez(addon)
    if IsMounted and IsMounted() then return false, "mounted" end
    if UnitHasVehicleUI and UnitHasVehicleUI("player") then return false, "vehicle" end
    local list = DefensiveEngine.GetClassSpellList(addon, "petRezSpells")
    local available = false
    for _, id in ipairs(list or {}) do
        if BlizzardAPI and BlizzardAPI.IsSpellAvailable and BlizzardAPI.IsSpellAvailable(id) then
            available = true
            break
        end
    end
    if not available then return false, "no learned spell in configured list" end
    local petStatus = BlizzardAPI and BlizzardAPI.GetPetStatus and BlizzardAPI.GetPetStatus()
    if petStatus == "alive" then return false, "pet alive" end
    if petStatus ~= "dead" and petStatus ~= "missing" then return false, "pet state unknown" end
    local petlessByChoice = BlizzardAPI and BlizzardAPI.IsPetlessByChoice and BlizzardAPI.IsPetlessByChoice()
    if petlessByChoice == nil then return false, "petless choice unknown" end
    if petlessByChoice then return false, "deliberately petless" end
    return true, "dead/missing pet; no petless buff"
end

local function IsPetCombatPrioritySpec()
    if not SpellDB or not SpellDB.GetSpecKey then return false end
    local specKey, playerClass = SpellDB.GetSpecKey()
    if not specKey or not playerClass then return false end

    if SpellDB.IsForever and SpellDB.IsForever() then
        local RotationImport = LibStub("JustAC-RotationImport", true)
        local tree = RotationImport and RotationImport.GetForeverTree and RotationImport.GetForeverTree()
        return (playerClass == "HUNTER" and tree == "beast_mastery")
            or (playerClass == "WARLOCK" and tree == "demonology")
    end

    return specKey == "HUNTER_1" or specKey == "WARLOCK_2"
end

function DefensiveEngine.GetPetReminderState(addon)
    if UnitAffectingCombat("player") and not IsPetCombatPrioritySpec() then
        return false, "combat spec not eligible"
    end
    return PetNeedsRez(addon)
end

--------------------------------------------------------------------------------
-- Initialization & registration
--------------------------------------------------------------------------------

function DefensiveEngine.InitializeDefensiveSpells(addon)
    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return end

    local specKey, playerClass
    if SpellDB and SpellDB.GetSpecKey then specKey, playerClass = SpellDB.GetSpecKey() end
    if not playerClass then return end

    -- Determine target key: prefer spec key, fall back to class key for pre-spec data
    local targetKey = specKey or playerClass

    -- Ensure classSpells table structure exists
    local def = profile.defensives
    if not def.classSpells then def.classSpells = {} end
    if not def.classSpells[targetKey] then def.classSpells[targetKey] = {} end
    local cs = def.classSpells[targetKey]

    -- Only unchanged old defaults migrate. Order changes, additions and removals
    -- are customization, including an empty list.
    -- Each earlier default list that shipped is checked once per defaults version.
    local previous = SpellDB and SpellDB.FOREVER_PREVIOUS_DEFENSIVE_DEFAULTS
        and SpellDB.FOREVER_PREVIOUS_DEFENSIVE_DEFAULTS[playerClass]
    local version = SpellDB and SpellDB.FOREVER_DEFENSIVE_DEFAULTS_VERSION
    if previous and version and cs.foreverDefensiveDefaults ~= version then
        cs.foreverDefensiveDefaults = version
        local stored = cs.defensiveSpells
        local untouched = false
        for _, list in ipairs(stored and previous or {}) do
            local index, unchanged = 1, true
            for _, id in ipairs(stored) do
                if id ~= SpellDB.EMERGENCY_POTION then
                    if id ~= list[index] then unchanged = false; break end
                    index = index + 1
                end
            end
            if unchanged and index == #list + 1 then untouched = true; break end
        end
        if untouched then
            local defaults = SpellDB.ResolveDefaults(SpellDB.CLASS_DEFENSIVE_DEFAULTS, specKey, playerClass)
            CopySpellList(cs, "defensiveSpells", defaults)
        end
    end

    -- Missing lists receive defaults; an existing empty list is player intent.
    if cs.defensiveSpells == nil then
        local defaults = SpellDB and SpellDB.CLASS_DEFENSIVE_DEFAULTS
            and SpellDB.ResolveDefaults(SpellDB.CLASS_DEFENSIVE_DEFAULTS, specKey, playerClass)
        if defaults then CopySpellList(cs, "defensiveSpells", defaults) end
    end
    cs.personalDefensiveListInitialized = true

    -- Populate other empty spell lists from SpellDB defaults (spec→class fallback).
    for _, cfg in ipairs(SPELL_LIST_CONFIG) do
        if cfg.listKey ~= "defensiveSpells"
           and (not cs[cfg.listKey] or (#cs[cfg.listKey] == 0 and not cfg.keepEmpty)) then
            local defaults = SpellDB and SpellDB[cfg.defaultsKey]
                and SpellDB.ResolveDefaults(SpellDB[cfg.defaultsKey], specKey, playerClass)
            if defaults then
                CopySpellList(cs, cfg.listKey, defaults)
            end
        end
    end

    -- One-time reseed: the group-heal list's contract changed to MULTI-TARGET
    -- HEALS ONLY (see SpellDB.CLASS_GROUPHEAL_DEFAULTS) after early builds
    -- seeded it with single-target heals. The feature had not shipped then, so a
    -- stored list from those builds is a stale seed, not player customization -
    -- replace it once. The populate-empty loop above can't do this: it only
    -- fires on lists that are missing or empty.
    if not cs.groupHealAoeReseed then
        cs.groupHealAoeReseed = true
        local defaults = SpellDB and SpellDB.CLASS_GROUPHEAL_DEFAULTS
            and SpellDB.ResolveDefaults(SpellDB.CLASS_GROUPHEAL_DEFAULTS, specKey, playerClass)
        if defaults then
            CopySpellList(cs, "groupHealSpells", defaults)
        end
    end

    -- One-time move: party-wide buttons (Rallying Cry, Darkness, Anti-Magic Zone, Zephyr,
    -- Ancestral Guidance) used to ship in the PERSONAL list, where they sat as fillers and
    -- showed at full health. They now have a list of their own, seeded above. Take out of the
    -- personal list exactly the ids the new list carries - nothing the player added - once
    -- per spec, so putting one back afterwards sticks.
    if not cs.groupHelpMoved then
        cs.groupHelpMoved = true
        local moved = {}
        for _, id in ipairs(cs.groupHelpSpells or {}) do moved[id] = true end
        local own = cs.defensiveSpells
        if own and next(moved) then
            for i = #own, 1, -1 do
                if moved[own[i]] then table.remove(own, i) end
            end
        end
    end

    -- Emergency Potion tile: default on, appended at the bottom. Removing it must STICK,
    -- so the suppressor is an explicit record of the player REMOVING it, not a record of
    -- us having added it once. The older "added once" flag could not tell a deliberate
    -- removal from a tile the list lost some other way, so any loss was permanent and
    -- Restore Class Defaults was the only way back. Absent the removal record we re-add,
    -- which means an accidental loss now heals itself on the next load.
    if SpellDB and SpellDB.EMERGENCY_POTION and not cs.emergencyPotionRemoved then
        EnsureEmergencyPotion(cs)
    end

    DefensiveEngine.RegisterDefensivesForTracking(addon)
end

-- Called whenever the defensive lists change. Readiness is an engine read now, so the only
-- per-list state left is the base-cooldown cache behind the "hold-worthy" test.
function DefensiveEngine.RegisterDefensivesForTracking(addon)
    if not BlizzardAPI then return end
    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return end

    -- Cache base cooldowns OOC so the "hold-worthy" test (long-CD panic button vs rotational
    -- heal) is a pure table read in combat - never a live/secret GetSpellBaseCooldown call.
    DefensiveEngine.PreCacheDefensiveCooldowns(addon)
end

function DefensiveEngine.RestoreDefensiveDefaults(addon, listType)
    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return end

    local specKey, playerClass
    if SpellDB and SpellDB.GetSpecKey then specKey, playerClass = SpellDB.GetSpecKey() end
    if not playerClass then return end
    local targetKey = specKey or playerClass

    -- Ensure classSpells structure exists
    if not profile.defensives.classSpells then profile.defensives.classSpells = {} end
    if not profile.defensives.classSpells[targetKey] then profile.defensives.classSpells[targetKey] = {} end
    local cs = profile.defensives.classSpells[targetKey]

    for _, cfg in ipairs(SPELL_LIST_CONFIG) do
        if cfg.restoreKey == listType then
            local defaults = SpellDB and SpellDB[cfg.defaultsKey]
                and SpellDB.ResolveDefaults(SpellDB[cfg.defaultsKey], specKey, playerClass)
            if defaults then
                CopySpellList(cs, cfg.listKey, defaults)
                -- Restoring DEFAULTS must restore the Emergency Potion tile too: it is on by
                -- default, but lives outside CLASS_DEFENSIVE_DEFAULTS, so the copy above just
                -- dropped it. The removal record (emergencyPotionRemoved) goes too: it makes
                -- an earlier manual removal stick, and an explicit "restore defaults" undoes that.
                if cfg.listKey == "defensiveSpells" then
                    cs.personalDefensiveListInitialized = true
                    cs.emergencyPotionRemoved = nil
                    EnsureEmergencyPotion(cs)
                end
            end
            break
        end
    end

    DefensiveEngine.RegisterDefensivesForTracking(addon)
    DefensiveEngine.OnHealthChanged(addon, nil, "player")
end

--------------------------------------------------------------------------------
-- Health change handler - main defensive queue dispatch
--------------------------------------------------------------------------------

--- Fill `set` with the first `count` ids of the damage queue, or leave it empty when that
--- queue is not on screen.
local function FillExclusions(set, dpsQueue, count, shown)
    wipe(set)
    if not (shown and dpsQueue) then return end
    for i = 1, math_min(#dpsQueue, count) do
        if dpsQueue[i] then set[dpsQueue[i]] = true end
    end
end

-- The last situation read (ResolveSituation, below).
local situation = { at = -1, known = false, reason = "not resolved", attackers = nil,
                    dangerous = false, ending = false }

--- The situation is known and none of the first `count` entries is called for.
local function NothingCalled(queue, count)
    if not situation.known or count == 0 then return false end
    for i = 1, count do
        if queue[i].called then return false end
    end
    return true
end

--- May the pet rez be appended: a spare slot, or a full bar with nothing called, which it leads.
local function PetRezHasRoom(queue, limit)
    return #queue < limit or NothingCalled(queue, #queue)
end

--- Pet rez joins after the build. Getting the pet back is a press the cluster wants made, so with
--- nothing else called it leads the row; otherwise it trails it. Only a rez that can be cast now
--- leads: one out of mana or cooling down trails, uncalled, like any other entry that is not live.
--- A full bar stays at its limit: the last entry gives way.
local function PlacePetRez(queue, before, limit)
    if #queue <= before or not NothingCalled(queue, before) then return end
    local rez = queue[#queue]
    if rez.unusable then
        rez.called = false
    else
        queue[#queue] = nil
        rez.called = true
        table.insert(queue, 1, rez)
    end
    while #queue > limit do
        entryPool[#entryPool + 1] = table.remove(queue)
    end
end

function DefensiveEngine.OnHealthChanged(addon, event, unit)
    if addon.isDisabledMode then return end
    if unit ~= "player" and unit ~= "pet" then return end

    local profile = addon:GetProfile()
    local def = profile and profile.defensives

    -- Resolve overlay state once (UINameplateOverlay may not be loaded)
    local npo = UINameplateOverlay and (profile and profile.nameplateOverlay)
    local overlayDM = profile and profile.displayMode or "queue"
    local overlayActive = npo and (overlayDM == "overlay" or overlayDM == "both")

    -- When main panel defensives are off, hide any icons that may be visible
    -- from a previous enabled state.
    if def and not def.enabled then
        HideDefensiveIconFrames(addon)
    end

    -- Early exit: nothing at all to do for health events
    local needsAnyWork = (def and (def.enabled or def.showHealthBar or def.showPetHealthBar))
        or (overlayActive and (npo.showHealthBar or npo.showDefensives))
    if not needsAnyWork then return end

    -- Health bars are cheap; update them without throttling
    if def then
        if def.showHealthBar and UIHealthBar and UIHealthBar.Update then UIHealthBar.Update(addon) end
        if def.showPetHealthBar and UIHealthBar and UIHealthBar.UpdatePet then UIHealthBar.UpdatePet(addon) end
    end
    if overlayActive and npo.showHealthBar then
        UINameplateOverlay.UpdateHealthBar()
        UINameplateOverlay.UpdatePetHealthBar()
        if UINameplateOverlay.UpdatePowerBar then UINameplateOverlay.UpdatePowerBar(addon) end
    end

    -- Throttle defensive queue updates (expensive: table allocations, spell lookups).
    -- Unconditional: the synthetic periodic call (event=nil) used to bypass this,
    -- which let every dirty-flag burst trigger the full double-surface rebuild at
    -- frame rate instead of the 0.1s cadence the throttle promises. Returns false
    -- so the update loop keeps its dirty flag and retries next tick instead of
    -- treating the skipped rebuild as done.
    local needsDefensives = (def and def.enabled) or (overlayActive and npo.showDefensives)
    local now = GetTime()
    if now - lastHealthUpdate < HEALTH_UPDATE_THROTTLE then
        -- An event or options call has no dirty flag of its own to keep, so ask for the retry.
        -- Bars only: they were updated above and there is no rebuild to retry.
        if needsDefensives and addon.MarkDefensiveDirty then addon:MarkDefensiveDirty() end
        return false
    end
    lastHealthUpdate = now

    -- Skip queue work if neither path needs it
    if not needsDefensives then return end

    -- Nothing here can be pressed (see JustAC:UpdateAlternateControlState): clear both clusters.
    if addon.playerInAlternateControl then
        HideDefensiveIconFrames(addon)
        if overlayActive and npo.showDefensives then UINameplateOverlay.HideDefensiveIcons(addon) end
        return
    end

    -- Health state - computed once, shared by main panel and overlay paths
    local inCombat = UnitAffectingCombat("player")
    local isLow = ResolveHealthState()

    -- Pet HEAL is not in this queue: the Sustain slot shows it, in combat too. It moved there
    -- because 12.0 makes UnitHealth("pet") secret, and a ranked list cannot order by a secret.
    -- The slot is claimed only on a plain "below the threshold" or "not full" answer
    -- (UIRenderer PetNeedsHeal), and the engine also drives the icon's alpha from pet health.
    -- Petless-by-choice and pet state are reliable in combat; only Beast Mastery
    -- and Demonology depend on the pet enough to receive an in-combat reminder.
    local petCombatPriority = inCombat and IsPetCombatPrioritySpec()
    local petNeedsRez = petCombatPriority and PetNeedsRez(addon)

    -- What a surface's damage queue already shows, its defensive cluster leaves out - but
    -- only while that queue IS on screen. "Show in" hides a surface in the renderer, not in
    -- the queue build, so the queue still holds these; excluding them anyway made an
    -- ability hidden with the damage queue vanish from a defensive cluster still showing.
    local dpsQueue = SpellQueue and SpellQueue.GetCurrentSpellQueue and SpellQueue.GetCurrentSpellQueue()
    local mainDM = profile.displayMode or "queue"
    FillExclusions(dpsQueueExclusions, dpsQueue, profile.maxIcons or 4,
        mainDM ~= "disabled" and mainDM ~= "overlay" and not BlizzardAPI.HiddenInContent(profile.hideIn))
    -- The overlay draws its own number of damage icons (UINameplateOverlay: at most 7).
    local overlayCount = 0
    if npo then overlayCount = math_min(npo.maxIcons or 3, 7) end
    FillExclusions(overlayExclusions, dpsQueue, overlayCount,
        overlayActive and not BlizzardAPI.HiddenInContent(npo.hideIn))

    -- The tank maintenance slot renders INSIDE the defensive cluster, so an ability shown
    -- there must not also be listed in the queue beside it - that is the same icon twice in
    -- one row. (Contrast the DPS queue, which is a separate cluster: Blood's Marrowrend is
    -- allowed to appear both there and in the slot, because those carry different meanings.)
    if MaintenanceTracker and MaintenanceTracker.IsSlotActive then
        local slotActive, mEntry = MaintenanceTracker.IsSlotActive(profile)
        -- Exclude ONLY the buff currently ON SCREEN in the slot. Excluding every maintained
        -- buff instead removed the one waiting its turn from the queue as well, so on Prot
        -- Ignore Pain vanished from both surfaces whenever Shield Block held the slot.
        -- The slot takes the most urgent; the other still flows through the normal queue.
        if slotActive and mEntry and mEntry.cast then
            dpsQueueExclusions[mEntry.cast] = true
            overlayExclusions[mEntry.cast] = true
        end
    end

    -- Main panel defensive queue (gated by defensives.enabled)
    if def and def.enabled then
        local defensiveQueue, mainAddedSet = DefensiveEngine.GetDefensiveSpellQueue(addon, isLow, inCombat, dpsQueueExclusions)
        local maxIcons = def.maxIcons or 4

        -- Pet rez/summon fills a spare slot after configured defensives. With nothing called, one
        -- that can be cast now leads instead, and on a full bar the last entry gives way
        -- (PetRezHasRoom, PlacePetRez).
        -- Cap at one icon: getting the pet back is a single action, not a queue.
        if petNeedsRez and petCombatPriority and PetRezHasRoom(defensiveQueue, maxIcons) then
            local before = #defensiveQueue
            AppendUsableSpells(addon, defensiveQueue, DefensiveEngine.GetClassSpellList(addon, "petRezSpells"), #defensiveQueue + 1, mainAddedSet, true)
            PlacePetRez(defensiveQueue, before, maxIcons)
        end

        -- (Pet heals are rendered by the Sustain slot now - see the note above.)
        ApplyMainPanelQueue(addon, defensiveQueue, DefensiveRowIsUp(def, isLow, inCombat))
    else
        -- Defensives disabled on main panel: ensure icons are hidden
        HideDefensiveIconFrames(addon)
        ResizeHealthBars(addon, 0)
    end

    -- Nameplate overlay defensive queue - independent of defensives.enabled.
    -- Uses its own display mode and icon count settings.
    if overlayActive and npo.showDefensives then
        local npoDisplayMode = npo.defensiveDisplayMode or "always"
        local npoMaxIcons    = npo.maxDefensiveIcons or 3
        local npoQueue, npoAddedSet = DefensiveEngine.GetDefensiveSpellQueue(addon, isLow, inCombat, overlayExclusions, {displayMode=npoDisplayMode, maxIcons=npoMaxIcons})

        -- Pet rez: parity with main panel (capped at one icon). Pet HEAL is the Sustain slot's
        -- now, on both surfaces - the overlay has its own maintenance icon and renders through
        -- the same RenderMaintenanceSlot, so it picks the cue up without a second code path.
        if petNeedsRez and petCombatPriority and PetRezHasRoom(npoQueue, npoMaxIcons) then
            local before = #npoQueue
            AppendUsableSpells(addon, npoQueue, DefensiveEngine.GetClassSpellList(addon, "petRezSpells"), #npoQueue + 1, npoAddedSet, true)
            PlacePetRez(npoQueue, before, npoMaxIcons)
        end

        ApplyOverlayQueue(addon, npoQueue)
    end
end

--------------------------------------------------------------------------------
-- Spell queue building
--------------------------------------------------------------------------------

--------------------------------------------------------------------------------
-- Self-lockouts (SpellDB.SELF_LOCKOUTS): Weakened Soul, Forbearance.
--------------------------------------------------------------------------------
-- The game reports the spell usable while the lockout aura blocks a self-cast, and the
-- aura cannot be read in combat, so the hold is timed from our own cast. Two signals, both
-- confirmed in the 2026-11-16 Forever captures:
--   * UNIT_SPELLCAST_SENT's target name answers UnitIsUnit(name, "player") = true for a
--     self-cast, @mouseover included (its text does NOT equal UnitName("player")).
--     selfOnly entries skip this: the spell cannot land on anyone else.
--   * UNIT_SPELLCAST_SUCCEEDED with the same castGUID: an "immune" attempt never succeeds,
--     so it neither starts nor extends the hold.
-- Unknown stays unknown: a secret, missing or non-true identity answer holds nothing.
-- The hold is keyed by the lockout aura, so one cast holds every entry sharing it.
local pendingSelfLockout = { guid = nil, entry = nil }
local selfLockedUntil = {}   -- lockout aura id -> GetTime() the hold ends
local AuraClock = LibStub("JustAC-AuraClock", true)

local function Unsecret(v)
    return BlizzardAPI.Unsecret(v)
end

--------------------------------------------------------------------------------
-- Threat button (Forever, on by default: profile.defensives.threatCues). The game's own threat reads on the
-- target, as Blizzard's frames and threat meters use them (UnitThreatSituation,
-- UnitDetailedThreatSituation, UnitThreatLeadSituation; readable in a group, 2026-11-17 and
-- 2026-11-23). Hidden until one of these applies:
--   * a damage dealer or healer about to pull aggro (state 1) or holding it (2-3): a threat
--     drop (Fade, Feint, Cower, Feign Death);
--   * a tank with three or more enemies loose on others and the target within reach: a group
--     taunt (Challenging Shout);
--   * a tank (SpellDB.IsPlayerTank) on the target's threat list but not tanking it: a taunt; still
--     tanking with its lead slipping (UnitThreatLeadSituation 1-2, yellow or orange above the
--     second on threat): a threat boost.
-- Only with somebody else to hold aggro (a group, or your own pet). Which spells qualify comes
-- from the spell data (SpellDB.FOREVER_THREAT_ROLES). Every read is plain or nothing: an unknown or
-- secret read hides the button (including the target's own existence, secret in instances).
--------------------------------------------------------------------------------
local threatBases   -- role -> sorted rank-1 ids, built once from the data
local threatImport  -- RotationImport, looked up once (this runs every render for the button)

local function ThreatImport()
    if not threatImport then threatImport = LibStub("JustAC-RotationImport", true) end
    return threatImport
end

--- A spell's rank-1 id, or the id itself where ranks are unknown.
local function RankBaseOf(id)
    local RI = ThreatImport()
    return (RI and RI.RankBase and RI.RankBase(id)) or id
end

local function ThreatBases(role)
    if not threatBases then
        threatBases = {}
        local roles = SpellDB and SpellDB.FOREVER_THREAT_ROLES
        local RI = ThreatImport()
        -- Higher order first (SpellDB.GetThreatOrder, the best value any rank has), then id.
        local seen, best = {}, {}
        for id, r in pairs(roles or {}) do
            local base = id
            if RI and RI.RankBase then base = RI.RankBase(id) or id end
            if not seen[base] then
                seen[base] = true
                threatBases[r] = threatBases[r] or {}
                table.insert(threatBases[r], base)
            end
            local order = SpellDB.GetThreatOrder(id) or 0
            if order > (best[base] or 0) then best[base] = order end
        end
        for _, list in pairs(threatBases) do
            table.sort(list, function(a, b)
                local oa, ob = best[a] or 0, best[b] or 0
                if oa ~= ob then return oa > ob end
                return a < b
            end)
        end
    end
    return threatBases[role]
end

local function PlainRead(fn, ...)
    if not fn then return nil end
    local ok, value = pcall(fn, ...)
    if not ok or BlizzardAPI.IsSecretValue(value) then return nil end
    return value
end

--- The first ready, usable spell of that threat role you know (highest rank), in the role's
--- order: one in range if there is one, else the first that is out of range, so the button
--- still shows (its hotkey red, like the interrupt) and you can close the distance.
local function ThreatSpell(role)
    local RI = ThreatImport()
    local bases = ThreatBases(role)
    if not bases then return nil end
    local outOfRange
    for _, base in ipairs(bases) do
        local id
        if RI and RI.HighestKnownRank then
            id = RI.HighestKnownRank(base)
        elseif C_SpellBook.IsSpellKnown and C_SpellBook.IsSpellKnown(base) then
            id = base
        end
        if id and BlizzardAPI.IsSpellReady(id) == true then
            local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
            if usable == true and notEnough ~= true then
                if BlizzardAPI.AbilityInRange(id) ~= false then return id end
                outOfRange = outOfRange or id
            end
        end
    end
    return outOfRange
end

-- A group taunt (Challenging Shout, a long cooldown) only for a pack: this many enemies you are on
-- the threat list of, in combat, each attacking someone else. Three is the queue's own pack size
-- (its area tier starts at three enemies).
local GROUP_TAUNT_ENEMIES = 3

--- Are enough nameplate enemies loose: you on their threat list, but not the one they attack
--- (UnitDetailedThreatSituation's isTanking false)? Plain reads only; an unknown plate does not
--- count. Stops at the pack size.
local function HasLoosePack()
    local plates = BlizzardAPI.NAMEPLATE_UNITS
    local n = 0
    for i = 1, #plates do
        local unit = plates[i]
        if PlainRead(UnitExists, unit) == true and PlainRead(UnitCanAttack, "player", unit) == true
           and PlainRead(UnitDetailedThreatSituation, "player", unit) == false then
            n = n + 1
            if n >= GROUP_TAUNT_ENEMIES then return true end
        end
    end
    return false
end

--- A group taunt for a pack, cheapest test first (this runs every update for a tank): you have
--- one ready, your target is inside its reach (that spell's own radius: Challenging Shout 10
--- yards, Stoneclaw Totem 8), then the nameplate count. The nameplates cannot
--- say how far each loose enemy is, so the target in reach stands in for "the pack is on you";
--- an inference, and unknown distance offers nothing.
--- @return number|nil spell - the group taunt to press, nil when none is wanted
local function WantsGroupTaunt()
    local spell = ThreatSpell("groupTaunt")
    local reach = spell and SpellDB.GetAreaRadius(spell)
    if not reach or SpellDB.IsTargetWithin(reach) ~= true then return nil end
    if not HasLoosePack() then return nil end
    return spell
end

--- The wanted threat role, and its spell when choosing the role already resolved it.
local function WantedRole()
    if PlainRead(UnitExists, "target") ~= true or PlainRead(UnitCanAttack, "player", "target") ~= true then
        return nil
    end
    local others = BlizzardAPI.IsGrouped and BlizzardAPI.IsGrouped() == true
    if not others and PlainRead(UnitExists, "pet") ~= true then return nil end
    if C_Secrets and C_Secrets.ShouldUnitThreatStateBeSecret
       and PlainRead(C_Secrets.ShouldUnitThreatStateBeSecret, "player", "target") ~= false then
        return nil
    end
    local state = PlainRead(UnitThreatSituation, "player", "target")
    if type(state) ~= "number" then return nil end   -- not on its threat list, or unknown
    if not SpellDB.IsPlayerTank() then
        if state >= 1 then return "drop" end
        return nil
    end
    local groupTaunt = WantsGroupTaunt()
    if groupTaunt then return "groupTaunt", groupTaunt end
    local tanking = PlainRead(UnitDetailedThreatSituation, "player", "target")
    if tanking == false then return "taunt" end
    if tanking == true then
        local lead = PlainRead(UnitThreatLeadSituation, "player", "target")
        if lead == 1 or lead == 2 then return "boost" end
    end
    return nil
end

--- The threat role wanted on the target right now: "drop", "taunt", "groupTaunt", "boost", or nil.
function DefensiveEngine.WantedThreatRole()
    return (WantedRole())
end

--- The Threat button's press (the spell for WantedThreatRole), or nil while nothing about
--- threat needs a press, the button is off, or it is out of combat.
function DefensiveEngine.GetThreatCue(profile, inCombat)
    if not (inCombat and profile and profile.defensives and profile.defensives.threatCues == true) then
        return nil
    end
    local role, spell = WantedRole()
    if not role then return nil end
    return spell or ThreatSpell(role)
end

-- A pure heal over time (SpellDB.GetPureHotDuration: Renew, Rejuvenation) is held the same
-- way after our own cast on ourselves: a recast while it ticks restarts it and wastes the
-- ticks left, and with no cooldown it would otherwise be offered again at once. The hold is
-- its duration less its refresh lead, keyed by the rank base so any rank's cast holds every
-- rank. One entry per rank base: { aura = base, hot = true, dur = the cast rank's hold, set
-- when a cast arms it, seenTicking = the Cooldown Manager showed it since that cast }.
local hotHoldByBase = {}    -- rank base -> entry
local hotHoldOf = {}        -- spellID -> its entry, or false for a spell that is not a pure HoT

local function HotHoldEntry(spellID)
    local entry = hotHoldOf[spellID]
    if entry ~= nil then return entry or nil end
    if not (SpellDB.GetPureHotDuration and SpellDB.GetPureHotDuration(spellID)) then
        hotHoldOf[spellID] = false
        return nil
    end
    local RI = LibStub("JustAC-RotationImport", true)
    local base = spellID
    if RI and RI.RankBase then base = RI.RankBase(spellID) or spellID end
    entry = hotHoldByBase[base]
    if not entry then
        entry = { aura = base, hot = true, dur = 0 }
        hotHoldByBase[base] = entry
    end
    hotHoldOf[spellID] = entry
    return entry
end

-- A debuff that weakens the enemy (Demoralizing Shout, Hex of Weakness) is held like a heal
-- over time: from your own confirmed cast, for its duration, since the enemy's debuffs are
-- unreadable in combat. Whoever it was cast on. While it runs, a Cooldown Manager icon that
-- tracks it decides for the current target (EnemyIconSays). Without one, a new target drops
-- a single-target one, and an area one (radius) stays held when the new target is within its
-- radius, decided at the first read after the change (HeldLockoutEntry).
local enemyHoldOf, enemyHoldByBase = {}, {}
local function EnemyHoldEntry(spellID)
    local entry = enemyHoldOf[spellID]
    if entry ~= nil then return entry or nil end
    local seconds = SpellDB.GetEnemyMitigationDuration and SpellDB.GetEnemyMitigationDuration(spellID)
    if not seconds then
        enemyHoldOf[spellID] = false
        return nil
    end
    local RI = LibStub("JustAC-RotationImport", true)
    local base = spellID
    if RI and RI.RankBase then base = RI.RankBase(spellID) or spellID end
    entry = enemyHoldByBase[base]
    if not entry then
        entry = { aura = base, enemy = true, selfOnly = true, dur = seconds,
                  radius = SpellDB.GetAreaRadius(spellID) }
        enemyHoldByBase[base] = entry
    end
    enemyHoldOf[spellID] = entry
    return entry
end

local function LockoutEntry(spellID)
    if not SpellDB then return nil end
    local entry = SpellDB.GetSelfLockout and SpellDB.GetSelfLockout(spellID)
    if entry then return entry end
    return HotHoldEntry(spellID) or EnemyHoldEntry(spellID)
end

--- UNIT_SPELLCAST_SENT for the player: arm the hold when a lockout spell targets the player.
--- A SENT that arms nothing leaves an armed cast alone (an off-global press can land between
--- a cast's SENT and its SUCCEEDED); SUCCEEDED matches by castGUID, so a stale pair starts nothing.
function DefensiveEngine.NoteSpellcastSent(targetName, castGUID, spellID)
    spellID, castGUID = Unsecret(spellID), Unsecret(castGUID)
    if type(spellID) ~= "number" or castGUID == nil then return end
    local entry = LockoutEntry(spellID)
    if not entry then return end
    if not entry.selfOnly then
        targetName = Unsecret(targetName)
        if type(targetName) ~= "string" or targetName == "" then return end
        local ok, isSelf = pcall(UnitIsUnit, targetName, "player")
        if not ok or Unsecret(isSelf) ~= true then return end
    end
    if entry.enemy then
        entry.dur = SpellDB.GetEnemyMitigationDuration(spellID) or entry.dur
    elseif entry.hot then
        -- This rank's hold: its duration less the lead a recast needs to land as it ends.
        local lead = BlizzardAPI.GetPeriodicRefreshLead and BlizzardAPI.GetPeriodicRefreshLead(spellID) or 0
        entry.dur = math.max(0, SpellDB.GetPureHotDuration(spellID) - lead)
    end
    pendingSelfLockout.guid, pendingSelfLockout.entry = castGUID, entry
end

--- UNIT_SPELLCAST_SUCCEEDED for the player: start the hold for the armed cast.
--- @return boolean started - true when a hold began (the defensive queue should rebuild)
function DefensiveEngine.NoteSpellcastSucceeded(castGUID)
    local guid = pendingSelfLockout.guid
    if guid == nil or Unsecret(castGUID) ~= guid then return false end
    local entry = pendingSelfLockout.entry
    pendingSelfLockout.guid, pendingSelfLockout.entry = nil, nil
    selfLockedUntil[entry.aura] = GetTime() + entry.dur
    entry.seenTicking, entry.readAt = nil, nil
    entry.castTarget, entry.recheck = true, nil
    if AuraClock then AuraClock.Touch() end
    return true
end

--- The Cooldown Manager's plain answer for a held entry's aura: true / false, nil when it does
--- not answer. Read once per tick (the queue build and the icon's clock both ask), and an icon
--- that has shown the aura since our cast is remembered (entry.seenTicking).
local function ReadIcon(entry, now)
    if entry.readAt == now then return entry.iconActive end
    entry.readAt, entry.iconActive = now, nil
    if not (MaintenanceTracker and MaintenanceTracker.IsTrackedAuraActive) then return nil end
    local ok, active = pcall(MaintenanceTracker.IsTrackedAuraActive, entry.aura)
    if not ok then return nil end
    active = Unsecret(active)
    if active == true then entry.seenTicking = true end
    if active == true or active == false then entry.iconActive = active end
    return entry.iconActive
end

--- Has a held heal over time ended early (dispelled, cancelled)? Only the Cooldown Manager
--- can say, and only as a change: its icon showed the heal ticking since our cast and now
--- shows it gone. An icon that never showed it, or does not answer, ends nothing.
local function HotEndedEarly(entry, now)
    return ReadIcon(entry, now) == false and entry.seenTicking == true
end

--- Does the Cooldown Manager show our held enemy debuff on the current target? Its tracked
--- icon follows the current target (measured 2026-11-24, grouped dungeon: it went out as a
--- target died, and on each switch read one steady answer that a press then confirmed).
--- true / false while it answers; nil when it does not (not tracked, viewer hidden), and
--- false is nil on the cast's own target until the icon has shown the debuff there, since
--- the icon trails the cast.
local function EnemyIconSays(entry, now)
    local active = ReadIcon(entry, now)
    if active == true then return true end
    if active == false and (entry.seenTicking or not entry.castTarget) then return false end
    return nil
end

--- The lockout entry holding this spell (any rank) right now, or nil.
local function HeldLockoutEntry(spellID)
    if not next(selfLockedUntil) then return nil end
    -- Prune every expired hold first, so the next() early-out holds even when no spell
    -- sharing an aura is ever asked about again (e.g. Avenging Wrath alone).
    local now, pruned = GetTime(), false
    for aura, untilAt in pairs(selfLockedUntil) do
        if now >= untilAt then
            selfLockedUntil[aura], pruned = nil, true
        end
    end
    if pruned and AuraClock then AuraClock.Touch() end
    if not next(selfLockedUntil) then return nil end
    local entry = LockoutEntry(spellID)
    if not entry or entry.applyOnly or selfLockedUntil[entry.aura] == nil then return nil end
    -- Our enemy debuff while its clock runs: the Cooldown Manager's icon, when it answers,
    -- decides for the current target. Shown holds it; not shown offers it, and the clock is
    -- kept for a target that still has it. A silent icon leaves it to the inference below.
    if entry.enemy then
        local says = EnemyIconSays(entry, now)
        if says == true then
            entry.recheck = nil
            return entry
        elseif says == false then
            return nil
        end
    end
    -- After a target change, with no icon answer: an area debuff is inferred on the new target
    -- only while it stands within the debuff's radius (the cast reached every enemy that
    -- close). Farther, a range nothing settles, or a single-target debuff offers it again. An
    -- inference: an enemy that walked in after the cast is taken as covered, and is covered
    -- again by the next cast when the hold ends.
    if entry.recheck then
        entry.recheck = nil
        if not (entry.radius and SpellDB.IsTargetWithin
                and SpellDB.IsTargetWithin(entry.radius) == true) then
            selfLockedUntil[entry.aura] = nil
            if AuraClock then AuraClock.Touch() end
            return nil
        end
    end
    if entry.hot and HotEndedEarly(entry, now) then
        selfLockedUntil[entry.aura] = nil
        if AuraClock then AuraClock.Touch() end
        return nil
    end
    return entry
end

--- A new target: an enemy debuff held on the last one is decided again at the next read, by
--- the Cooldown Manager's icon when it answers, else by the new target's distance for an area
--- debuff (the range read here could still describe the old target). A single-target one
--- with no icon answer says nothing about this target and is offered again.
function DefensiveEngine.OnTargetChanged()
    local changed = false
    for aura, entry in pairs(enemyHoldByBase) do
        if selfLockedUntil[aura] then
            entry.recheck, entry.castTarget = true, nil
            entry.seenTicking, entry.readAt = nil, nil
            changed = true
        end
    end
    if changed and AuraClock then AuraClock.Touch() end
end

--- Is this spell (any rank) inside a self-lockout hold?
function DefensiveEngine.IsSelfLockedOut(spellID)
    return HeldLockoutEntry(spellID) ~= nil
end

-- The lockout's time left on the held icon: exact, timed from our own confirmed cast.
if AuraClock then
    AuraClock.RegisterProvider(function(spellID)
        local entry = HeldLockoutEntry(spellID)
        if not entry then return nil end
        local untilAt = selfLockedUntil[entry.aura]
        return AuraClock.LOCKOUT, entry.aura, untilAt - entry.dur, entry.dur
    end)
end

-- Evaluate one positive list entry, memoized per GetTime() tick. The memo table
-- doubles as the tier-buffer element: spellID/isItem/isProcced/unusable/noResources
-- are the display fields AppendUsableSpells copies out; usableGate/realProc drive
-- the buffer choice.
-- Aura-linked hints (SpellDB.DEFENSIVE_AURA_HINTS) can float a ready button into the
-- procced tier (its trigger aura is present, e.g. heavy stagger → purify) or sink one
-- to the unusable tier (its mitigation buff is already active).
local function EvalDefensiveSpell(entry, profile, locActive, now)
    local m = defensiveEvalMemo[entry]
    if not m then m = {}; defensiveEvalMemo[entry] = m
    elseif m.t == now then return m end
    m.t = now

    local resolvedID = BlizzardAPI.ResolveSpellID(entry)
    m.spellID, m.isItem = resolvedID, false
    m.isProcced, m.unusable, m.noResources, m.realProc = false, nil, nil, false

    local isUsable, _, isProcced = BlizzardAPI.CheckDefensiveSpellState(resolvedID, profile)
    m.usableGate = isUsable or false
    if not isUsable then return m end

    -- Aura-linked ordering hints (tank active mitigation), base-resolved.
    local hint = SpellDB and SpellDB.GetDefensiveAuraHint and SpellDB.GetDefensiveAuraHint(entry)
    if hint and hint.sinkAura and not isProcced
        and BlizzardAPI.IsAuraActive("player", hint.sinkAura) then
        -- Mitigation buff already rolling: a re-press isn't the priority.
        -- Order-only park with the on-CD entries; the icon renders normally.
        m.unusable, m.noResources = true, false
    elseif isProcced then
        m.isProcced, m.realProc = true, true
    else
        -- Cooldown check via centralized IsSpellReady (engine cooldown state).
        -- Under loss of control the castability check is skipped: the CC
        -- reports every spell uncastable, which would collapse the ready vs
        -- on-CD split and shuffle the whole queue the moment a stun lands.
        -- IsSpellReady reads cooldown state only, so it stays honest while CC'd -
        -- the order holds and the renderer greys the icons on its own.
        if not BlizzardAPI.IsSpellReady(resolvedID) then
            m.unusable, m.noResources = true, false
        elseif DefensiveEngine.IsSelfLockedOut(resolvedID) then
            -- Usable by the game's account, but a self-recast would be refused ("immune").
            -- Parked with the on-cooldown entries, like a running cooldown.
            m.unusable, m.noResources = true, false
        elseif not locActive then
            local castable, notEnoughResources = BlizzardAPI.IsSpellUsable(resolvedID)
            if not castable then
                m.unusable, m.noResources = true, notEnoughResources
            end
        end
        if not m.unusable and hint and hint.floatAuras then
            -- Aura-linked float: trigger aura present and the button is ready
            -- (e.g. heavy stagger → purify). Treated like a proc: front of the
            -- queue, surfaced at any health level. Unlike real procs this only
            -- applies to READY buttons - the ready/resource checks above ran.
            for _, auraID in ipairs(hint.floatAuras) do
                -- The aura cache only scans HELPFUL auras and learns nothing new in combat,
                -- and these triggers are debuffs gained mid-fight (stagger) - so ask the
                -- game directly too. nil when the aura is secret: then no float, as before.
                local ok, live = pcall(C_UnitAuras.GetPlayerAuraBySpellID, auraID)
                if BlizzardAPI.IsAuraActive("player", auraID) or (ok and live ~= nil) then
                    m.isProcced = true
                    break
                end
            end
        end
    end
    return m
end

-- Item counterpart (negative list entry); same memo contract.
local function EvalDefensiveItem(entry, profile, now)
    local m = defensiveEvalMemo[entry]
    if not m then m = {}; defensiveEvalMemo[entry] = m
    elseif m.t == now then return m end
    m.t = now

    local itemID = -entry
    m.spellID, m.isItem = itemID, true
    m.isProcced, m.unusable, m.noResources, m.realProc = false, nil, nil, false

    -- Per-item settings: combat hide + linked aura suppression
    local itemSettings = profile.defensives.itemSettings and profile.defensives.itemSettings[itemID]
    local suppress = false
    if itemSettings then
        if itemSettings.combatHide and InCombatLockdown() then
            suppress = true
        end
        if not suppress and itemSettings.linkedAura and BlizzardAPI.IsAuraActive("player", itemSettings.linkedAura) then
            suppress = true
        end
    end
    if suppress then
        m.usableGate = false
        return m
    end
    local isUsable, hasItem = BlizzardAPI.CheckDefensiveItemState(itemID)
    m.usableGate = hasItem or false
    if hasItem and not isUsable then
        -- Item on cooldown - show greyed out (parity with spell behavior)
        m.unusable, m.noResources = true, false
    end
    return m
end

--- A free heal with nothing to heal (player provably full, nobody low): the gate that
--- suppresses its proc glow (UIRenderer), so order and glow cannot disagree.
local function HealNotNeeded(resolvedID)
    return SpellDB and SpellDB.IsHealingSpell and SpellDB.IsHealingSpell(resolvedID)
        and BlizzardAPI.IsHealingUnneeded and BlizzardAPI.IsHealingUnneeded() == true
end

-- leadOnly (optional) keeps only the entries placed in the lead tier below, so a proc kept
-- in its list place is never returned.
-- Returns up to maxCount usable spells/items, procs first (tiers below).
-- List entries: positive = spell ID, negative = item ID (-itemID).
-- IMPORTANT: the returned table is pooled (usableResults); consume it before the next call.
local function GetUsableDefensiveSpells(addon, spellList, maxCount, alreadyAdded, respectBlacklist, leadOnly)
    wipe(usableResults)
    if not spellList or maxCount <= 0 then return usableResults end

    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return usableResults end

    alreadyAdded = alreadyAdded or {}
    wipe(usableAddedHere)
    wipe(proccedBuffer)
    wipe(nonProccedBuffer)
    wipe(unusableBuffer)

    local now = GetTime()
    -- Resolved once per build: stun/fear/silence or an override bar is a state of the
    -- PLAYER, not of any one spell, so it must not feed the per-spell ordering decisions
    -- below. The same wide predicate the offensive queue and the item check use.
    local locActive = BlizzardAPI.IsPlayerAbilityLockout and BlizzardAPI.IsPlayerAbilityLockout()
    -- Rage and energy refill on their own within seconds, so a short wait for them is no
    -- reason to reorder: a spell short of rage keeps its list place (it still renders as
    -- unaffordable), as in the offensive queue, instead of swapping with the next entry on
    -- every press and swing (2026-11-23 capture: Demoralizing Shout against a potion). Mana
    -- does not come back by itself in a fight, so with mana a spell you cannot afford still
    -- sinks behind what you can use. Read once per build; unknown keeps the old ordering.
    local powerOk, powerType = pcall(UnitPowerType, "player")
    local refills = powerOk and not BlizzardAPI.IsSecretValue(powerType) and Enum and Enum.PowerType
        and (powerType == Enum.PowerType.Rage or powerType == Enum.PowerType.Energy)

    -- Single pass: categorize spells into three priority tiers:
    --   1. Procced (instant/free cast - highest priority)
    --   2. Castable non-procced (usable, off CD - mid priority, user list order; with rage or
    --      energy also one only short of it)
    --   3. Unusable (on CD, or lacking mana - de-prioritized to end)
    -- Per-spell state comes from the per-tick memo; this loop is pure categorization.
    for _, entry in ipairs(spellList) do
        if entry and entry > 0
           and not (respectBlacklist and SpellQueue and SpellQueue.IsSpellBlacklisted
               and SpellQueue.IsSpellBlacklisted(entry)) then
            local m = EvalDefensiveSpell(entry, profile, locActive, now)
            m.storedID = entry
            local resolvedID = m.spellID
            -- Check both the original and resolved IDs to handle proc injection cross-dedup
            if m.usableGate and not alreadyAdded[entry] and not alreadyAdded[resolvedID]
                and not usableAddedHere[resolvedID] then
                if m.unusable then
                    if refills and m.noResources == true then
                        nonProccedBuffer[#nonProccedBuffer + 1] = m
                    else
                        unusableBuffer[#unusableBuffer + 1] = m
                    end
                elseif m.realProc then
                    -- Per-spell proc-priority pin (stored id first, then resolved - see helper)
                    local procPriority = ProcPriorityEnabled(profile, entry, resolvedID)
                    -- A free heal with nothing to heal (player provably full, nobody
                    -- low) does not get to reorder the cluster around itself - the
                    -- same gate that suppresses its glow, so the two can't disagree.
                    -- Still marked procced: if the situation changes mid-list it
                    -- renders normally on the next build.
                    if HealNotNeeded(resolvedID) then
                        nonProccedBuffer[#nonProccedBuffer + 1] = m
                    elseif procPriority then
                        proccedBuffer[#proccedBuffer + 1] = m
                    else
                        -- Procced but priority disabled: keep in list order, still marked procced for glow
                        nonProccedBuffer[#nonProccedBuffer + 1] = m
                    end
                elseif m.isProcced then
                    -- Aura-linked float (see EvalDefensiveSpell): proc-tier placement.
                    proccedBuffer[#proccedBuffer + 1] = m
                else
                    nonProccedBuffer[#nonProccedBuffer + 1] = m
                end
                usableAddedHere[resolvedID] = true
                usableAddedHere[entry] = true  -- also mark original so it isn't reprocessed
            end
        elseif entry and entry < 0 and not alreadyAdded[entry] and not alreadyAdded[-entry] and not usableAddedHere[entry] then
            local m = EvalDefensiveItem(entry, profile, now)
            if m.usableGate then
                if m.unusable then
                    unusableBuffer[#unusableBuffer + 1] = m
                else
                    nonProccedBuffer[#nonProccedBuffer + 1] = m
                end
                usableAddedHere[entry] = true
                usableAddedHere[m.spellID] = true
            end
        end
    end

    -- Merge in priority order: procced → castable → on-CD/unusable.
    for _, e in ipairs(proccedBuffer) do
        if #usableResults >= maxCount then break end
        usableResults[#usableResults + 1] = e
    end
    if leadOnly then return usableResults end
    for _, e in ipairs(nonProccedBuffer) do
        if #usableResults >= maxCount then break end
        usableResults[#usableResults + 1] = e
    end
    for _, e in ipairs(unusableBuffer) do
        if #usableResults >= maxCount then break end
        usableResults[#usableResults + 1] = e
    end

    return usableResults
end

-- Append usable defensive spells from a spell list into a results table with dedup tracking.
-- With leadOnly (see GetUsableDefensiveSpells) only the lead tier is appended: a proc kept
-- in its list place (Proc Priority off, or a free heal with nothing to heal) still glows,
-- but is left for the list pass.
-- The evaluation tables returned by GetUsableDefensiveSpells are per-tick memo state;
-- entries are COPIED into pooled result tables here so the queue a surface holds on to
-- is never mutated by a later pass or the other surface's build.
AppendUsableSpells = function(addon, results, spellList, maxIcons, alreadyAdded, respectBlacklist, leadOnly)
    if #results >= maxIcons then return end
    local spells = GetUsableDefensiveSpells(addon, spellList, maxIcons - #results, alreadyAdded,
        respectBlacklist, leadOnly)
    for _, m in ipairs(spells) do
        local e = PushEntry(results, m.spellID, m.isItem, m.isProcced, m.unusable, m.noResources)
        e.storedID = m.storedID
        alreadyAdded[m.spellID] = true
    end
end

local precombatPetAdded = {}
local function AppendPrecombatPetRez(addon, results, alreadyAdded, maxIcons)
    if #results >= maxIcons or not PetNeedsRez(addon) then return end
    -- Precombat owns this offer even when the offensive queue still shows it.
    -- Only entries already in this cluster may block the handoff.
    wipe(precombatPetAdded)
    for _, entry in ipairs(results) do
        if entry.spellID then precombatPetAdded[entry.spellID] = true end
        if entry.storedID then precombatPetAdded[entry.storedID] = true end
    end
    local petRezSpells = DefensiveEngine.GetClassSpellList(addon, "petRezSpells")
    local spells = GetUsableDefensiveSpells(addon, petRezSpells, 1, precombatPetAdded, true)
    local m = spells[1]
    if not m then return end

    local entry = PushEntry(results, m.spellID, false, false, m.unusable, m.noResources, true)
    entry.storedID = m.storedID
    alreadyAdded[m.spellID] = true
    alreadyAdded[m.storedID] = true
end

-- Hunter pet happiness (C_PetInfo.GetPetHappiness: plain on Forever, measured on a hunter pet;
-- 1 unhappy = 75% pet damage, 2 content = 100%, 3 happy = 125%). Out of combat a pet below
-- happy is worth feeding; while it is already eating the reminder waits. Pets without
-- happiness (a warlock's demon) read nil and never ask. Blacklisting Feed Pet turns it off.
local FEED_PET, FEED_PET_EFFECT, PET_HAPPY = 6991, 1539, 3
local feedPetList = { FEED_PET }
local function AppendPrecombatPetFeed(addon, results, alreadyAdded, maxIcons)
    if #results >= maxIcons or alreadyAdded[FEED_PET] then return end
    if not (C_PetInfo and C_PetInfo.GetPetHappiness) then return end
    if not (BlizzardAPI and BlizzardAPI.GetPetStatus and BlizzardAPI.GetPetStatus() == "alive") then return end
    local ok, happiness = pcall(C_PetInfo.GetPetHappiness)
    if not ok or BlizzardAPI.IsSecretValue(happiness) or type(happiness) ~= "number"
       or happiness >= PET_HAPPY then return end
    if BlizzardAPI.GetAuraStackAtLeast
       and BlizzardAPI.GetAuraStackAtLeast("pet", FEED_PET_EFFECT, 1) == true then return end
    local spells = GetUsableDefensiveSpells(addon, feedPetList, 1, alreadyAdded, true)
    local m = spells[1]
    if not m then return end
    local entry = PushEntry(results, m.spellID, false, false, m.unusable, m.noResources, true)
    entry.storedID = m.storedID
    alreadyAdded[m.spellID] = true
end

-- Reorder a defensive list by health band, stable within each tier so the user's
-- configured order is preserved as the tiebreaker. One ordering per band, which is
-- the whole point of grading the health read: what leads the cluster should be what
-- the situation actually calls for.
--   MITIGATE - chip damage. Cheap walls lead, panic buttons sit at the bottom.
--   MAJOR    - a real hit taken. Big heals lead, walls behind them.
--   PANIC    - about to die. Immunity bubbles jump everything.
-- Returns the pooled emergencyOrderBuf (wiped per call) - consume before the next rebuild.
local emergencyOrderBuf = {}
local TIER_ORDER_BY_BAND = {
    [BAND_PANIC]    = { 1, 2, 4, 3 },  -- bubble -> big heal -> wall -> rest
    [BAND_MAJOR]    = { 2, 4, 1, 3 },  -- big heal -> wall -> bubble -> rest
    [BAND_MITIGATE] = { 4, 3, 2, 1 },  -- wall -> rest -> big heal -> bubble
}
local function OrderByEmergencyTier(list)
    wipe(emergencyOrderBuf)
    -- BAND_MAJOR is the fallback, not BAND_MITIGATE: this is only reached when the
    -- caller has decided the cluster needs reordering at all, and under-reacting to
    -- an unreadable band is the worse of the two mistakes.
    local order = TIER_ORDER_BY_BAND[healthBand] or TIER_ORDER_BY_BAND[BAND_MAJOR]
    local n = 0
    for i = 1, #order do
        local tier = order[i]
        for _, sid in ipairs(list) do
            if (SpellDB and SpellDB.GetDefenseTier and SpellDB.GetDefenseTier(sid) or 3) == tier then
                n = n + 1
                emergencyOrderBuf[n] = sid
            end
        end
    end
    -- Sweep whatever no order array named. Walking the order arrays used to mean a
    -- tier missing from one of them vanished from the queue outright - a lost
    -- defensive, not a mis-sorted one - enforced only by a comment. This turns that
    -- into "it trails", so adding a fifth tier can never silently hide a button.
    -- ponytail: O(n^2) sweep, but n is the length of one configured list (not cut to the
    -- icon count yet) and the guard means it does not run at all while the arrays are complete.
    if n < #list then
        for _, sid in ipairs(list) do
            local seen = false
            for j = 1, n do
                if emergencyOrderBuf[j] == sid then seen = true break end
            end
            if not seen then
                n = n + 1
                emergencyOrderBuf[n] = sid
            end
        end
    end
    return emergencyOrderBuf
end

-- Pre-cache base cooldowns for the current spec's defensive list. MUST run OUT of combat.
-- Only tier-2 big heals actually need it (bubbles + items are always hold-worthy), but
-- caching the whole list is cheap and keeps the combat-time reads pure table lookups.
-- GetBaseCooldownSeconds self-caches OOC (shared impl in BlizzardAPI/CooldownTracking).
function DefensiveEngine.PreCacheDefensiveCooldowns(addon)
    local list = DefensiveEngine.GetClassSpellList(addon, "defensiveSpells")
    if not list then return end
    for _, sid in ipairs(list) do
        if sid and sid > 0 then
            BlizzardAPI.GetBaseCooldownSeconds(sid)
            local resolved = BlizzardAPI.ResolveSpellID and BlizzardAPI.ResolveSpellID(sid)
            if resolved and resolved ~= sid then BlizzardAPI.GetBaseCooldownSeconds(resolved) end
        end
    end
end

-- "Hold-worthy" = a genuine save-it-for-emergency panic button: immunity bubbles (always),
-- heal items (pots / healthstone), and big instant heals whose BASE cooldown is long enough
-- to be worth holding (>= HOLD_MIN_COOLDOWN). Short / resource-gated rotational heals (Death
-- Strike, Victory Rush, Word of Glory) have ~0 base CD, so they're NOT held - they show and
-- order normally. Base CD is a pure read from the OOC-populated cache; never a live/secret read.
local HOLD_MIN_COOLDOWN = 60  -- seconds

local function TierOf(sid)
    return (SpellDB and SpellDB.GetDefenseTier and SpellDB.GetDefenseTier(sid)) or 3
end

-- sid = raw list id (negative = heal item) OR a resolved entry's spellID with
-- isItem passed explicitly (entry.spellID, entry.isItem). Items are always held.
local function IsHoldWorthy(sid, isItem)
    if isItem then return true end
    if not sid then return false end
    if sid < 0 then return true end
    local tier = TierOf(sid)
    if tier == 1 then return true end                                   -- immunity bubble
    -- Tier 4 (pre-emptive walls) falls through to false below: they are meant to be pressed
    -- BEFORE the damage lands, so parking them until low health inverts the advice.
    -- Cache-only peek: this runs per defensive rebuild in combat, and the full
    -- getter would re-hit GetSpellBaseCooldown on every call while its result
    -- is secret (misses are deliberately not cached). The OOC precache fills it.
    if tier == 2 then return BlizzardAPI.PeekBaseCooldownSeconds(sid) >= HOLD_MIN_COOLDOWN end
    return false
end

-- Bottom-ordering rank above the low-health threshold: 0 = filler/mitigation + rotational
-- heals (stay up top in the user's order), 1 = hold-worthy big heal / heal item, 2 = immunity
-- bubble (very bottom). Combat-safe: tier is static, base CD is a cached OOC value.
local function EmergencyRank(sid)
    if not IsHoldWorthy(sid) then return 0 end
    if sid > 0 and TierOf(sid) == 1 then return 2 end  -- immunity bubble → very bottom
    return 1  -- hold-worthy big heal / heal item
end

-- Reorder so emergency panic buttons sink to the end (big heals, then bubbles at the very
-- bottom), keeping fillers/mitigation up top in the user's order. Stable within each rank.
-- Fresh pooled table; consume before the next call (mutually exclusive with
-- OrderByEmergencyTier - low- vs high-health branches).
local emergencyLastBuf = {}
local function OrderEmergencyLast(list)
    wipe(emergencyLastBuf)
    for rank = 0, 2 do
        for _, sid in ipairs(list) do
            if EmergencyRank(sid) == rank then
                emergencyLastBuf[#emergencyLastBuf + 1] = sid
            end
        end
    end
    return emergencyLastBuf
end

local resolvedPotionID = nil   -- the item the Emergency Potion entry became, this build

-- The player's own "wait until below" for an entry: a percent, "off" (never waits), or nil
-- for Auto (the spell's own default level, else the rule for its kind). Spells are keyed by the id stored in the
-- list, then by the form a talent turned them into; items by item id. The Emergency Potion
-- entry has its own, because the pot it fires changes with what is in your bags - an item's
-- own setting still wins when that pot has one.
local function WaitSetting(def, e)
    if e.isItem then
        local s = def.itemSettings and def.itemSettings[e.spellID]
        if s and s.waitBelow ~= nil then return s.waitBelow end
        if e.spellID == resolvedPotionID then return def.emergencyPotionWaitBelow end
        return nil
    end
    local ss = def.spellSettings
    if not ss then return nil end
    local s = e.storedID and ss[e.storedID]
    if s and s.waitBelow ~= nil then return s.waitBelow end
    s = ss[e.spellID]
    return s and s.waitBelow
end

--- Is the player's health below `pct`? true / false, or nil when it cannot be told.
--- The same first two sources the health bands use: the threshold gate, then the exact
--- percent where the client still hands one over. NOT the vignette - it only knows one
--- line near 35%, and a guess cannot be allowed to hold a defensive back. Health reads
--- are a secret-value workaround the game can block per context or per patch, so nil is a
--- normal answer, and every caller must treat it as "show it".
local function PlayerBelow(pct)
    local below = BlizzardAPI.IsUnitHealthBelow and BlizzardAPI.IsUnitHealthBelow("player", pct)
    if below ~= nil then return below end
    if BlizzardAPI.GetPlayerHealthPercentSafe then
        local exact, estimated = BlizzardAPI.GetPlayerHealthPercentSafe()
        -- `<`, as the gate asks it, so a player exactly on the line reads the same either way.
        if exact and estimated == false then return exact < pct end
    end
    return nil
end

--- Auto, by kind. Big heals and heal items go live in the low band; an immunity bubble
--- only in the worst one - solo, a bubble at 45% mostly costs you damage, and the band
--- already gets there early while hits keep landing. Only where the band can SEE the worst
--- grade: the screen-vignette fallback never reports it, so there a bubble keeps the old
--- rule rather than waiting for a band that will not come.
local function AutoLive(entry, isLow)
    if not isLow then return false end
    if not entry.isItem and TierOf(entry.spellID) == 1
       and (healthBandSource == "gate" or healthBandSource == "percent") then
        return healthBand <= BAND_PANIC
    end
    return true
end

--- Auto's own level for an entry (SpellDB.GetDefaultWaitBelow), by the id in the list and
--- then by the form a talent turned it into. nil = the kind rule (AutoLive).
local function AutoWaitBelow(e)
    if e.isItem or not (SpellDB and SpellDB.GetDefaultWaitBelow) then return nil end
    return (e.storedID and SpellDB.GetDefaultWaitBelow(e.storedID)) or SpellDB.GetDefaultWaitBelow(e.spellID)
end

--- Does this defensive wait right now? The one answer both the ordering and the WAIT tag
--- use, so a waiting button can never sort ahead of a live one. A waiting entry stays in the
--- row, desaturated with a centered WAIT tag; only the "healthBased" display mode, above low
--- health, drops it along with everything else not called for. Procs are exempt (free,
--- highlighted opportunities placed by the proc pass), and so are pre-combat buffs, which are
--- use-now: a "wait" there would collide with the click overlay's own hint.
local function EntryWaits(def, e, isLow)
    if e.isProcced or e.precombat then return false end
    local w = WaitSetting(def, e)
    if w == nil then
        -- Auto with a level of its own: the same fail-safe as a level the player picks.
        local auto = AutoWaitBelow(e)
        if auto then return PlayerBelow(auto) == false end
        -- Auto by kind: the parked panic buttons wait for the band their kind calls for.
        return IsHoldWorthy(e.spellID, e.isItem) and not AutoLive(e, isLow)
    end
    -- FAIL SAFE: waits only on a DEFINITE "not below" (see PlayerBelow). "off": never.
    return type(w) == "number" and PlayerBelow(w) == false
end

--- In a form, a heal that works in it (Frenzied Regeneration, a potion) comes before the first heal
--- that would leave it (Healing Touch in Bear Form): leaving costs the form's armor and rage and a
--- global cooldown to shift back. Everything else keeps its place. Ahead of the waiting and called
--- sorts, so a called heal still beats an uncalled one. Only where the form data exists (WoW
--- Forever); otherwise the list as it was.
local formOrderBuf = {}
local function OrderFormHealsFirst(list)
    local RI = LibStub("JustAC-RotationImport", true)
    if not (RI and RI.LeavesForm) then return list end
    local first
    for i = 1, #list do
        if list[i] > 0 and RI.LeavesForm(list[i]) then first = i break end
    end
    if not first then return list end
    local function worksInForm(id)
        return id < 0 or (SpellDB.IsHealingSpell(id) and not RI.LeavesForm(id))
    end
    wipe(formOrderBuf)
    for i = 1, first - 1 do formOrderBuf[i] = list[i] end
    for pass = 1, 2 do
        for i = first, #list do
            if (pass == 1) == worksInForm(list[i]) then formOrderBuf[#formOrderBuf + 1] = list[i] end
        end
    end
    return formOrderBuf
end

--- The personal list with every entry that will wait moved behind the live ones (stable,
--- so the band's order still decides inside each half). Only this list waits: the group
--- lists carry no per-entry settings. Fills `waitingIDs` with the list ids that wait.
local waitSortBuf, waitScratch, waitingIDs = {}, {}, {}
local function SinkWaiting(def, list, isLow)
    wipe(waitSortBuf)
    wipe(waitingIDs)
    for pass = 1, 2 do
        for _, id in ipairs(list) do
            if pass == 1 then
                waitScratch.isItem = id < 0
                waitScratch.storedID = (id > 0) and id or nil
                waitScratch.spellID = (id < 0) and -id or (BlizzardAPI.ResolveSpellID(id) or id)
                if EntryWaits(def, waitScratch, isLow) then waitingIDs[id] = true end
            end
            if (pass == 2) == (waitingIDs[id] == true) then
                waitSortBuf[#waitSortBuf + 1] = id
            end
        end
    end
    return waitSortBuf
end

--------------------------------------------------------------------------------
-- What the situation calls for. In combat, when nothing in the personal list is called for,
-- nothing in it is lit. Only on confirmed reads: the health band from the gate or an exact
-- percent, and the count of enemies attacking the player (measured only on WoW Forever, nil
-- elsewhere). An unknown input (always the case on Retail) leaves the order as it was, and the
-- end of GetDefensiveSpellQueue lights by a simpler rule: while hurt, or on a free proc.
-- The damage queue's fight reads are reused for survival:
--   * aggro: the attacker count, and the target counts only while it is attacking you;
--   * relative level and kind: a boss, an elite or a regular enemy DANGEROUS_LEVEL_DELTA or
--     more levels above you, attacking you, is a dangerous fight, as two attackers are;
--   * time to die: the last enemy confirmed nearly dead (BlizzardAPI.IsFightEnding) ends every
--     call except the emergency ones; killing it is the answer.
-- Categories come from data: emergency entries (heal items, tier 1 and 2 panic buttons, Auto
-- levels) are called when their wait ends; enemy mitigation (SpellDB.GetEnemyMitigationDuration)
-- by a dangerous fight, or by being hurt with an enemy on you, and an area one also by a pack on
-- your side (group or pet) around you, whoever it attacks; tier 4 walls by being hurt in a
-- dangerous fight or badly hurt in any; everything else by being hurt. The player's own "wait
-- until below" wins: a level calls the entry below it, "off" always calls it.
--------------------------------------------------------------------------------
local DANGEROUS_ATTACKERS = 2
-- The damage queue's line for a regular target that makes a long, dangerous fight
-- (SpellQueue IsWorthwhileFight, HIGHER_LEVEL_FIGHT).
local DANGEROUS_LEVEL_DELTA = 3
-- A call outlives its condition this long (an 80% line crossed by every hit must not flip slot 1),
-- and ends at once when the entry is pressed (it goes on cooldown or is held).
local CALL_HOLD_SECONDS = 3

local calledUntil = {}       -- list id (negative = item) -> GetTime() a call lasts until
local calledIDs = {}         -- list id -> true, for the build in progress

--- Is the target attacking you and, by kind or level, a hard fight?
local function TargetDangerous()
    if not (BlizzardAPI.SafeUnitIsUnit and BlizzardAPI.SafeUnitIsUnit("targettarget", "player") == true) then
        return false
    end
    if PlainRead(UnitCanAttack, "player", "target") ~= true then return false end
    if BlizzardAPI.IsTargetBoss and PlainRead(BlizzardAPI.IsTargetBoss) == true then return true end
    local classification = PlainRead(UnitClassification, "target")
    if classification == "elite" or classification == "rareelite" or classification == "worldboss" then
        return true
    end
    local delta = BlizzardAPI.GetTargetLevelDelta and BlizzardAPI.GetTargetLevelDelta()
    return type(delta) == "number" and delta >= DANGEROUS_LEVEL_DELTA
end

--- Resolve the situation once per rebuild (both surfaces share it). Needs the health band,
--- so it runs after ResolveHealthState.
local function ResolveSituation(inCombat)
    local now = GetTime()
    if situation.at == now then return situation end
    situation.at = now
    situation.known, situation.attackers, situation.dangerous, situation.ending = false, nil, false, false
    situation.danger, situation.sidePack = nil, false
    if not inCombat then situation.reason = "out of combat" return situation end
    if healthBandSource ~= "gate" and healthBandSource ~= "percent" then
        situation.reason = "health unknown"
        return situation
    end
    local attackers = BlizzardAPI.GetPlayerAttackerCount and BlizzardAPI.GetPlayerAttackerCount()
    if type(attackers) ~= "number" then situation.reason = "attackers unknown" return situation end
    situation.known, situation.reason, situation.attackers = true, nil, attackers
    if attackers >= DANGEROUS_ATTACKERS then
        situation.dangerous, situation.danger = true, "pack"
    elseif attackers >= 1 and TargetDangerous() then
        situation.dangerous, situation.danger = true, "target"
    else
        situation.danger = "none"
    end
    situation.ending = attackers <= 1 and BlizzardAPI.IsFightEnding and BlizzardAPI.IsFightEnding() == true
    -- A pack on your side: with somebody else to protect (a group, or your own pet, as the
    -- Threat button counts them), the engaged count (enemies on you, your pet or your party)
    -- reaching the queue's pack size. Unreadable plates add nothing to that count, so this
    -- only ever adds a call.
    situation.sidePack = false
    if BlizzardAPI.GetEngagedEnemyCount
       and ((BlizzardAPI.IsGrouped and BlizzardAPI.IsGrouped() == true)
            or PlainRead(UnitExists, "pet") == true) then
        local engaged = BlizzardAPI.GetEngagedEnemyCount()
        situation.sidePack = type(engaged) == "number" and engaged >= GROUP_TAUNT_ENEMIES
    end
    return situation
end

--- Does the player's power come back by itself within seconds (rage, energy)? The same read
--- GetUsableDefensiveSpells orders by; false for mana and on an unreadable power type.
local function PowerRefills()
    local powerOk, powerType = pcall(UnitPowerType, "player")
    return (powerOk and not BlizzardAPI.IsSecretValue(powerType) and Enum and Enum.PowerType
        and (powerType == Enum.PowerType.Rage or powerType == Enum.PowerType.Energy)) or false
end

--- Does this entry's category call for it now? Emergency entries are decided by their wait.
local function CategoryCalls(e)
    if situation.ending then return false end
    local hurt = healthBand < BAND_HEALTHY
    if not e.isItem and SpellDB and SpellDB.GetEnemyMitigationDuration
       and SpellDB.GetEnemyMitigationDuration(e.storedID or e.spellID) then
        -- An area one weakens whoever the pack is hitting, so a pack on your side calls it
        -- whatever is attacking you. The plates cannot say how far each enemy is; the target
        -- inside the spell's own radius stands in for "the pack is around you" (an inference,
        -- as for the group taunt), and an unknown distance calls nothing.
        local radius = SpellDB.GetAreaRadius and SpellDB.GetAreaRadius(e.storedID or e.spellID)
        if radius and situation.sidePack and SpellDB.IsTargetWithin
           and SpellDB.IsTargetWithin(radius) == true then
            return true
        end
        if situation.attackers < 1 then return false end
        return situation.dangerous or hurt
    end
    if not e.isItem and TierOf(e.spellID) == 4 then
        return hurt and (situation.dangerous or healthBand <= BAND_MAJOR)
    end
    return hurt
end

--- Is this (not waiting) entry called for right now, before its live state is known?
local function EntryCalled(def, e, isLow)
    if e.isProcced then return true end
    local w = WaitSetting(def, e)
    if w == "off" then return true end
    if type(w) == "number" then return PlayerBelow(w) == true end
    if e.isItem or IsHoldWorthy(e.spellID, e.isItem) or AutoWaitBelow(e) then
        return not EntryWaits(def, e, isLow)
    end
    return CategoryCalls(e)
end

--- SinkWaiting's three-group form, used while the situation is known: called entries, then
--- live entries the situation does not call for, then waiting ones (stable inside each group,
--- so the band's order still decides). Fills waitingIDs and calledIDs.
local function SortForCall(def, list, isLow, now)
    wipe(waitSortBuf)
    wipe(waitingIDs)
    wipe(calledIDs)
    for _, id in ipairs(list) do
        waitScratch.isItem = id < 0
        waitScratch.storedID = (id > 0) and id or nil
        waitScratch.spellID = (id < 0) and -id or (BlizzardAPI.ResolveSpellID(id) or id)
        waitScratch.isProcced = nil
        if EntryWaits(def, waitScratch, isLow) then
            waitingIDs[id] = true
            calledUntil[id] = nil
        elseif EntryCalled(def, waitScratch, isLow) then
            calledIDs[id] = true
            calledUntil[id] = now + CALL_HOLD_SECONDS
        elseif calledUntil[id] and now < calledUntil[id] then
            calledIDs[id] = true
        else
            calledUntil[id] = nil
        end
    end
    for group = 1, 3 do
        for _, id in ipairs(list) do
            local g = (calledIDs[id] and 1) or (waitingIDs[id] and 3) or 2
            if g == group then waitSortBuf[#waitSortBuf + 1] = id end
        end
    end
    return waitSortBuf
end

-- Replace the Emergency Potion sentinel (a user-positioned tile in the defensive list)
-- with the chosen or best owned healing item, as an item entry. Returns the list as-is
-- when no sentinel is present; otherwise a resolved copy (never mutates the saved list).
-- choice: -1 = off (drop it), 0/nil = auto best owned, >0 = a specific owned item.
local emergencyResolveBuf = {}
local emergencyResolveTime, emergencyResolveSrc, emergencyResolveResult = -1, nil, nil
local function ResolveEmergencyDefensives(list, profile)
    if not list or not SpellDB or not SpellDB.EMERGENCY_POTION then return list end
    -- Per-tick cache: both surfaces resolve the same list within one rebuild, and the
    -- second call re-ran the sentinel scan + bag lookups and allocated a fresh copy.
    local now = GetTime()
    if emergencyResolveTime == now and emergencyResolveSrc == list then
        return emergencyResolveResult
    end

    local sentinel = SpellDB.EMERGENCY_POTION
    local hasSentinel = false
    for i = 1, #list do if list[i] == sentinel then hasSentinel = true; break end end

    local result
    resolvedPotionID = nil
    if not hasSentinel then
        result = list
    else
        local choice = profile.defensives.emergencyPotionChoice
        local potID
        if choice == -1 then
            potID = nil  -- disabled via the tile dropdown
        elseif choice and choice > 0 and (C_Item.GetItemCount(choice) or 0) > 0
           and not (SpellDB.IsItemUsable and SpellDB.IsItemUsable(choice) == false) then
            -- An owned choice the player cannot use (level, zone) falls back to auto, as an
            -- unowned one does; the saved choice itself is kept.
            potID = choice
        elseif SpellDB.GetBestHealingItem then
            potID = SpellDB.GetBestHealingItem()
        end

        resolvedPotionID = potID
        wipe(emergencyResolveBuf)
        for i = 1, #list do
            local e = list[i]
            if e == sentinel then
                if potID then emergencyResolveBuf[#emergencyResolveBuf + 1] = -potID end
            else
                emergencyResolveBuf[#emergencyResolveBuf + 1] = e
            end
        end
        result = emergencyResolveBuf
    end
    emergencyResolveTime, emergencyResolveSrc, emergencyResolveResult = now, list, result
    return result
end

local personalDefensiveList, maintainedProtectionList = {}, {}
local function SplitMaintainedProtection(spells)
    wipe(personalDefensiveList)
    wipe(maintainedProtectionList)
    for _, id in ipairs(spells or {}) do
        local list = personalDefensiveList
        if id > 0 and SpellDB and SpellDB.IsMaintainedProtection(id) then
            list = maintainedProtectionList
        end
        list[#list + 1] = id
    end
    return personalDefensiveList, maintainedProtectionList
end

local function AppendMaintainedProtection(addon, results, spells, maxIcons, alreadyAdded)
    local profile = addon:GetProfile()
    local now = GetTime()
    local locked = BlizzardAPI.IsPlayerAbilityLockout and BlizzardAPI.IsPlayerAbilityLockout()
    if locked then return end
    for _, id in ipairs(spells) do
        if #results >= maxIcons then break end
        local m = EvalDefensiveSpell(id, profile, locked, now)
        if m.usableGate and not m.unusable and not alreadyAdded[id] and not alreadyAdded[m.spellID] then
            local e = PushEntry(results, m.spellID, false, m.isProcced)
            e.storedID = id
            alreadyAdded[id], alreadyAdded[m.spellID] = true, true
        end
    end
end

-- Display order: pre-combat offers (out of combat), instant procs, group heals and help while
-- the party is hurt, then the personal defensive list in the order the health band and the
-- situation give it. overrides (optional): displayMode, maxIcons - the nameplate overlay's
-- own values.
function DefensiveEngine.GetDefensiveSpellQueue(addon, passedIsLow, passedInCombat, passedExclusions, overrides)
    local profile = addon:GetProfile()
    if not profile or not profile.defensives then return {} end

    if profile.debugMode then
        if defensiveBuildCount == 0 then
            defensiveResetTime = GetTime()
        end
        defensiveBuildCount = defensiveBuildCount + 1
    end

    local maxIcons = (overrides and overrides.maxIcons) or profile.defensives.maxIcons or 4
    -- Per-surface persistent results array (overrides present = overlay build).
    -- Previous entries recycle through the entry pool; the returned array identity is
    -- stable per surface, so the overlay's cachedDefensiveQueue always sees the
    -- current build.
    local results = overrides and overlayResultsBuf or mainResultsBuf
    ReleaseResults(results)
    -- Reuse pooled table for tracking added spells
    wipe(defensiveAlreadyAdded)
    local alreadyAdded = defensiveAlreadyAdded

    if passedExclusions then
        for spellID, _ in pairs(passedExclusions) do
            alreadyAdded[spellID] = true
        end
    end

    -- Both callers (OnHealthChanged's two surface builds) pass the resolved health
    -- state and the combat flag; there is no other entry point.
    local isLow, inCombat = passedIsLow, passedInCombat

    local displayMode = (overrides and overrides.displayMode) or profile.defensives.displayMode

    -- Out of combat: insert missing pre-combat buffs at the FRONT of the queue so the
    -- existing defensive icons shift back. Display rides the normal item-icon path; the
    -- click-to-use layer (UIPrecombatOverlay) sits invisibly over these icons, OOC only.
    -- Main panel only (not overrides) - the nameplate overlay has no click layers, and
    -- buffs on a target's nameplate make no sense.
    -- Explicitly gated on defensives.enabled (IsOfferingNow): pre-combat suggestions are a
    -- feature of the defensive bar. The current main-panel caller is already behind that
    -- flag, but the guarantee must hold even if a future caller reaches here without
    -- overrides. That gate is PrecombatEngine's because the DPS queue consults it too -
    -- an ability offered here as a clickable buff is dropped from the queue beside it.
    local PrecombatEngine = PrecombatEngineRef
    if not PrecombatEngine then
        PrecombatEngine = LibStub("JustAC-PrecombatEngine", true)
        PrecombatEngineRef = PrecombatEngine
    end
    if not inCombat and not overrides
        and PrecombatEngine and PrecombatEngine.IsOfferingNow
        and PrecombatEngine.IsOfferingNow(profile) then
        local classBuffs
        if PrecombatEngine.GetMissingClassBuffs then
            classBuffs = PrecombatEngine.GetMissingClassBuffs(
                profile.precombatBuffs.topoffHeal == true,
                profile.precombatBuffs.topoffThreshold,
                profile.precombatBuffs.stealth ~= false,
                profile.precombatBuffs.categories,
                profile.townMode)
        end
        -- A cure for the player's own debuff leads, then restock (conjure food / drink while the
        -- bags hold none), then combat preparation; all must fit before optional consumables can
        -- fill the bar. classBuffs lists them in that order.
        local preparation = SpellDB and SpellDB.PREPARATION_BUFF_MEMBERS
        local enchants = SpellDB and SpellDB.WEAPON_ENCHANT_SPELLS
        local restock, cures = PrecombatEngine.offeredRestock, PrecombatEngine.offeredCures
        for _, spellID in ipairs(classBuffs or {}) do
            if #results >= maxIcons then break end
            -- The DPS exclusion set may still contain this offer from the previous
            -- pass. This destination owns the tie, so it must not wait for DPS to yield.
            if (cures and cures[spellID]) or (restock and restock[spellID]) or (preparation and preparation[spellID])
               or (enchants and enchants[spellID]) then
                PushEntry(results, spellID, false, false, nil, nil, true)
                alreadyAdded[spellID] = true
            end
        end
        local topoffHeal = PrecombatEngine.offeredTopoffHeal
        if topoffHeal and #results < maxIcons then
            PushEntry(results, topoffHeal, false, false, nil, nil, true, true)
            alreadyAdded[topoffHeal] = true
        end
        if PrecombatEngine.GetMissingBuffItems then
            for _, itemID in ipairs(PrecombatEngine.GetMissingBuffItems(
                    profile.precombatBuffs.categories, profile.precombatBuffs.recoveryManaThreshold)) do
                if #results >= maxIcons then break end
                -- Items are keyed as -itemID, as the damage queue lists them: a spell with the
                -- same number (Bloodrage 2687, Dry Pork Ribs 2687) is another thing entirely.
                -- Like the class buffs below, a pre-pull item is offered here even when a custom
                -- damage list also shows it: only this icon can be clicked out of combat.
                local shownByDamage = passedExclusions ~= nil and passedExclusions[-itemID] == true
                -- "item": pushed by this loop, so a repeat is never offered twice.
                if alreadyAdded[-itemID] ~= "item" and (not alreadyAdded[-itemID] or shownByDamage) then
                    PushEntry(results, itemID, true, false, nil, nil, true)
                    alreadyAdded[-itemID] = "item"
                end
            end
        end
        -- Pet summon/rez is a precombat class reminder, after consumables but before
        -- other class buffs. It uses the configured list and the same blacklist rules
        -- as the in-combat reminder.
        AppendPrecombatPetRez(addon, results, alreadyAdded, maxIcons)
        AppendPrecombatPetFeed(addon, results, alreadyAdded, maxIcons)
        -- Class maintained buffs (poisons, imbues) as spell entries, gated by IsPlayerSpell.
        -- These deliberately BYPASS dpsQueueExclusions: this queue wins the tie. The offer
        -- here is clickable and the offensive one is not, so out of combat the buff belongs
        -- on this bar - honoring the exclusion would hide it from the only cluster that can
        -- act on it. The offensive queue drops its own copy once this icon is on screen
        -- (RedundancyFilter and SpellQueue ask IsOfferedNow), so the ability ends up here only.
        -- Skip preparation already placed ahead of consumables, then mark the remaining
        -- class buffs so later proc/defensive passes do not re-add them.
        if classBuffs then
            for _, spellID in ipairs(classBuffs) do
                if #results >= maxIcons then break end
                if spellID ~= topoffHeal and not (cures and cures[spellID]) and not (restock and restock[spellID])
                   and not ((preparation and preparation[spellID]) or (enchants and enchants[spellID])) then
                    PushEntry(results, spellID, false, false, nil, nil, true)
                    alreadyAdded[spellID] = true
                end
            end
        end
    end

    -- Out-of-combat recovery is handled by the pre-combat buff path (Recuperate), so
    -- combatOnly hides everything else the moment combat ends. This gate sits ABOVE the
    -- proc passes deliberately: a procced self-heal is still a defensive suggestion, and
    -- leaving it below meant "In Combat Only" showed free heals out of combat forever.
    if displayMode == "combatOnly" and not inCombat then
        return results, alreadyAdded
    end

    -- Procced spells shown at ANY health level
    if ActionBarScanner and ActionBarScanner.GetDefensiveProccedSpells then
        local defensiveProcs = ActionBarScanner.GetDefensiveProccedSpells()
        if defensiveProcs then
            for _, spellID in ipairs(defensiveProcs) do
                if #results >= maxIcons then break end
                if spellID and spellID > 0 then
                    -- Resolve talent override so proc and list entries share the same tracking key
                    -- (e.g. Victory Rush proc 34428 → Impending Victory 202168)
                    local resolvedID = BlizzardAPI.ResolveSpellID(spellID)
                    if not alreadyAdded[spellID] and not alreadyAdded[resolvedID] then
                        local isUsable, _, isProcced = BlizzardAPI.CheckDefensiveSpellState(resolvedID, profile)
                        if isUsable and isProcced then
                            -- Skip proc injection for spells with proc-priority disabled
                            -- (stored id first, then resolved - see ProcPriorityEnabled),
                            -- and for a free heal with nothing to heal, as the list does.
                            if ProcPriorityEnabled(profile, spellID, resolvedID)
                               and not HealNotNeeded(resolvedID) then
                                PushEntry(results, resolvedID, false, true)
                                alreadyAdded[resolvedID] = true
                                alreadyAdded[spellID] = true  -- also mark original ID
                            end
                        end
                    end
                end
            end
        end
    end

    -- Early exit: proc injection already filled the queue
    if #results >= maxIcons then return results, alreadyAdded end

    -- Unified defensive spell list (user-ordered priority); resolve the Emergency Potion
    -- tile's sentinel into the chosen/best owned item before the usability passes.
    local defensiveSpells = DefensiveEngine.GetClassSpellList(addon, "defensiveSpells")
    defensiveSpells = ResolveEmergencyDefensives(defensiveSpells, profile)
    local maintainedProtection
    defensiveSpells, maintainedProtection = SplitMaintainedProtection(defensiveSpells)

    -- The configured list's lead tier (any health level): procs with Proc Priority on, and
    -- aura-linked floats.
    AppendUsableSpells(addon, results, defensiveSpells, maxIcons, alreadyAdded, false, true)

    -- Early exit: proc passes filled the queue
    if #results >= maxIcons then return results, alreadyAdded end

    -- Group heals: offered while at least one party member is below the alert
    -- threshold. Two constraints, both measured in a live dungeon run:
    --   * IN COMBAT ONLY. The low-keys persist out of combat (a party walking
    --     around at partial health keeps the count non-zero), so without this
    --     the heal list would sit on screen permanently between pulls.
    --   * Availability, not health, decides which heal shows: the count says
    --     SOMEONE needs healing, never who or how badly - that stays the
    --     player's read off their own frames.
    -- Placed above the self-defensive pass on purpose: with allies dropping,
    -- the heals are the answer, and the cluster is only maxIcons wide.
    if inCombat and profile.healing and profile.healing.enabled
       and SpellDB and SpellDB.SpecHasGroupHeals and SpellDB.SpecHasGroupHeals()
       and (GetAllyLowCounts(profile.healing) or 0) > 0 then
        local healList = DefensiveEngine.GetClassSpellList(addon, "groupHealSpells")
        if healList then
            AppendUsableSpells(addon, results, healList, maxIcons, alreadyAdded)
            if #results >= maxIcons then return results, alreadyAdded end
        end
    end

    -- Group help: party-wide buttons for DPS and tanks (Rallying Cry, Darkness, Vampiric
    -- Embrace). With the party taking a beating they lead, since that is when they matter;
    -- solo, or with the party fine, they are offered only once YOU are low, and behind your
    -- own defensives (below). Never out of combat: the ally-low read persists between pulls.
    local groupHelp = inCombat and DefensiveEngine.GetClassSpellList(addon, "groupHelpSpells")
    local partyHurting = groupHelp and #groupHelp > 0 and PartyHurting(profile.healing)
    if partyHurting then
        AppendUsableSpells(addon, results, groupHelp, maxIcons, alreadyAdded)
        if #results >= maxIcons then return results, alreadyAdded end
    end

    -- Past the gate above (which returned early out of combat), combatOnly implies in-combat
    local showAllAvailable = displayMode == "always" or displayMode == "combatOnly"
    if not isLow then
        AppendMaintainedProtection(addon, results, maintainedProtection, maxIcons, alreadyAdded)
    end
    -- What the situation calls for (see ResolveSituation). "Show when low" shows only what is
    -- called for, so it now also shows a call that comes before low health.
    local callMode = ResolveSituation(inCombat).known
    local healthBasedCall = callMode and not showAllAvailable and not isLow
    if showAllAvailable or isLow or healthBasedCall then
        -- Order the unified list by health state: below the healthy band (80%) survival floats up; above it,
        -- emergency panic buttons sink to the end. Procs were already placed on top by the
        -- proc pass; on-CD spells still sink within GetUsableDefensiveSpells.
        local listToShow = defensiveSpells
        if defensiveSpells then
            if healthBand < BAND_HEALTHY then
                -- Hurt at all: one ordering per band - walls, then majors, then
                -- bubbles as it gets worse. See OrderByEmergencyTier.
                listToShow = OrderByEmergencyTier(defensiveSpells)
            else
                -- At (or unreadably near) full: park emergency panic buttons at the end
                -- (big heals, immunity bubbles at the very bottom); fillers stay up top.
                -- Also where every client whose band read is blocked above MAJOR lands,
                -- which is exactly the behaviour that shipped before bands existed.
                listToShow = OrderEmergencyLast(defensiveSpells)
            end
        end
        -- Waiting entries sink BEFORE the cut to maxIcons, so a WAIT icon never takes the
        -- slot of a button that is live right now.
        if listToShow then
            listToShow = OrderFormHealsFirst(listToShow)
            if callMode then
                listToShow = SortForCall(profile.defensives, listToShow, isLow, GetTime())
            else
                listToShow = SinkWaiting(profile.defensives, listToShow, isLow)
            end
        end
        local first = #results + 1
        AppendUsableSpells(addon, results, listToShow, maxIcons, alreadyAdded)
        local refills = callMode and PowerRefills()
        for i = first, #results do
            local e = results[i]
            local id = e.storedID or (e.isItem and -e.spellID)
            if not e.isProcced and id and waitingIDs[id] then e.waiting = true end
            if callMode then
                -- Called only while live: pressed (cooldown, held) ends the call at once. Short
                -- only of rage or energy keeps it, as it keeps its list place.
                local live = not e.unusable or (refills and e.noResources == true)
                -- A free heal with nothing to heal keeps its list place (HealNotNeeded) and is
                -- not called either.
                local freeCall = e.isProcced and not HealNotNeeded(e.spellID)
                e.called = freeCall or (live and not e.waiting and id ~= nil and calledIDs[id] == true)
                    or false
                if not e.called and id then calledUntil[id] = nil end
            else
                -- Situation unknown: lit while hurt (out of combat only a heal), or on a free proc
                -- with something to do. At full health nothing here asks to be pressed.
                local useful = healthBand < BAND_HEALTHY and not e.unusable and not e.waiting
                    and (inCombat or (not e.isItem and SpellDB.IsHealingSpell(e.spellID)))
                e.called = useful or (e.isProcced and not HealNotNeeded(e.spellID)) or false
            end
        end
        if healthBasedCall then
            -- Show when low, above low health: keep only what is called for.
            local n = first - 1
            for i = first, #results do
                local e = results[i]
                results[i] = nil
                if e.called then
                    n = n + 1
                    results[n] = e
                else
                    entryPool[#entryPool + 1] = e
                end
            end
        end
        if groupHelp and isLow and not partyHurting then
            AppendUsableSpells(addon, results, groupHelp, maxIcons, alreadyAdded)
        end
    end
    if isLow then
        AppendMaintainedProtection(addon, results, maintainedProtection, maxIcons, alreadyAdded)
    end

    -- Entries outside the personal list (procs, group heals and help, maintained protection) have
    -- gates of their own and count as called while live. With nothing called the row simply stays
    -- unlit: an unlit first icon already says there is nothing to press.
    if callMode then
        for i = 1, #results do
            local e = results[i]
            if e.called == nil then
                e.called = ((e.isProcced and not HealNotNeeded(e.spellID)) or not e.unusable) and true or false
            end
        end
    end

    return results, alreadyAdded
end

--- Where a pressed spell stood in the main surface's last build (any rank), for the capture.
--- @return number|nil position, boolean|nil called
function DefensiveEngine.QueuePosition(spellID)
    if type(spellID) ~= "number" then return nil, nil end
    local want = RankBaseOf(spellID)
    for i, e in ipairs(mainResultsBuf) do
        if not e.isItem and e.spellID and (e.spellID == spellID or RankBaseOf(e.spellID) == want
           or (e.storedID and RankBaseOf(e.storedID) == want)) then
            return i, e.called
        end
    end
    return nil, nil
end

--- Is this spell (any rank) in the current spec's personal defensive list?
function DefensiveEngine.IsListedDefensive(addon, spellID)
    local list = type(spellID) == "number" and DefensiveEngine.GetClassSpellList(addon, "defensiveSpells")
    if not list then return false end
    local want = RankBaseOf(spellID)
    for _, id in ipairs(list) do
        if id > 0 and (id == spellID or RankBaseOf(id) == want
           or RankBaseOf(BlizzardAPI.ResolveSpellID(id) or id) == want) then return true end
    end
    return false
end

--- The last situation read, for /jac inspect and the capture: known, why not, attackers,
--- dangerous, fight ending, whether anything is lit, and the main surface's last build (called flags).
function DefensiveEngine.GetCallInfo()
    local s = situation
    local parts, anyCalled = {}, false
    for i, e in ipairs(mainResultsBuf) do
        if e.called then anyCalled = true end
        local id = tostring(e.spellID)
        if e.isItem then id = "item:" .. id end
        parts[#parts + 1] = string.format("%d:%s=%s", i, id, tostring(e.called))
    end
    return string.format(
        "known=%s reason=%s attackers=%s dangerous=%s danger=%s sidePack=%s ending=%s band=%s anyLit=%s queue=%s",
        tostring(s.known), tostring(s.reason), tostring(s.attackers), tostring(s.dangerous),
        tostring(s.danger), tostring(s.sidePack), tostring(s.ending), tostring(healthBand), tostring(anyCalled),
        table.concat(parts, ","))
end

--------------------------------------------------------------------------------
-- Emergency group heal - the Sustain slot's OH SHIT claimant. When several
-- allies are low at once, or anyone is in real danger, the biggest ready group
-- cooldown claims defensive slot 0 (arbitrated in
-- UIRenderer.RenderMaintenanceSlot: CC escape outranks it, it outranks the pet
-- heal; every claim is a plain answer). Targeted heals are out of scope by
-- design: directing a heal at a person is group-frame territory; this addon
-- only suggests press-and-done casts.
--------------------------------------------------------------------------------

local emergencyHealID = nil
local emergencyCheckTime = 0
local emergencyHeldUntil = 0    -- sticky hold: the low-flags flap at the
                                -- threshold (measured in a live dungeon run),
                                -- so an emergency, once called, holds ~8s
local EMERGENCY_MEMO = 0.1
local EMERGENCY_HOLD_SECONDS = 8

--- First spell in `ladder` that is known and ready.
local function FirstReadyInLadder(ladder)
    if not ladder then return nil end
    for i = 1, #ladder do
        local id = ladder[i]
        if BlizzardAPI.IsSpellAvailable(id)
           and (not BlizzardAPI.IsSpellReady or BlizzardAPI.IsSpellReady(id)) then
            return id
        end
    end
    return nil
end

--- SpellID of the emergency group heal while the claim is live, else nil.
--- Memoized at 0.1s - the render tick calls this every frame.
function DefensiveEngine.GetEmergencyHealID(addon)
    local now = GetTime()
    if now - emergencyCheckTime < EMERGENCY_MEMO then
        return emergencyHealID
    end
    emergencyCheckTime = now
    emergencyHealID = nil

    local profile = addon and addon:GetProfile()
    local healing = profile and profile.healing
    if not (healing and healing.enabled) then return nil end
    if not (SpellDB and SpellDB.SpecHasGroupHeals and SpellDB.SpecHasGroupHeals()) then return nil end
    if not UnitAffectingCombat("player") then return nil end
    if not BlizzardAPI then return nil end

    -- Two ways in, and the second is the one direct gates made possible: several
    -- allies merely hurt, OR anyone in real danger. The alert-key fallback can
    -- only express the first (one threshold), so urgent is nil there rather than
    -- zero - and nil must not read as "nobody is in danger".
    local low, urgent = GetAllyLowCounts(healing)
    if (low or 0) >= (healing.emergencyCount or 3) or (urgent or 0) > 0 then
        emergencyHeldUntil = now + EMERGENCY_HOLD_SECONDS
    end
    if now >= emergencyHeldUntil then return nil end

    local specKey = SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    emergencyHealID = specKey
        and FirstReadyInLadder(SpellDB.HEAL_EMERGENCY_LADDER and SpellDB.HEAL_EMERGENCY_LADDER[specKey])
        or nil
    return emergencyHealID
end

function DefensiveEngine.GetBuildStats()
    return {
        buildCount = defensiveBuildCount,
        resetTime = defensiveResetTime,
    }
end

function DefensiveEngine.ResetBuildStats()
    defensiveBuildCount = 0
    defensiveResetTime = GetTime()
end
