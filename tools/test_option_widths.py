# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Settings panel truncation guard, run outside the game. Long checkbox labels and the
# dropdowns whose answers differ only at the end get a double-width row; Who Leads stays
# at the default width on purpose. Dock to Target Frame's free answer is the short "Off"
# (its tooltip already says the queue is dragged), and no translation keeps the old
# longer meaning. Whether a label still fits at that width is the in-game half.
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


def main():
    check_widths()
    check_attach_screen()
    return 0


if __name__ == "__main__":
    sys.exit(main())
