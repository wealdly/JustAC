# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""A self-buff cast in combat is remembered as "already active" (RedundancyFilter's cast latch).
Without a game pick (WoW Forever) the latch follows the queue's buff window: any graded "down"
ends it, so a buff that ran out is offered again (measured 2026-11-27: Slice and Dice never came
back after it expired). No evidence keeps the latch. A client with a game pick is unchanged.
Loads the real ActivationLive from RedundancyFilter.lua.

Run: python tools/test_activation_latch.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    source = (ROOT / "RedundancyFilter.lua").read_text(encoding="utf-8")
    grace = source[source.index("local ACTIVATION_PICK_GRACE"):]
    grace = grace[:grace.index("\n")]
    start = source.index("local windowDownAt, windowDown = {}, {}")
    end = source.index("\nend\n", source.index("local function ActivationLive(spellID)")) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, gamePick, evidence, asked = 100, false, nil, nil
        function GetTime() return now end
        inCombatActivations = {}
        local function R1(id) if id == 6774 then return 5171 end return id end
        _R1 = R1
        SpellDB = { GetSelfAuraSeconds = function(id) if id == 5171 then return 6 end end }
        BlizzardAPI = {
            HasGamePick = function() return gamePick end,
            PeekBaseCooldownSeconds = function() return 0 end,
            IsSpellOnCooldown = function() return false end,
            IsSpellAtMaxCharges = function() return true end,
            GetBuffWindowEvidence = function(id, seconds)
                asked = {id, seconds}
                if evidence == "error" then error("denied") end
                return evidence[1], evidence[2], evidence[3]
            end,
        }
    """ + "local R1 = _R1\n" + grace + "\n" + source[start:end] + "\n_ActivationLive = ActivationLive")
    live = lua.globals()._ActivationLive
    g = lua.globals()

    step = [0]

    def latch(spell, age, ev, pick=False):
        # Each case is its own moment: the buff-window read is cached per frame.
        step[0] += 1
        g.now, g.gamePick = 100 + age + step[0] * 1e-3, pick
        g.inCombatActivations[spell] = 100
        g.evidence = ev if ev == "error" else lua.table(*ev)
        return live(spell)

    assert latch(5171, 1, (False, "estimated", "swing-haste")) is True, "inside the grace the cast stands"
    # Within one frame the window is read once, however often the latch is asked.
    g.evidence = lua.table(False, "estimated", "swing-haste")
    g.now = 150
    g.inCombatActivations[5171] = 100
    g.asked = None
    assert live(5171) is False and g.asked is not None
    g.inCombatActivations[5171] = 100
    g.asked = None
    assert live(5171) is False and g.asked is None, "same frame: the cached read answers"
    assert latch(5171, 10, (False, "estimated", "swing-haste")) is False, "swing speed back to normal: gone"
    assert g.inCombatActivations[5171] is None, "and the latch is cleared"
    assert latch(6774, 10, (False, "estimated", "cast-estimate")) is False, "a higher rank, past its duration"
    assert tuple(g.asked.values()) == (5171, 6), "asked under rank 1 with the data duration"
    assert latch(5171, 10, (False, "confirmed", "cooldown-manager")) is False, "Cooldown Manager says down"
    assert latch(5171, 10, (False, "confirmed", "aura-removed")) is False, "a removal was seen"
    assert latch(5171, 4, (True, "estimated", "cast-estimate")) is True, "still inside its window"
    assert latch(5171, 30, (False, "none", "no-evidence")) is True, "no evidence keeps the latch"
    assert latch(5171, 30, "error") is True, "a failed read keeps the latch"
    assert latch(5171, 30, (False, "confirmed", "cooldown-manager"), pick=True) is True, \
        "with a game pick the pick stays the oracle"
    print("activation latch: buff window ends it without a game pick (evidence or cast plus data"
          " duration, any rank); no evidence, a failed read and game-pick clients keep it")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
