-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Maintenance Tracker - follows the mitigation buff(s) a tank spec keeps rolling,
-- for the defensive maintenance slot.
--
-- Two things are wanted, and they have very different reachability in 12.0:
--   1. IS IT UP?  - a plain boolean we branch on to glow the button. Obtainable.
--   2. HOW LONG?  - secret. We never learn it. Instead we hand the aura's DurationObject
--      to a Cooldown widget and the ENGINE draws the exact swipe. Display, never a read.
--
-- Asking about the aura ourselves needs its auraInstanceID, and getting it is the whole
-- problem: in combat aura.spellId is SECRET, so we cannot simply scan the buff list for our
-- spell. (Two things work without one: the aura container in UI/UIMaintenanceAura.lua draws
-- the swipe, and EntryState falls back to the buff viewer's plain active flag and, for
-- `project` entries, to our own casts.) Three paths, tried in order:
--   a0) Blizzard's Cooldown Manager, when the player tracks the buff on a panel that is shown.
--   a) direct lookup by spell id - works out of combat (spellId is plain there), and in
--      combat too IF this particular aura is not secreted.
--   b) the cast->instance bridge, the same trick DotTracker uses: our own cast id from
--      UNIT_SPELLCAST_SUCCEEDED reads plain for the PLAYER (the event is
--      SecretWhenUnitSpellCastRestricted, which exempts us - it is NOT NeverSecret, and a
--      per-spell AlwaysSecret override can still apply, so keep the IsSecretValue guard and
--      do not generalise this to another unit), and
--      IsAuraFilteredOutByInstanceID(unit, id, "HELPFUL|PLAYER") says which are ours. So
--      after we cast the maintenance spell, the next player buff instance that is OURS is
--      the one we just applied. Identity without ever reading spellId. Since 12.1.0 the
--      UNIT_AURA lists are secret and that filter call is refused while auras are secret,
--      so the bridge only binds where auras are readable.
--
-- Removal is authoritative where it can be read: UNIT_AURA's removedAuraInstanceIDs tells us
-- the buff dropped. In 12.1.0 combat the UNIT_AURA lists are secret, so neither that nor the
-- bridge has anything to read; "down" then comes mostly from the Cooldown Manager's buff
-- viewer or, for `project` entries, from our own applications running out.
--
-- Fail direction: with no evidence either way we report UNKNOWN, not "down". A false "down"
-- would glow the button and tell a tank to re-press a buff they already have, which is worse
-- than showing nothing - so unknown never glows for upkeep. It has no time limit: an entry
-- that neither projects nor sits on a shown viewer can stay unknown for a whole fight.
local MaintenanceTracker = LibStub:NewLibrary("JustAC-MaintenanceTracker", 9)
if not MaintenanceTracker then return end

local SpellDB = LibStub("JustAC-SpellDB", true)
local BlizzardAPI = LibStub("JustAC-BlizzardAPI", true)

local C_UnitAuras = C_UnitAuras
local GetTime = GetTime
local UnitAffectingCombat = UnitAffectingCombat
local pcall = pcall
local ipairs = ipairs

-- Max gap between our cast and the buff appearing in addedAuras (mirrors DotTracker).
local BRIDGE_WINDOW = 2.0

-- Fraction of the buff's duration during which we say "refresh it NOW". Matches DotTracker's
-- Retail PANDEMIC_LEAD and WoW's own 30% carry-over convention. This exists because glowing
-- only once the buff is GONE fires after mitigation has already lapsed - useless for a buff
-- whose entire job is to be permanently up. LiveVerdict asks the engine when it holds the live
-- instance of a non-stacking buff, else estimates from cast time + duration.
local REFRESH_LEAD = 0.30

-- Projection runs slightly short of the book duration. The projected clock starts when the
-- CAST SUCCEEDS, but the aura lands slightly later, and the player reacts to the sweep rather
-- than to the aura - so a projection run to the full duration reads as "still covered" during
-- the window where the buff is actually about to lapse. Erring early costs a marginally early
-- re-press; erring late costs uptime on a mitigation buff, which is the expensive direction.
-- Applies to PROJECTED values only (sweep, stack count, and when the projection stops claiming
-- the buff is up). It deliberately does NOT move `lead`, which pre-warns off the true duration.
local PROJECTION_SAFETY = 0.25
-- Per-entry `lead` (SECONDS before decay) overrides the fraction where a spec wants a specific
-- window rather than a proportion - Ironfur's 7s means 30% is barely 2s of warning, too tight to
-- react to while tanking. Seconds are also what a player reasons in ("give me ~3s").
-- The player's own setting (UserLead) overrides both. Without a live instance, and always for
-- stacking entries, the window is measured from lastCastAt + EffectiveDuration. That estimate
-- DRIFTS if a talent extends the buff (e.g. a +2s Ironfur talent) and the longer duration was
-- never learned: the cue then fires early.

-- PER-ENTRY state, keyed by aura id. A spec can list more than one buff (the shape allows it;
-- today every spec lists one), and each needs its own instance binding, cast clock and drop
-- evidence - a single set of module-level variables silently blended them together.
local states = {}

-- Per-frame memo for GetState. It is called several times a frame - IsSlotActive uses it, the
-- renderer uses it, and the defensive queue builder uses it through IsSlotActive - and each
-- call runs the full pick: EntryState per entry (Cooldown Manager frame walks included) plus
-- readiness and usability queries. GetTime() is constant within a frame, so keying on it
-- collapses those to one. It also removes a correctness wrinkle: the repeat calls each carried
-- the binding side effects, and two picks in one frame could disagree if state moved between.
-- Declared HERE, above Reset, which invalidates it - declaring it lower made that a global read.
local pickCache = { t = nil }

--- State bag for one entry, created on demand.
local function S(entry)
    -- stateKey: IsTrackedAuraActive's lookups keep their own state, so their rescan never
    -- clears the cooldownIDs a real maintenance entry for the same aura has resolved.
    local key = entry and (entry.stateKey or entry.aura)
    if not key then return nil end
    local s = states[key]
    if not s then
        s = { trackedInstance = nil, pendingCastAt = nil, lastCastAt = nil,
              observedDrop = false, bindExact = false, learnedDuration = nil,
              cooldownIDs = nil, casts = nil }
        states[key] = s
    end
    return s
end

-- What each per-entry state field means (all live in `states[auraID]`):
--   trackedInstance - the aura instance we believe is this buff's.
--   pendingCastAt   - a cast still waiting for the bridge to match it; clears on bind.
--   lastCastAt      - persists for the whole buff, so the refresh window measures from it.
--   observedDrop    - did we OBSERVE it drop, versus merely fail to find it? Only observed
--                     evidence justifies "down" and a glow. Without this, "never bound" and
--                     "confirmed dropped" were indistinguishable and both glowed - measured in
--                     game telling a tank to re-press an Ironfur that was already up.
--   bindExact       - TRUE only from FindInstanceExact (Cooldown Manager or by-spell-id lookup,
--                     proof of identity); FALSE when the bridge guessed, which is not proof.
--                     Gates the bound aura's swipe and STACK COUNT, because a wrong number is
--                     actionable misinformation for a tank.
--   learnedDuration - the real duration read off a live instance, since talents extend these.
--   cooldownIDs     - every Cooldown Manager id mapping to this spell.
--   casts           - `project` entries only: one timestamp per application, oldest first. This
--                     IS the stack list (see the projection note below).

-- Bridge diagnostics for /jac inspect maintenance. Counters only - no gameplay effect. These
-- exist to answer "is the ambiguity guard starving the bind?" with data instead of a guess.
-- Shared across entries deliberately: it measures the BRIDGE, not any one buff.
local diag = { batches = 0, ambiguous = 0, bound = 0, lastCandidates = 0, maxCandidates = 0 }
function MaintenanceTracker.GetBridgeDiag() return diag end

--- Is this instance one of OUR helpful auras? Engine-evaluated from the instance id.
--- Refused while auras are secret (RequiresUnitAuraAccess, 12.1.0): that reads as not ours.
local function IsOurs(instanceID)
    local fn = C_UnitAuras and C_UnitAuras.IsAuraFilteredOutByInstanceID
    if not (fn and instanceID) then return false end
    local ok, filteredOut = pcall(fn, "player", instanceID, "HELPFUL|PLAYER")
    -- filteredOut == false means it MATCHED the filter, i.e. it is a player-cast buff.
    return ok and filteredOut == false
end

--- type() is NOT a secrecy guard: a SECRET number reports type "number", so a
--- `type(v) == "number"` test passes and the comparison after it throws. Only
--- issecretvalue can tell them apart. This bit us once; do not reintroduce it.
local IsSecret = BlizzardAPI and BlizzardAPI.IsSecretValue or function() return false end

--- Value if readable, nil if secret. Used on the UNIT_AURA payload lists, which are
--- themselves secret in 12.1.0 combat - ipairs() on one throws.
local Unsecret = BlizzardAPI and BlizzardAPI.Unsecret or function(v) return v end

--- Path (a): find the instance by spell id. Works OUT of combat, where spellId is plain, and
--- in combat too whenever this aura happens not to be secreted. In combat identity otherwise
--- comes from the cast->instance bridge.
local function FindInstanceBySpellID(auraID)
    -- O(1) and safe either way: returns nil for a secret aura rather than a secret value.
    local byID = C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID
    if byID then
        local ok, data = pcall(byID, auraID)
        if ok and data then
            local inst = data.auraInstanceID
            -- Secrecy first, THEN type, THEN compare. Any other order throws.
            if not IsSecret(inst) and type(inst) == "number" then return inst end
        end
    end
    return nil
end

-- The buff's REAL duration, learned by observation rather than hardcoded. `entry.dur` is a
-- static book value, but talents extend these buffs (a +2s Ironfur talent exists), and the
-- refresh cue runs off lastCastAt + duration - so a stale number fires the glow seconds early
-- and there is no way to notice, because the true remaining time is secret in combat.
-- Out of combat the aura's .duration IS readable, so learn it once from a live instance and
-- keep using it. Cleared on spec change, which is also when a talent build can change.

--- Read the real duration off a known-good instance. Only meaningful where the field is plain;
--- returns nil in combat rather than a secret, and never compares the value.
local function LearnDuration(entry, instanceID)
    local s = S(entry)
    if not (s and instanceID) then return end
    local fn = C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID
    if not fn then return end
    local ok, d = pcall(fn, "player", instanceID)
    if not ok or not d then return end
    local dur = d.duration
    -- Secrecy first, then type, then use. A secret here must not reach the arithmetic in
    -- GetState's refresh window, and 0 means "no duration" rather than "expired".
    if not IsSecret(dur) and type(dur) == "number" and dur > 0 then
        -- Learned values may only ever EXTEND the book value. Talents lengthen these buffs;
        -- nothing shortens them, so a shorter reading is not a talent - it is a wrong aura or
        -- a remaining-time value that got through, and caching it silently poisons every clock
        -- built on EffectiveDuration. Measured 2026-07-25: Ironfur's refresh cue was firing
        -- 1.2s after each cast instead of 4s, which only fits an effective duration near 4.2s
        -- against a true 7.0s (DB2 Duration=7000). Clamp rather than trust.
        if not entry.dur or dur >= entry.dur then
            s.learnedDuration = dur
        end
    end
end

--- Effective duration for the refresh clock: learned if we have ever seen it, else the static
--- book value. @return number|nil
local function EffectiveDuration(entry)
    -- No `dur` means "this buff is NEVER time-based", not "we lack a number" - Bone Shield omits
    -- it because stacks are eaten by damage, so any clock fabricates the warning. Learning the
    -- real duration must NOT resurrect that: the aura genuinely reports 30s, which would fire a
    -- refresh cue 21s after Marrowrend, precisely what the curation forbids. Learned values only
    -- ever CORRECT a book value that exists (talent-extended Ironfur), never supply a missing one.
    if not (entry and entry.dur) then return nil end
    local s = S(entry)
    return (s and s.learnedDuration) or entry.dur
end

--------------------------------------------------------------------------------
-- Cast projection (`project` entries)
--------------------------------------------------------------------------------
-- MEASURED 2026-07-25 (Guardian, in combat, sampled at 10/s; the recorder is now the MAINT
-- rows of /jac inspect start): 94 casts of
-- Ironfur produced 94 DISTINCT auraInstanceIDs, and older ids were still alive after newer
-- ones appeared (id 2216 seen, then 2204 again). These buffs do not refresh one aura - each
-- application is its own instance with its own expiry. A tracker that holds ONE instance
-- therefore hops between stacks, and clears the swipe whenever the stack it happened to be
-- holding lapses while the buff is still on you. That is unfixable by improving the bind.
--
-- So project from the one signal we own outright: our own successful casts. The cast list IS
-- the stack list - each entry expires effDur after it was made, independently, exactly like
-- the real auras. Base durations verified against the DB2 exports (Ironfur 7000ms, Ignore
-- Pain 12000ms), and learnedDuration still corrects a talent-extended value.
--
-- This does NOT replace authoritative down evidence. A confirmed drop (the Cooldown Manager
-- watching it lapse, or a live instance we held dying) still wins and clears the projection -
-- which matters for Ignore Pain, an absorb that can be eaten long before its timer. Projection
-- supplies the clock; it never overrules the engine saying the buff is gone.

--- Live cast timestamps for a projecting entry, oldest first, pruned in place.
--- @return table|nil casts
--- @return number|nil effDur
local function LiveCasts(entry, s)
    if not (entry and entry.project and s and s.casts) then return nil, nil end
    local effDur = EffectiveDuration(entry)
    if not effDur then return nil, nil end
    -- Run the projection slightly short (see PROJECTION_SAFETY). Guarded so a buff shorter than
    -- the margin cannot project to zero or negative and vanish the instant it is cast.
    if effDur > PROJECTION_SAFETY * 2 then
        effDur = effDur - PROJECTION_SAFETY
    end
    local now = GetTime()
    local casts = s.casts
    -- Appended in cast order, so the list is oldest-first and expiries always come off the
    -- FRONT. Pruned in place: this runs twice a frame from the renderer, and rebuilding the
    -- table each time would allocate on a hot path for no reason. A stacking maintenance buff
    -- holds a handful of stacks, so the shift is cheaper than the garbage.
    -- Elapsed against OUR OWN timestamps only - never a secret, so this arithmetic is safe.
    while casts[1] and (now - casts[1]) >= effDur do
        table.remove(casts, 1)
    end
    return casts, effDur
end

--- Forget the projection. Called only on evidence the buff is actually gone, so a projected
--- clock can never outlive a confirmed drop.
local function ClearProjection(s)
    if s then s.casts = nil end
end

--- Does this Cooldown Manager record belong to our entry? Match the WHOLE
--- associated id set against BOTH our ids: 3 of the 5 specs have cast ~= aura, so
--- matching on one id alone would silently miss them.
-- WoW Forever ranks: the Cooldown Manager may name a different rank than the entry; both meet
-- at rank 1 (RankBase is the id itself on retail).
local RotationImport = LibStub("JustAC-RotationImport", true)
local function R1(id) return RotationImport and RotationImport.RankBase(id) or id end

local function MatchesID(entry, v)
    return type(v) == "number" and (v == entry.cast or v == entry.aura or R1(v) == R1(entry.aura))
end

local function Matches(entry, info)
    if type(info) ~= "table" then return false end
    if MatchesID(entry, info.spellID) or MatchesID(entry, info.overrideSpellID)
       or MatchesID(entry, info.overrideTooltipSpellID) or MatchesID(entry, info.linkedSpellID) then
        return true
    end
    local ls = info.linkedSpellIDs
    if type(ls) == "table" then
        for i = 1, #ls do if MatchesID(entry, ls[i]) then return true end end
    end
    return false
end

-- The catalog scanned ONCE and shared by every entry, as spell id -> { cooldownID = category }:
-- under the id as listed (exact) and under its rank base (rank). It answers exactly what
-- Matches answers: an entry's ids are exact[cast] plus rank[R1(aura)]. A scan per looked-up
-- spell repeated the same category and info calls for each of them. The tracked-aura lookups
-- (IsTrackedAuraActive, which re-resolve on a timer) share one scan for CATALOG_TTL seconds;
-- any other entry resolves once and scans afresh, sharing only within the frame.
local CATALOG_TTL = 5
local catalogExact, catalogRank, catalogAt

local function IndexCatalogID(exact, rank, v, cid, cat)
    if IsSecret(v) or type(v) ~= "number" then return end
    local set = exact[v]
    if not set then set = {}; exact[v] = set end
    set[cid] = cat
    local base = R1(v)
    set = rank[base]
    if not set then set = {}; rank[base] = set end
    set[cid] = cat
end

local function CatalogIndex(maxAge)
    local now = GetTime()
    if catalogExact and now - catalogAt <= maxAge then return catalogExact, catalogRank end
    local exact, rank = {}, {}
    catalogExact, catalogRank, catalogAt = exact, rank, now
    local CV = C_CooldownViewer
    if not (CV and CV.GetCooldownViewerCategorySet and CV.GetCooldownViewerCooldownInfo) then
        return exact, rank
    end
    -- Scan EVERY category and keep every hit. No early return.
    -- Enumerated from Enum.CooldownViewerCategory rather than a literal range: 12.0.7
    -- had exactly four (Essential/Utility/TrackedBuff/TrackedBar) and 12.1.0 added five
    -- more - GroupBuff, SpecAgnosticEssential, SpecAgnosticTracked, EquipSlotEssential,
    -- EquipSlotTracked. A hardcoded 0..3 silently stopped finding any buff Blizzard
    -- moved into a new category, which costs the EXACT-bind path and drops the entry
    -- back to the bridge. Reading the enum means the next patch's categories are picked
    -- up without a code change; the literal range stays only as a fallback.
    local maxCat = 3
    local catEnum = Enum and Enum.CooldownViewerCategory
    if type(catEnum) == "table" then
        for _, v in pairs(catEnum) do
            if type(v) == "number" and v > maxCat then maxCat = v end
        end
    end
    for cat = 0, maxCat do
        local okC, ids = pcall(CV.GetCooldownViewerCategorySet, cat, true)
        if okC and type(ids) == "table" then
            for j = 1, #ids do
                local cid = ids[j]
                local okN, info = pcall(CV.GetCooldownViewerCooldownInfo, cid)
                if okN and type(info) == "table" and not IsSecret(cid) and type(cid) == "number" then
                    IndexCatalogID(exact, rank, info.spellID, cid, cat)
                    IndexCatalogID(exact, rank, info.overrideSpellID, cid, cat)
                    IndexCatalogID(exact, rank, info.overrideTooltipSpellID, cid, cat)
                    IndexCatalogID(exact, rank, info.linkedSpellID, cid, cat)
                    local ls = info.linkedSpellIDs
                    if type(ls) == "table" then
                        for i = 1, #ls do IndexCatalogID(exact, rank, ls[i], cid, cat) end
                    end
                end
            end
        end
    end
    return exact, rank
end

--- Every Cooldown Manager id that maps to this entry, as `id -> category`. The
--- category is carried because it costs nothing here and the diagnostic probe
--- would otherwise re-implement this whole scan to report it - which is how a
--- probe ends up describing a code path production does not take (it did, and it
--- kept a hardcoded 0..3 range that 12.1.0's nine categories broke).
--- Categories start at 0 and 0 is truthy in Lua, so `wantIDs[cid]` membership
--- tests are unaffected.
local function ResolveCooldownIDs(entry)
    local s = S(entry)
    if not s then return nil end
    if s.cooldownIDs ~= nil then return s.cooldownIDs end
    local found = {}
    s.cooldownIDs = found
    local maxAge = 0
    if entry.stateKey then maxAge = CATALOG_TTL end
    local exact, rank = CatalogIndex(maxAge)
    local byCast = entry.cast ~= nil and exact[entry.cast]
    if byCast then
        for cid, cat in pairs(byCast) do found[cid] = cat end
    end
    local byAura = entry.aura ~= nil and rank[R1(entry.aura)]
    if byAura then
        for cid, cat in pairs(byAura) do found[cid] = cat end
    end
    return found
end

--- Path (a0), the only source of EXACT identity in combat for an aura that is secret there:
--- Blizzard's Cooldown Manager.
--- Its viewer runs UNTAINTED, so it may legally read the secret aura.spellId, match it against
--- a tracked cooldown, and cache the answer as a plain frame field. We read that materialized
--- number - never the secret. Confirmed in game: bridge bound 744/749 while this returned the
--- true 745/750, i.e. the bridge was off by one and this was right.
--- Conditional on player config: CVar on, viewer laid out, spell added to that bar. Returns nil
--- otherwise and the cast bridge stays as the fallback.
local VIEWER_NAMES = { "UtilityCooldownViewer", "EssentialCooldownViewer",
                       "BuffIconCooldownViewer", "BuffBarCooldownViewer" }

-- Only a VISIBLE viewer keeps updating. IsVisible, not IsShown: hiding a parent (the whole UI,
-- Alt+Z) fires the viewer's OnHide too while IsShown stays true, and its last reads would be
-- served as live. IsVisible can return a secret when the Shown aspect is secret
-- (SecretReturnsForAspect): no evidence the viewer updates, so it counts as hidden.
local function ViewerVisible(viewer)
    if not (viewer and viewer.IsVisible) then return false end
    local visible = viewer:IsVisible()
    if IsSecret(visible) then return false end
    return visible
end

local function FindInstanceViaCooldownManagerRaw(entry)
    local wantIDs = ResolveCooldownIDs(entry)
    if not (wantIDs and next(wantIDs)) then return nil end
    for v = 1, #VIEWER_NAMES do
        local viewer = _G[VIEWER_NAMES[v]]
        -- A HIDDEN viewer never computes auraInstanceID (OnHide drops its UNIT_AURA
        -- registration) and serves a stale id forever. Measured: hidden => cooldownID nil on
        -- every pooled frame. Alpha 0 is fine - only Hide() empties the pool (ViewerVisible).
        local pool = ViewerVisible(viewer) and viewer.itemFramePool
        if pool and pool.EnumerateActive then
            -- Re-resolve every call: frames are pooled by layoutIndex and RefreshLayout
            -- releases the whole pool, so a cached frame reference goes stale silently.
            for item in pool:EnumerateActive() do
                local okC, cid = pcall(item.GetCooldownID, item)
                if okC and type(cid) == "number" and wantIDs[cid] then
                    -- NEVER item:GetSpellID() - that returns the SECRET auraSpellID.
                    local okA, inst = pcall(item.GetAuraSpellInstanceID, item)
                    local okU, unit = pcall(item.GetAuraDataUnit, item)
                    if okA and type(inst) == "number" and not IsSecret(inst)
                       and okU and unit == "player" then
                        return inst
                    end
                    -- Our frame, but no live aura on it. Keep scanning rather than bailing:
                    -- the spell can sit on more than one bar, and only one of those frames
                    -- carries the live instance.
                end
            end
        end
    end
    return nil
end

-- A viewer frame that errors (a future patch forbidding these frames) is no answer, never a
-- broken queue build: the cast bridge stays the fallback.
local function FindInstanceViaCooldownManager(entry)
    local ok, inst = pcall(FindInstanceViaCooldownManagerRaw, entry)
    if ok then return inst end
    return nil
end

--- Every EXACT path, in order of reliability. Both prove identity, so either may set
--- bindExact: the Cooldown Manager because untainted code did the spellId match for us, the
--- direct lookup because the aura was readable enough to match by id ourselves. The cast
--- bridge is deliberately NOT here - it guesses, and is only reached when both of these fail.
local function FindInstanceExact(entry)
    local inst = FindInstanceViaCooldownManager(entry) or FindInstanceBySpellID(entry.aura)
    -- Opportunistic: whenever we hold a PROVEN instance and the field happens to be readable
    -- (out of combat), learn the real duration. Costs one table read on an already-fetched
    -- aura, and only ever runs on an instance we know is ours - learning off a bridge guess
    -- would cache some other buff's length and silently skew every refresh cue afterwards.
    if inst then LearnDuration(entry, inst) end
    return inst
end

--- Plain up/down for the entry's aura from the Cooldown Manager BUFF viewers, or nil.
--- item.isActive is an ordinary boolean assigned by untainted control flow
--- (CooldownViewerBuffItemMixin:ShouldBeActive -> SetIsActive), so it reads plain in
--- combat - validated 2026-07-24: Ironfur true mid-boss-fight under latched
--- restrictions, false when the buff was down. BUFF viewers only: on Essential/
--- Utility items isActive means "tracked/known" and reads true regardless of the aura.
local BUFF_VIEWER_NAMES = { "BuffIconCooldownViewer", "BuffBarCooldownViewer" }

-- Categories an AURA entry starts in. On WoW Forever a spell's cooldown entry can sit in
-- Tracked Buffs too (measured: Rend's Essential entry beside its aura entry; build not
-- recorded, and the settings UI of 1.60.1.71542 no longer allows that move),
-- and that item's isActive need not mean "the aura is up" - so a lookup that must answer
-- about the aura (auraOnly) trusts only entries whose own default is one of these.
local auraCategories
local function IsAuraCategory(cat)
    if not auraCategories then
        local C = Enum and Enum.CooldownViewerCategory or {}
        auraCategories = {}
        for _, k in ipairs({ "TrackedBuff", "TrackedBar", "HiddenPassive", "EquipSlotTracked",
                             "SpecAgnosticTracked", "GroupBuff" }) do
            if C[k] then auraCategories[C[k]] = true end
        end
    end
    return auraCategories[cat] == true
end

-- A viewer has proved itself live this session once an item asked about read active. Until
-- then its "inactive" is no evidence: a viewer a patch froze (or never wired up) would report
-- every aura down forever, and DoTs and buffs would be re-offered right after each cast. Its
-- "active" is always believed; that is what makes it live.
local viewerLive = {}

local function ViewerBuffActiveRaw(entry, auraOnly, diagnostic)
    local wantIDs = ResolveCooldownIDs(entry)
    if not (wantIDs and next(wantIDs)) then
        if diagnostic then diagnostic.reason = "no-resolved-entry" end
        return nil
    end
    if diagnostic then diagnostic.reason = "viewer-hidden-or-unavailable" end
    local sawFalse = false
    for v = 1, #BUFF_VIEWER_NAMES do
        local viewerName = BUFF_VIEWER_NAMES[v]
        local viewer = _G[viewerName]
        local pool = ViewerVisible(viewer) and viewer.itemFramePool
        if pool and pool.EnumerateActive then
            if diagnostic and diagnostic.reason == "viewer-hidden-or-unavailable" then
                diagnostic.reason = "no-matching-item"
            end
            for item in pool:EnumerateActive() do
                local okC, cid = pcall(item.GetCooldownID, item)
                if diagnostic and not okC then diagnostic.reason = "cooldown-id-denied" end
                if okC and not IsSecret(cid) and type(cid) == "number" and wantIDs[cid]
                   and (not auraOnly or IsAuraCategory(wantIDs[cid])) then
                    local active = item.isActive
                    if not IsSecret(active) then
                        if active == true then
                            viewerLive[viewerName] = true
                            if diagnostic then diagnostic.reason = "aura-active" end
                            return true
                        end
                        local unproven = active == false and not viewerLive[viewerName]
                        if active == false and not unproven then sawFalse = true end
                        if diagnostic then
                            diagnostic.reason = unproven and "viewer-unproven" or "activity-unavailable"
                        end
                    elseif diagnostic then
                        diagnostic.reason = "activity-secret"
                    end
                elseif diagnostic and okC and not IsSecret(cid)
                   and type(cid) == "number" and wantIDs[cid]
                   and diagnostic.reason == "no-matching-item" then
                    diagnostic.reason = "cooldown-entry-not-aura"
                end
            end
        end
    end
    if sawFalse then
        if diagnostic then diagnostic.reason = "aura-inactive" end
        return false
    end
    return nil
end

local function ViewerBuffActive(entry, auraOnly, diagnostic)
    local ok, active = pcall(ViewerBuffActiveRaw, entry, auraOnly, diagnostic)
    if ok then return active end
    if diagnostic then diagnostic.reason = "viewer-error" end
    return nil
end

--- Plain up/down for ANY spell the player tracks in the Cooldown Manager's buff viewers (a
--- buff on them, or their debuff on the current target), or nil when it is not tracked there
--- or the viewer is hidden. The same route the slot's own buff uses (ViewerBuffActive), and
--- on WoW Forever the only aura state readable in combat (measured build 70245: Battle Shout,
--- Rend and Thunder Clap icons showing in combat while every aura API threw).
--- Optional diagnostic receives a reason without changing the tri-state result.
local trackedEntries = {}
local TRACKED_RESCAN = 5   -- seconds before an untracked spell is looked up again
local TRACKED_UNKNOWN = {}

function MaintenanceTracker.IsTrackedAuraActive(spellID, diagnostic, readCache)
    if not spellID then return nil end
    -- Diagnostics always read live. Gameplay callers may share a pass-scoped cache.
    local reads
    if not diagnostic and readCache then reads = readCache.tracked end
    local cached = reads and reads[spellID]
    if cached ~= nil then
        if cached == TRACKED_UNKNOWN then return nil end
        return cached
    end
    local e = trackedEntries[spellID]
    if not e then
        e = { cast = spellID, aura = spellID, stateKey = "tracked:" .. spellID }
        trackedEntries[spellID] = e
    end
    -- Not tracked when last resolved: look again now and then, so a spell added to the
    -- Cooldown Manager mid-session is picked up.
    local s = S(e)
    if s.cooldownIDs and not next(s.cooldownIDs) and GetTime() - (e.resolvedAt or 0) > TRACKED_RESCAN then
        s.cooldownIDs = nil
    end
    if s.cooldownIDs == nil then e.resolvedAt = GetTime() end
    local active = ViewerBuffActive(e, true, diagnostic)
    if reads then
        if active == nil then
            reads[spellID] = TRACKED_UNKNOWN
        else
            reads[spellID] = active
        end
    end
    return active
end

--------------------------------------------------------------------------------
-- Cosmetic hiding of Blizzard's Cooldown Manager viewers
--------------------------------------------------------------------------------
-- The viewer must stay SHOWN for us to read it: hiding stops its UNIT_AURA feed and freezes
-- auraInstanceID, and a hidden one cannot be revived from addon code (RefreshData throws - see
-- Documentation/AURA_IDENTITY_12.0.md). But "shown" need not mean "visible": alpha 0 with
-- tooltips off is indistinguishable from hidden to the player while Blizzard keeps updating it.
-- SetAlpha is AllowedWhenTainted, so unlike the RefreshData route this is legitimate.
-- We never Show() a viewer the player disabled - that is their setting to make.
local alphaGuard = {}
local alphaHooked = {}
local hiddenViewers = {}   -- [frame] = true while we are holding it invisible
local lastVisibilityProfile = nil   -- so Edit Mode transitions can re-apply without a caller

-- Profile key per viewer. Four separate booleans rather than a nested table because each binds
-- directly to its own options toggle. Names are the player-facing panel labels, not the frame
-- names, which is why TrackedBuff/TrackedBar do not match BuffIcon/BuffBar.
local VIEWER_OPTION_KEYS = {
    { frame = "EssentialCooldownViewer", key = "hideCdmEssential" },
    { frame = "UtilityCooldownViewer",   key = "hideCdmUtility" },
    { frame = "BuffIconCooldownViewer",  key = "hideCdmTrackedBuff" },
    { frame = "BuffBarCooldownViewer",   key = "hideCdmTrackedBar" },
}

local function ApplyViewerAlpha(viewer, hide)
    if not (viewer and viewer.SetAlpha) then return end
    -- Edit Mode must always be visible, or the player cannot configure or even find the panel
    -- they are being asked to enable.
    local editing = (EditModeManagerFrame and EditModeManagerFrame.IsShown
                     and EditModeManagerFrame:IsShown()) and true or false
    local target = (hide and not editing) and 0 or 1
    alphaGuard[viewer] = true
    pcall(viewer.SetAlpha, viewer, target)
    alphaGuard[viewer] = nil
    -- Alpha 0 does not stop mouse input, so an invisible panel still throws tooltips under the
    -- cursor. The item frames are pooled onto viewer:GetItemContainerFrame(), so they are
    -- GRANDchildren - a one-level viewer:GetChildren() walk never reaches them, which is why an
    -- earlier attempt here silently did nothing.
    --
    -- DO NOT "fix" this by calling viewer:SetTooltipsShown(). It is the obvious answer, it is
    -- Blizzard's own API, and it is catastrophic here: it assigns self.tooltipsShown on the
    -- viewer, and CooldownViewerMixin:OnAcquireItemFrame reads that field back for every item
    -- RefreshLayout acquires, just before it calls RefreshData. A field written by addon code
    -- carries our taint into RefreshData, and under 12.0
    -- TAINTED EXECUTION CANNOT READ SECRET VALUES - so Blizzard's own aura reads start throwing.
    -- Measured: ~1350 errors in one fight ("attempt to compare a secret number value (execution
    -- tainted by 'JustAC')" from GetAuraData / RefreshTotemData / NeedsAddedAuraUpdate).
    -- The same trap applies to ANY mixin method that stores state on these frames.
    --
    -- Calling the widget C methods directly avoids it: SetMouseMotionEnabled writes no Lua
    -- field, so nothing tainted is left behind for Blizzard's code to read. Enumerating the pool
    -- is a pure read. Re-applied on every call because freshly acquired frames default to
    -- mouse-enabled and we deliberately do not hook Blizzard's acquire path.
    -- EnumerateActive returns the whole pairs() triple (next, activeObjects, nil). Capturing only
    -- the first of those - as `local ok, iter = pcall(...)` did - throws away the state table, and
    -- the loop then calls next(nil) and dies on its first step, so nothing was ever un-moused.
    local pool = viewer.itemFramePool
    if pool and pool.EnumerateActive then
        local ok, iter, state, ctrl = pcall(pool.EnumerateActive, pool)
        if ok and type(iter) == "function" then
            for itemFrame in iter, state, ctrl do
                if itemFrame.SetMouseMotionEnabled then
                    pcall(itemFrame.SetMouseMotionEnabled, itemFrame, target == 1)
                end
            end
        end
    end
end

--- Turn Blizzard's Cooldown Manager on or off at the CVar level. This is the ONE thing that
--- genuinely gates the whole system, and it is a game-wide setting - so it is only ever driven
--- by the player's click (the options toggle, or a button of the CdmAdvisor prompts), never
--- implicitly. Out of combat only: CVar writes can be
--- refused mid-combat, and a silent failure there would be worse than not trying.
--- @return boolean applied
--- @return string|nil reason
function MaintenanceTracker.SetCooldownManagerEnabled(on)
    if InCombatLockdown and InCombatLockdown() then return false, "combat" end
    if not (C_CVar and C_CVar.SetCVar and C_CVar.GetCVarBool) then return false, "unavailable" end
    local ok, result
    if Settings and Settings.GetSetting and Settings.GetSetting("cooldownViewerEnabled") then
        ok, result = pcall(Settings.SetValue, "cooldownViewerEnabled", on, true)
    else
        ok, result = pcall(C_CVar.SetCVar, "cooldownViewerEnabled", on and "1" or "0")
    end
    if not ok then return false, tostring(result) end
    local readOK, enabled = pcall(C_CVar.GetCVarBool, "cooldownViewerEnabled")
    if not readOK then return false, tostring(enabled) end
    if enabled ~= on then return false, "refused" end
    return true
end

--- A panel whose Edit Mode visibility is "Hidden" is genuinely HIDDEN, and a hidden viewer
--- serves no auraInstanceIDs and cannot be revived from addon code (tested - see
--- Documentation/AURA_IDENTITY_12.0.md). That makes it indistinguishable, from our side, from
--- the Cooldown Manager being switched off entirely, which is a confusing state for a player who
--- believes they enabled it. So we DETECT that state and tell them - we no longer fix it.
---
--- We used to lift the panel ourselves via viewer:UpdateSystemSettingValue(SETTING, Always).
--- It worked, and it was a bug: that mixin writes to the viewer's own tables, which carries our
--- taint into a frame whose whole job is reading SECRET values, and under 12.0 tainted execution
--- cannot read a secret at all. The result was Blizzard's own CooldownViewer throwing on every
--- refresh (measured ~1350 errors in a single fight). Reading systemInfo is a pure read and stays
--- safe; WRITING through any mixin on these frames does not. Do not reintroduce it - there is no
--- pcall or combat guard that makes it safe, because the damage is the taint, not the call.
---
--- Only reports panels set to Hidden - an InCombat/OutOfCombat choice is a real preference.
--- @param profile table
--- @return boolean anyHidden
local function ReportHiddenViewers(profile)
    if not (profile and profile.cooldownManagerEnable) then return false end
    local SETTING = Enum and Enum.EditModeCooldownViewerSetting
                    and Enum.EditModeCooldownViewerSetting.VisibleSetting
    local VIS = Enum and Enum.CooldownViewerVisibleSetting
    if not (SETTING and VIS and VIS.Hidden) then return false end
    local anyHidden = false
    for i = 1, #VIEWER_OPTION_KEYS do
        local viewer = _G[VIEWER_OPTION_KEYS[i].frame]
        if viewer and viewer.systemInfo then
            -- Read the current value straight off systemInfo: there is no public getter.
            local current = nil
            local okR = pcall(function()
                for _, s in pairs(viewer.systemInfo.settings or {}) do
                    if s.setting == SETTING then current = s.value return end
                end
            end)
            if okR and current == VIS.Hidden then anyHidden = true end
        end
    end
    return anyHidden
end

--- Warn once per session when a panel the player set to "Hidden" is starving the feature.
local warnedHiddenViewers = false
local function WarnIfHiddenViewers(profile)
    if warnedHiddenViewers then return end
    if not ReportHiddenViewers(profile) then return end
    warnedHiddenViewers = true
    print("|cff33ff99JustAC|r: a Cooldown Manager panel is set to |cffffff00Hidden|r in Edit Mode, "
        .. "so the game stops updating it and JustAC cannot read it. Set it to |cffffff00Always|r "
        .. "in Edit Mode - JustAC will keep it invisible for you.")
end

--- Apply the per-panel cosmetic hide from the profile. Blizzard resets alpha on layout changes,
--- so each viewer is re-asserted through a hook - guarded against re-entrancy, since our own
--- SetAlpha would otherwise recurse.
--- @param profile table
function MaintenanceTracker.ApplyViewerVisibility(profile)
    -- A panel the player left on "Hidden" in Edit Mode feeds us nothing, and we cannot fix that
    -- for them without tainting the frame (see ReportHiddenViewers) - so say so instead.
    WarnIfHiddenViewers(profile)
    for i = 1, #VIEWER_OPTION_KEYS do
        local spec = VIEWER_OPTION_KEYS[i]
        local viewer = _G[spec.frame]
        if viewer then
            local hide = (profile and profile[spec.key]) and true or false
            hiddenViewers[viewer] = hide
            if not alphaHooked[viewer] and hooksecurefunc then
                alphaHooked[viewer] = true
                hooksecurefunc(viewer, "SetAlpha", function(frame)
                    if alphaGuard[frame] then return end
                    if hiddenViewers[frame] then ApplyViewerAlpha(frame, true) end
                end)
                -- RefreshLayout releases the whole item pool and re-acquires it, and every fresh
                -- item frame comes back mouse-enabled (OnAcquireItemFrame -> SetTooltipsShown).
                -- It runs on a full UNIT_AURA update, on any Cooldown Manager settings change and
                -- on every OnShow - none of which touch the viewer's alpha, so the hook above
                -- never covered it and tooltips came back on their own. hooksecurefunc, not a
                -- plain assignment: this frame must stay untainted to keep reading secrets.
                hooksecurefunc(viewer, "RefreshLayout", function(frame)
                    if hiddenViewers[frame] then ApplyViewerAlpha(frame, true) end
                end)
            end
            ApplyViewerAlpha(viewer, hide)
        end
    end

    -- Entering/leaving Edit Mode changes whether we should be hiding, but nothing else calls
    -- us at that moment - so re-apply on both transitions. Hooked once, lazily, because
    -- EditModeManagerFrame may not exist yet at load.
    lastVisibilityProfile = profile
    local emf = EditModeManagerFrame
    if emf and not alphaHooked[emf] and emf.HookScript then
        alphaHooked[emf] = true
        local function reapply()
            if lastVisibilityProfile then
                MaintenanceTracker.ApplyViewerVisibility(lastVisibilityProfile)
            end
        end
        pcall(emf.HookScript, emf, "OnShow", reapply)
        pcall(emf.HookScript, emf, "OnHide", reapply)
    end
end

--- Drop a bridge request that is never going to be answered. pendingCastAt is cleared on a
--- successful bind, but a cast can produce no bindable aura at all - then GetState would
--- answer "unknown" forever instead of "down", and the glow never fires. Time it out.
local function ExpireStalePendingCast(entry)
    local s = S(entry)
    if s and s.pendingCastAt and (GetTime() - s.pendingCastAt) > BRIDGE_WINDOW then
        s.pendingCastAt = nil
    end
end

--- Still live? An instance id we hold is only meaningful while the engine still knows it.
--- true: the instance is on the player; false: the game confirms it is not; nil: unknown. The
--- read requires unit aura access (RequiresUnitAuraAccess) and is refused while auras are
--- secret; a refusal is no evidence of a drop, so it answers unknown, never false.
local function InstanceAlive(instanceID)
    if not instanceID then return false end
    local fn = C_UnitAuras and C_UnitAuras.GetAuraDataByAuraInstanceID
    if not fn then return IsOurs(instanceID) end
    local ok, d = pcall(fn, "player", instanceID)
    if not ok then return nil end
    if IsSecret(d) then return true end   -- a secret payload is still an aura that exists
    return d ~= nil
end
MaintenanceTracker._InstanceAlive = InstanceAlive   -- tests

--- Player cast something. If it is the spec's maintenance button, open a bridge window so
--- the next OUR-buff instance to appear gets bound to it.
--- @return boolean matched - true when this WAS the maintenance button, so the caller can
---         redraw immediately. The aura path cannot report this: on a REFRESH the instance is
---         already bound, so OnPlayerAuraUpdate sees nothing change and returns false - the
---         swipe then sat on the old remaining time until the periodic defensive rebuild
---         (up to half a second later), which reads as the button lagging the press.
function MaintenanceTracker.OnCastSucceeded(spellID)
    local list = SpellDB and SpellDB.GetMaintenanceDefensives and SpellDB.GetMaintenanceDefensives()
    if not list then return false end
    local entry
    for i = 1, #list do
        if list[i].cast == spellID then entry = list[i] break end
    end
    if not entry then return false end
    local s = S(entry)
    if not s then return false end
    s.lastCastAt = GetTime()
    s.pendingCastAt = s.lastCastAt
    -- Projection: this application is a stack in its own right, with its own expiry. Recorded
    -- before anything else so the swipe and the count are correct on the very next frame,
    -- with no bind, no bridge and no Cooldown Manager involved.
    if entry.project then
        s.casts = s.casts or {}
        s.casts[#s.casts + 1] = s.lastCastAt
        LiveCasts(entry, s)   -- prune in the same breath so the list cannot grow unbounded
    end
    -- A successful cast is evidence the buff is (re)applied, even when we cannot identify its
    -- instance. Without this, observedDrop latched true after the first genuine lapse and could
    -- never clear - clearing needs a live bind, and on the degraded path (no Cooldown Manager,
    -- bridge starved by ambiguity) there is none. The slot then claimed "down" for the rest of
    -- the fight and glowed at a tank whose buff was actually up. Cast evidence beats a stale flag.
    s.observedDrop = false
    -- Try the exact paths immediately. In combat the Cooldown Manager can answer this outright,
    -- which skips the bridge entirely - and the bridge is measurably wrong (it bound 744/749
    -- while the true instances were 745/750).
    local exact = FindInstanceExact(entry)
    if exact then
        s.trackedInstance = exact
        s.bindExact = true          -- identity proven
        s.pendingCastAt = nil
    end
    -- Also invalidate the per-frame pick: the cast may have happened AFTER GetState already
    -- ran this frame, and the renderer would then draw the pre-cast state one more time.
    pickCache.t = nil
    return true
end

-- A bridge candidate: one of our own buffs. auraInstanceID is secret while auras are, since
-- 12.1.0, so the guard is required: these get compared against trackedInstance later, and a
-- secret there throws. File-level: as closures these were allocated on every player aura event.
local function IsBridgeCandidate(id)
    return not IsSecret(id) and type(id) == "number" and IsOurs(id)
end

--- Per-entry half of OnPlayerAuraUpdate: binds a pending cast to its new instance, and clears
--- the tracked instance when the engine says it was removed. Every buff gets its own binding,
--- cast clock and drop evidence - blending them would let one buff's removal clear another's
--- instance.
--- @return boolean changed
local function UpdateEntry(entry, updateInfo)
    local s = S(entry)
    if not s then return false end
    local changed = false

    ExpireStalePendingCast(entry)

    -- Removal first: authoritative "it dropped".
    -- 12.1.0: the payload lists are secret in combat, so unwrap before iterating -
    -- ipairs() on a secret throws. Unreadable means we lose the authoritative drop
    -- for that tick, and EntryState decides (instance read, buff viewer, projection).
    local removed = updateInfo and Unsecret(updateInfo.removedAuraInstanceIDs)
    if removed and s.trackedInstance then
        for _, id in ipairs(removed) do
            if id == s.trackedInstance then
                s.trackedInstance = nil
                s.observedDrop = true   -- authoritative: the engine says it went away
                changed = true
                break
            end
        end
    end

    -- Bridge: bind a waiting cast to its instance. ADDED and UPDATED both, because re-casting
    -- a live buff refreshes the aura and the engine reports that as an update, not an addition.
    if updateInfo and s.pendingCastAt and (GetTime() - s.pendingCastAt) <= BRIDGE_WINDOW then
        -- IsOurs answers "a player-cast helpful buff", NOT "the maintenance buff" - spellId is
        -- secret in combat, so nothing here can tell two of our own buffs apart. Taking the
        -- first match meant a trinket/talent proc landing in the same batch could win the bind,
        -- and the slot then rendered THAT aura's applications as your stack count.
        -- So: bind only when the batch offers exactly ONE candidate. Two or more is genuinely
        -- ambiguous, and this module's fail direction is to stay UNKNOWN (icon, no swipe, no
        -- glow) rather than state a confident wrong number. pendingCastAt is deliberately left
        -- set so a later, cleaner batch can still bind before ExpireStalePendingCast drops it.
        local only, count = nil, 0
        local added = Unsecret(updateInfo.addedAuras)
        if added then
            for _, aura in ipairs(added) do
                local id = aura and aura.auraInstanceID
                if IsBridgeCandidate(id) then
                    count = count + 1
                    if only == nil then only = id end
                end
            end
        end
        -- Only fall through to updates when ADDED offered nothing; an ambiguous ADDED batch
        -- must not be rescued by a different aura merely refreshing in the same tick.
        local updated = count == 0 and Unsecret(updateInfo.updatedAuraInstanceIDs)
        if updated then
            for _, id in ipairs(updated) do
                if IsBridgeCandidate(id) then
                    count = count + 1
                    if only == nil then only = id end
                end
            end
        end
        diag.batches = diag.batches + 1
        diag.lastCandidates = count
        if count > diag.maxCandidates then diag.maxCandidates = count end
        if count == 1 then
            s.trackedInstance = only
            s.bindExact = false   -- bridge guess: unambiguous in this batch, still not proof
            s.pendingCastAt = nil
            changed = true
            diag.bound = diag.bound + 1
        elseif count > 1 then
            diag.ambiguous = diag.ambiguous + 1
        end
    end

    -- Re-sync from an exact source. Also picks the buff up after a /reload or spec change,
    -- where no cast of ours was ever observed. No aurasReadable guard: the Cooldown Manager
    -- path works while auras are secret, and the by-spell-id path already returns nil safely
    -- when they are - gating both on a GLOBAL readability flag suppressed the one source that
    -- still works in combat.
    if not s.trackedInstance then
        local exact = FindInstanceExact(entry)
        if exact then
            s.trackedInstance = exact
            s.bindExact = true
            changed = true
        end
    end

    return changed
end

--- Player aura change. Runs every maintained buff independently.
--- @return boolean changed - true when any entry's up/down state may have flipped (redraw)
function MaintenanceTracker.OnPlayerAuraUpdate(updateInfo)
    local list = SpellDB and SpellDB.GetMaintenanceDefensives and SpellDB.GetMaintenanceDefensives()
    if not list then return false end
    -- Upkeep slot switched off: nothing reads this state (IsSlotActive never asks GetState),
    -- and EntryState re-syncs from the exact sources when it is switched back on.
    local profile = BlizzardAPI and BlizzardAPI.GetProfile and BlizzardAPI.GetProfile()
    if profile and profile.showMaintenanceSlot == false then return false end
    local changed = false
    for e = 1, #list do
        if UpdateEntry(list[e], updateInfo) then changed = true end
    end
    return changed
end

--- Clear tracking. Called on SPEC CHANGE only (JustAC.lua) - deliberately NOT on combat exit:
--- Bone Shield (30s) and a fast Ironfur re-pull (<7s) both legitimately outlive a combat
--- boundary, so wiping there would drop a buff that is still up.
function MaintenanceTracker.Reset()
    -- Drop every entry's state wholesale: a different spec has different buffs, different
    -- cooldownIDs and different durations, so nothing here survives the switch.
    wipe(states)
    catalogExact, catalogRank, catalogAt = nil, nil, nil
    -- And invalidate the per-frame pick, or a spec change inside one frame would keep serving
    -- the OLD spec's entry until the next tick.
    pickCache.t = nil
    MaintenanceTracker._activeEntry = nil
end

--- WoW 12.0.5 re-randomizes every auraInstanceID at encounter/M+/PvP entry, so an instance
--- bound before that boundary is dead - and its death is ADMINISTRATIVE, not evidence.
--- Without this flush, EntryState watches the stale id stop existing and latches
--- observedDrop, producing the false "down" glow this module names as its worst failure.
--- The old id also never appears in removedAuraInstanceIDs again, so removal-based clearing
--- cannot recover it. Bindings only: cast clocks, projections, learned durations and
--- cooldownIDs key on our own timestamps and spell/cooldown ids, which survive the boundary.
--- pendingCastAt survives too - a cast still inside its bridge window binds against
--- POST-randomization added auras, whose fresh ids are the valid ones.
function MaintenanceTracker.FlushInstanceBindings()
    for _, s in pairs(states) do
        s.trackedInstance = nil
        s.bindExact = false
    end
    pickCache.t = nil
end

--- Local clock for the swipe: our own cast time plus the entry's static duration. Plain
--- numbers, no secret involved.
--- For `project` entries this is the PRIMARY source, not a fallback - see the projection note
--- above. For everything else it is the fallback used when the bind is unproven, because
--- drawing an unproven instance's real DurationObject can render a completely foreign timer
--- (a 20s trinket proc on a 7s buff), which reads as "wildly wrong" rather than "slightly off".
--- An estimate that drifts by a talent's worth of seconds beats a confidently wrong other clock.
--- @param entry table|nil - defaults to the entry the slot is currently showing
--- @return number|nil startTime, number|nil duration
function MaintenanceTracker.GetEstimatedCooldown(entry)
    entry = entry or MaintenanceTracker._activeEntry
    local s = S(entry)
    local effDur = EffectiveDuration(entry)
    if not (s and effDur) then return nil, nil end
    -- Which application the sweep should follow depends on how the buff behaves:
    --   stacks - anchor on the OLDEST live one, so the answer is "when do I lose a stack".
    --            Anchoring on the newest would restart the sweep on every press and never warn
    --            about the stack actually about to fall off.
    --   refresh - anchor on the NEWEST, because a recast replaces the timer rather than adding
    --            to it. Using the oldest there would expire the sweep while the buff is fresh.
    -- Prot Paladin's Shield of the Righteous is the refresh kind (project, no stacks).
    if entry.project then
        -- Take LiveCasts' duration, not the outer one: it carries PROJECTION_SAFETY, and the
        -- sweep is the main thing that margin exists for. Returning the full duration here
        -- would shorten the stack pruning while leaving the sweep running to the full length -
        -- the exact opposite of the intent, and invisible without reading both.
        local casts, projDur = LiveCasts(entry, s)
        if casts and #casts > 0 and projDur then
            return (entry.stacks and casts[1] or casts[#casts]), projDur
        end
        return nil, nil
    end
    if not s.lastCastAt then return nil, nil end
    return s.lastCastAt, effDur
end

--- Projected stack count for a `project` entry, or nil when the entry does not project.
--- Plain arithmetic over our own cast timestamps - nothing here reads an aura.
--- @return number|nil
function MaintenanceTracker.GetProjectedStacks(entry)
    entry = entry or MaintenanceTracker._activeEntry
    if not (entry and entry.project) then return nil end
    local casts = LiveCasts(entry, S(entry))
    return casts and #casts or 0
end

--- Was the current instance resolved by an exact path (FindInstanceExact), or guessed by the
--- bridge? Gates the bound aura's swipe and stack count: the engine renders the true values, but
--- only off the right instance.
--- @param entry table|nil - defaults to the entry the slot is currently showing
--- @return boolean
function MaintenanceTracker.IsBindExact(entry)
    entry = entry or MaintenanceTracker._activeEntry
    local s = S(entry)
    return (s and s.trackedInstance ~= nil and s.bindExact) or false
end

--- Diagnostics and tests only: the id -> category map production actually joins on, and
--- the per-record rule it must agree with. Production indexes the catalog (CatalogIndex)
--- and never calls Matches; tools/test_forever_tracked.py holds the two together.
MaintenanceTracker.ResolveCooldownIDs = ResolveCooldownIDs
MaintenanceTracker.MatchesCooldownInfo = Matches

--- The player's own warning time for this spec, in seconds, or nil for the entry's own.
--- Per spec, because each spec maintains a different buff with a different duration.
local function UserLead()
    local profile = BlizzardAPI and BlizzardAPI.GetProfile and BlizzardAPI.GetProfile()
    local specKey = SpellDB and SpellDB.GetSpecKey and SpellDB.GetSpecKey()
    local v = profile and specKey and profile.maintenanceLead and profile.maintenanceLead[specKey]
    return type(v) == "number" and v or nil
end

--- Live-buff verdict: "refresh" once inside the refresh window (when the entry has a
--- clock), else "up". Shared by the instance path and the viewer-boolean path.
--- chargeGated entries never pre-warn (pressing early throws away buff time); lead in
--- SECONDS if the entry specifies one, else the proportional fallback.
local function LiveVerdict(entry, s, instanceID)
    -- Explicit branch, NOT `chargeGated and nil or EffectiveDuration(entry)`: with the
    -- middle operand nil that idiom ALWAYS evaluates the right side, so a chargeGated
    -- entry got a duration - and therefore the pre-warn the comment below forbids.
    local effDur
    if not entry.chargeGated then effDur = EffectiveDuration(entry) end
    -- No clock at all (Bone Shield, chargeGated) - never pre-warn. Checked FIRST so
    -- the engine path below inherits exactly the same eligibility: the aura does
    -- carry a real 30s duration the engine would happily threshold, and asking it
    -- would resurrect the fabricated warning the curation exists to prevent.
    if not effDur then return "up" end
    -- SECONDS lead: the player's own if set, else the entry's, else the proportional fallback.
    local lead = UserLead() or entry.lead

    -- ENGINE TRUTH, when we hold the live instance. The aura's own remaining time,
    -- thresholded by the engine and read through the zero-gate (field-verified in
    -- combat 2026-08-10). This needs NO duration data - not the learned value, not
    -- the static book number, not a cast-time anchor - which retires every failure
    -- mode this function has had: a stale learned duration firing the cue seconds
    -- early, and a static number a talent had lengthened.
    -- Falls through on nil rather than guessing. Since 12.1.0 that is the normal case in
    -- combat: the duration read is refused while auras are secret (GetAuraDurationObject),
    -- so there the cast-time projection below decides.
    -- NOT for stacking entries. Those put every application in its OWN instance, so
    -- the one we hold is a single stack's clock, not the buff's - reading it would
    -- announce "refresh" while other stacks are still healthy. That is precisely the
    -- failure this module already paid for once (see the projecting-stacks note in
    -- EntryState: it cleared the swipe and glowed at a tank mid-uptime). For those
    -- the projection remains the authority. Refreshing buffs have exactly one
    -- instance, so its remaining time IS the buff's, and the engine wins.
    if instanceID and not entry.stacks and BlizzardAPI then
        local durObj = BlizzardAPI.GetAuraDurationObject
            and BlizzardAPI.GetAuraDurationObject("player", instanceID)
        if durObj then
            local below
            if lead and BlizzardAPI.IsDurationBelowSeconds then
                below = BlizzardAPI.IsDurationBelowSeconds(durObj, lead)
            elseif BlizzardAPI.IsDurationBelowPercent then
                below = BlizzardAPI.IsDurationBelowPercent(durObj, REFRESH_LEAD * 100)
            end
            if below ~= nil then return below and "refresh" or "up" end
        end
    end

    -- Fallback: the cast-time projection. The only answer for stacking entries (skipped above
    -- even when they hold an instance) and whenever no instance or engine answer is available.
    if s.lastCastAt then
        local elapsed = GetTime() - s.lastCastAt
        local fireAt = lead and (effDur - lead)
                       or (effDur * (1 - REFRESH_LEAD))
        if fireAt < 0 then fireAt = 0 end
        if elapsed >= fireAt then return "refresh" end
    end
    return "up"
end

--- Current state of the spec's maintenance buff.
--- @return string state - "up" (live, plenty of time) | "refresh" (live but inside its
---         refresh window - press it) | "down" | "unknown" | "none" (spec has none)
--- @return table|nil entry - the MAINTENANCE_DEFENSIVE entry
--- @return number|nil auraInstanceID - live instance, for the duration display
local function EntryState(entry)
    local s = S(entry)
    if not (entry and s) then return "none", nil, nil end
    local trackedInstance = s.trackedInstance
    ExpireStalePendingCast(entry)

    local alive = trackedInstance and InstanceAlive(trackedInstance)
    if alive == true then
        -- We have the instance, so nothing is waiting on the bridge any more. Clearing here
        -- covers the refresh case, where the recast never produced an addedAuras entry to
        -- bind against because the aura was updated rather than added.
        s.pendingCastAt = nil
        -- A live instance disproves an earlier drop, whichever path bound it. A cast
        -- (OnCastSucceeded), the exact re-lookup and the viewer's "active" below clear the flag
        -- themselves.
        s.observedDrop = false
        -- Buff is live - but "live" is not the same as "leave it alone". Once it is inside
        -- its refresh window the answer is press it again, so distinguish the two. Only when
        -- the entry carries a duration: Bone Shield deliberately has none, because its stacks
        -- are consumed by damage rather than expiring on a clock, so elapsed time would be a
        -- fabricated warning (see the note on the DEATHKNIGHT_1 entry).
        -- chargeGated: the button is limited by CHARGES, not by resources, so it cannot be held
        -- up perpetually and pressing early throws away buff time you may not get back. For
        -- those, skip the early "refresh" cue entirely and only signal once it has actually
        -- dropped - re-press then, if a charge happens to be banked. The pre-warning only makes
        -- sense for a resource dump (Ironfur, Ignore Pain) where an early press costs little.
        return LiveVerdict(entry, s, trackedInstance), entry, trackedInstance
    end
    -- Refused (auras secret): keep the binding and let the rest of the ladder answer.
    if trackedInstance and alive == false then
        -- Held an id the engine no longer knows: it expired without a removal batch. Still
        -- evidence of a drop - we watched a live instance stop existing.
        -- EXCEPT for projecting STACKING entries, where it is evidence of nothing. Those buffs
        -- put every application in its OWN instance, so the one we held lapsing is the normal
        -- case while other stacks are still on you. Latching observedDrop here is what cleared
        -- the swipe and glowed at a tank mid-uptime; the projection is the authority instead.
        -- A projecting entry that REFRESHES rather than stacks is deliberately excluded: it has
        -- only ever one instance, so that instance dying really does mean the buff is gone, and
        -- suppressing it would let a projected clock outlive an early removal.
        s.trackedInstance = nil
        if entry.project and entry.stacks then
            local casts = LiveCasts(entry, s)
            -- Only while the projection still holds an unexpired application. With none left,
            -- fall through so the viewer / observed-drop / unknown ladder decides as usual.
            if casts and #casts > 0 then
                return LiveVerdict(entry, s), entry, nil
            end
        end
        s.observedDrop = true
    end

    -- One more exact attempt before declaring it down. The Cooldown Manager answers this even
    -- mid-combat when the player has the spell on a shown viewer; the by-spell-id path covers
    -- out of combat and any aura that is not secreted.
    local direct = FindInstanceExact(entry)
    if direct then
        s.trackedInstance = direct
        s.bindExact = true
        s.observedDrop = false
        -- The live verdict, not a flat "up": while the instance read above is refused this
        -- branch answers every frame, and the refresh window would never be reported.
        return LiveVerdict(entry, s, direct), entry, direct
    end

    -- Engine-truth up/down WITHOUT an instance: the buff-viewer isActive boolean.
    -- true = the buff is live (no swipe to draw, but the slot must not glow "press
    -- me"); false = the engine itself watched it drop - the confident re-press cue
    -- this module otherwise only earns by observing a bound instance die.
    local viewerUp = ViewerBuffActive(entry)
    if viewerUp == true then
        s.pendingCastAt = nil
        s.observedDrop = false
        return LiveVerdict(entry, s), entry, nil
    elseif viewerUp == false then
        -- The engine watched it lapse. This is the one signal that must beat the projection:
        -- Ignore Pain is an absorb and can be eaten long before its timer, and a projected
        -- clock has no way to see that. Confirmed drop wins, so forget the projection too.
        s.observedDrop = true
        ClearProjection(s)
        return "down", entry, nil
    end

    -- Was the lookup above AUTHORITATIVE? That is a per-SPELL question, not a global one.
    -- This used to ask the global ShouldAurasBeSecret, which can answer "auras are readable"
    -- while THIS aura is still unreadable - secrecy is per spell (Ironfur measures
    -- ContextuallySecret, /jac inspect maintenance Q1). On that path a miss became a confident
    -- "down", glowing the button to tell a tank to re-press a buff they already have: the exact
    -- false-down this module says is worse than showing nothing. Ask about our spell.
    local auraUnreadable = true
    local CS = C_Secrets
    if CS and CS.ShouldSpellAuraBeSecret then
        local okS, isSecret = pcall(CS.ShouldSpellAuraBeSecret, entry.aura)
        if okS then auraUnreadable = isSecret and true or false end
    elseif BlizzardAPI and BlizzardAPI.AreAurasSecret then
        auraUnreadable = BlizzardAPI.AreAurasSecret() and true or false
    end
    if not auraUnreadable then
        -- This spell's aura reads plain right now, so the miss really does mean it is down.
        s.observedDrop = true
        ClearProjection(s)
        return "down", entry, nil
    end

    -- Unreadable, no instance, no viewer - the degraded path, and where projecting entries earn
    -- their keep. Our own casts are still perfectly good evidence: nothing above contradicted
    -- them, so an unexpired application means the buff is on us.
    if entry.project then
        local casts = LiveCasts(entry, s)
        if casts and #casts > 0 then
            return LiveVerdict(entry, s), entry, nil
        end
        -- Every projected application has expired. That is EVIDENCE, not ignorance, and the
        -- distinction is exact: s.casts only exists once a cast of ours landed, and a confirmed
        -- drop clears it to nil (and sets observedDrop, caught below). So a present-but-EMPTY
        -- list means one thing only - we watched our own applications run out and nothing
        -- refreshed them. LiveCasts returns nil when the duration is unknown, which correctly
        -- keeps that case at "unknown".
        --
        -- Without this the whole second stage of the cue needed a client CVar: with no Cooldown
        -- Manager there is no viewer boolean, 12.1.0 closed both routes to an aura instance, and
        -- a ContextuallySecret buff reads nothing - so the slot showed the refresh ants and then
        -- went silent, never reaching the "you have LOST it" flare. Measured in game 2026-08-11.
        -- The projection deliberately runs PROJECTION_SAFETY (0.25s) short, so this errs a
        -- quarter-second toward "re-press" rather than toward saying nothing at all.
        if casts then
            return "down", entry, nil
        end
    end

    -- The aura is unreadable and we hold no instance, so the lookup proves nothing. Claim
    -- "down" ONLY on evidence we actually saw it go away; otherwise this is ignorance, and
    -- ignorance must render as UNKNOWN (icon, no swipe, no glow) rather than a confident cue
    -- to re-press. Measured in game: an unbound tracker reported "down" for minutes while
    -- Ironfur was up, because "never bound" and "confirmed dropped" shared this return.
    if s.observedDrop then
        return "down", entry, nil
    end
    return "unknown", entry, nil
end

--- Urgency of one entry, lower = more deserving of the slot. This is the mini-queue: the slot
--- is an extension of the defensive queue for buffs a tank KEEPS UP, so it ranks by "which of
--- my rolling buffs needs a press", not by "which defensive suits this situation" (that is the
--- defensive queue's job, and the two must not duplicate each other).
--- Pressability matters as much as state: cueing a charge-gated button with no charge banked is
--- noise, so an unpressable entry sinks below a pressable one whatever its state.
local function Urgency(entry, state)
    -- IsSpellReady is CHARGE-AWARE: a charge spell counts as ready while any charge remains,
    -- even with another recharging underneath. It also counts a cooldown that ends with the
    -- GCD as ready, which IsSpellOnCooldown does not.
    local ready = true
    if BlizzardAPI and BlizzardAPI.IsSpellReady then
        ready = BlizzardAPI.IsSpellReady(entry.cast) and true or false
    end
    -- Resources too: readiness does not cover rage/holy power.
    if ready and BlizzardAPI and BlizzardAPI.IsSpellUsable then
        if BlizzardAPI.IsSpellUsable(entry.cast) == false then ready = false end
    end
    -- Nothing actionable -> yield the slot outright, below even a healthy buff. Shield Block
    -- with no charges banked is not upkeep information, it is noise occupying the one slot
    -- another buff could be using. Only if EVERY entry is unpressable does one of these win,
    -- and then the icon simply renders greyed.
    if not ready then return 9 end
    if state == "down"    then return 1 end
    if state == "refresh" then return 2 end
    if state == "unknown" then return 3 end   -- no claim; still beats a buff that is fine
    return 4                                   -- "up" with time left: nothing to say
end

-- Sound cue: an EDGE, not a level - "it just dropped", played once. Detected here, where
-- the pick is computed once per frame, so the main panel and the nameplate overlay (which
-- both draw this slot) cannot each play it. A previous state older than a second is
-- forgotten: GetState only runs in combat, so a stale "up" from the last pull must not
-- make a buff that simply is not up yet at this one read as a drop. Heard only while the
-- slot is on screen ("Show in" can hide every surface that draws it): the renderer notes
-- each frame it draws the slot (NoteSlotShown).
local lastCueState, lastCueAt, slotShownAt = nil, 0, -1
local function CueSound(state, now, entry)
    local prev = (now - lastCueAt <= 1) and lastCueState or nil
    lastCueState, lastCueAt = state, now
    if prev == nil or prev == state then return end
    if not (UnitAffectingCombat and UnitAffectingCombat("player")) then return end
    if now - slotShownAt > 0.5 then return end
    local profile = BlizzardAPI and BlizzardAPI.GetProfile and BlizzardAPI.GetProfile()
    local key = profile and profile.maintenanceSound
    if not key or key == "None" then return end
    local at = profile.maintenanceSoundAt or "drop"
    -- "Needs refreshing" only exists for a buff with a clock (the option is hidden for the
    -- rest), so a saved "refresh" from another spec must not silence the drop here.
    if at == "refresh" and not (entry and entry.dur and not entry.chargeGated) then at = "both" end
    -- A drop is only a drop from a state that had the buff: "unknown" -> "down" is the
    -- tracker making up its mind, not the buff going away.
    local dropped = state == "down" and (prev == "up" or prev == "refresh")
    local warned = state == "refresh" and prev == "up"
    if not ((dropped and at ~= "refresh") or (warned and at ~= "drop")) then return end
    local LSM = LibStub("LibSharedMedia-3.0", true)
    local file = LSM and LSM:Fetch(LSM.MediaType.SOUND, key, true)
    if file then PlaySoundFile(file, "Master") end
end

--- The renderer drew the slot this frame. Gates the sound cue (CueSound).
function MaintenanceTracker.NoteSlotShown()
    slotShownAt = GetTime()
end

-- Store on EVERY exit, not just the timestamp: setting `t` alone made the second call
-- in a frame hit the cache and return nils, blanking the slot. Module-level: as an
-- inline closure this allocated once per rendered frame while the slot was live.
local function MemoPick(now, state, entry, inst)
    CueSound(state, now, entry)
    pickCache.t, pickCache.state, pickCache.entry, pickCache.inst = now, state, entry, inst
    MaintenanceTracker._activeEntry = entry
    return state, entry, inst
end

--- The entry the slot should show right now, picked across everything the spec maintains.
--- Falls back to the first entry so the slot always has an icon to draw.
--- @return string state, table|nil entry, number|nil auraInstanceID
function MaintenanceTracker.GetState()
    local now = GetTime()
    if pickCache.t == now then return pickCache.state, pickCache.entry, pickCache.inst end
    local list = SpellDB and SpellDB.GetMaintenanceDefensives and SpellDB.GetMaintenanceDefensives()
    if not list then
        return MemoPick(now, "none", nil, nil)
    end
    -- Single-entry specs are the norm (currently all of them), and ranking one candidate can
    -- only ever pick that candidate - so skip Urgency entirely, which also skips its readiness
    -- and usability queries. The ranking stays for when a spec maintains two buffs again; it
    -- just stops costing anything while it cannot discriminate.
    if #list == 1 then
        local st, en, inst = EntryState(list[1])
        return MemoPick(now, st or "unknown", en or list[1], inst)
    end
    local bestState, bestEntry, bestInst, bestRank
    for i = 1, #list do
        local st, en, inst = EntryState(list[i])
        local rank = Urgency(list[i], st)
        -- Strictly less-than, so ties keep LIST ORDER - the spec's own curated priority.
        if bestRank == nil or rank < bestRank then
            bestState, bestEntry, bestInst, bestRank = st, en or list[i], inst, rank
        end
    end
    -- memo also records _activeEntry: GetEstimatedCooldown/IsBindExact are called by the
    -- renderer without an entry argument, and must answer about the buff actually on screen.
    return MemoPick(now, bestState or "unknown", bestEntry, bestInst)
end

--------------------------------------------------------------------------------
-- Crowd-control break: what can I press to get out of THIS?
--------------------------------------------------------------------------------
-- No bridge, no instance binding, no exact-bind gate: C_LossOfControl is asked directly. The
-- count and the duration object carry no secrecy flag, but the entry itself, and with it the
-- type of CC, is documented as secret since Retail 12.1.7 and the WoW Forever launch
-- (MechanicsFromLoC): then no escape is offered.
--
-- locType is a cstring from the engine; SpellMechanic ids are what the breaker data is keyed
-- on, so this maps between them. Several types share a mechanic set on purpose (a fear break
-- generally also covers horrify/turn). An unrecognised locType yields nothing rather than a
-- guess: suggesting the wrong escape to a stunned tank is worse than suggesting none.
local LOC_TYPE_MECHANICS = {
    STUN            = { 12, 13 },       -- stunned, frozen
    STUN_MECHANIC   = { 12, 13 },
    FEAR            = { 5, 23, 24 },    -- fleeing, turned, horrified
    FEAR_MECHANIC   = { 5, 23, 24 },
    HORROR          = { 24, 23 },
    ROOT            = { 7, 13 },        -- rooted, frozen
    SNARE           = { 11, 8 },        -- snared, slowed
    CHARM           = { 1 },            -- charmed
    POSSESS         = { 1 },
    CONFUSE         = { 2 },            -- disoriented
    SLEEP           = { 10 },           -- asleep
    INCAPACITATE    = { 14, 17, 2 },    -- incapacitated, polymorphed, disoriented
    DISARM          = { 3 },            -- disarmed
    -- SILENCE / PACIFYSILENCE / SCHOOL_INTERRUPT are deliberately absent: almost nothing
    -- breaks them, and an empty result is the honest answer.
}

--- Mechanics for one loss-of-control entry, or nil.
--- IMPORTANT: since Retail 12.1.7 and WoW Forever launch, the API docs flag the player's own data
--- SecretWhenLossOfControlRestricted: "always" secret outside spectating. locType has no
--- NeverSecret of its own, so expect it secret. Indexing a table with a secret key throws, so
--- guard it: a secret locType yields nil (no break shown).
local function MechanicsFromLoC(data)
    local lt = data and data.locType
    if IsSecret(lt) or type(lt) ~= "string" then return nil end
    return LOC_TYPE_MECHANICS[lt]
end

--- The CC currently on the player that we can actually do something about.
--- @return number|nil spellID to press
--- @return number|nil itemID always 0: breakers granted by an item are skipped
--- @return any|nil durationObject the CC's remaining time, for the swipe
function MaintenanceTracker.GetCCBreak()
    local LOC = C_LossOfControl
    if not (LOC and LOC.GetActiveLossOfControlDataCount and LOC.GetActiveLossOfControlData) then
        return nil
    end
    local okC, count = pcall(LOC.GetActiveLossOfControlDataCount)
    if not okC or IsSecret(count) or (count or 0) < 1 then return nil end

    local CCB = LibStub("JustAC-CCBreakers", true)
    if not (CCB and CCB.GetBreakers) then return nil end

    for i = 1, count do
        local okD, data = pcall(LOC.GetActiveLossOfControlData, i)
        local mechanics = okD and MechanicsFromLoC(data)
        if mechanics then
            for m = 1, #mechanics do
                local breakers = CCB.GetBreakers(mechanics[m])
                if breakers then
                    for spellID, itemID in pairs(breakers) do
                        -- Castability is also the passive filter: the generated table is
                        -- sourced from mechanic-immunity effects, which includes passives and
                        -- abilities that are only immune mid-cast. Requiring "known and ready
                        -- right now" drops those without hand-maintaining an exclusion list.
                        if itemID == 0 and BlizzardAPI
                           and BlizzardAPI.IsSpellAvailable and BlizzardAPI.IsSpellAvailable(spellID)
                           and (not BlizzardAPI.IsSpellReady or BlizzardAPI.IsSpellReady(spellID)) then
                            local okDur, dur = pcall(LOC.GetActiveLossOfControlDuration, "player", i)
                            return spellID, 0, okDur and dur or nil
                        end
                    end
                end
            end
        end
    end
    return nil
end

-- Mechanics a druid form-cancel escapes AND that we can actually DETECT. Shifting breaks roots,
-- snares and slows - but C_LossOfControl only reports hard loss-of-control, and a pure movement
-- slow is not one: measured in game, a slow gave count=0. There is no non-secret fallback either
-- (GetUnitSpeed is SecretWhenUnitStatsRestricted). So of the three, ONLY roots are detectable,
-- and only roots can be offered. Do not re-add 8/11 without a detection path that exists.
local FORM_ESCAPABLE = { [7] = true }  -- rooted (the only form-escapable CC C_LossOfControl reports)

--- A druid-only escape via the player's selected /cancelform macro, for the root cases
--- the breaker table misses (FORM_ESCAPABLE). Returns the macro's name + duration when the player is held
--- by a form-escapable mechanic AND has designated a macro. Kept separate from GetCCBreak: that
--- returns a spell to render, this returns a MACRO, which the renderer draws differently.
--- @param profile table
--- @return string|nil macroName, any|nil durationObject
function MaintenanceTracker.GetCCBreakMacro(profile)
    local macroName = profile and profile.ccBreakMacro
    if not macroName or macroName == "" then return nil end
    local LOC = C_LossOfControl
    if not (LOC and LOC.GetActiveLossOfControlDataCount and LOC.GetActiveLossOfControlData) then
        return nil
    end
    local okC, count = pcall(LOC.GetActiveLossOfControlDataCount)
    if not okC or IsSecret(count) or (count or 0) < 1 then return nil end
    for i = 1, count do
        local okD, data = pcall(LOC.GetActiveLossOfControlData, i)
        local mechanics = okD and MechanicsFromLoC(data)
        if mechanics then
            for m = 1, #mechanics do
                if FORM_ESCAPABLE[mechanics[m]] then
                    local okDur, dur = pcall(LOC.GetActiveLossOfControlDuration, "player", i)
                    return macroName, okDur and dur or nil
                end
            end
        end
    end
    return nil
end

--- Is the maintenance slot actually on screen right now? Shared by the renderer (which draws
--- it) and the defensive queue builder (which must then NOT also list the same ability, since
--- the slot sits inside the defensive cluster and would show the icon twice in one row).
--- @param profile table
--- @return boolean active, table|nil entry
function MaintenanceTracker.IsSlotActive(profile)
    if not profile then return false, nil end
    -- Combat only, matching the renderer - out of combat the ability belongs in the normal
    -- defensive queue like any other, so the exclusion must lift with the slot.
    if not (UnitAffectingCombat and UnitAffectingCombat("player")) then return false, nil end
    -- Upkeep is read even while the escape below holds the slot: the sound cue is an edge
    -- between two reads, and a buff that drops during a stun has to be heard after it.
    local upkeep = profile.showMaintenanceSlot ~= false
    local entry = upkeep and select(2, MaintenanceTracker.GetState()) or nil
    -- The frame has TWO independent uses, not one feature with a sub-feature: upkeep, and
    -- escaping crowd control. Either can claim it alone. A caster with no maintenance buff can
    -- still want the escape button, and a tank can want upkeep without it - so the slot is live
    -- if EITHER is enabled and has something to say.
    -- No entry is returned for the CC case: nothing is being maintained, so the defensive queue
    -- has nothing to exclude.
    if profile.showCCBreak and MaintenanceTracker.GetCCBreak and MaintenanceTracker.GetCCBreak() then
        return true, nil
    end
    if not upkeep then return false, nil end
    -- The PICKED entry (GetState above), not list[1]. This used to return the spec's first
    -- entry, so a spec maintaining two buffs always drew the first one while GetState
    -- reported the other's state - the icon said Shield Block while the timer belonged to
    -- Ignore Pain. It also
    -- decides what the defensive queue excludes, so returning the wrong one hid the buff that
    -- was not being shown from BOTH surfaces.
    if not entry then return false, nil end
    return true, entry
end
