-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Disruption - the Disruption tab: what the Disruption slot offers. A peer of
-- the DPS and Defensive Queue tabs (each decides what goes in its own slot), not a Display
-- setting. Members: the Threat Button (WoW Forever), the interrupt reminder and its fine tuning,
-- the enrage cleanse, and the dangerous-cast warning that watches the same enemy casts.
local Disruption = LibStub:NewLibrary("JustAC-OptionsDisruption", 1)
if not Disruption then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

local fullyDisabled = W.fullyDisabled
local rebuildNPO = W.rebuildNPO

local function IsForever()
    local SDB = LibStub("JustAC-SpellDB", true)
    return (SDB and SDB.IsForever and SDB.IsForever()) == true
end

function Disruption.CreateTabArgs(addon)
    local forever = IsForever()
    local tab = {
        type = "group",
        name = L["Disruption"],
        -- After the two queues it sits between on screen, before Overrides (5.5).
        order = 5.2,
        args = {
            info = {
                type = "description",
                name = forever and L["Disruption Forever desc"] or L["Disruption desc"],
                order = 1,
                fontSize = "medium",
            },
            -- The Threat Button (on by default on Forever). Presses the player did not ask the
            -- damage queue for, drawn in the Disruption slot (an interrupt takes it first).
            -- Saved under defensives.threatCues, but it has no defensive gate. The threat
            -- spells come from Forever's spell data, so Forever only.
            threatCues = W.toggle(addon, "defensives.threatCues", {
                name = L["Threat Cues"], desc = L["Threat Cues desc"],
                order = 2, width = "double", default = forever,
                onSet = function() addon:UpdateFrameSize() end,
                hidden = not forever,
                -- Drawn on the Main Queue's frame only, like the dangerous-cast warning.
                disabled = function() return not W.SurfaceEnabled(addon, "queue") end,
            }),
            interruptMode = W.select(addon, "interruptMode", {
                name = L["Interrupt Mode"], desc = L["Interrupt Mode desc"],
                order = 3, width = "double", default = "kickPrefer",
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
                order = 4, width = "double", default = false,
                disabled = function()
                    local m = addon.db.profile.interruptMode or "kickPrefer"
                    -- Only relevant when CC can be suggested (kickPrefer / ccPrefer).
                    return fullyDisabled(addon) or m == "disabled" or m == "kickOnly"
                end,
            }),
            -- No separate Test button: the sound picker's own speaker icons play through the
            -- identical path the real alert uses (LSM fetch + PlaySoundFile on the Master
            -- channel), so the preview IS the test.
            interruptAlertSound = W.select(addon, "interruptAlertSound", {
                name = L["Interrupt Alert"], desc = L["Interrupt Alert Sound desc"],
                order = 5, width = "double", default = "None",
                -- Degrades to a plain dropdown on a partial install (W.soundControl).
                dialogControl = W.soundControl(),
                values = W.soundValues,
                -- The sound only plays on the interrupt icon's show transition, which never
                -- happens with the interrupt reminder off.
                disabled = function()
                    return fullyDisabled(addon)
                        or (addon.db.profile.interruptMode or "kickPrefer") == "disabled"
                end,
            }),
            -- Enrage cleanse: after the interrupt and its sound, so the page reads one member
            -- at a time rather than interleaving a second feature into the interrupt's settings.
            showSootheCue = W.toggle(addon, "showSootheCue", {
                name = L["Show Soothe Cue"],
                desc = W.spellDesc("Show Soothe Cue desc", 2908),  -- Soothe
                order = 6, width = "double", default = true,
                -- Deliberately NOT disabled when the interrupt reminder is off: the two share an
                -- icon but are independent choices, and the slot is built for either one.
                -- Recreate the frames, since this decides whether that slot exists at all.
                onSet = function() addon:UpdateFrameSize(); rebuildNPO(addon) end,
                disabled = fullyDisabled,
            }),
            -- Dangerous-cast warning: watches enemy casts like the interrupt member.
            showImportantCastCue = W.toggle(addon, "showImportantCastCue", {
                name = L["Show Important Cast Warning"], desc = L["Show Important Cast Warning desc"],
                order = 7, width = "double", default = false,
                -- Drawn above the Main Queue's panel only.
                disabled = function() return not W.SurfaceEnabled(addon, "queue") end,
            }),
        },
    }
    tab.args.resetHeader, tab.args.resetDefaults =
        W.resetButton(990, L["Reset Page desc"]:format(L["Disruption"]), function()
            local p = addon.db.profile
            p.interruptMode        = "kickPrefer"
            p.showSootheCue        = true
            p.showImportantCastCue = false
            p.includeFears         = false
            p.interruptAlertSound  = "None"
            -- On on Forever, off (and hidden) on Retail.
            p.defensives.threatCues = forever
            addon:UpdateFrameSize()
            rebuildNPO(addon)  -- interruptMode decides whether the overlay's kick icon exists
            addon:ForceUpdateAll()
            W.NotifyChange()
        end)
    return tab
end
