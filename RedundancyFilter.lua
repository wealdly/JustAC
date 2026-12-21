-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Redundancy Filter Module - Hides active buffs and forms from queue
local RedundancyFilter = LibStub:NewLibrary("JustAC-RedundancyFilter", 48)
if not RedundancyFilter then return end

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local FormCache = LibStub("JustAC-FormCache", true)
local SpellDB = LibStub("JustAC-SpellDB", true)

-- Hot path cache
local GetTime = GetTime
local pcall = pcall
local wipe = wipe
local pairs = pairs
local ipairs = ipairs
local UnitAffectingCombat = UnitAffectingCombat
local table_remove = table.remove
local C_Secrets = C_Secrets

-- Talent-override variants resolve to a base spell ID the static classification
-- tables key on: SpellDB's lookup (ID, then cached base spell), shared, not re-implemented.
local StaticLookup = SpellDB and SpellDB.StaticLookup or function(t, id) return t and id and t[id] or nil end


-- Spell classification tables (static data maintained in SpellDB.lua)
-- See SpellDB.RAID_BUFF_SPELLS / PET_SUMMON_SPELLS / UNIQUE_AURA_SPELLS for contents.
local RAID_BUFF_SPELLS   = SpellDB and SpellDB.RAID_BUFF_SPELLS   or {}
local PET_SUMMON_SPELLS  = SpellDB and SpellDB.PET_SUMMON_SPELLS  or {}
local PET_SUMMON_EXCLUSIVE = SpellDB and SpellDB.PET_SUMMON_EXCLUSIVE or {}
local UNIQUE_AURA_SPELLS = SpellDB and SpellDB.UNIQUE_AURA_SPELLS or {}
local ROGUE_POISON_CAST_IDS = SpellDB and SpellDB.ROGUE_POISON_CAST_IDS or {}

-- [memberID] = that group's member-set, for every CLASS_MAINTAINED_BUFFS group across
-- all classes (ids are globally unique, so one flat map). Weapon imbues deliberately
-- NOT included: they go to different HANDS, so siblings are not mutually redundant.
local AUTO_ATTACK_SPELL = 6603
local AUTO_SHOT_SPELL = 75
local MAINTAINED_GROUP_OF = {}
-- Forever ranks: groups name rank 1; casts and the queue carry the rank pressed.
local RotationImport = LibStub("JustAC-RotationImport", true)
local function R1(id) return RotationImport and RotationImport.RankBase(id) or id end
do
    local cmb = SpellDB and SpellDB.CLASS_MAINTAINED_BUFFS
    if cmb then
        for _, classGroups in pairs(cmb) do
            for _, grp in ipairs(classGroups) do
                local set = {}
                for _, id in ipairs(grp.group) do set[id] = true end
                for _, id in ipairs(grp.group) do MAINTAINED_GROUP_OF[id] = set end
            end
        end
    end
end

local UnitCastingInfo = UnitCastingInfo

-- The maintained group whose member the player is CASTING right now, or nil.
local function MaintainedGroupOfCast()
    if not UnitCastingInfo then return nil end
    local castID = select(9, UnitCastingInfo("player"))
    if not castID or (issecretvalue and issecretvalue(castID)) then return nil end
    return MAINTAINED_GROUP_OF[R1(castID)]
end
local WEAPON_ENCHANT_SPELLS = SpellDB and SpellDB.WEAPON_ENCHANT_SPELLS or {}

--------------------------------------------------------------------------------
-- NeverSecret Aura Whitelist (12.0+)
-- Derived from the engine hotfix that exempted these spells, confirmed by probing
-- the aura API on live units.
-- These spells return non-secret AuraData (spellId, name, icon, duration, etc.)
-- even in combat on player/party/raid units. When the aura API reports a field
-- as "secret" for one of these spells, we can safely pcall-access it - the data
-- is guaranteed readable and the pcall verifies that guarantee holds.
-- That resolved NEW auras gained during combat until 12.1.0 made the aura lists themselves
-- secret there (see OnUnitAuraUpdate). The table also names the upkeep buffs the queue holds
-- back in combat (IsSpellRedundant step 2, IsUpkeepSpell), so its entries still matter.
--------------------------------------------------------------------------------
local NEVER_SECRET_AURA_SPELLS = {
    -- Raid buffs merge in from SpellDB.RAID_BUFF_SPELLS below (single source);
    -- only raid-buff-like spells NOT in that table are listed here.
    [369459] = true,  -- Source of Magic (Evoker)
    [462854] = true,  -- Skyfury
    [381741] = true,  -- Blessing of the Bronze (DH)
    [381746] = true,  -- Blessing of the Bronze (Druid)
    [381748] = true,  -- Blessing of the Bronze (Evoker)
    [381750] = true,  -- Blessing of the Bronze (Mage)
    [381751] = true,  -- Blessing of the Bronze (Monk)
    [381752] = true,  -- Blessing of the Bronze (Paladin)
    [381753] = true,  -- Blessing of the Bronze (Priest)
    [381754] = true,  -- Blessing of the Bronze (Rogue)
    [381756] = true,  -- Blessing of the Bronze (Shaman)
    [381757] = true,  -- Blessing of the Bronze (Warlock)
    [381758] = true,  -- Blessing of the Bronze (Warrior)
    [474754] = true,  -- Symbiotic Relationship
    -- Rogue poisons merge in from SpellDB.ROGUE_POISON_CAST_IDS below (cast = buff IDs)
    -- Shaman Imbuements
    [319773] = true,  -- Windfury Weapon (aura)
    [319778] = true,  -- Flametongue Weapon (aura)
    [382021] = true,  -- Earthliving Weapon (aura, cast)
    [382022] = true,  -- Earthliving Weapon (buff)
    [457496] = true,  -- Tidecaller Guard (aura)
    [457481] = true,  -- Tidecaller Guard (buff)
    [462757] = true,  -- Thunderstrike Ward (aura)
    [462742] = true,  -- Thunderstrike Ward (buff)
    -- Resources / Class Mechanics
    [205473] = true,  -- Icicles (Mage)
    [260286] = true,  -- Tip of the Spear (Hunter)
    -- Rites (Self Buffs)
    [433568] = true,  -- Rite of Sanctification
    [433583] = true,  -- Rite of Adjuration
    -- Cooldowns
    [8690]   = true,  -- Hearthstone
    [20608]  = true,  -- Reincarnation
    -- Debuffs / Exhaustion
    [57723]  = true,  -- Exhaustion (Heroism)
    [390435] = true,  -- Exhaustion (alternate)
    [57724]  = true,  -- Sated (Bloodlust)
    [80354]  = true,  -- Temporal Displacement (Time Warp)
    [95809]  = true,  -- Insanity (Ancient Hysteria)
    [160455] = true,  -- Fatigued
    [264689] = true,  -- Fatigued (alternate)
    [26013]  = true,  -- Deserter
    [71041]  = true,  -- Dungeon Deserter
    -- Skyriding
    [427490] = true,  -- Ride Along Available
    [447959] = true,  -- Ride Along Active
    [447960] = true,  -- Ride Along Inactive
}

-- Raid buffs and poison casts single-source from SpellDB: same community-verified
-- NeverSecret guarantee, and additions there flow into this whitelist automatically.
for id in pairs(RAID_BUFF_SPELLS) do NEVER_SECRET_AURA_SPELLS[id] = true end
for id in pairs(ROGUE_POISON_CAST_IDS) do NEVER_SECRET_AURA_SPELLS[id] = true end

-- Dynamic exemption check (12.0.7+): C_Secrets.GetSpellAuraSecrecy returns a
-- plain SecrecyLevel (0=NeverSecret) and per-spell flags override the global
-- ShouldAurasBeSecret rule (validated in-game: Mark of the Wild stays readable
-- mid-combat in every context). Supersedes hand-curating the whitelist above;
-- the static list remains as seed + fallback for clients without the API.
local auraSecrecyLevelCache = {}
local C_Secrets_GetSpellAuraSecrecy = C_Secrets and C_Secrets.GetSpellAuraSecrecy
local function IsNeverSecretAura(spellID)
    if StaticLookup(NEVER_SECRET_AURA_SPELLS, spellID) then return true end
    if not C_Secrets_GetSpellAuraSecrecy then return false end
    local level = auraSecrecyLevelCache[spellID]
    if level == nil then
        local ok, v = pcall(C_Secrets_GetSpellAuraSecrecy, spellID)
        level = (ok and type(v) == "number") and v or -1
        auraSecrecyLevelCache[spellID] = level
    end
    return level == 0
end

-- Forced evaluation: NeverSecret fields carry the generic secret mark
-- (issecretvalue returns true) but their values ARE readable - index inside
-- the pcall and let genuinely-secret values throw. Unsecret() can't serve this
-- case because it trusts the generic mark. Plain-function pcall (no closure)
-- keeps the UNIT_AURA path allocation-free.
local function readNum(t, f) return t[f] + 0 end
local function readStr(t, f) return t[f] .. "" end
local function ForceReadNumber(tbl, field)
    local ok, v = pcall(readNum, tbl, field)
    if ok then return v end
    return nil
end
local function ForceReadString(tbl, field)
    local ok, v = pcall(readStr, tbl, field)
    if ok then return v end
    return nil
end

-- Share of the duration left at which an entry of an OLD trusted cache stops counting as up
-- (PruneTrustedCacheExpiration). Not the recast test: that is RefreshWindow below, which also
-- caps the share by the likely fight length.
local PANDEMIC_THRESHOLD = 0.30
-- expirationTime is cached out of combat as a plain Lua number (GetTime() timestamp),
-- so remaining = expirationTime - GetTime() is valid arithmetic even in combat.
-- auraInstanceID → expirationTime mapping (instanceToTimingMap) carries this into combat.
local precombatEngine  -- resolved on first use: that module loads after this one
local function GetPrecombatEngine()
    precombatEngine = precombatEngine or LibStub("JustAC-PrecombatEngine", true)
    return precombatEngine
end
-- The shared buff refresh window (BlizzardAPI.GetBuffRefreshWindow): the checklist reads the
-- same function, so the queue stops hiding a recast at the moment the checklist offers it.
local function RefreshWindow(duration)
    return BlizzardAPI.GetBuffRefreshWindow(duration)
end
local LONG_BUFF_DURATION_CUTOFF = 600  -- Trusted-cache expiry skip: buffs >= 10 min only

-- Cache auras to avoid repeated API calls (refreshed on UNIT_AURA event)
-- UNIT_AURA events invalidate the cache, so 0.5s is safe and reduces API calls by 60%
local cachedAuras = {}
local lastAuraCheck = 0
local AURA_CACHE_DURATION = 0.5

-- Out-of-combat trusted cache (persists into combat to handle long-duration buffs)
-- When we check auras out of combat and they're valid, cache them longer
-- Trust them in combat even if aura API returns secrets (handles 50min poisons, etc)
-- UNIT_AURA wipes it only out of combat; in combat an entry leaves by its saved expiry or a seen removal
local trustedOutOfCombatCache = {}
local lastTrustedCacheTime = 0
local TRUSTED_CACHE_RECENT_THRESHOLD = 300  -- Cache younger than 5 min uses exact expiration; older drops at 30% left
local nextExpirationCheck = 0  -- Throttle expiration checking to once per 5 seconds
local EXPIRATION_CHECK_INTERVAL = 5

--------------------------------------------------------------------------------
-- Aura Instance ID Mapping (12.0 Combat-Safe Aura Detection)
-- We build a map of instanceID → spellID out of combat (when spellId is readable)
-- and answer from it in combat, each entry aged out by its saved expiry.
-- UNIT_AURA addedAuras/removedAuraInstanceIDs keep the map current only while they read
-- plain: in 12.0 they and auraInstanceID stayed readable in combat, 12.1.0 made them
-- secret there (see OnUnitAuraUpdate).
--------------------------------------------------------------------------------
local instanceToSpellMap = {}   -- auraInstanceID → spellID
local instanceToNameMap = {}    -- auraInstanceID → spell name
local instanceToTimingMap = {}  -- auraInstanceID → {duration, expirationTime, count, halfwayThreshold}

--- Build the timing record every aura cache stores, including the pandemic threshold as an
--- ABSOLUTE timestamp. The subtraction has to happen here, at capture time, because in
--- combat duration/expirationTime are secret and cannot be read or subtracted - only the
--- already-computed threshold can be compared against `now` later.
--- Uses PANDEMIC_THRESHOLD (0.30 - WoW carries leftover time over when a periodic effect
--- is refreshed at or below 30% remaining), the same figure IsInPandemicWindow uses.
local function BuildAuraTiming(dur, exp, count)
    dur, exp = dur or 0, exp or 0
    local halfwayThreshold
    if dur > 0 and exp > 0 then
        halfwayThreshold = exp - (dur * PANDEMIC_THRESHOLD)
    end
    return {
        duration = dur,
        expirationTime = exp,
        count = count or 1,
        halfwayThreshold = halfwayThreshold,
        readAt = GetTime(),   -- when this reading was taken (IsInPandemicWindow)
    }
end

-- Track spellIDs explicitly removed during combat (via UNIT_AURA removedAuraInstanceIDs)
-- Prevents trustedOutOfCombatCache from re-adding auras the player manually cancelled
-- Cleared on leaving combat (ClearActivationTracking)
local combatRemovedSpellIDs = {}
-- [spellID] = when its aura was last seen removed (UNIT_AURA removedAuraInstanceIDs), kept past
-- combat: the buff timer compares it with our latest cast (GetAuraRemovedAt).
RedundancyFilter._auraRemovedAt = {}
-- How often the removed-instance list read plain or secret, in and out of combat (probe).
RedundancyFilter._removalReads = { plain = 0, secret = 0, plainCombat = 0, secretCombat = 0 }

-- Pending activation queue: bridges UNIT_SPELLCAST_SUCCEEDED → UNIT_AURA addedAuras
-- When a spell is cast in combat, we know the spellID but not the new auraInstanceID.
-- When addedAuras fires with a secret spellId, we match by timing to map the instance.
-- This enables proper removal tracking on subsequent remove/reapply cycles.
local PENDING_ACTIVATION_WINDOW = 2.0  -- Max seconds between cast and UNIT_AURA addedAuras
local pendingActivations = {}  -- Array of {spellID, timestamp}

-- In-combat activation tracking (mirrors proc detection system)
-- When player casts a spell in combat, record it so we know they have the buff/form
-- Clear activation state on leaving combat to reset for next pull
local inCombatActivations = {}

-- Throttle debug prints (per-message-type timestamps)
local lastPrintTime = {}

-- Runs per spell per queue build (~2Hz out of combat) - unthrottled prints flood chat
local function DebugPrintThrottled(key, msg)
    local now = GetTime()
    if lastPrintTime[key] and now - lastPrintTime[key] <= 5 then return end
    lastPrintTime[key] = now
    print(msg)
end

-- Forward declaration for RefreshAuraCache (defined in Dynamic Aura Detection section)
-- Required because PruneExpiredActivations uses it before the full definition
local RefreshAuraCache

-- Debug mode (BlizzardAPI caches this; refreshed on toggle / profile change)
local function GetDebugMode()
    return BlizzardAPI and BlizzardAPI.GetDebugMode() or false
end

-- Hot-path alias for BlizzardAPI.GetCachedSpellInfo (avoids repeated nil guards)
local GetCachedSpellInfo = BlizzardAPI and BlizzardAPI.GetCachedSpellInfo or function() return nil end

-- Invalidate aura cache on UNIT_AURA; keep inCombatActivations until combat ends
-- Preserve trusted out-of-combat snapshot while in combat to avoid gaps caused by secret values
-- Preserve instanceToSpellMap always - it's our combat-safe aura identity resolution
function RedundancyFilter.InvalidateCache()
    -- Empty the three subtables in place: wiping the parent dropped them, and the next
    -- refresh then allocated three new ones per invalidation (up to 10Hz in combat).
    if cachedAuras.byID then
        wipe(cachedAuras.byID)
        wipe(cachedAuras.byName)
        wipe(cachedAuras.auraInfo)
    end
    cachedAuras.hasSecrets, cachedAuras.complete = nil, nil
    -- Never fresh, whatever GetTime() reads: the subtables' presence no longer says "stale".
    lastAuraCheck = -math.huge

    -- Only invalidate trusted cache and instance maps when out of combat
    -- In combat, keep the pre-combat snapshot and instance maps intact
    if not UnitAffectingCombat("player") then
        wipe(trustedOutOfCombatCache)
        lastTrustedCacheTime = 0
        nextExpirationCheck = 0
        -- Instance maps are rebuilt on next RefreshAuraCache out of combat
        -- Don't wipe them here - they may still be valid and are cheap to rebuild
    end

    -- Prune expired activations (handles toggleable auras being turned off)
    RedundancyFilter.PruneExpiredActivations()
end

-- Clear activation tracking (called only on leaving combat)
function RedundancyFilter.ClearActivationTracking()
    wipe(inCombatActivations)
    wipe(combatRemovedSpellIDs)
    wipe(pendingActivations)
end

--- Flush the aura instance ID maps.
--- Called on ENCOUNTER_START and CHALLENGE_MODE_START because WoW 12.0.5
--- re-randomizes auraInstanceID values at encounter entry, invalidating any
--- pre-built instance→spell mappings.  The next full scan with auras readable
--- refills them (addedAuras reads secret in combat since 12.1.0); until then, in
--- combat, the trusted out-of-combat snapshot answers.
function RedundancyFilter.FlushInstanceMaps()
    wipe(instanceToSpellMap)
    wipe(instanceToNameMap)
    wipe(instanceToTimingMap)
    lastAuraCheck = 0       -- force RefreshAuraCache on next out-of-combat tick
end

--------------------------------------------------------------------------------
-- UNIT_AURA Incremental Update (12.0 Instance Map Maintenance)
-- Called from JustAC:OnUnitAura with the updateInfo payload.
-- Processes addedAuras (new auras with possibly non-secret data even in combat)
-- and removedAuraInstanceIDs (clean removal from instance maps).
--
-- 12.1.0: the payload LISTS are themselves secret in combat, not just the fields
-- inside them - ipairs() on one throws "table expected, got secret" and aborts the
-- whole UNIT_AURA handler, taking the queue's cache invalidation down with it. So
-- every list is unwrapped through Unsecret() before iterating: readable means the
-- incremental path runs as before, secret means we skip it and fall back to the
-- trusted out-of-combat snapshot (already this module's fail-open direction).
--------------------------------------------------------------------------------
function RedundancyFilter.OnUnitAuraUpdate(updateInfo)
    if not updateInfo then return end

    local removed = BlizzardAPI.Unsecret(updateInfo.removedAuraInstanceIDs)
    if updateInfo.removedAuraInstanceIDs ~= nil then
        local reads, inCombat = RedundancyFilter._removalReads, UnitAffectingCombat("player")
        local key = removed and "plain" or "secret"
        reads[key] = reads[key] + 1
        if inCombat then reads[key .. "Combat"] = reads[key .. "Combat"] + 1 end
    end
    if removed then
        local removedAtNow = GetTime()
        for _, instanceID in ipairs(removed) do
            -- Record the spellID before removing, so trusted cache merge doesn't re-add it
            local removedSpellID = instanceToSpellMap[instanceID]
            if removedSpellID then
                combatRemovedSpellIDs[removedSpellID] = true
                RedundancyFilter._auraRemovedAt[removedSpellID] = removedAtNow
                -- Also clear from inCombatActivations (player may have cast then cancelled)
                inCombatActivations[removedSpellID] = nil
            end
            instanceToSpellMap[instanceID] = nil
            instanceToNameMap[instanceID] = nil
            instanceToTimingMap[instanceID] = nil
        end
    end
    
    -- Process added auras: populate instance maps for new auras
    -- In 12.0, addedAuras is an array of AuraData tables for newly applied auras.
    -- The spellId/name may be secret in combat, but we try anyway - if readable,
    -- we get immediate mapping; if secret, match against pendingActivations by timing.
    local added = BlizzardAPI.Unsecret(updateInfo.addedAuras)
    if added then
        local now = GetTime()

        for i = #pendingActivations, 1, -1 do
            if now - pendingActivations[i].time > PENDING_ACTIVATION_WINDOW then
                table_remove(pendingActivations, i)
            end
        end

        for _, auraData in ipairs(added) do
            -- 12.1.0: auraInstanceID is no longer NeverSecret. It is used as a key into
            -- plain Lua tables below, and indexing with a secret key throws - so an
            -- unreadable id means "can't map this aura", not "index it anyway".
            local instanceID = BlizzardAPI.Unsecret(auraData.auraInstanceID)
            if instanceID then
                local spellIdIsSecret = BlizzardAPI.IsSecretValue(auraData.spellId)
                local nameIsSecret = BlizzardAPI.IsSecretValue(auraData.name)
                local resolvedSpellID = nil
                
                -- Determine if this is a beneficial aura (everything we track is helpful)
                -- isHelpful/isHarmful may or may not be secret; fail-open if unreadable
                local isHelpful = auraData.isHelpful
                local isHarmful = auraData.isHarmful
                if BlizzardAPI.IsSecretValue(isHelpful) then isHelpful = nil end
                if BlizzardAPI.IsSecretValue(isHarmful) then isHarmful = nil end
                -- Skip harmful auras entirely - we only track beneficial spells
                local isDefinitelyHarmful = (isHarmful == true) or (isHelpful == false)
                
                local exemptReadable = false
                if not isDefinitelyHarmful then
                    if not spellIdIsSecret and auraData.spellId then
                        resolvedSpellID = auraData.spellId
                    elseif spellIdIsSecret then
                        -- NeverSecret exemption: per-spell flags override the global
                        -- rule, so the field may be readable despite the generic
                        -- secret mark. Forced evaluation + exemption check gives
                        -- immediate mapping for exempt auras gained mid-combat
                        -- (raid buff recast, poison reapply) without waiting for
                        -- the timing match below.
                        local realSpellId = ForceReadNumber(auraData, "spellId")
                        if realSpellId and IsNeverSecretAura(realSpellId) then
                            resolvedSpellID = realSpellId
                            exemptReadable = true
                        end
                    end
                    if not resolvedSpellID and spellIdIsSecret and #pendingActivations > 0 then
                        -- Secret spellId: match against pending activations by timing.
                        -- Only safe when exactly one pending activation exists -
                        -- with multiple pending, we can't reliably determine which
                        -- cast produced this aura, so skip and fail-open (show spell).
                        -- Only matches helpful auras (harmful ones skipped above).
                        if #pendingActivations == 1 then
                            local pending = pendingActivations[1]
                            if now - pending.time <= PENDING_ACTIVATION_WINDOW then
                                resolvedSpellID = pending.spellID
                                table_remove(pendingActivations, 1)
                            end
                        end
                    end
                end
                
                if resolvedSpellID then
                    instanceToSpellMap[instanceID] = resolvedSpellID
                    combatRemovedSpellIDs[resolvedSpellID] = nil
                    
                    local dur = auraData.duration
                    local exp = auraData.expirationTime
                    local durIsSecret = BlizzardAPI.IsSecretValue(dur)
                    local expIsSecret = BlizzardAPI.IsSecretValue(exp)
                    if (durIsSecret or expIsSecret) and exemptReadable then
                        local d = ForceReadNumber(auraData, "duration")
                        local e = ForceReadNumber(auraData, "expirationTime")
                        if d and e then
                            dur, exp = d, e
                            durIsSecret, expIsSecret = false, false
                        end
                    end
                    if not durIsSecret and not expIsSecret and dur and exp then
                        instanceToTimingMap[instanceID] =
                            BuildAuraTiming(dur, exp, auraData.applications)
                    end
                    
                    -- Copy name/icon from previous mapping if we have them
                    local prevName = instanceToNameMap[instanceID]
                    if not prevName then
                        -- Try to get from spell info cache (non-secret out of combat)
                        local spellInfo = BlizzardAPI.GetCachedSpellInfo and BlizzardAPI.GetCachedSpellInfo(resolvedSpellID)
                        if spellInfo and spellInfo.name and not BlizzardAPI.IsSecretValue(spellInfo.name) then
                            instanceToNameMap[instanceID] = spellInfo.name
                        end
                    end
                end
                if not nameIsSecret and auraData.name then
                    instanceToNameMap[instanceID] = auraData.name
                end
            end
        end
    end
    
    -- updatedAuraInstanceIDs: auras that changed (e.g., stack count change)
    -- We don't need to do anything special here - the cache invalidation will
    -- cause RefreshAuraCache to re-read the current aura state on next access.
    -- The instance map entries remain valid (same instanceID = same aura).
end

-- Spell ID sets used by multiple functions below -- defined here so all
-- dependent functions can reference them regardless of declaration order.
-- Uses spell IDs instead of English name patterns for locale safety.

local PET_REVIVE_SPELL_IDS = {
    [982]   = true,  -- Revive Pet
    [55709] = true,  -- Heart of the Phoenix
}
local function IsPetReviveSpell(spellID)
    return StaticLookup(PET_REVIVE_SPELL_IDS, spellID) ~= nil
end
RedundancyFilter.IsPetReviveSpell = IsPetReviveSpell

local STEALTH_SPELL_IDS = {
    [1784]  = true,  -- Stealth (Rogue)
    [1856]  = true,  -- Vanish (Rogue)
    [5215]  = true,  -- Prowl (Druid)
    [58984] = true,  -- Shadowmeld (Night Elf)
}
local function IsStealthSpell(spellID)
    return STEALTH_SPELL_IDS[spellID] ~= nil
end

local function IsMountSpell(spellID)
    return C_MountJournal and C_MountJournal.GetMountFromSpell
        and C_MountJournal.GetMountFromSpell(spellID) ~= nil
end

-- Prune expired activations, only while auras are readable; while they are secret every entry is kept
-- Form, stealth, pet and mount state is asked first, then the aura cache
function RedundancyFilter.PruneExpiredActivations()
    if not next(inCombatActivations) then return end

    -- Hoist outside the loop: same result for every iteration
    local auraAPIAvailable = BlizzardAPI and not BlizzardAPI.AreAurasSecret()
    -- While auras are secret (all of combat) every entry below ends at "keep", so the walk -
    -- a form, stealth, pet and mount-journal lookup per cast spell, on every cache
    -- invalidation - can remove nothing. Expiry in combat is ActivationLive + the game's pick.
    if not auraAPIAvailable then return end

    -- Check each tracked activation
    for spellID, timestamp in pairs(inCombatActivations) do
        local shouldKeep = false
        
        -- Method 1: Form/stance detection (always works - not secret)
        if FormCache then
            local targetFormID = FormCache.GetFormIDBySpellID(spellID)
            if targetFormID then
                local currentFormID = FormCache.GetActiveForm()
                if targetFormID == currentFormID then
                    shouldKeep = true  -- Still in this form
                end
            end
        end
        
        -- Method 2: Stealth detection (always works - not secret)
        if not shouldKeep then
            if IsStealthSpell(spellID) and IsStealthed() then
                shouldKeep = true  -- Still stealthed
            end
        end

        -- Method 3: Pet detection (always works - not secret)
        if not shouldKeep and StaticLookup(PET_SUMMON_SPELLS, spellID) then
            if HasPetUI() then
                shouldKeep = true  -- Pet still exists
            end
        end

        -- Method 4: Mount detection (always works - not secret)
        if not shouldKeep then
            if IsMountSpell(spellID) and IsMounted() then
                shouldKeep = true  -- Still mounted
            end
        end
        
        -- Method 5: Aura API (only when accessible, not blocked by secrets)
        if not shouldKeep then
            if auraAPIAvailable and RefreshAuraCache then
                local auras = RefreshAuraCache()
                if auras and auras.byID and not auras.hasSecrets then
                    -- Aura data is reliable - check if buff still active
                    if auras.byID[spellID] then
                        shouldKeep = true  -- Aura still present
                    end
                else
                    -- Aura data unreliable - keep activation (conservative)
                    shouldKeep = true
                end
            else
                -- Aura API blocked - keep activation (conservative)
                shouldKeep = true
            end
        end
        
        -- Remove if no detection method confirms it's still active
        if not shouldKeep then
            inCombatActivations[spellID] = nil
        end
    end
end

-- The game's pick as the expiry oracle for an in-combat activation. An activation recorded
-- on cast is only ever cleared by seeing its aura REMOVED - and since 12.1.0 the UNIT_AURA
-- payload lists are secret, so in combat that never happens and the prune above keeps every
-- activation "conservatively" until the fight ends. A short buff cast once therefore read as
-- active for the rest of combat (measured: Shadow Dance, an 8s buff, filtered as "already
-- active" for 45s straight while the game asked for it). The game never recommends
-- re-applying a self-buff that is still up, so its picking the spell proves the buff is gone.
-- The grace covers the beat after a cast where the pick has not moved on yet.
local ACTIVATION_PICK_GRACE = 2
function RedundancyFilter.NoteSpellRecommended(spellID)
    local at = spellID and inCombatActivations[spellID]
    if at and (GetTime() - at) > ACTIVATION_PICK_GRACE then
        inCombatActivations[spellID] = nil
    end
end

-- Record spell activation during combat (called from UNIT_SPELLCAST_SUCCEEDED)
-- Mirrors proc detection system - reliable even with combat log restrictions
-- Also queues a pending activation so addedAuras can map the auraInstanceID
function RedundancyFilter.RecordSpellActivation(spellID)
    if not spellID then return end
    local now = GetTime()
    inCombatActivations[spellID] = now
    
    -- Queue for instance mapping: addedAuras will match by timing
    -- Only queue known aura spells to avoid noise from damage abilities
    if StaticLookup(UNIQUE_AURA_SPELLS, spellID) or StaticLookup(RAID_BUFF_SPELLS, spellID) then
        pendingActivations[#pendingActivations + 1] = { spellID = spellID, time = now }
    end
end

--------------------------------------------------------------------------------
-- Dynamic Aura Detection
--------------------------------------------------------------------------------

--- Prune expired entries from the trusted out-of-combat cache.
--- Throttled to once every EXPIRATION_CHECK_INTERVAL seconds.
--- An old cache drops an entry at 30% of its duration left (PANDEMIC_THRESHOLD), a recent one at its expiry.
local function PruneTrustedCacheExpiration(now)
    if now < nextExpirationCheck then return end
    nextExpirationCheck = now + EXPIRATION_CHECK_INTERVAL

    local auraInfo = trustedOutOfCombatCache.auraInfo
    if not auraInfo then return end

    local cacheAge = now - lastTrustedCacheTime
    local useConservativeThreshold = cacheAge > TRUSTED_CACHE_RECENT_THRESHOLD

    for spellID, info in pairs(auraInfo) do
        local shouldInvalidate = false
        if useConservativeThreshold then
            if info.halfwayThreshold and now >= info.halfwayThreshold then
                shouldInvalidate = true
            end
        else
            if info.expirationTime and info.expirationTime > 0 and now >= info.expirationTime then
                shouldInvalidate = true
            end
        end
        if shouldInvalidate then
            trustedOutOfCombatCache.byID[spellID] = nil
            auraInfo[spellID] = nil
        end
    end
end

--- Merge trusted out-of-combat cache as fallback when in-combat aura resolution
--- has unresolved secrets. Skips spellIDs that were explicitly removed in combat,
--- and auras whose cached expiration shows they'll expire within the threshold.
local function MergeTrustedCacheFallback(now)
    for spellID, v in pairs(trustedOutOfCombatCache.byID) do
        if not cachedAuras.byID[spellID] and not combatRemovedSpellIDs[spellID] then
            local info = trustedOutOfCombatCache.auraInfo and trustedOutOfCombatCache.auraInfo[spellID]
            local skipExpiring = info
                and info.expirationTime and info.expirationTime > 0
                and info.duration and info.duration >= LONG_BUFF_DURATION_CUTOFF
                and (info.expirationTime - now) < RefreshWindow(info.duration)
            if not skipExpiring then
                cachedAuras.byID[spellID] = v
            end
        end
    end
    for name, v in pairs(trustedOutOfCombatCache.byName) do
        if not cachedAuras.byName[name] then
            local nameSpellID = (type(v) == "number") and v
            if not nameSpellID or not combatRemovedSpellIDs[nameSpellID] then
                cachedAuras.byName[name] = v
            end
        end
    end
    for spellID, info in pairs(trustedOutOfCombatCache.auraInfo) do
        if not cachedAuras.auraInfo[spellID] and not combatRemovedSpellIDs[spellID] then
            cachedAuras.auraInfo[spellID] = info
        end
    end
end

--- When this spell's aura (any Forever rank) was last seen removed, or nil. A removal is seen
--- only while the removed-instance list reads plain and the instance was mapped to the spell.
function RedundancyFilter.GetAuraRemovedAt(spellID)
    if not spellID then return nil end
    local at = RedundancyFilter._auraRemovedAt
    local RI = LibStub("JustAC-RotationImport", true)
    local chain = RI and RI.RankChain and RI.RankChain(spellID)
    local latest = at[spellID]
    for i = 1, chain and #chain or 0 do
        local t = at[chain[i]]
        if t and (not latest or t > latest) then latest = t end
    end
    return latest
end

--- Expiry of a player aura from the last complete out-of-combat scan, and when that scan was
--- taken: plain numbers saved before combat, never a live read. nil for none, a permanent
--- aura, one already past, or one seen removed during this combat.
function RedundancyFilter.GetTrustedAuraExpiry(spellID)
    local infos = trustedOutOfCombatCache.auraInfo
    local info = spellID and infos and infos[spellID]
    if not info or combatRemovedSpellIDs[spellID] then return nil end
    local exp = info.expirationTime
    if BlizzardAPI.IsSecretValue(exp) or type(exp) ~= "number" or exp <= GetTime() then return nil end
    return exp, lastTrustedCacheTime
end

-- Build cache of current player auras (by spellID and by name)
-- Now also stores duration and expiration time for pandemic window checks
-- 12.0: Uses auraInstanceID mapping to resolve secret values in combat
RefreshAuraCache = function()
    local now = GetTime()
    local inCombat = UnitAffectingCombat("player")
    
    -- In combat the trusted out-of-combat cache is the FALLBACK for what the instance
    -- maps can't resolve (merged at the end). Prune its expired entries on every pass,
    -- with no age cap: the cap used to stop the PRUNE at 10 minutes while the merge
    -- kept running, so a long fight surfaced expired short buffs as "present".
    -- Expiry times are plain numbers cached OOC - safe arithmetic in combat.
    if inCombat and trustedOutOfCombatCache.byID then
        PruneTrustedCacheExpiration(now)
    end
    
    if cachedAuras.byID and (now - lastAuraCheck) < AURA_CACHE_DURATION then
        return cachedAuras
    end
    
    -- Keep the three subtables permanent (wipe contents, not identity): recreating
    -- them allocated three tables per rebuild, at up to 10Hz during aura churn.
    if cachedAuras.byID then
        wipe(cachedAuras.byID)
        wipe(cachedAuras.byName)
        wipe(cachedAuras.auraInfo)
        cachedAuras.hasSecrets = nil
    else
        cachedAuras.byID = {}
        cachedAuras.byName = {}
        cachedAuras.auraInfo = {}  -- Stores {duration, expirationTime, count} by spellID
    end
    cachedAuras.complete = false
    
    local unresolvedSecrets = 0  -- Track how many auras we couldn't resolve
    local playerAuras
    
    -- 12.0+ fast pre-check: skip the full aura scan when all fields are known secret.
    -- When true (combat), the loop below would just hit secret values on every aura,
    -- so we skip it entirely and rely on trustedOutOfCombatCache + instance maps.
    local aurasAreSecret = BlizzardAPI.AreAurasSecret()
    
    if aurasAreSecret then
        -- Populate from instance maps maintained by OnUnitAuraUpdate (addedAuras/removedAuraInstanceIDs).
        -- No scan here: since 12.1.0 the aura list calls throw for addon code while auras are secret.
        local now = GetTime()
        for instanceID, spellID in pairs(instanceToSpellMap) do
            local timing = instanceToTimingMap[instanceID]
            -- Removals never arrive in combat, so a buff carried into the fight has to be
            -- aged out by the expiry it was snapshotted with - or a pre-pull Shield Block
            -- read "present" (and parked its spell) for the whole fight.
            local expiry = timing and timing.expirationTime
            if not (expiry and expiry > 0 and now >= expiry) then
                cachedAuras.byID[spellID] = true
                if timing then cachedAuras.auraInfo[spellID] = timing end
                local name = instanceToNameMap[instanceID]
                if name then cachedAuras.byName[name] = spellID end
            end
        end
        -- Flag for trusted cache merge (covers auras not in instance maps)
        cachedAuras.hasSecrets = true
    -- Auras readable: full scan (also refreshes the instance maps for the next combat)
    elseif BlizzardAPI.GetAuras then
        -- One batch call instead of up to 40 index reads. Only reached while auras are
        -- readable (the call is refused otherwise since 12.1.0); a single field can
        -- still be secret, so each is checked below. GetAuras absorbs the throw risk
        -- (compound tokens, hotfixes) and falls back to the index loop itself.
        local complete
        playerAuras, complete = BlizzardAPI.GetAuras("player", "HELPFUL")
        cachedAuras.complete = complete == true
        playerAuras = playerAuras or {}
        for i = 1, #playerAuras do
            local auraData = playerAuras[i]

            if BlizzardAPI.IsSecretValue(auraData) or type(auraData) ~= "table" then
                unresolvedSecrets = unresolvedSecrets + 1
                auraData = {}
            end
            -- Secret since 12.1.0 - see OnUnitAuraUpdate. nil here just drops the
            -- instance-map path; the whitelist and trusted-cache paths still run.
            local instanceID = BlizzardAPI.Unsecret(auraData.auraInstanceID)
            local spellIdIsSecret = BlizzardAPI.IsSecretValue(auraData.spellId)
            local nameIsSecret = BlizzardAPI.IsSecretValue(auraData.name)
            
            if spellIdIsSecret or nameIsSecret then
                -- 12.0 NeverSecret whitelist: Some auras are guaranteed non-secret
                -- even in combat. For these, pcall-access the fields directly -
                -- if readable, skip the instance-map resolution path entirely.
                -- This handles auras gained during combat that have no instance map entry.
                local whitelistResolved = false
                if spellIdIsSecret then
                    local realSpellId = ForceReadNumber(auraData, "spellId")
                    if realSpellId and IsNeverSecretAura(realSpellId) then
                        -- spellId was readable (NeverSecret) despite IsSecretValue
                        -- returning true. Process as a normal non-secret aura,
                        -- force-reading timing the same way rather than trusting
                        -- the generic secret mark.
                        cachedAuras.byID[realSpellId] = true
                        local dur = ForceReadNumber(auraData, "duration")
                        local exp = ForceReadNumber(auraData, "expirationTime")
                        local timingInfo = BuildAuraTiming(dur, exp, auraData.applications)
                        cachedAuras.auraInfo[realSpellId] = timingInfo
                        if instanceID then
                            instanceToSpellMap[instanceID] = realSpellId
                            instanceToTimingMap[instanceID] = timingInfo
                        end
                        -- Try reading name/icon too (also NeverSecret for whitelisted)
                        local realName = ForceReadString(auraData, "name")
                        if realName then
                            cachedAuras.byName[realName] = realSpellId
                            if instanceID then instanceToNameMap[instanceID] = realName end
                        end
                        whitelistResolved = true
                    end
                end

                if not whitelistResolved then
                -- 12.0 Instance Map Resolution: Use instanceID to look up known spellID
                local mappedSpellID = instanceID and instanceToSpellMap[instanceID]
                local mappedName = instanceID and instanceToNameMap[instanceID]

                if mappedSpellID then
                    cachedAuras.byID[mappedSpellID] = true
                    -- Use pre-cached timing from instance map (timing values are secret in combat)
                    local mappedTiming = instanceToTimingMap[instanceID]
                    if mappedTiming then
                        cachedAuras.auraInfo[mappedSpellID] = mappedTiming
                    end
                    if mappedName then
                        cachedAuras.byName[mappedName] = mappedSpellID
                    end
                else
                    -- Instance ID not in our map (new aura gained during combat)
                    unresolvedSecrets = unresolvedSecrets + 1
                end
                end  -- not whitelistResolved
            else
                -- Not secret - process normally and update instance maps
                if auraData.spellId then
                    cachedAuras.byID[auraData.spellId] = true
                    -- Keep timing on this snapshot; an indexed re-read may be denied.
                    local dur = BlizzardAPI.Unsecret(auraData.duration)
                    local exp = BlizzardAPI.Unsecret(auraData.expirationTime)
                    local timingInfo = BuildAuraTiming(dur, exp, auraData.applications)
                    cachedAuras.auraInfo[auraData.spellId] = timingInfo
                    
                    -- Update instance maps (always, so they're current for combat)
                    if instanceID then
                        instanceToSpellMap[instanceID] = auraData.spellId
                        instanceToTimingMap[instanceID] = timingInfo
                        if auraData.name then
                            instanceToNameMap[instanceID] = auraData.name
                        end
                    end
                else
                    cachedAuras.complete = false
                end
                if auraData.name then
                    cachedAuras.byName[auraData.name] = auraData.spellId or true
                end
            end
        end
    end
    
    -- Mark hasSecrets only when there are UNRESOLVED secrets
    -- If all secret auras were resolved via instance map, we have complete data
    if unresolvedSecrets > 0 then
        cachedAuras.hasSecrets = true
    end
    if cachedAuras.hasSecrets then cachedAuras.complete = false end
    
    lastAuraCheck = now
    
    -- If out of combat and we got clean data (no secrets), save as trusted cache
    if not inCombat and cachedAuras.complete then
        -- Reuse the snapshot's subtables when it has them, and share the timing records: a
        -- record is never written after BuildAuraTiming, so a copy per buff per scan bought
        -- nothing (the pre-calculated halfwayThreshold rides along, safe to compare in combat).
        local trusted = trustedOutOfCombatCache
        local trustedByID, trustedByName, trustedInfo = trusted.byID, trusted.byName, trusted.auraInfo
        if trustedByID and trustedByName and trustedInfo then
            wipe(trustedByID)
            wipe(trustedByName)
            wipe(trustedInfo)
        else
            trustedByID, trustedByName, trustedInfo = {}, {}, {}
            trusted.byID, trusted.byName, trusted.auraInfo = trustedByID, trustedByName, trustedInfo
        end
        for k, v in pairs(cachedAuras.byID) do trustedByID[k] = v end
        for k, v in pairs(cachedAuras.byName) do trustedByName[k] = v end
        for k, v in pairs(cachedAuras.auraInfo) do trustedInfo[k] = v end
        lastTrustedCacheTime = now
        
        -- Out of combat, we have authoritative data - prune stale entries.
        -- Prune against the same snapshot: treating a failed enumeration
        -- as "nothing is active" would wipe every instance map wholesale. A secret
        -- instance id is exactly that kind of partial read, so it blocks the prune too.
        if playerAuras then
            local activeInstances = {}
            local partialRead = false
            for i = 1, #playerAuras do
                local instanceID = BlizzardAPI.Unsecret(playerAuras[i].auraInstanceID)
                if instanceID then
                    activeInstances[instanceID] = true
                else
                    partialRead = true
                end
            end
            if not partialRead then
                for instanceID in pairs(instanceToSpellMap) do
                    if not activeInstances[instanceID] then
                        instanceToSpellMap[instanceID] = nil
                        instanceToNameMap[instanceID] = nil
                        instanceToTimingMap[instanceID] = nil
                    end
                end
            end
        end
    end
    
    -- In combat with unresolved secrets: merge trustedOutOfCombatCache as fallback
    if inCombat and not cachedAuras.complete and trustedOutOfCombatCache.byID then
        MergeTrustedCacheFallback(GetTime())
    end
    
    return cachedAuras
end

-- One buff-window read per spell per frame: the latch is asked twice per spell in a build
-- (HasBuffBySpellID, IsInPandemicWindow) and every queue build after the grace.
local windowDownAt, windowDown = {}, {}
local function BuffWindowSaysDown(spellID, now)
    if windowDownAt[spellID] == now then return windowDown[spellID] end
    local id = R1(spellID)
    local seconds = SpellDB and SpellDB.GetSelfAuraSeconds and SpellDB.GetSelfAuraSeconds(id)
    local ok, active, grade = pcall(BlizzardAPI.GetBuffWindowEvidence, id, seconds)
    local down = ok and active == false and grade ~= "none"
    windowDownAt[spellID], windowDown[spellID] = now, down
    return down
end

-- A cast remembered as "buff still up". Aura removals are secret in combat since 12.1.0,
-- so the memory needs its own way out besides the game's pick (NoteSpellRecommended): a spell the
-- game never recommends - a barrier, Rune Tap, a racial on a custom list - otherwise read
-- "already active" until combat ended, long after the buff broke. The spell's OWN cooldown
-- is that way out: once it has finished, the cooldown no longer holds the spell back and
-- the memory must not either. Spells with no cooldown (raid buffs, forms) stay
-- latched, except on WoW Forever (see the buff window check below).
-- ponytail: a buff that outlasts its cooldown (a 60s barrier on a 25s cooldown) is re-offered
-- early; key on the aura's static duration if that shows in play.
local function ActivationLive(spellID)
    local at = inCombatActivations[spellID]
    if not at then return false end
    local now = GetTime()
    if now - at <= ACTIVATION_PICK_GRACE then return true end
    if BlizzardAPI.PeekBaseCooldownSeconds and BlizzardAPI.PeekBaseCooldownSeconds(spellID) > 0
       and BlizzardAPI.IsSpellOnCooldown and not BlizzardAPI.IsSpellOnCooldown(spellID)
       -- a charge still recharging is a cooldown too (the ignore-GCD read misses it)
       and BlizzardAPI.IsSpellAtMaxCharges and BlizzardAPI.IsSpellAtMaxCharges(spellID) then
        inCombatActivations[spellID] = nil
        return false
    end
    -- No game pick (WoW Forever): nothing above ever ends a buff with no cooldown, so one cast
    -- read as "already active" for the rest of the fight (measured 2026-11-27: Slice and Dice
    -- never came back after it ran out). Follow the queue's own buff window instead, the same
    -- one its buff gates read: real evidence first (form, Cooldown Manager icon, swing speed,
    -- a removal seen), else our cast plus the buff's data duration. A "down" from any of them
    -- ends the latch; with no evidence and no known duration it is kept as before.
    if BlizzardAPI.GetBuffWindowEvidence and not (BlizzardAPI.HasGamePick and BlizzardAPI.HasGamePick())
       and BuffWindowSaysDown(spellID, now) then
        inCombatActivations[spellID] = nil
        return false
    end
    return true
end

-- Check if player has a buff by spell ID
local function HasBuffBySpellID(spellID)
    if not spellID then return false end
    
    if ActivationLive(spellID) then return true end
    
    local auras = RefreshAuraCache()
    return auras.byID and auras.byID[spellID]
end

-- Get aura info (duration, expiration, count) by spell ID
local function GetAuraInfo(spellID)
    if not spellID then return nil end
    local auras = RefreshAuraCache()
    return auras.auraInfo and auras.auraInfo[spellID]
end

-- Check if aura is within its refresh window (RefreshWindow, or a periodic heal's refresh lead)
-- Returns true if aura should be allowed to refresh
local function IsInPandemicWindow(spellID)
    local info = GetAuraInfo(spellID)
    if not info then
        -- No timing info available. Two scenarios:
        -- 1) Buff is gone → allow recast (return true)
        -- 2) Buff exists via inCombatActivations but timing data is secret → just cast, full duration
        -- Check inCombatActivations to distinguish: if we KNOW it's active, don't allow refresh
        if ActivationLive(spellID) then
            return false  -- Just cast in combat, assume full duration remaining
        end
        return true  -- No aura info and not tracked → allow
    end
    
    -- A reading taken before our latest cast describes the application that cast replaced
    -- (a refresh in combat brings no readable timing), so it yields to the cast, as above.
    local castAt = inCombatActivations[spellID]
    if castAt and info.readAt and castAt > info.readAt and ActivationLive(spellID) then
        return false
    end

    local duration = info.duration
    local expirationTime = info.expirationTime
    
    -- Auras with 0 duration are permanent/passive - don't consider them for refresh
    if duration <= 0 then return false end
    
    local now = GetTime()
    local remaining = expirationTime - now

    -- Allow the refresh once the buff could lapse inside the next fight: 30% of its duration,
    -- capped by the likely fight length (BlizzardAPI.GetBuffRefreshWindow). The cap is what
    -- keeps a 60-minute buff out of the queue until it would actually drop mid-fight.
    -- expirationTime is a plain Lua number cached out of combat - arithmetic is safe in combat.
    -- The auraInstanceID -> timing mapping (instanceToTimingMap) carries this value into combat
    -- even when the aura API returns secret values for expirationTime directly.
    -- A heal over time where a recast restarts it and loses the ticks left (Forever's
    -- generated PERIODIC_HEALS): it comes back its refresh lead before it ends (its cast time;
    -- an instant HoT as it runs out). Anything else: the shared buff window.
    local pandemicTime
    if SpellDB and SpellDB.IsPeriodicHeal and SpellDB.IsPeriodicHeal(spellID) then
        pandemicTime = BlizzardAPI.GetPeriodicRefreshLead(spellID, SpellDB.IsStackingAura(spellID))
    else
        pandemicTime = RefreshWindow(duration)
    end

    return remaining <= pandemicTime
end

-- Check if player has a buff by exact name. The name is a WEAKER key than the spell ID -
-- distinct spells share names, and a collision here suppresses an ability whose buff is not
-- actually up, which is the opposite of this module's fail-open direction. So it only answers
-- while the ID index is known INCOMPLETE (hasSecrets: aura fields came back secret and some
-- auras resolved to a name but not to an id - the one case where the name is the only
-- evidence there is). When the ID index is complete, its "no" is the answer and this must not
-- second-guess it. In combat the ID index is incomplete by construction (new auras are
-- invisible to the instance maps), and the trusted-cache merge can leave a name-only entry
-- (its byName half does not apply the expiring-buff skip its byID half does).
local function HasBuffByName(buffName)
    if not buffName then return false end
    local auras = RefreshAuraCache()
    if not auras.hasSecrets then return false end
    return auras.byName and auras.byName[buffName]
end

--------------------------------------------------------------------------------
-- Native Spell Classification Functions (12.0 Compliant)
--------------------------------------------------------------------------------

-- Check if spell applies an aura (native classification tables)
-- Returns: isAura, isUniqueAura
local function IsAuraSpell(spellID)
    if not spellID then return false, false end
    
    -- Check our known unique aura table first (fast path)
    if StaticLookup(UNIQUE_AURA_SPELLS, spellID) then
        -- Client-data veto: an aura that stacks is never "unique already active"
        -- (guards the curated list against patch drift)
        if SpellDB and SpellDB.GetAuraMaxStacks and SpellDB.GetAuraMaxStacks(spellID) then
            return true, false
        end
        return true, true
    end
    
    -- Fallback: FormCache ID-based detection for unknown spells
    -- GetFormIDBySpellID returns non-nil for any known shapeshift form spell
    if FormCache and FormCache.GetFormIDBySpellID
            and FormCache.GetFormIDBySpellID(spellID) ~= nil then
        return true, true  -- Treat as unique personal aura
    end

    -- Curated defensive tier: a defensive carrying a sinkAura hint that points at ITS
    -- OWN id is an explicit statement that re-casting REPLACES the buff rather than
    -- adding to it (an absorb barrier throws away whatever shield was left). That is
    -- exactly the judgement this function needs and the one the client data cannot
    -- make: Ironfur stacks per application and carries no stack data, so it is only
    -- safe to suppress a defensive we have named by hand. Identity with the cast id is
    -- required because the redundancy check tests the buff under the CAST id - a hint
    -- pointing elsewhere (Shield Block -> 132404) would look up an aura that is not there.
    if SpellDB and SpellDB.GetDefensiveAuraHint then
        local hint = SpellDB.GetDefensiveAuraHint(spellID)
        if hint and hint.sinkAura == spellID then
            return true, true
        end
    end

    -- Client-data tier: spells whose every effect is a non-stacking self-applied
    -- aura are unique by construction (generated across all classes - covers
    -- curation gaps like Slice and Dice). Pandemic refresh still applies.
    -- Defensives/heals are excluded: their redundancy is curated deliberately,
    -- and application-stacking (Ironfur - each cast adds a stack the data
    -- can't see) must never be suppressed.
    if SpellDB and SpellDB.IsPureSelfAura and SpellDB.IsPureSelfAura(spellID)
        and not (SpellDB.IsDefensiveSpell and SpellDB.IsDefensiveSpell(spellID))
        and not (SpellDB.IsHealingSpell and SpellDB.IsHealingSpell(spellID)) then
        return true, true
    end

    return false, false
end

-- Check if spell is a pet-related ability (known pet-summon table only; the old
-- name-pattern fallback was removed, so unknown pet summons fail-open).
local function IsPetSpell(spellID)
    return StaticLookup(PET_SUMMON_SPELLS, spellID) ~= nil
end

--- True for one of the interchangeable pet summons. Public so the queue builder can enforce
--- that only one ever appears: they are alternatives, not a sequence, and per-spell redundancy
--- cannot see that - with no pet out, every summon you know is individually non-redundant,
--- which is how a Warlock ended up with Felguard, Imp and Felhunter queued at once.
--- Reads PET_SUMMON_EXCLUSIVE, NOT the broader PET_SUMMON_SPELLS: the latter includes Army of
--- the Dead, Feral Spirit and the elementals, which are cooldowns that belong in the queue
--- together. See the note on that table.
function RedundancyFilter.IsPetSummonSpell(spellID)
    if not spellID then return false end
    return StaticLookup(PET_SUMMON_EXCLUSIVE, spellID) ~= nil
end

-- Check if spell is DPS-relevant for rotation queue.
-- When aura detection is blocked, only show spells that are clearly offensive/rotational:
-- static classification (raid buffs, forms/stances) - no name heuristics.
local function IsDPSRelevant(spellID)
    if not spellID then return false end
    
    -- Known raid buffs: Always hide when can't check if active
    if StaticLookup(RAID_BUFF_SPELLS, spellID) then
        return false
    end
    
    -- (Pet summons / Revive Pet are NOT here: pet existence is readable in combat
    -- - step 4 of IsSpellRedundant answers them exactly, and parking them behind
    -- this aura gate hid the summon from a petless class mid-fight.)

    -- Known unique auras (forms/stances): Hide when can't check if active
    if StaticLookup(UNIQUE_AURA_SPELLS, spellID) then
        return false
    end
    
    -- Form/stance spells not already in UNIQUE_AURA_SPELLS: check FormCache
    if FormCache and FormCache.GetFormIDBySpellID
            and FormCache.GetFormIDBySpellID(spellID) ~= nil then
        return false
    end

    -- Default: Include in queue (fail-open for combat relevance)
    return true
end

--------------------------------------------------------------------------------
-- Pet Detection
--------------------------------------------------------------------------------

-- Check if pet is alive (exists AND not dead)
-- The API docs do not mark UnitIsDead's result as secret; the secret check below is only a guard
local function IsPetAlive()
    if not UnitExists("pet") then return false end
    -- UnitIsDead returns true if unit is dead, false if alive
    local ok, isDead = pcall(UnitIsDead, "pet")
    if not ok then return true end  -- Fail-safe: assume alive
    
    -- 12.0: Check if result is secret - fail-open (assume alive if can't determine)
    if BlizzardAPI.IsSecretValue(isDead) then
        return true  -- Fail-open: assume pet is alive
    end
    
    return not isDead
end

--------------------------------------------------------------------------------
-- Rogue Poison Detection (out of combat; in combat step 2 suppresses poisons outright)
--------------------------------------------------------------------------------

-- Poison CAST spell IDs (what C_AssistedCombat recommends) are single-sourced from
-- SpellDB.ROGUE_POISON_CAST_IDS (captured at the top of this file; derived there
-- from CLASS_MAINTAINED_BUFFS.ROGUE). Hour-long buffs, read from the aura cache.

-- Poison AURA spell IDs (what appears in the player's buff list)
-- Source: 12.0 Midnight Exclusion Whitelist
local ROGUE_POISON_BUFF_IDS = {
    -- Lethal Poisons (aura IDs from whitelist)
    [2823] = true,   -- Deadly Poison
    [8679] = true,   -- Wound Poison
    [315584] = true, -- Instant Poison
    [381637] = true, -- Atrophic Poison (non-lethal)
    -- Non-Lethal Poisons (aura IDs from whitelist)
    [3408] = true,   -- Crippling Poison
    [5761] = true,   -- Numbing Poison
}

-- Check if a spell is a Rogue poison application spell
local function IsRoguePoisonSpell(spellID)
    return spellID and ROGUE_POISON_CAST_IDS[spellID]
end

-- Count how many poison buffs are currently active on the player.
-- Out-of-combat only by construction: step 2 of IsSpellRedundant returns for every
-- poison while in combat, so this never runs with cast tracking populated (that
-- table is combat-only and wiped on exit) - the aura cache by buff spell ID.
local function CountActivePoisonBuffs()
    local auras = RefreshAuraCache()
    local count = 0
    local foundNames = {}  -- Track poison names to avoid double-counting

    -- Aura cache by buff spell ID (out of combat, pre-combat buffs).
    -- Also checks cached expirationTime: if less than the refresh window remains,
    -- don't count the poison as "active" - the player should reapply before or at combat start.
    -- expirationTime is a plain Lua number from the out-of-combat snapshot (or instanceToTimingMap),
    -- so the arithmetic is plain.
    if auras.byID then
        local now_poison = GetTime()
        for spellID in pairs(ROGUE_POISON_BUFF_IDS) do
            if auras.byID[spellID] then
                local auraInfo = auras.auraInfo and auras.auraInfo[spellID]
                local expiringSoon = auraInfo
                    and auraInfo.expirationTime and auraInfo.expirationTime > 0
                    and (auraInfo.expirationTime - now_poison) < RefreshWindow(auraInfo.duration)
                if not expiringSoon then
                    local spellInfo = GetCachedSpellInfo(spellID)
                    local name = spellInfo and spellInfo.name
                    if name and not foundNames[name] then
                        count = count + 1
                        foundNames[name] = true
                    end
                end
            end
        end
    end

    return count
end

--------------------------------------------------------------------------------
-- Weapon Enchant Detection (for Shaman Imbues)
--------------------------------------------------------------------------------

-- Weapon imbue cast IDs (shaman imbues, paladin rites, Forever's imbue ranks) are single-sourced from
-- SpellDB.WEAPON_ENCHANT_SPELLS (captured at the top of this file).

-- Check if a spell is a weapon enchant application spell (Shaman imbue)
local function IsWeaponEnchantSpell(spellID)
    return spellID and WEAPON_ENCHANT_SPELLS[spellID]
end

-- Check if main-hand weapon has enchant with sufficient time remaining
-- Returns true if main-hand has active enchant, false otherwise
local function HasActiveWeaponEnchant()
    local hasMainHand, mainHandExpiration = BlizzardAPI.GetWeaponEnhancementInfo(0, true)
    if hasMainHand == nil then return true end
    
    -- Main-hand enchant required. "Expiring soon" is the checklist's own refresh window
    -- (milliseconds remaining vs seconds): one number, so the queue stops hiding the
    -- recast at the same moment the checklist starts offering it.
    if not hasMainHand then return false end
    if mainHandExpiration and not BlizzardAPI.IsSecretValue(mainHandExpiration)
       and (mainHandExpiration / 1000) <= RefreshWindow() then return false end
    
    return true
end

--- Upkeep rather than rotation: a poison, a weapon imbue, or a long-duration self/raid
--- buff. The same set the in-combat suppression below uses, exposed because the options
--- panel must keep them out of a priority list (they stall a list-driven queue).
function RedundancyFilter.IsUpkeepSpell(spellID)
    if not spellID or spellID <= 0 then return false end
    return StaticLookup(NEVER_SECRET_AURA_SPELLS, spellID)
        or IsRoguePoisonSpell(spellID) or IsWeaponEnchantSpell(spellID) or false
end

--------------------------------------------------------------------------------
-- Main Redundancy Check
-- isDefensiveCheck: set for defensive spell selection; skips the checks meant for the offensive queue
-- (already offered as a pre-combat buff, creature type, DPS relevance)
--------------------------------------------------------------------------------

-- Returns redundant, reason. The reason (a constant string, diagnostics only -
-- /jac why prints it) rides as a second return; hot-path callers truncate it
-- for free, matching BlizzardAPI.IsSpellReady's pattern.
function RedundancyFilter.IsSpellRedundant(spellID, profile, isDefensiveCheck)
    if not spellID then return false end

    -- 0. ALREADY OFFERED OUT OF COMBAT. The defensive bar shows missing pre-combat buffs as
    -- clickable icons; listing the same ability in the offensive queue beside them is the
    -- same suggestion twice, and only one of the two can be clicked. The defensive copy wins,
    -- so this queue drops its own. Never applied to the defensive check itself (isDefensiveCheck)
    -- - that is the copy we are keeping.
    if not isDefensiveCheck then
        local PE = GetPrecombatEngine()
        if PE and PE.IsOfferedNow and PE.IsOfferedNow(spellID, profile) then
            return true, "already offered as a pre-combat buff on the defensive bar"
        end
    end

    -- WRONG CREATURE TYPE. The spell data limits some spells to creature types (Forever
    -- Exorcism: Demons and Undead). With the target's type known and outside it, the spell
    -- cannot land. Unknown type keeps the spell.
    if not isDefensiveCheck and BlizzardAPI.IsSpellTypeValidForTarget
       and BlizzardAPI.IsSpellTypeValidForTarget(spellID) == false then
        return true, "it cannot be used on this kind of creature"
    end

    -- AUTO ATTACKS (Forever). A running one is never redundant: the queue sinks it and shows its
    -- swing timer (SpellQueue, RunningAutoSwing). The game's own range checks (nil on retail, so
    -- nothing here applies there) pick between the two. Auto Shot fires from 8 to 35 yards - the
    -- RANGED check (swing type 2) - so between melee reach and 8 yards neither melee nor Auto Shot
    -- works and melee is the one a step away (the game stops Auto Shot there, measured).
    --   Attack yields while Auto Shot can fire;
    --   Auto Shot yields while too close for it: out of its range and in melee or within 10 yd
    --   (out of range far away it stays - the pull - and the queue greys it).
    -- Unknown ranged reach does not establish that Auto Shot can fire.
    if (spellID == AUTO_ATTACK_SPELL or spellID == AUTO_SHOT_SPELL) and BlizzardAPI.IsForever() then
        local ranged = BlizzardAPI.AbilityInRange(AUTO_SHOT_SPELL)
        if ranged == nil then ranged = BlizzardAPI.IsTargetInSwingRange(2) end
        local melee = BlizzardAPI.AbilityInRange(AUTO_ATTACK_SPELL)
        if spellID == AUTO_ATTACK_SPELL then
            if ranged == true and C_SpellBook.IsSpellKnown(AUTO_SHOT_SPELL) then
                return true, "Auto Shot can fire: Attack would only walk in"
            end
        else
            local tooClose = melee == true
                or (ranged == false and SpellDB and SpellDB.IsTargetWithin and SpellDB.IsTargetWithin(10) == true)
            if tooClose then
                return true, "inside Auto Shot's minimum range: Attack instead"
            end
        end
    end

    -- SIBLING OF AN IN-FLIGHT APPLICATION. While a maintained-group member (a poison,
    -- shield, paladin aura) is CASTING, AC re-demands the group through its own preferred
    -- member - the in-flight aura hasn't landed, so the group still reads missing - and
    -- the queue flashes a sibling for exactly the cast's duration (observed live:
    -- Crippling recommended while Atrophic was mid-cast). Every member of the casting
    -- spell's group is redundant until that cast resolves; the hold is bounded by the
    -- cast itself. With a dual-slot talent (two lethals) this delays a LEGITIMATE next
    -- demand by those same few seconds - the cheap direction; it reappears at cast end.
    -- Only a group member can match, so the cast is read for those alone.
    local grp = MAINTAINED_GROUP_OF[R1(spellID)]
    if grp then
        local castGroup = MaintainedGroupOfCast()
        if castGroup and castGroup[R1(spellID)] then
            return true, "same buff group as the application in flight"
        end
    end
    -- Same rule for the settle window AFTER the cast: a group with a freshly-applied
    -- member (PrecombatEngine's applied-latch) keeps its siblings out of the queue while
    -- the demand API catches up to the cast - it lags a few seconds behind even
    -- Blizzard's own visible slot, and those seconds were the queue's sibling flash.
    -- The applied spell ITSELF is checked first and for every maintained kind, imbues
    -- included: at completion the clickable offer drops at once (the latch), which
    -- releases the "already offered" suppression above - and the steady-state check
    -- that should take over (aura up / weapon enchant present) cannot yet see the
    -- application, because that is the very lag the latch exists for. Without this the
    -- just-applied imbue was briefly unsuppressed on BOTH surfaces, exactly when AC's
    -- lagging demand could still put it in the queue with the assist glow.
    local PE = GetPrecombatEngine()
    if PE and PE.IsClassBuffFresh and PE.IsClassBuffFresh(spellID) then
        if PE.IsBuffRefused and PE.IsBuffRefused(spellID) then
            return true, "refused: a stronger effect of the same kind is already on you"
        end
        return true, "just applied - waiting for the buff to register"
    end
    if grp and PE and PE.IsClassBuffFresh then
        for id in pairs(grp) do
            if PE.IsClassBuffFresh(id) then
                return true, "a member of this buff group was just applied"
            end
        end
    end
    if PE and PE.IsPreparationFamilySatisfied then
        if PE.IsPreparationFamilySatisfied(spellID) then
            return true, "a preparation buff from this family is active and does not need this recast"
        end
        if PE.IsPreparationFamilyActive and PE.IsPreparationFamilyActive(spellID) then
            return false
        end
    end

    local debugMode = GetDebugMode()

    -- 1. FORM/STANCE REDUNDANCY (check FIRST - unaffected by 12.0 secrets)
    -- Stance bar APIs are client-side UI state, always accessible
    -- If this is a form spell and we're already in that form, skip it
    if FormCache then
        local targetFormID = FormCache.GetFormIDBySpellID(spellID)
        if targetFormID then
            local currentFormID = FormCache.GetActiveForm()
            if targetFormID == currentFormID then
                if debugMode then
                    local spellInfo = GetCachedSpellInfo(spellID)
                    local spellName = spellInfo and spellInfo.name or tostring(spellID)
                    DebugPrintThrottled("form_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: " .. spellName .. " - already in form " .. targetFormID)
                end
                return true, "already in that form/stance"
            end
            -- Not in it, and that is the whole answer: falling through asked the aura
            -- snapshot, which still held the form the fight was pulled in (shift Cat ->
            -- Bear and Cat Form read "already active" until combat ended).
            return false
        else
            -- Fallback: spell not in FormCache mapping - compare localized spell name
            -- directly against the active form name (both strings are from the game,
            -- so this comparison is locale-safe regardless of client language).
            local spellInfo = GetCachedSpellInfo(spellID)
            if spellInfo and spellInfo.name then
                local name = spellInfo.name
                local currentFormName = FormCache.GetActiveFormName()
                if currentFormName and currentFormName == name then
                    if debugMode then
                        DebugPrintThrottled("form_name_" .. name, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: " .. name .. " - already active (name match)")
                    end
                    return true, "already in that form (name match)"
                end
            end
        end
    end
    
    -- 2. MAINTENANCE BUFF COMBAT SUPPRESSION
    -- Long-duration maintenance buffs (poisons, imbues, raid buffs, rites) should never
    -- take priority over DPS mid-combat. Filter them out - they can wait until combat ends.
    -- Covers aura IDs (NEVER_SECRET_AURA_SPELLS) and cast IDs (poison/imbue cast tables).
    if UnitAffectingCombat("player") then
        if StaticLookup(NEVER_SECRET_AURA_SPELLS, spellID) or IsRoguePoisonSpell(spellID) or IsWeaponEnchantSpell(spellID) then
            return true, "maintenance buff suppressed during combat (re-offered after combat)"
        end
    end

    -- Cooldown/usability filtering is SpellQueue's (BlizzardAPI.IsSpellUsable / IsSpellReady):
    -- PassesSpellFilters asks usability before it gets here; PassesRotationFilters does not, so a
    -- spell on cooldown can be moved back in the queue instead of dropped
    
    -- Incomplete aura data: hasSecrets is the authoritative indicator (set whenever the
    -- cache was built from the instance maps rather than a full readable scan).
    local auras = RefreshAuraCache()
    local auraDataIncomplete = auras and auras.hasSecrets
    
    -- If cache has UNRESOLVED secrets, filter non-DPS spells as safety measure
    -- EXCEPTION 1: Defensive checks bypass this filter (heals are not "DPS-relevant" but are valid defensives)
    -- EXCEPTION 2: If we have no trusted cache (logged in during combat), fail-open to avoid hiding valid spells
    -- EXCEPTION 3: Skip if we have definitive knowledge about this spell's state:
    --   - cachedAuras.byID[spellID]: resolved present via instance map → let unique aura check handle it
    --   - combatRemovedSpellIDs[spellID]: explicitly removed during combat → let unique aura check handle it
    -- IMPORTANT: Continue to remaining checks (pet/stealth/mount/etc) even when aura data incomplete
    if auraDataIncomplete then
        -- Skip non-DPS gate if we know this specific spell's state (present or removed)
        local spellStateKnown = (auras.byID and auras.byID[spellID]) or combatRemovedSpellIDs[spellID]
        
        if not spellStateKnown then
            -- Check if we have any trusted pre-combat data to validate against
            local hasTrustedData = trustedOutOfCombatCache.byID and next(trustedOutOfCombatCache.byID)
            
            -- Never for defensive checks, and otherwise only with trusted data: without a
            -- pre-combat snapshot, fail-open (allow spell through) to avoid false negatives
            if not isDefensiveCheck and not IsDPSRelevant(spellID) then
                if hasTrustedData then
                    -- Have pre-combat snapshot - safe to filter non-DPS spells
                    if debugMode then
                        local spellInfo = GetCachedSpellInfo(spellID)
                        local spellName = spellInfo and spellInfo.name or "Unknown"
                        DebugPrintThrottled("nondps_" .. spellID, "|cff66ccffJAC|r |cffff6666FILTERED|r: " .. spellName .. " (ID: " .. spellID .. ") - Non-DPS spell (unresolved secrets in cache, have trusted cache)")
                    end
                    return true, "aura data partly secret; non-rotational spell hidden as a safety measure"
                else
                    -- No trusted cache - fail-open for safety (avoid hiding valid spells)
                    if GetDebugMode() then
                        local spellInfo = GetCachedSpellInfo(spellID)
                        local spellName = spellInfo and spellInfo.name or "Unknown"
                        print("|cff66ccffJAC|r |cffffff00ALLOWED|r: " .. spellName .. " (ID: " .. spellID .. ") - No trusted cache, fail-open")
                    end
                end
            end
        end
        -- Fall through for both defensive checks AND DPS-relevant spells
        -- Continue to pet/stealth/mount checks even when aura checks are blocked
    end
    
    local spellInfo = GetCachedSpellInfo(spellID)
    if not spellInfo or not spellInfo.name then return false end
    
    local spellName = spellInfo.name
    local isKnownAuraSpell, isUniqueAura = IsAuraSpell(spellID)

    -- 3. AURA SPELL REDUNDANCY
    -- IMPORTANT: Only filter auras that are UNIQUE (can't stack) and not in pandemic window
    -- Many abilities can stack (Immolation Aura, etc.) - trust Assisted Combat's judgment
    if isKnownAuraSpell then
        -- Only UNIQUE_AURA spells should be filtered when active
        -- Non-unique auras may stack or have other reasons to recast
        if isUniqueAura then
            -- Check if buff is active
            local hasBuff = HasBuffBySpellID(spellID) or HasBuffByName(spellName)
            
            if hasBuff then
                -- Check pandemic window - allow refresh if aura is about to expire
                if IsInPandemicWindow(spellID) then
                    if debugMode then
                        DebugPrintThrottled("pandemic_" .. spellID, "|cff66ccffJAC|r |cff00ff00ALLOWED|r: " .. spellName .. " - unique aura in pandemic window, refresh allowed")
                    end
                    return false  -- Allow the cast
                end

                if debugMode then
                    DebugPrintThrottled("aura_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: " .. spellName .. " - unique aura already active (not in pandemic window)")
                end
                return true, "its buff is already active (reappears in the pandemic refresh window)"
            end
        else
            -- Non-unique aura spells: trust Assisted Combat
            -- These may stack, refresh for damage, or have other valid reasons
            if debugMode and (HasBuffBySpellID(spellID) or HasBuffByName(spellName)) then
                DebugPrintThrottled("nonunique_" .. spellID, "|cff66ccffJAC|r |cff00ff00ALLOWED|r: " .. spellName .. " - non-unique aura, may stack or have refresh benefit")
            end
        end
    end
    
    -- 4. PET SPELL REDUNDANCY
    -- Revive Pet: redundant if pet is ALIVE (can't revive alive pet)
    -- Summon Pet: redundant if pet EXISTS (alive or dead - already have a pet)
    if IsPetReviveSpell(spellID) then
        -- Revive is redundant only if pet is alive
        if IsPetAlive() then
            if debugMode then
                DebugPrintThrottled("petrez_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: Revive Pet but pet is alive")
            end
            return true, "pet is alive"
        end
    else
        -- Pet summon spells: redundant if any pet exists
        if IsPetSpell(spellID) and HasPetUI() then
            if debugMode then
                DebugPrintThrottled("petsummon_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: Pet summon but pet already exists")
            end
            return true, "pet already exists"
        end
    end
    
    -- 5. STEALTH REDUNDANCY
    -- Use IsStealthed() API - more reliable than buff checking
    if IsStealthSpell(spellID) then
        if IsStealthed() then
            if debugMode then
                DebugPrintThrottled("stealth_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: Stealth spell but already stealthed")
            end
            return true, "already stealthed"
        end
    end
    
    -- 6. MOUNT REDUNDANCY
    -- Use IsMounted() API
    if IsMounted() then
        -- Check if this is a mount spell (avoid false positives)
        if IsMountSpell(spellID) then
            if debugMode then
                DebugPrintThrottled("mount_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: Mount spell but already mounted")
            end
            return true, "already mounted"
        end
    end
    
    -- 7. ROGUE POISON REDUNDANCY
    -- Out of combat: Rogues can have max 2 poisons active (1 lethal + 1 non-lethal)
    -- If both slots are filled, all poison suggestions are redundant
    -- (In-combat suppression handled by step 2 above)
    if IsRoguePoisonSpell(spellID) then
        local activePoisons = CountActivePoisonBuffs()
        if activePoisons >= 2 then
            return true, "both poison slots already active"
        end
    end
    
    -- 8. WEAPON ENCHANT REDUNDANCY (Shaman Imbues)
    -- Out of combat: if weapon already has active enchant with sufficient time, skip it
    -- (In-combat suppression handled by step 2 above)
    if IsWeaponEnchantSpell(spellID) then
        if HasActiveWeaponEnchant() then
            if debugMode then
                DebugPrintThrottled("enchant_" .. spellID, "|cff66ccffJAC|r |cffff6666REDUNDANT|r: " .. spellName .. " - weapon enchant already active with time remaining")
            end
            return true, "weapon enchant already active with time remaining"
        else
            if debugMode then
                DebugPrintThrottled("enchantok_" .. spellID, "|cff66ccffJAC|r |cff00ff00ALLOWED|r: " .. spellName .. " - weapon enchant needed (missing or expiring)")
            end
        end
    end
    
    return false
end

--------------------------------------------------------------------------------
-- Debug / Diagnostic Functions
--------------------------------------------------------------------------------

-- Expose aura cache for diagnostics
function RedundancyFilter.GetAuraCache()
    return RefreshAuraCache()
end