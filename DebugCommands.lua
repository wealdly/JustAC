-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Debug Commands Module - Provides diagnostic commands for testing and troubleshooting
local DebugCommands = LibStub:NewLibrary("JustAC-DebugCommands", 39)
if not DebugCommands then return end

--------------------------------------------------------------------------------
-- THE topic registry: `/jac inspect <topic>` -> method, argument spec, one-liner.
--
-- One table, two consumers: the dispatch in Options/Core and the topic list below
-- (`/jac inspect` with no topic). It used to be three hand-kept lists, and they had
-- drifted: nine probes were dispatchable but absent from the help, so the only way
-- to find them was to read the source. A probe you cannot find is a probe you do
-- not have on the day the client changes under you.
--
-- ORDER MATTERS for the listing: entries run roughly general -> specific, so add
-- new ones next to the thing they diagnose rather than at the end.
--------------------------------------------------------------------------------
local INSPECT_TOPICS = {
    { "start",       "StartDiagnostics",         "[question]", "Start THE capture session (runs until stop); a research question id narrows it" },
    { "questions",   "ResearchQuestions",        "[id]", "Research questions and their controls (Research companion)" },
    { "mark",        "MarkScenario",             "<label>", "Timestamp a scenario control in the running diagnostic session" },
    { "stop",        "StopDiagnostics",          "[clear]", "Stop the capture and keep its results for /reload; clear empties the capture log" },
    { "status",      "StatusTopic",              nil, "The capture's state and cost, and a summary of the latest session" },
    { "modules",     "ModuleDiagnostics",        nil,  "Check module health" },
    { "cooldown",    "TestCooldownAPIs",         "[spell]", "Test cooldown APIs (defaults to AC suggestion)" },
    { "defensives",  "DefensiveDiagnostics",     nil,  "Diagnose defensive system" },
    { "interrupts",  "InterruptDiagnostics",     nil,  "Diagnose interrupt/CC queue state" },
    { "auras",       "AuraDiagnostics",          nil,  "Diagnose aura cache state" },
    { "buffs",       "BuffTopic",                nil,  "Diagnose the pre-combat buff checklist (out of combat), with each group member's raid buffs" },
    { "perf",        "PerformanceDiagnostics",   "[reset]", "Queue build rate + threshold-gate cost (requires debug mode)" },
    { "rank",        "RankTopic",                "[selftest]", "Queue context and per-spell ordering ranks, the burst cue, and the last abilities served and used this fight" },
    { "dots",        "DotTopic",                 nil,  "Maintained-DoT tracking and Cooldown Manager curse signals for the current target" },
    { "cdm",         "CdmTopic",                 "[add <spellID>|add all]", "Forever: what the Cooldown Manager tracks, hides or lacks, and whether JustAC can add the rest (add writes them, then /reload; needs the Research companion)" },
    { "talents",     "TalentGuideDiagnostics",   nil,  "Forever: Highlight Next Talent, every gate from the option to the glow (talent window open)" },
    { "character",   "ExportCharacter",          nil,  "Forever: this character (level, ranks, talents, gear) as JSON for the offline list comparison tool (out of combat)" },
    { "gates",       "GateDiagnostics",          "[st|aoe|cleave]", "SimC gates evaluated live with their inputs, plus the buff-window tracker (in combat); a context shows only that list" },
    { "glows",       "GlowInventory",            nil,  "Inventory frames overlapping the queue (orphan-glow reports)" },
    { "maintenance", "MaintenanceProbe",         nil,  "Can the tank maintenance slot bind its aura exactly? (in combat)" },
    { "topoff",      "TopoffWatch",              "[off]", "Watch the between-pulls heal reminder decide (transitions only)" },
    { "immune",      "ImmuneTopic",              "[cc|dot] [clear]", "Mob types learned to be immune to CC, and on Forever creatures immune to a DoT (kept across sessions)" },
    { "identity",    "IdentityProbe",            "[clear]", "Hunt a plain mob identifier: snapshot every readable target surface, diff vs last run" },
    { "profile",     "ProfileTopic",             "[mob|pet] [arm|off|show|clear]", "Recorded by /jac inspect start. Mob types (level, max health, kill times) and your pet's stats per level, for the offline simulator" },
    { "timeline",    "EncounterTimelineProbe",   nil,  "Can we see a big hit coming? Boss-mechanic timeline read" },

    -- Capability probes: run these when a feature stops working and you need to
    -- know whether the CLIENT changed or the addon did.
    { "validate",    "ValidateAssumptions",      nil,  "START HERE if something stopped working: every secrecy/API assumption plus a self-test of each technique the addon rides on" },
    { "errors",      "ErrorCapture",             "[off|clear|show]", "Capture taint/secret errors (run after a fight)" },
    { "secrecy",     "SecrecyTopic",             "[section]", "Measure which combat values read plain vs secret (in AND out of combat); lists its sections" },
    { "threshold",   "ThresholdTopic",           "[health|power percent|section]", "One live health/power threshold verdict (defaults to configured topoff); lists its sections" },
    { "healprobe",   "HealProbe",                "[arm|show|watch]", "Heal-mode party probes: low-bridge, roster gates, curves, AC feed" },
    { "range",       "RangeProbe",               nil,  "Both range APIs vs the current target: spell path, slot path, gap-closer verdict" },
    { "rotation",    "RotationOrderProbe",       nil,  "Is GetRotationSpells' tail live-ordered? (A/B across state)" },
    { "enrage",      "EnrageProbe",              "[off]", "Probe secret-safe enrage detection (DispelType 9 color curve)" },
    { "auradump",    "AuraDumpTopic",            nil,  "EVERY aura on the target: every filter's count, every field, plain vs secret, and what Blizzard's own aura panels expose" },
    { "windowsig",   "WindowSignalProbe",        "[spellID|off]", "Continuous sampler: arm on a self-buff, play in/out of combat, then run bare for per-channel verdicts (secret-window signal hunt)" },
    { "channels",    "ChannelMatrix",            nil,  "Laundering matrix: feed a secret to every sink, read back every getter (in combat)" },
    { "hotkeys",     "HotkeyProbe",              nil,  "Why a queue icon has no keybind (run it WHILE channeling)" },
    { "castdiag",    "CastDiagnostics",          nil,  "Arm a one-shot cast-interruptibility probe" },
}

--------------------------------------------------------------------------------
-- Sections: narrower reads inside one topic (`/jac inspect secrecy frames`), so a related probe
-- is an argument rather than one more topic. { section, method, argument spec, one-liner }; a
-- section whose method is not loaded (the Research companion is absent) is not offered.
--------------------------------------------------------------------------------
local TOPIC_SECTIONS = {
    secrecy = {
        { "map",          "SecrecyMapProbe",          nil, "Out of combat: spells and power types exempt from secrecy" },
        { "auraids",      "AuraInstanceIdsProbe",     nil, "Are aura instance-ID lists plain and countable in combat?" },
        { "cvitems",      "CooldownViewerItemsProbe", nil, "Cooldown Manager item booleans (cooldown flash, buff active, pandemic)" },
        { "frames",       "FrameStateProbe",          nil, "Laundered frame booleans (low health, capped power, absorbs)" },
        { "enginesig",    "EngineSignalsProbe",       nil, "Unused engine signals (batch auras, classifiers, cast-on-me)" },
        { "audioalerts",  "AudioAlertProbe",          nil, "Are the combat audio alerts' stored health and power percents readable?" },
        { "forever",      "ForeverProbe",             nil, "Forever: snapshot of every signal" },
        { "foreverauras", "ForeverAuraProbe",         nil, "Forever: every aura route on player, target and pet" },
    },
    threshold = {
        { "durprobe",     "DurationProbe",            "[spell]", "The scratch-Cooldown readiness probe on a spell" },
        { "durcurve",     "DurationCurveProbe",       "[spellID]", "Duration thresholds: percent and seconds curves, and the value-leak check" },
        { "textlaunder",  "TextLaunderProbe",         nil, "The FontString zero-gate: does secret text launder back plain?" },
        { "healthgate",   "HealthGatePreview",        nil, "Toggle live swatches proving the curve gate tracks health" },
    },
    profile = {
        { "mob",          "MobProfileProbe" },
        { "pet",          "PetProfileProbe" },
    },
    immune = {
        { "cc",           "CCImmunityDB" },
        { "dot",          "DotImmunityDB" },
    },
}

--- Run the section `arg` names, passing on the rest of the text. False when it names none.
--- A section that is not loaded says what it needs.
function DebugCommands.RunSection(addon, topic, arg)
    local name, rest = (arg or ""):match("^(%S+)%s*(.-)$")
    if not name then return false end
    name = name:lower()
    if rest == "" then rest = nil end
    for _, section in ipairs(TOPIC_SECTIONS[topic]) do
        if section[1] == name then
            if type(DebugCommands[section[2]]) == "function" then
                DebugCommands[section[2]](addon, rest)
            else
                addon:Print(topic .. ": '" .. name .. "' needs the optional JustAC_Research companion.")
            end
            return true
        end
    end
    return false
end

local function PrintSections(addon, topic)
    addon:Print("Sections:")
    for _, section in ipairs(TOPIC_SECTIONS[topic]) do
        if type(DebugCommands[section[2]]) == "function" then
            addon:Print(string.format("  /jac inspect %s %s%s - %s", topic, section[1],
                section[3] and (" " .. section[3]) or "", section[4]))
        end
    end
end

function DebugCommands.SecrecyTopic(addon, arg)
    if DebugCommands.RunSection(addon, "secrecy", arg) then return end
    if arg then
        addon:Print("secrecy: no section '" .. arg .. "'")
    else
        DebugCommands.SecrecyProbe(addon)
    end
    PrintSections(addon, "secrecy")
end

function DebugCommands.ThresholdTopic(addon, arg)
    if DebugCommands.RunSection(addon, "threshold", arg) then return end
    DebugCommands.ThresholdDiagnostics(addon, arg)
    PrintSections(addon, "threshold")
end

--- /jac inspect immune [cc|dot] [clear]; with neither named, both.
function DebugCommands.ImmuneTopic(addon, arg)
    if DebugCommands.RunSection(addon, "immune", arg) then return end
    DebugCommands.CCImmunityDB(addon, arg)
    DebugCommands.DotImmunityDB(addon, arg)
end

--------------------------------------------------------------------------------
-- Topics made of several reports, printed in turn.
--------------------------------------------------------------------------------
function DebugCommands.StatusTopic(addon)
    DebugCommands.DiagnosticStatus(addon)
    DebugCommands.DiagnosticReport(addon)
end

function DebugCommands.BuffTopic(addon)
    DebugCommands.PrecombatBuffDiagnostics(addon)
    DebugCommands.GroupBuffProbe(addon)
end

--- `selftest` checks the fight window's own bookkeeping instead.
function DebugCommands.RankTopic(addon, arg)
    if arg and arg:lower() == "selftest" then
        DebugCommands.FightWindowDump(addon, "selftest")
        return
    end
    DebugCommands.ContextRankDiagnostics(addon)
    DebugCommands.BurstDiagnostics(addon)
    DebugCommands.FightWindowDump(addon)
end

function DebugCommands.DotTopic(addon)
    DebugCommands.DotDiagnostics(addon)
    DebugCommands.CurseDiagnostics(addon)
end

--- `add` writes to the Cooldown Manager layout and needs the Research companion.
function DebugCommands.CdmTopic(addon, arg)
    if not arg then DebugCommands.CdmCoverage(addon) end
    if DebugCommands.CdmLayoutProbe then
        DebugCommands.CdmLayoutProbe(addon, arg)
    elseif arg then
        addon:Print("cdm: 'add' needs the optional JustAC_Research companion.")
    end
end

--------------------------------------------------------------------------------
-- The capture session's clock: one ticker drives every read and recorder (Debug/Session.lua).
-- A recorder that used to run its own ticker registers a step here instead; the session calls
-- each step(now) from its clock, timed and inside its budget. Each value is a function, or
-- { fn = step, every = seconds } to run at most that often. A file adding steps wraps this
-- (DebugCommands.SystemReads, optional, is wrapped the same way):
--
--     local baseSteppers = DebugCommands.SessionSteppers
--     function DebugCommands.SessionSteppers()
--         local steps = baseSteppers()
--         steps.maintLog = MaintLogStep
--         return steps
--     end
--
-- A step named after a legacy logger method the session still starts (MobProfileProbe,
-- PetProfileProbe) replaces it: the session no longer starts that logger.
-- Called once per session start, so steps may keep per-session state in their closures.
--------------------------------------------------------------------------------
function DebugCommands.SessionSteppers()
    return {}
end

--- topic -> method name, for the slash dispatch.
function DebugCommands.GetInspectTopics()
    local map = {}
    for i = 1, #INSPECT_TOPICS do
        local topic = INSPECT_TOPICS[i]
        if type(DebugCommands[topic[2]]) == "function" then map[topic[1]] = topic[2] end
    end
    return map
end

--- `/jac inspect` with no topic: every topic this install has, one line each.
function DebugCommands.ShowInspectTopics(addon)
    addon:Print("Usage: /jac inspect <topic>")
    for i = 1, #INSPECT_TOPICS do
        -- Indexed, NOT unpack(): the no-argument rows carry a nil in slot 3, and the
        -- length of a table with a hole is undefined - unpack would truncate them.
        local t = INSPECT_TOPICS[i]
        if type(DebugCommands[t[2]]) == "function" then
            addon:Print(string.format("  %s%s - %s", t[1], t[3] and (" " .. t[3]) or "", t[4]))
        end
    end
end

--------------------------------------------------------------------------------
-- Help
--------------------------------------------------------------------------------
function DebugCommands.ShowHelp(addon)
    addon:Print("Available commands:")
    addon:Print("/jac - Open options")
    addon:Print("/jac toggle - Pause/resume display")
    addon:Print("/jac debug - Toggle debug mode")
    addon:Print("/jac reset - Unlock and undock the panel and move it to its default spot near the target frame (use if you can't find or move it)")
    local Guide = LibStub("JustAC-UIRotationGuide", true)
    if Guide and Guide.HasGuide() then addon:Print("/jac guide - Open the rotation guide for your class") end
    addon:Print("/jac enable - Enable the addon for the current spec (if it was disabled)")
    addon:Print("/jac profile <name> - Switch profile")
    addon:Print("/jac profile list - List profiles")
    addon:Print("/jac find [spell] - Find spell on action bars (defaults to AC suggestion)")
    addon:Print("/jac why <spell> - Explain why a spell is or isn't showing in the queue")
    addon:Print("/jac cdm track-hidden - Move every Cooldown Manager buff set to \"Not displayed\" into a tracked panel, in a JAC layout")
    addon:Print("/jac cdm undo - Switch this spec back to the Cooldown Manager layout it used before")
    addon:Print("/jac hud - Toggle a live diagnostic HUD (context, source, AC pick, buff windows)")
    addon:Print("/jac inspect - List the diagnostics; /jac inspect validate is the one to start with")
    addon:Print("/jac help - Show this help")
end

--------------------------------------------------------------------------------
-- Profile Management
--------------------------------------------------------------------------------
function DebugCommands.ManageProfile(addon, profileAction)
    if not profileAction then
        addon:Print("Usage: /jac profile <name> or /jac profile list")
        return
    end
    
    if profileAction == "list" then
        local profiles = addon.db:GetProfiles()
        if profiles then
            addon:Print("Available profiles:")
            for _, name in ipairs(profiles) do
                local current = (name == addon.db:GetCurrentProfile()) and " |cff00ff00(current)|r" or ""
                addon:Print("  " .. name .. current)
            end
        else
            addon:Print("No profiles available")
        end
    else
        -- SetProfile silently creates unknown profiles; check existence so a
        -- typo doesn't create an empty profile and "reset" all settings.
        local exists = false
        for _, name in ipairs(addon.db:GetProfiles()) do
            if name == profileAction then
                exists = true
                break
            end
        end
        if exists then
            addon.db:SetProfile(profileAction)
            addon:Print("Switched to profile: " .. profileAction)
        else
            addon:Print("Profile not found: " .. profileAction)
        end
    end
end
