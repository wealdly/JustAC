# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# MaintenanceTracker.IsTrackedAuraActive against a stubbed Cooldown Manager: WoW Forever lets a
# spell's cooldown entry sit in Tracked Buffs beside its aura entry (measured: Rend's Essential
# entry 199859 next to its aura entry 199656), and only the AURA entry may answer "is it up".
#
# Run: python tools/test_forever_tracked.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
LibStub:NewLibrary("JustAC-SpellDB")
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
secret = {}
B.IsSecretValue = function(v) return v == secret end
B.Unsecret = function(v) return v end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
now = 0
function GetTime() return now end
function UnitAffectingCombat() return true end
function CreateFrame()
    local f = {}
    function f:RegisterEvent() end
    function f:RegisterUnitEvent() end
    function f:SetScript() end
    function f:HookScript() end
    return f
end
hooksecurefunc = function() end
Enum = { CooldownViewerCategory = { Essential = 0, Utility = 1, TrackedBuff = 2, TrackedBar = 3,
                                    GroupBuff = 4, HiddenActive = -1, HiddenPassive = -2 } }
-- Rend: its cooldown entry 199859 (default Essential) and its aura entry 199656 (default TrackedBuff).
sets = { [0] = { 199859 }, [2] = { 199656 } }
C_CooldownViewer = {
    GetCooldownViewerCategorySet = function(c) return sets[c] or {} end,
    GetCooldownViewerCooldownInfo = function() return { spellID = 772 } end,
}
items = {}
-- The module captures C_UnitAuras at load: route its instance read through a swappable function.
auraData = function() return nil end
C_UnitAuras = { GetAuraDataByAuraInstanceID = function(...) return auraData(...) end }
local function item(cid, active) return { GetCooldownID = function() return cid end, isActive = active } end
function SetItems(spellActive, auraActive)
    items = { item(199859, spellActive), item(199656, auraActive) }
end
viewerShown = true
BuffIconCooldownViewer = {
    IsShown = function() return viewerShown end, IsVisible = function() return viewerShown end,
    itemFramePool = { EnumerateActive = function()
        local i = 0
        return function() i = i + 1; return items[i] end
    end },
}
"""


def catalog_checks(check):
    """One catalog scan is shared by the timed tracked-aura lookups, and the shared index
    resolves exactly what the exported matcher matches (ranks, overrides, linked ids)."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(r"""
        LibStub:NewLibrary("JustAC-RotationImport").RankBase = function(id)
            if id >= 1000 and id < 1010 then return 1000 end
            return id
        end
        infoCalls = 0
        sets = { [0] = { 1, 2, 3 }, [2] = { 4, 5, 3 }, [4] = { 6 } }
        infos = {
            [1] = { spellID = 1003 },
            [2] = { spellID = 50, overrideSpellID = 60, overrideTooltipSpellID = 61 },
            [3] = { spellID = 70, linkedSpellID = 71, linkedSpellIDs = { 72, 1005 } },
            [4] = { spellID = 1001, linkedSpellIDs = { 80 } },
            [5] = { spellID = 90 },
            [6] = { spellID = secret, linkedSpellIDs = { 50 } },
        }
        C_CooldownViewer.GetCooldownViewerCooldownInfo = function(cid)
            infoCalls = infoCalls + 1
            return infos[cid]
        end
    """)
    lua.execute((ROOT / "MaintenanceTracker.lua").read_text(encoding="utf-8"))
    MT = lua.eval('LibStub("JustAC-MaintenanceTracker")')
    g = lua.globals()
    g.now = 50
    for spell in (9001, 9002, 9003):
        check(MT.IsTrackedAuraActive(spell) is None, ("no catalog entry", spell))
    check(g.infoCalls == 7, ("three lookups share one catalog scan", g.infoCalls))
    g.now = 53
    MT.IsTrackedAuraActive(9004)
    check(g.infoCalls == 7, ("a lookup inside the interval reuses the scan", g.infoCalls))
    g.now = 56
    for spell in (9001, 9002, 9003):
        MT.IsTrackedAuraActive(spell)
    check(g.infoCalls == 14, ("the timed rescan is one scan for all of them", g.infoCalls))
    brute = lua.eval("""function(entry)
        local out = {}
        for cat = 0, 4 do
            for _, cid in ipairs(sets[cat] or {}) do
                if LibStub("JustAC-MaintenanceTracker").MatchesCooldownInfo(entry, infos[cid]) then
                    out[cid] = cat
                end
            end
        end
        return out
    end""")
    same = lua.eval("""function(a, b)
        for k, v in pairs(a) do if b[k] ~= v then return false end end
        for k, v in pairs(b) do if a[k] ~= v then return false end end
        return true
    end""")
    for cast, aura in ((1000, 1000), (1007, 1007), (60, 60), (61, 999), (999, 71), (72, 72),
                       (50, 50), (80, 90), (90, 80), (12345, 12345), (70, 1001)):
        entry = lua.eval("{ cast = %d, aura = %d }" % (cast, aura))
        got = MT.ResolveCooldownIDs(entry)
        check(same(got, brute(entry)), ("index answers what the matcher matches", cast, aura, dict(got)))
    entry = lua.eval("{ cast = 70, aura = 70 }")
    check(dict(MT.ResolveCooldownIDs(entry)) == {3: 2}, "an id in two categories keeps the later one")
    before = g.infoCalls
    MT.ResolveCooldownIDs(entry)
    check(g.infoCalls == before, "a resolved entry is not scanned again")
    g.now = 57
    MT.ResolveCooldownIDs(lua.eval("{ cast = 4242, aura = 4242 }"))
    check(g.infoCalls == before + 7, "a maintenance entry resolves from a fresh scan")


def slot_checks(check):
    """The upkeep slot: a refused instance read with the Cooldown Manager supplying the
    instance still reaches "refresh"; with the slot switched off, aura events do no work."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(r"""
        entry = { cast = 100, aura = 100, dur = 10, lead = 3, project = true, stacks = true }
        LibStub("JustAC-SpellDB").GetMaintenanceDefensives = function() return { entry } end
        profile = {}
        LibStub("JustAC-BlizzardAPI").GetProfile = function() return profile end
        sets = { [2] = { 500 } }
        C_CooldownViewer.GetCooldownViewerCooldownInfo = function() return { spellID = 100 } end
        items = { {
            GetCooldownID = function() return 500 end,
            GetAuraSpellInstanceID = function() return 42 end,
            GetAuraDataUnit = function() return "player" end,
            isActive = true,
        } }
        auraData = function() error("denied") end
    """)
    lua.execute((ROOT / "MaintenanceTracker.lua").read_text(encoding="utf-8"))
    MT = lua.eval('LibStub("JustAC-MaintenanceTracker")')
    g = lua.globals()
    g.now = 100
    check(MT.OnCastSucceeded(100) is True, "the maintenance cast is recognised")
    g.now = 101
    state, _, inst = MT.GetState()
    check(state == "up" and inst == 42, ("fresh cast: up on the Cooldown Manager instance", state, inst))
    g.now = 108
    state, _, inst = MT.GetState()
    check(state == "refresh" and inst == 42, ("inside the lead with the read refused: refresh", state, inst))
    removal = lua.eval("{ removedAuraInstanceIDs = { 42 } }")
    lua.execute("profile.showMaintenanceSlot = false")
    check(MT.OnPlayerAuraUpdate(removal) is False, "slot off: the aura event is skipped")
    lua.execute("profile.showMaintenanceSlot = true")
    check(MT.OnPlayerAuraUpdate(removal) is True, "slot on: the removal is seen")


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute((ROOT / "MaintenanceTracker.lua").read_text(encoding="utf-8"))
    MT = lua.eval('LibStub("JustAC-MaintenanceTracker")')
    g = lua.globals()
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    # A viewer that never showed an aura active this session is unproven: its "down" is no answer
    # (a frozen or blocked viewer would otherwise read every aura down forever).
    lua.execute("SetItems(true, false)")
    diagnostic = lua.table()
    check(MT.IsTrackedAuraActive(772, diagnostic) is None, "unproven viewer: down is no answer")
    check(diagnostic.reason == "viewer-unproven", ("unproven reason", diagnostic.reason))
    lua.execute("SetItems(false, true)")
    check(MT.IsTrackedAuraActive(772) is True, "an active aura proves the viewer live")
    lua.execute("SetItems(true, false)")
    check(MT.IsTrackedAuraActive(772) is False, "spell entry 'active' must not read as the debuff being up")
    lua.execute("SetItems(true, true)")
    check(MT.IsTrackedAuraActive(772) is True, "aura entry active: up")
    lua.execute("SetItems(false, false)")
    check(MT.IsTrackedAuraActive(772) is False, "aura entry inactive: down")
    g.viewerShown = False
    check(MT.IsTrackedAuraActive(772) is None, "hidden viewer: no answer (its data is frozen)")
    g.viewerShown = True
    # IsVisible can return a secret (SecretReturnsForAspect Shown): no evidence, no answer.
    lua.execute("BuffIconCooldownViewer.IsVisible = function() return secret end")
    check(MT.IsTrackedAuraActive(772) is None, "a secret visibility read gives no answer")
    lua.execute("BuffIconCooldownViewer.IsVisible = function() return viewerShown end")
    # A bound instance: present, confirmed gone, or the read refused while auras are secret
    # (RequiresUnitAuraAccess). A refusal is unknown, never a drop.
    for setup, want, why in (
        ("auraData = function() return {} end", True, "aura present"),
        ("auraData = function() return nil end", False, "confirmed gone"),
        ("auraData = function() return secret end", True, "secret payload still exists"),
        ("auraData = function() error('denied') end", None, "refused read is unknown"),
    ):
        lua.execute(setup)
        got = MT._InstanceAlive(42)
        check(got is want, (why, got))
    lua.execute("auraData = function() return nil end")
    for setup, verdict, reason in (
        ("viewerShown=false", None, "viewer-hidden-or-unavailable"),
        ("viewerShown=true;SetItems(true,false)", False, "aura-inactive"),
        ("SetItems(false,true)", True, "aura-active"),
        ("SetItems(true,secret)", None, "activity-secret"),
        ("SetItems(true,nil)", None, "activity-unavailable"),
        ("items={items[1]}", None, "cooldown-entry-not-aura"),
        ("items={}", None, "no-matching-item"),
        ("items={{GetCooldownID=function() error('denied') end}}", None, "cooldown-id-denied"),
        ("items={{GetCooldownID=function() return secret end}}", None, "no-matching-item"),
    ):
        lua.execute(setup)
        diagnostic = lua.table()
        check(MT.IsTrackedAuraActive(772, diagnostic) is verdict, setup)
        check(diagnostic.reason == reason, (setup, diagnostic.reason, reason))
    # A viewer frame that errors (a patch forbidding it) is no answer, never a thrown error.
    lua.execute("SetItems(false,true)")
    for setup in ("BuffIconCooldownViewer.IsVisible = function() error('forbidden') end",
                  "BuffIconCooldownViewer.IsVisible = function() return true end;"
                  " BuffIconCooldownViewer.itemFramePool.EnumerateActive = function() error('forbidden') end"):
        lua.execute(setup)
        diagnostic = lua.table()
        check(MT.IsTrackedAuraActive(772, diagnostic) is None, ("erroring viewer", setup))
        check(diagnostic.reason == "viewer-error", ("viewer-error reason", diagnostic.reason))
    diagnostic = lua.table()
    check(MT.IsTrackedAuraActive(999, diagnostic) is None, "unresolved spell stays unknown")
    check(diagnostic.reason == "no-resolved-entry", "unresolved spell has an explicit reason")

    catalog_checks(check)
    slot_checks(check)

    for why in bad:
        print("  FAIL", why)
    print("forever tracked: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
