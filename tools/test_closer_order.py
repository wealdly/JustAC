# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Forever: a gap closer that only moves the player (Dash, Sprint) and an attack that already reaches.

- before a pull the attack leads (Faerie Fire in Cat Form) and the closer follows it; while the enemy
  it pulled runs in the closer is not offered. One that carries the player in (Feral Charge) leads;
- on an ordinary enemy Faerie Fire is held as a slow payoff, but is still the pull when the list's
  own attacks are out of reach (2026-12-25 capture);
- in stealth Faerie Fire is not offered as the opener, with or without Ravage learned.

Run: python tools/test_closer_order.py
"""
from test_forever_openers import ROOT, create_runtime
from test_form_press import QUEUE, function

FAERIE_FIRE, RIP, RAKE, SHRED, CLAW, RAVAGE = 770, 1079, 1822, 5221, 1082, 6785
SHIFTING_POWER, DASH, FERAL_CHARGE = 1322605, 1850, 1238122


def runtime():
    lua = create_runtime(real_gates=True)
    lua.execute(function(QUEUE, "function SpellQueue._StageGapCloser(b)"))
    lua.execute("""
        cachedAddon, gcSuppressScratch, syntheticProcs = {}, {}, {}
        lands, ordinary = { [1238122] = true }, true
        -- The real hold for a slow payoff, on an ordinary enemy unless ordinary is false.
        function SpellDB.IsDelayedPayoff(id) return id == 770 or id == 603 end
        BlizzardAPI.IsTargetBoss = function() return not ordinary end
        function SpellDB.LandsAtTarget(id) return lands[id] == true end
        function UnitExists(unit)
            if unit == "targettarget" then return victim ~= nil end
            return true
        end
        BlizzardAPI.SafeUnitIsUnit = function(a, z, default)
            if victim == "unreadable" then return default end
            return victim == "player"
        end
        -- One build at `clock`. o: reach (Faerie Fire's range), near, combat, stealth, closer, icons, down (Faerie
        -- Fire is on the target), ravage, custom, exact.
        function run(clock, o)
            local custom, tree = o.custom == true, o.bear and "feral_bear" or "feral"
            Reset()
            specKey, entries = "DRUID_F", classes.DRUID_F[tree].st
            pool = { 1322605, 770, 1079, 1822, 5221, 1082 }
            if o.bear then
                pool, talents[407995], talents[1328617] = { 5229, 770, 407995, 1328617, 6807 }, true, true
            end
            if o.ravage then pool[#pool + 1] = 6785 end
            C_Spell.IsSpellHarmful = function(id) return id ~= 1322605 and id ~= 5229 end
            stealthed, buffs, castTimes = o.stealth == true, { [5215] = o.stealth }, {}
            for _, id in ipairs({ 1079, 1822, 5221, 1082, 6785, 407995, 1328617, 6807 }) do ranges[id] = o.near == true end
            ranges[770] = o.reach ~= false
            cooldown[1322605] = not o.power
            cooldown[770] = o.down == true
            SpellQueue.PowerGateThreshold = function() return 50, 3 end
            BlizzardAPI.IsUnitPowerBelow = function() return o.power == true end
            unusable[1079], unusable[6785] = true, not o.stealth
            SpellQueue._rotationIsCustom = custom
            victim = o.victim
            b.inCombat, b.now, b.maxIcons, b.leadMode = o.combat == true, clock, o.icons or 4, "mylist"
            b.contextOrder = o.exact and "off" or "simc"
            b.ctxOutOfMelee = not o.near
            b.ctxTargetWorthwhile = not ordinary
            IsSpenderSpell = function(id) return o.broke == true and id ~= 770 and id ~= 5229 end
            if o.broke then for _, id in ipairs({ 1079, 1822, 5221, 1082, 407995, 1328617, 6807 }) do starved[id] = true end end
            SpellQueue._lowValueTarget = o.value
            if o.nogate then entries = { { id = 770, gates = {} }, { id = 1082, gates = {} } } end
            if o.nuke then
                -- A list with a ranged attack of its own, and Faerie Fire's hold.
                -- Immolate and Shadow Bolt out of reach, Corruption in it (a talent's extra range).
                pool = { 348, 172, 686, 770 }
                entries = { { id = 770, gates = {} }, { id = 348, gates = {} }, { id = 172, gates = {} }, { id = 686, gates = {} } }
                ranges[348], ranges[172], ranges[686] = false, true, false
            end
            cachedGapCloserEngine = {
                GetGapCloserSpell = function() return o.closer end,
                IsGapCloserSpell = function(_, id) return id == 1850 or id == 1238122 end,
                MarkGapCloserSpellIDs = function() end,
            }
            SpellQueue._StageGapCloser(b)
            b.spellCount = #Build()
            SpellQueue._StageReachingPull(b)
            assert(b.spellCount == #b.recommendedSpells and b.spellCount <= (o.icons or 4), "queue size")
            return table.concat(b.recommendedSpells, " ")
        end
    """)

    def queue(clock, **o):
        text = lua.globals().run(clock, lua.table_from(o))
        return [int(x) for x in text.split()]
    return lua, queue


def check_pull():
    lua, queue = runtime()
    assert queue(100, closer=DASH)[:2] == [FAERIE_FIRE, DASH], "the attack that reaches pulls"
    assert queue(101, closer=DASH, power=True)[:2] == [FAERIE_FIRE, DASH], "also with a self buff ready"
    assert queue(102, closer=DASH, icons=1) == [FAERIE_FIRE], "one icon shows the pull"
    assert queue(103, closer=FERAL_CHARGE)[0] == FERAL_CHARGE, "a closer that carries you in leads"
    assert queue(120, closer=DASH, reach=False)[0] == DASH, "nothing reaches: the closer leads"
    assert queue(121, closer=DASH, stealth=True, ravage=True)[0] == DASH, "sneaking up: the closer leads"
    assert queue(122, closer=DASH, custom=True)[0] == DASH, "a custom list keeps its order"
    assert queue(123, closer=DASH, exact=True)[0] == DASH, "so does an exact one"


def check_held():
    lua, queue = runtime()
    assert queue(100)[0] == FAERIE_FIRE, "the capture: Claw out of reach, Faerie Fire is the pull"
    assert queue(101, icons=1) == [FAERIE_FIRE], "also with one icon"
    assert queue(102, near=True)[0] == RAKE, "in melee it is held as before"
    assert queue(103, combat=True, victim="player")[0] != FAERIE_FIRE, "and in a fight"
    assert queue(104, reach=False)[0] == RAKE, "beyond its range the walk-in cue stands"
    assert queue(105, value="others")[0] == CLAW, "not on an enemy someone else tagged"
    assert queue(105, value="others", nogate=True)[0] == CLAW, "whatever the entry's own conditions"
    assert queue(105, value="untagged")[0] == FAERIE_FIRE, "an enemy nobody fights yet is a pull"
    assert lua.eval("sunkSet[770]") is None, "drawn and forecast as a press for now, not a wait"
    assert FAERIE_FIRE not in queue(106, nuke=True)[:3], "an attack further down reaches: nothing held is needed"
    assert queue(106, nuke=True, closer=DASH)[:3] == [348, 172, DASH], "and the closer waits behind that attack"
    assert FAERIE_FIRE not in queue(106, near=True, broke=True)[:1], "in melee, short of energy: still held"
    # A bear before a pull has no rage: every attack it has is a wait, near or far.
    for bear, broke in ((True, True), (True, False), (False, True)):
        assert queue(108, bear=bear, broke=broke)[0] == FAERIE_FIRE, ("the pull", bear, broke)
        assert queue(108, bear=bear, broke=broke, closer=DASH)[:2] == [FAERIE_FIRE, DASH], (bear, broke)
        assert queue(108, bear=bear, broke=broke, near=True)[0] != FAERIE_FIRE, ("held in melee", bear, broke)
        assert queue(108, bear=bear, broke=broke, closer=FERAL_CHARGE)[0] == FERAL_CHARGE, (bear, broke)
    assert len(queue(107)) == len(set(queue(107))), "shown once"
    lua.execute("ordinary = false")
    assert queue(110, near=True)[0] == FAERIE_FIRE, "on a boss it goes out at once, as before"
    assert queue(120, closer=DASH, combat=True, victim="party1")[:2] == [DASH, FAERIE_FIRE], "in a fight Dash leads"


def check_run_in():
    lua, queue = runtime()
    lua.execute("""
        clock, fighting, melee = 100, false, { [1082] = true, [1822] = true }
        function GetTime() return clock end
        function InCombatLockdown() return fighting end
        SpellQueue._IsMeleeReach = function(id) return melee[id] == true end
        function Cast(id, at) clock = at; SpellQueue.NotePlayerCast(id, false) end
    """)
    cast = lua.globals().Cast

    def run_in(clock, **o):
        """The queue in the run-in, with a closer on offer and without: the closer must change nothing."""
        o = dict(dict(down=True, combat=True, victim="player"), **o)
        return queue(clock, closer=DASH, **o), queue(clock, **o)

    assert queue(99, closer=DASH)[:2] == [FAERIE_FIRE, DASH]
    assert queue(99.5, closer=DASH, stealth=True)[0] == DASH, "shown but not cast: no run-in"
    cast(FAERIE_FIRE, 100)
    for at, o in ((100.3, dict(combat=False, victim=None)), (101, {}), (101, dict(victim="unreadable")), (103, dict(icons=1))):
        offered, without = run_in(at, **o)
        assert offered == without and DASH not in offered, ("it runs to the player", at, o, offered, without)
    assert run_in(101, victim="party1")[0][0] == DASH, "it runs to someone else"
    assert run_in(104.5)[0][0] == DASH, "still away: chase it"
    cast(FAERIE_FIRE, 200)
    lua.execute("clock = 200.02; SpellQueue._ClearRunIn()")
    assert DASH not in run_in(201)[0], "a macro that casts and targets in one press"
    lua.execute("clock = 201; SpellQueue._ClearRunIn()")
    assert run_in(201.5)[0][0] == DASH, "another target"
    for spell, fight in ((CLAW, "false"), (FERAL_CHARGE, "false"), (FAERIE_FIRE, "true")):
        lua.execute("clock = 299; SpellQueue._ClearRunIn(); fighting = " + fight)
        cast(spell, 300)
        assert run_in(301)[0][0] == DASH, ("not a pull from range", spell, fight)
    assert "SpellQueue._ClearRunIn" in function(QUEUE, "function SpellQueue.OnTargetChanged()")
    build = QUEUE[QUEUE.index("SpellQueue._StageTail(b)  "):]
    assert build.index("_StageReachingPull(b)") < build.index("_StageOnTheMove(b)"), "right after the list"


def check_stealth():
    _, queue = runtime()
    for ravage in (False, True):
        for near in (False, True):
            lead = queue(100, stealth=True, ravage=ravage, near=near)[0]
            assert lead == (RAVAGE if ravage else RAKE), ("stealth keeps the opener", ravage, near, lead)
    assert queue(100, stealth=True, ravage=True, near=True, power=True)[0] == RAVAGE, "a self buff waits too"
    assert queue(101)[0] == FAERIE_FIRE, "out of stealth it pulls"


if __name__ == "__main__":
    check_pull()
    check_held()
    check_run_in()
    check_stealth()
    print("closer order: a reaching attack pulls before Dash, no Dash while the enemy runs in, stealth keeps its opener")
