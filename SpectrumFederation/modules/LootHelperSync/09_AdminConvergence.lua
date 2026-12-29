local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- Record whether the local CONTROL/ALERT SES_START send was accepted.
-- This is a local send-acceptance boundary, not proof that every peer received it.
-- A terminally failed or already-reset session cannot be resurrected by a late success.
-- @param state table Sync state
-- @param sessionId string
-- @param sendOk boolean
-- @return boolean true when the session is now marked announced
function Sync.ApplySesStartSendResult(state, sessionId, sendOk)
    if type(state) ~= "table" or type(sessionId) ~= "string" or sessionId == "" then
        return false
    end
    if state._sessionStartFailedFor == sessionId then
        return false
    end
    if state.active ~= true or state.sessionId ~= sessionId then
        return false
    end
    if not sendOk then
        return false
    end
    state._sessionAnnounced = sessionId
    return true
end

-- Decide whether a rejected SES_REANNOUNCE should arm one more retry.
-- A pending timer is left alone. Success or lost coordination stops it.
-- Hitting the attempt cap returns "exhausted" so the caller can finalize
-- handshake and keep heartbeat without opening Early Preparation.
-- @param active boolean
-- @param isCoordinator boolean
-- @param sessionId string
-- @param announcedSessionId string|nil
-- @param attempts number
-- @param pending boolean
-- @param maxAttempts number
-- @return string "schedule"|"wait"|"stop"|"exhausted"
function Sync.ReannounceRetryDecision(active, isCoordinator, sessionId, announcedSessionId, attempts, pending, maxAttempts)
    if active ~= true or isCoordinator ~= true then
        return "stop"
    end
    if type(sessionId) ~= "string" or sessionId == "" then
        return "stop"
    end
    if announcedSessionId == sessionId then
        return "stop"
    end
    if pending == true then
        return "wait"
    end
    attempts = tonumber(attempts) or 0
    maxAttempts = tonumber(maxAttempts) or 0
    if attempts >= maxAttempts then
        return "exhausted"
    end
    return "schedule"
end

-- Classify a failed initial SES_START against coordinator session state.
-- @param state table Sync state
-- @param sessionId string
-- @return string "reset"|"already_announced"|"already_failed"|"stale"|"invalid"
function Sync.ClassifyUnannouncedStartFailure(state, sessionId)
    if type(state) ~= "table" or type(sessionId) ~= "string" or sessionId == "" then
        return "invalid"
    end
    if state._sessionStartFailedFor == sessionId then
        return "already_failed"
    end
    if state.active == true and state.sessionId == sessionId and state._sessionAnnounced == sessionId then
        return "already_announced"
    end
    if state.active ~= true or state.sessionId ~= sessionId then
        return "stale"
    end
    return "reset"
end

-- Remember that this session id reached a terminal failed-start state.
-- @param state table Sync state
-- @param sessionId string
-- @return nil
function Sync.MarkSessionStartFailed(state, sessionId)
    if type(state) ~= "table" or type(sessionId) ~= "string" or sessionId == "" then
        return
    end
    state._sessionStartFailedFor = sessionId
end

-- Terminal failed-start cleanup for a locally created session that never announced.
-- Resets local session identity without broadcasting SES_END, then notifies Raid Check.
-- @param sessionId string|nil Session id that failed to announce
-- @param reason string|nil Reset reason
-- @return boolean didReset
-- @return string outcome
function Sync:FailUnannouncedSessionStart(sessionId, reason)
    local state = self.state
    sessionId = sessionId or (state and state.sessionId) or nil
    local outcome = Sync.ClassifyUnannouncedStartFailure(state, sessionId)
    if outcome == "already_announced" or outcome == "invalid" then
        return false, outcome
    end

    local didReset = false
    if outcome == "reset" then
        Sync.MarkSessionStartFailed(state, sessionId)
        -- Never-announced sessions must not send SES_END.
        if self._ResetSessionState then
            self:_ResetSessionState(reason or "ses_start_announce_failed")
        else
            state.active = false
            state.sessionId = nil
            state.profileId = nil
            state.isCoordinator = false
            state._sessionAnnounced = nil
        end
        didReset = true
    end
    -- Preserve the failed-id marker across reset so a late success cannot resurrect it.
    Sync.MarkSessionStartFailed(self.state, sessionId)

    if SF.RaidCheck and SF.RaidCheck.OnSessionStartAnnounceFailed then
        SF.RaidCheck:OnSessionStartAnnounceFailed(sessionId)
    end
    return didReset, outcome
end

-- ============================================================================
-- Coordinator responsibilities (Sequence 1 and 2)
-- ============================================================================

-- @param profileId string Current session profile id.
-- @return nil
function Sync:BeginAdminConvergence(sessionId, profileId, opts)
    opts = opts or {}
    if not self.state.active or not self.state.isCoordinator then return end

    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        -- If the leader somehow doesn't have the profile, call completion hook
        if SF.Debug then
            SF.Debug:Warn("SYNC", "BeginAdminConvergence: no profile found (profileId=%s), calling completion hook",
                tostring(profileId))
        end
        local completionHook = opts.onComplete or function() self:BroadcastSessionStart() end
        completionHook()
        if self._DrainAutomaticBisBackfill then
            self:_DrainAutomaticBisBackfill()
        end
        return
    end

    if type(self.state._adminConvergence) == "table" then
        self:_CancelAdminConvergenceTimers(self.state._adminConvergence)
    end

    local adminSyncId = self:_NextNonce("AS")
    local mode = (opts.onComplete and "REANNOUNCE") or "START"
    
    local function normalize(name)
        return self:_NormalizeNameRealmForCompare(name) or name
    end

    -- Who do we ask? Profile admins are authorization state; only admins
    -- currently reachable through the group are convergence targets.
    local admins = self:_GetProfileAdminUsers(profile)
    local me = self:_SelfId()

    if self.UpdatePeersFromRoster then
        self:UpdatePeersFromRoster()
    end

    local function normalizeTargetName(name)
        if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
            return SF.NameUtil.NormalizeNameRealm(name) or name
        end
        return self:_NormalizeNameRealmForCompare(name) or name
    end

    local function isConvergenceTarget(admin)
        if type(admin) ~= "string" or admin == "" then return false end
        if me and self:_SamePlayer(admin, me) then return false end

        local peerName = normalizeTargetName(admin)
        local peer = self.GetPeer and self:GetPeer(peerName) or nil
        if peer and peer.inGroup == true and peer.online ~= false then
            return true
        end

        -- Admin spellings can differ in case from the roster key. Scan the
        -- refreshed peer table before deciding this admin is unreachable.
        for peerKey, candidate in pairs(self.state.peers or {}) do
            if candidate and candidate.inGroup == true and candidate.online ~= false then
                local candidateName = candidate.name or peerKey
                if self:_SamePlayer(peerName, candidateName) or self:_SamePlayer(admin, candidateName) then
                    return true
                end
            end
        end
        return false
    end

    local adminList = {}
    for _, admin in ipairs(admins) do
        if isConvergenceTarget(admin) then
            table.insert(adminList, admin)
        end
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Admin convergence begin (mode=%s, adminSyncId=%s, deadline=%.2fs, targets=%s)",
            tostring(mode), tostring(adminSyncId), (self.cfg.adminConvergenceCollectSec or 1.5),
            (#adminList > 0) and table.concat(adminList, ",") or "none")
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Beginning admin convergence (mode=%s, adminSyncId=%s, targetAdmins=%d)",
            tostring(mode), tostring(adminSyncId), #adminList)
    end

    self.state._adminConvergence = {
        adminSyncId     = adminSyncId,
        startedAt       = self:_Now(),
        deadlineAt      = self:_Now() + (self.cfg.adminConvergenceCollectSec or 1.5),
        expected        = {}, -- [admin] = true
        expectedRaw     = {}, -- [normalizedAdmin] = canonical name
        pendingReq      = {}, -- [admin] = true
        pendingCount    = 0,
        finished        = false,
        mode            = mode,
        onComplete      = opts.onComplete or function() self:BroadcastSessionStart() end,
    }

    for _, admin in ipairs(adminList) do
        local norm = normalize(admin)
        if norm then
            self.state._adminConvergence.expected[norm] = true
            self.state._adminConvergence.expectedRaw[norm] = admin
        end
        if SF.LootHelperComm then
            local sendOk = SF.LootHelperComm:Send("CONTROL", self.MSG.ADMIN_SYNC, {
                sessionId       = sessionId,
                profileId       = profileId,
                adminSyncId     = adminSyncId,
            }, "WHISPER", admin, "NORMAL")
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Sent ADMIN_SYNC to %s (adminSyncId=%s, ok=%s)",
                    tostring(admin), tostring(adminSyncId), tostring(sendOk))
            end
        end
    end

    -- After collection window, finalize no matter what.
    -- The id check ignores a timer left behind by an abandoned convergence.
    local sid = sessionId
    local collectSyncId = adminSyncId
    local collectHandle = self:RunAfter(self.cfg.adminConvergenceCollectSec or 1.5, function()
        if not self.state.active or not self.state.isCoordinator then return end
        if self.state.sessionId ~= sid then return end
        local conv = self.state._adminConvergence
        if not conv or conv.adminSyncId ~= collectSyncId or conv.finished or conv.finalizeStarted then return end
        self:FinalizeAdminConvergence()
    end)
    self:_TrackAdminConvergenceTimer(collectHandle)
end

-- Function Finish admin convergence by calling the completion hook (BroadcastSessionStart or ReannounceSession).
-- Guards against double-finish and cleans up convergence state.
-- @param reason string|nil Reason for finishing (e.g., "complete", "timeout", "no_missing")
-- @return nil
function Sync:_FinishAdminConvergence(reason)
    local conv = self.state._adminConvergence
    if not conv then return end
    
    -- Guard against double-finish
    if conv.finished then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Admin convergence already finished, skipping duplicate finish")
        end
        return
    end
    
    conv.finished = true
    self:_CancelAdminConvergenceTimers(conv)
    local onComplete = conv.onComplete

    -- START and takeover/REANNOUNCE both adopt a strictly newer previously
    -- accepted, non-dirty generation. Takeover must not mint, and must not
    -- let a new coordEpoch silently publish the takeover client's stale blob.
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if profile and profile._rcConfigDirty ~= true and self._AdoptNewerAdminAcceptedRCConfig then
        self:_AdoptNewerAdminAcceptedRCConfig(profile)
    end
    
    -- Clean up convergence state
    self.state._adminConvergence = nil
    
    if type(self.ConsiderIdentityAdminSideEffects) == "function" and type(self.state.profileId) == "string" then
        self:ConsiderIdentityAdminSideEffects(self.state.profileId)
    end
    
    if SF.Debug then
        local missing = {}
        for adminKey in pairs(conv.expected or {}) do
            if not (self.state.adminStatuses and self.state.adminStatuses[adminKey]) then
                local raw = conv.expectedRaw and conv.expectedRaw[adminKey] or adminKey
                table.insert(missing, raw)
            end
        end
        local pendingReq = 0
        if type(conv.pendingReq) == "table" then
            for _ in pairs(conv.pendingReq) do pendingReq = pendingReq + 1 end
        end
        SF.Debug:Info("SYNC", "Finishing admin convergence (reason: %s, missingStatuses=%d, pendingRequests=%d)%s",
            tostring(reason or "unknown"), #missing, pendingReq,
            (#missing > 0) and (" missing={" .. table.concat(missing, ",") .. "}") or "")
    end
    
    -- Call completion hook (pcall for safety)
    if type(onComplete) == "function" then
        local ok, err = pcall(onComplete)
        if not ok then
            if SF.Debug then
                SF.Debug:Error("SYNC", "Error in admin convergence completion hook: %s", tostring(err))
            end
            -- Fallback to session start on error
            self:BroadcastSessionStart()
        end
    else
        -- Fallback if no valid completion hook
        self:BroadcastSessionStart()
    end

    if self._DrainAutomaticBisBackfill then
        self:_DrainAutomaticBisBackfill()
    end
end

-- Function Finalize admin convergence after timeouts; compute helpers and broadcast SES_START.
-- @param none
-- @return nil
function Sync:FinalizeAdminConvergence()
    if not self.state.active or not self.state.coordinator then return end
    local conv = self.state._adminConvergence
    if not conv then
        return
    end

    -- Guard against duplicate finalization
    if conv.finalizeStarted then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Admin convergence finalization already started, skipping duplicate call")
        end
        return
    end
    
    -- Mark convergence as finalized (Issue #10 Rec 3: allows progressive updates)
    conv.finalizeStarted = true
    conv.finalizedAt = self:_Now()

    local profileId = self.state.profileId
    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        self:_FinishAdminConvergence("no_profile")
        return
    end
    
    if SF.Debug then
        local statusCount = 0
        if type(self.state.adminStatuses) == "table" then
            for _ in pairs(self.state.adminStatuses) do statusCount = statusCount + 1 end
        end
        SF.Debug:Info("SYNC", "Finalizing admin convergence (received %d statuses, continuing to accept late responses)",
            statusCount)
    end

    -- 1) compute local maxima
    local localMax = profile:ComputeAuthorMax() or {}

    -- 2) compute coordinator "have" as contiguous prefix
    local localContig = self:ComputeContigAuthorMax(profileId)

    -- 3) Compute targetMax = best-known maxima across local + admin statuses
    local targetMax = {}
    for author, maxCounter in pairs (localMax) do
        if type(author) == "string" and type(maxCounter) == "number" then
            targetMax[author] = maxCounter
        end
    end

    for _, st in pairs(self.state.adminStatuses or {}) do
        if type(st) == "table" and type(st.authorMax) == "table" then
            for author, maxcounter in pairs(st.authorMax) do
                maxcounter = tonumber(maxcounter)
                if type(author) == "string" and author ~= "" and maxcounter then
                    local prev = tonumber(targetMax[author]) or 0
                    if maxcounter > prev then
                        targetMax[author] = maxcounter
                    end
                end
            end
        end
    end

    -- 4) Retain advertised raw maxima even if AUTH_LOGS later times out, then
    -- compute missing ranges for the coordinator. targetMax is exact-spelling.
    if self._MergeAuthorMaxFrontier then
        self:_MergeAuthorMaxFrontier(targetMax)
    else
        self.state.authorMax = targetMax
    end
    local missing = self:ComputeMissingLogRequests(localContig, targetMax, self:ComputeAuthorMax(profileId))

    -- 5) send LOG_REQs to a reasonable provider
    conv.pendingReq = {}
    conv.pendingCount = 0
    local mySupportsEnc =
        (SF.SyncProtocol and SF.SyncProtocol.GetSupportedEncodings)
        and SF.SyncProtocol.GetSupportedEncodings()
        or nil

    local function registerAdminLogReq(providerList, author, fromCounter, toCounter, integrityRepair, exactAuthor, range)
        if type(providerList) ~= "table" or #providerList == 0 then
            return false
        end

        local requestId = self:NewRequestId()
        conv.pendingReq[requestId] = true
        conv.pendingCount = conv.pendingCount + 1

        local fallback = {}
        for i = 2, #providerList do
            fallback[#fallback + 1] = providerList[i]
        end

        local meta = {
            sessionId       = self.state.sessionId,
            profileId       = profileId,
            adminSyncId     = conv.adminSyncId,
            requestId       = requestId,
            author          = author,
            fromCounter     = fromCounter,
            toCounter       = toCounter,
            supportsEnc     = mySupportsEnc,
            targets         = fallback,
            integrityRepair = integrityRepair == true,
            exactAuthor     = integrityRepair == true or exactAuthor == true,
            backgroundRepair = true,
            preferredTarget = providerList[1],
            reason = integrityRepair == true and "admin-convergence-integrity" or "admin-convergence-missing",
        }
        if type(range) == "table" then
            self:_CopyExpectedWindowEvidence(range, meta)
        end

        local ok = self:RegisterRequest(requestId, "ADMIN_LOG_REQ", providerList[1], meta)

        if not ok then
            conv.pendingReq[requestId] = nil
            conv.pendingCount = math.max(0, conv.pendingCount - 1)
            if type(range) == "table" then
                range.reason = meta.reason
                self:_QueueAdvertisedRepair(
                    profileId,
                    range,
                    integrityRepair == true and "integrity" or "missing",
                    providerList[1]
                )
            end
            if SF.Debug then
                SF.Debug:Warn("SYNC", "ADMIN_LOG_REQ register failed (author=%s range=%s-%s); advertised mismatch remains queued",
                    tostring(author), tostring(fromCounter), tostring(toCounter))
            end
        end

        return ok
    end

    for _, req in ipairs(missing or {}) do
        local author = req.author
        local toCounter = req.toCounter
        local fromCounter = req.fromCounter
        local providers = self:_ProvidersAdvertisingAuthorMax(author, fromCounter, toCounter)
        if #providers > 0 then
            local primary = providers[1]
            local st = self.state.adminStatuses and self.state.adminStatuses[primary]
            if type(st) == "table" then
                self:_AttachExactWindowEvidence({ req }, st.authorWindowSummary or {})
            end
            local matched
            if type(req.expectedWindows) == "table" and #req.expectedWindows > 0 then
                matched = self:_FilterProvidersMatchingWindowProof(
                    providers,
                    author,
                    fromCounter,
                    toCounter,
                    req.expectedWindows
                )
                if #matched == 0 then
                    matched = { primary }
                end
            elseif req.exactAuthor == true then
                matched = { primary }
            else
                matched = providers
            end
            registerAdminLogReq(matched, author, fromCounter, toCounter, false, req.exactAuthor == true, req)
        end
    end

    local integritySeen = {}
    for _, adminName in ipairs(self:_SortedAdminStatusNames()) do
        local st = self.state.adminStatuses[adminName]
        if type(st) == "table" and type(st.authorWindowSummary) == "table" then
            local ranges = self:ComputeWindowMismatchRequests(profileId, st.authorWindowSummary, localContig)
            for _, range in ipairs(ranges) do
                if self:_IsUnresolvedAdvertisedWindow(profileId, range) then
                    local fp = self:_ExpectedWindowsFingerprint(range.expectedWindows)
                    local key = ("%s|%d|%d|%s"):format(
                        tostring(range.author),
                        tonumber(range.fromCounter) or 0,
                        tonumber(range.toCounter) or 0,
                        fp
                    )
                    if not integritySeen[key] then
                        integritySeen[key] = true
                        local providers = self:_FilterProvidersMatchingWindowProof(
                            self:_ProvidersAdvertisingAuthorMax(range.author, range.fromCounter, range.toCounter),
                            range.author,
                            range.fromCounter,
                            range.toCounter,
                            range.expectedWindows
                        )
                        if #providers == 0 then
                            providers = { adminName }
                        elseif providers[1] ~= adminName then
                            local rest = { adminName }
                            for i = 1, #providers do
                                if providers[i] ~= adminName then
                                    rest[#rest + 1] = providers[i]
                                end
                            end
                            providers = rest
                        end
                        registerAdminLogReq(providers, range.author, range.fromCounter, range.toCounter, true, true, range)
                    end
                end
            end
        end
    end

    -- 6) choose helpers list. Installing it retargets requests that were held
    -- while this client had no helper route of its own.
    local chosenHelpers = self:ChooseHelpers(self.state.adminStatuses or {})
    if self.ApplyAdvertisedHelpers then
        self:ApplyAdvertisedHelpers(chosenHelpers, "admin_convergence")
    else
        self.state.helpers = chosenHelpers
    end

    if SF.Debug then
        local localMaxCount = 0
        for _ in pairs(localMax) do localMaxCount = localMaxCount + 1 end
        local adminStatusCount = 0
        for _ in pairs(self.state.adminStatuses or {}) do adminStatusCount = adminStatusCount + 1 end
        local targetMaxCount = 0
        for _ in pairs(targetMax) do targetMaxCount = targetMaxCount + 1 end
        SF.Debug:Info("SYNC", "Finalized admin convergence (localMaxAuthors=%d, adminStatusesReceived=%d, targetMaxAuthors=%d, missingRanges=%d, pendingRequests=%d, helpersChosen=%d)",
            localMaxCount, adminStatusCount, targetMaxCount, #missing, conv.pendingCount, #(self.state.helpers or {}))
    end

    -- If no missing logs, finish convergence immediately
    if conv.pendingCount == 0 then
        self:_FinishAdminConvergence("no_missing")
        return
    end

    -- Otherwise, wait a bit for AUTH_LOGS, then proceed even if some time out.
    -- A replacement convergence has a different adminSyncId, so this timer
    -- must not finish that later round.
    local sid = self.state.sessionId
    local logSyncId = conv.adminSyncId
    local logSyncHandle = self:RunAfter(self.cfg.adminLogSyncTimeoutSec or 4.0, function()
        if not self.state.active or not self.state.isCoordinator then return end
        if self.state.sessionId ~= sid then return end
        local current = self.state._adminConvergence
        if not current or current.adminSyncId ~= logSyncId or current.finished then return end
        self:_FinishAdminConvergence("timeout")
    end)
    self:_TrackAdminConvergenceTimer(logSyncHandle)
end

-- Function Choose helpers list from known admin statuses (middle-ground "helpers list" approach).
-- @param adminStatuses table Map/array of admin status payloads
-- @return table helpers Array of "Name-Realm"
function Sync:ChooseHelpers(adminStatuses)
    adminStatuses = adminStatuses or {}
    local SP = SF.SyncProtocol
    local maxHelpers = tonumber(self.cfg.maxHelpers) or 2
    if maxHelpers < 0 then maxHelpers = 0 end

    -- Update roster info so peers[] has best-known inGroup/online for raid members
    self:UpdatePeersFromRoster()

    local me = self:_SelfId()
    local candidates = {}

    for name, st in pairs(adminStatuses) do
        local stillAdmin = true
        if self.IsSenderAuthorized and self.state and type(self.state.profileId) == "string"
            and self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId)
        then
            stillAdmin = self:IsSenderAuthorized(self.state.profileId, name) == true
        end
        if name ~= me and stillAdmin and type(st) == "table" and st.hasProfile then
            local peer = self:GetPeer(name) -- may exist from roster or be created
            local score = 0

            -- Prefer "clean" stores
            if self.cfg.preferNoGaps and st.hasGaps == false then
                score = score + 20
            end

            -- Prefer compression-capable helpers
            local supportsZ = false
            if type(st.supportsEnc) == "table" and SP and SP.ENC_B64CBORZ then
                for _, enc in ipairs(st.supportsEnc) do
                    if enc == SP.ENC_B64CBORZ then supportsZ = true break end
                end
            end
            if supportsZ then score = score + 10 end

            -- Prefer helpers we can "see" in roster as online/in-group
            if peer and peer.inGroup then
                score = score + 5
                if peer.online == true then
                    score = score + 50
                end
            end

            table.insert(candidates, { name = name, score = score })
        end
    end
    
    table.sort(candidates, function(a, b)
        if a.score == b.score then
            return a.name < b.name
        end
        return a.score > b.score
    end)

    local helpers = {}
    for i = 1, math.min(maxHelpers, #candidates) do
        table.insert(helpers, candidates[i].name)
    end

    return helpers
end

-- Function Broadcast session start to the raid (SES_START).
-- @param none
-- @return nil
function Sync:BroadcastSessionStart()
    if not self.state.active or not self.state.isCoordinator then return end

    local sessionId = self.state.sessionId
    local dist = self:_EnforceGroupedSessionActive("StartSession")
    if not dist then
        self:FailUnannouncedSessionStart(sessionId, "ses_start_no_dist")
        return
    end

    local profileId = self.state.profileId
    self:_RefreshAdvertisedAuthorMax(profileId)
    self.state.authorWindowSummary = self:ComputeAuthorWindowSummary(profileId) or {}
    
    -- Store chosen helpers for later activation
    local chosenHelpers = self.state.helpers or {}
    -- Temporarily clear helpers list so members don't route to helpers immediately.
    -- Refresh local requests too, so they do not whisper those helpers early.
    self.state.helpers = {}
    if self._RefreshOutstandingRequestTargets then
        self:_RefreshOutstandingRequestTargets()
    end

    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if self._MintDirtySessionRCConfig then
        self:_MintDirtySessionRCConfig(profile)
    end

    local payload = {
        sessionId   = self.state.sessionId,
        profileId   = profileId,
        coordinator = self.state.coordinator,
        coordEpoch  = self.state.coordEpoch,
        authorMax   = self.state.authorMax,
        authorWindowSummary = self.state.authorWindowSummary,
        helpers     = chosenHelpers,  -- Broadcast includes helpers for members to know about
        safeMode    = self:_GetSessionSafeModePayload(),
    }
    if self._AttachRCConfigGeneration then
        self:_AttachRCConfigGeneration(payload, profileId)
    end
    -- A Raid Check can begin during admin convergence, before this announcement.
    -- Peers must see that snapshot even if the coordinator never sends a heartbeat.
    local earlyPrepAttach = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrepAttach and earlyPrepAttach.AttachToPayload then
        earlyPrepAttach:AttachToPayload(payload)
    end

    if self._AttachConsumablesDescriptor then
        self:_AttachConsumablesDescriptor(payload, profileId)
    end
    if self._AttachExternalRowDigest then
        self:_AttachExternalRowDigest(payload, profileId)
    end

    if SF.Debug then
        local helpersCount = type(chosenHelpers) == "table" and #chosenHelpers or 0
        local authorMaxCount = 0
        if type(self.state.authorMax) == "table" then
            for _ in pairs(self.state.authorMax) do authorMaxCount = authorMaxCount + 1 end
        end
        SF.Debug:Info("SYNC", "Broadcasting session start (sessionId=%s, profileId=%s, coordinator=%s, epoch=%s, helpers=%d, authorMaxAuthors=%d)",
            tostring(self.state.sessionId), tostring(profileId), tostring(self.state.coordinator),
            tostring(self.state.coordEpoch), helpersCount, authorMaxCount)
    end

    -- reset handshake bookkeeping
    self.state.handshake = {
        sessionId = self.state.sessionId,
        startedAt = self:_Now(),
        deadlineAt = self:_Now() + (self.cfg.handshakeCollectSec or 3),
        replies = {},   -- [sender] = "HAVE_PROFILE"|"NEED_PROFILE"|"NEED_LOGS"
        helpersReady = {},  -- Track which helpers have received SES_START
    }

    local sendOk = false
    if SF.LootHelperComm and SF.LootHelperComm.Send then
        sendOk = SF.LootHelperComm:Send("CONTROL", self.MSG.SES_START, payload, dist, nil, "ALERT") and true or false
    end

    -- Only mark announced when the local comm layer accepted the SES_START send.
    -- A failed send must become a terminal failed-start, not an active unannounced session.
    if not Sync.ApplySesStartSendResult(self.state, self.state.sessionId, sendOk) then
        if SF.Debug then
            SF.Debug:Error("SYNC", "SES_START send was not accepted (sessionId=%s); failing unannounced session start",
                tostring(self.state.sessionId))
        end
        self:FailUnannouncedSessionStart(self.state.sessionId, "ses_start_send_failed")
        return
    end
    self:_MarkRosterAnnounced(self.state.sessionId)
    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.Notify then
        earlyPrep:Notify("session_announced")
    end
    
    if self._FlushUnsentConsumablesEvents and self.FindLocalProfileById then
        local announcedProfile = self:FindLocalProfileById(profileId)
        if announcedProfile then
            if self.BroadcastConsumablesConfig then
                self:BroadcastConsumablesConfig(announcedProfile)
            end
            self:_FlushUnsentConsumablesEvents(announcedProfile)
            if self._FlushPendingConsumableObservations then
                self:_FlushPendingConsumableObservations(announcedProfile)
            end
        end
    end

    -- Start coordinator heartbeat sender (ticker)
    self:EnsureHeartbeatSender("BroadcastSessionStart")

    -- Helper preparation phase: Wait 1 second for helpers to receive SES_START before activating them
    -- This prevents members from requesting profiles from helpers who haven't received session yet
    local sid = self.state.sessionId
    self:RunAfter(1.0, function()
        if not self.state.active or not self.state.isCoordinator then return end
        if self.state.sessionId ~= sid then return end
        
        -- Now activate helpers - members can route requests to them
        if self.ApplyAdvertisedHelpers then
            self:ApplyAdvertisedHelpers(chosenHelpers, "helpers_ready")
        else
            self.state.helpers = chosenHelpers
        end
        self:_PersistSessionState("BroadcastSessionStart:HelpersReady")
        
        if SF.Debug then
            SF.Debug:Info("SYNC", "Helper preparation phase complete, helpers now active (count=%d)", #chosenHelpers)
        end
    end)

    -- timeout window: after N seconds, summarize what we heard
    self:RunAfter(self.cfg.handshakeCollectSec or 3, function()
        -- Only finalize if session unchanged and we are still coordinator
        if not self.state.active or not self.state.isCoordinator then return end
        if self.state.sessionId ~= sid then return end
        self:FinalizeHandshakeWindow()
    end)
end
