#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""WoW Forever levelling talent orders -> Data/Forever/TalentOrders.lua.

Source: the hand-reviewed orders in tools/forever-talent-orders/<class>_<tree>.txt (format and
sources in each file) and the Forever client's trait tables (Documentation/wow_spell_csv_forever:
TraitNode, TraitNodeEntry, TraitNodeXTraitNodeEntry, TraitDefinition, TraitNodeGroupXTraitNode,
TraitNodeGroupXTraitCond, TraitCond, TraitEdge, SkillLineXTraitTree, SkillLine, SpellName).

Each talent name is resolved to its trait node. The build fails when a name is unknown or
ambiguous in the class, a step asks for more ranks than the talent has, the order does not spend
exactly the points a level 60 character has, or a step (or one of its alternatives) is taken
before the client's row requirement for it is met or before the talent its arrow comes from
(TraitEdge) is at full ranks.

A class may have several builds; the one for its default tree (gen_forever_rotations.TREES) is
required and is the one followed until the player picks another.

Usage: python tools/gen_forever_talents.py [--print | --check <order file>]
"""
import collections
import csv
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_forever_rotations import TREES  # noqa: E402  (the trees the queue can follow)

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CSV_DIR = os.path.join(ROOT, "Documentation", "wow_spell_csv_forever")
SRC_DIR = os.path.join(ROOT, "tools", "forever-talent-orders")
OUT = os.path.join(ROOT, "Data", "Forever", "TalentOrders.lua")

TOTAL_POINTS = 51   # one a level from 10 to 60
# SkillLineXTraitTree names each class's trait tree by one of its talent trees.
CLASS_BY_SKILL_LINE = {
    "Arcane": "MAGE", "Balance": "DRUID", "Beast Mastery": "HUNTER", "Retribution": "PALADIN",
    "Discipline": "PRIEST", "Combat": "ROGUE", "Enhancement": "SHAMAN", "Demonology": "WARLOCK",
    "Arms": "WARRIOR",
}
STEP_RE = re.compile(r"^(\?\s*)?(.+?)\s+(\d+)$")


def table_path(table):
    paths = glob.glob(os.path.join(CSV_DIR, table + ".*.csv"))
    if len(paths) != 1:
        sys.exit("need exactly one %s.<build>.csv in %s (found %d)" % (table, CSV_DIR, len(paths)))
    return paths[0]


def load(table):
    with open(table_path(table), encoding="utf-8-sig") as f:
        return list(csv.DictReader(f))


# Tree positions run to about 13000 across and 5730 down. A talent the client no longer offers
# keeps its node, moved ten times further out: in build 1.60.1.71309, Priest Holy Specialization
# and Hunter Lightning Reflexes (each replaced by a node of the same name) and Hunter Improved
# Serpent Sting. Such a node is not on the tree a player sees and no order may name it. Inferred
# from the tables; it matches the 2026-12-07 hotfix, which refunded early Priest and Hunter
# talents that had been reachable by mistake.
OFF_GRID = 20000

# The primary attributes a 'stats:' line may rank, as the character sheet's rows name them.
ATTRIBUTES = ("STRENGTH", "AGILITY", "STAMINA", "INTELLECT", "SPIRIT")


class ClassTree:
    """One class's trait tree: talent name -> node, ranks per node, row requirements."""

    def __init__(self):
        self.node_by_name = {}       # talent name -> node id, None when two nodes share it
        self.name_by_node = {}
        self.spell_by_node = {}
        self.max_ranks = {}
        self.requires = collections.defaultdict(list)   # node -> [(points, set of nodes)]
        self.parents = collections.defaultdict(list)    # node -> [node its arrow comes from]


def read_trees():
    """({class token: ClassTree}, build)."""
    build = os.path.basename(table_path("TraitNode"))[len("TraitNode."):-len(".csv")]
    line_name = {r["ID"]: r["DisplayName_lang"] for r in load("SkillLine")}
    tree_class = {}
    for r in load("SkillLineXTraitTree"):
        cls = CLASS_BY_SKILL_LINE.get(line_name.get(r["SkillLineID"]))
        if cls:
            tree_class[r["TraitTreeID"]] = cls
    spell_name = {r["ID"]: r["Name_lang"] for r in load("SpellName")}
    definition_spell = {r["ID"]: r["SpellID"] for r in load("TraitDefinition")}
    entries = {r["ID"]: r for r in load("TraitNodeEntry")}
    node_entries = collections.defaultdict(list)
    for r in load("TraitNodeXTraitNodeEntry"):
        node_entries[r["TraitNodeID"]].append(r["TraitNodeEntryID"])
    group_nodes = collections.defaultdict(set)
    node_groups = collections.defaultdict(list)
    for r in load("TraitNodeGroupXTraitNode"):
        group_nodes[r["TraitNodeGroupID"]].add(int(r["TraitNodeID"]))
        node_groups[r["TraitNodeID"]].append(r["TraitNodeGroupID"])
    conds = {r["ID"]: r for r in load("TraitCond")}
    group_conds = collections.defaultdict(list)
    for r in load("TraitNodeGroupXTraitCond"):
        group_conds[r["TraitNodeGroupID"]].append(r["TraitCondID"])

    edges = collections.defaultdict(list)
    for r in load("TraitEdge"):
        if r["Type"] in ("2", "3"):   # an arrow that gates the talent, not a drawn line only
            edges[r["RightTraitNodeID"]].append(int(r["LeftTraitNodeID"]))

    trees = {}
    for node in load("TraitNode"):
        cls = tree_class.get(node["TraitTreeID"])
        if not cls:
            continue
        if int(node["PosX"]) > OFF_GRID or int(node["PosY"]) > OFF_GRID:
            continue   # a replaced talent parked off the tree; its replacement carries the name
        tree = trees.setdefault(cls, ClassTree())
        ids = node_entries[node["ID"]]
        if len(ids) != 1:
            continue   # a choice node: no Forever class has one; an order naming it fails as unknown
        entry = entries[ids[0]]
        name = spell_name.get(definition_spell.get(entry["TraitDefinitionID"]))
        if not name:
            continue
        nid = int(node["ID"])
        tree.node_by_name[name] = None if name in tree.node_by_name else nid
        tree.name_by_node[nid] = name
        tree.spell_by_node[nid] = int(definition_spell[entry["TraitDefinitionID"]])
        tree.max_ranks[nid] = int(entry["MaxRanks"])
        tree.parents[nid] = edges[node["ID"]]
        for group in node_groups[node["ID"]]:
            for cond_id in group_conds[group]:
                cond = conds.get(cond_id)
                if not cond:
                    continue
                points = int(cond["SpentAmountRequired"])
                if points > 0 and cond["TraitNodeGroupID"] != "0":
                    tree.requires[nid].append((points, group_nodes[cond["TraitNodeGroupID"]]))
    return trees, build


def unmet(tree, node, spent):
    """The row or arrow requirement node does not meet with these ranks spent, or None."""
    parents = tree.parents[node]
    if parents and not any(spent[p] >= tree.max_ranks.get(p, 1) for p in parents):
        return "needs %s at full ranks first" % " or ".join(tree.name_by_node.get(p, str(p)) for p in parents)
    for points, nodes in tree.requires[node]:
        have = sum(spent[n] for n in nodes)
        if have < points:
            return "needs %d points in the rows above, the order has %d by then" % (points, have)
    return None


def read_order(path, tree):
    """[(node, ranks, optional, [alternative nodes])] for one order file, validated."""
    where = os.path.basename(path)
    steps, stats, spent, problems = [], [], collections.Counter(), []

    def resolve(name, line_no):
        if name not in tree.node_by_name:
            problems.append("%s:%d: no talent named %r in this class" % (where, line_no, name))
            return None
        node = tree.node_by_name[name]
        if node is None:
            problems.append("%s:%d: two talents are named %r" % (where, line_no, name))
        return node

    with open(path, encoding="utf-8") as f:
        for line_no, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            if line.lower().startswith("stats:"):
                groups = [[s.strip().upper() for s in group.split("=")]
                          for group in line.split(":", 1)[1].split(">")]
                names = [n for group in groups for n in group]
                if stats or len(names) > len(set(names)) or not all(n in ATTRIBUTES for n in names):
                    problems.append("%s:%d: expected one 'stats: Attribute > Attribute = Attribute ...' line, "
                                    "each of %s at most once"
                                    % (where, line_no, ", ".join(a.title() for a in ATTRIBUTES)))
                stats = groups
                continue
            parts = [p.strip() for p in line.split("|")]
            m = STEP_RE.match(parts[0])
            if not m:
                problems.append("%s:%d: expected '[?] Talent Name <ranks> [| Alternative ...]'" % (where, line_no))
                continue
            optional, name, ranks = bool(m.group(1)), m.group(2), int(m.group(3))
            node = resolve(name, line_no)
            alts = [resolve(alt, line_no) for alt in parts[1:]]
            if node is None or None in alts:
                continue
            if spent[node] + ranks > tree.max_ranks[node]:
                problems.append("%s:%d: %s has %d ranks, the order asks for %d"
                                % (where, line_no, name, tree.max_ranks[node], spent[node] + ranks))
            for option in [node] + alts:
                if option != node and tree.max_ranks[option] < ranks:
                    problems.append("%s:%d: %s has fewer than %d ranks"
                                    % (where, line_no, tree.name_by_node[option], ranks))
                why = unmet(tree, option, spent)
                if why:
                    problems.append("%s:%d: %s %s" % (where, line_no, tree.name_by_node[option], why))
            if node in alts or len(set(alts)) != len(alts):
                problems.append("%s:%d: a talent is listed twice in one step" % (where, line_no))
            spent[node] += ranks
            steps.append((node, ranks, optional, alts))
    total = sum(spent.values())
    if total != TOTAL_POINTS:
        problems.append("%s: the order spends %d points, a level 60 character has %d" % (where, total, TOTAL_POINTS))
    return steps, stats, problems


def main():
    trees, build = read_trees()
    orders, build_stats, problems = collections.defaultdict(dict), {}, []
    paths = sorted(glob.glob(os.path.join(SRC_DIR, "*.txt")))
    checking = "--check" in sys.argv
    if checking:   # one order file on its own, written nowhere
        paths = [sys.argv[sys.argv.index("--check") + 1]]
    for path in paths:
        stem = os.path.basename(path)[:-len(".txt")]
        cls, _, tree_key = stem.partition("_")
        cls = cls.upper()
        if cls not in trees or tree_key not in TREES.get(cls.lower(), (None, {}))[1]:
            problems.append("%s: name the file <class>_<tree>.txt, for a tree the queue follows"
                            % os.path.basename(path))
            continue
        steps, stats, bad = read_order(path, trees[cls])
        problems += bad
        orders[cls][tree_key] = steps
        build_stats[cls, tree_key] = stats
    for cls in orders:
        if not checking and TREES[cls.lower()][0] not in orders[cls]:
            problems.append("%s: no order for the class default tree, %s" % (cls, TREES[cls.lower()][0]))
    if problems:
        sys.exit("\n".join(problems))
    if checking:
        print("OK: %s" % os.path.basename(paths[0]))
        return

    lines = [
        "-- SPDX-License-Identifier: GPL-3.0-or-later",
        "-- Copyright (C) 2024-2026 wealdly",
        "-- JustAC: WoW Forever levelling talent orders: per class, its builds by talent tree and which",
        "-- one is the default; the next talent highlight follows the one the player chose",
        "-- (TalentGuide.lua). Each step is { node, ranks }, with opt = true for a step guides call",
        "-- flexible and alt = { nodes } for talents a player may take instead. stats, when a build",
        "-- has it, ranks the primary attributes the build wants most, best first; one rank may hold two.",
        "--",
        "-- GENERATED by tools/gen_forever_talents.py from tools/forever-talent-orders/ and the Forever",
        "-- client's trait tables (build %s) - do not hand-edit. Skips on retail." % build,
        'local SpellDB = LibStub("JustAC-SpellDB", true)',
        "if not (SpellDB and SpellDB.IsForever and SpellDB.IsForever()) then return end",
        "",
        "SpellDB.TALENT_ORDERS = {",
    ]
    for cls in sorted(orders):
        lines.append("    %s = {" % cls)
        lines.append('        default = "%s",' % TREES[cls.lower()][0])
        for tree_key in sorted(orders[cls]):
            lines.append("        %s = {" % tree_key)
            if build_stats[cls, tree_key]:
                lines.append("            stats = { %s },"
                             % ", ".join("{ %s }" % ", ".join('"%s"' % s for s in group)
                                         for group in build_stats[cls, tree_key]))
            for node, ranks, optional, alts in orders[cls][tree_key]:
                fields = ["%d" % node, "%d" % ranks]
                if optional:
                    fields.append("opt = true")
                if alts:
                    fields.append("alt = { %s }" % ", ".join("%d" % a for a in alts))
                names = [trees[cls].name_by_node[n] for n in [node] + alts]
                lines.append("            { %s },  -- %s" % (", ".join(fields), " | ".join(names)))
            lines.append("        },")
        lines.append("    },")
    lines.append("}")
    text = "\n".join(lines) + "\n"
    if "--print" in sys.argv:
        print(text)
        return
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    print("wrote %s (%d orders, trait tables build %s)" % (OUT, sum(map(len, orders.values())), build))


if __name__ == "__main__":
    main()
