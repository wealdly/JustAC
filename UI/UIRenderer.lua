-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: UI Renderer Module
local UIRenderer = LibStub:NewLibrary("JustAC-UIRenderer", 47)
if not UIRenderer then return end

local AuraClock = LibStub("JustAC-AuraClock", true)

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local ActionBarScanner = LibStub("JustAC-ActionBarScanner", true)
local SpellQueue = LibStub("JustAC-SpellQueue", true)
local UIAnimations = LibStub("JustAC-UIAnimations", true)
local UIFrameFactory = LibStub("JustAC-UIFrameFactory", true)
local SpellDB = LibStub("JustAC-SpellDB", true)
local UISootheCue = LibStub("JustAC-UISootheCue", true)
local UIMaintenanceAura = LibStub("JustAC-UIMaintenanceAura", true)
local RotationImport = LibStub("JustAC-RotationImport", true)
local CastInterruptTracker = LibStub("JustAC-CastInterruptTracker", true)
local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat", true)

if not BlizzardAPI or not ActionBarScanner or not SpellQueue or not UIAnimations or not UIFrameFactory then
    return
end

-- Localized label shown on the overlay when Assisted Combat is waiting for resources.
-- Centered over-icon text is standardized lowercase (matches the OOC click overlay's
-- "click"/"wait" hint). :lower() is ASCII-only, so Latin locales lowercase and CJK/Cyrillic
-- (no case) pass through unchanged.
local WAIT_LABEL = ((L and L["WAIT"]) or "WAIT"):lower()

-- Hot path cache
local GetTime = GetTime
local C_Spell_GetSpellCharges = C_Spell and C_Spell.GetSpellCharges
local C_Spell_GetSpellCooldown = C_Spell and C_Spell.GetSpellCooldown
local GetItemCooldown = C_Item.GetItemCooldown
local GetItemSpell    = C_Item.GetItemSpell
local C_ActionBar_GetActionCooldown = C_ActionBar and C_ActionBar.GetActionCooldown
local C_ActionBar_GetActionCharges = C_ActionBar and C_ActionBar.GetActionCharges
local C_ActionBar_GetActionCooldownDuration = C_ActionBar and C_ActionBar.GetActionCooldownDuration
local C_ActionBar_GetActionChargeDuration = C_ActionBar and C_ActionBar.GetActionChargeDuration
local C_ActionBar_GetActionDisplayCount = C_ActionBar and C_ActionBar.GetActionDisplayCount
local C_AssistedCombat_GetNextCastSpell = C_AssistedCombat and C_AssistedCombat.GetNextCastSpell
local C_Spell_GetSpellCooldownDuration = C_Spell and C_Spell.GetSpellCooldownDuration
local C_Spell_GetSpellChargeDuration = C_Spell and C_Spell.GetSpellChargeDuration
local C_DurationUtil_CreateDuration = C_DurationUtil and C_DurationUtil.CreateDuration

local C_ActionBar_IsUsableAction = C_ActionBar and C_ActionBar.IsUsableAction
local C_Spell_IsCurrentSpell = C_Spell and C_Spell.IsCurrentSpell
local UnitCastingInfo = UnitCastingInfo
local UnitChannelInfo = UnitChannelInfo
local pcall = pcall
local ipairs = ipairs

-- Position stabilization: minimum display time before a spell at positions 2+
-- can be replaced. Prevents visual flicker from rapid proc/CD re-categorization
-- in SpellQueue. Position 1 is held only for this long after a key press (RenderQueueIcon).
local POSITION_HOLD_TIME = 0.05

-- Glow hysteresis: require desired glow state to be stable for this duration
-- before switching animations. Prevents jarring animation restarts when proc
-- state toggles transiently (e.g. during GCD processing).
local GLOW_HOLD_TIME = 0.05

-- Normalize a raw WoW hotkey string to the MODIFIER-KEY format KeyPressDetector matches on.
-- Multi-modifier combos are checked first to prevent partial prefix matches.
-- Mouse abbreviations are reversed so matching uses WoW's raw binding names (BUTTON1-N).
-- Results are cached by raw input string (hotkeys rarely change; new bindings produce new keys).
local normalizeHotkeyCache = {}
local HOTKEY_NORMALIZE_PATTERNS = {
    { "^CTRL%-SHIFT[%-%+](.+)$", "CTRL-SHIFT-" },
    { "^CTRL%-ALT[%-%+](.+)$",   "CTRL-ALT-" },
    { "^SHIFT%-ALT[%-%+](.+)$",  "SHIFT-ALT-" },
    { "^SHIFT[%-%+](.+)$",       "SHIFT-" },
    { "^CTRL[%-%+](.+)$",        "CTRL-" },
    { "^ALT[%-%+](.+)$",         "ALT-" },
    { "^MOD%-(.+)$",             "MOD-" },

    { "^CS%-(.+)$", "CTRL-SHIFT-" },
    { "^CA%-(.+)$", "CTRL-ALT-" },
    { "^SA%-(.+)$", "SHIFT-ALT-" },
    { "^S%-(.+)$",  "SHIFT-" },
    { "^C%-(.+)$",  "CTRL-" },
    { "^A%-(.+)$",  "ALT-" },

    { "^CS(.+)$", "CTRL-SHIFT-" },
    { "^CA(.+)$", "CTRL-ALT-" },
    { "^SA(.+)$", "SHIFT-ALT-" },
    { "^S(.+)$",  "SHIFT-" },
    { "^C(.+)$",  "CTRL-" },
    { "^A(.+)$",  "ALT-" },

    { "^%+(.+)$", "MOD-" },
}

local function NormalizeHotkey(hotkey)
    -- A label the scanner wrote: its exact bind, never a guess from the abbreviation.
    local exact = ActionBarScanner and ActionBarScanner.GetNormalizedHotkey
        and ActionBarScanner.GetNormalizedHotkey(hotkey)
    if exact then return exact end
    local cached = normalizeHotkeyCache[hotkey]
    if cached then return cached end
    local n = hotkey:upper()

    -- Deterministic prefix parsing (first match wins):
    -- 1) full-word forms with +/- separators (covers already-normalized input)
    -- 2) abbreviated forms with hyphen
    -- 3) compact abbreviated forms (no hyphen)
    -- 4) any-modifier form (+KEY)
    for _, rule in ipairs(HOTKEY_NORMALIZE_PATTERNS) do
        local suffix = n:match(rule[1])
        if suffix then
            n = rule[2] .. suffix
            break
        end
    end

    n = n:gsub("MWU$", "MOUSEWHEELUP")
    n = n:gsub("MWD$", "MOUSEWHEELDOWN")
    n = n:gsub("M(%d+)$", "BUTTON%1")
    normalizeHotkeyCache[hotkey] = n
    return n
end

-- Use an ASCII dot: the stock range glyph is missing from some hotkey fonts.
local RANGE_INDICATOR = "."

--- Central hotkey-label visibility (profile.textOverlays.hotkey.show, default on).
local function ShowHotkeys(overlays)
    return not overlays or not overlays.hotkey or overlays.hotkey.show ~= false
end

--- Bar lookup for a spell or an item (items key on their id + use spell).
local function LookupHotkey(id, isItem, itemCastSpellID)
    if not (ActionBarScanner and id) then return "" end
    if isItem then
        return ActionBarScanner.GetItemHotkey and ActionBarScanner.GetItemHotkey(id, itemCastSpellID) or ""
    end
    return ActionBarScanner.GetSpellHotkey and ActionBarScanner.GetSpellHotkey(id) or ""
end

--- Attack's key: the ability the queue chose to carry it (it starts melee, by itself or through
--- its macro), so the player stays on the rotation's own keys. Otherwise Attack's own key.
local AUTO_ATTACK_SPELL = 6603
local function AttackHotkey()
    local carrier, label
    if SpellQueue and SpellQueue.GetAttackKeySpell then carrier, label = SpellQueue.GetAttackKeySpell() end
    if carrier then
        local key = label or LookupHotkey(carrier)
        if key ~= "" then return key end
    end
    return LookupHotkey(AUTO_ATTACK_SPELL)
end

--------------------------------------------------------------------------------
-- Modifier emphasis. While Shift/Ctrl/Alt is held, a label whose bind needs exactly
-- those modifiers (or any modifier, "+X") gets a soft glow behind its modifier letters;
-- every other label dims - so the keys that fire right now are the ones that read. While
-- a label's key is down the glow covers the whole label and breathes. Driven by
-- MODIFIER_STATE_CHANGED (plain, fires in combat) and KeyPressDetector's held keys: a walk
-- of the icon registry per change, nothing per frame. The text colour is never touched.
--------------------------------------------------------------------------------
local EMPHASIS_DIM_ALPHA = 0.6   -- non-matching labels: readable, but clearly secondary
-- Blizzard's own glow for a text label (the collections "NEW" tag).
local EMPHASIS_GLOW_ATLAS = "collections-newglow"
local EMPHASIS_GLOW_ALPHA = 0.75   -- resting glow opacity; the held-key pulse dips below it
-- Normalized modifier prefixes, longest first, with how many letters each shows as.
local MOD_PREFIXES = {
    { "CTRL-SHIFT-", 2 }, { "CTRL-ALT-", 2 }, { "SHIFT-ALT-", 2 },
    { "SHIFT-", 1 }, { "CTRL-", 1 }, { "ALT-", 1 }, { "MOD-", 1 },
}
local heldModifiers = ""   -- same spelling as the normalized prefixes; "" = none held

local function EmphasisEnabled()
    local addon = BlizzardAPI and BlizzardAPI.GetAddon and BlizzardAPI.GetAddon()
    local ov = addon and addon.db and addon.db.profile and addon.db.profile.textOverlays
    return not (ov and ov.hotkey and ov.hotkey.modifierEmphasis == false)
end

local function BindModifiers(normalized)
    for _, p in ipairs(MOD_PREFIXES) do
        if normalized:sub(1, #p[1]) == p[1] then return p[1], p[2] end
    end
    return "", 0
end

-- Hidden twin of a label, used to measure the text. EVERY readback happens on this twin,
-- never on the label: a label inside an icon whose alpha the engine drives from a secret
-- (the interrupt icon) returns secrets from its own getters, and arithmetic on one throws.
local measureString
local function Plain(v, fallback)
    if v == nil or (issecretvalue and issecretvalue(v)) then return fallback end
    return v
end
--- Width of `text` in the label's font, and that font's height. Both plain numbers.
local function MeasureLabel(fs, text)
    if not measureString then
        measureString = UIParent:CreateFontString(nil, "BACKGROUND")
        measureString:Hide()
    end
    local font, height, flags = fs:GetFont()
    font, height, flags = Plain(font, STANDARD_TEXT_FONT), Plain(height, 12), Plain(flags, "OUTLINE")
    measureString:SetFont(font, height, flags)
    measureString:SetText(text)
    return Plain(measureString:GetStringWidth(), height), height
end

local function GetEmphasisGlow(icon)
    local glow = icon.hotkeyGlow
    if glow then return glow end
    glow = (icon.hotkeyFrame or icon.hotkeyText:GetParent()):CreateTexture(nil, "OVERLAY", nil, 4)   -- just under the text (5)
    glow:SetAtlas(EMPHASIS_GLOW_ATLAS)
    -- The atlas is blue-green and a tint only multiplies, so strip its colour first, then
    -- tint toward warm white-gold.
    glow:SetDesaturated(true)
    glow:SetVertexColor(1, 0.85, 0.5)
    glow:SetBlendMode("ADD")   -- additive: lightens what is under it, where BLEND muddied it dark
    glow:SetAlpha(EMPHASIS_GLOW_ALPHA)
    glow:Hide()
    local pulse = glow:CreateAnimationGroup()
    pulse:SetLooping("BOUNCE")
    local fade = pulse:CreateAnimation("Alpha")
    fade:SetFromAlpha(EMPHASIS_GLOW_ALPHA)
    fade:SetToAlpha(0.3)
    fade:SetDuration(0.45)
    fade:SetSmoothing("IN_OUT")
    glow.pulse = pulse
    icon.hotkeyGlow = glow
    return glow
end

--- Place and size the glow over the label text, or over its first `prefixText` characters.
local function LayoutEmphasisGlow(icon, fs, glow, prefixText)
    local fullWidth, height = MeasureLabel(fs, icon.cachedHotkey or "")
    local width = prefixText and (MeasureLabel(fs, prefixText)) or fullWidth
    -- Placed from the label's anchor setting, not the font string's region (which does not
    -- track the glyphs). The label hangs off its anchor point: its text starts fullWidth left
    -- of a RIGHT anchor, at a LEFT one, or half-way for a centred one, and sits one line below
    -- a TOP anchor or above a BOTTOM one.
    local anchor = icon.hotkeyAnchor or "TOPRIGHT"
    local textLeft = (anchor:find("RIGHT") and -fullWidth) or (anchor:find("LEFT") and 0) or -fullWidth / 2
    local centreY = (anchor:find("TOP") and -height / 2) or (anchor:find("BOTTOM") and height / 2) or 0
    glow:ClearAllPoints()
    glow:SetPoint("CENTER", icon.hotkeyFrame or icon, anchor,
        (icon.hotkeyAnchorX or 0) + textLeft + width / 2, (icon.hotkeyAnchorY or 0) + centreY)
    glow:SetSize(width * 0.75 + height * 1.2, height * 1.5)
end

--- `prefixText` nil = glow the whole label.
local function ShowEmphasisGlow(icon, prefixText, pulsing)
    local fs, glow = icon.hotkeyText, GetEmphasisGlow(icon)
    -- Called from every render pass while a modifier is held: lay out only when the text,
    -- the glowed part, the font or the anchor changed since the last layout.
    local _, fontHeight = fs:GetFont()
    local layoutKey = (icon.cachedHotkey or "") .. "|" .. (prefixText or "") .. "|"
        .. tostring(Plain(fontHeight, 0)) .. "|" .. tostring(icon.hotkeyAnchor)
        .. tostring(icon.hotkeyAnchorX) .. tostring(icon.hotkeyAnchorY)
    if icon.hotkeyGlowLayout ~= layoutKey then
        icon.hotkeyGlowLayout = layoutKey
        LayoutEmphasisGlow(icon, fs, glow, prefixText)
    end
    if not icon.hotkeyGlowShown then
        glow:Show()
        icon.hotkeyGlowShown = true
    end
    -- Own flags, not IsShown/IsPlaying: same rule as the label's getters above.
    if pulsing then
        if not icon.hotkeyGlowPulsing then glow.pulse:Play(); icon.hotkeyGlowPulsing = true end
    elseif icon.hotkeyGlowPulsing then
        glow.pulse:Stop()
        glow:SetAlpha(EMPHASIS_GLOW_ALPHA)
        icon.hotkeyGlowPulsing = nil
    end
end

local function HideEmphasisGlow(icon)
    if not icon.hotkeyGlowShown then return end
    icon.hotkeyGlow.pulse:Stop()
    icon.hotkeyGlow:Hide()
    icon.hotkeyGlowShown, icon.hotkeyGlowPulsing = nil, nil
end

--- Write the icon's label for the current modifier state. Owns SetText, the label alpha
--- and the glow; the range colour (SetTextColor) stays with UpdateRangeHotkeyColor.
local function ApplyHotkeyEmphasis(icon)
    local text = icon.hotkeyShown and icon.cachedHotkey or ""
    local fs = icon.hotkeyText
    local alpha = 1
    -- An empty hotkey may be showing the out-of-range dot; UpdateRangeHotkeyColor owns that.
    if not (text == "" and fs:GetText() == RANGE_INDICATOR) and (fs:GetText() or "") ~= text then
        fs:SetText(text)
    end
    if text ~= "" and icon.hotkeyHeld and EmphasisEnabled() then
        -- Its key is down (KeyPressDetector sets hotkeyHeld): the whole label glows.
        ShowEmphasisGlow(icon, nil, true)
    elseif text ~= "" and heldModifiers ~= "" and icon.normalizedHotkey then
        local mods, letters = BindModifiers(icon.normalizedHotkey)
        if mods == heldModifiers or mods == "MOD-" then
            local prefix
            if text:sub(1, 2) == "|A" then
                prefix = text:match("^(|A.-|a)")          -- a gamepad trigger drawn as an atlas
            else
                if text:sub(letters + 1, letters + 1) == "-" then letters = letters + 1 end
                prefix = text:sub(1, letters)
            end
            ShowEmphasisGlow(icon, prefix, false)
        else
            alpha = EMPHASIS_DIM_ALPHA
            HideEmphasisGlow(icon)
        end
    else
        HideEmphasisGlow(icon)
    end
    -- Compare against what WE last wrote, never GetAlpha(): an icon whose own alpha the
    -- engine drives from a secret (the interrupt icon) reads back a secret on its children.
    if icon.hotkeyEmphasisAlpha ~= alpha then
        fs:SetAlpha(alpha)
        icon.hotkeyEmphasisAlpha = alpha
    end
end

do
    local function ModifierPrefix()
        local shift, ctrl, alt = IsShiftKeyDown(), IsControlKeyDown(), IsAltKeyDown()
        if ctrl and shift then return "CTRL-SHIFT-"
        elseif shift and alt then return "SHIFT-ALT-"
        elseif ctrl and alt then return "CTRL-ALT-"
        elseif shift then return "SHIFT-"
        elseif ctrl then return "CTRL-"
        elseif alt then return "ALT-" end
        return ""
    end
    local listener = CreateFrame("Frame")
    listener:RegisterEvent("MODIFIER_STATE_CHANGED")
    listener:SetScript("OnEvent", function()
        local held = EmphasisEnabled() and ModifierPrefix() or ""
        if held == heldModifiers then return end
        heldModifiers = held
        UIRenderer.RefreshHotkeyEmphasis()
    end)
end

--- Re-apply every label (modifier change, a key going down/up, the option toggled).
function UIRenderer.RefreshHotkeyEmphasis()
    for icon in pairs(UIFrameFactory.icons) do
        if icon.hotkeyText and icon.cachedHotkey then ApplyHotkeyEmphasis(icon) end
    end
end

--- The option setter: re-read the toggle and repaint.
function UIRenderer.SetHotkeyEmphasisEnabled(enabled)
    if not enabled then heldModifiers = "" end
    UIRenderer.RefreshHotkeyEmphasis()
end

--- A spell the queue shows that no key casts right now: say why, in the corner opposite the
--- hotkey. The other form's key in grey (a stance-swapping macro reaches it on the second
--- press), or a red mark for a spell on no bar at all, which the icon then lets the player
--- drag to one (UIFrameFactory). A spell on a bar with no key keeps the plain empty label.
--- Its own FontString, so the hotkey label's layout and range dot are untouched.
--- Only on an icon that offers the drag (canPickupSpell: every icon that takes the mouse),
--- and never on a pre-combat buff icon, whose centre already says "click".
--- A spell on no bar reads "drag" over the centre of the icon, in the same font, size,
--- colour and lower case as the "wait" tag (the icon's own centerText, which shows only on a
--- wait entry and so never at the same time), over the same shade as a pre-combat "wait"
--- (UIFrameFactory.CreateTagShade). One word, like the others, so it never reaches the hotkey
--- or the count in the corners. One the player chose to stop being reminded about ("ignored")
--- shows nothing, like a spell on an unbound button.
--- Combat: the words show out of combat only. Action bars are not changed in combat anywhere
--- in this addon (ActionBarScanner.PlaceSpells), so no drag is offered there and the tag does
--- not promise one. Nothing is read back from a label here (a label's own getters can answer
--- with secrets in combat): the words take the one centre-tag style every such tag shares
--- (UIFrameFactory.StyleCenterTag).
--- An attack from behind waiting for you to get there (SpellQueue.NeedsFlank, icon.isFlank) reads
--- "flank" in the same place and shade, in combat too; "drag" or a key in the corner goes first.
local PRESENCE_ABSENT_MARK = ((L and L["Drag Tag"]) or "Drag"):lower()
local FLANK_LABEL = ((L and L["Flank Tag"]) or "Flank"):lower()
local KEY_TAG_MIN_FONT, KEY_TAG_FONT_SCALE = 8, 0.4          -- as UIFrameFactory sizes the hotkey label
function UIRenderer.UpdatePresenceBadge(icon, showHotkeys)
    local kind, label = "key", nil
    -- Secrecy before any comparison of the id. Attack is led by a /startattack macro's key
    -- or by none: never a spell to place.
    if showHotkeys and icon.canPickupSpell and icon.spellID and not icon.isPrecombatBuff
       and not (BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(icon.spellID))
       and icon.spellID ~= AUTO_ATTACK_SPELL and not icon.isItem and not icon.isWaitFor
       and not icon.isWaitingSpell and not icon.isWaiting and (icon.cachedHotkey or "") == ""
       and ActionBarScanner and ActionBarScanner.GetSpellPresence then
        kind, label = ActionBarScanner.GetSpellPresence(icon.spellID)
        if kind == "absent" and SpellQueue and SpellQueue.IsMissingBarIgnored
           and SpellQueue.IsMissingBarIgnored(icon.spellID, BlizzardAPI and BlizzardAPI.GetProfile and BlizzardAPI.GetProfile()) then
            kind = "ignored"
        end
    end
    icon.spellPresence = kind
    local text
    if kind == "otherForm" then
        text = label
    elseif kind == "absent" and not (InCombatLockdown and InCombatLockdown()) then
        text = PRESENCE_ABSENT_MARK
    end
    local centered = text ~= nil and kind == "absent"
    if not text and icon.isFlank then text, centered = FLANK_LABEL, true end
    local badge = icon.presenceBadge
    -- The shade under the words: on with them, off with them (a key in the corner has none).
    -- The icon's own texture, not the text frame's: it must draw under the border.
    if centered and not icon.presenceShade and UIFrameFactory and UIFrameFactory.CreateTagShade then
        icon.presenceShade = UIFrameFactory.CreateTagShade(icon, icon)
    end
    if icon.presenceShade then icon.presenceShade:SetShown(centered) end
    if not text then
        if badge and icon.presenceText then
            badge:SetText("")
            icon.presenceText = nil
        end
        return
    end
    if not badge then
        badge = (icon.hotkeyFrame or icon):CreateFontString(nil, "OVERLAY", nil, 6)
        icon.presenceBadge = badge
    end
    if icon.presenceText ~= text then
        icon.presenceText = text
        -- Styled as what it stands beside: the words as the centre tag, a key as the hotkey.
        local iconSize = icon.cachedIconSize or 36
        badge:ClearAllPoints()
        if centered then
            UIFrameFactory.StyleCenterTag(badge, iconSize)
            badge:SetPoint("CENTER", icon, "CENTER", 0.5, -0.5)
        else
            badge:SetFont(STANDARD_TEXT_FONT,
                math.max(KEY_TAG_MIN_FONT, math.floor(iconSize * KEY_TAG_FONT_SCALE)), "OUTLINE")
            badge:SetPoint("TOPLEFT", icon, "TOPLEFT", 2, -2)
            badge:SetWidth(0)
            badge:SetJustifyH("LEFT")
            badge:SetJustifyV("TOP")
            badge:SetTextColor(0.7, 0.7, 0.7, 1)
        end
        badge:SetText(text)
    end
end

--- The ONE writer for an icon's hotkey: the label and the key-press match key together,
--- so any icon that shows a key can flash (the Sustain slot used to write the label alone
--- and could never match a press). cachedHotkey is the change detector: normalisation
--- runs only when the key actually moved, and the previous key is kept for the flash
--- grace window. Clearing an icon must nil cachedHotkey too, or a reused slot with the
--- same key string would skip the normalise and stay unmatchable.
local function SetIconHotkey(icon, hotkey, showHotkeys)
    if not icon or not icon.hotkeyText then return end
    hotkey = hotkey or ""
    if icon.cachedHotkey ~= hotkey then
        icon.cachedHotkey = hotkey
        if hotkey ~= "" then
            local normalized = NormalizeHotkey(hotkey)
            if icon.normalizedHotkey and icon.normalizedHotkey ~= normalized then
                icon.previousNormalizedHotkey = icon.normalizedHotkey
            end
            icon.normalizedHotkey = normalized
        else
            icon.normalizedHotkey = nil
        end
    end
    icon.hotkeyShown = showHotkeys and true or false
    ApplyHotkeyEmphasis(icon)
    UIRenderer.UpdatePresenceBadge(icon, showHotkeys)
end

-- Cooldown/charge display via engine duration objects (secret-safe passthrough).
-- Display layer: pipe secret values straight to UI widgets (Blizzard renders them).
-- Logic layer: readiness decisions are live engine reads (CooldownTracking), with our own cast
-- plus the base cooldown as the fallback where the client hides the answer.
local defaultCooldownInfo = { startTime = 0, duration = 0, isEnabled = 1, modRate = 1, isActive = false }
local defaultChargeInfo   = { currentCharges = 0, maxCharges = 0, cooldownStartTime = 0, cooldownDuration = 0, chargeModRate = 0, isActive = false }
-- Scratch struct for the one numeric cooldown source in UpdateButtonCooldowns (items) -
-- consumed synchronously within one call, so one reusable table replaces a fresh
-- allocation per icon per cooldown tick.
local itemCooldownScratch  = { startTime = 0, duration = 0, isEnabled = 1, modRate = 1, isActive = false }

-- False only when the player's GCD is known idle (one read per frame, shared by every
-- icon); unknown (no readable GCD reference spell) keeps the per-spell query.
local function MayBeOnGCD()
    if not BlizzardAPI.IsGlobalCooldownRunning then return true end
    return BlizzardAPI.IsGlobalCooldownRunning() ~= false
end

-- Release stage for an EMPOWERED cast, as a Roman numeral, or nil.
--
-- Roman rather than arabic because this shares the charge-count corner, and a bare "1"
-- next to a spell reads as "one charge left" - the single thing it must never be mistaken
-- for. No empowered spell has charges, so the two can never want the corner at the same
-- moment, and the caller lets the numeral take it without testing the (secret) charge text.
--
-- Static data (SimC's own `empower_to`), so this reads no combat state and is safe on the
-- render path.
local EMPOWER_NUMERAL = { "I", "II", "III", "IV" }
local function EmpowerNumeral(spellID)
    local tier = spellID and RotationImport and RotationImport.GetEmpowerTier
                 and RotationImport.GetEmpowerTier(spellID)
    return tier and (EMPOWER_NUMERAL[tier] or tostring(tier)) or nil
end

--- @param knownSlot number|false|nil  the direct bar slot when the caller already resolved it
---   (false = resolved, none); nil resolves it here.
local function UpdateButtonCooldowns(button, knownSlot)
    if not button then return end

    local isItem = button.isItem
    local id = isItem and button.itemID or button.spellID

    if not id then
        if button.cooldown then button.cooldown:Clear() end
        if button.chargeCooldown then button.chargeCooldown:Clear() end
        if button.chargeText then button.chargeText:Hide() end
        button._lastCooldownID = nil
        return
    end

    if id ~= button._lastCooldownID then
        if AuraClock then AuraClock.Release(button) end
        if button.cooldown then button.cooldown:Clear() end
        if button.chargeCooldown then button.chargeCooldown:Clear(); button.chargeCooldown:Hide() end
        button._lastCooldownID = id
        button._cdStart, button._cdDuration = nil, nil  -- new spell: force swipe re-apply
    end

    -- Resolve display spellID once (spell overrides, e.g. Pyroblast → Hot Streak).
    local cooldownID = not isItem and BlizzardAPI.GetDisplaySpellID(id) or nil

    -- Find the direct action bar slot for this spell/item (one where this exact
    -- spell is the visible action). Priority: direct slot > assisted combat slot
    -- (pos1 off-bar spells). Modifier-macro slots are deliberately excluded - see
    -- the cdSlot note below.
    local directSlot = knownSlot
    if directSlot == false then
        directSlot = nil
    elseif directSlot == nil then
        if isItem then
            directSlot = ActionBarScanner.GetDirectSlotForItem(id)
        else
            directSlot = ActionBarScanner.GetDirectSlotForSpell(id)
        end
    end
    if not isItem and not directSlot and C_AssistedCombat_GetNextCastSpell then
        local nextCast = C_AssistedCombat_GetNextCastSpell(true)
        if nextCast and (nextCast == id or nextCast == cooldownID) then
            directSlot = ActionBarScanner.GetAssistedCombatSlot()
        end
    end
    -- Cooldown queries use ONLY a direct slot - one where this exact spell is the
    -- currently-visible action. We must NOT fall back to a modifier-macro slot here:
    -- that slot reflects whatever the macro resolves to *right now* (the base spell
    -- when the modifier isn't held), so its cooldown is the wrong spell's. The symptom
    -- is a real cooldown that only appears while the modifier is held and vanishes on
    -- release. When there's no direct slot we fall through to the spell API below, which
    -- reads THIS spell's own cooldown and persists regardless of modifier state.
    -- A GCD-only swipe on such an icon is drawn separately, from the spell (IsSpellOnGCD below).
    local cdSlot = directSlot

    -- Fetch cooldown + charge data for the swipe animation.
    -- Slot-based APIs handle secrets via passthrough; spell APIs return secret
    -- structs whose isActive/duration objects the engine renders for us.
    local cooldownInfo, chargeInfo
    -- True when cooldownInfo carries our own non-secret start/duration numbers
    -- (an item) rather than a secret/slot struct - drives the
    -- duration-object construction below.
    local ciFromNumbers = false

    if cdSlot and C_ActionBar_GetActionCooldown then
        cooldownInfo = C_ActionBar_GetActionCooldown(cdSlot)
        chargeInfo = C_ActionBar_GetActionCharges and C_ActionBar_GetActionCharges(cdSlot)
    elseif isItem then
        local start, duration = GetItemCooldown(id)
        -- Scratch struct (consumed synchronously below) - this ran per item icon per
        -- cooldown tick and allocated a fresh table each time.
        local ci = itemCooldownScratch
        ci.startTime, ci.duration = start or 0, duration or 0
        ci.isActive = (start or 0) > 0 and (duration or 0) > 0
        cooldownInfo = ci
        ciFromNumbers = true
    elseif cooldownID then
        -- No direct slot (modifier-macro / off-bar): the spell's own cooldown. isActive is
        -- NeverSecret and the swipe renders from the spell's duration object below - both
        -- independent of what a macro currently resolves to, so the swipe holds steady
        -- across a modifier press. Engine-truth guard first: an override/combo transform
        -- (Templar Strike -> Templar Slash) can report the base's cooldown on a button
        -- the action bar shows ready; the ignore-GCD probe catches it.
        if BlizzardAPI.IsSpellOnCooldown and not BlizzardAPI.IsSpellOnCooldown(cooldownID or id) then
            cooldownInfo = nil
        elseif C_Spell_GetSpellCooldown then
            local ok, result = pcall(C_Spell_GetSpellCooldown, cooldownID)
            if ok and result then cooldownInfo = result end
        end
    end

    -- Charge count text: determine readable currentCharges for the text overlay.
    -- Spell API is the authoritative source for charge data. Slot-based chargeInfo
    -- can be stale during modifier presses (macro resolves to a different spell).
    local chargeText = ""
    if not isItem and cooldownID and C_Spell_GetSpellCharges then
        local ok, result = pcall(C_Spell_GetSpellCharges, cooldownID)
        if ok and result then
            chargeInfo = chargeInfo or result
            -- maxCharges is NeverSecret (source-verified): safe to compare in combat.
            -- currentCharges is SECRET in combat: use IsSecretValue to gate OOC-only logic.
            local curOk = not BlizzardAPI.IsSecretValue(result.currentCharges)
            if result.maxCharges > 1 then
                if curOk then
                    -- Out of combat: prefer spell API over slot-based data (immune to modifier changes).
                    chargeInfo = result
                end
                -- currentCharges: NeverSecret OOC (direct use), SECRET in combat (SetText passthrough).
                chargeText = result.currentCharges
            end
        end
    end

    -- Slot-based fallback for charge text, used when the spell has no charges
    -- (maxCharges <= 1) or GetSpellCharges is unavailable.
    --
    -- MEASURED IN COMBAT: this returns a SECRET STRING. The comment here used to claim it
    -- was NeverSecret and always readable, and that was simply wrong - an attempt to test
    -- the result for emptiness threw 103 times in one fight. From this line on, chargeText
    -- may only be PASSED to SetText, never compared, tested for emptiness or concatenated.
    --
    -- The `== ""` guard on this line is the one survivor, and only by luck of TYPES: coming
    -- in, chargeText is either the plain "" or a secret NUMBER (currentCharges), and Lua
    -- settles a number-vs-string equality on the type mismatch without ever comparing the
    -- values. Same-type is what throws, which is exactly what a secret STRING would be. Do
    -- not copy this test to a point where chargeText could hold one.
    if chargeText == "" and directSlot and C_ActionBar_GetActionDisplayCount then
        chargeText = C_ActionBar_GetActionDisplayCount(directSlot)
    end

    -- An empowered cast's release stage takes the charge corner outright rather than
    -- filling it only when the count is empty. That is not a preference, it is the only
    -- legal shape: "is there a count to display" cannot be asked once chargeText is secret.
    -- Deciding by SPELL instead of by value keeps this entirely off the secret, and nothing
    -- real is displaced - an empowered ability has no charges to report.
    local empowerText = (not isItem) and EmpowerNumeral(cooldownID or id) or nil

    -- Apply cooldown swipe animation.
    local ci = cooldownInfo or defaultCooldownInfo
    local chi = chargeInfo or defaultChargeInfo
    if button.cooldown then
        -- DurationObject path (secret-safe in tainted execution).
        local showNormal = ci.isActive
        local showCharge = chi.isActive

        -- Charge spells at 0 charges: the action-bar/spell MAIN cooldown API doesn't
        -- report the recharge (it lives in the charge layer / edge ring), so the dark
        -- "greyout" swipe Blizzard shows at 0 charges is otherwise missing from our
        -- queue. Detect 0 charges (engine read, see IsChargeSpellOnCooldown) and promote the
        -- recharge to the main swipe (which owns the clipped dark sweep; our charge
        -- widget is edge-only). The edge ring is suppressed below when depleted.
        local chargeDepleted = not isItem and cooldownID
            and BlizzardAPI.IsChargeSpellOnCooldown and BlizzardAPI.IsChargeSpellOnCooldown(cooldownID)

        -- Main cooldown swipe. Priority: the direct action-bar slot (most accurate,
        -- secret-safe passthrough), then an item's plain numbers (applied only when they
        -- change), then the spell's own duration object, which holds steady when a modifier
        -- press/release hides the ability from the bar.
        if showNormal or chargeDepleted then
            -- A real cooldown is drawn: no time-left clock.
            if AuraClock then AuraClock.Release(button) end
            if chargeDepleted and cdSlot and C_ActionBar_GetActionChargeDuration then
                -- 0 charges with a visible slot: the next charge's recharge is the swipe.
                local durObj = C_ActionBar_GetActionChargeDuration(cdSlot)
                if durObj then
                    button.cooldown:SetCooldownFromDurationObject(durObj)
                else
                    button.cooldown:Clear()
                end
                button._cdStart, button._cdDuration = nil, nil
            elseif cdSlot and C_ActionBar_GetActionCooldownDuration then
                local durObj = C_ActionBar_GetActionCooldownDuration(cdSlot)
                if durObj then
                    button.cooldown:SetCooldownFromDurationObject(durObj)
                else
                    button.cooldown:Clear()
                end
                -- Slot is authoritative this tick; force the numeric fallback to
                -- re-apply fresh if/when it next takes over.
                button._cdStart, button._cdDuration = nil, nil
            elseif ciFromNumbers then
                -- Item numbers: re-apply only when the timing changes, so
                -- the swipe set while the slot existed continues across the modifier
                -- transition instead of being rebuilt (and restarted) every tick.
                if button._cdStart ~= ci.startTime or button._cdDuration ~= ci.duration then
                    if C_DurationUtil_CreateDuration then
                        local durObj = C_DurationUtil_CreateDuration()
                        if durObj then
                            durObj:SetTimeFromStart(ci.startTime, ci.duration, ci.modRate)
                            button.cooldown:SetCooldownFromDurationObject(durObj)
                        end
                    end
                    button._cdStart, button._cdDuration = ci.startTime, ci.duration
                end
            elseif cooldownID and C_Spell_GetSpellCooldownDuration then
                local ok, durObj = pcall(C_Spell_GetSpellCooldownDuration, cooldownID)
                if ok and durObj then button.cooldown:SetCooldownFromDurationObject(durObj) end
                button._cdStart, button._cdDuration = nil, nil
            else
                button.cooldown:Clear()
                button._cdStart, button._cdDuration = nil, nil
            end
        else
            -- A pure GCD window lands here on icons without a direct slot: the ignore-GCD
            -- guard above dropped their cooldown info, and macro-driven slots are never
            -- "direct" (their resolved spell changes with modifiers). isActive itself is also
            -- true under the GCD, so it cannot tell the two apart. IsSpellOnGCD (NeverSecret)
            -- gates rendering the GCD from the spell's own duration object instead
            -- of clearing - so macro/off-bar icons keep the GCD sweep.
            -- The global GCD state is read once per frame; while it is known idle no icon
            -- can be on it, so the per-spell query is skipped (nil = unknown: ask the spell).
            local gcdShown = false
            if cooldownID and C_Spell_GetSpellCooldownDuration
               and BlizzardAPI.IsSpellOnGCD and MayBeOnGCD()
               and BlizzardAPI.IsSpellOnGCD(cooldownID) then
                local ok, durObj = pcall(C_Spell_GetSpellCooldownDuration, cooldownID)
                if ok and durObj then
                    button.cooldown:SetCooldownFromDurationObject(durObj)
                    gcdShown = true
                end
            end
            -- Not on a real cooldown: an icon held back by something with a timer (queue
            -- holds for queue icons, self-lockouts for any icon) draws that time left. One
            -- passthrough for every surface; see AuraClock for the source ladder.
            button._cdStart, button._cdDuration = nil, nil
            if AuraClock then
                AuraClock.Apply(button, id, button.showsAuraClock == true, gcdShown)
            elseif not gcdShown then
                button.cooldown:Clear()
            end
        end

        -- Charge cooldown edge ring (only while charges remain - at 0 charges the
        -- recharge is shown as the main swipe above to match the action bar).
        if showCharge and not chargeDepleted and button.chargeCooldown then
            local chargeDurObj
            if cdSlot and C_ActionBar_GetActionChargeDuration then
                chargeDurObj = C_ActionBar_GetActionChargeDuration(cdSlot)
            elseif cooldownID and C_Spell_GetSpellChargeDuration then
                local ok, result = pcall(C_Spell_GetSpellChargeDuration, cooldownID)
                if ok then chargeDurObj = result end
            end
            if chargeDurObj then
                button.chargeCooldown:SetCooldownFromDurationObject(chargeDurObj)
            else
                button.chargeCooldown:Clear()
            end
        elseif button.chargeCooldown then
            button.chargeCooldown:Clear()
        end
    end

    -- Apply charge / item count / empower-stage text.
    if button.chargeText then
        if empowerText then
            button.chargeText:SetText(empowerText)
        elseif isItem then
            local count = C_Item.GetItemCount(id)
            button.chargeText:SetText(count and count > 1 and count or "")
        else
            -- Pass-through only: chargeText is a secret string in combat (see above).
            button.chargeText:SetText(chargeText)
        end
        button.chargeText:Show()
    end
end

local isInCombat = false
local isChanneling = false
local channelSpellID = nil  -- Override spellID (for fill animation matching)
local isCasting = false
local castSpellID = nil  -- Override spellID (for cast-fill matching)
local CHANNEL_EARLY_UNGREY = 0.1  -- Stop greying out 100ms before channel/cast ends
local hotkeysDirty = true
local lastInteraction = nil     -- what ApplyInteractionMode last applied (mode, combat, Edit Mode, tooltips)
local iconMouseLevel = "full"   -- what it gives every visible panel icon
local lastFrameState = {
    shouldShow = false,
    spellCount = 0,
}

-- Swipe animates smoothly once set; no need to update every frame.
local lastCooldownUpdate = 0
local COOLDOWN_UPDATE_INTERVAL = UIFrameFactory.COOLDOWN_UPDATE_INTERVAL
local USABILITY_UPDATE_INTERVAL = UIFrameFactory.USABILITY_UPDATE_INTERVAL
local QUEUED_DIM = 0.6   -- icon brightness while a next-swing ability waits for its swing

-- ── Visual state constants (returned by ResolveVisualState, consumed by ApplyVisualState) ──
local VS_GREYED        = 1  -- channeling/casting a different spell (full desat)
local VS_NO_RESOURCES  = 2  -- usable but not enough resources (blue tint)
local VS_NORMAL        = 3  -- ready and usable
local VS_ACTIVE_CAST   = 4  -- this spell is currently being cast/channeled
local VS_UNAVAILABLE   = 5  -- on cooldown or wrong form (gray desat)
-- Out of range is NOT an icon state: like the stock action bar, only the hotkey text
-- carries it (red), so the icon colour keeps meaning usability alone.

-- Defensive icons reuse the VS_* states/ApplyVisualState; WAITING is the one
-- defensive-only state (held-back emergency heal), painted by hand and kept
-- outside ApplyVisualState's range so leaving it always forces a repaint.
local VS_WAITING = 8

-- ─────────────────────────────────────────────────────────────────────────────
-- Shared DPS icon helpers (used by both UIRenderer and UINameplateOverlay)
-- ─────────────────────────────────────────────────────────────────────────────

--- Check whether a spell is confirmed out of range (fail-open: only a definite false).
--- @param spellID number
--- @param directSlot number|false|nil  Direct bar slot when the caller already resolved it
---   (false = resolved, none). nil: a spell resolves its own through AbilityInRange.
--- @param isItemEntry boolean|nil
--- @return boolean isOutOfRange
local function CheckSpellRange(spellID, directSlot, isItemEntry)
    if isItemEntry then return BlizzardAPI.ActionInRange(directSlot) == false end
    -- AbilityInRange reads melee-swing spells by spell range before it looks at any slot.
    if directSlot == nil or BlizzardAPI.IsMeleeSwingSpell(spellID) then
        return BlizzardAPI.AbilityInRange(spellID) == false
    end
    -- Slot in hand: AbilityInRange's own order (button verdict, else spell range) without
    -- resolving the slot a second time.
    local inRange = BlizzardAPI.ActionInRange(directSlot)
    if inRange == nil then inRange = BlizzardAPI.SpellInRange(spellID) end
    return inRange == false
end

--- Update hotkey text color based on out-of-range state (stock action-bar style: the text
--- goes red; an empty hotkey becomes the RANGE_INDICATOR dot while out of range).
--- @param icon table  Icon button with .hotkeyText and .lastOutOfRange
--- @param isOutOfRange boolean
--- @param hotkeyColor table|nil  {r,g,b,a} from profile hotkey color
local function UpdateRangeHotkeyColor(icon, isOutOfRange, hotkeyColor)
    local text = icon.hotkeyText:GetText() or ""
    if not icon.hotkeyShown or not icon.cachedHotkey or icon.cachedHotkey == "" then
        local want = isOutOfRange and RANGE_INDICATOR or ""
        if text ~= want then icon.hotkeyText:SetText(want) end
    end
    if icon.lastOutOfRange == isOutOfRange then return end
    if isOutOfRange then
        icon.hotkeyText:SetTextColor(1, 0, 0, 1)
    else
        local c = hotkeyColor
        icon.hotkeyText:SetTextColor((c and c.r) or 1, (c and c.g) or 1, (c and c.b) or 1, (c and c.a) or 1)
    end
    icon.lastOutOfRange = isOutOfRange
end

--- The game's Edit Mode is open and the panel can be placed: never in combat.
local function EditingPanel()
    return UIFrameFactory.IsEditMode() and not (isInCombat or InCombatLockdown())
end

--- Fade a frame out, or hide it outright when it has no fade animation.
local function FadeOutOrHide(frame)
    if frame.fadeIn then frame.fadeIn:Stop() end
    if frame.fadeOut then frame.fadeOut:Play() else frame:Hide() end
end

--- Check if spellID matches targetID directly or via BlizzardAPI.GetDisplaySpellID.
--- @param spellID number  Spell to test
--- @param targetID number  Active cast/channel spell
--- @return boolean
local function MatchesSpellOrOverride(spellID, targetID)
    if spellID == targetID then return true end
    if BlizzardAPI and BlizzardAPI.GetDisplaySpellID then
        local displayID = BlizzardAPI.GetDisplaySpellID(spellID)
        return displayID and displayID == targetID
    end
    return false
end

--- Determine whether this icon's spell matches the current cast/channel.
--- @return boolean isChanneledSpell, boolean isCastedSpell
local function MatchActiveCast(spellID, isChanneling, channelSpellID, isCasting, castSpellID)
    local isChanneledSpell = (isChanneling and channelSpellID and MatchesSpellOrOverride(spellID, channelSpellID)) or false
    local isCastedSpell    = (isCasting    and castSpellID    and MatchesSpellOrOverride(spellID, castSpellID))    or false
    return isChanneledSpell, isCastedSpell
end

--- Resolve player cast/channel state for grey-out logic.
--- Returns: isChanneling, channelSpellID, isCasting, castSpellID
--- @param defIcons table|nil  the surface's defensive icons, for the eating case below
local function ResolvePlayerCastState(profile, defIcons)
    local isChanneling = false
    local channelSpellID = nil
    local isCasting = false
    local castSpellID = nil

    -- Grey out all icons while casting or channeling (optional, gated by profile toggle),
    -- releasing CHANNEL_EARLY_UNGREY before the end. Read from the player's own cast info,
    -- which is plain in combat - NOT from PlayerCastingBarFrame: an addon that replaces the
    -- player cast bar strips its events, freezing its casting/channeling fields for good,
    -- and its .value counts UP for a cast, so "value < 0.1" released at a cast's START.
    -- Empowers report through UnitChannelInfo but grey as a cast (as the cast bar treats
    -- them), with the hold at the final stage counted in. The same read names the spell,
    -- which stays in full color. A secret value (not seen for the player's own cast) keeps
    -- the grey without the early release or the full-color spell.
    if profile.greyOutWhileCasting ~= false then
        local _, _, _, _, endMs, _, _, spellID, isEmpowered = UnitChannelInfo("player")
        local asCast = isEmpowered
        if not endMs then
            _, _, _, _, endMs, _, _, _, spellID = UnitCastingInfo("player")
            asCast = true
        end
        if endMs then
            local greying = true
            if not BlizzardAPI.IsSecretValue(endMs) then
                if isEmpowered and GetUnitEmpowerHoldAtMaxTime then
                    endMs = endMs + (GetUnitEmpowerHoldAtMaxTime("player") or 0)
                end
                greying = endMs / 1000 - GetTime() >= CHANNEL_EARLY_UNGREY
            end
            if BlizzardAPI.IsSecretValue(spellID) then spellID = nil end
            if asCast then
                isCasting, castSpellID = greying, spellID
            else
                isChanneling, channelSpellID = greying, spellID
            end
        end
    end

    -- Eating is aura-based, NOT a spell channel (no cast bar, no UnitChannelInfo), and uses a
    -- generic "Food" aura distinct from the food's on-use spell. While it's granting the buff,
    -- treat the shown food buff icon as the channel target so the queue greys out and it shows
    -- the fill. Ends when Well Fed lands (~10s), not when the meal does - same window the fill
    -- sweep runs to, so the grey-out lifts exactly as the sweep completes. Lives here so both
    -- surfaces get it (the overlay used to call the plain resolver and never greyed for food).
    -- The shown food icon is found first (field reads): the eating probe fetches the player's
    -- aura list, and its answer only matters while such an icon is on screen.
    if not isChanneling and not isCasting and defIcons and profile.greyOutWhileCasting ~= false
            and SpellDB and SpellDB.IsEatingForBuff and SpellDB.GetPrecombatBuffCategory then
        for _, dicon in ipairs(defIcons) do
            if dicon:IsShown() and dicon.isItem and dicon.itemCastSpellID
                    and SpellDB.GetPrecombatBuffCategory(dicon.itemID) == "food" then
                -- A food offered beside a running drink is not what is being consumed.
                local PE = LibStub("JustAC-PrecombatEngine", true)
                if SpellDB.IsEatingForBuff()
                    and not (PE and PE.IsComboRecovery and PE.IsComboRecovery(dicon.itemID)) then
                    isChanneling = true
                    channelSpellID = dicon.itemCastSpellID
                end
                break
            end
        end
    end

    return isChanneling, channelSpellID, isCasting, castSpellID
end

-- WoW Forever tints out of combat too, so the queue dims exactly when the action bar does (a rage
-- class sits at 0 out of combat and its whole bar reads unaffordable). Retail keeps combat only.
local TINT_OUT_OF_COMBAT = SpellDB and SpellDB.IsForever and SpellDB.IsForever() or false

--- Resolve the visual state for a DPS icon.
--- States: VS_GREYED=1 (channeling other), VS_NO_RESOURCES=2 (blue), VS_NORMAL=3,
--- VS_ACTIVE_CAST=4 (current cast/channel), VS_UNAVAILABLE=5 (gray desat),
--- Out of range never reaches the icon - the hotkey text carries it (UpdateRangeHotkeyColor).
--- @param icon table  Icon button (caches cachedIsUsable/cachedNotEnoughResources)
--- @param spellID number
--- @param isChanneledSpell boolean
--- @param isCastedSpell boolean
--- @param isChanneling boolean
--- @param isCasting boolean
--- @param showStateTint boolean  "State Tint" setting (gray desat for unavailable)
--- @param inCombat boolean
--- @param directSlot number|nil  Action bar slot for slot-based usability
--- @param currentTime number|nil  GetTime() of this pass
--- @return number visualState
local function ResolveVisualState(icon, spellID, isChanneledSpell, isCastedSpell,
                                  isChanneling, isCasting,
                                  showStateTint, inCombat, directSlot, currentTime)
    if isChanneledSpell or isCastedSpell then
        return VS_ACTIVE_CAST
    elseif isChanneling or isCasting then
        return VS_GREYED
    elseif inCombat or TINT_OUT_OF_COMBAT then
        local now = currentTime or GetTime()
        local shouldRefreshUsability = icon.cachedIsUsable == nil
            or icon.cachedNotEnoughResources == nil
            or not icon.lastUsabilityCheck
            or (now - icon.lastUsabilityCheck) >= USABILITY_UPDATE_INTERVAL

        if shouldRefreshUsability then
            -- Usability check: prefer slot-based (NeverSecret), fallback to spell API
            if directSlot and C_ActionBar_IsUsableAction then
                icon.cachedIsUsable, icon.cachedNotEnoughResources = C_ActionBar_IsUsableAction(directSlot)
            elseif spellID < 0 then
                -- An item entry (-itemID) with no direct bar slot: there is no spell to ask
                -- about. Drawn usable, as a slotless item is on the defensive icons.
                icon.cachedIsUsable, icon.cachedNotEnoughResources = true, false
            else
                icon.cachedIsUsable, icon.cachedNotEnoughResources = BlizzardAPI.IsSpellUsable(spellID)
            end
            icon.lastUsabilityCheck = now
        end

        if not icon.cachedIsUsable then
            if icon.cachedNotEnoughResources then
                return VS_NO_RESOURCES   -- not enough resources → blue tint
            elseif showStateTint then
                return VS_UNAVAILABLE    -- on CD / wrong form → gray desat
            end
        end
    end
    return VS_NORMAL
end

--- Apply visual state colors/desaturation to an icon.
--- @param icon table  Icon button
--- @param visualState number  1-5
--- @param baseDesaturation number  Position-based desaturation
local function ApplyVisualState(icon, visualState, baseDesaturation)
    local iconTexture = icon.iconTexture
    -- Skip redundant GPU calls when state + desaturation haven't changed and
    -- we're not in a channel/cast frame (which requires per-frame sync).
    local prevState = icon.lastVisualState
    local prevDesat = icon.lastBaseDesaturation
    local changed = (prevState ~= visualState) or (prevDesat ~= baseDesaturation)
    if visualState == VS_ACTIVE_CAST then
        if changed then iconTexture:SetDesaturation(baseDesaturation) end
        iconTexture:SetVertexColor(1, 1, 1)
    elseif visualState == VS_GREYED then
        if prevState ~= VS_GREYED then iconTexture:SetDesaturation(1.0) end
        iconTexture:SetVertexColor(1, 1, 1)
    elseif visualState == VS_NO_RESOURCES then
        if prevState ~= VS_NO_RESOURCES then iconTexture:SetDesaturation(0) end
        iconTexture:SetVertexColor(0.4, 0.4, 1.0)
    elseif visualState == VS_UNAVAILABLE then
        if prevState ~= VS_UNAVAILABLE then iconTexture:SetDesaturation(0.8) end
        iconTexture:SetVertexColor(0.4, 0.4, 0.4)
    else  -- VS_NORMAL
        if changed then
            iconTexture:SetDesaturation(baseDesaturation)
            iconTexture:SetVertexColor(1, 1, 1)
        end
    end
    icon.lastVisualState = visualState
    icon.lastBaseDesaturation = baseDesaturation
end

--- Show or hide the casting highlight overlay.
--- @param icon table  Icon button with .castingHighlight and .castingHighlightShown
--- @param showCastingHighlight boolean  Casting Feedback toggle (greyOutWhileCasting)
--- @param spellID number
--- @param isChanneledSpell boolean
--- @param isCastedSpell boolean
local function UpdateCastingHighlight(icon, showCastingHighlight, spellID, isChanneledSpell, isCastedSpell)
    if showCastingHighlight and icon.castingHighlight then
        local wantHighlight = (isChanneledSpell or isCastedSpell)
            or (C_Spell_IsCurrentSpell and C_Spell_IsCurrentSpell(spellID))
        if wantHighlight and not icon.castingHighlightShown then
            icon.castingHighlight:Show()
            icon.castingHighlightShown = true
        elseif not wantHighlight and icon.castingHighlightShown then
            icon.castingHighlight:Hide()
            icon.castingHighlightShown = false
        end
    elseif icon.castingHighlightShown and icon.castingHighlight then
        icon.castingHighlight:Hide()
        icon.castingHighlightShown = false
    end
end

--- Reset all per-icon state fields when an icon slot becomes empty.
--- @param icon table  Icon button
local function ClearIconState(icon)
    icon.spellID = nil
    icon.isItem = nil
    icon.itemID = nil
    icon.itemCastSpellID = nil
    icon.iconTexture:Hide()
    -- A fill left running over an emptied slot animated on, and its flag then made the
    -- next channeling occupant skip StartChannelFill.
    if icon._hasChannelFill and UIAnimations then UIAnimations.StopChannelFill(icon) end
    if icon.SwingBar and UIAnimations then UIAnimations.HideSwingBar(icon) end
    if icon.OffSwingBar and UIAnimations then UIAnimations.HideSwingBar(icon, true) end
    if icon._queuedMarkShown and UIAnimations then UIAnimations.HideQueuedMark(icon) end
    if icon.cooldown then icon.cooldown:Clear(); icon.cooldown:Hide() end
    if icon.chargeCooldown then icon.chargeCooldown:Clear(); icon.chargeCooldown:Hide() end
    if icon.centerText then icon.centerText:Hide() end
    if icon.chargeText then icon.chargeText:Hide() end
    icon._lastCooldownID       = nil
    icon.castingHighlightShown = false
    icon.cachedHotkey          = nil
    icon.cachedIsUsable        = nil
    icon.cachedNotEnoughResources = nil
    icon.lastUsabilityCheck    = nil
    icon.isWaitingSpell        = nil
    icon.isWaitFor             = nil
    icon.isFlank               = nil
    -- The "drag" tag, its shade and the other-form key: nothing is in the slot to place.
    UIRenderer.UpdatePresenceBadge(icon, false)
    icon.lastOutOfRange        = nil
    icon.lastVisualState       = nil
    icon.lastBaseDesaturation  = nil
    icon.normalizedHotkey      = nil
    icon.lastSpellSetTime      = nil
    icon.lastRenderedGlow      = nil
    icon.pendingGlowState      = nil
    icon.pendingGlowTime       = nil
    if icon.castingHighlight then
        icon.castingHighlight:Hide()
    end
    if icon.cueDot then
        icon.cueDot:Hide()
        icon._cueDotKey = nil   -- force a repaint when this pooled icon is reused
    end
    if icon.breaksForm then
        icon.breaksForm = nil
        icon.formWarning:Hide()
    end
    if UIAnimations then UIAnimations.StopAllGlows(icon) end
    icon.hotkeyText:SetText("")
    icon.hotkeyText:SetAlpha(1)
    icon.hotkeyEmphasisAlpha = 1
    icon.hotkeyHeld = nil
    HideEmphasisGlow(icon)
end

-- Stale atlas markup can appear if cached hotkeys survive a binding change.
function UIRenderer.InvalidateHotkeyCache()
    hotkeysDirty = true
    local addon = BlizzardAPI.GetAddon()
    if not addon then return end
    if addon.spellIcons then
        for i = 1, #addon.spellIcons do
            local icon = addon.spellIcons[i]
            if icon then
                icon.cachedHotkey = nil
            end
        end
    end
    if addon.maintenanceIcon then addon.maintenanceIcon.cachedHotkey = nil end
end

--------------------------------------------------------------------------------
-- Unified defensive glow arbitration. The full rebuild and the per-frame visual
-- pass BOTH funnel through here so they can never disagree (two writers with
-- different rules was the source of glow flicker/stutter).
-- Priority: proc (an urgent low-health heal counts as one) > critical preparation >
-- pre-combat violet > marching ants > none (ComputeDefensiveGlowState) - a procced OOC heal
-- keeps its proc animation, per design.
-- Turning a glow ON is immediate (procs must feel instant). Turning OFF or
-- downgrading must hold stable for GLOW_SETTLE_TIME: ability casts trigger full
-- rebuilds whose momentary proc-state flaps must not blink the glow.
--------------------------------------------------------------------------------
local GLOW_SETTLE_TIME = 0.3
local function ApplyDefensiveGlow(icon, want, isInCombat, immediate)
    local have = icon.appliedDefGlowState
    if want == have then
        icon.pendingDefGlowState = nil
        return
    end
    -- From "none" is turning a glow ON: immediate, per the rule above. Debouncing it
    -- cost a second render tick (an idle tick out of combat) on every glow onset.
    if not immediate and have ~= nil and have ~= "none" and have ~= "preparation"
       and want ~= "proc" and want ~= "preparation" then
        local now = GetTime()
        if icon.pendingDefGlowState ~= want then
            icon.pendingDefGlowState = want
            icon.pendingDefGlowTime = now
            return
        elseif now - (icon.pendingDefGlowTime or 0) < GLOW_SETTLE_TIME then
            return
        end
    end
    icon.pendingDefGlowState = nil
    if have == "proc" then
        UIAnimations.HideProcGlow(icon)
    elseif have == "marching" then
        UIAnimations.StopDefensiveGlow(icon)
    elseif have == "precombat" then
        UIAnimations.StopPrecombatGlow(icon)
    elseif have == "preparation" then
        UIAnimations.HidePreparationGlow(icon)
    else
        -- Unknown starting state (fresh icon, combat-transition reset): clear all
        UIAnimations.HideProcGlow(icon)
        UIAnimations.StopDefensiveGlow(icon)
        UIAnimations.StopPrecombatGlow(icon)
        UIAnimations.HidePreparationGlow(icon)
    end
    if want == "proc" then
        -- Always animated (even OOC): a procced heal is the preferred top-up
        UIAnimations.ShowProcGlow(icon, true)
    elseif want == "marching" then
        UIAnimations.StartDefensiveGlow(icon, isInCombat)
    elseif want == "precombat" then
        UIAnimations.StartPrecombatGlow(icon, isInCombat)
    elseif want == "preparation" then
        UIAnimations.ShowPreparationGlow(icon)
    end
    icon.appliedDefGlowState = want
end

-- The out-of-combat loop idles at 0.25s ticks, so a glow waiting on a cooldown would light
-- up to a tick late. Wake the loop at the moment the cooldown ends instead - once
-- per cooldown (keyed on its end time). Out of combat the timer reads plain.
local function WakeWhenReady(icon, spellID)
    local ok, cd = pcall(C_Spell.GetSpellCooldown, spellID)
    local s, d = ok and cd and cd.startTime, ok and cd and cd.duration
    if not s or not d or (issecretvalue and (issecretvalue(s) or issecretvalue(d))) or d <= 0 then return end
    local endsAt = s + d
    if icon.readyWakeAt == endsAt then return end
    icon.readyWakeAt = endsAt
    C_Timer.After(math.max(0, endsAt - GetTime()) + 0.02, function()
        local addon = BlizzardAPI.GetAddon()
        if addon and addon.ForceUpdate then addon:ForceUpdate() end
    end)
end

local function IsUrgentPreparation(spellID)
    local PE = LibStub("JustAC-PrecombatEngine", true)
    return PE and PE.ShouldEmphasizePreparation and PE.ShouldEmphasizePreparation(spellID) == true
end

local function IsUrgentPlayerHeal(icon)
    if not icon.defShowGlow or icon.isItem or icon.isPrecombatBuff then return false end
    local id = icon.currentID or icon.spellID
    if not id or not SpellDB or not SpellDB.IsHealingSpell(id) then return false end
    local below, healthSource = BlizzardAPI.IsUnitHealthBelow("player", 50)
    local source = "low-health"
    if healthSource == "vignette" then source = "low-health-fallback" end
    if below ~= true then return false end
    local DE = LibStub("JustAC-DefensiveEngine", true)
    local addon = BlizzardAPI.GetAddon()
    local list = DE and addon and DE.GetClassSpellList(addon, "defensiveSpells")
    local personal = false
    if list then
        for _, spellID in ipairs(list) do
            if spellID == id or BlizzardAPI.GetDisplaySpellID(spellID) == id then
                personal = true
                break
            end
        end
    end
    if not personal or not BlizzardAPI.IsSpellReady(id) then return false end
    if BlizzardAPI.IsSpellUsable(id, false) == true then return source end
    return false
end

-- The one glow-priority rule, computed from icon state both paths maintain.
local function ComputeDefensiveGlowState(icon, isProc)
    icon.defGlowReason = "none"
    if icon.isWaiting then return "none" end
    local mode = icon.defGlowMode or "all"
    if isProc and (mode == "all" or mode == "procOnly") then
        -- A procced HEAL only glows while there is something to heal: at full
        -- health with nobody low, the "press me" burst is noise (field report:
        -- Clearcasting's free Regrowth bursting gold between pulls).
        -- IsHealingUnneeded is true only on a CERTAIN answer, so any doubt
        -- keeps the glow - failing toward the cue, never toward hiding one.
        -- The same gate orders the defensive list (DefensiveEngine), so glow
        -- and position can't disagree. Non-heal procs are untouched.
        local id = icon.currentID or icon.spellID
        if id and SpellDB and SpellDB.IsHealingSpell and SpellDB.IsHealingSpell(id)
            and BlizzardAPI.IsHealingUnneeded and BlizzardAPI.IsHealingUnneeded() then
            -- fall through: the icon keeps precombat/marching eligibility
        else
            icon.defGlowReason = "proc"
            return "proc"
        end
    end
    if mode == "all" or mode == "primaryOnly" then
        local urgent = IsUrgentPlayerHeal(icon)
        if urgent then
            icon.defGlowReason = urgent
            return "proc"
        end
    end
    if icon.isPrecombatBuff then
        -- Not affordable or not usable right now: the icon is dimmed, and a glow would contradict it.
        if icon.cachedDefUsable == false then return "none" end
        if (mode == "all" or mode == "primaryOnly" or mode == "procOnly") and not icon.isItem
           and IsUrgentPreparation(icon.spellID) then
            icon.defGlowReason = "critical-preparation"
            return "preparation"
        end
        -- A "use me" glow on a spell still cooling down is wrong: the swipe says
        -- wait, the glow lights when it is ready (the stealth reminder rides this).
        -- Out of combat only, where cooldowns read plain.
        if icon.spellID and BlizzardAPI.IsSpellReady and not BlizzardAPI.IsSpellReady(icon.spellID) then
            WakeWhenReady(icon, icon.spellID)
            return "none"
        end
        icon.defGlowReason = "precombat"
        return "precombat"
    end
    if icon.defShowGlow and (mode == "all" or mode == "primaryOnly") then
        icon.defGlowReason = "primary"
        return "marching"
    end
    return "none"
end

-- Per-frame defensive visual state: channeling, usability, cooldown tinting.
-- skipGlow: the caller arbitrates the glow itself right after (ShowDefensiveIcon).
function UIRenderer.UpdateDefensiveVisualState(defensiveIcon, forceCheck, skipGlow)
    if not defensiveIcon or not defensiveIcon.iconTexture then return end

    local id = defensiveIcon.currentID
    if not id then return end

    -- Held-back emergency heal (above the low-health threshold with "hide until low" on):
    -- shown desaturated with a WAIT tag instead of removed. Skip the usual usability/
    -- cooldown/channel tinting - the WAIT state is intentional and fixed until it lights up.
    if defensiveIcon.isWaiting then
        if defensiveIcon.lastVisualState ~= VS_WAITING then
            defensiveIcon.iconTexture:SetDesaturation(1.0)
            defensiveIcon.iconTexture:SetVertexColor(0.5, 0.5, 0.5)
            defensiveIcon.lastVisualState = VS_WAITING
        end
        return
    end

    -- Items use itemCastSpellID for channel/cast matching.
    local defID = defensiveIcon.isItem and defensiveIcon.itemCastSpellID or id
    local isDefActiveSpell = false
    if defID then
        local isChanneledSpell, isCastedSpell = MatchActiveCast(defID, isChanneling, channelSpellID, isCasting, castSpellID)
        isDefActiveSpell = isChanneledSpell or isCastedSpell
    end

    local isGreyingOut = (isChanneling or isCasting) and not isDefActiveSpell
    local defVisualState = isGreyingOut and VS_GREYED or VS_NORMAL
    if isDefActiveSpell then defVisualState = VS_ACTIVE_CAST end

    local now = GetTime()
    if forceCheck or (now - (defensiveIcon.lastDefUsableCheck or 0)) >= COOLDOWN_UPDATE_INTERVAL then
        defensiveIcon.lastDefUsableCheck = now
        if defensiveIcon.isItem then
            local itemSlot
            if id and ActionBarScanner and ActionBarScanner.GetDirectSlotForItem then
                itemSlot = ActionBarScanner.GetDirectSlotForItem(id)
            end
            if itemSlot and C_ActionBar_IsUsableAction then
                local slotUsable, slotNoMana = C_ActionBar_IsUsableAction(itemSlot)
                if not BlizzardAPI.IsSecretValue(slotUsable) and not BlizzardAPI.IsSecretValue(slotNoMana) then
                    defensiveIcon.cachedDefUsable = slotUsable or false
                    defensiveIcon.cachedDefNoResource = slotNoMana or false
                else
                    defensiveIcon.cachedDefUsable = true
                    defensiveIcon.cachedDefNoResource = false
                end
            else
                defensiveIcon.cachedDefUsable = true
                defensiveIcon.cachedDefNoResource = false
            end
        else
            defensiveIcon.cachedDefUsable, defensiveIcon.cachedDefNoResource = BlizzardAPI.IsSpellUsable(id)
        end
    end

    if defVisualState ~= VS_GREYED and not defensiveIcon.cachedDefUsable then
        if defensiveIcon.cachedDefNoResource then
            defVisualState = VS_NO_RESOURCES
        else
            defVisualState = VS_UNAVAILABLE
        end
    end

    ApplyVisualState(defensiveIcon, defVisualState, 0)

    -- Fill sweep while this item is the active channel - including the synthetic "eating"
    -- channel we derive from a food's on-use aura above (StartChannelFill falls back to that
    -- aura's timing when there's no real UnitChannelInfo).
    if isDefActiveSpell and isChanneling then
        if not defensiveIcon._hasChannelFill and UIAnimations then
            UIAnimations.StartChannelFill(defensiveIcon)
        end
    elseif defensiveIcon._hasChannelFill and UIAnimations then
        UIAnimations.StopChannelFill(defensiveIcon)
    end

    -- Per-frame glow re-evaluation through the unified arbiter (same rule and
    -- settle-time as the full rebuild - the two can never disagree).
    if UIAnimations and not skipGlow then
        local procCheckID = defensiveIcon.isItem and defensiveIcon.itemCastSpellID or id
        local isProc = procCheckID and BlizzardAPI.IsSpellProcced(procCheckID) or false
        ApplyDefensiveGlow(defensiveIcon,
            ComputeDefensiveGlowState(defensiveIcon, isProc), isInCombat)
    end
end

-- Combat-safe visibility toggle for defensive icons. When the main frame is anchored to
-- Blizzard's TargetFrame (Target Frame anchoring), the attached icons join its protected
-- anchor family, so calling the protected frame Show()/Hide() on them in combat is blocked
-- ("AddOn 'JustAC' tried to call the protected function 'Button:Hide()'"). SetAlpha is never
-- protected: drive visibility with alpha and keep the frame Shown so alpha stays authoritative
-- (a Hidden frame can't be revealed by alpha alone). The protected Show() is only reconciled
-- out of combat; the parent main frame still hides the whole cluster when the HUD is hidden.
-- A hidden icon stays Shown at alpha 0, so its mouse is turned off with it: an invisible square
-- beside the queue must not take clicks meant for the game world.
-- Nameplate-overlay icons are exempt: they anchor to non-protected nameplates and are
-- Hidden on target loss (UpdateAnchor), so their Show() is combat-safe and must not
-- wait for OOC or they stay invisible for the rest of combat.

--- How much of the mouse a panel frame takes: "full" (hover, clicks, drag), "hover" (tooltip
--- only; clicks reach the game world, as on Blizzard's own cooldown icons) or "off".
--- A frame anchored to a protected one (docked to the target frame) refuses this in combat; its
--- level is left unstamped, so the pass that runs when combat ends applies it.
local function SetMouse(frame, level)
    if not frame or frame.isOverlayIcon or frame._mouseLevel == level then return end
    if InCombatLockdown() and frame:IsProtected() then return end
    frame:SetMouseClickEnabled(level == "full")
    frame:SetMouseMotionEnabled(level ~= "off")
    frame._mouseLevel = level
end

local function SetDefensiveIconVisible(defensiveIcon, visible)
    if not defensiveIcon:IsShown() and (defensiveIcon.isOverlayIcon or not InCombatLockdown()) then
        defensiveIcon:Show()
    end
    defensiveIcon:SetAlpha(visible and 1 or 0)
    -- Plain mirror of the alpha: IsShown() stays true for an alpha-hidden slot, so it
    -- cannot tell HideDefensiveIcon whether there is anything left to clear.
    defensiveIcon._defVisible = visible and true or false
    SetMouse(defensiveIcon, visible and iconMouseLevel or "off")
end

local function IsOffGCDSpell(spellID)
    return BlizzardAPI and BlizzardAPI.IsOffGCDSpell and BlizzardAPI.IsOffGCDSpell(spellID) or false
end

--- Does the move-cast marker show: can the spell be cast while moving right now (shared rule:
--- SpellDB)? On WoW Forever only ranged abilities and spells carry it, never a melee ability. It
--- tells a caster which ones work on the run and which ones a hit cannot push back.
local function IsMoveCastableNow(spellID, spellInfo)
    if not SpellDB or SpellDB.IsMoveCastableNow(spellID, spellInfo) ~= true then return false end
    if not SpellDB.IsForever() or not SpellQueue._IsMeleeReach(spellID) then return true end
    return SpellDB.IsCloseSpell(spellID)
end

--- Move-cast marker setting: the explicit profile toggle, or the auto default
--- (SpellDB.MoveCuesByDefault) when the player has never set it. Shared so the
--- defensive path resolves the default identically to the queue's ctx builder.
local function MoveCastDotEnabled(profile)
    local v = profile and profile.showMoveCastDot
    if v ~= nil then return v end
    return (SpellDB and SpellDB.MoveCuesByDefault and SpellDB.MoveCuesByDefault()) or false
end

-- Cue-dot colours. FULLY SATURATED on purpose: this is a small solid disc drawn over arbitrary
-- spell art, so maximum chroma is what keeps it findable (unlike a glow tint, where full chroma
-- flattens the flipbook). Azure and amber differ in hue AND brightness, so the split disc stays
-- readable at icon size and for colour-blind players.
local CUE_MOVECAST = { r = 0.10, g = 0.80, b = 1.00 }   -- azure: movement
local CUE_OFFGCD   = { r = 1.00, g = 0.72, b = 0.10 }   -- amber: free cast

--- Paint the shared cue dot. Shared by the defensive and queue paths so a cue means the same
--- thing on every surface. Colours are only re-applied when the ACTIVE SET changes, so the
--- pulse animation is never restarted mid-flight by a redundant repaint.
local function ApplyCueDot(icon, moveCast, offGcd)
    local dot = icon and icon.cueDot
    if not dot then return end
    moveCast, offGcd = moveCast and true or false, offGcd and true or false

    local key = (moveCast and "M" or "") .. (offGcd and "G" or "")
    if key == icon._cueDotKey then return end
    icon._cueDotKey = key

    if key == "" then
        dot:Hide()
        return
    end

    -- Fixed order (move-cast left, off-GCD right); with one cue both halves take the same
    -- colour, so it reads as a solid dot.
    local a = moveCast and CUE_MOVECAST or CUE_OFFGCD
    local b = offGcd and CUE_OFFGCD or CUE_MOVECAST
    -- Additive stacking is what makes the fill read neon rather than as a tinted grey disc.
    for i = 1, #dot.leftLayers do dot.leftLayers[i]:SetVertexColor(a.r, a.g, a.b, 1) end
    for i = 1, #dot.rightLayers do dot.rightLayers[i]:SetVertexColor(b.r, b.g, b.b, 1) end
    -- Halo takes the first colour; a single-hue halo behind a split disc beats a gradient.
    dot.glowTex:SetVertexColor(a.r, a.g, a.b, 0.75)
    dot:Show()
end

-- Blue: "this mitigation has lapsed, put it back up". The flipbook base is gold and gets
-- desaturated before tinting, so the value has to be vivid to survive as a recognisable
-- blue rather than washing out grey.
local MAINTENANCE_GLOW = UIAnimations.GLOW_COLORS.MAINTENANCE

-- Orange: "the target is in execute range, this is the button". Health is SECRET in combat, so
-- the glow frame is SHOWN and its alpha handed to the engine via the health curve, exactly as
-- the enrage cue hands over its dispel-type alpha: the engine decides whether it is visible.
-- DISPLAY ONLY: the returned alpha is secret and never read, so this cue cannot promote the
-- spell up the queue. SpellQueue's ctxExecute does the ranking job with its own plain answer
-- (the BlizzardAPI.IsUnitHealthBelow gate, or AC picking an execute-gated spell).
local EXECUTE_GLOW = UIAnimations.GLOW_COLORS.EXECUTE
local EXECUTE_GLOW_KEY = "ExecuteGlowFrame"

-- Pet-heal cue threshold, as a 0-1 fraction. User-configurable (Defensives -> Sustain); 50 is
-- the default because it matches what the out-of-combat path used before this moved to the
-- Sustain slot, so an untouched profile behaves exactly as it did.
-- The value IS the curve's step point, and SetAlphaFromHealthBelow caches one curve per
-- distinct fraction - which is why the slider steps in 10s rather than being continuous.
local PET_HEAL_DEFAULT_PCT = 50
local function PetHealFraction(profile)
    local pct = profile and profile.petHealThreshold
    if type(pct) ~= "number" then pct = PET_HEAL_DEFAULT_PCT end
    return pct / 100
end

--- Does the pet actually need the heal? DIRECT threshold gate, so the claim is
--- taken only when the pet is really below the configured percentage instead of
--- being taken always and hidden by engine alpha. Falls back to "provably not at
--- full". Only a positive read
--- claims the slot: when neither read answers (the threshold technique blocked), the pet is
--- not assumed hurt, or the cue would hold the slot whenever a pet is out.
local function PetNeedsHeal(profile)
    if not BlizzardAPI then return false end
    local pct = profile and profile.petHealThreshold
    if type(pct) ~= "number" then pct = PET_HEAL_DEFAULT_PCT end
    if BlizzardAPI.IsUnitHealthBelow then
        local below = BlizzardAPI.IsUnitHealthBelow("pet", pct)
        if below ~= nil then return below end
    end
    return BlizzardAPI.IsUnitFullHealth ~= nil and BlizzardAPI.IsUnitFullHealth("pet") == false
end

-- The health top-off icon used to drive its alpha through a multi-band health curve, so the
-- engine could express "emergency / top off / not needed" without us reading a secret. That
-- machinery is GONE: PrecombatEngine decides from plain answers (readable health, else
-- IsUnitHealthBelow at the top-off threshold) and offers the heal or not. The icon is a plain
-- suggestion again - shown when offered, hidden when not, at normal opacity like every other
-- pre-combat entry. Do not reintroduce a curve here: it made this icon the only defensive
-- one with an engine-owned alpha, which a per-icon opacity sweep in RenderSpellQueue (since
-- removed) fought over (a visible flicker), and its band edges were never verifiable in Lua.

local function ClearExecuteCue(icon)
    if not icon._executeCue then return end
    UIAnimations.HideColoredProcGlow(icon, EXECUTE_GLOW_KEY)
    icon._executeCue = false
end

--- Light the execute cue on an icon showing an HP-gated finisher, while a hostile target is
--- below the execute threshold. No-op for every other spell.
local function ApplyExecuteCue(icon, spellID)
    local isExecute = spellID and SpellDB and SpellDB.GetGate
        and SpellDB.GetGate(spellID) == "execute"
    if not (isExecute and UnitExists("target") and UnitCanAttack("player", "target")) then
        ClearExecuteCue(icon)
        return
    end
    -- Arm the glow once per display; only the alpha curve below needs re-applying
    -- per pass (target can change). Re-arming ran SetScale/Show/IsPlaying every pass.
    if not icon._executeCue then
        UIAnimations.ShowColoredProcGlow(icon, EXECUTE_GLOW_KEY,
            EXECUTE_GLOW.r, EXECUTE_GLOW.g, EXECUTE_GLOW.b)
        icon._executeCue = true
    end
    -- ShowColoredProcGlow leaves the frame at alpha 1; the curve immediately overrides that,
    -- so the glow is only actually visible inside execute range.
    local glow = icon[EXECUTE_GLOW_KEY]
    if not (glow and UIFrameFactory.SetAlphaFromHealthBelow(glow, "target",
            UIFrameFactory.EXECUTE_FRACTION)) then
        -- Technique unavailable on this build: hide it rather than leave a glow stuck on,
        -- which would tell the player "execute now" for the whole fight.
        ClearExecuteCue(icon)
    end
end

local function ApplyMaintenanceGlow(icon, want, color)
    if want == icon._maintGlow and (not want or color == icon._maintGlowColor) then return end
    if icon._maintGlow == "ants" then
        UIAnimations.StopMaintenanceGlow(icon)
    elseif icon._maintGlow == "burst" then
        UIAnimations.HideColoredProcGlow(icon, "maintenanceGlow")
    end
    if want == "ants" then
        UIAnimations.StartMaintenanceGlow(icon, true)
    elseif want == "burst" then
        UIAnimations.ShowColoredProcGlow(icon, "maintenanceGlow", color.r, color.g, color.b)
    end
    icon._maintGlow = want
    icon._maintGlowColor = want and color or nil
end

-- Single teardown for the maintenance slot: three call sites (inactive slot, main-panel
-- cluster hide, nameplate cluster hide) each used to clear a different subset.
local function ClearMaintenanceSlot(icon)
    if not icon then return end
    if UIMaintenanceAura then UIMaintenanceAura.Detach(icon) end
    UIAnimations.HideColoredProcGlow(icon, "maintenanceGlow")
    if icon.hasMaintenanceGlow then UIAnimations.StopMaintenanceGlow(icon) end
    icon:SetAlpha(0)
    icon._defVisible = false
    SetMouse(icon, "off")
    icon._maintShown, icon._maintGlow, icon._maintID, icon.lastVisualState = false, nil, nil, nil
    icon._maintGlowColor = nil
    icon.spellID, icon.currentID, icon.isItem, icon.itemID = nil, nil, false, nil
    icon.maintenanceAuraID = nil
    if icon.chargeText then icon.chargeText:Hide() end
end
UIRenderer.ClearMaintenanceSlot = ClearMaintenanceSlot

--- Resolve a per-surface glow-mode value against the shared master. "shared" is a
--- storage sentinel that matches no mode string, so a site that forgets this resolve
--- silently disables every glow - one owner, consumed by both renderers.
function UIRenderer.ResolveGlowMode(profile, mode)
    if mode == nil or mode == "shared" then
        return (profile and profile.glowMode) or "all"
    end
    return mode
end

-- Lazy module refs (DefensiveEngine loads after this file): resolved once, not per render pass.
local MaintenanceTrackerRef, DefensiveEngineRef, UIHealthBarRef

--- Render the defensive maintenance slot ("position 0" of the defensive queue).
--- The split that makes this work: the SWIPE shows the aura's real remaining time, drawn
--- by the engine from a DurationObject we never read, while our own logic only ever sees
--- the up/down/unknown boolean. So the player gets an exact timer for a value that is
--- secret to the addon.
function UIRenderer.RenderMaintenanceSlot(addon, icon)
    if not icon then return end
    local MT = MaintenanceTrackerRef
    if not MT then
        MT = LibStub("JustAC-MaintenanceTracker", true)
        MaintenanceTrackerRef = MT
    end
    local profile = addon.db and addon.db.profile

    -- Visibility comes from MT.IsSlotActive, the SHARED predicate: the defensive queue builder
    -- excludes this ability using the same call, and if the two disagreed you would get the
    -- icon twice or an ability that vanished from both. Combat-only, and that gates the DISPLAY
    -- only - the tracker keeps binding the aura out of combat, so the slot has a correct timer
    -- from the first second of a pull instead of an empty swipe that fills in late.
    -- CROWD-CONTROL ESCAPE. This is not a sub-feature of upkeep - it is the frame's OTHER use,
    -- and it can claim the slot on its own. Any spec can be held, so it does not require a
    -- maintenance entry or even a tank spec; a caster with upkeep disabled still gets it.
    -- Resolved FIRST because being stunned outranks any upkeep decision, and because the slot
    -- may be live for this reason alone (entry will be nil then).
    -- Offered only when there is something to PRESS: with no counter ready the slot falls back
    -- to upkeep rather than spending itself telling the player they are stuck.
    -- The crowd control's type is documented secret since 12.1.7 (MechanicsFromLoC): unreadable
    -- means no escape is offered.
    local ccSpellID, ccDurObj
    local ccMacro
    if profile and profile.showCCBreak and MT then
        if MT.GetCCBreak then
            local sid, _, durObj = MT.GetCCBreak()
            ccSpellID, ccDurObj = sid, durObj
        end
        -- Macro escape is the fallback for root/snare/slow, where a real breaker spell often
        -- does not exist - prefer a spell breaker when one is ready (it does not drop a druid's
        -- form), else fall back to the player's /cancelform macro.
        if not ccSpellID and MT.GetCCBreakMacro then
            local name, durObj = MT.GetCCBreakMacro(profile)
            if name then ccMacro, ccDurObj = name, durObj end
        end
    end

    -- MACRO ESCAPE render: fully self-contained, because a macro has no spellID and every spell
    -- API below (usability, charges, range, GetSpellHotkey) would be wrong for it. Icon + key
    -- come from macro APIs, the swipe is the CC's remaining time, and it always glows - it is
    -- only ever offered while the player is actually held.
    if ccMacro then
        local mIcon = select(2, GetMacroInfo(ccMacro))
        local key = ActionBarScanner and ActionBarScanner.GetMacroHotkey
            and ActionBarScanner.GetMacroHotkey(ccMacro) or ""
        -- No bound slot => no key to press => the escape is not actionable, so show nothing
        -- rather than an unpressable icon. The option UI warns about this case.
        if not mIcon or key == "" then
            if icon._maintShown then ClearMaintenanceSlot(icon) end
            return
        end
        SetDefensiveIconVisible(icon, true)
        icon:SetAlpha(icon.overlayOpacity or 1)
        icon._maintShown = true
        if icon:IsVisible() and MT.NoteSlotShown then MT.NoteSlotShown() end
        -- The swipe below is the CC's remaining time, not a buff's, so the engine-drawn aura
        -- displays must stand down or they would draw a second clock over it.
        if UIMaintenanceAura then UIMaintenanceAura.Detach(icon) end
        icon._maintID = nil                 -- spell-path change detection must re-fire after this
        -- itemID with the rest: leaving it behind is a stale identity waiting for the first
        -- reader that trusts it on its own rather than checking isItem first.
        icon.spellID, icon.isItem, icon.itemID = nil, false, nil
        icon.maintenanceAuraID = nil
        icon.iconTexture:SetTexture(mIcon)
        icon.iconTexture:Show()
        icon.iconTexture:SetDesaturation(0)
        -- Full reset, not desaturation alone: the slot may carry the grey/blue tint of an
        -- unusable spell it showed a moment ago, and the state memo must not let the
        -- spell path skip its repaint on the way back.
        icon.iconTexture:SetVertexColor(1, 1, 1, 1)
        icon.lastVisualState = nil
        if icon.cooldown then
            if ccDurObj and icon.cooldown.SetCooldownFromDurationObject then
                pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, ccDurObj)
            else
                icon.cooldown:SetCooldown(0, 0)
            end
        end
        if icon.chargeText then icon.chargeText:Hide() end
        local to = profile.textOverlays
        local showHotkeys = ShowHotkeys(to)
        SetIconHotkey(icon, key, showHotkeys)
        -- Always the burst, never the ants: being held is not an early warning. Stop the ants
        -- first in case the escape claimed a slot that was mid-warning - same escalation rule
        -- as the maintenance path below, and the states share one field.
        ApplyMaintenanceGlow(icon, "burst", UIAnimations.GLOW_COLORS.ESCAPE)
        return
    end

    -- EMERGENCY GROUP HEAL - the OH SHIT claimant. Several allies low at once, or anyone in
    -- real danger: the biggest ready group cooldown takes the slot (Tranquility-class,
    -- press-and-done - targeted heals are out of scope by design). The claim is PLAIN (the
    -- ally-low count reads plain), so a normal `if` arbitrates: CC escape outranks it - you
    -- cannot cast while held - and it outranks the pet heal.
    local emergencyHealID
    if not ccSpellID then
        local DE = DefensiveEngineRef
        if not DE then
            DE = LibStub("JustAC-DefensiveEngine", true)
            DefensiveEngineRef = DE
        end
        if DE and DE.GetEmergencyHealID then
            emergencyHealID = DE.GetEmergencyHealID(addon)
        end
    end

    -- PET HEAL, the Sustain slot's third claimant. Pet health is SECRET in combat, so the
    -- claim is taken only on a positive answer from PetNeedsHeal (provably below the
    -- threshold, or provably not full). No answer yields the slot.
    --
    -- Ranked lists cannot hold a secret (ordering needs a comparison), which is exactly why this
    -- moved out of the defensive queue and into a slot of its own.
    --
    -- Priority: CC escape and the emergency group heal outrank it. Every claim is a plain
    -- answer, so a normal `if` arbitrates. Upkeep never collides: pet-heal classes (Hunter,
    -- Warlock) have no tank spec, so the slot is otherwise dead space for them.
    -- Before this the claim was taken unconditionally and the engine's alpha did the
    -- hiding - which is why it had to sit at the bottom of the claimant order, squatting
    -- invisibly on a slot another claimant could have used.
    local petSpellID
    -- HasActionablePet, not UnitExists: a mounting hunter's dismissed pet lingers as an
    -- existing unit with 0 max health, which read as "needs healing" and lit this cue
    -- for a pet that was gone.
    if not ccSpellID and not emergencyHealID and profile and profile.showPetHealCue ~= false
       and profile.defensives and profile.defensives.enabled
       and BlizzardAPI.HasActionablePet and BlizzardAPI.HasActionablePet()
       and not UnitIsDeadOrGhost("pet")
       and PetNeedsHeal(profile) then
        local DE = DefensiveEngineRef
        if not DE then
            DE = LibStub("JustAC-DefensiveEngine", true)
            DefensiveEngineRef = DE
        end
        local getList = DE and DE.GetClassSpellList
        local list = getList and getList(addon, "petHealSpells")
        -- Skip any pet heal that is ALSO in the player's own defensive list - Exhilaration is
        -- the only one today (it heals hunter and pet), and the queue is already showing it.
        -- Two identical icons on two surfaces is worse than one, and the queue is the right
        -- home for it: unlike the tank maintenance buff, this is a genuine personal defensive,
        -- so excluding it from the QUEUE instead would delete a hunter's main self-heal for as
        -- long as a pet is out. Nothing is lost here - the button is still on screen.
        -- Linear scan, no table build: both lists are tiny and this runs every render tick.
        local ownList = getList and getList(addon, "defensiveSpells")
        for i = 1, (list and #list or 0) do
            local sid = list[i]
            local dual = false
            for j = 1, (ownList and #ownList or 0) do
                if ownList[j] == sid then dual = true break end
            end
            if sid and sid > 0 and not dual
               and BlizzardAPI.CheckDefensiveSpellState(sid, profile) then
                petSpellID = sid
                break
            end
        end
    end

    local active, entry = false, nil
    if MT and MT.IsSlotActive then active, entry = MT.IsSlotActive(profile) end
    -- A pet-heal or emergency-heal claim makes the slot live on its own, as CC escape does.
    if petSpellID or emergencyHealID then active = true end
    local state, inst = "none", nil
    -- Plain assignment, NOT `local` - shadowing `state` here silently kills the glow.
    if active and entry and MT and MT.GetState then state, _, inst = MT.GetState() end

    -- Live if EITHER use has something to show. `entry` may legitimately be nil (CC escape with
    -- no maintenance buff), so it can no longer gate the whole slot.
    if not active or (not entry and not ccSpellID and not petSpellID and not emergencyHealID) then
        -- Guard the common case: this runs every render tick and inactive is the norm.
        if icon._maintShown then ClearMaintenanceSlot(icon) end
        return
    end

    -- No `or entry.aura` fallback: a future cast-less entry must fail loudly rather than run
    -- range and usability checks against an aura id.
    local displayID = ccSpellID or emergencyHealID or petSpellID or entry.cast

    -- Icon art only changes on a spec change, so refresh it on transition.
    if icon._maintID ~= displayID then
        icon._maintID = displayID
        icon.spellID = displayID
        icon.currentID = displayID
        icon.isItem = false
        -- Tooltip names the buff this cast maintains, when it is a different spell. Nil in the
        -- CC-escape case: `entry` may not exist at all there, and the tooltip should describe
        -- the escape ability itself rather than an unrelated maintenance buff.
        icon.maintenanceAuraID = (entry and entry.aura ~= displayID) and entry.aura or nil
        local info = BlizzardAPI and BlizzardAPI.GetSpellInfo and BlizzardAPI.GetSpellInfo(displayID)
        if info and info.iconID then
            icon.iconTexture:SetTexture(info.iconID)
            icon.iconTexture:Show()
        end
        icon.cachedHotkey = nil
    end

    SetDefensiveIconVisible(icon, true)
    icon:SetAlpha(icon.overlayOpacity or 1)
    icon._maintShown = true
    -- IsVisible, not IsShown: "Show in" hides the parent panel, not this icon.
    if MT and icon:IsVisible() and MT.NoteSlotShown then MT.NoteSlotShown() end

    -- Pet-heal claim: hand the alpha we just set straight over to the engine, keyed on the pet's
    -- health. SHOWN at whatever alpha the curve returns - never hidden, because a hidden frame
    -- draws nothing regardless of alpha (the bug that silently killed the enrage cue for weeks).
    -- If the technique is unavailable on this build the icon simply stays visible at the opacity
    -- above, which is the old out-of-combat behaviour and a safe fallback.
    if petSpellID then
        UIFrameFactory.SetAlphaFromHealthBelow(icon, "pet", PetHealFraction(profile))
    end

    -- TWO fundamentally different kinds of maintenance button, and they want different data:
    --
    --   chargeGated (Shield Block, Demon Spikes) - you track the ABILITY. Uptime is capped by
    --     recharge, so what matters is "have I got a charge, and when does the next one land".
    --     The buff is a consequence of pressing, not the thing being managed. Show the
    --     ability's recharge swipe and its CHARGE count.
    --
    --   otherwise (Ironfur, Bone Shield, Ignore Pain, Shield of the Righteous) - you track the
    --     BUFF. The button is limited by RESOURCE generation, not recharge, so it can be held
    --     up; what matters is whether the buff is still on you and how strong. Show the aura's
    --     remaining time and its stack count.
    --
    -- Conflating them showed a tank the buff timer on a button whose real constraint was the
    -- charge, which is the wrong question answered precisely.
    local exactBind = MT and MT.IsBindExact and MT.IsBindExact()

    -- ENGINE-DRAWN aura displays. An aura container watching this exact buff on the player
    -- renders its real remaining time and its real stack count, from untainted code, with no
    -- instance binding and no Cooldown Manager involved. Where it takes over, ours must stand
    -- down: two sweeps or two numbers on one button is worse than either alone.
    -- Only ever armed on the UPKEEP path. Every other claimant of this slot - escape, pet heal,
    -- emergency heal - draws its own ability's cooldown, which has nothing to do with the buff
    -- the container is watching; a charge-gated entry is refused inside Attach for the same
    -- reason. Returns false/false on any client or entry it cannot serve, and the ladders below
    -- are then untouched, which is why nothing here is gated on a version or a feature flag.
    local engineSweep, engineCount = false, false
    if UIMaintenanceAura then
        if entry and not (ccSpellID or petSpellID or emergencyHealID) then
            engineSweep, engineCount = UIMaintenanceAura.Attach(icon, entry)
        else
            UIMaintenanceAura.Detach(icon)
        end
    end

    if icon.cooldown then
        local applied = false
        if ccSpellID then
            -- The CC's OWN remaining time, engine-drawn: how long until you're free, which is
            -- the only clock that matters while you cannot act.
            if ccDurObj and icon.cooldown.SetCooldownFromDurationObject then
                pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, ccDurObj)
                applied = true
            end
        elseif petSpellID or emergencyHealID then
            -- The heal's OWN cooldown (Mend Pet / the emergency group heal). `entry` is nil on
            -- this path - every branch below reads it, which is why both heal claims are
            -- handled here rather than being allowed to fall through.
            if C_Spell and C_Spell.GetSpellCooldownDuration
               and icon.cooldown.SetCooldownFromDurationObject then
                local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, displayID, false)
                if okD and durObj then
                    pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, durObj)
                    applied = true
                end
            end
        elseif engineSweep then
            -- The container is already drawing this buff's real remaining time. `applied` stays
            -- false on purpose, so our own cooldown is cleared below rather than left holding
            -- whatever the estimate last put there.
        elseif entry.chargeGated then
            -- The ability's own recharge. Secret-safe: the DurationObject goes straight to the
            -- engine, never read. `false` = include the GCD, so a fresh press reads as busy.
            if C_Spell and C_Spell.GetSpellCooldownDuration
               and icon.cooldown.SetCooldownFromDurationObject then
                local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, displayID, false)
                if okD and durObj then
                    pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, durObj)
                    applied = true
                end
            end
        else
            -- The aura's remaining time, in descending order of trust:
            --   1. exact bind -> the aura's real DurationObject, engine-drawn, never read.
            --      SKIPPED for stacking projected entries: an exact instance is still only ONE
            --      stack, so its timer hops as stacks expire - the exact bug the projection
            --      exists to fix. Our own clock is worse in precision and better in meaning.
            --   2. anything but a confirmed "down" -> our own cast clock. Keyed on STATE, not on
            --      holding an instance: a successful cast already tells us the buff started and
            --      how long it lasts, and neither fact needs an aura binding. Note this is
            --      deliberately OUR numbers, never the bound instance's - drawing that would
            --      render a foreign timer (a 20s proc on a 7s buff) whenever the bind is wrong.
            --   3. confirmed "down" -> nothing. Telling a tank they are covered when they are
            --      not is actionable misinformation, and every "down" verdict comes from a
            --      source more authoritative than our own clock.
            -- "unknown" is included on purpose: it means we never saw it drop, not that it is
            -- gone. An expired estimate draws nothing anyway, so a stale clock is self-limiting.
            local preferProjection = entry.project and entry.stacks
            local durObj = (not preferProjection) and exactBind and BlizzardAPI.GetAuraDurationObject
                           and BlizzardAPI.GetAuraDurationObject("player", inst) or nil
            if durObj and icon.cooldown.SetCooldownFromDurationObject then
                pcall(icon.cooldown.SetCooldownFromDurationObject, icon.cooldown, durObj)
                applied = true
            elseif (state == "up" or state == "refresh" or state == "unknown")
                   and MT and MT.GetEstimatedCooldown then
                local st, len = MT.GetEstimatedCooldown(entry)
                if st and len then
                    icon.cooldown:SetCooldown(st, len)   -- plain numbers, no secret
                    applied = true
                end
            end
        end
        if not applied then icon.cooldown:SetCooldown(0, 0) end
    end

    -- Stack count, gated on an IDENTITY-EXACT bind. The number itself is never read: the engine
    -- renders it from the instance id, and the 3rd arg is an engine-side "only show if >= 2"
    -- threshold, so there is no comparison in Lua either. Correctness therefore rests entirely
    -- on having the RIGHT instance - which the cast->instance bridge cannot prove, since spellId
    -- is secret (see Documentation/AURA_IDENTITY_12.0.md). So: render only on a by-spell-id
    -- bind, hide on a bridge guess. Right or absent, never wrong - a mis-drawn mitigation count
    -- is actionable misinformation for a tank. Since 12.1.0 the count call is refused while
    -- auras are secret, so in combat only the container or the cast projection has a count.
    -- SetText marks this FontString's Text aspect secret PERMANENTLY - keep it off any
    -- width-measured layout path. Nothing here measures it.
    if icon.chargeText then
        local shown = false
        if engineCount then
            shown = false   -- the container renders the true count on its own text
        elseif ccSpellID or petSpellID or emergencyHealID then
            shown = false   -- escape / pet heal / emergency heal have no meaningful count
        elseif entry.chargeGated then
            -- CHARGES, not aura stacks. maxCharges is NeverSecret so it is safe to compare;
            -- currentCharges is SECRET in combat, so it goes straight to SetText and the engine
            -- renders it - same pass-through rule as everywhere else. No identity gate needed:
            -- this reads the ABILITY by spell id, which was never ambiguous.
            if C_Spell and C_Spell.GetSpellCharges then
                local okC, ci = pcall(C_Spell.GetSpellCharges, displayID)
                if okC and ci and type(ci.maxCharges) == "number" and ci.maxCharges > 1 then
                    local okT = pcall(icon.chargeText.SetText, icon.chargeText, ci.currentCharges)
                    if okT then icon.chargeText:Show() shown = true end
                end
            end
        elseif entry.project and entry.stacks and MT and MT.GetProjectedStacks then
            -- Projected stacks: one per unexpired cast of ours. A PLAIN number we computed, so
            -- unlike the engine path it needs no instance and no identity proof - the count is
            -- exact as long as the casts landed, which for a self-buff that cannot miss is
            -- always. Same ">= 2" threshold as the engine path so a single stack stays quiet.
            local okN, n = pcall(MT.GetProjectedStacks, entry)
            if okN and type(n) == "number" and n >= 2 then
                icon.chargeText:SetText(n)
                icon.chargeText:Show()
                shown = true
            end
        elseif entry.stacks then
            -- Aura stacks, gated on a PROVEN bind: the engine renders the true count, but only
            -- off the right instance. The 3rd arg is an engine-side "only show if >= 2".
            local fn = C_UnitAuras and C_UnitAuras.GetAuraApplicationDisplayCount
            -- Reuse exactBind from above: same entry, same frame, same answer.
            if exactBind and fn and inst then
                local ok, text = pcall(fn, "player", inst, 2)
                if ok and text then
                    icon.chargeText:SetText(text)
                    icon.chargeText:Show()
                    shown = true
                end
            end
        end
        if not shown then icon.chargeText:Hide() end
    end

    -- Usability goes through the SHARED ApplyVisualState. IsSpellUsable is never-secret, so it
    -- reads fine in combat. Desaturation therefore means what it means everywhere else - "you
    -- cannot press this" - and is NOT reused for "the buff lapsed"; the glow carries that.
    -- Read once: it drives both the visual state and whether the glow may fire.
    local usable, noResource = true, false
    if BlizzardAPI and BlizzardAPI.IsSpellUsable then
        usable, noResource = BlizzardAPI.IsSpellUsable(displayID)
    end
    local vs = VS_NORMAL
    if not usable then
        vs = noResource and VS_NO_RESOURCES or VS_UNAVAILABLE
    end
    ApplyVisualState(icon, vs, 0)

    -- Hotkey + range colouring, so a rotational button in this slot (Blood's Marrowrend)
    -- still tells the player whether they can actually reach and afford it.
    -- Same polarity as every other surface: a MISSING textOverlays table means "not configured",
    -- which defaults to SHOW. The inverted form (`overlays and overlays.hotkey and ...`) read
    -- naturally but defaulted this one slot to HIDE, so a profile without the table would have
    -- lost its keybind here alone. AceDB supplies a default today, which is the only reason that
    -- never surfaced - do not "simplify" this back.
    local to = profile.textOverlays
    local showHotkeys = ShowHotkeys(to)
    SetIconHotkey(icon, icon.cachedHotkey or LookupHotkey(displayID), showHotkeys)
    UpdateRangeHotkeyColor(icon, CheckSpellRange(displayID),
        profile.textOverlays and profile.textOverlays.hotkey and profile.textOverlays.hotkey.color)

    -- TWO stages, same blue, escalating: marching ants inside the refresh window (LiveVerdict in
    -- MaintenanceTracker decides its length), proc burst once the buff has actually lapsed.
    --
    -- An earlier two-stage attempt was rejected for being too quiet, and the fix is NOT that
    -- ants are louder than they were - it is that the two stages were mapped the wrong way
    -- round. The old version put the faint cue on "refresh" and the loud one on "down", so the
    -- moment you could still act on was the moment that whispered. Here the ants are an EARLY
    -- WARNING you may legitimately ignore for a couple of seconds, and the burst means you have
    -- already lost the buff - which is the state that deserves to shout.
    -- Not every entry reaches "refresh": charge-gated buffs never pre-warn, and Bone Shield has
    -- no clock at all (its stacks are eaten by damage, not time). Those go straight to the
    -- burst, exactly as they did before, so no spec loses its alarm.
    -- Same hue for both on purpose: one cue getting louder, not two signals to learn.
    -- No buff cue on "unknown": that state means we could not identify the aura, and glowing there
    -- tells a tank to re-press a buff that may well be live. (The full-charges cue below is about
    -- the ability, not the buff, so it ignores the state.)
    -- Gated on usable AND ready. `usable` alone is NOT enough: C_Spell.IsSpellUsable reports
    -- resources and state, never cooldown, so a charge-gated button with every charge spent
    -- still reads usable and we would cue a press that cannot happen.
    -- Use IsSpellReady, not IsSpellOnCooldown: it is charge-aware, treating a spell with a
    -- banked charge as ready even while another recharges, and it counts a cooldown that ends
    -- with the GCD as ready, which IsSpellOnCooldown does not.
    local ready = true
    if BlizzardAPI and BlizzardAPI.IsSpellReady then
        ready = BlizzardAPI.IsSpellReady(displayID) and true or false
    end
    -- A CC break always glows: it is only ever offered when the player is actually held AND
    -- owns a counter that is ready, so there is no state in which showing it quietly is right.
    -- Pet heal glows like the escape does, and for the same reason: it is only ever resolved
    -- when the spell is actually usable, so there is no "glowing at a button you can't press"
    -- case to guard. Safe despite the secret gate because frame alpha cascades to children -
    -- with the icon at alpha 0 the glow is invisible too, so it can only appear once the engine
    -- has decided the pet is actually hurt.
    -- nil | "ants" (early warning) | "burst" (gone). A claim on the slot by the escape, pet
    -- heal or emergency heal is always the loud one - none of those has a "soon" stage.
    local wantGlow
    if ccSpellID or petSpellID or emergencyHealID then
        wantGlow = "burst"
    elseif usable and ready then
        if state == "down" then wantGlow = "burst"
        elseif state == "refresh" then wantGlow = "ants"
        elseif entry and entry.chargeGated and profile.maintenanceCapGlow ~= false
           and BlizzardAPI.IsSpellChargeCapped and BlizzardAPI.IsSpellChargeCapped(displayID) then
            -- Every charge banked: recharge time is being thrown away. Charge-gated buffs
            -- never get the early "refresh" cue (pressing early wastes buff time), but sitting
            -- on a full stack wastes more, so this is their early warning. Fails safe: when
            -- the charge state cannot be read, capped answers false and nothing glows.
            wantGlow = "ants"
        end
    end

    -- Marker cues, same rules as the other surfaces. Off-GCD is the valuable one here:
    -- Ignore Pain and Shield of the Righteous are off the global, so topping up your
    -- mitigation costs nothing from the rotation - exactly the call this slot exists to
    -- prompt. Always a spell, never an item or placeholder, so no markable gate is needed.
    ApplyCueDot(icon,
        MoveCastDotEnabled(profile)
            and IsMoveCastableNow(displayID, BlizzardAPI.GetCachedSpellInfo(displayID)),
        profile and profile.showOffGcdDot and IsOffGCDSpell(displayID))
    local glowColor = MAINTENANCE_GLOW
    if ccSpellID then
        glowColor = UIAnimations.GLOW_COLORS.ESCAPE
    elseif petSpellID or emergencyHealID then
        glowColor = UIAnimations.GLOW_COLORS.DEFENSIVE
    end
    ApplyMaintenanceGlow(icon, wantGlow, glowColor)
end

-- glowModeOverride: overrides profile.defensives.glowMode (overlay has its own setting).
-- waiting: held-back emergency heal (above low-health threshold) - render desaturated
-- with a centered WAIT tag and no glow, instead of showing it as a live suggestion.
function UIRenderer.ShowDefensiveIcon(addon, id, isItem, defensiveIcon, showGlow, glowModeOverride, waiting, isPrecombatEntry, useCachedMetadata)
    if not addon or not id or not defensiveIcon then return end
    
    local iconTexture
    -- Hoisted: the move-cast marker below needs spellInfo.castTime, not just the icon.
    local defSpellInfo
    local idChanged = (defensiveIcon.currentID ~= id) or (defensiveIcon.isItem ~= isItem)
    local hasCachedMetadata = useCachedMetadata and not idChanged
        and defensiveIcon.cachedMetadataID == id
        and defensiveIcon.cachedMetadataIsItem == isItem
    -- Same-queue overlay refreshes reuse static icon data; live state below is still refreshed.
    if useCachedMetadata and not hasCachedMetadata then
        idChanged = true
    end
    if hasCachedMetadata then
        iconTexture = defensiveIcon.cachedMetadataIcon
        defSpellInfo = defensiveIcon.cachedMetadataSpellInfo
        if not iconTexture or (not isItem and not defSpellInfo) then
            hasCachedMetadata = false
        end
    end

    if not hasCachedMetadata then
        -- Clear identity before anything can bail out below. These slots are pooled, so a
        -- bail-out otherwise leaves the icon still claiming its PREVIOUS occupant - and
        -- everything that reads these fields (tooltip, hotkey handler, and the out-of-combat
        -- click layer, which binds a real cast to them) would act on a spell this slot no
        -- longer offers. The success path re-assigns all four a few lines down.
        defensiveIcon.currentID = nil
        defensiveIcon.spellID = nil
        defensiveIcon.itemID = nil
        defensiveIcon.isItem = nil
        defensiveIcon.cachedMetadataID = nil
        defensiveIcon.cachedMetadataIsItem = nil
        defensiveIcon.cachedMetadataIcon = nil
        defensiveIcon.cachedMetadataSpellInfo = nil

        if isItem then
            if C_Item and C_Item.GetItemIconByID then
                iconTexture = C_Item.GetItemIconByID(id)
            end
            -- Into a temp, not straight onto iconTexture: GetItemInfo returns nil for an item
            -- the client hasn't cached yet, which would erase the icon GetItemIconByID already
            -- resolved from the ID alone and send us down the bail-out path for nothing.
            local cachedIcon = select(10, C_Item.GetItemInfo(id))
            iconTexture = cachedIcon or iconTexture
            if not iconTexture then
                if addon.MarkDefensiveDirty then addon:MarkDefensiveDirty() end
                return
            end
        else
            -- Cached read: the raw C_Spell.GetSpellInfo allocates a fresh info table per
            -- call, and this runs per defensive icon per render pass on both surfaces.
            defSpellInfo = BlizzardAPI and BlizzardAPI.GetCachedSpellInfo and BlizzardAPI.GetCachedSpellInfo(id)
            if not defSpellInfo then
                -- Not-yet-resolvable spell info (right after a reload, talent-override ids in
                -- particular) - the bail-out used to eat this render silently, leaving the
                -- slot at alpha 0 until the NEXT build, and out of combat that is the 1s
                -- idle timer, which on a fresh load did not tick until ~2.3s: the defensive
                -- cluster appeared seconds after the rotation. Mark dirty so the retry is
                -- next tick; nil is not cached, so the retry can succeed.
                if addon.MarkDefensiveDirty then addon:MarkDefensiveDirty() end
                return
            end
            iconTexture = defSpellInfo.iconID
        end

        defensiveIcon.currentID = id
        defensiveIcon.spellID = not isItem and id or nil
        defensiveIcon.itemID = isItem and id or nil
        defensiveIcon.isItem = isItem
        defensiveIcon.cachedMetadataID = id
        defensiveIcon.cachedMetadataIsItem = isItem
        defensiveIcon.cachedMetadataIcon = iconTexture
        defensiveIcon.cachedMetadataSpellInfo = defSpellInfo
    end

    local profile = addon.db and addon.db.profile
    
    -- Item → cast-spell mapping is static per item; re-query on identity change,
    -- plus retry while nil - GetItemSpell returns nothing until the client has the
    -- item data cached, and latching that nil would strip the icon's hotkey
    -- fallback and cast matching for as long as it keeps the slot.
    if idChanged or (isItem and not defensiveIcon.itemCastSpellID) then
        defensiveIcon.itemCastSpellID = nil
        if isItem then
            local _, spellID = GetItemSpell(id)
            defensiveIcon.itemCastSpellID = spellID
        end
    end

    -- Marker cues, same rules as the offensive queue: spells only (items follow a separate
    -- use path) and never on a waiting / pre-combat placeholder.
    --   off-GCD  - defensives are where this matters most: Shield of the Righteous, Rune Tap
    --              and friends are off the global, so firing one costs no rotation cast.
    --   move-cast - a defensive you can use while repositioning is exactly the one you want
    --              when the fight is making you run, so it belongs here as much as on the queue.
    -- Re-evaluated every render because proc state is live, unlike the static off-GCD data.
    local markable = not isItem and not waiting and not isPrecombatEntry
    -- A cast that would cancel the player's form shows the caution triangle there instead.
    local breaksForm = markable and SpellDB and SpellDB.BreaksForm(id) or nil
    if breaksForm ~= defensiveIcon.breaksForm then
        defensiveIcon.breaksForm = breaksForm
        defensiveIcon.formWarning:SetShown(breaksForm == true)
    end
    markable = markable and not breaksForm
    ApplyCueDot(defensiveIcon,
        markable and MoveCastDotEnabled(profile) and IsMoveCastableNow(id, defSpellInfo),
        markable and profile and profile.showOffGcdDot and IsOffGCDSpell(id))
    
    if idChanged then
        defensiveIcon.iconTexture:SetTexture(iconTexture)
        defensiveIcon.iconTexture:Show()
        defensiveIcon.iconTexture:SetDesaturation(0)
        defensiveIcon.iconTexture:SetVertexColor(1, 1, 1, 1)
        defensiveIcon.cachedDefUsable = nil
        defensiveIcon.cachedDefNoResource = nil
        defensiveIcon.lastVisualState = nil
    end

    -- Cooldown queries at the shared widget cadence, like every other icon path
    -- (RenderQueueIcon gates on spellChanged-or-tick) - this ran unthrottled per
    -- render pass, which on the overlay meant the full query chain at 20-33Hz.
    local cdNow = GetTime()
    if idChanged or (cdNow - (defensiveIcon.lastCdQueryTime or 0)) >= COOLDOWN_UPDATE_INTERVAL then
        defensiveIcon.lastCdQueryTime = cdNow
        UpdateButtonCooldowns(defensiveIcon)
    end

    -- Hotkey visibility and key-press flash are central settings (both surfaces).
    local defOverlays = profile and profile.textOverlays
    local showHotkeys = ShowHotkeys(defOverlays)
    local showFlash = profile and profile.showFlash ~= false
    local hotkey = ""
    if showHotkeys or showFlash then
        hotkey = LookupHotkey(id, isItem, defensiveIcon.itemCastSpellID)
    end
    
    -- The flags the presence badge reads (inside SetIconHotkey) belong to THIS entry, not to
    -- the slot's previous occupant: a buff to be clicked never also reads "drag", and a
    -- held-back heal never reads it under its "wait".
    defensiveIcon.isWaiting = waiting or nil
    local isBuff = (not isInCombat and isPrecombatEntry) or false
    defensiveIcon.isPrecombatBuff = isBuff or nil  -- click-overlay reads this for its "click" hint

    -- When showHotkeys is off, the match key is still kept for the flash.
    SetIconHotkey(defensiveIcon, hotkey, showHotkeys)

    if defensiveIcon.centerText then
        if waiting then
            defensiveIcon.centerText:SetText(WAIT_LABEL)
            defensiveIcon.centerText:Show()
        else
            defensiveIcon.centerText:Hide()
        end
    end

    -- Glow skipped here: it is arbitrated once below, after this entry's glow flags are set.
    UIRenderer.UpdateDefensiveVisualState(defensiveIcon, idChanged, true)

    local defGlowMode = UIRenderer.ResolveGlowMode(profile, glowModeOverride
        or (profile and profile.defensives and profile.defensives.glowMode))

    defensiveIcon.defGlowMode = defGlowMode
    defensiveIcon.defShowGlow = showGlow

    local procCheckID = isItem and defensiveIcon.itemCastSpellID or id
    local isProc = procCheckID and BlizzardAPI.IsSpellProcced(procCheckID) or false

    -- Preparation uses its own hue, keyed on entry provenance (isBuff, set above): a dual-role
    -- spell such as Regrowth keeps ordinary defensive styling outside the preparation list.
    -- Shared arbitration for proc/heal, critical preparation and reminder cues. idChanged
    -- applies immediately - a new spell in the slot deserves its correct glow
    -- now; same-spell transitions ride the settle-time debounce.
    ApplyDefensiveGlow(defensiveIcon,
        ComputeDefensiveGlowState(defensiveIcon, isProc), isInCombat, idChanged)
    
    -- Per-icon fades are disabled everywhere; appear instantly. Nameplate callers set
    -- their overlay opacity right after this returns (overriding the alpha 1 below).
    SetDefensiveIconVisible(defensiveIcon, true)
end

-- keepSlot: when true, clear the icon's spell content but leave the button shown as
-- an empty placeholder slot (SlotBackground + border), mirroring the DPS queue. Used
-- to pad the defensive cluster up to maxIcons instead of collapsing it.
function UIRenderer.HideDefensiveIcon(defensiveIcon, keepSlot)
    if not defensiveIcon then return end

    -- Something to clear: the slot is visible (alpha) or still holds an entry. Every
    -- defensive rebuild calls this for each empty slot, so an already-cleared one must
    -- cost a field read, not a full clear.
    if defensiveIcon._defVisible or defensiveIcon.currentID then
        -- The shared clear (ids, textures, cooldowns, hotkey + match key, cue dot, glows via
        -- StopAllGlows, channel fill) plus the defensive-only state on top of it.
        ClearIconState(defensiveIcon)
        defensiveIcon.currentID = nil
        defensiveIcon.isPrecombatBuff = nil
        defensiveIcon.isWaiting = nil
        defensiveIcon.cachedMetadataID = nil
        defensiveIcon.cachedMetadataIsItem = nil
        defensiveIcon.cachedMetadataIcon = nil
        defensiveIcon.cachedMetadataSpellInfo = nil
        defensiveIcon.previousNormalizedHotkey = nil
        defensiveIcon.cachedDefUsable = nil
        defensiveIcon.cachedDefNoResource = nil
        defensiveIcon.lastDefUsableCheck = nil
        defensiveIcon.iconTexture:SetDesaturation(0)
        defensiveIcon.iconTexture:SetVertexColor(1, 1, 1, 1)

        -- Per-icon fades are disabled everywhere; show/hide instantly. Never call the
        -- protected frame Hide()/Show() here (see SetDefensiveIconVisible): alpha 0 hides.
        SetDefensiveIconVisible(defensiveIcon, keepSlot)
    elseif keepSlot then
        -- Already-empty icon: surface it as a placeholder slot.
        defensiveIcon.iconTexture:Hide()
        SetDefensiveIconVisible(defensiveIcon, true)
    end
end

--- Show the detached defensive container, on the transition only: guarding on IsShown()
--- prevents restarting the fade animation every tick.
local function ShowDefensiveFrame(frame)
    if frame:IsShown() then return end
    if frame.fadeOut then frame.fadeOut:Stop() end
    frame:Show()
    if frame.fadeIn then
        frame.fadeIn:Play()
        frame.fadeInStartedAt = GetTime()
    end
end

--- @param keepEmpty boolean|nil the row is set to show now: keep its slots with nothing to suggest
function UIRenderer.ShowDefensiveIcons(addon, queue, keepEmpty)
    if not addon or not addon.defensiveIcons then return end

    local icons = addon.defensiveIcons

    -- When at least one defensive is suggested, pad the remaining positions with empty
    -- placeholder slots (up to maxIcons) so the cluster keeps a consistent width like the
    -- DPS queue, instead of collapsing. When nothing is suggested and the row's display mode
    -- does not ask for it now (keepEmpty), hide the slots entirely (the cluster fades out below).
    -- "Suggested" means drawn: an entry whose icon the client has not loaded yet draws nothing
    -- (ShowDefensiveIcon bails out and retries), and a row of placeholders around nothing is an
    -- empty bar. So the entries render first and the placeholders follow what they drew.
    local drawn = 0
    for i, icon in ipairs(icons) do
        local entry = queue[i]
        if entry and entry.spellID then
            -- The primary glow is for slot 1, unless it is not called for (entry.called false:
            -- held, cooling down, or not needed now).
            local showGlow = (i == 1) and entry.called ~= false
            UIRenderer.ShowDefensiveIcon(addon, entry.spellID, entry.isItem, icon, showGlow, nil, entry.waiting, entry.precombat)
            if icon.currentID then drawn = drawn + 1 end
        end
    end
    local hasReal = drawn > 0
    -- A detached cluster can be placed in Edit Mode, so it shows there even when empty.
    local editing = addon.defensiveFrame and EditingPanel() or false
    if editing or keepEmpty then hasReal = true end
    local anyVisible = hasReal

    for i, icon in ipairs(icons) do
        local entry = queue[i]
        if not (entry and entry.spellID and icon.currentID) then
            UIRenderer.HideDefensiveIcon(icon, hasReal)
        end
    end

    -- Show/hide the detached container frame on state transitions only.
    if addon.defensiveFrame then
        if anyVisible then
            ShowDefensiveFrame(addon.defensiveFrame)
        elseif addon.defensiveFrame:IsShown() then
            FadeOutOrHide(addon.defensiveFrame)
        end
    end

    -- Maintenance slot rides with the defensive cluster: same pass, same visibility rules.
    UIRenderer.RenderMaintenanceSlot(addon, addon.maintenanceIcon)

    -- Re-seat the out-of-combat click layers over any inserted pre-combat buff icons.
    local PrecombatOverlay = LibStub("JustAC-PrecombatOverlay", true)
    if PrecombatOverlay and PrecombatOverlay.Refresh then PrecombatOverlay.Refresh() end
    return drawn
end

function UIRenderer.HideDefensiveIcons(addon)
    if not addon or not addon.defensiveIcons then return end

    local editing = addon.defensiveFrame and EditingPanel() or false
    for _, icon in ipairs(addon.defensiveIcons) do
        UIRenderer.HideDefensiveIcon(icon, editing)
    end

    -- The Sustain slot has claimants of its own (upkeep, crowd-control escape, pet heal,
    -- emergency heal), so an empty ranked queue does not clear it: it renders on its own
    -- rules. With defensives turned off, or in a vehicle or possessed NPC (where the player's
    -- own spells cannot be cast), it clears with the cluster it belongs to.
    local slot = addon.maintenanceIcon
    local profile = addon.db and addon.db.profile
    local slotLive = false
    if slot and profile and profile.defensives and profile.defensives.enabled
        and not addon.playerInAlternateControl then
        UIRenderer.RenderMaintenanceSlot(addon, slot)
        slotLive = slot._maintShown == true
    else
        ClearMaintenanceSlot(slot)
    end

    -- Tell the click overlay the icons are gone. Without this the secure layers stay
    -- shown and armed over slots that no longer exist, so a click on empty space fires
    -- whatever was last suggested there.
    local PrecombatOverlay = LibStub("JustAC-PrecombatOverlay", true)
    if PrecombatOverlay and PrecombatOverlay.Refresh then PrecombatOverlay.Refresh() end

    -- The detached container hides with the ranked icons, unless the slot above is live.
    if addon.defensiveFrame then
        if slotLive or editing then
            ShowDefensiveFrame(addon.defensiveFrame)
        elseif addon.defensiveFrame:IsShown() then
            FadeOutOrHide(addon.defensiveFrame)
        end
    end
end

--- A slot's spell (interrupt or Threat button): texture and hotkey on a change, cooldowns and
--- hotkey on a refresh tick, and the range colour every pass. Returns whether it is out of range.
local function RefreshSlotSpell(icon, spellID, updateCooldowns, showHotkeys, hotkeyColor, unreachable)
    local spellChanged = icon.spellID ~= spellID
    if spellChanged then
        icon.spellID = spellID
        local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(spellID)
        if info and info.iconID then
            icon.iconTexture:SetTexture(info.iconID)
            icon.iconTexture:Show()
        end
        icon.cachedHotkey = nil
    end
    if spellChanged or updateCooldowns then UpdateButtonCooldowns(icon) end
    if spellChanged or updateCooldowns or not icon.cachedHotkey then
        SetIconHotkey(icon, LookupHotkey(spellID), showHotkeys)
    end
    -- Red text = out of range (per-frame; IsSpellInRange is cheap), or a pick the caller
    -- cannot prove reaches.
    local outOfRange = CheckSpellRange(spellID) or unreachable == true
    UpdateRangeHotkeyColor(icon, outOfRange, hotkeyColor)
    return outOfRange
end

-- The game's own out-of-range icon colour (Cooldown Manager).
local OUT_OF_RANGE_R, OUT_OF_RANGE_G, OUT_OF_RANGE_B = 0.64, 0.15, 0.15

--- An interrupt that does not reach is not a press for now: red icon, no glow, until it does.
local function SetInterruptReach(intIcon, outOfRange)
    if intIcon.outOfRangeTint ~= outOfRange then
        intIcon.outOfRangeTint = outOfRange
        if outOfRange then
            intIcon.iconTexture:SetVertexColor(OUT_OF_RANGE_R, OUT_OF_RANGE_G, OUT_OF_RANGE_B, 1)
        else
            intIcon.iconTexture:SetVertexColor(1, 1, 1, 1)
        end
    end
    if outOfRange then
        if intIcon.hasInterruptGlow then UIAnimations.HideInterruptProcGlow(intIcon) end
    elseif not intIcon.hasInterruptGlow then
        UIAnimations.ShowInterruptProcGlow(intIcon)
    end
end

--- The Threat button: the threat press for now (nil hides it), with the threat glow, hotkey
--- and range colour like the interrupt slot it shares.
function UIRenderer.RenderThreatSlot(icon, spellID, updateCooldowns, showHotkeys, hotkeyColor)
    if not spellID then
        if icon.spellID or icon:IsShown() then
            ClearIconState(icon)   -- ids, textures, cooldowns, hotkey + match key, glows
            icon:Hide()
        end
        return
    end
    RefreshSlotSpell(icon, spellID, updateCooldowns, showHotkeys, hotkeyColor)
    if UIAnimations and not icon.hasThreatGlow then UIAnimations.ShowThreatProcGlow(icon) end
    if not icon:IsShown() then icon:Show() end
end

-- Full interrupt-slot teardown for RenderInterruptSlot (the overlay keeps its
-- own lighter detach path that preserves slot state for re-attach).
function UIRenderer.HideInterruptIcon(intIcon)
    ClearIconState(intIcon)   -- ids, textures, cooldowns, hotkey + match key, proc glow
    intIcon.iconTexture:SetDesaturation(0)
    intIcon.iconTexture:SetVertexColor(1, 1, 1, 1)
    intIcon.outOfRangeTint = nil
    if UIAnimations then
        UIAnimations.HideInterruptProcGlow(intIcon)
        UIAnimations.HideInterruptCastBar(intIcon)
    end
    if intIcon.castAura then
        intIcon.castAura:Hide()
    end
    intIcon:Hide()
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Shared interrupt "position 0" render (standard queue + nameplate overlay):
-- retired-mode remap, shared evaluation/debounce, position-1 de-dup, cooldown/
-- hotkey/range upkeep, marker cues, cast-aura texture passthrough, and the
-- soothe cue armed over the same slot. ctx fields (built once per pass):
--   now, updateCooldowns       pass timing (same meaning as RenderQueueIcon)
--   active                     surface is visible this pass (false hides everything)
--   resolvedInterrupts         ordered interrupt list from SpellDB
--   interruptMode              raw profile value (retired modes remapped here)
--   spellIDs                   queue array for the position-1 de-dup
--   profile                    profile table (interrupt alert sound settings)
--   showHotkeys, hotkeyColor   hotkey display settings
--   opacity                    per-surface icon alpha (nil = 1.0)
--   sootheSpellID              player's enrage-dispel spell (nil = no soothe cue)
--   slotClaimed                the Threat button wants the slot, so the soothe cue yields
--                              (standard queue only)
-- ─────────────────────────────────────────────────────────────────────────────
function UIRenderer.RenderInterruptSlot(intIcon, ctx)
    if not intIcon then return end

    local interruptMode = ctx.interruptMode or "kickPrefer"
    -- Retired mode in saved data → safe fallback (this is its only handler; other
    -- retired values are rewritten by the load-time migrations).
    if interruptMode == "importantOnly" then interruptMode = "kickOnly" end

    -- Hoisted out of the block below so the soothe cue can stand down for it. Plain, and it
    -- has to be: this is the ONLY legal direction for the arbitration (see the soothe note at
    -- the end of this function).
    local interruptShown = false

    if ctx.resolvedInterrupts and ctx.active and interruptMode ~= "disabled" then
        -- Shared evaluation: both renderers see identical state and share one debounce timer.
        local intResult           = CastInterruptTracker.EvaluateInterrupt(ctx.resolvedInterrupts, interruptMode, ctx.now)
        local shouldShowInterrupt = intResult.shouldShow
        local intSpellID          = intResult.spellID
        local castBar             = intResult.castBar

        -- De-dup: if the interrupt spell is already shown as queue position 1, skip it
        if shouldShowInterrupt and intSpellID and ctx.spellIDs and ctx.spellIDs[1] == intSpellID then
            shouldShowInterrupt = false
        end

        if shouldShowInterrupt and intSpellID then
            interruptShown = true
            -- A self-centred CC has no range to ask about, so the tracker says when it picked one
            -- it cannot prove reaches (EvaluateInterrupt's last resort).
            local outOfRange = RefreshSlotSpell(intIcon, intSpellID, ctx.updateCooldowns, ctx.showHotkeys,
                ctx.hotkeyColor, intResult.unreachable)

            -- No channeling grey-out for interrupts: they are urgent actions the
            -- player may want to cancel a channel to use.

            -- Marker cues, same rules as the other surfaces. Both matter here:
            --   off-GCD   - several kicks and CCs are off the global, so you can fire one
            --               without giving up a rotation cast. That is worth knowing on the
            --               most time-critical button on screen.
            --   move-cast - interrupts and CCs frequently need to be used mid-reposition.
            ApplyCueDot(intIcon,
                MoveCastDotEnabled(ctx.profile)
                    and IsMoveCastableNow(intSpellID, BlizzardAPI.GetCachedSpellInfo(intSpellID)),
                ctx.profile and ctx.profile.showOffGcdDot and IsOffGCDSpell(intSpellID))

            SetInterruptReach(intIcon, outOfRange)

            -- Secret-aware target cast-progress bar with a kick-zone (engine-driven).
            UIAnimations.ShowInterruptCastBar(intIcon)

            -- Cast aura: cast bar textures can be secret in 12.0 - pass through
            -- unconditionally. No explicit alpha: the aura is a child of the icon
            -- and inherits its opacity; setting it again would double-apply.
            if intIcon.castAura then
                local castIcon = castBar and castBar.Icon
                local castTexture = castIcon and castIcon.GetTexture and castIcon:GetTexture()
                -- API fallback: when third-party addons hide the Blizzard cast bar,
                -- retrieve the cast icon directly from UnitCastingInfo / UnitChannelInfo.
                if not castTexture then
                    local _, _, tex = UnitCastingInfo("target")
                    if not tex then _, _, tex = UnitChannelInfo("target") end
                    -- In 12.0 combat, texture may be secret - still pass through.
                    castTexture = tex
                end
                if castTexture then
                    intIcon.castAura.iconTexture:SetTexture(castTexture)
                    if not intIcon.castAura:IsShown() then intIcon.castAura:Show() end
                else
                    if intIcon.castAura:IsShown() then intIcon.castAura:Hide() end
                end
            end

            if not intIcon:IsShown() then
                -- Only alert for a suggestion we can be sure the player will SEE. A kick goes
                -- through the secret alpha sink below, so the engine - not us - decides whether
                -- it renders; on a non-interruptible cast it lands at alpha 0. When our
                -- interruptibility read was a fail-open guess rather than a definite answer
                -- (UnitCastingInfo's notInterruptible is secret in combat, so the API fallback
                -- always guesses), that combination gives an alert for an invisible icon -
                -- reported in game as "ding but no icon". A CC takes the plain-alpha path and
                -- is always visible, so it always alerts.
                local sinkDecides = SpellDB and SpellDB.IsInterruptTypeSpell
                    and SpellDB.IsInterruptTypeSpell(intSpellID)
                local certainVisible = not sinkDecides
                    or (intResult.interruptibleKnown and intResult.interruptible ~= false)
                if CastInterruptTracker and certainVisible then
                    CastInterruptTracker.PlayInterruptAlertSound(ctx.profile)
                end
                intIcon:Show()
                intIcon.lastPlainAlpha = nil   -- fresh display: the plain write below re-applies
            end
            local iconOpacity = ctx.opacity or 1.0
            -- Hide a KICK suggestion on a non-interruptible cast via the secret-aware alpha
            -- sink (works under any cast-bar addon; never reads the secret). A CC suggestion
            -- stays visible - CC is the correct call on a non-interruptible cast.
            if SpellDB and SpellDB.IsInterruptTypeSpell and SpellDB.IsInterruptTypeSpell(intSpellID) then
                BlizzardAPI.ApplyInterruptIconAlpha(intIcon, iconOpacity)
                -- The sink writes an unreadable alpha; the plain stamp is now stale.
                intIcon.lastPlainAlpha = nil
            else
                -- Plain value: only write on change (the secret-aware branch above
                -- must stay unconditional - its alpha can't be read back).
                if intIcon.lastPlainAlpha ~= iconOpacity then
                    intIcon.lastPlainAlpha = iconOpacity
                    intIcon:SetAlpha(iconOpacity)
                end
            end
        elseif intIcon.spellID or intIcon:IsShown() then
            UIRenderer.HideInterruptIcon(intIcon)
        end
    elseif intIcon.spellID or intIcon:IsShown() then
        UIRenderer.HideInterruptIcon(intIcon)
    end

    -- Soothe (enrage-cleanse) cue: a sink-gated layer over the interrupt slot, visible only
    -- while the target is ENRAGED (dispel type 9). The cue self-gates on the enrage: its aura
    -- container refreshes itself, with no driver of ours (UISootheCue). Here we only arm it when
    -- this character has a soothe ability.
    --
    -- IT YIELDS TO A LIVE INTERRUPT SUGGESTION, and never the other way round. Two reasons,
    -- and the second is the one that makes it a rule rather than a preference:
    --   * an enrage APPLIED BY the cast in progress does not exist yet, so a cue offered
    --     during that cast is telling the player to dispel something that is not on the
    --     target - while covering the kick or CC that would have stopped it landing at all;
    --   * these two claim the same square and the layering, not the logic, used to decide it.
    --     The soothe layer is SECRET (an aura we may not read), the interrupt suggestion is
    --     PLAIN, and a plain `if` can suppress a secret layer while the reverse is impossible.
    --     So plain-above-secret is the only ordering that can be expressed at all - see
    --     Documentation/AURA_CONTAINER_12.1.md on composing plain state with the secret.
    -- Hiding the whole container is the suppression, exactly as Show() already does for the
    -- cleanse's own cooldown: our frame, our decision, no sink involved.
    if UISootheCue then
        local sid = ctx.sootheSpellID
        if ctx.profile and ctx.profile.showSootheCue == false then sid = nil end
        -- It steps aside for any other plain claim on the slot as well (ctx.slotClaimed: the
        -- Threat button, standard queue only), by the same plain-above-secret rule.
        if sid and ctx.active and not interruptShown and not ctx.slotClaimed then
            UISootheCue.Show(UISootheCue.Create(intIcon, sid, intIcon.cachedIconSize))
        elseif intIcon.sootheCue then
            UISootheCue.Hide(intIcon.sootheCue)
        end
    end
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Glow state resolver - one clear intent instead of six cascading booleans
-- ─────────────────────────────────────────────────────────────────────────────
local GLOW_NONE       = 0   -- no glow
local GLOW_ASSISTED   = 1   -- blue/white crawl (position-1 primary suggestion)
local GLOW_PROC       = 2   -- gold burst (spell is procced / critically available)
local GLOW_GAP_CLOSER = 3   -- azure crawl (gap-closer, target out of melee range)
local GLOW_BURST      = 4   -- orange crawl (burst injection, burst window active)
local GLOW_PREPARATION = 5  -- violet burst (missing preparation or safe OOC refresh)

--- Priority: gap-closer > burst > proc > critical preparation > assisted > none.
local function ResolveGlowState(position, spellID, showPrimaryGlow, showProcGlow, showGapCloserGlow)
    local isSyntheticProc = SpellQueue.IsSyntheticProc and SpellQueue.IsSyntheticProc(spellID)
    if isSyntheticProc and showGapCloserGlow then return GLOW_GAP_CLOSER end
    -- Burst cues are only injected while profile.burstCueGlow is on (SpellQueue gates
    -- the populator), so the primary-glow policy is the only renderer-side check needed.
    local isBurstCue = SpellQueue.IsBurstCue and SpellQueue.IsBurstCue(spellID)
    if isBurstCue and showPrimaryGlow then return GLOW_BURST end
    if BlizzardAPI.IsSpellProcced(spellID) and showProcGlow then return GLOW_PROC end
    if (showPrimaryGlow or showProcGlow) and IsUrgentPreparation(spellID) then return GLOW_PREPARATION end
    if position == 1 and showPrimaryGlow then return GLOW_ASSISTED end
    -- A spell displaced to position 2 - by a gap-closer injection, or by the lead setting
    -- taking the slot - keeps its blue glow, so the player knows it is still the game's
    -- next recommended cast.
    local isDisplaced = SpellQueue.IsDisplacedPrimary and SpellQueue.IsDisplacedPrimary(spellID)
    if isDisplaced and showPrimaryGlow then return GLOW_ASSISTED end
    return GLOW_NONE
end

-- Icon info for a bar item, shaped like GetCachedSpellInfo's result.
-- Cached per itemID: item icons never change, and the uncached version allocated
-- a fresh table per item icon per render pass. A miss (icon not loaded yet) is
-- deliberately NOT negative-cached so it retries until the item data streams in.
local itemIconInfoCache = {}
local function ItemIconInfo(itemID)
    local cached = itemIconInfoCache[itemID]
    if cached then return cached end
    local itemIcon = C_Item.GetItemIconByID(itemID)
    if not itemIcon then return nil end
    cached = { iconID = itemIcon }
    itemIconInfoCache[itemID] = cached
    return cached
end

--- Render slot `i` as the assist's WAIT state: slot 1, or 2 when a gap closer or a safe lead
--- was put ahead of the wait (sentinel path - GetNextCastSpell answered
--- nil in combat while the assist was available, or Forever has only sunk entries). Same
--- presentation as the placeholder-spell wait the engine hands us directly (timer icon
--- 134377 + the WAIT label), so the two shapes are indistinguishable on screen.
local function RenderWaitSlot(icon, i, ctx)
    -- On the TRANSITION into the wait only (the wait persists across ticks at 20-33Hz):
    -- the full clear, not a hand-picked subset - a partial one left the displaced
    -- spell's cue dot / casting highlight drawing over the timer and
    -- its match key answering key presses.
    if not icon.isWaitingSpell then
        ClearIconState(icon)
        ClearExecuteCue(icon)
        icon.currentID = nil
        icon.isWaitingSpell = true
        local tex = icon.iconTexture
        if tex then
            tex:SetTexture(134377)
            tex:Show()
            tex:SetDesaturated(false)
            tex:SetVertexColor(1, 1, 1)
        end
        if icon.centerText then
            icon.centerText:SetText(WAIT_LABEL)
            icon.centerText:Show()
        end
    end
    -- Same surface plumbing as the normal path: without it an overlay slot hidden
    -- by hideEmptySlots last tick would keep the wait invisible, at stale scale/alpha.
    if ctx.firstIconScale then
        local targetScale = (i == 1) and ctx.firstIconScale or 1.0
        if icon:GetScale() ~= targetScale then icon:SetScale(targetScale) end
    end
    if not icon:IsShown() then icon:Show() end
    if ctx.opacity then icon:SetAlpha(ctx.opacity) end
end

-- ─────────────────────────────────────────────────────────────────────────────
-- RenderQueueIcon: shared per-icon DPS queue render (standard queue + nameplate overlay).
-- ctx is built once per render pass by the caller and carries every per-surface
-- parameter, so the two surfaces can never drift on the icon logic again:
--   now                     GetTime() for this pass
--   inCombat                player combat state (surface-specific source)
--   updateCooldowns         throttled cooldown-refresh tick
--   spellIDs, hasSpells     the queue array and whether it has entries
--   showPrimaryGlow / showProcGlow / showGapCloserGlow
--   showHotkeys             hotkey text visible
--   lookupHotkeys           query spell hotkeys at all (text display or flash matching)
--   refreshHotkeys          force hotkey re-query this pass (bindings dirty / throttle)
--   hotkeyColor             profile hotkey color table (or nil)
--   showUsabilityTint / showCastingHighlight
--   showMoveCastDot / showOffGcdDot   marker cues (move-cast default already resolved)
--   visibleIcons            slots this surface draws (a hold never repeats a spell shown there)
--   isChanneling, channelSpellID, isCasting, castSpellID   player cast state
--   firstIconScale          per-surface scale for position 1 (nil = never touch scale)
--   opacity                 per-frame alpha (nil = never touch alpha)
--   hideEmptySlots          hide the button on an empty slot (overlay) instead of
--                           showing an empty placeholder slot (standard queue)
-- ─────────────────────────────────────────────────────────────────────────────

--- Is this spell queued at another visible slot than `i`? A hold that kept it at `i` too would
--- show the same spell twice (seen live: Heroic Strike in slots 1 and 2 while it moved up).
local function ShownElsewhere(spellIDs, spellCount, visible, i, id)
    for j = 1, math.min(spellCount, visible or spellCount) do
        if j ~= i and spellIDs[j] == id then return true end
    end
    return false
end

local function RenderQueueIcon(icon, i, ctx)
    -- WAIT sentinel first: it is a number in item-id space, and everything below
    -- treats numeric ids as spells/items - this is the one consumer that knows it.
    -- A wait that stands for a running toggle attack (the wand out-damaging every spell: keep
    -- shooting) shows that attack's own icon in its running state (dimmed, swing bar, no key)
    -- under the wait tag, not a bare timer: the timer replaced the wand the instant it was
    -- switched on, as if the press had done nothing.
    local waitFor
    if SpellQueue and ctx.spellIDs and ctx.spellIDs[i] == SpellQueue.WAIT_SENTINEL then
        if i == 1 and SpellQueue.GetWaitSpell then waitFor = SpellQueue.GetWaitSpell() end
        -- Only while it is confirmed running: on Retail (no swing state), or once the attack
        -- has stopped under a queue held through a channel, the plain wait is the true picture.
        if waitFor and BlizzardAPI.RunningAutoSwing(waitFor) == nil then waitFor = nil end
        if not waitFor then
            RenderWaitSlot(icon, i, ctx)
            return
        end
    end
    local currentTime = ctx.now
    local spellIDs = ctx.spellIDs
    local spellCount = ctx.hasSpells and #spellIDs or 0
    local spellID = ctx.hasSpells and spellIDs[i] or nil
    if waitFor then spellID = waitFor end
    local isItemEntry = spellID and spellID < 0
    local itemID = isItemEntry and -spellID or nil
    local GetCachedSpellInfo = BlizzardAPI.GetCachedSpellInfo
    local spellInfo
    if isItemEntry then
        spellInfo = ItemIconInfo(itemID)
    else
        spellInfo = spellID and GetCachedSpellInfo(spellID)
    end

    -- Position stabilization (positions 2+): hold the current spell for
    -- POSITION_HOLD_TIME before replacing it. Prevents rapid position
    -- shuffling when SpellQueue re-categorizes spells (proc gained/lost,
    -- CD expired). If the old spell is no longer anywhere in the queue
    -- (consumed/cast), allow immediate replacement. Neither hold keeps a spell that the
    -- queue now shows at another visible slot: it already has a place, and holding it here
    -- too would show it twice.
    -- Position 1: hold display briefly after a confirmed keypress so the
    -- icon doesn't change right as the player commits to it.
    if i == 1 and spellID and icon.spellID and icon.spellID ~= spellID and not waitFor then
        if icon.lastPressTime and (currentTime - icon.lastPressTime) < POSITION_HOLD_TIME
           and not ShownElsewhere(spellIDs, spellCount, ctx.visibleIcons, i, icon.spellID) then
            -- Items too (negative ids), like the positions-2+ hold below: looking an
            -- item up as a spell found nothing, cleared the slot for a tick and
            -- restarted the glow - the very flicker the hold exists to prevent.
            local heldInfo = (icon.spellID < 0) and ItemIconInfo(-icon.spellID)
                or GetCachedSpellInfo(icon.spellID)
            if heldInfo then
                spellID = icon.spellID
                spellInfo = heldInfo
                isItemEntry = spellID < 0
                itemID = isItemEntry and -spellID or nil
            end
        end
    elseif i > 1 and spellID and icon.spellID and icon.spellID ~= spellID then
        local holdElapsed = currentTime - (icon.lastSpellSetTime or 0)
        if holdElapsed < POSITION_HOLD_TIME then
            local oldStillQueued = false
            for j = 1, spellCount do
                if spellIDs[j] == icon.spellID then
                    oldStillQueued = true
                    break
                end
            end
            if oldStillQueued and not ShownElsewhere(spellIDs, spellCount, ctx.visibleIcons, i, icon.spellID) then
                local oldInfo
                if icon.spellID < 0 then
                    oldInfo = ItemIconInfo(-icon.spellID)
                else
                    oldInfo = GetCachedSpellInfo(icon.spellID)
                end
                if oldInfo then
                    spellID = icon.spellID
                    spellInfo = oldInfo
                    isItemEntry = spellID < 0
                    itemID = isItemEntry and -spellID or nil
                end
            end
        end
    end

    if spellID and spellInfo then
        local spellChanged = (icon.spellID ~= spellID)

        if spellChanged then
            -- Flash grace period: preserve previous spell/hotkey so key press
            -- still triggers flash right as the queue rotates.
            if icon.spellID then
                icon.previousSpellID = icon.spellID
                icon.spellChangeTime = currentTime
                if icon.normalizedHotkey then
                    icon.previousNormalizedHotkey = icon.normalizedHotkey
                end
            end
            icon.lastSpellSetTime = currentTime
            icon.cachedIsUsable = nil
            icon.cachedNotEnoughResources = nil
            icon.lastUsabilityCheck = nil
        end

        icon.spellID = spellID

        -- Track item state for UpdateButtonCooldowns and hotkey lookup.
        if isItemEntry then
            icon.isItem = true
            icon.itemID = itemID
            if spellChanged then
                local _, castSpellID = GetItemSpell(itemID)
                icon.itemCastSpellID = castSpellID
            end
        elseif icon.isItem then
            icon.isItem = nil
            icon.itemID = nil
            icon.itemCastSpellID = nil
        end

        local iconTexture = icon.iconTexture

        -- A form press whose key shifts first and then casts wears that ability's picture and key
        -- (SpellQueue.GetShiftFace). A slot held past the queue's change keeps the face it had: the
        -- shift has just landed and the list that named the form is gone.
        local faceID, faceHotkey
        if not isItemEntry and not waitFor then
            if spellIDs[i] == spellID then
                if SpellQueue.GetShiftFace then faceID, faceHotkey = SpellQueue.GetShiftFace(spellID) end
            elseif not spellChanged then
                faceID, faceHotkey = icon.shiftFaceID, icon.shiftFaceHotkey
            end
        end
        local faceChanged = icon.shiftFaceID ~= faceID or icon.shiftFaceHotkey ~= faceHotkey
        icon.shiftFaceID, icon.shiftFaceHotkey = faceID, faceHotkey

        -- Attack's picture changes with the form and the weapon while the spell stays the same.
        local attackIcon = spellID == AUTO_ATTACK_SPELL and BlizzardAPI.GetAttackIcon
            and BlizzardAPI.GetAttackIcon() or nil
        local attackIconChanged = icon.attackIcon ~= attackIcon
        icon.attackIcon = attackIcon

        -- Fixes missing artwork on first assignment or after UI reload.
        if spellChanged or faceChanged or attackIconChanged or not iconTexture:GetTexture() then
            local faceInfo = faceID and GetCachedSpellInfo(faceID)
            iconTexture:SetTexture(faceInfo and faceInfo.iconID or attackIcon or spellInfo.iconID)
        end

        if not iconTexture:IsShown() then
            iconTexture:Show()
        end

        -- Spell-change is an instant swap (no fade). The per-icon fade-in felt
        -- sluggish and masked rapid churn rather than smoothing it.

        -- "Waiting for..." = Assisted Combat's resource-wait indicator.
        -- Detected by iconID 134377, the shared timer icon Blizzard uses for
        -- all "Waiting for [resource]" placeholder spells. File IDs are the
        -- same across all locales, so this check is locale-safe.
        if spellChanged then
            icon.isWaitingSpell = not isItemEntry and spellInfo.iconID == 134377
        end
        local centerText = icon.centerText
        if centerText then
            icon.isWaitFor = waitFor ~= nil or nil   -- the wait tag owns the centre: no "drag" tag
            if icon.isWaitingSpell or waitFor then
                centerText:SetText(WAIT_LABEL)
                centerText:Show()
            else
                centerText:Hide()
            end
        end

        local flank = SpellQueue ~= nil and SpellQueue.NeedsFlank ~= nil and SpellQueue.NeedsFlank(spellID)
        if (icon.isFlank or false) ~= flank then
            icon.isFlank = flank
            UIRenderer.UpdatePresenceBadge(icon, ctx.showHotkeys)
        end

        -- Direct bar slot, resolved once per icon render and shared by the cooldown, range
        -- and usability reads below (false = resolved, none).
        local directSlot
        if isItemEntry then
            directSlot = ActionBarScanner.GetDirectSlotForItem and ActionBarScanner.GetDirectSlotForItem(itemID)
        else
            directSlot = ActionBarScanner.GetDirectSlotForSpell(spellID)
        end
        directSlot = directSlot or false

        -- Swipe animates smoothly once set; only refresh on change or throttle tick.
        if spellChanged or ctx.updateCooldowns then
            icon.showsAuraClock = true
            UpdateButtonCooldowns(icon, directSlot)
        end

        -- One glow at a time, so animations never layer (priority: ResolveGlowState).
        local glowState = ResolveGlowState(i, spellID, ctx.showPrimaryGlow, ctx.showProcGlow, ctx.showGapCloserGlow)
        -- A wait asks for no press: never the press glow, on a spell waiting or on the WAIT icon.
        if waitFor or icon.isWaitingSpell then glowState = GLOW_NONE end

        -- Glow hysteresis (positions 2+): require desired glow state to be
        -- stable for GLOW_HOLD_TIME before switching animations. Prevents
        -- jarring animation restarts from transient proc toggles.
        -- Position 1 always reflects current state immediately.
        -- Displaced primaries (injected down from pos 1) also bypass
        -- hysteresis so the blue glow appears instantly.
        local isDisplaced = SpellQueue.IsDisplacedPrimary and SpellQueue.IsDisplacedPrimary(spellID)
        if i > 1 then
            if spellChanged or isDisplaced or not ctx.inCombat
               or glowState == GLOW_PREPARATION or icon.lastRenderedGlow == GLOW_PREPARATION then
                -- Spell changed, displaced from pos 1, or out of combat: apply
                -- immediately. OOC there is no combat proc-flicker to smooth, and
                -- holding a glow-OFF change here is what left a proc glow stuck at
                -- position 2 after combat when rendering went idle mid-hysteresis.
                icon.lastRenderedGlow = glowState
                icon.pendingGlowState = nil
            elseif icon.lastRenderedGlow and glowState ~= icon.lastRenderedGlow then
                if icon.pendingGlowState == glowState then
                    if currentTime - (icon.pendingGlowTime or 0) >= GLOW_HOLD_TIME then
                        icon.lastRenderedGlow = glowState
                        icon.pendingGlowState = nil
                    end
                else
                    icon.pendingGlowState = glowState
                    icon.pendingGlowTime = currentTime
                end
                glowState = icon.lastRenderedGlow
            else
                icon.lastRenderedGlow = glowState
                icon.pendingGlowState = nil
            end
        end

        if glowState == GLOW_ASSISTED then
            UIAnimations.StartAssistedGlow(icon, ctx.inCombat)
            icon.hasAssistedGlow = true
        elseif icon.hasAssistedGlow then
            UIAnimations.StopAssistedGlow(icon)
            icon.hasAssistedGlow = false
        end

        if glowState == GLOW_PREPARATION then
            if icon.hasProcGlow then UIAnimations.HideProcGlow(icon) end
            if icon.hasGapCloserGlow then UIAnimations.StopGapCloserGlow(icon); icon.hasGapCloserGlow = false end
            if icon.hasBurstGlow then UIAnimations.StopBurstGlow(icon); icon.hasBurstGlow = false end
            if not icon.hasPreparationGlow then UIAnimations.ShowPreparationGlow(icon) end
        elseif glowState == GLOW_PROC then
            UIAnimations.HidePreparationGlow(icon)
            if icon.hasGapCloserGlow then UIAnimations.StopGapCloserGlow(icon); icon.hasGapCloserGlow = false end
            if icon.hasBurstGlow then UIAnimations.StopBurstGlow(icon); icon.hasBurstGlow = false end
            if not icon.hasProcGlow then UIAnimations.ShowProcGlow(icon, ctx.inCombat); icon.hasProcGlow = true end
        else
            UIAnimations.HidePreparationGlow(icon)
            if icon.hasProcGlow then UIAnimations.HideProcGlow(icon); icon.hasProcGlow = false end
            -- Stale flag guard: re-sync if external code hid the frame without clearing the flag.
            if icon.hasGapCloserGlow and icon.GapCloserHighlightFrame
                and not icon.GapCloserHighlightFrame:IsShown() then
                icon.hasGapCloserGlow = false
            end
            if icon.hasBurstGlow and icon.BurstHighlightFrame
                and not icon.BurstHighlightFrame:IsShown() then
                icon.hasBurstGlow = false
            end
            if glowState == GLOW_GAP_CLOSER and not icon.hasGapCloserGlow then
                UIAnimations.StartGapCloserGlow(icon)
                icon.hasGapCloserGlow = true
            elseif glowState ~= GLOW_GAP_CLOSER and icon.hasGapCloserGlow then
                UIAnimations.StopGapCloserGlow(icon)
                icon.hasGapCloserGlow = false
            end
            if glowState == GLOW_BURST and not icon.hasBurstGlow then
                UIAnimations.StartBurstGlow(icon)
                icon.hasBurstGlow = true
            elseif glowState ~= GLOW_BURST and icon.hasBurstGlow then
                UIAnimations.StopBurstGlow(icon)
                icon.hasBurstGlow = false
            end
        end

        -- Re-query only when action bars or bindings change.
        -- Empty results ("") are retried so the scanner's 0.25s refresh
        -- can resolve proc overrides (Infernal Bolt, Ruination, etc.)
        -- that miss on the first frame before GetOverrideSpell propagates.
        local hotkey = icon.cachedHotkey
        if spellID == AUTO_ATTACK_SPELL then
            -- Follows the queue behind it, so it is re-read every pass (cached lookups).
            hotkey = ctx.lookupHotkeys and AttackHotkey() or ""
        elseif faceHotkey then
            hotkey = ctx.lookupHotkeys and faceHotkey or ""
        elseif ctx.refreshHotkeys or spellChanged or faceChanged or not hotkey or hotkey == "" then
            if isItemEntry then
                hotkey = LookupHotkey(itemID, true, icon.itemCastSpellID)
            else
                hotkey = ctx.lookupHotkeys and LookupHotkey(spellID) or ""
            end
        end
        -- When showHotkeys is off, the match key is still kept for the flash.
        SetIconHotkey(icon, hotkey, ctx.showHotkeys)

        -- Range/usability support: slot-based (directSlot, resolved above) with spell fallback.
        -- Range is hotkey-text only, stock action-bar style; always evaluated (cheap).
        UpdateRangeHotkeyColor(icon, CheckSpellRange(spellID, directSlot, isItemEntry), ctx.hotkeyColor)

        local isChanneledSpell, isCastedSpell
        if isItemEntry then
            isChanneledSpell, isCastedSpell = false, false
        else
            isChanneledSpell, isCastedSpell = MatchActiveCast(
                spellID, ctx.isChanneling, ctx.channelSpellID, ctx.isCasting, ctx.castSpellID)
        end

        -- A queued on-next-swing ability (Heroic Strike): nothing fires until the swing, so
        -- show it in progress - casting state, and a swing bar filling to the swing it waits for.
        local queuedSwing, swingStart, swingEnd, offStart, offEnd = false, nil, nil, nil, nil
        local shotReady = false
        local autoSwing = not isItemEntry and BlizzardAPI.RunningAutoSwing(spellID)
        if autoSwing == 0 and SpellDB and SpellDB.NEXT_SWING_SPELLS[spellID] then
            isCastedSpell, queuedSwing = true, true
            swingStart, swingEnd = BlizzardAPI.GetSwingWindow(0)
        elseif autoSwing then
            -- Attack / Auto Shot / wand already running: the same "it will fire" display on its
            -- own swing (a hunter sees when to stand still for the shot), the off hand too.
            isCastedSpell, queuedSwing = true, true
            swingStart, swingEnd = BlizzardAPI.GetSwingWindow(autoSwing)
            if autoSwing == 0 then offStart, offEnd = BlizzardAPI.GetSwingWindow(1) end
            -- An auto-repeat shot whose timer has run out is ready: standing still it fires that
            -- instant (measured: within 0.06s), so the bar turns green as it completes. Stopping
            -- only then still costs an aim (0.27-0.50s after the stop, measured) - green is
            -- "ready", not a forecast.
            shotReady = autoSwing == 2 and swingEnd ~= nil and currentTime >= swingEnd
        end

        local visualState = ResolveVisualState(icon, spellID,
            -- Slot 1 is the press for right after the cast and can be pressed early (the game
            -- queues it), so a cast never greys it. A channel does: pressing would cut it short.
            isChanneledSpell, isCastedSpell, ctx.isChanneling, ctx.isCasting and i > 1,
            ctx.showUsabilityTint, ctx.inCombat, directSlot, currentTime)

        ApplyVisualState(icon, visualState, 0)  -- every slot full color
        -- Queued and waiting on its swing: pressing again does nothing. The icon dims and its
        -- hotkey gives way to a tick; the swing bar and highlight carry the "it will fire".
        if queuedSwing then
            icon.iconTexture:SetVertexColor(QUEUED_DIM, QUEUED_DIM, QUEUED_DIM)
            UIAnimations.ShowQueuedMark(icon)
        elseif icon._queuedMarkShown then
            UIAnimations.HideQueuedMark(icon)
        end

        UpdateCastingHighlight(icon, ctx.showCastingHighlight, spellID, isChanneledSpell, isCastedSpell)

        -- Cue dot: one lower-left indicator carrying both per-ability cues, split into
        -- halves when both apply.
        --   move-cast - castable while moving RIGHT NOW: base instants always, hardcasts
        --               only while a proc has made them instant, channels never. Live state,
        --               so it is re-evaluated every render.
        --   off-GCD   - starts no global cooldown, so you can fire it and move straight on.
        --               Static per spell, but still re-checked because a pooled icon changes
        --               which spell it shows.
        -- ctx.showMoveCastDot folds in the automatic default.
        local markable = not isItemEntry and not icon.isWaitingSpell
        ApplyCueDot(icon,
            markable and ctx.showMoveCastDot and IsMoveCastableNow(spellID, spellInfo),
            markable and ctx.showOffGcdDot and IsOffGCDSpell(spellID))

        -- First icon scale (overlay only; scale is icon-local, never a secret read).
        if ctx.firstIconScale then
            local targetScale = (i == 1) and ctx.firstIconScale or 1.0
            if icon:GetScale() ~= targetScale then
                icon:SetScale(targetScale)
            end
        end

        -- Channel fill animation (channels only, not hardcasts).
        if isChanneledSpell then
            if not icon._hasChannelFill then
                UIAnimations.StartChannelFill(icon)
            end
        elseif icon._hasChannelFill then
            UIAnimations.StopChannelFill(icon)
        end
        if swingEnd then
            UIAnimations.ShowSwingBar(icon, swingStart, swingEnd, false, shotReady)
        elseif icon.SwingBar then
            UIAnimations.HideSwingBar(icon)
        end
        if offEnd then
            UIAnimations.ShowSwingBar(icon, offStart, offEnd, true)
        elseif icon.OffSwingBar then
            UIAnimations.HideSwingBar(icon, true)
        end

        ApplyExecuteCue(icon, spellID)

        if not icon:IsShown() then
            icon:Show()
        end
        if ctx.opacity then
            icon:SetAlpha(ctx.opacity)
        end
    else
        ClearExecuteCue(icon)
        -- A plain wait carries no spell id.
        if icon.spellID or icon.isWaitingSpell then
            ClearIconState(icon)
        end

        if ctx.hideEmptySlots then
            icon:Hide()
        elseif not icon:IsShown() then
            icon:Show()
        end
    end
end

-- Reused ctx tables for RenderSpellQueue (avoids per-pass table allocations).
local renderCtx = {}
local interruptCtx = {}

-- Danger cue: "a mob near you is casting something lethal". One texture per nearby caster,
-- all stacked in the same spot - each one's alpha is driven from that caster's (possibly
-- secret) important-cast verdict, so ANY of them lighting up lights the cue. Stacking is what
-- replaces the OR we are not allowed to compute: the verdicts can never be read, only poured
-- into a sink. See BlizzardAPI.DriveImportantCastAlphas.
-- One slot per nameplate token, so every visible enemy has a region of its own and no mob
-- can be crowded out by scan order (the verdicts are unreadable, so we cannot rank them).
-- Forty alpha-0 textures on one frame cost nothing; being blind to the seventh caster does.
local DANGER_CUE_SLOTS = 40
local DANGER_CUE_INTERVAL = 0.2 -- scanning 40 unit tokens every frame buys nothing
local lastDangerCueAt = 0
local function UpdateImportantCastCue(addon, profile)
    local mf = addon.mainFrame
    if not mf then return end
    if not profile.showImportantCastCue then
        if mf.jacDangerCue then mf.jacDangerCue:Hide() end
        return
    end
    local cue = mf.jacDangerCue
    if not cue then
        cue = CreateFrame("Frame", nil, mf)
        cue:SetSize(48, 16)
        cue.slots = {}
        for i = 1, DANGER_CUE_SLOTS do
            -- Blizzard's own important-cast art, so the cue reads as the same language the
            -- nameplate speaks when the setting for it happens to be on.
            local t = cue:CreateTexture(nil, "OVERLAY")
            t:SetAtlas("ui-hud-nameplates-importantcast")
            t:SetAllPoints(cue)
            t:SetAlpha(0)
            cue.slots[i] = t
        end
        mf.jacDangerCue = cue
    end
    -- Clear the attached SIDE1 defensive row: the old fixed TOP+6 anchor drew the
    -- cue straight across it. Re-checked per pass (settings are runtime toggles);
    -- the SetPoint only fires when the lift actually changes.
    local UIHealthBar = UIHealthBarRef
    if not UIHealthBar then
        UIHealthBar = LibStub("JustAC-UIHealthBar", true)
        UIHealthBarRef = UIHealthBar
    end
    local lift = 6 + (UIHealthBar and UIHealthBar.AttachedDefRowDepth(profile) or 0)
    if cue.lastLift ~= lift then
        cue.lastLift = lift
        cue:SetPoint("BOTTOM", mf, "TOP", 0, lift)
    end
    cue:Show()
    local now = GetTime()
    if now - lastDangerCueAt < DANGER_CUE_INTERVAL then return end
    lastDangerCueAt = now
    if BlizzardAPI and BlizzardAPI.DriveImportantCastAlphas then
        BlizzardAPI.DriveImportantCastAlphas(cue.slots, 1)
    end
end

-- Small ST / CLEAVE / AOE readout above the queue (debug mode only) so the active
-- context is a glance, not guesswork. Lazily created; hidden when debug is off.
local function UpdateContextIndicator(addon, profile)
    local mf = addon.mainFrame
    if not mf then return end
    if not profile.debugMode then
        if mf.jacContextTag then mf.jacContextTag:Hide() end
        return
    end
    if not mf.jacContextTag then
        local fs = mf:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("BOTTOMLEFT", mf, "TOPLEFT", 0, 2)
        mf.jacContextTag = fs
    end
    local ctx = SpellQueue.DebugContextState and SpellQueue.DebugContextState()
    local arch = ctx and ctx.arch
    local label, color
    if arch == "aoe" then
        label, color = "AOE", "ff44ff44"
    elseif arch == "cleave" then
        label, color = "CLEAVE", "ffffcc44"
    else
        label, color = "ST", "ff8888ff"
    end
    mf.jacContextTag:SetText("|c" .. color .. label .. "|r")
    mf.jacContextTag:Show()
end

--- On-screen cue for situational sets: a small tag above the panel naming every set
--- currently switched OFF, so hidden cooldowns are never silently hidden. Event-driven
--- (toggle, spec change) rather than per-frame - the state changes a few times a
--- session, not per tick. Hidden when every set is active.
function UIRenderer.RefreshSetIndicator(addon)
    local mf = addon and addon.mainFrame
    if not mf or not SpellQueue or not SpellQueue.IsSetActive then return end
    local off = {}
    for slot = 1, (SpellQueue.SET_SLOTS or 3) do
        if not SpellQueue.IsSetActive(slot) then
            off[#off + 1] = addon.GetSituationalSetName and addon:GetSituationalSetName(slot) or tostring(slot)
        end
    end
    if #off == 0 then
        if mf.jacSetTag then mf.jacSetTag:Hide() end
        return
    end
    if not mf.jacSetTag then
        local fs = mf:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        fs:SetPoint("BOTTOMRIGHT", mf, "TOPRIGHT", 0, 2)
        fs:SetJustifyH("RIGHT")
        mf.jacSetTag = fs
    end
    mf.jacSetTag:SetText("|cffff8844" .. string.format(L["Set Off Tag"], table.concat(off, ", ")) .. "|r")
    mf.jacSetTag:Show()
end

--- The icons and the detached frame were rebuilt (mouse-enabled again): the next
--- ApplyInteractionMode must run even though the mode itself did not change.
function UIRenderer.ResetInteractionMode()
    lastInteraction = nil
end

--- Give every panel frame its share of the mouse. The panel takes clicks only while it is
--- unlocked and out of combat (or while the game's Edit Mode is open); locked or in combat its
--- icons keep their tooltips and every click goes to the game world; click-through takes nothing.
--- Runs on CHANGE from the render loop, and DIRECTLY where a change must not wait for it: lock
--- and reset (the loop can be stopped) and both combat events (a panel docked to the target frame
--- cannot change its mouse once combat lockdown has begun).
function UIRenderer.ApplyInteractionMode(addon, profile)
    if not (addon and profile) then return end
    -- Turning the mouse off under a held button would leave the panel on the cursor.
    if addon.isDragging then return end
    local mode = profile.panelInteraction or "unlocked"
    local inCombat = isInCombat or InCombatLockdown()
    local editing = EditingPanel()
    local tooltipMode = profile.tooltipMode or "outOfCombat"
    local level
    if editing or (mode == "unlocked" and not inCombat) then
        level = "full"
    elseif mode == "clickthrough" or tooltipMode == "never"
        or (tooltipMode == "outOfCombat" and inCombat) then
        level = "off"
    else
        level = "hover"
    end
    -- Combat is in the key even where the level is the same: frames that refused a change during
    -- the fight are written once it ends.
    local key = level .. (inCombat and ":combat" or "") .. (editing and ":edit" or "")
    if lastInteraction == key then return end
    lastInteraction = key
    iconMouseLevel = level

    for _, icon in ipairs(addon.spellIcons or {}) do SetMouse(icon, level) end
    SetMouse(addon.interruptIcon, level)
    SetMouse(addon.threatIcon, level)
    for _, icon in ipairs(addon.defensiveIcons or {}) do
        SetMouse(icon, icon._defVisible and level or "off")
    end
    if addon.maintenanceIcon then
        SetMouse(addon.maintenanceIcon, addon.maintenanceIcon._defVisible and level or "off")
    end

    -- The frames behind the icons and the drag handles have no tooltip of their own worth a
    -- hover: they take the mouse only where the panel can be moved.
    local panelLevel = level == "full" and "full" or "off"
    SetMouse(addon.mainFrame, panelLevel)
    SetMouse(addon.defensiveFrame, panelLevel)
    for _, tab in ipairs({ addon.grabTab or false, addon.defensiveGrabTab or false }) do
        if tab then
            if not (InCombatLockdown() and tab:IsProtected()) then tab:SetShown(panelLevel == "full") end
            SetMouse(tab, panelLevel)
        end
    end
    UIFrameFactory.ShowHandlesForEditMode(addon)
end

--- @param nothingToPress boolean|nil the player's spells cannot be cast at all (dead, a vehicle, paused): hide
function UIRenderer.RenderSpellQueue(addon, spellIDs, nothingToPress)
    if not addon then return end
    local spellIconsRef = addon.spellIcons

    local profile = BlizzardAPI and BlizzardAPI.GetProfile()
    if not profile then return end

    UpdateContextIndicator(addon, profile)
    UpdateImportantCastCue(addon, profile)

    local currentTime = GetTime()
    local hasSpells = spellIDs and #spellIDs > 0
    local spellCount = hasSpells and #spellIDs or 0
    
    -- Visibility conditions (OOC, healer, mounted, hostile target) are owned by
    -- SpellQueue; UIRenderer only checks display mode. An empty queue is not a reason to hide:
    -- the panel keeps its place with empty slots, and the defensive row and bars stay with it.
    local displayMode = profile.displayMode or "queue"
    -- "Show in" is checked HERE rather than in SpellQueue's visibility gate: that gate
    -- empties the build the nameplate overlay shares, so hiding this panel in raids would
    -- blank the overlay too.
    -- In Edit Mode the panel shows even with nothing to suggest, so it can be placed.
    local shouldShowFrame = displayMode ~= "disabled"
        and displayMode ~= "overlay"
        and (EditingPanel()
            or (not nothingToPress
                and SpellQueue.ShouldShowQueue()
                and not BlizzardAPI.HiddenInContent(profile.hideIn)))

    local frameStateChanged = (lastFrameState.shouldShow ~= shouldShowFrame)
    local spellCountChanged = (lastFrameState.spellCount ~= spellCount)
    
    local maxIcons = profile.maxIcons
    local textOverlays = profile.textOverlays
    local glowMode = profile.glowMode or "all"
    local showPrimaryGlow = (glowMode == "all" or glowMode == "primaryOnly")
    local showProcGlow = (glowMode == "all" or glowMode == "procOnly")
    local showGapCloserGlow = showPrimaryGlow  -- the gap closer wears the movement glow wherever primary glows show
    local showUsabilityTint = profile.showUsabilityTint ~= false
    local showCastingHighlight = profile.greyOutWhileCasting ~= false  -- Casting Feedback drives the border too
    
    -- Cast/channel state for this pass. UpdateDefensiveVisualState reads it for the defensive
    -- icons of both surfaces; the overlay resolves its own for its queue icons.
    isChanneling, channelSpellID, isCasting, castSpellID =
        ResolvePlayerCastState(profile, addon.defensiveIcons)

    -- Cooldown throttle: shared by defensive and offensive icon updates below.
    local shouldUpdateCooldowns = (currentTime - lastCooldownUpdate) >= COOLDOWN_UPDATE_INTERVAL
    if shouldUpdateCooldowns then
        lastCooldownUpdate = currentTime
    end

    -- Update defensive icon visual states every frame (channeling + usability +
    -- proc glow), giving them the same responsiveness as offensive queue icons.
    -- Also refresh hotkeys when bindings change and poll cooldown widgets so CD
    -- resets (talent procs) are reflected promptly.
    if addon.defensiveIcons then
        for _, defIcon in ipairs(addon.defensiveIcons) do
            if defIcon:IsShown() then
                UIRenderer.UpdateDefensiveVisualState(defIcon)
                -- Hotkey refresh: re-lookup when bindings changed or cached value
                -- is empty (proc override may not have propagated on first frame).
                if hotkeysDirty or not defIcon.cachedHotkey or defIcon.cachedHotkey == "" then
                    local defID = defIcon.currentID
                    if defID then
                        local defHotkey = LookupHotkey(defID, defIcon.isItem, defIcon.itemCastSpellID)
                        local defShowHotkeys = ShowHotkeys(textOverlays)
                        SetIconHotkey(defIcon, defHotkey, defShowHotkeys)
                    end
                end
                -- Throttled cooldown widget refresh.
                if shouldUpdateCooldowns then
                    UpdateButtonCooldowns(defIcon)
                end
            end
        end
    end

    -- Offensive icon rendering requires spellIcons; defensive loop above runs regardless.
    if not spellIconsRef then return end

    local showHotkeys = ShowHotkeys(textOverlays)
    local showFlash = profile.showFlash ~= false

    -- Glow frames at incorrect scale appear when hidden with active glows.
    if not shouldShowFrame then
        for i = 1, maxIcons do
            local icon = spellIconsRef[i]
            if icon then
                UIAnimations.StopAllGlows(icon)
                -- StopAllGlows doesn't know the execute cue's frameKey; without this
                -- the orange rim survives the hide with _executeCue still true.
                ClearExecuteCue(icon)
            end
        end
    end

    -- ── Position 0, one slot by urgency: interrupt, then threat, then soothe ──────
    -- The threat press is decided first, so the soothe cue (rendered with the interrupt) can
    -- step aside for it; the Threat button itself steps aside for a shown interrupt.
    local threatID
    if addon.threatIcon then
        local DE = DefensiveEngineRef
        if not DE then
            DE = LibStub("JustAC-DefensiveEngine", true)
            DefensiveEngineRef = DE
        end
        threatID = DE and DE.GetThreatCue and DE.GetThreatCue(profile, shouldShowFrame and isInCombat)
    end
    local intIcon = addon.interruptIcon
    if intIcon then
        local soothe = addon.resolvedSoothe
        local ictx = interruptCtx
        ictx.now                = currentTime
        ictx.updateCooldowns    = shouldUpdateCooldowns
        ictx.active             = shouldShowFrame
        ictx.resolvedInterrupts = addon.resolvedInterrupts
        ictx.interruptMode      = profile.interruptMode
        ictx.spellIDs           = spellIDs
        ictx.profile            = profile
        ictx.showHotkeys        = showHotkeys
        ictx.hotkeyColor        = textOverlays and textOverlays.hotkey and textOverlays.hotkey.color
        ictx.opacity            = nil   -- a mainFrame child: inherits frameOpacity, must not apply it twice
        ictx.sootheSpellID      = soothe and soothe[1] and soothe[1].spellID
        ictx.slotClaimed        = threatID ~= nil   -- a plain claim below the interrupt
        UIRenderer.RenderInterruptSlot(intIcon, ictx)
    end
    if addon.threatIcon then
        -- The soothe cue's visibility is secret, so it cannot push the Threat button aside;
        -- a shown interrupt can.
        if intIcon and intIcon:IsShown() then threatID = nil end
        UIRenderer.RenderThreatSlot(addon.threatIcon, threatID, shouldUpdateCooldowns, showHotkeys,
            textOverlays and textOverlays.hotkey and textOverlays.hotkey.color)
    end

    -- Move-cast dot visibility: explicit profile toggle, or the automatic
    -- default (SpellDB.MoveCuesByDefault) when the player hasn't set it.
    local showMoveCastDot = MoveCastDotEnabled(profile)

    if shouldShowFrame then
        -- Per-pass ctx for the shared icon renderer (see RenderQueueIcon docs).
        local ctx = renderCtx
        ctx.now                 = currentTime
        ctx.inCombat            = isInCombat
        ctx.updateCooldowns     = shouldUpdateCooldowns
        ctx.spellIDs            = spellIDs
        ctx.hasSpells           = hasSpells
        ctx.showPrimaryGlow     = showPrimaryGlow
        ctx.showProcGlow        = showProcGlow
        ctx.showGapCloserGlow   = showGapCloserGlow
        ctx.showHotkeys         = showHotkeys
        ctx.lookupHotkeys       = showHotkeys or showFlash
        ctx.refreshHotkeys      = hotkeysDirty
        ctx.hotkeyColor         = textOverlays and textOverlays.hotkey and textOverlays.hotkey.color
        ctx.showUsabilityTint   = showUsabilityTint
        ctx.showCastingHighlight = showCastingHighlight
        ctx.showMoveCastDot     = showMoveCastDot
        ctx.showOffGcdDot       = profile.showOffGcdDot
        ctx.isChanneling        = isChanneling
        ctx.channelSpellID      = channelSpellID
        ctx.isCasting           = isCasting
        ctx.castSpellID         = castSpellID
        ctx.firstIconScale      = nil
        ctx.opacity             = nil
        ctx.hideEmptySlots      = nil
        ctx.visibleIcons        = maxIcons

        for i = 1, maxIcons do
            local icon = spellIconsRef[i]
            if icon then
                RenderQueueIcon(icon, i, ctx)
            end
        end
    end
    
    hotkeysDirty = false
    
    -- fadeOut's OnFinished can hide the frame after shouldShow flipped back to true
    -- (e.g. spells briefly cleared during Fel Rush), so also check for desync.
    if addon.mainFrame then
        local isFadingOut = addon.mainFrame.fadeOut and addon.mainFrame.fadeOut:IsPlaying()
        local actuallyVisible = addon.mainFrame:IsShown() and not isFadingOut
        local visibilityDesynced = shouldShowFrame ~= actuallyVisible

        if frameStateChanged or spellCountChanged or visibilityDesynced then
            if shouldShowFrame then
                if not addon.mainFrame:IsShown() or isFadingOut then
                    if isFadingOut then
                        addon.mainFrame.fadeOut:Stop()
                    end
                    addon.mainFrame:Show()
                    addon.mainFrame:SetAlpha(0)
                    if addon.mainFrame.fadeIn then
                        addon.mainFrame.fadeIn:Play()
                        addon.mainFrame.fadeInStartedAt = currentTime
                    else
                        addon.mainFrame:SetAlpha(profile.frameOpacity or 1.0)
                    end
                end
            else
                if addon.mainFrame:IsShown() then
                    if addon.mainFrame.fadeOut and not isFadingOut then
                        if addon.mainFrame.fadeIn and addon.mainFrame.fadeIn:IsPlaying() then
                            addon.mainFrame.fadeIn:Stop()
                        end
                        addon.mainFrame.fadeOut:Play()
                    else
                        if not addon.mainFrame.fadeOut then
                            addon.mainFrame:Hide()
                            addon.mainFrame:SetAlpha(0)
                        end
                    end
                end
            end
        end
    end
    
    UIRenderer.ApplyInteractionMode(addon, profile)
    
    -- Skip if fade animation is playing to avoid interrupting it.
    local frameOpacity = profile.frameOpacity or 1.0
    if addon.mainFrame then
        local mf = addon.mainFrame
        local fadingIn = mf.fadeIn and mf.fadeIn:IsPlaying()
        -- A STALLED fade-in is not a fade-in. The animation is 0.1s, yet on a fresh
        -- reload the client leaves it "playing" at alpha 0 for ~3s (animation groups
        -- do not advance until the frame has been laid out once, and that first paint
        -- is deferred at load) - and this sweep politely deferred to it the whole time,
        -- so BOTH queues sat painted and invisible until the engine got round to it
        -- (traced live: parent alpha 0.00, fadeIn=true, from 0.07s to ~3.5s). Past a
        -- generous multiple of its own duration, stop the stalled group and set the
        -- alpha directly. Never touches a fade that is genuinely running.
        if fadingIn and mf.fadeInStartedAt and (currentTime - mf.fadeInStartedAt) > 0.5 then
            mf.fadeIn:Stop()
            fadingIn = false
        end
        local isFading = fadingIn or (mf.fadeOut and mf.fadeOut:IsPlaying())
        if not isFading then
            mf:SetAlpha(frameOpacity)
        end
    end
    -- Apply frameOpacity to the detached defensive container (its icons inherit it).
    if addon.defensiveFrame then
        local df = addon.defensiveFrame
        local fadingIn = df.fadeIn and df.fadeIn:IsPlaying()
        -- Same stalled-fade rescue as the main frame above.
        if fadingIn and df.fadeInStartedAt and (currentTime - df.fadeInStartedAt) > 0.5 then
            df.fadeIn:Stop()
            fadingIn = false
        end
        local isFading = fadingIn or (df.fadeOut and df.fadeOut:IsPlaying())
        if not isFading then
            df:SetAlpha(frameOpacity)
        end
    end
    -- Attached defensive icons are mainFrame children and inherit its alpha above.
    -- No per-icon sweep: their own alpha is their VISIBILITY (0 = hidden, see
    -- SetDefensiveIconVisible), and a sweep here re-showed every emptied slot's
    -- chrome and squared the opacity of the shown ones.
    
    lastFrameState.shouldShow = shouldShowFrame
    lastFrameState.spellCount = spellCount
end

function UIRenderer.OpenHotkeyOverrideDialog(addon, id)
    if not addon or not id then return end

    local isItem = id < 0
    local displayName, displayIcon

    if isItem then
        local itemID = -id
        local itemName, _, _, _, _, _, _, _, _, itemIcon = C_Item.GetItemInfo(itemID)
        displayName = itemName or ("Item #" .. itemID)
        displayIcon = itemIcon or (C_Item.GetItemIconByID and C_Item.GetItemIconByID(itemID)) or 134400
    else
        local spellInfo = BlizzardAPI.GetCachedSpellInfo(id)
        if not spellInfo then return end
        displayName = spellInfo.name
        displayIcon = spellInfo.iconID or 0
    end

    StaticPopupDialogs["JUSTAC_HOTKEY_OVERRIDE"] = {
        text = "Set custom hotkey display for:\n|T" .. displayIcon .. ":16:16:0:0|t " .. displayName,
        button1 = "Set",
        button2 = CANCEL or "Cancel",   -- the popup's own cancel button: Escape does the same
        button3 = REMOVE or "Remove",   -- OnAlt
        hasEditBox = true,
        editBoxWidth = 200,
        OnShow = function(self)
            local currentHotkey = addon:GetHotkeyOverride(self.data.id) or ""
            self.EditBox:SetText(currentHotkey)
            self.EditBox:HighlightText()
            self.EditBox:SetFocus()
        end,
        OnAccept = function(self)
            local newHotkey = self.EditBox:GetText()
            addon:SetHotkeyOverride(self.data.id, newHotkey)
        end,
        OnAlt = function(self)
            addon:SetHotkeyOverride(self.data.id, nil)
        end,
        EditBoxOnEnterPressed = function(self)
            local newHotkey = self:GetText()
            addon:SetHotkeyOverride(self:GetParent().data.id, newHotkey)
            self:GetParent():Hide()
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
    }

    if UIFrameFactory then
        UIFrameFactory.ShowPopupAbove("JUSTAC_HOTKEY_OVERRIDE", { id = id })
    else
        StaticPopup_Show("JUSTAC_HOTKEY_OVERRIDE", nil, nil, { id = id })
    end
end

function UIRenderer.SetCombatState(inCombat)
    isInCombat = inCombat
end

UIRenderer.ResolvePlayerCastState = ResolvePlayerCastState

UIRenderer.MoveCastDotEnabled    = MoveCastDotEnabled
UIRenderer.RenderQueueIcon       = RenderQueueIcon
UIRenderer.NormalizeHotkey       = NormalizeHotkey   -- the soothe cue stamps its own match key
UIRenderer.ShowHotkeys           = ShowHotkeys
