-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: the Missing From Bars queue stage. Out of combat, a spell the queue shows that is on
-- none of the player's action bars (and in none of their bound macros) leads the queue, so the
-- gap is seen and fixed before the pull instead of found in the middle of one. The icon marks
-- it and lets the player drag it onto a bar (UIRenderer.UpdatePresenceBadge,
-- UIFrameFactory.EnableSpellPickup). Both clients, every list. Hiding the spell (the
-- blacklist) removes it from the queue and so from here.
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
