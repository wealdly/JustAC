#!/usr/bin/env python3
"""WoW Forever lists are closed: the automatic queue offers only what the installed tree names
(SpellQueue._IsLeftOut). A class ability that deals damage and that no tree of its class names is
therefore never offered. This check lists those per class and fails when the set changes, so a
data refresh that brings a new damaging ability (or a list edit that drops one) is a decision,
not a silent loss: add it to a tree's list in tools/gen_forever_rotations.py, or record it below
as deliberately left to the player.

Run: python tools/test_closed_lists.py  (needs the Forever client CSVs, as the generator does)
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import gen_forever_rotations as gen  # noqa: E402

# Damaging class abilities no tree names, per class, each left to the player for the reason
# given (2026-11-22 decisions, also in the class guides). A new one is a decision: add it to a
# list, or record it here with its reason.
KNOWN_UNNAMED = {
    # Pet abilities, cast by the pet, not a player press: Bite, Claw, Lightning Breath, Scorpid
    # Poison, Lacerate, Demoralizing Screech, Thunderstomp, Lava Breath and the newer families.
    # Explosive Trap (34): placed at the hunter's feet, so where the fight happens is the
    # player's. Black Arrow (50): beyond the guides' levels; revisit when one covers it.
    "HUNTER": {2975, 3674, 13812, 17254, 24118, 24424, 24584, 24845, 26094, 444680,
               1264727, 1264745, 1264937, 1265043, 1265059, 1265831, 1265887},
    # Felfire (60): no guide or sim names it and its source is unclear; revisit with one.
    # Frostfire Bolt (40): the client gives it about half Fireball's damage, and Fireball fills
    # faster at 40 to 60 (2026-11-24); its use against a fire-resistant enemy is the player's.
    "MAGE": {24530, 401502},
    # Seal of Command (Retribution, 20): Command or Righteousness follows weapon speed (guides);
    # the seal entries already wait while any seal is up, so a chosen Command is kept.
    # Seal of Fury: the tank seal (its Judgement taunts); no damage build uses it (2026-11-26),
    # and the same wait keeps it when a tank chooses it.
    "PALADIN": {20375, 1311649},
    # Chastise (Dwarf, 20): one Smite of damage per 2 min, humanoids only; the root is crowd control.
    "PRIEST": {1277331},
    # Frost Shock (20): shares the shock cooldown with Earth Shock, which the lists use; it costs
    # more mana and its slow is for kiting.
    "SHAMAN": {8056},
    # Drain Life: guides cast it for health. Drain Soul: for soul shards. Soul Fire (48): guides
    # use it only as Decimation's execute, which no list models yet.
    "WARLOCK": {689, 1120, 6353},
    # Intercept: the gap closer feature's (its Forever class list).
    "WARRIOR": {20252},
}

# Long cooldowns (45 s or more) no tree of the class names, that are neither crowd control nor routed
# to another queue, each left to the player for the reason given. The sources press their burst through
# an "any other cooldown" line the generator does not read, so one missing from every list showed
# nowhere (Berserk, Blade Flurry and others until 2026-12-19). A new one is a decision, as above.
KNOWN_UNNAMED_COOLDOWNS = {
    "DRUID": {16689,     # Nature's Grasp: roots
              17116,     # Nature's Swiftness: an emergency heal
              20484, 740},   # Rebirth, Tranquility
    "HUNTER": {19577},   # Intimidation: a stun
    "MAGE": {12472},     # Cold Snap: ten minutes, as much for Ice Block as for damage
    "PALADIN": {20216,   # Divine Favor: a certain critical heal (2026-12-19 simulation: 1 to 6% on elites and bosses)
                19752, 1310897},   # Divine Intervention, Voice of Truth
    "PRIEST": {1277331,  # Chastise: see KNOWN_UNNAMED
               1277462, 1277324, 1277370, 6346, 13896, 724,   # wards, heals and mana
               15487},   # Silence: an interrupt
    "SHAMAN": {16188,    # Nature's Swiftness: an emergency heal (0 to 5% on elites and bosses)
               20608},   # Reincarnation
    "WARLOCK": {18708, 1122, 18540,   # summons and rituals
                6353},   # Soul Fire: see KNOWN_UNNAMED
    "WARRIOR": {676,     # Disarm
                20230},  # Retaliation: needs attackers in front, 15 minutes
}
LONG_COOLDOWN = 45

# Trees whose pack list names no area attack, with the reason. Chain and cleave attacks count here as
# none: the data marks only attacks on an area or cone.
KNOWN_NO_AREA = {
    ("DRUID", "feral"), ("DRUID", "feral_caster"),   # Cat Form has none; before Cat Form, Bear Form's Swipe
    ("DRUID", "feral_bear"),                        # Swipe: up to three enemies
    ("ROGUE", "assassination"), ("ROGUE", "subtlety"), ("ROGUE", "combat"),   # none (Combat: Blade Flurry)
    ("SHAMAN", "elemental"), ("SHAMAN", "enhancement"), ("SHAMAN", "restoration"),   # totems and Fire Nova
}

WEAPON_ATTACKS = {6603}   # Attack; the ranged weapon attacks come from SpellCategories below


def table(source, pattern):
    m = re.search(pattern, source, re.S)
    assert m, pattern
    return m.group(1)


# Trees whose single-target list names no learned damaging spell at some levels, each with the
# reason that is acceptable. A new one is a decision: every level needs a press (the lists are
# closed, so nothing a tree leaves unnamed is ever offered; a level 1 to 3 mage on the Frost list
# was offered only Attack until 2026-11-29).
KNOWN_LEVEL_GAPS = {
    # Not installed before Cat Form or Bear Form is learned (RotationImport.Playable): the
    # Balance list covers those levels, and feral_bear runs only in Bear Form.
    ("DRUID", "feral"): range(1, 20),
    ("DRUID", "feral_bear"): range(1, 10),
}
MAX_LEVEL = 60


def top_level_gates(text):
    """The top-level {...} elements of an entry's gates text."""
    out, depth, start = [], 0, None
    for i, ch in enumerate(text):
        if ch == "{":
            if depth == 0:
                start = i
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                out.append(text[start:i + 1])
    return out


def level_gaps(rot):
    """(class, tree) -> the levels at which the tree's single-target list names no damaging
    trainer spell the character has learned. An entry counts when each of its own "known"
    conditions holds at that level (a talent never counts as known: no build is assumed)."""
    body = rot[rot.index("RotationImport.RegisterForever({"):]
    body = body[:body.index("\n}, {")]
    gaps, cls, tree, context, levels = {}, None, None, None, {}
    lists = {}
    for line in body.splitlines():
        m = re.match(r'  \["(\w+)_F"\] = \{', line)
        if m:
            cls = m.group(1)
            continue
        m = re.match(r"    (\w+) = \{", line)
        if m:
            tree = m.group(1)
            continue
        m = re.match(r"      (\w+) = \{", line)
        if m:
            context = m.group(1)
            continue
        m = re.match(r"\s+\{id=(\d+),gates=\{(.*)\}(?:,\w+=\w+)*\},\s+--", line)
        if m and context == "st":
            lists.setdefault((cls, tree), []).append((int(m.group(1)), top_level_gates(m.group(2))))
    for (cls, tree), entries in sorted(lists.items()):
        chains, _ = gen.cfa.class_chains(gen.cfa.CLASS_MASK[cls.lower()])
        levels = gen.trainer_levels(chains)
        excluded = {gen.rank1(chains[n]) for n in gen.NOT_DPS.get(cls.lower(), []) + gen.NOT_DPS_ALL
                    + gen.TANK_ONLY.get(cls.lower(), []) if n in chains}
        # What the class could press for damage at all, by level (a paladin has nothing before 6).
        presses = [sid for sid in levels if sid not in excluded and gen.deals_damage(str(sid))
                   and gen.not_dps(sid, True) is None]
        missing = []
        for level in range(1, MAX_LEVEL + 1):
            def known(sid):
                return sid in levels and levels[sid] <= level
            if not any(known(sid) for sid in presses):
                continue
            found = False
            for sid, gates in entries:
                if not (known(sid) and gen.deals_damage(str(sid))):
                    continue
                ok = True
                for gate in gates:
                    k = re.match(r'\{t="known",id=(\d+)(,neg=true)?\}$', gate)
                    if k and known(int(k.group(1))) == bool(k.group(2)):
                        ok = False
                if ok:
                    found = True
                    break
            if not found:
                missing.append(level)
        if missing:
            gaps[(cls, tree)] = missing
    return gaps


def main():
    rot = open(os.path.join(ROOT, "Data", "Forever", "Rotations.lua"), encoding="utf-8").read()
    defaults = open(os.path.join(ROOT, "Data", "Forever", "Defaults.lua"), encoding="utf-8").read()
    categories = open(os.path.join(ROOT, "Data", "SpellCategories.lua"), encoding="utf-8").read()

    pools = {}
    block = table(rot, r'\n\}, \{\n((?:  \["\w+_F"\] = \{[\d,]*\},\n)+)\}, \{')
    for cls, ids in re.findall(r'  \["(\w+)_F"\] = \{([\d,]*)\}', block):
        pools[cls] = [int(x) for x in ids.split(",") if x]

    named = {}
    body = rot[rot.index("RotationImport.RegisterForever({"):]
    body = body[:body.index("\n}, {")]
    cls = None
    for line in body.splitlines():
        m = re.match(r'  \["(\w+)_F"\] = \{', line)
        if m:
            cls = m.group(1)
            named.setdefault(cls, set())
            continue
        if cls:
            named[cls].update(int(x) for x in re.findall(r"\{id=(\d+),", line))

    roles = {int(k): v for k, v in re.findall(r'\[(\d+)\] = "(\w+)"',
                                              table(defaults, r"local ABILITY_ROLES = \{(.*?)\n\}"))}
    ranged = {int(x) for x in re.findall(r"\[(\d+)\] = true",
                                         table(categories, r"foreverRanged = \{(.*?)\}"))}

    unnamed = {}
    for cls, pool in sorted(pools.items()):
        for sid in pool:
            if sid in named.get(cls, ()) or sid in WEAPON_ATTACKS or sid in ranged:
                continue
            if roles.get(sid, "mixed") != "mixed":
                continue   # reserved for its own queue (defensive, utility...): never a damage entry
            if gen.deals_damage(str(sid)):
                unnamed.setdefault(cls, set()).add(sid)

    bad = []
    for cls in sorted(set(unnamed) | set(KNOWN_UNNAMED)):
        new = unnamed.get(cls, set()) - KNOWN_UNNAMED.get(cls, set())
        gone = KNOWN_UNNAMED.get(cls, set()) - unnamed.get(cls, set())
        if new:
            bad.append("%s: damaging abilities no tree names (never offered): %s" % (cls, sorted(new)))
        if gone:
            bad.append("%s: now named or gone, drop from KNOWN_UNNAMED: %s" % (cls, sorted(gone)))
    for cls in sorted(pools):
        chains, _ = gen.cfa.class_chains(gen.cfa.CLASS_MASK[cls.lower()])
        racials = {int(i) for ids in gen.cfa.racials().values() for i in ids}
        found = set()
        for name, chain in chains.items():
            sid = gen.rank1(chain)
            if (str(chain[0][1]) == "0" or sid in named[cls] or sid in racials or name.startswith("portal_")
                    or max(gen.spell_meta(i)[1] for i, _ in chain) < LONG_COOLDOWN
                    or roles.get(sid, "mixed") not in ("mixed", "utility")
                    or gen.not_dps(sid, any(gen.deals_damage(i) for i, _ in chain)) is not None):
                continue
            found.add(sid)
        allowed = KNOWN_UNNAMED_COOLDOWNS.get(cls, set())
        if found != allowed:
            bad.append("%s: long cooldowns no tree names: new %s, now named or gone %s"
                       % (cls, sorted(found - allowed), sorted(allowed - found)))
    cls = tree = None
    area = {}
    for line in body.splitlines():
        m = re.match(r'  \["(\w+)_F"\] = \{', line)
        cls = m.group(1) if m else cls
        m = re.match(r"    (\w+) = \{", line)
        if m:
            tree = m.group(1)
            area[(cls, tree)] = False
        m = re.match(r"        \{id=(\d+),", line)
        if m and gen.hits_area(m.group(1)):
            area[(cls, tree)] = True
    no_area = {key for key, has in area.items() if not has}
    if no_area != KNOWN_NO_AREA:
        bad.append("trees without an area attack: new %s, now has one %s"
                   % (sorted(no_area - KNOWN_NO_AREA), sorted(KNOWN_NO_AREA - no_area)))
    gaps = level_gaps(rot)
    for key, allowed in sorted(KNOWN_LEVEL_GAPS.items()):
        stale = sorted(set(allowed) - set(gaps.get(key, ())))
        if stale:
            bad.append("%s %s: now has a press at level(s) %s, narrow KNOWN_LEVEL_GAPS"
                       % (key[0], key[1], ", ".join(map(str, stale))))
    for key, missing in sorted(gaps.items()):
        new = sorted(set(missing) - set(KNOWN_LEVEL_GAPS.get(key, ())))
        if new:
            bad.append("%s %s: no learned damaging spell is named at level(s) %s"
                       % (key[0], key[1], ", ".join(map(str, new))))
    for why in bad:
        print("  FAIL", why)
    print("closed lists: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
