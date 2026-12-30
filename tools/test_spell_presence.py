# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""A shown spell that no key casts right now: where is it?

ActionBarScanner.GetSpellPresence tells the cases apart that all used to look like "no
hotkey": a key in another form or stance (a stance-swapping macro), a button with no key, and
a spell on no bar at all. The last one can be dragged off its queue icon onto a bar
(UIFrameFactory.EnableSpellPickup). Loads the real ActionBarScanner.lua and MacroParser.lua.

Run: python tools/test_spell_presence.py
"""
from pathlib import Path

from wow_stubs import LuaRuntime

import test_bar_lookup_caches as bars
import test_macro_parser as macros

ROOT = Path(__file__).resolve().parent.parent

# Bars that hold macros: MACRO[slot] = { [spellName] = modifiers or true }, as the parser's
# any-form reading would answer. In the current form no macro casts anything (GetMacroSpellInfo).
MACRO_SETUP = r"""
MACRO, holds = {}, 0   -- holds: macro walks made (unset globals read as a stub here)
local B = LibStub.libs["JustAC-BlizzardAPI"]
local direct = B.GetActionInfo
B.GetActionInfo = function(slot)
    if MACRO[slot] then return "macro", 1 end
    return direct(slot)
end
local hasAction = HasAction
HasAction = function(slot) return MACRO[slot] ~= nil or hasAction(slot) end
LibStub.libs["JustAC-MacroParser"] = {
    GetMacroSpellInfo = function() return nil end,
    MacroHoldsSpell = function(slot, id, name)
        holds = holds + 1
        local entry = MACRO[slot] and MACRO[slot][name]
        if not entry then return false, nil end
        return true, type(entry) == "table" and entry or {}
    end,
}
"""


def check_shift_macro_key():
    """The key of a macro that shifts first and then casts, and the face a form press wears."""
    lua, scanner = bars.scanner_runtime(MACRO_SETUP + """
        BAR = { [3] = 111 }
        BINDS = { ACTIONBUTTON3 = '3', ACTIONBUTTON5 = '5', ACTIONBUTTON6 = '6' }
        MACRO[5], MACRO[6], MACRO[8] = {}, {}, {}
        modded = false
        shift = { [6] = "Alpha", [8] = "Beta" }   -- slot 8 has no key
        LibStub.libs["JustAC-MacroParser"].ShiftsThenCasts = function(slot, formID, formName, index, id, name)
            if formID == 444 and index == 1 and shift[slot] == name then return { mod = modded and modded[slot] or nil } end
        end
    """)
    key = scanner.GetShiftMacroHotkey
    assert key(111, 444, 1) == ("6", False), "the macro's key, not the spell's own button (3)"
    lua.execute("modded = { [6] = 'any' }")
    assert key(111, 444, 1) == ("+6", True), "and the modifier the press needs"
    lua.execute("modded = false")
    assert key(222, 444, 1) is None, "a macro button with no key"
    assert key(111, 444, 2) is None and key(333, 444, 1) is None, "another form, another spell"
    assert key(111, 444, None) is None, "the form is not known"
    lua.execute("shift[5] = 'Alpha'")
    assert key(111, 444, 1)[0] == "5", "two such macros: the lowest slot, every time"

    lua.execute("""
        now, listed, ready, form = 100, { form = true }, {}, 1
        GetTime = function() return now end
        local SQ = LibStub:NewLibrary("JustAC-SpellQueue")
        SQ._lastCtx = { simcCtx = "st" }
        LibStub.libs["JustAC-RotationImport"] = {
            GetEntry = function(id) if id == 444 then return listed end end,
            PressesAfterForm = function() return { 222, 111 } end,
        }
        starts = {}
        LibStub.libs["JustAC-SpellDB"] = { StartsAutoAttack = function(id) return starts[id] == true end }
        LibStub.libs["JustAC-FormCache"] = { GetFormIDBySpellID = function() return form end }
        LibStub.libs["JustAC-BlizzardAPI"].IsSpellReady = function(id) return ready[id] ~= false end
    """)
    lua.execute((ROOT / "SpellQueueBars.lua").read_text(encoding="utf-8"))
    face = lua.eval("""function(change) now = now + 1; load(change)()
        local id, key = LibStub.libs["JustAC-SpellQueue"].GetShiftFace(444)
        return tostring(id) .. " " .. tostring(key) end""")
    assert face("") == "111 5", "the first ability of the form's list that is on such a key"
    assert face("BINDS.ACTIONBUTTON8 = '8'; LibStub.libs['JustAC-ActionBarScanner'].ClearAllCaches()") == "222 8", \
        "both are: the better one"
    assert face("ready[222] = false") == "111 5", "on cooldown: the next"
    lua.execute("LibStub.libs['JustAC-SpellQueue']._HoldAutomaticBurst = function(id) return id == 222 end")
    assert face("ready = {}") == "111 5", "a cooldown saved for a harder fight: the next"
    lua.execute("LibStub.libs['JustAC-SpellQueue'].IsPinnedAlwaysShow = function(id) return id == 222 end")
    assert face("") == "222 8", "pinned with Always Show: the queue does not hold it, nor does the face"
    lua.execute("LibStub.libs['JustAC-SpellQueue']._HoldAutomaticBurst = nil")
    # A finisher without the combo points it needs is not what that key casts next.
    assert "SpellQueue._MissingMinimumResource = MissingMinimumResource" in (ROOT / "SpellQueue.lua").read_text(encoding="utf-8"), \
        "the check stubbed below is one SpellQueue.lua shares"
    lua.execute("""
        ready, comboPoints, pointsNeeded = {}, 0, {}
        LibStub.libs["JustAC-BlizzardAPI"].GetClassResourcePoints = function() return comboPoints or nil, 5, "combo_points" end
        LibStub.libs["JustAC-SpellQueue"]._MissingMinimumResource = function(id, count, resource)
            return resource == "combo_points" and count ~= nil and count < (pointsNeeded[id] or 0)
        end
    """)
    assert face("pointsNeeded = { [222] = 1 }") == "111 5", "no points: the next"
    assert face("pointsNeeded = { [222] = 1, [111] = 1 }") == "nil nil", "nothing else there: the form's own face"
    assert face("comboPoints = 1; pointsNeeded = { [222] = 1 }") == "222 8", "enough points: the finisher"
    assert face("comboPoints = false") == "222 8", "points unknown: as before"
    lua.execute("LibStub.libs['JustAC-BlizzardAPI'].GetClassResourcePoints = nil; ready = { [222] = false }")
    # Attack before the shift: the key that ends in an ability starting auto attack, one needing no
    # modifier first.
    attack = lua.eval("""function(change) now = now + 1; load(change)()
        local id, key = LibStub.libs["JustAC-SpellQueue"].GetShiftAttackKey(444)
        return tostring(id) .. " " .. tostring(key) end""")
    assert attack("") == "nil nil", "nothing there starts auto attack"
    assert attack("starts = { [111] = true }") == "111 5", "the one that does"
    assert attack("starts = { [111] = true, [222] = true }") == "222 8", "both: list order"
    assert attack("modded = { [8] = 'any' }") == "111 5", "the better one needs a modifier: the plain key"
    assert attack("starts = { [222] = true }") == "222 +8", "only that one: the modified key"
    lua.execute("modded, starts = false, {}")
    assert face("listed = { rank = 2 }") == "nil nil", "not a form the list keeps: its own face"
    assert face("listed = { form = true }; form = nil") == "nil nil", "the form's number is unknown: its own face"
    assert face("form = 1; LibStub.libs['JustAC-SpellQueue']._rotationIsCustom = true") == "nil nil", \
        "a custom list shows what it names"
    # A stance press standing in for a gap closer wears it, on a custom list too.
    assert face("LibStub.libs['JustAC-SpellQueue']._closerShift = { form = 444, id = 222, key = 'F1' }") == "222 F1", \
        "the closer and its key"
    # A key the player set by hand beats the macro's: for what a click is about, then for the face.
    lua.execute("""
        ownKeys = {}
        LibStub.libs["JustAC-ActionBarScanner"].GetOwnHotkey = function(id) return ownKeys[id] end
    """)
    assert face("ownKeys = { [222] = 'Q' }") == "222 Q", "the closer's own key"
    assert face("ownKeys = { [444] = 'E' }") == "222 F1", "the stance's key is not what that icon is about"
    assert face("LibStub.libs['JustAC-SpellQueue']._closerShift = { form = 445, id = 222, key = 'F1' }") == "nil nil", \
        "another stance's"
    assert face("LibStub.libs['JustAC-SpellQueue']._rotationIsCustom = false; ready = {}; ownKeys = { [444] = 'E', [222] = 'Q' }") == "222 E", \
        "a listed form: the key set on that icon"
    assert face("ownKeys = { [222] = 'Q' }") == "222 Q", "then the shown ability's"

    # A form press that has landed keeps the queue until the game reports the new form.
    lua.execute("""
        formID, isForever = 0, true
        GetShapeshiftFormID = function() return formID end
        local B = LibStub.libs["JustAC-BlizzardAPI"]
        B.IsForever = function() return isForever end
        B.IsSecretValue = function() return false end
        LibStub.libs["JustAC-FormCache"].GetFormIDBySpellID = function(id) if id == 5487 then return 1 end end
        local SQ = LibStub.libs["JustAC-SpellQueue"]
        function settling(at, pressed)
            if pressed then now = at; SQ.NoteFormPress(pressed) end
            return SQ._FormSettling(at)
        end
        SQ._NoteBuildForm()
    """)
    settling = lua.eval("settling")
    assert settling(200, 5176) is False, "not a form press"
    assert settling(300, 5487) is True and settling(300.2, None) is True, "landed, the form still the old one"
    lua.execute("formID = 5")
    assert settling(300.21, None) is False and settling(300.22, None) is False, "reported: build again"
    lua.execute("LibStub.libs['JustAC-SpellQueue']._NoteBuildForm()")
    assert settling(400, 5487) is True and settling(400.31, None) is False, "a form that never moves: briefly, no longer"
    lua.execute("LibStub.libs['JustAC-SpellQueue']._NoteBuildForm(); formID = 0")
    assert settling(500, 5487) is False, "already reported at the press: no hold"
    lua.execute("isForever = false; LibStub.libs['JustAC-SpellQueue']._NoteBuildForm()")
    assert settling(600, 5487) is False, "Retail is unchanged"
    print("Shift macro key and face passed")


def check_presence():
    lua, scanner = bars.scanner_runtime(MACRO_SETUP + """
        BAR = { [3] = 444, [14] = 333 }
        BINDS = { ACTIONBUTTON3 = '3', ACTIONBUTTON5 = '5', ACTIONBUTTON6 = '6' }
        MACRO[5] = { Alpha = true }                 -- on key 5, behind another stance
        MACRO[6] = { Beta = { mod = 'shift' } }     -- on key 6 with shift, behind another stance
        MACRO[8] = { Delta = true }                 -- a macro button with no key
    """)
    run = lua.execute

    def presence(spell):
        kind, label = scanner.GetSpellPresence(spell)[:2]
        return kind, label

    assert presence(444) == ("key", "3"), "a spell a key casts now"
    assert presence(111) == ("otherForm", "5"), "a bound macro holds it behind another form: that key"
    assert presence(222) == ("otherForm", "S6"), "the macro's modifier rides along"
    assert presence(333) == ("unbound", None), "on a button with no key: not absent"
    assert scanner.GetSpellPresence(333)[2] == 14, "and the slot it sits on is reported"
    run("SPELLS[555] = 'Epsilon'; SPELLS[666] = 'Zeta'; MACRO[9] = { Zeta = true }")
    assert presence(555) == ("absent", None), "on no bar and in no macro"
    # The game also reports slots past the bar pages that no button shows (Fireball at slot 200,
    # Forever 2026-11-29): a spell only there is on no bar the player can reach.
    run("SPELLS[888] = 'Theta'; BAR[200] = 888")
    assert presence(888) == ("absent", None), "a slot past the bar pages is not a bar"
    run("BAR[170] = 888")
    scanner.InvalidateHotkeyCache()
    assert presence(888) == ("unbound", None) and scanner.GetSpellPresence(888)[2] == 170, \
        "a real bar page that is not showing still is"
    # A macro on a bar page that is not showing (another stance's bar): on a bar, not absent.
    run("SPELLS[777] = 'Eta'; MACRO[85] = { Eta = true }")
    assert presence(777) == ("unbound", None), "a macro on a hidden page still counts as on a bar"
    assert scanner.GetSpellPresence(777)[2] == 85, "with that page's slot"
    assert scanner.GetSpellPresence(555)[2] is None and scanner.GetSpellPresence(111)[2] is None, \
        "absent or keyed in another form: no slot to name"
    assert presence(666) == ("unbound", None), "only in a macro on a button with no key"

    # Kept until the caches are wiped: asking again walks no macro.
    before = lua.eval("holds")
    for _ in range(5):
        assert presence(555) == ("absent", None)
    assert lua.eval("holds") == before, "the answer is remembered"
    # The player drops the spell on a keyed button: the bar event's wipe forgets "absent".
    run("BAR[3] = 555")
    scanner.InvalidateHotkeyCache()
    assert presence(555) == ("key", "3"), "placed on a bar, it has its key"
    assert presence(0) == ("key", None) and presence(None) == ("key", None), "no spell: nothing to mark"
    print("presence: key, other form (with its key), unbound and absent told apart, remembered until a wipe")


def check_parser_any_form():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(macros.PRELUDE)
    lua.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    parser = lua.eval('LibStub.libs["JustAC-MacroParser"]')
    g = lua.globals()

    def read(body, spell, any_form=None):
        parser.InvalidateMacroCache()
        ok, modifiers = parser.ParseMacroForSpell(body, 100, spell, any_form)
        return dict(modifiers.items()) if ok else None

    swap = "#showtooltip\n/startattack\n/use [form:1]Overpower;[form:2]Revenge\n/use [form:1]Defensive Stance"
    g.form = 1
    assert read(swap, "Revenge") is None, "in Battle Stance the key does not cast Revenge"
    assert read(swap, "Revenge", True) == {}, "but the macro holds it for another stance"
    assert read(swap, "Overpower") == {} and read(swap, "Overpower", True) == {}
    assert read(swap, "Cleave", True) is None, "a spell the macro does not name stays unfound"
    g.form = 2
    assert read("/use [mod,form:1]Bloodrage", "Bloodrage") is None
    assert read("/use [mod,form:1]Bloodrage", "Bloodrage", True) == {"mod": "any"}, "the modifier is kept"
    assert read("/use [noform:2]Charge", "Charge") is None and read("/use [noform:2]Charge", "Charge", True) == {}
    assert read("/use [nostance]Charge", "Charge", True) == {}, "a bare [nostance] too"
    # Only form and stance are waived: a spec condition still decides.
    assert read("/use [spec:2,form:1]Rend", "Rend", True) is None, "another spec's branch is not this key's"

    # The client's own command names: its aliases and, translated, its local words.
    aliased = LuaRuntime(unpack_returned_tuples=True)
    aliased.execute(macros.PRELUDE)
    aliased.execute('SLASH_CAST1, SLASH_CAST2, SLASH_CAST3 = "/cast", "/spell", "/ZAUBER"; '
                    'SLASH_USE1 = "/use"; SLASH_CASTSEQUENCE1, SLASH_CASTSEQUENCE2 = "/castsequence", "/zauberfolge"')
    aliased.execute((ROOT / "MacroParser.lua").read_text(encoding="utf-8"))
    other = aliased.eval('LibStub.libs["JustAC-MacroParser"]')
    for body, why in (("/spell Rend", "the /spell alias"), ("/zauber Rend", "a translated command, any case"),
                      ("/zauberfolge reset=3 Maul, Rend", "a translated list command")):
        other.InvalidateMacroCache()
        assert other.ParseMacroForSpell(body, 100, "Rend")[0] is True, why
    other.InvalidateMacroCache()
    assert other.ParseMacroForSpell("/dance Rend", 100, "Rend")[0] is False, "a command that casts nothing"
    assert read("/spell Rend", "Rend") is None, "without the client's strings only the built-in names count"

    # By slot, as the scanner asks: the PRELUDE's slot holds the macro named M with `body`.
    g.form = 1
    g.body = swap
    parser.InvalidateMacroCache()
    found, mods = parser.MacroHoldsSpell(1, 100, "Revenge")
    assert found is True and dict(mods.items()) == {}
    found, mods = parser.MacroHoldsSpell(1, 101, "Cleave")   # its own id: names are kept per id
    assert found is False and mods is None
    assert parser.MacroHoldsSpell(None, 100, "Revenge")[0] is False, "no slot: nothing held"
    # Kept per slot and spell: the macro is not read again until the slot or the macros change.
    g.body = "/cast Rend"
    assert parser.MacroHoldsSpell(1, 100, "Revenge")[0] is True, "the kept answer, not a new read"
    assert parser.MacroHoldsSpell(1, 101, "Cleave")[0] is False, "a kept miss too"
    parser.InvalidateMacroSlot(1)
    assert parser.MacroHoldsSpell(1, 100, "Revenge")[0] is False, "a slot change drops it"
    print("parser: form and stance conditions waived on request, nothing else")


def check_pickup():
    source = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = source.index("function UIFrameFactory.EnableSpellPickup(button, addon)")
    end = source.index("\nend\n", start) + len("\nend\n")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lock = source.index("local function IsPanelLocked(profile)")
    lua.execute("""
        UIFrameFactory, picked, refuse = {}, {}, false
        mode, inCombat = "unlocked", false
        function InCombatLockdown() return inCombat end
        addon = { GetProfile = function() return { panelInteraction = mode } end }
        C_Spell = { PickupSpell = function(id)
            if refuse then error('blocked') end
            picked[#picked + 1] = id
        end }
        button = { scripts = {} }
        function button:RegisterForDrag(which) self.drag = which end
        function button:SetScript(name, fn) self.scripts[name] = fn end
    """ + source[lock:source.index("\nend\n", lock) + len("\nend\n")] + source[start:end]
        + "UIFrameFactory.EnableSpellPickup(button, addon)")
    g = lua.globals()
    assert g.button.canPickupSpell is True, "the renderer marks only icons that offer the drag"
    drag = lua.eval("function() button.scripts.OnDragStart(button) end")
    assert g.button.drag == "LeftButton"
    for presence, spell, is_item, expected, why in (
        ("absent", 8198, None, 1, "a spell on no bar is picked up"),
        ("otherForm", 6572, None, 1, "a spell on a key in another stance is not"),
        ("unbound", 5242, None, 1, "nor one on a bar with no key"),
        ("key", 772, None, 1, "nor one with a key"),
        (None, 772, None, 1, "nor an icon never classified"),
        ("absent", None, None, 1, "nor an empty icon"),
        ("absent", 6603, True, 1, "nor an item icon"),
    ):
        g.button.spellPresence, g.button.spellID, g.button.isItem = presence, spell, is_item
        drag()
        assert len(g.picked) == expected, why
    assert g.picked[1] == 8198
    # A spell whose reminder is off is still missing from the bars: it can still be dragged.
    g.button.spellPresence, g.button.spellID, g.button.isItem = "ignored", 8198, None
    drag()
    assert len(g.picked) == 2 and g.picked[2] == 8198
    lua.execute("picked = { picked[1] }")
    # A locked or click-through panel takes no drag (Alt-drag moves a click-through panel).
    g.button.spellPresence, g.button.spellID, g.button.isItem = "absent", 8198, None
    for mode in ("locked", "clickthrough"):
        g.mode = mode
        drag()
        assert len(g.picked) == 1, mode + ": nothing is picked up"
    g.mode = "unlocked"
    # Never in combat: action bars are changed out of combat only.
    g.inCombat = True
    drag()
    assert len(g.picked) == 1, "in combat: nothing is picked up"
    g.inCombat = False
    # The game refusing the pickup is not an error on our side.
    g.button.spellPresence, g.button.spellID, g.button.isItem = "absent", 8198, None
    g.refuse = True
    drag()
    assert len(g.picked) == 1, "a refused pickup changes nothing"
    lua.execute("C_Spell = {}")
    drag()   # a client without the call: nothing happens
    print("pickup: only a spell on no bar leaves its icon, out of combat on an unlocked panel; a refusal is swallowed")


def check_badge():
    renderer = (ROOT / "UI" / "UIRenderer.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = renderer.index("local function SetIconHotkey(")
    setter = renderer[start:renderer.index("\nend\n", start)]
    assert "UIRenderer.UpdatePresenceBadge(icon, showHotkeys)" in setter, \
        "the one hotkey writer keeps the badge in step"
    start = renderer.index("local PRESENCE_ABSENT_MARK = ")
    end = renderer.index("\nend\n", start) + len("\nend\n")
    # The one centre-tag style, from the factory: the wait tag, the click hint and these words share it.
    factory = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    tag = factory.index("local CENTER_TAG_MIN_FONT, CENTER_TAG_FONT_SCALE = ")
    factory_tag = factory[tag:factory.index("\nend\n", tag) + len("\nend\n")]
    shade = factory.index("local TAG_SHADE_ALPHA = ")
    factory_tag += factory[shade:factory.index("\nend\n", factory.index("function UIFrameFactory.CreateTagShade(")) + len("\nend\n")]
    base = factory.index("local function CreateBaseIcon(")
    assert "UIFrameFactory.StyleCenterTag(centerText, size)" in factory[base:factory.index("\nend\n", base)], \
        "the wait tag is styled by it"
    overlay = (ROOT / "UI" / "UIPrecombatOverlay.lua").read_text(encoding="utf-8")
    assert "Factory.StyleCenterTag(layer.clickHint, icon.cachedIconSize)" in overlay, "and so is the click hint"
    assert "Factory.AnchorTagShade(layer.tagShade, icon)" in overlay, "the wait shade takes the same geometry"
    assert 'layer.clickHint:SetPoint("CENTER", icon, "CENTER", 0.5, -0.5)' in overlay, "and the click tag the wait tag's spot"
    assert 'centerText:SetPoint("CENTER", button, "CENTER", 0.5, -0.5)' in factory
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        UIRenderer, AUTO_ATTACK_SPELL, STANDARD_TEXT_FONT = {}, 6603, "font"
        L = { ["Drag Tag"] = "Drag" }
        inCombat = false
        function InCombatLockdown() return inCombat end
        presence, asked, secret, ignored, profile = {}, 0, {}, {}, { name = "profile" }
        BlizzardAPI = { IsSecretValue = function(v) return secret[v] == true end,
                        GetProfile = function() return profile end }
        SpellQueue = { IsMissingBarIgnored = function(id, p) assert(p == profile); return ignored[id] == true end }
        ActionBarScanner = { GetSpellPresence = function(id)
            asked = asked + 1
            local p = presence[id] or { "key" }
            return p[1], p[2]
        end }
        local function FontString()
            local fs = { text = "", sets = 0, points = {} }
            function fs:SetText(t) self.text = t; self.sets = self.sets + 1 end
            function fs:SetTextColor(r, g, b) self.color = r .. "," .. g .. "," .. b end
            function fs:SetFont(font, size) self.font = font .. "/" .. size end
            function fs:SetWidth(w) self.width = w end
            function fs:SetPoint(point) self.points[#self.points + 1] = point end
            function fs:ClearAllPoints() self.points = {} end
            function fs:SetJustifyH(how) self.justify = how end
            function fs:SetJustifyV(how) self.justifyV = how end
            function fs:GetFont() error("a label is never read back: its getters can answer with secrets") end
            return fs
        end
        function NewIcon(fields)
            local icon = { hotkeyText = FontString(), centerText = FontString(), made = 0,
                           canPickupSpell = true, cachedHotkey = "", cachedIconSize = 40 }
            icon.hotkeyFrame = { CreateFontString = function() icon.made = icon.made + 1; return FontString() end,
                CreateTexture = function() error("the shade is not the text frame's: it would cover the border") end }
            function icon:CreateTexture(_, layer, _, sublevel)
                local t = { shown = true, layer = layer .. "/" .. tostring(sublevel), points = {} }
                function t:SetColorTexture(r, g, b, a) self.colour = r .. "," .. g .. "," .. b .. "," .. a end
                function t:ClearAllPoints() self.points = {} end
                function t:SetPoint(point, to, _, x, y) self.points[#self.points + 1] = point .. ":" .. x .. ":" .. y; self.over = to end
                function t:Hide() self.shown = false end
                function t:SetShown(on) self.shown = on and true or false end
                return t
            end
            for k, v in pairs(fields or {}) do icon[k] = v end
            return icon
        end
        presence[30] = { "absent" }; presence[20] = { "otherForm", "S3" }; presence[50] = { "unbound" }
        UIFrameFactory = {}
        local math_max, math_floor = math.max, math.floor
    """ + factory_tag + renderer[start:end])
    g = lua.globals()
    update = lua.eval("function(icon, show) UIRenderer.UpdatePresenceBadge(icon, show) end")
    new = g.NewIcon

    icon = new(lua.table_from({"x"}))
    icon.spellID = 30
    update(icon, True)
    badge = icon.presenceBadge
    assert icon.spellPresence == "absent" and badge.text == "drag", "lower case, like the wait tag"
    shade = icon.presenceShade
    assert shade.shown is True and shade.colour == "0,0,0,0.55" and shade.over is not None, \
        "the word stands on a shade over the icon"
    assert shade.layer == "ARTWORK/1", "over the icon art, under the border frame and the text"
    assert list(shade.points.values()) == ["TOPLEFT:4:-4", "BOTTOMRIGHT:-4:4"], \
        "inset like the cooldown swipe, so its square corners stay inside the rounded border"
    assert badge.font == "font/10" and badge.color == "1,0.9,0.2", \
        "the wait tag's font, size (a 40px icon: 10) and colour"
    assert list(badge.points.values()) == ["CENTER"] and badge.justify == "CENTER" and badge.width == 40, \
        "over the centre of the icon, wrapped to its width"
    sets = icon.presenceBadge.sets
    update(icon, True)
    assert icon.presenceBadge.sets == sets and icon.made == 1, "unchanged: not redrawn, one FontString"
    # The slot is reused for a spell behind another stance, then one with a key.
    icon.spellID = 20
    update(icon, True)
    assert icon.spellPresence == "otherForm" and badge.text == "S3" and badge.color == "0.7,0.7,0.7"
    assert shade.shown is False, "a key in the corner has no shade"
    assert list(badge.points.values()) == ["TOPLEFT"] and badge.justify == "LEFT", "a key sits in the corner"
    assert badge.font == "font/16" and badge.width == 0, "at the hotkey label's size (a 40px icon: 16)"
    icon.spellID = 50
    update(icon, True)
    assert icon.spellPresence == "unbound" and icon.presenceBadge.text == "", "no key, on a bar: no mark"
    icon.spellID, icon.cachedHotkey = 30, "5"
    update(icon, True)
    assert icon.spellPresence == "key" and icon.presenceBadge.text == "", "a key found: the mark goes"

    for fields, why in (
        ({"canPickupSpell": False}, "an icon that takes no mouse (the nameplate overlay)"),
        ({"isPrecombatBuff": True}, "a pre-combat buff icon, whose centre already says click"),
        ({"isItem": True}, "an item"),
        ({"isWaitingSpell": True}, "the WAIT entry"),
        ({"isWaiting": True}, "a held-back defensive, whose centre already says wait"),
        ({"isWaitFor": True}, "a wait that stands for a running attack"),
        ({"spellID": 6603}, "Attack"),
    ):
        other = new()
        other.spellID = 30
        for key, value in fields.items():
            other[key] = value
        update(other, True)
        assert other.spellPresence == "key" and other.presenceBadge is None, why
    # In combat no drag is offered, so the words are not shown; they return afterwards.
    icon.spellID, icon.cachedHotkey = 30, ""
    update(icon, True)
    assert badge.text == "drag"
    lua.execute("inCombat = true")
    update(icon, True)
    assert icon.spellPresence == "absent" and badge.text == "", "in combat: still missing, no promise of a drag"
    assert shade.shown is False, "and no shade without the word"
    icon.spellID = 20
    update(icon, True)
    assert badge.text == "S3", "another stance's key is shown in combat as out of it"
    lua.execute("inCombat = false")
    icon.spellID = 30
    update(icon, True)
    assert badge.text == "drag"
    # A reminder the player turned off: no words, but the icon still knows the spell is missing.
    lua.execute("ignored[30] = true")
    quiet = new()
    quiet.spellID = 30
    update(quiet, True)
    assert quiet.spellPresence == "ignored" and quiet.presenceBadge is None
    icon.spellID, icon.cachedHotkey = 30, ""
    update(icon, True)
    assert icon.spellPresence == "ignored" and badge.text == "", "turned off on a marked icon: the words go"
    assert shade.shown is False
    lua.execute("ignored[30] = nil")
    update(icon, True)
    assert icon.spellPresence == "absent" and badge.text == "drag", "and come back with the reminder"
    assert shade.shown is True
    hidden = new()
    hidden.spellID = 30
    update(hidden, False)
    assert hidden.spellPresence == "key" and hidden.presenceBadge is None, "hotkey labels hidden: no mark"
    # An attack from behind waiting for the player to get there: "flank", in combat too, with or
    # without hotkey labels. "drag" and another form's key come first.
    flank = new()
    flank.spellID, flank.cachedHotkey, flank.isFlank = 40, "5", True
    lua.execute("inCombat = true")
    for labels in (True, False):
        update(flank, labels)
        assert flank.presenceBadge.text == "flank" and flank.presenceShade.shown is True
        assert list(flank.presenceBadge.points.values()) == ["CENTER"]
    flank.isFlank = False
    update(flank, True)
    assert flank.presenceBadge.text == "" and flank.presenceShade.shown is False
    lua.execute("inCombat = false")
    flank.spellID, flank.cachedHotkey, flank.isFlank = 20, "", True
    update(flank, True)
    assert flank.presenceBadge.text == "S3" and flank.presenceShade.shown is False
    # The render pass sets and clears the mark itself, so an icon reused for another spell loses it.
    begin = renderer.index("        local flank = SpellQueue ~= nil")
    block = renderer[begin:renderer.index("        -- Direct bar slot, resolved once per icon render", begin)]
    lua.execute("tagged = 40; SpellQueue.NeedsFlank = function(id) return id == tagged end\n"
                "function RenderFlank(icon, spellID) local ctx = { showHotkeys = true }\n" + block + "\nend")
    slot = new()
    slot.cachedHotkey = "5"
    for spell, word in ((40, "flank"), (41, ""), (40, "flank")):
        slot.spellID = spell
        g.RenderFlank(slot, spell)
        assert slot.presenceBadge.text == word, spell
    lua.execute("tagged = nil")
    g.RenderFlank(slot, 40)
    assert slot.presenceBadge.text == "", "the attack landed: the word goes"
    clear = renderer[renderer.index("local function ClearIconState("):]
    clear = clear[:clear.index("\nend")]
    assert clear.index("icon.isFlank") < clear.index("UpdatePresenceBadge(icon, false)")
    # A secret id is never compared or looked up.
    lua.execute("secret[77] = true; presence[77] = { 'absent' }")
    before = lua.eval("asked")
    secret_icon = new()
    secret_icon.spellID = 77
    update(secret_icon, True)
    assert secret_icon.spellPresence == "key" and lua.eval("asked") == before
    start = renderer.index("function UIRenderer.UpdatePresenceBadge(")
    body = renderer[start:renderer.index("\nend\n", start)]
    assert body.index("IsSecretValue(icon.spellID)") < body.index("icon.spellID ~= AUTO_ATTACK_SPELL"), \
        "secrecy is checked before the id is compared"
    for creator, why in (
        ("function UIFrameFactory.CreateSingleSpellIcon(", "queue icons"),
        ("local function CreateSingleDefensiveButton(", "defensive icons"),
        ("local function WireStandaloneButton(", "the interrupt and Threat buttons"),
    ):
        start = factory.index(creator)
        body = factory[start:factory.index("\nend\n", start)]
        assert "UIFrameFactory.EnableSpellPickup(button, addon)" in body, why + " can be dragged from"
    for creator in ("local function CreateInterruptIcon(", "local function CreateThreatIcon("):
        start = factory.index(creator)
        assert "WireStandaloneButton(addon, button)" in factory[start:factory.index("\nend\n", start)], creator
    # Where an out-of-combat click layer covers an icon, the layer hands the drag to the icon.
    layer = overlay.index('b:RegisterForDrag("LeftButton")')
    hand_down = overlay[layer:overlay.index("end)", layer)]
    assert 'self.icon:GetScript("OnDragStart")' in hand_down and "f(self.icon)" in hand_down, \
        "the click layer forwards a drag to its icon"

    # The right-click menu, the same on every icon: stop or resume the reminder for a missing spell.
    start = factory.index("local function ToggleBarReminder(")
    end = factory.index("\nend\n", factory.index("function UIFrameFactory.OpenPanelMenu(")) + len("\nend\n")
    menu = LuaRuntime(unpack_returned_tuples=True)
    menu.execute("""
        calls, hidden, entries = {}, {}, nil
        UIFrameFactory, UIParent = {}, {}
        L = setmetatable({}, { __index = function(_, k) return k end })
        function ClickedSpell(id) return id end
        function OpenOptions() end
        C_Item = { GetItemNameByID = function() return "Item" end }
        C_Spell = { GetSpellName = function() return "Spell" end }
        local SQ = { SetMissingBarIgnored = function(id, _, on) calls[#calls + 1] = id .. ":" .. tostring(on) end }
        guide = false
        local Guide = { HasGuide = function() return guide end, Toggle = function() calls[#calls + 1] = "guide" end }
        function LibStub(name) return name == "JustAC-UIRotationGuide" and Guide or SQ end
        MenuUtil = { CreateContextMenu = function(_, build)
            entries = {}
            build(nil, { CreateTitle = function() end, CreateDivider = function() end,
                         CreateButton = function(_, text, run) entries[text] = run end })
        end }
        addon = { GetProfile = function() return { panelInteraction = "unlocked" } end, ForceUpdate = function() end,
                  ToggleSpellBlacklist = function(_, id) hidden[#hidden + 1] = id end }
        function Open(presence, id, item, canHide)
            UIFrameFactory.OpenPanelMenu(addon, nil,
                { spellPresence = presence, spellID = id, isItem = item, itemID = item and id }, { canHide = canHide })
            local out = {}
            for text in pairs(entries) do out[#out + 1] = text end
            table.sort(out)
            return table.concat(out, "|")
        end
    """ + factory[start:end])
    g = menu.globals()
    assert g.Open("absent", 8198, None, True) == "Menu Key Label|Menu Lock|Menu Never Suggest|Menu Reminder Off|Options"
    menu.execute('entries["Menu Reminder Off"](); entries["Menu Never Suggest"]()')
    assert g.Open("ignored", 8198, None, False) == "Menu Key Label|Menu Lock|Menu Reminder On|Options"
    menu.execute('entries["Menu Reminder On"]()')
    assert list(g.calls.values()) == ["8198:true", "8198:false"] and list(g.hidden.values()) == [8198]
    # The rotation guide is offered only to a class that has one.
    menu.execute("guide = true")
    assert g.Open("key", 8198, None, False) == "Menu Key Label|Menu Lock|Options|Rotation Guide"
    menu.execute('entries["Rotation Guide"](); guide = false')
    assert list(g.calls.values())[-1] == "guide"
    for presence in ("key", "otherForm", "unbound"):
        assert "Reminder" not in g.Open(presence, 8198, None, False), presence
    assert g.Open("absent", 8198, True, True) == "Menu Key Label|Menu Lock|Options", "an item has no spell entries"
    assert g.Open(None, None, None, True) == "Menu Lock|Options", "an empty icon: the panel's own entries"
    for handler in ("local function CreateSingleDefensiveButton(", "local function WireStandaloneButton(",
                    "function UIFrameFactory.CreateSingleSpellIcon("):
        start = factory.index(handler)
        assert "OpenIconMenu(addon, self, " in factory[start:factory.index("\nend\n", start)], handler
    print("tags: grey key or drag on every icon that takes the mouse, one style and shade, cleared on reuse or when ignored, never in combat or for a secret id")


def check_missing_bar_stage():
    """Out of combat the first shown spell on no bar leads; in combat the order is untouched."""
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        local libs = {}
        LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
            { __call = function(_, n) return libs[n] end })
        SQ = LibStub:NewLibrary("JustAC-SpellQueue")
        SQ._lastCtx = {}
        presence, asked, gamePick, secret, showKeys = {}, 0, false, {}, true
        local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
        B.HasGamePick = function() return gamePick end
        B.IsSecretValue = function(v) return secret[v] == true end
        LibStub:NewLibrary("JustAC-ActionBarScanner").GetSpellPresence = function(id)
            asked = asked + 1
            return presence[id] or "key"
        end
        function Run(queue, inCombat, leadMode)
            local b = { inCombat = inCombat, leadMode = leadMode,
                        profile = { textOverlays = { hotkey = { show = showKeys } } } }
            SQ._StageMissingBar(b, queue)
            return table.concat(queue, ","), SQ._lastCtx.missingBar
        end
    """ + (ROOT / "SpellQueueBars.lua").read_text(encoding="utf-8"))
    run = lua.globals().Run
    table = lua.table_from
    lua.execute("presence[30] = 'absent'; presence[40] = 'absent'; presence[20] = 'otherForm'; presence[50] = 'unbound'")
    assert run(table([10, 20, 30, 40]), False, None) == ("30,10,20,40", 30), "the first absent spell leads"
    assert run(table([30, 10]), False, None) == ("30,10", 30), "already first: left there, still noted"
    assert run(table([10, 20, 50]), False, None) == ("10,20,50", None), \
        "another stance's key or an unbound button is not missing from the bars"
    before = lua.eval("asked")
    assert run(table([10, 20, 30]), True, None) == ("10,20,30", None), "in combat the order is the rotation's"
    assert lua.eval("asked") == before, "and nothing is looked up"
    lua.execute("presence[6603] = 'absent'; presence[-999999999] = 'absent'")
    assert run(table([6603, -999999999, 10]), False, None) == ("6603,-999999999,10", None), \
        "Attack and the WAIT entry are never asked to be placed"
    assert run(table([]), False, None) == ("", None)
    # Hotkey labels hidden: the icon could not say why the spell leads, so nothing moves.
    lua.execute("showKeys = false")
    assert run(table([10, 20, 30]), False, None) == ("10,20,30", None)
    lua.execute("showKeys = true")
    # Retail: the game's pick keeps slot 1, so the missing spell takes slot 2.
    lua.execute("gamePick = true")
    assert run(table([10, 20, 30]), False, None) == ("10,30,20", 30)
    assert run(table([30, 10, 20]), False, None) == ("30,10,20", None), "the pick itself is not judged"
    assert run(table([10, 20, 30]), False, "mylist") == ("30,10,20", 30), "leading from My List: slot 1 again"
    # A secret id is skipped before it is compared with anything.
    lua.execute("gamePick = false; secret[77] = true; presence[77] = 'absent'")
    assert run(table([77, 10, 30]), False, None) == ("30,77,10", 30)
    # Reminders the player turned off: by spell name, so every rank shares the answer.
    lua.execute("""
        NAMES = { [30] = "Thunder Clap", [31] = "Thunder Clap", [40] = "Revenge" }
        C_Spell = { GetSpellName = function(id) return NAMES[id] end }
        prof = {}
        function RunWith(queue)
            local b = { inCombat = false, profile = prof }
            SQ._StageMissingBar(b, queue)
            return table.concat(queue, ","), SQ._lastCtx.missingBar
        end
    """)
    sq = lua.globals().SQ
    prof = lua.globals().prof
    run_with = lua.globals().RunWith
    assert sq.IsMissingBarIgnored(30, prof) is False and sq.CountMissingBarIgnored(prof) == 0
    sq.SetMissingBarIgnored(30, prof, False)
    assert prof.missingBarIgnored is None, "turning on what was never off stores nothing"
    sq.SetMissingBarIgnored(30, prof, True)
    assert sq.IsMissingBarIgnored(30, prof) is True and sq.IsMissingBarIgnored(31, prof) is True, "every rank"
    assert sq.IsMissingBarIgnored(40, prof) is False and sq.CountMissingBarIgnored(prof) == 1
    assert run_with(table([10, 30, 40])) == ("40,10,30", 40), "an ignored spell does not lead; the next one does"
    sq.SetMissingBarIgnored(40, prof, True)
    assert run_with(table([10, 30, 40])) == ("10,30,40", None), "all ignored: the queue is left alone"
    sq.SetMissingBarIgnored(30, prof, False)
    assert sq.IsMissingBarIgnored(30, prof) is False and sq.CountMissingBarIgnored(prof) == 1
    sq.ClearMissingBarIgnored(prof)
    assert prof.missingBarIgnored is None and sq.CountMissingBarIgnored(prof) == 0
    assert run_with(table([10, 30, 40])) == ("30,10,40", 30), "cleared: the reminders are back"
    assert sq.IsMissingBarIgnored(30, None) is False and sq.CountMissingBarIgnored(None) == 0, "no profile: nothing ignored"
    lua.execute("C_Spell = nil")
    sq.SetMissingBarIgnored(30, prof, True)
    assert sq.IsMissingBarIgnored(30, prof) is True and sq.IsMissingBarIgnored(31, prof) is False, \
        "with no readable name the id itself is the key"
    toc = (ROOT / "JustAC.toc").read_text(encoding="utf-8")
    assert toc.index("SpellQueue.lua") < toc.index("SpellQueueBars.lua"), "loaded after the library it extends"
    # After the finalize stage, on the finished list: that stage keeps only the first pet summon
    # and the first of a family of buff alternatives, so a bound one is never traded for an
    # unbound one that was moved ahead of it.
    build = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    assert build.index("SpellQueue._StageFinalize(b)       -- H") \
        < build.index("SpellQueue._StageMissingBar(b, lastSpellIDs)"), "the stage works on the finished queue"
    print("missing from bars: leads out of combat only, on the finished queue, never Attack, WAIT, a secret id "
          "or a spell whose reminder is off")


def main():
    check_parser_any_form()
    check_missing_bar_stage()
    check_presence()
    check_shift_macro_key()
    check_pickup()
    check_badge()


if __name__ == "__main__":
    main()
