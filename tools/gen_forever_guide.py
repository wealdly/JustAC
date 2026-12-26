#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""WoW Forever rotation guide text -> Data/Forever/Guide.lua.

Source: tools/forever-guide/<class>.toml (hand-written, format in the file), the Forever client's
spell tables (rank levels), the levelling talent orders (when a talent arrives) and the generated
Data/Forever/Rotations.lua.

The build fails when a spell or talent name is unknown, a row has no explanation, the fight rows of a
tab are not exactly the queue's list for those enemies in its order, a tab does not open with the
racial, or a row and its list entry disagree on waiting for a talent's stacks or for another spell to
be learned. What a row SAYS is not checked: read it again when its list entry's conditions change.

Usage: python tools/gen_forever_guide.py [--print]
"""
import glob
import os
import re
import sys
import tomllib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_forever_apl as cfa  # noqa: E402
import gen_forever_rotations as rotations  # noqa: E402
import gen_forever_talents as talents  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC_DIR = os.path.join(ROOT, "tools", "forever-guide")
OUT = os.path.join(ROOT, "Data", "Forever", "Guide.lua")
# The damage racials every list opens with, one row in the guide.
RACIALS = [20554, 20572, 1259799]
CONTEXTS = ("st", "cleave", "aoe")
FIRST_TALENT_LEVEL = 10


def quote(text):
    if "\u2014" in text or "\n" in text:
        sys.exit("no em dash or line break in guide text: %r" % text[:60])
    return '"%s"' % text.replace("\\", "\\\\").replace('"', '\\"')


def queue_lists():
    """{(CLASS, tree): {context: [(spell id, conditions as Lua)]}} from the generated lists, missing contexts filled."""
    with open(os.path.join(ROOT, "Data", "Forever", "Rotations.lua"), encoding="utf-8") as f:
        text = f.read()
    out = {}
    for cls in re.finditer(r'^  \["(\w+)_F"\] = \{\n    default(.*?)^  \},', text, re.S | re.M):
        for tree in re.finditer(r"^    (\w+) = \{(.*?)^    \},", cls[2], re.S | re.M):
            lists = {name: [(int(i), gates) for i, gates in
                            re.findall(r"^        \{id=(\d+),(.*)$", body, re.M)]
                     for name, body in re.findall(r"^      (st|cleave|aoe) = \{\n(.*?)^      \},",
                                                  tree[2], re.S | re.M)}
            lists.setdefault("aoe", lists["st"])
            lists.setdefault("cleave", lists["aoe"])
            out[cls[1], tree[1]] = lists
    return out


class Tree:
    """One talent tree's page, and the spells it names."""

    def __init__(self, cls, key, page, chains, skill, level, class_tree, quest, books):
        self.cls, self.key, self.page = cls, key, page
        self.chains, self.skill, self.level, self.class_tree = chains, skill, level, class_tree
        self.quest, self.books = quest, books
        self.spells = {}
        order = os.path.join(talents.SRC_DIR, "%s_%s.txt" % (cls.lower(), key))
        steps, _, problems = talents.read_order(order, class_tree)
        if problems:
            sys.exit("\n".join(problems))
        self.talent_level, spent = {}, 0
        for node, ranks, _, alts in steps:
            for option in [node] + alts:
                self.talent_level.setdefault(option, FIRST_TALENT_LEVEL + spent)
            spent += ranks

    def spell(self, name):
        """Register a spell by name; its rank 1 id."""
        chain = self.chains.get(cfa.slug(name))
        node = self.class_tree.node_by_name.get(name)
        if not chain and node is None:
            sys.exit("%s %s: no spell or talent named %r" % (self.cls, self.key, name))
        if name not in self.spells:
            entry = {"ranks": []}
            if node is not None:
                if node not in self.talent_level:
                    sys.exit("%s %s: the talent order never takes %r" % (self.cls, self.key, name))
                entry["talent"], entry["node"] = self.talent_level[node], node
            if chain:
                head = int(chain[0][0])
                for sid, _ in chain:
                    # A trainer's ranks carry the class; the other rows of a name are its effects.
                    if int(sid) in self.books:
                        continue
                    if int(sid) == head or (node is None and sid in self.skill):
                        entry["ranks"].append((int(sid), 0 if node is not None else self.level[sid]))
                entry["ranks"].sort(key=lambda rank: rank[1])
                if node is None and entry["ranks"][0][1] < 1:
                    sys.exit("%s: %s has a rank with no level" % (self.cls, name))
            entry["quest"] = name in self.quest
            self.spells[name] = entry
        return self.spells[name]["ranks"][0][0] if chain else None

    def row(self, row, where):
        fields = []
        if row.get("racial"):
            names = []
            fields.append("racial = { %s }" % ", ".join(map(str, RACIALS)))
        else:
            names = row.get("best") or [row["spell"]]
            fields.append("spells = { %s }" % ", ".join(quote(n) for n in names))
        ids = [self.spell(n) for n in names]
        for key in ("needs", "from", "until"):
            if row.get(key):
                self.spell(row[key])
                fields.append("%s = %s" % ("till" if key == "until" else key, quote(row[key])))
        for key in ("note", "when", "why"):
            if not row.get(key):
                sys.exit("%s %s: %s has no %r" % (self.cls, self.key, names or "racial", key))
            fields.append("%s = %s" % (key, quote(row[key])))
        extra = set(row) - {"racial", "spell", "best", "needs", "from", "until", "note", "when", "why"}
        if extra:
            sys.exit("%s %s: unknown field %s" % (self.cls, self.key, sorted(extra)))
        return ids, "%s{ %s }," % (where, ", ".join(fields))

    def check_waits(self, fight, entries, context):
        """A row waits for a talent (needs) where the queue asks for its stacks, and one ends when
        another spell is learned (until) where the queue does, and nowhere else."""
        for spell in {self.spell(row["spell"]) for row in fight if "spell" in row}:
            rows = [row for row in fight if "spell" in row and self.spell(row["spell"]) == spell]
            stacks = re.search(r'\{t="stack",[^}]*required=true', entries[spell]) is not None
            until = re.search(r'\{t="known",id=(\d+),neg=true\}', entries[spell])
            told = [self.spell(row["until"]) for row in rows if row.get("until")]
            if stacks != any(row.get("needs") for row in rows) or told != ([int(until[1])] if until else []) \
                    or (stacks or until) and any(not (row.get("needs") or row.get("until")) for row in rows):
                sys.exit("%s %s %s: %s waits for something else in the queue's list"
                         % (self.cls, self.key, context, rows[0]["spell"]))

    def lines(self, lists):
        out = ["        %s = {" % self.key,
               "            about = %s," % quote(self.page["about"]), "            levels = {"]
        levels = [level for level, _ in self.page["levels"]]
        if levels != sorted(set(levels)) or levels[0] != 1:
            sys.exit("%s %s: levels start at 1 and rise" % (self.cls, self.key))
        out += ["                { %d, %s }," % (level, quote(text)) for level, text in self.page["levels"]]
        out += ["            },", "            before = {"]
        out += [self.row(row, " " * 16)[1] for row in self.page.get("before", [])]
        out += ["            },", "            tabs = {"]
        covered = []
        for tab in self.page["tab"]:
            covered += tab["for"]
            shown, body = [], []
            if [bool(row.get("racial")) for row in tab["fight"]] != [True] + [False] * (len(tab["fight"]) - 1):
                sys.exit("%s %s %s: a tab opens with the racial, once" % (self.cls, self.key, tab["for"]))
            for row in tab["fight"]:
                ids, line = self.row(row, " " * 24)
                body.append(line)
                if not row.get("racial") and shown[-1:] != ids:
                    shown += ids
            for context in tab["for"]:
                want = [i for i, _ in lists[context] if i not in RACIALS]
                self.check_waits(tab["fight"], dict(lists[context]), context)
                if shown != want:
                    sys.exit("%s %s %s: the guide's rows are not the queue's list\n  guide %s\n  queue %s"
                             % (self.cls, self.key, context, shown, want))
            out += ["                {", "                    enemies = %s," % quote("+".join(tab["for"])),
                    "                    about = %s," % quote(tab["about"]), "                    fight = {"]
            out += body + ["                    },", "                },"]
        if covered != list(CONTEXTS):
            sys.exit("%s %s: the tabs cover %s, not %s" % (self.cls, self.key, covered, list(CONTEXTS)))
        out += ["            },", "            spells = {"]
        for name, entry in self.spells.items():
            fields = ["ranks = { %s }" % ", ".join("{ %d, %d }" % rank for rank in entry["ranks"])]
            if "node" in entry:
                fields += ["talent = %d" % entry["talent"], "node = %d" % entry["node"],
                           "spell = %d" % self.class_tree.spell_by_node[entry["node"]]]
            if entry["quest"]:
                fields.append("quest = true")
            out.append("                [%s] = { %s }," % (quote(name), ", ".join(fields)))
        return out + ["            },", "        },"]


def main():
    trees, build = talents.read_trees()
    queue = queue_lists()
    # BaseLevel is 0 on some trained spells (the weapon imbues); SpellLevel is not.
    level = {r["SpellID"]: int(r["BaseLevel"] or 0) or int(r["SpellLevel"] or 0) for r in cfa.rows("SpellLevels")}
    out = [
        "-- SPDX-License-Identifier: GPL-3.0-or-later",
        "-- Copyright (C) 2024-2026 wealdly",
        "-- JustAC: the WoW Forever rotation guide's pages (UI/UIRotationGuide.lua), per class and",
        "-- talent tree. A page: levels = { from level, line }; before and each tab's fight = rows;",
        "-- spells = what the rows name: ranks = { spell id, trainer level } with rank 1 first, and for a",
        "-- talent the level the levelling build reaches it at, its node and its spell; quest = true for",
        "-- one a class quest gives.",
        "--",
        "-- GENERATED by tools/gen_forever_guide.py from tools/forever-guide/ and the Forever client's",
        "-- tables (build %s) - do not hand-edit. Skips on retail." % build,
        'local SpellDB = LibStub("JustAC-SpellDB", true)',
        "if not (SpellDB and SpellDB.IsForever and SpellDB.IsForever()) then return end",
        "",
        "SpellDB.ROTATION_GUIDE = {",
    ]
    for path in sorted(glob.glob(os.path.join(SRC_DIR, "*.toml"))):
        with open(path, "rb") as f:
            source = tomllib.load(f)
        cls = source.pop("class")
        quest, books = source.pop("quest", []), source.pop("books", [])
        mask = cfa.CLASS_MASK[cls.lower()]
        chains, _ = cfa.class_chains(mask)
        skill = {r["Spell"] for r in cfa.rows("SkillLineAbility") if int(r["ClassMask"] or 0) & mask}
        default, known = rotations.TREES[cls.lower()]
        missing = set(known) ^ set(source)
        if missing:
            sys.exit("%s: pages and trees differ: %s" % (cls, sorted(missing)))
        out += ["    %s = {" % cls, "        default = %s," % quote(default)]
        for key, page in source.items():
            out += Tree(cls, key, page, chains, skill, level, trees[cls], quest, books).lines(queue[cls, key])
        out.append("    },")
    text = "\n".join(out + ["}"]) + "\n"
    if "--print" in sys.argv:
        print(text, end="")
        return
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    print("wrote %s" % OUT)


if __name__ == "__main__":
    main()
