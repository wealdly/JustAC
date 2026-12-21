# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Swing bars on queue icons, and slot 1 for a next-swing attack.

Loads the real swing block of RenderQueueIcon from UI/UIRenderer.lua: a next-swing attack shows
the swing bar only once queued (Heroic Strike pressed, waiting on the swing); leading but not
queued, it shows none. The same block gives a running Attack, Auto Shot or wand its own swing;
no case here covers that. Then the real swing-press stage from SpellQueueForever.lua.

Run: python tools/test_lead_swing_bar.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    source = (ROOT / "UI" / "UIRenderer.lua").read_text(encoding="utf-8")
    start = source.index("        local queuedSwing, swingStart, swingEnd, offStart, offEnd = false, nil, nil, nil, nil")
    end = source.index("        local visualState = ResolveVisualState(", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        SpellDB = { NEXT_SWING_SPELLS = { [78] = true } }
        queued, window = nil, nil
        BlizzardAPI = {
            RunningAutoSwing = function(id) return queued end,
            GetSwingWindow = function(kind) if window then return window[1], window[2] end end,
        }
        function Swing(i, spellID, isItemEntry, currentTime)
            local isCastedSpell = false
    """ + source[start:end] + """
            return queuedSwing, isCastedSpell, swingStart, swingEnd
        end
    """)
    for setup, args, expected, why in (
        ("window={10,12}", (1, 78), (False, False, None, None), "leading, not queued: no bar"),
        ("window={10,12}", (2, 78), (False, False, None, None), "not leading: no bar"),
        ("window=nil", (1, 78), (False, False, None, None), "no swing running: no bar"),
        ("window={10,12}", (1, 772), (False, False, None, None), "not a next-swing attack: no bar"),
        ("window={10,12}; queued=0", (1, 78), (True, True, 10, 12),
         "queued next-swing attack at the lead: show its swing"),
        ("window={10,12}; queued=0", (2, 78), (True, True, 10, 12), "queued anywhere: in progress, as before"),
    ):
        lua.execute("queued, window = nil, nil;" + setup)
        got = lua.eval("function(i, id) return {Swing(i, id, false, 11)} end")(*args)
        got = tuple(got[k] if k in got else None for k in range(1, 5))
        assert got == expected, (why, got, expected)
    print("Swing bar: only a queued next-swing attack shows its swing")
    check_swing_press()
    return 0


def check_swing_press():
    """A next-swing attack you can press now is not displaced from slot 1 by a lead still waiting
    (a cooldown or a cost due within one GCD). Loads the real stage from SpellQueueForever.lua."""
    source = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    start = source.index("--- Can this be pressed right now")
    end = source.index("-- Look-ahead: a spell that carries the player to the target", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        SpellQueue, sunkSet = {}, {}
        SpellDB = { NEXT_SWING_SPELLS = { [78] = true, [845] = true } }
        function PlaceQueueSpell(b, id, insertAt)
            local position = math.min(b.spellCount + 1, b.maxIcons)
            b.spellCount = position
            for i = position, insertAt + 1, -1 do b.recommendedSpells[i] = b.recommendedSpells[i - 1] end
            b.recommendedSpells[insertAt] = id
        end
        ready, usable, short, range, queued, forever = {}, {}, {}, {}, {}, true
        BlizzardAPI = {
            IsForever = function() return forever end,
            IsSpellReady = function(id) return ready[id] ~= false end,
            IsSpellUsable = function(id) return usable[id] ~= false, short[id] == true end,
            AbilityInRange = function(id) return range[id] end,
            RunningAutoSwing = function(id) return queued[id] end,
        }
    """ + source[start:end])
    for setup, expected, why in (
        ("ready[12294]=false", [78, 12294, 772], "Mortal Strike's cooldown ends soon: Heroic Strike now"),
        ("short[12294]=true", [78, 12294, 772], "Mortal Strike affordable soon: Heroic Strike now"),
        ("", [12294, 78, 772], "a lead you can press keeps slot 1"),
        ("ready[12294]=false;short[78]=true", [12294, 78, 772], "Heroic Strike unaffordable: no move"),
        ("ready[12294]=false;range[78]=false", [12294, 78, 772], "Heroic Strike out of range: no move"),
        ("ready[12294]=false;queued[78]=0;sunkSet[78]=true", [78, 12294, 772],
         "already queued: in progress, it heads slot 1 over a lead still waiting"),
        ("queued[78]=0;sunkSet[78]=true", [12294, 78, 772], "a lead you can press keeps slot 1 over a queued one"),
        ("ready[12294]=false;sunkSet[78]=true", [12294, 78, 772], "a held Heroic Strike stays held"),
        ("ready[12294]=false;sunkSet[12294]=true", [78, 12294, 772], "a lead waiting in the sink yields too"),
        ("ready[12294]=false;sunkSet[12294]=true;sunkSet[78]=true;short[78]=true", [12294, 78, 772],
         "an unaffordable, unqueued Heroic Strike does not move"),
        ("ready[12294]=false;b.inCombat=false", [12294, 78, 772], "out of combat: the pull keeps its order"),
        ("ready[12294]=false;forever=false", [12294, 78, 772], "retail: no change"),
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={2687,7384,6343};b.spellCount=3;"
         "b.maxIcons=4;ready[2687]=false",
         [78, 2687, 7384], "a queued Heroic Strike cut off the queue's end returns to slot 1"),
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={12294,7384,6343};b.spellCount=3;"
         "b.maxIcons=4",
         [12294, 78, 7384], "an ability pressable during the swing keeps slot 1 over it"),
        # A queued attack the walk did not accept (hidden, an inactive set, left out of the list)
        # is not brought back: only one cut off the end of a full queue is.
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={2687,7384,6343};b.spellCount=3;"
         "b.maxIcons=4;ready[2687]=false;b.addedSpellIDs={}",
         [2687, 7384, 6343], "a hidden queued Heroic Strike stays out of a waiting lead's slot"),
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={12294,7384,6343};b.spellCount=3;"
         "b.maxIcons=4;b.addedSpellIDs={}",
         [12294, 7384, 6343], "and out of slot 2 behind a pressable lead"),
        # Another next-swing attack left unsunk (exact order) does not move up either: pressing
        # it would only replace the one already queued.
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={2687,845,6343};b.spellCount=3;"
         "b.maxIcons=4;ready[2687]=false;b.addedSpellIDs={}",
         [2687, 845, 6343], "a hidden queued Heroic Strike keeps Cleave from taking a waiting lead's slot"),
        # One icon: a pressable lead is never replaced by the queued attack.
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={12294};b.spellCount=1;b.maxIcons=1",
         [12294, None, None], "one icon: the pressable lead keeps it"),
        ("queued[78]=0;b.queuedSwingID=78;b.recommendedSpells={2687};b.spellCount=1;b.maxIcons=1;"
         "ready[2687]=false",
         [78, None, None], "one icon: the queued attack shows over a lead still waiting"),
    ):
        lua.execute("""
            ready, usable, short, range, queued, forever, sunkSet = {}, {}, {}, {}, {}, true, {}
            b = { inCombat = true, recommendedSpells = {12294, 78, 772}, spellCount = 3, maxIcons = 4,
                  addedSpellIDs = { [78] = true } }
        """ + setup)
        lua.execute("SpellQueue._StageSwingPress(b)")
        got = [lua.eval("b.recommendedSpells")[k] for k in (1, 2, 3)]
        assert got == expected, (why, got, expected)
    print("Swing press: a pressable or queued next-swing attack leads over a lead still waiting")


if __name__ == "__main__":
    raise SystemExit(main())
