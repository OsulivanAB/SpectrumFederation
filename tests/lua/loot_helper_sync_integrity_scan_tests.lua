-- Production-Lua tests for the call-local exact-author index used by the Loot Helper
-- integrity-window pass (ComputeWindowMismatchRequests).
-- Run from the repository root: lua5.1 tests/lua/loot_helper_sync_integrity_scan_tests.lua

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

local PLAYER = "Owner-Garona"
local OWNER = "Owner-Garona"
local ALT_A = "Alpha-Garona"
local ALT_B = "Bravo-Garona"
local ALT_C = "Charlie-Garona"
local ALT_D = "Delta-Garona"
local ALT_E = "Echo-Garona"
local OTHER = "Other-Garona"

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
loadModule("SpectrumFederation/modules/LootHelper/SyncProtocol.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/00_Namespace.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/01_Constants.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/02_State.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/05_Scheduling.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/16_ProfileIntegration.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/07_Validation.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/08_Requests.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/12_LiveUpdates.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/09_AdminConvergence.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/10_Handshake.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/11_Heartbeat.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/14_HandlersControl.lua")
loadModule("SpectrumFederation/modules/LootHelperSync/15_HandlersBulk.lua")

function SF:GetPlayerFullIdentifier()
    return PLAYER
end

function SF:GetPlayerClass()
    return "WARRIOR"
end

function SF:PrintError(message)
    printed[#printed + 1] = { "error", tostring(message) }
end

function SF:PrintWarning(message)
    printed[#printed + 1] = { "warn", tostring(message) }
end

function SF:PrintInfo(message)
    printed[#printed + 1] = { "info", tostring(message) }
end

SF.Debug = {
    Info = function() end,
    Warn = function() end,
    Error = function() end,
    Verbose = function() end,
}

local Sync = SF.LootHelperSync
local ProductionSync = {
    BroadcastSessionHeartbeat = Sync.BroadcastSessionHeartbeat,
    QueueRepairRanges = Sync.QueueRepairRanges,
    GetRequestTargets = Sync.GetRequestTargets,
    SendJoinStatus = Sync.SendJoinStatus,
    ProcessRepairConvergenceTick = Sync._ProcessRepairConvergenceTick,
}
local deferredAfter = {}
function Sync:FindLocalProfileById(profileId)
    return SF.lootHelperDB and SF.lootHelperDB.profiles and SF.lootHelperDB.profiles[profileId]
end
function Sync:RunAfter(delaySec, fn)
    delaySec = tonumber(delaySec) or 0
    if delaySec <= 0 then
        fn()
        return
    end
    deferredAfter[#deferredAfter + 1] = fn
end
function runDeferred()
    local queued = deferredAfter
    deferredAfter = {}
    for i = 1, #queued do
        queued[i]()
    end
end
function Sync:IsBulkTransferAllowed()
    return true
end
function Sync:_EnforceGroupedSessionActive()
    return "RAID"
end
function Sync:RequestGapRepair()
end
function Sync:RequestProfileSnapshot()
end
function Sync:_SelfId()
    return PLAYER
end
function Sync:QueueRepairRanges()
    return true
end
function Sync:_PersistSessionState()
end
function Sync:_GetSessionSafeModePayload()
    return {}
end
function Sync:_ApplySessionSafeModeFromPayload()
end
function Sync:EnsureHeartbeatMonitor()
end
function Sync:EnsureRepairConvergence()
end
function Sync:_KickRepairConvergence()
end
function Sync:_GetAddonVersion()
    return "1.5.0-beta.2"
end
function Sync:TouchPeer()
end
function Sync:IsSafeModeEnabled()
    return false
end
function Sync:_Now()
    return 0
end
function Sync:_NextNonce(tag)
    return tostring(tag or "N") .. "1"
end
function Sync:BroadcastSessionStart()
end
function Sync:UpdatePeersFromRoster()
end
function Sync:GetPeer()
    return { inGroup = true }
end
function Sync:_MInc()
end
function Sync:_MObserve()
end
function Sync:_MetricsUpdateRequestQueueGauges()
end
function Sync:SetPeerSyncState()
end
function Sync:BroadcastSessionHeartbeat()
end

local capturedComm = {}
SF.LootHelperComm = {
    Send = function(_, prefix, msgType, payload, dist, target)
        capturedComm[#capturedComm + 1] = {
            prefix = prefix,
            msgType = msgType,
            payload = payload,
            target = target,
        }
    end,
}

local function resetEnv()
    printed = {}
    deferredAfter = {}
    capturedComm = {}
    PLAYER = "Owner-Garona"
    NOW = 1700001000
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
        requests = {},
        helpers = {},
        authorMax = {},
        repairQueue = { order = {}, items = {} },
        convergence = {},
        _adminConvergence = nil,
        peers = {},
    }
    for _, peerName in ipairs({ OWNER, OTHER, ALT_A, ALT_B, ALT_C, ALT_D, ALT_E, "Member-Garona", "Foxtrot-Garona", "Zulu-Garona", "AlphaAdmin-Garona" }) do
        Sync.state.peers[peerName] = { inGroup = true, online = true }
    end
    Sync._identityAdminReconcileNeeded = {}
    Sync._identityAdminReconcilePending = {}
    Sync._pendingLiveRelationship = {}
    Sync._consideringIdentitySideEffects = nil
    Sync._flushingLiveRelationship = nil
    Sync._liveRelationshipInFlight = nil
end


-- ---------------------------------------------------------------------------
-- Fixtures: stub logs that count visits. A "visit" is a GetAuthor() read, the
-- first thing every scan does for every log it looks at.
-- ---------------------------------------------------------------------------
local visits = 0
local fpReads = 0
local LogMT = {}
LogMT.__index = LogMT
function LogMT:GetAuthor() visits = visits + 1; return self._author end
function LogMT:GetCounter() return self._counter end
function LogMT:GetID() return self._id end
function LogMT:GetFingerprint() fpReads = fpReads + 1; return self._fingerprint end

local function newLog(author, counter, id, fp)
    return setmetatable({ _author = author, _counter = counter, _id = id, _fingerprint = fp }, LogMT)
end

local PROFILE_ID = "profile-scan"
local function newProfile(logs)
    return {
        _profileId = PROFILE_ID,
        _lootLogs = logs or {},
        _authorWindowSummaryDirty = true,
        GetProfileId = function(self) return self._profileId end,
        GetLootLogs = function(self) return self._lootLogs end,
        ComputeAuthorWindowSummary = SF.LootProfile.ComputeAuthorWindowSummary,
        GetLogById = function(self, id)
            for _, l in ipairs(self._lootLogs) do
                if l._id == id then return l end
            end
            return nil
        end,
    }
end

local function installLocal(logs)
    resetEnv()
    local profile = newProfile(logs)
    SF.lootHelperDB.profiles[PROFILE_ID] = profile
    Sync.state.profileId = PROFILE_ID
    return profile
end

-- Verbatim copy of the pre-change _ScanExactAuthorRange (full-history scan per
-- call) used as the differential oracle.
local function OracleRollup(rows)
    local checksum = 5381
    table.sort(rows)
    for _, row in ipairs(rows) do
        for i = 1, #row do
            checksum = (checksum * 33 + row:byte(i)) % 2147483647
        end
    end
    return checksum
end

local function OracleScan(self, profileId, author, fromCounter, toCounter)
    local count, maxInRange = 0, 0
    local rows = {}
    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        return 0, 0, OracleRollup(rows)
    end

    local seenIds = {}
    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        if a == author then
            local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
            c = tonumber(c)
            if c then
                c = math.floor(c)
                if c >= fromCounter and c <= toCounter then
                    count = count + 1
                    if c > maxInRange then
                        maxInRange = c
                    end
                    local id = (log.GetID and log:GetID()) or log._id or ""
                    local fingerprint = (log.GetFingerprint and log:GetFingerprint()) or log._fingerprint or 0
                    if id ~= "" then
                        seenIds[id] = true
                    end
                    rows[#rows + 1] = ("%s=%s"):format(id, tostring(fingerprint))
                end
            end
        end
    end

    local suppressed = self:_SuppressedBisRows(profileId)
    if suppressed then
        for _, row in pairs(suppressed) do
            if type(row) == "table" and row.author == author and not seenIds[row.id] then
                local c = tonumber(row.counter)
                if c and type(row.id) == "string" and row.id ~= "" then
                    c = math.floor(c)
                    if c >= fromCounter and c <= toCounter then
                        count = count + 1
                        if c > maxInRange then
                            maxInRange = c
                        end
                        rows[#rows + 1] = ("%s=%s"):format(row.id, tostring(row.fingerprint or 0))
                    end
                end
            end
        end
    end

    return count, maxInRange, OracleRollup(rows)
end

local productionScan = Sync._ScanExactAuthorRange
local function withOracle(fn)
    Sync._ScanExactAuthorRange = function(self, pid, a, f, t, _, storedOnly)
        if not storedOnly then return OracleScan(self, pid, a, f, t) end
        -- Stored rows only: the original scan with no ignored BiS rows.
        local kept = self.state._suppressedBisOutcomes
        self.state._suppressedBisOutcomes = nil
        local c, m, ck = OracleScan(self, pid, a, f, t)
        self.state._suppressedBisOutcomes = kept
        return c, m, ck
    end
    local ok, a, b, c = pcall(fn)
    Sync._ScanExactAuthorRange = productionScan
    if not ok then error(a, 0) end
    return a, b, c
end

local function canon(v, depth)
    depth = depth or 0
    if type(v) ~= "table" then return tostring(v) end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
    local out = {}
    for _, k in ipairs(keys) do
        out[#out + 1] = tostring(k) .. "=" .. canon(v[k], depth + 1)
    end
    return "{" .. table.concat(out, ",") .. "}"
end

-- Mismatch output order follows pairs(remoteSummary) across authors, which is
-- stable for one table but not meaningful, so compare author-sorted.
local function canonMismatches(list)
    local items = {}
    for _, m in ipairs(list) do items[#items + 1] = canon(m) end
    table.sort(items)
    return table.concat(items, "|")
end

local function summaryOf(logs)
    return newProfile(logs):ComputeAuthorWindowSummary(Sync:GetIntegrityWindowSize())
end

-- Deterministic PRNG so failures reproduce.
local seed = 12345
local function rnd(n)
    seed = (seed * 1103515245 + 12345) % 2147483648
    return (seed % n) + 1
end

local AUTHORS = { "Owner-Garona", "owner-Garona", "Alpha-Garona", "Bravo-Garona" }

local function randomLogs(maxCounter, density, tag, fpVariants)
    local logs = {}
    for _, author in ipairs(AUTHORS) do
        for c = 1, maxCounter do
            if rnd(100) <= density then
                local id = ("%s:%d"):format(author, c)
                if rnd(40) == 1 then id = id .. "#" .. tag end -- different id, same counter
                logs[#logs + 1] = newLog(author, c, id, rnd(fpVariants))
                if rnd(60) == 1 then -- duplicate id row
                    logs[#logs + 1] = newLog(author, c, id, rnd(fpVariants))
                end
            end
        end
    end
    return logs
end

-- ---------------------------------------------------------------------------
-- 1. Direct _ScanExactAuthorRange equivalence (indexed vs original scan)
-- ---------------------------------------------------------------------------
do
    local logs = {
        newLog("A-Garona", 1, "A:1", 11),
        newLog("A-Garona", 2, "A:2", 12),
        newLog("A-Garona", 2.7, "A:2b", 13),      -- floor() to 2
        newLog("A-Garona", "3", "A:3", 14),        -- numeric string counter
        newLog("A-Garona", "x", "A:bad", 15),      -- non-numeric: ignored
        newLog("A-Garona", 30, "A:30", 16),        -- later retained row
        newLog("a-Garona", 4, "a:4", 17),          -- alias spelling is a different exact author
        newLog("A-Garona", 5, "A:5", 18),
        newLog("A-Garona", 5, "A:5", 19),          -- duplicate id
        newLog("A-Garona", 6, "", 20),             -- empty id
        { _author = "A-Garona", _counter = 7, _id = "A:raw7", _fingerprint = 21 }, -- no accessors
    }
    installLocal(logs)
    Sync.state._suppressedBisOutcomes = {
        [PROFILE_ID] = {
            k1 = { author = "A-Garona", id = "A:8", counter = 8, fingerprint = 99 },
            k2 = { author = "A-Garona", id = "A:5", counter = 5, fingerprint = 77 }, -- already stored: seenIds skip
            k3 = { author = "a-Garona", id = "a:9", counter = 9, fingerprint = 55 },
        },
    }
    local idx = Sync:_NewExactAuthorIndex(PROFILE_ID)
    local mismatches = 0
    for _, author in ipairs({ "A-Garona", "a-Garona", "Nobody-Garona" }) do
        for from = 0, 12 do
            for to = from - 1, 31 do
                local oc, om, ock = OracleScan(Sync, PROFILE_ID, author, from, to)
                local nc, nm, nck = Sync:_ScanExactAuthorRange(PROFILE_ID, author, from, to, idx)
                local lc, lm, lck = Sync:_ScanExactAuthorRange(PROFILE_ID, author, from, to)
                if oc ~= nc or om ~= nm or ock ~= nck or oc ~= lc or om ~= lm or ock ~= lck then
                    mismatches = mismatches + 1
                end
                local kept = Sync.state._suppressedBisOutcomes
                Sync.state._suppressedBisOutcomes = nil
                local sc, sm, sck = OracleScan(Sync, PROFILE_ID, author, from, to)
                Sync.state._suppressedBisOutcomes = kept
                local ic, im, ick = Sync:_ScanExactAuthorRange(PROFILE_ID, author, from, to, idx, true)
                if sc ~= ic or sm ~= im or sck ~= ick then
                    mismatches = mismatches + 1
                end
            end
        end
    end
    assertEq(mismatches, 0, "indexed and unindexed scans equal the original scan for every author/range")
    -- fractional range bounds behave identically
    local oc, om, ock = OracleScan(Sync, PROFILE_ID, "A-Garona", 1.5, 5.5)
    local nc, nm, nck = Sync:_ScanExactAuthorRange(PROFILE_ID, "A-Garona", 1.5, 5.5, idx)
    assertTrue(oc == nc and om == nm and ock == nck, "fractional bounds match the original scan")

    -- Missing profile: original returns the empty rollup even when suppressed rows exist.
    SF.lootHelperDB.profiles[PROFILE_ID] = nil
    local mc, mm, mck = Sync:_ScanExactAuthorRange(PROFILE_ID, "A-Garona", 1, 10, Sync:_NewExactAuthorIndex(PROFILE_ID))
    local oc2, om2, ock2 = OracleScan(Sync, PROFILE_ID, "A-Garona", 1, 10)
    assertTrue(mc == oc2 and mm == om2 and mck == ock2 and mc == 0, "missing profile returns the empty result with an index")
end

-- ---------------------------------------------------------------------------
-- 2. ComputeWindowMismatchRequests differential (matching / divergent /
--    gaps / aliases / partial windows / suppressed BiS / duplicate ids)
-- ---------------------------------------------------------------------------
local function runDifferential(label, localLogs, remoteLogs, opts)
    opts = opts or {}
    installLocal(localLogs)
    if opts.suppressed then
        Sync.state._suppressedBisOutcomes = { [PROFILE_ID] = opts.suppressed }
    end
    local remote = opts.remoteSummary or summaryOf(remoteLogs)
    local contig = Sync:ComputeContigAuthorMax(PROFILE_ID)
    local before = withOracle(function()
        return Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig)
    end)
    local after = Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig)
    assertEq(canonMismatches(after), canonMismatches(before), label .. ": mismatch requests identical")
    return after, before
end

do -- matching histories: nothing to request
    local logs = randomLogs(120, 100, "m", 3)
    local localLogs, remoteLogs = {}, {}
    for _, l in ipairs(logs) do
        localLogs[#localLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint)
        remoteLogs[#remoteLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint)
    end
    local after = runDifferential("matching", localLogs, remoteLogs)
    assertEq(#after, 0, "matching histories request nothing")
end

do -- divergent: missing local rows, fingerprint replacement, extra local rows
    seed = 777
    local remoteLogs = randomLogs(100, 90, "r", 4)
    local localLogs = {}
    for _, l in ipairs(remoteLogs) do
        local roll = rnd(10)
        if roll == 1 then
            -- missing locally
        elseif roll == 2 then
            localLogs[#localLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint + 100) -- fingerprint replaced
        else
            localLogs[#localLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint)
        end
    end
    for c = 101, 130 do
        localLogs[#localLogs + 1] = newLog("Owner-Garona", c, "Owner-Garona:" .. c, 1) -- local-only extras
    end
    local after = runDifferential("divergent", localLogs, remoteLogs)
    assertTrue(#after > 0, "divergent histories request integrity ranges")
end

do -- gaps and partial windows: remote summary advertises maxCounter < toCounter
    local remoteLogs, localLogs = {}, {}
    for _, c in ipairs({ 1, 2, 3, 7, 8, 26, 27, 40, 51, 52, 53, 54 }) do
        remoteLogs[#remoteLogs + 1] = newLog("Owner-Garona", c, "Owner-Garona:" .. c, c)
    end
    for _, c in ipairs({ 1, 2, 3, 8, 26, 27, 51, 52 }) do
        localLogs[#localLogs + 1] = newLog("Owner-Garona", c, "Owner-Garona:" .. c, c)
    end
    local after = runDifferential("gaps/partial", localLogs, remoteLogs)
    assertTrue(#after > 0, "gappy local history requests integrity ranges")
    -- hand-built partial window: advertiser's filled frontier is 12 of 1..25
    local partial = { ["Alpha-Garona"] = { { fromCounter = 1, toCounter = 25, count = 2, maxCounter = 12, checksum = 1 } } }
    runDifferential("handmade partial window", {}, {}, { remoteSummary = partial })
end

do -- alias authors: remote advertises one spelling, local holds another
    local remoteLogs, localLogs = {}, {}
    for c = 1, 30 do
        remoteLogs[#remoteLogs + 1] = newLog("owner-Garona", c, "owner-Garona:" .. c, c)
        localLogs[#localLogs + 1] = newLog("Owner-Garona", c, "Owner-Garona:" .. c, c)
    end
    local after = runDifferential("aliases", localLogs, remoteLogs)
    assertTrue(#after > 0, "an alias spelling is not exact-author containment (original semantics kept)")
end

do -- suppressed BIS_OUTCOME rows + seenIds de-duplication
    local remoteLogs, localLogs = {}, {}
    for c = 1, 50 do
        remoteLogs[#remoteLogs + 1] = newLog("Alpha-Garona", c, "Alpha-Garona:" .. c, c)
        if c ~= 10 and c ~= 33 then -- suppressed locally instead of stored
            localLogs[#localLogs + 1] = newLog("Alpha-Garona", c, "Alpha-Garona:" .. c, c)
        end
    end
    local after = runDifferential("suppressed BiS", localLogs, remoteLogs, {
        suppressed = {
            a = { author = "Alpha-Garona", id = "Alpha-Garona:10", counter = 10, fingerprint = 10 },
            b = { author = "Alpha-Garona", id = "Alpha-Garona:33", counter = 33, fingerprint = 33 },
            c = { author = "Alpha-Garona", id = "Alpha-Garona:5", counter = 5, fingerprint = 5 }, -- stored too
        },
    })
    assertEq(#after, 0, "suppressed rows complete the advertised windows exactly as before")
end

do -- cached proof whose local row fingerprint was later replaced
    local remoteLogs, localLogs = {}, {}
    for c = 1, 25 do
        remoteLogs[#remoteLogs + 1] = newLog("Bravo-Garona", c, "Bravo-Garona:" .. c, c)
        localLogs[#localLogs + 1] = newLog("Bravo-Garona", c, "Bravo-Garona:" .. c, c + 1000) -- diverges
    end
    installLocal(localLogs)
    local remote = summaryOf(remoteLogs)
    local window = remote["Bravo-Garona"][1]
    local evidence = {}
    for c = 1, 25 do evidence[#evidence + 1] = { id = "Bravo-Garona:" .. c, fingerprint = c + 1000 } end
    Sync:_MarkAdvertisedWindowContained(PROFILE_ID, "Bravo-Garona", window, evidence)
    local contig = Sync:ComputeContigAuthorMax(PROFILE_ID)
    assertEq(#Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig), 0, "a valid cached proof still short-circuits the window")
    localLogs[3]._fingerprint = 5555 -- trusted replacement of the same id
    local after = Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig)
    local before = withOracle(function() return Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig) end)
    assertEq(canonMismatches(after), canonMismatches(before), "fingerprint replacement: results identical")
    assertEq(#after, 1, "fingerprint replacement invalidates the cached proof and re-requests the window")
end

do -- fuzz: many random local/remote pairs
    local diffs, windowsChecked = 0, 0
    seed = 4242
    for trial = 1, 150 do
        local remoteLogs = randomLogs(rnd(90), 30 + rnd(70), "r", 3)
        local localLogs = {}
        for _, l in ipairs(remoteLogs) do
            local roll = rnd(10)
            if roll == 1 then
            elseif roll == 2 then
                localLogs[#localLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint + 7)
            else
                localLogs[#localLogs + 1] = newLog(l._author, l._counter, l._id, l._fingerprint)
            end
        end
        for _ = 1, rnd(6) do
            local a = AUTHORS[rnd(#AUTHORS)]
            local c = rnd(120)
            localLogs[#localLogs + 1] = newLog(a, c, a .. ":x" .. c, rnd(3))
        end
        local suppressed = nil
        if rnd(3) == 1 then
            suppressed = {}
            for i = 1, rnd(4) do
                local a = AUTHORS[rnd(#AUTHORS)]
                local c = rnd(90)
                suppressed["s" .. i] = { author = a, id = ("%s:%d"):format(a, c), counter = c, fingerprint = rnd(3) }
            end
        end
        installLocal(localLogs)
        if suppressed then Sync.state._suppressedBisOutcomes = { [PROFILE_ID] = suppressed } end
        local remote = summaryOf(remoteLogs)
        for _, ws in pairs(remote) do windowsChecked = windowsChecked + #ws end
        local contig = Sync:ComputeContigAuthorMax(PROFILE_ID)
        local before = withOracle(function() return Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig) end)
        local after = Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig)
        if canonMismatches(after) ~= canonMismatches(before) then diffs = diffs + 1 end
    end
    assertEq(diffs, 0, "fuzz: identical mismatch requests for 150 random history pairs (" .. windowsChecked .. " windows)")
end

-- ---------------------------------------------------------------------------
-- 3. Call-local lifetime: the index is not retained and reflects later changes.
-- ---------------------------------------------------------------------------
do
    local logs = {}
    for c = 1, 25 do logs[#logs + 1] = newLog("Alpha-Garona", c, "Alpha-Garona:" .. c, c) end
    installLocal(logs)
    local remote = summaryOf(logs)
    local contig = Sync:ComputeContigAuthorMax(PROFILE_ID)
    assertEq(#Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig), 0, "pass 1: window contained")
    local keysBefore = 0
    for _ in pairs(Sync.state) do keysBefore = keysBefore + 1 end
    table.remove(logs, 10)
    assertEq(#Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig), 1, "pass 2 sees the removed row (no stale cache)")
    local keysAfter = 0
    for _ in pairs(Sync.state) do keysAfter = keysAfter + 1 end
    assertEq(keysAfter, keysBefore, "no persistent index is added to Sync.state")
end

-- ---------------------------------------------------------------------------
-- 4. Production heartbeat entry point + log-visit growth.
--    The member receives SES_HEARTBEAT via HandleSessionHeartbeat; the advertiser
--    diverges in every window so every advertised window needs the proof scan.
-- ---------------------------------------------------------------------------
local MEMBER_ID = "Member-Garona"
local queued

local function buildSized(total)
    local per = math.floor(total / 2)
    local remoteLogs, localLogs = {}, {}
    for _, author in ipairs({ "Owner-Garona", "Alpha-Garona" }) do
        for c = 1, per do
            local id = ("%s:%d"):format(author, c)
            remoteLogs[#remoteLogs + 1] = newLog(author, c, id, c)
            localLogs[#localLogs + 1] = newLog(author, c, id, c + 1) -- every window diverges
        end
    end
    return localLogs, remoteLogs
end

local function heartbeatOnce(localLogs, remoteLogs, useOracle)
    installLocal(localLogs)
    PLAYER = MEMBER_ID
    Sync.state.peers[MEMBER_ID] = { inGroup = true, online = true }
    Sync.state.active = true
    Sync.state.sessionId = "SES1"
    Sync.state.coordinator = OWNER
    Sync.state.coordEpoch = 1
    Sync.state.isCoordinator = false
    Sync.state.heartbeat = {}
    Sync.state._sessionDescriptorAt = -100
    local prevCooldown = Sync.cfg.catchupOnHeartbeatCooldownSec
    Sync.cfg.catchupOnHeartbeatCooldownSec = 0
    queued = {}
    local savedQueue = Sync.QueueRepairRanges
    function Sync:QueueRepairRanges(profileId, ranges, meta)
        queued[#queued + 1] = { ranges = ranges, mode = meta and meta.mode, reason = meta and meta.reason }
        return true
    end
    local payload = {
        sessionId = "SES1",
        profileId = PROFILE_ID,
        coordinator = OWNER,
        coordEpoch = 1,
        helpers = {},
        authorMax = {},
        authorWindowSummary = summaryOf(remoteLogs),
        sentAt = 1,
    }
    visits = 0
    local run = function() Sync:HandleSessionHeartbeat(OWNER, payload) end
    if useOracle then withOracle(run) else run() end
    local total = visits
    Sync.QueueRepairRanges = savedQueue
    Sync.cfg.catchupOnHeartbeatCooldownSec = prevCooldown
    PLAYER = "Owner-Garona"
    local queuedRaw = queued
    return total, canon(queued), payload, queuedRaw
end

local function mismatchVisits(localLogs, remoteLogs, useOracle)
    installLocal(localLogs)
    local remote = summaryOf(remoteLogs)
    local contig = Sync:ComputeContigAuthorMax(PROFILE_ID)
    visits = 0
    local run = function() return Sync:ComputeWindowMismatchRequests(PROFILE_ID, remote, contig) end
    local out
    if useOracle then out = withOracle(run) else out = run() end
    return visits, #out, #remote
end

io.stdout:write("\nlog visits (GetAuthor reads), synthetic sizes, every advertised window diverges\n")
io.stdout:write(string.format("%8s %8s | %14s %14s | %14s %14s\n", "logs", "windows", "mismatch:before", "mismatch:after", "heartbeat:before", "heartbeat:after"))
for _, total in ipairs({ 20, 50, 200, 1000, 5000, 20000 }) do
    local localLogs, remoteLogs = buildSized(total)
    local bv, bn = mismatchVisits(localLogs, remoteLogs, true)
    local av, an = mismatchVisits(localLogs, remoteLogs, false)
    local hbBefore, queuedBefore = heartbeatOnce(localLogs, remoteLogs, true)
    local hbAfter, queuedAfter, _, rawAfter = heartbeatOnce(localLogs, remoteLogs, false)
    local windows = 0
    for _, ws in pairs(summaryOf(remoteLogs)) do windows = windows + #ws end
    io.stdout:write(string.format("%8d %8d | %14d %14d | %14d %14d\n", #localLogs, windows, bv, av, hbBefore, hbAfter))
    assertEq(an, bn, "heartbeat size " .. total .. ": same number of integrity ranges")
    assertEq(queuedAfter, queuedBefore, "heartbeat size " .. total .. ": QueueRepairRanges receives identical ranges")
    -- Inspect the raw queue (the serialized string is "{}" when empty, so its length proves nothing).
    local integrityCalls, integrityRangeCount = 0, 0
    for _, call in ipairs(rawAfter) do
        if call.mode == "integrity" and call.reason == "heartbeat-integrity" then
            integrityCalls = integrityCalls + 1
            integrityRangeCount = integrityRangeCount + #(call.ranges or {})
        end
    end
    assertTrue(integrityCalls >= 1 and integrityRangeCount >= 1,
        "heartbeat size " .. total .. ": a non-empty integrity repair queue with ranges was produced (" .. integrityCalls .. " calls, " .. integrityRangeCount .. " ranges)")
    assertEq(integrityRangeCount, an, "heartbeat size " .. total .. ": queued integrity ranges equal the computed mismatches")
    assertTrue(av <= #localLogs, "size " .. total .. ": integrity pass visits each log at most once (" .. av .. " <= " .. #localLogs .. ")")
    assertTrue(bv >= windows * 1 and (windows < 2 or bv > av), "size " .. total .. ": original grows with windows x logs")
end

-- Repeated heartbeats do not accumulate state or work.
do
    local localLogs, remoteLogs = buildSized(1000)
    local first = heartbeatOnce(localLogs, remoteLogs, false)
    local last
    for _ = 1, 20 do last = heartbeatOnce(localLogs, remoteLogs, false) end
    assertEq(last, first, "20 repeated heartbeats do the same bounded work")
end

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
