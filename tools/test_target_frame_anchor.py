# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# TargetFrameAnchor: docks the queue to Blizzard's TargetFrame, or, when a unit-frame addon has
# replaced it, to that addon's target frame, found by what it is and not by name. Falls back to
# the saved position when there is nothing visible to dock to, and never moves in combat.
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def load():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute((ROOT / "Libs" / "LibStub" / "LibStub.lua").read_text(encoding="utf-8"))
    lua.execute("""
        combat = false
        function InCombatLockdown() return combat end
        targetExists = true
        function UnitExists(unit) return targetExists end
        watched = {}
        function UnitWatchRegistered(frame) return watched[frame] == true end
        function RegisterUnitWatch(frame) watched[frame] = true end
        function hooksecurefunc(name, hook)
            local original = _G[name]
            _G[name] = function(...) original(...); hook(...) end
        end
        frames, walks = {}, 0
        function EnumerateFrames(after)
            if not after then walks = walks + 1; return frames[1] end
            for i, f in ipairs(frames) do if f == after then return frames[i + 1] end end
        end
        function GetScreenWidth() return 1920 end
        -- Read once when the module loads, like the game's own; SECRET marks the secret value.
        function issecretvalue(v) return SECRET ~= nil and v == SECRET end
        function GetScreenHeight() return 1080 end
        UIParent = {name = "UIParent", GetEffectiveScale = function() return 1 end}

        function NewFrame(name, opts)
            opts = opts or {}
            local f = {name = name, shown = opts.shown ~= false, visible = opts.visible ~= false,
                       events = opts.events or {}, point = opts.point ~= false,
                       forbidden = opts.forbidden == true, buffsOnTop = opts.buffsOnTop}
            function f:IsShown() return self.shown end
            function f:IsVisible() return self.shown and self.visible end
            function f:GetPoint() if self.point then return "CENTER" end end
            function f:IsForbidden() return self.forbidden end
            function f:IsEventRegistered(e) return self.events[e] == true end
            function f:IsObjectType(t) return t == (opts.kind or "Button") end
            function f:GetAttribute(a) assert(a == "unit"); return opts.unit end
            -- Where the Modern Edit Mode layout puts the target frame unless told otherwise.
            f.cx, f.cy, f.scale = opts.cx or 960 + 416, opts.cy or 300, opts.scale or 1
            function f:GetCenter() return self.cx, self.cy end
            function f:GetEffectiveScale() return self.scale end
            frames[#frames + 1] = f
            return f
        end
        -- A unit-frame addon's frame: a button for a unit, on the game's unit watch.
        function NewUnitFrame(name, unit, opts)
            opts = opts or {}
            opts.unit = unit
            local f = NewFrame(name, opts)
            RegisterUnitWatch(f)
            return f
        end

        mainFrame = {points = {}}
        function mainFrame:ClearAllPoints() self.points = {} end
        function mainFrame:SetPoint(point, rel, relPoint, x, y)
            self.points[#self.points + 1] = {point = point, rel = rel, relPoint = relPoint, x = x, y = y}
        end
        profile = {targetFrameAnchor = "TOP", queueOrientation = "LEFT",
                   framePosition = {point = "CENTER", relativePoint = "CENTER", x = 10, y = 20}}
        addon = {mainFrame = mainFrame, targetframe_anchored = false}
        function addon:GetProfile() return profile end
        function addon:DebugPrint() end
    """)
    lua.execute((ROOT / "TargetFrameAnchor.lua").read_text(encoding="utf-8"))
    lua.execute("TFA = LibStub('JustAC-TargetFrameAnchor')")
    return lua


def docked_to(lua):
    return lua.eval("mainFrame.points[1] and mainFrame.points[1].rel and mainFrame.points[1].rel.name")


def update(lua):
    lua.execute("TFA.InvalidateCache(); TFA.UpdateTargetFrameAnchor(addon)")


def test_standard_frame():
    lua = load()
    lua.execute("TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})")
    lua.execute("NewUnitFrame('some addon', 'target')")
    update(lua)
    assert docked_to(lua) == "TargetFrame", "Blizzard's frame wins while it is active"
    assert lua.eval("addon.targetframe_anchored") is True
    # Buffs on top: docking on top would cover them, so the saved position is kept.
    lua.execute("TargetFrame.buffsOnTop = true")
    update(lua)
    assert docked_to(lua) == "UIParent"
    assert lua.eval("addon.targetframe_anchored") is False


def test_replacement():
    lua = load()
    # The addon strips the stock frame's events and parks it under a hidden parent.
    lua.execute("TargetFrame = NewFrame('TargetFrame', {visible = false, events = {UNIT_AURA = true}})")
    lua.execute("ownTarget = NewUnitFrame('some addon', 'target')")
    update(lua)
    assert docked_to(lua) == "some addon"
    assert lua.eval("mainFrame.points[1].point") == "BOTTOM" and lua.eval("mainFrame.points[1].relPoint") == "TOP"
    assert lua.eval("TFA.GetAnchorFrame(addon) == ownTarget") is True
    assert lua.eval("(select(2, TFA.GetAnchorFrame(addon)))") is False
    # The stock frame's Edit Mode setting says nothing about where the addon puts its auras.
    lua.execute("TargetFrame.buffsOnTop = true")
    update(lua)
    assert docked_to(lua) == "some addon"
    # Every side docks to the replacement.
    for side, point, rel_point in (("BOTTOM", "TOP", "BOTTOM"), ("LEFT", "RIGHT", "LEFT"), ("RIGHT", "LEFT", "RIGHT")):
        lua.execute("profile.targetFrameAnchor = '%s'" % side)
        update(lua)
        assert docked_to(lua) == "some addon", side
        assert lua.eval("mainFrame.points[1].point") == point and lua.eval("mainFrame.points[1].relPoint") == rel_point


def test_found_by_what_it_is():
    lua = load()
    # Not by name, and past frames that only look like one.
    lua.execute("""
        NewUnitFrame('player', 'player')
        NewUnitFrame('targettarget', 'targettarget')
        NewUnitFrame('aura header', 'target', {kind = 'Frame'})
        NewUnitFrame('unplaced', 'target', {point = false})
        NewUnitFrame('forbidden', 'target', {forbidden = true})
        NewFrame('action button', {unit = 'target'})
        NewUnitFrame('some addon', 'target')
    """)
    update(lua)
    assert docked_to(lua) == "some addon", "no Blizzard frame at all"
    lua.execute("TargetFrame = NewUnitFrame('TargetFrame', 'target', {visible = false})")
    update(lua)
    assert docked_to(lua) == "some addon"
    # Blizzard's frame left with its events but parked under a hidden parent.
    lua.execute("TargetFrame.events.UNIT_NAME_UPDATE = true")
    update(lua)
    assert docked_to(lua) == "some addon"


def test_replacement_visibility():
    lua = load()
    # The unit watch shows the frame a frame after the target change: the dock holds through a new
    # target, the shown frame, and the target going away.
    lua.execute("own = NewUnitFrame('own', 'target')")
    for exists, shown in (("true", "false"), ("true", "true"), ("false", "true"), ("false", "false")):
        lua.execute("targetExists, own.shown = %s, %s" % (exists, shown))
        update(lua)
        assert docked_to(lua) == "own", (exists, shown)
        assert lua.eval("addon.targetframe_anchored") is True
    # Switched off, it leaves the watch: saved position. Switched on again, the dock is back.
    lua.execute("watched[own] = nil; TFA.UpdateTargetFrameAnchor(addon)")
    assert docked_to(lua) == "UIParent"
    assert lua.eval("mainFrame.points[1].x") == 10 and lua.eval("mainFrame.points[1].y") == 20
    lua.execute("RegisterUnitWatch(own); TFA.UpdateTargetFrameAnchor(addon)")
    assert docked_to(lua) == "own"


def test_the_frame_walk_is_rare():
    lua = load()
    lua.execute("for i = 1, 5 do TFA.UpdateTargetFrameAnchor(addon) end")
    assert lua.eval("walks") == 1, "a miss is remembered"
    lua.execute("own = NewUnitFrame('own', 'target'); for i = 1, 5 do TFA.UpdateTargetFrameAnchor(addon) end")
    assert docked_to(lua) == "own" and lua.eval("walks") == 2, "a new watched frame: one more look"
    lua.execute("NewUnitFrame('party1', 'party1'); TFA.UpdateTargetFrameAnchor(addon)")
    assert lua.eval("walks") == 2, "a found frame is kept"
    lua.execute("TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})")
    update(lua)
    assert docked_to(lua) == "TargetFrame" and lua.eval("walks") == 2, "Blizzard's frame in use: no look"


def test_standard_frame_kept_hidden():
    lua = load()
    lua.execute("TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})")
    for shown, visible, exists, docked in (("true", "true", "true", True), ("true", "false", "true", False),
                                           ("false", "true", "false", True), ("false", "true", "true", False)):
        lua.execute("TargetFrame.shown, TargetFrame.visible, targetExists = %s, %s, %s" % (shown, visible, exists))
        update(lua)
        assert lua.eval("addon.targetframe_anchored") is docked, (shown, visible, exists)
        assert lua.eval("(TFA.GetAnchorFrame(addon)) == TargetFrame"), "the option stays available"


def test_nothing_to_dock_to():
    lua = load()
    lua.execute("TargetFrame = NewFrame('TargetFrame', {visible = false})")
    update(lua)
    assert lua.eval("(TFA.GetAnchorFrame(addon))") is None
    assert lua.eval("#mainFrame.points") == 0, "never docked: nothing to restore"
    lua.execute("addon.targetframe_anchored = true")
    update(lua)
    assert docked_to(lua) == "UIParent"
    assert lua.eval("addon.targetframe_anchored") is False


def test_never_moves_in_combat():
    lua = load()
    lua.execute("TargetFrame = NewFrame('TargetFrame', {visible = false})")
    lua.execute("NewUnitFrame('own', 'target'); combat = true")
    update(lua)
    assert lua.eval("#mainFrame.points") == 0


def test_dock_flip_rebuilds_the_target_bar():
    lua = load()
    # The target health bar exists only while undocked, so every pass that flips the dock
    # rebuilds it, whichever caller ran the pass (target change and combat exit included).
    lua.execute("""
        rebuilds = 0
        LibStub:NewLibrary("JustAC-UIHealthBar", 1).UpdateTargetSize = function(a)
            assert(a == addon)
            rebuilds = rebuilds + 1
        end
        TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})
    """)
    update(lua)
    assert lua.eval("addon.targetframe_anchored") is True and lua.eval("rebuilds") == 1
    update(lua)
    assert lua.eval("rebuilds") == 1, "still docked: nothing to rebuild"
    lua.execute("TargetFrame.buffsOnTop = true")
    update(lua)
    assert lua.eval("addon.targetframe_anchored") is False and lua.eval("rebuilds") == 2
    update(lua)
    assert lua.eval("rebuilds") == 2, "still undocked"
    # In combat the pass does nothing, so there is no flip to follow.
    lua.execute("TargetFrame.buffsOnTop = false; combat = true")
    update(lua)
    assert lua.eval("addon.targetframe_anchored") is False and lua.eval("rebuilds") == 2
    lua.execute("combat = false")
    update(lua)
    assert lua.eval("addon.targetframe_anchored") is True and lua.eval("rebuilds") == 3
    # A caller that rebuilds the bar itself right after the pass says so: no second build here.
    lua.execute("TargetFrame.buffsOnTop = true; TFA.InvalidateCache(); TFA.UpdateTargetFrameAnchor(addon, true)")
    assert lua.eval("addon.targetframe_anchored") is False and lua.eval("rebuilds") == 3


def test_centers_on_the_icons():
    """The Main Queue frame runs past its icons by the drag handle's room (right end, or bottom
    when vertical); the handle shows only on hover, so the dock centers the icons, not the frame."""
    lua = load()
    lua.execute("TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})")
    lua.execute("""
        local UIFF = LibStub:NewLibrary('JustAC-UIFrameFactory', 1)
        function UIFF.HandleReserve(p) return 14 end
    """)
    cases = (
        # (anchor, orientation, x, y); a 6px gap from the target frame on every side
        ("TOP", "LEFT", 7, 6), ("BOTTOM", "RIGHT", 7, -6),   # horizontal: handle at the right end
        ("TOP", "UP", 0, 6),                                 # vertical above: the handle is not across
        ("LEFT", "DOWN", -6, -7), ("RIGHT", "UP", 6, -7),    # vertical beside: handle at the bottom
        ("LEFT", "LEFT", -6, 0),                             # horizontal beside: the handle is not across
    )
    for anchor, orientation, x, y in cases:
        lua.execute("profile.targetFrameAnchor = '%s'; profile.queueOrientation = '%s'" % (anchor, orientation))
        update(lua)
        got = (lua.eval("mainFrame.points[1].x"), lua.eval("mainFrame.points[1].y"))
        assert got == (x, y), (anchor, orientation, got, (x, y))


def test_handle_reserve_matches_frame_size():
    """HandleReserve is the one formula both the frame size and the dock read."""
    source = (ROOT / "UI" / "UIFrameFactory.lua").read_text(encoding="utf-8")
    assert "local grabTabSpacing = UIFrameFactory.HandleReserve(profile)" in source, \
        "the Main Queue frame is sized with the same reserve the dock centers by"


def test_automatic():
    lua = load()
    lua.execute("profile.targetFrameAnchor = 'AUTO'")
    lua.execute("TargetFrame = NewFrame('TargetFrame', {events = {UNIT_NAME_UPDATE = true}})")
    update(lua)
    # Near the Modern spot: docked on top, as Top does.
    assert docked_to(lua) == "TargetFrame" and lua.eval("mainFrame.points[1].relPoint") == "TOP"
    assert lua.eval("addon.targetframe_anchored") is True
    # A little off, or the same spot at another frame scale: still docked.
    lua.execute("TargetFrame.cx, TargetFrame.cy = 960 + 416 + 90, 300 - 80")
    update(lua)
    assert docked_to(lua) == "TargetFrame"
    lua.execute("TargetFrame.cx, TargetFrame.cy, TargetFrame.scale = (960 + 416) / 1.25, 300 / 1.25, 1.25")
    update(lua)
    assert docked_to(lua) == "TargetFrame"

    def at_modern_spot():
        pt = lua.eval("mainFrame.points[1]")
        return (lua.eval("addon.targetframe_anchored") is False and pt.rel.name == "UIParent"
                and (pt.point, pt.relPoint, pt.x, pt.y) == ("BOTTOM", "BOTTOM", 416, 356))

    # Elsewhere (the Classic layout's top left): where the dock would put it over the Modern spot,
    # not the saved position.
    lua.execute("TargetFrame.cx, TargetFrame.cy, TargetFrame.scale = 120, 1030, 1")
    update(lua)
    assert at_modern_spot(), lua.eval("mainFrame.points[1].rel.name")
    # Unreadable position, buffs on top, or nothing to dock to: the same spot.
    lua.execute("TargetFrame.cx, TargetFrame.cy = nil, nil")
    update(lua)
    assert at_modern_spot()
    lua.execute("TargetFrame.cx, TargetFrame.cy, TargetFrame.buffsOnTop = 960 + 416, 300, true")
    update(lua)
    assert at_modern_spot()
    lua.execute("TargetFrame.buffsOnTop = nil; TargetFrame.events = {}")
    update(lua)
    assert at_modern_spot()
    # An explicit Top keeps docking wherever the frame is.
    lua.execute("TargetFrame.events = {UNIT_NAME_UPDATE = true}; TargetFrame.cx, TargetFrame.cy = 120, 1030")
    lua.execute("profile.targetFrameAnchor = 'TOP'")
    update(lua)
    assert docked_to(lua) == "TargetFrame"
    # Leaving Automatic after it placed the queue puts it back at the saved position.
    lua.execute("profile.targetFrameAnchor = 'AUTO'")
    update(lua)
    assert at_modern_spot()
    lua.execute("profile.targetFrameAnchor = 'DISABLED'")
    update(lua)
    pt = lua.eval("mainFrame.points[1]")
    assert (pt.point, pt.x, pt.y) == ("CENTER", 10, 20), (pt.point, pt.x, pt.y)
    # A secret position counts as unknown, not near, and never throws.
    lua.execute("""
        SECRET = 1376
        profile.targetFrameAnchor = 'AUTO'
        TargetFrame.cx, TargetFrame.cy = SECRET, 300
    """)
    update(lua)
    assert at_modern_spot()


def main():
    for test in (test_automatic, test_standard_frame, test_replacement, test_found_by_what_it_is, test_replacement_visibility,
                 test_the_frame_walk_is_rare, test_standard_frame_kept_hidden,
                 test_nothing_to_dock_to, test_never_moves_in_combat, test_dock_flip_rebuilds_the_target_bar,
                 test_centers_on_the_icons, test_handle_reserve_matches_frame_size):
        test()
    print("target frame anchor: Blizzard's frame first, any addon's replacement, "
          "visibility, fallbacks, combat, the target bar rebuild and centering on the icons passed")


if __name__ == "__main__":
    main()
