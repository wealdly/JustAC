# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The insignificant-target dry run (tools/report_forever_setup.py) classifies setup from client
data as the design says (Documentation/INSIGNIFICANT_TARGET_PLAN.md).

Run: python tools/test_forever_setup.py
"""
import report_forever_setup as r

d = r.Data()
checks = 0


def check(ids, setup, kept, label):
    global checks
    k, s = r.classify(d, ids)
    for sid in setup:
        assert sid in s, "%s: %d should be setup (kept as %s)" % (label, sid, k.get(sid))
        checks += 1
    for sid in kept:
        assert sid in k, "%s: %d should be kept" % (label, sid)
        checks += 1


# Warrior: damage, resource presses and lasting buffs stay; debuffs, damage over time and burst go.
check([6673, 2687, 1329555, 7386, 772, 1719, 12294, 5308],
      setup=[7386, 772, 1719], kept=[6673, 2687, 1329555, 12294, 5308], label="arms")
# A stance stays only for an attack castable in it alone: Berserker Stance for Whirlwind.
check([2458, 1680, 23881], setup=[], kept=[2458], label="fury with Whirlwind")
check([2458, 23881], setup=[2458], kept=[], label="fury without Whirlwind")
# Shield Block stays for Revenge (the defense state), not without it.
check([2565, 6572, 23922], setup=[], kept=[2565], label="protection with Revenge")
check([2565, 23922], setup=[2565], kept=[], label="protection without Revenge")
# Cat Form stays for the cat attacks; Rip is damage over time only.
check([768, 1082, 1079], setup=[1079], kept=[768, 1082], label="feral")
# Damage hidden behind dummy, script or summon effects: Judgement, Holy Shock, Fire Nova, totems.
check([20271, 1311606, 20154], setup=[], kept=[20271, 1311606, 20154], label="paladin")
check([3599, 8190, 408341, 8075], setup=[8075], kept=[3599, 8190, 408341], label="totems")
# Buffs that only raise other damage, and pure damage over time, are setup.
check([11129, 133, 172, 980, 589, 5171, 1130], setup=[11129, 172, 980, 589, 5171, 1130], kept=[133],
      label="buffs and damage over time")
# Paid ranged weapon shots wait for the landing check; free attacks never do.
assert r.paid_weapon_shot(d, 19434) and r.paid_weapon_shot(d, 2643)   # Aimed Shot, Multi-Shot
assert r.paid_weapon_shot(d, 3044)   # Arcane Shot: arcane school, but fired with the ranged weapon
assert not r.paid_weapon_shot(d, 75) and not r.paid_weapon_shot(d, 5019)   # Auto Shot, Shoot
assert not r.paid_weapon_shot(d, 133)   # Fireball: a spell, not the weapon
checks += 6
print("forever setup: %d checks passed" % checks)
