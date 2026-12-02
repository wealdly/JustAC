# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""On the Move: while the player keeps moving in combat, pressable attacks castable on the move go
ahead of what needs standing still. A sidestep does not flip the queue; custom lists follow it too,
Order Exact and Retail's slot 1 keep their place. Loads the real SpellQueueMovement.lua.

Run: python tools/test_on_the_move.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
FROSTBOLT, FIRE_BLAST, ICE_LANCE, SHOOT, ARCANE_MISSILES = 116, 2136, 30455, 5019, 5143


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        secret, moving, hasPick, rangedSpec = {}, false, false, true
        castable = { [116] = false, [2136] = true, [30455] = true, [5019] = false, [5143] = false }
        unpressable = {}
        local libs = {}
        LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
            { __call = function(_, n) return libs[n] end })
        SQ = LibStub:NewLibrary("JustAC-SpellQueue")
        SQ._sunkSet, SQ._lastCtx = {}, {}
        SQ._PressableNow = function(id) return not unpressable[id] end
        local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
        B.IsSecretValue = function(v) return rawequal(v, secret) end
        B.HasGamePick = function() return hasPick end
        B.GetCachedSpellInfo = function() return {} end
        local DB = LibStub:NewLibrary("JustAC-SpellDB")
        DB.IsMoveCastableNow = function(id) return castable[id] end
        DB.MoveCuesByDefault = function() return rangedSpec end
        function IsPlayerMoving() return moving end
        function Build(now, spells, fields)
            local b = { inCombat = true, now = now, profile = {}, contextOrder = "simc",
                        recommendedSpells = {}, spellCount = #spells }
            for i, id in ipairs(spells) do b.recommendedSpells[i] = id end
            for k, v in pairs(fields or {}) do b[k] = v end
            SQ._StageOnTheMove(b)
            return b.recommendedSpells
        end
    """)
    lua.execute((ROOT / "SpellQueueMovement.lua").read_text(encoding="utf-8"))
    g = lua.globals()
    base = [FROSTBOLT, ARCANE_MISSILES, FIRE_BLAST, ICE_LANCE]

    def build(now, spells=None, fields=None):
        table = lua.table_from(spells or base)
        extra = lua.table_from(fields) if fields else None
        return list(g.Build(now, table, extra).values())

    assert build(0) == base, "standing: the list's order"
    g.moving = True
    assert build(1) == base, "the first moment of movement changes nothing"
    assert build(1.2) == base, "a sidestep under the delay changes nothing"
    moved = [FIRE_BLAST, ICE_LANCE, FROSTBOLT, ARCANE_MISSILES]
    assert build(1.3) == moved, "moving on: instants first, each group in order"
    g.moving = False
    assert build(1.5) == moved, "a brief stop keeps the instants up"
    g.moving = True
    assert build(1.6) == moved, "weaving short moves stays on instants"
    g.moving = False
    assert build(2.0) == moved, "stopped, inside the return delay"
    assert build(2.41) == base, "stood still long enough: the list's order returns"

    g.moving = True
    build(10)
    assert build(11) == moved, "moving again"
    lua.execute("unpressable[2136] = true")
    assert build(11.1) == [ICE_LANCE, FROSTBOLT, ARCANE_MISSILES, FIRE_BLAST], "only what can be pressed now"
    lua.execute("unpressable = {}; SQ._sunkSet[2136] = true")
    assert build(11.2) == [ICE_LANCE, FROSTBOLT, ARCANE_MISSILES, FIRE_BLAST], "a sunk entry stays behind"
    lua.execute("SQ._sunkSet[2136] = nil")
    assert build(11.3, [FROSTBOLT, SHOOT]) == [FROSTBOLT, SHOOT], "nothing castable: the queue is unchanged"
    assert build(11.4, [FIRE_BLAST, FROSTBOLT]) == [FIRE_BLAST, FROSTBOLT], "already first"

    g.hasPick = True
    assert build(11.5) == [FROSTBOLT, FIRE_BLAST, ICE_LANCE, ARCANE_MISSILES], "slot 1 stays the game's pick"
    assert build(11.6, None, {"leadMode": "mylist"}) == moved, "unless the player's list leads"
    g.hasPick = False

    lua.execute("SQ._rotationIsCustom = true")
    assert build(12) == moved, "a custom list too: a cast that needs standing still cannot land"
    assert build(12.1, None, {"contextOrder": "off"}) == base, "Order Exact keeps a custom list literal"
    lua.execute("SQ._rotationIsCustom = nil")
    build(20)
    assert build(21) == moved
    assert build(21.1, None, {"contextOrder": "off"}) == base, "reordering turned off"
    build(30)
    assert build(31) == moved
    assert build(31.1, None, {"inCombat": False}) == base, "out of combat nothing changes"

    enabled = lua.eval("SQ.OnTheMoveEnabled")
    assert enabled(lua.table_from({})) is True, "ranged and healers default on"
    g.rangedSpec = False
    assert enabled(lua.table_from({})) is False, "melee defaults off"
    assert enabled(lua.table_from({"promoteOnTheMove": True})) is True, "the player's choice wins"
    g.rangedSpec = True
    assert enabled(lua.table_from({"promoteOnTheMove": False})) is False, "either way"
    assert build(40, None, {"profile": lua.table_from({"promoteOnTheMove": False})}) == base, "turned off"

    lua.execute("moving = secret")
    build(50)
    assert build(51) == base, "an unreadable movement read counts as standing"
    # The default itself, from the real SpellDB.lua: every class on Forever, ranged and healers on Retail.
    db = (ROOT / "SpellDB.lua").read_text(encoding="utf-8")
    at = db.index("local RANGED_DPS_SPECS = {")
    end = db.index("\nend\n", db.index("function SpellDB.MoveCuesByDefault()")) + len("\nend\n")
    lua.execute("""
        SpellDB = { IsForever = function() return forever end }
        C_SpecializationInfo = { GetSpecialization = function() return index end,
            GetSpecializationInfo = function(i) return specs[i][1], nil, nil, nil, specs[i][2] end }
        specs = { { 62, "DAMAGER" }, { 71, "DAMAGER" }, { 105, "HEALER" } }
    """ + db[at:end])
    for forever, index, expected in ((False, 1, True), (False, 2, False), (False, 3, True), (True, 2, True)):
        g.forever, g.index = forever, index
        assert g.SpellDB.MoveCuesByDefault() is expected, (forever, index)

    # The marker: on Forever ranged abilities and spells carry it, on Retail every castable ability.
    ui = (ROOT / "UI" / "UIRenderer.lua").read_text(encoding="utf-8")
    at = ui.index("local function IsMoveCastableNow(")
    forever_queue = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    reach = forever_queue.index("function SpellQueue._IsMeleeReach(")
    lua.execute("""
        SpellDB.IsMoveCastableNow = function(id) return id ~= 133 end
        local ranges = { [8921] = 30, [5176] = 30, [133] = 35, [1752] = 5, [78] = 5, [1449] = 0, [14260] = 0 }
        SpellQueue = {}
        SpellDB.IsCloseSpell = function(id) return id == 1449 end
        BlizzardAPI = { IsSecretValue = function() return false end,
            GetCachedSpellInfo = function(id) return { maxRange = ranges[id] } end }
    """ + forever_queue[reach:forever_queue.index("\nend\n", reach) + 5]
        + ui[at:ui.index("\nend\n", at) + 5] + "\nmarked = IsMoveCastableNow")
    g.forever = True
    assert [g.marked(i) for i in (8921, 133, 1752, 14260, 1449)] == [True, False, False, False, True], \
        "Forever: Moonfire and Arcane Explosion, not Sinister Strike or Raptor Strike (range 0 live)"
    g.forever = False
    assert [g.marked(i) for i in (8921, 133, 1752, 14260, 1449)] == [True, False, True, True, True], "Retail: unchanged"

    data = (ROOT / "Data" / "Forever" / "Defaults.lua").read_text(encoding="utf-8")
    close = data[data.index("local CLOSE_SPELLS = {"):]
    close = close[:close.index("}")]
    assert all(f"[{i}] =" in close for i in (1449, 122, 120, 26573)), "Arcane Explosion, Frost Nova, Cone of Cold, Consecration"
    assert not any(f"[{i}] =" in close for i in (2973, 17364, 1680, 6343, 6673, 2457, 78)), \
        "Raptor Strike, Stormstrike, Whirlwind, Thunder Clap, Battle Shout, a stance, Heroic Strike"

    print("On the Move: instants lead while moving, debounced; custom lists included; the game's pick and exact order keep their place")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
