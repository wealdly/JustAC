-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Defensive/Item State, Health Detection, Target Analysis, Shapeshift Forms
-- Extends the JustAC-BlizzardAPI library. Loaded by JustAC.toc after SpellQuery.lua.
local SUBMAJOR, SUBMINOR = "JustAC-BlizzardAPI-StateHelpers", 16
local Sub = LibStub:NewLibrary(SUBMAJOR, SUBMINOR)
if not Sub then return end
local BlizzardAPI = LibStub("JustAC-BlizzardAPI")

-- Hot path cache
local math_max         = math.max
local math_min         = math.min
local math_floor       = math.floor
local GetTime          = GetTime
local GetItemCount     = C_Item.GetItemCount
local GetItemCooldown  = C_Item.GetItemCooldown
local UnitClassification = UnitClassification ---@diagnostic disable-line: undefined-global
local UnitLevel          = UnitLevel          ---@diagnostic disable-line: undefined-global
local UnitIsUnit         = UnitIsUnit         ---@diagnostic disable-line: undefined-global
local UnitCreatureType   = UnitCreatureType   ---@diagnostic disable-line: undefined-global
local UnitIsMinion       = UnitIsMinion       ---@diagnostic disable-line: undefined-global
local UnitIsBossMob      = UnitIsBossMob      ---@diagnostic disable-line: undefined-global
local pcall          = pcall
local UnitHealth     = UnitHealth
local UnitHealthMax  = UnitHealthMax
local UnitExists     = UnitExists
local UnitCanAttack  = UnitCanAttack
local UnitIsDead     = UnitIsDead    ---@diagnostic disable-line: undefined-global
local IsSecretValue = BlizzardAPI.IsSecretValue
local UnitGUID      = UnitGUID      ---@diagnostic disable-line: undefined-global
local strsplit      = strsplit       ---@diagnostic disable-line: undefined-global
local wipe          = wipe

-- Pre-built boss unit tokens (avoids string concat on hot path)
local BOSS_UNITS = { "boss1", "boss2", "boss3", "boss4", "boss5" }
local GetNumShapeshiftForms = GetNumShapeshiftForms
local GetShapeshiftFormInfo = GetShapeshiftFormInfo

--- Weapon enhancement state: Forever separates imbues from temporary enchants.
--- Returns presence and milliseconds remaining; nil presence means the read failed.
--- @return boolean|nil active
--- @return number|nil remaining
function BlizzardAPI.GetWeaponEnhancementInfo(weaponSlot, imbue)
    if BlizzardAPI.IsForever() then
        local ok, enchants = pcall(C_Item.GetWeaponEnchantInfo, weaponSlot)
        if not ok then
            geterrorhandler()(enchants)
            return nil
        end
        local wanted = Enum.ItemEnchantType.Temporary
        if imbue then wanted = Enum.ItemEnchantType.Imbue end
        local remaining, active = nil, false
        for _, enchant in pairs(enchants) do
            if enchant.hasEnchant and enchant.enchantType == wanted then
                active = true
                local timeLeft = enchant.timeLeft
                if IsSecretValue(timeLeft) or type(timeLeft) ~= "number" then return true end
                if not remaining or timeLeft > remaining then remaining = timeLeft end
            end
        end
        return active, remaining
    end
    local ok, mh, mhTime, _, _, oh, ohTime = pcall(GetWeaponEnchantInfo)
    if not ok then
        geterrorhandler()(mh)
        return nil
    end
    if weaponSlot == 1 then return oh, ohTime end
    return mh, mhTime
end

--------------------------------------------------------------------------------
-- Engaged-enemy count (secret-safe, AC-independent AoE signal)
--------------------------------------------------------------------------------
-- Counts hostile nameplate units fighting the player's side: the player is on the
-- plate's threat list, or (Forever only, where it was measured) the plate is plainly in
-- combat and either has a pet/party member on its threat list or is targeting one of
-- us. Retail keeps the player-only threat count unchanged. Pet-held adds never put the
-- player on their threat list, so the player-only read missed them (measured on
-- Forever: about half of combat time with engaged enemies). Plates in another
-- group's fight have neither and are not counted. Every read is secret-tested;
-- an unreadable value never adds to the count. Cached briefly so the per-frame
-- queue build stays cheap. Nameplate frames are restricted, so we go through the
-- unit TOKENS, not C_NamePlate.GetNamePlates().
local UnitThreatSituation = _G.UnitThreatSituation
local UnitAffectingCombat = _G.UnitAffectingCombat
local NAMEPLATE_UNITS, NAMEPLATE_TARGETS = {}, {}
BlizzardAPI.NAMEPLATE_UNITS = NAMEPLATE_UNITS   -- shared: the Threat button's pack count
for i = 1, 40 do
    NAMEPLATE_UNITS[i] = "nameplate" .. i
    NAMEPLATE_TARGETS[i] = "nameplate" .. i .. "target"
end
local GROUP_UNITS = { "pet" }
for i = 1, 4 do
    GROUP_UNITS[#GROUP_UNITS + 1] = "party" .. i
    GROUP_UNITS[#GROUP_UNITS + 1] = "partypet" .. i
end
local presentGroup = {}
local engagedCount, engagedCountAt = 0, -1

local function PlainTrue(value)
    return not IsSecretValue(value) and value and true or false
end

local function OnGroupThreatList(unit, groupCount)
    for g = 1, groupCount do
        local ok, situation = pcall(UnitThreatSituation, presentGroup[g], unit)
        if ok and not IsSecretValue(situation) and situation ~= nil then return true end
    end
    return false
end

local function TargetsGroup(index, groupCount)
    if not UnitIsUnit then return false end
    local token = NAMEPLATE_TARGETS[index]
    if not PlainTrue(UnitExists(token)) then return false end
    local ok, same = pcall(UnitIsUnit, token, "player")
    if ok and PlainTrue(same) then return true end
    for g = 1, groupCount do
        ok, same = pcall(UnitIsUnit, token, presentGroup[g])
        if ok and PlainTrue(same) then return true end
    end
    return false
end

--- "Prioritize Your Own Targets": another player's mob (tapped by someone outside your group)
--- that is not attacking you does not count toward multi-target decisions. Unknown reads count.
local function OthersMobNotOnMe(unit)
    local okTap, denied = pcall(UnitIsTapDenied, unit)
    if not okTap or IsSecretValue(denied) or denied ~= true then return false end
    return BlizzardAPI.SafeUnitIsUnit ~= nil and BlizzardAPI.SafeUnitIsUnit(unit .. "target", "player") == false
end

-- One scan serves the queue and the diagnostics. `out`, when given, receives per-plate
-- reasons: plates, hostile, threat (player on the list), widened (Forever: counted through
-- pet/party threat or targeting), others (not counted: plainly in combat in another fight,
-- or skipped by OthersMobNotOnMe) and unknown (a hostile or present plate with an unreadable
-- read).
local function ScanEngaged(out)
    local n = 0
    local addon = BlizzardAPI.GetAddon and BlizzardAPI.GetAddon()
    local profile = addon and addon.db and addon.db.profile
    local ownOnly = profile ~= nil and profile.prioritizeOwnTargets == true
    local widened = BlizzardAPI.IsForever and BlizzardAPI.IsForever()
    if out then
        out.plates, out.hostile, out.threat, out.widened, out.others, out.unknown = 0, 0, 0, 0, 0, 0
    end
    if not UnitThreatSituation then return n end
    local groupCount = 0
    for g = 1, #GROUP_UNITS do
        if PlainTrue(UnitExists(GROUP_UNITS[g])) then
            groupCount = groupCount + 1
            presentGroup[groupCount] = GROUP_UNITS[g]
        end
    end
    for i = 1, 40 do
        local u = NAMEPLATE_UNITS[i]
        local exists = UnitExists(u)
        local unread = IsSecretValue(exists)
        if not unread and exists then
            if out then out.plates = out.plates + 1 end
            local hostile = UnitCanAttack("player", u)
            unread = IsSecretValue(hostile)
            if not unread and hostile and ownOnly and OthersMobNotOnMe(u) then
                if out then out.others = out.others + 1 end
            elseif not unread and hostile then
                if out then out.hostile = out.hostile + 1 end
                local ok, ts = pcall(UnitThreatSituation, "player", u)
                unread = not ok or IsSecretValue(ts)
                if not unread and ts ~= nil then
                    n = n + 1
                    if out then out.threat = out.threat + 1 end
                elseif widened and UnitAffectingCombat then
                    local okCombat, fighting = pcall(UnitAffectingCombat, u)
                    if not okCombat or IsSecretValue(fighting) then
                        unread = true
                    elseif fighting then
                        if OnGroupThreatList(u, groupCount) or TargetsGroup(i, groupCount) then
                            n = n + 1
                            if out then out.widened = out.widened + 1 end
                        elseif out then
                            out.others = out.others + 1
                        end
                    end
                end
            end
        end
        if unread and out then out.unknown = out.unknown + 1 end
    end
    return n
end

-- A pack does not stop fighting because its nameplates left the screen (the player looked
-- away). Enemies die and join one at a time, so a rise, or a fall of one, is a real reading
-- and is taken at once. A fall of ENGAGED_SUSPECT_DROP or more in a single scan is suspect:
-- while the player is still in combat the last count is kept until the lower one has lasted
-- ENGAGED_HOLD_SECONDS. Several enemies really dying at once keeps the pack order that long,
-- which still deals damage; leaving combat ends the hold.
local ENGAGED_HOLD_SECONDS = 4
local ENGAGED_SUSPECT_DROP = 2
local heldCount, heldAt = 0, -1

local function HoldEngaged(scanned, now)
    if heldCount - scanned >= ENGAGED_SUSPECT_DROP and now - heldAt <= ENGAGED_HOLD_SECONDS
       and UnitAffectingCombat then
        local ok, fighting = pcall(UnitAffectingCombat, "player")
        if ok and PlainTrue(fighting) then return heldCount end
    end
    heldCount, heldAt = scanned, now
    return scanned
end

--- @param breakdown table|nil filled with the scan's per-plate reasons (diagnostics; uncached,
---   and never held: it reports what the scan sees now)
--- @return number enemies currently engaged with the player's side. Always a number: plates
---   that cannot be read add nothing, so 0 also covers "nothing countable" (see
---   EnemyNameplatesOff for the setting that makes every read 0).
function BlizzardAPI.GetEngagedEnemyCount(breakdown)
    if breakdown then return ScanEngaged(breakdown) end
    local now = GetTime()
    if now - engagedCountAt < 0.25 then return engagedCount end
    engagedCount, engagedCountAt = HoldEngaged(ScanEngaged(nil), now), now
    return engagedCount
end

--- True only on a plain read that enemy nameplates are turned off. The count comes from
--- nameplate units, so with them off it reads 0 in every fight and the queue never leaves
--- single target. Diagnostics only: the count's consumers are unchanged.
function BlizzardAPI.EnemyNameplatesOff()
    if not GetCVar then return false end
    local ok, value = pcall(GetCVar, "nameplateShowEnemies")
    return ok and not IsSecretValue(value) and value == "0"
end

-- Enemies attacking the player: hostile plates in combat whose target is the player. Targeting
-- stands in for attacking (an inference: a ranged caster targeting you is attacking you; a mob
-- fleeing at low health drops out early). Measured plain on Forever, solo, with no unreadable
-- plate in three captures (2026-11-18, 2026-11-20, 2026-11-27; up to three attackers).
-- Unmeasured elsewhere, so it answers nil off Forever. nil also when enemy nameplates are off
-- (0 would read as "nobody") and when any counted plate cannot be read: the defensive queue
-- shows nothing different on an unknown count.
-- A rise is taken at once; a fall once the lower count has lasted ATTACKER_FALL_SECONDS (pull
-- edges flick 1-0-1 within a second).
local ATTACKER_FALL_SECONDS = 2
local attackerCount, attackerAt, attackerFallSince = nil, -1, nil

local function ScanAttackers()
    if not (BlizzardAPI.IsForever and BlizzardAPI.IsForever()) then return nil end
    if BlizzardAPI.EnemyNameplatesOff() or not (BlizzardAPI.SafeUnitIsUnit and UnitAffectingCombat) then
        return nil
    end
    local n = 0
    for i = 1, 40 do
        local u = NAMEPLATE_UNITS[i]
        local exists = UnitExists(u)
        if IsSecretValue(exists) then return nil end
        if exists then
            local hostile = UnitCanAttack("player", u)
            if IsSecretValue(hostile) then return nil end
            if hostile then
                local ok, fighting = pcall(UnitAffectingCombat, u)
                if not ok or IsSecretValue(fighting) then return nil end
                if fighting then
                    local onMe = BlizzardAPI.SafeUnitIsUnit(NAMEPLATE_TARGETS[i], "player")
                    if onMe == nil then return nil end
                    if onMe == true then n = n + 1 end
                end
            end
        end
    end
    return n
end

--- @return number|nil enemies attacking the player (see above), nil when unknown
function BlizzardAPI.GetPlayerAttackerCount()
    local now = GetTime()
    local gap = now - attackerAt
    if gap < 0.25 then return attackerCount end
    attackerAt = now
    -- Asked only while a caller needs it (in combat): a count from a fight that ended unread
    -- is no reading of this one, so a long gap starts over instead of holding its fall.
    if gap > ATTACKER_FALL_SECONDS then attackerCount, attackerFallSince = nil, nil end
    local scanned = ScanAttackers()
    if scanned == nil or attackerCount == nil or scanned >= attackerCount then
        attackerCount, attackerFallSince = scanned, nil
    else
        attackerFallSince = attackerFallSince or now
        if now - attackerFallSince >= ATTACKER_FALL_SECONDS then
            attackerCount, attackerFallSince = scanned, nil
        end
    end
    return attackerCount
end

--------------------------------------------------------------------------------
-- Important casts nearby (secret-safe danger cue)
--------------------------------------------------------------------------------
-- C_Spell.IsSpellImportant is the engine's own "important" flag (its docs name a spell that is
-- lethal if not interrupted as one example, not the definition), and it is
-- AllowedWhenTainted, so we may call it - and may hand it a secret spell id. What comes back
-- inherits that secrecy, so the verdict can never be read or branched on. It does not have to
-- be: each nearby caster's verdict is poured straight into one region's alpha, and if ANY
-- region lights up, something important is being cast. The compositor performs the OR that Lua
-- cannot, which is the whole reason this works without a branchable boolean.
--
-- Deliberately independent of Blizzard's own indicator: that one is gated on the cast bar's
-- highlightImportantCasts setting, so a player with it switched off would see nothing.
--
--- @param regions table  array of textures to drive; every one is written each pass
--- @param litAlpha number|nil  alpha for "important" (default 1)
--- @return number  how many nearby casters were measured (diagnostics; NOT how many are important)
function BlizzardAPI.DriveImportantCastAlphas(regions, litAlpha)
    if not regions or #regions == 0 then return 0 end
    local IsImportant = C_Spell and C_Spell.IsSpellImportant
    local canRead = IsImportant and UnitCastingInfo and UnitChannelInfo
    local measured = 0
    -- One region PER NAMEPLATE TOKEN, not per caster found. Packing casters into the first
    -- free regions would mean a cap drops whichever mobs were scanned last - and since the
    -- verdicts can't be read, there is no way to prefer the dangerous ones. A fixed mapping
    -- has no such bias: region i always belongs to nameplate i, and an absent or silent mob
    -- simply leaves its own region dark.
    for i = 1, #regions do
        local region = regions[i]
        local lit = nil                     -- nil => nothing to say, region goes dark
        local u = canRead and NAMEPLATE_UNITS[i]
        if u then
            local ex = UnitExists(u)
            if not IsSecretValue(ex) and ex then
                local ca = UnitCanAttack("player", u)
                if not IsSecretValue(ca) and ca then
                    -- spellID: 9th return casting, 8th channelling. Test secrecy BEFORE any
                    -- comparison - `id ~= nil` on a secret is itself a forbidden read.
                    local id = select(9, UnitCastingInfo(u))
                    if not IsSecretValue(id) and id == nil then
                        id = select(8, UnitChannelInfo(u))
                    end
                    if IsSecretValue(id) or id ~= nil then
                        local ok, important = pcall(IsImportant, id)
                        if ok then
                            lit = important
                            measured = measured + 1
                        end
                    end
                end
            end
        end
        -- nilAlpha 0: no caster behind this region must never leave a stale verdict lit.
        BlizzardAPI.SetAlphaFromSecretBool(region, lit, litAlpha or 1, 0, 0)
    end
    return measured
end

--------------------------------------------------------------------------------
-- Defensive Spell State Helper (consolidates common validation pattern)
--------------------------------------------------------------------------------

-- Cache for RedundancyFilter lookup (lazy-loaded)
local cachedRedundancyFilter = nil
local function GetRedundancyFilter()
    if cachedRedundancyFilter == nil then
        cachedRedundancyFilter = LibStub("JustAC-RedundancyFilter", true) or false
    end
    return cachedRedundancyFilter or nil
end

-- Resolve a display/override spellID to its castable base - shared impl in
-- BlizzardAPI/CooldownTracking (loads earlier in the .toc).
local ResolveBaseSpellID = BlizzardAPI.ResolveBaseSpellID

-- Loss of control = stun / fear / silence / incapacitate / disorient etc.
-- While one is active the client reports the whole spellbook as uncastable for a
-- NON-resource reason, so the castability gate below would drop every defensive
-- spell in the same rebuild and blink the queue empty for the CC's duration -
-- precisely when the player is staring at it waiting to press something. Items
-- aren't gated on castability, so they'd stay put while the spells vanished:
-- the queue reshuffles rather than cleanly hiding, which is the flicker.
-- The active count is a plain number (no SecretWhen* flag on the count function);
-- if it ever reads secret we return false and the gate behaves as before.
local C_LossOfControl = C_LossOfControl ---@diagnostic disable-line: undefined-global
function BlizzardAPI.IsLossOfControlActive()
    if not (C_LossOfControl and C_LossOfControl.GetActiveLossOfControlDataCount) then return false end
    local ok, count = pcall(C_LossOfControl.GetActiveLossOfControlDataCount)
    if not ok or IsSecretValue(count) then return false end
    return (count or 0) > 0
end
local IsLossOfControlActive = BlizzardAPI.IsLossOfControlActive

--- Is the player unable to use their own abilities as a whole, right now?
--- Two causes, one consequence: loss of control (stun, fear, silence, disarm - the engine
--- reports these), or an override action bar, where a debuff has swapped the buttons out
--- from under them (an aura applying OVERRIDE_SPELLS; the engine reports no LoC entry for
--- it, so the count above stays 0 and only the bar state gives it away).
--- Callers use this to SKIP the usability gate, never to hide anything: when NOTHING is
--- castable, the reason is the player's state rather than a fact about any one spell, and
--- dropping every entry empties the queue at the exact moment someone is looking at it to
--- see what to press when they get control back. The renderer greys the icons from its own
--- usability read, so they hold their place, dimmed, and light back up on release.
--- Plain never-secret reads (validated for LoC 2026-07-24); fail-open - doubt reads as false.
function BlizzardAPI.IsPlayerAbilityLockout()
    if IsLossOfControlActive() then return true end
    return HasOverrideActionBar and HasOverrideActionBar() or false
end
local IsPlayerAbilityLockout = BlizzardAPI.IsPlayerAbilityLockout

--- Is this specific spell locked out by an active loss-of-control effect?
--- GetSpellLossOfControlCooldownInfo().isActive is NeverSecret - validated in-game
--- 2026-07-24 in both states: true for every spell during a stun, false when free.
--- Covers full CC (stun/fear locks everything) AND school lockouts (a kick locks
--- one school). Gated on an active LoC entry so the common case costs one count
--- read; fail-open - any doubt reads as "not locked".
function BlizzardAPI.IsSpellLoCLocked(spellID)
    if not spellID or not IsLossOfControlActive() then return false end
    if not (C_Spell and C_Spell.GetSpellLossOfControlCooldownInfo) then return false end
    local ok, info = pcall(C_Spell.GetSpellLossOfControlCooldownInfo, spellID)
    if not ok or not info then return false end
    local v = info.isActive
    if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(v) then return false end
    return v == true
end

-- Check defensive spell usability in one call (avoids repeated API lookups)
-- Returns: isUsable, isRedundant, isProcced
-- isUsable = known, castable (a pure resource shortfall still counts; the check is skipped
-- under an ability lockout) AND NOT redundant (RedundancyFilter's verdict, such as a buff
-- already active, or a totem slot that is occupied or unreadable).
-- Cooldown gating is handled by the caller via IsSpellReady / IsSpellUsable.
function BlizzardAPI.CheckDefensiveSpellState(spellID, profile)
    if not spellID or spellID == 0 then
        return false, false, false
    end

    local SpellDB = LibStub("JustAC-SpellDB", true)
    local totemSlot = SpellDB and SpellDB.GetForeverTotemSlot and SpellDB.GetForeverTotemSlot(spellID)
    if totemSlot and BlizzardAPI.IsTotemSlotOccupied(totemSlot) ~= false then
        return false, true, false
    end

    -- A user may add a display-override id whose castable base differs (e.g.
    -- Recuperate 1231411 surfaces as Frenzied Regeneration 22842 for druids). The
    -- override id may not be independently "known", so resolve to the base and
    -- gate on that for both the availability check and the castability gate below.
    local gateID = spellID
    if not BlizzardAPI.IsSpellAvailable(spellID) then
        local baseID = ResolveBaseSpellID(spellID)
        if not baseID or not BlizzardAPI.IsSpellAvailable(baseID) then
            return false, false, false
        end
        gateID = baseID
    end

    -- Castability gate: the never-secret C_Spell.IsSpellUsable (verified readable
    -- in AND out of combat this build) evaluates form, talents, stealth, and cast
    -- conditions for us - no static form/requirement tables needed, and it knows
    -- form-bypass hero talents (Fluid Form, Empowered Shapeshifting, ...) the
    -- static data can't. Hide only when genuinely uncastable for a NON-resource
    -- reason; a pure resource shortfall (e.g. Frenzied Regeneration's 40 energy)
    -- still shows - downstream renders that state. Fail open when unreadable.
    -- Skipped entirely under a player-wide ability lockout (see IsPlayerAbilityLockout - CC,
    -- or a debuff that swaps the action bar): the lockout, not the spell, is why nothing is
    -- castable. Entries fall through to the caller's ready/on-CD ordering, which stays honest
    -- while locked out; the renderer greys the icons off its own usability read, so they hold
    -- their place, dimmed, and light back up when control returns.
    if C_Spell and C_Spell.IsSpellUsable and not IsPlayerAbilityLockout() then
        local ok, usable, notEnoughPower = pcall(C_Spell.IsSpellUsable, gateID)
        if ok and not IsSecretValue(usable) and usable == false and notEnoughPower ~= true then
            return false, false, false
        end
    end

    -- Check if procced (instant/free cast available)
    local isProcced = BlizzardAPI.IsSpellProcced(spellID)

    -- Check redundancy (already active, by RedundancyFilter's form, aura and pet state;
    -- not a cooldown read)
    local RedundancyFilter = GetRedundancyFilter()
    local isRedundant = RedundancyFilter and RedundancyFilter.IsSpellRedundant(spellID, profile, true) or false
    if isRedundant then
        return false, true, isProcced
    end

    return true, false, isProcced
end

--------------------------------------------------------------------------------
-- Defensive Item State Helper (mirrors CheckDefensiveSpellState for items)
--------------------------------------------------------------------------------

-- In combat the numeric item cooldown is secret, so an on-CD item reads as
-- ready (fail-open). Latch observed uses instead: map each checked item's
-- use-spell once (plain read), and when that spell is seen via
-- UNIT_SPELLCAST_SUCCEEDED treat the item as on cooldown until combat ends
-- (NotePlayerLeftCombat releases it). Out of combat the numeric read is authoritative again.
-- ponytail: whole-combat suppression; per-item CD durations (ItemEffect data)
-- only if long-fight healthstone re-suggests ever matter.
local itemUseSpellToItem = {}
local itemUseSpellMapped = {}
local itemUsedInCombat = {}

--- Called from UNIT_SPELLCAST_SUCCEEDED (player): latch defensive item use.
--- In combat only: a use out of combat is covered by the numeric read, and a latch set
--- there would carry into the next fight.
function BlizzardAPI.NoteDefensiveItemUse(spellID)
    local itemID = spellID and itemUseSpellToItem[spellID]
    if itemID and UnitAffectingCombat("player") then
        itemUsedInCombat[itemID] = true
    end
end

-- Check defensive item usability in one call
-- Returns: isUsable, hasItem, onCooldown
-- isUsable = hasItem AND NOT onCooldown
function BlizzardAPI.CheckDefensiveItemState(itemID)
    if not itemID or itemID == 0 then
        return false, false, false
    end

    -- Check if player has the item in bags/inventory
    local count = GetItemCount(itemID) or 0
    if count == 0 then
        return false, false, false
    end

    -- An owned item the player cannot use (required level, profession, zone, class, combat
    -- restriction) counts as not held, so it is never shown. Unknown keeps it (fail-open).
    local SpellDB = LibStub("JustAC-SpellDB", true)
    if SpellDB and SpellDB.IsItemUsable and SpellDB.IsItemUsable(itemID) == false then
        return false, false, false
    end

    -- Lazily map this item's use-spell for combat use detection (plain values)
    if not itemUseSpellMapped[itemID] then
        itemUseSpellMapped[itemID] = true
        local getItemSpell = C_Item and C_Item.GetItemSpell
        if getItemSpell then
            local ok, _, useSpellID = pcall(getItemSpell, itemID)
            if ok and type(useSpellID) == "number" then
                itemUseSpellToItem[useSpellID] = itemID
            end
        end
    end

    if UnitAffectingCombat("player") then
        -- Observed-use latch: the only reliable in-combat cooldown signal
        if itemUsedInCombat[itemID] then
            return false, true, true
        end
    else
        itemUsedInCombat[itemID] = nil  -- OOC: numeric read is authoritative
    end

    -- Check cooldown (fail-open: if values are secret, assume NOT on cooldown)
    local start, duration = GetItemCooldown(itemID)
    local onCooldown = false
    if start and duration then
        if not IsSecretValue(start) and not IsSecretValue(duration) then
            onCooldown = start > 0 and duration > 1.5
        end
    end

    if onCooldown then
        return false, true, true
    end

    return true, true, false
end

--------------------------------------------------------------------------------
-- Aura Active Detection (used by item→aura linking in defensive queue)
--------------------------------------------------------------------------------

--- Check if a specific aura (by spellID) is active on a unit.
--- Single source: RedundancyFilter's aura cache, which already runs the whole ladder for us -
--- it picks its strategy off AreAurasSecret, resolves secret aura IDs through the instance
--- maps, and merges the trusted out-of-combat snapshot. There is deliberately no second rung
--- here: this answer is two-valued, so "absent" and "unknown" both come back false, and any
--- fallback placed below would be unreachable (the cache table always exists once built).
--- False is the fail-open direction every caller wants - an unresolved aura keeps its
--- suggestion visible rather than hiding an ability whose buff we could not confirm.
--- @param unit string  Unit token - unused; the cache is player-only (kept for call-site clarity)
--- @param auraSpellID number  The spellID of the aura to check
--- @return boolean  true if the aura is known to be active
function BlizzardAPI.IsAuraActive(unit, auraSpellID)
    if not auraSpellID or auraSpellID == 0 then return false end

    local RedundancyFilter = GetRedundancyFilter()
    local cache = RedundancyFilter and RedundancyFilter.GetAuraCache
        and RedundancyFilter.GetAuraCache()
    return (cache and cache.byID and cache.byID[auraSpellID]) == true
end

--------------------------------------------------------------------------------
-- Spell range (tri-state)
--------------------------------------------------------------------------------

local C_Spell_IsSpellInRange = C_Spell and C_Spell.IsSpellInRange

local nextSwingSpells   -- SpellDB.NEXT_SWING_SPELLS, resolved on first use (false = none)

function BlizzardAPI.IsMeleeSwingSpell(spellID)
    if not BlizzardAPI.IsForever() then return false end
    if spellID == 6603 then return true end
    if nextSwingSpells == nil then
        local sdb = LibStub("JustAC-SpellDB", true)
        nextSwingSpells = sdb and sdb.NEXT_SWING_SPELLS or false
    end
    return (nextSwingSpells and nextSwingSpells[spellID]) and true or false
end

--- Tri-state range read: true (in range), false (confirmed out of range), nil (unknown -
--- no range requirement, no valid target, API absent, or an unreadable return). The ONE
--- owner for two facts every caller used to hand-roll, four copies strong:
---   * C_Spell.IsSpellInRange must always be passed a unit, despite the docs calling it
---     optional (here it defaults to "target"). The no-unit form answers nil - measured
---     twice, and the copy that omitted it read nil as "in range" and silently lost the
---     red range state. That drift is why this exists.
---   * The return is guarded against being secret. The docs say plain bool; the guard is
---     belt-and-braces each copy carried anyway, now paid for once.
--- Callers keep their own fail direction - that part differs deliberately per site
--- (a wasted press is cheap for a kick, expensive for a placed cooldown).
function BlizzardAPI.SpellInRange(spellID, unit)
    if not spellID then return nil end
    -- Attack and next-swing abilities can read "in range" at any distance on Forever.
    -- Use current melee evidence instead; unknown must not fall back to that raw true.
    if BlizzardAPI.IsMeleeSwingSpell(spellID) and (unit == nil or unit == "target") then
        local sdb = LibStub("JustAC-SpellDB", true)
        if sdb and sdb.IsTargetWithin then return sdb.IsTargetWithin(5) end
        return BlizzardAPI.IsTargetInSwingRange and BlizzardAPI.IsTargetInSwingRange(0)
    end
    if not C_Spell_IsSpellInRange then return nil end
    local ok, r = pcall(C_Spell_IsSpellInRange, spellID, unit or "target")
    if not ok then
        geterrorhandler()(r)
        return nil
    end
    if (IsSecretValue and IsSecretValue(r)) or type(r) ~= "boolean" then return nil end
    return r
end

--- Tri-state range for a verified direct action slot, including item slots.
function BlizzardAPI.ActionInRange(slot, unit)
    if not slot or not C_ActionBar or not C_ActionBar.IsActionInRange then return nil end
    local ok, r = pcall(C_ActionBar.IsActionInRange, slot, unit or "target")
    if not ok then
        geterrorhandler()(r)
        return nil
    end
    if (IsSecretValue and IsSecretValue(r)) or type(r) ~= "boolean" then return nil end
    return r
end

--- Can this ability reach the target, as the GAME sees it? Same tri-state as SpellInRange.
--- The spell-range read tests the spell's BASE range and misses anything that extends it -
--- a stealth teleport, a range talent, a form. The ability's own action button does not:
--- it is what the game lights or reddens, modifiers included. Prefer either readable
--- button verdict, including false for minimum-range restrictions. Shadowstrike reads
--- 5yd by spell at every distance its 25yd stealth teleport covers, which made the gap-closer
--- engine reject it always. An absent or unreadable button falls back to spell range.
local actionBarScannerRef   -- loads after this file: resolved on first use
function BlizzardAPI.AbilityInRange(spellID, unit)
    if not spellID then return nil end
    if BlizzardAPI.IsMeleeSwingSpell(spellID) and (unit == nil or unit == "target") then
        return BlizzardAPI.SpellInRange(spellID, unit)
    end
    local ABS = actionBarScannerRef
    if not ABS then
        ABS = LibStub("JustAC-ActionBarScanner", true)
        actionBarScannerRef = ABS
    end
    local slot = ABS and ABS.GetDirectSlotForSpell and ABS.GetDirectSlotForSpell(spellID)
    local r = BlizzardAPI.ActionInRange(slot, unit)
    if r ~= nil then return r end
    return BlizzardAPI.SpellInRange(spellID, unit)
end

--------------------------------------------------------------------------------
-- Low Health Detection via LowHealthFrame (works when UnitHealth() is secret)
--------------------------------------------------------------------------------

--- Is the player under Blizzard's low-health threshold? ONE boolean, because that is all
--- the vignette encodes: LowHealthFrameMixin has a single `lowHealthPercentStart = .35`
--- and no critical tier at all.
---
--- This used to also report severity from the frame's ALPHA, which was noise. The frame
--- runs `pulseAnim` as a looping BOUNCE from .75 to .2 over 0.524s, so its alpha sweeps
--- its whole range about twice a second and both display states straddle any cut you pick
--- (LOW_HEALTH animates .15-1.0, FULLSCREEN .2-.75). An `alpha > 0.5` test therefore
--- sampled the animation's PHASE, not the player's health, and flipped roughly once a
--- second at a fixed health value.
---
--- Caveat kept deliberately, because it is not fixable from here: DetermineFlashState
--- returns FULLSCREEN from `inCombat` + the screenEdgeFlash CVar + GetUIPanel("fullscreen")
--- with NO health condition, so a true reading is "the vignette is up", which is USUALLY
--- but not always low health. The threshold gates below are the better source in combat:
--- decisions ask those first and use this as the last rung. Read directly only for display
--- (the UIHealthBar pulse, the nameplate health bar's tint) and for the flat estimate in
--- GetPlayerHealthPercentSafe.
function BlizzardAPI.GetLowHealthState()
    local frame = LowHealthFrame ---@diagnostic disable-line: undefined-global
    if not frame then return false end
    local shown = frame:IsShown()
    return not BlizzardAPI.IsSecretValue(shown) and shown and true or false
end

--------------------------------------------------------------------------------
-- Low-health count (player and party1-4) from Blizzard's own party health alert. The
-- threshold gates below answer "an ally needs healing" directly
-- (GetPartyBelowCount) and are asked first; this is the fallback when they cannot
-- answer, and what the party-health edge trigger in JustAC.lua and
-- IsHealingUnneeded read.
--
-- Blizzard's combat audio-alert manager watches player+party1-4 and, in its own
-- UNTAINTED code, inserts/removes a plain Lua table KEY per unit exactly when
-- that unit crosses the CAAPartyHealthPercent threshold. Key existence is the
-- laundered boolean: the comparison happened privileged, so what reaches us is
-- an ordinary table lookup, not a secret. Validated in game 2026-08-09 (Resto
-- Druid, follower dungeon, thresholds 90/70/60%): keys flip both directions in
-- combat, unitCount stays consistent with them, and it all works with the alert
-- VOLUME at 0 (volume gates the speech, not the processing).
--
-- Rules this must never break:
--   * READ KEYS ONLY. The stored values (frequency/updateAfter) are derived from
--     secret health - touching them re-secrets what we just laundered.
--   * READ ONLY, never write a field on the manager (a Lua write taints the
--     frame and breaks Blizzard's own secret comparison).
--   * The addon does not enable the feature here; a managed setup toggle owns
--     that. Feature off -> the manager clears its table -> count 0 -> callers
--     see "nobody low", which is the correct fail-open direction.
--   * The player and party1-4 only; there is no raid equivalent. The player counts as
--     one of the low units.
--------------------------------------------------------------------------------

--- Number of watched units currently below the alert threshold (0 when the
--- feature is off, ungrouped, or the value is unreadable). Plain integer.
-- Probe closure hoisted through an upvalue: this runs per party UNIT_HEALTH
-- event in combat (the edge-trigger in JustAC.lua), and an inline closure
-- would allocate on every call.
local lowCountProbeInfo
local function LowCountProbe() return lowCountProbeInfo.unitCount end

function BlizzardAPI.GetPartyLowCount()
    local mgr = CombatAudioAlertManager ---@diagnostic disable-line: undefined-global
    local info = mgr and mgr.partyHealthInfo
    if not info then return 0 end
    lowCountProbeInfo = info
    local ok, n = pcall(LowCountProbe)
    if not ok or type(n) ~= "number" then return 0 end
    if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(n) then return 0 end
    return n
end

-- pcall probes taking their inputs as arguments, so the per-call paths below
-- allocate no closure.
local function HasKey(t, key) return t[key] ~= nil end
local function LengthOf(t) return #t end

--- Is this unit currently below the alert threshold? Key existence only.
--- @param unit string "player" or "party1".."party4"
function BlizzardAPI.IsUnitLow(unit)
    if not unit then return false end
    local mgr = CombatAudioAlertManager ---@diagnostic disable-line: undefined-global
    local info = mgr and mgr.partyHealthInfo
    local byUnit = info and info.unitInfo
    if not byUnit then return false end
    local ok, present = pcall(HasKey, byUnit, unit)
    return ok and present == true
end

--- True when the ally-low signal is actually running (feature enabled with a
--- non-zero threshold). Distinguishes "nobody is hurt" from "we cannot see who is
--- hurt": GetPartyLowCount answers 0 for both. IsHealingUnneeded needs this to be
--- true before it trusts a 0, so it never calls a group healthy that it cannot see;
--- the group-heal status text in the options reads it too.
function BlizzardAPI.IsPartyLowAvailable()
    local api = C_CombatAudioAlert ---@diagnostic disable-line: undefined-global
    if not (api and api.IsEnabled) then return false end
    local ok, enabled = pcall(api.IsEnabled)
    if not (ok and enabled == true) then return false end
    local threshold = tonumber(GetCVar and GetCVar("CAAPartyHealthPercent"))
    return (threshold or 0) > 0
end

--------------------------------------------------------------------------------
-- Pet liveness
--------------------------------------------------------------------------------

--- Is there a pet worth acting on? UnitExists("pet") is NOT that question: when a
--- hunter mounts, the pet is dismissed but the unit lingers for a beat, still
--- "existing" and reading as unhealthy - a max health of 0 is below every threshold
--- - so the pet-heal cue lit up for a pet that was gone (user-reported, mounted
--- hunter, pre-combat offers switched off and rightly suspected). Mounted / in a
--- vehicle there is no pet to heal regardless of what the unit says. All plain
--- reads, safe in and out of combat; UnitHealthMax is guarded in case that ever
--- changes - an unreadable max falls through to the plain existence answer.
function BlizzardAPI.HasActionablePet()
    if not UnitExists("pet") then return false end
    if IsMounted and IsMounted() then return false end
    if UnitHasVehicleUI and UnitHasVehicleUI("player") then return false end
    local maxHP = UnitHealthMax("pet")
    if maxHP ~= nil and not IsSecretValue(maxHP) and maxHP <= 0 then return false end
    return true
end

--------------------------------------------------------------------------------
-- Zero-gate consumers (BlizzardAPI.IsSecretZero - see SecretValues.lua).
-- Each returns true / false / NIL, where nil means "no answer": callers must
-- treat it as unknown and keep their fallback, never as a verdict.
--------------------------------------------------------------------------------

--- Is this unit provably at FULL health? The deficit is computed engine-side
--- (UnitHealthMissing) and only its zero-ness is read, so no secret is touched.
--- Certified in game 2026-08-10 both directions, including the at-full "-0".
function BlizzardAPI.IsUnitFullHealth(unit)
    if not (unit and UnitHealthMissing and BlizzardAPI.IsSecretZero) then return nil end
    local ok, missing = pcall(UnitHealthMissing, unit)
    if not ok or missing == nil then return nil end
    return BlizzardAPI.IsSecretZero(missing)
end

--------------------------------------------------------------------------------
-- THRESHOLD GATES - "is this unit below N% health/power", for any unit and any
-- percentage. Nothing else in 12.0 provides this: the party health alert's
-- threshold is configurable but its table only exists while UnitInParty("player")
-- (Blizzard's own IsInPartyHealthMode), and every other player-health signal is
-- pinned at 20% or 35%.
--
-- THE ENGINE DOES THE COMPARING. A curve maps "below the threshold" to a large
-- number and "at or above" to 0; UnitHealthPercent/UnitPowerPercent evaluates it
-- against the secret value and returns a secret result; the zero-gate reads only
-- that result's zero-ness. No secret is compared, ordered, or read in Lua.
-- Validated in game 2026-08-10 on a player at full and a damaged hostile target.
--
-- LINEAR, never Step: step-curve band semantics cannot be verified from Lua
-- (they cost us an invisible top-off icon), so the threshold is a steep ramp
-- between two FLAT segments - unambiguous under interpolation, and its 0.2% width
-- is far finer than any threshold a feature sets.
--
-- SCOPE RULE, deliberate: thresholds start from QUESTIONS a feature acts on. A
-- bounded estimate built from a few of them is allowed only when a decision needs
-- one ("THE SCOPE RULE" in Documentation/SECRET_VALUE_THRESHOLD_GATES.md owns the
-- conditions). An open-ended sweep, or a binary search for the hidden number run
-- every frame, is precisely what the secret-value system exists to prevent, would
-- break our legitimate uses when it got patched, and is not something this addon
-- does. There is no function here that turns a secret into a percentage, and there
-- should not be one.
--------------------------------------------------------------------------------

-- ONE curve cache for the whole addon, keyed by domain and threshold: a curve has
-- no idea whether it is being evaluated against health, power or a duration, so
-- every consumer of "below 35%" shares the same object. Seconds thresholds live
-- here too under their own domain - see GetSecondsCurve.
local thresholdCurves, thresholdCurveCount = {}, 0
local THRESHOLD_CURVE_CAP = 64   -- distinct thresholds; real use is under a dozen

--- Normalize a requested percentage into a cache key: nearest 5%, clamped in range,
--- NaN rejected. Quantizing bounds the curve cache and lifts the memo hit rate when
--- generated data (SimC absolute->percent conversion) yields long fractions that
--- differ meaninglessly.
-- Why 5%: each distinct value builds and caches its own
-- engine curve, and one shared 5% ladder keeps that set small (user-facing controls use 10%
-- steps). The finest a health or power question can ask is therefore 5 points; converted
-- source gates move by at most 2.5 (energy 59 -> 60, 79 -> 80).
local PCT_STEP = 5
local function NormalizePct(pct)
    if type(pct) ~= "number" or pct ~= pct then return nil end   -- nil / NaN
    if pct < 0 then pct = 0 elseif pct > 100 then pct = 100 end
    return math_floor(pct / PCT_STEP + 0.5) * PCT_STEP
end

--- Build + SELF-TEST one threshold curve: flat-high below `t`, flat-zero at and
--- above it, joined by a ramp `eps` wide. Runs inside a pcall (see below): every
--- step here is an engine call that could change shape between patches, and a
--- throw must disable this one threshold, never propagate into a render pass.
--- `domain` is the upper bound of the value being evaluated - 1 for the 0-1
--- fraction the percent APIs use, SECONDS_DOMAIN for a raw duration.
local function BuildStepCurve(t, eps, domain)
    local cu = C_CurveUtil ---@diagnostic disable-line: undefined-global
    local linear = Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear
    if not (cu and cu.CreateCurve and linear) then return nil end
    local c = cu.CreateCurve()
    if not c then return nil end
    c:SetType(linear)
    -- BELOW_VALUE is 100, not 1: the zero-gate's transform (TruncateWhenZero)
    -- formats "as an integer, ROUNDING DOWN", so anything the ramp interpolates
    -- below 1.0 would floor to zero and read as "above threshold". A large value
    -- keeps every interpolated point inside the ramp comfortably non-zero.
    c:AddPoint(0, 100)
    c:AddPoint(math_max(0, t - eps), 100)
    c:AddPoint(math_min(domain, t + eps), 0)
    c:AddPoint(domain, 0)
    -- SELF-TEST, with PLAIN inputs: Evaluate takes an ordinary number, so the
    -- curve can prove itself before we ever trust it with a secret. This pins down
    -- the two things we cannot otherwise verify from Lua - that the domain really
    -- is what we think, and that interpolation lands where we expect. Fail -> the
    -- curve is marked unusable and every caller falls back, so this can be
    -- wrong-or-absent but never silently backwards.
    -- Five epsilons out: guaranteed clear of the ramp in either domain, and still
    -- close enough to the threshold that the test means something.
    local probe = eps * 5
    local okLo, lo = pcall(c.Evaluate, c, math_max(0, t - probe))
    local okHi, hi = pcall(c.Evaluate, c, math_min(domain, t + probe))
    if okLo and okHi and type(lo) == "number" and type(hi) == "number"
        and lo >= 1 and hi < 1 then
        return c
    end
    return nil
end

--- Cached curve, or nil when unavailable. `false` is the memo for "this threshold
--- failed to build" so a broken one is not retried every frame. The cap is pure
--- paranoia against generated data asking for unbounded distinct thresholds.
local function GetStepCurve(key, t, eps, domain)
    local curve = thresholdCurves[key]
    if curve ~= nil then
        if curve == false then return nil end
        return curve
    end
    if thresholdCurveCount >= THRESHOLD_CURVE_CAP then
        wipe(thresholdCurves)
        thresholdCurveCount = 0
    end
    local ok, built = pcall(BuildStepCurve, t, eps, domain)
    curve = (ok and built) or false
    thresholdCurves[key] = curve
    thresholdCurveCount = thresholdCurveCount + 1
    if curve == false then return nil end
    return curve
end

--- Curve for a NORMALIZED percentage, evaluated against the 0-1 FRACTION that
--- UnitHealthPercent / UnitPowerPercent / EvaluateRemainingPercent all share.
local function GetThresholdCurve(pct)
    local t = pct / 100
    if t < 0.002 then t = 0.002 elseif t > 0.998 then t = 0.998 end
    return GetStepCurve(pct, t, 0.001, 1)
end

--- Shared evaluation: hand the curve to the engine, read the result's zero-ness.
--- `unmodified`/`predicted` are both false deliberately - an incoming heal or a
--- transient modifier must not flip a threshold gate back and forth.
local function EvaluateBelow(unit, pct, isPower, powerType)
    local curve = GetThresholdCurve(pct)
    if not (curve and unit and BlizzardAPI.IsSecretZero) then return nil end
    local ok, result
    if isPower then
        if not UnitPowerPercent then return nil end
        ok, result = pcall(UnitPowerPercent, unit, powerType, false, curve)
    else
        if not UnitHealthPercent then return nil end
        ok, result = pcall(UnitHealthPercent, unit, false, curve)
    end
    if not ok or result == nil then return nil end
    local zero = BlizzardAPI.IsSecretZero(result)
    if zero == nil then return nil end
    return not zero
end

-- Per-tick memo. A rotation build asks the same question many times inside one
-- update, and every miss costs a curve evaluation plus a widget round-trip.
-- "?" stands in for nil, which a Lua table cannot store as a cached answer.
-- Memo layout: belowMemo[kind][unit][pct], kind = "h" for health or the power type
-- (or "p" when none was given) for power. Nested rather than a concatenated string
-- key so a hit builds no string; leaves persist and are wiped in place each window.
local belowMemo, belowMemoAt = {}, 0
local HEALTH_KIND, POWER_KIND_DEFAULT = "h", "p"
local BELOW_MEMO_WINDOW = 0.1
local NO_ANSWER = "?"
-- Cost counters. Each MISS is a curve evaluation plus a FontString round-trip;
-- hits are table lookups. Surfaced by /jac inspect perf so the real cost of this
-- layer is measured rather than assumed.
local belowHits, belowMisses, belowWipes = 0, 0, 0
function BlizzardAPI.GetThresholdGateStats()
    return belowHits, belowMisses, belowWipes, thresholdCurveCount
end
local function CachedBelow(unit, pct, isPower, powerType)
    if type(unit) ~= "string" then return nil end
    -- Normalize ONCE, here: the memo key and the curve cache must agree, or two
    -- spellings of the same threshold would each build a curve and never share
    -- a memo entry.
    pct = NormalizePct(pct)
    if not pct then return nil end
    local now = GetTime()
    if now - belowMemoAt >= BELOW_MEMO_WINDOW then
        for _, byUnit in pairs(belowMemo) do
            for _, leaf in pairs(byUnit) do wipe(leaf) end
        end
        belowMemoAt = now
        belowWipes = belowWipes + 1
    end
    local kind = HEALTH_KIND
    if isPower then
        if powerType ~= nil then
            kind = powerType
        else
            kind = POWER_KIND_DEFAULT
        end
    end
    local byUnit = belowMemo[kind]
    if not byUnit then
        byUnit = {}
        belowMemo[kind] = byUnit
    end
    local leaf = byUnit[unit]
    if not leaf then
        leaf = {}
        byUnit[unit] = leaf
    end
    local hit = leaf[pct]
    if hit ~= nil then
        belowHits = belowHits + 1
        if hit == NO_ANSWER then return nil end
        return hit
    end
    belowMisses = belowMisses + 1
    local result = EvaluateBelow(unit, pct, isPower, powerType)
    leaf[pct] = (result == nil) and NO_ANSWER or result
    return result
end

--- Plain true/false, or nil when the value cannot be read. Never test a possibly
--- secret boolean for truthiness directly - that throws.
local function ReadableBool(v)
    if v == nil then return nil end
    if IsSecretValue and IsSecretValue(v) then return nil end
    if type(v) ~= "boolean" then return v and true or false end
    return v
end

--- Can this party member actually receive a heal right now? Dead members need a
--- rez, not a heal, and a direct health gate would otherwise count a corpse as
--- the lowest-health ally in the group.
local function IsHealableParty(unit)
    if ReadableBool(UnitExists(unit)) ~= true then return false end
    if ReadableBool(UnitIsDeadOrGhost(unit)) ~= false then return false end
    if ReadableBool(UnitIsConnected(unit)) == false then return false end
    return true
end

--- How many party members are below `pct` health, read DIRECTLY. Returns nil if
--- any member cannot be answered, so callers can fall back to the alert-key path
--- rather than acting on a partial count.
--- Direct beats the alert keys: no accessibility CVar, and 5% threshold steps
--- instead of 10%. It asks party1-4 only: like the alert keys it leaves out other raid
--- groups, and unlike them it leaves out the player.
function BlizzardAPI.GetPartyBelowCount(pct)
    local n = 0
    for i = 1, 4 do
        local unit = "party" .. i
        if IsHealableParty(unit) then
            local below = CachedBelow(unit, pct, false, nil)
            if below == nil then return nil end
            if below then n = n + 1 end
        end
    end
    return n
end

--- Is the whole threshold-gate mechanism usable on this client right now? One
--- probe against the player, so callers and diagnostics can distinguish "the
--- answer is no" from "we cannot answer". Cheap: it rides the same memo.
function BlizzardAPI.IsThresholdGateAvailable()
    return CachedBelow("player", 50, false, nil) ~= nil
end

-- The kind of content the player is in, for per-content visibility. Plain values: instance
-- information is not secret. Anything that is none of these - housing plots, for one -
-- reads as open world.
local CONTENT_BY_INSTANCE = { party = "dungeon", raid = "raid", pvp = "pvp", arena = "pvp", scenario = "delve" }

--- "world", "delve" (delves and other scenarios), "dungeon", "raid" or "pvp" (battlegrounds
--- and arenas).
function BlizzardAPI.GetContentType()
    local inInstance, instanceType = IsInInstance()
    if not inInstance then return "world" end
    -- Only INSIDE an instance: this is the PARTY's delve state, so it can be true for a
    -- member standing in the open world while the others are in.
    if C_PartyInfo and C_PartyInfo.IsDelveInProgress and C_PartyInfo.IsDelveInProgress() then
        return "delve"
    end
    return CONTENT_BY_INSTANCE[instanceType] or "world"
end

-- The target's level gap: read by several queue stages every build, so the answer is kept until
-- the target, its classification or a level changes, or combat starts or ends (when secrecy can
-- flip: the next read is live again). false marks an unknown answer. Kept only while the
-- clearing events are registered; without them every call reads live.
-- A target change also expires the threshold memo above: it is keyed by unit token, so a
-- warm "target" leaf would otherwise answer for the new target until its window ran out.
local targetDeltaMemo
local targetDeltaMemoOn = false
if CreateFrame then
    local deltaFrame = CreateFrame("Frame")
    for _, event in ipairs({"PLAYER_TARGET_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
                            "PLAYER_LEVEL_UP", "UNIT_CLASSIFICATION_CHANGED", "UNIT_LEVEL"}) do
        pcall(deltaFrame.RegisterEvent, deltaFrame, event)
    end
    deltaFrame:SetScript("OnEvent", function(_, event)
        targetDeltaMemo = nil
        if event == "PLAYER_TARGET_CHANGED" then belowMemoAt = 0 end
    end)
    targetDeltaMemoOn = true
end

local function ReadTargetLevelDelta()
    local classOk, classification = pcall(UnitClassification, "target")
    if not classOk or IsSecretValue(classification)
       or (classification ~= "normal" and classification ~= "trivial") then return nil end
    local targetOk, targetLevel = pcall(UnitLevel, "target")
    local playerOk, playerLevel = pcall(UnitLevel, "player")
    if not targetOk or not playerOk or IsSecretValue(targetLevel) or IsSecretValue(playerLevel)
       or type(targetLevel) ~= "number" or targetLevel < 1
       or type(playerLevel) ~= "number" or playerLevel < 1 then return nil end
    return targetLevel - playerLevel
end

--- Relative level of a regular hostile target, or nil when unknown or non-regular.
--- UnitLevel returns -1 for skull-level targets; that is unknown here, not a numeric level.
function BlizzardAPI.GetTargetLevelDelta()
    if not targetDeltaMemoOn then return ReadTargetLevelDelta() end
    if targetDeltaMemo == nil then targetDeltaMemo = ReadTargetLevelDelta() or false end
    if targetDeltaMemo == false then return nil end
    return targetDeltaMemo
end

--- Is a surface set to be hidden in the content the player is in right now? `hideIn` is
--- the surface's sparse set of hidden kinds; an empty one costs nothing but the check.
function BlizzardAPI.HiddenInContent(hideIn)
    if not (hideIn and next(hideIn)) then return false end
    return hideIn[BlizzardAPI.GetContentType()] == true
end

-- Group membership. IsInGroup and IsInRaid are absent from both clients' generated API
-- docs, so whether they can return secret values is undocumented: every read goes
-- through ReadableBool, and an unreadable or failed call is unknown (nil), never solo.
local function ReadGroupProbe(fn)
    if not fn then return nil end
    local ok, value = pcall(fn)
    if not ok then return nil end
    return ReadableBool(value)
end

--- Is the player in a party or raid? true / false, or nil when unknown.
function BlizzardAPI.IsGrouped()
    return ReadGroupProbe(IsInGroup)
end

--- "solo", "party" or "raid", or nil when unknown. Content type is separate
--- (GetContentType): a party in the open world and a party in a dungeon both read "party".
function BlizzardAPI.GetGroupContext()
    local grouped = BlizzardAPI.IsGrouped()
    if grouped == nil then return nil end
    if grouped == false then return "solo" end
    local raid = ReadGroupProbe(IsInRaid)
    if raid == nil then return nil end
    if raid then return "raid" end
    return "party"
end

function BlizzardAPI.IsUnitHealthBelow(unit, pct)
    local below = CachedBelow(unit, pct, false, nil)
    if below ~= nil then return below, "gate" end
    -- The player vignette is a coarse last resort, never evidence for a lower
    -- threshold, another unit, or healthy state when the warning is absent.
    if unit == "player" and type(pct) == "number" and pct >= 35 and pct <= 100
        and not UnitIsDeadOrGhost("player") and BlizzardAPI.GetLowHealthState() == true then
        return true, "vignette"
    end
    return nil, "unknown"
end

--- Is this unit's power below `pct` percent? Same engine-side comparison as the
--- health gate (UnitPowerPercent takes the identical curve argument), which is
--- what finally makes CONTINUOUS resources gateable: mana, energy, focus, rage,
--- runic power, astral power. Until now the only power fact available was
--- IsSpellUsable().insufficientPower - "can I afford this right now", never
--- "am I saving up". DISCRETE points (combo points, holy power, chi) have an
--- exact read of their own; keep using that instead of this.
--- @param powerType number|nil Enum.PowerType; nil = the unit's current type
function BlizzardAPI.IsUnitPowerBelow(unit, pct, powerType)
    return CachedBelow(unit, pct, true, powerType)
end

local function PlainRecoveryNumber(value)
    return not BlizzardAPI.IsSecretValue(value) and type(value) == "number"
        and value == value and value >= 0 and value < math.huge
end

-- Steady-rate estimates only: no inferred casting lockout, hidden-resource
-- reconstruction or cached out-of-combat values carried into combat.
function BlizzardAPI.GetManaRecoveryEstimate()
    if not (UnitPower and UnitPowerMax and GetManaRegen) then return nil, "unavailable" end
    local okMax, maximum = pcall(UnitPowerMax, "player", Enum.PowerType.Mana)
    if not okMax then return nil, "maximum denied" end
    if not PlainRecoveryNumber(maximum) then return nil, "maximum unreadable" end
    if maximum == 0 then return nil, "no mana" end
    local okPower, current = pcall(UnitPower, "player", Enum.PowerType.Mana)
    if not okPower then return nil, "current denied" end
    if not PlainRecoveryNumber(current) or current > maximum then return nil, "current unreadable" end
    local okRegen, base, casting = pcall(GetManaRegen)
    if not okRegen then return nil, "regeneration denied" end
    if not PlainRecoveryNumber(casting) then
        return nil, "regeneration unreadable"
    end
    local missing = maximum - current
    if missing == 0 then return 0, "readable", 0 end
    local baseFull, castingFull
    if PlainRecoveryNumber(base) and base > 0 then baseFull = missing / base end
    if casting > 0 then castingFull = missing / casting end
    if (baseFull and not PlainRecoveryNumber(baseFull))
       or (castingFull and not PlainRecoveryNumber(castingFull)) then
        return nil, "estimate invalid"
    end
    if casting == 0 then return nil, "no combat regeneration", baseFull end
    return castingFull, "readable", baseFull
end

--- Mana regenerated per second outside the five-second rule: GetManaRegen's base rate
--- (per second; the character stat tooltip multiplies it by 5). nil when unreadable or zero.
function BlizzardAPI.GetBaseManaRegen()
    if not GetManaRegen then return nil end
    local ok, base = pcall(GetManaRegen)
    if not ok or not PlainRecoveryNumber(base) or base <= 0 then return nil end
    return base
end

--- Which band does this unit's health fall in? `boundaries` is an ASCENDING
--- list of percentages; returns 1 for "below the first", #boundaries+1 for "at
--- or above the last", or nil if any gate could not answer.
--- Costs one gate per boundary tested (it short-circuits at the first hit), so
--- keep the list short and DECISION-shaped: boundaries should come from what a
--- feature does differently, never from wanting resolution. See the SCOPE RULE
--- above.
function BlizzardAPI.GetHealthBand(unit, boundaries)
    if type(boundaries) ~= "table" then return nil end
    for i = 1, #boundaries do
        local below = CachedBelow(unit, boundaries[i], false, nil)
        if below == nil then return nil end
        if below then return i end
    end
    return #boundaries + 1
end

--- Power equivalent of GetHealthBand.
function BlizzardAPI.GetPowerBand(unit, boundaries, powerType)
    if type(boundaries) ~= "table" then return nil end
    for i = 1, #boundaries do
        local below = CachedBelow(unit, boundaries[i], true, powerType)
        if below == nil then return nil end
        if below then return i end
    end
    return #boundaries + 1
end

--- "There is nothing to heal right now": the player is provably at full AND no
--- party member is below the alert threshold. TRUE only on certain answers -
--- any doubt returns false, because every caller uses this to SUPPRESS a cue
--- and a wrong suppression hides a real one. Memoized at 0.25s: it feeds
--- per-icon decisions on the render path.
local healUnneededCache, healUnneededAt = false, 0
function BlizzardAPI.IsHealingUnneeded()
    local now = GetTime()
    if now - healUnneededAt < 0.25 then return healUnneededCache end
    healUnneededAt = now
    healUnneededCache = false
    -- A count of 0 with the ally-low signal OFF means "cannot see", not "nobody
    -- hurt" - that is the doubt this must answer false on.
    if BlizzardAPI.IsUnitFullHealth("player") == true and BlizzardAPI.IsPartyLowAvailable() then
        healUnneededCache = (BlizzardAPI.GetPartyLowCount() == 0)
    end
    return healUnneededCache
end

--------------------------------------------------------------------------------
-- DURATION THRESHOLDS - "is this aura/cooldown below N% or N seconds remaining".
-- The same engine-side comparison as the health gates: LuaDurationObject's
-- Evaluate* methods take the identical curve argument, and the zero-gate reads the
-- result. Field-verified in combat 2026-08-10 against ground truth in both states.
--
-- Two facts that had to be measured rather than assumed, both settled:
--   * EvaluateRemainingPercent's domain is the 0-1 FRACTION - the same as
--     UnitHealthPercent - so the percentage curves above are shared with them.
--   * The result is SECRET for a cooldown in combat and PLAIN for a non-secret
--     aura. Costs nothing: IsSecretZero has a plain fast path, so one call covers
--     both. Callers must still never read the number - see the SCOPE RULE above;
--     plainness is a property of one aura, not of the API.
--------------------------------------------------------------------------------

-- Seconds thresholds evaluate against a raw duration, not the 0-1 fraction, so
-- they need their own domain - but the same builder and the same cache. The key
-- is the negated tenths, offset past zero, so "below 5 seconds" and "below 5 percent"
-- (keys 0-100) can never collide and a lookup builds no string.
local SECONDS_DOMAIN = 3600      -- an hour; longer than any buff or cooldown
local function GetSecondsCurve(sec)
    if type(sec) ~= "number" or sec ~= sec or sec <= 0 then return nil end
    local tenths = math_floor(sec * 10 + 0.5)
    sec = tenths / 10
    -- Epsilon from the THRESHOLD, never the domain bound: a domain-scaled one
    -- makes a multi-second ramp that interpolates instead of stepping, which turns
    -- a threshold into a value read.
    return GetStepCurve(-1 - tenths, sec, math_max(sec * 0.002, 0.001), SECONDS_DOMAIN)
end

--- Shared tail: evaluate one method against one curve and read the result's
--- zero-ness. The curve is 100 BELOW the threshold and 0 at/above it, so a
--- non-zero result means below. nil = no answer; callers must keep their fallback.
--- Counted into the SAME miss counter as the unit-threshold gates. Deliberately not
--- memoised: a duration object is a fresh userdata per call, so there is no stable
--- key to memo on, and the per-tick caches that would work live at the CALLER (a
--- DoT entry, a maintenance entry) where the identity is stable. Counting them here
--- means /jac inspect perf sees the real total instead of reporting only half the
--- layer - the DoT path runs per rotation spell per build and would otherwise be
--- invisible.
local function DurationBelow(durObj, method, curve)
    local fn = curve and durObj and durObj[method]
    if not fn then return nil end
    belowMisses = belowMisses + 1
    local ok, result = pcall(fn, durObj, curve)
    if not ok or result == nil then return nil end
    local zero = BlizzardAPI.IsSecretZero(result)
    if zero == nil then return nil end
    return not zero
end

--- Is less than `pct` percent of this duration left?
function BlizzardAPI.IsDurationBelowPercent(durObj, pct)
    pct = NormalizePct(pct)
    if not pct then return nil end
    return DurationBelow(durObj, "EvaluateRemainingPercent", GetThresholdCurve(pct))
end

--- Are fewer than `seconds` seconds left?
function BlizzardAPI.IsDurationBelowSeconds(durObj, seconds)
    return DurationBelow(durObj, "EvaluateRemainingDuration", GetSecondsCurve(seconds))
end

--- The duration object for a live aura instance, or nil. GetAuraDuration requires unit
--- aura access (RequiresUnitAuraAccess, since 12.1.0) and throws while auras are secret,
--- so in combat this is normally nil even with a valid instance id in hand. nil is no
--- answer: callers (MaintenanceTracker, DotTracker, UIRenderer) keep their own fallback.
function BlizzardAPI.GetAuraDurationObject(unit, auraInstanceID)
    if not (unit and auraInstanceID and C_UnitAuras and C_UnitAuras.GetAuraDuration) then
        return nil
    end
    local ok, d = pcall(C_UnitAuras.GetAuraDuration, unit, auraInstanceID)
    return ok and d or nil
end

--- Does this unit carry an absorb shield? UnitGetTotalAbsorbs is secret, so
--- before the zero-gate this was unknowable for anyone but ourselves (the
--- absorb GLOW booleans cover the player only). nil = no answer.
function BlizzardAPI.UnitHasAbsorb(unit)
    if not (unit and UnitGetTotalAbsorbs and BlizzardAPI.IsSecretZero) then return nil end
    local ok, amount = pcall(UnitGetTotalAbsorbs, unit)
    if not ok or amount == nil then return nil end
    local zero = BlizzardAPI.IsSecretZero(amount)
    if zero == nil then return nil end
    return not zero
end

--- Is this aura at or above `threshold` stacks? The engine returns the count as text at or
--- above the threshold and an EMPTY string below it (captured on Forever, and documented on both
--- clients), so the count itself is never read. nil = refused (RequiresUnitAuraAccess, 12.1.0)
--- or a secret string, whose emptiness cannot be tested.
--- An aura that does not stack has 0 applications: it is empty at every threshold, 1 included.
function BlizzardAPI.AuraStacksAtLeast(unit, auraInstanceID, threshold)
    local fn = C_UnitAuras and C_UnitAuras.GetAuraApplicationDisplayCount
    if not (fn and unit and auraInstanceID and threshold) then return nil end
    local ok, text = pcall(fn, unit, auraInstanceID, threshold)
    if not ok or IsSecretValue(text) then return nil end
    return text ~= nil and text ~= ""
end

local stackRotationImport
--- The same question addressed by SPELL id instead of instance id - the form SimC
--- speaks. Any rank of the spell counts (on Forever the aura carries its own rank's id), and an
--- aura that is up counts as one stack, as SimC counts it.
--- @return boolean|nil true / false / nil when the answer cannot be trusted
function BlizzardAPI.GetAuraStackAtLeast(unit, spellID, threshold)
    if not (unit and spellID and threshold and C_UnitAuras
            and BlizzardAPI.AuraStacksAtLeast) then return nil end
    if threshold <= 0 then return true end          -- "at least zero" is always true
    local onPlayer = unit == "player" and C_UnitAuras.GetPlayerAuraBySpellID
    local lookup = onPlayer or C_UnitAuras.GetUnitAuraBySpellID
    if not lookup then return nil end
    if stackRotationImport == nil then
        stackRotationImport = LibStub("JustAC-RotationImport", true) or false
    end
    local chain = stackRotationImport and stackRotationImport.RankChain
        and stackRotationImport.RankChain(spellID)
    local instId
    for i = 1, chain and #chain or 1 do
        local id = chain and chain[i] or spellID
        local ok, aura
        if onPlayer then ok, aura = pcall(lookup, id) else ok, aura = pcall(lookup, unit, id) end
        if not ok then return nil end
        if aura then
            instId = aura.auraInstanceID
            if IsSecretValue(instId) then return nil end
            if instId then break end
        end
    end
    if not instId then
        -- Nothing came back. That means ZERO STACKS only where the lookup can be
        -- trusted: these queries are RequiresNonSecretAura, so under aura secrecy a
        -- PRESENT aura also returns nothing and absent-vs-hidden is undecidable.
        -- Answer only in the clear; otherwise say nothing and let callers fail open.
        if BlizzardAPI.AreAurasSecret and BlizzardAPI.AreAurasSecret() then return nil end
        return false
    end
    if threshold <= 1 then return true end
    return BlizzardAPI.AuraStacksAtLeast(unit, instId, threshold)
end

--------------------------------------------------------------------------------
-- Managed setup for the party health alert (the signal group heals ride on).
--
-- Without this the player must find the alert in Blizzard's Accessibility
-- settings themselves, which is most of the reason the feature goes unused.
-- The addon may configure it because a controlled experiment (2026-08-09,
-- armed error capture) PROVED an addon-side SetCVar here does NOT taint the
-- alert manager: its laundered keys kept flipping plainly through several
-- fights after the write, with zero taint blocks recorded.
--
-- Discipline, mirroring the nameplate-CVar precedent: save exactly what we
-- found BEFORE the first write, never overwrite that snapshot with our own
-- values, and hand it all back when switched off. Writes are pcall'd - CVar
-- sets have been combat-restricted on some clients.
--------------------------------------------------------------------------------

local PARTY_ALERT_DEFAULT_PERCENT = 50

--- CVar value for a threshold percent, from Blizzard's own option table when
--- it is loaded (settings definitions are load-on-demand), else the shipped
--- layout: 0 = off, then 100, 90 ... 10.
function BlizzardAPI.PartyAlertValueForPercent(pct)
    local util = CombatAudioAlertUtil ---@diagnostic disable-line: undefined-global
    local get = util and util.GetPartyHealthPercentInfo
    if get then
        for v = 1, 20 do
            local ok, info = pcall(get, v)
            if not ok or type(info) ~= "table" then break end
            if info.percentVal == pct then return v end
        end
    end
    if pct and pct >= 10 and pct <= 100 and pct % 10 == 0 then return (110 - pct) / 10 end
    return nil
end

--- Turn the alert on at `pct`, silently. `store` is a persistent table (the
--- addon's saved variables) that receives the pre-change snapshot.
--- @return boolean applied, number|nil percent
function BlizzardAPI.ApplyManagedPartyAlert(store, pct)
    if type(store) ~= "table" or not SetCVar then return false end
    pct = pct or PARTY_ALERT_DEFAULT_PERCENT
    local value = BlizzardAPI.PartyAlertValueForPercent(pct)
    if not value then return false end
    -- Snapshot ONCE: a second apply must not capture our own values as the
    -- "originals" - that is how a restore silently becomes a no-op.
    if type(store.saved) ~= "table" then
        store.saved = {
            enabled = GetCVar("CAAEnabled"),
            percent = GetCVar("CAAPartyHealthPercent"),
            volume  = GetCVar("CAAPartyHealthVolume"),
        }
    end
    local ok = true
    ok = pcall(SetCVar, "CAAEnabled", "1") and ok
    ok = pcall(SetCVar, "CAAPartyHealthPercent", tostring(value)) and ok
    ok = pcall(SetCVar, "CAAPartyHealthVolume", "0") and ok
    store.percent = pct
    return ok, pct
end

--- Hand back exactly what was there before. Keeps the snapshot when a write
--- fails (combat restriction) so a later attempt can still restore it.
function BlizzardAPI.RestoreManagedPartyAlert(store)
    local saved = type(store) == "table" and store.saved or nil
    if not saved or not SetCVar then return true end
    local ok = true
    if saved.enabled ~= nil then ok = pcall(SetCVar, "CAAEnabled", saved.enabled) and ok end
    if saved.percent ~= nil then ok = pcall(SetCVar, "CAAPartyHealthPercent", saved.percent) and ok end
    if saved.volume  ~= nil then ok = pcall(SetCVar, "CAAPartyHealthVolume",  saved.volume)  and ok end
    if ok then store.saved = nil end
    return ok
end

--- Primary resource at cap, via the player-frame full-power pulse: the engine
--- branches on the secret amount and Plays/Stops the animation, leaving a plain
--- IsPlaying() (validated in combat 2026-07-24 - oscillates exactly with
--- energy/rage capping). Animations do not run on hidden frames, so a unit-frame
--- replacement addon yields a permanent false (fail-open), never a frozen true.
--- Only power types Blizzard gives a full-power animation ever report true.
function BlizzardAPI.IsPrimaryPowerCapped()
    local pf = PlayerFrame ---@diagnostic disable-line: undefined-global
    local f = pf and pf.PlayerFrameContent and pf.PlayerFrameContent.PlayerFrameContentMain
    f = f and f.ManaBarArea and f.ManaBarArea.ManaBar and f.ManaBarArea.ManaBar.FullPowerFrame
    local anim = f and f.PulseFrame and f.PulseFrame.PulseAnim
    if not (anim and anim.IsPlaying) then return false end
    local ok, playing = pcall(anim.IsPlaying, anim)
    return ok and playing == true
end

--- Engine-classified "unit currently has a crowd-control aura". CROWD_CONTROL is the
--- engine's own classification - no curated list. Answers only while auras are readable:
--- GetUnitAuraInstanceIDs carries RequiresUnitAuraAccess since 12.1.0, so under aura
--- secrecy (combat) the call fails and this reads false. The in-combat validation of
--- 2026-07-24 predates that. Fail-open: any doubt reads as "not CC'd".
function BlizzardAPI.IsUnitCrowdControlled(unit)
    if not (C_UnitAuras and C_UnitAuras.GetUnitAuraInstanceIDs) then return false end
    local ok, t = pcall(C_UnitAuras.GetUnitAuraInstanceIDs, unit, "HARMFUL|CROWD_CONTROL")
    if not ok or type(t) ~= "table" then return false end
    local okN, n = pcall(LengthOf, t)
    if not okN or type(n) ~= "number" then return false end
    if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(n) then return false end
    return n > 0
end

--- Channeling right now? Own-unit channel info is fully plain in combat -
--- SecretWhenUnitSpellCastRestricted fires only for OTHER units (validated in
--- combat 2026-07-24, every field plain).
function BlizzardAPI.IsPlayerChanneling()
    return (UnitChannelInfo("player")) ~= nil
end

--- "Took unabsorbed damage within the last ~0.25s". The PlayerFrame animated-loss
--- bar is Show()n/Hide()n by privileged control flow on secret health deltas, so its
--- visibility reads plain - validated in combat 2026-07-24: flaps at ~1s cadence
--- under sustained damage, and stays hidden entirely while an absorb is up (its
--- OnUpdate cancels on any absorb). IsVisible, NOT IsShown: a unit-frame replacement
--- addon that hides PlayerFrame stops the bar updating, and IsVisible reads false
--- through the hidden ancestor instead of serving a frozen true.
function BlizzardAPI.IsActivelyTakingDamage()
    local pf = PlayerFrame ---@diagnostic disable-line: undefined-global
    local f = pf and pf.PlayerFrameContent and pf.PlayerFrameContent.PlayerFrameContentMain
    f = f and f.HealthBarsContainer and f.HealthBarsContainer.PlayerFrameHealthBarAnimatedLoss
    if not (f and f.IsVisible) then return false end
    local ok, vis = pcall(f.IsVisible, f)
    return ok and vis == true
end

--------------------------------------------------------------------------------
-- Target CC Immunity Detection
-- Asked by CastInterruptTracker, whose result both panels read, so they always agree.
-- Refreshed on PLAYER_TARGET_CHANGED, PLAYER_REGEN_ENABLED and world entry.
-- Live read first (readable for resolved targets since 12.0.7); the name cache is a hedge.
--------------------------------------------------------------------------------

-- Creature type cache for CC immunity detection (Mechanical / Totem).
--
-- HISTORY: a Feb-2026 measurement found UnitCreatureType() AND UnitGUID() secret in
-- combat and built an OOC-only cache; the re-check below superseded it for the target.
-- UnitGUID() can still be secret on Retail or in restricted contexts; Forever's
-- 2026-11-18 mob-profile sample read GUIDs plain in and out of combat on two NPC types.
-- That sample does not establish dungeon/group readability. Guard every live read.
-- UnitIsUnit(boss1-5) is SecretWhenUnitComparisonRestricted - boolean-testing it THROWS
-- on an addon-restricted map, so route it via SafeUnitIsUnit. Fail-open throughout: an
-- unknowable type means IsTargetCCImmune() answers false (assume CC-able).
--
-- In-game verified 2026-06-28, build 12.0.7: UnitCreatureType("target") is
-- READABLE in combat for resolved targets - targeting resolves the unit, so
-- the type reads back mid-combat (the Feb-2026 finding no longer holds for the target).
-- UnitName is likewise readable in combat. The secret system is volatile (it loosened
-- since Feb 2026), so as a hedge we cache the type keyed by the readable UnitName
-- whenever it's available - a pre-warmed fallback if Blizzard ever re-secrets it.
-- Resolution order (BlizzardAPI.GetTargetCreatureTypeID below): live read -> name
-- cache -> fail-open (assume CC-able).

-- Persistent, bounded name->creatureTypeID cache (account-wide via JustACGlobal).
-- Flat numeric values; hard cap that wipes + re-warms so it never grows without bound.
local NAME_TYPE_CACHE_CAP = 1500

-- Shared bounded-insert for the JustACGlobal caches below: lazily creates
-- g[cacheKey] with its g[cacheKey.."N"] counter, and on a NEW key wipes at cap
-- (wipe-and-relearn) before counting it. Returns the cache table; the caller
-- writes the value.
local function BoundedGlobalCache(cacheKey, cap, key)
    if not _G.JustACGlobal then _G.JustACGlobal = {} end
    local g = _G.JustACGlobal
    local nKey = cacheKey .. "N"
    local c = g[cacheKey]
    if not c then c = {}; g[cacheKey] = c; g[nKey] = 0 end
    if c[key] == nil then
        if (g[nKey] or 0) >= cap then
            wipe(c); g[nKey] = 0
        end
        g[nKey] = (g[nKey] or 0) + 1
    end
    return c
end

-- Localized creature-type name -> numeric ID, built once from C_CreatureInfo
-- (locale-correct - no hardcoded type strings).
local creatureTypeByName = nil
local function BuildCreatureTypeMap()
    if creatureTypeByName then return end
    creatureTypeByName = {}
    if C_CreatureInfo and C_CreatureInfo.GetCreatureTypeIDs and C_CreatureInfo.GetCreatureTypeInfo then
        for _, tid in ipairs(C_CreatureInfo.GetCreatureTypeIDs()) do
            local info = C_CreatureInfo.GetCreatureTypeInfo(tid)
            if info and info.name then creatureTypeByName[info.name] = tid end
        end
    end
end

local function StoreNameType(name, typeID)
    if not name or not typeID then return end
    local c = BoundedGlobalCache("creatureTypeCache", NAME_TYPE_CACHE_CAP, name)
    c[name] = typeID
end
-- The type id already stored for the current target (RefreshTargetCreatureType clears it):
-- GetTargetCreatureTypeID is asked every build and need not rewrite the same pair.
local storedTargetTypeID = nil

-- Persistent, bounded name -> npcID cache, same shape and cap as the type cache above.
-- UnitGUID can be secret in combat, and a mid-fight target swap then loses the mob's
-- identity outright - and with it every chance to apply what we already learned about that
-- mob type. UnitName stays readable (the type cache above already leans on this), and a name
-- is enough to look up what was recorded while the GUID WAS readable.
--
-- Names are not unique across the game, so a recovered id is weaker evidence than one read
-- from a GUID. It is therefore allowed to READ what we know and never to WRITE it: nothing
-- reaches the immunity table on the strength of a name match. Same evidence rule as
-- engine-announced vs inferred immunity.
local function StoreNameNPCID(name, npcID)
    if not name or not npcID then return end
    local c = BoundedGlobalCache("npcIDCache", NAME_TYPE_CACHE_CAP, name)
    c[name] = npcID
end

local function LookupNameNPCID(name)
    if not name then return nil end
    local g = _G.JustACGlobal
    return g and g.npcIDCache and g.npcIDCache[name] or nil
end

-- Instance-level CC immunity cache (keyed by NPC ID from GUID).
-- UnitGUID() can be secret in combat; the NPC ID then comes from a target acquired out of
-- combat, the readable-name inference mid-combat, or the combat-exit backfill.  When a CC
-- failure is detected and the NPC ID is known, that mob TYPE is remembered for
-- the rest of the instance - all future mobs with the same NPC ID are suppressed
-- without needing to re-learn.
--
-- PER MECHANIC. A creature's immunities are a per-mechanic mask on the server, and "immune
-- to stuns, fine with incapacitates" is an ordinary mob. One bounced stun used to strip every
-- CC from that mob type for the zone; now it strips only the stuns.
local ccImmuneNPCIDs = {}           -- [ImmuneKey(npcID, mech)] = true; persists across pulls

-- ponytail: numeric key npcID*100+mech (mechanic IDs are < 100) - flat, no per-frame strings.
local function ImmuneKey(npcID, mech) return npcID * 100 + mech end

local currentTargetNPCID = nil      -- NPC ID from GUID when readable (authoritative)
local inferredTargetNPCID = nil     -- NPC ID recovered by NAME when the GUID is secret

--- Extract NPC ID from a WoW GUID string.
--- Creature GUIDs: "Creature-0-SERVERID-INSTANCEID-ZONEID-NPCID-SPAWNUID"
--- Vehicle GUIDs:  "Vehicle-0-..." (same layout)
--- Returns tonumber(npcID) or nil for non-creature GUIDs (Player, Pet, etc.).
local function ExtractNPCID(guid)
    if not guid then return nil end
    local unitType, _, _, _, _, npcID = strsplit("-", guid)
    if unitType == "Creature" or unitType == "Vehicle" then
        return tonumber(npcID)
    end
    return nil
end
BlizzardAPI.NpcIDFromGUID = ExtractNPCID

-- CC-failure learning: mark the current target as CC-immune for the rest of combat once
-- something proves CC doesn't work on it.  Reset on PLAYER_TARGET_CHANGED and
-- PLAYER_REGEN_ENABLED.
--
-- This used to poll UnitIsCrowdControlled("target") after each CC. That function DOES NOT
-- EXIST: it appears nowhere in the 12.0 UI source, not even in the generated API
-- documentation, so the poll sat behind `if UnitIsCrowdControlled then` and never ran once.
-- Learning was left resting entirely on the two engine announcements below, which only fire
-- when the engine says "Immune" outright - so the ordinary case (the CC resolves, or is
-- quietly ignored, and the cast rolls on) taught us nothing and CC kept being offered.
-- Do not re-add a UnitIsCrowdControlled poll. The combat log, which would answer this
-- directly via SPELL_MISS, is a hard-blocked data source in 12.0 (see Debug/Validation.lua).
local ccImmuneMechs = {}            -- [mech] = source; what the current target shrugged off

-- Assigned further down, once the target-cast state it reads exists; called from
-- NotifyCCCastOnTarget, which only runs long after load.
local ArmCCInterruptCheck

-- Direct immunity signals (wired up in InitTargetCastTracking below).  The engine
-- announces a shrugged-off spell outright - that beats inferring immunity from a
-- crowd-control aura that never showed up.  Both signals are only trusted inside a
-- short window after a CC attempt, so an unrelated damage immunity (a shielded mob,
-- a phase where the boss ignores damage) can't condemn a target that CC would land on.
local CC_IMMUNE_SIGNAL_WINDOW = 1.5 -- seconds a CC attempt counts as "just tried"
local ccAttemptTime = 0             -- GetTime() when the player SENT a CC at the target
local ccAttemptMech = nil           -- that CC's mechanic (INTERRUPT_ABILITIES mech)
local ccAttemptSpell = nil          -- that CC's spell, until its cast completes
local ccAttemptPBAoE = false        -- that CC was self-centered: no proof it reached the target
local ccImmuneSignal = nil          -- which signal marked the target immune (diagnostics)

--- The window opens at SENT, so a cast-time CC (Polymorph, Fear) resolves after it has
--- closed and its "Immune" would teach nothing. Restart it when that same cast completes.
--- Idempotent: the spell is forgotten on the first call, and a target change or combat end
--- zeroes the attempt first, so a swap mid-cast cannot teach the new target.
local function RestartCCAttemptWindow(spellID)
    if not ccAttemptSpell or ccAttemptTime == 0 then return end
    if IsSecretValue(spellID) or spellID ~= ccAttemptSpell then return end
    ccAttemptSpell = nil
    ccAttemptTime = GetTime()
end

-- Cross-session CC immunity, account-wide (JustACGlobal), keyed by ImmuneKey(npcID, mech).
--
-- Only ENGINE-ANNOUNCED immunities are written here. "cast-continued" is an inference - it
-- proves the CC did not stop THAT cast, which is a weaker claim than "CC does not work on
-- this mob": a boss with an unstoppable cast would otherwise blacklist its whole type
-- forever. Inference stays in the session cache below, where a mistake dies at the next
-- zone change; only the engine saying "Immune" outright earns a place on disk.
--
-- Two sightings before it counts, so a single fluke (an immunity phase, a shield that
-- happened to be up) can't condemn a mob type permanently.
local CC_IMMUNE_DB_CAP     = 500  -- ponytail: bounded by wipe-and-relearn, as the name cache
local CC_CONFIRM_SIGHTINGS = 2

local function CCImmuneDB()
    if not _G.JustACGlobal then _G.JustACGlobal = {} end
    local g = _G.JustACGlobal
    -- The pre-mechanic table (keyed by bare npcID, "immune to everything"). Its keys would
    -- alias ImmuneKey values, so it is dropped rather than read.
    g.ccImmuneNPCs, g.ccImmuneNPCsN = nil, nil
    local db = g.ccImmuneMechs
    if not db then db = {}; g.ccImmuneMechs = db; g.ccImmuneMechsN = 0 end
    return db, g
end

local function NoteConfirmedImmunity(key)
    local db = BoundedGlobalCache("ccImmuneMechs", CC_IMMUNE_DB_CAP, key)
    db[key] = (db[key] or 0) + 1
end

local function IsConfirmedImmune(key)
    local g = _G.JustACGlobal
    local db = g and g.ccImmuneMechs
    return db ~= nil and (db[key] or 0) >= CC_CONFIRM_SIGHTINGS
end

--- What the addon has learned, and a way to throw it away. A self-modifying blacklist that
--- can be wrong needs both. /jac inspect immune cc.
--- Sightings come back as "mech:count ..." for the current target, or nil.
function BlizzardAPI.GetCCImmunityDBInfo()
    local db, g = CCImmuneDB()
    local target = currentTargetNPCID or inferredTargetNPCID
    local sightings
    if target then
        for mech = 0, 99 do
            local n = db[ImmuneKey(target, mech)]
            if n then sightings = (sightings and sightings .. " " or "") .. mech .. ":" .. n end
        end
    end
    return (g.ccImmuneMechsN or 0), target, sightings, CC_CONFIRM_SIGHTINGS,
        (currentTargetNPCID == nil and inferredTargetNPCID ~= nil)
end

function BlizzardAPI.ClearCCImmunityDB()
    local _, g = CCImmuneDB()
    g.ccImmuneMechs = nil
    g.ccImmuneMechsN = nil
end

-- Which sources are the engine's own word rather than our inference.
local CC_ENGINE_ANNOUNCED = { ["unit-combat"] = true, ["ui-error"] = true }

--- Single sink for "this target shrugged off a crowd-control MECHANIC", whatever noticed it.
--- Remembers the immunity per mob TYPE when the NPC ID is known (acquired out of combat,
--- inferred from the readable name, or backfilled on combat exit - UnitGUID is secret in
--- combat) so later pulls of the same mob skip re-learning entirely.
local function MarkTargetCCImmune(source, mech)
    if not mech then return end
    -- One sighting per target per mechanic, as the combat-exit backfill counts: every
    -- "Immune" inside the window lands here, and a shield or immunity phase sends a stream.
    -- The engine's word, once given, is kept: an inference arriving later must not reopen it.
    local prior = ccImmuneMechs[mech]
    local counted = prior ~= nil and CC_ENGINE_ANNOUNCED[prior] == true
    if not counted then ccImmuneMechs[mech] = source end
    ccImmuneSignal = source .. "@mech" .. mech
    if currentTargetNPCID then
        local key = ImmuneKey(currentTargetNPCID, mech)
        ccImmuneNPCIDs[key] = true                           -- this zone, any evidence
        if CC_ENGINE_ANNOUNCED[source] and not counted then
            NoteConfirmedImmunity(key)                       -- on disk, engine's word only
        end
    end
end

function BlizzardAPI.RefreshTargetCreatureType()
    -- Clear per-target state first; a stale NPC ID is worse than nil (nil fails open).
    currentTargetNPCID = nil
    inferredTargetNPCID = nil
    storedTargetTypeID = nil
    -- Also reset CC-failure learning on target switch - the new target might
    -- be CC-able even if the previous one wasn't.
    wipe(ccImmuneMechs)
    ccAttemptTime = 0
    ccAttemptSpell = nil
    ccImmuneSignal = nil
    local ct = UnitCreatureType and UnitCreatureType("target")
    if ct and not IsSecretValue(ct) then
        -- Pre-warm the persistent name->type cache while the type is readable, keyed
        -- by the (also-readable) UnitName - insurance if the type is ever re-secreted.
        BuildCreatureTypeMap()
        local name = UnitName and UnitName("target")
        if name and not IsSecretValue(name) then
            StoreNameType(name, creatureTypeByName[ct])
            storedTargetTypeID = creatureTypeByName[ct]
        end
    end
    -- Extract NPC ID whenever the live GUID is readable, including in Forever combat.
    -- Used to persist CC immunity per mob TYPE across pulls within an instance.
    local guid = UnitGUID and UnitGUID("target")
    local tname = UnitName and UnitName("target")
    if tname and IsSecretValue(tname) then tname = nil end
    if guid and not IsSecretValue(guid) then
        currentTargetNPCID = ExtractNPCID(guid)
        -- Learn the name while the GUID is readable, so a later in-combat swap onto this
        -- same mob type can still be identified.
        if currentTargetNPCID and tname then StoreNameNPCID(tname, currentTargetNPCID) end
    elseif tname then
        -- GUID secret (mid-fight target swap): recover the id by name. READ-ONLY - see
        -- StoreNameNPCID. It lets us APPLY what we know, never add to it.
        inferredTargetNPCID = LookupNameNPCID(tname)
    end
end

--- The target's NPC ID for LOOKUPS: the GUID-derived one when we have it, otherwise the
--- name-recovered one. Never use this to record anything - writes take currentTargetNPCID.
local function LookupTargetNPCID()
    return currentTargetNPCID or inferredTargetNPCID
end

--- Resolve the current target's creature type ID (numeric, locale-independent), or nil.
--- Order: live UnitCreatureType when readable (resolved targets, even in combat - and
--- caches it by name); else the persistent name cache (UnitName stays readable when the
--- type is secret); else nil so the caller fails open. See the creature-type notes above.
function BlizzardAPI.GetTargetCreatureTypeID()
    local ct = UnitCreatureType and UnitCreatureType("target")
    if ct and not IsSecretValue(ct) then
        BuildCreatureTypeMap()
        local id = creatureTypeByName[ct]
        if id and id ~= storedTargetTypeID then
            local name = UnitName and UnitName("target")
            if name and not IsSecretValue(name) then
                StoreNameType(name, id)
                storedTargetTypeID = id
            end
        end
        return id
    end
    -- Type secret/unavailable: fall back to the name cache.
    local name = UnitName and UnitName("target")
    if name and not IsSecretValue(name) then
        local g = _G.JustACGlobal
        if g and g.creatureTypeCache then return g.creatureTypeCache[name] end
    end
    return nil
end

-- spellID -> allowed-creature-type bitmask (bit (typeID-1) set = type allowed), from
-- SpellTargetRestrictions.TargetCreatureType on Retail. The client's own data comes first where
-- there is any (SpellDB.GetCreatureTypeMask, Forever only, where Repentance is 64); a spell in
-- neither is never dropped. Incomplete: of the Retail CC spells we suggest, Seduction (6358) and
-- Mesmerize (115268) are restricted too (64 = Humanoid only) and are not listed.
-- Regenerate per patch by intersecting INTERRUPT_ABILITIES cc spells with non-zero
-- TargetCreatureType. Retail's 118 = Dragonkin/Demon/Giant/Undead/Humanoid (blocks
-- Beast/Elemental/Mechanical/Critter).
local CC_TYPE_MASK = {
    [20066] = 118,   -- Repentance
}

--- True unless the target's creature type is KNOWN and the spell's type restriction excludes
--- it: the spell data's own mask (SpellDB.GetCreatureTypeMask: Forever Exorcism, Holy Wrath,
--- Shackle Undead...), else the curated CC mask above. Fail-open (unknown type or unrestricted spell ->
--- true) so we never suppress a spell we can't prove is invalid.
-- SpellDB loads after this module: resolved on first use.
local spellDBRef
local function GetSpellDB()
    if not spellDBRef then spellDBRef = LibStub("JustAC-SpellDB", true) end
    return spellDBRef
end
-- Asked for every queue spell every build: each spell's mask (false = none) is looked up once.
local typeMaskBySpell = {}
local function SpellTypeMask(spellID)
    local mask = typeMaskBySpell[spellID]
    if mask == nil then
        local db = GetSpellDB()
        if not db then return CC_TYPE_MASK[spellID] or false end
        mask = db.GetCreatureTypeMask and db.GetCreatureTypeMask(spellID) or CC_TYPE_MASK[spellID]
        if type(mask) ~= "number" or mask == 0 then mask = false end
        typeMaskBySpell[spellID] = mask
    end
    return mask
end
function BlizzardAPI.IsSpellTypeValidForTarget(spellID)
    if not spellID then return true end
    local mask = SpellTypeMask(spellID)
    if not mask then return true end
    local tid = BlizzardAPI.GetTargetCreatureTypeID()
    if type(tid) ~= "number" or tid < 1 then return true end
    return bit.band(mask, bit.lshift(1, tid - 1)) ~= 0
end

--- Called when the player successfully casts a real CC (not a pure interrupt). Arms the one
--- check we can still make: if the target was mid-cast, did that cast stop? Only for a CC
--- the SENT handler saw aimed at the target, and only where a continuing cast proves the
--- mechanic failed:
---   * silence - stops magic only, so a physical cast rolling on proves nothing;
---   * self-centered - nothing says the target was inside the radius.
--- Both still learn from the engine's own "Immune", which only fires on an actual hit.
--- A delayed CC (entry field `delayed`) is never an attempt at all: see the SENT handler.
--- Deliberately does NOT clear ccImmuneMechs - knowing this target is immune survives
--- further attempts.
--- `spellID` (optional) is the completed cast: see RestartCCAttemptWindow.
function BlizzardAPI.NotifyCCCastOnTarget(spellID)
    -- A delayed one (a placed totem) is no attempt of its own, and must not arm the check
    -- for an earlier attempt whose window is still open.
    if spellID ~= nil and not IsSecretValue(spellID) then
        local db = GetSpellDB()
        local entry = db and db.GetInterruptAbility and db.GetInterruptAbility(spellID)
        if entry and entry.delayed == true then return end
    end
    RestartCCAttemptWindow(spellID)
    if ccAttemptTime == 0 or (GetTime() - ccAttemptTime) > CC_IMMUNE_SIGNAL_WINDOW then return end
    if ccAttemptMech == 9 or ccAttemptPBAoE then return end
    if ArmCCInterruptCheck then ArmCCInterruptCheck(ccAttemptMech) end
end

--- Called on PLAYER_REGEN_ENABLED to reset per-target CC-failure learning for
--- the next combat session.  Instance-level ccImmuneNPCIDs is NOT cleared here
--- - it persists across pulls until the player changes zone.
function BlizzardAPI.ResetCCFailureLearning()
    wipe(ccImmuneMechs)
    ccAttemptTime = 0
    ccAttemptSpell = nil
    ccImmuneSignal = nil
end

--- Diagnostics only: which signal condemned the current target, or nil.
--- "<source>@mech<N>", the source one of "unit-combat" (engine combat feedback),
--- "ui-error" (cast rejected outright), "cast-continued" (the CC did not stop the
--- cast), "npc-cache" (this zone) or "npc-db" (earlier sessions).
function BlizzardAPI.GetCCImmuneSignal()
    return ccImmuneSignal
end

--- Called on PLAYER_REGEN_ENABLED BEFORE ResetCCFailureLearning to backfill the
--- instance NPC ID cache.  If a CC failure was observed on a target whose NPC ID
--- wasn't known during combat (tab-targeted mid-fight), and the player is still
--- targeting that mob when combat ends, we can now read GUID and persist the
--- immunity for future pulls.
function BlizzardAPI.BackfillCCImmunity()
    if not next(ccImmuneMechs) then return end
    if currentTargetNPCID then
        -- NPC ID was known during combat - MarkTargetCCImmune already persisted it
        return
    end
    -- Combat just ended; GUID is readable again. If the player is still
    -- targeting the mob that resisted CC, extract its NPC ID.
    local guid = UnitGUID and UnitGUID("target")
    if guid and not IsSecretValue(guid) then
        local npcID = ExtractNPCID(guid)
        if npcID then
            for mech, source in pairs(ccImmuneMechs) do
                local key = ImmuneKey(npcID, mech)
                ccImmuneNPCIDs[key] = true
                -- Same evidence rule as the live path: a backfilled sighting still only
                -- reaches disk if the ENGINE announced the immunity. This is the common case
                -- for a mob tab-targeted mid-fight, whose ID could not be read while it
                -- mattered, so skipping it would keep the persistent table nearly empty.
                if CC_ENGINE_ANNOUNCED[source] then NoteConfirmedImmunity(key) end
            end
        end
    end
end

--- Clear the instance-level CC immunity cache.  Called on PLAYER_ENTERING_WORLD
--- (zone changes, loading screens) so stale data from a previous instance or
--- zone doesn't bleed into the next one.
function BlizzardAPI.ResetInstanceCCCache()
    wipe(ccImmuneNPCIDs)
end

--- Secret-safe UnitIsUnit. UnitIsUnit is annotated SecretWhenUnitComparisonRestricted and
--- returns a BOOL, so its result can be a secret boolean - and boolean-testing a secret
--- boolean THROWS ("attempt to perform boolean test on a secret boolean value"), it does not
--- merely return the wrong answer. Per SecretPredicatesDocumentation this only applies on an
--- addon-restricted map (instanced content). There it depends on the tokens, and compound ones
--- (eg. "boss1target") are always secret; elsewhere they can read plain (nameplateNtarget did
--- on Forever, see ScanAttackers).
--- `default` is returned whenever the answer cannot be read, so each caller states its own
--- fail direction explicitly rather than inheriting a silent one.
--- @param default boolean|nil value to return when the comparison is unreadable
--- @return boolean|nil
function BlizzardAPI.SafeUnitIsUnit(unit1, unit2, default)
    if not (unit1 and unit2 and UnitIsUnit) then return default end
    -- Ask the engine first: this predicate exists precisely because these go secret.
    local pred = C_Secrets and C_Secrets.ShouldUnitComparisonBeSecret
    if pred then
        local predOk, isSecret = pcall(pred, unit1, unit2)
        if not predOk or isSecret then return default end
    end
    local ok, result = pcall(UnitIsUnit, unit1, unit2)
    if not ok then return default end
    -- Belt and braces: the predicate may not exist on every client build.
    if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(result) then return default end
    return result and true or false
end

--- Is the current target an actual boss - a world boss, or a mob the encounter
--- engine put on a boss frame? UnitClassification and UnitIsBossMob are
--- NeverSecret (no SecretWhen* flags, re-checked against the 12.1 docs).
--- UnitIsBossMob is what the stock target frame keys its boss border off, and
--- it is the check that actually catches dungeon and raid bosses: most of them
--- classify as plain "elite", and the boss1-5 UnitIsUnit fallback is secret on
--- every addon-restricted map - i.e. every instance - so it reads "not a boss"
--- exactly where bosses live. It stays as a fallback for builds without
--- UnitIsBossMob; an unreadable comparison counts as "not a boss".
--- For CC immunity that fails open (CC stays on offer). For the wasted-cooldown guard
--- (IsFightEnding) it does not: a boss wrongly called trash can have cooldowns sunk
--- during a real execute phase. For these two uses that is far worse than a mob wrongly
--- called a boss, which loses its CC suggestion and the guard.
-- The answer costs up to eight API calls and many queue stages ask it every build, so it is
-- kept until the target changes, combat starts or ends, or an encounter assigns boss frames.
local targetBossMemo
if CreateFrame then
    local bossMemoFrame = CreateFrame("Frame")
    for _, event in ipairs({"PLAYER_TARGET_CHANGED", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
                            "INSTANCE_ENCOUNTER_ENGAGE_UNIT"}) do
        pcall(bossMemoFrame.RegisterEvent, bossMemoFrame, event)
    end
    bossMemoFrame:SetScript("OnEvent", function() targetBossMemo = nil end)
end

function BlizzardAPI.IsTargetBoss()
    if targetBossMemo ~= nil then return targetBossMemo end
    local boss = false
    if UnitClassification("target") == "worldboss" then
        boss = true
    elseif UnitIsBossMob and UnitIsBossMob("target") then
        boss = true
    else
        for i = 1, 5 do
            if BlizzardAPI.SafeUnitIsUnit("target", BOSS_UNITS[i], false) then boss = true; break end
        end
    end
    targetBossMemo = boss
    return boss
end

-- Buff refresh window: re-offer a maintained buff once it could lapse inside the next fight,
-- so it never needs a recast in combat. A fraction of the buff's own duration, capped by how
-- long a fight in this context likely runs. The target says most about the next fight (bosses
-- and elites are targeted before the pull); without one, the group context decides.
local BUFF_REFRESH_FRACTION = 0.30
local FIGHT_SECONDS_SOLO    = 30
local FIGHT_SECONDS_GROUP   = 60
local FIGHT_SECONDS_ELITE   = 60
local FIGHT_SECONDS_BOSS    = 180
local LONG_FIGHT_CLASS = { elite = true, rareelite = true }

--- Likely length of the next fight in seconds, from the target and then the group.
--- Friendly, dead or unreadable targets say nothing; unknown group state reads solo,
--- the narrower window that nags less. Kept for the current moment: one queue build asks
--- per aura, and nothing it reads changes within one GetTime() value.
local fightSecondsAt, fightSeconds
local function ReadLikelyFightSeconds()
    local ok, hostile = pcall(UnitCanAttack, "player", "target")
    if ok and not IsSecretValue(hostile) and hostile == true then
        local deadOk, dead = pcall(UnitIsDead, "target")
        if not (deadOk and not IsSecretValue(dead) and dead == true) then
            if BlizzardAPI.IsTargetBoss() then return FIGHT_SECONDS_BOSS end
            local classOk, class = pcall(UnitClassification, "target")
            if classOk and type(class) == "string" and not IsSecretValue(class)
               and LONG_FIGHT_CLASS[class] then
                return FIGHT_SECONDS_ELITE
            end
        end
    end
    if BlizzardAPI.IsGrouped() == true then return FIGHT_SECONDS_GROUP end
    return FIGHT_SECONDS_SOLO
end
function BlizzardAPI.GetLikelyFightSeconds()
    local now = GetTime()
    if fightSecondsAt ~= now then
        fightSecondsAt, fightSeconds = now, ReadLikelyFightSeconds()
    end
    return fightSeconds
end

--- Seconds left at which a buff of `duration` should be re-applied: 30% of the duration,
--- capped by the likely fight length. Unknown or permanent duration: the cap alone. A share
--- at or under the smallest cap needs no context read.
function BlizzardAPI.GetBuffRefreshWindow(duration)
    if type(duration) ~= "number" or IsSecretValue(duration) or duration <= 0 then
        return BlizzardAPI.GetLikelyFightSeconds()
    end
    local share = duration * BUFF_REFRESH_FRACTION
    if share <= FIGHT_SECONDS_SOLO then return share end
    return math_min(BlizzardAPI.GetLikelyFightSeconds(), share)
end

--- Is the target immune to crowd control? Without `mech`: only the blanket answer (bosses,
--- minions) - "can ANY CC work here". With `mech` (an INTERRUPT_ABILITIES mechanic): also
--- what has been learned about that mechanic on this target or its mob type.
function BlizzardAPI.IsTargetCCImmune(mech)
    -- 1) World bosses and boss-frame mobs are always CC-immune.
    if BlizzardAPI.IsTargetBoss() then return true end

    -- 2) Minions (pets, totems, treants, guardians) are CC-immune.
    --    UnitIsMinion: NeverSecret (no SecretWhenUnitIdentityRestricted,
    --    verified 2026-02-24).
    if UnitIsMinion and UnitIsMinion("target") then return true end

    -- NOTE: UnitLevel == -1 (skull mobs) intentionally NOT checked here.
    -- Many skull-level mobs (open-world rares, M+ elites) are fully CC-able.
    -- Actual bosses are already caught by the boss checks above.
    --
    -- NOTE: Mechanical creature type intentionally NOT checked here.
    -- Mechanicals are immune to creature-type-restricted CCs (Sap, Polymorph,
    -- Hex), but universal stuns (Kidney Shot, Cheap Shot, HoJ, Leg Sweep)
    -- work on them. Our CC lists contain universal stuns.
    if not mech then return false end

    -- 3) Per-target learning: something proved this mechanic does not work here. Set by the
    --    engine's own "Immune" announcements and by the cast-continued check (see
    --    ArmCCInterruptCheck) - no polling, the observation arrives on its own.
    if ccImmuneMechs[mech] then return true end

    -- 4) Instance-level NPC ID cache: if we previously learned that this mob
    --    TYPE shrugs off this mechanic (on a prior pull), suppress it immediately.
    --     Looked up by GUID id when we have one, else by the name-recovered one, so a mob
    --     tab-targeted mid-fight still benefits from what earlier pulls taught us.
    local lookupNPCID = LookupTargetNPCID()
    if not lookupNPCID then return false end
    local key = ImmuneKey(lookupNPCID, mech)
    if ccImmuneNPCIDs[key] then
        ccImmuneSignal = "npc-cache@mech" .. mech
        return true
    end
    -- 4b) And what previous SESSIONS learned, but only where the engine itself announced the
    --     immunity, twice. Inference never reaches this table - see NoteConfirmedImmunity.
    if IsConfirmedImmune(key) then
        ccImmuneSignal = "npc-db@mech" .. mech
        return true
    end
    return false
end

--- Check whether the current target is worth interrupting at all.
--- Returns false for trivial targets (minus mobs, minions) where spending
--- any interrupt/CC cooldown is a waste.  All APIs used here are NeverSecret
--- in 12.0 combat (verified 2026-02-24).
---
--- Only a confirmed attackable target qualifies: a failed or secret UnitCanAttack is false.
function BlizzardAPI.IsTargetInterruptWorthy()
    local ok, canAttack = pcall(UnitCanAttack, "player", "target")
    if not ok then
        geterrorhandler()(canAttack)
        return false
    end
    if IsSecretValue(canAttack) or canAttack ~= true then return false end
    -- "minus" mobs are trivial adds (e.g. Explosive affix, swarm adds).
    -- Not worth a 15-24s kick cooldown.
    if UnitClassification("target") == "minus" then return false end
    -- Minions are pets, totems, treants, guardians.  UnitIsMinion() is
    -- NeverSecret, so it works in combat; UnitCreatureType() can be secret
    -- (see the creature-type notes above).
    if UnitIsMinion and UnitIsMinion("target") then return false end
    return true
end

--------------------------------------------------------------------------------
-- Player & Pet Health
--------------------------------------------------------------------------------

-- UnitHealth is SECRET in 12.0 combat (the player's UnitHealthMax is not) - returns nil then.
function BlizzardAPI.GetPlayerHealthPercent()
    if not UnitExists("player") then return nil end

    local health = UnitHealth("player")
    local maxHealth = UnitHealthMax("player")

    -- 12.0.7 reality (probe-verified 2026-07-05): HasSecretRestrictions() is TRUE
    -- even out of combat in the open world - UnitHealth is secret there while
    -- UnitHealthMax stays readable. Exact reads only work in unrestricted contexts
    -- (rested areas etc.); every alternative channel (UnitHealthPercent,
    -- UnitPercentHealthFromGUID, frame fill-width/value reads) returns secrets
    -- too, so callers MUST handle nil.
    -- Gate unconditionally (like GetPetHealthPercent): on builds without the
    -- HasSecretRestrictions predicate, health can still be secret in combat and
    -- the comparison/arithmetic below would throw.
    if IsSecretValue(health) or IsSecretValue(maxHealth) then
        return nil
    end
    if not maxHealth or maxHealth == 0 then return 100 end
    return (health / maxHealth) * 100
end

-- Pet health IS secret in 12.0 combat (PvE and PvP). Returns nil when secret.
-- Diagnostics only: the pet-heal cue asks IsUnitHealthBelow("pet", pct), which can answer in
-- combat. Pet rez/summon uses GetPetStatus(), which relies on UnitIsDead/UnitExists (not secret).
function BlizzardAPI.GetPetHealthPercent()
    if not UnitExists("pet") then return nil end

    local ok, isDead = pcall(UnitIsDead, "pet")
    if ok then
        if IsSecretValue(isDead) then
            -- Can't determine dead status
        elseif isDead then
            return 0
        end
    end

    local health = UnitHealth("pet")
    local maxHealth = UnitHealthMax("pet")

    if IsSecretValue(health) or IsSecretValue(maxHealth) then
        return nil
    end
    if not maxHealth or maxHealth == 0 then return 100 end
    return (health / maxHealth) * 100
end

-- Returns pet status string: "dead", "missing", "alive", or nil (unknown).
-- UnitExists and UnitIsDead are NOT secret - reliable in combat
-- Pet health IS secret in combat - use IsUnitHealthBelow("pet", pct) for a threshold answer
function BlizzardAPI.GetPetStatus()
    local ok, exists = pcall(UnitExists, "pet")
    if not ok then geterrorhandler()(exists); return nil end
    if IsSecretValue(exists) or exists == nil then return nil end
    if not exists then return "missing" end

    local ok2, isDead = pcall(UnitIsDead, "pet")
    if not ok2 then geterrorhandler()(isDead); return nil end
    if IsSecretValue(isDead) or isDead == nil then return nil end
    if isDead then return "dead" end
    return "alive"
end

-- Auras meaning the player has intentionally chosen a petless playstyle.
-- While any is active, "missing pet" is by design - suppress rez/summon reminders.
local PETLESS_BY_CHOICE_AURAS = {
    155228,  -- Lone Wolf (Marksmanship Hunter running without a pet)
    196099,  -- Demonic Power (Warlock with pet sacrificed for a damage buff)
}
-- Verified against Forever's Spell/SpellEffect data: player sacrifice buffs and
-- Lone Wolf's ability/active no-pet buff, not its engraving or pet penalty.
local FOREVER_PETLESS_BY_CHOICE_AURAS = {
    18789,  -- Burning Shadow
    18790,  -- Fel Stamina
    18791,  -- Touch of Fire
    18792,  -- Fel Energy
    415370, -- Lone Wolf
    1310684, -- Lone Wolf: no-pet damage buff
}
--- True for a confirmed petless buff, false for confirmed absence, nil when unknown.
function BlizzardAPI.IsPetlessByChoice()
    local auras = PETLESS_BY_CHOICE_AURAS
    if BlizzardAPI.IsForever() then auras = FOREVER_PETLESS_BY_CHOICE_AURAS end
    local RedundancyFilter = GetRedundancyFilter()
    local cache = RedundancyFilter and RedundancyFilter.GetAuraCache
        and RedundancyFilter.GetAuraCache()
    for _, auraID in ipairs(auras) do
        if cache and cache.byID and cache.byID[auraID] == true then return true end
    end
    -- A pre-combat snapshot or partial scan can confirm presence, not absence.
    if BlizzardAPI.AreAurasSecret() or not cache or cache.complete ~= true then return nil end
    return false
end

-- Player UNIT_HEALTH event activity: a never-secret "below full health" signal.
-- Out of combat, regen/heal ticks fire UNIT_HEALTH("player") continuously while
-- health is below max and go silent at full - the payload stays secret in 12.0.7
-- restricted contexts, but the event FIRING is itself readable information.
-- Stamped by the UNIT_HEALTH handler in JustAC.lua (real events only, not the
-- synthetic periodic rebuild calls). Read by diagnostics only: even a sustained run
-- says "below full", not "below the top-off threshold", so no offer uses it.
-- IMPORTANT (probe-verified on a druid at full health): in secret-restricted
-- zones the client can't compare health values, so UNIT_HEALTH also fires for
-- NO-CHANGE server snapshots - lingering HoTs and slow passives (Ysera's Gift,
-- ~5s cadence) keep the event stream alive at FULL health forever. "Events are
-- firing" alone therefore means nothing; only a run of CLOSELY-SPACED ticks
-- (out-of-combat regen / eating, ~1s cadence) indicates genuine recovery.
local RUN_BREAK_SECS = 4        -- silence (or a passive's slow drip) ends a run
local SUSTAINED_TICKS = 3       -- ticks needed before "actively recovering"
local MAX_AVG_TICK_GAP = 2.5    -- run must tick at recovery cadence, not drip
local lastPlayerHealthEventAt = -1e9
local runTickCount, runStartedAt = 0, 0
function BlizzardAPI.NotePlayerHealthEvent()
    local now = GetTime()
    if now - lastPlayerHealthEventAt > RUN_BREAK_SECS then
        runTickCount, runStartedAt = 0, now
    end
    runTickCount = runTickCount + 1
    lastPlayerHealthEventAt = now
end
function BlizzardAPI.HasRecentPlayerHealthActivity()
    return (GetTime() - lastPlayerHealthEventAt) < RUN_BREAK_SECS
end
-- Sustained activity: enough ticks, at recovery cadence, still fresh. A 5s
-- passive drip starts a new 1-tick run each time (never sustained); a scratch
-- repairs in 1-2 ticks (never sustained); real regen qualifies in ~3 seconds.
function BlizzardAPI.HasSustainedPlayerHealthActivity()
    if runTickCount < SUSTAINED_TICKS then return false end
    if not BlizzardAPI.HasRecentPlayerHealthActivity() then return false end
    local avgGap = (lastPlayerHealthEventAt - runStartedAt) / (runTickCount - 1)
    return avgGap <= MAX_AVG_TICK_GAP
end

-- Post-combat window: a short OOC grace period right after leaving combat, the "after" half
-- of the post-combat phase (GetCombatPhase). Combat state is never secret, so the window
-- itself is fully reliable. Its length was set to cover the onset of out-of-combat health
-- regen for the top-off reminder, not for how fast combat resources drain; the top-off now
-- asks a health threshold instead (PrecombatEngine) and does not use it.
local POSTCOMBAT_WINDOW_SECS = 10
local combatEndedAt = -1e9
function BlizzardAPI.NotePlayerLeftCombat()
    combatEndedAt = GetTime()
    heldCount, heldAt = 0, -1
    engagedCount, engagedCountAt = 0, -1
    -- Item-use latches are in-combat evidence only. Not every display mode evaluates
    -- items out of combat, so the release cannot be left to CheckDefensiveItemState.
    wipe(itemUsedInCombat)
end
function BlizzardAPI.IsInPostCombatDowntime()
    return (GetTime() - combatEndedAt) <= POSTCOMBAT_WINDOW_SECS
end

-- The fight is ending: the last engaged enemy, not a boss, is CONFIRMED below this health.
-- 20%, matching the queue's execute probe so both share one threshold memo per tick; it is
-- also where a lone trash mob is genuinely a few globals from dead.
BlizzardAPI.FIGHT_ENDING_TARGET_PCT = 20

--- Is the current fight about to end? Asked in combat; the caller owns the combat check.
--- Every clause must be a positive read, so any unknown answers false:
---   * exactly one engaged enemy (0 means it could not be counted, not "one left");
---   * a live attackable target that is not a boss (a dying boss is an execute phase);
---   * a confirmed below-threshold health gate (== true, never just non-false).
--- @param enemyCount number|nil the engaged-enemy count when the caller already has it
--- @param pct number|nil a higher health line for a question that needs the enemy to last
---   longer (damage over time); FIGHT_ENDING_TARGET_PCT when nil
function BlizzardAPI.IsFightEnding(enemyCount, pct)
    if enemyCount == nil then enemyCount = BlizzardAPI.GetEngagedEnemyCount() end
    if enemyCount ~= 1 then return false end
    if not (UnitExists("target") and UnitCanAttack("player", "target")) then return false end
    if BlizzardAPI.IsTargetBoss() then return false end
    return BlizzardAPI.IsUnitHealthBelow("target", pct or BlizzardAPI.FIGHT_ENDING_TARGET_PCT) == true
end

--- The combat phase: "precombat", "combat" or "postcombat". Post-combat straddles the end
--- of combat, so a second value says which half: "ending" (still in combat, the fight is
--- ending) or "after" (out of combat, inside the post-combat window). Phase reads are for
--- recommendation logic; anything touching secure frames uses InCombatLockdown() instead.
--- This counts engaged enemies itself; a hot path that already has the count calls
--- IsFightEnding(count) instead.
--- @return string phase, string|nil half
function BlizzardAPI.GetCombatPhase()
    if UnitAffectingCombat("player") then
        if BlizzardAPI.IsFightEnding() then return "postcombat", "ending" end
        return "combat", nil
    end
    if BlizzardAPI.IsInPostCombatDowntime() then return "postcombat", "after" end
    return "precombat", nil
end

-- Returns (percent, isEstimate). Where health reads plain: the exact percent, false. Where
-- it is secret (in combat, and often out of it: see GetPlayerHealthPercent) the
-- LowHealthFrame binary (~35% line) stands in: 30 when low, 100 otherwise, with
-- isEstimate = true.
function BlizzardAPI.GetPlayerHealthPercentSafe()
    local exactPct = BlizzardAPI.GetPlayerHealthPercent()
    if exactPct then
        return exactPct, false
    end

    -- A flat value per side of the one threshold we actually have. The previous version
    -- interpolated a percentage out of the vignette's ALPHA, which is an animation phase
    -- (see GetLowHealthState) - it returned a number that swung across a 15-point range
    -- about twice a second while the player's health sat still. 30 is not a measurement,
    -- it is "somewhere under the 35% line", which is the entire content of the signal;
    -- callers that need better must use the threshold gate or an exact percent, and the
    -- `estimated` flag is how they tell. DefensiveEngine already refuses this branch
    -- outright (it gates on `estimated == false`).
    return BlizzardAPI.GetLowHealthState() and 30 or 100, true
end

--------------------------------------------------------------------------------
-- Shapeshift form wrappers (pcall-safe; used by FormCache)
--------------------------------------------------------------------------------

--- Returns the number of shapeshift forms available, or 0 on error.
function BlizzardAPI.GetNumShapeshiftForms()
    local ok, result = pcall(GetNumShapeshiftForms)
    return ok and result or 0
end

--- Returns icon, active, castable, spellID for the given shapeshift form index.
--- Returns nil, nil, nil, nil on error.
function BlizzardAPI.GetShapeshiftFormInfo(index)
    local ok, icon, active, castable, spellID = pcall(GetShapeshiftFormInfo, index)
    if ok then
        return icon, active, castable, spellID
    end
    return nil, nil, nil, nil
end

--------------------------------------------------------------------------------
-- Target cast interruptibility tracking (event-driven, NeverSecret)
--------------------------------------------------------------------------------
-- Three sources, combined for maximum compatibility with third-party cast-bar /
-- nameplate / unit-frame addons that may hide or replace the Blizzard cast bars:
--
--  1. UNIT_SPELLCAST_INTERRUPTIBLE / UNIT_SPELLCAST_NOT_INTERRUPTIBLE events
--     fire for mid-cast transitions (e.g. boss becoming immune). Event name
--     IS the data - real (non-secret) boolean.
--
--  2. UnitCastingInfo() / UnitChannelInfo() notInterruptible field, read
--     immediately in the UNIT_SPELLCAST_START handler. This catches casts
--     that START as non-interruptible (grey bar), which do NOT fire the
--     transition events. In combat the field may be secret (fail-open then).
--
--  3. Cast bar visual inspection in CastInterruptTracker when the above are
--     inconclusive. In combat its working check is the bar's hidden spell icon;
--     BorderShield reads secret.
--
-- Reset on: PLAYER_TARGET_CHANGED, UNIT_SPELLCAST_STOP, CHANNEL_STOP,
--           UNIT_SPELLCAST_FAILED, UNIT_SPELLCAST_INTERRUPTED
--------------------------------------------------------------------------------
local targetCastInterruptible = true   -- fail-open default
local targetCastInterruptKnown = false -- true once event provides definitive state
local targetCastActive = false         -- true when a cast/channel is in progress
local targetHasCast = false            -- observed on the current target since selection
-- Bumped whenever the cast being tracked becomes a DIFFERENT cast (new cast, new target).
-- Lets a delayed check tell "the cast I was watching is still running" from "a cast is
-- running", which are the same boolean and opposite conclusions.
local targetCastSerial = 0

-- A CC aimed at a target that is MID-CAST is being used as an interrupt, so the question is
-- not whether the mob got crowd-controlled - it is whether the cast stopped. If the same cast
-- is still going once the CC has had time to land, CC does not interrupt this target, and
-- that is the one thing we can still observe: no combat log, and no UnitIsCrowdControlled to
-- ask. Silence teaches nothing, so this is the signal that makes learning happen at all in
-- the ordinary case - the engine only announces "Immune" for outright rejections.
local CC_INTERRUPT_CHECK_DELAY = 0.6   -- seconds: cast travel + aura application, then look
ArmCCInterruptCheck = function(mech)
    if not targetCastActive then return end
    local watched = targetCastSerial
    C_Timer.After(CC_INTERRUPT_CHECK_DELAY, function()
        if targetCastActive and targetCastSerial == watched then
            MarkTargetCCImmune("cast-continued", mech)
        end
    end)
end

local UnitCastingInfo  = UnitCastingInfo  ---@diagnostic disable-line: undefined-global
local UnitChannelInfo  = UnitChannelInfo  ---@diagnostic disable-line: undefined-global
local castEventFrame = nil

-- Resolve a notInterruptible flag. In 12.0 combat this is UNRESOLVABLE here: each signal below
-- is a secret value or silent. The one readable signal is the hidden icon on an untainted
-- Blizzard cast bar, read in CastInterruptTracker. Verified via /jac inspect castdiag (12.0.7):
--   • UnitCastingInfo notInterruptible / cast barType - secret (IsInterruptable() errors
--     when compared under our taint, on Blizzard's own frames too)
--   • the cast spellID from UNIT_SPELLCAST_START - secret (so no spell-keyed lookup)
--   • CastingBar BorderShield:IsShown() - returns a secret boolean (display state sealed too)
--   • UNIT_SPELLCAST_INTERRUPTIBLE / NOT_INTERRUPTIBLE - fire only on mid-cast transitions,
--     not at cast start, so they don't establish the initial state
-- This is the secret-value system, not a UI-addon issue. For a secret value we return nil
-- and the caller fails open (assume interruptible). A plain boolean (out of combat / pre-12.0)
-- is returned as-is. The transition events above are still consumed where they do fire.
local function ResolveSecretBool(val)
    if val == nil then return nil end
    if not IsSecretValue(val) then return val end
    return nil  -- secret in combat: unresolvable, caller fails open
end

--- Probe the current target for an in-progress cast/channel and resolve its
--- notInterruptible flag.  Called on PLAYER_TARGET_CHANGED (to catch casts
--- already in progress that won't fire SPELLCAST_START for us).
local function ProbeTargetCast()
    local castName, notInt
    castName, _, _, _, _, _, _, notInt = UnitCastingInfo("target")
    if not (IsSecretValue(castName) or castName) then
        castName, _, _, _, _, _, notInt = UnitChannelInfo("target")
        if not (IsSecretValue(castName) or castName) then
            return  -- No cast or channel on target
        end
    end
    targetCastActive = true
    targetHasCast = true
    targetCastSerial = targetCastSerial + 1   -- a probed cast is a different cast
    local resolved = ResolveSecretBool(notInt)
    if resolved ~= nil then
        targetCastInterruptible = not resolved
        targetCastInterruptKnown = true
    else
        -- Unresolvable: fail-open, let downstream cascade handle it
        targetCastInterruptible = true
        targetCastInterruptKnown = false
    end
end

--- The curated CC entry for a spell we suggest, or nil. Pure interrupts are excluded: they
--- impose a lockout rather than a CC, so their own immunity replies would condemn targets
--- that a real CC would land on just fine. CC we never suggest is excluded too: a bounced
--- Sap says nothing about whether a stun lands, and learning is keyed by mechanic.
local function SuggestedCCEntry(spellID)
    if not spellID then return nil end
    local db = GetSpellDB()
    local e = db and db.GetInterruptAbility and db.GetInterruptAbility(spellID)
    return e and e.kind == "cc" and e.mech and e or nil
end

--- Could another unit have received this CC instead of the target? The SENT target name
--- answers that exactly, but it is ConditionalSecret and reads secret in combat (seen
--- 2026-10-05), so in combat we ask instead whether a focus/mouseover macro had anywhere
--- else to send it: a hostile focus or mouseover that is not provably the target.
--- "Provably the target", combat-safe: UnitIsUnit where it is readable (open world); else
--- NAMEPLATE IDENTITY - both tokens resolve to one nameplate frame, and comparing two
--- frame tables is plain Lua with nothing secret in it. No nameplate to compare is
--- "not provable", which blocks learning: an unprovable attempt teaches nothing.
--- ponytail: a hostile hover over a different mob blocks learning even when the cast
--- really went to the target - the price of never learning from someone else's CC.
local GetNamePlateForUnit = C_NamePlate and C_NamePlate.GetNamePlateForUnit
local function IsOtherHostile(unit)
    if not (UnitExists(unit) and UnitCanAttack("player", unit)) then return false end
    local same = BlizzardAPI.SafeUnitIsUnit(unit, "target", nil)
    if same ~= nil then return not same end
    local np = GetNamePlateForUnit and GetNamePlateForUnit(unit, false)
    return not (np and np == GetNamePlateForUnit("target", false))
end

local function CCMayHaveGoneElsewhere(sentName)
    -- Secret check FIRST: comparing a secret string (== "") throws under our taint.
    if not IsSecretValue(sentName) and sentName and sentName ~= "" then
        local tname = UnitName and UnitName("target")
        if not IsSecretValue(tname) and tname and sentName ~= tname then return true end
    end
    return IsOtherHostile("mouseover") or IsOtherHostile("focus")
end

local function CCAttemptIsRecent()
    return ccAttemptTime > 0 and (GetTime() - ccAttemptTime) <= CC_IMMUNE_SIGNAL_WINDOW
end

-- Locale-safe by construction: the message and the string we match it against both
-- come from the running client, so no English text is hardcoded.
local immuneErrorText = nil
local function IsImmuneErrorText(msg)
    if not msg or msg == "" then return false end
    if not immuneErrorText then
        immuneErrorText = {}
        local a, b = _G.SPELL_FAILED_IMMUNE, _G.IMMUNE
        if a then immuneErrorText[a] = true end
        if b then immuneErrorText[b] = true end
    end
    return immuneErrorText[msg] == true
end

local function InitTargetCastTracking()
    if castEventFrame then return end
    castEventFrame = CreateFrame("Frame")

    -- Unit events filtered to "target" only - zero overhead for player/party casts
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_START", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_START", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_STOP", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_CHANNEL_STOP", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTIBLE", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_NOT_INTERRUPTIBLE", "target")
    -- Empowered casts (Evoker Fire Breath style) fire EMPOWER_*, not START/
    -- CHANNEL_START; without these the event layer never engages for them.
    -- Empowers surface through UnitChannelInfo, so route with the channel branch.
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_EMPOWER_START", "target")
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_EMPOWER_STOP", "target")
    -- PLAYER_TARGET_CHANGED is a global event (not unit-filterable)
    castEventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")

    -- Direct CC-immunity signals.  UNIT_COMBAT carries no SecretPayloads annotation in
    -- 12.0, so its feedback string is plain and branchable - this is the same signal that
    -- paints the "Immune" text over the mob, i.e. the engine stating the spell did nothing.
    castEventFrame:RegisterUnitEvent("UNIT_COMBAT", "target")
    -- The other half: some targets reject the cast outright rather than resolving it, and
    -- that path reports through the red error line instead of combat feedback.
    castEventFrame:RegisterEvent("UI_ERROR_MESSAGE")
    -- Arms the window both signals are trusted in.  SENT rather than SUCCEEDED because a
    -- rejected cast never succeeds - which is exactly the case we're here to catch.
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_SENT", "player")
    -- A cast-time CC resolves at cast end: its completion restarts the window.
    castEventFrame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")

    castEventFrame:SetScript("OnEvent", function(_, event, _, arg2, arg3, arg4)
        if event == "UNIT_SPELLCAST_INTERRUPTIBLE" then
            -- Event name IS the data (the event itself carries it) - never secret
            targetCastInterruptible = true
            targetCastInterruptKnown = true
        elseif event == "UNIT_SPELLCAST_NOT_INTERRUPTIBLE" then
            targetCastInterruptible = false
            targetCastInterruptKnown = true
        elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START"
            or event == "UNIT_SPELLCAST_EMPOWER_START" then
            -- New cast started. INTERRUPTIBLE/NOT_INTERRUPTIBLE events only
            -- fire for mid-cast transitions, NOT for initially non-interruptible
            -- casts. Read notInterruptible from the API immediately; a secret reads as
            -- unknown (fail-open; addon-agnostic: no cast bar frame needed).
            targetCastActive = true
            targetHasCast = true
            -- Only cast STARTS bump the serial. An end sets targetCastActive false, which
            -- the delayed check already treats as "not still casting"; the serial exists
            -- solely so a REPLACEMENT cast can't be mistaken for the one we were watching.
            targetCastSerial = targetCastSerial + 1
            local notInt
            if event == "UNIT_SPELLCAST_START" then
                _, _, _, _, _, _, _, notInt = UnitCastingInfo("target")
            else
                _, _, _, _, _, _, notInt = UnitChannelInfo("target")
            end
            local resolved = ResolveSecretBool(notInt)
            if resolved ~= nil then
                targetCastInterruptible = not resolved
                targetCastInterruptKnown = true
            else
                -- Unresolvable: fail-open, let downstream cascade handle it
                targetCastInterruptible = true
                targetCastInterruptKnown = false
            end
        elseif event == "UNIT_SPELLCAST_STOP"
            or event == "UNIT_SPELLCAST_CHANNEL_STOP"
            or event == "UNIT_SPELLCAST_EMPOWER_STOP"
            or event == "UNIT_SPELLCAST_FAILED"
            or event == "UNIT_SPELLCAST_INTERRUPTED" then
            -- Cast ended - reset state
            targetCastActive = false
            targetCastInterruptKnown = false
            targetCastInterruptible = true
        elseif event == "PLAYER_TARGET_CHANGED" then
            -- New target - probe for an existing cast on the new target so we
            -- detect mid-cast interruptibility without depending on a visible
            -- cast bar frame (addon-agnostic).
            targetCastActive = false
            targetHasCast = false
            targetCastInterruptKnown = false
            targetCastInterruptible = true
            ProbeTargetCast()
        elseif event == "UNIT_SPELLCAST_SENT" then
            -- arg4 = spellID, plain for our own casts (the event is
            -- SecretWhenUnitSpellCastRestricted, which exempts the player).
            -- arg2 = the cast's target name: a CC sent at a focus/mouseover must not teach
            -- us anything about the target.
            local e = not IsSecretValue(arg4) and SuggestedCCEntry(arg4)
            -- A delayed CC (entry field `delayed`: a placed totem) goes off after the window
            -- and after the cast-continued check, wherever it was dropped. It opens no
            -- attempt: an "Immune" or a continuing cast meanwhile says nothing about it.
            if e and e.delayed == true then e = nil end
            -- A self-centered CC has no destination to get wrong.
            if e and (e.reach == "pbaoe" or not CCMayHaveGoneElsewhere(arg2)) then
                ccAttemptTime  = GetTime()
                ccAttemptMech  = e.mech
                ccAttemptSpell = arg4
                ccAttemptPBAoE = e.reach == "pbaoe"
            elseif e and ccAttemptSpell == arg4 then
                -- The same spell sent somewhere else: its completion is not the attempt's.
                ccAttemptSpell = nil
            end
        elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
            -- arg3 = spellID (this event has no target-name argument).
            RestartCCAttemptWindow(arg3)
        elseif event == "UNIT_COMBAT" then
            -- arg2 = the feedback string behind the floating "Immune" over the mob.
            if arg2 == "IMMUNE" and CCAttemptIsRecent() then
                MarkTargetCCImmune("unit-combat", ccAttemptMech)
            end
        elseif event == "UI_ERROR_MESSAGE" then
            -- arg2 = the error text. Gated on a recent CC attempt so an immunity raised
            -- against something else (a damage spell into a shield) doesn't cost the
            -- target its CC suggestions.
            if CCAttemptIsRecent() and IsImmuneErrorText(arg2) then
                MarkTargetCCImmune("ui-error", ccAttemptMech)
            end
        end
    end)
end

--- Returns (isCasting, isInterruptible, isKnown)
---  isCasting:       true if a cast/channel event is active on the target
---  isInterruptible: what the last INTERRUPTIBLE/NOT_INTERRUPTIBLE event or a plain
---                   notInterruptible read said (true, fail-open, when unknown)
---  isKnown:         true if one of those two settled it (false = no cast, or the
---                   read was secret and no such event has fired since)
function BlizzardAPI.GetTargetCastInterruptState()
    return targetCastActive, targetCastInterruptible, targetCastInterruptKnown
end

--- Positive evidence only; false does not mean the target cannot cast.
function BlizzardAPI.HasTargetCastSinceSelected()
    return targetHasCast
end

--------------------------------------------------------------------------------
-- Secret-aware display sinks (12.0)
--------------------------------------------------------------------------------
-- These FORWARD a possibly-secret value into a Blizzard widget method that consumes it
-- for display without revealing it to us (the method is marked SecretArguments =
-- "AllowedWhenTainted"). We never read or branch on the value - the engine renders it.
-- For a secret boolean we use SetAlphaFromBoolean / SetVertexColorFromBoolean. That is how the
-- addon can reflect one visually (interruptibility, range, usability) without resolving it.
-- Secret numbers and text have others (SetAlpha, SetText, StatusBar SetValue); a duration goes
-- through SetCooldownFromDurationObject, whose object is not itself a secret argument.

--- Drive region:SetAlphaFromBoolean from a (possibly secret) boolean, safely.
---   secret bool → forwarded to the sink (pcall-guarded; falls back to nilAlpha on error)
---   plain bool  → forwarded to the sink
---   nil         → region:SetAlpha(nilAlpha)
--- @param trueAlpha number   alpha when the boolean is true
--- @param falseAlpha number  alpha when the boolean is false
--- @param nilAlpha number|nil alpha when value is nil/unavailable (default falseAlpha)
function BlizzardAPI.SetAlphaFromSecretBool(region, value, trueAlpha, falseAlpha, nilAlpha)
    nilAlpha = nilAlpha or falseAlpha or 1
    if not (region and region.SetAlphaFromBoolean) then
        if region and region.SetAlpha then region:SetAlpha(nilAlpha) end
        return
    end
    if IsSecretValue(value) then
        if not pcall(region.SetAlphaFromBoolean, region, value, trueAlpha, falseAlpha) then
            region:SetAlpha(nilAlpha)
        end
    elseif value == nil then
        region:SetAlpha(nilAlpha)
    else
        region:SetAlphaFromBoolean(value, trueAlpha, falseAlpha)
    end
end

--- Drive an interrupt icon's alpha from the target cast's secret notInterruptible:
--- non-interruptible (or no active cast) → alpha 0; interruptible → shownAlpha. Works
--- regardless of cast-bar / nameplate / unit-frame addons - no cast-bar dependency, never
--- reads the secret. See the INTERRUPT DETECTION notes in CastInterruptTracker for why this is the
--- only robust path. Caller should apply this only to a KICK suggestion (a CC is the correct
--- call on a non-interruptible cast and must stay visible).
function BlizzardAPI.ApplyInterruptIconAlpha(icon, shownAlpha)
    local notInt = select(8, UnitCastingInfo("target"))
    if not IsSecretValue(notInt) and notInt == nil then
        notInt = select(7, UnitChannelInfo("target"))  -- channels: notInterruptible is 7th
    end
    -- true (can't interrupt) → 0 ; false (interruptible) → shownAlpha ; nil (no cast) → 0
    BlizzardAPI.SetAlphaFromSecretBool(icon, notInt, 0, shownAlpha, 0)
end

--------------------------------------------------------------------------------
-- Discrete class resources (combo points, holy power, chi, shards, runes, ...)
--------------------------------------------------------------------------------
-- Two readers. A direct UnitPower read comes first where the power type is flagged NeverSecret
-- (DIRECT_POWER below). The point-widget reader described here is the fallback, and the only
-- route for Death Knight runes. Blizzard's own resource bar branches on the count in PRIVILEGED
-- code - e.g. `point:SetActive(i <= comboPoints)` (DruidComboPointBar.lua) - and leaves the
-- answer behind as ordinary frame state (`point.isActive`), which read back plain in combat
-- (3 combo points -> 3 actives). The capture's `power.classPoints` canary re-reads the count
-- through whichever reader answers.
--
-- SAFETY - why an unregistered bar is never read: ClassResourceBarMixin:Setup UNREGISTERS
-- UNIT_POWER_FREQUENT / UNIT_MAXPOWER / UNIT_POWER_POINT_CHARGE when it takes the bar down, so
-- that bar's isActive is FROZEN at its last value (combo points persist out of cat form while
-- the bar is gone - a stale read would be confidently wrong). Only a bar still registered for
-- its event is trusted, shown or not (BarIsLive); everything else returns nil = UNKNOWN so
-- callers fall back to delegation rather than act on stale data. `isActive` is a
-- Blizzard-internal field, not an API, so every read is guarded and any secret or missing value
-- collapses the whole read to nil.
-- One def per class, expanded below into one RESOURCE_BARS entry per frame name.
-- `frames` are probed in order:
--   1. The 12.x Personal Resource Display builds its OWN class frame from the standard class
--      template, unnamed - FrameUtil.CreateFrame(nil, ...) (Blizzard_PersonalResourceDisplay.lua
--      SetupClassBar). It is a THIRD source, independent of both the player-frame bars and the
--      older nameplate bars, and it stays live whenever the PRD is enabled - including when an
--      addon replaces the player unit frame and hides Blizzard's own bars. Listed first for that
--      reason; same per-class shapes, so the class filter picks the right one.
--   2. The player-frame bar.
--   3. The older nameplate bar - a SEPARATE global reusing the same mixin (and therefore the
--      same shape) as the player-frame bar. It matters because an addon that replaces the
--      player unit frame hides Blizzard's bars, which stops them updating - with the PRD
--      enabled these keep running, so a player on a replacement unit-frame addon still gets a
--      resource read. Whichever bar is LIVE first wins; all carry identical data when up.
local RESOURCE_BAR_DEFS = {
    { class = "DRUID", res = "combo_points", event = "UNIT_POWER_FREQUENT",   -- isActive (boolean)
      frames = { "PersonalResourceDisplayFrame.classFrame", "DruidComboPointBarFrame", "ClassNameplateBarFeralDruidFrame" } },
    { class = "ROGUE", res = "combo_points", event = "UNIT_POWER_FREQUENT",   -- isFull   (boolean)
      frames = { "PersonalResourceDisplayFrame.classFrame", "RogueComboPointBarFrame", "ClassNameplateBarRogueFrame" } },
    { class = "MONK", res = "chi", event = "UNIT_POWER_FREQUENT",             -- active   (boolean)
      frames = { "PersonalResourceDisplayFrame.classFrame", "MonkHarmonyBarFrame", "ClassNameplateBarWindwalkerMonkFrame" } },
    { class = "WARLOCK", res = "soul_shard", event = "UNIT_POWER_FREQUENT",   -- fillAmount (0..1 fractional)
      frames = { "PersonalResourceDisplayFrame.classFrame", "WarlockPowerFrame", "ClassNameplateBarWarlockFrame" } },
    { class = "MAGE", res = "arcane_charges", event = "UNIT_POWER_FREQUENT",
      frames = { "PersonalResourceDisplayFrame.classFrame", "MageArcaneChargesFrame", "ClassNameplateBarMageFrame" } },
    { class = "EVOKER", res = "essence", event = "UNIT_POWER_FREQUENT",
      frames = { "PersonalResourceDisplayFrame.classFrame", "EssencePlayerFrame", "ClassNameplateBarDracthyrFrame" } },
    -- Paladin: runes hang off the bar as rune1..runeN. PaladinPowerBar.VisualState =
    -- 1 Inactive / 2 Active / 3 SpellReady -> filled when > 1.
    { class = "PALADIN", res = "holy_power", event = "UNIT_POWER_FREQUENT", indexed = "rune",
      state = "visualState", min = 1, max = 3, isFilled = function(v) return v > 1 end,
      frames = { "PersonalResourceDisplayFrame.classFrame", "PaladinPowerBarFrame", "ClassNameplateBarPaladinFrame" } },
    -- Death Knight: runes live in bar.Runes. RuneButtonMixin.VisualState =
    -- 1 Empty / 2 OnCooldown / 3 CooldownEnding / 4 Ready -> AVAILABLE ONLY at 4. Note this is a
    -- different enum to Paladin's under the same field name, hence per-bar semantics.
    { class = "DEATHKNIGHT", res = "rune", event = "RUNE_POWER_UPDATE", array = "Runes",
      state = "visualState", min = 1, max = 4, isFilled = function(v) return v == 4 end,
      frames = { "PersonalResourceDisplayFrame.classFrame", "RuneFrame", "DeathKnightResourceOverlayFrame" } },
}

--- Resolve a frame by global name, or by a dotted path off a global ("A.b.c").
--- The Personal Resource Display's class bar has NO global: SetupClassBar creates it with
--- FrameUtil.CreateFrame(nil, ...) - a nil name arg - so it is only ever reachable as
--- PersonalResourceDisplayFrame.classFrame. The old entry named a global "prdClassFrame"
--- that has never existed (zero occurrences in the entire UI source), so the PRD source -
--- listed FIRST precisely because it survives a replacement unit-frame addon - silently
--- never resolved and every class fell through to the player-frame bar. Fail-safe, and
--- therefore invisible: exactly the frame-path class of bug that hid the nameplate cast bar.
local function ResolveFrame(path)
    if type(path) ~= "string" then return nil end
    local obj
    for part in path:gmatch("[^.]+") do
        obj = (obj == nil) and _G[part] or obj[part]
        if obj == nil then return nil end
    end
    return obj
end

local RESOURCE_BARS = {}
for _, def in ipairs(RESOURCE_BAR_DEFS) do
    for _, frameName in ipairs(def.frames) do
        local entry = { frame = frameName }
        for k, v in pairs(def) do
            if k ~= "frames" then entry[k] = v end
        end
        RESOURCE_BARS[#RESOURCE_BARS + 1] = entry
    end
end

-- Each class's point widget stores its state under a DIFFERENT name and in one of two shapes:
--   BOOLEAN "filled" flag - Druid `isActive` (DruidComboPointMixin:SetActive), Monk `active`
--     (MonkLightEnergyMixin:SetActive), Rogue `isFull` (RogueComboPointMixin:Update).
--   NUMERIC 0..1 fill     - Warlock `fillAmount` (WarlockShardMixin:Update). Destruction shards
--     fill fractionally, so summing these reproduces SimC's fractional `soul_shard` exactly.
-- Paladin and DK are a THIRD shape (rune1..runeN with a visualState enum, not
-- classResourceButtonTable); Mage/Evoker read through DIRECT_POWER. Anything unmapped
-- reads as unknown and fails open.
local POINT_ACTIVE_FIELDS = { "isActive", "active", "isFull" }   -- boolean: filled or not
local POINT_FILL_FIELDS   = { "fillAmount" }                     -- number 0..1: fractional fill

-- Point-array discovery: most bars use `classResourceButtonTable`; Paladin hangs runes off the
-- bar as rune1..runeN (`indexed`), DK keeps them in a named sub-table (`array` = "Runes").
local function BarPoints(bar, def)
    local pts = bar.classResourceButtonTable
    if type(pts) == "table" and #pts > 0 then return pts end
    if def.array then
        pts = bar[def.array]
        if type(pts) == "table" and #pts > 0 then return pts end
    end
    if def.indexed then
        local out = {}
        for i = 1, 10 do
            local p = bar[def.indexed .. i]
            if not p then break end
            out[i] = p
        end
        if #out > 0 then return out end
    end
    return nil
end

-- Is this bar still being UPDATED? Gate on event registration, not visibility.
-- ClassResourceBarMixin registers/unregisters UNIT_POWER_FREQUENT (DK: RUNE_POWER_UPDATE) exactly
-- in step with whether it refreshes, so registration answers the real question directly. Crucially
-- a bar can be HIDDEN YET LIVE: with the Personal Resource Display on, the nameplate bar reads the
-- correct value while IsShown() is false, and gating on visibility would discard it. Conversely an
-- unregistered bar is the frozen one - confirmed on a Paladin at 2 Holy Power, where the
-- unregistered player-frame bar still read 0 while the registered nameplate bar read 2.
-- Falls back to IsShown() only if the API is unavailable.
local function BarIsLive(bar, def)
    if def.event and bar.IsEventRegistered then
        return bar:IsEventRegistered(def.event) and true or false
    end
    return (bar.IsShown and bar:IsShown()) and true or false
end

--- Read one point: 1 / 0 / fractional, or nil when its shape isn't understood.
--- Enum semantics live on the BAR (def.state/def.isFilled), never on the field name: Paladin and
--- DK BOTH store `visualState`, but Paladin is 1=Inactive/2=Active/3=SpellReady (filled when >1)
--- while DK is 1=Empty/2=OnCooldown/3=CooldownEnding/4=Ready (available ONLY at 4). A shared
--- field-name rule would silently count cooling DK runes as available.
local function ReadPoint(p, def)
    if not p then return nil end
    for k = 1, #POINT_ACTIVE_FIELDS do
        local v = p[POINT_ACTIVE_FIELDS[k]]
        if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(v) then return nil, true end
        if type(v) == "boolean" then return v and 1 or 0 end
    end
    for k = 1, #POINT_FILL_FIELDS do
        local v = p[POINT_FILL_FIELDS[k]]
        if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(v) then return nil, true end
        -- Saturate() bounds these to 0..1; outside that is a shape we don't understand.
        if type(v) == "number" and v >= 0 and v <= 1 then return v end
    end
    if def.state and def.isFilled then
        local v = p[def.state]
        if BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(v) then return nil, true end
        if type(v) == "number" and v % 1 == 0 and v >= def.min and v <= def.max then
            return def.isFilled(v) and 1 or 0
        end
    end
    return nil
end

-- FAST PATH (validated in combat 2026-07-24, build 68887): the discrete power types are
-- flagged NeverSecret at the data level, so a direct UnitPower read stays plain even with
-- combat restrictions latched (measured on Feral: 3 CP at +4s, 5 CP at +10s, while
-- GetSpellCastCount read SECRET in the same snapshots). Gated per-type at RUNTIME via
-- GetPowerTypeSecrecy - if Blizzard ever unflags a type this falls back to the point-widget
-- reader below instead of reading a secret. Avoids the widget path's frozen-hidden-bar
-- hazard and its per-class field/enum mapping entirely.
-- DEATHKNIGHT deliberately absent: UnitPower read a constant 6 in combat (2026-07-24), total
-- runes rather than ready ones, and a wrong-but-plain number would mislead gates; runes keep
-- the widget reader (/jac inspect secrecy frames, a Research probe, prints the raw read).
local DIRECT_POWER = {
    DRUID       = { pt = 4,  res = "combo_points" },
    ROGUE       = { pt = 4,  res = "combo_points" },
    WARLOCK     = { pt = 7,  res = "soul_shard", fractional = true },
    PALADIN     = { pt = 9,  res = "holy_power" },
    MONK        = { pt = 12, res = "chi" },
    MAGE        = { pt = 16, res = "arcane_charges" },
    EVOKER      = { pt = 19, res = "essence" },
}

local function DirectPowerRead(playerClass)
    local def = DIRECT_POWER[playerClass]
    if not def then return nil end
    if not (C_Secrets and C_Secrets.GetPowerTypeSecrecy) then return nil end
    local okS, lv = pcall(C_Secrets.GetPowerTypeSecrecy, def.pt)
    if not okS or lv ~= 0 then return nil end   -- 0 = Enum.SecrecyLevel.NeverSecret
    -- unmodified=true for fractional types: Destruction shards come back in tenths,
    -- preserving SimC's fractional soul_shard exactly as the widget fillAmount sum did.
    local okC, cur = pcall(UnitPower, "player", def.pt, def.fractional or nil)
    local okM, max = pcall(UnitPowerMax, "player", def.pt)
    if not (okC and okM) then return nil end
    if BlizzardAPI.IsSecretValue and (BlizzardAPI.IsSecretValue(cur) or BlizzardAPI.IsSecretValue(max)) then
        return nil   -- flag said plain but the read didn't: trust the read, fall back
    end
    if type(cur) ~= "number" or type(max) ~= "number" or max <= 0 then return nil end
    if def.fractional then cur = cur / 10 end
    return cur, max, def.res
end

--- Current discrete class-resource count, or nil when it can't be trusted.
--- Direct UnitPower first (NeverSecret-gated); the point-widget reader below is the fallback.
--- EVERY point must read: a partially-understood bar is not counted. That is the fallback for an
--- unmapped class and for any future Blizzard rename - "unknown" beats a confident zero, which
--- would otherwise report 0 resource and permanently sink every `>=`-gated spender. Callers treat
--- nil as unknown and fail open.
--- @return number|nil count, number|nil max, string|nil resource (SimC resource token)
local function GetClassResourcePointsRaw()
    local _, playerClass = UnitClass("player")
    local cur, max, res = DirectPowerRead(playerClass)
    if cur ~= nil then return cur, max, res end
    for i = 1, #RESOURCE_BARS do
        local def = RESOURCE_BARS[i]
        -- Only this character's bar: another class's global exists but is never initialised, so
        -- skipping it avoids both the wasted scan and any chance of reading a foreign resource.
        local bar = (def.class == playerClass) and ResolveFrame(def.frame) or nil
        if bar and BarIsLive(bar, def) then
            local pts = BarPoints(bar, def)
            if pts then
                local count, readable = 0, 0
                for j = 1, #pts do
                    local add, secret = ReadPoint(pts[j], def)
                    if secret then return nil end   -- secret anywhere: trust none of it
                    if add ~= nil then
                        readable = readable + 1
                        count = count + add
                    end
                end
                if readable == #pts then
                    return count, #pts, def.res
                end
            end
        end
    end
    return nil
end

-- pcall shell: the raw read walks Blizzard frame internals, and a patch that
-- reshapes them mid-combat must degrade to "unknown" (nil - every caller fails
-- open), never throw through the 30Hz queue build. This is the same contract
-- the doc comment above already promises; the shell makes it hold under a
-- hostile shape change, not just a clean rename.
function BlizzardAPI.GetClassResourcePoints()
    local ok, cur, max, res = pcall(GetClassResourcePointsRaw)
    if not ok then return nil end
    return cur, max, res
end

-- Auto-initialize at load time (cheap: one hidden frame and its event registrations).
InitTargetCastTracking()
