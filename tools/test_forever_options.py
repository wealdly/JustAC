# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# The Forever hide pass (Options/Core.lua ApplyForeverUnused), run outside the game
# against a stand-in options table: listed options are hidden (not greyed, no note added
# to the tooltip), a second pass changes nothing, a path that does not resolve is
# recorded, and with a game pick (retail) nothing is touched. Whether each listed PATH
# still exists in the real table is the in-game half: `/jac inspect secrecy forever` prints
# any path that stopped resolving. Also pins the other Retail-only rows hidden on Forever.
#
# Run: python tools/test_forever_options.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

SRC = Path(__file__).resolve().parent.parent / "Options" / "Core.lua"

def check_preparation_layout():
    source = (SRC.parent / "Defensives.lua").read_text(encoding="utf-8")
    helpers = source[:source.index("--- The current spec's maintenance entry")]
    start = source.index("            precombat = {")
    end = source.index("\n            },\n        },\n    }\n    -- One reset", start)
    block = source[start:end] + "\n            }"
    block = block.replace("precombat = {", "local result = {", 1)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        local libs = {}
        local L = setmetatable({}, {__index=function(_, key) return key end})
        LibStub = setmetatable({
            NewLibrary=function(_, name) libs[name]={}; return libs[name] end
        }, {__call=function(_, name) return libs[name] end})
        libs["AceLocale-3.0"]={GetLocale=function() return L end}
        libs["JustAC-SpellDB"]={IsForever=function() return forever end}
        libs["JustAC-PrecombatEngine"]={
            ClearCache=function() clears=clears+1 end,
        }
        libs["JustAC-RotationImport"]={GetTalentTree=function() return tree end}
        SpellDB=libs["JustAC-SpellDB"]
        addon={db={profile={
            defensives={enabled=true},
            precombatBuffs={enabled=true,topoffHeal=true,topoffThreshold=70,
                recoveryManaThreshold=60,categories={food="haste",recovery=false}},
        }}, ForceUpdateAll=function() updates=updates+1 end}
        clears,updates=0,0
        playerClass="ROGUE"
        specIndex=1
        function UnitClass() return playerClass, playerClass end
        C_SpecializationInfo={GetSpecialization=function() return specIndex end}
    """)
    engine = (SRC.parent.parent / "PrecombatEngine.lua").read_text(encoding="utf-8")
    recovery = engine[engine.index("function PrecombatEngine.IsRecoveryEnabled("):]
    recovery = recovery[:recovery.index("\nfunction PrecombatEngine.AddRecoveryItems")]
    # The real Stealth Reminder table and spec matcher the runtime uses, so the options gate
    # is tested against the same rule that decides whether the reminder is offered.
    stealth_table = engine[engine.index("local STEALTH_REMINDER = {"):]
    stealth_table = stealth_table[:stealth_table.index("\nlocal function PreparationMatches")]
    matcher = engine[engine.index("local function StealthSpecMatches("):]
    matcher = matcher[:matcher.index("PrecombatEngine.StealthSpecMatches = StealthSpecMatches")]
    matcher += "PrecombatEngine.StealthSpecMatches = StealthSpecMatches\n"
    lua.execute('PrecombatEngine=LibStub("JustAC-PrecombatEngine")\n' + recovery
                + "\n" + stealth_table + "\n" + matcher)
    build = lua.execute(helpers + "\nreturn function(forever)\n" + block + "\nreturn result\nend")
    for forever in (True, False):
        lua.globals().forever = forever
        tab = build(forever)
        a = tab.args
        assert tab.name == "Preparation"
        assert a.pbEnabled.order < a.recoveryGroup.order < a.buffsGroup.order < a.readinessGroup.order
        for group in (a.recoveryGroup, a.buffsGroup, a.readinessGroup):
            assert group.type == "group" and group.inline is True
        r, b = a.recoveryGroup.args, a.buffsGroup.args
        assert r.topoffHeal.order < r.topoffThreshold.order < r.healthRecovery.order < r.manaRecovery.order < r.recoveryManaThreshold.order, \
            "Mana Recovery Items sits above the Mana Recovery Below dial it unlocks"
        for control in (r.topoffHeal, r.topoffThreshold, r.healthRecovery, r.manaRecovery, r.recoveryManaThreshold):
            assert control.width == "full", "recovery controls must have aligned full-width rows"
        for _, control in b.items():
            assert control.width == "double", "buff selectors must use consistent readable widths"
        assert b.food.name == "Food Buff" and r.manaRecovery.name == "Mana Recovery Items"
        assert r.topoffThreshold.get() == 70 and r.recoveryManaThreshold.get() == 60
        assert r.manaRecovery.get() == "off" and r.healthRecovery.get() == "off"
        assert b.food.get() == ("auto" if forever else "haste")
        assert lua.eval("addon.db.profile.precombatBuffs.categories.food") == "haste"
        assert r.manaRecovery.hidden() is (not forever)
        assert r.healthRecovery.hidden() is (not forever)
        assert r.recoveryManaThreshold.hidden() is (not forever)
        assert b.xp.hidden() is forever, "XP reminder: Retail only, Forever has no XP items"
        assert b.augmentRune.hidden() is forever and b.scroll.hidden() is (not forever)
        assert r.recoveryManaThreshold.disabled() is True
        r.manaRecovery.set(None, "auto")
        assert r.recoveryManaThreshold.disabled() is False
        assert r.healthRecovery.get() == "off", "mana toggle must not change health recovery"
        r.manaRecovery.set(None, "off")
        lua.execute("""
            LibStub("JustAC-PrecombatEngine").GetRecoveryHeals=function() return {635,19750} end
            C_Spell={GetSpellName=function(id) return "Heal "..id end}
        """)
        choices = r.healthRecovery["values"]()
        assert choices[635] == "Heal 635" and choices[19750] == "Heal 19750"
        assert choices.auto == "Auto (Heal 635)" and choices[633] is None
        r.healthRecovery.set(None, 19750)
        assert r.healthRecovery.get() == 19750
        r.healthRecovery.set(None, "items")
        assert r.healthRecovery.get() == "items" and r.manaRecovery.get() == "off"
        r.healthRecovery.set(None, "auto")
        assert r.healthRecovery.get() == "auto"
        r.healthRecovery.set(None, "off")
        stealth = a.readinessGroup.args.stealthReminder
        g = lua.globals()
        g.playerClass, g.specIndex, g.tree = "ROGUE", 1, None
        assert not a.readinessGroup.hidden() and not stealth.hidden()
        lua.execute('savedRogue=LibStub("JustAC-PrecombatEngine").STEALTH_REMINDER.ROGUE;'
                    'LibStub("JustAC-PrecombatEngine").STEALTH_REMINDER.ROGUE=nil')
        assert a.readinessGroup.hidden() is True, "no empty readiness group for unsupported classes"
        assert stealth.hidden() is True
        lua.execute('LibStub("JustAC-PrecombatEngine").STEALTH_REMINDER.ROGUE=savedRogue')
        # Druid: Prowl is Feral only. Retail keys on spec index 2; WoW Forever keys on the
        # character's talent tree, whatever form list is followed or spec index is reported.
        g.playerClass = "DRUID"
        cases = ([(1, "feral", True), (None, "feral", True), (1, "feral_caster", False),
                  (2, "balance", False), (1, None, False)] if forever else
                 [(2, None, True), (1, "feral", False), (3, None, False)])
        for spec, tree, shown in cases:
            g.specIndex, g.tree = spec, tree
            assert stealth.hidden() is (not shown), \
                f"Stealth Reminder for a druid (forever={forever}, spec={spec}, tree={tree}) shown={shown}"
            assert a.readinessGroup.hidden() is (not shown)
        g.playerClass, g.specIndex, g.tree = "ROGUE", 1, None
    print("preparation layout: both clients, ordering, labels, saved settings and Recovery Off passed")


def check_cdm_buttons():
    lua = LuaRuntime()
    lua.execute("""
local libs = {}
LibStub = setmetatable({
    NewLibrary = function(_, name) libs[name] = {}; return libs[name] end
}, { __call = function(_, name) return libs[name] end })
local L = setmetatable({}, { __index = function(_, key) return key end })
libs["AceLocale-3.0"] = { GetLocale = function() return L end }
libs["JustAC-OptionsWidgets"] = {
    toggle = function(_, _, opts) return opts end,
    select = function(_, _, opts) return opts end,
    spellDesc = function(key) return key end,
    soundControl = function() end,
    resetButton = function() return {}, {} end,
    NotifyChange = function() end,
}
libs["JustAC-OptionsSpellSearch"] = { SpecHeader = function(text) return text end }
function SetAdvisor(state, candidates, added)
    if state == nil then libs["JustAC-CdmAdvisor"] = nil; return end
    libs["JustAC-CdmAdvisor"] = {
        Status = function()
            local can = {}
            for i = 1, candidates do can[i] = { id = i, name = "Aura" } end
            return state, can, {}, added
        end,
    }
end
""")
    tracker = (SRC.parent.parent / "MaintenanceTracker.lua").read_text(encoding="utf-8")
    start = tracker.index("function MaintenanceTracker.SetCooldownManagerEnabled(on)")
    end = tracker.index("\nend", start) + len("\nend")
    lua.execute("""
MaintenanceTracker = {}
combat, cvar, acceptWrite, settingsWrites, rawWrites = false, false, true, 0, 0
function InCombatLockdown() return combat end
function GetCVarBool() return cvar end
C_CVar = {
    GetCVarBool = GetCVarBool,
    SetCVar = function(_, value)
        rawWrites = rawWrites + 1
        if acceptWrite then cvar = value == "1"; return true end
        return false
    end,
}
Settings = {
    GetSetting = function() return {} end,
    SetValue = function(_, value)
        settingsWrites = settingsWrites + 1
        if acceptWrite then cvar = value end
    end,
}
MaintenanceTracker.ApplyViewerVisibility = function() end
LibStub:NewLibrary("JustAC-MaintenanceTracker")
""")
    lua.execute(tracker[start:end])
    lua.execute("""
local mt = LibStub("JustAC-MaintenanceTracker")
mt.SetCooldownManagerEnabled = MaintenanceTracker.SetCooldownManagerEnabled
mt.ApplyViewerVisibility = MaintenanceTracker.ApplyViewerVisibility
addon = { db = { profile = {}, char = {} }, Print = function(_, text) message = text end }
""")
    lua.execute((SRC.parent / "General.lua").read_text(encoding="utf-8"))
    # No SpellDB here, so this is Retail: the switch and hides sit in General's Cooldown
    # Manager box (the same box on both clients).
    general = lua.eval(
        'LibStub("JustAC-OptionsGeneral").CreateTabArgs(addon).args'
    )
    options = general.cdmGroup.args
    if general.cooldownManagerEnable is not None or general.hideCdmEssential is not None:
        bad_paths = ["General: the switch and hides moved into the Cooldown Manager box"]
    else:
        bad_paths = []
    # The aura-tracking buttons: a WoW Forever box General mounts beside it (Options/Forever.lua).
    lua.execute((SRC.parent / "Forever.lua").read_text(encoding="utf-8"))
    buttons = lua.eval(
        'LibStub("JustAC-OptionsForever").CreateTrackGroup(addon, 19.52).args'
    )
    cases = [
        ("ok", 1, 1, False, False),
        ("ok", 0, 0, True, True),
        ("nolayout", 1, 0, False, True),
        ("disabled", 0, 0, True, True),
        ("unavailable", 0, 0, True, True),
        ("unreadable", 0, 0, True, True),
        (None, 0, 0, True, True),
    ]
    bad = bad_paths
    for state, candidates, added, add_disabled, remove_disabled in cases:
        lua.globals().SetAdvisor(state, candidates, added)
        if buttons.cdmTrackAdd.disabled() != add_disabled:
            bad.append(f"CDM add availability: {state}, candidates={candidates}")
        if buttons.cdmTrackRemove.disabled() != remove_disabled:
            bad.append(f"CDM remove availability: {state}, added={added}")
    toggle = options.cooldownManagerEnable
    toggle.set(None, True)
    assert toggle.get() is True and lua.eval("addon.db.profile.cooldownManagerEnable") is True
    assert lua.globals().settingsWrites == 1 and lua.globals().rawWrites == 0
    lua.execute("cvar = false; acceptWrite = false")
    toggle.set(None, True)
    assert toggle.get() is False, "failed write must not leave a checked toggle"
    assert lua.globals().message == "Cooldown Manager enable failed", "refusal is reported"
    lua.execute("combat = true; acceptWrite = true; message = nil")
    toggle.set(None, True)
    assert lua.globals().message == "Cooldown Manager combat warning"
    assert lua.globals().settingsWrites == 2, "combat never attempts a write"
    lua.execute("combat = false; Settings = nil")
    toggle.set(None, True)
    assert toggle.get() is True and lua.globals().rawWrites == 1
    toggle.set(None, False)
    assert toggle.get() is False and lua.eval("addon.db.profile.cooldownManagerEnable") is False
    lua.execute("acceptWrite = false; message = nil")
    toggle.set(None, True)
    assert toggle.get() is False and lua.eval("addon.db.profile.cooldownManagerEnable") is False
    assert lua.globals().message is not None, "raw SetCVar false return is not success"
    # The hide toggles follow the game setting the tick reads, not the profile flag.
    lua.execute("cvar = true; addon.db.profile.cooldownManagerEnable = false")
    hides = ("hideCdmHeader", "hideCdmEssential", "hideCdmUtility", "hideCdmTrackedBuff", "hideCdmTrackedBar")
    assert all(options[k].hidden() is False for k in hides), "CVar on, flag off: hide toggles shown"
    lua.execute("cvar = false; addon.db.profile.cooldownManagerEnable = true")
    assert all(options[k].hidden() is True for k in hides), "CVar off, flag on: hide toggles hidden"
    return bad


def check_retail_only_rows():
    """Source checks for the Retail-only rows hidden outside ApplyForeverUnused."""
    bad = []
    profiles = (SRC.parent / "Profiles.lua").read_text(encoding="utf-8")
    if "foreverNote" in profiles:
        bad.append("Profiles: the Forever note row is gone, the group is hidden instead")
    queue = (SRC.parent / "CustomQueue.lua").read_text(encoding="utf-8")
    if "refreshFromRotation" in queue or "resetHeader" in queue:
        bad.append("DPS Queue: Refresh from Rotation and its divider are retired")
    if "SnapshotRotation(addon, specKey)" not in queue:
        bad.append("DPS Queue: the empty-list backfill still seeds from SnapshotRotation")
    plist = (SRC.parent / "PriorityList.lua").read_text(encoding="utf-8")
    if "SetAlpha(unused" in plist or 'not (noPick and key == "blizzard")' not in plist:
        bad.append("Priority list: the Blizzard tab is hidden on Forever, not greyed")
    if plist.count("AnchorTabs(") < 3:
        bad.append("Priority list: the tab strip re-chains after tabs hide")
    return bad


def check_client_text():
    """Text that differs by client: the Sustain description names no tank buff on WoW
    Forever, and class-keyed list headers there carry no spec suffix."""
    bad = []
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        L = setmetatable({}, {__index=function(_, key) return key end})
        forever, hasTankBuff = false, true
        BAPI = {IsForever=function() return forever end}
        LibStub = function(name)
            if name == "JustAC-BlizzardAPI" then return BAPI end
            if name == "JustAC-RotationImport" then return RI end
        end
        function HasMaintenanceDefensive() return hasTankBuff end
    """)
    source = (SRC.parent / "Defensives.lua").read_text(encoding="utf-8")
    start = source.index("                    maintenanceInfo = {")
    end = source.index("\n                    },", start)
    info = lua.execute("local result = {" + source[start:end] + "\n}\n}\nreturn result.maintenanceInfo")
    lua.execute("forever, hasTankBuff = true, false")
    if info.name() != "Sustain Forever desc":
        bad.append("Forever Sustain description: %r" % info.name())
    lua.execute("forever, hasTankBuff = false, true")
    if info.name() != "Sustain desc":
        bad.append("Retail tank Sustain description: %r" % info.name())
    lua.execute("hasTankBuff = false")
    if not info.name().startswith("Sustain desc\n\n"):
        bad.append("Retail non-tank Sustain description keeps its tank-only caveat")

    search = (SRC.parent / "SpellSearch.lua").read_text(encoding="utf-8")
    start = search.index("function SpellSearch.SpecHeader(")
    end = search.index("\nend\n", start) + len("\nend\n")
    lua.execute("""
        SpellSearch = {}
        SpellDB = {IsForever=function() return forever end}
        RAID_CLASS_COLORS = {DRUID={colorStr="ffff7c0a"}}
        function UnitClass() return "Druid", "DRUID" end
        specIndex, chosenTree = 1, nil
        C_SpecializationInfo = {
            GetSpecialization=function() return specIndex end,
            GetSpecializationInfo=function(i) return i, (i == 1 and "Druid" or "Feral") end,
        }
        RI = {GetChosenTree=function() return chosenTree end, FollowingTreeName=function() return "Feral" end}
    """ + search[start:end])
    head = "|cffff7c0aDruid|r Priority"
    for forever, spec, scoped, tree, want in (
            (True, 1, False, None, head),                 # class-keyed list on Forever: no suffix
            (True, None, False, None, head),              # no spec index: no "(?)" either
            (True, None, True, "feral", head + " (Feral)"),  # custom list names the chosen tree
            (True, None, True, None, head),               # automatic Play Style: class-wide
            (True, 1, True, "feral", head + " (Feral)"),  # the spec call names the class there
            (True, 1, True, None, head),                  # ...so it never becomes the suffix
            (False, 2, True, None, head + " (Feral)"),    # Retail keeps its spec name
            (False, 2, False, None, head + " (Feral)"),   # Retail keeps the spec suffix
            (False, None, False, None, head + " (?)")):
        lua.globals().forever, lua.globals().specIndex = forever, spec
        lua.globals().chosenTree = tree
        got = lua.eval("SpellSearch.SpecHeader('Priority', %s)()" % ("true" if scoped else "false"))
        if got != want:
            bad.append("SpecHeader forever=%s spec=%s scoped=%s: %r" % (forever, spec, scoped, got))
    return bad


def check_defensive_general_layout():
    """Group Heal Suggestions, its status line and the alert setup sit in the Help Your
    Group box after its list, not in Sustain; the reset tooltip names what it leaves."""
    source = (SRC.parent / "Defensives.lua").read_text(encoding="utf-8")
    box = source[source.index("            groupHelpGroup = {"):source.index("            sustainGroup = {")]
    sustain = source[source.index("            sustainGroup = {"):source.index("    tab.args.general.args.resetHeader")]
    bad = []
    if 'SpellLists.Args(addon, "grouphelp", 1, {' not in box:
        bad.append("Help Your Group: list first, group heal rows passed in after it")
    orders = []
    for key in ("groupHeals = {", "groupHealsStatus = {", "managedAlert = {"):
        if key not in box or key in sustain:
            bad.append("%s belongs in Help Your Group, not Sustain" % key)
            continue
        row = box[box.index(key):]
        orders.append(float(row[row.index("order = ") + 8:].split(",", 1)[0]))
    if orders and not (orders == sorted(orders) and orders[0] >= 2):
        bad.append("group heal rows follow the list (orders 2+) in toggle, status, alert order: %r" % orders)
    enus = (SRC.parent.parent / "Locales" / "enUS.lua").read_text(encoding="utf-8")
    reset = enus[enus.index('L["Reset Defensives desc"]'):].splitlines()[0]
    if "Group Heal Suggestions" not in reset or "lists" not in reset:
        bad.append("Defensive reset tooltip names the lists and Group Heal Suggestions it leaves")
    return bad


def check_profile_confirms():
    """Reset Profile and Copy From ask first, through copies: the AceDBOptions entries are
    shared by every addon's panel and must stay untouched; Delete keeps its own question."""
    src = SRC.read_text(encoding="utf-8")
    block = src[src.index("        local localArgs = {}"):src.index("        -- Add per-spec profile switching")]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
reset = { order = 10, type = "execute", name = "Reset Profile", desc = "reset_sub", func = "Reset" }
copyfrom = { order = 60, type = "select", name = "Copy From", desc = "copy_desc", get = false,
    set = "CopyProfile", values = "ListProfiles", disabled = "HasNoProfiles", arg = "nocurrent" }
delete = { order = 80, type = "select", name = "Delete", confirm = true, confirmText = "sure?" }
sharedArgs = { reset = reset, copyfrom = copyfrom, delete = delete }
addon = { optionsTable = { args = { profiles = { args = sharedArgs } } } }
""")
    lua.execute(block + "\nprofilesArgs = localArgs")
    a = lua.eval("profilesArgs")
    bad = []
    for key, name in (("reset", "Reset Profile"), ("copyfrom", "Copy From")):
        entry = a[key]
        if entry.confirm is not True or entry.confirmText is not None:
            bad.append("%s asks first, with AceConfig's name and desc question" % key)
        if entry.name != name or entry.order != lua.eval(key).order:
            bad.append("%s keeps its localized name and place" % key)
        if not lua.eval("%s.confirm == nil and sharedArgs.%s == %s and profilesArgs.%s ~= %s"
                        % (key, key, key, key, key)):
            bad.append("%s: the shared AceDBOptions entry is left untouched" % key)
    if not lua.eval('profilesArgs.copyfrom.set == "CopyProfile" and profilesArgs.copyfrom.values == "ListProfiles"'
                    ' and profilesArgs.copyfrom.get == false'):
        bad.append("copyfrom keeps its handler set, values and empty get")
    if a.reset.func != "Reset":
        bad.append("reset keeps its handler func")
    if not lua.eval("profilesArgs.delete == delete"):
        bad.append("delete is passed through as it was")
    return bad


def check_panel_height():
    """The panel opens taller than the old 550 so heavier pages show their lower boxes,
    capped at 680 and kept 60 units inside the screen; 640 when the screen is unknown.
    A pause toggle redraws an open panel, which names the paused queue on General."""
    src = SRC.read_text(encoding="utf-8")
    block = src[src.index("    local screenHeight = UIParent"):src.index("    local blizFrame = AceConfigDialog")]
    bad = []
    for height, want in (("1080", 680), ("768", 680), ("668.5", 608), ("nil", 640), ("0", 640)):
        lua = LuaRuntime(unpack_returned_tuples=True)
        lua.execute("""
            size = nil
            AceConfigDialog = {SetDefaultSize = function(_, app, w, h) size = {app, w, h} end}
            screen = %s
            UIParent = {GetHeight = function() return screen end}
        """ % height)
        lua.execute(block)
        got = lua.eval("size")
        if got[1] != "JustAssistedCombat" or got[2] != 800 or got[3] != want:
            bad.append("panel size at screen %s: %s x %s, want 800 x %s" % (height, got[2], got[3], want))
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("UIParent = nil; AceConfigDialog = {SetDefaultSize = function(_, _, _, h) size = h end}")
    lua.execute(block)
    if lua.eval("size") != 640:
        bad.append("panel size without UIParent: 640")
    toggle = src[src.index('    if command == "toggle" then'):src.index('    elseif command == "debug" then')]
    if 'NotifyChange("JustAssistedCombat")' not in toggle:
        bad.append("/jac toggle redraws an open panel (General names a paused queue)")
    return bad


def main():
    check_preparation_layout()
    src = SRC.read_text(encoding="utf-8")
    block = src[src.index("local FOREVER_UNUSED"):src.index("-- Refresh all dynamic options lists")]
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
L = setmetatable({}, {__index = function(_, k) return k end})
Options = {}
hasPick = false
local B = { HasGamePick = function() return hasPick end }
LibStub = function(name) if name == "JustAC-BlizzardAPI" then return B end end
""")
    lua.execute(block + "\n_G.Apply = ApplyForeverUnused")
    lua.execute("""
addon = { db = { profile = {} }, optionsTable = { args = {
  general = { args = { disableBlizzardHighlight = { type = "toggle", desc = "d" } } },
  offensive = { args = {
    gapClosers = { args = { spellListGroup = { args = { gapRestore = { type = "execute", desc = "r" } } } } } } },
  defensives = { args = { general = { args = { sustainGroup = { args = {
    showMaintenanceSlot = { type = "toggle", desc = function() return "ms" end } } } } } } },
  profiles = { args = { specSwitching = { type = "group", args = {} } } } } } }
Apply(addon)
Apply(addon)
unresolvedAfterFull = #Options.foreverUnresolved
partial = { db = { profile = {} }, optionsTable = { args = {
  general = { args = { disableBlizzardHighlight = { type = "toggle", desc = "d" } } } } } }
Apply(partial)
unresolvedAfterPartial = #Options.foreverUnresolved
hasPick = true
Options.foreverUnresolved = nil
retail = { db = { profile = {} }, optionsTable = { args = {
  general = { args = { disableBlizzardHighlight = { type = "toggle", desc = "d" } } } } } }
Apply(retail)
""")
    o = lua.eval("addon.optionsTable.args")
    highlight = o.general.args.disableBlizzardHighlight
    mitigation = o.defensives.args.general.args.sustainGroup.args.showMaintenanceSlot
    spec_switching = o.profiles.args.specSwitching
    checks = [
        (highlight.hidden is True, "highlight toggle hidden"),
        (highlight.disabled is None and highlight.desc == "d", "hidden, not greyed: desc untouched"),
        (mitigation.hidden is True and mitigation.disabled is None,
         "tank mitigation buff toggle hidden: no tank buff data there"),
        (mitigation.desc() == "ms", "function desc left as it was"),
        (o.offensive.args.gapClosers.args.spellListGroup.args.gapRestore.hidden is None,
         "gap-closer Restore Defaults stays: Forever has gap-closer defaults"),
        (spec_switching.hidden is True and spec_switching.disabled is None,
         "whole Spec-Based Switching group hidden"),
        (lua.eval("unresolvedAfterFull") == 0, "every listed path resolved and recorded"),
        (lua.eval("unresolvedAfterPartial") == 2, "paths missing from the table are recorded"),
        (lua.eval("partial.optionsTable.args.general.args.disableBlizzardHighlight.hidden") is True,
         "a partial table still hides what it has"),
        (lua.eval("retail.optionsTable.args.general.args.disableBlizzardHighlight.hidden") is None,
         "retail (game pick present): untouched"),
        (lua.eval("Options.foreverUnresolved") is None, "retail: no unresolved list written"),
    ]
    bad = [why for ok, why in checks if not ok]
    bad.extend(check_retail_only_rows())
    bad.extend(check_cdm_buttons())
    bad.extend(check_client_text())
    bad.extend(check_defensive_general_layout())
    bad.extend(check_profile_confirms())
    bad.extend(check_panel_height())
    for why in bad:
        print("  FAIL", why)
    print("forever options: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
