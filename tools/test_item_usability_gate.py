# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Item usability gate (SpellDB.IsItemUsable) on BOTH clients: an owned item the player cannot
# use (required level above theirs, or the game's own use check says no) is never picked for
# the defensive queue (defensive-list items, the emergency potion) or the Preparation queue
# (recovery food / drink / bandages, buff consumables). Unknown reads keep emergency items.
#
# Run: python tools/test_item_usability_gate.py
import sys
from pathlib import Path

from lupa.lua51 import LuaRuntime as PlainLuaRuntime  # type: ignore[import-not-found]

import test_state_learning as state
from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
secret = {}
function issecretvalue(v) return rawequal(v, secret) end
owned, usable, noMana, minLevel, broken = {}, {}, {}, {}, {}
playerLevel = 20
C_Item = {
    GetItemCount = function(id) return owned[id] or 0 end,
    IsUsableItem = function(id)
        if broken[id] then error("item api") end
        if usable[id] == "secret" then return secret, secret end
        return usable[id] ~= false, noMana[id] == true
    end,
    -- itemMinLevel is the 5th return; nil models item data not cached yet.
    GetItemInfo = function(id)
        if minLevel[id] == nil then return nil end
        return "item" .. id, "link", 1, 1, minLevel[id]
    end,
}
function UnitLevel() return playerLevel end
heals = {}
C_TooltipInfo = { GetItemByID = function(id)
    return { lines = { { leftText = "Use: Restores " .. (heals[id] or 0) .. " health." } } }
end }
function UnitHealthMax() return 100000 end
combat = false
function InCombatLockdown() return combat end
C_Spell = {}
C_SpecializationInfo = { GetSpecialization = function() return 1 end }
function UnitClass() return "WARRIOR", "WARRIOR" end
function GetTime() return 0 end
function CreateFrame()
    local f = {}
    function f:RegisterEvent() end
    function f:RegisterUnitEvent() end
    function f:SetScript() end
    return f
end
"""


def load(forever):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    if forever:
        lua.execute("WOW_PROJECT_CAMELOT = 18; WOW_PROJECT_ID = 18")
    for f in ("SpellDB.lua", "Data/HealingItems.lua", "Data/PrecombatBuffs.lua",
              "Data/Forever/Consumables.lua"):
        lua.execute((ROOT / f).read_text(encoding="utf-8"))
    return lua, lua.eval('LibStub("JustAC-SpellDB")')


def check_gate(lua, sdb, check, tag):
    lua.execute("usable, noMana, minLevel, broken, playerLevel = {}, {}, {}, {}, 20")
    check(sdb.IsItemUsable(10) is True, f"{tag}: usable, item data not cached yet")
    lua.execute("minLevel[10] = 45")
    check(sdb.IsItemUsable(10) is False, f"{tag}: required level above the player's, though the game says usable")
    lua.execute("playerLevel = 45")
    check(sdb.IsItemUsable(10) is True, f"{tag}: usable once the player reaches it")
    lua.execute("usable[11] = false")
    check(sdb.IsItemUsable(11) is False, f"{tag}: the game's own use check says no (zone, skill, class)")
    lua.execute("usable[12], noMana[12] = false, true")
    check(sdb.IsItemUsable(12) is True, f"{tag}: lack of mana alone is not 'cannot use'")
    lua.execute("broken[13] = true")
    check(sdb.IsItemUsable(13) is None, f"{tag}: a failed read is unknown")
    lua.execute("usable[14] = 'secret'")
    check(sdb.IsItemUsable(14) is None, f"{tag}: a secret read is unknown")
    lua.execute("usable[14], minLevel[14], playerLevel = 'secret', 60, 20")
    check(sdb.IsItemUsable(14) is False, f"{tag}: the level read still decides when the use check is secret")
    lua.execute("minLevel[15], playerLevel = 60, secret")
    check(sdb.IsItemUsable(15) is True, f"{tag}: a secret player level skips the level read")
    check(sdb.IsItemUsable(0) is False and sdb.IsItemUsable(None) is False, f"{tag}: no item")


def check_forever_recovery(lua, sdb, check):
    lua.execute("usable, noMana, minLevel, broken, playerLevel = {}, {}, {}, {}, 20")
    own = lambda ids: lua.execute("owned = {" + ",".join(f"[{i}]=1" for i in ids) + "}"
                                  + '; LibStub("JustAC-SpellDB").MarkConsumableBagsDirty()')
    own([159, 231778])        # Refreshing Spring Water + Mountain Spring Water (level 55)
    lua.execute("minLevel[231778] = 55")
    check(sdb.GetBestRecoveryItem("drink")[0] == 159,
          "forever: drink above the player's level is skipped even when the use check says yes")
    lua.execute("playerLevel = 55")
    check(sdb.GetBestRecoveryItem("drink")[0] == 231778, "forever: offered once the player reaches it")
    lua.execute("playerLevel = 20; broken[159] = true")
    check(sdb.GetBestRecoveryItem("drink")[0] is None,
          "forever: Preparation offers nothing it cannot confirm usable")


def check_emergency_potion(lua, sdb, check):
    # Retail healing list: the first two entries stand in for a high- and a low-level pot.
    lua.execute("usable, noMana, minLevel, broken, playerLevel, combat = {}, {}, {}, {}, 20, false")
    hi, lo = 241298, 271884
    lua.execute(f"owned = {{ [{hi}] = 1, [{lo}] = 1 }}; heals[{hi}] = 50000; heals[{lo}] = 1000;"
                f"minLevel[{hi}] = 80; minLevel[{lo}] = 10")
    sdb.MarkHealingBagsDirty()
    check(sdb.GetBestHealingItem() == lo, "retail: the stronger pot above the player's level is skipped")
    lua.execute("playerLevel = 80; combat = true")
    check(sdb.GetBestHealingItem() == hi, "retail: after a level-up the stronger pot is picked, no rescan")
    lua.execute(f"broken[{hi}] = true; broken[{lo}] = true")
    check(sdb.GetBestHealingItem() == hi, "retail: an unknown read keeps the emergency pot")
    lua.execute(f"broken = {{}}; usable[{hi}] = false; usable[{lo}] = false")
    check(sdb.GetBestHealingItem() is None, "retail: no pot the player can use, no pot shown")


def check_defensive_item_state(check):
    for forever in (False, True):
        lua = PlainLuaRuntime(unpack_returned_tuples=True)
        lua.execute(state.STUBS)
        lua.globals().forever = forever
        lua.execute("""
            unusableItems = {}
            local base = LibStub
            local gate = { IsItemUsable = function(id)
                if unusableItems[id] == "unknown" then return nil end
                return not unusableItems[id]
            end }
            LibStub = setmetatable({ NewLibrary = function() return {} end }, { __call = function(_, n)
                if n == "JustAC-SpellDB" then return gate end
                return base(n)
            end })
        """)
        lua.execute("assert(loadstring(...))()", state.SOURCE)
        b = lua.globals().BlizzardAPI
        tag = "forever" if forever else "retail"
        check(b.CheckDefensiveItemState(5512) == (True, True, False), f"{tag}: a usable owned item is offered")
        lua.execute("unusableItems[5512] = true")
        check(b.CheckDefensiveItemState(5512) == (False, False, False),
              f"{tag}: an owned item the player cannot use counts as not held")
        lua.execute("unusableItems[5512] = 'unknown'")
        check(b.CheckDefensiveItemState(5512) == (True, True, False), f"{tag}: unknown keeps the item")


def main():
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    rlua, r = load(False)
    check_gate(rlua, r, check, "retail")
    check_emergency_potion(rlua, r, check)
    flua, f = load(True)
    check_gate(flua, f, check, "forever")
    check_forever_recovery(flua, f, check)
    check_defensive_item_state(check)

    for why in bad:
        print("FAIL:", why)
    if bad:
        sys.exit(1)
    print("item usability gate: both clients skip items above the player's level or refused by the "
          "game's use check, keep emergency items on unknown reads, and hide unusable defensive items")


if __name__ == "__main__":
    main()
