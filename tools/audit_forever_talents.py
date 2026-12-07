#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""What changed in the WoW Forever talent trees between two client snapshots, and which of the
levelling orders (tools/forever-talent-orders/) each change touches.

Compares Documentation/wow_spell_csv_forever.previous (the snapshot a refresh replaced) with
Documentation/wow_spell_csv_forever, per class:

  STRUCTURE  a talent added, removed or renamed, its ranks, row requirement or arrow changed.
             An order that names such a talent must be re-read: a respec costs the player gold.
  DATA       a talent's spell rows changed (effects, costs, cooldowns, procs): tuning. The order
             still resolves; whether the build advice still holds is a judgment for a person.

Report only: it changes nothing and always exits 0. Part of the two-client update check
(Documentation/DEV_TOOLING.md); tools/stage_csv_update.py runs it on a Forever --accept.

Server hotfixes are NOT in the client tables. Read the hotfix notes for the same window as well
and weigh them against the orders by hand.

Usage: python tools/audit_forever_talents.py [--old <folder>] [--new <folder>]
"""
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_forever_talents as gft  # noqa: E402

ROOT = gft.ROOT
LIVE = gft.CSV_DIR
SPELL_TABLES = ["SpellEffect", "SpellMisc", "SpellCooldowns", "SpellPower", "SpellAuraOptions",
                "SpellProcsPerMinute", "SpellCategories", "SpellCastTimes", "SpellDuration"]


def snapshot(folder):
    """({class: ClassTree}, build, {talent name: {table: rows}}) for one CSV folder."""
    gft.CSV_DIR = folder
    trees, build = gft.read_trees()
    names = {name for tree in trees.values() for name in tree.node_by_name}
    ids_by_name = collections.defaultdict(set)
    for r in gft.load("SpellName"):
        if r["Name_lang"] in names:
            ids_by_name[r["Name_lang"]].add(r["ID"])
    wanted = set().union(*ids_by_name.values()) if ids_by_name else set()
    rows = collections.defaultdict(lambda: collections.defaultdict(set))   # spell -> table -> rows
    for table in SPELL_TABLES:
        for r in gft.load(table):
            spell = r.get("SpellID") or r.get("ID")
            if spell in wanted:
                rows[spell][table].add(tuple(v for k, v in sorted(r.items()) if k != "ID" or "SpellID" not in r))
    data = {}
    for name, ids in ids_by_name.items():
        data[name] = {t: frozenset((i, row) for i in ids for row in rows[i][t]) for t in SPELL_TABLES}
    return trees, build, data


def shape(tree, name):
    """What an order depends on for one talent: ranks, row requirement, arrows."""
    node = tree.node_by_name[name]
    if node is None:
        return ("two talents share this name",)
    row = max((points for points, _ in tree.requires[node]), default=0)
    parents = tuple(sorted(tree.name_by_node.get(p, str(p)) for p in tree.parents[node]))
    return (tree.max_ranks[node], row, parents)


def order_users():
    """{class token: {talent name: [order file stems]}} from the order sources."""
    users = collections.defaultdict(lambda: collections.defaultdict(list))
    for fname in sorted(os.listdir(gft.SRC_DIR)):
        if not fname.endswith(".txt"):
            continue
        cls = fname.split("_", 1)[0].upper()
        with open(os.path.join(gft.SRC_DIR, fname), encoding="utf-8") as f:
            for raw in f:
                line = raw.split("#", 1)[0].strip()
                if line.lower().startswith("stats:"):
                    continue
                for part in line.split("|"):
                    name = re.sub(r"^\?\s*", "", re.sub(r"\s+\d+$", "", part.strip()))
                    if name and fname[:-4] not in users[cls][name]:
                        users[cls][name].append(fname[:-4])
    return users


def main():
    args = sys.argv[1:]
    old = args[args.index("--old") + 1] if "--old" in args else LIVE + ".previous"
    new = args[args.index("--new") + 1] if "--new" in args else LIVE
    if not os.path.isdir(old):
        print("talent audit: no previous snapshot at %s, nothing to compare" % old)
        return
    old_trees, old_build, old_data = snapshot(old)
    new_trees, new_build, new_data = snapshot(new)
    users = order_users()
    print("Forever talent audit: build %s -> %s" % (old_build, new_build))
    touched = 0
    for cls in sorted(set(old_trees) | set(new_trees)):
        a, b = old_trees.get(cls), new_trees.get(cls)
        lines = []
        names_a = set(a.node_by_name) if a else set()
        names_b = set(b.node_by_name) if b else set()

        def used(name):
            files = users[cls].get(name)
            if not files:
                return ""
            nonlocal touched
            touched += 1
            return "   <-- in " + ", ".join(files)

        for name in sorted(names_a - names_b):
            lines.append("STRUCTURE  %s: gone (removed or renamed)%s" % (name, used(name)))
        for name in sorted(names_b - names_a):
            lines.append("STRUCTURE  %s: new%s" % (name, used(name)))
        for name in sorted(names_a & names_b):
            before, after = shape(a, name), shape(b, name)
            if before != after:
                lines.append("STRUCTURE  %s: ranks/row/arrows %s -> %s%s" % (name, before, after, used(name)))
            changed = [t for t in SPELL_TABLES if old_data.get(name, {}).get(t) != new_data.get(name, {}).get(t)]
            if changed:
                lines.append("DATA       %s: %s%s" % (name, ", ".join(changed), used(name)))
        if lines:
            print("== %s" % cls)
            for line in lines:
                print("  " + line)
    if touched:
        print("%d change(s) touch a levelling order: re-read those orders and their guides." % touched)
    else:
        print("No change touches a levelling order.")
    print("Server hotfixes are not in these tables: read the hotfix notes for the same dates too.")


if __name__ == "__main__":
    main()
