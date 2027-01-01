local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- ============================================================================
-- Scheduling helpers (jitter)
-- ============================================================================

-- Function Run a callback after a random jitter delay.
-- @param minMs number Minimum jitter in milliseconds
-- @param maxMs number Maximum jitter in milliseconds
-- @param fn function Callback to run after delay
-- @return any handle Optional timer handle
function Sync:RunWithJitter(minMs, maxMs, fn)
    if type(fn) ~= "function" then return nil end
    minMs = tonumber(minMs) or 0
    maxMs = tonumber(maxMs) or minMs
    if maxMs < minMs then minMs, maxMs = maxMs, minMs end   -- swap if out of order

    local ms = (maxMs > minMs) and math.random(minMs, maxMs) or minMs
    return self:RunAfter(ms / 1000, fn)
end

-- Function Run a callback after a fixed delay (seconds).
-- @param delaySec number Delay in seconds
-- @param fn function Callback to run after delay
-- @return any handle Optional timer handle
function Sync:RunAfter(delaySec, fn)
    if type(fn) ~= "function" then return nil end
    delaySec = tonumber(delaySec) or 0

    if delaySec <= 0 then
        fn()
        return nil
    end

    if C_Timer and C_Timer.NewTimer then
        return C_Timer.NewTimer(delaySec, fn)
    end

    -- Guard: ensure C_Timer.After exists before calling
    if C_Timer and C_Timer.After then
        C_Timer.After(delaySec, fn)
        return nil
    end

    -- Last resort: no timer API available, run synchronously
    fn()
    return nil
end

function Sync:_EnsureRepairQueueState()
    self.state = self.state or {}
    self.state.repairQueue = self.state.repairQueue or {}
    self.state.repairQueue.order = self.state.repairQueue.order or {}
    self.state.repairQueue.items = self.state.repairQueue.items or {}
    self.state.convergence = self.state.convergence or {}
    return self.state.repairQueue, self.state.convergence
end

function Sync:_MakeRepairQueueKey(profileId, author, fromCounter, toCounter, mode, exactAuthor)
    return table.concat({
        tostring(profileId or ""),
        tostring(author or ""),
        tostring(tonumber(fromCounter) or 0),
        tostring(tonumber(toCounter) or 0),
        tostring(mode or "missing"),
        (exactAuthor == true or mode == "integrity") and "exact" or "logical",
    }, "|")
end

-- Copy advertised window evidence onto a queued range or request.
function Sync:_CopyExpectedWindowEvidence(src, dest)
    if type(src) ~= "table" or type(dest) ~= "table" then
        return dest
    end
    local expectedCount = tonumber(src.expectedCount)
    if expectedCount ~= nil then
        dest.expectedCount = expectedCount
    end
    local expectedChecksum = tonumber(src.expectedChecksum)
    if expectedChecksum ~= nil then
        dest.expectedChecksum = expectedChecksum
    end
    local expectedMaxCounter = tonumber(src.expectedMaxCounter)
    if expectedMaxCounter ~= nil then
        dest.expectedMaxCounter = expectedMaxCounter
    end
    local expectedFromCounter = tonumber(src.expectedFromCounter)
    if expectedFromCounter ~= nil then
        dest.expectedFromCounter = expectedFromCounter
    end
    local expectedToCounter = tonumber(src.expectedToCounter)
    if expectedToCounter ~= nil then
        dest.expectedToCounter = expectedToCounter
    end
    if type(src.expectedWindows) == "table" then
        local copy = {}
        for i, window in ipairs(src.expectedWindows) do
            if type(window) == "table" then
                copy[#copy + 1] = {
                    fromCounter = tonumber(window.fromCounter),
                    toCounter = tonumber(window.toCounter),
                    count = tonumber(window.count),
                    maxCounter = tonumber(window.maxCounter),
                    checksum = tonumber(window.checksum),
                }
            end
        end
        if #copy > 0 then
            dest.expectedWindows = copy
        end
    end
    return dest
end

function Sync:_ComputeQueuedRepairBackoffSec(attempt)
    local base = tonumber(self.cfg and self.cfg.convergenceRetryBaseSec) or 12
    local cap = tonumber(self.cfg and self.cfg.convergenceRetryMaxSec) or 90
    attempt = math.max(0, tonumber(attempt) or 0)
    local delay = base * (2 ^ math.max(0, attempt - 1))
    if delay > cap then
        delay = cap
    end
    return delay
end

function Sync:_ScheduleQueuedRepairRetry(entry, reason)
    if type(entry) ~= "table" then return false end
    entry.queueAttempts = math.max(0, tonumber(entry.queueAttempts) or 0) + 1
    entry.lastQueueFailure = reason
    -- Twice there was nobody to ask.
    if reason == "no_targets" and entry.queueAttempts >= 2 and self._NoteUnsuppliedRepair then
        self:_NoteUnsuppliedRepair(entry.author, entry.fromCounter, entry.toCounter, entry.mode == "integrity")
    end
    entry.nextAttemptAt = self:_Now() + self:_ComputeQueuedRepairBackoffSec(entry.queueAttempts)
    entry.lastQueuedAt = self:_Now()
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Queued repair delayed (profileId=%s author=%s range=%d-%d mode=%s attempt=%d reason=%s nextAt=%.2f)",
            tostring(entry.profileId), tostring(entry.author), tonumber(entry.fromCounter) or 0,
            tonumber(entry.toCounter) or 0, tostring(entry.mode or "missing"),
            tonumber(entry.queueAttempts) or 0, tostring(reason or "unknown"), tonumber(entry.nextAttemptAt) or 0)
    end
    return true
end

function Sync:_RemoveQueuedRepair(key, quiet)
    local queue = self.state and self.state.repairQueue
    if type(queue) ~= "table" or type(key) ~= "string" or key == "" then return false end
    if not queue.items or not queue.items[key] then return false end

    queue.items[key] = nil
    if type(queue.order) == "table" then
        for i, existingKey in ipairs(queue.order) do
            if existingKey == key then
                table.remove(queue.order, i)
                break
            end
        end
    end
    if not quiet and type(self.ConsiderIdentityAdminSideEffects) == "function" then
        local profileId = self.state and self.state.profileId
        if type(profileId) == "string" and profileId ~= "" then
            self:ConsiderIdentityAdminSideEffects(profileId)
        end
    end
    return true
end

-- Function Drop queued repairs whose rows have since arrived another way, by the
-- rule that completes a request. Each is looked at again only after history
-- changes. The history is read on the job lane, and a reading that history or
-- the entry's evidence moved under is dropped.
function Sync:_RetireSatisfiedRepairs()
    if self._retiringRepairs then return end
    local queue = self.state.repairQueue
    local profileId, sessionId = self.state.profileId, self.state.sessionId
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return end
    -- Added and replaced rows move the revision. Ignored BiS rows count too.
    local function historyMark()
        local mark = tonumber(profile._lootLogRevision) or 0
        for _ in pairs(self:_SuppressedBisRows(profileId) or {}) do
            mark = mark + 1
        end
        return mark
    end
    local read = historyMark()
    local due, exactAuthors = {}, {}
    for _, key in ipairs(queue.order) do
        local entry = queue.items[key]
        if entry and entry.profileId == profileId and entry.checkedMark ~= read then
            entry.checkedMark = read
            due[#due + 1] = entry
            if entry.mode == "integrity" or entry.exactAuthor then
                exactAuthors[entry.author] = true
            end
        end
    end
    if #due == 0 then return end

    local Jobs = SF.LootJobs
    local function run()
        local memo, done = {}, {}
        local index = next(exactAuthors)
            and self:_BuildExactAuthorIndexInSteps(profileId, exactAuthors, Jobs.Step)
        for _, entry in ipairs(due) do
            Jobs.Step()
            local satisfied
            if entry.mode == "integrity" or entry.exactAuthor then
                local proof = { index = index }
                self:_CopyExpectedWindowEvidence(entry, proof)
                satisfied = self:_ExactAuthorRangeSatisfied(profileId, entry.author,
                    entry.fromCounter, entry.toCounter, proof)
            else
                local present = self:_PresentCounters(profileId, entry.author, false, memo, Jobs.Step)
                local counter = entry.fromCounter
                while counter <= entry.toCounter and present[counter] do
                    counter = counter + 1
                end
                satisfied = counter > entry.toCounter
            end
            if satisfied then done[#done + 1] = entry end
        end
        return done
    end
    local function finish(done)
        self._retiringRepairs = nil
        if self.state.sessionId ~= sessionId or self.state.repairQueue ~= queue then return end
        if self:FindLocalProfileById(profileId) ~= profile or historyMark() ~= read then return end
        local removed = 0
        for _, entry in ipairs(done) do
            -- The mark is cleared when the entry gains evidence.
            if queue.items[entry.key] == entry and entry.checkedMark == read then
                self:_RemoveQueuedRepair(entry.key, true)
                removed = removed + 1
            end
        end
        if removed == 0 then return end
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "%d queued repairs are already satisfied", removed)
        end
        if type(self.ConsiderIdentityAdminSideEffects) == "function" then
            self:ConsiderIdentityAdminSideEffects(profileId)
        end
        self:_DrainAutomaticBisBackfill()
    end
    if not Jobs.CanSlice() then
        return finish(run())
    end
    self._retiringRepairs = true
    Jobs.Post("retirerepairs:" .. profileId, run, finish, function()
        self._retiringRepairs = nil
    end, { background = true })
end

function Sync:QueueRepairRanges(profileId, ranges, opts)
    if not self.state or not self.state.active then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end
    if self.state.profileId and self.state.profileId ~= profileId then return false end
    if type(ranges) ~= "table" or #ranges == 0 then return false end

    opts = type(opts) == "table" and opts or {}
    if self._BindSessionWindowEvidence then
        self:_BindSessionWindowEvidence(ranges)
    end

    local queue = self:_EnsureRepairQueueState()
    local added = 0
    local dropped = 0
    local retained = 0
    local now = self:_Now()
    local limit = tonumber(self.cfg and self.cfg.maxQueuedRepairRanges) or 96

    for _, range in ipairs(ranges) do
        local author = type(range) == "table" and range.author or nil
        local fromCounter = type(range) == "table" and tonumber(range.fromCounter) or nil
        local toCounter = type(range) == "table" and tonumber(range.toCounter) or nil
        local mode = (type(range) == "table" and range.mode) or opts.mode or "missing"
        local preferredTarget = opts.preferredTarget or (type(range) == "table" and range.preferredTarget) or nil
        if type(preferredTarget) == "string" and self._PreferredRepairTargetRoutable
            and not self:_PreferredRepairTargetRoutable(preferredTarget)
        then
            preferredTarget = nil
        end
        local exactAuthor = (mode == "integrity")
            or (type(range) == "table" and range.exactAuthor == true)
            or (opts.exactAuthor == true)

        if type(author) == "string" and author ~= "" and fromCounter and toCounter then
            -- External/nonsequential logs use sentinel counter 0. A 0-0 range
            -- must never be clamped to the sequential 1-1 integrity window.
            if fromCounter < 1 and toCounter < 1 then
                -- skip
            else
            fromCounter = math.max(1, math.floor(fromCounter))
            toCounter = math.max(1, math.floor(toCounter))
            if fromCounter <= toCounter then
            if self._UpgradeOutstandingLogRangeEvidence then
                self:_UpgradeOutstandingLogRangeEvidence(profileId, author, fromCounter, toCounter, range)
            end
            if not self:_HasOutstandingLogRangeRequest(profileId, author, fromCounter, toCounter, exactAuthor, mode == "integrity") then
                local key = self:_MakeRepairQueueKey(profileId, author, fromCounter, toCounter, mode, exactAuthor)
                local entry = queue.items[key]
                if not entry then
                    if #queue.order >= limit then
                        dropped = dropped + 1
                        if SF.Debug then
                            SF.Debug:Warn("SYNC", "Dropping queued repair (queue full profileId=%s author=%s range=%d-%d mode=%s)",
                                tostring(profileId), tostring(author), fromCounter, toCounter, tostring(mode))
                        end
                    else
                        entry = {
                            key = key,
                            profileId = profileId,
                            author = author,
                            fromCounter = fromCounter,
                            toCounter = toCounter,
                            mode = mode,
                            exactAuthor = exactAuthor,
                            preferredTarget = preferredTarget,
                            reason = opts.reason,
                            nextAttemptAt = opts.delaySec and (now + math.max(0, tonumber(opts.delaySec) or 0)) or now,
                            queueAttempts = math.max(0, tonumber(opts.queueAttempts) or 0),
                            lastQueuedAt = now,
                        }
                        self:_CopyExpectedWindowEvidence(range, entry)
                        queue.items[key] = entry
                        queue.order[#queue.order + 1] = key
                        added = added + 1
                    end
                else
                    retained = retained + 1
                    entry.reason = opts.reason or entry.reason
                    if self._PreferredRepairTargetRoutable and type(entry.preferredTarget) == "string"
                        and not self:_PreferredRepairTargetRoutable(entry.preferredTarget)
                    then
                        entry.preferredTarget = nil
                    end
                    if type(preferredTarget) == "string" and preferredTarget ~= "" then
                        entry.preferredTarget = preferredTarget
                    end
                    if exactAuthor then
                        entry.exactAuthor = true
                    end
                    self:_CopyExpectedWindowEvidence(range, entry)
                    -- New evidence can be what shows it satisfied.
                    entry.checkedMark = nil
                    if opts.delaySec then
                        local requestedAt = now + math.max(0, tonumber(opts.delaySec) or 0)
                        if type(entry.nextAttemptAt) ~= "number" or requestedAt < entry.nextAttemptAt then
                            entry.nextAttemptAt = requestedAt
                        end
                    elseif opts.expedite then
                        entry.nextAttemptAt = now
                    end
                end
            end
            end
            end
        end
    end

    if added > 0 then
        self:EnsureRepairConvergence("queue_repair")
    end

    if opts.expedite then
        self:_KickRepairConvergence("queued_repair")
    end

    return added > 0, dropped, retained
end

function Sync:_RememberPendingProfileSnapshot(reason)
    if not (self.state and self.state.active) then return false end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then return false end
    if type(self.state.profileId) ~= "string" or self.state.profileId == "" then return false end

    local now = self:_Now()
    local pending = self.state.pendingProfileSnapshot
    if type(pending) ~= "table"
        or pending.sessionId ~= self.state.sessionId
        or pending.profileId ~= self.state.profileId
    then
        pending = {
            sessionId = self.state.sessionId,
            profileId = self.state.profileId,
            reason = reason,
            queueAttempts = 0,
            nextAttemptAt = now,
            lastQueuedAt = now,
        }
        self.state.pendingProfileSnapshot = pending
    else
        pending.reason = reason or pending.reason
    end

    if self.EnsureRepairConvergence then
        self:EnsureRepairConvergence("pending_profile")
    end
    return true
end

function Sync:_ProcessPendingProfileSnapshot()
    local pending = self.state and self.state.pendingProfileSnapshot
    if type(pending) ~= "table" then return false end
    if not self:_ShouldRunRepairConvergence() then return false end
    if pending.sessionId ~= self.state.sessionId or pending.profileId ~= self.state.profileId then
        self.state.pendingProfileSnapshot = nil
        return false
    end
    if self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) then
        self.state.pendingProfileSnapshot = nil
        return false
    end

    local now = self:_Now()
    if type(pending.nextAttemptAt) == "number" and pending.nextAttemptAt > now then
        return false
    end

    local ok = false
    if self.RequestProfileSnapshot then
        ok = self:RequestProfileSnapshot(pending.reason or "pending-profile")
    end
    if ok then
        self.state.pendingProfileSnapshot = nil
        return true
    end

    pending = self.state.pendingProfileSnapshot
    if type(pending) ~= "table" then return false end
    pending.queueAttempts = math.max(0, tonumber(pending.queueAttempts) or 0) + 1
    pending.lastQueueFailure = "no_targets"
    pending.nextAttemptAt = now + self:_ComputeQueuedRepairBackoffSec(pending.queueAttempts)
    pending.lastQueuedAt = now
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Pending profile snapshot delayed (profileId=%s attempt=%d nextAt=%.2f)",
            tostring(pending.profileId), tonumber(pending.queueAttempts) or 0, tonumber(pending.nextAttemptAt) or 0)
    end
    return true
end

-- Function Bring no-route profile and log work forward once a route exists.
-- @param reason string|nil Diagnostic reason
-- @return boolean True when pending work was made due
function Sync:_ExpediteNoRouteSynchronization(reason)
    if not self.state then return false end
    local now = self:_Now()
    local expedited = false
    local pending = self.state.pendingProfileSnapshot
    if type(pending) == "table" then
        pending.nextAttemptAt = now
        expedited = true
    end

    local queue = self.state.repairQueue
    if type(queue) == "table" and type(queue.items) == "table" then
        for _, entry in pairs(queue.items) do
            if type(entry) == "table" and entry.lastQueueFailure == "no_targets" then
                entry.nextAttemptAt = now
                expedited = true
            end
        end
    end

    if expedited and self._KickRepairConvergence then
        self:_KickRepairConvergence(reason or "route_available")
    end
    return expedited
end

function Sync:_DispatchQueuedRepair(entry)
    if type(entry) ~= "table" then return false end
    if type(entry.preferredTarget) == "string" and self._PreferredRepairTargetRoutable
        and not self:_PreferredRepairTargetRoutable(entry.preferredTarget)
    then
        entry.preferredTarget = nil
    end
    if entry.mode == "integrity" then
        local integrityRange = {
            author = entry.author,
            fromCounter = entry.fromCounter,
            toCounter = entry.toCounter,
            mode = "integrity",
            exactAuthor = true,
        }
        self:_CopyExpectedWindowEvidence(entry, integrityRange)
        local ok, failReason = self:RequestIntegrityRepairRanges(entry.profileId, {
            integrityRange
        }, entry.reason or "queued-integrity", entry.preferredTarget, {
            backgroundRepair = true,
            queueAttempts = entry.queueAttempts,
        })
        if ok then return true end
        return false, failReason or "dispatch_failed"
    end

    local missingRange = {
        author = entry.author,
        fromCounter = entry.fromCounter,
        toCounter = entry.toCounter,
        exactAuthor = entry.exactAuthor == true,
        preferredTarget = entry.preferredTarget,
    }
    self:_CopyExpectedWindowEvidence(entry, missingRange)
    local ok, failReason = self:RequestMissingLogs({
        missingRange
    }, entry.reason or "queued-missing", {
        backgroundRepair = true,
        queueAttempts = entry.queueAttempts,
        preferredTarget = entry.preferredTarget,
        exactAuthor = entry.exactAuthor == true,
    })
    if ok then return true end
    return false, failReason or "dispatch_failed"
end

function Sync:_ProcessRepairConvergenceTick(trigger)
    if not self:_ShouldRunRepairConvergence() then
        self:StopRepairConvergence("tick_conditions_failed")
        return false
    end

    local queue = self:_EnsureRepairQueueState()
    local now = self:_Now()
    if self._ProcessPendingProfileSnapshot then
        self:_ProcessPendingProfileSnapshot()
    end
    if self._RetireSatisfiedRepairs then
        self:_RetireSatisfiedRepairs()
    end
    local processed = 0
    local batchSize = tonumber(self.cfg and self.cfg.convergenceBatchSize) or 2
    local idx = 1

    while idx <= #queue.order and processed < batchSize do
        local key = queue.order[idx]
        local entry = key and queue.items[key] or nil

        if not entry then
            table.remove(queue.order, idx)
        elseif entry.profileId ~= self.state.profileId then
            self:_RemoveQueuedRepair(key)
        elseif self:_HasOutstandingLogRangeRequest(entry.profileId, entry.author, entry.fromCounter, entry.toCounter, entry.exactAuthor == true or entry.mode == "integrity", entry.mode == "integrity") then
            self:_RemoveQueuedRepair(key)
        elseif type(entry.nextAttemptAt) == "number" and entry.nextAttemptAt > now then
            idx = idx + 1
        else
            local ok, failReason = self:_DispatchQueuedRepair(entry)
            if ok then
                processed = processed + 1
                self:_RemoveQueuedRepair(key)
            else
                processed = processed + 1
                self:_ScheduleQueuedRepairRetry(entry, failReason or "dispatch_failed")
                idx = idx + 1
            end
        end
    end

    local convergence = self.state and self.state.convergence
    if type(convergence) == "table" then
        convergence.lastDrainAt = now
    end

    if processed > 0 and SF.Debug then
        SF.Debug:Verbose("SYNC", "Repair convergence tick processed %d queued ranges (trigger=%s)", processed, tostring(trigger or "ticker"))
    end

    -- Does nothing unless a backfill is owed and nothing it waits for is open.
    if self._DrainAutomaticBisBackfill then
        self:_DrainAutomaticBisBackfill()
    end

    return processed > 0
end

function Sync:_ShouldRunRepairConvergence()
    if not (self.state and self.state.active) then return false end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then return false end
    if type(self.state.profileId) ~= "string" or self.state.profileId == "" then return false end
    if not self:_EnforceGroupedSessionActive("ShouldRunRepairConvergence") then return false end
    return true
end

function Sync:IsRepairConvergenceRunning()
    local convergence = self.state and self.state.convergence
    return type(convergence) == "table" and convergence.tickerHandle ~= nil
end

function Sync:StopRepairConvergence(reason)
    local _, convergence = self:_EnsureRepairQueueState()
    local ticker = convergence.tickerHandle
    local kick = convergence.kickHandle
    convergence.tickerHandle = nil
    convergence.kickHandle = nil

    if ticker and ticker.Cancel then
        pcall(function() ticker:Cancel() end)
    end
    if kick and kick.Cancel then
        pcall(function() kick:Cancel() end)
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Repair convergence stopped (reason=%s)", tostring(reason or "unknown"))
    end
end

function Sync:StartRepairConvergence(reason)
    if not self:_ShouldRunRepairConvergence() then
        self:StopRepairConvergence("start_denied:" .. tostring(reason or "unknown"))
        return false
    end

    if self:IsRepairConvergenceRunning() then return true end

    local _, convergence = self:_EnsureRepairQueueState()
    local interval = tonumber(self.cfg and self.cfg.convergenceIntervalSec) or 8
    if interval < 1 then interval = 1 end

    local sid = self.state.sessionId
    local pid = self.state.profileId

    local function tick()
        if not self:_ShouldRunRepairConvergence() then
            self:StopRepairConvergence("tick_conditions_failed")
            return
        end
        if self.state.sessionId ~= sid or self.state.profileId ~= pid then
            self:StopRepairConvergence("tick_session_changed")
            return
        end
        self:_ProcessRepairConvergenceTick("ticker")
    end

    if C_Timer and C_Timer.NewTicker then
        convergence.tickerHandle = C_Timer.NewTicker(interval, tick)
    else
        local cancelled = false
        local handle = {}
        function handle:Cancel() cancelled = true end
        convergence.tickerHandle = handle

        local function loop()
            if cancelled then return end
            tick()
            if cancelled then return end
            self:RunAfter(interval, loop)
        end

        self:RunAfter(interval, loop)
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Repair convergence started (interval=%ss, reason=%s)", tostring(interval), tostring(reason or "unknown"))
    end

    return true
end

function Sync:EnsureRepairConvergence(reason)
    if self:_ShouldRunRepairConvergence() then
        return self:StartRepairConvergence(reason)
    end
    self:StopRepairConvergence(reason)
    return false
end

function Sync:_KickRepairConvergence(reason)
    if not self:_ShouldRunRepairConvergence() then return false end

    local _, convergence = self:_EnsureRepairQueueState()
    if convergence.kickHandle then return true end

    local delay = tonumber(self.cfg and self.cfg.convergenceKickDelaySec) or 0.25
    convergence.kickHandle = self:RunAfter(delay, function()
        local current = self.state and self.state.convergence
        if type(current) == "table" then
            current.kickHandle = nil
        end
        self:_ProcessRepairConvergenceTick(reason or "kick")
    end)
    return true
end
