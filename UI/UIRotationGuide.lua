-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Rotation Guide - WoW Forever only. A window to read, not a queue: for each talent tree,
-- what to press for one enemy and for a pack, with when and why on hover. It follows the
-- character's level: what they know is the rotation, what a trainer can teach now and what comes
-- next are listed below it. It reads the spellbook and talents, never the fight, and changes
-- nothing: no setting, custom list or hidden ability touches it, nor it them.
--
-- The pages are data (Data/Forever/Guide.lua); the build checks their order against the queue's.
local RotationGuide = LibStub:NewLibrary("JustAC-UIRotationGuide", 1)
if not RotationGuide then return end

local ipairs, pcall, type = ipairs, pcall, type
local IsPlayerSpell = C_SpellBook.IsSpellKnown

local FRAME_NAME = "JustACRotationGuide"
local WIDTH, HEIGHT = 360, 480
local ROW_HEIGHT, ICON_SIZE, HEADER_HEIGHT = 28, 24, 24
local PAD = 12
local MAX_COMING_UP = 4
local REFRESH_DELAY = 0.3   -- the spellbook and level settle after their events
local QUESTION_MARK = 134400

local frame, chosenTree, shownTree, refreshQueued
local tabIndex = 1

local function Locale() return LibStub("AceLocale-3.0"):GetLocale("JustAssistedCombat") end

local function Profile()
    local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
    return BlizzardAPI and BlizzardAPI.GetProfile and BlizzardAPI.GetProfile() or nil
end

--- The guide of the player's class, or nil: Retail, or a class not written yet.
local function ClassGuide()
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local guides = SpellDB and SpellDB.ROTATION_GUIDE
    local _, class = UnitClass("player")
    return guides and class and guides[class] or nil
end

function RotationGuide.HasGuide() return ClassGuide() ~= nil end

--------------------------------------------------------------------------------
-- What the character knows
--------------------------------------------------------------------------------

--- Which of a spell's ranks the player knows: the index of the highest, or nil. A passive talent
--- has no spell to look for: its ranks taken are read from the talents.
local function KnownRank(spell)
    for i = #spell.ranks, 1, -1 do
        if IsPlayerSpell(spell.ranks[i][1]) then return i end
    end
    if #spell.ranks == 0 and spell.node and C_ClassTalents and C_Traits then
        local ok, configID = pcall(C_ClassTalents.GetActiveConfigID)
        if not (ok and configID) then return nil end
        local okNode, node = pcall(C_Traits.GetNodeInfo, configID, spell.node)
        if okNode and type(node) == "table" and type(node.ranksPurchased) == "number"
           and node.ranksPurchased > 0 then
            return 1
        end
    end
    return nil
end

--- The highest rank a trainer teaches at this level, or nil: a talent, or too low a level.
local function TrainableRank(spell, level)
    if spell.talent then return nil end
    for i = #spell.ranks, 1, -1 do
        if spell.ranks[i][2] <= level then return i end
    end
    return nil
end

--- Does the character have what this row is about? Its spell id when so.
local function RowSpell(page, row)
    if row.needs and not KnownRank(page.spells[row.needs]) then return nil end
    if row.from and not KnownRank(page.spells[row.from]) then return nil end
    if row.till and KnownRank(page.spells[row.till]) then return nil end
    if row.racial then
        for _, id in ipairs(row.racial) do
            if IsPlayerSpell(id) then return id end
        end
        return nil
    end
    for _, name in ipairs(row.spells) do
        local spell = page.spells[name]
        local rank = KnownRank(spell)
        if rank then return spell.ranks[rank][1], name end
    end
    return nil
end

--- Everything one page and tab show at this level, in order: { header = } or
--- { id, name, note, when, why, number, tip }. Pure of any frame, for tests.
function RotationGuide.Lines(page, tab, level)
    local L = Locale()
    local out, train, coming, listed = {}, {}, {}, {}

    -- A spell the player lacks, or has a lower rank of, belongs below the rotation, once.
    local function lacking(name, row)
        if listed[name] then return end
        listed[name] = true
        local spell = page.spells[name]
        local known, rank = KnownRank(spell), TrainableRank(spell, level)
        local first = spell.ranks[1]
        local id = first and first[1] or spell.spell
        if rank and (known or 0) < rank then
            -- A higher rank of a spell already in the rotation above needs no second explanation.
            train[#train + 1] = {
                id = spell.ranks[rank][1], name = name, when = not known and row.when or nil,
                why = not known and row.why or nil,
                note = known and L["Guide New Rank"]:format(rank) or L["Guide New Spell"],
                tip = known and L["Guide Train Rank Tip"] or spell.quest and L["Guide Quest Tip"]
                    or L["Guide Train Spell Tip"],
                at = known and 1 or 0,
            }
        elseif not known then
            local at = spell.talent or first[2]
            local note, tip
            if not spell.talent then
                note, tip = L["Guide At Level"]:format(at), L["Guide Next Tip"]:format(at)
            else
                note = at > level and L["Guide Talent At"]:format(at) or L["Guide Talent"]
                tip = L["Guide Talent Tip"]:format(at)
            end
            coming[#coming + 1] = { id = id, name = name, when = row.when, why = row.why,
                                    note = note, tip = tip, at = at }
        end
    end

    local function section(title, rows, numbered)
        local first = true
        for _, row in ipairs(rows) do
            local id, name = RowSpell(page, row)
            if id then
                if first then out[#out + 1], first = { header = title }, false end
                out[#out + 1] = { id = id, name = name, note = row.note, when = row.when,
                                  why = row.why }
                if numbered then
                    numbered = numbered + 1
                    out[#out].number = numbered - 1
                end
            end
            -- What the row still waits for: a better choice than the one known, or a talent.
            for _, option in ipairs(row.spells or {}) do
                if not (row.till and KnownRank(page.spells[row.till])) then lacking(option, row) end
                if option == name then break end
            end
            if row.needs then lacking(row.needs, row) end
        end
    end
    section(L["Guide Before"], page.before)
    section(L["Guide Fight"], tab.fight, 1)

    local function byLevel(a, b)
        if a.at ~= b.at then return a.at < b.at end
        return a.name < b.name
    end
    table.sort(train, byLevel)
    table.sort(coming, byLevel)
    if #train > 0 then
        out[#out + 1] = { header = L["Guide Train"] }
        for _, line in ipairs(train) do out[#out + 1] = line end
    end
    if #coming > 0 then
        out[#out + 1] = { header = L["Guide Next"] }
        for i = 1, math.min(#coming, MAX_COMING_UP) do out[#out + 1] = coming[i] end
    end
    return out
end

--- The page's line for this level: the last one reached.
function RotationGuide.LevelLine(page, level)
    local text
    for _, step in ipairs(page.levels) do
        if step[1] <= level then text = step[2] end
    end
    return text
end

--------------------------------------------------------------------------------
-- The window
--------------------------------------------------------------------------------

--- The tree to open on: the one picked in this window, else the one the talents are in.
local function CurrentTree(guide)
    if chosenTree and guide[chosenTree] then return chosenTree end
    local RotationImport = LibStub("JustAC-RotationImport", true)
    local tree = RotationImport and RotationImport.GetTalentTree and RotationImport.GetTalentTree()
    return tree and guide[tree] and tree or guide.default
end

local function TreeName(tree)
    local TalentGuide = LibStub("JustAC-TalentGuide", true)
    local names = TalentGuide and TalentGuide.BuildNames and TalentGuide.BuildNames()
    return names and names[tree] or tree
end

local function SpellName(line)
    return C_Spell.GetSpellName(line.id) or line.name or ""
end

local function OnRowEnter(row)
    local line = row.line
    if not line then return end
    local L = Locale()
    GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
    GameTooltip_SetTitle(GameTooltip, SpellName(line))
    if line.tip then GameTooltip_AddHighlightLine(GameTooltip, line.tip, true) end
    if line.when then
        GameTooltip_AddNormalLine(GameTooltip, L["Guide When"])
        GameTooltip_AddHighlightLine(GameTooltip, line.when, true)
        GameTooltip_AddNormalLine(GameTooltip, L["Guide Why"])
        GameTooltip_AddHighlightLine(GameTooltip, line.why, true)
    end
    GameTooltip:Show()
end

local function CreateRow(parent)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(ROW_HEIGHT)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ICON_SIZE, ICON_SIZE)
    row.icon:SetPoint("LEFT", 22, 0)
    row.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    row.number = row:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    row.number:SetPoint("RIGHT", row.icon, "LEFT", -5, 0)
    row.note = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    row.note:SetPoint("RIGHT", -4, 0)
    row.name = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 7, 0)
    row.name:SetPoint("RIGHT", row.note, "LEFT", -6, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)
    row.header = row:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    row.header:SetPoint("BOTTOMLEFT", 0, 3)
    local highlight = row:CreateTexture(nil, "HIGHLIGHT")
    highlight:SetAllPoints()
    highlight:SetColorTexture(1, 1, 1, 0.08)
    row.highlight = highlight
    row:SetScript("OnEnter", OnRowEnter)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return row
end

local function FillRow(row, line, waiting)
    local isHeader = line.header ~= nil
    row.line = not isHeader and line or nil
    row:EnableMouse(not isHeader)
    row.header:SetText(line.header or "")
    row.icon:SetShown(not isHeader)
    row.highlight:SetShown(not isHeader)
    row.number:SetText(line.number or "")
    row.note:SetText(line.note or "")
    row.name:SetText(isHeader and "" or SpellName(line))
    if isHeader then return end
    row.icon:SetTexture(C_Spell.GetSpellTexture(line.id) or QUESTION_MARK)
    row.icon:SetDesaturated(waiting)
    row.name:SetFontObject(waiting and GameFontDisable or GameFontHighlight)
end

local function Refresh()
    if not (frame and frame:IsShown()) then return end
    local guide = ClassGuide()
    if not guide then return end
    local L = Locale()
    local tree = CurrentTree(guide)
    local page = guide[tree]
    if tree ~= shownTree then
        shownTree = tree
        frame.dropdown:GenerateMenu()   -- its label names the build shown
    end
    if tabIndex > #page.tabs then tabIndex = 1 end
    for i, button in ipairs(frame.Tabs) do
        local tab = page.tabs[i]
        button:SetShown(tab ~= nil and #page.tabs > 1)
        if tab then
            button:SetText(L["Guide Tab " .. tab.enemies])
            PanelTemplates_TabResize(button, 0)
        end
    end
    PanelTemplates_SetTab(frame, tabIndex)

    local level = UnitLevel("player")
    local tab = page.tabs[tabIndex]
    local now = RotationGuide.LevelLine(page, level)
    frame.about:SetText(page.about .. "\n\n" .. L["Guide Level"]:format(level, now) .. "\n\n" .. tab.about)

    local y = -(frame.about:GetStringHeight() + 6)
    local waiting = false
    local lines = RotationGuide.Lines(page, tab, level)
    for i, line in ipairs(lines) do
        local row = frame.rows[i] or CreateRow(frame.content)
        frame.rows[i] = row
        if line.header == L["Guide Next"] then waiting = true end
        FillRow(row, line, waiting)
        row:SetHeight(line.header and HEADER_HEIGHT or ROW_HEIGHT)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", 0, y)
        row:SetPoint("TOPRIGHT", 0, y)
        row:Show()
        y = y - row:GetHeight()
    end
    for i = #lines + 1, #frame.rows do frame.rows[i]:Hide() end
    frame.content:SetHeight(math.max(1, -y))
end
RotationGuide.Refresh = Refresh

local function QueueRefresh()
    if refreshQueued then return end
    refreshQueued = true
    C_Timer.After(REFRESH_DELAY, function()
        refreshQueued = nil
        Refresh()
    end)
end

local function SavePosition()
    frame:StopMovingOrSizing()
    local profile = Profile()
    if not profile then return end
    local point, _, relativePoint, x, y = frame:GetPoint(1)
    profile.guidePosition = { point = point, relativePoint = relativePoint, x = x, y = y }
end

local function BuildMenu(_, root)
    local guide = ClassGuide()
    if not guide then return end
    local trees = {}
    for tree, page in pairs(guide) do
        if type(page) == "table" then trees[#trees + 1] = tree end
    end
    table.sort(trees)
    for _, tree in ipairs(trees) do
        root:CreateRadio(TreeName(tree), function(key) return CurrentTree(guide) == key end, function(key)
            chosenTree = key
            tabIndex = 1
            Refresh()
        end, tree)
    end
end

local EVENTS = { "SPELLS_CHANGED", "PLAYER_LEVEL_UP", "TRAIT_CONFIG_UPDATED", "ACTIVE_TALENT_GROUP_CHANGED" }

local function CreateWindow()
    local L = Locale()
    frame = CreateFrame("Frame", FRAME_NAME, UIParent, "DefaultPanelTemplate")
    frame:Hide()
    frame:SetSize(WIDTH, HEIGHT)
    frame:SetFrameStrata("HIGH")
    frame:SetToplevel(true)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", SavePosition)
    local profile = Profile()
    local position = profile and profile.guidePosition
    if type(position) == "table" and position.point then
        frame:SetPoint(position.point, UIParent, position.relativePoint, position.x, position.y)
    else
        frame:SetPoint("LEFT", UIParent, "LEFT", 60, 40)
    end
    frame.TitleContainer.TitleText:SetText(L["Rotation Guide"])
    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButtonDefaultAnchors")
    close:SetScript("OnClick", function() frame:Hide() end)
    table.insert(UISpecialFrames, FRAME_NAME)   -- Escape closes it

    local dropdown = CreateFrame("DropdownButton", nil, frame, "WowStyle1DropdownTemplate")
    dropdown:SetPoint("TOPLEFT", PAD + 4, -30)
    dropdown:SetWidth(160)
    dropdown:SetupMenu(BuildMenu)
    frame.dropdown = dropdown

    frame.Tabs = {}
    for i = 1, 3 do
        local button = CreateFrame("Button", nil, frame, "PanelTopTabButtonTemplate")
        button:SetID(i)
        if i == 1 then button:SetPoint("TOPLEFT", PAD, -60) end
        button:SetScript("OnClick", function(self)
            tabIndex = self:GetID()
            PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
            Refresh()
        end)
        frame.Tabs[i] = button
    end
    PanelTemplates_SetNumTabs(frame, #frame.Tabs)

    local scroll = CreateFrame("ScrollFrame", nil, frame, "ScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", PAD + 4, -96)
    scroll:SetPoint("BOTTOMRIGHT", -28, PAD)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(WIDTH - PAD - 32, 1)
    scroll:SetScrollChild(content)
    frame.content = content
    frame.about = content:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    frame.about:SetPoint("TOPLEFT")
    frame.about:SetPoint("TOPRIGHT")
    frame.about:SetJustifyH("LEFT")
    frame.rows = {}

    frame:SetScript("OnEvent", QueueRefresh)
    frame:SetScript("OnShow", function(self)
        for _, event in ipairs(EVENTS) do self:RegisterEvent(event) end
        Refresh()
    end)
    frame:SetScript("OnHide", function(self) self:UnregisterAllEvents() end)
end

--- Open the guide, or close it when it is open.
function RotationGuide.Toggle()
    if not ClassGuide() then return end
    if not frame then CreateWindow() end
    frame:SetShown(not frame:IsShown())
end
