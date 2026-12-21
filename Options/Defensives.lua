-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/Defensives - Defensive queue settings tab + spell list management
local Defensives = LibStub:NewLibrary("JustAC-OptionsDefensives", 5)
if not Defensives then return end

local SpellSearch = LibStub("JustAC-OptionsSpellSearch", true)
local SpellLists = LibStub("JustAC-OptionsSpellLists")
local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
local W = LibStub("JustAC-OptionsWidgets")

-- Defensive-behaviour options are dead when neither surface would show a defensive icon.
-- Resolved per call, not at load: Options/Core.lua loads after this file.
local function defensivesUnreachable(addon)
    return LibStub("JustAC-Options", true).AreDefensivesUnreachable(addon)
end

-- The Main Queue's defensive icons can be on screen (Preparation lives on these alone).
local function mainDefensivesCanShow(addon)
    return LibStub("JustAC-Options", true).MainDefensivesCanShow(addon)
end

-- Grey every control under node while pred() holds, keeping each control's own gate.
-- A disabled tab cannot be opened, so the tab stays selectable to show its note (skip).
local function GreyAllWhen(node, pred, skip)
    for key, child in pairs(node.args or {}) do
        if key ~= skip and type(child) == "table" then
            local own = child.disabled
            child.disabled = function(...)
                if pred() then return true end
                if type(own) == "function" then return own(...) end
                return own
            end
            GreyAllWhen(child, pred, skip)
        end
    end
end

-- Pre-combat buff options -------------------------------------------------------------
-- categories[cat]: false = off, a stat string = preference, nil = auto (optimal/recency),
-- true = on (xp, recovery). healthRecovery also takes a spell ID or "items".
local PB_STAT_ORDER = { "off", "auto", "haste", "crit", "mastery", "versatility" }

local function pbCategories(addon)
    local pb = addon.db.profile.precombatBuffs
    pb.categories = pb.categories or {}
    return pb.categories
end

-- Apply an options change immediately: drop the buff cache, then rebuild the queues.
local function pbApply(addon)
    local PE = LibStub("JustAC-PrecombatEngine", true)
    if PE and PE.ClearCache then PE.ClearCache() end
    addon:ForceUpdateAll()
end

local function pbDisabled(addon)
    return addon.db.profile.precombatBuffs.enabled == false
end

-- Label an option with the specific bag item it resolves to - "Haste  Flask of Tempered
-- Swiftness" (green item label). Answers "which flask does this pick?".
-- Falls back to the plain label when nothing owned fits that option.
local function pbOptLabel(cat, statPref, base)
    local SDB = LibStub("JustAC-SpellDB", true)
    local entry = SDB and SDB.GetBestOwnedBuff and SDB.GetBestOwnedBuff(cat, statPref)
    local nm = entry and entry.id and (C_Item.GetItemInfo(entry.id))
    return nm and (base .. "  |cff2ecc71" .. nm .. "|r") or base
end

-- Stat-preference dropdown (flask/food): Off / Auto / a secondary stat. Each option shows
-- the specific bag item it resolves to, so the list itself answers "which flask for haste?".
-- withSpeed adds a Speed option - the Speed secondary stat (a rating that always stacks);
-- both food and flask can grant it. Kept opt-in (never surfaces under Auto), since Speed is
-- niche and most specs wouldn't want it auto-picked over their combat stat.
local function pbStatSelect(addon, cat, name, order, withSpeed)
    local sorting = withSpeed
        and { "off", "auto", "haste", "crit", "mastery", "versatility", "speed" }
        or PB_STAT_ORDER
    return {
        type = "select", name = name, order = order, sorting = sorting, width = "double",
        values = function()
            local vals = {
                off = L["Off"],
                auto = pbOptLabel(cat, nil, L["Auto"]),
                haste = pbOptLabel(cat, "haste", L["Haste"]),
                crit = pbOptLabel(cat, "crit", L["Crit"]),
                mastery = pbOptLabel(cat, "mastery", L["Mastery"]),
                versatility = pbOptLabel(cat, "versatility", L["Versatility"]),
            }
            if withSpeed then vals.speed = pbOptLabel(cat, "speed", L["Speed"]) end
            return vals
        end,
        disabled = function() return pbDisabled(addon) end,
        get = function()
            local v = pbCategories(addon)[cat]
            if v == false then return "off" elseif type(v) == "string" then return v end
            return "auto"
        end,
        set = function(_, val)
            local c = pbCategories(addon)
            if val == "off" then c[cat] = false
            elseif val == "auto" then c[cat] = nil
            else c[cat] = val end
            pbApply(addon)
        end,
    }
end

-- Off / Auto dropdown for categories with no stat choice (augment rune, weapon enchant, scroll,
-- xp, and WoW Forever's flask and food). The Auto option is labelled with the winning bag item.
-- `defaultOff` flips the default so xp stays off until chosen (stored as an explicit truthy
-- value, since a nil would revert to the AceDB `false` default).
local function pbOnOffSelect(addon, cat, name, order, defaultOff, desc, width)
    return {
        type = "select", name = name, order = order, desc = desc, sorting = { "off", "auto" },
        width = width or "double",
        values = function()
            return { off = L["Off"], auto = pbOptLabel(cat, nil, L["Auto"]) }
        end,
        disabled = function() return pbDisabled(addon) end,
        get = function()
            local v = pbCategories(addon)[cat]
            if defaultOff then return v == true and "auto" or "off" end
            return v == false and "off" or "auto"
        end,
        set = function(_, val)
            -- Explicit if/else for the default-on branch: `(val == "off") and false or nil`
            -- can never yield false (`x and false` is false, `false or nil` is nil), so
            -- choosing Off on a default-on category wrote nil and read straight back as
            -- Auto - the category could not be turned off. Same trap as the Abilities pins.
            local cats = pbCategories(addon)
            if defaultOff then
                cats[cat] = (val == "auto") or false
            elseif val == "off" then
                cats[cat] = false
            else
                cats[cat] = nil
            end
            pbApply(addon)
        end,
    }
end

local function pbRecoveryEnabled(addon, category)
    local PE = LibStub("JustAC-PrecombatEngine", true)
    return PE and PE.IsRecoveryEnabled(pbCategories(addon), category)
end

local function pbRecoverySelect(addon, category, name, order, desc)
    local option = pbOnOffSelect(addon, category, name, order, false, desc, "full")
    if category == "healthRecovery" then
        local function choices()
            local values = { off = L["Off"], auto = L["Auto"], items = L["Food / Bandage"] }
            local sorting = { "off", "auto" }
            local PE = LibStub("JustAC-PrecombatEngine", true)
            local heals = PE and PE.GetRecoveryHeals and PE.GetRecoveryHeals() or {}
            for i, id in ipairs(heals) do
                local spellName = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
                values[id] = spellName or tostring(id)
                sorting[#sorting + 1] = id
                if i == 1 then values.auto = L["Auto"] .. " (" .. values[id] .. ")" end
            end
            local selected = pbCategories(addon)[category]
            if type(selected) == "number" and not values[selected] then
                values[selected] = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(selected))
                    or tostring(selected)
                sorting[#sorting + 1] = selected
            end
            sorting[#sorting + 1] = "items"
            return values, sorting
        end
        option.values = function() local values = choices(); return values end
        option.sorting = function() local _, sorting = choices(); return sorting end
    end
    option.get = function()
        local selected = pbCategories(addon)[category]
        if category == "healthRecovery" and (type(selected) == "number" or selected == "items") then
            return selected
        end
        if pbRecoveryEnabled(addon, category) then return "auto" end
        return "off"
    end
    option.set = function(_, value)
        local selected = value == "auto"
        if category == "healthRecovery" and (type(value) == "number" or value == "items") then
            selected = value
        end
        pbCategories(addon)[category] = selected
        pbApply(addon)
    end
    return option
end

--- Show an option on one client only (forever = true: WoW Forever; false: retail).
local function ClientOnly(opt, forever)
    opt.hidden = function()
        local SDB = LibStub("JustAC-SpellDB", true)
        return (SDB and SDB.IsForever() or false) ~= forever
    end
    return opt
end

--- Hide the Stealth Reminder unless the runtime would offer it for this class and spec. Uses
--- the engine's own matcher, so a WoW Forever Feral druid (talent tree, not spec index) sees it.
local function StealthReminderHidden()
    local PE = LibStub("JustAC-PrecombatEngine", true)
    if not PE or not PE.STEALTH_REMINDER or not PE.StealthSpecMatches then return true end
    local entry = PE.STEALTH_REMINDER[select(2, UnitClass("player"))]
    if not entry then return true end
    return not PE.StealthSpecMatches(entry)
end

--- The current spec's maintenance entry when it runs on a CLOCK (Shield of the Righteous,
--- Ignore Pain, Ironfur), else nil. Bone Shield is eaten by damage and charge-gated buffs
--- never pre-warn, so a warning time or a "needs refreshing" sound means nothing for those.
local function ClockedMaintenance()
    local SDB = LibStub("JustAC-SpellDB", true)
    local e = SDB and SDB.GetMaintenanceDefensive and SDB.GetMaintenanceDefensive()
    if e and e.dur and not e.chargeGated then return e end
    return nil
end

local function ChargeGatedMaintenance()
    local SDB = LibStub("JustAC-SpellDB", true)
    local e = SDB and SDB.GetMaintenanceDefensive and SDB.GetMaintenanceDefensive()
    return (e and e.chargeGated) and true or false
end

--- Returns true when the current spec has a maintenance mitigation buff (tank specs with a
--- curated entry). Brewmaster is a tank but has no entry, so this is spec-level, not role-level.
local function HasMaintenanceDefensive()
    local SDB = LibStub("JustAC-SpellDB", true)
    return (SDB and SDB.GetMaintenanceDefensive and SDB.GetMaintenanceDefensive() ~= nil) or false
end

--- Returns true when the player's class has pet heal defaults.
local function IsPetHealClass()
    local _, pc = UnitClass("player")
    local SDB = LibStub("JustAC-SpellDB", true)
    return SDB and SDB.CLASS_PETHEAL_DEFAULTS and SDB.CLASS_PETHEAL_DEFAULTS[pc]
end

-- Managed party-health-alert state. Stored in the ACCOUNT-wide saved variable,
-- not a profile: the thing being remembered is the player's own game CVars, and
-- those are client-wide - a per-profile snapshot would hand back the wrong
-- values (or none) after a profile switch.
local function ManagedAlertStore()
    _G.JustACGlobal = _G.JustACGlobal or {}
    _G.JustACGlobal.managedPartyAlert = _G.JustACGlobal.managedPartyAlert or {}
    return _G.JustACGlobal.managedPartyAlert
end

--- Managed setup is ON exactly while we are holding the player's original
--- values (the snapshot IS the record - no separate flag to drift out of sync).
local function ManagedAlertActive()
    local g = _G.JustACGlobal
    local store = g and g.managedPartyAlert
    return (store and type(store.saved) == "table") and true or false
end

--- Hand the alert CVars back if we are managing them. Called when the managed
--- toggle is switched off AND when Group Heals itself is - the settings exist
--- for that feature, so they go home with it.
local function ReleaseManagedAlert(addon)
    if not ManagedAlertActive() then return end
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    if BAPI and BAPI.RestoreManagedPartyAlert then
        BAPI.RestoreManagedPartyAlert(ManagedAlertStore())
        if addon and addon.Print then
            addon:Print("Party health alert restored to your previous settings.")
        end
    end
end

function Defensives.CreateTabArgs(addon)
    local SDB = LibStub("JustAC-SpellDB", true)
    local forever = SDB and SDB.IsForever() or false
    local tab = {
        type = "group",
        name = L["Defensives"],
        order = 5,
        childGroups = "tab",
        args = {
            -- ── SUB-TAB 1: GENERAL (the lists, group help, the Sustain slot) ──
            -- Laid out like the Offensive tab's General: the priority first, under the same
            -- spec header, then the settings that act on it.
            general = {
                type = "group",
                name = L["General"],
                order = 1,
                args = {
            -- Why everything below is greyed, for every class (the switches live on Display).
            defensivesOffNote = {
                type = "description",
                name = function() return "|cffff6600" .. L["Defensives Off Note"] .. "|r" end,
                order = 0.5,
                fontSize = "medium",
                hidden = function() return not defensivesUnreachable(addon) end,
            },
            spellListGroup = {
                type = "group",
                inline = true,
                name = SpellSearch.SpecHeader(L["Priority Section"]),
                order = 1,
                -- Each list is one call: header, what it is for, the rows, Add, Restore.
                -- The pet lists hide themselves on a class without pets.
                args = SpellLists.Args(addon, "petheal", 110,
                    SpellLists.Args(addon, "petrez", 80,
                        SpellLists.Args(addon, "defensive", 20))),
            },
            -- Its own box, not a third list in the one above: it is not ranked with your
            -- defensives - it only leads when the party is hurting. Group Heal Suggestions
            -- follow the list (orders 2+), since they answer the same hurting party.
            groupHelpGroup = {
                type = "group",
                inline = true,
                name = L["Group Help List"],
                order = 2,
                args = SpellLists.Args(addon, "grouphelp", 1, {
                    -- Group heals: healer specs only. Beside the list above: both act on a
                    -- hurting party through the same party health reading.
                    groupHeals = {
                        type = "toggle",
                        name = "Group Heal Suggestions",
                        desc = "In combat, when a party member drops below Blizzard's party health alert threshold, your group heals - the ones that heal several allies at once - join the defensive queue in priority order. When several allies are low, your strongest ready group cooldown claims the Sustain slot as an emergency cue.\n\n"
                            .. "Single-target heals are deliberately left out: aiming a heal at a person is your party frames' job. Cast a group heal with no target and it lands on you, still covering the group.\n\n"
                            .. "Renders in the Defensive Icons, so they must be enabled for a display.",
                        order = 2,
                        -- Full width so it starts its own row below the list's buttons.
                        width = "full",
                        hidden = function()
                            local SpellDB = LibStub("JustAC-SpellDB", true)
                            return not (SpellDB and SpellDB.SpecHasGroupHeals and SpellDB.SpecHasGroupHeals())
                        end,
                        get = function()
                            local h = addon.db.profile.healing
                            return (h and h.enabled) or false
                        end,
                        set = function(_, val)
                            addon.db.profile.healing = addon.db.profile.healing or {}
                            addon.db.profile.healing.enabled = val
                            -- Turning the feature off hands back any game settings
                            -- we changed on its behalf.
                            if not val then ReleaseManagedAlert(addon) end
                            addon:InitializeDefensiveSpells()   -- seed the list on first enable
                            addon:ForceUpdateAll()
                        end,
                        -- Raw AceConfig entry: `disabled` is called with the info
                        -- table, NOT the addon (W.toggle is what passes the addon).
                        -- Capture it instead, or this greys itself permanently.
                        disabled = function() return defensivesUnreachable(addon) end,
                    },
                    -- Both prerequisites are invisible from here (one lives on
                    -- another tab, one in Blizzard's settings), so a greyed or
                    -- silent toggle must say WHICH one is missing.
                    groupHealsStatus = {
                        type = "description",
                        name = function()
                            local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
                            if not BlizzardAPI then return "" end
                            -- Three outcomes only; how ally health is read is not the player's concern.
                            if (BlizzardAPI.IsThresholdGateAvailable and BlizzardAPI.IsThresholdGateAvailable())
                                or (BlizzardAPI.IsPartyLowAvailable and BlizzardAPI.IsPartyLowAvailable()) then
                                return "|cff2ecc71Ready|r - suggestions can appear."
                            end
                            return "|cffff6600The party health alert is off|r - use \"Set Up The Alert For Me\" below, or enable it in Blizzard's Accessibility settings."
                        end,
                        order = 2.1,
                        fontSize = "small",
                        hidden = function()
                            local SpellDB = LibStub("JustAC-SpellDB", true)
                            if not (SpellDB and SpellDB.SpecHasGroupHeals and SpellDB.SpecHasGroupHeals()) then
                                return true
                            end
                            -- Visible while the toggle is on; when greyed, the note at the
                            -- top of the tab gives the reason.
                            local h = addon.db.profile.healing
                            return not (h and h.enabled) or defensivesUnreachable(addon)
                        end,
                    },
                    -- The alert lives in Blizzard's Accessibility settings, which is
                    -- most of the reason this feature goes unused. Offer to set it
                    -- up - and say exactly what changes, since these are the
                    -- player's own game settings, not ours.
                    managedAlert = {
                        type = "toggle",
                        name = "Set Up The Alert For Me",
                        desc = "Turn on the game's party health alert the way this feature needs it, without the voice:\n\n"
                            .. "- Combat audio alerts: on\n"
                            .. "- Party health alert: below 50%\n"
                            .. "- Party health alert volume: 0 (silent)\n\n"
                            .. "Your previous values are remembered and put back when you switch this off (or turn Group Heal Suggestions off). "
                            .. "Other combat audio alert categories keep their own settings - if you had them speaking, they still will.",
                        order = 2.2,
                        width = "double",
                        hidden = function()
                            local SpellDB = LibStub("JustAC-SpellDB", true)
                            return not (SpellDB and SpellDB.SpecHasGroupHeals and SpellDB.SpecHasGroupHeals())
                        end,
                        get = function() return ManagedAlertActive() end,
                        set = function(_, val)
                            local BAPI = LibStub("JustAC-BlizzardAPI", true)
                            if val then
                                if not (BAPI and BAPI.ApplyManagedPartyAlert) then return end
                                local ok, pct = BAPI.ApplyManagedPartyAlert(ManagedAlertStore(), 50)
                                if ok then
                                    addon:Print(("Party health alert enabled at below %d%%, silent. Your previous settings are saved."):format(pct or 50))
                                else
                                    addon:Print("Could not change the party health alert right now - try again out of combat.")
                                end
                            else
                                ReleaseManagedAlert(addon)
                            end
                            addon:ForceUpdateAll()
                        end,
                        disabled = function()
                            local h = addon.db.profile.healing
                            return not (h and h.enabled) or defensivesUnreachable(addon)
                        end,
                    },
                }),
            },
            -- SUSTAIN - defensive "position 0". NOT tank-only: the tank mitigation
            -- buff is one member, crowd-control escape is another and works on any
            -- spec, and the pet-heal cue is a third. Only the mitigation-buff TOGGLE
            -- is tank-gated; the section is not.
            -- Shown but greyed off-spec, unlike the class-gated pet lists above, which
            -- hide: spec is switchable, so a Feral still needs to discover it exists.
            sustainGroup = {
                type = "group",
                inline = true,
                name = L["Sustain"],
                order = 10,
                args = {
                    maintenanceInfo = {
                        type = "description",
                        -- The section is universal - crowd-control escape claims this slot on
                        -- ANY spec - so the tank-only caveat belongs to the mitigation-buff
                        -- toggle below, not to the header. Attaching it here told every
                        -- non-tank the whole slot was unavailable to them, which was wrong.
                        name = function()
                            -- WoW Forever has no tank buff data, so its text names what the
                            -- slot does show there (pet heal, crowd-control escape) and
                            -- carries no tank-only caveat.
                            local BAPI = LibStub("JustAC-BlizzardAPI", true)
                            if BAPI and BAPI.IsForever and BAPI.IsForever() then
                                return L["Sustain Forever desc"]
                            end
                            if HasMaintenanceDefensive() then return L["Sustain desc"] end
                            return L["Sustain desc"] .. "\n\n"
                                .. "|cffff9900The mitigation-buff part is tank-only; your escape "
                                .. "from crowd control still uses this slot.|r"
                        end,
                        order = 1,
                        fontSize = "small",
                    },
                    showMaintenanceSlot = W.toggle(addon, "showMaintenanceSlot", {
                        name = L["Maintenance Slot"],
                        desc = L["Maintenance Slot desc"],
                        order = 2, width = "double", default = true,
                        -- Rebuild, not just refresh: the interrupt icon's cast-aura
                        -- clearance reserves this slot's row at CREATION time, so a
                        -- plain refresh left the aura overlapping (or floating a dead
                        -- row out) until a spec change or reload.
                        onSet = function() addon:UpdateFrameSize(); W.rebuildNPO(addon); addon:ForceUpdateAll() end,
                        -- Dead when every surface is off, or when no defensive display is
                        -- actually showing, since the slot renders inside that cluster.
                        disabled = function(a)
                            return not HasMaintenanceDefensive() or defensivesUnreachable(a)
                        end,
                    }),
                    -- Tuning for the buff above. Each shows only where it means something for
                    -- the spec in hand, and greys with the slot.
                    maintenanceLead = {
                        type = "select",
                        name = L["Maintenance Lead"],
                        desc = L["Maintenance Lead desc"],
                        order = 2.1,
                        width = "normal",
                        hidden = function() return not ClockedMaintenance() end,
                        disabled = function() return addon.db.profile.showMaintenanceSlot == false end,
                        -- Up to a second short of the buff itself: warning for its whole
                        -- duration is not a warning.
                        values = function()
                            local e = ClockedMaintenance()
                            local out = { auto = L["Wait Auto"] }
                            for n = 1, math.min(6, math.floor(((e and e.dur) or 2) - 1)) do
                                out[n] = string.format(L["Seconds Short"], n)
                            end
                            return out
                        end,
                        sorting = function()
                            local e = ClockedMaintenance()
                            local out = { "auto" }
                            for n = 1, math.min(6, math.floor(((e and e.dur) or 2) - 1)) do out[#out + 1] = n end
                            return out
                        end,
                        get = function()
                            local SDB = LibStub("JustAC-SpellDB", true)
                            local sk = SDB and SDB.GetSpecKey and SDB.GetSpecKey()
                            local t = addon.db.profile.maintenanceLead
                            return (sk and t and t[sk]) or "auto"
                        end,
                        set = function(_, v)
                            local SDB = LibStub("JustAC-SpellDB", true)
                            local sk = SDB and SDB.GetSpecKey and SDB.GetSpecKey()
                            if not sk then return end
                            local p = addon.db.profile
                            p.maintenanceLead = p.maintenanceLead or {}
                            if v == "auto" then p.maintenanceLead[sk] = nil else p.maintenanceLead[sk] = v end
                            addon:ForceUpdateAll()
                        end,
                    },
                    maintenanceSound = W.select(addon, "maintenanceSound", {
                        name = L["Maintenance Sound"], desc = L["Maintenance Sound desc"],
                        order = 2.2, width = "normal", default = "None",
                        dialogControl = W.soundControl(),
                        values = W.soundValues,
                        hidden = function() return not HasMaintenanceDefensive() end,
                        disabled = function(a) return a.db.profile.showMaintenanceSlot == false end,
                    }),
                    maintenanceSoundAt = W.select(addon, "maintenanceSoundAt", {
                        name = L["Maintenance Sound At"], desc = L["Maintenance Sound At desc"],
                        order = 2.3, width = "normal", default = "drop",
                        values = {
                            drop = L["Maintenance Sound Drop"],
                            refresh = L["Maintenance Sound Refresh"],
                            both = L["Maintenance Sound Both"],
                        },
                        sorting = { "drop", "refresh", "both" },
                        -- Only a buff with a clock ever reaches "needs refreshing". Hidden, not
                        -- greyed, while Alert sound is None: the row means nothing without a sound.
                        hidden = function(a)
                            if not ClockedMaintenance() then return true end
                            return (a.db.profile.maintenanceSound or "None") == "None"
                        end,
                        disabled = function(a) return a.db.profile.showMaintenanceSlot == false end,
                    }),
                    maintenanceCapGlow = W.toggle(addon, "maintenanceCapGlow", {
                        name = L["Maintenance Cap Glow"], desc = L["Maintenance Cap Glow desc"],
                        order = 2.4, width = "full", default = true,
                        onSet = function() addon:ForceUpdateAll() end,
                        hidden = function() return not ChargeGatedMaintenance() end,
                        disabled = function(a) return a.db.profile.showMaintenanceSlot == false end,
                    }),
                    -- Pet heal: hidden rather than greyed for non-pet classes - class is
                    -- not switchable, so there is nothing to discover.
                    showPetHealCue = W.toggle(addon, "showPetHealCue", {
                        name = L["Pet Heal Cue"],
                        desc = L["Pet Heal Cue desc"],
                        order = 3, width = "double", default = true,
                        onSet = function() addon:ForceUpdateAll() end,
                        hidden = function() return not IsPetHealClass() end,
                        -- The cue needs Show Defensive Icons on the Main Queue, whichever
                        -- surface draws it.
                        disabled = function(a)
                            return defensivesUnreachable(a) or not a.db.profile.defensives.enabled
                        end,
                    }),
                    -- Stepped in 10s like every user-facing percent: the threshold becomes a curve
                    -- point (the helper quantizes to 5%), and each distinct value builds and caches
                    -- its own curve. A continuous slider would mint one per pixel dragged.
                    petHealThreshold = W.range(addon, "petHealThreshold", {
                        name = L["Pet Heal Threshold"],
                        desc = L["Pet Heal Threshold desc"],
                        order = 4, width = "double", min = 10, max = 90, step = 10, default = 50,
                        onSet = function() addon:ForceUpdateAll() end,
                        hidden = function() return not IsPetHealClass() end,
                        disabled = function(a)
                            return defensivesUnreachable(a) or not a.db.profile.defensives.enabled
                                or a.db.profile.showPetHealCue == false
                        end,
                    }),
                    -- CROWD-CONTROL ESCAPE - a MEMBER of Sustain, not a rival section. It
                    -- keeps its own header purely as a visual divider - the toggles below
                    -- are its own, and it works on any spec whether or not the
                    -- mitigation-buff toggle is on.
                    ccBreakHeader = {
                        type = "header",
                        name = L["CC Escape"],
                        order = 10,
                    },
                    ccBreakInfo = {
                        type = "description",
                        name = L["CC Escape info"],
                        order = 11,
                        fontSize = "small",
                    },
                    showCCBreak = W.toggle(addon, "showCCBreak", {
                        name = L["CC Break"],
                        desc = L["CC Break desc"],
                        order = 12, width = "double", default = false,
                        -- Rebuild for the same cast-aura clearance reason as the
                        -- Maintenance Slot toggle above (the slot serves both uses).
                        onSet = function(a) a:UpdateFrameSize(); W.rebuildNPO(a); a:ForceUpdateAll() end,
                        disabled = defensivesUnreachable,
                    }),
                    -- DRUID ONLY. Roots, snares and slows are broken by shapeshifting, but that
                    -- break is engine behaviour attached to the shift action, not a spell effect,
                    -- so no generated table can find it. The player designates their /cancelform
                    -- macro; the slot then surfaces ITS keybind. A select (not auto-detect) is the
                    -- point: the player owns which macro, so a macro that also casts something is
                    -- their informed choice - and the description shows the body so it is visible.
                    ccBreakMacro = {
                        type = "select",
                        name = L["CC Break Macro"],
                        desc = L["CC Break Macro desc"],
                        order = 13,
                        width = "double",
                        hidden = function()
                            return select(2, UnitClass("player")) ~= "DRUID"
                                or not addon.db.profile.showCCBreak
                        end,
                        values = function()
                            local out = { [""] = NONE or "None" }
                            if not GetMacroInfo then return out end
                            -- Global macros then per-character; names are what the runtime matches
                            -- against action slots, so store names, not shifting indices.
                            for idx = 1, 138 do
                                local name, _, body = GetMacroInfo(idx)
                                if name and body and body:lower():find("/cancelform", 1, true) then
                                    out[name] = name
                                end
                            end
                            return out
                        end,
                        get = function() return addon.db.profile.ccBreakMacro or "" end,
                        set = function(_, val)
                            addon.db.profile.ccBreakMacro = (val ~= "" and val) or nil
                            addon:ForceUpdateAll()
                        end,
                    },
                    ccBreakMacroBody = {
                        type = "description",
                        order = 14,
                        fontSize = "small",
                        hidden = function()
                            return select(2, UnitClass("player")) ~= "DRUID"
                                or not addon.db.profile.showCCBreak
                                or not addon.db.profile.ccBreakMacro
                        end,
                        name = function()
                            local m = addon.db.profile.ccBreakMacro
                            local body
                            if m and GetMacroInfo then
                                body = select(3, GetMacroInfo(m))
                            end
                            if not body then return L["CC Break Macro missing"] end
                            return "|cff888888" .. body:gsub("\n", " | ") .. "|r"
                        end,
                    },
                },
            },
                },
            },
            -- ── SUB-TAB 2: PRE-COMBAT BUFFS ─────────────────────────────────────
            precombat = {
                type = "group",
                name = L["Preparation"],
                order = 2,
                -- Pre-combat suggestions render on the Main Queue's defensive icons; with no
                -- way to show those, the contents grey out under the note (GreyAllWhen below).
                args = {
                    prepOffNote = {
                        type = "description",
                        name = function() return "|cffff6600" .. L["Preparation Off Note"] .. "|r" end,
                        order = 0.5,
                        fontSize = "medium",
                        hidden = function() return mainDefensivesCanShow(addon) end,
                    },
                    pbEnabled = {
                        type = "toggle",
                        name = L["Enable Preparation"],
                        desc = L["Preparation desc"],
                        order = 1,
                        width = "full",
                        get = function() return addon.db.profile.precombatBuffs.enabled ~= false end,
                        set = function(_, v)
                            addon.db.profile.precombatBuffs.enabled = v
                            pbApply(addon)
                        end,
                    },
                    recoveryGroup = {
                        type = "group",
                        name = L["Between-pull Recovery"],
                        order = 2,
                        inline = true,
                        args = {
                            topoffHeal = {
                                type = "toggle",
                                name = L["Self-heal Reminder"],
                                desc = L["Health Top-off desc"],
                                order = 3,
                                width = "full",
                                disabled = function() return pbDisabled(addon) end,
                                get = function() return addon.db.profile.precombatBuffs.topoffHeal == true end,
                                set = function(_, v)
                                    addon.db.profile.precombatBuffs.topoffHeal = v
                                    pbApply(addon)
                                end,
                            },
                            -- Each selection asks one health-threshold question, never a percentage scan.
                            topoffThreshold = {
                                type = "range",
                                name = L["Heal Below"],
                                desc = L["Health Top-off Threshold desc"],
                                order = 3.1, width = "full",
                                min = 50, max = 90, step = 10,
                                disabled = function()
                                    return pbDisabled(addon)
                                        or addon.db.profile.precombatBuffs.topoffHeal ~= true
                                end,
                                get = function() return addon.db.profile.precombatBuffs.topoffThreshold or 60 end,
                                set = function(_, v)
                                    addon.db.profile.precombatBuffs.topoffThreshold = v
                                    pbApply(addon)
                                end,
                            },
                            -- WoW Forever only: recovery (food, drink, bandages between pulls) has no
                            -- retail data behind it.
                            healthRecovery = ClientOnly(pbRecoverySelect(addon, "healthRecovery",
                                L["Health Recovery Items"], 4, L["Health Recovery Items desc"]), true),
                            manaRecovery = ClientOnly(pbRecoverySelect(addon, "manaRecovery",
                                L["Mana Recovery Items"], 5, L["Mana Recovery Items desc"]), true),
                            -- Below its item select: the dial greys until mana recovery is on.
                            recoveryManaThreshold = ClientOnly({
                                type = "range",
                                name = L["Mana Recovery Threshold"],
                                desc = L["Mana Recovery Threshold desc"],
                                order = 5.1, width = "full",
                                min = 50, max = 90, step = 10,
                                disabled = function()
                                    return pbDisabled(addon)
                                        or not pbRecoveryEnabled(addon, "manaRecovery")
                                end,
                                get = function() return addon.db.profile.precombatBuffs.recoveryManaThreshold or 80 end,
                                set = function(_, v)
                                    addon.db.profile.precombatBuffs.recoveryManaThreshold = v
                                    pbApply(addon)
                                end,
                            }, true),
                        },
                    },
                    readinessGroup = {
                        type = "group",
                        name = L["Combat Readiness"],
                        order = 20,
                        inline = true,
                        hidden = StealthReminderHidden,
                        args = {
                            stealthReminder = {
                                type = "toggle",
                                name = L["Stealth Reminder"],
                                desc = function()
                                    local SpellDB = LibStub("JustAC-SpellDB", true)
                                    if SpellDB and SpellDB.IsForever() then return L["Stealth Reminder Forever desc"] end
                                    return L["Stealth Reminder desc"]
                                end,
                                order = 21,
                                width = "full",
                                hidden = StealthReminderHidden,
                                disabled = function() return pbDisabled(addon) end,
                                get = function() return addon.db.profile.precombatBuffs.stealth ~= false end,
                                set = function(_, v)
                                    addon.db.profile.precombatBuffs.stealth = v
                                    pbApply(addon)
                                end,
                            },
                        },
                    },
                    buffsGroup = {
                        type = "group",
                        name = L["Buffs & Enhancements"],
                        order = 9,
                        inline = true,
                        args = {
                            -- WoW Forever: Off / Auto only - Auto there picks by the class's stats, and
                            -- retail's secondary stats (haste, crit, ...) do not exist. Elixirs share
                            -- the flask slot (Data/Forever/Consumables.lua).
                            flask = forever and pbOnOffSelect(addon, "flask", L["Flask / Elixir"], 10, false)
                                or pbStatSelect(addon, "flask", L["Flask"], 10, true),
                            food = forever and pbOnOffSelect(addon, "food", L["Food Buff"], 11, false)
                                or pbStatSelect(addon, "food", L["Food Buff"], 11, true),
                            -- Retail only: WoW Forever has no augment runes.
                            augmentRune = ClientOnly(pbOnOffSelect(addon, "augmentRune", L["Augment Rune"], 12, false), false),
                            -- WoW Forever only: scrolls stack with elixirs there.
                            scroll = ClientOnly(pbOnOffSelect(addon, "scroll", L["Scroll"], 12.5, false), true),
                            weaponEnchant = pbOnOffSelect(addon, "weaponEnchant", L["Weapon Enchant"], 13, false),
                            -- Retail only: WoW Forever registers no XP items.
                            xp = ClientOnly(pbOnOffSelect(addon, "xp", L["XP"], 15, true, L["XP desc"]), false),
                        },
                    },
                },
            },
        },
    }
    -- One reset for the whole Defensive Queue tab (scalar settings across all
    -- sub-tabs; the priority lists are per-spec seeded and stay untouched, and so do
    -- Group Heal Suggestions and the managed party alert, which the tooltip names).
    tab.args.general.args.resetHeader, tab.args.general.args.resetDefaults =
        W.resetButton(990, L["Reset Defensives desc"], function()
            local p = addon.db.profile
            local def = p.defensives
            def.emergencyPotionChoice = nil
            def.emergencyPotionWaitBelow = nil
            p.showMaintenanceSlot = true
            p.maintenanceSound    = "None"
            p.maintenanceSoundAt  = "drop"
            p.maintenanceCapGlow  = true
            if p.maintenanceLead then wipe(p.maintenanceLead) end
            p.showPetHealCue      = true
            p.petHealThreshold    = 50
            p.showCCBreak         = false
            p.ccBreakMacro        = nil
            local pb = p.precombatBuffs
            pb.enabled         = true
            pb.topoffHeal      = true
            pb.topoffThreshold = 60
            pb.recoveryManaThreshold = 80
            pb.stealth         = true
            -- Fresh table: assigning the defaults one would alias it into the profile.
            pb.categories      = { xp = false }
            pbApply(addon)
            W.NotifyChange()
        end)
    GreyAllWhen(tab.args.precombat, function() return not mainDefensivesCanShow(addon) end, "prepOffNote")
    return tab
end
