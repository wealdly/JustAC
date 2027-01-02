#!/usr/bin/env python3
# tools/gen_forever_defaults.py
#
# WoW Forever entries for JustAC's curated default lists -> Data/Forever/Defaults.lua.
#
# The lists below are curated BY ABILITY NAME (the slug of the client's spell name) per
# class. Every name must resolve to an ability that class can actually LEARN on Forever
# (tools/check_forever_apl.class_chains: class skill lines, talent grants), or the build
# exits 1 - a typo or a retail-only ability cannot ship. Ids are emitted as rank 1; the
# runtime resolves every rank (BlizzardAPI.GetDisplaySpellID, SpellDB.StaticLookup).
# Spell ranges and channel flags are not curated: they are read from the Forever client
# data (SpellMisc / SpellRange).
#
# The data file applies ONLY on the Forever client and adds "<CLASS>_F" keys (plus the
# class key where a table is read by class), so retail's lists are untouched.
#
# Sources: Documentation/forever-guides/*.md (defensive and healing sections) and the
# retail lists' own rules (SpellDB.lua comments: instants first, cast heals last).
#
# Usage: python tools/gen_forever_defaults.py [--print]
import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Data", "Forever", "Defaults.lua")
sys.path.insert(0, os.path.join(ROOT, "tools"))
import check_forever_apl as cfa  # noqa: E402
from gen_spell_cooldowns import off_gcd_ids  # noqa: E402

GLOBAL_COOLDOWN_CATEGORY = "133"   # SpellCategory "Global"
CLASSES = ["warrior", "paladin", "hunter", "rogue", "priest", "shaman", "mage", "warlock", "druid"]

# --- per-class lists (order matters where the table is a priority) ---------------------
# Personal defensives: instants first, cast-time heals last (the retail table's rule).
# A debuff that weakens the enemy (Demoralizing Shout and Roar, Hex of Weakness) follows the big
# instant defensives: it is the cheap early answer at low health, and it is kept out of the
# damage queue (gen_forever_rotations NOT_DPS / TANK_ONLY), so this is its one way in
# (2026-11-20 audit: before it, a solo character was never offered one). ENEMY_MITIGATION
# holds it while it runs.
DEFENSIVE = {
    "warrior": ["last_stand", "shield_wall", "victory_rush", "demoralizing_shout"],
    "paladin": ["divine_shield", "divine_protection", "blessing_of_protection", "templars_bulwark", "lay_on_hands",
                "flash_of_light", "holy_light"],
    "hunter":  ["deterrence", "feign_death"],
    "rogue":   ["evasion", "vanish"],
    "priest":  ["power_word_shield", "desperate_prayer", "elunes_grace", "hex_of_weakness", "renew", "flash_heal",
                "heal", "lesser_heal"],
    "shaman":  ["lesser_healing_wave", "healing_wave", "stoneskin_totem"],
    "mage":    ["ice_block", "ice_barrier", "mana_shield"],
    "warlock": ["death_coil", "shadow_ward", "drain_life"],
    "druid":   ["barkskin", "frenzied_regeneration", "demoralizing_roar", "rejuvenation", "regrowth",
                "healing_touch"],
}
# Earlier default lists, every version that shipped. A saved list identical to one of them is
# an untouched default and is replaced by the current one once per version
# (DEFENSIVE_DEFAULTS_VERSION); anything else is the player's and stays.
PREVIOUS_DEFENSIVE = {
    "paladin": [["divine_shield", "divine_protection", "blessing_of_protection", "lay_on_hands",
                 "flash_of_light", "holy_light"]],
    "priest": [["power_word_shield", "desperate_prayer", "renew", "flash_heal"],
               ["power_word_shield", "desperate_prayer", "elunes_grace", "renew", "flash_heal"]],
    "shaman": [["lesser_healing_wave", "healing_wave"]],
    "warrior": [["last_stand", "shield_wall", "victory_rush"]],
    "druid": [["barkskin", "frenzied_regeneration", "rejuvenation", "regrowth", "healing_touch"]],
}
DEFENSIVE_DEFAULTS_VERSION = 2
# Debuffs that weaken the enemy, held in the defensive queue while they run (every rank, its
# duration from the client data). Unreadable on the enemy in combat, so timed from your cast.
ENEMY_MITIGATION = {"warrior": ["demoralizing_shout"], "druid": ["demoralizing_roar"],
                    "priest": ["hex_of_weakness"]}
# Roles describe routing, not whether an effect can ever cause damage. Ward reflection
# remains protection; damage/heal and tank-rotation buttons keep their offensive role.
ABILITY_ROLES = {
    # Every INTERRUPTS interrupt also gets "utility" (see the role loop): the automatic damage
    # queue leaves it for the interrupt slot; custom lists may still name it.
    # Shield Block is mixed: Protection's rage and Revenge come from its blocks, so its damage
    # list names it (gen_forever_rotations.py, 2026-11-24 simulation).
    "warrior": {"shield_block": "mixed", "retaliation": "mixed", "victory_rush": "mixed"},
    "paladin": {"templars_bulwark": "protection", "holy_shield": "mixed", "holy_shock": "mixed"},
    "priest": {"elunes_grace": "protection", "holy_nova": "mixed",
               "fade": "utility", "mind_vision": "utility", "levitate": "utility"},
    "shaman": {**{name: "protection" for name in
                 ("stoneskin_totem", "windwall_totem", "grounding_totem", "tremor_totem",
                  "frost_resistance_totem", "fire_resistance_totem", "nature_resistance_totem",
                  "poison_cleansing_totem", "disease_cleansing_totem")},
               "mana_spring_totem": "resource", "mana_tide_totem": "resource",
               "sentry_totem": "utility", "far_sight": "utility", "earthbind_totem": "utility",
               "stoneclaw_totem": "protection"},
    "mage": {"fire_ward": "protection", "frost_ward": "protection",
             "blink": "utility", "slow_fall": "utility"},
    "hunter": {"eyes_of_the_beast": "utility", "eagle_eye": "utility", "tame_beast": "utility"},
    "warlock": {"drain_life": "mixed", "death_coil": "mixed", "siphon_life": "mixed",
                "eye_of_kilrogg": "utility"},
}
TOTEM_SLOTS = {
    1: ("searing_totem", "magma_totem", "flametongue_totem", "frost_resistance_totem"),
    2: ("stoneskin_totem", "strength_of_earth_totem", "stoneclaw_totem", "earthbind_totem", "tremor_totem"),
    3: ("healing_stream_totem", "mana_spring_totem", "mana_tide_totem", "poison_cleansing_totem",
        "disease_cleansing_totem", "fire_resistance_totem"),
    4: ("windfury_totem", "grace_of_air_totem", "grounding_totem", "windwall_totem",
        "nature_resistance_totem", "sentry_totem"),
}
PET_HEAL = {"hunter": ["mend_pet"], "warlock": ["health_funnel"]}
PET_REZ = {"hunter": ["revive_pet", "call_pet"],
           "warlock": ["summon_imp", "summon_voidwalker", "summon_succubus", "summon_felhunter"]}
# Party-wide, press-and-done relief for non-healers (retail's "group help" rule).
GROUP_HELP = {"warrior": [], "mage": [], "shaman": ["healing_stream_totem"]}
# Group heals and the emergency ladder: opt-in healing features.
GROUP_HEAL = {"priest": ["prayer_of_healing"], "shaman": ["chain_heal"], "druid": ["tranquility"]}
EMERGENCY = {"druid": ["tranquility"]}
# Melee gap closers (the table's presence also marks the class as melee).
# Druids: Feral Charge in Bear Form, Dash in Cat Form (the cat's Sprint); each is skipped while
# the game reports it unusable, so only the current form's offers. Paladins, shamans and hunters
# have no gap closer in the Forever data (2026-11-22 scan: Ghost Wolf is a travel form, Aspect of
# the Cheetah dazes when hit).
GAP_CLOSER = {"warrior": ["charge", "intercept"], "rogue": ["sprint"], "druid": ["feral_charge", "dash"]}
# Major offensive cooldowns: the burst-ready cue.
BURST = {
    "warrior": ["recklessness", "death_wish"],
    "rogue":   ["adrenaline_rush", "blade_flurry", "cold_blood"],
    "mage":    ["arcane_power", "combustion", "presence_of_mind"],
    "hunter":  ["rapid_fire", "bestial_wrath"],
    "priest":  ["power_infusion", "shadowfiend"],
    "shaman":  ["lightning_mastery", "rage_of_the_farseer"],
    "druid":   ["berserk"],
}
# Cheap between-pull heals (read by class).
TOPOFF = {"rogue": [], "priest": ["renew", "lesser_heal"], "paladin": ["flash_of_light", "holy_light"],
          "druid": ["rejuvenation", "regrowth"], "shaman": ["lesser_healing_wave", "healing_wave"]}
# Maintained buffs (read by class): (group names, default name, raidWide).
# Rogue poisons are left out: on Forever the class spell only makes the poison item, and using
# the item puts a temporary enchant on the weapon (client data: effects 24 and 360). They apply
# no aura to the player, so an aura group here would nag forever.
# Short combat buffs require an explicit preparation policy: missing-only reminders
# before combat, with their ordinary combat rotation retained.
MAINTAINED = {
    "priest":  [(["power_word_fortitude", "prayer_of_fortitude"], "power_word_fortitude", True),
                (["divine_spirit", "prayer_of_spirit"], "divine_spirit", True),
                (["shadow_protection", "prayer_of_shadow_protection"], "shadow_protection", True),
                (["inner_fire"], "inner_fire", False)],
    "mage":    [(["arcane_intellect", "arcane_brilliance"], "arcane_intellect", True),
                (["frost_armor", "ice_armor", "mage_armor"], "frost_armor", False)],
    "druid":   [(["mark_of_the_wild", "gift_of_the_wild"], "mark_of_the_wild", True),
                (["thorns"], "thorns", False)],
    "warlock": [(["demon_skin", "demon_armor"], "demon_skin", False)],
    "shaman":  [(["lightning_shield", "water_shield"], "lightning_shield", False)],
    "paladin": [(["devotion_aura", "retribution_aura", "concentration_aura"], "devotion_aura", False),
                (["blessing_of_might", "blessing_of_wisdom", "blessing_of_kings",
                  "greater_blessing_of_might", "greater_blessing_of_wisdom",
                  "greater_blessing_of_kings"], "blessing_of_might", False)],
}
MAINTAINED_DEFAULT_BY_TREE = {
    ("shaman", "lightning_shield"): {"elemental": "water_shield"},
}
PREPARATION = {
    "paladin": [
        {"prefix": "seal_of_", "default": "seal_of_righteousness", "combatCritical": True},
        {"group": ["righteous_fury"], "default": "righteous_fury", "tree": "protection", "combatCritical": True},
    ],
    "priest": [
        {"group": ["shadowform"], "default": "shadowform", "tree": "shadow", "form": True, "combatCritical": True},
    ],
    "druid": [
        {"group": ["moonkin_form"], "default": "moonkin_form", "tree": "balance", "form": True, "combatCritical": True},
    ],
    "warrior": [
        {"group": ["battle_shout"], "default": "battle_shout", "combatCritical": True},
        {"group": ["battle_stance", "berserker_stance", "defensive_stance"],
         "default": "battle_stance", "form": True,
         "defaultByTree": {"fury": "berserker_stance", "protection": "defensive_stance"}, "combatCritical": True},
    ],
    "hunter": [
        {"group": ["aspect_of_the_hawk", "aspect_of_the_monkey", "aspect_of_the_beast",
                   "aspect_of_the_cheetah", "aspect_of_the_pack", "aspect_of_the_wild",
                   "aspect_of_the_viper", "aspect_of_the_falcon"],
         "default": "aspect_of_the_hawk", "defaultByTree": {"survival": "aspect_of_the_beast"}, "combatCritical": True},
    ],
}
# Shaman weapon imbues: first KNOWN wins as the default (the table's rule).
IMBUES = ["windfury_weapon", "flametongue_weapon", "rockbiter_weapon"]
IMBUE_ALL = IMBUES + ["frostbrand_weapon"]

# --- spellID-keyed registries (only abilities the retail data lacks need listing; the
# classic ids it already has - Kick, Pummel, Counterspell, Polymorph's peers - resolve by rank).
INTERRUPTS = {  # name: meta (SpellMechanic ids: 2 disoriented, 5 fleeing, 12 stunned,
                #                               17 polymorphed, 24 horrified)
    ("warrior", "shield_bash"):     {"kind": "interrupt", "reach": "ranged", "pri": 1},
    ("warrior", "concussion_blow"): {"kind": "cc", "mech": 12, "reach": "ranged", "pri": 3},
    ("shaman", "earth_shock"):      {"kind": "interrupt", "reach": "ranged", "pri": 1},
    ("druid", "feral_charge"):      {"kind": "interrupt", "reach": "ranged", "pri": 2},
    ("druid", "bash"):              {"kind": "cc", "mech": 12, "reach": "ranged", "pri": 3},
    ("hunter", "scatter_shot"):     {"kind": "cc", "mech": 2, "reach": "ranged", "pri": 3},
    ("hunter", "intimidation"):     {"kind": "cc", "mech": 12, "reach": "ranged", "pri": 3},
    ("mage", "polymorph"):          {"kind": "cc", "mech": 17, "reach": "ranged", "pri": 4},
    ("warlock", "fear"):            {"kind": "cc", "mech": 5, "reach": "ranged", "pri": 5},
    ("warlock", "death_coil"):      {"kind": "cc", "mech": 24, "reach": "ranged", "pri": 4},
}
# 2908 is Soothe Animal on Forever (beast crowd control), not an enrage dispel; Forever's
# Shiv (5938) carries no dispel effect in the data. tools/test_forever_rotations.py checks
# every shared soothe id against the data.
SOOTHE_REMOVE = [2908, 5938]
# Retail interrupt/CC ids that are a different spell on Forever, emitted as `false` (removed)
# in INTERRUPTS: 99 is Incapacitating Roar on Retail but Demoralizing Roar (an attack-power
# debuff) here. tools/test_forever_rotations.py derives such collisions from the data and
# requires each to be listed.
INTERRUPT_REMOVE = [99]
# Range-check references per class: yards come from the client data. Never an on-next-swing
# ability: its range check answers "in" at any distance (measured: Heroic Strike in at 15 yd
# while Rend read out), which reads as permanent melee range and kills the gap closer.
RANGE = {
    "warrior": ["rend", "hamstring", "sunder_armor", "charge"], "rogue": ["sinister_strike", "kick"],
    "hunter": ["arcane_shot", "wing_clip"], "mage": ["frostbolt", "fire_blast"],
    "warlock": ["shadow_bolt", "corruption"], "priest": ["smite", "shadow_word_pain"],
    "druid": ["wrath", "moonfire", "claw"], "shaman": ["lightning_bolt", "earth_shock"],
    "paladin": ["judgement", "holy_strike"],
}
# Emergency tiers (SpellDB DEFENSE_TIER): 1 immunity, 2 big instant heal, 4 pre-emptive wall.
TIERS = {
    ("paladin", "divine_shield"): 1, ("paladin", "divine_protection"): 1,
    ("paladin", "blessing_of_protection"): 1, ("mage", "ice_block"): 1,
    ("paladin", "lay_on_hands"): 2, ("priest", "desperate_prayer"): 2, ("warrior", "victory_rush"): 2,
    ("warrior", "shield_wall"): 4, ("warrior", "last_stand"): 4, ("rogue", "evasion"): 4,
    ("hunter", "deterrence"): 4,
}
HEALS = {"victory_rush", "lay_on_hands", "flash_of_light", "holy_light", "desperate_prayer", "renew",
         "flash_heal", "lesser_healing_wave", "healing_wave", "drain_life", "rejuvenation", "regrowth",
         "healing_touch", "lesser_heal", "heal", "frenzied_regeneration", "mend_pet", "health_funnel",
         "prayer_of_healing", "chain_heal", "tranquility", "healing_stream_totem"}
CHANNEL_ATTR1 = 0x4 | 0x40   # SPELL_ATTR1_IS_CHANNELLED / IS_SELF_CHANNELLED
NEXT_SWING_ATTR0 = 0x4       # SPELL_ATTR0_ON_NEXT_SWING (Heroic Strike, Cleave, Raptor Strike, Maul)
STARTS_ATTACK_ATTR1 = 0x200  # SPELL_ATTR1: initiates combat, enables auto attack (Maul, Claw, Sinister Strike)
# A DoT: APPLY_AURA (6) of PERIODIC_DAMAGE (3) on the enemy target (6), or of PERIODIC_LEECH
# (53): damage that also heals the caster (Devouring Plague, Siphon Life). A channeled leech
# (Drain Life) is a cast in progress, not a maintained DoT.
DOT_EFFECT, DOT_AURA, LEECH_AURA, ENEMY_TARGET = "6", "3", "53", "6"
DOT_AURAS = {DOT_AURA, LEECH_AURA}
# A heal landing at once (HEAL, 10) and a friendly single target (21): see PURE_HOTS.
HEAL_EFFECT, ALLY_TARGET = "10", "21"
ENEMY_AREA_TARGET, PET_TARGET = "15", "5"
SLOW_AURA = "33"   # MOD_DECREASE_SPEED
# A HoT: APPLY_AURA (6) of PERIODIC_HEAL (8), on anyone.
HOT_AURA = "8"
INTERRUPT_EFFECT, SWAP_AURA = "68", "332"   # INTERRUPT_CAST; OVERRIDE_ACTIONBAR_SPELLS
CHARGE_EFFECT = "96"   # SPELL_EFFECT_CHARGE: the caster moves to the target (Charge, Intercept, Feral Charge)
# Resource gains a cast grants the caster: ENERGIZE (power type in EffectMiscValue_0; rage is
# stored in tenths) and ADD_COMBO_POINTS. Emitted as power type, amount in the game's units.
ENERGIZE_EFFECT, COMBO_EFFECT = "30", "80"
RAGE_POWER, COMBO_POWER = "1", 4
# Threat roles from the spell data (2026-11-17 research): APPLY_AURA (6) of aura 668 is the
# client's "effectively tank" aura (Defensive Stance, Bear Forms, Righteous Fury: what
# UnitHasEffectivelyTankAura reads); ATTACK_ME (114) or aura MOD_TAUNT (11) taunts; THREAT (63)
# or aura MOD_TOTAL_THREAT (103) below zero drops threat, as does FEIGN_DEATH (66); THREAT above
# zero adds bonus threat (Sunder Armor).
APPLY_AURA_EFFECT, TANK_AURA, TAUNT_EFFECT, TAUNT_AURA = "6", "668", "114", "11"
# A resource that keeps arriving after the cast: PERIODIC_ENERGIZE (24) on the caster, put on by
# the spell or by the spell it triggers (TRIGGER_SPELL, 64). Bloodrage: 10 rage, then 10 more over
# 10 seconds, most of which a dying last enemy outlives.
PERIODIC_ENERGIZE_AURA, TRIGGER_SPELL_EFFECT, CASTER_TARGET = "24", "64", "1"
THREAT_EFFECT, TOTAL_THREAT_AURA, FEIGN_DEATH_AURA = "63", "103", "66"
# A damage aura whose first tick comes this late pays off only in a long fight (Bane of Doom:
# one hit after 60s). The queue holds such spells outside worthwhile fights.
DELAYED_PAYOFF_MS = 30000
# Area damage that comes only over time: the cast places a ground effect (CREATE_AREATRIGGER,
# 179) that pulses (APPLY_AURA of PERIODIC_DUMMY, 226, with a period) and has no hit of its own
# and no channel (Consecration). Flamestrike hits at once; Blizzard is a channel.
AREATRIGGER_EFFECT, PERIODIC_DUMMY_AURA = "179", "226"
# An armor reduction on the enemy (APPLY_AURA of the armor modifier, 674, misc 1 = armor, at
# or below zero) that deals no damage of its own (Sunder Armor, Faerie Fire, Curse of
# Recklessness, Expose Armor) also pays off only over a long fight: on a mob that dies in a few
# global cooldowns its press and cost outweigh the armor it removes.
# So does one that only makes the enemy take more damage (MOD_DAMAGE_PERCENT_TAKEN: Curse of the
# Elements; 2027-01-02 simulation at 20 to 60: regular enemies and dungeon elites mostly die faster
# without it, bosses slower).
ARMOR_AURA, ARMOR_MISC = "674", "1"
DAMAGE_TAKEN_AURA = "87"
DAMAGE_EFFECTS = {"2", "17", "31", "58", "121"}   # SCHOOL_DAMAGE and the weapon damage effects
SUMMON_EFFECTS = {"28", "87", "88", "89", "90"}   # SUMMON, SUMMON_OBJECT_SLOT1-4 (totems)
SCHOOL_DAMAGE = "2"
# The cast's own hit as a share of hit + the DoT's total (client data, per rank). At or above
# NUKE_SHARE the spell is a nuke with a DoT rider: no unconditional DoT suppression.
# Explicit rotation maintenance is observed separately. At or above FRONTAL_SHARE
# the hit still lands on a dying target (Moonfire, Flame Shock, Rake, Immolate), so the
# dying-target block skips it; it still sinks while ticking, since an early recast on Forever
# overwrites the ticks left.
NUKE_SHARE, FRONTAL_SHARE = 0.5, 0.25
# A buff shorter than this lapses mid-fight on Forever: it is kept up in combat by the
# rotation list, never offered as between-pull upkeep, never treated as an hour-long party
# buff. Longer than the 5 min upkeep window with room to spare.
SHORT_BUFF_SECS = 600
BUFF_TARGETS = {"1", "20", "56"}   # caster, caster-area party, caster-area raid


class Resolver:
    def __init__(self):
        self.by_class = {c: cfa.class_chains(cfa.CLASS_MASK[c]) for c in CLASSES}
        self.missing = []

    def chain(self, cls, name):
        ch = self.by_class[cls][0].get(name)
        if not ch:
            self.missing.append(f"{cls}: {name}")
        return ch

    def r1(self, cls, name):
        ch = self.chain(cls, name)
        return int(ch[0][0]) if ch else None

    def ranks(self, cls, name):
        ch = self.chain(cls, name)
        return [int(i) for i, _ in ch] if ch else []


def ids(res, cls, names):
    return [i for i in (res.r1(cls, n) for n in names) if i]


def lua(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(int(v)) if float(v).is_integer() else repr(v)
    if isinstance(v, str):
        return '"' + v + '"'
    if isinstance(v, list):
        return "{" + ", ".join(lua(x) for x in v) + "}"
    return "{ " + ", ".join(
        (f"[{k}] = " if isinstance(k, int) else f"{k} = ") + lua(x)
        for k, x in v.items()
    ) + " }"


def class_block(var, table):
    return [f"local {var} = {{"] + [f"    {c.upper()} = {lua(v)}," for c, v in table.items()] + ["}"]


# Talent trees whose sim list is a tank's. The queue is a damage queue there too; the runtime
# reads this only as the last sign that the player is the tank (SpellDB.IsPlayerTank: the
# Threat button, and Sunder Armor in a group). Shared with gen_forever_rotations.
TANK_TREES = {"warrior": ["protection"], "druid": ["feral_bear"], "paladin": ["protection"]}
# Talent trees whose physical hits repay one armor reduction on an ordinary target at once
# (Arms, 2026-11-18 simulation: up to 8 to 9% faster kills at levels 24 to 30), once one of the
# tree's main weapon spenders is learned. Before that the armor reduction's rage and global
# cooldown buy nothing back (2026-11-20 simulation: Arms without Sunder Armor 3 to 19% faster
# at level 14 on targets up to three levels below; with it 7 to 11% faster at 20 and 30, once
# Slam is learned at 20). Named here, written out as rank-1 ids.
EARLY_ARMOR_TREES = {"warrior": {"arms": ["mortal_strike", "slam", "whirlwind", "bloodthirst"]}}
ITEM_CLASS_WEAPON, ITEM_CLASS_ARMOR = 2, 4
MAIN_HAND_ATTR3, OFF_HAND_ATTR3 = 0x400, 0x01000000   # the strike uses that hand's weapon
WEAPON_SLOT_ARMOR = 0xFC0   # armor subclasses 6-11 (shield, libram, idol, totem, sigil, relic): weapon slots


def early_armor_spenders():
    """class -> tree -> rank-1 ids of the main spenders named in EARLY_ARMOR_TREES."""
    out = {}
    for cls, trees in EARLY_ARMOR_TREES.items():
        chains, _ = cfa.class_chains(cfa.CLASS_MASK[cls])
        for tree, names in trees.items():
            missing = [n for n in names if n not in chains]
            assert not missing, (cls, tree, "unknown spender", missing)
            out.setdefault(cls, {})[tree] = [int(chains[n][0][0]) for n in names]
    return out


def tree_gear(rot):
    """class key -> tree -> [(item class, subclass mask)]: gear that a tree's own listed attacks
    need and no attack the class's trees share needs (Shield Slam's shield). A tree whose own
    attacks need gear the player is not wearing is not how that player fights, however the
    talent points fall: the runtime skips it when picking the list (RotationImport.PickTree)."""
    listed, cls, tree = {}, None, None
    for line in rot.splitlines():
        m = re.match(r'  \["(\w+)"\] = \{\s*$', line)
        if m:
            cls, tree = m.group(1), None
            continue
        if re.match(r'  \["\w+"\] = \{.*\},?\s*$', line):
            cls = None   # the one-line class tables after the lists
            continue
        m = re.match(r"    (\w+) = \{", line)
        if m and cls:
            tree = m.group(1)
            continue
        m = re.match(r"\s+\{id=(\d+),", line)
        if m and cls and tree:
            listed.setdefault(cls, {}).setdefault(tree, set()).add(m.group(1))
    needs = {}
    for r in cfa.rows("SpellEquippedItems"):
        item_class, mask = int(r["EquippedItemClass"] or -1), int(r["EquippedItemSubclass"] or 0)
        if item_class in (ITEM_CLASS_WEAPON, ITEM_CLASS_ARMOR) and mask:
            needs[r["SpellID"]] = (item_class, mask)
    out = {}
    for cls, trees in sorted(listed.items()):
        for tree, ids in sorted(trees.items()):
            others = set().union(*[v for k, v in trees.items() if k != tree])
            shared = {needs[i] for i in ids & others if i in needs}
            own = sorted({needs[i] for i in ids - others if i in needs} - shared)
            if own:
                out.setdefault(cls, {})[tree] = own
    return out


# Proc flags (SpellAuraOptions.ProcTypeMask_0): the aura procs on the owner's own melee hits
# (white swings 0x4, melee specials 0x10) and on nothing the owner takes (melee, ranged or spell
# hits taken, periodic damage taken, damage taken).
PROC_DONE_MELEE = 0x4 | 0x10
PROC_TAKEN = 0x8 | 0x20 | 0x80 | 0x200 | 0x800 | 0x2000 | 0x8000 | 0x20000 | 0x80000 | 0x100000
PROC_TRIGGER_AURA, DUMMY_AURA = "42", "4"
TEMP_ENCHANT_EFFECTS = {"54", "360"}   # ENCHANT_ITEM_TEMPORARY (Forever imbues use 360)
ENCHANT_COMBAT_SPELL, ENCHANT_EQUIP_SPELL = "1", "3"


def weapon_proc_spells(class_ids, names, effects):
    """Spells whose damage a weapon hit triggers, from the data: the measurement adds their meter
    damage to the weapon's, so a weapon is valued with everything its hits set off.

    A source is a class ability (a seal, a talent) or a weapon enchant's equip spell (Windfury,
    Flametongue) whose aura procs on the owner's melee hits and never on hits taken (so Lightning
    Shield, Thorns and Retribution Aura stay out). Its damage spells are what its proc aura
    triggers (Seal of Command), what an enchant procs on hit (Frostbrand, poisons), or, for a
    proc the server scripts behind a dummy aura (Seal of Righteousness, Windfury, Flametongue),
    the damaging spells of the same name, or of its name with "Weapon" read as "Attack"
    (Flametongue Attack)."""
    by_name = {}
    for sid, name in names.items():
        by_name.setdefault(name, set()).add(sid)
    aura_opts = [r for r in cfa.rows("SpellAuraOptions") if r.get("DifficultyID", "0") == "0"]
    masks = {r["SpellID"]: int(r["ProcTypeMask_0"] or 0) for r in aura_opts}
    # A proc aura with charges is a buff the hits use up (Sweeping Strikes copies the next five
    # hits, special attacks included, to a second target), not a property of the weapon.
    charged = {r["SpellID"] for r in aura_opts if int(r.get("ProcCharges") or 0) > 0}
    enchants = {r["ID"]: r for r in cfa.rows("SpellItemEnchantment")}

    def damaging(sid):
        return any(e["Effect"] in DAMAGE_EFFECTS
                   or (e["Effect"] == DOT_EFFECT and e["EffectAura"] in DOT_AURAS)
                   for e in effects.get(str(sid), []))

    def weapon_aura(sid):
        mask = masks.get(str(sid), 0)
        return bool(mask & PROC_DONE_MELEE) and not mask & PROC_TAKEN and str(sid) not in charged

    def same_name(sid):
        name = names.get(str(sid), "")
        found = {s for s in by_name.get(name, ()) if damaging(s)}
        if not found and name.endswith(" Weapon"):
            found = {s for s in by_name.get(name[:-len("Weapon")] + "Attack", ()) if damaging(s)}
        return {int(s) for s in found if int(s) not in class_ids}

    def from_aura(sid):
        out, dummy = set(), False
        for e in effects.get(str(sid), []):
            if e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == PROC_TRIGGER_AURA \
               and e["EffectTriggerSpell"] not in ("0", "") and damaging(e["EffectTriggerSpell"]):
                out.add(int(e["EffectTriggerSpell"]))
            if e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == DUMMY_AURA:
                dummy = True
        if not out and dummy:
            out = same_name(sid)
        return out

    # Item-applied weapon enchants (poisons on Forever) are cast from items, not learned.
    item_spells = {int(r["SpellID"]) for r in cfa.rows("ItemEffect") if r["SpellID"].isdigit()}
    procs = set()
    for sid in class_ids:
        if weapon_aura(sid):
            procs |= from_aura(sid)
    for sid in class_ids | item_spells:
        for e in effects.get(str(sid), []):
            if e["Effect"] not in TEMP_ENCHANT_EFFECTS:
                continue
            en = enchants.get(e["EffectMiscValue_0"])
            if not en:
                continue
            for k in range(3):
                kind, arg = en[f"Effect_{k}"], en[f"EffectArg_{k}"]
                if arg in ("0", ""):
                    continue
                if kind == ENCHANT_COMBAT_SPELL and damaging(arg):
                    procs.add(int(arg))
                elif kind == ENCHANT_EQUIP_SPELL and weapon_aura(arg):
                    procs |= from_aura(arg)
    return procs


def main():
    res = Resolver()
    names = {r["ID"]: r["Name_lang"] for r in cfa.rows("SpellName")}
    misc = {r["SpellID"]: r for r in cfa.rows("SpellMisc")}
    rng = {r["ID"]: r for r in cfa.rows("SpellRange")}

    lines = []
    for var, src in [("DEFENSIVE", DEFENSIVE), ("PET_HEAL", PET_HEAL), ("PET_REZ", PET_REZ),
                     ("GROUP_HELP", GROUP_HELP), ("GROUP_HEAL", GROUP_HEAL), ("EMERGENCY", EMERGENCY),
                     ("GAP_CLOSER", GAP_CLOSER), ("BURST", BURST), ("TOPOFF", TOPOFF)]:
        table = {c: ids(res, c, n) for c, n in src.items()}
        if var == "DEFENSIVE":
            # Defensive racials close every class's list; the engine shows only the ones this
            # character knows (its race's).
            table = {c: v + cfa.racial_ids("defensive") for c, v in table.items()}
        lines += class_block(var, table)
    # Every earlier default list, each closed by the racials as the list it replaced was.
    lines += class_block("PREVIOUS_DEFENSIVE", {
        c: [ids(res, c, version) + cfa.racial_ids("defensive") for version in versions]
        for c, versions in PREVIOUS_DEFENSIVE.items()})

    roles = {}
    for cls, nlist in DEFENSIVE.items():
        for name in nlist:
            sid = res.r1(cls, name)
            if sid:
                roles[sid] = "healing" if name in HEALS else "protection"
    for role in ("defensive", "ccbreak"):
        roles.update({sid: "protection" for sid in cfa.racial_ids(role)})
    for cls, entries in ABILITY_ROLES.items():
        for name, role in entries.items():
            sid = res.r1(cls, name)
            if sid:
                roles[sid] = role
    for (cls, name), meta in INTERRUPTS.items():
        sid = meta["kind"] == "interrupt" and res.r1(cls, name)
        if sid:
            roles[sid] = "utility"
    for cls, entries in GROUP_HELP.items():
        for name in entries:
            sid = res.r1(cls, name)
            if sid:
                roles[sid] = "healing"
    lines.append("local ABILITY_ROLES = {")
    for sid, role in sorted(roles.items()):
        lines.append(f'    [{sid}] = "{role}",  -- {names.get(str(sid), "?")}')
    lines.append("}")
    lines.append("local TOTEM_SLOTS = {")
    for slot, entries in TOTEM_SLOTS.items():
        for name in entries:
            sid = res.r1("shaman", name)
            if sid:
                lines.append(f'    [{sid}] = {slot},  -- {names.get(str(sid), "?")}')
    lines.append("}")
    stoneskin = res.r1("shaman", "stoneskin_totem")
    lines.append(f"local MAINTAINED_PROTECTION = {{ [{stoneskin}] = true }}")

    secs = {r["ID"]: int(r["Duration"] or 0) / 1000 for r in cfa.rows("SpellDuration")}
    spell_level = {r["SpellID"]: r["SpellLevel"] for r in cfa.rows("SpellLevels")}

    def duration(sid):
        m = misc.get(str(sid))
        return secs.get(m["DurationIndex"], 0) if m else 0

    # ENEMY_MITIGATION, every rank: how long the debuff runs after your cast.
    radii = {r["ID"]: float(r["Radius"] or 0) for r in cfa.rows("SpellRadius")}
    area_radius = {}
    for r in cfa.rows("SpellEffect"):
        if r["Effect"] == APPLY_AURA_EFFECT and r.get("ImplicitTarget_0") != ENEMY_TARGET:
            radius = max(radii.get(r["EffectRadiusIndex_0"], 0), radii.get(r["EffectRadiusIndex_1"], 0))
            if radius > 0:
                area_radius[r["SpellID"]] = max(radius, area_radius.get(r["SpellID"], 0))
    lines.append("local ENEMY_MITIGATION = {")
    for cls, mitigation in sorted(ENEMY_MITIGATION.items()):
        chains, _ = cfa.class_chains(cfa.CLASS_MASK[cls])
        for name in mitigation:
            for sid, _level in chains[name]:
                seconds = duration(sid)
                assert seconds > 0, (cls, name, sid, "no duration in the data")
                lines.append(f"    [{sid}] = {seconds:g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    lines.append("local MAINTAINED = {")
    for cls in dict.fromkeys((*MAINTAINED, *PREPARATION)):
        groups = [(group, default, raid, {})
                  for group, default, raid in MAINTAINED.get(cls, [])]
        for policy in PREPARATION.get(cls, []):
            family = policy.get("group")
            if family is None:
                family = sorted(name for name in res.by_class[cls][0]
                                if name.startswith(policy["prefix"]))
            groups.append((family, policy["default"], False, policy))
        out = []
        for group, default, raid, policy in groups:
            preparation = bool(policy)
            g = ids(res, cls, group)
            auras = [i for n in group for i in res.ranks(cls, n)]
            d = res.r1(cls, default)
            if not g or not d:
                continue
            if not preparation and 0 < duration(d) < SHORT_BUFF_SECS:
                res.missing.append(f"{cls}: {default} lasts {duration(d):g}s - a combat buff, not upkeep")
                continue
            member_auras = {
                res.r1(cls, name): res.ranks(cls, name)
                for name in group if res.r1(cls, name)
            }
            e = {"group": g, "default": d, "memberAuraIDs": member_auras}
            if preparation:
                e["preparation"] = True
            for key in ("tree", "form", "combatCritical"):
                if key in policy:
                    e[key] = policy[key]
            tree_defaults = policy.get("defaultByTree") or MAINTAINED_DEFAULT_BY_TREE.get((cls, default))
            if tree_defaults:
                e["defaultByTree"] = {
                    tree: res.r1(cls, name) for tree, name in tree_defaults.items()
                }
            if raid:
                e["raidWide"] = True
                # A low-level target refuses a rank too far above it (PrecombatEngine.RankForLevel).
                e["rankLevels"] = {i: int(spell_level[str(i)]) for i in auras}
            e["auraIDs"] = auras          # every rank's aura: a rank-3 cast applies the rank-3 buff
            out.append(e)
        if out:
            lines.append(f"    {cls.upper()} = {{ " + ", ".join(lua(e) for e in out) + " },")
    lines.append("}")
    lines.append("local IMBUES = " + lua(ids(res, "shaman", IMBUES)))
    lines.append("local IMBUE_CASTS = " + lua([i for n in IMBUE_ALL for i in res.ranks("shaman", n)]))

    # `swaps`: each version an aura or form shows in an interrupt's place, and whether it
    # interrupts too, itself or by the spell it triggers (Feral Charge: the bear's does, the
    # cat's does not). The aura row holds the base in EffectMiscValue_0, the version in its points.
    spell_rows = {}
    for r in cfa.rows("SpellEffect"):
        if r.get("DifficultyID", "0") == "0":
            spell_rows.setdefault(r["SpellID"], []).append(r)

    def interrupts(sid):
        own = spell_rows.get(sid, [])
        triggered = [t for r in own for t in spell_rows.get(r["EffectTriggerSpell"], [])]
        return any(r["Effect"] == INTERRUPT_EFFECT for r in own + triggered)

    swaps = {}
    for rs in spell_rows.values():
        for r in rs:
            if r["EffectAura"] == SWAP_AURA:
                shown = str(int(float(r["EffectBasePointsF"])))
                swaps.setdefault(r["EffectMiscValue_0"], {})[int(shown)] = interrupts(shown)

    lines.append("local INTERRUPTS = {")
    for (cls, name), meta in INTERRUPTS.items():
        sid = res.r1(cls, name)
        if sid:
            if meta["kind"] == "interrupt" and str(sid) in swaps:
                meta = {**meta, "swaps": dict(sorted(swaps[str(sid)].items()))}
            lines.append(f"    [{sid}] = {lua(meta)},  -- {names.get(str(sid), '?')}")
    for sid in INTERRUPT_REMOVE:
        lines.append(f"    [{sid}] = false,  -- {names.get(str(sid), '?')} (a different spell on Retail)")
    lines.append("}")
    lines.append("local SOOTHE_REMOVE = " + lua(SOOTHE_REMOVE))

    lines.append("local RANGE = {")
    for cls, nlist in RANGE.items():
        for n in nlist:
            sid = res.r1(cls, n)
            if not sid:
                continue
            if int((misc.get(str(sid)) or {}).get("Attributes_0") or 0) & NEXT_SWING_ATTR0:
                res.missing.append(f"{cls}: {n} is on-next-swing, unusable as a range reference")
                continue
            r = rng.get((misc.get(str(sid)) or {}).get("RangeIndex", ""), {})
            yards = r.get("RangeMax_0") or "0"
            lines.append(f"    [{sid}] = {lua(round(float(yards)))},  -- {names.get(str(sid), '?')} ({cls})")
    lines.append("}")

    lines.append("local TIERS = {")
    for (cls, name), tier in TIERS.items():
        sid = res.r1(cls, name)
        if sid:
            lines.append(f"    [{sid}] = {tier},  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Categories: everything the defensive-side lists name, split heal / defensive, plus CC.
    defensive, healing = set(), set()
    for src in (DEFENSIVE, PET_HEAL, GROUP_HELP, GROUP_HEAL):
        for cls, nlist in src.items():
            for n in nlist:
                sid = res.r1(cls, n)
                if sid:
                    (healing if n in HEALS else defensive).add(sid)
    cc = {res.r1(c, n) for (c, n), m in INTERRUPTS.items() if m["kind"] == "cc"} - {None}
    # Racials by role (cfa.RACIAL_ROLES): defensive and CC ones route like the class's own.
    defensive |= set(cfa.racial_ids("defensive")) | set(cfa.racial_ids("ccbreak"))
    cc |= set(cfa.racial_ids("cc"))
    lines.append("local CATEGORIES = { defensive = " + lua({f"[{i}]": True for i in sorted(defensive)})
                 .replace('"', "") + ", healing = " + lua({f"[{i}]": True for i in sorted(healing)})
                 .replace('"', "") + ", cc = " + lua({f"[{i}]": True for i in sorted(cc)}).replace('"', "") + " }")
    for sid, role in sorted(roles.items()):
        if role == "protection":
            lines.append(f"CATEGORIES.defensive[{sid}] = true")

    # Channeled spells: every learnable class ability whose SpellMisc flags it channeled.
    channeled = set()
    for cls in CLASSES:
        for sid in res.by_class[cls][1]:
            m = misc.get(str(sid))
            if m and int(m.get("Attributes_1") or 0) & CHANNEL_ATTR1:
                channeled.add(sid)
    lines.append("local CHANNELED = {")
    for sid in sorted(channeled):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Spells with no range of their own (Arcane Explosion, Frost Nova, Consecration), rank 1: the
    # move-cast marker shows on them and not on melee attacks, whose range the client also reports
    # as 0. A spell is what a silence stops (SpellCategories.PreventionType bit 1) and is not
    # physical: the data flags Battle Shout and Thunder Clap as silenced too.
    silenced = {r["SpellID"] for r in cfa.rows("SpellCategories")
                if r.get("DifficultyID", "0") == "0" and int(r.get("PreventionType") or 0) & 1}
    lines.append("local CLOSE_SPELLS = {")
    for sid in sorted({int(ch[0][0]) for cls in CLASSES for ch in res.by_class[cls][0].values()} - channeled):
        m = misc.get(str(sid)) or {}
        reach = float(rng.get(m.get("RangeIndex", ""), {}).get("RangeMax_0") or 0)
        if str(sid) in silenced and reach == 0 and int(m.get("SchoolMask") or 0) not in (0, 1):
            lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Pure buffs on the player's pet (Bestial Wrath): every effect applies an aura to the pet and
    # triggers nothing. Likewise a buff on an ally that the player always gets too (Power Infusion),
    # unlike one spent on either (Innervate). The long-cooldown hold treats them like the player's own (SpellQueue
    # HoldAutomaticBurst), since the game's self-buff read answers only for the player.
    pet_auras = set()
    # The damage racials too: every list has them (gen_forever_rotations core rule 13).
    class_ids = set().union(cfa.racial_ids("offensive"), *(res.by_class[cls][1] for cls in CLASSES))
    effects = {}   # every SpellEffect row by spell id (string), shared by the passes below
    for r in cfa.damage_rows():
        effects.setdefault(r["SpellID"], []).append(r)
    rows_by_spell = {}
    for r in cfa.rows("SpellEffect"):
        if r["SpellID"].isdigit() and int(r["SpellID"]) in class_ids and r.get("DifficultyID", "0") == "0":
            rows_by_spell.setdefault(int(r["SpellID"]), []).append(r)
    for sid, rs in rows_by_spell.items():
        if rs and {r["ImplicitTarget_0"] for r in rs} in ({PET_TARGET}, {"1", ALLY_TARGET}) and all(
                r["Effect"] == APPLY_AURA_EFFECT and r["EffectTriggerSpell"] in ("0", "")
                and r["EffectAura"] != HOT_AURA for r in rs):
            pet_auras.add(sid)
    lines.append("local PET_AURAS = {")
    for sid in sorted(pet_auras):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Damage a weapon hit triggers: the measurement credits it to the weapon (CooldownTracking).
    procs = weapon_proc_spells(class_ids, names, effects)
    lines.append("local WEAPON_PROCS = {")
    for sid in sorted(procs):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Target DoTs, every rank with its own duration: the queue times them from the cast
    # (target debuffs are unreadable in combat) and sinks them while they run.
    dot_ids = {int(r["SpellID"]) for r in cfa.rows("SpellEffect") if r["SpellID"].isdigit()
               and r["Effect"] == DOT_EFFECT and r["ImplicitTarget_0"] == ENEMY_TARGET
               and (r["EffectAura"] == DOT_AURA
                    or (r["EffectAura"] == LEECH_AURA and int(r["SpellID"]) not in channeled))}
    # Explicit conditions observe target auras independently of damage classification.
    # Legacy dot gates also retain suppression. Summons use slot state, not target auras.
    # Run gen_forever_rotations.py first.
    rot = open(os.path.join(ROOT, "Data", "Forever", "Rotations.lua"), encoding="utf-8").read()
    gear = tree_gear(rot)
    summons = {r["SpellID"] for r in cfa.rows("SpellEffect") if r["Effect"] in SUMMON_EFFECTS}
    def target_ranks(kind):
        ranks = set()
        for gid in {int(x) for x in re.findall(r't="' + kind + r'",id=(\d+)', rot)}:
            for cls in CLASSES:
                chain = res.by_class[cls][1].get(gid)
                if chain:
                    ranks.update(int(i) for i, _ in chain if i not in summons)
        return ranks

    observed_ids = target_ranks("debuff")
    # Preserve existing suppression for maintained low/no-upfront-damage debuffs.
    # Observation additionally covers nukes, without making those unconditional sinks.
    dot_ids |= observed_ids | target_ranks("dot")
    # A stack condition on my own target aura (Sunder Armor) is observed too (not a DoT: no unconditional sinking): the tracker counts
    # my landed applications, since target stacks do not read in combat.
    observed_ids |= target_ranks("stack")
    # Upfront share per id (see NUKE_SHARE): nukes leave the DoT list, frontal DoTs are marked.

    def num(x):
        try:
            return abs(float(x))
        except (TypeError, ValueError):
            return 0.0

    def upfront_share(sid):
        es = effects.get(str(sid), [])
        hit = sum(num(e["EffectBasePointsF"]) for e in es if e["Effect"] == SCHOOL_DAMAGE)
        dur = duration(sid)
        ticks = sum(num(e["EffectBasePointsF"]) * dur / (num(e["EffectAuraPeriod"]) / 1000)
                    for e in es if e["Effect"] == DOT_EFFECT and e["EffectAura"] in DOT_AURAS
                    and num(e["EffectAuraPeriod"]) > 0)
        return hit / (hit + ticks) if hit + ticks > 0 else 0.0
    dot_ids &= class_ids
    shares = {sid: upfront_share(sid) for sid in dot_ids}
    dot_ids = {sid for sid in dot_ids if shares[sid] < NUKE_SHARE}
    # One that stacks (Lacerate) is worth pressing again while it runs, so it is observed like
    # Sunder Armor and never sunk for ticking.
    stacks = {r["SpellID"]: int(r["CumulativeAura"]) for r in cfa.rows("SpellAuraOptions")
              if int(r.get("CumulativeAura") or 0) > 1}
    stacking_dots = {sid for sid in dot_ids if str(sid) in stacks}
    dot_ids -= stacking_dots
    observed_ids |= stacking_dots
    # Frontal: every class DoT whose hit is FRONTAL_SHARE or more - the nukes included, since a
    # list may still carry a refresh condition on one, and its hit lands on a dying target.
    lines.append("local FRONTAL_DOTS = {")
    for sid in sorted(s for s in shares if shares[s] >= FRONTAL_SHARE):
        lines.append(f"    [{sid}] = {shares[sid]:.2f},  -- {names.get(str(sid), '?')} (the hit's share of its damage)")
    lines.append("}")
    def payoff_debuff(fx):
        if any(e["Effect"] in DAMAGE_EFFECTS or (e["Effect"] == DOT_EFFECT and e["EffectAura"] in DOT_AURAS)
               for e in fx):
            return False
        return any(e["Effect"] == DOT_EFFECT and e.get("ImplicitTarget_0") == ENEMY_TARGET
                   and ((e["EffectAura"] == ARMOR_AURA and e.get("EffectMiscValue_0") == ARMOR_MISC
                         and float(e.get("EffectBasePointsF") or 0) <= 0)
                        or (e["EffectAura"] == DAMAGE_TAKEN_AURA
                            and float(e.get("EffectBasePointsF") or 0) > 0)) for e in fx)

    lines.append("local DELAYED_PAYOFF = {")
    for sid in sorted(sid for sid in class_ids if any(
            e["Effect"] == DOT_EFFECT and e["EffectAura"] in DOT_AURAS
            and num(e["EffectAuraPeriod"]) >= DELAYED_PAYOFF_MS for e in effects.get(str(sid), []))
            or payoff_debuff(effects.get(str(sid), []))):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Area damage that comes only over time, every rank (see AREATRIGGER_EFFECT).
    lines.append("local AREA_DOTS = {")
    for sid in sorted(class_ids - channeled):
        fx = effects.get(str(sid), [])
        if (any(e["Effect"] == AREATRIGGER_EFFECT for e in fx)
                and any(e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == PERIODIC_DUMMY_AURA
                        and num(e["EffectAuraPeriod"]) > 0 for e in fx)
                and not any(e["Effect"] in DAMAGE_EFFECTS for e in fx)):
            lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Spells that carry the caster to the target, every rank: while one is in flight the queue
    # orders melee abilities as they will rank on arrival.
    lines.append("local LANDS_AT_TARGET = {")
    for sid in sorted(sid for sid in class_ids
                      if any(e["Effect"] == CHARGE_EFFECT for e in effects.get(str(sid), []))):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # What a cast gives the caster, every rank: {power type, amount}. Read from the data (the
    # live resource is secret in combat), for the queue's look-ahead.
    lines.append("local ENERGIZE = {")
    for sid in sorted(class_ids):
        gain = None
        for e in effects.get(str(sid), []):
            amount = num(e.get("EffectBasePointsF") or 0)
            # Caster only (implicit target 1): Lay on Hands' energize goes to the healed unit.
            if e["Effect"] == ENERGIZE_EFFECT and amount > 0 and e.get("ImplicitTarget_0") == "1":
                power = e["EffectMiscValue_0"]
                if power == RAGE_POWER:
                    amount = amount / 10
                gain = (int(power), amount)
            elif e["Effect"] == COMBO_EFFECT and amount > 0:
                gain = (COMBO_POWER, amount)
        if gain:
            lines.append(f"    [{sid}] = {{{gain[0]}, {gain[1]:g}}},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Gear a cast needs, every rank: {item class, subclass mask[, hands]} (Backstab's dagger, Arcane
    # Shot's bow, gun or crossbow, Shield Slam's shield). The queue drops a spell the worn gear rules
    # out. hands, from SpellMisc Attributes_3, names the weapon the strike uses and so the slot that
    # must hold the need: 1 main hand (Backstab), 2 off hand (Shank), 3 both (Mutilate); left out,
    # any weapon slot will do (Whirlwind).
    # Armor needs are kept only when every subclass is worn in a weapon slot (shield, libram, idol,
    # totem, sigil, relic: subclasses 6-11), the slots the runtime reads; cloth or plate needs are
    # passive proficiencies no weapon slot can meet.
    spell_gear = {}
    for r in cfa.rows("SpellEquippedItems"):
        item_class, mask = int(r["EquippedItemClass"] or -1), int(r["EquippedItemSubclass"] or 0)
        if r["SpellID"].isdigit() and int(r["SpellID"]) in class_ids and mask \
                and (item_class == ITEM_CLASS_WEAPON
                     or (item_class == ITEM_CLASS_ARMOR and mask & ~WEAPON_SLOT_ARMOR == 0)):
            prior = spell_gear.setdefault(int(r["SpellID"]), (item_class, mask))
            assert prior == (item_class, mask), ("two gear rows", r["SpellID"])
    lines.append("local SPELL_GEAR = {")
    for sid in sorted(spell_gear):
        attr3 = int((misc.get(str(sid)) or {}).get("Attributes_3") or 0)
        hands = (1 if attr3 & MAIN_HAND_ATTR3 else 0) | (2 if attr3 & OFF_HAND_ATTR3 else 0)
        need = "%d, %d" % spell_gear[sid] + (", %d" % hands if hands else "")
        lines.append(f"    [{sid}] = {{{need}}},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # What a cast does to threat, every rank: "tank" (puts on the effectively-tank aura),
    # "taunt" (on the target), "groupTaunt" (every enemy around: Challenging Shout, a long
    # cooldown kept for a whole pack), "drop" (sheds threat) or "boost" (bonus threat). The
    # first that applies wins, in that order. Data for the Threat button; the damage queue reads
    # "boost" alone (SpellQueue HoldAutomaticBurst: whether Sunder Armor waits for a long fight).
    def is_taunt(e):
        return e["Effect"] == TAUNT_EFFECT or (e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == TAUNT_AURA)
    threat_order = {}
    # A summon the client does not link to what it casts (that is server data) but names it:
    # "<name> Effect". When that spell adds threat to every enemy around it, the summon is a group
    # taunt, with the effect's radius as its reach (Stoneclaw Totem: every enemy within 8 yards
    # of the totem turns on it).
    effects_by_name = {}
    for sid_text, name in names.items():
        if name.endswith(" Effect"):
            effects_by_name.setdefault(name[:-len(" Effect")], []).append(sid_text)

    def summon_threat_radius(sid):
        if not any(e["Effect"] in SUMMON_EFFECTS for e in effects.get(str(sid), [])):
            return None
        reach = None
        for effect_sid in effects_by_name.get(names.get(str(sid)), []):
            for e in effects.get(effect_sid, []):
                radius = max(radii.get(e["EffectRadiusIndex_0"], 0), radii.get(e["EffectRadiusIndex_1"], 0))
                if e["Effect"] == THREAT_EFFECT and float(e.get("EffectBasePointsF") or 0) > 0 and radius > 0:
                    reach = max(radius, reach or 0)
        return reach
    lines.append("local THREAT_ROLES = {")
    for sid in sorted(class_ids):
        fx = effects.get(str(sid), [])

        def has(test):
            # Signed: num() is a magnitude, and a threat drop is a negative amount.
            return any(test(e, float(e.get("EffectBasePointsF") or 0)) for e in fx)
        role = None
        if has(lambda e, _: e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == TANK_AURA):
            role = "tank"
        elif has(lambda e, _: is_taunt(e)):
            single = has(lambda e, _: is_taunt(e) and e.get("ImplicitTarget_0") == ENEMY_TARGET)
            role = "taunt" if single else "groupTaunt"
        elif has(lambda e, n: (e["Effect"] == THREAT_EFFECT and n < 0)
                 or (e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == TOTAL_THREAT_AURA and n < 0)
                 or (e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == FEIGN_DEATH_AURA)):
            role = "drop"
        elif has(lambda e, n: e["Effect"] == THREAT_EFFECT and n > 0):
            role = "boost"
        elif summon_threat_radius(sid):
            role = "groupTaunt"
            area_radius[str(sid)] = summon_threat_radius(sid)
        if role:
            lines.append(f'    [{sid}] = "{role}",  -- {names.get(str(sid), '?')}')
            # Order inside a role, higher first. A taunt that puts you at the top of the threat
            # list (the attack-me effect: Taunt, Growl) before one that only forces attacks for a
            # while (Mocking Blow). A threat ability by its bonus threat at this rank.
            if role == "taunt":
                threat_order[sid] = 2 if has(lambda e, _: e["Effect"] == TAUNT_EFFECT) else 1
            elif role == "boost":
                threat_order[sid] = max(float(e.get("EffectBasePointsF") or 0) for e in fx
                                        if e["Effect"] == THREAT_EFFECT)
    lines.append("}")
    lines.append("local THREAT_ORDER = {")
    for sid in sorted(threat_order):
        lines.append(f"    [{sid}] = {threat_order[sid]:g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # AREA_RADIUS, every class spell that puts an aura on everything around it, in yards
    # (Demoralizing Shout, Challenging Shout): one table for every reader.
    lines.append("local AREA_RADIUS = {")
    for sid in sorted(class_ids):
        if str(sid) in area_radius:
            lines.append(f"    [{sid}] = {area_radius[str(sid)]:g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    def gains_over_time(sid, depth=0):
        for e in effects.get(str(sid), []):
            if (e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == PERIODIC_ENERGIZE_AURA
                    and e.get("ImplicitTarget_0") == CASTER_TARGET):
                return True
            trig = e.get("EffectTriggerSpell") or "0"
            # Paid by the hits that follow the cast (Reckless Swings: rage on each melee hit).
            if (e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == PROC_TRIGGER_AURA
                    and e.get("ImplicitTarget_0") == CASTER_TARGET
                    and any(t["Effect"] == ENERGIZE_EFFECT for t in effects.get(trig, []))):
                return True
            if depth < 1 and e["Effect"] == TRIGGER_SPELL_EFFECT and trig != "0" and gains_over_time(trig, depth + 1):
                return True
        return False
    # How long the aura a cast puts on yourself lasts, every rank: the spell's own APPLY_AURA on
    # the caster, or one from the spell it triggers (Bloodrage's rage aura is spell 29131).
    # The queue shows that aura's time left on the icon while it runs, whatever the entry's
    # conditions are; a form or stance (no duration) has none.
    def self_aura_seconds(sid, depth=0):
        fx = effects.get(str(sid), [])
        if any(e["Effect"] == APPLY_AURA_EFFECT and e.get("ImplicitTarget_0") == CASTER_TARGET for e in fx):
            seconds = duration(sid)
            if seconds > 0:
                return seconds
        for e in fx:
            trig = e.get("EffectTriggerSpell") or "0"
            if depth < 1 and e["Effect"] == TRIGGER_SPELL_EFFECT and trig != "0":
                seconds = self_aura_seconds(trig, depth + 1)
                if seconds:
                    return seconds
        return 0
    # An aura no longer than a global cooldown (Execute's 1s marker) is nothing to plan around.
    lines.append("local SELF_AURA_SECONDS = {")
    for sid in sorted(class_ids):
        seconds = self_aura_seconds(sid)
        if 1.5 < seconds <= 600:
            lines.append(f"    [{sid}] = {seconds:g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    lines.append("local GAINS_OVER_TIME = {")
    for sid in sorted(sid for sid in class_ids if gains_over_time(sid)):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # On-next-swing abilities, every rank: the queue shows one as in progress while queued.
    lines.append("local NEXT_SWING = {")
    for cls in CLASSES:
        for sid in sorted(res.by_class[cls][1]):
            m = misc.get(str(sid))
            if m and int(m.get("Attributes_0") or 0) & NEXT_SWING_ATTR0:
                lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')} ({cls})")
    lines.append("}")
    # Abilities that start auto attack when used, every rank: Attack borrows the key of one.
    lines.append("local STARTS_ATTACK = {")
    for cls in CLASSES:
        for sid in sorted(res.by_class[cls][1]):
            m = misc.get(str(sid))
            if m and int(m.get("Attributes_1") or 0) & STARTS_ATTACK_ATTR1:
                lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')} ({cls})")
    lines.append("}")

    lines.append("local TARGET_AURAS = {")
    for sid in sorted(observed_ids):
        lines.append(f"    [{sid}] = {duration(sid):g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # How each tracked target aura's cast reaches the target, every rank: { defense type,
    # missile speed }. SpellCategories.DefenseType is 1 magic, 2 melee, 3 ranged: only a melee
    # attack is parried, only a melee or ranged one dodged. SpellMisc.Speed is yards per second,
    # 0 for a cast that lands at once. The tracker matches a miss or immune result to the cast
    # by these, since the result event names no attacker.
    defense = {r["SpellID"]: int(r["DefenseType"] or 0) for r in cfa.rows("SpellCategories")
               if r.get("DifficultyID", "0") == "0"}
    lines.append("local AURA_DELIVERY = {")
    for sid in sorted(dot_ids | observed_ids):
        kind = defense.get(str(sid), 0)
        if kind:
            speed = float((misc.get(str(sid)) or {}).get("Speed") or 0)
            lines.append(f"    [{sid}] = {{ {kind}, {speed:g} }},  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Short buffs (rank 1): kept up in combat, so off retail's party-buff and unique-aura
    # lists, which hide their members in combat when buffs cannot be read.
    buff_ids = {r["SpellID"] for r in cfa.rows("SpellEffect")
                if r["Effect"] == DOT_EFFECT and r["ImplicitTarget_0"] in BUFF_TARGETS}
    short = {int(ch[0][0]) for cls in CLASSES for ch in res.by_class[cls][0].values()
             if ch[0][0] in buff_ids and 0 < duration(ch[0][0]) < SHORT_BUFF_SECS}
    lines.append("local SHORT_BUFFS = {")
    for sid in sorted(short):
        lines.append(f"    {sid},  -- {names.get(str(sid), '?')} ({duration(sid):g}s)")
    lines.append("}")

    lines.append("local DOTS = {")
    for cls in CLASSES:
        for sid in sorted(dot_ids & set(res.by_class[cls][1])):
            dur = duration(sid)
            if dur > 0:
                lines.append(f"    [{sid}] = {dur:g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Forever has no carry-over: a recast restarts a DoT or HoT and loses the ticks left, so it
    # is recast as it runs out, its cast time early. A stacking one (SpellAuraOptions
    # CumulativeAura above 1: Fire Vulnerability, Lacerate) loses every stack if it drops, so
    # it is recast a global cooldown earlier still. Tracked target auras, every rank.
    lines.append("local STACKING_AURAS = {")
    for sid in sorted(s for s in (dot_ids | observed_ids) if str(s) in stacks):
        lines.append(f"    [{sid}] = {stacks[str(sid)]},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Class heals over time, every rank: refreshed on the same rule as DoTs.
    lines.append("local PERIODIC_HEALS = {")
    for sid in sorted(class_ids):
        if any(e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == HOT_AURA
               for e in effects.get(str(sid), [])):
            lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Pure heals over time, every rank with its duration: a friendly single-target periodic
    # heal with nothing landing at once and no channel (Renew, Rejuvenation). Casting one again
    # while it ticks on you restarts it and wastes the ticks left, so the defensive queue holds
    # it for that long after your own cast on yourself. A heal with a direct part (Regrowth)
    # stays out: its hit is worth pressing whatever is ticking. So does one with a cooldown
    # (Riptide, whose instant heal is scripted and not in the effect data): the cooldown
    # already paces it.
    on_cooldown = {r["SpellID"] for r in cfa.rows("SpellCooldowns")
                   if int(r.get("RecoveryTime") or 0) > 0 or int(r.get("CategoryRecoveryTime") or 0) > 0}
    lines.append("local PURE_HOTS = {")
    for sid in sorted(class_ids):
        fx = effects.get(str(sid), [])
        if (sid not in channeled and duration(sid) > 0 and str(sid) not in on_cooldown
                and any(e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == HOT_AURA
                        and e["ImplicitTarget_0"] == ALLY_TARGET for e in fx)
                and not any(e["Effect"] == HEAL_EFFECT for e in fx)):
            lines.append(f"    [{sid}] = {duration(sid):g},  -- {names.get(str(sid), '?')}")
    lines.append("}")
    # Spells the data limits to some creature types (SpellTargetRestrictions.TargetCreatureType,
    # bit typeID-1: Exorcism hits only Demons and Undead), every rank. With the target's type
    # known and outside the mask the queue drops the spell: it cannot land.
    type_masks = {}
    for r in cfa.rows("SpellTargetRestrictions"):
        m = int(r.get("TargetCreatureType") or 0)
        if m and r.get("DifficultyID", "0") == "0" and r["SpellID"].isdigit():
            type_masks[int(r["SpellID"])] = type_masks.get(int(r["SpellID"]), 0) | m
    # Only spells aimed at an enemy (target enemy 6, enemy area 15) and never at the pet (5):
    # Bestial Wrath's beast-only mask describes the pet it buffs, not the mob.
    def hits_enemy(sid):
        targets = {e.get(k) for e in effects.get(str(sid), []) for k in ("ImplicitTarget_0", "ImplicitTarget_1")}
        return bool(targets & {ENEMY_TARGET, ENEMY_AREA_TARGET}) and PET_TARGET not in targets
    # Attacks that hit and slow movement (Frostbolt, Frost Shock, Hamstring), every rank. The
    # slow is worth a lower-damage filler only while the target is closing on the player; once a
    # target holds its range, the queue prefers a stronger filler that does not slow.
    lines.append("local SLOWING_ATTACKS = {")
    for sid in sorted(class_ids):
        fx = effects.get(str(sid), [])
        hits = any(e["Effect"] in DAMAGE_EFFECTS for e in fx)
        slows = any(e["Effect"] == APPLY_AURA_EFFECT and e["EffectAura"] == SLOW_AURA
                    and ENEMY_TARGET in (e.get("ImplicitTarget_0"), e.get("ImplicitTarget_1")) for e in fx)
        if hits and slows:
            lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")
    lines.append("local CREATURE_TYPES = {")
    for sid in sorted(s for s in class_ids if s in type_masks and hits_enemy(s)):
        lines.append(f"    [{sid}] = {type_masks[sid]},  -- {names.get(str(sid), '?')}")
    lines.append("}")

    # Spells that start no global cooldown. Retail's list is wrong for ids both clients share
    # (Kick, Recklessness and Barkskin have one here), so this one replaces it.
    learnable = {int(r["Spell"]) for r in cfa.rows("SkillLineAbility")}
    for r in cfa.rows("TraitDefinition"):
        learnable |= {int(r[k] or 0) for k in ("SpellID", "VisibleSpellID", "OverridesSpellID")}
    off_gcd = off_gcd_ids(cfa.rows, learnable)
    # Riposte has no StartRecoveryTime, but its category cooldown is in the global category: the
    # same global cooldown written another way.
    in_global = {r["SpellID"] for r in cfa.rows("SpellCategories")
                 if r["DifficultyID"] == "0" and r["Category"] == GLOBAL_COOLDOWN_CATEGORY}
    off_gcd -= {int(r["SpellID"]) for r in cfa.rows("SpellCooldowns")
                if r["DifficultyID"] == "0" and r["SpellID"] in in_global
                and int(r["CategoryRecoveryTime"] or 0) > 0}
    for sid in (3045, 2973, 2139, 5217):   # Rapid Fire, Raptor Strike, Counterspell, Tiger's Fury
        assert sid in off_gcd, f"expected {sid} to be off-GCD"
    for sid in (1766, 1719, 1953, 75, 14251):   # Kick, Recklessness, Blink, Auto Shot, Riposte
        assert sid not in off_gcd, f"{sid} must NOT be flagged off-GCD"
    lines.append("local OFF_GCD = {")
    for sid in sorted(off_gcd):
        lines.append(f"    [{sid}] = true,  -- {names.get(str(sid), '?')}")
    lines.append("}")

    if res.missing:
        print("UNRESOLVED - not learnable on Forever:\n  " + "\n  ".join(sorted(set(res.missing))))
        sys.exit(1)

    text = "\n".join([
        "-- SPDX-License-Identifier: GPL-3.0-or-later",
        "-- Copyright (C) 2024-2026 wealdly",
        "--",
        "-- JustAC: WoW Forever entries for the curated default lists. GENERATED by",
        "-- tools/gen_forever_defaults.py (curated by ability name there) - do not edit by hand.",
        "-- Applies only on the Forever client: \"<CLASS>_F\" keys are added (plus the class key for",
        "-- tables read by class), so retail's lists are untouched. Ids are rank 1; every rank",
        "-- resolves at runtime (BlizzardAPI.GetDisplaySpellID, SpellDB.StaticLookup).",
        "",
        "local SpellDB = LibStub(\"JustAC-SpellDB\", true)",
        "if not (SpellDB and SpellDB.IsForever and SpellDB.IsForever()) then return end",
        "",
        *lines,
        "",
        "--- Forever entries under <CLASS>_F (the spec key there); byClass also replaces the",
        "--- class key, for tables some readers index by class.",
        "local function Put(tbl, lists, byClass)",
        "    if not tbl then return end",
        "    for class, list in pairs(lists) do",
        "        tbl[class .. \"_F\"] = list",
        "        if byClass then tbl[class] = list end",
        "    end",
        "end",
        "Put(SpellDB.CLASS_DEFENSIVE_DEFAULTS, DEFENSIVE)",
        "SpellDB.FOREVER_PREVIOUS_DEFENSIVE_DEFAULTS = PREVIOUS_DEFENSIVE",
        "SpellDB.FOREVER_DEFENSIVE_DEFAULTS_VERSION = %d" % DEFENSIVE_DEFAULTS_VERSION,
        "SpellDB.FOREVER_ENEMY_MITIGATION = ENEMY_MITIGATION",
        "SpellDB.FOREVER_AREA_RADIUS = AREA_RADIUS",
        "SpellDB.FOREVER_ABILITY_ROLES = ABILITY_ROLES",
        "SpellDB.FOREVER_TOTEM_SLOTS = TOTEM_SLOTS",
        "SpellDB.FOREVER_MAINTAINED_PROTECTION = MAINTAINED_PROTECTION",
        "SpellDB.FOREVER_DELAYED_PAYOFF = DELAYED_PAYOFF",
        "SpellDB.FOREVER_AREA_DOTS = AREA_DOTS",
        "SpellDB.FOREVER_LANDS_AT_TARGET = LANDS_AT_TARGET",
        "SpellDB.FOREVER_ENERGIZE = ENERGIZE",
        "SpellDB.FOREVER_SPELL_GEAR = SPELL_GEAR",
        "SpellDB.FOREVER_THREAT_ROLES = THREAT_ROLES",
        "SpellDB.FOREVER_THREAT_ORDER = THREAT_ORDER",
        "SpellDB.FOREVER_TANK_TREES = {"
        + ", ".join("%s_F = { %s }" % (cls.upper(), ", ".join("%s = true" % tree for tree in trees))
                    for cls, trees in sorted(TANK_TREES.items())) + " }",
        "SpellDB.FOREVER_EARLY_ARMOR_TREES = {"
        + ", ".join("%s_F = { %s }" % (cls.upper(), ", ".join(
            "%s = { %s }" % (tree, ", ".join(str(sid) for sid in spenders))
            for tree, spenders in sorted(trees.items())))
            for cls, trees in sorted(early_armor_spenders().items())) + " }",
        "SpellDB.FOREVER_TREE_GEAR = {"
        + ", ".join("%s = { %s }" % (cls, ", ".join(
            "%s = { %s }" % (tree, ", ".join("{%d, %d}" % need for need in needs))
            for tree, needs in sorted(trees.items()))) for cls, trees in sorted(gear.items())) + " }",
        "SpellDB.FOREVER_GAINS_OVER_TIME = GAINS_OVER_TIME",
        "SpellDB.FOREVER_WEAPON_PROCS = WEAPON_PROCS",
        "SpellDB.FOREVER_PET_AURAS = PET_AURAS",
        "SpellDB.FOREVER_SELF_AURA_SECONDS = SELF_AURA_SECONDS",
        "Put(SpellDB.CLASS_PETHEAL_DEFAULTS, PET_HEAL, true)",
        "Put(SpellDB.CLASS_PET_REZ_DEFAULTS, PET_REZ, true)",
        "Put(SpellDB.CLASS_GROUP_HELP_DEFAULTS, GROUP_HELP)",
        "Put(SpellDB.CLASS_GROUPHEAL_DEFAULTS, GROUP_HEAL)",
        "Put(SpellDB.HEAL_EMERGENCY_LADDER, EMERGENCY)",
        "Put(SpellDB.CLASS_GAPCLOSER_DEFAULTS, GAP_CLOSER)",
        "Put(SpellDB.CLASS_BURST_TRIGGER_DEFAULTS, BURST)",
        "Put(SpellDB.CLASS_TOPOFF_HEALS, TOPOFF, true)",
        "-- Replaced whole: retail's groups (rogue poisons, Battle Shout) name retail ids or",
        "-- retail behaviour.",
        "wipe(SpellDB.CLASS_MAINTAINED_BUFFS)",
        "for class, groups in pairs(MAINTAINED) do SpellDB.CLASS_MAINTAINED_BUFFS[class] = groups end",
        "for _, id in ipairs(SHORT_BUFFS) do",
        "    SpellDB.RAID_BUFF_SPELLS[id], SpellDB.UNIQUE_AURA_SPELLS[id] = nil, nil",
        "end",
        "if SpellDB.IndexMaintainedBuffs then SpellDB.IndexMaintainedBuffs() end",
        "-- In place: RedundancyFilter holds a reference to the enchant set.",
        "for _, id in ipairs(IMBUE_CASTS) do SpellDB.WEAPON_ENCHANT_SPELLS[id] = true end",
        "SpellDB.WEAPON_IMBUE_SPELLS = IMBUES",
        "SpellDB.RegisterInterruptAbilities(INTERRUPTS)",
        "if SpellDB.RegisterSootheAbilities then",
        "    local remove = {}",
        "    for _, id in ipairs(SOOTHE_REMOVE) do remove[id] = false end",
        "    SpellDB.RegisterSootheAbilities(remove)",
        "end",
        "SpellDB.RegisterRangeReferences(RANGE)",
        "if SpellDB.RegisterDefenseTiers then SpellDB.RegisterDefenseTiers(TIERS) end",
        "SpellDB.RegisterCategories(CATEGORIES)",
        "SpellDB.RegisterChanneledSpells(CHANNELED)",
        "if SpellDB.RegisterCloseSpells then SpellDB.RegisterCloseSpells(CLOSE_SPELLS) end",
        "-- Replaces retail's DoT list: its ids and durations are retail's.",
        "SpellDB.RegisterTargetDots(DOTS)",
        "SpellDB.RegisterTargetAuras(TARGET_AURAS)",
        "if SpellDB.RegisterAuraDelivery then SpellDB.RegisterAuraDelivery(AURA_DELIVERY) end",
        "if SpellDB.RegisterPeriodicRefresh then SpellDB.RegisterPeriodicRefresh(STACKING_AURAS, PERIODIC_HEALS) end",
        "if SpellDB.RegisterPureHots then SpellDB.RegisterPureHots(PURE_HOTS) end",
        "if SpellDB.RegisterCreatureTypes then SpellDB.RegisterCreatureTypes(CREATURE_TYPES) end",
        "if SpellDB.RegisterSlowingAttacks then SpellDB.RegisterSlowingAttacks(SLOWING_ATTACKS) end",
        "local CooldownData = LibStub(\"JustAC-CooldownData\", true)",
        "if CooldownData and CooldownData.RegisterOffGCD then CooldownData.RegisterOffGCD(OFF_GCD) end",
        "for id, share in pairs(FRONTAL_DOTS) do SpellDB.FRONTAL_DOTS[id] = share end",
        "for id in pairs(NEXT_SWING) do SpellDB.NEXT_SWING_SPELLS[id] = true end",
        "for id in pairs(STARTS_ATTACK) do SpellDB.STARTS_AUTO_ATTACK[id] = true end",
        "",
    ])
    if "--print" in sys.argv:
        print(text)
    else:
        os.makedirs(os.path.dirname(OUT), exist_ok=True)
        with open(OUT, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        print("wrote", OUT, f"({len(channeled)} channeled, {len(defensive)} defensive, {len(healing)} heal ids)")


if __name__ == "__main__":
    main()
