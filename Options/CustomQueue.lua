-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Options/CustomQueue - Custom Queue tab for user-defined rotation ordering
local CustomQueue = LibStub:NewLibrary("JustAC-OptionsCustomQueue", 1)
if not CustomQueue then return end

local AceConfigRegistry = LibStub("AceConfigRegistry-3.0")
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local SpellSearch = LibStub("JustAC-OptionsSpellSearch", true)
local SpellLists = LibStub("JustAC-OptionsSpellLists")
local SpellDB = LibStub("JustAC-SpellDB", true)
local W = LibStub("JustAC-OptionsWidgets")
local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")

local ipairs = ipairs
local table_concat = table.concat

--- Resolve a spell ID to its base ID (handles talent overrides).
local function ResolveSpellID(id)
    return BlizzardAPI and BlizzardAPI.ResolveSpellID and BlizzardAPI.ResolveSpellID(id) or id
end

--- Identity of a rotation entry for diffing. The rotation list hands back
--- form-dependent variants of the same ability (Moonfire 8921 in caster form,
--- 155625 in cat), and override resolution does not collapse them - so keying on
--- the ID alone reads a shapeshift as one spell added plus one removed, forever.
--- Key on the name when we have it; fall back to the resolved ID.
local function RotationKey(id)
    local resolved = ResolveSpellID(id)
    return (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(resolved)) or resolved
end

-- DiffRotation's per-frame answer; a new baseline drops it (snapshotBaseline).
local diffAt, diffKey, diffAdded, diffRemoved

--- Invalidate SpellQueue's rotation cache so changes take effect immediately.
local function InvalidateRotationCache()
    local SpellQueueLib = LibStub("JustAC-SpellQueue", true)
    if SpellQueueLib and SpellQueueLib.InvalidateRotationCache then
        SpellQueueLib.InvalidateRotationCache()
    end
end

--- The key the current list is stored under: the spec on Retail, the talent tree on Forever.
local function ListKey()
    return SpellDB and SpellDB.GetCustomListKey and (SpellDB.GetCustomListKey()) or nil
end

--- The current list (read only), or nil.
local function CurrentList(profile)
    if not (SpellDB and SpellDB.GetCustomList) then return nil end
    return (SpellDB.GetCustomList(profile))
end

--- True unless your own list is the tab on screen (the add button and the no-pick note).
local function NotCustomTab(addon)
    local PL = LibStub("JustAC-PriorityList", true)
    return not PL or PL.CurrentSource(addon:GetProfile()) ~= "custom"
end

--- True when custom queue is NOT enabled for current spec.
local function IsCustomQueueOff(addon)
    local cq = CurrentList(addon:GetProfile())
    return not (cq and cq.enabled)
end

--- The one line under the list, or nil: a parked list on its own tab, and with no game pick
--- (Forever) what the tree's tab and an in-use list each do.
local function ListNote(addon)
    local PL = LibStub("JustAC-PriorityList", true)
    if not PL then return nil end
    local profile = addon:GetProfile()
    local source = PL.CurrentSource(profile)
    local cq = CurrentList(profile)
    local inUse = cq and cq.enabled
    if source == "custom" then
        if not inUse then
            if cq and cq.spells and #cq.spells > 0 then return L["My List Parked Note"] end
            return nil
        end
        -- An empty list keeps only its empty hint.
        if not (cq.spells and #cq.spells > 0) then return nil end
        if not BlizzardAPI.HasGamePick() then return L["Custom List No Pick Note"] end
        return nil
    end
    if source == "simc" and not BlizzardAPI.HasGamePick() then return L["Tree List Note"] end
    return nil
end

--- The Order choice as stored: "adapt", "listed" (my order, unavailable last) or "literal".
--- Adapting with unavailable abilities left in place reads as "adapt", as JustAC.lua migrates it.
function CustomQueue.OrderMode(profile)
    if not (profile and profile.orderExact) then return "adapt" end
    return profile.orderSinkCooldowns == false and "literal" or "listed"
end

--- Build a master ordering toggle. `field` is a profile-level key that defaults to on
--- (nil → true); it applies to every list, the game's included.
local function MakeOrderingToggle(addon, field, name, desc, order)
    return {
        type = "toggle",
        name = name,
        desc = desc,
        order = order,
        width = "double",
        get = function()
            local profile = addon:GetProfile()
            return not profile or profile[field] ~= false
        end,
        set = function(_, val)
            local profile = addon:GetProfile()
            if not profile then return end
            profile[field] = val
            addon:ForceUpdateAll()
            -- Refresh the panel so the per-ability Proc Priority toggles re-evaluate
            -- their greyed state against the new "Procs first" value.
            if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
        end,
    }
end

--- Copy the current Blizzard rotation into cq.baseline. Returns the rotation
--- list (never empty), or nil when unavailable.
local function snapshotBaseline(cq)
    if not BlizzardAPI or not BlizzardAPI.GetRotationSpells then return nil end
    -- The game's own list: what "the rotation changed" compares against must not move
    -- with the ordering setting, which adds theorycraft abilities to the pool.
    local rotationSpells = BlizzardAPI.GetRotationSpells(true)
    if not rotationSpells then return nil end
    cq.baseline = {}
    diffAt = nil
    for i, spellID in ipairs(rotationSpells) do
        cq.baseline[i] = spellID
    end
    return rotationSpells
end

CustomQueue.SnapshotBaseline = snapshotBaseline   -- shared with the priority list widget

--- Snapshot the current Blizzard rotation into the profile (baseline + spells).
--- Returns true if snapshot was taken, false if no rotation available.
local function SnapshotRotation(addon, specKey)
    local profile = addon and addon.db and addon.db.profile
    if not profile then return false end
    if not profile.customQueue then profile.customQueue = {} end
    if not profile.customQueue[specKey] then profile.customQueue[specKey] = {} end

    local cq = profile.customQueue[specKey]
    local rotationSpells = snapshotBaseline(cq)
    if not rotationSpells then return false end
    cq.spells = {}
    local PL = LibStub("JustAC-PriorityList", true)
    for _, spellID in ipairs(rotationSpells) do
        -- Upkeep is excluded HERE rather than pruned later: copying it in and deleting it
        -- one call afterwards told the player we had removed entries they never added.
        -- So is everything else the automatic queue would not offer (taunts, stances,
        -- abilities the tree's list leaves out): search still adds any of them.
        if not (PL and PL.IsSuggestable and not PL.IsSuggestable(spellID)) then
            cq.spells[#cq.spells + 1] = spellID
        end
    end
    -- The game hands its pool over in spell-id order, which reads as nonsense in a list the
    -- user is about to reorder (Eviscerate at step 8, poisons at 2-4) and IS the order when
    -- Order is not set to adapt. Seed it as a priority instead: theorycraft rank, then the game's
    -- own step order; ties keep the pool's order. Unranked entries (utility) fall to the bottom.
    if PL and PL.SortByPriority then PL.SortByPriority(cq.spells, "simc") end

    return true
end

--- Compare current rotation against stored baseline.
--- Returns: added (array), removed (array), or nil,nil if no diff.
local DiffRotationUncached
--- One panel render asks for the diff several times (banner text, banner and button
--- visibility); it is computed once per frame per list.
local function DiffRotation(addon, specKey)
    local now = GetTime()
    if diffAt ~= now or diffKey ~= specKey then
        diffAt, diffKey = now, specKey
        diffAdded, diffRemoved = DiffRotationUncached(addon, specKey)
    end
    return diffAdded, diffRemoved
end

function DiffRotationUncached(addon, specKey)
    if not BlizzardAPI or not BlizzardAPI.GetRotationSpells then return nil, nil end

    local profile = addon and addon.db and addon.db.profile
    if not profile or not profile.customQueue or not profile.customQueue[specKey] then return nil, nil end
    local cq = profile.customQueue[specKey]
    if not cq.baseline then return nil, nil end

    local rotationSpells = BlizzardAPI.GetRotationSpells(true)
    if not rotationSpells then return nil, nil end

    -- Build sets for comparison, keyed so talent overrides and form variants of the
    -- same ability don't register as a change. Values stay spell IDs for the merge.
    local baselineSet = {}
    for _, sid in ipairs(cq.baseline) do
        if sid and sid > 0 then
            baselineSet[RotationKey(sid)] = sid
        end
    end
    local currentSet = {}
    for _, sid in ipairs(rotationSpells) do
        if sid and sid > 0 then
            currentSet[RotationKey(sid)] = sid
        end
    end

    -- What the pool adds by itself (theorycraft insertions) is not the game's to remove. A
    -- baseline taken before baselines kept to the game's own list can hold them, and reading
    -- them as removed would have Merge Changes delete them from the player's list.
    local ours = {}
    local RI = LibStub("JustAC-RotationImport", true)
    for _, raw in ipairs((RI and RI.GetInsertable and RI.GetInsertable()) or {}) do
        ours[RotationKey(raw)] = true
    end

    local added = {}
    local removed = {}
    -- New to the pool is news only if Merge would offer it: a level-up teaching a taunt must
    -- not say "1 spell added" for a button that adds nothing.
    local PL = LibStub("JustAC-PriorityList", true)
    for key, sid in pairs(currentSet) do
        if not baselineSet[key] and not (PL and PL.IsSuggestable and not PL.IsSuggestable(sid)) then
            added[#added + 1] = sid
        end
    end
    for key, sid in pairs(baselineSet) do
        if not currentSet[key] and not ours[key] then
            removed[#removed + 1] = sid
        end
    end

    if #added == 0 and #removed == 0 then return nil, nil end
    return added, removed
end

--- Build a human-readable string for the stale warning banner.
local function BuildStaleWarning(added, removed)
    local parts = {}
    if added and #added > 0 then
        parts[#parts + 1] = #added .. " " .. L["spells added"]
    end
    if removed and #removed > 0 then
        parts[#parts + 1] = #removed .. " " .. L["spells removed"]
    end
    if #parts == 0 then return nil end
    return "|cFFFFAA00" .. L["Custom Queue Stale Warning"] .. ": " .. table_concat(parts, ", ") .. ".|r"
end

function CustomQueue.CreateTabArgs(addon)
    return {
        type = "group",
        name = L["Custom Queue"],
        order = 1,
        args = {
            ordering = {
                type = "group",
                inline = true,
                name = L["Custom Queue Ordering"],
                order = 20,
                -- "Which list" moved to the widget's tab strip; what stays here is how the
                -- chosen list is treated, which is the same question for all three.
                args = {
                    -- On the Move (order 4) joins this group from Options/Offensive.lua: it
                    -- moves entries rather than adds content.
                    procsFirst = MakeOrderingToggle(addon, "orderProcsFirst", L["Custom Queue Procs First"], L["Custom Queue Procs First desc"], 1),
                    -- One choice for how literal the order is. Stored in the two fields the
                    -- engine reads (orderExact, orderSinkCooldowns); the fourth combination,
                    -- adapting while unavailable abilities keep their place, is not offered
                    -- (JustAC.lua migrates it to Adapt).
                    orderMode = {
                        type = "select",
                        name = L["Order Mode"],
                        desc = L["Order Mode desc"],
                        order = 3,
                        -- Double: the risky answers carry the caution mark, which pushes
                        -- their names past a normal box.
                        width = "double",
                        values = {
                            adapt = L["Order Adapt"],
                            listed = W.risky(L["Order Listed"]),
                            literal = W.risky(L["Order Literal"]),
                        },
                        sorting = { "adapt", "listed", "literal" },
                        get = function()
                            return CustomQueue.OrderMode(addon:GetProfile())
                        end,
                        set = function(_, val)
                            local profile = addon:GetProfile()
                            if not profile then return end
                            -- orderExact is its OWN field: stored in contextOrder it fought the
                            -- tab strip, which reads that field to say which source is live.
                            profile.orderExact = (val ~= "adapt") or nil
                            profile.orderSinkCooldowns = val ~= "literal"
                            InvalidateRotationCache()
                            addon:ForceUpdateAll()
                            -- Hold Until dials and On the Move grey with this choice.
                            if AceConfigRegistry then AceConfigRegistry:NotifyChange("JustAssistedCombat") end
                        end,
                    },
                    orderExactNote = {
                        type = "description",
                        name = function()
                            local profile = addon:GetProfile()
                            if not (profile and profile.orderExact) then return L["Order Exact note off"] end
                            -- A literal Order with another list in use leaves that list unranked.
                            local note = IsCustomQueueOff(addon) and L["Order Exact No List"] or L["Order Exact note on"]
                            return "|cffffcc00" .. note .. "|r"
                        end,
                        order = 11,
                        fontSize = "small",
                        width = "full",
                    },
                },
            },
            -- SPELL LIST GROUP (10+)
            spellListGroup = {
                type = "group",
                inline = true,
                name = SpellSearch.SpecHeader(L["Priority Section"], true),
                order = 1,
                args = {
                    leadMode = {
                        type = "select",
                        -- The setting itself is not the risk: its default is the safe
                        -- answer. The mark belongs on the answers that carry one, where
                        -- it distinguishes them from the one that does not.
                        name = L["Lead Mode"],
                        desc = L["Lead Mode desc"],
                        -- Sunk below the list on purpose: it is a rarely-useful expert
                        -- setting, and sitting above the list it read as a headline feature.
                        order = 40,
                        -- Default width on purpose: a stretched dropdown reads as the headline
                        -- control on this page when it is a rarely-touched expert setting.
                        -- The longest answer ("Replace with my list" plus the caution mark)
                        -- is near the limit of a normal box; widen only if it shows cut off.
                        -- All three, always. Hiding the list answer until a list existed
                        -- made the control read as broken on every spec without one, and
                        -- it was never needed: choosing it without a list already falls
                        -- back to the game, which is the same thing the option would have
                        -- done. The caution mark rides the two answers that are not the
                        -- game's, so the safe one is the one without it.
                        values = {
                            off = L["Lead Off"],
                            safe = W.risky(L["Lead Safe"]),
                            mylist = W.risky(L["Lead My List"]),
                        },
                        sorting = { "off", "safe", "mylist" },
                        -- With no game pick (Forever) a list always leads, so there is no choice.
                        hidden = function() return not BlizzardAPI.HasGamePick() end,
                        get = function()
                            local SQ = LibStub("JustAC-SpellQueue", true)
                            -- The queue owns the reading, including what a pre-dropdown
                            -- save meant, so the panel cannot drift from the behaviour.
                            -- Shows the stored answer; the note below says when it is not in effect.
                            if not (SQ and SQ.LeadMode) then return "off" end
                            local _, stored = SQ.LeadMode(addon:GetProfile())
                            return stored or "off"
                        end,
                        set = function(_, val)
                            local profile = addon:GetProfile()
                            local specKey = ListKey()
                            if not (profile and specKey) then return end
                            profile.customQueue = profile.customQueue or {}
                            profile.customQueue[specKey] = profile.customQueue[specKey]
                                or { enabled = false, spells = {} }
                            local cq = profile.customQueue[specKey]
                            cq.leadMode = (val ~= "off") and val or nil
                            cq.myListLeads = nil   -- migrated: the dropdown is the setting now
                            -- Through Changed, not ForceUpdateAll: this decides what the
                            -- position-1 row says, and only a rebuild repaints the widget.
                            local PL = LibStub("JustAC-PriorityList", true)
                            if PL and PL.Changed then PL.Changed(addon) else addon:ForceUpdateAll() end
                        end,
                    },
                    leadNote = {
                        type = "description",
                        name = L["Lead Not In Effect"],
                        order = 41,
                        fontSize = "small",
                        width = "full",
                        hidden = function()
                            if not BlizzardAPI.HasGamePick() then return true end
                            local SQ = LibStub("JustAC-SpellQueue", true)
                            if not (SQ and SQ.LeadMode) then return true end
                            local effective, stored = SQ.LeadMode(addon:GetProfile())
                            return not (stored == "mylist" and effective ~= "mylist")
                        end,
                    },
                    priorityList = {
                        type = "description",
                        name = "",
                        order = 11.8,
                        width = "full",
                        -- The list draws itself (Options/PriorityList.lua): one 26px row per
                        -- ability and the position-1 row the game owns; a row's tooltip says
                        -- when only the game can time it. Falls back to nothing rather than
                        -- killing the panel if the widget did not register.
                        dialogControl = (function()
                            local AceGUI = LibStub("AceGUI-3.0", true)
                            if AceGUI and AceGUI.GetWidgetVersion and AceGUI:GetWidgetVersion("JustACPriorityList") then
                                return "JustACPriorityList"
                            end
                            return nil
                        end)(),
                    },
                    -- One line under the list: a parked list says so, and with no game pick
                    -- (Forever) the tree's tab and your list say what each one does.
                    noPickNote = {
                        type = "description",
                        name = function() return ListNote(addon) or "" end,
                        order = 11.9,
                        fontSize = "small",
                        width = "full",
                        hidden = function() return ListNote(addon) == nil end,
                    },
                    -- The rotation-changed banner and its button sit under the list they update.
                    staleWarning = {
                        type = "description",
                        name = function()
                            local specKey = ListKey()
                            if not specKey then return "" end
                            local added, removed = DiffRotation(addon, specKey)
                            if not added and not removed then return "" end
                            return BuildStaleWarning(added, removed) or ""
                        end,
                        order = 12.0,
                        fontSize = "medium",
                        hidden = function()
                            local cq, specKey = SpellDB.GetCustomList(addon:GetProfile())
                            if not cq or not cq.enabled or not cq.baseline then return true end
                            local added, removed = DiffRotation(addon, specKey)
                            return not added and not removed
                        end,
                    },
                    mergeNewSpells = {
                        type = "execute",
                        name = L["Merge New Spells"],
                        desc = L["Merge New Spells desc"],
                        order = 12.1,
                        width = "double",
                        hidden = function()
                            local cq, specKey = SpellDB.GetCustomList(addon:GetProfile())
                            if not cq or not cq.enabled or not cq.baseline then return true end
                            local added, removed = DiffRotation(addon, specKey)
                            return not added and not removed
                        end,
                        func = function()
                            local cq, specKey = SpellDB.GetCustomList(addon:GetProfile())
                            if not cq then return end
                            local added, removed = DiffRotation(addon, specKey)

                            -- Append added spells
                            if added then
                                if not cq.spells then cq.spells = {} end
                                local PL = LibStub("JustAC-PriorityList", true)
                                -- New to the game's list is not new to yours: a list copied from
                                -- the theorycraft tab can already carry it.
                                local have = {}
                                for _, sid in ipairs(cq.spells) do have[RotationKey(sid)] = true end
                                for _, sid in ipairs(added) do
                                    if not (PL and PL.IsUpkeep and PL.IsUpkeep(sid)) and not have[RotationKey(sid)] then
                                        cq.spells[#cq.spells + 1] = sid
                                        have[RotationKey(sid)] = true
                                    end
                                end
                            end

                            -- Remove spells that no longer exist in the rotation
                            if removed then
                                local removedSet = {}
                                for _, sid in ipairs(removed) do
                                    removedSet[RotationKey(sid)] = true
                                end
                                if cq.spells then
                                    local newSpells = {}
                                    for _, sid in ipairs(cq.spells) do
                                        if sid and sid > 0 and not removedSet[RotationKey(sid)] then
                                            newSpells[#newSpells + 1] = sid
                                        end
                                    end
                                    cq.spells = newSpells
                                end
                            end

                            -- Update baseline to current rotation
                            snapshotBaseline(cq)

                            -- Through Changed, so the removal lands on Undo like any list edit.
                            local PL = LibStub("JustAC-PriorityList", true)
                            if PL and PL.Changed then
                                PL.Changed(addon)
                            else
                                InvalidateRotationCache()
                                CustomQueue.UpdateCustomQueueOptions(addon)
                                addon:ForceUpdateAll()
                            end
                        end,
                    },
                    -- The add button belongs to YOUR list: on the read-only previews there
                    -- is nothing to add to.
                    priorityAdd = (function()
                        local add = SpellLists.AddButton(addon, "custom", 30)
                        add.hidden = function() return NotCustomTab(addon) end
                        return add
                    end)(),
                },
            },
        },
    }
end

function CustomQueue.UpdateCustomQueueOptions(addon)
    if not (addon and addon.optionsTable) then return end
    local profile = addon:GetProfile()
    local PriorityList = LibStub("JustAC-PriorityList", true)
    local cq = CurrentList(profile)
    -- A list made before upkeep abilities were excluded still carries them, and they stall
    -- the queue. Repair it here, once, and tell the player why their list got shorter.
    if cq and cq.enabled and PriorityList and PriorityList.PruneUpkeep then
        local dropped = PriorityList.PruneUpkeep(addon)
        if dropped > 0 and addon.Print then
            addon:Print(string.format(L["Upkeep Pruned"], dropped))
        end
    end

    if AceConfigRegistry then
        AceConfigRegistry:NotifyChange("JustAssistedCombat")
    end
end

--- Check if rotation has changed and print a one-time chat notification.
--- Called on spec load / combat exit. Only notifies once per session per spec.
local notifiedSpecs = {}
function CustomQueue.CheckStaleNotification(addon)
    local specKey = ListKey()
    if not specKey or notifiedSpecs[specKey] then return end

    local profile = addon and addon.db and addon.db.profile
    if not profile or not profile.customQueue then return end
    local cq = profile.customQueue[specKey]
    if not cq or not cq.enabled or not cq.baseline then return end

    local added, removed = DiffRotation(addon, specKey)
    if not added and not removed then return end

    notifiedSpecs[specKey] = true
    local msg = BuildStaleWarning(added, removed)
    if msg and addon.Print then
        addon:Print(L["Custom Queue Stale Chat"] .. " " .. msg)
    end
end

--- Ensure custom queue data exists for the current spec.
--- Default state is disabled; snapshot only when explicitly enabled.
--- Called on spec change alongside the gap-closer init.
function CustomQueue.EnsureInitialized(addon)
    local specKey = ListKey()
    if not specKey then return end

    local profile = addon and addon.db and addon.db.profile
    if not profile then return end
    if not profile.customQueue then profile.customQueue = {} end
    -- Before the empty default below: a tree without a list starts from your last one.
    if SpellDB and SpellDB.EnsureCustomList then SpellDB.EnsureCustomList(profile) end

    local cq = profile.customQueue[specKey]
    if not cq then
        profile.customQueue[specKey] = {
            enabled = false,
            spells = {},
        }
        cq = profile.customQueue[specKey]
    end

    -- Default off for existing profiles that don't have this flag yet.
    if cq.enabled == nil then
        cq.enabled = false
    end

    -- Backfill spell list if user previously enabled custom queue but has no snapshot.
    if cq.enabled and (not cq.spells or #cq.spells == 0) then
        SnapshotRotation(addon, specKey)
        InvalidateRotationCache()
    end
end

