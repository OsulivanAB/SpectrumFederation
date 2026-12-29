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
--               the rows it lacks. An admin's requests also carry its own
--               complete digest, so the coordinator knows at the first one
--               every bucket that may hold a row it lacks.
--   Exchange    Rows are ordered by (bucket, hash). One request lists the ids
--               held in one range of that order, at most CHUNK_ROWS of them;
--               the response returns the rows missing from the range, at most
--               MAX_ROWS_PER_RESPONSE and MAX_PAGE_BYTES, and says where the
--               next request starts. Both messages stay small enough for the
--               addon channel, and no held id is left out.
--   Completion  On an admin's digest the coordinator takes one pull job over
--               all of those buckets. Its end means every row that admin held
--               in them when it took the digest has been offered, however
--               far the admin's own catch-up has got. While any job is
--               pending, automatic BiS backfill is held.
--   Lifecycle   A job ends by completing, by a request failing after its
--               retry, or with the session, and then backfill drains. A bucket
--               digest that was pulled to completion is not pulled again. A
--               failed job backs off to BACKOFF_MAX_SEC. Safe mode pauses a
--               job without releasing it, and drops incoming requests. Nothing
--               is held for rows not yet advertised, and a reload or session
--               change forgets every job.
--   Versions    The digest is an optional field and requests only go to a peer
--               that advertised it, so older clients see no new messages.

local BUCKETS = 16
-- Held ids listed in one request; a hash is two numbers.
local CHUNK_ROWS = 100
local MAX_HAVE_VALUES = CHUNK_ROWS * 2
local MAX_ROWS_PER_RESPONSE = 25
local MAX_PAGE_BYTES = 4096
local MAX_PAGES_PER_PASS = 2000
-- One request and response take a few seconds at the throttled 800 B/s. The
-- wait for a response starts once the request has left this client; until then
-- it can sit in the send queue for up to SEND_STALE_SEC.
local EXCHANGE_TIMEOUT_SEC = 30
local SEND_STALE_SEC = 180
local MAX_CONCURRENT_SENDS = 3
local SERVE_MIN_INTERVAL_SEC = 3
local PAGE_DELAY_SEC = 4
local PAGE_STALL_SEC = 60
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

-- Both realm spellings of one history id hash alike.
local function RowHash(log)
    local hash = rowHashes[log]
    if hash then return hash end
    local id = (log.GetID and log:GetID()) or log._id
    if SF.LootLog and SF.LootLog.CompactHistoryId then
        id = SF.LootLog.CompactHistoryId(id)
    end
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

local function BucketOf(a)
    return (a % BUCKETS) + 1
end

local function HashLess(a1, b1, a2, b2)
    if a1 ~= a2 then return a1 < a2 end
    return b1 < b2
end

-- A position in the exchange order is {bucket, a, b}.
local function KeyLess(x, y)
    if x[1] ~= y[1] then return x[1] < y[1] end
    return HashLess(x[2], x[3], y[2], y[3])
end

-- First row of a sorted bucket at or after this hash.
local function LowerBound(rows, a, b)
    local low, high = 1, #rows + 1
    while low < high do
        local mid = math.floor((low + high) / 2)
        local hash = RowHash(rows[mid])
        if HashLess(hash[1], hash[2], a, b) then
            low = mid + 1
        else
            high = mid
        end
    end
    return low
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

    local index = { logs = logs, size = #logs, revision = revision, count = 0, buckets = {}, keys = {} }
    for i = 1, BUCKETS do
        index.buckets[i] = { a = 0, b = 0, rows = {} }
    end
    for i = 1, #logs do
        local log = logs[i]
        if IsExternalRow(log) then
            local hash = RowHash(log)
            local key = HashKey(hash[1], hash[2])
            if not index.keys[key] then
                index.keys[key] = true
                local bucket = index.buckets[BucketOf(hash[1])]
                bucket.a = (bucket.a + hash[1]) % MOD_A
                bucket.b = (bucket.b + hash[2]) % MOD_B
                bucket.rows[#bucket.rows + 1] = log
                index.count = index.count + 1
            end
        end
    end
    profileIndexes[profile] = index
    return index
end

-- A bucket's rows in exchange order. Sorted on first use: digests do not need it.
local function SortedRows(bucket)
    if not bucket.sorted then
        table.sort(bucket.rows, function(x, y)
            local a, b = rowHashes[x], rowHashes[y]
            return HashLess(a[1], a[2], b[1], b[2])
        end)
        bucket.sorted = true
    end
    return bucket.rows
end

-- Visit the rows of these buckets (ascending) in [from, to). visit returns
-- true to stop.
local function WalkRange(index, buckets, from, to, visit)
    for _, bucket in ipairs(buckets) do
        if (not from or bucket >= from[1]) and (not to or bucket <= to[1]) then
            local rows = SortedRows(index.buckets[bucket])
            local first = 1
            if from and bucket == from[1] then
                first = LowerBound(rows, from[2], from[3])
            end
            for i = first, #rows do
                local hash = RowHash(rows[i])
                if to and bucket == to[1] and not HashLess(hash[1], hash[2], to[2], to[3]) then
                    break
                end
                if visit(rows[i], bucket, hash) then return end
            end
        end
    end
end

local function ValidDigest(digest)
    if type(digest) ~= "table" or digest.v ~= 1 or type(digest.n) ~= "number" then return false end
    if digest.n <= 0 then return true end
    if type(digest.b) ~= "table" or #digest.b ~= BUCKETS * 2 then return false end
    for i = 1, BUCKETS * 2 do
        if type(digest.b[i]) ~= "number" then return false end
    end
    return true
end

function Sync:_ExternalRowDigest(profile)
    local index = self:_ExternalRowIndex(profile)
    local digest = { v = 1, n = index.count }
    if index.count > 0 then
        digest.b = {}
        for i = 1, BUCKETS do
            digest.b[#digest.b + 1] = index.buckets[i].a
            digest.b[#digest.b + 1] = index.buckets[i].b
        end
    end
    return digest
end

-- Function Add this client's external row digest to a session announcement.
-- @param payload table
-- @param profileId string
-- @return nil
function Sync:_AttachExternalRowDigest(payload, profileId)
    if type(payload) ~= "table" then return end
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return end
    payload.externalRows = self:_ExternalRowDigest(profile)
end

-- Function Keep the digest from an already validated coordinator announcement.
-- An announcement without one (an older coordinator) clears it.
-- @param sender string
-- @param payload table
-- @return nil
function Sync:_RememberExternalRowDigest(sender, payload)
    local digest = type(payload) == "table" and payload.externalRows or nil
    if not ValidDigest(digest) then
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

-- A job is pending while its request is outstanding or its next page is due.
local function PendingJob(self, pull)
    local job = pull.job
    if not job then return nil end
    if job.sessionId == self.state.sessionId then
        if job.requestId and self.state.requests and self.state.requests[job.requestId] then
            return job
        end
        if job.pageDueAt and self:_Now() < job.pageDueAt + PAGE_STALL_SEC then
            return job
        end
    end
    pull.job = nil
    return nil
end

-- Function True while any pull can still deliver rows.
-- @return boolean
function Sync:_ExternalRowPullPending()
    for _, pull in pairs(self.state.externalRowPulls or {}) do
        if PendingJob(self, pull) then return true end
    end
    return false
end

-- The job reached completion or a terminal failure: release the backfill hold.
function Sync:_EndExternalRowJob(pull, job, reason)
    if pull.job ~= job then return end
    pull.job = nil
    if reason == "complete" and job.theirs then
        pull.checked = pull.checked or {}
        for bucket, key in pairs(job.theirs) do
            pull.checked[bucket] = key
        end
    end
    if job.inserted > 0 then
        pull.attempts = 0
        pull.nextAt = nil
    end
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "External row pull from %s ended (%s, pages=%d, rows=%d)",
            tostring(job.target), tostring(reason), job.pages, job.inserted)
    end
    if self._DrainAutomaticBisBackfill then
        self:_DrainAutomaticBisBackfill()
    end
end

-- Called when a request is dropped after its retries, or by a session change.
function Sync:_OnExternalRowRequestFailed(req)
    local job = type(req.meta) == "table" and req.meta.job or nil
    if not job or job.requestId ~= req.id then return end
    for _, pull in pairs(self.state.externalRowPulls or {}) do
        if pull.job == job then
            self:_EndExternalRowJob(pull, job, "request_failed")
            return
        end
    end
end

-- Register the request for the job's next range. Safe mode registers it paused.
function Sync:_RequestExternalRowPage(pull, job)
    local requestId = self:NewRequestId()
    job.requestId = requestId
    job.pageDueAt = nil
    local registered = self:RegisterRequest(requestId, REQUEST_KIND, job.target, {
        sessionId = job.sessionId,
        profileId = job.profileId,
        job = job,
        maxRetries = 1,
        timeoutSec = EXCHANGE_TIMEOUT_SEC,
    })
    if not registered then
        self:_EndExternalRowJob(pull, job, "not_registered")
    end
    return registered
end

function Sync:_ScheduleExternalRowPage(pull, job)
    job.requestId = nil
    job.pageDueAt = self:_Now() + PAGE_DELAY_SEC
    self:RunAfter(PAGE_DELAY_SEC, function()
        if pull.job ~= job or not job.pageDueAt then return end
        if not (self.state.active and self.state.sessionId == job.sessionId
            and self.state.profileId == job.profileId)
        then
            self:_EndExternalRowJob(pull, job, "session_changed")
            return
        end
        self:_RequestExternalRowPage(pull, job)
    end)
end

-- Ask one peer for the external rows missing from these buckets.
-- signature names the disagreement; repeating it backs off. opts.theirs marks
-- a job owed for an admin's digest, which does not wait for the minimum
-- spacing.
function Sync:_StartExternalRowPull(target, buckets, signature, opts)
    local theirs = opts and opts.theirs
    if not self:IsBulkTransferAllowed() then return false end
    local pull = self:_ExternalRowPullState(target)
    if PendingJob(self, pull) then return false end

    local now = self:_Now()
    local force = opts and opts.force == true
    if force or pull.signature ~= signature then
        pull.attempts = 0
        pull.nextAt = nil
    end
    if not force then
        if pull.nextAt and now < pull.nextAt then return false end
        if not theirs and pull.lastAt and (now - pull.lastAt) < MIN_REQUEST_SPACING_SEC then
            return false
        end
    end

    pull.signature = signature
    pull.attempts = pull.attempts + 1
    pull.lastAt = now
    pull.nextAt = now + math.min(BACKOFF_MAX_SEC, BACKOFF_BASE_SEC * 2 ^ math.min(pull.attempts - 1, 10))
    local digest
    local profileId = self.state.profileId
    if not self.state.isCoordinator and self:IsSenderAuthorized(profileId, self:_SelfId()) then
        -- Taken once, so every page of this pull advertises the same rows.
        local profile = self:FindLocalProfileById(profileId)
        digest = profile and self:_ExternalRowDigest(profile) or nil
    end
    pull.job = {
        digest = digest,
        theirs = theirs,
        sessionId = self.state.sessionId,
        profileId = self.state.profileId,
        target = target,
        buckets = buckets,
        pages = 0,
        inserted = 0,
    }
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Requesting missing external rows from %s (buckets=%d, attempt=%d)",
            tostring(target), #buckets, pull.attempts)
    end
    return self:_RequestExternalRowPage(pull, pull.job)
end

-- Function Compare with the coordinator's digest and ask for what is missing.
-- @param reason string|nil
-- @param opts table|nil { force = true } skips the backoff (manual sync)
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
    if PendingJob(self, self:_ExternalRowPullState(self.state.coordinator)) then
        return "in_progress"
    end
    return "needed"
end

-- Comm queues BULK messages, and safe mode can start before one leaves. Comm
-- asks this at dequeue (gossipValid is its per-message check) and reports a
-- refused message to the callback as not sent. A paused request is sent again
-- when safe mode ends.
function Sync:_ExternalRowSendCheck()
    return function() return self:IsBulkTransferAllowed() end
end

function Sync:_SendExternalRowsReq(req, target)
    if not (self.state.active and SF.LootHelperComm) then return false end
    local meta = req and req.meta
    local job = type(meta) == "table" and meta.job or nil
    if not job or job.requestId ~= req.id then return false end
    local profile = self:FindLocalProfileById(meta.profileId)
    if not profile then return false end

    -- Read the ids at send time so a retry does not ask for rows that arrived.
    local have, count, to = {}, 0, nil
    WalkRange(self:_ExternalRowIndex(profile), job.buckets, job.cursor, nil, function(_, bucket, hash)
        if count >= CHUNK_ROWS then
            to = { bucket, hash[1], hash[2] }
            return true
        end
        count = count + 1
        have[#have + 1] = hash[1]
        have[#have + 1] = hash[2]
    end)

    -- A busy channel can hold the request longer than any response takes, so
    -- the response deadline starts when the request has left.
    local attempt = req.attempt
    req.timeoutSec = SEND_STALE_SEC
    local queued = SF.LootHelperComm:Send("BULK", self.MSG.EXT_ROWS_REQ, {
        sessionId = meta.sessionId,
        profileId = meta.profileId,
        requestId = req.id,
        buckets = job.buckets,
        from = job.cursor,
        to = to,
        have = have,
        externalRows = job.digest,
        supportsEnc = SF.SyncProtocol and SF.SyncProtocol.GetSupportedEncodings
            and SF.SyncProtocol.GetSupportedEncodings() or nil,
    }, "WHISPER", target, "BULK", {
        gossipValid = self:_ExternalRowSendCheck(),
        callback = function(_, sent, total, didSend)
            if (didSend == false or (sent and total and sent >= total))
                and self.state.requests and self.state.requests[req.id] == req
                and req.attempt == attempt
            then
                req.timeoutSec = EXCHANGE_TIMEOUT_SEC
                -- A callback during Send runs before the timer is first armed.
                if req.timer and not req.paused then
                    self:_ArmRequestTimer(req)
                end
            end
        end,
    })
    if queued == false then
        req.timeoutSec = EXCHANGE_TIMEOUT_SEC
    end
    return queued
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
    table.sort(out)
    return out
end

local function ValidKey(key)
    return type(key) == "table" and type(key[1]) == "number" and type(key[2]) == "number"
        and type(key[3]) == "number"
end

-- One response at a time per requester, and few at once to non-admins, so the
-- shared addon channel is not filled with copies or with a whole raid.
function Sync:_BeginExternalRowSend(sender, requestId, fromAdmin)
    local now = self:_Now()
    self.state.externalRowSends = self.state.externalRowSends or {}
    local sends = self.state.externalRowSends
    local others = 0
    for name, entry in pairs(sends) do
        if now - entry.at >= SEND_STALE_SEC then
            sends[name] = nil
        elseif name ~= sender and not entry.fromAdmin then
            others = others + 1
        end
    end
    if sends[sender] and sends[sender].requestId == requestId then return nil end
    if not fromAdmin and others >= MAX_CONCURRENT_SENDS then return nil end
    local entry = { requestId = requestId, at = now, fromAdmin = fromAdmin }
    sends[sender] = entry
    return entry
end

-- Drop trailing rows until the encoded response fits one page.
local function FitPage(response, keys, enc)
    local rows = response.rows
    local encode = SF.SyncProtocol and SF.SyncProtocol.EncodePayloadTable
    while encode and #rows > 1 do
        local text = encode(response, enc)
        if not text or #text <= MAX_PAGE_BYTES then return end
        local keep = math.max(1, math.min(#rows - 1, math.floor(#rows * MAX_PAGE_BYTES / #text)))
        response.next = keys[keep + 1]
        for i = #rows, keep + 1, -1 do
            rows[i] = nil
        end
    end
end

-- Function Serve external rows the requester does not hold.
-- The coordinator and helpers serve group members. Another admin serves only
-- the coordinator.
-- @param sender string
-- @param payload table {sessionId, profileId, requestId, buckets, from, to, have}
-- @return nil
function Sync:HandleExternalRowsRequest(sender, payload)
    if type(payload) ~= "table" or not self:ValidateSessionPayload(payload) then return end
    local profileId = self.state.profileId
    if payload.profileId ~= profileId then return end
    if type(payload.requestId) ~= "string" or payload.requestId == "" then return end
    local buckets = ValidBuckets(payload.buckets)
    local have, from, to = payload.have, payload.from, payload.to
    if not buckets or type(have) ~= "table" or #have > MAX_HAVE_VALUES then return end
    if (from ~= nil and not ValidKey(from)) or (to ~= nil and not ValidKey(to)) then return end
    if not self:IsBulkTransferAllowed() then return end

    if not self:IsSenderAuthorized(profileId, self:_SelfId()) then return end
    local fromCoordinator = self:_SamePlayer(sender, self.state.coordinator)
    if not (self.state.isCoordinator or self:IsSelfHelper() or fromCoordinator) then return end
    if not self:IsRequesterInGroup(sender) then return end

    local profile = self:FindLocalProfileById(profileId)
    if not profile then return end

    local fromAdmin = self:IsSenderAuthorized(profileId, sender)
    -- Before anything that can decline to serve: what this admin holds is
    -- known either way.
    if self.state.isCoordinator and fromAdmin then
        self:_AcceptExternalRowDigest(sender, payload.externalRows, profile)
    end

    local now = self:_Now()
    self.state.externalRowServes = self.state.externalRowServes or {}
    local servedAt = self.state.externalRowServes[sender]
    if servedAt and (now - servedAt) < SERVE_MIN_INTERVAL_SEC then return end
    local send = self:_BeginExternalRowSend(sender, payload.requestId, fromAdmin)
    if not send then return end
    self.state.externalRowServes[sender] = now

    local theirs = {}
    for i = 1, #have - 1, 2 do
        if type(have[i]) == "number" and type(have[i + 1]) == "number" then
            theirs[HashKey(have[i], have[i + 1])] = true
        end
    end

    local index = self:_ExternalRowIndex(profile)
    local rows, keys, nextKey = {}, {}, nil
    WalkRange(index, buckets, from, to, function(log, bucket, hash)
        if theirs[HashKey(hash[1], hash[2])] then return end
        if #rows >= MAX_ROWS_PER_RESPONSE then
            nextKey = { bucket, hash[1], hash[2] }
            return true
        end
        rows[#rows + 1] = log:ToTable()
        keys[#keys + 1] = { bucket, hash[1], hash[2] }
    end)

    local response = {
        sessionId = self.state.sessionId,
        profileId = profileId,
        requestId = payload.requestId,
        rows = rows,
        next = nextKey or to,
    }
    local enc = SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding
        and SF.SyncProtocol.PickBestBulkEncoding(payload.supportsEnc) or nil
    FitPage(response, keys, enc)
    local queued = SF.LootHelperComm:Send("BULK", self.MSG.EXT_ROWS, response, "WHISPER", sender, "BULK", {
        enc = enc,
        gossipValid = self:_ExternalRowSendCheck(),
        callback = function(_, sent, total, didSend)
            if didSend == false or (sent and total and sent >= total) then
                local sends = self.state.externalRowSends
                if sends and sends[sender] == send then sends[sender] = nil end
            end
        end,
    })
    if queued == false and self.state.externalRowSends[sender] == send then
        self.state.externalRowSends[sender] = nil
    end
end

-- An admin's digest is the only way the coordinator learns about awards it
-- never observed. Every bucket that may hold such a row is pulled.
function Sync:_AcceptExternalRowDigest(sender, digest, profile)
    if not ValidDigest(digest) or digest.n <= 0 then return end
    local index = self:_ExternalRowIndex(profile)
    local pull = self:_ExternalRowPullState(sender)
    local job = PendingJob(self, pull)
    local buckets, theirs, signature = {}, {}, {}
    for i = 1, BUCKETS do
        local a, b = digest.b[i * 2 - 1], digest.b[i * 2]
        local mine = index.buckets[i]
        if (a ~= 0 or b ~= 0) and (a ~= mine.a or b ~= mine.b) then
            local key = HashKey(a, b)
            local owed = job and job.theirs and job.theirs[i] == key
            if not owed and not (pull.checked and pull.checked[i] == key) then
                buckets[#buckets + 1] = i
                theirs[i] = key
                signature[#signature + 1] = i .. ":" .. key
            end
        end
    end
    if #buckets == 0 then return end
    if job then
        -- Another pass after this one, for what the admin has gained since.
        job.again = job.again or {}
        job.theirs = job.theirs or {}
        for _, bucket in ipairs(buckets) do
            job.again[bucket] = true
            job.theirs[bucket] = theirs[bucket]
        end
        return
    end
    self:_StartExternalRowPull(sender, buckets, table.concat(signature, ","), { theirs = theirs })
end

-- Function Insert the external rows answering our own request.
-- @param sender string
-- @param payload table {sessionId, profileId, requestId, rows, next}
-- @return nil
function Sync:HandleExternalRows(sender, payload)
    if type(payload) ~= "table" or not self:ValidateSessionPayload(payload) then return end
    local profileId = self.state.profileId
    if payload.profileId ~= profileId or type(payload.requestId) ~= "string" then return end
    local req = self.state.requests and self.state.requests[payload.requestId]
    if not req or req.kind ~= REQUEST_KIND or type(req.meta) ~= "table" or req.meta.profileId ~= profileId then
        return
    end
    local job = req.meta.job
    if not job or job.requestId ~= req.id then return end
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

    -- The hold stays through this merge: the job is still pending.
    local inserted, details = false, nil
    if #rows > 0 then
        inserted, details = self:MergeLogs(profileId, rows, { allowReplaceExisting = false })
    end
    if inserted then
        job.inserted = job.inserted + (details and details.inserted or 1)
        self:RebuildProfile(profileId, "external_rows")
    end
    job.pages = job.pages + 1
    self:CompleteRequest(payload.requestId)

    local pull = self:_ExternalRowPullState(job.target)
    if pull.job ~= job then return end
    -- Each page must move forward, so a pass ends.
    local nextKey = payload.next
    if nextKey ~= nil then
        if not ValidKey(nextKey) or (job.cursor and not KeyLess(job.cursor, nextKey))
            or job.pages >= MAX_PAGES_PER_PASS
        then
            self:_EndExternalRowJob(pull, job, "no_progress")
            return
        end
        job.cursor = nextKey
    elseif job.again then
        local buckets = {}
        for bucket = 1, BUCKETS do
            if job.again[bucket] then buckets[#buckets + 1] = bucket end
        end
        job.again, job.cursor, job.buckets = nil, nil, buckets
    else
        self:_EndExternalRowJob(pull, job, "complete")
        return
    end
    self:_ScheduleExternalRowPage(pull, job)
end
