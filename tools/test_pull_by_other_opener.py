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
    for test in (test_pull_by_other, test_reload_in_combat_is_unknown, test_wiring):
        test()
    print("pull by another: the opener holds while the target attacks someone else, ends at the first attack or hit")


if __name__ == "__main__":
    main()
