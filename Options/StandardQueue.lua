-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/StandardQueue - Standard Queue panel settings (layout, offensive/defensive display, appearance sections)
local StandardQueue = LibStub:NewLibrary("JustAC-OptionsStandardQueue", 4)
if not StandardQueue then return end

local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

-- Shared disabled helper: standard panel not active
local function panelDisabled(addon)
    return LibStub("JustAC-Options", true).IsStandardQueueDisabled(addon)
end

-- The Defensive Display section is always accessible when defensives are detached
-- (detached defensives are independent of displayMode).
local function defensiveDisabled(addon)
    local profile = addon.db.profile
    if profile.defensives and profile.defensives.detached then
        return false
    end
    return panelDisabled(addon)
end

-- Frame Opacity, Tooltips and Panel Interaction also act on a detached defensive
-- frame, which stays on screen with the Main Queue off.
local function appearanceDisabled(addon)
    local def = addon.db.profile.defensives
    return panelDisabled(addon) and not (def and def.detached and def.enabled)
end

-- Layout controls (size/spacing/orientation) lock while anchored to the target
-- frame in combat - protected frames can't be resized mid-fight.
local function layoutDisabled(addon)
    if panelDisabled(addon) then return true end
    return InCombatLockdown() and (addon.db.profile.targetFrameAnchor or "DISABLED") ~= "DISABLED"
end

-- The target health bar is inert while the queue is docked to the target frame:
-- that frame carries the same readout right beside us, so UIHealthBar skips
-- building ours. Grey the toggle to match instead of leaving a control that
-- silently does nothing.
local function targetBarDisabled(addon)
    return defensiveDisabled(addon) or addon.targetframe_anchored == true
end

-- Defensive sub-options gate on the panel being active AND defensives enabled.
local function defEnabledDisabled(addon)
    return defensiveDisabled(addon) or not addon.db.profile.defensives.enabled
end

-- Key→label maps for the state-dependent dropdowns below. Locale strings are
-- static and loaded before this file. Growth values name the direction the row
-- grows; ANCHOR_LABELS keep Left/Right as sides.
local ORIENTATION_LABELS = {
    LEFT        = L["Left to Right"],
    RIGHT       = L["Right to Left"],
    UP          = L["Bottom to Top"],
    DOWN        = L["Top to Bottom"],
    UP_LEFT     = L["Bottom to Top, Sidebar Left"],
    UP_RIGHT    = L["Bottom to Top, Sidebar Right"],
    DOWN_LEFT   = L["Top to Bottom, Sidebar Left"],
    DOWN_RIGHT  = L["Top to Bottom, Sidebar Right"],
    LEFT_ABOVE  = L["Left to Right, Sidebar Above"],
    LEFT_BELOW  = L["Left to Right, Sidebar Below"],
    RIGHT_ABOVE = L["Right to Left, Sidebar Above"],
    RIGHT_BELOW = L["Right to Left, Sidebar Below"],
}
local ANCHOR_LABELS = {
    DISABLED = L["Attach Screen"],
    AUTO     = L["Auto"],
    LEFT     = L["Left"],
    RIGHT    = L["Right"],
    TOP      = L["Top"],
    BOTTOM   = L["Bottom"],
}

-- Valid queueOrientation keys for the current detached/anchor state; shared by
-- the dropdown's values() and sorting().
local function orientationKeys(addon)
    local detached = addon.db.profile.defensives and addon.db.profile.defensives.detached
    if detached then
        return { "LEFT", "RIGHT", "UP", "DOWN" }
    end
    local anchor = addon.db.profile.targetFrameAnchor or "DISABLED"
    if anchor == "LEFT" then
        return { "UP_LEFT", "DOWN_LEFT" }
    elseif anchor == "RIGHT" then
        return { "UP_RIGHT", "DOWN_RIGHT" }
    elseif anchor == "TOP" or anchor == "AUTO" then
        return { "LEFT_ABOVE", "RIGHT_ABOVE" }
    elseif anchor == "BOTTOM" then
        return { "LEFT_BELOW", "RIGHT_BELOW" }
    end
    return { "LEFT_ABOVE", "LEFT_BELOW", "RIGHT_ABOVE", "RIGHT_BELOW", "UP_LEFT", "UP_RIGHT", "DOWN_LEFT", "DOWN_RIGHT" }
end

-- Valid targetFrameAnchor keys: the side the target frame's buffs occupy is
-- unavailable; both vertical sides are offered when the frame is not yet loaded.
local function anchorKeys()
    local keys = { "DISABLED", "AUTO" }
    local buffsOnTop = TargetFrame and TargetFrame.buffsOnTop
    if buffsOnTop == true then
        keys[#keys + 1] = "BOTTOM"
    elseif buffsOnTop == false then
        keys[#keys + 1] = "TOP"
    else
        keys[#keys + 1] = "TOP"
        keys[#keys + 1] = "BOTTOM"
    end
    keys[#keys + 1] = "LEFT"
    keys[#keys + 1] = "RIGHT"
    return keys
end

local function valuesFromKeys(keys, labels)
    local vals = {}
    for _, k in ipairs(keys) do vals[k] = labels[k] end
    return vals
end

function StandardQueue.CreateTabArgs(addon)
    -- Click-through mode nullifies hover/click features; shared by the Tooltips
    -- and Click to Cast gates below.
    local function clickthrough()
        return (addon.db.profile.panelInteraction or "unlocked") == "clickthrough"
    end
    -- One flat panel (a sub-tab of the Display tab): the former sub-tabs are
    -- inline sections, so their controls keep local orders and arg keys.
    local tab = {
        type = "group",
        name = L["Standard Queue"],
        order = 1,
        args = {
            -- ── SECTION 1: LAYOUT / VISIBILITY / APPEARANCE ─────────────────
            layout = {
                type = "group",
                inline = true,
                name = "",
                order = 1,
                args = {
                    -- Deliberately NOT gated on panelDisabled: this is the way back on.
                    enableStandard = {
                        type = "toggle",
                        name = L["Enable Standard Queue"],
                        desc = L["Enable Standard Queue desc"],
                        order = 0.1,
                        width = "full",
                        get = function() return W.SurfaceEnabled(addon, "queue") end,
                        set = function(_, v) W.SetSurfaceEnabled(addon, "queue", v) end,
                    },
                    -- VISIBILITY (1-9)
                    visibilityHeader = {
                        type = "header",
                        name = L["Visibility"],
                        order = 1,
                    },
                    -- Legacy keys (hideQueueOutOfCombat/requireHostileTarget) are migrated
                    -- to queueVisibility once at load by MigrateQueueVisibility.
                    queueVisibility = W.select(addon, "queueVisibility", {
                        -- Scope note appended, not merged, so translated tooltips stay intact.
                        name = L["Queue Visibility"], desc = L["Queue Visibility desc"] .. "\n\n" .. L["Panel Hide Note"],
                        order = 2, width = "double", default = "always",
                        values = W.QUEUE_VISIBILITY_VALUES,
                        sorting = W.QUEUE_VISIBILITY_SORTING,
                        onSet = function() addon:ForceUpdate() end,
                        disabled = panelDisabled,
                    }),
                    showIn = W.showIn(addon, "hideIn", {
                        order = 2.5, desc = L["Show In desc"],
                        onSet = function() addon:ForceUpdate() end,
                        disabled = panelDisabled,
                    }),
                    hideQueueWhenMounted = W.toggle(addon, "hideQueueWhenMounted", {
                        name = L["Hide When Mounted"], desc = L["Hide When Mounted desc"] .. "\n\n" .. L["Panel Hide Note"],
                        order = 3, width = "full",
                        onSet = function() addon:ForceUpdate() end,
                        disabled = panelDisabled,
                    }),
                    -- ICON LAYOUT (10-19)
                    iconLayoutHeader = {
                        type = "header",
                        name = L["Icon Layout"],
                        order = 10,
                    },
                    iconSize = W.range(addon, "iconSize", {
                        name = L["Icon Size"], desc = L["Icon Size desc"],
                        min = 20, max = 64, step = 2, order = 13, width = "normal", default = 42,
                        onSet = function() addon:UpdateFrameSize() end,
                        disabled = layoutDisabled,
                    }),
                    iconSpacing = W.range(addon, "iconSpacing", {
                        name = L["Spacing"], desc = L["Spacing desc"],
                        min = 0, max = 10, step = 1, order = 14, width = "normal", default = 1,
                        onSet = function() addon:UpdateFrameSize() end,
                        disabled = layoutDisabled,
                    }),
                    queueOrientation = {
                        type = "select",
                        name = L["Queue Orientation"],
                        desc = function()
                            local detached = addon.db.profile.defensives and addon.db.profile.defensives.detached
                            return detached and L["Queue Orientation detached desc"] or L["Queue Orientation desc"]
                        end,
                        order = 12,
                        -- Double: the layout answers differ only at the end ("...Sidebar
                        -- Above" / "...Sidebar Below"), which a normal box cuts off.
                        width = "double",
                        values = function()
                            return valuesFromKeys(orientationKeys(addon), ORIENTATION_LABELS)
                        end,
                        sorting = function()
                            return orientationKeys(addon)
                        end,
                        get = function()
                            local detached = addon.db.profile.defensives and addon.db.profile.defensives.detached
                            if detached then
                                return addon.db.profile.queueOrientation or "LEFT"
                            end
                            local o = addon.db.profile.queueOrientation or "LEFT"
                            local s = addon.db.profile.defensives and addon.db.profile.defensives.position or "SIDE1"
                            if s == "LEADING" then s = "SIDE1" end
                            if o == "LEFT" or o == "RIGHT" then
                                return o .. (s == "SIDE1" and "_ABOVE" or "_BELOW")
                            else
                                return o .. (s == "SIDE1" and "_RIGHT" or "_LEFT")
                            end
                        end,
                        set = function(_, val)
                            local detached = addon.db.profile.defensives and addon.db.profile.defensives.detached
                            if detached then
                                addon.db.profile.queueOrientation = val
                            else
                                local orientation, side = val:match("^(%u+)_(%u+)$")
                                if not orientation then return end
                                addon.db.profile.queueOrientation = orientation
                                if orientation == "LEFT" or orientation == "RIGHT" then
                                    addon.db.profile.defensives.position = (side == "ABOVE") and "SIDE1" or "SIDE2"
                                else
                                    addon.db.profile.defensives.position = (side == "RIGHT") and "SIDE1" or "SIDE2"
                                end
                            end
                            addon:UpdateFrameSize()
                        end,
                        disabled = function()
                            if panelDisabled(addon) then return true end
                            return InCombatLockdown() and (addon.db.profile.targetFrameAnchor or "DISABLED") ~= "DISABLED"
                        end,
                    },
                    -- The primary placement question, so it leads Icon Layout and comes
                    -- before Queue Layout (whose choices it constrains).
                    targetFrameAnchor = {
                        type = "select",
                        name = L["Target Frame Anchor"],
                        desc = function()
                            if addon.HasTargetFrameAnchor and not addon:HasTargetFrameAnchor() then
                                return L["Target Frame Replaced"]
                            end
                            return L["Target Frame Anchor desc"]
                        end,
                        order = 11,
                        width = "normal",
                        values = function()
                            return valuesFromKeys(anchorKeys(), ANCHOR_LABELS)
                        end,
                        sorting = anchorKeys,
                        get = function() return addon.db.profile.targetFrameAnchor or "DISABLED" end,
                        set = function(_, val)
                            addon.db.profile.targetFrameAnchor = val
                            if val ~= "DISABLED" then
                                local detached = addon.db.profile.defensives and addon.db.profile.defensives.detached
                                local o = addon.db.profile.queueOrientation or "LEFT"
                                local isH = (o == "LEFT" or o == "RIGHT")
                                if val == "LEFT" then
                                    if isH then addon.db.profile.queueOrientation = "UP" end
                                    if not detached then addon.db.profile.defensives.position = "SIDE2" end
                                elseif val == "RIGHT" then
                                    if isH then addon.db.profile.queueOrientation = "UP" end
                                    if not detached then addon.db.profile.defensives.position = "SIDE1" end
                                elseif val == "TOP" or val == "AUTO" then
                                    if not isH then addon.db.profile.queueOrientation = "LEFT" end
                                    if not detached then addon.db.profile.defensives.position = "SIDE1" end
                                elseif val == "BOTTOM" then
                                    if not isH then addon.db.profile.queueOrientation = "LEFT" end
                                    if not detached then addon.db.profile.defensives.position = "SIDE2" end
                                end
                            end
                            -- The control is disabled in combat (see below), so
                            -- this set never runs under InCombatLockdown.
                            addon:UpdateTargetFrameAnchor()
                            addon:UpdateFrameSize()
                        end,
                        disabled = function()
                            if panelDisabled(addon) then return true end
                            if addon.HasTargetFrameAnchor and not addon:HasTargetFrameAnchor() then return true end
                            return InCombatLockdown()
                        end,
                    },
                    -- PANEL (20-29)
                    panelHeader = {
                        type = "header",
                        name = L["Appearance"],
                        order = 20,
                    },
                    frameOpacity = W.range(addon, "frameOpacity", {
                        name = L["Frame Opacity"], desc = L["Frame Opacity desc"],
                        min = 0.1, max = 1.0, step = 0.05, order = 21, width = "normal", default = 1.0,
                        onSet = function() addon:ForceUpdate() end,
                        disabled = appearanceDisabled,
                    }),
                    -- Legacy tooltip keys (showTooltips/tooltipsInCombat) are migrated to
                    -- tooltipMode once at load by MigrateLegacySettings.
                    tooltipMode = W.select(addon, "tooltipMode", {
                        name = L["Tooltips"], desc = L["Tooltips desc"],
                        order = 22, width = "normal", default = "outOfCombat",
                        values = {
                            never       = L["Never"],
                            outOfCombat = L["Out of Combat Only"],
                            always      = L["Always"],
                        },
                        sorting = {"never", "outOfCombat", "always"},
                        -- Tooltips ride OnEnter, which a click-through frame never receives.
                        disabled = function() return appearanceDisabled(addon) or clickthrough() end,
                    }),
                    -- Legacy panelLocked bool is migrated to panelInteraction once at
                    -- load by MigrateLegacySettings.
                    panelInteraction = W.select(addon, "panelInteraction", {
                        name = L["Panel Interaction"], desc = L["Panel Interaction desc"],
                        order = 20.5, width = "normal", default = "unlocked",
                        values = {
                            unlocked     = L["Unlocked"],
                            locked       = L["Locked"],
                            clickthrough = L["Click Through"],
                        },
                        sorting = { "unlocked", "locked", "clickthrough" },
                        disabled = appearanceDisabled,
                        -- Applied directly, not via the render loop (see JustAC:TogglePanelLock).
                        onSet = function(a)
                            local UIR = LibStub("JustAC-UIRenderer", true)
                            if UIR and UIR.ApplyInteractionMode then UIR.ApplyInteractionMode(a, a.db.profile) end
                            a:ForceUpdate()
                        end,
                    }),
                    -- Spells on no action bar the player asked not to be reminded about
                    -- (the icon's right-click menu): bring every reminder back.
                    resetBarReminders = {
                        type = "execute",
                        name = function()
                            local SQ = LibStub("JustAC-SpellQueue", true)
                            local count = SQ and SQ.CountMissingBarIgnored and SQ.CountMissingBarIgnored(addon.db.profile) or 0
                            return string.format(L["Reset Bar Reminders"], count)
                        end,
                        desc = L["Reset Bar Reminders desc"],
                        order = 24, width = "double",
                        disabled = function()
                            local SQ = LibStub("JustAC-SpellQueue", true)
                            return not (SQ and SQ.CountMissingBarIgnored) or SQ.CountMissingBarIgnored(addon.db.profile) == 0
                        end,
                        func = function()
                            local SQ = LibStub("JustAC-SpellQueue", true)
                            if SQ and SQ.ClearMissingBarIgnored then SQ.ClearMissingBarIgnored(addon.db.profile) end
                            addon:ForceUpdate()
                        end,
                    },
                },
            },
            -- ── SECTION 2: DPS ICONS ────────────────────────────────────────
            offensiveDisplay = {
                type = "group",
                inline = true,
                name = L["Offensive Display"],
                order = 2,
                args = {
                    maxIcons = W.range(addon, "maxIcons", {
                        name = L["Max Icons"], desc = L["Max Icons desc"],
                        min = 1, max = 7, step = 1, order = 1, width = "normal", default = 4,
                        onSet = function() addon:UpdateFrameSize() end,
                        disabled = panelDisabled,
                    }),
                    firstIconScale = W.range(addon, "firstIconScale", {
                        name = L["Primary Spell Scale"], desc = L["Primary Spell Scale desc"],
                        min = 0.5, max = 2.0, step = 0.1, order = 2, width = "normal", default = 1.0,
                        onSet = function() addon:UpdateFrameSize() end,
                        disabled = panelDisabled,
                    }),
                    -- (Highlight Mode lives on Display -> Shared Behavior; the main
                    -- queue's glow IS the shared setting.)
                },
            },
            -- ── SECTION 2.5: BARS ───────────────────────────────────────────
            -- Own box: the Main Queue bars do not depend on defensive icons. Gates
            -- unchanged; the player and pet bars ride a detached defensive frame.
            barsDisplay = {
                type = "group",
                inline = true,
                name = L["Bars"],
                order = 2.5,
                args = {
                    showHealthBar = W.toggle(addon, "defensives.showHealthBar", {
                        name = L["Show Player Health Bar"], desc = L["Show Player Health Bar desc"],
                        order = 11, width = "double",
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = defensiveDisabled,
                    }),
                    showPetHealthBar = W.toggle(addon, "defensives.showPetHealthBar", {
                        name = L["Show Pet Health Bar"], desc = L["Show Pet Health Bar desc"],
                        order = 12, width = "double",
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = defensiveDisabled,
                        hidden = W.petClassHidden,
                    }),
                    showTargetHealthBar = W.toggle(addon, "defensives.showTargetHealthBar", {
                        name = L["Show Target Health Bar"],
                        desc = function()
                            if addon.targetframe_anchored then
                                return L["Show Target Health Bar desc"] .. "\n\n|cffffd100"
                                    .. L["Target Health Bar Docked"] .. "|r"
                            end
                            return L["Show Target Health Bar desc"]
                        end,
                        order = 13, width = "double",
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = targetBarDisabled,
                    }),
                    showPowerBar = W.toggle(addon, "defensives.showPowerBar", {
                        name = L["Show Resource Bar"], desc = L["Show Resource Bar desc"],
                        order = 14, width = "double", default = false,
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = defensiveDisabled,
                    }),
                },
            },
            -- ── SECTION 3: DEFENSIVE ICONS ──────────────────────────────────
            defensiveDisplay = {
                type = "group",
                inline = true,
                name = L["Defensive Display"],
                order = 3,
                args = {
                    enabled = {
                        type = "toggle",
                        name = L["Show Defensive Icons"],
                        desc = L["Enable Defensive Suggestions desc"],
                        order = 1,
                        width = "full",
                        get = function() return addon.db.profile.defensives.enabled end,
                        set = function(_, val)
                            local wasEnabled = addon.db.profile.defensives.enabled
                            addon.db.profile.defensives.enabled = val
                            if val and not wasEnabled then
                                addon:InvalidateCaches({spells = true})
                                addon:OnHealthChanged(nil, "player")
                            end
                            addon:UpdateFrameSize()
                            addon:ForceUpdateAll()
                        end,
                        disabled = function() return defensiveDisabled(addon) end,
                    },
                    -- Legacy keys (showOnlyInCombat/alwaysShowDefensive) are migrated to
                    -- defensives.displayMode once at load by MigrateDefensiveDisplayMode.
                    displayMode = W.select(addon, "defensives.displayMode", {
                        name = L["Defensive Display Mode"], desc = L["Defensive Display Mode desc"],
                        order = 2, width = "double", default = "always",
                        values = W.DEFENSIVE_DISPLAY_VALUES,
                        sorting = W.DEFENSIVE_DISPLAY_SORTING,
                        onSet = function() addon:ForceUpdateAll() end,
                        disabled = defEnabledDisabled,
                    }),
                    maxIcons = W.range(addon, "defensives.maxIcons", {
                        name = L["Defensive Max Icons"], desc = L["Defensive Max Icons desc"],
                        min = 1, max = 7, step = 1, order = 3, width = "normal", default = 4,
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = defEnabledDisabled,
                    }),
                    iconScale = W.range(addon, "defensives.iconScale", {
                        name = L["Defensive Icon Scale"], desc = L["Defensive Icon Scale desc"],
                        min = 0.5, max = 2.0, step = 0.1, order = 4, width = "normal", default = 1.0,
                        onSet = function() addon:UpdateFrameSize(); addon:ForceUpdateAll() end,
                        disabled = defEnabledDisabled,
                    }),
                    glowMode = W.select(addon, "defensives.glowMode", {
                        name = L["Highlight Mode"], desc = L["Highlight Mode Shared desc"],
                        order = 5, width = "normal", default = "shared",
                        values = W.GLOW_VALUES_SHARED,
                        sorting = W.GLOW_SORTING_SHARED,
                        onSet = function() addon:ForceUpdateAll() end,
                        disabled = defEnabledDisabled,
                    }),
                    clickToCastOOC = W.toggle(addon, "clickToCastOOC", {
                        name = L["Click to Cast"], desc = L["Click to Cast desc"],
                        order = 6, width = "full", default = true,
                        onSet = function() addon:ForceUpdate() end,
                        -- Acts on the Main Queue's defensive icons only, so it sits in their
                        -- box; the click layer is explicitly skipped on click-through frames.
                        disabled = function()
                            local Options = LibStub("JustAC-Options", true)
                            local canShow = Options and Options.MainDefensivesCanShow
                                and Options.MainDefensivesCanShow(addon)
                            return not canShow or clickthrough()
                        end,
                    }),
                    -- (Hold Emergency Heals moved to Defensives -> Defensive Queue: it is queue
                    -- CONTENT behaviour and applies to the nameplate overlay too, so it did not
                    -- belong on a standard-queue display panel.)
                    -- INDEPENDENT FRAME (20-29) - detach defensives to their own draggable
                    -- frame. The toggle carries the name; no header.
                    defensiveDetached = W.toggle(addon, "defensives.detached", {
                        name = L["Independent Positioning"], desc = L["Independent Positioning desc"],
                        order = 21, width = "full", default = false,
                        onSet = function() addon:UpdateFrameSize() end,
                        notify = true,
                        disabled = function() return defensiveDisabled(addon) end,
                    }),
                    detachedOrientation = W.select(addon, "defensives.detachedOrientation", {
                        name = L["Detached Orientation"], desc = L["Detached Orientation desc"],
                        order = 22, width = "normal", default = "LEFT",
                        values = { LEFT = L["Left to Right"], RIGHT = L["Right to Left"], UP = L["Bottom to Top"], DOWN = L["Top to Bottom"] },
                        sorting = { "LEFT", "RIGHT", "UP", "DOWN" },
                        onSet = function() addon:UpdateFrameSize() end,
                        notify = true,
                        hidden = function()
                            return not (addon.db.profile.defensives and addon.db.profile.defensives.detached)
                        end,
                    }),
                    resetDefensivePosition = {
                        type = "execute",
                        name = L["Reset Defensive Frame Position"],
                        order = 23, width = "double",
                        func = function()
                            local UIFrameFactory = LibStub("JustAC-UIFrameFactory", true)
                            if addon.defensiveFrame then
                                addon.defensiveFrame:ClearAllPoints()
                                addon.defensiveFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 100)
                                if UIFrameFactory and UIFrameFactory.SaveDefensivePosition then
                                    UIFrameFactory.SaveDefensivePosition(addon)
                                end
                            end
                        end,
                        hidden = function()
                            return not (addon.db.profile.defensives and addon.db.profile.defensives.detached)
                        end,
                    },
                },
            },

        },
    }
    -- One reset for the whole surface panel (the former per-sub-tab resets merged).
    tab.args.resetHeader, tab.args.resetDefaults =
        W.resetButton(990, L["Reset Page desc"]:format(L["Standard Queue"]), function()
            local p = addon.db.profile
            -- Values come from the real defaults table, never re-typed here: a second
            -- hand-written copy is what let this list drift out of sync with JustAC.lua.
            local D = addon.db.defaults.profile
            p.queueVisibility      = D.queueVisibility
            p.hideQueueWhenMounted  = D.hideQueueWhenMounted
            if p.hideIn then wipe(p.hideIn) end
            -- Clear legacy visibility keys
            p.hideQueueOutOfCombat  = nil
            p.requireHostileTarget  = nil
            p.iconSize            = D.iconSize
            p.iconSpacing         = D.iconSpacing
            p.queueOrientation    = D.queueOrientation
            p.targetFrameAnchor   = D.targetFrameAnchor
            p.frameOpacity        = D.frameOpacity
            p.tooltipMode         = D.tooltipMode
            p.panelInteraction    = D.panelInteraction
            p.clickToCastOOC      = D.clickToCastOOC
            p.maxIcons              = D.maxIcons
            p.firstIconScale        = D.firstIconScale
            -- Clear legacy migration keys
            p.panelLocked      = nil
            p.showTooltips     = nil
            p.tooltipsInCombat = nil
            local def = p.defensives
            local DD = D.defensives
            def.position         = DD.position
            def.enabled          = DD.enabled
            def.displayMode      = DD.displayMode
            def.maxIcons         = DD.maxIcons
            def.iconScale        = DD.iconScale
            def.glowMode         = DD.glowMode
            def.showHealthBar    = DD.showHealthBar
            def.showPetHealthBar = DD.showPetHealthBar
            def.showTargetHealthBar = DD.showTargetHealthBar
            def.showPowerBar     = DD.showPowerBar
            def.detached         = DD.detached
            def.detachedOrientation = DD.detachedOrientation
            -- Fresh table: assigning the defaults one would alias it into the profile.
            def.detachedPosition = { point = DD.detachedPosition.point,
                                     x = DD.detachedPosition.x, y = DD.detachedPosition.y }
            -- Clear legacy migration keys
            def.showOnlyInCombat    = nil
            def.alwaysShowDefensive = nil
            addon:UpdateFrameSize()
            addon:ForceUpdateAll()
            W.NotifyChange()
        end)
    return tab
end
