-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Core - Assembles all option tabs, handles initialization & slash commands
local Options = LibStub:NewLibrary("JustAC-Options", 32)
if not Options then return end

local AceConfigDialog = LibStub("AceConfigDialog-3.0", true)   -- silent: Initialize degrades without it
local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")

-- Sub-module references, resolved once: this file loads after every other Options file (TOC)
local General       = LibStub("JustAC-OptionsGeneral", true)
local Display       = LibStub("JustAC-OptionsDisplay", true)
local Offensive     = LibStub("JustAC-OptionsOffensive", true)
local Disruption    = LibStub("JustAC-OptionsDisruption", true)
local Abilities     = LibStub("JustAC-OptionsAbilities", true)
local Defensives    = LibStub("JustAC-OptionsDefensives", true)
local Profiles      = LibStub("JustAC-OptionsProfiles", true)
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)

-------------------------------------------------------------------------------
-- Dynamic rebuild targets for RefreshAllDynamic below. The ability lists are not here:
-- they draw straight from the profile each time the panel refreshes (Options/SpellLists.lua).
-------------------------------------------------------------------------------
local FORWARDERS = {
    { libName = "JustAC-OptionsAbilities",   methodName = "UpdateAbilitiesOptions"      },
    { libName = "JustAC-OptionsCustomQueue", methodName = "UpdateCustomQueueOptions"    },
}

-- Kept as the external notification points (SpellQueue's right-click blacklist
-- path and JustAC's hotkey-override path call these): blacklist and hotkey
-- overrides both render on the Abilities tab now, so both repoint there.
function Options.UpdateBlacklistOptions(addon)
    local mod = LibStub("JustAC-OptionsAbilities", true)
    if mod and mod.UpdateAbilitiesOptions then
        mod.UpdateAbilitiesOptions(addon)
    end
end

Options.UpdateHotkeyOverrideOptions = Options.UpdateBlacklistOptions

-------------------------------------------------------------------------------
-- WoW Forever: settings with nothing to act on there - no game pick, one spec per class.
-- (Gap-closer defaults exist there: Data/Forever/Defaults.lua GAP_CLOSER.) Hidden there, the
-- same rule as every other Retail-only row: a greyed tick shows no tooltip, so a reason
-- attached to one reached nobody. Applied after every rebuild (RefreshAllDynamic runs before
-- every way into the panel), because a rebuilt sub-tree is a fresh table. Paths are option
-- keys, the `args` levels implied.
-------------------------------------------------------------------------------
local FOREVER_UNUSED = {
    "general.disableBlizzardHighlight",                                 -- the assisted-highlight CVar
    "profiles.specSwitching",                                           -- one spec per class
    -- The mitigation-buff toggle only: no tank buff data there. The slot itself still
    -- carries the crowd-control escape, which has its own toggle.
    "defensives.general.sustainGroup.showMaintenanceSlot",
}

local function ApplyForeverUnused(addon)
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    if not (BAPI and BAPI.HasGamePick) or BAPI.HasGamePick() then return end
    -- A path that stops resolving is an option that moved: recorded, not silently left
    -- showing. `/jac inspect secrecy forever` prints the list.
    Options.foreverUnresolved = {}
    for _, path in ipairs(FOREVER_UNUSED) do
        local node = addon and addon.optionsTable
        for key in path:gmatch("[^.]+") do
            node = node and node.args and node.args[key]
        end
        if node then
            node.hidden = true
        else
            table.insert(Options.foreverUnresolved, path)
        end
    end
end

-- Refresh all dynamic options lists in one call (used by JustAC.lua and slash handler).
function Options.RefreshAllDynamic(addon)
    for _, f in ipairs(FORWARDERS) do
        local mod = LibStub(f.libName, true)
        if mod and mod[f.methodName] then
            mod[f.methodName](addon)
        end
    end
    ApplyForeverUnused(addon)
    -- The lists redraw on this alone: a spec change swaps which list every one of them shows.
    local AceConfigRegistry = LibStub("AceConfigRegistry-3.0", true)
    if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
end

-------------------------------------------------------------------------------
-- Shared display-mode predicates used by options sub-modules
-------------------------------------------------------------------------------
function Options.IsStandardQueueDisabled(addon)
    local dm = addon and addon.db and addon.db.profile and addon.db.profile.displayMode or "queue"
    return dm == "disabled" or dm == "overlay"
end

function Options.IsOverlayDisabled(addon)
    local dm = addon and addon.db and addon.db.profile and addon.db.profile.displayMode or "queue"
    return dm ~= "overlay" and dm ~= "both"
end

function Options.IsFullyDisabled(addon)
    local dm = addon and addon.db and addon.db.profile and addon.db.profile.displayMode or "queue"
    return dm == "disabled"
end

--- True when the Main Queue's defensive icons can be on screen: Show Defensive Icons is
--- on, and the Main Queue is on or the icons are detached (a detached frame shows with
--- the Main Queue off). Preparation and click to cast live on these icons only.
function Options.MainDefensivesCanShow(addon)
    local profile = addon and addon.db and addon.db.profile
    local def = profile and profile.defensives
    if not (def and def.enabled) then return false end
    return def.detached == true or not Options.IsStandardQueueDisabled(addon)
end

--- True when NEITHER surface would show a defensive icon, so defensive-behaviour
--- options have nothing to act on. Both surfaces read the same shared builder, so
--- this must consider both - gating on the standard queue alone wrongly greys the
--- options out for an overlay-only player.
function Options.AreDefensivesUnreachable(addon)
    local profile = addon and addon.db and addon.db.profile
    if not profile then return true end
    local dm = profile.displayMode or "queue"
    local npo = profile.nameplateOverlay
    local overlayEnabled = (dm == "overlay" or dm == "both") and npo and npo.showDefensives
    return not Options.MainDefensivesCanShow(addon) and not overlayEnabled
end

-------------------------------------------------------------------------------
-- Basic and advanced settings. With Show Advanced Settings off (account-wide, off by
-- default) only the controls named in BASIC show; every other control, a new one
-- included, is advanced until it is listed here. Tiers only hide: nothing moves and no
-- saved value changes. Headers, notes and Reset buttons follow the controls beside
-- them, and a spell list's Header/Info/Add/Restore rows follow the list itself. The
-- Abilities page (opened from an icon, rebuilt at runtime) and Profiles are untiered.
-- Paths are option keys from the tab down, as in Documentation/OPTIONS_MAP.md.
-------------------------------------------------------------------------------
local BASIC = {}
for _, path in ipairs({
    "general.showMinimap", "general.showAdvanced",
    "general.cdmGroup.cooldownManagerEnable", "general.cdmGroup.hideCdmAll",
    "general.cdmTrackGroup.cdmTrackAdd", "general.cdmTrackGroup.cdmTrackRemove",
    "disruption.threatCues", "disruption.interruptMode",
    "display.main.layout.enableStandard", "display.main.layout.queueVisibility",
    "display.main.layout.townMode",
    "display.main.layout.targetFrameAnchor", "display.main.layout.queueOrientation",
    "display.main.layout.iconSize", "display.main.layout.panelInteraction",
    "display.main.barsDisplay.showHealthBar", "display.main.barsDisplay.showPetHealthBar",
    "display.main.barsDisplay.showTargetHealthBar",
    "display.main.defensiveDisplay.enabled", "display.main.defensiveDisplay.displayMode",
    "display.main.defensiveDisplay.resetDefensivePosition",
    "display.nameplate.layout.enableOverlay", "display.nameplate.layout.queueVisibility",
    "display.nameplate.layout.iconSize",
    "display.nameplate.defensiveDisplay.showDefensives", "display.nameplate.defensiveDisplay.defensiveDisplayMode",
    "display.nameplate.defensiveDisplay.showHealthBar", "display.nameplate.defensiveDisplay.showPetHealthBar",
    "offensive.customQueue.playStyleGroup.playStyle",
    "general.highlightNextTalent", "general.talentBuild",
    "offensive.customQueue.spellListGroup.priorityList",
    "offensive.customQueue.spellListGroup.mergeNewSpells",
    "offensive.customQueue.queueContentGroup.efficiencyMode",
    "offensive.gapClosers.enabled",
    "defensives.general.spellListGroup.defensiveList",
    "defensives.general.groupHelpGroup.groupHeals", "defensives.general.groupHelpGroup.managedAlert",
    "defensives.general.sustainGroup.showMaintenanceSlot", "defensives.general.sustainGroup.showPetHealCue",
    "defensives.precombat.pbEnabled", "defensives.precombat.recoveryGroup.topoffHeal",
    "defensives.precombat.recoveryGroup.healthRecovery", "defensives.precombat.recoveryGroup.manaRecovery",
    "defensives.precombat.readinessGroup.stealthReminder",
}) do
    BASIC[path] = true
end

local UNTIERED_TABS = { abilities = true, profiles = true }

function Options.ShowingAdvanced(addon)
    local g = addon and addon.db and addon.db.global
    return g ~= nil and g.showAdvanced == true
end

-- Headers, notes and Reset buttons follow. A description is a control when it draws a
-- widget, is a spell list (<key>List beside <key>Add, even before its widget registers)
-- or is named in BASIC.
local function IsFollower(key, node, path, args)
    if node.type == "header" or key == "resetDefaults" then return true end
    if node.type ~= "description" or node.dialogControl or BASIC[path] then return false end
    local prefix = key:match("^(.+)List$")
    return not (prefix and type(args[prefix .. "Add"]) == "table")
end

-- A spell list's own rows (SpellLists.Args: <key>Header/Info/Add/Restore beside
-- <key>List) take the list's tier.
local function ListOwner(key, args)
    for _, part in ipairs({ "Header", "Info", "Add", "Restore" }) do
        local prefix = key:match("^(.+)" .. part .. "$")
        if prefix and type(args[prefix .. "List"]) == "table" then return prefix .. "List" end
    end
    return nil
end

local function SortedKeys(args)
    local keys = {}
    for k, v in pairs(args) do
        if type(v) == "table" then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b)
        local oa, ob = args[a].order, args[b].order
        oa = type(oa) == "number" and oa or 100
        ob = type(ob) == "number" and ob or 100
        if oa ~= ob then return oa < ob end
        return tostring(a) < tostring(b)
    end)
    return keys
end

-- Weak set of the nodes HideUnlessAdvanced wrapped, for Options.IsAdvanced (the map).
local advancedNodes = setmetatable({}, { __mode = "k" })

function Options.IsAdvanced(node)
    return advancedNodes[node] == true
end

local function HideUnlessAdvanced(addon, node)
    advancedNodes[node] = true
    local own = node.hidden
    node.hidden = function(info, ...)
        if not Options.ShowingAdvanced(addon) then return true end
        if type(own) == "function" then return own(info, ...) end
        return own
    end
end

local function AllHidden(controls, info, ...)
    for _, c in ipairs(controls) do
        local h = c.hidden
        if type(h) == "function" then h = h(info, ...) end
        if not h then return false end
    end
    return true
end

-- A basic box or a plain note can still be left with nothing to show: the class, spec or
-- client can hide every basic control it holds by the controls' own rules. With the
-- switch off it then hides too, instead of showing an empty box or a stray line. A note
-- with its own hidden rule already decides for itself.
local function HideWhenEmpty(addon, node, controls)
    if #controls == 0 then return end
    local own = node.hidden
    if node.type ~= "group" and own ~= nil then return end
    node.hidden = function(info, ...)
        if not Options.ShowingAdvanced(addon) and AllHidden(controls, info, ...) then return true end
        if type(own) == "function" then return own(info, ...) end
        return own
    end
end

-- Marks every node under args basic or not and wraps the hidden of each that is not.
-- Returns whether any control under args is basic, and those basic controls.
local function Tier(addon, args, prefix)
    local keys = SortedKeys(args)
    local basic, owned = {}, {}
    local anyBasic = false
    local pageControls = {}
    -- Controls and groups first: their tier is their own.
    for _, k in ipairs(keys) do
        local node = args[k]
        if node.type == "group" then
            basic[k], owned[k] = Tier(addon, node.args or {}, prefix .. k .. ".")
        elseif not IsFollower(k, node, prefix .. k, args) and not ListOwner(k, args) then
            basic[k] = BASIC[prefix .. k] == true
            owned[k] = basic[k] and { node } or {}
        end
        if basic[k] then anyBasic = true end
    end
    -- List rows follow their list.
    for _, k in ipairs(keys) do
        local owner = ListOwner(k, args)
        if owner then
            basic[k] = basic[owner] == true
            owned[k] = basic[k] and { args[k] } or {}
        end
    end
    for _, k in ipairs(keys) do
        for _, c in ipairs(owned[k] or {}) do pageControls[#pageControls + 1] = c end
    end
    -- Headers and notes follow their segment (header to header); a segment with no
    -- controls, the Reset button and its header follow the whole page.
    local i = 1
    while i <= #keys do
        local j, segmentBasic, hasControl = i, false, false
        local segmentControls = {}
        repeat
            local k = keys[j]
            if basic[k] ~= nil then
                hasControl = true
                if basic[k] then segmentBasic = true end
                for _, c in ipairs(owned[k]) do segmentControls[#segmentControls + 1] = c end
            end
            j = j + 1
        until j > #keys or args[keys[j]].type == "header"
        if not hasControl then segmentBasic, segmentControls = anyBasic, pageControls end
        for n = i, j - 1 do
            local k = keys[n]
            if basic[k] == nil then
                if k == "resetDefaults" then
                    basic[k] = anyBasic
                else
                    basic[k] = segmentBasic
                    HideWhenEmpty(addon, args[k], segmentControls)
                end
            end
        end
        i = j
    end
    for _, k in ipairs(keys) do
        local node = args[k]
        if not basic[k] then
            HideUnlessAdvanced(addon, node)
        elseif node.type == "group" then
            HideWhenEmpty(addon, node, owned[k])
        end
    end
    return anyBasic, pageControls
end

function Options.ApplyTiers(addon, tabs)
    for tab, node in pairs(tabs) do
        if not UNTIERED_TABS[tab] and type(node) == "table" and node.args then
            if not Tier(addon, node.args, tab .. ".") then HideUnlessAdvanced(addon, node) end
        end
    end
end

-------------------------------------------------------------------------------
-- Assemble all tabs into one AceConfig options table
-------------------------------------------------------------------------------
local function CreateOptionsTable(addon)
    local args = {}

    -- Each sub-module contributes its tab via CreateTabArgs
    if General then
        args.general = General.CreateTabArgs(addon)
    end
    if Display then
        args.display = Display.CreateTabArgs(addon)
    end
    if Offensive then
        args.offensive = Offensive.CreateTabArgs(addon)
    end
    if Abilities then
        args.abilities = Abilities.CreateTabArgs(addon)
    end
    if Defensives then
        args.defensives = Defensives.CreateTabArgs(addon)
    end
    if Disruption then
        args.disruption = Disruption.CreateTabArgs(addon)
    end
    Options.ApplyTiers(addon, args)

    -- Profiles placeholder (replaced with AceDBOptions in Initialize)
    args.profiles = {
        type = "group",
        name = L["Profiles"],
        desc = L["Profiles desc"],
        order = 6,
        args = {},
    }

    return {
        name = L["JustAssistedCombat"],
        handler = addon,
        type = "group",
        -- Deliberate two-level navigation: sections in the tree sidebar, pages
        -- within a section as text-width tabs. Declared (it is also the AceConfig
        -- default) so the sidebar reads as a choice, not an omission.
        childGroups = "tree",
        args = args,
    }
end

-------------------------------------------------------------------------------
-- /jac inspect <topic> dispatch. The topic list itself lives in DebugCommands,
-- next to the methods it names, so the dispatch and the topic list cannot
-- drift apart (they had). Every method accepts (addon, topicArg);
-- the no-arg diagnostics simply ignore topicArg.
-------------------------------------------------------------------------------
local function InspectTopics()
    local DC = LibStub("JustAC-DebugCommands", true)
    return (DC and DC.GetInspectTopics and DC.GetInspectTopics()) or {}
end

-------------------------------------------------------------------------------
-- Slash command handler
-------------------------------------------------------------------------------
local function HandleSlashCommand(addon, input)
    if not input or input == "" or input:match("^%s*$") then
        if addon.InitializeDefensiveSpells then
            addon:InitializeDefensiveSpells()
        end
        Options.RefreshAllDynamic(addon)
        if AceConfigDialog then
            AceConfigDialog:Open("JustAssistedCombat")
        else
            addon:Print("|cffff6666Options panel unavailable:|r the AceConfig library did not load. Reinstall JustAC (its Libs folder is incomplete), or install Ace3 from CurseForge.")
        end
        return
    end

    local command, arg = input:match("^(%S+)%s*(.-)%s*$")
    if not command then return end
    command = command:lower()
    if arg == "" then arg = nil end

    local DebugCommands = LibStub("JustAC-DebugCommands", true)

    local function CallDebug(methodName, ...)
        if not DebugCommands or type(DebugCommands[methodName]) ~= "function" then
            addon:Print("DebugCommands module not available")
            return
        end
        local output = DebugCommands.ChatOutput(addon)
        DebugCommands[methodName](output, ...)
    end

    if command == "toggle" then
        if addon.db and addon.db.profile then
            local paused = not addon.db.profile.isManualMode
            addon:SetPaused(paused)
            addon:Print(paused and "Display paused" or "Display resumed")
            -- The General page names a paused queue; redraw it if the panel is open.
            local AceConfigRegistry = LibStub("AceConfigRegistry-3.0", true)
            if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
        end

    elseif command == "debug" then
        if addon.db and addon.db.profile then
            addon.db.profile.debugMode = not addon.db.profile.debugMode
            if BlizzardAPI and BlizzardAPI.RefreshDebugMode then
                BlizzardAPI.RefreshDebugMode()
            end
            addon:Print("Debug mode: " .. (addon.db.profile.debugMode and "ON" or "OFF"))
        end

    elseif command == "reset" then
        -- The last way back when the panel can't be reached with the mouse, so it has to
        -- undo everything that strands it, not just the position. Moving it alone was not
        -- enough: a locked panel still refuses to drag once it arrives, click-through mode
        -- stops it taking mouse input at all, and target-frame docking would re-anchor it
        -- away again on the very next line - which also meant SavePosition declined to
        -- record the rescue, since it refuses to save while docked. So the rescue undocks
        -- even though the default docks, and lands on the default's fallback spot.
        local p = addon.db and addon.db.profile
        if not p then return end
        p.panelInteraction  = "unlocked"
        p.targetFrameAnchor = "DISABLED"
        -- The minimap button is the last way in when the panel is unreachable; a reset
        -- must bring it back too, or "I hid the button and locked the panel" has no exit.
        p.minimap = p.minimap or {}
        p.minimap.hide = false
        local DBIcon = LibStub("LibDBIcon-1.0", true)
        if DBIcon then DBIcon:Show("JustAssistedCombat") end
        p.framePosition = { point = "BOTTOM", relativePoint = "BOTTOM", x = 416, y = 356 }
        if p.defensives then
            p.defensives.detachedPosition = { point = "CENTER", relativePoint = "CENTER", x = 0, y = 100 }
        end
        addon.targetframe_anchored = false

        local UIFF = LibStub("JustAC-UIFrameFactory", true)
        if addon.mainFrame and UIFF and UIFF.ApplySavedPosition then
            addon.mainFrame:ClearAllPoints()
            UIFF.ApplySavedPosition(addon, p)
        end
        if addon.defensiveFrame then
            addon.defensiveFrame:ClearAllPoints()
            addon.defensiveFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
        end
        if addon.UpdateFrameSize then addon:UpdateFrameSize() end
        -- Interaction mode applied directly: reset must work from any state.
        local UIR = LibStub("JustAC-UIRenderer", true)
        if UIR and UIR.ApplyInteractionMode then UIR.ApplyInteractionMode(addon, p) end
        if addon.ForceUpdateAll then addon:ForceUpdateAll() end
        -- The options panel may be open on the very settings just changed underneath it.
        local AceConfigRegistry = LibStub("AceConfigRegistry-3.0", true)
        if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
        if p.defensives and p.defensives.detached then
            addon:Print("Panel unlocked, undocked and moved back to its default spot - the detached defensive frame too.")
        else
            addon:Print("Panel unlocked, undocked and moved back to its default spot.")
        end

    elseif command == "hud" then
        local DebugHUD = LibStub("JustAC-DebugHUD", true)
        if DebugHUD and DebugHUD.Toggle then
            DebugHUD.Toggle(addon)
        else
            addon:Print("Debug HUD module not available")
        end

    elseif command == "guide" then
        local Guide = LibStub("JustAC-UIRotationGuide", true)
        if Guide and Guide.HasGuide() then
            Guide.Toggle()
        else
            addon:Print("There is no rotation guide for this class.")
        end

    elseif command == "enable" then
        -- Un-disable the current spec (clears the "DISABLED" spec-profile
        -- sentinel: "(Disabled)" on the Profiles page, or what earlier versions
        -- wrote for healer specs at first run).
        local spec = C_SpecializationInfo.GetSpecialization()
        if not spec then
            addon:Print("No specialization active.")
        elseif addon.db.char.specProfiles and addon.db.char.specProfiles[spec] == "DISABLED" then
            addon.db.char.specProfiles[spec] = nil
            addon:OnSpecChange()
            addon:Print("Enabled for this spec.")
        else
            addon:Print("Already enabled for this spec.")
        end
    elseif command == "profile" then
        CallDebug("ManageProfile", arg)

    elseif command == "find" then
        CallDebug("FindSpell", arg)

    elseif command == "why" then
        CallDebug("WhyDiagnostics", arg)

    elseif command == "inspect" then
        if not DebugCommands then
            addon:Print("DebugCommands module not available")
            return
        end
        local topic, topicArg = nil, nil
        if arg then
            topic, topicArg = arg:match("^(%S+)%s*(.-)%s*$")
            if topicArg == "" then topicArg = nil end
        end
        if not topic then
            CallDebug("ShowInspectTopics")
            return
        end
        topic = topic:lower()
        local method = InspectTopics()[topic]
        if method then
            CallDebug(method, topicArg)
        else
            addon:Print("Unknown inspect topic: '" .. topic .. "'. Type '/jac inspect' for the list.")
        end

    elseif command == "cdm" then
        local CA = LibStub("JustAC-CdmAdvisor", true)
        local sub = arg and arg:lower()
        if not CA then
            addon:Print("Cooldown Manager module not available")
        elseif sub == "track-hidden" then
            CA.ConfirmTrackHidden()
        elseif sub == "undo" then
            CA.RunUndoTrackHidden()
        else
            addon:Print("Usage: /jac cdm track-hidden | undo")
        end

    elseif command == "help" then
        CallDebug("ShowHelp")

    else
        addon:Print("Unknown command. Type '/jac help' for available commands.")
    end
end

-------------------------------------------------------------------------------
-- Initialization - called from JustAC:OnInitialize
-------------------------------------------------------------------------------
function Options.Initialize(addon)
    -- FIRST, before anything that can fail: the minimap button's menu drives `/jac toggle`
    -- and `/jac reset` through this, and those are the rescue actions - they must
    -- work precisely when the options table below did NOT build. HandleSlashCommand
    -- has no dependency on that table.
    Options.RunSlashCommand = function(input) HandleSlashCommand(addon, input) end

    -- SILENT lookups: the branch below is the graceful "no options panel" path, but a
    -- non-silent LibStub errors before it can run, so a missing AceConfig took the
    -- addon down instead of degrading to slash commands as intended.
    local AceConfig = LibStub("AceConfig-3.0", true)
    local AceDBOptions = LibStub("AceDBOptions-3.0", true)

    if not AceConfig or not AceConfigDialog then
        if addon.Print then
            addon:Print("Warning: AceConfig dependencies not found. Options panel will not be available.")
        end
        addon:RegisterChatCommand("justac", function(input) HandleSlashCommand(addon, input) end)
        addon:RegisterChatCommand("jac", function(input) HandleSlashCommand(addon, input) end)
        return
    end

    addon.optionsTable = CreateOptionsTable(addon)

    if AceDBOptions then
        addon.optionsTable.args.profiles = AceDBOptions:GetOptionsTable(addon.db)
        addon.optionsTable.args.profiles.order = 6

        -- AceDBOptions uses a shared args table across ALL addons.
        -- Shallow-copy it so our modifications don't leak into other addons' panels.
        local sharedArgs = addon.optionsTable.args.profiles.args
        local localArgs = {}
        for k, v in pairs(sharedArgs) do
            localArgs[k] = v
        end
        addon.optionsTable.args.profiles.args = localArgs

        -- Remove verbose AceDBOptions descriptions to save vertical space
        if localArgs.desc then localArgs.desc = { type = "description", name = "", order = localArgs.desc.order } end
        if localArgs.descreset then localArgs.descreset = { type = "description", name = "", order = localArgs.descreset.order } end
        if localArgs.choosedesc then localArgs.choosedesc = { type = "description", name = "", order = localArgs.choosedesc.order } end
        if localArgs.copydesc then localArgs.copydesc = { type = "description", name = "", order = localArgs.copydesc.order } end
        if localArgs.deldesc then localArgs.deldesc = { type = "description", name = "", order = localArgs.deldesc.order } end
        if localArgs.resetdesc then localArgs.resetdesc = { type = "description", name = "", order = localArgs.resetdesc.order } end

        -- Reset Profile and Copy From overwrite every list, hidden ability, hotkey label
        -- and position for every character on the profile, with no undo, so they ask
        -- first, as AceDBOptions' own Delete does. Copies, not edits: the shared entries
        -- belong to every addon's panel. AceConfigDialog builds the question from their
        -- localized name and desc; a select asks on the pick, before `set` runs, and a
        -- cancel leaves the profile as it was.
        for _, k in ipairs({ "reset", "copyfrom" }) do
            local shared = localArgs[k]
            if type(shared) == "table" then
                local copy = {}
                for field, value in pairs(shared) do copy[field] = value end
                copy.confirm = true
                localArgs[k] = copy
            end
        end

        -- Add per-spec profile switching to the profiles section
        if not Profiles then Profiles = LibStub("JustAC-OptionsProfiles", true) end
        if Profiles and Profiles.AddSpecProfileOptions then
            Profiles.AddSpecProfileOptions(addon)
        end
    end

    AceConfig:RegisterOptionsTable("JustAssistedCombat", addon.optionsTable)
    -- Wide enough that a three-tab row (Display, Offensive) stays under the
    -- tab widget's 75%-of-width fill threshold - past it, AceGUI stretches every
    -- tab in the row to fill the panel instead of fitting them to their text.
    -- Tall enough that the heavier pages open with their lower boxes in view, capped
    -- to the screen so the frame never runs off a small or high-scale display.
    local screenHeight = UIParent and UIParent:GetHeight()
    local panelHeight = 640
    if type(screenHeight) == "number" and screenHeight > 0 then
        panelHeight = math.min(680, math.floor(screenHeight - 60))
    end
    AceConfigDialog:SetDefaultSize("JustAssistedCombat", 800, panelHeight)
    local blizFrame = AceConfigDialog:AddToBlizOptions("JustAssistedCombat", "JustAssistedCombat")

    -- Blizzard's Settings panel is the THIRD way in, and the only one that opens the
    -- options table directly: the slash command and the right-click both seed the defensive
    -- and gap-closer lists and rebuild the dynamic parts (RefreshAllDynamic)
    -- immediately before showing anything, and Settings did neither. It got whatever the
    -- one startup rebuild below produced - and that runs inside OnInitialize, on
    -- ADDON_LOADED, before the player's spellbook and spec are known. The lists that are
    -- built FROM those came up empty, and stayed empty for anyone who only ever opened the
    -- options through Settings. Rebuild on show, then notify so the panel re-feeds: this
    -- hook runs after the widget has already fed itself once.
    if blizFrame then
        local AceConfigRegistry = LibStub("AceConfigRegistry-3.0", true)
        blizFrame:HookScript("OnShow", function()
            if addon.InitializeDefensiveSpells then addon:InitializeDefensiveSpells() end
            Options.RefreshAllDynamic(addon)
            if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
        end)
    end

    -- Still populated once here: the panel is reachable from Blizzard's own
    -- addon-list shortcuts, and a first paint with content beats one that fills in.
    Options.RefreshAllDynamic(addon)

    addon:RegisterChatCommand("justac", function(input) HandleSlashCommand(addon, input) end)
    addon:RegisterChatCommand("jac", function(input) HandleSlashCommand(addon, input) end)
end
