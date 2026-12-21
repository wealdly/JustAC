-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: UI Animations Module - Manages glow and flash animations on buttons
local UIAnimations = LibStub:NewLibrary("JustAC-UIAnimations", 20)
if not UIAnimations then return end

local GetTime = GetTime
local UnitChannelInfo = UnitChannelInfo
local UnitCastingDuration = UnitCastingDuration
local UnitChannelDuration = UnitChannelDuration

-- A proc glow is drawn at this multiple of its icon, centred: it reaches (scale - 1) / 2 of an
-- icon past each edge. Layout that puts two glowing icons side by side spaces them by it.
UIAnimations.PROC_GLOW_SCALE = 1.4

-- Flash animation constants
local FLASH_DURATION = 0.2

-- Forward declarations
local StopAssistedGlow
local StopDefensiveGlow
local StopGapCloserGlow
local StopBurstGlow
local StopPrecombatGlow
local StopMaintenanceGlow

-- Create marching ants glow to show active abilities (Blizzard's rotation helper style)
local function CreateMarchingAntsFrame(parent, frameKey)
    local highlightFrame = CreateFrame("FRAME", nil, parent)
    parent[frameKey] = highlightFrame
    highlightFrame:SetPoint("CENTER")
    highlightFrame:SetSize(45, 45)
    highlightFrame:SetFrameLevel(parent:GetFrameLevel() + 4)
    if parent.isOverlayIcon then
        highlightFrame:SetFrameStrata("BACKGROUND")
        -- Overlay icons pack levels 0..4 (see CreateOverlayIcon): glows sit at +3,
        -- above the border (+2) and below flash/hotkey (+4).
        highlightFrame:SetFrameLevel(parent:GetFrameLevel() + 3)
    end
    
    local flipbook = highlightFrame:CreateTexture(nil, "OVERLAY")
    highlightFrame.Flipbook = flipbook
    flipbook:SetAtlas("rotationhelper_ants_flipbook")
    flipbook:SetSize(66, 66)
    flipbook:SetPoint("CENTER")
    
    local animGroup = flipbook:CreateAnimationGroup()
    animGroup:SetLooping("REPEAT")
    flipbook.Anim = animGroup
    
    local flipAnim = animGroup:CreateAnimation("FlipBook")
    flipAnim:SetDuration(1)
    flipAnim:SetOrder(0)
    flipAnim:SetFlipBookRows(6)
    flipAnim:SetFlipBookColumns(5)
    flipAnim:SetFlipBookFrames(30)
    flipAnim:SetFlipBookFrameWidth(0)
    flipAnim:SetFlipBookFrameHeight(0)
    
    return highlightFrame
end

-- Create proc glow using WoW's native animations to match action button style
-- skipHideScript: for a parent that forbids SetScript (an aura-container button). The
-- OnHide below is bookkeeping only - it stops a loop nobody is watching - so a caller that
-- never stops the loop can go without it. See CreateUndrivenProcGlow.
local function CreateProcGlowFrame(parent, frameKey, skipHideScript)
    local procFrame = CreateFrame("FRAME", nil, parent)
    parent[frameKey] = procFrame
    procFrame:SetPoint("CENTER")
    procFrame:SetSize(45 * UIAnimations.PROC_GLOW_SCALE, 45 * UIAnimations.PROC_GLOW_SCALE)
    procFrame:SetFrameLevel(parent:GetFrameLevel() + 5)
    if parent.isOverlayIcon then
        procFrame:SetFrameStrata("BACKGROUND")
        -- Overlay icons pack levels 0..4 (see CreateOverlayIcon): glows sit at +3.
        procFrame:SetFrameLevel(parent:GetFrameLevel() + 3)
    end
    procFrame:Hide()
    
    local procLoop = procFrame:CreateTexture(nil, "OVERLAY")
    procFrame.ProcLoopFlipbook = procLoop
    procLoop:SetAtlas("UI-HUD-ActionBar-Proc-Loop-Flipbook")
    procLoop:SetAllPoints(procFrame)
    procLoop:SetAlpha(1)
    
    local loopGroup = procLoop:CreateAnimationGroup()
    loopGroup:SetLooping("REPEAT")
    procFrame.ProcLoop = loopGroup
    
    local loopAlpha = loopGroup:CreateAnimation("Alpha")
    loopAlpha:SetDuration(0.001)
    loopAlpha:SetOrder(0)
    loopAlpha:SetFromAlpha(1)
    loopAlpha:SetToAlpha(1)
    
    local loopFlip = loopGroup:CreateAnimation("FlipBook")
    loopFlip:SetChildKey("ProcLoopFlipbook")
    loopFlip:SetDuration(1)
    loopFlip:SetOrder(0)
    loopFlip:SetFlipBookRows(6)
    loopFlip:SetFlipBookColumns(5)
    loopFlip:SetFlipBookFrames(30)
    loopFlip:SetFlipBookFrameWidth(0)
    loopFlip:SetFlipBookFrameHeight(0)
    
    if not skipHideScript then
        procFrame:SetScript("OnHide", function()
            if procFrame.ProcLoop:IsPlaying() then
                procFrame.ProcLoop:Stop()
            end
        end)
    end

    loopGroup:Play()
    loopGroup:Stop()
    
    return procFrame
end

-- Display proc glow to highlight instantly available abilities
local function ShowProcGlow(icon, isInCombat)
    if not icon then return end
    
    local procFrame = icon.ProcGlowFrame
    if not procFrame then
        procFrame = CreateProcGlowFrame(icon, "ProcGlowFrame")
    end
    -- The PRIMITIVE owns hasProcGlow (audit 2026-08-10): flag writes scattered
    -- across call sites left it desynced from the frame - a stale true made
    -- ResumeIconGlows resurrect a hidden glow on combat entry, a missing true
    -- (the defensive path never set it) made StopAllGlows skip the hide.
    icon.hasProcGlow = true

    local width = icon.cachedIconSize or icon:GetWidth()
    procFrame:SetScale(width / 45)

    procFrame:SetAlpha(1.0)
    procFrame:Show()
    
    if isInCombat then
        if not procFrame.ProcLoop:IsPlaying() then
            procFrame.ProcLoop:Play()
        end
    else
        -- Show frame but freeze animation out of combat
        if procFrame.ProcLoop:IsPlaying() then
            procFrame.ProcLoop:Pause()
        elseif not procFrame.ProcLoop:IsPaused() then
            procFrame.ProcLoop:Play()
            procFrame.ProcLoop:Pause()
        end
    end
end

-- Hide proc glow
local function HideProcGlow(icon)
    if not icon then return end
    icon.hasProcGlow = false   -- primitive owns the flag; see ShowProcGlow
    if not icon.ProcGlowFrame then return end

    icon.ProcGlowFrame:Hide()
    if icon.ProcGlowFrame.ProcLoop:IsPlaying() then
        icon.ProcGlowFrame.ProcLoop:Stop()
    end
end

-- Shared semantic palette. Native proc gold and assisted-combat blue stay untinted.
--
-- SATURATION: ShowColoredProcGlow desaturates the flipbook to greyscale and then multiplies
-- by these values, so EVERY pixel ends up at the tint's full chroma - which is why fully
-- saturated values read as flat neon rather than as light. A real glow (including Blizzard's
-- own gold one) has a near-white core with the colour showing in the falloff, so these are
-- deliberately pulled toward white: the lowest channel sets how white the core goes, the
-- highest sets the hue. Red is the exception and stays saturated, because lifting its low
-- channels turns it pink and pink does not read as "danger".
-- Do NOT try to fix this with partial SetDesaturation instead: keeping the gold base means
-- cool tints multiply into muddy olive, which is worse for the cyan and blue cues.
-- Soothe is CYAN, not green: it is armed over the SAME slot as the red interrupt glow, so
-- colour is the only thing telling "kick this" from "soothe this". Red vs green is the most
-- common colour-vision deficiency, which is why green was rejected for this cue.
local GLOW_COLORS = {
    DEFENSIVE   = { r = 0.60, g = 1.00, b = 0.60 }, -- green: protection/healing
    MOVEMENT    = { r = 0.40, g = 0.75, b = 1.00 }, -- azure: movement (gap closers)
    -- White: break free of crowd control. It shares the upkeep button with the blue upkeep and
    -- green heal cues, so it takes the one hue left that neither of them nor the soothe cyan is.
    ESCAPE      = { r = 1.00, g = 1.00, b = 1.00 }, -- white: crowd-control escape
    BURST       = { r = 1.00, g = 0.60, b = 0.25 }, -- orange: offensive cooldown window
    EXECUTE     = { r = 1.00, g = 0.45, b = 0.10 }, -- deeper orange: finishing damage
    MAINTENANCE = { r = 0.55, g = 0.78, b = 1.00 }, -- blue: mitigation upkeep
    PREPARATION = { r = 0.80, g = 0.55, b = 1.00 }, -- violet: buff/enchantment preparation
    INTERRUPT   = { r = 1.00, g = 0.25, b = 0.05 }, -- red: stop the enemy cast
    SOOTHE      = { r = 0.55, g = 0.90, b = 1.00 }, -- cyan: cleanse enemy enrage
    THREAT      = { r = 1.00, g = 0.30, b = 0.85 }, -- magenta: aggro (yellow read as the gold proc glow)
}

-- Shared helper: show a desaturated+tinted proc glow on a named frame key.
-- Set alpha on the frame itself; the internal Alpha animation forces the
-- texture alpha to 1 every loop iteration, so texture-level alpha would be
-- overridden.  Frame-level alpha stacks and is not touched by animations.
local function ShowColoredProcGlow(icon, frameKey, r, g, b)
    if not icon then return end
    local procFrame = icon[frameKey]
    if not procFrame then
        procFrame = CreateProcGlowFrame(icon, frameKey)
        procFrame.ProcLoopFlipbook:SetDesaturated(true)
    end
    procFrame.ProcLoopFlipbook:SetVertexColor(r, g, b, 1)
    local width = icon.cachedIconSize or icon:GetWidth()
    procFrame:SetScale(width / 45)
    procFrame:SetAlpha(1.0)
    procFrame:Show()
    if not procFrame.ProcLoop:IsPlaying() then
        procFrame.ProcLoop:Play()
    end
end

-- Shared helper: hide a named proc glow frame.
local function HideColoredProcGlow(icon, frameKey)
    if not icon or not icon[frameKey] then return end
    icon[frameKey]:Hide()
    if icon[frameKey].ProcLoop:IsPlaying() then
        icon[frameKey].ProcLoop:Stop()
    end
end

local function ShowPreparationGlow(icon)
    if not icon then return end
    local color = GLOW_COLORS.PREPARATION
    ShowColoredProcGlow(icon, "PreparationProcGlowFrame", color.r, color.g, color.b)
    icon.hasPreparationGlow = true
end

local function HidePreparationGlow(icon)
    if not icon then return end
    HideColoredProcGlow(icon, "PreparationProcGlowFrame")
    icon.hasPreparationGlow = false
end

-- Each wrapper owns its icon flag (has*Glow), like the native proc glow, so StopAllGlows can
-- trust it and no caller keeps a copy.
local function ShowInterruptProcGlow(icon)
    if not icon then return end
    local color = GLOW_COLORS.INTERRUPT
    ShowColoredProcGlow(icon, "InterruptProcGlowFrame", color.r, color.g, color.b)
    icon.hasInterruptGlow = true
end

local function HideInterruptProcGlow(icon)
    if not icon then return end
    HideColoredProcGlow(icon, "InterruptProcGlowFrame")
    icon.hasInterruptGlow = false
end

-- The Threat button: about to pull aggro, or losing it as a tank; press this.
local function ShowThreatProcGlow(icon)
    local color = GLOW_COLORS.THREAT
    ShowColoredProcGlow(icon, "ThreatProcGlowFrame", color.r, color.g, color.b)
    icon.hasThreatGlow = true
end

local function HideThreatProcGlow(icon)
    if not icon then return end
    HideColoredProcGlow(icon, "ThreatProcGlowFrame")
    icon.hasThreatGlow = false
end

-- The soothe cue's proc glow, for a parent that forbids SetScript AND owns none of the
-- glow's colour: an aura-container button. Two things are different from the wrappers above.
-- It is never driven again - the loop starts here and is left running, because the button's
-- own (secret) visibility decides when it is on screen and there is nothing for an OnHide to
-- clean up. And it is only DESATURATED, never tinted: the caller hands this flipbook to the
-- container, whose dispel-type curve owns VertexColor from that moment on, so a tint here
-- would simply be overwritten. Feed that curve SOOTHE_PROC_COLOR and the two agree.
local function CreateUndrivenProcGlow(parent, frameKey, scale)
    if not parent then return nil end
    local procFrame = parent[frameKey] or CreateProcGlowFrame(parent, frameKey, true)
    procFrame.ProcLoopFlipbook:SetDesaturated(true)
    procFrame:SetScale(scale or 1)
    procFrame:SetAlpha(1)
    procFrame:Show()
    procFrame.ProcLoop:Play()
    return procFrame
end

local function TintMarchingAnts(highlightFrame, r, g, b, desaturate)
    if highlightFrame and highlightFrame.Flipbook then
        -- The rotationhelper_ants_flipbook atlas is predominantly blue/cyan.
        -- To tint it a non-blue colour (e.g. red), desaturate to greyscale first
        -- so SetVertexColor multiplies against neutral luminance rather than blue.
        highlightFrame.Flipbook:SetDesaturated(desaturate and true or false)
        highlightFrame.Flipbook:SetVertexColor(r, g, b, 1)
    end
end

-- ── Consolidated Marching Ants Glow Engine ─────────────────────────────────
-- Every marching-ants glow (assisted, defensive, gap-closer, burst, maintenance, precombat)
-- shares one flipbook animation with different parameters (GLOW_CONFIG below is the
-- source of truth for animation behavior; GLOW_COLORS owns the palette).

-- Per-type configuration tables (avoid allocations on hot path)
local GLOW_CONFIG = {
    ASSISTED = {
        frameKey    = "JustACAssistedGlow",  -- NOT "AssistedCombatHighlightFrame" - Masque auto-detects that key
        color       = { r = 1, g = 1, b = 1 }, -- Native assisted-combat blue
        desaturate  = false,
        scaleMul    = 1.02,
        pauseOOC    = true,                  -- Pause animation out of combat
        flagField   = "hasAssistedGlow",
        pauseField  = "assistedAnimPaused",
        clearsProc  = true,
    },
    DEFENSIVE = {
        frameKey    = "DefensiveHighlightFrame",
        color       = GLOW_COLORS.DEFENSIVE,
        desaturate  = true,
        scaleMul    = 1.0,
        pauseOOC    = true,
        flagField   = "hasDefensiveGlow",
        pauseField  = "defensiveAnimPaused",
        clearsProc  = true,
    },
    GAP_CLOSER = {
        frameKey    = "GapCloserHighlightFrame",
        color       = GLOW_COLORS.MOVEMENT,
        desaturate  = true,
        scaleMul    = 1.0,
        pauseOOC    = false,                 -- Always animate to draw attention
        flagField   = "hasGapCloserGlow",
        pauseField  = nil,                   -- No pause tracking needed
        clearsProc  = false,
    },
    BURST = {
        frameKey    = "BurstHighlightFrame",
        color       = GLOW_COLORS.BURST,
        desaturate  = true,
        scaleMul    = 1.0,
        pauseOOC    = false,                 -- Always animate to draw attention
        flagField   = "hasBurstGlow",
        pauseField  = nil,
        clearsProc  = false,
    },
    MAINTENANCE = {
        frameKey    = "MaintenanceHighlightFrame",
        color       = GLOW_COLORS.MAINTENANCE,
        desaturate  = true,
        scaleMul    = 1.0,
        pauseOOC    = false,                 -- The warning is only ever raised in combat
        flagField   = "hasMaintenanceGlow",
        pauseField  = nil,
        clearsProc  = false,
    },
    PRECOMBAT = {
        frameKey    = "PrecombatHighlightFrame",
        color       = GLOW_COLORS.PREPARATION,
        desaturate  = true,
        scaleMul    = 1.0,
        pauseOOC    = false,                 -- Always animate: these are the OOC call to action
        flagField   = "hasPrecombatGlow",
        pauseField  = nil,
        clearsProc  = false,
    },
}

-- Core start function - all glow types funnel through here
local function StartMarchingAntsGlow(icon, config, isInCombat)
    if not icon then return end

    local frameKey = config.frameKey
    local highlightFrame = icon[frameKey]
    local needsInit = not highlightFrame

    if needsInit then
        highlightFrame = CreateMarchingAntsFrame(icon, frameKey)
    end

    -- Only do setup work if frame was just created or not yet shown
    if needsInit or not highlightFrame:IsShown() then
        local width = icon.cachedIconSize or icon:GetWidth()
        highlightFrame:SetScale((width / 45) * config.scaleMul)
        local color = config.color
        TintMarchingAnts(highlightFrame, color.r, color.g, color.b, config.desaturate)
        if config.scaleMul ~= 1.0 then
            highlightFrame.Flipbook:SetAlpha(1)
        end
        highlightFrame:Show()
    end
    -- Unconditional (audit 2026-08-10): the set lived inside the shown-guard while
    -- StopMarchingAntsGlow clears unconditionally, so an externally-cleared flag on
    -- a still-shown frame could never re-assert - glow visible, flag false, every
    -- flag-gated stop skipping it.
    icon[config.flagField] = true

    -- Animation state management
    local pauseField = config.pauseField
    if config.pauseOOC then
        -- Assisted/Defensive: pause animation out of combat for subtle feedback
        if isInCombat then
            if (pauseField and icon[pauseField]) or not highlightFrame.Flipbook.Anim:IsPlaying() then
                highlightFrame.Flipbook.Anim:Play()
                if pauseField then icon[pauseField] = false end
            end
        elseif pauseField and not icon[pauseField] then
            icon[pauseField] = true
            if not highlightFrame.Flipbook.Anim:IsPlaying() then
                highlightFrame.Flipbook.Anim:Play()
            end
            C_Timer.After(0.05, function()
                if highlightFrame and highlightFrame.Flipbook and highlightFrame.Flipbook.Anim
                    and pauseField and icon[pauseField] then
                    highlightFrame.Flipbook.Anim:Pause()
                end
            end)
        end
    else
        -- pauseOOC=false types (gap-closer, burst, maintenance, precombat): always animate
        if not highlightFrame.Flipbook.Anim:IsPlaying() then
            highlightFrame.Flipbook.Anim:Play()
        end
    end
end

-- Core stop function - all glow types funnel through here
local function StopMarchingAntsGlow(icon, config)
    if not icon then return end

    local frame = icon[config.frameKey]
    if frame then
        frame:Hide()
        if frame.Flipbook and frame.Flipbook.Anim then
            frame.Flipbook.Anim:Stop()
        end
    end

    if config.clearsProc then
        HideProcGlow(icon)   -- clears hasProcGlow itself; the primitive owns that flag
    end

    icon[config.flagField] = false
    if config.pauseField then
        icon[config.pauseField] = false
    end
end

-- ── Public wrappers (preserve existing API) ────────────────────────────────

local function StartAssistedGlow(icon, isInCombat)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.ASSISTED, isInCombat)
end

StopAssistedGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.ASSISTED)
end

local function StartDefensiveGlow(icon, isInCombat)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.DEFENSIVE, isInCombat)
end

StopDefensiveGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.DEFENSIVE)
end

local function StartGapCloserGlow(icon)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.GAP_CLOSER)
end

StopGapCloserGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.GAP_CLOSER)
end

local function StartBurstGlow(icon)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.BURST)
end

StopBurstGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.BURST)
end

local function StartMaintenanceGlow(icon, isInCombat)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.MAINTENANCE, isInCombat)
end

StopMaintenanceGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.MAINTENANCE)
end

local function StartPrecombatGlow(icon, isInCombat)
    StartMarchingAntsGlow(icon, GLOW_CONFIG.PRECOMBAT, isInCombat)
end

StopPrecombatGlow = function(icon)
    StopMarchingAntsGlow(icon, GLOW_CONFIG.PRECOMBAT)
end

local function StartFlash(button)
    if not button.Flash then return end

    -- Token so a queued hide from an earlier flash can't cut a newer one short
    local token = (button.flashToken or 0) + 1
    button.flashToken = token

    button.Flash:SetDrawLayer("OVERLAY", 2)
    button.Flash:SetAlpha(1.0)
    button.Flash:Show()

    C_Timer.After(FLASH_DURATION, function()
        if button.flashToken == token and button.Flash then
            button.Flash:SetAlpha(0)
            button.Flash:Hide()
        end
    end)
end

local function PauseIconGlows(icon)
    if not icon then return end

    -- Assisted glow: freeze at current frame
    if icon.JustACAssistedGlow and icon.JustACAssistedGlow:IsShown() then
        if icon.JustACAssistedGlow.Flipbook.Anim:IsPlaying() then
            icon.JustACAssistedGlow.Flipbook.Anim:Pause()
        end
        icon.assistedAnimPaused = true
    end
    -- Defensive glow: freeze at current frame
    if icon.DefensiveHighlightFrame and icon.DefensiveHighlightFrame:IsShown() then
        if icon.DefensiveHighlightFrame.Flipbook.Anim:IsPlaying() then
            icon.DefensiveHighlightFrame.Flipbook.Anim:Pause()
        end
        icon.defensiveAnimPaused = true
    end
    -- Proc glow: freeze animation (keep frame visible)
    if icon.ProcGlowFrame and icon.ProcGlowFrame:IsShown() then
        if icon.ProcGlowFrame.ProcLoop and icon.ProcGlowFrame.ProcLoop:IsPlaying() then
            icon.ProcGlowFrame.ProcLoop:Pause()
        end
    end
    -- Gap-closer/Interrupt/Burst/Preparation glows deliberately excluded:
    -- they always animate (even OOC) for emphasis.
end

-- Both surfaces: the overlay's arrays used to be skipped, so an overlay glow armed
-- OOC stayed frozen through the fight and one armed in combat looped on after it.
-- Field NAMES, not the arrays: a nil array inside a table literal is a hole ipairs
-- stops at, and the overlay's arrays are nil whenever it is off.
local QUEUE_ICON_LISTS = { "spellIcons", "nameplateIcons" }
local DEF_ICON_LISTS   = { "defensiveIcons", "nameplateDefIcons" }

local function PauseAllGlows(addon)
    if not addon then return end

    for _, key in ipairs(QUEUE_ICON_LISTS) do
        local list = addon[key]
        for i = 1, list and #list or 0 do
            PauseIconGlows(list[i])
        end
    end
    -- Defensive icons: RESET the proc glow instead of freezing it mid-frame -
    -- a paused flipbook reads as stuck. The combat-exit rebuild re-renders
    -- immediately and re-establishes the correct preparation, proc or defensive glow.
    for _, key in ipairs(DEF_ICON_LISTS) do
        local list = addon[key]
        for i = 1, list and #list or 0 do
            local icon = list[i]
            PauseIconGlows(icon)
            HideProcGlow(icon)
            HidePreparationGlow(icon)
            -- Reset the renderer's glow arbiter so the combat-exit rebuild
            -- re-applies from a clean, known state.
            icon.appliedDefGlowState = nil
            icon.pendingDefGlowState = nil
        end
    end
end

local function ResumeIconGlows(icon)
    if not icon then return end

    -- Assisted glow: resume animation
    if icon.JustACAssistedGlow and icon.JustACAssistedGlow:IsShown() then
        if not icon.JustACAssistedGlow.Flipbook.Anim:IsPlaying() then
            icon.JustACAssistedGlow.Flipbook.Anim:Play()
        end
        icon.assistedAnimPaused = false
    end
    -- Defensive glow: resume animation
    if icon.DefensiveHighlightFrame and icon.DefensiveHighlightFrame:IsShown() then
        if not icon.DefensiveHighlightFrame.Flipbook.Anim:IsPlaying() then
            icon.DefensiveHighlightFrame.Flipbook.Anim:Play()
        end
        icon.defensiveAnimPaused = false
    end
    -- Proc glow: resume animation
    if icon.ProcGlowFrame and icon.hasProcGlow then
        if not icon.ProcGlowFrame:IsShown() then
            icon.ProcGlowFrame:Show()
        end
        if icon.ProcGlowFrame.ProcLoop and not icon.ProcGlowFrame.ProcLoop:IsPlaying() then
            icon.ProcGlowFrame.ProcLoop:Play()
        end
    end
    if icon.hasPreparationGlow then
        ShowPreparationGlow(icon)
    end
end

local function ResumeAllGlows(addon)
    if not addon then return end

    for _, lists in ipairs({ QUEUE_ICON_LISTS, DEF_ICON_LISTS }) do
        for _, key in ipairs(lists) do
            local list = addon[key]
            for i = 1, list and #list or 0 do
                ResumeIconGlows(list[i])
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Channel Fill Animation (mirrors Blizzard's ActionButtonCastingAnimFrame)
--------------------------------------------------------------------------------
-- Lightweight clone of Blizzard's channel-fill overlay using the same atlas
-- textures (UI-HUD-ActionBar-Channel-Fill, UI-HUD-ActionBar-Channel-InnerGlow).
-- A Translation animation slides the fill texture across the icon over the
-- channel duration.  The frame is parented inside the icon's cooldownContainer
-- so SetClipsChildren keeps it within bounds, and the icon's IconMask clips it
-- to the rounded icon shape.
--
-- Lifecycle:
--   StartChannelFill(icon) - creates (once) / shows / plays for current channel
--   StopChannelFill(icon)  - stops anim, hides frame
--
-- Identification of the channeled icon uses UnitChannelInfo spellID +
-- C_Spell.GetOverrideSpell matching at the call site, not inside these helpers.

local function CreateChannelFillFrame(icon)
    -- Parent to cooldownContainer (SetClipsChildren=true clips rendering to icon bounds).
    local parent = icon.cooldownContainer or icon

    -- Match Blizzard's ActionButtonCastingAnimFrameTemplate: 128x128 centered on the icon.
    -- The atlas textures and translation offsets (+45, −43) are tuned for this size.
    -- cooldownContainer's SetClipsChildren clips the rendered output to ~45x45 icon bounds.
    local frame = CreateFrame("Frame", nil, parent)
    frame:SetSize(128, 128)
    frame:SetPoint("CENTER", icon, "CENTER")
    -- Derived from the border, not from the icon: "one below the border" is the actual intent,
    -- and the two surfaces pack their levels differently (standard queue icon+3, nameplate
    -- overlay absolute 2). The old icon+2 happened to be right on the standard queue and TIED
    -- the border on nameplates, letting the fill draw over it.
    -- ponytail: still ties the cooldown swipe one level down, resolved by creation order - the
    -- fill is built later, and Masque does not manage it. Give the border its own level if that
    -- ever stops holding.
    frame:SetFrameLevel(icon.borderFrame and (icon.borderFrame:GetFrameLevel() - 1)
        or (icon:GetFrameLevel() + 2))
    if icon.isOverlayIcon then frame:SetFrameStrata("BACKGROUND") end

    -- Inner glow (soft light behind the fill bar)
    local innerGlow = frame:CreateTexture(nil, "ARTWORK", nil, 1)
    innerGlow:SetAtlas("UI-HUD-ActionBar-Channel-InnerGlow", true)
    innerGlow:SetPoint("CENTER")
    frame.InnerGlowTexture = innerGlow

    -- Fill bar (slides from right to left for channels)
    local castFill = frame:CreateTexture(nil, "ARTWORK", nil, 2)
    castFill:SetAtlas("UI-HUD-ActionBar-Channel-Fill", true)
    castFill:SetBlendMode("ADD")
    frame.CastFill = castFill

    -- Mask to icon shape (reuse the icon's existing mask if available)
    if icon.IconMask then
        castFill:AddMaskTexture(icon.IconMask)
        innerGlow:AddMaskTexture(icon.IconMask)
    end

    -- Animation group: translate the fill bar across the icon
    local animGroup = castFill:CreateAnimationGroup()
    frame.CastingAnim = animGroup

    local translation = animGroup:CreateAnimation("Translation")
    translation:SetOrder(1)
    frame.CastFillTranslation = translation

    -- Fade out the fill texture at the end of the channel
    local fadeOut = animGroup:CreateAnimation("Alpha")
    fadeOut:SetDuration(0.15)
    fadeOut:SetOrder(2)
    fadeOut:SetSmoothing("OUT")
    fadeOut:SetFromAlpha(1)
    fadeOut:SetToAlpha(0)

    -- On finish: hide the frame cleanly
    animGroup:SetScript("OnFinished", function()
        frame:Hide()
    end)

    frame:Hide()
    icon.ChannelFillFrame = frame
    return frame
end

local function StartChannelFill(icon)
    if not icon then return end

    -- Get channel timing from UnitChannelInfo: plain for our own unit (verified 2026-03-05), but
    -- SecretWhenUnitSpellCastRestricted for units other than the player or pet.
    local _, _, _, startMS, endMS = UnitChannelInfo("player")
    -- Aura-based application (eating food) is not a real channel - fall back to the item's
    -- on-use aura, then the generic eating aura, for timing so the sweep still tracks.
    if (not startMS or not endMS) and C_UnitAuras then
        local aura = icon.itemCastSpellID
            and C_UnitAuras.GetPlayerAuraBySpellID(icon.itemCastSpellID)
        local eating = false
        if not aura then
            local SDB = LibStub("JustAC-SpellDB", true)
            if SDB and SDB.GetActiveEatingAura then
                aura = SDB.GetActiveEatingAura()
                eating = aura ~= nil
            end
        end
        -- 12.0.7: aura timing can be secret even out of combat - comparing or doing
        -- arithmetic on a secret throws, so a secret-timed aura gets no fill sweep.
        if aura and issecretvalue
           and (issecretvalue(aura.duration) or issecretvalue(aura.expirationTime)) then
            aura = nil
        end
        if aura and aura.expirationTime and aura.duration and aura.duration > 0 then
            startMS = (aura.expirationTime - aura.duration) * 1000
            -- Well Fed lands after ~10s of eating, not the full ~20s aura - track that
            -- window so the sweep completes exactly when the buff is granted.
            endMS = eating and (startMS + math.min(aura.duration, 10) * 1000)
                or aura.expirationTime * 1000
        end
    end
    if not startMS or not endMS then return end

    local totalDuration = (endMS - startMS) / 1000
    if totalDuration <= 0 then return end

    -- Elapsed time since channel started
    local elapsed = GetTime() - (startMS / 1000)
    local remaining = totalDuration - elapsed
    if remaining <= 0 then return end

    local frame = icon.ChannelFillFrame or CreateChannelFillFrame(icon)

    -- Position fill bar: start at right side (CENTER +45), translate left (-43)
    -- Blizzard's channel fill slides right→left (draining)
    frame.CastFill:ClearAllPoints()
    frame.CastFill:SetPoint("CENTER", 45, 0)
    frame.CastFillTranslation:SetOffset(-43, 0)
    frame.CastFillTranslation:SetDuration(totalDuration)

    -- If channel is already partway through, set start offset proportionally.
    -- The Translation animation supports SetStartDelay but not mid-seek, so we
    -- reposition the fill bar to where it would be and shorten the duration.
    if elapsed > 0.05 then
        local progress = elapsed / totalDuration  -- 0..1
        local startX = 45 - (43 * progress)       -- lerp from 45 to 2
        frame.CastFill:ClearAllPoints()
        frame.CastFill:SetPoint("CENTER", startX, 0)
        frame.CastFillTranslation:SetOffset(-(43 * (1 - progress)), 0)
        frame.CastFillTranslation:SetDuration(remaining)
    end

    frame.CastingAnim:Stop()
    frame:Show()
    frame.CastFill:SetAlpha(1)
    frame.InnerGlowTexture:SetAlpha(1)
    frame.CastingAnim:Play()
    icon._hasChannelFill = true
end

local function StopChannelFill(icon)
    if not icon or not icon.ChannelFillFrame then return end
    icon.ChannelFillFrame.CastingAnim:Stop()
    icon.ChannelFillFrame:Hide()
    icon._hasChannelFill = false
end

--------------------------------------------------------------------------------
-- Interrupt cast-progress bar (secret-aware)
--------------------------------------------------------------------------------
-- Reflects the TARGET's cast progress on the interrupt icon without ever reading
-- a (12.0-secret) timing value: a unit-keyed cast Duration object drives a
-- StatusBar through the engine's SetTimerDuration sink, so the engine animates
-- the fill and we compute nothing.  A static "kick zone" segment marks the final
-- quarter; the engine-driven fill animates into it (press when it enters).  Casts
-- fill forward; channels drain.  Self-disables on clients without the timer API.
local HAS_CAST_TIMER = UnitCastingDuration and Enum
    and Enum.StatusBarTimerDirection and Enum.StatusBarInterpolation and true or false

local INTERRUPT_KICKZONE_FRAC = 0.25

local function CreateInterruptCastBar(icon)
    local bar = CreateFrame("StatusBar", nil, icon)
    bar:SetPoint("BOTTOMLEFT",  icon, "BOTTOMLEFT",   1, 1)
    bar:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -1, 1)
    bar:SetFrameLevel(icon:GetFrameLevel() + 3)
    if icon.isOverlayIcon then bar:SetFrameStrata("BACKGROUND") end

    bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    local fill = bar:GetStatusBarTexture()
    if fill then fill:SetVertexColor(1.0, 0.82, 0.0, 1) end  -- gold fill

    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(bar)
    bg:SetColorTexture(0, 0, 0, 0.6)

    local zone = bar:CreateTexture(nil, "OVERLAY")
    zone:SetPoint("TOPRIGHT",    bar, "TOPRIGHT",    0, 0)
    zone:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    zone:SetColorTexture(1.0, 0.2, 0.1, 0.40)  -- static "press now" zone
    bar.KickZone = zone

    bar:Hide()
    icon.InterruptCastBar = bar
    return bar
end

-- The cast the bar was armed for (CastInterruptTracker.GetCastEpoch: changes with the target
-- and with each cast the target starts). The tracker loads after this file, so it is
-- resolved on first use; without it the epoch is nil on both sides and never differs.
local castTrackerRef
local function TargetCastEpoch()
    local tracker = castTrackerRef
    if not tracker then
        tracker = LibStub("JustAC-CastInterruptTracker", true)
        castTrackerRef = tracker
    end
    if tracker and tracker.GetCastEpoch then return tracker.GetCastEpoch() end
    return nil
end

local function ShowInterruptCastBar(icon)
    if not icon or not HAS_CAST_TIMER then return end
    local bar = icon.InterruptCastBar or CreateInterruptCastBar(icon)

    -- Arm once per cast; only latch on a successful drive so a transient nil
    -- duration retries next frame instead of leaving the bar blank. A bar armed for
    -- another cast (the player tabbed to a second caster, the mob chained a cast) is
    -- driven again, or it would keep timing a cast the icon no longer refers to.
    local epoch = TargetCastEpoch()
    if icon._castBarArmed and icon._castBarEpoch == epoch and bar:IsShown() then return end

    -- Size to the current icon (icons scale with firstIconScale); zone = final quarter.
    -- Behind the armed check: the values only depend on icon size, so re-writing
    -- them per pass while the bar was already driving was pure widget churn.
    local size = icon.cachedIconSize or icon:GetWidth() or 0
    if size > 0 then
        bar:SetHeight(math.max(4, size * 0.18))
        bar.KickZone:SetWidth(math.max(1, (size - 2) * INTERRUPT_KICKZONE_FRAC))
    end

    local durObj, isChannel
    local ok, d = pcall(UnitCastingDuration, "target")
    if ok and d and type(d) == "userdata" then durObj, isChannel = d, false end
    if not durObj and UnitChannelDuration then
        ok, d = pcall(UnitChannelDuration, "target")
        if ok and d and type(d) == "userdata" then durObj, isChannel = d, true end
    end

    if not durObj or not bar.SetTimerDuration then
        bar:Hide()
        icon._castBarArmed = false
        return
    end

    local dir = isChannel and Enum.StatusBarTimerDirection.RemainingTime
                          or  Enum.StatusBarTimerDirection.ElapsedTime
    bar:SetMinMaxValues(0, 1)
    bar:SetTimerDuration(durObj, Enum.StatusBarInterpolation.Immediate, dir)
    bar:Show()
    icon._castBarArmed = true
    icon._castBarEpoch = epoch
end

local function HideInterruptCastBar(icon)
    if not icon or not icon.InterruptCastBar then return end
    icon.InterruptCastBar:Hide()
    icon._castBarArmed = false
end

--------------------------------------------------------------------------------
-- Swing bar (queued next-swing abilities: Heroic Strike, Cleave, Raptor Strike, Maul;
-- also a running Attack, Auto Shot or wand, on its own swing)
--------------------------------------------------------------------------------
-- Pressing one queues it onto the next auto attack, so nothing happens at the press. A
-- swing-timer bar along the icon's bottom edge fills toward the swing it waits for and is
-- full the moment it fires. The swing times are plain (PLAYER_SWING), so the bar is driven
-- by plain values - no duration object needed.

local function SwingBarOnUpdate(bar)
    bar:SetValue(math.min(GetTime(), bar.landAt))
end

local SWING_FILL = { 1.0, 0.55, 0.1 }    -- orange: loading
local SWING_READY = { 0.2, 1.0, 0.3 }    -- green: the shot is due - stand still and it fires

-- offHand: a second bar stacked on the main one (a running Attack while dual wielding).
local function CreateSwingBar(icon, offHand)
    local bar = CreateFrame("StatusBar", nil, icon)
    if offHand then
        local main = icon.SwingBar or CreateSwingBar(icon)
        bar:SetPoint("BOTTOMLEFT",  main, "TOPLEFT",  0, 1)
        bar:SetPoint("BOTTOMRIGHT", main, "TOPRIGHT", 0, 1)
    else
        -- Inside the button face, at the cooldown swipe's inset (UIFrameFactory), not the rim.
        bar:SetPoint("BOTTOMLEFT",  icon, "BOTTOMLEFT",   4, 4)
        bar:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", -4, 4)
    end
    bar:SetFrameLevel(icon:GetFrameLevel() + 3)
    if icon.isOverlayIcon then bar:SetFrameStrata("BACKGROUND") end

    bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    local fill = bar:GetStatusBarTexture()
    if fill then fill:SetVertexColor(SWING_FILL[1], SWING_FILL[2], SWING_FILL[3], 1) end

    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(bar)
    bg:SetColorTexture(0, 0, 0, 0.6)

    bar:SetScript("OnUpdate", SwingBarOnUpdate)
    bar:Hide()
    icon[offHand and "OffSwingBar" or "SwingBar"] = bar
    return bar
end

--- Show the bar for the swing that runs startTime .. landAt (re-armed only when it changes).
--- ready: an auto-repeat shot is due and fires the moment you stand still.
local function ShowSwingBar(icon, startTime, landAt, offHand, ready)
    if not (icon and startTime and landAt and landAt > startTime) then return end
    local bar = icon[offHand and "OffSwingBar" or "SwingBar"] or CreateSwingBar(icon, offHand)
    if bar.landAt ~= landAt then
        local size = icon.cachedIconSize or icon:GetWidth() or 0
        -- A thin strip along the bottom: readable, clear of the hotkey and the cue dot.
        if size > 0 then bar:SetHeight(math.max(3, size * 0.06)) end
        bar.landAt = landAt
        bar:SetMinMaxValues(startTime, landAt)
        bar:SetValue(math.min(GetTime(), landAt))
    end
    ready = ready and true or false
    if bar.ready ~= ready then
        bar.ready = ready
        local c = ready and SWING_READY or SWING_FILL
        local fill = bar:GetStatusBarTexture()
        if fill then fill:SetVertexColor(c[1], c[2], c[3], 1) end
    end
    bar:Show()
end

local function HideSwingBar(icon, offHand)
    local bar = icon and icon[offHand and "OffSwingBar" or "SwingBar"]
    if not bar then return end
    bar:Hide()
    bar.landAt = nil
end

-- Queued mark: while a next-swing ability waits for its swing, pressing it again does
-- nothing, so its hotkey label (the "press me" cue) gives way to a ready-check tick.
local QUEUED_MARK = "Interface/RaidFrame/ReadyCheck-Ready"

local function ShowQueuedMark(icon)
    if not icon or not icon.hotkeyText or icon._queuedMarkShown then return end
    local mark = icon.QueuedMark
    if not mark then
        mark = (icon.hotkeyFrame or icon):CreateTexture(nil, "OVERLAY", nil, 6)
        mark:SetTexture(QUEUED_MARK)
        icon.QueuedMark = mark
    end
    local size = math.max(10, (icon.cachedIconSize or icon:GetWidth() or 0) * 0.4)
    mark:SetSize(size, size)
    local anchor = icon.hotkeyAnchor or "TOPRIGHT"
    mark:ClearAllPoints()
    mark:SetPoint(anchor, icon, anchor, icon.hotkeyAnchorX or 0, icon.hotkeyAnchorY or 0)
    mark:Show()
    icon.hotkeyText:Hide()
    icon._queuedMarkShown = true
end

local function HideQueuedMark(icon)
    if not icon or not icon._queuedMarkShown then return end
    icon.QueuedMark:Hide()
    icon.hotkeyText:Show()
    icon._queuedMarkShown = false
end

-- Stop every glow an icon can carry and clear the flags. Callers that tear an icon
-- down (pool release, detach, hide-all) want all of them regardless of which pool the
-- icon came from, and each arm is already a no-op when its flag is false - so one
-- superset here beats a per-site subset that silently misses a type when a new glow
-- is added.
local function StopAllGlows(icon)
    if not icon then return end
    if icon.hasAssistedGlow  then StopAssistedGlow(icon)  end
    if icon.hasDefensiveGlow then StopDefensiveGlow(icon) end
    if icon.hasGapCloserGlow then StopGapCloserGlow(icon) end
    if icon.hasBurstGlow     then StopBurstGlow(icon)     end
    if icon.hasPrecombatGlow then StopPrecombatGlow(icon) end
    if icon.hasMaintenanceGlow then StopMaintenanceGlow(icon) end
    if icon.hasProcGlow      then HideProcGlow(icon)      end
    if icon.hasThreatGlow    then HideThreatProcGlow(icon) end
    if icon.hasInterruptGlow then HideInterruptProcGlow(icon) end
    HidePreparationGlow(icon)
    icon.hasAssistedGlow  = false
    icon.hasDefensiveGlow = false
    icon.hasGapCloserGlow = false
    icon.hasBurstGlow     = false
    icon.hasPrecombatGlow = false
    icon.hasMaintenanceGlow = false
    icon.hasProcGlow      = false
    -- We just force-hid the defensive glow from outside UIRenderer's arbiter, so its
    -- cached state would still claim the glow is applied and the next RenderDefensives
    -- would see want == have and never restart it. Resetting here rather than at each
    -- call site is what makes that invariant impossible to forget.
    icon.appliedDefGlowState = nil
    icon.pendingDefGlowState = nil
end

-- Exports
UIAnimations.StopAllGlows = StopAllGlows
UIAnimations.StartAssistedGlow = StartAssistedGlow
UIAnimations.StopAssistedGlow = StopAssistedGlow
UIAnimations.StartDefensiveGlow = StartDefensiveGlow
UIAnimations.StopDefensiveGlow = StopDefensiveGlow
UIAnimations.StartGapCloserGlow = StartGapCloserGlow
UIAnimations.StopGapCloserGlow = StopGapCloserGlow
UIAnimations.StartBurstGlow = StartBurstGlow
UIAnimations.StopBurstGlow = StopBurstGlow
UIAnimations.StartMaintenanceGlow = StartMaintenanceGlow
UIAnimations.StopMaintenanceGlow = StopMaintenanceGlow
UIAnimations.StartPrecombatGlow = StartPrecombatGlow
UIAnimations.StopPrecombatGlow = StopPrecombatGlow
UIAnimations.ShowProcGlow = ShowProcGlow
UIAnimations.HideProcGlow = HideProcGlow
UIAnimations.ShowPreparationGlow = ShowPreparationGlow
UIAnimations.HidePreparationGlow = HidePreparationGlow
UIAnimations.ShowInterruptProcGlow = ShowInterruptProcGlow
UIAnimations.ShowThreatProcGlow = ShowThreatProcGlow
UIAnimations.HideThreatProcGlow = HideThreatProcGlow
-- Exported for the maintenance slot, which picks its own tint rather than using one of the
-- fixed wrappers. frameKey scopes the glow so it cannot collide on a pooled icon.
UIAnimations.ShowColoredProcGlow = ShowColoredProcGlow
UIAnimations.HideColoredProcGlow = HideColoredProcGlow
UIAnimations.HideInterruptProcGlow = HideInterruptProcGlow
UIAnimations.CreateUndrivenProcGlow = CreateUndrivenProcGlow
-- The cyan is exported, not duplicated: the cue's dispel-type curve applies it instead of
-- SetVertexColor, and a copy there could drift from the palette above.
UIAnimations.SOOTHE_PROC_COLOR = GLOW_COLORS.SOOTHE
UIAnimations.GLOW_COLORS = GLOW_COLORS
UIAnimations.StartFlash = StartFlash
UIAnimations.PauseAllGlows = PauseAllGlows
UIAnimations.ResumeAllGlows = ResumeAllGlows
UIAnimations.StartChannelFill = StartChannelFill
UIAnimations.StopChannelFill = StopChannelFill
UIAnimations.ShowInterruptCastBar = ShowInterruptCastBar
UIAnimations.ShowSwingBar = ShowSwingBar
UIAnimations.HideSwingBar = HideSwingBar
UIAnimations.ShowQueuedMark = ShowQueuedMark
UIAnimations.HideQueuedMark = HideQueuedMark
UIAnimations.HideInterruptCastBar = HideInterruptCastBar
