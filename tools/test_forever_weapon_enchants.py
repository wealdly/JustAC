# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Weapon imbues through the real shared API, precombat checklist and redundancy filter.
from pathlib import Path

from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
setmetatable(B, { __index = function() return function() return nil end end })
forever, combat, grouped, now = true, false, false, 100
secret = {}
B.IsForever = function() return forever end
B.IsSecretValue = function(v) return v == secret end
B.AreAurasSecret = function() return combat end
B.GetRotationSpells = function() return {} end
B.IsSpellUsable = function() return true end
B.IsSpellReady = function() return true end
B.IsUnitHealthBelow = function() return false end
B.IsPassiveSpell = function() return false end
B.GetCachedSpellInfo = function() return { name = "Rockbiter Weapon" } end
function issecretvalue(v) return B.IsSecretValue(v) end
errors = {}
function geterrorhandler() return function(e) errors[#errors + 1] = e end end
local S = LibStub:NewLibrary("JustAC-SpellDB")
S.IsForever = function() return forever end
S.WEAPON_IMBUE_SPELLS = { 8017 }
S.WEAPON_ENCHANT_SPELLS = { [8017] = true, [8018] = true }
S.CLASS_MAINTAINED_BUFFS = {}
S.NEXT_SWING_SPELLS = { [2973] = true }
S.MAINTAINED_BUFF_MEMBERS = {}
S.PREPARATION_BUFF_MEMBERS = {}
S.StaticLookup = function(t, id) return t[id] end
melee = nil
S.IsTargetWithin = function() return melee end
S.IsForeverRangedFiller = function() return false end
local RI = LibStub:NewLibrary("JustAC-RotationImport")
RI.RankBase = function(id) if id == 8018 then return 8017 end return id end
function GetTime() return now end
function InCombatLockdown() return combat end
function UnitAffectingCombat() return combat end
function IsInGroup() return grouped end
function UnitClass() return "Shaman", "SHAMAN" end
function UnitExists() return true end
function UnitHealth() return 100 end
function UnitHealthMax() return 100 end
function IsPlayerSpell(id) return id == 8017 or id == 8018 end
function UnitIsDeadOrGhost() return false end
function IsMounted() return false end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function CreateFrame()
    return { RegisterEvent = function() end, RegisterUnitEvent = function() end, SetScript = function() end }
end
Enum = { ItemEnchantType = { Permanent = 1, Temporary = 2, Imbue = 3 } }
enchants, legacyHas, legacyTime, failRead = {}, false, 0, false
C_Item = {
    GetWeaponEnchantInfo = function(slot)
        if failRead then error("enchant read refused") end
        return enchants[slot] or {}
    end,
}
function GetWeaponEnchantInfo() return legacyHas, legacyTime, 0, 0, false, 0 end
spellRange, spellReads = true, 0
C_Spell = { IsSpellInRange = function(id, unit)
    assert(unit == "target" or unit == "party1")
    spellReads = spellReads + 1
    lastRangeSpell = id
    if spellRanges then return spellRanges[id] end
    if spellRange == "error" then error("spell range denied") end
    return spellRange
end }
C_ActionBar = { IsActionInRange = function() return true end }
LibStub:NewLibrary("JustAC-ActionBarScanner").GetDirectSlotForSpell = function() return 1 end
C_UnitAuras = { GetPlayerAuraBySpellID = function() end }
"""


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    for path in ("BlizzardAPI/StateHelpers.lua", "PrecombatEngine.lua", "RedundancyFilter.lua"):
        lua.execute((ROOT / path).read_text(encoding="utf-8"))
    api = lua.eval('LibStub("JustAC-BlizzardAPI")')
    engine = lua.eval('LibStub("JustAC-PrecombatEngine")')
    redundant = lua.eval(
        'function() return LibStub("JustAC-RedundancyFilter").IsSpellRedundant(8017, {}) end'
    )

    def offers():
        engine.ClearCache()
        return list(engine.GetMissingClassBuffs(False, None, False).values())

    assert offers() == [8017], "bare main hand offers Rockbiter"
    engine.NoteClassBuffApplied(8018)
    assert offers() == [], "higher-rank application immediately suppresses the offer"
    lua.execute("now = now + 3")
    assert offers() == [8017], "unsuccessful application returns after the grace period"
    lua.execute("""
        enchants[0] = {
            { hasEnchant = false, enchantType = 2, timeLeft = 0 },
            { hasEnchant = true, enchantType = 3, timeLeft = 3600000 },
        }
    """)
    assert offers() == [], "Imbue entry suppresses Rockbiter even when legacy reports none"
    assert redundant()[0] is True, "active Rockbiter is redundant in the offensive queue"
    assert api.GetWeaponEnhancementInfo(0, False)[0] is False, "imbue is not a weapon oil"
    lua.execute("enchants[0][2].timeLeft = 30001")
    assert offers() == [], "solo: holds above the likely solo fight"
    lua.execute("enchants[0][2].timeLeft = 30000")
    assert offers() == [8017], "solo refresh at the likely solo fight length"
    assert redundant() is False, "redundancy agrees at the exact refresh threshold"
    lua.execute("grouped = true; now = now + 1; enchants[0][2].timeLeft = 60000")
    assert offers() == [8017], "group refresh at the likely group fight length"
    lua.execute("enchants[0][2].timeLeft = 60001")
    assert offers() == [], "group buff holds above the likely group fight"
    lua.execute("enchants[0][2].timeLeft = secret")
    assert offers() == [], "unreadable duration does not nag"
    assert redundant()[0] is True, "unreadable duration is never used in arithmetic"
    lua.execute("""
        enchants[0] = {
            { hasEnchant = true, enchantType = 1, timeLeft = 3600000 },
            { hasEnchant = true, enchantType = 2, timeLeft = 3600000 },
        }
    """)
    assert offers() == [8017], "oil and permanent enchants do not stand in for an imbue"
    assert api.GetWeaponEnhancementInfo(0, False) == (True, 3600000)
    lua.execute("enchants[1] = { { hasEnchant = true, enchantType = 3, timeLeft = 600000 } }")
    assert api.GetWeaponEnhancementInfo(1, True) == (True, 600000), "off-hand is independent"
    lua.execute("failRead = true")
    assert offers() == [], "failed read does not produce a false missing-buff cue"
    assert len(lua.globals().errors) == 1, "read failure is explicitly reported"
    lua.execute("failRead = false; forever = false; legacyHas = true; legacyTime = 3600000")
    assert offers() == [], "retail still uses the legacy weapon-enchant API"
    lua.execute("legacyHas = false")
    assert offers() == [8017], "retail bare weapon still offers its known imbue"

    lua.execute("forever = true; melee = false")
    assert api.SpellInRange(6603, "target") is False, "Attack uses melee evidence, not raw true"
    assert api.SpellInRange(2973, "target") is False, "next-swing ability uses the same evidence"
    assert api.AbilityInRange(6603) is False, "raw action range cannot overturn confirmed melee range"
    assert api.AbilityInRange(2973) is False, "next-swing action range cannot overturn melee range"
    for client in (True, False):
        lua.globals().forever = client
        for spell, action, expected in (
            (True, False, False),
            (False, True, True),
            (None, False, False),
            (None, True, True),
            (True, None, True),
            (False, None, False),
            (None, None, None),
        ):
            lua.globals().spellRange = spell
            lua.globals().actionRange = action
            lua.execute("C_ActionBar.IsActionInRange=function() return actionRange end")
            assert api.AbilityInRange(2764) is expected, (client, spell, action)
        lua.execute("spellRange=true; C_ActionBar.IsActionInRange=function() return secret end")
        assert api.AbilityInRange(2764) is True, "secret action range falls back to spell range"
        lua.execute("spellRange=false")
        assert api.AbilityInRange(2764) is False, "secret action range preserves a spell-range rejection"
        lua.execute("spellRange=secret")
        assert api.AbilityInRange(2764) is None, "two unreadable range results remain unknown"
        lua.execute("spellRange=true")
        lua.execute("C_ActionBar.IsActionInRange=function() error('range denied') end")
        before = len(lua.globals().errors)
        assert api.AbilityInRange(2764) is True, "failed action range falls back to spell range"
        assert len(lua.globals().errors) == before + 1, "range failure is reported"
        lua.execute("""
            LibStub("JustAC-ActionBarScanner").GetDirectSlotForSpell=function() return nil end
            C_ActionBar.IsActionInRange=function() return false end
        """)
        assert api.AbilityInRange(2764) is True, "off-bar spells retain their spell range"
        lua.execute('LibStub("JustAC-ActionBarScanner").GetDirectSlotForSpell=function() return 1 end')
    lua.execute("forever=true; spellRange=true; C_ActionBar.IsActionInRange=function() return true end")
    renderer = (ROOT / "UI" / "UIRenderer.lua").read_text(encoding="utf-8")
    start = renderer.index("local function CheckSpellRange(")
    end = renderer.index("\nend", start) + len("\nend")
    lua.execute('BlizzardAPI = LibStub("JustAC-BlizzardAPI"); C_ActionBar_IsActionInRange = C_ActionBar.IsActionInRange')
    lua.execute(renderer[start:end] + "\nCheckRange = CheckSpellRange")
    assert lua.globals().CheckRange(6603, 1) is True, "Attack range tint agrees with sinking"
    lua.execute("melee = true")
    assert api.SpellInRange(6603, "target") is True, "walking into melee updates without an event"
    lua.execute("melee = nil")
    assert api.SpellInRange(6603, "target") is None, "unknown melee range stays unknown"
    lua.execute("forever = false")
    assert api.SpellInRange(6603, "target") is True, "retail spell range is unchanged"
    assert lua.globals().CheckRange(6603, 1) is False, "retail action-button range tint is unchanged"
    for client in (True, False):
        lua.globals().forever = client
        for spell, action in ((False, None), (False, True), (True, False), (None, None)):
            lua.globals().spellRange, lua.globals().actionRange = spell, action
            lua.execute("C_ActionBar.IsActionInRange=function() return actionRange end")
            verdict = api.AbilityInRange(2764)
            assert lua.globals().CheckRange(2764, 1) is (verdict is False), (
                "queue and renderer must agree", client, spell, action
            )
        lua.execute("spellRange='error'; actionRange=true")
        before = lua.globals().spellReads
        assert api.AbilityInRange(2764) is True
        assert lua.globals().spellReads == before, "authoritative slot does not poll spell fallback"
        assert api.AbilityInRange(2764, "party1") is True
        lua.execute("actionRange=nil")
        before = len(lua.globals().errors)
        assert api.AbilityInRange(2764) is None
        assert len(lua.globals().errors) == before + 1, "denied spell range is reported"
        lua.execute("actionRange=false")
        assert lua.globals().CheckRange(-123, 1, True) is True, "items retain direct-slot range"
        assert lua.globals().CheckRange(-123, None, True) is False, "off-bar item range stays unknown"
    lua.execute("spellRange=true; C_ActionBar.IsActionInRange=function() return true end")
    interrupt = (ROOT / "UI" / "CastInterruptTracker.lua").read_text(encoding="utf-8")
    start_int = interrupt.index("local function IsReachable(")
    end_int = interrupt.index("\nend", start_int) + len("\nend")
    lua.execute('SpellDB=LibStub("JustAC-SpellDB")')
    lua.execute(interrupt[start_int:end_int] + "\nReachable=IsReachable")
    lua.execute("""
        spellRange=false
        assert(Reachable({}, 2764) == true, "targeted interrupt uses action-slot extension")
        C_ActionBar.IsActionInRange=function() return nil end
        assert(Reachable({}, 2764) == false, "targeted interrupt keeps spell fallback rejection")
        spellRange=nil
        assert(Reachable({}, 2764) == true, "unknown targeted interrupt range remains fail-open")
        melee=false
        assert(Reachable({spellID=123,reach="pbaoe",radius=8}) == false, "AoE keeps distance rejection")
        melee=nil
        assert(Reachable({spellID=123,reach="pbaoe",radius=8}) == nil, "unprovable AoE remains unknown")
    """)
    gap = (ROOT / "GapCloserEngine.lua").read_text(encoding="utf-8")
    start_gap = gap.index("local RAGE = 1")
    end_gap = gap.index("\nend", gap.index("local function TryGapCloserCandidate(")) + len("\nend")
    lua.execute(gap[start_gap:end_gap] + "\nTryGap=TryGapCloserCandidate")
    lua.execute("""
        BlizzardAPI.ResolveSpellID=function() return 11299 end
        BlizzardAPI.IsPassiveSpell=function() return false end
        LibStub("JustAC-ActionBarScanner").GetDirectSlotForSpell=function() return nil end
        spellRange=true
        assert(TryGap(2098) == 11299 and lastRangeSpell == 11299,
            "gap closer checks the resolved ability it will display")
        -- A closer the game says cannot be cast now (Charge in combat) is not offered; one
        -- short only of its cost, or with no answer, still is.
        local usableBefore = BlizzardAPI.IsSpellUsable
        BlizzardAPI.IsSpellUsable=function() return false, false end
        assert(TryGap(2098) == nil, "unusable for a reason other than its cost: not offered")
        BlizzardAPI.IsSpellUsable=function() return false, true end
        assert(TryGap(2098) == 11299, "short of its cost only: still offered")
        BlizzardAPI.IsSpellUsable=function() return nil, nil end
        assert(TryGap(2098) == 11299, "no answer: still offered")
        -- Refused in this stance, and the player's bound macro swaps and then casts it: the stance
        -- press is offered, shown as the closer. Anything short of confirmed: no offer.
        local kept = { LibStub=LibStub, GetTime=GetTime, UnitAffectingCombat=UnitAffectingCombat,
            UnitPowerType=UnitPowerType, SpellQueue=SpellQueue, UnitLevel=UnitLevel,
            IsForever=BlizzardAPI.IsForever, IsUnitPowerBelow=BlizzardAPI.IsUnitPowerBelow }
        local clock, fighting, power, cost, rageBelow, macro, stance, asked = 100, false, 1, nil, true, true, 2, 0
        GetTime=function() clock = clock + 1; return clock end
        UnitAffectingCombat=function() return fighting end
        UnitPowerType=function() return power end
        SpellQueue={ _ContinuousCost=function() return cost end }
        local forever, level, hidden = true, 20, nil
        SpellQueue.IsSpellBlacklisted=function(id) return id == hidden end
        BlizzardAPI.IsForever=function() return forever end
        BlizzardAPI.IsUnitPowerBelow=function(unit, pct, kind)
            assert(unit == "player" and pct == (level >= 14 and 11 or 1) and kind == 1, "the rage a swap keeps")
            return rageBelow end
        UnitLevel=function() return level end
        BlizzardAPI.GetNumShapeshiftForms=function() return 2 end
        BlizzardAPI.GetShapeshiftFormInfo=function(i) return 1, i == stance, true, i == 1 and 2457 or 71 end
        local libs = { ["JustAC-FormCache"]={ GetActiveForm=function() return stance end },
            ["JustAC-ActionBarScanner"]={ GetShiftMacroHotkey=function(id, form, index, exact)
                asked = asked + 1
                assert(id == 11299 and index ~= stance, "asked for the closer, never for the stance we are in")
                assert(exact == true, "only a macro whose every condition is read")
                if macro and form == 2457 and index == 1 then return "F1", false end
            end } }
        LibStub=setmetatable({}, { __call=function(_, name, silent) return libs[name] or kept.LibStub(name, silent) end })
        BlizzardAPI.IsSpellUsable=function() return false, false end
        local function offer(added)
            local press, base, closer, key = TryGap(2098, added)
            return tostring(press) .. " " .. tostring(base) .. " " .. tostring(closer) .. " " .. tostring(key)
        end
        local OFFER, NONE = "2457 2098 11299 F1", "nil nil nil nil"
        assert(offer() == OFFER, offer())
        assert(offer({ [2457]=true }) == NONE, "the stance is already in the queue")
        macro=false; assert(offer() == NONE, "no bound macro reaches it: nothing changes"); macro=true
        level=13; assert(offer() == OFFER, "below 14 a swap keeps none: asked for an empty bar"); level=20
        hidden=2457; assert(offer() == NONE, "the player hid that stance")
        hidden=11299; assert(offer() == NONE, "or the closer"); hidden=nil
        fighting=true; assert(offer() == NONE, "before combat only"); fighting=false
        rageBelow=false; assert(offer() == NONE, "the swap would lose rage")
        rageBelow=nil; assert(offer() == NONE, "rage unknown"); rageBelow=true
        cost=1; assert(offer() == NONE, "a closer that costs power"); cost=nil
        power=0; assert(offer() == NONE, "no rage bar: a druid's form is not a stance swap"); power=1
        spellRange=nil; assert(offer() == NONE, "range unknown"); spellRange=true
        forever=false; assert(offer() == NONE, "Retail is unchanged"); forever=true
        clock, asked = 500, 0
        GetTime=function() return clock end
        offer(); local walked = asked; offer()
        assert(walked > 0 and asked == walked, "the bars are not walked again every build")
        stance=1; macro=false; assert(offer() == NONE and asked > walked, "another stance: asked again")
        BlizzardAPI.IsSpellUsable=function() return true, false end
        assert(offer() == "11299 2098 nil nil", "castable now: the closer itself")
        LibStub, GetTime, UnitAffectingCombat, UnitPowerType, SpellQueue =
            kept.LibStub, kept.GetTime, kept.UnitAffectingCombat, kept.UnitPowerType, kept.SpellQueue
        UnitLevel = kept.UnitLevel
        BlizzardAPI.IsForever, BlizzardAPI.IsUnitPowerBelow = kept.IsForever, kept.IsUnitPowerBelow
        BlizzardAPI.IsSpellUsable=usableBefore
        LibStub("JustAC-ActionBarScanner").GetDirectSlotForSpell=function() return 1 end
        C_ActionBar.IsActionInRange=function() return true end
    """)
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    # From the queue-placement helper on: target-setup and pull openers, the categorizer
    # and its local helpers come from the real source in one block.
    start = source.index("local function PlaceQueueSpell(")
    end = source.index("\n--- Largest icon count", start)
    lua.execute("""
        SpellQueue = { IsSpellBlacklisted = function() return false end,
            _NoteAuraClock = function() end, _BuffUpBeyondFight = function() return false end }
        lastCtx = {}
        proccedSpells, normalSpells, proccedRank, normalRank = {}, {}, {}, {}
        cooldownSpells, sunkSet, unavailableTier, formEntryBase, pinnedAlwaysShow = {}, {}, {}, {}, {}
        function NoteManaStarved() end
        function ClaimSpellID(id, added) added[id] = true; return id end
        function PassesRotationFilters() return true end
        function HeldByUserHold() return false end
        function HasUserHold() return false end
        function IsSpenderSpell() return false end
        function MissingMinimumResource() return false end
        function IsBarGreyedOut() return false end
        function IsRearAttackBlocked() return false end
        function IsConfirmedOutOfRange(id) return BlizzardAPI.AbilityInRange(id) == false end
        function rankOf() return 1 end
        rankState = {}
        function AppendRankedBucket(bucket, _, count, queue, size)
            for i = 1, count do size = size + 1; queue[size] = bucket[i] end
            return size
        end
        BlizzardAPI.IsSpellReady = function() return true end
        BlizzardAPI.IsSpellUsable = function() return true, false end
        BlizzardAPI.GetDisplaySpellID = function(id) return id end
        BlizzardAPI.HasGamePick = function() return not forever end
    """)
    forever = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    prepare_start = forever.index("function SpellQueue._PrepareWeaponFillers(")
    prepare_end = forever.index("\nfunction SpellQueue._AddWeaponFiller(", prepare_start)
    lua.execute(forever[prepare_start:prepare_end])
    # The categorizer refreshes the near-melee ordering hint on every build; load the
    # real function so these orderings run through it (it stands down with ordering off).
    hint_start = forever.index("function SpellQueue._UpdateNearMeleeHint(")
    hint_end = forever.index("\nfunction SpellQueue._PrepareWeaponFillers(", hint_start)
    lua.execute(forever[hint_start:hint_end])
    close_start = source.index("function SpellQueue._TooClose(")
    lua.execute(source[close_start:source.index("\nend", close_start) + len("\nend")])
    lua.execute(source[start:end] + """
        function BuildQueue(sink)
            wipe(sunkSet); wipe(unavailableTier)
            local b = {
                profile = {}, blacklist = {}, addedSpellIDs = {}, recommendedSpells = {},
                spellCount = 0, maxIcons = 4, effectiveBypassProcs = true,
                contextOrder = "off", sinkCooldowns = sink,
            }
            CategorizeAndAssembleRotation({ 6603, 403 }, b)
            return b.recommendedSpells
        end
    """)
    build = lua.globals().BuildQueue
    for in_combat in (False, True):
        lua.globals().combat = in_combat
        lua.execute("forever = true; melee = false")
        assert list(build(True).values()) == [403, 6603], "out-of-melee Attack trails Lightning Bolt"
        lua.execute("melee = true")
        assert list(build(True).values()) == [6603, 403], "walking into melee restores source order"
        lua.execute("melee = nil")
        assert list(build(True).values()) == [6603, 403], "unknown range preserves order"
        lua.execute("melee = false")
        assert list(build(False).values()) == [6603, 403], "Unavailable last off preserves order"
        lua.execute("forever = false")
        assert list(build(True).values()) == [6603, 403], "retail Attack ordering is unchanged"
    db_source = (ROOT / "SpellDB.lua").read_text(encoding="utf-8")
    db_start = db_source.index("local knownRangeProbes =")
    db_end = db_source.index("\n--------------------------------------------------------------------------------\n-- API Functions", db_start)
    lua.execute("""
        forever=true; spellRanges={[3044]=false,[403]=true}
        RANGE_REFERENCES={[3044]=35}
        C_Spell_IsSpellInRange=C_Spell.IsSpellInRange
        function IsSpellKnown() return true end
        function IsSpellInBook(id, isPet) return IsSpellKnown(id, isPet) end
        function GetBlizzardAPI() return BlizzardAPI end
        LibStub("JustAC-RotationImport").RankChain=function() end
        BlizzardAPI.GetCachedSpellInfo=function(id)
            if id==3044 then return {minRange=8,maxRange=35} end
            return {minRange=0,maxRange=5}
        end
        BlizzardAPI.IsTargetInSwingRange=function() return nil end
    """)
    lua.execute(db_source[db_start:db_end])
    assert api.AbilityInRange(6603) is None, "minimum-range failure cannot reject actual melee"
    assert list(build(True).values()) == [6603, 403], "unknown melee must not sink Attack"
    assert lua.globals().CheckRange(6603) is False, "UI shares the queue's unknown verdict"
    lua.execute("RANGE_REFERENCES[2974]=5; spellRanges[2974]=true; SpellDB.InvalidateRangeCache(true)")
    assert api.AbilityInRange(2973) is True, "confirmed Wing Clip reach authorizes next-swing melee"
    assert lua.globals().CheckRange(2973) is False, "UI accepts the same confirmed melee evidence"
    print("weapon enchant and melee-range regressions: passed")


if __name__ == "__main__":
    main()
