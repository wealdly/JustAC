# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Checks of the simulator-against-client comparison that need no simulator: what a cast should do
according to a few made-up client rows, how probe output is read, and that a planted fault is reported.

Run: python tools/test_forever_sim_client_check.py
"""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import forever_sim_client_check as check  # noqa: E402

NAMES = {100: "Bolt", 101: "Bolt", 200: "Burn", 210: "Trap", 211: "Trap Fire", 300: "Slice", 400: "Smash", 401: "Smash",
         500: "Finisher", 600: "Ground", 601: "Ground Wave", 700: "Hand Strike", 800: "Bird", 900: "Mana Bolt"}


def effect(spell, kind, points, index=0, **more):
    return dict({"SpellID": str(spell), "Effect": str(kind), "EffectBasePointsF": str(points), "EffectIndex": str(index),
                 "DifficultyID": "0"}, **{key: str(value) for key, value in more.items()})


def misc(spell, **more):
    return dict({"SpellID": str(spell), "SchoolMask": "4", "DifficultyID": "0"}, **{k: str(v) for k, v in more.items()})


def levels(spell, learned, cap=0):
    return {"SpellID": str(spell), "SpellLevel": str(learned), "BaseLevel": str(learned), "MaxLevel": str(cap), "DifficultyID": "0"}


def client():
    made = check.Client({
        "SpellName": [{"ID": str(i), "Name_lang": name} for i, name in NAMES.items()],
        "Spell": [
            {"ID": "210", "Description_lang": "A trap causing $211s1 Fire damage."},
            {"ID": "600", "Description_lang": "Burns the first $s2 enemies who enter for an additional ${$601m2*8} damage over $d."},
            {"ID": "800", "Description_lang": "The bird deals ${$s1+$rap*($s2/100)} damage."},
            {"ID": "900", "Description_lang": "Deals $s1. This spell gains additional Spell Damage equal to $s2% of your maximum Mana."}],
        "SpellEffect": [
            effect(100, 2, 100, Variance=0.2, EffectRealPointsPerLevel=2, EffectBonusCoefficient=0.5),
            effect(101, 2, 200, EffectBonusCoefficient=0.5),
            effect(200, 6, 0, EffectAura=23, EffectAuraPeriod=2000, EffectTriggerSpell=211),
            effect(210, 104, 0),
            effect(211, 2, 30, ImplicitTarget_0=22),
            effect(300, 121, 40), effect(300, 31, 150, 1),
            effect(400, 17, 10), effect(401, 17, 20),
            effect(500, 2, 10, EffectPointsPerResource=30), effect(500, 6, 7, 1, EffectAura=3, EffectAuraPeriod=2000),
            effect(600, 6, 0, EffectAura=226, EffectAuraPeriod=1000), effect(600, 3, 4, 1),
            effect(601, 2, 3, ImplicitTarget_1=16), effect(601, 2, 7, 1, EffectBonusCoefficient=0.04, ImplicitTarget_1=16),
            effect(700, 121, 88), effect(700, 31, 100, 1),
            effect(800, 2, 81), effect(800, 3, 4, 1),
            effect(900, 2, 400, EffectBonusCoefficient=1), effect(900, 3, 5, 1)],
        "SpellLevels": [levels(100, 10, 14), levels(101, 20), levels(400, 1), levels(401, 30)],
        "SpellMisc": [misc(100, CastingTimeIndex=5, Attributes_2=0x20000000), misc(101), misc(200, DurationIndex=1),
                      misc(210), misc(211, Attributes_3=0x40000), misc(300, SchoolMask=1), misc(400, SchoolMask=1),
                      misc(401, SchoolMask=1), misc(500, SchoolMask=1, DurationIndex=2), misc(600, DurationIndex=1),
                      misc(601), misc(700, SchoolMask=1, Attributes_3=0x1000000), misc(800, SchoolMask=1), misc(900)],
        "SpellCooldowns": [{"SpellID": "100", "RecoveryTime": "6000", "CategoryRecoveryTime": "8000", "StartRecoveryTime": "1500"}],
        "SpellPower": [{"SpellID": "100", "PowerType": "0", "ManaCost": "0", "PowerCostPct": "11"},
                       {"SpellID": "300", "PowerType": "1", "ManaCost": "150", "PowerCostPct": "0"},
                       {"SpellID": "200", "PowerType": "0", "ManaCost": "55", "PowerCostPct": "0"}],
        "SpellDuration": [{"ID": "1", "Duration": "8000", "MaxDuration": "8000", "DurationPerResource": "0"},
                          {"ID": "2", "Duration": "6000", "MaxDuration": "16000", "DurationPerResource": "2000"}],
        "SpellCastTimes": [{"ID": "5", "Base": "2000"}],
    })
    made.chains["test"] = {100: [100, 101], 101: [100, 101], 400: [400, 401], 401: [400, 401]}
    return made


def only(parts):
    assert len(parts) == 1, parts
    return parts[0]


def near(got, want):
    assert abs(got - want) < 1e-6, (got, want)


def test_growth_stops_at_the_cap(data):
    near(only(data.components(100, 10))["low"], 90)     # 100 give or take half the variance
    near(only(data.components(100, 10))["high"], 110)
    near(only(data.components(100, 12))["low"], 104 * 0.9)
    near(only(data.components(100, 14))["low"], 108 * 0.9)
    near(only(data.components(100, 60))["low"], 108 * 0.9)
    near(only(data.components(100, 5))["low"], 90)      # and never shrinks below the level it is learned


def test_cast_and_costs(data):
    bolt = data.cast(100, 2000)
    assert bolt["costType"] == "mana" and bolt["castMs"] == 2000 and bolt["gcdMs"] == 1500
    near(bolt["cost"], 220)                             # percent of base mana
    assert bolt["cooldownMs"] == 8000                   # the longer of its own and its category's
    rage = data.cast(300, 0)
    assert rage["costType"] == "rage"
    near(rage["cost"], 15)                              # stored tenfold
    near(data.cast(200, 2000)["cost"], 55)
    assert data.cast(211, 2000)["costType"] == ""


def test_flags(data):
    bolt = only(data.components(100, 10))
    assert not bolt["crit"] and not bolt["always_hit"]
    wave = only(data.components(211, 10))
    assert wave["crit"] and wave["always_hit"] and wave["targets"] == check.PROBE_TARGETS


def test_following(data):
    tick = only(data.components(200, 10))               # through a periodic trigger
    assert tick["id"] == 211 and tick["ticks"] == 4 and tick["periodMs"] == 2000
    near(tick["low"], 30)
    trap = only(data.components(210, 10))               # through the tooltip's $<id>s1
    assert trap["id"] == 211 and not trap.get("ticks")


def test_weapon_and_combo_points(data):
    slice_ = only(data.components(300, 10))
    near(slice_["low"], 60)                             # the percentage scales the flat amount too
    near(slice_["weapon"], 1.5)
    off = only(data.components(700, 10))                # an off-hand strike is halved
    near(off["low"], 44)
    near(off["weapon"], 0.5)
    hit, bleed = data.components(500, 10)
    near(hit["low"], 160)
    near(hit["low_one"], 40)
    assert (bleed["ticks"], bleed["ticks_one"]) == (8, 4)


def test_tooltip_rules(data):
    first, rest = data.components(600, 20)
    assert (first["targets"], rest["targets"]) == (4, check.PROBE_TARGETS - 4)
    near(first["low"], 10)
    near(rest["low"], 3)
    near(first["sp"], 0.04)
    near(rest["sp"], 0)
    near(data.stated_ap(800), 0.04)
    near(data.components(900, 60)[0]["low"], 400 + 0.05 * check.PROBE_MANA)


def series(spell, value, **more):
    return dict({"id": spell, "tag": 0, "timesMs": [2000], "values": [value], "multiplier": 1, "targets": 1, "landed": 1}, **more)


def probe(spell, low, high, sp=0.0, ap=0.0, weapon=0.0, step=0.0, crit=True, miss=0, **more):
    """What the simulator's probe would write for a spell with these numbers."""
    def one(value, **extra):
        return [series(spell, value, **dict(more, **extra))]
    unit = check.PROBE_INPUT
    return {"id": spell, "tag": 0, "unit": "me", "inputs": {
        "low": one(low), "high": one(high), "spellPower": one(low + sp * unit), "attackPower": one(low + ap * unit),
        "weapon": one(low + weapon * unit), "combo": one(low - 4 * step), "resource": one(low),
        "crit": one(low, crits=int(crit)), "miss": one(0, landed=miss)}}


def dumped(spell, **more):
    return dict({"id": spell, "tag": 0, "pressable": True, "castMs": 0, "gcdMs": 0, "cooldownMs": 0, "sharedMs": 0,
                 "costType": "", "cost": 0}, **more)


BOLT = dict(castMs=2000, gcdMs=1500, cooldownMs=8000, costType="mana", cost=220)


def run(data, level, dumps, probes):
    report = check.new_report()
    result = {"baseMana": 2000, "spells": dumps, "probes": probes}
    best = check.richest([(level, result, None)])
    for helpers in (False, True):
        check.check_result("test", level, result, None, data, report, best, helpers)
    return report


def fields(report):
    return {(row["id"], row["field"]) for row in report["rows"]}


def test_a_right_spell_is_quiet_and_a_planted_fault_is_not(data):
    good = run(data, 12, [dumped(100, **BOLT)], [probe(100, 93.6, 114.4, sp=0.5, crit=False)])
    assert not good["rows"] and ("test", 100) in good["compared"], good["rows"]
    assert check.render(good, "x", [])[1] == 0
    # The client's number multiplied once more, a missing growth, a lost coefficient, a crit it should not have.
    for planted, field in ((dict(low=93.6 * 0.7, high=114.4 * 0.7, sp=0.5, crit=False), "amount"),
                           (dict(low=90, high=110, sp=0.5, crit=False), "amount"),
                           (dict(low=93.6, high=114.4, sp=0.4, crit=False), "spell power coefficient"),
                           (dict(low=93.6, high=114.4, sp=0.5, crit=True), "can crit"),
                           (dict(low=93.6, high=114.4, sp=0.5, crit=False, miss=1), "always hits")):
        report = run(data, 12, [dumped(100, **BOLT)], [probe(100, **planted)])
        assert fields(report) == {(100, field)}, (planted, report["rows"])
        lines, unexplained = check.render(report, "x", [])
        assert unexplained == 1 and any("| Bolt |" in line and "| %s |" % field in line for line in lines)
    for changed, field in ((dict(cost=200), "cost"), (dict(cooldownMs=6000), "cooldown (ms)"), (dict(castMs=2500), "cast time (ms)"),
                           (dict(gcdMs=1000), "global cooldown (ms)"), (dict(costType="rage"), "cost type")):
        report = run(data, 12, [dumped(100, **dict(BOLT, **changed))], [probe(100, 93.6, 114.4, sp=0.5, crit=False)])
        assert fields(report) == {(100, field)}, report["rows"]


def test_ticks(data):
    ticking = dict(periodic=True, timesMs=[2000, 4000, 6000, 8000], values=None)

    def burn(times, value=30):
        made = probe(200, value, value, miss=4, **ticking)
        for runs in made["inputs"].values():
            for one in runs:
                one.update(id=200, timesMs=times, values=[value] * len(times), landed=len(times), targets=check.PROBE_TARGETS)
        return made
    good = run(data, 10, [dumped(200, costType="mana", cost=55)], [burn([2000, 4000, 6000, 8000])])
    assert not good["rows"], good["rows"]
    short = run(data, 10, [dumped(200, costType="mana", cost=55)], [burn([3000, 6000])])
    assert fields(short) == {(200, "tick count"), (200, "tick length (ms)")}, short["rows"]


def test_ranks(data):
    # One id for all ranks: held against the rank the level has learned.
    report = run(data, 30, [dumped(400)], [probe(400, 20, 20, weapon=1)])
    assert fields(report) == {(400, "amount")}           # rank 1's own id is learned, so rank 1's 10 is the answer
    report = run(data, 10, [dumped(401)], [probe(401, 10, 10, weapon=1)])
    assert not report["rows"], report["rows"]            # the top rank's id at level 10 carries rank 1's numbers
    # Each rank under its own id: one above the level is no character's, and is listed.
    report = run(data, 12, [dumped(100, **BOLT), dumped(101)], [probe(100, 93.6, 114.4, sp=0.5, crit=False), probe(101, 1, 1)])
    assert not report["rows"]
    assert ("test", "Bolt", check.NOT_LEARNED) in report["skipped"]
    assert check.unseen_ranks(data, report, [60]) == [("test", "Bolt", [(101, 20)])]


def test_a_failed_probe_is_listed(data):
    report = run(data, 12, [dumped(100, **BOLT)], [{"id": 100, "tag": 0, "unit": "me", "error": "low: it broke"}])
    lines, _ = check.render(report, "x", [])
    assert any("Bolt (100)" in line and "it broke" in line for line in lines), lines


def test_reading_the_probe():
    both = probe(100, 10, 20)
    both["inputs"]["low"].append(series(999, 5))        # a chance proc shows up only while the dice are low
    assert [part["id"] for part in check.observed_parts(both)] == [100]
    pet = probe(100, 10, 10)
    pet["inputs"]["low"][0].update(timesMs=[0, 4000], values=[10, 90])
    assert only(check.observed_parts(pet, True))["low"] == 10
    assert only(check.observed_parts(pet))["ticks"] == 2


def test_rounding():
    want = {"low": 90.24, "high": 102.16}
    assert check.same_amount({"low": 90.0, "high": 102.0}, want)
    assert not check.same_amount({"low": 93.0, "high": 106.0}, want)
    assert not check.same_amount({"low": 8.1, "high": 8.1}, {"low": 8.0, "high": 8.0})


def test_accepted(data):
    row = {"class": "test", "spell": "Bolt", "field": "amount", "sim": (70.0, 70.0), "client": (100.0, 100.0)}
    entry = ("test", "Bolt", "^amount$", 0.7, "a server hotfix")
    assert check.accepted_reason(row, [entry])[1] == "a server hotfix"
    assert check.accepted_reason(dict(row, sim=(80.0, 80.0)), [entry])[1] is None    # the ratio moved
    assert check.accepted_reason(dict(row, field="cost"), [entry])[1] is None
    report = run(data, 12, [dumped(100, **BOLT)], [probe(100, 93.6 * 0.7, 114.4 * 0.7, sp=0.5, crit=False)])
    lines, unexplained = check.render(report, "x", [entry])
    assert unexplained == 0 and any("a server hotfix" in line for line in lines)
    lines, _ = check.render(run(data, 12, [dumped(100, **BOLT)], [probe(100, 93.6, 114.4, sp=0.5, crit=False)]), "x", [entry])
    assert any("explain nothing any more" in line for line in lines)


def main():
    for name, test in sorted(globals().items()):
        if name.startswith("test_"):
            test(client()) if test.__code__.co_argcount else test()
    print("forever sim client check: growth, costs, triggers, ranks and planted faults read as intended")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
