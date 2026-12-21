-- SPDX-License-Identifier: GPL-3.0-or-later
-- Copyright (C) 2024-2026 wealdly
-- JustAC: Curated range-reference abilities for target-distance detection.
-- Moved out of SpellDB.lua; registered into it via RegisterRangeReferences. Logic
-- (IsTargetWithin / bracketing) stays in SpellDB.
--
-- [spellID] = reference max range in yards. These are on-target HARMFUL abilities (damage
-- or CC) with stable, known ranges - used as distance probes. SpellDB.IsTargetWithin polls
-- IsSpellInRange (a non-secret boolean; only the target's yardage is secret) on each ability
-- the player actually KNOWS. A failed check proves the target is beyond a reference only
-- when the spell has no minimum range, or when an aggressive target out of combat would
-- already have attacked from inside it (SpellDB AggroImpliesDistance). Live, readable min/max
-- metadata for the resolved rank is authoritative; these reference maxima are diagnostic,
-- not runtime proof. One exception: on WoW Forever a 5 here stands in for a melee attack with
-- a zero minimum whose maximum the client reports as 0 or not at all (never a next-swing
-- attack, which reads in range at any distance).
--
-- Vetting criteria (a bad probe gives a WRONG distance, not just thinner coverage):
--   * SINGLE-TARGET, PLAYER-cast only. Excluded: ground/cursor-targeted (Solar Beam,
--     Shadowfury - IsSpellInRange measures range-to-cursor) and PET abilities (Spell Lock,
--     Axe Toss - they reflect the pet's range, not the player's). Self-centered/PBAoE
--     return nil and are useless as probes.
--   * Fixed range. Form/talent/spec gating is FINE - an unknown probe drops out via
--     the spellbook gate (IsSpellInBook), and range is form-independent so a
--     form-blocked single-target probe still reads correctly. Avoid same-ID range MORPHS.
-- Why a spread: on-target DAMAGE abilities are bimodal in WoW (melee ~5yd or ranged ~40yd),
-- leaving a sparse 8-32yd middle, so the interrupt CCs (10/13/15/20/25/30) fill that gap.
--
-- Curated, not generated (NPC/legacy name collisions + trigger indirection make a clean
-- sweep impossible). Verify range and targeting semantics per patch via /jac inspect.
-- A known ID can change meaning between patches; readable metadata alone cannot vet it.
local SpellDB = LibStub("JustAC-SpellDB", true)
if not SpellDB or not SpellDB.RegisterRangeReferences then return end

SpellDB.RegisterRangeReferences({
    -- ~5yd melee interrupts (class-baseline)
    [1766]   = 5,   -- Kick (Rogue)
    [6552]   = 5,   -- Pummel (Warrior)
    [183752] = 5,   -- Disrupt (Demon Hunter)
    [116705] = 5,   -- Spear Hand Strike (Monk)
    [96231]  = 5,   -- Rebuke (Paladin)
    [408]    = 5,   -- Kidney Shot (Rogue)
    -- ~5yd melee builders - each melee spec's core attack (always known). This is the bulk
    -- of melee coverage; every melee spec has at least one here. (Rogue Backstab 53 is
    -- omitted: it transforms to Shadowstrike at 25yd in stealth - a misleading 5yd probe.)
    [49998]  = 5,   -- Death Strike (DK)
    [206930] = 5,   -- Heart Strike (DK Blood)
    [49020]  = 5,   -- Obliterate (DK Frost)
    [85948]  = 5,   -- Festering Strike (DK Unholy)
    [162794] = 5,   -- Chaos Strike (DH Havoc)
    [228477] = 5,   -- Soul Cleave (DH Vengeance)
    [5221]   = 5,   -- Shred (Druid Feral)
    [1822]   = 5,   -- Rake (Druid Feral)
    [33917]  = 5,   -- Mangle (Druid Guardian/Feral)
    [259387] = 5,   -- Mongoose Bite (Hunter Survival)
    [186270] = 5,   -- Raptor Strike (Hunter Survival)
    [100780] = 5,   -- Tiger Palm (Monk)
    [205523] = 5,   -- Blackout Kick (Monk Brewmaster)
    [107428] = 5,   -- Rising Sun Kick (Monk Windwalker)
    [35395]  = 5,   -- Crusader Strike (Paladin)
    [1329]   = 5,   -- Mutilate (Rogue Assassination)
    [703]    = 5,   -- Garrote (Rogue Assassination)
    [193315] = 5,   -- Sinister Strike (Rogue Outlaw)
    [17364]  = 5,   -- Stormstrike (Shaman Enhancement)
    [60103]  = 5,   -- Lava Lash (Shaman Enhancement)
    [12294]  = 5,   -- Mortal Strike (Warrior Arms)
    [23881]  = 5,   -- Bloodthirst (Warrior Fury)
    [85288]  = 5,   -- Raging Blow (Warrior Fury)
    [23922]  = 5,   -- Shield Slam (Warrior Protection)
    -- ~8-15yd short
    [215661] = 8,   -- Justicar's Vengeance (Paladin Retribution)
    [5246]   = 8,   -- Intimidating Shout (Warrior)
    [853]    = 10,  -- Hammer of Justice (Paladin)
    [106839] = 13,  -- Skull Bash (Druid - talent+form-gated, but Druid's ONLY short probe → kept; fail-safe when absent)
    [2094]   = 15,  -- Blind (Rogue)
    [232893] = 15,  -- Felblade (Demon Hunter)
    [47528]  = 15,  -- Mind Freeze (Death Knight)
    -- ~20-30yd mid
    -- Baseline taunts (30yd, fixed, whole-class): not damage/CC like the rest of the
    -- file, but single-ENEMY-targeted with a plain range read, which is all a probe
    -- needs. They exist here because Druid and Monk otherwise have NO baseline probe
    -- between melee and 40 - so a self-centered CC (Incapacitating Roar, Leg Sweep)
    -- could never be proven out of reach at caster range. (Provoke is a scripted
    -- any-target effect rather than a pure harmful one - IsSpellInRange still
    -- answers for a hostile target, verified against the DB2 data.)
    [6795]   = 30,  -- Growl (Druid - baseline, all specs)
    [115546] = 30,  -- Provoke (Monk - baseline, all specs)
    [115078] = 20,  -- Paralysis (Monk - talent, but Monk's only mid probe → kept)
    [351338] = 25,  -- Quell (Evoker)
    [362969] = 25,  -- Azure Strike (Evoker)
    [20271]  = 30,  -- Judgment (Paladin)
    [57755]  = 30,  -- Heroic Throw (Warrior)
    [49576]  = 30,  -- Death Grip (Death Knight - baseline, all specs)
    [185123] = 30,  -- Throw Glaive (Demon Hunter)
    [64044]  = 30,  -- Psychic Horror (Priest - talent, but Priest's only mid probe → kept)
    [57994]  = 30,  -- Wind Shear (Shaman)
    -- ~40yd long (interrupts + caster damage mains)
    [2139]   = 40,  -- Counterspell (Mage)
    [15487]  = 40,  -- Silence (Priest)
    [147362] = 40,  -- Counter Shot (Hunter)
    [116]    = 40,  -- Frostbolt (Mage - Frost/Arcane)
    [133]    = 40,  -- Fireball (Mage - Fire; level-1 nuke, covers low-level Fire)
    [5176]   = 40,  -- Wrath (Druid)
    [585]    = 40,  -- Smite (Priest)
    [589]    = 40,  -- Shadow Word: Pain (Priest)
    [188196] = 40,  -- Lightning Bolt (Shaman)
    [686]    = 40,  -- Shadow Bolt (Warlock)
    [185358] = 40,  -- Arcane Shot (Hunter)
    [56641]  = 40,  -- Steady Shot (Hunter)
    [172]    = 40,  -- Corruption (Warlock - baseline, all specs; covers the no-kick gap)
    [8921]   = 40,  -- Moonfire (Druid - baseline, all specs; covers the talented-interrupt gap)
})

-- WoW Forever reference items: [yards] = item IDs read with C_Item.IsItemInRange against the
-- target. The item need not be owned; its data is requested once and the tier is used only
-- after every item in it is cached. Both items in a tier must agree. Measured plain on a live
-- hostile target in combat on Forever 1.60.1.70938 (2026-11-16); retail is unmeasured, so
-- these are not registered there.
-- Item IDs and yardages from LibRangeCheck-3.0 (MIT, The WoWUIDev Community,
-- https://github.com/WeakAuras/LibRangeCheck-3.0, revision 3f9e454), Classic Era/Forever
-- harm list. Adapted: two items per tier, a negative read counts only for a live attackable
-- target (the library treats every negative item read as unknown).
if SpellDB.IsForever and SpellDB.IsForever() and SpellDB.RegisterRangeItems then
    SpellDB.RegisterRangeItems({
        [5]  = { 8149, 15826 },  -- Voodoo Charm, Curative Animal Salve
        [10] = { 9606, 9618 },   -- Treant Muisek Vessel, Wildkin Muisek Vessel
    })
end
