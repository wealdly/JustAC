-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Talent Guide - WoW Forever only. With a talent point to spend and the talent window
-- open, the next talent of the class's levelling order gets the proc
-- glow, and its tooltip says why. A suggestion only: nothing here spends, stages or changes a
-- talent, and the order bends to what the player took (NextPick).
--
-- The talent window is the game's own load-on-demand frame. Nothing is written to it or to its
-- buttons: the glow lives on one frame of ours parented to the button, the reads go to C_Traits,
-- and the refresh and tooltip signals are the ones the game publishes for addons (EventRegistry).
local TalentGuide = LibStub:NewLibrary("JustAC-TalentGuide", 1)
if not TalentGuide then return end

local ipairs, pcall, type, wipe = ipairs, pcall, type, wipe

--- A step's talents: the one the order names, then the ones a player may take instead.
local function StepOptions(step)
    local options = { step[1] }
    if step.alt then
        for _, alt in ipairs(step.alt) do options[#options + 1] = alt end
    end
    return options
end

--- The step's talent the player holds ranks in, and how many: the first with all it asks for,
--- else the one with the most. nil, 0 when none is held.
local function HeldTalent(options, left, need)
    local held, most = nil, 0
    for _, node in ipairs(options) do
        local have = left[node]
        if have >= need then return node, have end
        if have > most then held, most = node, have end
    end
    return held, most
end

--- The build the player's talents are closest to; nil when they took none that a build asks for,
--- false when one cannot be read. The most points shared wins, but one point is not evidence (a cat druid
--- with a spare point in Ferocity is no tank): builds within one point of the most count as level,
--- and the one that asks for the talents soonest wins. The point it lacks counts as asked for last,
--- so a build's own first points always lead to it.
---   byTree      tree -> its steps, as in NextPick
---   trees       the trees to compare, the class default first
---   read(node)  as in NextPick
function TalentGuide.Closest(byTree, trees, read)
    local sharedBy, latenessBy, most = {}, {}, 0
    for _, tree in ipairs(trees) do
        local left, asked, shared, lateness = {}, 0, 0, 0
        for _, step in ipairs(byTree[tree]) do
            local need, options = step[2], StepOptions(step)
            for _, node in ipairs(options) do
                if left[node] == nil then
                    local ranks = read(node)
                    if ranks == nil then return false end
                    left[node] = ranks or 0
                end
            end
            local node, have = HeldTalent(options, left, need)
            if node then
                have = math.min(have, need)
                left[node] = left[node] - have
                shared = shared + have
                for i = 1, have do lateness = lateness + asked + i end
            end
            asked = asked + need
        end
        sharedBy[tree], latenessBy[tree], most = shared, lateness, math.max(most, shared)
    end
    local best, bestLateness
    for _, tree in ipairs(trees) do
        local lacks = most - sharedBy[tree]
        if sharedBy[tree] > 0 and lacks <= 1 then
            local lateness = latenessBy[tree] + lacks * most
            if not best or lateness < bestLateness
                or (lateness == bestLateness and sharedBy[tree] > sharedBy[best]) then
                best, bestLateness = tree, lateness
            end
        end
    end
    return best
end

--- The next key talent after a step: the first single-rank talent the order still wants, which is
--- what the ranks before it build up to. nil when none is left. read(node) -> ranks, most ranks.
function TalentGuide.KeyTalent(order, step, read)
    local after = false
    for _, s in ipairs(order) do
        if after and not s.opt then
            local ranks, most = read(s[1])
            local held = ranks ~= 0
            for _, alt in ipairs(s.alt or {}) do held = held or (read(alt) or 0) > 0 end
            if not held and most == 1 then return s[1] end
        end
        if s == step then after = true end
    end
    return nil
end

--- The step to take next, or nil when there is none (or a read failed: unknown stays unknown).
---   order       the tree's steps: { node, ranks, opt = bool, alt = { nodes } }
---   read(node)  -> ranks the player has in it, whether the game lets them buy one now;
---               nil ranks when the node cannot be read, false when the game no longer has it
---   spentTotal  every talent point the player has spent, in any tree
--- Returns node, step, others: the talent to highlight, the step it belongs to, and the step's
--- other talents that can be bought instead (empty once the step is started: one or the other,
--- never a mix).
---
--- The order is a checklist. Each step takes its ranks from what the player holds in its talent
--- or in one of its alternatives, so a step is done whichever of them was taken. Points the
--- order never asked for are the player's own: they come out of the optional steps, last first.
--- The answer is the first open step with a talent the game says can be bought. A talent the
--- game no longer has (a hotfix can remove one before the client's tables say so) drops out of
--- its step, and a step left with none is passed over; the rest of the order still stands.
function TalentGuide.NextPick(order, read, spentTotal)
    local left, canBuy = {}, {}
    local function Left(node)
        if left[node] == nil then
            local ranks, buy = read(node)
            if ranks == false then
                left[node] = false
                return false
            end
            if type(ranks) ~= "number" then return nil end
            left[node], canBuy[node] = ranks, buy == true
        end
        return left[node]
    end

    local open, used = {}, 0
    for _, step in ipairs(order) do
        local need = step[2]
        local options = {}
        for _, node in ipairs(StepOptions(step)) do
            local have = Left(node)
            if have == nil then return nil end
            if have then options[#options + 1] = node end
        end
        local started, most = HeldTalent(options, left, need)
        if #options == 0 then
            -- every talent of the step is gone: nothing to take, nothing counted
        elseif most >= need then
            left[started] = left[started] - need
            used = used + need
        else
            if started then
                left[started] = 0
                used = used + most
            end
            open[#open + 1] = { step = step, options = options, started = started, missing = need - most }
        end
    end

    local extra = spentTotal - used
    for i = #open, 1, -1 do
        if extra <= 0 then break end
        if open[i].step.opt then
            extra = extra - open[i].missing
            open[i].dropped = true
        end
    end

    for _, o in ipairs(open) do
        if not o.dropped then
            if o.started and canBuy[o.started] then return o.started, o.step, {} end
            -- A step already begun is finished in the talent begun, never in an alternative.
            local pick, others
            for _, node in ipairs(o.started and {} or o.options) do
                if canBuy[node] then
                    if not pick then
                        pick, others = node, {}
                    else
                        others[#others + 1] = node
                    end
                end
            end
            if pick then return pick, o.step, others end
        end
    end
    return nil
end

local SpellDB = LibStub("JustAC-SpellDB", true)
if not (SpellDB and SpellDB.IsForever and SpellDB.IsForever()) then return end

local TALENT_ADDON = "Blizzard_PlayerSpells"

local events = CreateFrame("Frame")
local holder          -- our one glow frame, parented to the highlighted talent button
local otherHolders = {} -- our outline frames, one per talent that may be taken instead
local pickNode
local pickWhy           -- what its tooltip explains (FindPick)
local pickOthers = {}   -- the talents outlined now
local refreshQueued = false
local hooked = false   -- the talent window's signals are registered
local nodeRanks, nodeCanBuy, nodeMost = {}, {}, {}   -- the talents read last, refilled by ReadNodes
local nodeListed, nodeHidden = {}, {}  -- talents the trees list; those of them the game hides
local buildMenu        -- our Leveling Build dropdown in the talent window's footer
-- Where it sits: its label's left edge from the window's bottom left corner, level with the
-- Apply Changes button (22 tall, 8 above the bottom).
local BUILD_MENU_X, BUILD_MENU_Y, BUILD_MENU_WIDTH = 60, 19, 170

local function Profile()
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    return BAPI and BAPI.GetProfile and BAPI.GetProfile()
end

--- This character's own saved table, or nil before the saved data is loaded.
local function CharData()
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    local addon = BAPI and BAPI.GetAddon and BAPI.GetAddon()
    return addon and addon.db and addon.db.char or nil
end

local function Enabled()
    local profile = Profile()
    return profile ~= nil and profile.highlightNextTalent == true
end
TalentGuide.IsEnabled = Enabled

local function TalentsFrame()
    local frame = PlayerSpellsFrame and PlayerSpellsFrame.TalentsFrame
    if frame and frame.GetConfigID and frame.GetTalentButtonByNodeID then return frame end
    return nil
end

--- Our frame over a talent button: parented to it, never written into it.
local function CoverButton(frame, button)
    frame:SetParent(button)
    frame:ClearAllPoints()
    frame:SetAllPoints(button)
    frame:SetFrameLevel(button:GetFrameLevel() + 1)
    frame.cachedIconSize = button:GetWidth()
    frame:Show()
end

--- Outline the talents that may be taken instead of the highlighted one (the queue's quieter
--- marching outline), and clear the outlines no longer wanted.
local function OutlineOthers(frame, others)
    local UIAnimations = LibStub("JustAC-UIAnimations", true)
    local canOutline = UIAnimations and UIAnimations.StartAssistedGlow and UIAnimations.StopAssistedGlow
    wipe(pickOthers)
    local used = 0
    if frame and canOutline then
        for _, node in ipairs(others) do
            local button = frame:GetTalentButtonByNodeID(node)
            if button then
                used = used + 1
                otherHolders[used] = otherHolders[used] or CreateFrame("Frame")
                CoverButton(otherHolders[used], button)
                UIAnimations.StartAssistedGlow(otherHolders[used], true)
                pickOthers[#pickOthers + 1] = node
            end
        end
    end
    for i = used + 1, #otherHolders do
        if canOutline then UIAnimations.StopAssistedGlow(otherHolders[i]) end
        otherHolders[i]:Hide()
    end
end

local function HideGlow()
    if not pickNode then return end
    pickNode, pickWhy = nil, nil
    local UIAnimations = LibStub("JustAC-UIAnimations", true)
    if UIAnimations and UIAnimations.HideProcGlow then UIAnimations.HideProcGlow(holder) end
    holder:Hide()
    OutlineOthers(nil, {})
end

--- Read every talent of the config once into nodeRanks / nodeCanBuy. Returns the points spent in
--- all of them, or nil when the config cannot be read. A node that cannot be read stays absent.
local function ReadNodes(configID)
    wipe(nodeRanks)
    wipe(nodeCanBuy)
    wipe(nodeMost)
    wipe(nodeListed)
    wipe(nodeHidden)
    local okInfo, info = pcall(C_Traits.GetConfigInfo, configID)
    if not okInfo or type(info) ~= "table" or type(info.treeIDs) ~= "table" then return nil end
    local total = 0
    for _, treeID in ipairs(info.treeIDs) do
        local okNodes, nodeIDs = pcall(C_Traits.GetTreeNodes, treeID)
        if not okNodes or type(nodeIDs) ~= "table" then return nil end
        for _, nodeID in ipairs(nodeIDs) do
            local okNode, node = pcall(C_Traits.GetNodeInfo, configID, nodeID)
            nodeListed[nodeID] = true
            if okNode and type(node) == "table" and node.isVisible == false then
                nodeHidden[nodeID] = true
            elseif okNode and type(node) == "table" and type(node.ranksPurchased) == "number" then
                nodeRanks[nodeID] = node.ranksPurchased
                nodeCanBuy[nodeID] = node.canPurchaseRank == true
                nodeMost[nodeID] = node.maxRanks
                total = total + node.ranksPurchased
            end
        end
    end
    return total
end

--- For NextPick: a talent's ranks and whether one can be bought now; false for one the game no
--- longer has (its trees do not list it, or list it as not visible); nil for one that is listed
--- but could not be read. Only after ReadNodes read every tree.
local function ReadNode(nodeID)
    if nodeHidden[nodeID] or not nodeListed[nodeID] then return false end
    return nodeRanks[nodeID], nodeCanBuy[nodeID]
end
TalentGuide._ReadNodes, TalentGuide._ReadNode = ReadNodes, ReadNode   -- tests

--- A class's trees with a build: the default first, then by name.
local function BuildTrees(byTree)
    local trees = {}
    for tree, order in pairs(byTree) do
        if type(order) == "table" and tree ~= byTree.default then trees[#trees + 1] = tree end
    end
    table.sort(trees)
    table.insert(trees, 1, byTree.default)
    return trees
end

--- The player's own talents as the window shows them now, or nil: another player's talents, the
--- inactive talent set, or nothing loaded yet.
local function ViewedConfig(frame)
    if frame.IsInspecting and frame:IsInspecting() then return nil end
    if frame.IsActiveTabSelected and not frame:IsActiveTabSelected() then return nil end
    local configID = frame:GetConfigID()
    if type(configID) ~= "number" then return nil end
    return configID
end

--- The build a character starts on when the player picked none: the closest to the talents they
--- have, else the class default. Settled once, the first time the talent window shows their talents
--- with the highlight on, and never changed after that (a respec costs gold); until then it is
--- worked out each time asked. The window's own talents come first: a new character may have no
--- active config yet.
local function StartingBuild(byTree)
    local char = CharData()
    local kept = char and char.talentBuild
    if type(kept) == "string" and type(byTree[kept]) == "table" then return kept end
    if not (C_ClassTalents and C_ClassTalents.GetActiveConfigID and C_Traits) then return byTree.default end
    local frame = TalentsFrame()
    local visible = frame and frame:IsVisible()
    local configID = visible and ViewedConfig(frame) or nil
    if not configID then
        local ok, active = pcall(C_ClassTalents.GetActiveConfigID)
        configID = ok and active or nil
    end
    -- No talent readable at all is a config still loading, not a character without talents.
    if not (configID and ReadNodes(configID) and next(nodeRanks)) then return byTree.default end
    local closest = TalentGuide.Closest(byTree, BuildTrees(byTree), ReadNode)
    if closest == false then return byTree.default end
    local tree = closest or byTree.default
    if char and Enabled() and visible then char.talentBuild = tree end
    return tree
end

--- The class's levelling builds: the class token, its table of orders by tree (with `default`
--- naming one), the tree of the build followed and why that one: "chosen" (the player's Leveling
--- Build), else "default" or "closest" (StartingBuild). nil when the class has none.
--- It never follows the list the queue runs, which changes with form and gear.
local function ClassBuilds()
    local orders = SpellDB.TALENT_ORDERS
    local _, class = UnitClass("player")
    local byTree = orders and class and orders[class]
    if not byTree then return nil end
    local profile = Profile()
    local chosen = profile and type(profile.talentBuild) == "table" and profile.talentBuild[class]
    if type(chosen) == "string" and type(byTree[chosen]) == "table" then return class, byTree, chosen, "chosen" end
    local tree = StartingBuild(byTree)
    return class, byTree, tree, tree == byTree.default and "default" or "closest"
end

--- For the Leveling Build option: the class token, the trees it has a build for (default
--- first, then by name), the tree followed now and why (ClassBuilds). nil when the class has none.
function TalentGuide.Builds()
    local class, byTree, current, how = ClassBuilds()
    if not class then return nil end
    return class, BuildTrees(byTree), current, how
end

--- The order followed, the tree it is for and why that one, or nil.
local function CurrentOrder()
    local class, byTree, tree, how = ClassBuilds()
    if not class then return nil end
    return byTree[tree], tree, how
end

--- How each build plays, one plain line each, for the Leveling Build tooltips. Built on first
--- use: the locale is not needed before a tooltip is.
local buildStyles
local function BuildStyles()
    if buildStyles then return buildStyles end
    local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
    buildStyles = {
        WARRIOR = { arms = L["Talent Build Warrior Arms"], fury = L["Talent Build Warrior Fury"],
                    protection = L["Talent Build Warrior Protection"] },
        PALADIN = { retribution = L["Talent Build Paladin Retribution"],
                    protection = L["Talent Build Paladin Protection"], holy = L["Talent Build Paladin Holy"] },
        DRUID = { feral = L["Talent Build Druid Feral"], balance = L["Talent Build Druid Balance"],
                  feral_bear = L["Talent Build Druid Feral Bear"], restoration = L["Talent Build Druid Restoration"] },
        PRIEST = { shadow = L["Talent Build Priest Shadow"], holy = L["Talent Build Priest Holy"] },
        SHAMAN = { enhancement = L["Talent Build Shaman Enhancement"], elemental = L["Talent Build Shaman Elemental"],
                   restoration = L["Talent Build Shaman Restoration"] },
        MAGE = { frost = L["Talent Build Mage Frost"], fire = L["Talent Build Mage Fire"] },
        ROGUE = { combat = L["Talent Build Rogue Combat"], assassination = L["Talent Build Rogue Assassination"] },
        HUNTER = { beast_mastery = L["Talent Build Hunter Beast Mastery"],
                   marksmanship = L["Talent Build Hunter Marksmanship"] },
        WARLOCK = { affliction = L["Talent Build Warlock Affliction"], demonology = L["Talent Build Warlock Demonology"] },
    }
    return buildStyles
end

--- How a build plays, or nil when it has no line.
function TalentGuide.BuildStyle(class, tree)
    local styles = BuildStyles()[class]
    return styles and styles[tree] or nil
end

--- tree key -> the name shown for the build: the game's own name for the talent tree. The bear
--- build shares the Feral tree, so the game has no name for it.
function TalentGuide.BuildNames()
    local names = {}
    local RI = LibStub("JustAC-RotationImport", true)
    local styles = RI and RI.PlayStyleChoices and RI.PlayStyleChoices()
    for _, choice in ipairs(styles and styles.choices or {}) do names[choice.key] = choice.name end
    names.feral_bear = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")["Talent Build Name Feral Bear"]
    return names
end

--- The Leveling Build menu: one entry per build, its tooltip saying how the build plays.
local function BuildMenuEntries(_, root)
    local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
    local class, trees = TalentGuide.Builds()
    if not class then return end
    local names = TalentGuide.BuildNames()
    local function isChosen(tree)
        local _, _, current = TalentGuide.Builds()
        return current == tree
    end
    local function choose(tree)
        local profile = Profile()
        if not profile then return end
        if type(profile.talentBuild) ~= "table" then profile.talentBuild = {} end
        profile.talentBuild[class] = tree
        TalentGuide.Refresh()
        local registry = LibStub("AceConfigRegistry-3.0", true)
        if registry then registry:NotifyChange("JustAssistedCombat") end
    end
    for _, tree in ipairs(trees) do
        local radio = root:CreateRadio(names[tree] or tree, isChosen, choose, tree)
        radio:SetTooltip(function(tooltip, description)
            GameTooltip_SetTitle(tooltip, MenuUtil.GetElementText(description))
            local style = TalentGuide.BuildStyle(class, tree)
            if style then GameTooltip_AddNormalLine(tooltip, style, true) end
            local stats = TalentGuide.StatLine(class, tree)
            if stats then GameTooltip_AddNormalLine(tooltip, L["Stat Priority Line"]:format(stats), true) end
            GameTooltip_AddHighlightLine(tooltip, L["Leveling Build desc"], true)
        end)
    end
end

--- Show our Leveling Build dropdown in the talent window's footer, left of Apply Changes, while
--- the highlight is on, the class has more than one build and the player's own talents are shown.
--- It is the Leveling Build option itself. Our own frame, made on first need; nothing of the
--- window's is changed.
local function UpdateBuildMenu(frame)
    local class, trees = TalentGuide.Builds()
    local show = class ~= nil and #trees > 1 and Enabled() and ViewedConfig(frame) ~= nil
    if not buildMenu then
        if not show then return end
        local ok, dropdown = pcall(CreateFrame, "DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
        if not (ok and dropdown and dropdown.SetupMenu and dropdown.GenerateMenu) then return end
        buildMenu = dropdown
        local apply = frame.ApplyButton
        dropdown:SetFrameLevel((apply and apply:GetFrameLevel()) or (frame:GetFrameLevel() + 10))
        local label = dropdown:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
        label:SetPoint("LEFT", frame, "BOTTOMLEFT", BUILD_MENU_X, BUILD_MENU_Y)
        label:SetText(LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")["Leveling Build"])
        dropdown:SetWidth(BUILD_MENU_WIDTH)
        dropdown:SetPoint("LEFT", label, "RIGHT", 8, 0)
        dropdown:SetupMenu(BuildMenuEntries)
    end
    buildMenu:SetShown(show)
    if show then buildMenu:GenerateMenu() end   -- the text follows a change made in the options
end

--- For KeyTalent: a talent's ranks and the most it can have. Only after ReadNodes.
local function ReadMost(node) return nodeRanks[node], nodeMost[node] end

--- The talent button to highlight now, with its node, what its tooltip explains and the talents
--- that may be taken instead; nil when there is none.
local function FindPick()
    local frame = TalentsFrame()
    if not (frame and frame:IsVisible() and Enabled() and C_Traits and C_Traits.GetNodeInfo) then return nil end
    local order, tree, how = CurrentOrder()
    local configID = order and ViewedConfig(frame)
    local spent = configID and ReadNodes(configID)
    if not spent then return nil end
    local node, step, others = TalentGuide.NextPick(order, ReadNode, spent)
    local button = node and frame:GetTalentButtonByNodeID(node)
    if not button then return nil end
    local why = { tree = tree, how = how, step = step, key = TalentGuide.KeyTalent(order, step, ReadMost) }
    return button, node, why, others, frame
end

local function Refresh()
    refreshQueued = false
    local window = TalentsFrame()
    if window then UpdateBuildMenu(window) end
    local button, node, why, others, frame = FindPick()
    local UIAnimations = LibStub("JustAC-UIAnimations", true)
    if not (button and UIAnimations and UIAnimations.ShowProcGlow) then
        HideGlow()
        return
    end
    holder = holder or CreateFrame("Frame")
    CoverButton(holder, button)
    UIAnimations.ShowProcGlow(holder, true)
    pickNode, pickWhy = node, why
    OutlineOthers(frame, others)
end

--- Refresh on the next frame, once, and only while the talent window is on screen (opening it
--- refreshes anyway).
local function QueueRefresh()
    if refreshQueued then return end
    local frame = TalentsFrame()
    if not (frame and frame:IsVisible()) then return end
    refreshQueued = true
    C_Timer.After(0, Refresh)
end

--- Every gate between the option and the glow, as text lines (/jac inspect talents). Runs one
--- refresh so the answer is for now; reads only.
function TalentGuide.Describe()
    local out = {}
    local function add(fmt, ...) out[#out + 1] = fmt:format(...) end
    local function str(v) return tostring(v) end
    local profile = Profile()
    add("option: %s (enabled %s), hooked: %s, talent addon loaded: %s", str(profile and profile.highlightNextTalent),
        str(Enabled()), str(hooked), str(C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded(TALENT_ADDON)))
    local _, class = UnitClass("player")
    local order, tree, how = CurrentOrder()
    add("class: %s level %s, order: %s", str(class), str(UnitLevel("player")),
        order and ("%s (%s), %d steps"):format(str(tree), str(how), #order) or "none")
    local frame = TalentsFrame()
    add("window: PlayerSpellsFrame %s, talents frame %s, visible %s", str(PlayerSpellsFrame ~= nil),
        str(frame ~= nil), str(frame and frame:IsVisible()))
    if not frame then return out end
    local configID = ViewedConfig(frame)
    add("config: %s (frame says %s, inspecting %s, active tab %s)", str(configID), str(frame:GetConfigID()),
        str(frame.IsInspecting and frame:IsInspecting()), str(frame.IsActiveTabSelected and frame:IsActiveTabSelected()))
    if not configID then return out end
    local spent = ReadNodes(configID)
    local read, buyable = 0, 0
    for node in pairs(nodeRanks) do
        read = read + 1
        if nodeCanBuy[node] then buyable = buyable + 1 end
    end
    add("talents: %d read, %s points spent, %d can be bought now", read, str(spent), buyable)
    if not (order and spent) then return out end
    for i = 1, #order do
        local step = order[i]
        local parts = {}
        for _, node in ipairs(StepOptions(step)) do
            parts[#parts + 1] = ("%d has %s buy %s"):format(node, str(nodeRanks[node]), str(nodeCanBuy[node]))
        end
        local done = (nodeRanks[step[1]] or 0) >= step[2]
        if not done or i <= 3 then
            add("  step %d needs %d%s: %s", i, step[2], step.opt and " (optional)" or "", table.concat(parts, " | "))
            if not done and #out > 12 then break end
        end
    end
    local node, _, others = TalentGuide.NextPick(order, ReadNode, spent)
    add("may be taken instead: %s", others and #others > 0 and table.concat(others, ", ") or "none")
    local button = node and frame:GetTalentButtonByNodeID(node)
    add("pick: node %s, button %s (visible %s, width %s)", str(node), str(button ~= nil),
        str(button and button:IsVisible()), str(button and button:GetWidth()))
    local ok, err = pcall(Refresh)
    add("refresh: %s, glow frame %s (shown %s, on the button %s), highlighted node %s", ok and "ok" or str(err),
        str(holder ~= nil), str(holder and holder:IsVisible()), str(holder and button and holder:GetParent() == button),
        str(pickNode))
    return out
end

--- The game's own name for a talent, from its button; nil when it has none on screen.
local function TalentName(frame, node)
    local button = frame:GetTalentButtonByNodeID(node)
    if not (button and button.GetSpellID) then return nil end
    local ok, spellID = pcall(button.GetSpellID, button)
    if not ok or type(spellID) ~= "number" then return nil end
    local okName, name = pcall(C_Spell.GetSpellName, spellID)
    if okName and type(name) == "string" then return name end
    return nil
end

--- Why a talent is highlighted: the build it is next in, how that build was picked, the key talent
--- coming up, and whether the build can do without it.
local function WhyLines(frame, why)
    local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
    local lines = { L["Talent Guide Next"]:format(TalentGuide.BuildNames()[why.tree] or why.tree) }
    if why.how == "chosen" then
        lines[#lines + 1] = L["Talent Guide Chosen"]
    elseif why.how == "closest" then
        lines[#lines + 1] = L["Talent Guide Closest"]
    else
        lines[#lines + 1] = L["Talent Guide Default"]
    end
    local key = why.key and TalentName(frame, why.key)
    if key then lines[#lines + 1] = L["Talent Guide Key"]:format(key) end
    if why.step.opt then lines[#lines + 1] = L["Talent Guide Optional"] end
    return lines
end
TalentGuide._WhyLines = WhyLines   -- tests

--- The lines to add to a talent's tooltip: for the highlighted talent, why it is highlighted and
--- what may be taken instead; for an outlined one, what it stands in for.
local function TooltipLines(frame, node)
    local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
    if node == pickNode then
        local lines, others = WhyLines(frame, pickWhy), {}
        for _, option in ipairs(pickOthers) do others[#others + 1] = TalentName(frame, option) end
        if #others > 0 then
            lines[#lines + 1] = L["Talent Guide Alternative"]:format(table.concat(others, ", "))
        end
        return lines, true
    end
    for _, option in ipairs(pickOthers) do
        if option == node then
            local name = TalentName(frame, pickNode)
            return name and { L["Talent Guide Alternative To"]:format(name) } or nil
        end
    end
    return nil
end

local function OnTooltip(_, button, tooltip)
    if not (pickNode and button and tooltip and button.GetNodeID) then return end
    local frame = TalentsFrame()
    if not frame then return end
    local ok, node = pcall(button.GetNodeID, button)
    if not ok or type(node) ~= "number" then return end
    local lines, isPick = TooltipLines(frame, node)
    if not lines then return end
    tooltip:AddLine(" ")
    for i, line in ipairs(lines) do
        local color = (isPick and i == 1) and GREEN_FONT_COLOR or HIGHLIGHT_FONT_COLOR
        tooltip:AddLine(line, color.r, color.g, color.b, true)
    end
    tooltip:Show()
end

local function HookTalentWindow()
    local frame = TalentsFrame()
    if not (frame and EventRegistry and EventRegistry.RegisterCallback) then return end
    events:UnregisterEvent("ADDON_LOADED")
    hooked = true
    EventRegistry:RegisterCallback("TalentFrameBase.ButtonsUpdated", QueueRefresh, TalentGuide)
    EventRegistry:RegisterCallback("TalentFrameBase.ConfigUpdated", QueueRefresh, TalentGuide)
    EventRegistry:RegisterCallback("TalentDisplay.TooltipCreated", OnTooltip, TalentGuide)
    frame:HookScript("OnShow", QueueRefresh)
    frame:HookScript("OnHide", HideGlow)
    events:RegisterEvent("PLAYER_LEVEL_UP")
    for _, event in ipairs({ "TRAIT_CONFIG_UPDATED", "TRAIT_NODE_CHANGED", "TRAIT_TREE_CURRENCY_INFO_UPDATED" }) do
        pcall(events.RegisterEvent, events, event)
    end
    QueueRefresh()
end

-- Stat priority on the character sheet: a small rank beside each primary attribute the followed
-- build wants, best first, and a line in that row's tooltip. Our own text parented to the rows;
-- the rows themselves are not changed.

local STAT_INDEX = { STRENGTH = 1, AGILITY = 2, STAMINA = 3, INTELLECT = 4, SPIRIT = 5 }   -- UnitStat order
local statMarks = setmetatable({}, { __mode = "k" })   -- stat row -> our marker frame
local marksQueued = false

--- The game's own names for a build's attributes, best first, two that share a rank joined
--- by "=" ("Agility > Strength"), or nil.
function TalentGuide.StatLine(class, tree)
    local byTree = SpellDB.TALENT_ORDERS and SpellDB.TALENT_ORDERS[class]
    local order = byTree and byTree[tree]
    local stats = type(order) == "table" and order.stats
    if type(stats) ~= "table" or #stats == 0 then return nil end
    local ranks = {}
    for _, group in ipairs(stats) do
        local names = {}
        for _, stat in ipairs(group) do
            names[#names + 1] = _G["SPELL_STAT" .. (STAT_INDEX[stat] or 0) .. "_NAME"] or stat
        end
        ranks[#ranks + 1] = table.concat(names, " = ")
    end
    return table.concat(ranks, " > ")
end

--- The followed build's attributes by rank ({ AGILITY = 1, ... }) and how many it ranks; nil
--- while the highlight is off or the build ranks none.
local function StatRanks()
    if not Enabled() then return nil end
    local order = CurrentOrder()
    local stats = order and order.stats
    if type(stats) ~= "table" or #stats == 0 then return nil end
    local ranks = {}
    for i, group in ipairs(stats) do
        for _, stat in ipairs(group) do ranks[stat] = i end
    end
    return ranks, #stats
end

--- The rank of the attribute a stat row shows for the player, or nil.
local function RowRank(row, ranks)
    if not row.GetElementData then return nil end
    local ok, data = pcall(row.GetElementData, row)
    if not ok or type(data) ~= "table" or data.isHeader or data.unit ~= "player" then return nil end
    return ranks[data.name]
end

local function OnStatEnter(row)
    local ranks, count = StatRanks()
    local rank = ranks and RowRank(row, ranks)
    if not (rank and GameTooltip and GameTooltip:IsOwned(row)) then return end
    local L = LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat")
    local _, _, tree = ClassBuilds()
    local name = TalentGuide.BuildNames()[tree] or tree
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine(L["Stat Priority Tooltip"]:format(name, rank, count), HIGHLIGHT_FONT_COLOR.r,
        HIGHLIGHT_FONT_COLOR.g, HIGHLIGHT_FONT_COLOR.b, true)
    GameTooltip:Show()
end

local function MarkRow(row, ranks)
    local rank = ranks and RowRank(row, ranks)
    local mark = statMarks[row]
    if not (rank and row.Label) then
        if mark then mark:Hide() end
        return
    end
    if not mark then
        mark = CreateFrame("Frame", nil, row)
        mark:SetSize(1, 1)
        mark.text = mark:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        mark.text:SetPoint("LEFT", row.Label, "RIGHT", 4, 0)
        mark.text:SetAlpha(0.7)
        statMarks[row] = mark
        row:HookScript("OnEnter", OnStatEnter)
    end
    mark.text:SetText(("(%d)"):format(rank))
    mark:Show()
end

local function MarkStats()
    marksQueued = false
    local pane = CharacterStatsPaneScrollBox
    local box = pane and pane.ScrollBox
    if not (box and box.ForEachFrame) then return end
    local ranks = StatRanks()
    pcall(box.ForEachFrame, box, function(row) MarkRow(row, ranks) end)
end

local function QueueMarks()
    if marksQueued then return end
    marksQueued = true
    C_Timer.After(0, MarkStats)
end

--- The option or the build chosen changed: the talent window and the character sheet follow.
TalentGuide.Refresh = function()
    QueueRefresh()
    QueueMarks()
end

--- Follow the character sheet's stat list: when it is rebuilt and when its rows are laid out
--- again (scrolling reuses them).
local function HookStatsPane()
    local pane = CharacterStatsPaneScrollBox
    local box = pane and pane.ScrollBox
    if not (box and pane.UpdateStats) then return end
    hooksecurefunc(pane, "UpdateStats", QueueMarks)
    if box.RegisterCallback and ScrollBoxListMixin and ScrollBoxListMixin.Event then
        box:RegisterCallback(ScrollBoxListMixin.Event.OnUpdate, QueueMarks, TalentGuide)
    end
end

-- The talent window loads on demand. ADDON_LOADED stays registered until the hook lands, so a
-- window that was not ready on its own load event is caught on a later one.
events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        HookStatsPane()
    elseif event ~= "ADDON_LOADED" then
        QueueRefresh()
    else
        HookTalentWindow()
    end
end)
events:RegisterEvent("ADDON_LOADED")
events:RegisterEvent("PLAYER_LOGIN")
HookTalentWindow()
