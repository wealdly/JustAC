# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""RedundancyFilter's player aura cache and refresh-window check, against the real file.

- An invalidation empties the cache's three subtables in place (they are reused by the next
  refresh) and still forces a rebuild, whatever the clock reads.
- Each timing record carries when it was read; the out-of-combat snapshot shares those records.
- A timing read taken before our latest cast in combat describes the application that cast
  replaced: the refresh-window check yields to the cast while its latch holds, then fails open.
- The in-flight cast is read only for members of a maintained buff group.

Run: python tools/test_redundancy_cache.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
libs = {}
LibStub = setmetatable({
    NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end,
}, { __call = function(_, name) return libs[name] end })
secret = {}
BlizzardAPI = {
    IsSecretValue = function(v) return v == secret end,
    Unsecret = function(v) if v ~= secret then return v end end,
    AreAurasSecret = function() return restricted end,
    IsForever = function() return false end,
    GetDebugMode = function() return false end,
}
libs["JustAC-BlizzardAPI"] = BlizzardAPI
libs["JustAC-SpellDB"] = {
    CLASS_MAINTAINED_BUFFS = { ROGUE = { { group = { 111, 112 } } } },
}
now = 0.1; combat = false; restricted = false
function GetTime() return now end
function UnitAffectingCombat() return combat end
function wipe(t) for k in pairs(t) do t[k] = nil end end
function CreateFrame()
    return { RegisterEvent = function() end, SetScript = function() end }
end
batchReads = 0
liveList = {
    { spellId = 91001, name = "First", auraInstanceID = 1, duration = 20, expirationTime = 120 },
    { spellId = 91002, name = "Second", auraInstanceID = 2, duration = 40, expirationTime = 140 },
}
C_UnitAuras = {
    GetUnitAuras = function() batchReads = batchReads + 1; return liveList end,
    GetAuraDataByIndex = function() error("indexed aura access denied") end,
}
castReads, castID = 0, nil
function UnitCastingInfo()
    castReads = castReads + 1
    return nil, nil, nil, nil, nil, nil, nil, nil, castID
end
"""


def cache_checks():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    for file in ("BlizzardAPI/SecretValues.lua", "RedundancyFilter.lua"):
        lua.execute((ROOT / file).read_text(encoding="utf-8"))
    lua.execute(r"""
        R = LibStub("JustAC-RedundancyFilter")
        -- A clock under the cache lifetime: an invalidated cache must still rebuild.
        cache = R.GetAuraCache()
        assert(batchReads == 1 and cache.complete and cache.byID[91001] and cache.byID[91002])
        assert(cache.auraInfo[91001].readAt == 0.1, "a timing record carries when it was read")
        byID, byName, auraInfo = cache.byID, cache.byName, cache.auraInfo
        liveList = { liveList[2] }
        R.InvalidateCache()
        assert(next(byID) == nil and next(byName) == nil and next(auraInfo) == nil,
            "an invalidation empties the subtables")
        assert(cache.complete == nil and cache.hasSecrets == nil)
        cache = R.GetAuraCache()
        assert(batchReads == 2, "an invalidated cache is rebuilt even at a clock near zero")
        assert(cache.byID == byID and cache.byName == byName and cache.auraInfo == auraInfo,
            "the subtables are reused, not reallocated")
        assert(cache.byID[91001] == nil and cache.byID[91002] and cache.complete)
        assert(R.GetAuraCache() == cache and batchReads == 2, "a fresh cache makes no new read")

        -- The out-of-combat snapshot answers in combat, from the shared timing records.
        now = 100
        R.InvalidateCache()
        cache = R.GetAuraCache()
        local record = cache.auraInfo[91002]
        assert(batchReads == 3 and record.readAt == 100)
        local expiry, takenAt = R.GetTrustedAuraExpiry(91002)
        assert(expiry == 140 and takenAt == 100)
        now = 101
        R.InvalidateCache()
        R.GetAuraCache()
        expiry, takenAt = R.GetTrustedAuraExpiry(91002)
        assert(expiry == 140 and takenAt == 101, "each complete scan refreshes the snapshot")
        combat = true; restricted = true; now = 102
        R.FlushInstanceMaps()
        R.InvalidateCache()
        cache = R.GetAuraCache()
        assert(batchReads == 4 and not cache.complete and cache.hasSecrets)
        assert(cache.byID[91002] and cache.auraInfo[91002].expirationTime == 140,
            "in combat the snapshot fills what the instance maps cannot")
        assert(R.GetTrustedAuraExpiry(91002) == 140, "the snapshot survives an in-combat invalidation")

        -- The cast in flight is read only for a maintained-group member.
        castID = 111
        local redundant = R.IsSpellRedundant(424242, {})
        assert(redundant == false and castReads == 0, "a spell in no group never reads the cast")
        local reason
        redundant, reason = R.IsSpellRedundant(112, {})
        assert(redundant == true and castReads == 1 and reason:find("in flight"),
            "a sibling of the cast in flight is held")
        castID = 999
        redundant, reason = R.IsSpellRedundant(112, {})
        assert(castReads == 2 and not (reason and reason:find("in flight")),
            "another cast holds nothing")
    """)


def pandemic_checks():
    source = (ROOT / "RedundancyFilter.lua").read_text(encoding="utf-8")
    start = source.index("local function IsInPandemicWindow(spellID)")
    end = source.index("\n-- Check if player has a buff by exact name", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, info, latch = 100, nil, false
        function GetTime() return now end
        inCombatActivations = {}
        function GetAuraInfo() return info end
        function ActivationLive() return latch end
        function RefreshWindow(duration) return duration * 0.3 end
    """ + source[start:end] + "\n_IsInPandemicWindow = IsInPandemicWindow")
    g = lua.globals()
    window = g._IsInPandemicWindow

    def case(read_at, cast_at, latch, left=3):
        g.info = lua.table(duration=20, expirationTime=100 + left, readAt=read_at)
        g.inCombatActivations[5171] = cast_at
        g.latch = latch
        return window(5171)

    assert case(90, None, False) is True, "no cast: the reading says it is running out"
    assert case(90, None, False, left=15) is False, "no cast: plenty left"
    assert case(90, 95, True) is False, "a cast after the reading: the reading is of the old application"
    assert case(90, 95, False) is True, "once the latch ends the old reading is all there is: allow"
    assert case(96, 95, True) is True, "a reading newer than the cast is the one to trust"
    assert case(None, 95, True) is True, "a record with no read time is used as it stands"
    g.info = None
    g.latch = True
    assert window(5171) is False, "no timing at all and a live latch: just cast"
    g.latch = False
    assert window(5171) is True, "no timing and no latch: allow"


def main():
    cache_checks()
    pandemic_checks()
    print("Redundancy cache: invalidation keeps the subtables, snapshot shares its records, "
          "a cast outranks an older reading, cast read limited to group members")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
