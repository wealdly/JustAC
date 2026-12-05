# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The WoW Forever option boxes and the pages they mount on, outside the game: Play Style at the top
of DPS Queue > General (Forever only), the Cooldown Manager boxes on General on both clients with
Track Your Rotation's Buffs beside them on Forever, and the Disruption tab with the Threat Button.

Run: python tools/test_forever_section.py
"""
from pathlib import Path

from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent


CDM_BOX = ("cooldownManagerEnable", "hideCdmHeader", "hideCdmAll", "hideCdmEssential", "hideCdmUtility",
           "hideCdmTrackedBuff", "hideCdmTrackedBar")
HIDDEN_BOX = ("cdmHiddenDesc", "cdmHiddenStatus", "cdmHiddenTrack", "cdmHiddenUndo", "cdmHiddenMode")


def rows_of(args):
    """Keys of an args table, in panel order."""
    return [k for k, _ in sorted(args.items(), key=lambda kv: kv[1].order)]


def rows(group):
    """Child keys of a group, in panel order."""
    return rows_of(group.args)


def check_cdm_mounts(lua):
    """One page for both clients: General's Blizzard UI section."""
    g = lua.globals()
    build_general = lua.eval("function() return libs['JustAC-OptionsGeneral'].CreateTabArgs(addon) end")

    # Forever: header, Cooldown Manager, Track Your Rotation's Buffs, (highlight, hidden there),
    # Track Every Hidden Buff, reset.
    a = build_general().args
    assert rows_of(a)[:6] == ["version", "versionGap", "queueOffNote", "info", "infoGap", "showMinimap"], rows_of(a)
    assert (a.blizzardUIHeader.order < a.cdmGroup.order < a.cdmTrackGroup.order
            < a.disableBlizzardHighlight.order < a.cdmHiddenGroup.order < a.resetHeader.order)
    assert a.blizzardUIHeader.hidden is None, "Forever: the header has the boxes under it"
    for key in ("cdmGroup", "cdmHiddenGroup", "cdmTrackGroup"):
        assert a[key].type == "group" and a[key].inline is True, key + " is a real box"
    assert a.cdmGroup.name == "Cooldown Manager" and a.cdmHiddenGroup.name == "CDM Track Hidden"
    assert rows(a.cdmGroup) == list(CDM_BOX), rows(a.cdmGroup)
    assert rows(a.cdmHiddenGroup) == list(HIDDEN_BOX), rows(a.cdmHiddenGroup)
    assert a.cdmGroup.args.cooldownManagerEnable.desc == "Enable Cooldown Manager Forever desc"
    assert a.cdmTrackGroup.hidden() is False, "Forever: buff tracking shown"
    for key in ("interruptMode", "threatCues", "inputPreference", "gamepadIconStyle", "interruptHeader"):
        assert a[key] is None, "moved off General: " + key

    # Retail: the same boxes, the highlight between them, no buff tracking.
    g.forever = False
    b = build_general().args
    g.forever = True
    assert (b.blizzardUIHeader.order < b.cdmGroup.order < b.disableBlizzardHighlight.order
            < b.cdmHiddenGroup.order < b.resetHeader.order), "Retail: header, Cooldown Manager box, highlight, hidden-buff box, reset"
    assert b.cdmTrackGroup is None, "Retail: no buff tracking box"
    assert rows(b.cdmGroup) == list(CDM_BOX) and rows(b.cdmHiddenGroup) == list(HIDDEN_BOX)
    assert b.cdmGroup.args.cooldownManagerEnable.desc == "Enable Cooldown Manager desc", "Retail tooltip unchanged"
    assert b.cdmHiddenTitle is None, "the gold text line became the box title"
    # Saved settings stay where they were: the hide toggles still write the profile root.
    b.cdmGroup.args.hideCdmUtility.set(None, True)
    assert lua.eval("addon.db.profile.hideCdmUtility") is True
    # The General reset is the minimap button only: it no longer touches Disruption settings.
    lua.execute("addon.db.profile.interruptMode = 'ccPrefer'; addon.db.profile.minimap = {hide = true}")
    b.resetDefaults.func()
    assert lua.eval("addon.db.profile.interruptMode") == "ccPrefer", "General reset leaves Disruption alone"
    assert lua.eval("addon.db.profile.minimap.hide") is False
    lua.execute("addon.db.profile.interruptMode = nil")


def check_threat_button(lua):
    """The Threat Button leads the Disruption tab, Forever only, greys with the Main Queue,
    keeps its saved path and is reset by Disruption, not Defensives."""
    g = lua.globals()
    build = lua.eval("function() return libs['JustAC-OptionsDisruption'].CreateTabArgs(addon) end")
    tab = build()
    a = tab.args
    assert tab.name == "Disruption" and tab.order < 5.5, "a tab before Overrides"
    threat = a.threatCues
    assert threat is not None and threat.type == "toggle", "Forever: Threat Button on Disruption"
    assert threat.name == "Threat Cues" and threat.desc == "Threat Cues desc"
    assert threat.hidden is False, "Forever: shown"
    assert (a.info.order < threat.order < a.interruptMode.order < a.includeFears.order
            < a.interruptAlertSound.order < a.showSootheCue.order < a.showImportantCastCue.order
            < a.resetHeader.order), "Threat Button and Interrupt Reminder first, then the interrupt's fine tuning"
    assert threat.width == a.interruptAlertSound.width, "same row width as its Disruption peers"
    assert a.info.name == "Disruption Forever desc", "Forever: the description names the Threat Button"
    general = lua.eval("libs['JustAC-OptionsGeneral'].CreateTabArgs(addon)").args
    assert general.info.name == "General Tab Forever desc\n", "Forever intro: the start-here text that names Play Style"
    # Greys exactly when the dangerous-cast warning does: both draw on the Main Queue only.
    for mode, off in (("queue", False), ("both", False), ("overlay", True), ("disabled", True)):
        lua.execute("addon.db.profile.displayMode = '%s'" % mode)
        assert threat.disabled() is off, (mode, "Threat Button greys with the Main Queue off")
        assert a.showImportantCastCue.disabled() is off, mode
    lua.execute("addon.db.profile.displayMode = nil")
    # Saved where it always was, on by default on Forever.
    assert threat.get() is True
    threat.set(None, False)
    assert lua.eval("addon.db.profile.defensives.threatCues") is False and lua.eval("frameSized") == 1
    # Every tab reset comes from W.resetButton, which asks before it wipes the tab.
    assert a.resetDefaults.confirm is True, "Reset to Defaults asks first"
    lua.execute("addon.db.profile.interruptMode = 'ccPrefer'")
    a.resetDefaults.func()
    assert lua.eval("addon.db.profile.defensives.threatCues") is True, "Disruption reset covers the Threat Button"
    assert lua.eval("addon.db.profile.interruptMode") == "kickPrefer", "and the interrupt reminder"
    defensives = (ROOT / "Options" / "Defensives.lua").read_text(encoding="utf-8")
    assert "threatCues" not in defensives, "not on the Defensive Queue tab or in its reset"

    # Retail: hidden, plain description.
    g.forever = False
    b = build().args
    general = lua.eval("libs['JustAC-OptionsGeneral'].CreateTabArgs(addon)").args
    g.forever = True
    assert b.threatCues.hidden is True, "Retail: hidden"
    assert b.info.name == "Disruption desc", "Retail: description unchanged"
    assert general.info.name == "General Tab desc\n", "Retail intro: the start-here text"
    lua.execute("updated, frameSized = 0, 0")  # the reset refreshed the queue; later counts start clean


def check_queue_off_note(lua):
    """The top of General names why no queue shows and the way back: paused, this spec set
    to Disabled, or both queues off. Hidden when none applies; read live, so a state change
    shows on the next refresh without rebuilding the table."""
    g = lua.globals()
    a = lua.eval("libs['JustAC-OptionsGeneral'].CreateTabArgs(addon)").args
    note = a.queueOffNote
    assert note is not None and note.type == "description", "General has the queue-off note"
    assert note.order < a.info.order, "above the intro: the first thing on the page"
    lua.execute("""
        savedFully = libs['JustAC-Options'].IsFullyDisabled
        libs['JustAC-Options'].IsFullyDisabled = function(x)
            return (x.db.profile.displayMode or "queue") == "disabled"
        end
        currentSpec = 2
        C_SpecializationInfo = {GetSpecialization = function() return currentSpec end}
        addon.db.char = {specProfilesEnabled = true, specProfiles = {}}
    """)
    assert note.hidden() is True and note.name() == "", "nothing hides the queue: no note"

    lua.execute("addon.db.profile.isManualMode = true")
    assert note.hidden() is False and note.name() == "|cffff6600Queue Paused Note|r", note.name()
    lua.execute("addon.db.profile.isManualMode = false")
    assert note.hidden() is True, "resumed: the note clears"

    lua.execute("addon.db.char.specProfiles[2] = 'DISABLED'")
    assert note.name() == "|cffff6600Spec Disabled Note|r", note.name()
    lua.execute("addon.db.char.specProfilesEnabled = false")
    assert note.hidden() is True, "switching off: the spec is not disabled (OnSpecChange skips it)"
    lua.execute("addon.db.char.specProfilesEnabled = true; currentSpec = 1")
    assert note.hidden() is True, "another spec set to Disabled does not hide this one"
    lua.execute("currentSpec = nil")
    assert note.hidden() is True, "no spec known: no claim"
    lua.execute("currentSpec = 2; addon.db.char.specProfiles[2] = 'Default'")
    assert note.hidden() is True, "a profile name is not Disabled"

    for mode, shown in (("queue", False), ("overlay", False), ("both", False), ("disabled", True)):
        lua.execute("addon.db.profile.displayMode = '%s'" % mode)
        assert (note.hidden() is False) == shown, (mode, "only both queues off is named")
    assert note.name() == "|cffff6600Queues Off Note|r", note.name()

    lua.execute("addon.db.profile.isManualMode = true; addon.db.char.specProfiles[2] = 'DISABLED'")
    want = "|cffff6600" + "\n".join(("Queue Paused Note", "Spec Disabled Note", "Queues Off Note")) + "|r"
    assert note.name() == want, "every state that applies is named, one line each"

    lua.execute("""
        libs['JustAC-Options'].IsFullyDisabled = savedFully
        C_SpecializationInfo = nil
        addon.db.char = nil
        addon.db.profile.isManualMode = nil
        addon.db.profile.displayMode = nil
    """)
    assert note.hidden() is True, "no spec API and no char data: hidden, no error"


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        libs = {}
        local L = setmetatable({}, {__index = function(_, k) return k end})
        L["Play Style Following"] = "Following: %s, %s."
        L["Play Style Automatic"] = "Automatic (%s)"
        L["Play Style Reason Gear"] = "%s needs gear"
        L["Play Style Bear Form"] = "%s in Bear Form"
        LibStub = setmetatable({NewLibrary = function(_, name)
            libs[name] = {}; return libs[name]
        end}, {__call = function(_, name) return libs[name] end})
        libs['AceLocale-3.0'] = {GetLocale = function() return L end}
        libs['JustAC-Options'] = {IsFullyDisabled = function() return false end}
        forever, refreshed, updated = true, 0, 0
        libs['JustAC-SpellDB'] = {IsForever = function() return forever end}
        libs['JustAC-SpellQueue'] = {OnSpellsChanged = function() refreshed = refreshed + 1 end}
        status = nil
        libs['JustAC-RotationImport'] = {PlayStyleChoices = function() return status end}
        frameSized = 0
        addon = {db = {profile = {defensives = {}}}, ForceUpdateAll = function() updated = updated + 1 end,
            UpdateFrameSize = function() frameSized = frameSized + 1 end}
    """)
    # JustAC.toc order: General.lua before Forever.lua, which General resolves when it builds.
    for name in ("Widgets.lua", "General.lua", "Forever.lua", "Disruption.lua"):
        lua.execute((ROOT / "Options" / name).read_text(encoding="utf-8"))
    g = lua.globals()
    check_cdm_mounts(lua)
    check_threat_button(lua)
    check_queue_off_note(lua)

    # Play Style: a box Offensive mounts at the top of DPS Queue > General, hidden off Forever.
    box = lua.eval("libs['JustAC-OptionsForever'].CreatePlayStyleGroup(addon, 0.5)")
    assert box.order == 0.5 and box.inline is True and box.name == "Play Style"
    assert box.hidden() is False, "shown on Forever"
    g.forever = False
    assert box.hidden() is True, "hidden on Retail"
    g.forever = True
    offensive = (ROOT / "Options" / "Offensive.lua").read_text(encoding="utf-8")
    assert "generalTab.args.playStyleGroup = Forever.CreatePlayStyleGroup(addon, 0.5)" in offensive, \
        "mounted above the list it picks"

    play = box.args
    style, following = play.playStyle, play.following
    # Off Forever data (nil): nothing to show, nothing written.
    assert following.name() == "" and style.get() == "auto"
    style.set(None, "fury")
    assert lua.eval("addon.db.profile.playStyle == nil and refreshed == 0")

    lua.execute("""status = {choices = {{key='arms', name='Arms'}, {key='fury', name='Fury'}}, specKey='WARRIOR_F',
        chosen=nil, automatic='Arms', following='Arms', reason='points'}""")
    values = style["values"]()   # by key: `.values` is lupa's own table method
    assert values.auto == "Automatic (Arms)" and values.fury == "Fury", dict(values)
    assert list(style.sorting().values()) == ["auto", "arms", "fury"]
    assert following.name() == "Following: Arms, Play Style Reason Points.", following.name()
    style.set(None, "fury")
    assert lua.eval("addon.db.profile.playStyle.WARRIOR_F == 'fury' and refreshed == 1 and updated == 1")
    style.set(None, "auto")
    assert lua.eval("addon.db.profile.playStyle.WARRIOR_F == nil")

    for reason, ruled_out, bear, want in (
            ("chosen", "nil", "false", "Following: Arms, Play Style Reason Chosen."),
            ("gear", "'Protection'", "false", "Following: Arms, Protection needs gear."),
            ("default", "nil", "false", "Following: Arms, Play Style Reason Default."),
            ("points", "nil", "true", "Following: Arms in Bear Form, Play Style Reason Points.")):
        lua.execute("status.reason, status.ruledOut, status.bearForm = '%s', %s, %s" % (reason, ruled_out, bear))
        assert following.name() == want, (reason, following.name())

    core = (ROOT / "Options" / "Core.lua").read_text(encoding="utf-8")
    assert "args.forever" not in core and "args.disruption = Disruption.CreateTabArgs(addon)" in core, \
        "no WoW Forever tab; a Disruption tab"
    print("forever boxes: Play Style on DPS Queue (Forever only) reads and writes, following and why; "
          "Cooldown Manager on General on both clients with buff tracking on Forever; "
          "Threat Button on the Disruption tab (Forever); queue-off note on General")


if __name__ == "__main__":
    main()
