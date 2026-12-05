# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The drag handle's show and hide rule (UIFrameFactory RevealTab / ReleaseTab), run outside the game.
#
# Run: python tools/test_drag_handle.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def main():
    source = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    start = source.index("local function RevealTab")
    rule = source[start:source.index("local function TogglePanelLock", start)]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("UIFrameFactory, editModeActive = {}, false\n" + rule + """
        panel = { IsMouseOver = function() return overPanel end }
        tab = { panel = panel, alpha = 0, shown = true }
        function tab:IsShown() return self.shown end
        function tab:IsMouseOver() return overTab end
        function tab:GetAlpha() return self.alpha end
        function tab:SetAlpha(a) self.alpha = a end
        tab.fadeOut = { IsPlaying = function(f) return f.on end, Play = function(f) f.on = true end,
                        Stop = function(f) f.on = false end }
        RevealTab(nil); ReleaseTab(nil)
        ReleaseTab(tab)
        assert(not tab.fadeOut.on, "an invisible handle does not flash")
        overPanel = true; RevealTab(tab)
        assert(tab.alpha == 1, "hovering the panel shows it")
        ReleaseTab(tab)
        assert(not tab.fadeOut.on, "from a gap onto an icon: it stays")
        overPanel = false; overTab = true; ReleaseTab(tab)
        assert(not tab.fadeOut.on, "onto the handle: it stays")
        overTab = false; tab.isDragging = true; ReleaseTab(tab)
        assert(not tab.fadeOut.on, "dragging: it stays")
        tab.isDragging = false; ReleaseTab(tab)
        assert(tab.fadeOut.on, "the mouse left: it fades")
        RevealTab(tab)
        assert(not tab.fadeOut.on and tab.alpha == 1, "back on the panel during the fade")
        tab.fadeOut.on = true; ResetTab(tab)
        assert(not tab.fadeOut.on and tab.alpha == 0, "hidden while hovered: gone when the panel returns")
        tab.shown, editModeActive = true, true
        UIFrameFactory.ShowHandlesForEditMode({ grabTab = tab })
        assert(tab.alpha == 1, "Edit Mode shows the handle without a hover")
        ReleaseTab(tab)
        assert(not tab.fadeOut.on, "and it does not fade there")
        editModeActive = false; ReleaseTab(tab)
        assert(tab.fadeOut.on, "Edit Mode closed: it fades again")
        ResetTab(tab)
        UIFrameFactory.ShowHandlesForEditMode({ grabTab = tab })
        assert(tab.alpha == 0, "outside Edit Mode nothing is forced")
        tab.shown = false; RevealTab(tab)
        assert(tab.alpha == 0, "a locked panel's handle stays hidden")
    """)
    print("drag handle: passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
