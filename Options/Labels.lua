-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Labels - Icon label settings (hotkey text, cooldown text, charge count / item qty)
-- Builds inline groups consumed by the Display tab's Shared Behavior panel.

local Labels = LibStub:NewLibrary("JustAC-OptionsLabels", 5)
if not Labels then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local rebuildNPO = W.rebuildNPO

-- Build a single inline group for one label type. Every setting is central
-- (profile.textOverlays) and shared by every surface, the nameplate included.
-- Color and position have no control: labels use the standard colors and the
-- game's own corners (hotkey top right, count bottom right).
local function BuildLabelInlineGroup(addon, key, groupName, order)
    local function getBlock()
        local ov = addon.db.profile.textOverlays
        return ov and ov[key]
    end
    local function onSet()
        addon:UpdateFrameSize()
        rebuildNPO(addon)
    end

    return {
        type = "group",
        inline = true,
        name = groupName,
        order = order,
        args = {
            show = {
                type = "toggle",
                name = L["Show"],
                order = 1,
                width = "full",
                get = function()
                    local b = getBlock()
                    return not b or b.show ~= false
                end,
                set = function(_, val)
                    addon.db.profile.textOverlays[key].show = val
                    onSet()
                end,
            },
            fontScale = {
                type = "range",
                name = L["Font Scale"],
                desc = L["Font Scale desc"],
                min = 0.5, max = 3.0, step = 0.05,
                order = 2,
                width = "normal",
                get = function()
                    local b = getBlock()
                    return (b and b.fontScale) or 1.0
                end,
                set = function(_, val)
                    addon.db.profile.textOverlays[key].fontScale = val
                    onSet()
                end,
            },
            modifierEmphasis = key == "hotkey" and {
                type = "toggle",
                name = L["Modifier Emphasis"],
                desc = L["Modifier Emphasis desc"],
                order = 3,
                width = "full",
                -- Emphasis styles the hotkey label, so it means nothing while labels are hidden.
                disabled = function()
                    local b = getBlock()
                    return b ~= nil and b.show == false
                end,
                get = function()
                    local b = getBlock()
                    return not b or b.modifierEmphasis ~= false
                end,
                set = function(_, val)
                    addon.db.profile.textOverlays.hotkey.modifierEmphasis = val
                    local R = LibStub("JustAC-UIRenderer", true)
                    if R and R.SetHotkeyEmphasisEnabled then R.SetHotkeyEmphasisEnabled(val) end
                end,
            } or nil,
        },
    }
end

--- Inject the label controls into `args` starting at `baseOrder`: an Icon Labels
--- header and the three label groups.
function Labels.AddLabelArgs(addon, args, baseOrder)
    args.labelsHeader = {
        type = "header",
        name = L["Icon Labels"],
        order = baseOrder,
    }
    args.hotkeyGroup   = BuildLabelInlineGroup(addon, "hotkey",   L["Hotkey Text"],   baseOrder + 1)
    args.cooldownGroup = BuildLabelInlineGroup(addon, "cooldown", L["Cooldown Text"], baseOrder + 2)
    args.chargesGroup  = BuildLabelInlineGroup(addon, "charges",  L["Charge Count"],  baseOrder + 3)
end

--- Reset every label setting to defaults; called from the Shared panel's reset.
--- Colors have no control but are still written, so Reset clears an old custom color.
function Labels.ResetToDefaults(addon)
    addon.db.profile.textOverlays = {
        hotkey   = { show=true, fontScale=1.0, color={r=1,g=1,b=1,a=1}, modifierEmphasis=true },
        cooldown = { show=true, fontScale=1.0, color={r=1,g=1,b=1,a=0.5} },
        charges  = { show=true, fontScale=1.0, color={r=1,g=1,b=1,a=1} },
    }
    addon:UpdateFrameSize()
    rebuildNPO(addon)
end
