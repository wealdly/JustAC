# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Settings panel truncation guard, run outside the game. Long checkbox labels and the
# dropdowns whose answers differ only at the end get a double-width row; Who Leads stays
# at the default width on purpose. Dock to Target Frame's free answer is the short "Off"
# (its tooltip already says the queue is dragged), and no translation keeps the old
# longer meaning. Every half-width checkbox fits its label in every shipped language (an
# estimate from in-game cut-offs; the exact pixel fit is still the in-game half).
#
# Reads each control's own fields from the real option files (direct children only, so
# a nested table's width is never mistaken for the control's), and loads the locale
# files through a stand-in AceLocale to read the shipped strings.
#
# Run: python tools/test_option_widths.py
import re
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
OPTIONS = ROOT / "Options"
LOCALES = ROOT / "Locales"
TRANSLATIONS = ("deDE", "esES", "esMX", "frFR", "itIT", "koKR", "ptBR", "ruRU", "zhCN", "zhTW")

# (file, control key, expected width)
EXPECTED = (
    ("Display.lua", "markMoveCastable", "double"),
    ("Display.lua", "showOffGcdDot", "double"),
    ("Offensive.lua", "prioritizeOwnTargets", "double"),
    ("Offensive.lua", "casterFiller", "double"),
    ("Defensives.lua", "showCCBreak", "double"),
    ("StandardQueue.lua", "queueOrientation", "double"),
    ("CustomQueue.lua", "orderMode", "double"),
    ("CustomQueue.lua", "leadMode", None),
)

WIDTH = re.compile(r'\bwidth = "(\w+)"')


def control_width(source, key):
    lines = source.replace("\r\n", "\n").split("\n")
    starts = [i for i, line in enumerate(lines) if re.match(r"^( +)" + re.escape(key) + r" = ", line)]
    assert len(starts) == 1, f"{key}: expected one definition, found {len(starts)}"
    first = starts[0]
    indent = len(lines[first]) - len(lines[first].lstrip(" "))
    field_indent = " " * (indent + 4)
    closing = " " * indent + "}"
    widths = []
    for line in lines[first + 1:]:
        if line.startswith(closing):
            break
        if line.startswith(field_indent) and not line.startswith(field_indent + " "):
            widths += WIDTH.findall(line)
    assert len(widths) <= 1, f"{key}: more than one width field: {widths}"
    return widths[0] if widths else None


def check_widths():
    for file, key, expected in EXPECTED:
        source = (OPTIONS / file).read_text(encoding="utf-8")
        width = control_width(source, key)
        assert width == expected, f"{file} {key}: width {width!r}, expected {expected!r}"
    print("option widths: long labels and end-differing dropdowns are double, Who Leads default passed")


def load_locale(name):
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        L = {}
        LibStub = function() return { NewLocale = function() return L end } end
    """)
    lua.execute((LOCALES / f"{name}.lua").read_text(encoding="utf-8"))
    return lua.globals().L


def check_attach_screen():
    assert load_locale("enUS")["Attach Screen"] == "Off", "Dock to Target Frame's free answer is the short 'Off'"
    # The old value carried a "(drag to position)" aside in every locale; the short answer has none.
    for name in TRANSLATIONS:
        value = load_locale(name)["Attach Screen"]
        assert value is None or ("(" not in value and "（" not in value), \
            f"{name} still carries the old 'Screen (drag to position)' meaning: {value!r}"
    standard = (OPTIONS / "StandardQueue.lua").read_text(encoding="utf-8")
    assert 'DISABLED = L["Attach Screen"]' in standard, "the free-position answer uses the Attach Screen key"
    print("attach screen: short English answer, no stale translations passed")


# A half-width ("normal") checkbox cuts its label past about 20 Latin characters ("Show Advanced
# Settings", 22, was cut in game; "Show Minimap Button", 19, fits). Hangul and CJK glyphs are
# about twice as wide.
NORMAL_LABEL_FIT = 20
# A half-width button shows about 20 Latin characters before it cuts its label ("Remove What
# JustAC Added" showed as "Remove What JustAC..." in game).
NORMAL_BUTTON_FIT = 20


def label_width(text):
    return sum(2 if ord(ch) >= 0x1100 else 1 for ch in text)


def check_checkbox_labels():
    """Every half-width checkbox or button fits its label in every shipped language; a longer
    one is double width. Walks the real option tree on both clients (tools/gen_options_map.py)
    and measures each label's translations through its enUS text."""
    sys.path.insert(0, str(ROOT / "tools"))
    import gen_options_map as g
    locales = {name: load_locale(name) for name in ("enUS",) + TRANSLATIONS}
    keys_for = {}
    for key, value in locales["enUS"].items():
        keys_for.setdefault(value, []).append(key)
    bad = set()
    for forever in (False, True):
        lua = g.load_tree(forever)
        lua_type = lua.eval("type")

        def walk(node, path):
            if node.type == "group" and node.args is not None:
                for k, v in node.args.items():
                    if lua_type(v) == "table":
                        walk(v, path + "." + str(k))
                return
            fit = {"toggle": NORMAL_LABEL_FIT, "execute": NORMAL_BUTTON_FIT}.get(node.type)
            if fit is None or node.width not in (None, "normal"):
                return
            name = g.clean(g.resolve(lua, node, "name"))
            texts = [name] + [locales[loc][k] or "" for k in keys_for.get(name, ()) for loc in locales]
            widest = max(texts, key=label_width)
            if label_width(widest) > fit:
                bad.add("%s: %r" % (path.lstrip("."), widest))

        walk(lua.globals().Tree, "")
    assert not bad, "half-width checkboxes or buttons that cut their label:\n  " + "\n  ".join(sorted(bad))
    print("checkbox and button labels: every half-width label fits in every language")


def main():
    check_widths()
    check_attach_screen()
    check_checkbox_labels()
    return 0


if __name__ == "__main__":
    sys.exit(main())
