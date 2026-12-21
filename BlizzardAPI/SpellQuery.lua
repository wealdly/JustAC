-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Spell Info, Usability, Rotation API, Worn Gear Checks, Availability
-- Extends the JustAC-BlizzardAPI library. Loaded by JustAC.toc after SecretValues.lua.
local SUBMAJOR, SUBMINOR = "JustAC-BlizzardAPI-SpellQuery", 3
local Sub = LibStub:NewLibrary(SUBMAJOR, SUBMINOR)
if not Sub then return end
local BlizzardAPI = LibStub("JustAC-BlizzardAPI")

-- Hot path cache
local GetTime    = GetTime
local pcall      = pcall
local type       = type
local tostring   = tostring
local wipe       = wipe
local ipairs     = ipairs
local geterrorhandler = geterrorhandler
local IsPlayerSpell = C_SpellBook.IsSpellKnown
local function IsSpellInBook(spellID, isPet)
    local bank = isPet and Enum.SpellBookSpellBank.Pet or Enum.SpellBookSpellBank.Player
    return C_SpellBook.IsSpellInSpellBook(spellID, bank, false)
end
local C_Spell_IsSpellPassive            = C_Spell and C_Spell.IsSpellPassive
local C_Spell_GetSpellInfo              = C_Spell and C_Spell.GetSpellInfo
local C_Spell_GetSpellCooldown          = C_Spell and C_Spell.GetSpellCooldown
local C_Spell_IsSpellUsable             = C_Spell and C_Spell.IsSpellUsable
local C_Spell_GetOverrideSpell          = C_Spell and C_Spell.GetOverrideSpell
local C_SpellActivationOverlay_IsSpellOverlayed = C_SpellActivationOverlay and C_SpellActivationOverlay.IsSpellOverlayed
local GetInventoryItemID                = GetInventoryItemID ---@diagnostic disable-line: undefined-global
-- The bare global is a 12.0 deprecation shim on both clients; C_ActionBar remains without it.
local HasAction = HasAction
if not HasAction then HasAction = C_ActionBar and C_ActionBar.HasAction end
local IsSecretValue = BlizzardAPI.IsSecretValue

--------------------------------------------------------------------------------
-- Addon Access & Profile Management
--------------------------------------------------------------------------------

local cachedAddon = nil
local function GetAddon()
    if not cachedAddon then
        cachedAddon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true)
    end
    return cachedAddon
end

-- Expose for other modules that need cached addon access
BlizzardAPI.GetAddon = GetAddon

function BlizzardAPI.GetProfile()
    local addon = GetAddon()
    if not addon or not addon.db then return nil end
    return addon.db.profile
end

local cachedDebugMode = false

function BlizzardAPI.GetDebugMode()
    return cachedDebugMode
end

-- Event-only invalidation: called from Options/Core.lua on toggle,
-- RefreshConfig() on profile change, and InitializeCaches() on login.
function BlizzardAPI.RefreshDebugMode()
    local profile = BlizzardAPI.GetProfile()
    cachedDebugMode = profile and profile.debugMode or false
end

local function GetDebugMode()
    return BlizzardAPI.GetDebugMode()
end

--------------------------------------------------------------------------------
-- Spell Info & Rotation API
--------------------------------------------------------------------------------

function BlizzardAPI.GetSpellInfo(spellID)
    if not spellID or spellID == 0 then return nil end
    if not C_Spell_GetSpellInfo then return nil end
    return C_Spell_GetSpellInfo(spellID)
end

-- Spell info cache for GetCachedSpellInfo (prevents duplicate API calls)
local spellInfoCache = {}

function BlizzardAPI.GetCachedSpellInfo(spellID)
    if not spellID or spellID == 0 then return nil end

    -- Return immediately if already cached to avoid repeated API calls
    local cached = spellInfoCache[spellID]
    if cached then return cached end

    -- Cache spells to prevent duplicate API calls (200~ max spells per character)
    local spellInfo = BlizzardAPI.GetSpellInfo(spellID)
    if not spellInfo then return nil end

    spellInfoCache[spellID] = spellInfo
    return spellInfo
end

-- The game draws Attack as the form's own attack (SpellShapeshiftForm.AttackIconFileID, client
-- 1.60.1.71139): the cat's claws and the bear's paw.
local FORM_ATTACK_ICON = { [1] = 132116, [5] = 132143, [8] = 132143 }   -- Cat, Bear, Dire Bear

--- Attack's picture now. It follows the form and the weapon, so it is never cached; nil = unknown.
function BlizzardAPI.GetAttackIcon()
    local form = GetShapeshiftFormID and GetShapeshiftFormID()
    local icon = form and FORM_ATTACK_ICON[form]
    if icon then return icon end
    local GetTexture = C_Spell and C_Spell.GetSpellTexture
    icon = GetTexture and GetTexture(6603)
    return icon
end

function BlizzardAPI.ClearSpellCache()
    wipe(spellInfoCache)
    if BlizzardAPI.InvalidateBarSpells then BlizzardAPI.InvalidateBarSpells() end
end

-- Passive filter for ids arriving from Blizzard's assist APIs. Their data can hand
-- back a passive (observed live: a passive talent's id as the "next cast" on a
-- Priest) - the id is real, just not castable, so showing it draws a suggestion
-- nothing can press. IsSpellAvailable already refuses passives for OUR lists; these
-- two ingest points returned Blizzard's ids verbatim, bypassing it. Memoized:
-- passive-ness is static spell data, and the demand probe runs per queue build.
-- Two sources, because they disagree: the SPELL's own passive flag, and the SPELLBOOK
-- ENTRY's. A talent can turn a castable button passive without touching the spell (Ret's
-- Crusading Strikes: Crusader Strike 35395 still reads known, usable and non-passive, while
-- its spellbook entry says Passive and the button cannot be pressed). Memoized; wiped with
-- the availability cache on talent/spec/spellbook changes, since the book half can flip.
local passiveMemo = {}
local function IsPassiveID(spellID)
    local v = passiveMemo[spellID]
    if v ~= nil then return v end
    v = false
    if C_Spell_IsSpellPassive then
        local ok, isPassive = pcall(C_Spell_IsSpellPassive, spellID)
        v = (ok and isPassive) and true or false
    end
    if not v and C_SpellBook and C_SpellBook.FindSpellBookSlotForSpell and C_SpellBook.GetSpellBookItemInfo then
        local ok, slot, bank = pcall(C_SpellBook.FindSpellBookSlotForSpell, spellID)
        if ok and slot then
            local okI, info = pcall(C_SpellBook.GetSpellBookItemInfo, slot,
                bank or (Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player) or 0)
            if okI and type(info) == "table" and info.isPassive == true then v = true end
        end
    end
    passiveMemo[spellID] = v
    return v
end
-- Exported for gates that deliberately can't use IsSpellAvailable (its castability
-- half wrongly rejects form-gated spells) but still need its passive refusal.
BlizzardAPI.IsPassiveSpell = IsPassiveID

-- checkForVisibleButton: true=visible only, false=include hidden (macro conditionals)
local function QueryNextCastSpell(checkForVisibleButton)
    if not C_AssistedCombat or not C_AssistedCombat.GetNextCastSpell then return nil end
    local success, result = pcall(C_AssistedCombat.GetNextCastSpell, checkForVisibleButton)
    if success and result and type(result) == "number" and result > 0 then
        -- nil, not the passive: "no demand" lets every caller's fallback chain run,
        -- where a passive id would freeze slot 1 / the demand hold on a dead entry.
        -- EXCEPT the assist's own wait placeholders ("Waiting for Energy" and kin):
        -- they are passive-flagged in DB2 but are the engine's DELIBERATE display
        -- state, and the renderer has first-class handling for them (isWaitingSpell,
        -- WAIT label). Filtering them silently killed the wait icon and let the
        -- ranked tail shift up into the AC slot (regression, user-reported on Feral:
        -- base Moonfire wearing the primary glow while Blizzard's button showed the
        -- watch). Detected by the shared timer icon 134377 - the same locale-safe
        -- check the renderer uses; file ids are identical across locales.
        if IsPassiveID(result) and not BlizzardAPI.IsWaitPlaceholder(result) then
            return nil
        end
        return result
    end
    return nil
end

--- The game's pick, including abilities with no visible bar button (behind a macro
--- conditional or off the bars). A per-spell Never suggested hides any one of them.
function BlizzardAPI.GetNextCastSpell()
    return QueryNextCastSpell(false)
end

--- Highlight-mode lookahead: always calls GetNextCastSpell(true) so the engine
--- skips spells that have no visible action bar button. When a blacklisted spell
--- is hidden from bars (removed or behind a modifier macro), this returns the
--- next spell Blizzard would highlight instead.
function BlizzardAPI.GetHighlightCastSpell()
    return QueryNextCastSpell(true)
end

--- Demand probe: the opposite of the highlight lookahead - always includes spells
--- with NO visible action-bar button. The pre-combat engine reads the assisted
--- rotation's current maintained-buff demand through this: poisons and shields
--- rarely sit on anyone's bars, so the visible-only variants never surface them.
function BlizzardAPI.GetAnyNextCastSpell()
    return QueryNextCastSpell(false)
end

-- The ids the last WithAdditions pass ADDED to the game's pool: abilities the game itself
-- never recommends (its live list omits them). Safe Lead evidence class 1 reads this.
local insertedIDs = {}
--- By the id the queue shows or by its base: an inserted ability can be on screen in
--- another form (a transform's override) while the set holds the id it was added as.
function BlizzardAPI.IsInsertedSpell(spellID)
    if spellID == nil then return false end
    if insertedIDs[spellID] then return true end
    local base = BlizzardAPI.ResolveBaseSpellID and BlizzardAPI.ResolveBaseSpellID(spellID)
    return base ~= nil and insertedIDs[base] == true
end

--- The ordering setting as it takes effect: "Use my order exactly" turns ranking off
--- whichever order is chosen. One reading for the queue build and for the pool additions,
--- which only belong in the pool while theorycraft is actually timing them.
--- @return string "off" | "ac" | "simc"
function BlizzardAPI.GetEffectiveOrdering(profile)
    if not profile then return "simc" end
    if profile.orderExact then return "off" end
    return profile.contextOrder or "simc"
end

-- Blizzard's rotation list can omit core abilities (field report: the Devourer list is five
-- spells, with no Voidblade). Part of what SimC ordering means: append every SimC ability the
-- addon can time by itself (RotationImport.GetInsertable) that the character knows. Everything
-- downstream - cooldown and usability filters, SimC ranking and gates - treats them like any
-- other pool spell.
local function WithAdditions(list)
    wipe(insertedIDs)
    local profile = BlizzardAPI.GetProfile()
    if not profile or BlizzardAPI.GetEffectiveOrdering(profile) ~= "simc" then
        return list
    end
    local RI = LibStub("JustAC-RotationImport", true)
    local simc = RI and RI.GetInsertable and RI.GetInsertable()
    if not simc then return list end
    local SpellDB = LibStub("JustAC-SpellDB", true)

    -- Same BUTTON, not same id: the SimC data and Blizzard's list can name one ability
    -- by different ids across an override chain.
    -- Forever: same button across RANKS too (a bar keeps the rank it was dragged with).
    local rankOf = RI.RankBase
    local have = {}
    for i = 1, #list do
        have[list[i]] = true
        have[BlizzardAPI.ResolveSpellID(list[i]) or list[i]] = true
        if rankOf then have[rankOf(list[i])] = true end
    end
    local out
    for i = 1, #simc do
        local raw = simc[i]
        local id = BlizzardAPI.ResolveKnownSpellID(raw)
        if id and not have[id] and not have[raw] and not (rankOf and have[rankOf(id)])
           and not (SpellDB and SpellDB.IsOffensiveSpell and not SpellDB.IsOffensiveSpell(id)) then
            if not out then
                out = {}
                for j = 1, #list do out[j] = list[j] end   -- never grow Blizzard's own table
            end
            out[#out + 1] = id
            insertedIDs[id] = true
            have[id], have[raw] = true, true
            if rankOf then have[rankOf(id)] = true end
        end
    end
    return out or list
end

--- The engine's own "wait" answer: a passive-flagged spell wearing the shared timer
--- icon. It is a DELIBERATE display state, not a real recommendation, and it is the
--- second shape a wait arrives in - the first being no answer at all. Three places
--- tested the icon id by hand; the id is locale-safe but the test is worth naming.
function BlizzardAPI.IsWaitPlaceholder(spellID)
    if not spellID then return false end
    local info = BlizzardAPI.GetCachedSpellInfo(spellID)
    return (info and info.iconID == 134377) or false
end

local barSpells   -- cached GetBarSpells result; nil = rescan (bar or spellbook changed)

--- Every distinct spell on the action bars as { slot, id } in slot order, through the
--- placeholder-filtering GetActionInfo. THE bar walk: the pool and the probes share it, so
--- they sample the same spells. Cached until the bars or the spellbook change.
function BlizzardAPI.GetBarSpells()
    if barSpells then return barSpells end
    local out, have = {}, {}
    for slot = 1, 180 do
        local kind, id = BlizzardAPI.GetActionInfo(slot)
        if kind == "spell" and type(id) == "number" and id > 0 and not have[id] then
            have[id] = true
            out[#out + 1] = { slot = slot, id = id }
        end
    end
    barSpells = out
    return out
end

local barRankOf   -- rank-1 id -> the rank of that ability on the bars; nil = rebuild
local foreverSpellbookSpells

function BlizzardAPI.InvalidateBarSpells()
    barSpells, barRankOf = nil, nil
end

local rotationImportRef   -- resolved on first use; a missing module is asked again

--- Forever: which rank of a spell's chain the player presses - the one on their bars (a
--- button keeps the rank it was dragged with, and the hotkey is there), else the highest
--- they know. nil when the spell has no ranks, i.e. always on retail.
local function PressedRank(spellID)
    if not rotationImportRef then rotationImportRef = LibStub("JustAC-RotationImport", true) end
    local RI = rotationImportRef
    local chain = RI and RI.RankChain and RI.RankChain(spellID)
    if not chain then return nil end
    if not barRankOf then
        barRankOf = {}
        for _, s in ipairs(BlizzardAPI.GetBarSpells()) do
            local c = RI.RankChain(s.id)
            if c and not barRankOf[c[1]] then barRankOf[c[1]] = s.id end
        end
    end
    return barRankOf[chain[1]] or RI.HighestKnownRank(spellID)
end

local function ReadForeverSpellbook()
    local out = {}
    local bank = Enum.SpellBookSpellBank.Player
    local function AddSpell(id)
        if id and BlizzardAPI.IsSpellAvailable(id) then out[#out + 1] = id end
    end
    local function ReadSlot(slot)
        local info = C_SpellBook.GetSpellBookItemInfo(slot, bank)
        if not info or info.isPassive or info.isOffSpec then return end
        if info.itemType == Enum.SpellBookItemType.Spell then
            AddSpell(info.spellID)
        elseif info.itemType == Enum.SpellBookItemType.Flyout then
            local _, _, numSlots, known = GetFlyoutInfo(info.actionID)
            if not known then return end
            for i = 1, numSlots do
                local id, overrideID, slotKnown = GetFlyoutSlotInfo(info.actionID, i)
                if slotKnown then AddSpell(overrideID or id) end
            end
        end
    end
    -- Skill lines can have gaps, so a flat scan stopping at the first nil loses tabs.
    for line = 1, C_SpellBook.GetNumSpellBookSkillLines() do
        local info = C_SpellBook.GetSpellBookSkillLineInfo(line)
        if info then
            for i = 1, info.numSpellBookItems do ReadSlot(info.itemIndexOffset + i) end
        end
    end
    return out
end

--- Every castable spell in the player's spellbook (no passives, no off-spec entries, flyouts
--- opened), read fresh. Empty when the spellbook cannot be read.
function BlizzardAPI.ReadSpellbookSpells()
    local ok, spells = pcall(ReadForeverSpellbook)
    if ok and type(spells) == "table" then return spells end
    return {}
end

local function ForeverLearnedPool()
    local RI = LibStub("JustAC-RotationImport", true)
    local out, have = {}, {}
    local function AddSpell(id)
        local base = RI and RI.RankBase(id) or id
        if have[base] or IsPassiveID(id) or (RI and not RI.IsClassAbility(id)) then return end
        have[base] = true
        out[#out + 1] = id
    end
    for _, s in ipairs(BlizzardAPI.GetBarSpells()) do
        -- Class abilities only: a bar also carries tracking, professions and racials.
        AddSpell(s.id)
    end
    if not foreverSpellbookSpells then
        local ok, spells = pcall(ReadForeverSpellbook)
        if not ok then
            geterrorhandler()(spells)
            return #out > 0 and out or nil
        end
        foreverSpellbookSpells = spells
    end
    for _, id in ipairs(foreverSpellbookSpells) do
        AddSpell(PressedRank(id) or id)
    end
    return #out > 0 and out or nil
end

--- Forever's full pool: bar spells plus learned player-spellbook class abilities
--- (also for gameOnly callers), plus every known imported Forever ability, at
--- the rank they would press (WithAdditions + RotationImport's rank chains).
local function ForeverPool(gameOnly)
    local learned = ForeverLearnedPool()
    if gameOnly then return learned end
    local out = WithAdditions(learned or {})
    return #out > 0 and out or nil
end

--- The rotation pool: the game's list plus the abilities theorycraft ordering can time
--- (WithAdditions). gameOnly = the game's own list alone - what "the rotation changed"
--- compares against, which must not depend on which ordering happened to be on.
--- Forever has no Assisted Combat. Its learned player-spellbook abilities and bar spells
--- stand in for the game's pool, with the generated class/DPS admission list and downstream
--- role/redundancy filters excluding non-damage upkeep and utility.
function BlizzardAPI.GetRotationSpells(gameOnly)
    if BlizzardAPI.IsForever() then return ForeverPool(gameOnly) end
    if not C_AssistedCombat or not C_AssistedCombat.GetRotationSpells then return nil end

    local success, result = pcall(C_AssistedCombat.GetRotationSpells)
    if not (success and type(result) == "table" and #result > 0) then return nil end
    local hasPassive = false
    for i = 1, #result do
        if type(result[i]) ~= "number" or result[i] <= 0 then
            return nil
        end
        if IsPassiveID(result[i]) then hasPassive = true end
    end
    -- Same filter as the demand probe. Copy only on a hit: the common case
    -- (no passives) returns Blizzard's table untouched.
    if hasPassive then
        local filtered = {}
        for i = 1, #result do
            if not IsPassiveID(result[i]) then filtered[#filtered + 1] = result[i] end
        end
        if #filtered == 0 then return nil end
        return gameOnly and filtered or WithAdditions(filtered)
    end
    return gameOnly and result or WithAdditions(result)
end

function BlizzardAPI.IsAssistedCombatAvailable()
    if not C_AssistedCombat or not C_AssistedCombat.IsAvailable then return false, "API not available" end

    local success, isAvailable, failureReason = pcall(C_AssistedCombat.IsAvailable)
    if success then
        return isAvailable, failureReason
    end
    return false, "API call failed"
end

local spellDBRef   -- resolved on first use; a missing module is asked again, never latched

--- The WoW Forever client - SpellDB.IsForever, the one definition (SpellDB loads first, and
--- the Data files need it). Every Forever-only path keys off this property of the CLIENT, so
--- retail never takes one because Assisted Combat is briefly unavailable (low level,
--- loading screens).
function BlizzardAPI.IsForever()
    if not spellDBRef then
        spellDBRef = LibStub("JustAC-SpellDB", true)
        if not spellDBRef then return false end
    end
    return spellDBRef.IsForever() or false
end

--- Is there a game pick to own slot 1? The ONE question behind the no-pick rules (lead
--- mode, which pool entries may be inserted, the options greyed out). Forever has none.
function BlizzardAPI.HasGamePick()
    return not BlizzardAPI.IsForever()
end

function BlizzardAPI.HasAssistedCombatActionButtons()
    if not C_ActionBar or not C_ActionBar.HasAssistedCombatActionButtons then return false end

    local success, result = pcall(C_ActionBar.HasAssistedCombatActionButtons)
    return success and result or false
end

function BlizzardAPI.GetActionInfo(slot)
    if not slot or not HasAction(slot) then return nil, nil, nil, nil end

    local actionType, id, subType, spell_id_from_macro = GetActionInfo(slot)

    -- Filter Assisted Combat placeholder slots (Blizzard uses subType == "assistedcombat")
    if actionType == "spell" and (subType == "assistedcombat" or (type(id) == "string" and id == "assistedcombat")) then
        return nil, nil, nil, nil
    end

    return actionType, id, subType, spell_id_from_macro
end

function BlizzardAPI.ValidateAssistedCombatSetup()
    local debugMode = GetDebugMode()
    local issues = {}

    -- Check API availability
    local isAvailable, failureReason = BlizzardAPI.IsAssistedCombatAvailable()
    if not isAvailable then
        issues[#issues + 1] = "Assisted Combat not available: " .. (failureReason or "unknown reason")
    end

    -- Check action buttons
    local hasActionButtons = BlizzardAPI.HasAssistedCombatActionButtons()
    if not hasActionButtons then
        issues[#issues + 1] = "No assisted combat action buttons found"
    end

    -- Check if we can get rotation spells
    local rotationSpells = BlizzardAPI.GetRotationSpells()
    if not rotationSpells or #rotationSpells == 0 then
        issues[#issues + 1] = "No rotation spells returned (may be normal out of combat)"
    end

    if debugMode then
        if #issues == 0 then
            print("|JAC| Assisted Combat setup validation: ALL GOOD")
        else
            print("|JAC| Assisted Combat setup validation: " .. #issues .. " issues found")
            for i, issue in ipairs(issues) do
                print("|JAC|   " .. i .. ". " .. issue)
            end
        end
    end

    return #issues == 0, issues
end

-- Raw values (may be secret); Cooldown widget handles them
function BlizzardAPI.GetSpellCooldown(spellID)
    if not C_Spell_GetSpellCooldown then return 0, 0 end
    local cd = C_Spell_GetSpellCooldown(spellID)
    if cd then
        return cd.startTime, cd.duration
    end
    return 0, 0
end

--- The length of the global cooldown last seen running on the GCD reference spell (plain
--- seconds), or nil before one has been seen. It follows haste and the GCD the spell triggered
--- (measured 1.304s and 1.500s on Forever, 2026-11-17); remembered because the reference only
--- reports a duration while a GCD runs.
local lastGCDLength
function BlizzardAPI.GetGCDLength()
    local _, duration = BlizzardAPI.GetGCDInfo()
    if type(duration) == "number" and duration > 0 and duration < 5 then lastGCDLength = duration end
    return lastGCDLength
end

--- Seconds of global cooldown left at now (default GetTime()), 0 when none runs or it is
--- unreadable (GetGCDInfo answers 0, 0 for a secret read).
function BlizzardAPI.GetGCDRemaining(now)
    local start, duration = BlizzardAPI.GetGCDInfo()
    if type(start) ~= "number" or type(duration) ~= "number" or duration <= 0 then return 0 end
    return math.max(0, start + duration - (now or GetTime()))
end

--- Start and duration of the running global cooldown, from the client's GCD reference spell
--- (CooldownTracking). 0, 0 when none runs, the read is secret or there is no reference.
function BlizzardAPI.GetGCDInfo()
    local reference = BlizzardAPI.GetGCDReferenceSpell()
    if C_Spell_GetSpellCooldown and reference then
        local cd = C_Spell_GetSpellCooldown(reference)
        if cd then
            local startTime = cd.startTime
            local duration = cd.duration
            if IsSecretValue(startTime) or IsSecretValue(duration) then
                return 0, 0
            end
            return startTime or 0, duration or 0
        end
    end
    return 0, 0
end

-- True while the client flags spellID as on the global cooldown (off-GCD spells like most
-- interrupts return false). Not proof the spell is otherwise idle: a real cooldown the client
-- does not flag can run under the GCD (see IsSpellReady). UIRenderer uses it to draw the GCD
-- sweep on icons showing no real cooldown. isOnGCD is NeverSecret, so this is safe in combat.
function BlizzardAPI.IsSpellOnGCD(spellID)
    if not spellID or not C_Spell_GetSpellCooldown then return false end
    local ok, cd = pcall(C_Spell_GetSpellCooldown, spellID)
    if not ok or not cd then return false end
    return cd.isOnGCD == true
end

-- 12.0: Falls back to action bar state when secret.
-- failOpen (default true): return true when usability can't be determined.
-- Pass false where suggesting an unusable spell is worse than skipping it (crowd control,
-- pre-combat). Gap closers pass true: only a confirmed "no" rejects one.
-- Unknown power remains nil; the third return identifies evidence versus policy.
local usabilityErrorsReported = {}
function BlizzardAPI.IsSpellUsable(spellID, failOpen)
    if failOpen == nil then failOpen = true end
    if not spellID or spellID == 0 then return false, false, "invalid spell" end
    if BlizzardAPI.HasRequiredAttackWeapon(spellID) ~= true then return false, false, "required weapon" end
    if BlizzardAPI.IsGearRuledOut(spellID) then return false, false, "required gear" end

    local isUsable, notEnoughResources
    local source = "spell API unavailable"
    if C_Spell_IsSpellUsable then
        local success
        success, isUsable, notEnoughResources = pcall(C_Spell_IsSpellUsable, spellID)
        if success then
            if IsSecretValue(isUsable) or type(isUsable) ~= "boolean" then isUsable = nil end
            if IsSecretValue(notEnoughResources) or type(notEnoughResources) ~= "boolean" then
                notEnoughResources = nil
            end
            source = "spell"
            if isUsable ~= nil and notEnoughResources ~= nil then
                return isUsable, notEnoughResources, source
            end
        else
            if not usabilityErrorsReported[spellID] then
                usabilityErrorsReported[spellID] = true
                geterrorhandler()(isUsable)
            end
            isUsable, notEnoughResources = nil, nil
            source = "spell query failed"
        end
    end

    local actionUsable, actionNoPower, actionSource = BlizzardAPI.GetActionBarUsability(spellID)
    if isUsable == nil then isUsable = actionUsable end
    if notEnoughResources == nil then notEnoughResources = actionNoPower end
    source = source .. "/" .. (actionSource or "action")
    if notEnoughResources == true then return false, true, source end
    if isUsable == nil then return failOpen, notEnoughResources, "policy:" .. source end
    return isUsable, notEnoughResources, source
end

--------------------------------------------------------------------------------
-- Centralized Utility Functions
--------------------------------------------------------------------------------

-- Per-update cache for proc results (cleared by ClearProcCache, called from SpellQueue)
local procResultCache = {}
local procCacheTime = 0
local PROC_CACHE_DURATION = 0.05  -- 50ms - cleared on each update cycle
local procOverlayErrorsReported = {}

local function ReportProcOverlayError(spellID, err)
    if procOverlayErrorsReported[spellID] then return end
    procOverlayErrorsReported[spellID] = true
    if geterrorhandler then
        geterrorhandler()("JustAC: spell overlay query failed for spell "
            .. tostring(spellID) .. ": " .. tostring(err))
    end
end

-- Override spell cache - spell morphs change infrequently (Metamorphosis, etc.)
-- Valid for one frame: ClearProcCache wipes it per queue build too, but the defensive and
-- gap-closer engines resolve through it while that build is not running (queue hidden).
local overrideSpellCache = {}
local overrideCacheTime = -1

function BlizzardAPI.ClearProcCache()
    wipe(procResultCache)
    wipe(overrideSpellCache)  -- Also clear override cache each update cycle
    procCacheTime = GetTime()
end

-- Checks both provided ID and override ID (events may fire with different IDs)
-- Results cached per update cycle to avoid redundant API calls
function BlizzardAPI.IsSpellProcced(spellID)
    if not spellID or spellID == 0 then return false end

    -- Auto-expire BEFORE the cache read, or a hit never expires on its own and
    -- render-path callers (no per-build ClearProcCache) read frozen verdicts.
    local now = GetTime()
    if now - procCacheTime > PROC_CACHE_DURATION then
        wipe(procResultCache)
        procCacheTime = now
    end
    local cached = procResultCache[spellID]
    if cached ~= nil then
        return cached
    end

    local result
    if C_SpellActivationOverlay_IsSpellOverlayed then
        local ok, overlayed = pcall(C_SpellActivationOverlay_IsSpellOverlayed, spellID)
        if not ok then
            ReportProcOverlayError(spellID, overlayed)
            procResultCache[spellID] = false
            return false
        end
        result = overlayed
    end

    if IsSecretValue(result) then
        procResultCache[spellID] = false
        return false
    end

    if result then
        procResultCache[spellID] = true
        return true
    end

    local overrideID = BlizzardAPI.GetDisplaySpellID(spellID)
    if overrideID and overrideID ~= spellID then
        local overrideResult
        if C_SpellActivationOverlay_IsSpellOverlayed then
            local ok, overlayed = pcall(C_SpellActivationOverlay_IsSpellOverlayed, overrideID)
            if not ok then
                ReportProcOverlayError(spellID, overlayed)
                procResultCache[spellID] = false
                return false
            end
            overrideResult = overlayed
        end
        if IsSecretValue(overrideResult) then
            procResultCache[spellID] = false
            return false
        end
        if overrideResult then
            procResultCache[spellID] = true
            return true
        end
    end

    procResultCache[spellID] = false
    return false
end

-- Resolves override spells (e.g., Metamorphosis transformations)
-- PERFORMANCE: Cache results per update cycle (overrides change infrequently)
function BlizzardAPI.GetDisplaySpellID(spellID)
    -- <= 0 covers items (negative by our convention) and the queue's wait sentinel:
    -- neither has an override, and the C call's behavior on such ids is not something
    -- we guess at (project rule). Identity is the correct answer for both.
    if not spellID or spellID <= 0 then return spellID end
    if not C_Spell_GetOverrideSpell then return spellID end

    local now = GetTime()
    if now ~= overrideCacheTime then
        wipe(overrideSpellCache)
        overrideCacheTime = now
    end
    local cached = overrideSpellCache[spellID]
    if cached ~= nil then
        return cached
    end

    local override = C_Spell_GetOverrideSpell(spellID)
    -- Never resolve INTO a passive: the client's override data can map a castable onto
    -- a passive talent's id (the id is real; it is just not a button). Every consumer
    -- of this function wants "the id to DISPLAY/cast", so a passive override is always
    -- wrong - keep the castable input id instead.
    local result = spellID
    if override and override ~= 0 and override ~= spellID and not IsPassiveID(override) then
        result = override
    end
    -- Forever ranks: any rank of a curated list resolves to the rank actually pressed. The
    -- ONE place that choice is made, so every list (rotation, defensives, gap closers,
    -- interrupts) shows the button's rank and finds its hotkey.
    result = PressedRank(result) or result
    overrideSpellCache[spellID] = result   -- "no override" is cached as well
    return result
end

--- The talent/transform override for a spell, or spellID itself. One resolver: this used
--- to be a second copy over FindSpellOverrideByID, documented as "distinct from
--- GetDisplaySpellID" - measured 2026-09-21 across a Druid's whole spellbook, in and out
--- of form, the two APIs never disagreed (0 of 111). Same passive refusal, one cache.
BlizzardAPI.ResolveSpellID = BlizzardAPI.GetDisplaySpellID

--- Resolve a possibly-stale stored spellID to a form the player actually knows:
--- the ID itself, its current talent override, or its base spell - in that
--- order. Returns knownID, source ("stored"|"override"|"base"), or nil when no
--- known form exists. Cold paths only (list-cache rebuilds, diagnostics) - the
--- resolution chain pcalls C APIs.
function BlizzardAPI.ResolveKnownSpellID(spellID)
    if not spellID or spellID <= 0 then return nil end
    if BlizzardAPI.IsSpellAvailable(spellID) then return spellID, "stored" end
    local override = BlizzardAPI.ResolveSpellID(spellID)
    if override and override ~= spellID and BlizzardAPI.IsSpellAvailable(override) then
        return override, "override"
    end
    local base = BlizzardAPI.ResolveBaseSpellID and BlizzardAPI.ResolveBaseSpellID(spellID)
    if base and base ~= spellID and BlizzardAPI.IsSpellAvailable(base) then
        return base, "base"
    end
    return nil
end

--- Mark each spell ID and its talent-resolved variant into a set. Used by the
--- gap-closer engine to suppress its spells from the rotation list (its own
--- insertion controls when they appear).
function BlizzardAPI.MarkResolvedIDs(spellList, spellIDSet)
    if not spellList or not spellIDSet then return end
    for _, spellID in ipairs(spellList) do
        if spellID and spellID > 0 then
            spellIDSet[spellID] = true
            local resolvedID = BlizzardAPI.ResolveSpellID(spellID)
            if resolvedID ~= spellID then
                spellIDSet[resolvedID] = true
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Item Spell Detection
--------------------------------------------------------------------------------

local ITEM_USE_SLOTS = {
    6,   -- Belt
    10,  -- Gloves
    13,  -- Trinket1
    14,  -- Trinket2
    15,  -- Cloak
}

local itemSpellCache = {}
local itemSpellCacheBuilt = false

local C_Item_GetItemSpell = C_Item and C_Item.GetItemSpell

local function RebuildItemSpellCache()
    wipe(itemSpellCache)
    for _, slot in ipairs(ITEM_USE_SLOTS) do
        local itemID = GetInventoryItemID("player", slot)
        if itemID then
            local _, spellID
            if C_Item_GetItemSpell then _, spellID = C_Item_GetItemSpell(itemID) end
            if spellID and spellID > 0 then
                itemSpellCache[spellID] = itemID
            end
        end
    end
    itemSpellCacheBuilt = true
end

-- Event-only invalidation: rebuilt on PLAYER_EQUIPMENT_CHANGED and
-- once at login (delayed by InitializeCaches to cover cold item cache).
function BlizzardAPI.IsItemSpell(spellID)
    if not spellID or spellID == 0 then return false end

    if not itemSpellCacheBuilt then
        RebuildItemSpellCache()
    end

    return itemSpellCache[spellID] ~= nil
end

function BlizzardAPI.RefreshItemSpellCache()
    RebuildItemSpellCache()
end

local attackWeaponTypes = {
    [75] = {"Bows", "Guns", "Crossbow"},
    [2480] = {"Bows"},
    [7918] = {"Guns"},
    [2764] = {"Thrown"},
    [7919] = {"Crossbow"},
    [5019] = {"Wand"},
}
-- [subclass key] = the client's localized subclass name: constant, kept once read plain.
local weaponSubclassNames = {}

-- Learned ranged attacks can survive unequipping their weapon. Query equipment
-- live, outside the learned-spell cache, including on clients with no ranged slot.
function BlizzardAPI.HasRequiredAttackWeapon(spellID)
    local required = attackWeaponTypes[spellID]
    if not required then return true end
    local subclasses = Enum and Enum.ItemWeaponSubclass
    local weaponClass = Enum and Enum.ItemClass and Enum.ItemClass.Weapon
    if not (subclasses and weaponClass and C_Item and C_Item.GetItemSubClassInfo
        and C_Item.IsEquippedItemType) then return nil end
    local unknown = false
    for _, key in ipairs(required) do
        local name = weaponSubclassNames[key]
        if not name then
            local ok, read = pcall(C_Item.GetItemSubClassInfo, weaponClass, subclasses[key])
            if ok and not IsSecretValue(read) and type(read) == "string" then
                name = read
                weaponSubclassNames[key] = read
            end
        end
        if name then
            local equippedOk, equipped = pcall(C_Item.IsEquippedItemType, name)
            if equippedOk and not IsSecretValue(equipped) and type(equipped) == "boolean" then
                if equipped then return true end
            else
                unknown = true
            end
        else
            unknown = true
        end
    end
    if unknown then return nil end
    return false
end

-- The worn weapon-slot items, read once per frame: every spell a queue build asks about
-- shares one read.
local WORN_UNKNOWN = "unknown"
local wornClass, wornSubclass, wornReadAt = {}, {}, nil   -- [slot]: class / subclass / WORN_UNKNOWN

local function ReadWornWeapons()
    local now = GetTime()
    if wornReadAt == now then return end
    wornReadAt = now
    for slot = 16, 18 do   -- main hand, off hand, ranged (no ranged slot on Retail: empty)
        wornClass[slot], wornSubclass[slot] = nil, nil
        local ok, itemID = pcall(GetInventoryItemID, "player", slot)
        if not ok or IsSecretValue(itemID) then
            wornClass[slot] = WORN_UNKNOWN
        elseif itemID then
            local okInfo, _, _, _, _, _, itemClass, subclass = pcall(C_Item.GetItemInfoInstant, itemID)
            if okInfo and not IsSecretValue(itemClass) and not IsSecretValue(subclass)
               and type(itemClass) == "number" and type(subclass) == "number" then
                wornClass[slot], wornSubclass[slot] = itemClass, subclass
            else
                wornClass[slot] = WORN_UNKNOWN
            end
        end
    end
end

local function WornMatch(firstSlot, lastSlot, classID, subclassMask)
    ReadWornWeapons()
    local unknown = false
    for slot = firstSlot, lastSlot do
        local itemClass = wornClass[slot]
        if itemClass == WORN_UNKNOWN then
            unknown = true
        elseif itemClass == classID and bit.band(subclassMask, bit.lshift(1, wornSubclass[slot])) ~= 0 then
            return true
        end
    end
    if unknown then return nil end
    return false
end

--- Is an item of this item class and one of these subclasses (one bit per subclass, as the
--- client's own spell requirements give them) in a weapon slot? true or false; nil when a worn
--- item cannot be read. Plain reads in and out of combat.
function BlizzardAPI.HasEquippedItemClass(classID, subclassMask)
    if not (GetInventoryItemID and C_Item and C_Item.GetItemInfoInstant)
       or type(classID) ~= "number" or type(subclassMask) ~= "number" then return nil end
    return WornMatch(16, 18, classID, subclassMask)
end

--- Does the worn gear rule this spell out (Forever spell data, every rank: Backstab's dagger,
--- Arcane Shot's bow, gun or crossbow, Shield Slam's shield)? true only on a confirmed miss, so an
--- unreadable item never empties the rotation. A strike that uses one hand's weapon (the data's
--- hands: Backstab the main hand, Shank the off hand, Mutilate both) needs the gear in that slot:
--- a sword with an off-hand dagger cannot Backstab. Otherwise any weapon slot will do. Read live,
--- per frame, apart from the learned-spell cache: a weapon swap in combat shows at once, and lists
--- built from learned spells (interrupts, the options spell search) keep the spell.
function BlizzardAPI.IsGearRuledOut(spellID)
    if not spellDBRef then spellDBRef = LibStub("JustAC-SpellDB", true) end
    if not (spellDBRef and spellDBRef.GetSpellGear) then return false end
    local itemClass, mask, hands = spellDBRef.GetSpellGear(spellID)
    if not itemClass or not (GetInventoryItemID and C_Item and C_Item.GetItemInfoInstant) then
        return false
    end
    if type(hands) ~= "number" or hands == 0 then
        return WornMatch(16, 18, itemClass, mask) == false
    end
    if bit.band(hands, 1) ~= 0 and WornMatch(16, 16, itemClass, mask) == false then return true end
    if bit.band(hands, 2) ~= 0 and WornMatch(17, 17, itemClass, mask) == false then return true end
    return false
end

local spellAvailabilityCache = {}

function BlizzardAPI.ClearAvailabilityCache()
    wipe(spellAvailabilityCache)
    wipe(passiveMemo)   -- the spellbook half of IsPassiveID moves with talents
    foreverSpellbookSpells = nil
    wornReadAt = nil    -- equipment changed: read the worn items again this frame
end

-- Event-only invalidation through ClearAvailabilityCache(): spell, talent and spec changes,
-- RotationSpellsUpdated, pet and equipment changes, and combat start (which drops false
-- answers cached before the spell APIs were ready at login). No timer needed.
function BlizzardAPI.IsSpellAvailable(spellID)
    if not spellID or spellID == 0 then return false end
    if BlizzardAPI.HasRequiredAttackWeapon(spellID) ~= true then return false end

    local cached = spellAvailabilityCache[spellID]
    if cached ~= nil then
        return cached
    end

    -- Passives are never suggestible: they cannot be cast, they own no action-bar
    -- slot (so any glow or hotkey drawn for one is anchored to nothing), and both
    -- authoritative checks below answer TRUE for a passive you know. This must
    -- therefore run BEFORE them - it used to sit at the bottom, where it could
    -- only ever confirm a false the function was already returning.
    if IsPassiveID(spellID) then
        spellAvailabilityCache[spellID] = false
        return false
    end

    -- The two authoritative checks, definitive for active spells and correctly excluding
    -- unselected choice-node talents: in the player or pet spellbook WITHOUT override entries
    -- (includeOverrides=false, the old IsSpellKnown global), then C_SpellBook.IsSpellKnown
    -- (the old IsPlayerSpell global).
    if IsSpellInBook then
        if IsSpellInBook(spellID) or IsSpellInBook(spellID, true) then
            spellAvailabilityCache[spellID] = true
            return true
        end
    end

    if IsPlayerSpell and IsPlayerSpell(spellID) then
        spellAvailabilityCache[spellID] = true
        return true
    end

    -- (No fallback to IsSpellInSpellBook with its default includeOverrides=true: that form
    -- also answers true for unselected choice-node talents, and the two authoritative
    -- checks above have already said no, so its only possible verdict here was "false".)
    spellAvailabilityCache[spellID] = false
    return false
end
