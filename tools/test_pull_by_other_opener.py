# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Pull by another (Forever): combat began because the pet or a group member engaged, so the
# pre-pull opener still holds while the target attacks someone else, nothing hits the player and
# the player has cast nothing harmful since the last fight ended.
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
FOREVER = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
CORE = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
QUEUE = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8").replace("\r\n", "\n")


def load(in_combat=False):
    lua = LuaRuntime(unpack_returned_tuples=True)
    start = FOREVER.index("-- Pull by another:")
    body = FOREVER[start:FOREVER.index("-- End of pull by another.", start)]
    lua.globals().startCombat = in_combat
    lua.execute("""
        function InCombatLockdown() return startCombat end
        forever, onMe, exists, hit, harmful = true, false, true, false, {}
        function UnitExists(unit) assert(unit == "targettarget"); return exists end
        SpellQueue = {_BeingHit = function() return hit end, _NoteRangedPull = function() end}
        BlizzardAPI = {
            IsForever = function() return forever end,
            IsSecretValue = function() return false end,
            SafeUnitIsUnit = function(a, b)
                assert(a == "targettarget" and b == "player")
                return onMe
            end,
        }
        C_Spell = {IsSpellHarmful = function(id) return harmful[id] == true end}
    """ + body)
    return lua


def pull(lua):
    return lua.eval("SpellQueue._IsPullByOther(10)")


def test_pull_by_other():
    lua = load()
    assert pull(lua) is True
    # A buff or Life Tap between pulls is not an attack.
    lua.execute("SpellQueue.NotePlayerCast(1454)")
    assert pull(lua) is True
    # On the player, unreadable, no one targeted, being hit, or Retail: no.
    reset = "onMe, exists, hit, forever = false, true, false, true; "
    for setup in ("onMe = true", "onMe = nil", "exists = false", "hit = true", "hit = nil", "forever = false"):
        lua.execute(reset + setup)
        assert pull(lua) is False, setup
    lua.execute(reset)
    # The first attack ends it for the rest of the fight; the fight's end resets it.
    lua.execute("harmful[172] = true; SpellQueue.NotePlayerCast(172)")
    assert pull(lua) is False
    lua.execute("SpellQueue.NotePlayerCast(1454)")
    assert pull(lua) is False
    lua.execute("SpellQueue.NoteFightEnded()")
    assert pull(lua) is True
    # Out of combat a harmful cast counts when it lands, not when it starts: one cancelled
    # before the pet engaged is no attack.
    lua.execute("SpellQueue.NoteFightEnded(); SpellQueue.NotePlayerCast(172, true)")
    assert pull(lua) is True
    # In combat any cast is the player joining in: a ground or self-centred area spell may not
    # read as harmful, and the started cast counts at once.
    lua.execute("startCombat = true; SpellQueue.NotePlayerCast(10, true)")
    assert pull(lua) is False
    lua.execute("startCombat = false; SpellQueue.NoteFightEnded()")
    # A harmful verdict that cannot be read counts as an attack.
    lua.execute("C_Spell.IsSpellHarmful = function() error('no') end; SpellQueue.NotePlayerCast(5)")
    assert pull(lua) is False


def test_ally_fight_begun():
    """Someone else is already fighting an ordinary target of the group's: cast time is fight time."""
    lua = load()
    lua.execute("""
        fighting = true
        function UnitAffectingCombat(unit) assert(unit == "target"); return fighting end
        b = {inCombat = false, pullByOther = false, now = 10}
        SpellQueue._shortGroupTarget = true
    """)
    begun = lambda: lua.eval("SpellQueue._AllyFightBegun(b)")
    assert begun() is True, "the ally pulled before our combat began"
    for setup in ("fighting = false", "fighting = nil", "onMe = true", "onMe = nil", "exists = false", "hit = true",
                  "SpellQueue._shortGroupTarget = false", "SpellQueue._shortGroupTarget = nil",
                  "UnitAffectingCombat = function() error('no') end"):
        lua.execute("savedUAC = UnitAffectingCombat; " + setup)
        assert begun() is False, setup
        lua.execute("UnitAffectingCombat = savedUAC; fighting, onMe, exists, hit = true, false, true, false; "
                    "SpellQueue._shortGroupTarget = true")
    lua.execute("BlizzardAPI.IsSecretValue = function(v) return v == true end")
    assert begun() is False, "a secret read is no evidence"
    lua.execute("BlizzardAPI.IsSecretValue = function() return false end")
    # In combat the build's own answer stands; alone (a pet's pull) nothing changes.
    lua.execute("b.inCombat, b.pullByOther = true, true")
    assert begun() is True
    lua.execute("SpellQueue._shortGroupTarget = false")
    assert begun() is False, "a pet's pull fought alone keeps the biggest cast"
    lua.execute("SpellQueue._shortGroupTarget, b.pullByOther = true, false")
    assert begun() is False


def test_opener_order():
    """Before our own pull the biggest whole damage opens; in an ally's fight the best for its cast time."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    start = QUEUE.index("local ALLY_FIGHT_SECONDS")
    lua.execute("""
        SpellQueue = {_AllyFightBegun = function() return begun end}
        normalSpells, normalRank, UNHASTED_GCD_SECONDS = {133, 30451}, {5, 4}, 1.5
        whole = {[133] = 507, [30451] = 236}
        within = {[133] = 490, [30451] = 236}
        casts = {[133] = 3.5, [30451] = 1.5}
        BlizzardAPI = {
            GetDirectSpellHit = function(id, _, all) assert(all); return whole[id] end,
            GetSpellDamageWithin = function(id, s) assert(s == 5); return within[id] end,
            GetCastSeconds = function(id) return casts[id] end,
        }
        """ + QUEUE[start:QUEUE.index("-- Only one cast opens the pull.", start)] + """
        function Best()
            normalRank[1], normalRank[2] = 5, 4
            pullSlots[1], pullSlots[2] = 1, 2
            local k = SpellQueue._OrderPullsByHit({}, 2)
            return k and normalSpells[k]
        end
    """)
    assert lua.eval("Best()") == 133
    lua.execute("begun = true")
    assert lua.eval("Best()") == 30451
    lua.execute("casts[30451] = 0.5")
    assert lua.eval("Best()") == 30451 and lua.eval("normalRank[2] - 4") < lua.eval("normalRank[1] - 5")
    lua.execute("casts[30451] = 1.5; within[30451] = 200")
    assert lua.eval("Best()") == 133, "a short cast that hits for too little does not open"
    lua.execute("casts[30451], within[30451] = 0.5, 200")
    assert lua.eval("Best()") == 133, "a cast shorter than the global cooldown still takes one"
    for unknown in ("casts[133] = nil", "within[30451] = nil"):
        lua.execute(unknown)
        assert lua.eval("Best()") is None, "an unpriced spell keeps the list's order"


def test_reload_in_combat_is_unknown():
    assert load(in_combat=True).eval("SpellQueue._IsPullByOther(10)") is False


def test_wiring():
    assert "SpellQueue.NoteFightEnded()" in CORE[CORE.index('elseif event == "PLAYER_REGEN_ENABLED" then'):][:3000]
    for handler in ("function JustAC:OnSpellcastSucceeded(", "function JustAC:OnPlayerCastChanged(",
                    "function JustAC:OnPlayerChannelChanged("):
        start = CORE.index(handler)
        assert "SpellQueue.NotePlayerCast(spellID" in CORE[start:CORE.index("\nend", start)], handler
    assert "b.pullByOther" in QUEUE and "b.pullByOther == true" in QUEUE[QUEUE.index("function SpellQueue._IsForeverOpener("):][:400]


def main():
    for test in (test_pull_by_other, test_ally_fight_begun, test_opener_order, test_reload_in_combat_is_unknown, test_wiring):
        test()
    print("pull by another: the opener holds while the target attacks someone else, ends at the first attack or hit")


if __name__ == "__main__":
    main()
