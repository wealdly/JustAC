-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: TargetFrameAnchor - Anchor main frame to the target frame: Blizzard's TargetFrame,
-- or a supported unit-frame addon's replacement when that addon has taken it over.
local TFA = LibStub:NewLibrary("JustAC-TargetFrameAnchor", 2)
if not TFA then return end

-- Hot path cache
local GetScreenWidth = GetScreenWidth
local GetScreenHeight = GetScreenHeight
local InCombatLockdown = InCombatLockdown
local UnitExists = UnitExists
local issecretvalue = issecretvalue
local math_max = math.max

-------------------------------------------------------------------------------
-- Screen bounds check
-------------------------------------------------------------------------------

-- Default position, matching the profile defaults in JustAC.lua. framePosition can be
-- absent on a fresh or reset profile, and every restore path below would otherwise index
-- straight through it.
local DEFAULT_POINT, DEFAULT_X, DEFAULT_Y = "CENTER", 0, -150

--- Put the main frame back where the user last left it, if it was docked. Shared by every path
--- that stops docking to the target frame, so they can't drift apart.
local function RestoreSavedPosition(addon, profile)
    if not addon.targetframe_anchored then return end
    local pos = profile.framePosition
    local point = pos and pos.point or DEFAULT_POINT
    addon.targetframe_anchored = false
    addon.mainFrame:ClearAllPoints()
    -- Five-argument form to carry the saved relativePoint, matching how the frame is
    -- anchored at creation - the short form would quietly force relativePoint == point.
    addon.mainFrame:SetPoint(point, UIParent, pos and pos.relativePoint or point,
        pos and pos.x or DEFAULT_X, pos and pos.y or DEFAULT_Y)
end

-- Lightweight bounds check: if the saved position puts the frame entirely
-- off-screen (resolution change, UI scale change, etc.), reset to center.
-- Only touches framePosition in the profile; does NOT fight with target
-- frame anchoring (that runs immediately after).
function TFA.ClampFrameToScreen(addon)
    if not addon.mainFrame then return end
    -- Docked: the frame sits wherever the TargetFrame is, which says nothing about
    -- the SAVED position - measuring it here reset a good saved position to centre
    -- whenever the dock hung past a screen edge (target frame near the border).
    if addon.targetframe_anchored then return end
    local profile = addon:GetProfile()
    if not profile or not profile.framePosition then return end

    local screenW, screenH = GetScreenWidth(), GetScreenHeight()
    if not screenW or screenW == 0 then return end

    -- Measure where the frame actually is rather than reconstructing it from the saved
    -- offset. The saved point is whatever GetPoint() returned after the last drag, which
    -- need not be CENTER - and an offset measured from a corner means something entirely
    -- different from one measured from the middle, so reconstructing it misjudges by up to
    -- half a screen. That cuts both ways: dragging a perfectly visible frame back to the
    -- centre, or leaving a genuinely lost one out of reach. The frame is already positioned
    -- by the time this runs, so just ask it.
    local f = addon.mainFrame
    local left, right, bottom, top = f:GetLeft(), f:GetRight(), f:GetBottom(), f:GetTop()
    if not left or not bottom then return end   -- not laid out yet: nothing to judge

    -- GetLeft() and friends report in the frame's own coordinate space; GetScreenWidth() is
    -- in UIParent's. Normalise before comparing, or a scaled frame is measured against the
    -- wrong ruler.
    local scale = f:GetEffectiveScale() / UIParent:GetEffectiveScale()
    left, right, bottom, top = left * scale, right * scale, bottom * scale, top * scale

    -- Allow partial overlap (at least 20 px of the frame stays reachable on every edge)
    local margin = 20
    if right < margin or left > screenW - margin
       or top < margin or bottom > screenH - margin then
        -- Off-screen: reset to default
        local pos = profile.framePosition
        -- relativePoint with the rest: leaving the old one behind would have the next
        -- restore anchor CENTER-to-something-else and land nowhere near the centre.
        pos.point, pos.relativePoint, pos.x, pos.y = DEFAULT_POINT, DEFAULT_POINT, DEFAULT_X, DEFAULT_Y
        addon.mainFrame:ClearAllPoints()
        addon.mainFrame:SetPoint(DEFAULT_POINT, UIParent, DEFAULT_POINT, DEFAULT_X, DEFAULT_Y)
        addon:DebugPrint("Frame was off-screen - reset to center")
    end
end

-------------------------------------------------------------------------------
-- Standard TargetFrame detection
-------------------------------------------------------------------------------

-- Cached result: nil=unchecked, true=standard frame active, false=replaced
local standardTargetFrameStatus = nil

-- Whitelist check: is the genuine Blizzard TargetFrame active?
-- Returns false if a third-party unit-frame addon replaced it.
-- Cached per session - invalidated on PLAYER_ENTERING_WORLD / reload.
function TFA.IsStandardTargetFrame(addon)
    if standardTargetFrameStatus ~= nil then
        return standardTargetFrameStatus
    end

    local tf = TargetFrame
    if not tf or type(tf) ~= "table" then
        standardTargetFrameStatus = false
        return false
    end

    if type(tf.IsForbidden) == "function" and tf:IsForbidden() then
        standardTargetFrameStatus = false
        return false
    end

    -- Core whitelist signal: UnitFrame_Initialize registers UNIT_NAME_UPDATE.
    -- Every replacement addon calls UnregisterAllEvents(), stripping this event.
    if type(tf.IsEventRegistered) ~= "function" or not tf:IsEventRegistered("UNIT_NAME_UPDATE") then
        standardTargetFrameStatus = false
        if addon and addon.DebugPrint then
            addon:DebugPrint("Target frame anchor unavailable: standard TargetFrame not active (events stripped by another addon)")
        end
        return false
    end

    -- Must be positioned (not orphaned by reparenting to nil/hidden ancestor)
    if type(tf.GetPoint) ~= "function" or not tf:GetPoint() then
        standardTargetFrameStatus = false
        if addon and addon.DebugPrint then
            addon:DebugPrint("Target frame anchor unavailable: TargetFrame has no anchor points")
        end
        return false
    end

    standardTargetFrameStatus = true
    return true
end

function TFA.InvalidateCache()
    standardTargetFrameStatus = nil
end

-------------------------------------------------------------------------------
-- Replacement target frames
-------------------------------------------------------------------------------

-- Unit-frame addons that hide Blizzard's TargetFrame and draw their own, by the global name
-- of their target frame. Checked only when the standard frame is not active, in this order.
local REPLACEMENT_TARGET_FRAMES = {
    "SUFUnittarget",   -- Shadowed Unit Frames (modules/units.lua: "SUFUnit" .. unit)
}

local function UsableFrame(frame)
    if type(frame) ~= "table" or type(frame.GetPoint) ~= "function" then return false end
    if type(frame.IsForbidden) == "function" and frame:IsForbidden() then return false end
    -- Positioned: a frame with no anchor has no place on screen to dock to.
    return frame:GetPoint() ~= nil
end

--- The frame to dock to: Blizzard's TargetFrame while it is the active one, else the first
--- supported replacement that exists and is positioned. Second return: true for Blizzard's.
--- Looked up per call, not cached: a replacement addon builds its frames at its own load.
function TFA.GetAnchorFrame(addon)
    if TFA.IsStandardTargetFrame(addon) then return TargetFrame, true end
    for _, name in ipairs(REPLACEMENT_TARGET_FRAMES) do
        local frame = _G[name]
        if UsableFrame(frame) then return frame, false end
    end
    return nil, false
end

-------------------------------------------------------------------------------
-- Sidebar offset calculation
-------------------------------------------------------------------------------

-- For vertical orientations, defensive icons and health bar extend sideways from
-- the main frame.  When anchored to the target frame, this sidebar can overlap it.
-- Returns the additional offset needed to keep the sidebar clear.
local function GetVerticalSidebarOffset(profile, anchorSide)
    local defProfile = profile.defensives
    if not defProfile or defProfile.enabled == false then return 0 end

    local defPosition = defProfile.position or "SIDE1"
    -- SIDE1 extends RIGHT (vertical), SIDE2 extends LEFT (vertical)
    -- LEFT anchor: conflict if SIDE1 (extends right, toward target frame)
    -- RIGHT anchor: conflict if SIDE2 (extends left, toward target frame)
    local conflicts = (anchorSide == "LEFT" and defPosition == "SIDE1")
                   or (anchorSide == "RIGHT" and defPosition == "SIDE2")
    if not conflicts then return 0 end

    local iconSize     = profile.iconSize or 42
    local defIconScale = defProfile.iconScale or 1.0
    local defIconSize  = iconSize * defIconScale
    local iconSpacing  = profile.iconSpacing or 1
    -- Imported, not re-typed: these must track the bars this reserves space for.
    local UIHealthBar  = LibStub("JustAC-UIHealthBar", true)
    local BAR_SPACING  = (UIHealthBar and UIHealthBar.BAR_SPACING) or 3
    local BAR_HEIGHT   = (UIHealthBar and UIHealthBar.BAR_HEIGHT) or 6
    local effectiveSpacing = math_max(iconSpacing, BAR_SPACING)

    -- Defensive icon column extends: effectiveSpacing + one icon width
    local width = effectiveSpacing + defIconSize
    -- Bars stack beyond the defensive cluster: player, then pet, then the resource
    -- pair (primary + segmented secondary). Static reserve like the rest of this
    -- function - a pet bar only shows with a pet out, but reserving its row keeps
    -- the dock from overlapping the TargetFrame the moment one is summoned.
    if defProfile.showHealthBar then
        width = width + BAR_SPACING + BAR_HEIGHT
        if defProfile.showPetHealthBar then
            width = width + BAR_SPACING + BAR_HEIGHT
        end
    end
    if defProfile.showPowerBar then
        local POWER_BAR_HEIGHT = (UIHealthBar and UIHealthBar.POWER_BAR_HEIGHT) or 5
        width = width + 2 * (BAR_SPACING + POWER_BAR_HEIGHT)
    end
    return width
end

-------------------------------------------------------------------------------
-- Main anchor logic
-------------------------------------------------------------------------------

local function ApplyTargetFrameAnchor(addon)
    -- Guard against taint: TargetFrame is secure; SetPoint against it in combat
    -- can spread taint to the action bar system causing "action blocked" errors
    if InCombatLockdown() then return end
    local profile = addon:GetProfile()
    if not profile then return end

    local anchor = profile.targetFrameAnchor
    if not anchor or anchor == "DISABLED" then
        -- Restore to saved position if we were previously anchored
        RestoreSavedPosition(addon, profile)
        return
    end

    -- The genuine Blizzard TargetFrame, or a supported addon's replacement for it
    local frame, isStandard = TFA.GetAnchorFrame(addon)
    if not frame then
        RestoreSavedPosition(addon, profile)
        return
    end

    -- The whitelist is static per session; visibility is not. An addon can leave the
    -- standard TargetFrame intact (events and all) yet keep it from ever showing -
    -- parked under a hidden parent (shown-but-not-visible) or hidden outright while a
    -- target is up. Docking then pins the queue to an invisible frame's position, so
    -- decline the dock for this pass. Hidden with NO target is just the stock frame
    -- idle between targets - keep the dock so the queue doesn't jump around.
    -- Deliberately per-pass, never latched: the option stays on, and this runs again
    -- on every target change / combat exit / layout pass, so the queue re-docks the
    -- moment the frame is visible again (e.g. the hiding addon is toggled off).
    -- A replacement follows the same rule: its own unit watch hides it with no target.
    local hiddenExternally = frame:IsShown() and not frame:IsVisible()
    if not hiddenExternally and not frame:IsShown() then
        -- UnitExists can be secret in instanced contexts (secrecy is per-context, not
        -- per-combat, and a raw compare on a secret throws). Unreadable means we can't
        -- prove a target is up, and keeping the dock is the established behavior.
        local exists = UnitExists("target")
        hiddenExternally = not (issecretvalue and issecretvalue(exists)) and exists == true
    end
    if hiddenExternally then
        RestoreSavedPosition(addon, profile)
        return
    end

    -- Guard: respect Edit Mode "Buffs on Top" setting.
    -- TOP anchor conflicts when buffs are above the target frame; BOTTOM conflicts when below.
    -- Blizzard's frame only: a replacement places its auras by its own settings, so the side
    -- the player picks is taken as chosen around them.
    local buffsOnTop = TargetFrame.buffsOnTop
    if isStandard and ((buffsOnTop == true and anchor == "TOP") or (buffsOnTop == false and anchor == "BOTTOM")) then
        RestoreSavedPosition(addon, profile)
        return
    end

    local orientation = profile.queueOrientation or "LEFT"
    local isVertical  = (orientation == "UP" or orientation == "DOWN")

    addon.targetframe_anchored = true
    addon.mainFrame:ClearAllPoints()
    if anchor == "TOP" then
        addon.mainFrame:SetPoint("BOTTOM", frame, "TOP", 0, 2)
    elseif anchor == "BOTTOM" then
        addon.mainFrame:SetPoint("TOP", frame, "BOTTOM", 0, -2)
    elseif anchor == "LEFT" then
        local gap = 2
        if isVertical then gap = gap + GetVerticalSidebarOffset(profile, "LEFT") end
        addon.mainFrame:SetPoint("RIGHT", frame, "LEFT", -gap, 0)
    elseif anchor == "RIGHT" then
        local gap = 2
        if isVertical then gap = gap + GetVerticalSidebarOffset(profile, "RIGHT") end
        addon.mainFrame:SetPoint("LEFT", frame, "RIGHT", gap, 0)
    end
end

-- callerRebuildsBar: the caller rebuilds the target health bar itself right after this pass,
-- so a flip is not rebuilt here as well (each rebuild makes new frames).
function TFA.UpdateTargetFrameAnchor(addon, callerRebuildsBar)
    if not addon.mainFrame then return end
    local wasDocked = addon.targetframe_anchored == true
    ApplyTargetFrameAnchor(addon)
    if callerRebuildsBar then return end
    -- The target health bar is built only while undocked, so a pass that flipped the dock
    -- rebuilds it. Here, not per caller: target change and combat exit flip it too.
    if (addon.targetframe_anchored == true) ~= wasDocked then
        local UIHealthBar = LibStub("JustAC-UIHealthBar", true)
        if UIHealthBar and UIHealthBar.UpdateTargetSize then UIHealthBar.UpdateTargetSize(addon) end
    end
end
