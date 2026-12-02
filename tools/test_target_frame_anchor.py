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


def main():
    for test in (test_standard_frame, test_replacement, test_found_by_what_it_is, test_replacement_visibility,
                 test_the_frame_walk_is_rare, test_standard_frame_kept_hidden,
                 test_nothing_to_dock_to, test_never_moves_in_combat, test_dock_flip_rebuilds_the_target_bar):
        test()
    print("target frame anchor: Blizzard's frame first, any addon's replacement, "
          "visibility, fallbacks, combat and the target bar rebuild passed")


if __name__ == "__main__":
    main()
