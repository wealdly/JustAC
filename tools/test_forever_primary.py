# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Primary-pick handling: with no game pick (Forever) the list owns slot 1 and a pick is never
# inserted; on Retail the game's pick leads, Attack included.
#
# Run: python tools/test_forever_primary.py
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "SpellQueue.lua"

PRELUDE = r"""
SpellQueue = {
    -- SpellQueue.LeadMode: no game pick (Forever) always means "mylist".
    LeadMode = function() return forever and "mylist" or "game" end,
    IsCasterSuppressedPick = function() return false end,
    IsSpellBlacklisted = function() return false end,
}
BlizzardAPI = {
    GetDisplaySpellID = function(id) return id end,
    GetHighlightCastSpell = function() return nextPick end,
}
forever, nextPick = true, 403
function ClaimSpellID(id, added)
    if added[id] then return nil end
    added[id] = true
    return id
end
function NotePick() end
function LibStub() return nil end
"""


def main():
    source = SRC.read_text(encoding="utf-8")
    start = source.index("function SpellQueue.ResolvePetRecoveryPick(")
    end = source.index("\nfunction SpellQueue.GetCurrentSpellQueue()", start)
    lua = LuaRuntime()
    compiled, error = lua.eval(
        "function(src) local chunk, err = load(src); return chunk ~= nil, err end"
    )(source)
    if not compiled:
        raise SyntaxError(error)
    lua.execute(PRELUDE)
    lua.execute(source[start:end])
    run = lua.eval(
        """function(isForever, lookahead)
            forever, nextPick = isForever, lookahead
            local b = {
                profile = {},
                primarySpellID = 6603,
                blacklist = {},
                addedSpellIDs = {},
                recommendedSpells = {},
                spellCount = 0,
            }
            SpellQueue._StagePrimary(b)
            return b.recommendedSpells[1]
        end"""
    )

    cases = [
        (True, 403, None, "Forever: the list owns slot 1, no pick is inserted"),
        (False, 403, 6603, "Retail: the game's Attack pick leads"),
    ]
    failures = []
    for forever, lookahead, expected, message in cases:
        actual = run(forever, lookahead)
        if actual != expected:
            failures.append(f"{message}: got {actual!r}, wanted {expected!r}")

    for failure in failures:
        print("FAIL", failure)
    if failures:
        return 1
    print(f"Forever primary pick: {len(cases)} cases passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
