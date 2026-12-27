# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""What the priority list tools may offer: seeding a list, merging and the new-abilities notice.

On Forever the pool is every learned class spell, taunts and stances included. The tools offer
only what the automatic queue would: a class ability, not upkeep, no reserved role, and one the
tree's list names (or a weapon attack). Retail has no closed list, so only the role and upkeep
rules can bite there.

Extracts PriorityList.IsSuggestable and the CustomQueue snapshot/diff from the real files.

Run: python tools/test_list_suggestions.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
TAUNT, STRIKE, CHARGE_STANCE, SHOOT, ATTACK, UTILITY_MIXED, POISON, HERB = 355, 78, 2457, 5019, 6603, 72, 2823, 2366

PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
PriorityList = LibStub:NewLibrary("JustAC-PriorityList")
roles, named, ranged, upkeep, classAbility = {}, nil, {}, {}, {}
local RF = LibStub:NewLibrary("JustAC-RedundancyFilter")
RF.IsUpkeepSpell = function(id) return upkeep[id] == true end
local RI = LibStub:NewLibrary("JustAC-RotationImport")
RI.IsClassAbility = function(id) return classAbility[id] ~= false end
RI.IsNamed = function(id) return named == nil or named[id] == true end
RI.GetInsertable = function() return {} end
local DB = LibStub:NewLibrary("JustAC-SpellDB")
DB.GetForeverAbilityRole = function(id) return roles[id] end
DB.IsForeverRangedFiller = function(id) return ranged[id] == true end
DB.IsReservedRole = function(id) local r = roles[id]; return r ~= nil and r ~= "mixed", r end
DB.IsWeaponAttack = function(id) return id == 6603 or ranged[id] == true end
RI.RankBase = function(id) return id end
pool = {}
local BAPI = LibStub:NewLibrary("JustAC-BlizzardAPI")
BlizzardAPI = BAPI
BAPI.GetRotationSpells = function() return pool end
BAPI.ResolveSpellID = function(id) return id end
C_Spell = { GetSpellName = function(id) return "spell" .. id end }
function ResolveSpellID(id) return id end
"""


def extract(text, start_marker, end_marker):
    start = text.index(start_marker)
    end = text.index("\nend\n", text.index(end_marker, start))
    return text[start:end + len("\nend\n")]


def check_group_phrases():
    """The settings list words a group condition, and the one a short fight is left out of."""
    text = (ROOT / "Options" / "PriorityList.lua").read_text(encoding="utf-8")
    start, end = text.index("local GatePhrase\n"), text.index("--- One line of plain words for an entry's")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("LibStub = function() end; L = setmetatable({}, {__index=function(_, k) return k end})\n"
                + text[start:end].replace("local GatePhrase\n", "", 1))
    for gate, want in (('{t="group"}', "Priority Cond Grouped"), ('{t="group",neg=true}', "Priority Cond Solo"),
                       ('{t="group",short=8042}', "Priority Cond Grouped Lasting"),
                       ('{t="group",short=8042,neg=true}', "Priority Cond Solo Or Short")):
        assert lua.eval("GatePhrase(%s)" % gate) == want, (gate, want)


def main():
    check_group_phrases()
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    pl = (ROOT / "Options" / "PriorityList.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    lua.execute(extract(pl, "function PriorityList.IsUpkeep(", "function PriorityList.IsUpkeep("))
    lua.execute(extract(pl, "local suggestRI, suggestDB", "function PriorityList.IsSuggestable("))
    cq = (ROOT / "Options" / "CustomQueue.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    snap = extract(cq, "local function RotationKey(", "local function RotationKey(")
    snap += extract(cq, "local function snapshotBaseline(", "local function snapshotBaseline(")
    snap += extract(cq, "local function SnapshotRotation(", "local function SnapshotRotation(")
    snap += extract(cq, "local function DiffRotation(", "local function DiffRotation(")
    snap += extract(cq, "function DiffRotationUncached(", "function DiffRotationUncached(")
    lua.execute("clock = 0; function GetTime() clock = clock + 1; return clock end")
    lua.execute(snap.replace("local function ", "function ")
                + "\nSnapshot, Diff = SnapshotRotation, DiffRotation")

    run = lua.execute
    ok = lua.eval("function(id) return PriorityList.IsSuggestable(id) end")
    bad = []

    def check(want, got, why):
        if want != got:
            bad.append(f"  FAIL {why}: got {got!r}, want {want!r}")

    # Retail: no closed list.
    run(f"roles[{TAUNT}] = 'taunt'; roles[{UTILITY_MIXED}] = 'mixed'; upkeep[{POISON}] = true;"
        f"classAbility[{HERB}] = false")
    check(True, ok(STRIKE), "retail: an attack")
    check(True, ok(CHARGE_STANCE), "retail: no closed list to leave things out")
    check(False, ok(TAUNT), "a reserved role is not offered")
    check(True, ok(UTILITY_MIXED), "a mixed role is")
    check(False, ok(POISON), "upkeep is not offered")
    check(False, ok(HERB), "a profession spell is not offered")
    check(True, ok(-1234), "an item is never judged here")

    # Forever: the tree's list names what may be offered.
    run(f"named = {{ [{STRIKE}] = true }}; ranged[{SHOOT}] = true")
    check(True, ok(STRIKE), "forever: named by the tree")
    check(False, ok(CHARGE_STANCE), "forever: left out by the tree")
    check(True, ok(SHOOT), "forever: a ranged filler is a weapon attack")
    check(True, ok(ATTACK), "forever: Attack is a weapon attack")

    # Seeding and the notice.
    run(f"pool = {{ {STRIKE}, {TAUNT}, {CHARGE_STANCE}, {POISON} }}")
    run("addon = { db = { profile = {} } }")
    run("PriorityList.SortByPriority = nil")
    lua.eval("Snapshot")(lua.eval("addon"), "K")
    check(str(STRIKE), lua.eval("table.concat(addon.db.profile.customQueue.K.spells, ',')"),
          "a new list starts with damage abilities only")
    check(4, lua.eval("#addon.db.profile.customQueue.K.baseline"), "the baseline is the whole pool")

    run(f"pool = {{ {STRIKE}, {TAUNT}, {CHARGE_STANCE}, {POISON}, 1680 }}")
    run(f"named[1680] = true; table.insert(pool, {TAUNT + 1}); roles[{TAUNT + 1}] = 'taunt'")
    added, removed = lua.eval("Diff")(lua.eval("addon"), "K")
    check("1680", ",".join(str(v) for v in (added or {}).values()) if added else None,
          "the notice counts only what Merge would add")
    check(0, len(list(removed.values())) if removed else 0, "nothing removed")
    run(f"pool = {{ {STRIKE}, {TAUNT}, {CHARGE_STANCE}, {POISON}, {TAUNT + 1} }}")
    added, removed = lua.eval("Diff")(lua.eval("addon"), "K")
    check(None, added, "a newly learned taunt is no news")


    # Merge compares by rank family: a list saved at rank 4 already holds the rank 5 a tab shows.
    run("""
        rankBase = { [11564] = 78, [11565] = 78 }
        RI = LibStub("JustAC-RotationImport")
        RI.RankBase = function(id) return rankBase[id] or id end
        mergeCQ = { spells = { 11564 } }
        function CustomQueueFor() return mergeCQ end
        rowsFor = { { id = 11565 }, { id = 1680 }, { id = 2823, upkeep = true } }
        PriorityList.Rows = function() return rowsFor end
        PriorityList.Changed = function() end
        L = setmetatable({}, { __index = function(_, k) return k end })
    """)
    lua.execute(extract(pl, "local function RankFamily(", "local function RankFamily(")
                .replace("local function RankFamily", "function RankFamily"))
    lua.execute(extract(pl, "function PriorityList.MergeFrom(", "function PriorityList.MergeFrom("))
    added = lua.eval("PriorityList.MergeFrom({ GetProfile = function() return {} end }, 'simc')")
    check(1, added, "merge adds only the missing ability")
    check("11564,1680", lua.eval("table.concat(mergeCQ.spells, ',')"),
          "a newer rank of a listed spell is not added twice")

    for line in bad:
        print(line)
    print(f"list suggestions: {len(bad)} failure(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
