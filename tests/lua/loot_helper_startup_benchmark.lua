-- Loot Helper startup/rehydration work-count benchmark for issue #487.
-- Run from the repository root: lua5.1 tests/lua/loot_helper_startup_benchmark.lua
-- Harness timings are Lua-host measurements only; they are not Retail timings.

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

SF.lootHelperDB = SpectrumFederationDB.lootHelper

local function clock()
    if os and os.clock then
        return os.clock()
    end
    return 0
end

local function deepPlainCopy(value)
    if type(value) ~= "table" then
        return value
    end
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

-- Deterministic composition per 20 generated rows:
-- 12 POINT_CHANGE, 4 ATTENDANCE_CHANGE, 2 ARMOR_CHANGE,
-- 1 RC_LOOT_COUNCIL, and 1 POINT_NAME_CHANGE.
-- Profiles also contain the constructor's PROFILE_CREATION row.
local function buildProfile(profileIndex, historySize, memberCount, legacyBonusCount)
    local profile = SF.LootProfile.new("Bench" .. tostring(profileIndex))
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
            data = {
                member = memberId,
                change = SF.LootLogPointChangeTypes.INCREMENT,
                amount = 1,
            }
        elseif slot < 16 then
            eventType = SF.LootLogEventTypes.ATTENDANCE_CHANGE
            data = {
                member = memberId,
                change = SF.LootLogPointChangeTypes.INCREMENT,
                amount = 1,
            }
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
            data = {
                oldName = "Points",
                newName = "Points",
            }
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
            legacyCount = math.max(1, math.floor(historySize / 50))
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

local function newMetrics()
    return {
        profileMeta = 0,
        memberMeta = 0,
        logMeta = 0,
        rebuildCalls = 0,
        rebuildRows = 0,
        rebuildTime = 0,
        lineageCalls = 0,
        lineageRows = 0,
        orphanCalls = 0,
        orphanRows = 0,
        normalizeCalls = 0,
        normalizeRows = 0,
        normalizeInserted = 0,
        normalizeTime = 0,
        applyProjectionCalls = 0,
        applyProjectionTime = 0,
        writeProjectionCalls = 0,
        writeProjectionMembers = 0,
        replayCalls = 0,
        replayRows = 0,
        replayTime = 0,
        orderCalls = 0,
        orderRows = 0,
    }
end

local metrics = newMetrics()
local instrumented = false
local originalSetmetatable = setmetatable

local function installInstrumentation()
    if instrumented then return end
    instrumented = true

    setmetatable = function(value, mt)
        if mt == SF.LootProfile then
            metrics.profileMeta = metrics.profileMeta + 1
        elseif mt == SF.Member then
            metrics.memberMeta = metrics.memberMeta + 1
        elseif mt == SF.LootLog then
            metrics.logMeta = metrics.logMeta + 1
        end
        return originalSetmetatable(value, mt)
    end

    local originalRebuild = SF.LootProfile.RebuildLogIndex
    SF.LootProfile.RebuildLogIndex = function(self, ...)
        metrics.rebuildCalls = metrics.rebuildCalls + 1
        metrics.rebuildRows = metrics.rebuildRows + #(self._lootLogs or {})
        local started = clock()
        local result = originalRebuild(self, ...)
        metrics.rebuildTime = metrics.rebuildTime + clock() - started
        return result
    end

    local originalNormalize = SF.LootProfile.NormalizePersistedLegacyBonusRolls
    SF.LootProfile.NormalizePersistedLegacyBonusRolls = function(self, ...)
        metrics.normalizeCalls = metrics.normalizeCalls + 1
        metrics.normalizeRows = metrics.normalizeRows + #(self._lootLogs or {})
        local started = clock()
        local inserted = originalNormalize(self, ...)
        metrics.normalizeTime = metrics.normalizeTime + clock() - started
        metrics.normalizeInserted = metrics.normalizeInserted + (tonumber(inserted) or 0)
        return inserted
    end

    local originalApply = SF.LootProfile.ApplyIdentityProjection
    SF.LootProfile.ApplyIdentityProjection = function(self, ...)
        metrics.applyProjectionCalls = metrics.applyProjectionCalls + 1
        local started = clock()
        local result = originalApply(self, ...)
        metrics.applyProjectionTime = metrics.applyProjectionTime + clock() - started
        return result
    end

    local Identity = SF.LootHelperIdentity
    local originalWrite = Identity.WriteProjection
    Identity.WriteProjection = function(profile, result, ...)
        metrics.writeProjectionCalls = metrics.writeProjectionCalls + 1
        metrics.writeProjectionMembers = metrics.writeProjectionMembers + #(profile and profile._members or {})
        local started = clock()
        local value = originalWrite(profile, result, ...)
        metrics.replayTime = metrics.replayTime + 0
        return value
    end

    local originalReplay = Identity.Replay
    Identity.Replay = function(logs, ...)
        metrics.replayCalls = metrics.replayCalls + 1
        metrics.replayRows = metrics.replayRows + #(logs or {})
        local started = clock()
        local result = originalReplay(logs, ...)
        metrics.replayTime = metrics.replayTime + clock() - started
        return result
    end

    local originalOrder = Identity.OrderLogs
    Identity.OrderLogs = function(logs, ...)
        metrics.orderCalls = metrics.orderCalls + 1
        metrics.orderRows = metrics.orderRows + #(logs or {})
        return originalOrder(logs, ...)
    end

    local originalLineage = Identity.BuildMainSwapLineage
    Identity.BuildMainSwapLineage = function(logs, ...)
        metrics.lineageCalls = metrics.lineageCalls + 1
        metrics.lineageRows = metrics.lineageRows + #(logs or {})
        return originalLineage(logs, ...)
    end

    local originalOrphans = Identity.AttributedMemberIds
    Identity.AttributedMemberIds = function(logs, ...)
        metrics.orphanCalls = metrics.orphanCalls + 1
        metrics.orphanRows = metrics.orphanRows + #(logs or {})
        return originalOrphans(logs, ...)
    end
end

installInstrumentation()

local function measure(templateDb)
    local db = deepPlainCopy(templateDb)
    SF.lootHelperDB = db
    SpectrumFederationDB.lootHelper = db
    metrics = newMetrics()
    local started = clock()
    SF:InitializeLootHelperDatabase()
    local elapsed = clock() - started
    local startupMetrics = metrics

    local inactiveIds = {}
    for profileId in pairs(db.profiles or {}) do
        if profileId ~= db.activeProfileId then
            inactiveIds[#inactiveIds + 1] = profileId
        end
    end
    table.sort(inactiveIds)
    local firstUseMetrics = newMetrics()
    local firstUseElapsed = 0
    if inactiveIds[1] then
        local inactive = db.profiles[inactiveIds[1]]
        metrics = firstUseMetrics
        local firstUseStarted = clock()
        inactive:GetLootLogs()
        firstUseElapsed = clock() - firstUseStarted
        firstUseMetrics = metrics
    end
    return startupMetrics, elapsed, db, firstUseMetrics, firstUseElapsed
end

local function printResult(label, profileCount, historySize, memberCount, variant)
    local template = buildDatabase(profileCount, historySize, memberCount, variant)
    local result, elapsed, _, firstUse, firstUseElapsed = measure(template)
    io.stdout:write(table.concat({
        label,
        "profiles=" .. tostring(profileCount),
        "rows_per_profile=" .. tostring(historySize + 1),
        "members_per_profile=" .. tostring(memberCount),
        "variant=" .. variant,
        "profileMeta=" .. tostring(result.profileMeta),
        "memberMeta=" .. tostring(result.memberMeta),
        "logMeta=" .. tostring(result.logMeta),
        "rebuild=" .. tostring(result.rebuildCalls) .. "/" .. tostring(result.rebuildRows),
        "lineageRows=" .. tostring(result.lineageRows),
        "orphanRows=" .. tostring(result.orphanRows),
        "normalize=" .. tostring(result.normalizeCalls) .. "/" .. tostring(result.normalizeRows) .. "/inserted " .. tostring(result.normalizeInserted),
        "applyProjection=" .. tostring(result.applyProjectionCalls),
        "writeProjection=" .. tostring(result.writeProjectionCalls) .. "/" .. tostring(result.writeProjectionMembers),
        "replay=" .. tostring(result.replayCalls) .. "/" .. tostring(result.replayRows),
        "orderRows=" .. tostring(result.orderRows),
        "seconds=" .. string.format("%.4f", elapsed),
        "rebuildSeconds=" .. string.format("%.4f", result.rebuildTime),
        "normalizeSeconds=" .. string.format("%.4f", result.normalizeTime),
        "applyProjectionSeconds=" .. string.format("%.4f", result.applyProjectionTime),
        "replaySeconds=" .. string.format("%.4f", result.replayTime),
        "firstUseRebuild=" .. tostring(firstUse.rebuildCalls) .. "/" .. tostring(firstUse.rebuildRows),
        "firstUseNormalize=" .. tostring(firstUse.normalizeCalls) .. "/" .. tostring(firstUse.normalizeRows) .. "/inserted " .. tostring(firstUse.normalizeInserted),
        "firstUseApplyProjection=" .. tostring(firstUse.applyProjectionCalls),
        "firstUseWriteProjection=" .. tostring(firstUse.writeProjectionCalls) .. "/" .. tostring(firstUse.writeProjectionMembers),
        "firstUseReplay=" .. tostring(firstUse.replayCalls) .. "/" .. tostring(firstUse.replayRows),
        "firstUseSeconds=" .. string.format("%.4f", firstUseElapsed),
    }, " ") .. "\n")
end

io.stdout:write("Loot Helper startup benchmark: deterministic generated rows; each profile also has PROFILE_CREATION\n")
io.stdout:write("small=25 generated rows/3 members, large=500 generated rows/12 members; composition per 20 rows: 12 point, 4 attendance, 2 armor, 1 RC, 1 point-name\n")
for _, profileCount in ipairs({ 1, 5, 10 }) do
    printResult("small-valid", profileCount, 25, 3, "valid_projection")
    printResult("large-valid", profileCount, 500, 12, "valid_projection")
end
printResult("large-absent-projection", 5, 500, 12, "absent_projection")
printResult("large-legacy-bonus", 5, 500, 12, "legacy")
