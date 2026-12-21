-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: the Missing From Bars queue stage. Out of combat, a spell the queue shows that is on
-- none of the player's action bars (and in none of their bound macros) leads the queue, so the
-- gap is seen and fixed before the pull instead of found in the middle of one. The icon marks
-- it and lets the player drag it onto a bar (UIRenderer.UpdatePresenceBadge,
-- UIFrameFactory.EnableSpellPickup). Both clients, every list. Hiding the spell (the
-- blacklist) removes it from the queue and so from here.
-- Also the shift macro's face (the ability a form press is shown as when its key shifts first) and
-- the moment a form press needs to show in the game's answers.
-- Extends the JustAC-SpellQueue library. Loaded by JustAC.toc after SpellQueue.lua.
local SUBMAJOR, SUBMINOR = "JustAC-SpellQueue-Bars", 1
local Sub = LibStub:NewLibrary(SUBMAJOR, SUBMINOR)
if not Sub then return end
local SpellQueue = LibStub("JustAC-SpellQueue", true)
if not SpellQueue then return end
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local ActionBarScanner = LibStub("JustAC-ActionBarScanner", true)

local type = type
local pairs = pairs
local table_remove, table_insert = table.remove, table.insert

local lastCtx = SpellQueue._lastCtx
local AUTO_ATTACK_SPELL = 6603   -- led by a /startattack macro's key or by none: never a spell to place

--------------------------------------------------------------------------------
-- Reminders the player turned off: profile.missingBarIgnored, [spell name] = true. By name,
-- so one answer covers every rank of a spell; a spell with no readable name keys on its id.
-- The spell stays in the queue (hiding it is the blacklist's job): only the mark, the drag
-- hint and the move to the front stop. Cleared as a whole from the settings.
--------------------------------------------------------------------------------
local function IgnoreKey(spellID)
    local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
    if type(name) == "string" and name ~= ""
       and not (BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(name)) then
        return name
    end
    return spellID
end

function SpellQueue.IsMissingBarIgnored(spellID, profile)
    local list = profile and profile.missingBarIgnored
    if type(list) ~= "table" or not spellID then return false end
    return list[IgnoreKey(spellID)] == true
end

--- @param ignored boolean true stops the reminder for this spell, false brings it back
function SpellQueue.SetMissingBarIgnored(spellID, profile, ignored)
    if not (profile and spellID) then return end
    if type(profile.missingBarIgnored) ~= "table" then
        if not ignored then return end
        profile.missingBarIgnored = {}
    end
    profile.missingBarIgnored[IgnoreKey(spellID)] = ignored and true or nil
end

--- How many reminders are turned off.
function SpellQueue.CountMissingBarIgnored(profile)
    local count = 0
    for _ in pairs(type(profile and profile.missingBarIgnored) == "table" and profile.missingBarIgnored or {}) do
        count = count + 1
    end
    return count
end

--- Bring every reminder back.
function SpellQueue.ClearMissingBarIgnored(profile)
    if profile then profile.missingBarIgnored = nil end
end

--- Out of combat: the first shown spell that is on no action bar moves to the front. In combat
--- the order is the rotation's alone (the icon still marks a spell that cannot be pressed).
--- Retail's game pick keeps slot 1, as in every other stage.
--- `queue` is the finished list (after the finalize stage dropped second pet summons and buff
--- alternatives), so an alternative the player has on a key is never traded for one they do
--- not. With hotkey labels hidden the icon cannot say why a spell leads, so nothing moves.
function SpellQueue._StageMissingBar(b, queue)
    lastCtx.missingBar = nil
    if b.inCombat or type(queue) ~= "table" or #queue < 1 then return end
    if not (ActionBarScanner and ActionBarScanner.GetSpellPresence) then return end
    local overlays = b.profile and b.profile.textOverlays
    if overlays and overlays.hotkey and overlays.hotkey.show == false then return end
    local first = 1
    if BlizzardAPI and BlizzardAPI.HasGamePick and BlizzardAPI.HasGamePick() and b.leadMode ~= "mylist" then
        first = 2
    end
    for i = first, #queue do
        local id = queue[i]
        -- Secrecy first: a secret id may not be compared, even with zero.
        if not (BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(id))
           and type(id) == "number" and id > 0 and id ~= AUTO_ATTACK_SPELL
           and ActionBarScanner.GetSpellPresence(id) == "absent"
           and not SpellQueue.IsMissingBarIgnored(id, b.profile) then
            if i > first then
                table_remove(queue, i)
                table_insert(queue, first, id)
            end
            lastCtx.missingBar = id
            return
        end
    end
end

--------------------------------------------------------------------------------
-- A form press on a macro that shifts first and then casts ("/cast [nostance:1] Bear Form; Maul"):
-- the player hits that key twice. So the form press is shown as the ability, with that key, and the
-- icon does not change when the form does. Only the face: the queue's entry stays the form press,
-- so cost, readiness and range are the form's.
--------------------------------------------------------------------------------
local FACE_SECONDS = 0.25   -- read per icon per render; macros and cooldowns move slower than that
local faces = {}            -- [form spell] = { at, id, hotkey, attackID, attackKey }

--- What the keys that shift into a listed form and then cast offer: `id`, `hotkey` the best ability
--- of the form's list that is on one, not on cooldown, not a cooldown saved for a harder fight and
--- not short of the points it costs (combo points); `attackID`, `attackKey` the best that starts auto attack, a key needing no modifier
--- first. nil when the list keeps no such form.
local function ShiftKeys(formSpellID)
    local RI = LibStub("JustAC-RotationImport", true)
    if SpellQueue._rotationIsCustom or not (formSpellID and formSpellID > 0 and RI and RI.PressesAfterForm) then return nil end
    local entry = RI.GetEntry(formSpellID, lastCtx.simcCtx)
    if not (entry and entry.form == true) then return nil end
    local now = GetTime()
    local face = faces[formSpellID]
    if not face then
        face = {}
        faces[formSpellID] = face
    elseif now - face.at < FACE_SECONDS then
        return face
    end
    wipe(face)
    face.at = now
    local FormCache = LibStub("JustAC-FormCache", true)
    local formIndex = FormCache and FormCache.GetFormIDBySpellID and FormCache.GetFormIDBySpellID(formSpellID)
    if not (formIndex and ActionBarScanner and ActionBarScanner.GetShiftMacroHotkey) then return face end
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local presses = RI.PressesAfterForm(formSpellID, lastCtx.simcCtx) or {}
    local attackPlain = false
    local points, resource
    if BlizzardAPI.GetClassResourcePoints then
        local _
        points, _, resource = BlizzardAPI.GetClassResourcePoints()
    end
    for i = 1, #presses do
        local id = presses[i]
        local hotkey, needsModifier = ActionBarScanner.GetShiftMacroHotkey(id, formSpellID, formIndex)
        if hotkey then
            if not face.id and not (BlizzardAPI.IsSpellReady and BlizzardAPI.IsSpellReady(id) == false)
               and ((SpellQueue.IsPinnedAlwaysShow and SpellQueue.IsPinnedAlwaysShow(id))
                    or not (SpellQueue._HoldAutomaticBurst and SpellQueue._HoldAutomaticBurst(id, SpellQueue._b)))
               and not (SpellQueue._MissingMinimumResource and SpellQueue._MissingMinimumResource(id, points, resource)) then
                face.id, face.hotkey = id, hotkey
            end
            if not attackPlain and SpellDB and SpellDB.StartsAutoAttack and SpellDB.StartsAutoAttack(id)
               and not (face.attackID and needsModifier) then
                face.attackID, face.attackKey, attackPlain = id, hotkey, not needsModifier
            end
        end
    end
    return face
end

--- The key shown on that face: one the player set by hand (for what a click on the icon is about,
--- or for the ability shown) before the macro's.
local function FaceKey(formSpellID, id, key)
    local own = key and ActionBarScanner and ActionBarScanner.GetOwnHotkey
    if not own then return key end
    return own(SpellQueue.GetClickedSpell(formSpellID)) or own(id) or key
end

--- The ability a listed form press is shown as, and its key, or nil for the form's own face. A
--- stance press standing in for a gap closer (_StageGapCloser) wears that closer, on every list.
function SpellQueue.GetShiftFace(formSpellID)
    local closer = SpellQueue._closerShift
    if closer and closer.form == formSpellID then
        return closer.id, FaceKey(formSpellID, closer.id, closer.key)
    end
    local face = ShiftKeys(formSpellID)
    if not (face and face.id) then return nil end
    return face.id, FaceKey(formSpellID, face.id, face.hotkey)
end

--- The ability a click on this icon is about: the closer a stance press stands in for, else itself.
function SpellQueue.GetClickedSpell(spellID)
    local closer = SpellQueue._closerShift
    if closer and closer.form == spellID then return closer.id end
    return spellID
end

--- The ability whose key shifts into a listed form and then starts auto attack, and that key.
function SpellQueue.GetShiftAttackKey(formSpellID)
    local face = ShiftKeys(formSpellID)
    if not face then return nil end
    return face.attackID, face.attackKey
end

--------------------------------------------------------------------------------
-- A form press counts as done once it lands. The game reports the new form, and the power that
-- comes with it, up to 0.22 s after the cast succeeded (level 11 druid capture, 2026-12-02); a build
-- in between was made for the old form and flashed Wrath after Bear Form in 4 of 8 shifts. So the
-- queue keeps what it showed until the form id moves. Forever only: elsewhere the game picks.
--------------------------------------------------------------------------------
local FORM_SETTLE_SECONDS = 0.3   -- at most, for a form whose id never moves
local settleUntil, builtInForm = 0, nil

local function FormID()
    return GetShapeshiftFormID and GetShapeshiftFormID() or 0
end

--- The player's cast succeeded: is it a form or stance press?
function SpellQueue.NoteFormPress(spellID)
    if not (spellID and BlizzardAPI and BlizzardAPI.IsForever and BlizzardAPI.IsForever()) then return end
    if BlizzardAPI.IsSecretValue(spellID) then return end
    local FormCache = LibStub("JustAC-FormCache", true)
    if FormCache and FormCache.GetFormIDBySpellID and FormCache.GetFormIDBySpellID(spellID) then
        settleUntil = GetTime() + FORM_SETTLE_SECONDS
    end
end

--- Has a form press landed while the game still reports the form the last build was made in?
function SpellQueue._FormSettling(now)
    if now >= settleUntil then return false end
    if FormID() == builtInForm then return true end
    settleUntil = 0
    return false
end

--- A build starts: remember the form it is made in.
function SpellQueue._NoteBuildForm()
    builtInForm = FormID()
end
