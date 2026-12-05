-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/General - add-on setup (minimap button, Show Advanced Settings) and Blizzard UI
-- integration (the Cooldown Manager, the on-bar highlight)
local General = LibStub:NewLibrary("JustAC-OptionsGeneral", 10)
if not General then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local fullyDisabled = W.fullyDisabled

--- Push the per-panel cosmetic hides to the tracker. Shared by all four toggles.
local function ApplyCdmVisibility(a)
    local MT = LibStub("JustAC-MaintenanceTracker", true)
    if MT and MT.ApplyViewerVisibility then MT.ApplyViewerVisibility(a.db.profile) end
end

-- The hide toggles follow the same game setting the Cooldown Manager tick reads.
local function cdmOff()
    return not (GetCVarBool and GetCVarBool("cooldownViewerEnabled"))
end

--- One client check, at build time: the intro text and the Cooldown Manager switch's tooltip
--- differ by client, and Track Your Rotation's Buffs is Forever only.
local function IsForever()
    local SDB = LibStub("JustAC-SpellDB", true)
    return (SDB and SDB.IsForever and SDB.IsForever()) == true
end

--- The start-here text: its first line is the status, set apart by a blank line; each
--- later line is a "Label: where" step whose label takes the gold of Blizzard's settings
--- labels. A line without a colon (ASCII or full-width) stays plain.
local INTRO_COLONS = { ":", "\239\188\154" } -- ASCII and full-width (U+FF1A)
local function introText(text)
    local out
    for raw in tostring(text):gmatch("[^\n]+") do
        local line = raw
        if not out then
            out = line .. "\n"
        else
            -- Earliest colon, matched as whole strings so a UTF-8 sequence is never split.
            local cut
            for _, colon in ipairs(INTRO_COLONS) do
                local s, e = line:find(colon, 1, true)
                if s and (not cut or s < cut) then cut = e end
            end
            if cut then line = "|cffffd100" .. line:sub(1, cut) .. "|r" .. line:sub(cut + 1) end
            out = out .. "\n" .. line
        end
    end
    return out or ""
end

--- Why no queue shows: one line per saved state that hides it, each naming the way back,
--- or nil when none applies. Read on every panel refresh. The pause toggle (minimap
--- menu, /jac toggle) and /jac enable notify the panel; sets made in the
--- panel redraw it. The spec check mirrors JustAC:OnSpecChange, which disables a spec only
--- while Spec-Based Switching is on.
local function queueOffReasons(addon)
    local db = addon and addon.db
    local profile = db and db.profile
    if not profile then return nil end
    local lines = {}
    if profile.isManualMode then
        lines[#lines + 1] = L["Queue Paused Note"]
    end
    local char = db.char
    local CSI = C_SpecializationInfo
    local spec = CSI and CSI.GetSpecialization and CSI.GetSpecialization()
    if spec and char and char.specProfilesEnabled and char.specProfiles
        and char.specProfiles[spec] == "DISABLED" then
        lines[#lines + 1] = L["Spec Disabled Note"]
    end
    local Opt = LibStub("JustAC-Options", true)   -- per call: Options/Core.lua loads later
    if Opt and Opt.IsFullyDisabled and Opt.IsFullyDisabled(addon) then
        lines[#lines + 1] = L["Queues Off Note"]
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

--- The Cooldown Manager box (switch, hide note, four hide toggles) and the Track Every
--- Hidden Buff box, as two inline groups, mounted on General on both clients. enableDesc
--- is the switch's tooltip, which differs by client. RAW entries where not W.toggle: buildBase only injects `addon` into hidden/disabled
--- for widgets it builds. A raw table's callback receives AceConfig's `info`, so taking an
--- `a` argument and indexing a.db throws mid-render - which breaks the whole panel's layout,
--- scrollbar included. Close over `addon`, never index `info`.
function General.CreateCdmBoxes(addon, cdmOrder, hiddenOrder, enableDesc)
    local cdmBox = {
        type = "group", inline = true, order = cdmOrder,
        name = L["Cooldown Manager"],
        args = {
            cooldownManagerEnable = {
                type = "toggle",
                name = L["Enable Cooldown Manager"],
                desc = enableDesc,
                order = 1, width = "double",
                get = function() return GetCVarBool("cooldownViewerEnabled") end,
                set = function(_, on)
                    local MT = LibStub("JustAC-MaintenanceTracker", true)
                    local applied, reason = false, "unavailable"
                    if MT and MT.SetCooldownManagerEnabled then
                        applied, reason = MT.SetCooldownManagerEnabled(on)
                    end
                    if not applied then
                        if reason == "combat" then
                            addon:Print(L["Cooldown Manager combat warning"])
                        else
                            addon:Print(L["Cooldown Manager enable failed"]:format(tostring(reason)))
                        end
                        W.NotifyChange()
                        return
                    end
                    addon.db.profile.cooldownManagerEnable = on
                    if MT.ApplyViewerVisibility then MT.ApplyViewerVisibility(addon.db.profile) end
                    W.NotifyChange()
                end,
                -- Deliberately NOT gated on having a maintenance buff. It used to be,
                -- back when this lived in a tank-branded defensive section - but it
                -- writes a GAME-WIDE CVar, so greying it for non-tanks told most of the
                -- player base that a client setting was unavailable to them, and took
                -- the hide-panel toggles below down with it (they are gated on this
                -- being on). Any spec may legitimately want Blizzard's panels on, or on
                -- and hidden.
            },
            -- Cosmetic only, per panel. Each stays SHOWN - that is what keeps its aura
            -- data live and readable - and merely becomes invisible and click-through.
            -- We never enable a panel the player disabled; this only tidies visible ones.
            -- No reset touches these: they act on Blizzard's panels, not JustAC's display.
            hideCdmHeader = {
                type = "description", order = 2, fontSize = "small",
                name = L["Hide Panels desc"],
                hidden = cdmOff,
            },
            -- All four at once: the answer for a player who does not use the Cooldown Manager.
            hideCdmAll = {
                type = "toggle", order = 2.5, width = "full",
                name = L["Hide All Panels"], desc = L["Hide Panels desc"],
                hidden = cdmOff,
                get = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    return CA ~= nil and CA.PanelsHidden()
                end,
                set = function(_, on)
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    if CA then CA.SetPanelsHidden(on) end
                    W.NotifyChange()
                end,
            },
            hideCdmEssential = W.toggle(addon, "hideCdmEssential", {
                name = L["Hide Essential"], order = 3, width = "double", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmUtility = W.toggle(addon, "hideCdmUtility", {
                name = L["Hide Utility"], order = 4, width = "double", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmTrackedBuff = W.toggle(addon, "hideCdmTrackedBuff", {
                name = L["Hide Tracked Buffs"], order = 5, width = "double", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmTrackedBar = W.toggle(addon, "hideCdmTrackedBar", {
                name = L["Hide Tracked Bars"], order = 6, width = "double", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
        },
    }
    -- Both clients: every "Not displayed" buff into a tracked panel, in a JAC layout of its
    -- own (CdmAdvisor has the rules). A CdmAdvisor record, not a profile setting.
    local hiddenBox = {
        type = "group", inline = true, order = hiddenOrder,
        name = L["CDM Track Hidden"],
        args = {
            cdmHiddenDesc = {
                type = "description", order = 1, fontSize = "small",
                name = L["CDM Track Hidden desc"],
            },
            cdmHiddenStatus = {
                type = "description", order = 2,
                name = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    return CA and CA.TrackHiddenStatus() or ""
                end,
            },
            cdmHiddenTrack = {
                type = "execute", order = 3, width = "double",
                name = L["CDM track hidden"],
                func = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    if CA then CA.ConfirmTrackHidden() end
                    W.NotifyChange()
                end,
                disabled = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    return not (CA and CA.PlanTrackHidden())
                end,
            },
            cdmHiddenUndo = {
                type = "execute", order = 4, width = "normal",
                name = L["CDM undo hidden"], desc = L["CDM undo hidden desc"],
                func = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    if CA then CA.RunUndoTrackHidden() end
                    W.NotifyChange()
                end,
                disabled = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    return not (CA and CA.HasTrackHidden())
                end,
            },
            cdmHiddenMode = {
                type = "select", order = 5, width = "double",
                name = L["CDM hidden mode"], desc = L["CDM hidden mode desc"],
                values = function()
                    return { detect = L["CDM mode detect"], manual = L["CDM mode manual"] }
                end,
                sorting = { "detect", "manual" },
                get = function()
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    return CA and CA.GetMode() or "manual"
                end,
                set = function(_, val)
                    local CA = LibStub("JustAC-CdmAdvisor", true)
                    if CA then CA.SetMode(val) end
                end,
            },
        },
    }
    return cdmBox, hiddenBox
end

function General.CreateTabArgs(addon)
    -- One flat panel: a start-here intro, the minimap button and Show Advanced Settings, then
    -- Blizzard UI integration (the Cooldown Manager on both clients).
    local forever = IsForever()
    local tab = {
        type = "group",
        name = L["General"],
        order = 1,
        args = {
                    -- Installed version, read from the TOC so it never goes stale. Bug
                    -- reports ask for it; Blizzard pages keep it small and grey.
                    version = {
                        type = "description",
                        name = function()
                            local ok, v = pcall(C_AddOns.GetAddOnMetadata, "JustAC", "Version")
                            if not ok or type(v) ~= "string" or v == "" then return "" end
                            return "|cff808080" .. L["Version %s"]:format(v) .. "|r"
                        end,
                        order = 0.1,
                        fontSize = "small",
                    },
                    -- Why no queue shows, above everything (Defensives Off Note pattern).
                    -- RAW entry: close over addon, never index info.
                    queueOffNote = {
                        type = "description",
                        name = function()
                            local text = queueOffReasons(addon)
                            if not text then return "" end
                            return "|cffff6600" .. text .. "|r"
                        end,
                        order = 0.5,
                        fontSize = "medium",
                        hidden = function() return queueOffReasons(addon) == nil end,
                    },
                    versionGap = { type = "description", name = " ", order = 0.2, fontSize = "small" },
                    info = {
                        type = "description",
                        -- Start here: what JustAC shows and where to place it. The Forever
                        -- text also points at Play Style on the DPS Queue tab.
                        name = introText(forever and L["General Tab Forever desc"] or L["General Tab desc"]),
                        order = 1,
                        fontSize = "medium",
                        -- Its "the queue is on" line would contradict the off-note above.
                        hidden = function() return queueOffReasons(addon) ~= nil end,
                    },
                    infoGap = {
                        type = "description", name = " ", order = 1.1, fontSize = "small",
                        hidden = function() return queueOffReasons(addon) ~= nil end,
                    },
                    -- The one setting that must stay reachable when everything else is
                    -- hidden: the panel menu goes away under lock, so the minimap button is
                    -- the fallback way in, and hiding it is a deliberate choice, not a default.
                    showMinimap = {
                        type = "toggle",
                        name = L["Show Minimap Button"],
                        desc = L["Show Minimap Button desc"],
                        order = 1.5,
                        width = "double",
                        get = function()
                            local m = addon.db.profile.minimap
                            return not (m and m.hide)
                        end,
                        set = function(_, val)
                            local p = addon.db.profile
                            p.minimap = p.minimap or {}
                            p.minimap.hide = not val
                            local DBIcon = LibStub("LibDBIcon-1.0", true)
                            if DBIcon then
                                if val then DBIcon:Show("JustAssistedCombat") else DBIcon:Hide("JustAssistedCombat") end
                            end
                        end,
                    },
                    -- Basic/advanced switch (Options.ApplyTiers). Saved for the whole account,
                    -- not the profile, so a profile copy or reset never flips the panel's look.
                    showAdvanced = {
                        type = "toggle",
                        name = L["Show Advanced Settings"],
                        desc = L["Show Advanced Settings desc"],
                        order = 1.6,
                        width = "double",   -- "normal" cuts the label (enUS too)
                        get = function() return addon.db.global.showAdvanced == true end,
                        set = function(_, val)
                            addon.db.global.showAdvanced = val or nil
                            W.NotifyChange()
                        end,
                    },
                    -- BLIZZARD UI (19.3-19.6): the Cooldown Manager box first (19.5), on WoW
                    -- Forever Track Your Rotation's Buffs (19.52, Options/Forever.lua), then the
                    -- game's own on-bar suggestion highlight (19.55, hidden on Forever by
                    -- Core.lua FOREVER_UNUSED) and the hidden-buff box (19.6). GAME-WIDE client
                    -- settings, not JustAC display state; the boxes are mounted below.
                    blizzardUIHeader = {
                        type = "header",
                        name = L["Blizzard UI"],
                        order = 19.3,
                    },
                    -- CVar-backed, not a profile field - stays raw.
                    disableBlizzardHighlight = {
                        type = "toggle",
                        name = L["Disable Blizzard Highlight"],
                        desc = L["Disable Blizzard Highlight desc"],
                        order = 19.55,
                        width = "full",
                        get = function() return not GetCVarBool("assistedCombatHighlight") end,
                        set = function(_, val)
                            SetCVar("assistedCombatHighlight", val and 0 or 1)
                        end,
                        disabled = function() return fullyDisabled(addon) end,
                    },
        },
    }
    tab.args.cdmGroup, tab.args.cdmHiddenGroup = General.CreateCdmBoxes(addon, 19.5, 19.6,
        forever and L["Enable Cooldown Manager Forever desc"] or L["Enable Cooldown Manager desc"])
    local Forever = LibStub("JustAC-OptionsForever", true)   -- per call: loads after this file
    if forever and Forever and Forever.CreateTrackGroup then
        tab.args.cdmTrackGroup = Forever.CreateTrackGroup(addon, 19.52)
    end

    tab.args.resetHeader, tab.args.resetDefaults =
        W.resetButton(990, L["Reset Page desc"]:format(L["General"]), function()
            local p = addon.db.profile
            -- The page's own profile setting is the minimap button: the Blizzard UI rows are
            -- game settings (CVars, the Cooldown Manager layout), never reset from here, and
            -- Show Advanced Settings is account-wide.
            p.minimap = p.minimap or {}
            p.minimap.hide = false
            local DBIcon = LibStub("LibDBIcon-1.0", true)
            if DBIcon then DBIcon:Show("JustAssistedCombat") end
            W.NotifyChange()
        end)
    return tab
end
