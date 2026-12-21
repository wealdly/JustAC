# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Generate Documentation/OPTIONS_MAP.md: every settings control, where it sits, what it saves,
its default on each client and when it is shown, read from the real option files.

The option files are loaded outside the game against a permissive stand-in client: any global or
module the build does not provide answers with an inert stub. The tree is built twice, once per
client, at default settings with no class or spec, so controls that need a class (pet lists, spec
lists) show as their placeholders. Generated output: never hand-edit it, run this again.

Run: python tools/gen_options_map.py           (writes the map)
     python tools/gen_options_map.py --check   (exit 1 when the map is out of date)
"""
import re
import sys
from pathlib import Path

from lupa.lua51 import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "Documentation" / "OPTIONS_MAP.md"

# The option files in JustAC.toc load order (Core.lua builds the tree from the others), so a
# new or removed file needs no edit here.
OPTION_FILES = tuple(
    line.strip().split("\\", 1)[1]
    for line in (ROOT / "JustAC.toc").read_text(encoding="utf-8").splitlines()
    if line.strip().startswith("Options\\") and line.strip().endswith(".lua"))

PRELUDE = r"""
local stubMeta = {}
Stub = setmetatable({}, stubMeta)
stubMeta.__index = function() return Stub end
stubMeta.__call = function() return nil end
stubMeta.__newindex = function() end

libs = {}
LibStub = setmetatable({
    NewLibrary = function(_, name) libs[name] = libs[name] or {}; return libs[name] end,
    GetLibrary = function(_, name) return libs[name] end,
}, { __call = function(_, name, silent)
    if libs[name] then return libs[name] end
    if name:match("^JustAC%-Options") then return nil end   -- own option modules: real or absent
    return Stub
end })

-- AceLocale: the real English strings; a missing key reads as itself.
local L = setmetatable({}, { __index = function(_, k) return k end })
libs["AceLocale-3.0"] = {
    NewLocale = function() return L end,
    GetLocale = function() return L end,
}
forever = false
libs["JustAC-SpellDB"] = setmetatable({ IsForever = function() return forever end },
    { __index = function() return function() return nil end end })
libs["JustAC-TalentGuide"] = { IsEnabled = function() return true end }   -- its profile default
libs["JustAC-BlizzardAPI"] = setmetatable({ IsForever = function() return forever end,
    HasGamePick = function() return not forever end },
    { __index = function() return function() return nil end end })

libs["JustAC-SpellQueue"] = setmetatable({ SET_SLOTS = 3 },
    { __index = function() return function() return nil end end })
WOW_PROJECT_ID, WOW_PROJECT_MAINLINE = 1, 1
function UnitClass() return "Warrior", "WARRIOR" end
function GetCVarBool() return false end
function InCombatLockdown() return false end
function GetTime() return 0 end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function tContains(t, v) for _, x in ipairs(t) do if x == v then return true end end return false end
function CopyTable(t) local o = {} for k, v in pairs(t) do o[k] = type(v) == "table" and CopyTable(v) or v end return o end
string.trim = function(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
strtrim = string.trim
format = string.format
Enum = Stub
local frameMeta = {}
-- A frame method returns another inert frame (font strings, textures, regions).
frameMeta.__index = function() return function() return setmetatable({}, frameMeta) end end
function CreateFrame() return setmetatable({}, frameMeta) end
-- What a raw control saves: change it once and see which profile values move, then put the
-- profile back. Builder controls name their path; raw ones (own get/set code) do not.
local function Flat(t, pre, out, seen)
    seen = seen or {}
    if seen[t] then return out end
    seen[t] = true
    for k, v in pairs(t) do
        local p = pre .. tostring(k)
        if type(v) == "table" then Flat(v, p .. ".", out, seen) else out[p] = v end
    end
    return out
end
function Probe(node)
    if type(node.set) ~= "function" then return nil end
    local ok, cur = false, nil
    if type(node.get) == "function" then ok, cur = pcall(node.get, { node }) end
    local new
    if node.type == "toggle" then
        new = not cur
    elseif node.type == "range" and type(node.min) == "number" then
        if cur ~= node.min then new = node.min else new = node.max end
    elseif node.type == "select" then
        local vals = node.values
        if type(vals) == "function" then local okV; okV, vals = pcall(vals, { node }) end
        if type(vals) == "table" then
            for k in pairs(vals) do if k ~= cur then new = k; break end end
        end
    end
    if new == nil then return nil end
    local profile = addon.db.profile
    local saved = CopyTable(profile)
    local before = Flat(profile, "", {})
    pcall(node.set, { node }, new)
    local after = Flat(addon.db.profile, "", {})
    local changed = {}
    for k, v in pairs(after) do if before[k] ~= v then changed[#changed + 1] = k end end
    for k in pairs(before) do if after[k] == nil then changed[#changed + 1] = k end end
    wipe(addon.db.profile)
    for k, v in pairs(saved) do addon.db.profile[k] = v end
    table.sort(changed)
    return table.concat(changed, ", ")
end
-- Unknown globals (client API, frames, constants) answer with the inert stub.
setmetatable(_G, { __index = function() return Stub end })
"""

# JustAC.lua's defaults table, run on its own so get() reads what a fresh profile reads.
DEFAULTS_END = "\nfunction JustAC:DebugPrint("


def load_tree(forever):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute((ROOT / "Locales" / "enUS.lua").read_text(encoding="utf-8"))
    lua.globals().forever = forever
    # The pre-combat setting reader the options call, real, so a recovery choice reads its default.
    pe = (ROOT / "PrecombatEngine.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    at = pe.index("function PrecombatEngine.IsRecoveryEnabled(")
    lua.execute("local PrecombatEngine = {}\n" + pe[at:pe.index("\nend\n", at) + 5]
                + "\nlibs['JustAC-PrecombatEngine'] = setmetatable(PrecombatEngine,"
                + " { __index = function() return function() return nil end end })")
    main = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = main.index("local function IsForeverClient()")
    lua.execute(main[start:main.index(DEFAULTS_END, start)] + "\nDefaults = defaults")
    lua.execute("""
        local function Merge(dst, src)
            for k, v in pairs(src) do
                if type(v) == "table" then dst[k] = dst[k] or {}; Merge(dst[k], v)
                elseif dst[k] == nil then dst[k] = v end
            end
            return dst
        end
        addon = setmetatable({
            db = { profile = Merge({}, Defaults.profile), char = Merge({}, Defaults.char), global = {} },
            GetProfile = function(self) return self.db.profile end,
        }, { __index = function() return function() return nil end end })
    """)
    for name in OPTION_FILES:
        if name == "ListWidget.lua":
            # Tag every builder's entry with the profile path it saves to.
            lua.execute("""
                local W = libs["JustAC-OptionsWidgets"]
                for _, fn in ipairs({ "toggle", "range", "select", "showIn" }) do
                    local real = W[fn]
                    W[fn] = function(a, path, opts)
                        local e = real(a, path, opts)
                        e._path = path
                        return e
                    end
                end
            """)
        try:
            lua.execute((ROOT / "Options" / name).read_text(encoding="utf-8"))
        except Exception as e:  # name the file: lupa reports only "<python>"
            raise SystemExit("%s: %s" % (name, e))
    # The sections, as Options/Core.lua CreateOptionsTable builds them (Profiles is the stock
    # profile manager, not ours).
    lua.execute("""
        Tree, Errors = { type = "group", args = {} }, {}
        for key, lib in pairs({ general = "General", display = "Display", offensive = "Offensive",
                                abilities = "Abilities", defensives = "Defensives", disruption = "Disruption" }) do
            local m = libs["JustAC-Options" .. lib]
            local ok, tab = pcall(m.CreateTabArgs, addon)
            if ok then Tree.args[key] = tab else Errors[#Errors + 1] = lib .. ": " .. tostring(tab) end
        end
        -- Basic/advanced tiers as CreateOptionsTable applies them; "hidden" below is read with
        -- advanced shown, so it reports each control's own rule and the tier column the tier.
        libs["JustAC-Options"].ApplyTiers(addon, Tree.args)
        addon.db.global.showAdvanced = true
        -- What the panel fills in as it opens (Options.RefreshAllDynamic): lists, the Abilities
        -- page. One that cannot build without a class is left as its placeholder.
        addon.optionsTable = Tree
        rawset(_G, "DynamicError", false)   -- a plain global read would get the stub
        for _, lib in ipairs({ "Abilities", "CustomQueue" }) do
            local m = libs["JustAC-Options" .. lib]
            local fn = m and m["Update" .. lib .. "Options"]
            local ok, err = pcall(fn, addon)
            if not ok then DynamicError = (DynamicError and DynamicError .. ", " or "") .. lib end
        end
    """)
    if lua.globals().DynamicError:
        print("note: left as placeholders without a class: %s" % lua.globals().DynamicError, file=sys.stderr)
    errors = list(lua.globals().Errors.values())
    if errors:
        raise SystemExit("options tree not built: " + "; ".join(errors))
    return lua


def resolve(lua, node, field):
    """A field's value, calling it as AceConfig does when it is a function."""
    v = node[field]
    if lua.eval("type")(v) == "function":
        ok, res = lua.eval("function(f, n) return pcall(f, { n }) end")(v, node)
        return res if ok else "?"
    return v


def clean(text):
    if text is None or text == "?":
        return ""
    text = str(text)
    text = re.sub(r"\|c[0-9a-fA-F]{8}|\|r|\|T[^|]*\|t", "", text)
    return " ".join(text.split())


def first_sentence(text, limit=180):
    text = clean(text)
    m = re.match(r"(.+?[.!?])(\s|$)", text)
    s = m.group(1) if m else text
    return s if len(s) <= limit else s[:limit - 3].rstrip() + "..."


def value_text(lua, node, value):
    if value is None:
        return ""
    t = node.type
    if t == "toggle":
        return "on" if value else "off"
    if t == "select":
        values = resolve(lua, node, "values")
        if values is not None and lua.eval("type")(values) == "table":
            label = values[value]
            if label is not None:
                return "%s" % clean(label)
        return str(value)
    if lua.eval("type")(value) == "table" or t == "multiselect":
        return ""
    return str(value)


def walk(lua, node, trail, out, key="", hidden_above=False, advanced_above=False):
    t = node.type
    hidden_here = hidden_above or resolve(lua, node, "hidden") is True
    if t == "group":
        advanced_above = advanced_above or bool(lua.globals().libs["JustAC-Options"].IsAdvanced(node))
    if t == "group":
        name = clean(resolve(lua, node, "name"))
        if name:   # an unnamed inline group is layout only
            trail = trail + (name,)
        args = node.args
        if args is None:
            return
        children = sorted(((k, v) for k, v in args.items() if lua.eval("type")(v) == "table"),
                          key=lambda kv: (kv[1].order if isinstance(kv[1].order, (int, float)) else 100, str(kv[0])))
        for k, child in children:
            walk(lua, child, trail, out, str(k), hidden_here, advanced_above)
        return
    if t in ("header", "description"):
        return
    get = node.get
    value = None
    if lua.eval("type")(get) == "function":
        # Defaults are read with the switch at its own default (off).
        db_global = lua.globals().addon.db["global"]
        db_global.showAdvanced = None
        ok, value = lua.eval("function(f, n) return pcall(f, { n }) end")(get, node)
        db_global.showAdvanced = True
        if not ok:
            value = None
    out[(trail, key)] = {
        "trail": trail, "key": key, "type": t,
        "name": clean(resolve(lua, node, "name")) or key,
        "desc": first_sentence(resolve(lua, node, "desc")),
        "path": node._path or (lua.globals().Probe(node) or ""),
        "value": value_text(lua, node, value),
        "hidden": hidden_here,
        "tier": "advanced" if lua.globals().libs["JustAC-Options"].IsAdvanced(node) or advanced_above else "basic",
    }


def build():
    maps = {}
    for client, forever in (("Retail", False), ("Forever", True)):
        lua = load_tree(forever)
        rows = {}
        walk(lua, lua.globals().Tree, (), rows)
        maps[client] = rows
    return maps


def render(maps):
    # Retail order, with each Forever-only row placed right after the row before it on Forever.
    keys = list(maps["Retail"].keys())
    prev = None
    for k in maps["Forever"]:
        if k not in keys:
            keys.insert(keys.index(prev) + 1 if prev is not None else 0, k)
        prev = k
    # One table per page: controls after a nested box rejoin their page.
    pages = {}
    for k in keys:
        pages.setdefault(k[0], []).append(k)
    keys = [k for page in pages.values() for k in page]
    lines = [
        "# JustAC options map",
        "",
        "<!-- Generated by tools/gen_options_map.py from the option files. Do not edit by hand. -->",
        "",
        "Every settings control, in panel order: where it sits, what it saves (`profile.` path, "
        "blank when the control saves through its own code), its default on each client and when it "
        "shows. Built at default settings with no class or spec, so per-class lists appear as "
        "placeholders. \"hidden\" means hidden at defaults (it may show for some classes, specs or "
        "settings); \"-\" means the client has no such control. Tier: basic controls always show; "
        "advanced ones show only with Show Advanced Settings (General) ticked. The basic set is "
        "`BASIC` in Options/Core.lua.",
        "",
    ]
    section = None
    page = None
    for k in keys:
        r = maps["Retail"].get(k)
        f = maps["Forever"].get(k)
        row = r or f
        trail = row["trail"]
        top = trail[0] if trail else ""
        if top != section:
            section = top
            page = None
            lines += ["", "## " + top, ""]
        sub = " > ".join(trail[1:])
        if sub != page:
            page = sub
            if sub:
                lines += ["", "### " + sub, ""]
            lines += ["| Control | Type | Tier | Saves | Retail | Forever | What it does |",
                      "|---|---|---|---|---|---|---|"]

        def cell(x):
            if x is None:
                return "-"
            return "hidden" if x["hidden"] else (x["value"] or "")

        name = row["name"].replace("|", "/")
        desc = row["desc"].replace("|", "/")
        saves = "`%s`" % row["path"] if row["path"] else ""
        lines.append("| %s (`%s`) | %s | %s | %s | %s | %s | %s |" % (
            name, row["key"], row["type"], row["tier"], saves, cell(r), cell(f), desc))
    total = len(keys)
    lines += ["", "%d controls." % total, ""]
    return "\n".join(lines)


def main():
    extra = [a for a in sys.argv[1:] if a != "--check"]
    if extra:
        print("usage: python tools/gen_options_map.py [--check]")
        return 2
    text = render(build())
    if "--check" in sys.argv:
        current = OUT.read_text(encoding="utf-8") if OUT.exists() else ""
        if current != text:
            print("Documentation/OPTIONS_MAP.md is out of date: run python tools/gen_options_map.py")
            return 1
        print("options map: up to date")
        return 0
    OUT.write_text(text, encoding="utf-8", newline="\n")
    print("wrote %s" % OUT.relative_to(ROOT))
    return 0


if __name__ == "__main__":
    sys.exit(main())
