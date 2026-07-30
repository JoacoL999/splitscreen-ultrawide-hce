-- Halo: Campaign Evolved - Split-Screen Co-op
-- v1.1.1
--
-- Adds a second local player to the PC build, so campaign co-op can be played
-- split-screen on one machine.
--
-- Based on the SplitScreenMod example bundled with RE-UE4SS (MIT, (c) 2022 Narknon).
-- Changes on top of that example include the two Meteorite-specific fixes below:
--   1. releasing the new player's viewport hold, and
--   2. building the new player's HUD through the game's own UI manager.
-- This version also selects a left/right layout and routes two physical gamepads
-- to separate local players.
--
-- USAGE (order matters - see README.txt):
--   Co-op Campaign -> A on controller 2 -> Ctrl+Y -> start a NEW campaign save.

local UEHelpers = require("UEHelpers")

local GetGameplayStatics = UEHelpers.GetGameplayStatics
local GetGameMapsSettings = UEHelpers.GetGameMapsSettings
local GetKismetSystemLibrary = UEHelpers.GetKismetSystemLibrary

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------

-- true  = player 1 on the left, player 2 on the right
-- false = player 1 on top, player 2 on the bottom
local bVerticalSplitscreen = true

-- true  = controller 1 drives player 1, controller 2 drives player 2
-- false = keyboard/mouse drives player 1, controller 1 drives player 2
--
-- Unreal calls the inverse setting "Skip Assigning Gamepad to Player 1".
local bUseTwoGamepads = true

-- ETwoPlayerSplitScreenType::Horizontal = 0
-- ETwoPlayerSplitScreenType::Vertical   = 1
local TwoPlayerSplitLayout = {
    Horizontal = 0,
    Vertical = 1,
}

local LogPrefix = "[SplitscreenCoop] "

local function Log(Format, ...)
    print(LogPrefix .. string.format(Format, ...) .. "\n")
end

-- ---------------------------------------------------------------------------
-- Meteorite-specific fixes
-- ---------------------------------------------------------------------------

-- Every LocalPlayer's viewport is gated behind UMeteoriteViewportHoldLocalPlayerSubsystem,
-- which holds an opaque overlay until that player's streaming reports ready. A player
-- created by the mod never satisfies that release condition, so its half of the screen
-- would otherwise sit on a frozen loading overlay. Per the cvar's own help text:
-- "If 0, viewport holds are no-ops; any active hold is released on the next tick."
local ViewportHoldCVar = "Meteorite.ViewportHold.Enabled"

-- Returns the live instance of a class, skipping the class default object.
local function FindLive(ClassName)
    local Found = FindAllOf(ClassName)
    if Found then
        for _, Obj in ipairs(Found) do
            if Obj:IsValid() and not string.find(Obj:GetFullName(), "Default__") then
                return Obj
            end
        end
    end
    return nil
end

-- The game's own UI manager owns the per-player HUD layouts (PlayerHaloUILayouts).
-- Creating a player via GameplayStatics bypasses it, so player 2 gets a viewport but
-- no HUD at all. HaloUIManagerSubsystem::EnableSplitscreen() takes no parameters.
local function EnableHaloUISplitscreen()
    local Mgr = FindLive("HaloUIManagerSubsystem")
    if not Mgr then
        Log("HaloUIManagerSubsystem not found - cannot enable HUD splitscreen")
        return false
    end
    local Ok, Err = pcall(function() Mgr:EnableSplitscreen() end)
    Log("HaloUI EnableSplitscreen -> %s%s", tostring(Ok), Ok and "" or (" (" .. tostring(Err) .. ")"))
    return Ok
end

-- Two routes, because the game is a Shipping build and we cannot assume either is
-- callable. Both are wrapped so a failure never takes the mod down with it.
local function RunConsoleCommand(Command)
    local Ok = false

    pcall(function()
        local KSL = GetKismetSystemLibrary()
        local Ctx = UEHelpers.GetWorldContextObject()
        if KSL:IsValid() and Ctx:IsValid() then
            KSL:ExecuteConsoleCommand(Ctx, Command, nil)
            Ok = true
        end
    end)

    if not Ok then
        pcall(function()
            local PC = UEHelpers.GetPlayerController()
            if PC:IsValid() then
                PC:ConsoleCommand(Command, true)
                Ok = true
            end
        end)
    end

    return Ok
end

-- ---------------------------------------------------------------------------
-- Player management
-- ---------------------------------------------------------------------------

local PlayerControllerTable = {}

local function ApplyLocalMultiplayerSettings()
    local Settings = GetGameMapsSettings()
    local RequestedLayout = bVerticalSplitscreen
        and TwoPlayerSplitLayout.Vertical
        or TwoPlayerSplitLayout.Horizontal

    Settings.bUseSplitscreen = true
    Settings.bOffsetPlayerGamepadIds = not bUseTwoGamepads

    -- TwoPlayerSplitscreenLayout is a TEnumAsByte in UE 5.5. UE4SS writes
    -- its numeric enum value through the reflected byte property.
    local LayoutOk, LayoutErr = pcall(function()
        Settings.TwoPlayerSplitscreenLayout = RequestedLayout
    end)

    Log("UseSplitScreen: %s", tostring(Settings.bUseSplitscreen))
    Log(
        "Input mode: %s (OffsetPlayerGamepadIds: %s)",
        bUseTwoGamepads and "two gamepads" or "keyboard/mouse + gamepad",
        tostring(Settings.bOffsetPlayerGamepadIds)
    )

    if LayoutOk then
        Log(
            "TwoPlayerSplitscreenLayout: %s (%s)",
            tostring(Settings.TwoPlayerSplitscreenLayout),
            bVerticalSplitscreen and "Vertical / left-right" or "Horizontal / top-bottom"
        )
    else
        Log("Could not set TwoPlayerSplitscreenLayout: %s", tostring(LayoutErr))
    end

    return LayoutOk
end

-- Changing the layout while two LocalPlayers already exist does not always
-- rebuild their live viewport rectangles. Toggling the engine override forces
-- UGameViewportClient to recalculate them.
local function RefreshSplitscreenLayout()
    local Ok, Err = pcall(function()
        local GameplayStatics = GetGameplayStatics()
        local WorldContext = UEHelpers.GetWorldContextObject()
        GameplayStatics:SetForceDisableSplitscreen(WorldContext, true)
        GameplayStatics:SetForceDisableSplitscreen(WorldContext, false)
    end)

    Log("Viewport layout refresh -> %s%s", tostring(Ok), Ok and "" or (" (" .. tostring(Err) .. ")"))
    return Ok
end

local function CachePlayerControllers()
    PlayerControllerTable = {}
    local AllPlayerControllers = FindAllOf("PlayerController") or FindAllOf("Controller")
    for _, PlayerController in pairs(AllPlayerControllers) do
        if PlayerController:IsValid() and PlayerController.Player:IsValid() and not PlayerController:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) then
            PlayerControllerTable[PlayerController.Player.ControllerId + 1] = PlayerController
        end
    end
end

ApplyLocalMultiplayerSettings()

-- HUD size. Multiplies UMG's DPI scale, which this build computes as 0.6667 on a
-- 3440x1440 viewport - shortest-side/1080 using 720, the height of a STACKED split half
-- rather than the 1720x1440 side-by-side viewport actually on screen. 1.5 cancels that
-- exactly (1/0.6667) and puts every element back in its corner, but it also restores full
-- size, which reads as oversized on a half-width viewport. Anchors in UMG are fractional,
-- so lowering this shrinks elements without moving them out of their corners.
--
-- Ctrl+K cycles through the candidates below; this is the one that looked right, and it is
-- applied automatically on every HUD rebuild so nothing has to be pressed at launch.
local HudScale = 0.75

-- Assigned further down, once the settings CDO helper exists. Declared here so the HUD
-- rebuild below can call it.
local ApplyHudScale

-- Halo builds its PlayerHaloUILayouts from the live LocalPlayer rectangles.
-- LayoutPlayers updates those rectangles during the viewport draw, so calling
-- EnableSplitscreen in the same callback that changes orientation can make the
-- HUD cache the previous top/bottom geometry. Rebuild it on a later frame.
local function ScheduleHaloHUDRebuild(DelayMs, Reason)
    ExecuteWithDelay(DelayMs, function()
        ExecuteInGameThread(function()
            CachePlayerControllers()
            if #PlayerControllerTable < 2 then
                return
            end

            Log("Delayed HUD rebuild after %sms (%s)", DelayMs, Reason)
            -- Scale first, then rebuild, so the layouts are built at the right size.
            if ApplyHudScale then
                ApplyHudScale()
            end
            EnableHaloUISplitscreen()
        end)
    end)
end

local function IsValidObject(Object)
    if not Object then
        return false
    end

    local Ok, Valid = pcall(function()
        return Object:IsValid()
    end)
    return Ok and Valid
end

local function FormatVector2D(Vector)
    if not Vector then
        return "unavailable"
    end

    local Ok, Result = pcall(function()
        return string.format("%.1f x %.1f", Vector.X, Vector.Y)
    end)
    return Ok and Result or "unreadable"
end

-- Read-only diagnostic for the vertical HUD. It compares the geometry of each
-- Player Screen with the cached geometry of Halo's corresponding root layout.
-- If the player region is half-width but the HUD root is still full-width, the
-- next fix belongs at the root slot. If both match, its child anchors need a
-- vertical-specific profile instead.
local function LogHaloHUDState()
    ExecuteInGameThread(function()
        CachePlayerControllers()
        Log("----- HUD geometry diagnostic -----")

        local WidgetLayoutLibrary = StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
        local SlateBlueprintLibrary = StaticFindObject("/Script/UMG.Default__SlateBlueprintLibrary")
        local WorldContext = UEHelpers.GetWorldContextObject()

        if not IsValidObject(WidgetLayoutLibrary) or not IsValidObject(SlateBlueprintLibrary) then
            Log("UMG geometry libraries were not available.")
            return
        end

        local ViewportSize = nil
        local ViewportScale = "?"
        pcall(function()
            ViewportSize = WidgetLayoutLibrary:GetViewportSize(WorldContext)
            ViewportScale = WidgetLayoutLibrary:GetViewportScale(WorldContext)
        end)
        Log("Viewport: %s; DPI scale: %s", FormatVector2D(ViewportSize), tostring(ViewportScale))

        for PlayerSlot, PlayerController in ipairs(PlayerControllerTable) do
            local PlayerScreenSize = nil
            local GeometryOk, GeometryErr = pcall(function()
                local Geometry = WidgetLayoutLibrary:GetPlayerScreenWidgetGeometry(PlayerController)
                PlayerScreenSize = SlateBlueprintLibrary:GetLocalSize(Geometry)
            end)

            Log(
                "Player %s screen: %s%s",
                PlayerSlot,
                FormatVector2D(PlayerScreenSize),
                GeometryOk and "" or (" (" .. tostring(GeometryErr) .. ")")
            )
        end

        local Manager = FindLive("HaloUIManagerSubsystem")
        if not Manager then
            Log("HaloUIManagerSubsystem not found.")
            return
        end

        local Layouts = nil
        local LayoutsOk, LayoutsErr = pcall(function()
            Layouts = Manager.PlayerHaloUILayouts
        end)
        if not LayoutsOk or not Layouts then
            Log("PlayerHaloUILayouts is not readable: %s", tostring(LayoutsErr))
            return
        end

        local LayoutCount = 0
        local CountOk = pcall(function()
            LayoutCount = Layouts:GetArrayNum()
        end)
        if not CountOk then
            pcall(function()
                LayoutCount = #Layouts
            end)
        end
        Log("PlayerHaloUILayouts count: %s", tostring(LayoutCount))

        -- A UE4SS TArray reports its length through GetArrayNum/# but does NOT support
        -- Lua indexing, so Layouts[i] yields nothing and every entry read as
        -- "invalid/unreadable". ForEach is the only way in; collect first, then reuse the
        -- existing per-layout reporting below unchanged.
        local CollectedLayouts = {}
        pcall(function()
            Layouts:ForEach(function(_, Element)
                local Widget = Element
                pcall(function() Widget = Element:get() end)
                table.insert(CollectedLayouts, Widget)
            end)
        end)
        Log("Layouts reachable via ForEach: %s", tostring(#CollectedLayouts))

        for LayoutIndex = 1, math.max(LayoutCount, #CollectedLayouts) do
            local Layout = CollectedLayouts[LayoutIndex]

            if not IsValidObject(Layout) then
                pcall(function()
                    Layout = Layout:Get()
                end)
            end

            if IsValidObject(Layout) then
                local FullName = "unknown"
                local InViewport = "?"
                local OwnerControllerId = "?"
                local DesiredSize = nil
                local CachedSize = nil

                pcall(function() FullName = Layout:GetFullName() end)
                pcall(function() InViewport = Layout:IsInViewport() end)
                pcall(function()
                    local Owner = Layout:GetOwningPlayer()
                    if IsValidObject(Owner) and IsValidObject(Owner.Player) then
                        OwnerControllerId = Owner.Player.ControllerId
                    end
                end)
                pcall(function() DesiredSize = Layout:GetDesiredSize() end)
                pcall(function()
                    local CachedGeometry = Layout:GetCachedGeometry()
                    CachedSize = SlateBlueprintLibrary:GetLocalSize(CachedGeometry)
                end)

                Log(
                    "HUD %s: %s | owner id %s | in viewport %s | desired %s | cached %s",
                    LayoutIndex,
                    FullName,
                    tostring(OwnerControllerId),
                    tostring(InViewport),
                    FormatVector2D(DesiredSize),
                    FormatVector2D(CachedSize)
                )
            else
                Log("HUD %s: invalid/unreadable entry", LayoutIndex)
            end
        end

        Log("----- end HUD diagnostic -----")
    end)
end

local function CreatePlayer()
    Log("Creating player..")
    CachePlayerControllers()

    local FirstController = PlayerControllerTable[1]
    if not FirstController or not FirstController:IsValid() then
        Log("Player could not be created because player 1 was not found.")
        return
    end

    if PlayerControllerTable[2] and PlayerControllerTable[2]:IsValid() then
        Log("Player 2 already exists; this mod supports 2 players only.")
        return
    end

    ApplyLocalMultiplayerSettings()
    Log(
        "Player 1 ControllerId: %s; requesting player 2 ControllerId: 1",
        tostring(FirstController.Player.ControllerId)
    )

    ExecuteInGameThread(function()
        local NewController = GetGameplayStatics():CreatePlayer(FirstController, 1, true)

        if NewController:IsValid() then
            table.insert(PlayerControllerTable, NewController)
            Log(
                "Player %s created with ControllerId %s.",
                #PlayerControllerTable,
                tostring(NewController.Player.ControllerId)
            )
            -- Release the new player's viewport hold, otherwise its half of the
            -- split shows a frozen loading overlay instead of a rendered view.
            RunConsoleCommand(ViewportHoldCVar .. " 0")
            -- Recalculate the player rectangles first. Halo's UI manager reads
            -- them when it builds its per-player root layouts.
            RefreshSplitscreenLayout()
            ScheduleHaloHUDRebuild(100, "player creation")
        else
            Log("Player could not be created.")
        end
    end)
end

local function DestroyPlayer()
    CachePlayerControllers()

    if #PlayerControllerTable == 1 then
        Log("Player could not be destroyed, only 1 player exists.")
        return
    end

    local ControllerToRemove = PlayerControllerTable[#PlayerControllerTable]
    if not ControllerToRemove:IsValid() then
        Log("PlayerController to be removed is not valid.")
        return
    end
    Log("Removing %s", ControllerToRemove:GetFullName())

    ExecuteInGameThread(function()
        GetGameplayStatics():RemovePlayer(ControllerToRemove, true)
    end)
end

-- Recovery for a second player who gets stuck geometry-side, e.g. left behind by a
-- scripted transition. Moves every other player to player 1.
local function TeleportPlayers()
    CachePlayerControllers()

    if #PlayerControllerTable == 1 then
        Log("Players could not be teleported, only 1 player exists.")
        return
    end

    Log("Teleporting players to player 1..")

    ExecuteInGameThread(function()
        local PlayerPawn = PlayerControllerTable[1].Pawn
        local Location = PlayerPawn.RootComponent:K2_GetComponentLocation()
        local Rotation = PlayerPawn.RootComponent:K2_GetComponentRotation()
        local HitResult = {}
        local DidTeleport = false

        for i, EachPlayerController in ipairs(PlayerControllerTable) do
            if i > 1 and EachPlayerController.Pawn:IsValid() then
                EachPlayerController.Pawn:K2_SetActorLocationAndRotation(Location, Rotation, false, HitResult, false)
                DidTeleport = true
            end
        end

        Log(DidTeleport and "Players teleported to player 1." or "No players could be teleported.")
    end)
end

-- Manual retry of the two fixes, for the rare case where player 2 ends up with a
-- viewport but no HUD (they can run before the pawn has fully settled).
local function ReapplyViewportFixes()
    ExecuteInGameThread(function()
        ApplyLocalMultiplayerSettings()
        RunConsoleCommand(ViewportHoldCVar .. " 0")
        RefreshSplitscreenLayout()
        ScheduleHaloHUDRebuild(100, "manual reapply")
    end)
end

-- Switches between left/right and top/bottom without restarting. Besides being
-- convenient, this is an escape hatch if the game's custom viewport client does
-- not provide a valid vertical entry on a particular build.
local function ToggleSplitOrientation()
    bVerticalSplitscreen = not bVerticalSplitscreen
    Log(
        "Switching to %s..",
        bVerticalSplitscreen and "Vertical / left-right" or "Horizontal / top-bottom"
    )
    ReapplyViewportFixes()
end

-- ---------------------------------------------------------------------------
-- Keybinds
--
-- Ctrl+H and Ctrl+J are deliberately avoided: UE4SS's built-in Keybinds mod already
-- owns them (CXXHeaderGenerator and ObjectDumper). Binding over them makes both fire.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- HUD scale
--
-- The diagnostic reports a UMG DPI scale of 0.6667 on a 3440x1440 viewport. UMG derives
-- that from shortest-side / 1080, and 720/1080 is exactly 0.6667 - so the HUD is being
-- scaled for a 3440x720 viewport, which is the height of a STACKED split half, not the
-- 1720x1440 side-by-side viewport actually on screen. Everything then lands at the wrong
-- size and the wrong place, which is what the misaligned reticles and the missing motion
-- tracker look like.
--
-- UUserInterfaceSettings::ApplicationScale multiplies that DPI scale globally, so it can
-- cancel the error: 1/0.6667 = 1.5.
--
-- Cycled, not stepped. Stepping in 0.05 increments was worse to use than just flipping
-- between a few known values.
--
-- HudScaleIndex starts at the position of the value HudScale is set to, so the first press
-- continues the cycle from there rather than jumping back to the top.
local HudScaleCandidates = {1.0, 1.5, 1.333, 2.0, 0.75}
local HudScaleIndex = 5

-- UUserInterfaceSettings is a config class: it exists ONLY as a class default object, so
-- FindLive can never return it - that helper deliberately skips anything named Default__.
-- Fetch the CDO by path, the same way the UMG libraries above are fetched. The FindAllOf
-- pass is a fallback in case this fork registers it under a different package.
local function GetUserInterfaceSettings()
    local Settings = StaticFindObject("/Script/Engine.Default__UserInterfaceSettings")
    if IsValidObject(Settings) then
        return Settings
    end

    local Found = FindAllOf("UserInterfaceSettings")
    if Found then
        for _, Candidate in ipairs(Found) do
            if IsValidObject(Candidate) then
                return Candidate
            end
        end
    end

    return nil
end

-- Writes HudScale to the settings CDO. Silent on success: this runs on every HUD rebuild,
-- and logging each one would bury the interesting lines.
ApplyHudScale = function()
    local Settings = GetUserInterfaceSettings()
    if not Settings then
        return false
    end

    local Ok = pcall(function() Settings.ApplicationScale = HudScale end)
    return Ok
end

-- Advance to the next candidate and rebuild so the change is visible immediately.
local function CycleHudScale()
    ExecuteInGameThread(function()
        local Settings = GetUserInterfaceSettings()
        if not Settings then
            Log("UserInterfaceSettings not found - cannot change HUD scale")
            return
        end

        HudScaleIndex = (HudScaleIndex % #HudScaleCandidates) + 1
        HudScale = HudScaleCandidates[HudScaleIndex]

        local Ok, Err = pcall(function() Settings.ApplicationScale = HudScale end)
        if not Ok then
            Log("ApplicationScale is not writable: %s", tostring(Err))
            return
        end

        local Readback = "?"
        pcall(function() Readback = tostring(Settings.ApplicationScale) end)
        Log("HUD scale -> %.3f (option %s of %s, readback %s). Set 'local HudScale' to keep it.",
            HudScale, HudScaleIndex, #HudScaleCandidates, Readback)

        -- The HUD is built from the live rectangles, so re-run the game's own splitscreen
        -- UI setup to make the new scale take effect without a restart.
        ScheduleHaloHUDRebuild(100, "HUD scale change")
    end)
end

RegisterKeyBind(Key.Y, {ModifierKey.CONTROL}, CreatePlayer)
RegisterKeyBind(Key.U, {ModifierKey.CONTROL}, DestroyPlayer)
RegisterKeyBind(Key.I, {ModifierKey.CONTROL}, TeleportPlayers)
RegisterKeyBind(Key.L, {ModifierKey.CONTROL}, ReapplyViewportFixes)
RegisterKeyBind(Key.O, {ModifierKey.CONTROL}, ToggleSplitOrientation)
RegisterKeyBind(Key.P, {ModifierKey.CONTROL}, LogHaloHUDState)
RegisterKeyBind(Key.K, {ModifierKey.CONTROL}, CycleHudScale)

Log("Loaded. Ctrl+Y add player | Ctrl+U remove | Ctrl+I teleport | Ctrl+L re-apply HUD/layout")
Log("        Ctrl+O toggle left-right / top-bottom | Ctrl+P log HUD geometry")
Log("        Ctrl+K cycle HUD scale (starting at %.3f)", HudScale)

-- Map travel rebuilds the player layers and can discard the corrected geometry.
-- Retry once the campaign HUD has had time to construct, then once more for
-- slower machines/streaming transitions.
local PostLoadHookOk, PostLoadHookErr = pcall(function()
    RegisterLoadMapPostHook(function()
        ScheduleHaloHUDRebuild(1000, "map load")
        ScheduleHaloHUDRebuild(3000, "map load retry")
    end)
end)

if not PostLoadHookOk then
    Log("Could not register post-load HUD rebuilds: %s", tostring(PostLoadHookErr))
end
