#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Offline checks of tools/forever_mythicsim.py: requests, talents and errors. No simulator needed."""
import os
import tempfile
import types

import forever_mythicsim as mythicsim


def fake_engine():
    engine = mythicsim.Engine.__new__(mythicsim.Engine)
    engine.notes, engine.items = [], {10, 11, 12}
    engine.suffix_names = {1: "of the Eagle", 2: "of the Eagle", 3: "of the Eagle", 4: "of the Bear"}
    engine.suffixes = {11: [1, 2, 3, 4], 12: [4]}
    engine.stats, engine.go_stats = {"StatArmor": 3, "StatHealth": 1}, {"StatArmor": 0, "StatHealth": 2}
    return engine


def go_request(cls="ClassPriest", field="shadowPriest", options=None, rotation=None):
    player = {"class": cls, "level": 20, "equipment": {"items": [{"id": 10}, {}]}, field: {"options": options or {}},
              "knownSpells": [1], "consumes": {}, "database": {}, "rotation": rotation or {"type": "TypeAPL"}}
    return {"raid": {"parties": [{"players": [player]}]}, "encounter": {"targets": [{"stats": [50, 0, 900]}]},
            "simOptions": {"iterations": 5, "randomSeed": 7}}


def check_equipment():
    engine = fake_engine()
    worn = engine.equipment([{"id": 10}, {"id": 1700000011}, {"id": 12}, {"id": 99}, {}],
                            {11: "of the Eagle", 12: "of the Eagle"})
    assert worn == [{"id": 10}, {"id": 11, "randomSuffix": 2}, {"id": 12}, {}, {}], worn
    assert len(engine.notes) == 2 and "12" in engine.notes[0] and "99" in engine.notes[1], engine.notes


def check_request():
    engine = fake_engine()
    timed = go_request()
    timed["encounter"].update(executeProportion20=0.2, executeProportion25=0.25, executeProportion35=0.35)
    timed = engine.request(timed, {}, "", {})["encounter"]
    assert (timed["executeProportion45"], timed["executeProportion90"]) == (0.45, 0.9), "without 90 no phase begins"
    before = go_request(options={"armor": "NoArmor"}, rotation={
        "prepullActions": [{"action": {"castSpell": {"spellId": {"spellId": 1787}, "target": {}}}}],
        "priorityList": [{"action": {"condition": {"autoTimeToNext": {"autoType": "Ranged"}}}}]})
    out = engine.request(before, {"level": 20}, "1-2-3", {})
    player = out["raid"]["parties"][0]["players"][0]
    assert not {"knownSpells", "consumes", "database", "shadowPriest"} & set(player), sorted(player)
    assert player["dpsPriest"] == {"options": {"classOptions": {}}} and player["talentsString"] == "1-2-3"
    assert player["wandAutoAttack"] is True, "casters shoot their wand"
    cast = player["rotation"]["prepullActions"][0]["action"]["castSpell"]
    assert cast == {"spellId": {"spellId": 1784}}, cast
    assert player["rotation"]["priorityList"][0]["action"]["condition"]["autoTimeToNext"]["autoType"] == "RangedAuto"
    assert out["encounter"]["targets"][0]["stats"] == [0, 900, 0, 50], "stats follow the engine's own order"
    assert out["simOptions"]["randomSeed"] == "7" and "executeProportion90" not in out["encounter"]
    assert before["raid"]["parties"][0]["players"][0]["knownSpells"] == [1], "the bench's request is left alone"

    warrior = engine.request(go_request("ClassWarrior", "tankWarrior", {"stance": "Defensive"}), {}, "", {})
    player = warrior["raid"]["parties"][0]["players"][0]
    assert player["protectionWarrior"]["options"]["classOptions"] == {"defaultStance": "Defensive", "useBattleShout": True}
    assert "wandAutoAttack" not in player


def character(spells, player=(), target=()):
    def aura(sid, label, tag=0):
        return {"label": label, "action_id": {"spell_id": sid, "tag": tag} if tag else {"spell_id": sid}}
    return {"player": {"spells": [{"action_id": None}] + [
                {"action_id": {"spell_id": sid, "tag": tag}, "flags": flags, "dot": dot} for sid, tag, flags, dot in spells],
                       "auras": [aura(*a) for a in player]},
            "target": {"auras": [aura(*a) for a in target]}}


def check_ids():
    apl = ["SpellFlagAPL"]
    low = character([(20, 0, [], None), (20, 1, apl, None), (30, 0, apl, {}), (30, 2, apl, None), (61, 0, apl, None),
                     (71, 1, apl, None)],
                    [(20, "HS/Cleave Queue Aura-{SpellID: 20}", 1), (80, "Shout (External)", -1)], [(61, "Sunder (Player)"), (90, "Mark")])
    high = character([(21, 1, apl, None), (31, 0, apl, {"unit": "target"}), (62, 0, apl, None),
                      (41, 0, apl + ["SpellFlagUnlearned"], None)], [(80, "Shout (External)", -1)], [(62, "Sunder (Player)"), (90, "Mark")])
    names = {40: "Late", 95: "Shout", 99: "Gone", 91: "mark"}
    chains = {20: [20, 21, 22], 30: [30, 31], 40: [40, 41], 61: [61, 62]}
    fixed = set()
    ids = mythicsim.Ids([low, high], {"self_auras": (1,), "forms": 1}, chains, names.get, lambda sid: 5, fixed, {50: "a wand"})
    assert ids.action(20) == {"id": 21, "tag": 1, "dot": False, "swing": False}, "21's own queue aura is missing here"
    assert mythicsim.Ids([low], {}, chains, names.get, lambda s: 5, fixed, {}).action(20)["swing"], "a next-swing attack"
    assert ids.action(71)["tag"] == 1 and not ids.action(71)["swing"], "a tag alone is no next-swing attack"
    assert ids.action(30)["id"] == 31 and ids.action(30)["dot"] and ids.aura(30) == (31, True, None)
    assert ids.action(40) == {"id": 40, "tag": 0, "dot": False}, "an unlearned rank is not pressable"
    assert ids.action(50) is None and "wand" in ids.notes[50]
    # A debuff that follows its spell's rank stays in the family; one with a single id is fixed.
    assert ids.aura(61) == (62, False, None) and not fixed
    assert ids.aura(91) == (90, False, None) and fixed == {90}, "found by the engine's label"
    assert ids.aura(95) == (80, False, None) and ids.cfg["aura_tags"] == {95: -1} and 80 in ids.cfg["self_auras"]
    # A seal: the engine lists the aura of every rank, the character casts one of them.
    seal = character([(20, 0, apl, None)], [(20, "Seal"), (21, "Seal"), (22, "Seal")])
    ids = mythicsim.Ids([seal], {}, chains, names.get, lambda sid: 5, set(), {})
    assert ids.aura(20) == (22, False, None), "read at the level's rank, as the cast is"
    ids = mythicsim.Ids([low, high], {}, chains, names.get, lambda sid: 5, set(), {})
    aid, dot, said = ids.aura(99)
    assert aid == 99 and not dot and "never active" in said


def check_talents():
    for cls, tree in (("mage", "fire"), ("warlock", "affliction"), ("rogue", "combat"), ("druid", "feral")):
        for level in (10, 33, 60):
            points = mythicsim.level_points(cls, tree, level)
            assert sum(points.values()) == level - 9, (cls, tree, level)
            build = mythicsim.talent_string(cls, points)
            again = mythicsim.points_of(cls, build)
            assert mythicsim.points_by_name(cls, again) == mythicsim.points_by_name(cls, points), build
    assert mythicsim.level_points("rogue", "subtlety", 60) is None, "no levelling order: the bench falls back"
    layout = mythicsim.talent_layout("warlock")
    assert len(layout) == 3 and all(layout), "three trees"
    name, ranks = next((name, ranks) for _, name, ranks in layout[0] if ranks > 1)
    old = [{"talents": [{"name": name, "maxPoints": 1}]}]
    points = mythicsim.points_from_go(old, "warlock", "1")
    assert mythicsim.points_by_name("warlock", points)[name] == 1
    full = {node: ranks for node, n, _ in layout[0] if n == name}
    text, lost = mythicsim.go_talents(old, "warlock", full)
    assert text == "1" and lost == ["%s 1 of %d" % (name, ranks)], (text, lost)


def check_needs_go():
    plain = dict(mobs_die=False, walk_in=None, pull=None, context="st", mobs=1, gear="average", levels="20,40")
    assert mythicsim.needs_go(types.SimpleNamespace(**plain)) is None
    for change in (dict(mobs_die=True), dict(walk_in=20), dict(pull="ally"), dict(context="live"), dict(mobs=6),
                   dict(gear="average,file:me.json"), dict(levels="5,10")):
        assert mythicsim.needs_go(types.SimpleNamespace(**dict(plain, **change))), change


def check_refusal():
    done = types.SimpleNamespace(stderr="", stdout="")
    said = mythicsim.Engine.refusal({"refusal": {"code": "x", "reason": "why"}}, done)
    assert "why" in said and "x" in said
    engine = fake_engine()
    engine._call = lambda *a: ({}, types.SimpleNamespace(stderr="boom", stdout=""))
    result, err = engine.run({}, None, "a")
    assert result is None and "boom" in err, "a failed run is an error, never an empty result"

    # --keep with a folder that already holds this run's name: the refusal, not the older result.
    engine = fake_engine()
    engine.exe, engine.timeout = "engine", 1
    engine.environment, engine.low_priority = dict, dict
    refused = types.SimpleNamespace(stderr="", stdout='{"refusal": {"code": "x", "reason": "why"}}', returncode=3)
    ran, mythicsim.subprocess = mythicsim.subprocess, types.SimpleNamespace(run=lambda *a, **k: refused)
    try:
        with tempfile.TemporaryDirectory(prefix="jac_simbench_") as folder:
            with open(os.path.join(folder, "a.mythic.result.json"), "w", encoding="utf-8") as handle:
                handle.write('{"result": {"old": 1}}')
            answer, _ = engine._call("sim", {}, folder, "a")
    finally:
        mythicsim.subprocess = ran
    assert "refusal" in answer and "result" not in answer, answer


def main():
    for check in (check_equipment, check_request, check_ids, check_talents, check_needs_go, check_refusal):
        check()
    print("forever mythicsim: requests, talents and errors read as intended")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
