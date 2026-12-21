# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Ability tables the queue and the interrupt reminder trust: what counts as crowd control,
healing or utility, what can stop a cast, and which spells start no global cooldown on each
client. Loads the real data files.

Run: python tools/test_ability_data.py
"""
from pathlib import Path

from lupa.lua51 import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
ARCANE_TORRENT = (28730, 25046, 50613, 69179, 80483, 129597, 155145, 202719, 232633)


def read(*parts: str) -> str:
    return ROOT.joinpath(*parts).read_text(encoding="utf-8")


def test_categories() -> None:
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        categories, interrupts = nil, nil
        local SpellDB = { RegisterCategories = function(t) categories = t end,
                          RegisterInterruptAbilities = function(t) interrupts = t end }
        LibStub = function(name) if name == "JustAC-SpellDB" then return SpellDB end end
    """)
    lua.execute(read("Data", "SpellCategories.lua"))
    lua.execute(read("Data", "InterruptAbilities.lua"))
    cats, interrupts = lua.globals().categories, lua.globals().interrupts
    names = ("defensive", "healing", "cc", "utility")
    for name in names:
        assert cats[name] is not None, f"category {name} is registered"

    def filed(spell):
        return [name for name in names if cats[name][spell]]

    for spell, why in ((315341, "Between the Eyes"), (197214, "Sundering"), (375087, "Dragonrage"),
                       (388193, "Jadefire Stomp")):
        assert filed(spell) == [], f"{why} is a damage ability, filed as {filed(spell)}"
    for spell in ARCANE_TORRENT:
        # Utility, so it still never turns up as a damage suggestion.
        assert filed(spell) == ["utility"], (spell, "Arcane Torrent dispels, it does not control", filed(spell))
        assert interrupts[spell] is None, (spell, "Arcane Torrent does not stop a cast")
    assert filed(20549) == ["cc"] and interrupts[20549] is not None, "War Stomp still counts"


def test_off_gcd_per_client() -> None:
    defaults = read("Data", "Forever", "Defaults.lua")
    start = defaults.index("local OFF_GCD = {")
    table = defaults[start:defaults.index("\n}", start) + 2]
    register = next(line for line in defaults.splitlines() if "RegisterOffGCD(OFF_GCD)" in line)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        local lib = {}
        LibStub = setmetatable({ NewLibrary = function() return lib end }, { __call = function() return lib end })
    """)
    lua.execute(read("Data", "SpellCooldowns.lua"))
    off = lua.eval('LibStub("JustAC-CooldownData").IsOffGCD')
    assert off(1766) is True and off(3045) is False, "Retail: Kick starts no global cooldown"
    lua.execute(table + "\nlocal CooldownData = LibStub('JustAC-CooldownData', true)\n" + register)
    for spell, name in ((1766, "Kick"), (6552, "Pummel"), (1719, "Recklessness"), (22812, "Barkskin"),
                        (586, "Fade"), (1953, "Blink"), (75, "Auto Shot"), (14251, "Riposte")):
        assert off(spell) is False, f"Forever: {name} is not off the global cooldown"
    for spell, name in ((3045, "Rapid Fire"), (2973, "Raptor Strike"), (2139, "Counterspell"),
                        (5217, "Tiger's Fury"), (2687, "Bloodrage")):
        assert off(spell) is True, f"Forever: {name} starts no global cooldown"
    assert off(None) is False


def main() -> int:
    test_categories()
    test_off_gcd_per_client()
    print("Ability data: categories, cast stoppers and each client's off-GCD spells hold")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
