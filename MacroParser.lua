-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Macro Parser Module - Resolves macro conditionals to find actionable spells
local MacroParser = LibStub:NewLibrary("JustAC-MacroParser", 26)
if not MacroParser then return end

local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)
local FormCache = LibStub("JustAC-FormCache", true)

-- Hot path cache
local tonumber = tonumber
local string_lower = string.lower
local string_match = string.match
local string_find = string.find
local string_gmatch = string.gmatch
local string_sub = string.sub
local table_insert = table.insert
local pairs = pairs
local pcall = pcall
local wipe = wipe

local GetTime = GetTime
local IsPlayerSpell = C_SpellBook.IsSpellKnown
local function IsSpellInBook(spellID, isPet)
    local bank = isPet and Enum.SpellBookSpellBank.Pet or Enum.SpellBookSpellBank.Player
    return C_SpellBook.IsSpellInSpellBook(spellID, bank, false)
end
local FindBaseSpellByID = C_SpellBook and C_SpellBook.FindBaseSpellByID

local parsedMacroCache = {}
local spellOverrideCache = {}
local bodyLines = {}    -- [macro body] = its command lines, already split (MacroLines)
local cleanNames = {}   -- [clause text] = the spell name in it (CleanSpellName)
local lastPrintTime = {}
local DEBUG_THROTTLE_INTERVAL = 5

local function GetLowercase(str)
    return str and string_lower(str) or ""
end

-- Extract the spell name from a macro clause, stripping any [condition] brackets.
-- Returns: spellPart (string), conditionGroups (table of strings, one per [...] group)
-- OR-cascade: "[spec:1][spec:2] Maul" → {"spec:1", "spec:2"}; "Maul" → {}
local function StripBracketConditions(entry)
    if not entry then return "", {} end
    local trimmed = entry:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" then return "", {} end
    -- Find the last ']' efficiently using string.find with reverse search
    local lastBracketPos = 0
    local pos = 1
    while true do
        local found = string_find(trimmed, "]", pos, true)
        if not found then break end
        lastBracketPos = found
        pos = found + 1
    end
    if lastBracketPos > 0 and string_sub(trimmed, 1, 1) == "[" then
        local conditionPart = string_sub(trimmed, 1, lastBracketPos)
        local spellPart = string_match(string_sub(trimmed, lastBracketPos + 1), "^%s*(.-)%s*$") or ""
        -- Extract ALL bracket groups for OR-cascade evaluation
        local conditionGroups = {}
        for groupContent in string_gmatch(conditionPart, "%[([^%]]*)%]") do
            table_insert(conditionGroups, groupContent)
        end
        return spellPart, conditionGroups
    end
    return trimmed, {}
end

local function GetDebugMode()
    return BlizzardAPI and BlizzardAPI.GetDebugMode() or false
end

local function SafeGetOverrideSpell(spellID)
    if not spellID or not C_Spell or not C_Spell.GetOverrideSpell then return nil end
    local ok, result = pcall(C_Spell.GetOverrideSpell, spellID)
    if ok and result and result ~= 0 and result ~= spellID then
        return result
    end
    return nil
end

local function SafeGetSpecialization()
    if not C_SpecializationInfo.GetSpecialization then return 0 end
    local ok, result = pcall(C_SpecializationInfo.GetSpecialization)
    return ok and result or 0
end

local function SafeGetActionText(slot)
    -- The bare global is a 12.0 deprecation shim on both clients; C_ActionBar remains without it.
    local read = GetActionText
    if not read then read = C_ActionBar and C_ActionBar.GetActionText end
    if not slot or not read then return nil end
    local ok, result = pcall(read, slot)
    return ok and result or nil
end

-- Is this spell learned, at any rank? Passive talents and spells waiting on a weapon count:
-- [known] asks what the character has learned, not what can be pressed right now.
local function IsSpellLearned(spellID)
    if IsPlayerSpell and IsPlayerSpell(spellID) then return true end
    if IsSpellInBook and (IsSpellInBook(spellID) or IsSpellInBook(spellID, true)) then return true end
    local RotationImport = LibStub("JustAC-RotationImport", true)
    return RotationImport ~= nil and RotationImport.HighestKnownRank ~= nil
        and RotationImport.HighestKnownRank(spellID) ~= nil
end

-- One [known:] entry: true / false, nil when a name cannot be resolved to a spell.
local function IsIdentifierKnown(identifier)
    local spellID = tonumber(identifier)
    if spellID then return IsSpellLearned(spellID) end
    if not (C_Spell and C_Spell.GetSpellInfo) then return nil end
    local ok, spellInfo = pcall(C_Spell.GetSpellInfo, identifier)
    if not ok or not spellInfo or not spellInfo.spellID then return nil end
    return IsSpellLearned(spellInfo.spellID)
end

-- The client's own answer to one condition: true / false, nil when it cannot be asked.
local function AskClient(condition)
    if not SecureCmdOptionParse then return nil end
    local ok, result = pcall(SecureCmdOptionParse, "[" .. condition .. "] 1")
    if not ok or (issecretvalue and issecretvalue(result)) then return nil end
    return result ~= nil
end

-- A "/" list holds when any entry does. true / false, nil when it cannot be settled. The client has
-- the last word on whatever does not read as learned here: a name may resolve to nothing (a passive
-- talent) or to the version a form shows, which is never learned itself (Feral Charge in Bear Form).
local function IsKnownListMet(list)
    local unknown = false
    for identifier in string_gmatch(list, "[^/]+") do
        local known = IsIdentifierKnown(identifier:match("^%s*(.-)%s*$"))
        if known == true then return true end
        if known == nil then unknown = true end
    end
    local answer = AskClient("known:" .. list)
    if answer == nil and not unknown then return false end
    return answer
end

-- Macros take an item type in any case; the equipment query is given the client's own spelling
-- of it. Lowercase name -> client name, for every weapon and armor type, in the client's language.
local equippedTypeNames
local function EquippedTypeName(lowerType)
    if not equippedTypeNames then
        local classes = Enum and Enum.ItemClass
        if not (classes and classes.Weapon and classes.Armor and C_Item and C_Item.GetItemSubClassInfo) then
            return nil
        end
        local names = {}
        for classID, subclasses in pairs({ [classes.Weapon] = Enum.ItemWeaponSubclass,
                                           [classes.Armor] = Enum.ItemArmorSubclass }) do
            for _, subclassID in pairs(subclasses or {}) do
                local ok, name = pcall(C_Item.GetItemSubClassInfo, classID, subclassID)
                if ok and type(name) == "string"
                   and not (BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(name)) then
                    names[GetLowercase(name)] = name
                end
            end
        end
        if not next(names) then return nil end
        equippedTypeNames = names
    end
    return equippedTypeNames[lowerType]
end

-- An [equipped:] / [worn:] list holds when any item type in it is worn (shields/daggers).
-- true / false, nil when a type is not recognized or the answer cannot be read.
local function IsEquippedListMet(list)
    if not (C_Item and C_Item.IsEquippedItemType) then return nil end
    local unknown = false
    for itemType in string_gmatch(list, "[^/]+") do
        local typeName = EquippedTypeName(itemType:match("^%s*(.-)%s*$"))
        local ok, equipped = false, nil
        if typeName then ok, equipped = pcall(C_Item.IsEquippedItemType, typeName) end
        if not ok or type(equipped) ~= "boolean"
           or (BlizzardAPI and BlizzardAPI.IsSecretValue and BlizzardAPI.IsSecretValue(equipped)) then
            unknown = true
        elseif equipped then
            return true
        end
    end
    if unknown then return nil end
    return false
end

local function SafeGetMacroInfo(macroName)
    if not macroName or not GetMacroInfo then return nil, nil, nil end
    local ok, name, icon, body = pcall(GetMacroInfo, macroName)
    if ok then
        return name, icon, body
    end
    return nil, nil, nil
end

-- The macro on an action slot, as {name, body} candidates. GetMacroInfo(name) returns the
-- FIRST macro with that name, and account macros come first, so a character macro sharing
-- an account macro's name ("M1") resolves to the wrong body. The slot's own macro index is
-- used when the client reports one (a macro showing a spell reports the spell id instead);
-- otherwise every same-named macro is a candidate and the caller keeps the one that casts
-- the spell it is looking for.
-- Kept per slot (slotCandidates) until that slot or the macros change: the list depends
-- only on the slot, yet every (slot, spell) parse asks for it. Callers read the list, never
-- change it.
local slotCandidates = {}
-- Every macro by name, in list order, from one walk shared by all slots; nil = read again.
local macrosByName
local function MacrosNamed(wanted)
    if not macrosByName then
        local okN, numAccount, numChar = pcall(GetNumMacros)
        if not okN or not numAccount then return nil end
        macrosByName = {}
        local charBase = MAX_ACCOUNT_MACROS or 120
        local function Read(i)
            local name, _, body = SafeGetMacroInfo(i)
            if name and body and body ~= "" then
                local list = macrosByName[name]
                if not list then
                    list = {}
                    macrosByName[name] = list
                end
                list[#list + 1] = { name = name, body = body }
            end
        end
        for i = 1, numAccount do Read(i) end
        for i = charBase + 1, charBase + (numChar or 0) do Read(i) end
    end
    return macrosByName[wanted]
end
local function MacroCandidates(slot, actionText)
    local kept = slotCandidates[slot]
    if kept and kept.text == actionText then return kept end
    local out = { text = actionText }
    slotCandidates[slot] = out
    local okA, aType, id, subType = pcall(GetActionInfo, slot)
    if okA and aType == "macro" and type(id) == "number" and subType ~= "spell" then
        local name, _, body = SafeGetMacroInfo(id)
        if name == actionText and body and body ~= "" then
            out[1] = { name = name, body = body }
            return out
        end
    end
    local named = MacrosNamed(actionText)
    if named then
        for i = 1, #named do out[i] = named[i] end
    end
    if #out == 0 then
        local name, _, body = SafeGetMacroInfo(actionText)
        if name and body and body ~= "" then out[1] = { name = name, body = body } end
    end
    return out
end

function MacroParser.InvalidateMacroCache()
    wipe(parsedMacroCache)
    wipe(spellOverrideCache)
    wipe(slotCandidates)
    wipe(bodyLines)
    wipe(cleanNames)
    macrosByName = nil
end

--- Drop cached parses for a single action slot (ACTIONBAR_SLOT_CHANGED).
--- Every cache key starts "slot_spellID_". spellOverrideCache is untouched:
--- a slot change can't alter spell overrides.
function MacroParser.InvalidateMacroSlot(slot)
    slotCandidates[slot] = nil
    macrosByName = nil
    local prefix = slot .. "_"
    local len = #prefix
    for key in pairs(parsedMacroCache) do
        if key:sub(1, len) == prefix then
            parsedMacroCache[key] = nil
        end
    end
end

-- Event-only invalidation: spellOverrideCache is cleared by InvalidateMacroCache(),
-- which fires on form, spell, spec, bar-page and vehicle/possess changes. (A single
-- ACTIONBAR_SLOT_CHANGED only drops that slot's parses - overrides are slot-independent.)
local function GetSpellAndOverride(spellID, spellName)
    if spellOverrideCache[spellID] then
        return spellOverrideCache[spellID]
    end

    local spells = {}
    -- An item (-itemID): a macro names it, gives its number (/use item:6529), or uses the slot it is
    -- worn in (/use 13). Worn gear is safe to keep here: a change of it wipes this cache.
    if spellID < 0 then
        spells[spellID] = spellName
        spells.id = "item:" .. -spellID
        for worn = 1, 19 do
            local ok, itemID = pcall(GetInventoryItemID, "player", worn)
            if ok and not (issecretvalue and issecretvalue(itemID)) and itemID == -spellID then
                spells["worn" .. worn] = tostring(worn)
            end
        end
        spellOverrideCache[spellID] = spells
        return spells
    end
    if spellID > 0 then
        spells[spellID] = spellName
    end

    local overrideSpellID = SafeGetOverrideSpell(spellID)
    if overrideSpellID and BlizzardAPI then
        local overrideSpellInfo = BlizzardAPI.GetSpellInfo(overrideSpellID)
        if overrideSpellInfo and overrideSpellInfo.name then
            spells[overrideSpellID] = overrideSpellInfo.name
        end
    end
    -- And the BASE, the other way along the same chain: a spell that transforms while you
    -- use it (a channel's in-flight form) reaches here as the transformed id, but a macro
    -- names the base. Without it the keyed macro stopped matching mid-channel and a keyless
    -- slot holding the plain spell - which slot matching does resolve by base - won.
    local baseSpellID = FindBaseSpellByID and FindBaseSpellByID(spellID)
    if (not baseSpellID or baseSpellID == spellID) and BlizzardAPI and BlizzardAPI.GetShownBase then
        baseSpellID = BlizzardAPI.GetShownBase(spellID)
    end
    if baseSpellID and baseSpellID ~= spellID and BlizzardAPI then
        local baseInfo = BlizzardAPI.GetSpellInfo(baseSpellID)
        if baseInfo and baseInfo.name then
            spells[baseSpellID] = baseInfo.name
        end
    end

    spellOverrideCache[spellID] = spells
    return spells
end

-- A clause's spell name in lowercase, without a leading ! (repeat-cast toggle), target specifiers
-- (@mouseover, @player, etc.) and trailing markers.
local function CleanSpellName(lowerSpellPart)
    local clean = cleanNames[lowerSpellPart]
    if clean then return clean end
    clean = lowerSpellPart:gsub("^!", ""):gsub("%s*@[%w]+%s*$", ""):gsub("%s*%(@[%w]+%)%s*$", "")
    clean = clean:gsub("%s*%(.-%)%s*$", "")
    clean = clean:match("^%s*(.-)%s*$") or clean
    cleanNames[lowerSpellPart] = clean
    return clean
end

local function DoesSpellMatch(spellPart, targetSpells)
    if not spellPart or spellPart == "" then return false end

    local lowerSpellPart = GetLowercase(spellPart)
    local cleanSpellPart = CleanSpellName(lowerSpellPart)
    for spellID, spellName in pairs(targetSpells) do
        local lowerSpellName = GetLowercase(spellName)
        if cleanSpellPart == lowerSpellName or lowerSpellPart == lowerSpellName then
            return true, spellID, spellName
        end
    end

    return false
end

-- Shared walk over a macro's cast lines, for everything here that asks which spell a line casts.
-- Invokes callback once per spell command line with the line's clauses pre-split:
--   entries[i] = { entry = raw clause text, spellPart, conditionGroups }
-- The command is the line's first word, as the client reads it, so text that merely mentions
-- a command (/say /cast X) is not one. Every command splits into semicolon-separated branches
-- with their own [condition] brackets. /castsequence, /castrandom and /userandom then hold a
-- comma-separated list in each branch, after any reset= clause.
-- The split lines are kept per body and shared: a callback reads them, never changes them.
-- A non-nil callback return stops the walk and is returned. onStop, when given, gets the condition
-- groups of each /stopmacro line, and the walk ends with nil when it returns true.
local CLAUSE_COMMANDS = { ["/cast"] = true, ["/use"] = true }
local LIST_COMMANDS = { ["/castsequence"] = true, ["/castrandom"] = true, ["/userandom"] = true }
-- The client's own names for these commands, read from its SLASH_<FAMILY><n> strings: the
-- aliases (/spell casts like /cast) and, on a translated client, the local words. A macro
-- written with one of them holds its spell just the same.
local function AddClientAliases(into, family)
    for i = 1, 20 do
        local alias = rawget(_G, "SLASH_" .. family .. i)
        if type(alias) ~= "string" then break end
        into[GetLowercase(alias)] = true
    end
end
AddClientAliases(CLAUSE_COMMANDS, "CAST")
AddClientAliases(CLAUSE_COMMANDS, "USE")
AddClientAliases(LIST_COMMANDS, "CASTSEQUENCE")
AddClientAliases(LIST_COMMANDS, "CASTRANDOM")
AddClientAliases(LIST_COMMANDS, "USERANDOM")
local STOP_COMMANDS = { ["/stopmacro"] = true }
AddClientAliases(STOP_COMMANDS, "STOPMACRO")

-- "/startattack [conditions]" starts the Attack spell (6603) under those conditions, so it
-- reads as a cast of Attack, by its localized name.
local attackName
local function StartAttackCommand(lowerLine)
    local rest = string_match(lowerLine, "^%s*/startattack(.*)$")
    if not rest then return nil end
    -- Cached only once the client has the name: an early fallback must not stick for the
    -- session, or a non-English client never matches.
    local name = attackName
    if not name then
        local ok, info = pcall(C_Spell.GetSpellInfo, 6603)
        if ok and info and info.name then attackName = GetLowercase(info.name) end
        name = attackName or "attack"
    end
    local conds = ""
    for b in string_gmatch(rest, "%b[]") do conds = conds .. b end
    return conds .. " " .. name
end

-- The body's lines that matter to the walk, in order: { stop = groups } for a /stopmacro, else
-- { index, entries, isAttackLine, isList }. Every (slot, spell) pair asks for the same few
-- bodies, and splitting them each time cost megabytes of garbage in the frames after login.
local function MacroLines(macroBody)
    local lines = bodyLines[macroBody]
    if lines then return lines end
    lines = {}
    local commandIndex = 0
    local keep = true

    for line in string_gmatch(macroBody, "[^\r\n]+") do
        local lowerLine = GetLowercase(line)
        if STOP_COMMANDS[string_match(lowerLine, "^%s*(/[^%s%[]+)")] then
            local groups = {}
            for group in string_gmatch(lowerLine, "%[([^%]]*)%]") do table_insert(groups, group) end
            lines[#lines + 1] = { stop = groups }
        end
        local slashCommand, arguments = string_match(lowerLine, "^%s*(/%S+)%s+(.+)$")
        local isList = LIST_COMMANDS[slashCommand] == true
        local command
        if isList or CLAUSE_COMMANDS[slashCommand] then command = arguments end
        local isAttackLine = false
        if not command then
            command = StartAttackCommand(lowerLine)
            isAttackLine = command ~= nil
            -- Attack's name was not ready: split again once the client has it.
            if isAttackLine and not attackName then keep = false end
        end

        if command then
            -- A /startattack line does not move the count: "/startattack" + "/cast X"
            -- keeps X as the macro's first command, as it always scored.
            local index = commandIndex + 1
            if not isAttackLine then commandIndex = index end
            local entries = {}

            for clause in string_gmatch(command, "[^;]+") do
                local spellPart, conditionGroups = StripBracketConditions(clause)
                if isList then
                    -- The reset clause ends at its first space or comma: the first spell follows.
                    local actions = spellPart:gsub("^reset=[^%s,]+[%s,]*", "")
                    for action in string_gmatch(actions, "[^,]+") do
                        table_insert(entries, {
                            entry = action,
                            spellPart = action:match("^%s*(.-)%s*$") or "",
                            conditionGroups = conditionGroups,
                        })
                    end
                else
                    table_insert(entries, {
                        entry = clause,
                        spellPart = spellPart,
                        conditionGroups = conditionGroups,
                    })
                end
            end

            lines[#lines + 1] = { index = index, entries = entries, isAttackLine = isAttackLine, isList = isList }
        end
    end

    if keep then bodyLines[macroBody] = lines end
    return lines
end

local function ForEachCommandLine(macroBody, callback, onStop)
    local lines = MacroLines(macroBody)
    for i = 1, #lines do
        local line = lines[i]
        if line.stop then
            if onStop and onStop(line.stop) then return nil end
        else
            local result = callback(line.index, line.entries, line.isAttackLine, line.isList)
            if result ~= nil then return result end
        end
    end
    return nil
end

local function AnalyzeMacroExecutionFlow(macroBody, targetSpells)
    return ForEachCommandLine(macroBody, function(commandIndex, entries)
        local totalInLine = 0
        local clauseEntries = {}
        local targetSpellFound = false
        local targetSpellPosition = 0

        for clausePosition, clause in ipairs(entries) do
            local spellPart = clause.spellPart
            if spellPart and spellPart ~= "" then
                totalInLine = totalInLine + 1
                table_insert(clauseEntries, clause.entry)

                if DoesSpellMatch(spellPart, targetSpells) then
                    targetSpellFound = true
                    targetSpellPosition = clausePosition
                end
            end
        end

        if targetSpellFound then
            -- Count [condition] brackets in the matching clause only
            local matchingEntry = clauseEntries[targetSpellPosition] or ""
            local lineConditions = 0
            for _ in string_gmatch(matchingEntry, "%[[^%]]*%]") do
                lineConditions = lineConditions + 1
            end
            return {
                order = commandIndex,
                positionInLine = targetSpellPosition,
                totalInLine = totalInLine,
                conditionCount = lineConditions,
                isFirstClause = targetSpellPosition == 1,
            }
        end
    end)
end

local function CalculateMacroSpecificityScore(macroName, macroBody, targetSpells, debugMode)
    local score = 500
    local lowerMacroName = GetLowercase(macroName)

    for spellID, spellName in pairs(targetSpells) do
        local lowerSpellName = GetLowercase(spellName)
        if lowerMacroName == lowerSpellName then
            score = score + 200
            break
        elseif #lowerSpellName >= 4 and string_find(lowerMacroName, string_sub(lowerSpellName, 1, 4), 1, true) then
            score = score + 150
            break
        end
    end
    
    local executionInfo = AnalyzeMacroExecutionFlow(macroBody, targetSpells)
    
    if executionInfo then
        local penalty = 0
        
        if executionInfo.order > 1 then
            penalty = penalty + (executionInfo.order - 1) * 150
        end
        
        if executionInfo.positionInLine > 1 then
            penalty = penalty + (executionInfo.positionInLine - 1) * 75
        end
        
        if executionInfo.totalInLine > 2 then
            penalty = penalty + (executionInfo.totalInLine - 2) * 25
        end
        
        -- Multi-spell line penalty: if target spell is not the first clause
        if executionInfo.totalInLine > 1 and not executionInfo.isFirstClause then
            penalty = penalty + 100
        end
        
        local conditionCount = executionInfo.conditionCount or 0
        if conditionCount > 0 then
            score = score + (conditionCount * 50)
        end
        
        score = score - penalty

        local now = GetTime()
        local throttleKey = "spec_" .. macroName
        if debugMode and (not lastPrintTime[throttleKey] or now - lastPrintTime[throttleKey] > DEBUG_THROTTLE_INTERVAL) then
            lastPrintTime[throttleKey] = now
            print("|JAC| Macro '" .. macroName .. "' specificity: score=" .. score .. ", penalty=" .. penalty .. ", conditions=" .. conditionCount)
        end
    end
    
    return score
end

-- ponytail: hand-rolled subset of Blizzard's macro-conditional grammar; unhandled
-- clauses (target/combat/stealth/mounted/outdoors/...) fail-open: they change what fires
-- this moment, not which key the spell is on. Drifts as Blizzard adds
-- conditionals - deliberately NOT SecureCmdOptionParse, which answers "what fires
-- right now" and would blank/churn a static keybind display.
-- anyForm: read form and stance conditions as met. The question is then "is the spell on
-- this key in some form", for a spell no key casts in the current one.
local function EvaluateConditions(conditionString, currentSpec, currentForm, anyForm)
    local modifiers = {}
    local allConditionsMet = true
    local requiresModifier = false

    if not conditionString or conditionString == "" then
        return true, modifiers, false
    end

    for condition in conditionString:gmatch("[^,]+") do
        local trimmed = GetLowercase(condition:match("^%s*(.-)%s*$"))

        if trimmed:match("^mod") then
            local modType = trimmed:match("^modifier:?(.*)") or trimmed:match("^mod:?(.*)")
            if modType == "" then modType = "any" end
            modifiers.mod = modType
            requiresModifier = true  -- Mark clause as modifier-dependent for keybind detection

        elseif trimmed:match("^nomod") then
            modifiers.nomod = true  -- No-modifier clause = what we want for default keybind

        elseif trimmed:match("^nospec") then
            local specList = trimmed:match("nospec:([%d/]+)")
            if specList then
                for specStr in specList:gmatch("([^/]+)") do
                    local reqSpec = tonumber(specStr)
                    if reqSpec and currentSpec == reqSpec then
                        allConditionsMet = false
                        break
                    end
                end
            end
            if not allConditionsMet then break end

        elseif trimmed:match("^spec") then
            local match = false
            local specList = trimmed:match("spec:([%d/]+)")
            if specList then
                for specStr in specList:gmatch("([^/]+)") do
                    local reqSpec = tonumber(specStr)
                    if reqSpec and currentSpec == reqSpec then
                        match = true
                        break
                    end
                end
            end
            if not match then allConditionsMet = false; break end

        -- [stance] and [form] are the same conditional under two names, and so are
        -- their negations. Two shapes, not four. The id list is read after the
        -- first colon rather than by name, which is what lets one arm serve both.
        elseif trimmed:match("^noform") or trimmed:match("^nostance") then
            local formList = trimmed:match(":([%d/]+)")
            if anyForm then
                -- met in some other form
            elseif formList then
                for formStr in formList:gmatch("([^/]+)") do
                    if tonumber(formStr) == currentForm then
                        allConditionsMet = false
                        break
                    end
                end
            elseif currentForm ~= 0 then
                -- bare [noform] / [nostance] = only pass if not in any form
                allConditionsMet = false
            end
            if not allConditionsMet then break end

        elseif trimmed:match("^form") or trimmed:match("^stance") then
            local match = anyForm == true
            local formList = trimmed:match(":([%d/]+)")
            if match then
                -- met in that form
            elseif formList then
                for formStr in formList:gmatch("([^/]+)") do
                    if tonumber(formStr) == currentForm then
                        match = true
                        break
                    end
                end
            else
                -- bare [form] / [stance] = any form active
                match = (currentForm ~= 0)
            end
            if not match then allConditionsMet = false; break end

        elseif trimmed:match("^noknown:") then
            if IsKnownListMet(trimmed:match("^noknown:(.+)") or "") == true then
                allConditionsMet = false
                break
            end

        elseif trimmed:match("^known:") then
            if IsKnownListMet(trimmed:match("^known:(.+)") or "") == false then
                allConditionsMet = false
                break
            end

        -- Worn gear decides which branch the key casts, as a form does.
        elseif trimmed:match("^noequipped:") or trimmed:match("^noworn:") then
            if IsEquippedListMet(trimmed:match(":(.+)$") or "") == true then
                allConditionsMet = false
                break
            end

        elseif trimmed:match("^equipped:") or trimmed:match("^worn:") then
            if IsEquippedListMet(trimmed:match(":(.+)$") or "") == false then
                allConditionsMet = false
                break
            end

        -- Target/combat/stealth/mounted/outdoors conditions ignored - don't affect which key to press
        end
    end

    return allConditionsMet, modifiers, requiresModifier
end

-- Simulating one press, against an enemy and out of stealth (a shift leaves it): the conditions
-- EvaluateConditions leaves open that decide which branch such a press takes.
local PRESS_UNMET = { stealth = true, help = true, noharm = true, dead = true, noexists = true }

--- Does any of the clause's bracket groups hold for a press in form index `form` with the
--- modifier `held` ("shift", "ctrl", "alt", "any" for one the macro does not name, false for none)?
local function PressMeets(groups, spec, form, held)
    if not groups or #groups == 0 then return true end
    for i = 1, #groups do
        local open = true
        for condition in string_gmatch(groups[i], "[^,]+") do
            local word = GetLowercase(condition:match("^%s*(.-)%s*$"))
            if PRESS_UNMET[word] or word == (UnitAffectingCombat("player") and "nocombat" or "combat") then
                open = false
                break
            end
        end
        if open then
            local met, mods = EvaluateConditions(groups[i], spec, form)
            if met and mods.nomod and held then met = false end
            if met and mods.mod
               and not (held and (mods.mod == "any" or mods.mod:find(held, 1, true))) then met = false end
            if met then return true end
        end
    end
    return false
end

-- What decides a macro whatever happens in the fight, and what a simulated press settles on top.
-- Any other condition (a group, a mouse button, another unit) is read as met, which is a guess.
local KEY_READ = { form = true, noform = true, stance = true, nostance = true, mod = true, nomod = true,
    modifier = true, nomodifier = true, known = true, noknown = true, equipped = true, noequipped = true,
    worn = true, noworn = true, spec = true, nospec = true }
local PRESS_READ = { combat = true, nocombat = true, harm = true, noharm = true, help = true,
    nohelp = true, dead = true, nodead = true, exists = true, noexists = true, stealth = true, nostealth = true }
for word in pairs(KEY_READ) do PRESS_READ[word] = true end
local FORM_WORDS = { form = true, noform = true, stance = true, nostance = true }

local function GroupRead(group, read, except)
    for condition in string_gmatch(group, "[^,]+") do
        local word = GetLowercase(condition:match("^%s*(.-)%s*$"))
        local name = word:match("^([^:]*)")
        if word ~= "" and word ~= "@target" and word ~= "target=target"
           and (not read[name] or (except and except[name])) then return false end
    end
    return true
end

--- Does a /stopmacro with these condition groups end such a press? Only a group whose every
--- condition is read counts: a guess must not take a key away ([channeling]).
local function PressStops(groups, spec, form, held, read, except)
    if #groups == 0 then return true end
    for i = 1, #groups do
        if GroupRead(groups[i], read, except) and PressMeets({ groups[i] }, spec, form, held) then return true end
    end
    return false
end

-- Does any clause name one of the spells, whatever its conditions? Most (slot, spell) pairs do not.
local function BodyNamesSpell(macroBody, targetSpells)
    local lines = MacroLines(macroBody)
    for i = 1, #lines do
        local entries = lines[i].entries
        for j = 1, entries and #entries or 0 do
            if DoesSpellMatch(entries[j].spellPart, targetSpells) then return true end
        end
    end
    return false
end

--- @param anyForm boolean|nil true reads form and stance conditions as met (see EvaluateConditions)
function MacroParser.ParseMacroForSpell(macroBody, targetSpellID, targetSpellName, anyForm)
    if not macroBody or not targetSpellID or not targetSpellName or targetSpellName == "" then 
        return false, nil 
    end

    local targetSpells = GetSpellAndOverride(targetSpellID, targetSpellName)
    if not BodyNamesSpell(macroBody, targetSpells) then return false, nil end
    local currentSpec = SafeGetSpecialization()
    -- Use FormCache which returns form index (1-N), not GetShapeshiftFormID which returns constant IDs
    local currentForm = FormCache and FormCache.GetActiveForm() or 0
    local debugMode = GetDebugMode()

    local bestMatch = nil
    local stops = {}   -- the condition groups of each /stopmacro above the line being read
    local function stopped(held)
        for i = 1, #stops do
            if PressStops(stops[i], currentSpec, currentForm, held, KEY_READ, anyForm and FORM_WORDS) then return true end
        end
        return false
    end

    ForEachCommandLine(macroBody, function(_, entries)
        for _, clause in ipairs(entries) do
            local spellPart = clause.spellPart
            local conditionGroups = clause.conditionGroups

            local isMatch, matchedSpellID, matchedSpellName = DoesSpellMatch(spellPart, targetSpells)

            if isMatch then
                local now = GetTime()
                local throttleKey = "match_" .. matchedSpellID
                if debugMode and (not lastPrintTime[throttleKey] or now - lastPrintTime[throttleKey] > DEBUG_THROTTLE_INTERVAL) then
                    lastPrintTime[throttleKey] = now
                    print("|JAC| Found macro match: '" .. spellPart .. "' -> " .. matchedSpellName .. " (ID: " .. matchedSpellID .. ")")
                end

                local modifiers = {}
                local conditionsMet
                local requiresModifier = false

                if conditionGroups and #conditionGroups > 0 then
                    -- OR-cascade: any passing bracket group casts it. A group needing no
                    -- modifier decides, so [mod:shift][] is a plain press of the key.
                    conditionsMet = false
                    for _, conditionString in ipairs(conditionGroups) do
                        local groupMet, groupMods, groupReq = EvaluateConditions(conditionString, currentSpec, currentForm, anyForm)
                        groupMet = groupMet and not stopped(groupReq and groupMods.mod)
                        if groupMet and (not conditionsMet or not groupReq) then
                            conditionsMet = true
                            modifiers = groupMods
                            requiresModifier = groupReq
                        end
                        if groupMet and not groupReq then break end
                    end
                else
                    conditionsMet = not stopped(false)
                end

                if conditionsMet then
                    -- Prefer no-modifier clause for default keybind detection
                    if not bestMatch or (not requiresModifier and bestMatch.requiresModifier) then
                        bestMatch = {modifiers = modifiers, requiresModifier = requiresModifier}
                    end
                end
            end
        end
    end, function(groups)
        table_insert(stops, groups)
        return #groups == 0
    end)

    if bestMatch then
        return true, bestMatch.modifiers
    end
    return false, nil
end

--- Does the macro on this slot cast the spell in SOME form or stance? For a spell that no
--- key casts in the current one: a warrior's stance-swapping macro holds Revenge behind
--- [stance:2], so in Battle Stance the same key reaches it on the second press. Kept with
--- the other parses of the slot (dropped when the slot or the macros change): the scanner's
--- own answer is wiped far more often, in bursts while bars update in combat.
--- @return boolean found, table|nil modifiers
function MacroParser.MacroHoldsSpell(slot, targetSpellID, targetSpellName)
    if not slot or not targetSpellID or not targetSpellName or targetSpellName == "" then return false, nil end
    local cacheKey = slot .. "_" .. targetSpellID .. "_anyform"
    local kept = parsedMacroCache[cacheKey]
    if kept ~= nil then
        if kept == false then return false, nil end
        return true, kept
    end
    local actionText = SafeGetActionText(slot)
    if not actionText or actionText == "" then return false, nil end
    for _, c in ipairs(MacroCandidates(slot, actionText)) do
        local ok, mods = MacroParser.ParseMacroForSpell(c.body, targetSpellID, targetSpellName, true)
        if ok then
            parsedMacroCache[cacheKey] = mods or {}
            return true, mods
        end
    end
    parsedMacroCache[cacheKey] = false
    return false, nil
end

--- A spell that takes no global cooldown and is no form: the same press goes on to the next line
--- (Bloodrage, then Charge). Only a confirmed answer counts.
local function PressGoesOn(name)
    local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(name)
    local id = info and info.spellID
    if not id or not GetSpellBaseCooldown then return false end
    if FormCache and FormCache.GetFormIDBySpellID and FormCache.GetFormIDBySpellID(id) then return false end
    local ok, _, gcd = pcall(GetSpellBaseCooldown, id)
    if not ok or (issecretvalue and issecretvalue(gcd)) then return false end
    return gcd == 0
end

--- What one press casts in that form, with that modifier: the clause text of the first line that
--- casts anything, or nil (nothing, a /stopmacro first, or a list command, which depends on past presses). Passed
--- over: /startattack, item slots (/use 13), and a name that is neither `wanted` nor a spell the
--- character knows (Dire Bear Form before 40, a potion), and another spell that takes no global
--- cooldown (PressGoesOn). `inForm`: the names of the form the press
--- is made in; a "!" cast of it does nothing.
local function PressCasts(body, form, held, wanted, inForm)
    local spec = SafeGetSpecialization()
    local result = ForEachCommandLine(body, function(_, entries, isAttackLine, isList)
        if isAttackLine then return nil end
        for _, clause in ipairs(entries) do
            if PressMeets(clause.conditionGroups, spec, form, held) then
                if isList then return false end
                local part = clause.spellPart
                if not part or part == "" or string_match(part, "^%d+$") then return nil end
                local name = part:gsub("^!", "")
                if inForm and name ~= part and DoesSpellMatch(part, inForm) then return nil end
                if not DoesSpellMatch(part, wanted) and not (inForm and DoesSpellMatch(part, inForm))
                   and (IsIdentifierKnown(name) ~= true or PressGoesOn(name)) then return nil end
                return part   -- the line's first clause that applies is the one it casts
            end
        end
        return nil
    end, function(groups) return PressStops(groups, spec, form, held, PRESS_READ) end)
    return result or nil
end

--- Does the press leave its form (/cancelform, under its own conditions)?
local function PressCancelsForm(body, form, held)
    for line in string_gmatch(body, "[^\r\n]+") do
        local conditions = string_match(GetLowercase(line), "^%s*/cancelform%s*(.*)$")
        if conditions then
            local _, groups = StripBracketConditions(conditions .. " x")
            if PressMeets(groups, SafeGetSpecialization(), form, held) then return true end
        end
    end
    return false
end

-- No modifier first: the plain key wins when the macro answers to both.
local PRESS_MODIFIERS = { false, "any", "shift", "ctrl", "alt" }

--- Is every condition in the macro one a simulated press settles?
local function PressFullyRead(body)
    for group in string_gmatch(body, "%[([^%]]*)%]") do
        if not GroupRead(group, PRESS_READ) then return false end
    end
    return true
end

--- Does this slot's macro shift first and cast the spell on the next press of the same key: the
--- form spell in the current form, the spell itself in the form with index `formIndex`
--- ("/use [noform:1]Bear Form;[mod]Swipe;Maul": the key for Maul, the key with a modifier for
--- Swipe)? Every same-named candidate must agree, since the slot's exact body is not always known.
--- @param exact boolean|nil also refuse a macro with a condition that is not read (PressFullyRead)
--- @return table|nil modifiers the press needs ({} for none), or nil when it does not
function MacroParser.ShiftsThenCasts(slot, formSpellID, formName, formIndex, spellID, spellName, exact)
    if not (slot and formSpellID and formName and formIndex and spellID and spellName) then return nil end
    local currentForm = FormCache and FormCache.GetActiveForm() or 0
    if currentForm == formIndex then return nil end
    local cacheKey = slot .. "_" .. spellID .. "_shift_" .. currentForm .. "_" .. formIndex
        .. (UnitAffectingCombat("player") and "_c" or "") .. (exact and "_x" or "")
    local kept = parsedMacroCache[cacheKey]
    if kept ~= nil then return kept or nil end
    local actionText = SafeGetActionText(slot)
    if not actionText or actionText == "" then return nil end
    local candidates = MacroCandidates(slot, actionText)
    local formSpells = GetSpellAndOverride(formSpellID, formName)
    local spells = GetSpellAndOverride(spellID, spellName)
    local verdict = false
    for m = 1, #candidates > 0 and #PRESS_MODIFIERS or 0 do
        local held, agreed = PRESS_MODIFIERS[m], true
        for i = 1, #candidates do
            local body = candidates[i].body
            if exact and not PressFullyRead(body) then
                agreed = false
                break
            end
            local now = PressCasts(body, currentForm, held, formSpells)
            local after = now and PressCasts(body, formIndex, held, spells, formSpells)
            if not (after and DoesSpellMatch(now, formSpells) and DoesSpellMatch(after, spells))
               or PressCancelsForm(body, formIndex, held) then
                agreed = false
                break
            end
        end
        if agreed then
            verdict = { mod = held or nil }
            break
        end
    end
    parsedMacroCache[cacheKey] = verdict
    return verdict or nil
end

-- Does the body hold a /startattack line (any conditions)? Pressing it can start melee.
local function BodyStartsAttack(macroBody)
    for line in string_gmatch(macroBody, "[^\r\n]+") do
        if StartAttackCommand(GetLowercase(line)) then return true end
    end
    return false
end

local function AutoAttackOnly(macroBody, targetSpellID, targetSpellName)
    local SpellDB = LibStub("JustAC-SpellDB", true)
    if not (SpellDB and SpellDB.GetToggleAttack and SpellDB.GetToggleAttack(targetSpellID)) then return nil end
    for line in string_gmatch(macroBody, "[^\r\n]+") do
        local lower = GetLowercase(line)
        local attackArgs = string_match(lower, "^%s*/startattack(.*)$")
        local attackOnly = targetSpellID == 6603 and attackArgs
            and string_match(attackArgs:gsub("%b[]", ""), "^%s*$")
        if not string_match(lower, "^%s*#") and not string_match(lower, "^%s*$")
           and not string_match(lower, "^%s*/cast%s+")
           and not string_match(lower, "^%s*/use%s+")
           and not attackOnly then
            return false
        end
    end
    local targetSpells = GetSpellAndOverride(targetSpellID, targetSpellName)
    local found, other = false, false
    ForEachCommandLine(macroBody, function(_, entries)
        for _, clause in ipairs(entries) do
            if DoesSpellMatch(clause.spellPart, targetSpells) then found = true
            else other = true end
        end
    end)
    return found and not other
end

--- targetSpellID: a spell, or -itemID for an item (with the item's name).
function MacroParser.GetMacroSpellInfo(slot, targetSpellID, targetSpellName)
    if not slot or not targetSpellID or not targetSpellName or targetSpellName == "" then
        return nil
    end

    -- The parse also depends on the current form, worn gear and learned spells. None is in the
    -- key: a change of any wipes this cache (InvalidateMacroCache). Stealth, combat and target
    -- are not read.
    local currentSpec = SafeGetSpecialization()
    local cacheKey = slot .. "_" .. targetSpellID .. "_" .. currentSpec

    -- false = cached negative: without it, every non-matching (slot, spell) pair
    -- re-parses the full macro body on every hotkey rebuild.
    local cached = parsedMacroCache[cacheKey]
    if cached ~= nil then
        return cached or nil
    end

    local actionText = SafeGetActionText(slot)
    if not actionText or actionText == "" then return nil end

    local name, body, modifiers
    local candidates = MacroCandidates(slot, actionText)
    for _, c in ipairs(candidates) do
        local ok, mods = MacroParser.ParseMacroForSpell(c.body, targetSpellID, targetSpellName)
        if ok then
            name, body, modifiers = c.name, c.body, mods
            break
        end
    end
    if not name then
        parsedMacroCache[cacheKey] = false
        return nil
    end

    local targetSpells = GetSpellAndOverride(targetSpellID, targetSpellName)
    local qualityScore = CalculateMacroSpecificityScore(name, body, targetSpells, GetDebugMode())
    local autoAttackOnly = AutoAttackOnly(body, targetSpellID, targetSpellName)
    if autoAttackOnly then
        for _, candidate in ipairs(candidates) do
            if not AutoAttackOnly(candidate.body, targetSpellID, targetSpellName) then
                autoAttackOnly = false
                break
            end
        end
    end
    
    -- startsAttack: pressing this macro for the spell also starts melee. Every same-named
    -- candidate must agree, since the slot's exact body is not always known.
    -- The matched body is one of the candidates, so this tests it too.
    local startsAttack = true
    for _, candidate in ipairs(candidates) do
        if not BodyStartsAttack(candidate.body) then
            startsAttack = false
            break
        end
    end

    local entry = {
        found = true,
        modifiers = modifiers,
        qualityScore = qualityScore,
        autoAttackOnly = autoAttackOnly,
        startsAttack = startsAttack,
    }
    
    parsedMacroCache[cacheKey] = entry
    return entry
end