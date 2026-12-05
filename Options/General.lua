-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/General - Shared settings that apply to both display surfaces
local General = LibStub:NewLibrary("JustAC-OptionsGeneral", 9)
if not General then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local fullyDisabled = W.fullyDisabled

local rebuildNPO = W.rebuildNPO

--- Push the per-panel cosmetic hides to the tracker. Shared by all four toggles.
local function ApplyCdmVisibility(a)
    local MT = LibStub("JustAC-MaintenanceTracker", true)
    if MT and MT.ApplyViewerVisibility then MT.ApplyViewerVisibility(a.db.profile) end
end

-- The hide toggles follow the same game setting the Cooldown Manager tick reads.
local function cdmOff()
    return not (GetCVarBool and GetCVarBool("cooldownViewerEnabled"))
end

local function clearScannerCaches()
    local ActionBarScanner = LibStub("JustAC-ActionBarScanner", true)
    if ActionBarScanner and ActionBarScanner.ClearAllCaches then
        ActionBarScanner.ClearAllCaches()
    end
end

--- One client check, at build time: the Cooldown Manager boxes show here on Retail and on
--- the WoW Forever tab on Forever. That tab always builds its own copy but is hidden off
--- Forever, so only one copy is ever visible.
local function IsForever()
    local SDB = LibStub("JustAC-SpellDB", true)
    return (SDB and SDB.IsForever and SDB.IsForever()) == true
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
--- Hidden Buff box, as two inline groups. Mounted on General on Retail and on the WoW
--- Forever tab on Forever (Options/Forever.lua), so one builder serves both: every control keeps
--- its saved setting wherever it sits. enableDesc is the switch's tooltip, which differs by
--- client. RAW entries where not W.toggle: buildBase only injects `addon` into hidden/disabled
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
                name = L["Hide Essential"], order = 3, width = "normal", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmUtility = W.toggle(addon, "hideCdmUtility", {
                name = L["Hide Utility"], order = 4, width = "normal", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmTrackedBuff = W.toggle(addon, "hideCdmTrackedBuff", {
                name = L["Hide Tracked Buffs"], order = 5, width = "normal", default = false,
                onSet = ApplyCdmVisibility,
                hidden = cdmOff,
            }),
            hideCdmTrackedBar = W.toggle(addon, "hideCdmTrackedBar", {
                name = L["Hide Tracked Bars"], order = 6, width = "normal", default = false,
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
                type = "execute", order = 3, width = "normal",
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
    -- One flat panel: a start-here intro, then Disruption, input, and (Retail) Blizzard UI
    -- integration.
    local forever = IsForever()
    local tab = {
        type = "group",
        name = L["General"],
        order = 1,
        args = {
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
                    info = {
                        type = "description",
                        -- Start here: what JustAC shows and where to place it. The Forever
                        -- text also points at Play Style on the WoW Forever tab.
                        name = forever and L["General Tab Forever desc"] or L["General Tab desc"],
                        order = 1,
                        fontSize = "medium",
                        -- Its "the queue is on" line would contradict the off-note above.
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
                        width = "normal",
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
                    -- (Display Mode retired: each surface is enabled at the top of its own
                    -- tab - Standard Queue / Overlay Queue - via W.SetSurfaceEnabled, which
                    -- still writes the displayMode enum every gate reads.)
                    -- INTERRUPT (6-9) - own section; not a shared-behavior setting.
                    interruptHeader = {
                        type = "header",
                        name = L["Disruption"],
                        order = 6,
                    },
                    disruptionInfo = {
                        type = "description",
                        name = forever and L["Disruption Forever desc"] or L["Disruption desc"],
                        order = 6.5,
                        fontSize = "small",
                    },
                    interruptMode = W.select(addon, "interruptMode", {
                        name = L["Interrupt Mode"], desc = L["Interrupt Mode desc"],
                        order = 7, width = "double", default = "kickPrefer",
                        values = {
                            disabled   = L["Interrupt Mode Disabled"],
                            kickOnly   = L["Interrupt Mode Kick Only"],
                            kickPrefer = L["Interrupt Mode Kick Prefer"],
                            ccPrefer   = L["Interrupt Mode CC Prefer"],
                        },
                        sorting = { "disabled", "kickOnly", "kickPrefer", "ccPrefer" },
                        -- Recreate overlay to add/remove interrupt icon
                        onSet = function() addon:UpdateFrameSize(); rebuildNPO(addon) end,
                        disabled = fullyDisabled,
                    }),
                    includeFears = W.toggle(addon, "includeFears", {
                        name = L["Include Fears"], desc = L["Include Fears desc"],
                        order = 7.5, width = "double", default = false,
                        disabled = function()
                            local m = addon.db.profile.interruptMode or "kickPrefer"
                            -- Only relevant when CC can be suggested (kickPrefer / ccPrefer).
                            return fullyDisabled(addon) or m == "disabled" or m == "kickOnly"
                        end,
                    }),
                    -- DISRUPTION MEMBER 2: enrage cleanse. Ordered AFTER the interrupt member and
                    -- its alert sound, so the panel reads one member at a time rather than
                    -- interleaving a second feature into the interrupt's own settings.
                    showSootheCue = W.toggle(addon, "showSootheCue", {
                        name = L["Show Soothe Cue"],
                        desc = W.spellDesc("Show Soothe Cue desc", 2908),  -- Soothe
                        order = 8.5, width = "double", default = true,
                        -- Deliberately NOT disabled when the interrupt reminder is off: the two
                        -- share an icon but are independent choices, and the slot is now built
                        -- for either one. Recreate the frames, since this decides whether that
                        -- slot exists at all.
                        onSet = function() addon:UpdateFrameSize(); rebuildNPO(addon) end,
                        disabled = fullyDisabled,
                    }),
                    -- DISRUPTION MEMBER 3: dangerous-cast warning. Watches enemy casts like
                    -- the interrupt member, so it lives with the Disruption family.
                    showImportantCastCue = W.toggle(addon, "showImportantCastCue", {
                        name = L["Show Important Cast Warning"], desc = L["Show Important Cast Warning desc"],
                        order = 9.5, width = "double", default = false,
                        -- Drawn above the Main Queue's panel only.
                        disabled = function() return not W.SurfaceEnabled(addon, "queue") end,
                    }),
                    interruptAlertSound = W.select(addon, "interruptAlertSound", {
                        name = L["Interrupt Alert"], desc = L["Interrupt Alert Sound desc"],
                        order = 8, width = "double", default = "None",
                        -- Degrades to a plain dropdown on a partial install (W.soundControl).
                        dialogControl = W.soundControl(),
                        values = W.soundValues,
                        -- The sound only plays on the interrupt icon's show transition,
                        -- which never happens with the interrupt reminder off.
                        disabled = function()
                            return fullyDisabled(addon)
                                or (addon.db.profile.interruptMode or "kickPrefer") == "disabled"
                        end,
                    }),
                    -- No separate Test button: the sound picker's own speaker icons play
                    -- through the identical path the real alert uses (LSM fetch +
                    -- PlaySoundFile on the Master channel), so the preview IS the test.
                    -- DISRUPTION: the Threat Button (on by default on Forever). Presses the player did not ask the
                    -- damage queue for, drawn in the Disruption slot (an interrupt takes it
                    -- first). Saved under defensives.threatCues, but it has no defensive gate.
                    -- The threat spells come from Forever's spell data, so Forever only.
                    threatCues = W.toggle(addon, "defensives.threatCues", {
                        name = L["Threat Cues"], desc = L["Threat Cues desc"],
                        order = 8.2, width = "double", default = forever,
                        onSet = function() addon:UpdateFrameSize() end,
                        hidden = not forever,
                        -- Drawn on the Main Queue's frame only, like the dangerous-cast warning.
                        disabled = function() return not W.SurfaceEnabled(addon, "queue") end,
                    }),
                    -- INPUT (15-19)
                    inputHeader = {
                        type = "header",
                        name = L["Input"],
                        order = 15,
                    },
                    inputPreference = W.select(addon, "inputPreference", {
                        name = L["Input Preference"], desc = L["Input Preference desc"],
                        order = 18, width = "normal", default = "auto",
                        values = { auto = L["Auto-Detect"], keyboard = L["Keyboard"], gamepad = L["Gamepad"] },
                        sorting = { "auto", "keyboard", "gamepad" },
                        onSet = function()
                            clearScannerCaches()
                            local UIRenderer = LibStub("JustAC-UIRenderer", true)
                            if UIRenderer and UIRenderer.InvalidateHotkeyCache then
                                UIRenderer.InvalidateHotkeyCache()
                            end
                        end,
                        disabled = fullyDisabled,
                    }),
                    gamepadIconStyle = W.select(addon, "gamepadIconStyle", {
                        name = L["Gamepad Icon Style"], desc = L["Gamepad Icon Style desc"],
                        order = 19, width = "normal", default = "xbox",
                        values = { generic = L["Generic"], xbox = L["Xbox"], playstation = L["PlayStation"] },
                        onSet = function() clearScannerCaches() end,
                        -- Applies to both queue and overlay hotkeys; irrelevant on keyboard-only.
                        hidden = function() return addon.db.profile.inputPreference == "keyboard" end,
                        disabled = fullyDisabled,
                    }),
                    -- BLIZZARD UI (19.3-19.6): the game's own on-bar suggestion highlight
                    -- and, on Retail, the two Cooldown Manager boxes (General.CreateCdmBoxes,
                    -- mounted below). GAME-WIDE client settings, not JustAC display state.
                    -- On WoW Forever the highlight is hidden (Core.lua FOREVER_UNUSED) and
                    -- the boxes sit on the WoW Forever tab, so the header has nothing under it.
                    blizzardUIHeader = {
                        type = "header",
                        name = L["Blizzard UI"],
                        order = 19.3,
                        hidden = forever,
                    },
                    -- CVar-backed, not a profile field - stays raw.
                    disableBlizzardHighlight = {
                        type = "toggle",
                        name = L["Disable Blizzard Highlight"],
                        desc = L["Disable Blizzard Highlight desc"],
                        order = 19.4,
                        width = "full",
                        get = function() return not GetCVarBool("assistedCombatHighlight") end,
                        set = function(_, val)
                            SetCVar("assistedCombatHighlight", val and 0 or 1)
                        end,
                        disabled = function() return fullyDisabled(addon) end,
                    },
        },
    }
    if not forever then
        tab.args.cdmGroup, tab.args.cdmHiddenGroup =
            General.CreateCdmBoxes(addon, 19.5, 19.6, L["Enable Cooldown Manager desc"])
    end

    tab.args.resetHeader, tab.args.resetDefaults =
        W.resetButton(990, L["Reset Page desc"]:format(L["General"]), function()
            local p = addon.db.profile
            -- displayMode deliberately untouched: the surface enables live on the
            -- Display tab now, and a General reset must not turn a surface on/off.
            p.interruptMode       = "kickPrefer"
            p.showSootheCue       = true
            p.showImportantCastCue = false
            p.includeFears        = false
            p.gamepadIconStyle    = "xbox"
            p.inputPreference     = "auto"
            p.interruptAlertSound = "None"
            -- The Threat Button sits on this page: on on Forever, off (and hidden) on Retail.
            local SpellDB = LibStub("JustAC-SpellDB", true)
            p.defensives.threatCues = SpellDB and SpellDB.IsForever and SpellDB.IsForever() or false
            p.minimap = p.minimap or {}
            p.minimap.hide = false
            local DBIcon = LibStub("LibDBIcon-1.0", true)
            if DBIcon then DBIcon:Show("JustAssistedCombat") end
            addon:UpdateFrameSize()
            rebuildNPO(addon)  -- interruptMode decides whether the overlay's kick icon exists
            addon:ForceUpdateAll()
            W.NotifyChange()
        end)
    return tab
end
