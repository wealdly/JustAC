# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The offline list bench's setup checks, without the simulator: what a setup can never use
(stance and equipment, from the client's own spell data), the pack request, and the
damage-taken and fixed-pull readings of a result.

Run: python tools/test_forever_sim_bench.py
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import forever_sim_bench as bench  # noqa: E402

NAMES = {6572: "Revenge", 23922: "Shield Slam", 772: "Rend", 1680: "Whirlwind", 2458: "Berserker Stance",
         5019: "Shoot"}
ONE_HAND = bench.LOADOUTS["warrior"]["shield"]["weapon"]["subclasses"]
TWO_HAND = bench.LOADOUTS["warrior"]["2h"]["weapon"]["subclasses"]


def why(entries, stance, subclasses, shield, wand=False):
    return dict(bench.usability_problems([{"id": i} for i in entries], NAMES, stance, subclasses, shield, wand))


def pack_rules(data):
    return bench.RuntimeRules(data, "warrior", "fury", 0, False, True)


def value_of(node, facts):
    """A simulator condition read against facts (value name -> what the simulator would answer)."""
    (kind, body), = node.items()
    if kind == "const":
        return {"true": True, "false": False}.get(body["val"], body["val"])
    if kind == "not":
        return not value_of(body["val"], facts)
    if kind in ("and", "or"):
        return (all if kind == "and" else any)(value_of(v, facts) for v in body["vals"])
    if kind == "cmp":
        def number(side):
            raw = value_of(side, facts)
            return float(str(raw).rstrip("s"))
        lhs, rhs = number(body["lhs"]), number(body["rhs"])
        return {"OpLt": lhs < rhs, "OpLe": lhs <= rhs, "OpGt": lhs > rhs, "OpGe": lhs >= rhs,
                "OpEq": lhs == rhs, "OpNe": lhs != rhs}[body["op"]]
    return facts[kind]


def check_negated_gates():
    """`neg` turns the answer of every gate the simulator can read, whatever its type."""
    class Ids:
        cfg = {"stealth": {"aura": 1787}}
        literals, harvest, notes = {1787, 100}, {}, {}
        name_of = staticmethod(lambda sid: None)
        action = staticmethod(lambda sid: {"id": sid, "tag": 0})
        aura = staticmethod(lambda sid: (sid, False, None))
    gates = [{"t": "stealth"}, {"t": "buff", "id": 100}, {"t": "debuff", "id": 100},
             {"t": "debuff", "id": 100, "op": "<", "n": 3}, {"t": "stack", "id": 100, "op": ">=", "n": 2},
             {"t": "execute", "op": "<", "pct": 20}, {"t": "execute", "op": "<", "pct": 50},
             {"t": "health", "op": "<", "pct": 50}, {"t": "power", "res": "rage", "op": ">=", "n": 30},
             {"t": "power", "res": "mana", "op": ">=", "n": 30, "ispct": True},
             {"t": "resource", "res": "combo_points", "op": ">=", "n": 3}, {"t": "cd", "id": 100},
             {"t": "known", "id": 100}, {"t": "group"}, {"t": "targets", "op": ">=", "n": 3},
             {"t": "cast", "id": 100, "op": "<=", "n": 1}, {"t": "swing", "op": ">", "n": 1},
             {"t": "near", "n": 5}, {"t": "flee"}, {"t": "hit"}, {"t": "totem", "slot": 1},
             {"t": "starved"}, {"t": "unconfirmed"}]
    gates += [{"t": "any", "g": gates[1:4]}, {"t": "all", "g": gates[1:4]}]
    low = dict.fromkeys(("auraIsActive", "dotIsActive", "isExecutePhase", "spellIsReady", "spellIsKnown"), False)
    high = dict.fromkeys(low, True)
    numbers = ("dotRemainingTime", "auraNumStacks", "remainingTimePercent", "currentHealthPercent", "currentRage",
               "currentManaPercent", "currentComboPoints", "numberTargets", "spellCastTime", "autoTimeToNext",
               "currentTime", "totemRemainingTime")
    low.update(dict.fromkeys(numbers, 0))
    high.update(dict.fromkeys(numbers, 99))
    wrong = []
    for engagement in ("melee", "caster"):
        conv = bench.Converter(Ids, {}, engagement, None)
        for g in gates:
            for facts in (low, high):
                plain, turned = (value_of(conv.gate(x), facts) for x in (g, dict(g, neg=True)))
                if plain is turned:
                    wrong.append((engagement, g["t"], plain))
    assert not wrong, "negated gates read as written: %s" % sorted(set(wrong))


def check_group_hits():
    """A tank holds a grouped target: it never reaches a caster, who is not being hit."""
    bench.GROUP.update(on=True, tank=False)
    try:
        conv = bench.Converter(None, {}, "caster", None)
        assert conv.gate({"t": "hit"}) == {"const": {"val": "false"}}, "a held target hits nobody else"
        assert conv.gate({"t": "near", "n": 5}) == {"const": {"val": "false"}}, "it stays with the tank"
        bench.GROUP["tank"] = True
        conv = bench.Converter(None, {}, "caster", None)
        assert conv.gate({"t": "hit"}) != {"const": {"val": "false"}}, "the tank itself is hit"
    finally:
        bench.GROUP.update(on=False, tank=False)


def check_registered_spells():
    """An entry the simulator registers no spell for is left out and said so, never "exact: cast"."""
    class Ids:
        cfg, notes, tables = {}, {}, []
        name_of = staticmethod({30146: "Demonic Pact"}.get)
        action = staticmethod(lambda sid: {"id": sid, "tag": 1 if sid == 78 else 0})
    entries = [{"id": 1949, "gates": []}, {"id": 686, "gates": []}, {"id": 78, "gates": []}]
    conv = bench.Converter(Ids, {1949: "Hellfire"}, "caster", None, registered=[(40, {(686, 0), (78, 1)}, None)])
    cast = [item["action"]["castSpell"]["spellId"]["spellId"] for item in conv.convert(entries)["priorityList"]]
    assert cast == [686, 78], cast
    said = [(status, text) for line, status, text in conv.report if "Hellfire" in line]
    assert said == [(bench.LOST, "LINE OMITTED: the simulator registers no spell for it (id 1949)")], said
    # Not learned yet, or a talent the build lacks, is no gap of the simulator's.
    early = bench.Converter(Ids, {}, "caster", None, registered=[(20, set(), {"Demonic Pact": 0})])
    early.convert([{"id": 1949, "gates": []}, {"id": 30146, "gates": []}])
    assert [(s, t) for _, s, t in early.report] == [
        (bench.EXACT, "left out: learned at level 30"), (bench.EXACT, "left out: a talent the level's build does not take")], \
        early.report
    racial = bench.Converter(Ids, {}, "caster", None, registered=[(40, set(), {})])
    racial.convert([{"id": 20554, "gates": []}])
    assert [(s, t) for _, s, t in racial.report] == [(bench.EXACT, "left out: a racial this character does not have")]
    # The tag is part of the spell: the swing is no proof of the queued press.
    conv = bench.Converter(Ids, {}, "caster", None, registered=[(40, {(78, 0)}, None)])
    assert not conv.convert(entries)["priorityList"]
    # Without the simulator's answer (an older executable) everything named counts, as before.
    assert len(bench.Converter(Ids, {}, "caster", None).convert(entries)["priorityList"]) == 3

    # A rank the simulator never registers (Ferocious Bite's level 60 book rank, 31018) is not the
    # level's rank: the highest one it does register is. A family it registers none of is left alone.
    family = [([22828, 22829, 31018], [48, 56, 60]), ([11, 12], [1, 50])]
    cast = {"castSpell": {"spellId": {"spellId": 31018}}}
    tables = bench.registered_tables(family, {(22828, 0), (22829, 0)})
    assert bench.ranks_for_level(cast, tables, 60)["castSpell"]["spellId"]["spellId"] == 22829
    assert bench.rank_at(11, tables, 60) == 12
    assert bench.registered_tables(family, None) == family

    casts = {"695": (3.0, 90.0), "78:1": (0.0, 0.0), "5308": (0.0, 40.0), "20187": (1.0, 9.0)}
    names = {686: "Shadow Bolt", 695: "Shadow Bolt", 78: "Heroic Strike", 5308: "Execute", 172: "Corruption",
             20271: "Judgement", 20187: "Judgement of Righteousness", 1719: "Recklessness"}
    placed = [(i, i == 1719, i) for i in (686, 78, 5308, 172, 20271, 1719)]
    # The client's Bane of Agony is the simulator's Curse of Agony: known by the action it became.
    placed.append((980, False, 6217))
    casts["6217"], names[980], names[6217] = (1.0, 0.0), "Bane of Agony", "Curse of Agony"
    assert bench.never_cast(placed, casts, names.get) == [
        "Heroic Strike (78)", "Corruption (172)", "Recklessness (1719, held by the queue's rules)"], \
        "never pressed: another rank, damage alone (Execute) or the judged seal's own spell counts as pressed"


def check_registered_on_the_simulator(sim):
    """The real command, on real requests: what a level's character has and what the source only names."""
    cli = next((p for p in (os.path.join(sim, n) for n in ("wowsimcli.exe", "wowsimcli")) if os.path.isfile(p)), None)
    if not cli:
        return
    creatures, _ = bench.expected_creatures(sim)
    scenario = {"name": "even", "target_level": 40, "elite": False,
                "_armor_idx": bench.stat_index(sim, "StatArmor"), "_health_idx": bench.stat_index(sim, "StatHealth")}

    def spells(cls):
        request = bench.build_request(cls, 40, "", ([{}] * 17, [], {}), scenario, creatures, {"type": "TypeAPL"}, 1, 1)
        return bench.registered_spells(cli, request)
    rogue = spells("rogue")
    assert (8621, 0) in rogue and not any(i == 408 for i, _ in rogue), "Sinister Strike 6, no Kidney Shot"
    assert not any(i == 710 for i, _ in spells("warlock")), "no Banish"
    import contextlib
    import io
    with contextlib.redirect_stderr(io.StringIO()) as said:
        assert bench.registered_spells(sys.executable, {"no": "such command"}) is None
    assert "spells" in said.getvalue() and "older" in said.getvalue(), said.getvalue()


def check_fight_options():
    """The group-fight options shape the request; without them it is the one it always was."""
    scenario = {"name": "x", "target_level": 40, "elite": False, "_armor_idx": 26, "_health_idx": 34}
    creatures = {40: (1000.0, 50.0, 1000.0)}

    def encounter(**extra):
        return bench.build_request("mage", 40, "", ([], [], {}), dict(scenario, **extra), creatures, {}, 1, 1)["encounter"]
    before = dict(bench.PULL)
    try:
        assert encounter()["useHealth"] and "durationVariation" not in encounter()
        short = encounter(seconds=4.0)
        assert not short["useHealth"] and short["duration"] == 4.0 and short["durationVariation"] == 2.0, short
        assert [short["executeProportion%d" % p] for p in (20, 25, 35)] == [0.2, 0.25, 0.35], "health falls with time"
        # A fight of fixed length reports damage per second over it, never a kill time.
        result = {"iterationsDone": 1, "encounterMetrics": {"targets": []}, "avgIterationDuration": 4.0, "raidMetrics": {
            "parties": [{"players": [{"dps": {}, "actions": [{"id": {"spellId": 1}, "targets": [{"damage": 80.0}]}]}]}]}}
        fixed = bench.summarize(result, 2.0, seconds=4.0)
        assert fixed["dps"] == 20.0 and fixed["kill"] != fixed["kill"]

        bench.PULL.update(mobs=3)
        assert not encounter()["useHealth"] and "executeProportion20" not in encounter(), "a fixed pull, as before"
        bench.PULL.update(die=True)
        dying = encounter()
        assert dying["useHealth"] and [t["stats"][34] for t in dying["targets"]] == [1000.0] * 3, "own health each"
        assert bench.summarize(result, 2.0)["kill"] == 4.0
        env = bench.sim_environment()
        assert env["WOWSIM_PACK_DEATHS"] == "1" and env["WOWSIM_FIXED_PULL"] == ""
        assert env["WOWSIM_WAND_WAITS"] == "1", "a wand never shoots before the opening cast"
        bench.PULL.update(die=False, by="me")
        assert bench.sim_environment()["WOWSIM_FIXED_PULL"] == "me"
        bench.PULL.update(by="ally")
        env = bench.sim_environment()
        assert env["WOWSIM_FIXED_PULL"] == "" and env["WOWSIM_WAND_WAITS"] == "1"
    finally:
        bench.PULL.update(before)

    # A dying pack brings back the dying-target rules, for its last enemy or the current one.
    data = {"early_armor_trees": {}, "higher_level": 3, "dot_floor": 35, "fast_floor": 70, "long_fight": 20,
            "frontal": {}, "dots": {}, "area_dots": {5740}, "delayed": set(), "tank_trees": {}, "threat": {}}
    fixed, dying = (bench.RuntimeRules(data, "warlock", "destruction", 0, False, True, dying=d) for d in (False, True))
    last = {"remainingTimePercent": 0.1, "numberTargets": 1}
    assert fixed.hold({"id": 5740})[0] is None
    held = dying.hold({"id": 5740})[0]
    assert value_of(held, last) is False and value_of(held, dict(last, numberTargets=2)) is True
    yes = {"const": {"val": "true"}}
    conv = bench.Converter(None, {}, "caster", None)
    assert fixed.dot(conv, {"id": 172}, yes)[0] == yes
    assert value_of(dying.dot(conv, {"id": 172}, yes)[0], last) is False

    # A grouped short fight holds damage over time for 20 s, but not at a pull of the player's own.
    bench.GROUPED["on"] = True
    try:
        for by, starts in ((None, False), ("ally", False), ("me", True)):
            bench.PULL["by"] = by
            rules = bench.RuntimeRules(data, "warlock", "destruction", 0, False, False)
            value = rules.dot(conv, {"id": 172}, yes)[0]
            assert value_of(value, {"currentTime": 0, "remainingTimePercent": 1}) is starts, by
            assert value_of(value, {"currentTime": 2, "remainingTimePercent": 0.8}) is False, by
    finally:
        bench.GROUPED["on"] = False
        bench.PULL.update(before)


def check_live_context():
    """--context live: the list the queue shows for the enemies left, by the count each entry is for."""
    lists = {"st": [{"id": 1}], "aoe": [{"id": 3, "gates": [{"t": "group"}]}]}
    live = bench.live_entries(lists)
    shown = {}
    for enemies in (1, 2, 3, 5):
        shown[enemies] = [e["id"] for e in live if all(
            {"<": enemies < g["n"], ">=": enemies >= g["n"], "=": enemies == g["n"]}[g["op"]]
            for g in e["gates"] if g["t"] == "targets")]
    assert shown == {1: [1], 2: [3], 3: [3], 5: [3]}, "no cleave list: two enemies read the area list (CTX_FALLBACK)"
    assert lists["aoe"][0]["gates"] == [{"t": "group"}], "the lists themselves are left alone"


def check_openers():
    """SpellQueue._IsForeverOpener and _OrderPullsByHit: the hardcast with the biggest whole damage."""
    estimates = {133: [100, 0, 1, 60, 1.0, 3, 1, 20, 0, 0, 4], 116: [90, 2, 30, 40, 0.5, 5], 172: [0, 0, 1, 60, 0, 6, 1, 500, 0, 0, 12, 1],
                 2136: [900, 0, 1, 60, 0, 3]}
    cast = {133: 3.0, 116: 2.5, 172: 2.0, 2136: 0.0, 11366: 6.0}
    entries = [{"id": i, "gates": []} for i in (116, 172, 2136, 11366, 133)]

    def order(entries, power=(), level=60):
        return [e["id"] for e in bench.opener_entries(entries, level, dict(power), estimates, {}, cast)]
    # An instant, a measure-only estimate and a spell with no estimate are never openers.
    assert order(entries) == [133, 116], "100 + 20 beats 90 + 2 x 10"
    assert order(entries, {8: 100}) == [116, 133], "Frost power is Frostbolt's: 110 + 50 beats 120"
    assert order(entries, level=20) == [133], "a rank above the level is not known"
    # The highest rank the level knows is the one priced; unknown, the list's order decides.
    chains = {133: [133, 143]}
    assert [e["id"] for e in bench.opener_entries(entries, 60, {}, estimates, chains, {**cast, 143: 3.0})] == [116], \
        "rank 143 has no estimate here, so it is no candidate"
    # An ally's fight has begun: 120 over 5 s in a 3 s cast is 40 a second, 110 in 2.5 s is 44. Of
    # damage over 12 s only 5 s land.
    ally = {**estimates, 348: [10, 0, 1, 60, 0, 3, 1, 240, 0, 0, 12]}
    pulls = [{"id": i, "gates": []} for i in (133, 116, 348)]
    timing = {**cast, 348: 2.0}
    assert [e["id"] for e in bench.opener_entries(pulls, 60, {}, ally, {}, timing)] == [348, 133, 116]
    assert [e["id"] for e in bench.opener_entries(pulls, 60, {}, ally, {}, timing, 5)] == [348, 116, 133]
    ally[348][10] = 0
    assert [e["id"] for e in bench.opener_entries(pulls, 60, {}, ally, {}, timing, 5)] == [133, 116, 348], \
        "an unknown duration keeps list order"
    # A fight alone beside a pet: the entries marked petPull the level has open, in list order.
    banes = entries + [{"id": 603, "gates": [], "petPull": True}, {"id": 980, "gates": [], "petPull": True}]
    pets = lambda level, out: [e["id"] for e in bench.opener_entries(banes, level, {}, estimates, {}, cast, pet_pull=out)]
    assert pets(60, True) == [603, 980] and pets(20, True) == [980], "Bane of Doom is learned at 60"
    assert [e["id"] for e in bench.opener_entries(banes, 60, {}, estimates, {}, cast, pet_pull=True, held={603})] == [980], \
        "on an ordinary enemy Bane of Doom is held"
    assert pets(60, False) == [133, 116] and pets(4, True) == [133], "without one, or before the Banes: the hardcast"
    # A condition that only shortens the cast, a buff to wait for and a swing are no bar to it.
    gates = [{"t": "stack", "id": 1, "castOnly": True}, {"t": "any", "g": [{"t": "stack", "castOnly": True}]},
             {"t": "buff", "id": 2}, {"t": "swing", "op": ">", "n": 1}, {"t": "buff", "id": 3, "neg": True}]
    assert bench.opener_entries([{"id": 133, "gates": gates}], 60, {}, estimates, {}, cast)[0]["gates"] == gates[-1:]

    class Ids:
        cfg, notes, tables = {}, {}, []
        action = staticmethod(lambda sid: {"id": sid, "tag": 0})
    conv = bench.Converter(Ids, {}, "caster", None)
    rotation = conv.convert(entries[:1], openers=[entries[4]], walk=25)["priorityList"]
    first = rotation[0]["action"]
    assert first["castSpell"]["spellId"]["spellId"] == 133
    assert value_of(first["condition"], {"currentTime": 0}) is True and value_of(first["condition"], {"currentTime": 1}) is False
    assert "move" in rotation[1]["action"], "walks in after the opener"
    assert rotation[2]["action"]["castSpell"]["spellId"]["spellId"] == 116
    assert [jid for jid, _held, _action in conv.placed] == [116], "the opener line is no list entry"


def check_walk_in():
    """--walk-in: a melee tree starts at range, so what needs the target near waits for the walk."""
    bench.PULL["walk"] = 26
    try:
        conv = bench.Converter(None, {}, "melee", None)
        near = conv.gate({"t": "near", "n": 5})
        assert value_of(near, {"currentTime": 2.9}) is False and value_of(near, {"currentTime": 3.1}) is True
        request = bench.build_request("warrior", 40, "", ([], [], {}), {
            "name": "x", "target_level": 40, "elite": False, "_armor_idx": 26, "_health_idx": 34},
            {40: (1000.0, 50.0, 1000.0)}, {}, 1, 1)
        assert request["raid"]["parties"][0]["players"][0]["distanceFromTarget"] == 26
        assert bench.approach_seconds({"engagement": "melee"}) == 0.0, "the player walks, not the target"
    finally:
        bench.PULL["walk"] = 0
    assert bench.engagement_of("melee")["distance"] is None


def check_long_pack_and_held_label():
    """A dying pack may last longer than one fight's cap; an entry its own gate shuts is not "held"."""
    result = {"iterationsDone": 1, "avgIterationDuration": 202.1, "encounterMetrics": {"targets": []}, "raidMetrics": {
        "parties": [{"players": [{"dps": {}, "actions": [{"id": {"spellId": 1}, "targets": [{"damage": 2021.0}]}]}]}]}}
    before = dict(bench.PULL)
    try:
        bench.PULL.update(mobs=3, die=True)
        assert abs(bench.summarize(result, 2.0)["dps"] - 10.0) < 1e-9
        nominal = bench.summarize(dict(result, avgIterationDuration=600.0), 2.0)["kill"]
        assert nominal != nominal, "a build that does not report the real length"
    finally:
        bench.PULL.clear()
        bench.PULL.update(before)

    class Ids:
        cfg, notes, tables = {}, {}, []
        name_of = staticmethod({}.get)
        action = staticmethod(lambda sid: {"id": sid, "tag": 0})
    conv = bench.Converter(Ids, {120: "Cone of Cold"}, "caster", None)
    never = conv.const("false")
    conv.gate = lambda gate: never
    conv.convert([{"id": 120, "gates": [{"t": "near", "n": 10}]}])
    assert [(jid, held) for jid, held, _ in conv.placed] == [(120, False)], conv.placed


def check_run_leaves_no_folder():
    """A bench run is thousands of simulations; each left its request folder in the temp folder."""
    def simulate(command, **_):
        Path(command[command.index("--outfile") + 1]).write_text('{"dps": 1}', encoding="utf-8")
        return subprocess.CompletedProcess(command, 0, "", "")

    real_run, real_temp = bench.subprocess.run, tempfile.tempdir
    with tempfile.TemporaryDirectory() as parent:
        bench.subprocess.run, tempfile.tempdir = simulate, parent
        try:
            assert bench.run_cli("cli", {}, None, "a run") == ({"dps": 1}, None)
            assert os.listdir(parent) == [], "the run left %s behind" % os.listdir(parent)
            keep = os.path.join(parent, "kept")
            assert bench.run_cli("cli", {}, keep, "a run") == ({"dps": 1}, None)
            assert sorted(os.listdir(keep)) == ["a_run.request.json", "a_run.result.json"], "--keep keeps the files"
        finally:
            bench.subprocess.run, tempfile.tempdir = real_run, real_temp


def main():
    prot = [6572, 23922, 772]
    # Protection as it is played: nothing in its core is out of reach.
    assert why(prot, "Defensive", ONE_HAND, True) == {}, why(prot, "Defensive", ONE_HAND, True)
    # The setup that hid Revenge and Shield Slam (Battle Stance, two-hander) is now named.
    wrong = why(prot, "Battle", TWO_HAND, False)
    assert "Defensive" in wrong["Revenge (6572)"], wrong
    assert "shield" in wrong["Shield Slam (23922)"], wrong
    assert "Rend (772)" not in wrong, "Rend works in Battle Stance"
    # A stance the list swaps to is reachable, and said to be.
    fury = why([1680, 2458], "Battle", TWO_HAND, False)
    assert "after the list swaps" in fury["Whirlwind (1680)"], fury
    assert why([1680], "Battle", TWO_HAND, False)["Whirlwind (1680)"].startswith("needs Berserker"), "no swap entry"
    # A class without stances is not stance-checked; a wand covers Shoot.
    assert why([5019], None, (10,), False, wand=True) == {}, "the wand serves Shoot"

    # A pack: several identical targets for a fixed pull, damage per second over it.
    bench.PULL.update(mobs=3, seconds=20.0)
    scenario = {"name": "L30 vs 30", "target_level": 30, "elite": False, "_armor_idx": 0, "_health_idx": 1}
    request = bench.build_request("warrior", 30, "", ([{}] * 17, [], {}), scenario, {30: (1000.0, 10.0, 500.0)},
                                  {}, 10, 1)
    encounter = request["encounter"]
    assert len(encounter["targets"]) == 3 and encounter["useHealth"] is False and encounter["duration"] == 20.0
    result = {"iterationsDone": 10,
              "raidMetrics": {"parties": [{"players": [{"actions": [
                  {"id": {"spellId": 11581}, "targets": [{"casts": 30, "damage": 6000.0}]}], "resources": []}]}]},
              "encounterMetrics": {"targets": [{"actions": [
                  {"id": {"otherId": "OtherActionAttack"}, "targets": [{"casts": 100, "damage": 4000.0}]}]}]}}
    got = bench.summarize(result, 2.0)
    assert abs(got["dps"] - 30.0) < 1e-9 and got["taken"] == 400.0 and got["kill"] != got["kill"], got
    # One target: the kill time clock, and damage taken per fight from the target's own actions.
    bench.PULL.update(mobs=1)
    got = bench.summarize(result, 2.0)
    assert abs(got["kill"] - 19.0) < 1e-9 and got["taken"] == 400.0, got
    assert got["clock"] == "target swings", "no real fight length in the result: the swing clock"
    # A simulator that reports the real fight length: that is the kill time, whatever the swings say
    # (a slowed target swings less often). A nominal duration is not a kill time.
    got = bench.summarize(dict(result, avgIterationDuration=23.4), 2.0)
    assert abs(got["kill"] - 23.4) < 1e-9 and got["clock"] == "simulator", got
    assert abs(got["swing_kill"] - 19.0) < 1e-9, "the swing clock is kept beside it, to check one against the other"
    assert abs(got["dps"] - 600.0 / 23.4) < 1e-9, got
    for nominal in (600.0, 180.0):
        got = bench.summarize(dict(result, avgIterationDuration=nominal), 2.0)
        assert abs(got["kill"] - 19.0) < 1e-9 and got["clock"] == "target swings", (nominal, got)

    # Fun-first proxies. Idle share: the part of the fight with no spell or ability in progress.
    # The simulator's cast time per press already holds the global cooldown (1.5 s for an instant,
    # 0 off it); auto attacks, wand shots and passive procs are idle. A press that deals no damage
    # of its own (a form or stance change, a shout, a totem) is a setup press, on or off the GCD.
    smooth = {"iterationsDone": 10, "avgIterationDuration": 20.0,
              "raidMetrics": {"parties": [{"players": [{"actions": [
                  {"id": {"spellId": 1}, "targets": [{"casts": 50, "damage": 5000.0, "castTimeMs": 75000}]},
                  {"id": {"spellId": 2}, "targets": [{"casts": 10, "damage": 0.0, "castTimeMs": 15000}]},
                  {"id": {"spellId": 3}, "isPassive": True, "targets": [{"casts": 40, "damage": 900.0}]},
                  {"id": {"spellId": 4}, "targets": [{"casts": 10, "damage": 0.0, "castTimeMs": 0}]},
                  {"id": {"spellId": 5}, "targets": [{"casts": 30, "damage": 2000.0}]},
                  {"id": {"spellId": 5, "tag": 1}, "targets": [{"casts": 40, "damage": 0.0}]},
                  {"id": {"otherId": "OtherActionAttack"}, "targets": [{"casts": 90, "damage": 3000.0}]},
                  {"id": {"otherId": "OtherActionShoot"}, "targets": [{"casts": 10, "damage": 0.0}]}],
                  "resources": []}]}]},
              "encounterMetrics": {"targets": []}}
    got = bench.summarize(smooth, 2.0)
    assert abs(got["idle"] - 0.55) < 1e-9, got        # 9 s busy of a 20 s fight
    assert abs(got["setup"] - 2.0) < 1e-9, got        # spells 2 and 4, once each per fight
    # No kill time (no target swings, a nominal duration): the row prints as unknown, not a crash.
    got = bench.summarize(dict(smooth, avgIterationDuration=600.0), 2.0)
    assert got["kill"] != got["kill"] and got["idle"] != got["idle"], got
    # (spell 5's zero-damage part, Heroic Strike's queued half, belongs to a damaging spell)
    # Pull cycle: the kill plus the rest that wins back what it cost. Eating and drinking run
    # together, so the longer of the two counts; a cost with no known way back gives no answer.
    saved = bench.drink_mana_per_second, bench.food_health_per_second
    try:
        bench.drink_mana_per_second = lambda: {1: 10.0}
        bench.food_health_per_second = lambda: {1: 20.0}
        assert bench.pull_cycle_seconds(20.0, 100.0, 400.0, 30) == 40.0, "eating 20 s outlasts drinking 10 s"
        assert bench.pull_cycle_seconds(20.0, 300.0, 400.0, 30) == 50.0, "drinking 30 s outlasts eating 20 s"
        assert bench.pull_cycle_seconds(20.0, 0.0, 0.0, 30) == 20.0, "nothing spent: the kill alone"
        bench.food_health_per_second = lambda: {}
        assert bench.pull_cycle_seconds(20.0, 0.0, 400.0, 30) is None, "no food known at this level"
    finally:
        bench.drink_mana_per_second, bench.food_health_per_second = saved

    # Levelling builds take Wand Specialization first; it adds 13% wand damage a rank.
    shadow = bench.CLASSES["priest"]["trees"]["shadow"]
    sim = os.path.join(os.path.dirname(bench.ROOT), "wow-forever-sim")
    if os.path.isdir(sim):
        assert bench.talents_for_level(sim, "priest", shadow, 11) == "02--", "the first two points go to Wand Specialization"
        assert bench.talents_for_level(sim, "priest", shadow, 13) == "02--2", "then the build's main tree"
    if os.path.isdir(sim):
        assert abs(bench.wand_spec_bonus(sim, "priest", "02--2") - 0.26) < 1e-9
        assert bench.wand_spec_bonus(sim, "priest", "--5") == 0
        assert abs(bench.wand_spec_bonus(sim, "mage", "1-02-") - 0.13) < 1e-9
        assert bench.wand_spec_bonus(sim, "warlock", "52") == 0, "a class without the talent"
        assert bench.talents_for_level(sim, "mage", bench.CLASSES["mage"]["trees"]["fire"], 11) == "2--"
    assert 1787 in bench.FIXED_IDS, "the rogue's Stealth aura, from its class entry"

    # The weapon stage: pushback lengthens a cast (1.0 s, then 0.2 s less per hit, never under 0.2 s).
    assert bench.pushed_cast_seconds(1.5, 2.0) == 1.5, "no swing lands inside a short cast"
    assert abs(bench.pushed_cast_seconds(2.0, 2.0) - 3.0) < 1e-9, "one hit at 2 s pushes it 1 s"
    assert abs(bench.pushed_cast_seconds(2.5, 1.0) - (2.5 + 1.0 + 0.8 + 0.6 + 0.4 + 0.2)) < 1e-9, "five hits land before the cast ends at 5.5 s"
    cfg = dict(bench.CLASSES["priest"], engagement="caster")
    smite = [(1, 0, 1.5, 12.0, 0.0), (6, 0, 2.0, 30.0, 0.0)]
    real = bench.weapon_rule_spells
    try:
        bench.weapon_rule_spells = lambda cls: {585: smite}
        entries = [{"id": 585, "gates": []}, {"id": 589, "gates": []}]
        kept, notes = bench.weapon_rule_entries(entries, "priest", cfg, 10, 11.0, 2.9)
        assert kept[0]["gates"] == [{"t": "bench_unhindered", "n": 2.9, "shield": 17}] and kept[1] == entries[1],             "a priest's Smite: before the target arrives or while the pre-pull shield holds"
        kept, _ = bench.weapon_rule_entries(entries, "priest", cfg, 10, 5.0, 2.9)
        assert kept == entries, "a cast that beats the wand under pushback is pressed as written"
        kept, notes = bench.weapon_rule_entries(entries, "priest", cfg, 10, 25.0, 2.9)
        assert [e["id"] for e in kept] == [589] and "left to the wand" in notes[0], (kept, notes)
        assert bench.weapon_rule_entries(entries, "priest", cfg, 10, None, 2.9)[0] == entries, "no wand: as written"
    finally:
        bench.weapon_rule_spells = real

    # Recorded kills: solo ones only, with the creature's level range and kind.
    import tempfile
    sample = ('JustACGlobal = {\n["mobProfile"] = {\n["npcs"] = {\n[114] = {\n["class"] = "normal",\n'
              '["lvMin"] = 14,\n["lvMax"] = 15,\n["name"] = "Harvest Watcher",\n["kills"] = {\n'
              '{\n["group"] = false,\n["d"] = 34.6,\n["plvl"] = 14,\n},\n{\n["group"] = true,\n["d"] = 9,\n'
              '["plvl"] = 14,\n},\n},\n},\n[7] = {\n["class"] = "worldboss",\n["lvMin"] = 20,\n["kills"] = {\n'
              '{\n["group"] = false,\n["d"] = 90,\n["plvl"] = 14,\n},\n},\n},\n},\n},\n}\n')
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8") as handle:
        handle.write(sample)
    kills = bench.recorded_kills(handle.name)
    assert kills == [{"name": "Harvest Watcher", "levels": [14, 15], "elite": False, "plvl": 14, "seconds": 34.6}], kills
    # A kill that recorded the mob's own level when engaged uses that level alone.
    with tempfile.NamedTemporaryFile("w", suffix=".lua", delete=False, encoding="utf-8") as handle:
        handle.write(sample.replace('["d"] = 34.6,', '["d"] = 34.6,\n["mlvl"] = 15,\n["pcls"] = "WARRIOR",'))
    kills = bench.recorded_kills(handle.name)
    assert kills[0]["levels"] == [15], kills
    assert bench.calibration_factor([1.2, 1.4, 1.0, 1.3], 0.75) == 1.3, "the 75% point, nearest rank"
    assert bench.calibration_factor([1.2], 0.75) == 1.2 and bench.calibration_factor([1.0, 2.0], 0.5) == 1.0
    bench.HEALTH["by_gap"] = {-3: 0.5, 1: 2.0}
    assert bench.health_factor(-3) == 0.5 and bench.health_factor(1) == 2.0, "measured gaps"
    assert abs(bench.health_factor(-1) - 1.0) < 1e-9, "halfway on a log scale between 0.5 and 2"
    assert bench.health_factor(-5) == 0.5 and bench.health_factor(3) == 2.0, "the nearest measured gap outside"
    bench.HEALTH["by_gap"] = {}
    bench.HEALTH["scale"] = 1.5
    scaled = bench.build_request("warrior", 30, "", ([{}] * 17, [], {}), scenario, {30: (1000.0, 10.0, 500.0)}, {}, 10, 1)
    assert scaled["encounter"]["targets"][0]["stats"][1] == 1500.0, "health scale applies to the target"
    bench.HEALTH["scale"] = 1.0

    # Level gaps as scenarios.
    names = [s["name"] for s in bench.gap_scenarios(10, [-3, -1, 0, 2])]
    assert names == ["L10 vs 7 (3 below)", "L10 vs 9 (one below)", "L10 vs 10 (even)", "L10 vs 12 (2 above)"], names
    assert [s["target_level"] for s in bench.gap_scenarios(2, [-3, 0])] == [2], "no target below level 1"

    # Every class and tree with a generated list has a bench entry, and each entry is complete.
    classes, _, _ = bench.load_rotations()
    for key, trees in sorted(classes.items()):
        cls = key[:-2].lower()
        assert cls in bench.CLASSES, "no bench entry for " + cls
        cfg = bench.CLASSES[cls]
        for field in ("proto_class", "spec", "race", "engagement", "class_id", "weapon", "armor", "stat_weights",
                      "trees", "actions", "unmodelled"):
            assert field in cfg, (cls, field)
        for tree in trees:
            if not isinstance(trees[tree], dict):
                continue   # the class's default tree name
            assert tree in cfg["trees"], "no bench entry for %s %s" % (cls, tree)
            tcfg = cfg["trees"][tree]
            assert tcfg["sim_preset"].endswith(".apl.json") and tcfg["talents"] and "main_tree" in tcfg, (cls, tree)
            assert tcfg.get("engagement", cfg["engagement"]) in bench.ENGAGEMENTS, (cls, tree)
            if tcfg.get("loadout"):
                assert tcfg["loadout"] in bench.LOADOUTS[cls], (cls, tree)
            source = tcfg.get("source_preset")
            assert not source or (Path(bench.PRESETS) / source).is_file(), (cls, tree, source)
    # No tree is limited to the simulator's bracket levels any more: the local simulator changes
    # give every class the rank its level has (tools/forever-sim-patches).
    assert not any("levels" in cfg or any("levels" in tree for tree in cfg["trees"].values())
                   for cfg in bench.CLASSES.values())

    # Spec options that follow the level reach the request.
    hunter = bench.build_request("hunter", 40, "", ([{}] * 17, [], {}), dict(scenario), {30: (1000.0, 10.0, 500.0)}, {}, 10, 1)
    player = hunter["raid"]["parties"][0]["players"][0]
    assert player["hunter"]["options"]["ammo"] == "JaggedArrow" and player["hunter"]["options"]["petType"] == "PetNone"
    assert player["distanceFromTarget"] == 30 and hunter["encounter"]["targets"][0]["minBaseDamage"] == 0, "shoots, never hit"
    assert bench.hunter_spec(14)["ammo"] == "AmmoNone" and bench.enhancement_spec(30)["mainHandImbue"] == "WindfuryImbue"

    # Druid forms use the same check as warrior stances; a totem gate reads the totem's time left.
    forms, spells = bench.CLASSES["druid"]["forms"], bench.CLASSES["druid"]["form_spells"]
    cat = dict(bench.usability_problems([{"id": 5221}, {"id": 6807}], {5221: "Shred", 6807: "Maul"}, "Cat", (10,), False,
                                        False, forms, spells, "Form"))
    assert "Shred (5221)" not in cat and "Bear" in cat.get("Maul (6807)", ""), cat
    conv = bench.Converter(None, {}, "melee", None)
    down = conv.gate({"t": "totem", "slot": 1, "neg": True})
    assert down["cmp"]["lhs"] == {"totemRemainingTime": {"totemType": "Fire"}} and down["cmp"]["op"] == "OpLe", down
    assert conv.report[-1][1] == bench.EXACT

    # The simulator is throttled by default: a share of the cores, lowest priority.
    assert 1 <= bench.SIM_THREADS["n"] <= max(1, (bench.os.cpu_count() or 2) // 2)
    assert bench.low_priority_args(), "low priority by default"

    # Ranks: the highest the level has, never a level 60 book rank the simulator leaves out.
    family = [([133, 143, 10151, 25306], [1, 6, 60, 60])]
    cast = {"castSpell": {"spellId": {"spellId": 25306}}}
    assert bench.ranks_for_level(cast, family, 60)["castSpell"]["spellId"]["spellId"] == 10151, "no book rank"
    assert bench.ranks_for_level(cast, family, 14)["castSpell"]["spellId"]["spellId"] == 143
    assert bench.ranks_for_level(cast, family, 14) is not cast and cast["castSpell"]["spellId"]["spellId"] == 25306
    # A shared debuff the simulator registers under one id for every rank (Faerie Fire 9907):
    # the aura check keeps that id, the cast still takes the level's rank.
    ff = [([770, 778, 9749, 9907], [18, 30, 42, 54])]
    bench.FIXED_IDS.add(9907)
    line = {"castSpell": {"spellId": {"spellId": 9907}},
            "condition": {"not": {"val": {"auraIsActive": {"auraId": {"spellId": 9907}}}}}}
    ranked = bench.ranks_for_level(line, ff, 24)
    assert ranked["castSpell"]["spellId"]["spellId"] == 770, "the cast is the level's rank"
    assert ranked["condition"]["not"]["val"]["auraIsActive"]["auraId"]["spellId"] == 9907, "the check keeps the fixed aura"
    if os.path.isdir(sim):
        assert 9907 in bench.core_fixed_auras(sim) and 24977 in bench.core_fixed_auras(sim)

    # A "known" gate on a talent follows the build being run, not the simulator's spell book.
    class Names:
        cfg = {}
        name_of = staticmethod(lambda sid: {11095: "Improved Scorch"}.get(sid))
    taken = bench.Converter(Names, {}, "caster", None, None, {"Improved Scorch": 3})
    assert taken.gate({"t": "known", "id": 11095}) == {"const": {"val": "true"}}
    assert taken.gate({"t": "known", "id": 11095, "neg": True}) == {"not": {"val": {"const": {"val": "true"}}}}
    untaken = bench.Converter(Names, {}, "caster", None, None, {"Improved Scorch": 0})
    assert untaken.gate({"t": "known", "id": 11095}) == {"const": {"val": "false"}}

    # An aura the simulator keeps on the caster is read there, whatever the list says.
    mage = bench.CLASSES["mage"]
    assert mage["aura_alias"][22959] in mage["self_auras"]

    # Weapons: every type the class can learn, in the setup's own shape; a fixed setup stays.
    rogue = bench.trainable_weapons(bench.CLASSES["rogue"]["class_id"])
    assert rogue.get(0) == "Axes" and 15 in rogue and 5 not in rogue and 19 not in rogue, rogue
    assert 6 in bench.trainable_weapons(bench.CLASSES["druid"]["class_id"])
    opened = dict(bench.CLASSES["rogue"], weapon=bench.LOADOUTS["rogue"]["dw"]["weapon"])
    bench.open_weapons(opened)
    assert 0 in opened["weapon"]["subclasses"] and 2 not in opened["weapon"]["subclasses"], opened["weapon"]
    assert opened["weapon"]["inv"] == (13, 21)
    fixed = dict(bench.CLASSES["rogue"], weapon=bench.LOADOUTS["rogue"]["daggers"]["weapon"])
    bench.open_weapons(fixed)
    assert fixed["weapon"]["subclasses"] == (15,), fixed["weapon"]
    hunter = dict(bench.CLASSES["hunter"])
    bench.open_weapons(hunter)
    assert set(hunter["ranged"]["subclasses"]) == set((2, 3, 18)) and 4 not in hunter["weapon"]["subclasses"]

    # Retired and internal items never enter a gear setup.
    for name in ("Deprecated Glorious Shield", "Monster - Sword", "TEST Staff", "Old Belt (old)"):
        assert bench.RETIRED_ITEM.search(name), name
    assert not bench.RETIRED_ITEM.search("Glorious Shield") and not bench.RETIRED_ITEM.search("Tester's Cloak")

    # Dual wield: two one-hand weapons from an assumed level (the client data has none).
    assert bench.dual_wield_level() == bench.ASSUMED_DUAL_WIELD_LEVEL
    assert bench.LOADOUTS["warrior"]["dw"]["dual"] and not bench.LOADOUTS["warrior"]["dw"]["shield"]

    # The queue's rules outside the lists, from the generated data, per scenario.
    data = bench.runtime_data()
    sunder = {"id": 7386, "gates": [{"t": "stack", "id": 7386, "op": "<", "n": 1, "tgt": True}]}
    elite = bench.RuntimeRules(data, "warrior", "fury", 1, True, False)
    even = bench.RuntimeRules(data, "warrior", "fury", 0, False, False)
    assert elite.stack(sunder, sunder["gates"][0])[0]["n"] == 5, "five stacks on an elite"
    assert even.stack(sunder, sunder["gates"][0])[0]["n"] == 1, "one on an ordinary target"
    once = dict(sunder["gates"][0], once=True)
    assert elite.stack(sunder, once)[0]["n"] == 1, "a pack list stops at one"
    held, _ = even.hold(sunder)
    assert held and "currentTime" in held["cmp"]["lhs"], "Fury holds Sunder until the fight has lasted"
    assert elite.hold(sunder)[0] is None, "an elite releases it"
    assert bench.RuntimeRules(data, "warrior", "arms", 0, False, False).hold(sunder)[0] is None, "Arms applies it at once"
    held, _ = bench.RuntimeRules(data, "warrior", "protection", 0, False, False).hold(sunder)
    assert held is not None, "a tank alone holds it like the rest"
    bench.GROUPED["on"] = True
    try:
        assert bench.RuntimeRules(data, "warrior", "protection", 0, False, False).hold(sunder)[0] is None,             "a grouped tank applies it at once"
        late = bench.RuntimeRules(data, "warrior", "arms", 0, False, False).hold(sunder)[0]
        assert value_of(late, {"currentTime": 5}) is False, "a short group fight ends before Arms' stack pays"
        assert bench.RuntimeRules(data, "warrior", "arms", 1, True, False).hold(sunder)[0] is None
    finally:
        bench.GROUPED["on"] = False
    # A major cooldown waits for a fight worth it: an elite or a pack at once, else a lasting fight.
    assert 1719 in data["burst"]["warrior"] and 3045 in data["burst"]["hunter"], data["burst"]
    reck = {"id": 1719, "gates": []}
    held, said = even.hold(reck)
    assert held == {"const": {"val": "false"}} and "major cooldown held" in said, said
    assert elite.hold(reck)[0] is None and pack_rules(data).hold(reck)[0] is None
    higher = bench.RuntimeRules(data, "warrior", "fury", 1, False, False)
    assert higher.hold(reck)[0] is not None, "a higher level alone does not release a self-buff"
    assert data["higher_level"] == 3, data["higher_level"]
    assert bench.RuntimeRules(data, "warrior", "fury", 3, False, False).hold(reck)[0] is None
    assert bench.RuntimeRules(data, "warrior", "fury", 2, False, False).hold(reck)[0] is not None
    assert bench.RuntimeRules(data, "warrior", "fury", 2, False, False, 2).hold(reck)[0] is None
    doom = {"id": 603, "gates": []}
    assert bench.RuntimeRules(data, "warlock", "affliction", 0, False, False).hold(doom)[0] == {"const": {"val": "false"}}
    held = {"const": {"val": "false"}}
    assert bench.RuntimeRules(data, "warlock", "affliction", 3, False, False).hold(doom)[0] == held
    assert bench.RuntimeRules(data, "warlock", "affliction", 0, True, False).hold(doom)[0] is None
    assert bench.RuntimeRules(data, "warlock", "affliction", 0, False, False, boss=True).hold(doom)[0] is None
    bench.GROUPED["on"] = True
    try:
        assert bench.RuntimeRules(data, "warlock", "affliction", 1, True, False).hold(doom)[0] == held
        assert bench.RuntimeRules(data, "warlock", "affliction", 0, True, False, boss=True).hold(doom)[0] is None
    finally:
        bench.GROUPED["on"] = False

    class Conv:
        health_fraction = staticmethod(lambda op, pct: ("health", op, pct))
        spell_ref = staticmethod(lambda sid, what: {"spellId": sid})
    rend = {"t": "debuff", "id": 772, "neg": True, "refresh": True}
    fast, said = even.dot(Conv, rend, "absent")
    assert str(("health", ">=", 70)) in str(fast) and "70" in said, said
    slow, said = elite.dot(Conv, rend, "absent")
    assert slow == "absent" and "70" not in said and "35" not in said, said
    higher = bench.RuntimeRules(data, "warrior", "fury", 1, False, False)
    assert "35" in higher.dot(Conv, rend, "absent")[1], "a regular higher-level target keeps the floor"
    fireball = {"t": "debuff", "id": 133, "neg": True, "refresh": True}
    assert even.dot(Conv, fireball, "absent")[0] == "absent", "a spell that is mostly its hit has no health rule"
    pack = bench.RuntimeRules(data, "warrior", "fury", 0, False, True)
    assert pack.dot(Conv, rend, "absent")[0] == "absent", "no health rules in a fixed pull"
    boss = bench.RuntimeRules(data, "warrior", "fury", 2, True, False, boss=True)
    assert "35" not in boss.dot(Conv, rend, "absent")[1], "a boss has no dying-target floor"
    bench.GROUPED["on"] = True
    try:
        grouped = bench.RuntimeRules(data, "warrior", "fury", 0, False, False)
        value, said = grouped.dot(Conv, rend, "absent")
        assert "70" not in said, "the fast-fight floor is solo only"
        assert "20 s" in said and "currentTime" in str(value), "a short group fight waits before a DoT"
        grouped_elite = bench.RuntimeRules(data, "warrior", "fury", 1, True, False)
        assert "20 s" not in grouped_elite.dot(Conv, rend, "absent")[1], "an elite is not a short group fight"
        assert grouped.dot(Conv, fireball, "absent")[0] == "absent", "a spell that is mostly its hit still goes"
        # A group gate naming the shock a short fight belongs to: solo for 20 s there, a group elsewhere.
        for rules, neg, want in ((grouped, False, ("OpGe", "20s")), (grouped, True, ("not", "20s")),
                                 (grouped_elite, False, ("'true'",)), (grouped_elite, True, ("not", "'true'"))):
            conv = bench.Converter(None, {}, "melee", None, rules, None)
            text = str(conv.gate({"t": "group", "short": 8042, "neg": neg}))
            assert all(part in text for part in want), (neg, text)
    finally:
        bench.GROUPED["on"] = False
    apl = {"priorityList": [{"action": {"castSpell": {"spellId": {"spellId": 1719}}}},
                            {"action": {"condition": {"x": 1}, "castSpell": {"spellId": {"spellId": 23881}}}}]}
    kept = bench.without_spells(apl, {1719})["priorityList"]
    assert len(kept) == 1 and "23881" in str(kept), "a once-per-run cooldown leaves a fixed rotation"
    assert 1719 in bench.once_per_run_ids() and 12292 not in bench.once_per_run_ids(), "30 min in, 30 s out"
    sim = os.environ.get("FOREVER_SIM", os.path.join(os.path.dirname(os.path.dirname(
        os.path.dirname(os.path.abspath(__file__)))), "wow-forever-sim"))
    if os.path.isdir(os.path.join(sim, "sim", "mage")):
        labels = bench.labelled_auras(sim, "mage")
        assert labels.get("heating up") == {44445}, "the simulator's Heating Up is registered as 44445"
    share = bench.ASSUMPTIONS["party_share"]
    sets = bench.group_scenarios(30, 60)
    assert [s.get("boss", False) for s in sets] == [False, False, True] and sets[0]["hp_mult"] == share
    assert len(bench.group_scenarios(60, 60)) == 4, "a raid boss at the top level"
    for check in (check_negated_gates, check_group_hits, check_registered_spells, check_fight_options,
                  check_live_context, check_openers, check_walk_in, check_run_leaves_no_folder,
                  check_long_pack_and_held_label):
        check()
    if os.path.isdir(os.path.join(sim, "sim", "rogue")):
        check_registered_on_the_simulator(sim)
    print("forever sim bench: setup usability, pack requests, damage taken and runtime rules read as intended")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
