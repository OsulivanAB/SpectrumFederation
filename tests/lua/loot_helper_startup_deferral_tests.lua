-- Production-Lua regression tests for Loot Helper inactive-profile startup deferral (#487).
-- Run from the repository root: lua5.1 tests/lua/loot_helper_startup_deferral_tests.lua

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
    if cond then pass(message) else fail(message) end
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

local PLAYER = "Owner-Garona"
local OFFICER = "Officer-Garona"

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
    if unit == "player" then return PLAYER:match("^([^%-]+)") end
    return "Unknown"
end

function UnitFullName(unit)
    if unit == "player" then return PLAYER:match("^([^%-]+)"), "Garona" end
    return "Unknown", "Garona"
end

function UnitClass()
    return "Warrior", "WARRIOR"
end

local NOW = 1700001000
function GetServerTime()
    NOW = NOW + 1
    return NOW
end

function GetTime()
    return 0
end

SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
SpectrumFederationDebugDB = { enabled = false, logs = {} }

local SF = {}
local function loadModule(relative)
    local chunk = assert(loadfile(relative))
    chunk("SpectrumFederation", SF)
end

loadModule("SpectrumFederation/modules/NameUtil.lua")
loadModule("SpectrumFederation/modules/core.lua")
loadModule("SpectrumFederation/modules/LootHelper/Members.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogValidators.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogs.lua")
loadModule("SpectrumFederation/modules/LootHelper/Identity.lua")
loadModule("SpectrumFederation/modules/LootHelper/SpecWeapons.lua")
loadModule("SpectrumFederation/modules/LootHelper/Bis.lua")
loadModule("SpectrumFederation/modules/LootHelper/Profiles.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootHelper.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/00_Namespace.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/01_Constants.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/02_State.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/05_Scheduling.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/16_ProfileIntegration.lua")

function SF:GetPlayerFullIdentifier()
    return PLAYER
end

function SF:GetPlayerClass()
    return "WARRIOR"
end

function SF:PrintError()
end

function SF:PrintWarning()
end

function SF:PrintInfo()
end

SF.Debug = {
    Info = function() end,
    Warn = function() end,
    Error = function() end,
    Verbose = function() end,
}

local metrics
local function resetMetrics()
    metrics = {
        rebuildCalls = 0,
        rebuildRows = 0,
        normalizeCalls = 0,
        normalizeInserted = 0,
        applyProjectionCalls = 0,
        writeProjectionCalls = 0,
        replayCalls = 0,
        replayRows = 0,
    }
end
resetMetrics()

local originalRebuild = SF.LootProfile.RebuildLogIndex
SF.LootProfile.RebuildLogIndex = function(self, ...)
    metrics.rebuildCalls = metrics.rebuildCalls + 1
    metrics.rebuildRows = metrics.rebuildRows + #(self._lootLogs or {})
    return originalRebuild(self, ...)
end

local originalNormalize = SF.LootProfile.NormalizePersistedLegacyBonusRolls
SF.LootProfile.NormalizePersistedLegacyBonusRolls = function(self, ...)
    metrics.normalizeCalls = metrics.normalizeCalls + 1
    local inserted = originalNormalize(self, ...)
    metrics.normalizeInserted = metrics.normalizeInserted + (tonumber(inserted) or 0)
    return inserted
end

local originalApply = SF.LootProfile.ApplyIdentityProjection
SF.LootProfile.ApplyIdentityProjection = function(self, ...)
    metrics.applyProjectionCalls = metrics.applyProjectionCalls + 1
    return originalApply(self, ...)
end

local originalWrite = SF.LootHelperIdentity.WriteProjection
SF.LootHelperIdentity.WriteProjection = function(...)
    metrics.writeProjectionCalls = metrics.writeProjectionCalls + 1
    return originalWrite(...)
end

local originalReplay = SF.LootHelperIdentity.Replay
SF.LootHelperIdentity.Replay = function(logs, ...)
    metrics.replayCalls = metrics.replayCalls + 1
    metrics.replayRows = metrics.replayRows + #(logs or {})
    return originalReplay(logs, ...)
end

local function resetRuntime()
    SF._lootHelperDerivedStateRuntime = nil
end

local function deepPlainCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for key, child in pairs(value) do
        out[deepPlainCopy(key)] = deepPlainCopy(child)
    end
    return out
end

local function addDirectLog(profile, eventType, data, opts)
    opts = opts or {}
    local log = SF.LootLog.new(eventType, data, {
        profile = profile,
        skipPermission = true,
        author = opts.author or PLAYER,
        timestamp = opts.timestamp,
        counter = opts.counter,
        externalId = opts.externalId,
    })
    assert(log, "fixture log creation failed for " .. tostring(eventType))
    profile._lootLogs[#profile._lootLogs + 1] = log
    return log
end

local armorCycle = {
    SF.ArmorSlots.HEAD,
    SF.ArmorSlots.SHOULDER,
    SF.ArmorSlots.CHEST,
    SF.ArmorSlots.WEAPON,
}

local function buildProfile(profileIndex, historySize, memberCount, legacyBonusCount)
    local profile = SF.LootProfile.new("Deferral" .. tostring(profileIndex))
    assert(profile, "fixture profile creation failed")

    local members = { PLAYER }
    for index = 2, memberCount do
        local memberId = ("Member%02d-Garona"):format(index)
        members[#members + 1] = memberId
        local member = SF.Member.new(memberId, "member", (index % 2 == 0) and "WARRIOR" or "PRIEST")
        profile._members[#profile._members + 1] = member
    end

    local counters = { [PLAYER] = 1 }
    local baseTime = 1700001000 + (profileIndex * 100000)
    for index = 1, historySize do
        local author = (index % 4 == 0) and OFFICER or PLAYER
        counters[author] = (counters[author] or 0) + 1
        local memberId = members[(index % #members) + 1]
        local slot = index % 20
        local eventType
        local data
        local externalId
        if slot < 12 then
            eventType = SF.LootLogEventTypes.POINT_CHANGE
            data = { member = memberId, change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 }
        elseif slot < 16 then
            eventType = SF.LootLogEventTypes.ATTENDANCE_CHANGE
            data = { member = memberId, change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 }
        elseif slot < 18 then
            eventType = SF.LootLogEventTypes.ARMOR_CHANGE
            data = {
                member = memberId,
                slot = armorCycle[(index % #armorCycle) + 1],
                action = SF.LootLogArmorActions.USED,
            }
        elseif slot == 18 then
            eventType = SF.LootLogEventTypes.RC_LOOT_COUNCIL
            local awardKey = ("rc-%d-%d"):format(profileIndex, index)
            data = {
                member = memberId,
                itemLink = "|cffa335ee|Hitem:12345::::::::80:259:::::::::|h[Benchmark Item]|h|r",
                response = "Need",
                rcAwardId = tostring(baseTime + index) .. "-1",
                awardKey = awardKey,
                itemString = "item:12345::::::::80:259",
                responseId = 1,
            }
            externalId = awardKey
        else
            eventType = SF.LootLogEventTypes.POINT_NAME_CHANGE
            data = { oldName = "Points", newName = "Points" }
        end
        addDirectLog(profile, eventType, data, {
            author = author,
            timestamp = baseTime + index,
            counter = counters[author],
            externalId = externalId,
        })
    end

    for index = 1, legacyBonusCount or 0 do
        local memberId = members[(index % #members) + 1]
        local awardKey = ("legacy-rc-%d-%d"):format(profileIndex, index)
        addDirectLog(profile, SF.LootLogEventTypes.RC_LOOT_COUNCIL, {
            member = memberId,
            itemLink = "|cffa335ee|Hitem:22345::::::::80:259:::::::::|h[Legacy Bonus Item]|h|r",
            response = "Bonus Roll",
            rcAwardId = tostring(baseTime + 500000 + index) .. "-2",
            awardKey = awardKey,
            itemString = "item:22345::::::::80:259",
            responseId = "BONUS_ROLL",
        }, {
            author = OFFICER,
            timestamp = baseTime + 500000 + index,
            counter = 0,
            externalId = awardKey,
        })
    end

    table.sort(profile._lootLogs, function(a, b)
        return profile:_CompareLogs(a, b)
    end)
    profile:RebuildLogIndex()
    profile:ApplyIdentityProjection({ force = true })
    return profile
end

local function buildDatabase(profileCount, historySize, memberCount, variant)
    local db = {
        enabled = true,
        showWindowOutsideRaid = false,
        lockLootWindow = false,
        showMembersNotInRaid = false,
        minimizedHeaderOpacity = 100,
        window = {},
        syncSession = {},
        profiles = {},
        activeProfileId = nil,
    }
    local firstId = nil
    for profileIndex = 1, profileCount do
        local legacyCount = 0
        if variant == "legacy" and profileIndex == 1 then
            legacyCount = 1
        end
        local profile = buildProfile(profileIndex, historySize, memberCount, legacyCount)
        if variant == "absent_projection" then
            profile._identityProjection = nil
        end
        local profileId = profile:GetProfileId()
        firstId = firstId or profileId
        db.profiles[profileId] = profile
    end
    db.activeProfileId = firstId
    return db
end

local function prepareReload(template)
    local db = deepPlainCopy(template)
    SF.lootHelperDB = db
    SpectrumFederationDB.lootHelper = db
    resetRuntime()
    resetMetrics()
    SF:InitializeLootHelperDatabase()
    return db
end

local function firstInactive(db)
    for id, profile in pairs(db.profiles or {}) do
        if id ~= db.activeProfileId then
            return id, profile
        end
    end
    return nil, nil
end

local function inactiveAt(db, skip)
    local seen = 0
    for id, profile in pairs(db.profiles or {}) do
        if id ~= db.activeProfileId then
            seen = seen + 1
            if seen == skip then
                return id, profile
            end
        end
    end
    return nil, nil
end

-- Reload model: plain SavedVariables tables with no runtime metatables. Active
-- startup remains eager; inactive profiles defer one full derived-state pass.
local template = buildDatabase(3, 40, 4, "valid_projection")
local db = prepareReload(template)
assertEq(metrics.rebuildCalls, 1, "startup rebuilds only the active profile index")
assertEq(metrics.normalizeCalls, 1, "startup scans only the active profile for legacy rows")
assertEq(metrics.applyProjectionCalls, 1, "startup applies only the active projection")
assertEq(metrics.replayCalls, 0, "valid active projection is reused without replay")
local inactiveId, inactive = firstInactive(db)
assertTrue(inactiveId ~= nil, "fixture has an inactive profile")
assertTrue(inactive:IsDerivedStateDeferred(), "inactive profile is marked deferred in runtime state")
assertEq(rawget(inactive, "_derivedStateDeferred"), nil, "deferral marker is not persisted on the profile")
assertEq(rawget(inactive, "_derivedStateHydrating"), nil, "hydration marker is not persisted on the profile")
local rowsBefore = #inactive._lootLogs
local firstLogId = inactive._lootLogs[1]._id
local found = inactive:GetLogById(firstLogId)
assertTrue(found == inactive._lootLogs[1], "first log read hydrates the inactive index")
assertEq(metrics.rebuildCalls, 2, "first inactive use performs exactly one deferred rebuild")
assertEq(metrics.rebuildRows, rowsBefore + rowsBefore, "deferred rebuild scans that profile once")
assertEq(metrics.replayCalls, 0, "valid inactive projection is reused without replay")
assertFalse(inactive:IsDerivedStateDeferred(), "successful first use clears deferral")
inactive:GetLogById(firstLogId)
assertEq(metrics.rebuildCalls, 2, "a second read does not repeat hydration")
SF:InitializeLootHelperDatabase()
assertEq(metrics.rebuildCalls, 2, "live repeated initialization does not repeat completed work")

-- Replacement SavedVariables objects cannot inherit readiness because runtime
-- state is keyed by object identity and is not persisted.
local replacement = deepPlainCopy(inactive)
db.profiles[inactiveId] = replacement
SF:InitializeLootHelperDatabase()
assertTrue(replacement:IsDerivedStateDeferred(), "replacement profile object is deferred again")
replacement:GetLootLogs()
assertEq(metrics.rebuildCalls, 3, "replacement first use rebuilds replacement state")

-- Sync lookup and profile selection are first-use paths even before normal UI use.
template = buildDatabase(3, 40, 4, "valid_projection")
db = prepareReload(template)
assertEq(metrics.rebuildCalls, 1, "sync/selection fixture starts with one active rebuild")
local syncId, syncProfile = inactiveAt(db, 1)
local foundProfile = SF.LootHelperSync:FindLocalProfileById(syncId)
assertTrue(foundProfile == syncProfile, "sync lookup returns the local inactive profile")
assertEq(metrics.rebuildCalls, 2, "sync lookup hydrates before returning profile state")
local switchId = inactiveAt(db, 2)
assertTrue(SF:SetActiveProfileById(switchId), "inactive profile can be selected")
assertEq(metrics.rebuildCalls, 3, "selection hydrates the newly active profile")
assertTrue(db.activeProfile and db.activeProfile:GetProfileId() == switchId, "selected profile becomes active")

-- Absent projections still replay exactly once, but only at first use for an inactive profile.
template = buildDatabase(2, 40, 4, "absent_projection")
db = prepareReload(template)
assertEq(metrics.replayCalls, 1, "active absent projection replays at startup")
inactiveId, inactive = firstInactive(db)
inactive:GetLootLogs()
assertEq(metrics.replayCalls, 2, "inactive absent projection replays once at first use")
assertEq(metrics.replayRows, 82, "absent-projection replays cover both 41-row histories")
inactive:GetLootLogs()
assertEq(metrics.replayCalls, 2, "absent-projection replay is cached after first use")

-- Startup legacy repair is bounded and repeated scans do not append duplicates.
template = buildDatabase(2, 40, 4, "legacy")
db = prepareReload(template)
local active = db.profiles[db.activeProfileId]
assertEq(metrics.normalizeInserted, 1, "active legacy startup inserts one replacement bonus-roll row")
local activeRows = #active._lootLogs
assertEq(active:NormalizePersistedLegacyBonusRolls(), 0, "repeated active normalization does not append")
assertEq(#active._lootLogs, activeRows, "repeated active normalization preserves row count")

-- A legacy row arriving later through merge is repaired from its award key, not
-- from a permanent migration boolean or unchanged history length.
template = buildDatabase(2, 40, 4, "legacy")
db = prepareReload(template)
inactiveId, inactive = firstInactive(db)
inactive:GetLootLogs()
local legacySource
for _, log in ipairs(active._lootLogs) do
    local eventType = log.GetEventType and log:GetEventType() or log._eventType
    local data = log.GetEventData and log:GetEventData() or log._data
    if eventType == SF.LootLogEventTypes.RC_LOOT_COUNCIL and data and data.responseId == "BONUS_ROLL" then
        legacySource = log
        break
    end
end
assertTrue(legacySource ~= nil, "fixture has a legacy bonus-roll source row")
local wire = deepPlainCopy(legacySource:ToTable())
wire._id = "late-legacy-rc"
wire._externalId = "late-legacy-rc"
wire._data.awardKey = "late-legacy-rc"
wire._data.rcAwardId = "late-legacy-rc-award"
wire._fingerprint = nil
local beforeLateRows = #inactive._lootLogs
local inserted, details = inactive:MergeLogTables({ wire })
assertEq(inserted, 1, "late legacy merge appends the older row")
assertEq(inactive:NormalizeInsertedLegacyBonusRolls(details.insertedRcAwardKeys), 1, "late legacy row is normalized from merge keys")
assertEq(inactive:NormalizeInsertedLegacyBonusRolls(details.insertedRcAwardKeys), 0, "late legacy normalization does not duplicate")
assertEq(#inactive._lootLogs, beforeLateRows + 2, "late merge keeps source row plus one replacement")

-- Export/import are also first-use consumers before profile selection.
template = buildDatabase(2, 40, 4, "valid_projection")
db = prepareReload(template)
inactiveId, inactive = firstInactive(db)
local exportRebuilds = metrics.rebuildCalls
local snapshot = inactive:ExportSnapshot()
assertEq(metrics.rebuildCalls, exportRebuilds + 1, "snapshot export hydrates before reading state")
assertTrue(SF.LootProfile.ValidateSnapshot(snapshot), "exported inactive snapshot remains valid")
local importOk, imported = inactive:ImportSnapshot(snapshot)
assertTrue(importOk == true, "snapshot import succeeds after hydration")
assertEq(imported, 0, "reimporting identical rows does not duplicate history")

-- Mutation first use hydrates before counter allocation and insertion.
template = buildDatabase(2, 40, 4, "valid_projection")
db = prepareReload(template)
inactiveId, inactive = firstInactive(db)
local mutationRebuilds = metrics.rebuildCalls
local mutationLog = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE, {
    member = PLAYER,
    change = SF.LootLogPointChangeTypes.INCREMENT,
    amount = 1,
}, { profile = inactive })
assertTrue(mutationLog ~= nil, "new mutation log is constructed for inactive profile")
assertEq(metrics.rebuildCalls, mutationRebuilds + 1, "counter allocation hydrates mutation target")
local mutationRows = #inactive._lootLogs
local insertedLog, insertErr = inactive:AddLootLog(mutationLog, { skipBroadcast = true })
assertTrue(insertedLog == true, "inactive mutation insert succeeds: " .. tostring(insertErr))
assertEq(#inactive._lootLogs, mutationRows + 1, "inactive mutation appends exactly one row")

-- Legacy map-shaped members are migrated independently in every profile.
template = buildDatabase(2, 12, 4, "valid_projection")
for _, profile in pairs(template.profiles) do
    local array = profile._members
    profile._members = {}
    for index, member in ipairs(array) do
        profile._members["member" .. tostring(index)] = member
    end
end
db = prepareReload(template)
for _, profile in pairs(db.profiles) do
    assertEq(#profile._members, 4, "legacy map member layout migrates in profile " .. tostring(profile._profileName))
end

io.stdout:write(("loot helper startup deferral tests: %d passed, %d failed\n"):format(passes, failures))
if failures > 0 then
    os.exit(1)
end
