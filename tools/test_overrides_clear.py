# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The Overrides index row's x, checked outside the game.
#
# The row lists badges (visibility, queue and item settings, hotkey label, sets, taken off
# the bars) and its x asks "Remove every customization for X?". It must clear exactly what
# those badges show: list membership is not a customization, and the priority lists it
# would otherwise reach (My List, defensive, group help, pet, gap-closer, burst) have no
# Undo. These cases pin both halves down.
#
# Run: python tools/test_overrides_clear.py

import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

SRC = Path(__file__).resolve().parent.parent / "Options" / "Abilities.lua"

PRELUDE = """
local libs = {}
LibStub = setmetatable({
    NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end,
    GetLibrary = function(_, name, silent)
        if not libs[name] and not silent then error("missing library " .. tostring(name)) end
        return libs[name]
    end,
}, { __call = function(self, name, silent) return self:GetLibrary(name, silent) end })

ERR_NOT_IN_COMBAT, SPELL_FAILED_NOT_KNOWN = "not in combat", "not known"
function InCombatLockdown() return false end

SPELL, OTHER, ITEM = 100, 200, -300
views, listRemoves, placed = {}, 0, nil

libs["AceConfigRegistry-3.0"] = { NotifyChange = function() end }
libs["AceLocale-3.0"] = { GetLocale = function()
    return setmetatable({}, { __index = function(_, k) return k end })
end }
libs["JustAC-OptionsWidgets"] = {}
libs["JustAC-ListWidget"] = { selected = {} }
libs["JustAC-OptionsSpellSearch"] = {
    DisplayInfo = function(id) return "Spell" .. tostring(id) end,
    StripColor = function(s) return s end,
}
libs["JustAC-SpellDB"] = { GetSpecKey = function() return "SPEC" end }
libs["JustAC-SpellQueue"] = { InvalidateRotationCache = function() end }
libs["JustAC-UIRenderer"] = { RefreshSetIndicator = function() end }
libs["JustAC-Options"] = { RefreshAllDynamic = function() end }
libs["JustAC-ActionBarScanner"] = {
    PlaceSpells = function(slots) placed = slots; return #slots, 0, {} end,
}
-- Every list the x used to reach. A Remove call at all is the failure.
local function listDesc(key)
    return { key = key, after = function() end }
end
libs["JustAC-OptionsSpellLists"] = {
    LISTS = { listDesc("custom"), listDesc("defensive"), listDesc("grouphelp"),
              listDesc("petrez"), listDesc("petheal"), listDesc("gap"), listDesc("burst") },
    RegisterView = function(key, view) views[key] = view end,
    Remove = function() listRemoves = listRemoves + 1; return true end,
    IndexOf = function(t, v) for i, x in ipairs(t) do if x == v then return i end end end,
}

profile = {
    blacklistedSpells = { SPEC = { [SPELL] = true, [OTHER] = true } },
    defensives = {
        spellSettings = { [SPELL] = { alwaysShow = true, waitBelow = 50 }, [OTHER] = { alwaysShow = true } },
        itemSettings = { [300] = { combatHide = true } },
    },
    hotkeyOverrides = { [SPELL] = "F", [OTHER] = "G" },
    situationalSets = { SPEC = { { spells = { [SPELL] = true, [OTHER] = true } } } },
    customQueue = { SPEC = { enabled = true, spells = { SPELL, OTHER } } },
    gapClosers = { classSpells = { SPEC = { SPELL } } },
    burstTriggers = { SPEC = { SPELL } },
}
addon = {
    db = {
        char = { barRemovals = { SPEC = { [SPELL] = { slots = { { slot = 5, id = SPELL } },
                                                      profile = "Default" } } } },
        profiles = { Default = profile },
        GetCurrentProfile = function() return "Default" end,
    },
    GetProfile = function() return profile end,
    InvalidateCaches = function() end,
    ForceUpdateAll = function() end,
    Print = function() end,
}
function csv(t)
    local out = {}
    for i, v in ipairs(t or {}) do out[i] = tostring(v) end
    return table.concat(out, ",")
end
"""


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute(SRC.read_text(encoding="utf-8").replace("\r\n", "\n"))
    run = lua.eval("function(src) return assert(load(src))() end")
    bad = []
    total = 0

    def check(want, got, why):
        nonlocal total
        total += 1
        if want != got:
            bad.append("  FAIL %-58s got %r, want %r" % (why, got, want))

    check(True, run('return views.abilityindex ~= nil'), "the index view is registered")
    check("Remove Customizations confirm", run('return (views.abilityindex.confirmRemove(addon, SPELL))'),
          "the x asks first")

    run('views.abilityindex.forget(addon, SPELL)')

    # What the badges show is gone.
    check(None, run('return profile.blacklistedSpells.SPEC[SPELL]'), "visibility cleared")
    check(None, run('return profile.defensives.spellSettings[SPELL]'), "queue settings cleared")
    check(None, run('return profile.hotkeyOverrides[SPELL]'), "hotkey label cleared")
    check(None, run('return profile.situationalSets.SPEC[1].spells[SPELL]'), "set membership cleared")
    check(None, run('return addon.db.char.barRemovals.SPEC[SPELL]'), "off-bars record put back")
    check(True, run('return placed ~= nil and placed[1].slot == 5'), "...into the slot it came from")

    # List membership is not a customization: no list is touched.
    check(0, run('return listRemoves'), "no priority list is edited")
    check("100,200", run('return csv(profile.customQueue.SPEC.spells)'), "My List keeps the ability")
    check("100", run('return csv(profile.gapClosers.classSpells.SPEC)'), "gap-closer list keeps it")
    check("100", run('return csv(profile.burstTriggers.SPEC)'), "burst list keeps it")

    # Another ability's customizations are left alone.
    check(True, run('return profile.blacklistedSpells.SPEC[OTHER]'), "other ability: visibility kept")
    check(True, run('return profile.defensives.spellSettings[OTHER].alwaysShow'), "other ability: settings kept")
    check("G", run('return profile.hotkeyOverrides[OTHER]'), "other ability: hotkey kept")
    check(True, run('return profile.situationalSets.SPEC[1].spells[OTHER]'), "other ability: set kept")

    # An item clears its item settings the same way.
    run('views.abilityindex.forget(addon, ITEM)')
    check(None, run('return profile.defensives.itemSettings[300]'), "item settings cleared")
    check(0, run('return listRemoves'), "...and still no list is edited")

    for line in bad:
        print(line)
    print("overrides clear: %d case(s), %d failure(s)" % (total, len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
