-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Offensive - Offensive tab (queue content, custom priority, burst triggers, gap closers)
local Offensive = LibStub:NewLibrary("JustAC-OptionsOffensive", 3)
if not Offensive then return end

local SpellLists = LibStub("JustAC-OptionsSpellLists")
local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local fullyDisabled = W.fullyDisabled

--- Client check at build time, for text that differs by client.
local function IsForever()
    local SDB = LibStub("JustAC-SpellDB", true)
    return (SDB and SDB.IsForever and SDB.IsForever()) == true
end

local function manaConservationDisabled(addon)
    if fullyDisabled(addon) then return true end
    local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
    if not BlizzardAPI or not UnitPowerMax then return false end
    local ok, maximum = pcall(UnitPowerMax, "player", Enum.PowerType.Mana)
    return ok and not BlizzardAPI.IsSecretValue(maximum)
        and type(maximum) == "number" and maximum == 0
end

-- Offensive queue CONTENT (what abilities the rotation surfaces). Cross-surface (affects the
-- standard queue and the nameplate overlay alike), so it lives with the other offensive
-- content tools here rather than a per-surface display panel.
-- Rendered as an inline group at the bottom of the Offensive "General" sub-tab, under the
-- custom-priority (Custom Queue) controls it shares that tab with.
local function queueContentGroup(addon)
    return {
        type = "group",
        inline = true,
        -- Below the priority list: the list is what the tab is for, and these are
        -- settings you touch once.
        name = L["Queue Content"],
        order = 30,
        args = {
            efficiencyMode = W.select(addon, "efficiencyMode", {
                name = L["Efficiency Mode"], desc = L["Efficiency Mode desc"],
                order = 4, width = "normal",
                default = (function()   -- the profile default (per client, JustAC.lua)
                    local defaults = addon.db.defaults
                    local mode = defaults and defaults.profile and defaults.profile.efficiencyMode
                    if mode == nil then mode = "off" end
                    return mode
                end)(),
                values = {off = L["Efficiency Off"], solo = L["Efficiency Solo"], always = L["Efficiency Always"]},
                onSet = function() addon:ForceUpdate() end,
                disabled = manaConservationDisabled,
            }),
            prioritizeOwnTargets = W.toggle(addon, "prioritizeOwnTargets", {
                name = L["Prioritize Your Own Targets"],
                -- The burst and damage-over-time holds run only on WoW Forever (they step
                -- aside for the game's pick); Retail gets only the enemy-count part.
                desc = IsForever() and L["Prioritize Your Own Targets desc"]
                    or L["Prioritize Your Own Targets Retail desc"],
                order = 5, width = "double", default = false,
                onSet = function() addon:ForceUpdate() end,
                disabled = fullyDisabled,
            }),
            promoteOnTheMove = {
                type = "toggle",
                name = L["On the Move"], desc = L["On the Move desc"],
                order = 5.5, width = "normal",
                -- Raw get/set: the default is per-spec (see SpellQueue.OnTheMoveEnabled).
                get = function()
                    local SQ = LibStub("JustAC-SpellQueue", true)
                    return (SQ and SQ.OnTheMoveEnabled and SQ.OnTheMoveEnabled(addon.db.profile)) or false
                end,
                set = function(_, val)
                    addon.db.profile.promoteOnTheMove = val
                    addon:ForceUpdate()
                end,
                -- Either literal Order choice turns situational moves off, this one included.
                disabled = function() return fullyDisabled(addon) or addon.db.profile.orderExact == true end,
            },
            casterFiller = {
                type = "toggle",
                name = L["Caster Filler"],
                desc = L["Caster Filler desc"],
                order = 6,
                width = "double",
                -- Healer specs only; the melee-weave question doesn't exist elsewhere.
                hidden = function()
                    local spec = C_SpecializationInfo.GetSpecialization()
                    return not (spec and GetSpecializationRole(spec) == "HEALER")
                end,
                get = function()
                    local SpellDB = LibStub("JustAC-SpellDB", true)
                    local key = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
                    local cf = addon.db.profile.casterFiller
                    return (key and cf and cf[key]) or false
                end,
                set = function(_, val)
                    local SpellDB = LibStub("JustAC-SpellDB", true)
                    local key = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
                    if not key then return end
                    addon.db.profile.casterFiller = addon.db.profile.casterFiller or {}
                    addon.db.profile.casterFiller[key] = val or nil
                    addon:ForceUpdate()
                end,
                disabled = function() return fullyDisabled(addon) end,
            },
        },
    }
end

-- Burst-ready cue triggers: its own sub-tab between General and Gap-Closers, since
-- like Gap-Closers it is a toggle plus a list, and General already holds the priority
-- list. The list shows what is in effect: your own triggers, else theorycraft's
-- burst-window markers, else curated class defaults. Editing it makes it yours
-- (Options/SpellLists.lua); Use Defaults hands it back.
local function burstTab(addon)
    local tab = {
        type = "group",
        name = L["Burst"],
        order = 2,
        args = {
            -- The cue and the triggers are one feature: the triggers say WHICH cooldowns,
            -- the cue is how they announce themselves. Split across two groups, the cue read
            -- as an unrelated queue setting.
            burstCueGlow = W.toggle(addon, "burstCueGlow", {
                name = L["Burst Ready Cue"], desc = L["Burst Ready Cue desc"],
                order = 0.5, width = "full", default = true,
                onSet = function() addon:ForceUpdate() end,
                disabled = fullyDisabled,
            }),
        },
    }
    SpellLists.Args(addon, "burst", 1, tab.args)
    -- Where the list on screen comes from, since it can be any of three.
    tab.args.burstSource = {
        type = "description",
        name = function()
            local SQ = LibStub("JustAC-SpellQueue", true)
            -- Guard, THEN call: `SQ and SQ.GetBurstTriggerInfo()` keeps only the first
            -- return, and the source is the second.
            local source
            if SQ and SQ.GetBurstTriggerInfo then source = select(2, SQ.GetBurstTriggerInfo()) end
            return string.format(L["Burst Triggers From"], L["Burst Source " .. (source or "curated")])
        end,
        order = 1.15,
        fontSize = "small",
    }
    return tab
end

function Offensive.CreateTabArgs(addon)
    local CustomQueue = LibStub("JustAC-OptionsCustomQueue", true)
    local GapClosers = LibStub("JustAC-OptionsGapClosers", true)

    -- "General" sub-tab = the queue-content toggles + the custom-priority (Custom Queue)
    -- controls, merged into one panel (the Defensives tab leads with a General sub-tab
    -- the same way). We reuse the Custom Queue tab as the base and add the content group below
    -- its list and ordering; the arg KEY stays "customQueue", which Options/Core.lua's paths use.
    local generalTab = (CustomQueue and CustomQueue.CreateTabArgs) and CustomQueue.CreateTabArgs(addon)
    if generalTab then
        generalTab.name = L["General"]
        generalTab.order = 1
        local content = queueContentGroup(addon)
        generalTab.args.queueContentGroup = content
        -- On the Move moves entries rather than adds content, so it sits with the other
        -- ordering controls, after the Order choice that can turn it off.
        local ordering = generalTab.args.ordering and generalTab.args.ordering.args
        if ordering then
            ordering.promoteOnTheMove, content.args.promoteOnTheMove = content.args.promoteOnTheMove, nil
            ordering.promoteOnTheMove.order = 4
        end
    else
        -- Fallback if the Custom Queue module is unavailable: still surface the toggles.
        generalTab = { type = "group", name = L["General"], order = 1,
                       args = { queueContentGroup = queueContentGroup(addon) } }
    end
    -- WoW Forever: Play Style first, above the list it picks (hidden on Retail).
    local Forever = LibStub("JustAC-OptionsForever", true)
    if Forever and Forever.CreatePlayStyleGroup then
        generalTab.args.playStyleGroup = Forever.CreatePlayStyleGroup(addon, 0.5)
    end

    local tab = {
        type = "group",
        name = L["Offensive"],
        order = 4,
        childGroups = "tab",
        args = {
            -- Sub-tab 1: General (queue content + custom priority)
            customQueue = generalTab,
            -- Sub-tab 2: Burst (cue + trigger list)
            burst = burstTab(addon),
            -- Sub-tab 3: Gap-Closers
            -- (The Blacklist moved to the Abilities tab as the Visibility setting.)
            gapClosers = (GapClosers and GapClosers.CreateTabArgs) and GapClosers.CreateTabArgs(addon) or nil,
        },
    }
    return tab
end
