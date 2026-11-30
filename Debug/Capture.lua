-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- Extends JustAC-DebugCommands; loaded explicitly by JustAC.toc.
local DebugCommands = LibStub("JustAC-DebugCommands", true)
if not DebugCommands then return end

--------------------------------------------------------------------------------
-- The one capture log, bounded by size so a capture can run for hours: the saved file stays a
-- few megabytes, which keeps /reload and logout quick. When a limit is reached the oldest
-- tenth goes. Every row is a constant of the saved file's single Lua chunk, which holds
-- 262,143 of them for the whole file (stock Lua 5.1; not measured on the client), so the row
-- limit stays well below that. Color codes are removed without wrapping rows. SavedVariables
-- flush on /reload or logout, not while the recorder is running.
--------------------------------------------------------------------------------
local IsSecret = DebugCommands._Common.IsSecret

local PROBE_LOG_MAX = 40000
local PROBE_LOG_MAX_BYTES = 4000000
local PROBE_LOG_KEEP = 0.9
local ROW_OVERHEAD = 6   -- the saved file's indent, quotes, comma and newline per row
local sizedLog, logBytes = nil, 0
local function ProbeLogStore()
    if not _G.JustACGlobal then _G.JustACGlobal = {} end
    local g = _G.JustACGlobal
    g.probeLog = g.probeLog or {}
    return g.probeLog
end

-- The log's saved size, counted once per log table (after a load or a clear) and then kept
-- up to date as rows come and go.
local function LogBytes(log)
    if sizedLog ~= log then
        sizedLog, logBytes = log, 0
        for i = 1, #log do logBytes = logBytes + #log[i] + ROW_OVERHEAD end
    end
    return logBytes
end

local function ProbeLogEmit(msg)
    local log = ProbeLogStore()
    msg = tostring(msg or "")
    -- A row built from a secret value (an enemy's name in a group) is itself secret: it cannot
    -- be searched or saved, so it is replaced, never indexed.
    if IsSecret(msg) then msg = "<secret row>" end
    -- Most rows carry no color code: only those that do pay for stripping it.
    if msg:find("|", 1, true) then msg = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") end
    local bytes = LogBytes(log) + #msg + ROW_OVERHEAD
    local count = #log + 1
    log[count] = msg
    if count > PROBE_LOG_MAX or bytes > PROBE_LOG_MAX_BYTES then
        local keepRows = math.floor(PROBE_LOG_MAX * PROBE_LOG_KEEP)
        local keepBytes = math.floor(PROBE_LOG_MAX_BYTES * PROBE_LOG_KEEP)
        local dropped = 0
        while dropped < count - 1 and (count - dropped > keepRows or bytes > keepBytes) do
            dropped = dropped + 1
            bytes = bytes - #log[dropped] - ROW_OVERHEAD
        end
        -- In place: the newest rows move to the front and the tail is cleared. No second table.
        local kept = count - dropped
        for i = 1, kept do log[i] = log[i + dropped] end
        for i = count, kept + 1, -1 do log[i] = nil end
        _G.JustACGlobal.probeLogDropped = (_G.JustACGlobal.probeLogDropped or 0) + dropped
        -- Only the running session's own rows count as its loss; older sessions go first.
        local session = DebugCommands._diagnosticSession
        if session then
            local first = session.firstRow or 1
            local own = math.max(0, dropped - (first - 1))
            session.firstRow = math.max(1, first - dropped)
            if own > 0 then
                session.dropped = (session.dropped or 0) + own
                session.checkpointDue = true
            end
        end
    end
    logBytes = bytes
end

--- Proxy addon whose Print goes to the log instead of chat; everything else
--- falls through to the real addon (db, methods).
local function LogProxy(addon)
    return setmetatable({ Print = function(_, msg) ProbeLogEmit(msg) end }, { __index = addon })
end

--- Proxy addon whose Print goes nowhere: for a recorder the session runs, whose own rows go to
--- the log directly and whose chat lines (how to switch it off by hand) say nothing true.
local function QuietProxy(addon)
    return setmetatable({ Print = function() end }, { __index = addon })
end

--------------------------------------------------------------------------------
-- /jac inspect errors [off|clear|show] - capture Lua errors AND taint blocks to
-- SavedVariables (JustACGlobal.errorLog), so a fight's worth of errors can be read
-- off disk after a /reload instead of copied out of a chat frame.
--
-- TWO channels, deliberately: a tainted-execution failure NEVER reaches
-- seterrorhandler - the client fires ADDON_ACTION_BLOCKED/FORBIDDEN as an event
-- carrying (addonName, functionName) instead. Capturing only the Lua handler is
-- how a taint problem looks like "no errors at all" while the screen fills up.
--
-- Entries are DEDUPED by message and counted. One bad call inside a combat-frequency
-- hook produces thousands of identical errors; storing each one buries the single
-- other error that actually matters and bloats the saved file for nothing.
--------------------------------------------------------------------------------
local ERRORLOG_MAX = 250      -- distinct entries, not occurrences

local function ErrorLogStore()
    if not _G.JustACGlobal then _G.JustACGlobal = {} end
    local g = _G.JustACGlobal
    g.errorLog = g.errorLog or {}
    return g.errorLog
end

-- The capture session an entry was last seen in, so a session reports its own errors and
-- blocks rather than whatever the persistent log already held.
local function CurrentSessionID()
    local s = DebugCommands._diagnosticSession
    return s and s.id or nil
end

-- A persistent counter, not GetTime(): game time restarts with the machine while the log
-- persists, so eviction by time would keep overwriting the newest entry after a reboot.
local function NextSeq()
    local g = _G.JustACGlobal
    g.errorLogSeq = (g.errorLogSeq or 0) + 1
    return g.errorLogSeq
end

local function TouchSession(e)
    e.seq = NextSeq()
    local sid = CurrentSessionID()
    if e.session ~= sid then
        e.session, e.sessionCount = sid, 0
    end
    e.sessionCount = (e.sessionCount or 0) + 1
end

--- Record one error/block, collapsing repeats into a count + last-seen time.
local function ErrorLogRecord(kind, msg, stack)
    local log = ErrorLogStore()
    local key = kind .. "|" .. tostring(msg or "?")
    for i = 1, #log do
        if log[i].key == key then
            local e = log[i]
            e.count = e.count + 1
            e.last = GetTime()
            e.lastCombat = UnitAffectingCombat("player") and true or false
            TouchSession(e)
            return
        end
    end
    -- Full: drop the entry seen least recently. Freezing at the first N would hide every new
    -- error and taint block from later sessions. Entries from before the counter have no seq
    -- and go first.
    if #log >= ERRORLOG_MAX then
        local oldest = 1
        for i = 2, #log do
            if (log[i].seq or 0) < (log[oldest].seq or 0) then oldest = i end
        end
        table.remove(log, oldest)
    end
    local e = {
        key = key, kind = kind, count = 1,
        msg = tostring(msg or "?"):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""),
        stack = stack and tostring(stack):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") or nil,
        first = GetTime(), last = GetTime(),
        firstCombat = UnitAffectingCombat("player") and true or false,
    }
    TouchSession(e)
    log[#log + 1] = e
end

--- This session's errors and blocks as a capture cell. Each JustAC block or forbidden call is
--- a field `<addon>.<function>=err:blocked`, so a call the client starts refusing reads CHANGED
--- in the analyzer; other addons' blocks are counted, not named. Lua errors are counted.
--- @return string cell
--- @param sid string|nil session id; defaults to the running session
--- @return number distinct entries seen this session
function DebugCommands.SessionErrorCell(sid)
    sid = sid or CurrentSessionID()
    local log = _G.JustACGlobal and _G.JustACGlobal.errorLog or {}
    local parts, distinct, lua, others = {}, 0, 0, 0
    for _, e in ipairs(log) do
        if sid and e.session == sid then
            distinct = distinct + 1
            if e.kind == "LUA" then
                lua = lua + 1
            else
                local addonName, funcName = tostring(e.msg):match("^(%S+) tried to call (.-)%(?%)?$")
                if addonName and addonName:match("^JustAC") then
                    local field = (addonName .. "." .. (funcName or "unknown")):gsub("[^%w_.]", "_")
                    parts[#parts + 1] = field .. "=err:" .. (e.kind == "FORBIDDEN" and "forbidden" or "blocked")
                else
                    others = others + 1
                end
            end
        end
    end
    table.sort(parts)
    table.insert(parts, 1, string.format("capturing=plain:%s luaErrors=plain:%d otherAddonBlocks=plain:%d",
        tostring(DebugCommands._errorCaptureOn == true), lua, others))
    return table.concat(parts, " "), distinct
end

function DebugCommands.ErrorCapture(addon, arg)
    arg = arg and arg:lower() or nil

    if arg == "clear" then
        if _G.JustACGlobal then _G.JustACGlobal.errorLog = nil end
        addon:Print("errors: log cleared")
        return
    end

    if arg == "show" then
        local log = ErrorLogStore()
        if #log == 0 then addon:Print("errors: none captured.") return end
        addon:Print(string.format("errors: %d distinct", #log))
        for i = 1, math.min(#log, 10) do
            local e = log[i]
            addon:Print(string.format("|cffff6600%d.|r [%s x%d%s] %s",
                i, e.kind, e.count, e.firstCombat and " COMBAT" or "", e.msg))
        end
        if #log > 10 then addon:Print(string.format("|cff888888... %d more; /reload and read the file|r", #log - 10)) end
        return
    end

    if arg == "off" or (not arg and DebugCommands._errorCapture) then
        local f = DebugCommands._errorCapture
        if f then
            f:UnregisterAllEvents(); f:SetScript("OnEvent", nil)
            DebugCommands._errorCapture = nil
        end
        -- The Lua handler stays chained: seterrorhandler has no unregister, and
        -- restoring a stale handler would clobber whatever installed itself after us.
        -- The flag below is what actually gates recording.
        DebugCommands._errorCaptureOn = false
        addon:Print(string.format("errors: OFF - %d distinct entries held; /reload to save (JustACGlobal.errorLog)",
            #ErrorLogStore()))
        return
    end

    if DebugCommands._errorCapture then addon:Print("errors: already ON"); return end
    DebugCommands._errorCaptureOn = true

    -- Chain the Lua error handler once per session; the flag gates recording so
    -- toggling off/on never stacks handlers.
    if not DebugCommands._errorHandlerHooked then
        DebugCommands._errorHandlerHooked = true
        local prev = geterrorhandler and geterrorhandler()
        if seterrorhandler then
            seterrorhandler(function(msg)
                if DebugCommands._errorCaptureOn then
                    -- debugstack(2) skips this closure and the handler frame.
                    ErrorLogRecord("LUA", msg, debugstack and debugstack(2, 12, 12))
                end
                if prev then return prev(msg) end
            end)
        end
    end

    local f = CreateFrame("Frame")
    DebugCommands._errorCapture = f
    f:RegisterEvent("ADDON_ACTION_BLOCKED")
    f:RegisterEvent("ADDON_ACTION_FORBIDDEN")
    f:SetScript("OnEvent", function(_, event, addonName, funcName)
        if not DebugCommands._errorCaptureOn then return end
        ErrorLogRecord(event == "ADDON_ACTION_FORBIDDEN" and "FORBIDDEN" or "BLOCKED",
            string.format("%s tried to call %s", tostring(addonName), tostring(funcName)))
    end)

    addon:Print("errors: ON - capturing Lua errors and taint blocks (repeats collapsed)")
    addon:Print("  /jac inspect errors show for a quick look; errors off, then /reload to save")
end

DebugCommands._Capture = {
    QuietProxy = QuietProxy,
    ProbeLogStore = ProbeLogStore,
    ProbeLogEmit = ProbeLogEmit,
    LogProxy = LogProxy,
}
