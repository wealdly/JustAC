# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""A target that holds its range (Forever): once a lone target casts, or keeps hitting the player
from out of melee, a slowing filler (Frostbolt) gives its place to a stronger attack that does not
slow (Fireball) and that the tree names but the list does not rank here (no entry, or one its
"known" condition bars for good). No evidence, a target in melee, or a list that ranks both keeps
the list's order. Loads the real functions from SpellQueueForever.lua.

Run: python tools/test_ranged_filler.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
FROSTBOLT, FIREBALL = 116, 133


def main():
    source = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    start = source.index("local HOLD_RANGE_AFTER = 3")
    end = source.index("-- A next-swing attack (Heroic Strike) costs no global cooldown")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        secret = {}
        guid, within, casting, hit = "Creature-A", false, false, false
        listed, hits, cycles = {}, { [116] = 300, [133] = 450, [5143] = 380 }, { [116] = 2.5, [133] = 3, [5143] = 5 }
        sunkSet, lastCtx = {}, {}
        function UnitGUID() return guid end
        -- Forever keeps an enemy's cast name secret; the cast events are plain.
        function UnitCastingInfo() if casting then return secret end end
        function UnitChannelInfo() return nil end
        tanking = true   -- the target is attacking the player
        function UnitDetailedThreatSituation()
            if tanking == "error" then error("denied") end
            return tanking
        end
        BlizzardAPI = {
            IsForever = function() return true end,
            GetTargetCastInterruptState = function() return casting, true, false end,
            IsSecretValue = function(v) return rawequal(v, secret) end,
            GetDisplaySpellID = function(id) return id end,
            GetDirectSpellHit = function(id) return hits[id] end,
            GetSpellCycleSeconds = function(id) return cycles[id] end,
            AbilityInRange = function() return true end,
            IsSpellUsable = function() return true, false end,
        }
        SpellDB = {
            IsTargetWithin = function() return within end,
            IsSlowingAttack = function(id) return id == 116 end,
        }
        RotationImport = { GetEntry = function(id) return listed[id] end }
        SpellQueue = {
            IsSpellBlacklisted = function() return false end,
            _BeingHit = function() return hit end,
            _IsLeftOut = function(id) return leftOut == id end,
        }
        function PushbackRead(fn, ...) return fn(...) end
        function PushbackReady() return true end
        function PassesRotationFilters() return true end
        function HeldByUserHold() return false end
        function PlaceQueueSpell(b, id, at)
            local q = b.recommendedSpells
            b.spellCount = math.min(b.spellCount + 1, b.maxIcons)
            for i = b.spellCount, at + 1, -1 do q[i] = q[i - 1] end
            q[at] = id
        end
    """ + source[start:end] + """
        function Build(now, enemies)
            local b = { inCombat = true, now = now, ctxEnemies = enemies or 1, spellCount = 3, maxIcons = 4,
                        recommendedSpells = { 116, 5143, 6603 }, profile = {}, blacklist = {} }
            SpellQueue._StageRangedFiller(b, { 116, 5143, 133 })
            return b.recommendedSpells[1], b.recommendedSpells[2], lastCtx.holdsRange
        end
    """)
    build = lua.eval("Build")

    first, _, holds = build(0)
    assert first == FROSTBOLT and holds is False, "no evidence yet: the list's Frostbolt"
    lua.execute("hit = true")
    first, _, holds = build(1)
    assert first == FROSTBOLT and holds is False, "hit too early: could be the pull"
    first, second, holds = build(4)
    assert (first, second, holds) == (FIREBALL, FROSTBOLT, True), "a lone target hitting from range: Fireball"
    lua.execute("hit = false")
    first, _, _ = build(5)
    assert first == FIREBALL, "the verdict holds for this target"
    lua.execute("within = true")
    first, _, holds = build(6)
    assert first == FROSTBOLT and holds is False, "it reached melee: back to the list"
    lua.execute("within, guid, casting = false, 'Creature-B', true")
    first, _, _ = build(7)
    assert first == FIREBALL, "a new target casting from range"
    for value, why in (("false", "another mob is hitting the player"),
                       ("nil", "the target has not engaged the player"),
                       ("secret", "an unreadable threat read proves nothing")):
        lua.execute(f"guid, casting, hit, tanking = 'Threat-{value}', false, true, {value}")
        build(60)
        first, _, holds = build(64)
        assert first == FROSTBOLT and holds is False, why
    lua.execute("tanking = true")
    lua.execute("guid, casting, hit = 'Creature-C', false, true")
    first, _, _ = build(20, 2)
    assert first == FROSTBOLT, "being hit in a pack proves nothing about this target"
    lua.execute("guid, casting, listed[133] = 'Creature-D', true, {}")
    first, _, _ = build(30)
    assert first == FROSTBOLT, "a list that names Fireball keeps its own order"
    # Named, but barred for good by its own "known" condition (the Frost list's Fireball once
    # Frostbolt is learned): the list does not rank it, so it may take the slow filler's place.
    lua.execute("RotationImport.IsBarredByKnown = function(rec) return rec == listed[133] end; guid = 'Creature-D2'")
    first, second, _ = build(34)
    assert (first, second) == (FIREBALL, FROSTBOLT), "an entry its known condition bars is not ranked by the list"
    lua.execute("RotationImport.IsLeftOut = function(id) return id == 133 end; guid = 'Creature-D3'")
    first, _, _ = build(38)
    assert first == FROSTBOLT, "a spell the tree drops on purpose stays dropped"
    lua.execute("RotationImport.IsLeftOut = nil; guid = 'Creature-D4'")
    lua.execute("RotationImport.IsNamed = function(id) return id ~= 133 end")
    first, _, _ = build(42)
    assert first == FROSTBOLT, "the list stays closed: a spell the tree names nowhere is never chosen"
    lua.execute("RotationImport.IsNamed, RotationImport.IsBarredByKnown = nil, nil")
    lua.execute("listed[133] = nil; hits[133] = 200; guid = 'Creature-E'")
    first, _, _ = build(40)
    assert first == FROSTBOLT, "nothing stronger: Frostbolt stays"
    # "Exactly as written" keeps the list's order; a running weapon's wait is not undone by a
    # swap that does not beat the weapon.
    lua.execute("hits[133] = 450; casting = true; guid = 'Creature-O'")
    lua.execute("""
        function BuildWith(now, fields)
            local b = { inCombat = true, now = now, ctxEnemies = 1, spellCount = 3, maxIcons = 4,
                        recommendedSpells = { 116, 5143, 6603 }, profile = {}, blacklist = {} }
            for k, v in pairs(fields) do b[k] = v end
            SpellQueue._StageRangedFiller(b, { 116, 5143, 133 })
            return b.recommendedSpells[1]
        end
        beats = false
        SpellQueue._SpellBeatsWeapon = function() return beats end
    """)
    build_with = lua.eval("BuildWith")
    assert build_with(60, lua.table_from({"contextOrder": "off"})) == FROSTBOLT, "exact order: no swap"
    lua.execute("guid = 'Creature-P'")
    build_with(70, lua.table())
    wait_fields = lua.table_from({"toggleLeadWait": True, "toggleLeadNext": FROSTBOLT})
    assert build_with(74, wait_fields) == FROSTBOLT, "a running weapon's wait: the swap must beat the weapon"
    lua.execute("beats = true")
    assert build_with(75, wait_fields) == FIREBALL, "one that beats the weapon may still take the place"
    lua.execute("beats = false")
    lua.execute("hits[133] = 450; casting = false; guid = 'Creature-F'")
    first, _, holds = build(50)
    assert first == FROSTBOLT and holds is False, "no cast and no hit is no evidence"
    print("Ranged filler: a target holding range swaps a slowing filler for a stronger one")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
