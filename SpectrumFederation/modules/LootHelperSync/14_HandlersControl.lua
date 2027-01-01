local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- Function Handle ADMIN_SYNC as a recipient admin: respond with ADMIN_STATUS after jitter.
-- @param sender string Coordinator who requested sync
-- @param payload table {sessionId, profileId, ...}
-- @return nil
function Sync:HandleAdminSync(sender, payload)
    if type(payload) ~= "table" then return end
    if type(payload.sessionId) ~= "string" or payload.sessionId == "" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.adminSyncId) ~= "string" or payload.adminSyncId == "" then return end

    if SF.Debug then
        SF.Debug:Verbose("SYNC", "ADMIN_SYNC received from %s (sessionId=%s, profileId=%s, adminSyncId=%s)",
            tostring(sender), tostring(payload.sessionId), tostring(payload.profileId), tostring(payload.adminSyncId))
    end

    -- Only respond to authorized admins (no leaking logs to non-admins)
    if not self:IsSenderAuthorized(payload.profileId, sender) then
        self:_DebugDiagOnce("admin_sync_unauthorized", sender,
            ("Ignoring ADMIN_SYNC from %s for profile %s: not an admin."):format(tostring(sender), tostring(payload.profileId)))
        return
    end

    local sid = payload.sessionId
    local pid = payload.profileId
    local asid = payload.adminSyncId

    self:RunWithJitter(self.cfg.adminReplyJitterMsMin, self.cfg.adminReplyJitterMsMax, function()
        local status = self:BuildAdminStatus(pid)
        status.sessionId = sid
        status.profileId = pid
        status.adminSyncId = asid

        if SF.Debug then
            local maxAuthors = 0
            for _ in pairs(status.authorMax or {}) do maxAuthors = maxAuthors + 1 end
            SF.Debug:Verbose("SYNC", "Sending ADMIN_STATUS to %s (hasProfile=%s, hasGaps=%s, authors=%d)",
                tostring(sender), tostring(status.hasProfile), tostring(status.hasGaps), maxAuthors)
        end

        if SF.LootHelperComm then
            SF.LootHelperComm:Send("CONTROL", self.MSG.ADMIN_STATUS, status, "WHISPER", sender, "NORMAL")
        end
    end)
end

-- Function Build an ADMIN_STATUS payload for the requested profileId.
-- @param profileId string Profile id to build status for
-- @return table status {sessionId, profileId, hasProfile, authorMax, hasGaps?}
function Sync:BuildAdminStatus(profileId)
    local status = {
        hasProfile = false,
        authorMax = {},
        authorWindowSummary = {},
        hasGaps = false,
        addonVersion = self:_GetAddonVersion(),

        supportedMin = SF.SyncProtocol and SF.SyncProtocol.PROTO_MIN or nil,
        supportedMax = SF.SyncProtocol and SF.SyncProtocol.PROTO_MAX or nil,

        supportsEnc = (SF.SyncProtocol and SF.SyncProtocol.GetSupportedEncodings)
                            and SF.SyncProtocol.GetSupportedEncodings()
                            or nil,
    }

    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        return status
    end

    status.hasProfile = true
    status.authorMax = profile:ComputeAuthorMax() or {}
    status.authorWindowSummary = self:ComputeAuthorWindowSummary(profileId) or {}
    -- Advertise the accepted blob only. Unpublished out-of-session drafts must
    -- not impersonate this (epoch, seq). rcConfigDirty tells START convergence
    -- to ignore this status as an accepted-generation source.
    status.rcConfigSeq = math.floor(tonumber(profile._rcConfigSeq) or 0)
    status.rcConfigEpoch = math.floor(tonumber(profile._rcConfigEpoch) or 0)
    status.rcConfigDirty = profile._rcConfigDirty == true
    if profile.GetRCLootCouncilIntegrationConfig then
        status.rcLootCouncilIntegration = profile:GetRCLootCouncilIntegrationConfig()
    end

    -- hasGaps heuristic: is the logical SameAuthor sequence missing a counter?
    -- Historical alias continuation (owner-Garona:1..6 + Owner-Garona:7) is
    -- complete sequential history. Duplicate logical-counter alias rows are
    -- not a gap. Raw-window integrity still discovers missing immutable rows.
    local Identity = SF.LootHelperIdentity
    local countersByKey = {}
    local maxByKey = {}

    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        if log and log.GetAuthor and log.GetCounter then
            local a = log:GetAuthor()
            local c = tonumber(log:GetCounter())
            if type(a) == "string" and a ~= "" and c and c >= 1 then
                c = math.floor(c)
                local key = a
                if Identity and Identity.CanonicalAuthorKey then
                    key = Identity.CanonicalAuthorKey(a) or a
                else
                    key = string.lower(a)
                end
                local set = countersByKey[key]
                if not set then
                    set = {}
                    countersByKey[key] = set
                end
                set[c] = true
                local prev = maxByKey[key] or 0
                if c > prev then
                    maxByKey[key] = c
                end
            end
        end
    end

    for key, maxCounter in pairs(maxByKey) do
        local set = countersByKey[key]
        if type(maxCounter) == "number" and type(set) == "table" then
            for i = 1, maxCounter do
                if not set[i] then
                    status.hasGaps = true
                    break
                end
            end
        end
        if status.hasGaps then
            break
        end
    end

    return status
end

-- Function Handles ADMIN_STATUS as coordinator: record status and request missing logs if needed.
-- @param sender string "Name-Realm" of sender admin
-- @param payload table ADMIN_STATUS payload
-- @return nil
function Sync:HandleAdminStatus(sender, payload)
    if not self.state.active or not self.state.isCoordinator then return end
    if type(payload) ~= "table" then return end

    local ok, err = self:ValidateSessionPayload(payload)
    if not ok then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Ignoring ADMIN_STATUS from %s: %s", tostring(sender), tostring(err or "unknown"))
        end
        return
    end

    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Incoming ADMIN_STATUS from %s", sender)
    end

    local conv = self.state._adminConvergence
    if not conv then return end
    if payload.adminSyncId ~= conv.adminSyncId then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Ignoring ADMIN_STATUS from %s: adminSyncId mismatch (expected=%s got=%s)",
                tostring(sender), tostring(conv.adminSyncId), tostring(payload.adminSyncId))
        end
        return
    end

    -- Only accept status from authorized admins
    if not self:IsSenderAuthorized(self.state.profileId, sender) then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Ignoring ADMIN_STATUS from %s: sender not authorized for profile %s",
                tostring(sender), tostring(self.state.profileId))
        end
        return
    end

    self.state.adminStatuses = self.state.adminStatuses or {}
    local normalizedSender = self:_NormalizeNameRealmForCompare(sender) or sender
    self.state.adminStatuses[normalizedSender] = payload

    if SF.Debug then
        local authorCount = 0
        for _ in pairs(payload.authorMax or {}) do authorCount = authorCount + 1 end
        SF.Debug:Info("SYNC", "ADMIN_STATUS accepted from %s (hasProfile=%s, hasGaps=%s, authors=%d)",
            tostring(sender), tostring(payload.hasProfile), tostring(payload.hasGaps), authorCount)
    end
    
    -- Issue #10 Rec 3: Progressive convergence - retain late raw author maxima
    -- without copying them onto SameAuthor historical spellings.
    if conv.finalizeStarted and payload.authorMax then
        local before = {}
        for author, maxCounter in pairs(self.state.authorMax or {}) do
            before[author] = tonumber(maxCounter) or 0
        end
        if self._MergeAuthorMaxFrontier then
            self:_MergeAuthorMaxFrontier(payload.authorMax)
        end
        if type(payload.authorWindowSummary) == "table" then
            self:_QueueRemoteWindowMismatches(self.state.profileId, normalizedSender, payload.authorWindowSummary)
        end
        if SF.Debug then
            for author, _ in pairs(payload.authorMax) do
                if type(author) == "string" then
                    local current = tonumber(self.state.authorMax[author]) or 0
                    local previous = before[author] or 0
                    if current > previous then
                        SF.Debug:Info("SYNC", "Late ADMIN_STATUS from %s: updated authorMax[%s] from %d to %d",
                            tostring(sender), tostring(author), previous, current)
                    end
                end
            end
        end
    end

    -- Early finalize if all expected responded
    local all = true
    for admin, _ in pairs(conv.expected) do
        if not self.state.adminStatuses[admin] then
            all = false
            break
        end
    end
    if all then
        if not conv.finalizeStarted and not conv.finished then
            self:FinalizeAdminConvergence()
        end
    end
end

-- Function Handle SES_REANNOUNCE (typically after coordinator takeover).
-- @param sender string "Name-Realm" of sender coordinator
-- @param payload table SES_REANNOUNCE payload
-- @return nil
function Sync:HandleSessionReannounce(sender, payload)
    if type(payload) ~= "table" then return end
    if type(payload.sessionId) ~= "string" or payload.sessionId == "" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.coordinator) ~= "string" or payload.coordinator == "" then return end
    if type(payload.coordEpoch) ~= "number" then return end

    -- Anti-spoof: sender must equal the coordinator they claim to be
    if not self:_SamePlayer(sender, payload.coordinator) then
        return
    end
    if self._RevokedRouteBlocksIncomingSession and self:_RevokedRouteBlocksIncomingSession(payload) then
        return
    end

    -- If we're in a different session, require strictly newer epoch
    if self.state.active and self.state.sessionId and payload.sessionId ~= self.state.sessionId then
        if not self:IsNewerEpoch(payload.coordEpoch, payload.coordinator) then
            return
        end
    else
        -- Same session: must not be older
        if not self:IsControlMessageAllowed(payload, sender) then
            return
        end
    end
    if self._IncomingSameProfileHistoryRevoked and self:_IncomingSameProfileHistoryRevoked(payload) then
        return
    end
    if self._UnprovenCatchUpBlocksNewSession and self:_UnprovenCatchUpBlocksNewSession(payload) then
        return
    end
    if self._FailedCatchUpBlocks and self:_FailedCatchUpBlocks(payload.coordinator, payload.profileId) then
        return
    end

    local wasCoordinator = (self.state.isCoordinator == true)
    local oldSid = self.state.sessionId

    local oldCoord = self.state.coordinator
    local oldEpoch = self.state.coordEpoch

    -- If switching to a different sessionId, wipe old session state BEFORE applying new session descriptor.
    if oldSid and oldSid ~= payload.sessionId then
        if self._RememberUnprovenCatchUpRelease then
            self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
        end
        self:_ResetSessionState("session_changed")
    elseif self._ClearRevocationForIncomingScope then
        self:_ClearRevocationForIncomingScope(payload.sessionId, payload.profileId)
    end

    self.state.active = true
    self.state.sessionId = payload.sessionId
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
    end
    self.state.profileId = payload.profileId
    self.state.coordinator = payload.coordinator
    self.state.coordEpoch = payload.coordEpoch
    self.state.isCoordinator = self:_SamePlayer(payload.coordinator, self:_SelfId())
    self.state._sessionDescriptorAt = self:_Now()
    if self._NoteAdvertisedCoordinator then
        self:_NoteAdvertisedCoordinator(payload.coordinator)
    end
    self:_PersistSessionState("HandleSessionReannounce")

    if type(payload.safeMode) == "table" then
        self:_ApplySessionSafeModeFromPayload(payload.safeMode, "SES_REANNOUNCE")
    end

    if wasCoordinator and not self.state.isCoordinator then
        self:StopHeartbeatSender("lost coordinator via COORD_TAKEOVER")
    end
    if self.BackfillAutomaticBisOnPromotion then
        self:BackfillAutomaticBisOnPromotion(wasCoordinator, "HandleSessionReannounce")
    end
    if self._OnBecameConsumablesCoordinator then
        self:_OnBecameConsumablesCoordinator(wasCoordinator, "HandleSessionReannounce")
    end

    if self._MergeAuthorMaxFrontier then
        self:_MergeAuthorMaxFrontier(payload.authorMax)
    else
        self.state.authorMax = (type(payload.authorMax) == "table") and payload.authorMax or {}
    end
    self.state.authorWindowSummary = (type(payload.authorWindowSummary) == "table") and payload.authorWindowSummary or {}
    if self.ApplyAdvertisedHelpers then
        self:ApplyAdvertisedHelpers((type(payload.helpers) == "table") and payload.helpers or {}, "session_reannounce")
    else
        self.state.helpers = (type(payload.helpers) == "table") and payload.helpers or {}
    end
    if self._RememberAdvertisedRCConfigGeneration then
        self:_RememberAdvertisedRCConfigGeneration(payload)
    end
    if self._ApplyAdvertisedRCConfig then
        self:_ApplyAdvertisedRCConfig(payload)
    end
    if self._ConsiderConsumablesCatchUp then
        self:_ConsiderConsumablesCatchUp(payload, { deferLedgerCatchUp = true })
    end

    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if type(payload.prepNotice) == "table" and earlyPrep and earlyPrep.AcceptRemotePrepNotice then
        earlyPrep:AcceptRemotePrepNotice(sender, payload.sessionId, payload.profileId, payload.prepNotice)
    end
    if earlyPrep and earlyPrep.Notify then
        earlyPrep:Notify("session_reannounce")
    end

    self.state.heartbeat = self.state.heartbeat or {}
    local hb = self.state.heartbeat
    if self._RememberCoordinatorKeepalive then
        self:_RememberCoordinatorKeepalive(
            self.state.coordinator,
            self:_CoordinatorKeepaliveBaseline(oldSid, payload.sessionId, oldCoord, self.state.coordinator)
        )
    else
        hb.lastCoordMessageAt = self:_Now()
        hb.missedHeartbeats = 0
    end
    hb.lastTakeoverRound = nil

    self:EnsureHeartbeatMonitor("HandleSessionReannounce")

    -- If coordinator/epoch changed, allow re-sending status and refresh request targets
    if not self:_SamePlayer(oldCoord, self.state.coordinator) or oldEpoch ~= self.state.coordEpoch then
        self.state._sentJoinStatusForSessionId = nil

        if self._RefreshOutstandingRequestTargets then
            self:_RefreshOutstandingRequestTargets()
        end
    end

    -- Reply after jitter (only if not coordinator)
    if not self.state.isCoordinator then
        local sid = self.state.sessionId
        self:RunWithJitter(self.cfg.memberReplyJitterMsMin, self.cfg.memberReplyJitterMsMax, function ()
            if not self.state.active or self.state.sessionId ~= sid then return end
            self:SendJoinStatus()            
        end)
    end

    self:TouchPeer(sender, { inGroup = true })
end

-- Function Handle SES_HEARTBEAT (keepalive)
-- @param sender string "Name-Realm" of sender
-- @param payload table SES_HEARTBEAT payload
-- @return nil
function Sync:HandleSessionHeartbeat(sender, payload)
    if type(payload) ~= "table" then return end
    if type(payload.sessionId) ~= "string" or payload.sessionId == "" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.coordinator) ~= "string" or payload.coordinator == "" then return end
    if type(payload.coordEpoch) ~= "number" then return end

    -- Anti-spoof: sender must be the coordinator they claim
    if not self:_SamePlayer(sender, payload.coordinator) then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Rejecting heartbeat: sender=%s != coordinator=%s (anti-spoof)",
                tostring(sender), tostring(payload.coordinator))
        end
        return
    end
    -- A coordinator this client already removed must not refresh the takeover
    -- timer or reapply its descriptor. A later re-grant clears that revocation.
    if self._RevokedRouteBlocksIncomingSession and self:_RevokedRouteBlocksIncomingSession(payload) then
        return
    end

    -- Epoch gating:
    -- - If different sessionId, accept only if strictly newer epoch
    -- - If same sessionId (or we have none), accept if not older.
    if self.state.active and self.state.sessionId and payload.sessionId ~= self.state.sessionId then
        if not self:IsNewerEpoch(payload.coordEpoch, payload.coordinator) then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Rejecting heartbeat: epoch not newer (sessionId changed, incomingEpoch=%s, currentEpoch=%s)",
                    tostring(payload.coordEpoch), tostring(self.state.coordEpoch))
            end
            return
        end
    else
        if not self:IsControlMessageAllowed(payload, sender) then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Rejecting heartbeat: epoch gating failed (incomingEpoch=%s, currentEpoch=%s)",
                    tostring(payload.coordEpoch), tostring(self.state.coordEpoch))
            end
            return
        end
    end
    if self._IncomingSameProfileHistoryRevoked and self:_IncomingSameProfileHistoryRevoked(payload) then
        return
    end
    if self._UnprovenCatchUpBlocksNewSession and self:_UnprovenCatchUpBlocksNewSession(payload) then
        return
    end
    if self._FailedCatchUpBlocks and self:_FailedCatchUpBlocks(payload.coordinator, payload.profileId) then
        return
    end

    local wasCoordinator = (self.state.isCoordinator == true)
    local oldSid = self.state.sessionId

    local oldCoord = self.state.coordinator
    local oldEpoch = self.state.coordEpoch

    if oldSid and oldSid ~= payload.sessionId then
        if self._RememberUnprovenCatchUpRelease then
            self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
        end
        self:_ResetSessionState("session_changed")
    elseif self._ClearRevocationForIncomingScope then
        self:_ClearRevocationForIncomingScope(payload.sessionId, payload.profileId)
    end

    if type(payload.safeMode) == "table" then
        self:_ApplySessionSafeModeFromPayload(payload.safeMode, "SES_HEARTBEAT")
    end

    -- Epoch gating won't prevent an older heartbeat with the same coordEpoch from arriving after a newer one and overwriting authorMax with smaller values.
    -- This would get fixed next heartbeat, but proactively we can prevent it by also storing last seen sentAt and ignoring older heartbeats
    self.state.heartbeat = self.state.heartbeat or {}
    local hb = self.state.heartbeat
    local sameStream =
        (oldSid == payload.sessionId)
        and (oldEpoch == payload.coordEpoch)
        and self:_SamePlayer(oldCoord, payload.coordinator)
    if type(payload.sentAt) == "number" then
        local last = tonumber(hb.lastHeartbeatSentAt)
        if sameStream and last and payload.sentAt < last then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Rejecting heartbeat: older sentAt (sentAt=%s < lastSentAt=%s)",
                    tostring(payload.sentAt), tostring(last))
            end
            return
        end
        hb.lastHeartbeatSentAt = payload.sentAt
    else
        if not sameStream then
            hb.lastHeartbeatSentAt = nil
        end
    end

    if not sameStream then
        if SF.Debug then
            SF.Debug:Info("SYNC", "Heartbeat caused session/coordinator/epoch change (oldSid=%s->%s, oldCoord=%s->%s, oldEpoch=%s->%s)",
                tostring(oldSid), tostring(payload.sessionId), tostring(oldCoord), tostring(payload.coordinator),
                tostring(oldEpoch), tostring(payload.coordEpoch))
        end
    end

    -- Metrics: increment heartbeat received counter (after all validation passed)
    self:_MInc("sync.heartbeat.recv", 1)

    -- Apply session descriptor
    -- We want to keep this lightweight, so we will not touch handshake bookkeeping
    self.state.active   = true
    self.state.sessionId = payload.sessionId
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
    end
    self.state.profileId = payload.profileId
    self.state.coordinator = payload.coordinator
    self.state.coordEpoch = payload.coordEpoch
    self.state.isCoordinator = self:_SamePlayer(payload.coordinator, self:_SelfId())
    if self._NoteAdvertisedCoordinator then
        self:_NoteAdvertisedCoordinator(payload.coordinator)
    end
    if not sameStream then
        self.state._sessionDescriptorAt = self:_Now()
        self:_PersistSessionState("HandleSessionHeartbeat")
    end

    if wasCoordinator and not self.state.isCoordinator then
        self:StopHeartbeatSender("lost coordinator via SES_HEARTBEAT")
    else
        if self.BackfillAutomaticBisOnPromotion then
            self:BackfillAutomaticBisOnPromotion(wasCoordinator, "HandleSessionHeartbeat")
        end
        if self._OnBecameConsumablesCoordinator then
            self:_OnBecameConsumablesCoordinator(wasCoordinator, "HandleSessionHeartbeat")
        end
    end

    -- Keep helper list + authorMax current. Helper-only changes must retarget
    -- outstanding requests even when session, coordinator, and epoch are unchanged.
    if type(payload.helpers) == "table" then
        if self.ApplyAdvertisedHelpers then
            self:ApplyAdvertisedHelpers(payload.helpers, "heartbeat")
        else
            self.state.helpers = payload.helpers
        end
    end
    if type(payload.authorMax) == "table" then
        -- Exact-key max only: retain local NEW_LOG progress and previously
        -- advertised raw spellings without alias-stamping historical maxima.
        if self._MergeAuthorMaxFrontier then
            self:_MergeAuthorMaxFrontier(payload.authorMax)
        else
            self.state.authorMax = self.state.authorMax or {}
            for author, remoteMax in pairs(payload.authorMax) do
                if type(author) == "string" and type(remoteMax) == "number" then
                    local localMax = tonumber(self.state.authorMax[author]) or 0
                    self.state.authorMax[author] = math.max(localMax, remoteMax)
                end
            end
        end
    end
    if type(payload.authorWindowSummary) == "table" then
        self.state.authorWindowSummary = payload.authorWindowSummary
    end
    if self._RememberAdvertisedRCConfigGeneration then
        self:_RememberAdvertisedRCConfigGeneration(payload)
    end
    if self._ApplyAdvertisedRCConfig then
        self:_ApplyAdvertisedRCConfig(payload)
    end
    if self._ConsiderConsumablesCatchUp then
        self:_ConsiderConsumablesCatchUp(payload)
    end

    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.AcceptRemotePrepNotice then
        earlyPrep:AcceptRemotePrepNotice(sender, payload.sessionId, payload.profileId, payload.prepNotice)
    end
    if earlyPrep and earlyPrep.Notify then
        earlyPrep:Notify("heartbeat")
    end

    -- Heartbeat bookkeeping. An unproven catch-up coordinator does not extend
    -- the takeover clock after the descriptor that adopted them.
    self.state.heartbeat = self.state.heartbeat or {}
    local hb = self.state.heartbeat
    if self._RememberCoordinatorKeepalive then
        self:_RememberCoordinatorKeepalive(
            self.state.coordinator,
            self:_CoordinatorKeepaliveBaseline(oldSid, payload.sessionId, oldCoord, self.state.coordinator)
        )
    else
        hb.lastHeartbeatAt = self:_Now()
        hb.lastCoordMessageAt = self:_Now()
        hb.missedHeartbeats = 0
    end

    self:EnsureHeartbeatMonitor("HandleSessionHeartbeat")
    self:EnsureRepairConvergence("HandleSessionHeartbeat")

    -- If coordinator/epoch/session changed, allow a re-evaluation
    if (not self:_SamePlayer(oldCoord, self.state.coordinator))
        or (oldEpoch ~= self.state.coordEpoch)
        or (oldSid ~= self.state.sessionId)
    then
        if self._ExpediteNoRouteSynchronization then
            local routes = self._CurrentAuthorizedRoutingTargets and self:_CurrentAuthorizedRoutingTargets() or nil
            if type(routes) == "table" and #routes > 0 then
                self:_ExpediteNoRouteSynchronization("heartbeat_descriptor")
            end
        end
        -- Let join-status happen again if needed
        self.state._sentJoinStatusForSessionId = nil
        self.state._sentJoinStatusType = nil

        -- If you had an in-flight profile request, allow a new attempt with updated target
        self.state._profileReqInFlight = nil

        if self._RefreshOutstandingRequestTargets then
            self:_RefreshOutstandingRequestTargets()
        end
    end

    self:TouchPeer(sender, { inGroup = true })

    if not self.state.isCoordinator and payload.integrityHint == "mutation" then
        local advertisedRanges = self:_IntegrityRangesFromAdvertisement(payload, sender)
        if #advertisedRanges > 0 then
            self:QueueRepairRanges(self.state.profileId, advertisedRanges, {
                mode = "integrity",
                reason = payload.mutationReason or "heartbeat-mutation",
                preferredTarget = sender,
                expedite = true,
            })
        end
    end

    -- Catch-up logic:
    if not self.state.isCoordinator then
        local now = self:_Now()
        local cooldown = tonumber(self.cfg.catchupOnHeartbeatCooldownSec) or 10

        if (not hb.lastCatchupAt) or ((now - hb.lastCatchupAt) >= cooldown) then
            hb.lastCatchupAt = now

            -- If we don't have the profile, bootstrap it
            local profile = self:FindLocalProfileById(self.state.profileId)
            if not profile then
                self:RequestProfileSnapshot("heartbeat")
                return
            end

            -- If we have the profile, request missing logs (if any)
            local localContig = self:ComputeContigAuthorMax(self.state.profileId)   -- Bug: Don't we have our Authormax values saved? recalculating our Authormax maps every 30 seconds seems intense
            local remoteMax = self.state.authorMax or {}
            local localRawMax = self:ComputeAuthorMax(self.state.profileId)
            local missing = self:ComputeMissingLogRequests(localContig, remoteMax, localRawMax)
            self:_AttachExactWindowEvidence(missing, self.state.authorWindowSummary or {})
            local integrityRanges = self:ComputeWindowMismatchRequests(
                self.state.profileId,
                self.state.authorWindowSummary or {},
                localContig
            )

            -- Filter out ranges already covered by outstanding requests
            local filtered = {}
            for _, r in ipairs(missing or {}) do
                if type(r) == "table" then
                    local a = r.author
                    local f = r.fromCounter
                    local t = r.toCounter
                    if type(a) == "string" and type(f) == "number" and type(t) == "number" then
                        if r.exactAuthor then
                            r.preferredTarget = r.preferredTarget or sender
                        end
                        self:_UpgradeOutstandingLogRangeEvidence(self.state.profileId, a, f, t, r)
                        if not self:_HasOutstandingLogRangeRequest(self.state.profileId, a, f, t, r.exactAuthor == true) then
                            table.insert(filtered, r)
                        end
                    end
                end
            end

            if #filtered > 0 then
                self:QueueRepairRanges(self.state.profileId, filtered, {
                    mode = "missing",
                    reason = "heartbeat-catchup",
                })
            end
            if integrityRanges and #integrityRanges > 0 then
                self:QueueRepairRanges(self.state.profileId, integrityRanges, {
                    mode = "integrity",
                    reason = "heartbeat-integrity",
                    preferredTarget = sender,
                })
            end

            if self._CatchUpRCConfigIfNeeded then
                self:_CatchUpRCConfigIfNeeded(profile, "heartbeat-rc-config")
            end

            -- Nothing missing against this heartbeat: saved records may go in.
            if #(missing or {}) == 0 and #(integrityRanges or {}) == 0
                and type(payload.authorMax) == "table" and self.ReplayHeldWhenCurrent
            then
                self:ReplayHeldWhenCurrent(self.state.profileId)
            end
        end
    end
end

-- Function Handle COORD_TAKEOVER (Sequence 4): update coordinator if coordEpoch is newer.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, profileId, coordEpoch, coordinator}
-- @return nil
function Sync:HandleCoordinatorTakeover(sender, payload)
    if type(payload) ~= "table" then return end
    if type(payload.sessionId) ~= "string" or payload.sessionId == "" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.coordinator) ~= "string" or payload.coordinator == "" then return end
    if type(payload.coordEpoch) ~= "number" then return end

    -- Anti-spoof: sender must equal the coordinator they claim to be
    if not self:_SamePlayer(sender, payload.coordinator) then
        return
    end
    if self._RevokedRouteBlocksIncomingSession and self:_RevokedRouteBlocksIncomingSession(payload) then
        return
    end

    -- If we're in a different active session, only accept if epoch is strictly newer
    if self.state.active and self.state.sessionId and payload.sessionId ~= self.state.sessionId then
        if not self:IsNewerEpoch(payload.coordEpoch, payload.coordinator) then
            return
        end
    end

    -- Ignore older epochs (same-session or takeover races)
    if not self:IsControlMessageAllowed(payload, sender) then
        return
    end
    if self._IncomingSameProfileHistoryRevoked and self:_IncomingSameProfileHistoryRevoked(payload) then
        return
    end
    if self._UnprovenCatchUpBlocksNewSession and self:_UnprovenCatchUpBlocksNewSession(payload) then
        return
    end
    if self._FailedCatchUpBlocks and self:_FailedCatchUpBlocks(payload.coordinator, payload.profileId) then
        return
    end

    local wasCoordinator = (self.state.isCoordinator == true)

    local oldSid = self.state.sessionId
    local oldCoord = self.state.coordinator
    local oldEpoch = self.state.coordEpoch
    -- A different session clears catch-up inside the scope reset. Record the
    -- unproven coordinator first, or that reset hides the failure and a later
    -- higher epoch can adopt them again.
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
    end
    if self._ClearRevocationForIncomingScope then
        self:_ClearRevocationForIncomingScope(payload.sessionId, payload.profileId)
    end

    self.state.active = true
    self.state.sessionId = payload.sessionId
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(oldCoord, payload.coordinator)
    end
    self.state.profileId = payload.profileId
    self.state.coordinator = payload.coordinator
    self.state.coordEpoch = payload.coordEpoch
    self.state.isCoordinator = self:_SamePlayer(payload.coordinator, self:_SelfId())
    if self._NoteAdvertisedCoordinator then
        self:_NoteAdvertisedCoordinator(payload.coordinator)
    end

    if wasCoordinator and not self.state.isCoordinator then
        self:StopHeartbeatSender("lost coordinator via COORD_TAKEOVER")
        local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
        if earlyPrep and earlyPrep.Notify then
            earlyPrep:Notify("coordinator_lost")
        end
    else
        if self.BackfillAutomaticBisOnPromotion then
            self:BackfillAutomaticBisOnPromotion(wasCoordinator, "HandleCoordinatorTakeover")
        end
        if self._OnBecameConsumablesCoordinator then
            self:_OnBecameConsumablesCoordinator(wasCoordinator, "HandleCoordinatorTakeover")
        end
    end

    -- Allow re-sending join status to the new coordinator
    self.state._sentJoinStatusForSessionId = nil

    self.state.heartbeat = self.state.heartbeat or {}
    local hb = self.state.heartbeat
    if self._RememberCoordinatorKeepalive then
        self:_RememberCoordinatorKeepalive(
            self.state.coordinator,
            self:_CoordinatorKeepaliveBaseline(oldSid, payload.sessionId, oldCoord, self.state.coordinator)
        )
    else
        hb.lastCoordMessageAt = self:_Now()
        hb.missedHeartbeats = 0
    end
    hb.lastTakeoverRound = nil

    self:EnsureHeartbeatMonitor("HandleSessionStart")

    -- Refresh outstanding request targets so retries can reach the new coordinator
    if self._RefreshOutstandingRequestTargets then
        self:_RefreshOutstandingRequestTargets()
    end
    if self._ExpediteNoRouteSynchronization then
        local routes = self._CurrentAuthorizedRoutingTargets and self:_CurrentAuthorizedRoutingTargets() or nil
        if type(routes) == "table" and #routes > 0 then
            self:_ExpediteNoRouteSynchronization("coordinator_takeover")
        end
    end

    -- As a member, re-announce status after jitter so the new coordinator learns about us
    if self.state.active and not self.state.isCoordinator then
        local sid = self.state.sessionId
        self:RunWithJitter(self.cfg.memberReplyJitterMsMin, self.cfg.memberReplyJitterMsMax, function()
            if not self.state.active or self.state.sessionId ~= sid then return end
            self:SendJoinStatus()
        end)
    end

    self:TouchPeer(sender, { inGroup = true })
end

function Sync:_HandlePeerIntegrityAdvertisement(sender, payload)
    if not self.state.active or not self.state.isCoordinator then return end
    if type(payload) ~= "table" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if payload.profileId ~= self.state.profileId then return end
    if payload.integrityHint ~= "mutation" then return end
    if not self:IsSenderAuthorized(payload.profileId, sender) then return end

    local ranges = self:_IntegrityRangesFromAdvertisement(payload, sender)
    if #ranges > 0 then
        self:QueueRepairRanges(payload.profileId, ranges, {
            mode = "integrity",
            reason = payload.mutationReason or "peer-mutation",
            preferredTarget = sender,
            expedite = true,
        })
    end
end

-- Function Handle HAVE_PROFILE as a helper/coordinator: record that peer has profile.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId}
-- @return nil
function Sync:HandleHaveProfile(sender, payload)
    self:_RecordHandshakeReply(sender, payload, "HAVE_PROFILE")
    self:_HandlePeerIntegrityAdvertisement(sender, payload)
    if self._ConsiderJoinAcceptedRCConfig then
        self:_ConsiderJoinAcceptedRCConfig(sender, payload)
    end
    -- New coordinators learn richer Tuesday history from joining peers before
    -- verifying potentially overlapping Guild Bank deposits.
    if self._NotePeerConsumablesHistory then
        self:_NotePeerConsumablesHistory(sender, payload)
    end
end

-- Function Handle NEED_PROFILE as a helper/coordinator: respond with PROFILE_SNAPSHOT (bulk).
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId}
-- @return nil
function Sync:HandleNeedProfile(sender, payload)
    if type(payload) ~= "table" then return end
    local ok, err = self:ValidateSessionPayload(payload)
    if not ok then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: validation failed (sender=%s, err=%s)",
                tostring(sender), tostring(err))
        end
        return
    end

    self:_RecordHandshakeReply(sender, payload, "NEED_PROFILE")
    self:_HandlePeerIntegrityAdvertisement(sender, payload)

    -- Coordinator handshake visibility without forcing a data response
    if payload.statusOnly == true then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: statusOnly, not serving data (sender=%s)", tostring(sender))
        end
        return
    end

    if not self:IsBulkTransferAllowed() then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: safe mode blocks bulk transfer (sender=%s)", tostring(sender))
        end
        return false, "safe mode (bulk disabled)"
    end

    -- Serve eligibility: coordinator or helper, or an authorized admin serving
    -- the session coordinator for consumables history recovery (writer offline).
    if not self.state.active then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: no active session (sender=%s)", tostring(sender))
        end
        return
    end
    local selfId = self:_SelfId()
    local canServe = self.state.isCoordinator or self:IsSelfHelper()
    if not canServe then
        local requesterIsCoordinator = type(self.state.coordinator) == "string"
            and self:_SamePlayer(sender, self.state.coordinator)
        if requesterIsCoordinator and self:IsSenderAuthorized(self.state.profileId, selfId) then
            canServe = true
        end
    end
    if not canServe then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: not coordinator/helper/recovery-admin (sender=%s)", tostring(sender))
        end
        return
    end
    
    -- Verify we're still authorized for this profile (Issue #9 fix).
    -- Cached coordinator/helper role is not an authorization grant.
    if not self:IsSenderAuthorized(self.state.profileId, selfId) then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Not authorized to serve profile (no longer admin)")
        end
        return
    end

    -- Safety: only send to group members (prevents random whisper abuse)
    self:UpdatePeersFromRoster()
    local peer = self:GetPeer(sender)
    if not peer or not peer.inGroup then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedProfile: sender not in group (sender=%s)", tostring(sender))
        end
        return
    end

    local serveRole = self.state.isCoordinator and "coordinator"
        or (self:IsSelfHelper() and "helper" or "authorized-admin")
    if not self:_ProfileSnapshotServeAllowed(sender) then
        return
    end
    self:_NoteProfileSnapshotServe(sender)
    if SF.Debug then
        SF.Debug:Info("SYNC", "Serving profile snapshot as %s to %s", serveRole, tostring(sender))
    end

    local built = self:_CachedProfileSnapshot(self.state.profileId)
    if not built then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Cannot send PROFILE_SNAPSHOT to %s: no local profile %s.",
                tostring(sender), tostring(self.state.profileId))
        end
        return
    end
    -- Copy the top-level envelope so per-sender requestId does not mutate the cache.
    local snapPayload = {}
    for k, v in pairs(built) do
        snapPayload[k] = v
    end

    if type(payload.requestId) == "string" and payload.requestId ~= "" then
        snapPayload.requestId = payload.requestId
    end

    local enc = nil
    if SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding then
        enc = SF.SyncProtocol.PickBestBulkEncoding(payload and payload.supportsEnc)
    end

    -- Small jitter in case multiple people need it at once
    self:RunWithJitter(0, 250, function()
        if not self.state.active then return end
        -- Revalidate the same serve eligibility as the outer handler, including
        -- authorized non-helper admins serving the session coordinator.
        local stillSelf = self:_SelfId()
        local stillCanServe = self.state.isCoordinator or self:IsSelfHelper()
        if not stillCanServe then
            local requesterIsCoordinator = type(self.state.coordinator) == "string"
                and self:_SamePlayer(sender, self.state.coordinator)
            if requesterIsCoordinator and self:IsSenderAuthorized(self.state.profileId, stillSelf) then
                stillCanServe = true
            end
        end
        if not stillCanServe then return end
        if not self:IsSenderAuthorized(self.state.profileId, stillSelf) then return end
        if not SF.LootHelperComm then return end

        if enc then
            SF.LootHelperComm:Send(
                "BULK",
                self.MSG.PROFILE_SNAPSHOT,
                snapPayload,
                "WHISPER",
                sender,
                "BULK",
                { enc = enc }
            )
        else
            SF.LootHelperComm:Send(
                "BULK",
                self.MSG.PROFILE_SNAPSHOT,
                snapPayload,
                "WHISPER",
                sender,
                "BULK"
            )
        end
    end)
end

-- Function Handle NEED_LOGS as a helper/coordinator: record that peer needs logs.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId}
-- @return nil
function Sync:HandleNeedLogs(sender, payload)
    if type(payload) ~= "table" then return end
    local ok, err = self:ValidateSessionPayload(payload)
    if not ok then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: validation failed (sender=%s, err=%s)",
                tostring(sender), tostring(err))
        end
        return
    end

    self:_RecordHandshakeReply(sender, payload, "NEED_LOGS")
    self:_HandlePeerIntegrityAdvertisement(sender, payload)

    -- Coordinator handshake visibility without forcing a data response.
    -- Join-status NEED_LOGS still carries accepted RC metadata; log-complete
    -- HAVE_PROFILE is not required before adopting a newer accepted generation.
    if payload.statusOnly == true then
        if self._ConsiderJoinAcceptedRCConfig then
            self:_ConsiderJoinAcceptedRCConfig(sender, payload)
        end
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: statusOnly, not serving data (sender=%s)", tostring(sender))
        end
        return
    end

    if not self:IsBulkTransferAllowed() then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: safe mode blocks bulk transfer (sender=%s)", tostring(sender))
        end
        return false, "safe mode (bulk disabled)"
    end

    -- Serve eligibility: coordinator, helper, or an admin asked for a missed grant.
    if not self.state.active then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: no active session (sender=%s)", tostring(sender))
        end
        return
    end
    local grantServe = self._CanServeAdminGrantRequest and self:_CanServeAdminGrantRequest(payload)
    local bulkServe = (self.state.isCoordinator or self:IsSelfHelper()) and true or false
    if not (bulkServe or grantServe) then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: not coordinator/helper (sender=%s)", tostring(sender))
        end
        return
    end
    -- Cached helper/coordinator role must not keep serving after admin revocation.
    if not self:IsSenderAuthorized(self.state.profileId, self:_SelfId()) then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "HandleNeedLogs: not authorized to serve logs (no longer admin, sender=%s)",
                tostring(sender))
        end
        return
    end

    -- Safety: only send to group members
    self:UpdatePeersFromRoster()
    local peer = self:GetPeer(sender)
    if not peer or not peer.inGroup then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleNeedLogs: sender not in group (sender=%s)", tostring(sender))
        end
        return
    end

    local profile = self:FindLocalProfileById(self.state.profileId)
    if not profile then return end

    -- Non-helpers answer a coordinator-grant request with that one row.
    -- They do not scan or return the caller's missing ranges.
    if not bulkServe then
        local member = payload.adminGrantMember
        if not (self._AdminGrantServeAllowed and self:_AdminGrantServeAllowed(sender, member)) then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "HandleNeedLogs: grant reply already served to %s", tostring(sender))
            end
            return
        end
        -- HandleAuthLogs checks these fields against the request before it
        -- accepts an out-of-range grant row. Echo the requested range.
        local reqRange = type(payload.missing) == "table" and payload.missing[1] or nil
        if type(reqRange) ~= "table"
            or type(reqRange.author) ~= "string" or reqRange.author == ""
            or type(reqRange.fromCounter) ~= "number"
            or type(reqRange.toCounter) ~= "number"
        then
            return
        end
        local out = {}
        if self._AppendAdminGrantEvidence then
            self:_AppendAdminGrantEvidence(out, profile, member)
        end
        local grant = out[1]
        if type(grant) ~= "table" then
            if self._NoteAdminGrantMiss then
                self:_NoteAdminGrantMiss(sender, member)
            end
            return
        end
        if not SF.LootHelperComm then return end
        if self._NoteAdminGrantServe then
            self:_NoteAdminGrantServe(sender, member)
        end
        local resp = {
            sessionId   = self.state.sessionId,
            profileId   = self.state.profileId,
            author      = reqRange.author,
            fromCounter = reqRange.fromCounter,
            toCounter   = reqRange.toCounter,
            logs        = out,
        }
        if type(payload.requestId) == "string" and payload.requestId ~= "" then
            resp.requestId = payload.requestId
        end
        local grantEnc = nil
        if SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding then
            grantEnc = SF.SyncProtocol.PickBestBulkEncoding(payload.supportsEnc)
        end
        if grantEnc then
            SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK", { enc = grantEnc })
        else
            SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK")
        end
        return
    end

    if type(payload.missing) ~= "table" then return end

    local serveRole = self.state.isCoordinator and "coordinator" or "helper"
    if SF.Debug then
        local rangesCount = #payload.missing
        SF.Debug:Info("SYNC", "Serving missing logs as %s to %s (rangesRequested=%d)",
            tostring(serveRole), tostring(sender), rangesCount)
    end

    local maxRanges = tonumber(self.cfg.maxMissingRangesPerNeedLogs or self.cfg.maxMissingRangesPerNeededLogs) or 8
    local spacingSec = (tonumber(self.cfg.needLogsSendSpacingMs) or 75) / 1000

    local enc = nil
    if SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding then
        enc = SF.SyncProtocol.PickBestBulkEncoding(payload.supportsEnc)
    end

    -- One correlated grant scan for the whole packet. Each range reuses the row.
    -- An arbitrary adminGrantMember never walks history.
    local grantEvidence = nil
    if self._AdminGrantEvidenceForRequest then
        grantEvidence = self:_AdminGrantEvidenceForRequest(sender, profile, payload)
    end

    for i, req in ipairs(payload.missing) do
        if i > maxRanges then break end

        if type(req) == "table"
            and type(req.author) == "string"
            and type(req.fromCounter) == "number"
            and type(req.toCounter) == "number"
        then
            local author = req.author
            local fromC = math.max(1, math.floor(req.fromCounter))
            local toC   = math.max(fromC, math.floor(req.toCounter))
            local exactAuthor = req.exactAuthor == true or payload.exactAuthor == true or payload.integrityRepair == true
            local delay = (i - 1) * spacingSec

            self:RunAfter(delay, function()
                if not self.state.active then return end
                if not (self.state.isCoordinator or self:IsSelfHelper()) then return end
                if not self:IsSenderAuthorized(self.state.profileId, self:_SelfId()) then return end
                if not SF.LootHelperComm then return end

                -- Build inside callback to spread CPU cost too
                local out, matches = {}, {}
                for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
                    local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
                    local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
                    c = tonumber(c)
                    -- A history repeats a few authors; compare each name once.
                    local authorMatches = a ~= nil and matches[a]
                    if a ~= nil and authorMatches == nil then
                        authorMatches = self:_AuthorMatchesRepairRequest(a, author, exactAuthor) and true or false
                        matches[a] = authorMatches
                    end
                    if authorMatches and c and c >= fromC and c <= toC then
                        if log and log.ToTable then
                            table.insert(out, log:ToTable())
                        elseif type(log) == "table" then
                            table.insert(out, log)
                        end
                    end
                end

                if self._AttachAdminGrantEvidence then
                    self:_AttachAdminGrantEvidence(out, grantEvidence)
                end

                local resp = {
                    sessionId   = self.state.sessionId,
                    profileId   = self.state.profileId,
                    author      = author,
                    fromCounter = fromC,
                    toCounter   = toC,
                    logs        = out,
                }

                if type(payload.requestId) == "string" and payload.requestId ~= "" then
                    resp.requestId = payload.requestId
                end

                if enc then
                    SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK", { enc = enc })
                else
                    SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK")
                end
            end)
        end
    end
end

-- Function Handle LOG_REQ as a helper/admin: respond with AUTH_LOGS (bulk).
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId, author, fromCounter, toCounter?}
-- @return nil
function Sync:HandleLogRequest(sender, payload)

    if not self:IsBulkTransferAllowed() then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleLogRequest: safe mode blocks bulk transfer (sender=%s)", tostring(sender))
        end
        return false, "safe mode (bulk disabled)"
    end
    
    if type(payload) ~= "table" then return end
    if type(payload.sessionId) ~= "string" or payload.sessionId == "" then return end
    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.requestId) ~= "string" or payload.requestId == "" then return end
    if type(payload.author) ~= "string" or payload.author == "" then return end
    if type(payload.fromCounter) ~= "number" then return end
    local toCounter = payload.toCounter
    if toCounter ~= nil and type(toCounter) ~= "number" then return end

    -- Only send logs to admins. Members will use the Need Logs workflow.
    if not self:IsSenderAuthorized(payload.profileId, sender) then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleLogRequest: sender not authorized (sender=%s, profileId=%s)",
                tostring(sender), tostring(payload.profileId))
        end
        self:_DebugDiagOnce("log_req_unauthorized", sender,
            ("Ignoring LOG_REQ from %s for profile %s: not an admin."):format(tostring(sender), tostring(payload.profileId)))
        return
    end
    -- The responder must still be an admin. Requester authorization is not enough.
    if not self:IsSenderAuthorized(payload.profileId, self:_SelfId()) then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "HandleLogRequest: responder no longer authorized (self=%s, profileId=%s)",
                tostring(self:_SelfId()), tostring(payload.profileId))
        end
        return
    end

    local profile = self:FindLocalProfileById(payload.profileId)
    if not profile then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "HandleLogRequest: profile not found (sender=%s, profileId=%s)",
                tostring(sender), tostring(payload.profileId))
        end
        return
    end

    local fromC = math.max(1, math.floor(payload.fromCounter))
    local toC = (toCounter and math.floor(toCounter)) or fromC
    local exactAuthor = payload.exactAuthor == true or payload.integrityRepair == true

    if SF.Debug then
        SF.Debug:Info("SYNC", "Serving logs for %s [%d-%d] to %s",
            tostring(payload.author), fromC, toC, tostring(sender))
    end

    local out, matches = {}, {}
    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        local author = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        local counter = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
        counter = tonumber(counter)
        -- A history repeats a few authors; compare each name once.
        local authorMatches = author ~= nil and matches[author]
        if author ~= nil and authorMatches == nil then
            authorMatches = self:_AuthorMatchesRepairRequest(author, payload.author, exactAuthor) and true or false
            matches[author] = authorMatches
        end
        if authorMatches and counter and counter >= fromC and counter <= toC then
            if log and log.ToTable then
                table.insert(out, log:ToTable())
            elseif type(log) == "table" then
                table.insert(out, log)
            end
        end
    end

    if self._AdminGrantEvidenceForRequest and self._AttachAdminGrantEvidence then
        self:_AttachAdminGrantEvidence(out, self:_AdminGrantEvidenceForRequest(sender, profile, payload))
    end

    local resp = {
        sessionId   = payload.sessionId,
        profileId   = payload.profileId,
        adminSyncId = payload.adminSyncId,
        requestId   = payload.requestId,
        author      = payload.author,
        fromCounter = fromC,
        toCounter   = toC,
        logs        = out,
    }

    if SF.SyncProtocol and SF.SyncProtocol.PickBestBulkEncoding and SF.LootHelperComm then
        local enc = SF.SyncProtocol.PickBestBulkEncoding(payload.supportsEnc)
        SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK", { enc = enc })
    elseif SF.LootHelperComm then
        SF.LootHelperComm:Send("BULK", self.MSG.AUTH_LOGS, resp, "WHISPER", sender, "BULK")
    end
end

-- Function Handle SAFE_MODE_REQ as coordinator: enable/disable safe mode for session.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, profileId, enabled, reason}
-- @return nil
function Sync:HandleSafeModeRequest(sender, payload)
    if not (self.state and self.state.active and self.state.isCoordinator) then return end
    if type(payload) ~= "table" then return end

    local ok = self:ValidateSessionPayload(payload)
    if not ok then return end

    if not self:IsSenderAuthorized(self.state.profileId, sender) then
        return
    end

    self:SetSessionSafeModeEnabled(payload.enabled == true, payload.reason or "requested", sender)
end

-- Function Handle SAFE_MODE_SET as member: apply safe mode state from coordinator.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, profileId, coordinator, coordEpoch, safeMode={enabled, setBy, reason}}
-- @return nil
function Sync:HandleSafeModeSet(sender, payload)
    if type(payload) ~= "table" then return end

    local ok = self:ValidateSessionPayload(payload)
    if not ok then return end
    
    if type(payload.coordinator) ~= "string" or payload.coordinator == "" then return end
    if type(payload.coordEpoch) ~= "number" then return end

    -- Anti-spoof: must come from coordinator
    if not self:_SamePlayer(sender, payload.coordinator) then return end
    if self._IgnoreRevokedCoordinatorControl and self:_IgnoreRevokedCoordinatorControl(sender, payload.coordinator) then
        return
    end

    -- Epoch gating
    if not self:IsControlMessageAllowed(payload, sender) then return end

    local safeModeChanged = self:_ApplySessionSafeModeFromPayload(payload.safeMode, "SAFE_MODE_SET")

    if safeModeChanged and SF.PrintInfo and type(payload.safeMode) == "table" then
        local e = payload.safeMode.enabled == true
        SF:PrintInfo(("Session safe mode %s (set by %s)."):format(
            e and "ENABLED" or "DISABLED",
            tostring(payload.safeMode.setBy or payload.coordinator)))
    end
end

-- Function Record a handshake reply from a peer during the handshake collection window.
-- @param sender string "Name-Realm" of sender
-- @param payload table Handshake reply payload
-- @param status string "HAVE_PROFILE"|"NEED_PROFILE"|"NEED_LOGS"
-- @return nil
function Sync:_RecordHandshakeReply(sender, payload, status)
    if not self.state.isCoordinator then return end

    local ok = self:ValidateSessionPayload(payload)
    if not ok then return end

    local peer = self:GetPeer(sender)
    peer.joinStatus = status
    peer.joinReportedAt = self:_Now()

    self:SetPeerSyncState(sender, status, "handshake")

    if type(payload) == "table" then
        peer.supportedMin = payload.supportedMin
        peer.supportedMax = payload.supportedMax
        peer.addonVersion = payload.addonVersion
        peer.localAuthorMax = payload.localAuthorMax
        peer.missing = payload.missing
        if self._NoteConsumablesCapability then
            self:_NoteConsumablesCapability(sender, payload)
        end
    end

    -- Track in handshake table too
    if self.state.handshake and self.state.handshake.replies then
        self.state.handshake.replies[sender] = status
    end
end

local function CopyRCConfigFromPayload(src)
    if type(src) ~= "table" then
        return nil
    end
    return {
        recordAwards = src.recordAwards,
        recordAllAwardTypes = src.recordAllAwardTypes,
        allowedResponses = src.allowedResponses,
        bisResponses = src.bisResponses,
    }
end

-- Function Handle RC_CONFIG_REQ as coordinator: accept config-only RC settings
-- from an authorized admin, then broadcast RC_CONFIG_SET.
-- Extra payload keys (snapshot, meta, owner, logs) are ignored.
-- @param sender string "Name-Realm"
-- @param payload table {sessionId, profileId, rcLootCouncilIntegration}
-- @return nil
function Sync:HandleRCConfigRequest(sender, payload)
    if not (self.state and self.state.active and self.state.isCoordinator) then
        return
    end
    if type(payload) ~= "table" then
        return
    end
    local ok = self:ValidateSessionPayload(payload)
    if not ok then
        return
    end
    if self.IsRequesterInGroup and not self:IsRequesterInGroup(sender) then
        return
    end
    if payload.catchUp == true then
        -- Replay is not a proposal. Ordinary in-group peers may request the
        -- current accepted SET when a session descriptor omitted the blob.
        if self.PublishRCIntegrationConfig then
            self:PublishRCIntegrationConfig(self.state.profileId, { replay = true })
        end
        return
    end
    if not self:IsSenderAuthorized(self.state.profileId, sender) then
        return
    end
    local cfg = CopyRCConfigFromPayload(payload.rcLootCouncilIntegration)
    if not cfg then
        return
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if not profile or not profile.ApplyRCLootCouncilIntegrationConfig then
        return
    end
    local applied = profile:ApplyRCLootCouncilIntegrationConfig(cfg, {
        skipPermission = true,
        skipSync = true,
    })
    if not applied then
        return
    end
    if self.PublishRCIntegrationConfig then
        self:PublishRCIntegrationConfig(self.state.profileId)
    end
end

-- Function Handle RC_CONFIG_SET as a session member: apply coordinator-authored
-- RC configuration. Live `coordEpoch` admits the control message; accepted
-- generation is `rcConfigEpoch` (falling back to `coordEpoch` on older SET).
-- Older generations are ignored. Equal generations still apply when the
-- receiver is dirty/unpublished or the accepted blob differs, so a replay of
-- the coordinator's stored (epoch, seq) cannot leave a divergent blob.
-- @param sender string "Name-Realm"
-- @param payload table {sessionId, profileId, seq, rcLootCouncilIntegration, coordinator?, coordEpoch?, rcConfigEpoch?}
-- @return nil
function Sync:HandleRCConfigSet(sender, payload)
    if not (self.state and self.state.active) then
        return
    end
    if type(payload) ~= "table" then
        return
    end
    local ok = self:ValidateSessionPayload(payload)
    if not ok then
        return
    end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return
    end
    if not self:_SamePlayer(sender, self.state.coordinator) then
        return
    end
    if self._IgnoreRevokedCoordinatorControl and self:_IgnoreRevokedCoordinatorControl(sender, self.state.coordinator) then
        return
    end
    if type(payload.coordinator) == "string" and payload.coordinator ~= "" then
        if not self:_SamePlayer(sender, payload.coordinator) then
            return
        end
    end
    if not self:IsControlMessageAllowed(payload, sender) then
        return
    end
    local me = self._SelfId and self:_SelfId() or nil
    if me and self:_SamePlayer(sender, me) then
        return
    end
    local seq = tonumber(payload.seq)
    if not seq then
        return
    end
    seq = math.floor(seq)
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if not profile or not profile.ApplyRCLootCouncilIntegrationConfig then
        return
    end
    local current = tonumber(profile._rcConfigSeq) or 0
    local localEpoch = tonumber(profile._rcConfigEpoch) or 0
    local incomingEpoch = tonumber(payload.rcConfigEpoch)
    if incomingEpoch == nil then
        incomingEpoch = tonumber(payload.coordEpoch) or 0
    end
    local cfg = CopyRCConfigFromPayload(payload.rcLootCouncilIntegration)
    if not cfg then
        return
    end
    local LootProfile = SF.LootProfile
    local isNewer = true
    local isOlder = false
    if LootProfile and LootProfile.IsNewerRCConfigGeneration then
        isNewer = LootProfile.IsNewerRCConfigGeneration(incomingEpoch, seq, localEpoch, current)
        if LootProfile.IsOlderRCConfigGeneration then
            isOlder = LootProfile.IsOlderRCConfigGeneration(incomingEpoch, seq, localEpoch, current)
        end
    else
        isNewer = seq > current
        isOlder = seq < current
    end
    if isOlder then
        return
    end
    if not isNewer then
        local unpublished = profile._rcConfigDirty == true or type(profile._pendingRCLootCouncilIntegration) == "table"
        local accepted = profile.GetRCLootCouncilIntegrationConfig and profile:GetRCLootCouncilIntegrationConfig() or nil
        local same = LootProfile and LootProfile.RCLootCouncilIntegrationConfigsEqual
            and LootProfile.RCLootCouncilIntegrationConfigsEqual(accepted, cfg)
        if not unpublished and same then
            return
        end
    end
    local applied = profile:ApplyRCLootCouncilIntegrationConfig(cfg, {
        skipPermission = true,
        skipSync = true,
    })
    if not applied then
        return
    end
    profile._rcConfigSeq = seq
    profile._rcConfigEpoch = incomingEpoch
    profile._rcConfigDirty = nil
    profile._pendingRCLootCouncilIntegration = nil
    self.state.rcConfigSeq = seq
    self.state._rcConfigCatchUpInFlight = nil
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Applied RC_CONFIG_SET seq=%s from %s", tostring(seq), tostring(sender))
    end
end

local function ItemLevelPolicyFromPayload(payload)
    if type(payload) ~= "table" or payload.requireMinimumItemLevel == nil then
        return nil
    end
    return {
        requireMinimumItemLevel = payload.requireMinimumItemLevel and true or false,
        minimumItemLevel = payload.minimumItemLevel,
    }
end

-- Coordinator accepts an authorized admin's minimum item level and broadcasts it.
function Sync:HandleRaidCheckItemLevelRequest(sender, payload)
    if not (self.state and self.state.active and self.state.isCoordinator) then
        return
    end
    if type(payload) ~= "table" then
        return
    end
    local ok = self:ValidateSessionPayload(payload)
    if not ok then
        return
    end
    if self.IsRequesterInGroup and not self:IsRequesterInGroup(sender) then
        return
    end
    if not self:IsSenderAuthorized(self.state.profileId, sender) then
        return
    end
    local policy = ItemLevelPolicyFromPayload(payload)
    if not policy then
        return
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if not profile or not profile.ApplyRaidCheckItemLevelPolicy then
        return
    end
    local applied = profile:ApplyRaidCheckItemLevelPolicy(
        policy.requireMinimumItemLevel,
        policy.minimumItemLevel,
        { skipPermission = true }
    )
    if not applied then
        return
    end
    if self.PublishRaidCheckItemLevelPolicy then
        self:PublishRaidCheckItemLevelPolicy(self.state.profileId)
    end
end

-- Session members apply a coordinator-authored minimum item level.
-- An older (coordEpoch, seq) is ignored so a late message cannot rewind it.
function Sync:HandleRaidCheckItemLevelSet(sender, payload)
    if not (self.state and self.state.active) then
        return
    end
    if type(payload) ~= "table" then
        return
    end
    local ok = self:ValidateSessionPayload(payload)
    if not ok then
        return
    end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return
    end
    if not self:_SamePlayer(sender, self.state.coordinator) then
        return
    end
    if self._IgnoreRevokedCoordinatorControl and self:_IgnoreRevokedCoordinatorControl(sender, self.state.coordinator) then
        return
    end
    if not self:IsControlMessageAllowed(payload, sender) then
        return
    end
    local me = self._SelfId and self:_SelfId() or nil
    if me and self:_SamePlayer(sender, me) then
        return
    end
    local seq = tonumber(payload.seq)
    if not seq then
        return
    end
    seq = math.floor(seq)
    local incomingEpoch = tonumber(payload.coordEpoch) or 0
    local policy = ItemLevelPolicyFromPayload(payload)
    if not policy then
        return
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if not profile or not profile.ApplyRaidCheckItemLevelPolicy then
        return
    end
    local LootProfile = SF.LootProfile
    local localSeq = tonumber(profile._itemLevelPolicySeq) or 0
    local localEpoch = tonumber(profile._itemLevelPolicyEpoch) or 0
    if LootProfile and LootProfile.IsOlderRCConfigGeneration
        and LootProfile.IsOlderRCConfigGeneration(incomingEpoch, seq, localEpoch, localSeq) then
        return
    end
    local applied = profile:ApplyRaidCheckItemLevelPolicy(
        policy.requireMinimumItemLevel,
        policy.minimumItemLevel,
        { skipPermission = true }
    )
    if not applied then
        return
    end
    profile._itemLevelPolicySeq = seq
    profile._itemLevelPolicyEpoch = incomingEpoch
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Applied RAID_CHECK_ILVL_SET seq=%s from %s", tostring(seq), tostring(sender))
    end
end
