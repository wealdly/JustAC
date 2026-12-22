-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Town Mode. In a city or inn, out of combat and with no live enemy targeted, a speed
-- ability the player can use leads the queue. The rest of the queue follows it: nothing is hidden.
-- And fishing (WoW Forever), in the same way: a fishing pole in hand is the player saying so, so it
-- needs no setting. Hiding Fishing turns it off.
-- Extends the JustAC-SpellQueue library. Loaded by JustAC.toc after SpellQueue.lua.
local SUBMAJOR, SUBMINOR = "JustAC-SpellQueue-Town", 1
local Sub = LibStub:NewLibrary(SUBMAJOR, SUBMINOR)
if not Sub then return end
local SpellQueue = LibStub("JustAC-SpellQueue", true)
if not SpellQueue then return end
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local SpellDB = LibStub("JustAC-SpellDB", true)
local RotationImport = LibStub("JustAC-RotationImport", true)

local C_Item = C_Item
local C_UnitAuras = C_UnitAuras
local GetShapeshiftFormID = GetShapeshiftFormID
local IsMounted = IsMounted
local IsOutdoors = IsOutdoors
local IsPlayerMoving = IsPlayerMoving
local IsResting = IsResting
local IsStealthed = IsStealthed
local UnitChannelInfo = UnitChannelInfo
local UnitClass = UnitClass
local UnitOnTaxi = UnitOnTaxi
local pcall, rawequal, wipe = pcall, rawequal, wipe
local table_insert, table_remove = table.insert, table.remove

-- Speed abilities per class, best first. form: the GetShapeshiftFormID the spell needs (Dash: Cat).
-- outdoors: the spell's own attribute (SpellMisc) on that client; on Retail, Travel Form's is on the
-- land form it turns into (165961). indoors: the talent's replacement without that limit
-- (Improved Ghost Wolf). aura: the buff, where it is not the spell itself. Form and outdoors are
-- asked here because the usable check may not cover them.
local FOREVER_BOOSTS = {
    DRUID  = { { id = 1850, form = 1 }, { id = 783, outdoors = true } },   -- Dash, Travel Form
    SHAMAN = { { id = 2645, outdoors = true, indoors = 1238640 } },   -- Ghost Wolf
    HUNTER = { { id = 5118 } },                                  -- Aspect of the Cheetah
    ROGUE  = { { id = 2983 } },                                  -- Sprint
}
local RETAIL_BOOSTS = {
    DRUID  = { { id = 783, outdoors = true } },
    SHAMAN = { { id = 2645 } },
    ROGUE  = { { id = 2983 } },
}
-- Racial, after the class's own: Skysight (Skyborne), +15% for 30 s.
local FOREVER_RACIALS = { { id = 1259686, aura = 1259688 } }
local NONE = {}
-- Aspect of the Pack: the same speed as Cheetah, for the group.
local PACK = 13159
-- GetShapeshiftFormID of the forms that already travel fast: Travel, Aquatic, Ghost Wolf, Flight.
local FAST_FORMS = { [3] = true, [4] = true, [16] = true, [27] = true, [29] = true }

-- Fishing, highest rank first, and what it needs in hand: item class 2 (weapon), subclass 20
-- (fishing pole), as SpellEquippedItems gives it. On Retail fishing needs no pole in hand.
local FISHING = { 18248, 7732, 7731, 7620 }
local WEAPON, FISHING_POLE = 2, 2 ^ 20
-- Lures, strongest first (ItemSparse, build 1.60.1.71542): +100, +75, +75, +60, +50, +50, +25, +25.
local LURES = { 6533, 7307, 6532, 291005, 6811, 6530, 6529, 268880 }

local placed = {}        -- what the last build put first, in order
local placedFishing = false

--- A plain true from a client call; anything missing, denied, secret or false is false.
local function Confirmed(fn, ...)
    if not fn then return false end
    local ok, value = pcall(fn, ...)
    return ok and not BlizzardAPI.IsSecretValue(value) and value == true
end

--- Is this aura on the player? Unreadable counts as on: no ability is offered on a guess.
local function AuraUp(spellID)
    local get = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
    if not get then return true end
    local ok, aura = pcall(get, spellID)
    return not ok or BlizzardAPI.IsSecretValue(aura) or aura ~= nil
end

--- Is this ability's speed on the player already, at any rank?
local function BoostUp(boost)
    if boost.aura then return AuraUp(boost.aura) end
    local chain = RotationImport.RankChain(boost.id)
    if not chain then return AuraUp(boost.id) end
    for r = 1, #chain do
        if AuraUp(chain[r]) then return true end
    end
    return false
end

--- Already fast, or hidden on purpose.
local function NeedsNoBoost(boosts, racials, form)
    if Confirmed(IsMounted) or Confirmed(UnitOnTaxi, "player") or Confirmed(IsStealthed) then return true end
    if not form or FAST_FORMS[form] then return true end
    if BlizzardAPI.AreAurasSecret() or AuraUp(PACK) then return true end
    for i = 1, #boosts do
        if BoostUp(boosts[i]) then return true end
    end
    for i = 1, #racials do
        if BoostUp(racials[i]) then return true end
    end
    return false
end

--- The current form's id, 0 for none, nil when it cannot be read.
local function CurrentForm()
    local ok, form = pcall(GetShapeshiftFormID)
    if not ok or BlizzardAPI.IsSecretValue(form) then return nil end
    return form or 0
end

--- The first of these abilities that can be pressed now, as the button shows it (rank, talent
--- replacement), or nil. One with a cast time only while standing: walking would break it.
local function FirstReady(boosts, form)
    for i = 1, #boosts do
        local boost = boosts[i]
        local known = RotationImport.HighestKnownRank(boost.id)
        local id = known and BlizzardAPI.GetDisplaySpellID(known)
        if id and (not boost.outdoors or id == boost.indoors or Confirmed(IsOutdoors))
           and (not boost.form or boost.form == form)
           and not SpellQueue.IsSpellBlacklisted(known)
           and (SpellDB.IsMoveCastableNow(id, BlizzardAPI.GetCachedSpellInfo(id)) == true
                or not Confirmed(IsPlayerMoving))
           and BlizzardAPI.IsSpellUsable(id, false) == true
           and BlizzardAPI.IsSpellReady(id) == true then
            return id
        end
    end
    return nil
end

local function SpeedBoost()
    if not RotationImport then return nil end
    local forever = BlizzardAPI.IsForever()
    local _, class = UnitClass("player")
    local boosts = (forever and FOREVER_BOOSTS or RETAIL_BOOSTS)[class] or NONE
    local racials = forever and FOREVER_RACIALS or NONE
    local form = CurrentForm()
    if NeedsNoBoost(boosts, racials, form) then return nil end
    return FirstReady(boosts, form) or FirstReady(racials, form)
end

--- The strongest lure in the bags the player has the skill for, as a queue entry (-itemID), while
--- the pole carries none. An unreadable pole counts as having one.
local function LureToUse()
    if BlizzardAPI.GetWeaponEnhancementInfo(0, false) ~= false
       or BlizzardAPI.GetWeaponEnhancementInfo(0, true) ~= false then return nil end
    for i = 1, #LURES do
        local ok, count = pcall(C_Item.GetItemCount, LURES[i])
        if ok and not BlizzardAPI.IsSecretValue(count) and (count or 0) > 0
           and SpellDB.IsItemUsable(LURES[i]) == true then
            return -LURES[i]
        end
    end
    return nil
end

--- Standing with a fishing pole in hand: Fishing, and before it a lure for a bare pole.
local function FishingPresses(out)
    if not BlizzardAPI.IsForever() or BlizzardAPI.HasEquippedItemClass(WEAPON, FISHING_POLE) ~= true
       or Confirmed(IsPlayerMoving) or Confirmed(IsMounted) or Confirmed(UnitOnTaxi, "player") then return end
    -- Hidden at any rank is hidden: no rank chain has these, so training the next one would undo it.
    for i = 1, #FISHING do
        if SpellQueue.IsSpellBlacklisted(FISHING[i]) then return end
    end
    for i = 1, #FISHING do
        local id = FISHING[i]
        if BlizzardAPI.IsSpellAvailable(id) then
            if BlizzardAPI.IsSpellUsable(id, false) ~= true then return end
            out[1] = LureToUse()
            out[#out + 1] = id
            return
        end
    end
end

--- Is the player's channel the Fishing cast? By name, which every rank shares.
local function IsFishing()
    local ok, channel = pcall(UnitChannelInfo, "player")
    if not ok or channel == nil or BlizzardAPI.IsSecretValue(channel) then return false end
    local info = BlizzardAPI.GetCachedSpellInfo(FISHING[#FISHING])
    return info ~= nil and channel == info.name
end

--- Before a build: take the last build's inserts off the kept queue. A build that finds nothing
--- holds that queue, and they must not stay on in it. While a channel holds the queue (channeling),
--- Fishing stays: it is what is being cast.
function SpellQueue._EndInserts(queue, channeling)
    if channeling and placedFishing and IsFishing() then return end
    for i = 1, #placed do
        if not rawequal(queue[1], placed[i]) then break end
        table_remove(queue, 1)
    end
    wipe(placed)
    placedFishing = false
end

--- After a build, on the finished queue: the inserts lead and the rest moves down.
function SpellQueue._StageInserts(b, queue)
    if b.inCombat or SpellQueue._IsLiveAttackableTarget() then return end
    FishingPresses(placed)
    placedFishing = #placed > 0
    if not placedFishing and b.profile.townMode and Confirmed(IsResting) then placed[1] = SpeedBoost() end
    for n = #placed, 1, -1 do
        for i = #queue, 1, -1 do
            if not BlizzardAPI.IsSecretValue(queue[i]) and queue[i] == placed[n] then table_remove(queue, i) end
        end
        table_insert(queue, 1, placed[n])
    end
    for i = #queue, b.maxIcons + 1, -1 do queue[i] = nil end
end
