# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The bench's caster weapons: the spell power a WoW Forever caster weapon grants without a stat
line, and its reduced weapon damage.

Run: python tools/test_forever_caster_weapons.py
The second half needs a simulator checkout (FOREVER_SIM, or ../../apps/wow-forever-sim).
"""
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import forever_sim_bench as bench  # noqa: E402


def main():
    # Level 65 rare budget is 37, so Whiteout Staff and Crackling Staff (client flags 0x300, two-hand)
    # carry 74 spell power, as their in-game tooltips show (wowsims/forever EV-0112).
    assert bench.caster_weapon_bonus(0x300, 37, True) == (74, 0, 0, 29.0 / 39.0)
    # Simone's Cultivating Hammer (0x500, one-hand) shows healing 139 and damage 46 in game.
    assert bench.caster_weapon_bonus(0x500, 37, False) == (0, 139, 46, 2.0 / 3.0)
    assert bench.caster_weapon_bonus(0x100, 37, False) == (0, 0, 0, 2.0 / 3.0), "reduced damage alone"
    assert bench.caster_weapon_bonus(0, 37, True) == (0, 0, 0, 1.0), "an ordinary weapon is untouched"
    assert bench.caster_weapon_bonus(0x8000, 37, True) == (0, 0, 0, 1.0), "other flags mean nothing here"

    here = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    sim = os.environ.get("FOREVER_SIM", os.path.join(os.path.dirname(here), "apps", "wow-forever-sim"))
    if not os.path.isfile(os.path.join(sim, "sim", "planner", "items.json.gz")):
        print("forever caster weapons: formula checked; no simulator checkout, custom items not checked")
        return 0
    pool = bench.ItemPool(sim, "mage")
    _, staff = pool.sim_item(19102, 14)        # Crackling Staff: not in the simulator's database
    assert staff is not None, "Crackling Staff is built as a custom item"
    assert staff["stats"][5] == 74, "Crackling Staff carries 74 spell power, got %r" % staff["stats"][5]
    assert staff["stats"][3] == 25, "its own Intellect is kept"
    assert (staff["weaponDamageMin"], staff["weaponDamageMax"]) == (103, 154), \
        "29/39 of the 138 to 207 the damage table gives, got %r" % ((staff["weaponDamageMin"], staff["weaponDamageMax"]),)
    _, stick = pool.sim_item(6215, 14)         # Balanced Fighting Stick: an ordinary staff
    assert stick["stats"][5] == 0 and (stick["weaponDamageMin"], stick["weaponDamageMax"]) == (15, 24)
    # A random-suffix copy of a weapon the simulator has is rebuilt from client stats, so it needs the
    # same spell power the simulator's own row carries (Ironbark Staff, level 65 epic: 2 x 47).
    assert 20069 in pool.sim_db
    spec, copy = pool.sim_item(20069, 14, bonus=[999999999])
    assert copy is not None and spec["id"] != 20069, "a suffix copy is a custom item"
    assert copy["stats"][5] == 94, "the copy keeps the staff's 94 spell power, got %r" % copy["stats"][5]
    print("forever caster weapons: formula and custom items carry spell power and reduced damage")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
