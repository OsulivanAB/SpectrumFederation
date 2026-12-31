local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync


-- Function Handle AUTH_LOGS bulk response; merge logs and rebuild state if needed.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId, author, logs =[...]}
-- @return nil
function Sync:HandleAuthLogs(sender, payload)
    -- Basic payload validation
    if type(payload) ~= "table" then return end

    local ok, err = self:ValidateSessionPayload(payload)
    if not ok then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Rejecting AUTH_LOGS from %s: invalid session payload (%s)", tostring(sender), tostring(err or "unknown"))
        end
        return
    end

    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.logs) ~= "table" then return end

    -- Require requestId for correlation
    if type(payload.requestId) ~= "string" or payload.requestId == "" then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Rejecting AUTH_LOGS from %s: missing requestId", tostring(sender))
        end
        return
    end

    -- Lookup matching request
    local req = self.state.requests and self.state.requests[payload.requestId]
    if not req then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Rejecting AUTH_LOGS from %s: no matching request for requestId %s", tostring(sender), tostring(payload.requestId))
        end
        return
    end
    -- An earlier answer to this request is still being merged.
    if req.processing then return end

    -- Validate payload matches request metadata (for log requests)
    if req.kind == "NEED_LOGS" or req.kind == "LOG_REQ" or req.kind == "ADMIN_LOG_REQ" then
        if type(payload.author) ~= "string" or payload.author == "" then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Rejecting AUTH_LOGS from %s: missing author field", tostring(sender))
            end
            self:_RetryRequestSoon(req)
            return
        end
        if type(payload.fromCounter) ~= "number" or type(payload.toCounter) ~= "number" then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Rejecting AUTH_LOGS from %s: missing or invalid counter fields", tostring(sender))
            end
            self:_RetryRequestSoon(req)
            return
        end

        -- Validate against request meta
        if req.meta then
            if req.meta.profileId and req.meta.profileId ~= payload.profileId then
                if SF.Debug then
                    SF.Debug:Warn("SYNC", "AUTH_LOGS payload mismatch for request %s: profileId expected=%s got=%s",
                        tostring(payload.requestId), tostring(req.meta.profileId), tostring(payload.profileId))
                end
                self:_RetryRequestSoon(req)
                return
            end
            if req.meta.author and req.meta.author ~= payload.author then
                if SF.Debug then
                    SF.Debug:Warn("SYNC", "AUTH_LOGS payload mismatch for request %s: author expected=%s got=%s",
                        tostring(payload.requestId), tostring(req.meta.author), tostring(payload.author))
                end
                self:_RetryRequestSoon(req)
                return
            end
            if req.meta.fromCounter and req.meta.fromCounter ~= payload.fromCounter then
                if SF.Debug then
                    SF.Debug:Warn("SYNC", "AUTH_LOGS payload mismatch for request %s: fromCounter expected=%d got=%d",
                        tostring(payload.requestId), tonumber(req.meta.fromCounter) or 0, tonumber(payload.fromCounter) or 0)
                end
                self:_RetryRequestSoon(req)
                return
            end
            if req.meta.toCounter and req.meta.toCounter ~= payload.toCounter then
                if SF.Debug then
                    SF.Debug:Warn("SYNC", "AUTH_LOGS payload mismatch for request %s: toCounter expected=%d got=%d",
                        tostring(payload.requestId), tonumber(req.meta.toCounter) or 0, tonumber(payload.toCounter) or 0)
                end
                self:_RetryRequestSoon(req)
                return
            end
        end
    end

    -- Trust validation: ALWAYS check sender is in group (both coordinator and member)
    if not self:IsRequesterInGroup(sender) then
        self:_DebugDiagOnce("auth_logs_not_in_group", sender,
            ("Ignoring AUTH_LOGS from %s: not in group."):format(tostring(sender)))
        return
    end

    -- Trust validation: Path-specific checks BEFORE merge.
    -- Revoked responders already removed from a live request are stale, not a new incident.
    -- A still-authorized responder who was sent this request remains acceptable after a
    -- routing-only helper change. Future sends use the refreshed target list.
    local disposition = "unauthorized"
    if self._ClassifyPrivilegedResponse then
        local classifyOpts = {
            coordinatorAcceptsAdmins = true,
            expectedKinds = {
                NEED_LOGS = true,
                LOG_REQ = true,
                ADMIN_LOG_REQ = true,
            },
        }
        if self._CatchUpResponseCanProve
            and self:_CatchUpResponseCanProve(sender, req, classifyOpts.expectedKinds)
            and self._CatchUpLogsProveGrant
        then
            classifyOpts.catchUpProven = self:_CatchUpLogsProveGrant(sender, payload.logs) == true
        end
        disposition = self:_ClassifyPrivilegedResponse(sender, payload.profileId, req, classifyOpts)
    elseif self.state.isCoordinator then
        disposition = self:IsSenderAuthorized(payload.profileId, sender) and "accept" or "unauthorized"
    elseif not self:IsTrustedDataSender(sender) then
        disposition = "untrusted"
    elseif not self:IsSenderAuthorized(payload.profileId, sender) then
        disposition = "unauthorized"
    else
        disposition = "accept"
    end

    if disposition == "mismatch" then
        self:_NoteResponseKindMismatch(req, sender,
            ("Ignoring AUTH_LOGS from %s: response does not match the request."):format(tostring(sender)))
        return
    end
    if disposition == "unproven" then
        self:_NoteUnprovenCatchUp(req, sender,
            ("Ignoring AUTH_LOGS from %s: coordinator authority is not established yet."):format(tostring(sender)))
        return
    end
    if disposition == "stale" then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Ignoring stale AUTH_LOGS from %s for request %s after authorization reconcile",
                tostring(sender), tostring(payload.requestId))
        end
        return
    end
    if disposition == "unauthorized" then
        self:_DebugDiagOnce("auth_logs_unauthorized", sender,
            ("Ignoring AUTH_LOGS from %s: not an admin of profile."):format(tostring(sender)))
        return
    end
    if disposition == "untrusted" then
        self:_DebugDiagOnce("auth_logs_untrusted", sender,
            ("Ignoring AUTH_LOGS from %s: not a trusted sender."):format(tostring(sender)))
        return
    end
    if SF.Debug then
        local senderRole = (self:_SamePlayer(sender, self.state.coordinator) and "coordinator")
            or (self:IsHelper(sender) and "helper" or "inflight")
        SF.Debug:Info("SYNC", "Accepting AUTH_LOGS from %s as %s (%d logs for %s [%d-%d])",
            tostring(sender), senderRole, #payload.logs, tostring(payload.author),
            tonumber(payload.fromCounter) or 0, tonumber(payload.toCounter) or 0)
    end

    -- All validation passed; proceed with merge
    -- Metrics: count logs received
    local recvLogs = (type(payload.logs) == "table") and #payload.logs or 0
    self:_MInc("sync.merge.auth_logs.logs_received_total", recvLogs)
    
    -- Rec 4: Verify received logs match requested range before merge
    if req.kind == "NEED_LOGS" or req.kind == "LOG_REQ" or req.kind == "ADMIN_LOG_REQ" then
        if req.meta and req.meta.author and req.meta.fromCounter and req.meta.toCounter then
            local requestedAuthor = req.meta.author
            local requestedFrom = req.meta.fromCounter
            local requestedTo = req.meta.toCounter
            
            -- Verify all received logs are for the correct author and within requested range
            local exactRepair = self:_IsExactAuthorRepair(req.meta)
            for _, logTable in ipairs(payload.logs) do
                -- An attached admin grant may name another author. It is proof,
                -- not a reason to reject the requested window. A trusted admin
                -- may also attach the catch-up coordinator's grant outside that window.
                local grantProof = self._LogAdminGrantState and self:_LogAdminGrantState(logTable, sender)
                if not grantProof and self._CoordinatorNeedsCatchUp and self.state
                    and self:_CoordinatorNeedsCatchUp(self.state.coordinator)
                    and self:IsSenderAuthorized(payload.profileId, sender)
                    and not self:_CoordinatorNeedsCatchUp(sender)
                then
                    grantProof = self:_LogAdminGrantState(logTable, self.state.coordinator) ~= nil
                end
                if not grantProof then
                    local logAuthor = logTable._author or logTable.author
                    local logCounter = logTable._counter or logTable.counter

                    local authorMatches = self:_AuthorMatchesRepairRequest(logAuthor, requestedAuthor, exactRepair)
                    if not authorMatches then
                        if SF.Debug then
                            SF.Debug:Warn("SYNC", "Rejecting AUTH_LOGS: log author %s doesn't match requested %s (exactAuthor=%s)",
                                tostring(logAuthor), tostring(requestedAuthor), tostring(exactRepair))
                        end
                        if self._RetryRequestSoon then
                            self:_RetryRequestSoon(req)
                        end
                        return
                    end

                    if type(logCounter) == "number" and (logCounter < requestedFrom or logCounter > requestedTo) then
                        if SF.Debug then
                            SF.Debug:Warn("SYNC", "Rejecting AUTH_LOGS: log counter %d outside requested range [%d-%d]",
                                logCounter, requestedFrom, requestedTo)
                        end
                        if self._RetryRequestSoon then
                            self:_RetryRequestSoon(req)
                        end
                        return
                    end
                end
            end
        end
    end

    -- Metrics: measure merge duration
    local t0 = debugprofilestop and debugprofilestop() or nil
    -- Stored coordinator is not enough. Replacing rows requires a canonical admin.
    -- A catch-up packet may insert the grant, but it must not overwrite history
    -- until that grant is already in the local profile.
    local senderIsCanonicalAdmin = self:IsSenderAuthorized(payload.profileId, sender) == true
    local function replaceAllowed()
        return (req.meta and req.meta.integrityRepair == true)
            and senderIsCanonicalAdmin
            and (
                self.state.isCoordinator
                or self:_SamePlayer(sender, self.state.coordinator)
            )
    end
    local allowReplaceExisting = replaceAllowed()
    local logsToMerge = {}
    for _, logTable in ipairs(payload.logs) do
        local logAuthor = logTable._author or logTable.author
        local logCounter = tonumber(logTable._counter or logTable.counter)
        local inRange = true
        if req.meta and type(req.meta.author) == "string"
            and type(req.meta.fromCounter) == "number" and type(req.meta.toCounter) == "number"
            and self._AuthorMatchesRepairRequest
        then
            local exactRepair = self:_IsExactAuthorRepair(req.meta)
            inRange = self:_AuthorMatchesRepairRequest(logAuthor, req.meta.author, exactRepair)
                and not (type(logCounter) == "number"
                    and (logCounter < req.meta.fromCounter or logCounter > req.meta.toCounter))
        end
        if inRange then
            logsToMerge[#logsToMerge + 1] = logTable
        end
    end
    local grantChanged = false
    -- A canonical admin can insert the coordinator grant this client missed.
    -- The successor still cannot supply that missing row as their own proof.
    if senderIsCanonicalAdmin and self._LogAdminGrantState and self._CoordinatorNeedsCatchUp
        and self.state and self:_CoordinatorNeedsCatchUp(self.state.coordinator)
        and not self:_CoordinatorNeedsCatchUp(sender)
        and self._LocalCatchUpGrantStored and not self:_LocalCatchUpGrantStored(self.state.coordinator)
    then
        local trustedGrantLogs = {}
        for _, logTable in ipairs(payload.logs) do
            if self:_LogAdminGrantState(logTable, self.state.coordinator) then
                trustedGrantLogs[#trustedGrantLogs + 1] = logTable
            end
        end
        if #trustedGrantLogs > 0 then
            local changedGrant = self:MergeLogs(payload.profileId, trustedGrantLogs, {
                allowReplaceExisting = false,
                allowMainSwapFingerprintNormalize = true,
            })
            -- The shared rebuild below runs when this insert changes history.
            -- Rebuilding here as well replays the whole profile twice.
            grantChanged = changedGrant and true or false
        end
    end
    local catchUpMerge = (not senderIsCanonicalAdmin)
        and self._CoordinatorNeedsCatchUp and self:_CoordinatorNeedsCatchUp(sender)
    if catchUpMerge and self._LogAdminGrantState then
        local grantLogs, contentLogs = {}, {}
        -- Only the locally matched grant may be merged. A second grant or
        -- revocation in the same payload is sender-supplied and is dropped.
        local provenGrant = self._CatchUpProvenGrantLog and self:_CatchUpProvenGrantLog(sender, payload.logs) or nil
        for _, logTable in ipairs(payload.logs) do
            if self:_LogAdminGrantState(logTable, sender) then
                if provenGrant and self:_GrantRowsMatch(logTable, provenGrant) then
                    grantLogs[#grantLogs + 1] = logTable
                end
            else
                contentLogs[#contentLogs + 1] = logTable
            end
        end
        if #grantLogs > 0 then
            local changedGrant = self:MergeLogs(payload.profileId, grantLogs, {
                allowReplaceExisting = false,
                allowMainSwapFingerprintNormalize = true,
            })
            grantChanged = changedGrant and true or false
        end
        -- The grant used as proof is already local. Rebuild even when the merge
        -- inserts nothing, so a stale admin list can absorb that stored row
        -- before this packet's other logs are considered.
        if self.RebuildProfile then
            self:RebuildProfile(payload.profileId, "auth_logs")
        end
        -- The requested window is merged only after the grant is local.
        -- Until then this packet cannot insert or replace the gap rows.
        if self:IsSenderAuthorized(payload.profileId, sender) then
            senderIsCanonicalAdmin = true
            allowReplaceExisting = replaceAllowed()
            logsToMerge = contentLogs
        else
            logsToMerge = {}
            allowReplaceExisting = false
        end
        -- Routing saw this sender as unproven and did not refresh the takeover
        -- clock. The grant is now local, so this packet is liveness.
        if self._NoteCoordinatorTransportActivity then
            self:_NoteCoordinatorTransportActivity(sender)
        end
    end
    -- Current-session non-coordinator BIS_OUTCOME rows are not stored. Their
    -- counters stay in session memory so this repair can still complete.
    -- Historical rows and direct MergeLogTables / snapshot import are kept.
    if self._PartitionRepairBisOutcomes and type(logsToMerge) == "table" and #logsToMerge > 0 then
        logsToMerge = self:_PartitionRepairBisOutcomes(payload.profileId, logsToMerge)
    end
    local mergeOpts = {
        allowReplaceExisting = allowReplaceExisting,
        allowMainSwapFingerprintNormalize = true,
    }

    -- Everything after the merge. A large batch merges over several frames.
    local function afterMerge(changed, mergeDetails)
        if grantChanged then
            changed = true
        end
        if t0 then
            self:_MObserve("sync.merge.auth_logs.merge_ms", debugprofilestop() - t0)
        end

        if mergeDetails and mergeDetails.mismatchCount and mergeDetails.mismatchCount > 0 and SF.Debug then
            SF.Debug:Warn("SYNC", "AUTH_LOGS merge saw %d fingerprint mismatches for request %s (allowReplace=%s)",
                mergeDetails.mismatchCount, tostring(payload.requestId), tostring(allowReplaceExisting))
        end

        if changed or (mergeDetails and (mergeDetails.replaced or 0) > 0) then
            -- Metrics: measure rebuild duration
            local t1 = debugprofilestop and debugprofilestop() or nil
            self:RebuildProfile(payload.profileId, "auth_logs")
            if t1 then
                self:_MObserve("sync.merge.auth_logs.rebuild_ms", debugprofilestop() - t1)
            end

            if self.state.isCoordinator
                and payload.profileId == self.state.profileId
                and req.meta
                and req.meta.integrityRepair == true
            then
                self.state.authorWindowSummary = self:ComputeAuthorWindowSummary(payload.profileId)
                self:BroadcastSessionHeartbeat()
            end
        end

        -- Range satisfaction check: only complete request if requested range is satisfied
        local requestSatisfied = false
        if req.kind == "NEED_LOGS" or req.kind == "LOG_REQ" or req.kind == "ADMIN_LOG_REQ" then
            if req.meta and req.meta.author and req.meta.toCounter then
                local exactRepair = self:_IsExactAuthorRepair(req.meta)
                if exactRepair then
                    -- A proof-bearing AUTH_LOGS payload can establish that the
                    -- advertiser's filled set is present locally even when the
                    -- receiver also retains extra valid rows in the same window.
                    if self._ProveAdvertisedWindowsFromAuthLogs then
                        self:_ProveAdvertisedWindowsFromAuthLogs(payload.profileId, req.meta, payload.logs)
                    end
                    -- Empty AUTH_LOGS, SameAuthor siblings, later-window rows,
                    -- and incomplete integrity subsets must not complete
                    -- exact-author repairs. Coordinator fallback has to keep
                    -- running until the requested window is actually filled.
                    -- Members late-bind coordinator-advertised windows onto
                    -- in-flight exact requests that were queued without proof.
                    self:_BindSessionWindowEvidence({ req.meta })
                    requestSatisfied = self:_ExactAuthorRangeSatisfied(
                        payload.profileId,
                        req.meta.author,
                        req.meta.fromCounter or 1,
                        req.meta.toCounter,
                        {
                            integrityRepair = req.meta.integrityRepair == true,
                            expectedCount = req.meta.expectedCount,
                            expectedChecksum = req.meta.expectedChecksum,
                            expectedMaxCounter = req.meta.expectedMaxCounter,
                            expectedFromCounter = req.meta.expectedFromCounter,
                            expectedToCounter = req.meta.expectedToCounter,
                            expectedWindows = req.meta.expectedWindows,
                        }
                    )
                    if requestSatisfied then
                        if SF.Debug then
                            SF.Debug:Info("SYNC", "Request %s satisfied: exact author=%s range=%d-%d present",
                                tostring(payload.requestId), tostring(req.meta.author),
                                tonumber(req.meta.fromCounter) or 1, tonumber(req.meta.toCounter) or 0)
                        end
                    else
                        if SF.Debug then
                            SF.Debug:Info("SYNC", "Request %s exact-author incomplete: author=%s range=%d-%d still missing locally",
                                tostring(payload.requestId), tostring(req.meta.author),
                                tonumber(req.meta.fromCounter) or 1, tonumber(req.meta.toCounter) or 0)
                        end
                        self:_RetryRequestSoon(req)
                        return
                    end
                else
                    local contig = self:_ComputeContigCounter(payload.profileId, req.meta.author)
                    if contig >= req.meta.toCounter then
                        requestSatisfied = true
                        if SF.Debug then
                            SF.Debug:Info("SYNC", "Request %s satisfied: author=%s contig=%d >= requested=%d",
                                tostring(payload.requestId), tostring(req.meta.author), contig, req.meta.toCounter)
                        end
                    else
                        -- Partial response: adjust request to only ask for missing range (Rec 2)
                        -- Update fromCounter to contig+1 to avoid requesting already-merged logs
                        if SF.Debug then
                            SF.Debug:Info("SYNC", "Request %s partial: author=%s contig=%d < requested=%d, adjusting retry range",
                                tostring(payload.requestId), tostring(req.meta.author), contig, req.meta.toCounter)
                        end
                    
                        -- Update request metadata to request only remaining logs
                        req.meta.fromCounter = contig + 1
                    
                        self:_RetryRequestSoon(req)
                        return
                    end
                end
            else
                -- No meta to validate against; assume satisfied
                requestSatisfied = true
            end
        else
            -- Non-log request types: assume satisfied
            requestSatisfied = true
        end

        -- Complete request only if satisfied
        if requestSatisfied then
            self:CompleteRequest(payload.requestId)

            -- Admin convergence: only decrement if request satisfied
            if self.state.isCoordinator then
                local conv = self.state._adminConvergence
                if conv and payload.adminSyncId == conv.adminSyncId then
                    if conv.pendingReq and conv.pendingReq[payload.requestId] then
                        conv.pendingReq[payload.requestId] = nil
                        conv.pendingCount = math.max(0, (conv.pendingCount or 1) - 1)

                        if conv.pendingCount == 0 then
                            self:_FinishAdminConvergence("complete")
                        end
                    end
                end
            end
            if self._DrainAutomaticBisBackfill then
                self:_DrainAutomaticBisBackfill()
            end
        end
    end

    if type(logsToMerge) ~= "table" or #logsToMerge == 0 then
        afterMerge(false, { inserted = 0, replaced = 0, mismatchCount = 0 })
    elseif not self:ShouldSliceRows(logsToMerge, self:FindLocalProfileById(payload.profileId)) then
        afterMerge(self:MergeLogs(payload.profileId, logsToMerge, mergeOpts))
    else
        req.processing = true
        -- A sender revoked while its rows merge stops being accepted.
        self:MergeLogsInSlices(payload.profileId, logsToMerge, mergeOpts,
            self:_SenderAuthorityCheck(payload.profileId, sender), function(changed, mergeDetails, complete)
            req.processing = nil
            local current = self.state.requests and self.state.requests[payload.requestId] == req
            if current and complete then
                afterMerge(changed, mergeDetails)
                return
            end
            -- The request ended while merging: keep the view in step only.
            if changed or mergeDetails.replaced > 0 then
                self:RebuildProfile(payload.profileId, "auth_logs")
            end
            if current then
                self:_RetryRequestSoon(req)
            end
        end)
    end
end

-- Function Handle PROFILE_SNAPSHOT; import profile + logs then rebuild derived state.
-- @param sender string "Name-Realm" of sender
-- @param payload table {sessionId, requestId, profileId, profileMeta, logs=[...], adminUsers=[...], ...}
-- @return nil
function Sync:HandleProfileSnapshot(sender, payload)
    if type(payload) ~= "table" then return end

    -- Must be for the current session
    local ok, err = self:ValidateSessionPayload(payload)
    if not ok then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Rejecting PROFILE_SNAPSHOT from %s: %s", tostring(sender), tostring(err or "unknown"))
        end
        return
    end

    if type(payload.profileId) ~= "string" or payload.profileId == "" then return end
    if type(payload.snapshot) ~= "table" then return end

    -- Departed senders must not reach catch-up proof. Snapshots larger than the
    -- proof cache walk local history on every repeat.
    if not self:IsRequesterInGroup(sender) then
        self:_DebugDiagOnce("snapshot_not_in_group", sender,
            ("Ignoring PROFILE_SNAPSHOT from %s: not in group."):format(tostring(sender)))
        return
    end

    -- Full snapshots remain coordinator/helper-only unless the coordinator
    -- explicitly requested consumables history recovery from an authorized admin.
    -- Ordinary admins still cannot supply owner/roster/logs through an unsolicited
    -- path. RC settings use RC_CONFIG_REQ/SET.
    -- Canonical admin revocation outranks a cached helper or in-flight request.
    local snapReq = nil
    if type(payload.requestId) == "string" and self.state.requests then
        snapReq = self.state.requests[payload.requestId]
    end
    local acceptAuthorizedAdmins = type(snapReq) == "table" and type(snapReq.meta) == "table"
        and snapReq.meta.acceptAuthorizedAdmins == true
        and self.state.isCoordinator == true
    local consumablesHistoryOnly = acceptAuthorizedAdmins and type(snapReq) == "table"
        and type(snapReq.meta) == "table" and snapReq.meta.consumablesHistoryOnly == true
    local snapDisposition = "untrusted"
    if self._ClassifyPrivilegedResponse then
        local classifyOpts = {
            coordinatorAcceptsAdmins = acceptAuthorizedAdmins,
            expectedKinds = { NEED_PROFILE = true },
        }
        if self._CatchUpResponseCanProve
            and self:_CatchUpResponseCanProve(sender, snapReq, classifyOpts.expectedKinds)
            and self._CatchUpSnapshotProvesGrant
        then
            classifyOpts.catchUpProven = self:_CatchUpSnapshotProvesGrant(sender, payload.snapshot) == true
        end
        snapDisposition = self:_ClassifyPrivilegedResponse(sender, payload.profileId, snapReq, classifyOpts)
    elseif self:IsSenderAuthorized(payload.profileId, sender) and (
        self:IsTrustedDataSender(sender) or acceptAuthorizedAdmins
    ) then
        snapDisposition = "accept"
    elseif not self:IsSenderAuthorized(payload.profileId, sender) then
        snapDisposition = "unauthorized"
    end
    if snapDisposition == "mismatch" then
        self:_NoteResponseKindMismatch(snapReq, sender,
            ("Ignoring PROFILE_SNAPSHOT from %s: response does not match the request."):format(tostring(sender)))
        return
    end
    if snapDisposition == "unproven" then
        self:_NoteUnprovenCatchUp(snapReq, sender,
            ("Ignoring PROFILE_SNAPSHOT from %s: coordinator authority is not established yet."):format(tostring(sender)))
        return
    end
    if snapDisposition == "stale" then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Ignoring stale PROFILE_SNAPSHOT from %s after authorization reconcile",
                tostring(sender))
        end
        return
    end
    if snapDisposition ~= "accept" then
        if snapDisposition == "unauthorized" then
            self:_DebugDiagOnce("snapshot_unauthorized", sender,
                ("Ignoring PROFILE_SNAPSHOT from %s: not an admin of profile."):format(tostring(sender)))
        else
            self:_DebugDiagOnce("snapshot_untrusted", sender,
                ("Ignoring PROFILE_SNAPSHOT from %s: not a trusted sender."):format(tostring(sender)))
        end
        return
    end

    local senderRole =
        (self.state.coordinator and self:_SamePlayer(sender, self.state.coordinator)) and "coordinator"
        or (self:IsHelper(sender) and "helper"
            or (acceptAuthorizedAdmins and "authorized-admin" or "unknown"))
    if SF.Debug then
        SF.Debug:Info("SYNC", "Accepting PROFILE_SNAPSHOT from %s as %s (profile: %s)",
            tostring(sender), senderRole, tostring(payload.profileId))
        
        -- Debug: log incoming snapshot summary
        local snap = payload.snapshot
        local numMembers = (snap and snap.members and #snap.members) or 0
        local numLogs = (snap and snap.lootLogs and #snap.lootLogs) or 0
        local numAdmins = (snap and snap.adminUsers and #snap.adminUsers) or 0
        local pointName = (snap and snap.pointName) or "Points"
        SF.Debug:Info("SYNC_PROFILE", "Receiving snapshot: %d members, %d logs, %d admins, pointName=%s",
            numMembers, numLogs, numAdmins, pointName)
    end

    -- Ensure payload.profileId matches snapshot meta profileId
    local meta = payload.snapshot.meta
    if not meta or type(meta._profileId) ~= "string" then return end
    if payload.profileId ~= meta._profileId then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "PROFILE_SNAPSHOT mismatch: payload.profileId=%s meta._profileId=%s",
                tostring(payload.profileId), tostring(meta._profileId))
        end
        return
    end

    local profileId = payload.profileId
    -- This profile is already being built from an earlier snapshot.
    if self:IsProfileImporting(profileId) then return end
    local profile = self:FindLocalProfileById(profileId)

    -- Narrow consumables history recovery: merge stamped ledger/registry only.
    -- Do not replace owner, roster, logs, or other profile authority fields from
    -- an ordinary admin who is not a helper/coordinator.
    if consumablesHistoryOnly and profile and not self:IsTrustedDataSender(sender) then
        local consumables = payload.snapshot.consumables
        if type(consumables) ~= "table" then
            if SF.Debug then
                SF.Debug:Warn("SYNC", "consumables history snapshot from %s missing consumables payload",
                    tostring(sender))
            end
            return
        end
        if SF.Consumables and SF.Consumables.ValidateSnapshot then
            local okSnap, snapErr = SF.Consumables.ValidateSnapshot(consumables)
            if not okSnap then
                if SF.Debug then
                    SF.Debug:Warn("SYNC", "consumables history snapshot invalid: %s", tostring(snapErr or "unknown"))
                end
                return
            end
        end
        if SF.Consumables and SF.Consumables.MergeSnapshot then
            SF.Consumables.MergeSnapshot(profile, consumables, { consumablesFromCoordinator = false })
        end
        if self._NoteConsumablesSnapshot then
            self:_NoteConsumablesSnapshot(profile, false)
        end
        if self._RefreshConsumablesHistoryGate then
            self:_RefreshConsumablesHistoryGate(profile)
        end
        if type(payload.requestId) == "string" and payload.requestId ~= "" then
            self:CompleteRequest(payload.requestId)
        end
        if self.state._profileReqInFlight == self.state.sessionId then
            self.state._profileReqInFlight = nil
        end
        self.state.pendingProfileSnapshot = nil
        if SF.Debug then
            SF.Debug:Info("SYNC", "Absorbed consumables history recovery from authorized admin %s",
                tostring(sender))
        end
        return
    end

    -- One snapshot merges at a time for a profile. The request it answers, if it
    -- is a different one, times out and is sent again.
    if self:IsProfileSnapshotMerging(profileId) then return end

    -- Validate snapshot
    if SF.LootProfile and SF.LootProfile.ValidateSnapshot then
        local okSnap, snapErr = SF.LootProfile.ValidateSnapshot(payload.snapshot)
        if not okSnap then
            if SF.Debug then
                SF.Debug:Warn("SYNC", "PROFILE_SNAPSHOT invalid: %s", tostring(snapErr or "unknown"))
            end
            return
        end
    end

    -- Metrics: count logs received from snapshot
    local snapshotLogs = payload.snapshot.logs or payload.snapshot.lootLogs or payload.snapshot._lootLogs
    local recvLogs = (type(snapshotLogs) == "table") and #snapshotLogs or 0
    self:_MInc("sync.merge.profile_snapshot.logs_received_total", recvLogs)

    -- Ensure DB exists
    SF.lootHelperDB = SF.lootHelperDB or { profiles = {}, activeProfileId = nil }
    SF.lootHelperDB.profiles = SF.lootHelperDB.profiles or {}

    local isNew = false

    if not profile then
        profile = self:CreateProfileFromMeta(meta)
        if not profile then return end
        isNew = true
    end

    local replaceExisting = true
    if self:_ProfileAuthorizationKnown() and not self:IsSenderAuthorized(profileId, sender) then
        replaceExisting = false
    end
    local fromCoordinator = self.state.coordinator and self:_SamePlayer(sender, self.state.coordinator) and true or false
    local importOpts = {
        allowUnknownEventType = true,
        allowReplaceExisting = replaceExisting,
        consumablesFromCoordinator = fromCoordinator,
    }

    -- Everything after the import. A large snapshot is imported over several
    -- frames first.
    local function afterImport(okImport, inserted, importErr, keepSelection)
        if snapReq then
            snapReq.processing = nil
        end
        if not okImport and importErr == "cancelled" then
            -- The data was cleared on purpose, so the request is not retried. A
            -- live session asks again in its ordinary way.
            if type(payload.requestId) == "string" and payload.requestId ~= "" then
                self:CompleteRequest(payload.requestId)
            end
            if self.state.sessionId == payload.sessionId then
                self.state._profileReqInFlight = nil
                self.state.pendingProfileSnapshot = nil
            end
            return
        end
        if not okImport then
            if SF.Debug then
                SF.Debug:Warn("SYNC", "PROFILE_SNAPSHOT import failed: %s", tostring(importErr or "unknown"))
            end
            if snapReq and self.state.requests and self.state.requests[payload.requestId] == snapReq
                and self._RetryRequestSoon
            then
                self:_RetryRequestSoon(snapReq)
            end
            return
        end
        if self._NoteConsumablesSnapshot then
            self:_NoteConsumablesSnapshot(profile, fromCoordinator)
        end
        if self._RefreshConsumablesHistoryGate then
            self:_RefreshConsumablesHistoryGate(profile)
        end

        -- A sliced import can finish after the session it was requested for.
        local sameSession = self.state.sessionId == payload.sessionId
        if sameSession then
            self.state.rcConfigSeq = tonumber(profile._rcConfigSeq) or 0
        end

        -- Store new profile in canonical map (keyed by profileId)
        if isNew then
            SF.lootHelperDB.profiles[profileId] = profile
            if SF.Debug then
                SF.Debug:Info("SYNC", "Imported new profile: %s (ID: %s)",
                    profile:GetProfileName() or "Unknown", profileId)
            end
        else
            if SF.Debug then
                SF.Debug:Info("SYNC_PROFILE", "Updated existing profile: %s (ID: %s, %d new logs)",
                    profile:GetProfileName() or "Unknown", profileId, inserted or 0)
            end
        end

        -- Metrics: measure rebuild duration
        local t1 = debugprofilestop and debugprofilestop() or nil
        -- The first import is the only local history. A helper snapshot can omit
        -- the coordinator's grant without a removal. That rebuild must stay on
        -- catch-up, the same as session start. A later snapshot uses the ordinary
        -- reason and still revokes when catch-up was never established.
        self:RebuildProfile(profileId, isNew and "profile_snapshot_new" or "profile_snapshot")
        -- A catch-up snapshot is admitted only after this rebuild. Refresh the
        -- takeover clock once the sender is a canonical admin. An unproven import
        -- still leaves the clock alone.
        if sameSession and self._NoteCoordinatorTransportActivity then
            self:_NoteCoordinatorTransportActivity(sender)
        end
        self:LogSessionPointsSummary(profileId, "profile_snapshot_import")
        if t1 then
            self:_MObserve("sync.merge.profile_snapshot.rebuild_ms", debugprofilestop() - t1)
        end

        -- Set as active profile (use profileId now). A long import does not
        -- override a profile the player selected meanwhile.
        if SF.SetActiveProfileById and keepSelection ~= false then
            SF:SetActiveProfileById(profileId)
        end

        if type(payload.requestId) == "string" and payload.requestId ~= "" then
            self:CompleteRequest(payload.requestId)
        end

        -- Clear profile request dedupe marker on successful import
        if sameSession then
            if self.state._profileReqInFlight == self.state.sessionId then
                self.state._profileReqInFlight = nil
            end
            self.state.pendingProfileSnapshot = nil
        end

        if SF.Debug then
            SF.Debug:Info("SYNC", "Imported PROFILE_SNAPSHOT %s (%d new logs)",
                tostring(profile:GetProfileName() or profileId), inserted or 0)
        end

        -- Now that we actually have the profile, run the normal sync assessment path:
        -- - if missing logs, it will Request MissingLogs()
        -- - if fully synced, it will whisper HAVE_PROFILE to coordinator
        local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
        if earlyPrep and earlyPrep.FlushDeferredPrepNotice then
            earlyPrep:FlushDeferredPrepNotice()
        end

        self:RunAfter(0, function()
           if not self.state.active then return end
           if self.state.sessionId ~= payload.sessionId then return end
           if self.state.profileId ~= profileId then return end
           if self.state.isCoordinator then return end
           self:SendJoinStatus()
        end)
    end

    local logs = payload.snapshot.lootLogs
    if not self:ShouldSliceRows(logs, (not isNew) and profile or nil) then
        -- Metrics: measure import duration
        local t0 = debugprofilestop and debugprofilestop() or nil
        local okImport, inserted, importErr = profile:ImportSnapshot(payload.snapshot, importOpts)
        if t0 then
            self:_MObserve("sync.merge.profile_snapshot.import_ms", debugprofilestop() - t0)
        end
        afterImport(okImport, inserted, importErr)
        return
    end

    if snapReq then
        snapReq.processing = true
    end
    if isNew then
        -- What admitted the snapshot, checked again before it is stored.
        local function stillAdmitted()
            if not (self:ValidateSessionPayload(payload) and self:IsRequesterInGroup(sender)) then
                return false
            end
            if snapReq and not (self.state.requests and self.state.requests[payload.requestId] == snapReq) then
                return false
            end
            return not self:_RouteWasRevoked(sender)
                and self:_ClassifyPrivilegedResponse(sender, profileId, snapReq, {
                    coordinatorAcceptsAdmins = acceptAuthorizedAdmins and self.state.isCoordinator,
                    expectedKinds = { NEED_PROFILE = true },
                }) == "accept"
        end
        self:ImportProfileInSlices(profile, payload.snapshot, importOpts, afterImport, function()
            -- Status is withheld while importing, so report it now, to the
            -- session that is current.
            if self.state.active and self.state.profileId == profileId and not self.state.isCoordinator then
                self:SendJoinStatus()
            end
        end, stillAdmitted)
    else
        self:ImportSnapshotInSlices(profile, payload.snapshot, importOpts, afterImport,
            self:_SenderAuthorityCheck(profileId, sender))
    end
end
