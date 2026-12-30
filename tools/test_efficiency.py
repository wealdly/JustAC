# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
from pathlib import Path

from lupa.lua51 import LuaRuntime as _LuaRuntime
from wow_stubs import toggle_attacks_lua, with_spellbook
LuaRuntime = with_spellbook(_LuaRuntime)

from test_combat_phase import group_helpers_lua
from test_forever_openers import aura_clock_source

ROOT = Path(__file__).resolve().parent.parent


def check_options():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        libs={}
        local L=setmetatable({}, {__index=function(_,k) return k end})
        LibStub=setmetatable({NewLibrary=function(_,name)
            libs[name]={}; return libs[name]
        end}, {__call=function(_,name) return libs[name] end})
        libs['AceLocale-3.0']={GetLocale=function() return L end}
        libs['JustAC-Options']={IsFullyDisabled=function() return disabled end}
        libs['JustAC-OptionsSpellLists']={Args=function() end}
        libs['JustAC-OptionsCustomQueue']={CreateTabArgs=function() return {args={}} end}
        addon={db={profile={}},ForceUpdate=function() updates=updates+1 end}
        updates,disabled=0,false
        Enum={PowerType={Mana=0}}
        manaCapacity=100
        secret={}
        libs['JustAC-BlizzardAPI']={IsSecretValue=function(v) return v==secret end}
        function UnitPowerMax(unit,pt)
            assert(unit=='player' and pt==0)
            return manaCapacity
        end
    """)
    for file in ("Widgets.lua", "Offensive.lua"):
        lua.execute((ROOT / "Options" / file).read_text(encoding="utf-8"))
    lua.execute("""
        function Controls()
            return libs['JustAC-OptionsOffensive'].CreateTabArgs(addon)
                .args.customQueue.args.queueContentGroup.args
        end
        -- Burst is its own sub-tab between General and Gap-Closers, not a box on General.
        local t=libs['JustAC-OptionsOffensive'].CreateTabArgs(addon).args
        assert(t.burst and t.burst.type=='group' and not t.burst.inline, 'Burst is a sub-tab')
        assert(t.customQueue.order<t.burst.order and t.burst.order<3, 'Burst sits between General and Gap-Closers')
        assert(t.burst.args.burstCueGlow and t.burst.args.burstSource, 'Burst keeps its cue and source line')
        assert(t.customQueue.args.burstTriggerGroup==nil, 'General no longer holds the Burst box')
        local c=Controls()
        -- Long labels get a double-width row so the explaining part is not cut off.
        assert(c.prioritizeOwnTargets.width=='double', 'Prioritize Your Own Targets: double width')
        assert(c.casterFiller.width=='double', 'Hide Melee Suggestions (This Spec): double width')
        assert(c.efficiencyMode.get()=='off')
        assert(c.efficiencyManaThreshold==nil and c.efficiencyRecoverySeconds==nil)
        assert(addon.db.profile.efficiencyManaThreshold==nil)
        assert(addon.db.profile.efficiencyRecoverySeconds==nil)
        c.efficiencyMode.set(nil,'solo')
        assert(addon.db.profile.efficiencyMode=='solo')
        assert(not c.efficiencyMode.disabled())
        assert(updates==1)
        addon.db.profile.efficiencyManaThreshold=55
        addon.db.profile.efficiencyRecoverySeconds=15
        c=Controls()
        assert(c.efficiencyMode.get()=='solo')
        assert(c.efficiencyManaThreshold==nil and c.efficiencyRecoverySeconds==nil)
        assert(addon.db.profile.efficiencyManaThreshold==55)
        assert(addon.db.profile.efficiencyRecoverySeconds==15)
        c.efficiencyMode.set(nil,'off')
        assert(c.efficiencyMode.get()=='off')
        assert(updates==2)
        c.efficiencyMode.set(nil,'always')
        assert(c.efficiencyMode.get()=='always' and updates==3)
        -- The panel follows the profile default (WoW Forever: solo; Retail: off, above).
        addon.db.profile.efficiencyMode=nil
        addon.db.defaults={profile={efficiencyMode='solo'}}
        assert(Controls().efficiencyMode.get()=='solo', 'panel default follows the profile default')
        addon.db.defaults=nil
        local c=Controls()
        addon.db.profile.efficiencyMode='always'
        c.efficiencyMode.set(nil,'solo')
        manaCapacity=0
        assert(c.efficiencyMode.disabled())
        assert(c.efficiencyMode.get()=='solo', 'availability never rewrites saved intent')
        manaCapacity=100
        assert(not c.efficiencyMode.disabled())
        manaCapacity=secret
        assert(not c.efficiencyMode.disabled(), 'unknown is not no mana')
        UnitPowerMax=function() error('denied') end
        assert(not c.efficiencyMode.disabled())
        disabled=true
        assert(c.efficiencyMode.disabled())
        assert(addon.db.profile.efficiencyManaThreshold==55)
        assert(addon.db.profile.efficiencyRecoverySeconds==15)
        disabled=false
        -- Prioritize Your Own Targets: the burst and DoT holds run only on WoW Forever,
        -- so Retail's tooltip names only the enemy-count part (no SpellDB here: Retail).
        local own=Controls().prioritizeOwnTargets
        assert(own.name=='Prioritize Your Own Targets')
        assert(own.desc=='Prioritize Your Own Targets Retail desc', own.desc)
        libs['JustAC-SpellDB']={IsForever=function() return false end}
        assert(Controls().prioritizeOwnTargets.desc=='Prioritize Your Own Targets Retail desc')
        libs['JustAC-SpellDB']={IsForever=function() return true end}
        assert(Controls().prioritizeOwnTargets.desc=='Prioritize Your Own Targets desc')
        libs['JustAC-SpellDB']=nil
    """)


def check_attack_equipment():
    source = (ROOT / "BlizzardAPI" / "SpellQuery.lua").read_text(encoding="utf-8")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("assert(loadstring(...))", source)
    lua.execute("""
        BlizzardAPI={}
        secret={}
        function IsSecretValue(v) return rawequal(v,secret) end
        function IsPassiveID() return false end
        function IsSpellKnown() return true end
        function IsSpellInBook(id, isPet) return IsSpellKnown(id, isPet) end
        Enum={ItemClass={Weapon=2}, ItemWeaponSubclass={
            Bows=2,Guns=3,Thrown=16,Crossbow=18,Wand=19}}
        equipped={}
        C_Item={
            GetItemSubClassInfo=function(class,subclass)
                assert(class==2)
                for key,value in pairs(Enum.ItemWeaponSubclass) do
                    if value==subclass then return 'localized '..key end
                end
            end,
            IsEquippedItemType=function(name) return equipped[name]==true end,
        }
        C_Spell_IsSpellUsable=function() return true,false end
        gear={}   -- the Forever spell data's gear needs: [spellID] = {item class, subclass mask}
        LibStub=function(name)
            if name=='JustAC-SpellDB' then
                return {GetSpellGear=function(id) local g=gear[id]; if g then return g[1],g[2],g[3] end end}
            end
        end
        now=1
        GetTime=function() return now end
        worn={}   -- [slot] = {id, class, subclass} | 'secret'
        GetInventoryItemID=function(_,slot)
            local w=worn[slot]
            if w=='secret' then return secret end
            return w and w[1]
        end
        C_Item.GetItemInfoInstant=function(id)
            for _,w in pairs(worn) do
                if type(w)=='table' and w[1]==id then return id,nil,nil,nil,nil,w[2],w[3] end
            end
        end
        wipe=function(t) for k in pairs(t) do t[k]=nil end end
        passiveMemo={}
        bit={lshift=function(a,n) return a*2^n end, band=function(a,b)
            local r,p=0,1
            while a>0 and b>0 do
                if a%2==1 and b%2==1 then r=r+p end
                a,b,p=math.floor(a/2),math.floor(b/2),p*2
            end
            return r
        end}
    """)
    lua.execute(source[source.index("local attackWeaponTypes"):])
    start = source.index("function BlizzardAPI.IsSpellUsable(")
    end = source.index("\n--------------------------------------------------------------------------------", start)
    lua.execute(source[start:end])
    for client in ("retail", "forever"):
        lua.execute("""
            equipped={}
            assert(BlizzardAPI.HasRequiredAttackWeapon(6603)==true)
            assert(BlizzardAPI.IsSpellAvailable(686)==true)
            for id,kind in pairs({[5019]='Wand',[2480]='Bows',[7918]='Guns',
                                 [2764]='Thrown',[7919]='Crossbow'}) do
                assert(BlizzardAPI.HasRequiredAttackWeapon(id)==false)
                assert(BlizzardAPI.IsSpellAvailable(id)==false)
                assert(BlizzardAPI.IsSpellUsable(id,true)==false)
                equipped['localized '..kind]=true
                assert(BlizzardAPI.HasRequiredAttackWeapon(id)==true)
                assert(BlizzardAPI.IsSpellAvailable(id)==true)
                assert(BlizzardAPI.IsSpellUsable(id,false)==true)
                equipped={}
                assert(BlizzardAPI.IsSpellAvailable(id)==false, 'must bypass cached learned state')
                equipped['localized '..kind]=true
                assert(BlizzardAPI.IsSpellAvailable(id)==true, 're-equipping needs no spellbook event')
                equipped={}
            end
            for _,kind in ipairs({'Bows','Guns','Crossbow'}) do
                equipped={['localized '..kind]=true}
                assert(BlizzardAPI.IsSpellAvailable(75)==true)
                assert(BlizzardAPI.IsSpellAvailable(5019)==false)
            end
            equipped={['localized Wand']=true}
            assert(BlizzardAPI.IsSpellAvailable(75)==false)
        """)
    lua.execute("""
        local query=C_Item.IsEquippedItemType
        for _,value in ipairs({secret, 'malformed'}) do
            C_Item.IsEquippedItemType=function() return value end
            assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==nil)
            assert(BlizzardAPI.IsSpellAvailable(5019)==false)
            assert(BlizzardAPI.IsSpellUsable(5019,true)==false)
        end
        C_Item.IsEquippedItemType=function() error('denied') end
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==nil)
        C_Item.IsEquippedItemType=nil
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==nil)
        C_Item.IsEquippedItemType=query
        -- The localized subclass name is constant: read once, equipment still read live.
        local readName=C_Item.GetItemSubClassInfo
        nameReads=0
        C_Item.GetItemSubClassInfo=function(...) nameReads=nameReads+1; return readName(...) end
        equipped={['localized Wand']=true}
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==true)
        equipped={}
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==false and nameReads==0)
    """)
    # Every other spell's gear comes from the spell data and rules it out only on a confirmed miss.
    # It is asked live with usability, never cached with the learned state: lists built from
    # learned spells (interrupts, the options search) keep the spell while its gear is off.
    lua.execute("""
        -- Backstab (main hand), Shield Slam, Arcane Shot, Shank (off hand), Mutilate (both), Whirlwind (any)
        gear={[53]={2,32768,1}, [23922]={4,64}, [3044]={2,262156}, [1329283]={2,173555,2},
              [399956]={2,32768,3}, [1680]={2,173555}}
        local function tick() now=now+1 end
        local function out(id) return BlizzardAPI.IsGearRuledOut(id) end
        assert(out(686)==false and BlizzardAPI.HasRequiredAttackWeapon(686)==true, 'no gear need')
        worn={[16]={100,2,15}}   -- main-hand dagger
        tick()
        assert(out(53)==false and BlizzardAPI.IsSpellUsable(53,false)==true)
        assert(out(23922)==true, 'no shield worn')
        local usable, notEnough, why = BlizzardAPI.IsSpellUsable(23922,true)
        assert(usable==false and notEnough==false and why=='required gear')
        assert(BlizzardAPI.IsSpellAvailable(23922)==true, 'still learned: the learned cache never holds gear')
        assert(out(3044)==true, 'no bow, gun or crossbow')
        worn={[16]={101,2,7}, [17]={102,4,6}, [18]={104,2,3}}   -- sword, shield, gun
        tick()
        assert(out(53)==true and BlizzardAPI.IsSpellUsable(53,true)==false, 'a sword is not a dagger')
        assert(out(23922)==false and out(3044)==false)
        worn={[16]={101,2,7}, [17]={105,2,15}}   -- sword main hand, dagger off hand
        tick()
        assert(out(53)==true, 'a main-hand strike needs the dagger in the main hand')
        assert(BlizzardAPI.HasEquippedItemClass(2,32768)==true, 'the any-slot read still sees the dagger')
        assert(out(1329283)==false, 'Shank strikes with the off-hand weapon')
        assert(out(399956)==true, 'Mutilate needs a dagger in both hands')
        worn={[16]={106,2,15}, [17]={105,2,15}}   -- two daggers
        tick()
        assert(out(399956)==false and out(53)==false)
        worn={[16]={101,2,7}}   -- sword, empty off hand
        tick()
        assert(out(1329283)==true, 'no off-hand weapon: no Shank')
        assert(out(1680)==false, 'Whirlwind takes any weapon slot')
        worn={[17]={105,2,15}}   -- off-hand weapon only
        tick()
        assert(out(1680)==false and out(53)==true and out(1329283)==false)
        worn={[16]={101,2,7}, [17]={102,4,6}}   -- sword and shield
        tick()
        assert(out(1329283)==true, 'a shield is no off-hand weapon')
        worn={}
        tick()
        assert(out(53)==true, 'nothing worn')
        -- An unreadable slot with no match is unknown: the spell stays.
        worn={[16]='secret'}
        tick()
        assert(BlizzardAPI.HasEquippedItemClass(2,32768)==nil)
        assert(out(53)==false and BlizzardAPI.IsSpellUsable(53,false)==true)
        worn={[16]={103,2,15}}
        assert(BlizzardAPI.HasEquippedItemClass(2,32768)==nil, 'one read per frame')
        BlizzardAPI.ClearAvailabilityCache()
        assert(BlizzardAPI.HasEquippedItemClass(2,32768)==true, 'an equipment change reads again')
        local spellDB=LibStub
        LibStub=function() return nil end
        spellDBRef=nil
        worn={}
        tick()
        assert(out(53)==false, 'no spell data: allowed')
        LibStub=spellDB
        spellDBRef=nil
        gear={}
    """)
    # A fresh load has no name yet: an unreadable name is unknown and is asked again.
    lua.execute(source[source.index("local attackWeaponTypes"):])
    lua.execute("""
        local readName=C_Item.GetItemSubClassInfo
        C_Item.GetItemSubClassInfo=function() return secret end
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==nil)
        assert(BlizzardAPI.IsSpellAvailable(5019)==false)
        C_Item.GetItemSubClassInfo=readName
        equipped={['localized Wand']=true}
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==true and nameReads==1)
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==true and nameReads==1)
        equipped={}
        C_Item=nil
        assert(BlizzardAPI.HasRequiredAttackWeapon(5019)==nil)
        assert(BlizzardAPI.IsSpellAvailable(6603)==true)
    """)
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8")
    lua.execute("assert(loadstring(...))", core)
    start = core.index("function JustAC:OnEquipmentChanged(")
    end = core.index("\nend", start) + len("\nend")
    lua.execute("""
        JustAC={}
        refreshed={}
        BlizzardAPI.ClearAvailabilityCache=function() refreshed.availability=true end
        SpellQueue={InvalidateRotationCache=function() refreshed.rotation=true end}
        SpellSearch={InvalidateSpellbookCache=function() refreshed.search=true end}
        LibStub=function(name)
            if name == "JustAC-RotationImport" then
                return {OnGearChanged=function() refreshed.tree=true end}
            end
        end
        function JustAC:ForceUpdateAll() refreshed.queues=true end
        function JustAC:InvalidateCaches(flags) refreshed.macros,refreshed.hotkeys=flags.macros,flags.hotkeys end
    """)
    lua.execute(core[start:end])
    lua.execute("""
        JustAC:OnEquipmentChanged('PLAYER_EQUIPMENT_CHANGED',18,false)
        assert(refreshed.availability and refreshed.rotation and refreshed.tree
            and refreshed.search and refreshed.queues and refreshed.macros and refreshed.hotkeys)
    """)
    print("efficiency: shared equipment checks reject unequipped ranged attacks, including cached availability and weapon swaps")


def check_recovery():
    source = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")
    start = source.index("local function PlainRecoveryNumber(")
    end = source.index("\n--- Which band", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI={}
        Enum={PowerType={Mana=0}}
        function ResetRecovery()
            secret=setmetatable({},{
                __eq=function() error('secret compared') end,
                __lt=function() error('secret compared') end,
                __le=function() error('secret compared') end,
                __sub=function() error('secret arithmetic') end,
                __div=function() error('secret arithmetic') end,
            })
            BlizzardAPI.IsSecretValue=function(v) return rawequal(v,secret) end
            maximum,current,base,casting=1000,500,50,10
            function UnitPower(unit,pt)
                assert(unit=='player' and pt==0); return current
            end
            function UnitPowerMax(unit,pt)
                assert(unit=='player' and pt==0); return maximum
            end
            function GetManaRegen() return base,casting end
        end
    """)
    lua.execute(source[start:end])
    run = lua.eval("""
        function(setup)
            ResetRecovery()
            assert(loadstring(setup))()
            return BlizzardAPI.GetManaRecoveryEstimate()
        end
    """)
    cases = [
        ("", (50, "readable", 10)),
        ("current=1000", (0, "readable", 0)),
        ("casting=0", (None, "no combat regeneration", 10)),
        ("base=0", (50, "readable", None)),
        ("base=0; casting=0", (None, "no combat regeneration", None)),
        ("base=secret", (50, "readable", None)),
        ("casting=secret", (None, "regeneration unreadable")),
        ("current=secret", (None, "current unreadable")),
        ("maximum=secret", (None, "maximum unreadable")),
        ("casting=0/0", (None, "regeneration unreadable")),
        ("casting=math.huge", (None, "regeneration unreadable")),
        ("casting=-1", (None, "regeneration unreadable")),
        ("casting=nil", (None, "regeneration unreadable")),
        ("casting='10'", (None, "regeneration unreadable")),
        ("current=-1", (None, "current unreadable")),
        ("current=1001", (None, "current unreadable")),
        ("maximum=0", (None, "no mana")),
        ("maximum=nil", (None, "maximum unreadable")),
        ("maximum=math.huge", (None, "maximum unreadable")),
        ("GetManaRegen=nil", (None, "unavailable")),
        ("UnitPower=nil", (None, "unavailable")),
        ("GetManaRegen=function() error('denied') end", (None, "regeneration denied")),
        ("UnitPower=function() error('denied') end", (None, "current denied")),
        ("UnitPowerMax=function() error('denied') end", (None, "maximum denied")),
    ]
    for setup, expected in cases:
        actual = run(setup)
        assert actual == expected, (setup, actual, expected)
    print(f"efficiency: {len(cases)} actual mana recovery cases (combat/base units, zero, secret, denial and invalid reads)")


def check_eligibility_binding():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI={}
        ActionBarScanner={}
        secret={}
        errors={}
        function geterrorhandler() return function(e) errors[#errors+1]=e end end
        function wipe(t) for k in pairs(t) do t[k]=nil end end
        function IsSecretValue(v) return rawequal(v,secret) end
        BlizzardAPI.IsSecretValue=IsSecretValue
        function LibStub(name)
            if name=='JustAC-ActionBarScanner' then return ActionBarScanner end
        end
        clock=0
        function GetTime() return clock end
        slots={[7]={'macro',1},[8]={'spell',679},[9]={'spell',678},[10]={'item',100}}
        BlizzardAPI.GetActionInfo=function(slot)
            local action=slots[slot]
            if action then return action[1],action[2] end
        end
        BlizzardAPI.GetBarSpells=function()
            return {{slot=8,id=679},{slot=9,id=678}}
        end
        BlizzardAPI.HasRequiredAttackWeapon=function() return true end
        BlizzardAPI.IsGearRuledOut=function() return false end
        BlizzardAPI.GetDisplaySpellID=function(id) return id end
        ActionBarScanner.GetSlotForSpell=function() return 7 end
        overrides={}
        function C_Spell_GetOverrideSpell(id,spec,onlyKnown)
            assert(spec==0 and onlyKnown==false, 'dynamic transforms need explicit override scope')
            return overrides[id]
        end
        function GetItemSpell() return 'item spell',999 end
        directSpellSlotCache={}
        directSpellMissAt={}
        HOTKEY_REFRESH_INTERVAL=0.25
        itemSlotCache={[100]=10}
        C_ActionBar={IsUsableAction=function() return false,false end}
        function C_Spell_IsSpellUsable() return true,false end
    """)
    scanner = (ROOT / "ActionBarScanner.lua").read_text(encoding="utf-8")
    start = scanner.index("local function DirectSpellSlotMatches(")
    end = scanner.index("-- Returns action slot for an item", start)
    lua.execute(scanner[start:end])
    root = (ROOT / "BlizzardAPI.lua").read_text(encoding="utf-8")
    lua.execute(root[root.index("local slotUsabilityCache = {}"):])
    query = (ROOT / "BlizzardAPI" / "SpellQuery.lua").read_text(encoding="utf-8")
    start = query.index("local usabilityErrorsReported = {}")
    end = query.index("\n--------------------------------------------------------------------------------", start)
    usabilitySource = query[start:end]
    lua.execute(usabilitySource)
    queue = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    for name in ("IsBarGreyedOut", "IsUnusableNonResource"):
        start = queue.index(f"local function {name}(")
        end = queue.index("\nend", start) + 4
        lua.execute(queue[start:end].replace(f"local function {name}", f"function {name}", 1))
    lua.execute("SpellQueue = {_RearBlock = function() return false end}")
    for client in ("retail", "forever"):
        lua.execute(usabilitySource)
        lua.execute("""
            wipe(directSpellSlotCache)
            wipe(directSpellMissAt)
            ActionBarScanner.GetSlotForSpell=function() return 7 end
            assert(ActionBarScanner.GetDirectSlotForSpell(679)==8, 'macro must not mask direct slot')
            assert(ActionBarScanner.GetDirectSlotForSpell(678)==9, 'explicit rank needs its own slot')
            BlizzardAPI.OnActionUsableChanged({{slot=7,usable=false,noMana=false},
                {slot=8,usable=true,noMana=false}})
            local u,n,source,slot=BlizzardAPI.GetActionBarUsability(679)
            assert(u==true and n==false and source=='direct event' and slot==8)
            assert(IsUnusableNonResource(679)==false, 'other macro branch must not sink this spell')
            overrides[679]=680
            assert(ActionBarScanner.GetDirectSlotForSpell(680)==8)
            slots[8]={'spell',680}
            assert(ActionBarScanner.GetDirectSlotForSpell(679)==8, 'current reverse override remains bound')
            overrides[679]=nil
            slots[8]={'spell',123}
            assert(ActionBarScanner.GetDirectSlotForSpell(679)==nil, 'cached identity must be rechecked')
            slots[8]={'spell',679}
            local barWalks,barSpells=0,BlizzardAPI.GetBarSpells
            BlizzardAPI.GetBarSpells=function() barWalks=barWalks+1 return barSpells() end
            assert(ActionBarScanner.GetDirectSlotForSpell(679)==nil and barWalks==0,
                'a recent miss stands without another bar walk')
            clock=clock+HOTKEY_REFRESH_INTERVAL
            assert(ActionBarScanner.GetDirectSlotForSpell(679)==8 and barWalks==1, 'a miss expires and is searched again')
            BlizzardAPI.GetBarSpells=barSpells
            assert(ActionBarScanner.GetDirectSlotForSpell(999)==10, 'macro cannot mask direct item')
            ActionBarScanner.GetSlotForSpell=function(id) if id==999 then return 10 end return 7 end
            assert(ActionBarScanner.GetDirectSlotForSpell(999)==10, 'item abilities remain supported')
            local direct=ActionBarScanner.GetDirectSlotForSpell
            ActionBarScanner.GetDirectSlotForSpell=function() return nil end
            assert(BlizzardAPI.GetActionBarUsability(679)==nil, 'unbound macro is not spell evidence')
            C_Spell_IsSpellUsable=function() return secret,true end
            local usable,noPower,why=BlizzardAPI.IsSpellUsable(679,true)
            assert(usable==false and noPower==true and not why:find('policy:',1,true))
            C_Spell_IsSpellUsable=function() return false,secret end
            usable,noPower=BlizzardAPI.IsSpellUsable(679,true)
            assert(usable==false and noPower==nil)
            assert(IsUnusableNonResource(679)==false, 'unknown resource reason is not structural failure')
            C_Spell_IsSpellUsable=function() return secret,secret end
            usable,noPower,why=BlizzardAPI.IsSpellUsable(679,true)
            assert(usable==true and noPower==nil and why:find('policy:',1,true)==1)
            usable,noPower=BlizzardAPI.IsSpellUsable(679,false)
            assert(usable==false and noPower==nil, 'strict caller still fails closed')
            ActionBarScanner.GetDirectSlotForSpell=direct
            BlizzardAPI.OnActionUsableChanged({{slot=8,usable=secret,noMana=true}})
            usable,noPower=BlizzardAPI.IsSpellUsable(679,true)
            assert(usable==false and noPower==true, 'independent action power evidence survives')
            BlizzardAPI.InvalidateSlotUsabilityCache()
            C_ActionBar.IsUsableAction=function() return true,false end
            usable,noPower=BlizzardAPI.IsSpellUsable(679,true)
            assert(usable==true and noPower==false)
            local count=#errors
            C_Spell_IsSpellUsable=function() error('spell denied') end
            BlizzardAPI.IsSpellUsable(679,true)
            BlizzardAPI.IsSpellUsable(679,true)
            assert(#errors==count+1, 'spell denial must be reported once per spell')
            C_Spell_IsSpellUsable=function() return true,false end
            C_ActionBar.IsUsableAction=function() error('action denied') end
            count=#errors
            local a,b,c=BlizzardAPI.GetActionBarUsability(679)
            assert(a==nil and b==nil and c=='action query failed')
            BlizzardAPI.GetActionBarUsability(679)
            assert(#errors==count+1, 'action denial must be reported once per slot')
            C_ActionBar.IsUsableAction=function() return false,false end
            BlizzardAPI.InvalidateSlotUsabilityCache()
        """)
    print("eligibility: direct/macro identity, explicit ranks, overrides, items, unknown power and denial passed")


def check_engaged_count():
    source = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")
    start = source.index("local UnitThreatSituation = _G.UnitThreatSituation")
    end = source.index("\n-- Important casts nearby", start)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("""
        BlizzardAPI={IsForever=function() return forever~=false end}; secret={}; now=0
        function IsSecretValue(v) return rawequal(v,secret) end
        function GetTime() return now end
        group={}; plates={}
        local function plate(u) return plates[tonumber(u:match('^nameplate(%d+)$') or 0)] end
        function UnitExists(u)
            local target=u:match('^(nameplate%d+)target$')
            if target then local p=plate(target); return p and p.target~=nil end
            if u:match('^nameplate') then return plate(u)~=nil end
            return group[u]==true
        end
        function UnitCanAttack(_,u) local p=plate(u); return p and p.hostile end
        function UnitThreatSituation(member,u)
            local p=plate(u); if not p then return nil end
            local v=(p.threat or {})[member]
            if v=='deny' then error('denied') end
            return v
        end
        function UnitAffectingCombat(u) local p=plate(u); return p and p.combat end
        function UnitIsUnit(a,b)
            local p=plate(a:match('^(nameplate%d+)target$'))
            if p.target=='secret' then return secret end
            return p.target==b
        end
        function Count(setup)
            group,plates,forever={},{},true; assert(loadstring(setup))(); now=now+1
            return (BlizzardAPI.GetEngagedEnemyCount())
        end
    """)
    lua.execute(source[start:end])
    count = lua.globals().Count
    cases = [
        ("plates[1]={hostile=true,threat={player=0}}", 1, "player threat counts as before"),
        ("plates[1]={hostile=true,threat={player=0},combat=secret}", 1, "player threat needs no combat read"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,threat={pet=1}}", 1, "pet-held add"),
        ("group.party1=true; plates[1]={hostile=true,combat=true,threat={party1=0}}", 1, "party-held add"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,target='pet'}", 1, "attacking pet, not yet on lists"),
        ("plates[1]={hostile=true,combat=true,target='player'}", 1, "attacking the player"),
        ("plates[1]={hostile=true,combat=true,target='raidX'}", 0, "another player's fight"),
        ("group.pet=true; plates[1]={hostile=true,combat=false,threat={pet=1},target='pet'}", 0, "out of combat"),
        ("group.pet=true; plates[1]={hostile=true,combat=secret,threat={pet=1}}", 0, "secret combat never adds"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,threat={pet=secret}}", 0, "secret group threat never adds"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,threat={pet='deny'}}", 0, "denied group threat never adds"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,target='secret'}", 0, "secret comparison never adds"),
        ("group.pet=true; plates[1]={hostile=true,combat=true,threat={player='deny',pet=1}}", 1, "denied player read falls through"),
        ("plates[1]={hostile=secret,combat=true,threat={player=0}}", 0, "secret hostility never adds"),
        ("group.pet=true; plates[1]={hostile=false,combat=true,target='pet'}", 0, "friendly plate"),
        ("group.pet=true; group.party1=true; plates[1]={hostile=true,combat=true,threat={pet=1,party1=0},target='player'};"
         "plates[2]={hostile=true,threat={player=0}}; plates[3]={hostile=true,combat=true,target='raidX'}", 2,
         "each plate counts once"),
        ("plates[1]={hostile=true,combat=true,threat={pet=1}}", 0, "absent pet is not consulted"),
        ("forever=false; group.pet=true; plates[1]={hostile=true,combat=true,threat={pet=1},target='pet'}", 0,
         "Retail keeps the player-only count"),
        ("forever=false; plates[1]={hostile=true,threat={player=0}}", 1, "Retail player threat counts as before"),
    ]
    for setup, expected, why in cases:
        assert count(setup) == expected, why
    lua.execute("""
        group,plates,forever={pet=true},{},true
        plates[1]={hostile=true,threat={player=0}}
        plates[2]={hostile=true,combat=true,target='pet'}
        plates[3]={hostile=true,combat=true,target='raidX'}
        plates[4]={hostile=true,combat=secret}
        plates[5]={hostile=secret}
        plates[6]={hostile=false}
        breakdown={}
        total=BlizzardAPI.GetEngagedEnemyCount(breakdown)
    """)
    b = lua.globals().breakdown
    assert lua.globals().total == 2
    assert (b.plates, b.hostile, b.threat, b.widened, b.others, b.unknown) == (6, 4, 1, 1, 1, 2),         "the diagnostics breakdown comes from the same scan as the count"
    lua.execute("group,plates={},{}; plates[1]={hostile=true,threat={player=0}}; now=now+1")
    first = lua.eval("(BlizzardAPI.GetEngagedEnemyCount())")
    lua.execute("plates[2]={hostile=true,threat={player=0}}; now=now+0.1")
    assert lua.eval("(BlizzardAPI.GetEngagedEnemyCount())") == first == 1, "short cache"
    # "Prioritize Your Own Targets": another player's mob not attacking you does not count.
    lua.execute("""
        own=false
        BlizzardAPI.GetAddon=function() return {db={profile={prioritizeOwnTargets=own}}} end
        BlizzardAPI.SafeUnitIsUnit=function(a, b) local v=UnitIsUnit(a, b); if rawequal(v, secret) then return nil end; return v end
        function UnitIsTapDenied(u) local p=plates[tonumber(u:match('^nameplate(%d+)$') or 0)]; return p and p.tapped end
    """)
    for setup, expected, why in (
        ("own=true; plates[1]={hostile=true,threat={player=0},tapped=true,target='raidX'}", 0,
         "an other player's mob you hit, not on you"),
        ("own=true; plates[1]={hostile=true,threat={player=0},tapped=true,target='player'}", 1,
         "an other player's mob attacking you still counts"),
        ("own=false; plates[1]={hostile=true,threat={player=0},tapped=true,target='raidX'}", 1,
         "option off: unchanged"),
        ("own=true; plates[1]={hostile=true,threat={player=0},tapped=secret,target='raidX'}", 1,
         "an unreadable tap counts"),
        ("own=true; plates[1]={hostile=true,threat={player=0},tapped=false,target='raidX'}", 1,
         "your own tagged mob counts wherever it looks"),
    ):
        assert count(setup) == expected, why
    print(f"efficiency: engaged-enemy count {len(cases) + 5} cases: pet/party-held adds, other fights, "
          "others' mobs (option) and unreadable reads")


def main():
    source = (ROOT / "SpellQueue.lua").read_text(encoding="utf-8")
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.eval("function(src) assert(loadstring(src)) end")(source)
    lua.execute("""
        AUTO_ATTACK_SPELL=6603
        lastCtx={}
        SpellQueue={}
        SpellQueue.WAIT_SENTINEL=-999999999
        SpellQueue.IsSpellBlacklisted=function(id) return blacklisted[id]==true end
        SpellQueue.IsCasterSuppressedPick=function(id) return suppressed[id]==true end
        SpellQueue.IsHeldByHold=function(id) return held[id]==true end
        SpellDB={
            GetArch=function() return arch end,
            IsOffensiveSpell=function() return offensive end,
        }
        Enum={PowerType={Mana=0}}
        function UnitIsPVP() return pvp end
        function UnitIsPVPFreeForAll() return ffa end
        function UnitIsPlayer() return targetPlayer end
        function UnitPlayerControlled() return controlled end
        function UnitIsDeadOrGhost(unit)
            if unit=='player' then return dead end
            return targetDead
        end
        function IsInGroup() return grouped end
        function IsInInstance() return instance end
        function UnitClassification() return classification end
        function IsPlayerSpell(id) return known[id]==true end
        function UnitExists() return true end
        function UnitCanAttack() return true end
        function TargetPointCap() end
        function wipe(t) for k in pairs(t) do t[k]=nil end end
        BlizzardAPI={
            IsSecretValue=function(v) return v==secret end,
            IsForever=function() return forever end,
            HasGamePick=function() return nativePick end,
            IsTargetBoss=function() return boss end,
            GetEngagedEnemyCount=function() return enemies end,
            IsUnitHealthBelow=function(unit,pct)
                if unit=='target' then
                    assert(pct==20 or pct==35)
                    if targetUnknown then return nil end
                    return targetHealth < pct
                end
                assert(unit=='player' and pct==80)
                if healthUnknown then return nil end
                return health < pct
            end,
            IsUnitPowerBelow=function(unit,pct,pt)
                assert(unit=='player' and pt==0, 'must test mana explicitly')
                if manaUnknown then return nil end
                lastManaThreshold=pct
                return mana < pct
            end,
            IsSpellReady=function(id) return ready[id] end,
            HasRequiredAttackWeapon=function(id)
                if weaponUnknown then return nil end
                return missingWeapon~=id
            end,
            IsSpellUsable=function(id,failOpen) assert(failOpen==false); return usable[id] end,
            AbilityInRange=function(id) return ranges[id] end,
            IsSpellProcced=function() return proc end,
        }
        function Reset()
            C_Spell={
                GetSpellPowerCost=function(id) return costs[id] end,
                IsCurrentSpell=function(id) assert(id==6603); return running[id] end,
                IsAutoRepeatSpell=function(id) assert(id~=6603); return running[id] end,
            }
            running={}
            missingWeapon,weaponUnknown=nil,false
            forever, grouped, instance, pvp, ffa = true, false, false, false, false
            nativePick, executeLatch=false,false
            targetHealth,targetUnknown,enemies=19,false,1
            targetPlayer, controlled, dead, targetDead, boss = false, false, false, false, false
            classification, arch, offensive, proc = 'normal', 'st', true, false
            health, mana, healthUnknown, manaUnknown = 100, 30, false, false
            BlizzardAPI.GetManaRecoveryEstimate=function() return nil,'current unreadable' end
            secret={}
            known={[6603]=true}
            ready={[6603]=true,[5019]=true,[75]=true}
            usable={[6603]=true,[5019]=true,[75]=true}
            ranges={[6603]=true,[5019]=true,[75]=true}
            costs={[6603]={},[5019]={},[75]={},[686]={{type=0,cost=25}}}
            held, suppressed, blacklisted, manaCostCache, syntheticProcs, displacedPrimary = {}, {}, {}, {}, {}, {}
            cachedRotationList={686,5019,75,6603}
            SpellQueue._rotationIsCustom=false
            b={
                profile={efficiencyMode='solo',efficiencyManaThreshold=40},
                contextOrder='simc',inCombat=true,ctxDying=false,ctxArch='st',ctxEnemies=1,
                recommendedSpells={686,172,6603},spellCount=3,maxIcons=3,
                blacklist={},addedSpellIDs={},
            }
        end
    """)
    lua.execute("local IsSecretValue = BlizzardAPI.IsSecretValue\n" + group_helpers_lua())
    costs_start = source.index("local function CostsMana(")
    costs_end = source.index('\n--- "Too low on mana', costs_start)
    placement_start = source.index("local function PlaceQueueSpell(")
    placement_end = source.index("\nend", placement_start) + len("\nend")
    # SpellQueue.lua keeps the shared readers and buff upkeep; the efficiency, weapon and
    # pushback stages live in SpellQueueForever.lua (its body, past the header captures).
    stage_start = source.index("local function PushbackRead(")
    stage_end = source.index("\n--- Stage G", stage_start)
    forever = (ROOT / "SpellQueueForever.lua").read_text(encoding="utf-8")
    forever = forever[forever.index("-- Unabsorbed hits on the player"):]
    lua.execute("Upkeep = Upkeep or { DRAINING_POWER = {} }\n"
                + toggle_attacks_lua("SpellDB")
                + aura_clock_source(ROOT)
                + source[costs_start:costs_end] + "\n"
                + source[placement_start:placement_end] + "\n" + source[stage_start:stage_end]
                + "\n" + forever)
    run = lua.eval("""
        function(setup)
            Reset()
            assert(loadstring(setup))()
            local before=table.concat(b.recommendedSpells,',')
            SpellQueue._StageEfficiency(b)
            return b.recommendedSpells[1],lastCtx.efficiencyReason,
                before,table.concat(b.recommendedSpells,',')
        end
    """)
    blocked = {
        "equipment unreadable": "weaponUnknown=true",
        "default off": "b.profile.efficiencyMode=nil",
        "explicit off": "b.profile.efficiencyMode='off'",
        "group": "grouped=true",
        "unknown group": "grouped=nil",
        "instance": "instance=true",
        "unknown instance": "instance=nil",
        "PvP": "pvp=true",
        "free for all": "ffa=true",
        "unknown PvP": "pvp=nil",
        "secret PvP": "pvp=secret",
        "player target": "targetPlayer=true",
        "player pet target": "controlled=true",
        "unknown ownership": "controlled=nil",
        "dead player": "dead=true",
        "dead target": "targetDead=true",
        "custom list": "SpellQueue._rotationIsCustom=true",
        "exact order": "b.contextOrder='off'",
        "out of combat": "b.inCombat=false",
        "unknown enemy count": "b.ctxEnemies=nil",
        "zero detected enemies": "b.ctxEnemies=0",
        "two enemies": "b.ctxEnemies=2",
        "three enemies": "b.ctxEnemies=3",
        "multi context": "b.ctxArch='cleave'",
        "boss": "boss=true",
        "unknown boss": "boss=nil",
        "elite": "classification='elite'",
        "low health": "health=79",
        "unknown health": "healthUnknown=true",
        "mana boundary": "mana=40",
        "high mana": "mana=80",
        "unknown mana": "manaUnknown=true",
        "secret mana verdict": "BlizzardAPI.IsUnitPowerBelow=function() return secret end",
        "wrong mode": "b.profile.efficiencyMode='bad'",
        "invalid threshold": "b.profile.efficiencyManaThreshold='40'",
        "NaN threshold": "b.profile.efficiencyManaThreshold=0/0",
        "out of bounds threshold": "b.profile.efficiencyManaThreshold=101",
        "unclassified lead": "arch=nil",
        "AoE lead": "arch='aoe'",
        "utility lead": "offensive=false",
        "proc lead": "proc=true",
        "injected gap closer or proc": "syntheticProcs[686]=true",
        "unknown proc": "proc=nil",
        "wait lead": "b.recommendedSpells[1]=-999999999",
        "free lead": "costs[686]={}",
        "energy lead": "costs[686]={{type=3,cost=35}}",
        "rage lead": "costs[686]={{type=1,cost=20}}",
        "focus lead": "costs[686]={{type=2,cost=30}}",
        "runic power lead": "costs[686]={{type=6,cost=30}}",
        "combo point lead": "costs[686]={{type=4,cost=5}}",
        "health conversion lead": "costs[686]={{type=-2,cost=20}}",
        "unknown leading cost": "costs[686]=nil",
        "unlearned attack": "known[6603]=false",
        "blacklisted": "blacklisted[6603]=true",
        "held attack": "held[6603]=true",
        "caster filler": "suppressed[6603]=true",
        "unusable": "usable[6603]=false",
        "unknown usability": "usable[6603]=nil",
        "not ready": "ready[6603]=false",
        "unknown readiness": "ready[6603]=nil",
        "invalid attack costs": "costs[6603]='unknown'",
        "secret attack costs": "costs[6603]=secret",
        "denied attack costs": "C_Spell.GetSpellPowerCost=function(id) if id==6603 then error('denied') end; return costs[id] end",
        "missing attack cost API": "C_Spell.GetSpellPowerCost=nil",
        "secret cost": "costs[6603]={{cost=secret}}",
        "costs power": "costs[6603]={{cost=1}}",
        "fast regeneration": "BlizzardAPI.GetManaRecoveryEstimate=function() return 9,'readable',20 end",
        "full mana": "BlizzardAPI.GetManaRecoveryEstimate=function() return 0,'readable',0 end",
        "no mana resource": "BlizzardAPI.GetManaRecoveryEstimate=function() return nil,'no mana' end",
        "invalid recovery threshold": "b.profile.efficiencyRecoverySeconds=0",
        "invalid recovery type": "b.profile.efficiencyRecoverySeconds='10'",
        "invalid recovery NaN": "b.profile.efficiencyRecoverySeconds=0/0",
    }
    original_power = lua.globals().BlizzardAPI.IsUnitPowerBelow
    # A dying target only replaces the mana test: every other safety check still blocks.
    resource_only = {"mana boundary", "high mana", "unknown mana", "secret mana verdict",
                     "fast regeneration", "full mana"}
    blocked.update({"dying, " + label: "b.ctxDying=true; " + setup
                    for label, setup in list(blocked.items()) if label not in resource_only})
    for client in("forever=true; nativePick=false\n", "forever=false; nativePick=true\n"):
        for label, setup in blocked.items():
            lua.globals().BlizzardAPI.IsUnitPowerBelow = original_power
            lead, reason, before, after = run(client + setup)
            assert before == after, (client, label, lead, reason, before, after)
            assert reason != "conserve mana", (client, label, reason)
    lua.globals().BlizzardAPI.IsUnitPowerBelow = original_power
    allowed = [
        ("", "6603,686,172"),
        ("b.ctxDying=false; targetHealth=90", "6603,686,172"),
        # A dying normal target is finished with the free attack whatever the mana.
        ("b.ctxDying=true; mana=90", "6603,686,172"),
        ("b.ctxDying=true; BlizzardAPI.GetManaRecoveryEstimate=function() return 0,'readable',0 end",
         "6603,686,172"),
        ("costs[686]={{type=3,cost=0},{type=0,cost=25}}", "6603,686,172"),
        ("health=80; mana=39", "6603,686,172"),
        ("b.profile.efficiencyManaThreshold=nil", "6603,686,172"),
        ("mana=49; b.profile.efficiencyManaThreshold=50", "6603,686,172"),
        ("b.profile.efficiencyMode='always'; grouped=true; instance=true", "6603,686,172"),
        ("known[5019]=true", "5019,686,172"),
        ("known[5019]=true; missingWeapon=5019", "6603,686,172"),
        ("known[75]=true; missingWeapon=75", "6603,686,172"),
        ("known[5019]=true; ranges[6603]=false", "5019,686,172"),
        ("known[5019]=true; ranges[5019]=nil", "6603,686,172"),
        ("known[75]=true", "75,686,172"),
        ("b.recommendedSpells={686}; b.spellCount=1; b.maxIcons=1", "6603"),
        ("b.recommendedSpells={686}; b.spellCount=1", "6603,686"),
        ("cachedRotationList={686}", "6603,686,172"),
        ("cachedRotationList=nil", "6603,686,172"),
        ("ranges[6603]=nil", "6603,686,172"),
        ("ranges[6603]=false", "6603,686,172"),
        ("costs[6603]=nil; ranges[6603]=nil", "6603,686,172"),
        ("known[5019]=true; costs[5019]=nil", "5019,686,172"),
        ("known[75]=true; costs[75]=nil", "75,686,172"),
        ("mana=90; BlizzardAPI.GetManaRecoveryEstimate=function() return 10,'readable',20 end", "6603,686,172"),
        ("mana=90; BlizzardAPI.GetManaRecoveryEstimate=function() return 30,'readable',nil end", "6603,686,172"),
        ("mana=90; BlizzardAPI.GetManaRecoveryEstimate=function() return nil,'no combat regeneration',5 end", "6603,686,172"),
        ("known[5019]=true; ranges[5019]=false", "6603,686,172"),
        ("known[5019]=true; ranges[5019]=nil; ranges[6603]=false", "5019,686,172"),
        ("known[5019]=true; ranges[5019]=false; ranges[6603]=false", "5019,686,172"),
    ]
    for client in ("forever=true; nativePick=false\n", "forever=false; nativePick=true\n"):
        for setup, expected in allowed:
            _, reason, _, after = run(client + setup)
            assert after == expected and reason == "conserve mana", (client, setup, reason, after)
            assert len(after.split(",")) == len(set(after.split(","))), after
    for client in ("forever=true\n", "forever=false; nativePick=true\n"):
        for setup, expected, reason in [
            ("running[6603]=true", "-999999999,686,172", "wait for auto attack"),
            ("running[6603]=true; ranges[6603]=nil", "6603,686,172", "conserve mana"),
            ("running[6603]=true; ranges[6603]=false", "6603,686,172", "conserve mana"),
            ("running[6603]=secret", "6603,686,172", "conserve mana"),
            ("C_Spell.IsCurrentSpell=function() error('denied') end", "6603,686,172", "conserve mana"),
            ("known[5019]=true; running[5019]=true; known[6603]=false", "-999999999,686,172", "wait for auto attack"),
            ("known[75]=true; running[75]=true; known[6603]=false", "-999999999,686,172", "wait for auto attack"),
            ("known[5019]=true; running[6603]=true", "5019,686,172", "conserve mana"),
            ("known[5019]=true; running[5019]=true", "-999999999,686,172", "wait for auto attack"),
            ("known[5019]=true; running[5019]=true; running[6603]=true", "-999999999,686,172",
             "wait for auto attack"),
            ("known[5019]=true; running[5019]=true; ranges[5019]=false", "6603,686,172", "conserve mana"),
            ("running[6603]=true; b.maxIcons=1; b.spellCount=1; b.recommendedSpells={686}",
             "-999999999", "wait for auto attack"),
        ]:
            _, actual_reason, _, after = run(client + setup)
            assert (after, actual_reason) == (expected, reason), (client, setup, after, actual_reason)
            assert lua.globals().b.efficiencyWaiting == (reason == "wait for auto attack")
            # The display is told which running attack that wait stands for (it draws the
            # attack only where the swing state confirms it running, so never on Retail).
            if reason == "wait for auto attack":
                waited = lua.eval("SpellQueue._waitSpell")
                assert waited in (6603, 5019, 75) and lua.eval("running[%d]" % waited) is True, (setup, waited)
    safe_start = source.index("function SpellQueue._ApplySafeLead(")
    safe_end = source.index("\n--- Did the safe-lead", safe_start)
    lua.execute(source[safe_start:safe_end])
    lua.execute("""
        Reset()
        b.efficiencyWaiting=true; b.leadMode='safe'
        SpellQueue.SafeLeadCandidate=function() error('efficiency WAIT must not be overridden') end
        lastSpellIDs={SpellQueue.WAIT_SENTINEL,686}
        SpellQueue._ApplySafeLead(b)
        assert(lastSpellIDs[1]==SpellQueue.WAIT_SENTINEL)
    """)
    lead, reason, _, _ = run("forever=false; nativePick=true; b.primarySpellID=686; cachedRotationList={686}")
    assert lead == 6603 and reason == "conserve mana"
    assert lua.globals().displacedPrimary[686] is True, "native pick retains its displaced recommendation marker"
    run("ranges[6603]=nil; usable[5019]=false")
    ctx = lua.globals().lastCtx
    assert ctx.efficiencyManaBelow is True
    assert ctx.efficiencyRange == "unknown"
    assert "6603=eligible: unknown" in ctx.efficiencyCandidates
    assert "5019=not learned or unknown" in ctx.efficiencyCandidates
    assert ctx.efficiencyResourceDecision == "mana threshold fallback"
    run("known[5019]=true")
    assert "5019=eligible: in range" in ctx.efficiencyCandidates
    run("")
    assert "5019=not learned or unknown" in ctx.efficiencyCandidates
    assert "5019=eligible" not in ctx.efficiencyCandidates, "pooled diagnostics must not retain old candidates"
    run("BlizzardAPI.GetManaRecoveryEstimate=function() return 12,'readable',24 end")
    assert ctx.efficiencyFullSeconds == 12 and ctx.efficiencyBaseFullSeconds == 24
    run("b.profile.efficiencyMode='off'")
    assert ctx.efficiencyFullSeconds is None and ctx.efficiencyCandidates is None, "no stale evidence"
    assert ctx.efficiencyManaBelow is None
    for setup, verdict, reason in [
        ("mana=40", False, "mana at or above threshold"),
        ("manaUnknown=true", None, "mana threshold unreadable"),
    ]:
        _, actual_reason, _, _ = run(setup)
        assert actual_reason == reason
        assert ctx.efficiencyManaBelow == verdict
    # An exception must remain diagnosable and leave the queue untouched.
    _, reason, before, after = run("UnitIsPVP=function() error('denied') end")
    assert before == after and reason == "unsafe or unreadable units"
    lua.execute("function UnitIsPVP() return pvp end")
    context_start = source.index("function SpellQueue._StageContext(")
    context_end = source.index("\n--- Stage F", context_start)
    worthwhile_start = source.index("local function IsWorthwhileFight(")
    worthwhile_end = source.index("\nend\n", worthwhile_start) + len("\nend\n")
    lua.execute("IsLiveAttackableTarget = IsLiveAttackableTarget or function() return true end\n"
                + source[worthwhile_start:worthwhile_end].replace("local function", "function", 1))
    lua.execute(aura_clock_source(ROOT))
    # The context stage asks the shared fight-ending helper; load the real one.
    state = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")
    ending_start = state.index("BlizzardAPI.FIGHT_ENDING_TARGET_PCT = ")
    ending_end = state.index("\n--- The combat phase:", ending_start)
    lua.execute(state[ending_start:ending_end])
    lua.execute(source[context_start:context_end])
    for setup, expected in [
        ("", 6603),
        ("targetHealth=20", 6603),
        ("targetHealth=21", 6603),
        ("targetHealth=90", 6603),
        ("targetUnknown=true", 6603),
        ("enemies=0", 686),
        ("enemies=2", 686),
        ("enemies=3", 686),
        ("boss=true", 686),
    ]:
        lead, reason, _, _ = run(setup + "\nSpellQueue._StageContext(b)")
        assert lead == expected, (setup, lead, expected, reason)
    # A short group fight (the `group` gate's `short`): an ordinary enemy in a group, from the
    # pull on. Never alone, on an unread group, on a boss, in a pack or on a game-pick client.
    for setup, expected in [
        ("grouped=true", True), ("grouped=true;b.inCombat=false", True), ("grouped=false", False),
        ("grouped=nil", False), ("grouped=true;boss=true", False), ("grouped=true;enemies=2", False),
        ("grouped=true;nativePick=true;forever=false", False),
    ]:
        run(setup + "\nSpellQueue._StageContext(b)")
        got = lua.eval("SpellQueue._shortGroupTarget")
        assert got is expected, (setup, got, expected)
    # Melee reach is read only against an enemy that can still be attacked: a dead target reads
    # as out of reach, and sank every melee attack for a frame at each kill.
    lua.execute("""
        Reset()
        local savedWithin, savedLive = SpellDB.IsTargetWithin, IsLiveAttackableTarget
        SpellDB.IsTargetWithin = function() return false end
        IsLiveAttackableTarget = function() return liveTarget end
        liveTarget = true
        SpellQueue._StageContext(b)
        assert(b.ctxOutOfMelee == true, 'a live enemy beyond reach is out of melee')
        liveTarget = false
        SpellQueue._StageContext(b)
        assert(not b.ctxOutOfMelee, 'a dead target: reach unknown, nothing sinks')
        SpellDB.IsTargetWithin, IsLiveAttackableTarget = savedWithin, savedLive
    """)
    lua.execute("""
        for _,retail in ipairs({false,true}) do
            Reset()
            forever=not retail; nativePick=retail
            targetHealth=90; running[6603]=true
            local function build()
                b.recommendedSpells={686,172,6603}; b.spellCount=3
                SpellQueue._StageContext(b)
                SpellQueue._StageEfficiency(b)
            end
            build()
            assert(b.recommendedSpells[1]==SpellQueue.WAIT_SENTINEL)
            enemies=2
            build()
            assert(b.recommendedSpells[1]==686 and not b.efficiencyWaiting)
            assert(lastCtx.efficiencyReason=='enemy count not exactly one')
            enemies=1; b.primarySpellID=686; SpellDB.GetArch=function() return 'cleave' end
            build()
            assert(b.recommendedSpells[1]==686)
            assert(lastCtx.efficiencyReason=='multi-target context')
            SpellDB.GetArch=function() return arch end
            health=79
            build()
            assert(b.recommendedSpells[1]==686)
            assert(lastCtx.efficiencyReason=='health unsafe or unknown')
            health=100; mana=40
            build()
            assert(b.recommendedSpells[1]==686)
            assert(lastCtx.efficiencyReason=='mana at or above threshold')
        end
    """)
    recovery_source = (ROOT / "BlizzardAPI" / "StateHelpers.lua").read_text(encoding="utf-8")
    recovery_start = recovery_source.index("local function PlainRecoveryNumber(")
    recovery_end = recovery_source.index("\n--- Which band", recovery_start)
    lua.execute(recovery_source[recovery_start:recovery_end] + """
        actualRecovery=BlizzardAPI.GetManaRecoveryEstimate
        function UnitPower(unit,pt) assert(unit=='player' and pt==0); return current end
        function UnitPowerMax(unit,pt) assert(unit=='player' and pt==0); return maximum end
        function GetManaRegen() return base,casting end
    """)
    for setup, expected in [
        ("current=500; maximum=1000; base=100; casting=10; mana=90", 6603),
        ("current=500; maximum=1000; base=1; casting=100; mana=10", 686),
        ("current=500; maximum=1000; base=100; casting=0; mana=90", 6603),
        ("current=secret; maximum=1000; base=100; casting=10; mana=30", 6603),
        ("current=secret; maximum=1000; base=100; casting=10; mana=80", 686),
        ("current=0; maximum=0; base=0; casting=0", 686),
    ]:
        lead, reason, _, _ = run(setup + "\nBlizzardAPI.GetManaRecoveryEstimate=actualRecovery")
        assert lead == expected, (setup, lead, reason)
    assert source.index("SpellQueue._StageEfficiency(b)", source.index("function SpellQueue.GetCurrentSpellQueue")) < source.index(
        "SpellQueue._StageFinalize(b)", source.index("function SpellQueue.GetCurrentSpellQueue")
    )
    check_options()
    check_attack_equipment()
    check_eligibility_binding()
    check_recovery()
    check_engaged_count()
    print(f"efficiency: {len(blocked)} fail-closed cases and {len(allowed)} promotions per client, denied API and Lua 5.1 compile passed")
    print("efficiency: real options builders preserve defaults, stored overrides, off and ForceUpdate")
    print("efficiency: actual context stage conserves before execute health, rejects packs and bosses")
    print("efficiency: integrated real recovery helper favors combat rate over base and falls back on secret mana")


if __name__ == "__main__":
    main()
