# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The coverage sweep's parallel run and its report, without the simulator: the order of the rows
does not depend on which tree finishes first, a tree whose bench fails is reported beside the
others, the thread total is capped, and silent or missing entries lead the report.

Run: python tools/test_forever_sim_sweep.py
"""
import contextlib
import io
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import forever_sim_sweep as sweep  # noqa: E402

# Attack ids the fake report uses: 1 is pressed, 2 is listed and never pressed, 3 has no action,
# 4 has none at this level only, 5 is held back by the queue's own rules.
REPORT = """# JustAC list
- `1 Alpha (1)`
  - exact: cast -> simulator action 1
- `2 Beta (2)`
  - exact: cast -> simulator action 2
  - not expressible: a condition the simulator does not have
- `3 Gamma (3)`
  - not expressible: LINE OMITTED: no simulator action
- `4 Delta (4)`
  - exact: cast -> simulator action 4
- `5 Epsilon (5)`
  - exact: cast -> simulator action 5
## Can each entry be used in this setup?
## Level 10, gear: behind
| behind | L10 vs 10 (even) | 208 | justac | 13.7 [13, 14] | 16.3 [16, 17] | 110 |
  - justac: OtherActionAttack:1 x6.00 (60), 1 x2.00 (40); mana spent per fight 73, damage per mana 3.06
    - listed, never cast (justac): Beta (2), Epsilon (5, held by the queue's rules)
Not expressible at this level, left out of the lists: Delta (4).
"""
LEARN = {1: 1, 2: 1, 3: 1, 4: 1, 5: 1}


def fake_bench(delays, fail):
    def run(cmd, **_):
        tree = cmd[cmd.index("--tree") + 1]
        time.sleep(delays.get(tree, 0))
        if tree == fail:
            return subprocess.CompletedProcess(cmd, 1, "", "Traceback\nValueError: no | build")
        Path(cmd[cmd.index("--out") + 1]).write_text(REPORT, encoding="utf-8")
        return subprocess.CompletedProcess(cmd, 0, "", "")
    return run


def check_replaced_and_unlearned():
    """Dire Bear Form takes Bear Form's place at 40, so the simulator has no Bear Form then; before that a
    missing one is a gap. A trained spell whose BaseLevel is 0 (Shank) is learned at its SpellLevel."""
    entries = [(5487, "Bear Form", None, False), (6807, "Maul", None, False)]
    run = {"casts": {"6807": (3.0, 90.0)}, "left_out": {5487}, "why": {}, "failed": None}
    learn = {5487: 10, 9634: 40, 6807: 10}
    at = [sweep.judge(entries, run, level, learn, {}, later={5487: 9634})[3] for level in (30, 40)]
    assert at == [["Bear Form (no spell at this level)"], []], at
    assert sweep.replaced_by()[5487] == 9634
    assert sweep.bench.client_spell_levels()[1329283] == 24, "Shank"


def fails(argv):
    try:
        sweep.parse_args(argv)
    except SystemExit as err:
        return err.code != 0
    return False


def main():
    check_replaced_and_unlearned()
    trees = [("mage", "arcane"), ("mage", "fire"), ("mage", "frost")]
    data = sweep.ClientData(learn_level=LEARN, chains={}, optional=set(), client={}, names={}, later={})
    args = sweep.parse_args(["--sim", tempfile.gettempdir(), "--levels", "10,20", "--jobs", "3", "--threads", "2",
                             "--mythic", "engine folder"])
    seen = []
    run = fake_bench({"arcane": 0.3}, "fire")

    def spy(cmd, **kw):
        seen.append(cmd)
        return run(cmd, **kw)
    results = sweep.sweep_trees(trees, args, data, run=spy)
    assert [(r["cls"], r["tree"]) for r in results] == trees, "the slowest tree still comes first"
    assert all(c[c.index("--threads") + 1] == "2" for c in seen), seen
    assert all(c[c.index("--mythic") + 1] == "engine folder" and "--engine" not in c for c in seen), seen
    assert results[1]["error"] == "ValueError: no / build", results[1]
    assert results[0]["error"] is None and results[2]["error"] is None

    text = sweep.render(results, args)
    head = text[:text.index("| Class | Tree | Level |")]
    assert "**mage fire**: NOT SWEPT: ValueError" in head, head
    assert "**mage arcane**: missing" in head and "missing Gamma" in head and "silent Beta at 10" in head, head
    assert "missing Delta" in head, "an entry left out at one level is missing there: %s" % head
    assert "silent Epsilon (held by the queue's rules) at 10" in head, head
    assert "level 20: no result" in head, "a level the bench did not report is named: %s" % head
    assert "Alpha" not in head, head
    assert text.index("| mage | arcane | 10 |") < text.index("| mage | fire | all |") < text.index(
        "| mage | frost | 10 |"), text
    assert "1 of 3 trees could not be swept" in text, text
    assert text == sweep.render(sweep.sweep_trees(trees, args, data, run=run), args), "two runs, one report"

    # A report the reader chokes on is that tree's failure, not the run's.
    broken = sweep.ClientData(learn_level=None, chains={}, optional=set(), client={}, names={}, later={})
    assert all(r["error"] for r in sweep.sweep_trees(trees, args, broken, run=run))

    assert sweep.parse_args(["--sim", "x"]).jobs * sweep.parse_args(["--sim", "x"]).threads <= 12
    assert fails(["--sim", "x", "--jobs", "7", "--threads", "2"]), "14 threads are over the cap"
    assert not fails(["--sim", "x", "--jobs", "7", "--threads", "2", "--max-threads", "14"])
    assert fails(["--sim", "x", "--jobs", "0"])
    assert sweep.level_ranges([10, 15, 30], [10, 15, 20, 30]) == "10-15, 30"
    print("forever sim sweep: stable order, failures reported, threads capped, silent entries first")


if __name__ == "__main__":
    # The failures and refusals asserted above also write to stderr; only a failed test should show.
    noise = io.StringIO()
    try:
        with contextlib.redirect_stderr(noise):
            main()
    except BaseException:
        sys.stderr.write(noise.getvalue())
        raise
