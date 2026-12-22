# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Bar and spell lookups that are remembered between reads, checked outside the game.

Loads the real ActionBarScanner.lua, MacroParser.lua and SpellDB.lua with the WoW API stubbed.
What is under test is when a remembered answer is reused and when it is dropped:

- a spell with no direct button is searched for once per refresh interval, not on every read
- each keyless spell retries its hotkey on its own clock, so one cannot starve another
- the main bar's page is re-read when the page changes, and the shown page owns the keys
- a proc's override id is cleared with the proc, even after the override has ended
- one walk of the macro list, however many slots and spells are looked for in it
- a macro body is split into its lines once, and again when the macros change
- a spell's instant or hardcast class follows the cast time of the info it is asked with
- an enrage dispel that needs a passive talent is offered when that talent is known

Run: python tools/test_bar_lookup_caches.py
"""
from pathlib import Path

from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent

SCANNER_PRELUDE = r"""
-- Any WoW global the scanner touches but this test does not care about: callable, nil.
local stub; stub = setmetatable({}, { __index = function() return stub end, __call = function() return nil end })
setmetatable(_G, { __index = function() return stub end })
clock = 100
function GetTime() return clock end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
SPELLS = { [111] = 'Alpha', [222] = 'Beta', [333] = 'Gamma', [444] = 'Delta' }
BAR, BINDS, PAGE, BONUS, DISPLAY = {}, {}, 1, 0, {}
searches, barWalks = {}, 0
C_Spell = { GetSpellInfo = function(id) return SPELLS[id] and { name = SPELLS[id] } or nil end }
C_Item = { GetItemSpell = function() return nil end }
C_ActionBar = {
    FindSpellActionButtons = function(id)
        searches[id] = (searches[id] or 0) + 1
        local out = {}
        for slot, sid in pairs(BAR) do if sid == id then out[#out + 1] = slot end end
        table.sort(out)
        return out
    end,
    GetActionBarPage = function() return PAGE end,
    GetBonusBarOffset = function() return BONUS end,
}
HasAction = function(slot) return BAR[slot] ~= nil end
GetBindingKey = function(cmd) return BINDS[cmd] end
local libs = {}
LibStub = setmetatable({
    libs = libs,
    NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end,
    IterateLibraries = function(self) return pairs(self.libs) end,
}, { __call = function(_, name) return libs[name] end })
libs["JustAC-BlizzardAPI"] = {
    GetAddon = function() return { db = { profile = {} } } end,
    GetActionInfo = function(slot) if BAR[slot] then return "spell", BAR[slot] end end,
    GetBarSpells = function()
        barWalks = barWalks + 1
        local entries = {}
        for slot, id in pairs(BAR) do entries[#entries + 1] = { slot = slot, id = id } end
        return entries
    end,
    IsSecretValue = function() return false end,
    IsPassiveSpell = function() return false end,
    GetDisplaySpellID = function(id) return DISPLAY[id] or id end,
}
"""

MACRO_PRELUDE = r"""
local stub; stub = setmetatable({}, { __index = function() return stub end, __call = function() return nil end })
setmetatable(_G, { __index = function() return stub end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
local libs = {}
LibStub = setmetatable({ libs = libs, NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
B.GetDebugMode = function() return false end
B.GetSpellInfo = function() return nil end
C_Spell = { GetOverrideSpell = function() return nil end, GetSpellInfo = function() return nil end }
C_SpecializationInfo = { GetSpecialization = function() return 0 end }
GetTime = function() return 100 end
MAX_ACCOUNT_MACROS = 120
texts = { [1] = "Burst", [2] = "Burst" }
bodies = { "/cast Smite\n/cast Fireball", "/cast Frostbolt", "/cast Smite" }
macroNames = { "Burst", "Other", "Third" }
macroReads = 0
function GetActionText(slot) return texts[slot] end
-- A macro showing a spell reports that spell's id, not the macro's index: the list walk.
function GetActionInfo() return "macro", 585, "spell" end
function GetMacroInfo(i)
    if type(i) == "number" then macroReads = macroReads + 1 end
    local index = type(i) == "number" and i or nil
    if index and bodies[index] then return macroNames[index], 0, bodies[index] end
end
function GetNumMacros() return 3, 0 end
"""

SPELLDB_PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
C_Spell = {}
C_SpecializationInfo = { GetSpecialization = function() return 1 end }
function UnitClass() return "Evoker", "EVOKER" end
GetTime = function() return 0 end
known, passive = {}, {}
function IsPlayerSpell(id) return known[id] == true end
-- The game's rule for what can be offered: known, and never a passive.
LibStub:NewLibrary("JustAC-BlizzardAPI").IsSpellAvailable = function(id)
    return known[id] == true and not passive[id]
end
"""


def scanner_runtime(setup=""):
    """The scanner over the bars and bindings `setup` describes (bindings are read once)."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(SCANNER_PRELUDE)
    lua.execute(setup)
    lua.execute((ROOT / "ActionBarScanner.lua").read_text(encoding="utf-8"))
    scanner = lua.eval('LibStub.libs["JustAC-ActionBarScanner"]')
    scanner.RebuildKeybindCache()
    return lua, scanner


def check_direct_slot_miss():
    lua, scanner = scanner_runtime("BAR = { [3] = 444 }; BINDS = { ACTIONBUTTON3 = '3' }")
    run, walks = lua.execute, lambda: lua.eval("barWalks")
    assert scanner.GetDirectSlotForSpell(444) == 3, "a spell on a button has that slot"
    assert scanner.GetDirectSlotForSpell(111) is None, "a spell on no button has none"
    first = walks()
    for _ in range(5):
        assert scanner.GetDirectSlotForSpell(111) is None
    assert walks() == first, "a recent miss is not searched for again"
    run("clock = clock + 0.25")
    assert scanner.GetDirectSlotForSpell(111) is None
    assert walks() == first + 1, "the miss expires and one more search runs"
    # The spell is put on a bar: the slot-change wipe drops the miss at once.
    run("BAR[5] = 111")
    assert scanner.GetDirectSlotForSpell(111) is None, "inside the interval, before the bar event"
    scanner.InvalidateHotkeyCache()
    assert scanner.GetDirectSlotForSpell(111) == 5, "a cache wipe drops the remembered miss"
    assert scanner.GetDirectSlotForSpell(444) == 3, "hits are unaffected"
    print("direct slot: a miss is remembered for one interval and dropped by a wipe")


def check_hotkey_retry_per_spell():
    lua, scanner = scanner_runtime("BINDS = { ACTIONBUTTON3 = '3' }")
    run = lua.execute
    assert scanner.GetSpellHotkey(111) == "" and scanner.GetSpellHotkey(222) == "", "neither is on a bar"
    # 222 gets a keyed button with no bar event (an override that had not settled). 111 never
    # gets one and is asked first every time.
    run("BAR[3] = 222")
    assert scanner.GetSpellHotkey(111) == "", "the keyless spell retries first"
    assert scanner.GetSpellHotkey(222) == "3", "and does not use up the other spell's retry"
    # The throttle still holds per spell.
    before = lua.eval("searches[111]")
    for _ in range(5):
        assert scanner.GetSpellHotkey(111) == ""
    assert lua.eval("searches[111]") == before, "inside its interval a keyless spell is not rescanned"
    run("clock = clock + 0.25")
    scanner.GetSpellHotkey(111)
    assert lua.eval("searches[111]") == before + 1, "one rescan when its interval has passed"
    print("hotkey retry: each keyless spell retries on its own clock")


def check_bar_page():
    lua, scanner = scanner_runtime(
        "BAR = { [2] = 444, [14] = 111, [26] = 333, [74] = 222 }; BINDS = { ACTIONBUTTON2 = '2' }")
    run = lua.execute
    assert scanner.GetSpellHotkey(444) == "2", "page 1: its own button"
    assert scanner.GetSpellHotkey(111) == "", "page 1: a page-2 spell has no key"
    run("PAGE = 2")
    scanner.OnBarPageChanged()
    assert scanner.GetSpellHotkey(111) == "2", "page 2 shown: its button takes the key"
    assert scanner.GetSpellHotkey(444) == "", "the hidden page-1 button no longer claims it"
    # Page 3 shares its slots with the right bar; the main-bar key presses what is shown.
    run("PAGE = 3")
    scanner.OnBarPageChanged()
    assert scanner.GetSpellHotkey(333) == "2", "page 3 shown: main-bar key, the right bar being unbound"
    run("PAGE = 1")
    scanner.OnBarPageChanged()
    assert scanner.GetSpellHotkey(444) == "2" and scanner.GetSpellHotkey(111) == "", "back on page 1"
    # A form bar shows on page 1 only, with the base bar as the fallback.
    run("BONUS = 1")
    scanner.OnSpecialBarChanged()
    assert scanner.GetSpellHotkey(222) == "2", "form bar: its button takes the key"
    assert scanner.GetSpellHotkey(444) == "2", "form bar: the base bar stays the fallback"
    run("PAGE = 2")
    scanner.OnBarPageChanged()
    assert scanner.GetSpellHotkey(111) == "2", "a chosen page wins over the form bar"
    assert scanner.GetSpellHotkey(222) == "", "the form bar is not shown then"
    # Without C_ActionBar's reads the older globals answer.
    _, scanner2 = scanner_runtime("""
        C_ActionBar.GetActionBarPage, C_ActionBar.GetBonusBarOffset = nil, nil
        function GetActionBarPage() return 2 end
        BAR = { [14] = 111 }; BINDS = { ACTIONBUTTON2 = '2' }
    """)
    assert scanner2.GetSpellHotkey(111) == "2", "the global page read is the fallback"
    # On a page shared with a multi-bar, an unbound main-bar key leaves the multi-bar's key.
    _, scanner3 = scanner_runtime("""
        PAGE = 3
        BAR = { [26] = 333, [27] = 444 }
        BINDS = { ACTIONBUTTON2 = '2', MULTIACTIONBAR3BUTTON2 = 'F2', MULTIACTIONBAR3BUTTON3 = 'F3' }
    """)
    assert scanner3.GetSpellHotkey(333) == "2", "shared page: a keyed main-bar button wins"
    assert scanner3.GetSpellHotkey(444) == "F3", "shared page: a keyless one keeps the multi-bar key"
    print("bar page: a page change re-reads the page; the shown page owns the main-bar keys")


def check_proc_alias():
    lua, scanner = scanner_runtime()
    run = lua.execute

    def procs():
        return sorted(scanner.GetSpellbookProccedSpells().values())

    run("DISPLAY[10] = 20")
    scanner.OnProcShow(10)
    assert procs() == [10, 20], "a proc marks the spell and what it currently shows as"
    run("DISPLAY[10] = nil")   # the override ends before the glow is hidden
    scanner.OnProcHide(10)
    assert procs() == [], "the hide clears the id the show added"
    # An id with its own glow is not this proc's to clear.
    scanner.OnProcShow(20)
    run("DISPLAY[10] = 20")
    scanner.OnProcShow(10)
    run("DISPLAY[10] = nil")
    scanner.OnProcHide(10)
    assert procs() == [20], "another proc's own glow stays"
    scanner.OnProcHide(20)
    assert procs() == []
    print("procs: an override id marked by a proc is cleared with it")


def check_macro_candidates():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(MACRO_PRELUDE)
    lua.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    parser = lua.eval('LibStub.libs["JustAC-MacroParser"]')
    run, reads = lua.execute, lambda: lua.eval("macroReads")

    assert parser.GetMacroSpellInfo(1, 585, "Smite") is not None, "the macro casts Smite"
    assert reads() == 3, "one walk of the macro list"
    assert parser.GetMacroSpellInfo(1, 133, "Fireball") is not None
    assert parser.GetMacroSpellInfo(1, 116, "Frostbolt") is None, "not in the macro on this slot"
    assert reads() == 3, "more spells looked for in the same slot: no more walks"
    assert parser.GetMacroSpellInfo(2, 585, "Smite") is not None
    assert reads() == 3, "another slot shares the walk"
    # The slot is given another macro: only that slot is read again.
    run("texts[1] = 'Other'")
    parser.InvalidateMacroSlot(1)
    assert parser.GetMacroSpellInfo(1, 116, "Frostbolt") is not None, "the slot's new macro"
    assert parser.GetMacroSpellInfo(1, 585, "Smite") is None
    assert parser.GetMacroSpellInfo(2, 133, "Fireball") is not None, "the other slot kept its list"
    assert reads() == 6, "a changed slot reads the list again, once"
    # A macro is edited: everything is read again.
    run("bodies[1] = '/cast Frostbolt'")
    parser.InvalidateMacroCache()
    assert parser.GetMacroSpellInfo(2, 585, "Smite") is None, "the edited body"
    assert parser.GetMacroSpellInfo(2, 116, "Frostbolt") is not None
    assert reads() == 9
    # The login frames ask for every (slot, spell) pair: the bodies are split once, not per pair.
    fresh = LuaRuntime(unpack_returned_tuples=True)
    fresh.execute(MACRO_PRELUDE)
    fresh.execute("""
        local gmatch = string.gmatch
        splits = 0
        string.gmatch = function(s, p)
            if p == "[^\\r\\n]+" then splits = splits + 1 end
            return gmatch(s, p)
        end
    """)
    fresh.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    parser = fresh.eval('LibStub.libs["JustAC-MacroParser"]')
    for spell in range(1000, 1025):
        for slot in (1, 2):
            assert parser.GetMacroSpellInfo(slot, spell, f"Spell {spell}") is None
            parser.MacroHoldsSpell(slot, spell, f"Spell {spell}")
    assert fresh.eval("splits") <= 3, f"three bodies, split {fresh.eval('splits')} times"
    # /startattack is matched by Attack's name in the player's language. Read before the client has
    # that name, the line must not be kept under the English stand-in.
    late = LuaRuntime(unpack_returned_tuples=True)
    late.execute(MACRO_PRELUDE)
    late.execute("""
        bodies[1] = "/startattack"
        C_Spell.GetSpellInfo = function() local name = rawget(_G, "attack"); return name and { name = name } or nil end
    """)
    late.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    parser = late.eval('LibStub.libs["JustAC-MacroParser"]')
    assert parser.GetMacroSpellInfo(1, 133, "Feuerball") is None
    late.execute("attack = 'Angreifen'")
    assert parser.GetMacroSpellInfo(1, 6603, "Angreifen") is not None, "found once the name is known"
    print("macros: the list is walked and its bodies split once until a slot or the macros change")


def check_item_macros():
    """An item's key through a macro that uses it: by name, by number, or by the slot it is worn in."""
    def runtime(*bodies, setup=""):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute(SCANNER_PRELUDE)
        lua.execute("""
            NAMES, WORN, MACROS, ITEMS = { [6529] = 'Shiny Bauble', [118] = 'Minor Healing Potion' }, {}, {}, {}
            C_Item.GetItemNameByID = function(id) return NAMES[id] end
            GetInventoryItemID = function(_, slot) return WORN[slot] end
            C_SpecializationInfo = { GetSpecialization = function() return 0 end }
            local B = LibStub.libs["JustAC-BlizzardAPI"]
            B.GetDebugMode = function() return false end
            B.GetSpellInfo = function() return nil end
            GetActionInfo = function(slot)
                if MACROS[slot] then return 'macro', slot end
                if ITEMS[slot] then return 'item', ITEMS[slot] end
                if BAR[slot] then return 'spell', BAR[slot] end
            end
            B.GetActionInfo = GetActionInfo
            HasAction = function(slot) return GetActionInfo(slot) ~= nil end
            GetActionText = function(slot) return MACROS[slot] and 'm' .. slot or nil end
            GetMacroInfo = function(i)
                if type(i) == 'number' and MACROS[i] then return 'm' .. i, 0, MACROS[i] end
            end
            GetNumMacros = function() return 12, 0 end
            for i = 1, 12 do BINDS['ACTIONBUTTON' .. i] = tostring(i % 10) end
        """)
        for i, body in enumerate(bodies, 1):
            lua.globals().MACROS[i] = body
        lua.execute(setup)
        lua.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
        lua.execute((ROOT / "ActionBarScanner.lua").read_text(encoding="utf-8"))
        scanner = lua.eval('LibStub.libs["JustAC-ActionBarScanner"]')
        scanner.RebuildKeybindCache()
        return lua, scanner

    for body in ("/use Shiny Bauble", "/use item:6529", "#showtooltip\n/cast [combat] Alpha; shiny bauble",
                 "/castsequence Alpha, Shiny Bauble"):
        assert runtime(body)[1].GetItemHotkey(6529) == "1", body
    for body in ("/use item:65291", "/use Shiny Bauble Box", "/use Minor Healing Potion", "/say Shiny Bauble"):
        assert runtime(body)[1].GetItemHotkey(6529) == "", body
    assert runtime("/use [mod:shift] Shiny Bauble; Alpha")[1].GetItemHotkey(6529) == "S1", "with its modifier"
    # Worn: by slot number, and only the item in that slot.
    lua, scanner = runtime("/use 13", setup="WORN[13] = 118")
    assert scanner.GetItemHotkey(118) == "1" and scanner.GetItemHotkey(6529) == ""
    # The item's own button wins; an unbound one does not hide a keyed macro.
    assert runtime("/use Shiny Bauble", setup="ITEMS = { [2] = 6529 }")[1].GetItemHotkey(6529) == "2"
    assert runtime("/use Shiny Bauble", setup="ITEMS = { [2] = 6529 }; BINDS.ACTIONBUTTON2 = nil"
                   )[1].GetItemHotkey(6529) == "1"
    # The item's name can arrive after the first look.
    lua, scanner = runtime("/use Shiny Bauble", setup="NAMES[6529] = nil")
    assert scanner.GetItemHotkey(6529) == ""
    lua.execute("NAMES[6529] = 'Shiny Bauble'; clock = clock + 10")
    assert scanner.GetItemHotkey(6529) == "1", "asked again once the client has it"
    # Also with another keyless item asked for first each pass, and with an unbound button of its own.
    for setup in ("NAMES[6529] = nil", "NAMES[6529] = nil; ITEMS = { [2] = 6529 }; BINDS.ACTIONBUTTON2 = nil"):
        lua, scanner = runtime("/use Shiny Bauble", setup=setup)
        scanner.GetItemHotkey(999)
        assert scanner.GetItemHotkey(6529) == ""
        lua.execute("NAMES[6529] = 'Shiny Bauble'; clock = clock + 0.3")
        scanner.GetItemHotkey(999)
        assert scanner.GetItemHotkey(6529) == "1", setup
    # Two keyed macros: the plainer one, then the lower slot.
    assert runtime("/cast Alpha\n/use Shiny Bauble", "/use Shiny Bauble")[1].GetItemHotkey(6529) == "2"
    assert runtime("/say hi", "/use Shiny Bauble", "/use Shiny Bauble", "/use Shiny Bauble")[1].GetItemHotkey(6529) == "2"
    # Under a form bar (slots 73-84 on the same keys) page 1's buttons are hidden: only a fallback.
    form = "BONUS = 1; "
    macro = "MACROS[77] = '/use Shiny Bauble'"
    assert runtime("/say hi", "/use [combat] Shiny Bauble", setup=form + macro)[1].GetItemHotkey(6529) == "5"
    assert runtime("/say hi", "/use Shiny Bauble", setup=form)[1].GetItemHotkey(6529) == "2"
    assert runtime(setup=form + "ITEMS = { [2] = 6529, [77] = 6529 }")[1].GetItemHotkey(6529) == "5"
    assert runtime(setup=form + "ITEMS = { [2] = 6529 }; " + macro)[1].GetItemHotkey(6529) == "5"
    # Hidden button first seen without the item's name: the visible macro wins once it loads. The
    # item's own slot stays known for the slot-based reads.
    lua, scanner = runtime(setup=form + "ITEMS = { [2] = 6529 }; NAMES[6529] = nil; " + macro)
    assert scanner.GetItemHotkey(6529) == "2"
    lua.execute("NAMES[6529] = 'Shiny Bauble'; clock = clock + 0.3")
    assert scanner.GetItemHotkey(6529) == "5" and scanner.GetDirectSlotForItem(6529) == 2
    # The use spell's own lookup records the item's slot first: macros are still looked at.
    lua, scanner = runtime("/use Shiny Bauble", setup="ITEMS = { [2] = 6529 }; BINDS.ACTIONBUTTON2 = nil;"
                           "SPELLS[8087] = 'Lure'; GetItemSpell = function() return 'Lure', 8087 end;"
                           "C_Item.GetItemSpell = GetItemSpell")
    scanner.GetSpellHotkey(8087)
    assert scanner.GetDirectSlotForItem(6529) == 2 and scanner.GetItemHotkey(6529, 8087) == "1"
    # An unbound button is still the item's slot.
    lua, scanner = runtime(setup="ITEMS = { [2] = 6529 }; BINDS.ACTIONBUTTON2 = nil")
    assert scanner.GetItemHotkey(6529) == "" and scanner.GetDirectSlotForItem(6529) == 2
    # Asked for every frame: a found item is scanned for once, a missing one four times a second.
    for body, most in (("/use Shiny Bauble", 1), ("/say hi", 5)):
        lua, scanner = runtime(body)
        # Each scan reads the item's name once.
        lua.execute("names = 0; local name = C_Item.GetItemNameByID; C_Item.GetItemNameByID = function(id) names = names + 1 return name(id) end")
        for _ in range(60):
            scanner.GetItemHotkey(6529)
            lua.execute("clock = clock + 1 / 60")
        assert 1 <= lua.eval("names") <= most, (body, lua.eval("names"))
    # A key another addon lends an item or a spell answers before the bars, until it is taken back.
    lua, scanner = runtime("/use Shiny Bauble", setup="BAR[3] = 111; redraws = 0;"
                           "LibStub.libs['JustAC-UIRenderer'] = { InvalidateHotkeyCache = function() redraws = redraws + 1 end }")
    for _ in range(3):
        scanner.SetLentKeys(lua.eval("{ [111] = 'SPACE', [-6529] = 'SPACE' }"))
    assert scanner.GetSpellHotkey(111) == "Spc" and scanner.GetItemHotkey(6529) == "Spc"
    assert scanner.GetNormalizedHotkey("Spc") == "SPACE", "the press flash knows the key"
    assert lua.eval("redraws") == 1, "icons look again only when it changes"
    scanner.SetLentKeys(lua.eval("{}"))
    assert scanner.GetSpellHotkey(111) == "3" and scanner.GetItemHotkey(6529) == "1"
    assert lua.eval("redraws") == 2
    # Kept between scans, and dropped with the other caches.
    lua, scanner = runtime("/use Shiny Bauble")
    assert scanner.GetItemHotkey(6529) == "1"
    lua.execute("MACROS = {}")
    assert scanner.GetItemHotkey(6529) == "1"
    lua.eval('LibStub.libs["JustAC-MacroParser"]').InvalidateMacroCache()
    scanner.InvalidateHotkeyCache()
    assert scanner.GetItemHotkey(6529) == ""
    print("items: a keyed macro that uses the item gives it a key")


def spelldb_runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(SPELLDB_PRELUDE)
    lua.execute((ROOT / "SpellDB.lua").read_text(encoding="utf-8"))
    return lua


def check_move_cast_class():
    lua = spelldb_runtime()
    castable = lua.eval("function(id, castTime) local info = castTime and { castTime = castTime } or nil "
                        "return LibStub('JustAC-SpellDB').IsMoveCastableNow(id, info) end")
    assert castable(172, None) is None, "no info yet: unknown"
    assert castable(172, 2000) is False, "a hardcast with no proc"
    assert castable(172, None) is False, "no info: the last class read answers"
    # A talent makes it instant; the caller's info is refreshed when spells change.
    assert castable(172, 0) is True, "instant once its cast time reads zero"
    assert castable(172, None) is True
    assert castable(172, 2000) is False, "and a hardcast again when the talent is gone"
    lua.execute("LibStub('JustAC-SpellDB').RegisterChanneledSpells({ [5143] = true })")
    assert castable(5143, 0) is False, "a channel reads cast time zero and is never castable moving"
    assert castable(75, 0) is False, "an auto-repeat shot fires only standing still"
    assert castable(75, 2000) is False
    print("move-cast class: instant or hardcast follows the info given; channel and auto-repeat are fixed")


def check_soothe_talent_gate():
    lua = spelldb_runtime()
    lua.execute("""
        LibStub('JustAC-SpellDB').RegisterSootheAbilities({
            [406971] = { reach = "ranged", requires = { 374346 } },
            [2908] = { reach = "ranged" },
        })
        passive[374346] = true
    """)
    resolve = lua.eval("function() local r = LibStub('JustAC-SpellDB').ResolveSootheSpells() "
                       "return r and r[1] and r[1].spellID, r and #r or 0 end")
    assert resolve() == (None, 0), "nothing known: no enrage dispel"
    lua.execute("known[406971] = true")
    assert resolve() == (None, 0), "the spell without its enabling talent is not one"
    lua.execute("known[374346] = true")
    assert resolve() == (406971, 1), "a known passive talent opens the gate"
    lua.execute("known[2908] = true; known[406971] = nil")
    assert resolve() == (2908, 1), "an ungated dispel needs no talent"
    print("soothe: a passive enabling talent counts when it is known")


def main():
    check_direct_slot_miss()
    check_hotkey_retry_per_spell()
    check_bar_page()
    check_proc_alias()
    check_macro_candidates()
    check_item_macros()
    check_move_cast_class()
    check_soothe_talent_gate()


if __name__ == "__main__":
    main()
