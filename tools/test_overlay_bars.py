# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Health, pet and resource bars on the standard queue and the nameplate overlay.

Loads the real UI/UIHealthBar.lua and UI/UINameplateOverlay.lua against stub frames:

- a recreated secondary resource bar gets its dividers back;
- a pet bar with no pet behind it stays hidden through a defensive-count resize, hides for a
  pet unit that lingers while mounted, and returns without a pet event;
- the overlay's bars come back when the defensive queue empties and refills to the same count;
- one suggestion pads the overlay's defensive row with empty slots up to Max Icons, and the bars
  keep the full row's width, as on the Main Queue;
- reversed anchor with defensives off still moves the elite badge and raid marker;
- the nameplate CVars the overlay forces are restored to the player's values after a reload.

Run: python tools/test_overlay_bars.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
now = 100
function GetTime() return now end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end

-- Stub widgets: real shown state, points and scale; every other method is a no-op.
local FIELDS = { UnitFrame=true, HealthBarsContainer=true, AurasFrame=true,
    CrowdControlListFrame=true, LossOfControlFrame=true, BuffListFrame=true,
    ClassificationFrame=true, RaidTargetFrame=true, FlashFrame=true, NormalTexture=true,
    Health=true, PlayerLevelDiffFrame=true }
local Methods = {}
local WidgetMT = {}
function NewWidget(kind, parent)
    return setmetatable({ _type = kind or "Frame", _shown = true, _points = {}, _scale = 1,
        _parent = parent }, WidgetMT)
end
WidgetMT.__index = function(_, key)
    local method = Methods[key]
    if method then return method end
    if type(key) == "string" and key:match("^%u") and not FIELDS[key] then
        return function() end
    end
    return nil
end
function Methods:Show() self._shown = true end
function Methods:Hide() self._shown = false end
function Methods:SetShown(v) self._shown = v and true or false end
function Methods:IsShown() return self._shown end
function Methods:IsVisible() return self._shown end
function Methods:GetObjectType() return self._type end
function Methods:CreateTexture() return NewWidget("Texture", self) end
function Methods:CreateAnimationGroup() return NewWidget("AnimationGroup", self) end
function Methods:CreateAnimation() return NewWidget("Animation", self) end
function Methods:GetWidth() return 100 end
function Methods:GetHeight() return 6 end
function Methods:GetScale() return self._scale end
function Methods:SetScale(s) self._scale = s end
function Methods:SetSize(w, h) self._w, self._h = w, h end
function Methods:SetAlpha(a) self._alpha = a end
function Methods:GetEffectiveScale() return 1 end
function Methods:ClearAllPoints() self._points = {} end
function Methods:SetPoint(...) self._points[#self._points + 1] = { ... } end

frames = {}
function CreateFrame(kind, _, parent)
    local f = NewWidget(kind, parent)
    frames[#frames + 1] = f
    return f
end
UIParent = NewWidget("Frame")

-- Module registry: real modules register themselves, the rest are permissive stubs.
local libs = {}
LibStub = setmetatable({}, { __call = function(_, name) return libs[name] end })
function LibStub:NewLibrary(name) libs[name] = {} return libs[name] end
local function Permissive(t)
    return setmetatable(t, { __index = function() return function() end end })
end
pet = { exists = false, live = false }
libs["JustAC-BlizzardAPI"] = {
    IsSecretValue = function() return false end,
    HasActionablePet = function() return pet.exists and pet.live end,
}
libs["JustAC-SpellDB"] = Permissive({ ClassHasPetDefaults = function() return true end })
libs["JustAC-UIAnimations"] = Permissive({})
-- As the real renderer: a drawn icon carries its id, a hidden one does not. `undrawable` ids
-- model an icon the client has not loaded yet (ShowDefensiveIcon bails out).
undrawable = {}
libs["JustAC-UIRenderer"] = Permissive({
    ShowDefensiveIcon = function(_, id, _, icon) icon.currentID = (not undrawable[id]) and id or nil end,
    HideDefensiveIcon = function(icon) icon.currentID = nil end,
})
libs["JustAC-UISootheCue"] = Permissive({})
libs["JustAC-UIFrameFactory"] = Permissive({
    COOLDOWN_UPDATE_INTERVAL = 0.1,
    CreateBaseIcon = function(parent)
        local b = CreateFrame("Button", nil, parent)
        for _, key in ipairs({ "FlashFrame", "cooldownContainer", "cooldown", "chargeCooldown",
                "borderFrame", "hotkeyFrame" }) do
            b[key] = NewWidget("Frame", b)
        end
        return b
    end,
    CreateAuraSubIcon = function(parent) return NewWidget("Frame", parent) end,
})

Enum = { PowerType = { Mana = 0, Rage = 1, Focus = 2, Energy = 3, ComboPoints = 4, Runes = 5,
    RunicPower = 6, SoulShards = 7, LunarPower = 8, HolyPower = 9, Maelstrom = 11, Chi = 12,
    Insanity = 13, ArcaneCharges = 16, Fury = 17, Pain = 18, Essence = 19 } }
function UnitClass() return "Rogue", "ROGUE" end
function UnitExists(unit) if unit == "pet" then return pet.exists end return true end
function UnitIsDead() return false end
function UnitHealth() return 50 end
function UnitHealthMax() return 100 end
function UnitPower() return 3 end
function UnitPowerMax(_, powerType) if powerType == 4 then return 5 end return 100 end
function UnitPowerType() return 3 end
function UnitCanAttack() return true end
function UnitAffectingCombat() return false end
function InCombatLockdown() return false end
C_Timer = { After = function() end }
function CreateColor(r, g, b, a) return { r = r, g = g, b = b, a = a } end

cvars = {}
cvarWritesFail = false     -- a refused write throws
cvarWritesIgnored = false  -- a refused write returns without changing the value
cvarWrites = 0
function GetCVar(name) return cvars[name] end
function SetCVar(name, value)
    cvarWrites = cvarWrites + 1
    if cvarWritesFail then error("restricted") end
    if cvarWritesIgnored then return end
    cvars[name] = value
end

-- One enemy nameplate carrying the Blizzard frames the overlay moves.
function NewNameplate()
    local plate = NewWidget("Frame")
    local uf = NewWidget("Frame", plate)
    plate.UnitFrame = uf
    uf.HealthBarsContainer = NewWidget("Frame", uf)
    uf.HealthBarsContainer.healthBar = NewWidget("StatusBar", uf)
    uf.AurasFrame = NewWidget("Frame", uf)
    uf.AurasFrame.CrowdControlListFrame = NewWidget("Frame", uf)
    uf.AurasFrame.LossOfControlFrame = NewWidget("Frame", uf)
    uf.AurasFrame.BuffListFrame = NewWidget("Frame", uf)
    uf.ClassificationFrame = NewWidget("Frame", uf)
    uf.RaidTargetFrame = NewWidget("Frame", uf)
    return plate
end
nameplate = NewNameplate()
C_NamePlate = { GetNamePlateForUnit = function() return nameplate end }

function NewAddon(profile, account, char)
    return {
        db = { profile = profile, global = account, char = char },
        mainFrame = NewWidget("Frame"),
        GetProfile = function(self) return self.db.profile end,
        ForceUpdateAll = function() end,
    }
end
"""


def runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.globals().HEALTH_SRC = (ROOT / "UI" / "UIHealthBar.lua").read_text(encoding="utf-8")
    lua.globals().OVERLAY_SRC = (ROOT / "UI" / "UINameplateOverlay.lua").read_text(encoding="utf-8")
    lua.execute("""
        function LoadHealth() assert(loadstring(HEALTH_SRC, "UIHealthBar.lua"))() end
        function LoadOverlay() assert(loadstring(OVERLAY_SRC, "UINameplateOverlay.lua"))() end
        loadstring = loadstring or load
        LoadHealth()
        H = LibStub("JustAC-UIHealthBar")
    """)
    return lua


def test_secondary_segments():
    lua = runtime()
    lua.execute("""
        local addon = NewAddon({ defensives = { enabled = true, showHealthBar = true,
            showPowerBar = true, maxIcons = 3 } })
        H.CreateHealthBar(addon)
        local function Secondary()
            local found
            for _, f in ipairs(frames) do
                if f.powerType == Enum.PowerType.ComboPoints and f._parent == addon.mainFrame then
                    found = f
                end
            end
            return found
        end
        H.CreatePowerBar(addon)
        local first = Secondary()
        assert(first and first.segmentCount == 5 and #first.segments == 4, "first build is segmented")
        H.UpdatePowerSize(addon)
        local second = Secondary()
        assert(second ~= first, "the bar was recreated")
        assert(second.segmentCount == 5 and #second.segments == 4,
            "a recreated bar gets its dividers although the cached count did not change")
        local built = second.segments
        H.UpdatePowerColor(addon)
        assert(second.segments == built and #built == 4, "an unchanged count does not rebuild")
    """)
    print("Resource bar: a recreated point bar keeps its dividers")


def test_pet_bar():
    lua = runtime()
    lua.execute("""
        local addon = NewAddon({ defensives = { enabled = true, showHealthBar = true,
            showPetHealthBar = true, showPowerBar = true, maxIcons = 3 } })
        H.CreateHealthBar(addon)
        pet.exists, pet.live = true, true
        local bar = H.CreatePetHealthBar(addon)
        assert(bar and bar:IsShown(), "a live pet shows the bar")

        -- No pet: a defensive-count resize must not bring the bar back.
        pet.exists, pet.live = false, false
        H.UpdatePetVisibility(addon)
        assert(not bar:IsShown(), "no pet hides the bar")
        H.ResizePetToCount(addon, 0)
        assert(not bar:IsShown(), "count 0 resize keeps a petless bar hidden")
        H.ResizePetToCount(addon, 3)
        assert(not bar:IsShown(), "count 3 resize keeps a petless bar hidden")

        -- A live pet is still resized and shown.
        pet.exists, pet.live = true, true
        H.UpdatePetVisibility(addon)
        H.ResizePetToCount(addon, 2)
        assert(bar:IsShown(), "a live pet keeps its bar through a resize")

        -- Pet unit lingers while mounted: not live, so the bar hides.
        pet.live = false
        H.UpdatePetVisibility(addon)
        assert(not bar:IsShown(), "a lingering pet unit does not show the bar")
        now = now + 1
        H.UpdatePet(addon)
        assert(not bar:IsShown(), "still mounted: stays hidden")
        -- Dismounted with no pet event: the periodic update brings it back.
        pet.live = true
        now = now + 1
        H.UpdatePet(addon)
        assert(bar:IsShown(), "the bar returns once the pet is live again")

        -- Hidden on purpose (disabled mode): the periodic update leaves it alone.
        pet.live = false
        H.UpdatePetVisibility(addon)
        H.HidePet()
        pet.live = true
        now = now + 1
        H.UpdatePet(addon)
        assert(not bar:IsShown(), "HidePet is not undone by the periodic update")

        -- Detached cluster: an empty cluster hides the bar, and the periodic update
        -- does not bring it back over the empty spot.
        H.DestroyPet()
        local detached = NewAddon({ defensives = { enabled = true, detached = true,
            showHealthBar = true, showPetHealthBar = true, maxIcons = 3 } })
        detached.defensiveFrame = NewWidget("Frame")
        pet.exists, pet.live = true, false
        local dbar = H.CreatePetHealthBar(detached)
        assert(dbar and not dbar:IsShown(), "mounted: the detached pet bar starts hidden")
        H.ResizePetToCount(detached, 0)
        pet.live = true
        now = now + 1
        H.UpdatePet(detached)
        assert(not dbar:IsShown(), "an empty detached cluster keeps the bar hidden after dismounting")
        H.ResizePetToCount(detached, 2)
        assert(dbar:IsShown(), "the bar returns with the cluster")
        pet.live = false
        H.UpdatePetVisibility(detached)
        pet.live = true
        now = now + 1
        H.UpdatePet(detached)
        assert(dbar:IsShown(), "with icons in the cluster the periodic update still brings it back")
    """)
    print("Pet bar: hidden without a live pet, back when the pet is")


OVERLAY_SETUP = """
    LoadOverlay()
    O = LibStub("JustAC-UINameplateOverlay")
    function OverlayHealthBar(from)
        for i = from + 1, #frames do
            if frames[i]._type == "StatusBar" then return frames[i] end
        end
    end
"""


def test_overlay_bars_return():
    lua = runtime()
    lua.execute(OVERLAY_SETUP + """
        local addon = NewAddon({ displayMode = "overlay", nameplateOverlay = { showDefensives = true,
            showHealthBar = true, maxDefensiveIcons = 3, maxIcons = 3, expansion = "out" } }, {})
        local before = #frames
        O.Create(addon)
        local bar = OverlayHealthBar(before)
        local enrage = nameplate.UnitFrame.AurasFrame.BuffListFrame
        local queue = { { spellID = 1 }, { spellID = 2 }, { spellID = 3 } }
        assert(bar and not bar:IsShown(), "bars start hidden")
        O.RenderDefensives(addon, queue)
        assert(bar:IsShown(), "three defensives show the health bar")
        assert(enrage._scale ~= 1, "the enrage indicator joined the defensive row")
        O.HideDefensiveIcons(addon)   -- as DefensiveEngine calls it
        assert(not bar:IsShown(), "an empty queue hides the bar")
        assert(enrage._scale == 1, "the enrage indicator went back with the row hidden")
        O.RenderDefensives(addon, queue)
        assert(bar:IsShown(), "the same count again brings the bar back")
        assert(enrage._scale ~= 1, "and the enrage indicator with it")
    """)
    print("Overlay: bars return when the defensive queue refills to the same count")


def test_overlay_empty_slots():
    lua = runtime()
    lua.execute(OVERLAY_SETUP + """
        local addon = NewAddon({ displayMode = "overlay", nameplateOverlay = { showDefensives = true,
            showHealthBar = true, maxDefensiveIcons = 3, maxIcons = 3, expansion = "out" } }, {})
        local before = #frames
        O.Create(addon)
        local bar = OverlayHealthBar(before)
        local R = LibStub("JustAC-UIRenderer")
        local kept = {}
        R.HideDefensiveIcon = function(icon, keepSlot) kept[#kept + 1] = keepSlot and true or false end
        O.RenderDefensives(addon, { { spellID = 1 }, { spellID = 2 }, { spellID = 3 } })
        local full = bar._w
        assert(full and full > 0, "a full row sizes the bar")
        O.HideDefensiveIcons(addon)
        kept = {}
        O.RenderDefensives(addon, { { spellID = 1 } })
        assert(bar:IsShown() and bar._w == full, "one suggestion keeps the full row's width: " .. tostring(bar._w))
        assert(#kept == 2 and kept[1] and kept[2], "the two empty slots stay as placeholders")
        kept = {}
        O.RenderDefensives(addon, {})
        assert(#kept == 3 and not kept[1] and not kept[2] and not kept[3], "nothing suggested: no placeholders")
        -- An entry whose icon cannot be drawn yet is not a suggestion on screen.
        undrawable[9] = true
        kept = {}
        O.RenderDefensives(addon, { { spellID = 9 } })
        assert(#kept == 3 and not kept[1] and not kept[2] and not kept[3], "undrawable entry: no placeholders")
        assert(not bar:IsShown(), "undrawable entry: no bars around an empty row")
        kept = {}
        O.RenderDefensives(addon, { { spellID = 9 }, { spellID = 2 } })
        assert(#kept == 2 and kept[1] and kept[2], "one drawn entry: the other two slots are placeholders")
        assert(bar:IsShown(), "one drawn entry: the bars return")
    """)
    print("Overlay: empty defensive slots pad the row and the bars keep its width")


def test_reversed_badge():
    lua = runtime()
    lua.execute(OVERLAY_SETUP + """
        local uf = nameplate.UnitFrame
        local npBar = uf.HealthBarsContainer.healthBar
        local addon = NewAddon({ displayMode = "overlay", nameplateOverlay = { showDefensives = false,
            reverseAnchor = true, maxIcons = 3 } }, {})
        O.Create(addon)
        local marker = uf.RaidTargetFrame._points[1]
        assert(marker and marker[1] == "BOTTOM" and marker[2] == npBar and marker[3] == "TOP",
            "raid marker moves above the bar when the DPS row is on the left")
        assert(uf.ClassificationFrame._scale == 0.80, "elite badge moves onto the bar corner")
        assert(#uf.AurasFrame.CrowdControlListFrame._points == 0
            and #uf.AurasFrame.LossOfControlFrame._points == 0,
            "nothing of ours on the right: the CC lists are left alone")
        O.Destroy(addon)
        assert(uf.ClassificationFrame._scale == 1, "badge restored on teardown")
        assert(uf.RaidTargetFrame._points[1][1] == "RIGHT", "raid marker restored on teardown")
        assert(#uf.AurasFrame.CrowdControlListFrame._points == 0, "CC list never touched")

        -- Default layout still moves the CC lists beside the DPS row.
        addon.db.profile.nameplateOverlay.reverseAnchor = false
        O.Create(addon)
        assert(#uf.AurasFrame.CrowdControlListFrame._points == 1, "default anchor displaces the CC list")
    """)
    print("Overlay: reversed anchor without defensives still clears the badge and raid marker")


def test_level_badge():
    """The level badge sits beside the health bar where a row of ours starts (right on WoW
    Forever). On the plate carrying the queue it moves onto the name line at the bar's right
    end, and teardown puts back each client's own XML anchors."""
    for forever in (True, False):
        lua = runtime()
        lua.execute(OVERLAY_SETUP + """
            local forever = %s
            LibStub("JustAC-BlizzardAPI").IsForever = function() return forever end
            local uf = nameplate.UnitFrame
            local container = uf.HealthBarsContainer
            uf.PlayerLevelDiffFrame = NewWidget("Frame", uf)
            local badge = uf.PlayerLevelDiffFrame
            local addon = NewAddon({ displayMode = "overlay", nameplateOverlay = { maxIcons = 3 } }, {})
            O.Create(addon)
            local p = badge._points
            assert(#p == 1 and p[1][1] == "BOTTOMRIGHT" and p[1][2] == container and p[1][3] == "TOPRIGHT",
                "the badge moves onto the name line at the bar's right end")
            -- Blizzard reserves room beside the bar only for a LEFT or RIGHT relative point.
            assert(p[1][3] ~= "LEFT" and p[1][3] ~= "RIGHT")
            O.Destroy(addon)
            p = badge._points
            if forever then
                local bar = container.healthBar
                assert(#p == 2 and p[1][1] == "TOPLEFT" and p[1][2] == bar and p[1][3] == "TOPRIGHT"
                    and p[1][4] == 5 and p[1][5] == 3, "Forever: restored right of the bar")
                assert(p[2][1] == "BOTTOMLEFT" and p[2][3] == "BOTTOMRIGHT" and p[2][4] == 5 and p[2][5] == -2)
            else
                assert(#p == 1 and p[1][1] == "RIGHT" and p[1][2] == container and p[1][3] == "LEFT",
                    "Retail: restored left of the bars")
            end
            -- Blizzard's UpdateControlAnchors: the CC lists sit 5px past the badge while it
            -- shows, else past the container (not its healthBar, inset on the Classic style).
            local cc = uf.AurasFrame.CrowdControlListFrame._points
            assert(#cc == 1 and cc[1][2] == badge and cc[1][3] == "RIGHT" and cc[1][4] == 5,
                "CC list restored beside the shown badge")
            local marker = uf.RaidTargetFrame._points
            assert(marker[1][1] == "RIGHT" and marker[1][2] == container and marker[1][3] == "LEFT",
                "raid marker restored against the container")
            badge:Hide()
            O.Create(addon)
            O.Destroy(addon)
            cc = uf.AurasFrame.CrowdControlListFrame._points
            assert(cc[1][2] == container and cc[1][3] == "RIGHT" and cc[1][4] == 5,
                "CC list restored beside the container with no badge")
            -- Nothing of ours on the right: Blizzard's CC lists hang off the badge, so moving
            -- the badge must not carry them up with it.
            badge:Show()
            addon.db.profile.nameplateOverlay.reverseAnchor = true
            addon.db.profile.nameplateOverlay.showDefensives = false
            O.Create(addon)
            cc = uf.AurasFrame.CrowdControlListFrame._points
            assert(#cc == 1 and cc[1][2] == container and cc[1][3] == "RIGHT",
                "unrecorded CC list stays beside the bar while the badge is moved")
            O.Destroy(addon)
            cc = uf.AurasFrame.CrowdControlListFrame._points
            assert(cc[1][2] == badge, "and goes back beside the badge")
        """ % ("true" if forever else "false"))
    print("Overlay: the level badge moves onto the name line and is restored per client")


def test_cvar_restore():
    lua = runtime()
    lua.execute(OVERLAY_SETUP + """
        local account = {}
        local profile = { displayMode = "overlay", nameplateOverlay = { maxIcons = 3 } }
        local addon = NewAddon(profile, account)
        cvars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "1" }
        O.Create(addon)
        assert(cvars.nameplateShowEnemies == "1" and cvars.ShowQuestUnitCircles == "0", "forced")
        assert(account.overlaySavedCVars.nameplateShowEnemies == "0"
            and account.overlaySavedCVars.ShowQuestUnitCircles == "1", "originals recorded for the account")

        -- Reload: the module's locals are gone, the client kept the forced values.
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        cvarWrites = 0
        O.Create(addon)
        assert(account.overlaySavedCVars.nameplateShowEnemies == "0", "forced values never replace originals")
        assert(cvarWrites == 0, "a load with the overlay on does not write the originals and force them back")
        profile.displayMode = "queue"
        O.Destroy(addon)
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1",
            "turning the overlay off after a reload restores the player's values")
        assert(account.overlaySavedCVars == nil, "nothing left behind once restored")

        -- A value the overlay never changed is not recorded.
        profile.displayMode = "overlay"
        cvars = { nameplateShowEnemies = "1", ShowQuestUnitCircles = "1" }
        O.Create(addon)
        assert(account.overlaySavedCVars.nameplateShowEnemies == nil
            and account.overlaySavedCVars.ShowQuestUnitCircles == "1", "only changed values are recorded")

        -- A refused restore keeps the original for the next attempt (here: next login, overlay off).
        profile.displayMode = "queue"
        cvarWritesFail = true
        O.Destroy(addon)
        assert(cvars.ShowQuestUnitCircles == "0" and account.overlaySavedCVars.ShowQuestUnitCircles == "1",
            "a failed write keeps the original")
        cvarWritesFail = false
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        O.Create(addon)
        assert(cvars.ShowQuestUnitCircles == "1" and account.overlaySavedCVars == nil,
            "the next load with the overlay off hands it back")

        -- A write refused without an error (reload in combat) keeps the original too.
        profile.displayMode = "overlay"
        cvars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "1" }
        O.Create(addon)
        cvarWritesIgnored = true
        O.Destroy(addon)
        assert(cvars.nameplateShowEnemies == "1" and account.overlaySavedCVars.nameplateShowEnemies == "0"
            and account.overlaySavedCVars.ShowQuestUnitCircles == "1", "a silently refused write keeps the original")
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        O.Destroy(addon)
        O.Create(addon)
        assert(account.overlaySavedCVars.nameplateShowEnemies == "0"
            and account.overlaySavedCVars.ShowQuestUnitCircles == "1",
            "a refused restore followed by a rebuild still holds the originals")
        cvarWritesIgnored = false
        profile.displayMode = "queue"
        O.Destroy(addon)
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1"
            and account.overlaySavedCVars == nil, "and hands them back once writes work again")

        -- No saved-variable store: the session copy still restores.
        local bare = NewAddon({ displayMode = "overlay", nameplateOverlay = { maxIcons = 3 } }, nil)
        cvars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "1" }
        O.Create(bare)
        O.Destroy(bare)
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1", "session restore")

        -- The settings are account-wide: another character, overlay off, hands them back.
        account = {}
        local first = NewAddon({ displayMode = "overlay", nameplateOverlay = { maxIcons = 3 } }, account, {})
        cvars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "1" }
        O.Create(first)
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        local second = NewAddon({ displayMode = "queue", nameplateOverlay = { maxIcons = 3 } }, account, {})
        O.Create(second)
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1",
            "a character with the overlay off restores what another character's overlay forced")
        assert(account.overlaySavedCVars == nil)

        -- Originals an earlier version kept per character move to the account store; an
        -- account record already there is the older one and wins.
        account = { overlaySavedCVars = { ShowQuestUnitCircles = "1" } }
        local old = { overlaySavedCVars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "0" } }
        cvars = { nameplateShowEnemies = "1", ShowQuestUnitCircles = "0" }
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        O.Create(NewAddon({ displayMode = "queue", nameplateOverlay = { maxIcons = 3 } }, account, old))
        assert(old.overlaySavedCVars == nil, "the per-character record is moved, not kept")
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1",
            "moved originals are restored")

        -- The character whose overlay is still on moves its old record at login, so the
        -- next character with the overlay off can restore.
        account = {}
        old = { overlaySavedCVars = { nameplateShowEnemies = "0", ShowQuestUnitCircles = "1" } }
        cvars = { nameplateShowEnemies = "1", ShowQuestUnitCircles = "0" }
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        O.Create(NewAddon({ displayMode = "overlay", nameplateOverlay = { maxIcons = 3 } }, account, old))
        assert(old.overlaySavedCVars == nil and account.overlaySavedCVars.nameplateShowEnemies == "0",
            "moved with the overlay on")
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        O.Create(NewAddon({ displayMode = "queue", nameplateOverlay = { maxIcons = 3 } }, account, {}))
        assert(cvars.nameplateShowEnemies == "0" and cvars.ShowQuestUnitCircles == "1",
            "and restored by the next character with it off")

        -- A character that has not logged in since: its record is found in the saved data.
        account = {}
        local other = { overlaySavedCVars = { nameplateShowEnemies = "0" } }
        cvars = { nameplateShowEnemies = "1", ShowQuestUnitCircles = "1" }
        LoadOverlay()
        O = LibStub("JustAC-UINameplateOverlay")
        local late = NewAddon({ displayMode = "queue", nameplateOverlay = { maxIcons = 3 } }, account, {})
        late.db.sv = { char = { ["Other - Realm"] = other } }
        O.Create(late)
        assert(other.overlaySavedCVars == nil and cvars.nameplateShowEnemies == "0",
            "another character's old record is restored without that character logging in")
    """)
    print("Overlay: forced nameplate settings are restored to the player's values after a reload")


def main():
    test_secondary_segments()
    test_pet_bar()
    test_overlay_bars_return()
    test_overlay_empty_slots()
    test_reversed_badge()
    test_level_badge()
    test_cvar_restore()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
