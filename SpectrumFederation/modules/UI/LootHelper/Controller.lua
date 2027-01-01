-- modules/UI/LootHelper/Window.lua
local addonName, SF = ...

SF.LootHelperWindow = SF.LootHelperWindow or {}
local LH = SF.LootHelperWindow

LH.Controller = LH.Controller or {}
local Controller = LH.Controller

-- ===================================================================
-- Helpers
-- ===================================================================
local function GetLootDB()
    return SF.lootHelperDB or (SpectrumFederationDB and SpectrumFederationDB.lootHelper) or nil
end

local function IsEnabled()
    local db = GetLootDB()
    return db and db.enabled and true or false
end

local function ShowOutsideRaid()
    local db = GetLootDB()
    return db and db.showWindowOutsideRaid and true or false
end

local function HasActiveProfile()
    if SF.GetActiveProfile then
        return SF:GetActiveProfile() ~= nil
    end

    -- Fallback
    local db = GetLootDB()
    if not db then return false end
    return db.activeProfileId ~= nil and db.profiles and db.profiles[db.activeProfileId] ~= nil
end

local function IsSessionActive()
    return SF.LootHelperSync and SF.LootHelperSync.IsSessionActive and SF.LootHelperSync:IsSessionActive()
end

local function GetActiveProfileId()
    if SF.SettingsStore and SF.SettingsStore.GetActiveLootHelperProfileId then
        local profileId = SF.SettingsStore:GetActiveLootHelperProfileId()
        if profileId ~= nil then
            return profileId
        end
    end

    local db = GetLootDB()
    if db and db.activeProfileId then
        return db.activeProfileId
    end

    return nil
end

-- ===================================================================
-- Core
-- ===================================================================
function Controller:ShouldBeVisible()
    -- Rule 1: enabled must be true
    if not IsEnabled() then
        return false, "disabled"
    end

    -- Rule 2: must have active profile
    if not HasActiveProfile() then
        return false, "no_active_profile"
    end

    -- Rule 3: outside-raid logic
    if IsInRaid() then
        return true, "in_raid"
    end

    if ShowOutsideRaid() then
        return true, "outside_raid_allowed"
    end

    return false, "not_in_raid"
end

function Controller:IsManuallyHidden()
    return self._manuallyHidden and true or false
end

function Controller:IsWindowShown()
    local f = self:GetFrame()
    return f and f:IsShown() and true or false
end

function Controller:GetWindowVisibilityActionText()
    if self:IsWindowShown() then
        return "Hide Loot Window"
    end
    return "Show Loot Window"
end

function Controller:_HideEquipmentWindow()
    if LH.EquipmentWindow and LH.EquipmentWindow.Hide then
        LH.EquipmentWindow:Hide()
    end
end

function Controller:_NotifySettingsVisibilityChanged()
    local win = SF.SettingsWindow
    if not win or type(win.RefreshCurrentPage) ~= "function" then
        return
    end
    if win.frame and win.frame.IsShown and not win.frame:IsShown() then
        return
    end
    -- Only the Loot Helper General page owns the Show/Hide control. Refreshing
    -- Raid Equipment or Loot Logs from a roster show/hide can rebuild those
    -- tables and freeze the client.
    local pageId = win.currentPageId
    if pageId ~= "lootHelperGeneral" and pageId ~= "lootHelper" then
        return
    end
    win:RefreshCurrentPage()
end

function Controller:_ApplyFrameVisibility(shouldShow, reason, why)
    local f = self:GetFrame()
    if not f then return end

    -- Keep title accurate even if hidden
    self:RefreshTitle()

    local wasShown = f:IsShown() and true or false

    if shouldShow then
        if not f:IsShown() then
            f:Show()
        end
        self:_SyncReadinessListener()
        self:RequestRefresh("Shown")
    else
        self:_UnbindReadinessListener()
        if f:IsShown() then
            f:Hide()
        end
        -- Equipment is subordinate to the main window; hide it whenever the
        -- roster UI is not displayed, even if the main frame was already hidden.
        self:_HideEquipmentWindow()
    end

    if (f:IsShown() and true or false) ~= wasShown then
        self:_NotifySettingsVisibilityChanged()
    end

    if SF.Debug then
        SF.Debug:Verbose(
            "LH_WINDOW",
            "EvaluateVisibility(%s): show=%s why=%s manuallyHidden=%s",
            tostring(reason),
            tostring(shouldShow),
            tostring(why),
            tostring(self._manuallyHidden and true or false)
        )
    end
end

function Controller:EvaluateVisibility(reason)
    local f = self:GetFrame()
    if not f then return end

    local eligible, why = self:ShouldBeVisible()
    local shouldShow = eligible and not self._manuallyHidden
    self:_ApplyFrameVisibility(shouldShow, reason, why)
end

-- Explicitly show the main Loot Helper window when automatic eligibility allows
-- it. Clears the runtime-only manual-hidden override. Does not bypass enabled,
-- active-profile, or raid/outside-raid rules.
function Controller:ShowWindow(reason)
    self._manuallyHidden = false
    if SF.Debug then
        SF.Debug:Info("LH_WINDOW", "ShowWindow(%s)", tostring(reason))
    end
    self:EvaluateVisibility(reason or "ShowWindow")
    return self:ShouldBeVisible()
end

-- Hide the main Loot Helper window for this runtime only. Does not disable
-- Loot Helper, end sessions, or change persisted window geometry/minimized state.
function Controller:HideWindow(reason)
    self._manuallyHidden = true
    if SF.Debug then
        SF.Debug:Info("LH_WINDOW", "HideWindow(%s): manuallyHidden=true", tostring(reason))
    end
    self:_ApplyFrameVisibility(false, reason or "HideWindow", "manually_hidden")
end

function Controller:ToggleWindow(reason)
    if self:IsWindowShown() then
        self:HideWindow(reason)
        return false, "manually_hidden"
    end
    return self:ShowWindow(reason)
end

-- ===================================================
-- Event Wiring
-- ===================================================
function Controller:_InitEvents()
    if self._eventFrame then return end

    local ef = CreateFrame("Frame")
    self._eventFrame = ef

    ef:SetScript("OnEvent", function(_, event, ...)
        self:OnEvent(event, ...)
    end)

    ef:RegisterEvent("PLAYER_ENTERING_WORLD")
    ef:RegisterEvent("GROUP_ROSTER_UPDATE")
end

function Controller:OnEvent(event, ...)
    if event == "PLAYER_ENTERING_WORLD" then
        self:EvaluateVisibility("Event:PLAYER_ENTERING_WORLD")
        return
    end

    if event == "GROUP_ROSTER_UPDATE" then
        self:EvaluateVisibility("Event:GROUP_ROSTER_UPDATE")
        return
    end
end

-- ===================================================
-- Hooks: Settings + active profile
-- ===================================================
function Controller:_HookSettingsStore()
    if self._hookedSettingsStore then return end
    
    local store = SF.SettingsStore
    if not store or type(store.Set) ~= "function" then return end

    self._hookedSettingsStore = true

    -- This fires whenever the Settings UI calls Store:Set("path", value)
    hooksecurefunc(store, "Set", function(_, path, value)
        if type(path) ~= "string" then return end

        if path == "lootHelper.enabled"
            or path == "lootHelper.showWindowOutsideRaid"
            or path == "lootHelper.activeProfileId"
            or path == "lootHelper.activeProfile"
        then
            self:EvaluateVisibility("SettingsChanged:" .. path)
            return
        end

        -- Styling-related settings
        if path == "global.windowStyle"
            or path == "global.fontStyle"
            or path == "global.fontSize"
        then
            self:ApplyStyle()
            return
        end

        if path == "lootHelper.lockLootWindow" then
            self:ApplyLockState()
            return
        end

        if path == "lootHelper.minimizedHeaderOpacity" then
            if LH.Window and LH.Window.ApplyMinimizedOpacity then
                LH.Window:ApplyMinimizedOpacity()
            end
            return
        end

        if path == "lootHelper.showMembersNotInRaid" then
            self:RequestRefresh("SettingsChanged:" .. path)
            return
        end
    end)
end

function Controller:_HookProfileChanges()
    if self._hookedProfile then return end

    if type(SF.SetActiveProfileById) == "function" then
        self._hookedProfile = true
        hooksecurefunc(SF, "SetActiveProfileById", function(_, profileId)
            self:OnActiveProfileChanged(profileId)
        end)
    end
end

function Controller:_HookProfileMutators()
    if self._hookedProfileMutators then return end

    local LP = SF.LootProfile
    if type(LP) ~= "table" then
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function()
                if self and self._inited then
                    self:_HookProfileMutators()
                end
            end)
        end
        return
    end

    local ctrl = self

    local function HookMethod(methodName)
        if type(LP[methodName]) ~= "function" then return end

        hooksecurefunc(LP, methodName, function(profileSelf, ...)
            ctrl:_OnProfileMutated(profileSelf, HookMethod)
        end)
    end

    HookMethod("SetProfileName")
    HookMethod("SetPointName")

    self._hookedProfileMutators = true
end

function Controller:_HookSessionMutators()
    if self._hookedSessionMutators then return end

    local sync = SF.LootHelperSync
    if type(sync) ~= "table" then
        if C_Timer and C_Timer.After then
            C_Timer.After(0, function()
                if self and self._inited then
                    self:_HookSessionMutators()
                end
            end)
        end
        return
    end

    if type(sync.StartSession) == "function" then
        hooksecurefunc(sync, "StartSession", function()
            self:RequestRefresh("SessionStarted")
        end)
    end

    if type(sync.EndSession) == "function" then
        hooksecurefunc(sync, "EndSession", function()
            self:RequestRefresh("SessionEnded")
        end)
    end

    self._hookedSessionMutators = true
end

function Controller:_OnProfileMutated(profileSelf, source)
    local active = SF.GetActiveProfile and SF:GetActiveProfile() or nil
    if not active or active ~= profileSelf then
        return
    end

    self:RefreshTitle()
end

function Controller:OnActiveProfileChanged(profileId)
    self:RefreshTitle()
    self:EvaluateVisibility("ActiveProfileChanged")
end

-- TODO: Could we create a hook for profile point changes?

-- ===================================================
-- Public API
-- ===================================================
function Controller:Init()
    if self._inited then return end
    self._inited = true

    local frame = LH.Window:Create()
    self:_InitRosterView(frame)
    local events = SF.LootHelperEvents
    if events and events.InitDataHooks then
        events:InitDataHooks()
    end
    self:_BindLootHelperEvents()

    -- Wire title bar buttons
    frame.OnGearClicked = function()
        self:OpenSettings()
    end

    frame.OnPlayClicked = function()
        self:OnPlayClicked()
    end

    frame.OnMinimizeClicked = function()
        self:OnMinimizeClicked()
    end

    frame.OnCloseClicked = function()
        self:OnCloseClicked()
    end

    self:_InitEvents()
    self:_HookSettingsStore()
    self:_HookProfileChanges()
    self:_HookProfileMutators()
    self:_HookSessionMutators()

    -- self:RefreshTitle()
    self:ApplyStyle()

    self:ApplyLockState()

    if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            self:EvaluateVisibility("InitDeferred")
        end)
    else
        self:EvaluateVisibility("InitImmediate")
    end
end

-- Get the Loot Helper main frame
-- @return Frame|nil Main frame or nil if not created
function Controller:GetFrame()
    return LH.Window and LH.Window:GetFrame() or nil
end

function Controller:ApplyStyle()
    local f = self:GetFrame()
    if not f then return end
    if LH.Style and LH.Style.Apply then
        LH.Style:Apply(f)
    end
    -- Style may refresh backdrop/title texture alphas; keep overall frame alpha.
    if LH.Window and LH.Window.ApplyMinimizedOpacity then
        LH.Window:ApplyMinimizedOpacity()
    end
end

-- Refresh the title bar information
-- Shown while a large profile arrives, or while totals are being recalculated
-- and the roster still holds the last complete ones.
local function ViewStatusText(profile)
    local Sync = SF.LootHelperSync
    local sessionProfileId = Sync and Sync.state and Sync.state.profileId
    local key, fallback
    if sessionProfileId and Sync.IsProfileImporting and Sync:IsProfileImporting(sessionProfileId) then
        key, fallback = "LOOT_PROFILE_RECEIVING", "Receiving profile"
    elseif profile and SF.LootDerivation and SF.LootDerivation.IsUpdating(profile) then
        key, fallback = "LOOT_VIEW_UPDATING", "Updating"
    else
        return nil
    end
    return SF.LocaleText and SF.LocaleText(key, fallback) or fallback
end

function Controller:RefreshTitle()
    local primaryTitle = "Points"
    local pointName = ""
    local canAdmin = false
    local rewardPot = false
    local potText = nil
    local status = ViewStatusText(SF.GetActiveProfile and SF:GetActiveProfile() or nil)

    if SF.GetActiveProfile then
        local p = SF:GetActiveProfile()
        if p then
           local Imp = SF.LootHelperImpersonation
           if Imp and Imp.IsEffectiveLocalAdmin then
            canAdmin = Imp:IsEffectiveLocalAdmin(p) and true or false
           elseif p.IsCurrentUserAdmin then
            canAdmin = p:IsCurrentUserAdmin() and true or false
           end

           rewardPot = p.IsRewardPotMode and p:IsRewardPotMode() and true or false
           if rewardPot then
            primaryTitle = "Attendance"
            if p.GetCurrentRewardPotCopper then
                local copper = p:GetCurrentRewardPotCopper() or 0
                if SF.FormatMoney then
                    potText = "Reward Pot: " .. SF.FormatMoney(copper)
                else
                    potText = "Reward Pot: " .. tostring(copper)
                end
            end
           else
            primaryTitle = "Points"
            if p.GetPointName then
                local v = p:GetPointName()
                v = tostring(v or ""):match("^%s*(.-)%s*$")  -- trim
                if v ~= "" then
                    primaryTitle = v
                end
            end
           end
        end
    end

    if status then
        primaryTitle = primaryTitle .. " (" .. status .. ")"
    end

    if LH.Window then
        LH.Window:SetProfileName(primaryTitle)
        LH.Window:SetPointName(pointName)
        if LH.Window.SetRewardPotHeader then
            LH.Window:SetRewardPotHeader(rewardPot, potText)
        end
        LH.Window:SetPlayButtonVisible(canAdmin)
        LH.Window:SetSessionActive(IsSessionActive())
    end
end

-- Handle OpenSettings action
function Controller:OpenSettings()
    -- Use standalone settings window (Blizzard Settings API is disabled)
    if SF.SettingsWindow and SF.SettingsWindow.ShowPage then
        SF.SettingsWindow:ShowPage("lootHelper")
        return
    end

    -- Fallback Message
    print("SpectrumFederation: Open Settings → AddOns → Spectrum Federation Settings → Loot Helper Settings")
end

function Controller:OnMinimizeClicked()
    if LH.Window and LH.Window.ToggleMinimized then
        LH.Window:ToggleMinimized()
    end
end

function Controller:OnCloseClicked()
    self:HideWindow("CloseButton")
end

function Controller:OnMinimizedStateChanged(minimized)
    self:_SyncReadinessListener()
    if not minimized then
        self:RequestRefresh("Restored")
    end
end

function Controller:OnPlayClicked()
    if not (SF.LootHelperSync and SF.LootHelperSync.StartSession and SF.LootHelperSync.EndSession) then
        if SF.PrintError then
            SF:PrintError("Loot Helper Sync system not available")
        end
        return
    end

    local dialogs = SF.SettingsUI and SF.SettingsUI.Dialogs

    local function Confirm(message, acceptText, onAccept)
        if dialogs and dialogs.Confirm then
            dialogs:Confirm(message, acceptText, onAccept)
            return
        end
        onAccept()
    end

    if IsSessionActive() then
        Confirm("Stop the active Loot Helper session?", "Stop Session", function()
            local Imp = SF.LootHelperImpersonation
            if Imp and Imp.IsEffectiveLocalAdmin and not Imp:IsEffectiveLocalAdmin() then
                if SF.PrintError then
                    SF:PrintError("Cannot end a session while previewing as a non-admin.")
                end
                self:RequestRefresh("PlayButtonEndSessionDenied")
                return
            end
            local ok = SF.LootHelperSync:EndSession("manual")
            if not ok and SF.PrintError then
                SF:PrintError("Failed to end session (no active session?)")
            end
            self:RequestRefresh("PlayButtonEndSession")
        end)
        return
    end

    local profileId = GetActiveProfileId()
    if not profileId then
        if SF.PrintError then
            SF:PrintError("No active profile selected. Use /sf switchprofile <name> or /sf createprofile <name>")
        end
        return
    end

    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalAdmin and not Imp:IsEffectiveLocalAdmin() then
        if SF.PrintError then
            SF:PrintError("Cannot start a session while previewing as a non-admin.")
        end
        return
    end

    Confirm("Start a Loot Helper session for the active profile?", "Start Session", function()
        local ImpNow = SF.LootHelperImpersonation
        if ImpNow and ImpNow.IsEffectiveLocalAdmin and not ImpNow:IsEffectiveLocalAdmin() then
            if SF.PrintError then
                SF:PrintError("Cannot start a session while previewing as a non-admin.")
            end
            self:RequestRefresh("PlayButtonStartSessionDenied")
            return
        end
        -- StartSession prints the specific failure reason when chat is warranted.
        -- Do not add a second generic PrintError here (duplicate session-start noise).
        local sessionId = SF.LootHelperSync:StartSession(profileId)
        if not sessionId and SF.Debug then
            SF.Debug:Warn("LootHelperUI", "Play-button StartSession returned nil (callee reported the failure)")
        end
        self:RequestRefresh("PlayButtonStartSession")
    end)
end

-- TODO: Temporary to verify skeleton exists
function Controller:ShowDebug()
    self:Init()
    self:EvaluateVisibility("ShowDebug")
end

function Controller:ApplyLockState()
    local locked = false

    if SF.SettingsStore and SF.SettingsStore.Get then
        locked = SF.SettingsStore:Get("lootHelper.lockLootWindow") and true or false
    else
        local db = SF.lootHelperDB or (SpectrumFederationDB and SpectrumFederationDB.lootHelper)
        locked = db and db.lockLootWindow and true or false
    end

    if LH.Window and LH.Window.SetLocked then
        LH.Window:SetLocked(locked)
    end
end

function Controller:_InitRosterView(frame)
    if self._rosterView then return end
    if not (LH.RosterView and LH.RosterView.new) then return end
    if not frame or not frame.Content then return end

    -- Hide any old placeholder
    if frame.Content.Placeholder then
        frame.Content.Placeholder:Hide()
    end

    self._rosterView = LH.RosterView.new(frame.Content, self)
    frame.Content.RosterView = self._rosterView -- so Style.lua can reach it
end

function Controller:_IsRosterContentVisible()
    local f = self:GetFrame()
    if not f or not f:IsShown() then
        return false
    end
    -- Content:IsShown is the real visibility signal. A stale minimized flag
    -- must not skip roster rebuilds while the list is on-screen.
    if f.Content and f.Content.IsShown and f.Content:IsShown() then
        return true
    end
    if LH.Window and LH.Window.IsMinimized and LH.Window:IsMinimized() then
        return false
    end
    return true
end

function Controller:RefreshRoster()
    if not self:_IsRosterContentVisible() then
        return
    end

    local profile = SF.GetActiveProfile and SF:GetActiveProfile() or nil
    local rows, meta = LH.RosterModel:Build(profile)

    if self._rosterView then
        self._rosterView:Render(rows, meta)
    end
end

function Controller:RequestRefresh(reason)
    if self._refreshScheduled then return end
    self._refreshScheduled = true

    if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            self._refreshScheduled = false
            self:RefreshTitle()
            self:ApplyStyle()
            self:RefreshRoster()
        end)
    else
        self._refreshScheduled = false
        self:RefreshTitle()
        self:ApplyStyle()
        self:RefreshRoster()
    end
end

function Controller:_BindLootHelperEvents()
    if self._boundLHEvents then return end
    local E = SF.LootHelperEvents
    if not E or not E.Register then return end

    E:Register("DATA_CHANGED", function(owner, eventName, reason, payload)
        owner:RequestRefresh("DATA_CHANGED:" .. tostring(reason))
        
        -- Also refresh equipment window if visible
        if LH.EquipmentWindow and LH.EquipmentWindow.IsShown and LH.EquipmentWindow:IsShown() then
            if LH.EquipmentWindow.Refresh then
                LH.EquipmentWindow:Refresh()
            end
        end
    end, self)

    self._boundLHEvents = true
end

function Controller:_BindReadinessListener()
    if self._readinessListenerBound then
        return
    end
    if not (SF.RaidCheck and SF.RaidCheck.RegisterTroubleshootingListener) then
        return
    end
    SF.RaidCheck:RegisterTroubleshootingListener("lootHelperRoster", function(_, reason)
        -- TOOLTIP_DATA_UPDATE only invalidates prepared-slot caches for the
        -- Raid Equipment audit table. Glance readiness reads inspect cache /
        -- last-good / local player and must not rebuild the roster on hover.
        if reason == "tooltip" then
            return
        end
        if self:_IsRosterContentVisible() then
            self:RequestRefresh("EquipmentCache")
        end
    end)
    self._readinessListenerBound = true
end

function Controller:_UnbindReadinessListener()
    if not self._readinessListenerBound then
        return
    end
    if SF.RaidCheck and SF.RaidCheck.UnregisterTroubleshootingListener then
        SF.RaidCheck:UnregisterTroubleshootingListener("lootHelperRoster")
    end
    self._readinessListenerBound = false
end

function Controller:_SyncReadinessListener()
    if self:_IsRosterContentVisible() then
        self:_BindReadinessListener()
    else
        self:_UnbindReadinessListener()
    end
end

-- ===================================================
-- Action Handlers
-- ===================================================

-- Handle adding a raid non-member to the active profile
function Controller:OnAddRaidNonMember(model)
    if not model or not model.memberId then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnAddRaidNonMember: Invalid model provided")
        end
        return
    end

    -- Get active profile
    local profile = SF.GetActiveProfile and SF:GetActiveProfile() or nil
    if not profile then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnAddRaidNonMember: No active profile")
        end
        return
    end

    -- Check effective local admin permissions
    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalAdmin then
        if not Imp:IsEffectiveLocalAdmin(profile) then
            if SF.Debug then
                SF.Debug:Warn("LH_WINDOW", "OnAddRaidNonMember: User is not an effective local admin")
            end
            return
        end
    elseif profile.IsCurrentUserAdmin and not profile:IsCurrentUserAdmin() then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnAddRaidNonMember: User is not admin")
        end
        return
    end

    -- Create member instance
    local memberId = model.memberId
    local className = model.class or "UNKNOWN"

    -- Use existing Member.new constructor
    if not SF.Member or not SF.Member.new then
        if SF.Debug then
            SF.Debug:Error("LH_WINDOW", "OnAddRaidNonMember: SF.Member.new not available")
        end
        return
    end

    local member = SF.Member.new(memberId, SF.MemberRoles.MEMBER, className)
    if not member then
        if SF.Debug then
            SF.Debug:Error("LH_WINDOW", "OnAddRaidNonMember: Failed to create member instance for %s", tostring(memberId))
        end
        return
    end

    -- Add member to profile
    if not profile.AddMember then
        if SF.Debug then
            SF.Debug:Error("LH_WINDOW", "OnAddRaidNonMember: Profile does not support AddMember")
        end
        return
    end

    local ok = profile:AddMember(member)
    if ok then
        if SF.Debug then
            SF.Debug:Info("LH_WINDOW", "Added member to profile: %s", tostring(memberId))
        end
        -- Note: AddMember hook will also fire LP:AddMember event
    else
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "Failed to add member to profile: %s", tostring(memberId))
        end
    end
end

-- Handle equipment button click
function Controller:OnEquipmentClicked(model)
    if not model or model.type ~= "PROFILE_MEMBER" then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnEquipmentClicked: Invalid model or not a profile member")
        end
        return
    end

    -- Get active profile
    local profile = SF.GetActiveProfile and SF:GetActiveProfile() or nil
    if not profile then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnEquipmentClicked: No active profile")
        end
        return
    end

    -- Get member object
    local memberObj = model.member
    if not memberObj and model.memberId then
        -- Try to get member from profile
        if profile.getMemberByID then
            memberObj = profile:getMemberByID(model.memberId)
        elseif profile.GetMemberByID then
            memberObj = profile:GetMemberByID(model.memberId)
        end
    end

    if not memberObj then
        if SF.Debug then
            SF.Debug:Warn("LH_WINDOW", "OnEquipmentClicked: Could not find member object for %s", tostring(model.memberId))
        end
        return
    end

    -- Check effective local admin permissions
    local canAdmin = false
    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalAdmin then
        canAdmin = Imp:IsEffectiveLocalAdmin(profile) and true or false
    elseif profile.IsCurrentUserAdmin then
        canAdmin = profile:IsCurrentUserAdmin() and true or false
    end

    -- Create equipment window if needed
    if LH.EquipmentWindow and LH.EquipmentWindow.Create then
        LH.EquipmentWindow:Create()
    end

    -- Show equipment window
    if LH.EquipmentWindow and LH.EquipmentWindow.ShowForMember then
        local mainFrame = self:GetFrame()
        LH.EquipmentWindow:ShowForMember(mainFrame, model, memberObj, canAdmin, profile)
    end
end
