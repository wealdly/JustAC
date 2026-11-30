-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Form Cache Module - Tracks current shapeshift form and available forms
local FormCache = LibStub:NewLibrary("JustAC-FormCache", 11)
if not FormCache then return end

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)

-- Hot path cache
local GetTime = GetTime
local pairs = pairs

local cachedFormData = {
    -- Stance bar position (1-N) matching macro [form:X] conditionals (0 = caster/no form)
    currentStanceIndex = 0,
    currentFormName = "",
    availableForms = {},
    spellToFormMap = {},
    lastUpdate = 0,
    lastFullScan = 0,
}

-- Two cadences. The ACTIVE stance is polled: a cheap read, and the form event is not a
-- complete signal for it. The form LIST moves only with the form events, which call
-- InvalidateCache; its timer is a backstop for a missed one.
local FORM_POLL_INTERVAL = 0.1
local FORM_LIST_TTL = 1.0
local formListStale = true   -- invalidated, or a form's name has not loaded yet
local lastFormListScan = 0
local listedForms = 0        -- stance count at the last list scan

local function ScanSpellbookForFormSpells()
    local formSpells = {}

    -- Build a set of form spell IDs first (O(numForms)), avoiding O(numSpells×numForms) inner loop
    local formSpellSet = {}
    local numForms = BlizzardAPI.GetNumShapeshiftForms()
    for i = 1, numForms do
        local _, _, _, formSpellID = BlizzardAPI.GetShapeshiftFormInfo(i)
        if formSpellID then
            formSpellSet[formSpellID] = true
        end
    end

    if not next(formSpellSet) then return formSpells end

    local numTabs = C_SpellBook.GetNumSpellBookSkillLines()
    for tabIndex = 1, numTabs do
        local skillLine = C_SpellBook.GetSpellBookSkillLineInfo(tabIndex)

        if skillLine and skillLine.itemIndexOffset and skillLine.numSpellBookItems then
            for spellIndex = skillLine.itemIndexOffset + 1, skillLine.itemIndexOffset + skillLine.numSpellBookItems do
                local itemType, actionID, spellID = C_SpellBook.GetSpellBookItemType(spellIndex, Enum.SpellBookSpellBank.Player)
                local id = (itemType == Enum.SpellBookItemType.Spell) and (spellID or actionID) or nil

                if id and formSpellSet[id] then
                    local spellInfo = BlizzardAPI and BlizzardAPI.GetSpellInfo(id)
                    if spellInfo and spellInfo.name then
                        formSpells[id] = spellInfo.name
                    end
                end
            end
        end
    end

    return formSpells
end

local function DetermineSpellFormTarget(spellID)
    local numForms = BlizzardAPI.GetNumShapeshiftForms()
    for i = 1, numForms do
        local _, _, _, formSpellID = BlizzardAPI.GetShapeshiftFormInfo(i)
        if formSpellID and formSpellID == spellID then
            return i
        end
    end
    
    return nil
end

local function BuildSpellToFormMapping()
    local currentTime = GetTime()
    
    if cachedFormData.lastFullScan > 0 and (currentTime - cachedFormData.lastFullScan) < 30 then
        return cachedFormData.spellToFormMap
    end
    
    local mapping = {}
    local formSpells = ScanSpellbookForFormSpells()
    
    for spellID in pairs(formSpells) do
        local targetForm = DetermineSpellFormTarget(spellID)
        if targetForm then
            mapping[spellID] = targetForm
        end
    end
    
    cachedFormData.spellToFormMap = mapping
    cachedFormData.lastFullScan = currentTime
    
    return mapping
end

-- GetShapeshiftForm() returns nil during loading; iteration is always reliable
local function FindActiveStanceIndex(numForms)
    for i = 1, numForms do
        local _, active = BlizzardAPI.GetShapeshiftFormInfo(i)
        if active and active ~= 0 then
            return i
        end
    end
    return 0  -- No active form = caster form
end

local function FormSpellName(spellID)
    local spellInfo = spellID and BlizzardAPI.GetSpellInfo(spellID)
    if not spellInfo then return nil end
    return spellInfo.name
end

-- Refill the form list in place. Only name/spellID are consumed (GetFormIDBySpellID match loops).
local function RefreshFormList(numForms, stanceIndex, currentTime)
    local forms = cachedFormData.availableForms
    local namesKnown = true
    for i = 1, numForms do
        local icon, _, _, spellID = BlizzardAPI.GetShapeshiftFormInfo(i)
        if icon and spellID then
            local entry = forms[i]
            if not entry then
                entry = {}
                forms[i] = entry
            end
            entry.spellID = spellID
            entry.name = FormSpellName(spellID)
            if not entry.name then namesKnown = false end
        else
            forms[i] = nil
        end
    end
    for i = numForms + 1, listedForms do forms[i] = nil end
    listedForms = numForms

    -- Caster/no-form has no spell, so the name stays "" - the only consumers compare
    -- form names against spell names, which "" can never match.
    local formName = ""
    if stanceIndex > 0 and stanceIndex <= numForms then
        local _, _, _, spellID = BlizzardAPI.GetShapeshiftFormInfo(stanceIndex)
        if spellID then
            local name = FormSpellName(spellID)
            if name then formName = name else namesKnown = false end
        end
    end
    cachedFormData.currentFormName = formName

    -- A name that has not loaded is retried on the next poll.
    formListStale = not namesKnown
    lastFormListScan = currentTime
end

local function UpdateFormCache()
    local currentTime = GetTime()
    
    if (currentTime - cachedFormData.lastUpdate) < FORM_POLL_INTERVAL then
        return
    end
    
    local numForms = BlizzardAPI.GetNumShapeshiftForms()
    
    local stanceIndex = FindActiveStanceIndex(numForms)
    
    local formChanged = cachedFormData.currentStanceIndex ~= stanceIndex
    cachedFormData.currentStanceIndex = stanceIndex
    cachedFormData.lastUpdate = currentTime

    if formListStale or formChanged or numForms ~= listedForms
       or (currentTime - lastFormListScan) >= FORM_LIST_TTL then
        RefreshFormList(numForms, stanceIndex, currentTime)
    end
    
    if formChanged or (currentTime - cachedFormData.lastFullScan) > 30 then
        BuildSpellToFormMapping()
    end
end

function FormCache.GetActiveForm()
    UpdateFormCache()
    return cachedFormData.currentStanceIndex
end

function FormCache.GetActiveFormName()
    UpdateFormCache()
    return cachedFormData.currentFormName
end

function FormCache.InvalidateCache()
    cachedFormData.lastUpdate = 0
    formListStale = true
end

function FormCache.InvalidateSpellMapping()
    cachedFormData.lastFullScan = 0
    wipe(cachedFormData.spellToFormMap)
end

function FormCache.OnPlayerLogin()
    FormCache.InvalidateCache()
    FormCache.InvalidateSpellMapping()
    
    local addon = LibStub("AceAddon-3.0"):GetAddon("JustAssistedCombat", true)
    if addon and addon.ScheduleTimer then
        addon:ScheduleTimer(function()
            UpdateFormCache()
        end, 1.0)
    else
        UpdateFormCache()
    end
end

function FormCache.GetFormIDBySpellID(spellID)
    if not spellID then return nil end

    UpdateFormCache()

    local mapping = cachedFormData.spellToFormMap
    local cached = mapping[spellID]
    if cached then return cached end
    if cached == false then return nil end  -- negative cache hit
    
    for formID, formData in pairs(cachedFormData.availableForms) do
        if formData.spellID and formData.spellID == spellID then
            return formID
        end
    end
    
    -- Rotation may return base ID while stance bar uses override spell
    if C_Spell and C_Spell.GetOverrideSpell then
        local overrideID = C_Spell.GetOverrideSpell(spellID)
        if overrideID and overrideID ~= spellID then
            if mapping[overrideID] then
                mapping[spellID] = mapping[overrideID]
                return mapping[overrideID]
            end
            for formID, formData in pairs(cachedFormData.availableForms) do
                if formData.spellID and formData.spellID == overrideID then
                    mapping[spellID] = formID
                    return formID
                end
            end
        end
    end
    
    -- Fallback: match by name when rotation uses different spell ID for same form
    local spellInfo = BlizzardAPI and BlizzardAPI.GetSpellInfo(spellID)
    if spellInfo and spellInfo.name then
        local spellName = spellInfo.name
        for formID, formData in pairs(cachedFormData.availableForms) do
            if formData.name and formData.name == spellName then
                mapping[spellID] = formID
                return formID
            end
        end
    end
    
    BuildSpellToFormMapping()
    mapping = cachedFormData.spellToFormMap
    local result = mapping[spellID]
    if not result then
        mapping[spellID] = false  -- negative cache: not a form spell
    end
    return result
end

