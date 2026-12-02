#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Dry run of the insignificant-target rule (Documentation/INSIGNIFICANT_TARGET_PLAN.md).

Offline analysis only: reads Data/Forever/Rotations.lua and the Forever client tables and writes
nothing inside the addon. For every generated list it reports the entries the rule would mark
`setup` (not offered against an insignificant target) and the paid ranged weapon shots that
would wait for a landing check. With --draft-out it writes a copy of the lists with the setup
entries removed and the bench's draft-only landing gate on each paid weapon shot, for
`forever_sim_bench.py --draft`.

Setup: a press that deals no damage of its own, or only damage over time. Not setup:
  - damage on the press, directly or through a triggered spell; or through a dummy, script or
    summon effect whose own description says it deals damage (Execute, Holy Shock, Fire Nova,
    Searing Totem), or a script effect aimed at an enemy with no aura (Judgement);
  - a resource press: it gains power on the press, over its aura, or on the hits a proc aura
    triggers (Bloodrage, Reckless Swings, Cheap Shot);
  - a form or stance a kept attack can be cast only in (Cat Form, Berserker Stance);
  - a press that raises block, dodge or parry when a kept attack needs that state (Shield Block
    for Revenge);
  - a buff on yourself, or your party including you, lasting two minutes or more (Battle Shout).

Usage: python tools/report_forever_setup.py [--draft-out FILE] [--quiet]
"""
import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import check_forever_apl as cfa  # noqa: E402
import gen_forever_rotations as g  # noqa: E402

ROTATIONS = os.path.join(ROOT, "Data", "Forever", "Rotations.lua")

DUMMY, SCRIPT_EFFECT, SUMMON, ENERGIZE = 3, 77, 28, 30
PERIODIC_ENERGIZE, PROC_TRIGGER, SHAPESHIFT, DUMMY_AURA = 24, 42, 36, 4
DEFENSE_STATE = "1"            # SpellAuraRestrictions CasterAuraState: after a block, dodge or parry
DEFENSE_AURAS = {47, 49, 51}   # mod parry, dodge, block percent
PARTY_AROUND_CASTER = 56       # ImplicitTarget: the caster's party in range, the caster included
LASTING_MS = 120000            # a buff this long outlasts any fight: upkeep, not setup
TRAVEL_SECONDS = 0.5           # a projectile's flight, for the landing check
MANA = "0"
WEAPON_CLASS = "2"
RANGED_WEAPONS = (1 << 2) | (1 << 3) | (1 << 18)   # bow, gun, crossbow (not a wand, 1 << 19)
# A description that says the press itself deals damage ("causing $s1 Fire damage").
DEALS_DAMAGE = re.compile(r"\b(caus\w*|deal\w*|inflict\w*|attacks?)\b[^.]*\bdamage\b", re.IGNORECASE)
MELEE_DAMAGE = re.compile(r"\bmelee attacks?\b[^.]*\bdamage\b", re.IGNORECASE)


class Data:
    """The client tables the rule reads, loaded once."""

    def __init__(self):
        self.text = {r["ID"]: r.get("Description_lang") or "" for r in cfa.rows("Spell")}
        misc = [r for r in cfa.rows("SpellMisc") if r["DifficultyID"] == "0"]
        cast_ms = {r["ID"]: int(r["Base"] or 0) for r in cfa.rows("SpellCastTimes")}
        duration_ms = {r["ID"]: int(r["Duration"] or 0) for r in cfa.rows("SpellDuration")}
        self.cast = {r["SpellID"]: cast_ms.get(r["CastingTimeIndex"], 0) / 1000.0 for r in misc}
        self.aura_ms = {r["SpellID"]: duration_ms.get(r["DurationIndex"], 0) for r in misc}
        self.needs_defense = {r["SpellID"] for r in cfa.rows("SpellAuraRestrictions")
                              if r["DifficultyID"] == "0" and r["CasterAuraState"] == DEFENSE_STATE}
        # Spells that need a bow, gun or crossbow equipped (SpellEquippedItems): the hunter's
        # ranged weapon, whose free attack is Auto Shot. A wand is a different subclass.
        self.ranged_weapon = {r["SpellID"] for r in cfa.rows("SpellEquippedItems")
                              if r["EquippedItemClass"] == WEAPON_CLASS
                              and int(r["EquippedItemSubclass"] or 0) & RANGED_WEAPONS}
        self.mana = {r["SpellID"] for r in cfa.rows("SpellPower")
                     if r["PowerType"] == MANA and (int(r["ManaCost"] or 0) > 0 or float(r["PowerCostPct"] or 0) > 0)}


def described_damage(d, sid):
    """Damage the effect rows hide: a dummy, script or summon effect whose description says the
    press deals damage, a script effect aimed at an enemy with no aura of its own (Judgement
    unleashes the seal), or a dummy buff on yourself that adds damage to your melee attacks (a
    seal). A buff that only raises other spells' damage (Combustion) is not one."""
    effects = g.effects_of(sid)
    text = d.text.get(str(sid), "")
    if any(eff in (DUMMY, SCRIPT_EFFECT, SUMMON) for eff, *_ in effects) and DEALS_DAMAGE.search(text):
        return True
    if (any(eff == SCRIPT_EFFECT and targets & g.ENEMY_TARGETS for eff, _, _, targets, _ in effects)
            and not any(eff == g.APPLY_AURA for eff, *_ in effects)):
        return True
    return g.on_self(sid) and any(aura == DUMMY_AURA for _, aura, *_ in effects) and bool(MELEE_DAMAGE.search(text))


def deals_damage(d, sid):
    """Damage of its own on the press: not only damage over time."""
    if g.is_pure_dot(sid):
        return False
    return g.deals_damage(sid) or described_damage(d, sid)


def gives_resource(sid, depth=0):
    for eff, aura, trig, _, _ in g.effects_of(sid):
        if eff == ENERGIZE or aura == PERIODIC_ENERGIZE:
            return True
        if depth < 1 and aura == PROC_TRIGGER and trig not in ("", "0") and gives_resource(trig, depth + 1):
            return True
    return False


def lasting_buff(d, sid):
    on_me = g.on_self(sid) or any(eff == g.APPLY_AURA and PARTY_AROUND_CASTER in targets
                                  for eff, _, _, targets, _ in g.effects_of(sid))
    return on_me and d.aura_ms.get(str(sid), 0) >= LASTING_MS


def form_of(sid):
    for _, aura, _, _, misc in g.effects_of(sid):
        if aura == SHAPESHIFT:
            return misc
    return None


def raises_defense(sid):
    return any(aura in DEFENSE_AURAS for _, aura, *_ in g.effects_of(sid))


def paid_weapon_shot(d, sid):
    """A shot that costs mana and needs the ranged weapon (Aimed Shot, Arcane Shot): it delays
    the free auto shot."""
    s = str(sid)
    return s in d.ranged_weapon and s in d.mana


def classify(d, ids):
    """One list (rank-1 ids, in order) -> {id: reason it is kept} and {id: 'setup'}."""
    kept, setup = {}, {}
    for sid in ids:
        if deals_damage(d, sid):
            kept[sid] = "damage"
        elif gives_resource(sid):
            kept[sid] = "resource"
        elif lasting_buff(d, sid):
            kept[sid] = "lasting buff"
    attacks = [sid for sid, why in kept.items() if why == "damage"]
    for sid in ids:
        if sid in kept:
            continue
        form = form_of(sid)
        if form and any(g.form_only(a, form) for a in attacks):
            kept[sid] = "form for a kept attack"
        elif raises_defense(sid) and any(str(a) in d.needs_defense for a in attacks):
            kept[sid] = "enables a kept attack"
        else:
            setup[sid] = "setup"
    return kept, setup


ENTRY = re.compile(r"^(\s*\{id=(\d+),gates=\{)")
HEADER = re.compile(r'^\s*(?:\["(\w+)"\]|(\w+))\s*=\s*\{')


def lists_of(lines):
    """Yield (path, [line indexes of its entries]) for every entry block, path being the keys of
    the enclosing tables (class, tree, context)."""
    stack, block, depth = [], [], 0   # stack: (key, depth inside its table)
    for i, line in enumerate(lines):
        code = line.split("--")[0]
        if ENTRY.match(line):
            block.append(i)
            continue
        if block:
            yield tuple(k for k, _ in stack[-3:]), block
            block = []
        h = HEADER.match(code)
        depth += code.count("{") - code.count("}")
        if h and code.count("{") > code.count("}"):
            stack.append((h.group(1) or h.group(2), depth))
        while stack and stack[-1][1] > depth:
            stack.pop()
    if block:
        yield tuple(k for k, _ in stack[-3:]), block


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--draft-out", help="write the bench draft (setup removed, landing gates added) here")
    ap.add_argument("--quiet", action="store_true", help="only the totals")
    args = ap.parse_args()
    d = Data()
    lines = open(ROTATIONS, encoding="utf-8").read().split("\n")
    names = {}
    for line in lines:
        m = ENTRY.match(line)
        if m and "--" in line:
            names[int(m.group(2))] = line.split("--")[-1].strip()
    drop, gate = set(), {}
    total_lists = total_setup = 0
    for path, block in lists_of(lines):
        ids = [int(ENTRY.match(lines[i]).group(2)) for i in block]
        kept, setup = classify(d, ids)
        if not kept:   # a list with nothing left keeps its order rather than go empty
            continue
        total_lists += 1
        total_setup += len(setup)
        for i in block:
            sid = int(ENTRY.match(lines[i]).group(2))
            if sid in setup:
                drop.add(i)
            elif paid_weapon_shot(d, sid):
                # A negative cast time marks "the ranged weapon's speed" (Arcane Shot): instant here.
                gate[i] = max(0.0, d.cast.get(str(sid), 0)) + TRAVEL_SECONDS
        if not args.quiet:
            shots = [names.get(int(ENTRY.match(lines[i]).group(2)), "?") for i in block if i in gate]
            print("%s: setup %s%s" % ("/".join(path), ", ".join(names.get(s, str(s)) for s in setup) or "none",
                                     ("; landing check " + ", ".join(shots)) if shots else ""))
    print("%d lists, %d setup entries, %d landing checks" % (total_lists, total_setup, len(gate)))
    if args.draft_out:
        out = []
        for i, line in enumerate(lines):
            if i in drop:
                continue
            if i in gate:
                m = ENTRY.match(line)
                rest = line[m.end():]
                line = m.group(1) + '{t="bench_lands",n=%g}' % gate[i] + ("" if rest.startswith("}") else ",") + rest
            out.append(line)
        with open(args.draft_out, "w", encoding="utf-8") as f:
            f.write("\n".join(out))
        print("draft written: " + args.draft_out)


if __name__ == "__main__":
    main()
