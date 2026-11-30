# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# A maintained buff the game refuses because an equal or stronger effect of the same kind is
# already on the player (PrecombatEngine.lua, "A buff the game refuses"), run outside the game
# against the real text: our own try plus the client's own refusal line marks the buff as
# covered, a removed aura forgets it, and nothing else does either.
#
# Run: python tools/test_refused_buff.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    text = (ROOT / "PrecombatEngine.lua").read_text(encoding="utf-8")
    body = text[text.index("-- A buff the game refuses:"):text.index("-- End of refused buffs.")]
    assert "PrecombatEngine.IsBuffRefused(spellID)" in text, "the reminder's covered check asks it"
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, cleared, secret = 100, 0, {}
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        function IsSecret(v) return rawequal(v, secret) end
        function R1(id) if id == 1460 then return 1459 end return id end   -- rank 2 of Arcane Intellect
        SpellDB = { MAINTAINED_BUFF_MEMBERS = { [1459] = true, [1460] = true, [168] = true } }
        PrecombatEngine = { ClearCache = function() cleared = cleared + 1 end }
        SPELL_FAILED_AURA_BOUNCED = "A more powerful spell is already active"
        -- The game says which name is the player; the name itself never matches as text (Forever).
        function UnitName() return "Someone-Else-Entirely" end
        function UnitIsUnit(name, unit) return unit == "player" and name == "Me" end
        events = {}
        function CreateFrame()
            return { RegisterEvent = function(_, e) events[e] = true end,
                     RegisterUnitEvent = function(_, e, unit) events[e] = unit end,
                     SetScript = function(_, _, fn) fire = fn end }
        end
    """ + body + """
        function Fire(event, a, b, c, d) fire(nil, event, a, b, c, d) end
        function Refused(id) return PrecombatEngine.IsBuffRefused(id) end
    """)
    g = lua.globals()
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    line = g.SPELL_FAILED_AURA_BOUNCED
    check(g.events.UI_ERROR_MESSAGE and g.events.UNIT_SPELLCAST_SENT == "player" and g.events.UNIT_AURA == "player",
          "listens for the error line, the player's own casts and auras")
    check(g.Refused(1459) is False, "nothing refused yet")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-1", 1459)
    check(g.Refused(1459) is False, "a try alone refuses nothing")
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is True and g.Refused(1460) is True and g.cleared == 1,
          "a try at yourself, then the client's own line: covered, at any rank, and the reminder is recomputed")
    check(g.Refused(168) is False, "another buff is untouched")

    # A removed aura forgets it; an added one does not.
    g.Fire("UNIT_AURA", "player", lua.table_from({"addedAuras": lua.table_from([lua.table()])}))
    check(g.Refused(1459) is True, "an aura gained changes nothing")
    g.Fire("UNIT_AURA", "player", lua.table_from({"removedAuraInstanceIDs": lua.table_from([7])}))
    check(g.Refused(1459) is False and g.cleared == 2, "an aura removed: asked for again")
    lua.execute("now = 150")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "", "cast-1b", 1460)       # no name: a self cast
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is True, "a self cast with no target name counts")
    g.Fire("UNIT_AURA", "player", lua.table_from({"isFullUpdate": True}))
    check(g.Refused(1459) is False, "a full reread forgets it too")

    # Only that order, inside the window, and only a cast at yourself.
    lua.execute("now = 200")
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    lua.execute("now = 200.4")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-2", 1460)
    check(g.Refused(1459) is False, "a line BEFORE the try is about something else")
    lua.execute("now = 300")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-3", 1459)
    lua.execute("now = 302")
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "a line two seconds later belongs to something else")
    lua.execute("now = 350")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Friend", "cast-3b", 1459)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "refused on someone else: your own buff is still missing")
    lua.execute("now = 360")
    g.Fire("UNIT_SPELLCAST_SENT", "player", g.secret, "cast-3c", 1459)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "an unreadable target proves nothing")
    lua.execute("now = 370")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-3d", 1459)
    g.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-3d", 1459)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "the cast landed: a later line is not about it")
    lua.execute("now = 380")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-3e", 1459)
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-3f", 133)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "a later cast of something else takes the line")

    # What must not count.
    lua.execute("now = 400")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-4", 133)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(133) is False, "a spell that is not a maintained buff is never remembered")
    lua.execute("now = 500")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-5", 1459)
    g.Fire("UI_ERROR_MESSAGE", 50, "Out of range")
    check(g.Refused(1459) is False, "another error line refuses nothing")
    g.Fire("UI_ERROR_MESSAGE", 50, g.secret)
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-6", g.secret)
    check(g.Refused(1459) is False, "unreadable values are never compared")
    lua.execute("SPELL_FAILED_AURA_BOUNCED = nil; now = 600")
    g.Fire("UNIT_SPELLCAST_SENT", "player", "Me", "cast-7", 1459)
    g.Fire("UI_ERROR_MESSAGE", 50, line)
    check(g.Refused(1459) is False, "a client without that string: nothing is learned, nothing breaks")

    for why in bad:
        print("  FAIL", why)
    print("refused buff: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
