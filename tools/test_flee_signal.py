# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Flee signal: the creature emote "%s attempts to run away in fear!" while the player is in
combat opens a short window in which a point-blank attack may lead. Loads the real functions
from SpellQueueForever.lua.

Run: python tools/test_flee_signal.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    source = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    start = source.index("-- An enemy near you started to flee")
    end = source.index("--- Expected pushback seconds", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, inCombat, secret = 100, true, {}
        GetTime = function() return now end
        UnitAffectingCombat = function(unit) assert(unit == "player"); return inCombat end
        SpellQueue = {}
        BlizzardAPI = { IsSecretValue = function(v) return v == secret end }
    """ + source[start:end])
    lua.execute("""
        local Q = SpellQueue
        local FLEE = "Kobold Miner attempts to run away in fear!"
        assert(Q._FleeingNearby(now) == false, "nothing heard")
        assert(Q.NoteMonsterEmote("Kobold Miner goes into a frenzy!") == false, "another emote")
        assert(Q.NoteMonsterEmote(secret) == false, "a secret text is unknown")
        assert(Q.NoteMonsterEmote(nil) == false, "no text")
        inCombat = false
        assert(Q.NoteMonsterEmote(FLEE) == false, "out of combat: someone else's fight")
        inCombat = secret
        assert(Q.NoteMonsterEmote(FLEE) == false, "combat unknown")
        inCombat = true
        assert(Q._FleeingNearby(now) == false, "none of those opened the window")
        assert(Q.NoteMonsterEmote(FLEE) == true, "a flee in combat")
        assert(Q._FleeingNearby(now + 4) == true, "inside the window")
        assert(Q._FleeingNearby(now + 4.01) == false, "the window passed")
        assert(Q._FleeingNearby(now + 1) == false, "and it stays closed")
    """)
    print("flee signal: 11 checks passed")


if __name__ == "__main__":
    main()
