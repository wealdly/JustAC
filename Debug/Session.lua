-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- Extends JustAC-DebugCommands; loaded explicitly by JustAC.toc.
local DebugCommands = LibStub("JustAC-DebugCommands", true)
if not DebugCommands then return end
local IsSecret = DebugCommands._Common.IsSecret
local SafeSecret = DebugCommands._Common.SafeSecret
local ProbeRead = DebugCommands._Common.ProbeRead
local PlateScan = DebugCommands._Common.PlateScan
local ProbeLogStore = DebugCommands._Capture.ProbeLogStore
local ProbeLogEmit = DebugCommands._Capture.ProbeLogEmit
local LogProxy = DebugCommands._Capture.LogProxy
local QuietProxy = DebugCommands._Capture.QuietProxy

--------------------------------------------------------------------------------
-- The capture session is one scheduler: a single 0.25 s clock drives every read and every
-- recorder step, so a capture can stay on for hours without costing the player frames.
--
-- A read is `fn` (every tick) or `{ fn = fn, every = seconds, edge = true }`: at most once per
-- `every` seconds, and with `edge` also at once on a combat or context event. `urgent` reads
-- (combat, instance type, restrictions) run every tick and every event: the analyzer books
-- each sample's keys to the context they name. Everything else shares a budget: a tick may
-- spend what the steady-state rate has earned, up to BURST_MS, and a read that would overrun
-- it waits for the next tick (round robin, so nothing starves). The `probeCost` key records
-- what the probe spent, its slowest keys and how often it deferred work.
--------------------------------------------------------------------------------
local TICK_SECONDS = 0.25
-- Steady-state target for reads and steps. The first long capture (Forever, 6.7.0-test.2)
-- spent the whole 1.0 ms/s with every read running late; at 2.5 ms/s (captures 2026-11-29) the
-- reads still asked for about three times the budget and ran up to 5s late, so the costliest
-- intervals were lengthened and this was raised. BURST_MS, not this, bounds a frame.
local BUDGET_MS_PER_SECOND = 4
-- Events that may mark a toggle attack (wand, Auto Shot) switching on or off, or the queued
-- spell changing: recorded only as the trigger of a wand state row.
local TOGGLE_STATE_EVENTS = { "START_AUTOREPEAT_SPELL", "STOP_AUTOREPEAT_SPELL", "CURRENT_SPELL_CAST_CHANGED" }
local BURST_MS = 1.5               -- the most one tick may spend: well under a dropped frame
local DEBT_FLOOR_MS = 6            -- the deepest the allowance may go (recovers in 1.5 s)
local COST_WINDOW_SECONDS = 60     -- probeCost's reporting window
local SETTINGS_SECONDS = 5         -- profile settings: change only when the player edits them
local SLOW_SECONDS = 5             -- build, spec, zone: change on events, re-read as a check
local ERR_RETRY_SECONDS = 60       -- a failed slow read is retried at least this often
local ONCE = math.huge             -- fixed for the session (build, class)
local SLOW_KEYS_SHOWN = 3

-- Recorders that still run their own ticker. A session step of the same name replaces one
-- (see DebugCommands.SessionSteppers). One already running by hand is left to its owner.
-- (The maintenance, pick and top-off recorders and Research's change-only audit samplers are
-- session steps now.) The mob and pet profiles are event-armed flags, so ownership by instance
-- cannot tell a hand restart from the session's own arming for them.
-- The core change-only recorders (MAINT, PICK and TOPOFF rows). No research question asks for
-- their rows, so a focused session leaves them out; Research's own steps narrow themselves.
local CORE_STEPS = { maintLog = true, pickLog = true, topoff = true }
local LEGACY_LOGGERS = {
    { "MobProfileProbe", "_mobProfileOn", start = "arm" },
    { "PetProfileProbe", "_petProfileOn", start = "arm" },
}

--- One scheduled entry from a read or step spec, or nil when the spec has no function.
local function Schedule(key, spec, kind)
    local fn, every, edge, urgent, report = spec, 0, false, false, false
    if type(spec) == "table" then
        fn = spec.fn
        every = tonumber(spec.every) or 0
        edge, urgent, report = spec.edge == true, spec.urgent == true, spec.report == true
    end
    if type(fn) ~= "function" then return nil end
    return { key = key, fn = fn, every = every, edge = edge, urgent = urgent, report = report,
             kind = kind, due = 0, cost = 0 }
end

local function ReadFunction(spec)
    if type(spec) == "table" then return spec.fn end
    return spec
end

local function NewCost(now)
    return { since = now, ms = 0, eventMs = 0, maxCallbackMs = 0, second = math.floor(now),
             secondMs = 0, maxSecondMs = 0, deferred = 0, throttled = 0, maxLate = 0, byKey = {} }
end

-- What the budgeted queue would cost per second if every read and step ran on time: each
-- entry's last measured cost at its own rate. Above the budget, reads run late.
local function QueueDemand(queue)
    local demand = 0
    for _, entry in ipairs(queue or {}) do
        if not entry.dead and entry.every < ONCE then
            demand = demand + entry.cost / math.max(entry.every, TICK_SECONDS)
        end
    end
    return demand
end

local COST_KEYS_SHOWN = 25

-- The whole session's costs, written once at stop: the costliest reads and steps (total ms,
-- runs, interval) and the event handler's cost per event, so intervals are sized from data.
local function SessionCostText(s)
    local entries = {}
    for _, list in ipairs({ s.urgent or {}, s.queue or {} }) do
        for _, entry in ipairs(list) do
            if (entry.totalMs or 0) > 0 then entries[#entries + 1] = entry end
        end
    end
    table.sort(entries, function(a, b) return a.totalMs > b.totalMs end)
    local keys = {}
    for i = 1, math.min(COST_KEYS_SHOWN, #entries) do
        local entry = entries[i]
        local every = "tick"
        if entry.urgent then
            every = "urgent"
        elseif entry.every >= ONCE then
            every = "once"
        elseif entry.every > 0 then
            every = tostring(entry.every)
        end
        keys[i] = string.format("%s:%.2fms/%d@%s", entry.key, entry.totalMs, entry.runs, every)
    end
    local events = {}
    for event in pairs(s.eventCost or {}) do events[#events + 1] = event end
    table.sort(events, function(a, b) return s.eventCost[a] > s.eventCost[b] end)
    local eventText = {}
    for i = 1, math.min(COST_KEYS_SHOWN, #events) do
        eventText[i] = string.format("%s:%.2fms/%d", events[i], s.eventCost[events[i]], s.eventCount[events[i]])
    end
    return string.format("demandMsPerSec=%.3f keys=%s events=%s", QueueDemand(s.queue),
        table.concat(keys, ","), table.concat(eventText, ","))
end

-- Book one callback's time (a tick, an event sample or the event handler) to the window.
local function BookCallback(cost, ms, now, event)
    if event then cost.eventMs = cost.eventMs + ms else cost.ms = cost.ms + ms end
    local second = math.floor(now)
    if second ~= cost.second then
        if cost.secondMs > cost.maxSecondMs then cost.maxSecondMs = cost.secondMs end
        cost.second, cost.secondMs = second, 0
    end
    cost.secondMs = cost.secondMs + ms
    if ms > cost.maxCallbackMs then cost.maxCallbackMs = ms end
end

--- The cost window as a cell, then a fresh window.
local function CostCell(s, now)
    local cost = s.cost
    local window = now - cost.since
    local per = math.max(window, 1)
    local slow = {}
    for key in pairs(cost.byKey) do slow[#slow + 1] = key end
    table.sort(slow, function(a, b) return cost.byKey[a] > cost.byKey[b] end)
    local shown = {}
    for i = 1, math.min(SLOW_KEYS_SHOWN, #slow) do
        shown[i] = string.format("%s:%.3f", slow[i], cost.byKey[slow[i]] / per)
    end
    local text = string.format("window=%d avgMsPerSec=%.3f eventMsPerSec=%.3f maxMsPerSec=%.3f maxCallbackMs=%.3f demandMsPerSec=%.3f maxLateSec=%.1f deferred=%d throttledTicks=%d slow=%s",
        window, cost.ms / per, cost.eventMs / per, math.max(cost.maxSecondMs, cost.secondMs),
        cost.maxCallbackMs, QueueDemand(s.queue), cost.maxLate, cost.deferred, cost.throttled,
        table.concat(shown, ","))
    s.cost = NewCost(now)
    return text
end

-- Chat output stays short: the session's own state, warnings and the next step.
-- Recorders a session starts for itself report to the probe log, not chat.
function DebugCommands.DiagnosticReport(addon)
    local s = DebugCommands._diagnosticSession or DebugCommands._lastDiagnosticSession
        or (_G.JustACGlobal and _G.JustACGlobal.diagnosticSummary)
    if not s then
        addon:Print("diagnostics: no session summary captured")
        if _G.JustACGlobal and _G.JustACGlobal.probeLog and #_G.JustACGlobal.probeLog > 0 then
            addon:Print("  Detailed probeLog entries exist; older captures did not persist report summaries.")
        end
        return
    end
    local question = s.question
    if type(question) == "table" then question = question.id end
    addon:Print(string.format("diagnostics: session %s (%s) - %d samples, %d changes, %d pulls, %d marks, %d read failures",
        s.id, tostring(question or "all"), s.samples, s.changes, s.pulls, s.marks or 0, s.failures))
    if (s.dropped or 0) > 0 then
        addon:Print(string.format("  WARNING: detailed capture is incomplete; %d older log rows were discarded.", s.dropped))
    end
    if s.sampleMs then
        addon:Print(string.format("  sampler ms: total=%.2f mean=%.3f max=%.3f; events ms=%.2f; deferred=%d; battery ms=%.2f",
            s.sampleMs, s.sampleMs / math.max(s.samples, 1), s.sampleMaxMs or 0, s.eventMs or 0,
            s.deferred or 0, s.batteryMs or 0))
    end
    -- The keys a read marks `report`, recorded with the session so a summary read after a
    -- reload prints what that session marked.
    for _, key in ipairs(s.reportKeys or {}) do
        if s.last[key] then addon:Print("  " .. key .. "=" .. s.last[key]) end
    end
    addon:Print("  Observations only: missing or secret reads are not absence. /reload saves; analyze with tools\\analyze_probe.py.")
end

function DebugCommands.DiagnosticStatus(addon)
    local s = DebugCommands._diagnosticSession
    if not s then
        addon:Print("diagnostics: OFF")
        local last = DebugCommands._lastDiagnosticSession
            or (_G.JustACGlobal and _G.JustACGlobal.diagnosticSummary)
        if last then addon:Print("  last session " .. last.id .. "; /jac inspect report for details") end
    else
        local elapsed = GetTime() - s.started
        addon:Print(string.format("diagnostics: ON (%s) session %s, %dm%02ds, %d samples, %d pulls, %d marks",
            s.mode or "general", s.id, math.floor(elapsed / 60), math.floor(elapsed % 60),
            s.samples, s.pulls, s.marks or 0))
        if (s.dropped or 0) > 0 then
            addon:Print(string.format("  WARNING: %d older log rows discarded so far.", s.dropped))
        end
        if s.sampleMs then
            local per = math.max(elapsed, 1)
            addon:Print(string.format("  sampler ms: mean=%.3f max=%.3f; probe cost %.3f ms/s (events %.3f ms/s), %d reads deferred",
                s.sampleMs / math.max(s.samples, 1), s.sampleMaxMs or 0,
                (s.sampleMs - (s.baselineMs or 0)) / per, (s.eventMs or 0) / per, s.deferred or 0))
        end
    end
    -- An error capture started outside a session keeps running independently; say so.
    if DebugCommands._errorCapture ~= nil and not (s and s.ownsErrors) then
        addon:Print("  also running: errors=true")
    end
end

local function ClearLog(addon)
    if DebugCommands._diagnosticSession then
        addon:Print("diagnostics: stop the capture before clearing its log")
        return
    end
    if _G.JustACGlobal then
        _G.JustACGlobal.probeLog = nil
        _G.JustACGlobal.probeLogDropped = nil
        -- The lists the maintenance and pick loggers kept before they wrote here.
        _G.JustACGlobal.maintLog, _G.JustACGlobal.pickLog = nil, nil
    end
    addon:Print("diagnostics: capture log cleared")
end

function DebugCommands.StopDiagnostics(addon, arg)
    if arg and arg:lower() == "clear" then return ClearLog(addon) end
    local s = DebugCommands._diagnosticSession
    if not s then addon:Print("diagnostics: already OFF"); return end
    DebugCommands._diagnosticSession = nil
    s.frame:UnregisterAllEvents()
    s.frame:SetScript("OnEvent", nil)
    s.ticker:Cancel()
    if s.signalCleanup then s.signalCleanup() end
    s.signalReads, s.signalEvent, s.signalCleanup = nil, nil, nil
    local logOnly = LogProxy(addon)
    local quiet = QuietProxy(addon)
    -- Stop only the instance this session started: one the player stopped and restarted by
    -- hand meanwhile is theirs.
    for _, logger in ipairs(LEGACY_LOGGERS) do
        local name, state = logger[1], logger[2]
        local instance = s.loggerInstances and s.loggerInstances[name]
        if instance ~= nil and DebugCommands[state] == instance and DebugCommands[name] then
            DebugCommands[name](quiet, "off")
        end
    end
    if s.ownsErrors and DebugCommands._errorCapture == s.errors then DebugCommands.ErrorCapture(logOnly, "off") end
    -- The key list again, so the analyzer knows what was recorded even after the rolling log
    -- has evicted the start rows.
    if s.keyList then ProbeLogEmit("DIAGNOSTICS KEYS session=" .. s.id .. " keys=" .. s.keyList) end
    ProbeLogEmit(string.format("DIAGNOSTICS STOP session=%s samples=%d changes=%d pulls=%d failures=%d t=%.3f marks=%d",
        s.id, s.samples, s.changes, s.pulls, s.failures, GetTime(), s.marks or 0))
    if s.sampleMs then
        ProbeLogEmit(string.format("DIAGNOSTICS TIMING session=%s samplerMs=%.3f samplerMaxMs=%.3f baselineMs=%.3f eventMs=%.3f deferred=%d throttledTicks=%d auditMs=%.3f auditCount=%d auditMaxMs=%.3f",
            s.id, s.sampleMs, s.sampleMaxMs or 0, s.baselineMs or 0, s.eventMs or 0, s.deferred or 0,
            s.throttled or 0, s.batteryMs or 0, s.batteries or 0, s.batteryMaxMs or 0))
        ProbeLogEmit("DIAGNOSTICS COSTS session=" .. s.id .. " " .. SessionCostText(s))
    end
    DebugCommands._lastDiagnosticSession = s
    if not _G.JustACGlobal then _G.JustACGlobal = {} end
    local summary = {last={}, reportKeys={}}
    for _, key in ipairs({"id", "samples", "changes", "pulls", "failures", "sampleMs", "sampleMaxMs",
        "baselineMs", "eventMs", "deferred", "throttled", "batteryMs", "batteries", "batteryMaxMs",
        "dropped", "marks"}) do
        summary[key] = s[key]
    end
    summary.question = s.question and s.question.id or "all"
    for key, value in pairs(s.last) do summary.last[key] = value end
    for i, key in ipairs(s.reportKeys or {}) do summary.reportKeys[i] = key end
    _G.JustACGlobal.diagnosticSummary = summary
    local elapsed = GetTime() - s.started
    addon:Print(string.format("diagnostics: OFF - session %s, %dm%02ds, %d pulls, %d marks",
        s.id, math.floor(elapsed / 60), math.floor(elapsed % 60), s.pulls, s.marks or 0))
    if (s.dropped or 0) > 0 then
        addon:Print(string.format("  WARNING: detailed capture is incomplete; %d older log rows were discarded.", s.dropped))
    end
    local newErrors = 0
    if DebugCommands.SessionErrorCell then
        newErrors = select(2, DebugCommands.SessionErrorCell(s.id))
    end
    if newErrors > 0 then
        addon:Print(string.format("  %d new Lua/taint error(s) captured; /jac inspect errors show", newErrors))
    end
    addon:Print("  Next: /reload to save, then python tools\\analyze_probe.py (/jac inspect report for a summary)")
end

--------------------------------------------------------------------------------
function DebugCommands.StartDiagnostics(addon, arg)
    if DebugCommands._diagnosticSession then addon:Print("diagnostics: already ON"); return end
    -- One capture. It records every key and row, runs the change-only recorders and takes the
    -- audit battery's snapshot once at its start; it runs until stopped. A question id records
    -- only that question. "full" was a second mode and now names the same capture.
    if arg then arg = arg:match("^%s*(.-)%s*$") end
    if arg == "" or (arg and arg:lower() == "full") then arg = nil end
    local question
    if arg then
        if not DebugCommands.FindResearchQuestion then
            addon:Print("diagnostics: focused captures need the optional JustAC_Research companion.")
            addon:Print("Usage: /jac inspect start (the standard capture)")
            return
        end
        question = DebugCommands.FindResearchQuestion(arg:lower())
        if not question then
            addon:Print("diagnostics: unknown question '" .. arg .. "'. /jac inspect questions lists them.")
            return
        end
        if question.needs then
            addon:Print("diagnostics: '" .. question.id .. "' is not instrumented yet (needs "
                .. question.needs .. ").")
            return
        end
    end
    DebugCommands._diagnosticSerial = (DebugCommands._diagnosticSerial or 0) + 1
    local s = { samples=0, changes=0, pulls=0, failures=0, last={}, started=GetTime(),
        id=date("%Y%m%d-%H%M%S") .. "-" .. DebugCommands._diagnosticSerial,
        question=question, epoch=0, marks=0, mode=(question and "question") or "general",
        ownsErrors=not DebugCommands._errorCapture,
        allowance=BURST_MS, cursor=0, deferred=0, throttled=0, eventMs=0, eventCost={}, eventCount={} }
    s.cost = NewCost(s.started)
    -- The session's rows start with the next one written: the start row. A trim before then
    -- is no loss of this session's, and setup errors wait until after the start row.
    s.firstRow = #ProbeLogStore() + 1
    local setupErrors = {}
    if question then
        s.rowKinds = {}
        for _, kind in ipairs(question.rows or {}) do s.rowKinds[kind] = true end
    end
    DebugCommands._diagnosticSession = s
    local B = LibStub("JustAC-BlizzardAPI", true)
    local DE = LibStub("JustAC-DefensiveEngine", true)
    local RF = LibStub("JustAC-RedundancyFilter", true)
    local PE = LibStub("JustAC-PrecombatEngine", true)
    local SDB = LibStub("JustAC-SpellDB", true)
    local SQ = LibStub("JustAC-SpellQueue", true)
    local RI = LibStub("JustAC-RotationImport", true)
    local profile, pre
    local ROTATION_ENTRY_LIMIT = 12
    local breakdown = {}
    local function compact(fn)
        local status, text = ProbeRead(fn)
        if status == "plain" or status == "nil" then return text end
        return status .. ":" .. text
    end
    -- A client API this build lacks is unavailable, not an error.
    local function guarded(api, fn)
        if type(api) ~= "function" then return "unavailable:API" end
        return compact(fn)
    end
    local function pair(fn)
        local ok, first, second, source = pcall(fn)
        if not ok then return "err:" .. SafeSecret(first), "unknown", "query failed" end
        local function text(value)
            if IsSecret(value) then return "secret:<secret>" end
            return SafeSecret(value)
        end
        return text(first), text(second), text(source)
    end
    local function exists(unit)
        local value = UnitExists(unit)
        if IsSecret(value) then return nil end
        return value and true or false
    end
    local function rendered(icon)
        return icon:IsShown() and icon:GetAlpha() > 0
            and icon.iconTexture and icon.iconTexture:IsShown()
    end
    local function listContext(list)
        if not list then return nil end
        local ids = {}
        for i, id in ipairs(list) do ids[i] = SafeSecret(id) end
        return table.concat(ids, ",")
    end
    local function context()
        return SQ and SQ.DebugContextState and SQ.DebugContextState()
    end
    local function setting(fn) return { every = SETTINGS_SECONDS, fn = fn } end
    local function displayedRead()
        local ids = {}
        for surface, icons in ipairs({addon.spellIcons or {}, addon.defensiveIcons or {}}) do
            for position, icon in ipairs(icons) do
                if rendered(icon) then
                    local label = "main"
                    if surface == 2 then label = "defensive" end
                    local identity = SafeSecret(icon.currentSpellID or icon.spellID or icon.currentID)
                    if icon.isItem then
                        identity = "item:" .. SafeSecret(icon.itemID or icon.currentID)
                    elseif icon.isWaitingSpell or icon.isWaiting then
                        identity = "wait:" .. identity
                    elseif identity == "nil" then
                        identity = "unidentified"
                    end
                    ids[#ids+1] = label .. "[" .. position .. "]=" .. identity
                end
            end
        end
        -- The Threat button (shares the interrupt slot): which press it offered.
        local threat = addon.threatIcon
        if threat and rendered(threat) then
            ids[#ids+1] = "threat[1]=" .. SafeSecret(threat.spellID)
        end
        return table.concat(ids, ",")
    end
    local reads = {
        -- The analyzer's context: read every tick and on every event, never deferred.
        combat={ urgent=true, fn=function() return UnitAffectingCombat("player") end },
        instanceType={ urgent=true, report=true, fn=function() return select(2, GetInstanceInfo()) end },
        -- The game's own named restrictions: the analyzer's context for every key. They change
        -- only on the events that sample at once (a restriction change, a combat edge, a zone),
        -- which drop this memo; SLOW_SECONDS re-reads it as a check on a missed event.
        restrictions={ urgent=true, fn=function()
            local now = GetTime()
            if s.restrictionCell == nil or now - s.restrictionAt >= SLOW_SECONDS then
                s.restrictionCell = DebugCommands.RestrictionCell and DebugCommands.RestrictionCell()
                s.restrictionAt = now
            end
            return s.restrictionCell
        end },
        build={ every=ONCE, report=true, fn=function()
            local v, b = GetBuildInfo(); return tostring(v) .. "." .. tostring(b)
        end },
        interface={ every=ONCE, fn=function() return select(4, GetBuildInfo()) end },
        project={ every=ONCE, fn=function() return WOW_PROJECT_ID end },
        forever={ every=ONCE, fn=function() return B and B.IsForever and B.IsForever() end },
        addonVersion={ every=ONCE, fn=function()
            return C_AddOns and C_AddOns.GetAddOnMetadata("JustAC", "Version")
        end },
        class={ every=ONCE, report=true, fn=function() return select(2, UnitClass("player")) end },
        researchAvailable={ every=ONCE, report=true, fn=function() return DebugCommands.CombatSignalReads ~= nil end },
        level={ every=SLOW_SECONDS, edge=true, report=true, fn=function() return UnitLevel("player") end },
        spec={ every=SLOW_SECONDS, edge=true, report=true, fn=function()
            return SDB and SDB.GetSpecKey and SDB.GetSpecKey()
        end },
        form={ every=1, edge=true, fn=function() return GetShapeshiftForm() end },
        resting={ every=SLOW_SECONDS, edge=true, fn=function() return IsResting() end },
        dead=function() return UnitIsDeadOrGhost("player") end,
        mounted={ every=1, fn=function() return IsMounted() end },
        vehicle={ every=1, fn=function() return UnitInVehicle("player") end },
        groupSize={ every=SLOW_SECONDS, edge=true, fn=function() return GetNumGroupMembers() end },
        -- Can UNIT_AURA's removed-instance list end a buff timer here? How it has read so
        -- far, out of combat and in combat: none / plain / secret / mixed (RedundancyFilter).
        -- Categories, not counts: a count changes on every aura event.
        auraRemovals={ every=1, fn=function()
            local removals = RF and RF._removalReads
            if not removals then return nil end
            local function kind(plain, secret)
                if plain > 0 and secret > 0 then return "mixed" end
                if plain > 0 then return "plain" end
                if secret > 0 then return "secret" end
                return "none"
            end
            return "outOfCombat=" .. kind(removals.plain - removals.plainCombat, removals.secret - removals.secretCombat)
                .. " inCombat=" .. kind(removals.plainCombat, removals.secretCombat)
        end },
        -- Threat as the game exposes it (research question "threat"): the tank signals,
        -- the target's state, lead and detailed values with their secrecy predicates, and a
        -- tally of the visible plates' states. Each cell is a plain/secret/error probe read;
        -- an API this client lacks reads unavailable.
        threat={ every=1, edge=true, fn=function()
            local secrets = C_Secrets or {}
            local parts = {
                "tankAura=" .. guarded(UnitHasEffectivelyTankAura, function()
                    return UnitHasEffectivelyTankAura("player")
                end),
                "role=" .. guarded(UnitGroupRolesAssigned, function() return UnitGroupRolesAssigned("player") end),
                "pet=" .. tostring(exists("pet")),
            }
            if exists("target") then
                local function on(api) return guarded(api, function() return api("player", "target") end) end
                parts[#parts + 1] = "stateSecret=" .. on(secrets.ShouldUnitThreatStateBeSecret)
                parts[#parts + 1] = "valuesSecret=" .. on(secrets.ShouldUnitThreatValuesBeSecret)
                parts[#parts + 1] = "state=" .. on(UnitThreatSituation)
                parts[#parts + 1] = "lead=" .. on(UnitThreatLeadSituation)
                for i, name in ipairs({ "tanking", "status", "scaled", "raw", "rawThreat" }) do
                    parts[#parts + 1] = name .. "=" .. guarded(UnitDetailedThreatSituation, function()
                        return (select(i, UnitDetailedThreatSituation("player", "target")))
                    end)
                end
                parts[#parts + 1] = "ofLead=" .. on(UnitThreatPercentageOfLead)
            end
            local tally = { listed=0, secret=0, failed=0 }
            for _, plate in ipairs(PlateScan()) do
                if plate.exists then
                    if plate.threatStatus == "err" then
                        tally.failed = tally.failed + 1
                    elseif plate.threatStatus == "secret" then
                        tally.secret = tally.secret + 1
                    elseif type(plate.threat) == "number" then
                        tally.listed = tally.listed + 1
                        tally[plate.threat] = (tally[plate.threat] or 0) + 1
                    end
                end
            end
            parts[#parts + 1] = string.format("plates=%d s0=%d s1=%d s2=%d s3=%d platesSecret=%d platesFailed=%d",
                tally.listed, tally[0] or 0, tally[1] or 0, tally[2] or 0, tally[3] or 0, tally.secret, tally.failed)
            return table.concat(parts, " ")
        end },
        difficulty={ every=SLOW_SECONDS, edge=true, fn=function() return select(3, GetInstanceInfo()) end },
        instanceID={ every=SLOW_SECONDS, edge=true, fn=function() return select(8, GetInstanceInfo()) end },
        mapID={ every=SLOW_SECONDS, edge=true, report=true, fn=function()
            return C_Map and C_Map.GetBestMapForUnit("player")
        end },
        targetExists=function() return UnitExists("target") end,
        targetHostile=function() return UnitCanAttack("player", "target") end,
        targetDead=function() return UnitIsDeadOrGhost("target") end,
        targetFriendly=function() return UnitIsFriend("player", "target") end,
        targetContext={ every=1, edge=true, report=true, fn=function()
            local present = exists("target")
            if present == nil then return "unknown target" end
            if not present then return nil end
            return string.format("type=%s typeID=%s classification=%s level=%s",
                compact(function() return UnitCreatureType and (UnitCreatureType("target")) end),
                compact(function() return UnitCreatureType and select(2, UnitCreatureType("target")) end),
                compact(function() return UnitClassification and UnitClassification("target") end),
                compact(function() return UnitLevel("target") end))
        end },
        queueContext={ report=true, fn=function()
            local ctx = context()
            if not ctx then return nil end
            return string.format("simc=%s enemies=%s outOfMelee=%s dying=%s execute=%s pick=%s lowValue=%s holdsRange=%s rangedSwap=%s onTheMove=%s",
                SafeSecret(ctx.simcCtx), SafeSecret(ctx.enemies), SafeSecret(ctx.outOfMelee),
                SafeSecret(ctx.dying), SafeSecret(ctx.execute), SafeSecret(ctx.pickID),
                SafeSecret(ctx.lowValueTarget), SafeSecret(ctx.holdsRange), SafeSecret(ctx.rangedSwap), SafeSecret(ctx.onTheMove))
        end },
        enemyProvenance={ every=1, edge=true, report=true, fn=function()
            -- The engaged count and its per-plate reasons come from the queue's own scan.
            if not (B and B.GetEngagedEnemyCount) then return nil end
            -- No plate at all, readable or not: that scan would find nothing either.
            if #PlateScan() == 0 then
                return "plates=0 hostile=0 threat=0 unknown=0 helper=0 widened=0 inCombatOthers=0"
            end
            local count = B.GetEngagedEnemyCount(breakdown)
            return string.format("plates=%d hostile=%d threat=%d unknown=%d helper=%d widened=%d inCombatOthers=%d",
                breakdown.plates, breakdown.hostile, breakdown.threat, breakdown.unknown, count,
                breakdown.widened, breakdown.others)
        end },
        aggroRange=function()
            if not (SDB and SDB.GetAggroRangeState and SDB.IsTargetWithin) then return nil end
            local applies, reason = SDB.GetAggroRangeState()
            return string.format("applies=%s reason=%s within5=%s",
                tostring(applies), tostring(reason), compact(function() return SDB.IsTargetWithin(5) end))
        end,
        -- Among the heaviest reads and the longest row (0.7 ms a read, 2026-11-29 captures):
        -- every two seconds, and at once on a context event.
        rotationEligibility={ every=2, edge=true, fn=function()
            if not (RI and RI.GetRotationGated and B) then return nil end
            local ctx = context()
            local listContextName = ctx and ctx.simcCtx
            if listContextName ~= "aoe" and listContextName ~= "cleave" then listContextName = "st" end
            local list = RI.GetRotationGated(listContextName)
            if not list then return "context=" .. listContextName .. " entries=0" end
            local shown = {}
            for position, icon in ipairs(addon.spellIcons or {}) do
                if rendered(icon) then
                    local id = icon.currentSpellID or icon.spellID or icon.currentID
                    if id ~= nil and not IsSecret(id) and shown[id] == nil then shown[id] = position end
                end
            end
            local resCount, resMax, resName
            if B.GetClassResourcePoints then resCount, resMax, resName = B.GetClassResourcePoints() end
            local count = math.min(#list, ROTATION_ENTRY_LIMIT)
            local rows = {"context=" .. listContextName .. " entries=" .. #list}
            local scanner = LibStub("JustAC-ActionBarScanner", true)
            for i = 1, count do
                local entry = list[i]
                local id = entry.id
                local rank = (RI.HighestKnownRank and RI.HighestKnownRank(id)) or id
                local usable = C_Spell and C_Spell.IsSpellUsable
                local rawUsable, rawPower = pair(function()
                    if usable then return usable(rank) end
                end)
                local helperUsable, helperPower, helperSource = pair(function()
                    return B.IsSpellUsable(rank, true)
                end)
                local ready, readySource = pair(function()
                    if B.IsSpellReady then return B.IsSpellReady(rank) end
                end)
                local gate = "none"
                if entry.gates then
                    gate = compact(function()
                        if not SQ or not SQ._SimcGateBlocks then return nil end
                        if SQ._SimcGateBlocks(entry.gates, resCount, resName, resMax) then return "block" end
                        return "ok"
                    end)
                end
                rows[#rows+1] = string.format("%d:%s>%s raw=%s/%s helper=%s/%s ready=%s/%s range=%s gate=%s%s q=%s source=%s slot=%s action=%s",
                    i, SafeSecret(id), SafeSecret(rank),
                    rawUsable, rawPower, helperUsable, helperPower, ready, readySource,
                    compact(function() return B.AbilityInRange and B.AbilityInRange(rank) end),
                    gate, entry.delegated and "/delegated" or "",
                    tostring(shown[rank] or shown[id] or "-"), helperSource,
                    compact(function()
                        return scanner and scanner.GetDirectSlotForSpell(rank)
                    end),
                    compact(function()
                        if not B.GetActionBarUsability then return nil end
                        local actionUsable, actionPower, actionSource = pair(function()
                            return B.GetActionBarUsability(rank)
                        end)
                        return actionUsable .. "/" .. actionPower .. "/" .. actionSource
                    end))
            end
            if #list > count then rows[#rows+1] = "truncated=" .. (#list - count) end
            return table.concat(rows, "; ")
        end },
        -- Which timer each held icon drew ("spell:kind:source"): the engine's own (aura
        -- container, aura or totem DurationObject), our estimate, or none. See AuraClock.
        auraClock={ report=true, fn=function()
            local clock = LibStub("JustAC-AuraClock", true)
            if not clock then return nil end
            return clock.Debug()
        end },
        -- Predictions scored against what happened (SpellQueue: what is about to happen):
        -- the enemy's swing gap and the error of the last prediction, the target's closing
        -- speed, how far ahead its arrival was called and how far off, and the delay from
        -- arrival to the first swing. One row per change, so per swing or bracket crossing.
        foresight={ report=true, fn=function()
            local queue = LibStub("JustAC-SpellQueue", true)
            return queue and queue.DebugForesight and queue.DebugForesight() or nil
        end },
        -- The shared time-left band (shadow: no rule uses it) beside the tests the rules use
        -- today: where "fits" disagrees with "today" is where one rule would decide differently.
        -- Beside it, the learned kill-time estimate (KillTime, display only): band, expected kill,
        -- typical even kill and its basis, time left.
        timeLeft={ report=true, fn=function()
            local queue = LibStub("JustAC-SpellQueue", true)
            local shadow = queue and queue.DebugTimeLeft and queue.DebugTimeLeft() or nil
            local killTime = LibStub("JustAC-KillTime", true)
            local learned = killTime and killTime.Describe and killTime.Describe() or nil
            if not learned then return shadow end
            return (shadow and (shadow .. " ") or "") .. "learned{" .. learned .. "}"
        end },
        weaponComparison={ report=true, fn=function()
            local ctx = context()
            if not ctx then return nil end
            return string.format("basis=precombat-baseline minSpellGain=1.20x reason=%s spell=%s fillerChoice=%s spellDPS=%s weaponDPS=%s hitRate=%s manaRegen=%s",
                SafeSecret(ctx.weaponReason), SafeSecret(ctx.weaponLead), SafeSecret(ctx.weaponID),
                SafeSecret(ctx.weaponSpellDPS), SafeSecret(ctx.weaponDPS),
                SafeSecret(ctx.weaponHitRate), SafeSecret(ctx.weaponManaRegen))
        end },
        -- Mana efficiency as the queue decided it. The engaged count is queueContext's.
        efficiency={ report=true, fn=function()
            local ctx = context()
            if not ctx then return nil end
            return string.format("reason=%s id=%s manaBelow=%s decision=%s source=%s combatSeconds=%s baseSeconds=%s reach=%s candidates=%s",
                SafeSecret(ctx.efficiencyReason), SafeSecret(ctx.efficiencyID), SafeSecret(ctx.efficiencyManaBelow),
                SafeSecret(ctx.efficiencyResourceDecision), SafeSecret(ctx.efficiencyRecoverySource),
                SafeSecret(ctx.efficiencyFullSeconds), SafeSecret(ctx.efficiencyBaseFullSeconds),
                SafeSecret(ctx.efficiencyRange), SafeSecret(ctx.efficiencyCandidates))
        end },
        efficiencySettings={ every=SETTINGS_SECONDS, report=true, fn=function()
            if not profile then return nil end
            return string.format("mode=%s manaThreshold=%s recoverySeconds=%s",
                SafeSecret(profile.efficiencyMode or "off"), SafeSecret(profile.efficiencyManaThreshold or 40),
                SafeSecret(profile.efficiencyRecoverySeconds or 10))
        end },
        manualMode=setting(function() return profile and profile.isManualMode end),
        leadMode={ every=SETTINGS_SECONDS, report=true, fn=function()
            return SQ and SQ.LeadMode and SQ.LeadMode(profile)
        end },
        maxIcons=setting(function() return SQ and SQ.GetEffectiveMaxIcons and SQ.GetEffectiveMaxIcons(profile) end),
        defensivesEnabled=setting(function() return profile and profile.defensives and profile.defensives.enabled end),
        defensiveDisplayMode=setting(function()
            return profile and profile.defensives and profile.defensives.displayMode
        end),
        defensiveGlowMode=setting(function() return profile and profile.defensives and profile.defensives.glowMode end),
        petRecoveryList=setting(function() return DE and listContext(DE.GetClassSpellList(addon, "petRezSpells")) end),
        defensiveList=setting(function() return DE and listContext(DE.GetClassSpellList(addon, "defensiveSpells")) end),
        customList=setting(function()
            local cq = SDB and SDB.GetCustomList and SDB.GetCustomList(profile)
            if cq then return tostring(cq.enabled) .. ":" .. (listContext(cq.spells) or "absent") end
        end),
        blacklist=setting(function()
            if not profile or not profile.blacklistedSpells then return nil end
            local spec = SDB and SDB.GetSpecKey and SDB.GetSpecKey()
            local blacklist = spec and profile.blacklistedSpells[spec]
            if not blacklist then return nil end
            local entries = {}
            for id, flags in pairs(blacklist) do
                local value = SafeSecret(flags)
                if type(flags) == "table" then
                    value = "fixedQueue=" .. SafeSecret(flags.fixedQueue)
                end
                entries[#entries+1] = SafeSecret(id) .. ":" .. value
            end
            table.sort(entries)
            return table.concat(entries, ",")
        end),
        aurasSecret=function() return B and B.AreAurasSecret() end,
        cooldownsSecret=function() return B and B.AreCooldownsSecret() end,
        healthThreshold={ every=SETTINGS_SECONDS, report=true, fn=function() return pre and pre.topoffThreshold end },
        topoffEnabled=setting(function() return pre and pre.topoffHeal end),
        healthBelow={ report=true, fn=function()
            if B and pre and pre.topoffThreshold then
                return B.IsUnitHealthBelow("player", pre.topoffThreshold)
            end
        end },
        healthSource={ report=true, fn=function()
            if B and pre and pre.topoffThreshold then
                return select(2, B.IsUnitHealthBelow("player", pre.topoffThreshold))
            end
        end },
        powerType={ every=1, edge=true, report=true, fn=function() return UnitPowerType("player") end },
        powerBelow50={ report=true, fn=function() return B and B.IsUnitPowerBelow("player", 50) end },
        healUrgencyBelow50={ report=true, fn=function() return B and B.IsUnitHealthBelow("player", 50) end },
        healUrgencySource=function()
            if B then return select(2, B.IsUnitHealthBelow("player", 50)) end
        end,
        recoveryHealthThreshold={ every=SETTINGS_SECONDS, report=true, fn=function()
            return PE and PE.GetRecoveryThresholds and PE.GetRecoveryThresholds()
        end },
        recoveryManaThreshold={ every=SETTINGS_SECONDS, report=true, fn=function()
            if PE and PE.GetRecoveryThresholds then
                return select(2, PE.GetRecoveryThresholds(pre and pre.recoveryManaThreshold))
            end
        end },
        recoveryHealthBelow={ report=true, fn=function()
            if B and PE and PE.GetRecoveryThresholds and B.IsForever() then
                local pct = PE.GetRecoveryThresholds()
                return B.IsUnitHealthBelow("player", pct)
            end
        end },
        recoveryManaBelow={ report=true, fn=function()
            if B and PE and PE.GetRecoveryThresholds and B.IsForever() then
                local mana = Enum.PowerType.Mana
                local maximum = UnitPowerMax("player", mana)
                if IsSecret(maximum) then return "unknown mana capacity" end
                if not maximum or maximum <= 0 then return "not applicable: no mana" end
                local _, pct = PE.GetRecoveryThresholds(pre and pre.recoveryManaThreshold)
                return B.IsUnitPowerBelow("player", pct, mana)
            end
        end },
        pet={ every=1, edge=true, fn=function() return B and B.GetPetStatus() end },
        topoffOffer=function() return PE and PE.offeredTopoffHeal end,
        healthBand=function() return DE and DE.GetHealthBandInfo and DE.GetHealthBandInfo() end,
        healthBandSource=function()
            if DE and DE.GetHealthBandInfo then return select(2, DE.GetHealthBandInfo()) end
        end,
        petReminder={ every=1, fn=function()
            if DE and DE.GetPetReminderState then
                local eligible, reason = DE.GetPetReminderState(addon)
                return tostring(eligible) .. ":" .. tostring(reason)
            end
        end },
        auraComplete=function() local c = RF and RF.GetAuraCache(); return c and c.complete end,
        displayed=displayedRead,
        defensiveGlow=function()
            local states = {}
            for position, icon in ipairs(addon.defensiveIcons or {}) do
                if rendered(icon) then
                    states[#states+1] = string.format("[%d] id=%s mode=%s primary=%s waiting=%s applied=%s reason=%s",
                        position, SafeSecret(icon.currentID), SafeSecret(icon.defGlowMode),
                        SafeSecret(icon.defShowGlow), SafeSecret(icon.isWaiting),
                        SafeSecret(icon.appliedDefGlowState), SafeSecret(icon.defGlowReason))
                end
            end
            return table.concat(states, ";")
        end,
        -- The defensive queue's situation read: why slot 1 shows WAIT or not.
        defensiveCall=function()
            return DE and DE.GetCallInfo and DE.GetCallInfo()
        end,
        -- The canary reads (validate's probes every session) are registered by
        -- Debug/Validation.lua through SystemReads, merged below.
        -- This session's taint blocks and Lua errors, from the error capture.
        sessionErrors={ every=SLOW_SECONDS, edge=true, fn=function()
            return DebugCommands.SessionErrorCell and (DebugCommands.SessionErrorCell())
        end },
        -- What the probe itself cost over the last window (see CostCell).
        probeCost={ every=COST_WINDOW_SECONDS, report=true, fn=function()
            return CostCell(s, GetTime())
        end },
    }
    if DebugCommands.CombatSignalReads then
        s.signalReads, s.signalEvent, s.signalCleanup =
            DebugCommands.CombatSignalReads(ReadFunction(reads.displayed))
    else
        s.signalReads = {}
    end
    for key, read in pairs(s.signalReads) do reads[key] = read end
    if DebugCommands.SystemReads then
        -- Merged after the core reads, so a system read of the same key wins.
        local ok, extra = pcall(DebugCommands.SystemReads, addon)
        if ok and type(extra) == "table" then
            for key, read in pairs(extra) do reads[key] = read end
        elseif not ok then
            setupErrors[#setupErrors + 1] = "SystemReads: " .. SafeSecret(extra)
        end
    end
    local keys = {}
    local missing = {}
    if question then
        local wanted = {}
        for _, key in ipairs(DebugCommands.RESEARCH_CORE_KEYS or {}) do wanted[key] = true end
        for _, key in ipairs(question.keys or {}) do
            wanted[key] = true
            if not reads[key] then missing[#missing+1] = key end
        end
        for key in pairs(wanted) do
            if reads[key] then keys[#keys+1] = key end
        end
    else
        for key in pairs(reads) do keys[#keys+1] = key end
    end
    table.sort(keys)
    table.sort(missing)
    -- The schedule: urgent reads first every time, then one round-robin queue of the rest.
    local urgent, queue = {}, {}
    s.reportKeys = {}
    for _, key in ipairs(keys) do
        local entry = Schedule(key, reads[key], "read")
        if entry then
            if entry.urgent then urgent[#urgent + 1] = entry else queue[#queue + 1] = entry end
            if entry.report then s.reportKeys[#s.reportKeys + 1] = key end
        end
    end
    -- Research's steps run in focused sessions too: their owner narrows them to the running
    -- question (it filters its audit samplers to the question's list). The core recorders do not.
    local steppers = {}
    if DebugCommands.SessionSteppers then
        local ok, found = pcall(DebugCommands.SessionSteppers)
        if ok and type(found) == "table" then
            steppers = found
        elseif not ok then
            setupErrors[#setupErrors + 1] = "SessionSteppers: " .. SafeSecret(found)
        end
    end
    local stepNames = {}
    for name in pairs(steppers) do
        if not (question and CORE_STEPS[name]) then stepNames[#stepNames + 1] = name end
    end
    table.sort(stepNames)
    for _, name in ipairs(stepNames) do
        local entry = Schedule("step." .. name, steppers[name], "step")
        if entry then queue[#queue + 1] = entry end
    end
    s.urgent, s.queue = urgent, queue
    local clock = debugprofilestop
    local function header(tag)
        local now = GetTime()
        ProbeLogEmit(string.format("DIAG session=%s sample=%d elapsed=%.2f t=%.3f epoch=%d %s pull=%d",
            s.id, s.samples, now - s.started, now, s.epoch, tag, s.pulls))
    end
    local function observe(tag)
        local now = GetTime()
        s.samples = s.samples + 1
        profile = addon:GetProfile()
        pre = profile and profile.precombatBuffs
        local baseline = tag == "BASELINE"
        local event = tag ~= "SAMPLE" and not baseline
        local emitted = tag ~= "SAMPLE"
        if emitted then header(tag) end
        local spent = 0
        local function take(entry)
            local started = clock and clock()
            local status, text
            if entry.kind == "step" then
                local ok, err = pcall(entry.fn, now)
                if not ok then
                    entry.dead = true
                    ProbeLogEmit("FOCUS SAMPLE ERROR: " .. entry.key .. ": " .. SafeSecret(err))
                end
            else
                status, text = ProbeRead(entry.fn)
            end
            if started then
                local elapsed = clock() - started
                entry.cost = elapsed
                spent = spent + elapsed
                s.cost.byKey[entry.key] = (s.cost.byKey[entry.key] or 0) + elapsed
                entry.totalMs = (entry.totalMs or 0) + elapsed
                entry.runs = (entry.runs or 0) + 1
            end
            if entry.lateSince then
                local late = now - entry.lateSince
                if late > s.cost.maxLate then s.cost.maxLate = late end
                entry.lateSince = nil
            end
            local wait = entry.every
            if status == "err" and wait > ERR_RETRY_SECONDS then wait = ERR_RETRY_SECONDS end
            entry.due = now + wait
            if not status then return end
            local cell = status .. ":" .. text
            local changed = s.last[entry.key] ~= cell
            if changed or baseline then
                if changed then
                    s.changes = s.changes + 1
                    if status == "err" then s.failures = s.failures + 1 end
                end
                if not emitted then
                    header(tag)
                    emitted = true
                end
                ProbeLogEmit("  " .. entry.key .. "=" .. cell)
                s.last[entry.key] = cell
            end
        end
        for _, entry in ipairs(urgent) do take(entry) end
        -- Urgent reads (the context keys) always run and are reported in probeCost, but they are
        -- not charged to the allowance: charged, an overrunning urgent read would keep it in
        -- debt and starve every other read and step, probeCost included.
        local urgentSpent = spent
        -- The baseline reads everything once, unbudgeted: it runs when the player starts the
        -- capture, not during play.
        local room = s.allowance   -- urgent spend this tick is exempt, like the debt below
        local taken, firstDeferred = 0, nil
        local count = #queue
        for offset = 0, count - 1 do
            local index = (s.cursor + offset) % count + 1
            local entry = queue[index]
            if not entry.dead
               and (baseline or entry.every == 0 or now >= entry.due or (event and entry.edge)) then
                -- The first due read (where the cursor waits after a deferral) runs whenever any
                -- allowance is left, so a heavy read cannot be starved by cheaper ones behind it.
                if baseline or not clock or taken + entry.cost <= room
                   or (taken == 0 and not firstDeferred and s.allowance > 0) then
                    local before = spent
                    take(entry)
                    taken = taken + (spent - before)
                else
                    -- Due now: it goes first next tick, even when an event made it due.
                    entry.due = 0
                    if not entry.lateSince then entry.lateSince = now end
                    s.deferred = s.deferred + 1
                    s.cost.deferred = s.cost.deferred + 1
                    if not firstDeferred then firstDeferred = index end
                end
            end
        end
        if firstDeferred then
            s.cursor = firstDeferred - 1
            s.throttled = s.throttled + 1
            s.cost.throttled = s.cost.throttled + 1
        end
        -- Debt is bounded; urgent spend is left out (see above), so the rest always recovers.
        if not baseline then s.allowance = math.max(-DEBT_FLOOR_MS, s.allowance - (spent - urgentSpent)) end
        if baseline then
            if not _G.JustACGlobal then _G.JustACGlobal = {} end
            local saved = {id=s.id, last={}}
            for key, value in pairs(s.last) do saved.last[key] = value end
            _G.JustACGlobal.diagnosticBaseline = saved
        end
    end
    -- The rolling log dropped some of this session's own rows: write every current value
    -- again (no reads), out of combat, so a long capture still holds each key's value.
    local function checkpoint()
        s.checkpointDue = nil
        s.samples = s.samples + 1
        header("CHECKPOINT")
        for _, key in ipairs(keys) do
            local cell = s.last[key]
            if cell then ProbeLogEmit("  " .. key .. "=" .. cell) end
        end
    end
    local function sample(tag)
        local started = clock and clock()
        local ok, err = pcall(observe, tag)
        if started then
            local elapsed = clock() - started
            s.sampleMs = (s.sampleMs or 0) + elapsed
            if tag == "BASELINE" then
                s.baselineMs = elapsed
            else
                s.sampleMaxMs = math.max(s.sampleMaxMs or 0, elapsed)
                BookCallback(s.cost, elapsed, GetTime(), false)
            end
        end
        if not ok then
            s.failures = s.failures + 1
            ProbeLogEmit("DIAGNOSTICS ERROR: " .. SafeSecret(err))
            addon:Print("diagnostics: sampler failed: " .. SafeSecret(err))
            DebugCommands.StopDiagnostics(addon)
        end
    end
    s.frame = CreateFrame("Frame")
    s.frame:RegisterEvent("PLAYER_REGEN_DISABLED")
    s.frame:RegisterEvent("PLAYER_REGEN_ENABLED")
    s.frame:RegisterEvent("SPELL_UPDATE_COOLDOWN")
    for _, event in ipairs({"UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP",
        "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP",
        "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_INTERRUPTIBLE", "UNIT_SPELLCAST_NOT_INTERRUPTIBLE"}) do
        s.frame:RegisterUnitEvent(event, "target")
    end
    if s.signalEvent then
        s.frame:RegisterUnitEvent("UNIT_COMBAT", "player")
        for _, event in ipairs({"ACTION_RANGE_CHECK_UPDATE", "SPELL_RANGE_CHECK_UPDATE",
            "UI_ERROR_MESSAGE", "DAMAGE_METER_COMBAT_SESSION_UPDATED",
            "DAMAGE_METER_CURRENT_SESSION_UPDATED", "DAMAGE_METER_RESET",
            "ACTIONBAR_SLOT_CHANGED", "SPELLS_CHANGED", "PLAYER_EQUIPMENT_CHANGED", "CVAR_UPDATE",
            -- A creature's emote (a flee: "attempts to run away in fear"), with its sender's GUID.
            "CHAT_MSG_MONSTER_EMOTE"}) do
            s.frame:RegisterEvent(event)
        end
        if B and B.IsForever and B.IsForever() then
            s.frame:RegisterEvent("PLAYER_SWING")
            if C_SwingTimer then s.frame:RegisterEvent("PLAYER_SWING_RANGE_UPDATE") end
            -- Do these mark a toggle attack switching on or off as it happens? The wand state
            -- row names the event that first saw each change, so a capture answers it before
            -- the queue stops polling that state. pcall: not every build has every one.
            for _, event in ipairs(TOGGLE_STATE_EVENTS) do pcall(s.frame.RegisterEvent, s.frame, event) end
        end
        for _, event in ipairs({"UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED", "UNIT_SPELLCAST_DELAYED",
            "UNIT_SPELLCAST_FAILED", "UNIT_SPELLCAST_FAILED_QUIET"}) do
            s.frame:RegisterUnitEvent(event, "player")
        end
        -- Re-registering replaces the unit list: keep the target and add the player's starts.
        s.frame:RegisterUnitEvent("UNIT_SPELLCAST_START", "target", "player")
        -- Lockout auras (Weakened Soul, Forbearance) come and go on the player; the look-ahead
        -- probe also times target debuffs, resource updates and the target's combat results.
        s.frame:RegisterUnitEvent("UNIT_AURA", "player", "target")
        s.frame:RegisterUnitEvent("UNIT_POWER_FREQUENT", "player")
        s.frame:RegisterUnitEvent("UNIT_COMBAT", "player", "target")
    end
    for _, event in ipairs({"PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "GROUP_ROSTER_UPDATE",
        "PLAYER_TARGET_CHANGED", "UPDATE_SHAPESHIFT_FORM", "UNIT_PET", "PLAYER_LEVEL_UP"}) do
        s.frame:RegisterEvent(event)
    end
    -- A restriction starting or ending (encounter, Mythic+, PvP match, map) samples at once, so
    -- every key is booked to the context it was read in. Absent on a client without it.
    pcall(s.frame.RegisterEvent, s.frame, "ADDON_RESTRICTION_STATE_CHANGED")
    s.frame:SetScript("OnEvent", function(_, event, unit, a, b, c, d, ...)
        if DebugCommands._diagnosticSession ~= s then return end
        if event == "UNIT_PET" and unit ~= "player" then return end
        if event == "PLAYER_TARGET_CHANGED" then s.epoch = s.epoch + 1 end
        if s.signalEvent then
            local started = clock and clock()
            s.signalEvent(event, unit, a, b, c, d, ...)
            if started then
                local elapsed = clock() - started
                s.eventMs = s.eventMs + elapsed
                s.eventCost[event] = (s.eventCost[event] or 0) + elapsed
                s.eventCount[event] = (s.eventCount[event] or 0) + 1
                BookCallback(s.cost, elapsed, GetTime(), true)
            end
        end
        if event == "SPELL_UPDATE_COOLDOWN" or event == "UNIT_COMBAT" or event:match("^UNIT_SPELLCAST_")
           or event == "ACTION_RANGE_CHECK_UPDATE" or event == "SPELL_RANGE_CHECK_UPDATE"
           or event == "PLAYER_SWING" or event == "PLAYER_SWING_RANGE_UPDATE" or event == "CVAR_UPDATE"
           or event:match("^DAMAGE_METER_") or event == "UI_ERROR_MESSAGE" or event == "UNIT_AURA"
           or event == "UNIT_POWER_FREQUENT" or event == "CHAT_MSG_MONSTER_EMOTE"
           or event == "START_AUTOREPEAT_SPELL" or event == "STOP_AUTOREPEAT_SPELL"
           or event == "CURRENT_SPELL_CAST_CHANGED" then
            return
        end
        if event == "PLAYER_REGEN_DISABLED" then s.pulls = s.pulls + 1 end
        s.restrictionCell = nil   -- a context event: read the restrictions afresh
        sample(event)
        -- One line per combat edge so a running capture is never forgotten.
        if event == "PLAYER_REGEN_DISABLED" then
            addon:Print(string.format("|cffffcc00probe active|r - recording pull %d", s.pulls))
        elseif event == "PLAYER_REGEN_ENABLED" then
            local elapsed = GetTime() - s.started
            addon:Print(string.format("|cffffcc00probe active|r - pull %d recorded (%dm in); /jac inspect stop when done",
                s.pulls, math.floor(elapsed / 60)))
        end
    end)
    s.ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        if DebugCommands._diagnosticSession ~= s then return end
        s.allowance = math.min(BURST_MS, s.allowance + BUDGET_MS_PER_SECOND * TICK_SECONDS)
        sample("SAMPLE")
        if DebugCommands._diagnosticSession == s and s.checkpointDue and s.last.combat ~= "plain:true" then
            checkpoint()
        end
    end)
    local logOnly = LogProxy(addon)
    -- The start row comes first: every row after it belongs to this session, so what the
    -- recorders below write as they start (the audit snapshot above all) is kept with it.
    -- Self-describing capture: the analyzer scores against these rows, not the
    -- registry it happens to find on disk later.
    ProbeLogEmit(string.format("DIAGNOSTICS START session=%s t=%.3f question=%s mode=%s tick=%.2f budgetMsPerSec=%.2f",
        s.id, GetTime(), question and question.id or "all", s.mode, TICK_SECONDS, BUDGET_MS_PER_SECOND))
    for _, message in ipairs(setupErrors) do ProbeLogEmit("DIAGNOSTICS ERROR: " .. message) end
    -- Which deployed build this is (written at deploy time into the Research companion), so a
    -- session read weeks later still says what code produced it.
    if DebugCommands._buildStamp then
        ProbeLogEmit("DIAGNOSTICS BUILD session=" .. s.id .. " " .. DebugCommands._buildStamp)
    end
    if s.ownsErrors then DebugCommands.ErrorCapture(logOnly, "on") end
    s.errors = DebugCommands._errorCapture
    if not question then
        -- The audit battery once, at the start: the one-shot snapshots that have no standing
        -- check yet. Taken when the player starts the capture, never during play.
        if DebugCommands.RunProbeBattery then DebugCommands.RunProbeBattery(logOnly, "BASELINE", true) end
        -- The passive recorders that still run their own ticker, each armed for the session
        -- unless a session step replaces it or one already runs by hand. The mob and pet
        -- profiles keep their own tables (the offline simulator reads them). Ownership is by
        -- instance, so stop leaves a restarted one alone.
        local quiet = QuietProxy(addon)
        s.ownedLoggers, s.loggerInstances = {}, {}
        for _, logger in ipairs(LEGACY_LOGGERS) do
            local name, state = logger[1], logger[2]
            if DebugCommands[name] and steppers[name] == nil and not DebugCommands[state] then
                DebugCommands[name](quiet, logger.start or "on")
                s.ownedLoggers[#s.ownedLoggers + 1] = name
                s.loggerInstances[name] = DebugCommands[state]
            end
        end
    end
    s.keyList = table.concat(keys, ",")
    ProbeLogEmit("DIAGNOSTICS KEYS session=" .. s.id .. " keys=" .. s.keyList)
    if #missing > 0 then
        ProbeLogEmit("DIAGNOSTICS MISSING session=" .. s.id .. " keys=" .. table.concat(missing, ","))
    end
    if DebugCommands.EmitQuestionDefinitions then
        if question then
            DebugCommands.EmitQuestionDefinitions(s.id, {question})
        else
            DebugCommands.EmitQuestionDefinitions(s.id, DebugCommands.InstrumentedResearchQuestions())
        end
    end
    sample("BASELINE")
    if DebugCommands._diagnosticSession ~= s then return end
    if question then
        addon:Print(string.format("diagnostics: ON (question '%s', until /jac inspect stop): %s", question.id, question.title))
        DebugCommands.PrintQuestionGuide(addon, question)
        if #missing > 0 then
            addon:Print("  WARNING: keys unavailable on this client: " .. table.concat(missing, ", "))
        end
    else
        addon:Print("diagnostics: ON (standard capture, runs until /jac inspect stop)")
    end
    if not DebugCommands.CombatSignalReads then
        addon:Print("  Research unavailable: JustAC_Research is not loaded; standard keys only.")
    end
    addon:Print("  Play, then /jac inspect stop and /reload.")
end

--------------------------------------------------------------------------------
-- /jac inspect mark <label>: timestamp a scenario control the probe cannot observe
-- itself (a heal landing on you, a debuff dispelled, stepping into melee). Bind it
-- to a macro to mark mid-fight. The analyzer scores marks against the session's
-- question definitions; a mark outside a session is logged but never scored.
--------------------------------------------------------------------------------
local MARK_LABEL_MAX = 40

function DebugCommands.MarkScenario(addon, arg)
    local label = arg and arg:lower():gsub("[^%w%-_]+", "-"):gsub("^%-+", ""):gsub("%-+$", "") or ""
    label = label:sub(1, MARK_LABEL_MAX)
    local s = DebugCommands._diagnosticSession
    if label == "" then
        addon:Print("Usage: /jac inspect mark <label>")
        local question = s and s.question
        if question and question.marks then
            addon:Print("  Labels for '" .. question.id .. "': " .. table.concat(question.marks, ", "))
        end
        return
    end
    local epoch = "none"
    if s then
        s.marks = (s.marks or 0) + 1
        epoch = tostring(s.epoch or 0)
    end
    local now = GetTime()
    ProbeLogEmit(string.format("MARK session=%s t=%.3f epoch=%s combat=%s label=%s",
        s and s.id or "none", now, epoch, tostring(UnitAffectingCombat("player") and true or false), label))
    if s then
        addon:Print(string.format("mark: %s @ %.1f", label, now))
    else
        addon:Print("mark: " .. label .. " logged, but no session is running, so it will not be scored")
    end
end
