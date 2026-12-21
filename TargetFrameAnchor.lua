-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: TargetFrameAnchor - Anchor main frame to the target frame: Blizzard's TargetFrame,
-- or a unit-frame addon's target frame when that addon has taken it over.
local TFA = LibStub:NewLibrary("JustAC-TargetFrameAnchor", 3)
if not TFA then return end

-- Hot path cache
local GetScreenWidth = GetScreenWidth
local GetScreenHeight = GetScreenHeight
local InCombatLockdown = InCombatLockdown
local UnitExists = UnitExists
local UnitWatchRegistered = UnitWatchRegistered
local EnumerateFrames = EnumerateFrames
local issecretvalue = issecretvalue
local math_max = math.max

-------------------------------------------------------------------------------
-- Screen bounds check
-------------------------------------------------------------------------------

-- Default position, matching the profile defaults in JustAC.lua. framePosition can be
-- absent on a fresh or reset profile, and every restore path below would otherwise index
-- straight through it.
local DEFAULT_POINT, DEFAULT_X, DEFAULT_Y = "BOTTOM", 416, 356
-- Automatic docks only to a target frame near where the Modern Edit Mode layout puts it: centre
-- 416 right of the screen's bottom centre and 300 up (bottom-left at +300/+250, 232 x 100).
-- DEFAULT_X/Y above are that frame's top centre plus the dock gap.
local MODERN_X, MODERN_Y, MODERN_NEAR = 416, 300, 150
-- Space between the docked queue and the target frame. A unit-frame addon's frame ends right at
-- its art, so the old 2px read as touching; this keeps a clear gap on Blizzard's frame too.
local DOCK_GAP = 6

--- Put the main frame back where the user last left it, if it was docked. Shared by every path
--- that stops docking to the target frame, so they can't drift apart.
local function RestoreSavedPosition(addon, profile)
    -- Also after Automatic placed it at the Modern spot, or it would stay there after a switch.
    if not addon.targetframe_anchored and not addon.targetframe_autoplaced then return end
    addon.targetframe_autoplaced = false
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
-- off-screen (resolution change, UI scale change, etc.), reset to the default position.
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
        -- restore anchor DEFAULT_POINT to something else and land nowhere near the default.
        pos.point, pos.relativePoint, pos.x, pos.y = DEFAULT_POINT, DEFAULT_POINT, DEFAULT_X, DEFAULT_Y
        addon.mainFrame:ClearAllPoints()
        addon.mainFrame:SetPoint(DEFAULT_POINT, UIParent, DEFAULT_POINT, DEFAULT_X, DEFAULT_Y)
        addon:DebugPrint("Frame was off-screen - reset to default position")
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
    -- A replacement addon that calls UnregisterAllEvents() strips this event; one that
    -- only keeps the frame hidden passes here and is caught by IsKeptHidden.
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

-- The replacement in use: nil = not looked for, false = none found.
local replacementFrame = nil

function TFA.InvalidateCache()
    standardTargetFrameStatus = nil
    replacementFrame = nil
end

-------------------------------------------------------------------------------
-- Replacement target frames
-------------------------------------------------------------------------------

--- A unit-frame addon's target frame, whatever it is called: a placed button for the unit "target"
--- on the game's unit watch, the stock way to show a frame only while its unit exists. An addon
--- that switches its target frame off takes it off the watch.
local function IsWatchedTargetFrame(frame)
    if frame == TargetFrame or frame:IsForbidden() or not UnitWatchRegistered(frame) then return false end
    if not frame:IsObjectType("Button") then return false end
    local unit = frame:GetAttribute("unit")
    if issecretvalue and issecretvalue(unit) then return false end
    return unit == "target" and frame:GetPoint() ~= nil
end

--- Walks every frame, so the answer is kept, a miss included, until the found frame stops
--- qualifying, a new frame goes on the unit watch, or the next loading screen.
local function FindReplacement()
    if not (EnumerateFrames and UnitWatchRegistered) then return nil end
    if replacementFrame and not IsWatchedTargetFrame(replacementFrame) then replacementFrame = nil end
    if replacementFrame == nil then
        replacementFrame = false
        local frame = EnumerateFrames()
        while frame do
            if IsWatchedTargetFrame(frame) then
                replacementFrame = frame
                break
            end
            frame = EnumerateFrames(frame)
        end
    end
    return replacementFrame or nil
end

if hooksecurefunc and RegisterUnitWatch then
    hooksecurefunc("RegisterUnitWatch", function()
        if replacementFrame == false then replacementFrame = nil end
    end)
end

--- Blizzard's TargetFrame kept from showing by another addon that left its events intact: parked
--- under a hidden parent (shown but not visible), or hidden outright while a target is up. Hidden
--- with NO target is just the frame idle between targets.
local function IsKeptHidden(frame)
    if frame:IsShown() then return not frame:IsVisible() end
    -- UnitExists can be secret in instanced contexts (secrecy is per-context, not
    -- per-combat, and a raw compare on a secret throws). Unreadable means we can't
    -- prove a target is up, and keeping the dock is the established behavior.
    local exists = UnitExists("target")
    return not (issecretvalue and issecretvalue(exists)) and exists == true
end

--- The frame to dock to: Blizzard's TargetFrame while it is in use, else a unit-frame addon's.
--- Second return: true for Blizzard's. Third: true when that one is kept hidden and nothing
--- replaces it, so there is nothing to dock to for now.
function TFA.GetAnchorFrame(addon)
    local standard = TFA.IsStandardTargetFrame(addon)
    if standard and not IsKeptHidden(TargetFrame) then return TargetFrame, true, false end
    local replacement = FindReplacement()
    if replacement then return replacement, false, false end
    if standard then return TargetFrame, true, true end
    return nil, false, false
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

--- True when the frame's centre is within MODERN_NEAR of the Modern layout's target frame spot,
--- in UIParent units. Unknown (not laid out, secret, an error) counts as not near.
local function IsNearModernSpot(frame)
    local ok, cx, cy = pcall(frame.GetCenter, frame)
    if not ok or type(cx) ~= "number" or type(cy) ~= "number" then return false end
    local okScale, scale = pcall(frame.GetEffectiveScale, frame)
    local parentScale = UIParent.GetEffectiveScale and UIParent:GetEffectiveScale()
    if not okScale or type(scale) ~= "number" or type(parentScale) ~= "number" then return false end
    -- A frame anchored to something secret, or with a secret scale, returns secret numbers.
    if issecretvalue and (issecretvalue(cx) or issecretvalue(cy) or issecretvalue(scale)
        or issecretvalue(parentScale)) then
        return false
    end
    if parentScale <= 0 then return false end
    local ratio = scale / parentScale
    local dx = cx * ratio - (GetScreenWidth() / 2 + MODERN_X)
    local dy = cy * ratio - MODERN_Y
    return dx * dx + dy * dy <= MODERN_NEAR * MODERN_NEAR
end

-------------------------------------------------------------------------------
-- Main anchor logic
-------------------------------------------------------------------------------
--- Automatic with no frame to dock to: where docking on top would put it over a target frame at
--- the Modern spot, centred on the icons like the dock.
local function PlaceAtModernSpot(addon, half)
    addon.targetframe_anchored = false
    addon.targetframe_autoplaced = true
    addon.mainFrame:ClearAllPoints()
    addon.mainFrame:SetPoint(DEFAULT_POINT, UIParent, DEFAULT_POINT, DEFAULT_X + half, DEFAULT_Y)
end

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

    local orientation = profile.queueOrientation or "LEFT"
    local isVertical  = (orientation == "UP" or orientation == "DOWN")
    -- Center on the icons, not the frame: the frame runs past them by the drag handle's room
    -- (right end, or bottom when vertical), and the handle shows only on hover. Shifting by half
    -- that room lines the icons' middle up with the target frame's.
    local UIFrameFactory = LibStub("JustAC-UIFrameFactory", true)
    local half = (UIFrameFactory and UIFrameFactory.HandleReserve)
        and UIFrameFactory.HandleReserve(profile) / 2 or 0
    -- Automatic (the default) docks on top like Top, but only to a frame near the Modern spot;
    -- otherwise the queue goes where that dock would be, never to the saved position.
    local automatic = anchor == "AUTO"
    if automatic then anchor = "TOP" end
    -- Decided per pass, never latched: this runs again on every target change, combat exit and
    -- layout pass, so the queue docks again the moment a frame is usable. A replacement's own
    -- visibility is not asked: the unit watch shows it a frame AFTER the target change that runs
    -- this pass, so "a target is up and the frame is hidden" is true at every new target.
    local frame, isStandard, hidden = TFA.GetAnchorFrame(addon)
    -- Guard: respect Edit Mode "Buffs on Top" setting.
    -- TOP anchor conflicts when buffs are above the target frame; BOTTOM conflicts when below.
    -- Blizzard's frame only: a replacement places its auras by its own settings, so the side
    -- the player picks is taken as chosen around them.
    local buffsOnTop = frame and isStandard and TargetFrame.buffsOnTop
    if not frame or hidden
        or (isStandard and ((buffsOnTop == true and anchor == "TOP") or (buffsOnTop == false and anchor == "BOTTOM")))
        or (automatic and not IsNearModernSpot(frame)) then
        if automatic then
            PlaceAtModernSpot(addon, isVertical and 0 or half)
        else
            RestoreSavedPosition(addon, profile)
        end
        return
    end
    addon.targetframe_anchored = true
    addon.targetframe_autoplaced = false
    addon.mainFrame:ClearAllPoints()
    if anchor == "TOP" then
        addon.mainFrame:SetPoint("BOTTOM", frame, "TOP", isVertical and 0 or half, DOCK_GAP)
    elseif anchor == "BOTTOM" then
        addon.mainFrame:SetPoint("TOP", frame, "BOTTOM", isVertical and 0 or half, -DOCK_GAP)
    elseif anchor == "LEFT" then
        local gap = DOCK_GAP
        if isVertical then gap = gap + GetVerticalSidebarOffset(profile, "LEFT") end
        addon.mainFrame:SetPoint("RIGHT", frame, "LEFT", -gap, isVertical and -half or 0)
    elseif anchor == "RIGHT" then
        local gap = DOCK_GAP
        if isVertical then gap = gap + GetVerticalSidebarOffset(profile, "RIGHT") end
        addon.mainFrame:SetPoint("LEFT", frame, "RIGHT", gap, isVertical and -half or 0)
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
