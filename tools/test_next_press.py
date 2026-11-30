# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Slot 2 forecasts the next press (SpellQueueForever.lua _StageNextPress): a spell waiting only
# on its cooldown that will be ready once the player can act again after slot 1 (any GCD now
# plus the longer of slot 1's cast and a GCD) and ranks above slot 2's choice takes slot 2.
# Both sides are compared on the walk's own sort keys (context bucket * 1000 + list rank, plus
# its penalties), the values the real walk stores, never the bare list index. A wait inserted
# into slot 1 afterwards (SpellQueue.lua _StageForeverWait) keeps the forecast in slot 2.
# Loads the real functions from SpellQueueForever.lua and SpellQueue.lua with stubs.
#
# Run: python tools/test_next_press.py
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
SMITE, MIND_BLAST, WAND, PAIN = 591, 8092, 5019, 594
WAIT = -999999999
# The walk's scale on Forever: the neutral context bucket (3) * 1000 + the list rank.
PAIN_RANK, BLAST_RANK, SMITE_RANK = 3001, 3002, 3003


def main():
    source = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    beats = source[source.index("function SpellQueue._SpellBeatsWeapon("):source.index("function SpellQueue._AddWeaponFiller(")]
    stage = source[source.index("local function FillerKey("):source.index("function SpellQueue._StageSwingPress(")]
    queue_source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    place_start = queue_source.index("local function PlaceQueueSpell(")
    place = queue_source[place_start:queue_source.index("\nend", place_start) + len("\nend")]
    wait_start = queue_source.index("function SpellQueue._StageForeverWait(")
    wait = queue_source[wait_start:queue_source.index("\nfunction SpellQueue._StageFinalize(", wait_start)]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        now = 100
        function GetTime() return now end
        cooldownLeft, castSeconds, ranks = {}, {}, {}
        gcdStart, gcdDuration = nil, nil
        forever, gamePick = true, false
        LEAD_BARRED_PENALTY = 100000
        BlizzardAPI = {
            IsForever = function() return forever end,
            HasGamePick = function() return gamePick end,
            CooldownEndsWithin = function(id, seconds)
                local left = cooldownLeft[id]
                if left == nil then return true end
                return left <= seconds
            end,
            GetGCDRemaining = function(at)
                if not (gcdStart and gcdDuration and gcdDuration > 0) then return 0 end
                return math.max(0, gcdStart + gcdDuration - (at or now))
            end,
            GetCastSeconds = function(id) return castSeconds[id] or 0 end,
            RunningAutoSwing = function() return nil end,
        }
        SpellDB = { NEXT_SWING_SPELLS = {} }
        function IsLiveAttackableTarget() return true end
        -- Shadow Word: Pain rank 2 (594) is rank 1 (589) of a chain; its condition is its own debuff missing.
        gates = { [594] = { { t = "debuff", id = 589, neg = true } } }
        RotationImport = {
            GetEntry = function(id) if ranks[id] then return { rank = ranks[id], gates = gates[id] } end end,
            RankBase = function(id) if id == 594 then return 589 end return id end,
        }
        SpellQueue = { _cooldownRank = {}, _placedRank = {}, _waitRank = {},
                       _weaponFillers = { ids = {}, ranks = {}, count = 0, dps = {}, manaPlenty = true },
                       _OneGCD = function() return 1.5 end, WAIT_SENTINEL = -999999999 }
        sunkSet, lastCtx = {}, {}
    """ + place + "\n" + beats + stage + wait + """
        function NewBuild(queue, setup)
            local b = { recommendedSpells = {}, spellCount = #queue, now = now, contextOrder = "simc",
                        simcCtx = "st", weaponFillerID = 5019, weaponFillerDPS = 10, maxIcons = 4 }
            for i, id in ipairs(queue) do b.recommendedSpells[i] = id end
            if setup then setup(b) end
            return b
        end
        function Forecast(queue, setup)
            local b = NewBuild(queue, setup)
            SpellQueue._StageNextPress(b)
            return b.recommendedSpells[1], b.recommendedSpells[2], b.recommendedSpells[3]
        end
        -- The forecast, then the wait stage, as the build runs them.
        function ForecastThenWait(queue, setup)
            local b = NewBuild(queue, setup)
            SpellQueue._StageNextPress(b)
            SpellQueue._StageForeverWait(b)
            return b.recommendedSpells[1], b.recommendedSpells[2], b.recommendedSpells[3], b.recommendedSpells[4]
        end
    """)
    g = lua.globals()

    def reset(extra=""):
        lua.execute("""
            cooldownLeft, castSeconds = {}, {}
            ranks = { [594] = 1, [8092] = 2, [591] = 3 }
            SpellQueue._cooldownRank, SpellQueue._placedRank, SpellQueue._waitRank = {}, {}, {}
            SpellQueue._weaponFillers = { ids = {}, ranks = {}, count = 0,
                                          dps = { [8092] = 25, [591] = 12 }, manaPlenty = true }
            SpellQueue._rotationIsCustom = false
            gcdStart, gcdDuration, forever, gamePick = nil, nil, true, false
            sunkSet = {}
            castSeconds[591] = 2.5
        """ + extra)

    blast = "SpellQueue._cooldownRank[8092] = %d;" % BLAST_RANK
    forecast = g.Forecast
    # Smite leads (2.5s cast), the wand shows second, Mind Blast waits on 2.0s of cooldown.
    reset(blast + "cooldownLeft[8092] = 2.0")
    assert forecast(lua.table(SMITE, WAND, MIND_BLAST)) == (SMITE, MIND_BLAST, WAND), \
        "Mind Blast ready by the end of Smite's cast is the next press"
    assert g.lastCtx.nextPressID == MIND_BLAST
    reset(blast + "cooldownLeft[8092] = 3.0")
    assert forecast(lua.table(SMITE, WAND, MIND_BLAST)) == (SMITE, WAND, MIND_BLAST), \
        "still cooling down after Smite: the wand stays second"
    # An instant lead with a GCD running: the next press comes after the GCD and one more.
    reset(blast + "cooldownLeft[8092] = 2.2; gcdStart, gcdDuration = 99.5, 1.5")
    assert forecast(lua.table(PAIN, WAND, MIND_BLAST)) == (PAIN, MIND_BLAST, WAND), \
        "1.0s of GCD left plus one more GCD reaches Mind Blast"
    # Against the wand the comparison's own rule holds: conserving mana, a cast must beat it by 20%.
    reset(blast + "cooldownLeft[8092] = 2.0;"
          "SpellQueue._weaponFillers.manaPlenty = false; SpellQueue._weaponFillers.dps[8092] = 11")
    assert forecast(lua.table(SMITE, WAND, MIND_BLAST)) == (SMITE, WAND, MIND_BLAST), \
        "a cast that would not beat the conserving wand does not take its place"

    # A listed spell in slot 2, with no weapon comparison running (a boss, a second enemy): both
    # sort in the normal bucket, so the walk's ranks decide.
    plain = lua.eval("function(b) b.weaponFillerID, b.weaponFillerDPS = nil, nil end")
    reset(blast + "cooldownLeft[8092] = 1.0; SpellQueue._placedRank[591] = %d" % SMITE_RANK)
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST), plain) == (PAIN, MIND_BLAST, SMITE), \
        "Mind Blast outranks the ready Smite in slot 2 and will be ready: it is the next press"
    assert g.lastCtx.nextPressID == MIND_BLAST
    reset(blast + "cooldownLeft[8092] = 1.0; SpellQueue._placedRank[594] = %d" % PAIN_RANK)
    assert forecast(lua.table(SMITE, PAIN, MIND_BLAST), plain) == (SMITE, PAIN, MIND_BLAST), \
        "Shadow Word: Pain outranks Mind Blast"
    # A wait that is lead-barred carries the walk's penalty: it will not sort ahead once ready.
    reset("SpellQueue._cooldownRank[8092] = %d; cooldownLeft[8092] = 1.0;"
          "SpellQueue._placedRank[591] = %d" % (100000 + BLAST_RANK, SMITE_RANK))
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST), plain) == (PAIN, SMITE, MIND_BLAST), \
        "a lead-barred wait does not take slot 2 from a spell the list can time"
    # Slot 2 waiting on its cost is ranked on the same scale.
    reset(blast + "cooldownLeft[8092] = 1.0; sunkSet[591] = 'resource'; SpellQueue._waitRank[591] = %d" % SMITE_RANK)
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST), plain) == (PAIN, MIND_BLAST, SMITE), \
        "a cooldown wait that outranks a cost wait in slot 2 is the next press"
    # An entry whose sort key the stage does not know (a proc, a wait on a condition) keeps slot 2;
    # an unlisted one gives way, as before.
    reset(blast + "cooldownLeft[8092] = 1.0")
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST), plain) == (PAIN, SMITE, MIND_BLAST), \
        "a proc in slot 2 sorts ahead of every ranked entry"
    reset(blast + "cooldownLeft[8092] = 1.0; ranks[591] = nil")
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST), plain) == (PAIN, MIND_BLAST, SMITE), \
        "an unlisted spell in slot 2 gives way"

    # With the weapon comparison running a comparable cast sorts in it once ready, after every
    # normal entry: it never takes slot 2 from one, whatever their ranks.
    reset(blast + "cooldownLeft[8092] = 1.0; SpellQueue._placedRank[594] = %d" % (PAIN_RANK + 10))
    assert forecast(lua.table(SMITE, PAIN, MIND_BLAST)) == (SMITE, PAIN, MIND_BLAST), \
        "the weapon comparison follows the normal entries"
    # Against another cast of the comparison, their scores there decide.
    smite_filler = ("SpellQueue._weaponFillers.ids, SpellQueue._weaponFillers.ranks, "
                    "SpellQueue._weaponFillers.count = {591}, {%d}, 1;" % SMITE_RANK)
    reset(blast + "cooldownLeft[8092] = 1.0;" + smite_filler)
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST)) == (PAIN, MIND_BLAST, SMITE), \
        "both beat the weapon: Mind Blast's rank puts it ahead of Smite"
    reset(blast + "cooldownLeft[8092] = 1.0;" + smite_filler
          + "SpellQueue._weaponFillers.manaPlenty = false; SpellQueue._weaponFillers.dps[8092] = 11")
    assert forecast(lua.table(PAIN, SMITE, MIND_BLAST)) == (PAIN, SMITE, MIND_BLAST), \
        "a cast that loses to the weapon sorts behind one that beats it"

    # Only waits held by their cooldown alone are forecast (a resource or condition wait is not).
    reset("cooldownLeft[8092] = 1.0")
    assert forecast(lua.table(SMITE, WAND, MIND_BLAST)) == (SMITE, WAND, MIND_BLAST), \
        "a wait not held only by its cooldown stays"
    # Untouched: custom lists, exact order, retail (the only client with a game pick), a
    # waiting lead.
    for setup, why in (("SpellQueue._rotationIsCustom = true", "custom list"),
                       ("forever = false", "retail"),
                       ("sunkSet[591] = true", "slot 1 itself waits")):
        reset(blast + "cooldownLeft[8092] = 2.0;" + setup)
        assert forecast(lua.table(SMITE, WAND, MIND_BLAST)) == (SMITE, WAND, MIND_BLAST), why
    reset(blast + "cooldownLeft[8092] = 2.0")
    off = lua.eval("function(b) b.contextOrder = 'off' end")
    assert forecast(lua.table(SMITE, WAND, MIND_BLAST), off) == (SMITE, WAND, MIND_BLAST), "exact order"

    # Closing on the target with another enemy engaged: slot 2 names the opener on a fresh target.
    closing = lua.eval("function(b) b.inCombat = true; b.ctxExecute = true; b.ctxEnemies = 2 end")
    reset()
    assert forecast(lua.table(SMITE, MIND_BLAST, PAIN), closing) == (SMITE, PAIN, MIND_BLAST), \
        "the next target's Shadow Word: Pain shows second"
    assert g.lastCtx.nextPressID == PAIN
    one = lua.eval("function(b) b.inCombat = true; b.ctxExecute = true; b.ctxEnemies = 1 end")
    reset()
    assert forecast(lua.table(SMITE, MIND_BLAST, PAIN), one)[1] == MIND_BLAST, "no other enemy: no next-target forecast"
    notExec = lua.eval("function(b) b.inCombat = true; b.ctxExecute = false; b.ctxEnemies = 3 end")
    reset()
    assert forecast(lua.table(SMITE, MIND_BLAST, PAIN), notExec)[1] == MIND_BLAST, "not closing: no next-target forecast"
    lua.execute("gates[594] = nil")
    reset()
    assert forecast(lua.table(SMITE, MIND_BLAST, PAIN), closing)[1] == MIND_BLAST, "no debuff opener on the list: unchanged"
    lua.execute("gates[594] = { { t = 'debuff', id = 589, neg = true } }")

    # The wait stage runs after the forecast and takes slot 1: the forecast keeps slot 2.
    both = g.ForecastThenWait
    # Nothing pressable (every entry waits) while closing on the target with another enemy engaged.
    all_wait = "sunkSet[591], sunkSet[8092], sunkSet[594] = true, true, true"
    waiting = lua.eval("""function(b)
        b.inCombat, b.ctxExecute, b.ctxEnemies, b.foreverWaitEligible = true, true, 2, true
    end""")
    reset(all_wait)
    assert both(lua.table(SMITE, MIND_BLAST, PAIN), waiting) == (WAIT, PAIN, SMITE, MIND_BLAST), \
        "the next target's opener stays second behind the wait"
    two_icons = lua.eval("""function(b)
        b.inCombat, b.ctxExecute, b.ctxEnemies, b.foreverWaitEligible, b.maxIcons = true, true, 2, true, 2
    end""")
    reset(all_wait)
    assert both(lua.table(SMITE, PAIN), two_icons)[:2] == (WAIT, PAIN), "two icons: the wait and the opener"
    not_closing = lua.eval("""function(b)
        b.inCombat, b.ctxExecute, b.ctxEnemies, b.foreverWaitEligible = true, false, 2, true
    end""")
    reset(all_wait)
    assert both(lua.table(SMITE, MIND_BLAST, PAIN), not_closing) == (WAIT, SMITE, MIND_BLAST, PAIN), \
        "no forecast: the waits keep their order behind the wait"
    # The running weapon led and left the queue (one enemy): the wait takes slot 1 ahead of the
    # spell that would lead without the weapon. A forecast that beats the weapon is the next
    # press and keeps slot 2; one that would lose to it follows the spell it was judged against.
    wanding = lua.eval("""function(b)
        b.inCombat, b.ctxEnemies, b.toggleLeadWait, b.toggleLeadNext = true, 1, true, b.recommendedSpells[1]
    end""")
    attack = 6603
    lua.execute("AttackSecond = function() ranks[6603] = nil end")
    reset(blast + "cooldownLeft[8092] = 2.0; AttackSecond()")
    assert both(lua.table(SMITE, attack, MIND_BLAST), wanding) == (WAIT, MIND_BLAST, SMITE, attack), \
        "Mind Blast, ready after the cast and ahead of the wand, is the press after the wait"
    reset(blast + "cooldownLeft[8092] = 2.0; AttackSecond();"
          "SpellQueue._weaponFillers.manaPlenty = false; SpellQueue._weaponFillers.dps[8092] = 11")
    assert both(lua.table(SMITE, attack, MIND_BLAST), wanding) == (WAIT, SMITE, MIND_BLAST, attack), \
        "a forecast the wand still beats stays behind the would-be lead"
    reset(blast + "cooldownLeft[8092] = 3.0; AttackSecond()")
    assert both(lua.table(SMITE, attack, MIND_BLAST), wanding) == (WAIT, SMITE, attack, MIND_BLAST), \
        "no forecast: the would-be lead follows the wait"
    print("Next press: cast and GCD horizon, weapon rule, one rank scale, cooldown-only waits, "
          "closing forecast, forecast behind a wait and untouched modes passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
