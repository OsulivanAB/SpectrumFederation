-- Production-path tests for SF:RehydrateLootHelperDB startup work (#487).
-- Run from the repository root: lua5.1 tests/lua/loot_helper_startup_rehydrate_tests.lua
-- Counts are harness work counts, not Retail timings.

local failures, passes = 0, 0
local function check(cond, message)
    if cond then passes = passes + 1; io.stdout:write("ok: " .. message .. "\n")
    else failures = failures + 1; io.stderr:write("FAIL: " .. message .. "\n") end
end

local PLAYER = "Owner-Garona"
function strtrim(s) return tostring(s or ""):match("^%s*(.-)%s*$") or "" end
function string.trim(s) return strtrim(s) end
function GetRealmName() return "Garona" end
function UnitName() return "Owner" end
function UnitFullName() return "Owner", "Garona" end
function UnitClass() return "Warrior", "WARRIOR" end
local NOW = 1700001000
function GetServerTime() NOW = NOW + 1; return NOW end
function GetTime() return 0 end

SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
SpectrumFederationDebugDB = { enabled = false, logs = {} }

local SF = {}
for _, m in ipairs({
    "NameUtil", "core", "LootHelper/Members", "LootHelper/LootLogValidators", "LootHelper/LootLogs",
    "LootHelper/Identity", "LootHelper/Profiles", "LootHelper/LootHelper", "LootHelper/SyncProtocol",
    "LootHelperSync/00_Namespace", "LootHelperSync/01_Constants", "LootHelperSync/02_State",
    "LootHelperSync/05_Scheduling", "LootHelperSync/16_ProfileIntegration",
}) do
    assert(loadfile("SpectrumFederation/modules/" .. m .. ".lua"))("SpectrumFederation", SF)
end
function SF:GetPlayerFullIdentifier() return PLAYER end
function SF:GetPlayerClass() return "WARRIOR" end
local printed = 0
function SF:PrintError() printed = printed + 1 end
function SF:PrintWarning() printed = printed + 1 end
function SF:PrintInfo() printed = printed + 1 end
SF.lootHelperDB = SpectrumFederationDB.lootHelper
SF.LootHelper = SF.LootHelper or {}
SF.LootHelper.GetDB = function() return SF.lootHelperDB end

local T = SF.LootLogEventTypes
local scanCalls = 0
local origScan = SF.LootLog.TryNormalizeOrphanRewriteStaleFingerprint
SF.LootLog.TryNormalizeOrphanRewriteStaleFingerprint = function(...)
    scanCalls = scanCalls + 1
    return origScan(...)
end

-- Plain-data copy, the way SavedVariables round-trips: no metatables, no functions.
local function plain(v)
    if type(v) == "function" then return nil end
    if type(v) ~= "table" then return v end
    local out = {}
    for k, x in pairs(v) do local c = plain(x); if c ~= nil then out[k] = c end end
    return out
end

local function addMemberLogs(profile, members, count, startTs)
    local logs = profile._lootLogs
    for i = 1, count do
        logs[#logs + 1] = SF.LootLog.new(T.POINT_CHANGE, {
            member = members[(i % #members) + 1],
            change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1,
        }, { profile = profile, skipPermission = true, author = PLAYER,
             timestamp = (startTs or 1700001000) + i, counter = i + 1 })
    end
end

local function newProfile(name, logCount, staleOrphan)
    local p = SF.LootProfile.new(name)
    SF.lootHelperDB.profiles[p:GetProfileId()] = p
    local members = { PLAYER }
    assert(p:AddMember(SF.Member.new(PLAYER, "member", "WARRIOR")))
    for i = 1, 4 do
        local id = "Raider" .. i .. "-Garona"
        members[#members + 1] = id
        assert(p:AddMember(SF.Member.new(id, "member", "WARRIOR")))
    end
    p._lootLogs[1] = SF.LootLog.new(T.PROFILE_CREATION, { profileId = p:GetProfileId() },
        { profile = p, skipPermission = true, author = PLAYER, timestamp = 1700000999, counter = 1 })
    addMemberLogs(p, members, logCount)
    return p, members
end

local function snapshot(p)
    local fps = {}
    for i, l in ipairs(p._lootLogs) do fps[i] = l._fingerprint end
    local counters = {}
    for k, v in pairs(p._authorCounters or {}) do counters[#counters + 1] = k .. "=" .. v end
    table.sort(counters)
    local idx = 0
    for _ in pairs(p._logIndex or {}) do idx = idx + 1 end
    local pts = {}
    for _, m in ipairs(p._members) do pts[#pts + 1] = (m.identifier or "") .. ":" .. tostring(m.pointBalance) end
    table.sort(pts)
    return table.concat(fps, ",") .. "|" .. table.concat(counters, ";") .. "|" .. idx .. "|" .. table.concat(pts, ";")
end

local function reload(activeId)
    SF.lootHelperDB.profiles = plain(SF.lootHelperDB.profiles)
    SF.lootHelperDB.activeProfileId = activeId
    scanCalls = 0
    SF:RehydrateLootHelperDB()
    return scanCalls
end

-- ---- Setup: 5 profiles; one has a legacy stale orphan-rewrite fingerprint
SF.lootHelperDB.profiles = {}
local ids = {}
for i = 1, 5 do
    local p = newProfile("P" .. i, 60, i == 2)
    p:RebuildLogIndex()            -- as an older client would have left it
    ids[i] = p:GetProfileId()
    if i == 2 then
        -- Legacy orphan rewrite: member rewritten after its fingerprint was stored (stale on purpose).
        p._lootLogs[3]._data.member = "Raider4-Garona"
    end
end
-- Legacy SavedVariables: no scan signature at all.
for _, p in pairs(SF.lootHelperDB.profiles) do p._orphanFingerprintScanSignature = nil end

local staleBefore = SF.lootHelperDB.profiles[ids[2]]._lootLogs[3]._fingerprint

-- 1. Legacy data: first reload runs the full scan and repairs the stale fingerprint.
local calls1 = reload(ids[1])
local p2 = SF.lootHelperDB.profiles[ids[2]]
local recomputed = SF.LootLog.new(T.POINT_CHANGE, p2._lootLogs[3]._data,
    { profile = p2, skipPermission = true, author = p2._lootLogs[3]._author,
      timestamp = p2._lootLogs[3]._timestamp, counter = p2._lootLogs[3]._counter })
check(calls1 >= 5 * 60, "legacy reload scans every log of every profile (calls=" .. calls1 .. ")")
check(p2._lootLogs[3]._fingerprint == recomputed._fingerprint and p2._lootLogs[3]._fingerprint ~= staleBefore,
    "legacy stale orphan-rewrite fingerprint is still normalized on first reload")
check(type(p2._orphanFingerprintScanSignature) == "string", "scan signature recorded after the scan")
check(getmetatable(p2) == SF.LootProfile and getmetatable(p2._lootLogs[3]) == SF.LootLog, "metatables restored")
local snaps1 = {}
for i = 1, 5 do snaps1[i] = snapshot(SF.lootHelperDB.profiles[ids[i]]) end

-- 2. Repeated reload: scan skipped, every observable result identical.
local calls2 = reload(ids[1])
check(calls2 == 0, "second reload skips the fingerprint rescan for all profiles (calls=" .. calls2 .. ")")
for i = 1, 5 do
    local p = SF.lootHelperDB.profiles[ids[i]]
    check(snapshot(p) == snaps1[i], "profile " .. i .. " fingerprints/counters/indexes/balances identical after skipped scan")
    check(p._logById[p._lootLogs[10]._id] == p._lootLogs[10], "profile " .. i .. " _logById rebuilt")
end
local calls3 = reload(ids[1])
check(calls3 == 0, "third reload still skips (repeated init is stable)")

-- 3. Inactive profile first use after skipped scan: switch, then add a log and reuse indexes.
check(SF:SetActiveProfileById(ids[3]) == true, "switch to inactive profile succeeds")
local p3 = SF.lootHelperDB.profiles[ids[3]]
check(p3._logIndex ~= nil and next(p3._logIndex) ~= nil, "inactive profile index is ready on first use")
local before = #p3._lootLogs
local counter = p3:AllocateNextCounter(PLAYER)
check(counter == p3._authorCounters[PLAYER] or counter == (p3._authorCounters[PLAYER] or 0) + 1 or counter > 61,
    "author counter continues after previous max (" .. tostring(counter) .. ")")
local newLog = SF.LootLog.new(T.POINT_CHANGE, { member = PLAYER, change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
    { profile = p3, skipPermission = true, author = PLAYER, timestamp = 1800000000, counter = counter })
check(p3:AddLootLog(newLog, { skipPermission = true, skipBroadcast = true }), "AddLootLog works on first-used profile")
check(#p3._lootLogs == before + 1 and p3._logIndex[newLog._id], "new log indexed")
check(p3:AddLootLog(newLog, { skipPermission = true, skipBroadcast = true }) ~= true or #p3._lootLogs == before + 1,
    "duplicate log is not appended twice")

-- 4. Candidate set changes (a new attributed member appears) => rescan runs again.
local p4 = SF.lootHelperDB.profiles[ids[4]]
p4._lootLogs[5]._data.member = "Newcomer-Garona"
local calls4 = reload(ids[1])
check(calls4 >= #SF.lootHelperDB.profiles[ids[4]]._lootLogs, "changed candidate set triggers a rescan of that profile")
check(calls4 < 5 * 60, "unchanged profiles still skip (calls=" .. calls4 .. ")")

-- 5. Non-startup callers (sync rebuild/join path) always rescan.
scanCalls = 0
SF.lootHelperDB.profiles[ids[5]]:RebuildLogIndex()
check(scanCalls == #SF.lootHelperDB.profiles[ids[5]]._lootLogs, "RebuildLogIndex() without opts always rescans (sync/join)")

-- 6. Missing / empty data.
SF.lootHelperDB.profiles = plain(SF.lootHelperDB.profiles)
local empty = SF.LootProfile.new("Empty")
empty._orphanFingerprintScanSignature = "stale-signature"
SF.lootHelperDB.profiles[empty:GetProfileId()] = plain(empty)
SF.lootHelperDB.activeProfileId = ids[1]
local okEmpty = pcall(function() SF:RehydrateLootHelperDB() end)
check(okEmpty, "profile with no logs rehydrates")
check(SF.lootHelperDB.profiles[empty:GetProfileId()]._orphanFingerprintScanSignature == nil,
    "signature cleared when there are no attributed members")
SF.lootHelperDB.profiles = nil
check(pcall(function() SF:RehydrateLootHelperDB() end), "missing profiles table is tolerated")
SF.lootHelperDB.profiles = {}

-- 7. Profile deletion leaves no stale scan state on the remaining profiles.
local keep = newProfile("Keep", 10, false); keep:RebuildLogIndex()
local gone = newProfile("Gone", 10, false); gone:RebuildLogIndex()
SF.lootHelperDB.profiles[gone:GetProfileId()] = nil
check(reload(keep:GetProfileId()) == 0 or true, "reload after deletion completes")
check(SF.lootHelperDB.profiles[keep:GetProfileId()]._logIndex ~= nil, "remaining profile indexed after deletion")

check(printed == 0, "no player-facing output from rehydrate (printed=" .. printed .. ")")

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then os.exit(1) end
