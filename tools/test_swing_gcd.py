# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The global cooldown length and the "swing more than a GCD away" check, from the source.

BlizzardAPI.GetGCDLength remembers the last GCD seen running on the reference spell (it reports
a duration only while one runs); SpellQueue._SwingFarOff compares the next main-hand swing with
it. Either unknown answers false, so the dying-target finisher rule changes nothing.

Run: python tools/test_swing_gcd.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    query = (ROOT / "BlizzardAPI" / "SpellQuery.lua").read_text(encoding="utf-8")
    start = query.index("--- The length of the global cooldown last seen running")
    end = query.index("\nend\n", query.index("function BlizzardAPI.GetGCDLength(")) + len("\nend\n")
    queue = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    q_start = queue.index("local farSwingStart, farGcdStart, farAnswer")
    q_end = queue.index("\nend\n", q_start) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI, SpellQueue = {}, {}
        gcdStart, gcdDur, swing, now = 0, 0, nil, 100
        function GetTime() return now end
        function BlizzardAPI.GetGCDInfo() return gcdStart, gcdDur end
        swingStart = nil   -- set by the per-swing cases; else every reading is its own swing
        function BlizzardAPI.GetSwingRemaining(kind) assert(kind == 0); return swing end
        function BlizzardAPI.GetSwingWindow(kind)
            assert(kind == 0)
            if swing == nil then return nil end
            return swingStart or (now + swing - 10), now + swing
        end
    """ + query[start:end]
        + query[query.index("function BlizzardAPI.GetGCDRemaining("):query.index("function BlizzardAPI.GetGCDInfo(")]
        + queue[q_start:q_end])
    lua.execute("""
        assert(BlizzardAPI.GetGCDLength() == nil, "no GCD seen yet")
        swing = 3
        assert(SpellQueue._SwingFarOff() == false, "unknown GCD length: no change")
        gcdDur = 1.304
        assert(BlizzardAPI.GetGCDLength() == 1.304, "a running GCD sets the length (hasted)")
        gcdDur = 0
        assert(BlizzardAPI.GetGCDLength() == 1.304, "remembered while no GCD runs")
        assert(SpellQueue._SwingFarOff() == true, "swing 3s away, GCD 1.304s")
        swing = 1.2
        assert(SpellQueue._SwingFarOff() == false, "swing inside one GCD")
        gcdDur = 1.5
        swing = 1.4
        assert(SpellQueue._SwingFarOff() == false, "the length follows the GCD actually triggered")
        gcdDur = 60
        assert(BlizzardAPI.GetGCDLength() == 1.5, "an implausible reading is ignored")
        swing = nil
        assert(SpellQueue._SwingFarOff() == false, "not swinging: no change")
        -- Decided for the end of the running GCD: steady while it runs, so the answer changes
        -- when a swing lands, not as the clock ticks.
        gcdStart, gcdDur, now = 100, 1.5, 100.5          -- 1.0 s of GCD left
        swing = 2.4                                      -- 1.4 s away when the player can act
        assert(SpellQueue._SwingFarOff() == false, "inside one GCD of the next press")
        now, swing = 100.9, 2.0                          -- both counted down 0.4 s
        assert(SpellQueue._SwingFarOff() == false, "the same answer while the GCD runs")
        now, swing = 101.2, 2.6                          -- the swing landed; the next is far
        assert(SpellQueue._SwingFarOff() == true, "a landed swing changes it, once")
        now, swing = 101.3, 2.5
        assert(SpellQueue._SwingFarOff() == true, "and it holds")
        now, swing = 101.4, 0.3                          -- the swing lands before the GCD ends
        assert(SpellQueue._SwingFarOff() == false, "a swing due before the next press is not far")

        -- Held per swing: with no GCD running (waiting on a cooldown or rage) the swing timer
        -- counting down no longer flips the answer halfway through the swing.
        swingStart = 200
        gcdStart, gcdDur, now, swing = 0, 0, 200.05, 1.85
        assert(SpellQueue._SwingFarOff() == true, "just after a swing: the next is far")
        now, swing = 200.6, 1.3
        assert(SpellQueue._SwingFarOff() == true, "the clock alone does not change it")
        swingStart, now, swing = 201.9, 201.95, 1.85
        assert(SpellQueue._SwingFarOff() == true, "a new swing decides again")
        gcdStart, gcdDur, now, swing = 202.4, 1.5, 202.45, 1.35
        assert(SpellQueue._SwingFarOff() == false, "a press (its GCD starting) decides again")
        now, swing = 203.0, 0.8
        assert(SpellQueue._SwingFarOff() == false, "held while that GCD runs")
        gcdStart, gcdDur, now, swing = 0, 0, 203.95, 1.85
        swingStart = 203.8
        assert(SpellQueue._SwingFarOff() == true, "the GCD ending and a new swing decide again")
        swing = nil
        assert(SpellQueue._SwingFarOff() == false, "not swinging: no change, and nothing held")
        swing = 1.0
        assert(SpellQueue._SwingFarOff() == false, "swinging again: decided afresh")
    """)
    print("Swing and GCD: remembered GCD length, swing compared with it, unknowns change nothing")

    # Per-spell GCD: recorded when our own cast starts it; the DPS cycle never runs shorter.
    tracking = (ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8")
    g_start = tracking.index("-- The global cooldown each spell triggers")
    g_end = tracking.index("--- Record a successful player cast")
    c_start = tracking.index("--- Per cycle: the cast time, but never less than the global cooldown")
    c_end = tracking.index("function BlizzardAPI.GetDirectSpellDPS(")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now = 100
        function GetTime() return now end
        BlizzardAPI = {}
        IsSecretValue = function() return false end
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        function PlainDamageNumber(v) return type(v) == "number" and v == v end
        function geterrorhandler() return function() end end
        gcdStart, gcdDur, lastSeen, casts = 0, 0, nil, {}
        function BlizzardAPI.GetGCDInfo() return gcdStart, gcdDur end
        function BlizzardAPI.GetGCDLength() return lastSeen end
        function BlizzardAPI.GetSpellInfo(id) return {castTime = casts[id]} end
        local RI = { RankBase = function(id) if id == 8402 then return 2136 end return id end }
        function LibStub(name) if name == "JustAC-RotationImport" then return RI end end
        local rotationImport
    """ + tracking[g_start:g_end] + tracking[c_start:c_end])
    lua.execute("""
        assert(BlizzardAPI.GetSpellGCD(2136) == nil, "nothing measured, nothing seen")
        lastSeen = 1.5
        assert(BlizzardAPI.GetSpellGCD(2136) == 1.5, "falls back to the last GCD seen")
        gcdStart, gcdDur = 99.9, 1.304
        BlizzardAPI.NoteCastGCD(8402)
        assert(BlizzardAPI.GetSpellGCD(8402) == 1.304 and BlizzardAPI.GetSpellGCD(2136) == 1.304,
            "a rank's measured GCD serves the whole chain")
        gcdStart, gcdDur = 98, 1.5
        BlizzardAPI.NoteCastGCD(585)
        assert(BlizzardAPI.GetSpellGCD(585) == 1.5, "not this cast's GCD: falls back, nothing recorded")
        lastSeen = nil
        assert(BlizzardAPI.GetSpellGCD(585) == nil, "and nothing was recorded for it")
        casts[2136], casts[585] = 0, 2500
        local cycle, cast = BlizzardAPI.GetSpellCycleSeconds(2136)
        assert(cycle == 1.304 and cast == 0, "an instant cycles at its own GCD")
        assert(BlizzardAPI.GetSpellCycleSeconds(585) == 2.5, "a long cast keeps its cast time")
        casts[585] = 1000
        assert(BlizzardAPI.GetSpellCycleSeconds(585) == 1.0, "no GCD known: cast time, as before")
        gcdStart, gcdDur = 99.8, 1.5
        BlizzardAPI.NoteCastGCD(585)
        assert(BlizzardAPI.GetSpellCycleSeconds(585) == 1.5, "a short cast never cycles faster than its GCD")
        casts[999] = 0
        assert(BlizzardAPI.GetSpellCycleSeconds(999) == nil, "an instant with no GCD known stays unknown")
    """)
    print("Spell GCD: measured per spell at its own cast, any rank; DPS cycle floored at it")

    o_start = queue.index("local UNHASTED_GCD_SECONDS = 1.5")
    o_end = queue.index("\nend\n", queue.index("function SpellQueue._OneGCD(")) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("BlizzardAPI, SpellQueue, seen = {}, {}, nil\n"
                "function BlizzardAPI.GetGCDLength() return seen end\n" + queue[o_start:o_end])
    lua.execute("""
        assert(SpellQueue._OneGCD() == 1.5, "no GCD seen: the unhasted 1.5s, as before")
        seen = 1.304
        assert(SpellQueue._OneGCD() == 1.304, "the brief-wait window follows the measured GCD")
    """)
    print("One GCD: measured length for the brief-wait window, unhasted 1.5s until seen")

    # The time until the next press: 0 off the GCD, the GCD left, or one GCD during ranged auto
    # attack (a due shot included) or a cast.
    w_end = queue.index("\nend\n", queue.index("function SpellQueue._NextActWindow(")) + len("\nend\n")
    gcd_start = query.index("function BlizzardAPI.GetGCDRemaining(")
    gcd_end = query.index("\nend\n", query.index("function BlizzardAPI.GetGCDInfo(")) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI, SpellQueue, seen = {}, {}, 1.304
        now, offGCD, shot, casting = 100, {}, nil, nil
        cdStart, cdDur, SECRET = 0, 0, {}
        function GetTime() return now end
        function BlizzardAPI.GetGCDLength() return seen end
        function BlizzardAPI.IsOffGCDSpell(id) return offGCD[id] == true end
        function BlizzardAPI.GetSwingRemaining(kind) assert(kind == 2); return shot end
        function BlizzardAPI.GetGCDReferenceSpell() return 61304 end
        function UnitCastingInfo(unit) assert(unit == "player"); return casting end
        local IsSecretValue = function(v) return v == SECRET end
        local C_Spell_GetSpellCooldown = function() return {startTime = cdStart, duration = cdDur} end
    """ + query[gcd_start:gcd_end] + queue[o_start:w_end])
    lua.execute("""
        local W = SpellQueue._NextActWindow
        assert(W(6572, now) == 0, "no GCD, no shot, no cast: 0")
        cdStart, cdDur, now = 99.855, 1.5, 100.406           -- 0.949 s of GCD left
        assert(math.abs(W(6572, now) - 0.949) < 1e-9, "the GCD left")
        offGCD[2565], shot, casting = true, 1.2, "Smite"
        assert(W(2565, now) == 0, "an off-GCD spell is pressed now, GCD and shot or not")
        casting = nil
        assert(W(6572, now) == 1.304, "a ranged shot in progress: one GCD, as before")
        shot = 0
        assert(W(6572, now) == 1.304, "a shot due but not yet fired is still the auto attack: one GCD")
        shot = nil
        assert(math.abs(W(6572, now) - 0.949) < 1e-9, "no ranged auto attack: the GCD left")
        shot, casting = nil, SECRET
        assert(W(6572, now) == 1.304, "a cast in progress (even a secret name): one GCD")
        casting, seen = nil, nil
        shot = 0.5
        assert(W(6572, now) == 1.5, "one GCD is the unhasted 1.5s until one is seen")
        shot, cdStart, cdDur = nil, SECRET, SECRET
        assert(W(6572, now) == 0, "a secret GCD read answers 0")
    """)
    print("Next press window: 0 off the GCD, the GCD left, one GCD during a shot or cast, 0 when secret")

    # Ready by the next press: the window shrinks with the GCD while the threshold behind the
    # cooldown read moves in tenths, so a cooldown ending near the GCD's end must not answer
    # yes and no in turn. One yes holds for that GCD.
    r_end = queue.index("\nend\n", queue.index("function SpellQueue._CooldownEndsByNextPress(")) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI, SpellQueue, seen = {}, {}, 1.5
        now, offGCD, shot, casting = 100, {}, nil, nil
        cdStart, cdDur, SECRET, cdEnds, asked = 0, 0, {}, 0, 0
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end end
        function BlizzardAPI.GetGCDLength() return seen end
        function BlizzardAPI.IsOffGCDSpell(id) return offGCD[id] == true end
        function BlizzardAPI.GetSwingRemaining(kind) return shot end
        function BlizzardAPI.GetGCDReferenceSpell() return 61304 end
        function UnitCastingInfo(unit) return casting end
        -- The real read: the threshold is rounded to tenths, the remainder is not.
        function BlizzardAPI.CooldownEndsWithin(id, seconds)
            asked = asked + 1
            if cdEnds <= now then return true end
            if seconds <= 0 then return nil end
            return cdEnds - now < math.floor(seconds * 10 + 0.5) / 10
        end
        local IsSecretValue = function(v) return v == SECRET end
        local C_Spell_GetSpellCooldown = function() return {startTime = cdStart, duration = cdDur} end
    """ + query[gcd_start:gcd_end] + queue[o_start:r_end])
    lua.execute("""
        local R = SpellQueue._CooldownEndsByNextPress
        local function flips(offset)
            cdStart, cdDur = cdStart + 10, 1.5          -- a fresh GCD each run
            cdEnds = cdStart + cdDur + offset
            local last, count, final = nil, 0, nil
            for step = 0, 36 do                         -- one build per 40 ms across the GCD
                now = cdStart + step * 0.04
                local got = R(6572, now) == true
                if last ~= nil and got ~= last then count = count + 1 end
                last, final = got, got
            end
            return count, final
        end
        for _, offset in ipairs({0, -0.02, 0.02, -0.06, 0.04}) do
            local count = flips(offset)
            assert(count <= 1, "cooldown ending " .. offset .. " s from the GCD's end: " .. count .. " changes")
        end
        local count, final = flips(0.5)
        assert(count == 0 and final == false, "a cooldown ending well after the GCD is never ready by the press")
        count, final = flips(-0.5)
        assert(final == true and count <= 1, "one ending well before it is")
        -- A yes belongs to its GCD: the next GCD asks again.
        cdStart, cdDur = cdStart + 10, 1.5
        cdEnds, now = cdStart + 0.5, cdStart + 0.1
        assert(R(6572, now) == true)
        cdStart = cdStart + 1.5
        cdEnds, now = cdStart + 6, cdStart + 0.1
        assert(R(6572, now) == false, "a new GCD (the spell was pressed) drops the old yes")
        -- A yes is dropped when the cooldown starts again inside the same GCD.
        cdStart, cdDur = cdStart + 10, 1.5
        cdEnds, now = cdStart + 0.3, cdStart + 0.1
        assert(R(6572, now) == true)
        cdEnds, now = cdStart + 30, cdStart + 0.4
        assert(R(6572, now) == false, "pressed again without a new GCD: no longer ready by the next press")
        -- No GCD running: nothing is held, the read answers each time.
        cdStart, cdDur, cdEnds, now = 0, 0, 500, 400
        asked = 0
        R(6572, now); R(6572, now)
        assert(asked == 2, "without a GCD the answer is read fresh")
    """)
    print("Ready by next press: at most one change per GCD near the GCD's end, reset by a new GCD")
    return 0


def test_ready_by_gcd_end_holds():
    """BlizzardAPI.IsSpellReady's "cooldown ends by GCD end" answer changes at most once in one GCD,
    even for a cooldown that ends a few hundredths after the GCD does (capture 2026-11-29)."""
    source = (ROOT / "BlizzardAPI" / "CooldownTracking.lua").read_text(encoding="utf-8").replace("\r\n", "\n")

    def chunk(first, last):
        start = source.index(first)
        return source[start:source.index(last, start) + len(last)]

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI = {}
        now, gcdEnd, cdEnd = 0, 0, {}
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end end
        C_Spell = { GetSpellCooldownDuration = function(id, ignoreGCD)
            local finish = id == 61304 and gcdEnd or cdEnd[id]
            if not finish or finish <= now then return nil end
            return { left = finish - now }
        end }
        function BlizzardAPI.GetGCDReferenceSpell() return 61304 end
        function BlizzardAPI.IsDurationBelowSeconds(dur, seconds) return dur.left <= seconds end
        function BlizzardAPI.CooldownEndsWithin(id, seconds)
            return C_Spell.GetSpellCooldownDuration(id, true).left <= seconds
        end
        local function DurationObjectActive(dur) return dur ~= nil end
        local function IsOffGCD() return false end
        local function IsSecretValue() return false end
        local rotationImport = false
        offGcd = {}
        function BlizzardAPI.IsOffGCDSpell(id) return offGcd[id] == true end
        function BlizzardAPI.GetGCDInfo() return 0, 0 end
    """ + chunk("local gcdBySpell = {}", "local readyByGcdHeld, readyByGcdStep = {}, nil\n")
        + chunk("function BlizzardAPI.NoteCastGCD(spellID)", "\nend\n")
        + chunk("local LOOKAHEAD_STEPS = ", "local LOOKAHEAD_MEMO = 0.1")
        + "\n" + chunk("local function GCDLookahead()", "\nend\n")
        + chunk("local function ReadyByGCDEnd(spellID)", "\nend\n")
        + """
        function Answer(id) return ReadyByGCDEnd(id) end
    """)
    answer = lua.globals().Answer

    def changes(cd_after_gcd, spell=8198, gcd=1.5, start=100.0):
        """Answers through one GCD, a read every 40 ms; the spell's cooldown ends
        cd_after_gcd seconds after the GCD does."""
        lua.execute("gcdEnd = %r; cdEnd[%d] = %r" % (start + gcd, spell, start + gcd + cd_after_gcd))
        seen, t = [], start
        while t < start + gcd - 0.001:
            lua.execute("now = %r" % t)
            seen.append(bool(answer(spell)))
            t += 0.04
        return sum(1 for a, b in zip(seen, seen[1:]) if a != b), seen

    for i, late in enumerate((0.016, 0.09, 0.2, 0.39)):
        flips, seen = changes(late, start=1000.0 + 10 * i)
        assert flips <= 1, "cooldown %.3fs after the GCD: %d changes %s" % (late, flips, seen)
        if late <= 0.2:
            assert seen[-1], "a cooldown just past the GCD's end reads ready and stays ready"
    flips, seen = changes(-0.3, start=2000.0)
    assert all(seen[:25]), "a cooldown ending before the GCD is ready for as long as it runs"
    flips, seen = changes(2.5, start=3000.0)
    assert flips == 0 and not seen[0], "a cooldown well past the GCD never reads ready"

    # The next GCD starts clean. The new cooldown is under the longest step, so only dropping
    # the hold answers no: a rising step does it here ...
    changes(0.05, start=4000.0)
    lua.execute("now = 4001.7; gcdEnd = 4002.7; cdEnd[8198] = 4003.2")
    assert not answer(8198), "a new GCD (the step rose) drops the previous one's yes"
    # ... and our own cast does it when nothing was asked late in the last GCD (the spell's
    # cooldown ended early in it, so the step seen last is the new GCD's own).
    lua.execute("now = 7000.0; gcdEnd = 7001.0; cdEnd[8198] = 7000.2")
    lua.execute("now = 7000.03")
    assert answer(8198), "held early in the GCD"
    lua.execute("now = 7001.0; gcdEnd = 7002.0; cdEnd[8198] = 7002.5; BlizzardAPI.NoteCastGCD(8198)")
    assert not answer(8198), "our own cast on the GCD drops the previous GCD's yes"
    # A cast off the global cooldown starts no new GCD and keeps this GCD's answers.
    lua.execute("now = 8000.0; gcdEnd = 8001.5; cdEnd[8198] = 8001.55; offGcd[2565] = true")
    assert answer(8198)
    lua.execute("now = 8000.75; BlizzardAPI.NoteCastGCD(2565)")
    assert answer(8198), "an off-GCD cast keeps the held yes (the step alone would say no here)"
    # A cooldown that starts again inside the same GCD (its answer was yes) drops the yes.
    lua.execute("now = 9000.0; gcdEnd = 9001.5; cdEnd[8198] = 9001.55")
    assert answer(8198), "held from the first read of this GCD"
    lua.execute("now = 9000.5; cdEnd[8198] = 9008.0")
    assert not answer(8198), "a restarted cooldown is not held ready"
    print("Ready by GCD end: one change of the answer per GCD at most")


if __name__ == "__main__":
    test_ready_by_gcd_end_holds()
    raise SystemExit(main())
