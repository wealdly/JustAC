-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Action Bar Scanner Module - Caches action bar slots and keybind mappings
local ActionBarScanner = LibStub:NewLibrary("JustAC-ActionBarScanner", 38)
if not ActionBarScanner then return end
local lastKeybindChangeTime = 0

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local MacroParser = LibStub("JustAC-MacroParser", true)
local FormCache = LibStub("JustAC-FormCache", true)
local SpellDB = LibStub("JustAC-SpellDB", true)

--- Attack, Auto Shot or the wand (SpellDB.GetToggleAttack): a button's checked state means it
--- is running, so only a button or macro that is that attack alone may stand for it.
local function IsToggleAttack(spellID)
    return SpellDB ~= nil and SpellDB.GetToggleAttack ~= nil and SpellDB.GetToggleAttack(spellID) ~= nil
end

-- Hot path cache
local GetTime = GetTime
-- The bare action-bar globals are 12.0 deprecation shims on both clients
-- (Blizzard_DeprecatedActionBar), removed with the next expansion. C_ActionBar is what they
-- call and what remains.
local HasAction = HasAction
if not HasAction then HasAction = C_ActionBar and C_ActionBar.HasAction end
local GetBindingKey = GetBindingKey
local C_ActionBar_GetActionCooldown = C_ActionBar and C_ActionBar.GetActionCooldown
local GetItemSpell = C_Item.GetItemSpell
local C_Spell_GetOverrideSpell = C_Spell and C_Spell.GetOverrideSpell
local C_Spell_GetSpellInfo = C_Spell and C_Spell.GetSpellInfo
local C_ActionBar_FindSpellActionButtons = C_ActionBar and C_ActionBar.FindSpellActionButtons
local FindBaseSpellByID = C_SpellBook and C_SpellBook.FindBaseSpellByID
local C_GamePad = C_GamePad
local pairs = pairs
local ipairs = ipairs
local wipe = wipe
local string_find = string.find
local math_max = math.max

-- Looked up per call, as the bare global was. Nil when neither exists.
local function ReadActionText(slot)
    local read = GetActionText
    if not read then read = C_ActionBar and C_ActionBar.GetActionText end
    if not read then return nil end
    return read(slot)
end

-- Gamepad face button atlas names by style (using _64 atlas with outline for better visibility)
-- Format: {PAD1, PAD2, PAD3, PAD4, PAD5, PAD6}
local GAMEPAD_FACE_BUTTONS = {
    generic = {
        "Gamepad_Gen_1_64", "Gamepad_Gen_2_64", "Gamepad_Gen_3_64",
        "Gamepad_Gen_4_64", "Gamepad_Gen_5_64", "Gamepad_Gen_6_64",
    },
    xbox = {
        "Gamepad_Ltr_A_64", "Gamepad_Ltr_B_64", "Gamepad_Ltr_X_64",
        "Gamepad_Ltr_Y_64", "Gamepad_Gen_5_64", "Gamepad_Gen_6_64",
    },
    playstation = {
        "Gamepad_Shp_Cross_64", "Gamepad_Shp_Circle_64", "Gamepad_Shp_Square_64",
        "Gamepad_Shp_Triangle_64", "Gamepad_Shp_MicMute_64", "Gamepad_Shp_TouchpadR_64",
    },
}

local string_gsub = string.gsub

-- Reuse BlizzardAPI's cached addon lookup
local GetCachedAddon = BlizzardAPI.GetAddon

-- Helper to get face button atlas markup based on current setting
-- size: "normal" (14:14) for single buttons or "small" (10:10) for modifier combos
local function GetGamepadFaceButton(buttonNum, size)
    local addon = GetCachedAddon()
    local style = (addon and addon.db and addon.db.profile.gamepadIconStyle) or "xbox"
    local styleButtons = GAMEPAD_FACE_BUTTONS[style] or GAMEPAD_FACE_BUTTONS.xbox
    local atlas = styleButtons[buttonNum] or styleButtons[1]
    local dim = size == "small" and 10 or 14
    return "|A:" .. atlas .. ":" .. dim .. ":" .. dim .. "|a"
end

local NUM_ACTIONBAR_BUTTONS = 12
local MAX_ACTION_SLOTS = 200

-- Three-level cache to avoid repeated API calls: action slots → keybinds → hotkeys
local bindingKeyCache = {}
local bindingCacheValid = false
local slotMappingCache = {}
local slotMappingCacheKey = 0
local keybindCache = {}
local keybindCacheValid = false
local lastValidatedStateHash = 0

local spellHotkeyCache = {}
local spellHotkeyCacheValid = false

-- Cache slot mappings so hotkey lookups don't fail when spell changes mid-GCD
local spellSlotCache = {}
local startsAttackCache = {}   -- [spellID] = does its hotkey button start melee (/startattack)
local directSpellSlotCache = {}
-- [spellID] = when its last direct-slot search found nothing. Held for one refresh
-- interval so an off-bar or macro-only spell is not re-searched on every read; expiring
-- lets an override or a later item scan still turn a slot direct without a wipe.
local directSpellMissAt = {}
-- Item → action slot cache (items are always direct matches on the bar).
local itemSlotCache = {}
-- [itemID] = { slot, modifiers, retryAt }: the button whose key uses the item (ScanForItem). Apart
-- from itemSlotCache, which other lookups fill too: a slot known there says nothing about macros.
local itemScanCache = {}

-- PERFORMANCE: Cache abbreviated keybinds (50+ gsub calls per abbreviation is expensive)
-- Key: raw binding string, Value: abbreviated string
-- Self-limits to the number of unique keybinds (~30-60 typical). Cleared by ClearAllCaches().
local abbreviatedKeyCache = {}

-- PERFORMANCE: Pre-allocated search tables (wiped on each use to avoid per-call GC pressure)
local EMPTY_MODIFIERS     = {}  -- sentinel: read-only empty modifiers for direct-match entries
local scanCandidates      = {}  -- SearchSlots scratch list (sequential, non-re-entrant)
local scanCurrentBarSlots = {}  -- FindSpellInActions current-bar slot set (wiped per call)
local scanFallbackSlots   = {}  -- FindSpellInActions fallback slot set (wiped per call)

-- PERFORMANCE: Rate-limit full hotkey lookups (FindSpellInActions is VERY expensive)
-- When cache is invalid, we return stale value immediately and only refresh periodically
local lastHotkeyRefreshTime = 0       -- last stale refresh of any spell (cache stats)
-- [spellID] = its own last stale refresh. Per spell: one shared stamp let a spell that
-- never has a key take every refresh window, so no other empty entry was ever retried.
local hotkeyRetryAt = {}
local HOTKEY_REFRESH_INTERVAL = 0.25  -- Refresh a stale entry max 4x/sec (enough for responsiveness)

-- Track page, form, and override state to detect when keybinds need refresh
local cachedStateData = {
    page = 1,
    bonusOffset = 0,
    form = 0,
    hasOverride = false,
    hasVehicle = false,
    hasTemp = false,
    hash = 0,
    valid = false,
}

-- Hash multipliers for action bar state change detection.
-- Each field occupies a non-overlapping range so the composite hash
-- uniquely identifies the combination of page + bonus + form + flags.
local HASH_BONUS_OFFSET   = 100
local HASH_FORM           = 10000
local HASH_OVERRIDE       = 1000000
local HASH_VEHICLE        = 2000000
local HASH_TEMP_SHAPESHIFT = 4000000

--- One bar-state read. C_ActionBar carries these on both clients; the bare globals are
--- deprecation fallbacks that exist only while the loadDeprecationFallbacks CVar is on.
local function ReadBarState(name)
    local read = C_ActionBar and C_ActionBar[name]
    if not read then read = _G[name] end
    if not read then return nil end
    return read()
end

local function UpdateCachedState()
    cachedStateData.page = ReadBarState("GetActionBarPage") or 1
    cachedStateData.bonusOffset = ReadBarState("GetBonusBarOffset") or 0
    -- FormCache uses reliable iteration; fallback to 0 (caster form) if unavailable
    cachedStateData.form = FormCache and FormCache.GetActiveForm() or 0
    cachedStateData.hasOverride = ReadBarState("HasOverrideActionBar") or false
    cachedStateData.hasVehicle = ReadBarState("HasVehicleActionBar") or false
    cachedStateData.hasTemp = ReadBarState("HasTempShapeshiftActionBar") or false

    cachedStateData.hash = cachedStateData.page
        + cachedStateData.bonusOffset * HASH_BONUS_OFFSET
        + cachedStateData.form * HASH_FORM
    if cachedStateData.hasOverride then cachedStateData.hash = cachedStateData.hash + HASH_OVERRIDE end
    if cachedStateData.hasVehicle then cachedStateData.hash = cachedStateData.hash + HASH_VEHICLE end
    if cachedStateData.hasTemp then cachedStateData.hash = cachedStateData.hash + HASH_TEMP_SHAPESHIFT end
    
    cachedStateData.valid = true
end

local function GetCachedStateHash()
    if not cachedStateData.valid then
        UpdateCachedState()
    end
    return cachedStateData.hash
end

-- Binding version counter - incremented on each RebuildBindingCache to detect changes
local bindingVersion = 0

local function IsPadKey(key)
    if not key then return false end
    local pos = string_find(key, "PAD")
    if not pos then return false end
    -- Exclude NUMPAD keys
    return not (pos >= 4 and key:sub(pos - 3, pos - 1) == "NUM")
end

-- Select the appropriate binding key based on input preference (auto/keyboard/gamepad).
-- GetBindingKey() returns multiple values: key1, key2, ... (keyboard + controller).
-- This function picks the one matching the user's inputPreference setting.
local function SelectBinding(...)
    local n = select("#", ...)
    if n == 0 then return nil end
    if n == 1 then return ... end  -- Single binding, no choice to make

    local addon = GetCachedAddon()
    local pref = (addon and addon.db and addon.db.profile.inputPreference) or "auto"
    local wantPad
    if pref == "keyboard" then
        wantPad = false
    elseif pref == "gamepad" then
        wantPad = true
    else -- "auto"
        wantPad = C_GamePad and C_GamePad.IsEnabled and C_GamePad.IsEnabled() or false
    end

    -- First pass: find preferred binding type
    local fallback = select(1, ...)
    for i = 1, n do
        local key = select(i, ...)
        if key and IsPadKey(key) == wantPad then
            return key
        end
    end
    return fallback
end

local function RebuildBindingCache()
    wipe(bindingKeyCache)
    local patterns = {
        "ACTIONBUTTON", "MULTIACTIONBAR1BUTTON", "MULTIACTIONBAR2BUTTON",
        "MULTIACTIONBAR3BUTTON", "MULTIACTIONBAR4BUTTON", "MULTIACTIONBAR5BUTTON",
        "MULTIACTIONBAR6BUTTON", "MULTIACTIONBAR7BUTTON",
    }
    
    for i, pattern in ipairs(patterns) do
        for j = 1, NUM_ACTIONBAR_BUTTONS do
            local bindingKey = pattern .. j
            bindingKeyCache[bindingKey] = SelectBinding(GetBindingKey(bindingKey)) or ""
        end
    end
    
    bindingVersion = bindingVersion + 1
    
    bindingCacheValid = true
end

local function GetCachedBindingKey(bindingKey)
    if not bindingCacheValid then
        RebuildBindingCache()
    end
    local key = bindingKeyCache[bindingKey]
    if key == nil then
        -- A command outside the Blizzard families (an addon bar's own, see
        -- AddLibraryButtonSlots): looked up on first use, wiped with the rest.
        key = SelectBinding(GetBindingKey(bindingKey)) or ""
        bindingKeyCache[bindingKey] = key
    end
    return key
end

-- Action-bar addons build their buttons on one shared LibStub library family: each fork
-- registers under a major name starting with this, and every one exposes GetAllButtons,
-- button:GetAction() -> ("action", slot) and button:GetBindingAction() -> the binding
-- command the button answers to. Found structurally, so no addon is named here.
local ACTION_BUTTON_LIB_PREFIX = "LibActionButton-1.0"

--- Blizzard's own bar command families. These are mapped by GetCachedSlotMapping WITH the
--- bar paging; a paging addon button read mid-shift can still report the last form's slot.
local function IsBlizzardBarCommand(cmd)
    return string_find(cmd, "^ACTIONBUTTON%d") or string_find(cmd, "^MULTIACTIONBAR%dBUTTON%d")
end

--- Slots an addon bar shows that the Blizzard mapping misses: a bar on a page no Blizzard bar
--- shows (an addon's extra bars), or a slot the Blizzard map covers but whose Blizzard command
--- carries no key because the addon bar is bound through its own command. The slot comes from
--- the button itself, so the addon's paging never has to be mirrored here. Only keyed buttons
--- count - a disabled bar's buttons still exist and must not claim slots.
--- ponytail: a bar addon NOT built on this library still shows no key off the Blizzard bars;
--- revisit on a report.
local function AddLibraryButtonSlots(mapping)
    if not (LibStub and LibStub.IterateLibraries) then return end
    for major, lib in LibStub:IterateLibraries() do
        if type(major) == "string" and string_find(major, ACTION_BUTTON_LIB_PREFIX, 1, true) == 1
           and type(lib) == "table" and type(lib.GetAllButtons) == "function" then
            local ok, buttons = pcall(lib.GetAllButtons, lib)
            if ok and type(buttons) == "table" then
                for button in pairs(buttons) do
                    local okA, kind, slot = pcall(button.GetAction, button)
                    local okB, cmd = pcall(button.GetBindingAction, button)
                    if okA and okB and kind == "action" and type(slot) == "number"
                       and slot >= 1 and slot <= MAX_ACTION_SLOTS
                       and type(cmd) == "string" and not IsBlizzardBarCommand(cmd) then
                        local current = mapping[slot]
                        if (not current or GetCachedBindingKey(current) == "")
                           and GetCachedBindingKey(cmd) ~= "" then
                            mapping[slot] = cmd
                        end
                    end
                end
            end
        end
    end
end

local function CalculateActionSlot(buttonID, barType)
    if not cachedStateData.valid then
        UpdateCachedState()
    end
    
    local page = 1
    
    if barType == "main" then
        page = cachedStateData.page
        -- The game shows the bonus (form) bar only on page 1; a manually chosen page wins.
        if cachedStateData.bonusOffset > 0 and page == 1 then
            page = 6 + cachedStateData.bonusOffset
        end
    elseif barType == "multibar1" then
        page = 6
    elseif barType == "multibar2" then
        page = 5
    elseif barType == "multibar3" then
        page = 3
    elseif barType == "multibar4" then
        page = 4
    elseif barType == "multibar5" then
        page = 13
    elseif barType == "multibar6" then
        page = 14
    elseif barType == "multibar7" then
        page = 15
    end
    
    local safePage = math_max(1, page)
    local safeButtonID = math_max(1, math.min(buttonID, NUM_ACTIONBAR_BUTTONS))
    
    return safeButtonID + ((safePage - 1) * NUM_ACTIONBAR_BUTTONS)
end

local function GetCachedSlotMapping()
    local currentHash = GetCachedStateHash()
    
    if slotMappingCacheKey == currentHash and next(slotMappingCache) then
        return slotMappingCache
    end
    
    local mapping = {}

    -- Page 1's own slots: shown, or the fallback under a form bar. On another page they
    -- are hidden and the main-bar keys press that page's buttons instead.
    if cachedStateData.page == 1 then
        for buttonID = 1, NUM_ACTIONBAR_BUTTONS do
            mapping[buttonID] = "ACTIONBUTTON" .. buttonID
        end
    end

    local barMappings = {
        {barType = "multibar1", pattern = "MULTIACTIONBAR1BUTTON"},
        {barType = "multibar2", pattern = "MULTIACTIONBAR2BUTTON"},
        {barType = "multibar3", pattern = "MULTIACTIONBAR3BUTTON"},
        {barType = "multibar4", pattern = "MULTIACTIONBAR4BUTTON"},
        {barType = "multibar5", pattern = "MULTIACTIONBAR5BUTTON"},
        {barType = "multibar6", pattern = "MULTIACTIONBAR6BUTTON"},
        {barType = "multibar7", pattern = "MULTIACTIONBAR7BUTTON"},
    }
    
    for _, barData in ipairs(barMappings) do
        for buttonID = 1, NUM_ACTIONBAR_BUTTONS do
            local slot = CalculateActionSlot(buttonID, barData.barType)
            mapping[slot] = barData.pattern .. buttonID
        end
    end

    -- The shown main bar last: a manually chosen page can share its slots with a
    -- multi-bar (page 3 is the right bar), and the main-bar keys press what it shows.
    -- A keyless main-bar command leaves the multi-bar's own command in place.
    for buttonID = 1, NUM_ACTIONBAR_BUTTONS do
        local slot = CalculateActionSlot(buttonID, "main")
        local cmd = "ACTIONBUTTON" .. buttonID
        if not mapping[slot] or GetCachedBindingKey(cmd) ~= "" then
            mapping[slot] = cmd
        end
    end

    AddLibraryButtonSlots(mapping)
    
    slotMappingCache = mapping
    slotMappingCacheKey = currentHash
    
    return mapping
end

local function ValidateAndBuildKeybindCache()
    if not bindingCacheValid then
        RebuildBindingCache()
    end
    local combinedHash = bindingVersion * 10000000 + GetCachedStateHash()  -- Form changes trigger rebuild

    if keybindCacheValid and lastValidatedStateHash == combinedHash then
        return
    end

    lastValidatedStateHash = combinedHash

    wipe(keybindCache)
    local slotMapping = GetCachedSlotMapping()

    for slot, keybindPattern in pairs(slotMapping) do
        local key = GetCachedBindingKey(keybindPattern)
        if key and key ~= "" then
            keybindCache[slot] = key
        end
    end

    keybindCacheValid = true
end

-- Cache invalidation hierarchy (every rung ends in WipeSpellCaches):
--   InvalidateKeybindCache()  → keybind cache + slot mapping + spell caches
--                               (RebuildKeybindCache, bindings).
--   InvalidateBindingCache()  → raw binding-key cache, then InvalidateKeybindCache
--                               (UPDATE_BINDINGS / gamepad change).
--   InvalidateStateCache()    → slot mapping + spell caches on bar/form changes
--                               (UPDATE_BONUS_ACTIONBAR, UPDATE_SHAPESHIFT_FORM,
--                               ACTIONBAR_PAGE_CHANGED).
--   ActionBarScanner.InvalidateHotkeyCache()  → spell caches only (ACTIONBAR_SLOT_CHANGED).
--- The spell/item -> slot/hotkey caches, wiped together: every invalidation path
--- (bindings, bar state, slot change, options) needs all of them or a stale slot index
--- re-caches a wrong hotkey through the transform fast path.
local spellPresenceCache = {}   -- [spellID] = { kind, label, slot } (GetSpellPresence)
local ALL_ACTION_SLOTS = 180    -- every bar page and stance bar (BlizzardAPI.GetBarSpells walks the same)
local function WipeSpellCaches()
    spellHotkeyCacheValid = false
    wipe(spellPresenceCache)
    wipe(spellHotkeyCache)
    wipe(spellSlotCache)
    wipe(startsAttackCache)
    wipe(directSpellSlotCache)
    wipe(directSpellMissAt)
    wipe(hotkeyRetryAt)
    wipe(itemSlotCache)
    wipe(itemScanCache)
end

local function InvalidateKeybindCache()
    keybindCacheValid = false
    lastValidatedStateHash = 0
    wipe(keybindCache)
    -- The slot map depends on bindings too (addon-bar slots join only when keyed), and the
    -- first build can predate the addon creating its buttons.
    slotMappingCacheKey = 0
    WipeSpellCaches()
end

local function InvalidateBindingCache()
    bindingCacheValid = false
    wipe(bindingKeyCache)
    -- NOTE: Do NOT clear abbreviatedKeyCache here - it's keyed by raw keybind strings
    -- (like "SHIFT-PAD1") and the abbreviation only depends on gamepad icon style,
    -- not on which spells are bound. Clearing it on every binding change defeats caching.
    InvalidateKeybindCache()
end

local function InvalidateStateCache()
    cachedStateData.valid = false
    slotMappingCacheKey = 0
    wipe(slotMappingCache)
    -- Spell->slot caches too: bonus bar changes (UPDATE_BONUS_ACTIONBAR) move spells
    -- to different slot numbers, and stale slot indices re-cache wrong hotkeys.
    WipeSpellCaches()
end

local function GetOptimizedKeybind(slot)
    if not slot or slot < 1 or slot > MAX_ACTION_SLOTS then
        return nil
    end
    
    ValidateAndBuildKeybindCache()
    return keybindCache[slot]
end

-- ponytail: no actionType=="flyout" branch - a spell reachable only through a
-- flyout is never matched. AC rotation spells are rarely flyout-nested; add
-- C_ActionBar.FindFlyoutActionButtons handling if one ever surfaces.
local function SearchSlots(slotSet, spellID, spellName)
    local candidates = wipe(scanCandidates)
    
    for slot in pairs(slotSet) do
        if not HasAction(slot) then
            -- empty slot
        else
            local actionType, id, subType, macroSpellID = BlizzardAPI.GetActionInfo(slot)

            if not actionType then
                -- invalid
            elseif actionType == "spell" and type(id) == "string" and id == "assistedcombat" then
                -- Assisted Combat placeholder
            elseif C_ActionBar and C_ActionBar.IsAssistedCombatAction and C_ActionBar.IsAssistedCombatAction(slot) then
                -- Assisted Combat slot
            else
                local slotKeybind = GetOptimizedKeybind(slot)
                local hasHotkey = slotKeybind ~= nil and slotKeybind ~= ""
                
                if actionType == "spell" then
                    local isMatch = (id == spellID)

                    -- Slot's base transforms to our target
                    -- onlyKnown=false catches dynamic combat transforms (Templar Strike → Templar Slash)
                    if not isMatch and id and id ~= spellID then
                        local slotSpellOverride = C_Spell_GetOverrideSpell and C_Spell_GetOverrideSpell(id, 0, false)
                        if slotSpellOverride and slotSpellOverride ~= id and slotSpellOverride == spellID then
                            isMatch = true
                        end
                    end

                    -- Our target transforms to slot's spell (reverse)
                    if not isMatch then
                        local targetOverride = C_Spell_GetOverrideSpell and C_Spell_GetOverrideSpell(spellID, 0, false)
                        if targetOverride and targetOverride ~= 0 and targetOverride ~= spellID and id == targetOverride then
                            isMatch = true
                        end
                    end

                    -- Target is override, slot has base
                    if not isMatch and FindBaseSpellByID then
                        local baseSpellID = FindBaseSpellByID(spellID)
                        if baseSpellID and baseSpellID ~= spellID and baseSpellID == id then
                            isMatch = true
                        end
                    end

                    -- Slot has override, we want base
                    if not isMatch and FindBaseSpellByID and id then
                        local slotBaseSpellID = FindBaseSpellByID(id)
                        if slotBaseSpellID and slotBaseSpellID ~= id and slotBaseSpellID == spellID then
                            isMatch = true
                        end
                    end
                    
                    if isMatch then
                        candidates[#candidates + 1] = {
                            slot = slot,
                            type = "direct",
                            modifiers = EMPTY_MODIFIERS,
                            score = hasHotkey and 1000 or -500
                        }
                    end
                elseif actionType == "item" then
                    -- Match items by cast spell so slot-based APIs work for items too.
                    if GetItemSpell then
                        local _, itemCastSpellID = GetItemSpell(id)
                        if itemCastSpellID and itemCastSpellID == spellID then
                            itemSlotCache[id] = slot
                            candidates[#candidates + 1] = {
                                slot = slot,
                                type = "direct",
                                modifiers = EMPTY_MODIFIERS,
                                score = hasHotkey and 1000 or -500
                            }
                        end
                    end
                elseif actionType == "macro" then
                    local parsedEntry = MacroParser and MacroParser.GetMacroSpellInfo
                        and MacroParser.GetMacroSpellInfo(slot, spellID, spellName)
                    local safeAttack = (not IsToggleAttack(spellID))
                        or (parsedEntry and parsedEntry.autoAttackOnly == true)
                    if safeAttack and subType == "spell" and macroSpellID and macroSpellID > 0 then
                        local macroIconSpellInfo = C_Spell_GetSpellInfo and C_Spell_GetSpellInfo(macroSpellID)
                        if macroIconSpellInfo and macroIconSpellInfo.name == spellName then
                            candidates[#candidates + 1] = {
                                slot = slot,
                                type = "macro_visible",
                                modifiers = EMPTY_MODIFIERS,
                                score = hasHotkey and 900 or -600
                            }
                        end
                    end

                    if safeAttack then
                        if parsedEntry and parsedEntry.found then
                            local baseScore = parsedEntry.qualityScore or 500
                            candidates[#candidates + 1] = {
                                slot = slot,
                                type = "macro_conditional",
                                modifiers = parsedEntry.modifiers or EMPTY_MODIFIERS,
                                score = hasHotkey and baseScore or (baseScore - 1000)
                            }
                        end
                    end
                end
            end
        end
    end
    
    -- Early exit if no candidates found
    if #candidates == 0 then
        return nil, nil
    end
    
    table.sort(candidates, function(a, b)
        if a.score ~= b.score then
            return a.score > b.score
        end
        return a.slot < b.slot
    end)
    
    local bestCandidate = candidates[1]
    return bestCandidate.slot, bestCandidate
end

local function FindSpellInActions(spellID, spellName)
    if not spellID or spellID == 0 or not spellName or spellName == "" then 
        return nil, nil 
    end
    
    local slotMapping = GetCachedSlotMapping()
    
    if not cachedStateData.valid then
        UpdateCachedState()
    end
    -- First slot of what the main bar shows: page 1, a form bar, or a manually chosen page.
    local formBarStart = CalculateActionSlot(1, "main")
    local mainBarMoved = formBarStart > 1

    -- Form bars replace main bar visually; keybinds follow what's currently shown
    local currentBarSlots = wipe(scanCurrentBarSlots)
    local fallbackSlots = wipe(scanFallbackSlots)

    if mainBarMoved then
        -- Form bar active: use form slots, keep base slots as fallback. (On a manually
        -- chosen page the base slots are unmapped, so nothing falls back to them.)
        for i = formBarStart, formBarStart + 11 do
            if slotMapping[i] then
                currentBarSlots[i] = true
            end
        end
        for i = 1, NUM_ACTIONBAR_BUTTONS do
            if slotMapping[i] then
                fallbackSlots[i] = true
            end
        end
    else
        for i = 1, NUM_ACTIONBAR_BUTTONS do
            if slotMapping[i] then
                currentBarSlots[i] = true
            end
        end
    end

    -- Multi-bar slots (always visible)
    for slot in pairs(slotMapping) do
        if slot > NUM_ACTIONBAR_BUTTONS then
            local isFormBarSlot = mainBarMoved and slot >= formBarStart and slot <= formBarStart + 11
            if not isFormBarSlot then
                currentBarSlots[slot] = true
            end
        end
    end

    -- Authoritative first pass: the engine's own placement index (the same API
    -- Blizzard's on-bar highlight uses). Covers direct spell placements only -
    -- macros, items, and stance bars still need the scan below. Base ID per the
    -- API contract ("if a spell is overridden the base ID should be provided").
    -- A single visible-bar hit short-circuits only when that slot has a binding;
    -- otherwise fall through so the scan can pick a keyed macro/alternate slot.
    -- Multiple hits always fall through so the hotkey-present tiebreak still applies.
    if C_ActionBar_FindSpellActionButtons then
        local base = (FindBaseSpellByID and FindBaseSpellByID(spellID)) or spellID
        local ok, apiSlots = pcall(C_ActionBar_FindSpellActionButtons, base)
        if ok and apiSlots then
            local hit, hits = nil, 0
            for i = 1, #apiSlots do
                local slot = apiSlots[i]
                if currentBarSlots[slot] then
                    -- BlizzardAPI.GetActionInfo filters the assisted placeholder
                    local aType, aId = BlizzardAPI.GetActionInfo(slot)
                    if aType == "spell" and type(aId) == "number" then
                        hits = hits + 1
                        hit = hit or slot
                    end
                end
            end
            if hits == 1 and hit then
                local baseKey = GetOptimizedKeybind(hit)
                if baseKey and baseKey ~= "" then
                    return hit, nil
                end
            end
        end
    end

    local foundSlot, slotInfo = SearchSlots(currentBarSlots, spellID, spellName)

    if not foundSlot and next(fallbackSlots) then
        foundSlot, slotInfo = SearchSlots(fallbackSlots, spellID, spellName)
    end
    
    if foundSlot then
        return foundSlot, slotInfo.modifiers
    end
    
    return nil, nil
end

local function AbbreviateKeybind(key)
    if not key or key == "" then return "" end

    -- PERFORMANCE: Check cache first (50+ gsub calls is very expensive)
    local cached = abbreviatedKeyCache[key]
    if cached then
        return cached
    end

    local result = key

    -- Check if this is a gamepad combo (modifier + PAD button)
    -- WoW maps gamepad triggers to keyboard modifiers: LT→SHIFT, RT→CTRL
    -- Quick pre-check: skip keys that don't contain "PAD" or only contain it as part of "NUMPAD"
    local hasGamepadButton = false
    if IsPadKey(key) then
        hasGamepadButton = string_find(key, "PAD%d") or string_find(key, "PADD") or
                           string_find(key, "PADLSTICK") or string_find(key, "PADRSTICK") or
                           string_find(key, "PAD[LR]SHOULDER") or string_find(key, "PAD[LR]TRIGGER") or
                           string_find(key, "PADPADDLE") or string_find(key, "PADFORWARD") or
                           string_find(key, "PADBACK") or string_find(key, "PADSYSTEM") or string_find(key, "PADSOCIAL")
    end
    local isGamepadModifierCombo = hasGamepadButton and (string_find(key, "^SHIFT%-") or string_find(key, "^CTRL%-"))
    local iconSize = isGamepadModifierCombo and "10:10" or "14:14"
    
    -- Convert keyboard modifiers to gamepad trigger icons when combined with PAD buttons
    -- LT = SHIFT, RT = CTRL (WoW's internal gamepad→keyboard mapping)
    if isGamepadModifierCombo then
        result = string_gsub(result, "^SHIFT%-", "|A:Gamepad_Gen_LTrigger_64:" .. iconSize .. "|a")
        result = string_gsub(result, "^CTRL%-", "|A:Gamepad_Gen_RTrigger_64:" .. iconSize .. "|a")
    else
        -- Regular keyboard modifiers (no gamepad button involved)
        result = string_gsub(result, "SHIFT%-", "S")
        result = string_gsub(result, "CTRL%-", "C")
    end
    result = string_gsub(result, "ALT%-", "A")

    -- PERFORMANCE: Skip all gamepad button replacements for keyboard-only binds
    -- This avoids ~40 unnecessary string.gsub calls when hasGamepadButton is false
    if hasGamepadButton then
        -- Gamepad modifier buttons as prefixes (native PADLTRIGGER- format, if WoW ever uses it)
        result = string_gsub(result, "PADLSHOULDER%-", "|A:Gamepad_Gen_LShoulder_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSHOULDER%-", "|A:Gamepad_Gen_RShoulder_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADLTRIGGER%-", "|A:Gamepad_Gen_LTrigger_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRTRIGGER%-", "|A:Gamepad_Gen_RTrigger_64:" .. iconSize .. "|a")
        -- Stick directions (must come before stick click abbreviations)
        result = string_gsub(result, "PADLSTICKUP", "|A:Gamepad_Gen_LStickUp_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADLSTICKDOWN", "|A:Gamepad_Gen_LStickDown_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADLSTICKLEFT", "|A:Gamepad_Gen_LStickLeft_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADLSTICKRIGHT", "|A:Gamepad_Gen_LStickRight_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSTICKUP", "|A:Gamepad_Gen_RStickUp_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSTICKDOWN", "|A:Gamepad_Gen_RStickDown_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSTICKLEFT", "|A:Gamepad_Gen_RStickLeft_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSTICKRIGHT", "|A:Gamepad_Gen_RStickRight_64:" .. iconSize .. "|a")
        -- Stick clicks
        result = string_gsub(result, "PADLSTICK", "|A:Gamepad_Gen_LStickIn_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSTICK", "|A:Gamepad_Gen_RStickIn_64:" .. iconSize .. "|a")
        -- D-pad (must come before arrow key abbreviations - PADDDOWN contains DOWN)
        result = string_gsub(result, "PADDUP", "|A:Gamepad_Gen_Up_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADDDOWN", "|A:Gamepad_Gen_Down_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADDLEFT", "|A:Gamepad_Gen_Left_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADDRIGHT", "|A:Gamepad_Gen_Right_64:" .. iconSize .. "|a")
        -- Shoulders and triggers (standalone, not as modifiers)
        result = string_gsub(result, "PADLSHOULDER", "|A:Gamepad_Gen_LShoulder_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRSHOULDER", "|A:Gamepad_Gen_RShoulder_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADLTRIGGER", "|A:Gamepad_Gen_LTrigger_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADRTRIGGER", "|A:Gamepad_Gen_RTrigger_64:" .. iconSize .. "|a")
        -- Paddles (must come before face buttons - PADPADDLE1 contains PAD substring)
        result = string_gsub(result, "PADPADDLE1", "|A:Gamepad_Gen_Paddle1_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADPADDLE2", "|A:Gamepad_Gen_Paddle2_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADPADDLE3", "|A:Gamepad_Gen_Paddle3_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADPADDLE4", "|A:Gamepad_Gen_Paddle4_64:" .. iconSize .. "|a")
        -- System buttons (must come before face buttons)
        result = string_gsub(result, "PADFORWARD", "|A:Gamepad_Gen_Forward_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADBACK", "|A:Gamepad_Gen_Back_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADSYSTEM", "|A:Gamepad_Gen_System_64:" .. iconSize .. "|a")
        result = string_gsub(result, "PADSOCIAL", "|A:Gamepad_Gen_Share_64:" .. iconSize .. "|a")
        -- Face buttons (style-dependent: Generic/Xbox/PlayStation)
        local faceSize = isGamepadModifierCombo and "small" or "normal"
        result = string_gsub(result, "PAD1", GetGamepadFaceButton(1, faceSize))
        result = string_gsub(result, "PAD2", GetGamepadFaceButton(2, faceSize))
        result = string_gsub(result, "PAD3", GetGamepadFaceButton(3, faceSize))
        result = string_gsub(result, "PAD4", GetGamepadFaceButton(4, faceSize))
        result = string_gsub(result, "PAD5", GetGamepadFaceButton(5, faceSize))
        result = string_gsub(result, "PAD6", GetGamepadFaceButton(6, faceSize))
    end

    -- Mouse buttons
    result = string_gsub(result, "BUTTON(%d+)", "M%1")
    result = string_gsub(result, "MOUSEWHEELUP", "MwU")
    result = string_gsub(result, "MOUSEWHEELDOWN", "MwD")
    
    -- Numpad special keys (must come before generic NUMPAD replacement)
    result = string_gsub(result, "NUMPADDIVIDE", "N/")
    result = string_gsub(result, "NUMPADMULTIPLY", "N*")
    result = string_gsub(result, "NUMPADMINUS", "N%-")
    result = string_gsub(result, "NUMPADPLUS", "N+")
    result = string_gsub(result, "NUMPADDECIMAL", "N%.")
    result = string_gsub(result, "NUMPADENTER", "NE")
    result = string_gsub(result, "NUMLOCK", "NLk")
    result = string_gsub(result, "NUMPAD", "N")  -- NUMPAD0-9 -> N0-N9

    -- Navigation keys
    result = string_gsub(result, "PAGEUP", "PU")
    result = string_gsub(result, "PAGEDOWN", "PD")
    result = string_gsub(result, "INSERT", "Ins")
    result = string_gsub(result, "DELETE", "Del")
    result = string_gsub(result, "HOME", "Hm")
    result = string_gsub(result, "END", "End")
    
    -- Arrow keys (only abbreviate if they get too long with modifiers)
    result = string_gsub(result, "UP", "Up")
    result = string_gsub(result, "DOWN", "Dn")
    result = string_gsub(result, "LEFT", "Lt")
    result = string_gsub(result, "RIGHT", "Rt")
    
    -- Function/special keys
    result = string_gsub(result, "BACKSPACE", "BS")
    result = string_gsub(result, "CAPSLOCK", "CL")
    result = string_gsub(result, "ESCAPE", "Esc")
    result = string_gsub(result, "PRINTSCREEN", "PS")
    result = string_gsub(result, "SCROLLLOCK", "SL")
    result = string_gsub(result, "PAUSE", "Pa")
    result = string_gsub(result, "SPACE", "Spc")
    result = string_gsub(result, "TAB", "Tab")
    result = string_gsub(result, "ENTER", "Ent")
    
    -- Punctuation/symbol keys (tilde, brackets, etc. - keep short)
    result = string_gsub(result, "BACKQUOTE", "`")  -- ` or ~ key
    result = string_gsub(result, "TILDE", "~")
    result = string_gsub(result, "MINUS", "%-")
    result = string_gsub(result, "EQUALS", "=")
    result = string_gsub(result, "LEFTBRACKET", "%[")
    result = string_gsub(result, "RIGHTBRACKET", "%]")
    result = string_gsub(result, "BACKSLASH", "\\")
    result = string_gsub(result, "SEMICOLON", ";")
    result = string_gsub(result, "QUOTE", "'")
    result = string_gsub(result, "COMMA", ",")
    result = string_gsub(result, "PERIOD", "%.")
    result = string_gsub(result, "SLASH", "/")

    -- PERFORMANCE: Cache the result (50+ gsub calls avoided on subsequent lookups)
    abbreviatedKeyCache[key] = result

    return result
end

-- Exact bind behind each label, keyed by the label text. The abbreviated label alone is
-- ambiguous ("Spc" reads as Shift+PC, "SL" is Scroll Lock or Shift+L), so the key-press
-- matcher and the modifier emphasis resolve labels here first and only parse the text for
-- a label we did not write (a user's custom hotkey). Canonical spelling matches
-- KeyPressDetector's modifier prefix; three-modifier binds have none and stay unmapped.
local normalizedForLabel = {}
local function NormalizeBinding(rawKey, macroModifiers)
    local alt, ctrl, shift = rawKey:find("ALT%-") ~= nil, rawKey:find("CTRL%-") ~= nil, rawKey:find("SHIFT%-") ~= nil
    local key = rawKey:gsub("ALT%-", ""):gsub("CTRL%-", ""):gsub("SHIFT%-", "")
    local mod = macroModifiers and macroModifiers.mod
    local any = false
    if mod then
        if mod:match("shift") then shift = true
        elseif mod:match("ctrl") then ctrl = true
        elseif mod:match("alt") then alt = true
        else any = true end
    end
    if any and not (alt or ctrl or shift) then return "MOD-" .. key end
    if alt and ctrl and shift then return nil end
    local prefix = (ctrl and shift and "CTRL-SHIFT-") or (ctrl and alt and "CTRL-ALT-")
        or (shift and alt and "SHIFT-ALT-") or (shift and "SHIFT-") or (ctrl and "CTRL-")
        or (alt and "ALT-") or ""
    return prefix .. key
end
local function Label(rawKey, macroModifiers, label)
    normalizedForLabel[label] = NormalizeBinding(rawKey, macroModifiers)
    return label
end

--- The exact normalized bind behind a label this scanner produced, or nil.
function ActionBarScanner.GetNormalizedHotkey(label)
    return label and normalizedForLabel[label]
end

local function FormatHotkeyWithModifiers(baseKey, macroModifiers)
    if not baseKey or baseKey == "" then
        return ""
    end

    if not macroModifiers or not macroModifiers.mod then
        return baseKey
    end

    -- Don't prefix modifiers when key already contains gamepad icon markup;
    -- AbbreviateKeybind() already converted SHIFT/CTRL to trigger icons.
    if baseKey:find("|A:") then
        return baseKey
    end

    local modType = macroModifiers.mod
    if modType == "any" or modType == "" then
        return "+" .. baseKey
    elseif modType:match("shift") then
        return "S" .. baseKey
    elseif modType:match("ctrl") then
        return "C" .. baseKey
    elseif modType:match("alt") then
        return "A" .. baseKey
    else
        return "+" .. baseKey
    end
end

--- The key the player set for this spell by hand, or nil.
function ActionBarScanner.GetOwnHotkey(spellID)
    local addon = GetCachedAddon()
    local override = addon and addon.GetHotkeyOverride and addon:GetHotkeyOverride(spellID)
    if override and override ~= "" then return override end
    return nil
end

-- [spellID or -itemID] = the raw key another addon has given it for now, off the bars (a fishing
-- addon's key while a pole is in hand). It takes the key from whatever the bars bind it to, so it
-- answers before them. Filled by the queue stage that knows of it.
local lentKeys = {}
local function LentKeyLabel(id)
    local key = lentKeys[id]
    return key and Label(key, nil, AbbreviateKeybind(key))
end

--- @param keys table [spellID or -itemID] = raw binding key; replaces the last set
function ActionBarScanner.SetLentKeys(keys)
    local changed = false
    for id, key in pairs(keys) do if lentKeys[id] ~= key then changed = true end end
    for id in pairs(lentKeys) do if not keys[id] then changed = true end end
    if not changed then return end
    wipe(lentKeys)
    for id, key in pairs(keys) do lentKeys[id] = key end
    local UIRenderer = LibStub("JustAC-UIRenderer", true)
    if UIRenderer and UIRenderer.InvalidateHotkeyCache then UIRenderer.InvalidateHotkeyCache() end
end

function ActionBarScanner.GetSpellHotkey(spellID)
    if not spellID or spellID == 0 then
        return ""
    end

    -- User override takes priority
    local override = ActionBarScanner.GetOwnHotkey(spellID) or LentKeyLabel(spellID)
    if override then return override end

    -- FAST PATH: Valid cache hit - return immediately
    -- Skip fast path for empty results so dynamic transforms (Templar Strike → Slash)
    -- self-correct via the stale-refresh logic below instead of returning "" forever
    if spellHotkeyCacheValid and spellHotkeyCache[spellID] ~= nil and spellHotkeyCache[spellID] ~= "" then
        return spellHotkeyCache[spellID]
    end

    -- PERFORMANCE: If we have a cached value (even stale), return it immediately
    -- and only do expensive lookup if refresh interval has passed
    local previousValue = spellHotkeyCache[spellID]
    local now = GetTime()

    if previousValue ~= nil then
        -- We have a cached value - check if this spell should refresh
        if (now - (hotkeyRetryAt[spellID] or 0)) < HOTKEY_REFRESH_INTERVAL then
            -- Too soon to refresh - return stale value (usually correct anyway)
            return previousValue
        end
        -- Mark this refresh time
        hotkeyRetryAt[spellID] = now
        lastHotkeyRefreshTime = now
    end

    local spellInfo = C_Spell.GetSpellInfo(spellID)
    if not spellInfo or not spellInfo.name or spellInfo.name == "" then
        spellHotkeyCache[spellID] = ""
        return previousValue or ""
    end

    -- An unbound button has no hotkey to show, but its slot still answers usability, range
    -- and cooldown (the rage grey-out read nothing for an unbound Battle Shout). Remembered
    -- here and used only if the search finds no BOUND button, so it never pre-empts the
    -- transform and override paths below.
    local unbound
    local function CacheHotkey(slot, modifiers, cacheID, extraCacheID)
        local baseKey = GetOptimizedKeybind(slot)
        if not baseKey then
            if not unbound then
                unbound = { slot = slot, extra = extraCacheID }
            end
            return nil
        end
        local finalHotkey = Label(baseKey, modifiers, FormatHotkeyWithModifiers(AbbreviateKeybind(baseKey), modifiers))
        spellHotkeyCache[cacheID] = finalHotkey
        spellSlotCache[cacheID] = slot
        if extraCacheID then
            spellHotkeyCache[extraCacheID] = finalHotkey
            spellSlotCache[extraCacheID] = slot
        end
        spellHotkeyCacheValid = true
        return finalHotkey
    end

    local foundSlot, macroModifiers = FindSpellInActions(spellID, spellInfo.name)
    if foundSlot then
        local result = CacheHotkey(foundSlot, macroModifiers, spellID)
        if result then return result end
    end

    -- Transform fast path: slot doesn't change, only displayed spell
    if FindBaseSpellByID then
        local baseSpellID = FindBaseSpellByID(spellID)
        if baseSpellID and baseSpellID ~= spellID then
            local cachedSlot = spellSlotCache[baseSpellID]
            if cachedSlot then
                local result = CacheHotkey(cachedSlot, nil, spellID)
                if result then return result end
            end

            local baseSpellInfo = C_Spell.GetSpellInfo(baseSpellID)
            if baseSpellInfo and baseSpellInfo.name then
                local baseFoundSlot, baseMacroModifiers = FindSpellInActions(baseSpellID, baseSpellInfo.name)
                if baseFoundSlot then
                    local result = CacheHotkey(baseFoundSlot, baseMacroModifiers, spellID, baseSpellID)
                    if result then return result end
                end
            end
        end
    end

    -- Forward override scan: check if any cached slot's current override matches
    -- our target. Catches dynamic combat transforms (e.g. Templar Strike → Slash)
    -- where FindBaseSpellByID returns nil (aura-driven, not talent-driven).
    if C_Spell_GetOverrideSpell then
        for cachedID, slot in pairs(spellSlotCache) do
            if cachedID ~= spellID then
                local currentOverride = C_Spell_GetOverrideSpell(cachedID, 0, false)
                if currentOverride and currentOverride == spellID then
                    local result = CacheHotkey(slot, nil, spellID)
                    if result then return result end
                end
            end
        end
    end

    spellHotkeyCache[spellID] = ""
    if unbound then
        spellSlotCache[spellID] = unbound.slot
        if unbound.extra then spellSlotCache[unbound.extra] = unbound.slot end
    end
    spellHotkeyCacheValid = true
    return previousValue or ""
end

--- Where a spell is when GetSpellHotkey found no key for it:
---   "key"        a key casts it now (GetSpellHotkey answers)
---   "otherForm"  a bound macro holds it behind another form or stance; label is that key
---   "unbound"    it is on a bar (any page), on a button with no key
---   "absent"     it is on no bar at all
--- Kept until the hotkey caches are wiped (bars, bindings, macros or forms changed).
--- For "unbound" the third value is the action slot that holds it.
--- @return string kind, string|nil label, number|nil slot
function ActionBarScanner.GetSpellPresence(spellID)
    if not spellID or spellID == 0 then return "key", nil end
    local hotkey = ActionBarScanner.GetSpellHotkey(spellID)
    if hotkey ~= "" then return "key", hotkey end
    local kept = spellPresenceCache[spellID]
    if kept then return kept.kind, kept.label, kept.slot end
    local kind, label, where = "absent", nil, nil
    -- The unbound button GetSpellHotkey remembered.
    if spellSlotCache[spellID] then kind, where = "unbound", spellSlotCache[spellID] end
    local info = C_Spell.GetSpellInfo(spellID)
    local name = info and info.name
    if name and name ~= "" and MacroParser and MacroParser.MacroHoldsSpell then
        for slot in pairs(GetCachedSlotMapping()) do
            if HasAction(slot) and BlizzardAPI.GetActionInfo(slot) == "macro" then
                local found, modifiers = MacroParser.MacroHoldsSpell(slot, spellID, name)
                if found then
                    local baseKey = GetOptimizedKeybind(slot)
                    if baseKey and baseKey ~= "" then
                        kind, label, where = "otherForm", FormatHotkeyWithModifiers(AbbreviateKeybind(baseKey), modifiers), nil
                        break
                    end
                    kind, where = "unbound", where or slot
                end
            end
        end
    end
    -- A direct placement on a page that is not showing: on a bar, with no key right now.
    -- Only a slot of the player's own bar pages counts. The game also answers with slots past
    -- them that no button shows (measured on Forever, 2026-11-29: Fireball, on no bar, was
    -- reported at slot 200), and a spell there is not on a bar the player can reach.
    if kind == "absent" and C_ActionBar_FindSpellActionButtons then
        local base = (FindBaseSpellByID and FindBaseSpellByID(spellID)) or spellID
        local ok, slots = pcall(C_ActionBar_FindSpellActionButtons, base)
        if ok and type(slots) == "table" then
            for i = 1, #slots do
                local slot = slots[i]
                if type(slot) == "number" and slot >= 1 and slot <= ALL_ACTION_SLOTS then
                    kind, where = "unbound", slot
                    break
                end
            end
        end
    end
    -- A macro on a page that is not showing (another stance's bar, main page 2): the walk
    -- above covers shown buttons only. Every action slot, once, before calling it absent.
    if kind == "absent" and name and name ~= "" and MacroParser and MacroParser.MacroHoldsSpell then
        local shown = GetCachedSlotMapping()
        for slot = 1, ALL_ACTION_SLOTS do
            if not shown[slot] and HasAction(slot) and BlizzardAPI.GetActionInfo(slot) == "macro"
               and MacroParser.MacroHoldsSpell(slot, spellID, name) then
                kind, where = "unbound", slot
                break
            end
        end
    end
    spellPresenceCache[spellID] = { kind = kind, label = label, slot = where }
    return kind, label, where
end

--- The label of a key whose macro shifts into the form now and casts the spell on the next
--- press ("/cast [nostance:1] Bear Form; Maul"), or nil. Lowest slot first, so the answer is
--- stable; the macro answers themselves are kept by MacroParser.
--- @param exact boolean|nil only macros whose every condition is read (MacroParser.ShiftsThenCasts)
--- @return string|nil label, boolean|nil needsModifier
function ActionBarScanner.GetShiftMacroHotkey(spellID, formSpellID, formIndex, exact)
    if not (spellID and formSpellID and formIndex and MacroParser and MacroParser.ShiftsThenCasts) then return nil end
    local info, formInfo = C_Spell.GetSpellInfo(spellID), C_Spell.GetSpellInfo(formSpellID)
    if not (info and info.name and formInfo and formInfo.name) then return nil end
    local best, bestKey, bestMods
    for slot in pairs(GetCachedSlotMapping()) do
        if (not best or slot < best) and HasAction(slot) and BlizzardAPI.GetActionInfo(slot) == "macro" then
            local mods = MacroParser.ShiftsThenCasts(slot, formSpellID, formInfo.name, formIndex, spellID, info.name, exact)
            local key = mods and GetOptimizedKeybind(slot)
            if key and key ~= "" then best, bestKey, bestMods = slot, key, mods end
        end
    end
    if not best then return nil end
    return Label(bestKey, bestMods, FormatHotkeyWithModifiers(AbbreviateKeybind(bestKey), bestMods)), bestMods.mod ~= nil
end

--- Which button's key uses this item: its own, else the best macro that uses it. Under a form
--- bar, page 1's own slots are hidden and their keys press the form bar's buttons: only a
--- fallback, as for spells (FindSpellInActions). Also records the item's own slot, keyed or not.
local function ScanForItem(itemID, castSpellID)
    -- nil until the client has loaded the item.
    local okName, itemName = pcall(C_Item.GetItemNameByID, itemID)
    if not okName or not (MacroParser and MacroParser.GetMacroSpellInfo) then itemName = nil end
    local slotMapping = GetCachedSlotMapping()
    local covered = CalculateActionSlot(1, "main") > 1
    local scan, ownSlot = {}, nil
    for pass = 1, covered and 2 or 1 do
        local keyed, macroSlot, macroMods, macroScore
        for slot in pairs(slotMapping) do
            local hidden = covered and slot <= NUM_ACTIONBAR_BUTTONS
            if hidden == (pass == 2) and HasAction(slot) then
                local actionType, actionID = BlizzardAPI.GetActionInfo(slot)
                if actionType == "item" and actionID == itemID then
                    local baseKey = GetOptimizedKeybind(slot)
                    if baseKey and baseKey ~= "" then
                        keyed = slot
                        break
                    end
                    ownSlot = ownSlot or slot
                elseif actionType == "macro" and itemName then
                    local entry = MacroParser.GetMacroSpellInfo(slot, -itemID, itemName)
                    local baseKey = entry and GetOptimizedKeybind(slot)
                    if baseKey and baseKey ~= "" then
                        local score = entry.qualityScore or 0
                        if not macroSlot or score > macroScore or (score == macroScore and slot < macroSlot) then
                            macroSlot, macroMods, macroScore = slot, entry.modifiers, score
                        end
                    end
                end
            end
        end
        ownSlot = ownSlot or keyed
        if not scan.slot then
            if keyed then
                scan.slot = keyed
                ownSlot = keyed
            elseif macroSlot then
                scan.slot, scan.modifiers = macroSlot, macroMods
            end
        end
    end
    itemSlotCache[itemID] = ownSlot or false
    -- Cross-populate spell caches for unified slot-based lookups.
    if ownSlot and castSpellID and castSpellID > 0 then spellSlotCache[castSpellID] = ownSlot end
    -- A miss goes stale, and so does an answer found before the item's name was known.
    if not itemName or not (scan.slot or ownSlot) then
        scan.retryAt = GetTime() + HOTKEY_REFRESH_INTERVAL
    end
    return scan
end

-- Item hotkey lookup: override → direct bar scan → macros that use it → cast-spell fallback.
-- Uses GetOptimizedKeybind + AbbreviateKeybind for consistent formatting.
function ActionBarScanner.GetItemHotkey(itemID, castSpellID)
    if not itemID or itemID == 0 then return "" end

    -- User override takes priority (stored as negative item ID)
    local addon = GetCachedAddon()
    if addon and addon.GetHotkeyOverride then
        local override = addon:GetHotkeyOverride(-itemID)
        if override and override ~= "" then return override end
    end
    local lent = LentKeyLabel(-itemID)
    if lent then return lent end

    -- This runs per frame from the renderer, and the scan is ~100 HasAction/GetActionInfo
    -- calls: its outcome is kept either way.
    local scan = itemScanCache[itemID]
    if not scan or (scan.retryAt and GetTime() >= scan.retryAt) then
        scan = ScanForItem(itemID, castSpellID)
        itemScanCache[itemID] = scan
    end
    local baseKey = scan.slot and GetOptimizedKeybind(scan.slot)
    if baseKey and baseKey ~= "" then
        return Label(baseKey, scan.modifiers, FormatHotkeyWithModifiers(AbbreviateKeybind(baseKey), scan.modifiers))
    end

    -- Fall back to cast spell lookup (handles macros with the item's "use" spell)
    if castSpellID and castSpellID > 0 then
        local result = ActionBarScanner.GetSpellHotkey(castSpellID)
        if result and result ~= "" then return result end
    end

    return ""
end

--- Keybind for a MACRO by name. Macros the normal scanner can't resolve because they cast no
--- spell - /cancelform is the case this exists for - are still bound like any action: find the
--- slot whose action text is this macro, read its key. "" when the macro is on no bound slot
--- (macro-window-only), which is a real state the caller must treat as "cannot surface".
--- @param macroName string
--- @return string abbreviated keybind, or ""
function ActionBarScanner.GetMacroHotkey(macroName)
    if not macroName or macroName == "" then return "" end
    local slotMapping = GetCachedSlotMapping()
    for slot in pairs(slotMapping) do
        if HasAction(slot) then
            local ok, text = pcall(ReadActionText, slot)
            if ok and text == macroName then
                local baseKey = GetOptimizedKeybind(slot)
                if baseKey and baseKey ~= "" then
                    return Label(baseKey, nil, AbbreviateKeybind(baseKey))
                end
                return ""   -- on a slot, but that slot has no key bound
            end
        end
    end
    return ""
end

--- Walk the hotkey chain for one spell and report where it breaks, for
--- /jac inspect hotkeys. Five links each return nil independently and every one of them
--- surfaces on screen as the same thing - a missing keybind - so a report of "no hotkey"
--- cannot be acted on without knowing WHICH link failed.
--- Runs the real functions rather than a re-implementation: a diagnostic that reasons about
--- a copy of the logic ends up describing a code path production does not take.
--- @return table { name, slot, isMacro, macroName, macroFound, modifiers, baseKey, final }
function ActionBarScanner.DebugResolveHotkey(spellID)
    local out = { }
    if not spellID then return out end
    local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(spellID)
    out.name = info and info.name or nil
    if not out.name then return out end          -- link 1: no spell info

    local slot = FindSpellInActions(spellID, out.name)   -- links 2-3: mapping + scan
    out.slot = slot
    if not slot then return out end

    -- link 4: is this a MACRO slot, and does the parse still resolve our spell? A modifier
    -- branch lives or dies here, and this is the link the channel report points at.
    local aType = BlizzardAPI and BlizzardAPI.GetActionInfo and BlizzardAPI.GetActionInfo(slot)
    out.isMacro = (aType == "macro")
    if out.isMacro then
        local MP = LibStub("JustAC-MacroParser", true)
        out.macroName = ReadActionText(slot) or nil
        local entry = MP and MP.GetMacroSpellInfo and MP.GetMacroSpellInfo(slot, spellID, out.name)
        out.macroFound = entry ~= nil
        out.modifiers = entry and entry.modifiers or nil
    end

    out.baseKey = GetOptimizedKeybind(slot)       -- link 5: the slot's binding
    out.final = ActionBarScanner.GetSpellHotkey(spellID)
    return out
end

--- Hotkey-cache health, for /jac inspect hotkeys. Counters only, no gameplay effect.
--- The wipe COUNT is the interesting one: ACTIONBAR_SLOT_CHANGED fires constantly in some
--- situations, every one of those full-wipes spellSlotCache, and the forward-override scan
--- in GetSpellHotkey can only resolve an aura-driven transform by iterating that table. That
--- scan matters for a base spell held in a macro (SearchSlots matches one placed directly on
--- the bar without it): a cache wiped faster than it warms can leave that key unfound, and
--- from outside that is indistinguishable from "this spell has no keybind".
local hotkeyWipeCount, lastHotkeyWipeAt = 0, 0
function ActionBarScanner.GetHotkeyCacheStats()
    local hk, sl = 0, 0
    for _ in pairs(spellHotkeyCache) do hk = hk + 1 end
    for _ in pairs(spellSlotCache) do sl = sl + 1 end
    return {
        hotkeyEntries = hk, slotEntries = sl, valid = spellHotkeyCacheValid,
        wipes = hotkeyWipeCount, sinceWipe = GetTime() - lastHotkeyWipeAt,
        sinceRefresh = GetTime() - lastHotkeyRefreshTime,
    }
end

-- Spell/slot/hotkey caches only; the binding and bar-state caches stay.
function ActionBarScanner.InvalidateHotkeyCache()
    hotkeyWipeCount, lastHotkeyWipeAt = hotkeyWipeCount + 1, GetTime()
    -- Full wipe so stale slot→hotkey entries don't get returned via the
    -- "return previous value while throttled" fast path in GetSpellHotkey.
    -- Partial invalidation (spellHotkeyCacheValid=false only) left stale
    -- spellHotkeyCache and spellSlotCache entries that ACTIONBAR_SLOT_CHANGED
    -- would not clear, causing wrong keybinds after moving abilities on bars.
    WipeSpellCaches()
end

function ActionBarScanner.RebuildKeybindCache()
    InvalidateKeybindCache()
    ValidateAndBuildKeybindCache()
end

function ActionBarScanner.OnSpecialBarChanged()
    InvalidateStateCache()
end

--- The main bar's page changed (ACTIONBAR_PAGE_CHANGED). The page is part of the cached
--- bar state, and no bonus-bar or form event comes with a manual page flip.
function ActionBarScanner.OnBarPageChanged()
    InvalidateStateCache()
end

function ActionBarScanner.OnKeybindsChanged()
    local now = GetTime()

    if (now - lastKeybindChangeTime) < 0.2 then
        return
    end

    lastKeybindChangeTime = now
    -- Soft invalidation only: clear the raw binding-key cache so that the eventual
    -- fresh lookup re-reads from WoW, but do NOT wipe spellHotkeyCache yet.
    -- Gamepad bindings are often not committed when UPDATE_BINDINGS first fires;
    -- wiping spellHotkeyCache immediately causes the next render to call GetBindingKey
    -- before PAD keys are registered, returning keyboard text that then gets
    -- fast-path cached as glyphs permanently.  The 0.3s delayed refresh below
    -- does the full hard wipe once bindings have settled.
    bindingCacheValid = false
    wipe(bindingKeyCache)

    C_Timer.After(0.3, function()
        InvalidateBindingCache()   -- also wipes the keybind/spell caches
        -- Also invalidate UIRenderer's per-icon caches
        local UIRenderer = LibStub("JustAC-UIRenderer", true)
        if UIRenderer and UIRenderer.InvalidateHotkeyCache then
            UIRenderer.InvalidateHotkeyCache()
        end
    end)
end

--------------------------------------------------------------------------------
-- Event-Driven Proc Tracking (SPELL_ACTIVATION_OVERLAY_GLOW_SHOW/HIDE)
--------------------------------------------------------------------------------

local activeProcs = {}
-- [spellID] = the override id its glow also marked active, remembered so the hide clears
-- that same id: by then the override can have ended and no longer resolve to it.
local procAliases = {}
local activeProcsList = {}
local procListDirty = true

function ActionBarScanner.OnProcShow(spellID)
    if spellID and spellID > 0 and not activeProcs[spellID] then
        -- Blizzard can key an overlay glow to a PASSIVE's own id (observed live: a
        -- passive Priest talent whose proc fires off Prayer of Mending). Admitted here,
        -- it reaches BOTH proc consumers - the defensive proc injection classifies it
        -- as healing through the base-spell hop, and the offensive spellbook-proc path
        -- takes anything glowing - so the one shared gate is this ingest.
        if BlizzardAPI and BlizzardAPI.IsPassiveSpell and BlizzardAPI.IsPassiveSpell(spellID) then
            return
        end
        activeProcs[spellID] = true
        procListDirty = true

        -- Track override spell too
        local displayID = BlizzardAPI and BlizzardAPI.GetDisplaySpellID and BlizzardAPI.GetDisplaySpellID(spellID)
        if displayID and displayID ~= spellID and displayID > 0 then
            -- An id already active has its own glow: not this proc's to clear.
            if not activeProcs[displayID] then procAliases[spellID] = displayID end
            activeProcs[displayID] = true
        end
    end
end

function ActionBarScanner.OnProcHide(spellID)
    if spellID and spellID > 0 then
        local displayID = BlizzardAPI and BlizzardAPI.GetDisplaySpellID and BlizzardAPI.GetDisplaySpellID(spellID)

        if activeProcs[spellID] then
            activeProcs[spellID] = nil
            procListDirty = true
        end

        local alias = procAliases[spellID]
        if alias then
            procAliases[spellID] = nil
            if activeProcs[alias] then
                activeProcs[alias] = nil
                procListDirty = true
            end
        end

        if displayID and displayID ~= spellID and activeProcs[displayID] then
            activeProcs[displayID] = nil
            procListDirty = true
        end
    end
end

local function RebuildProcList()
    if not procListDirty then return end
    wipe(activeProcsList)
    for spellID in pairs(activeProcs) do
        activeProcsList[#activeProcsList + 1] = spellID
    end
    procListDirty = false
end

function ActionBarScanner.GetSpellbookProccedSpells()
    RebuildProcList()
    return activeProcsList
end

function ActionBarScanner.ClearAllCaches()
    WipeSpellCaches()
    wipe(abbreviatedKeyCache)
    wipe(normalizedForLabel)
    -- Binding cache bakes in profile.inputPreference at rebuild; without this,
    -- toggling that option shows stale hotkeys until the next UPDATE_BINDINGS.
    InvalidateBindingCache()
    if BlizzardAPI and BlizzardAPI.InvalidateSlotUsabilityCache then
        BlizzardAPI.InvalidateSlotUsabilityCache()
    end
end

function ActionBarScanner.GetSlotForSpell(spellID)
    if not spellID then return nil end

    local cachedSlot = spellSlotCache[spellID]
    if cachedSlot then
        return cachedSlot
    end

    -- Trigger hotkey lookup to populate cache
    local _ = ActionBarScanner.GetSpellHotkey(spellID)
    return spellSlotCache[spellID]
end

-- Is the slot's own action this spell (or an item that casts it), so that C_ActionBar
-- slot-based queries answer for it? A macro slot never is: the spell it resolves to, and
-- thus its cooldown, changes with modifiers even when our target is its no-modifier branch.
-- Counting one as direct made the swipe read the modifier branch's cooldown.
local function DirectSpellSlotMatches(slot, spellID)
    local ok, kind, id = pcall(BlizzardAPI.GetActionInfo, slot)
    if not ok then
        geterrorhandler()(kind)
        return false
    end
    if BlizzardAPI.IsSecretValue(kind) or BlizzardAPI.IsSecretValue(id)
       or type(id) ~= "number" then return false end
    if kind == "item" and GetItemSpell then
        local itemOk, name, itemSpellID = pcall(GetItemSpell, id)
        if not itemOk then
            geterrorhandler()(name)
            return false
        end
        return not BlizzardAPI.IsSecretValue(itemSpellID) and itemSpellID == spellID
    end
    if kind ~= "spell" then return false end
    if id == spellID then return true end
    if C_Spell_GetOverrideSpell then
        local overrideOk, override = pcall(C_Spell_GetOverrideSpell, id, 0, false)
        if not overrideOk then
            geterrorhandler()(override)
        elseif not BlizzardAPI.IsSecretValue(override) and override == spellID then
            return true
        end
        local targetOk, targetOverride = pcall(C_Spell_GetOverrideSpell, spellID, 0, false)
        if not targetOk then
            geterrorhandler()(targetOverride)
        elseif not BlizzardAPI.IsSecretValue(targetOverride) and targetOverride == id then
            return true
        end
    end
    return false
end

function ActionBarScanner.GetDirectSlotForSpell(spellID)
    if not spellID then return nil end
    local cached = directSpellSlotCache[spellID]
    if cached and DirectSpellSlotMatches(cached, spellID) then return cached end
    -- A recent miss stands until it expires or the caches are wiped: the search below
    -- walks every bar spell, and this is read per pool spell per queue build.
    local now = GetTime()
    local missAt = directSpellMissAt[spellID]
    if missAt and (now - missAt) < HOTKEY_REFRESH_INTERVAL then return nil end
    local slot = ActionBarScanner.GetSlotForSpell(spellID)
    if slot and DirectSpellSlotMatches(slot, spellID) then
        directSpellSlotCache[spellID] = slot
        return slot
    end
    -- Hotkey selection can prefer a macro or another rank. Eligibility needs an
    -- exact direct spell even when it is unbound or placed on a different bar.
    for _, entry in ipairs(BlizzardAPI.GetBarSpells()) do
        if DirectSpellSlotMatches(entry.slot, spellID) then
            directSpellSlotCache[spellID] = entry.slot
            return entry.slot
        end
    end
    -- Spell hotkey scans also cache item candidates; GetBarSpells excludes items.
    for _, itemSlot in pairs(itemSlotCache) do
        if itemSlot and DirectSpellSlotMatches(itemSlot, spellID) then
            directSpellSlotCache[spellID] = itemSlot
            return itemSlot
        end
    end
    directSpellSlotCache[spellID] = nil
    directSpellMissAt[spellID] = now
    return nil
end

--- Checked state is also unambiguous on a macro containing only this auto attack.
function ActionBarScanner.GetAutoAttackSlotForSpell(spellID)
    if not IsToggleAttack(spellID) then return nil end
    local slot = ActionBarScanner.GetSlotForSpell(spellID)
    if slot then
        if DirectSpellSlotMatches(slot, spellID) then return slot end
        local ok, info = pcall(C_Spell_GetSpellInfo, spellID)
        if not ok then
            geterrorhandler()(info)
            return nil
        end
        if info and info.name and MacroParser and MacroParser.GetMacroSpellInfo then
            local entry = MacroParser.GetMacroSpellInfo(slot, spellID, info.name)
            if entry and entry.autoAttackOnly == true then return slot end
        end
    end
    return ActionBarScanner.GetDirectSlotForSpell(spellID)
end

--- Does the button that supplies this spell's hotkey also start melee (a macro with a
--- /startattack line)? true only when confirmed; false for a plain button or no button.
--- Cached per spell with the slot caches (bar, binding and macro changes wipe both).
function ActionBarScanner.SpellPressStartsAttack(spellID)
    if not spellID then return false end
    local cached = startsAttackCache[spellID]
    if cached ~= nil then return cached end
    local verdict = false
    local slot = ActionBarScanner.GetSlotForSpell(spellID)
    if slot and MacroParser and MacroParser.GetMacroSpellInfo then
        local ok, kind = pcall(BlizzardAPI.GetActionInfo, slot)
        if ok and not BlizzardAPI.IsSecretValue(kind) and kind == "macro" then
            local okInfo, info = pcall(C_Spell_GetSpellInfo, spellID)
            if okInfo and type(info) == "table" and type(info.name) == "string" then
                local entry = MacroParser.GetMacroSpellInfo(slot, spellID, info.name)
                verdict = entry ~= nil and entry.startsAttack == true
            end
        end
    end
    startsAttackCache[spellID] = verdict
    return verdict
end

-- Returns action slot for an item placed directly on the bar.

function ActionBarScanner.GetDirectSlotForItem(itemID)
    if not itemID then return nil end

    local cached = itemSlotCache[itemID]
    if cached ~= nil then
        return cached or nil
    end

    -- Trigger scan via GetItemHotkey to populate cache
    ActionBarScanner.GetItemHotkey(itemID)
    local result = itemSlotCache[itemID]
    if not result then
        itemSlotCache[itemID] = false
    end
    return result
end

-- Returns action bar cooldown (Blizzard's ground truth for GCD vs spell CD)
function ActionBarScanner.GetActionBarCooldown(spellID)
    if not spellID then return nil, nil end

    local slot = ActionBarScanner.GetSlotForSpell(spellID)
    if not slot then return nil, nil end

    -- The same four values the bare global returned, read from the namespaced struct.
    local info = C_ActionBar_GetActionCooldown and C_ActionBar_GetActionCooldown(slot)
    if not info then return nil, nil end
    return info.startTime, info.duration, info.isEnabled, info.modRate
end

--------------------------------------------------------------------------------
-- Defensive Proc Tracking (HELPFUL/SURVIVAL spells only)
--------------------------------------------------------------------------------

local defensiveProcsList = {}
local defensiveProcsToRemove = {}

-- Validates procs via API to catch stale event cache
local function RebuildDefensiveProcList()
    wipe(defensiveProcsList)
    local toRemove = defensiveProcsToRemove
    wipe(toRemove)

    for spellID in pairs(activeProcs) do
        local stillProcced = BlizzardAPI.IsSpellProcced and BlizzardAPI.IsSpellProcced(spellID)

        if not stillProcced then
            toRemove[#toRemove + 1] = spellID
        else
            local actualID = BlizzardAPI.GetDisplaySpellID(spellID)
            -- Healing procs count as defensive for this list.
            if SpellDB and (SpellDB.IsDefensiveSpell(actualID) or SpellDB.IsHealingSpell(actualID)
                or SpellDB.IsDefensiveSpell(spellID) or SpellDB.IsHealingSpell(spellID)) then
                defensiveProcsList[#defensiveProcsList + 1] = actualID
            end
        end
    end

    for _, staleID in ipairs(toRemove) do
        activeProcs[staleID] = nil
        procAliases[staleID] = nil
        procListDirty = true
    end

end

-- Force revalidation: stale procs cause visible glow color issues
function ActionBarScanner.GetDefensiveProccedSpells()
    RebuildDefensiveProcList()
    return defensiveProcsList
end

--------------------------------------------------------------------------------
-- Assisted Combat Slot Lookup
--------------------------------------------------------------------------------

local cachedAssistedSlot = nil
local assistedSlotDirty = true

--- Invalidate the cached assisted combat slot.
--- Called on ACTIONBAR_SLOT_CHANGED / bar page changes.
function ActionBarScanner.InvalidateAssistedSlot()
    assistedSlotDirty = true
end

--- Returns the first action bar slot containing the Assisted Combat button,
--- or nil if the player hasn't placed it on any bar.
function ActionBarScanner.GetAssistedCombatSlot()
    if not assistedSlotDirty then return cachedAssistedSlot end
    assistedSlotDirty = false
    cachedAssistedSlot = nil
    if not C_ActionBar or not C_ActionBar.FindAssistedCombatActionButtons then return nil end
    local slots = C_ActionBar.FindAssistedCombatActionButtons()
    if slots and slots[1] then
        cachedAssistedSlot = slots[1]
    end
    return cachedAssistedSlot
end

--------------------------------------------------------------------------------
-- Editing the bars (out of combat only)
--------------------------------------------------------------------------------
-- The game's own assist skips an ability only when it has no button on the action bars, so
-- taking it off the bars is the one way to make the game stop suggesting it. These do the bar
-- work; the Abilities tab decides when, asks first, and remembers what to put back.
-- Scanned: the numbered bars and the stance / form pages. NOT 121-144 (pages 11 and 12): page
-- 11 is the skyriding bar, and no numbered bar shows page 12. The vehicle, temporary-form and
-- override bars the game fills itself are pages 16 to 18, past the end of the walk.

--- Same ability, allowing for talent swaps in either direction (the rules SearchSlots uses).
local function SameSpell(a, b)
    if a == b then return true end
    if C_Spell_GetOverrideSpell then
        if C_Spell_GetOverrideSpell(a, 0, false) == b or C_Spell_GetOverrideSpell(b, 0, false) == a then
            return true
        end
    end
    if FindBaseSpellByID and (FindBaseSpellByID(a) == b or FindBaseSpellByID(b) == a) then return true end
    return false
end

--- Where an ability sits on the bars. `slots` = { {slot, id} } for the ability itself (id is
--- what the slot actually holds, so Put Back restores exactly that); `macros` = { {slot,
--- name} } for macros on the bars that cast it, which are reported and never touched.
function ActionBarScanner.FindSpellSlots(spellID)
    local slots, macros = {}, {}
    if not spellID or not BlizzardAPI then return slots, macros end
    for slot = 1, 180 do
        if (slot <= 120 or slot >= 145) and HasAction(slot) then
            local actionType, id, _, macroSpellID = BlizzardAPI.GetActionInfo(slot)
            if actionType == "spell" and type(id) == "number" and SameSpell(id, spellID) then
                slots[#slots + 1] = { slot = slot, id = id }
            elseif actionType == "macro" and type(macroSpellID) == "number" and macroSpellID > 0
                   and SameSpell(macroSpellID, spellID) then
                macros[#macros + 1] = { slot = slot, name = ReadActionText(slot) }
            end
        end
    end
    return slots, macros
end

--- Empty these slots. The cursor is cleared FIRST: picking an action up while holding
--- something drops what was held into the slot instead of emptying it.
--- @return number how many were emptied
function ActionBarScanner.ClearSlots(slots)
    if InCombatLockdown() then return 0 end
    ClearCursor()
    local n = 0
    for _, s in ipairs(slots) do
        if HasAction(s.slot) then
            PickupAction(s.slot)
            ClearCursor()
            n = n + 1
        end
    end
    return n
end

--- Put abilities back where they were. A slot that has since been given something else is
--- left alone, never overwritten. A spell that cannot be picked up (no longer known after
--- a talent change) is not placed and is handed back, so the caller can keep it on record.
--- @return number placed, number taken, table unplaced slots still waiting for their spell
function ActionBarScanner.PlaceSpells(slots)
    local unplaced = {}
    if InCombatLockdown() then return 0, 0, unplaced end
    ClearCursor()
    local placed, taken = 0, 0
    for _, s in ipairs(slots) do
        if HasAction(s.slot) then
            taken = taken + 1
        elseif C_Spell and C_Spell.PickupSpell then
            C_Spell.PickupSpell(s.id)
            if GetCursorInfo() then
                PlaceAction(s.slot)
                placed = placed + 1
            else
                unplaced[#unplaced + 1] = s
            end
            ClearCursor()
        end
    end
    return placed, taken, unplaced
end
