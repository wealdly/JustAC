# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The WoW Forever rotation guide (UI/UIRotationGuide.lua, Data/Forever/Guide.lua).

- the generated pages are current (the generator checks their order against the queue's lists)
- Retail gets no data and no guide
- the lines follow the character: known spells are the rotation, trainable ones and the next ones
  are listed below, talents apart, each once
- the window opens, switches tab and tree, redraws and closes against stubbed frames

Run: python tools/test_rotation_guide.py
"""
import subprocess
import sys
import tempfile
from pathlib import Path

from lupa.lua51 import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = """
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
forever = %s
LibStub:NewLibrary("JustAC-SpellDB").IsForever = function() return forever end
strings = {}
LibStub:NewLibrary("AceLocale-3.0").NewLocale = function() return strings end
LibStub("AceLocale-3.0").GetLocale = function()
    return setmetatable({}, { __index = function(_, k)
        return strings[k] or error("no string for " .. tostring(k)) end })
end
known, level, class, ranks = {}, 1, "SHAMAN", {}
C_SpellBook = { IsSpellKnown = function(id) return known[id] == true end }
function UnitLevel() return level end
function UnitClass() return "", class end
C_ClassTalents = { GetActiveConfigID = function() return 1 end }
C_Traits = { GetNodeInfo = function(_, node) return { ranksPurchased = ranks[node] or 0 } end }
C_Spell = { GetSpellName = function(id) return "spell" .. id end, GetSpellTexture = function() return 1 end }
"""

FRAMES = """
profile = {}
LibStub:NewLibrary("JustAC-BlizzardAPI").GetProfile = function() return profile end
LibStub:NewLibrary("JustAC-RotationImport").GetTalentTree = function() return talentTree end
LibStub:NewLibrary("JustAC-TalentGuide").BuildNames = function() return { elemental = "Elemental" } end
UIParent, UISpecialFrames, GameFontDisable, GameFontHighlight = {}, {}, {}, {}
SOUNDKIT = { IG_CHARACTER_INFO_TAB = 1 }
function PlaySound() end
function PanelTemplates_SetTab(f, i) f.selectedTab = i end
function PanelTemplates_SetNumTabs(f, n) f.numTabs = n end
function PanelTemplates_TabResize() end
tip = {}
GameTooltip = { SetOwner = function() tip = {} end, Show = function() end, Hide = function() end }
function GameTooltip_SetTitle(_, t) tip[#tip + 1] = t end
GameTooltip_AddNormalLine, GameTooltip_AddHighlightLine = GameTooltip_SetTitle, GameTooltip_SetTitle
C_Timer = { After = function(_, fn) fn() end }
local methods = {}
function methods:SetScript(k, fn) self.scripts[k] = fn end
function methods:Show() self:SetShown(true) end
function methods:Hide() self:SetShown(false) end
function methods:SetShown(on)
    on = on and true or false
    if self.shown == on then return end
    self.shown = on
    local fn = self.scripts[on and "OnShow" or "OnHide"]
    if fn then fn(self) end
end
function methods:IsShown() return self.shown end
function methods:SetText(t) self.text = t end
function methods:SetID(i) self.id = i end
function methods:GetID() return self.id end
function methods:SetHeight(h) self.height = h end
function methods:GetHeight() return self.height end
function methods:GetStringHeight() return 40 end
function methods:GetPoint() return "CENTER", nil, "CENTER", 5, 6 end
function methods:RegisterEvent(e) self.events[e] = true end
function methods:UnregisterAllEvents() self.events = {} end
menus = 0
function methods:GenerateMenu() menus = menus + 1 end
function methods:SetupMenu(fn) self.menu = fn end
function methods:CreateFontString() return frameStub() end
methods.CreateTexture = methods.CreateFontString
function frameStub()
    return setmetatable({ scripts = {}, events = {}, shown = true },
        { __index = function(_, k) return methods[k] or (type(k) == "string" and k:match("^%u")
            and k ~= "Tabs" and function() end) or nil end })
end
function CreateFrame(kind, name, parent, template)
    local f = frameStub()
    if name then window = f end
    f.TitleContainer = { TitleText = frameStub() }
    f.template = template
    return f
end
function shown()
    local out = {}
    for _, row in ipairs(window.rows) do
        if row.shown then out[#out + 1] = row.header.text ~= "" and row.header.text
            or (row.number.text .. row.name.text .. "/" .. row.note.text) end
    end
    return table.concat(out, "|")
end
"""

failures = []


def check(what, got, want):
    if got != want:
        failures.append("%s:\n  got  %r\n  want %r" % (what, got, want))


def load(lua, path):
    text = (ROOT / path).read_text(encoding="utf-8")
    lua.execute(text)


def client(forever, extra=""):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE % ("true" if forever else "false") + extra)
    for path in ("Locales/enUS.lua", "Data/Forever/Guide.lua", "UI/UIRotationGuide.lua"):
        load(lua, path)
    return lua


LINES = """
function lines(tree, tabIndex)
    local guide = LibStub("JustAC-SpellDB").ROTATION_GUIDE.SHAMAN[tree]
    local out = {}
    for _, line in ipairs(LibStub("JustAC-UIRotationGuide").Lines(guide, guide.tabs[tabIndex], level)) do
        out[#out + 1] = line.header or ((line.number and line.number .. " " or "") .. (line.name or line.id)
            .. (line.header and "" or " (" .. line.note .. ")"))
    end
    return table.concat(out, "; ")
end
function learn(...) for i = 1, select("#", ...) do known[(select(i, ...))] = true end end
"""


def main():
    current = subprocess.run([sys.executable, "tools/gen_forever_guide.py", "--print"], cwd=ROOT,
                             capture_output=True, text=True, encoding="utf-8")
    check("generator runs", current.returncode, 0)
    check("generated pages are current", current.stdout, (ROOT / "Data/Forever/Guide.lua").read_text(encoding="utf-8"))

    retail = client(False)
    check("retail: no guide", retail.eval('LibStub("JustAC-UIRotationGuide").HasGuide()'), False)

    lua = client(True, FRAMES)
    lua.execute(LINES)
    lines = lua.eval("lines")
    # Level 1: the one spell, what the trainer has already, and what comes next.
    lua.execute("learn(403)")
    check("level 1", lines("enhancement", 1),
          "In the fight, first one that fits; 1 Lightning Bolt (keep casting); Train now; "
          "Rockbiter Weapon (new spell); Coming up; Earth Shock (level 4); Lightning Shield (level 8); "
          "Flame Shock (level 10); Flametongue Weapon (level 10)")
    # Level 14: Earth Shock replaces the bolt; ranks behind are training, not rotation.
    lua.execute("level = 14; learn(8017, 8018, 8024, 8042, 8044, 324, 3599, 8075, 8050, 20572)")
    got = lines("enhancement", 1)
    check("level 14", got,
          "Before the fight; Flametongue Weapon (on your weapon); Lightning Shield (between fights); "
          "Lightning Bolt (one, to open); In the fight, first one that fits; 1 20572 (with your cooldowns); "
          "2 Strength of Earth Totem (when none is up); 3 Searing Totem (the cheap Fire totem); "
          "4 Flame Shock (in longer group fights); 5 Earth Shock (on cooldown); Train now; Fire Nova (new spell); "
          "Earth Shock (rank 3); Lightning Bolt (rank 3); Coming up; "
          "Stormstrike (talent, about level 25); Magma Totem (level 26); Windfury Weapon (level 30); "
          "Maelstrom Weapon (talent, about level 35)")
    # A totem from a quest is not the trainer's, and a rank only an item teaches is never listed.
    check("quest tip", lua.eval("""(function()
        local guide = LibStub("JustAC-SpellDB").ROTATION_GUIDE.SHAMAN.enhancement
        known[3599] = nil
        for _, line in ipairs(LibStub("JustAC-UIRotationGuide").Lines(guide, guide.tabs[1], level)) do
            if line.name == "Searing Totem" then known[3599] = true return line.tip == strings["Guide Quest Tip"] end
        end
    end)()"""), True)
    pages = (ROOT / "Data/Forever/Guide.lua").read_text(encoding="utf-8")
    check("no rank from a tablet", "25361" in pages or "29228" in pages, False)
    # Maelstrom Weapon is a passive: read from the talents, and its row appears with it.
    lua.execute("level = 60; learn(17364)")
    node = lua.eval('LibStub("JustAC-SpellDB").ROTATION_GUIDE.SHAMAN.enhancement.spells["Maelstrom Weapon"].node')
    check("no Maelstrom row without the talent", "at five stacks" in lines("enhancement", 1), False)
    check("a talent the level allows but nobody took", "Maelstrom Weapon (talent)" in lines("enhancement", 1), True)
    lua.execute("ranks[%d] = 5" % node)
    check("Maelstrom row with it", "Stormstrike (on cooldown); 6 Lightning Bolt (at five stacks)" in lines("enhancement", 1), True)
    # Every page, tab and level gives lines, each spell once below the rotation, every row explained.
    lua.execute("""
        known, ranks = {}, {}
        local RG = LibStub("JustAC-UIRotationGuide")
        for tree, page in pairs(LibStub("JustAC-SpellDB").ROTATION_GUIDE.SHAMAN) do
            if type(page) == "table" then
                for at = 1, 60 do
                    -- everything a trainer has taught by this level
                    for _, spell in pairs(page.spells) do
                        for _, rank in ipairs(spell.ranks) do
                            if not spell.talent and rank[2] <= at then known[rank[1]] = true end
                        end
                    end
                    assert(RG.LevelLine(page, at))
                    for _, tab in ipairs(page.tabs) do
                        local numbered, below, seen = 0, false, {}
                        for _, line in ipairs(RG.Lines(page, tab, at)) do
                            assert(line.header ~= strings["Guide Train"], "all trained, nothing to train")
                            if line.header == strings["Guide Next"] then below = true end
                            if line.number then numbered = numbered + 1; assert(line.number == numbered) end
                            if not line.header then assert(line.id and line.when and line.why and line.note) end
                            if below and line.name then assert(not seen[line.name]); seen[line.name] = true end
                        end
                        assert(numbered > 0, tree .. " has nothing to press at " .. at)
                    end
                end
            end
        end
        known, level = { [403] = true }, 1
    """)

    # The window.
    lua.execute('Guide = LibStub("JustAC-UIRotationGuide"); Guide.Toggle()')
    check("opens on the default build", lua.eval("window.shown and shown():match('1spell403/keep casting') ~= nil"), True)
    check("Escape closes it", lua.eval("UISpecialFrames[1]"), "JustACRotationGuide")
    check("two tabs for Enhancement", lua.eval("window.Tabs[2].shown and not window.Tabs[3].shown"), True)
    check("listens while open", lua.eval("window.events.SPELLS_CHANGED"), True)
    lua.execute("window.Tabs[2].scripts.OnClick(window.Tabs[2])")
    check("tab switches", lua.eval("window.selectedTab"), 2)
    lua.execute("level = 4; learn(8042); window.scripts.OnEvent(window)")
    check("follows a level up", lua.eval("shown():match('1spell8042') ~= nil"), True)
    lua.execute("""
        picks = {}
        window.dropdown.menu(nil, { CreateRadio = function(_, name, isOn, pick, key)
            picks[key] = { name = name, isOn = isOn, pick = pick } end })
        picks.restoration.pick("restoration")
    """)
    check("a build's own name", lua.eval("picks.elemental.name"), "Elemental")
    check("the menu label follows the build", lua.eval("menus"), 2)
    check("another build can be read", lua.eval("picks.restoration.isOn('restoration') and window.Tabs[3].shown"), True)
    check("switching build returns to the first tab", lua.eval("window.selectedTab"), 1)
    lua.execute("for _, row in ipairs(window.rows) do if row.shown and row.line then row.scripts.OnEnter(row); break end end")
    check("the tooltip explains", lua.eval("tip[2] == 'When' and tip[4] == 'Why' and #tip[5] > 10"), True)
    lua.execute("window.scripts.OnDragStop(window); Guide.Toggle()")
    check("remembers its place", lua.eval("profile.guidePosition.x"), 5)
    check("closed and quiet", lua.eval("not window.shown and next(window.events) == nil"), True)
    lua.execute("class = 'MAGE'")
    check("a class with no page has no guide", lua.eval("Guide.HasGuide()"), False)

    # The generator refuses a page that waits for other things than the queue does, or lost its racial.
    source = (ROOT / "tools/forever-guide/shaman.toml").read_text(encoding="utf-8")
    sys.path.insert(0, str(ROOT / "tools"))
    import gen_forever_guide as gen
    for what, broken in {
            "no racial": source.replace("racial = true\n", 'spell = "Searing Totem"\n', 1),
            "no needs": source.replace('needs = "Maelstrom Weapon"\n', "", 1),
            "no until": source.replace('until = "Earth Shock"\n', "", 1)}.items():
        with tempfile.TemporaryDirectory() as folder:
            (Path(folder) / "shaman.toml").write_text(broken, encoding="utf-8")
            gen.SRC_DIR, gen.OUT = folder, str(Path(folder) / "Guide.lua")
            try:
                gen.main()
                failures.append("the generator accepted a page with %s" % what)
            except SystemExit:
                pass

    if failures:
        sys.exit("\n".join(failures))
    print("OK: rotation guide (data current, levels 1 to 60, window)")


if __name__ == "__main__":
    main()
