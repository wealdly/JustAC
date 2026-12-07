# Forever macro conditionals, slash commands and console names

Research record, not player documentation. Measured 2026-12-06 on Forever build 1.60.1.71309,
UI source mirror `wow-ui-source-forever` at `e52e9b10` (the same build).

## Method

- Names come from `ConsoleGetAllCommands()` in the live client, recorded by section K of the
  standard capture (`HiddenCommandsSample` in the Research companion). The call lists only what
  the client chooses to report; names it withholds are not here.
- "Unreferenced" means the name appears nowhere as a token in the UI source Lua, XML or TOC
  files (API documentation excluded, case ignored): no settings screen or Blizzard UI code
  reads or writes it. It does not mean the value can be changed or that it does anything.
- Nothing here was set or tested. Treat every name as an untested lead.

## Macro conditionals

The conditional parser is client code and cannot be listed. Measured by `SecureCmdOptionParse`:
for a name it does not know the client prints "Unknown macro option: X" to chat and then treats
the name as true, so its "no" form reads false. Trying a guess therefore costs two chat lines.

Recognized (44): `actionbar` `advflyable` `bar` `bonusbar` `btn` `button` `canexitvehicle`
`channeling` `combat` `cursor` `dead` `equipped` `exists` `extrabar` `flyable` `flying` `form`
`group` `harm` `help` `house` `indoors` `known` `mod` `modifier` `mounted` `outdoors`
`overridebar` `party` `pet` `petbattle` `possessbar` `pvpcombat` `raid` `resting` `shapeshift`
`spec` `stance` `stealth` `swimming` `talent` `unithasvehicleui` `vehicleui` `worn`.

Unknown, tried once (do not retry without a new reason): Retail's `pvptalent`; and the guesses
`afk` `aggro` `ammo` `assist` `assisted` `attacking` `aura` `autoattack` `autoselfcast`
`autoshot` `bag` `boss` `buff` `casting` `city` `class` `classic` `combo` `cooldown` `debuff`
`delve` `dot` `dragonriding` `dualwield` `duel` `dungeon` `elite` `enemy` `energy` `era`
`execute` `falling` `focus` `forever` `friend` `gcd` `ghost` `gliding` `glyph` `hardcore`
`health` `housing` `inrange` `instance` `item` `learned` `level` `loading` `low` `macro` `mana`
`melee` `mouseover` `moving` `player` `power` `proc` `pvp` `queue` `race` `rage` `range`
`ranged` `rank` `ready` `role` `sanctuary` `selfcast` `shield` `sitting` `skyriding` `spell`
`spellknown` `stanceform` `swing` `tapped` `target` `taxi` `threat` `totem` `trained` `tree`
`twohand` `usable` `vehicle` `wand` `warmode` `world` `zone`.

## Slash commands without a handler

Game mode 1: 185 open, 67 secure, 14 chat types, 38 `SLASH_` texts with no handler in
`SlashCmdList`, the secure list or `ChatTypeInfo`. None of these keys appears in the UI source,
so the texts are leftover strings. Parameter strings, not commands: `STOPWATCH_PARAM_PAUSE`
`STOPWATCH_PARAM_PLAY` `STOPWATCH_PARAM_STOP` `CAA_SAY_RESOURCE_` `CAA_HELP_SAY_RESOURCE_`.

```text
/castglyph /usetalents /raidbrowser /clear /clearma /clearmt /token /share
/moderate /mute /unmute
/voice /v /pv /gv /cv
/ghelp /groster /glist /greplace /saveguildroster
/ffa /group /master /needbeforegreed /roundrobin /threshold
/teaminvite /teamquit /teamdisband /teamremove /teamcaptain
/makgora (text key DUEL_TO_THE_DEATH)
```

`/makgora`: the UI source registers a handler under the key `MAKGORA` (SlashCommands.lua) with a
Forever challenge popup; whether typing the command reaches it was not tested.

## Console names

Variable flags, read once through `C_CVar.GetCVarInfo` on 2026-12-06 (same build), shown in
brackets after a name: `R` read-only, `S` secure, `L` locked from the user, `A` stored per
account on the server, `C` stored per character on the server, `D` differed from its default on
the test character (a setting, not a property of the variable). No bracket means no flag, or one
of the 20 variables whose read failed (their names were not recorded). Values were never
recorded.

Totals: 1876 names, 1170 unreferenced.

| Kind | Category | Names | Unreferenced |
|---|---|---|---|
| command | Debug | 25 | 25 |
| command | Graphics | 25 | 21 |
| command | Console | 8 | 2 |
| command | Game | 9 | 8 |
| command | Default | 10 | 6 |
| variable | Debug | 45 | 39 |
| variable | Graphics | 180 | 159 |
| variable | None | 26 | 24 |
| variable | Console | 1 | 1 |
| variable | Game | 1178 | 620 |
| variable | Default | 308 | 231 |
| variable | Net | 7 | 6 |
| variable | Sound | 54 | 28 |

## Commands: Debug

Unreferenced (25):

```text
GxMemReport
GxSimulateEvent
NeighborhoodAddManager
NeighborhoodCancelInvitation
NeighborhoodGetInvites
NeighborhoodInviteResident
NeighborhoodRemoveManager
NeighborhoodSetName
NeighborhoodSetPublic
OfferNeighborhoodOwnership
PlayerDeclineHousingInvitation
PlayerGetHousingInvitation
physCreateForceField
physCulling
physCullingDist
physEnable
physEnableVegOverrides
physReset
physVegMinPushDist
physVegPosMaxPush
physVegPosPushAmt
physVegPosRelaxSpeed
physVegVelMaxPush
physVegVelSpeed
whois
```

Referenced by the UI source (0):

```text
(none)
```

## Commands: Graphics

Unreferenced (21):

```text
D3D11
D3D12
DefragmentGPU
FrameBufferCacheGpuFootprint
GetSwapChainSize
GetWindowSize
GxCurrentAPI
GxCurrentGPU
GxFrameStats
GxGetVideoMemory
GxIsPrism
GxListGPUs
GxLogFlush
GxLogFullGPUInfo
LogFps
SetGraphicsQuality
SetGraphicsQualityRAID
TakeScreenshot
ToggleWindowMode
vrsValarK
vrsValarSensitivityThreshold
```

Referenced by the UI source (4):

```text
GxRestart
UpdateWindow
reloadUI
showPlayer
```

## Commands: Console

Unreferenced (2):

```text
closeconsole
testOutput
```

Referenced by the UI source (6):

```text
clear
enable
fontcolor
fontsize
help
repeat
```

## Commands: Game

Unreferenced (8):

```text
ActionCam
GamePadListDevices
GamePadPlunderstormDefaults
UpdatePOI
WriteCustomizationOptions
clearSeenCustomizationChoices
clearSeenDelvesCurios
pitchLimit
```

Referenced by the UI source (1):

```text
spectate
```

## Commands: Default

Unreferenced (6):

```text
ResetChallengeMode
SetDifficulty
cvar_default
cvar_reset
cvarlist
fetchBleepProxies
```

Referenced by the UI source (4):

```text
logout
quit
set
ver
```

## Variables: Debug

Unreferenced (39):

```text
ClientCastDebug
ClientCastLimitDebug
DebugTorsoTwist
ErrorFilter
ErrorLevelMax
ErrorLevelMin
ForceGenerateSlug
InvalidateDeactivatedHandles
POIShiftComplete
SlugOpticalWeight
SplineOpt
UseSlug
addonLoadDebugging
consoleShowDebugMessages
consoleShowSpamMessages
developerLog
developerLogFilterDebug
developerLogFilterError
developerLogFilterFatal
developerLogFilterNormal
developerLogFilterSpam
developerLogFilterWarning
developerLogWriteToFile
disableUILoadErrorDialog
discordClientEnabled
enableSourceLocationLookup
frameScriptFunctionInheritanceWarningMode
fstack_preferParentKeys
fstack_showRaisedFrameLevels
incompleteQuestPriorityThresholdDelta
outlineMouseOverFadeDuration
outlineSelectionFadeDuration
outlineSoftInteractFadeDuration
persistMoveLogOnTransfer
scriptProfile
scriptWarnings [A]
showErrors
taintLog
taintLogObjectSecrets
```

Referenced by the UI source (6):

```text
Errors
fstack_enabled
fstack_showanchors
fstack_showhidden
fstack_showhighlight
fstack_showregions
```

## Variables: Graphics

Unreferenced (159):

```text
AllowSoftwareRenderer
AllowSoftwareRendererDX12
CMAA2HalfFloat
CMAA2Quality
DepthBasedOpacity
DriverVersionCheck
DynamicRenderScale
DynamicRenderScaleMin
FrameBufferCacheForceNoHeaps
GxAFRDevicesCount
GxPrismEnabled
HDRBrightness
HDRFactor
HDROutput
HDRPeakBrightness
HardwareCursor
LowLatencyMinInterval
M2ForceAdditiveParticleSort
M2UseInstancing
M2UseThreads
MaxCharacterComponentLoadStartsPerFrame
RAIDDepthBasedOpacity
RAIDParticulatesEnabled
RAIDRenderFormat
RAIDVolumeFog
RAIDclusteredShading
RAIDcomponentTextureLevel
RAIDentityLodDist
RAIDgroundEffectFade
RAIDlodObjectCullDist
RAIDparticleMTDensity
RAIDreflectionMode
RAIDshadowRt
RAIDshadowSoft
RAIDspellClutter
RAIDterrainMipLevel
RAIDworldBaseMip
RenderFormat
RenderScaleDowngradeBackgroundMinSize
RenderScaleDowngradeForegroundMinSize
SkyCloudLOD
TerrainLodDiv
animFrameSkipLOD
assaoAdaptiveQualityLimit
assaoBlurPassCount
assaoDetailShadowStrength
assaoFadeOutFrom
assaoFadeOutTo
assaoHorizonAngleThresh
assaoNormals
assaoRadius
assaoShadowClamp
assaoShadowMult
assaoShadowPower
assaoSharpness
assaoTemporalSSAngleOffset
assaoTemporalSSRadiusOffset
asyncHandlerTimeout
asyncThreadSleep
bloomEnable
bodyQuota
clusteredShading
componentCompress
componentEmissive
componentSpecular
componentTexCacheSize
componentTexLoadLimit
componentTextureLevel
componentThread
daltonize [S]
disableHorizonStart
dnMTUpdate
dynamicLod
entityLodDist
entityLodOffset
entityShadowFadeScale
ffxDeath
ffxGlow
ffxLingeringVenari
ffxNether
ffxVenari
forceClusteredShading
forceLODCheck
groundEffectFade
gxMTAlphaM2
gxMTAlphaPass
gxMTBeginDraw
gxMTDecals
gxMTDisable
gxMTLightShafts
gxMTMisc
gxMTOpaqueM2
gxMTOpaqueM2NoReflect
gxMTOpaqueWMO
gxMTOutlines
gxMTPrepass
gxMTRefraction
gxMTShadow
gxMTTerrain
gxMTTriggerOnBeginDrawComplete
gxMTVolFog
hotReloadModels
locateViewerMaxJobs
lodObjectCullDist
lodObjectMinSize
lodObjectSizeScale
maxFPSLoading
maxLightCount
maxLightDist
nearclip
occlusionMaxJobs
particleMTDensity
particulatesEnabled
reflectionDownscale
reflectionMode
rippleDetail
sceneOcclusionEnable
screenshotFormat
screenshotQuality
screenshotSizeOverride
showfootprintparticles
specular
spellClutter
ssaoMagicNormals
ssaoMagicThresholdHigh
ssaoMagicThresholdLow
streamingCameraLookAheadTime
streamingCameraMaxRadius
streamingCameraRadius
teleportMaxNoLoadDist
terrainMipLevel
textureErrorColors
useHDRBrightness
useHDRPeakBrightness
videoOptionsVersionDefault
volumeFog
volumeFogInterior
vrsParticles
vrsValarAlwaysOn
vrsValarEnvLuma
vrsValarGPUMode
vrsValarLPUseCornerSampling
vrsValarUseAsyncCompute
vrsValarUseMotionVectors
vrsValarUseWeberFechner
vrsValarWeberFechnerConstant
vrsWorldGeo
wmoDoodadDist
wmoLodDistScale
wmoPortalFadeScale
wmoPortalInteriorFade
worldBaseMip
worldIntersectMaxJobs
worldLoadSort
worldPreloadHighResTextures
worldPreloadNonCritical
worldPreloadNonCriticalTimeout
worldPreloadSort
worldViewCullMaxJobs
```

Referenced by the UI source (21):

```text
GxAdapter [D]
MSAAAlphaTest
MSAAQuality
RAIDsettingsEnabled
RenderScale
ResampleQuality
cameraFov
colorblindSimulator [S]
colorblindWeaknessFactor [S]
ffxAntiAliasingMode
linear
maxFPS [D]
maxFPSBk
particleDensity
physicsLevel
shadowRt
targetFPS
textureFilteringMode
useMaxFPS [D]
useMaxFPSBk
vrsValar
```

## Variables: None

Unreferenced (24):

```text
BlizzCon2026ColdSwapFeatureEnabled
BlizzCon2026Experience
KioskCanAutoDeleteCharacters [S]
KioskCanSessionExpire [S]
KioskCharacterTemplateSet1 [S]
KioskCharacterTemplateSet2 [S]
KioskLobbyKickSeconds [S]
PreventOsIdleSleep
ThreadPoolLimitHP
ThreadPoolLimitLP
ThreadPoolLimitMP
ThreadPoolPerThreadAllocator
alwaysShowRuneIcons [A]
housingExpertGizmos_Scale_FrameOffset
housingExpertGizmos_Scale_Snap
housingExpertGizmos_SnapOnHold
housingLayout_Camera_DefaultDistance
housingLayout_Camera_DragFriction
housingLayout_Camera_DragMomentum
housingLayout_Camera_MaxDistance
housingLayout_Camera_MaxDistanceIncr
housingLayout_Camera_MinDistance
housingLayout_Camera_Smoothness
housingLayout_Camera_Speed
```

Referenced by the UI source (2):

```text
InputDeviceInterfaceStyle
KioskWarmupSeconds [S]
```

## Variables: Console

Unreferenced (1):

```text
ConsoleKey
```

Referenced by the UI source (0):

```text
(none)
```

## Variables: Game

Unreferenced (620):

```text
AdvFlyingDynamicFOVEnabled
AllowSpectateMode
CameraFollowGamepadAdjustDelay [A]
CameraFollowGamepadAdjustEaseIn [A]
CameraFollowOnStick [A]
CameraFollowPitchOffset [A]
CameraFollowSnapCharacterAngle [A]
CameraFollowTargetCombat [A]
DriveDynamicFOVEnabled
DriveSwapReverseTurnDirection
EJDungeonDifficulty [C]
EJLootClass [CD]
EJLootSpec [C]
EJRaidDifficulty [C]
EJSelectedTier [C]
EmitterCombatRange [A]
EmpowerMinHoldStagePercent [A]
EmpowerTapControlsReleaseThreshold [A]
EnableBlinkApplicationIcon
GamePadBackend
GamepadCameraSavedDistance [C]
GamepadCameraSavedPetBattleDistance [C]
GamepadCameraSavedPitch [C]
GamepadCameraSavedVehicleDistance [C]
GamepadConstrainedGroundTargetDistanceYds
GamepadConstrainedGroundTargetEnabled [L]
GamepadConstrainedGroundTargetMaxRange [L]
GamepadPreferScreenTargeting [C]
GamepadRaidTargetingStyle [C]
GamepadTargetingAnalogDeadzone
GamepadTargetingAnalogPullbackThreshold
ImpactModelCollisionMelee
ImpactModelCollisionMissile
ImpactModelCollisionRanged
MouseHiddenInRelativeMode
NonEmitterCombatRange [A]
ObjectSelectionCircle
SmartNavigationCursorAnchor
SmartNavigationCursorAppearance
SmartNavigationCursorButtonAnchor
SmartNavigationCursorFlipHorizontal
SmartNavigationCursorFlipVertical
SmartNavigationCursorRotationAngle
SmartNavigationCursorScale
SoftTargetEnemyRange [SC]
SoftTargetFriendRange [C]
SoftTargetInteractOnlyInRange [A]
SoftTargetInteractRangeIsHard [A]
SoftTargetNameplateFriend [A]
SoftTargetTooltipDurationMs [A]
SoftTargetTooltipLocked [A]
SoftTargetWorldtextFarDist [A]
SoftTargetWorldtextNearDist [A]
SoftTargetWorldtextNearScale [A]
SoftTargetWorldtextSize [AD]
SpellQueueWindow [A]
TargetNearestUseNew
TargetPriorityCombatLock
TargetPriorityCombatLockContextualRelaxation
TargetPriorityCombatLockHighlight
TargetPriorityPvp
UnitNameForceHideMinus [A]
UnitNameGuildTitle [A]
UnitNamePlayerPVPTitle [A]
UseKeyHeldSpellErrorPollTime [LA]
WorldTextCritScreenY_v2
WorldTextGravity_v2
WorldTextMinAlpha_v2
WorldTextNonRandomZ_v2
WorldTextRampDuration_v2
WorldTextRampPowCrit_v2
WorldTextRampPow_v2
WorldTextRandomXY_v2
WorldTextRandomZMax_v2
WorldTextRandomZMin_v2
WorldTextScale_v2
WorldTextScreenY_v2
WorldTextStartPosRandomness_v2
accountNeedsTurnStrafeDialog [LA]
acknowledgedArrowCallouts [C]
actionedAdventureJournalEntries [LA]
addonChallengeModeRestrictionsForced
addonChatRestrictionsForced
addonCombatRestrictionsForced
addonEncounterRestrictionsForced
addonMapRestrictionsForced
addonPerformanceMsgError
addonPerformanceMsgOverall
addonPvPMatchRestrictionsForced
agentUID [D]
assistAttack [C]
autoCompleteResortNamesOnRecency [A]
autoCompleteUseContext [A]
autoCompleteWhenEditingFromCenter [A]
autoDismount [A]
autoFilledMultiCastSlots [C]
autoLootRate [CD]
autoQuestPopUps [C]
autoQuestProgress [A]
autoStand [SA]
autoUnshift [SA]
cameraBobbingSmoothSpeed [A]
cameraCustomViewSmoothing [A]
cameraDistanceRateMult [A]
cameraDive [A]
cameraFoVSmoothSpeed [A]
cameraGroundSmoothSpeed [A]
cameraHeightIgnoreStandState [A]
cameraIndirectOffset [A]
cameraIndirectVisibility [A]
cameraPitchSmoothMax [A]
cameraPitchSmoothMin [A]
cameraPivotDXMax [A]
cameraPivotDYMin [A]
cameraSavedDistance [CD]
cameraSavedPetBattleDistance [C]
cameraSavedPitch [CD]
cameraSavedVehicleDistance [C]
cameraSmooth [A]
cameraSmoothAlwaysFearDelay [A]
cameraSmoothAlwaysFearFactor [A]
cameraSmoothAlwaysIdleDelay [A]
cameraSmoothAlwaysIdleFactor [A]
cameraSmoothAlwaysMoveDelay [A]
cameraSmoothAlwaysMoveFactor [A]
cameraSmoothAlwaysStopDelay [A]
cameraSmoothAlwaysStopFactor [A]
cameraSmoothAlwaysStrafeDelay [A]
cameraSmoothAlwaysStrafeFactor [A]
cameraSmoothAlwaysTrackDelay [A]
cameraSmoothAlwaysTrackFactor [A]
cameraSmoothAlwaysTurnDelay [A]
cameraSmoothAlwaysTurnFactor [A]
cameraSmoothNeverFearDelay [A]
cameraSmoothNeverFearFactor [A]
cameraSmoothNeverIdleDelay [A]
cameraSmoothNeverIdleFactor [A]
cameraSmoothNeverMoveDelay [A]
cameraSmoothNeverMoveFactor [A]
cameraSmoothNeverStopDelay [A]
cameraSmoothNeverStopFactor [A]
cameraSmoothNeverStrafeDelay [A]
cameraSmoothNeverStrafeFactor [A]
cameraSmoothNeverTrackDelay [A]
cameraSmoothNeverTrackFactor [A]
cameraSmoothNeverTurnDelay [A]
cameraSmoothNeverTurnFactor [A]
cameraSmoothPitch [A]
cameraSmoothSmartFearDelay [A]
cameraSmoothSmartFearFactor [A]
cameraSmoothSmartIdleDelay [A]
cameraSmoothSmartIdleFactor [A]
cameraSmoothSmartMoveDelay [A]
cameraSmoothSmartMoveFactor [A]
cameraSmoothSmartStopDelay [A]
cameraSmoothSmartStopFactor [A]
cameraSmoothSmartStrafeDelay [A]
cameraSmoothSmartStrafeFactor [A]
cameraSmoothSmartTrackDelay [A]
cameraSmoothSmartTrackFactor [A]
cameraSmoothSmartTurnDelay [A]
cameraSmoothSmartTurnFactor [A]
cameraSmoothSmarterFearDelay [A]
cameraSmoothSmarterFearFactor [A]
cameraSmoothSmarterIdleDelay [A]
cameraSmoothSmarterIdleFactor [A]
cameraSmoothSmarterMoveDelay [A]
cameraSmoothSmarterMoveFactor [A]
cameraSmoothSmarterStopDelay [A]
cameraSmoothSmarterStopFactor [A]
cameraSmoothSmarterStrafeDelay [A]
cameraSmoothSmarterStrafeFactor [A]
cameraSmoothSmarterTrackDelay [A]
cameraSmoothSmarterTrackFactor [A]
cameraSmoothSmarterTurnDelay [A]
cameraSmoothSmarterTurnFactor [A]
cameraSmoothSplineFearDelay [A]
cameraSmoothSplineFearFactor [A]
cameraSmoothSplineIdleDelay [A]
cameraSmoothSplineIdleFactor [A]
cameraSmoothSplineMoveDelay [A]
cameraSmoothSplineMoveFactor [A]
cameraSmoothSplineStopDelay [A]
cameraSmoothSplineStopFactor [A]
cameraSmoothSplineStrafeDelay [A]
cameraSmoothSplineStrafeFactor [A]
cameraSmoothSplineTrackDelay [A]
cameraSmoothSplineTrackFactor [A]
cameraSmoothSplineTurnDelay [A]
cameraSmoothSplineTurnFactor [A]
cameraSmoothTimeMax [A]
cameraSmoothTimeMin [A]
cameraSmoothViewDataAlwaysDistanceDelay [A]
cameraSmoothViewDataAlwaysDistanceFactor [A]
cameraSmoothViewDataAlwaysPitchDelay [A]
cameraSmoothViewDataAlwaysPitchFactor [A]
cameraSmoothViewDataAlwaysYawDelay [A]
cameraSmoothViewDataAlwaysYawFactor [A]
cameraSmoothViewDataNeverDistanceDelay [A]
cameraSmoothViewDataNeverDistanceFactor [A]
cameraSmoothViewDataNeverPitchDelay [A]
cameraSmoothViewDataNeverPitchFactor [A]
cameraSmoothViewDataNeverYawDelay [A]
cameraSmoothViewDataNeverYawFactor [A]
cameraSmoothViewDataSmartDistanceDelay [A]
cameraSmoothViewDataSmartDistanceFactor [A]
cameraSmoothViewDataSmartPitchDelay [A]
cameraSmoothViewDataSmartPitchFactor [A]
cameraSmoothViewDataSmartYawDelay [A]
cameraSmoothViewDataSmartYawFactor [A]
cameraSmoothViewDataSmarterDistanceDelay [A]
cameraSmoothViewDataSmarterDistanceFactor [A]
cameraSmoothViewDataSmarterPitchDelay [A]
cameraSmoothViewDataSmarterPitchFactor [A]
cameraSmoothViewDataSmarterYawDelay [A]
cameraSmoothViewDataSmarterYawFactor [A]
cameraSmoothViewDataSplineDistanceDelay [A]
cameraSmoothViewDataSplineDistanceFactor [A]
cameraSmoothViewDataSplinePitchDelay [A]
cameraSmoothViewDataSplinePitchFactor [A]
cameraSmoothViewDataSplineYawDelay [A]
cameraSmoothViewDataSplineYawFactor [A]
cameraSmoothYaw [A]
cameraSubmergePitch [A]
cameraSurfacePitch [A]
cameraTargetSmoothSpeed [A]
cameraTerrainTiltAlwaysFallAbsorb [A]
cameraTerrainTiltAlwaysFallDelay [A]
cameraTerrainTiltAlwaysFallFactor [A]
cameraTerrainTiltAlwaysFearAbsorb [A]
cameraTerrainTiltAlwaysFearDelay [A]
cameraTerrainTiltAlwaysFearFactor [A]
cameraTerrainTiltAlwaysIdleAbsorb [A]
cameraTerrainTiltAlwaysIdleDelay [A]
cameraTerrainTiltAlwaysIdleFactor [A]
cameraTerrainTiltAlwaysJumpAbsorb [A]
cameraTerrainTiltAlwaysJumpDelay [A]
cameraTerrainTiltAlwaysJumpFactor [A]
cameraTerrainTiltAlwaysMoveAbsorb [A]
cameraTerrainTiltAlwaysMoveDelay [A]
cameraTerrainTiltAlwaysMoveFactor [A]
cameraTerrainTiltAlwaysStrafeAbsorb [A]
cameraTerrainTiltAlwaysStrafeDelay [A]
cameraTerrainTiltAlwaysStrafeFactor [A]
cameraTerrainTiltAlwaysSwimAbsorb [A]
cameraTerrainTiltAlwaysSwimDelay [A]
cameraTerrainTiltAlwaysSwimFactor [A]
cameraTerrainTiltAlwaysTaxiAbsorb [A]
cameraTerrainTiltAlwaysTaxiDelay [A]
cameraTerrainTiltAlwaysTaxiFactor [A]
cameraTerrainTiltAlwaysTrackAbsorb [A]
cameraTerrainTiltAlwaysTrackDelay [A]
cameraTerrainTiltAlwaysTrackFactor [A]
cameraTerrainTiltAlwaysTurnAbsorb [A]
cameraTerrainTiltAlwaysTurnDelay [A]
cameraTerrainTiltAlwaysTurnFactor [A]
cameraTerrainTiltNeverFallAbsorb [A]
cameraTerrainTiltNeverFallDelay [A]
cameraTerrainTiltNeverFallFactor [A]
cameraTerrainTiltNeverFearAbsorb [A]
cameraTerrainTiltNeverFearDelay [A]
cameraTerrainTiltNeverFearFactor [A]
cameraTerrainTiltNeverIdleAbsorb [A]
cameraTerrainTiltNeverIdleDelay [A]
cameraTerrainTiltNeverIdleFactor [A]
cameraTerrainTiltNeverJumpAbsorb [A]
cameraTerrainTiltNeverJumpDelay [A]
cameraTerrainTiltNeverJumpFactor [A]
cameraTerrainTiltNeverMoveAbsorb [A]
cameraTerrainTiltNeverMoveDelay [A]
cameraTerrainTiltNeverMoveFactor [A]
cameraTerrainTiltNeverStrafeAbsorb [A]
cameraTerrainTiltNeverStrafeDelay [A]
cameraTerrainTiltNeverStrafeFactor [A]
cameraTerrainTiltNeverSwimAbsorb [A]
cameraTerrainTiltNeverSwimDelay [A]
cameraTerrainTiltNeverSwimFactor [A]
cameraTerrainTiltNeverTaxiAbsorb [A]
cameraTerrainTiltNeverTaxiDelay [A]
cameraTerrainTiltNeverTaxiFactor [A]
cameraTerrainTiltNeverTrackAbsorb [A]
cameraTerrainTiltNeverTrackDelay [A]
cameraTerrainTiltNeverTrackFactor [A]
cameraTerrainTiltNeverTurnAbsorb [A]
cameraTerrainTiltNeverTurnDelay [A]
cameraTerrainTiltNeverTurnFactor [A]
cameraTerrainTiltSmartFallAbsorb [A]
cameraTerrainTiltSmartFallDelay [A]
cameraTerrainTiltSmartFallFactor [A]
cameraTerrainTiltSmartFearAbsorb [A]
cameraTerrainTiltSmartFearDelay [A]
cameraTerrainTiltSmartFearFactor [A]
cameraTerrainTiltSmartIdleAbsorb [A]
cameraTerrainTiltSmartIdleDelay [A]
cameraTerrainTiltSmartIdleFactor [A]
cameraTerrainTiltSmartJumpAbsorb [A]
cameraTerrainTiltSmartJumpDelay [A]
cameraTerrainTiltSmartJumpFactor [A]
cameraTerrainTiltSmartMoveAbsorb [A]
cameraTerrainTiltSmartMoveDelay [A]
cameraTerrainTiltSmartMoveFactor [A]
cameraTerrainTiltSmartStrafeAbsorb [A]
cameraTerrainTiltSmartStrafeDelay [A]
cameraTerrainTiltSmartStrafeFactor [A]
cameraTerrainTiltSmartSwimAbsorb [A]
cameraTerrainTiltSmartSwimDelay [A]
cameraTerrainTiltSmartSwimFactor [A]
cameraTerrainTiltSmartTaxiAbsorb [A]
cameraTerrainTiltSmartTaxiDelay [A]
cameraTerrainTiltSmartTaxiFactor [A]
cameraTerrainTiltSmartTrackAbsorb [A]
cameraTerrainTiltSmartTrackDelay [A]
cameraTerrainTiltSmartTrackFactor [A]
cameraTerrainTiltSmartTurnAbsorb [A]
cameraTerrainTiltSmartTurnDelay [A]
cameraTerrainTiltSmartTurnFactor [A]
cameraTerrainTiltSmarterFallAbsorb [A]
cameraTerrainTiltSmarterFallDelay [A]
cameraTerrainTiltSmarterFallFactor [A]
cameraTerrainTiltSmarterFearAbsorb [A]
cameraTerrainTiltSmarterFearDelay [A]
cameraTerrainTiltSmarterFearFactor [A]
cameraTerrainTiltSmarterIdleAbsorb [A]
cameraTerrainTiltSmarterIdleDelay [A]
cameraTerrainTiltSmarterIdleFactor [A]
cameraTerrainTiltSmarterJumpAbsorb [A]
cameraTerrainTiltSmarterJumpDelay [A]
cameraTerrainTiltSmarterJumpFactor [A]
cameraTerrainTiltSmarterMoveAbsorb [A]
cameraTerrainTiltSmarterMoveDelay [A]
cameraTerrainTiltSmarterMoveFactor [A]
cameraTerrainTiltSmarterStrafeAbsorb [A]
cameraTerrainTiltSmarterStrafeDelay [A]
cameraTerrainTiltSmarterStrafeFactor [A]
cameraTerrainTiltSmarterSwimAbsorb [A]
cameraTerrainTiltSmarterSwimDelay [A]
cameraTerrainTiltSmarterSwimFactor [A]
cameraTerrainTiltSmarterTaxiAbsorb [A]
cameraTerrainTiltSmarterTaxiDelay [A]
cameraTerrainTiltSmarterTaxiFactor [A]
cameraTerrainTiltSmarterTrackAbsorb [A]
cameraTerrainTiltSmarterTrackDelay [A]
cameraTerrainTiltSmarterTrackFactor [A]
cameraTerrainTiltSmarterTurnAbsorb [A]
cameraTerrainTiltSmarterTurnDelay [A]
cameraTerrainTiltSmarterTurnFactor [A]
cameraTerrainTiltSplineFallAbsorb [A]
cameraTerrainTiltSplineFallDelay [A]
cameraTerrainTiltSplineFallFactor [A]
cameraTerrainTiltSplineFearAbsorb [A]
cameraTerrainTiltSplineFearDelay [A]
cameraTerrainTiltSplineFearFactor [A]
cameraTerrainTiltSplineIdleAbsorb [A]
cameraTerrainTiltSplineIdleDelay [A]
cameraTerrainTiltSplineIdleFactor [A]
cameraTerrainTiltSplineJumpAbsorb [A]
cameraTerrainTiltSplineJumpDelay [A]
cameraTerrainTiltSplineJumpFactor [A]
cameraTerrainTiltSplineMoveAbsorb [A]
cameraTerrainTiltSplineMoveDelay [A]
cameraTerrainTiltSplineMoveFactor [A]
cameraTerrainTiltSplineStrafeAbsorb [A]
cameraTerrainTiltSplineStrafeDelay [A]
cameraTerrainTiltSplineStrafeFactor [A]
cameraTerrainTiltSplineSwimAbsorb [A]
cameraTerrainTiltSplineSwimDelay [A]
cameraTerrainTiltSplineSwimFactor [A]
cameraTerrainTiltSplineTaxiAbsorb [A]
cameraTerrainTiltSplineTaxiDelay [A]
cameraTerrainTiltSplineTaxiFactor [A]
cameraTerrainTiltSplineTrackAbsorb [A]
cameraTerrainTiltSplineTrackDelay [A]
cameraTerrainTiltSplineTrackFactor [A]
cameraTerrainTiltSplineTurnAbsorb [A]
cameraTerrainTiltSplineTurnDelay [A]
cameraTerrainTiltSplineTurnFactor [A]
cameraTerrainTiltTimeMax [A]
cameraTerrainTiltTimeMin [A]
cameraView [A]
cameraViewBlendStyle [A]
cameraYawSmoothMax [A]
cameraYawSmoothMin [A]
cameraZSmooth [A]
canUseQuestItemWithLeftClick
categorizeTrainerUI [A]
characterNeedsTurnStrafeDialog [LC]
characterSocialRestrictionSettingsApplied [LC]
checkAddonVersion
clubFinderCacheExpiry
clubFinderCachePendingExpiry
clubFinderPlayerLanguageSettings [C]
clubFinderPlayerSettings [C]
collapsedCurrencyCategoryDefaults [LCD]
collapsedReputationHeaderDefaults [C]
colorChatNamesByClass [A]
combatLogRetentionTime [A]
combatLogUniqueFilename
comboPointLocation
craftingOrdersOnlyPreferredArmorCollectable
currencyCategoriesCollapsed [LCD]
currentGameMode [D]
deemphasizeOffspecPrimaryStats [A]
defaultReputationSortType [A]
disableAELooting
disableUserAddonsByDefault
displayWorldPVPObjectives [A]
dontShowEquipmentSetsOnItems [A]
emphasizeMySpellEffects [A]
enableAssetTracking
enableMultiActionBars [CD]
enablePetBattleFloatingCombatText_v2
enableQuestCacheLogging
encounterTimelineShowSequenceCount [A]
encounterWarningsDefaultMessageDuration [A]
engineSurvey [D]
engineSurveyPatch [D]
eventReminders [LC]
findYourselfAnywhereOnlyInCombat [A]
findYourselfInBG [A]
findYourselfInBGOnlyInCombat [A]
findYourselfInRaid [A]
findYourselfInRaidOnlyInCombat [A]
flaggedTutorials [LAD]
flightAngleLookAhead
floatingCombatTextAuraFade_v2
floatingCombatTextCombatDamageAllAutos_v2
floatingCombatTextCombatDamageDirectionalOffset_v2
floatingCombatTextCombatDamageDirectionalScale_v2
floatingCombatTextPetMeleeDamage_v2
floatingCombatTextPetSpellDamage_v2
garrisonCompleteTalent [SC]
garrisonCompleteTalentType [SC]
guildNewsFilter [LC]
guildRewardsCategory [C]
guildRewardsUsable [C]
guildShowOffline [A]
hardTrackedQuests [LCD]
hardTrackedWorldQuests [LCD]
hardcoreDeathAlertType [A]
hardcoreDeathChatType [A]
hasSelectedExperiencePreset [D]
heirloomCollectedFilters [LA]
heirloomSourceFilters [LA]
houseExterior_Hide_Decor [A]
housingDecorFreePlaceEnabled [A]
housingDecorGridSnapEnabled [A]
housingDecorGridVisible [A]
imageSharingPublishCooldown [R]
interactQuestItems [A]
lastAddonVersion
lastAttemptedExternalEventURLHash [LA]
lastRenownForCovenant1 [C]
lastRenownForCovenant2 [C]
lastRenownForCovenant3 [C]
lastRenownForCovenant4 [C]
lastRenownForDelvesSeason [A]
lastTransmogCustomSetIDSpec1 [C]
lastTransmogCustomSetIDSpec2 [C]
lastTransmogCustomSetIDSpec3 [C]
lastTransmogCustomSetIDSpec4 [C]
lastTransmogOutfitIDNoSpec [C]
latestSplashScreen [SC]
latestTransmogSetSource [LC]
launchAgent
lfdCollapsedHeaders [LC]
lfdSelectedDungeons [LC]
lfgListAdvancedFilterMinRating [LA]
lfgListAdvancedFilterRemovedActivities [LA]
lfgListAdvancedFilters [LA]
lfgListAdvancedFiltersVersion [LA]
lfgListSearchLanguages [LA]
lfgSelectedRoles [LCD]
lossOfControlDisarm [C]
lossOfControlFull [C]
lossOfControlInterrupt [C]
lossOfControlRoot [C]
lossOfControlSilence [C]
luaErrorExceptions
minFontHeight
minimapInsideZoom [CD]
minimapPortalMax
minimapShapeshiftTracking [LCD]
minimapTrackingClosestOnly
minimapZoom [CD]
missingTransmogSourceInItemTooltips [C]
mountJournalGeneralFilters [LA]
mountJournalSourcesFilter [LA]
mountJournalTypeFilter [LA]
mouseAcceleration
mouseInvertYaw [A]
nameplateBottomInset [S]
nameplateCheckDistanceForTarget [S]
nameplateGameObjectMaxDistance [SC]
nameplateMaxAlpha [SC]
nameplateMaxAlphaDistance [SC]
nameplateMaxDistance [SC]
nameplateMaxScaleDistance [SC]
nameplateMinAlphaDistance [SC]
nameplateMinScaleDistance [SC]
nameplateMotionSpeed [S]
nameplateNotSelectedAlpha [S]
nameplateOtherAtBase [SA]
nameplateOverlapH [S]
nameplateOverlapV [S]
nameplatePlayRemovalAnimation [S]
nameplatePlayerMaxDistance [SC]
nameplateSelectedAlpha [SC]
nameplateSimplifiedScale [S]
nameplateTargetBehindMaxDistance [SC]
nameplateTargetRadialPosition [SA]
nameplateTopInset [S]
numCurrencyCategories [CD]
numReputationHeaders [CD]
optOutIngameSurveys [A]
outdoorMinAltitudeDistance
outlineModeShowLootEffectWhenDisabled [A]
pathSmoothing
petJournalFilterVersion [LAD]
petJournalFilters [LA]
petJournalSort [LA]
petJournalSourceFilters [LA]
petJournalTypeFilters [LA]
playerColorOverrides [AD]
preloadPlayerModels
pvpSelectedRoles [LC]
raidFramesHeight [C]
raidFramesPosition [C]
raidFramesWidth [C]
raidOptionKeepGroupsTogether [C]
raidOptionLocked [C]
raidOptionShowBorders [C]
raidOptionSortMode [C]
rawMouseEnable
reputationsCollapsed [CD]
secureAbilityToggle [A]
seenAgeVerificationRestrictionState [LA]
seenAsiaCharacterUpgradePopup [SA]
seenCharacterUpgradePopup
seenConfigurationWarnings
seenExpansionTrialPopup
seenRegionalChatDisabled [LA]
serviceTypeFilter [A]
showAllItemsInTransmog
showLootSpam [A]
showMaxLevelAnnouncements [A]
showOutfitDetails [C]
showTaxiNodeLearnedIcon
showToastConversation [A]
showVKeyCastbarOnlyOnTarget [C]
showVKeyCastbarSpellName [C]
smoothUnitPhasing
smoothUnitPhasingActorPurgatoryTimeMs
smoothUnitPhasingAliveTimeoutMs
smoothUnitPhasingDestroyedPurgatoryTimeMs
smoothUnitPhasingDistThreshold
smoothUnitPhasingEnableAlive
smoothUnitPhasingUnseenPurgatoryTimeMs
smoothUnitPhasingVehicleExtraTimeoutMs
sortDiskReads
spellVisualDensityFilterSetting
stopAutoAttackOnTargetChange [C]
superTrackerDist [A]
talentPointsSpent [A]
targetHighlightAlwaysShown [A]
test_cameraDynamicPitch
test_cameraDynamicPitchBaseFovPad
test_cameraDynamicPitchBaseFovPadDownScale
test_cameraDynamicPitchBaseFovPadFlying
test_cameraDynamicPitchSmartPivotCutoffDist
test_cameraHeadMovementDeadZone
test_cameraHeadMovementFirstPersonDampRate
test_cameraHeadMovementMovingDampRate
test_cameraHeadMovementMovingStrength
test_cameraHeadMovementRangeScale
test_cameraHeadMovementStandingDampRate
test_cameraHeadMovementStandingStrength
test_cameraHeadMovementStrength
test_cameraOverShoulder
test_cameraTargetFocusEnemyEnable
test_cameraTargetFocusEnemyStrengthPitch
test_cameraTargetFocusEnemyStrengthYaw
test_cameraTargetFocusInteractEnable
test_cameraTargetFocusInteractStrengthPitch
test_cameraTargetFocusInteractStrengthYaw
threatPlaySounds [A]
threatWorldText [A]
tooltipPointsShowMinAndMax
tooltipShowAuraCasterNames [A]
tooltipShowAuraSpellIDs [A]
toyBoxCollectedFilters [LAD]
toyBoxExpansionFilters [LA]
toyBoxSourceFilters [LA]
trackedInitiativeTasks [LC]
trackedProfessionRecipes [LCD]
trackedProfessionRecraftRecipes [LCD]
trackedQuests [LC]
trackedWorldQuests [LCD]
transmogDebug [A]
transmogShowID [A]
transmogrifySetsFilters [LA]
transmogrifyShowCollected [LA]
transmogrifyShowUncollected [LA]
transmogrifySourceFilters [LA]
uiScaleMultiplier [S]
unitClutter
unitClutterInstancesOnly
unitClutterPlayerThreshold
unitFacingPlayerDeadZoneDeg
unitsLookAtPlayers
unlockedMajorFactions [LC]
useCommentatorSelectionCircles
validateFrameXML
violenceLevel [A]
wardrobeSetsFilters [LA]
wardrobeShowAllFactions [C]
wardrobeShowAllRaces [C]
wardrobeShowCollected [LA]
wardrobeShowUncollected [LA]
wardrobeSourceFilters [LA]
winePlatformTTS
```

Referenced by the UI source (558):

```text
ActionButtonUseKeyDown [SA]
ActionButtonUseKeyHeldSpell [SA]
AutoPushSpellToActionBar [C]
CAADebuffSelfAlert [A]
CAAEnabled [A]
CAAInterruptCast [A]
CAAInterruptCastSuccess [A]
CAAPartyHealthFrequency [A]
CAAPartyHealthPercent [A]
CAAPartyHealthVoice [A]
CAAPartyHealthVolume [A]
CAAPlayerCastFormat [A]
CAAPlayerCastMinTime [A]
CAAPlayerCastMode [A]
CAAPlayerCastThrottle [A]
CAAPlayerCastVoice [A]
CAAPlayerCastVolume [A]
CAAPlayerHealthFormat [A]
CAAPlayerHealthPercent [A]
CAAPlayerHealthThrottle [A]
CAAPlayerHealthVoice [A]
CAAPlayerHealthVolume [A]
CAAPulsePlayerHealthPercent [A]
CAAPulsePlayerHealthVolume [A]
CAAResource1Formats [C]
CAAResource1Percents [C]
CAAResource1Throttle [C]
CAAResource1Voice [C]
CAAResource1Volume [C]
CAAResource2Formats [C]
CAAResource2Percents [C]
CAAResource2Throttle [C]
CAAResource2Voice [C]
CAAResource2Volume [C]
CAASayCombatEnd [A]
CAASayCombatStart [A]
CAASayIfTargeted [C]
CAASayTargetName [A]
CAASayYourDebuffs [A]
CAASayYourDebuffsFormat [A]
CAASayYourDebuffsMinDuration [A]
CAASayYourDebuffsVoice [A]
CAASayYourDebuffsVolume [A]
CAASpeed [A]
CAATargetCastFormat [A]
CAATargetCastMinTime [A]
CAATargetCastMode [A]
CAATargetCastThrottle [A]
CAATargetCastVoice [A]
CAATargetCastVolume [A]
CAATargetDeathBehavior [A]
CAATargetHealthFormat [A]
CAATargetHealthPercent [A]
CAATargetHealthThrottle [A]
CAATargetHealthVoice [A]
CAATargetHealthVolume [A]
CAAVoice [A]
CAAVolume [A]
CameraFollowPitchDeadZone [A]
CameraFollowPitchSpeed [A]
CameraFollowPitchStrength [A]
CameraFollowYawSpeed [A]
CameraKeepCharacterCentered [AD]
CameraReduceUnexpectedMovement [AD]
DisableAdvancedFlyingFullScreenEffects [A]
DisableAdvancedFlyingVelocityVFX [A]
GamePadBackPedalThreshold
GamePadCameraPitchSpeed
GamePadCameraYawSpeed
GamePadFaceMovementFreeFlying
GamePadFaceMovementMount
GamePadFaceMovementSwimming
GamepadCameraFollowOnStick [A]
GamepadCameraFollowPitchOffset [A]
GamepadCompassCustomFilterBoss [C]
GamepadCompassCustomFilterCritter [C]
GamepadCompassCustomFilterEnemy [C]
GamepadCompassCustomFilterFriendly [C]
GamepadCompassCustomFilterParty [C]
GamepadEnableReticleSwingTimer
GamepadFocusStateColor [C]
GamepadFocusStateOpacity [C]
GamepadHudModifierUsesToggle [C]
GamepadMapEdgePanDistance
GamepadMapScrollSpeed
GamepadMapScrollSpeedFullScreen
GamepadMapZoomSpeed
GamepadPossessBarOverride [C]
GamepadRaidTargetingHoverMode [C]
GamepadShowAutoAuraTooltip [A]
GamepadShowPersistentInputLegend [C]
GamepadStanceBarOverride [C]
GamepadSwapFriendlyTargetActions
GamepadSwapHostileTargetActions
GamepadSwapTargetModifiers
GamepadTabFriendlyTargetAction
GamepadTabHostileTargetAction
GamepadTargetingModifierVisualDelay [C]
GamepadUsePartyTargeting
Outline [A]
PraiseTheSun
ReplaceMyPlayerPortrait [A]
ReplaceOtherPlayerPortraits [A]
ShakeStrengthCamera [AD]
ShakeStrengthUI [AD]
ShowAllSpellRanks [A]
ShowQuestUnitCircles [A]
SmartNavigationScrollSpeed
SoftTargetEnemy [SCD]
SoftTargetEnemyArc [C]
SoftTargetForce [S]
SoftTargetFriend [C]
SoftTargetFriendArc [C]
SoftTargetIconEnemy [A]
SoftTargetIconFriend [A]
SoftTargetIconGameObject [AD]
SoftTargetIconInteract [A]
SoftTargetInteract [SAD]
SoftTargetInteractArc [AD]
SoftTargetInteractRange [SAD]
SoftTargetLowPriorityIcons [A]
SoftTargetMatchLocked
SoftTargetNameplateEnemy [A]
SoftTargetNameplateInteract [A]
SoftTargetNameplateSize [A]
SoftTargetTooltipEnemy [A]
SoftTargetTooltipFriend [A]
SoftTargetTooltipInteract [A]
SoftTargetWithLocked
TargetAutoEnemy [C]
TargetAutoFriend [C]
TargetAutoLock [C]
TargetEnemyAttacker [C]
UberTooltips [A]
UnitNameEnemyGuardianName [A]
UnitNameEnemyMinionName [A]
UnitNameEnemyPetName [A]
UnitNameEnemyPlayerName [A]
UnitNameEnemyTotemName [A]
UnitNameFocused [A]
UnitNameFriendlyGuardianName [A]
UnitNameFriendlyMinionName [A]
UnitNameFriendlyPetName [A]
UnitNameFriendlyPlayerName [A]
UnitNameFriendlySpecialNPCName [A]
UnitNameFriendlyTotemName [A]
UnitNameHostleNPC [A]
UnitNameInteractiveNPC [A]
UnitNameNPC [A]
UnitNameNonCombatCreatureName [A]
UnitNameOwn [AD]
UnitNamePlayerGuild [A]
UnitSurnameOwn [A]
WorldTextMinSize [A]
accessibilityScreenNarrationEnabled [D]
accessibilityScreenNarrationSpeechRate
accessibilityScreenNarrationSpeechVolume
accessibilityScreenNarrationVoice
addFriendInfoShown [A]
addonPerformanceMsgWarning
advFlyKeyboardMaxPitchFactor [A]
advFlyKeyboardMaxTurnFactor [A]
advFlyKeyboardMinPitchFactor [A]
advFlyKeyboardMinTurnFactor [A]
advFlyPitchControl [A]
advFlyPitchControlCameraChase [A]
advFlyPitchControlGroundDebounce [A]
advancedCombatLogging [D]
allowCompareWithToggle [A]
alwaysCompareItems [A]
arachnophobiaMode [A]
assistedCombatHighlight [C]
assistedCombatHighlightRPE [C]
assistedCombatIconUpdateRate [SA]
assistedCombatReduceHighlights [C]
auctionHouseDurationDropdown [A]
audioLocale [D]
autoAcceptQuickJoinRequests [A]
autoClearAFK [A]
autoDismountFlying [A]
autoInteract [A]
autoLootDefault [AD]
autoQuestWatch [A]
autoRangedCombat [C]
autoSelfCast [C]
bankAutoDepositReagents [C]
bankConfirmTabCleanUp [A]
blockChannelInvites [C]
blockTrades [C]
breakUpLargeNumbers [A]
buffDurations [A]
calendarShowBattlegrounds [C]
calendarShowDarkmoon [C]
calendarShowHolidays [C]
calendarShowLockouts [C]
calendarShowResets [C]
calendarShowWeeklyHolidays [C]
cameraBobbing
cameraDistanceMaxZoomFactor [AD]
cameraPitchMoveSpeed [A]
cameraPitchSmoothSpeed [A]
cameraPivot [A]
cameraSmoothStyle [AD]
cameraSmoothTrackingStyle [A]
cameraTerrainTilt [A]
cameraWaterCollision [A]
cameraYawMoveSpeed [A]
cameraYawSmoothSpeed [A]
cameraZoomSpeed [A]
characterFrameCollapsed [C]
chatBubbles [A]
chatBubblesParty [A]
chatBubblesRaid [A]
chatClassColorOverride
chatMouseScroll [A]
chatStyle [A]
classicStyleWorldText
closedExtraAbiltyTutorials [C]
closedInfoFrames [CD]
closedInfoFramesAccountWide [AD]
closedRemixArtifactTutorialFrames [C]
collapseExpandBuffs [C]
colorblindMode [A]
combatWarningsEnabled [A]
combinedBags [AD]
commentatorLossOfControlIconUnitFrame [A]
commentatorLossOfControlTextNameplate [A]
commentatorLossOfControlTextUnitFrame [A]
communitiesShowOffline [AD]
contentTrackingFilter [C]
cooldownViewerEnabled [CD]
cooldownViewerShowUnlearned [A]
coordsByTenths [A]
countdownForCooldowns [AD]
covenantMissionTutorial [C]
damageMeterEnabled [C]
damageMeterResetOnNewInstance [CD]
dangerousShipyardMissionWarningAlreadyShown [C]
deselectOnClick [A]
digSites [C]
disableSuggestedLevelActivityFilter [A]
discordDisplayName
displayFreeBagSlots [AD]
displaySpellActivationOverlays [C]
displayTemporaryEnchantIcon
doNotFlashLowHealthWarning [A]
doNotShowTWFraudWarning
dragonRidingRacesFilter [C]
dragonRidingRacesFilterWQ [C]
empowerTapControls [C]
enableCollectionToasts [A]
enableConnectToPhotoSharing
enableFloatingCombatText [AD]
enableLearnedRecipeToasts [A]
enableLootToasts [A]
enableMouseSpeed
enableMouseoverCast [SCD]
enableMovePad [A]
enablePVPNotifyAFK [A]
enablePings
encounterTimelineEnabled
encounterTimelineHideForOtherRoles
encounterTimelineHideLongCountdowns
encounterTimelineHideQueuedCountdowns
encounterTimelineHighlightDuration
encounterTimelineIconographyEnabled
encounterTimelineIconographyHiddenMask
encounterWarningsEnabled [A]
encounterWarningsHideIfNotTargetingPlayer [SA]
encounterWarningsLevel [A]
endeavorInitiativesLastPointsMap [A]
equipmentManager [C]
eventSchedulerLastUpdate [C]
excludedCensorSources [A]
expandBagBar [A]
expandUpgradePanel
expandWarbandCharacterList [A]
externalDefensivesEnabled [C]
findYourselfAnywhere [A]
findYourselfMode [A]
findYourselfModeCircle [A]
findYourselfModeIcon [A]
findYourselfModeOutline [A]
flashErrorMessageRepeats [A]
floatingCombatTextAuras_v2
floatingCombatTextCombatDamage_v2
floatingCombatTextCombatHealingAbsorbSelf_v2
floatingCombatTextCombatHealingAbsorbTarget_v2
floatingCombatTextCombatHealing_v2
floatingCombatTextCombatLogPeriodicSpells_v2
floatingCombatTextCombatState_v2
floatingCombatTextComboPoints_v2
floatingCombatTextDamageReduction_v2
floatingCombatTextDodgeParryMiss_v2
floatingCombatTextEnergyGains_v2
floatingCombatTextFloatMode_v2
floatingCombatTextFriendlyHealers_v2
floatingCombatTextHonorGains_v2
floatingCombatTextLowManaHealth_v2
floatingCombatTextPeriodicEnergyGains_v2
floatingCombatTextReactives_v2
floatingCombatTextRepChanges_v2
floatingCombatTextSpellMechanicsOther_v2
floatingCombatTextSpellMechanics_v2
friendInvitesCollapsed [A]
gamepadInvertPitch
gamepadInvertYaw
guildMemberNotify [A]
hideRewardedEvents [C]
highestUnlockedTieredEntranceTier [C]
housingDecorLightRadiusIndicatorsEnabled [A]
housingOtherDecorLightRadiusIndicatorType [A]
housingSelectedDecorLightRadiusIndicatorType [A]
housingStoragePanelCollapsed
housingStoragePanelHeight [A]
housingStoragePanelWidth [A]
housingTutorialsEnabled
instantQuestText [A]
interactKeyWarningTutorial [AD]
interactOnLeftClick [A]
lastCharacterIndex [D]
lastGarrisonMissionTutorial [C]
lastLockedTieredEntranceCompanionAbilities [A]
lastSelectedClubId [C]
lastSelectedTieredEntranceTier [A]
lastTalkedToGM [A]
lastTransmogCustomSetIDNoSpec [C]
loadDeprecationFallbacks [S]
lockActionBars [A]
lootUnderMouse [A]
lossOfControl [C]
majorFactionRenownMap [A]
mapFade [CD]
maxLevelSpecsUsed [C]
miniCommunitiesFrame [C]
miniDressUpFrame [C]
miniWorldMap [C]
minimapShowPlayerCoords [A]
minimapTrackedInfov4 [CD]
minimapTrackingShowAll
motionSicknessFocalCircle [A]
motionSicknessLandscapeDarkening [A]
mountJournalShowPlayer [A]
mouseInvertPitch [A]
mouseSpeed [D]
movePadInPressAndHoldMode [A]
movePadLocked [A]
movieSubtitle
movieSubtitleBackground
movieSubtitleBackgroundAlpha
nameplateAuraScale [SA]
nameplateCastBarDisplay [A]
nameplateDebuffPadding [SA]
nameplateEnemyNpcAuraDisplay [A]
nameplateEnemyPlayerAuraDisplay [A]
nameplateForceShowUnitName [S]
nameplateFriendlyPlayerAuraDisplay [A]
nameplateInfoDisplay [A]
nameplateMaxScale [SC]
nameplateMinAlpha [SC]
nameplateMinScale [SC]
nameplateOccludedAlphaMult [SC]
nameplateSelectedScale [SC]
nameplateShowAll [A]
nameplateShowAllPersonalAuras [S]
nameplateShowCastBars [RSC]
nameplateShowClassColor [A]
nameplateShowDebuffsOnFriendly [SC]
nameplateShowEnemies [AD]
nameplateShowEnemyGuardians [SA]
nameplateShowEnemyMinions [A]
nameplateShowEnemyMinus [SA]
nameplateShowEnemyPets [SA]
nameplateShowEnemyTotems [SA]
nameplateShowFriendlyClassColor [A]
nameplateShowFriendlyNpcs [A]
nameplateShowFriendlyPlayerGuardians [SA]
nameplateShowFriendlyPlayerMinions [A]
nameplateShowFriendlyPlayerPets [SA]
nameplateShowFriendlyPlayerTotems [SA]
nameplateShowFriendlyPlayers [A]
nameplateShowFriendlyRealmName [A]
nameplateShowOffscreen [SAD]
nameplateShowOnlyNameForFriendlyPlayerUnits [A]
nameplateShowSelf [SC]
nameplateSimplifiedTypes [SA]
nameplateSize [SA]
nameplateStackingTypes [AD]
nameplateStyle [SA]
nameplateThreatDisplay [A]
nameplateUseClassColorForFriendlyPlayerUnitNames [A]
newDelvesSeason [SC]
newMythicPlusSeason [SC]
newPvpSeason [SC]
noBuffDebuffFilterOnTarget [C]
notifiedOfNewMail [C]
occludedSilhouettePlayer [AD]
onlyShowCollectedItemsInJournal [A]
orderHallMissionTutorial [C]
otherRolesAzeriteEssencesHidden [C]
overrideScreenFlash [A]
partyBackgroundOpacity [A]
partyInvitesCollapsed_Glue
pendingInviteInfoShown [A]
performedDeathTutorial [A]
performedVendorTutorial [A]
perksActivitiesCurrentMonth [A]
perksActivitiesLastPoints [A]
petJournalTab [AD]
petStableShowExoticOnly [C]
petStableSort [C]
pingCategoryTutorialShown [D]
pingMode
pingTarget
playIntroMovie [D]
primaryProfessionsFilter [C]
profanityFilter [A]
professionAccessorySlotsExampleShown [C]
professionToolSlotsExampleShown [C]
professionsAllocateBestQualityReagents [A]
professionsAllocateBestQualityReagentsCustomer [A]
professionsFlyoutHideUnowned [C]
professionsOrderDurationDropdown [A]
professionsOrderRecipientDropdown [A]
pvpFramesDisplayClassColor [C]
pvpFramesDisplayOnlyHealerPowerBars [C]
pvpFramesDisplayPowerBars [C]
pvpFramesHealthText [C]
pvpOptionDisplayPets [C]
questLogOpen [C]
questPOI [C]
questPOILocalStory [C]
questPOIWQ [C]
questTextContrast
raidFramesCenterBigDefensive [C]
raidFramesDispelIndicatorAnimatedBorder [CD]
raidFramesDispelIndicatorOverlay [C]
raidFramesDispelIndicatorOverlayAnimation [CD]
raidFramesDispelIndicatorType [C]
raidFramesDisplayAggroHighlight [C]
raidFramesDisplayBuffs [C]
raidFramesDisplayClassColor [C]
raidFramesDisplayDebuffs [C]
raidFramesDisplayIncomingHeals [C]
raidFramesDisplayLargerRoleSpecificDebuffs [C]
raidFramesDisplayOnlyDispellableDebuffs [C]
raidFramesDisplayOnlyHealerPowerBars [C]
raidFramesDisplayPowerBars [C]
raidFramesHealthBarColor [C]
raidFramesHealthBarColorBG [C]
raidFramesHealthText [C]
raidOptionDisplayMainTankAndAssist [C]
raidOptionDisplayPets [C]
raidOptionIsShown [C]
remoteTextToSpeech [A]
remoteTextToSpeechVoice [A]
restrictCalendarInvites [A]
rotateMinimap [A]
screenEdgeFlash [A]
scriptErrors [AD]
scrollToLogQuest [C]
secondaryProfessionsFilter [C]
seenAlliedRaceUnlocks [D]
seenLevelSquishPopup
seenPurchasableClassCapstone [C]
seenTimerunningFirstLoginPopup
shipyardMissionTutorialAreaBuff [C]
shipyardMissionTutorialBlockade [C]
shipyardMissionTutorialFirst [C]
showArenaEnemyCastbar [C]
showArenaEnemyFrames [SC]
showArenaEnemyPets [SC]
showBattlefieldMinimap [C]
showBuilderFeedback
showCastableBuffs [C]
showCustomSetDetails [C]
showDelveEntrancesOnMap [C]
showDispelDebuffs [C]
showDungeonEntrancesOnMap [C]
showHonorAsExperience [C]
showKeyring [AD]
showLoadingScreenTips
showNPETutorials [A]
showPartyPets [SC]
showPhotosensitivityWarning [D]
showPingsInChat
showPingsOnRaidFrames
showQuestDifficultyColor [C]
showQuestLevel [CD]
showQuestObjectivesInLog [C]
showScreenNarrationDialog [D]
showSpectatorTeamCircles
showSpenderFeedback
showSwingTimer [AD]
showTamers [C]
showTamersWQ [C]
showTargetCastbar [A]
showTargetOfTarget [SAD]
showTempMaxHealthLoss [A]
showTimestamps [A]
showToastBroadcast [A]
showToastClubInvitation [A]
showToastFriendRequest [A]
showToastOffline [A]
showToastOnline [A]
showToastWindow [A]
showTokenFrame [C]
showTutorials [AD]
showVKeyCastbar [A]
skipTutorialAchievement [A]
softTargetInteractionTutorialTotalInteractions [A]
softTargettingInteractKeySound [A]
sortCharListByLastActive
soulbindsActivatedTutorial [C]
soulbindsLandingPageTutorial [C]
soulbindsViewedTutorial [C]
speechToText [A]
spellActivationOverlayOpacity [A]
spellBookHideFlyouts [AD]
spellBookHidePassives [A]
spellBookMinimize [A]
spellDiminishPVPEnemiesEnabled [C]
spellDiminishPVPOnlyTriggerableByMe [C]
statusText [AD]
statusTextDisplay [AD]
streamStatusMessage [A]
textLocale [D]
textToSpeech [A]
threatShowNumeric [A]
threatWarning [C]
timeMgrAlarmEnabled [A]
timeMgrAlarmMessage [A]
timeMgrAlarmTime [A]
timeMgrUseLocalTime [A]
timeMgrUseMilitaryTime [A]
toastDuration [A]
trackedAchievements [LCD]
transmogCurrentSpecOnly [C]
transmogHideIgnoredSlots [A]
transmogPreviewedWeaponToggle [A]
uiScale [S]
useHighResTextures
useUiScale [S]
userFontScale
userFontScaleGlue
voiceProvider [D]
whisperMode [A]
wholeChatWindowClickable [A]
worldMapShowCursorCoords [AD]
worldMapShowPlayerCoords [AD]
worldQuestFilterAnima [C]
worldQuestFilterArtifactPower [C]
worldQuestFilterEquipment [C]
worldQuestFilterGold [C]
worldQuestFilterProfessionMaterials [C]
worldQuestFilterReputation [C]
worldQuestFilterResources [C]
xpBarText [A]
```

## Variables: Default

Unreferenced (231):

```text
AIBrain
AIController
AIControllerEventLog
AIEventLog
ActionCombatCameraEnable
AllowWinRT
AreaTriggerEventLog
AsyncAssistActions
AuraDebugger
AuraEventLog
BeckonTriggerEventlog
BehaviorTree
CACHE-WGOB-GameObjectsHotfixCount
CACHE-WGOB-GameObjectsRecordCount
CACHE-WQST-QuestObjectiveHotfixCount
CACHE-WQST-QuestObjectiveRecordCount
CACHE-WQST-QuestObjectiveXEffectHotfixCount
CACHE-WQST-QuestObjectiveXEffectRecordCount
CACHE-WQST-QuestV2HotfixCount
CACHE-WQST-QuestV2RecordCount
CMAA2ExtraSharpness [D]
ChromaEffectsEnable
ChromaEffectsFactionColor
ClientMessageEventLog
ClientSettings_AFTERMATH_BY_API_MASK
ClientSettings_AFTERMATH_BY_GPU_CATEGORY
ClientSettings_ASYNC_COMPUTE_BY_API_MASK
ClientSettings_ASYNC_COMPUTE_BY_GPU_CATEGORY
ClientSettings_CMAA2
ClientSettings_CMD_LIST_MT_BY_API_MASK
ClientSettings_CMD_LIST_MT_BY_GPU_CATEGORY
ClientSettings_COPY_QUEUE_BY_API_MASK
ClientSettings_COPY_QUEUE_BY_GPU_CATEGORY
ClientSettings_CTexAsyncCreate
ClientSettings_ClusteredShading
ClientSettings_FSR
ClientSettings_HIGH_MEM_FEATURES_BY_API_MASK [D]
ClientSettings_HIGH_MEM_FEATURES_BY_GPU_CATEGORY
ClientSettings_LOW_LATENCY_CBS_BY_API_MASK
ClientSettings_LOW_LATENCY_CBS_BY_GPU_CATEGORY
ClientSettings_LowLatency
ClientSettings_LowVramActions
ClientSettings_MSAA
ClientSettings_MemoryAllocationTraces
ClientSettings_NeedsGxRestart
ClientSettings_OPT_FEATURES_BY_API_MASK
ClientSettings_OPT_FEATURES_BY_GPU_CATEGORY
ClientSettings_RAY_TRACING_BY_API_MASK
ClientSettings_RAY_TRACING_BY_GPU_CATEGORY
ClientSettings_RGB10A2_API [D]
ClientSettings_RGB10A2_CAT
ClientSettings_RTShadows
ClientSettings_SHADER_MT_BY_API_MASK
ClientSettings_SHADER_MT_BY_GPU_CATEGORY
ClientSettings_SM6_BY_API_MASK
ClientSettings_SM6_BY_GPU_CATEGORY
ClientSettings_SpellClutter
ClientSettings_VolumeFog
ClientSettings_WORK_OPTIMS_BY_API_MASK [D]
ClientSettings_WORK_OPTIMS_BY_GPU_CATEGORY
ContentTuning
CursorCenteredYPos
CursorFreelookCentering
CursorFreelookStartDelta
CursorStickyCentering
CustomDesignEventLog
CustomWindowEventLog
DamageCalculator
DeprecatedWarningThrottle
ExclusiveWindowMode
ForceResolutionDefaultToMaxSize
GameDataVisualizer
GamePadAnalogMovement
GamePadCameraLookMaxPitch
GamePadCameraLookMaxYaw
GamePadCursorAutoDisableJump
GamePadCursorAutoDisableSticks
GamePadCursorAutoEnable
GamePadCursorCenteredEmulation
GamePadCursorCentering
GamePadCursorForTargeting
GamePadCursorLeftClick
GamePadCursorOnLogin
GamePadCursorPushCamera
GamePadCursorRightClick
GamePadCursorSpeedAccel
GamePadCursorSpeedMax
GamePadCursorSpeedStart
GamePadEmulateAlt
GamePadEmulateCtrl
GamePadEmulateShift
GamePadEmulateTapWindowMs
GamePadEnable
GamePadFactionColor
GamePadOverlapMouseMs
GamePadStickAxisButtons
GamePadTankTurnSpeed
GamePadTouchCursorAccel
GamePadTouchCursorEnable
GamePadTouchCursorMoveThreshold
GamePadTouchCursorSpeed
GamePadTouchTapButtons
GamePadTouchTapMaxMs
GamePadTouchTapOnlyClick
GamePadTouchTapRightClick
GamePadVibrationStrength
GameplayContext
GxAllowCachelessShaderMode
GxCompatAllowSM6
GxCompatAsyncComputeQueue
GxCompatCopyQueue
GxCompatLowLatencyCallbacks
GxFullscreenResolution [D]
GxNewResolution
GxSlowShaderWarnThreshold
GxWindowedResolution [D]
HealHandler
HotfixEventLog
MaxObservedPetBattles
MoveHistoryEventLog
OutlineEngineMode [D]
Pathing
PhaseHistory
PlayerSpawnTracking
PreemptiveCastEnable
ProcDebugEventLog
QuestEventLog
RAIDOutlineEngineMode [D]
RAIDSSAO [D]
RAIDTerrainLodDiv [D]
RAIDVolumeFogLevel [D]
RAIDWaterDetail [D]
RAIDdoodadLodScale [D]
RAIDentityShadowFadeScale [D]
RAIDfarclip [D]
RAIDgiQuality [D]
RAIDgroundEffectDensity [D]
RAIDgroundEffectDist [D]
RAIDhorizonClip [D]
RAIDhorizonStart [D]
RAIDlodObjectCullSize [D]
RAIDlodObjectFadeScale [D]
RAIDlodObjectMinSize [D]
RAIDparticleDensity [D]
RAIDpbrLiquidDetail [D]
RAIDprojectedTextures [D]
RAIDrefraction [D]
RAIDrippleDetail [D]
RAIDshadowBlendCascades [D]
RAIDshadowMode [D]
RAIDshadowNumCascades [D]
RAIDshadowTextureSize [D]
RAIDsunShafts [D]
RAIDterrainLodDist [D]
RAIDweatherDensity [D]
RAIDwmoLodDist [D]
ResampleAlwaysSharpen [D]
ResizeConstraints
ServerMessageEventLog
Sound_OutputDriverName [D]
SpawnRegion
SpellCooldownDebugger
SpellEventLog
SpellOverrides
SpellScriptEventLog
SpellTargeting
SpellVisuals
SuppressCpuMicrocodeChecks
TurnSpeed [S]
UnitEnterCombatLog
UnitVisibility
VerboseSpellScriptEventLog
VoiceCommunicationMode [LAD]
VoiceProxyEventLog
WalkableSurfacesValidationLog
WorldActionsLog
casContainerSizeLimit
cloakFixEnabled
disableAutoRealmSelect
doodadLodScale [D]
enableRuneSpentAnim
forceEnglishNames
gameTip [D]
giQuality [D]
groundEffectDensity [D]
groundEffectDist [D]
hideFastLoginLoadingScreen
horizonClip [D]
horizonStart [D]
hwDetect [D]
initialRealmListTimeout
lodObjectCullSize [D]
lodObjectFadeScale [D]
perksActivitiesPendingCompletion [LAD]
preloadLoadingDistObject
preloadLoadingDistTerrain
preloadStreamingDistObject
preloadStreamingDistTerrain
refraction [D]
reloadUIOnAspectChange
runeFadeTime
runeSpentFadeTime
runeSpentFlashTime
shadowBlendCascades [D]
shadowMode [D]
shadowNumCascades [D]
shadowSoft [D]
shadowTextureSize [D]
simd
sunShafts [D]
synchronizeBindings
synchronizeChatFrames
synchronizeConfig
telemetryWowPackage
telemetryWowlabsPackage
terrainLodDist [D]
titleBarShortName
titleBarShowAccountName
titleBarShowBuildInfo
titleBarShowCharacterName
titleBarShowConfigName
titleBarShowGxInfo
titleBarShowPID
titleBarShowRealmName
trackedPerksActivities [LCD]
videoOptionsVersion [D]
volumeFogLevel [D]
waterDetail [D]
weatherDensity [D]
webChallengeURLTimeout
wmoLodDist [D]
```

Referenced by the UI source (77):

```text
AreaTriggers
Brightness [D]
ClipCursor
Collision
Contrast [D]
GamePadFaceMovementMaxAngle
GamePadFaceMovementMaxAngleCombat
GamePadRunThreshold
GamePadSingleActiveID
GamePadTurnWithCamera
Gamma [D]
GxApi [D]
GxCompatAsyncShaderCompilation
GxCompatCommandListMultiThreading
GxCompatOptionalGpuFeatures
GxCompatWorkSubmitOptimizations
GxMaxFrameLatency
GxMaximize
GxMonitor
LowLatencyMode [D]
NotchedDisplayMode
RAIDgraphicsQuality
ResampleSharpness [D]
SSAO [D]
Sound_AmbienceVolume [D]
Sound_EnableErrorSpeech [D]
Sound_MasterVolume [D]
Sound_MusicVolume [D]
Sound_NumChannels [D]
Sound_OutputDriverIndex
Sound_SFXVolume [D]
TTSUseCharacterSettings [C]
VoiceInputVolume [LD]
VoiceOutputVolume [LD]
bloomUserMult [D]
cursorSizePreferred [D]
disableServerNagle [D]
enableWowMouse
farclip [D]
graphicsComputeEffects [D]
graphicsDepthEffects
graphicsEnvironmentDetail [D]
graphicsGroundClutter [D]
graphicsLightMode [D]
graphicsLiquidDetail [D]
graphicsOutlineMode
graphicsPBRLiquidDetail [D]
graphicsParticleDensity [D]
graphicsProjectedTextures
graphicsQuality [D]
graphicsSSAO [D]
graphicsShadowQuality [D]
graphicsSpellDensity [D]
graphicsTextureResolution
graphicsViewDistance [D]
locale
pbrLiquidDetail [D]
plunderstormRealm
projectedTextures [D]
raidGraphicsComputeEffects
raidGraphicsDepthEffects
raidGraphicsEnvironmentDetail
raidGraphicsGroundClutter
raidGraphicsLightMode
raidGraphicsLiquidDetail
raidGraphicsOutlineMode
raidGraphicsPBRLiquidDetail
raidGraphicsParticleDensity
raidGraphicsProjectedTextures
raidGraphicsSSAO
raidGraphicsShadowQuality
raidGraphicsSpellDensity
raidGraphicsTextureResolution
raidGraphicsViewDistance
showCreateCharacterRealmConfirmDialog [AD]
useTargetFPS [D]
vsync [D]
```

## Variables: Net

Unreferenced (6):

```text
allowDevPublicKey
enableBGDL
maximumConnectionAttempts
portal [RD]
serverAlert [R]
useBLEEP
```

Referenced by the UI source (1):

```text
useIPv6
```

## Variables: Sound

Unreferenced (28):

```text
ChatAmbienceVolume
ChatMusicVolume
ChatSoundVolume
FootstepSounds
PushToTalkSound [A]
SoundPerf_VariationCap
Sound_AllyPlayerHighpassDSPCutoff
Sound_AlternateListener
Sound_AmbienceHighpassDSPCutoff
Sound_DSPBufferSize
Sound_EnableArmorFoleySoundForOthers
Sound_EnableArmorFoleySoundForSelf
Sound_EnableDSPEffects
Sound_EnableMixMode2
Sound_EnemyPlayerHighpassDSPCutoff
Sound_MaxCacheableSizeInBytes
Sound_NPCHighpassDSPCutoff
Sound_OutputSampleRate
Sound_VoiceChatInputDriverIndex
Sound_VoiceChatInputDriverName
Sound_VoiceChatOutputDriverIndex
Sound_VoiceChatOutputDriverName
VoiceEnableWhenGameIsInBG
VoiceInputDevice [L]
VoiceOutputDevice [L]
VoiceSelfDeafened
VoiceSelfMuted
autojoinBGVoice [A]
```

Referenced by the UI source (26):

```text
Sound_DialogVolume
Sound_EnableAllSound
Sound_EnableAmbience
Sound_EnableDialog
Sound_EnableEmoteSounds
Sound_EnableEncounterWarningsSounds
Sound_EnableGameplaySFX
Sound_EnableMusic
Sound_EnablePetBattleMusic
Sound_EnablePetSounds
Sound_EnablePingSounds
Sound_EnablePositionalLowPassFilter
Sound_EnableReverb
Sound_EnableSFX
Sound_EnableSoundWhenGameIsInBG
Sound_EncounterWarningsVolume
Sound_GameplaySFX
Sound_ListenerAtCharacter
Sound_MaxCacheSizeInBytes
Sound_PingVolume
Sound_ZoneMusicNoDelay
VoiceChatMasterVolumeScale
VoicePushToTalkKeybind [LA]
VoiceVADSensitivity [L]
autojoinPartyVoice [A]
voiceUseDiscordSettings [D]
```
