# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Forever: attacks from behind (Shred, Backstab) have to be proven before they lead.

The client gives no facing, and a target that stops attacking you may still face you. Until such an
attack lands on this target the one from the front leads, and the one from behind stands second,
tagged "flank" (SpellQueue._StageFlank, _behindTarget).

Run: python tools/test_flank.py
"""
from test_forever_openers import ROOT, create_runtime

SHRED, CLAW, RAKE, BACKSTAB, SINISTER, GARROTE = 5221, 1082, 1822, 53, 1752, 703
NOT_BEHIND = "Vous devez être derrière la cible."


def runtime():
    lua = create_runtime(real_gates=True)
    lua.globals().SPELL_FAILED_NOT_BEHIND = NOT_BEHIND
    lua.execute("""
        C_SpellBook = C_SpellBook or {}
        C_SpellBook.IsSpellKnown = function(id) return talents[id] == true end
        function start(setup)
            Reset(); SpellQueue._behindTarget = nil
            specKey, b.inCombat = "DRUID_F", true
            pool, entries = {5221, 1082}, {{id=5221}, {id=1082}}
            assert(load and load(setup) or loadstring(setup))()
        end
        function again()
            b.recommendedSpells, b.addedSpellIDs, b.spellCount = {}, {}, 0
            b.flankID, b.flankRank = nil, nil
            sunkSet, unavailableTier = {}, {}
            SpellQueue._placedRank, SpellQueue._waitRank = {}, {}
            SpellQueue._cooldownRank, SpellQueue._procRank = {}, {}
            Build(); b.spellCount = #b.recommendedSpells
            SpellQueue._StageFlank(b)
            if waits then SpellQueue._StageForeverWait(b) end
            assert(#b.recommendedSpells == b.spellCount, "queue size")
            return table.concat(b.recommendedSpells, " "), SpellQueue._flankShown
        end
    """)
    return lua


def queue(lua, setup=None):
    if setup is not None:
        lua.globals().start(setup)
    text, tagged = lua.globals().again()
    return [int(x) for x in text.split()], tagged


def check_queue():
    lua = runtime()
    note, error = lua.eval("SpellQueue.NoteRearAttack"), lua.eval("SpellQueue.NoteErrorText")
    unproven, proven, facing = ([CLAW, SHRED], SHRED), ([SHRED, CLAW], None), ([CLAW], None)
    # The capture: the target turns from you to a friend, and you still stand in front of it.
    assert queue(lua, "targetingMe=true") == facing
    lua.execute("targetingMe=false")
    assert queue(lua) == unproven, "it stopped attacking you: no proof that you are behind it"
    assert lua.eval("SpellQueue.NeedsFlank(5221)") is True and lua.eval("SpellQueue.NeedsFlank(1082)") is False
    assert lua.eval("SpellQueue.NeedsFlank(nil)") is False
    note(CLAW)
    assert queue(lua) == unproven, "an attack from the front proves nothing"
    note(9830)
    assert queue(lua) == proven, "any rank of Shred landed: it leads, untagged"
    assert lua.eval("SpellQueue.NeedsFlank(5221)") is False
    assert error("Out of range.") is False and queue(lua) == proven
    assert error(NOT_BEHIND) is True and queue(lua) == unproven, "the game says you are not behind it"
    assert error(NOT_BEHIND) is False, "nothing left to change"
    note(SHRED)
    lua.execute("targetingMe=true")
    assert queue(lua) == facing
    lua.execute("targetingMe=false")
    assert queue(lua) == unproven, "it looked at you: proof is needed again"
    note(SHRED)
    lua.execute("SpellQueue.NoteFightEnded()")
    assert queue(lua) == unproven, "a new fight"
    assert queue(lua, "targetingMe=nil") == unproven, "unreadable: neither hidden nor leading"
    assert queue(lua, "targetingMe=false; targetOfTarget=false") == facing, "no target yet: it will turn to you"


def check_exemptions():
    lua = runtime()
    note = lua.eval("SpellQueue.NoteRearAttack")
    assert queue(lua, "buffs[1213171]=true") == ([SHRED, CLAW], None), "the set bonus needs no position"
    note(SHRED)
    lua.execute("buffs[1213171]=nil")
    assert queue(lua) == ([CLAW, SHRED], SHRED), "and a Shred under it proves none"
    garrote = "pool={703,1752}; entries={{id=703},{id=1752}}; "
    assert queue(lua, garrote + "talents[14082]=true") == ([GARROTE, SINISTER], None)
    note(GARROTE)
    lua.execute("talents[14082]=nil")
    assert queue(lua) == ([SINISTER, GARROTE], GARROTE)
    assert queue(lua, "stealthed=true") == ([SHRED, CLAW], None), "openers from stealth are unchanged"
    assert queue(lua, "forever=false") == ([SHRED, CLAW], None), "Retail is unchanged"


def check_place():
    lua = runtime()
    three = "pool={1822,5221,1082}; entries={{id=1822},{id=5221},{id=1082}}; "
    assert queue(lua, three) == ([RAKE, CLAW], None), "behind a better press there is nothing to move for yet"
    lua.execute("cooldown[1822]=true")
    assert queue(lua) == ([CLAW, SHRED, RAKE], SHRED), "then it is second, ahead of the waits"
    assert queue(lua, "entries={{id=1082},{id=5221}}") == ([CLAW], None), "not where the list ranks it lower"
    # Energy comes and goes with every press; the tag must not.
    assert queue(lua, "IsSpenderSpell=function() return true end; starved[5221]=true") == ([CLAW, SHRED], SHRED)
    lua.execute("starved[1082]=true")
    assert queue(lua) == ([CLAW, SHRED], SHRED), "nor while both wait on energy"
    lua.execute("IsSpenderSpell=function() return false end")
    assert queue(lua, "b.maxIcons=1") == ([CLAW], None), "one icon is the press for now"
    assert queue(lua, "locked[5221]=true") == ([CLAW], None), "not one that cannot be cast anyway"
    points = "entries={{id=5221,gates={{t='resource',res='combo_points',op='>=',n=5}}},{id=1082}}; points="
    assert queue(lua, points + "0") == ([CLAW], None), "nor one whose own condition does not hold"
    assert queue(lua, points + "5") == ([CLAW, SHRED], SHRED)
    assert queue(lua, "procs[5221]=true") == ([CLAW, SHRED], SHRED), "a proc proves no position"
    # Walking up to a friend's target: the pull cue's lift is not a list rank.
    assert queue(lua, """b.inCombat=false; ranges[5221], ranges[1082] = false, false
        C_Spell.IsSpellHarmful=function() return true end""") == ([CLAW, SHRED], SHRED)
    # The player's own order and settings stand.
    for own in ("SpellQueue._rotationIsCustom=true", "b.contextOrder='off'", "b.sinkCooldowns=false"):
        assert queue(lua, own) == ([SHRED, CLAW], None), own


def check_stages():
    lua = runtime()
    wait = lua.eval("SpellQueue.WAIT_SENTINEL")
    broke = "IsSpenderSpell=function() return true end; starved[5221], starved[1082] = true, true"
    lua.execute("waits = true")
    assert queue(lua, broke) == ([wait, CLAW, SHRED], SHRED), "nothing to press: WAIT still leads"
    lua.execute("starved[1082] = false")
    assert queue(lua) == ([CLAW, SHRED], SHRED)
    lua.execute("waits = false; IsSpenderSpell=function() return false end")
    # Procs: the tag goes on the attack that would lead from behind.
    assert queue(lua, "procs[1082], procs[5221] = true, true") == ([CLAW, SHRED], SHRED), "Clearcasting lights both"
    assert queue(lua, "procs[1082] = true") == ([CLAW], None), "a proc on Claw alone leads from behind too"
    three = "pool={1822,5221,1082}; entries={{id=1822},{id=5221},{id=1082}}; "
    assert queue(lua, three + "procs[5221] = true") == ([RAKE, SHRED, CLAW], SHRED), "lit, it would lead over Rake"
    # Always Show keeps it in the queue, tagged or not, once.
    lua.execute("pinnedAlwaysShow = {}")
    pin = "pinnedAlwaysShow[5221] = true"
    assert queue(lua, three + pin) == ([RAKE, CLAW, SHRED], None)
    assert queue(lua, pin) == ([CLAW, SHRED], SHRED)
    assert queue(lua, pin + "; targetingMe = true") == ([CLAW, SHRED], None)
    # /jac why and the cues ask the build's own question.
    for own, blocked in (("", True), ("SpellQueue._rotationIsCustom=true", False), ("b.contextOrder='off'", False)):
        queue(lua, own)
        assert lua.eval("SpellQueue.IsUnusableNonResource(5221)") is blocked, own


def check_wiring():
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    assert 'UI_ERROR_MESSAGE             = "OnErrorMessage"' in core
    assert 'uf:RegisterEvent("UI_ERROR_MESSAGE")' in core
    cast = core[core.index("function JustAC:OnSpellcastSucceeded("):]
    assert "SpellQueue.NoteRearAttack(spellID)" in cast[:cast.index("\nend")]
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    changed = source[source.index("function SpellQueue.OnTargetChanged()"):]
    assert "SpellQueue._behindTarget = nil" in changed[:changed.index("\nend")]
    assert source.index("SpellQueue._StageNextPress(b) ") < source.index("SpellQueue._StageFlank(b) ")


if __name__ == "__main__":
    check_queue()
    check_exemptions()
    check_place()
    check_stages()
    check_wiring()
    print("flank: proof of position, exemptions, place and wiring passed")
