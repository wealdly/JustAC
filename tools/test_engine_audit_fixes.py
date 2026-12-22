# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Defensive and pre-combat engine regressions.

Loads the real DefensiveEngine.lua and PrecombatEngine.lua:
  * the defensive list's lead pass honours Proc Priority and the free-heal gate, on the list and on action-bar procs alike;
  * each surface's defensive cluster leaves out what that surface's own damage row shows;
  * a rebuild the throttle skipped asks the update loop for a retry;
  * a party member carrying any member of a group buff's family counts as buffed;
  * one consumable scan reads the player's aura list once;
  * the tracked preparation read is taken once per GetTime() and dropped by ClearCache.

Run: python tools/test_engine_audit_fixes.py
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).parent))

from lupa import LuaRuntime  # type: ignore[import-not-found]  # noqa: E402

from test_forever_defaults import load  # noqa: E402
from test_self_lockout import setup  # noqa: E402
from test_support_queue_fixes import new_runtime, seq  # noqa: E402


def test_lead_pass():
    """The procs-only pass takes the lead tier, not every entry that glows."""
    lua = load(True)
    # The engine resolves the scanner at load, so it must exist before setup() loads it.
    lua.execute("""
        scannerProcs = {}
        LibStub:NewLibrary("JustAC-ActionBarScanner").GetDefensiveProccedSpells =
            function() return scannerProcs end
    """)
    setup(lua)
    lua.execute("""
        procced, healing, healUnneeded, floatUp = {}, {}, false, false
        BlizzardAPI.IsSpellProcced = function(id) return procced[id] == true end
        BlizzardAPI.IsHealingUnneeded = function() return healUnneeded end
        BlizzardAPI.IsAuraActive = function(_, id) return id == 999 and floatUp end
        SpellDB.IsHealingSpell = function(id) return healing[id] == true end
        SpellDB.GetDefensiveAuraHint = function(id)
            if id == 17 then return { floatAuras = { 999 } } end
        end
        C_UnitAuras = C_UnitAuras or {}
        C_UnitAuras.GetPlayerAuraBySpellID = function() return nil end
        function Build(isLow)
            now = now + 0.5
            wipe(rotationFilterCache)
            local ids = {}
            for _, e in ipairs(DE.GetDefensiveSpellQueue(addon, isLow, true)) do
                local tag = ""
                if e.isProcced then tag = "*" end
                ids[#ids + 1] = e.spellID .. tag
            end
            return table.concat(ids, ",")
        end
        function Reset(mode)
            procced, healing, healUnneeded, floatUp, scannerProcs = {}, {}, false, false, {}
            profile.defensives.displayMode = mode
            profile.defensives.showProcs = nil
            profile.defensives.spellSettings = nil
            profile.defensives.maxIcons = 4
        end
    """)
    build = lua.globals().Build

    def run(mode, script, low=False):
        lua.globals().Reset(mode)
        lua.execute(script)
        return build(low)

    always = run("always", "")
    assert sorted(always.split(",")) == ["17", "2061"], always
    first, second = always.split(",")
    assert run("healthBased", "") == "", "healthy and nothing procced: an empty cluster"

    # Proc Priority on (the default): a proc leads, at any health.
    lead = f"{second}*,{first}"
    assert run("always", f"procced[{second}] = true") == lead
    assert run("healthBased", f"procced[{second}] = true") == f"{second}*"

    # Proc Priority off: it keeps its list place and still glows; health-based, it waits.
    pinned = f"procced[{second}] = true; profile.defensives.spellSettings = {{[{second}] = {{procPriority = false}}}}"
    assert run("always", pinned) == f"{first},{second}*", "Proc Priority off was hoisted anyway"
    assert run("healthBased", pinned) == "", "Proc Priority off was shown as a proc at full health"
    assert run("always", pinned + f"; scannerProcs = {{{second}}}") == f"{first},{second}*"

    # Proc Priority off is the one way to hold a proc back: the retired Include Procced
    # Defensives switch is ignored, so a stale saved false changes nothing.
    stale = f"procced[{second}] = true; profile.defensives.showProcs = false"
    assert run("healthBased", stale) == f"{second}*", "a retired showProcs false still held a proc back"
    assert run("healthBased", stale + f"; scannerProcs = {{{second}}}") == f"{second}*"
    assert run("always", stale) == lead, "a retired showProcs false changed the lead"
    assert run("healthBased", pinned + f"; scannerProcs = {{{second}}}") == "",         "Proc Priority off: a bar proc was shown at full health"
    assert f"{second}*" in run("healthBased", pinned, low=True).split(","),         "Proc Priority off: low health shows the held proc, still glowing"
    # An aura-linked float is not a proc: it leads while the proc is held back.
    assert run("healthBased", "floatUp = true") == "17*"
    assert run("healthBased", pinned + "; floatUp = true") == "17*", "a held proc must not take the float's place"

    # A free heal with nothing to heal reorders nothing, from the list or from the bars.
    idle = f"procced[{second}] = true; healing[{second}] = true; healUnneeded = true"
    assert run("always", idle) == f"{first},{second}*", "a free heal with nothing to heal was hoisted"
    assert run("always", idle + f"; scannerProcs = {{{second}}}") == f"{first},{second}*"
    assert run("healthBased", idle + f"; scannerProcs = {{{second}}}") == ""
    assert run("always", idle + "; healUnneeded = false") == lead, "someone to heal: it leads again"
    assert run("always", idle + f"; healUnneeded = false; scannerProcs = {{{second}}}") == lead
    assert run("always", idle + f"; healing[{second}] = nil; scannerProcs = {{{second}}}") == lead, \
        "the gate is for heals only"

    # The cut comes after the tier choice: a pinned proc ahead in the list cannot crowd a leader out.
    crowded = (f"procced[{first}] = true; procced[{second}] = true; profile.defensives.maxIcons = 1;"
               f"profile.defensives.spellSettings = {{[{first}] = {{procPriority = false}}}}")
    assert run("healthBased", crowded) == f"{second}*"
    print("Defensive lead pass: Proc Priority, free heals, floats and the cut passed")


def test_health_dispatch():
    """Per-surface exclusions and the throttled-call retry, on the real OnHealthChanged."""
    source = (ROOT / "DefensiveEngine.lua").read_text(encoding="utf-8")
    start = source.index("local function FillExclusions(")
    end = source.index("\n--------------------------------------------------------------------------------",
                       source.index("function DefensiveEngine.OnHealthChanged("))
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        math_min = math.min
        now, marks = 10, 0
        GetTime = function() return now end
        UnitAffectingCombat = function() return true end
        BlizzardAPI = { HiddenInContent = function() return false end }
        HEALTH_UPDATE_THROTTLE, lastHealthUpdate = 0.1, 0
        profile = {
            displayMode = "both", maxIcons = 4,
            defensives = { enabled = true },
            nameplateOverlay = { showDefensives = true },
        }
        addon = {
            GetProfile = function() return profile end,
            MarkDefensiveDirty = function() marks = marks + 1 end,
        }
        UINameplateOverlay = {}
        SpellQueue = { GetCurrentSpellQueue = function() return {11, 12, 13, 14, 15, 16, 17, 18} end }
        dpsQueueExclusions, overlayExclusions = {}, {}
        function ResolveHealthState() return false end
        function IsPetCombatPrioritySpec() return false end
        function PetNeedsRez() return false end
        function HideDefensiveIconFrames() end
        function ResizeHealthBars() end
        function ApplyMainPanelQueue() end
        function DefensiveRowIsUp() return true end
        function ApplyOverlayQueue() end
        DefensiveEngine = {}
        DefensiveEngine.GetDefensiveSpellQueue = function(_, _, _, exclusions, overrides)
            local ids = {}
            for id in pairs(exclusions) do ids[#ids + 1] = id end
            table.sort(ids)
            if overrides then overlaySet = table.concat(ids, ",") else mainSet = table.concat(ids, ",") end
            return {}, {}
        end
        function Run(event)
            mainSet, overlaySet = nil, nil
            return DefensiveEngine.OnHealthChanged(addon, event, "player")
        end
    """)
    lua.execute(source[start:end])
    run = lua.globals().Run
    for setup_lua, main, overlay, why in (
        ("", "11,12,13,14", "11,12,13", "defaults: main shows four, the overlay three"),
        ("profile.nameplateOverlay.maxIcons = 6", "11,12,13,14", "11,12,13,14,15,16", "a wider overlay"),
        ("profile.nameplateOverlay.maxIcons = 9", "11,12,13,14", "11,12,13,14,15,16,17", "the overlay draws seven at most"),
        ("profile.nameplateOverlay.maxIcons = 2; profile.maxIcons = 5", "11,12,13,14,15", "11,12", "a narrower overlay"),
        ("profile.displayMode = 'overlay'; profile.nameplateOverlay.maxIcons = nil", "", "11,12,13",
         "overlay only: nothing is on the main panel"),
        ("profile.displayMode = 'queue'", "11,12,13,14,15", None, "no overlay: its cluster is not built"),
    ):
        lua.execute(setup_lua + "; now = now + 1")
        assert run(None) is None, why
        assert lua.globals().mainSet == main, (why, "main", lua.globals().mainSet)
        assert lua.globals().overlaySet == overlay, (why, "overlay", lua.globals().overlaySet)
    assert lua.globals().marks == 0, "a rebuild that ran asks for nothing"

    # A call inside the throttle window is not lost: the loop is asked to retry it.
    lua.execute("now = now + 1")
    assert run("UNIT_HEALTH") is None
    assert run("UNIT_HEALTH") is False and lua.globals().marks == 1, "a throttled event left no retry"
    assert lua.globals().mainSet is None, "the throttled call must not rebuild"
    assert run(None) is False and lua.globals().marks == 2
    lua.execute("now = now + 0.1")
    assert run("UNIT_HEALTH") is None and lua.globals().marks == 2
    # Bars only (no defensive icons on either surface): nothing to rebuild, so nothing to retry.
    lua.execute("profile.defensives = { showHealthBar = true }; profile.nameplateOverlay.showDefensives = false")
    assert run("UNIT_HEALTH") is False and lua.globals().marks == 2, "a bars-only throttled event asked for a retry"
    lua.execute("now = now + 1")
    assert run("UNIT_HEALTH") is None and lua.globals().mainSet is None and lua.globals().marks == 2
    lua.execute("profile.defensives = { enabled = true }; profile.nameplateOverlay.showDefensives = true")
    lua.execute("addon.MarkDefensiveDirty = nil")
    assert run("UNIT_HEALTH") is False, "an addon object without the hook still gets the verdict"
    print("Defensive dispatch: per-surface exclusions and the throttled retry passed")


def test_party_family():
    """A party member holding the sibling member of the family is buffed."""
    lua, _ = new_runtime()
    lua.execute("""
        SpellDB.GetActiveEatingAura = function() return nil, true end
        SpellDB.RECUPERATE = nil
        local P = LibStub("JustAC-PrecombatEngine")
        playerClass, inGroup, visible = "PRIEST", true, true
        known = { [1243] = true, [21562] = true }
        function Offer(mine, theirs)
            auraByID, unitAuraByID = {}, {}
            auraByID[mine] = { duration = 3600, expirationTime = now + 3000 }
            if theirs then unitAuraByID[theirs] = { duration = 3600, expirationTime = now + 3000 } end
            P.ClearCache()
            return P.GetMissingClassBuffs(false, 90, false)
        end
    """)
    offer = lua.globals().Offer
    assert seq(offer(1243, 21562)) == [], "an ally under the group version read as missing the single one"
    assert seq(offer(1243, 21564)) == [], "any rank of the group version counts"
    assert seq(offer(21562, 1243)) == [], "an ally under the single version read as missing the group one"
    assert seq(offer(21562, 10938)) == [], "any rank of the single version counts"
    assert seq(offer(1243, 1243)) == [] and seq(offer(21562, 21562)) == []
    assert seq(offer(1243, None)) == [1243], "an ally with no member of the family is still a cue"
    assert seq(offer(21562, None)) == [21562]
    assert seq(offer(1243, 14752)) == [1243], "another family's buff is not this one"
    print("Party buff check: sibling members and ranks count; a bare ally still cues")


def test_consumable_scan_reads_once():
    lua, _ = new_runtime()
    lua.execute("""
        local S = LibStub("JustAC-SpellDB")
        local P = LibStub("JustAC-PrecombatEngine")
        local sets = { a = { [501] = true }, b = { [502] = true }, c = { [503] = true } }
        S.GetPrecombatBuffCategories = function() return { "a", "b", "c" } end
        S.GetPrecombatBuffSet = function(category) return sets[category] end
        S.GetBestOwnedBuff = function(category) return { id = category, source = "item" } end
        listReads = 0
        local readList = C_UnitAuras.GetUnitAuras
        C_UnitAuras.GetUnitAuras = function(...)
            listReads = listReads + 1
            return readList(...)
        end
        function Aura(id) return { spellId = id, duration = 3600, expirationTime = now + 3000 } end
        function Missing(settings)
            local out = {}
            for _, m in ipairs(P.GetMissingBuffs(settings)) do out[#out + 1] = m.category end
            return table.concat(out, ",")
        end
        function Satisfied(category) return (P.IsCategorySatisfied(category)) end
    """)
    missing = lua.globals().Missing
    lua.execute("auraList = { Aura(501) }")
    assert missing() == "b,c" and lua.globals().listReads == 1, "three categories, one read of the list"
    lua.execute("auraList = { Aura(501), Aura(502) }")
    assert missing() == "c" and lua.globals().listReads == 2, "the next scan reads afresh"
    assert missing(lua.eval("{ a = false, b = false, c = false }")) == "" and lua.globals().listReads == 2, \
        "nothing enabled: no read at all"
    lua.execute("auraList = { Aura(secretAuraID) }")
    assert missing() == "" and lua.globals().listReads == 3, "an unreadable aura offers nothing, in any category"
    lua.execute("denyList = true")
    assert missing() == "" and lua.globals().listReads == 4, "a denied list is asked once and offers nothing"
    lua.execute("denyList = false; auraList = { Aura(503) }")
    assert missing() == "a,b"
    reads = lua.globals().listReads
    assert lua.globals().Satisfied("c") is True and lua.globals().Satisfied("a") is False
    assert lua.globals().listReads == reads + 2, "a single category check still reads live"
    print("Consumable scan: one aura-list read per scan, fresh per scan, unknown stays unknown")


def test_tracked_preparation_memo():
    lua, spell_db = new_runtime()
    seal = 20154
    group = spell_db.PREPARATION_BUFF_MEMBERS[seal]
    assert group is not None and not group.form, "fixture: the Forever seal family"
    members = len(seq(group.group))
    lua.execute("""
        trackedReads, trackedUp, combat = 0, {}, true
        function InCombatLockdown() return combat end
        LibStub:NewLibrary("JustAC-MaintenanceTracker").IsTrackedAuraActive = function(id)
            trackedReads = trackedReads + 1
            return trackedUp[id] == true
        end
        P = LibStub("JustAC-PrecombatEngine")
        P.ClearCache()
    """)
    active = lua.globals().P.IsPreparationFamilyActive
    assert active(seal) is False and lua.globals().trackedReads == members
    assert active(seal) is False and active(seal) is False
    assert lua.globals().trackedReads == members, "the same GetTime() asked the viewers again"
    lua.execute(f"trackedUp[{seal}] = true; now = now + 0.01")
    assert active(seal) is True, "a later frame reads live"
    reads = lua.globals().trackedReads
    assert active(seal) is True and lua.globals().trackedReads == reads
    lua.execute("trackedUp = {}; P.ClearCache()")
    assert active(seal) is False, "ClearCache drops the answer inside the same frame"
    assert lua.globals().trackedReads == reads + members
    print("Tracked preparation read: once per GetTime(), live next frame, dropped by ClearCache")


def main():
    test_lead_pass()
    test_health_dispatch()
    test_party_family()
    test_consumable_scan_reads_once()
    test_tracked_preparation_memo()
    return 0


if __name__ == "__main__":
    sys.exit(main())
