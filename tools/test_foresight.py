# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The queue's predictions (SpellQueueForever.lua, "What is about to happen"), run outside the
# game against the real text: when the enemy's next swing is due, when the target reaches
# melee, when it dies, and that each prediction is scored against what then happened; then the
# window test built on the first two (would a cast started at the next press be hit before it
# finishes). The death estimate and the time-left band are shadow only.
#
# Run: python tools/test_foresight.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    text = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    body = text[text.index("-- What is about to happen:"):text.index("-- End of what is about to happen.")]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now, guid, within, live, forever = 0, "Creature-A", nil, true, true
        function GetTime() return now end
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        function UnitGUID() return guid end
        function IsLiveAttackableTarget() return live end
        BlizzardAPI = { IsForever = function() return forever end, IsSecretValue = function() return false end }
        SpellDB = { GetTargetDistanceBounds = function() return within end }
        SpellQueue, lastCtx = {}, {}
        -- The death estimate is tracked only while a diagnostic capture runs.
        DebugCommands = { _diagnosticSession = {} }
        function LibStub() return DebugCommands end
        -- The hit memory the window test falls back on (the real one is tested elsewhere).
        beingHit, gcdLeft, onMe = false, 0, true
        Hits = { STEPS = { 1.0, 0.8, 0.6, 0.4 }, Rate = function() return beingHit and 1 or 0 end,
                 Expected = function(cast, rate) return rate > 0 and 0.5 or 0 end }
        SpellQueue._BeingHit = function() return beingHit end
        BlizzardAPI.GetGCDRemaining = function() return gcdLeft end
        BlizzardAPI.SafeUnitIsUnit = function() return onMe end
        health, dead = 100, false   -- the target's health; only "below a line" is ever asked
        BlizzardAPI.IsUnitHealthBelow = function(_, pct) if health == nil then return nil end return health < pct end
        function UnitIsDead() return dead end
    """ + body + """
        function WouldBeHit(at, cast) now = at; return SpellQueue._CastWouldBeHit(cast, at) end
        function Health(at, pct) now, health = at, pct; SpellQueue._TrackApproach({ now = at }) end
        function Death(at) return SpellQueue._TargetDeath(at) end
        function Left(at, b) now = at; b.now = at; return SpellQueue._TimeLeft(b, at) end
        function LeftText(at, pct, b) now, health = at, pct; b.now = at; SpellQueue._TrackApproach(b); return SpellQueue.DebugTimeLeft() end
        function Text() return SpellQueue.DebugForesight() end
        function Pushback(at, cast) now = at; return SpellQueue._ExpectedCastPushback(cast, at) end
        function Swing(at) now = at; SpellQueue.NoteEnemySwing() end
        function Next(at) return SpellQueue._NextEnemySwing(at) end
        function Track(at, yards) now, within = at, yards; SpellQueue._TrackApproach({ now = at }) end
        function Arrival(at) return SpellQueue._TargetArrival(at) end
    """)
    g = lua.globals()
    bad = []
    lua.execute("SpellQueue._FORESEE.MELEE = 5")   # round numbers below; the shipped reach is measured

    def check(ok, why):
        if not ok:
            bad.append(why)

    def near(a, b):
        return a is not None and abs(a - b) < 1e-6

    # The enemy's next swing: one gap gives a prediction, a second agreeing gap confirms it.
    g.Swing(10)
    check(g.Next(10.5) is None, "one swing: no gap, no prediction")
    g.Swing(12)
    left, basis = g.Next(12.5)
    check(near(left, 1.5) and basis == 1, "two swings: due one gap after the last, basis 1")
    g.Swing(14.1)
    left, basis = g.Next(14.1)
    check(near(left, 2.1) and basis == 2, "a second gap within a fifth of the first: basis 2")
    check("err=+0.10" in g.Text() and "errBasis=1" in g.Text(), "each swing scores the call before it: %s" % g.Text())
    check(g.Next(16.2 + 0.4) is not None and g.Next(16.2 + 0.6) is None,
          "half a second past due with no swing: unknown again")
    g.Swing(14.6)
    check(g.Next(14.7) is None, "a swing half a second after another is a second enemy: no prediction")
    g.Swing(20)
    check(g.Next(20) is None, "a long pause is not a swing timer")
    lua.execute("SpellQueue._ResetForesight()")
    g.Swing(30)
    g.Swing(32)
    g.Swing(34.4)
    text = g.Text()
    check("gap=2.40" in text and "basis=2" in text and "err=+0.40" in text and "errBasis=1" in text
          and "scored=1" in text, "the capture text carries the gap and the last score: %s" % text)

    # Arrival: two bracket crossings give a closing speed; the distance left over it is the call.
    lua.execute("SpellQueue._ResetForesight()")
    g.Track(100.0, 30)
    g.Track(100.1, 30)
    check(g.Arrival(100.1) is None, "no crossing yet")
    g.Track(100.2, 20)
    check(g.Arrival(100.2) is None, "one crossing: no speed")
    g.Track(100.3, 20)
    g.Track(100.4, 20)
    g.Track(100.5, 20)
    for i in range(1, 20):
        g.Track(100.5 + i * 0.1, 20)
    g.Track(102.7, 10)     # 10 yards in 2.5s: 4 yards a second, 5 yards to go
    check(near(g.Arrival(102.7), 1.25), "second crossing: (10 - 5) / 4 seconds to melee: %s" % g.Arrival(102.7))
    for i in range(1, 12):
        g.Track(102.7 + i * 0.1, 10)
    g.Track(103.9, 5)
    text = g.Text()
    check("speed=4.0" in text and "err=-0.05" in text and "lead=1.25" in text,
          "arrival is scored and its lead recorded: %s" % text)
    check(g.Arrival(104) is None, "arrived: nothing left to call")
    g.Swing(104.5)
    g.Track(104.5, 5)
    check("swingAfter=0.60" in g.Text(), "the first swing after arrival is timed: %s" % g.Text())

    # What must not produce a call.
    lua.execute("SpellQueue._ResetForesight()")
    g.Track(200.0, 30)
    g.Track(203.0, 20)     # builds paused: the crossing cannot be timed
    g.Track(203.1, 20)
    g.Track(203.4, 10)
    check(g.Arrival(203.4) is None, "samples too far apart to time the first crossing: no speed from it")
    lua.execute("SpellQueue._ResetForesight()")
    g.Track(300.0, 30)
    g.Track(300.1, 20)
    g.Track(300.4, 10)     # 10 yards in 0.3s: over 30 yards a second, not a walk
    check(g.Arrival(300.4) is None, "an implausible speed is no speed")
    lua.execute("SpellQueue._ResetForesight()")
    g.Track(400.0, 30)
    g.Track(400.3, 20)
    for i in range(1, 7):
        g.Track(400.3 + i * 0.3, 20)
    g.Track(402.3, 10)
    check(g.Arrival(402.3) is not None, "a plain approach")
    g.Track(402.4, 20)
    check(g.Arrival(402.4) is None, "it backed off: the call is dropped")
    lua.execute("guid = 'Creature-B'")
    g.Track(402.5, 10)
    check(g.Arrival(402.5) is None, "a new target starts from nothing")
    lua.execute("forever = false; guid = 'Creature-R'")
    g.Track(500, 30)
    g.Track(500.3, 20)
    g.Track(502.3, 10)
    check(g.Arrival(502.3) is None and "speed=none" in g.Text(), "Retail: nothing is tracked")

    # The window test. Nothing known: the recent-hit memory decides, as before.
    lua.execute("forever = true; guid = 'Creature-W'; SpellQueue._ResetForesight()")
    check(g.WouldBeHit(600, None) == (False, "recent"), "nothing known, not hit: no")
    lua.execute("beingHit = true")
    check(g.WouldBeHit(600, None) == (True, "recent"), "nothing known, hit lately: yes")
    seconds, why, hit = g.Pushback(600, 1.5)
    check(near(seconds, 0.5) and why == "recent" and hit is True, "and the old estimate prices it")
    check(g.Pushback(600, 0) == (0, "instant", False), "an instant is never pushed back")

    # The enemy's swing timer is known and slow (3.0s, last swing at 616): a cast that fits is free.
    g.Swing(610)
    g.Swing(613)
    g.Swing(616)
    check(g.WouldBeHit(616.1, 1.5) == (False, "swing"), "started right after a hit it lands before the next: no")
    hit, why = g.WouldBeHit(617.4, 1.5)
    seconds = g.Pushback(617.4, 1.5)[0]
    check(hit is True and why == "swing" and near(seconds, 1.0), "started late the next swing falls inside: one second")
    lua.execute("gcdLeft = 1.6")
    seconds = g.Pushback(616.5, 1.5)[0]    # the press starts at 618.1; the swing at 619 is 0.9s in
    check(near(seconds, 0.9), "the window starts when the global cooldown ends: %s" % seconds)
    lua.execute("gcdLeft = 0")
    # A cast the gap leaves no usable window to start is not the timer's business: the old rule.
    check(g.Pushback(616.1, 2.5)[1] == "recent", "3.0s gap, 2.5s cast: 0.2s to start it is no window")
    check(g.Pushback(616.1, 2.0)[1] == "swing", "a 2.0s cast has exactly the 0.7s it needs")
    # Due now and not yet seen: it lands early in a cast started now, never "free".
    check(g.WouldBeHit(619.0, 1.5) == (True, "swing"), "the swing is due this instant: hit")
    check(g.WouldBeHit(619.3, 1.5) == (True, "swing"), "0.3s late and not yet seen: still hit")
    check(g.WouldBeHit(619.6, 1.5) == (True, "recent"), "the timer went stale: back to the hit memory")
    lua.execute("SpellQueue._ResetForesight()")
    g.Swing(630)
    g.Swing(632.4)
    g.Swing(634.8)
    check(g.WouldBeHit(634.9, 1.5) == (True, "recent"),
          "a 2.4s swing leaves a 1.5s cast 0.6s: steady, as before, not a flicker after every swing")
    lua.execute("SpellQueue._ResetForesight()")

    # A target attacking the player is closing: priced as hit before its first hit lands.
    lua.execute("beingHit = false; SpellQueue._ResetForesight()")
    g.Track(700.0, 30)
    g.Track(700.3, 20)
    for i in range(1, 7):
        g.Track(700.3 + i * 0.3, 20)
    g.Track(702.3, 10)     # 5 yards a second, 5 to go: arrives 703.3, first swing from 704.05
    check(g.WouldBeHit(702.3, 1.0) == (False, "arrival"), "a cast that lands well before the first swing: no")
    check(g.WouldBeHit(702.3, 1.5) == (True, "arrival"), "one that would land 0.25s before it is within the margin")
    check(g.WouldBeHit(702.3, 2.5) == (True, "arrival"), "a longer one would still be going: yes")
    check(g.WouldBeHit(702.8, 1.5) == (True, "arrival"), "half a second on, the standard cast no longer fits")
    check(near(g.Pushback(703.2, 1.5)[0], 0.85), "priced by its progress when the swing lands: %s" % g.Pushback(703.2, 1.5)[0])
    lua.execute("onMe = false")
    check(g.WouldBeHit(702.81, 1.5) == (False, "recent"), "it is not attacking the player: no call")
    lua.execute("onMe = true")
    g.Track(703.3, 5)
    check(g.WouldBeHit(703.4, 1.5) == (True, "arrival"), "arrived and not yet swung: the first swing is due")
    check(g.WouldBeHit(705.4, 1.5) == (False, "recent"), "two seconds with no swing: it is not coming")
    lua.execute("SpellQueue._ResetForesight()")
    g.Track(800.0, 30)
    g.Track(800.3, 20)
    for i in range(1, 7):
        g.Track(800.3 + i * 0.3, 20)
    g.Track(802.3, 10)
    g.Track(803.3, 5)
    lua.execute("beingHit = true")
    g.Swing(804.2)
    check(g.WouldBeHit(804.3, 1.5) == (True, "recent"), "after its first swing the hit memory takes over")
    check("cast{hit=true by=recent}" in g.Text(), "the capture text carries the verdict: %s" % g.Text())

    # Arrived, the first swing overdue: it may land at any instant, so the cast is still at risk.
    lua.execute("beingHit = false; guid = 'Creature-X'; SpellQueue._ResetForesight()")
    g.Track(820.0, 30)
    g.Track(820.3, 20)
    for i in range(1, 7):
        g.Track(820.3 + i * 0.3, 20)
    g.Track(822.3, 10)
    g.Track(823.3, 5)
    check(g.WouldBeHit(824.2, 1.5) == (True, "arrival"), "0.9s after arrival with no swing yet: still due")
    check(near(g.Pushback(824.2, 1.5)[0], 1.0), "an overdue first swing is priced as a full push: %s" % g.Pushback(824.2, 1.5)[0])
    check(g.WouldBeHit(825.2, 1.5) == (True, "arrival"), "1.9s after: still due")
    check(g.WouldBeHit(825.4, 1.5) == (False, "recent"), "past the wait: given up")
    # A call that the window is clear never overrides a hit just taken from something else.
    lua.execute("guid = 'Creature-Y'; SpellQueue._ResetForesight()")
    g.Track(840.0, 30)
    g.Track(840.3, 20)
    for i in range(1, 7):
        g.Track(840.3 + i * 0.3, 20)
    g.Track(842.3, 10)
    check(g.WouldBeHit(842.3, 1.0) == (False, "arrival"), "the arrival leaves a short cast clear")
    lua.execute("beingHit = true")
    check(g.WouldBeHit(842.31, 1.0) == (True, "recent"), "but another enemy is hitting: the hit memory stands")
    # It backed off after swinging: the next approach is a fresh arrival, first swing and all.
    lua.execute("beingHit = false; guid = 'Creature-K'; SpellQueue._ResetForesight()")
    g.Track(850.0, 30)
    g.Track(850.3, 20)
    for i in range(1, 7):
        g.Track(850.3 + i * 0.3, 20)
    g.Track(852.3, 10)
    g.Track(853.3, 5)
    g.Swing(854.2)
    g.Track(854.5, 30)                           # kited out
    g.Track(854.8, 20)                           # and it comes again
    for i in range(1, 7):
        g.Track(854.8 + i * 0.3, 20)
    g.Track(856.8, 10)
    check(g.WouldBeHit(857.3, 2.5)[1] == "arrival", "a re-approach is called again: %s" % (g.WouldBeHit(857.3, 2.5),))
    # Swings a shield soaks push nothing: the swing timer prices nothing while that holds.
    lua.execute("beingHit = false; guid = 'Creature-Z'; SpellQueue._ResetForesight()")
    lua.execute("now = 860; SpellQueue.NoteEnemySwing(true); now = 863; SpellQueue.NoteEnemySwing(true)")
    lua.execute("now = 866; SpellQueue.NoteEnemySwing(true)")
    check(g.WouldBeHit(867.4, 1.5) == (False, "recent"), "absorbed swings: a cast is not charged")
    lua.execute("now = 869; SpellQueue.NoteEnemySwing(nil)")       # a miss under the shield
    check(g.WouldBeHit(870.4, 1.5) == (False, "recent"), "a miss says nothing about the shield: still not charged")
    lua.execute("beingHit = true; now = 872; SpellQueue.NoteEnemySwing(false)")
    check(g.WouldBeHit(873.4, 1.5) == (True, "swing"), "the shield broke: the timer counts again")
    # The margin: a cast must clear the next swing by the prediction's own error.
    check(g.WouldBeHit(873.3, 1.5) == (True, "swing"), "finishing 0.2s before the swing is not a fit")
    check(g.WouldBeHit(873.1, 1.5) == (False, "swing"), "finishing 0.4s before it is")

    # The target's death, from how fast it fell between two health lines.
    lua.execute("guid = 'Creature-D'; within = 30; live, dead = true, false; SpellQueue._ResetForesight()")
    for i in range(0, 11):
        g.Health(900 + i * 0.3, 90 - i * 4)      # 90 down to 50: not below the high line yet
    check(g.Death(903) is None, "above the lines: nothing to tell")
    g.Health(903.3, 48)                          # crossed the high line
    for i in range(1, 10):
        g.Health(903.3 + i * 0.3, 48 - i * 3)    # 45 down to 21
    check(g.Death(906) is None, "one line crossed: no rate yet")
    g.Health(906.3, 19)                          # low line 3.0s after the high one: 10% a second
    check(near(g.Death(906.3), 2.0), "the low line over that rate: two seconds left: %s" % g.Death(906.3))
    check(near(g.Death(907.3), 1.0), "and counting down")
    lua.execute("live, dead = false, true")
    g.Health(908.1, 0)
    text = g.Text()
    check("death{rate=10.0 lead=2.00 err=-0.20}" in text, "scored when the target is dead: %s" % text)
    check(g.Death(908.2) is None, "dead: nothing left to call")
    lua.execute("guid = 'Creature-E'; live, dead = true, false; SpellQueue._ResetForesight()")
    g.Health(950.0, 80)
    g.Health(950.3, 10)                          # one hit took it through both lines
    check(g.Death(950.3) is None, "both lines in one build give no rate")
    lua.execute("guid = 'Creature-F'; SpellQueue._ResetForesight()")
    g.Health(960.0, 60)
    g.Health(960.3, 45)
    g.Health(960.6, 30)
    g.Health(960.9, 15)
    check(g.Death(960.9) is not None, "a plain fall")
    g.Health(961.2, 25)
    check(g.Death(961.2) is None, "healed back over the line: the call is dropped")
    lua.execute("health = nil")
    g.Health(961.5, None)
    check(g.Death(961.5) is None, "an unreadable line tells nothing")
    lua.execute("guid = 'Creature-G'; DebugCommands._diagnosticSession = nil; SpellQueue._ResetForesight()")
    g.Health(970.0, 60)
    g.Health(970.3, 45)
    g.Health(970.6, 30)
    g.Health(970.9, 15)
    check(g.Death(970.9) is None, "no capture running: the estimate is not made at all")
    lua.execute("DebugCommands._diagnosticSession = {}")

    # Time left: one band from the best evidence there is (shadow only).
    lua.execute("guid = 'Creature-T'; within = 30; live, dead, health = true, false, 100; SpellQueue._ResetForesight()")
    lua.execute("lastCtx.fastSoloFight, lastCtx.shortGroupFight = nil, nil")
    check(g.Left(1000, lua.table()) == (None, None, "unknown"), "no evidence: unknown")
    lua.execute("lastCtx.fastSoloFight = true")
    check(g.Left(1000, lua.table()) == (4, 20, "fastSolo"), "a fast solo fight, not yet begun")
    low, high, why = g.Left(1000, lua.table_from({"targetFightAge": 6}))
    check((low, high, why) == (0, 14, "fastSolo"), "less the time already spent: %s" % ((low, high, why),))
    lua.execute("lastCtx.fastSoloFight = nil; lastCtx.shortGroupFight = true")
    check(g.Left(1000, lua.table()) == (0, 20, "shortGroup"), "a short group fight")
    lua.execute("lastCtx.shortGroupFight = nil")
    low, high, why = g.Left(1000, lua.table_from({"ctxTargetWorthwhile": True}))
    check(low == 20 and high == float("inf") and why == "worthwhile", "a target worth a slow payoff: long")
    # A health line and the time it took: half gone in 8s, so the rest takes 2-12s; a fifth left: at most 3s.
    b = lua.table_from({"targetFightAge": 8})
    g.LeftText(1000.0, 60, b)
    g.LeftText(1000.3, 45, b)
    low, high, why = g.Left(1000.3, b)
    check(near(low, 1.0) and near(high, 12.0) and why == "half", "below the high line: %s" % ((low, high, why),))
    lua.execute("guid = 'Creature-T2'")   # one hit through both lines: no rate, only the line
    g.LeftText(1000.5, 60, b)
    text = g.LeftText(1000.6, 15, b)
    low, high, why = g.Left(1000.6, b)
    check(near(low, 0) and near(high, 3.0) and why == "low", "below the low line: %s" % ((low, high, why),))
    check("left{low=<1.5 high=<6 by=low}" in text and "fits{cast=maybe mid=no long=no}" in text
          and "today{dying=nil" in text, "the capture text: band, what fits, today's verdicts: %s" % text)
    # The death estimate outranks the rest.
    lua.execute("guid = 'Creature-U'; SpellQueue._ResetForesight()")
    b = lua.table_from({"targetFightAge": 3, "ctxTargetWorthwhile": True})
    g.LeftText(1100.0, 60, b)
    g.LeftText(1100.3, 45, b)
    for i in range(1, 9):
        g.LeftText(1100.3 + i * 0.3, 45 - i * 3, b)
    g.LeftText(1103.0, 19, b)                    # 30% in 2.7s: two more seconds... 1.8
    low, high, why = g.Left(1103.0, b)
    check(why == "death" and near(low, 0.9) and near(high, 3.2), "the death estimate decides: %s" % ((low, high, why),))
    lua.execute("live = false")
    check(g.LeftText(1104, 0, b) is None, "no live target: nothing logged")

    for why in bad:
        print("  FAIL", why)
    print("foresight: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
