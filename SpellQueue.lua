-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Spell Queue Module - Retrieves and caches the current Assisted Combat rotation
local SpellQueue = LibStub:NewLibrary("JustAC-SpellQueue", 48)
if not SpellQueue then return end

-- Slot-1 wait sentinel: a number in item-id space that matches no real spell or item,
-- so every queue consumer treats it like an unknown item and skips it gracefully; the
-- shared icon renderer alone special-cases it into the wait display. See _StagePrimary.
SpellQueue.WAIT_SENTINEL = -999999999

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local ActionBarScanner = LibStub("JustAC-ActionBarScanner", true)
local RedundancyFilter = LibStub("JustAC-RedundancyFilter", true)
local SpellDB = LibStub("JustAC-SpellDB", true)
local DotTracker = LibStub("JustAC-DotTracker", true)

-- Hot path cache
local GetTime = GetTime
local UnitAffectingCombat = UnitAffectingCombat
local IsMounted = IsMounted
local GetShapeshiftFormID = GetShapeshiftFormID
-- In this module a dead target is no target: a corpse left targeted while looting is not
-- something to attack, open on or time a DoT against, so every target read below sees the
-- same queue as with nothing targeted (the pull preview). Other units are read as they are.
local RawUnitExists = UnitExists
local function UnitExists(unit)
    if not RawUnitExists(unit) then return false end
    if unit ~= "target" then return true end
    local ok, dead = pcall(UnitIsDeadOrGhost, "target")
    return not (ok and not BlizzardAPI.IsSecretValue(dead) and dead == true)
end
local UnitCanAttack = UnitCanAttack
local UnitCastingInfo = UnitCastingInfo ---@diagnostic disable-line: undefined-global
local UnitClassification = UnitClassification ---@diagnostic disable-line: undefined-global
local wipe = wipe
local type = type
local ipairs = ipairs
local AUTO_ATTACK_SPELL = 6603

local lastSpellIDs = {}
local lastQueueUpdate = 0
-- Cached visibility verdict from GetCurrentSpellQueue(); read by UIRenderer via ShouldShowQueue().
-- Avoids re-evaluating the same mount/target/OOC conditions every render frame.
local lastShouldShowQueue = true
-- Healer DPS mode: tail-filter state. isHealerSpec is nil-until-computed and
-- invalidated on spec change; healerTailBuf is the pooled filtered list.
-- The entry points hang off the SpellQueue table ON PURPOSE: Lua 5.1 has a
-- 60-upvalue-per-function COMPILE limit ("more than 60 upvalues" kills the whole
-- file), and module-table access rides a function's existing SpellQueue upvalue
-- instead of spending new slots. CategorizeAndAssembleRotation is the function near
-- it: do not add direct file-local references there.
local isHealerSpec = nil
local healerTailBuf = {}
local FormCache = nil   -- lazily resolved; false once known-absent
SpellQueue._rotationIsCustom = false
-- Pooled per-build context (wiped every build). Carries what the build stages
-- need so they take (b) instead of long positional signatures, and so the
-- coordinator can reference stage inputs through ONE table instead of dozens
-- of upvalue slots (see the 60-upvalue note above).
SpellQueue._b = {}
local function IsHealerSpecActive()
    if isHealerSpec == nil then
        local spec = C_SpecializationInfo.GetSpecialization()
        isHealerSpec = (spec and GetSpecializationRole(spec) == "HEALER") or false
    end
    return isHealerSpec
end

-- Caster filler (per-spec toggle, healer specs only): suppress melee-weave
-- suggestions - melee-tagged abilities and form-shift buttons - for healers
-- who stay at range. Governs the addon's tail and the pos-1 fallback path;
-- AC's own pick still adapts to where the player stands.
local function CasterFillerActive(profile)
    if not IsHealerSpecActive() then return false end
    local key = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    return (key and profile.casterFiller and profile.casterFiller[key]) or false
end

local function IsWeaveSuggestion(spellID)
    if SpellDB and SpellDB.GetRange and SpellDB.GetRange(spellID) == "melee" then
        return true
    end
    if FormCache == nil then
        FormCache = LibStub("JustAC-FormCache", true) or false
    end
    return (FormCache and FormCache.GetFormIDBySpellID
        and FormCache.GetFormIDBySpellID(spellID) ~= nil) or false
end

--- Caster-filler verdict for the position-1 pick and its lookahead replacement.
function SpellQueue.IsCasterSuppressedPick(spellID, profile)
    return CasterFillerActive(profile) and IsWeaveSuggestion(spellID)
end

--- Healer tail filter: heals (plus melee-weave entries in caster mode) out of
--- the DPS tail. Custom queues exempt - the user's list is theirs. Fails open:
--- returns the original list when filtering would empty it.
function SpellQueue.FilterHealerTail(list, profile)
    if not (IsHealerSpecActive() and not SpellQueue._rotationIsCustom
            and SpellDB and SpellDB.IsHealingSpell) then
        return list
    end
    local casterMode = CasterFillerActive(profile)
    wipe(healerTailBuf)
    for i = 1, #list do
        local sid = list[i]
        if not SpellDB.IsHealingSpell(sid)
           and not (casterMode and IsWeaveSuggestion(sid)) then
            healerTailBuf[#healerTailBuf + 1] = sid
        end
    end
    if #healerTailBuf > 0 and #healerTailBuf < #list then
        return healerTailBuf
    end
    return list
end
-- Lazy-resolved references for gap-closer injection (loads after SpellQueue in TOC)
local cachedGapCloserEngine = nil
local cachedAddon = nil

-- Build counters (for /jac inspect perf diagnostic)
local spellQueueBuildCount = 0
local spellQueueResetTime = GetTime()

-- Gap-closers injected by _StageGapCloser: they get the gap-closer glow, not the proc glow.
-- Populated per queue build, read by UIRenderer's glow resolution via IsSyntheticProc.
local syntheticProcs = {}

-- Picks displaced from position 1 by a gap-closer injection or the low-mana finisher
-- (_StageEfficiency). These were the primary recommendation; they keep the blue assisted glow
-- at their new position so the player knows they are still next. The safe lead
-- (_ApplySafeLead) marks the WAIT it displaces too, but a WAIT icon never glows.
local displacedPrimary = {}

-- Burst-ready cue: queue entries matching a curated major-CD trigger that is off
-- cooldown. Separate from syntheticProcs so UIRenderer can apply the distinct
-- orange burst glow instead of the gap-closer azure.
local burstCueSpells = {}

-- Burst-cue trigger set for the current spec, resolved in priority order:
--   1) profile.burstTriggers[specKey]        - user override (non-empty)
--   2) RotationImport.GetBurstTriggers()     - SimC sync anchors (what the APL
--      pots/trinkets into), generated per spec
--   3) SpellDB.CLASS_BURST_TRIGGER_DEFAULTS  - curated fallback
-- Set keyed by raw + talent-resolved ID for the queue scan; ordered list kept
-- for the tail pin. Rebuilt when the spec key moves; wiped on SPELLS_CHANGED
-- because talent overrides remap ResolveSpellID within a spec.
local cachedBurstTriggers = nil
local cachedBurstList = nil
local cachedBurstSource = nil   -- "custom" | "simc" | "curated" | nil
local cachedBurstSpecKey = nil
local function ResolveBurstTriggers()
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return nil end
    if cachedBurstTriggers and cachedBurstSpecKey == specKey then
        return cachedBurstTriggers, cachedBurstList
    end
    cachedBurstSpecKey = specKey
    cachedBurstTriggers, cachedBurstList, cachedBurstSource = {}, {}, nil

    -- Options can query before the first queue build resolves the addon ref.
    if not cachedAddon then cachedAddon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true) end
    local profile = cachedAddon and cachedAddon.db and cachedAddon.db.profile
    local src = profile and profile.burstTriggers and profile.burstTriggers[specKey]
    if src and #src > 0 then
        cachedBurstSource = "custom"
    else
        src = nil
    end
    if not src then
        local RI = LibStub("JustAC-RotationImport", true)
        src = RI and RI.GetBurstTriggers and RI.GetBurstTriggers()
        if src then cachedBurstSource = "simc" end
    end
    if not src then
        src = SpellDB and SpellDB.CLASS_BURST_TRIGGER_DEFAULTS
            and SpellDB.CLASS_BURST_TRIGGER_DEFAULTS[specKey]
        if src then cachedBurstSource = "curated" end
    end

    if src then
        for _, spellID in ipairs(src) do
            if spellID and spellID > 0 then
                cachedBurstTriggers[spellID] = true
                local resolved = BlizzardAPI.ResolveSpellID(spellID)
                if resolved ~= spellID then cachedBurstTriggers[resolved] = true end
                cachedBurstList[#cachedBurstList + 1] = resolved
            end
        end
    end
    return cachedBurstTriggers, cachedBurstList
end

--- True if a queue entry matches the trigger set (raw or display form).
local function IsBurstTrigger(triggers, spellID)
    if not spellID or spellID <= 0 then return false end
    if triggers[spellID] then return true end
    local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
    return (displayID and displayID ~= spellID and triggers[displayID]) or false
end

-- ── Reusable scratch buffers (wiped at start of each GetCurrentSpellQueue call) ────────────────
-- These are NOT persistent state; they are pooled to avoid GC pressure on the hot path.
local proccedSpells = {}
local normalSpells = {}
local cooldownSpells = {}
-- [displayID] for this build's cooldownSpells: "resource" when it waits only on a resource (its
-- own cost, or _HoldForPriority keeping it for a higher-priority spender), else true. The
-- resource-wait ordering compares the value; later stages (the burst cue among them) only ask
-- whether an entry is waiting.
local sunkSet = {}
local unavailableTier = {}   -- [displayID]: 2 = long cooldown, 3 = unmet prerequisite, 4 = wasted press
local queueProbeEnabled = false
local queueProbeEntries = {}

function SpellQueue.SetQueueProbeEnabled(enabled)
    local previous = queueProbeEnabled
    queueProbeEnabled = enabled == true
    if previous ~= queueProbeEnabled then wipe(queueProbeEntries) end
    return previous
end

function SpellQueue.GetQueueProbeEntry(spellID)
    return queueProbeEntries[spellID]
end

local addedSpellIDs = {}
local recommendedSpells = {}
-- Scratch set for gap-closer suppression marks (filtered by Always Show pins
-- before merging into addedSpellIDs; wiped per use).
local gcSuppressScratch = {}
-- Always Show pins resolved to every ID form (stored/override/base/display),
-- rebuilt with the rotation-list cache so hot-path checks are one table read.
local pinnedAlwaysShow = {}
--- "Hold until charged" spells resolved to every ID form, rebuilt with the
--- rotation-list cache alongside pinnedAlwaysShow.
local maxChargeGated = {}
--- "Hold until" resource dials, same form-resolution and rebuild cadence.
--- holdPoints[id] = N (discrete class-resource count); holdPctVal[id] = percent
--- of holdPctType[id] (Enum.PowerType) for the engine-side threshold gate.
local holdPoints = {}
local holdPctVal = {}
local holdPctType = {}
-- Parallel context-rank buffers for the fixed-queue archetype/range bias.
local proccedRank = {}
local normalRank = {}
-- Pooled pick-window set (SimC mode; filled in SpellQueue._StageTail).
local pickWindowsBuf = {}

-- Situation memory: the AC pick churns faster than the situation it reveals.
--   multi-target context: FightWindow.MultiContext - two multi-target picks among the last
--     six typed ones. An ST pick during AoE is common (the multi spells are cooling down -
--     exactly when the pick lies about target count), so multi evidence outlives the pick;
--     it takes a run of single-target picks to clear it. Replaced a fixed 8s hold after ANY
--     multi pick, which flipped three times as often on recorded fights.
--   executeLatch: an execute reveal holds for the rest of that target's life instead
--     of flickering off while the execute spell itself cools down. A flag, not the
--     target's GUID - that is secret for NPCs in combat, so a GUID latch never set.
-- Both cleared on combat exit (and the latch on target change).
local FightWindow = LibStub("JustAC-FightWindow", true)
local executeLatch = false

-- Snapshot of the last build's context (post latch/sticky), for /jac inspect rank.
local lastCtx = {}

-- Per-update cache for spell filter results (cleared at start of each GetCurrentSpellQueue call)
-- Prevents re-checking the same spell multiple times per update cycle
local filterResultCache = {}
-- Separate table for rotation-filter results (avoids string concat "r_"..spellID in the hot path)
local rotationFilterCache = {}
-- ─────────────────────────────────────────────────────────────────────────────────────────────

-- Cached list for positions 2+, and slot 1 when the list leads (LeadMode): the custom list in
-- use, else BlizzardAPI.GetRotationSpells().
-- Refetched only after SpellQueue.InvalidateRotationCache. The game's set is a flat array of
-- spell IDs that is static during combat; Blizzard's AssistedCombatManager only reads it on
-- SPELLS_CHANGED.
local cachedRotationList = nil

--- Who owns slot 1 for this spec. Three answers to ONE question, so they live in one
--- setting: the game (the default and the safe answer), your own list's first ready
--- entry, or an ability the GAME itself has given evidence for while it waits.
--- Pre-dropdown saves carried a boolean; it reads as the middle answer.
--- Returns the effective answer, then the stored one (what the dropdown shows).
function SpellQueue.LeadMode(profile)
    -- Forever: there is no game pick to own slot 1, so a list always leads - and the
    -- "mylist" rule keeps what we cannot time (unreadable conditions, unlisted bar
    -- utility) behind everything we can.
    if BlizzardAPI.HasGamePick and not BlizzardAPI.HasGamePick() then return "mylist", "mylist" end
    local cq = SpellDB and SpellDB.GetCustomList and SpellDB.GetCustomList(profile)
    if not cq then return "off", "off" end
    local mode = cq.leadMode
    if mode == nil and cq.myListLeads == true then mode = "mylist" end
    if mode == "mylist" then
        -- Leading with a list needs a list that is actually in use.
        local usable = cq.enabled and cq.spells and #cq.spells > 0
        return usable and "mylist" or "off", "mylist"
    end
    if mode == "safe" then return "safe", "safe" end
    return "off", "off"
end

-- Rotation setup skip-state: the expensive half of a cold rebuild (resolving the
-- Always Show pins and Hold Until dials) only reruns when the refetched list
-- actually differs or a FULL invalidation demanded it. Target swaps re-query the
-- list defensively but the rotation is spec-level, so their setup rebuilds were
-- pure waste (heavy in tab-target fights).
local rotationSetupForced = true
local lastSetupList = {}
local lastSetupUseCustom = nil

-- Helper: resolve the blacklist table for the current spec from profile.
-- Returns the per-spec blacklist table (or nil), plus the spec key.
local function GetBlacklistTable()
    local profile = BlizzardAPI and BlizzardAPI.GetProfile()
    if not profile then return nil, nil end
    if not profile.blacklistedSpells then profile.blacklistedSpells = {} end
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return nil, nil end
    return profile.blacklistedSpells[specKey], specKey
end

-- A blacklist entry is `true` (hidden at every position) or `{ fixedQueue = true }`
-- (hidden from positions 2+ only - still shown at Blizzard's position-1 pick so its
-- dynamic recommendation keeps advancing instead of stalling on a spell we hide).
-- isPrimary marks the position-1 slot.
local function IsBlacklistedEntry(value, isPrimary)
    if value == true then return true end
    if type(value) == "table" and value.fixedQueue == true then
        return not isPrimary
    end
    return false
end

--------------------------------------------------------------------------------
-- Situational sets: named groups of abilities toggled as ONE unit from a keybind
-- (the "big-pull cooldowns" case - hide them for trash, flip them back for a boss).
-- Membership persists on the profile per spec; the ACTIVE flag is session-only and
-- resets to active on login/spec change, so nobody inherits yesterday's hidden
-- raid cooldowns. An INACTIVE set's members read as a full `true` blacklist entry -
-- hidden at EVERY position, the AC slot included (the substitute logic there takes
-- over). Big cooldowns are exactly what AC picks at position 1 the moment they are
-- ready, so a 2+-only hide left the feature a no-op for its own use case. This is a
-- gate on the blacklist reader, not a new path, so every caller inherits it.
--------------------------------------------------------------------------------
local SET_SLOTS = 3
SpellQueue.SET_SLOTS = SET_SLOTS
local setInactive = {}   -- [slot] = true while that set is switched OFF (session-only)

local function SetMembers(slot)
    local profile = BlizzardAPI and BlizzardAPI.GetProfile()
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local sets = profile and specKey and profile.situationalSets
        and profile.situationalSets[specKey]
    return sets and sets[slot]
end

-- Is this spell (or its display form) a member of any INACTIVE set?
local function InInactiveSet(spellID)
    for slot = 1, SET_SLOTS do
        if setInactive[slot] then
            local m = SetMembers(slot)
            if m and m.spells then
                if m.spells[spellID] then return true end
                local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
                if displayID ~= spellID and m.spells[displayID] then return true end
            end
        end
    end
    return false
end

local function SetHasMembers(slot)
    local m = SetMembers(slot)
    return (m and m.spells and next(m.spells)) and true or false
end

--- An EMPTY set always reads active. Without this a set switched off and then emptied
--- from the card was stuck: ToggleSet refuses empty sets, so the flag could never be
--- flipped back, and the on-screen tag kept naming a set that hid nothing.
function SpellQueue.IsSetActive(slot)
    if setInactive[slot] and not SetHasMembers(slot) then setInactive[slot] = nil end
    return not setInactive[slot]
end

--- Flip a set. Returns the NEW active state, or nil when the slot has no members
--- (nothing to toggle - the caller can tell the player so).
function SpellQueue.ToggleSet(slot)
    if not SetHasMembers(slot) then
        setInactive[slot] = nil   -- see IsSetActive: empty is never "off"
        return nil
    end
    setInactive[slot] = not setInactive[slot] or nil
    SpellQueue.InvalidateRotationCache()
    return not setInactive[slot]
end

--- Login / spec change: every set comes back ACTIVE (decision: never persist "off").
function SpellQueue.ResetSets()
    wipe(setInactive)
end

-- Checks both base ID and its display/override ID against the blacklist.
-- isPrimary: true when testing Blizzard's position-1 pick (exempts 2+-only entries).
function SpellQueue.IsSpellBlacklisted(spellID, blacklist, isPrimary)
    if not spellID then return false end
    -- Situational sets: an inactive set's member is hidden everywhere, AC slot included.
    if InInactiveSet(spellID) then return true end
    if not blacklist then blacklist = GetBlacklistTable() end
    if not blacklist then return false end
    if IsBlacklistedEntry(blacklist[spellID], isPrimary) then return true end
    local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
    if displayID ~= spellID and IsBlacklistedEntry(blacklist[displayID], isPrimary) then return true end
    -- Forever ranks: the entry was stored at whichever rank the bar showed when it was set.
    local RI = LibStub("JustAC-RotationImport", true)
    local chain = RI and RI.RankChain(spellID)
    if chain then
        for i = 1, #chain do
            if IsBlacklistedEntry(blacklist[chain[i]], isPrimary) then return true end
        end
    end
    return false
end

function SpellQueue.ToggleSpellBlacklist(spellID)
    -- Items (negative ids) have no blacklist reader on any path; refuse the write.
    if not spellID or spellID <= 0 then return end
    local profile = BlizzardAPI and BlizzardAPI.GetProfile()
    if not profile then return end
    if not profile.blacklistedSpells then profile.blacklistedSpells = {} end

    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return end

    if not profile.blacklistedSpells[specKey] then
        profile.blacklistedSpells[specKey] = {}
    end
    local blacklist = profile.blacklistedSpells[specKey]

    local spellInfo = BlizzardAPI and BlizzardAPI.GetCachedSpellInfo(spellID)
    local spellName = spellInfo and spellInfo.name or "Unknown"

    local addon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true)
    -- Said out loud in the panel's own words: the icon is gone, so this is the only feedback.
    local AceLocale = LibStub("AceLocale-3.0", true)
    local L = AceLocale and AceLocale:GetLocale("JustAssistedCombat", true)
    local message
    if blacklist[spellID] then
        -- Also clears an "Only as the game's pick" entry shown in the first slot.
        blacklist[spellID] = nil
        if L then
            message = string.format(L["Suggested Again Chat"], spellName, L["Visibility Normal"])
        end
    else
        blacklist[spellID] = true
        if L then
            message = string.format(L["Never Suggested Chat"], spellName,
                L["Visibility Everywhere"], L["Overrides Tab"])
        end
    end
    if message and addon and addon.Print then addon:Print(message) end

    local Options = LibStub("JustAC-Options", true)
    if Options and Options.UpdateBlacklistOptions and addon then
        Options.UpdateBlacklistOptions(addon)
    end
end


-- Spellbook proc filter (AddSpellbookProcs): availability + usability + redundancy. The game's
-- own pick does not pass through here; _StagePrimary has its own checks.
-- Usability (C_Spell.IsSpellUsable) is NeverSecret; it covers resources and cast
-- conditions but NOT cooldowns - callers that care pair it with IsSpellReady.
-- Under a player-wide ability lockout it is not consulted at all: a stun or a bar-swapping
-- debuff makes EVERY spell uncastable, so filtering on it empties the queue outright - the
-- one moment the player most wants to see what to press next. The entries stay and the
-- renderer greys them from its own usability read. Same rule the defensive gate uses.
local function PassesSpellFilters(spellID, profile)
    local cached = filterResultCache[spellID]
    if cached ~= nil then return cached end
    local isUsable = BlizzardAPI.IsSpellUsable(spellID)
        or (BlizzardAPI.IsPlayerAbilityLockout and BlizzardAPI.IsPlayerAbilityLockout())
    local result = BlizzardAPI.IsSpellAvailable(spellID)
       and isUsable
       and SpellQueue.ResolvePetRecoveryPick(spellID) == spellID
       and (not RedundancyFilter or not RedundancyFilter.IsSpellRedundant(spellID, profile))
    filterResultCache[spellID] = result
    return result
end

-- Declared here, above its first reader: ProcPriorityEnabled's rank-chain lookup needs it.
local RotationImport = LibStub("JustAC-RotationImport", true)

-- Rotation filter: availability + redundancy only.
-- Skips usability so on-CD spells reach the categorization pass for
-- de-prioritization instead of being filtered out entirely.
--- @param sourceID number|nil  the pool entry `spellID` is currently the display form of
local function PassesRotationFilters(spellID, profile, sourceID)
    local cached = rotationFilterCache[spellID]
    if cached ~= nil then return cached end
    -- "Known" is asked of the form the character LEARNED. A live transform (Eviscerate
    -- showing as Coup de Grace) has its own id, which the player never learns - so asking
    -- it alone dropped the entry for exactly as long as the better form was up. The normal
    -- slot-1 path never noticed because the game's pick is inserted unfiltered; with My List
    -- Leads, or anywhere in the tail, the transformed ability simply vanished.
    local foreverAutomatic = BlizzardAPI.IsForever() and not SpellQueue._rotationIsCustom
    local role = foreverAutomatic and SpellDB and SpellDB.GetForeverAbilityRole
        and SpellDB.GetForeverAbilityRole(spellID)
    local totemSlot = foreverAutomatic and SpellDB and SpellDB.GetForeverTotemSlot
        and SpellDB.GetForeverTotemSlot(spellID)
    -- A role keeps a spell out of the automatic queue, "mixed" excepted. A utility-role
    -- interrupt that also deals damage may fill where holding it buys nothing
    -- (SpellQueue._InterruptFreeForDamage, Forever context stages).
    -- So may a combat form the installed list itself shifts into for damage (Bear Form before
    -- Cat Form is learned), whatever else the form is for.
    local reserved = false
    if role and role ~= "mixed" then
        reserved = not (role == "utility" and SpellQueue._InterruptFreeForDamage ~= nil
                        and SpellQueue._InterruptFreeForDamage(spellID))
        if reserved and RotationImport and RotationImport.GetEntry then
            local entry = RotationImport.GetEntry(spellID, "st")
            if entry and entry.form == true then reserved = false end
        end
    end
    local result = (BlizzardAPI.IsSpellAvailable(spellID)
            or (sourceID and sourceID ~= spellID and BlizzardAPI.IsSpellAvailable(sourceID)) or false)
       and not reserved
       -- Usability is skipped here, so the worn-gear need is asked on its own: Backstab without
       -- a dagger or Shield Slam without a shield is no press at all, not one cooling down.
       and not (BlizzardAPI.IsGearRuledOut and BlizzardAPI.IsGearRuledOut(spellID))
       and not (totemSlot and BlizzardAPI.IsTotemSlotOccupied(totemSlot) ~= false)
       and SpellQueue.ResolvePetRecoveryPick(spellID) == spellID
       and (not RedundancyFilter or not RedundancyFilter.IsSpellRedundant(spellID, profile))
       -- Upkeep never belongs in the TAIL: poisons, imbues and long raid buffs are offered
       -- before the pull by the pre-combat reminder, and in positions 2+ they are just
       -- clutter the player cannot act on mid-fight. The redundancy filter already drops
       -- them once combat starts; this covers out of combat too. Slot 1 is untouched -
       -- that is the game's own pick and there is no way to talk it out of one.
       and not (RedundancyFilter and RedundancyFilter.IsUpkeepSpell
                and RedundancyFilter.IsUpkeepSpell(spellID))
    rotationFilterCache[spellID] = result
    return result
end

-- Per-spell proc-priority opt-out. Shared store with the defensive engine
-- (profile.defensives.spellSettings[spellID].procPriority). Default true: a procced
-- spell jumps to the proc bucket. False: it stays in source order (still glows).
-- Honored only when the master "procs first" toggle is on (bypassProcs already gates that).
local function ProcPriorityEnabled(spellID, profile)
    local settings = profile.defensives and profile.defensives.spellSettings
    if not settings then return true end
    local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
    if (settings[spellID] and settings[spellID].procPriority == false)
       or (settings[displayID] and settings[displayID].procPriority == false) then
        return false
    end
    local chain = RotationImport and RotationImport.RankChain(spellID)
    if chain then
        for i = 1, #chain do
            local ss = settings[chain[i]]
            if ss and ss.procPriority == false then return false end
        end
    end
    return true
end

-- Per-entry "Always Show" pin (Custom Queue rows; stored in
-- profile.defensives.spellSettings[storedID].alwaysShow). A pinned entry
-- bypasses the redundancy drop, the DoT-park sink, and the gap-closer
-- suppression - the user asked for it explicitly, so filtering must never
-- hide it. Cooldown/range sinking still applies (physical truth) and the
-- icon greys via the normal usability visuals. Consumers read the
-- pinnedAlwaysShow set (rebuilt with the rotation cache), never the profile.
function SpellQueue.IsPinnedAlwaysShow(spellID)
    return pinnedAlwaysShow[spellID] == true
end

-- Per-spell "Hold Until" dial (Custom Queue row / ability card). One family, one
-- behavior: while its condition is unmet the ability sinks to the back of the
-- queue exactly like one on cooldown - never dropped, promoted by nothing.
--   charged - short of full charges; a chargeless spell holds until off cooldown.
--   points  - the class resource (combo points, runes, ...) is below N. Exact
--             plain read; the stored N clamps to the live max so a 7 saved on a
--             5-point build releases at 5 instead of holding forever.
--   percent - the spell's own continuous cost resource is below N% (engine-side
--             threshold curve; only the boolean crosses into Lua).
-- Every read is plain or fail-open: unreadable -> released, listed order stands.
-- FRAGILE by design: the points path rides point-widget frame state and the
-- percent path rides the curve zero-gate - both unintended surfaces a major
-- patch can close (Documentation/SECRET_VALUE_THRESHOLD_GATES.md). Fail-open
-- makes that breakage invisible-but-harmless; the release notes say so out loud.
-- `ready` is passed in because the caller has already computed it for this spell in the
-- same iteration; re-querying would double the readiness work on every build.
local holdPtsCur, holdPtsMax, holdPtsFresh = nil, nil, false
local function HeldByUserHold(spellID, displayID, ready)
    if maxChargeGated[spellID] or maxChargeGated[displayID] then
        return not (ready and BlizzardAPI.IsSpellAtMaxCharges(displayID))
    end
    local n = holdPoints[spellID] or holdPoints[displayID]
    if n then
        if not holdPtsFresh then
            -- One class-resource read serves every points-hold this build.
            holdPtsFresh = true
            holdPtsCur, holdPtsMax = nil, nil
            if BlizzardAPI.GetClassResourcePoints then
                holdPtsCur, holdPtsMax = BlizzardAPI.GetClassResourcePoints()
            end
        end
        if holdPtsCur == nil then return false end
        if holdPtsMax and n > holdPtsMax then n = holdPtsMax end
        return holdPtsCur < n
    end
    local pct = holdPctVal[spellID] or holdPctVal[displayID]
    if pct then
        return BlizzardAPI.IsUnitPowerBelow and BlizzardAPI.IsUnitPowerBelow(
            "player", pct, holdPctType[spellID] or holdPctType[displayID]) == true
    end
    return false
end

-- Any dial at all on this spell? The imported SimC resource/power gates yield
-- to an explicit dial - the narrow override Hold Until provides.
local function HasUserHold(spellID, displayID)
    return (maxChargeGated[spellID] or maxChargeGated[displayID]
        or holdPoints[spellID] or holdPoints[displayID]
        or holdPctVal[spellID] or holdPctVal[displayID]) ~= nil
end

-- shared with /jac why: report the same sink verdict the build used. Resolves readiness
-- itself (the diagnostic has no per-iteration value to hand in) and answers false for any
-- spell that isn't gated, so callers can print a reason only when it fires.
function SpellQueue.IsHeldByHold(spellID)
    if not spellID then return false end
    holdPtsFresh = false
    local displayID = BlizzardAPI.GetDisplaySpellID and BlizzardAPI.GetDisplaySpellID(spellID) or spellID
    return HeldByUserHold(spellID, displayID, BlizzardAPI.IsSpellReady(displayID))
end

-- Custom-list entries that are a transform FORM: [form id] = the button it belongs to.
-- Rebuilt with the custom list; empty for Blizzard's pool.
local formEntryBase = {}

-- Resolve display ID, check dedup, mark both IDs as claimed.
-- Returns displayID on success, nil if already claimed.
local function ClaimSpellID(spellID, addedSpellIDs)
    if addedSpellIDs[spellID] then return nil end
    local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
    if addedSpellIDs[displayID] then return nil end
    addedSpellIDs[spellID] = true
    addedSpellIDs[displayID] = true
    return displayID
end

--- Evaluate whether the spell queue should be visible based on profile settings.
--- Returns true if queue should be shown, or false plus the reason it is hidden. A blanked
--- queue looks identical whichever branch produced it, and "my queue vanished" is only
--- actionable with the branch name attached - the standard capture's queueBlank key records it.
local function EvaluateQueueVisibility(profile, inCombat)
    -- These are the STANDARD queue's visibility settings, but they gate the shared
    -- build that also feeds the nameplate overlay. With the standard surface off, its
    -- controls are greyed out - a stale saved value ("In Combat Only") would invisibly
    -- blank the overlay with no reachable control naming the reason. The overlay
    -- applies its own visibility settings at render, so the build must stay live.
    if (profile.displayMode or "queue") == "overlay" then return true end
    -- Always non-nil: it has a profile default, and the legacy keys it replaced are
    -- migrated into it on every load.
    local queueVis = profile.queueVisibility

    if queueVis == "combatOnly" and not inCombat then
        return false, "combatOnly and out of combat"
    end

    if queueVis == "requireHostile" and not inCombat then
        local hasHostileTarget = UnitExists("target") and UnitCanAttack("player", "target")
        if not hasHostileTarget then
            return false, "requireHostile and no hostile target"
        end
    end

    if profile.hideQueueWhenMounted then
        local isMounted = IsMounted()
        local formID = GetShapeshiftFormID()
        if not isMounted and (formID == 3 or formID == 27) then
            isMounted = true
        end
        if isMounted then
            -- Form ID rides along: an effect that swaps the action bar can present as a form,
            -- and this branch then hides the queue for something that is not a mount at all.
            return false, "hideQueueWhenMounted (IsMounted=" .. tostring(IsMounted())
                .. " formID=" .. tostring(formID) .. ")"
        end
    end

    return true
end

-- Last time the queue went blank, and why. Three branches can empty it - a visibility rule,
-- alternate control (vehicle/possess), or a build that produced nothing with no previous
-- queue to fall back on - and once the icons are gone they are indistinguishable. Recorded
-- at the moment of the flip so a report can name the branch instead of guessing at it.
--
-- FIRST cause of an episode wins, and it is held until the queue shows something again. The
-- blanking branches all run every build, so recording each call would overwrite the
-- interesting cause with whatever is true a second later - stand in a corridor after the
-- fight and the report would read "no spells to show" instead of naming the debuff.
local blankInfo = nil
local blankActive = false
function SpellQueue.NoteQueueBlank(reason)
    if blankActive then return end
    blankActive = true
    blankInfo = {
        reason  = reason,
        at      = GetTime(),
        inCombat = UnitAffectingCombat("player"),
        override = HasOverrideActionBar and HasOverrideActionBar() or false,
        vehicle  = HasVehicleActionBar and HasVehicleActionBar() or false,
        possess  = IsPossessBarVisible and IsPossessBarVisible() or false,
        formID   = GetShapeshiftFormID and GetShapeshiftFormID() or -1,
    }
end
function SpellQueue.GetQueueBlankInfo()
    return blankInfo
end

local spellbookProcState = { pool = {}, have = {}, active = {}, only = {} }

--- Add event-proc candidates to the pool, never directly to the displayed queue.
--- The shared categorizer applies holds, gates and readiness before promotion.
local function AddSpellbookProcs(rotationList, b)
    local profile, blacklist = b.profile, b.blacklist
    local state = spellbookProcState
    wipe(state.pool)
    wipe(state.have)
    wipe(state.active)
    wipe(state.only)
    b.spellbookProcs, b.spellbookProcOnly = state.active, state.only
    if b.bypassProcs or profile.orderProcsFirst == false then
        return rotationList
    end
    local spellbookProcs = ActionBarScanner and ActionBarScanner.GetSpellbookProccedSpells and ActionBarScanner.GetSpellbookProccedSpells()
    if not spellbookProcs or #spellbookProcs == 0 then return rotationList end

    for i = 1, #(rotationList or {}) do
        local id = rotationList[i]
        state.pool[i] = id
        state.have[BlizzardAPI.GetDisplaySpellID(id)] = true
    end
    for _, procSpellID in ipairs(spellbookProcs) do
        local displayID = BlizzardAPI.GetDisplaySpellID(procSpellID)
        if displayID and not b.addedSpellIDs[displayID]
           and (not SpellDB or SpellDB.IsOffensiveSpell(procSpellID))
           and (ActionBarScanner.GetSpellHotkey(procSpellID) or "") ~= ""
           and not SpellQueue.IsSpellBlacklisted(procSpellID, blacklist)
           and ProcPriorityEnabled(procSpellID, profile)
           and PassesSpellFilters(procSpellID, profile) then
            state.active[displayID] = true
            if not state.have[displayID] then
                state.have[displayID], state.only[displayID] = true, true
                state.pool[#state.pool + 1] = displayID
            end
        end
    end
    return state.pool
end

--- Profile-distance rank for the queue (positions after the AC slot). LOWER = closer match
--- to the AC pick's profile, so it sorts earlier within its bucket; a large sink value trails.
--- Rationale: the AC pick encodes the current situation, so the queue ability whose profile
--- (archetype + geometry + build/spend role) is CLOSEST to it is the best same-situation DPS.
--- Graded distance, NOT a gate: a slightly-off ability (e.g. a ranged AoE when the pick is a
--- melee/PBAoE AoE) ranks just behind the exact match rather than being flattened to neutral.
--- Axes fold into the distance (all tunable via the constants below). Each spell reduces to
--- a target pattern: single | melee-multi | ranged-multi (see pattern()). Cleave counts as
--- melee-multi - a cleave ability is treated as equivalent to a melee/PBAoE AoE.
---   pattern  same +0 | multi<->multi with different geometry (melee<->ranged) +GEOM_PEN
---            | multi<->single +ARCH_MISS | untagged +ARCH_UNK (neutral middle)
---   role     same build/spend phase +0 | different +ROLE_PEN | untagged +0
--- Three overrides sit OUTSIDE the distance:
---   execute - the target is in execute range (an execute-gated pick, a confirmed low-health
---             read, or the latch: see _StageContext), so every execute-gated spell floats to 0
---             regardless of profile.
---   sink    - a melee spell with the target CONFIRMED out of melee (real IsSpellInRange-based
---             read via SpellDB.IsTargetWithin(5)) is uncastable, so it trails at RANK_SINK.
---   dying   - the last thing fighting us is nearly dead and is not a boss, so the spec's
---             major cooldowns (and, with no game pick, long casts) trail at RANK_SINK too (see
---             the guard in _StageContext).
--- Fail-safe: no context archetype (ctxArch nil), or no game pick at all, makes every spell
--- ARCH_UNK -> uniform -> source order preserved. ctxOutOfMelee is only true on a confirmed
--- read; unknown -> no sink.
--- Target count: when AC offers a cleave ability while an AoE sits available in the kit, it has
--- REVEALED a cleave-tier count (it would have offered the AoE otherwise), so ctxArch starts as
--- the pick's own archetype. _StageContext then promotes it from the engaged-enemy count and
--- from recent picks (FightWindow), and never demotes it.
local ARCH_MISS = 4   -- multi-target <-> single-target: a real situational mismatch
local ARCH_UNK  = 3   -- one side untagged: neutral middle, neither boost nor bury
local GEOM_PEN  = 1   -- melee-multi <-> ranged-multi: same AoE need, different delivery
local ROLE_PEN  = 1   -- builder <-> spender: wrong resource phase
local RANK_SINK = 9   -- uncastable (melee out of range) or wasted (dying target): trails everything
-- A target this low is a few globals from dead: no point pooling for it (TargetPointCap).
-- The same line as BlizzardAPI.IsFightEnding, which decides the wasted-cooldown guard.
local DYING_TARGET_PCT = BlizzardAPI.FIGHT_ENDING_TARGET_PCT
-- Below this a regular target is too close to death for a DoT to tick out (WoW Forever's Rend
-- rank 1, a short one, runs 9s). Higher than DYING_TARGET_PCT: a DoT needs the target to
-- outlive it, a cooldown only needs it alive. An elite or a boss (IsStackPayoffContext,
-- IsTargetBoss) is exempt: there this share of its health still outlasts the DoT (2026-11-26
-- simulation: up to 40% faster elite kills for DoT trees, never more than 0.4 s slower).
local DOT_MIN_TARGET_PCT = 35
-- WoW Forever: a normal (not boss, elite or pack) target while grouped dies too fast for a
-- DoT that does its damage over time; set once per build by the context stage.
local shortGroupFight = false
-- A fast solo fight: one regular enemy at or below my level, alone. Level and kind stand in
-- for kill time (2026-11-18 simulation: a damage over time started late on such a target does
-- not tick out). There a first application starts only while the target is not confirmed below
-- this; a DoT that already ran on this target may be renewed, since the target outlived it.
local FAST_DOT_MIN_TARGET_PCT = 70
local fastSoloFight = false
-- WoW Forever keeps the list stable: a wait that ends by the time the player can next press
-- (SpellQueue._NextActWindow) keeps an entry's place instead of sinking it.
-- One GCD is the length last measured in game (BlizzardAPI.GetGCDLength, haste included);
-- the unhasted 1.5s stands in until one has been seen, as it did before the measurement.
local UNHASTED_GCD_SECONDS = 1.5
function SpellQueue._OneGCD()
    local gcd = BlizzardAPI.GetGCDLength and BlizzardAPI.GetGCDLength()
    if gcd then return gcd end
    return UNHASTED_GCD_SECONDS
end
--- Seconds until the player can next press spellID: the window a wait must end within to keep
--- its place. An off-GCD spell is pressed now (0). While ranged auto attack runs (Auto Shot or a
--- wand) or a hard cast runs, one GCD, as before: the shot lockout or the cast holds the next
--- press about that long. Otherwise what is left of the running GCD (0 with none, or when the
--- read is secret). A wait longer than this would show a press the game rejects.
function SpellQueue._NextActWindow(spellID, now)
    if BlizzardAPI.IsOffGCDSpell and BlizzardAPI.IsOffGCDSpell(spellID) then return 0 end
    -- Any ranged swing reading, 0 included: a shot that is due but not yet fired (or held while
    -- moving) is still the running auto attack, so the window stays put instead of dipping.
    local shot = BlizzardAPI.GetSwingRemaining and BlizzardAPI.GetSwingRemaining(2)
    -- The cast name is only checked against nil, never compared, so a secret one is safe.
    if shot ~= nil or (UnitCastingInfo and UnitCastingInfo("player") ~= nil) then
        return SpellQueue._OneGCD()
    end
    return BlizzardAPI.GetGCDRemaining(now)
end
-- Spells whose cooldown was read as ending by the next press, for the running GCD (keyed on
-- its start time). The window shrinks with the GCD while the threshold behind the read moves
-- in tenths of a second, so a cooldown ending within a step of the GCD would otherwise answer
-- yes and no in turn all through it. Cooldown and GCD run down together, so one yes holds
-- until that GCD ends: at most one change of the answer per press.
local pressReadyGCD, pressReady = nil, {}
--- Does spellID's cooldown end by the time the player can next press? true / false / nil
--- (unanswerable), as BlizzardAPI.CooldownEndsWithin over SpellQueue._NextActWindow.
function SpellQueue._CooldownEndsByNextPress(spellID, now)
    now = now or GetTime()
    local gcd
    if BlizzardAPI.GetGCDInfo then
        local start, duration = BlizzardAPI.GetGCDInfo()
        if type(start) == "number" and type(duration) == "number" and duration > 0
           and start + duration > now then
            gcd = start
        end
    end
    if gcd ~= pressReadyGCD then
        wipe(pressReady)
        pressReadyGCD = gcd
    end
    if gcd and pressReady[spellID] then
        -- Held only while the cooldown still ends within a whole GCD, a threshold that does
        -- not move: a cooldown that started again since (the spell was pressed without a
        -- new GCD) drops the yes.
        if BlizzardAPI.CooldownEndsWithin(spellID, SpellQueue._OneGCD()) ~= false then return true end
        pressReady[spellID] = nil
    end
    local ends = BlizzardAPI.CooldownEndsWithin(spellID, SpellQueue._NextActWindow(spellID, now))
    if gcd and ends == true then pressReady[spellID] = true end
    return ends
end

--- Is spellID ready for the player's next press? The one readiness answer every part of the
--- queue shares, so a spell never reads ready in one place and on cooldown in another: the
--- GCD look-ahead of BlizzardAPI.IsSpellReady and, with no game pick (WoW Forever), a cooldown
--- that ends by the next press (a cast or shot in progress). true / false, or nil unknown.
function SpellQueue._ReadyByNextPress(spellID, now)
    local ready, why = BlizzardAPI.IsSpellReady(spellID)
    -- IsSpellReady answers true when it cannot read the cooldown at all; that is no evidence
    -- the cooldown is over, so the caller's own cooldown read stands.
    if why == "no cooldown API" or why == "cooldown query failed (fail-open)" then return nil end
    if ready == false and not BlizzardAPI.HasGamePick() and BlizzardAPI.CooldownEndsWithin
       and SpellQueue._CooldownEndsByNextPress(spellID, now) == true then
        ready = true
    end
    return ready
end
-- When the fight against the current target began (the first in-combat build since the
-- target was chosen); a fight this long is worth an armor reduction or an ordinary damage over
-- time spell. It is no reason to spend a long cooldown or Bane of Doom (HoldAutomaticBurst).
local targetFightStartedAt
local LONG_FIGHT_SECONDS = 20
-- When this combat began (first in-combat build); "already cast this fight" reads against it.
local combatStartedAt
-- Sunk entries record what holds them (self-buff, target debuff, totem) with the central clock,
-- which draws the time left on every surface. Holds are replaced per build.
local AuraClock = LibStub("JustAC-AuraClock", true)
-- Resources that drain out of combat (rage, runic power): a buff paid with them cannot be
-- cast before a pull, so the end of a fight is its cheap moment. A deliberate, hand-kept subset
-- of power types (a game rule, not a signal); energy and mana refill or keep out of combat.
local Upkeep = { DRAINING_POWER = {} }
do
    local PT = Enum and Enum.PowerType
    if PT then
        if PT.Rage then Upkeep.DRAINING_POWER[PT.Rage] = true end
        if PT.RunicPower then Upkeep.DRAINING_POWER[PT.RunicPower] = true end
    end
end
-- A cast-only requirement (the buff only shortens the cast) applies once the buff has been
-- seen on the player this session. A player who cannot gain it (Maelstrom Weapon is a belt
-- engraving on Forever, so no low-level shaman has it) never shows it, and the spell stays a
-- normal full-length cast instead of waiting for stacks that never come.
local castOnlyBuffSeen = {}
-- A cast longer than its global cooldown is likely to land on a corpse below DYING_TARGET_PCT.
-- The spell's own GCD as measured (BlizzardAPI.GetSpellGCD), else the unhasted 1.5s.
local function IsLongCast(spellID)
    if not BlizzardAPI.GetCachedSpellInfo then return false end
    local ok, info = pcall(BlizzardAPI.GetCachedSpellInfo, spellID)
    if not ok or type(info) ~= "table" then return false end
    local castTime = info.castTime
    if BlizzardAPI.IsSecretValue(castTime) or type(castTime) ~= "number" then return false end
    local gcd = BlizzardAPI.GetSpellGCD and BlizzardAPI.GetSpellGCD(spellID)
    if not gcd then gcd = UNHASTED_GCD_SECONDS end
    return castTime > gcd * 1000
end
-- SimC-mode blend: a ranked entry sorts by ctx*CONTEXT_STRIDE + simc, so the ContextRank
-- fit-bucket (0..RANK_SINK) always dominates and the SimC list index only orders within a
-- bucket. STRIDE exceeds any SimC rank component; an ability the SimC list omits takes
-- SIMC_UNRANKED (trails the ranked ones inside its own context bucket, not the whole queue).
local CONTEXT_STRIDE = 1000
local LEAD_BARRED_PENALTY = 100000   -- above any context*stride + rank: sorts after every timeable entry
local SIMC_UNRANKED  = 999
-- Reduce (archetype, range) to a target pattern. Cleave counts as melee-multi: a cleave
-- ability is treated as equivalent to a melee/PBAoE AoE. AoE keeps its own geometry
-- (melee/PBAoE vs ranged/ground); ST is single-target. Untagged -> nil -> neutral.
local function pattern(arch, range)
    if arch == "aoe"    then return (range == "ranged") and "rmulti" or "mmulti" end
    if arch == "cleave" then return "mmulti" end
    if arch == "st"     then return "st" end
    return nil
end
local function ContextRank(spellID, ctxArch, ctxRange, ctxRole, ctxExecute, ctxOutOfMelee, ctxDying)
    if ctxExecute and SpellDB and SpellDB.GetGate and SpellDB.GetGate(spellID) == "execute" then
        return 0
    end
    -- Below the execute float on purpose: an execute-gated finisher is exactly the
    -- right press on a dying mob and keeps its promotion. It is the multi-minute
    -- cooldowns that buy nothing here.
    if ctxDying then
        local triggers = ResolveBurstTriggers()
        if triggers and IsBurstTrigger(triggers, spellID) then return RANK_SINK end
        if not BlizzardAPI.HasGamePick() and IsLongCast(spellID) then return RANK_SINK end
    end
    local range = SpellDB and SpellDB.GetRange and SpellDB.GetRange(spellID)
    if ctxOutOfMelee and range == "melee" then
        return RANK_SINK
    end
    if not ctxArch then return ARCH_UNK end   -- no context to match against: uniform neutral
    -- No game pick (WoW Forever): the context is only the enemy count, which already chose the
    -- list tier, and the archetype tags are generated from Retail spell data. The tier list's
    -- own order stands; the confirmed reads above (execute, dying target, out of melee) remain.
    if not BlizzardAPI.HasGamePick() then return ARCH_UNK end
    local dist = 0
    local arch = SpellDB and SpellDB.GetArch and SpellDB.GetArch(spellID)
    local pat = pattern(arch, range)
    local ctxPat = pattern(ctxArch, ctxRange)
    if not pat or not ctxPat then
        dist = dist + ARCH_UNK
    elseif pat ~= ctxPat then
        if pat ~= "st" and ctxPat ~= "st" then
            dist = dist + GEOM_PEN    -- both multi, different geometry (melee vs ranged)
        else
            dist = dist + ARCH_MISS   -- multi vs single-target
        end
    end
    local role = SpellDB and SpellDB.GetRole and SpellDB.GetRole(spellID)
    if role and ctxRole and role ~= ctxRole then
        dist = dist + ROLE_PEN
    end
    return dist
end

-- Action-bar usability can expose cast conditions the spell-level read misses.
-- Neither read reliably exposes facing on Forever; rear attacks use a separate gate.
-- Fail-open: a spell on no bar, or a secret read, is never treated as barred.
local function IsBarGreyedOut(spellID)
    local barUsable, barNoPower = BlizzardAPI.GetActionBarUsability(spellID)
    return barUsable == false and barNoPower == false
end

--- Is an attack made from behind (Backstab, Shred) not the press for now? Second answer: only for
--- want of proof that you are behind (SpellQueue._behindTarget), so it can be offered as the reason
--- to move ("flank") rather than hidden.
local function IsRearAttackBlocked(spellID, readCache)
    if not BlizzardAPI.IsForever() then return false end
    local requirement = SpellDB.GetForeverRearRequirement(spellID)
    if not requirement then return false end
    local ok, stealthed = pcall(IsStealthed)
    if not ok then
        geterrorhandler()(stealthed)
        return false
    end
    if BlizzardAPI.IsSecretValue(stealthed) or stealthed ~= false then return false end
    local onMe = BlizzardAPI.SafeUnitIsUnit("targettarget", "player", nil)
    local flank = false
    if onMe == true then
        SpellQueue._behindTarget = nil   -- it turned to you
    else
        -- On someone else (a tank, a pet) you may be behind it, or still in front where it left
        -- you; an unreadable answer says no more. With no target at all (an enemy not yet
        -- pulled), out of stealth it turns to you with the first hit, so the attack is no opener
        -- either (a rogue cannot stay behind an enemy that turns to face them). Only a readable
        -- "no target" counts.
        local ok, exists = pcall(UnitExists, "targettarget")
        flank = onMe == nil or not ok or BlizzardAPI.IsSecretValue(exists) or exists
        if flank and SpellQueue._behindTarget then return false end
    end
    if requirement.talent then
        local knownOk, known = pcall(C_SpellBook.IsSpellKnown, requirement.talent)
        if not knownOk then
            geterrorhandler()(known)
            return false
        end
        if BlizzardAPI.IsSecretValue(known) or known ~= false then return false end
    end
    if requirement.aura and BlizzardAPI.IsBuffWindowActive(requirement.aura, nil, readCache) then return false end
    return true, flank
end

--- Structurally unusable: confirmed unusable for a NON-resource reason the cooldown model
--- can't see (wrong form/stance, no stealth, missing required aura, disabled), via the
--- never-secret C_Spell.IsSpellUsable, then the action bar; Forever's rear attacks have their
--- own gate. The game evaluates form, talents, stealth, and cast conditions for us, so no
--- static form/stealth/caster-aura tables are needed (it also knows form-bypass
--- hero talents the static data can't see). Resource starvation (energy/rage
--- refills every GCD) is transient and must NOT sink here or the queue churns every
--- press, so notEnoughResources is excluded. A secret/unknown read fails open to
--- "usable" (BlizzardAPI.IsSpellUsable handles that fallback) and leaves order alone.
local function IsUnusableNonResource(spellID)
    if SpellQueue._RearBlock(spellID, SpellQueue._b) then return true end   -- the build's own answer
    local usable, notEnoughResources = BlizzardAPI.IsSpellUsable(spellID, true)
    if usable == false then return notEnoughResources == false end
    return IsBarGreyedOut(spellID)
end
SpellQueue.IsUnusableNonResource = IsUnusableNonResource  -- shared with /jac why

--- Confirmed out of range on the current target. Catches range gates usability can't see:
--- a minimum range (Heroic Throw inside 8yd), melee against a kited target. IsSpellInRange's
--- boolean is never secret (only the yardage is - same read the icon's red range tint uses).
--- nil (no range requirement, no valid target) or a secret fails open and leaves order alone.
--- No debounce: the flip only happens on genuine positional change, and the queue is
--- context-live by design (melee sink, execute float) - the red tint explains the move.
local function IsConfirmedOutOfRange(spellID)
    -- Fail open: nil (unknown) leaves the order alone; only a confirmed false sinks.
    return BlizzardAPI.AbilityInRange(spellID) == false
end
SpellQueue.IsConfirmedOutOfRange = IsConfirmedOutOfRange  -- shared with /jac why

--- Out of range because the enemy is too near (SpellDB.IsTooClose), given the ability's own range
--- read. Without a confirmed "out of range" only the built-in Forever lists act on it: an unknown
--- read counts as too near, and a read of "in range" stands except for a single ranged weapon
--- attack (Throw, Shoot Bow) in melee reach, where it only interrupts the melee swings.
--- Shared with /jac why.
function SpellQueue._TooClose(spellID, abilityRange)
    if not (SpellDB and SpellDB.IsTooClose) then return false end
    if abilityRange ~= false and (SpellQueue._rotationIsCustom or not BlizzardAPI.IsForever()) then return false end
    if abilityRange == true and (not SpellDB.IsForeverRangedFiller(spellID)
       or SpellDB.GetToggleAttack(spellID) or SpellDB.IsTargetWithin(5) ~= true) then return false end
    return SpellDB.IsTooClose(spellID)
end

--- Is the enemy too far even for what the list casts before its form press (Moonfire before Bear
--- Form)? A form has no range of its own, so with every cast out of range it led, worn as the melee
--- attack behind it, on an enemy a step beyond casting range. True only when every such attack is
--- confirmed out of range; a list that starts with its form never answers true.
SpellQueue._formAttacks = {}
function SpellQueue._FormTooFar(b)
    if SpellQueue._rotationIsCustom or not (RotationImport and RotationImport.AttacksBeforeForm) then return false end
    local ids = RotationImport.AttacksBeforeForm(b.simcCtx, SpellQueue._formAttacks)
    for i = 1, #ids do
        if not IsConfirmedOutOfRange(ids[i]) then return false end
    end
    return #ids > 0
end

local function IsLiveAttackableTarget()
    if not UnitExists("target") or not UnitCanAttack("player", "target") then return false end
    local ok, dead = pcall(UnitIsDeadOrGhost, "target")
    if not ok then
        geterrorhandler()(dead)
        return false
    end
    return not BlizzardAPI.IsSecretValue(dead) and dead == false
end

--- Append a bucket's entries to recommendedSpells in profile-distance order
--- (closest match first), stable within each rank. Returns the new spellCount.
local rankSortIdx = {}
-- Comparator hoisted to module scope (reads the sortRanks upvalue set below) so the
-- hot path doesn't allocate a fresh closure on every call - AppendRankedBucket runs
-- ~2x per queue build (proc + normal buckets), ~30Hz in combat.
local sortRanks
local function rankSortComparator(a, b)
    if sortRanks[a] ~= sortRanks[b] then return sortRanks[a] < sortRanks[b] end
    return a < b
end
local function AppendRankedBucket(bucket, ranks, count, recommendedSpells, spellCount, maxIcons)
    if count == 0 or spellCount >= maxIcons then return spellCount end
    if count == 1 then
        recommendedSpells[spellCount + 1] = bucket[1]
        return spellCount + 1
    end
    -- Stable sort by rank (ascending = higher priority), ties keeping insertion order.
    -- Handles both ContextRank (0..RANK_SINK) and SimC priority ranks (a list index that
    -- can exceed RANK_SINK, plus a large unranked sentinel) - the old 0..RANK_SINK
    -- bucket-iteration silently dropped anything ranked above RANK_SINK.
    wipe(rankSortIdx)
    for i = 1, count do rankSortIdx[i] = i end
    sortRanks = ranks
    table.sort(rankSortIdx, rankSortComparator)
    for k = 1, count do
        if spellCount >= maxIcons then break end
        spellCount = spellCount + 1
        recommendedSpells[spellCount] = bucket[rankSortIdx[k]]
    end
    return spellCount
end

--- Categorize rotation spells: helpers for CategorizeAndAssembleRotation (further down, with
--- the bucket order in its own comment) start here.

-- True if any positive SimC buff-window gate is active (engine-truth via the
-- duration-object probe). A ranked ability with its window up promotes like a proc.
local function SimcBuffWindowActive(gates, readCache)
    if not gates then return false end
    for i = 1, #gates do
        local g = gates[i]
        if g.t == "buff" and not g.neg and g.id
           and BlizzardAPI.IsBuffWindowActive and BlizzardAPI.IsBuffWindowActive(g.id, g.dur, readCache) then
            return true
        end
    end
    return false
end

-- True if a positive buff-window gate is one the AC pick ALREADY revealed as active. AC only
-- recommends a window-gated spell inside its window, so its pick launders the window state even
-- when the buff aura is secret (the aura probe above can't see secret auras). This promotes a
-- sibling that shares the pick's window that the probe alone would miss.
local function GateInPickWindows(gates, pickWindows)
    if not gates or not pickWindows then return false end
    for i = 1, #gates do
        local g = gates[i]
        if g.t == "buff" and not g.neg and g.id and pickWindows[g.id] then return true end
    end
    return false
end

--- True when the entry carries any positive buff-window gate at all - i.e. the
--- SimC data DEFINES a window this ability belongs to (vs. "cast on cooldown").
local function HasPositiveBuffGate(gates)
    if not gates then return false end
    for i = 1, #gates do
        local g = gates[i]
        if g.t == "buff" and not g.neg and g.id then return true end
    end
    return false
end

--- True when one of the entry's positive window gates IS Blizzard's current pick
--- (raw or display form) - AC is recommending the very ability that opens this
--- window (e.g. pick = Tiger's Fury while Berserk is gated on the TF buff), so
--- the window is about to exist even though no aura is up yet.
local function TriggerWindowOpenerIsPick(gates, pickID, pickDisplay)
    if not gates or not pickID then return false end
    for i = 1, #gates do
        local g = gates[i]
        if g.t == "buff" and not g.neg and g.id
           and (g.id == pickID or g.id == pickDisplay) then
            return true
        end
    end
    return false
end

--- Does this spell spend power? Plain metadata (GetSpellPowerCost is unannotated). Read by
--- the starved check and by the power-cap promotion.
-- Verdict cached per spellID (cost tables are static per talent build; the API
-- allocates a fresh table per call and this runs per candidate per build).
-- Wiped with the spell cache on SPELLS_CHANGED.
local spenderCache = {}
local function IsSpenderSpell(spellID)
    local cached = spenderCache[spellID]
    if cached ~= nil then return cached end
    local verdict = false
    if C_Spell and C_Spell.GetSpellPowerCost then
        local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
        if ok and type(costs) == "table" and not BlizzardAPI.IsSecretValue(costs) then
            for i = 1, #costs do
                local c = costs[i]
                local amt = c and c.cost
                if type(amt) == "number" and not (issecretvalue and issecretvalue(amt)) and amt > 0 then
                    verdict = true
                    break
                end
            end
        end
    end
    spenderCache[spellID] = verdict
    return verdict
end

-- Discrete point-style power types: exact plain count via GetClassResourcePoints;
-- everything else is continuous and gates through the engine threshold curve.
local DISCRETE_POWER = {}
local resourcePowerTypes = {}
do
    local PT = Enum and Enum.PowerType
    if PT then
        for res, name in pairs({ combo_points = "ComboPoints", runes = "Runes",
            soul_shard = "SoulShards", holy_power = "HolyPower", chi = "Chi",
            arcane_charges = "ArcaneCharges", essence = "Essence" }) do
            resourcePowerTypes[res] = PT[name]
            if PT[name] then DISCRETE_POWER[PT[name]] = true end
        end
    end
end

-- Spells whose plain cost table had no point-resource row: spellID -> when to read it again.
-- The read allocates a table and runs per entry per build. Whether an effect can drop or add
-- a row is unverified, so the answer expires instead of lasting until SPELLS_CHANGED. Module
-- fields, not locals: this chunk sits near Lua 5.1's 200-local cap.
SpellQueue._noPointCost = {}
SpellQueue._NO_POINT_COST_SECONDS = 5

local function MissingMinimumResource(spellID, count, resource)
    local powerType = resource and resourcePowerTypes[resource]
    if count == nil or not powerType or not (C_Spell and C_Spell.GetSpellPowerCost) then return false end
    local readAt = SpellQueue._noPointCost[spellID]
    if readAt and GetTime() < readAt then return false end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or BlizzardAPI.IsSecretValue(costs) or type(costs) ~= "table" then return false end
    local pointRow = false   -- a point-resource row, or one that cannot be ruled out
    for i = 1, #costs do
        local c = costs[i]
        if BlizzardAPI.IsSecretValue(c) or type(c) ~= "table"
           or BlizzardAPI.IsSecretValue(c.type) or type(c.type) ~= "number"
           or DISCRETE_POWER[c.type] then
            pointRow = true
        end
        if not BlizzardAPI.IsSecretValue(c) and type(c) == "table"
           and not BlizzardAPI.IsSecretValue(c.type) and c.type == powerType
           and not BlizzardAPI.IsSecretValue(c.minCost) and type(c.minCost) == "number"
           and not BlizzardAPI.IsSecretValue(c.requiredAuraID)
           and not BlizzardAPI.IsSecretValue(c.hasRequiredAura)
           and (c.requiredAuraID == 0 or c.hasRequiredAura == true)
           and count < c.minCost then
            return true
        end
    end
    if not pointRow then
        SpellQueue._noPointCost[spellID] = GetTime() + SpellQueue._NO_POINT_COST_SECONDS
    end
    return false
end
SpellQueue._MissingMinimumResource = MissingMinimumResource

local tieredSpenderCache = {}   -- spellID -> Enum.PowerType of its tiered cost row
local function TieredSpenderType(spellID)
    local cached = tieredSpenderCache[spellID]
    if cached then return cached end
    local readAt = SpellQueue._noPointCost[spellID]
    if readAt and GetTime() < readAt then return nil end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or type(costs) ~= "table" or BlizzardAPI.IsSecretValue(costs) then return nil end
    local pointRow = false   -- a point-resource row, or one that cannot be ruled out
    for i = 1, #costs do
        local c = costs[i]
        if BlizzardAPI.IsSecretValue(c) or type(c) ~= "table"
           or BlizzardAPI.IsSecretValue(c.type) or type(c.type) ~= "number"
           or DISCRETE_POWER[c.type] then
            pointRow = true
        end
        if type(c) == "table" and not BlizzardAPI.IsSecretValue(c.type) and DISCRETE_POWER[c.type]
           and not BlizzardAPI.IsSecretValue(c.cost) and not BlizzardAPI.IsSecretValue(c.minCost)
           and type(c.cost) == "number" and type(c.minCost) == "number"
           and c.cost > c.minCost then
            -- Cached only once seen: the optional part can read 0 while no points are
            -- held, so a non-tiered read is never final.
            tieredSpenderCache[spellID] = c.type
            return c.type
        end
    end
    -- A row that reads non-tiered is never final (above); no point row at all is, for a while.
    if not pointRow then
        SpellQueue._noPointCost[spellID] = GetTime() + SpellQueue._NO_POINT_COST_SECONDS
    end
    return nil
end
--- How many points a TIERED finisher should pool against THIS target (see TargetPointCap
--- for the per-target number). Forever's leveling policy avoids pooling extra points
--- on short-lived enemies; living-target carryover has not been verified.
--- Tiered: the discrete cost row has an optional part (cost > minCost - "costs 1 point,
--- spends up to 4 more"), so any point count casts it, just weaker. Fixed-cost consumers
--- (a 3 Holy Power or 2 Chi spender) have no tiers and keep the source threshold.
--- Excluded even when tiered: self buffs (Slice and Dice) and DoTs (Rupture, Rip), whose
--- value is their duration, and crowd control (Kidney Shot), whose value is its length.
--- Returns the cap, or nil for "follow the source".
local function PointGateCap(spellID, resource, cap)
    if not (cap and spellID and resource) or BlizzardAPI.HasGamePick() then return nil end
    local powerType = resourcePowerTypes[resource]
    if not powerType or not (C_Spell and C_Spell.GetSpellPowerCost) then return nil end
    if TieredSpenderType(spellID) ~= powerType then return nil end
    if not (SpellDB and SpellDB.IsPureSelfAura and SpellDB.IsTargetDot and SpellDB.IsOffensiveSpell)
       or SpellDB.IsPureSelfAura(spellID) or SpellDB.IsTargetDot(spellID)
       or not SpellDB.IsOffensiveSpell(spellID) then
        return nil
    end
    return cap
end


--- Points worth pooling against the current target, or nil for "follow the source".
--- Elites, rares that are elite, and bosses get nil: they live long enough for full
--- finishers. Everything else (normal, rare, trivial, minus):
---   * CONFIRMED below 20%: 0 - the spell's own minimum cost is the only requirement.
---   * CONFIRMED below 50%: 2.
---   * otherwise 3, which is also the fallback when health cannot be read at all: the
---     classification alone says the mob dies fast. Trivial and minus mobs fall back to 2.
--- UnitClassification is NeverSecret; an unreadable one reads as elite (nil, no change).
local function TargetPointCap()
    if not (UnitExists("target") and UnitCanAttack("player", "target")) then return nil end
    if BlizzardAPI.IsTargetBoss and BlizzardAPI.IsTargetBoss() then return nil end
    local ok, class = pcall(UnitClassification, "target")
    if not ok or type(class) ~= "string" or BlizzardAPI.IsSecretValue(class) then return nil end
    if class ~= "normal" and class ~= "rare" and class ~= "trivial" and class ~= "minus" then
        return nil
    end
    local below = BlizzardAPI.IsUnitHealthBelow
    if below then
        if below("target", DYING_TARGET_PCT) == true then return 0 end
        if below("target", 50) == true then return 2 end
    end
    if class == "trivial" or class == "minus" then return 2 end
    return 3
end

--- The resource a "Hold Until" dial gates on: the spell's OWN cost rows, discrete
--- row preferred - points are the strategic resource, while a continuous cost is
--- usually a tax the starved sink already covers. Returns kind ("pts"|"pct"),
--- Enum.PowerType, localized power name; nil when the spell has no cost row.
--- Shared with the options dial builder so both shape from the same rule.
function SpellQueue.GetHoldResource(spellID)
    if not (spellID and C_Spell and C_Spell.GetSpellPowerCost) then return nil end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or type(costs) ~= "table" or BlizzardAPI.IsSecretValue(costs) then return nil end
    local cont
    for i = 1, #costs do
        local c = costs[i]
        local t = c and c.type
        if type(t) == "number" and not (issecretvalue and issecretvalue(t)) then
            if DISCRETE_POWER[t] then
                return "pts", t, c.name and _G[c.name] or nil
            elseif not cont and type(c.cost) == "number"
                   and not (issecretvalue and issecretvalue(c.cost)) and c.cost > 0 then
                cont = c
            end
        end
    end
    if cont then return "pct", cont.type, cont.name and _G[cont.name] or nil end
    return nil
end

--- `value op n` for a gate's operator: true / false, nil for an unknown operator or value.
local function CompareOp(value, op, n)
    if value == nil or n == nil then return nil end
    if     op == ">=" then return value >= n
    elseif op == "<=" then return value <= n
    elseif op == ">"  then return value >  n
    elseif op == "<"  then return value <  n
    elseif op == "="  then return value == n
    elseif op == "!=" then return value ~= n
    end
    return nil
end

--- Does one countable-resource gate hold? true / false / nil (deficit with unknown max).
local function ResourceGateHolds(g, resCount, resMax)
    local value = resCount
    if g.deficit then
        value = (type(resMax) == "number" and resMax > 0) and (resMax - resCount) or nil
    end
    return CompareOp(value, g.op, g.n)
end

-- SimC resource token -> Enum.PowerType, resolved lazily so a missing Enum can
-- never break file load. Only CONTINUOUS resources belong here; the countable
-- ones (combo points, chi, shards...) have their own exact read above.
local simcPowerTypes
local function SimcPowerType(res)
    if not simcPowerTypes then
        local E = (Enum and Enum.PowerType) or {}
        simcPowerTypes = {
            mana = E.Mana, rage = E.Rage, focus = E.Focus, energy = E.Energy,
            runic_power = E.RunicPower, astral_power = E.LunarPower,
            maelstrom = E.Maelstrom, insanity = E.Insanity,
            fury = E.Fury, pain = E.Pain,
        }
    end
    return simcPowerTypes[res]
end

-- Where each value rests, as "is it below any line": read in place of a threshold the engine can
-- no longer answer (GateVerdict). Mana refills to full, rage decays to empty, health rests full.
-- Energy and the target's health are absent: they keep "no opinion" (measured, see GateVerdict).
local RESTS_BELOW = { health = false, mana = false, rage = true }

--- The ONE verdict rule for every threshold gate: given the engine's
--- below/at-or-above answer, does this gate block? An unreadable answer (nil)
--- never blocks here - an unevaluable gate must keep the entry's delegated behaviour
--- rather than bury it on a guess. GateVerdict settles the exceptions before asking:
--- a `required` gate is not met, a closed threshold technique reads RESTS_BELOW.
--- `.deficit` inverts the sense: "lots of room left" IS "the level is low".
local function ThresholdGateBlocks(g, below)
    if below == nil then return false end
    local wantBelow
    if     g.op == ">=" or g.op == ">"  then wantBelow = false
    elseif g.op == "<"  or g.op == "<=" then wantBelow = true
    else return false end                      -- = / != are not thresholds
    if g.deficit then wantBelow = not wantBelow end
    return below ~= wantBelow
end

--- The percentage a continuous-resource gate resolves to, plus its power type.
--- SimC states these in ABSOLUTE units while the gate takes a percentage, so the
--- conversion goes through UnitPowerMax - plain, and read LIVE because talents
--- move maximums. `.pct` forms arrive as percentages already; `.deficit` asks
--- about the room left, so the threshold becomes max-N (the comparison flips in
--- ThresholdGateBlocks). Shared with the gates probe so the number it
--- displays is the number this actually uses.
function SpellQueue.PowerGateThreshold(g)
    local pt = g and g.res and SimcPowerType(g.res)
    if not (pt and g.n) then return nil, nil end
    if g.ispct and not g.deficit then return g.n, pt end
    local max = UnitPowerMax("player", pt)
    if type(max) ~= "number" or max <= 0
       or (issecretvalue and issecretvalue(max)) then return nil, pt end
    return (g.deficit and (100 * (max - g.n) / max) or (100 * g.n / max)), pt
end

--- Aura-STACK gates. The count is secret, but the engine renders it only at or
--- above a minimum we name, so "at least N" is the one question available - and
--- every SimC comparison reduces to one or two of them. `=` is the only form that
--- costs two. Unanswerable at any step -> nil -> the gate does not block.
local function StackAtLeast(unit, id, k)
    if k <= 0 then return true end
    return BlizzardAPI.GetAuraStackAtLeast(unit, id, k)
end

--- Does one stack gate HOLD? true / false / nil (unanswerable).
local function StackHolds(unit, g)
    local n, op, id = g.n, g.op, g.id
    if op == ">=" then return StackAtLeast(unit, id, n) end
    if op == ">"  then return StackAtLeast(unit, id, n + 1) end
    local a
    if op == "<" then
        a = StackAtLeast(unit, id, n)
    elseif op == "<=" then
        a = StackAtLeast(unit, id, n + 1)
    elseif op == "=" then
        a = StackAtLeast(unit, id, n)
        if a == nil then return nil end
        if not a then return false end          -- below n, so not equal to n
        local hi = StackAtLeast(unit, id, n + 1)
        if hi == nil then return nil end
        return not hi                            -- at n, and not above it
    else
        return nil
    end
    if a == nil then return nil end
    return not a
end

SpellQueue._StackHolds = StackHolds            -- diagnostics (/jac inspect gates)

-- The full stack of a slow armor-style debuff (Sunder Armor) pays only on a target that lives
-- through it: an elite or a boss, grouped or solo. A regular target dies before five
-- applications pay back their global cooldowns and rage, even in a group or one to three levels
-- above (2026-11-24 simulation: Arms 20 to 70% slower on grouped regular targets at 30 to 60,
-- every warrior tree 5 to 14% slower solo against higher levels from 40). Most dungeon trash is
-- elite, so dungeons keep stacking through the classification.
local function IsStackPayoffContext()
    local ok, classification = pcall(UnitClassification, "target")
    return ok and not BlizzardAPI.IsSecretValue(classification)
       and (classification == "elite" or classification == "rareelite"
            or classification == "worldboss")
end

--- An elite or a boss outlives a damage over time spell, so the dying-target floor
--- (DOT_MIN_TARGET_PCT) never holds one back on it.
local function DotFloorExempt()
    return IsStackPayoffContext() or (BlizzardAPI.IsTargetBoss and BlizzardAPI.IsTargetBoss()) == true
end

local gateCtx = {}   -- reused: this runs per entry per build and must not allocate

-- Forever: are the list's mana spells all unaffordable right now? Answered once per build, when
-- its first `starved` gate asks; nil = no answer (retail, or nothing that costs mana).
local buildStarved
local manaCostCache = {}   -- spellID -> true / false (plain reads only)

--- Does this spell cost mana? GetSpellPowerCost is static per rank; cached when plain.
local function CostsMana(spellID)
    local v = manaCostCache[spellID]
    if v ~= nil then return v end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or type(costs) ~= "table" or BlizzardAPI.IsSecretValue(costs) then return false end
    v = false
    for _, c in ipairs(costs) do
        if c.type == 0 and not BlizzardAPI.IsSecretValue(c.cost) and (c.cost or 0) > 0 then v = true end
    end
    manaCostCache[spellID] = v
    return v
end

--- "Too low on mana to cast the rotation": among the known spells of this build that cost mana,
--- none is usable and at least one is short of power (IsSpellUsable's insufficientPower, plain on
--- Forever in combat). What Life Tap waits for: the 10%-of-mana line in the sims misses a level-6
--- warlock whose Shadow Bolt costs a fifth of the bar.
--- The scan runs on the first `starved` gate a build evaluates: few lists carry one, and without
--- one nothing reads the answer. NoteManaStarved only notes the build's list.
local function NoteManaStarved(rotationList)
    buildStarved = nil
    SpellQueue._starvedList = nil
    if BlizzardAPI.HasGamePick() then return end
    SpellQueue._starvedList = rotationList
end

function SpellQueue._ScanManaStarved()
    local rotationList = SpellQueue._starvedList
    SpellQueue._starvedList = nil
    if not rotationList then return end
    local short = false
    for i = 1, #rotationList do
        local id = rotationList[i]
        if C_SpellBook.IsSpellKnown(id) and CostsMana(id) then
            local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
            if usable == true then buildStarved = false; return end
            if notEnough == true then short = true end
        end
    end
    if short then buildStarved = true end
end

--- Applications, not aura prerequisites (Forever): a DoT that does its damage over time is not
--- started where it cannot tick out, in a short group fight or on a regular target already below
--- DOT_MIN_TARGET_PCT, nor on a target tagged by others (_IsLowValueTarget, an option).
--- A big upfront hit (frontal) still pays, but on a dying target a cast-time
--- spell must be mostly its hit: the cast costs more than a part-hit returns. In a fast solo fight
--- a first application has a higher floor, and only a spell that is mostly its hit skips it. A DoT
--- that already ran on this target is past that question. True only on confirmed reads.
local function DotWontStart(id)
    if not id or BlizzardAPI.HasGamePick() then return false end
    if fastSoloFight
       and not (SpellDB and SpellDB.IsMostlyUpfrontDot and SpellDB.IsMostlyUpfrontDot(id))
       and BlizzardAPI.IsUnitHealthBelow and UnitExists("target")
       and BlizzardAPI.IsUnitHealthBelow("target", FAST_DOT_MIN_TARGET_PCT) == true
       and not (DotTracker and DotTracker.HasRunOnTarget
                and DotTracker.HasRunOnTarget(BlizzardAPI.GetDisplaySpellID(id))) then
        return true
    end
    local frontal = SpellDB and SpellDB.IsFrontalDot and SpellDB.IsFrontalDot(id)
    if not frontal and (shortGroupFight or SpellQueue._lowValueTarget == "others") then return true end
    if BlizzardAPI.IsUnitHealthBelow and UnitExists("target")
       and BlizzardAPI.IsUnitHealthBelow("target", DOT_MIN_TARGET_PCT) == true
       and not DotFloorExempt() then
        local hitPays = frontal
        if frontal and not (SpellDB.IsMostlyUpfrontDot and SpellDB.IsMostlyUpfrontDot(id)) then
            local cast = BlizzardAPI.GetCastSeconds and BlizzardAPI.GetCastSeconds(BlizzardAPI.GetDisplaySpellID(id))
            hitPays = not (type(cast) == "number" and cast > 0)
        end
        if not hitPays then return true end
    end
    return false
end

--- Does a short group fight give its turn to this spell? Only while the queue offers it: not on the
--- player's own list, not hidden by the player, and on a live target: between two targets nothing is
--- being fought, and the order must not swap there and back. An interrupt (Earth Shock) must be free for damage;
--- any other spell (Arcane Shot) learned, affordable and not out of range. Its cooldown is not
--- asked: the two share it.
function SpellQueue._ShortFightGoesTo(spellID)
    if SpellQueue._shortGroupTarget ~= true or SpellQueue._rotationIsCustom
       or SpellQueue.IsSpellBlacklisted(spellID) or not IsLiveAttackableTarget()
       or not (SpellDB and SpellDB.IsInterruptTypeSpell) then return false end
    if SpellDB.IsInterruptTypeSpell(spellID) then
        return SpellQueue._InterruptFreeForDamage ~= nil
            and SpellQueue._InterruptFreeForDamage(spellID) == true
    end
    local known = RotationImport and RotationImport.HighestKnownRank and RotationImport.HighestKnownRank(spellID)
    if not known then return false end
    local usable, notEnough = BlizzardAPI.IsSpellUsable(known, false)
    return usable == true and notEnough ~= true and BlizzardAPI.AbilityInRange(known) ~= false
end

--- ONE gate's verdict: true (holds), false (does not), nil (cannot tell). Every gate
--- question in the queue reduces to this plus three-valued and/or, which is what lets a
--- GROUP nest: an `any` holds the moment a member holds and fails only when every member
--- fails, an `all` is its mirror, and either stays nil while a member is unreadable. That
--- keeps an imported condition whole - `(low runic power | low-ish with the buff up)` used
--- to be thrown away for having a bracket in it.
---
--- `strict` is the difference between the two readings the queue needs. SINKING an entry
--- fails open: a buff or a dot gate reads as nil and buries nothing, except a "not while X"
--- with X up on a client without a game pick, and a DoT that DotWontStart rules out. SEATING
--- one in slot 1 demands proof, so there a buff window we cannot see is a definite no. A
--- cooldown reads the same either way: BlizzardAPI.IsSpellOnCooldown always answers.
---
--- Stealth gate (`stealthed.rogue`, or a SimC variable that is purely stealth states): the
--- game answers IsStealthed plainly in combat, and it covers Stealth, Vanish, Shadow Dance,
--- Subterfuge, Prowl and Shadowmeld - the same set SimC means. neg = "not while stealthed".
local function GateVerdict(g, ctx)
    local t = g.t
    if t == "any" or t == "all" then
        local members, unknown, decisive = g.g, false, (t == "any")
        -- No members is not "everyone agreed": an empty `any` would read as false and
        -- bury the entry. The generator never emits one, which is why it must be said.
        if not members or #members == 0 then return nil end
        for i = 1, #members do
            local v = GateVerdict(members[i], ctx)
            if v == nil then
                unknown = true
            elseif v == decisive then
                return v              -- one true settles an `any`, one false an `all`
            end
        end
        if unknown then return nil end
        return not decisive           -- nothing decided it, so every member agreed
    end

    if t == "stealth" then
        local stealthed = (IsStealthed and IsStealthed()) and true or false
        return (g.neg == true) ~= stealthed
    end
    if t == "group" then
        -- In a party or raid, on a confirmed read only. Unknown is not a group: what this guards
        -- (Vanish, which resets a fight fought alone) must never be offered on a guess.
        local grouped = BlizzardAPI.IsGrouped() == true
        -- `short` names a spell with a faster payoff on the same cooldown (Earth Shock for Flame
        -- Shock): a short fight that gives that spell the turn counts as solo.
        if grouped and g.short and SpellQueue._ShortFightGoesTo(g.short) then grouped = false end
        return (g.neg == true) ~= grouped
    end
    if t == "known" then
        -- Forever lists: a talent / rank check (Improved Slam). The spellbook, not the fight,
        -- decides it.
        if not (g.id and C_SpellBook.IsSpellKnown) then return nil end
        -- Known at any rank: a gate names rank 1, and a learned rank 2 can leave rank 1 unknown
        -- to this read (RotationImport.GetRotationGated). A talent has no chain and reads as is.
        local known = C_SpellBook.IsSpellKnown(g.id) and true or false
        if not known and RotationImport and RotationImport.HighestKnownRank then
            known = RotationImport.HighestKnownRank(g.id) ~= nil
        end
        return (g.neg == true) ~= known
    end
    if t == "starved" then
        if SpellQueue._starvedList then SpellQueue._ScanManaStarved() end
        return buildStarved
    end
    if t == "unconfirmed" then return false end
    -- Being hit: a cast started at the next press would be hit before it finishes
    -- (SpellQueue._CastWouldBeHit: the enemy's swing timer, its arrival, or our recent hits).
    if t == "hit" then
        if SpellQueue._CastWouldBeHit then return (SpellQueue._CastWouldBeHit()) == true end
        return SpellQueue._BeingHit ~= nil and SpellQueue._BeingHit() == true
    end
    -- An enemy near you just started to flee (SpellQueue._FleeingNearby, a creature emote).
    if t == "flee" then return SpellQueue._FleeingNearby ~= nil and SpellQueue._FleeingNearby() == true end
    if t == "targets" then
        local count = BlizzardAPI.GetEngagedEnemyCount and BlizzardAPI.GetEngagedEnemyCount()
        if type(count) ~= "number" then return false end   -- helper missing; the count is never nil
        -- Zero is "no visible enemy has us on its threat list": the first second of a pull,
        -- the enemy fighting us has no nameplate, or enemy nameplates are off
        -- (BlizzardAPI.EnemyNameplatesOff, reported by validate). That is no evidence of a pack, so it
        -- reads as one enemy, as the context choice already does: "at least N" still
        -- fails, "fewer than 3" and "at most 1" hold. Measured 2026-11-18: every in-combat
        -- drop to zero in nine sessions came from a count of one.
        if count < 1 then count = 1 end
        return ResourceGateHolds(g, count)
    end
    if t == "totem" then
        if not (g.slot and BlizzardAPI.IsTotemSlotOccupied) then return false end
        local occupied = BlizzardAPI.IsTotemSlotOccupied(g.slot)
        if occupied == nil then return false end
        return occupied ~= (g.neg == true)
    end
    if t == "near" then
        -- Target within g.n yards (point-blank AoE: Arcane Explosion, Hellfire, Blast Wave).
        -- SpellDB.IsTargetWithin: true / false, nil when no range probe settles it. `neg`:
        -- confirmed beyond g.n yards (Thunder Clap past melee reach, against a fleeing enemy).
        -- An unsettled read is no opinion for "within", but never proof of "beyond".
        local within = SpellDB and SpellDB.IsTargetWithin and SpellDB.IsTargetWithin(g.n)
        if g.neg then
            if within ~= false then return false end
            -- While a gap closer carries the player in (SpellQueue._LandingInFlight: Charge,
            -- Intercept), "beyond" is the distance being closed, not proof: Thunder Clap would
            -- flash in slot 1 for the flight and drop back on arrival. Always pass the time:
            -- a nil clock clears the landing.
            if SpellQueue._LandingInFlight and SpellQueue._LandingInFlight(GetTime()) then return false end
            return true
        end
        if within == nil then return nil end
        return within ~= false
    end
    if t == "cast" then
        -- The spell's current cast time in seconds, highest known rank, read fresh (a proc that
        -- makes it instant changes it between builds): GetSpellInfo castTime is plain. Unknown
        -- or secret is no opinion.
        -- A required one (standing in for a stack count, Maelstrom Weapon) is not met unread.
        local holds
        if g.id and BlizzardAPI.GetCastSeconds then
            holds = CompareOp(BlizzardAPI.GetCastSeconds(BlizzardAPI.GetDisplaySpellID(g.id)), g.op, g.n)
        end
        if holds == nil and g.required then return false end
        return holds
    end
    if t == "swing" then
        -- Time to the next auto attack (Forever's PLAYER_SWING tracker): Summon Hawk only while
        -- the next Auto Shot is over a second away. Unknown (no swing yet, not auto-attacking,
        -- retail) is no opinion.
        local rem = g.n and BlizzardAPI.GetSwingRemaining and BlizzardAPI.GetSwingRemaining(g.ranged and 2 or 0)
        return CompareOp(rem, g.op, g.n)
    end
    if t == "resource" then
        if ctx.skipResource then return nil end
        if not (ctx.resCount and g.res == ctx.resName and g.op and g.n) then return nil end
        -- A point cap (PointGateCap): a finisher's "at least N points" is a pooling
        -- preference, lowered to the cap; the spell's own minimum cost
        -- (MissingMinimumResource) still holds, so a cap of 0 is no opinion here.
        local cap = ctx.pointCap
        if cap and not g.deficit and (g.op == ">=" or g.op == ">") then
            local need = g.n
            if g.op == ">" then need = need + 1 end
            if cap < need then
                if cap <= 0 then return nil end
                return ctx.resCount >= cap
            end
        end
        return ResourceGateHolds(g, ctx.resCount, ctx.resMax)
    end
    if t == "power" or t == "execute" or t == "health" then
        -- `=` and `!=` are not thresholds: no opinion rather than a wrong one.
        if not (g.op == ">=" or g.op == ">" or g.op == "<" or g.op == "<=") then return nil end
        local below
        if t == "power" then
            if ctx.skipResource then return nil end
            local pct, pt = SpellQueue.PowerGateThreshold(g)
            below = pct and BlizzardAPI.IsUnitPowerBelow
                and BlizzardAPI.IsUnitPowerBelow("player", pct, pt)
        else
            local unit
            if t == "health" then
                unit = "player"
            elseif UnitExists("target") and UnitCanAttack("player", "target") and not g.neg then
                unit = "target"
            end
            below = unit and g.pct and BlizzardAPI.IsUnitHealthBelow
                and BlizzardAPI.IsUnitHealthBelow(unit, g.pct)
        end
        if below == nil then
            if g.required then return false end
            -- The player always has health to read, so when even that cannot be answered the
            -- engine's threshold technique itself is blocked (a future patch), not this one
            -- read, and every such condition is unknown all the time. Each resource is then
            -- read where it rests: mana as plentiful (a low-mana entry such as Life Tap or
            -- Evocation waits for the readable `starved` branch), rage as empty (a rage dump such
            -- as Heroic Strike or Cleave is not offered), and the player's health as full.
            -- Energy and the target's health keep "no opinion". Measured 2026-11-27 in the
            -- simulator over every tree at levels 20, 40 and 60: +0.5% kill time on average,
            -- against +7.5% with every condition open and +5.4% with every one not met.
            if BlizzardAPI.IsThresholdGateAvailable and BlizzardAPI.IsThresholdGateAvailable() == false then
                local resting
                if t == "health" then resting = RESTS_BELOW.health
                elseif t == "power" and g.res then resting = RESTS_BELOW[g.res] end
                if resting ~= nil then return not ThresholdGateBlocks(g, resting) end
            end
            return nil
        end
        return not ThresholdGateBlocks(g, below)
    end
    if t == "stack" then
        -- Only a confirmed absence waives it; an unreadable read keeps the requirement.
        if g.castOnly and not g.tgt and g.id and not castOnlyBuffSeen[g.id]
           and BlizzardAPI.GetAuraStackAtLeast then
            local up = StackAtLeast("player", g.id, 1)
            if up == true then
                castOnlyBuffSeen[g.id] = true
            elseif up == false then
                return true
            end
        end
        local stackGate = g
        local applicator = ctx.stackApplicator
        local ownGate = applicator and g.id and (g.id == applicator
            or (RotationImport and RotationImport.RankBase
                and RotationImport.RankBase(g.id) == RotationImport.RankBase(applicator)))
        -- `once`: a pack list stops at one application per target, whatever the fight.
        if ownGate and g.tgt and g.id and g.op == "<" and g.n == 1 and not g.once
           and not SpellQueue._rotationIsCustom and not BlizzardAPI.HasGamePick()
           and SpellDB and SpellDB.IsDelayedPayoff and SpellDB.IsDelayedPayoff(g.id)
           and SpellDB.GetStackingMax and IsStackPayoffContext() then
            local maxStacks = SpellDB.GetStackingMax(g.id)
            if type(maxStacks) == "number" and maxStacks > g.n then
                -- One scratch gate per context table: this path must not allocate per build.
                stackGate = ctx.stackScratch
                if not stackGate then
                    stackGate = {}
                    ctx.stackScratch = stackGate
                end
                stackGate.id, stackGate.op, stackGate.n = g.id, g.op, maxStacks
            end
        end
        local holds
        if g.id and g.op and g.n and BlizzardAPI.GetAuraStackAtLeast
           and not (g.tgt and not UnitExists("target")) then
            holds = StackHolds(g.tgt and "target" or "player", stackGate)
        end
        -- Target stacks unreadable: my own landed applications, counted (Sunder Armor).
        if holds == nil and g.tgt and g.id and g.op and g.n and DotTracker and DotTracker.GetOwnStacks
           and UnitExists("target") then
            holds = CompareOp(DotTracker.GetOwnStacks(BlizzardAPI.GetDisplaySpellID(g.id)),
                              stackGate.op, stackGate.n)
        end
        if holds == nil and g.required then return false end
        return holds
    end
    if t == "cd" then
        -- GCD excluded: the real cooldown either is running or is not (IsSpellOnCooldown: the
        -- engine's answer, or its flags and our own cast where that is unreadable).
        -- `neg` means the entry wants it RUNNING (SimC's `cooldown.x.remains`).
        if not (g.id and BlizzardAPI.IsSpellOnCooldown) then
            if ctx.strict then return false end
            return nil
        end
        -- Forever ranks: the gate names rank 1; ask the rank the player has.
        local id = (RotationImport and RotationImport.HighestKnownRank(g.id)) or g.id
        local onCd = BlizzardAPI.IsSpellOnCooldown(id) and true or false
        -- A cooldown that is over by the next press reads as over, as the spell itself does
        -- in the queue: otherwise "X while Y is on cooldown" still held X for the rest of the
        -- GCD in which Y was already offered as ready.
        if onCd and SpellQueue._ReadyByNextPress(id) == true then onCd = false end
        -- Forever: a spell not learned yet is as unavailable as one on cooldown. "Serpent Sting
        -- while Aimed Shot is on cooldown" must hold for a hunter who has no Aimed Shot - read
        -- as "ready", it kept the opener off the queue entirely while levelling.
        if not onCd and not BlizzardAPI.HasGamePick() and C_SpellBook.IsSpellKnown and not C_SpellBook.IsSpellKnown(id) then
            onCd = true
        end
        return (g.neg == true) == onCd
    end
    if t == "prev" then
        -- The last cast is plain (our own casts), so this reads the same in both modes.
        -- `neg`: NOT right after it (Windwalker's no-repeat rule is this, about itself).
        if not (g.id and BlizzardAPI.WasLastCast) then
            if ctx.strict then return false end
            return nil
        end
        return BlizzardAPI.WasLastCast(g.id, g.gcd == true) ~= (g.neg == true)
    end
    if t == "buff" then
        local up = g.id and BlizzardAPI.IsBuffWindowActive
            and BlizzardAPI.IsBuffWindowActive(g.id, g.dur, ctx.auraReads)
        -- No game pick (Forever): a "not while X" whose X is provably up - our own cast inside
        -- its duration - blocks in the sinking reading too, or Battle Shout led with the shout
        -- already up. With a game pick the pick covers it, and a buff consumed early would
        -- still read up from its cast.
        if g.neg and up and not BlizzardAPI.HasGamePick() then return false end
        if not ctx.strict then return nil end
        if g.neg then
            -- "not during X" is provable only for a window we could have opened
            -- ourselves (it has a duration) and did not. A secret aura has no route.
            if not g.dur then return false end
            return not up
        end
        return up and true or false
    end
    if t == "debuff" and g.refresh and ctx.skipRefresh then return nil end
    if (t == "dot" or (t == "debuff" and g.refresh)) and not ctx.strict and DotWontStart(g.id) then
        return false
    end
    if t == "debuff" then
        -- Time left on my own DoT (DotTracker.IsTimeLeftBelow: the engine's timer or mine from
        -- the cast) against N seconds, or against a spell's cast time (ncast). Presence alone
        -- cannot establish remaining seconds or stack requirements: anything else is unknown.
        if g.op then
            -- Waiting for more time on a DoT the queue will not start (Ferocious Bite waits on
            -- Rip): that wait never ends, so it is met and the entry spends without it.
            if (g.op == ">" or g.op == ">=") and not ctx.strict and DotWontStart(g.id) then return true end
            if not (g.id and DotTracker and DotTracker.IsTimeLeftBelow) then return nil end
            local n = g.n
            if g.ncast then
                n = BlizzardAPI.GetCastSeconds and BlizzardAPI.GetCastSeconds(BlizzardAPI.GetDisplaySpellID(g.ncast))
            end
            if type(n) ~= "number" then return nil end
            local below = DotTracker.IsTimeLeftBelow(BlizzardAPI.GetDisplaySpellID(g.id), n, ctx.auraReads)
            if below == nil then return nil end
            if g.op == "<" or g.op == "<=" then return below end
            if g.op == ">" or g.op == ">=" then return not below end
            return nil
        end
        local id = g.id and BlizzardAPI.GetDisplaySpellID(g.id)
        if not id then return nil end
        local slot = Upkeep.DebuffGateTotemSlot(g, id)
        local active
        if slot and BlizzardAPI.IsTotemSlotOccupied then
            active = BlizzardAPI.IsTotemSlotOccupied(slot)
        elseif DotTracker and DotTracker.GetTargetAuraState then
            active = DotTracker.GetTargetAuraState(id, g.refresh == true and not ctx.confirmedAura, ctx.auraReads)
        end
        if active ~= nil and not BlizzardAPI.IsSecretValue(active) then
            if active == (g.neg == true) then return false end
        else
            active = nil
        end
        if active == nil then return nil end
        return true
    end
    if ctx.strict then return false end   -- dot / unknown: no evaluator, never confirmed
    return nil
end
SpellQueue._GateVerdict = GateVerdict          -- diagnostics (/jac inspect gates)

--- The STRICT reading of a gate list, for leading rather than sinking: true only when every
--- gate is positively confirmed to hold. The blocking reading fails OPEN (unknown does not
--- block), which is right for sinking an entry and wrong for seating one in slot 1.
--- Reached FROM the build path when the gap-filling lead mode is on, so keep it cheap.
local function GatesConfirmed(gates, resCount, resName, resMax, applicator)
    if not gates then return true end
    gateCtx.resCount, gateCtx.resName, gateCtx.resMax = resCount, resName, resMax
    gateCtx.skipResource, gateCtx.strict, gateCtx.pointCap = false, true, nil
    gateCtx.skipRefresh = nil
    gateCtx.auraReads = nil
    gateCtx.stackApplicator = applicator
    for i = 1, #gates do
        if GateVerdict(gates[i], gateCtx) ~= true then return false end
    end
    return true
end

local PROC_CONTEXT_GATES = {
    dot = true, known = true, near = true, prev = true, stealth = true,
    targets = true, totem = true, unconfirmed = true,
}

-- A glow may override priority preferences (resources and stacks), but not a
-- confirmed contextual veto such as target count, target lifetime or exclusion buff.
local function ProcGateBlocks(g, ctx)
    if not g then return false end
    if g.t == "all" then
        for i = 1, #(g.g or {}) do
            if ProcGateBlocks(g.g[i], ctx) then return true end
        end
        return false
    end
    if g.t == "any" then
        if not g.g or #g.g == 0 then return false end
        for i = 1, #g.g do
            if not ProcGateBlocks(g.g[i], ctx) then return false end
        end
        return true
    end
    if g.t == "buff" then
        return g.neg == true and GateVerdict(g, ctx) == false
    end
    if g.t == "debuff" then
        ctx.confirmedAura = true
        local blocked = GateVerdict(g, ctx) == false
        ctx.confirmedAura = nil
        return blocked
    end
    if not PROC_CONTEXT_GATES[g.t] and not g.required then return false end
    if g.t == "targets" then
        local count = BlizzardAPI.GetEngagedEnemyCount and BlizzardAPI.GetEngagedEnemyCount()
        if count == nil or BlizzardAPI.IsSecretValue(count) then return false end
    elseif g.t == "totem" then
        if not (g.slot and BlizzardAPI.IsTotemSlotOccupied) then return false end
        local occupied = BlizzardAPI.IsTotemSlotOccupied(g.slot)
        if occupied == nil or BlizzardAPI.IsSecretValue(occupied) then return false end
    elseif g.t == "dot" then
        if not (BlizzardAPI.IsUnitHealthBelow and UnitExists("target")) or DotFloorExempt() then
            return false
        end
    elseif g.t == "near" and not (SpellDB and SpellDB.IsTargetWithin) then
        return false
    elseif g.t == "prev" and not BlizzardAPI.WasLastCast then
        return false
    elseif g.t == "known" and not (g.id and C_SpellBook.IsSpellKnown) then
        return false
    end
    return GateVerdict(g, ctx) == false
end

--- Every evaluable SimC gate in ONE call. Any single gate whose verdict is false blocks; an
--- unknown one (nil) does not. A gate that needs proof (`required`, totem, in a group, `near`
--- beyond, hit, flee) answers false, not nil, when it cannot be read, and `unconfirmed` always
--- does (GateVerdict).
--- skipResource: an explicit Hold Until dial replaces the imported resource and power
--- conditions for that spell; window/health/stack gates still apply.
--- pointCap: lower "at least N points" gates to this many points, 0 meaning the spell's
--- own minimum cost (see PointGateCap); every other gate, energy included, still applies.
--- Second return: a top-level "at least N points" gate is among what blocks. Only the queue
--- probe's row reads it; it orders nothing.
--- Third return: a confirmed contextual veto that a proc glow must not override.
--- procVeto: evaluate the third return; only an entry showing a proc reads it.
local function SimcGateBlocks(gates, resCount, resName, resMax, skipResource, pointCap, skipRefresh, readCache, applicator, procVeto)
    if not gates then return false, false end
    gateCtx.resCount, gateCtx.resName, gateCtx.resMax = resCount, resName, resMax
    gateCtx.skipResource, gateCtx.strict = skipResource and true or false, false
    gateCtx.pointCap = pointCap
    gateCtx.skipRefresh = skipRefresh
    gateCtx.auraReads = readCache
    gateCtx.stackApplicator = applicator
    local blocked, pointsShort, procBlocked = false, false, false
    for i = 1, #gates do
        local g = gates[i]
        if GateVerdict(g, gateCtx) == false then
            blocked = true
            if g.t == "resource" and not g.deficit and (g.op == ">=" or g.op == ">") then
                pointsShort = true
            end
        end
        if procVeto and ProcGateBlocks(g, gateCtx) then procBlocked = true end
    end
    return blocked, pointsShort, procBlocked
end
SpellQueue._SimcGateBlocks = SimcGateBlocks   -- diagnostics (/jac inspect gates)

-- True if the buff of a NEGATIVE buff gate (!buff[Y], "must NOT have Y") reads as up - the window
-- condition is currently violated, so the entry must not promote. Uses the same window read as the
-- positive side (IsBuffWindowActive): a secret Y counts as up only from other evidence, such as our
-- own cast inside its duration. With none it reads as not active and fails OPEN (no block).
local function SimcNegativeBuffBlocks(gates, readCache)
    if not gates then return false end
    for i = 1, #gates do
        local g = gates[i]
        if g.t == "buff" and g.neg and g.id
           and BlizzardAPI.IsBuffWindowActive and BlizzardAPI.IsBuffWindowActive(g.id, g.dur, readCache) then
            return true
        end
    end
    return false
end

-- True if a DoT gate blocks right now (the DoT will not be started on this target,
-- DotWontStart, or a refresh gate finds it still running): pressing it is wasted, so it
-- trails the other sunk spells.
local dotCtx = { strict = false }
local function DotGateBlocks(gates, readCache)
    if not gates then return false end
    dotCtx.auraReads = readCache
    for i = 1, #gates do
        local g = gates[i]
        if (g.t == "dot" or (g.t == "debuff" and g.refresh))
           and GateVerdict(g, dotCtx) == false then return true end
    end
    return false
end

-- Hoisted rank helper: defining rankOf inside the build allocated a closure every build tick.
-- rankState is the current build's rank context, set by CategorizeAndAssembleRotation and read by
-- rankOf. One table, not file-locals: the build function sits near Lua 5.1's 60-upvalue limit.
local rankState = {}
local function rankOf(spellID, simcRec)
    local r = rankState
    if r.simcMode then
        local ctx = ContextRank(spellID, r.arch, r.range, r.role, r.execute, r.outOfMelee, r.dying)
        local simc = (simcRec and simcRec.rank) or SIMC_UNRANKED
        -- A threat entry with a strong tank signal: just ahead of the list's filler (tank=).
        if r.tankLift and simcRec and simcRec.tank and simcRec.tank < simc then simc = simcRec.tank - 0.5 end
        if simc > SIMC_UNRANKED then simc = SIMC_UNRANKED end
        return ctx * CONTEXT_STRIDE + simc
    elseif r.contextOrder == "ac" then
        -- Context fit first; ties (most of the tail) break on Blizzard's own priority order
        -- rather than the rotation list's, which is sorted by spell id and means nothing.
        local ctx = ContextRank(spellID, r.arch, r.range, r.role, r.execute, r.outOfMelee, r.dying)
        local order = RotationImport and RotationImport.GetBlizzardRank and RotationImport.GetBlizzardRank(spellID)
        return ctx * CONTEXT_STRIDE + (order or SIMC_UNRANKED)
    end
    return 1
end

-- An item has no context profile and no theorycraft rank: the neutral middle, unranked.
-- A flat 1 (the "off" value) sorted it ahead of every spell in the ranked modes.
local function itemRank()
    if rankState.simcMode or rankState.contextOrder == "ac" then return ARCH_UNK * CONTEXT_STRIDE + SIMC_UNRANKED end
    return 1
end

local function PlaceQueueSpell(b, id, insertAt, position)
    local queue = b.recommendedSpells
    if not position then
        position = math.min(b.spellCount + 1, b.maxIcons)
        b.spellCount = position
    end
    for i = position, insertAt + 1, -1 do queue[i] = queue[i - 1] end
    queue[insertAt] = id
end

function SpellQueue._IsTargetSetupOpener(spellID, b)
    if b.inCombat ~= false or not b.sinkCooldowns or b.contextOrder == "off"
       or SpellQueue._rotationIsCustom or not IsLiveAttackableTarget() then return false end
    local policy = SpellDB and SpellDB.GetForeverTargetSetupPolicy
        and SpellDB.GetForeverTargetSetupPolicy(spellID)
    if not policy then return false end
    local preparation = LibStub("JustAC-PrecombatEngine", true)
    return preparation and preparation.GetTargetDebuffState
        and preparation.GetTargetDebuffState(policy.auraIDs) == false
end
--- The same for the queue being built. Wanting proof of position first is an ordering choice, so a
--- custom list, exact order and "Unavailable last" switched off leave such an attack in its place.
function SpellQueue._RearBlock(spellID, b, readCache)
    local blocked, flank = IsRearAttackBlocked(spellID, readCache)
    if flank and (SpellQueue._rotationIsCustom or b.contextOrder == "off" or b.sinkCooldowns == false) then
        return false, false
    end
    return blocked, flank
end

--- A class ability the installed tree's list deliberately keeps out here (Fury's Hamstring) is
--- not an unranked filler (RotationImport.IsLeftOut). Custom lists, exact order and an Always
--- Show pin on either id keep it. The one rule for every stage that walks the pool.
--- A Forever list is closed: a class ability the installed tree names in none of its lists is
--- left out too, so nothing the list never planned for (a form, a self buff, another tree's
--- attack) fills slot 1 while the rotation waits. Kept: the weapon attacks (Attack, Shoot, wand,
--- Throw), weighed by their own stage. Gap closers (Charge, Intercept) are the gap closer
--- feature's (its Forever class lists), not the damage list's.
function SpellQueue._IsLeftOut(displayID, sourceID, b)
    if pinnedAlwaysShow[displayID] or pinnedAlwaysShow[sourceID] or b.contextOrder == "off"
       or SpellQueue._rotationIsCustom or not RotationImport then return false end
    if RotationImport.IsLeftOut(displayID, b.simcCtx) then return true end
    -- An entry its own "known" condition bars (Fireball on the Frost list once Frostbolt is
    -- learned): the spellbook decides that, so it cannot clear during the fight. Left out, not
    -- sunk to the back where it showed as a wait that never ends (level 6 mage captures,
    -- 2026-11-30: Fireball greyed in slots 2 to 4 of every build).
    if RotationImport.IsBarredByKnown and RotationImport.GetEntry then
        local rec = RotationImport.GetEntry(displayID, b.simcCtx)
        if rec and RotationImport.IsBarredByKnown(rec) then return true end
        if rec and rec.reagent and not SpellQueue._ReagentWanted(rec.reagent) then return true end
    end
    -- An attack made from behind (Backstab, Shred) while you are out of stealth and the enemy is
    -- confirmed to be attacking you, or to have no target yet (it turns to you with the first hit):
    -- it faces you, so the attack cannot land, and nothing the client offers can confirm otherwise
    -- (no facing or position read for a unit). Left out, not sunk to the back where it still
    -- showed. Shown again in stealth, and once the enemy turns to someone else (a tank, a pet) or
    -- that cannot be read: then second, as the reason to get behind it (SpellQueue._StageFlank),
    -- until one lands.
    -- "Unavailable last" switched off keeps every entry in source order, this one included.
    if b.sinkCooldowns ~= false then
        local blocked, flank = SpellQueue._RearBlock(displayID, b)
        if blocked and not flank then return true end
    end
    if not RotationImport.IsNamed or displayID == AUTO_ATTACK_SPELL
       or (SpellDB.IsForeverRangedFiller and SpellDB.IsForeverRangedFiller(displayID)) then
        return false
    end
    return not (RotationImport.IsNamed(displayID) or (sourceID and RotationImport.IsNamed(sourceID)))
end


-- Before a pull nothing can push a cast back and its cast time costs no fight time, so any
-- ready hardcast the damage model can price is an opener. An instant costs the same GCD in
-- or out of combat and gains nothing here; it keeps its list rank.
-- An entry marked petPull (a warlock's Banes) starts slowly and leaves the threat to the pet:
-- fighting alone with a pet out, it opens instead (SpellQueue._KeepOneOpener).
function SpellQueue._IsForeverOpener(spellID, simcRec, b)
    if not (b.inCombat == false or b.betweenPulls == true or b.pullByOther == true) or b.contextOrder ~= "simc" or SpellQueue._rotationIsCustom
       or not simcRec or not BlizzardAPI.IsForever() then return false end
    if simcRec.petPull then return SpellQueue._PetPulls() end
    if not (RotationImport.GetDirectDamageEstimate and RotationImport.GetDirectDamageEstimate(spellID)) then
        return false
    end
    -- An instant damage over time is priced for measured damage only (its data says instant).
    if BlizzardAPI.IsMeasureOnlyEstimate and BlizzardAPI.IsMeasureOnlyEstimate(spellID) then return false end
    if not BlizzardAPI.GetCachedSpellInfo then return false end
    local ok, info = pcall(BlizzardAPI.GetCachedSpellInfo, spellID)
    if not ok or type(info) ~= "table" then return false end
    local castTime = info.castTime
    if BlizzardAPI.IsSecretValue(castTime) or type(castTime) ~= "number" or castTime <= 0 then return false end
    if not UnitExists("target") then return true end
    return IsLiveAttackableTarget()
end

-- Requirements that only shorten a cast (castOnly) mean nothing before the pull. An `any` that
-- holds one (Maelstrom Weapon's stacks, or the instant cast they make) is that same requirement.
local function CastOnlyGate(g)
    if g.castOnly then return true end
    if g.t ~= "any" or not g.g then return false end
    for i = 1, #g.g do
        if g.g[i].castOnly then return true end
    end
    return false
end

local openerGates = {}
function SpellQueue._OpenerGates(gates)
    wipe(openerGates)
    local n = 0
    for i = 1, #gates do
        if not CastOnlyGate(gates[i]) then n = n + 1; openerGates[n] = gates[i] end
    end
    if n == #gates then return gates end
    if n == 0 then return nil end
    return openerGates
end

-- Nothing can push a cast back before the pull and its cast time is free, so the spell
-- with the biggest estimated whole damage (hit plus any damage over time) opens.
-- One unknown estimate keeps list order: an unpriced spell is never assumed smaller.
-- An ally already fighting an ordinary target changes both halves: cast time is fight time, and
-- most ticks land on a corpse. The damage that lands early, per second of cast, then opens
-- (2026-12-27 simulation at 30 to 60, fights of 4 and 9 seconds: Arcane Blast over Fireball
-- does 92 to 137% and 4 to 27% more damage).
local ALLY_FIGHT_SECONDS = 5   -- the middle of the recorded short group kills
local pullSlots, pullHits = {}, {}
SpellQueue._pullBase = {}   -- each pull candidate's own list rank, before the opener boost
function SpellQueue._OrderPullsByHit(b, count)
    if not BlizzardAPI.GetDirectSpellHit then return nil end
    local begun = SpellQueue._AllyFightBegun ~= nil and SpellQueue._AllyFightBegun(b)
    local best, bestHit = nil, nil
    for k = 1, count do
        local id = normalSpells[pullSlots[k]]
        local hit
        if begun then
            local cast = BlizzardAPI.GetCastSeconds(id)
            hit = cast and BlizzardAPI.GetSpellDamageWithin(id, ALLY_FIGHT_SECONDS)
            if hit then hit = hit / math.max(cast, UNHASTED_GCD_SECONDS) end
        else
            hit = BlizzardAPI.GetDirectSpellHit(id, nil, true)
        end
        if not hit then return nil end
        pullHits[k] = hit
        if not bestHit or hit > bestHit then best, bestHit = k, hit end
    end
    for k = 1, count do
        local slot = pullSlots[k]
        normalRank[slot] = normalRank[slot] - pullHits[k] / (bestHit + 1)
    end
    return best
end

-- Only one cast opens the pull. The other candidates go back to their own list rank, so slot 2
-- names what follows the opener once the fight starts: before, every hardcast kept the boost and
-- Smite showed second behind a Mind Blast opener, then Shadow Word: Pain (first on the list,
-- an instant, never an opener) jumped to slot 1 the moment combat began (2026-11-22 capture).
-- The opener is the strongest by hit, or with a hit unknown the best-ranked by the list. One
-- marked petPull is a candidate only where it should open, so it goes before both: the list's first
-- of them, in front even where it is a self buff with no pull cue of its own (Amplify Curse).
function SpellQueue._KeepOneOpener(b, count)
    local base = SpellQueue._pullBase
    local opener, listRank
    for k = 1, count do
        local rec = RotationImport.GetEntry(normalSpells[pullSlots[k]], b.simcCtx)
        if rec and rec.petPull and (not opener or rec.rank < listRank) then opener, listRank = k, rec.rank end
    end
    if opener then
        local slot = pullSlots[opener]
        normalRank[slot] = -LEAD_BARRED_PENALTY - 1
        SpellQueue._placedRank[normalSpells[slot]] = normalRank[slot]
    elseif count > 1 then
        opener = SpellQueue._OrderPullsByHit(b, count)
    end
    if not opener then
        opener = 1
        for k = 2, count do
            if base[k] < base[opener] then opener = k end
        end
    end
    for k = 1, count do
        if k ~= opener then
            local slot = pullSlots[k]
            normalRank[slot] = base[k]
            SpellQueue._placedRank[normalSpells[slot]] = base[k]   -- the key it now sorts with
        end
    end
    b.pullOpenerID = normalSpells[pullSlots[opener]]
end

-- Before the pull a ready attack is moved ahead of the list as the cue to engage. A melee attack
-- still out of reach can only be pressed after the walk in, so it does not pass a long self-buff
-- that is missing, pressable now and ranked above it by the list (Holy Strike before Seal of
-- Righteousness): it goes back to its own list rank. Cues that start the fight from here, and a
-- cue with no such buff to press, keep the front.
SpellQueue._reachCues = {}   -- displayID -> list rank of each out-of-reach melee cue this build
function SpellQueue._BuffBeforeReach(b, count)
    local cues = SpellQueue._reachCues
    if next(cues) == nil then return end
    local buffRank
    for i = 1, count do
        local id = normalSpells[i]
        local rec = not cues[id] and RotationImport and RotationImport.GetEntry
            and RotationImport.GetEntry(id, b.simcCtx)
        if rec and rec.gates and normalRank[i] >= 0 and (not buffRank or normalRank[i] < buffRank) then
            for _, g in ipairs(rec.gates) do
                if Upkeep.IsUpkeepGate(g) then
                    buffRank = normalRank[i]
                    break
                end
            end
        end
    end
    if not buffRank then return end
    for i = 1, count do
        local listRank = cues[normalSpells[i]]
        if listRank and listRank > buffRank then
            normalRank[i] = listRank
            SpellQueue._placedRank[normalSpells[i]] = listRank
        end
    end
end

-- A fight long or dangerous enough for a long cooldown or a slow payoff: a pack, a boss, an
-- elite or a regular target three or more levels above. Long cooldowns are also the player's
-- safety margin: one spent to shorten an ordinary kill is missing on the pull that needs it.
-- Release only on positive encounter evidence: zero engaged enemies at a pull
-- boundary is not proof of a single-target fight. targetOnly: the TARGET must last (a slow
-- payoff on it alone: Bane of Doom, an armor reduction), so a pack of trash does not count.
-- ignoreAge: time already spent on the target is no evidence (damage still a minute away).
-- The answer also feeds the damage over time holds (shortGroupFight and fastSoloFight, set in
-- _StageContext and applied by DotWontStart). Do not hold those spells on relative level beyond
-- that: withholding a DoT that is a build's primary damage would violate the damage-only queue.
local function IsWorthwhileFight(b, targetOnly, ignoreAge)
    if not targetOnly and b.inCombat and not BlizzardAPI.IsSecretValue(b.ctxEnemies)
       and type(b.ctxEnemies) == "number" and b.ctxEnemies >= 2 then return true end
    -- A target that has already taken this long is not a quick trash kill.
    if not ignoreAge and b.inCombat and targetFightStartedAt and type(b.now) == "number"
       and b.now - targetFightStartedAt >= LONG_FIGHT_SECONDS then return true end
    if IsLiveAttackableTarget() then
        local ok, boss = pcall(BlizzardAPI.IsTargetBoss)
        if ok and not BlizzardAPI.IsSecretValue(boss) and boss == true then return true end
        local classOk, classification = pcall(UnitClassification, "target")
        if classOk and not BlizzardAPI.IsSecretValue(classification)
           and (classification == "elite" or classification == "rareelite"
               or classification == "worldboss") then return true end
        if BlizzardAPI.GetTargetLevelDelta then
            -- A regular target this far above the player is a long, dangerous fight for
            -- anything: long cooldowns are kept for it, so they are released on it.
            local HIGHER_LEVEL_FIGHT = 3
            -- A slow payoff on the target alone asks less: any higher level will outlast it.
            local need = HIGHER_LEVEL_FIGHT
            if targetOnly then need = 1 end
            local levelDelta = BlizzardAPI.GetTargetLevelDelta()
            if type(levelDelta) == "number" and levelDelta >= need then return true end
        end
    end
    return false
end

--- Is the target an elite the player fights alone? Every unknown answers false.
local function IsEliteFoughtAlone()
    if BlizzardAPI.IsGrouped() ~= false or not IsLiveAttackableTarget() then return false end
    local ok, classification = pcall(UnitClassification, "target")
    return ok and not BlizzardAPI.IsSecretValue(classification)
        and (classification == "elite" or classification == "rareelite" or classification == "worldboss")
end

--- Should the pet take the target's attention first: one fought alone, with a live pet out? On
--- ordinary enemies too, by the player's choice (2027-01-02): a calmer pull over the free cast.
--- With no target yet it names the next pull's opener, as a hardcast does.
function SpellQueue._PetPulls()
    if BlizzardAPI.IsGrouped() ~= false or (UnitExists("target") and not IsLiveAttackableTarget())
       or not BlizzardAPI.HasActionablePet() then return false end
    local ok, dead = pcall(UnitIsDead, "pet")
    return ok and not BlizzardAPI.IsSecretValue(dead) and dead == false
end

--- Is an entry whose kill pays an item (Drain Soul: a Soul Shard) worth offering? Only while fewer
--- than its number are carried, and on an enemy that pays: a boss at low health still has a long
--- fight left, and a trivial enemy or one tagged by someone else gives nothing. An unreadable
--- trivial or tagged state counts as paying: a wrong guess costs one short channel.
function SpellQueue._ReagentWanted(reagent)
    if SpellDB.CarriedCount(reagent.id) >= reagent.n or BlizzardAPI.IsTargetBoss() then return false end
    local okTrivial, trivial = pcall(UnitIsTrivial, "target")
    if okTrivial and not BlizzardAPI.IsSecretValue(trivial) and trivial == true then return false end
    local okTap, denied = pcall(UnitIsTapDenied, "target")
    return not (okTap and not BlizzardAPI.IsSecretValue(denied) and denied == true)
end

--- "Prioritize Your Own Targets" (option): how low value is a target that is not attacking you?
---   "others"   - tagged by someone outside your group (UnitIsTapDenied): no credit, so long
---                cooldowns, burst and damage over time wait;
---   "untagged" - nobody is fighting it yet: long cooldowns and burst wait, but openers (a damage
---                over time spell, a pull nuke) stay free - they are how you tag it.
--- false otherwise. Every unknown read answers false (nothing held), and a charge in flight
--- makes it yours (the look-ahead).
function SpellQueue._IsLowValueTarget(b)
    if b.landingMelee or not IsLiveAttackableTarget() then return false end
    local onMe = BlizzardAPI.SafeUnitIsUnit and BlizzardAPI.SafeUnitIsUnit("targettarget", "player")
    if onMe ~= false then return false end
    local okTap, denied = pcall(UnitIsTapDenied, "target")
    if not okTap or BlizzardAPI.IsSecretValue(denied) or type(denied) ~= "boolean" then return false end
    if denied then return "others" end
    local okFight, fighting = pcall(UnitAffectingCombat, "target")
    if not okFight or BlizzardAPI.IsSecretValue(fighting) or type(fighting) ~= "boolean" then return false end
    if fighting then return false end
    return "untagged"
end

-- Reserve multi-minute self-buffs, and damage that lands only after a long delay (Bane of
-- Doom), for worthwhile fights, not a ready-only fallback. A low-value target (the option
-- above) is never worthwhile.
local function HoldAutomaticBurst(spellID, b)
    if not b.sinkCooldowns or b.contextOrder == "off"
       or SpellQueue._rotationIsCustom or BlizzardAPI.HasGamePick() then return false end
    local spec = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local explicit = spec and b.profile and b.profile.burstTriggers and b.profile.burstTriggers[spec]
    if explicit then
        for _, id in ipairs(explicit) do
            if id == spellID or (BlizzardAPI.GetDisplaySpellID and BlizzardAPI.GetDisplaySpellID(id) == spellID) then
                return false
            end
        end
    end
    -- Anything that pays out after the cast is mostly lost on a confirmed dying last enemy, in
    -- every tree: a resource that keeps arriving (Bloodrage) or a slow payoff (Sunder Armor).
    if b.ctxDying == true and SpellDB
       and ((SpellDB.GainsOverTime and SpellDB.GainsOverTime(spellID))
            or (SpellDB.IsDelayedPayoff and SpellDB.IsDelayedPayoff(spellID))) then
        return true
    end
    -- Area damage that comes only over time (Consecration) needs the last enemy to outlive
    -- it: the line a damage over time spell on the target needs. Its mana is then spent on a
    -- corpse (2026-11-24 simulation: 15-20% less mana per fight for 2-3% longer kills).
    if SpellDB and SpellDB.IsAreaDot and SpellDB.IsAreaDot(spellID)
       and BlizzardAPI.IsFightEnding(b.ctxEnemies, DOT_MIN_TARGET_PCT) == true then
        return true
    end
    if SpellDB and SpellDB.IsDelayedPayoff and SpellDB.IsDelayedPayoff(spellID) then
        if SpellQueue._lowValueTarget then return true end
        -- A threat-building armor reduction (Sunder Armor) is useful at once to a tank in a group,
        -- and to a tree whose physical hits repay it at once (Arms), so those do not hold it for
        -- the long-fight threshold. Any other tree does, and so does a tank alone: with nobody
        -- else to take the enemy, the threat buys nothing, and as damage one application costs
        -- a global cooldown and rage it does not pay back on an ordinary target. In a short group
        -- fight Arms holds it too: the target dies first (2026-12-27 simulation at 40 and 60: 21 to
        -- 23% more damage in 4 seconds without it, 3 to 5% in 9).
        if SpellDB.GetThreatRole and SpellDB.GetThreatRole(spellID) == "boost" then
            local tree = RotationImport and RotationImport.GetForeverTree and RotationImport.GetForeverTree()
            local groupedTank = BlizzardAPI.IsGrouped and BlizzardAPI.IsGrouped() == true
                and SpellDB.IsPlayerTank and SpellDB.IsPlayerTank()
            if groupedTank or (not SpellQueue._shortGroupTarget
                               and SpellDB.IsEarlyArmorTree and SpellDB.IsEarlyArmorTree(spec, tree)) then
                return false
            end
        end
        local lasting = b.ctxTargetWorthwhile
        -- Damage that lands a minute from now (Bane of Doom) needs a target that will outlast
        -- it: a boss, or an elite fought alone. A regular target one to three levels above died
        -- in 30 to 34 s and an elite in a group in 17 s, where Doom did nothing and kept Bane of
        -- Agony off (2026-12-08 simulation at 60: 10 to 21% faster kills without it; a solo
        -- elite 4% and a dungeon boss 5% slower). How long the target has lasted says nothing.
        if SpellDB.IsTargetDot and SpellDB.IsTargetDot(spellID) then
            lasting = false
            if IsLiveAttackableTarget() then
                local ok, boss = pcall(BlizzardAPI.IsTargetBoss)
                if ok and not BlizzardAPI.IsSecretValue(boss) and boss == true then
                    lasting = true
                else
                    lasting = IsEliteFoughtAlone()
                end
            end
        elseif lasting == nil then
            lasting = IsWorthwhileFight(b, true)
        end
        return not lasting
    end
    if not (SpellDB and SpellDB.IsPureSelfAura and BlizzardAPI.PeekBaseCooldownSeconds) then return false end
    local auraOk, selfBuff = pcall(SpellDB.IsPureSelfAura, spellID)
    -- An unreadable answer is no evidence either way. A pure buff on the pet (Bestial Wrath)
    -- or on an ally and the player both (Power Infusion) is held like one on the player.
    if not auraOk or BlizzardAPI.IsSecretValue(selfBuff) then return false end
    if selfBuff ~= true and not (SpellDB.IsPurePetAura and SpellDB.IsPurePetAura(spellID) == true) then
        return false
    end
    local cooldownOk, seconds = pcall(BlizzardAPI.PeekBaseCooldownSeconds, spellID)
    if not cooldownOk or BlizzardAPI.IsSecretValue(seconds)
       or type(seconds) ~= "number" or seconds < 120 then return false end
    if SpellQueue._lowValueTarget then return true end
    -- A long cooldown is also the safety margin for the next dangerous pull. Time already spent
    -- on an ordinary target does not make it one: spent late in that kill, it is missing after.
    local dangerous = b.ctxCooldownFight
    if dangerous == nil then dangerous = IsWorthwhileFight(b, false, true) end
    return not dangerous
end
SpellQueue._HoldAutomaticBurst = HoldAutomaticBurst

local categorizedAuraReads = { dots = {}, buffs = {}, tracked = {} }
local DOT_UNKNOWN = {}
-- Reads remain lazy so earlier sink reasons/procs skip unnecessary aura queries.
function categorizedAuraReads.DotActive(spellID)
    if not DotTracker then return nil end
    local readCache = categorizedAuraReads
    local reads = readCache.dots
    local value = reads[spellID]
    if value ~= nil then
        if value == DOT_UNKNOWN then return nil end
        return value
    end
    value = DotTracker.IsDotActiveOnCurrentTarget(spellID, readCache)
    if value == nil then
        reads[spellID] = DOT_UNKNOWN
    else
        reads[spellID] = value
    end
    return value
end

SpellQueue._weaponFillers = { ids = {}, ranks = {}, dps = {} }
SpellQueue._nearMeleeState = {}

function SpellQueue.ResetNearMeleeHint()
    wipe(SpellQueue._nearMeleeState)
end

-- spellID -> {powerType, cost} of its continuous cost (rage, energy, mana), or false. Static per
-- build; wiped with the spender cache on SPELLS_CHANGED.
SpellQueue._continuousCost = {}
--- A spell's continuous resource cost: Enum.PowerType and amount, or nil (no such cost, or an
--- unreadable one). Point costs (combo points, Holy Power) are not continuous.
function SpellQueue._ContinuousCost(spellID)
    local cached = SpellQueue._continuousCost[spellID]
    if cached == nil then
        cached = false
        local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
        if ok and type(costs) == "table" and not BlizzardAPI.IsSecretValue(costs) then
            for i = 1, #costs do
                local c = costs[i]
                if type(c) == "table" and not BlizzardAPI.IsSecretValue(c.type)
                   and not BlizzardAPI.IsSecretValue(c.cost) and type(c.type) == "number"
                   and type(c.cost) == "number" and c.cost > 0
                   and not (DISCRETE_POWER and DISCRETE_POWER[c.type]) then
                    cached = { c.type, c.cost }
                    break
                end
            end
        end
        SpellQueue._continuousCost[spellID] = cached
    end
    if not cached then return nil end
    return cached[1], cached[2]
end

-- Energy refill per second: the game's own rate while it reads plain, else the last plain
-- reading (out of combat; the rate is a stat, secret while stats are restricted). nil until
-- one plain reading. Energy only: rage income (swings, hits taken) is unknowable without
-- reading the secret amount back out of thresholds, and mana regen over one GCD is too small
-- to move a decision. The one known rage gain is a gap closer's, due on landing
-- (SpellQueue._PendingGain).
SpellQueue._incomeRate = {}
local ENERGY_POWER = 3   -- Enum.PowerType.Energy
function SpellQueue._IncomePerSecond(powerType)
    if powerType ~= ENERGY_POWER or not GetPowerRegenForPowerType then return nil end
    local ok, rate = pcall(GetPowerRegenForPowerType, powerType)
    if ok and not BlizzardAPI.IsSecretValue(rate) and type(rate) == "number" and rate > 0
       and rate < math.huge then
        SpellQueue._incomeRate[powerType] = rate
    end
    return SpellQueue._incomeRate[powerType]
end

--- Will this spell be affordable within `seconds`? One decision-shaped threshold (the scope
--- rule in SECRET_VALUE_THRESHOLD_GATES.md): power at or above its cost minus what is due in
--- that time (the refill, plus a gap closer's gain on landing), rounded up to the next 5% step
--- so the answer never claims too early. true / false, or nil when the cost, what is due or the
--- threshold cannot be read.
function SpellQueue._AffordableWithin(spellID, seconds, spentFirst)
    local powerType, cost = SpellQueue._ContinuousCost(spellID)
    if not (powerType and seconds) or not BlizzardAPI.IsUnitPowerBelow then return nil end
    -- Another press on the same power paid first (`spentFirst`): both costs together. Then only
    -- what is known to be due counts (rage income is unknowable, so none): the question is
    -- whether paying that press now could leave the other one short.
    if spentFirst then cost = cost + spentFirst end
    local rate = SpellQueue._IncomePerSecond(powerType)
    local gain = SpellQueue._PendingGain and SpellQueue._PendingGain(powerType, GetTime())
    if not (rate or gain or spentFirst) then return nil end
    local okMax, max = pcall(UnitPowerMax, "player", powerType)
    if not okMax or BlizzardAPI.IsSecretValue(max) or type(max) ~= "number" or max <= 0 then return nil end
    local pct = 100 * (cost - (rate or 0) * seconds - (gain or 0)) / max
    if pct <= 0 then return true end
    if pct > 100 then return false end
    local below = BlizzardAPI.IsUnitPowerBelow("player", math.ceil(pct / 5) * 5, powerType)
    if below == nil then return nil end
    return not below
end

-- displayID -> rank of each resource wait this build (sunkSet value "resource").
SpellQueue._waitRank = {}
-- displayID -> rank of each wait held only by its cooldown this build.
SpellQueue._cooldownRank = {}
-- displayID -> the rank each normal-bucket entry was sorted with this build (the slot 2
-- forecast compares a cooldown wait against it on the same scale).
SpellQueue._placedRank = {}
SpellQueue._procRank = {}   -- the same for a proc, read by _StageFlank alone
-- A spender coming off cooldown within this many GCDs reserves its cost (the guides' "pool rage
-- as Mortal Strike comes off cooldown", Thunder Clap in a pack). A module field, not a local:
-- this chunk sits near Lua 5.1's 200-local cap.
SpellQueue._RESERVE_GCDS = 2
SpellQueue._reserveID = {}   -- scratch for _HoldForPriority, overwritten per power each build
SpellQueue._holdBest = {}    -- scratch: power -> best (lowest) rank among its resource waits
SpellQueue._holdSoon = {}    -- scratch: power -> rank of the best spender coming off cooldown

--- A priority list means what it says on a shared resource too: a lower-priority spender does
--- not take the resource a higher-priority one needs. Thunder Clap (20 rage) above Heroic
--- Strike (15) on three targets: rage arrives in chunks, so the cheaper press became
--- affordable first every time and the better one never got its rage. A normal entry whose
--- continuous cost shares a power with a higher-ranked spender joins the waits instead when
--- that spender is
---   * a resource wait (ready, conditions met, short only of its cost): always, or
---   * coming off cooldown within _RESERVE_GCDS GCDs: only when both cannot be paid (unknown
---     never holds).
--- Entries with no such cost (Attack, a point spender, a free cooldown) are untouched.
--- @return normalCount, cooldownCount
function SpellQueue._HoldForPriority(normal, ranks, normalCount, waits, waitCount, sunk, tiers)
    local waitRank, cooldownRank = SpellQueue._waitRank, SpellQueue._cooldownRank
    local best, soonRank = SpellQueue._holdBest, SpellQueue._holdSoon
    wipe(best)
    wipe(soonRank)
    local anyHold = false   -- either table has an entry
    local soonID = SpellQueue._reserveID   -- power -> that spender
    local window      -- the reserve horizon, read once a spender off cooldown asks for it
    for i = 1, waitCount do
        local id = waits[i]
        if (tiers[id] or 1) == 1 and sunk[id] == "resource" and waitRank[id] then
            local power = SpellQueue._ContinuousCost(id)
            if power then
                anyHold = true
                if not best[power] or waitRank[id] < best[power] then best[power] = waitRank[id] end
            end
        -- With a game pick (Retail) the game times its own pooling; the reserve is for lists alone.
        elseif (tiers[id] or 1) == 1 and cooldownRank[id] and BlizzardAPI.CooldownEndsWithin
               and not BlizzardAPI.HasGamePick() then
            window = window or SpellQueue._RESERVE_GCDS * SpellQueue._OneGCD()
            local power = SpellQueue._ContinuousCost(id)
            if power and BlizzardAPI.CooldownEndsWithin(id, window) == true then
                anyHold = true
                if not soonRank[power] or cooldownRank[id] < soonRank[power] then
                    soonRank[power], soonID[power] = cooldownRank[id], id
                end
            end
        end
    end
    if not anyHold then return normalCount, waitCount end
    local kept = 0
    for i = 1, normalCount do
        local id, rank = normal[i], ranks[i]
        local power, cost = SpellQueue._ContinuousCost(id)
        local held = power and best[power] and rank > best[power]
        -- Held for a spender coming off cooldown only when both cannot be paid.
        if not held and power and soonRank[power] and rank > soonRank[power] then
            held = SpellQueue._AffordableWithin(soonID[power], window, cost) == false
        end
        if held then
            waitCount = waitCount + 1
            waits[waitCount] = id
            sunk[id], waitRank[id], tiers[id] = "resource", rank, nil
        else
            kept = kept + 1
            normal[kept], ranks[kept] = id, rank
        end
    end
    return kept, waitCount
end

--- While everything waits, slot 1 should name the lead that comes next. Waits on one pool
--- refill together, and with the hold above a lower-priority spender never takes what a higher
--- one waits on, so the next press on a power is its highest-priority wait: resource waits on
--- the same power reorder by rank among the places they hold. Waits whose order in time is
--- unknown (cooldowns, other powers, unreadable costs) keep their place. A stable insertion
--- sort over a handful of entries.
function SpellQueue._OrderResourceWaits(spells, count, tiers, sunk)
    local waitRank = SpellQueue._waitRank
    for i = 2, count do
        local id = spells[i]
        if (tiers[id] or 1) == 1 and sunk[id] == "resource" and waitRank[id] then
            local power = SpellQueue._ContinuousCost(id)
            if power then
                local j = i
                for k = i - 1, 1, -1 do
                    local other = spells[k]
                    if (tiers[other] or 1) == 1 and sunk[other] == "resource" then
                        local otherPower = SpellQueue._ContinuousCost(other)
                        local otherRank = waitRank[other]
                        if otherPower ~= power or not otherRank or otherRank <= waitRank[id] then break end
                        j = k
                    end
                end
                if j < i then
                    -- Shift the resource waits between j and i one place down; other waits stay.
                    local carry = id
                    for k = j, i do
                        local here = spells[k]
                        if k == i or ((tiers[here] or 1) == 1 and sunk[here] == "resource") then
                            spells[k], carry = carry, here
                        end
                    end
                end
            end
        end
    end
end

--- Categorize rotation spells into procced/normal/cooldown buckets and assemble
--- in priority order: proc > normal > on-cooldown. Within the proc and normal buckets,
--- entries are ordered by ContextRank (profile-distance to the AC pick) so the ability
--- closest to what Assisted Combat is recommending surfaces first; SimC mode refines that
--- ordering with the theorycraft rank as a tiebreaker within each fit. With no context
--- archetype (ctxArch nil) the distance is uniform and reorders nothing.
local function CategorizeAndAssembleRotation(rotationList, b)
    local readCache = categorizedAuraReads
    wipe(readCache.dots)
    wipe(readCache.buffs)
    wipe(readCache.tracked)
    b.auraReads = readCache
    b.pullOpenerID = nil
    b.targetSetupID = nil
    b.automaticBurstHeld = false
    b.droppedToggle, b.toggleLeadWait, b.toggleLeadNext, b.queuedSwingID = nil, nil, nil, nil
    b.droppedToggleID = nil
    -- A next-swing attack already waiting for the coming swing (Cleave queued): known before the
    -- walk, so the walk can hold every other next-swing attack back. Pressing one would only
    -- swap it for the queued one (net damage, FOREVER_DPS_PRINCIPLES.md).
    if BlizzardAPI.IsForever() and SpellDB and SpellDB.NEXT_SWING_SPELLS then
        for _, source in ipairs(rotationList) do
            local id = type(source) == "number" and source > 0 and BlizzardAPI.GetDisplaySpellID(source)
            if id and SpellDB.NEXT_SWING_SPELLS[id] and BlizzardAPI.RunningAutoSwing(id) == 0 then
                b.queuedSwingID = id
                break
            end
        end
    end
    local profile, blacklist = b.profile, b.blacklist
    local addedSpellIDs, recommendedSpells = b.addedSpellIDs, b.recommendedSpells
    local spellCount, maxIcons = b.spellCount, b.maxIcons
    local bypassProcs = b.effectiveBypassProcs
    local ctxArch, ctxRange, ctxRole = b.ctxArch, b.ctxRange, b.ctxRole
    local ctxExecute, ctxOutOfMelee, ctxDying = b.ctxExecute, b.ctxOutOfMelee, b.ctxDying
    local ctxPointCap = b.ctxPointCap
    local contextOrder, sinkCooldowns = b.contextOrder, b.sinkCooldowns
    local simcCtx, pickWindows = b.simcCtx, b.pickWindows
    NoteManaStarved(rotationList)
    wipe(proccedSpells)
    wipe(normalSpells)
    wipe(SpellQueue._reachCues)
    wipe(proccedRank)
    wipe(normalRank)
    holdPtsFresh = false   -- fresh class-resource read for this build's holds
    local proccedCount, normalCount, cooldownCount = 0, 0, 0
    local pullCount = 0
    -- rankOf: "off" = neutral (source order); "ac" = ContextRank (profile-distance to the AC
    -- pick), ties on Blizzard's own priority order; "simc" = that SAME context distance REFINED
    -- by SimC's theorycraft priority.
    -- AC owns the AC slot and, able to read the state we can't, carries the real
    -- context - so even in SimC mode we rank primarily by how well an ability COMPLEMENTS that
    -- pick (ContextRank), using the SimC rank only to break ties among equally-fitting abilities.
    -- Encoding ctx*CONTEXT_STRIDE + simc makes context dominate: a better fit outranks a higher
    -- SimC rank, and a spell the SimC list omits still sorts by context (no longer dumped to the
    -- back). e.g. fits-pick + SimC #3 -> 3; fits-pick but unlisted -> 999; one step off (geometry
    -- or role) + SimC #1 -> 1001. With no game pick (Forever) ContextRank is uniform apart from
    -- its execute, dying-target and out-of-melee answers, so the list's own rank decides.
    -- The SimC entry is pre-fetched per spell and passed in to avoid a second lookup.
    local simcMode = (contextOrder == "simc")
    -- One discrete-resource read serves imported gates, minimum casting costs and point
    -- holds. Unknown stays unknown; usability and source priority remain the fallback.
    local resCount, resName, resMax
    if (simcMode or (sinkCooldowns and contextOrder ~= "off")) and BlizzardAPI.GetClassResourcePoints then
        local c, m, r = BlizzardAPI.GetClassResourcePoints()
        resCount, resName, resMax = c, r, m   -- max feeds the `.deficit` gates
        holdPtsCur, holdPtsMax, holdPtsFresh = c, m, true
    end
    -- Before the weapon comparison, which prices casts by the arrival this follows.
    if SpellQueue._TrackApproach then SpellQueue._TrackApproach(b) end
    if SpellQueue._NoteListCasts then SpellQueue._NoteListCasts(rotationList) end
    SpellQueue._PrepareWeaponFillers(rotationList, b)
    SpellQueue._UpdateNearMeleeHint(b)
    -- Primary resource capped (engine full-power pulse, plain - validated in combat
    -- 2026-07-24): promote ready, affordable spenders so regen stops going to waste.
    -- Read once per build; false for power types without a full-power animation.
    -- Ranked modes only: with Context ordering OFF the list is the user's, and only
    -- Blizzard's own proc overlay may jump it. The charge-cap and power-cap promotions
    -- are ranking heuristics, not procs - a full-charge Death and Decay seated ahead
    -- of a fixed custom list read as "the order is broken".
    local heuristicPromos = contextOrder ~= "off"
    local powerCapped = heuristicPromos and BlizzardAPI.IsPrimaryPowerCapped and BlizzardAPI.IsPrimaryPowerCapped()
    -- Arm the hoisted rankOf for this build (see its definition above).
    rankState.simcMode, rankState.contextOrder = simcMode, contextOrder
    rankState.tankLift = simcMode and not SpellQueue._rotationIsCustom and SpellDB ~= nil
        and SpellDB.HasStrongTankSignal ~= nil and SpellDB.HasStrongTankSignal() == true
    -- See leadBarred below. SimC ordering only: "delegated" is a property of that data.
    local leadsMode = (b.leadMode == "mylist") and simcMode
    local pickID = leadsMode and b.primarySpellID or nil
    local pickDisplay = pickID and (BlizzardAPI.GetDisplaySpellID(pickID) or pickID) or nil
    local anyTimeable = false   -- leads mode: did anything the addon can time make the front?
    rankState.arch, rankState.range, rankState.role, rankState.execute, rankState.outOfMelee, rankState.dying =
        ctxArch, ctxRange, ctxRole, ctxExecute, ctxOutOfMelee, ctxDying

    for i = 1, #rotationList do
        local spellID = rotationList[i]
        if spellID and not addedSpellIDs[spellID] then
            if spellID < 0 then
                -- Item entry (negative ID): use item-specific APIs.
                -- Items are only present via Custom Queue - skip spell filters.
                local itemID = -spellID
                addedSpellIDs[spellID] = true
                local _, hasItem, onCooldown = BlizzardAPI.CheckDefensiveItemState(itemID)
                if hasItem then
                    if onCooldown and sinkCooldowns then
                        cooldownCount = cooldownCount + 1
                        cooldownSpells[cooldownCount] = spellID
                        sunkSet[spellID] = true
                    else
                        normalCount = normalCount + 1
                        normalSpells[normalCount] = spellID
                        -- Nothing the addon can time, so it never leads in leads mode.
                        normalRank[normalCount] = itemRank() + (leadsMode and LEAD_BARRED_PENALTY or 0)
                    end
                end
            elseif formEntryBase[spellID]
                   and BlizzardAPI.GetDisplaySpellID(formEntryBase[spellID]) ~= spellID then
                -- A form entry whose button is not showing that form right now: inactive.
                -- Nothing is claimed, so the plain entry for the button still gets its turn.
            elseif not SpellQueue.IsSpellBlacklisted(spellID, blacklist) then
                local displayID = ClaimSpellID(spellID, addedSpellIDs)
                local formBase = formEntryBase[spellID]
                -- A live form entry owns the button: the plain entry lower down is the same
                -- press and must not appear twice.
                if displayID and formBase then addedSpellIDs[formBase] = true end
                local alwaysShow = pinnedAlwaysShow[spellID]
                if displayID and not SpellQueue._IsLeftOut(displayID, spellID, b)
                   and (PassesRotationFilters(displayID, profile, formBase or spellID)
                        or (alwaysShow and BlizzardAPI.IsSpellAvailable(displayID))) then
                    -- The proc overlay is Blizzard's NeverSecret "press this now" signal,
                    -- but it lingers on a spell consumed into its own cooldown (an execute
                    -- proc like Shadow Word: Death glows on, then cools down after the cast).
                    -- A proc you can't act on yet must not hold a front slot - gate the proc
                    -- bucket on readiness so it sinks with the other cooldowns (still glowing)
                    -- until usable again. This does NOT undo mid-combat reset detection: for a
                    -- flat cooldown IsSpellReady reads the authoritative isActive, so a real
                    -- proc-driven CD *reset* reports ready and keeps its proc slot. Charge
                    -- refunds too: isActive is false the moment any charge is banked.
                    -- SpellQueue._ReadyByNextPress, inlined: test harnesses load this function
                    -- on its own. One difference: an unreadable cooldown stays ready here
                    -- (IsSpellReady fails open), where that function answers nil.
                    local ready = BlizzardAPI.IsSpellReady(displayID)
                    if ready == false and not BlizzardAPI.HasGamePick() and BlizzardAPI.CooldownEndsWithin
                       and SpellQueue._CooldownEndsByNextPress(displayID, b.now) == true then
                        ready = true
                    end
                    -- "Hold Until" dial (charged / points / percent): treat a held ability
                    -- exactly like one that isn't ready - sink it, never drop it. It keeps
                    -- its place in the queue rather than being filtered out, though like
                    -- anything in the cooldown tail it can fall past maxIcons and off screen.
                    -- Gated on sinkCooldowns so the whole feature is genuinely inert when
                    -- "Unavailable last" is off, which is what the option's tooltip promises -
                    -- otherwise it would still strip proc promotion below and quietly reorder.
                    local held = sinkCooldowns and HeldByUserHold(spellID, displayID, ready)
                    -- The button's CURRENT form first: a contextual override with its own SimC
                    -- line (Voidblade showing as Hungering Slash) ranks as what it is now.
                    local simcRec = (simcMode and RotationImport and RotationImport.GetEntry)
                        and (RotationImport.GetEntry(displayID, simcCtx)
                             or RotationImport.GetEntry(spellID, simcCtx)) or nil
                    -- A finisher kept for its item (Drain Soul) is the shipped list's own rule: a pin or
                    -- a custom list keeps it where the player put it, neither promoted nor sunk.
                    if simcRec and simcRec.reagent and (alwaysShow or SpellQueue._rotationIsCustom) then
                        simcRec = nil
                    end
                    -- Explicit dial -> the imported resource gates yield for this spell.
                    local hasUserHold = HasUserHold(spellID, displayID)
                    local dialSet = simcRec and hasUserHold or false
                    local burstHeld = not alwaysShow and not hasUserHold
                        and SpellQueue._HoldAutomaticBurst(displayID, b)
                    if burstHeld then b.automaticBurstHeld = true end
                    -- Spenders sink while you can't afford them (IsSpellUsable's
                    -- insufficientPower is NeverSecret), so builders surface while you're
                    -- starved and the spender rises once you can pay. Every mode, every
                    -- spell with a power cost: only delegated SimC entries were checked
                    -- before, so a custom Frost list could not tell Obliterate from Frost
                    -- Strike by runes vs runic power. Fail-safe - only sink on a definite "no".
                    -- ponytail: churns on energy/rage classes as the pool refills each GCD;
                    -- scope to discrete-resource classes if that shows in play.
                    -- One usability read serves both verdicts below (starved / castBarred):
                    -- this loop runs per pool spell per build, at 20-33Hz in combat.
                    local usable, notEnough = BlizzardAPI.IsSpellUsable(displayID, true)
                    local missingResource = sinkCooldowns and MissingMinimumResource(displayID, resCount, resName)
                    local starved = false
                    if (simcRec and simcRec.delegated) or IsSpenderSpell(displayID) then
                        starved = notEnough and true or false
                    end
                    -- Affordable by the time the player can next press: keeps its place, as a
                    -- cooldown ending by then does above, instead of yielding to a cheaper press.
                    if starved and not BlizzardAPI.HasGamePick()
                       and SpellQueue._AffordableWithin(displayID,
                           SpellQueue._NextActWindow(displayID, b.now)) == true then
                        starved = false
                    end
                    if b.weaponFillerID and SpellQueue._weaponFillers.dps[displayID] and notEnough then
                        starved = true
                    end
                    -- Loss-of-control lockout: THIS spell can't be cast right now (a stun
                    -- locks everything, a kick locks one school). NeverSecret boolean,
                    -- validated both states in-game 2026-07-24. Sinks with the cooldowns
                    -- and blocks proc promotion; costs one count read when not CC'd.
                    local locLocked = BlizzardAPI.IsSpellLoCLocked
                        and BlizzardAPI.IsSpellLoCLocked(displayID) or false
                    -- Capped charges idle the recharge timer - surfacing the spell gets a
                    -- charge spent. Promotes through the proc bucket under the same
                    -- ProcPriorityEnabled gate, so users who disable proc jumps keep
                    -- their ordering. Ranked modes only (heuristicPromos).
                    local chargeCapped = heuristicPromos and not locLocked and BlizzardAPI.IsSpellChargeCapped
                        and BlizzardAPI.IsSpellChargeCapped(displayID) or false
                    -- A ranked ability whose SimC buff-window is up promotes like a proc, so
                    -- it surfaces inside its window (e.g. Rip during Tiger's Fury) - but never
                    -- an unaffordable spender.
                    -- A proc overlay may override soft priority preferences, but never a
                    -- confirmed contextual veto. A SimC buff-window promotion is additionally
                    -- vetoed by a confirmed-active negative gate, so a window spender doesn't
                    -- surface while its "not during X" condition is visibly violated.
                    -- ...and never one the game says cannot be cast (wrong form, stealth,
                    -- a missing cast condition). Without this the capped-charge promotion
                    -- seated Shadow Dance at the front from stealth, where it is barred.
                    -- Same rule as IsUnusableNonResource, on the read already taken above.
                    local castBarred = usable == false and not notEnough
                    if not castBarred and usable ~= false then
                        castBarred = IsBarGreyedOut(displayID)
                    end
                    local rearBlocked, flank = SpellQueue._RearBlock(displayID, b, readCache)
                    castBarred = castBarred or (rearBlocked and not flank)
                    local abilityRange = BlizzardAPI.AbilityInRange(displayID)
                    if abilityRange ~= true and b.landingMelee and SpellQueue._IsMeleeReach(displayID) then
                        abilityRange = true
                    end
                    -- The game leaves a melee ability's range unknown while it is unaffordable
                    -- (Heroic Strike short of rage); the target's own melee distance answers it.
                    if abilityRange == nil and SpellDB.IsTargetWithin and SpellQueue._IsMeleeReach
                       and SpellQueue._IsMeleeReach(displayID) and SpellDB.IsTargetWithin(5) == true then
                        abilityRange = true
                    end
                    local tooClose = SpellQueue._TooClose(displayID, abilityRange)
                    if tooClose then abilityRange = false end
                    local outOfRange = abilityRange == false
                        or (simcRec ~= nil and simcRec.form == true and SpellQueue._FormTooFar(b))
                    local nextSwing = BlizzardAPI.IsForever() and SpellDB.NEXT_SWING_SPELLS
                        and SpellDB.NEXT_SWING_SPELLS[displayID]
                    -- On a dying target a next-swing attack lands only with the swing; with that
                    -- swing more than a global cooldown away an instant finishes the target first.
                    -- And while another next-swing attack is queued, this one would only replace it.
                    -- Whether a press can land is not an ordering choice: these sink any list's
                    -- entry, as cooldown and range do; only exact order keeps it in place.
                    local swingRules = nextSwing and contextOrder ~= "off"
                    local swingLate = swingRules
                        and ((b.ctxDying == true and SpellQueue._SwingFarOff())
                             or (b.queuedSwingID ~= nil and b.queuedSwingID ~= displayID))
                    local meleeUnconfirmed = swingRules
                        and abilityRange ~= true
                        and not (abilityRange == nil and b.nearMeleeHint
                                 and ready == true and usable == true and not notEnough)
                    -- Keep a pull cue ahead of self buffs, but not ahead of a confirmed
                    -- in-range weapon filler that can already attack without moving. An attack
                    -- the enemy is too near for is no cue to walk in: before this, Throw led on a
                    -- new enemy in melee while the rogue was short of energy.
                    local positioningOpener = b.inCombat == false and contextOrder ~= "off"
                        and not tooClose
                        and not b.weaponFillerID
                        and not nextSwing
                        and not SpellQueue._rotationIsCustom and not BlizzardAPI.HasGamePick()
                        and ready == true and usable == true and not notEnough
                        and IsLiveAttackableTarget()
                        and SpellDB.IsOffensiveSpell(displayID)
                        and C_Spell and C_Spell.IsSpellHarmful
                    if positioningOpener then
                        local ok, harmful = pcall(C_Spell.IsSpellHarmful, displayID)
                        positioningOpener = ok and not BlizzardAPI.IsSecretValue(harmful) and harmful == true
                    end
                    local runningSwing = BlizzardAPI.RunningAutoSwing(displayID)
                    -- An attack that is already switched on (Attack, Auto Shot, wand Shoot) takes
                    -- no slot: pressing it again only switches it off. It returns once it stops.
                    -- The weapon filler keeps its comparison and leaves the queue after it.
                    local runningToggle = (displayID == AUTO_ATTACK_SPELL and runningSwing == 0)
                        or runningSwing == 2
                    if nextSwing and runningSwing == 0 then b.queuedSwingID = displayID end
                    -- My List Leads: slot 1 is ours, so an entry only the GAME can time
                    -- (delegated) may not take it on static rank alone - measured on
                    -- Subtlety, the queue led with Shuriken Storm at 7 combo points while the
                    -- game picked Coup de Grace six times running. Such an entry leads only
                    -- when it IS the game's pick; otherwise it ranks behind everything the
                    -- addon can time itself and loses the heuristic promotions. A real proc
                    -- overlay still promotes: that is the game speaking too.
                    -- An entry with NO SimC record is just as untimeable as a delegated one,
                    -- and must be held back with them: barring only the delegated ones left
                    -- the unlisted filler as the sole unbarred entry, so it jumped the whole
                    -- rotation (field report: Shuriken Toss leading mid-melee in a pack).
                    -- Third case, same principle: an entry the addon CAN time, whose window
                    -- condition is not confirmed right now. "Secret Technique if Shadow Dance
                    -- is up" is not a reason to lead while Shadow Dance is down - and an
                    -- unmet positive window never sinks an entry, so without this it led on
                    -- static rank over the Shadow Dance the game was asking for.
                    local windowUp = simcRec and (SimcBuffWindowActive(simcRec.gates, readCache)
                        or GateInPickWindows(simcRec.gates, pickWindows)) or false
                    local pullSpell = ready == true and usable == true and not notEnough
                        and not held and not locLocked and SpellQueue._IsForeverOpener(displayID, simcRec, b)
                    local gates = simcRec and simcRec.gates
                    if pullSpell and gates then gates = SpellQueue._OpenerGates(gates) end
                    local gateBlocked, pointsShort, procGateBlocked = false, false, false
                    if simcRec then
                        -- Last argument: the proc veto is read only by the proc bucket below,
                        -- for a ready, affordable entry showing a proc.
                        gateBlocked, pointsShort, procGateBlocked = SimcGateBlocks(gates, resCount, resName, resMax,
                            dialSet, PointGateCap(displayID, resName, ctxPointCap), alwaysShow, readCache, displayID,
                            not bypassProcs and ready and not starved
                                and (BlizzardAPI.IsSpellProcced(displayID)
                                     or (b.spellbookProcs and b.spellbookProcs[displayID])))
                    elseif simcCtx == "st" and contextOrder ~= "off" and not SpellQueue._rotationIsCustom
                       and not alwaysShow and RotationImport and RotationImport.IsWideOnly
                       and RotationImport.IsWideOnly(displayID) then
                        -- Listed only for several targets (Thunder Clap): at single target, or an
                        -- enemy count we cannot confirm, it sinks rather than filling the lead
                        -- when the single-target list is blocked.
                        gateBlocked = true
                    end
                    pullSpell = pullSpell and not gateBlocked and not tooClose
                    local leadBarred = leadsMode and spellID ~= pickID and displayID ~= pickDisplay
                        and (not simcRec or simcRec.delegated
                             or (HasPositiveBuffGate(simcRec.gates) and not windowUp))
                    -- Every reason the press is barred that waiting on its cooldown or cost does
                    -- not explain. The buckets below each add their own wait and range terms.
                    local blocked = held or locLocked or missingResource or burstHeld or castBarred
                    -- Held as a slow payoff alone, and it reaches: it may still be the pull
                    -- (_StageReachingPull), where its global cooldown displaces nothing.
                    if burstHeld and not b.heldPullID and b.inCombat == false and abilityRange == true
                       and ready == true and usable == true and not notEnough and not gateBlocked
                       and not (held or locLocked or missingResource or castBarred)
                       and SpellQueue._lowValueTarget ~= "others" then
                        b.heldPullID = displayID
                    end
                    local probeBucket
                    if runningToggle and displayID ~= b.weaponFillerID then
                        addedSpellIDs[spellID], addedSpellIDs[displayID] = nil, nil
                        probeBucket = "running"
                        b.droppedToggle = true
                        b.droppedToggleID = b.droppedToggleID or displayID
                    elseif not b.targetSetupID and ready == true and usable == true and not notEnough
                       and not blocked and not gateBlocked and not runningSwing
                       and abilityRange == true and SpellQueue._IsTargetSetupOpener(displayID, b) then
                        b.targetSetupID = displayID
                        probeBucket = "targetSetup"
                        anyTimeable = true
                    elseif flank then
                        -- Placed after the walk, behind the attack it would replace. Short of its
                        -- cost counts: a tag that left with every press would only flicker.
                        probeBucket = "flank"
                        local rank = rankOf(spellID, simcRec)
                        if not bypassProcs and BlizzardAPI.IsSpellProcced(displayID) and not procGateBlocked
                           and ProcPriorityEnabled(spellID, profile) then
                            rank = rank - LEAD_BARRED_PENALTY   -- procs lead, as in the buckets below
                        end
                        if ready and not blocked and not gateBlocked
                           and (not b.flankRank or rank < b.flankRank) then
                            b.flankID, b.flankRank = displayID, rank
                        end
                        -- An Always Show pin keeps it in the queue whatever the tag does.
                        if alwaysShow then
                            cooldownCount = cooldownCount + 1
                            cooldownSpells[cooldownCount] = displayID
                            sunkSet[displayID], unavailableTier[displayID] = true, 3
                        end
                    elseif not bypassProcs and ready and not starved and not blocked
                       and not meleeUnconfirmed and not runningSwing and not swingLate
                       and (not sinkCooldowns or not outOfRange)
                       and (not (b.spellbookProcOnly and b.spellbookProcOnly[displayID])
                            or (usable == true and not notEnough and not outOfRange))
                       and (((BlizzardAPI.IsSpellProcced(displayID)
                                or (b.spellbookProcs and b.spellbookProcs[displayID]))
                                and not procGateBlocked)
                            or (not leadBarred and not gateBlocked and chargeCapped)
                            or (not leadBarred and not gateBlocked and powerCapped and IsSpenderSpell(displayID))
                            or (windowUp and not leadBarred and not gateBlocked
                                and not SimcNegativeBuffBlocks(simcRec.gates, readCache)))
                       and ProcPriorityEnabled(spellID, profile) then
                        proccedCount = proccedCount + 1
                        probeBucket = "proc"
                        proccedSpells[proccedCount] = displayID
                        proccedRank[proccedCount] = rankOf(spellID, simcRec) + (leadBarred and LEAD_BARRED_PENALTY or 0)
                        SpellQueue._procRank[displayID] = proccedRank[proccedCount]
                        if not leadBarred then anyTimeable = true end
                    elseif b.spellbookProcOnly and b.spellbookProcOnly[displayID] then
                        -- Proc-only additions disappear when ineligible; rotation entries
                        -- still reach the normal/sunk buckets below.
                        addedSpellIDs[spellID], addedSpellIDs[displayID] = nil, nil
                    -- A pull opener is a hit nothing can push back, not a sustained filler:
                    -- the wand comparison resumes once combat starts.
                    -- The chosen weapon's range was settled for this build when it was chosen
                    -- (a shot just fired reads out of range for a frame).
                    elseif b.weaponFillerID and not pullSpell and not starved and not blocked
                       and not gateBlocked and (not outOfRange or displayID == b.weaponFillerID)
                       and (not leadBarred or (SpellDB.GetToggleAttack and SpellDB.GetToggleAttack(displayID)))
                       and SpellQueue._AddWeaponFiller(displayID, rankOf(spellID, simcRec), ready, simcRec, b) then
                        probeBucket = "filler"
                        anyTimeable = true
                    elseif sinkCooldowns and gateBlocked and not alwaysShow and simcRec
                       and SpellQueue._BuffUpBeyondFight(simcRec.gates, readCache) then
                        addedSpellIDs[spellID], addedSpellIDs[displayID] = nil, nil
                        probeBucket = "buffUp"
                    elseif sinkCooldowns and (not ready or starved or blocked
                           or runningSwing   -- running/queued: shown with its timer
                           or meleeUnconfirmed
                           or swingLate
                           or gateBlocked
                           -- Out of range waits only before the pull, as the walk-in cue; once
                           -- a pull by another has begun the fight it is never the press for now.
                           or (outOfRange and not positioningOpener and not (pullSpell and b.inCombat == false))
                           or (not alwaysShow and readCache.DotActive(displayID))) then
                        -- On cooldown / uncastable / DoT already live on target: sink to
                        -- the back. A DoT un-sinks on cleanse/expiry or inside its pandemic
                        -- refresh window (DotTracker), and a proc still wins (checked above).
                        cooldownCount = cooldownCount + 1
                        probeBucket = "sunk"
                        cooldownSpells[cooldownCount] = displayID
                        -- "resource": ready and waiting only on its cost (see _OrderResourceWaits).
                        -- A blocked condition (Heroic Strike's own rage threshold above its cost)
                        -- is not a cost: that wait does not lead when the cost is met.
                        if starved and ready == true
                           and not (blocked or outOfRange or runningSwing or gateBlocked) then
                            -- Ranked as it will sort once affordable: a lead-barred entry
                            -- does not hold cheaper spenders back for a place it will not take.
                            sunkSet[displayID] = "resource"
                            SpellQueue._waitRank[displayID] = rankOf(spellID, simcRec)
                                + (leadBarred and LEAD_BARRED_PENALTY or 0)
                        else
                            sunkSet[displayID] = true
                            if not ready and not (starved or blocked or outOfRange or runningSwing
                               or gateBlocked or meleeUnconfirmed or swingLate) then
                                SpellQueue._cooldownRank[displayID] = rankOf(spellID, simcRec)
                                    + (leadBarred and LEAD_BARRED_PENALTY or 0)
                                -- A cooldown confirmed to outlast the reserve window (two GCDs,
                                -- the question _HoldForPriority asks) is not what comes next: it
                                -- trails the waits that may clear sooner, in a tier of its own ahead
                                -- of the condition waits (it still clears by waiting). Before, waits kept list
                                -- order, so Bloodrage with most of a minute left sat behind WAIT
                                -- ahead of the Shield Block that led next (2026-11-29 captures:
                                -- the entry behind WAIT matched the next lead in 0 of 20 waits).
                                -- Lists alone, and an unknown answer keeps its place.
                                if contextOrder ~= "off" and not BlizzardAPI.HasGamePick()
                                   and BlizzardAPI.CooldownEndsWithin
                                   and BlizzardAPI.CooldownEndsWithin(displayID,
                                       SpellQueue._RESERVE_GCDS * SpellQueue._OneGCD()) == false then
                                    unavailableTier[displayID] = 2
                                end
                            end
                        end
                        SpellQueue._NoteAuraClock(displayID, simcRec and simcRec.gates, readCache)
                        -- Keep the repeat-shot plan visible between casts, but never ahead
                        -- of an actionable spell or when melee reach is unknown.
                        if BlizzardAPI.IsForever() and contextOrder ~= "off" and b.ctxOutOfMelee
                           and SpellDB.IsForeverRangedFiller(displayID) and ready == false
                           and usable == true and not notEnough and not blocked and not gateBlocked
                           and abilityRange == true
                           and not runningSwing
                           and IsLiveAttackableTarget() then
                            local rank = rankOf(spellID, simcRec)
                            if not b.rangedWaitRank or rank < b.rangedWaitRank then
                                b.rangedWaitID, b.rangedWaitRank = displayID, rank
                            end
                        end
                        -- A wait on its own condition (gateBlocked: Thunder Clap's three targets
                        -- at one, Heroic Strike's rage threshold) does not clear by waiting, so it
                        -- trails the cooldown and cost waits that do: slot 1 names what comes next.
                        if contextOrder ~= "off"
                           and ((held and (holdPoints[spellID] or holdPoints[displayID]))
                                or missingResource or castBarred or gateBlocked) then
                            unavailableTier[displayID] = 3
                        end
                        -- No game pick only (Forever): the list leads there, so the first sunk
                        -- entry heads the queue when nothing is ready (_StageForeverWait may
                        -- then put WAIT ahead of it). Wasted presses trail waits.
                        -- Out of range is wasted too: Auto Shot inside its minimum range must not
                        -- head the sunk spells over ones that are merely on cooldown. A queued
                        -- next-swing attack is not wasted: it is what happens next.
                        if not BlizzardAPI.HasGamePick()
                           and ((simcRec and (SimcNegativeBuffBlocks(simcRec.gates, readCache)
                                or DotGateBlocks(simcRec.gates, readCache)))
                                or outOfRange or meleeUnconfirmed or burstHeld
                                or (runningSwing == 0 and not nextSwing)
                                -- Offered only when its conditions hold (Life Tap): when they do
                                -- not, it trails, never parked in slot 2 as a "soon". Holding
                                -- conditions and short of a cost, it waits like any other.
                                or (simcRec and simcRec.w and gateBlocked)
                                or (not alwaysShow and readCache.DotActive(displayID))) then
                            unavailableTier[displayID] = 4
                        end
                    else
                        normalCount = normalCount + 1
                        probeBucket = "normal"
                        normalSpells[normalCount] = displayID
                        normalRank[normalCount] = rankOf(spellID, simcRec) + (leadBarred and LEAD_BARRED_PENALTY or 0)
                        if positioningOpener then
                            normalRank[normalCount] = normalRank[normalCount] - LEAD_BARRED_PENALTY
                            -- A ready spell that carries the caster in (Charge) leads any pull
                            -- opener: a shot that starts the fight first leaves it unusable.
                            if abilityRange ~= false and SpellDB.LandsAtTarget
                               and SpellDB.LandsAtTarget(displayID) then
                                normalRank[normalCount] = -LEAD_BARRED_PENALTY - 2
                            elseif abilityRange == false and not pullSpell
                               and SpellQueue._IsMeleeReach and SpellQueue._IsMeleeReach(displayID) then
                                SpellQueue._reachCues[displayID] = normalRank[normalCount] + LEAD_BARRED_PENALTY
                            end
                        end
                        if pullSpell then
                            pullCount = pullCount + 1
                            pullSlots[pullCount] = normalCount
                            SpellQueue._pullBase[pullCount] = normalRank[normalCount]
                            normalRank[normalCount] = -1
                            if positioningOpener then
                                normalRank[normalCount] = -LEAD_BARRED_PENALTY - 1
                            end
                            b.pullOpenerID = displayID
                        end
                        SpellQueue._placedRank[displayID] = normalRank[normalCount]
                        if not leadBarred then anyTimeable = true end
                    end
                    if queueProbeEnabled then
                        queueProbeEntries[displayID] = string.format(
                            "bucket=%s tier=%d source=%d order=%s points=%s/%s cap=%s ready=%s usable=%s notEnough=%s starved=%s minimum=%s pointsShort=%s gate=%s held=%s barred=%s range=%s loc=%s rear=%s burstHeld=%s meleeUnconfirmed=%s swing=%s nearMeleeHint=%s",
                            probeBucket, unavailableTier[displayID] or 1, i, contextOrder,
                            tostring(resCount), tostring(resName), tostring(ctxPointCap),
                            tostring(ready), tostring(usable), tostring(notEnough), tostring(starved),
                            tostring(missingResource),
                            tostring(pointsShort), tostring(gateBlocked), tostring(held),
                            tostring(castBarred), tostring(outOfRange), tostring(locLocked),
                            tostring(rearBlocked), tostring(burstHeld), tostring(meleeUnconfirmed),
                            tostring(runningSwing), tostring(b.nearMeleeHint))
                    end
                else
                    -- Undo claim if filters rejected
                    if displayID then
                        addedSpellIDs[spellID] = nil
                        addedSpellIDs[displayID] = nil
                    end
                end
            end
        end
    end

    if b.targetSetupID then
        b.spellCount = spellCount
        PlaceQueueSpell(b, b.targetSetupID, 1)
        spellCount = b.spellCount
    end

    -- My List Leads with nothing timeable at the front: every candidate is one only the game
    -- can time, so whichever led would do so on static order alone. The game's pick is the
    -- answer then - even when the list omits it or it sank waiting for resources. Measured:
    -- a list without Eviscerate led with Backstab and Shuriken Storm at 7 combo points for
    -- 20 seconds while the game asked for Eviscerate throughout.
    local pickLeads = nil
    if leadsMode and not anyTimeable and spellCount == 0 and pickDisplay and pickDisplay > 0
       and not SpellQueue.IsSpellBlacklisted(pickID, blacklist, true)
       -- ...but never a pick the game itself greys out (it asks for Shadow Dance from stealth)
       and not IsUnusableNonResource(pickDisplay) then
        spellCount = 1
        recommendedSpells[1] = pickDisplay
        pickLeads = pickDisplay
    end

    if pullCount > 1 then SpellQueue._KeepOneOpener(b, pullCount) end
    SpellQueue._BuffBeforeReach(b, normalCount)
    normalCount, cooldownCount = SpellQueue._HoldForPriority(normalSpells, normalRank, normalCount,
        cooldownSpells, cooldownCount, sunkSet, unavailableTier)
    -- Protected priorities precede the comparable filler bucket; unavailable spells trail.
    spellCount = AppendRankedBucket(proccedSpells, proccedRank, proccedCount, recommendedSpells, spellCount, maxIcons)
    spellCount = AppendRankedBucket(normalSpells, normalRank, normalCount, recommendedSpells, spellCount, maxIcons)
    local fillers = SpellQueue._weaponFillers
    if fillers.count > 0 then
        if not addedSpellIDs[b.weaponFillerID] then
            SpellQueue._AddWeaponFiller(b.weaponFillerID, 0, true, nil, b)
            addedSpellIDs[b.weaponFillerID] = true
        end
        spellCount = AppendRankedBucket(fillers.ids, fillers.ranks, fillers.count, recommendedSpells, spellCount, maxIcons)
        -- A running weapon filler leaves the queue; leading, it means "keep attacking" (WAIT).
        if b.weaponFillerRunning then
            for i = 1, spellCount do
                if recommendedSpells[i] == b.weaponFillerID then
                    for k = i, spellCount - 1 do recommendedSpells[k] = recommendedSpells[k + 1] end
                    recommendedSpells[spellCount] = nil
                    spellCount = spellCount - 1
                    b.droppedToggle = true
                    if i == 1 then
                        b.toggleLeadWait = true
                        b.toggleLeadNext = recommendedSpells[1]
                    end
                    break
                end
            end
        end
        local bestRank
        for i = 1, fillers.count do
            if not bestRank or fillers.ranks[i] < bestRank then
                bestRank, lastCtx.weaponID = fillers.ranks[i], fillers.ids[i]
            end
        end
        if fillers.manaPlenty then
            if lastCtx.weaponID == b.weaponFillerID then
                lastCtx.weaponReason = "weapon filler; spell not ahead at high mana"
            else
                lastCtx.weaponReason = "spell ahead at high mana"
            end
        elseif lastCtx.weaponID == b.weaponFillerID then
            lastCtx.weaponReason = "weapon filler; spell advantage below 20%"
        else
            lastCtx.weaponReason = "spell has at least 20% DPS advantage"
        end
    end
    local rangedWaitID
    if spellCount == 0 and b.rangedWaitID then
        rangedWaitID = b.rangedWaitID
        spellCount = 1
        recommendedSpells[1] = rangedWaitID
        if queueProbeEnabled and queueProbeEntries[rangedWaitID] then
            queueProbeEntries[rangedWaitID] = queueProbeEntries[rangedWaitID]:gsub(
                "^bucket=sunk", "bucket=rangedWait")
        end
    end
    b.foreverWaitEligible = BlizzardAPI.IsForever() and sinkCooldowns and contextOrder ~= "off"
        and spellCount == 0 and (cooldownCount > 0 or b.droppedToggle == true)
    -- Cost and short cooldown waits, then long cooldowns, then unmet conditions (class-resource
    -- points, form or stealth, the entry's own list condition). With no game pick, wasted presses
    -- (an active buff/DoT, a running Attack, a held burst cooldown, out of range or unconfirmed
    -- melee reach) trail them all.
    SpellQueue._OrderResourceWaits(cooldownSpells, cooldownCount, unavailableTier, sunkSet)
    for pass = 1, 4 do
        for i = 1, cooldownCount do
            if spellCount >= maxIcons then break end
            local id = cooldownSpells[i]
            if (unavailableTier[id] or 1) == pass
               and id ~= pickLeads and id ~= rangedWaitID then
                spellCount = spellCount + 1
                recommendedSpells[spellCount] = id
            end
        end
    end
    return spellCount
end

--- Largest icon count any active surface shows - the queue array is built to
--- this cap. The nameplate overlay renders from the same array, so it is sized
--- to whichever surface shows more icons (a lower standard Max Icons must not
--- starve the overlay's independently-configured Max Icons).
function SpellQueue.GetEffectiveMaxIcons(profile)
    local maxIcons = profile.maxIcons or 4
    local npo = profile.nameplateOverlay
    if npo and (profile.displayMode == "overlay" or profile.displayMode == "both") then
        local npoMax = npo.maxIcons or 3
        if npoMax > 7 then npoMax = 7 end
        if npoMax > maxIcons then maxIcons = npoMax end
    end
    return maxIcons
end

--------------------------------------------------------------------------------
-- Build stages. Each takes the pooled build context `b` (SpellQueue._b) and
-- mutates it (b.spellCount in particular). Module-table functions on purpose:
-- the coordinator rides its single SpellQueue upvalue slot, and every stage
-- gets a fresh Lua 5.1 60-upvalue budget (see the compile-limit note above).
--------------------------------------------------------------------------------

--- Clears the situation memory (sticky context + execute latch). Called from
--- the coordinator's OOC visibility early-return so a stale latch never
--- survives into the next fight (evade-reset mobs return at full health).
function SpellQueue._ClearSituationMemory()
    executeLatch = false
    -- What an out-of-combat build would reset (_StageContext, the weapon comparison): with
    -- the queue hidden out of combat no such build runs.
    targetFightStartedAt, combatStartedAt = nil, nil
    if SpellQueue._ResetWeaponPhase then SpellQueue._ResetWeaponPhase() end
    SpellQueue.ResetNearMeleeHint()
    if FightWindow then FightWindow.Reset() end
end

--- New target: whatever the old one revealed about its health no longer applies.
function SpellQueue.OnTargetChanged()
    executeLatch = false
    if SpellQueue._ResetWeaponPhase then SpellQueue._ResetWeaponPhase() end
    targetFightStartedAt = nil
    SpellQueue.ResetNearMeleeHint()
    if SpellQueue._ClearLanding then SpellQueue._ClearLanding() end   -- a charge was at the old target
    if SpellQueue._ClearRunIn then SpellQueue._ClearRunIn() end
    SpellQueue._behindTarget = nil
    if FightWindow then FightWindow.TargetChanged() end
end

--- Is the next main-hand swing more than one global cooldown away, counted from the moment the
--- player can next press a spell on the global cooldown (when the running one ends)? The swing
--- is plain on Forever while swinging (PLAYER_SWING tracker); the GCD length is the last one
--- observed on the GCD reference spell (it follows haste and the GCD each spell triggers).
--- Decided once per swing and per global cooldown: a landed swing, a press (its GCD starting) or
--- the GCD ending re-decides; the clock ticking between them does not. Asked of the clock,
--- Heroic Strike swapped with another attack twice a swing on a dying target (2026-11-20 and
--- 2026-11-23 captures, level 14 warrior: the second while no GCD ran, waiting on a cooldown or
--- rage). Either unknown answers false: no change.
local farSwingStart, farGcdStart, farAnswer
function SpellQueue._SwingFarOff()
    local swingStart, landAt = BlizzardAPI.GetSwingWindow(0)
    local gcd = BlizzardAPI.GetGCDLength()
    if swingStart == nil or gcd == nil then
        farSwingStart = nil
        return false
    end
    local gcdStart, gcdDuration = BlizzardAPI.GetGCDInfo()
    if swingStart == farSwingStart and gcdStart == farGcdStart then return farAnswer end
    local now = GetTime()
    local gcdLeft = 0
    if gcdDuration > 0 then gcdLeft = math.max(0, gcdStart + gcdDuration - now) end
    farAnswer = math.max(0, landAt - now) - gcdLeft > gcd
    farSwingStart, farGcdStart = swingStart, gcdStart
    return farAnswer
end

--- Stage E - context inference: the AC pick's archetype/range/role/execute
--- tags, enemy-count promotion, sticky/latch temporal smoothing, the
--- out-of-melee probe, and the /jac inspect rank snapshot. Fills b.ctx*.

function SpellQueue._StageContext(b)
    local primarySpellID, inCombat, now = b.primarySpellID, b.inCombat, b.now
    if not inCombat then
        targetFightStartedAt, combatStartedAt = nil, nil
    elseif type(now) == "number" then
        if not targetFightStartedAt then targetFightStartedAt = now end
        if not combatStartedAt then combatStartedAt = now end
    end
    if AuraClock then AuraClock.BeginQueueHolds() end
    -- Fixed-queue context: bias positions 2+ by the archetype of Blizzard's position-1
    -- pick (the original recommendation, before any gap-closer injection).
    local ctxArch, ctxRange, ctxRole, ctxExecute
    if primarySpellID and SpellDB then
        ctxArch  = SpellDB.GetArch  and SpellDB.GetArch(primarySpellID)
        ctxRange = SpellDB.GetRange and SpellDB.GetRange(primarySpellID)
        ctxRole  = SpellDB.GetRole  and SpellDB.GetRole(primarySpellID)
        ctxExecute = SpellDB.GetGate and SpellDB.GetGate(primarySpellID) == "execute"
    end
    -- The pick's OWN tags go into the fight window, before the enemy count promotes them.
    if FightWindow and inCombat then
        FightWindow.Served(primarySpellID and primarySpellID > 0 and primarySpellID or nil,
            now, ctxArch, ctxRange)
    end
    -- Execute phase, DETECTED rather than inferred. The line above only learns of
    -- execute range when AC happens to pick an execute spell; a target-health
    -- threshold gate answers whenever there IS a target, so it leads and the
    -- AC-pick inference becomes the fallback.
    -- 20% deliberately, not 35: every execute-class finisher is live at 20%, so a
    -- hit here can't boost something the player cannot press. The 20-35% window
    -- belongs to Massacre-class talents whose per-spell thresholds we do not have
    -- (DB2 carries no health-threshold column) - and that window is exactly what
    -- the AC-pick fallback still covers, because AC will pick such a spell when it
    -- is live. Direct where it is certain, inference where it is not.
    if not ctxExecute and inCombat and BlizzardAPI.IsUnitHealthBelow
        and UnitExists("target") and UnitCanAttack("player", "target") then
        ctxExecute = BlizzardAPI.IsUnitHealthBelow("target", 20) == true
    end
    -- Direct enemy count (secret-safe, AC-independent): promote the context to
    -- cleave/aoe from the number of enemies actually engaged with us, catching AoE
    -- that a single AC-pick archetype misses. Promote-only - never downgrades AC's
    -- own aoe/cleave read.
    local enemies = (inCombat and BlizzardAPI.GetEngagedEnemyCount
        and BlizzardAPI.GetEngagedEnemyCount()) or 0
    if enemies >= 2 then
        ctxArch = (enemies >= 3 or ctxArch == "aoe") and "aoe" or "cleave"
    end
    -- Wasted-cooldown guard: the one thing still fighting us is nearly dead and is
    -- not a boss, so a multi-minute cooldown spent now is spent on a corpse. Sinks
    -- the spec's own burst triggers in positions 2+ (ContextRank) and silences the
    -- burst-ready cue (Stage G) - it never HIDES anything, so a player who wants it
    -- anyway just presses it.
    -- This is the "ending" half of the post-combat phase; BlizzardAPI.IsFightEnding owns
    -- the definition (every clause a positive read, so each unknown leaves the guard off).
    -- Out of combat `enemies` is 0, which IsFightEnding already answers false.
    local ctxDying = BlizzardAPI.IsFightEnding(enemies) == true
    -- Temporal smoothing of the revealed context (see module-state comment):
    -- latch execute per target, carry multi-target evidence across recent picks.
    local stickyApplied, executeLatched = false, false
    if inCombat then
        if ctxExecute then
            executeLatch = true
        elseif executeLatch then
            -- Released by a confirmed read above the widest execute window (a healed
            -- player target); unknown keeps it, as does anything inside the window.
            if UnitExists("target") and BlizzardAPI.IsUnitHealthBelow
               and BlizzardAPI.IsUnitHealthBelow("target", 35) ~= false then
                ctxExecute, executeLatched = true, true
            else
                executeLatch = false
            end
        end
        -- Recent picks outlive the current one: an UNTYPED pick (a cooldown, a buff) says
        -- nothing about the pack and is skipped by the window, so it cannot age the memory
        -- of one (measured: the game picked Shadow Dance for ~25s in a pack).
        if ctxArch ~= "aoe" and ctxArch ~= "cleave" and FightWindow then
            local wArch, wRange = FightWindow.MultiContext()
            if wArch then
                ctxArch, ctxRange = wArch, wRange
                stickyApplied = true
            end
        end
    else
        executeLatch = false
        if FightWindow then FightWindow.Reset() end
    end
    -- Out-of-melee: a REAL range check (IsSpellInRange-based), not inferred from archetype.
    -- True only on a CONFIRMED beyond-5yd read; unknown (no probe / low level) → false →
    -- no demote (fail-safe). Lets us sink uncastable melee spells in positions 2+.
    -- Only against an enemy that can still be attacked: the range probes read a dead or friendly
    -- target as out of reach, which sank every melee attack and put Throw in the first slot for a
    -- frame at every kill (2026-11-23 capture, level 11 rogue). With no live enemy, reach is
    -- unknown, and unknown sinks nothing.
    local ctxOutOfMelee = SpellDB and SpellDB.IsTargetWithin and IsLiveAttackableTarget()
        and SpellDB.IsTargetWithin(5) == false
    -- A charge in flight (SpellQueue._LandingInFlight): melee reach is coming, so order for it.
    b.landingMelee = SpellQueue._LandingInFlight ~= nil and SpellQueue._LandingInFlight(now)
    if b.landingMelee then ctxOutOfMelee = false end
    -- Snapshot for /jac inspect rank.
    lastCtx.pickID = primarySpellID
    lastCtx.arch, lastCtx.range, lastCtx.role = ctxArch, ctxRange, ctxRole
    lastCtx.execute, lastCtx.outOfMelee = ctxExecute or false, ctxOutOfMelee or false
    lastCtx.stickyApplied, lastCtx.executeLatched = stickyApplied, executeLatched
    local ctxPointCap = TargetPointCap()
    lastCtx.dying, lastCtx.enemies, lastCtx.pointCap = ctxDying, enemies, ctxPointCap
    b.ctxArch, b.ctxRange, b.ctxRole = ctxArch, ctxRange, ctxRole
    b.ctxExecute, b.ctxOutOfMelee, b.ctxDying = ctxExecute, ctxOutOfMelee, ctxDying
    b.ctxEnemies = enemies
    b.targetFightAge = nil
    if targetFightStartedAt and type(b.now) == "number" then b.targetFightAge = b.now - targetFightStartedAt end
    -- Read once per build: the burst hold and the DoT rule share it. Retail has a game pick.
    if BlizzardAPI.HasGamePick() then
        b.ctxWorthwhile, b.ctxTargetWorthwhile, b.ctxCooldownFight = nil, nil, nil
    else
        b.ctxWorthwhile = IsWorthwhileFight(b)
        b.ctxTargetWorthwhile = IsWorthwhileFight(b, true)
        b.ctxCooldownFight = IsWorthwhileFight(b, false, true)   -- for a long cooldown: age is no reason
    end
    local grouped = BlizzardAPI.IsGrouped()
    -- The pull counts too for the `group` gate's `short`; the damage over time hold is combat only.
    SpellQueue._shortGroupTarget = b.ctxWorthwhile == false and grouped == true
    shortGroupFight = inCombat and SpellQueue._shortGroupTarget
    lastCtx.shortGroupFight = shortGroupFight
    -- Every clause is a positive read: an unknown level, kind, group state or enemy count is
    -- not a fast fight, and neither is a target that has already lasted (ctxTargetWorthwhile).
    fastSoloFight = false
    if BlizzardAPI.IsForever() and b.ctxTargetWorthwhile == false and grouped == false
       and type(enemies) == "number" and enemies <= 1 and BlizzardAPI.GetTargetLevelDelta then
        local levelDelta = BlizzardAPI.GetTargetLevelDelta()
        fastSoloFight = type(levelDelta) == "number" and levelDelta <= 0
    end
    lastCtx.fastSoloFight = fastSoloFight
    local lowValue = false
    if b.profile ~= nil and b.profile.prioritizeOwnTargets == true then lowValue = SpellQueue._IsLowValueTarget(b) end
    SpellQueue._lowValueTarget = lowValue
    lastCtx.lowValueTarget = lowValue
    b.ctxPointCap = ctxPointCap
end

--- Stage F - tail ordering and assembly: ordering settings, the SimC->AC
--- fallback, pick-revealed buff windows, the healer tail filter, and the
--- categorize/assemble pass over positions 2+.
function SpellQueue._StageTail(b)
    local profile, primarySpellID = b.profile, b.primarySpellID
    -- Ordering settings (profile-level; apply to both the custom list and
    -- Blizzard's default rotation): "procs first" off folds procced spells into
    -- the normal bucket (kept in source order); "cooldowns last" off leaves
    -- on-CD spells in their source slot instead of trailing.
    local effectiveBypassProcs = b.bypassProcs or profile.orderProcsFirst == false
    local sinkCooldowns = profile.orderSinkCooldowns ~= false
    -- Context ordering: "off" | "ac" (match Blizzard's pick) | "simc" (theorycraft
    -- priority, the default - falls back to "ac" below when no data for this spec).
    -- "Use my order exactly" is a separate setting from which list is in use.
    local contextOrder = BlizzardAPI.GetEffectiveOrdering(profile)
    -- SimC ordering needs data for this spec; otherwise fall back to the AC heuristic.
    local simcCtx = (b.ctxArch == "aoe" and "aoe") or (b.ctxArch == "cleave" and "cleave") or "st"
    if contextOrder == "simc" and not (RotationImport and RotationImport.HasRotation
       and RotationImport.HasRotation()) then
        contextOrder = "ac"
    end
    -- Buff windows the AC pick IMPLIES: AC only recommends a window-gated spell inside its
    -- window, so the pick's positive buff gates reveal those windows are up - readable even
    -- when the buff aura itself is secret (IsBuffWindowActive's aura probe is blind to secret
    -- auras). Siblings sharing a revealed window then promote like a live proc.
    local pickWindows
    if contextOrder == "simc" and RotationImport and RotationImport.GetEntry and primarySpellID then
        local pickRec = RotationImport.GetEntry(primarySpellID, simcCtx)
        if pickRec and pickRec.gates then
            for i = 1, #pickRec.gates do
                local g = pickRec.gates[i]
                if g.t == "buff" and not g.neg and g.id then
                    -- Pooled: wiped on first acquisition each build (stays nil on
                    -- builds with no windows, which downstream checks rely on).
                    if not pickWindows then
                        wipe(pickWindowsBuf)
                        pickWindows = pickWindowsBuf
                    end
                    pickWindows[g.id] = true
                end
            end
        end
    end
    lastCtx.pickWindows = pickWindows   -- for /jac inspect gates
    b.effectiveBypassProcs = effectiveBypassProcs
    b.contextOrder, b.sinkCooldowns = contextOrder, sinkCooldowns
    b.simcCtx, b.pickWindows = simcCtx, pickWindows
    lastCtx.simcCtx = simcCtx
    -- Healer specs: heals (and melee-weave entries in caster mode) out of
    -- the DPS tail - see SpellQueue.FilterHealerTail. The AC pick (position 1)
    -- does not pass through it: _StagePrimary inserts the pick, a heal included,
    -- and makes its own caster-mode check on melee and form picks.
    local rotationList = AddSpellbookProcs(cachedRotationList, b)
    if not rotationList then return end
    rotationList = SpellQueue.FilterHealerTail(rotationList, profile)
    b.spellCount = CategorizeAndAssembleRotation(rotationList, b)
    lastCtx.pullOpenerID = b.pullOpenerID
end

local function PushbackRead(fn, ...)
    if not fn then return nil end
    local ok, value = pcall(fn, ...)
    if not ok then
        geterrorhandler()(value)
        return nil
    end
    if BlizzardAPI.IsSecretValue(value) then return nil end
    return value
end

local function PushbackReady(id)
    if not BlizzardAPI.IsSpellReady then return false end
    local ok, ready, reason = pcall(BlizzardAPI.IsSpellReady, id)
    if not ok then
        geterrorhandler()(ready)
        return false
    end
    if BlizzardAPI.IsSecretValue(ready) or BlizzardAPI.IsSecretValue(reason) then return false end
    return ready == true and reason ~= "no cooldown API"
        and reason ~= "cooldown query failed (fail-open)"
end

-- Shared with the stage files that load after this one (SpellQueueForever.lua, and in part
-- SpellQueueMovement.lua and SpellQueueBars.lua), which capture these once: functions and pooled
-- tables that are never reassigned.
SpellQueue._AUTO_ATTACK_SPELL = AUTO_ATTACK_SPELL
SpellQueue._LEAD_BARRED_PENALTY = LEAD_BARRED_PENALTY
SpellQueue._syntheticProcs = syntheticProcs
SpellQueue._displacedPrimary = displacedPrimary
SpellQueue._sunkSet = sunkSet
SpellQueue._lastCtx = lastCtx
SpellQueue._PassesRotationFilters = PassesRotationFilters
SpellQueue._HeldByUserHold = HeldByUserHold
SpellQueue._IsLiveAttackableTarget = IsLiveAttackableTarget
SpellQueue._CostsMana = CostsMana
SpellQueue._PlaceQueueSpell = PlaceQueueSpell
SpellQueue._PushbackRead = PushbackRead
SpellQueue._PushbackReady = PushbackReady

--- "Only while this buff is missing", on a buff with a known duration.
function Upkeep.IsBuffMissingGate(g)
    return g.t == "buff" and g.neg == true and type(g.dur) == "number"
end
--- An upkeep condition: such a buff that outlasts the fight horizon (LONG_FIGHT_SECONDS).
--- Shorter self-buffs (Slice and Dice, Shield Block) cycle within a fight like DoTs.
function Upkeep.IsUpkeepGate(g)
    return Upkeep.IsBuffMissingGate(g) and g.dur > LONG_FIGHT_SECONDS
end

--- The entry's buff-missing gate whose buff is up (upkeep gates only when asked), with its
--- plain seconds left (nil when unknown).
function Upkeep.ActiveBuffGate(gates, readCache, upkeepOnly)
    if not gates or BlizzardAPI.HasGamePick() or not BlizzardAPI.GetBuffWindowRemaining then return nil end
    for _, g in ipairs(gates) do
        if Upkeep.IsBuffMissingGate(g) and (not upkeepOnly or Upkeep.IsUpkeepGate(g))
           and BlizzardAPI.IsBuffWindowActive(g.id, g.dur, readCache) == true then
            return g, BlizzardAPI.GetBuffWindowRemaining(g.id, g.dur)
        end
    end
    return nil
end

--- A self-buff that is up with more than its refresh window left (the shared buff window:
--- part of its duration, capped by the likely fight length) cannot need a press before this
--- fight is over or long; it leaves the queue instead of sinking. If it drops, its "buff
--- missing" condition opens and it returns at its rank. Unknown time left: stays.
function SpellQueue._BuffUpBeyondFight(gates, readCache)
    local g, left = Upkeep.ActiveBuffGate(gates, readCache, true)
    return left ~= nil and left > BlizzardAPI.GetBuffRefreshWindow(g.dur)
end

--- A refreshed "debuff" condition naming a totem is really its slot (Forever data): the slot, or nil.
function Upkeep.DebuffGateTotemSlot(g, id)
    if not (g.refresh and id and SpellDB and SpellDB.GetForeverTotemSlot) then return nil end
    return SpellDB.GetForeverTotemSlot(id)
end

--- The occupied totem slot a "while this totem is down" condition waits on, or nil.
function Upkeep.HeldTotemSlot(gates)
    if not (gates and BlizzardAPI.IsTotemSlotOccupied) then return nil end
    for _, g in ipairs(gates) do
        local slot
        if g.t == "totem" and g.neg == true then
            slot = g.slot
        elseif g.t == "debuff" and g.neg == true and g.id then
            slot = Upkeep.DebuffGateTotemSlot(g, BlizzardAPI.GetDisplaySpellID(g.id))
        end
        if slot and BlizzardAPI.IsTotemSlotOccupied(slot) == true then return slot end
    end
    return nil
end

--- The target debuff holding an entry back: its own DoT, or a "while this debuff is missing"
--- condition whose debuff the tracker confirms (Holy Fire, Garrote for Vanish). nil otherwise.
function Upkeep.HoldingDebuff(displayID, gates, readCache)
    if not DotTracker then return nil end
    if readCache and readCache.DotActive and readCache.DotActive(displayID) then return displayID end
    if not (gates and DotTracker.GetTargetAuraState) then return nil end
    for _, g in ipairs(gates) do
        if g.t == "debuff" and g.neg == true and not g.op and g.id then
            local id = BlizzardAPI.GetDisplaySpellID(g.id)
            local active = id and DotTracker.GetTargetAuraState(id, g.refresh == true, readCache)
            if not BlizzardAPI.IsSecretValue(active) and active == true then return id end
        end
    end
    return nil
end

--- Record what holds a sunk entry back, for its icon's time left: a self-buff (its aura id and,
--- when known, the plain window), a totem slot, or a target debuff. See AuraClock.
function SpellQueue._NoteAuraClock(displayID, gates, readCache)
    if not AuraClock or BlizzardAPI.HasGamePick() then return end
    local g = Upkeep.ActiveBuffGate(gates, readCache, false)
    if g then
        AuraClock.HoldQueue(displayID, AuraClock.BUFF, g.id, g.dur)
        return
    end
    local slot = Upkeep.HeldTotemSlot(gates)
    if slot then
        AuraClock.HoldQueue(displayID, AuraClock.TOTEM, slot)
        return
    end
    local debuffID = Upkeep.HoldingDebuff(displayID, gates, readCache)
    if debuffID then
        AuraClock.HoldQueue(displayID, AuraClock.DEBUFF, debuffID)
        return
    end
    -- The aura this cast put on you (Bloodrage's rage over ten seconds, Recklessness), from the
    -- spell data: its time left while it runs. Asked by the cast's own window (an aura reading,
    -- then our cast time plus the aura's duration), not by an aura of the cast's id: Bloodrage's
    -- aura is a triggered spell with another id, so "is 2687 up" always read no.
    local seconds = SpellDB and SpellDB.GetSelfAuraSeconds and SpellDB.GetSelfAuraSeconds(displayID)
    local left = seconds and BlizzardAPI.GetBuffWindowRemaining
        and BlizzardAPI.GetBuffWindowRemaining(displayID, seconds)
    if type(left) == "number" and left > 0 then
        AuraClock.HoldQueue(displayID, AuraClock.BUFF, displayID, seconds)
    end
end

function Upkeep.CostsDrainingPower(spellID)
    if not (C_Spell and C_Spell.GetSpellPowerCost) then return false end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, spellID)
    if not ok or BlizzardAPI.IsSecretValue(costs) or type(costs) ~= "table" then return false end
    for i = 1, #costs do
        local c = costs[i]
        if not BlizzardAPI.IsSecretValue(c) and type(c) == "table" and not BlizzardAPI.IsSecretValue(c.type)
           and Upkeep.DRAINING_POWER[c.type] and not BlizzardAPI.IsSecretValue(c.cost)
           and type(c.cost) == "number" and c.cost > 0 then
            return true
        end
    end
    return false
end

--- End of a fight: a self-buff paid with a resource that drains out of combat (Battle Shout's
--- rage) cannot be cast before the next pull, so the leftover resource on a dying last target
--- is its cheap moment. Leads when affordable now and not already cast this fight.
function SpellQueue._StageFightEndRefresh(b, rotationList)
    lastCtx.fightEndRefreshID = nil
    if not (b.inCombat and b.ctxDying == true and BlizzardAPI.IsForever())
       or SpellQueue._rotationIsCustom or b.contextOrder == "off"
       or not (rotationList and RotationImport and RotationImport.GetEntry) then return end
    if not IsLiveAttackableTarget() then return end
    local fightAge = combatStartedAt and b.now and b.now - combatStartedAt
    if not fightAge then return end
    for _, source in ipairs(rotationList) do
        if type(source) == "number" and source > 0 then
            local id = BlizzardAPI.GetDisplaySpellID(source)
            local rec = id and RotationImport.GetEntry(id, b.simcCtx)
            local upkeep = false
            if rec and rec.gates then
                for _, g in ipairs(rec.gates) do
                    if Upkeep.IsUpkeepGate(g) then upkeep = true; break end
                end
            end
            -- Still up with more than the fight horizon left (seen out of combat or from our
            -- last cast): the next pull does not need it, so no GCD or rage goes to it now.
            -- Unknown time left keeps the refresh, as before.
            if upkeep and SpellQueue._BuffUpBeyondFight(rec.gates, categorizedAuraReads) then upkeep = false end
            if upkeep and not SpellQueue.IsSpellBlacklisted(id, b.blacklist)
               and PushbackRead(BlizzardAPI.IsSpellAvailable, id) == true
               and Upkeep.CostsDrainingPower(id) and not HeldByUserHold(id, id, true)
               and PushbackReady(id) then
                local age = BlizzardAPI.GetOwnCastAge and BlizzardAPI.GetOwnCastAge(id)
                local usable, notEnough = BlizzardAPI.IsSpellUsable(id, false)
                if (age == nil or age > fightAge) and usable == true and not notEnough then
                    local position
                    for i = 1, b.spellCount do
                        if b.recommendedSpells[i] == id then position = i; break end
                    end
                    sunkSet[id] = nil
                    PlaceQueueSpell(b, id, 1, position)
                    b.addedSpellIDs[id] = true
                    lastCtx.fightEndRefreshID = id
                    return
                end
            end
        end
    end
end

--- Stage G - burst-ready cue: emphasize a burst trigger only when a burst
--- window is actually CALLED FOR - inferred from Blizzard's recommendation
--- system, the only system that can read the secret in-combat context. The
--- signals, per trigger, evaluated against its own SimC burst condition
--- (positive buff-window gates - e.g. Feral's Berserk is gated on Tiger's Fury):
---   1) AC's pick IS the trigger                    -> glow position 1.
---   2) The trigger's window is up: plain self-buff probe, or revealed by the
---      pick's own gates when the aura is secret (pickWindows).
---   3) AC's pick IS the window opener (pick = Tiger's Fury while the trigger
---      needs the TF buff) - the window is about to exist.
--- A trigger whose SimC entry has NO window gate AND is not delegated is a
--- cast-on-cooldown CD by the data (Darkglare, DRW): ready-in-combat is its
--- window, negative gates still veto. A DELEGATED entry without a window gate
--- (Convoke: resource/state conditions we can't read) gets NO readiness cue -
--- its condition lives in state only AC can see, so the only signal left is
--- AC picking it (signal 1). USER-ADDED triggers are the exception: an explicit
--- custom list is intent, so those cue whenever ready (only their own active
--- window vetoes). The cued trigger surfaces at position 2 (promoted or
--- inserted) - never position 1, which stays AC's alone. In-combat only.
--- The wasted-cooldown guard (b.ctxDying) silences the whole stage: "press your
--- big cooldown" is the wrong shout at a lone mob that is about to fall over, and
--- a glow shouting it is more misleading than a tail position.
function SpellQueue._StageBurstCue(b)
    if not (b.inCombat and b.profile.burstCueGlow == true) or b.ctxDying then return end
    local blacklist, recommendedSpells = b.blacklist, b.recommendedSpells
    local addedSpellIDs, primarySpellID = b.addedSpellIDs, b.primarySpellID
    local simcCtx, pickWindows = b.simcCtx, b.pickWindows
    local spellCount = b.spellCount
    local triggers, triggerList = ResolveBurstTriggers()
    if triggers and triggerList then
        local pos1 = recommendedSpells[1]
        if pos1 and IsBurstTrigger(triggers, pos1) then
            -- Signal 1: Blizzard says press it. Glow, touch nothing.
            burstCueSpells[pos1] = true
            if primarySpellID and primarySpellID ~= pos1 then
                burstCueSpells[primarySpellID] = true
            end
        else
            local pos1Display = pos1 and BlizzardAPI.GetDisplaySpellID(pos1) or pos1
            for i = 1, #triggerList do
                local tid = triggerList[i]
                local display = BlizzardAPI.GetDisplaySpellID(tid) or tid
                -- Shared reader: any blacklist entry (full or 2+-only) AND an OFF
                -- situational set veto - the cue surfaces at position 2, which all
                -- cover. Reading the table raw here bypassed the set gate, so a
                -- switched-off cooldown was re-inserted the moment it came ready.
                if not SpellQueue.IsSpellBlacklisted(tid, blacklist)
                   and BlizzardAPI.IsSpellAvailable(display)
                   -- Off cooldown by the next press, as the queue reads readiness: a cue
                   -- for a cooldown ending during this GCD lands with the GCD, not mid-way.
                   and (not BlizzardAPI.IsSpellOnCooldown(display)
                        or SpellQueue._ReadyByNextPress(display) == true)
                   -- The game's own verdict on form / stealth / cast conditions. "Off
                   -- cooldown" is not "castable": Shadow Dance cannot be used from
                   -- stealth, and the cue was seating it anyway (at slot 1 with My List
                   -- Leads). Fails open - only a confirmed non-resource "no" blocks.
                   and not IsUnusableNonResource(display)
                   -- Berserk outside Cat or Bear Form: the form press comes first.
                   and not (RotationImport and RotationImport.NeedsOtherShape
                            and RotationImport.NeedsOtherShape(display))
                   -- ...and the tail's own verdict: held by the user, unaffordable, locked
                   -- out or gate-blocked entries were just sunk, so cueing them to slot 2
                   -- gave one spell two opposite answers in the same build.
                   and not sunkSet[display] then
                    local rec = RotationImport and RotationImport.GetEntry
                        and RotationImport.GetEntry(tid, simcCtx)
                    local called = false
                    if cachedBurstSource == "custom" then
                        -- Explicit intent: the user put this spell on the list,
                        -- so ready cues it; only its own running window vetoes.
                        called = not (rec and SimcNegativeBuffBlocks(rec.gates, b.auraReads))
                    elseif rec then
                        local gates = rec.gates
                        if HasPositiveBuffGate(gates) then
                            called = (SimcBuffWindowActive(gates, b.auraReads)
                                    or GateInPickWindows(gates, pickWindows)
                                    or TriggerWindowOpenerIsPick(gates, primarySpellID, pos1Display))
                                and not SimcNegativeBuffBlocks(gates, b.auraReads)
                        elseif not rec.delegated then
                            -- Unconditional by the data: SimC's own line is
                            -- "cast on cooldown".
                            called = not SimcNegativeBuffBlocks(gates, b.auraReads)
                        end
                        -- else: delegated with no window gate - condition
                        -- unreadable, wait for AC to pick it (signal 1).
                    end
                    if called then
                        -- Locate in the assembled queue: promote to position 2,
                        -- or insert there when AC's rotation list omits it.
                        local at, atSid
                        for p = 2, spellCount do
                            local s = recommendedSpells[p]
                            if s == display or s == tid then at, atSid = p, s break end
                        end
                        if at then
                            PlaceQueueSpell(b, atSid, 2, at)
                            burstCueSpells[atSid] = true
                        else
                            -- ponytail: on a full queue the last icon falls off -
                            -- the cue outranks the lowest-priority tail slot.
                            local insertAt = (spellCount >= 1) and 2 or 1
                            PlaceQueueSpell(b, display, insertAt)
                            spellCount = b.spellCount
                            addedSpellIDs[tid] = true
                            addedSpellIDs[display] = true
                            burstCueSpells[display] = true
                        end
                        break
                    end
                end
            end
        end
    end
    b.spellCount = spellCount
end

--- Safe Lead: put an ability the GAME has given evidence for into slot 1, while the
--- game is waiting. Deliberately the narrowest version of the rule - only over a WAIT,
--- never over a real recommendation - because a wait costs nothing to displace and a
--- recommendation does. The evidence classes that survive a wait are the two that
--- cannot be pooling: an ability the game never offers at all, and one sitting on
--- capped charges. SafeLeadCandidate does the judging, including the strict reading of
--- every gate; this only decides whether to ask and then performs the swap.
---
--- The wait icon rides down to slot 2 rather than being dropped, the same way the
--- gap-closer injection leaves it, so the player still sees that the assist wants to
--- wait. It wears no glow there: the renderer never highlights a WAIT icon.
local safeLeadID
function SpellQueue._ApplySafeLead(b)
    safeLeadID = nil
    if b.foreverWaiting or b.efficiencyWaiting then return end
    if b.leadMode ~= "safe" then return end
    -- A wait reaches slot 1 in TWO shapes: our sentinel, when the engine answered
    -- nothing at all, and the engine's own passive placeholder, which _StagePrimary
    -- passes through as an ordinary pick so the renderer can draw its watch icon.
    -- Recognising only the first made this fire far more rarely than intended.
    local slot1 = lastSpellIDs[1]
    local waiting = slot1 == SpellQueue.WAIT_SENTINEL
        or (BlizzardAPI.IsWaitPlaceholder and BlizzardAPI.IsWaitPlaceholder(slot1))
    if not waiting or #lastSpellIDs < 2 then return end
    local id = SpellQueue.SafeLeadCandidate()
    if not id then return end
    for i = #lastSpellIDs, 1, -1 do
        if lastSpellIDs[i] == id then table.remove(lastSpellIDs, i) end
    end
    table.insert(lastSpellIDs, 1, id)
    safeLeadID = id
    displacedPrimary[slot1] = true
end

--- Did the safe-lead swap put this spell into slot 1 on the last build? Diagnostics only:
--- the pick log marks it. What the player sees of the swap is the WAIT icon in slot 2.
function SpellQueue.IsSafeLead(spellID)
    return safeLeadID ~= nil and spellID == safeLeadID
end

--- Forever: put WAIT in slot 1 when nothing in the queue is worth pressing now, or when the
--- running weapon attack beats every spell.
function SpellQueue._StageForeverWait(b)
    local queue = b.recommendedSpells
    SpellQueue._waitSpell = nil
    -- A running weapon that out-damages every spell led the queue: keep attacking, unless a
    -- queued next-swing attack is in progress. A later stage that changed the lead stands.
    if b.toggleLeadWait and queue[1] == b.toggleLeadNext then
        for at = 1, b.spellCount do
            local id = queue[at]
            if type(id) == "number" and id > 0 and SpellDB.NEXT_SWING_SPELLS
               and SpellDB.NEXT_SWING_SPELLS[id] and BlizzardAPI.RunningAutoSwing(id) == 0 then
                for i = at, 2, -1 do queue[i] = queue[i - 1] end
                queue[1] = id
                return
            end
        end
        -- This build's forecast (_StageNextPress) keeps slot 2 behind the wait when it will
        -- lead over the weapon once ready; otherwise it follows the spell it was judged against.
        local nextID = b.nextPressID
        if nextID and queue[2] == nextID and SpellQueue._SpellBeatsWeapon
           and SpellQueue._SpellBeatsWeapon(nextID, b) ~= false then
            queue[1], queue[2] = nextID, queue[1]
        end
        PlaceQueueSpell(b, SpellQueue.WAIT_SENTINEL, 1)
        b.foreverWaiting = true
        SpellQueue._waitSpell = b.weaponFillerID
        return
    end
    if not b.foreverWaitEligible then return end
    if b.spellCount == 0 and not (b.droppedToggle and b.inCombat) then return end
    if not b.inCombat and not b.automaticBurstHeld and not IsLiveAttackableTarget() then return end
    -- A charge in flight (SpellQueue._LandingInFlight): the swing starts on arrival, so any lead,
    -- a next-swing attack included, keeps slot 1 with its tint instead of a wait.
    if b.landingMelee then return end
    -- A queued next-swing attack (Heroic Strike) is in progress: it keeps slot 1 with its swing
    -- timer instead of a wait.
    local lead = queue[1]
    if type(lead) == "number" and lead > 0 and SpellDB.NEXT_SWING_SPELLS
       and SpellDB.NEXT_SWING_SPELLS[lead] and BlizzardAPI.RunningAutoSwing(lead) == 0 then
        return
    end
    -- While closing the distance (before the pull, or a gap closer still in flight short of
    -- melee) only a next-swing lead (Heroic Strike) waits: pressing it early just queues onto
    -- a swing that has not started. Any other lead keeps slot 1 with its own range or
    -- usability tint, so the player is ready to press it on arrival.
    local closing = not b.inCombat
        or (b.ctxOutOfMelee and cachedGapCloserEngine ~= nil
            and cachedGapCloserEngine.InFlight ~= nil and cachedGapCloserEngine.InFlight())
    if closing then
        if not (lead and lead > 0 and SpellDB.NEXT_SWING_SPELLS and SpellDB.NEXT_SWING_SPELLS[lead]) then
            return
        end
    end
    -- A later injection (such as the burst cue) can supply an actionable spell.
    for i = 1, b.spellCount do
        if not sunkSet[queue[i]] then return end
    end
    -- This build's forecast (_StageNextPress: the opener on the next target) keeps slot 2
    -- behind the wait.
    if b.nextPressID and queue[2] == b.nextPressID then queue[1], queue[2] = queue[2], queue[1] end
    local count = math.min(b.spellCount + 1, b.maxIcons)
    for i = count, 2, -1 do queue[i] = queue[i - 1] end
    queue[1] = SpellQueue.WAIT_SENTINEL
    b.spellCount = count
    b.foreverWaiting = true
    -- Nothing to press while a toggle attack that left the queue keeps running: the wait
    -- stands for that attack (see SpellQueue.GetWaitSpell), the running weapon filler included
    -- (every spell unaffordable while the wand runs: the commonest "keep wanding").
    local standsFor = b.droppedToggleID
    if not standsFor and b.weaponFillerRunning then standsFor = b.weaponFillerID end
    SpellQueue._waitSpell = standsFor
end

--- Stage H - finalize: blank-episode bookkeeping, pet-summon and buff-alternative dedup, the
--- copy into lastSpellIDs (the shared return buffer), then the Safe Lead swap and Attack's key.
function SpellQueue._StageFinalize(b)
    local spellCount, recommendedSpells = b.spellCount, b.recommendedSpells
    if spellCount == 0 then
        local precombatEngine = LibStub("JustAC-PrecombatEngine", true)
        for i = #lastSpellIDs, 1, -1 do
            local id = lastSpellIDs[i]
            if SpellQueue.ResolvePetRecoveryPick(id, b.blacklist) ~= id
               or (precombatEngine and precombatEngine.IsPreparationFamilySatisfied
                   and precombatEngine.IsPreparationFamilySatisfied(id))
               or (not b.inCombat and SpellDB and SpellDB.PREPARATION_BUFF_MEMBERS
                   and SpellDB.PREPARATION_BUFF_MEMBERS[id]
                   and precombatEngine and precombatEngine.IsOfferedNow
                   and precombatEngine.IsOfferedNow(id, b.profile)) then
                table.remove(lastSpellIDs, i)
            end
        end
    end
    -- When Blizzard returns no spells (e.g. target out of range OOC) but
    -- visibility conditions passed, preserve the previous queue so the frame
    -- stays visible with stale icons instead of hiding entirely.
    if spellCount == 0 and #lastSpellIDs == 0 then
        -- Nothing built AND nothing to fall back on: the frame really does go away here.
        SpellQueue.NoteQueueBlank("build produced no spells and no previous queue to hold")
    end
    if spellCount > 0 then
        blankActive = false   -- icons are back: the next blank starts a new episode
        wipe(lastSpellIDs)
        -- Pet summons are ALTERNATIVES, so only the first survives. Every summon you know is
        -- individually non-redundant while you have no pet out, and the per-spell filter is
        -- stateless, so nothing upstream can notice they are the same decision offered three
        -- times (measured: Felguard, Imp and Felhunter queued together on a petless Warlock).
        -- Done here rather than in the filter because "is one already queued" is a property of
        -- the queue, not of the spell. Keeping the FIRST preserves the engine's own pick.
        local haveSummon = false
        local preparationFamilies = SpellQueue._preparationFamilies   -- pooled, below
        wipe(preparationFamilies)
        -- Attack behind a lead whose own button starts melee (/startattack in its macro) is the
        -- same press: pressing the lead starts the swing. Attack as the lead is a real choice,
        -- and so is Attack behind a sunk lead (unaffordable or waiting): that lead is not the
        -- button to press, so Attack keeps its place.
        local lead = recommendedSpells[1]
        local leadStartsAttack = lead ~= nil and lead ~= AUTO_ATTACK_SPELL and lead > 0
            and not sunkSet[lead]
            and ActionBarScanner ~= nil and ActionBarScanner.SpellPressStartsAttack ~= nil
            and ActionBarScanner.SpellPressStartsAttack(lead)
        for i = 1, spellCount do
            local sid = recommendedSpells[i]
            local isSummon = RedundancyFilter and RedundancyFilter.IsPetSummonSpell
                and RedundancyFilter.IsPetSummonSpell(sid)
            local family = SpellDB and SpellDB.PREPARATION_BUFF_MEMBERS
                and SpellDB.PREPARATION_BUFF_MEMBERS[sid]
            if family and family.form then family = nil end
            -- Missing-only buff alternatives are also one decision, not successive casts.
            if (isSummon and haveSummon) or (family and preparationFamilies[family])
               or (leadStartsAttack and i > 1 and sid == AUTO_ATTACK_SPELL) then
                -- skip: a second way to solve a problem already solved at position 1
            else
                if isSummon then haveSummon = true end
                if family then preparationFamilies[family] = true end
                lastSpellIDs[#lastSpellIDs + 1] = sid
            end
        end
    end
    -- Last, so the candidate judges the finished queue.
    SpellQueue._ApplySafeLead(b)
    SpellQueue._NoteAttackKeySpell()
end
SpellQueue._preparationFamilies = {}   -- scratch for _StageFinalize, wiped per build

-- Attack's key, decided once per build from the finished queue, so the player stays on the
-- rotation's keys. In order: the first other queued ability whose bound button starts melee
-- (/startattack in its macro), ready or not; the first queued ability that starts auto attack by
-- itself (SpellDB.StartsAutoAttack: Maul, Claw, Sinister Strike), a key needing no modifier first;
-- and, before a form the queue asks for, the key that shifts into it and then casts such an
-- ability (SpellQueue.GetShiftAttackKey).
function SpellQueue._NoteAttackKeySpell()
    SpellQueue._attackKeySpell, SpellQueue._attackKeyLabel = nil, nil
    if not (ActionBarScanner and ActionBarScanner.SpellPressStartsAttack and ActionBarScanner.GetSpellHotkey) then
        return
    end
    local hasAttack = false
    for i = 1, #lastSpellIDs do
        if lastSpellIDs[i] == AUTO_ATTACK_SPELL then hasAttack = true; break end
    end
    if not hasAttack then return end
    for i = 1, #lastSpellIDs do
        local id = lastSpellIDs[i]
        if id ~= AUTO_ATTACK_SPELL and id > 0 and ActionBarScanner.SpellPressStartsAttack(id)
           and ActionBarScanner.GetSpellHotkey(id) ~= "" then
            SpellQueue._attackKeySpell = id
            return
        end
    end
    if not (SpellDB and SpellDB.StartsAutoAttack) then return end
    for i = 1, #lastSpellIDs do
        local id = lastSpellIDs[i]
        if id ~= AUTO_ATTACK_SPELL and id > 0 and SpellDB.StartsAutoAttack(id) then
            local key = ActionBarScanner.GetSpellHotkey(id)
            if key ~= "" then
                SpellQueue._attackKeySpell = SpellQueue._attackKeySpell or id
                local exact = ActionBarScanner.GetNormalizedHotkey and ActionBarScanner.GetNormalizedHotkey(key)
                if not (exact and exact:find("-", 2, true)) then
                    SpellQueue._attackKeySpell = id
                    return
                end
            end
        end
    end
    if SpellQueue._attackKeySpell or not SpellQueue.GetShiftAttackKey then return end
    for i = 1, #lastSpellIDs do
        local id, key = SpellQueue.GetShiftAttackKey(lastSpellIDs[i])
        if id then
            SpellQueue._attackKeySpell, SpellQueue._attackKeyLabel = id, key
            return
        end
    end
end

--- The running toggle attack (wand, Auto Shot, Attack) that slot 1's wait stands for: "keep
--- attacking, press nothing". nil for any other wait. The queue itself still holds the wait;
--- this only tells the display which attack is doing the work, so it can show that attack's
--- icon with the wait tag instead of a bare timer the moment the attack is switched on.
function SpellQueue.GetWaitSpell()
    return SpellQueue._waitSpell
end

--- The queued spell whose key Attack shows, or nil for Attack's own key.
--- @return number|nil spellID, string|nil label the key when it is not the spell's own
function SpellQueue.GetAttackKeySpell()
    return SpellQueue._attackKeySpell, SpellQueue._attackKeyLabel
end

--- Stage D - rotation-source resolution: the cached positions-2+ list (user
--- custom queue or Blizzard's rotation), with the setup skip, and Always Show pin
--- and Hold Until dial resolution on list change.
function SpellQueue._StageResolveSource(b)
    -- Positions 2+: rotation spells, cached until InvalidateRotationCache().
    -- Custom Queue: if enabled for this spec, use user-defined spell list instead.
    if not cachedRotationList then
        local useCustom = false
        if cachedAddon and cachedAddon.db and cachedAddon.db.profile then
            -- The list is re-read on every invalidation, a talent change among them: a tree
            -- the player has not built a list for yet gets its copy here, before the read.
            local profile = cachedAddon.db.profile
            local cq
            if SpellDB and SpellDB.GetCustomList then
                SpellDB.EnsureCustomList(profile)
                cq = SpellDB.GetCustomList(profile)
            end
            if cq and cq.enabled and cq.spells and #cq.spells > 0 then
                -- Copy the user's custom spell list as the rotation source.
                -- Variant normalization: a stored ID the player doesn't literally know
                -- (talent swapped away, or an override ID captured under another build)
                -- would silently fail IsSpellAvailable and vanish from the queue.
                -- ResolveKnownSpellID picks the first KNOWN form (stored/override/base);
                -- never write back - the user's stored list stays theirs.
                cachedRotationList = {}
                wipe(formEntryBase)
                for i, sid in ipairs(cq.spells) do
                    -- A transform FORM listed by itself (Coup de Grace above a plain
                    -- Eviscerate) stays the form: rewriting it to its base, as the generic
                    -- resolver below would, put the base at the higher position permanently -
                    -- the opposite of why someone lists a form. It is live only while its
                    -- button is showing it; see the form check in the assembly loop.
                    -- Decided from the transform table alone, never from "is the form known":
                    -- that answer can flip to true while the transform is up and is cached,
                    -- which would make the entry's nature depend on when the list was built.
                    local formBase = sid and sid > 0 and SpellDB and SpellDB.GetTransformBase
                        and SpellDB.GetTransformBase(sid)
                    if formBase then
                        formEntryBase[sid] = formBase
                    elseif sid and sid > 0 and BlizzardAPI.ResolveKnownSpellID then
                        local known = BlizzardAPI.ResolveKnownSpellID(sid)
                        if known then sid = known end
                    end
                    cachedRotationList[i] = sid
                end
                useCustom = true
            end
        end
        if not useCustom and BlizzardAPI.GetRotationSpells then
            wipe(formEntryBase)   -- form entries are a custom-list concept
            cachedRotationList = BlizzardAPI.GetRotationSpells()
        end
        SpellQueue._rotationIsCustom = useCustom
        -- Setup skip: identical list from the same source with no full invalidation
        -- pending means the Always Show pins and Hold Until dials resolved below are
        -- already correct (see rotationSetupForced above).
        local newList = cachedRotationList
        local sameSetup = newList ~= nil
            and not rotationSetupForced
            and lastSetupUseCustom == useCustom
            and #lastSetupList == #newList
        if sameSetup then
            for i = 1, #newList do
                if lastSetupList[i] ~= newList[i] then sameSetup = false; break end
            end
        end
        if not sameSetup then
        rotationSetupForced = false
        lastSetupUseCustom = useCustom
        wipe(lastSetupList)
        if newList then
            for i = 1, #newList do lastSetupList[i] = newList[i] end
        end
        -- Resolve Always Show pins once per list rebuild (cold): the pin lives
        -- on the user's STORED id, but queue entries may be normalized to a
        -- known variant and gap-closer marks carry base+override forms - key
        -- the set by every form so hot-path checks are one table read. The
        -- options setter invalidates this cache on toggle; at worst one build
        -- (0.03-0.05s) sees the previous pin state.
        wipe(pinnedAlwaysShow)
        wipe(maxChargeGated)
        wipe(holdPoints)
        wipe(holdPctVal)
        wipe(holdPctType)
        local pinStore = cachedAddon and cachedAddon.db and cachedAddon.db.profile
            and cachedAddon.db.profile.defensives
            and cachedAddon.db.profile.defensives.spellSettings
        if pinStore then
            -- One pass, two sets: both settings live on the user's STORED id and both
            -- are read per-entry on the hot path, so each resolves to every ID form here.
            local function markForms(set, id, v)
                if v == nil then v = true end
                set[id] = v
                local disp = BlizzardAPI.GetDisplaySpellID and BlizzardAPI.GetDisplaySpellID(id)
                if disp then set[disp] = v end
                local base = BlizzardAPI.ResolveBaseSpellID and BlizzardAPI.ResolveBaseSpellID(id)
                if base then set[base] = v end
                local known = BlizzardAPI.ResolveKnownSpellID and BlizzardAPI.ResolveKnownSpellID(id)
                if known then set[known] = v end
                -- Forever ranks: a pin set on one rank holds for the rank the bar shows now.
                local chain = RotationImport and RotationImport.RankChain(id)
                if chain then for _, r in ipairs(chain) do set[r] = v end end
            end
            for id, ss in pairs(pinStore) do
                if ss and type(id) == "number" and id > 0 then
                    if ss.alwaysShow == true then markForms(pinnedAlwaysShow, id) end
                    -- Hold Until dials apply ONLY while the custom queue is the rotation
                    -- source; a stale key must never demote a spell with no live control
                    -- behind it. Both places that set them - the custom-queue rows and the
                    -- Overrides card - grey out under the same condition.
                    -- (alwaysShow needs no such guard: it only ever adds visibility, so a
                    -- stale one is harmless.)
                    if useCustom then
                        -- holdMode: "charged" | "pts:N" | "pct:N". The legacy
                        -- holdUntilCharged boolean still reads as "charged" so old
                        -- profiles keep working; the dial rewrites it on next touch.
                        local mode = ss.holdMode
                        if mode == nil and ss.holdUntilCharged == true then mode = "charged" end
                        if mode == "charged" then
                            markForms(maxChargeGated, id)
                        elseif type(mode) == "string" then
                            local kind, n = mode:match("^(%a+):(%d+)$")
                            n = tonumber(n)
                            if kind == "pts" and n and n > 0 then
                                markForms(holdPoints, id, n)
                            elseif kind == "pct" and n and n > 0 and n < 100 then
                                -- Gate power type from the spell's own cost row; no
                                -- continuous cost -> dial inert (fail-open).
                                local hk, pt = SpellQueue.GetHoldResource(id)
                                if hk == "pct" and pt then
                                    markForms(holdPctVal, id, n)
                                    markForms(holdPctType, id, pt)
                                end
                            end
                        end
                    end
                end
            end
        end
        end  -- if not sameSetup
    end
end

--- Stage B - gap-closer injection: promote a gap closer to position 1 when the
--- target is out of melee range, and suppress gap closers from the rotation
--- tail (a user's Always Show pin beats the suppression).
function SpellQueue._StageGapCloser(b)
    -- Resolve late-bound engine refs here, the first per-build user (they load
    -- after SpellQueue in the TOC; resolved once, then cached). Stage D's
    -- custom-queue lookup relies on cachedAddon being resolved by this point.
    if not cachedAddon then cachedAddon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true) end
    if not cachedGapCloserEngine then cachedGapCloserEngine = LibStub("JustAC-GapCloserEngine", true) end
    SpellQueue._closerShift = nil
    if b.spellCount >= b.maxIcons then return end
    if not (cachedGapCloserEngine and cachedGapCloserEngine.GetGapCloserSpell and cachedAddon) then return end
    local spellCount = b.spellCount
    local recommendedSpells, addedSpellIDs = b.recommendedSpells, b.addedSpellIDs
    local primarySpellID = b.primarySpellID

    local pos1Display = recommendedSpells[1]
    local pos1IsGapCloser, pickIsGapCloser = false, false
    if cachedGapCloserEngine.IsGapCloserSpell then
        -- My List Leads: the AC pick is adviser-only and NOT at slot 1, so it must
        -- not suppress our injection - AC picks the gap closer exactly when the
        -- target is out of range, which is exactly when the slot needs filling.
        pickIsGapCloser = (primarySpellID
                and cachedGapCloserEngine.IsGapCloserSpell(cachedAddon, primarySpellID)) or false
        pos1IsGapCloser = (not (b.leadMode == "mylist") and pickIsGapCloser)
            or (pos1Display and pos1Display ~= primarySpellID and cachedGapCloserEngine.IsGapCloserSpell(cachedAddon, pos1Display))
    end

    local injected = false
    if not pos1IsGapCloser then
        local gcSpell, gcBase, shiftFor, shiftKey = cachedGapCloserEngine.GetGapCloserSpell(cachedAddon, addedSpellIDs)
        -- My List Leads: the slot still needs filling, but WHICH closer is the game's call
        -- when it has made one. Our engine takes the first ready entry in list order, and
        -- that put Shadowstep (a cooldown) over the Shadowstrike the game was picking from
        -- stealth (free). Only when we would inject anyway - so a closer the game picks for
        -- its damage, in melee, never wears the gap-closer glow.
        if gcSpell and (b.leadMode == "mylist") and pickIsGapCloser
           and not SpellQueue.IsSpellBlacklisted(primarySpellID, b.blacklist, true) then
            gcSpell, gcBase = primarySpellID, nil
        end
        -- One that only moves the player (Dash, Sprint) is not offered while the enemy just pulled
        -- runs in, and before a pull may yet follow an attack the list names later: one more slot
        -- until then (_StageReachingPull gives it back).
        if gcSpell and not BlizzardAPI.HasGamePick() and not SpellQueue._rotationIsCustom
           and not (SpellDB.LandsAtTarget and SpellDB.LandsAtTarget(shiftFor or gcSpell)) then
            if SpellQueue._EnemyRunsIn(b.now) then
                gcSpell = nil
            else
                b.movingCloser = gcSpell
                b.maxIcons = b.maxIcons + 1
            end
        end
        if gcSpell then
            local gcDisplay = BlizzardAPI.GetDisplaySpellID(gcSpell)
            -- The wait sentinel rides this shift to position 2 ON PURPOSE: the gap
            -- closer takes slot 1 (it is the actionable move), while the wait icon
            -- stays visible so the player still sees the assist wants to wait.
            if spellCount >= 1 then
                if pos1Display then displacedPrimary[pos1Display] = true end
                if primarySpellID and primarySpellID ~= pos1Display then
                    displacedPrimary[primarySpellID] = true
                end
                for i = spellCount, 1, -1 do
                    recommendedSpells[i + 1] = recommendedSpells[i]
                end
            end
            recommendedSpells[1] = gcSpell
            -- A stance press whose key then casts the closer: shown as the closer (GetShiftFace).
            if shiftFor then SpellQueue._closerShift = { form = gcSpell, id = shiftFor, key = shiftKey } end
            spellCount = spellCount + 1
            addedSpellIDs[gcSpell] = true
            addedSpellIDs[gcDisplay] = true
            if gcBase and gcBase ~= gcSpell then
                addedSpellIDs[gcBase] = true
            end
            syntheticProcs[gcSpell] = true
            syntheticProcs[gcDisplay] = true
            injected = true
        end
    end

    -- My List Leads: the game's pick is not at slot 1, it is an entry of the list like any
    -- other. When it is a closer picked for its damage (Shadowstrike in melee - nothing was
    -- injected), suppressing it below would take it off the screen entirely.
    local keepPick = (b.leadMode == "mylist") and pickIsGapCloser and not injected
    local keepPickDisplay = keepPick and BlizzardAPI.GetDisplaySpellID(primarySpellID) or nil

    -- Suppress gap-closers from rotation list - our injection controls placement.
    -- (MarkGapCloserSpellIDs is a no-op while gap-closers are disabled.) Marks go
    -- through a scratch set so a user's Always Show pin can beat the suppression:
    -- a pinned gap-closer stays visible in the queue AND still injects at slot 1
    -- when the target leaves melee range. pinnedAlwaysShow carries every ID form,
    -- so this is a pure table read per marked spell.
    if cachedGapCloserEngine.MarkGapCloserSpellIDs then
        wipe(gcSuppressScratch)
        cachedGapCloserEngine.MarkGapCloserSpellIDs(cachedAddon, gcSuppressScratch)
        for sid in pairs(gcSuppressScratch) do
            if not pinnedAlwaysShow[sid]
               and not (keepPick and (sid == primarySpellID or sid == keepPickDisplay)) then
                addedSpellIDs[sid] = true
            end
        end
    end

    b.spellCount = spellCount
end

-- The game never recommends a redundant spell, so its pick expires the redundancy filter's
-- "buff still up" memory (cooldowns keep no local memory to expire).
local function NotePick(id)
    if RedundancyFilter and RedundancyFilter.NoteSpellRecommended then
        RedundancyFilter.NoteSpellRecommended(id)
    end
end

function SpellQueue.ResolvePetRecoveryPick(pick, blacklist)
    local isSummon = RedundancyFilter and RedundancyFilter.IsPetSummonSpell
        and RedundancyFilter.IsPetSummonSpell(pick)
    if not isSummon then return pick end
    local status = BlizzardAPI.GetPetStatus()
    if status == "alive" then return nil end
    local usable, noResources = BlizzardAPI.IsSpellUsable(pick, true)
    local blocked = usable == false and noResources == false
    if status ~= "dead" and not blocked then return pick end
    local DE = LibStub("JustAC-DefensiveEngine", true)
    local addon = BlizzardAPI.GetAddon()
    local list = DE and addon and DE.GetClassSpellList(addon, "petRezSpells")
    local hasRevive = false
    for _, id in ipairs(list or {}) do
        if RedundancyFilter.IsPetReviveSpell and RedundancyFilter.IsPetReviveSpell(id) then
            hasRevive = true
            if not SpellQueue.IsSpellBlacklisted(id, blacklist, true)
                and BlizzardAPI.IsSpellAvailable(id) then
                local display = BlizzardAPI.GetDisplaySpellID(id)
                local canCast, lacksPower = BlizzardAPI.IsSpellUsable(display, false)
                if canCast == true and lacksPower ~= true and BlizzardAPI.IsSpellReady(display) then
                    return display
                end
            end
        end
    end
    if not hasRevive and not blocked then return pick end
    return nil
end

--- Stage A - position 1: the pick expires stale "buff still up" memory, then goes in with
--- caster/pet/blacklist awareness plus the highlight-lookahead fallback; no pick in combat
--- reserves the slot for WAIT.
function SpellQueue._StagePrimary(b)
    local profile, primarySpellID = b.profile, b.primarySpellID
    local blacklist, addedSpellIDs = b.blacklist, b.addedSpellIDs
    local recommendedSpells = b.recommendedSpells
    local precombatEngine = LibStub("JustAC-PrecombatEngine", true)

    -- "My List Leads" (always the mode on Forever, see LeadMode): the list owns slot 1
    -- as well. On Retail the AC pick is still FETCHED and threaded through the build -
    -- context inference, burst-cue signals, and the stale-buff expiry keep consuming
    -- it - it just stops being displayed or claiming a slot, so the first eligible list
    -- entry surfaces at position 1. The game's wait is skipped with it; on Forever
    -- _StageForeverWait decides later whether a wait leads instead.
    local leadMode = SpellQueue.LeadMode(profile)
    local myListLeads = leadMode == "mylist"
    b.leadMode = leadMode

    -- Consume AC's pick as evidence that its buff is gone (NotePick), so a stale "already
    -- active" record can't keep filtering this spell in later builds. Pet recovery is
    -- rechecked before display: Call Pet can remain the pick while the pet needs Revive Pet.
    if primarySpellID and primarySpellID > 0 then
        NotePick(primarySpellID)
        local primaryDisplay = BlizzardAPI.GetDisplaySpellID(primarySpellID)
        if primaryDisplay ~= primarySpellID then NotePick(primaryDisplay) end
    end

    if myListLeads then
        -- Slot 1 belongs to the list (or the gap-closer injection); the AC pick
        -- was consumed above as adviser and is deliberately not inserted.
    elseif primarySpellID and primarySpellID > 0 then
        -- Retail only: with no game pick (Forever) LeadMode is always "mylist".
        -- Caster filler treats a melee/form pick like a blacklisted one: the
        -- highlight lookahead below supplies AC's next-best suggestion.
        local casterSuppressed = SpellQueue.IsCasterSuppressedPick(primarySpellID, profile)
        local petPick = SpellQueue.ResolvePetRecoveryPick(primarySpellID, blacklist)
        local displaySpellID
        if petPick then displaySpellID = ClaimSpellID(petPick, addedSpellIDs) end
        if displaySpellID
           and not casterSuppressed
           and not (precombatEngine and precombatEngine.IsPreparationFamilySatisfied
                    and precombatEngine.IsPreparationFamilySatisfied(displaySpellID))
           and not (not b.inCombat and precombatEngine and precombatEngine.IsOfferedNow
                    and precombatEngine.IsOfferedNow(displaySpellID, profile))
           and not SpellQueue.IsSpellBlacklisted(primarySpellID, blacklist, true) then
            b.spellCount = b.spellCount + 1
            recommendedSpells[b.spellCount] = displaySpellID
        else
            -- Undo claim if blacklisted
            if displaySpellID then
                addedSpellIDs[primarySpellID] = nil
                addedSpellIDs[displaySpellID] = nil
            end
            -- Highlight-mode lookahead: if the blacklisted spell is hidden from
            -- action bars (removed or behind a modifier macro), Blizzard's
            -- visible-button-only mode may return the next rotation spell instead.
            if BlizzardAPI.GetHighlightCastSpell then
                local hlSpellID = BlizzardAPI.GetHighlightCastSpell()
                if hlSpellID and hlSpellID > 0
                   and hlSpellID ~= primarySpellID
                   and not (precombatEngine and precombatEngine.IsPreparationFamilySatisfied
                            and precombatEngine.IsPreparationFamilySatisfied(hlSpellID))
                   and not (not b.inCombat and precombatEngine and precombatEngine.IsOfferedNow
                            and precombatEngine.IsOfferedNow(hlSpellID, profile))
                   and not SpellQueue.IsCasterSuppressedPick(hlSpellID, profile)
                   and not SpellQueue.IsSpellBlacklisted(hlSpellID, blacklist, true) then
                    local hlPetPick = SpellQueue.ResolvePetRecoveryPick(hlSpellID, blacklist)
                    local hlDisplay
                    if hlPetPick then hlDisplay = ClaimSpellID(hlPetPick, addedSpellIDs) end
                    if hlDisplay then
                        b.spellCount = b.spellCount + 1
                        recommendedSpells[b.spellCount] = hlDisplay
                    end
                end
            end
        end
    else
        -- WAIT: the assist is running but deliberately recommends nothing - the engine
        -- shows the watch icon on its own button and GetNextCastSpell answers nil.
        -- Slot 1 is BLIZZARD'S SLOT: without this reservation the ranked tail shifted
        -- up one and our own pick wore the primary glow (user-reported: base Moonfire
        -- surfacing on a Feral during wait - known to every druid, uncastable in form).
        -- Combat-gated: out of combat a nil pick legitimately means "no demand", and
        -- the precombat/tail content owns the queue as it always has.
        if b.inCombat and BlizzardAPI.IsAssistedCombatAvailable
           and BlizzardAPI.IsAssistedCombatAvailable() then
            b.spellCount = 1
            b.recommendedSpells[1] = SpellQueue.WAIT_SENTINEL
        end
    end
end

function SpellQueue.GetCurrentSpellQueue()
    local profile = BlizzardAPI.GetProfile()
    if not profile or profile.isManualMode then
        return lastSpellIDs or {}
    end

    -- Channel-hold: while channeling, the current suggestion IS being executed - rebuilding
    -- mid-channel only flickers the queue as the engine's pick churns. Freeze CONTENT here,
    -- at the single source every caller shares, so rendering keeps running and the channel
    -- grey-out/fill actually paints. (This hold used to live in the main loop, where it
    -- skipped the whole render pass - the channeled spell then still LOOKED available.)
    -- Own-channel info is plain in combat (validated 2026-07-24).
    if BlizzardAPI.IsPlayerChanneling and BlizzardAPI.IsPlayerChanneling() then
        -- Town Mode's speed ability is not what the player is casting: no Sprint through a fishing
        -- cast. Fishing itself stays.
        if SpellQueue._EndInserts then SpellQueue._EndInserts(lastSpellIDs, true) end
        return lastSpellIDs or {}
    end

    local now = GetTime()
    -- Compute inCombat once; reused for both the throttle interval and all visibility checks below.
    -- Internal safety throttle - main loop in JustAC.lua is the primary rate limiter
    -- (CVar-driven, min 0.03s in combat, 0.1s out of it).  Neither value is above the
    -- loop's minimum interval, so SpellQueue never bottlenecks the caller.
    local inCombat = UnitAffectingCombat("player")
    local throttleInterval = inCombat and 0.03 or 0.05

    if now - lastQueueUpdate < throttleInterval then
        return lastSpellIDs or {}
    end
    
    local queueVisible, hiddenReason = EvaluateQueueVisibility(profile, inCombat)
    if not queueVisible then
        if #lastSpellIDs > 0 then SpellQueue.NoteQueueBlank(hiddenReason) end
        lastShouldShowQueue = false
        lastQueueUpdate = now
        -- Clear situation memory here too: with combat-only visibility this early
        -- return is the only path that runs OOC.
        if not inCombat then
            SpellQueue._ClearSituationMemory()
        end
        wipe(lastSpellIDs)
        return lastSpellIDs
    end

    -- All visibility conditions passed: queue should be shown.
    lastShouldShowQueue = true
    lastQueueUpdate = now
    if SpellQueue._FormSettling then
        if #lastSpellIDs > 0 and SpellQueue._FormSettling(now) then return lastSpellIDs end
        SpellQueue._NoteBuildForm()
    end
    if profile.debugMode then
        if spellQueueBuildCount == 0 then
            spellQueueResetTime = now
        end
        spellQueueBuildCount = spellQueueBuildCount + 1
    end

    wipe(filterResultCache)
    wipe(rotationFilterCache)
    if BlizzardAPI.ClearProcCache then BlizzardAPI.ClearProcCache() end

    local bypassProcs = BlizzardAPI.IsProcFeatureAvailable
        and not BlizzardAPI.IsProcFeatureAvailable() or false
    local blacklist = GetBlacklistTable()

    wipe(recommendedSpells)
    wipe(addedSpellIDs)
    wipe(syntheticProcs)
    wipe(displacedPrimary)
    wipe(burstCueSpells)
    wipe(cooldownSpells)
    wipe(sunkSet)
    wipe(unavailableTier)
    wipe(SpellQueue._waitRank)
    wipe(SpellQueue._cooldownRank)
    wipe(SpellQueue._placedRank)
    wipe(SpellQueue._procRank)
    if queueProbeEnabled then
        wipe(queueProbeEntries)
    end
    local maxIcons = SpellQueue.GetEffectiveMaxIcons(profile)

    -- Per-build context: pooled, wiped, threaded through the build stages.
    -- Stages read their inputs from b and mutate it (b.spellCount especially).
    local b = SpellQueue._b
    wipe(b)
    b.profile, b.blacklist, b.inCombat, b.now = profile, blacklist, inCombat, now
    -- Between pulls: out of combat, or still in combat with no live enemy targeted (the kill just
    -- landed and combat lingers a second). The next press is then the next pull's opener, chosen
    -- as before a pull, so the first slot shows it at the kill instead of an in-combat press that
    -- the opener replaces when combat ends (2026-11-23 capture: two first-slot changes per kill).
    b.betweenPulls = not inCombat or (BlizzardAPI.IsForever() and not IsLiveAttackableTarget())
    -- The pet or a group member pulled and has the target: still the opener (SpellQueue._IsPullByOther).
    b.pullByOther = inCombat and SpellQueue._IsPullByOther ~= nil and SpellQueue._IsPullByOther(now)
    b.addedSpellIDs, b.recommendedSpells = addedSpellIDs, recommendedSpells
    b.maxIcons, b.bypassProcs = maxIcons, bypassProcs
    b.spellCount = 0

    -- The list follows the form the player is in now. Asked per build, not only on the shapeshift
    -- event: that event fires several times per shift, the stance index can change before the form id
    -- does, and the handler skips the later ones as no change. Level 11 druid capture, 2026-12-02: the
    -- caster list stayed up through every fight in Bear Form with the form id reading Bear.
    if RotationImport and RotationImport.OnFormChanged and RotationImport.OnFormChanged() then
        SpellQueue.InvalidateRotationCache(true)
    end

    if SpellQueue._EndInserts then SpellQueue._EndInserts(lastSpellIDs) end

    -- Position 1: Blizzard's primary suggestion. A full blacklist entry hides it here too
    -- (which can stall Blizzard's dynamic recommendation); a 2+-only entry is exempt at
    -- position 1 (isPrimary=true) so the rotation keeps advancing.
    b.primarySpellID = BlizzardAPI.GetNextCastSpell and BlizzardAPI.GetNextCastSpell()

    SpellQueue._StagePrimary(b)        -- A: stale-buff expiry, position-1 insert or WAIT
    SpellQueue._StageGapCloser(b)      -- B: gap-closer injection + rotation suppression marks
    SpellQueue._StageResolveSource(b)  -- D: rotation source (fills cachedRotationList)
    SpellQueue._StageContext(b)        -- E: context inference (fills b.ctx*)
    SpellQueue._StageTail(b)           -- F: tail ordering + assembly over positions 2+
    SpellQueue._StageReachingPull(b)   -- before a pull: an attack that reaches, ahead of Dash or Sprint
    SpellQueue._StageFightEndRefresh(b, cachedRotationList)
    SpellQueue._StageRangedFiller(b, cachedRotationList) -- a target holding range: no slow filler
    SpellQueue._StageOnTheMove(b)      -- moving: attacks castable on the move come first
    SpellQueue._StageSwingPress(b)     -- a pressable next-swing attack over a lead still waiting
    SpellQueue._StageNextPress(b)      -- slot 2 forecasts the press after slot 1
    SpellQueue._StageFlank(b)          -- slot 2 names an attack from behind worth moving for
    SpellQueue._StageBurstCue(b)       -- G: burst-ready cue at position 2
    SpellQueue._StageForeverWait(b)    -- no actionable Forever entry: reserve slot 1 for WAIT
    SpellQueue._StageEfficiency(b)     -- opt-in low-mana finishing policy
    SpellQueue._StageFinalize(b)       -- H: blank bookkeeping, dedup, copy-out
    -- Out of combat: a shown spell on no action bar leads (SpellQueueBars.lua). After the
    -- copy-out, so it only ever moves an entry the finished queue kept.
    if SpellQueue._StageMissingBar then SpellQueue._StageMissingBar(b, lastSpellIDs) end
    if SpellQueue._StageInserts then SpellQueue._StageInserts(b, lastSpellIDs) end   -- fishing, a convergence, or a speed ability in town
    if AuraClock then AuraClock.EndQueueHolds() end
    return lastSpellIDs
end

function SpellQueue.ForceUpdate()
    lastQueueUpdate = 0
end

--- Cached visibility verdict from last queue build - avoids re-evaluating per render frame.
function SpellQueue.ShouldShowQueue()
    return lastShouldShowQueue
end

--- Last build's context (post latch/sticky). Diagnostic only (/jac inspect rank).
function SpellQueue.DebugContextState()
    return lastCtx
end

--- The queue as last built, without building (diagnostics: never a side effect).
function SpellQueue.PeekLastQueue()
    return lastSpellIDs
end

--- Does this spell cost any of the given power type? A secret or unreadable cost answers false.
local function CostsPrimary(id, powerType)
    if not (C_Spell and C_Spell.GetSpellPowerCost) then return false end
    local ok, costs = pcall(C_Spell.GetSpellPowerCost, id)
    if not ok or type(costs) ~= "table" then return false end
    for i = 1, #costs do
        local c = costs[i]
        if c and c.type == powerType and type(c.cost) == "number"
           and not (issecretvalue and issecretvalue(c.cost)) and c.cost > 0 then return true end
    end
    return false
end

--- The Safe Lead judge (rationale: Documentation/SAFE_LEAD_PLAN.md, a historical plan). Walks
--- the finished queue from slot 2 and returns the first entry that carries game-issued
--- evidence for leading, and which class of evidence: 1 the game never recommends it,
--- 2 charges capped, 3 primary power capped and the entry spends it while the pick does not,
--- 4 a confirmed buff window. Over a WAIT (no pick) only classes 1 and 2 count - a wait can
--- be pooling. _ApplySafeLead acts on the answer, and asks only over a wait; over a real pick
--- (classes 3 and 4) the answer only reaches the pick log.
--- Every class also needs: not delegated, every gate strictly confirmed, ready, castable,
--- affordable, in reach, on the GCD, not blacklisted, not held.
--- @return number|nil id, number|nil class
function SpellQueue.SafeLeadCandidate()
    local queue = lastSpellIDs
    if type(queue) ~= "table" or not RotationImport or not RotationImport.GetEntry then return nil end
    local pick = lastCtx.pickID
    if pick and (queue[1] == SpellQueue.WAIT_SENTINEL
       or (BlizzardAPI.IsWaitPlaceholder and BlizzardAPI.IsWaitPlaceholder(queue[1]))) then
        pick = nil
    end
    local isWait = not pick
    local resCount, resName, resMax
    if BlizzardAPI.GetClassResourcePoints then
        local c, m, r = BlizzardAPI.GetClassResourcePoints()
        resCount, resName, resMax = c, r, m
    end
    -- Only classes 3 and 4 read any of this, and both are barred over a wait. The build
    -- path only ever asks over a wait, so for a player on this mode these three reads -
    -- one of them a frame walk - were paid on every build and never looked at.
    local primaryPT, powerCapped, pickSpends
    if not isWait then
        primaryPT = UnitPowerType("player")
        powerCapped = BlizzardAPI.IsPrimaryPowerCapped and BlizzardAPI.IsPrimaryPowerCapped()
        pickSpends = CostsPrimary(pick, primaryPT)
    end
    for i = 2, #queue do
        local id = queue[i]
        if type(id) == "number" and id > 0 and not (issecretvalue and issecretvalue(id)) then
            local rec = RotationImport.GetEntry(id, lastCtx.simcCtx)
                or RotationImport.GetEntry(BlizzardAPI.ResolveBaseSpellID(id) or id, lastCtx.simcCtx)
            -- Cheapest question first, and they really are ordered by cost: delegated is a
            -- field read and rejects most of the list; the evidence classes are a hash
            -- lookup and a charge query; proving the thing castable is nine calls, one of
            -- them protected. The old order asked the nine before asking whether the
            -- entry had any evidence at all, which is the one that rules it out.
            if not (rec and rec.delegated) then
                local cls
                if BlizzardAPI.IsInsertedSpell and BlizzardAPI.IsInsertedSpell(id) then
                    cls = 1
                elseif BlizzardAPI.IsSpellChargeCapped and BlizzardAPI.IsSpellChargeCapped(id) then
                    cls = 2
                elseif not isWait and powerCapped and CostsPrimary(id, primaryPT)
                   and not pickSpends then
                    cls = 3
                elseif not isWait and rec and HasPositiveBuffGate(rec.gates) then
                    cls = 4
                end
                -- Guard THEN call: `local a, b = X and X.fn()` truncates to ONE value, so
                -- the second return comes back nil however the call went.
                local notEnough
                if cls then
                    local _, ne = BlizzardAPI.IsSpellUsable(id, true)
                    notEnough = ne
                end
                if cls and BlizzardAPI.IsSpellReady(id) and not notEnough
                   and not IsUnusableNonResource(id)
                   and BlizzardAPI.AbilityInRange(id) ~= false
                   and not (BlizzardAPI.IsOffGCDSpell and BlizzardAPI.IsOffGCDSpell(id))
                   and not SpellQueue.IsSpellBlacklisted(id)
                   and not HeldByUserHold(id, id, true)
                   and (not rec or GatesConfirmed(rec.gates, resCount, resName, resMax, id)) then
                    return id, cls
                end
            end
        end
    end
    return nil
end

--- Rank a spell against the last build's context. Diagnostic only (/jac inspect rank).
function SpellQueue.DebugRankSpell(spellID)
    return ContextRank(spellID, lastCtx.arch, lastCtx.range, lastCtx.role, lastCtx.execute,
        lastCtx.outOfMelee, lastCtx.dying)
end

--- Returns true if spellID was injected as a synthetic proc (gap-closer, etc.)
--- by the most recent GetCurrentSpellQueue() call.
function SpellQueue.IsSyntheticProc(spellID)
    return syntheticProcs[spellID] == true
end

--- Returns true if spellID carries the burst-ready cue (trigger off cooldown,
--- visible in the queue) as of the most recent GetCurrentSpellQueue().
function SpellQueue.IsBurstCue(spellID)
    return burstCueSpells[spellID] == true
end

--- Effective burst-trigger list and its source ("custom" | "simc" | "curated").
--- Options panel + /jac inspect rank.
function SpellQueue.GetBurstTriggerInfo()
    local _, list = ResolveBurstTriggers()
    return list, cachedBurstSource
end

--- Wipe the trigger cache (user edited overrides, profile switched).
function SpellQueue.InvalidateBurstTriggers()
    cachedBurstTriggers = nil
end

--- Returns true if spellID was displaced from position 1 by a gap-closer injection,
--- the Safe Lead swap or the low-mana stage in the most recent GetCurrentSpellQueue()
--- call. UIRenderer uses this to keep the blue assisted glow on the displaced spell.
function SpellQueue.IsDisplacedPrimary(spellID)
    return displacedPrimary[spellID] == true
end

--- Returns true if spellID is ANY known gap-closer for the current spec
--- (regardless of whether it was injected by our system this frame).
--- Diagnostic-only: the sole caller is /jac why.
function SpellQueue.IsGapCloserSpell(spellID)
    if not cachedGapCloserEngine or not cachedGapCloserEngine.IsGapCloserSpell then
        if not cachedGapCloserEngine then
            cachedGapCloserEngine = LibStub("JustAC-GapCloserEngine", true)
        end
        if not cachedGapCloserEngine or not cachedGapCloserEngine.IsGapCloserSpell then
            return false
        end
    end
    if not cachedAddon then
        cachedAddon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true)
    end
    return cachedGapCloserEngine.IsGapCloserSpell(cachedAddon, spellID)
end

function SpellQueue.OnSpecChange()
    -- Eagerly resolve late-bound refs; by spec-change time all engines are loaded.
    if not cachedAddon then cachedAddon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true) end
    if not cachedGapCloserEngine then cachedGapCloserEngine = LibStub("JustAC-GapCloserEngine", true) end
    isHealerSpec = nil   -- recomputed lazily on the next build
    SpellQueue.ResetNearMeleeHint()
    BlizzardAPI.ClearSpellCache()
    SpellQueue.ForceUpdate()
end

function SpellQueue.OnSpellsChanged()
    SpellQueue.ResetNearMeleeHint()
    BlizzardAPI.ClearSpellCache()
    SpellQueue.InvalidateRotationCache()
    -- Power costs are talent-dependent; re-derive spender verdicts.
    wipe(spenderCache)
    wipe(SpellQueue._continuousCost)
    wipe(tieredSpenderCache)
    wipe(SpellQueue._noPointCost)
    -- Burst-cue trigger set bakes in talent-resolved IDs; rebuild on talent change.
    cachedBurstTriggers = nil
    -- SimC rank lookup bakes in talent-dependent override resolution. Invalidate
    -- HERE (SPELLS_CHANGED fires on every talent change) and not in
    -- InvalidateRotationCache, which also fires on every target swap and would
    -- force a full lookup rebuild per target change for no reason.
    if RotationImport and RotationImport.InvalidateLookup then
        RotationImport.InvalidateLookup()
    end
    SpellQueue.ForceUpdate()
end

--- Gear changed: a cast-only buff that came from the old gear (an engraving) may be gone. It
--- is noted again the next time it is seen. The full invalidation below releases it too, so
--- the gear handler's existing call is enough; this is the direct hook.
function SpellQueue.OnEquipmentChanged()
    wipe(castOnlyBuffSeen)
end

-- Invalidate the cached rotation list - called on RotationSpellsUpdated, SPELLS_CHANGED,
-- gear, profile and options changes, and (with keepSetupIfUnchanged) every target swap
-- and, on Forever, bar changes and a form that picks another list. The next build
-- re-fetches the list; the setup branch that resolves the Always Show pins and Hold Until
-- dials (_StageResolveSource) is skipped entirely when the refetched list is unchanged and
-- no full invalidation is pending.
function SpellQueue.InvalidateRotationCache(keepSetupIfUnchanged)
    cachedRotationList = nil
    if not keepSetupIfUnchanged then
        rotationSetupForced = true
        -- Gear, talents, profile or options changed: a cast-only buff seen earlier may no
        -- longer be obtainable. It is noted again when seen.
        wipe(castOnlyBuffSeen)
    end
end

function SpellQueue.GetBuildStats()
    return {
        buildCount = spellQueueBuildCount,
        resetTime = spellQueueResetTime,
    }
end

function SpellQueue.ResetBuildStats()
    spellQueueBuildCount = 0
    spellQueueResetTime = GetTime()
end
