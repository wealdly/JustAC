#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Runs the requests of tools/forever_sim_bench.py in the MythicSim Forever engine.

The bench builds every request for the Go simulator (--sim). This module turns one into a request
for MythicSim (--mythic), a separate engine that is still maintained and has the current talent
trees, items and tuning, and hands its result back in the shape the bench reads. The checkout needs
tools/mythicsim-patches/justac.patch; build steps are in that folder's README.md.

What differs from a run in the Go simulator:
- Talents: the tree's levelling order in Data/Forever/TalentOrders.lua, cut to the level's points,
  not the Go simulator's preset build (whose talent trees are out of date for seven classes).
- Character sheet: MythicSim solves its base health, mana and crit from a character sheet. The Go
  simulator makes that sheet, with the same talents by name; those it does not have are reported.
- Items: MythicSim's own values. An item it does not have is left out of both and reported.
"""
import collections
import copy
import functools
import json
import os
import re
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TALENT_ORDERS = os.path.join(ROOT, "Data", "Forever", "TalentOrders.lua")
LOWEST_LEVEL = 10
MOST_TARGETS = 5
# The Go simulator's spec fields and options under MythicSim's names.
SPEC_FIELDS = {"feralDruid": "feralCatDruid", "feralTankDruid": "feralBearDruid", "smitePriest": "dpsPriest",
               "shadowPriest": "dpsPriest", "warrior": "dpsWarrior", "tankWarrior": "protectionWarrior"}
IMBUES = {"WindfuryImbue": "WindfuryWeapon", "FlametongueImbue": "FlametongueWeapon", "RockbiterImbue": "RockbiterWeapon"}
NOT_TAKEN = ("armor", "righteousFury")
WAND_CLASSES = ("ClassPriest", "ClassMage", "ClassWarlock")
# Talents the Go simulator has under an older name (letters and digits only, lower case).
OLD_TALENT_NAMES = {"coupdegrace": "improvedeviscerate", "efficientstrikes": "improvedsinisterstrike",
                    "starlightwrath": "improvedwrath", "holybinding": "bindingheal", "precision": "elementalprecision",
                    "bootknife": "cutthroat"}
# Ranks the engine keeps under the first rank's id.
ONE_RANK = {1785: 1784, 1786: 1784, 1787: 1784}
ROW_HEIGHT = 600   # a row of the client's talent grid; a node may sit a few units off its row


def plain(name):
    return re.sub(r"[^a-z0-9]", "", (name or "").lower())


@functools.lru_cache(maxsize=None)
def _trait_trees():
    import gen_forever_talents as talents
    trees, _build = talents.read_trees()
    return trees, dict((int(r["ID"]), (int(r["PosX"]), int(r["PosY"]))) for r in talents.load("TraitNode"))


def talent_layout(cls):
    """The client's three talent trees, left to right, each [(node, name, ranks)] by row and column:
    the order of the digits in a talent string."""
    trees, place = _trait_trees()
    tree = trees[cls.upper()]
    columns = sorted(set(place[node][0] for node in tree.name_by_node))
    # The two widest gaps between columns part the three trees.
    starts = [right for _, right in sorted((b - a, b) for a, b in zip(columns, columns[1:]))[-2:]]
    parts = [[], [], []]
    top = min(place[node][1] for node in tree.name_by_node)
    for node in tree.name_by_node:
        parts[sum(place[node][0] >= start for start in starts)].append(node)
    return [[(node, tree.name_by_node[node], tree.max_ranks[node]) for node in sorted(
        part, key=lambda node: (round((place[node][1] - top) / ROW_HEIGHT), place[node][0]))] for part in parts]


def talent_order(cls, tree):
    """[(node, ranks)] of the tree's levelling order (Data/Forever/TalentOrders.lua), or None."""
    with open(TALENT_ORDERS, encoding="utf-8") as handle:
        text = handle.read()
    block = re.search(r"^    %s = \{\n(.*?)^    \}" % cls.upper(), text, re.S | re.M)
    block = block and re.search(r"^        %s = \{\n(.*?)^        \}" % re.escape(tree), block.group(1), re.S | re.M)
    if not block:
        return None
    return [(int(node), int(ranks)) for node, ranks in re.findall(r"^            \{ (\d+), (\d+)", block.group(1), re.M)]


def level_points(cls, tree, level):
    """{node: ranks} after the level's points (level - 9) of the tree's levelling order, or None
    for a tree without one."""
    order = talent_order(cls, tree)
    if not order:
        return None
    left, points = max(level - 9, 0), collections.Counter()
    for node, ranks in order:
        take = min(ranks, left)
        points[node] += take
        left -= take
    return points


def talent_string(cls, points):
    return "-".join("".join(str(points.get(node, 0)) for node, _, _ in part).rstrip("0") for part in talent_layout(cls))


def points_of(cls, build):
    """{node: ranks} of a talent string in the client's layout."""
    out = {}
    for part, digits in zip(talent_layout(cls), (build.split("-") + ["", ""])[:3]):
        if len(digits) > len(part):
            raise SystemExit("--talents %s: a tree has more digits than the client's talent tree" % build)
        for (node, name, ranks), digit in zip(part, digits):
            if int(digit) > ranks:
                raise SystemExit("--talents %s: %s has %d ranks" % (build, name, ranks))
            out[node] = int(digit)
    return out


def points_by_name(cls, points):
    """Talent name -> ranks, every talent of the class a key (the bench's talent_points)."""
    return dict((name, points.get(node, 0)) for part in talent_layout(cls) for node, name, _ in part)


def points_from_go(go_trees, cls, build):
    """{node: ranks} of a Go simulator talent string, talent by talent by name; a talent the client's
    trees no longer have, or have with fewer ranks, loses those points."""
    ranks_of = {}
    for tree, digits in zip(go_trees, build.split("-")):
        for talent, digit in zip(tree["talents"], digits):
            ranks_of[plain(talent["name"])] = int(digit)
    out = {}
    for part in talent_layout(cls):
        for node, name, ranks in part:
            key = plain(name)
            out[node] = min(ranks, ranks_of.get(key, ranks_of.get(OLD_TALENT_NAMES.get(key), 0)))
    return out


def go_talents(go_trees, cls, points):
    """(the same talents in the Go simulator's own layout, [what it cannot take])."""
    want = dict((plain(name), (name, ranks)) for name, ranks in points_by_name(cls, points).items() if ranks)
    have, parts = {}, []
    for tree in go_trees:
        digits = ""
        for talent in tree["talents"]:
            name = plain(talent["name"])
            key = name if name in want else next((new for new, old in OLD_TALENT_NAMES.items() if old == name), name)
            ranks = min(want.get(key, ("", 0))[1], talent["maxPoints"])
            have[key] = max(have.get(key, 0), ranks)
            digits += str(ranks)
        parts.append(digits.rstrip("0"))
    lost = ["%s %d of %d" % (name, have.get(key, 0), ranks) for key, (name, ranks) in want.items() if have.get(key, 0) < ranks]
    return "-".join(parts), sorted(lost)


def needs_go(args):
    """Why this run needs the Go simulator (an option MythicSim does not have), or None."""
    if args.mobs_die:
        return "--mobs-die"
    if args.walk_in:
        return "--walk-in"
    if args.pull:
        return "--pull"
    if args.context == "live":
        return "--context live"
    if args.mobs > MOST_TARGETS:
        return "more than %d targets" % MOST_TARGETS
    if any(setup.strip().startswith("file:") for setup in args.gear.split(",")):
        return "a character file"
    if min(int(level) for level in args.levels.split(",")) < LOWEST_LEVEL:
        return "a level below %d (all levels of this run)" % LOWEST_LEVEL
    return None


def pressable(prepared):
    """{(spell id, tag): spell} the prepared character can press."""
    out = {}
    for spell in prepared["player"]["spells"]:
        ident, flags = spell.get("action_id") or {}, spell.get("flags") or []
        if ident.get("spell_id") and "SpellFlagAPL" in flags and "SpellFlagUnlearned" not in flags:
            out[(ident["spell_id"], ident.get("tag", 0))] = spell
    return out


def aura_name(label):
    """An aura's client name from the engine's label: "Rend-1", "Sunder Armor (Player)"."""
    return re.sub(r"( \([^)]*\)|-bench.*|-\d+)+$", "", label or "").lower()


class Ids:
    """List id -> MythicSim action and aura ids, in the shape of the bench's IdMap.

    The engine gives a spell the client id of the rank the character knows and says what it
    registered, so nothing is read from its source: an id is matched through the client's rank
    chain, then by the client's name. `characters`: Engine.prepared of every level run."""

    def __init__(self, characters, cfg, chains, name_of, level_of, fixed_ids, unmodelled):
        self.chains, self.name_of, self.fixed_ids, self.unmodelled = chains, name_of, fixed_ids, unmodelled
        self.cfg = dict(cfg, self_auras=set(), aura_tags={})
        self.notes = {}
        self.pressed = [pressable(c) for c in characters]
        self.spells = {}   # spell id -> {tag: spell}, over every level
        for pressed in self.pressed:
            for (sid, tag), spell in pressed.items():
                self.spells.setdefault(sid, {})[tag] = spell
        self.auras = []    # one {spell id: {(unit, tag, label)}} a level
        for character in characters:
            found = {}
            for unit in ("player", "target"):
                for aura in character[unit]["auras"]:
                    ident = aura.get("action_id") or {}
                    if ident.get("spell_id"):
                        found.setdefault(ident["spell_id"], set()).add((unit, ident.get("tag", 0), aura["label"]))
            self.auras.append(found)
        # Every client rank chain; which rank a level has is what the engine registered there.
        # A single level for the whole chain: the engine's own levels decide, not the client's.
        self.tables = [(list(chain), [1 if i in self.spells else max(level_of(i), 1) for i in chain])
                       for chain in {tuple(c) for c in chains.values()} if len(chain) > 1]

    def _match(self, jid, known):
        """The ids of `known` that are this spell: a rank of it, else one with its client name."""
        chain = self.chains.get(jid) or [jid]
        found = [i for i in chain if i in known]
        if found:
            return found
        name = self.name_of(jid)
        return sorted(i for i in known if name and self.name_of(i) == name)

    def action(self, jid):
        if jid in self.unmodelled:
            self.notes[jid] = "unmodelled: " + self.unmodelled[jid]
            return None
        found = self._match(jid, self.spells)
        if not found:
            # Kept, so that the converter says why: not learned yet, a talent not taken, or missing.
            self.notes[jid] = "MythicSim registers no rank of it"
            return {"id": jid, "tag": 0, "dot": False}
        tags = self.spells[found[-1]]
        tag = 0 if 0 in tags else min(tags)
        self.notes[jid] = "MythicSim id %d%s" % (found[-1], "" if len(found) == 1 else ", the rank chosen per level")
        # A next-swing attack has a queue aura under the action's own id and tag.
        swing = bool(tag) and any(tag == t for level in self.auras for _, t, _ in level.get(found[-1], ()))
        return {"id": found[-1], "tag": tag, "dot": bool(tags[tag].get("dot")), "swing": swing}

    def aura(self, jid):
        """(aura id, is it a damage over time timer, what is wrong with it or None)."""
        action = self.action(jid)
        if action and action["dot"]:
            return action["id"], True, None
        every = {}
        for level in self.auras:
            for sid, where in level.items():
                every.setdefault(sid, set()).update(where)
        found = self._match(jid, every)
        if not found:
            name = (self.name_of(jid) or "").lower()
            found = sorted(sid for sid, where in every.items() if name and any(aura_name(l) == name for _, _, l in where))
        if not found:
            return jid, False, "aura %d is not in MythicSim for this character: reads as never active" % jid
        aid = found[-1]
        # Does the aura carry the id of the rank the character casts, at every level that has one?
        cast = [([i for i in found if any(i == sid for sid, _ in pressed)], level)
                for level, pressed in zip(self.auras, self.pressed)]
        chain = set(self.chains.get(jid) or [jid])
        own = [any(sid in chain for sid, _ in pressed) for pressed in self.pressed]
        ranked = any(own) and all(ids and ids[-1] in level for (ids, level), has in zip(cast, own) if has)
        if not ranked:
            if len(found) > 1:
                return aid, False, "aura %d has ids %s in MythicSim, none of them its spell's: %d is read" % (jid, found, aid)
            self.fixed_ids.add(aid)
        where = every[aid]
        tags = {tag for _, tag, _ in where}
        if 0 not in tags:
            self.cfg["aura_tags"][jid] = min(tags)
        if {unit for unit, _, _ in where} == {"player"}:
            self.cfg["self_auras"].add(aid)
        return aid, False, None


class Engine:
    def __init__(self, checkout, go_cli, go_sim, environment, low_priority, timeout):
        self.checkout, self.go_cli, self.environment, self.low_priority, self.timeout = (
            checkout, go_cli, environment, low_priority, timeout)
        built = [os.path.join(checkout, "target", "release", name) for name in ("forever-engine.exe", "forever-engine")]
        self.exe = next((path for path in built if os.path.isfile(path)), None)
        if not self.exe:
            raise SystemExit("no built forever-engine in %s: see tools/mythicsim-patches/README.md" % checkout)
        with open(os.path.join(checkout, "data", "proto-schema.json"), encoding="utf-8") as handle:
            rows = json.load(handle)["enums"]["proto.Stat"]
        rows = rows if isinstance(rows, list) else rows.get("values", rows)
        self.stats = dict(rows) if isinstance(rows, dict) else dict((r["name"], r["number"]) for r in rows)
        with open(os.path.join(go_sim, "proto", "common.proto"), encoding="utf-8") as handle:
            block = re.search(r"enum Stat \{.*?\n\}", handle.read(), re.S).group(0)
        self.go_stats = dict((name, int(number)) for name, number in re.findall(r"\b(Stat\w+) = (\d+);", block))
        self.items = set()
        for name in ("items.jsonl", "forever-client-items.jsonl", "forever-live-items.jsonl"):
            self.items.update(row["id"] for row in self._rows(name))
        self.suffix_names = dict((row["id"], row["name"]) for row in self._rows("forever-random-enchantments.jsonl"))
        self.suffixes = dict((row["id"], row["enchantments"]) for row in self._rows("forever-random-enchantment-items.jsonl"))
        self.notes = []   # what a request lost on the way, once each

    def _rows(self, name):
        with open(os.path.join(self.checkout, "data", name), encoding="utf-8") as handle:
            return [json.loads(line) for line in handle if line.strip()]

    def note(self, text):
        if text not in self.notes:
            self.notes.append(text)

    def suffix(self, item, wanted):
        """The random suffix `wanted` (its name) as the item rolls it: of the several of that name an
        item may roll, the middle one, or None."""
        found = [i for i in self.suffixes.get(item, ()) if self.suffix_names.get(i) == wanted]
        return found[len(found) // 2] if found else None

    def equipment(self, items, suffixes):
        """The bench's item specs as MythicSim has them; `suffixes`: item id -> the suffix name it wears."""
        out = []
        for spec in items:
            item = spec.get("id")
            # The bench's own copy of an item, with the suffix's stats in it.
            real = item - 1700000000 if item and item > 1700000000 else item
            if real and real not in self.items:
                self.note("item %d is not in its data: that slot is empty" % real)
                real = None
            if not real:
                out.append({})
                continue
            spec = {"id": real}
            if suffixes.get(real):
                suffix = self.suffix(real, suffixes[real])
                if suffix:
                    spec["randomSuffix"] = suffix
                else:
                    self.note("item %d does not roll %r there: worn without it" % (real, suffixes[real]))
            out.append(spec)
        return out

    def character_sheet(self, request):
        """The Go simulator's character sheet for the request, wearing only what both simulators have."""
        request = copy.deepcopy(request)
        player = request["raid"]["parties"][0]["players"][0]
        items = player["equipment"]["items"]
        player["equipment"]["items"] = [spec if kept else {} for spec, kept in zip(items, self.equipment(items, {}))]
        with tempfile.TemporaryDirectory(prefix="jac_simbench_") as folder:
            infile = os.path.join(folder, "requests.json")
            with open(infile, "w", encoding="utf-8") as handle:
                json.dump([request], handle)
            done = subprocess.run([self.go_cli, "spells", "--infile", infile], capture_output=True, text=True,
                                  timeout=self.timeout, env=self.environment(), **self.low_priority())
        dump = json.loads(done.stdout)[0] if done.returncode == 0 else {}
        if not dump.get("sheet"):
            raise SystemExit("the Go simulator gives no character sheet: rebuild it with the current "
                             "tools/forever-sim-patches/local.patch. %s" % done.stderr.strip()[-200:])
        sheet, base = dump["sheet"], dump["base"]
        return {"level": player["level"], "attributes": [round(x) for x in sheet[:5]], "base": [round(x) for x in base[:5]],
                "health": round(sheet[5]), "mana": round(sheet[6]), "meleeCrit": round(sheet[7], 2),
                "spellCrit": [round(sheet[8], 2)] * 6}

    def request(self, request, sheet, talents, suffixes):
        """The bench's request as MythicSim takes it."""
        out = copy.deepcopy(request)
        player = out["raid"]["parties"][0]["players"][0]
        player["equipment"] = {"items": self.equipment(player["equipment"]["items"], suffixes)}
        for key in ("knownSpells", "consumes", "database"):
            player.pop(key, None)
        for key in [k for k, v in player.items() if isinstance(v, dict) and "options" in v]:
            options = dict((k, v) for k, v in player.pop(key)["options"].items() if k not in NOT_TAKEN)
            if "stance" in options:
                options["defaultStance"] = options.pop("stance")
            if player["class"] == "ClassWarrior":
                options["useBattleShout"] = True   # the engine casts the warrior's own shout only then
            if "mainHandImbue" in options:
                options["imbueMh"] = IMBUES[options.pop("mainHandImbue")]
            player[SPEC_FIELDS.get(key, key)] = {"options": {"classOptions": options}}
        player.update(buffs={}, characterSheet=sheet, talentsString=talents, reactionTimeMs=100)
        if player["class"] in WAND_CLASSES:
            player["wandAutoAttack"] = True
        for action in player["rotation"].get("prepullActions", []):
            action.get("action", {}).get("castSpell", {}).pop("target", None)

        def rename(node):
            if isinstance(node, dict):
                if isinstance(node.get("spellId"), int):
                    node["spellId"] = ONE_RANK.get(node["spellId"], node["spellId"])
                if node.get("autoType") in ("MainHand", "OffHand", "Ranged"):
                    node["autoType"] += "Auto"
                for value in node.values():
                    rename(value)
            elif isinstance(node, list):
                for value in node:
                    rename(value)
        rename(player["rotation"])
        out["raid"].update(buffs={}, debuffs={})
        out["raid"]["parties"][0]["buffs"] = {}
        if "executeProportion35" in out["encounter"]:
            # Its phases follow each other from 90% down, so one left out holds back all the later ones.
            out["encounter"].update(executeProportion45=0.45, executeProportion90=0.9)
        for target in out["encounter"]["targets"]:
            stats = [0] * (max(self.stats.values()) + 1)
            for name, index in self.go_stats.items():
                value = target["stats"][index] if index < len(target["stats"]) else 0
                if value:
                    stats[self.stats[name]] = value   # a KeyError: a target stat MythicSim lacks
            target["stats"] = stats
        out["simOptions"] = {"iterations": request["simOptions"]["iterations"],
                             "randomSeed": str(request["simOptions"]["randomSeed"])}
        return out

    def _call(self, command, request, folder, name):
        infile = os.path.join(folder, name + ".mythic.request.json")
        outfile = os.path.join(folder, name + ".mythic.result.json")
        with open(infile, "w", encoding="utf-8") as handle:
            json.dump(request, handle, indent=1)
        if os.path.exists(outfile):
            os.remove(outfile)   # --keep: a refusal writes nothing, and an older run's result is not its answer
        done = subprocess.run([self.exe, command, "--request", infile, "--outfile", outfile]
                              + (["--gate"] if command == "sim" else []), capture_output=True, text=True,
                              encoding="utf-8", errors="replace", timeout=self.timeout,
                              env=dict(self.environment(), WOWSIM_LEAVE_OUT_TANK_EFFECTS="1", WOWSIM_MEASURED_PUSHBACK="1"),
                              **self.low_priority())
        for reason in re.findall(r"^left out: (.*)$", done.stderr or "", re.M):
            self.note("not in the fight: %s" % reason.strip())
        for text in (lambda: open(outfile, encoding="utf-8").read(), lambda: done.stdout):
            try:
                return json.loads(text()), done
            except (OSError, ValueError):
                continue   # a refusal is printed, not written
        return {}, done

    @staticmethod
    def refusal(answer, done):
        """Why the engine did not run a request, in its own words."""
        for refusal in [answer.get("refusal")] + list(answer.get("refusals") or []):
            if refusal:
                return "MythicSim refuses it: %s (%s)" % (refusal.get("reason"), refusal.get("code"))
        return "MythicSim failed: %s" % (done.stderr or done.stdout).strip()[-300:]

    def prepared(self, request):
        """The character as MythicSim prepares it: its spells and auras, and the target's auras."""
        with tempfile.TemporaryDirectory(prefix="jac_simbench_") as folder:
            answer, done = self._call("prepare", request, folder, "spells")
        prepared = answer.get("prepared") if isinstance(answer.get("prepared"), dict) else answer
        if not isinstance(prepared.get("player"), dict):
            raise SystemExit(self.refusal(answer, done))
        return prepared

    def run(self, request, keep, label):
        """(result, None) or (None, error), as the bench's run_cli."""
        if not keep:
            with tempfile.TemporaryDirectory(prefix="jac_simbench_", ignore_cleanup_errors=True) as folder:
                return self.run(request, folder, label)
        os.makedirs(keep, exist_ok=True)
        try:
            answer, done = self._call("sim", request, keep, re.sub(r"[^A-Za-z0-9]+", "_", label))
        except subprocess.TimeoutExpired:
            return None, "the simulator did not finish within %d s (a rotation that never advances time)" % self.timeout
        if not answer.get("result"):
            return None, self.refusal(answer, done)
        return answer["result"], None
