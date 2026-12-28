local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- ============================================================================
-- External history catch-up (RC_LOOT_COUNCIL / BONUS_ROLL, counter 0)
-- ============================================================================
--
-- External rows have deterministic ids and no author counter, so the sequential
-- gap, integrity and AUTH_LOGS repairs never see them. This module moves only
-- the missing rows between peers that already hold the profile.
--
--   Authority   Every canonical profile admin may write these rows. The
--               coordinator is the hub. A receiver only inserts ids it does not
--               have, from the canonical admin it asked. It never replaces one.
--   Guarantee   While a session runs, a peer converges on the coordinator's
--               external rows, and the coordinator converges on the rows of
--               any admin who asks it.
--   Detection   The coordinator advertises a digest of its row ids on session
--               start, reannounce and heartbeat. A peer whose digest differs
--               sends the ids it holds in the differing buckets and receives
--               the rows it lacks. An admin's request also shows the
--               coordinator rows it lacks, and it pulls them back.
--   Lifecycle   One outstanding request per target. Unanswered or unhelpful
--               requests back off to BACKOFF_MAX_SEC while the digests differ.
--               Safe mode sends nothing. Session reset drops all of this state.
--   Versions    The digest is an optional field and requests only go to a peer
--               that advertised it, so older clients see no new messages.

local BUCKETS = 16
local MAX_ROWS_PER_RESPONSE = 25
local MAX_HAVE_VALUES = 40000
local SERVE_MIN_INTERVAL_SEC = 3
local PAGE_DELAY_SEC = 4
local MIN_REQUEST_SPACING_SEC = 8
local BACKOFF_BASE_SEC = 30
local BACKOFF_MAX_SEC = 600

local MOD_A = 2147483647
local MOD_B = 2147483629

local REQUEST_KIND = "EXT_ROWS_REQ"

-- Row hashes are immutable with the row id. Weak keys release them with the row.
local rowHashes = setmetatable({}, { __mode = "k" })
local profileIndexes = setmetatable({}, { __mode = "k" })

local function IsExternalRow(log)
    if type(log) ~= "table" or type(log._externalId) ~= "string" or log._externalId == "" then
        return false
    end
    local eventType = (log.GetEventType and log:GetEventType()) or log._eventType
    return SF.LootLog and SF.LootLog.IsExternalHistoryEvent
        and SF.LootLog.IsExternalHistoryEvent(eventType) == true
end

local function RowHash(log)
    local hash = rowHashes[log]
    if hash then return hash end
    local id = (log.GetID and log:GetID()) or log._id
    local a, b = 0, 0
    for i = 1, #id do
        local byte = id:byte(i)
        a = (a * 31 + byte) % MOD_A
        b = (b * 131 + byte) % MOD_B
    end
    hash = { a, b }
    rowHashes[log] = hash
    return hash
end

local function HashKey(a, b)
    return tostring(a) .. ":" .. tostring(b)
end

-- Order-independent index of a profile's external rows. Rebuilt only after the
-- profile's history changes, and each row id is hashed once.
function Sync:_ExternalRowIndex(profile)
    local logs = profile._lootLogs or {}
    local revision = tonumber(profile._lootLogRevision) or 0
    local cached = profileIndexes[profile]
    if cached and cached.logs == logs and cached.size == #logs and cached.revision == revision then
        return cached
    end

    local index = { logs = logs, size = #logs, revision = revision, count = 0, buckets = {} }
    for i = 1, BUCKETS do
        index.buckets[i] = { a = 0, b = 0, rows = {} }
    end
    for i = 1, #logs do
        local log = logs[i]
        if IsExternalRow(log) then
            local hash = RowHash(log)
            local bucket = index.buckets[(hash[1] % BUCKETS) + 1]
            bucket.a = (bucket.a + hash[1]) % MOD_A
            bucket.b = (bucket.b + hash[2]) % MOD_B
            bucket.rows[#bucket.rows + 1] = log
            index.count = index.count + 1
        end
    end
    profileIndexes[profile] = index
    return index
end

-- Function Add this client's external row digest to a session announcement.
-- @param payload table
-- @param profileId string
-- @return nil
function Sync:_AttachExternalRowDigest(payload, profileId)
    if type(payload) ~= "table" then return end
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return end
    local index = self:_ExternalRowIndex(profile)
    local digest = { v = 1, n = index.count }
    if index.count > 0 then
        digest.b = {}
        for i = 1, BUCKETS do
            digest.b[#digest.b + 1] = index.buckets[i].a
            digest.b[#digest.b + 1] = index.buckets[i].b
        end
    end
    payload.externalRows = digest
end

-- Function Keep the digest from an already validated coordinator announcement.
-- An announcement without one (an older coordinator) clears it.
-- @param sender string
-- @param payload table
-- @return nil
function Sync:_RememberExternalRowDigest(sender, payload)
    local digest = type(payload) == "table" and payload.externalRows or nil
    if type(digest) ~= "table" or digest.v ~= 1 or type(digest.n) ~= "number"
        or (digest.n > 0 and (type(digest.b) ~= "table" or #digest.b ~= BUCKETS * 2))
    then
        self.state.externalRowsRemote = nil
        return
    end
    self.state.externalRowsRemote = {
        from = sender,
        profileId = payload.profileId,
        n = digest.n,
        b = digest.n > 0 and digest.b or nil,
    }
end

-- Buckets worth asking the coordinator about. A non-admin cannot be pulled
-- from, so it skips buckets where the coordinator holds nothing.
function Sync:_DifferingExternalBuckets()
    local state = self.state
    if not (state and state.active and not state.isCoordinator) then return nil end
    local remote = state.externalRowsRemote
    local coordinator = state.coordinator
    if type(remote) ~= "table" or type(coordinator) ~= "string" or coordinator == "" then return nil end
    if remote.profileId ~= state.profileId or not self:_SamePlayer(remote.from, coordinator) then return nil end
    local profile = self:FindLocalProfileById(state.profileId)
    if not profile then return nil end

    local index = self:_ExternalRowIndex(profile)
    local canBePulled = self:IsSenderAuthorized(state.profileId, self:_SelfId())
    local buckets, signature = {}, {}
    for i = 1, BUCKETS do
        local mine = index.buckets[i]
        local theirsA = remote.b and tonumber(remote.b[i * 2 - 1]) or 0
        local theirsB = remote.b and tonumber(remote.b[i * 2]) or 0
        if (mine.a ~= theirsA or mine.b ~= theirsB) and (canBePulled or theirsA ~= 0 or theirsB ~= 0) then
            buckets[#buckets + 1] = i
            signature[#signature + 1] = table.concat({ i, mine.a, mine.b, theirsA, theirsB }, ":")
        end
    end
    if #buckets == 0 then return nil end
    return buckets, table.concat(signature, ",")
end

function Sync:_ExternalRowPullState(target)
    self.state.externalRowPulls = self.state.externalRowPulls or {}
    local key = (self._PlayerIdentityKey and self:_PlayerIdentityKey(target)) or target
    local pull = self.state.externalRowPulls[key]
    if not pull then
        pull = { attempts = 0 }
        self.state.externalRowPulls[key] = pull
    end
    return pull
end

local function RequestOutstanding(self, pull)
    return pull.requestId ~= nil and self.state.requests ~= nil and self.state.requests[pull.requestId] ~= nil
end

-- Ask one peer for the external rows missing from these buckets.
-- signature names the disagreement; repeating it backs off.
function Sync:_StartExternalRowPull(target, buckets, signature, opts)
    if not self:IsBulkTransferAllowed() then return false end
    local pull = self:_ExternalRowPullState(target)
    if RequestOutstanding(self, pull) then return false end

    local now = self:_Now()
    local force = opts and opts.force == true
    if force or pull.signature ~= signature then
        pull.attempts = 0
        pull.nextAt = nil
    end
    if not force then
        if pull.nextAt and now < pull.nextAt then return false end
        if pull.lastAt and (now - pull.lastAt) < MIN_REQUEST_SPACING_SEC then return false end
    end

    pull.signature = signature
    pull.attempts = pull.attempts + 1
    pull.lastAt = now
    pull.nextAt = now + math.min(BACKOFF_MAX_SEC, BACKOFF_BASE_SEC * 2 ^ math.min(pull.attempts - 1, 10))
    pull.requestId = self:NewRequestId()

    local registered = self:RegisterRequest(pull.requestId, REQUEST_KIND, target, {
        sessionId = self.state.sessionId,
        profileId = self.state.profileId,
        buckets = buckets,
        maxRetries = 1,
    })
    if registered and SF.Debug then
        SF.Debug:Verbose("SYNC", "Requesting missing external rows from %s (buckets=%d, attempt=%d)",
            tostring(target), #buckets, pull.attempts)
    end
    return registered
end

-- Function Compare with the coordinator's digest and ask for what is missing.
-- @param reason string|nil
-- @param opts table|nil { force = true } skips the backoff (manual sync, paging)
-- @return boolean True when a request was registered or scheduled
function Sync:ConsiderExternalRowRepair(reason, opts)
    local buckets, signature = self:_DifferingExternalBuckets()
    if not buckets then return false end
    if opts and opts.force then
        return self:_StartExternalRowPull(self.state.coordinator, buckets, signature, opts)
    end
    if self.state.externalRowPullScheduled then return true end

    -- Every raider hears the same heartbeat, so spread the requests out. The
    -- digests are compared again when the timer fires.
    local sessionId = self.state.sessionId
    self.state.externalRowPullScheduled = true
    self:RunWithJitter(self.cfg.memberReplyJitterMsMin or 0, self.cfg.memberReplyJitterMsMax or 500, function()
        if not (self.state.active and self.state.sessionId == sessionId) then return end
        self.state.externalRowPullScheduled = nil
        local current, currentSignature = self:_DifferingExternalBuckets()
        if current then
            self:_StartExternalRowPull(self.state.coordinator, current, currentSignature)
        end
    end)
    return true
end

-- Function Report whether manual sync has external rows to ask for.
-- @return string|nil "needed"|"in_progress"
function Sync:ExternalRowRepairStatus()
    local buckets = self:_DifferingExternalBuckets()
    if not buckets then return nil end
    if RequestOutstanding(self, self:_ExternalRowPullState(self.state.coordinator)) then
        return "in_progress"
    end
    return "needed"
end

function Sync:_SendExternalRowsReq(req, target)
    if not (self.state.active and SF.LootHelperComm) then return false end
    local meta = req and req.meta
    if type(meta) ~= "table" or type(meta.buckets) ~= "table" then return false end
    local profile = self:FindLocalProfileById(meta.profileId)
    if not profile then return false end

    -- Read the ids at send time so a retry does not ask for rows that arrived.
    local index = self:_ExternalRowIndex(profile)
    local have = {}
    for _, bucket in ipairs(meta.buckets) do
        for _, log in ipairs(index.buckets[bucket].rows) do
            local hash = RowHash(log)
            have[#have + 1] = hash[1]
            have[#have + 1] = hash[2]
        end
    end

    return SF.LootHelperComm:Send("BULK", self.MSG.EXT_ROWS_REQ, {
        sessionId = meta.sessionId,
        profileId = meta.profileId,
        requestId = req.id,
        buckets = meta.buckets,
        have = have,
        supportsEnc = SF.SyncProtocol and SF.SyncProtocol.GetSupportedEncodings
            and SF.SyncProtocol.GetSupportedEncodings() or nil,
    }, "WHISPER", target, "BULK")
end

local function ValidBuckets(buckets)
    if type(buckets) ~= "table" or #buckets == 0 or #buckets > BUCKETS then return nil end
    local out, seen = {}, {}
    for i = 1, #buckets do
        local bucket = buckets[i]
        if type(bucket) ~= "number" or bucket ~= math.floor(bucket)
            or bucket < 1 or bucket > BUCKETS or seen[bucket]
        then
            return nil
        end
        seen[bucket] = true
        out[#out + 1] = bucket
    end
    return out
end

-- Function Serve external rows the requester does not hold.
-- The coordinator and helpers serve group members. Another admin serves only
-- the coordinator.
-- @param sender string
-- @param payload table {sessionId, profileId, requestId, buckets, have}
-- @return nil
function Sync:HandleExternalRowsRequest(sender, payload)
    if type(payload) ~= "table" or not self:ValidateSessionPayload(payload) then return end
    local profileId = self.state.profileId
    if payload.profileId ~= profileId then return end
    if type(payload.requestId) ~= "string" or payload.requestId == "" then return end
    local buckets = ValidBuckets(payload.buckets)
    local have = payload.have
    if not buckets or type(have) ~= "table" or #have > MAX_HAVE_VALUES then return end
    if not self:IsBulkTransferAllowed() then return end

    if not self:IsSenderAuthorized(profileId, self:_SelfId()) then return end
    local fromCoordinator = self:_SamePlayer(sender, self.state.coordinator)
    if not (self.state.isCoordinator or self:IsSelfHelper() or fromCoordinator) then return end
    if not self:IsRequesterInGroup(sender) then return end

    local profile = self:FindLocalProfileById(profileId)
    if not profile then return end

    local now = self:_Now()
    self.state.externalRowServes = self.state.externalRowServes or {}
    local servedAt = self.state.externalRowServes[sender]
    if servedAt and (now - servedAt) < SERVE_MIN_INTERVAL_SEC then return end
    self.state.externalRowServes[sender] = now

    local theirs = {}
    for i = 1, #have - 1, 2 do
        if type(have[i]) == "number" and type(have[i + 1]) == "number" then
            theirs[HashKey(have[i], have[i + 1])] = true
        end
    end

    local index = self:_ExternalRowIndex(profile)
    local rows, more, mine = {}, false, {}
    for _, bucket in ipairs(buckets) do
        for _, log in ipairs(index.buckets[bucket].rows) do
            local hash = RowHash(log)
            local key = HashKey(hash[1], hash[2])
            mine[key] = true
            if not theirs[key] then
                if #rows < MAX_ROWS_PER_RESPONSE then
                    rows[#rows + 1] = log:ToTable()
                else
                    more = true
                end
            end
        end
    end

    local response = {
        sessionId = self.state.sessionId,
        profileId = profileId,
        requestId = payload.requestId,
        rows = rows,
        more = more or nil,
    }
    local opts = nil
    if SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding then
        opts = { enc = SF.SyncProtocol.PickBestBulkEncoding(payload.supportsEnc) }
    end
    SF.LootHelperComm:Send("BULK", self.MSG.EXT_ROWS, response, "WHISPER", sender, "BULK", opts)

    -- An admin holding rows this coordinator lacks is the only way it learns
    -- about an award it never observed.
    if self.state.isCoordinator and self:IsSenderAuthorized(profileId, sender) then
        local unknown = {}
        for key in pairs(theirs) do
            if not mine[key] then unknown[#unknown + 1] = key end
        end
        if #unknown > 0 then
            table.sort(unknown)
            self:_StartExternalRowPull(sender, buckets, table.concat(unknown, ","))
        end
    end
end

-- Function Insert the external rows answering our own request.
-- @param sender string
-- @param payload table {sessionId, profileId, requestId, rows, more}
-- @return nil
function Sync:HandleExternalRows(sender, payload)
    if type(payload) ~= "table" or not self:ValidateSessionPayload(payload) then return end
    local profileId = self.state.profileId
    if payload.profileId ~= profileId or type(payload.requestId) ~= "string" then return end
    local req = self.state.requests and self.state.requests[payload.requestId]
    if not req or req.kind ~= REQUEST_KIND or type(req.meta) ~= "table" or req.meta.profileId ~= profileId then
        return
    end
    if type(payload.rows) ~= "table" or #payload.rows > MAX_ROWS_PER_RESPONSE then return end
    if not (type(req.lastTarget) == "string" and self:_SamePlayer(sender, req.lastTarget)) then return end
    if not self:IsRequesterInGroup(sender) then return end
    if not self:IsSenderAuthorized(profileId, sender) then return end

    local rows = {}
    for i = 1, #payload.rows do
        local row = payload.rows[i]
        if type(row) == "table" and SF.LootLog.IsExternalLogTable(row)
            and SF.LootLog.IsExternalHistoryEvent(row._eventType) and row._id == row._externalId
        then
            rows[#rows + 1] = row
        end
    end

    local inserted = false
    if #rows > 0 then
        inserted = self:MergeLogs(profileId, rows, { allowReplaceExisting = false })
    end
    if inserted then
        self:RebuildProfile(profileId, "external_rows")
    end
    self:CompleteRequest(payload.requestId)

    if inserted then
        local pull = self:_ExternalRowPullState(sender)
        pull.attempts = 0
        pull.nextAt = nil
        -- Paging continues only while each response makes progress.
        if payload.more == true then
            local sessionId = self.state.sessionId
            local buckets = req.meta.buckets
            self:RunAfter(PAGE_DELAY_SEC, function()
                if not (self.state.active and self.state.sessionId == sessionId) then return end
                if self.state.isCoordinator then
                    self:_StartExternalRowPull(sender, buckets, "page", { force = true })
                else
                    self:ConsiderExternalRowRepair("page", { force = true })
                end
            end)
        end
    end
    if self._DrainAutomaticBisBackfill then
        self:_DrainAutomaticBisBackfill()
    end
end
