-- Production-Lua tests for RC Loot Council Integration.
-- Run from the repository root: lua5.1 tests/lua/rc_loot_council_integration_tests.lua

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

local function assertFalse(cond, message)
    assertTrue(not cond, message)
end

local function assertEq(actual, expected, message)
    if actual == expected then
        pass(message)
    else
        fail(string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
    end
end

local PLAYER = "Tester-Garona"
local WINNER = "Winner-Garona"
local AWARDER = "RCMaster-Garona"
local ITEM_LINK = "|cffa335ee|Hitem:12345::::::::80:259:::::::::|h[Test Item]|h|r"
local HISTORY_ID = "1700000000-7"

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
        return PLAYER:match("^([^%-]+)")
    end
    return "Unknown"
end

function UnitFullName(unit)
    if unit == "player" then
        return PLAYER:match("^([^%-]+)"), "Garona"
    end
    return "Unknown", "Garona"
end

function UnitClass()
    return "Warrior", "WARRIOR"
end

function GetServerTime()
    return 1700000999
end

function GetTime()
    return 0
end

CreateFrame = CreateFrame or function()
    local f = { scripts = {} }
    function f:SetScript(ev, fn) self.scripts[ev] = fn end
    function f:RegisterEvent() end
    function f:Show() end
    function f:Hide() end
    return f
end

hooksecurefunc = hooksecurefunc or function(tbl, name, hook)
    local original = tbl[name]
    tbl[name] = function(...)
        if original then
            original(...)
        end
        hook(...)
    end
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
loadModule("SpectrumFederation/modules/LootHelperSync/00_Namespace.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/01_Constants.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/02_State.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/05_Scheduling.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/07_Validation.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/10_Handshake.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/12_LiveUpdates.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/16_ProfileIntegration.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/14_HandlersControl.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/15_HandlersBulk.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/18_PublicAPI.lua")

function SF:GetPlayerFullIdentifier()
    return PLAYER
end

function SF:GetPlayerClass()
    return "WARRIOR"
end

function SF:PrintWarning(message)
    printed[#printed + 1] = { "warn", tostring(message) }
end

function SF:PrintInfo(message)
    printed[#printed + 1] = { "info", tostring(message) }
end

function SF:PrintError(message)
    printed[#printed + 1] = { "error", tostring(message) }
end

function SF:SetActiveProfileById(profileId)
    local profile = SF.lootHelperDB.profiles[profileId]
    SF.lootHelperDB.activeProfileId = profileId
    SF.lootHelperDB.activeProfile = profile
    return profile
end

local Sync = SF.LootHelperSync

function Sync:IsSessionActive()
    return self.state and self.state.active == true
end

-- Award-qualification checks evaluate the automatic outcome on a profile.
-- An active session otherwise reserves that write for the coordinator, so
-- these comparisons temporarily take the writer role and then restore it.
function releaseAutomaticBisRepairs()
    local state = Sync and Sync.state
    if type(state) ~= "table" then
        return
    end
    state.requests = {}
    if type(state.repairQueue) == "table" then
        state.repairQueue.order = {}
    end
    if type(state._adminConvergence) == "table" then
        state._adminConvergence.finished = true
    end
end

function runAsAutomaticBisWriter(fn)
    local state = Sync.state
    local previous = state and state.isCoordinator
    if state then
        state.isCoordinator = true
    end
    local ok, err = fn()
    if state then
        state.isCoordinator = previous
    end
    return ok, err
end

function Sync:GetSessionProfileId()
    return self:IsSessionActive() and self.state.profileId or nil
end

function Sync:FindLocalProfileById(profileId)
    return SF.lootHelperDB and SF.lootHelperDB.profiles and SF.lootHelperDB.profiles[profileId]
end

function Sync:_SelfId()
    return PLAYER
end

function Sync:LogSessionPointsSummary() end
function Sync:EnsureRepairConvergence() end
function Sync:_KickRepairConvergence() end
function Sync:RequestProfileSnapshot() end
function Sync:_Now()
    return 1
end

function Sync:_GetAddonVersion()
    return "test"
end
function Sync:GetIntegrityWindowSize()
    return 25
end
function Sync:IsBulkTransferAllowed()
    return true
end
function Sync:IsSenderAuthorized()
    return true
end
function Sync:IsRequesterInGroup()
    return true
end
function Sync:RebuildProfile()
end
function Sync:CompleteRequest()
end
function Sync:_MInc()
end
function Sync:_MObserve()
end
function Sync:MetricsEnabled()
    return false
end
function Sync:BroadcastNewLog()
    return true
end
function Sync:_EnforceGroupedSessionActive()
    return "RAID"
end
function Sync:UpdatePeersFromRoster()
    self.state.peers = self.state.peers or {}
end
function Sync:TouchPeer()
end
function Sync:_GetSessionSafeModePayload()
    return { enabled = false, rev = 0 }
end
function Sync:EnsureHeartbeatSender()
    return false
end
function Sync:_MarkRosterAnnounced()
end
function Sync:StartHeartbeatSender()
    return false
end
function Sync:StopHeartbeatSender()
end

local ns = {}
local integrationChunk = assert(loadfile("SpectrumFederation_RCLootCouncilIntegration/Integration.lua"))
integrationChunk("SpectrumFederation_RCLootCouncilIntegration", ns)
local Integration = ns.RCLootCouncilIntegration
_G.SpectrumFederation = SF

local function resetEnv()
    printed = {}
    PLAYER = "Tester-Garona"
    SF.lootHelperDB = {
        enabled = true,
        profiles = {},
        activeProfileId = nil,
        activeProfile = nil,
        window = {},
        syncSession = {},
    }
    SpectrumFederationDB.lootHelper = SF.lootHelperDB
    Sync.state = {
        active = false,
        sessionId = "SES1",
        profileId = nil,
        coordinator = PLAYER,
        isCoordinator = true,
        rcConfigSeq = 0,
        coordEpoch = 1,
        requests = {},
        helpers = {},
        repairQueue = { order = {}, items = {} },
        convergence = {},
    }
    Integration.ClearSessionMemory()
end

local function makeProfile(name)
    local profile = SF.LootProfile.new(name)
    assert(profile, "failed to create profile " .. tostring(name))
    SF.lootHelperDB.profiles[profile:GetProfileId()] = profile
    return profile
end

local function addMember(profile, memberId)
    local member = SF.Member.new(memberId, "member", "WARRIOR")
    assert(member, "failed to create member " .. tostring(memberId))
    assert(profile:AddMember(member), "failed to add member " .. tostring(memberId))
    return member
end

local function setActive(profile)
    SF:SetActiveProfileById(profile:GetProfileId())
    Sync.state.profileId = profile:GetProfileId()
end

local function selectProfile(profile)
    SF:SetActiveProfileById(profile:GetProfileId())
end

local function startSessionOn(profile)
    Sync.state.active = true
    Sync.state.sessionId = "SES1"
    Sync.state.profileId = profile and profile.GetProfileId and profile:GetProfileId() or profile
end

function testSnapshotCacheTracksProductionMutations()
    resetEnv()
    local profile = makeProfile("Snapshot Revision")
    setActive(profile)
    startSessionOn(profile)
    local now = 42
    local previousNow = Sync._Now
    local previousCfg = Sync.cfg
    function Sync:_Now() return now end
    Sync.cfg = { requestTimeoutSec = 5 }
    SF.LootHelperComm = { Send = function() return true end }

    local builds = 0
    local build = Sync.BuildProfileSnapshot
    Sync.BuildProfileSnapshot = function(self, profileId)
        builds = builds + 1
        return build(self, profileId)
    end

    local first = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    local reused = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 1, "unchanged production snapshots reuse the cached body")
    assertTrue(first == reused, "cache reuse returns the same immutable body")
    assertEq(first.snapshot.rcLootCouncilIntegration.recordAwards, true, "initial snapshot records the accepted RC setting")
    assertEq(first.snapshot.rcConfigSeq, 0, "initial snapshot records the initial RC sequence")

    assertTrue(profile:SetRCLootCouncilRecordAwards(false), "coordinator changes accepted recordAwards")
    local second = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 2, "recordAwards invalidates the full-profile snapshot cache")
    assertEq(second.snapshot.rcLootCouncilIntegration.recordAwards, false, "rebuilt snapshot contains recordAwards edit")
    assertEq(second.snapshot.rcConfigSeq, 1, "rebuilt snapshot contains the published RC sequence")
    assertEq(first.snapshot.rcLootCouncilIntegration.recordAwards, true, "earlier cached snapshots remain immutable")
    assertEq(first.snapshot.rcConfigSeq, 0, "earlier cached RC sequence is not retroactively changed")

    assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(false), "coordinator changes sibling recordAll setting")
    local third = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 3, "recordAll mutation invalidates the cache")
    assertEq(third.snapshot.rcLootCouncilIntegration.recordAllAwardTypes, false, "recordAll edit reaches the rebuilt snapshot")
    assertTrue(profile:AddRCLootCouncilAllowedResponse("Need"), "coordinator changes sibling response settings")
    local fourth = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 4, "allowed-response mutation invalidates the cache")
    assertEq(fourth.snapshot.rcLootCouncilIntegration.allowedResponses[1], "Need", "response edit reaches the rebuilt snapshot")

    profile:SetProfileName("Snapshot Revision Renamed")
    local fifth = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 5, "same-count profile metadata mutation invalidates the cache")
    assertEq(fifth.snapshot.meta._profileName, "Snapshot Revision Renamed", "rebuilt snapshot contains metadata edit")
    assertEq(fourth.snapshot.meta._profileName, "Snapshot Revision", "prior metadata snapshot remains immutable")

    assertTrue(profile:SetRaidCheckGemSocketsEnabled(false), "coordinator changes an exported Raid Check setting")
    local sixth = Sync:_CachedProfileSnapshot(profile:GetProfileId())
    assertEq(builds, 6, "same-count Raid Check mutation invalidates the cache")
    assertEq(sixth.snapshot.raidCheck.checkGemsInSockets, false, "rebuilt snapshot contains Raid Check edit")
    assertEq(fifth.snapshot.raidCheck.checkGemsInSockets, true, "prior Raid Check snapshot remains immutable")

    Sync.BuildProfileSnapshot = build
    SF.LootHelperComm = nil
    Sync._Now = previousNow
    Sync.cfg = previousCfg
end

testSnapshotCacheTracksProductionMutations()
testSnapshotCacheTracksProductionMutations = nil

local function makeProfileOwnedBy(name, ownerId)
    local previous = PLAYER
    PLAYER = ownerId
    local profile = makeProfile(name)
    PLAYER = previous
    return profile
end

local function historyTable(overrides)
    local history = {
        id = HISTORY_ID,
        lootWon = ITEM_LINK,
        response = "Need",
        owner = "Owner-Garona",
        responseID = 1,
        isAwardReason = false,
    }
    if type(overrides) == "table" then
        for key, value in pairs(overrides) do
            history[key] = value
        end
    end
    return history
end

local function countRCLogs(profile)
    local count = 0
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
            count = count + 1
        end
    end
    return count
end

local function queuedRepairCount()
    local queue = Sync.state and Sync.state.repairQueue
    if type(queue) ~= "table" or type(queue.order) ~= "table" then
        return 0
    end
    return #queue.order
end

-- ---------------------------------------------------------------------------
-- Identity helpers
-- ---------------------------------------------------------------------------
resetEnv()

local expectedKey = table.concat({
    "RCLootCouncil",
    AWARDER,
    HISTORY_ID,
    WINNER,
    "item:12345::::::::80:259:::::::::",
    "Owner-Garona",
}, "|")

assertEq(
    SF.LootLog.MakeRCAwardExternalId(AWARDER, HISTORY_ID, WINNER, ITEM_LINK, "Owner-Garona"),
    expectedKey,
    "canonical award key includes awarder, history id, winner, item string, and owner"
)
assertEq(
    SF.LootLog.MakeRCAwardExternalId(AWARDER, HISTORY_ID, WINNER, ITEM_LINK, "Owner-Garona"),
    SF.LootLog.MakeRCAwardExternalId(AWARDER, HISTORY_ID, WINNER, ITEM_LINK, "Owner-Garona"),
    "identity helper is deterministic for the same inputs"
)
assertTrue(
    SF.LootLog.MakeRCAwardExternalId(AWARDER, HISTORY_ID, WINNER, ITEM_LINK, "Owner-Garona")
        ~= SF.LootLog.MakeRCAwardExternalId(AWARDER, HISTORY_ID, WINNER, ITEM_LINK, "Other-Garona"),
    "owner participates in identity"
)
assertEq(
    SF.LootLog.ExtractItemString(ITEM_LINK),
    "item:12345::::::::80:259:::::::::",
    "item string is extracted from a colored item link"
)
assertEq(
    SF.LootLog.ExtractItemHyperlink(ITEM_LINK),
    ITEM_LINK,
    "colored item hyperlink is recovered for tooltip hover"
)
assertEq(
    SF.LootLog.ExtractItemHyperlink("Awarded " .. ITEM_LINK),
    ITEM_LINK,
    "item hyperlink can be recovered from surrounding Action text"
)
assertEq(
    SF.LootLog.ExtractItemRef(ITEM_LINK),
    "item:12345::::::::80:259:::::::::",
    "SetItemRef receives the inner item token, not the colored display string"
)
assertEq(
    SF.LootLog.ExtractItemRef("Awarded " .. ITEM_LINK),
    "item:12345::::::::80:259:::::::::",
    "SetItemRef token can be recovered from surrounding Action text"
)
assertEq(SF.LootLog.ParseHistoryTimestamp(HISTORY_ID), 1700000000, "history.id prefix is the award timestamp")
assertEq(SF.LootLog.ParseHistoryTimestamp("nope"), nil, "non-numeric history ids do not invent a timestamp")

local localCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable())
local remoteCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable())
assertTrue(localCanonical ~= nil, "local history path builds a canonical award")
assertEq(localCanonical.awardKey, remoteCanonical.awardKey, "local ML and remote history share the same external identity")
assertEq(localCanonical.timestamp, 1700000000, "canonical timestamp comes from history.id, not GetServerTime")
assertEq(localCanonical.response, "Need", "original RC response casing is preserved")
assertEq(
    SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ response = "Need" })).awardKey,
    SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ response = "Greed" })).awardKey,
    "response label is audit data and is not part of identity"
)
assertEq(
    SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ id = "bad-id" })),
    nil,
    "history.id without a numeric timestamp prefix is rejected"
)

-- ---------------------------------------------------------------------------
-- Profile recording, filters, permissions
-- ---------------------------------------------------------------------------
resetEnv()
local profile = makeProfile("RC Profile")
addMember(profile, WINNER)
setActive(profile)

local cfg = profile:GetRCLootCouncilIntegrationConfig()
assertTrue(cfg.recordAwards, "old/new profiles default to recording RC awards")
assertTrue(cfg.recordAllAwardTypes, "old/new profiles default to recording all award types")
assertEq(#cfg.allowedResponses, 0, "old/new profiles default to an empty allow-list")

local logCountBeforeSettings = #(profile:GetLootLogs() or {})
assertTrue(profile:SetRCLootCouncilRecordAwards(true), "admin can edit record-awards")
assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(true), "admin can edit record-all")
assertEq(#(profile:GetLootLogs() or {}), logCountBeforeSettings, "RC setting changes do not create Loot Log rows")

local ok, err = profile:TryAddRCLootCouncilAward(localCanonical)
assertTrue(ok, "admin writer records an eligible RC award")
assertEq(err, nil, "successful record has no error")
assertEq(countRCLogs(profile), 1, "one RC log is stored")

local stored = nil
for _, log in ipairs(profile:GetLootLogs()) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
        stored = log
    end
end
assertTrue(stored ~= nil, "stored RC log exists")
assertEq(stored:GetID(), expectedKey, "external log id is the canonical award key")
assertEq(stored:GetCounter(), 0, "external logs use sentinel counter 0")
assertEq(stored:GetAuthor(), AWARDER, "Author is the RC awarder, not the Spectrum writer")
assertEq(stored:GetTimestamp(), 1700000000, "stored timestamp is the history.id prefix")
assertEq(stored:GetEventData().member, WINNER, "Member is the loot recipient")
assertEq(stored:GetEventData().itemLink, ITEM_LINK, "Action source is the item link")
assertEq(stored:GetEventData().response, "Need", "original response is persisted")
assertEq(stored._externalId, expectedKey, "wire table keeps _externalId")

local wire = stored:ToTable()
assertEq(wire._id, wire._externalId, "ToTable keeps _id equal to _externalId")
assertEq(wire._counter, 0, "ToTable keeps sentinel counter 0")
local okWire, wireErr = SF.LootLog.ValidateTable(wire)
assertTrue(okWire, "current validator accepts an external RC log")
assertEq(wireErr, nil, "valid external log has no validation error")

local oldClientShape = {}
for key, value in pairs(wire) do
    oldClientShape[key] = value
end
oldClientShape._externalId = nil
local oldOk, oldErr = SF.LootLog.ValidateTable(oldClientShape)
assertFalse(oldOk, "old clients without _externalId reject counter-0 logs")
assertTrue(type(oldErr) == "string" and oldErr:find("external id", 1, true) ~= nil, "RC rows without _externalId are rejected")

local ordinary = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = WINNER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    author = PLAYER,
    counter = 2,
    skipPermission = true,
})
assertTrue(ordinary ~= nil, "ordinary sequential logs still create")
assertEq(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = WINNER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    author = PLAYER,
    externalId = expectedKey,
    skipPermission = true,
}), nil, "ordinary event + externalId is rejected")
assertEq(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = WINNER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    author = PLAYER,
    counter = 0,
    skipPermission = true,
}), nil, "ordinary event + counter 0 is rejected")

local ordinaryWire = ordinary:ToTable()
ordinaryWire._externalId = expectedKey
ordinaryWire._id = expectedKey
ordinaryWire._counter = 0
ordinaryWire._fingerprint = nil
assertFalse(select(1, SF.LootLog.ValidateTable(ordinaryWire)), "ordinary wire table cannot use an external id")

local zeroCounter = ordinary:ToTable()
zeroCounter._counter = 0
zeroCounter._id = PLAYER .. ":0"
zeroCounter._fingerprint = nil
assertFalse(select(1, SF.LootLog.ValidateTable(zeroCounter)), "ordinary wire table cannot use counter 0")

local mismatchId = {}
for key, value in pairs(wire) do
    mismatchId[key] = value
end
mismatchId._id = "RCLootCouncil|other"
mismatchId._fingerprint = nil
assertFalse(select(1, SF.LootLog.ValidateTable(mismatchId)), "RC row with mismatched _id is rejected")

local mismatchKey = {}
for key, value in pairs(wire) do
    mismatchKey[key] = value
end
mismatchKey._data = {}
for key, value in pairs(wire._data) do
    mismatchKey._data[key] = value
end
mismatchKey._data.awardKey = "RCLootCouncil|other"
mismatchKey._fingerprint = nil
assertFalse(select(1, SF.LootLog.ValidateTable(mismatchKey)), "RC row with mismatched data.awardKey is rejected")

local mismatchExternal = {}
for key, value in pairs(wire) do
    mismatchExternal[key] = value
end
mismatchExternal._externalId = "RCLootCouncil|other"
mismatchExternal._fingerprint = nil
assertFalse(select(1, SF.LootLog.ValidateTable(mismatchExternal)), "RC row with mismatched _externalId is rejected")

for _, eventType in ipairs({
    SF.LootLogEventTypes.POINT_CHANGE,
    SF.LootLogEventTypes.ARMOR_CHANGE,
    SF.LootLogEventTypes.ADMIN_ADDED,
    SF.LootLogEventTypes.ROLE_CHANGE,
    SF.LootLogEventTypes.LOOT_MODE_CHANGE,
    SF.LootLogEventTypes.REWARD_POT_CHANGE,
    SF.LootLogEventTypes.ATTENDANCE_CHANGE,
}) do
    local ordinaryExternal = ordinary:ToTable()
    ordinaryExternal._eventType = eventType
    ordinaryExternal._externalId = expectedKey
    ordinaryExternal._id = expectedKey
    ordinaryExternal._counter = 0
    ordinaryExternal._fingerprint = nil
    assertFalse(
        select(1, SF.LootLog.ValidateTable(ordinaryExternal)),
        eventType .. " cannot use a counter-zero external representation"
    )
end

assertFalse(select(1, profile:TryAddRCLootCouncilAward(localCanonical)), "replay of the same award is a duplicate")
assertEq(countRCLogs(profile), 1, "replay does not duplicate the RC log")

profile:SetRCLootCouncilRecordAwards(false)
assertFalse(profile:ShouldRecordRCResponse("Need"), "logging disabled filters every response")
assertEq(select(2, profile:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ id = "1700000100-1" })))), "filtered", "disabled recording rejects a new award")

profile:SetRCLootCouncilRecordAwards(true)
profile:SetRCLootCouncilRecordAllAwardTypes(false)
assertFalse(profile:ShouldRecordRCResponse("Need"), "empty allow-list records nothing when record-all is off")
assertTrue(profile:AddRCLootCouncilAllowedResponse("need"), "allow-list stores the trimmed value")
assertFalse(profile:AddRCLootCouncilAllowedResponse("Need"), "duplicate allow-list entries are rejected case-insensitively")
assertTrue(profile:ShouldRecordRCResponse("Need"), "allow-list matching is case-insensitive")
assertTrue(profile:ShouldRecordRCResponse(" need "), "allow-list matching trims RC labels")
assertFalse(profile:ShouldRecordRCResponse("Greed"), "non-matching allow-list values are filtered")
assertTrue(profile:AddRCLootCouncilAllowedResponse("BiS"), "custom RC labels can be allow-listed")
assertTrue(profile:ShouldRecordRCResponse("bis"), "custom labels match case-insensitively")

local greedCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
    id = "1700000200-2",
    response = "Greed",
}))
assertEq(select(2, profile:TryAddRCLootCouncilAward(greedCanonical)), "filtered", "non-matching allow-list award is not logged")

local needAgain = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
    id = "1700000300-3",
    response = "NEED",
}))
assertTrue(profile:TryAddRCLootCouncilAward(needAgain), "matching allow-list award is recorded")
local storedNeed = nil
for _, log in ipairs(profile:GetLootLogs()) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL and log:GetEventData().rcAwardId == "1700000300-3" then
        storedNeed = log
    end
end
assertEq(storedNeed:GetEventData().response, "NEED", "original RC response casing is stored, not the allow-list casing")

assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(true), "admin can re-enable record-all")
assertTrue(profile:ShouldRecordRCResponse("Want"), "record-all ignores a Need-only allow-list")
assertTrue(profile:ShouldRecordRCResponse("Need"), "record-all still records allow-listed labels")
local wantCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
    id = "1700000310-31",
    response = "Want",
}))
assertTrue(profile:TryAddRCLootCouncilAward(wantCanonical), "record-all records a Want award despite Need-only allow-list")
assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(false), "admin can disable record-all again")
assertFalse(profile:ShouldRecordRCResponse("Want"), "record-all off restores allow-list filtering")

local outsider = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, "Stranger-Garona", historyTable({ id = "1700000400-4" }))
assertEq(select(2, profile:TryAddRCLootCouncilAward(outsider)), "not_member", "non-profile recipients are not logged")

PLAYER = "NotAdmin-Garona"
local adminOnly = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ id = "1700000500-5" }))
assertEq(select(2, profile:TryAddRCLootCouncilAward(adminOnly)), "not_admin", "non-admin Spectrum writers cannot create the log")
PLAYER = "Tester-Garona"

-- Awarder remains a non-Spectrum-admin; the writer is still the profile admin.
assertTrue(profile:IsCurrentUserAdmin(), "Spectrum writer remains a profile admin")
assertFalse(AWARDER == PLAYER, "RC awarder is not the local Spectrum writer")
local awarderIsAdmin = false
for _, adminId in ipairs(profile:getAdminMemberIds()) do
    if adminId == AWARDER then
        awarderIsAdmin = true
    end
end
assertFalse(awarderIsAdmin, "RC awarder does not need to be a Spectrum admin")

-- ---------------------------------------------------------------------------
-- Two-admin race: same award before either receives the other's mutation
-- ---------------------------------------------------------------------------
resetEnv()
local adminA = makeProfile("Race A")
addMember(adminA, WINNER)
setActive(adminA)
local adminB = makeProfile("Race B")
addMember(adminB, WINNER)
-- Keep both profiles on the same id/logs by cloning the same award independently.
SF.lootHelperDB.profiles[adminB:GetProfileId()] = adminB

local raceCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable())
SF.lootHelperDB.activeProfile = adminA
assertTrue(adminA:TryAddRCLootCouncilAward(raceCanonical), "admin A records the award locally")
SF.lootHelperDB.activeProfile = adminB
assertTrue(adminB:TryAddRCLootCouncilAward(raceCanonical), "admin B records the same award locally before sync")

local function findRCLog(profile)
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
            return log
        end
    end
    return nil
end

local raceA = findRCLog(adminA)
local raceB = findRCLog(adminB)
assertTrue(raceA ~= nil and raceB ~= nil, "both admins stored an RC log")
assertEq(raceA:GetID(), raceB:GetID(), "both admins produce the same external id")
assertEq(raceA:GetFingerprint(), raceB:GetFingerprint(), "both admins produce the same fingerprint")

local merged = adminA:MergeLogTables({ raceB:ToTable() })
assertEq(merged, 0, "merging the peer's identical RC log inserts nothing")
assertEq(countRCLogs(adminA), 1, "final synchronized profile has exactly one RC log")

-- ---------------------------------------------------------------------------
-- Snapshot / old-profile compatibility
-- ---------------------------------------------------------------------------
resetEnv()
profile = makeProfile("Snapshot")
addMember(profile, WINNER)
setActive(profile)
assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(false), "admin can turn off record-all")
assertTrue(profile:AddRCLootCouncilAllowedResponse("Major Upgrade"), "allow-list value is exported")
assertTrue(profile:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({ response = "Major Upgrade" }))), "custom label is recorded")

local snapshot = profile:ExportSnapshot()
assertTrue(type(snapshot.rcLootCouncilIntegration) == "table", "snapshot exports rcLootCouncilIntegration")
assertFalse(snapshot.rcLootCouncilIntegration.recordAllAwardTypes, "snapshot carries record-all=false")
assertEq(snapshot.rcLootCouncilIntegration.allowedResponses[1], "Major Upgrade", "snapshot carries the allow-list")

local okSnap, snapErr = SF.LootProfile.ValidateSnapshot(snapshot)
assertTrue(okSnap, "current snapshot with RC integration validates")
assertEq(snapErr, nil, "valid snapshot has no error")

local legacy = {}
for key, value in pairs(snapshot) do
    legacy[key] = value
end
legacy.rcLootCouncilIntegration = nil
legacy.rcLootCouncil = { rollType = "Need" }
assertTrue(select(1, SF.LootProfile.ValidateSnapshot(legacy)), "legacy snapshot.rcLootCouncil remains valid compatibility-only metadata")

assertTrue(profile:SetRCLootCouncilRecordAllAwardTypes(true), "local settings can diverge before snapshot import")
assertTrue(profile:RemoveRCLootCouncilAllowedResponse("Major Upgrade"), "local allow-list can be cleared before snapshot import")
assertTrue(profile:ImportSnapshot(snapshot), "snapshot import reapplies RC integration settings")
local importedCfg = profile:GetRCLootCouncilIntegrationConfig()
assertFalse(importedCfg.recordAllAwardTypes, "imported profile restores record-all")
assertEq(importedCfg.allowedResponses[1], "Major Upgrade", "imported profile restores allow-list")

local oldProfile = makeProfile("Old Defaults")
local oldCfg = oldProfile:GetRCLootCouncilIntegrationConfig()
assertTrue(oldCfg.recordAwards and oldCfg.recordAllAwardTypes and #oldCfg.allowedResponses == 0, "profiles without stored RC config fill defaults")

-- In-session RC setting changes publish coordinator-serialized RC_CONFIG_SET
resetEnv()
local source = makeProfile("RC Snap Source")
addMember(source, WINNER)
setActive(source)
startSessionOn(source)
local captured = {}
SF.LootHelperComm = {
    Send = function(_, channel, msgType, payload, dist, target)
        captured[#captured + 1] = {
            channel = channel,
            msgType = msgType,
            payload = payload,
            dist = dist,
            target = target,
        }
    end,
}
assertTrue(source:SetRCLootCouncilRecordAwards(true), "recordAwards change is accepted")
assertTrue(source:SetRCLootCouncilRecordAllAwardTypes(false), "recordAllAwardTypes change is accepted")
assertTrue(source:AddRCLootCouncilAllowedResponse("Need"), "allowedResponses change is accepted")
assertTrue(source:AddRCLootCouncilBisResponse({
    text = "Need",
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "bisResponses change is accepted")
assertTrue(#captured >= 4, "each RC integration mutator publishes config")
local last = captured[#captured]
assertEq(last.msgType, Sync.MSG.RC_CONFIG_SET, "coordinator publishes RC_CONFIG_SET")
assertEq(last.channel, "CONTROL", "RC config uses the CONTROL prefix")
assertEq(last.dist, "RAID", "authoritative config is sent on the grouped session channel")
assertTrue(last.payload and last.payload.rcLootCouncilIntegration, "payload carries RC integration only")
assertTrue(last.payload.snapshot == nil, "RC config publish does not include a full snapshot")
assertEq(type(last.payload.seq), "number", "SET carries a monotonic seq")
assertEq(last.payload.rcLootCouncilIntegration.bisResponses[1].responseId, 1, "SET carries the new BiS response")
assertFalse(last.payload.rcLootCouncilIntegration.recordAllAwardTypes, "SET carries record-all=false")

local replica = makeProfile("RC Snap Replica")
replica._profileId = source:GetProfileId()
addMember(replica, WINNER)
local priorPlayer = PLAYER
PLAYER = "Replica-Garona"
local previousLocal = SF.lootHelperDB.profiles[source:GetProfileId()]
SF.lootHelperDB.profiles[source:GetProfileId()] = replica
Sync:HandleRCConfigSet(priorPlayer, last.payload)
PLAYER = priorPlayer
SF.lootHelperDB.profiles[source:GetProfileId()] = previousLocal
assertTrue(replica:IsBisQualifyingResponse("Need", {
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "replica qualifies Need after RC_CONFIG_SET")
assertFalse(replica:GetRCLootCouncilIntegrationConfig().recordAllAwardTypes, "replica restored record-all=false")
assertTrue(source:AddRCLootCouncilBisResponse({
    text = "Greed",
    typeCode = "default",
    responseId = 2,
    isAwardReason = false,
}), "source adds Greed as BiS")
last = captured[#captured]
PLAYER = "Replica-Garona"
SF.lootHelperDB.profiles[source:GetProfileId()] = replica
Sync:HandleRCConfigSet(priorPlayer, last.payload)
PLAYER = priorPlayer
SF.lootHelperDB.profiles[source:GetProfileId()] = previousLocal
local greedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
    id = "1700000900-9",
    response = "Greed",
    responseID = 2,
}))
assertTrue(source:TryAddRCLootCouncilAward(greedCanon), "source records the later Greed award")
assertTrue(replica:TryAddRCLootCouncilAward(greedCanon), "replica records the same later Greed award")
local function greedOutcome(profile)
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
        if data and data.awardKey == greedCanon.awardKey then
            return data.outcome, data.qualified
        end
    end
end
local sourceOut, sourceQual = greedOutcome(source)
local replicaOut, replicaQual = greedOutcome(replica)
assertEq(sourceQual, true, "source treats Greed as BiS")
assertEq(replicaQual, true, "replica treats Greed as BiS")
assertEq(sourceOut, replicaOut, "both admins freeze the same automatic outcome for the same award")
SF.LootHelperComm = nil

-- Live Main Swap is retired. Linking must not rewrite isolated RC recipients
-- or sequential member attribution.
resetEnv()
local swapProfile = makeProfile("Swap")
local sourceAlt = "Alt-Garona"
addMember(swapProfile, sourceAlt)
addMember(swapProfile, WINNER)
setActive(swapProfile)
local sourceCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, sourceAlt, historyTable({ id = "1700000800-8" }))
assertTrue(swapProfile:TryAddRCLootCouncilAward(sourceCanonical), "RC award is recorded on the source alt")
local pointLog = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = sourceAlt,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    profile = swapProfile,
    author = PLAYER,
    skipPermission = true,
})
assertTrue(swapProfile:AddLootLog(pointLog, { skipBroadcast = true }), "sequential point log is recorded on the source alt")
local liveSwapOk, liveSwapErr = swapProfile:TransferMemberHistory(sourceAlt, WINNER)
assertFalse(liveSwapOk, "live Main Swap is retired")
assertTrue(type(liveSwapErr) == "string" and liveSwapErr:find("Linked Characters", 1, true) ~= nil, "retired Main Swap explains Linked Characters")
assertTrue(swapProfile:LinkCharacters(sourceAlt, WINNER), "characters can be linked instead of swapped")
local swappedRC = nil
local swappedPoint = nil
for _, log in ipairs(swapProfile:GetLootLogs() or {}) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
        swappedRC = log
    elseif log:GetEventType() == SF.LootLogEventTypes.POINT_CHANGE then
        swappedPoint = log
    end
end
assertTrue(swappedRC ~= nil, "RC log remains after character link")
assertEq(swappedRC:GetEventData().member, sourceAlt, "linking does not rewrite the RC recipient")
assertEq(swappedRC:GetID(), sourceCanonical.awardKey, "linking does not change the external RC identity")
assertTrue(swappedPoint ~= nil, "sequential point log remains after character link")
assertEq(swappedPoint:GetEventData().member, sourceAlt, "linking does not rewrite sequential member attribution")
local sourceMember = swapProfile:getMemberByID(sourceAlt)
local winnerMember = swapProfile:getMemberByID(WINNER)
assertTrue(sourceMember ~= nil and winnerMember ~= nil, "linked characters remain distinct members")
assertEq(sourceMember:GetPointBalance(), winnerMember:GetPointBalance(), "linked characters share identity-wide points")

-- ---------------------------------------------------------------------------
-- Sequential isolation (required regression boundary)
-- ---------------------------------------------------------------------------
resetEnv()
profile = makeProfile("Isolation")
addMember(profile, WINNER)
setActive(profile)
assertTrue(profile:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable())), "isolation profile has one RC log")

local authorMax = profile:ComputeAuthorMax()
assertEq(authorMax[AWARDER], nil, "external logs do not advance ComputeAuthorMax")
assertEq(profile._authorCounters[AWARDER], nil, "external logs do not populate authorCounters")

local nextSequential = profile:AllocateNextCounter(AWARDER)
assertEq(nextSequential, 1, "next ordinary counter for the RC awarder starts at 1")

local window = profile:ComputeAuthorWindowSummary(25)
assertEq(window[AWARDER], nil, "external logs do not poison author-window summaries")

local sequentialLog = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = WINNER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    profile = profile,
    author = PLAYER,
    skipPermission = true,
})
assertTrue(profile:AddLootLog(sequentialLog, { skipBroadcast = true }), "ordinary sequential logs still insert")
assertTrue((profile:ComputeAuthorMax()[PLAYER] or 0) >= 2, "ordinary author max still tracks sequential counters")

Sync.state.active = true
Sync.state.sessionId = "SES1"
Sync.state.profileId = profile:GetProfileId()
Sync:_EnsureRepairQueueState()

local rcTable = nil
for _, log in ipairs(profile:GetLootLogs()) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
        rcTable = log:ToTable()
    end
end
assertTrue(rcTable ~= nil, "isolation test has an RC wire table")

assertFalse(Sync:DetectGap(profile:GetProfileId(), rcTable), "external logs do not trigger missing-log gap repair")
assertFalse(Sync:QueueRepairRanges(profile:GetProfileId(), {
    { author = AWARDER, fromCounter = 0, toCounter = 0, mode = "integrity" },
}, { mode = "integrity", reason = "external-zero" }), "0-0 ranges are not queued")
assertEq(queuedRepairCount(), 0, "queue stays empty after a 0-0 external range")

assertFalse(Sync:RequestIntegrityRepairRanges(profile:GetProfileId(), {
    { author = AWARDER, fromCounter = 0, toCounter = 0 },
}, "external-auth"), "AUTH_LOGS repair is not requested for counter 0")

local mismatch = {}
for key, value in pairs(rcTable) do
    mismatch[key] = value
end
mismatch._data = {}
for key, value in pairs(rcTable._data) do
    mismatch._data[key] = value
end
mismatch._data.response = "Different"
mismatch._fingerprint = SF.LootLog.ComputeFingerprintFromTable(mismatch)
assertTrue(mismatch._fingerprint ~= rcTable._fingerprint, "same-id different-fingerprint fixture is ready")

Sync:HandleNewLog(PLAYER, {
    sessionId = "SES1",
    profileId = profile:GetProfileId(),
    log = mismatch,
})
assertEq(queuedRepairCount(), 0, "same-id/different-fingerprint RC logs do not enqueue integrity repair")
assertEq(countRCLogs(profile), 1, "mismatch keeps the first RC log and does not duplicate")
assertEq(profile:GetLogFingerprintById(rcTable._id), rcTable._fingerprint, "first-writer fingerprint is retained")

-- Ordinary sequential gap/integrity behavior is unchanged.
local lastContiguous = profile:ComputeAuthorMax()[PLAYER]
local gapLog = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = WINNER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
}, {
    author = PLAYER,
    counter = lastContiguous + 3,
    skipPermission = true,
}):ToTable()
local hasGap, gapFrom, gapTo = Sync:DetectGap(profile:GetProfileId(), gapLog)
assertTrue(hasGap, "ordinary sequential logs still detect gaps")
assertEq(gapFrom, lastContiguous + 1, "ordinary gap starts after the last contiguous sequential counter")
assertEq(gapTo, lastContiguous + 2, "ordinary gap ends before the received sequential counter")

assertTrue(Sync:QueueRepairRanges(profile:GetProfileId(), {
    { author = PLAYER, fromCounter = lastContiguous + 1, toCounter = lastContiguous + 2, mode = "missing" },
}, { mode = "missing", reason = "ordinary-gap" }), "ordinary sequential ranges still enqueue")
assertTrue(queuedRepairCount() >= 1, "ordinary sequential repair remains available")

-- ---------------------------------------------------------------------------
-- Child addon: session gate, local/remote identity, non-member warning, decode
-- ---------------------------------------------------------------------------
resetEnv()
profile = makeProfile("Child")
addMember(profile, WINNER)
setActive(profile)

assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable(), "acecomm"), "no_session", "no Spectrum session means no log")
assertEq(countRCLogs(profile), 0, "inactive session does not persist an RC log")

Sync.state.active = true
function Sync:IsSessionActive()
    return self.state and self.state.active == true
end

assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable(), "acecomm"), "recorded", "remote history records during an active session")
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable(), "local"), "seen", "local ML replay of the same award is suppressed")
assertEq(countRCLogs(profile), 1, "local and remote observations converge to one log")

local childLog = nil
for _, log in ipairs(profile:GetLootLogs()) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL then
        childLog = log
    end
end
assertEq(childLog:GetID(), expectedKey, "child-recorded log uses the same external identity")
assertEq(childLog:GetAuthor(), AWARDER, "child-recorded Author is the RC awarder")

Integration.ClearSessionMemory()
assertEq(Integration.HandleHistory(AWARDER, "Stranger-Garona", historyTable({ id = "1700000600-6" }), "acecomm"), "not_member", "child skips non-profile recipients")
assertEq(countRCLogs(profile), 1, "non-member award does not create a log")
assertEq(#printed, 1, "admin receives exactly one local warning")
assertTrue(printed[1][2]:find("not a member of the active profile", 1, true) ~= nil, "warning names the missing-member reason")
assertTrue(printed[1][2]:find("Stranger-Garona", 1, true) ~= nil, "warning names the recipient")
assertTrue(printed[1][2]:find("Spectrum Federation:", 1, true) == nil, "warning payload does not include a doubled Spectrum prefix")
assertTrue(printed[1][2]:find(ITEM_LINK, 1, true) ~= nil, "warning preserves the real item link")
assertEq(Integration.HandleHistory(AWARDER, "Stranger-Garona", historyTable({ id = "1700000600-6" }), "acecomm"), "seen", "replay does not warn again")
assertEq(#printed, 1, "replay of a non-member award does not spam the warning")

PLAYER = "NotAdmin-Garona"
printed = {}
Integration.ClearSessionMemory()
assertEq(Integration.HandleHistory(AWARDER, "Stranger-Garona", historyTable({ id = "1700000700-7" }), "acecomm"), "not_member", "non-admin still skips outsiders")
assertEq(#printed, 0, "non-admins do not receive the local outsider warning")
PLAYER = "Tester-Garona"

local function passthroughLibs(deserialize)
    return {
        LibDeflate = {
            DecodeForWoWAddonChannel = function(_self, raw)
                return raw
            end,
            DecompressDeflate = function(_self, bytes)
                return bytes
            end,
        },
        AceSerializer = {
            Deserialize = deserialize,
        },
    }
end

local realHistory = historyTable()
local libs = passthroughLibs(function(_self)
    return true, "history", { WINNER, realHistory }
end)
local decoded = Integration.DecodeHistoryPayload("payload", libs)
assertTrue(decoded.ok, "real-shape history decodes winner/history correctly")
assertEq(decoded.winner, WINNER, "decoded winner is preserved")
assertEq(decoded.history.id, HISTORY_ID, "decoded history id is preserved")

libs = passthroughLibs(function(_self)
    return true, "xrealm", { PLAYER, "history", WINNER, realHistory }
end)
local xrealm = Integration.DecodeHistoryPayload("payload", libs, { localPlayer = PLAYER })
assertTrue(xrealm.ok, "xrealm addressed to the local player decodes correctly")
assertEq(xrealm.winner, WINNER, "xrealm winner is the inner winner")

libs = passthroughLibs(function(_self)
    return true, "xrealm", { "Other-Garona", "history", WINNER, realHistory }
end)
local foreign = Integration.DecodeHistoryPayload("payload", libs, { localPlayer = PLAYER })
assertFalse(foreign.ok, "xrealm addressed to another player is ignored")
assertEq(foreign.command, "xrealm", "foreign xrealm keeps the outer command")

libs = passthroughLibs(function(_self)
    return false, "deserialize failed"
end)
assertFalse(Integration.DecodeHistoryPayload("payload", libs).ok, "malformed decode is ignored")
assertFalse(Integration.DecodeHistoryPayload(nil, libs).ok, "non-string payload is ignored")

libs = passthroughLibs(function(_self)
    return true, "awarded", { WINNER }
end)
assertFalse(Integration.DecodeHistoryPayload("payload", libs).ok, "unrelated awarded command remains ignored")

libs = passthroughLibs(function(_self)
    return true, "history", WINNER, realHistory
end)
assertFalse(Integration.DecodeHistoryPayload("payload", libs).ok, "flattened AceSerializer history shape is ignored")

_G.RCLootCouncil = {
    masterLooter = AWARDER,
    GetML = function()
        return false, AWARDER
    end,
    IsMasterLooter = function(_, unit)
        return SF.NameUtil.SamePlayer(unit, AWARDER)
    end,
}
assertTrue(Integration.SenderIsCurrentMasterLooter(AWARDER), "current RC ML group sender is accepted")
assertFalse(Integration.SenderIsCurrentMasterLooter("Other-Garona"), "non-ML group sender is rejected")
assertFalse(Integration.SenderIsCurrentMasterLooter("Guildie-OtherRealm"), "unrelated guild history sender is rejected")

_G.RCLootCouncil = {
    masterLooter = PLAYER,
    GetML = function()
        return true, PLAYER
    end,
    IsMasterLooter = function()
        return true
    end,
}
assertTrue(Integration.SenderIsCurrentMasterLooter(PLAYER), "local player is accepted when they are the current RC ML")
assertFalse(Integration.SenderIsCurrentMasterLooter("Guildie-OtherRealm"), "local-only IsMasterLooter must not accept a different sender")
assertFalse(Integration.SenderIsCurrentMasterLooter("Other-Garona"), "non-ML sender is rejected even when the local client is ML")
_G.RCLootCouncil = {
    masterLooter = AWARDER,
    GetML = function()
        return false, AWARDER
    end,
    IsMasterLooter = function()
        return true
    end,
}

function Integration.ResolveLibraries()
    return passthroughLibs(function(_self)
        return true, "history", { WINNER, historyTable({ id = "1700000900-9" }) }
    end)
end
Sync.state.active = true
function Sync:IsSessionActive()
    return true
end
Integration.ClearSessionMemory()
assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "RAID", AWARDER), "recorded", "remote history from the current ML is recorded")
do
    local decodeCalls = 0
    local originalDecode = Integration.DecodeHistoryPayload
    function Integration.DecodeHistoryPayload(...)
        decodeCalls = decodeCalls + 1
        return originalDecode(...)
    end
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "RAID", "Other-Garona"), "not_ml", "remote history from a non-ML is rejected")
    assertEq(decodeCalls, 0, "non-ML raid history is rejected before inflate")
    assertEq(countRCLogs(profile), 2, "non-ML history is not recorded")
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "GUILD", "Guildie-OtherRealm"), "not_ml", "guild-distributed history from a non-ML is rejected")
    assertEq(decodeCalls, 0, "non-ML guild history is rejected before inflate")
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "WHISPER", WINNER), "not_ml", "a candidate whisper is ignored when this client is not the ML")
    assertEq(decodeCalls, 0, "a candidate whisper to a non-ML client does not inflate")
    assertEq(Integration.HandleIncomingMessage("RCLC", string.rep("x", Integration.MAX_COMPRESSED_BYTES + 1), "RAID", AWARDER), "too_large", "oversized raw payload is rejected")
    assertEq(decodeCalls, 0, "oversized payload does not decode or inflate")
    _G.RCLootCouncil.masterLooter = PLAYER
    _G.RCLootCouncil.GetML = function()
        return true, PLAYER
    end
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "RAID", WINNER), "not_ml", "raid history from a profile member is not inflated")
    assertEq(decodeCalls, 0, "member raid history does not decode")
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "WHISPER", "Guildie-OtherRealm"), "untrusted", "a non-member whisper is rejected before inflate")
    assertEq(decodeCalls, 0, "non-member whisper does not decode")
    assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "WHISPER", WINNER), "not_ml", "a member whisper that is not a response is not recorded as history")
    assertEq(decodeCalls, 1, "an authenticated candidate whisper is decoded after the membership check")
    assertEq(countRCLogs(profile), 2, "decoded non-response whisper does not record history")
    _G.RCLootCouncil.masterLooter = AWARDER
    _G.RCLootCouncil.GetML = function()
        return false, AWARDER
    end
    Integration.DecodeHistoryPayload = originalDecode

    local hugeInflate = passthroughLibs(function(_self)
        return true, "history", { WINNER, realHistory }
    end)
    hugeInflate.LibDeflate.DecompressDeflate = function(_self, _bytes)
        return string.rep("y", Integration.MAX_DECOMPRESSED_BYTES + 1)
    end
    assertFalse(Integration.DecodeHistoryPayload("payload", hugeInflate).ok, "over-inflated payload is rejected")

    local inflateCalls = 0
    local oversizedRawLibs = passthroughLibs(function(_self)
        return true, "history", { WINNER, realHistory }
    end)
    oversizedRawLibs.LibDeflate.DecompressDeflate = function(_self, bytes)
        inflateCalls = inflateCalls + 1
        return bytes
    end
    assertFalse(
        Integration.DecodeHistoryPayload(string.rep("x", Integration.MAX_COMPRESSED_BYTES + 1), oversizedRawLibs).ok,
        "oversized raw is rejected in DecodeHistoryPayload"
    )
    assertEq(inflateCalls, 0, "oversized raw does not inflate in DecodeHistoryPayload")

    local wideData = {}
    for i = 1, Integration.MAX_HISTORY_DATA_FIELDS + 1 do
        wideData[i] = i
    end
    local wideLibs = passthroughLibs(function(_self)
        return true, "history", wideData
    end)
    assertFalse(Integration.DecodeHistoryPayload("payload", wideLibs).ok, "history data with too many fields is rejected")
end

local localHistory = historyTable({ id = "1700000900-9" })
local remoteCanonical = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, localHistory)
PLAYER = AWARDER
local localResult = Integration.HandleLocalHistory(localHistory, WINNER)
PLAYER = "Tester-Garona"
assertEq(localResult, "seen", "local RCMLLootHistorySend of the same award is accepted then deduped")
assertEq(remoteCanonical.awardKey, SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, localHistory).awardKey, "accepted local and remote observations share the same award key")
assertEq(countRCLogs(profile), 2, "the ML-authorized remote award created exactly one additional RC log")

local localOnlyHistory = historyTable({ id = "1700001000-10" })
local localOnlyKey = SF.LootLog.BuildRCLootCouncilCanonical(PLAYER, WINNER, localOnlyHistory).awardKey
_G.RCLootCouncil = {
    masterLooter = PLAYER,
    GetML = function()
        return true, PLAYER
    end,
    IsMasterLooter = function(_, unit)
        return SF.NameUtil.SamePlayer(unit, PLAYER)
    end,
}
Integration.ClearSessionMemory()
assertEq(Integration.HandleLocalHistory(localOnlyHistory, WINNER), "recorded", "local RCMLLootHistorySend is accepted")
local storedLocalId = nil
for _, log in ipairs(profile:GetLootLogs()) do
    if log:GetEventType() == SF.LootLogEventTypes.RC_LOOT_COUNCIL and log:GetEventData().rcAwardId == "1700001000-10" then
        storedLocalId = log:GetID()
    end
end
assertEq(storedLocalId, localOnlyKey, "local RCMLLootHistorySend stores the same deterministic award key")
function Integration.ResolveLibraries()
    return passthroughLibs(function(_self)
        return true, "history", { WINNER, historyTable({ id = "1700001000-10" }) }
    end)
end
Integration.ClearSessionMemory()
assertEq(Integration.HandleIncomingMessage("RCLC", "payload", "RAID", PLAYER), "duplicate", "remote observation of the same local award converges without a second log")
assertEq(countRCLogs(profile), 3, "local and remote observations of the same award share one stored row")

-- ---------------------------------------------------------------------------
-- Session profile vs selected profile (A vs B)
-- ---------------------------------------------------------------------------
function Sync:IsSessionActive()
    return self.state and self.state.active == true
end
resetEnv()
local sessionA = makeProfile("Session A")
local selectedB = makeProfile("Selected B")
addMember(sessionA, WINNER)
startSessionOn(sessionA)
selectProfile(selectedB)
assertEq(Integration.GetSessionProfile(), sessionA, "runtime resolver uses the session profile")
assertEq(Integration.GetSelectedProfile(), selectedB, "selected profile remains B")
assertEq(Integration.GetSettingsProfile(), sessionA, "Settings follow the session profile while a session is active")
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002000-20" }), "acecomm"), "recorded", "member-only-in-session-profile award is recorded in A")
assertEq(countRCLogs(sessionA), 1, "Case A records into the session profile")
assertEq(countRCLogs(selectedB), 0, "Case A does not write the selected profile")
assertEq(#printed, 0, "Case A does not emit a false non-member warning")

resetEnv()
sessionA = makeProfile("Session A Admin")
addMember(sessionA, WINNER)
selectedB = makeProfileOwnedBy("Selected B Other", "OtherOwner-Garona")
startSessionOn(sessionA)
selectProfile(selectedB)
assertTrue(sessionA:IsCurrentUserAdmin(), "writer is admin of the session profile")
assertFalse(selectedB:IsCurrentUserAdmin(), "writer is not admin of the selected profile")
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002100-21" }), "acecomm"), "recorded", "admin-only-in-session-profile can still record into A")
assertEq(countRCLogs(sessionA), 1, "Case B records into A despite B permission denial")
assertEq(countRCLogs(selectedB), 0, "Case B does not write B")

resetEnv()
sessionA = makeProfile("Session A Empty")
selectedB = makeProfile("Selected B Member")
addMember(selectedB, WINNER)
startSessionOn(sessionA)
selectProfile(selectedB)
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002200-22" }), "acecomm"), "not_member", "recipient only in selected profile is not recorded")
assertEq(countRCLogs(sessionA), 0, "Case C writes nothing to the session profile")
assertEq(countRCLogs(selectedB), 0, "Case C does not write the selected profile")
assertEq(#printed, 1, "Case C warns the session-profile admin")
assertTrue(printed[1][2]:find("not a member of the active profile", 1, true) ~= nil, "Case C warning names the session-profile membership miss")

resetEnv()
sessionA = makeProfile("Session A Both")
selectedB = makeProfile("Selected B Both")
addMember(sessionA, WINNER)
addMember(selectedB, WINNER)
startSessionOn(sessionA)
selectProfile(selectedB)
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002300-23" }), "acecomm"), "recorded", "shared recipient still routes to the session profile")
assertEq(countRCLogs(sessionA), 1, "Case D records only into A")
assertEq(countRCLogs(selectedB), 0, "Case D does not copy the award into B")

resetEnv()
sessionA = makeProfile("Session A Settings")
selectedB = makeProfile("Selected B Settings")
addMember(sessionA, WINNER)
addMember(selectedB, WINNER)
assertTrue(sessionA:SetRCLootCouncilRecordAwards(true), "A can enable RC recording")
assertTrue(selectedB:SetRCLootCouncilRecordAwards(false), "B can disable RC recording")
startSessionOn(sessionA)
selectProfile(selectedB)
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002400-24" }), "acecomm"), "recorded", "enabled session-profile settings allow the award")
assertEq(countRCLogs(sessionA), 1, "Case E records when A logging is on")
assertEq(countRCLogs(selectedB), 0, "Case E ignores B's disabled setting for insertion")
assertTrue(sessionA:SetRCLootCouncilRecordAwards(false), "A can disable RC recording")
assertTrue(selectedB:SetRCLootCouncilRecordAwards(true), "B can enable RC recording")
Integration.ClearSessionMemory()
printed = {}
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002500-25" }), "acecomm"), "filtered", "disabled session-profile settings reject the award")
assertEq(countRCLogs(sessionA), 1, "Case E does not add a second A log after A is disabled")
assertEq(countRCLogs(selectedB), 0, "Case E still does not write B after B is enabled")

resetEnv()
selectedB = makeProfile("Selected B Orphan")
addMember(selectedB, WINNER)
startSessionOn(nil)
Sync.state.active = true
Sync.state.profileId = "missing-session-profile"
selectProfile(selectedB)
assertEq(Integration.GetSessionProfile(), nil, "missing local session profile does not resolve")
assertEq(Integration.GetSettingsProfile(), nil, "Settings do not fall back to B during an unresolved session")
assertEq(Integration.HandleHistory(AWARDER, WINNER, historyTable({ id = "1700002600-26" }), "acecomm"), "held", "a capture waits for the unresolved session profile")
assertEq(countRCLogs(selectedB), 0, "Case F does not write the selected profile")
assertEq(#((SF.lootHelperDB.heldCaptures or {})["missing-session-profile"] or {}), 1,
    "Case F saves it under the session profile")

Sync.state.active = false
assertEq(Integration.GetSettingsProfile(), selectedB, "Settings use the selected profile when no session is active")

local registeredPages = {}
local capturedDef = nil
local refreshCount = 0
local lastAllowCondition = nil
local lastRecordAllVisible = nil
SF.SettingsUI = {
    RegisterPage = function(_self, page)
        registeredPages[#registeredPages + 1] = page
    end,
    DefinitionRenderer = {},
}

local function findSection(pageDef, id)
    for _, sec in ipairs((pageDef and pageDef.sections) or {}) do
        if sec.id == id then
            return sec
        end
    end
    return nil
end

local function findItem(section, label)
    for _, item in ipairs((section and section.items) or {}) do
        if item.label == label then
            return item
        end
    end
    return nil
end

local function evaluateAllowCondition()
    local allow = findSection(capturedDef, "allowList")
    if allow and type(allow.condition) == "function" then
        lastAllowCondition = allow.condition() and true or false
    else
        lastAllowCondition = nil
    end
    local recording = findSection(capturedDef, "recording")
    local recordAll = findItem(recording, "Record all award types")
    if recordAll and type(recordAll.visible) == "function" then
        lastRecordAllVisible = recordAll.visible() and true or false
    else
        lastRecordAllVisible = nil
    end
end

function SF.SettingsUI.DefinitionRenderer:Build(panel, pageDef)
    capturedDef = pageDef
    panel.__sfPageDef = pageDef
    panel.__sfPageBuilder = {
        Refresh = function() end,
        Reflow = function() end,
    }
    panel.__sfSections = {}
    evaluateAllowCondition()
end

function SF.SettingsUI.DefinitionRenderer:Refresh(panel)
    refreshCount = refreshCount + 1
    capturedDef = (panel and panel.__sfPageDef) or capturedDef
    evaluateAllowCondition()
end

assertTrue(Integration.RegisterSettingsPage(), "child registers the Loot Helper RC page")
assertEq(registeredPages[1].id, "lootHelperRCLootCouncil", "page id is lootHelperRCLootCouncil")
assertEq(registeredPages[1].categoryId, "lootHelper", "page is hosted under Loot Helper")
assertFalse(Integration.RegisterSettingsPage(), "settings page is registered once")

resetEnv()
local settingsProfile = makeProfile("RC Settings UX")
addMember(settingsProfile, WINNER)
selectProfile(settingsProfile)
local settingsPanel = {}
registeredPages[1].Build(registeredPages[1], settingsPanel)
assertTrue(capturedDef ~= nil, "Page.Build passes a definition to DefinitionRenderer")
assertTrue(type(capturedDef.isAdmin) == "function", "RC page supplies the renderer isAdmin predicate")
assertEq(capturedDef.visible, nil, "RC page does not use an unused page-level visible flag")

local recordingSec = findSection(capturedDef, "recording")
local allowSec = findSection(capturedDef, "allowList")
local recordAwardsItem = findItem(recordingSec, "Record RC Loot Council Awards in Loot Logs")
local recordAllItem = findItem(recordingSec, "Record all award types")
local addItem = findItem(allowSec, "Add award type")
local listItem = findItem(allowSec, "Allowed types")
assertTrue(recordingSec ~= nil and allowSec ~= nil, "recording and allow-list sections exist")
assertTrue(recordAwardsItem ~= nil and recordAllItem ~= nil, "both recording checkboxes exist")
assertTrue(addItem ~= nil and listItem ~= nil, "allow-list add and scroll-list controls exist")
assertTrue(type(allowSec.condition) == "function", "Allowed Award Types uses section condition")
assertEq(allowSec.visible, nil, "Allowed Award Types does not use unused section visible")
assertTrue(recordAwardsItem.adminOnly and recordAllItem.adminOnly, "recording checkboxes are adminOnly")
assertTrue(addItem.adminOnly and listItem.adminOnly, "allow-list add/remove controls are adminOnly")
assertTrue(type(recordAllItem.visible) == "function", "Record all award types uses item-level visible")

local function assertVisibility(recordAwards, recordAll, expectRecordAllShown, expectAllowShown, message)
    assertTrue(settingsProfile:SetRCLootCouncilRecordAwards(recordAwards), "admin can set recordAwards for " .. message)
    assertTrue(settingsProfile:SetRCLootCouncilRecordAllAwardTypes(recordAll), "admin can set recordAllAwardTypes for " .. message)
    evaluateAllowCondition()
    assertEq(lastRecordAllVisible, expectRecordAllShown, message .. ": Record-all checkbox visibility")
    assertEq(lastAllowCondition, expectAllowShown, message .. ": Allowed Award Types visibility")
end

assertVisibility(false, true, false, false, "recordAwards=false recordAll=true")
assertVisibility(false, false, false, false, "recordAwards=false recordAll=false")
assertVisibility(true, true, true, false, "recordAwards=true recordAll=true")
assertVisibility(true, false, true, true, "recordAwards=true recordAll=false")

assertTrue(settingsProfile:AddRCLootCouncilAllowedResponse("Need"), "admin can seed an allowed type")
refreshCount = 0
recordAllItem.set(true)
assertTrue(refreshCount >= 1, "toggling record-all calls DefinitionRenderer:Refresh")
assertFalse(lastAllowCondition, "record-all false→true immediately hides Allowed Award Types")
assertEq(
    settingsProfile:GetRCLootCouncilIntegrationConfig().allowedResponses[1],
    "Need",
    "hidden allow-list keeps stored values"
)
assertEq(listItem.getItems()[1].text, "Need", "getItems still returns stored types while hidden")
assertTrue(listItem.getItems()[1].canRemove, "hidden allowed types still expose a remove control")

refreshCount = 0
recordAllItem.set(false)
assertTrue(refreshCount >= 1, "toggling record-all back on calls DefinitionRenderer:Refresh")
assertTrue(lastAllowCondition, "record-all true→false immediately shows Allowed Award Types")
assertEq(listItem.getItems()[1].text, "Need", "stored allowed types reappear after the section is shown")
assertTrue(listItem.getItems()[1].canRemove, "shown allowed types expose a remove control")

refreshCount = 0
recordAwardsItem.set(false)
assertTrue(refreshCount >= 1, "toggling record-awards calls DefinitionRenderer:Refresh")
assertFalse(lastRecordAllVisible, "recordAwards false hides Record all award types")
assertFalse(lastAllowCondition, "recordAwards false hides Allowed Award Types")

recordAwardsItem.set(true)
assertTrue(lastRecordAllVisible, "recordAwards true shows Record all award types")
assertTrue(lastAllowCondition, "recordAwards true shows Allowed Award Types when record-all is false")

-- Global on purpose: this chunk is already at Lua 5.1's 200-local limit.
function testRcSettingsControlContract()
    local function displayedDropdownLabel(opt)
        if type(opt) == "table" then
            return tostring(opt.label or opt.value)
        end
        return tostring(opt)
    end

    local function findRowByText(items, text)
        for i = 1, #(items or {}) do
            if items[i].text == text then
                return items[i]
            end
        end
        return nil
    end

    local function findRowById(items, id)
        for i = 1, #(items or {}) do
            if items[i].id == id then
                return items[i]
            end
        end
        return nil
    end

    local bisSec = findSection(capturedDef, "bisResponses")
    local addFromRc = findItem(bisSec, "Add from RC Loot Council")
    local addBis = findItem(bisSec, "Add BiS response")
    local bisList = findItem(bisSec, "BiS responses")
    assertTrue(addFromRc ~= nil and addBis ~= nil and bisList ~= nil, "BiS dropdown, manual add, and list exist")

    local previousRc = _G.RCLootCouncil
    _G.RCLootCouncil = {
        Getdb = function()
            return {
                profile = {
                    numButtons = 1,
                    numAwardReasons = 1,
                    responses = {
                        default = {
                            [1] = { text = "Need" },
                            [5] = { text = "MOG BABY!" },
                            [10] = { text = "Button10" },
                        },
                        WEAPON = {
                            [1] = { text = "Need" },
                            [6] = { text = "Button6" },
                        },
                    },
                    awardReasons = {
                        { text = "Disenchant", sort = 405, log = true },
                        { text = "Reason 4", sort = 404, log = true },
                        { text = "Reason 10", sort = 410, log = true },
                    },
                },
            }
        end,
    }

    local dropdownOptions = addFromRc.options()
    assertTrue(#dropdownOptions >= 3, "RC dropdown enumerates configured responses")
    local sawDefaultNeedLabel, sawWeaponNeedLabel, sawDisenchantLabel = false, false, false
    local weaponNeedValue, disenchantValue
    for i = 1, #dropdownOptions do
        local opt = dropdownOptions[i]
        local shown = displayedDropdownLabel(opt)
        assertTrue(type(opt.value) == "string" and opt.value:match("^ctx:"), "dropdown value keeps the ctx identity")
        assertFalse(shown:match("^ctx:"), "dropdown label does not expose the ctx key")
        assertTrue(shown ~= tostring(opt.value), "dropdown shows the readable label rather than the value")
        assertEq(opt.label, shown, "shared dropdown contract reads opt.label")
        if opt.typeCode == "default" and opt.responseId == 1 and opt.textLabel == "Need" then
            assertEq(shown, "Need", "dropdown shows the raw default response text")
            assertEq(opt.value, "ctx:default|1|0", "default Need keeps its contextual value")
            sawDefaultNeedLabel = true
        end
        if opt.typeCode == "WEAPON" and opt.responseId == 1 and opt.textLabel == "Need" then
            assertEq(shown, "Need", "dropdown shows the raw weapon response text")
            assertEq(opt.value, "ctx:WEAPON|1|0", "weapon Need keeps its contextual value")
            weaponNeedValue = opt.value
            sawWeaponNeedLabel = true
        end
        if opt.isAwardReason and opt.responseId == 5 and opt.textLabel == "Disenchant" then
            assertEq(shown, "Disenchant", "award reason dropdown shows the raw reason text")
            assertEq(opt.value, "ctx:awardReason|5|1", "award reason keeps its contextual value")
            disenchantValue = opt.value
            sawDisenchantLabel = true
        end
    end
    assertTrue(sawDefaultNeedLabel and sawWeaponNeedLabel and sawDisenchantLabel, "dropdown covers both Need contexts and the award reason")
    local function optionTextSeen(options, text)
        for i = 1, #options do
            if options[i].textLabel == text then
                return true
            end
        end
        return false
    end
    assertFalse(optionTextSeen(dropdownOptions, "MOG BABY!"), "retired button text beyond the button slider is hidden")
    assertFalse(optionTextSeen(dropdownOptions, "Button10"), "unused default button slots beyond the slider are hidden")
    assertFalse(optionTextSeen(dropdownOptions, "Button6"), "unused slots in another button group are hidden")
    assertFalse(optionTextSeen(dropdownOptions, "Reason 4"), "award reasons beyond the reason slider are hidden")
    assertFalse(optionTextSeen(dropdownOptions, "Reason 10"), "trailing default award reasons are hidden")
    assertEq(#dropdownOptions, 3, "active sliders leave the two Need buttons and one award reason")

    local limitedRc = _G.RCLootCouncil
    _G.RCLootCouncil = {
        Getdb = function()
            return {
                profile = {
                    numButtons = 4,
                    numAwardReasons = 3,
                    responses = {
                        default = {
                            [1] = { text = "Need" },
                            [2] = { text = "Want" },
                            [3] = { text = "Alt Spec" },
                            [4] = { text = "Transmog" },
                            [5] = { text = "MOG BABY!" },
                            [6] = { text = "Button6" },
                            [10] = { text = "Button10" },
                        },
                    },
                    awardReasons = {
                        { text = "Disenchant", sort = 401, log = true },
                        { text = "Banking", sort = 402, log = true },
                        { text = "Free", sort = 403, log = false },
                        { text = "Reason 4", sort = 404, log = true },
                        { text = "Reason 10", sort = 410, log = true },
                    },
                },
            }
        end,
    }
    local configuredOptions = Integration.GetRCResponseOptions()
    assertEq(#configuredOptions, 7, "four active buttons plus three active award reasons")
    assertTrue(optionTextSeen(configuredOptions, "Need"), "active button 1 stays listed")
    assertTrue(optionTextSeen(configuredOptions, "Want"), "active button 2 stays listed")
    assertTrue(optionTextSeen(configuredOptions, "Alt Spec"), "active button 3 stays listed")
    assertTrue(optionTextSeen(configuredOptions, "Transmog"), "active button 4 stays listed")
    assertTrue(optionTextSeen(configuredOptions, "Disenchant"), "active award reason text is listed")
    assertTrue(optionTextSeen(configuredOptions, "Banking"), "active award reason uses its text, not Reason2")
    assertTrue(optionTextSeen(configuredOptions, "Free"), "active award reason with logging off stays listed")
    assertFalse(optionTextSeen(configuredOptions, "MOG BABY!"), "a former button past the slider is not offered")
    assertFalse(optionTextSeen(configuredOptions, "Button6"), "default button rows past the slider are not offered")
    assertFalse(optionTextSeen(configuredOptions, "Button10"), "the last unused button row is not offered")
    assertFalse(optionTextSeen(configuredOptions, "Reason 4"), "default reason rows past the slider are not offered")
    assertFalse(optionTextSeen(configuredOptions, "Reason 10"), "the last unused reason row is not offered")

    _G.RCLootCouncil = {
        Getdb = function()
            return {
                profile = {
                    numButtons = 10,
                    numAwardReasons = 10,
                    buttons = {
                        default = { numButtons = 4 },
                        WEAPON = { numButtons = 4 },
                    },
                    enabledButtons = {
                        WEAPON = false,
                    },
                    responses = {
                        default = {
                            [1] = { text = "Need" },
                            [2] = { text = "Want" },
                            [3] = { text = "Alt Spec" },
                            [4] = { text = "Button4" },
                            [5] = { text = "MOG BABY!" },
                            [10] = { text = "Button10" },
                        },
                        WEAPON = {
                            [1] = { text = "Need" },
                        },
                    },
                    awardReasons = {
                        { text = "Disenchant", sort = 401 },
                        { text = "Reason4", sort = 404 },
                        { text = "Reason 7", sort = 407 },
                    },
                },
            }
        end,
    }
    local realFieldOptions = Integration.GetRCResponseOptions()
    assertEq(#realFieldOptions, 4, "group slider and placeholder text leave three buttons and one reason")
    assertTrue(optionTextSeen(realFieldOptions, "Need"), "active default button stays when the group slider is used")
    assertTrue(optionTextSeen(realFieldOptions, "Want"), "second active default button stays")
    assertTrue(optionTextSeen(realFieldOptions, "Alt Spec"), "third active default button stays")
    assertTrue(optionTextSeen(realFieldOptions, "Disenchant"), "active award reason stays when the reason slider is high")
    assertFalse(optionTextSeen(realFieldOptions, "Button4"), "placeholder ButtonN text inside the slider is hidden")
    assertFalse(optionTextSeen(realFieldOptions, "MOG BABY!"), "rows past buttons[type].numButtons stay hidden when profile.numButtons is higher")
    assertFalse(optionTextSeen(realFieldOptions, "Button10"), "padded ButtonN rows stay hidden when the group slider is lower")
    assertFalse(optionTextSeen(realFieldOptions, "Reason4"), "placeholder ReasonN text is hidden inside the reason slider")
    assertFalse(optionTextSeen(realFieldOptions, "Reason 7"), "spaced Reason N text is hidden inside the reason slider")
    local sawWeaponFromRealField = false
    for i = 1, #realFieldOptions do
        if realFieldOptions[i].typeCode == "WEAPON" then
            sawWeaponFromRealField = true
        end
    end
    assertFalse(sawWeaponFromRealField, "a disabled extra button group is not listed")

    _G.RCLootCouncil = {
        Getdb = function()
            return {
                profile = {
                    numButtons = 10,
                    buttons = {
                        default = { numButtons = 1 },
                        WEAPON = { numButtons = 1 },
                    },
                    enabledButtons = {
                        WEAPON = true,
                    },
                    responses = {
                        default = {
                            [1] = { text = "Need" },
                            [2] = { text = "Want" },
                        },
                        WEAPON = {
                            [1] = { text = "Greed" },
                            [2] = { text = "Offspec" },
                        },
                    },
                },
            }
        end,
    }
    local perGroupOptions = Integration.GetRCResponseOptions()
    assertEq(#perGroupOptions, 2, "each enabled group uses its own numButtons")
    assertTrue(optionTextSeen(perGroupOptions, "Need"), "default group keeps its active button")
    assertTrue(optionTextSeen(perGroupOptions, "Greed"), "an enabled extra group keeps its active button")
    assertFalse(optionTextSeen(perGroupOptions, "Want"), "default rows past that group's slider are hidden")
    assertFalse(optionTextSeen(perGroupOptions, "Offspec"), "extra-group rows past that group's slider are hidden")

    _G.RCLootCouncil = {
        Getdb = function()
            return {
                profile = {
                    responses = {
                        default = {
                            [1] = { text = "Need" },
                            [5] = { text = "MOG BABY!" },
                            [10] = { text = "Button 10" },
                        },
                    },
                    awardReasons = {
                        { text = "Disenchant", sort = 401 },
                        { text = "Reason 4", sort = 404 },
                    },
                },
            }
        end,
    }
    local storedRows = Integration.GetRCResponseOptions()
    assertTrue(optionTextSeen(storedRows, "MOG BABY!"), "without a button slider, stored response rows stay available")
    assertTrue(optionTextSeen(storedRows, "Disenchant"), "without a reason slider, named award reasons stay available")
    assertFalse(optionTextSeen(storedRows, "Button 10"), "placeholder Button N text is hidden even without a button slider")
    assertFalse(optionTextSeen(storedRows, "Reason 4"), "placeholder Reason N text is hidden even without a reason slider")
    _G.RCLootCouncil = limitedRc

    assertTrue(settingsProfile:AddRCLootCouncilBisResponse("Need"), "stored text-only Need is already configured")
    assertTrue(settingsProfile:AddRCLootCouncilBisResponse({
        text = "Need",
        typeCode = "default",
        responseId = 1,
        isAwardReason = false,
    }), "stored contextual Need is already configured")
    local seededRows = bisList.getItems()
    local seededText = findRowById(seededRows, "text:need")
    local seededDefault = findRowById(seededRows, "ctx:default|1|0")
    assertTrue(seededText ~= nil, "previously stored text-only BiS response is visible")
    assertTrue(seededDefault ~= nil, "previously stored contextual BiS response is visible")
    assertEq(seededText.text, "Need", "text-only BiS row shows the stored label")
    assertEq(seededDefault.text, "Need", "contextual BiS row shows the raw response text")
    assertTrue(seededText.canRemove and seededDefault.canRemove, "stored BiS responses expose remove controls")
    assertEq(seededText.id, "text:need", "text-only row id is the stored text key")
    assertEq(seededDefault.id, "ctx:default|1|0", "contextual row id preserves the stored key")
    assertFalse(tostring(seededText.text):match("^ctx:") or tostring(seededDefault.text):match("^ctx:"), "BiS list text does not expose ctx keys")

    local uiRefresh = 0
    local uiMessages = {}
    local uiCtx = {
        section = {
            ClearMessage = function() end,
            SetMessage = function(_, text, _kind)
                uiMessages[#uiMessages + 1] = tostring(text)
            end,
        },
        pageBuilder = {
            Refresh = function()
                uiRefresh = uiRefresh + 1
            end,
        },
    }
    local bisEdit = { text = "Greed", SetText = function(self, value) self.text = value end }
    local beforeManual = #bisList.getItems()
    addBis.onSubmit(uiCtx, "Greed", bisEdit)
    assertEq(uiRefresh, 1, "adding a BiS response refreshes the settings page")
    assertEq(bisEdit.text, "", "successful manual add clears the edit box")
    local greedRow = findRowByText(bisList.getItems(), "Greed")
    assertTrue(greedRow ~= nil and greedRow.canRemove, "manually added BiS response is visible and removable")
    assertEq(#bisList.getItems(), beforeManual + 1, "manual add appends one visible row")

    uiMessages = {}
    addBis.onSubmit(uiCtx, "Greed", bisEdit)
    assertEq(uiMessages[#uiMessages], "That BiS response is already in the list.", "duplicate BiS add reports the existing entry")
    assertEq(#bisList.getItems(), beforeManual + 1, "duplicate BiS add leaves the visible list unchanged")
    assertTrue(findRowByText(bisList.getItems(), "Greed") ~= nil, "duplicate rejection does not hide the existing row")

    addFromRc.set(weaponNeedValue)
    assertEq(settingsPanel.__sfBisResponseSelected, weaponNeedValue, "dropdown selection stores the ctx value")
    local beforeWeapon = #bisList.getItems()
    uiRefresh = 0
    addFromRc.onIconClick(uiCtx)
    assertEq(uiRefresh, 1, "dropdown add refreshes the settings page")
    local weaponRow = findRowById(bisList.getItems(), "ctx:WEAPON|1|0")
    assertTrue(weaponRow ~= nil and weaponRow.canRemove, "dropdown-added contextual response is visible and removable")
    assertEq(weaponRow.text, "Need", "dropdown add lists the raw response text")
    assertEq(#bisList.getItems(), beforeWeapon + 1, "dropdown add appends one visible row")
    local storedWeapon
    for _, entry in ipairs(settingsProfile:GetRCLootCouncilIntegrationConfig().bisResponses) do
        if entry.key == "ctx:WEAPON|1|0" then
            storedWeapon = entry
        end
    end
    assertTrue(storedWeapon ~= nil, "dropdown add persists the contextual response")
    assertEq(storedWeapon.text, "Need", "persisted text is the raw RC label, not the dropdown decoration")
    assertEq(storedWeapon.typeCode, "WEAPON", "persisted typeCode distinguishes the weapon context")
    assertEq(storedWeapon.responseId, 1, "persisted responseId is unchanged")
    assertFalse(storedWeapon.isAwardReason, "normal response is not stored as an award reason")

    addFromRc.set(disenchantValue)
    addFromRc.onIconClick(uiCtx)
    local storedDisenchant
    for _, entry in ipairs(settingsProfile:GetRCLootCouncilIntegrationConfig().bisResponses) do
        if entry.key == "ctx:awardReason|5|1" then
            storedDisenchant = entry
        end
    end
    assertTrue(storedDisenchant ~= nil, "award-reason dropdown add persists contextual identity")
    assertEq(storedDisenchant.text, "Disenchant", "award-reason text stays the raw RC label")
    assertEq(storedDisenchant.responseId, 5, "award-reason responseId stays sort-400")
    assertTrue(storedDisenchant.isAwardReason, "award-reason flag stays set")
    assertEq(storedDisenchant.typeCode, nil, "award-reason storage does not invent a typeCode")
    local disenchantRow = findRowById(bisList.getItems(), "ctx:awardReason|5|1")
    assertTrue(disenchantRow ~= nil and disenchantRow.canRemove, "award-reason BiS row is visible and removable")
    assertEq(disenchantRow.text, "Disenchant", "award-reason row shows the raw reason text")

    addFromRc.set("ctx:default|5|0")
    local beforeFiltered = #settingsProfile:GetRCLootCouncilIntegrationConfig().bisResponses
    uiMessages = {}
    uiRefresh = 0
    addFromRc.onIconClick(uiCtx)
    assertEq(uiRefresh, 1, "rejecting a filtered selection still refreshes the page")
    assertEq(#settingsProfile:GetRCLootCouncilIntegrationConfig().bisResponses, beforeFiltered, "a filtered selection is not stored")
    assertEq(settingsPanel.__sfBisResponseSelected, nil, "clicking add clears a filtered selection")
    assertEq(uiMessages[#uiMessages], "That RC response is no longer available.", "filtered selection reports that it is unavailable")
    local storedCtxText = false
    for _, entry in ipairs(settingsProfile:GetRCLootCouncilIntegrationConfig().bisResponses) do
        if type(entry.text) == "string" and string.find(entry.text, "ctx:", 1, true) then
            storedCtxText = true
        end
    end
    assertFalse(storedCtxText, "a filtered selection is not stored as a text-only ctx key")

    addFromRc.set("ctx:default|10|0")
    assertTrue(addFromRc.iconEnabled(), "a stored selection enables the plus button before the dropdown rebuilds")
    addFromRc.options()
    assertEq(settingsPanel.__sfBisResponseSelected, nil, "rebuilding the dropdown clears a response the filters removed")
    assertFalse(addFromRc.iconEnabled(), "the plus button disables after that selection is cleared")
    addFromRc.set(weaponNeedValue)
    addFromRc.options()
    assertEq(settingsPanel.__sfBisResponseSelected, weaponNeedValue, "rebuilding the dropdown keeps a response that is still offered")

    uiRefresh = 0
    bisList.onRemove(uiCtx, greedRow)
    assertEq(uiRefresh, 1, "removing a BiS response refreshes the settings page")
    assertEq(findRowByText(bisList.getItems(), "Greed"), nil, "removed BiS response disappears immediately")
    assertEq(findRowById(bisList.getItems(), "text:need").text, "Need", "removing one response leaves the text-only entry")
    assertEq(findRowById(bisList.getItems(), "ctx:default|1|0").text, "Need", "removing one response leaves the other Need context")
    assertEq(findRowById(bisList.getItems(), "ctx:WEAPON|1|0").text, "Need", "removing one response leaves the weapon Need")

    local beforeOffspec = #listItem.getItems()
    assertTrue(settingsProfile:AddRCLootCouncilAllowedResponse("Offspec"), "admin can add another allowed type")
    local offspecRow = findRowByText(listItem.getItems(), "Offspec")
    assertTrue(offspecRow ~= nil and offspecRow.canRemove, "allowed award type is visible and removable")
    assertEq(offspecRow.id, "Offspec", "allowed award type id is the stored text")
    assertEq(#listItem.getItems(), beforeOffspec + 1, "allowed award type add appends one visible row")
    uiRefresh = 0
    listItem.onRemove(uiCtx, offspecRow)
    assertEq(uiRefresh, 1, "removing an allowed award type refreshes the settings page")
    assertEq(findRowByText(listItem.getItems(), "Offspec"), nil, "removed allowed award type disappears immediately")
    assertTrue(findRowByText(listItem.getItems(), "Need") ~= nil, "removing one allowed type leaves the other")

    _G.RCLootCouncil = previousRc
end
testRcSettingsControlContract()
testRcSettingsControlContract = nil

assertTrue(capturedDef.isAdmin(), "admin user evaluates as admin for the renderer")

local Imp = SF.LootHelperImpersonation
assertTrue(Imp and Imp.Enable, "impersonation helper is available")
assertTrue(Imp:Enable(), "Preview non-admin can be enabled for the selected profile")
assertFalse(capturedDef.isAdmin(), "Preview non-admin evaluates as non-admin for the renderer")
assertFalse(settingsProfile:AddRCLootCouncilAllowedResponse("Want"), "Preview non-admin cannot add allowed types")
assertFalse(settingsProfile:RemoveRCLootCouncilAllowedResponse("Need"), "Preview non-admin cannot remove allowed types")
local previewMessages = {}
local previewCtx = {
    section = {
        ClearMessage = function() end,
        SetMessage = function(_, text, _kind)
            previewMessages[#previewMessages + 1] = tostring(text)
        end,
    },
    pageBuilder = { Refresh = function() end },
}
local previewEdit = { text = "", SetText = function(self, value) self.text = value end }
addItem.onSubmit(previewCtx, "Want", previewEdit)
assertEq(#settingsProfile:GetRCLootCouncilIntegrationConfig().allowedResponses, 1, "add control cannot mutate while previewing")
listItem.onRemove(previewCtx, { id = "Need" })
assertEq(settingsProfile:GetRCLootCouncilIntegrationConfig().allowedResponses[1], "Need", "remove control cannot mutate while previewing")
assertTrue(Imp:Disable("rc-settings-preview"), "Preview non-admin can be disabled")
assertTrue(capturedDef.isAdmin(), "disabling Preview restores renderer admin")

local nonAdminProfile = makeProfileOwnedBy("RC Non-Admin", "OtherOwner-Garona")
selectProfile(nonAdminProfile)
assertFalse(nonAdminProfile:IsCurrentUserAdmin(), "real non-admin is not a profile admin")
assertFalse(capturedDef.isAdmin(), "real non-admin evaluates as non-admin for the renderer")
assertFalse(nonAdminProfile:AddRCLootCouncilAllowedResponse("Need"), "real non-admin cannot add allowed types")
assertFalse(nonAdminProfile:RemoveRCLootCouncilAllowedResponse("Need"), "real non-admin cannot remove allowed types")

loadModule("SpectrumFederation/modules/UI/Settings/Control/Controls.lua")
local greyRow = {
    shown = true,
    alpha = 1,
    IsShown = function(self) return self.shown end,
    SetShown = function(self, shown) self.shown = shown and true or false end,
    SetAlpha = function(self, alpha) self.alpha = alpha end,
}
local greySection = {
    __sfAdminPredicate = function()
        return capturedDef.isAdmin()
    end,
}
SF.SettingsUI.Controls:_ApplyRowState(greyRow, greySection, { adminOnly = true })
assertEq(greyRow.alpha, 0.45, "non-admin adminOnly controls use the generic grey alpha")
selectProfile(settingsProfile)
SF.SettingsUI.Controls:_ApplyRowState(greyRow, greySection, { adminOnly = true })
assertEq(greyRow.alpha, 1, "admin adminOnly controls stay fully opaque")

resetEnv()
sessionA = makeProfile("Session A Settings UX")
selectedB = makeProfileOwnedBy("Selected B Settings UX", "OtherOwner-Garona")
addMember(sessionA, WINNER)
startSessionOn(sessionA)
selectProfile(selectedB)
local sessionPanel = {}
registeredPages[1].Build(registeredPages[1], sessionPanel)
assertEq(Integration.GetSettingsProfile(), sessionA, "Settings still follow the session profile while a session is active")
assertTrue(capturedDef.isAdmin(), "renderer admin follows the session profile, not the selected profile")
assertTrue(sessionA:SetRCLootCouncilRecordAwards(false), "session-profile admin can still mutate A from Settings")
assertTrue(selectedB:GetRCLootCouncilIntegrationConfig().recordAwards, "session Settings mutation does not write selected B")
assertFalse(sessionA:GetRCLootCouncilIntegrationConfig().recordAwards, "session Settings mutation writes A")
local recordAwardsDuringSession = findItem(findSection(capturedDef, "recording"), "Record RC Loot Council Awards in Loot Logs")
recordAwardsDuringSession.set(true)
assertTrue(sessionA:GetRCLootCouncilIntegrationConfig().recordAwards, "page set() writes the session profile")
assertTrue(selectedB:GetRCLootCouncilIntegrationConfig().recordAwards, "selected B keeps its own record-awards default")
Sync.state.active = false
assertEq(Integration.GetSettingsProfile(), selectedB, "Settings use the selected profile when no session is active")
assertFalse(capturedDef.isAdmin(), "renderer admin follows the selected profile outside a session")

-- RCLC award-reason identity follows history sort-400, not array index or typeCode
resetEnv()
_G.RCLootCouncil = {
    Getdb = function()
        return {
            profile = {
                responses = {
                    default = {
                        [1] = { text = "Need" },
                    },
                    WEAPON = {
                        [1] = { text = "Need" },
                    },
                },
                awardReasons = {
                    { text = "Bank", sort = 401, log = true },
                    { text = "Disenchant", sort = 405, log = true },
                },
            },
        }
    end,
}
assertEq(Integration.AwardReasonHistoryResponseId({ sort = 405 }), 5, "history responseID is sort-400")
local rcOptions = Integration.GetRCResponseOptions()
local sawDefaultNeed, sawWeaponNeed, sawBank, sawDisenchant = false, false, false, false
local disenchantOption
for i = 1, #rcOptions do
    local opt = rcOptions[i]
    if opt.isAwardReason then
        assertTrue(opt.typeCode == nil, "award-reason option does not invent typeCode awardReason")
        if opt.responseId == 1 and opt.textLabel == "Bank" then
            sawBank = true
        end
        if opt.responseId == 5 and opt.textLabel == "Disenchant" then
            sawDisenchant = true
            disenchantOption = opt
        end
        assertFalse(opt.responseId == 2 and opt.textLabel == "Disenchant", "array index is not the persisted award-reason id")
    else
        if opt.typeCode == "default" and opt.responseId == 1 then
            sawDefaultNeed = true
        end
        if opt.typeCode == "WEAPON" and opt.responseId == 1 then
            sawWeaponNeed = true
        end
    end
end
assertTrue(sawDefaultNeed, "normal default Need is enumerated")
assertTrue(sawWeaponNeed, "same responseId exists in a second typeCode")
assertTrue(sawBank, "default-shaped award reason uses sort-400")
assertTrue(sawDisenchant, "reordered award reason uses sort-400 rather than ipairs index")

local awardProfile = makeProfile("AwardReasonBis")
addMember(awardProfile, WINNER)
setActive(awardProfile)
assertTrue(awardProfile:AddRCLootCouncilBisResponse({
    text = disenchantOption.textLabel,
    responseId = disenchantOption.responseId,
    isAwardReason = true,
}), "configure the real RCLC award reason")
assertTrue(awardProfile:IsBisQualifyingResponse("Disenchant", {
    typeCode = "default",
    responseId = 5,
    isAwardReason = true,
}), "real-shaped award-reason history qualifies")
assertTrue(awardProfile:IsBisQualifyingResponse("Disenchant", {
    typeCode = "WEAPON",
    responseId = 5,
    isAwardReason = true,
}), "award reason still matches when the item typeCode differs")
assertFalse(awardProfile:IsBisQualifyingResponse("Need", {
    typeCode = "default",
    responseId = 5,
    isAwardReason = false,
}), "non-award response with the same numeric id does not match")
_G.RCLootCouncil = nil

-- ---------------------------------------------------------------------------
-- RC config trust boundary and coordinator-serialized convergence
-- ---------------------------------------------------------------------------
local function cloneProfileAs(name, source)
    local copy = makeProfile(name)
    copy._profileId = source:GetProfileId()
    assertTrue((select(1, copy:ImportSnapshot(source:ExportSnapshot()))), name .. " imports source snapshot")
    return copy
end

local function withLocalProfile(profile, fn)
    local id = profile:GetProfileId()
    local previous = SF.lootHelperDB.profiles[id]
    SF.lootHelperDB.profiles[id] = profile
    Sync.state.profileId = id
    fn()
    SF.lootHelperDB.profiles[id] = previous
end

local function cfgEqual(a, b)
    if a.recordAwards ~= b.recordAwards then return false end
    if a.recordAllAwardTypes ~= b.recordAllAwardTypes then return false end
    if #a.allowedResponses ~= #b.allowedResponses then return false end
    for i = 1, #a.allowedResponses do
        if a.allowedResponses[i] ~= b.allowedResponses[i] then return false end
    end
    if #a.bisResponses ~= #b.bisResponses then return false end
    for i = 1, #a.bisResponses do
        if a.bisResponses[i].key ~= b.bisResponses[i].key then return false end
    end
    return true
end

resetEnv()
local ADMIN_A = "AdminA-Garona"
local ADMIN_B = "AdminB-Garona"
local coord = makeProfile("RC Trust Coord")
addMember(coord, WINNER)
addMember(coord, ADMIN_A)
addMember(coord, ADMIN_B)
assertTrue(coord:AddAdminMemberId(ADMIN_A, { skipPermission = true, skipBroadcast = true }), "Admin A is a legitimate admin")
assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B is a legitimate admin")
setActive(coord)
startSessionOn(coord)
assertTrue(coord:AddRCLootCouncilBisResponse({
    text = "Need",
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "shared starting BiS response")
local startingOwner = coord:GetOwnerId()
local startingAdmins = {}
for i, admin in ipairs(coord:GetAdminUsers() or {}) do
    startingAdmins[i] = admin
end
local startingLootMode = coord:GetLootMode()
local startingPot = coord:GetRewardPotConfig()
local startingRaid = coord:GetRaidCheckConfig()
local startingMemberCount = #(coord._members or {})
local startingLogCount = #(coord:GetLootLogs() or {})
local startingFp
local firstLog = coord:GetLootLogs()[1]
if firstLog and firstLog.GetFingerprint then
    startingFp = firstLog:GetFingerprint()
end
local startingEquip = coord._raidCheckEquipmentSnapshots

local poisoned = coord:ExportSnapshot()
poisoned.meta._owner = ADMIN_B
poisoned.adminUsers = { ADMIN_B }
poisoned.members = {}
poisoned.lootMode = "reward_pot"
poisoned.rewardPot = { startingPotCopper = 999999, deductionType = "percent", deductionValue = 50 }
poisoned.raidCheck = coord:GetRaidCheckConfig()
poisoned.raidCheck = {
    enableWhispersPreRaid = true,
    enableWhispersRaid = true,
    enableWhispersRaidPrepared = true,
    pointsAwardPerRaidCheck = 999,
    slots = poisoned.raidCheck and poisoned.raidCheck.slots or {},
}
poisoned.equipmentSnapshots = {
    [WINNER] = { capturedAt = 1, averageItemLevel = 999, slotsByInventory = {} },
}
if type(poisoned.lootLogs) == "table" and poisoned.lootLogs[1] then
    poisoned.lootLogs[1]._fingerprint = "deadbeef-forged"
end

Sync:HandleProfileSnapshot(ADMIN_B, {
    sessionId = Sync.state.sessionId,
    profileId = coord:GetProfileId(),
    snapshot = poisoned,
    reason = "rc-integration",
})
assertEq(coord:GetOwnerId(), startingOwner, "ordinary admin PROFILE_SNAPSHOT cannot steal owner")
assertEq(#(coord:GetAdminUsers() or {}), #startingAdmins, "ordinary admin PROFILE_SNAPSHOT cannot replace admins")
assertEq(coord:GetLootMode(), startingLootMode, "ordinary admin PROFILE_SNAPSHOT cannot change loot mode")
assertEq(coord:GetRewardPotConfig().startingPotCopper, startingPot.startingPotCopper, "ordinary admin PROFILE_SNAPSHOT cannot change Reward Pot")
assertEq(coord:GetRaidCheckConfig().pointsAwardPerRaidCheck, startingRaid.pointsAwardPerRaidCheck, "ordinary admin PROFILE_SNAPSHOT cannot change Raid Check")
assertEq(#(coord._members or {}), startingMemberCount, "ordinary admin PROFILE_SNAPSHOT cannot replace members")
assertEq(#(coord:GetLootLogs() or {}), startingLogCount, "ordinary admin PROFILE_SNAPSHOT cannot replace logs")
if startingFp then
    assertEq(coord:GetLootLogs()[1]:GetFingerprint(), startingFp, "ordinary admin PROFILE_SNAPSHOT cannot rewrite fingerprints")
end
assertTrue(coord._raidCheckEquipmentSnapshots == startingEquip or not next(coord._raidCheckEquipmentSnapshots or {}), "ordinary admin PROFILE_SNAPSHOT cannot install equipment snapshots")

local capturedReq = {}
SF.LootHelperComm = {
    Send = function(_, channel, msgType, payload, dist, target)
        capturedReq[#capturedReq + 1] = {
            channel = channel,
            msgType = msgType,
            payload = payload,
            dist = dist,
            target = target,
        }
    end,
}

local adminCfg = {
    recordAwards = true,
    recordAllAwardTypes = false,
    allowedResponses = { "Need" },
    bisResponses = {
        { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false, key = "default:1" },
    },
}
Sync:HandleRCConfigRequest(ADMIN_B, {
    sessionId = Sync.state.sessionId,
    profileId = coord:GetProfileId(),
    rcLootCouncilIntegration = adminCfg,
    snapshot = poisoned,
    meta = { _owner = ADMIN_B },
    adminUsers = { ADMIN_B },
    lootLogs = poisoned.lootLogs,
})
assertEq(coord:GetOwnerId(), startingOwner, "RC_CONFIG_REQ cannot become canonical owner")
assertEq(#(coord:GetAdminUsers() or {}), #startingAdmins, "RC_CONFIG_REQ cannot replace admins")
assertEq(coord:GetLootMode(), startingLootMode, "RC_CONFIG_REQ cannot change loot mode")
assertEq(coord:GetRewardPotConfig().startingPotCopper, startingPot.startingPotCopper, "RC_CONFIG_REQ cannot change Reward Pot")
assertEq(coord:GetRaidCheckConfig().pointsAwardPerRaidCheck, startingRaid.pointsAwardPerRaidCheck, "RC_CONFIG_REQ cannot change Raid Check")
assertEq(#(coord._members or {}), startingMemberCount, "RC_CONFIG_REQ cannot replace members")
assertEq(#(coord:GetLootLogs() or {}), startingLogCount, "RC_CONFIG_REQ cannot replace logs")
local afterCfg = coord:GetRCLootCouncilIntegrationConfig()
assertFalse(afterCfg.recordAllAwardTypes, "RC_CONFIG_REQ still applies RC settings")
assertEq(afterCfg.allowedResponses[1], "Need", "RC_CONFIG_REQ applied allowed responses")
assertTrue(#capturedReq >= 1 and capturedReq[#capturedReq].msgType == Sync.MSG.RC_CONFIG_SET, "coordinator broadcasts RC_CONFIG_SET")
assertTrue(capturedReq[#capturedReq].payload.snapshot == nil, "authoritative SET has no snapshot")

Sync:HandleRCConfigSet(ADMIN_B, {
    sessionId = Sync.state.sessionId,
    profileId = coord:GetProfileId(),
    coordinator = ADMIN_B,
    seq = 99,
    rcLootCouncilIntegration = {
        recordAwards = false,
        recordAllAwardTypes = true,
        allowedResponses = {},
        bisResponses = {},
    },
    snapshot = poisoned,
})
assertTrue(coord:GetRCLootCouncilIntegrationConfig().recordAwards, "non-coordinator RC_CONFIG_SET is ignored")
assertEq(coord:GetOwnerId(), startingOwner, "spoofed RC_CONFIG_SET cannot steal owner")

-- Non-coordinator admin publishes RC_CONFIG_REQ, not a full snapshot
resetEnv()
local follower = makeProfile("RC Follower")
addMember(follower, WINNER)
setActive(follower)
startSessionOn(follower)
Sync.state.isCoordinator = false
Sync.state.coordinator = "Coord-Garona"
capturedReq = {}
SF.LootHelperComm = {
    Send = function(_, channel, msgType, payload, dist, target)
        capturedReq[#capturedReq + 1] = {
            channel = channel,
            msgType = msgType,
            payload = payload,
            dist = dist,
            target = target,
        }
    end,
}
assertTrue(follower:SetRCLootCouncilRecordAllAwardTypes(false), "follower can propose RC settings")
assertTrue(follower:GetRCLootCouncilIntegrationConfig().recordAllAwardTypes, "unaccepted follower proposal is not locally authoritative")
assertEq(capturedReq[1].msgType, Sync.MSG.RC_CONFIG_REQ, "non-coordinator proposes RC_CONFIG_REQ")
assertEq(capturedReq[1].target, "Coord-Garona", "REQ is whispered to the coordinator")
assertTrue(capturedReq[1].payload.snapshot == nil, "REQ does not include a full snapshot")
assertTrue(capturedReq[1].payload.rcLootCouncilIntegration ~= nil, "REQ carries RC config only")
assertFalse(capturedReq[1].payload.rcLootCouncilIntegration.recordAllAwardTypes, "REQ carries the unaccepted proposal")
local pendingFollower = follower:GetProposedRCLootCouncilIntegrationConfig()
assertTrue(pendingFollower ~= nil, "follower keeps a pending proposal until SET")
assertFalse(pendingFollower.recordAllAwardTypes, "pending proposal has record-all=false")

-- Concurrent A/B edits: opposite SET delivery still converges
resetEnv()
local shared = makeProfile("RC Concurrent")
addMember(shared, WINNER)
addMember(shared, ADMIN_A)
addMember(shared, ADMIN_B)
assertTrue(shared:AddAdminMemberId(ADMIN_A, { skipPermission = true, skipBroadcast = true }), "Admin A joined concurrent profile")
assertTrue(shared:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B joined concurrent profile")
assertTrue(shared:AddRCLootCouncilBisResponse({
    text = "Need",
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "shared starting Need BiS")
setActive(shared)
startSessionOn(shared)
local peerC = cloneProfileAs("PeerC", shared)
local peerD = cloneProfileAs("PeerD", shared)
capturedReq = {}
SF.LootHelperComm = {
    Send = function(_, channel, msgType, payload, dist, target)
        capturedReq[#capturedReq + 1] = {
            channel = channel,
            msgType = msgType,
            payload = payload,
            dist = dist,
            target = target,
        }
    end,
}
local cfgA = {
    recordAwards = true,
    recordAllAwardTypes = false,
    allowedResponses = { "Need" },
    bisResponses = {
        { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
    },
}
local cfgB = {
    recordAwards = true,
    recordAllAwardTypes = true,
    allowedResponses = {},
    bisResponses = {
        { text = "Greed", typeCode = "default", responseId = 2, isAwardReason = false },
    },
}
Sync:HandleRCConfigRequest(ADMIN_A, {
    sessionId = Sync.state.sessionId,
    profileId = shared:GetProfileId(),
    rcLootCouncilIntegration = cfgA,
})
Sync:HandleRCConfigRequest(ADMIN_B, {
    sessionId = Sync.state.sessionId,
    profileId = shared:GetProfileId(),
    rcLootCouncilIntegration = cfgB,
})
local sets = {}
for i = 1, #capturedReq do
    if capturedReq[i].msgType == Sync.MSG.RC_CONFIG_SET then
        sets[#sets + 1] = capturedReq[i].payload
    end
end
assertEq(#sets, 2, "coordinator published two authoritative SETs")
assertTrue(sets[1].seq < sets[2].seq, "coordinator seq is monotonic")

local function applySets(profile, order)
    local previousPlayer = PLAYER
    PLAYER = "Peer-Garona"
    withLocalProfile(profile, function()
        for i = 1, #order do
            Sync:HandleRCConfigSet("Tester-Garona", order[i])
        end
    end)
    PLAYER = previousPlayer
end
applySets(peerC, { sets[1], sets[2] })
applySets(peerD, { sets[2], sets[1] })
local coordCfg = shared:GetRCLootCouncilIntegrationConfig()
local cCfg = peerC:GetRCLootCouncilIntegrationConfig()
local dCfg = peerD:GetRCLootCouncilIntegrationConfig()
assertTrue(cfgEqual(coordCfg, cCfg), "peer C matches coordinator")
assertTrue(cfgEqual(coordCfg, dCfg), "peer D matches coordinator despite reversed delivery")
assertTrue(coordCfg.recordAllAwardTypes, "later coordinator-accepted config is B")
assertEq(coordCfg.bisResponses[1].responseId, 2, "converged BiS list is Admin B's Greed")
assertEq(peerC._rcConfigSeq, sets[2].seq, "peer C stored the highest seq")
assertEq(peerD._rcConfigSeq, sets[2].seq, "peer D stored the highest seq")

local greedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
    id = "1700000911-1",
    response = "Greed",
    responseID = 2,
}))
assertTrue(shared:TryAddRCLootCouncilAward(greedCanon), "coordinator records the converged Greed award")
assertTrue(peerC:TryAddRCLootCouncilAward(greedCanon), "peer C records the same award")
assertTrue(peerD:TryAddRCLootCouncilAward(greedCanon), "peer D records the same award")
local function awardOutcome(profile)
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
        if data and data.awardKey == greedCanon.awardKey then
            return data.outcome, data.qualified
        end
    end
end
local o1, q1 = awardOutcome(shared)
local o2, q2 = awardOutcome(peerC)
local o3, q3 = awardOutcome(peerD)
assertEq(q1, true, "coordinator qualifies Greed after convergence")
assertEq(q2, q1, "peer C matches coordinator qualification")
assertEq(q3, q1, "peer D matches coordinator qualification")
assertEq(o2, o1, "peer C matches coordinator outcome")
assertEq(o3, o1, "peer D matches coordinator outcome")
SF.LootHelperComm = nil

resetEnv()
local seqGuard = makeProfile("SeqGuard")
addMember(seqGuard, WINNER)
assertTrue(seqGuard:ApplyRCLootCouncilIntegrationConfig({
    recordAwards = true,
    recordAllAwardTypes = true,
    allowedResponses = {},
    bisResponses = {
        { text = "Greed", typeCode = "default", responseId = 2, isAwardReason = false },
    },
}, { skipPermission = true, skipSync = true }), "seed newer RC config")
seqGuard._rcConfigSeq = 2
local staleSnap = seqGuard:ExportSnapshot()
staleSnap.rcConfigSeq = 1
staleSnap.rcLootCouncilIntegration = {
    recordAwards = true,
    recordAllAwardTypes = false,
    allowedResponses = { "Need" },
    bisResponses = {
        { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
    },
}
assertTrue((select(1, seqGuard:ImportSnapshot(staleSnap))), "stale trusted snapshot still imports")
assertEq(seqGuard._rcConfigSeq, 2, "stale snapshot cannot lower rcConfigSeq")
assertTrue(seqGuard:IsBisQualifyingResponse("Greed", {
    typeCode = "default",
    responseId = 2,
    isAwardReason = false,
}), "stale snapshot cannot regress bisResponses")
assertFalse(seqGuard:IsBisQualifyingResponse("Need", {
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "stale snapshot cannot replace the newer BiS list")
staleSnap.rcConfigSeq = 3
assertTrue((select(1, seqGuard:ImportSnapshot(staleSnap))), "newer snapshot seq is accepted")
assertEq(seqGuard._rcConfigSeq, 3, "newer snapshot advances rcConfigSeq")
assertTrue(seqGuard:IsBisQualifyingResponse("Need", {
    typeCode = "default",
    responseId = 1,
    isAwardReason = false,
}), "newer snapshot may update RC config")

local function testAcceptedVsPendingAndTakeover()
    local function captureComm()
        local captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
            end,
        }
        return captured
    end

    local function lastOfType(captured, msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    local function greedHistory(historyId)
        return historyTable({
            id = historyId,
            response = "Greed",
            responseID = 2,
            isAwardReason = false,
        })
    end

    local function awardOutcome(profile, awardKey)
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
            if data and data.awardKey == awardKey then
                return data.outcome, data.qualified
            end
        end
    end

    local function seedNeedOnlyConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "seed accepted Need-only RC config")
    end

    -- Award after local proposal, before coordinator acceptance
    resetEnv()
    local previousPlayer = PLAYER
    local adminA = makeProfile("RC Pre-SET A")
    addMember(adminA, WINNER)
    addMember(adminA, ADMIN_B)
    assertTrue(adminA:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B can propose from a follower client")
    seedNeedOnlyConfig(adminA)
    setActive(adminA)
    startSessionOn(adminA)
    adminA._rcConfigSeq = 4
    adminA._rcConfigEpoch = Sync.state.coordEpoch
    Sync.state.rcConfigSeq = 4
    local adminB = cloneProfileAs("RC Pre-SET B", adminA)
    assertEq(adminB._rcConfigSeq, 4, "both clients start at accepted seq 4")
    assertFalse(adminA:IsBisQualifyingResponse("Greed", greedMeta()), "Admin A does not treat Greed as BiS")
    assertFalse(adminB:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B starts without Greed as BiS")

    local captured = captureComm()
    PLAYER = ADMIN_B
    Sync.state.isCoordinator = false
    Sync.state.coordinator = previousPlayer
    SF.lootHelperDB.profiles[adminB:GetProfileId()] = adminB
    assertTrue(adminB:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "non-coordinator can send an RC_CONFIG_REQ proposal")
    local req = lastOfType(captured, Sync.MSG.RC_CONFIG_REQ)
    assertTrue(req ~= nil, "Admin B sent RC_CONFIG_REQ")
    assertTrue(req.payload.rcLootCouncilIntegration ~= nil, "REQ carries the proposal")
    local proposed = adminB:GetProposedRCLootCouncilIntegrationConfig()
    assertTrue(proposed ~= nil, "Admin B stores a pending proposal")
    assertEq(proposed.bisResponses[#proposed.bisResponses].responseId, 2, "pending proposal adds Greed as BiS")
    assertFalse(adminB:IsBisQualifyingResponse("Greed", greedMeta()), "pending Greed BiS is not accepted yet")
    assertEq(adminB._rcConfigSeq, 4, "proposal does not advance accepted seq")

    local preSetCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, greedHistory("1700003000-pre"))
    PLAYER = previousPlayer
    SF.lootHelperDB.profiles[adminA:GetProfileId()] = adminA
    Sync.state.isCoordinator = true
    Sync.state.coordinator = previousPlayer
    assertEq(select(2, adminA:TryAddRCLootCouncilAward(preSetCanon)), "filtered", "coordinator still filters Greed before accepting the REQ")
    PLAYER = ADMIN_B
    assertEq(select(2, adminB:TryAddRCLootCouncilAward(preSetCanon)), "filtered", "proposer still filters Greed before RC_CONFIG_SET")
    assertEq(countRCLogs(adminA), 0, "coordinator did not freeze a pre-SET Greed award")
    assertEq(countRCLogs(adminB), 0, "proposer did not freeze a pre-SET Greed award")
    assertEq(awardOutcome(adminA, preSetCanon.awardKey), nil, "coordinator wrote no pre-SET BIS_OUTCOME")
    assertEq(awardOutcome(adminB, preSetCanon.awardKey), nil, "proposer wrote no pre-SET BIS_OUTCOME")

    -- Failed RC_CONFIG_REQ send discards the proposal
    resetEnv()
    previousPlayer = PLAYER
    local failProfile = makeProfile("RC REQ Fail")
    addMember(failProfile, WINNER)
    seedNeedOnlyConfig(failProfile)
    setActive(failProfile)
    startSessionOn(failProfile)
    failProfile._rcConfigSeq = 5
    Sync.state.rcConfigSeq = 5
    Sync.state.isCoordinator = false
    Sync.state.coordinator = "Coord-Garona"
    SF.LootHelperComm = {
        Send = function()
            return false
        end,
    }
    local okFail, failErr = failProfile:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    })
    assertFalse(okFail, "failed REQ send does not report success")
    assertEq(failErr, "send failed", "failed REQ send surfaces the send error")
    assertTrue(failProfile:GetProposedRCLootCouncilIntegrationConfig() == nil, "failed REQ send discards pending proposal")
    assertFalse(failProfile:IsBisQualifyingResponse("Greed", greedMeta()), "failed REQ cannot make Greed BiS-authoritative")
    assertTrue(failProfile:GetRCLootCouncilIntegrationConfig().recordAllAwardTypes == false, "accepted config is unchanged after REQ failure")

    -- Helper snapshot while a proposal is pending exports accepted config only
    resetEnv()
    previousPlayer = PLAYER
    local helper = makeProfile("RC Helper Pending")
    addMember(helper, WINNER)
    addMember(helper, ADMIN_B)
    assertTrue(helper:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "helper is an admin")
    seedNeedOnlyConfig(helper)
    setActive(helper)
    startSessionOn(helper)
    helper._rcConfigSeq = 6
    helper._rcConfigEpoch = Sync.state.coordEpoch
    Sync.state.rcConfigSeq = 6
    captured = captureComm()
    PLAYER = ADMIN_B
    Sync.state.isCoordinator = false
    Sync.state.coordinator = "Coord-Garona"
    assertTrue(helper:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "helper can propose Greed BiS")
    assertEq(helper._rcConfigSeq, 6, "helper accepted seq stays at 6")
    local pendingSnap = helper:ExportSnapshot()
    assertEq(pendingSnap.rcConfigSeq, 6, "helper snapshot keeps accepted seq 6")
    assertEq(pendingSnap.rcConfigEpoch, helper._rcConfigEpoch, "helper snapshot keeps accepted epoch")
    assertEq(#pendingSnap.rcLootCouncilIntegration.bisResponses, 1, "helper snapshot does not export the pending BiS list")
    assertEq(pendingSnap.rcLootCouncilIntegration.bisResponses[1].responseId, 1, "helper snapshot still exports Need-only accepted config")
    local joiner = makeProfile("RC Joiner")
    joiner._profileId = helper:GetProfileId()
    assertTrue((select(1, joiner:ImportSnapshot(pendingSnap))), "joiner imports helper snapshot at equal seq")
    assertEq(joiner._rcConfigSeq, 6, "joiner stores accepted seq 6")
    assertFalse(joiner:IsBisQualifyingResponse("Greed", greedMeta()), "equal-seq helper snapshot cannot install the unaccepted proposal")
    assertTrue(joiner:IsBisQualifyingResponse("Need", {
        typeCode = "default",
        responseId = 1,
        isAwardReason = false,
    }), "joiner keeps the last accepted Need BiS")

    -- Proposal accepted via SET, then a subsequent award uses the new config
    PLAYER = previousPlayer
    resetEnv()
    previousPlayer = PLAYER
    adminA = makeProfile("RC Post-SET A")
    addMember(adminA, WINNER)
    addMember(adminA, ADMIN_B)
    assertTrue(adminA:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B may propose")
    seedNeedOnlyConfig(adminA)
    setActive(adminA)
    startSessionOn(adminA)
    adminA._rcConfigSeq = 7
    adminA._rcConfigEpoch = Sync.state.coordEpoch
    Sync.state.rcConfigSeq = 7
    adminB = cloneProfileAs("RC Post-SET B", adminA)
    captured = captureComm()
    PLAYER = ADMIN_B
    Sync.state.isCoordinator = false
    Sync.state.coordinator = previousPlayer
    SF.lootHelperDB.profiles[adminB:GetProfileId()] = adminB
    assertTrue(adminB:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "Admin B proposes Greed BiS")
    req = lastOfType(captured, Sync.MSG.RC_CONFIG_REQ)
    PLAYER = previousPlayer
    SF.lootHelperDB.profiles[adminA:GetProfileId()] = adminA
    Sync.state.isCoordinator = true
    Sync.state.coordinator = previousPlayer
    captured = captureComm()
    Sync:HandleRCConfigRequest(ADMIN_B, req.payload)
    local setMsg = lastOfType(captured, Sync.MSG.RC_CONFIG_SET)
    assertTrue(setMsg ~= nil, "coordinator accepts the REQ and publishes RC_CONFIG_SET")
    assertTrue(adminA:IsBisQualifyingResponse("Greed", greedMeta()), "coordinator accepted Greed as BiS")
    PLAYER = "Peer-Garona"
    withLocalProfile(adminB, function()
        Sync:HandleRCConfigSet(previousPlayer, setMsg.payload)
    end)
    PLAYER = previousPlayer
    assertTrue(adminB:IsBisQualifyingResponse("Greed", greedMeta()), "follower accepted Greed as BiS from SET")
    assertTrue(cfgEqual(adminA:GetRCLootCouncilIntegrationConfig(), adminB:GetRCLootCouncilIntegrationConfig()), "both accepted configs match after SET")
    assertTrue(adminB:GetProposedRCLootCouncilIntegrationConfig() == nil, "SET clears the follower proposal")
    local postSetCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, greedHistory("1700003001-post"))
    assertTrue(adminA:TryAddRCLootCouncilAward(postSetCanon), "coordinator records Greed after SET")
    assertTrue(adminB:TryAddRCLootCouncilAward(postSetCanon), "follower records Greed after SET")
    local postOutcomeA, postQualA = awardOutcome(adminA, postSetCanon.awardKey)
    local postOutcomeB, postQualB = awardOutcome(adminB, postSetCanon.awardKey)
    assertEq(postQualA, true, "coordinator qualifies Greed after SET")
    assertEq(postQualB, true, "follower qualifies Greed after SET")
    assertEq(postOutcomeB, postOutcomeA, "post-SET BIS_OUTCOME matches on both clients")

    -- Coordinator takeover with a stale RC seq must not reuse an ignored generation
    resetEnv()
    local COORD_C = PLAYER
    local ADMIN_D = "AdminD-Garona"
    local coordC = makeProfile("RC Takeover C")
    addMember(coordC, WINNER)
    addMember(coordC, ADMIN_D)
    assertTrue(coordC:AddAdminMemberId(ADMIN_D, { skipPermission = true, skipBroadcast = true }), "Admin D can take over")
    seedNeedOnlyConfig(coordC)
    setActive(coordC)
    startSessionOn(coordC)
    captured = captureComm()
    assertTrue(coordC:AddRCLootCouncilAllowedResponse("Offspec"), "coordinator C publishes SET seq N")
    local firstSet = lastOfType(captured, Sync.MSG.RC_CONFIG_SET)
    assertTrue(firstSet ~= nil, "coordinator C sent RC_CONFIG_SET")
    assertEq(firstSet.payload.seq, 1, "first SET is seq 1")
    local peer = cloneProfileAs("RC Takeover Peer", coordC)
    assertEq(peer._rcConfigSeq, 1, "peer accepted seq N")
    local staleD = cloneProfileAs("RC Takeover D", coordC)
    staleD._rcConfigSeq = 0
    staleD._rcConfigEpoch = 0
    seedNeedOnlyConfig(staleD)
    assertEq(staleD._rcConfigSeq, 0, "Admin D missed SET N and still has N-1")

    PLAYER = ADMIN_D
    SF.lootHelperDB.profiles[staleD:GetProfileId()] = staleD
    Sync.state.coordinator = COORD_C
    Sync.state.isCoordinator = false
    Sync.state.rcConfigSeq = 0
    local oldEpoch = tonumber(Sync.state.coordEpoch) or 0
    captured = captureComm()
    assertTrue(Sync:TakeoverSession(Sync.state.sessionId, staleD:GetProfileId(), "coord-offline"), "Admin D takes over through production TakeoverSession")
    assertTrue(Sync.state.isCoordinator, "Admin D is coordinator after takeover")
    assertTrue(Sync.state.coordEpoch > oldEpoch, "takeover bumps coordEpoch")
    assertTrue(lastOfType(captured, Sync.MSG.COORD_TAKEOVER) ~= nil, "takeover broadcasts COORD_TAKEOVER")
    assertTrue(lastOfType(captured, Sync.MSG.SES_REANNOUNCE) ~= nil, "takeover reannounces the session")
    assertEq(Sync.state.rcConfigSeq, 0, "new coordinator adopted its last accepted RC seq")
    captured = captureComm()
    assertTrue(staleD:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "new coordinator publishes RC config after takeover")
    local takeoverSet = lastOfType(captured, Sync.MSG.RC_CONFIG_SET)
    assertTrue(takeoverSet ~= nil, "new coordinator sent RC_CONFIG_SET")
    assertEq(takeoverSet.payload.seq, 1, "stale coordinator would reuse seq N")
    assertTrue(takeoverSet.payload.coordEpoch > oldEpoch, "new SET is tagged with the takeover epoch")
    assertTrue(takeoverSet.payload.coordEpoch > (tonumber(peer._rcConfigEpoch) or 0), "incoming epoch is newer than the peer's accepted epoch")

    PLAYER = "Peer-Garona"
    withLocalProfile(peer, function()
        Sync:HandleRCConfigSet(ADMIN_D, takeoverSet.payload)
    end)
    PLAYER = COORD_C
    assertTrue(peer:IsBisQualifyingResponse("Greed", greedMeta()), "peer accepts the new coordinator SET despite a colliding seq")
    assertEq(peer._rcConfigSeq, 1, "peer stores the reused seq under the new epoch")
    assertEq(peer._rcConfigEpoch, takeoverSet.payload.coordEpoch, "peer stores the takeover RC config epoch")
    assertTrue(staleD:IsBisQualifyingResponse("Greed", greedMeta()), "new coordinator's accepted config includes Greed")
end
testAcceptedVsPendingAndTakeover()

local function testExistingProfileReconnectCatchesUpRCConfig()
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local function captureComm()
        local captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
        return captured
    end

    local function lastOfType(captured, msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    function Sync:NewRequestId()
        return "REQ-RC-CATCHUP"
    end
    function Sync:GetPeer(nameRealm)
        self.state.peers = self.state.peers or {}
        local peer = self.state.peers[nameRealm]
        if not peer then
            peer = { name = nameRealm, inGroup = true }
            self.state.peers[nameRealm] = peer
        end
        peer.inGroup = true
        return peer
    end
    function Sync:_ApplySessionSafeModeFromPayload()
    end
    function Sync:EnsureHeartbeatMonitor()
        return false
    end
    function Sync:SetPeerSyncState()
    end
    function Sync:RegisterRequest(requestId, kind, target, meta)
        self.state.requests = self.state.requests or {}
        self.state.requests[requestId] = { id = requestId, kind = kind, target = target, meta = meta }
        if kind == "NEED_PROFILE" and SF.LootHelperComm then
            SF.LootHelperComm:Send("CONTROL", self.MSG.NEED_PROFILE, {
                sessionId = self.state.sessionId,
                profileId = self.state.profileId,
                requestId = requestId,
            }, "WHISPER", target, "NORMAL")
        end
        return true
    end

    local function settleSnapshot(coordProfile, follower, captured)
        assertTrue(lastOfType(captured, Sync.MSG.NEED_PROFILE) == nil, "RC catch-up does not request NEED_PROFILE")
        assertTrue(lastOfType(captured, Sync.MSG.PROFILE_SNAPSHOT) == nil, "RC catch-up does not require PROFILE_SNAPSHOT")
    end

    resetEnv()
    local coord = makeProfile("RC Reconnect Coord")
    addMember(coord, WINNER)
    addMember(coord, ADMIN_B)
    assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B shares the profile")
    assertTrue(coord:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = false,
        allowedResponses = { "Need" },
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "shared accepted config excludes Greed")
    setActive(coord)
    startSessionOn(coord)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 1
    coord._rcConfigSeq = 1
    coord._rcConfigEpoch = 1
    Sync.state.rcConfigSeq = 1
    local follower = cloneProfileAs("RC Reconnect B", coord)
    assertEq(follower._rcConfigSeq, 1, "Admin B starts at accepted seq 1")
    assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B starts without Greed as BiS")

    local captured = captureComm()
    assertTrue(coord:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "coordinator accepts Greed as BiS")
    local setMsg = lastOfType(captured, Sync.MSG.RC_CONFIG_SET)
    assertTrue(setMsg ~= nil, "coordinator published the next SET")
    assertTrue(coord:IsBisQualifyingResponse("Greed", greedMeta()), "coordinator accepted Greed")
    assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B missed the SET")
    assertEq(follower._rcConfigSeq, 1, "Admin B still has the previous accepted seq")

    captured = captureComm()
    Sync.state.isCoordinator = true
    Sync:BroadcastSessionHeartbeat()
    local heartbeat = lastOfType(captured, Sync.MSG.SES_HEARTBEAT)
    assertTrue(heartbeat ~= nil, "coordinator heartbeat was sent")
    Sync:ReannounceSession()
    local reannounce = lastOfType(captured, Sync.MSG.SES_REANNOUNCE)
    if not reannounce then
        reannounce = {
            payload = heartbeat.payload,
        }
    end

    PLAYER = ADMIN_B
    captured = captureComm()
    withLocalProfile(follower, function()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.isCoordinator = false
        Sync.state.coordEpoch = 1
        Sync.state._sentJoinStatusForSessionId = Sync.state.sessionId
        Sync.state._sentJoinStatusType = "HAVE_PROFILE"
        Sync.state._profileReqInFlight = nil
        Sync.state.heartbeat = { lastCatchupAt = nil }
        Sync:HandleSessionReannounce("Tester-Garona", reannounce.payload)
        Sync:SendJoinStatus()
    end)
    settleSnapshot(coord, follower, captured)
    assertTrue(follower:IsBisQualifyingResponse("Greed", greedMeta()), "reannounce/join catch-up applies coordinator-accepted Greed")
    assertEq(follower._rcConfigSeq, coord._rcConfigSeq, "follower accepted seq matches coordinator after join catch-up")

    resetEnv()
    coord = makeProfile("RC Heartbeat Catchup")
    addMember(coord, WINNER)
    addMember(coord, ADMIN_B)
    assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "heartbeat catch-up Admin B shares the profile")
    assertTrue(coord:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = false,
        allowedResponses = { "Need" },
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "heartbeat catch-up seeds Need-only config")
    setActive(coord)
    startSessionOn(coord)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 1
    coord._rcConfigSeq = 1
    coord._rcConfigEpoch = 1
    Sync.state.rcConfigSeq = 1
    follower = cloneProfileAs("RC Heartbeat B", coord)
    captured = captureComm()
    assertTrue(coord:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "heartbeat-path coordinator accepts Greed as BiS")
    captured = captureComm()
    Sync:BroadcastSessionHeartbeat()
    heartbeat = lastOfType(captured, Sync.MSG.SES_HEARTBEAT)
    assertTrue(heartbeat ~= nil, "heartbeat advertises session state")

    PLAYER = ADMIN_B
    captured = captureComm()
    withLocalProfile(follower, function()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.isCoordinator = false
        Sync.state.coordEpoch = 1
        Sync.state._sentJoinStatusForSessionId = Sync.state.sessionId
        Sync.state._sentJoinStatusType = "HAVE_PROFILE"
        Sync.state._profileReqInFlight = nil
        Sync.state.heartbeat = { lastCatchupAt = nil }
        Sync:HandleSessionHeartbeat("Tester-Garona", heartbeat.payload)
    end)
    settleSnapshot(coord, follower, captured)
    assertTrue(follower:IsBisQualifyingResponse("Greed", greedMeta()), "heartbeat catch-up applies coordinator-accepted Greed")
    assertTrue(follower:GetProposedRCLootCouncilIntegrationConfig() == nil, "catch-up writes accepted config, not a pending proposal")

    local greedCanon = SF.LootLog.BuildRCLootCouncilCanonical("Tester-Garona", WINNER, {
        lootWon = ITEM_LINK,
        response = "Greed",
        id = "1700000912-1",
        owner = WINNER,
        responseID = 2,
        isAwardReason = false,
    })
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[follower:GetProfileId()] = follower
    SF.lootHelperDB.activeProfileId = follower:GetProfileId()
    SF.lootHelperDB.activeProfile = follower
    assertTrue(follower:TryAddRCLootCouncilAward(greedCanon), "Admin B records a Greed award after catch-up")
    local followerOutcomes = 0
    local followerRc
    for _, log in ipairs(follower:GetLootLogs() or {}) do
        local data = log:GetEventData()
        if log:GetEventType() == "BIS_OUTCOME" and data and data.awardKey == greedCanon.awardKey then
            followerOutcomes = followerOutcomes + 1
        elseif log:GetEventType() == "RC_LOOT_COUNCIL" and data and data.awardKey == greedCanon.awardKey then
            followerRc = log
        end
    end
    assertEq(followerOutcomes, 0, "non-coordinator does not write the automatic BIS_OUTCOME")
    assertTrue(followerRc ~= nil, "Admin B stored the canonical RC award")
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    SF.lootHelperDB.activeProfileId = coord:GetProfileId()
    SF.lootHelperDB.activeProfile = coord
    Sync.state.isCoordinator = true
    Sync.state.coordinator = "Tester-Garona"
    local delivered = SF.LootLog.FromTable(followerRc:ToTable())
    assertTrue(coord:AddLootLog(delivered, { skipPermission = true, skipBroadcast = true }), "coordinator receives the RC award through sync")
    coord:_MaybeWriteAutomaticBisOutcome(delivered)
    local qualified
    local outcome
    local coordOutcomes = 0
    for _, log in ipairs(coord:GetLootLogs() or {}) do
        local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
        if data and data.awardKey == greedCanon.awardKey then
            qualified = data.qualified
            outcome = data.outcome
            coordOutcomes = coordOutcomes + 1
        end
    end
    assertEq(coordOutcomes, 1, "coordinator writes one automatic BIS_OUTCOME")
    assertEq(qualified, true, "Greed is qualified BiS after reconnect catch-up")
    assertTrue(outcome ~= "NOT_BIS", "caught-up Greed is not recorded as NOT_BIS")
    PLAYER = "Tester-Garona"

    resetEnv()
    local idle = makeProfile("RC Idle Reconnect")
    addMember(idle, WINNER)
    addMember(idle, ADMIN_B)
    assertTrue(idle:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "idle reconnect Admin B shares the profile")
    assertTrue(idle:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = false,
        allowedResponses = { "Need" },
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "idle reconnect has accepted Need-only config and no SET")
    setActive(idle)
    startSessionOn(idle)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 5
    idle._rcConfigSeq = 0
    idle._rcConfigEpoch = 0
    Sync.state.rcConfigSeq = 0
    local idleB = cloneProfileAs("RC Idle B", idle)
    captured = captureComm()
    Sync:BroadcastSessionHeartbeat()
    heartbeat = lastOfType(captured, Sync.MSG.SES_HEARTBEAT)
    assertTrue(heartbeat ~= nil, "idle reconnect heartbeat was sent")
    assertEq(heartbeat.payload.rcConfigSeq, 0, "no SET advertises accepted seq 0")
    assertEq(heartbeat.payload.rcConfigEpoch, 0, "no SET advertises accepted epoch 0, not live coordEpoch")
    assertEq(heartbeat.payload.coordEpoch, 5, "session coordEpoch remains 5")
    PLAYER = ADMIN_B
    captured = captureComm()
    withLocalProfile(idleB, function()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.isCoordinator = false
        Sync.state.coordEpoch = 5
        Sync.state._sentJoinStatusForSessionId = nil
        Sync.state._sentJoinStatusType = nil
        Sync.state._profileReqInFlight = nil
        Sync.state.heartbeat = { lastCatchupAt = nil }
        Sync:HandleSessionHeartbeat("Tester-Garona", heartbeat.payload)
        Sync:SendJoinStatus()
    end)
    assertTrue(lastOfType(captured, Sync.MSG.NEED_PROFILE) == nil, "matching RC generation does not request a snapshot")
    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testExistingProfileReconnectCatchesUpRCConfig()

local function testOutOfSessionRCConfigBecomesSessionAuthoritative()
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local function captureComm()
        local captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
        return captured
    end

    local function lastOfType(captured, msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    function Sync:_NextNonce(tag)
        return tostring(tag or "N") .. "-START"
    end
    function Sync:_ResetSessionSafeMode()
    end
    function Sync:_ResetLocalSafeMode()
    end
    function Sync:BeginAdminConvergence()
        self:BroadcastSessionStart()
    end
    function Sync:BroadcastSessionStart()
        local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
        if self._MintDirtySessionRCConfig then
            self:_MintDirtySessionRCConfig(profile)
        end
        if self._RefreshAdvertisedAuthorMax then
            self:_RefreshAdvertisedAuthorMax(self.state.profileId)
        end
        local payload = {
            sessionId = self.state.sessionId,
            profileId = self.state.profileId,
            coordinator = self.state.coordinator,
            coordEpoch = self.state.coordEpoch,
            authorMax = self.state.authorMax or {},
            authorWindowSummary = (self.ComputeAuthorWindowSummary and self:ComputeAuthorWindowSummary(self.state.profileId)) or {},
            helpers = {},
        }
        if self._AttachRCConfigGeneration then
            self:_AttachRCConfigGeneration(payload, self.state.profileId)
        end
        if self._RememberAdvertisedRCConfigGeneration then
            self:_RememberAdvertisedRCConfigGeneration(payload)
        end
        if SF.LootHelperComm and SF.LootHelperComm.Send then
            SF.LootHelperComm:Send("CONTROL", self.MSG.SES_START, payload, "RAID", nil, "ALERT")
        end
    end
    function Sync:NewRequestId()
        return "REQ-RC-SESSION-START"
    end
    function Sync:GetPeer(nameRealm)
        self.state.peers = self.state.peers or {}
        local peer = self.state.peers[nameRealm]
        if not peer then
            peer = { name = nameRealm, inGroup = true }
            self.state.peers[nameRealm] = peer
        end
        peer.inGroup = true
        return peer
    end
    function Sync:_ApplySessionSafeModeFromPayload()
    end
    function Sync:EnsureHeartbeatMonitor()
        return false
    end
    function Sync:SetPeerSyncState()
    end
    function Sync:RegisterRequest(requestId, kind, target, meta)
        self.state.requests = self.state.requests or {}
        self.state.requests[requestId] = { id = requestId, kind = kind, target = target, meta = meta }
        if kind == "NEED_PROFILE" and SF.LootHelperComm then
            SF.LootHelperComm:Send("CONTROL", self.MSG.NEED_PROFILE, {
                sessionId = self.state.sessionId,
                profileId = self.state.profileId,
                requestId = requestId,
            }, "WHISPER", target, "NORMAL")
        end
        return true
    end

    local function settleSnapshot(coordProfile, follower, captured)
        assertTrue(lastOfType(captured, Sync.MSG.NEED_PROFILE) == nil, "session-start RC catch-up does not request NEED_PROFILE")
        assertTrue(lastOfType(captured, Sync.MSG.PROFILE_SNAPSHOT) == nil, "session-start RC catch-up does not require PROFILE_SNAPSHOT")
    end

    local function joinFromStart(coordProfile, follower, startCaptured)
        local startMsg = lastOfType(startCaptured, Sync.MSG.SES_START)
        assertTrue(startMsg ~= nil, "StartSession announced SES_START")
        PLAYER = "Tester-Garona"
        Sync.state.active = true
        Sync.state.isCoordinator = true
        Sync.state.coordinator = PLAYER
        Sync.state.sessionId = startMsg.payload.sessionId
        Sync.state.profileId = startMsg.payload.profileId
        Sync.state.coordEpoch = startMsg.payload.coordEpoch
        local captured = captureComm()
        assertTrue(Sync:BroadcastSessionHeartbeat(), "coordinator heartbeat was sent")
        local heartbeat = lastOfType(captured, Sync.MSG.SES_HEARTBEAT)
        assertTrue(heartbeat ~= nil, "session heartbeat advertised RC generation")
        PLAYER = ADMIN_B
        captured = captureComm()
        withLocalProfile(follower, function()
            Sync.state.active = true
            Sync.state.sessionId = startMsg.payload.sessionId
            Sync.state.profileId = startMsg.payload.profileId
            Sync.state.coordinator = "Tester-Garona"
            Sync.state.coordEpoch = startMsg.payload.coordEpoch
            Sync.state.isCoordinator = false
            Sync.state._sentJoinStatusForSessionId = Sync.state.sessionId
            Sync.state._sentJoinStatusType = "HAVE_PROFILE"
            Sync.state._profileReqInFlight = nil
            Sync.state.heartbeat = { lastCatchupAt = nil }
            Sync:HandleSessionHeartbeat("Tester-Garona", heartbeat.payload)
            Sync:SendJoinStatus()
        end)
        PLAYER = "Tester-Garona"
        settleSnapshot(coordProfile, follower, captured)
        return captured
    end

    local function seedSharedNeedConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "shared accepted Need-only RC config")
    end

    -- Prior accepted generation, out-of-session Greed BiS, then StartSession.
    resetEnv()
    local clock = 100
    function Sync:_Now()
        return clock
    end
    local coord = makeProfile("RC Session Config Coord")
    addMember(coord, WINNER)
    addMember(coord, ADMIN_B)
    assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B shares the profile")
    seedSharedNeedConfig(coord)
    setActive(coord)
    startSessionOn(coord)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 100
    coord._rcConfigSeq = 4
    coord._rcConfigEpoch = 100
    Sync.state.rcConfigSeq = 4
    local greedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700004001-prior",
        response = "Need",
        responseID = 1,
    }))
    assertTrue(coord:TryAddRCLootCouncilAward(greedCanon), "shared complete logs include a Need award")
    local follower = cloneProfileAs("RC Session Config B", coord)
    assertEq(follower._rcConfigSeq, 4, "Admin B starts at accepted seq 4")
    assertEq(follower._rcConfigEpoch, 100, "Admin B starts at accepted epoch 100")
    assertTrue(cfgEqual(coord:GetRCLootCouncilIntegrationConfig(), follower:GetRCLootCouncilIntegrationConfig()), "A and B share accepted RC config")
    assertTrue(Sync:EndSession("manual", false), "coordinator ends the prior session")
    assertEq(Sync.state.active, false, "no session is active during the RC edit")
    assertTrue(coord:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "out-of-session mutator adds Greed as BiS")
    assertEq(coord._rcConfigDirty, true, "starter out-of-session edit is unpublished")
    assertFalse(coord:IsBisQualifyingResponse("Greed", greedMeta()), "unpublished Greed is not award-time accepted")
    local proposed = coord:GetProposedRCLootCouncilIntegrationConfig()
    assertTrue(proposed ~= nil, "starter keeps an unpublished Greed proposal")
    local proposedGreed = false
    for _, entry in ipairs((proposed and proposed.bisResponses) or {}) do
        if entry.responseId == 2 and entry.isAwardReason == false then
            proposedGreed = true
        end
    end
    assertTrue(proposedGreed, "unpublished proposal includes Greed")
    assertEq(coord._rcConfigSeq, 4, "out-of-session edit does not mint a sequence by itself")
    assertEq(coord._rcConfigEpoch, 100, "out-of-session edit does not change the accepted epoch")
    assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B still has the previous accepted config")

    clock = 200
    local captured = captureComm()
    local sessionId = Sync:StartSession(coord:GetProfileId())
    assertTrue(sessionId ~= nil, "production StartSession starts the next session")
    local setMsg = lastOfType(captured, Sync.MSG.RC_CONFIG_SET)
    local startMsg = lastOfType(captured, Sync.MSG.SES_START)
    assertTrue(startMsg ~= nil, "session start advertised SES_START")
    assertTrue(
        SF.LootProfile.IsNewerRCConfigGeneration(
            startMsg.payload.rcConfigEpoch,
            startMsg.payload.rcConfigSeq,
            follower._rcConfigEpoch,
            follower._rcConfigSeq
        ),
        "session start advertises a strictly newer RC generation"
    )
    joinFromStart(coord, follower, captured)
    assertTrue(coord:IsBisQualifyingResponse("Greed", greedMeta()), "starter minted unpublished Greed at session start")
    assertTrue(follower:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B accepted Greed from session-initial catch-up")
    assertTrue(cfgEqual(coord:GetRCLootCouncilIntegrationConfig(), follower:GetRCLootCouncilIntegrationConfig()), "accepted configs match after StartSession catch-up")
    local laterGreed = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700004002-later",
        response = "Greed",
        responseID = 2,
        isAwardReason = false,
    }))
    releaseAutomaticBisRepairs()
    assertTrue(runAsAutomaticBisWriter(function()
        return coord:TryAddRCLootCouncilAward(laterGreed)
    end), "coordinator records later Greed")
    assertTrue(runAsAutomaticBisWriter(function()
        return follower:TryAddRCLootCouncilAward(laterGreed)
    end), "follower records later Greed after catch-up")
    local function lastGreedOutcome(profile)
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
            if data and data.awardKey == laterGreed.awardKey then
                return data.outcome, data.qualified
            end
        end
    end
    local laterOutcomeA, laterQualA = lastGreedOutcome(coord)
    local laterOutcomeB, laterQualB = lastGreedOutcome(follower)
    assertEq(laterQualA, true, "coordinator qualifies later Greed")
    assertEq(laterQualB, true, "follower qualifies later Greed after session-initial catch-up")
    assertEq(laterOutcomeB, laterOutcomeA, "later Greed BIS_OUTCOME matches")
    assertTrue(setMsg == nil, "dirty session-initial config is advertised on SES_START, not RC_CONFIG_SET")

    -- Fresh zero-generation profile, out-of-session disable recording, then StartSession.
    resetEnv()
    clock = 300
    function Sync:_Now()
        return clock
    end
    coord = makeProfile("RC Zero Gen Coord")
    addMember(coord, WINNER)
    addMember(coord, ADMIN_B)
    assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "zero-gen Admin B shares the profile")
    seedSharedNeedConfig(coord)
    setActive(coord)
    assertEq(tonumber(coord._rcConfigSeq) or 0, 0, "fresh profile has no accepted RC seq")
    assertEq(tonumber(coord._rcConfigEpoch) or 0, 0, "fresh profile has no accepted RC epoch")
    local zeroFollower = cloneProfileAs("RC Zero Gen B", coord)
    assertTrue(coord:SetRCLootCouncilRecordAwards(false), "out-of-session mutator disables recording")
    assertEq(coord:GetRCLootCouncilIntegrationConfig().recordAwards, false, "coordinator accepted recording off")
    assertEq(zeroFollower:GetRCLootCouncilIntegrationConfig().recordAwards, true, "zero-gen follower still records")
    captured = captureComm()
    assertTrue(Sync:StartSession(coord:GetProfileId()) ~= nil, "zero-gen StartSession starts")
    joinFromStart(coord, zeroFollower, captured)
    assertEq(zeroFollower:GetRCLootCouncilIntegrationConfig().recordAwards, false, "zero-gen follower accepted recording off")
    local ignored = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700004003-ignored",
        response = "Need",
        responseID = 1,
    }))
    assertFalse(coord:TryAddRCLootCouncilAward(ignored), "coordinator ignores awards after recording off")
    assertFalse(zeroFollower:TryAddRCLootCouncilAward(ignored), "follower ignores awards after session-initial catch-up")
    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testOutOfSessionRCConfigBecomesSessionAuthoritative()

local function testSessionStartRCAuthorityAndFanout()
    loadModule("SpectrumFederation/modules/LootHelperSync/09_AdminConvergence.lua")
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local ADMIN_C = "PeerC-Garona"
    local ADMIN_D = "PeerD-Garona"
    local nonce = 0
    local deferred = {}
    local captured = {}

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    local function lastOfType(msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function countOfType(msgType)
        local n = 0
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                n = n + 1
            end
        end
        return n
    end

    local function resetCaptured()
        captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
    end

    local function installHarness()
        nonce = 0
        deferred = {}
        function Sync:_NextNonce(tag)
            nonce = nonce + 1
            return tostring(tag or "N") .. "-" .. tostring(nonce)
        end
        function Sync:_ResetSessionSafeMode()
        end
        function Sync:_ResetLocalSafeMode()
        end
        function Sync:_ApplySessionSafeModeFromPayload()
        end
        function Sync:EnsureHeartbeatMonitor()
            return false
        end
        function Sync:StopHeartbeatSender()
        end
        function Sync:NewRequestId()
            nonce = nonce + 1
            return "REQ-START-" .. tostring(nonce)
        end
        function Sync:GetPeer(nameRealm)
            self.state.peers = self.state.peers or {}
            local peer = self.state.peers[nameRealm]
            if not peer then
                peer = { name = nameRealm, inGroup = true }
                self.state.peers[nameRealm] = peer
            end
            peer.inGroup = true
            return peer
        end
        function Sync:RegisterRequest(requestId, kind, target, meta)
            self.state.requests = self.state.requests or {}
            self.state.requests[requestId] = { id = requestId, kind = kind, target = target, meta = meta }
            if kind == "NEED_PROFILE" and SF.LootHelperComm then
                SF.LootHelperComm:Send("CONTROL", self.MSG.NEED_PROFILE, {
                    sessionId = self.state.sessionId,
                    profileId = self.state.profileId,
                    requestId = requestId,
                }, "WHISPER", target, "NORMAL")
            end
            return true
        end
        function Sync:RunWithJitter(_, _, fn)
            if type(fn) == "function" then
                fn()
            end
        end
        function Sync:RunAfter(delaySec, fn)
            if type(fn) ~= "function" then
                return
            end
            delaySec = tonumber(delaySec) or 0
            if delaySec <= 0 then
                fn()
                return
            end
            deferred[#deferred + 1] = fn
        end
    end

    local function flushDeferred()
        local queued = deferred
        deferred = {}
        for i = 1, #queued do
            queued[i]()
        end
    end

    local function seedNeedConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "seed accepted Need-only RC config")
    end

    local function lastGreedOutcome(profile, awardKey)
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
            if data and data.awardKey == awardKey then
                return data.outcome, data.qualified
            end
        end
    end

    local function driveResponderStatus(starterPlayer, responderPlayer, responderProfile)
        local syncMsg = lastOfType(Sync.MSG.ADMIN_SYNC)
        assertTrue(syncMsg ~= nil, "StartSession whispered ADMIN_SYNC to the other admin")
        local previous = PLAYER
        PLAYER = responderPlayer
        withLocalProfile(responderProfile, function()
            Sync:HandleAdminSync(starterPlayer, syncMsg.payload)
        end)
        local statusMsg = lastOfType(Sync.MSG.ADMIN_STATUS)
        assertTrue(statusMsg ~= nil, "present admin replied ADMIN_STATUS")
        PLAYER = starterPlayer
        Sync:HandleAdminStatus(responderPlayer, statusMsg.payload)
        flushDeferred()
        PLAYER = previous
        return statusMsg
    end

    local function receiveSessionStart(playerId, follower, coordinatorName, startPayload)
        local previous = PLAYER
        PLAYER = playerId
        withLocalProfile(follower, function()
            Sync.state.active = false
            Sync.state.isCoordinator = false
            Sync.state._sentJoinStatusForSessionId = nil
            Sync.state._sentJoinStatusType = nil
            Sync.state._profileReqInFlight = nil
            Sync.state.heartbeat = { lastCatchupAt = nil }
            Sync:HandleSessionStart(coordinatorName, startPayload)
        end)
        PLAYER = previous
    end

    -- BLOCKER: stale admin B starts Session 2; present admin A still holds (100, 5) Greed.
    resetEnv()
    installHarness()
    local clock = 100
    function Sync:_Now()
        return clock
    end
    local coordA = makeProfile("RC Stale Starter A")
    addMember(coordA, WINNER)
    addMember(coordA, ADMIN_B)
    assertTrue(coordA:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B shares the profile")
    seedNeedConfig(coordA)
    setActive(coordA)
    startSessionOn(coordA)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 100
    coordA._rcConfigSeq = 4
    coordA._rcConfigEpoch = 100
    Sync.state.rcConfigSeq = 4
    assertTrue(coordA:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700004101-prior",
        response = "Need",
        responseID = 1,
    }))), "shared complete logs include a Need award")
    local staleB = cloneProfileAs("RC Stale Starter B", coordA)
    assertEq(staleB._rcConfigSeq, 4, "Admin B cloned at accepted seq 4")
    assertEq(staleB._rcConfigEpoch, 100, "Admin B cloned at accepted epoch 100")
    resetCaptured()
    assertTrue(coordA:AddRCLootCouncilBisResponse({
        text = "Greed",
        typeCode = "default",
        responseId = 2,
        isAwardReason = false,
    }), "Session 1 coordinator accepts Greed as BiS")
    local liveSet = lastOfType(Sync.MSG.RC_CONFIG_SET)
    assertTrue(liveSet ~= nil, "Session 1 published RC_CONFIG_SET (100, 5)")
    assertEq(coordA._rcConfigSeq, 5, "accepted seq advanced to 5")
    assertEq(coordA._rcConfigEpoch, 100, "accepted epoch stays 100")
    assertTrue(coordA:IsBisQualifyingResponse("Greed", greedMeta()), "Admin A holds Greed")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Admin B missed the SET")
    assertEq(staleB._rcConfigSeq, 4, "Admin B remains at seq 4")
    assertTrue(Sync:EndSession("manual", false), "Session 1 ended")
    assertEq(Sync.state.active, false, "no session is active before Session 2")
    assertFalse(staleB._rcConfigDirty == true, "missed SET does not mark the stale starter dirty")

    clock = 200
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[staleB:GetProfileId()] = staleB
    setActive(staleB)
    installHarness()
    resetCaptured()
    local sessionId = Sync:StartSession(staleB:GetProfileId())
    assertTrue(sessionId ~= nil, "production StartSession starts Session 2 as stale Admin B")
    driveResponderStatus(ADMIN_B, "Tester-Garona", coordA)
    local startMsg = lastOfType(Sync.MSG.SES_START)
    assertTrue(startMsg ~= nil, "Session 2 announced SES_START after admin convergence")
    assertTrue(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "stale starter adopted the last accepted Greed configuration")
    assertEq(staleB._rcConfigEpoch, 100, "stale starter did not mint a new coordEpoch over the last accepted generation")
    assertEq(staleB._rcConfigSeq, 5, "stale starter adopted accepted seq 5")
    assertEq(startMsg.payload.rcConfigEpoch, 100, "SES_START advertises the previously accepted epoch")
    assertEq(startMsg.payload.rcConfigSeq, 5, "SES_START advertises the previously accepted seq")
    assertTrue(
        not SF.LootProfile.IsNewerRCConfigGeneration(
            startMsg.payload.rcConfigEpoch,
            startMsg.payload.rcConfigSeq,
            100,
            5
        ),
        "new coordEpoch must not make stale contents a strictly newer generation"
    )
    local setBeforeStart = nil
    for i = 1, #captured do
        if captured[i].msgType == Sync.MSG.SES_START then
            break
        end
        if captured[i].msgType == Sync.MSG.RC_CONFIG_SET then
            setBeforeStart = captured[i]
        end
    end
    assertTrue(setBeforeStart == nil, "stale StartSession does not serialize RC_CONFIG_SET before SES_START")

    PLAYER = "Tester-Garona"
    resetCaptured()
    receiveSessionStart("Tester-Garona", coordA, ADMIN_B, startMsg.payload)
    assertTrue(coordA:IsBisQualifyingResponse("Greed", greedMeta()), "present Admin A kept Greed after Session 2 start")
    assertEq(coordA._rcConfigSeq, 5, "present Admin A kept seq 5")
    assertEq(countOfType(Sync.MSG.NEED_PROFILE), 0, "present Admin A does not request a profile snapshot")
    local laterGreed = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700004102-later",
        response = "Greed",
        responseID = 2,
        isAwardReason = false,
    }))
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[staleB:GetProfileId()] = staleB
    releaseAutomaticBisRepairs()
    assertTrue(runAsAutomaticBisWriter(function()
        return staleB:TryAddRCLootCouncilAward(laterGreed)
    end), "stale starter records later Greed after adopting")
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coordA:GetProfileId()] = coordA
    assertTrue(runAsAutomaticBisWriter(function()
        return coordA:TryAddRCLootCouncilAward(laterGreed)
    end), "Admin A still records later Greed")
    local _, laterQualA = lastGreedOutcome(coordA, laterGreed.awardKey)
    local _, laterQualB = lastGreedOutcome(staleB, laterGreed.awardKey)
    assertEq(laterQualA, true, "Admin A qualifies later Greed")
    assertEq(laterQualB, true, "stale starter qualifies later Greed after adopting")

    -- HIGH: unchanged second raid must not fan out PROFILE_SNAPSHOT for RC config.
    local function runUnchangedStart(peerCount)
        resetEnv()
        installHarness()
        clock = 300
        function Sync:_Now()
            return clock
        end
        local coord = makeProfile("RC Unchanged Start " .. tostring(peerCount))
        addMember(coord, WINNER)
        addMember(coord, ADMIN_B)
        addMember(coord, ADMIN_C)
        addMember(coord, ADMIN_D)
        assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "unchanged-start Admin B shares the profile")
        seedNeedConfig(coord)
        setActive(coord)
        startSessionOn(coord)
        Sync.state.coordinator = PLAYER
        Sync.state.isCoordinator = true
        Sync.state.coordEpoch = 100
        coord._rcConfigSeq = 4
        coord._rcConfigEpoch = 100
        Sync.state.rcConfigSeq = 4
        assertTrue(coord:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700004200-shared-" .. tostring(peerCount),
            response = "Need",
            responseID = 1,
        }))), "unchanged-start shared logs are complete")
        local followerB = cloneProfileAs("RC Unchanged B " .. tostring(peerCount), coord)
        local extra = {}
        local extraPlayers = {}
        if peerCount > 1 then
            extra[#extra + 1] = cloneProfileAs("RC Unchanged C " .. tostring(peerCount), coord)
            extraPlayers[#extraPlayers + 1] = ADMIN_C
            extra[#extra + 1] = cloneProfileAs("RC Unchanged D " .. tostring(peerCount), coord)
            extraPlayers[#extraPlayers + 1] = ADMIN_D
        end
        assertTrue(cfgEqual(coord:GetRCLootCouncilIntegrationConfig(), followerB:GetRCLootCouncilIntegrationConfig()), "peers already share RC config")
        assertTrue(Sync:EndSession("manual", false), "prior session ended with no RC edits")
        clock = 400
        PLAYER = "Tester-Garona"
        SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
        setActive(coord)
        installHarness()
        resetCaptured()
        assertTrue(Sync:StartSession(coord:GetProfileId()) ~= nil, "production StartSession starts the next unchanged raid")
        driveResponderStatus("Tester-Garona", ADMIN_B, followerB)
        local start = lastOfType(Sync.MSG.SES_START)
        assertTrue(start ~= nil, "unchanged raid announced SES_START")
        assertTrue(lastOfType(Sync.MSG.RC_CONFIG_SET) == nil, "unchanged raid does not publish RC_CONFIG_SET")
        assertEq(start.payload.rcConfigEpoch, 100, "unchanged raid advertises the existing RC epoch")
        assertEq(start.payload.rcConfigSeq, 4, "unchanged raid advertises the existing RC seq")
        assertTrue(
            not SF.LootProfile.IsNewerRCConfigGeneration(
                start.payload.rcConfigEpoch,
                start.payload.rcConfigSeq,
                followerB._rcConfigEpoch,
                followerB._rcConfigSeq
            ),
            "unchanged raid does not advertise a strictly newer RC generation"
        )
        local setBeforeStart = nil
        for i = 1, #captured do
            if captured[i].msgType == Sync.MSG.SES_START then
                break
            end
            if captured[i].msgType == Sync.MSG.RC_CONFIG_SET then
                setBeforeStart = captured[i]
            end
        end
        assertTrue(setBeforeStart == nil, "unchanged raid does not send RC_CONFIG_SET before SES_START")
        PLAYER = "Tester-Garona"
        SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
        Sync.state.active = true
        Sync.state.isCoordinator = true
        Sync.state.coordinator = PLAYER
        Sync.state.sessionId = start.payload.sessionId
        Sync.state.profileId = start.payload.profileId
        Sync.state.coordEpoch = start.payload.coordEpoch
        resetCaptured()
        assertTrue(Sync:BroadcastSessionHeartbeat(), "unchanged raid heartbeat was sent")
        local heartbeat = lastOfType(Sync.MSG.SES_HEARTBEAT)
        assertTrue(heartbeat ~= nil, "unchanged raid heartbeat advertised RC generation")
        local function joinSyncedPeer(playerId, follower)
            PLAYER = playerId
            resetCaptured()
            withLocalProfile(follower, function()
                Sync.state.active = true
                Sync.state.sessionId = start.payload.sessionId
                Sync.state.profileId = start.payload.profileId
                Sync.state.coordinator = "Tester-Garona"
                Sync.state.coordEpoch = start.payload.coordEpoch
                Sync.state.isCoordinator = false
                Sync.state._sentJoinStatusForSessionId = Sync.state.sessionId
                Sync.state._sentJoinStatusType = "HAVE_PROFILE"
                Sync.state._profileReqInFlight = nil
                Sync.state.heartbeat = { lastCatchupAt = nil }
                Sync:HandleSessionHeartbeat("Tester-Garona", heartbeat.payload)
                Sync:SendJoinStatus()
            end)
            assertEq(countOfType(Sync.MSG.NEED_PROFILE), 0, "already-synced peer does not send NEED_PROFILE for RC config")
            assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), 0, "already-synced peer does not receive PROFILE_SNAPSHOT for RC config")
            assertEq(countOfType(Sync.MSG.RC_CONFIG_REQ), 0, "already-synced unchanged peer does not request RC config catch-up")
        end
        joinSyncedPeer(ADMIN_B, followerB)
        for i = 1, #extra do
            joinSyncedPeer(extraPlayers[i], extra[i])
        end
        assertTrue(cfgEqual(coord:GetRCLootCouncilIntegrationConfig(), followerB:GetRCLootCouncilIntegrationConfig()), "follower still matches coordinator RC config")
        PLAYER = "Tester-Garona"
        return start
    end

    runUnchangedStart(1)
    runUnchangedStart(3)

    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testSessionStartRCAuthorityAndFanout()

local function testRCGenerationIdentityUniqueness()
    loadModule("SpectrumFederation/modules/LootHelperSync/09_AdminConvergence.lua")
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local ADMIN_C = "AdminC-Garona"
    local nonce = 0
    local deferred = {}
    local captured = {}

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    local function lastOfType(msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function resetCaptured()
        captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
    end

    local function installHarness()
        nonce = 0
        deferred = {}
        function Sync:_NextNonce(tag)
            nonce = nonce + 1
            return tostring(tag or "N") .. "-" .. tostring(nonce)
        end
        function Sync:_ResetSessionSafeMode()
        end
        function Sync:_ResetLocalSafeMode()
        end
        function Sync:_ApplySessionSafeModeFromPayload()
        end
        function Sync:EnsureHeartbeatMonitor()
            return false
        end
        function Sync:StopHeartbeatSender()
        end
        function Sync:NewRequestId()
            nonce = nonce + 1
            return "REQ-GEN-" .. tostring(nonce)
        end
        function Sync:GetPeer(nameRealm)
            self.state.peers = self.state.peers or {}
            local peer = self.state.peers[nameRealm]
            if not peer then
                peer = { name = nameRealm, inGroup = true }
                self.state.peers[nameRealm] = peer
            end
            peer.inGroup = true
            return peer
        end
        function Sync:RegisterRequest()
            return true
        end
        function Sync:RunWithJitter(_, _, fn)
            if type(fn) == "function" then
                fn()
            end
        end
        function Sync:RunAfter(delaySec, fn)
            if type(fn) ~= "function" then
                return
            end
            delaySec = tonumber(delaySec) or 0
            if delaySec <= 0 then
                fn()
                return
            end
            deferred[#deferred + 1] = fn
        end
    end

    local function flushDeferred()
        local queued = deferred
        deferred = {}
        for i = 1, #queued do
            queued[i]()
        end
    end

    local function seedNeedConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "seed accepted Need-only RC config")
    end

    local function addGreed(profile)
        return profile:AddRCLootCouncilBisResponse({
            text = "Greed",
            typeCode = "default",
            responseId = 2,
            isAwardReason = false,
        })
    end

    local function lastGreedOutcome(profile, awardKey)
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
            if data and data.awardKey == awardKey then
                return data.outcome, data.qualified
            end
        end
    end

    local function driveResponderStatuses(starterPlayer, responders)
        local syncs = {}
        for i = 1, #captured do
            if captured[i].msgType == Sync.MSG.ADMIN_SYNC then
                syncs[#syncs + 1] = captured[i]
            end
        end
        assertTrue(#syncs > 0, "StartSession whispered ADMIN_SYNC")
        for i = 1, #syncs do
            local target = syncs[i].target
            local responder
            for j = 1, #responders do
                if responders[j].player == target then
                    responder = responders[j]
                    break
                end
            end
            assertTrue(responder ~= nil, "ADMIN_SYNC target is a known admin")
            local previous = PLAYER
            PLAYER = responder.player
            withLocalProfile(responder.profile, function()
                Sync:HandleAdminSync(starterPlayer, syncs[i].payload)
            end)
            PLAYER = starterPlayer
            local statusMsg = lastOfType(Sync.MSG.ADMIN_STATUS)
            assertTrue(statusMsg ~= nil, "admin replied ADMIN_STATUS")
            Sync:HandleAdminStatus(responder.player, statusMsg.payload)
            PLAYER = previous
        end
        flushDeferred()
    end

    -- Case A: non-starter dirty edit must not share generation G with different contents.
    resetEnv()
    installHarness()
    local clock = 100
    function Sync:_Now()
        return clock
    end
    local coordA = makeProfile("RC Gen A")
    addMember(coordA, WINNER)
    addMember(coordA, ADMIN_B)
    assertTrue(coordA:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Case A Admin B shares the profile")
    seedNeedConfig(coordA)
    setActive(coordA)
    startSessionOn(coordA)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 100
    coordA._rcConfigSeq = 4
    coordA._rcConfigEpoch = 100
    Sync.state.rcConfigSeq = 4
    assertTrue(coordA:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700005101-prior",
        response = "Need",
        responseID = 1,
    }))), "Case A shared logs are complete")
    local dirtyB = cloneProfileAs("RC Gen Dirty B", coordA)
    assertTrue(Sync:EndSession("manual", false), "Case A prior session ended")
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[dirtyB:GetProfileId()] = dirtyB
    setActive(dirtyB)
    assertTrue(addGreed(dirtyB), "Case A Admin B adds Greed with no session")
    assertEq(dirtyB._rcConfigDirty, true, "Case A Admin B is dirty")
    assertEq(dirtyB._rcConfigSeq, 4, "Case A dirty edit stays on seq 4")
    assertEq(dirtyB._rcConfigEpoch, 100, "Case A dirty edit stays on epoch 100")
    assertTrue(dirtyB:GetProposedRCLootCouncilIntegrationConfig() ~= nil, "Case A unpublished proposal exists")
    assertFalse(dirtyB:IsBisQualifyingResponse("Greed", greedMeta()), "unpublished dirty Greed is not award-time accepted")
    assertFalse(coordA:IsBisQualifyingResponse("Greed", greedMeta()), "Admin A remains Need-only")

    clock = 200
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coordA:GetProfileId()] = coordA
    setActive(coordA)
    installHarness()
    resetCaptured()
    assertTrue(Sync:StartSession(coordA:GetProfileId()) ~= nil, "Case A Admin A starts the next session")
    driveResponderStatuses("Tester-Garona", { { player = ADMIN_B, profile = dirtyB } })
    local dirtyStatus
    for i = 1, #captured do
        if captured[i].msgType == Sync.MSG.ADMIN_STATUS then
            dirtyStatus = captured[i]
        end
    end
    assertTrue(dirtyStatus ~= nil, "Case A Admin B sent ADMIN_STATUS")
    assertEq(dirtyStatus.payload.rcConfigDirty, true, "Case A ADMIN_STATUS reports unpublished dirty")
    local statusGreed = false
    for _, entry in ipairs((dirtyStatus.payload.rcLootCouncilIntegration and dirtyStatus.payload.rcLootCouncilIntegration.bisResponses) or {}) do
        if entry.responseId == 2 and entry.isAwardReason == false then
            statusGreed = true
        end
    end
    assertFalse(statusGreed, "Case A ADMIN_STATUS advertises accepted Need-only, not unpublished Greed")
    local startMsg = lastOfType(Sync.MSG.SES_START)
    assertTrue(startMsg ~= nil, "Case A announced SES_START")
    assertFalse(coordA:IsBisQualifyingResponse("Greed", greedMeta()), "starter who did not edit stays Need-only")
    PLAYER = ADMIN_B
    resetCaptured()
    withLocalProfile(dirtyB, function()
        Sync.state.active = true
        Sync.state.sessionId = startMsg.payload.sessionId
        Sync.state.profileId = startMsg.payload.profileId
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = startMsg.payload.coordEpoch
        Sync.state.isCoordinator = false
        Sync.state.heartbeat = { lastCatchupAt = nil }
        Sync:HandleSessionStart("Tester-Garona", startMsg.payload)
        Sync:HandleSessionHeartbeat("Tester-Garona", startMsg.payload)
    end)
    assertTrue(cfgEqual(coordA:GetRCLootCouncilIntegrationConfig(), dirtyB:GetRCLootCouncilIntegrationConfig()), "Case A accepted configs match after establishment")
    assertEq(dirtyB._rcConfigEpoch, coordA._rcConfigEpoch, "Case A epochs match")
    assertEq(dirtyB._rcConfigSeq, coordA._rcConfigSeq, "Case A seqs match")
    assertFalse(dirtyB._rcConfigDirty == true, "Case A dirty flag cleared after advertised accepted blob")
    assertEq(dirtyB:GetProposedRCLootCouncilIntegrationConfig(), nil, "Case A unpublished proposal discarded")
    assertFalse(dirtyB:IsBisQualifyingResponse("Greed", greedMeta()), "dirty follower converged off unpublished Greed")
    local laterGreed = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700005102-later",
        response = "Greed",
        responseID = 2,
        isAwardReason = false,
    }))
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coordA:GetProfileId()] = coordA
    local recordedA = coordA:TryAddRCLootCouncilAward(laterGreed)
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[dirtyB:GetProfileId()] = dirtyB
    local recordedB = dirtyB:TryAddRCLootCouncilAward(laterGreed)
    assertEq(recordedB, recordedA, "Case A both clients record or reject the same Greed award")
    local outcomeA, qualA = lastGreedOutcome(coordA, laterGreed.awardKey)
    local outcomeB, qualB = lastGreedOutcome(dirtyB, laterGreed.awardKey)
    assertEq(qualB, qualA, "Case A Greed qualification matches")
    assertEq(outcomeB, outcomeA, "Case A Greed BIS_OUTCOME matches")

    -- Case B: stale starter must not treat a dirty blob as the accepted blob of G.
    resetEnv()
    installHarness()
    clock = 100
    function Sync:_Now()
        return clock
    end
    local cleanC = makeProfile("RC Gen Clean C")
    addMember(cleanC, WINNER)
    addMember(cleanC, ADMIN_B)
    addMember(cleanC, ADMIN_C)
    assertTrue(cleanC:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Case B Admin B shares the profile")
    assertTrue(cleanC:AddAdminMemberId(ADMIN_C, { skipPermission = true, skipBroadcast = true }), "Case B Admin C shares the profile")
    seedNeedConfig(cleanC)
    setActive(cleanC)
    startSessionOn(cleanC)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 100
    cleanC._rcConfigSeq = 4
    cleanC._rcConfigEpoch = 100
    Sync.state.rcConfigSeq = 4
    local dirtyB2 = cloneProfileAs("RC Gen Dirty B2", cleanC)
    local staleA = cloneProfileAs("RC Gen Stale A", cleanC)
    staleA._rcConfigSeq = 3
    staleA._rcConfigEpoch = 100
    assertTrue(Sync:EndSession("manual", false), "Case B prior session ended")
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[dirtyB2:GetProfileId()] = dirtyB2
    setActive(dirtyB2)
    assertTrue(addGreed(dirtyB2), "Case B Admin B dirty-edits Greed")
    assertEq(dirtyB2._rcConfigSeq, 4, "Case B dirty B remains on generation G")
    assertEq(cleanC._rcConfigSeq, 4, "Case B clean C remains on generation G")
    assertFalse(cleanC:IsBisQualifyingResponse("Greed", greedMeta()), "clean C keeps accepted Need-only")

    clock = 200
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[staleA:GetProfileId()] = staleA
    setActive(staleA)
    installHarness()
    resetCaptured()
    assertTrue(Sync:StartSession(staleA:GetProfileId()) ~= nil, "Case B stale Admin A starts")
    driveResponderStatuses("Tester-Garona", {
        { player = ADMIN_B, profile = dirtyB2 },
        { player = ADMIN_C, profile = cleanC },
    })
    startMsg = lastOfType(Sync.MSG.SES_START)
    assertTrue(startMsg ~= nil, "Case B announced SES_START")
    assertFalse(staleA:IsBisQualifyingResponse("Greed", greedMeta()), "stale starter did not adopt unpublished Greed as accepted G")
    assertEq(staleA._rcConfigEpoch, 100, "Case B starter adopted accepted epoch G")
    assertEq(staleA._rcConfigSeq, 4, "Case B starter adopted accepted seq G")
    PLAYER = ADMIN_C
    withLocalProfile(cleanC, function()
        Sync.state.active = true
        Sync.state.sessionId = startMsg.payload.sessionId
        Sync.state.profileId = startMsg.payload.profileId
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = startMsg.payload.coordEpoch
        Sync.state.isCoordinator = false
        Sync:HandleSessionStart("Tester-Garona", startMsg.payload)
    end)
    PLAYER = ADMIN_B
    withLocalProfile(dirtyB2, function()
        Sync.state.active = true
        Sync.state.sessionId = startMsg.payload.sessionId
        Sync.state.profileId = startMsg.payload.profileId
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = startMsg.payload.coordEpoch
        Sync.state.isCoordinator = false
        Sync:HandleSessionStart("Tester-Garona", startMsg.payload)
    end)
    assertTrue(cfgEqual(staleA:GetRCLootCouncilIntegrationConfig(), cleanC:GetRCLootCouncilIntegrationConfig()), "Case B starter matches clean C")
    assertTrue(cfgEqual(staleA:GetRCLootCouncilIntegrationConfig(), dirtyB2:GetRCLootCouncilIntegrationConfig()), "Case B dirty B converged to accepted G")
    assertEq(cleanC._rcConfigSeq, staleA._rcConfigSeq, "Case B C seq matches starter")
    assertEq(dirtyB2._rcConfigSeq, staleA._rcConfigSeq, "Case B B seq matches starter")
    assertEq(cleanC._rcConfigEpoch, staleA._rcConfigEpoch, "Case B C epoch matches starter")
    assertEq(dirtyB2._rcConfigEpoch, staleA._rcConfigEpoch, "Case B B epoch matches starter")
    assertFalse(cleanC:IsBisQualifyingResponse("Greed", greedMeta()), "clean C still Need-only")
    assertFalse(dirtyB2:IsBisQualifyingResponse("Greed", greedMeta()), "dirty B no longer awards Greed at generation G")
    local caseBGreed = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700005103-caseb",
        response = "Greed",
        responseID = 2,
        isAwardReason = false,
    }))
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[staleA:GetProfileId()] = staleA
    local recA = staleA:TryAddRCLootCouncilAward(caseBGreed)
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[dirtyB2:GetProfileId()] = dirtyB2
    local recB = dirtyB2:TryAddRCLootCouncilAward(caseBGreed)
    PLAYER = ADMIN_C
    SF.lootHelperDB.profiles[cleanC:GetProfileId()] = cleanC
    local recC = cleanC:TryAddRCLootCouncilAward(caseBGreed)
    assertEq(recB, recA, "Case B A and B record the same Greed award")
    assertEq(recC, recA, "Case B A and C record the same Greed award")

    -- Replay must preserve accepted (100, 5), not rewrite it as (liveCoordEpoch, 5).
    resetEnv()
    installHarness()
    clock = 200
    function Sync:_Now()
        return clock
    end
    local replayCoord = makeProfile("RC Replay Coord")
    addMember(replayCoord, WINNER)
    addMember(replayCoord, ADMIN_B)
    assertTrue(replayCoord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "replay Admin B shares the profile")
    seedNeedConfig(replayCoord)
    assertTrue(replayCoord:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = false,
        allowedResponses = { "Need", "Greed" },
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            { text = "Greed", typeCode = "default", responseId = 2, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "replay coordinator has accepted Greed")
    replayCoord._rcConfigSeq = 5
    replayCoord._rcConfigEpoch = 100
    setActive(replayCoord)
    startSessionOn(replayCoord)
    Sync.state.coordinator = PLAYER
    Sync.state.isCoordinator = true
    Sync.state.coordEpoch = 200
    Sync.state.rcConfigSeq = 5
    local replayB = cloneProfileAs("RC Replay B", replayCoord)
    replayB._rcConfigSeq = 4
    replayB._rcConfigEpoch = 100
    replayB:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = false,
        allowedResponses = { "Need" },
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true })
    replayB._rcConfigSeq = 4
    replayB._rcConfigEpoch = 100
    resetCaptured()
    local hb = {
        sessionId = Sync.state.sessionId,
        profileId = replayCoord:GetProfileId(),
        coordinator = PLAYER,
        coordEpoch = 200,
        rcConfigEpoch = 100,
        rcConfigSeq = 5,
        authorMax = {},
        helpers = {},
        sentAt = clock,
    }
    PLAYER = ADMIN_B
    withLocalProfile(replayB, function()
        Sync.state.active = true
        Sync.state.sessionId = hb.sessionId
        Sync.state.profileId = hb.profileId
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 200
        Sync.state.isCoordinator = false
        Sync.state._rcConfigCatchUpInFlight = nil
        Sync.state.heartbeat = { lastCatchupAt = nil }
        Sync:HandleSessionHeartbeat("Tester-Garona", hb)
        Sync:SendJoinStatus()
    end)
    local catchReq = lastOfType(Sync.MSG.RC_CONFIG_REQ)
    assertTrue(catchReq ~= nil, "behind follower used RC-only catchUp")
    assertEq(catchReq.payload.catchUp, true, "catch-up REQ is not a config proposal")
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[replayCoord:GetProfileId()] = replayCoord
    Sync.state.active = true
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.sessionId = hb.sessionId
    Sync.state.profileId = hb.profileId
    Sync.state.coordEpoch = 200
    Sync.state.rcConfigSeq = 5
    resetCaptured()
    Sync:HandleRCConfigRequest(ADMIN_B, catchReq.payload)
    local replaySet = lastOfType(Sync.MSG.RC_CONFIG_SET)
    assertTrue(replaySet ~= nil, "coordinator replayed RC_CONFIG_SET")
    local replayedEpoch = tonumber(replaySet.payload.rcConfigEpoch)
    if replayedEpoch == nil then
        replayedEpoch = tonumber(replaySet.payload.coordEpoch)
    end
    assertEq(replayedEpoch, 100, "replay preserves accepted epoch 100")
    assertEq(replaySet.payload.rcConfigEpoch, 100, "replay rcConfigEpoch is the accepted generation")
    assertEq(replaySet.payload.coordEpoch, 200, "replay control coordEpoch is the live session epoch")
    assertEq(replaySet.payload.seq, 5, "replay preserves accepted seq 5")
    assertEq(replayCoord._rcConfigEpoch, 100, "coordinator accepted epoch stays 100")
    assertEq(replayCoord._rcConfigSeq, 5, "coordinator accepted seq stays 5")
    PLAYER = ADMIN_B
    withLocalProfile(replayB, function()
        Sync.state.active = true
        Sync.state.sessionId = hb.sessionId
        Sync.state.profileId = hb.profileId
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 200
        Sync.state.isCoordinator = false
        Sync:HandleRCConfigSet("Tester-Garona", replaySet.payload)
    end)
    assertEq(replayB._rcConfigEpoch, replayCoord._rcConfigEpoch, "catch-up receiver stores coordinator accepted epoch")
    assertEq(replayB._rcConfigSeq, replayCoord._rcConfigSeq, "catch-up receiver stores coordinator accepted seq")
    assertTrue(cfgEqual(replayCoord:GetRCLootCouncilIntegrationConfig(), replayB:GetRCLootCouncilIntegrationConfig()), "replay contents match")
    local replayAward = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700005104-replay",
        response = "Greed",
        responseID = 2,
        isAwardReason = false,
    }))
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[replayCoord:GetProfileId()] = replayCoord
    assertTrue(runAsAutomaticBisWriter(function()
        return replayCoord:TryAddRCLootCouncilAward(replayAward)
    end), "coordinator records replay Greed")
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[replayB:GetProfileId()] = replayB
    assertTrue(runAsAutomaticBisWriter(function()
        return replayB:TryAddRCLootCouncilAward(replayAward)
    end), "follower records replay Greed")
    local _, replayQualA = lastGreedOutcome(replayCoord, replayAward.awardKey)
    local _, replayQualB = lastGreedOutcome(replayB, replayAward.awardKey)
    assertEq(replayQualA, true, "coordinator qualifies replay Greed")
    assertEq(replayQualB, true, "follower qualifies replay Greed")

    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testRCGenerationIdentityUniqueness()

local function testPendingRCProposalDoesNotSurviveSessionEnd()
    loadModule("SpectrumFederation/modules/LootHelperSync/09_AdminConvergence.lua")
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local nonce = 0
    local deferred = {}
    local captured = {}

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    local function lastOfType(msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function resetCaptured()
        captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
    end

    local function installHarness()
        nonce = 0
        deferred = {}
        function Sync:_NextNonce(tag)
            nonce = nonce + 1
            return tostring(tag or "N") .. "-" .. tostring(nonce)
        end
        function Sync:_ResetSessionSafeMode()
        end
        function Sync:_ResetLocalSafeMode()
        end
        function Sync:_ApplySessionSafeModeFromPayload()
        end
        function Sync:EnsureHeartbeatMonitor()
            return false
        end
        function Sync:StopHeartbeatSender()
        end
        function Sync:NewRequestId()
            nonce = nonce + 1
            return "REQ-PEND-" .. tostring(nonce)
        end
        function Sync:GetPeer(nameRealm)
            self.state.peers = self.state.peers or {}
            local peer = self.state.peers[nameRealm]
            if not peer then
                peer = { name = nameRealm, inGroup = true }
                self.state.peers[nameRealm] = peer
            end
            peer.inGroup = true
            return peer
        end
        function Sync:RegisterRequest()
            return true
        end
        function Sync:RunWithJitter(_, _, fn)
            if type(fn) == "function" then
                fn()
            end
        end
        function Sync:RunAfter(delaySec, fn)
            if type(fn) ~= "function" then
                return
            end
            delaySec = tonumber(delaySec) or 0
            if delaySec <= 0 then
                fn()
                return
            end
            deferred[#deferred + 1] = fn
        end
        function Sync:_CancelRequestTimer()
        end
        function Sync:_GetSessionSafeModePayload()
            return { enabled = false, rev = 0 }
        end
    end

    local function flushDeferred()
        local queued = deferred
        deferred = {}
        for i = 1, #queued do
            queued[i]()
        end
    end

    local function seedNeedConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "seed accepted Need-only RC config")
    end

    local function addGreed(profile)
        return profile:AddRCLootCouncilBisResponse({
            text = "Greed",
            typeCode = "default",
            responseId = 2,
            isAwardReason = false,
        })
    end

    local function hasGreedBis(cfg)
        for _, entry in ipairs((cfg and cfg.bisResponses) or {}) do
            if entry.responseId == 2 and entry.isAwardReason == false then
                return true
            end
        end
        return false
    end

    local function assertVisibleMatchesAccepted(profile, message)
        local editable = profile:GetEditableRCLootCouncilIntegrationConfig()
        local accepted = profile:GetRCLootCouncilIntegrationConfig()
        assertTrue(cfgEqual(editable, accepted), message .. ": Settings/editable matches accepted")
        assertEq(profile:GetProposedRCLootCouncilIntegrationConfig(), nil, message .. ": no pending proposal")
        assertFalse(profile._rcConfigDirty == true, message .. ": not an unpublished out-of-session draft")
        assertFalse(hasGreedBis(editable), message .. ": visible config is not unpublished Greed")
        assertFalse(profile:IsBisQualifyingResponse("Greed", greedMeta()), message .. ": award-time Greed is not BiS")
        assertFalse(profile:ShouldRecordRCResponse("Greed", greedMeta()), message .. ": award-time does not record Greed")
    end

    local function driveResponderStatuses(starterPlayer, responders)
        local syncs = {}
        for i = 1, #captured do
            if captured[i].msgType == Sync.MSG.ADMIN_SYNC then
                syncs[#syncs + 1] = captured[i]
            end
        end
        assertTrue(#syncs > 0, "StartSession whispered ADMIN_SYNC")
        for i = 1, #syncs do
            local target = syncs[i].target
            local responder
            for j = 1, #responders do
                if responders[j].player == target then
                    responder = responders[j]
                    break
                end
            end
            assertTrue(responder ~= nil, "ADMIN_SYNC target is a known admin")
            local previous = PLAYER
            PLAYER = responder.player
            withLocalProfile(responder.profile, function()
                Sync:HandleAdminSync(starterPlayer, syncs[i].payload)
            end)
            PLAYER = starterPlayer
            local statusMsg = lastOfType(Sync.MSG.ADMIN_STATUS)
            assertTrue(statusMsg ~= nil, "admin replied ADMIN_STATUS")
            Sync:HandleAdminStatus(responder.player, statusMsg.payload)
            PLAYER = previous
        end
        flushDeferred()
    end

    local function beginSharedSession()
        resetEnv()
        installHarness()
        function Sync:_Now()
            return 100
        end
        local coord = makeProfile("RC Pending Lifecycle A")
        addMember(coord, WINNER)
        addMember(coord, ADMIN_B)
        assertTrue(coord:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B shares the profile")
        seedNeedConfig(coord)
        setActive(coord)
        startSessionOn(coord)
        Sync.state.coordinator = PLAYER
        Sync.state.isCoordinator = true
        Sync.state.coordEpoch = 100
        coord._rcConfigSeq = 4
        coord._rcConfigEpoch = 100
        Sync.state.rcConfigSeq = 4
        local follower = cloneProfileAs("RC Pending Lifecycle B", coord)
        follower._rcConfigSeq = 4
        follower._rcConfigEpoch = 100
        return coord, follower
    end

    local function proposeGreedAsFollower(coord, follower)
        resetCaptured()
        PLAYER = ADMIN_B
        SF.lootHelperDB.profiles[follower:GetProfileId()] = follower
        withLocalProfile(follower, function()
            Sync.state.active = true
            Sync.state.sessionId = "SES1"
            Sync.state.profileId = follower:GetProfileId()
            Sync.state.coordinator = "Tester-Garona"
            Sync.state.coordEpoch = 100
            Sync.state.isCoordinator = false
            assertTrue(addGreed(follower), "follower can propose Greed during the session")
        end)
        local req = lastOfType(Sync.MSG.RC_CONFIG_REQ)
        assertTrue(req ~= nil, "follower sent RC_CONFIG_REQ")
        assertEq(req.payload.catchUp == true, false, "proposal REQ is not catch-up replay")
        local proposed = follower:GetProposedRCLootCouncilIntegrationConfig()
        assertTrue(proposed ~= nil, "follower retained the Greed proposal")
        assertTrue(hasGreedBis(proposed), "pending proposal includes Greed")
        assertFalse(hasGreedBis(follower:GetRCLootCouncilIntegrationConfig()), "accepted config remains Need-only")
        assertFalse(follower._rcConfigDirty == true, "successful in-session REQ is not _rcConfigDirty")
        assertTrue(hasGreedBis(follower:GetEditableRCLootCouncilIntegrationConfig()), "Settings show the live pending Greed proposal")
        assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "award-time stays Need-only before SET")
        PLAYER = "Tester-Garona"
        SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
        Sync.state.active = true
        Sync.state.isCoordinator = true
        Sync.state.coordinator = PLAYER
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = coord:GetProfileId()
        Sync.state.coordEpoch = 100
        return req
    end

    -- Remote SES_END discards the unaccepted in-session proposal.
    local coord, follower = beginSharedSession()
    proposeGreedAsFollower(coord, follower)
    resetCaptured()
    assertTrue(Sync:EndSession("manual", true), "coordinator broadcasts SES_END")
    local endMsg = lastOfType(Sync.MSG.SES_END)
    assertTrue(endMsg ~= nil, "SES_END was broadcast")
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionEnd("Tester-Garona", endMsg.payload)
    end)
    assertVisibleMatchesAccepted(follower, "after remote SES_END")

    -- Former proposer starts the next session: visible Settings and award-time agree.
    function Sync:_Now()
        return 200
    end
    installHarness()
    resetCaptured()
    SF.lootHelperDB.profiles[follower:GetProfileId()] = follower
    setActive(follower)
    assertTrue(Sync:StartSession(follower:GetProfileId()) ~= nil, "former proposer starts the next session")
    driveResponderStatuses(ADMIN_B, { { player = "Tester-Garona", profile = coord } })
    local startAsB = lastOfType(Sync.MSG.SES_START)
    assertTrue(startAsB ~= nil, "former proposer's StartSession announced SES_START")
    assertFalse(hasGreedBis(startAsB.payload.rcLootCouncilIntegration), "new session descriptor is Need-only")
    assertFalse(follower._rcConfigDirty == true, "former proposer did not mint a dead-session proposal")
    assertVisibleMatchesAccepted(follower, "former proposer new session")
    assertEq(startAsB.payload.rcConfigSeq, follower._rcConfigSeq, "descriptor seq matches accepted")
    assertEq(startAsB.payload.rcConfigEpoch, follower._rcConfigEpoch, "descriptor epoch matches accepted")

    -- Another admin starts the next session after the proposal died with SES_END.
    coord, follower = beginSharedSession()
    proposeGreedAsFollower(coord, follower)
    resetCaptured()
    assertTrue(Sync:EndSession("manual", true), "coordinator broadcasts SES_END for the A-starts case")
    endMsg = lastOfType(Sync.MSG.SES_END)
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionEnd("Tester-Garona", endMsg.payload)
    end)
    function Sync:_Now()
        return 200
    end
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    setActive(coord)
    installHarness()
    resetCaptured()
    assertTrue(Sync:StartSession(coord:GetProfileId()) ~= nil, "Admin A starts the next session")
    driveResponderStatuses("Tester-Garona", { { player = ADMIN_B, profile = follower } })
    local startAsA = lastOfType(Sync.MSG.SES_START)
    assertTrue(startAsA ~= nil, "Admin A announced SES_START")
    assertFalse(hasGreedBis(startAsA.payload.rcLootCouncilIntegration), "Admin A's descriptor is Need-only")
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync:HandleSessionStart("Tester-Garona", startAsA.payload)
    end)
    assertVisibleMatchesAccepted(follower, "follower after another admin starts")
    assertTrue(cfgEqual(coord:GetRCLootCouncilIntegrationConfig(), follower:GetRCLootCouncilIntegrationConfig()), "both accepted configs match")

    -- Session change to a different sessionId discards the old in-session proposal.
    coord, follower = beginSharedSession()
    proposeGreedAsFollower(coord, follower)
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionStart("Tester-Garona", {
            sessionId = "SES2",
            profileId = follower:GetProfileId(),
            coordinator = "Tester-Garona",
            coordEpoch = 200,
            rcConfigEpoch = 100,
            rcConfigSeq = 4,
            rcLootCouncilIntegration = coord:GetRCLootCouncilIntegrationConfig(),
            authorMax = {},
            helpers = {},
        })
    end)
    assertEq(Sync.state.sessionId, "SES2", "follower accepted the new session")
    assertVisibleMatchesAccepted(follower, "after session_changed SES_START")
    assertTrue(Sync.state.active == true, "new session is active")
    assertTrue(cfgEqual(
        follower:GetEditableRCLootCouncilIntegrationConfig(),
        follower:GetRCLootCouncilIntegrationConfig()
    ), "active new session Settings match accepted Need-only")

    -- Session change without an advertised RC blob still drops the dead proposal.
    coord, follower = beginSharedSession()
    proposeGreedAsFollower(coord, follower)
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionStart("Tester-Garona", {
            sessionId = "SES2",
            profileId = follower:GetProfileId(),
            coordinator = "Tester-Garona",
            coordEpoch = 200,
            authorMax = {},
            helpers = {},
        })
    end)
    assertEq(Sync.state.sessionId, "SES2", "follower accepted the blob-less new session")
    assertVisibleMatchesAccepted(follower, "after blob-less session_changed SES_START")
    assertTrue(Sync.state.active == true, "blob-less new session is active")

    -- Accepted SET before session end remains the live configuration.
    coord, follower = beginSharedSession()
    local req = proposeGreedAsFollower(coord, follower)
    resetCaptured()
    Sync:HandleRCConfigRequest(ADMIN_B, req.payload)
    local setMsg = lastOfType(Sync.MSG.RC_CONFIG_SET)
    assertTrue(setMsg ~= nil, "coordinator serialized RC_CONFIG_SET")
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleRCConfigSet("Tester-Garona", setMsg.payload)
    end)
    assertTrue(follower:IsBisQualifyingResponse("Greed", greedMeta()), "SET makes Greed award-time BiS")
    assertEq(follower:GetProposedRCLootCouncilIntegrationConfig(), nil, "SET clears the pending proposal")
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    Sync.state.active = true
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.sessionId = "SES1"
    Sync.state.profileId = coord:GetProfileId()
    Sync.state.coordEpoch = 100
    resetCaptured()
    assertTrue(Sync:EndSession("manual", true), "coordinator ends after accepted SET")
    endMsg = lastOfType(Sync.MSG.SES_END)
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionEnd("Tester-Garona", endMsg.payload)
    end)
    assertTrue(follower:IsBisQualifyingResponse("Greed", greedMeta()), "accepted Greed survives session end")
    assertTrue(hasGreedBis(follower:GetEditableRCLootCouncilIntegrationConfig()), "Settings keep accepted Greed")
    assertTrue(cfgEqual(
        follower:GetEditableRCLootCouncilIntegrationConfig(),
        follower:GetRCLootCouncilIntegrationConfig()
    ), "accepted Greed Settings match award-time after SES_END")
    assertEq(follower:GetProposedRCLootCouncilIntegrationConfig(), nil, "no pending remains after accepted SET + SES_END")

    -- Failed RC_CONFIG_REQ still discards immediately, and session end stays empty.
    coord, follower = beginSharedSession()
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[follower:GetProfileId()] = follower
    SF.LootHelperComm = {
        Send = function()
            return false
        end,
    }
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        local ok, err = follower:AddRCLootCouncilBisResponse({
            text = "Greed",
            typeCode = "default",
            responseId = 2,
            isAwardReason = false,
        })
        assertFalse(ok, "failed REQ does not report success")
        assertEq(err, "send failed", "failed REQ surfaces send failed")
    end)
    assertEq(follower:GetProposedRCLootCouncilIntegrationConfig(), nil, "failed REQ discards the proposal")
    assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "failed REQ is not award-time Greed")
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    installHarness()
    resetCaptured()
    Sync.state.active = true
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.sessionId = "SES1"
    Sync.state.profileId = coord:GetProfileId()
    Sync.state.coordEpoch = 100
    assertTrue(Sync:EndSession("manual", true), "session can end after failed REQ")
    endMsg = lastOfType(Sync.MSG.SES_END)
    PLAYER = ADMIN_B
    withLocalProfile(follower, function()
        Sync.state.active = true
        Sync.state.sessionId = "SES1"
        Sync.state.profileId = follower:GetProfileId()
        Sync.state.coordinator = "Tester-Garona"
        Sync.state.coordEpoch = 100
        Sync.state.isCoordinator = false
        Sync:HandleSessionEnd("Tester-Garona", endMsg.payload)
    end)
    assertVisibleMatchesAccepted(follower, "after failed REQ and SES_END")

    -- Intentional out-of-session dirty drafts from the previous pass still survive session reset.
    coord, follower = beginSharedSession()
    PLAYER = "Tester-Garona"
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    assertTrue(Sync:EndSession("manual", false), "prior session ended before the dirty edit")
    PLAYER = ADMIN_B
    SF.lootHelperDB.profiles[follower:GetProfileId()] = follower
    setActive(follower)
    assertTrue(addGreed(follower), "out-of-session dirty edit still works")
    assertEq(follower._rcConfigDirty, true, "out-of-session edit is dirty")
    assertTrue(follower:GetProposedRCLootCouncilIntegrationConfig() ~= nil, "dirty unpublished proposal is kept")
    assertFalse(follower:IsBisQualifyingResponse("Greed", greedMeta()), "dirty Greed is not award-time accepted")
    Sync.state.profileId = follower:GetProfileId()
    Sync.state.active = false
    Sync:_ResetSessionState("post-dirty-reset")
    assertEq(follower._rcConfigDirty, true, "session reset does not drop an out-of-session dirty draft")
    assertTrue(follower:GetProposedRCLootCouncilIntegrationConfig() ~= nil, "dirty proposal survives _ResetSessionState")
    assertTrue(hasGreedBis(follower:GetEditableRCLootCouncilIntegrationConfig()), "Settings still show the unpublished dirty Greed")

    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testPendingRCProposalDoesNotSurviveSessionEnd()

function testTakeoverRCAuthorityWithoutPostEdit()
    loadModule("SpectrumFederation/modules/LootHelperSync/09_AdminConvergence.lua")
    loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")

    local ADMIN_C = "AdminC-Garona"
    local nonce = 0
    local deferred = {}
    local captured = {}

    local function greedMeta()
        return { typeCode = "default", responseId = 2, isAwardReason = false }
    end

    local function lastOfType(msgType)
        local found
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                found = captured[i]
            end
        end
        return found
    end

    local function countOfType(msgType)
        local n = 0
        for i = 1, #captured do
            if captured[i].msgType == msgType then
                n = n + 1
            end
        end
        return n
    end

    local function resetCaptured()
        captured = {}
        SF.LootHelperComm = {
            Send = function(_, channel, msgType, payload, dist, target)
                captured[#captured + 1] = {
                    channel = channel,
                    msgType = msgType,
                    payload = payload,
                    dist = dist,
                    target = target,
                }
                return true
            end,
        }
    end

    local function installHarness()
        nonce = 0
        deferred = {}
        function Sync:_NextNonce(tag)
            nonce = nonce + 1
            return tostring(tag or "N") .. "-" .. tostring(nonce)
        end
        function Sync:_ResetSessionSafeMode()
        end
        function Sync:_ResetLocalSafeMode()
        end
        function Sync:_ApplySessionSafeModeFromPayload()
        end
        function Sync:EnsureHeartbeatMonitor()
            return false
        end
        function Sync:StopHeartbeatSender()
        end
        function Sync:NewRequestId()
            nonce = nonce + 1
            return "REQ-TAKEOVER-" .. tostring(nonce)
        end
        function Sync:GetPeer(nameRealm)
            self.state.peers = self.state.peers or {}
            local peer = self.state.peers[nameRealm]
            if not peer then
                peer = { name = nameRealm, inGroup = true }
                self.state.peers[nameRealm] = peer
            end
            peer.inGroup = true
            return peer
        end
        function Sync:SetPeerSyncState()
        end
        function Sync:RegisterRequest()
            return true
        end
        function Sync:RunWithJitter(_, _, fn)
            if type(fn) == "function" then
                fn()
            end
        end
        function Sync:RunAfter(delaySec, fn)
            if type(fn) ~= "function" then
                return
            end
            delaySec = tonumber(delaySec) or 0
            if delaySec <= 0 then
                fn()
                return
            end
            deferred[#deferred + 1] = fn
        end
    end

    local function flushDeferred()
        local guard = 0
        while #deferred > 0 and guard < 8 do
            guard = guard + 1
            local queued = deferred
            deferred = {}
            for i = 1, #queued do
                queued[i]()
            end
        end
    end

    local function seedNeedConfig(profile)
        assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
            recordAwards = true,
            recordAllAwardTypes = false,
            allowedResponses = { "Need" },
            bisResponses = {
                { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
            },
        }, { skipPermission = true, skipSync = true }), "seed accepted Need-only RC config")
    end

    local function addGreed(profile)
        return profile:AddRCLootCouncilBisResponse({
            text = "Greed",
            typeCode = "default",
            responseId = 2,
            isAwardReason = false,
        })
    end

    local function lastGreedOutcome(profile, awardKey)
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
            if data and data.awardKey == awardKey then
                return data.outcome, data.qualified
            end
        end
    end

    local function driveAvailableAdminStatuses(coordPlayer, responders)
        local syncs = {}
        for i = 1, #captured do
            if captured[i].msgType == Sync.MSG.ADMIN_SYNC then
                syncs[#syncs + 1] = captured[i]
            end
        end
        for i = 1, #syncs do
            local target = syncs[i].target
            local responder
            for j = 1, #responders do
                if responders[j].player == target then
                    responder = responders[j]
                    break
                end
            end
            if responder then
                local previous = PLAYER
                PLAYER = responder.player
                withLocalProfile(responder.profile, function()
                    Sync:HandleAdminSync(coordPlayer, syncs[i].payload)
                end)
                PLAYER = coordPlayer
                local statusMsg = lastOfType(Sync.MSG.ADMIN_STATUS)
                assertTrue(statusMsg ~= nil, "present admin replied ADMIN_STATUS")
                Sync:HandleAdminStatus(responder.player, statusMsg.payload)
                PLAYER = previous
            end
        end
        flushDeferred()
    end

    local function receiveReannounce(playerId, follower, coordinatorName, payload)
        local previous = PLAYER
        PLAYER = playerId
        withLocalProfile(follower, function()
            Sync.state.active = true
            Sync.state.isCoordinator = false
            Sync.state.coordinator = coordinatorName
            Sync.state._sentJoinStatusForSessionId = nil
            Sync.state._sentJoinStatusType = nil
            Sync.state._profileReqInFlight = nil
            Sync.state.heartbeat = { lastCatchupAt = nil }
            Sync:HandleSessionReannounce(coordinatorName, payload)
        end)
        PLAYER = previous
    end

    local function restoreCoordinator(coordProfile, coordPlayer)
        PLAYER = coordPlayer
        SF.lootHelperDB.profiles[coordProfile:GetProfileId()] = coordProfile
        setActive(coordProfile)
        Sync.state.active = true
        Sync.state.isCoordinator = true
        Sync.state.coordinator = coordPlayer
        Sync.state.profileId = coordProfile:GetProfileId()
    end

    local function assertSameAccepted(a, b, label)
        assertEq(a._rcConfigEpoch, b._rcConfigEpoch, label .. " accepted rcConfigEpoch matches")
        assertEq(a._rcConfigSeq, b._rcConfigSeq, label .. " accepted rcConfigSeq matches")
        assertTrue(cfgEqual(a:GetRCLootCouncilIntegrationConfig(), b:GetRCLootCouncilIntegrationConfig()), label .. " accepted RC blobs match")
    end

    local function assertSameGreedAward(a, b, awardKeySuffix)
        releaseAutomaticBisRepairs()
        local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700006101-" .. awardKeySuffix,
            response = "Greed",
            responseID = 2,
        }))
        local okA = runAsAutomaticBisWriter(function()
            return a:TryAddRCLootCouncilAward(canon)
        end)
        local okB = runAsAutomaticBisWriter(function()
            return b:TryAddRCLootCouncilAward(canon)
        end)
        assertEq(okB, okA, awardKeySuffix .. " recording decision matches")
        local outcomeA, qualA = lastGreedOutcome(a, canon.awardKey)
        local outcomeB, qualB = lastGreedOutcome(b, canon.awardKey)
        assertEq(qualB, qualA, awardKeySuffix .. " qualification matches")
        assertEq(outcomeB, outcomeA, awardKeySuffix .. " BIS_OUTCOME matches")
        return okA, qualA
    end

    local function beginSharedG0()
        local coordA = makeProfile("RC Takeover Auth A")
        addMember(coordA, WINNER)
        addMember(coordA, ADMIN_B)
        addMember(coordA, ADMIN_C)
        assertTrue(coordA:AddAdminMemberId(ADMIN_B, { skipPermission = true, skipBroadcast = true }), "Admin B shares the profile")
        assertTrue(coordA:AddAdminMemberId(ADMIN_C, { skipPermission = true, skipBroadcast = true }), "Admin C shares the profile")
        seedNeedConfig(coordA)
        setActive(coordA)
        startSessionOn(coordA)
        Sync.state.coordinator = PLAYER
        Sync.state.isCoordinator = true
        Sync.state.coordEpoch = 100
        coordA._rcConfigSeq = 4
        coordA._rcConfigEpoch = 100
        Sync.state.rcConfigSeq = 4
        assertTrue(coordA:TryAddRCLootCouncilAward(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700006100-prior",
            response = "Need",
            responseID = 1,
        }))), "shared complete logs include a Need award")
        return coordA
    end

    local function takeoverAsB(staleB, reason)
        PLAYER = ADMIN_B
        SF.lootHelperDB.profiles[staleB:GetProfileId()] = staleB
        setActive(staleB)
        installHarness()
        resetCaptured()
        local oldEpoch = tonumber(Sync.state.coordEpoch) or 0
        assertTrue(Sync:TakeoverSession(Sync.state.sessionId, staleB:GetProfileId(), reason, {
            rerunAdminConvergence = true,
        }), "Admin B takes over with admin convergence")
        assertTrue(Sync.state.isCoordinator, "Admin B is coordinator after takeover")
        assertTrue(Sync.state.coordEpoch > oldEpoch, "takeover bumps live coordEpoch")
        return oldEpoch
    end

    -- Case A: stale takeover coordinator must adopt a newer accepted peer before any new edit.
    resetEnv()
    installHarness()
    function Sync:_Now()
        return 100
    end
    local coordA = beginSharedG0()
    local staleB = cloneProfileAs("RC Takeover Auth B", coordA)
    assertEq(staleB._rcConfigSeq, 4, "Case A Admin B cloned at G0 seq 4")
    resetCaptured()
    assertTrue(addGreed(coordA), "Case A coordinator A accepts Greed as BiS")
    local liveSet = lastOfType(Sync.MSG.RC_CONFIG_SET)
    assertTrue(liveSet ~= nil, "Case A Session 1 published RC_CONFIG_SET G1")
    assertEq(coordA._rcConfigSeq, 5, "Case A accepted seq advanced to 5")
    assertEq(coordA._rcConfigEpoch, 100, "Case A accepted epoch stays 100")
    local peerC = cloneProfileAs("RC Takeover Auth C", coordA)
    assertTrue(peerC:IsBisQualifyingResponse("Greed", greedMeta()), "Case A Admin C holds G1")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case A Admin B missed G1")
    function Sync:_Now()
        return 200
    end
    local oldEpoch = takeoverAsB(staleB, "coord-offline-stale")
    driveAvailableAdminStatuses(ADMIN_B, { { player = ADMIN_C, profile = peerC } })
    local reannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
    assertTrue(reannounce ~= nil, "Case A takeover reannounced the session")
    assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), 0, "Case A did not fan out PROFILE_SNAPSHOT for RC config")
    assertEq(countOfType(Sync.MSG.RC_CONFIG_SET), 0, "Case A did not mint a new RC SET merely because takeover occurred")
    assertEq(staleB._rcConfigEpoch, 100, "Case A adopted previously accepted epoch 100")
    assertEq(staleB._rcConfigSeq, 5, "Case A adopted previously accepted seq 5")
    assertTrue(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case A takeover coordinator now holds G1")
    receiveReannounce(ADMIN_C, peerC, ADMIN_B, reannounce.payload)
    restoreCoordinator(staleB, ADMIN_B)
    assertSameAccepted(staleB, peerC, "Case A after takeover")
    assertEq(reannounce.payload.rcConfigEpoch, 100, "Case A SES_REANNOUNCE advertises accepted epoch 100")
    assertEq(reannounce.payload.rcConfigSeq, 5, "Case A SES_REANNOUNCE advertises accepted seq 5")
    local recorded, qualified = assertSameGreedAward(staleB, peerC, "case-a")
    assertTrue(recorded, "Case A Greed award records after G1 authority")
    assertEq(qualified, true, "Case A Greed qualifies after G1 authority")

    -- Case D: after takeover authority, a deliberate coordinator edit still publishes normally.
    restoreCoordinator(staleB, ADMIN_B)
    resetCaptured()
    assertTrue(staleB:AddRCLootCouncilAllowedResponse("Offspec"), "Case D new coordinator deliberately edits RC settings")
    local postEditSet = lastOfType(Sync.MSG.RC_CONFIG_SET)
    assertTrue(postEditSet ~= nil, "Case D published RC_CONFIG_SET for the live edit")
    assertTrue(postEditSet.payload.coordEpoch > oldEpoch, "Case D SET uses the takeover session epoch")
    assertEq(postEditSet.payload.seq, 6, "Case D increments seq from the adopted generation")
    PLAYER = ADMIN_C
    withLocalProfile(peerC, function()
        Sync:HandleRCConfigSet(ADMIN_B, postEditSet.payload)
    end)
    PLAYER = ADMIN_B
    assertSameAccepted(staleB, peerC, "Case D after live edit")
    assertEq(peerC._rcConfigEpoch, postEditSet.payload.coordEpoch, "Case D peer stores the new accepted epoch")
    assertEq(staleB._rcConfigSeq, 6, "Case D coordinator accepted seq is 6")

    -- Case B: takeover does not mint when the new coordinator already holds current G1.
    resetEnv()
    installHarness()
    function Sync:_Now()
        return 100
    end
    coordA = beginSharedG0()
    resetCaptured()
    assertTrue(addGreed(coordA), "Case B coordinator A accepts Greed as BiS")
    local currentB = cloneProfileAs("RC Takeover Current B", coordA)
    peerC = cloneProfileAs("RC Takeover Current C", coordA)
    assertEq(currentB._rcConfigSeq, 5, "Case B Admin B already holds G1")
    function Sync:_Now()
        return 200
    end
    takeoverAsB(currentB, "coord-offline-current")
    driveAvailableAdminStatuses(ADMIN_B, { { player = ADMIN_C, profile = peerC } })
    reannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
    assertTrue(reannounce ~= nil, "Case B takeover reannounced the session")
    assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), 0, "Case B did not fan out PROFILE_SNAPSHOT for RC config")
    assertEq(countOfType(Sync.MSG.RC_CONFIG_SET), 0, "Case B did not mint another RC generation")
    assertEq(currentB._rcConfigEpoch, 100, "Case B kept accepted epoch 100")
    assertEq(currentB._rcConfigSeq, 5, "Case B kept accepted seq 5")
    receiveReannounce(ADMIN_C, peerC, ADMIN_B, reannounce.payload)
    restoreCoordinator(currentB, ADMIN_B)
    assertSameAccepted(currentB, peerC, "Case B after takeover")
    recorded, qualified = assertSameGreedAward(currentB, peerC, "case-b")
    assertTrue(recorded, "Case B Greed still records")
    assertEq(qualified, true, "Case B Greed still qualifies")

    -- Case C: unpublished/dirty peer contents are not takeover authority.
    resetEnv()
    installHarness()
    function Sync:_Now()
        return 100
    end
    coordA = beginSharedG0()
    staleB = cloneProfileAs("RC Takeover Dirty B", coordA)
    local dirtyC = cloneProfileAs("RC Takeover Dirty C", coordA)
    PLAYER = ADMIN_C
    SF.lootHelperDB.profiles[dirtyC:GetProfileId()] = dirtyC
    setActive(dirtyC)
    Sync.state.active = false
    Sync.state.isCoordinator = false
    assertTrue(addGreed(dirtyC), "Case C Admin C has an unpublished Greed draft")
    assertEq(dirtyC._rcConfigDirty, true, "Case C Admin C is dirty")
    assertEq(dirtyC._rcConfigSeq, 4, "Case C dirty draft stays on seq 4")
    assertFalse(dirtyC:IsBisQualifyingResponse("Greed", greedMeta()), "Case C unpublished Greed is not accepted")
    function Sync:_Now()
        return 200
    end
    takeoverAsB(staleB, "coord-offline-dirty")
    driveAvailableAdminStatuses(ADMIN_B, { { player = ADMIN_C, profile = dirtyC } })
    reannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
    assertTrue(reannounce ~= nil, "Case C takeover reannounced the session")
    assertEq(countOfType(Sync.MSG.RC_CONFIG_SET), 0, "Case C did not mint from a dirty peer")
    local dirtyStatus
    for i = 1, #captured do
        if captured[i].msgType == Sync.MSG.ADMIN_STATUS then
            dirtyStatus = captured[i]
        end
    end
    assertTrue(dirtyStatus ~= nil, "Case C Admin C sent ADMIN_STATUS")
    assertEq(dirtyStatus.payload.rcConfigDirty, true, "Case C ADMIN_STATUS reports unpublished dirty")
    assertEq(staleB._rcConfigSeq, 4, "Case C coordinator stayed on accepted G0")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case C dirty peer did not become accepted Greed")
    receiveReannounce(ADMIN_C, dirtyC, ADMIN_B, reannounce.payload)
    restoreCoordinator(staleB, ADMIN_B)
    assertEq(staleB._rcConfigSeq, 4, "Case C accepted seq remains G0 after reannounce")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case C award-time still uses accepted Need-only")

    -- Case E: authorized newer holder joining after takeover still converges.
    resetEnv()
    installHarness()
    function Sync:_Now()
        return 100
    end
    coordA = beginSharedG0()
    staleB = cloneProfileAs("RC Takeover Late B", coordA)
    resetCaptured()
    assertTrue(addGreed(coordA), "Case E coordinator A accepts Greed as BiS")
    peerC = cloneProfileAs("RC Takeover Late C", coordA)
    assertTrue(peerC:IsBisQualifyingResponse("Greed", greedMeta()), "Case E Admin C holds G1 before takeover")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case E Admin B missed G1")
    function Sync:_Now()
        return 200
    end
    takeoverAsB(staleB, "coord-offline-late")
    driveAvailableAdminStatuses(ADMIN_B, {})
    reannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
    assertTrue(reannounce ~= nil, "Case E takeover reannounced without Admin C")
    assertEq(staleB._rcConfigSeq, 4, "Case E coordinator still has G0 before the late join")
    assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case E G0 is still Need-only before the late join")
    resetCaptured()
    receiveReannounce(ADMIN_C, peerC, ADMIN_B, reannounce.payload)
    local haveProfile = lastOfType(Sync.MSG.HAVE_PROFILE)
    assertTrue(haveProfile ~= nil, "Case E late admin sent HAVE_PROFILE on the join path")
    assertEq(haveProfile and haveProfile.payload and haveProfile.payload.rcConfigSeq, 5, "Case E HAVE_PROFILE advertises accepted seq 5")
    assertEq(haveProfile and haveProfile.payload and haveProfile.payload.rcConfigEpoch, 100, "Case E HAVE_PROFILE advertises accepted epoch 100")
    assertEq(haveProfile and haveProfile.payload and haveProfile.payload.rcConfigDirty, false, "Case E HAVE_PROFILE is not a dirty draft")
    restoreCoordinator(staleB, ADMIN_B)
    if haveProfile then
        Sync:HandleHaveProfile(ADMIN_C, haveProfile.payload)
    end
    local lateReannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
    assertTrue(lateReannounce ~= nil, "Case E coordinator reannounced after adopting the late newer holder")
    assertEq(staleB._rcConfigSeq, 5, "Case E coordinator adopted G1 from the late join")
    assertEq(staleB._rcConfigEpoch, 100, "Case E adopted accepted epoch 100 rather than minting")
    assertTrue(staleB:IsBisQualifyingResponse("Greed", greedMeta()), "Case E coordinator now holds G1")
    if lateReannounce then
        receiveReannounce(ADMIN_C, peerC, ADMIN_B, lateReannounce.payload)
    end
    assertSameAccepted(staleB, peerC, "Case E after late join")
    recorded, qualified = assertSameGreedAward(staleB, peerC, "case-e")
    assertTrue(recorded, "Case E Greed records after late convergence")
    assertEq(qualified, true, "Case E Greed qualifies after late convergence")
    assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), 0, "Case E did not fan out PROFILE_SNAPSHOT for RC config")

    local function lastNeedLogs(statusOnly)
        local found
        for i = 1, #captured do
            if captured[i].msgType == Sync.MSG.NEED_LOGS then
                local so = captured[i].payload and captured[i].payload.statusOnly == true
                if statusOnly == true then
                    if so then
                        found = captured[i]
                    end
                elseif not so then
                    found = captured[i]
                end
            end
        end
        return found
    end

    local function payloadHasGreed(blob)
        if type(blob) ~= "table" or type(blob.bisResponses) ~= "table" then
            return false
        end
        for i = 1, #blob.bisResponses do
            if blob.bisResponses[i] and blob.bisResponses[i].text == "Greed" then
                return true
            end
        end
        return false
    end

    local function installJoinLogRepair()
        function Sync:RegisterRequest(requestId, kind, target, meta)
            if type(requestId) ~= "string" or requestId == "" then
                return false
            end
            self.state.requests = self.state.requests or {}
            meta = type(meta) == "table" and meta or {}
            self.state.requests[requestId] = {
                id = requestId,
                kind = kind,
                meta = meta,
                targets = { target },
            }
            if kind == "NEED_LOGS" and SF.LootHelperComm then
                SF.LootHelperComm:Send("CONTROL", self.MSG.NEED_LOGS, {
                    sessionId = meta.sessionId or self.state.sessionId,
                    profileId = meta.profileId or self.state.profileId,
                    requestId = requestId,
                    missing = {
                        {
                            author = meta.author,
                            fromCounter = meta.fromCounter,
                            toCounter = meta.toCounter,
                            exactAuthor = meta.exactAuthor == true or nil,
                        },
                    },
                    integrityRepair = meta.integrityRepair == true or nil,
                }, "WHISPER", target, "NORMAL")
            end
            return true
        end
    end

    local function driveLateJoinNeedLogs(label, mode)
        resetEnv()
        installHarness()
        function Sync:_Now()
            return 100
        end
        coordA = beginSharedG0()
        staleB = cloneProfileAs(label .. " B", coordA)
        resetCaptured()
        assertTrue(addGreed(coordA), label .. " coordinator A accepts Greed as BiS")
        peerC = cloneProfileAs(label .. " C", coordA)
        assertTrue(peerC:IsBisQualifyingResponse("Greed", greedMeta()), label .. " Admin C holds G1 before takeover")
        assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), label .. " Admin B missed G1")

        local gapCanon
        if mode == "missing" then
            PLAYER = ADMIN_B
            SF.lootHelperDB.profiles[staleB:GetProfileId()] = staleB
            setActive(staleB)
            gapCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
                id = "1700006102-gap-" .. label,
                response = "Need",
                responseID = 1,
            }))
            assertTrue(staleB:TryAddRCLootCouncilAward(gapCanon), label .. " Admin B has one extra Need award C does not have")
            assertTrue(#(staleB:GetLootLogs() or {}) > #(peerC:GetLootLogs() or {}), label .. " C has a genuine missing-log range vs B")
        end

        function Sync:_Now()
            return 200
        end
        takeoverAsB(staleB, "coord-offline-need-logs-" .. label)
        driveAvailableAdminStatuses(ADMIN_B, {})
        reannounce = lastOfType(Sync.MSG.SES_REANNOUNCE)
        assertTrue(reannounce ~= nil, label .. " takeover reannounced without Admin C")
        assertEq(staleB._rcConfigSeq, 4, label .. " coordinator still has G0 before the late join")
        assertFalse(staleB:IsBisQualifyingResponse("Greed", greedMeta()), label .. " G0 is still Need-only before the late join")

        if mode == "integrity" then
            reannounce.payload.authorWindowSummary = {
                ["Tester-Garona"] = {
                    {
                        fromCounter = 1,
                        toCounter = 50,
                        count = 50,
                        maxCounter = 50,
                        checksum = 999999,
                    },
                },
            }
        end

        installJoinLogRepair()
        resetCaptured()
        receiveReannounce(ADMIN_C, peerC, ADMIN_B, reannounce.payload)
        assertTrue(peerC:IsBisQualifyingResponse("Greed", greedMeta()), label .. " C retained newer accepted G1 after G0 reannounce")
        assertEq(peerC._rcConfigSeq, 5, label .. " C kept accepted seq 5")
        local handshakeNeedLogs = lastNeedLogs(true)
        assertTrue(handshakeNeedLogs ~= nil, label .. " late admin sent NEED_LOGS join status")
        assertEq(lastOfType(Sync.MSG.HAVE_PROFILE), nil, label .. " log gap/integrity used NEED_LOGS rather than HAVE_PROFILE")
        assertEq(handshakeNeedLogs.payload.statusOnly, true, label .. " join NEED_LOGS is statusOnly")
        assertEq(handshakeNeedLogs.payload.rcConfigSeq, 5, label .. " NEED_LOGS advertises accepted seq 5")
        assertEq(handshakeNeedLogs.payload.rcConfigEpoch, 100, label .. " NEED_LOGS advertises accepted epoch 100")
        assertEq(handshakeNeedLogs.payload.rcConfigDirty, false, label .. " NEED_LOGS is not a dirty draft")
        assertTrue(payloadHasGreed(handshakeNeedLogs.payload.rcLootCouncilIntegration), label .. " NEED_LOGS carries accepted Greed blob")
        local fetchNeedLogs = lastNeedLogs(false)
        if mode == "missing" then
            assertTrue(fetchNeedLogs ~= nil, label .. " ordinary log repair requested missing ranges")
            assertTrue(fetchNeedLogs.payload.statusOnly ~= true, label .. " fetch NEED_LOGS is not join-status")
        end

        restoreCoordinator(staleB, ADMIN_B)
        Sync:HandleNeedLogs(ADMIN_C, handshakeNeedLogs.payload)
        local lateReannounceNeed = lastOfType(Sync.MSG.SES_REANNOUNCE)
        assertTrue(lateReannounceNeed ~= nil, label .. " coordinator reannounced after adopting NEED_LOGS G1")
        assertEq(staleB._rcConfigSeq, 5, label .. " coordinator adopted G1 from NEED_LOGS join status")
        assertEq(staleB._rcConfigEpoch, 100, label .. " adopted accepted epoch 100 rather than minting")
        assertTrue(staleB:IsBisQualifyingResponse("Greed", greedMeta()), label .. " coordinator now holds G1")
        assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), 0, label .. " did not fan out PROFILE_SNAPSHOT for RC config")
        assertEq(countOfType(Sync.MSG.RC_CONFIG_SET), 0, label .. " did not mint a new RC generation to repair authority")

        if fetchNeedLogs then
            local joinSnapshots = countOfType(Sync.MSG.PROFILE_SNAPSHOT)
            Sync:HandleNeedLogs(ADMIN_C, fetchNeedLogs.payload)
            flushDeferred()
            local authLogs = lastOfType(Sync.MSG.AUTH_LOGS)
            assertTrue(authLogs ~= nil, label .. " ordinary repair served AUTH_LOGS")
            PLAYER = ADMIN_C
            withLocalProfile(peerC, function()
                Sync.state.active = true
                Sync.state.isCoordinator = false
                Sync.state.coordinator = ADMIN_B
                Sync:HandleAuthLogs(ADMIN_B, authLogs.payload)
            end)
            restoreCoordinator(staleB, ADMIN_B)
            assertEq(countOfType(Sync.MSG.PROFILE_SNAPSHOT), joinSnapshots, label .. " AUTH_LOGS repair did not send PROFILE_SNAPSHOT")
        end

        assertSameAccepted(staleB, peerC, label .. " after NEED_LOGS join + repair")
        recorded, qualified = assertSameGreedAward(staleB, peerC, "need-logs-" .. label)
        assertTrue(recorded, label .. " Greed records after NEED_LOGS convergence")
        assertEq(qualified, true, label .. " Greed qualifies after NEED_LOGS convergence")
    end

    driveLateJoinNeedLogs("Case F", "missing")
    driveLateJoinNeedLogs("Case G", "integrity")

    PLAYER = "Tester-Garona"
    SF.LootHelperComm = nil
end
testTakeoverRCAuthorityWithoutPostEdit()

-- ---------------------------------------------------------------------------
-- Double BiS roll protection: response, change_response, award popup
-- ---------------------------------------------------------------------------
function testDoubleBisRollProtection()
    local HEAD_LINK = "|cffa335ee|Hitem:19001::::::::80:71:::::::::|h[Test Helm]|h|r"
    local RING_LINK = "|cffa335ee|Hitem:19002::::::::80:71:::::::::|h[Test Ring]|h|r"
    local TRINKET_LINK = "|cffa335ee|Hitem:19003::::::::80:71:::::::::|h[Test Trinket]|h|r"
    local WEAPON_LINK = "|cffa335ee|Hitem:19019::::::::80:71:::::::::|h[Test Greatsword]|h|r"
    local UNKNOWN_LINK = "|cffa335ee|Hitem:99999::::::::80:71:::::::::|h[Unknown]|h|r"
    local ITEM_META = {
        ["19001"] = { loc = "INVTYPE_HEAD", class = 4, sub = 4 },
        ["19002"] = { loc = "INVTYPE_FINGER", class = 4, sub = 0 },
        ["19003"] = { loc = "INVTYPE_TRINKET", class = 4, sub = 0 },
        ["19019"] = { loc = "INVTYPE_2HWEAPON", class = 2, sub = 1 },
    }

    function GetItemInfoInstant(link)
        local text = tostring(link)
        local id = text:match("item:(%d+)") or text:match("^(%d+)$")
        local rec = ITEM_META[id]
        if not rec then
            return nil
        end
        return tonumber(id), "Armor", "Plate", rec.loc, 134400, rec.class, rec.sub
    end

    local popups = {}
    StaticPopupDialogs = {}
    function StaticPopup_Show(key, text)
        popups[#popups + 1] = { key = key, text = text }
        return { which = key }
    end

    local function countEvents(profile, eventType)
        local n = 0
        for _, log in ipairs(profile:GetLootLogs() or {}) do
            if log:GetEventType() == eventType then
                n = n + 1
            end
        end
        return n
    end

    local function warningCount(needle)
        local n = 0
        for i = 1, #printed do
            if printed[i][1] == "warn" and printed[i][2]:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    local lootTable = {}
    local function installCouncil(entries)
        lootTable = entries
        _G.RCLootCouncil = {
            masterLooter = PLAYER,
            GetML = function()
                return true, PLAYER
            end,
            GetLootTable = function()
                return lootTable
            end,
            GetResponse = function(_, typeCode, responseId)
                if tonumber(responseId) == 1 and (typeCode == "default" or typeCode == nil) then
                    return { text = "Need" }
                end
                if tonumber(responseId) == 2 then
                    return { text = "Upgrade" }
                end
                if tonumber(responseId) == 1 and typeCode == "WEAPON" then
                    return { text = "Weapon Need" }
                end
                return { text = "Other" }
            end,
            db = {
                profile = {
                    awardReasons = {
                        { text = "Disenchant", sort = 405 },
                    },
                },
            },
        }
    end

    local function sessionEntry(link, typeCode, candidates, history)
        return {
            link = link,
            typeCode = typeCode,
            candidates = candidates,
            history = history,
        }
    end

    local function candidateMap(responseId, realResponse)
        return {
            [WINNER] = {
                response = responseId,
                real_response = realResponse,
            },
        }
    end

    local function addNeed(profile, typeCode, responseId, text, isAwardReason)
        return profile:AddRCLootCouncilBisResponse({
            text = text,
            typeCode = isAwardReason and nil or (typeCode or "default"),
            responseId = responseId,
            isAwardReason = isAwardReason and true or false,
        })
    end

    local function route(command, data, sender, distribution)
        function Integration.ResolveLibraries()
            return passthroughLibs(function()
                return true, command, data
            end)
        end
        return Integration.HandleIncomingMessage("RCLC", "payload", distribution or "RAID", sender or WINNER)
    end

    resetEnv()
    local profile = makeProfile("Double Bis")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "default", 1, "Need", false), "Need is the configured BiS response")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", candidateMap(1)),
    })
    printed = {}
    popups = {}
    local logsBefore = countRCLogs(profile) + countEvents(profile, "BIS_OUTCOME")
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "clear", "available Head response does not warn")
    assertEq(countRCLogs(profile) + countEvents(profile, "BIS_OUTCOME"), logsBefore, "selecting a response does not write BiS or loot logs")
    assertEq(#popups, 0, "a response does not open the award popup")
    assertEq(warningCount("selected Need"), 0, "available opportunity stays quiet")

    printed = {}
    popups = {}
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Need"), "clear", "popup before the award is recorded does not treat the open slot as consumed")
    assertEq(#popups, 0, "first legitimate Head win does not popup before it is recorded")
    local firstHistory = historyTable({
        id = "1700003000-30",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    assertEq(Integration.HandleHistory(PLAYER, WINNER, firstHistory, "acecomm"), "recorded", "first Head BiS award still records")
    assertEq(countEvents(profile, "BIS_OUTCOME"), 1, "first award writes one automatic outcome")
    lootTable[1].history = firstHistory
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Need"), "clear", "recorded award is not a conflict against itself")
    assertEq(#popups, 0, "first legitimate Head win does not popup after it is recorded")
    local outcomeBeforeSelfCheck = countEvents(profile, "BIS_OUTCOME")
    assertEq(outcomeBeforeSelfCheck, 1, "award popup does not write another outcome")

    local direct = profile:EvaluateRCBisConflict({
        memberId = WINNER,
        itemLink = HEAD_LINK,
        response = "Need",
        responseId = 1,
        typeCode = "default",
        isAwardReason = false,
    })
    assertTrue(direct.conflict, "without excluding the new award, the same win looks already consumed")
    local excluded = profile:EvaluateRCBisConflict({
        memberId = WINNER,
        itemLink = HEAD_LINK,
        response = "Need",
        responseId = 1,
        typeCode = "default",
        isAwardReason = false,
        excludeAwardKey = SF.LootLog.BuildRCLootCouncilCanonical(PLAYER, WINNER, firstHistory).awardKey,
    })
    assertFalse(excluded.conflict, "excluding the current award restores the pre-award opportunity")
    assertEq(countEvents(profile, "BIS_OUTCOME"), 1, "read-only conflict checks do not write outcomes")

    printed = {}
    local decodeCalls = 0
    local originalDecode = Integration.DecodeHistoryPayload
    function Integration.DecodeHistoryPayload(...)
        decodeCalls = decodeCalls + 1
        return originalDecode(...)
    end
    assertEq(route("response", { 1, { response = 1 } }, WINNER, "RAID"), "not_ml", "a group response from the candidate is rejected before inflate")
    assertEq(decodeCalls, 0, "candidate group traffic does not inflate")
    assertEq(route("response", { 1, { response = 1 } }, WINNER, "WHISPER"), "warned", "candidate response comm warns when Head is already used")
    assertEq(decodeCalls, 1, "the candidate whisper to the ML is decoded once")
    Integration.ClearBisProtectionMemory()
    assertEq(route("response", { 1, WINNER, { response = 1 } }, "Other-Garona"), "not_ml", "a forwarded response from a non-ML is rejected")
    assertEq(decodeCalls, 1, "a forged group forward does not inflate")
    assertEq(route("response", { 1, WINNER, { response = 1 } }, PLAYER), "warned", "ML-forwarded response warns for the named candidate")
    assertEq(warningCount("selected Need"), 2, "warning uses the configured response name")
    assertEq(warningCount("selected BiS"), 0, "warning does not invent a BiS response name")
    assertTrue(printed[#printed][2]:find("for Head", 1, true) ~= nil, "warning uses the friendly Head label")
    assertTrue(printed[#printed][2]:find(HEAD_LINK, 1, true) ~= nil, "warning keeps the item link")
    assertEq(route("response", { 1, { response = 1 } }, WINNER, "WHISPER"), "duplicate", "retransmitted response does not warn again")
    assertEq(warningCount("selected Need"), 2, "duplicate response traffic does not add another warning")

    local previousPlayer = PLAYER
    PLAYER = "NotAdmin-Garona"
    Integration.ClearBisProtectionMemory()
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "not_admin", "non-admins do not receive the response warning")
    assertEq(warningCount("selected Need"), 2, "non-admin evaluation does not print")
    PLAYER = previousPlayer

    assertEq(route("change_response", { 1, WINNER, 1 }, "Other-Garona"), "not_ml", "change_response from a candidate is rejected")
    assertEq(warningCount("selected Need"), 2, "rejected change_response does not warn")
    Integration.ClearBisProtectionMemory()
    assertEq(route("change_response", { 1, WINNER, 2 }, PLAYER), "not_bis", "Upgrade is not a configured BiS response")
    assertEq(route("change_response", { 1, WINNER, 1 }, PLAYER), "warned", "ML change_response to Need warns like a player selection")
    assertEq(warningCount("selected Need"), 3, "ML response change produces one new warning")

    assertEq(route("session_end", {}, "Other-Garona"), "not_ml", "session_end from a non-ML does not reset warnings")
    assertEq(route("response", { 1, { response = 1 } }, WINNER, "WHISPER"), "duplicate", "warning memory survives a forged session_end")
    assertEq(route("session_end", {}, PLAYER), "session_end", "ML session_end clears response warning memory")
    assertEq(route("response", { 1, { response = 1 } }, WINNER, "WHISPER"), "warned", "a later RC session can warn again")

    assertEq(route("response", { 1, { response = 1 } }, "Stranger-Garona", "WHISPER"), "untrusted", "unknown sender is not accepted as a candidate")
    assertEq(route("response", { 1, { response = 1 } }, "Stranger-Garona", "RAID"), "not_ml", "unknown group traffic is rejected before it is treated as a response")
    Integration.DecodeHistoryPayload = originalDecode
    assertEq(route("response", { 9, { response = 1 } }, WINNER, "WHISPER"), "unresolved", "missing RC session does not warn")
    installCouncil({
        sessionEntry(UNKNOWN_LINK, "default", candidateMap(1)),
    })
    Integration.ClearBisProtectionMemory()
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "unresolved", "unknown item classification does not warn")
    assertEq(warningCount("Unknown"), 0, "unresolved classification stays out of chat")

    -- Two copies while the opportunity is still open, then a second award.
    resetEnv()
    profile = makeProfile("Double Copy")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "default", 1, "Need", false), "copy test configures Need")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", candidateMap(1)),
        sessionEntry(HEAD_LINK, "default", candidateMap(1)),
    })
    printed = {}
    popups = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "clear", "first copy response does not consume Head")
    assertEq(Integration.HandleCandidateResponse(WINNER, { 2, { response = 1 } }), "clear", "second copy response does not consume Head")
    assertEq(warningCount("selected Need"), 0, "simultaneous responses do not warn")
    assertEq(countEvents(profile, "BIS_OUTCOME"), 0, "simultaneous responses write no outcomes")
    local copyHistory = historyTable({
        id = "1700003100-31",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    assertEq(Integration.HandleHistory(PLAYER, WINNER, copyHistory, "acecomm"), "recorded", "first copy award records")
    lootTable[1].history = copyHistory
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Need"), "clear", "first copy popup sees the pre-award slot")
    local secondHistory = historyTable({
        id = "1700003200-32",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    local logsAtSecond = countRCLogs(profile)
    assertEq(Integration.HandleHistory(PLAYER, WINNER, secondHistory, "acecomm"), "recorded", "second copy still records through history")
    lootTable[2].history = secondHistory
    popups = {}
    assertEq(Integration.HandleAwardSuccess(2, WINNER, "normal", HEAD_LINK, "Need"), "popup", "second copy award pops up for the Master Looter")
    assertEq(#popups, 1, "one popup for the conflicting award")
    assertTrue(popups[1].text:find("for the Head slot", 1, true) ~= nil, "popup names the Head slot")
    assertTrue(popups[1].text:find("no action is required", 1, true) ~= nil, "popup is informational")
    assertEq(countRCLogs(profile), logsAtSecond + 1, "popup does not create an extra RC log")
    assertEq(Integration.HandleAwardSuccess(2, WINNER, "normal", HEAD_LINK, "Need"), "duplicate", "repeated award success does not popup again")
    assertEq(#popups, 1, "duplicate award success stays at one popup")
    _G.RCLootCouncil.masterLooter = "Other-Garona"
    _G.RCLootCouncil.GetML = function()
        return false, "Other-Garona"
    end
    Integration.ClearBisProtectionMemory()
    assertEq(Integration.HandleAwardSuccess(2, WINNER, "normal", HEAD_LINK, "Need"), "not_ml", "popup stays on the Master Looter client")
    assertEq(#popups, 1, "non-ML client does not popup")

    -- Ring / trinket labels and weapon spec rules.
    resetEnv()
    profile = makeProfile("Multi Slot")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "default", 1, "Need", false), "multi-slot test configures Need")
    installCouncil({
        sessionEntry(RING_LINK, "default", candidateMap(1)),
        sessionEntry(TRINKET_LINK, "default", candidateMap(1)),
        sessionEntry(WEAPON_LINK, "default", candidateMap(1)),
    })
    local function awardItem(id, link)
        local history = historyTable({
            id = id,
            lootWon = link,
            response = "Need",
            responseID = 1,
            typeCode = "default",
        })
        assertEq(Integration.HandleHistory(PLAYER, WINNER, history, "acecomm"), "recorded", "recorded " .. id)
        return history
    end
    awardItem("1700003300-33", RING_LINK)
    awardItem("1700003400-34", RING_LINK)
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "warned", "third ring response warns once both ring opportunities are used")
    assertTrue(printed[#printed][2]:find("for Ring", 1, true) ~= nil, "ring warning does not name Ring1 or Ring2")
    assertTrue(printed[#printed][2]:find("Ring1", 1, true) == nil, "ring warning hides the internal slot id")
    awardItem("1700003500-35", TRINKET_LINK)
    awardItem("1700003600-36", TRINKET_LINK)
    Integration.ClearBisProtectionMemory()
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 2, { response = 1 } }), "warned", "trinket response warns after both trinket opportunities are used")
    assertTrue(printed[#printed][2]:find("for Trinket", 1, true) ~= nil, "trinket warning uses the friendly label")
    assertTrue(printed[#printed][2]:find("Trinket1", 1, true) == nil, "trinket warning hides the internal slot id")

    Integration.ClearBisProtectionMemory()
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 3, { response = 1 } }), "unresolved", "weapon response without a stored spec does not warn")
    assertEq(warningCount("Weapon/Off-Hand"), 0, "missing spec stays silent")
    assertTrue(profile:SetMemberSpec(WINNER, 71), "Arms spec is stored for the warrior")
    assertEq(Integration.HandleCandidateResponse(WINNER, { 3, { response = 1 } }), "clear", "Arms can still take one two-hand weapon")
    awardItem("1700003700-37", WEAPON_LINK)
    Integration.ClearBisProtectionMemory()
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 3, { response = 1 } }), "warned", "second two-hand response warns for Arms")
    assertTrue(printed[#printed][2]:find("for Weapon/Off-Hand", 1, true) ~= nil, "weapon warning uses the shared weapon label")

    -- Linked identity shares the consumed opportunity.
    resetEnv()
    profile = makeProfile("Linked Bis")
    local alt = "Alt-Garona"
    addMember(profile, WINNER)
    addMember(profile, alt)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "default", 1, "Need", false), "linked test configures Need")
    assertTrue(profile:LinkCharacters(WINNER, alt), "winner and alt share an identity")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", {
            [WINNER] = { response = 1 },
            [alt] = { response = 1 },
        }),
    })
    awardItem("1700003800-38", HEAD_LINK)
    -- awardItem records for WINNER because history winner is WINNER from historyTable... 
    -- HandleHistory uses WINNER. Re-award on the alt explicitly.
    resetEnv()
    profile = makeProfile("Linked Bis 2")
    addMember(profile, WINNER)
    addMember(profile, alt)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "default", 1, "Need", false), "linked retest configures Need")
    assertTrue(profile:LinkCharacters(WINNER, alt), "characters link before the award")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", {
            [WINNER] = { response = 1 },
        }),
    })
    local linkedHistory = historyTable({
        id = "1700003900-39",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    assertEq(Integration.HandleHistory(PLAYER, alt, linkedHistory, "acecomm"), "recorded", "alt award is recorded on the shared identity")
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "warned", "linked main is warned from the alt's consumed Head")
    assertTrue(printed[#printed][2]:find(WINNER, 1, true) ~= nil, "warning names the responding character")

    -- Button group must match. Award reasons use their own identity.
    resetEnv()
    profile = makeProfile("Context Bis")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(addNeed(profile, "WEAPON", 1, "Weapon Need", false), "only the weapon button group is BiS")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", candidateMap(1)),
    })
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "not_bis", "default response 1 does not match WEAPON response 1")
    assertEq(warningCount("selected"), 0, "mismatched button group does not warn")
    assertTrue(addNeed(profile, "default", 1, "Need", false), "default Need qualifies for the occupancy award")
    assertTrue(addNeed(profile, nil, 5, "Disenchant", true), "Disenchant award reason is BiS")
    local contextHistory = historyTable({
        id = "1700004000-40",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    assertEq(Integration.HandleHistory(PLAYER, WINNER, contextHistory, "acecomm"), "recorded", "qualifying history award still records")
    lootTable[1].candidates[WINNER].response = 2
    popups = {}
    _G.RCLootCouncil.masterLooter = PLAYER
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Disenchant"), "popup", "award-reason text qualifies without using the candidate button")
    assertEq(#popups, 1, "award reason popup is shown once")
    lootTable[1].candidates[WINNER].response = "AWARDED"
    lootTable[1].candidates[WINNER].real_response = 2
    Integration.ClearBisProtectionMemory()
    popups = {}
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Upgrade"), "not_bis", "AWARDED placeholder uses real_response and does not qualify Upgrade")

    -- Recording off, non-candidates, and text-only BiS entries.
    assertTrue(profile:SetRCLootCouncilRecordAwards(false), "recording off keeps the saved BiS list")
    Integration.ClearBisProtectionMemory()
    printed = {}
    popups = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "inactive", "response warnings stay off while recording is disabled")
    assertEq(Integration.HandleAwardSuccess(1, WINNER, "normal", HEAD_LINK, "Need"), "inactive", "award popups stay off while recording is disabled")
    assertEq(warningCount("selected"), 0, "disabled recording does not warn")
    assertEq(#popups, 0, "disabled recording does not popup")
    assertTrue(profile:SetRCLootCouncilRecordAwards(true), "recording can be turned back on")

    installCouncil({
        sessionEntry(HEAD_LINK, "default", {}),
    })
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "untrusted", "a profile member who was not offered the item is ignored")
    assertEq(route("response", { 1, WINNER, { response = 1 } }, PLAYER), "untrusted", "an ML forward for a non-candidate is ignored")
    assertEq(route("change_response", { 1, WINNER, 1 }, PLAYER), "untrusted", "change_response for a non-candidate is ignored")
    assertEq(warningCount("selected"), 0, "non-candidates do not warn")

    resetEnv()
    profile = makeProfile("Legacy Text Bis")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    assertTrue(profile:AddRCLootCouncilBisResponse("Need"), "text-only Need remains a compatibility entry")
    installCouncil({
        sessionEntry(HEAD_LINK, "default", candidateMap(1)),
    })
    local legacyHistory = historyTable({
        id = "1700004100-41",
        lootWon = HEAD_LINK,
        response = "Need",
        responseID = 1,
        typeCode = "default",
    })
    assertEq(Integration.HandleHistory(PLAYER, WINNER, legacyHistory, "acecomm"), "recorded", "text-only Need still records from history")
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "warned", "numeric response 1 matches text-only Need through the button label")
    assertTrue(printed[#printed][2]:find("selected Need", 1, true) ~= nil, "text-only warning uses the configured label")
    _G.RCLootCouncil.GetResponse = function()
        return nil
    end
    Integration.ClearBisProtectionMemory()
    printed = {}
    assertEq(Integration.HandleCandidateResponse(WINNER, { 1, { response = 1 } }), "not_bis", "text-only Need does not match when the button label cannot be resolved")
    assertEq(warningCount("selected"), 0, "unresolved button text does not warn")
end
testDoubleBisRollProtection()

-- ---------------------------------------------------------------------------
-- Single coordinator BiS writer, hidden NOT_BIS, and bonus rolls
-- ---------------------------------------------------------------------------
function countLootEvents(profile, eventType, awardKey)
    local count = 0
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        if log:GetEventType() == eventType then
            local data = log:GetEventData() or {}
            if awardKey == nil or data.awardKey == awardKey then
                count = count + 1
            end
        end
    end
    return count
end

function visibleLootEvents(profile, eventType, awardKey)
    local hidden = profile:HiddenLootLogIds()
    local count = 0
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        if log:GetEventType() == eventType and not hidden[log:GetID()] then
            local data = log:GetEventData() or {}
            if awardKey == nil or data.awardKey == awardKey then
                count = count + 1
            end
        end
    end
    return count
end

function outcomeForAward(profile, awardKey)
    for _, log in ipairs(profile:GetLootLogs() or {}) do
        local data = log:GetEventType() == "BIS_OUTCOME" and log:GetEventData()
        if data and data.awardKey == awardKey then
            return data.outcome, log
        end
    end
    return nil, nil
end

function deliverLootLog(profile, log)
    local copy = SF.LootLog.FromTable(log:ToTable())
    local ok = profile:AddLootLog(copy, { skipPermission = true, skipBroadcast = true })
    if ok and copy:GetEventType() == "RC_LOOT_COUNCIL" and profile._MaybeWriteAutomaticBisOutcome then
        profile:_MaybeWriteAutomaticBisOutcome(copy)
    end
    return ok
end

function GetItemInfoInstant(link)
    local text = tostring(link or "")
    local id = text:match("item:(%d+)")
    if id == "19001" then
        return 19001, "Armor", "Plate", "INVTYPE_HEAD", 134400, 4, 4
    end
    return nil
end

function testSingleWriterAndBonusRolls()
    local HEAD_LINK = "|cffa335ee|Hitem:19001::::::::80:71:::::::::|h[Test Helm]|h|r"
    local owners = {
        "AdminA-Garona",
        "AdminB-Garona",
        "AdminC-Garona",
        "AdminD-Garona",
    }

    local function newSession(label)
        resetEnv()
        PLAYER = owners[1]
        local coord = makeProfile(label)
        addMember(coord, WINNER)
        for i = 2, #owners do
            addMember(coord, owners[i])
            assertTrue(coord:AddAdminMemberId(owners[i], { skipPermission = true, skipBroadcast = true }), label .. " adds " .. owners[i])
        end
        setActive(coord)
        startSessionOn(coord)
        Sync.state.coordinator = owners[1]
        Sync.state.isCoordinator = false
        local peers = { coord }
        for i = 2, #owners do
            peers[i] = cloneProfileAs(label .. " " .. tostring(i), coord)
        end
        return coord, peers
    end

    local function observe(profile, owner, canonical, asCoordinator)
        local previous = PLAYER
        PLAYER = owner
        Sync.state.isCoordinator = asCoordinator == true
        Sync.state.coordinator = owners[1]
        local ok, err = profile:TryAddRCLootCouncilAward(canonical)
        PLAYER = previous
        return ok, err
    end

    -- Four admins, non-BiS. Only the coordinator persists one hidden NOT_BIS.
    local coord, peers = newSession("NotBis")
    local notBisCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006100-1",
        response = "Greed",
        responseID = 2,
    }))
    for i = 2, 4 do
        local ok, err = observe(peers[i], owners[i], notBisCanon, false)
        assertTrue(ok, "admin " .. tostring(i) .. " records the non-BiS RC award (" .. tostring(err) .. ")")
        assertEq(countLootEvents(peers[i], "RC_LOOT_COUNCIL", notBisCanon.awardKey), 1, "observer stores one RC row")
        assertEq(countLootEvents(peers[i], "BIS_OUTCOME", notBisCanon.awardKey), 0, "observer does not write BIS_OUTCOME")
    end
    PLAYER = owners[1]
    Sync.state.isCoordinator = true
    local peerRc
    for _, log in ipairs(peers[2]:GetLootLogs() or {}) do
        if log:GetEventType() == "RC_LOOT_COUNCIL" and log:GetEventData().awardKey == notBisCanon.awardKey then
            peerRc = log
        end
    end
    assertTrue(deliverLootLog(coord, peerRc), "coordinator receives the RC award through sync")
    assertEq(countLootEvents(coord, "RC_LOOT_COUNCIL", notBisCanon.awardKey), 1, "coordinator stores one RC row")
    assertEq(countLootEvents(coord, "BIS_OUTCOME", notBisCanon.awardKey), 1, "coordinator stores one NOT_BIS outcome")
    assertEq(outcomeForAward(coord, notBisCanon.awardKey), "NOT_BIS", "automatic non-BiS outcome is NOT_BIS")
    assertEq(visibleLootEvents(coord, "BIS_OUTCOME", notBisCanon.awardKey), 0, "NOT_BIS is hidden in Loot Logs")
    local beforeLogs = #(coord:GetLootLogs() or {})
    assertEq(coord:ReconcileInsertedRCAwards({ notBisCanon.awardKey }), 0, "reconcile does not append a second outcome")
    assertEq(#(coord:GetLootLogs() or {}), beforeLogs, "reconcile leaves historical rows untouched")

    -- Failover reprocess keeps the original outcome.
    local successor = cloneProfileAs("NotBis Successor", coord)
    PLAYER = owners[2]
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[2]
    assertEq(select(2, successor:TryAddRCLootCouncilAward(notBisCanon)), "duplicate", "successor does not create a second RC row")
    local rcLog
    for _, log in ipairs(successor:GetLootLogs() or {}) do
        if log:GetEventType() == "RC_LOOT_COUNCIL" then
            rcLog = log
        end
    end
    assertEq(select(2, successor:ApplyRCAutoBisOutcome(rcLog, notBisCanon)), "outcome_exists", "takeover does not append another outcome")
    assertEq(countLootEvents(successor, "BIS_OUTCOME", notBisCanon.awardKey), 1, "failover keeps one BIS_OUTCOME")

    -- BiS award: coordinator differs from the RC master looter and writes one ASSIGNED row.
    coord, peers = newSession("BisAward")
    Sync.state.isCoordinator = true
    assertTrue(coord:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = true,
        allowedResponses = {},
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "Need qualifies as BiS")
    for i = 2, 4 do
        peers[i] = cloneProfileAs("BisAward " .. tostring(i), coord)
    end
    local bisCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006200-2",
        response = "Need",
        responseID = 1,
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    for i = 2, 4 do
        assertTrue(observe(peers[i], owners[i], bisCanon, false), "admin " .. tostring(i) .. " records the BiS RC award")
        assertEq(countLootEvents(peers[i], "BIS_OUTCOME", bisCanon.awardKey), 0, "non-coordinator skips the BiS outcome")
    end
    PLAYER = owners[1]
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[1]
    peerRc = nil
    for _, log in ipairs(peers[4]:GetLootLogs() or {}) do
        if log:GetEventType() == "RC_LOOT_COUNCIL" and log:GetEventData().awardKey == bisCanon.awardKey then
            peerRc = log
        end
    end
    assertTrue(deliverLootLog(coord, peerRc), "coordinator derives the BiS outcome from the synced RC award")
    assertEq(countLootEvents(coord, "RC_LOOT_COUNCIL", bisCanon.awardKey), 1, "one RC row for the BiS award")
    assertEq(countLootEvents(coord, "BIS_OUTCOME", bisCanon.awardKey), 1, "one BIS_OUTCOME for the BiS award")
    local bisOutcome, bisLog = outcomeForAward(coord, bisCanon.awardKey)
    assertEq(bisOutcome, "ASSIGNED", "coordinator assigns the BiS item")
    assertTrue(bisLog:GetAuthor() ~= AWARDER, "BiS outcome author is the Spectrum coordinator, not the RC master looter")
    assertEq(visibleLootEvents(coord, "BIS_OUTCOME", bisCanon.awardKey), 1, "ASSIGNED stays visible")

    local overflowCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006201-3",
        response = "Need",
        responseID = 1,
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    assertTrue(observe(coord, owners[1], overflowCanon, true), "coordinator records the overflow helm")
    assertEq(outcomeForAward(coord, overflowCanon.awardKey), "OVERFLOW", "second helm is overflow")
    assertEq(visibleLootEvents(coord, "BIS_OUTCOME", overflowCanon.awardKey), 1, "OVERFLOW stays visible")

    local unknownCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006202-4",
        response = "Need",
        responseID = 1,
        lootWon = "|cffa335ee|Hitem:99999::::::::80:71:::::::::|h[Unknown]|h|r",
    }))
    assertTrue(observe(coord, owners[1], unknownCanon, true), "coordinator records the unresolved item")
    assertEq(outcomeForAward(coord, unknownCanon.awardKey), "UNRESOLVED", "unknown item is unresolved")
    assertEq(visibleLootEvents(coord, "BIS_OUTCOME", unknownCanon.awardKey), 1, "UNRESOLVED stays visible")

    -- Legacy duplicate rows stay stored and collapse in the log view.
    resetEnv()
    PLAYER = owners[1]
    local legacy = makeProfile("Legacy Dupes")
    addMember(legacy, WINNER)
    setActive(legacy)
    startSessionOn(legacy)
    Sync.state.isCoordinator = false
    local legacyCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006300-5",
        response = "Greed",
    }))
    local legacyRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(legacyCanon), {
        profile = legacy,
        author = AWARDER,
        timestamp = legacyCanon.timestamp,
        externalId = legacyCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(legacy:AddLootLog(legacyRc, { skipPermission = true, skipBroadcast = true }), "legacy RC row is stored")
    assertEq(countLootEvents(legacy, "BIS_OUTCOME", legacyCanon.awardKey), 0, "non-coordinator import does not invent an outcome")
    local itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    for i = 1, 3 do
        local eventData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
        eventData.sourceLogId = legacyCanon.awardKey
        eventData.awardKey = legacyCanon.awardKey
        eventData.awardMember = WINNER
        eventData.qualified = false
        eventData.outcome = "NOT_BIS"
        eventData.assignedSlots = {}
        eventData.itemLink = ITEM_LINK
        eventData.itemString = itemString
        eventData.response = "Greed"
        local row = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, eventData, {
            profile = legacy,
            author = owners[i],
            timestamp = legacyCanon.timestamp + i,
            skipPermission = true,
        })
        assertTrue(row ~= nil, "legacy NOT_BIS row " .. tostring(i) .. " is valid")
        assertTrue(legacy:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "legacy NOT_BIS row is retained")
    end
    local stored = #(legacy:GetLootLogs() or {})
    assertEq(countLootEvents(legacy, "BIS_OUTCOME", legacyCanon.awardKey), 3, "historical duplicate NOT_BIS rows remain stored")
    assertEq(visibleLootEvents(legacy, "BIS_OUTCOME", legacyCanon.awardKey), 0, "historical NOT_BIS rows are all hidden")
    assertEq(#(legacy:GetLootLogs() or {}), stored, "visibility filtering does not delete logs")

    local assignedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006301-6",
        response = "Need",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    local assignedRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(assignedCanon), {
        profile = legacy,
        author = AWARDER,
        timestamp = assignedCanon.timestamp,
        externalId = assignedCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(legacy:AddLootLog(assignedRc, { skipPermission = true, skipBroadcast = true }), "legacy assigned RC row is stored")
    for i = 1, 2 do
        local eventData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
        eventData.sourceLogId = assignedCanon.awardKey
        eventData.awardKey = assignedCanon.awardKey
        eventData.awardMember = WINNER
        eventData.qualified = true
        eventData.outcome = "ASSIGNED"
        eventData.assignedSlots = { "Head" }
        eventData.slotBinding = "BOUND"
        eventData.assignmentScopeMembers = { WINNER }
        eventData.equipLoc = "INVTYPE_HEAD"
        eventData.itemFamily = "ordinary"
        eventData.itemLink = HEAD_LINK
        eventData.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
        eventData.response = "Need"
        local row = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, eventData, {
            profile = legacy,
            author = owners[i],
            timestamp = assignedCanon.timestamp + i,
            skipPermission = true,
        })
        assertTrue(row ~= nil, "legacy ASSIGNED row " .. tostring(i) .. " is valid")
        assertTrue(legacy:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "legacy ASSIGNED row is retained")
    end
    assertEq(countLootEvents(legacy, "BIS_OUTCOME", assignedCanon.awardKey), 2, "historical ASSIGNED duplicates remain stored")
    assertEq(visibleLootEvents(legacy, "BIS_OUTCOME", assignedCanon.awardKey), 1, "Loot Logs shows one authoritative ASSIGNED row")

    -- Timestamp order can list a later NOT_BIS first. Causal order, which
    -- replay uses, applies the ASSIGNED row that the later writer observed.
    local causal = makeProfile("CausalOrder")
    addMember(causal, WINNER)
    local causalCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006302-9",
        response = "Need",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    local causalRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(causalCanon), {
        profile = causal,
        author = AWARDER,
        timestamp = causalCanon.timestamp,
        externalId = causalCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(causal:AddLootLog(causalRc, { skipPermission = true, skipBroadcast = true }), "causal RC row is stored")
    local assignedData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    assignedData.sourceLogId = causalCanon.awardKey
    assignedData.awardKey = causalCanon.awardKey
    assignedData.awardMember = WINNER
    assignedData.qualified = true
    assignedData.outcome = "ASSIGNED"
    assignedData.assignedSlots = { "Head" }
    assignedData.slotBinding = "BOUND"
    assignedData.assignmentScopeMembers = { WINNER }
    assignedData.equipLoc = "INVTYPE_HEAD"
    assignedData.itemFamily = "ordinary"
    assignedData.itemLink = HEAD_LINK
    assignedData.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
    assignedData.response = "Need"
    local causalAssigned = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, assignedData, {
        profile = causal,
        author = owners[1],
        timestamp = causalCanon.timestamp + 20,
        skipPermission = true,
    })
    assertTrue(causal:AddLootLog(causalAssigned, { skipPermission = true, skipBroadcast = true }), "later ASSIGNED row is stored")
    local notBisData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    notBisData.sourceLogId = causalCanon.awardKey
    notBisData.awardKey = causalCanon.awardKey
    notBisData.awardMember = WINNER
    notBisData.qualified = false
    notBisData.outcome = "NOT_BIS"
    notBisData.assignedSlots = {}
    notBisData.itemLink = HEAD_LINK
    notBisData.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
    notBisData.response = "Need"
    notBisData.preOpAuthorMax = {
        { author = owners[1], counter = causalAssigned:GetCounter() },
    }
    local causalNotBis = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, notBisData, {
        profile = causal,
        author = owners[2],
        timestamp = causalCanon.timestamp + 1,
        skipPermission = true,
    })
    assertTrue(causal:AddLootLog(causalNotBis, { skipPermission = true, skipBroadcast = true }), "earlier NOT_BIS row is stored")
    local firstStoredOutcome
    for _, log in ipairs(causal:GetLootLogs() or {}) do
        if log:GetEventType() == "BIS_OUTCOME" and (log:GetEventData() or {}).awardKey == causalCanon.awardKey then
            firstStoredOutcome = log
            break
        end
    end
    assertEq(firstStoredOutcome and firstStoredOutcome:GetID(), causalNotBis:GetID(), "timestamp order lists the NOT_BIS row first")
    local causalStored = #(causal:GetLootLogs() or {})
    local causalHidden = causal:HiddenLootLogIds()
    assertTrue(causalHidden[causalNotBis:GetID()] == true, "earlier NOT_BIS duplicate is hidden")
    assertTrue(causalHidden[causalAssigned:GetID()] ~= true, "causal ASSIGNED winner stays visible")
    local causalReplay = SF.LootHelperIdentity.Replay(causal:GetLootLogs(), { owner = owners[1] })
    local causalWinner = causalReplay.bis.state.outcomeWinner[causalCanon.awardKey]
    assertEq(causalWinner, causalAssigned:GetID(), "visible row is the replay winner")
    assertEq(#(causal:GetLootLogs() or {}), causalStored, "visibility does not delete the causal-order rows")

    -- A follower who stored only the RC row writes the missing outcome after promotion.
    coord, peers = newSession("FailoverMissing")
    local missingCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006303-10",
        response = "Greed",
        responseID = 2,
    }))
    local promotedOk, promotedErr = observe(peers[2], owners[2], missingCanon, false)
    assertTrue(promotedOk, "follower records the RC award before promotion (" .. tostring(promotedErr) .. ")")
    assertEq(countLootEvents(peers[2], "BIS_OUTCOME", missingCanon.awardKey), 0, "follower still has no outcome")
    PLAYER = owners[2]
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[2]
    assertEq(peers[2]:ReconcileMissingAutomaticBisOutcomes(), 1, "promotion writes the missing outcome")
    assertEq(countLootEvents(peers[2], "BIS_OUTCOME", missingCanon.awardKey), 1, "promotion stores one outcome")
    assertEq(peers[2]:ReconcileMissingAutomaticBisOutcomes(), 0, "a second promotion pass does not append")
    assertEq(select(2, peers[2]:TryAddRCLootCouncilAward(missingCanon)), "duplicate", "repeat observation after promotion stays duplicate")
    local seenOnly = peers[3]
    local seenOk, seenErr = observe(seenOnly, owners[3], missingCanon, false)
    assertTrue(seenOk, "another follower records the same RC award (" .. tostring(seenErr) .. ")")
    PLAYER = owners[3]
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[3]
    assertTrue(seenOnly:TryAddRCLootCouncilAward(missingCanon), "seeing the stored award again writes the missing outcome")
    assertEq(countLootEvents(seenOnly, "BIS_OUTCOME", missingCanon.awardKey), 1, "repeat observation stores one outcome")
    assertEq(select(2, seenOnly:TryAddRCLootCouncilAward(missingCanon)), "duplicate", "the written outcome blocks another row")

    -- Bonus rolls are their own external event and do not enter the RC/BiS path.
    coord, peers = newSession("Bonus")
    local bonusHistory = historyTable({
        id = "1700006400-7",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = HEAD_LINK,
    })
    local bonusCanon = SF.LootLog.BuildBonusRollCanonical(AWARDER, WINNER, bonusHistory)
    assertTrue(bonusCanon ~= nil, "bonus roll canonical identity is built from responseID")
    assertTrue(string.sub(bonusCanon.awardKey, 1, 9) == "BonusRoll", "bonus roll key is distinct from RC awards")
    assertTrue(SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, bonusHistory) ~= nil, "response text alone would still look like an RC award")
    PLAYER = owners[1]
    SF.lootHelperDB.profiles[coord:GetProfileId()] = coord
    Sync.state.isCoordinator = true
    assertEq(Integration.HandleHistory(AWARDER, WINNER, bonusHistory, "test"), "recorded", "history responseID BONUS_ROLL is recorded")
    assertEq(countLootEvents(coord, "BONUS_ROLL", bonusCanon.awardKey), 1, "one BONUS_ROLL row")
    assertEq(countLootEvents(coord, "RC_LOOT_COUNCIL", nil), 0, "bonus roll does not create RC_LOOT_COUNCIL")
    assertEq(countLootEvents(coord, "BIS_OUTCOME", nil), 0, "bonus roll does not create BIS_OUTCOME")
    assertEq(Integration.HandleHistory(AWARDER, WINNER, bonusHistory, "test"), "seen", "repeat bonus roll observation is ignored")
    local awarderMax = coord:ComputeAuthorMax()
    assertEq(awarderMax[AWARDER], nil, "bonus roll does not advance the awarder counter")
    for i = 2, 4 do
        PLAYER = owners[i]
        local ok, err = peers[i]:TryAddBonusRoll(bonusCanon)
        assertTrue(ok, "admin " .. tostring(i) .. " records the same bonus roll (" .. tostring(err) .. ")")
        assertEq(countLootEvents(peers[i], "BONUS_ROLL", bonusCanon.awardKey), 1, "each observer stores one bonus roll")
        assertEq(countLootEvents(peers[i], "RC_LOOT_COUNCIL", nil), 0, "observer bonus roll is not an RC award")
    end
    local bonusWire
    for _, log in ipairs(peers[3]:GetLootLogs() or {}) do
        if log:GetEventType() == "BONUS_ROLL" then
            bonusWire = log:ToTable()
        end
    end
    local merged = coord:MergeLogTables({ bonusWire })
    assertEq(merged, 0, "merging the same bonus roll inserts nothing")
    assertEq(countLootEvents(coord, "BONUS_ROLL", bonusCanon.awardKey), 1, "synchronized bonus roll stays singular")

    assertTrue(coord:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = false,
        recordAllAwardTypes = true,
        allowedResponses = {},
        bisResponses = {},
    }, { skipPermission = true, skipSync = true }), "recording can be disabled")
    local blocked = SF.LootLog.BuildBonusRollCanonical(AWARDER, WINNER, historyTable({
        id = "1700006401-8",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
    }))
    PLAYER = owners[1]
    assertEq(select(2, coord:TryAddBonusRoll(blocked)), "filtered", "bonus rolls follow the recording master switch")

    local ordinary = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
        member = WINNER,
        change = SF.LootLogPointChangeTypes.INCREMENT,
    }, {
        profile = coord,
        author = owners[1],
        skipPermission = true,
    })
    local ordinaryWire = ordinary:ToTable()
    ordinaryWire._externalId = bonusCanon.awardKey
    ordinaryWire._id = bonusCanon.awardKey
    ordinaryWire._counter = 0
    ordinaryWire._fingerprint = nil
    assertFalse(select(1, SF.LootLog.ValidateTable(ordinaryWire)), "ordinary events still cannot use an external id")

    -- A 1.5.4 peer records the same bonus history as RC_LOOT_COUNCIL.
    local legacyBonusCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006402-9",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = HEAD_LINK,
    }))
    local legacyBonusRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(legacyBonusCanon), {
        profile = coord,
        author = AWARDER,
        timestamp = legacyBonusCanon.timestamp,
        externalId = legacyBonusCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(coord:AddLootLog(legacyBonusRc, { skipPermission = true, skipBroadcast = true }), "legacy bonus RC row is stored")
    Sync.state.isCoordinator = true
    assertTrue(coord:_MaybeWriteAutomaticBisOutcome(legacyBonusRc), "legacy bonus RC row becomes one BONUS_ROLL")
    assertEq(countLootEvents(coord, "BIS_OUTCOME", legacyBonusCanon.awardKey), 0, "legacy bonus RC row does not create BIS_OUTCOME")
    assertEq(countLootEvents(coord, "BONUS_ROLL", nil), 2, "local bonus roll plus the normalized legacy row")
    local legacyHidden = coord:HiddenLootLogIds()
    assertTrue(legacyHidden[legacyBonusRc:GetID()] == true, "legacy bonus RC row is hidden")
    assertEq(select(2, coord:NormalizeLegacyBonusRollRC(legacyBonusRc)), "duplicate", "normalizing the same legacy row does not append")
    local legacyWire = legacyBonusRc:ToTable()
    local mergedLegacy, mergeDetails = peers[2]:MergeLogTables({ legacyWire }, { allowUnknownEventType = true })
    assertEq(mergedLegacy, 1, "a follower can import the legacy bonus RC row")
    assertEq(peers[2]:NormalizeInsertedLegacyBonusRolls(mergeDetails.insertedRcAwardKeys), 1, "import normalizes the legacy bonus row")
    assertEq(countLootEvents(peers[2], "BIS_OUTCOME", nil), 0, "follower import does not create BIS_OUTCOME")
    assertEq(peers[2]:NormalizeInsertedLegacyBonusRolls(mergeDetails.insertedRcAwardKeys), 0, "a second normalize pass does not append")

    -- A 1.5.4 BIS_OUTCOME must not keep the bonus roll hidden with no replacement.
    local covered = makeProfile("CoveredBonus")
    addMember(covered, WINNER)
    local coveredCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006403-11",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    local coveredRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(coveredCanon), {
        profile = covered,
        author = AWARDER,
        timestamp = coveredCanon.timestamp,
        externalId = coveredCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(covered:AddLootLog(coveredRc, { skipPermission = true, skipBroadcast = true }), "covered legacy bonus RC row is stored")
    local coveredOutcome = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    coveredOutcome.sourceLogId = coveredCanon.awardKey
    coveredOutcome.awardKey = coveredCanon.awardKey
    coveredOutcome.awardMember = WINNER
    coveredOutcome.qualified = true
    coveredOutcome.outcome = "ASSIGNED"
    coveredOutcome.assignedSlots = { "Head" }
    coveredOutcome.slotBinding = "BOUND"
    coveredOutcome.assignmentScopeMembers = { WINNER }
    coveredOutcome.equipLoc = "INVTYPE_HEAD"
    coveredOutcome.itemFamily = "ordinary"
    coveredOutcome.itemLink = HEAD_LINK
    coveredOutcome.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
    coveredOutcome.response = "Bonus Loot"
    local coveredOutcomeLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, coveredOutcome, {
        profile = covered,
        author = owners[1],
        timestamp = coveredCanon.timestamp + 1,
        skipPermission = true,
    })
    assertTrue(covered:AddLootLog(coveredOutcomeLog, { skipPermission = true, skipBroadcast = true }), "legacy bonus BIS_OUTCOME is stored")
    assertTrue(covered:HasSourceConsistentBisOutcome(coveredCanon.awardKey), "legacy bonus outcome is source-consistent")
    local realCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006404-12",
        response = "Need",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    local realRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(realCanon), {
        profile = covered,
        author = AWARDER,
        timestamp = coveredCanon.timestamp + 2,
        externalId = realCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(covered:AddLootLog(realRc, { skipPermission = true, skipBroadcast = true }), "real helm award is stored beside the bonus roll")
    local realAssigned = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    realAssigned.sourceLogId = realCanon.awardKey
    realAssigned.awardKey = realCanon.awardKey
    realAssigned.awardMember = WINNER
    realAssigned.qualified = true
    realAssigned.outcome = "ASSIGNED"
    realAssigned.assignedSlots = { "Head" }
    realAssigned.slotBinding = "BOUND"
    realAssigned.assignmentScopeMembers = { WINNER }
    realAssigned.equipLoc = "INVTYPE_HEAD"
    realAssigned.itemFamily = "ordinary"
    realAssigned.itemLink = HEAD_LINK
    realAssigned.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
    realAssigned.response = "Need"
    local realAssignedLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, realAssigned, {
        profile = covered,
        author = owners[1],
        timestamp = coveredCanon.timestamp + 3,
        skipPermission = true,
    })
    assertTrue(covered:AddLootLog(realAssignedLog, { skipPermission = true, skipBroadcast = true }), "real helm outcome is stored")
    local bonusReplay = SF.LootHelperIdentity.Replay(covered:GetLootLogs(), { owner = owners[1] })
    assertEq(bonusReplay.bis.state.outcomeWinner[coveredCanon.awardKey], nil, "bonus-roll outcome does not win a BiS slot")
    assertEq(bonusReplay.bis.state.outcomeWinner[realCanon.awardKey], realAssignedLog:GetID(), "bonus-roll history does not consume the helm slot")
    local beforeReplace = covered:HiddenLootLogIds()
    assertTrue(beforeReplace[coveredRc:GetID()] ~= true, "legacy bonus RC stays visible until a BONUS_ROLL exists")
    local previousProfileId = Sync.state.profileId
    Sync.state.profileId = covered:GetProfileId()
    Sync.state.active = true
    Sync.state.isCoordinator = true
    assertEq(covered:ReconcileMissingAutomaticBisOutcomes(), 0, "promotion does not append another BIS_OUTCOME")
    Sync.state.profileId = previousProfileId
    assertEq(countLootEvents(covered, "BONUS_ROLL", nil), 1, "promotion still synthesizes the bonus roll")
    assertEq(countLootEvents(covered, "BIS_OUTCOME", coveredCanon.awardKey), 1, "the stored BIS_OUTCOME is left in place")
    local afterReplace = covered:HiddenLootLogIds()
    assertTrue(afterReplace[coveredRc:GetID()] == true, "legacy bonus RC is hidden once the bonus roll exists")
    assertTrue(afterReplace[coveredOutcomeLog:GetID()] == true, "legacy bonus BIS_OUTCOME is hidden once the bonus roll exists")
    assertEq(visibleLootEvents(covered, "BONUS_ROLL", nil), 1, "Loot Logs shows the replacement bonus roll")

    local invalidBonus = {
        version = 2,
        _id = bonusCanon.awardKey,
        _externalId = bonusCanon.awardKey,
        _timestamp = 1700006402,
        _author = AWARDER,
        _counter = 0,
        _eventType = "BONUS_ROLL",
        _data = {
            member = WINNER,
            awardKey = bonusCanon.awardKey,
            responseId = "Need",
        },
    }
    assertFalse(select(1, SF.LootLog.ValidateTable(invalidBonus)), "synced BONUS_ROLL rows reject an invalid payload")
    local missingExternal = {
        version = 2,
        _id = owners[1] .. ":1",
        _timestamp = 1700006402,
        _author = owners[1],
        _counter = 1,
        _eventType = "BONUS_ROLL",
        _data = SF.LootLog.BuildBonusRollEventData(bonusCanon),
    }
    assertFalse(select(1, SF.LootLog.ValidateTable(missingExternal)), "BONUS_ROLL without an external id is rejected")

    -- An occupied slot rejects the first source-consistent ASSIGNED. Replay
    -- keeps the later OVERFLOW, and Loot Logs follows that winner.
    local occupied = makeProfile("OccupiedSlot")
    addMember(occupied, WINNER)
    local function storeRc(profile, canon, stamp)
        local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
            profile = profile,
            author = AWARDER,
            timestamp = stamp,
            externalId = canon.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "occupied-slot RC row is stored")
        return row
    end
    local function storeOutcome(profile, canon, outcome, counter, stamp)
        local eventData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
        eventData.sourceLogId = canon.awardKey
        eventData.awardKey = canon.awardKey
        eventData.awardMember = WINNER
        eventData.qualified = outcome ~= "NOT_BIS"
        eventData.outcome = outcome
        eventData.itemLink = HEAD_LINK
        eventData.itemString = SF.LootLog.ExtractItemString(HEAD_LINK)
        eventData.response = "Need"
        if outcome == "ASSIGNED" then
            eventData.assignedSlots = { "Head" }
            eventData.slotBinding = "BOUND"
            eventData.assignmentScopeMembers = { WINNER }
            eventData.equipLoc = "INVTYPE_HEAD"
            eventData.itemFamily = "ordinary"
        else
            eventData.assignedSlots = {}
        end
        local row = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, eventData, {
            profile = profile,
            author = owners[1],
            timestamp = stamp,
            counter = counter,
            skipPermission = true,
        })
        assertTrue(row ~= nil, outcome .. " row is valid")
        assertTrue(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), outcome .. " row is stored")
        return row
    end
    local firstCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006500-1",
        response = "Need",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    local secondCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006500-2",
        response = "Need",
        lootWon = HEAD_LINK,
        equipLoc = "INVTYPE_HEAD",
    }))
    storeRc(occupied, firstCanon, 1700006500)
    local firstAssigned = storeOutcome(occupied, firstCanon, "ASSIGNED", 2, 1700006502)
    storeRc(occupied, secondCanon, 1700006503)
    local rejectedAssigned = storeOutcome(occupied, secondCanon, "ASSIGNED", 3, 1700006510)
    local overflowWinner = storeOutcome(occupied, secondCanon, "OVERFLOW", 4, 1700006504)
    local occupiedReplay = SF.LootHelperIdentity.Replay(occupied:GetLootLogs(), { owner = owners[1] })
    assertEq(occupiedReplay.bis.state.outcomeWinner[firstCanon.awardKey], firstAssigned:GetID(), "first helm assignment wins its award")
    assertEq(occupiedReplay.bis.state.outcomeWinner[secondCanon.awardKey], overflowWinner:GetID(), "occupied helm keeps the later OVERFLOW")
    local occupiedHidden = occupied:HiddenLootLogIds()
    assertTrue(occupiedHidden[rejectedAssigned:GetID()] == true, "rejected ASSIGNED duplicate is hidden")
    assertTrue(occupiedHidden[overflowWinner:GetID()] ~= true, "replay OVERFLOW winner stays visible")
    assertEq(visibleLootEvents(occupied, "BIS_OUTCOME", secondCanon.awardKey), 1, "Loot Logs shows the replay winner only")
    assertEq(#(occupied:GetLootLogs() or {}) > 0, true, "occupancy filtering does not delete logs")
    local occupiedStored = #(occupied:GetLootLogs() or {})
    occupied:HiddenLootLogIds()
    assertEq(#(occupied:GetLootLogs() or {}), occupiedStored, "a second visibility pass still does not delete logs")

    -- Already-stored 1.5.4 bonus rows are not newly inserted, so followers
    -- still synthesize one BONUS_ROLL without becoming coordinator.
    local persisted = makeProfile("PersistedBonus")
    addMember(persisted, WINNER)
    Sync.state.isCoordinator = false
    local persistedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006600-1",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = HEAD_LINK,
    }))
    local persistedRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(persistedCanon), {
        profile = persisted,
        author = AWARDER,
        timestamp = persistedCanon.timestamp,
        externalId = persistedCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(persisted:AddLootLog(persistedRc, { skipPermission = true, skipBroadcast = true }), "persisted legacy bonus RC row is stored")
    assertEq(persisted:MergeLogTables({ persistedRc:ToTable() }), 0, "merge dedupe does not insert the stored bonus row")
    assertEq(persisted:NormalizeInsertedLegacyBonusRolls({}), 0, "an empty insert list does not normalize persisted rows")
    assertEq(countLootEvents(persisted, "BONUS_ROLL", nil), 0, "persisted bonus row is still only an RC award")
    assertEq(persisted:NormalizePersistedLegacyBonusRolls(), 1, "load scan synthesizes one bonus roll")
    assertEq(countLootEvents(persisted, "BONUS_ROLL", nil), 1, "follower stores one bonus roll")
    assertEq(countLootEvents(persisted, "BIS_OUTCOME", nil), 0, "follower scan does not write BIS_OUTCOME")
    assertEq(persisted:NormalizePersistedLegacyBonusRolls(), 0, "a second persisted scan does not append")

    -- Takeover backfill waits until queued log repairs are gone, then keeps
    -- a historical outcome instead of appending another.
    local waiting = makeProfile("WaitingBackfill")
    addMember(waiting, WINNER)
    setActive(waiting)
    startSessionOn(waiting)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[1]
    Sync.state._adminConvergence = nil
    Sync.state.requests = {}
    Sync.state.repairQueue = { order = { "pending-repair" }, items = { ["pending-repair"] = {} } }
    Sync.state._bisBackfillPendingReason = nil
    local waitingCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006700-1",
        response = "Greed",
        responseID = 2,
    }))
    local waitingRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(waitingCanon), {
        profile = waiting,
        author = AWARDER,
        timestamp = waitingCanon.timestamp,
        externalId = waitingCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(waiting:AddLootLog(waitingRc, { skipPermission = true, skipBroadcast = true }), "waiting profile stores the RC award")
    assertEq(Sync:_ScheduleAutomaticBisBackfill("TakeoverSession"), 0, "backfill does not scan while repairs are queued")
    assertEq(countLootEvents(waiting, "BIS_OUTCOME", waitingCanon.awardKey), 0, "queued repairs block the automatic outcome")
    local historical = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    historical.sourceLogId = waitingCanon.awardKey
    historical.awardKey = waitingCanon.awardKey
    historical.awardMember = WINNER
    historical.qualified = false
    historical.outcome = "NOT_BIS"
    historical.assignedSlots = {}
    historical.itemLink = ITEM_LINK
    historical.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    historical.response = "Greed"
    local historicalLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, historical, {
        profile = waiting,
        author = owners[2],
        timestamp = waitingCanon.timestamp + 1,
        skipPermission = true,
    })
    assertTrue(historicalLog ~= nil, "historical outcome row is valid")
    assertEq(waiting:MergeLogTables({ historicalLog:ToTable() }, { allowUnknownEventType = true }), 1, "bulk repair imports the historical outcome")
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "backfill stays deferred while the repair queue is non-empty")
    assertEq(countLootEvents(waiting, "BIS_OUTCOME", waitingCanon.awardKey), 1, "only the imported historical outcome exists")
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "backfill does not append after the historical outcome arrives")
    assertEq(countLootEvents(waiting, "BIS_OUTCOME", waitingCanon.awardKey), 1, "takeover still has one outcome")

    local openAward = makeProfile("OpenBackfill")
    addMember(openAward, WINNER)
    setActive(openAward)
    startSessionOn(openAward)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[1]
    Sync.state._adminConvergence = nil
    Sync.state.requests = {
        req1 = { kind = "ADMIN_LOG_REQ" },
    }
    Sync.state.repairQueue = { order = {}, items = {} }
    Sync.state._bisBackfillPendingReason = nil
    local openCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006701-2",
        response = "Greed",
        responseID = 2,
    }))
    local openRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(openCanon), {
        profile = openAward,
        author = AWARDER,
        timestamp = openCanon.timestamp,
        externalId = openCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(openAward:AddLootLog(openRc, { skipPermission = true, skipBroadcast = true }), "open award RC row is stored")
    assertEq(Sync:_ScheduleAutomaticBisBackfill("StartSession"), 0, "outstanding log requests block backfill")
    assertEq(countLootEvents(openAward, "BIS_OUTCOME", openCanon.awardKey), 0, "no outcome is written before repairs finish")
    Sync.state.requests = {}
    assertEq(Sync:_DrainAutomaticBisBackfill(), 1, "backfill writes the missing outcome once repairs are done")
    assertEq(countLootEvents(openAward, "BIS_OUTCOME", openCanon.awardKey), 1, "one outcome after deferred backfill")
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "drained backfill does not scan again")

    -- Live BIS_OUTCOME from a non-coordinator is ignored. Bulk merge still stores it.
    local live = makeProfile("LiveReject")
    addMember(live, WINNER)
    setActive(live)
    startSessionOn(live)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[1]
    local liveCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700006800-1",
        response = "Greed",
        responseID = 2,
    }))
    local liveRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(liveCanon), {
        profile = live,
        author = AWARDER,
        timestamp = liveCanon.timestamp,
        externalId = liveCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(live:AddLootLog(liveRc, { skipPermission = true, skipBroadcast = true }), "live-reject profile stores the RC award")
    local liveOutcome = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    liveOutcome.sourceLogId = liveCanon.awardKey
    liveOutcome.awardKey = liveCanon.awardKey
    liveOutcome.awardMember = WINNER
    liveOutcome.qualified = false
    liveOutcome.outcome = "NOT_BIS"
    liveOutcome.assignedSlots = {}
    liveOutcome.itemLink = ITEM_LINK
    liveOutcome.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    liveOutcome.response = "Greed"
    local liveLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, liveOutcome, {
        profile = live,
        author = owners[2],
        timestamp = liveCanon.timestamp + 1,
        skipPermission = true,
    })
    assertTrue(liveLog ~= nil, "live BIS_OUTCOME row is valid")
    local liveWire = liveLog:ToTable()
    Sync:HandleNewLog(owners[2], {
        sessionId = Sync.state.sessionId,
        profileId = live:GetProfileId(),
        log = liveWire,
    })
    assertEq(countLootEvents(live, "BIS_OUTCOME", liveCanon.awardKey), 0, "non-coordinator live BIS_OUTCOME is ignored")
    assertEq(live:MergeLogTables({ liveWire }, { allowUnknownEventType = true }), 1, "bulk import still stores the historical outcome")
    local coordLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, liveOutcome, {
        profile = live,
        author = owners[1],
        timestamp = liveCanon.timestamp + 2,
        skipPermission = true,
    })
    Sync:HandleNewLog(owners[1], {
        sessionId = Sync.state.sessionId,
        profileId = live:GetProfileId(),
        log = coordLog:ToTable(),
    })
    assertEq(countLootEvents(live, "BIS_OUTCOME", liveCanon.awardKey), 2, "coordinator live BIS_OUTCOME is stored beside history")
end
testSingleWriterAndBonusRolls()

function testBoundedBisBackfill()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("BoundedBackfill")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = false
    Sync.state.coordinator = PLAYER
    local scans = 0
    local originalScan = profile.HasSourceConsistentBisOutcome
    function profile:HasSourceConsistentBisOutcome(awardKey)
        scans = scans + 1
        return originalScan(self, awardKey)
    end
    local broadcasts = 0
    function Sync:BroadcastNewLog()
        broadcasts = broadcasts + 1
        return true
    end
    for i = 1, 30 do
        local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700006900-" .. tostring(i),
            response = "Greed",
            responseID = 2,
        }))
        local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
            profile = profile,
            author = AWARDER,
            timestamp = canon.timestamp,
            externalId = canon.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "backfill RC row " .. tostring(i) .. " is stored")
    end
    assertEq(countLootEvents(profile, "BIS_OUTCOME", nil), 0, "stored RC rows have no outcomes yet")
    Sync.state.isCoordinator = true
    local beforePrints = #printed
    local deferredFn
    local previousRunAfter = Sync.RunAfter
    function Sync:RunAfter(delaySec, fn)
        if (tonumber(delaySec) or 0) > 0 then
            deferredFn = fn
            return
        end
        return previousRunAfter(self, delaySec, fn)
    end
    C_Timer = {
        NewTimer = function(_, fn)
            deferredFn = fn
            return { Cancel = function() end }
        end,
    }
    local firstPass = profile:ReconcileMissingAutomaticBisOutcomes()
    assertEq(firstPass, 25, "the first backfill turn writes one batch")
    assertTrue(profile._autoBisBackfill ~= nil, "the remaining backlog stays queued")
    assertTrue(type(deferredFn) == "function", "the remaining backlog is deferred off this frame")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", nil), 25, "only the first batch is stored before the timer")
    assertEq(scans, 0, "backfill does not rescan the log once per award")
    assertEq(broadcasts, 0, "historical backfill does not enqueue one sync message per outcome")
    local job = profile._autoBisBackfill
    local pendingKey = job and job.keys and job.keys[job.index]
    assertTrue(type(pendingKey) == "string", "the next backlog award is known")
    local pendingRc = profile._logById and profile._logById[pendingKey]
    local pendingData = pendingRc and pendingRc:GetEventData()
    local arrivedData = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    arrivedData.sourceLogId = pendingKey
    arrivedData.awardKey = pendingKey
    arrivedData.awardMember = pendingData and pendingData.member or WINNER
    arrivedData.qualified = false
    arrivedData.outcome = "NOT_BIS"
    arrivedData.assignedSlots = {}
    arrivedData.itemLink = pendingData and pendingData.itemLink or ITEM_LINK
    arrivedData.itemString = pendingData and pendingData.itemString or SF.LootLog.ExtractItemString(ITEM_LINK)
    arrivedData.response = pendingData and pendingData.response or "Greed"
    local arrived = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, arrivedData, {
        profile = profile,
        author = AWARDER,
        timestamp = (pendingData and pendingData.timestamp or 1700000999) + 1,
        skipPermission = true,
    })
    assertTrue(arrived ~= nil, "an outcome that arrives during the wait is valid")
    assertTrue(profile:AddLootLog(arrived, { skipPermission = true, skipBroadcast = true }), "the arrived outcome is stored before the next batch")
    deferredFn()
    assertEq(countLootEvents(profile, "BIS_OUTCOME", pendingKey), 1, "a yielded batch does not duplicate an outcome that arrived during the wait")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", nil), 30, "the deferred batch writes only the awards still missing an outcome")
    assertEq(profile:ReconcileMissingAutomaticBisOutcomes(), 0, "a finished backfill does not append")
    assertEq(scans, 0, "the second pass still uses the outcome index")
    assertEq(broadcasts, 0, "the deferred batch stays local")
    local warned = false
    for i = beforePrints + 1, #printed do
        local message = printed[i][2] or ""
        if string.find(message, "queue full", 1, true) or string.find(message, "not synced", 1, true) then
            warned = true
        end
    end
    assertFalse(warned, "backfill does not print one warning per historical outcome")
    C_Timer = nil
    Sync.RunAfter = previousRunAfter
    function Sync:BroadcastNewLog()
        return true
    end
end
testBoundedBisBackfill()

function testRepairMergeDefersBisOutcome()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("RepairMerge")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.requests = {}
    Sync.state._adminConvergence = nil
    Sync.state.repairQueue = { order = { "pending-repair" }, items = { ["pending-repair"] = {} } }
    Sync.state._bisBackfillPendingReason = nil
    local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007000-1",
        response = "Greed",
        responseID = 2,
    }))
    local rc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
        profile = profile,
        author = AWARDER,
        timestamp = canon.timestamp,
        externalId = canon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(rc ~= nil, "repair RC row is valid")
    assertTrue(Sync:MergeLogs(profile:GetProfileId(), { rc:ToTable() }), "repair merge stores the RC award")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 0, "an open repair does not write an outcome for the RC row")
    assertEq(Sync.state._bisBackfillPendingReason, "MergeLogs", "the outcome waits until the repair finishes")
    local historical = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    historical.sourceLogId = canon.awardKey
    historical.awardKey = canon.awardKey
    historical.awardMember = WINNER
    historical.qualified = false
    historical.outcome = "NOT_BIS"
    historical.assignedSlots = {}
    historical.itemLink = ITEM_LINK
    historical.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    historical.response = "Greed"
    local historicalLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, historical, {
        profile = profile,
        author = "AdminB-Garona",
        timestamp = canon.timestamp + 1,
        skipPermission = true,
    })
    assertTrue(historicalLog ~= nil, "historical repair outcome is valid")
    Sync:MergeLogs(profile:GetProfileId(), { historicalLog:ToTable() })
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 1, "the later repair batch keeps the historical outcome")
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "finishing the repair does not append a second outcome")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 1, "takeover repair still has one outcome")

    local openProfile = makeProfile("RepairMergeOpen")
    addMember(openProfile, WINNER)
    setActive(openProfile)
    startSessionOn(openProfile)
    Sync.state.repairQueue = { order = { "still-open" }, items = { ["still-open"] = {} } }
    Sync.state._bisBackfillPendingReason = nil
    local openCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007001-2",
        response = "Greed",
        responseID = 2,
    }))
    local openRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(openCanon), {
        profile = openProfile,
        author = AWARDER,
        timestamp = openCanon.timestamp,
        externalId = openCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(Sync:MergeLogs(openProfile:GetProfileId(), { openRc:ToTable() }), "a missing outcome can arrive as only the RC row")
    assertEq(countLootEvents(openProfile, "BIS_OUTCOME", openCanon.awardKey), 0, "the open repair still does not write yet")
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 1, "the deferred scan writes the missing outcome after repairs")
    assertEq(countLootEvents(openProfile, "BIS_OUTCOME", openCanon.awardKey), 1, "one outcome is stored once repairs are finished")
end
testRepairMergeDefersBisOutcome()

function testOpenRepairKeepsBonusAndLateAwards()
    resetEnv()
    PLAYER = "AdminB-Garona"
    local follower = makeProfile("FollowerBonus")
    addMember(follower, WINNER)
    setActive(follower)
    startSessionOn(follower)
    Sync.state.isCoordinator = false
    Sync.state.coordinator = "AdminA-Garona"
    Sync.state.repairQueue = { order = { "follower-repair" }, items = { ["follower-repair"] = {} } }
    local bonusCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007100-1",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = HEAD_LINK,
    }))
    local bonusRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(bonusCanon), {
        profile = follower,
        author = AWARDER,
        timestamp = bonusCanon.timestamp,
        externalId = bonusCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(bonusRc ~= nil, "live legacy bonus row is valid")
    Sync:HandleNewLog(AWARDER, {
        sessionId = Sync.state.sessionId,
        profileId = follower:GetProfileId(),
        log = bonusRc:ToTable(),
    })
    assertEq(countLootEvents(follower, "BONUS_ROLL", nil), 1, "a follower still synthesizes a bonus roll while repairs are open")
    assertEq(countLootEvents(follower, "BIS_OUTCOME", nil), 0, "that live bonus roll does not write a BiS outcome")

    PLAYER = "AdminA-Garona"
    local profile = makeProfile("LateBackfillAward")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.repairQueue = { order = {}, items = {} }
    Sync.state.requests = {}
    Sync.state._adminConvergence = nil
    Sync.state._bisBackfillPendingReason = nil
    C_Timer = nil
    local firstCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007200-1",
        response = "Greed",
        responseID = 2,
    }))
    local firstRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(firstCanon), {
        profile = profile,
        author = AWARDER,
        timestamp = firstCanon.timestamp,
        externalId = firstCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(profile:AddLootLog(firstRc, { skipPermission = true, skipBroadcast = true }), "the in-flight backfill award is stored")
    profile._autoBisBackfill = {
        keys = { firstCanon.awardKey },
        covered = {},
        opts = { silent = true },
        index = 1,
        wrote = 0,
        sessionId = Sync.state.sessionId,
        profileId = profile:GetProfileId(),
    }
    Sync.state.repairQueue = { order = { "late-award" }, items = { ["late-award"] = {} } }
    local lateCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007200-2",
        response = "Greed",
        responseID = 2,
    }))
    local lateRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(lateCanon), {
        profile = profile,
        author = AWARDER,
        timestamp = lateCanon.timestamp,
        externalId = lateCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(Sync:MergeLogs(profile:GetProfileId(), { lateRc:ToTable() }), "a later RC award arrives while repairs are open")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", lateCanon.awardKey), 0, "the late award is not written while repairs are open")
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 2, "the deferred scan writes the in-flight award and the late award")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", firstCanon.awardKey), 1, "the original backlog award has one outcome")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", lateCanon.awardKey), 1, "the award that arrived during backfill has one outcome")
end
testOpenRepairKeepsBonusAndLateAwards()

function testRepairsDeferLocalRestoreAndYieldedBackfill()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("LocalRepairDefer")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.requests = {}
    Sync.state._adminConvergence = nil
    Sync.state.repairQueue = { order = { "local-repair" }, items = { ["local-repair"] = {} } }
    Sync.state._bisBackfillPendingReason = nil
    local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007300-1",
        response = "Need",
    }))
    assertTrue(profile:TryAddRCLootCouncilAward(canon), "a local award is stored while repairs are open")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 0, "a local award does not freeze an outcome while repairs are open")
    assertEq(Sync.state._bisBackfillPendingReason, "TryAddRCLootCouncilAward", "the local award waits for the repair to finish")
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 1, "the deferred scan writes the local award after repairs")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 1, "the local award has one outcome")

    local yielded = makeProfile("YieldedPause")
    addMember(yielded, WINNER)
    setActive(yielded)
    startSessionOn(yielded)
    local lateCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007301-2",
        response = "Need",
    }))
    local lateRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(lateCanon), {
        profile = yielded,
        author = AWARDER,
        timestamp = lateCanon.timestamp,
        externalId = lateCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(yielded:AddLootLog(lateRc, { skipPermission = true, skipBroadcast = true }), "the yielded award is stored")
    yielded._autoBisBackfill = {
        keys = { "already-written", lateCanon.awardKey },
        covered = {},
        opts = { silent = true },
        index = 2,
        wrote = 0,
        sessionId = Sync.state.sessionId,
        profileId = yielded:GetProfileId(),
    }
    Sync.state.repairQueue = { order = { "yield-repair" }, items = { ["yield-repair"] = {} } }
    Sync.state._bisBackfillPendingReason = nil
    C_Timer = { NewTimer = function() return { Cancel = function() end } end }
    assertEq(yielded:_PumpAutomaticBisBackfill(), 0, "a yielded batch does not write while repairs are open")
    assertTrue(yielded._autoBisBackfill ~= nil, "the yielded backlog stays queued")
    assertEq(yielded._autoBisBackfill.index, 2, "the paused batch does not skip the waiting award")
    assertEq(countLootEvents(yielded, "BIS_OUTCOME", lateCanon.awardKey), 0, "the paused award has no outcome yet")
    assertEq(Sync.state._bisBackfillPendingReason, "BackfillPaused", "the paused batch resumes through the deferred scan")
    C_Timer = nil
    Sync.state.repairQueue = { order = {}, items = {} }
    assertEq(Sync:_DrainAutomaticBisBackfill(), 1, "the deferred scan writes the paused award")
    assertEq(countLootEvents(yielded, "BIS_OUTCOME", lateCanon.awardKey), 1, "the paused award has one outcome")

    yielded._autoBisBackfill = { keys = { lateCanon.awardKey }, index = 2 }
    yielded._autoBisBackfillArmed = true
    SF:RehydrateLootHelperDB()
    assertEq(yielded._autoBisBackfill, nil, "reload drops the in-memory backfill job")
    assertEq(yielded._autoBisBackfillArmed, nil, "reload drops the armed timer flag")

    local restored = makeProfile("RestoredCoordinator")
    addMember(restored, WINNER)
    setActive(restored)
    local restoredCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007302-3",
        response = "Need",
    }))
    local restoredRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(restoredCanon), {
        profile = restored,
        author = AWARDER,
        timestamp = restoredCanon.timestamp,
        externalId = restoredCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(restored:AddLootLog(restoredRc, { skipPermission = true, skipBroadcast = true }), "the restored profile stores the RC award")
    Sync.state.active = false
    Sync.state._bisBackfillPendingReason = nil
    local previousGroupDistribution = Sync.GetGroupDistribution
    function Sync:GetGroupDistribution()
        return "RAID"
    end
    SF.lootHelperDB.syncSession = {
        active = true,
        sessionId = "SES-RESTORE",
        profileId = restored:GetProfileId(),
        coordinator = PLAYER,
        coordEpoch = 2,
        helpers = {},
    }
    assertTrue(Sync:TryRestorePersistedSession("test"), "the coordinator session restores")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", restoredCanon.awardKey), 0, "restore does not freeze an outcome before convergence")
    assertEq(Sync.state._bisBackfillPendingReason, "RestorePersistedSession", "restore keeps the backfill pending")
    assertTrue(Sync:_AutomaticBisBackfillBlocked(), "restore blocks automatic BiS until convergence starts")
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "a drain before reannounce does not freeze an outcome")
    local duringCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007303-4",
        response = "Need",
    }))
    assertTrue(restored:TryAddRCLootCouncilAward(duringCanon), "a local award during restore is stored")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", duringCanon.awardKey), 0, "a local award during restore does not freeze an outcome")
    assertEq(Sync.state._bisBackfillPendingReason, "RestorePersistedSession", "a deferred local award keeps the restore wait")
    local convergenceCalls = 0
    function Sync:BeginAdminConvergence()
        convergenceCalls = convergenceCalls + 1
        self.state._adminConvergence = { finished = false }
    end
    Sync:_ReannounceRestoredSessionIfNeeded()
    assertEq(convergenceCalls, 1, "a restored coordinator converges before reannouncing")
    assertEq(Sync.state._bisRestoreBackfillHold, nil, "open convergence replaces the restore hold")
    assertEq(Sync:_DrainAutomaticBisBackfill(), 0, "open convergence still defers the restored scan")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", restoredCanon.awardKey), 0, "reannounce does not write before convergence finishes")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", duringCanon.awardKey), 0, "the local restore award waits for convergence")
    Sync.state._adminConvergence = nil
    Sync.BeginAdminConvergence = nil
    Sync.GetGroupDistribution = previousGroupDistribution
    assertEq(Sync:_DrainAutomaticBisBackfill(), 2, "the restored scan writes the missing outcomes after convergence")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", restoredCanon.awardKey), 1, "the restored award has one outcome")
    assertEq(countLootEvents(restored, "BIS_OUTCOME", duringCanon.awardKey), 1, "the local restore award has one outcome")
end
testRepairsDeferLocalRestoreAndYieldedBackfill()

function testCommQueueWarningLatch()
    loadModule("SpectrumFederation/modules/LootHelper/Comm.lua")
    local previousDebug = SF.Debug
    local debugNotes = {}
    SF.Debug = {
        Warn = function(_, _, fmt, ...)
            local ok, message = pcall(string.format, fmt, ...)
            debugNotes[#debugNotes + 1] = ok and message or tostring(fmt)
        end,
        Info = function() end,
        Verbose = function() end,
        Error = function() end,
    }
    local Comm = SF.LootHelperComm
    local savedCfg = {
        maxQueue = Comm.cfg.maxQueue,
        maxPerTarget = Comm.cfg.maxPerTarget,
        queueEnabled = Comm.cfg.queueEnabled,
    }
    local sends = 0
    function Comm:SendCommMessage()
        sends = sends + 1
    end
    local function resetQueue()
        Comm.state.total = 0
        Comm.state.byKey = {}
        Comm.state.keys = {}
        Comm.state.rr = 0
        Comm.state.lastSent = {}
        Comm.state.ticker = nil
        Comm.state._queueFullWarned = nil
        Comm.state._perTargetWarned = nil
    end
    local function warnCount(needle)
        local n = 0
        for i = 1, #debugNotes do
            local message = debugNotes[i] or ""
            if string.find(message, needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end
    local function chatCount(needle, from)
        local n = 0
        for i = from, #printed do
            local message = printed[i][2] or ""
            if string.find(message, needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end
    local function drain()
        local guard = 0
        while Comm.state.keys and #Comm.state.keys > 0 and guard < 20 do
            guard = guard + 1
            local key = Comm.state.keys[1]
            Comm.state.lastSent[key] = -1
            Comm:_PumpQueue()
        end
        Comm:_PumpQueue()
    end

    resetQueue()
    Comm.cfg.queueEnabled = true
    Comm.cfg.maxQueue = 20
    Comm.cfg.maxPerTarget = 2
    local perFrom = #printed
    assertTrue(Comm:_EnqueueSend("SF_LH", "a", "RAID", nil, "NORMAL"), "first per-target message is queued")
    assertTrue(Comm:_EnqueueSend("SF_LH", "b", "RAID", nil, "NORMAL"), "second per-target message is queued")
    assertFalse(Comm:_EnqueueSend("SF_LH", "c", "RAID", nil, "NORMAL"), "a full per-target queue drops the message")
    assertEq(chatCount("queue full", perFrom + 1), 0, "per-target queue pressure stays out of chat")
    assertEq(warnCount("per-target queue full"), 1, "saturating a per-target queue is recorded once in debug")
    local key = Comm.state.keys[1]
    Comm.state.lastSent[key] = 0
    Comm:_PumpQueue()
    assertEq(#Comm.state.byKey[key], 2, "a pump inside the spacing gap leaves the per-target queue full")
    assertFalse(Comm:_EnqueueSend("SF_LH", "still", "RAID", nil, "NORMAL"), "a still-full per-target queue drops again")
    assertEq(warnCount("per-target queue full"), 1, "a per-target queue that stays full does not record again")
    Comm.state.lastSent[key] = -1
    Comm:_PumpQueue()
    assertEq(#Comm.state.byKey[key], 1, "pumping one message leaves the per-target queue below the limit")
    assertTrue(Comm:_EnqueueSend("SF_LH", "d", "RAID", nil, "NORMAL"), "a freed per-target slot accepts another message")
    assertFalse(Comm:_EnqueueSend("SF_LH", "e", "RAID", nil, "NORMAL"), "refilling the same queue drops again")
    assertEq(warnCount("per-target queue full"), 2, "falling below the limit records one warning for the next drop")
    drain()
    assertEq(#(Comm.state.keys or {}), 0, "the per-target queue can drain")
    assertTrue(Comm:_EnqueueSend("SF_LH", "f", "RAID", nil, "NORMAL"), "an empty queue accepts a new message")
    assertTrue(Comm:_EnqueueSend("SF_LH", "g", "RAID", nil, "NORMAL"), "the second message fills the queue again")
    assertFalse(Comm:_EnqueueSend("SF_LH", "h", "RAID", nil, "NORMAL"), "a later saturation still drops")
    assertEq(warnCount("per-target queue full"), 3, "emptying the queue allows one later debug record")

    resetQueue()
    Comm.cfg.maxPerTarget = 50
    Comm.cfg.maxQueue = 2
    local fullFrom = #printed
    assertTrue(Comm:_EnqueueSend("SF_LH", "a", "RAID", nil, "NORMAL"), "first queued message fits the global cap")
    assertTrue(Comm:_EnqueueSend("SF_LH", "b", "RAID", nil, "NORMAL"), "second queued message fills the global cap")
    assertFalse(Comm:_EnqueueSend("SF_LH", "c", "RAID", nil, "NORMAL"), "a full comm queue drops the message")
    assertEq(chatCount("queue full", fullFrom + 1), 0, "global queue pressure stays out of chat")
    assertEq(warnCount("Comm queue full"), 1, "filling the comm queue is recorded once in debug")
    key = Comm.state.keys[1]
    Comm.state.lastSent[key] = 0
    Comm:_PumpQueue()
    assertEq(Comm.state.total, 2, "a pump inside the spacing gap leaves the global queue full")
    assertFalse(Comm:_EnqueueSend("SF_LH", "still", "RAID", nil, "NORMAL"), "a still-full global queue drops again")
    assertEq(warnCount("Comm queue full"), 1, "a global queue that stays full does not record again")
    Comm.state.lastSent[key] = -1
    Comm:_PumpQueue()
    assertEq(Comm.state.total, 1, "pumping one message leaves the global queue below the limit")
    assertTrue(Comm:_EnqueueSend("SF_LH", "d", "RAID", nil, "NORMAL"), "a freed global slot accepts another message")
    assertFalse(Comm:_EnqueueSend("SF_LH", "e", "RAID", nil, "NORMAL"), "refilling the global queue drops again")
    assertEq(warnCount("Comm queue full"), 2, "falling below the global limit records one warning for the next drop")
    drain()
    assertTrue(Comm:_EnqueueSend("SF_LH", "f", "RAID", nil, "NORMAL"), "an idle queue accepts a new message")
    assertTrue(Comm:_EnqueueSend("SF_LH", "g", "RAID", nil, "NORMAL"), "the second message fills the global queue again")
    assertFalse(Comm:_EnqueueSend("SF_LH", "h", "RAID", nil, "NORMAL"), "a later global saturation still drops")
    assertEq(warnCount("Comm queue full"), 3, "an idle queue allows one later debug record")
    assertTrue(sends > 0, "queued messages are sent when the pump runs")

    Comm.cfg.maxQueue = savedCfg.maxQueue
    Comm.cfg.maxPerTarget = savedCfg.maxPerTarget
    Comm.cfg.queueEnabled = savedCfg.queueEnabled
    resetQueue()
    SF.Debug = previousDebug
end
testCommQueueWarningLatch()

function testBackfillFanOutAndBonusBatch()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("FanOutBackfill")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    for i = 1, 30 do
        local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1000-" .. tostring(i),
            response = "Greed",
            responseID = 2,
        }))
        local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
            profile = profile,
            author = AWARDER,
            timestamp = canon.timestamp,
            externalId = canon.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "in-order RC row " .. tostring(i) .. " is stored")
    end
    local Identity = SF.LootHelperIdentity
    Identity._causalDependentRebuilds = 0
    Identity._reverseDependencyLogVisits = 0
    local projections = 0
    local originalProjection = profile.ApplyIdentityProjection
    function profile:ApplyIdentityProjection(opts)
        projections = projections + 1
        return originalProjection(self, opts)
    end
    local reads = 0
    local originalFanOut = Identity.FanOutItemAware
    function Identity.FanOutItemAware(target, lootLog)
        local logs = target._lootLogs or {}
        local saved = {}
        for i = 1, #logs do
            local row = logs[i]
            if row.GetEventData and not saved[row] then
                saved[row] = row.GetEventData
                row.GetEventData = function(self, ...)
                    reads = reads + 1
                    return saved[row](self, ...)
                end
            end
        end
        local ok = originalFanOut(target, lootLog)
        for row, fn in pairs(saved) do
            row.GetEventData = fn
        end
        return ok
    end
    local wrote = profile:ReconcileMissingAutomaticBisOutcomes()
    Identity.FanOutItemAware = originalFanOut
    profile.ApplyIdentityProjection = originalProjection
    assertEq(wrote, 30, "in-order backfill still writes one outcome per award")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", nil), 30, "each in-order award keeps one outcome")
    assertTrue(type(profile._causalDependents) == "table", "backfill keeps a reverse dependency index")
    assertTrue((Identity._causalDependentRebuilds or 0) <= 2, "backfill does not rebuild the dependency index once per outcome")
    assertTrue((Identity._reverseDependencyLogVisits or 0) < 60, "backfill does not walk a dependent edge per stored log")
    assertTrue(reads < 400, "backfill fan-out does not read every log once per outcome")
    assertTrue(projections <= 2, "backfill does not replay history once per outcome")

    local blocked = makeProfile("FanOutBlocked")
    addMember(blocked, WINNER)
    local blockedCanon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1000-90",
        response = "Greed",
        responseID = 2,
    }))
    local blockedOutcome = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    blockedOutcome.sourceLogId = blockedCanon.awardKey
    blockedOutcome.awardKey = blockedCanon.awardKey
    blockedOutcome.awardMember = WINNER
    blockedOutcome.qualified = false
    blockedOutcome.outcome = "NOT_BIS"
    blockedOutcome.assignedSlots = {}
    blockedOutcome.itemLink = ITEM_LINK
    blockedOutcome.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    blockedOutcome.response = "Greed"
    local blockedRow = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, blockedOutcome, {
        profile = blocked,
        author = PLAYER,
        timestamp = 1001,
        skipPermission = true,
    })
    assertTrue(blockedRow ~= nil, "a dependent outcome is valid")
    assertTrue(blocked:AddLootLog(blockedRow, { skipPermission = true, skipBroadcast = true }), "the dependent outcome is stored first")
    local blockedRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(blockedCanon), {
        profile = blocked,
        author = AWARDER,
        timestamp = blockedCanon.timestamp,
        externalId = blockedCanon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(blockedRc ~= nil, "the awaited RC row is valid")
    assertFalse(Identity.ItemAwareFanOutSafe(blocked, blockedRc), "fan-out refuses an id that stored history already cites")

    local bonus = makeProfile("BonusBatch")
    addMember(bonus, WINNER)
    local bonusKeys = {}
    for i = 1, 4 do
        local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700008000-" .. tostring(i),
            response = "Bonus Loot",
            responseID = "BONUS_ROLL",
            lootWon = HEAD_LINK,
        }))
        bonusKeys[#bonusKeys + 1] = canon.awardKey
        local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
            profile = bonus,
            author = AWARDER,
            timestamp = canon.timestamp,
            externalId = canon.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(bonus:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "legacy bonus RC row " .. tostring(i) .. " is stored")
    end
    local originalSort = table.sort
    local profileSorts = 0
    local function countProfileSorts(list, comp)
        local info = debug.getinfo(2, "S")
        if info and string.find(info.short_src or "", "Profiles.lua", 1, true) then
            profileSorts = profileSorts + 1
        end
        return originalSort(list, comp)
    end
    table.sort = countProfileSorts
    local synthesized = bonus:NormalizePersistedLegacyBonusRolls()
    table.sort = originalSort
    assertEq(synthesized, 4, "a persisted scan synthesizes every legacy bonus roll")
    assertEq(profileSorts, 1, "legacy bonus replacements sort the profile once")
    assertEq(countLootEvents(bonus, "BONUS_ROLL", nil), 4, "each legacy bonus RC row has one bonus roll")
    assertEq(bonus:NormalizePersistedLegacyBonusRolls(), 0, "a second persisted scan does not append")

    local inserted = makeProfile("BonusInsertBatch")
    addMember(inserted, WINNER)
    local insertedKeys = {}
    for i = 1, 4 do
        local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = "1700008100-" .. tostring(i),
            response = "Bonus Loot",
            responseID = "BONUS_ROLL",
            lootWon = HEAD_LINK,
        }))
        insertedKeys[#insertedKeys + 1] = canon.awardKey
        local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
            profile = inserted,
            author = AWARDER,
            timestamp = canon.timestamp,
            externalId = canon.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(inserted:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "inserted legacy bonus RC row " .. tostring(i) .. " is stored")
    end
    profileSorts = 0
    table.sort = countProfileSorts
    local insertedWrote = inserted:NormalizeInsertedLegacyBonusRolls(insertedKeys)
    table.sort = originalSort
    assertEq(insertedWrote, 4, "a multi-row insert list synthesizes every bonus roll")
    assertEq(profileSorts, 1, "inserted legacy bonus replacements sort the profile once")
    assertEq(countLootEvents(inserted, "BONUS_ROLL", nil), 4, "each inserted legacy row has one bonus roll")
end
testBackfillFanOutAndBonusBatch()

function testRepairSkipsCurrentSessionBisOutcome()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local owners = {
        "AdminA-Garona",
        "AdminB-Garona",
        "AdminC-Garona",
    }
    local profile = makeProfile("RepairBis")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = owners[1]
    Sync.state.coordEpoch = 1700000000
    Sync.state.requests = {}
    local profileId = profile:GetProfileId()

    local function outcomeWire(author, timestamp, awardKey)
        local data = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
        data.sourceLogId = awardKey
        data.awardKey = awardKey
        data.awardMember = WINNER
        data.qualified = false
        data.outcome = "NOT_BIS"
        data.assignedSlots = {}
        data.itemLink = ITEM_LINK
        data.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
        data.response = "Greed"
        local log = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, data, {
            profile = profile,
            author = author,
            timestamp = timestamp,
            skipPermission = true,
        })
        assertTrue(log ~= nil, "outcome wire for " .. author .. " is valid")
        return log:ToTable()
    end

    local currentWire = outcomeWire(owners[2], 1700005000, "award-current")
    local historicalWire = outcomeWire(owners[3], 1000, "award-historical")
    local coordinatorWire = outcomeWire(owners[1], 1700005001, "award-coordinator")
    local missingTimestamp = outcomeWire(owners[2], 1700005002, "award-missing-time")
    missingTimestamp._timestamp = nil

    local function deliver(requestId, author, wire, fromCounter, toCounter)
        Sync.state.requests[requestId] = {
            kind = "LOG_REQ",
            meta = {
                profileId = profileId,
                author = author,
                fromCounter = fromCounter,
                toCounter = toCounter,
            },
        }
        Sync:HandleAuthLogs(owners[1], {
            sessionId = Sync.state.sessionId,
            profileId = profileId,
            requestId = requestId,
            author = author,
            fromCounter = fromCounter,
            toCounter = toCounter,
            logs = { wire },
        })
    end

    deliver("REQ-CURRENT", owners[2], currentWire, currentWire._counter, currentWire._counter)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-current"), 0, "repair does not store a current-session non-coordinator outcome")
    assertEq(Sync:_ComputeContigCounter(profileId, owners[2]), currentWire._counter, "the suppressed counter still fills the author prefix")
    assertFalse(Sync:DetectGap(profileId, { _author = owners[2], _counter = currentWire._counter + 1 }), "the next counter is not a gap")
    local advertised = Sync:ComputeAuthorMax(profileId)
    assertEq(tonumber(advertised[owners[2]]) or 0, 0, "a suppressed outcome is not advertised")
    local contig = Sync:ComputeContigAuthorMax(profileId)
    local remote = {}
    remote[owners[2]] = currentWire._counter
    local missing = Sync:ComputeMissingLogRequests(contig, remote, advertised)
    local requested = false
    for _, range in ipairs(missing) do
        if range.author == owners[2] then
            requested = true
        end
    end
    assertFalse(requested, "catch-up does not request the suppressed counter again")
    deliver("REQ-CURRENT-AGAIN", owners[2], currentWire, currentWire._counter, currentWire._counter)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-current"), 0, "a second repair still does not store the outcome")

    local repairCount, repairMax, repairChecksum = Sync:_ScanExactAuthorRange(profileId, owners[2], currentWire._counter, currentWire._counter)
    local stored = makeProfile("RepairBisStored")
    addMember(stored, WINNER)
    assertEq(stored:MergeLogTables({ currentWire }, { allowUnknownEventType = true }), 1, "direct merge still stores the same wire")
    local storedCount, storedMax, storedChecksum = Sync:_ScanExactAuthorRange(stored:GetProfileId(), owners[2], currentWire._counter, currentWire._counter)
    assertEq(repairCount, storedCount, "the remembered row counts toward the exact window")
    assertEq(repairMax, storedMax, "the remembered row supplies the exact window max")
    assertEq(repairChecksum, storedChecksum, "the remembered fingerprint matches a stored copy")

    deliver("REQ-HISTORICAL", owners[3], historicalWire, historicalWire._counter, historicalWire._counter)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-historical"), 1, "repair still stores an outcome from before coordEpoch")
    deliver("REQ-COORDINATOR", owners[1], coordinatorWire, coordinatorWire._counter, coordinatorWire._counter)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-coordinator"), 1, "repair stores the coordinator's current-session outcome")
    assertFalse(Sync:_ShouldSuppressRepairBisOutcome(profile, missingTimestamp), "a missing timestamp stays importable")

    local beforeLive = Sync:_ComputeContigCounter(profileId, owners[2])
    Sync:HandleNewLog(owners[2], {
        sessionId = Sync.state.sessionId,
        profileId = profileId,
        log = currentWire,
    })
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-current"), 0, "live NEW_LOG still ignores the non-coordinator outcome")
    assertEq(Sync:_ComputeContigCounter(profileId, owners[2]), beforeLive, "live rejection keeps the suppressed counter")

    function Sync:_ResetSessionSafeMode() end
    function Sync:_ResetLocalSafeMode() end
    Sync:_ResetSessionState("repair-bis-test")
    assertEq(Sync:_ComputeContigCounter(profileId, owners[2]), 0, "ending the session drops suppressed counters")
end
testRepairSkipsCurrentSessionBisOutcome()

function testRepairProofAcceptsSuppressedBis()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local author = "AdminB-Garona"
    local receiver = makeProfile("RepairProof")
    addMember(receiver, WINNER)
    setActive(receiver)
    startSessionOn(receiver)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.coordEpoch = 1700000000
    Sync.state.requests = {}
    local profileId = receiver:GetProfileId()

    local function pointWire(counter)
        local log = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
            member = WINNER,
            change = SF.LootLogPointChangeTypes.INCREMENT,
            amount = 1,
        }, {
            profile = receiver,
            author = author,
            counter = counter,
            timestamp = 1700001000 + counter,
            skipPermission = true,
        })
        assertTrue(log ~= nil, "point log " .. tostring(counter) .. " is valid")
        return log:ToTable()
    end

    local kept = pointWire(1)
    local extra = pointWire(2)
    local data = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    data.sourceLogId = "award-proof"
    data.awardKey = "award-proof"
    data.awardMember = WINNER
    data.qualified = false
    data.outcome = "NOT_BIS"
    data.assignedSlots = {}
    data.itemLink = ITEM_LINK
    data.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    data.response = "Greed"
    local bisLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, data, {
        profile = receiver,
        author = author,
        counter = 3,
        timestamp = 1700005000,
        skipPermission = true,
    })
    assertTrue(bisLog ~= nil, "suppressed proof outcome is valid")
    local bisWire = bisLog:ToTable()

    assertEq(receiver:MergeLogTables({ kept, extra }, { allowUnknownEventType = true }), 2, "receiver keeps the advertised row and an extra row")
    local advertiser = makeProfile("RepairProofAdvertiser")
    addMember(advertiser, WINNER)
    assertEq(advertiser:MergeLogTables({ kept, bisWire }, { allowUnknownEventType = true }), 2, "advertiser window is the kept row plus the outcome")
    local advCount, advMax, advChecksum = Sync:_ScanExactAuthorRange(advertiser:GetProfileId(), author, 1, 3)
    assertEq(advCount, 2, "advertised window has two rows")
    assertEq(advMax, 3, "advertised frontier is the outcome counter")

    local window = {
        fromCounter = 1,
        toCounter = 3,
        count = advCount,
        maxCounter = advMax,
        checksum = advChecksum,
    }
    Sync.state.requests["REQ-PROOF"] = {
        kind = "LOG_REQ",
        meta = {
            profileId = profileId,
            author = author,
            fromCounter = 1,
            toCounter = 3,
            exactAuthor = true,
            expectedCount = advCount,
            expectedChecksum = advChecksum,
            expectedMaxCounter = advMax,
            expectedFromCounter = 1,
            expectedToCounter = 3,
        },
    }
    Sync:HandleAuthLogs(PLAYER, {
        sessionId = Sync.state.sessionId,
        profileId = profileId,
        requestId = "REQ-PROOF",
        author = author,
        fromCounter = 1,
        toCounter = 3,
        logs = { kept, bisWire },
    })
    assertEq(countLootEvents(receiver, "BIS_OUTCOME", "award-proof"), 0, "exact repair still does not store the current-session outcome")
    assertFalse(Sync:_LocalFrontierMatchesAdvertisedWindow(profileId, author, window), "the extra local row keeps the compact frontier from matching")
    assertTrue(Sync:_ExactAuthorRangeSatisfied(profileId, author, 1, 3, {
        exactAuthor = true,
        expectedCount = advCount,
        expectedChecksum = advChecksum,
        expectedMaxCounter = advMax,
        expectedFromCounter = 1,
        expectedToCounter = 3,
    }), "exact repair is satisfied through the remembered outcome")
    assertTrue(Sync:_HasContainedExactWindowProof(profileId, author, window), "the remembered fingerprint keeps the window proof")
end
testRepairProofAcceptsSuppressedBis()

function testRejectedBisOutcomeStillRequestsGap()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local author = "AdminB-Garona"
    local profile = makeProfile("GapBeforeReject")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.coordEpoch = 1700000000
    Sync.state.requests = {}
    Sync.state.repairQueue = { order = {}, items = {} }
    Sync.cfg = Sync.cfg or {}
    local profileId = profile:GetProfileId()

    local prior = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
        member = WINNER,
        change = SF.LootLogPointChangeTypes.INCREMENT,
        amount = 1,
    }, {
        profile = profile,
        author = author,
        counter = 1,
        timestamp = 1700001001,
        skipPermission = true,
    })
    assertTrue(prior ~= nil, "preceding point log is valid")
    assertEq(profile:MergeLogTables({ prior:ToTable() }, { allowUnknownEventType = true }), 1, "counter 1 is stored")

    local data = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    data.sourceLogId = "award-gap"
    data.awardKey = "award-gap"
    data.awardMember = WINNER
    data.qualified = false
    data.outcome = "NOT_BIS"
    data.assignedSlots = {}
    data.itemLink = ITEM_LINK
    data.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    data.response = "Greed"
    local bisLog = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, data, {
        profile = profile,
        author = author,
        counter = 3,
        timestamp = 1700005000,
        skipPermission = true,
    })
    assertTrue(bisLog ~= nil, "gapped outcome is valid")
    Sync:HandleNewLog(author, {
        sessionId = Sync.state.sessionId,
        profileId = profileId,
        log = bisLog:ToTable(),
    })
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-gap"), 0, "the gapped non-coordinator outcome is not stored")
    assertEq(Sync:_ComputeContigCounter(profileId, author), 1, "remembering counter 3 does not fill counter 2")
    local queued = false
    for _, key in ipairs(Sync.state.repairQueue.order or {}) do
        local entry = Sync.state.repairQueue.items[key]
        if type(entry) == "table" and entry.author == author and entry.fromCounter == 2 and entry.toCounter == 2 then
            queued = true
        end
    end
    assertTrue(queued, "rejecting the outcome still requests the missing earlier counter")
end
testRejectedBisOutcomeStillRequestsGap()

function testStaleAutomaticBisBackfill()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("StaleBackfill")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007401-1",
        response = "Greed",
        responseID = 2,
    }))
    local row = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
        profile = profile,
        author = AWARDER,
        timestamp = canon.timestamp,
        externalId = canon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }), "stale-backfill RC row is stored")
    profile._autoBisBackfill = {
        sessionId = "OLD",
        profileId = profile:GetProfileId(),
        keys = {},
        index = 1,
        covered = {},
    }
    Sync.state._bisBackfillPendingReason = "BackfillPaused"
    assertEq(profile:ReconcileMissingAutomaticBisOutcomes(), 1, "a stale backfill job does not swallow the new scan")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", canon.awardKey), 1, "the replacement scan writes the missing outcome")

    profile._autoBisBackfill = {
        sessionId = Sync.state.sessionId,
        profileId = profile:GetProfileId(),
        keys = { canon.awardKey },
        index = 1,
        covered = {},
    }
    profile._autoBisBackfillArmed = true
    Sync.state._bisBackfillPendingReason = "BackfillPaused"
    Sync:_ResetSessionState("test")
    assertEq(profile._autoBisBackfill, nil, "session reset drops the backfill job")
    assertEq(profile._autoBisBackfillArmed, nil, "session reset drops the armed backfill flag")
    assertEq(Sync.state._bisBackfillPendingReason, nil, "session reset drops the pending backfill reason")
end
testStaleAutomaticBisBackfill()

function testFutureEpochSuppressesSameSecondOutcome()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("FutureEpoch")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    local now = 1700000500
    local previousNow = Sync._Now
    function Sync:_Now()
        return now
    end
    Sync.state.coordEpoch = now + 1
    local profileId = profile:GetProfileId()
    local author = "AdminB-Garona"
    local function outcomeWire(awardKey, timestamp, counter)
        local data = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
        data.sourceLogId = awardKey
        data.awardKey = awardKey
        data.awardMember = WINNER
        data.qualified = false
        data.outcome = "NOT_BIS"
        data.assignedSlots = {}
        data.itemLink = ITEM_LINK
        data.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
        data.response = "Greed"
        local log = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, data, {
            profile = profile,
            author = author,
            timestamp = timestamp,
            counter = counter,
            skipPermission = true,
        })
        assertTrue(log ~= nil, "future-epoch outcome wire is valid")
        return log:ToTable()
    end
    local function deliver(requestId, wire)
        Sync.state.requests[requestId] = {
            kind = "LOG_REQ",
            meta = {
                profileId = profileId,
                author = author,
                fromCounter = wire._counter,
                toCounter = wire._counter,
            },
        }
        Sync:HandleAuthLogs(PLAYER, {
            sessionId = Sync.state.sessionId,
            profileId = profileId,
            requestId = requestId,
            author = author,
            fromCounter = wire._counter,
            toCounter = wire._counter,
            logs = { wire },
        })
    end
    local current = outcomeWire("award-same-second", now, 1)
    deliver("REQ-FUTURE", current)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-same-second"), 0, "a same-second outcome is not historical when the epoch is one second ahead")
    assertEq(Sync:_ComputeContigCounter(profileId, author), 1, "the same-second outcome still closes the author prefix")
    local older = outcomeWire("award-before-now", now - 1, 2)
    deliver("REQ-OLDER", older)
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-before-now"), 1, "a row from before server time stays importable")
    Sync._Now = previousNow
end
testFutureEpochSuppressesSameSecondOutcome()

function testMalformedRepairBisOutcomeIsNotRemembered()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("MalformedRepair")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    Sync.state.coordEpoch = 1700000000
    local profileId = profile:GetProfileId()
    local author = "AdminB-Garona"
    local data = SF.LootLog.GetEventDataTemplate(SF.LootLogEventTypes.BIS_OUTCOME)
    data.sourceLogId = "award-malformed"
    data.awardKey = "award-malformed"
    data.awardMember = WINNER
    data.qualified = false
    data.outcome = "NOT_BIS"
    data.assignedSlots = {}
    data.itemLink = ITEM_LINK
    data.itemString = SF.LootLog.ExtractItemString(ITEM_LINK)
    data.response = "Greed"
    local log = SF.LootLog.new(SF.LootLogEventTypes.BIS_OUTCOME, data, {
        profile = profile,
        author = author,
        timestamp = 1700005000,
        counter = 2,
        skipPermission = true,
    })
    assertTrue(log ~= nil, "malformed repair starts from a valid outcome")
    local wire = log:ToTable()
    wire._id = "bogus"
    wire._fingerprint = 1
    function Sync:_RetryRequestSoon()
    end
    Sync.state.requests["REQ-BAD"] = {
        kind = "LOG_REQ",
        meta = {
            profileId = profileId,
            author = author,
            fromCounter = 2,
            toCounter = 2,
        },
    }
    Sync:HandleAuthLogs(PLAYER, {
        sessionId = Sync.state.sessionId,
        profileId = profileId,
        requestId = "REQ-BAD",
        author = author,
        fromCounter = 2,
        toCounter = 2,
        logs = { wire },
    })
    assertEq(countLootEvents(profile, "BIS_OUTCOME", "award-malformed"), 0, "an invalid repair outcome is not stored")
    assertEq(Sync:_ComputeContigCounter(profileId, author), 0, "an invalid repair outcome does not advance the author prefix")
    local remembered = Sync.state._suppressedBisOutcomes and Sync.state._suppressedBisOutcomes[profileId]
    assertTrue(remembered == nil or next(remembered) == nil, "an invalid repair outcome is not remembered")
end
testMalformedRepairBisOutcomeIsNotRemembered()

function testLiveAwardWaitsForYieldedBackfill()
    resetEnv()
    C_Timer = nil
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("YieldedOrder")
    addMember(profile, WINNER)
    assertTrue(profile:SetMemberSpec(WINNER, 71), "Arms spec is stored for the yielded backfill")
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    local headLink = "|cffa335ee|Hitem:19001::::::::80:71:::::::::|h[Test Helm]|h|r"
    assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = true,
        allowedResponses = {},
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "Need qualifies during a yielded backfill")
    local function helmCanon(historyId)
        return SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = historyId,
            response = "Need",
            responseID = 1,
            lootWon = headLink,
            equipLoc = "INVTYPE_HEAD",
        }))
    end
    local older = helmCanon("1700007600-1")
    local olderRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(older), {
        profile = profile,
        author = AWARDER,
        timestamp = older.timestamp,
        externalId = older.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(profile:AddLootLog(olderRc, { skipPermission = true, skipBroadcast = true }), "the older helm is stored before backfill")
    profile._autoBisBackfill = {
        keys = { older.awardKey },
        covered = {},
        opts = { silent = true },
        index = 1,
        wrote = 0,
        sessionId = Sync.state.sessionId,
        profileId = profile:GetProfileId(),
    }
    local heartbeats = 0
    local previousHeartbeat = Sync.BroadcastSessionHeartbeat
    function Sync:BroadcastSessionHeartbeat()
        heartbeats = heartbeats + 1
        return true
    end
    local newer = helmCanon("1700007601-2")
    assertTrue(profile:TryAddRCLootCouncilAward(newer), "a live helm during backfill is stored")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", newer.awardKey), 0, "the live helm waits behind the queued award")
    assertEq(profile._autoBisBackfill.keys[#profile._autoBisBackfill.keys], newer.awardKey, "the live helm is appended to the backfill")
    assertTrue(profile:TryAddRCLootCouncilAward(newer) == false, "seeing the live helm again does not write it")
    assertEq(#profile._autoBisBackfill.keys, 2, "the live helm is queued once")
    local third = helmCanon("1700007602-3")
    local thirdRc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(third), {
        profile = profile,
        author = AWARDER,
        timestamp = third.timestamp,
        externalId = third.awardKey,
        counter = 0,
        skipPermission = true,
    })
    Sync:HandleNewLog(AWARDER, {
        sessionId = Sync.state.sessionId,
        profileId = profile:GetProfileId(),
        log = thirdRc:ToTable(),
    })
    assertEq(countLootEvents(profile, "RC_LOOT_COUNCIL", third.awardKey), 1, "a synced helm during backfill is stored")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", third.awardKey), 0, "a synced helm waits behind the queued award")
    assertEq(profile._autoBisBackfill.keys[#profile._autoBisBackfill.keys], third.awardKey, "the synced helm is appended to the backfill")
    local bonus = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007603-4",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = headLink,
    }))
    assertTrue(profile:TryAddRCLootCouncilAward(bonus), "a bonus roll during backfill is stored")
    assertEq(countLootEvents(profile, "BONUS_ROLL", nil), 1, "a bonus roll is synthesized without waiting for the backfill")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", bonus.awardKey), 0, "that bonus roll does not write a BiS outcome")
    profile.AUTO_BIS_BACKFILL_BATCH = 1
    local deferred = nil
    local previousRunAfter = Sync.RunAfter
    function Sync:RunAfter(delaySec, fn)
        if (tonumber(delaySec) or 0) > 0 then
            deferred = fn
            return
        end
        return previousRunAfter(self, delaySec, fn)
    end
    C_Timer = {
        NewTimer = function()
            return { Cancel = function() end }
        end,
    }
    assertEq(profile:_PumpAutomaticBisBackfill(), 1, "the first backfill batch writes the older helm")
    assertEq(heartbeats, 0, "a yielded batch does not send a full heartbeat")
    assertTrue(profile._autoBisFrontierPending == true, "a yielded batch leaves the frontier pending")
    assertEq(outcomeForAward(profile, older.awardKey), "ASSIGNED", "the older helm keeps the slot")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", newer.awardKey), 0, "the live helm is still waiting after the first batch")
    local guard = 0
    while profile._autoBisBackfill and guard < 5 do
        guard = guard + 1
        local step = deferred
        deferred = nil
        assertTrue(type(step) == "function", "the remaining backfill stays on a timer")
        step()
    end
    assertEq(profile._autoBisBackfill, nil, "the backfill finishes the queued helms")
    assertEq(outcomeForAward(profile, newer.awardKey), "OVERFLOW", "the live helm is overflow after the older award")
    assertEq(outcomeForAward(profile, third.awardKey), "OVERFLOW", "the synced helm is overflow after the older award")
    assertEq(heartbeats, 1, "finishing the backfill sends one heartbeat")
    assertEq(profile._autoBisFrontierPending, nil, "the finished backfill clears the pending frontier")
    assertEq(profile:_PumpAutomaticBisBackfill(), 0, "a finished backfill does not send another heartbeat")
    assertEq(heartbeats, 1, "a batch that writes nothing does not heartbeat")
    local immediate = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007604-5",
        response = "Greed",
        responseID = 2,
    }))
    assertTrue(profile:TryAddRCLootCouncilAward(immediate), "an award after the backfill is stored")
    assertEq(outcomeForAward(profile, immediate.awardKey), "NOT_BIS", "an award with no queued backfill still writes immediately")
    Sync.BroadcastSessionHeartbeat = previousHeartbeat
    Sync.RunAfter = previousRunAfter
    C_Timer = nil
end
testLiveAwardWaitsForYieldedBackfill()

function testSuppressedBisFingerprintIndex()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("FingerprintIndex")
    setActive(profile)
    startSessionOn(profile)
    local profileId = profile:GetProfileId()
    local function row(author, counter, id, fingerprint)
        return {
            _author = author,
            _counter = counter,
            _id = id,
            _fingerprint = fingerprint,
        }
    end
    assertTrue(Sync:_RememberSuppressedAutomaticBisOutcome(profileId, row("AdminB-Garona", 1, "AdminB-Garona:1", 11)), "the first suppressed outcome is remembered")
    assertTrue(Sync:_RememberSuppressedAutomaticBisOutcome(profileId, row("AdminC-Garona", 2, "AdminC-Garona:2", 22)), "the second suppressed outcome is remembered")
    assertEq(Sync:_SuppressedBisFingerprint(profileId, "AdminB-Garona:1"), 11, "fingerprint lookup uses the log id")
    assertEq(Sync:_SuppressedBisFingerprint(profileId, "AdminC-Garona:2"), 22, "a second log id has its own fingerprint")
    assertEq(Sync:_SuppressedBisFingerprint(profileId, "missing"), nil, "an unknown log id has no fingerprint")
    assertTrue(Sync:_RememberSuppressedAutomaticBisOutcome(profileId, row("AdminB-Garona", 1, "AdminB-Garona:9", 33)), "replacing a counter updates the log id")
    assertEq(Sync:_SuppressedBisFingerprint(profileId, "AdminB-Garona:1"), nil, "the replaced log id is dropped")
    assertEq(Sync:_SuppressedBisFingerprint(profileId, "AdminB-Garona:9"), 33, "the replacement log id is indexed")
    Sync:_ResetSessionState("test")
    assertEq(Sync.state._suppressedBisOutcomes, nil, "session reset drops suppressed outcomes")
    assertEq(Sync.state._suppressedBisByLogId, nil, "session reset drops the fingerprint index")
end
testSuppressedBisFingerprintIndex()

function testLateBackfillAwardKeepsCausalOrder()
    resetEnv()
    C_Timer = nil
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("LateOrder")
    addMember(profile, WINNER)
    assertTrue(profile:SetMemberSpec(WINNER, 71), "Arms spec is stored for the late award")
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    local headLink = "|cffa335ee|Hitem:19001::::::::80:71:::::::::|h[Test Helm]|h|r"
    assertTrue(profile:ApplyRCLootCouncilIntegrationConfig({
        recordAwards = true,
        recordAllAwardTypes = true,
        allowedResponses = {},
        bisResponses = {
            { text = "Need", typeCode = "default", responseId = 1, isAwardReason = false },
        },
    }, { skipPermission = true, skipSync = true }), "Need qualifies for the late award")
    local function canon(historyId, response, responseId, link)
        return SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
            id = historyId,
            response = response,
            responseID = responseId,
            lootWon = link,
            equipLoc = link == headLink and "INVTYPE_HEAD" or nil,
        }))
    end
    local function storeRc(canonical, label)
        local rc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canonical), {
            profile = profile,
            author = AWARDER,
            timestamp = canonical.timestamp,
            externalId = canonical.awardKey,
            counter = 0,
            skipPermission = true,
        })
        assertTrue(profile:AddLootLog(rc, { skipPermission = true, skipBroadcast = true }), label)
    end
    local filler = canon("1700007500-1", "Greed", 2, ITEM_LINK)
    local newer = canon("1700007700-2", "Need", 1, headLink)
    storeRc(filler, "the earlier non-BiS award is stored")
    storeRc(newer, "the newer helm is stored before the delayed award")
    profile._autoBisBackfill = {
        keys = { filler.awardKey, newer.awardKey },
        covered = {},
        opts = { silent = true },
        index = 1,
        wrote = 0,
        sessionId = Sync.state.sessionId,
        profileId = profile:GetProfileId(),
    }
    local previousHeartbeat = Sync.BroadcastSessionHeartbeat
    function Sync:BroadcastSessionHeartbeat()
        return true
    end
    local orderCalls = 0
    local previousOrder = profile._OrderUnprocessedAutomaticBisAwardKeys
    function profile:_OrderUnprocessedAutomaticBisAwardKeys(keys, startIndex)
        orderCalls = orderCalls + 1
        return previousOrder(self, keys, startIndex)
    end
    profile.AUTO_BIS_BACKFILL_BATCH = 1
    local deferred = nil
    local previousRunAfter = Sync.RunAfter
    function Sync:RunAfter(delaySec, fn)
        if (tonumber(delaySec) or 0) > 0 then
            deferred = fn
            return
        end
        return previousRunAfter(self, delaySec, fn)
    end
    C_Timer = {
        NewTimer = function()
            return { Cancel = function() end }
        end,
    }
    assertEq(profile:_PumpAutomaticBisBackfill(), 1, "the first batch writes the earlier non-BiS award")
    assertEq(orderCalls, 0, "the first batch does not sort an already ordered list")
    assertEq(outcomeForAward(profile, filler.awardKey), "NOT_BIS", "the earlier award does not take the helm slot")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", newer.awardKey), 0, "the newer helm stays queued")
    local older = canon("1700007600-3", "Need", 1, headLink)
    assertTrue(profile:TryAddRCLootCouncilAward(older), "a delayed older helm is stored")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", older.awardKey), 0, "the delayed helm waits for the backfill")
    assertEq(profile._autoBisBackfill.keys[1], filler.awardKey, "the processed award stays at the front")
    assertEq(profile._autoBisBackfill.keys[#profile._autoBisBackfill.keys], older.awardKey, "the delayed helm is appended behind the queued helm")
    local step = deferred
    deferred = nil
    assertTrue(type(step) == "function", "the remaining backfill stays on a timer")
    step()
    assertEq(orderCalls, 1, "the continuation batch sorts only because a new award was appended")
    assertEq(outcomeForAward(profile, older.awardKey), "ASSIGNED", "the older helm is evaluated before the newer queued helm")
    assertEq(countLootEvents(profile, "BIS_OUTCOME", newer.awardKey), 0, "the newer helm remains queued after the older award")
    assertEq(profile._autoBisBackfill.keys[1], filler.awardKey, "reordering does not move an already processed award")
    local guard = 0
    while profile._autoBisBackfill and guard < 5 do
        guard = guard + 1
        step = deferred
        deferred = nil
        assertTrue(type(step) == "function", "the last queued helm stays on a timer")
        step()
    end
    assertEq(profile._autoBisBackfill, nil, "the backfill finishes the queued helm")
    assertEq(outcomeForAward(profile, newer.awardKey), "OVERFLOW", "the newer helm is overflow after the delayed older award")
    assertEq(orderCalls, 1, "a later batch does not sort the tail again")
    Sync.BroadcastSessionHeartbeat = previousHeartbeat
    Sync.RunAfter = previousRunAfter
    C_Timer = nil
end
testLateBackfillAwardKeepsCausalOrder()

function testBackfillFrontierOnSessionEnd()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("FrontierEnd")
    addMember(profile, WINNER)
    setActive(profile)
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    profile._autoBisFrontierPending = true
    local heartbeats = 0
    local lastPrio = nil
    local previousHeartbeat = Sync.BroadcastSessionHeartbeat
    function Sync:BroadcastSessionHeartbeat(opts)
        heartbeats = heartbeats + 1
        lastPrio = type(opts) == "table" and opts.prio or nil
        return true
    end
    assertTrue(Sync:EndSession("test"), "the coordinator can end the session")
    assertEq(heartbeats, 1, "ending the session advertises a pending backfill frontier once")
    assertEq(lastPrio, "ALERT", "ending the session sends that heartbeat at ALERT")
    assertEq(profile._autoBisFrontierPending, nil, "session end clears the pending frontier")
    heartbeats = 0
    lastPrio = nil
    profile._autoBisFrontierPending = true
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    assertTrue(Sync:EndSession("test-again"), "the coordinator can end a second session")
    assertEq(heartbeats, 1, "a second end advertises only that session's pending frontier")
    assertEq(lastPrio, "ALERT", "a second end also uses ALERT")
    Sync.BroadcastSessionHeartbeat = previousHeartbeat
    startSessionOn(profile)
    Sync.state.isCoordinator = true
    Sync.state.coordinator = PLAYER
    local sentPrio = nil
    local previousSend = SF.LootHelperComm and SF.LootHelperComm.Send
    assertTrue(type(previousSend) == "function", "the heartbeat test can capture Comm:Send")
    function SF.LootHelperComm:Send(channelKey, msgType, payload, distribution, target, prio)
        sentPrio = prio
        return true
    end
    assertTrue(Sync:BroadcastSessionHeartbeat(), "a normal heartbeat still sends")
    assertEq(sentPrio, "NORMAL", "a heartbeat without a priority stays NORMAL")
    assertTrue(Sync:BroadcastSessionHeartbeat({ prio = "ALERT" }), "an alert heartbeat sends")
    assertEq(sentPrio, "ALERT", "BroadcastSessionHeartbeat forwards ALERT")
    assertTrue(Sync:BroadcastSessionHeartbeat({ prio = "WHATEVER" }), "an unknown priority still sends")
    assertEq(sentPrio, "NORMAL", "an unknown priority stays NORMAL")
    SF.LootHelperComm.Send = previousSend
end
testBackfillFrontierOnSessionEnd()

function testStaleBonusProjectionIsDropped()
    resetEnv()
    PLAYER = "AdminA-Garona"
    local profile = makeProfile("StaleBonusProjection")
    addMember(profile, WINNER)
    local headLink = "|cffa335ee|Hitem:19001::::::::80:71:::::::::|h[Test Helm]|h|r"
    local canon = SF.LootLog.BuildRCLootCouncilCanonical(AWARDER, WINNER, historyTable({
        id = "1700007800-1",
        response = "Bonus Loot",
        responseID = "BONUS_ROLL",
        lootWon = headLink,
    }))
    local rc = SF.LootLog.new(SF.LootLogEventTypes.RC_LOOT_COUNCIL, SF.LootLog.BuildRCLootCouncilEventData(canon), {
        profile = profile,
        author = AWARDER,
        timestamp = canon.timestamp,
        externalId = canon.awardKey,
        counter = 0,
        skipPermission = true,
    })
    assertTrue(profile:AddLootLog(rc, { skipPermission = true, skipBroadcast = true }), "the legacy bonus RC row is stored")
    profile._identityProjection = {
        bis = {
            state = {
                outcomeWinner = {
                    [canon.awardKey] = "stale-bonus-outcome",
                },
            },
            slotsByMember = {
                [WINNER] = {
                    Head = { state = "ASSIGNED" },
                },
            },
        },
    }
    assertEq(profile:NormalizePersistedLegacyBonusRolls(), 1, "load normalization synthesizes the bonus roll")
    assertEq(profile._identityProjection, nil, "the saved projection that counted the bonus outcome is dropped")
    local rebuilt = profile:ApplyIdentityProjection()
    local occupied = SF.LootHelperBis.LiveOccupancyFromProjection(rebuilt, WINNER)
    assertEq(occupied.Head, nil, "the rebuilt projection does not keep the bonus helm")
    local replays = SF.LootHelperIdentity.replayCount
    assertEq(profile:NormalizePersistedLegacyBonusRolls(), 0, "a second normalization does not append")
    assertTrue(type(profile._identityProjection) == "table", "the rebuilt projection stays cached")
    assertTrue(profile:ApplyIdentityProjection() == rebuilt, "a valid saved projection is reused as it is")
    assertEq(SF.LootHelperIdentity.replayCount, replays, "reusing it replays nothing")
    local unrelated = makeProfile("UnrelatedProjection")
    unrelated._identityProjection = {
        bis = {
            state = {
                outcomeWinner = {
                    ["some-other-award"] = "kept-outcome",
                },
            },
        },
    }
    unrelated._logById = {}
    assertEq(unrelated:NormalizePersistedLegacyBonusRolls(), 0, "a profile without a legacy bonus row inserts nothing")
    assertEq(unrelated._identityProjection.bis.state.outcomeWinner["some-other-award"], "kept-outcome", "an unrelated cached projection stays")
end
testStaleBonusProjectionIsDropped()

io.stdout:write(string.format("\n%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
os.exit(0)
