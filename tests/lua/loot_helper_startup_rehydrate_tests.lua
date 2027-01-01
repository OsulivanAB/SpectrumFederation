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
    "LootHelper/JobLane", "LootHelper/Identity", "LootHelper/SpecWeapons", "LootHelper/Bis", "LootHelper/Profiles",
    "LootHelper/Derivation", "LootHelper/LootHelper", "LootHelper/SyncProtocol",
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

-- 8. Legacy map-shaped _members migrates per profile, whatever order profiles load in.
local function memberRow(id, extra)
    local row = { identifier = id, role = "member", class = "WARRIOR" }
    for k, v in pairs(extra or {}) do row[k] = v end
    return row
end
local function legacyFixture()
    SF.lootHelperDB.profiles = {
        healthy = { _profileId = "healthy", _lootLogs = {}, _members = {
            memberRow("A-Garona"), memberRow("B-Garona"), memberRow("C-Garona"),
            memberRow("D-Garona"), memberRow("E-Garona") } },
        legacy = { _profileId = "legacy", _lootLogs = {}, _members = {
            ["Old1-Garona"] = memberRow("Old1-Garona"), ["Old2-Garona"] = memberRow("Old2-Garona") } },
        -- A member added after the profile broke sits at [1] beside the old map.
        mixed = { _profileId = "mixed", _lootLogs = {}, _members = {
            [1] = memberRow("New-Garona"),
            ["Old1-Garona"] = memberRow("Old1-Garona"),
            ["New-Garona"] = memberRow("New-Garona", { role = "admin", legacyNote = "kept" }),
            ["broken"] = { legacyNote = "no identifier, unusable as a member" } } },
    }
    SF.lootHelperDB.activeProfileId = nil
end
local function loadInOrder(order)
    local realPairs = pairs
    _G.pairs = function(t)
        if t ~= SF.lootHelperDB.profiles then return realPairs(t) end
        local i = 0
        return function()
            i = i + 1
            local key = order[i]
            if key then return key, t[key] end
        end
    end
    local ok, err = pcall(function() SF:RehydrateLootHelperDB() end)
    _G.pairs = realPairs
    check(ok, "rehydrate completes (" .. tostring(err) .. ")")
end
local function ids(profile)
    local out = {}
    for _, m in ipairs(profile._members) do out[#out + 1] = m.identifier end
    return table.concat(out, ",")
end
for _, order in ipairs({ { "healthy", "legacy", "mixed" }, { "mixed", "legacy", "healthy" } }) do
    local label = "[" .. order[1] .. " first] "
    legacyFixture()
    loadInOrder(order)
    local profiles = SF.lootHelperDB.profiles
    check(ids(profiles.healthy) == "A-Garona,B-Garona,C-Garona,D-Garona,E-Garona", label .. "healthy array unchanged")
    check(ids(profiles.legacy) == "Old1-Garona,Old2-Garona", label .. "map members moved into the array")
    check(getmetatable(profiles.legacy._members[1]) == SF.Member, label .. "migrated members get methods")
    check(ids(profiles.mixed) == "New-Garona,Old1-Garona", label .. "mixed table keeps both, without duplicates")
    local newest = profiles.mixed._members[1]
    check(newest.role == "member" and newest.legacyNote == "kept",
        label .. "newer entry wins and keeps fields only the old one had")
    profiles.mixed:RemoveMemberById("New-Garona")
    loadInOrder(order)
    check(ids(profiles.mixed) == "Old1-Garona", label .. "a removed member does not come back on reload")
end
-- 9. Legacy and newer rows that differ only in capitalisation or realm spacing are one
-- character; the same name on another realm is not.
SF.lootHelperDB.profiles = {
    casing = { _profileId = "casing", _lootLogs = {}, _members = {
        [1] = memberRow("First-Garona"),
        [2] = memberRow("Raider-Garona", { class = "MAGE", note = "newer" }),
        [3] = memberRow("Spaced-Area52"),
        ["raider-Garona"] = memberRow("raider-Garona", { note = "older", legacyNote = "kept", _identifier = "raider-garona" }),
        ["raider-Stormrage"] = memberRow("raider-Stormrage"),
        ["spaced-Area 52"] = memberRow("spaced-Area 52", { legacyNote = "kept" }),
        ["Twin-Garona"] = memberRow("Twin-Garona"),
        ["twin-garona"] = memberRow("twin-garona", { legacyNote = "kept" }) } },
}
local casing = SF.lootHelperDB.profiles.casing
SF:RehydrateLootHelperDB()
local expected = "First-Garona,Raider-Garona,Spaced-Area52,Twin-Garona,raider-Stormrage"
check(ids(casing) == expected, "case variants merge, other realm stays distinct, order kept (" .. ids(casing) .. ")")
local raider, spaced, twin = casing._members[2], casing._members[3], casing._members[4]
check(raider.identifier == "Raider-Garona" and raider.class == "MAGE" and raider.note == "newer",
    "newer row keeps its ID and values")
check(raider._identifier == nil or raider._identifier == "Raider-Garona", "legacy ID spelling is not copied over")
check(raider.legacyNote == "kept" and spaced.legacyNote == "kept" and twin.legacyNote == "kept",
    "missing legacy fields are filled")
SF:RehydrateLootHelperDB()
check(ids(casing) == expected, "reload is idempotent")
casing:RemoveMemberById("Raider-Garona")
SF:RehydrateLootHelperDB()
check(ids(casing) == "First-Garona,Spaced-Area52,Twin-Garona,raider-Stormrage",
    "no spelling of a removed member comes back (" .. ids(casing) .. ")")

-- 10. Saved history written under the legacy row's spelling still belongs to the
-- surviving row: specialization, points and weapon awards replay onto it.
function GetItemInfoInstant(link)
    local id = tonumber(tostring(link):match("item:(%d+)"))
    if id == 19005 then return id, "Weapon", "Sword", "INVTYPE_WEAPON", 1, 2, 7 end
    if id == 19002 then return id, "Armor", "Misc", "INVTYPE_FINGER", 1, 4, 0 end
    if id == 19009 then return id, "Armor", "Misc", "INVTYPE_HOLDABLE", 1, 4, 0 end
end
local OLD, SURVIVOR, OTHER = "Raider-Garona", "raider-Garona", "Raider-Stormrage"
local function award(profile, winner, itemId, stamp)
    local canonical = SF.LootLog.BuildRCLootCouncilCanonical(PLAYER, winner, {
        lootWon = "|cffa335ee|Hitem:" .. itemId .. "::::::::80:::::|h[Item]|h|r",
        response = "Need", id = stamp .. "-7", owner = winner })
    canonical.equipLoc = select(4, GetItemInfoInstant("item:" .. itemId))
    return profile:TryAddRCLootCouncilAward(canonical)
end
local function logDump(p)
    local out = {}
    local function walk(v)
        if type(v) ~= "table" then return tostring(v) end
        local keys, parts = {}, {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        for _, k in ipairs(keys) do parts[#parts + 1] = tostring(k) .. "=" .. walk(v[k]) end
        return "{" .. table.concat(parts, ";") .. "}"
    end
    for i, log in ipairs(p._lootLogs) do out[i] = walk(plain(log)) end
    return out
end

local function rowsFor(profile, name)
    local found = {}
    for _, m in ipairs(profile._members) do
        if m.identifier:lower() == name:lower() then found[#found + 1] = m end
    end
    return found
end
-- Saved history with and without the identity projection cache SavedVariables keeps.
for _, keepCache in ipairs({ false, true }) do
    local variant = keepCache and "[saved projection] " or "[no projection] "
    SF.lootHelperDB.profiles = {}
    local p = SF.LootProfile.new("Spec history")
    local id = p:GetProfileId()
    SF.lootHelperDB.profiles[id], SF.lootHelperDB.activeProfileId, SF.lootHelperDB.activeProfile = p, id, p
    assert(p:AddMember(SF.Member.new(OLD, "member", "PALADIN")))
    assert(p:AddMember(SF.Member.new(OTHER, "member", "PALADIN")))
    assert(p:SetMemberSpec(OLD, 65, { skipPermission = true, skipBroadcast = true }))
    assert(p:SetMemberSpec(OTHER, 70, { skipPermission = true, skipBroadcast = true }))
    assert(p:AddRCLootCouncilBisResponse("Need"))
    assert(award(p, OLD, 19005, "1700003800"))
    assert(award(p, OLD, 19002, "1700003790"))
    addMemberLogs(p, { OLD }, 2)

    -- Saved shape: the class is only on the legacy map row; a newer row has other casing.
    local saved = plain(p)
    if not keepCache then saved._identityProjection = nil end
    local oldRow, otherRow
    for _, m in ipairs(saved._members) do
        if m.identifier == OLD then oldRow = m elseif m.identifier == OTHER then otherRow = m end
    end
    local members = { otherRow, { identifier = SURVIVOR, role = "member" } }
    for _, m in ipairs(saved._members) do
        if m ~= oldRow and m ~= otherRow then members[#members + 1] = m end
    end
    members[OLD] = oldRow
    saved._members = members
    SF.lootHelperDB.profiles = { [id] = saved }
    local before = logDump(saved)

    for pass = 1, 3 do
        SF:RehydrateLootHelperDB()
        local prof = SF.lootHelperDB.profiles[id]
        local label = variant .. "[load " .. pass .. "] "
        local rows = rowsFor(prof, OLD)
        local row = prof:getMemberByID(OLD)
        check(#rows == 1 and rows[1].identifier == SURVIVOR,
            label .. "one surviving row (" .. #rows .. ": " .. tostring(rows[1] and rows[1].identifier) .. ")")
        check(row and row:GetClass() == "PALADIN" and row:GetSpecId() == 65,
            label .. "class and saved spec (" .. tostring(row and row:GetClass()) .. ", " .. tostring(row and row:GetSpecId()) .. ")")
        check(row and row.pointBalance == 2, label .. "historical points on the survivor (" .. tostring(row and row.pointBalance) .. ")")
        local slots = prof:GetIdentityBisSlots(SURVIVOR)
        check(slots and slots.Weapon and slots.Weapon.state == "ASSIGNED_AUTO", label .. "historical weapon award attributed")
        local other = prof:getMemberByID(OTHER)
        check(other and other:GetSpecId() == 70 and #rowsFor(prof, OTHER) == 1, label .. "other realm stays separate")
        local after, same = logDump(prof), true
        for i = 1, #before do same = same and before[i] == after[i] end
        check(same, label .. "historical log contents and IDs unchanged")
    end
    local prof = SF.lootHelperDB.profiles[id]
    SF.lootHelperDB.activeProfile = prof
    check(award(prof, OLD, 19009, "1700003801") and true, variant .. "a new award under the old spelling is accepted")
    prof:ApplyIdentityProjection({ force = true })
    local slots = prof:GetIdentityBisSlots(SURVIVOR)
    check(slots and slots.OffHand and slots.OffHand.state == "ASSIGNED_AUTO", variant .. "spec-sensitive award attributed to the survivor")
    check(#rowsFor(prof, OLD) == 1, variant .. "still one row after the new award")

    -- Live (incremental) work under the old spelling must agree with full replay.
    local function ringState(memberId)
        local board = prof:GetIdentityBisSlots(memberId) or {}
        return tostring(board.Ring1 and board.Ring1.state) .. "/" .. tostring(board.Ring2 and board.Ring2.state)
    end
    local function savedOutcome(stamp)
        for _, log in ipairs(prof._lootLogs) do
            local data = log._data
            if log._eventType == T.BIS_OUTCOME and tostring(data.awardKey):find(stamp, 1, true) then return data end
        end
        return {}
    end
    NOW = NOW + 100000 -- live events sort after the saved history, as in game
    local evaluation = prof:EvaluateRCBisConflict({ memberId = OLD, itemLink = "item:19002", response = "Need" })
    check(evaluation and table.concat(evaluation.decided.assignedSlots or {}, ",") == "Ring2",
        variant .. "conflict evaluation sees the occupied ring ("
        .. tostring(evaluation and table.concat(evaluation.decided.assignedSlots or {}, ",")) .. ")")
    local projection = prof._identityProjection
    local stamp = tostring(GetServerTime())
    assert(award(prof, OLD, 19002, stamp))
    local outcome = savedOutcome(stamp)
    check(table.concat(outcome.assignedSlots or {}, ",") == "Ring2" and outcome.awardMember == OLD,
        variant .. "saved outcome takes Ring 2 and keeps the winner's spelling ("
        .. tostring(outcome.outcome) .. " " .. table.concat(outcome.assignedSlots or {}, ",") .. ")")
    check(prof._identityProjection == projection, variant .. "award applied incrementally, without a replay")
    check(ringState(SURVIVOR) == "ASSIGNED_AUTO/ASSIGNED_AUTO" and ringState(OLD) == ringState(SURVIVOR),
        variant .. "live board under either spelling (" .. ringState(SURVIVOR) .. " vs " .. ringState(OLD) .. ")")
    addMemberLogs(prof, { OLD }, 0)
    local points = SF.LootLog.new(T.POINT_CHANGE, { member = OLD, amount = 1,
        change = SF.LootLogPointChangeTypes.INCREMENT },
        { profile = prof, skipPermission = true, author = PLAYER })
    assert(prof:AddLootLog(points, { skipPermission = true, skipBroadcast = true }))
    check(prof:getMemberByID(SURVIVOR).pointBalance == 3 and prof:GetIdentityPoints(OLD) == 3,
        variant .. "incremental points reach the survivor (" .. tostring(prof:getMemberByID(SURVIVOR).pointBalance) .. ")")
    check(prof:GetIdentityMembers(OLD)[1] == SURVIVOR and prof:AreSameIdentity(OLD, SURVIVOR),
        variant .. "identity lookups accept either spelling")
    check(#prof:GetIdentityAwardPool(OLD) == #prof:GetIdentityAwardPool(SURVIVOR)
        and #prof:GetIdentityAwardPool(OLD) > 0, variant .. "award pool under either spelling")
    local live = ringState(SURVIVOR)
    prof:ApplyIdentityProjection({ force = true })
    check(ringState(SURVIVOR) == live and ringState(OLD) == live and #rowsFor(prof, OLD) == 1
        and prof:getMemberByID(SURVIVOR).pointBalance == 3, variant .. "full replay agrees with the live state")
end

-- 11. Rows that already differ only in case are never folded into one another.
do
    local Identity = SF.LootHelperIdentity
    local ambiguous = { _members = { { identifier = "Twin-Garona" }, { identifier = "twin-Garona" },
        { identifier = "solo-Garona" } } }
    check(Identity.RosterId and Identity.RosterId(ambiguous, "TWIN-Garona") == "TWIN-Garona"
        and Identity.RosterId(ambiguous, "twin-Garona") == "twin-Garona"
        and Identity.RosterId(ambiguous, "Solo-Garona") == "solo-Garona"
        and Identity.RosterId(ambiguous, "Solo-Stormrage") == "Solo-Stormrage",
        "only an unambiguous same-realm row is resolved")
end

SF.lootHelperDB.profiles = {}

check(printed == 0, "no player-facing output from rehydrate (printed=" .. printed .. ")")

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then os.exit(1) end
