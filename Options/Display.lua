-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Display - the one tab for everything visual: the two surface
-- panels (Standard Queue / Nameplate Overlay) plus the Shared Behavior panel that both
-- follow (glow policy, icon behavior toggles, ability markers, icon labels and which keybind
-- type the hotkey label names).
local Display = LibStub:NewLibrary("JustAC-OptionsDisplay", 1)
if not Display then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local fullyDisabled = W.fullyDisabled

local function clearScannerCaches()
    local ActionBarScanner = LibStub("JustAC-ActionBarScanner", true)
    if ActionBarScanner and ActionBarScanner.ClearAllCaches then
        ActionBarScanner.ClearAllCaches()
    end
end

-- ── Shared panel: cross-surface display behavior + icon labels ───────────────
local function BuildSharedPanel(addon)
    local Labels = LibStub("JustAC-OptionsLabels", true)

    local panel = {
        type = "group",
        name = L["Shared Behavior"],
        order = 3,
        args = {
            info = {
                type = "description",
                name = L["General description"],
                order = 1,
                fontSize = "medium",
            },
            -- The shared Highlight Mode: every surface follows this unless its own
            -- panel overrides it ("Use Shared Setting" is the per-surface default).
            glowMode = W.select(addon, "glowMode", {
                name = L["Highlight Mode"], desc = L["Shared Highlight Mode desc"],
                order = 11, width = "double", default = "all",
                values = W.GLOW_VALUES,
                sorting = W.GLOW_SORTING,
                onSet = function() addon:ForceUpdateAll() end,
                disabled = fullyDisabled,
            }),
            showFlash = W.toggle(addon, "showFlash", {
                name = L["Show Key Press Flash"], desc = L["Show Key Press Flash desc"],
                order = 12, width = "double", default = true, disabled = fullyDisabled,
            }),
            greyOutWhileCasting = W.toggle(addon, "greyOutWhileCasting", {
                name = L["Casting Feedback"], desc = L["Casting Feedback desc"],
                order = 13, width = "double", default = true, disabled = fullyDisabled,
            }),
            showUsabilityTint = W.toggle(addon, "showUsabilityTint", {
                name = L["Show Usability Tint"], desc = L["Show Usability Tint desc"],
                order = 15, width = "double", default = true, disabled = fullyDisabled,
            }),
            -- ABILITY MARKERS - shared: both cues render on the DPS and defensive queues.
            markMoveCastable = {
                type = "toggle",
                name = L["Mark Move-Castable Spells"], desc = L["Mark Move-Castable Spells desc"],
                order = 18, width = "double",
                -- Raw get/set: no static default, because the default is
                -- per-spec (see UIRenderer.MoveCastDotEnabled).
                get = function()
                    local R = LibStub("JustAC-UIRenderer", true)
                    return (R and R.MoveCastDotEnabled and R.MoveCastDotEnabled(addon.db.profile)) or false
                end,
                set = function(_, val)
                    addon.db.profile.showMoveCastDot = val
                    addon:ForceUpdateAll()
                end,
                disabled = function() return fullyDisabled(addon) end,
            },
            showOffGcdDot = W.toggle(addon, "showOffGcdDot", {
                name = L["Off GCD Dot"],
                desc = L["Off GCD Dot desc"],
                order = 19, width = "double", default = false,
                onSet = function() addon:ForceUpdateAll() end,
                disabled = fullyDisabled,
            }),
            -- Icon Labels (show, font scale and modifier emphasis, shared by every surface)
            -- injected below by Labels.AddLabelArgs at orders 30+. Which keybind the hotkey
            -- label names (keyboard or gamepad, and the gamepad glyphs) leads that section.
            inputPreference = W.select(addon, "inputPreference", {
                name = L["Input Preference"], desc = L["Input Preference desc"],
                order = 30.5, width = "normal", default = "auto",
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
                order = 30.6, width = "normal", default = "xbox",
                values = { generic = L["Generic"], xbox = L["Xbox"], playstation = L["PlayStation"] },
                onSet = function() clearScannerCaches() end,
                -- Applies to both queue and overlay hotkeys; irrelevant on keyboard-only.
                hidden = function() return addon.db.profile.inputPreference == "keyboard" end,
                disabled = fullyDisabled,
            }),
        },
    }

    if Labels and Labels.AddLabelArgs then
        Labels.AddLabelArgs(addon, panel.args, 30)
    end

    panel.args.resetHeader, panel.args.resetDefaults =
        W.resetButton(990, L["Reset Shared desc"], function()
            local p = addon.db.profile
            local D = addon.db.defaults.profile
            p.glowMode             = D.glowMode
            p.showFlash            = D.showFlash
            p.greyOutWhileCasting  = D.greyOutWhileCasting
            p.showUsabilityTint    = D.showUsabilityTint
            p.showMoveCastDot      = nil  -- back to the automatic default
            p.showOffGcdDot        = D.showOffGcdDot
            p.inputPreference      = "auto"
            p.gamepadIconStyle     = "xbox"
            clearScannerCaches()
            local UIRenderer = LibStub("JustAC-UIRenderer", true)
            if UIRenderer and UIRenderer.InvalidateHotkeyCache then UIRenderer.InvalidateHotkeyCache() end
            if Labels and Labels.ResetToDefaults then Labels.ResetToDefaults(addon) end
            addon:ForceUpdateAll()
            W.NotifyChange()
        end)
    return panel
end

function Display.CreateTabArgs(addon)
    local StandardQueue = LibStub("JustAC-OptionsStandardQueue", true)
    local Overlay = LibStub("JustAC-OptionsOverlay", true)

    return {
        type = "group",
        name = L["Display"],
        order = 2,
        childGroups = "tab",
        args = {
            main      = StandardQueue and StandardQueue.CreateTabArgs(addon) or nil,
            nameplate = Overlay and Overlay.CreateTabArgs(addon) or nil,
            shared    = BuildSharedPanel(addon),
        },
    }
end
