-- Production-Lua tests for Loot Helper impersonation (Preview as Non-Admin).
-- Run from the repository root: lua5.1 tests/lua/impersonation_tests.lua

local failures = 0
local passes = 0

local function fail(message)
    failures = failures + 1
    io.stderr:write("FAIL: " .. message .. "\n")
end

local function pass(message)
    passes = passes + 1
    io.stdout:write("ok: " .. message .. "\n")
end

local function assertTrue(cond, message)
    if cond then
        pass(message)
    else
        fail(message)
    end
end

local function assertEq(actual, expected, message)
    if actual == expected then
        pass(message)
    else
        fail(string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
    end
end

local function assertFalse(cond, message)
    assertTrue(not cond, message)
end

-- ---------------------------------------------------------------------------
-- Minimal WoW / addon environment
-- ---------------------------------------------------------------------------
local PLAYER = "Tester-Garona"

function strtrim(s)
    return tostring(s or ""):match("^%s*(.-)%s*$") or ""
end

function string.trim(s)
    return strtrim(s)
end

function GetRealmName()
    return "Garona"
end

function UnitName(unit)
    if unit == "player" then
        return "Tester"
    end
    return "Unknown"
end

function UnitFullName(unit)
    if unit == "player" then
        return "Tester", "Garona"
    end
    return "Unknown", "Garona"
end

function UnitClass()
    return "Warrior", "WARRIOR"
end

function GetServerTime()
    return 1700000000
end

function GetTime()
    return 0
end

INVSLOT_HEAD = 1
INVSLOT_NECK = 2
INVSLOT_SHOULDER = 3
INVSLOT_BACK = 15
INVSLOT_CHEST = 5
INVSLOT_WRIST = 9
INVSLOT_HAND = 10
INVSLOT_WAIST = 6
INVSLOT_LEGS = 7
INVSLOT_FEET = 8
INVSLOT_FINGER1 = 11
INVSLOT_FINGER2 = 12
INVSLOT_TRINKET1 = 13
INVSLOT_TRINKET2 = 14
INVSLOT_MAINHAND = 16
INVSLOT_OFFHAND = 17

function GetItemInfoInstant(link)
    local text = tostring(link)
    local id = text:match("item:(%d+)") or text:match("^(%d+)$")
    if id == "19001" then
        return 19001, "Armor", "Plate", "INVTYPE_HEAD", 134400, 4, 4
    end
    return nil
end

CreateFrame = CreateFrame or function()
    local f = {
        shown = false,
        scripts = {},
        points = {},
    }
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:HookScript(ev, fn) self.scripts[ev] = fn end
    function f:RegisterEvent() end
    function f:SetPoint() end
    function f:SetAllPoints() end
    function f:SetSize() end
    function f:SetHeight(h) self.height = h end
    function f:SetWidth() end
    function f:Show() self.shown = true end
    function f:Hide() self.shown = false end
    function f:IsShown() return self.shown end
    function f:CreateTexture()
        return {
            SetAllPoints = function() end,
            SetColorTexture = function() end,
            SetPoint = function() end,
            SetHeight = function() end,
            SetAtlas = function() end,
        }
    end
    function f:CreateFontString()
        return {
            SetPoint = function() end,
            SetText = function() end,
            SetTextColor = function() end,
            SetJustifyH = function() end,
            SetJustifyV = function() end,
            SetWordWrap = function() end,
            SetFontObject = function() end,
        }
    end
    function f:EnableMouse() end
    function f:SetMovable() end
    function f:SetClampedToScreen() end
    function f:RegisterForDrag() end
    function f:SetFrameStrata() end
    function f:SetBackdrop() end
    function f:SetBackdropColor() end
    function f:SetBackdropBorderColor() end
    function f:SetNormalTexture() end
    function f:SetHighlightTexture() end
    function f:SetPushedTexture() end
    return f
end

SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
SpectrumFederationDebugDB = { enabled = false, logs = {} }

local SF = {}
local printed = {}

local function loadModule(relative)
    local chunk = assert(loadfile(relative))
    chunk("SpectrumFederation", SF)
end

loadModule("SpectrumFederation/modules/NameUtil.lua")
loadModule("SpectrumFederation/modules/core.lua")
loadModule("SpectrumFederation/modules/MessageHelpers.lua")
loadModule("SpectrumFederation/modules/LootHelper/Members.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogValidators.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogs.lua")
loadModule("SpectrumFederation/modules/LootHelper/JobLane.lua")
loadModule("SpectrumFederation/modules/LootHelper/Identity.lua")
loadModule("SpectrumFederation/modules/LootHelper/SpecWeapons.lua")
loadModule("SpectrumFederation/modules/LootHelper/Bis.lua")
loadModule("SpectrumFederation/modules/LootHelper/Profiles.lua")
loadModule("SpectrumFederation/modules/LootHelper/Derivation.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootHelper.lua")
loadModule("SpectrumFederation/modules/LootHelper/Impersonation.lua")
loadModule("SpectrumFederation/modules/Settings/Store.lua")
loadModule("SpectrumFederation/modules/SlashCommands.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/00_Namespace.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/07_Validation.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/18_PublicAPI.lua")
loadModule("SpectrumFederation/modules/RaidEquipment/CheckRun.lua")
loadModule("SpectrumFederation/modules/RaidCheck.lua")
loadModule("SpectrumFederation/modules/UI/LootHelper/Controller.lua")

function SF:GetPlayerFullIdentifier()
    return PLAYER
end

function SF:GetPlayerClass()
    return "WARRIOR"
end

function SF:PrintInfo(message)
    printed[#printed + 1] = { "info", tostring(message) }
end

function SF:PrintSuccess(message)
    printed[#printed + 1] = { "success", tostring(message) }
end

function SF:PrintError(message)
    printed[#printed + 1] = { "error", tostring(message) }
end

function SF:PrintWarning(message)
    printed[#printed + 1] = { "warn", tostring(message) }
end

local Imp = SF.LootHelperImpersonation
local Sync = SF.LootHelperSync
local Controller = SF.LootHelperWindow.Controller

Sync.state = Sync.state or {
    active = false,
    requests = {},
    helpers = {},
    adminStatuses = {},
}
function Sync:_EnforceGroupedSessionActive()
    return "RAID"
end
function Sync:_SelfId()
    return PLAYER
end
function Sync:_Now()
    return 1
end
function Sync:FindLocalProfileById(profileId)
    return SF.lootHelperDB and SF.lootHelperDB.profiles and SF.lootHelperDB.profiles[profileId]
end
function Sync:_GetProfileAdminUsers(profile)
    if profile and profile.GetAdminUsers then
        return profile:GetAdminUsers()
    end
    return profile and profile._adminUsers
end
function Sync:_PersistSessionState() end
function Sync:_ResetSessionSafeMode() end
function Sync:_ResetLocalSafeMode() end
function Sync:RebuildProfile() end
function Sync:UpdatePeersFromRoster() end
function Sync:TouchPeer() end
function Sync:LogSessionPointsSummary() end
function Sync:BeginAdminConvergence() end
function Sync:_NextNonce()
    return "SES1"
end
if type(Sync.IsSessionActive) ~= "function" then
    function Sync:IsSessionActive()
        return self.state and self.state.active and true or false
    end
end

local function resetDB()
    SF.lootHelperDB = {
        enabled = true,
        profiles = {},
        activeProfileId = nil,
        activeProfile = nil,
        window = {},
        syncSession = {},
    }
    SpectrumFederationDB.lootHelper = SF.lootHelperDB
    Imp._active = false
    Imp._profileId = nil
    Imp._listeners = {}
    Imp._hooksInstalled = false
    Imp._inited = false
    Imp._slashRegistered = false
    printed = {}
    Imp:Init()
end

local function makeProfile(name)
    local profile = SF.LootProfile.new(name)
    assert(profile, "failed to create profile " .. tostring(name))
    SF.lootHelperDB.profiles[profile:GetProfileId()] = profile
    return profile
end

local function setActive(profile)
    SF:SetActiveProfileById(profile:GetProfileId())
end

-- ---------------------------------------------------------------------------
-- Core runtime
-- ---------------------------------------------------------------------------
resetDB()
assertFalse(Imp:Enable(), "no active profile cannot enable")
assertEq(select(2, Imp:CanEnable()), "No active Loot Helper profile.", "no-profile enable error")

local p1 = makeProfile("Alpha")
local p2 = makeProfile("Beta")
setActive(p1)

assertTrue(p1:IsCurrentUserAdmin(), "creator is canonical admin")
assertTrue(p1:IsCurrentUserOwner(), "creator is canonical owner")
assertTrue(Imp:CanEnable(), "canonical admin can enable")
assertTrue(Imp:CanShowToggle(), "canonical admin can see toggle")

local savedPlayer = PLAYER
PLAYER = "Other-Garona"
assertFalse(p1:IsCurrentUserAdmin(), "other player is not canonical admin")
assertFalse(Imp:CanEnable(), "canonical non-admin cannot enable via API")
Imp:HandleSlash("on")
local deniedOn = false
for i = 1, #printed do
    if printed[i][1] == "error" then
        deniedOn = true
    end
end
assertTrue(deniedOn, "canonical non-admin cannot enable via slash")
PLAYER = savedPlayer
printed = {}

local callbacks = 0
Imp:RegisterCallback(function()
    callbacks = callbacks + 1
end)

assertTrue(Imp:Enable(), "canonical admin enable succeeds")
assertEq(callbacks, 1, "enable notifies once")
assertTrue(Imp:IsActive(), "impersonation is active")
assertTrue(p1:IsCurrentUserAdmin(), "canonical admin truth unchanged while impersonating")
assertTrue(p1:IsCurrentUserOwner(), "canonical owner truth unchanged while impersonating")
assertFalse(Imp:IsEffectiveLocalAdmin(p1), "effective admin is false while impersonating")
assertFalse(Imp:IsEffectiveLocalOwner(p1), "effective owner is false while impersonating")

assertTrue(Imp:Enable(), "enable is idempotent")
assertEq(callbacks, 1, "idempotent enable does not notify again")

assertTrue(Imp:Disable("test"), "disable restores")
assertEq(callbacks, 2, "disable notifies once")
assertTrue(Imp:IsEffectiveLocalAdmin(p1), "disable restores effective admin")
assertTrue(Imp:IsEffectiveLocalOwner(p1), "disable restores effective owner")
assertFalse(Imp:Disable("test"), "disable is idempotent")
assertEq(callbacks, 2, "idempotent disable does not notify again")
local idle = Imp:GetRuntimeState()
assertEq(idle.active, false, "inactive record active=false")
assertEq(idle.profileId, nil, "inactive record profileId is nil")

assertTrue(Imp:Enable(), "re-enable for switch tests")
assertEq(callbacks, 3, "second enable notifies")
setActive(p2)
assertFalse(Imp:IsActive(), "profile switch clears impersonation")
local afterSwitch = Imp:GetRuntimeState()
assertEq(afterSwitch.active, false, "switch clears raw active")
assertEq(afterSwitch.profileId, nil, "switch clears raw profileId")
assertEq(callbacks, 4, "profile switch notifies once")
setActive(p1)
assertFalse(Imp:IsActive(), "switching back does not reactivate")
assertEq(callbacks, 4, "switching back does not notify")

assertTrue(Imp:Enable(), "enable before admin-loss")
assertEq(callbacks, 5, "enable after switch-back notifies")
p1._adminUsers = { "Someone-Else" }
p1._owner = "Someone-Else"
Imp:ValidateBoundState("lost-admin")
assertFalse(Imp:IsActive(), "canonical admin loss clears impersonation")
assertEq(callbacks, 6, "admin loss notifies once")
p1._adminUsers = { PLAYER }
p1._owner = PLAYER

-- ---------------------------------------------------------------------------
-- Persistence / schema / serialized admin state
-- ---------------------------------------------------------------------------
local schemaFile = io.open("SpectrumFederation/modules/Settings/Schema.lua", "r")
local schemaText = schemaFile:read("*a")
schemaFile:close()
assertTrue(not schemaText:lower():find("impersonat"), "no impersonation SavedVariables/schema data")

local storeFile = io.open("SpectrumFederation/modules/Settings/Store.lua", "r")
local storeText = storeFile:read("*a")
storeFile:close()
assertTrue(not storeText:lower():find("impersonat"), "Store has no impersonation persistence")

local adminsBefore = { p1._adminUsers[1] }
local ownerBefore = p1._owner
assertTrue(Imp:Enable(), "enable for serialization check")
assertEq(p1._adminUsers[1], adminsBefore[1], "admin list unchanged while impersonating")
assertEq(p1._owner, ownerBefore, "owner unchanged while impersonating")
Imp:Disable("serialize")

-- ---------------------------------------------------------------------------
-- Slash: role-escalation rejected; status does not toggle
-- ---------------------------------------------------------------------------
printed = {}
Imp:HandleSlash("")
assertFalse(Imp:IsActive(), "bare impersonate does not toggle")
Imp:HandleSlash("status")
assertFalse(Imp:IsActive(), "status does not toggle")
printed = {}
Imp:HandleSlash("admin")
local rejectedAdmin = false
for i = 1, #printed do
    if printed[i][1] == "error" then
        rejectedAdmin = true
    end
end
assertTrue(rejectedAdmin, "slash admin is rejected")
assertFalse(Imp:IsActive(), "slash admin does not enable")
printed = {}
Imp:HandleSlash("as-admin")
local rejectedAsAdmin = false
for i = 1, #printed do
    if printed[i][1] == "error" then
        rejectedAsAdmin = true
    end
end
assertTrue(rejectedAsAdmin, "slash as-admin is rejected")
assertFalse(Imp:IsActive(), "slash as-admin does not enable")

-- ---------------------------------------------------------------------------
-- Canonical sync authorization / CanSelfCoordinate
-- ---------------------------------------------------------------------------
setActive(p1)
local canCoord, coordWhy = Sync:CanSelfCoordinate(p1:GetProfileId())
assertTrue(canCoord, "CanSelfCoordinate true before impersonation: " .. tostring(coordWhy))
assertTrue(Imp:Enable(), "enable before CanSelfCoordinate")
local canCoord2, coordWhy2 = Sync:CanSelfCoordinate(p1:GetProfileId())
assertTrue(canCoord2, "CanSelfCoordinate unaffected by impersonation: " .. tostring(coordWhy2))
assertTrue(Sync:IsSenderAuthorized(p1:GetProfileId(), PLAYER), "IsSenderAuthorized stays canonical")

-- ---------------------------------------------------------------------------
-- Rename
-- ---------------------------------------------------------------------------
local originalName = p1:GetProfileName()
local logCountBefore = #(p1._lootLogs or {})
local renameOk, renameErr = SF:RenameActiveLootHelperProfile("RenamedWhilePreviewing")
assertFalse(renameOk, "rename cannot mutate while impersonating")
assertEq(p1:GetProfileName(), originalName, "profile name unchanged while impersonating")
assertEq(#(p1._lootLogs or {}), logCountBefore, "rename while impersonating adds no log")

local specOk = p1:SetMemberSpec(PLAYER, 71)
assertFalse(specOk, "SetMemberSpec denied while impersonating")
local manOk = p1:AddManualAward(PLAYER, "|cffffffff|Hitem:19001::::::::80:::::::::|h[Helm]|h|r")
assertFalse(manOk, "AddManualAward denied while impersonating")
local ovOk = p1:ApplyBisOverride("CLEAR", { viewMember = PLAYER, targetAssignmentId = "missing" })
assertFalse(ovOk, "ApplyBisOverride denied while impersonating")
assertEq(#(p1._lootLogs or {}), logCountBefore, "BiS writers add no logs while impersonating")

-- Stale Rename callback: capture like Settings Prompt, enable, then accept
Imp:Disable("rename-setup")
assertTrue(Imp:IsEffectiveLocalAdmin(p1), "effective admin restored before stale rename setup")
local staleRename = function(newName)
    return SF:RenameActiveLootHelperProfile(newName)
end
assertTrue(Imp:Enable(), "enable after opening rename")
local staleOk = staleRename("StaleName")
assertFalse(staleOk, "stale Rename callback cannot mutate")
assertEq(p1:GetProfileName(), originalName, "stale rename leaves name unchanged")
assertEq(#(p1._lootLogs or {}), logCountBefore, "stale rename adds no log")

-- ---------------------------------------------------------------------------
-- Reset All
-- ---------------------------------------------------------------------------
callbacks = 0
Imp._listeners = {}
Imp:RegisterCallback(function()
    callbacks = callbacks + 1
end)
Imp:Invalidate("reset-all-setup")
callbacks = 0
assertTrue(Imp:Enable(), "enable before reset all")
assertTrue(Imp:IsActive(), "impersonation is active before Reset All")
assertEq(callbacks, 1, "reset-all setup enable notifies")
callbacks = 0
local resetOk = SF:ResetAllLootHelperSettings()
assertTrue(resetOk, "ResetAllLootHelperSettings succeeds")
assertEq(callbacks, 1, "Reset All emits one real transition")
local raw = Imp:GetRuntimeState()
assertEq(raw.active, false, "Reset All clears raw active")
assertEq(raw.profileId, nil, "Reset All clears raw profileId")
assertFalse(Imp:IsActive(), "Reset All ends impersonation")

-- Recreate profiles after reset
p1 = makeProfile("Alpha")
p2 = makeProfile("Beta")
setActive(p1)

-- ---------------------------------------------------------------------------
-- Raid Check consequences abort
-- ---------------------------------------------------------------------------
assertTrue(Imp:Enable(), "enable before raid-check abort")
local awarded = false
local potChanged = false
local whispered = false
local completePrinted = false
local memberId = PLAYER
local fakeMember = {
    IncrementPoints = function()
        awarded = true
        return true
    end,
    IncrementAttendance = function()
        awarded = true
        return true
    end,
    GetFullIdentifier = function()
        return memberId
    end,
}
function p1.GetRaidCheckConfig()
    return {
        enableWhispersRaid = true,
        enableWhispersRaidPrepared = true,
        pointsAwardPerRaidCheck = 1,
        slots = {},
    }
end
function p1.IsRewardPotMode()
    return false
end
function p1.AdjustRewardPot()
    potChanged = true
    return true
end
function p1.GetMemberByID()
    return fakeMember
end
function p1.getMemberByID()
    return fakeMember
end

local origSend = SendChatMessage
function SendChatMessage()
    whispered = true
end

local origPrintSuccess = SF.PrintSuccess
function SF:PrintSuccess(message)
    if tostring(message):find("Complete") then
        completePrinted = true
    end
    return origPrintSuccess(self, message)
end

local CheckRun = SF.RaidEquipment.CheckRun
local run = {
    profileId = p1:GetProfileId(),
    consequencesApplied = false,
    classified = true,
    classifiedResults = {
        [memberId] = { class = CheckRun.CLASS.PREPARED, verified = CheckRun.VERIFIED.FULL },
    },
    targetIds = { memberId },
    players = { [memberId] = { guid = "Player-1", } },
    mode = "raid",
    cfg = p1:GetRaidCheckConfig(),
}
SF.RaidCheck:_ApplyCheckConsequences(run)
assertTrue(run.consequencesApplied, "in-flight Raid Check is settled so it cannot replay")
assertFalse(awarded, "abort does not award points")
assertFalse(potChanged, "abort does not change Reward Pot")
assertFalse(whispered, "abort does not send admin Raid Check whispers")
assertFalse(completePrinted, "abort does not report successful completion")
local abortMsg = false
for i = 1, #printed do
    if printed[i][2]:find("viewing the profile as a non%-admin") then
        abortMsg = true
    end
end
assertTrue(abortMsg, "abort prints impersonation error")

SF.PrintSuccess = origPrintSuccess
SendChatMessage = origSend

-- Replay after impersonation ends must not apply the aborted run.
Imp:Disable("after-raid-check")
local replayAwarded = false
fakeMember.IncrementPoints = function()
    replayAwarded = true
    return true
end
SF.RaidCheck:_ApplyCheckConsequences(run)
assertFalse(replayAwarded, "settled abort cannot replay after impersonation ends")

-- ---------------------------------------------------------------------------
-- StartSession denied; EndSession internal still works; slash session end denied
-- ---------------------------------------------------------------------------
assertTrue(Imp:Enable(), "enable before session tests")
local enforceCalled = false
local origEnforce = Sync._EnforceGroupedSessionActive
function Sync:_EnforceGroupedSessionActive(reason)
    enforceCalled = true
    if origEnforce then
        return origEnforce(self, reason)
    end
    return "RAID"
end
local sessionId = Sync:StartSession(p1:GetProfileId())
assertEq(sessionId, nil, "StartSession denied while impersonating")
assertFalse(enforceCalled, "StartSession impersonation gate runs before grouped/coord checks")
local stillCoord, stillWhy = Sync:CanSelfCoordinate(p1:GetProfileId())
assertTrue(stillCoord, "canonical coordination remains available: " .. tostring(stillWhy))

Sync.state.active = true
Sync.state.isCoordinator = true
Sync.state.sessionId = "SES-TEST"
Sync.state.profileId = p1:GetProfileId()
Sync.state.coordinator = PLAYER
Sync.state.coordEpoch = 1
Sync.state.requests = {}
Sync.state.helpers = {}
local origReset = Sync._ResetSessionState
function Sync:_ResetSessionState(reason)
    self.state.active = false
    self._endedReason = reason
end
local ended = Sync:EndSession("manual", false)
assertTrue(ended ~= false, "internal EndSession still runs while impersonating")
assertEq(Sync.state.active, false, "internal EndSession clears session")
Sync._ResetSessionState = origReset
Sync._EnforceGroupedSessionActive = origEnforce

SF:RegisterLootHelperSlashCommands()
Sync.EndSession = function()
    error("slash session end must not call EndSession while impersonating")
end
printed = {}
SF.SlashCommands.loot.handler("session end")
local slashDenied = false
for i = 1, #printed do
    if printed[i][1] == "error" and printed[i][2]:find("previewing as a non%-admin") then
        slashDenied = true
    end
end
assertTrue(slashDenied, "slash session end denied while impersonating")
printed = {}
SF.SlashCommands.loot.handler("session start")
local slashStartDenied = false
for i = 1, #printed do
    if printed[i][1] == "error" and printed[i][2]:find("previewing as a non%-admin") then
        slashStartDenied = true
    end
end
assertTrue(slashStartDenied, "slash session start denied while impersonating")

-- Restore a harmless EndSession for play-button test
function Sync:EndSession()
    self._playEndCalled = true
    return true
end
function Sync:IsSessionActive()
    return true
end

-- ---------------------------------------------------------------------------
-- Stale play-button Stop confirmation
-- ---------------------------------------------------------------------------
local capturedAccept
SF.SettingsUI = SF.SettingsUI or {}
SF.SettingsUI.Dialogs = {
    Confirm = function(_, _message, _acceptText, onAccept)
        capturedAccept = onAccept
    end,
}
Sync._playEndCalled = false
Controller:OnPlayClicked()
assertTrue(type(capturedAccept) == "function", "play-button stop opened a confirmation")
-- Dialog was opened as admin; impersonation is already on, so accept must fail closed.
capturedAccept()
assertFalse(Sync._playEndCalled, "stale play-button Stop cannot EndSession while impersonating")

Imp:Disable("cleanup")
Sync._playEndCalled = false
capturedAccept = nil
Controller:OnPlayClicked()
capturedAccept()
assertTrue(Sync._playEndCalled, "play-button Stop works again after impersonation ends")

-- Stale play-button Start confirmation: dialog opened as admin, then impersonation,
-- then accept must not call StartSession or print the generic group/raid error.
function Sync:IsSessionActive()
    return false
end
function Sync:StartSession()
    self._playStartCalled = true
    return "SES-TEST"
end
function SF.SettingsStore:GetActiveLootHelperProfileId()
    return SF.lootHelperDB and SF.lootHelperDB.activeProfileId
end
Sync._playStartCalled = false
capturedAccept = nil
printed = {}
Controller:OnPlayClicked()
assertTrue(type(capturedAccept) == "function", "play-button start opened a confirmation")
assertTrue(Imp:Enable(), "enable after opening start confirmation")
capturedAccept()
assertFalse(Sync._playStartCalled, "stale play-button Start cannot StartSession while impersonating")
local staleStartGeneric = false
local staleStartDenied = false
for i = 1, #printed do
    if printed[i][2]:find("not in a group/raid") then
        staleStartGeneric = true
    end
    if printed[i][1] == "error" and printed[i][2]:find("previewing as a non%-admin") then
        staleStartDenied = true
    end
end
assertTrue(staleStartDenied, "stale play-button Start prints impersonation deny")
assertFalse(staleStartGeneric, "stale play-button Start does not report a group/raid failure")

Imp:Disable("start-cleanup")
Sync._playStartCalled = false
capturedAccept = nil
Controller:OnPlayClicked()
capturedAccept()
assertTrue(Sync._playStartCalled, "play-button Start works again after impersonation ends")

-- ---------------------------------------------------------------------------
-- Chat noise classifications (#331): session start/end success + Raid Check summaries
-- ---------------------------------------------------------------------------
printed = {}
function Sync:IsSessionActive()
    return false
end
function Sync:StartSession()
    return "SES-CHAT-NOISE"
end
function Sync:EndSession()
    return true
end
capturedAccept = nil
Controller:OnPlayClicked()
capturedAccept()
local startSuccessPrinted = false
for i = 1, #printed do
    if printed[i][2]:find("Session started successfully", 1, true) then
        startSuccessPrinted = true
    end
end
assertFalse(startSuccessPrinted, "session start success is debug-only (no chat PrintSuccess)")

function Sync:IsSessionActive()
    return true
end
printed = {}
capturedAccept = nil
Controller:OnPlayClicked()
capturedAccept()
local endSuccessPrinted = false
for i = 1, #printed do
    if printed[i][2]:find("Session ended successfully", 1, true) then
        endSuccessPrinted = true
    end
end
assertFalse(endSuccessPrinted, "session end success chat PrintSuccess is removed")

printed = {}
SF.SlashCommands.loot.handler("session start")
startSuccessPrinted = false
for i = 1, #printed do
    if printed[i][2]:find("Session started successfully", 1, true) then
        startSuccessPrinted = true
    end
end
assertFalse(startSuccessPrinted, "slash session start success is debug-only")

printed = {}
SF.SlashCommands.loot.handler("session end")
endSuccessPrinted = false
for i = 1, #printed do
    if printed[i][2]:find("Session ended successfully", 1, true) then
        endSuccessPrinted = true
    end
end
assertFalse(endSuccessPrinted, "slash session end success chat is removed")

local systemMessages = {}
local debugInfos = {}
function SF:SystemMessage(message)
    systemMessages[#systemMessages + 1] = tostring(message)
end
SF.Debug = SF.Debug or {}
function SF.Debug:Info(category, fmt, ...)
    debugInfos[#debugInfos + 1] = {
        category = tostring(category),
        message = string.format(tostring(fmt or ""), ...),
    }
end
function SF.Debug:Warn() end
function SF.Debug:Error() end
function SF.Debug:Verbose() end

local missingId = "Missing-Garona"
local failedId = "Failed-Garona"
local recentId = "Recent-Garona"
local sessionId = "Session-Garona"
local membersById = {
    [missingId] = {
        GetFullIdentifier = function() return missingId end,
        GetMostRecentWhisperTimestamp = function() return nil end,
        MarkWhisperSent = function() end,
        DecrementPoints = function() return true end,
        DecrementAttendance = function() return true end,
    },
    [failedId] = {
        GetFullIdentifier = function() return failedId end,
    },
    [recentId] = {
        GetFullIdentifier = function() return recentId end,
    },
    [sessionId] = {
        GetFullIdentifier = function() return sessionId end,
    },
}
function p1.GetRaidCheckConfig()
    return {
        enableWhispersRaid = false,
        enableWhispersRaidPrepared = false,
        pointsAwardPerRaidCheck = 0,
        slots = {},
    }
end
function p1.IsRewardPotMode()
    return false
end
function p1.GetMemberByID(self, id)
    return membersById[id]
end
function p1.getMemberByID(self, id)
    return membersById[id]
end

printed = {}
systemMessages = {}
debugInfos = {}
function IsInRaid()
    return false
end
function IsInGroup()
    return false
end
function GetNumGroupMembers()
    return 0
end
if type(UnitExists) ~= "function" then
    function UnitExists()
        return false
    end
end
if type(UnitGUID) ~= "function" then
    function UnitGUID()
        return nil
    end
end
if type(UnitIsUnit) ~= "function" then
    function UnitIsUnit()
        return false
    end
end
local summaryRun = {
    profileId = p1:GetProfileId(),
    consequencesApplied = false,
    classified = true,
    classifiedResults = {
        [missingId] = {
            class = CheckRun.CLASS.UNPREPARED,
            missing = { "Flask" },
        },
        [failedId] = {
            class = CheckRun.CLASS.INSPECTION_FAILED,
        },
        [recentId] = {
            class = CheckRun.CLASS.PREPARED,
            verified = CheckRun.VERIFIED.RECENT,
        },
        [sessionId] = {
            class = CheckRun.CLASS.PREPARED,
            verified = CheckRun.VERIFIED.SESSION,
        },
    },
    targetIds = { missingId, failedId, recentId, sessionId },
    players = {
        [missingId] = { guid = "Player-missing" },
        [failedId] = { guid = "Player-failed" },
        [recentId] = { guid = "Player-recent" },
        [sessionId] = { guid = "Player-session" },
    },
    mode = "pre",
    cfg = p1:GetRaidCheckConfig(),
}
SF.RaidCheck:_ApplyCheckConsequences(summaryRun)
assertTrue(summaryRun.consequencesApplied, "admin summary run applies consequences")

local function chatHas(needle)
    for i = 1, #systemMessages do
        if systemMessages[i]:find(needle, 1, true) then
            return true
        end
    end
    for i = 1, #printed do
        if printed[i][2]:find(needle, 1, true) then
            return true
        end
    end
    return false
end
local function debugHas(needle)
    for i = 1, #debugInfos do
        if debugInfos[i].message:find(needle, 1, true) then
            return true
        end
    end
    return false
end

assertTrue(chatHas("Players missing requirements"), "missing-requirements summary stays in chat")
assertTrue(chatHas("Missing"), "missing player line stays in chat")
assertFalse(chatHas("Inspection Failed (not awarded"), "per-player inspection-failed detail summary is not chat")
assertFalse(chatHas("Recently Verified"), "recently-verified summary is not chat")
assertTrue(
    chatHas("Complete: 2 Prepared · 1 Unprepared · 1 Inspection Failed"),
    "initiating-admin completion summary is local chat (#449)"
)
assertTrue(debugHas("Inspection Failed"), "inspection-failed detail summary is debug-only")
assertTrue(debugHas("Recently Verified (range-only, last-good within 120s)"), "legacy range-only summary is debug-only")
assertTrue(debugHas("Recently Verified (same-session, last-good within 20m)"), "same-session summary is debug-only")
assertTrue(debugHas("Complete."), "raid-check Complete debug line remains")

-- Waiting-on-announce message is debug-only and does not reach chat.
printed = {}
systemMessages = {}
debugInfos = {}
function Sync:IsSessionActive()
	return true
end
function Sync:GetSessionId()
	return "SES-WAIT"
end
function Sync:GetSessionProfileId()
	return p1:GetProfileId()
end
function Sync:HasAnnouncedCurrentSession()
	return false
end
local state = SF.RaidCheck:_GetInspectState()
state.adhocRun = {
	mode = "raid",
	classified = false,
	consequencesApplied = false,
	startedSessionForCheck = true,
	expectedSessionId = "SES-WAIT",
	profileId = p1:GetProfileId(),
	targetIds = {},
	players = {},
	cfg = p1:GetRaidCheckConfig(),
}
SF.RaidCheck:_SettleAdhocRun("test_hold")
assertTrue(state.adhocRun ~= nil, "held run remains until session announce")
assertTrue(state.adhocRun.classified, "held run is classified while waiting")
assertFalse(state.adhocRun.consequencesApplied, "held run has not applied consequences")
assertFalse(chatHas("Waiting for session announcement"), "session-announce wait is not chat")
assertTrue(debugHas("Waiting for session announcement"), "session-announce wait is debug-only")
state.adhocRun = nil
function Sync:IsSessionActive()
	return false
end

-- ---------------------------------------------------------------------------
-- Reset Current Profile: grey for non-admin / impersonation, stale confirm denied
-- ---------------------------------------------------------------------------
local registeredPages = {}
local capturedDef
function SF.SettingsUI:RegisterPage(page)
    registeredPages[page.id] = page
end
SF.SettingsUI.DefinitionRenderer = SF.SettingsUI.DefinitionRenderer or {}
function SF.SettingsUI.DefinitionRenderer:Build(_panel, pageDef)
    capturedDef = pageDef
end
function SF.SettingsUI.DefinitionRenderer:Refresh()
end
local resetConfirm
function SF.SettingsUI.Dialogs:Confirm(_message, _acceptText, onAccept)
    resetConfirm = onAccept
end
function SF.SettingsStore:GetActiveLootHelperProfileObject()
    return SF.lootHelperDB and SF.lootHelperDB.activeProfile
end

local lootHelperPages = assert(loadfile("SpectrumFederation/modules/UI/Settings/Pages/LootHelper.lua"))
lootHelperPages("SpectrumFederation", SF)
assertTrue(registeredPages.lootHelperProfile ~= nil, "Loot Helper Profile page registered")
registeredPages.lootHelperProfile:Build({})
assertTrue(capturedDef ~= nil, "profile page definition captured")

local resetItem
for _, sec in ipairs(capturedDef.sections or {}) do
    for _, item in ipairs(sec.items or {}) do
        if item.label == "Reset Current Profile" then
            resetItem = item
            break
        end
    end
end
assertTrue(resetItem ~= nil, "Reset Current Profile item exists")
assertTrue(resetItem.adminOnly == true, "Reset Current Profile is adminOnly")

local resetCalled = false
local resetMessages = {}
local resetCtx = {
    section = {
        ClearMessage = function() end,
        SetMessage = function(_, text, _kind)
            table.insert(resetMessages, tostring(text))
        end,
    },
    store = {
        ResetCurrentLootHelperProfile = function()
            resetCalled = true
            return true
        end,
    },
    pageBuilder = {
        Refresh = function() end,
    },
}

Imp:Disable("reset-profile-setup")
resetConfirm = nil
resetItem.onClick(resetCtx)
assertTrue(type(resetConfirm) == "function", "admin can open Reset Current Profile confirm")

assertTrue(Imp:Enable(), "enable after opening Reset confirm")
resetCalled = false
resetConfirm()
assertFalse(resetCalled, "stale Reset confirm cannot reset while impersonating")
local resetDenied = false
for i = 1, #resetMessages do
    if resetMessages[i]:find("previewing as a non%-admin") then
        resetDenied = true
    end
end
assertTrue(resetDenied, "stale Reset confirm reports impersonation deny")

resetConfirm = nil
resetCalled = false
resetItem.onClick(resetCtx)
assertTrue(resetConfirm == nil, "impersonating admin cannot open Reset Current Profile confirm")
assertFalse(resetCalled, "Reset Current Profile onClick does not reset while impersonating")

Imp:Disable("reset-profile-cleanup")
resetConfirm = nil
resetCalled = false
resetItem.onClick(resetCtx)
assertTrue(type(resetConfirm) == "function", "Reset confirm opens again after impersonation ends")
resetConfirm()
assertTrue(resetCalled, "admin Reset Current Profile confirm can call store reset")

-- ---------------------------------------------------------------------------
-- Character must be explicitly selected before Specialization
-- ---------------------------------------------------------------------------
Imp:Disable("character-select-setup")
resetDB()
local gearProfile = makeProfile("Gear Select")
assertTrue(gearProfile:AddMember(SF.Member.new("Alice-Garona", "member", "WARRIOR")), "Alice is on the gear profile")
assertTrue(gearProfile:AddMember(SF.Member.new("Bob-Garona", "member", "MAGE")), "Bob is on the gear profile")
setActive(gearProfile)
local gearPanel = {}
local gearDef
function SF.SettingsUI.DefinitionRenderer:Build(_panel, pageDef)
    gearDef = pageDef
end
assertTrue(registeredPages.lootHelperCharacter ~= nil, "Character page registered")
registeredPages.lootHelperCharacter:Build(gearPanel)
assertTrue(gearDef ~= nil, "character page definition captured")
local characterItem, specItem, boardItem, manualItem, attendanceDisplay, attendanceButtons, lootPointButtons
for _, sec in ipairs(gearDef.sections or {}) do
    for _, item in ipairs(sec.items or {}) do
        if item.label == "Character" then
            characterItem = item
        elseif item.label == "Specialization" then
            specItem = item
        elseif item.type == "equipmentBoard" then
            boardItem = item
        elseif item.label == "Manually add loot" then
            manualItem = item
        elseif item.label == "Attendance points" then
            attendanceDisplay = item
        elseif item.type == "buttonRow" and item[1] and item[1].text == "Add 1 Attendance point" then
            attendanceButtons = item
        elseif item.type == "buttonRow" and type(item[1]) == "table" and type(item[1].text) == "function" and tostring(item[1].text()):find("Add 0.5", 1, true) then
            lootPointButtons = item
        end
    end
end
assertTrue(characterItem ~= nil, "Character dropdown exists")
assertEq(characterItem.defaultText, "Select character", "Character dropdown keeps its empty-selection label")
assertEq(characterItem.get(), nil, "opening Character & Gear Override does not auto-select a character")
assertEq(gearPanel.__sfGearMember, nil, "no implicit __sfGearMember is stored on open")
assertTrue(specItem ~= nil, "Specialization dropdown exists")
assertFalse(specItem.enabled(), "Specialization is disabled until a character is selected")
assertTrue(boardItem ~= nil, "equipment board exists")
assertFalse(boardItem.enabled(), "equipment board is disabled until a character is selected")
if manualItem and type(manualItem.enabled) == "function" then
    assertFalse(manualItem.enabled(), "manual loot add is disabled until a character is selected")
end
assertTrue(attendanceDisplay ~= nil, "Attendance points display exists")
assertEq(attendanceDisplay.get(), "—", "Attendance points stay blank until a character is selected")
assertTrue(attendanceButtons ~= nil, "Attendance point buttons exist")
assertFalse(attendanceButtons.enabled(), "Attendance point buttons are disabled until a character is selected")
assertTrue(lootPointButtons ~= nil, "loot-point buttons exist")
assertFalse(lootPointButtons.enabled(), "loot-point buttons are disabled until a character is selected")
local characterOptions = characterItem.options()
assertTrue(characterOptions[1] ~= nil, "Character dropdown has members to select")
characterItem.set(characterOptions[1].value)
assertEq(characterItem.get(), characterOptions[1].value, "selecting a character keeps that selection")
assertTrue(specItem.enabled(), "Specialization enables after a character is selected")
assertTrue(boardItem.enabled(), "equipment board enables after a character is selected")
if manualItem and type(manualItem.enabled) == "function" then
    assertTrue(manualItem.enabled(), "manual loot add enables after a character is selected")
end
assertTrue(attendanceButtons.enabled(), "Attendance point buttons enable after a character is selected")
assertTrue(lootPointButtons.enabled(), "loot-point buttons enable after a character is selected")
assertTrue(attendanceDisplay.get() ~= "—", "Attendance points show a balance after a character is selected")
characterItem.set(characterOptions[2].value)
assertEq(characterItem.get(), characterOptions[2].value, "a later character selection is preserved")

-- ---------------------------------------------------------------------------
-- Settings page contract (source-level, production definition)
-- ---------------------------------------------------------------------------
local pageFile = io.open("SpectrumFederation/modules/UI/Settings/Pages/LootHelper.lua", "r")
local pageText = pageFile:read("*a")
pageFile:close()
local adminBlock = pageText:match("admin = {(.-)%s*},%s*%s*}%s*%s*local sections")
if not adminBlock then
    adminBlock = pageText:match('id = "admin".-items = {(.-)%s*}%s*,%s*}%s*,%s*}')
end
assertTrue(pageText:find('label = "Preview as Non%-Admin"', 1, false) ~= nil, "Preview as Non-Admin control exists")
local previewPos = pageText:find('label = "Preview as Non%-Admin"')
local adminsListPos = pageText:find('label = "Admins"')
assertTrue(previewPos ~= nil and adminsListPos ~= nil and previewPos < adminsListPos, "Preview as Non-Admin is the first Admin control")
local previewChunk = pageText:sub(previewPos, adminsListPos - 1)
assertTrue(not previewChunk:find("adminOnly"), "Preview as Non-Admin is not adminOnly")
assertTrue(previewChunk:find("CanShowImpersonationToggle") ~= nil, "toggle visibility uses CanShowImpersonationToggle")
assertTrue(not previewChunk:find("path%s*="), "toggle has no schema path")

local resetPos = pageText:find('label = "Reset Current Profile"', 1, true)
assertTrue(resetPos ~= nil, "Reset Current Profile control exists")
local resetChunk = pageText:sub(math.max(1, resetPos - 120), math.min(#pageText, resetPos + 900))
assertTrue(resetChunk:find("adminOnly%s*=%s*true") ~= nil, "Reset Current Profile is adminOnly")
assertTrue(resetChunk:find("if not IsAdmin()") ~= nil, "Reset Current Profile re-checks IsAdmin before confirm")
assertTrue(resetChunk:find("previewing as a non%-admin") ~= nil, "stale Reset confirm denies impersonation")

local toc = io.open("SpectrumFederation/SpectrumFederation.toc", "r"):read("*a")
assertTrue(toc:find("modules/LootHelper/Impersonation.lua", 1, true) ~= nil, "Impersonation.lua is in parent TOC")

function testCharacterPageRenderedRefreshAndTransientState()
    GameTooltip = GameTooltip or {
        Hide = function() end,
        SetOwner = function() end,
        SetText = function() end,
        AddLine = function() end,
        Show = function() end,
        SetHyperlink = function() return true end,
    }
    function CopyTable(src)
        if type(src) ~= "table" then
            return src
        end
        local copy = {}
        for k, v in pairs(src) do
            if type(v) == "table" then
                copy[k] = CopyTable(v)
            else
                copy[k] = v
            end
        end
        return copy
    end
    function Mixin(obj, mixin)
        for k, v in pairs(mixin or {}) do
            obj[k] = v
        end
        return obj
    end
    local timerQueue = {}
    C_Timer = {
        After = function(_, fn)
            if type(fn) == "function" then
                timerQueue[#timerQueue + 1] = fn
            end
        end,
    }
    local function flushTimers()
        local guard = 0
        while #timerQueue > 0 and guard < 20 do
            guard = guard + 1
            local queued = timerQueue
            timerQueue = {}
            for i = 1, #queued do
                queued[i]()
            end
        end
    end

    local function makeRegion(kind, parent, template)
        local region = {
            kind = kind or "Frame",
            parent = parent,
            shown = true,
            height = 20,
            width = 400,
            alpha = 1,
            points = {},
            scripts = {},
            hooks = {},
            children = {},
            text = "",
            enabled = true,
        }
        if parent and parent.children then
            parent.children[#parent.children + 1] = region
        end
        if template == "UIPanelScrollFrameTemplate" then
            region.ScrollBar = makeRegion("Slider", region)
        end
        function region:SetScript(ev, fn) self.scripts[ev] = fn end
        function region:HookScript(ev, fn)
            self.hooks[ev] = self.hooks[ev] or {}
            self.hooks[ev][#self.hooks[ev] + 1] = fn
        end
        function region:GetParent() return self.parent end
        function region:SetParent(p) self.parent = p end
        function region:SetPoint() end
        function region:ClearAllPoints() end
        function region:SetAllPoints() end
        function region:SetSize(w, h)
            self.width = tonumber(w) or self.width
            self.height = tonumber(h) or self.height
        end
        function region:SetHeight(h) self.height = tonumber(h) or 0 end
        function region:GetHeight() return self.height end
        function region:SetWidth(w) self.width = tonumber(w) or 0 end
        function region:GetWidth() return self.width end
        function region:Show() self.shown = true end
        function region:Hide() self.shown = false end
        function region:IsShown() return self.shown end
        function region:SetShown(shown)
            if shown then self:Show() else self:Hide() end
        end
        function region:SetAlpha(a) self.alpha = a end
        function region:GetAlpha() return self.alpha end
        function region:EnableMouse() end
        function region:SetMovable() end
        function region:SetClampedToScreen() end
        function region:RegisterForDrag() end
        function region:SetFrameStrata() end
        function region:SetHitRectInsets() end
        function region:SetClipsChildren() end
        function region:SetEnabled(enabled) self.enabled = enabled and true or false end
        function region:IsEnabled() return self.enabled end
        function region:Enable() self.enabled = true end
        function region:Disable() self.enabled = false end
        function region:SetText(text) self.text = tostring(text or "") end
        function region:GetText() return self.text end
        function region:SetTextColor() end
        function region:SetJustifyH() end
        function region:SetJustifyV() end
        function region:SetWordWrap() end
        function region:SetFontObject() end
        function region:SetVertexColor() end
        function region:SetBlendMode() end
        function region:SetTexture() end
        function region:SetColorTexture() end
        function region:SetAtlas() end
        function region:SetNormalAtlas() end
        function region:GetStringWidth() return #self.text * 7 end
        function region:GetStringHeight() return 14 end
        function region:SetAutoFocus() end
        function region:SetMaxLetters() end
        function region:SetCursorPosition() end
        function region:ClearFocus() end
        function region:HighlightText() end
        function region:SetScrollChild(child) self.scrollChild = child end
        function region:SetDefaultText(text) self.defaultText = text end
        function region:SetupMenu(gen) self._menuGen = gen end
        function region:GenerateMenu()
            local desc = {
                radios = {},
                CreateRadio = function(selfDesc, label, isSelected, setSelected, value)
                    selfDesc.radios[#selfDesc.radios + 1] = {
                        label = label,
                        isSelected = isSelected,
                        setSelected = setSelected,
                        value = value,
                    }
                end,
            }
            if self._menuGen then
                self._menuGen(self, desc)
            end
            self._menu = desc
        end
        function region:CreateTexture()
            return makeRegion("Texture", self)
        end
        function region:CreateFontString()
            return makeRegion("FontString", self)
        end
        function region:SetScriptClick()
            local fn = self.scripts and self.scripts.OnClick
            if fn then
                fn(self)
            end
        end
        return region
    end
    CreateFrame = function(kind, _name, parent, template)
        return makeRegion(kind, parent, template)
    end

    loadModule("SpectrumFederation/modules/UI/Settings/Style.lua")
    loadModule("SpectrumFederation/modules/UI/Settings/Widgets/Section.lua")
    loadModule("SpectrumFederation/modules/UI/Settings/PageBuilder.lua")
    loadModule("SpectrumFederation/modules/UI/Settings/Control/Controls.lua")
    loadModule("SpectrumFederation/modules/UI/Settings/DefinitionRenderer.lua")

    Imp:Disable("character-render-setup")
    resetDB()
    local renderProfile = makeProfile("Gear Render")
    assertTrue(renderProfile:AddMember(SF.Member.new("Alice-Garona", "member", "WARRIOR")), "Alice is on the rendered gear profile")
    assertTrue(renderProfile:AddMember(SF.Member.new("Bob-Garona", "member", "MAGE")), "Bob is on the rendered gear profile")
    setActive(renderProfile)

    function SF.SettingsUI.Dialogs:Confirm(_message, _acceptText, onAccept)
        if type(onAccept) == "function" then
            onAccept()
        end
    end

    local panel = makeRegion("Frame")
    panel:SetSize(700, 900)
    assertTrue(registeredPages.lootHelperCharacter ~= nil, "Character page registered for render test")
    registeredPages.lootHelperCharacter:Build(panel)
    flushTimers()
    assertTrue(panel.__sfPageBuilder ~= nil, "Character page used the production renderer")

    local characterSection
    for _, sec in ipairs(panel.__sfPageBuilder.sections or {}) do
        if sec.title == "Character & Gear Override" then
            characterSection = sec
        end
    end
    assertTrue(characterSection ~= nil, "Character & Gear Override section was built")

    local function rowByLabel(label)
        for _, row in ipairs(characterSection._rows or {}) do
            if row.Label and row.Label.GetText and row.Label:GetText() == label then
                return row
            end
        end
        return nil
    end
    local function findKind(root, kind)
        if root.kind == kind then
            return root
        end
        for _, child in ipairs(root.children or {}) do
            local found = findKind(child, kind)
            if found then
                return found
            end
        end
        return nil
    end
    local function findButtonByText(root, text)
        if (root.kind == "Button" or root.kind == "button") and root.text == text then
            return root
        end
        for _, child in ipairs(root.children or {}) do
            local found = findButtonByText(child, text)
            if found then
                return found
            end
        end
        return nil
    end

    local characterRow = rowByLabel("Character")
    local specRow = rowByLabel("Specialization")
    local manualRow = rowByLabel("Manually add loot")
    local reverseRow = rowByLabel("Manual loot to reverse")
    local reverseButtonRow = rowByLabel("Reverse manual loot")
    local boardRow
    for _, row in ipairs(characterSection._rows or {}) do
        local hasSlot
        local function hunt(node)
            if node.slotKey then
                hasSlot = true
            end
            for _, child in ipairs(node.children or {}) do
                hunt(child)
            end
        end
        hunt(row)
        if hasSlot then
            boardRow = row
            break
        end
    end
    assertTrue(characterRow ~= nil, "rendered Character dropdown row exists")
    assertTrue(specRow ~= nil, "rendered Specialization dropdown row exists")
    assertTrue(boardRow ~= nil, "rendered equipment board row exists")
    assertTrue(manualRow ~= nil, "rendered Manually add loot row exists")
    assertTrue(reverseRow ~= nil, "rendered Manual loot to reverse row exists")
    assertTrue(reverseButtonRow ~= nil, "rendered Reverse manual loot row exists")

    local characterDropdown = characterRow.__sfDropdown
    local specDropdown = specRow.__sfDropdown
    local reverseDropdown = reverseRow.__sfDropdown
    local manualEdit = findKind(manualRow, "EditBox")
    local reverseButton = findButtonByText(reverseButtonRow, "Reverse")
    assertTrue(characterDropdown ~= nil, "Character dropdown widget exists")
    assertTrue(specDropdown ~= nil, "Specialization dropdown widget exists")
    assertEq(panel.__sfGearMember, nil, "opening the rendered page still does not auto-select a character")
    assertFalse(specDropdown:IsEnabled(), "rendered Specialization dropdown starts disabled")
    assertEq(boardRow.alpha, 0.45, "rendered equipment board starts disabled")
    assertTrue(manualEdit ~= nil, "manual loot edit box exists")
    assertFalse(manualEdit:IsEnabled(), "rendered manual loot edit starts disabled")
    assertTrue(reverseDropdown ~= nil, "reverse dropdown widget exists")
    assertFalse(reverseDropdown:IsEnabled(), "rendered reverse dropdown starts disabled")
    assertTrue(reverseButton ~= nil, "Reverse button widget exists")
    assertFalse(reverseButton:IsEnabled(), "rendered Reverse button starts disabled")

    characterDropdown:GenerateMenu()
    local aliceValue
    for i = 1, #(characterDropdown._menu and characterDropdown._menu.radios or {}) do
        local radio = characterDropdown._menu.radios[i]
        if radio.value == "Alice-Garona" then
            aliceValue = radio.value
            radio.setSelected(radio.value)
            break
        end
    end
    assertEq(aliceValue, "Alice-Garona", "Character menu can select Alice")
    assertEq(panel.__sfGearMember, "Alice-Garona", "selecting Alice through the dropdown callback stores the character")
    assertTrue(specDropdown:IsEnabled(), "rendered Specialization dropdown enables after Character selection without rebuilding")
    assertEq(boardRow.alpha, 1, "rendered equipment board enables after Character selection without rebuilding")
    assertTrue(manualEdit:IsEnabled(), "rendered manual loot edit enables after Character selection without rebuilding")
    assertTrue(reverseDropdown:IsEnabled(), "rendered reverse dropdown enables after Character selection without rebuilding")
    assertTrue(reverseButton:IsEnabled(), "rendered Reverse button enables after Character selection without rebuilding")

    local function assertRenderedGearMenuLabels(aliceManualIdOut)
        specDropdown:GenerateMenu()
        local specRadios = specDropdown._menu and specDropdown._menu.radios or {}
        local sawArmsLabel = false
        local numericOnlySpec = false
        for i = 1, #specRadios do
            local radio = specRadios[i]
            local displayed = tostring(radio.label or "")
            if radio.value == 71 or tostring(radio.value) == "71" then
                if displayed:find("Arms", 1, true) then
                    sawArmsLabel = true
                end
                if displayed == "71" then
                    numericOnlySpec = true
                end
            end
        end
        assertTrue(#specRadios >= 1, "Specialization menu renders options after Character selection")
        assertTrue(sawArmsLabel, "Specialization menu displays a readable Arms name, not only the spec ID")
        assertFalse(numericOnlySpec, "Specialization menu does not fall back to the numeric spec ID as the label")

        panel.__sfGearSlot = "Head"
        panel.__sfGearAward = "MANUAL:stale"
        assertTrue(renderProfile:AddManualAward("Alice-Garona", "|cffffffff|Hitem:19001::::::::80:::::::::|h[Helm]|h|r"), "Alice receives a manual award")
        if panel.__sfPageBuilder.Refresh then
            panel.__sfPageBuilder:Refresh()
        end
        reverseDropdown:GenerateMenu()
        local aliceManualId
        local reverseLabel
        for i = 1, #(reverseDropdown._menu and reverseDropdown._menu.radios or {}) do
            local radio = reverseDropdown._menu.radios[i]
            if radio.value then
                aliceManualId = radio.value
                reverseLabel = tostring(radio.label or "")
                radio.setSelected(radio.value)
                break
            end
        end
        assertTrue(aliceManualId ~= nil, "Alice's manual award is selectable in Reverse")
        assertTrue(reverseLabel:find("Helm", 1, true) or reverseLabel:find("item:19001", 1, true), "Reverse menu displays the readable item description")
        assertTrue(reverseLabel ~= tostring(aliceManualId), "Reverse menu does not display only the internal award id")
        assertEq(panel.__sfGearReverseManual, aliceManualId, "reverse dropdown stores Alice's award")
        aliceManualIdOut.id = aliceManualId

        local compatibleRow = rowByLabel("Compatible loot")
        assertTrue(compatibleRow ~= nil, "rendered Compatible loot dropdown row exists")
        local compatibleDropdown = compatibleRow.__sfDropdown
        assertTrue(compatibleDropdown ~= nil, "Compatible loot dropdown widget exists")
        compatibleDropdown:GenerateMenu()
        local compatibleRadios = compatibleDropdown._menu and compatibleDropdown._menu.radios or {}
        local sawReadableLoot = false
        local sawInternalKey = false
        for i = 1, #compatibleRadios do
            local radio = compatibleRadios[i]
            local displayed = tostring(radio.label or "")
            local value = tostring(radio.value or "")
            if value:find("MANUAL:", 1, true) then
                if displayed == value then
                    sawInternalKey = true
                end
                if displayed:find("Helm", 1, true) or displayed:find("item:19001", 1, true) then
                    sawReadableLoot = true
                end
            end
        end
        assertTrue(#compatibleRadios >= 1, "Compatible loot menu renders Alice's helm")
        assertTrue(sawReadableLoot, "Compatible loot menu displays the readable item/award description")
        assertFalse(sawInternalKey, "Compatible loot menu does not display the internal KIND:id key as the label")
    end
    local aliceManualHolder = {}
    assertRenderedGearMenuLabels(aliceManualHolder)
    local aliceManualId = aliceManualHolder.id

    local reverseBefore = 0
    for _, log in ipairs(renderProfile:GetLootLogs() or {}) do
        if log.GetEventType and log:GetEventType() == SF.LootLogEventTypes.MANUAL_AWARD_REVERSE then
            reverseBefore = reverseBefore + 1
        end
    end

    characterDropdown:GenerateMenu()
    local bobSelected = false
    for i = 1, #(characterDropdown._menu and characterDropdown._menu.radios or {}) do
        local radio = characterDropdown._menu.radios[i]
        if radio.value == "Bob-Garona" then
            radio.setSelected(radio.value)
            bobSelected = true
            break
        end
    end
    assertTrue(bobSelected, "Character menu can select Bob")
    assertEq(panel.__sfGearMember, "Bob-Garona", "switching Character stores Bob")
    assertEq(panel.__sfGearReverseManual, nil, "Character change clears the previous reverse selection")
    assertEq(panel.__sfGearAward, nil, "Character change clears the previous compatible-loot selection")
    assertEq(panel.__sfGearSlot, nil, "Character change clears the previous slot highlight")

    reverseButton:SetScriptClick()
    local reverseAfter = 0
    for _, log in ipairs(renderProfile:GetLootLogs() or {}) do
        if log.GetEventType and log:GetEventType() == SF.LootLogEventTypes.MANUAL_AWARD_REVERSE then
            reverseAfter = reverseAfter + 1
        end
    end
    assertEq(reverseAfter, reverseBefore, "Reverse while Bob is selected does not reverse Alice's award")
end
testCharacterPageRenderedRefreshAndTransientState()

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
