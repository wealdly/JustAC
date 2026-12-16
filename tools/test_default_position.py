# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Default queue position: Automatic, docked to the top of the target frame when it sits near the
# Modern layout's spot, else just above that spot. Profiles saved before that default keep the old one
# (not docked, screen centre 150 below), including the fields AceDB left out because they
# matched the old defaults.
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent
CORE = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")


def load():
    lua = LuaRuntime(unpack_returned_tuples=True)
    start = CORE.index("local function KeepPreDockPosition(")
    body = CORE[start:CORE.index("\nend", start) + len("\nend")]
    lua.execute(body + "\nKeep = KeepPreDockPosition")
    return lua


def test_new_defaults():
    defaults = CORE[CORE.index("local defaults = {"):]
    head = defaults[:defaults.index("maxIcons")]
    assert 'point = "BOTTOM"' in head and "x = 416" in head and "y = 356" in head, head
    assert 'targetFrameAnchor = "AUTO"' in defaults[:defaults.index("targetFrameAnchor = ") + 40]


def test_existing_profiles_keep_their_spot():
    lua = load()
    lua.execute("""
        global = {}
        db = {profiles = {
            untouched = {iconSize = 40},
            moved = {framePosition = {relativePoint = "CENTER", x = 12}},
            docked = {targetFrameAnchor = "LEFT", framePosition = {point = "TOP", relativePoint = "TOP", x = 1, y = 2}},
        }}
        Keep(db, global)
    """)
    p = lambda name, key: lua.eval("db.profiles.%s.%s" % (name, key))
    assert p("untouched", "targetFrameAnchor") == "DISABLED"
    assert (p("untouched", "framePosition.point"), p("untouched", "framePosition.x"),
            p("untouched", "framePosition.y")) == ("CENTER", 0, -150)
    # AceDB dropped point and y because they matched the old defaults; they come back as such.
    assert (p("moved", "framePosition.point"), p("moved", "framePosition.x"),
            p("moved", "framePosition.y")) == ("CENTER", 12, -150)
    assert p("docked", "targetFrameAnchor") == "LEFT"
    assert (p("docked", "framePosition.point"), p("docked", "framePosition.y")) == ("TOP", 2)
    assert lua.eval("global.positionDefaults") == 2
    # Runs once: a profile made after the change keeps the new defaults.
    lua.execute("db.profiles.fresh = {}; Keep(db, global)")
    assert lua.eval("db.profiles.fresh.targetFrameAnchor") is None


def test_new_install_gets_new_defaults():
    lua = load()
    lua.execute("global = {}; Keep(nil, global)")
    assert lua.eval("global.positionDefaults") == 2
    lua.execute("global = {}; db = {profiles = {}}; Keep(db, global)")
    assert lua.eval("global.positionDefaults") == 2


def test_fallbacks_match_the_defaults():
    for path, needle in (("TargetFrameAnchor.lua", 'DEFAULT_POINT, DEFAULT_X, DEFAULT_Y = "BOTTOM", 416, 356'),
                         ("UI/UIFrameFactory.lua", 'pos and pos.point or "BOTTOM"'),
                         ("Options/Core.lua", 'point = "BOTTOM", relativePoint = "BOTTOM", x = 416, y = 356')):
        text = (ROOT / path).read_text(encoding="utf-8")
        assert needle in text, (path, needle)
        assert "-150" not in text, path
    # The reset is the rescue for a queue that cannot be reached, so it undocks even though the
    # default docks: docking would carry it straight back to wherever the target frame is.
    reset = (ROOT / "Options/Core.lua").read_text(encoding="utf-8")
    reset = reset[reset.index('command == "reset"'):reset.index('command == "hud"')]
    assert 'p.targetFrameAnchor = "DISABLED"' in reset and "centre of the screen" not in reset, reset


def test_edit_mode_exit_reruns_the_dock():
    # Automatic follows a target frame moved in Edit Mode as soon as Edit Mode closes.
    start = CORE.index("function JustAC:SetPanelEditMode(")
    body = CORE[start:CORE.index("\nend", start)]
    assert "UpdateTargetFrameAnchor" in body, body


def main():
    for test in (test_new_defaults, test_existing_profiles_keep_their_spot,
                 test_new_install_gets_new_defaults, test_fallbacks_match_the_defaults,
                 test_edit_mode_exit_reruns_the_dock):
        test()
    print("default position: docked on top, Modern fallback, existing profiles keep theirs")


if __name__ == "__main__":
    main()
