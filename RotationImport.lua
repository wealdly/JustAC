-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: alternate rotation source.
--
-- Consumes imported action priority lists (per context) and hands the queue a spell list:
-- positions 2+ behind the game's pick, slot 1 as well on WoW Forever, which has no pick.
-- Each entry may carry secret-safe GATES (buff window, cooldown, health, power, stacks...)
-- classified offline by tools/gen_simc_rotations.py and tools/gen_forever_rotations.py;
-- SpellQueue's GateVerdict evaluates them and is the authority on the gate types (only a
-- top-level "known" gate is also read here, see BarredByKnown). Which SimC lines apply at
-- all is decided here, once per talent change, from the talents and hero tree each line is for.
-- On retail this module reads no combat state, so it is safe under 12.0 secret values. The
-- Forever tree pick does read state: worn gear and, for druids, form, combat, power, target
-- range and the group tank signal, where an unknown answer never counts as confirmed.
--
-- Data is registered by Data/SimcRotations.lua (from SimulationCraft's GPL-3.0
-- action priority lists; provenance in that file and tools/simc-apl/) and by
-- Data/Forever/Rotations.lua (RegisterForever).

local RotationImport = LibStub:NewLibrary("JustAC-RotationImport", 2)
if not RotationImport then return end
local IsPlayerSpell = C_SpellBook.IsSpellKnown

-- specKey (e.g. "DRUID_2") -> { st = {line,...}, aoe = {...}, burst = {id,...} }
-- line = { id = <spellID>, gates = { {t="buff",id=..,dur=secs|nil,neg=bool}, {t="cd"}, {t="dot",id=..},
--           {t="execute",pct=..}, {t="health",pct=..}, {t="power",..}, {t="resource",..},
--           {t="stack",id=..,op=..,n=..}, {t="stealth",neg=bool} }, delegated = bool,
--           empower = <release stage for an empowered cast, absent for everything else>,
--           reagent = {id=<itemID>,n=..}: the kill pays this item, so the line is offered only while
--           fewer than n are carried (SpellQueue._ReagentWanted),
--           b = { {k="talent"|"hero", id=.., neg=bool}, ... } the build the line is for }
-- A context holds every priority LINE, not one entry per spell: which lines count depends
-- on the player's talents and hero tree, so the per-spell list is merged here, per build
-- (Resolved), and every reader below goes through that.
-- burst = plain spell ids: the APL's sync anchors (what SimC pots/trinkets
-- into), consumed by SpellQueue's burst-ready cue.
local rotations = RotationImport._rotations or {}
RotationImport._rotations = rotations
local resolvedCache = {} -- specKey -> ctx -> merged entries for the current build
local lookupCache = {}  -- specKey -> ctx -> (id|baseID) -> { rank, gates, delegated }
local empowerCache = {} -- specKey -> (id|baseID) -> tier | false (contexts disagree)
local insertableCache = {} -- specKey -> ids the pool may gain (see GetInsertable)
-- SimC lines the addon could time but should still never ADD: abilities the theorycraft
-- weaves for damage that a player presses for another reason. Blizzard's list leaves these
-- out on purpose. Movement is covered separately by the spec's gap-closer list.
local NEVER_INSERT = {
    [46585]  = true,  -- Raise Dead (pet summon)
    [122470] = true,  -- Touch of Karma (defensive)
    [322101] = true,  -- Expel Harm (self-heal)
    [1160]   = true,  -- Demoralizing Shout (mitigation)
    [384110] = true,  -- Wrecking Throw (situational: absorb shields)
    [64382]  = true,  -- Shattering Throw (situational: absorb shields)
    [385952] = true,  -- Shield Charge (moves you)
    [198793] = true,  -- Vengeful Retreat (leaps you backward)
    [189110] = true,  -- Infernal Strike (leaps you)
    [1271985]= true,  -- Champion's Leap (leaps you)
    [357210] = true,  -- Deep Breath (flies you forward)
    [443454] = true,  -- Ancestral Swiftness (utility)
}
local cachedSpellDB     -- lazy module ref (see GetEntry)

--- Register GATED rotation tables (the generated format above).
function RotationImport.RegisterGated(data)
    if type(data) ~= "table" then return end
    for specKey, entry in pairs(data) do
        rotations[specKey] = entry
        resolvedCache[specKey] = nil
        lookupCache[specKey] = nil
        empowerCache[specKey] = nil
    end
    wipe(insertableCache)
end

--------------------------------------------------------------------------------
-- WoW Forever (Data/Forever/Rotations.lua). One spec id per class; the guides' trees
-- (Arms / Fury / Protection...) are trait GROUPS inside it. So the class key carries
-- every tree, and the one with the most talent points spent is INSTALLED as that key's
-- rotation - after which every reader in this file works unchanged. Re-picked on every
-- InvalidateLookup (SPELLS_CHANGED fires on talent changes) and, for druids, on form
-- change (Feral covers cat and bear). Design: Documentation/FOREVER_ENGINE_DESIGN.md.
--------------------------------------------------------------------------------
local foreverTrees = {}   -- "WARRIOR_F" -> { default = "arms", arms = { st = ..., aoe = ... }, ... }
local rankBase = {}       -- any rank's id -> rank 1 id
local rankChain = {}      -- rank 1 id -> { rank1, rank2, ... } (learn order)
local installed = {}      -- specKey -> tree key installed since the last invalidation
local followingName   -- FollowingTreeName: string, false (none), nil (not read)
local classAbilities = {} -- "WARRIOR_F" -> { [rank-1 id] = true } for every class ability
local pushbackDamage = {}
local directDamageEstimates = {}
local leftOut = {}        -- "WARRIOR_F" -> tree -> { [rank-1 id] = true } the list drops
local formMasks = {}      -- rank-1 id -> forms it can be cast in (bit form-1, ShapeshiftMask)
local shapeOnly = {}      -- rank-1 id -> true: cast only while shapeshifted into one of those forms
local BEAR_FORMS = { [5] = true, [8] = true }   -- Bear, Dire Bear (GetShapeshiftFormID)
local CAT_FORM = 1

function RotationImport.RegisterForever(classes, chains, abilities, damageCooldowns, damageEstimates, left, masks, shaped)
    if type(classes) ~= "table" then return end
    -- WoW Forever only. Without this, retail registered every Forever rank chain too, and the
    -- 131 rank-1 ids retail shares (Rend, Moonfire, Polymorph...) resolved through Forever's
    -- ranks everywhere a rank is consulted. Here, not in the data file: it survives regeneration.
    local SpellDB = LibStub("JustAC-SpellDB", true)
    if not (SpellDB and SpellDB.IsForever and SpellDB.IsForever()) then return end
    for key, trees in pairs(classes) do foreverTrees[key] = trees end
    for key, ids in pairs(abilities or {}) do
        local set = {}
        for i = 1, #ids do set[ids[i]] = true end
        classAbilities[key] = set
    end
    for r1, chain in pairs(chains or {}) do
        rankChain[r1] = chain
        for i = 1, #chain do rankBase[chain[i]] = r1 end
    end
    for id, seconds in pairs(damageCooldowns or {}) do pushbackDamage[id] = seconds end
    for id, estimate in pairs(damageEstimates or {}) do directDamageEstimates[id] = estimate end
    for key, trees in pairs(left or {}) do
        local byTree = {}
        for tree, ids in pairs(trees) do
            local set = {}
            for i = 1, #ids do set[ids[i]] = true end
            byTree[tree] = set
        end
        leftOut[key] = byTree
    end
    for id, mask in pairs(masks or {}) do formMasks[id] = mask end
    for _, id in ipairs(shaped or {}) do shapeOnly[id] = true end
    RotationImport.InvalidateLookup()
end

--- Rank 1 of id's rank chain; id itself when it has no ranks.
function RotationImport.RankBase(id)
    return id and rankBase[id] or id
end

--- id's whole rank chain (rank 1 first), or nil when it has no ranks (all of retail).
function RotationImport.RankChain(id)
    local r1 = id and rankBase[id]
    return r1 and rankChain[r1] or nil
end

--- Static Forever cooldown of a direct-damage candidate, or nil when not eligible.
function RotationImport.GetPushbackDamageCooldown(id)
    return id and pushbackDamage[RotationImport.RankBase(id)] or nil
end

--- Exact learned-rank baseline only; never substitute rank 1 for an unknown rank.
function RotationImport.GetDirectDamageEstimate(id)
    return id and directDamageEstimates[id] or nil
end

--- The highest rank of id's chain the player knows, or nil when they know none. Forever
--- keeps every learned rank and never upgrades a button, so "known" alone is not enough.
function RotationImport.HighestKnownRank(id)
    if not id or not IsPlayerSpell then return nil end
    local chain = rankChain[rankBase[id] or id]
    if not chain then return IsPlayerSpell(id) and id or nil end
    for i = #chain, 1, -1 do
        if IsPlayerSpell(chain[i]) then return chain[i] end
    end
    return nil
end

-- The skill line of each talent tree, from the Forever client's SkillLine table. The game shows
-- tree names in the player's language, so the name alone matches only on an English client.
local TREE_SKILL_LINES = {
    [6] = "frost", [8] = "fire", [26] = "arms", [38] = "combat", [39] = "subtlety",
    [50] = "beast_mastery", [51] = "survival", [56] = "holy", [78] = "shadow",
    [134] = "feral", [163] = "marksmanship", [184] = "retribution", [237] = "arcane",
    [253] = "assassination", [256] = "fury", [257] = "protection", [267] = "protection",
    [354] = "demonology", [355] = "affliction", [373] = "enhancement", [374] = "restoration",
    [375] = "elemental", [573] = "restoration", [574] = "balance", [593] = "destruction",
    [594] = "holy", [613] = "discipline",
}

--- "Beast Mastery" -> "beast_mastery".
local function TreeSlug(name)
    if type(name) ~= "string" then return nil end
    return (name:lower():gsub("[^%a]+", "_"):gsub("^_+", ""):gsub("_+$", ""))
end

--- Talent points spent per trait group, the same reads Forever's talent frame makes.
--- Shared with `/jac inspect secrecy forever` so the probe measures exactly what the pick reads.
--- @return table|nil displays, table spent (groupID -> points)
function RotationImport.SpentByTree()
    if not (C_ClassTalents and C_Traits and C_SpecializationInfo) then return nil end
    local okCfg, configID = pcall(C_ClassTalents.GetActiveConfigID)
    local spec = C_SpecializationInfo.GetSpecialization()
    local specID = spec and C_SpecializationInfo.GetSpecializationInfo(spec)
    local okTree, treeID = pcall(C_ClassTalents.GetTraitTreeForSpec, specID)
    if not (okCfg and configID and okTree and treeID) then return nil end
    local okD, displays = pcall(C_Traits.GetGroupDisplayInfoByTreeID, treeID)
    if not okD or type(displays) ~= "table" then return nil end
    local ids = {}
    for i, d in ipairs(displays) do ids[i] = d.groupID end
    local okC, infos = pcall(C_Traits.GetGroupCurrencyInfo, configID, ids)
    local spent = {}
    for _, gi in ipairs((okC and type(infos) == "table") and infos or {}) do
        local c = gi.currencyInfos and gi.currencyInfos[1]
        spent[gi.traitNodeGroupID] = c and (c.spentInTree or c.spent)
    end
    return displays, spent
end

local function InBearForm()
    return GetShapeshiftFormID and BEAR_FORMS[GetShapeshiftFormID() or 0] or false
end

--- Is mana confirmed short of the caster-form list's hard cast (its last entry, Wrath) and the shift
--- into its form together? Unknown answers false. The form's cost unreadable: the cast alone.
local function CannotOpenAndShiftBack(trees)
    local list = type(trees.feral_caster) == "table" and trees.feral_caster.st
    local SpellQueue = LibStub("JustAC-SpellQueue", true)
    if not list or not (SpellQueue and SpellQueue._AffordableWithin and SpellQueue._ContinuousCost) then return false end
    local form
    for i = 1, #list do
        if list[i].form then form = list[i].id end
    end
    local cast = RotationImport.HighestKnownRank(list[#list].id)
    if not (form and cast) then return false end
    local _, castCost = SpellQueue._ContinuousCost(cast)
    local enough = SpellQueue._AffordableWithin(form, 0, castCost or 0)
    if enough == nil then enough = SpellQueue._AffordableWithin(cast, 0, 0) end
    return enough == false
end

--- Leaving Bear Form throws its rage away. From this much (percent, the same as points) the next
--- kill is faster on it than with the opener: druid-shaman.md, Feral in caster form. Unknown: false.
local RAGE, BANKED_RAGE = 1, 40
local function HasBankedRage()
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    return BAPI ~= nil and BAPI.IsUnitPowerBelow ~= nil
        and BAPI.IsUnitPowerBelow("player", BANKED_RAGE, RAGE) == false
end

local function IsTankingGroup()
    local SpellDB = cachedSpellDB or LibStub("JustAC-SpellDB", true)
    return SpellDB ~= nil and SpellDB.HasStrongTankSignal ~= nil and SpellDB.HasStrongTankSignal()
end

--- Is a form this tree's list shifts into confirmed learned? Unknown: false.
local function KnowsListedForm(tree)
    local list = type(tree) == "table" and tree.st
    if not list or not IsPlayerSpell then return false end
    for i = 1, #list do
        if list[i].form == true then
            local ok, known = pcall(IsPlayerSpell, list[i].id)
            if ok and known == true then return true end
        end
    end
    return false
end

--- Is it time for the bear list: in Bear Form, except between fights on the list that opens in
--- caster form: the next pull starts with its Wrath, and casting that leaves the form by itself.
--- An enemy already confirmed in melee reach needs no opener from range, and one whose mana does
--- not cover the shift back strands the player in caster form: in both the bear list stays, as it
--- does on rage banked from the last kill, and for the tank of a group, who holds the form.
local function BearListFits(trees, opens)
    if not InBearForm() then return false end
    if not opens or not UnitAffectingCombat or UnitAffectingCombat("player") then return true end
    if HasBankedRage() or CannotOpenAndShiftBack(trees) then return true end
    if IsTankingGroup() then return true end
    local SpellDB = cachedSpellDB or LibStub("JustAC-SpellDB", true)
    return UnitCanAttack ~= nil and UnitCanAttack("player", "target") == true
        and SpellDB ~= nil and SpellDB.IsTargetWithin ~= nil and SpellDB.IsTargetWithin(5) == true
end

--- The list the form the player is in calls for, whatever the tree: the bear list in Bear Form, the
--- cat list in Cat Form. A caster list there offered spells that leave the form. In any other form,
--- the bear list for the tank of a group on the cat list (`before`, the list picked without the form):
--- it leads with Bear Form, where the cat list asked for Cat Form after a heal. Otherwise nil.
local function FormList(trees, opens, before)
    if not trees.feral_bear then return nil end
    if BearListFits(trees, opens) then return "feral_bear" end
    if trees.feral and GetShapeshiftFormID and GetShapeshiftFormID() == CAT_FORM then return "feral" end
    if before == "feral" and IsTankingGroup() and KnowsListedForm(trees.feral_bear) then return "feral_bear" end
    return nil
end

--- Does the player's gear allow this tree's own attacks (generated FOREVER_TREE_GEAR: Shield
--- Slam's shield)? false only on a confirmed miss; an unreadable item or no data allows.
local gearRuledOut   -- { spec = specKey, [tree] = true }: trees the worn gear rules out; nil = not read

local function TreeGear(specKey)
    local SpellDB = cachedSpellDB or LibStub("JustAC-SpellDB", true)
    return SpellDB and SpellDB.FOREVER_TREE_GEAR and specKey and SpellDB.FOREVER_TREE_GEAR[specKey] or nil
end

local function GearAllows(specKey, key)
    if not gearRuledOut or gearRuledOut.spec ~= specKey then
        -- Read once and kept until gear changes out of combat (OnGearChanged): a shield swapped
        -- mid-fight must not swap the list, whichever path re-picks the tree meanwhile.
        gearRuledOut = { spec = specKey }
        local BAPI = LibStub("JustAC-BlizzardAPI", true)
        for tree, needs in pairs(TreeGear(specKey) or {}) do
            for i = 1, #needs do
                if BAPI and BAPI.HasEquippedItemClass
                   and BAPI.HasEquippedItemClass(needs[i][1], needs[i][2]) == false then
                    gearRuledOut[tree] = true
                end
            end
        end
    end
    return gearRuledOut[key] ~= true
end

--- A tree whose list leads with keeping a form up (Feral: Cat Form) cannot be played before that
--- form is learned: Cat Form comes at 20, while every levelling Feral build spends its points from
--- 10, and the list's cat attacks left caster form with nothing listed to cast. The generator
--- marks an entry that keeps a combat form (form=true). False only when the form is confirmed
--- unlearned; anything unknown allows the tree.
local function FormLearned(tree)
    local list = type(tree) == "table" and tree.st
    local first = type(list) == "table" and list[1]
    if type(first) ~= "table" or first.form ~= true or not IsPlayerSpell then return true end
    local ok, known = pcall(IsPlayerSpell, first.id)
    return not ok or known ~= false
end

-- [specKey] = true when the list picked before any form is asked for is Feral's caster-form one.
local opensInCasterForm = {}
local beforeForm = {}   -- [specKey] = the list picked before the form had its say (FormList)

-- Lists that are part of the Feral tree, not trees of their own: the bear list (in Bear Form) and
-- the caster-form list that shifts into it, followed until Cat Form is learned.
local FERAL_PARTS = { feral_bear = true, feral_caster = true }

--- The talent tree a followed list belongs to ("feral_bear" -> "feral"); any other key unchanged.
function RotationImport.ParentTree(key)
    if FERAL_PARTS[key] then return "feral" end
    return key
end

--- Does Feral run on its caster-form list now: Cat Form confirmed unlearned, and the form that
--- list shifts into confirmed learned? Anything unknown answers false.
local function OnFeralCasterList(trees)
    return not FormLearned(trees.feral) and KnowsListedForm(trees.feral_caster)
end

--- Can the automatic pick follow this tree now: its gear is worn and its form is learned, or the
--- tree is Feral with a list that needs no Cat Form (in Bear Form, or able to shift into it)?
local function Playable(trees, specKey, key)
    if not GearAllows(specKey, key) then return false, "gear" end
    if key == "feral" and trees.feral_bear and (InBearForm() or OnFeralCasterList(trees)) then return true end
    if not FormLearned(trees[key]) then return false, "form" end
    return true
end

--- With the class default unplayable too (a druid under 10: no points, and the Feral default
--- needs Cat Form), the first playable tree by name; Feral's own sub-lists are not trees of
--- their own. nil when none can be played.
local function FirstPlayable(trees, specKey)
    local keys = {}
    for key, list in pairs(trees) do
        if type(list) == "table" and not FERAL_PARTS[key] then keys[#keys + 1] = key end
    end
    table.sort(keys)
    for _, key in ipairs(keys) do
        if Playable(trees, specKey, key) then return key end
    end
    return nil
end

--- The tree's key for one of the game's talent groups (a TraitGroupDisplayInfo), or nil when the
--- data has no such tree. The English name is the fallback for a skill line not listed above.
local function TreeKey(trees, display)
    local bySkill = TREE_SKILL_LINES[display.skillLineID or 0]
    if bySkill and trees[bySkill] then return bySkill end
    local slug = TreeSlug(display.displayName)
    local first = slug and slug:match("^[^_]+")   -- "feral_combat" -> "feral"
    if slug and trees[slug] then return slug end
    if first and trees[first] then return first end
    return nil
end

--- The player's own choice of tree for this class (the Play Style option), or nil for
--- automatic. A stored value the data no longer has is ignored.
local function ChosenTree(trees, specKey)
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    local profile = BAPI and BAPI.GetProfile and BAPI.GetProfile()
    local styles = profile and profile.playStyle
    local chosen = type(styles) == "table" and specKey and styles[specKey] or nil
    if type(chosen) == "string" and type(trees[chosen]) == "table" then   -- trees.default is a name, not a tree
        return chosen
    end
    return nil
end

--- The tree to run. The player's own choice comes first (`automatic` skips it, for the option's
--- label). Otherwise: points say which style the player is building; gear says which they are
--- fighting in. Most points wins among the trees the worn gear allows; with none of those, the
--- class default if the gear allows it; else most points; none spent (or unreadable) is the
--- class default. Early points in a shield tree while fighting with a two-hander stay on a
--- damage list; a shield puts the same character on the shield list.
--- Every tree's list is a damage list in that talent style (tools/gen_forever_rotations.py).
--- @return the tree's key; why ("chosen", "points", "gear", "form" or "default"); for "gear" and
--- "form", the tree the worn gear or an unlearned form rules out (the one with the most points,
--- else the class default); whether it opens in caster form; and the key picked before the
--- player's form had its say.
local function PickTree(trees, specKey, automatic, displays, spent)
    local best, bestSpent = nil, 0
    local most, mostSpent = nil, 0
    local reason = "chosen"
    if not automatic then best = ChosenTree(trees, specKey) end
    if not best then
        if not displays then displays, spent = RotationImport.SpentByTree() end
        local mostWhy
        for _, d in ipairs(displays or {}) do
            local n = spent and spent[d.groupID]
            if type(n) == "number" and not (issecretvalue and issecretvalue(n)) and n > 0 then
                local key = TreeKey(trees, d)
                if key then
                    local playable, why = Playable(trees, specKey, key)
                    if n > mostSpent then most, mostSpent, mostWhy = key, n, why end
                    if n > bestSpent and playable then best, bestSpent = key, n end
                end
            end
        end
        if not best and trees.default and Playable(trees, specKey, trees.default) then best = trees.default end
        local fellBack
        if not best then
            best = FirstPlayable(trees, specKey)
            fellBack = best ~= nil
        end
        best = best or most or trees.default
        if not most then
            reason = fellBack and "form" or "default"
        elseif best ~= most then
            reason = mostWhy or "gear"
        else
            reason = "points"
        end
    end
    local ruledOut
    if reason == "gear" or reason == "form" then ruledOut = most or trees.default end
    -- Feral before Cat Form (10 to 19): the cat list has nothing castable, so its caster-form list
    -- opens and shifts into Bear Form.
    if best == "feral" and OnFeralCasterList(trees) then best = "feral_caster" end
    local opens = best == "feral_caster"
    return FormList(trees, opens, best) or best, reason, ruledOut, opens, best
end

--- THE rotation reader: the registered table for specKey, installing the Forever tree first.
local function Rot(specKey)
    local trees = specKey and foreverTrees[specKey]
    if trees and not installed[specKey] then
        local key, _, _, opens, before = PickTree(trees, specKey)
        opensInCasterForm[specKey], beforeForm[specKey] = opens, before
        rotations[specKey] = type(trees[key]) == "table" and trees[key] or nil
        installed[specKey] = key or "none"   -- truthy: no re-pick per read until invalidated
    end
    return specKey and rotations[specKey]
end

local function CurrentSpecKey()
    local SpellDB = cachedSpellDB or LibStub("JustAC-SpellDB", true)
    cachedSpellDB = SpellDB
    return SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
end

local function NeedsStealth(gates, stealthSpell)
    for i = 1, #(gates or {}) do
        local g = gates[i]
        if not g.neg and (g.t == "stealth" or (g.t == "buff" and g.id == stealthSpell)
                or (g.g and NeedsStealth(g.g, stealthSpell))) then return true end
    end
    return false
end

--- Does the followed Forever list have an attack that needs stealth (Garrote, Ravage) and that the
--- player has learned? `stealthSpell` is the class's own stealth (Stealth, Prowl). An attack needs
--- stealth when any list of the class says so: Subtlety's source leaves the condition out of Garrote.
function RotationImport.KnowsStealthOpener(stealthSpell)
    local specKey = CurrentSpecKey()
    local followed = Rot(specKey)
    if type(followed) ~= "table" then return false end
    local listed = {}
    for _, entry in ipairs(followed.st or {}) do listed[entry.id] = true end
    for _, tree in pairs(foreverTrees[specKey] or {}) do
        for _, entry in ipairs(type(tree) == "table" and tree.st or {}) do
            if listed[entry.id] and NeedsStealth(entry.gates, stealthSpell)
               and RotationImport.HighestKnownRank(entry.id) then return true end
        end
    end
    return false
end

--- Is id one of the player's class abilities (any rank), as opposed to a profession,
--- tracking or racial spell that happens to sit on a bar (Find Minerals)? true when there
--- is no data to say (retail).
function RotationImport.IsClassAbility(id)
    local set = classAbilities[CurrentSpecKey()]
    if not set then return true end
    return set[RotationImport.RankBase(id)] == true
end

--- The set of this class's ability ids (rank 1), or nil when there is no data (retail).
--- Read-only: callers must not change it (diagnostics, character export).
function RotationImport.ClassAbilityIds()
    return classAbilities[CurrentSpecKey()]
end

--- The tree the player chose in Play Style, or nil for automatic (and off Forever).
function RotationImport.GetChosenTree()
    local specKey = CurrentSpecKey()
    local trees = specKey and foreverTrees[specKey]
    return trees and ChosenTree(trees, specKey) or nil
end

--- The Forever tree currently installed for this character (after the form had its say, see
--- GetTalentTree), or nil.
function RotationImport.GetForeverTree()
    local specKey = CurrentSpecKey()
    Rot(specKey)
    return specKey and installed[specKey] or nil
end

--- The tree the character is built for, whatever form they are in (a Balance druid in Cat Form
--- follows the cat list and is still Balance), or nil.
function RotationImport.GetTalentTree()
    local specKey = CurrentSpecKey()
    Rot(specKey)
    return specKey and beforeForm[specKey] or nil
end

--- Everything the Play Style section shows, or nil off Forever:
---   choices    the trees a player may choose, in the game's own order with the game's own
---              names: { {key=, name=}, ... }
---   specKey    the class key the choice is stored under
---   chosen     the tree chosen, or nil for automatic
---   automatic  the name of the tree automatic would follow now
---   following  the name of the tree followed now; reason why ("chosen", "points", "gear",
---              "form", "default"); ruledOut the name of the tree the worn gear or an
---              unlearned form ruled out, for "gear" and "form";
---              bearForm true when it is the Feral tree's Bear Form list, catForm true when
---              another tree follows the cat list for being in Cat Form
--- The bear and caster-form lists are the Feral tree: one choice, one name.
function RotationImport.PlayStyleChoices()
    local specKey = CurrentSpecKey()
    local trees = specKey and foreverTrees[specKey]
    if not trees then return nil end
    local displays, spent = RotationImport.SpentByTree()
    displays = displays or {}
    local choices, names = {}, {}
    for _, d in ipairs(displays) do
        local key = TreeKey(trees, d)
        if key and not names[key] then
            names[key] = d.displayName
            choices[#choices + 1] = { key = key, name = d.displayName }
        end
    end
    local function nameOf(key)
        if not key then return nil end
        return names[key] or names[RotationImport.ParentTree(key)]
    end
    local _, _, _, _, automatic = PickTree(trees, specKey, true, displays, spent)
    local following, reason, ruledOut, _, before = PickTree(trees, specKey, false, displays, spent)
    return { choices = choices, specKey = specKey, chosen = ChosenTree(trees, specKey),
             automatic = nameOf(automatic), following = nameOf(following), reason = reason,
             ruledOut = nameOf(ruledOut), bearForm = following == "feral_bear" and InBearForm(),
             catForm = following == "feral" and before ~= "feral" }
end

--- The game's name for the tree followed now ("Arms"), or nil off Forever. Kept until the
--- tree is re-picked (InvalidateLookup): the talent reads behind it are for panels, not builds.
function RotationImport.FollowingTreeName()
    if followingName == nil then
        local styles = RotationImport.PlayStyleChoices()
        followingName = (styles and styles.following) or false
    end
    return followingName or nil
end

--- Worn gear changed. Re-read it and re-pick the tree, but never during a fight: a shield
--- swapped in combat would swap the whole list under the player, so the gear read then is the
--- one from before the fight, and the change applies when it ends (JustAC calls this again
--- from PLAYER_REGEN_ENABLED). @return true when the installed list changed.
function RotationImport.OnGearChanged()
    local specKey = CurrentSpecKey()
    local trees = specKey and foreverTrees[specKey]
    if not trees or not TreeGear(specKey) then return false end
    if UnitAffectingCombat and UnitAffectingCombat("player") then return false end
    gearRuledOut = nil
    if not installed[specKey] or PickTree(trees, specKey) == installed[specKey] then return false end
    RotationImport.InvalidateLookup()
    return true
end

--- Does the installed list still fit the form? Only druid lists depend on form (FormList; for a list
--- that opens in caster form, the bear list also on being in a fight: BearListFits), and PickTree
--- applies it whatever the tree, so a change re-picks from any installed tree. Cheap when nothing changed: asked on the
--- shapeshift event and on every queue build. @return true when the installed list changed.
function RotationImport.OnFormChanged()
    local specKey = CurrentSpecKey()
    local trees = specKey and foreverTrees[specKey]
    if not (trees and trees.feral_bear) then return false end
    local key = installed[specKey]
    if not key then return false end   -- nothing installed yet: the next read picks with the form
    if key == (FormList(trees, opensInCasterForm[specKey], beforeForm[specKey]) or beforeForm[specKey]) then return false end
    RotationImport.InvalidateLookup()
    return true
end

--------------------------------------------------------------------------------
-- The build. A line's `b` says which talents and hero tree it is for. Both are plain at
-- all times and change only with a talent change (SPELLS_CHANGED -> InvalidateLookup).
--------------------------------------------------------------------------------
local function BuildHolds(b)
    if not b then return true end
    for i = 1, #b do
        local c = b[i]
        local have
        if c.k == "talent" then
            -- No answer, no opinion: a missing API keeps the line, as before build awareness.
            -- `ids`: a talent name several specs share - known if any of them is.
            if not IsPlayerSpell then
                have = not c.neg
            elseif c.ids then
                have = false
                for j = 1, #c.ids do
                    if IsPlayerSpell(c.ids[j]) then have = true break end
                end
            else
                have = IsPlayerSpell(c.id) and true or false
            end
        elseif c.k == "hero" then
            local active = C_ClassTalents and C_ClassTalents.GetActiveHeroTalentSpec
                and C_ClassTalents.GetActiveHeroTalentSpec()
            if c.ids then
                -- `ids`: a hero name that exists in several loaded trees (Shaman) - any match.
                have = false
                for j = 1, #c.ids do
                    if active == c.ids[j] then have = true break end
                end
            else
                have = (active == c.id)
            end
        else
            have = not c.neg                     -- unknown kind: no opinion
        end
        if have == (c.neg == true) then return false end
    end
    return true
end

-- Gates compare by content, not identity: the same condition on two lines is two tables.
local function GateKey(g)
    local keys = {}
    for k in pairs(g) do keys[#keys + 1] = k end
    table.sort(keys)
    local parts = {}
    for i = 1, #keys do
        local k, v = keys[i], g[keys[i]]
        if k == "g" then
            local sub = {}
            for j = 1, #v do sub[j] = GateKey(v[j]) end
            v = "{" .. table.concat(sub, ",") .. "}"
        end
        parts[i] = k .. "=" .. tostring(v)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function HasGate(gates, key)
    for i = 1, #gates do
        if GateKey(gates[i]) == key then return true end
    end
    return false
end

--- The lines this build satisfies -> one entry per spell, ranked by its FIRST such line.
--- Mirror of tools/gen_simc_rotations.py `merge` (tools/test_simc_build.py holds them to
--- the same answer on the shipped data):
---   * a stealth gate survives only while every later line for the spell also has it;
---   * a later line read IN FULL (not delegated) drops the first line's gates it lacks -
---     SimC casts the spell there without them, so they are not requirements;
---   * lines disagreeing on an empower release stage leave none.
local function Resolve(lines)
    local out, seen = {}, {}
    for i = 1, #lines do
        local e = lines[i]
        if e and e.id and BuildHolds(e.b) then
            local kept = seen[e.id]
            if not kept then
                kept = { id = e.id, gates = e.gates or {}, delegated = e.delegated, empower = e.empower,
                         w = e.w, tank = e.tank }
                seen[e.id] = kept
                out[#out + 1] = kept
            else
                local later = e.gates or {}
                local keep, changed = {}, false
                local stealthLost = false
                for j = 1, #kept.gates do
                    local g = kept.gates[j]
                    if g.t == "stealth" and not HasGate(later, GateKey(g)) then stealthLost = true end
                end
                for j = 1, #kept.gates do
                    local g = kept.gates[j]
                    local drop = (g.t == "stealth" and stealthLost)
                        or (not e.delegated and not HasGate(later, GateKey(g)))
                    if drop then changed = true else keep[#keep + 1] = g end
                end
                if changed then kept.gates = keep end   -- a copy: the shipped line stays whole
                if kept.empower ~= e.empower then kept.empower = nil end
            end
        end
    end
    return out
end

--- context -> merged entries for the current spec and build, or nil without data.
local function Resolved(specKey)
    local rot = Rot(specKey)
    if not rot then return nil end
    local r = resolvedCache[specKey]
    if r then return r end
    r = {}
    for ctx, list in pairs(rot) do
        -- A Forever tree is used as generated: its duplicate lines are the sim's own, and
        -- Resolve's gate-dropping merge would strip conditions it was never written for.
        if ctx ~= "burst" and type(list) == "table" then
            r[ctx] = foreverTrees[specKey] and list or Resolve(list)
        end
    end
    resolvedCache[specKey] = r
    return r
end

local function EntriesFor(context)
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local r = Resolved(specKey)
    if not r then return nil end
    local list = r[context or "st"] or r.st
    return (type(list) == "table") and list or nil
end

--- Does a top-level "known" condition of this entry fail? That is the spellbook, not the fight:
--- it cannot clear until the list is read again, so the entry is left out, not shown as a wait
--- that never ends (Fireball on the Frost list once Frostbolt is learned). Read as the queue's
--- own gate reads it (SpellQueue GateVerdict): known as listed, or at any rank.
local function BarredByKnown(e)
    local gates = e.gates
    if type(gates) ~= "table" or not (C_SpellBook and C_SpellBook.IsSpellKnown) then return false end
    for i = 1, #gates do
        local g = gates[i]
        if type(g) == "table" and g.t == "known" and g.id then
            local known = C_SpellBook.IsSpellKnown(g.id) and true or false
            if not known then known = RotationImport.HighestKnownRank(g.id) ~= nil end
            if (g.neg == true) == known then return true end
        end
    end
    return false
end

--- BarredByKnown for the queue: its walk reads entries one spell at a time (GetEntry), not this
--- file's filtered list, so the same rule has to be asked there (SpellQueue._IsLeftOut).
function RotationImport.IsBarredByKnown(entry)
    return type(entry) == "table" and BarredByKnown(entry)
end

--- Gated entries for the current spec + context, filtered to spells the player knows at any
--- rank and not barred by a "known" condition (static reads -> secret-safe). nil if none.
--- Diagnostic accessor: the runtime reaches entries through GetEntry instead.
--- @param context string|nil - "st" (default) | "cleave" | "aoe"
function RotationImport.GetRotationGated(context)
    local list = EntriesFor(context)
    if not list then return nil end
    local out, n = {}, 0
    for i = 1, #list do
        local e = list[i]
        -- Known at any rank: entries name rank 1, and a learned rank 2 (Rend, Heroic Strike at
        -- level 12) leaves rank 1 unknown to IsPlayerSpell, which hid the entry from probes.
        if e and e.id and (not IsPlayerSpell or RotationImport.HighestKnownRank(e.id) ~= nil)
           and not (IsPlayerSpell and BarredByKnown(e)) then
            n = n + 1
            out[n] = e
        end
    end
    return n > 0 and out or nil
end

--- The same list flattened to bare spell IDs.
--- @param context string|nil - "st" (default) | "aoe"
function RotationImport.GetRotation(context)
    local gated = RotationImport.GetRotationGated(context)
    if not gated then return nil end
    local out = {}
    for i = 1, #gated do out[i] = gated[i].id end
    return out
end

--- Spell ids the imported data could ADD to the pool for the current spec and build. With a
--- game pick (retail): the spell's merged entry (Resolve: the flag of its first line for this
--- build) is one the addon can evaluate itself, not delegated, in every context. A delegated
--- entry means "only Blizzard's pick knows when", and inserting that would be suggesting an
--- ability with no idea whether this is its moment - which is also what keeps out the movement
--- abilities SimC weaves for damage. Without a pick (Forever) delegated entries are offered
--- too, see below. Cached until the build changes (InvalidateLookup).
function RotationImport.GetInsertable()
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local specKey = CurrentSpecKey()
    local rot = Resolved(specKey)
    if not rot then return nil end
    local cached = insertableCache[specKey]
    if cached then return cached end
    -- "Delegated" means "condition unreadable". Only a game pick can time such an entry, so
    -- with no pick (Forever) it still belongs in the pool - the lead rule keeps it off slot 1.
    local BAPI = LibStub("JustAC-BlizzardAPI", true)
    local insertDelegated = not (BAPI and BAPI.HasGamePick and BAPI.HasGamePick())
    local ok, order = {}, {}
    for _, list in pairs(rot) do
        do
            for i = 1, #list do
                local e = list[i]
                if e and e.id then
                    if ok[e.id] == nil then order[#order + 1] = e.id end
                    ok[e.id] = (ok[e.id] ~= false) and (insertDelegated or not e.delegated)
                end
            end
        end
    end
    local moves = {}
    for _, id in ipairs(SpellDB.CLASS_GAPCLOSER_DEFAULTS and SpellDB.CLASS_GAPCLOSER_DEFAULTS[specKey] or {}) do
        moves[id] = true
    end
    local out = {}
    for i = 1, #order do
        local id = order[i]
        -- Forever lists name rank 1; offer the rank the player would actually press
        -- (an id without ranks passes through unchanged).
        -- NEVER_INSERT is retail's call on retail's SimC lines; Forever's lists are curated
        -- for Forever (Demoralizing Shout is on them on purpose).
        if ok[id] and not (NEVER_INSERT[id] and not insertDelegated) and not moves[id] then
            out[#out + 1] = RotationImport.HighestKnownRank(id) or id
        end
    end
    insertableCache[specKey] = out
    return out
end

--- True when this module has data for the current spec.
function RotationImport.HasRotation()
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    return specKey ~= nil and Rot(specKey) ~= nil
end

--- SimC burst anchors for the current spec (ordered cast ids), or nil.
--- The offline generator derives these from potion/trinket/external-buff sync
--- conditions - SimC's explicit marker for the spec's burst window.
function RotationImport.GetBurstTriggers()
    local SpellDB = LibStub("JustAC-SpellDB", true)
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local entry = Rot(specKey)
    local b = entry and entry.burst
    return (type(b) == "table" and #b > 0) and b or nil
end

--------------------------------------------------------------------------------
-- Refiner lookup: rank + gates for AC's fixed-queue spells.
-- The queue hands us AC's rotation spell ids; we return the SimC priority RANK
-- (list index, lower = higher priority) and the entry's secret-safe gates. Ids are
-- matched directly AND by one common form (baseID) so AC's ids line up with the SimC
-- data ids across override chains. Despite the name, that form is rank 1 for a spell with
-- a Forever rank chain and otherwise the current override (BlizzardAPI.ResolveSpellID),
-- not the base spell.
--------------------------------------------------------------------------------
local BlizzardAPI
local function baseID(id)
    -- Forever: any rank of a chain is its rank 1, the id the data names - the ONE place
    -- ranks are resolved for lookup (a button keeps the rank it was dragged with).
    local r1 = rankBase[id]
    if r1 then return r1 end
    if not BlizzardAPI then BlizzardAPI = LibStub("JustAC-BlizzardAPI", true) end
    return (BlizzardAPI and BlizzardAPI.ResolveSpellID and BlizzardAPI.ResolveSpellID(id)) or id
end

--------------------------------------------------------------------------------
-- Blizzard's own priority order (Data/AssistedCombatOrder.lua, from the client's
-- assisted-combat tables): spec -> spell id -> rank, a spell's unconditional position.
-- The tiebreaker for "Match Blizzard's pick", whose context rank leaves most of the
-- tail tied. No data, or an unlisted spell, answers nil and the caller keeps today's
-- behaviour - Blizzard can reshape these tables in any patch.
--------------------------------------------------------------------------------
local blizzardOrder = {}
function RotationImport.RegisterBlizzardOrder(data)
    if type(data) == "table" then blizzardOrder = data end
end

--- Blizzard's rank for spellID in the current spec (lower = earlier), or nil.
function RotationImport.GetBlizzardRank(spellID)
    local SpellDB = cachedSpellDB or LibStub("JustAC-SpellDB", true)
    cachedSpellDB = SpellDB
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local order = specKey and blizzardOrder[specKey]
    if not order or not spellID then return nil end
    return order[spellID] or order[baseID(spellID)]
end

local function BuildLookup(specKey)
    local rot = Resolved(specKey)
    if not rot then return nil end
    local byCtx = {}
    for ctx, list in pairs(rot) do
        do
            local m = {}
            for i = 1, #list do
                local e = list[i]
                if e and e.id and not m[e.id] then
                    local rec = { rank = i, gates = e.gates, delegated = e.delegated, w = e.w, tank = e.tank,
                                  form = e.form, petPull = e.petPull,
                                  reagent = e.reagent }
                    m[e.id] = rec
                    local b = baseID(e.id)
                    if b ~= e.id and not m[b] then m[b] = rec end
                end
            end
            byCtx[ctx] = m
        end
    end
    lookupCache[specKey] = byCtx
    return byCtx
end

--- Wipe everything derived from the player's build: which lines apply (talents, hero
--- tree), and the talent-DEPENDENT override resolution the lookup bakes in (baseID via
--- ResolveSpellID). A talent change within the same spec must invalidate it - specKey
--- alone doesn't move.
function RotationImport.InvalidateLookup()
    wipe(resolvedCache)
    wipe(lookupCache)
    wipe(empowerCache)
    -- Forever: talents (or a druid's form) may now pick another tree, and the insertable
    -- ranks depend on which ranks are known.
    wipe(installed)
    wipe(insertableCache)
    followingName = nil
end

--------------------------------------------------------------------------------
-- Empower release tier
--------------------------------------------------------------------------------
-- An empowered cast (Evoker's Fire Breath / Eternity Surge, Blood's Consumption) is held
-- and released at a stage. `empower` on an entry is SimC's chosen stage for that line.
-- It is data, never a gate: it does not decide whether to press, only how long to hold.
--
-- Answered WITHOUT a context argument on purpose: the queue's context is not plumbed down
-- to the icon, so a tier is reported only when every context list naming the spell agrees
-- on it. That is the same fail direction Resolve and the generator already take when
-- SimC's own lines disagree, and it means the number on the icon is right or absent, never
-- wrong. The cost: in the shipped data Fire Breath (all three Evoker specs) and Eternity
-- Surge show no tier, because their stage varies with target count or between lines.
-- Consumption and Upheaval do.
local function BuildEmpower(specKey)
    local rot = Resolved(specKey)
    if not rot then return nil end
    local m, seenAt = {}, {}
    for _, list in pairs(rot) do
        do
            for i = 1, #list do
                local e = list[i]
                if e and e.id then
                    -- A spell PRESENT in a list with no tier is a disagreement, not a
                    -- missing data point: SimC named it there and declined to say. Record
                    -- the sighting separately from the value so `nil` still counts.
                    if seenAt[e.id] and m[e.id] ~= e.empower then
                        m[e.id] = false
                    elseif not seenAt[e.id] then
                        m[e.id] = e.empower
                    end
                    seenAt[e.id] = true
                end
            end
        end
    end
    -- Mirror onto each id's common form (baseID), exactly as the rank lookup does, so AC's ids
    -- line up across override chains. Collected first and written after: inserting keys into a
    -- table while pairs() is walking it is undefined in Lua.
    local mirrored
    for id, tier in pairs(m) do
        local b = baseID(id)
        if b ~= id and m[b] == nil then
            mirrored = mirrored or {}
            mirrored[b] = tier
        end
    end
    if mirrored then
        for b, tier in pairs(mirrored) do
            if m[b] == nil then m[b] = tier end
        end
    end
    empowerCache[specKey] = m
    return m
end

--- SimC's release stage for an empowered cast, or nil when there is none or the lists
--- disagree. Plain static data - reads no combat state.
function RotationImport.GetEmpowerTier(spellID)
    if not spellID then return nil end
    local SpellDB = cachedSpellDB
    if not SpellDB then
        SpellDB = LibStub("JustAC-SpellDB", true)
        cachedSpellDB = SpellDB
    end
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return nil end
    local m = empowerCache[specKey] or BuildEmpower(specKey)
    if not m then return nil end
    local tier = m[spellID]
    if tier == nil then tier = m[baseID(spellID)] end
    if tier == false then return nil end   -- contexts disagreed: say nothing
    return tier
end

-- A missing context tier falls back to a broader/base one.
local CTX_FALLBACK = { st = { "st" }, cleave = { "cleave", "aoe", "st" }, aoe = { "aoe", "st" } }

--- { rank, gates, delegated, w, tank, form } for spellID in the current spec + context, or nil
--- (the last three come only from the Forever generator; tank is a rank, w and form are flags).
--- @param context string|nil "st" (default) | "cleave" | "aoe"
function RotationImport.GetEntry(spellID, context)
    if not spellID then return nil end
    -- Lazy module ref: this runs per rotation spell per build in SimC mode, and the
    -- LibStub lookup per call was pure overhead (GetSpecKey memoizes on its own).
    local SpellDB = cachedSpellDB
    if not SpellDB then
        SpellDB = LibStub("JustAC-SpellDB", true)
        cachedSpellDB = SpellDB
    end
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return nil end
    local byCtx = lookupCache[specKey] or BuildLookup(specKey)
    if not byCtx then return nil end
    -- Use the best AVAILABLE context list, then look up ONLY in it. A spell the
    -- generator excluded from that context (e.g. a single-target ability absent from
    -- the AoE list) must sink to unranked - NOT inherit a rank from a broader context.
    local order = CTX_FALLBACK[context or "st"] or CTX_FALLBACK.st
    local m
    for i = 1, #order do
        if byCtx[order[i]] then m = byCtx[order[i]]; break end
    end
    if not m then return nil end
    return m[spellID] or m[baseID(spellID)]
end

--- Is spellID listed only for several targets: absent from this spec's single-target list
--- but present in its cleave or AoE list? False when the spec has no single-target list.
--- Plain static data - reads no combat state.
local WIDE_CONTEXTS = { "cleave", "aoe" }
function RotationImport.IsWideOnly(spellID)
    if not spellID then return false end
    local SpellDB = cachedSpellDB
    if not SpellDB then
        SpellDB = LibStub("JustAC-SpellDB", true)
        cachedSpellDB = SpellDB
    end
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    if not specKey then return false end
    local byCtx = lookupCache[specKey] or BuildLookup(specKey)
    local st = byCtx and byCtx.st
    if not st then return false end
    local b = baseID(spellID)
    if st[spellID] or st[b] then return false end
    for _, ctx in ipairs(WIDE_CONTEXTS) do
        local m = byCtx[ctx]
        if m and (m[spellID] or m[b]) then return true end
    end
    return false
end

--- Does the installed Forever tree name spellID (any rank) in any of its lists, for any number
--- of targets? true where there is no Forever list to ask (retail, no playable tree): only a
--- Forever list is closed to what it names. Plain static data.
function RotationImport.IsNamed(spellID)
    if not spellID then return true end
    local specKey = CurrentSpecKey()
    if not (specKey and foreverTrees[specKey]) then return true end
    local byCtx = lookupCache[specKey] or BuildLookup(specKey)
    if not byCtx then return true end
    local b = baseID(spellID)
    for _, m in pairs(byCtx) do
        if m[spellID] or m[b] then return true end
    end
    return false
end

--- Could spellID be cast in the form the player is in, by its form mask? false only when the
--- player is shapeshifted into a form the spell's mask confirmably leaves out (Moonfire in Bear
--- Form: casting it leaves the form and costs a global cooldown to shift back).
local function CastableInForm(base)
    local mask = formMasks[base]
    if not mask or not GetShapeshiftFormID or not bit then return true end
    local ok, form = pcall(GetShapeshiftFormID)
    if not ok or type(form) ~= "number" or form < 1 or form > 31 then return true end
    return bit.band(mask, 2 ^ (form - 1)) ~= 0
end

--- Does spellID need a shapeshift the player is not in now, no form included (Claw outside Cat
--- Form)? Its form press is the press for now, so the attack is not offered yet. Unknown: false.
function RotationImport.NeedsOtherShape(spellID)
    local base = spellID and RotationImport.RankBase(spellID)
    if not base or not shapeOnly[base] or not GetShapeshiftFormID then return false end
    local ok, form = pcall(GetShapeshiftFormID)
    if not ok or (issecretvalue and issecretvalue(form)) then return false end
    if form == nil or form == 0 then return true end
    return not CastableInForm(base)
end

--- Would casting spellID leave the form the player is in? Unknown: false.
function RotationImport.LeavesForm(spellID)
    return spellID ~= nil and not CastableInForm(RotationImport.RankBase(spellID))
end

--- The abilities the player plays after the form press `formSpellID` on the followed list, best
--- first: those that need a form at all, at their highest known rank. Feral's caster-form list
--- shifts into the bear list. nil when the list keeps no such form.
function RotationImport.PressesAfterForm(formSpellID, context)
    local entry = RotationImport.GetEntry(formSpellID, context)
    if not (entry and entry.form == true) then return nil end
    local specKey = CurrentSpecKey()
    local trees = foreverTrees[specKey]
    local tree = trees and trees[installed[specKey] == "feral_caster" and "feral_bear" or installed[specKey]]
    local list = type(tree) == "table" and (tree[context or "st"] or tree.st)
    if not list then return nil end
    local out, form = {}, RotationImport.RankBase(formSpellID)
    for i = 1, #list do
        local e = list[i]
        if e.id ~= form and not e.form and formMasks[e.id] and not RotationImport.IsBarredByKnown(e) then
            local id = RotationImport.HighestKnownRank(e.id)
            if id then out[#out + 1] = id end
        end
    end
    return out
end

--- Attacks the followed list casts before its form press (Moonfire before Bear Form), at their
--- highest known rank, into `out`. Empty for a list with no form press or that starts with it.
function RotationImport.AttacksBeforeForm(context, out)
    wipe(out)
    local specKey = CurrentSpecKey()
    local tree = specKey and Rot(specKey)
    local list = type(tree) == "table" and (tree[context or "st"] or tree.st)
    if not list then return out end
    for i = 1, #list do
        if list[i].form then return out end
        local id = RotationImport.HighestKnownRank(list[i].id)
        if id then out[#out + 1] = id end
    end
    wipe(out)
    return out
end

--- Should an unlisted spellID stay out of the queue at this context: it cannot be cast in the
--- player's form, or it is a class ability the installed Forever tree's list drops (generated
--- data) and does not name here (a copy may bring it back to some contexts)? Otherwise it
--- would still reach the queue as an unranked filler. Off Forever: always false.
function RotationImport.IsLeftOut(spellID, context)
    if not spellID then return false end
    if RotationImport.NeedsOtherShape(spellID) then return true end
    -- Past that a listed entry is never left out; the reads below are for unlisted ids only.
    if RotationImport.GetEntry(spellID, context) ~= nil then return false end
    local base = RotationImport.RankBase(spellID)
    -- Unlisted and not castable in the current form: an unranked filler that breaks the form.
    if not CastableInForm(base) then return true end
    local specKey = CurrentSpecKey()
    local trees = specKey and leftOut[specKey]
    if not trees then return false end
    Rot(specKey)
    local set = trees[installed[specKey]]
    return (set and (set[spellID] or set[base])) and true or false
end
