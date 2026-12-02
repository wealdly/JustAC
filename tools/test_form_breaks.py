# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# SpellDB.BreaksForm on both clients' generated data (Data/FormBreaks.lua), run outside the game:
# true only where the cast would cancel the player's combat form.
#
# Run: python tools/test_form_breaks.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
CAT, BEAR, GHOST_WOLF, BATTLE, SHADOW, MOONKIN = 1, 5, 16, 17, 28, 31

PRELUDE = """
bit = { band = function(a, b) return math.tointeger(a) & math.tointeger(b) end }
overrides, procs = {}, {}
function GetShapeshiftFormID() return form end
SpellDB = { IsForever = function() return forever end }
local api = { GetDisplaySpellID = function(id) return overrides[id] or id end,
              IsSpellProcced = function(id) return procs[id] == true end }
LibStub = function(name) return name == "JustAC-SpellDB" and SpellDB or api end
function IsSecret(v) return v == "secret" end
"""


def main():
    source = (ROOT / "SpellDB.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    body = source[source.index("local formBreaks = {}"):]
    body = body[:body.index("\nend\n", body.index("function SpellDB.BreaksForm")) + 5]
    bad = []
    for forever in (False, True):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.globals().forever = forever
        lua.execute(PRELUDE)
        lua.execute(body)
        lua.execute((ROOT / "Data" / "FormBreaks.lua").read_text(encoding="utf-8"))
        ask = lua.eval("function(f, id) form = f; return SpellDB.BreaksForm(id) end")

        def check(want, form, sid, why):
            got = ask(form, sid)
            if got is not want:
                bad.append(("Forever" if forever else "Retail", why, got))

        check(True, BEAR, 8936, "Regrowth in Bear")
        check(True, CAT, 774, "Rejuvenation in Cat")
        check(True, MOONKIN, 774, "Rejuvenation in Moonkin")
        check(False, None, 8936, "caster form")
        check(False, "secret", 8936, "unreadable form")
        check(False, BEAR, 22812, "Barkskin works in Bear")
        check(False, CAT, 22842, "Frenzied Regeneration in Cat is refused, not cast")
        check(False, BATTLE, 871, "Shield Wall in Battle Stance is refused")
        check(False, GHOST_WOLF, 8004, "a travel form is no loss")
        check(False, SHADOW, 17, "Power Word: Shield in Shadowform")
        check(forever, SHADOW, 2061, "Flash Heal leaves Shadowform on Forever only")
        check(forever, MOONKIN, 8936, "Regrowth leaves Moonkin on Forever only")
        lua.execute("procs[8936] = true")
        check(False, CAT, 8936, "a proc makes it castable in every form")
        if forever:
            check(True, BEAR, 9858, "a higher rank")
            check(True, SHADOW, 13908, "Desperate Prayer")
        else:
            check(False, BEAR, 108238, "Renewal works in Bear")
            lua.execute("overrides[1261867] = 999")
            check(False, BEAR, 1261867, "an override is its own spell")

    for why in bad:
        print("  FAIL", why)
    print("form breaks: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
