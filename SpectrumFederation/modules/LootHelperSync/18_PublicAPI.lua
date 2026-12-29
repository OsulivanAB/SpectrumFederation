local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- Return the initialized Loot Helper saved-variable table, or nil before DB setup completes.
local function GetLootHelperDB()
    return (SpectrumFederationDB and SpectrumFederationDB.lootHelper) or SF.lootHelperDB
end

local function CopyStringArray(values)
    local copied = {}
    if type(values) ~= "table" then
        return copied
    end

    for i = 1, #values do
        if type(values[i]) == "string" then
            copied[#copied + 1] = values[i]
        end
    end

    return copied
end

local function RequestLootWindowRefresh(reason)
    local controller = SF.LootHelperWindow and SF.LootHelperWindow.Controller
    if controller and type(controller.RequestRefresh) == "function" then
        controller:RequestRefresh(reason or "SyncSessionStateChanged")
    end
end

function Sync:_PersistSessionState(reason)
    local db = GetLootHelperDB()
    if not db then return end

    if type(db.syncSession) ~= "table" then
        db.syncSession = {}
    end

    local persisted = db.syncSession
    if not (self.state and self.state.active) then
        persisted.active = false
        persisted.sessionId = nil
        persisted.profileId = nil
        persisted.coordinator = nil
        persisted.coordEpoch = nil
        persisted.helpers = nil
        persisted.prepNotice = nil
        persisted.deferredPrepNotices = nil
        persisted.prepClaims = nil
        return
    end

    persisted.active = true
    persisted.sessionId = self.state.sessionId
    persisted.profileId = self.state.profileId
    persisted.coordinator = self.state.coordinator
    persisted.coordEpoch = tonumber(self.state.coordEpoch)
    persisted.helpers = CopyStringArray(self.state.helpers)
    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.WritePersisted then
        earlyPrep:WritePersisted(persisted)
    end

    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Persisted active session state (reason=%s, sessionId=%s, profileId=%s, coordinator=%s)",
            tostring(reason), tostring(persisted.sessionId), tostring(persisted.profileId), tostring(persisted.coordinator))
    end
end

function Sync:_ClearPersistedSessionState(reason)
    local db = GetLootHelperDB()
    if not db then return end

    db.syncSession = {}

    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Cleared persisted session state (reason=%s)", tostring(reason))
    end
end

function Sync:TryRestorePersistedSession(reason)
    if type(self.state) ~= "table" then
        self.state = {}
    end

    if self.state.active then
        return false
    end

    if not self:GetGroupDistribution() then
        return false
    end

    local db = GetLootHelperDB()
    local persisted = db and db.syncSession
    if type(persisted) ~= "table" or persisted.active ~= true then
        return false
    end

    if type(persisted.sessionId) ~= "string" or persisted.sessionId == ""
        or type(persisted.profileId) ~= "string" or persisted.profileId == ""
        or type(persisted.coordinator) ~= "string" or persisted.coordinator == ""
        or type(persisted.coordEpoch) ~= "number"
    then
        self:_ClearPersistedSessionState("invalid_persisted_state")
        return false
    end

    -- Reset non-persisted session bookkeeping so restored sessions resume from a clean baseline.
    -- Admin convergence is rebuilt from fresh coordinator traffic after restore, and members fall back
    -- to the normal heartbeat monitor until that traffic arrives.
    self.state.adminStatuses = {}
    self.state._adminConvergence = nil
    self.state.handshake = nil
    self.state.active = true
    self.state.sessionId = persisted.sessionId
    self.state.profileId = persisted.profileId
    self.state.coordinator = persisted.coordinator
    self.state.coordEpoch = persisted.coordEpoch
    self.state.isCoordinator = self:_SamePlayer(persisted.coordinator, self:_SelfId())
    local wasPersistedCoordinator = self.state.isCoordinator == true
    do
        local restoredProfile = self.FindLocalProfileById and self:FindLocalProfileById(persisted.profileId) or nil
        self.state.rcConfigSeq = (restoredProfile and tonumber(restoredProfile._rcConfigSeq)) or 0
    end
    self.state.helpers = CopyStringArray(persisted.helpers)
    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.RestorePersisted then
        earlyPrep:RestorePersisted(persisted)
    end
    self.state.authorMax = {}
    self.state.authorWindowSummary = {}
    self.state._sentJoinStatusForSessionId = nil
    self.state._sentJoinStatusType = nil
    self.state._profileReqInFlight = nil
    self.state._noProfileTargetWarnedFor = nil
    self.state._noLogTargetWarnedFor = nil
    self.state._noIntegrityTargetWarnedFor = nil
    self.state.pendingProfileSnapshot = nil
    self.state._userSyncFailureNoted = nil
    self.state._userInitiatedSync = nil
    self.state._userSyncGeneration = nil
    self.state._userSyncRegisteredCount = nil
    self.state._userSyncRegisterRejected = nil
    self.state._hadAuthorizedRoute = nil
    self.state._diagOnce = nil
    self.state._coordinatorCatchUp = nil
    self.state.revokedRoutes = nil
    self.state._adminGrantServe = nil
    self.state._profileSnapshotServe = nil
    self.state._profileSnapshotBodyCache = nil
    self.state._newLogUnauthorizedWarned = nil
    self.state._unprovenCatchUpWarned = nil
    self.state._sameProfileRevokeScan = nil
    self.state._catchUpGrantScan = nil
    self.state._catchUpGrantScanOther = nil
    self.state._catchUpProofScan = nil
    self.state._sessionAnnounced = nil
    self.state._reannounceRetry = nil
    self.state._reannounceExhaustedFor = nil
    self.state._sessionDescriptorAt = self:_Now()

    if self._ClearIdentitySessionBookkeeping then
        self:_ClearIdentitySessionBookkeeping("RestorePersistedSession")
    end

    self.state.heartbeat = {}
    local hb = self.state.heartbeat
    hb.lastHeartbeatAt = self:_Now()
    hb.lastCoordMessageAt = self:_Now()
    hb.missedHeartbeats = 0
    hb.lastTakeoverRound = nil

    -- Canonical admin changes can land before this client reloads. Reconcile
    -- before scheduling a reannounce so a revoked coordinator cannot advertise
    -- the stale persisted coordinator identity.
    if self.ReconcileSessionAuthorization and self._ProfileAuthorizationKnown and self:_ProfileAuthorizationKnown() then
        self:ReconcileSessionAuthorization(self.state.profileId, "restore:" .. tostring(reason or "unknown"))
    elseif self.ApplyAdvertisedHelpers then
        self:ApplyAdvertisedHelpers(self.state.helpers, "restore")
    end
    if not (self.state and self.state.active) then
        return false
    end

    -- One-shot marker so the persisted coordinator re-announces once when
    -- world/group events settle. A successor who takes over during this
    -- restore already reannounces after admin convergence, so an earlier
    -- marker would publish pre-convergence helpers and frontiers.
    self.state._restoredSessionNeedsReannounce = wasPersistedCoordinator and self.state.isCoordinator == true

    if SF.Debug then
        SF.Debug:Info("SYNC", "Restored persisted session state (reason=%s, sessionId=%s, profileId=%s, coordinator=%s, isCoordinator=%s)",
            tostring(reason), tostring(self.state.sessionId), tostring(self.state.profileId),
            tostring(self.state.coordinator), tostring(self.state.isCoordinator))
    end

    if not self.state.isCoordinator then
        self.state._bisRestoreBackfillHold = nil
        self:EnsureHeartbeatMonitor("RestorePersistedSession")
    elseif not wasPersistedCoordinator then
        -- Reconciliation already promoted this client. TakeoverSession started
        -- convergence and cleared the hold. Putting the hold back would block
        -- the drain that runs when that convergence finishes.
        if type(self.state._bisBackfillPendingReason) ~= "string" then
            self.state._bisBackfillPendingReason = "RestorePersistedSession"
        end
        self.state._bisRestoreBackfillHold = nil
        local conv = self.state._adminConvergence
        if not (type(conv) == "table" and conv.finished ~= true) and self._DrainAutomaticBisBackfill then
            self:_DrainAutomaticBisBackfill()
        end
    else
        -- Local history may be missing peer logs from before the reload.
        -- Reannounce runs admin convergence, which drains this after repairs.
        -- The hold blocks writes until that convergence starts. Enable restores
        -- the session before PLAYER_ENTERING_WORLD or a roster event.
        self.state._bisBackfillPendingReason = "RestorePersistedSession"
        self.state._bisRestoreBackfillHold = true
    end

    RequestLootWindowRefresh("RestorePersistedSession")
    return true
end

function Sync:_ReannounceRestoredSessionIfNeeded()
    if not (self.state and self.state._restoredSessionNeedsReannounce and self.state.active and self.state.isCoordinator) then
        return
    end

    self.state._restoredSessionNeedsReannounce = false
    if type(self.state._bisBackfillPendingReason) ~= "string" then
        self.state._bisBackfillPendingReason = "RestorePersistedSession"
    end
    if self.BeginAdminConvergence then
        self:BeginAdminConvergence(self.state.sessionId, self.state.profileId, {
            onComplete = function()
                self:ReannounceSession()
            end,
        })
        local conv = self.state._adminConvergence
        if type(conv) == "table" and conv.finished ~= true then
            -- Convergence itself now blocks. Drop the restore hold so the
            -- completion drain is not stuck after the requests finish.
            self.state._bisRestoreBackfillHold = nil
            return
        end
    end
    self.state._bisRestoreBackfillHold = nil
    if not self.BeginAdminConvergence then
        self:ReannounceSession()
    end
    if self._DrainAutomaticBisBackfill then
        self:_DrainAutomaticBisBackfill()
    end
end


-- Function Initialize sync system (state + transport + event wiring).
-- @param cfg table|nil Optional config overrides (jitter/timeouts/retries).
-- @return nil
function Sync:Init(cfg)
    if type(cfg) == "table" then
        self:SetConfig(cfg)
    end

    self:Enable()
end

-- Function Enable syncing behavior (safe to call multiple times).
-- @param none
-- @return nil
function Sync:Enable()
    if self._enabled then
        -- Still re-evaluate scoping + timers when calle again
        self:UpdatePeersFromRoster()
        self:_EnforceGroupedSessionActive("Enable(reenter)")
        self:EnsureHeartbeatSender("Enable(reenter)")
        self:EnsureHeartbeatMonitor("Enable(reenter)")
        return
    end
    self._enabled = true

    self:_InstallMetricsSendHook()
    self:_InstallDebugSlashCommands()

    -- Create a tiny event frame for the two "reliable places"
    if not self._eventFrame then
        local frameName = (addonName and (addonName .. "_LootHelperSyncFrame")) or nil
        local f = CreateFrame("Frame", frameName)
        self._eventFrame = f

        f:SetScript("OnEvent", function(_, event, ...)
            if event == "GROUP_ROSTER_UPDATE" then
                self:OnGroupRosterUpdate()
            elseif event == "PLAYER_ENTERING_WORLD" then
                self:OnPlayerEnteringWorld(...)
            elseif event == "PLAYER_REGEN_DISABLED" then    -- Entering Combat
                self:OnPlayerRegenDisabled()
            end
        end)
    end

    self._eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
    self._eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    self._eventFrame:RegisterEvent("PLAYER_REGEN_DISABLED")  -- Entering Combat

    self:UpdatePeersFromRoster()
    self:TryRestorePersistedSession("Enable")
    self:_EnforceGroupedSessionActive("Enable")
    self:EnsureHeartbeatSender("Enable")
    self:EnsureHeartbeatMonitor("Enable")
end

-- Function Disable syncing behavior; does not delete local data.
-- @param none
-- @return nil
function Sync:Disable()
    self._enabled = false

    if self._eventFrame then
        pcall(function() self._eventFrame:UnregisterEvent("GROUP_ROSTER_UPDATE") end)
        pcall(function() self._eventFrame:UnregisterEvent("PLAYER_ENTERING_WORLD") end)
        pcall(function() self._eventFrame:UnregisterEvent("PLAYER_REGEN_DISABLED") end)
    end

    -- Stop timers and clear session state locally
    self:StopHeartbeatSender("Disable")
    self:StopHeartbeatMonitor("Disable")

    if self.state and (self.state.active or self.state.sessionId) then
        self:_ResetSessionState("Disable")
    end
end

-- Function Update runtime config (jitter, timeouts, retry counts).
-- @param cfg table Config fields to override.
-- @return nil
function Sync:SetConfig(cfg)
    if type(cfg) ~= "table" then return end
    self.cfg = self.cfg or {}
    for k, v in pairs(cfg) do
        self.cfg[k] = v
    end
end

-- Function Return current runtime config.
-- @param none
-- @return table Current config.
function Sync:GetConfig()
    self.cfg = self.cfg or {}
    return self.cfg
end

-- Function Returns whether an SF Loot Helper session is currently active.
-- @param none
-- @return boolean True if active, false otherwise.
function Sync:IsSessionActive()
    if not (self.state and self.state.active) then return false end
    if self:GetGroupDistribution() then return true end

    -- If we aren't grouped, enforce invariant
    self:_EnforceGroupedSessionActive("IsSessionActive")
    return false
end

-- Function Returns current sessionId (or nil).
-- @param none
-- @return string|nil Current sessionId.
function Sync:GetSessionId()
    return self:IsSessionActive() and self.state.sessionId or nil
end

-- Function Returns active session profileId (or nil).
-- @param none
-- @return string|nil Current session profileId.
function Sync:GetSessionProfileId()
    return self:IsSessionActive() and self.state.profileId or nil
end

-- Function Returns whether the current session has successfully announced SES_START.
-- Successful local StartSession() is not sufficient; the CONTROL send must have been accepted.
-- @param sessionId string|nil When provided, also require this session id.
-- @return boolean
function Sync:HasAnnouncedCurrentSession(sessionId)
    if not (self.state and self.state.active) then
        return false
    end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then
        return false
    end
    if sessionId ~= nil and sessionId ~= self.state.sessionId then
        return false
    end
    return self.state._sessionAnnounced == self.state.sessionId
end

-- Function Returns current coordinator "Name-Realm" (or nil).
-- @param none
-- @return string|nil Current coordinator.
function Sync:GetCoordinator()
    return self:IsSessionActive() and self.state.coordinator or nil
end

-- Function Returns current coordinator epoch (or nil).
-- @param none
-- @return number|nil Current coordinator epoch.
function Sync:GetCoordEpoch()
    return self:IsSessionActive() and self.state.coordEpoch or nil
end

-- Function Returns helpers list (array of "Name-Realm").
-- @param none
-- @return table Helpers list.
function Sync:GetHelpers()
    if not self:IsSessionActive() then return {} end
    return self.state.helpers or {}
end

-- Function Request a fresh member sync check with the current session coordinator.
-- Reuses the normal join-status comparison flow so profile snapshots and missing logs
-- are requested only when needed, and can also report that data is already in sync.
-- @param reason string|nil Human-readable reason for the request.
-- @return boolean success, string statusOrReason
function Sync:RequestManualSync(reason)
    if not self:IsSessionActive() then
        return false, "no active session"
    end

    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return false, "no coordinator"
    end

    if self.state.isCoordinator then
        return false, "is coordinator"
    end

    local profileId = self.state.profileId
    if type(profileId) ~= "string" or profileId == "" then
        return false, "no profile"
    end

    local outcome = "already_synced"
    local profile = self:FindLocalProfileById(profileId)

    if not profile then
        if self.state._profileReqInFlight == self.state.sessionId then
            outcome = "profile_sync_in_progress"
        else
            outcome = "profile_sync_requested"
        end
    else
        local localContig = self:ComputeContigAuthorMax(profileId)
        local remoteAuthorMax = self.state.authorMax or {}
        local missing = self:ComputeMissingLogRequests(localContig, remoteAuthorMax, self:ComputeAuthorMax(profileId)) or {}
        self:_BindSessionWindowEvidence(missing)

        if #missing > 0 then
            local hasNewRequests = false
            for _, range in ipairs(missing) do
                if type(range) == "table" then
                    local author = range.author
                    local fromCounter = range.fromCounter
                    local toCounter = range.toCounter
                    if type(author) == "string"
                        and type(fromCounter) == "number"
                        and type(toCounter) == "number"
                        and not self:_HasOutstandingLogRangeRequest(profileId, author, fromCounter, toCounter, range.exactAuthor == true)
                    then
                        hasNewRequests = true
                        break
                    end
                end
            end

            outcome = hasNewRequests and "log_sync_requested" or "log_sync_in_progress"
        end

        if self.ComputeWindowMismatchRequests then
            local integrity = self:ComputeWindowMismatchRequests(profileId, self.state.authorWindowSummary or {}, localContig) or {}
            local integrityNew = false
            local integrityAny = false
            for _, range in ipairs(integrity) do
                if type(range) == "table"
                    and type(range.author) == "string"
                    and type(range.fromCounter) == "number"
                    and type(range.toCounter) == "number"
                then
                    integrityAny = true
                    if not self:_HasOutstandingLogRangeRequest(profileId, range.author, range.fromCounter, range.toCounter, true, true) then
                        integrityNew = true
                        break
                    end
                end
            end
            if integrityNew then
                outcome = "log_sync_requested"
            elseif integrityAny and outcome == "already_synced" then
                outcome = "log_sync_in_progress"
            end
        end
    end

    if outcome == "already_synced" and profile and self.ExternalRowRepairStatus then
        local external = self:ExternalRowRepairStatus()
        if external == "needed" then
            -- Safe mode registers no external-row request, so none is claimed.
            -- A later heartbeat or manual sync asks once bulk is allowed.
            outcome = self:IsBulkTransferAllowed() and "log_sync_requested" or "safe_mode"
        elseif external == "in_progress" then
            outcome = "log_sync_in_progress"
        end
    end

    self.state._sentJoinStatusForSessionId = nil
    self.state._sentJoinStatusType = nil
    self.state._userSyncGeneration = (tonumber(self.state._userSyncGeneration) or 0) + 1
    self.state._userSyncRegisteredCount = 0
    self.state._userSyncRegisterRejected = nil
    self.state._userInitiatedSync = true
    self:SendJoinStatus()
    self.state._userInitiatedSync = nil

    if outcome == "safe_mode" then
        if SF.Debug then
            SF.Debug:Info("SYNC", "Manual sync not started: safe mode (reason=%s)", tostring(reason or "manual_sync"))
        end
        return false, outcome
    end

    if (outcome == "profile_sync_requested" or outcome == "log_sync_requested")
        and (tonumber(self.state._userSyncRegisteredCount) or 0) == 0
        and self.state._userSyncRegisterRejected == true
    then
        if SF.PrintWarning then
            SF:PrintWarning("Synchronization did not start. Too many sync requests are already in progress.")
        end
        return false, "sync_busy"
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Manual sync requested with coordinator (profileId=%s, outcome=%s, reason=%s)",
            tostring(profileId), tostring(outcome), tostring(reason or "manual_sync"))
    end

    return true, outcome
end

-- Function Set whether session safe mode is enabled.
-- @param enabled boolean True to enable, false to disable.
-- @param reason string|nil Human-readable reason for change.
-- @param setBy string|nil "Name-Realm" of who set it (defaults to self)
-- @return boolean success, string|nil errorReason
function Sync:SetSessionSafeModeEnabled(enabled, reason, setBy)
    if not(self.state and self.state.active and self.state.isCoordinator) then
        return false, "not coordinator"
    end

    -- Coordinator must be admin (defensive in case of future changes)
    local me = self:_SelfId()
    if not self:IsSenderAuthorized(self.state.profileId, me) then
        return false, "not authorized"
    end

    enabled = (enabled == true)

    local sm = self:_EnsureSafeModeState()
    if (sm.sessionEnabled == true) == enabled then
        return true, "no_change"
    end

    sm.sessionEnabled = enabled
    sm.sessionRev = (tonumber(sm.sessionRev) or 0) + 1
    sm.sessionSetBy = setBy or me
    sm.sessionSetAt = self:_Now()
    sm.sessionReason = reason or (enabled and "enabled" or "disabled")

    self:_RecomputeSafeMode("session_set_by_coordinator:" .. tostring(reason or "manual"))

    local dist = self:_EnforceGroupedSessionActive("SetSessionSafeModeEnabled")
    if dist and SF.LootHelperComm then
        local payload = {
            sessionId   = self.state.sessionId,
            profileId   = self.state.profileId,
            coordinator = self.state.coordinator,
            coordEpoch  = self.state.coordEpoch,
            safeMode    = self:_GetSessionSafeModePayload(),
        }
        SF.LootHelperComm:Send(
            "CONTROL",
            self.MSG.SAFE_MODE_SET,
            payload,
            dist,
            nil,
            "ALERT"
        )
    end

    return true, nil
end

-- Function Request to set session safe mode (admin entrypoint).
-- @param enabled boolean True to enable, false to disable.
-- @param reason string|nil Human-readable reason for change.
-- @return boolean success, string|nil errorReason
function Sync:RequestSessionSafeMode(enabled, reason)
    if not (self.state and self.state.active) then return false, "no active session" end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then return false, "no coordinator" end

    enabled = (enabled == true)

    -- If we have the profile locally, enforce admin gate locally too.
    local me = self:_SelfId()
    if self:FindLocalProfileById(self.state.profileId) then
        if not self:IsSenderAuthorized(self.state.profileId, me) then
            return false, "not authorized"
        end
    end

    if self.state.isCoordinator then
        return self:SetSessionSafeModeEnabled(enabled, reason, me)
    end

    if not SF.LootHelperComm then return false, "comm not available" end

    local payload = {
        sessionId   = self.state.sessionId,
        profileId   = self.state.profileId,
        coordinator = self.state.coordinator,
        coordEpoch  = self.state.coordEpoch,
        
        enabled     = enabled,
        reason      = reason,
        requestedBy = me,
        requestedAt = self:_Now(),
    }

    SF.LootHelperComm:Send(
        "CONTROL",
        self.MSG.SAFE_MODE_REQ,
        payload,
        "WHISPER",
        self.state.coordinator,
        "ALERT"
    )

    return true, nil
end

-- Function Toggle session safe mode enabled state.
-- @param reason string|nil Human-readable reason for change.
-- @return boolean success, string|nil errorReason
function Sync:ToggleSessionSafeMode(reason)
    local sm = self:_EnsureSafeModeState()
    return self:RequestSessionSafeMode(not (sm.sessionEnabled == true), reason or "toggle")
end

-- Function Called when group/raid roster changes. If someone joins and a session is already started, send them the info the equivalent of SES_REANNOUNCE
-- @param none
-- @return nil
function Sync:OnGroupRosterUpdate()
    -- Always keep per roster fresh
    self:UpdatePeersFromRoster()
    self:TryRestorePersistedSession("OnGroupRosterUpdate")

    if not self:_EnforceGroupedSessionActive("OnGroupRosterUpdate") then return end

    self:_ReannounceRestoredSessionIfNeeded()

    -- Only the coordinator does late-join announcements
    if not(self.state and self.state.active and self.state.isCoordinator) then return end
    if not SF.LootHelperComm then return end

    -- Don't do anything until we've actually announced the session at least once
    if self.state._sessionAnnounced ~= self.state.sessionId then
        return
    end

    local sid = self.state.sessionId
    local profileId = self.state.profileId
    if type(sid) ~= "string" or sid == "" then return end
    if type(profileId) ~= "string" or profileId == "" then return end

    local me = self:_SelfId()

    -- Build a single payload to reuse
    self:_RefreshAdvertisedAuthorMax(profileId)
    local payload = {
        sessionId   = sid,
        profileId   = profileId,
        coordinator = self.state.coordinator,
        coordEpoch  = self.state.coordEpoch,
        authorMax   = self.state.authorMax,
        helpers     = self.state.helpers or {},
        safeMode    = self:_GetSessionSafeModePayload(),
    }
    if self._AttachRCConfigGeneration then
        self:_AttachRCConfigGeneration(payload, profileId)
    end
    if self._AttachConsumablesDescriptor then
        self:_AttachConsumablesDescriptor(payload, profileId)
    end
    -- An announcement without the digest would erase the one a client holds.
    if self._AttachExternalRowDigest then
        self:_AttachExternalRowDigest(payload, profileId)
    end

    -- Find targets who are in-group but haven't been announced to for this sessionId
    local targets = {}
    for name, peer in pairs(self.state.peers or {}) do
        if peer and peer.inGroup and name ~= me then
            if peer._lastSessionAnnounced ~= sid then
                if peer.online ~= false then
                    table.insert(targets, name)
                end
            end
        end
    end

    if #targets == 0 then return end
    table.sort(targets)

    -- Send with small jitter to avoid a burst if multiple join at once
    for _, target in ipairs(targets) do
        local dest = target -- capture safely per iteration
        self:RunWithJitter(0, 250, function()
            -- Ensure still the same session and we are still coordinator
            if not (self.state.active and self.state.isCoordinator) then return end
            if self.state.sessionId ~= sid then return end
            if not SF.LootHelperComm then return end

            local earlyPrepAttach = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
            if earlyPrepAttach and earlyPrepAttach.AttachToPayload then
                earlyPrepAttach:AttachToPayload(payload)
            end

            local okSend = SF.LootHelperComm:Send(
                "CONTROL",
                self.MSG.SES_REANNOUNCE,
                payload,
                "WHISPER",
                dest,
                "ALERT"
            )

            local peer = self:GetPeer(dest)
            if peer then
                peer._lastSessionAnnounced = sid
            end

            if SF.Debug then
                SF.Debug:Info("SYNC", "Late joiner announce: SES_REANNOUNCE -> %s (ok=%s)", tostring(target), tostring(okSend))
            end
        end)
    end

    -- Keep heartbeat sender correct based on current roster/distribution/coordinator status
    self:EnsureHeartbeatSender("OnGroupRosterUpdate")
    self:EnsureHeartbeatMonitor("OnGroupRosterUpdate")
end

-- Function Called when player enters world (reload, zone change, ect.)
-- @param none
-- @return nil
function Sync:OnPlayerEnteringWorld()
    self:UpdatePeersFromRoster()
    self:TryRestorePersistedSession("PLAYER_ENTERING_WORLD")

    local dist = self:_EnforceGroupedSessionActive("PLAYER_ENTERING_WORLD")
    if not dist then return end

    self:_ReannounceRestoredSessionIfNeeded()

    self:EnsureHeartbeatSender("PLAYER_ENTERING_WORLD")
    self:EnsureHeartbeatMonitor("PLAYER_ENTERING_WORLD")
end

-- Function Called when player enters combat.
-- @param none
-- @return nil
function Sync:OnPlayerRegenDisabled()
    -- Only meaningful if we are in an active session
    if not (self.state and self.state.active) then return end

    -- 1) USER-SCOPED auto LOCAL safe mode on combat
    if self:GetAutoLocalSafeModeOnCombatEnabled() then
        local sm = self:_EnsureSafeModeState()
        if sm.localEnabled ~= true then
            self:SetLocalSafeModeEnabled(true, "combat_auto_enable")
        end
    end

    -- 2) PROFILE-SCOPED auto SESSION safe mode on combat (coordinator-only)
    if not (
        self.state
        and self.state.active
        and self.state.isCoordinator
        and self.cfg
        and self.cfg.autoSessionSafeModeOnCombat == true
    ) then return end

    local sm = self:_EnsureSafeModeState()
    if sm.sessionEnabled == true then return end

    self:SetSessionSafeModeEnabled(true, "combat_auto_enable", self:_SelfId())
end

-- Function Start a new SF Loot Helper session as coordinator (Sequence 1 -> 2).
-- @param profileId string Stable profile id to use for this session
-- @param opts table|nil Optional: forceStart, skipPrompt, customHelpers, ect.
-- @return string sessionId
function Sync:StartSession(profileId, opts)
    opts = opts or {}
    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsActive and Imp:IsActive() then
        if SF.PrintError then SF:PrintError("Cannot start a session while previewing as a non-admin.") end
        return nil
    end

    local dist = self:_EnforceGroupedSessionActive("StartSession")
    if not dist then
        if SF.PrintError then SF:PrintError("Cannot start session: not in a group/raid.") end
        return nil
    end

    local ok, why = self:CanSelfCoordinate(profileId)
    if not ok then
        if SF.PrintError then
            SF:PrintError(("Cannot start session: %s"):format(tostring(why or "unknown reason")))
        end
        return nil
    end

    -- Validate coordinator has profile loaded locally before starting session
    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        if SF.PrintError then
            SF:PrintError("Cannot start session: profile not loaded locally")
        end
        return nil
    end

    local me = self:_SelfId()
    local sessionId = self:_NextNonce("SES")
    local epoch = self:_Now()
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(self.state.coordinator, me)
    end

    -- Reset state
    self.state.adminStatuses = {}
    self.state._adminConvergence = nil
    self.state._bisRestoreBackfillHold = nil
    self.state._suppressedBisOutcomes = nil
    self.state._suppressedBisByLogId = nil
    self.state.handshake = nil
    self.state.helpers = {}

    self.state.active = true
    self.state.sessionId = sessionId
    self.state.profileId = profileId
    self.state.coordinator = me
    self.state.coordEpoch = epoch
    self.state.isCoordinator = true
    self.state.rcConfigSeq = tonumber(profile._rcConfigSeq) or 0
    self.state._sessionAnnounced = nil
    self.state._reannounceRetry = nil
    self.state._reannounceExhaustedFor = nil
    self.state._sessionStartFailedFor = nil
    self:_PersistSessionState("StartSession")

    self:_ResetSessionSafeMode("StartSession")
    self:_ResetLocalSafeMode("StartSession")

    -- Canonicalize derived member state before announcing session.
    self:RebuildProfile(profileId, "session_start_coordinator")
    if self._OnBecameConsumablesCoordinator then
        self:_OnBecameConsumablesCoordinator(false, "StartSession")
    end
    -- A stale admin list can pass CanSelfCoordinate and then lose that
    -- authority when history is rebuilt. The session has not been announced.
    -- Do not mark backfill, record this peer as an admin, or start convergence.
    if not (self.state.active and self.state.sessionId == sessionId and self.state.isCoordinator == true) then
        if self.state.active then
            self:_ResetSessionState("start_authorization_revoked")
        end
        if SF.PrintError then
            SF:PrintError("Cannot start session: you are not an admin for this profile")
        end
        return nil
    end
    if profile.NormalizePersistedLegacyBonusRolls then
        profile:NormalizePersistedLegacyBonusRolls()
    end
    -- Write missing outcomes only after admin convergence merges peer history.
    self.state._bisBackfillPendingReason = "StartSession"

    self:UpdatePeersFromRoster()
    self:TouchPeer(me, { inGroup = true, isAdmin = true })
    if self._ClearConsumablesCapability then
        self:_ClearConsumablesCapability()
    end

    if SF.Debug then
        SF.Debug:Info("SYNC_SESSION", "Session start (role=coordinator sessionId=%s profileId=%s coordinator=%s pointsSource=derived_logs)",
            tostring(sessionId), tostring(profileId), tostring(me))
    end
    self:LogSessionPointsSummary(profileId, "coordinator_start")

    self:BeginAdminConvergence(sessionId, profileId)

    return sessionId
end

-- Function Reset all session state (called on EndSession and internal resets).
-- @param reason string|nil Human-readable reason for reset.
-- @return nil
function Sync:_ResetSessionState(reason)
    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.OnSessionReset then
        earlyPrep:OnSessionReset(reason)
    end
    if SF.ConsumablesVerification and SF.ConsumablesVerification.ClearSessionClusters then
        SF.ConsumablesVerification.ClearSessionClusters()
    end
    -- Stale review rows can reuse clusterIds (cl:1) after reset; clear the UI cache.
    self._consumablesReviewSummary = nil
    self._consumablesReviewSummaryAt = nil
    self._consumablesObsFlushScheduled = nil

    if SF.Debug then
        local outstandingReqCount = 0
        if type(self.state.requests) == "table" then
            for _ in pairs(self.state.requests) do outstandingReqCount = outstandingReqCount + 1 end
        end
        SF.Debug:Info("SYNC", "Resetting session state (reason=%s, hadSession=%s, sessionId=%s, coordinator=%s, outstandingRequests=%d)",
            tostring(reason), tostring(self.state.active), tostring(self.state.sessionId),
            tostring(self.state.coordinator), outstandingReqCount)
    end

    -- Unaccepted in-session RC proposals die with the session. Capture the
    -- profile before session identity is cleared. Dirty out-of-session drafts
    -- are left in place for the next starter mint / equal-generation converge.
    do
        local endingProfileId = self.state.profileId
        local endingProfile = nil
        if type(endingProfileId) == "string" and endingProfileId ~= "" and self.FindLocalProfileById then
            endingProfile = self:FindLocalProfileById(endingProfileId)
        end
        if endingProfile and endingProfile.DiscardInSessionRCProposal then
            endingProfile:DiscardInSessionRCProposal(reason or "session ended")
        elseif endingProfile and endingProfile._rcConfigDirty ~= true then
            endingProfile._pendingRCLootCouncilIntegration = nil
        end
        -- A paused backfill job belongs to this session. Leaving it on the
        -- profile makes the next session reuse it, discard it for the old
        -- session id, and never build a replacement scan.
        if endingProfile and endingProfile.ClearTransientAutomaticBisBackfill then
            endingProfile:ClearTransientAutomaticBisBackfill()
        end
    end

    -- Cancel outstanding request timers and clear requests
    if type(self.state.requests) == "table" then
        for _, req in pairs(self.state.requests) do
            self:_CancelRequestTimer(req)
        end
    end

    self.state.requests = {}

    -- Clear convergence + handshake bookkeeping
    self.state._adminConvergence = nil
    self.state.adminStatuses = {}
    self.state.handshake = nil

    if self._ClearConsumablesCapability then
        self:_ClearConsumablesCapability()
    end

    -- Clear session identity
    self.state.active = false
    self.state.sessionId = nil
    self.state.profileId = nil
    self.state.coordinator = nil
    self.state.coordEpoch = nil
    self.state.isCoordinator = false
    self.state.rcConfigSeq = nil
    self.state._restoredSessionNeedsReannounce = false
    self.state._bisRestoreBackfillHold = nil
    self.state._bisBackfillPendingReason = nil
    self.state._suppressedBisOutcomes = nil
    self.state._suppressedBisByLogId = nil
    self.state.externalRowsRemote = nil
    self.state.externalRowPulls = nil
    self.state.externalRowPullScheduled = nil
    self.state.externalRowServes = nil
    self.state.externalRowSends = nil

    -- Clear session metadata
    self.state.helpers = {}
    self.state.authorMax = {}
    self.state.authorWindowSummary = {}

    -- Clear dedupe/flags
    self.state._sentJoinStatusForSessionId = nil
    self.state._sentJoinStatusType = nil
    self.state._profileReqInFlight = nil
    self.state._noProfileTargetWarnedFor = nil
    self.state._noLogTargetWarnedFor = nil
    self.state._noIntegrityTargetWarnedFor = nil
    self.state.pendingProfileSnapshot = nil
    self.state._userSyncFailureNoted = nil
    self.state._userInitiatedSync = nil
    self.state._userSyncGeneration = nil
    self.state._userSyncRegisteredCount = nil
    self.state._userSyncRegisterRejected = nil
    self.state._hadAuthorizedRoute = nil
    self.state._diagOnce = nil
    self.state._coordinatorCatchUp = nil
    self.state.revokedRoutes = nil
    self.state._adminGrantServe = nil
    self.state._profileSnapshotServe = nil
    self.state._profileSnapshotBodyCache = nil
    self.state._newLogUnauthorizedWarned = nil
    self.state._unprovenCatchUpWarned = nil
    self.state._sameProfileRevokeScan = nil
    self.state._catchUpGrantScan = nil
    self.state._catchUpGrantScanOther = nil
    self.state._catchUpProofScan = nil
    self.state._sessionAnnounced = nil
    self.state._reannounceRetry = nil
    self.state._reannounceExhaustedFor = nil
    self.state._sessionDescriptorAt = nil

    -- Clear gap repair cooldowns
    self.state.gapRepair = nil
    self.state._pendingMutationAdvertisement = nil
    self.state.repairQueue = { order = {}, items = {} }

    if self.StopRepairConvergence then
        self:StopRepairConvergence("ResetSessionState")
    end
    self.state.convergence = { tickerHandle = nil, kickHandle = nil, lastDrainAt = nil }

    -- Clear per-peer "announced" marker + joinStatus (keeps peers table but removes stale session info)
    for _, peer in pairs(self.state.peers or {}) do
        peer.joinStatus = nil
        peer.joinReportedAt = nil
        peer._lastSessionAnnounced = nil
    end

    -- Reset session-wide safe mode and local (session-scoped) safe mode
    self:_ResetSessionSafeMode("ResetSessionState")
    self:_ResetLocalSafeMode("ResetSessionState")

    if self._ClearIdentitySessionBookkeeping then
        self:_ClearIdentitySessionBookkeeping(reason or "ResetSessionState")
    end

    -- Clear heartbeat state and stop any heartbeat timer/ticker
    do
        local hb = self.state.heartbeat
        if type(hb) == "table" then
            if hb.heartbeatTimerHandle and hb.heartbeatTimerHandle.Cancel then
                pcall(function() hb.heartbeatTimerHandle:Cancel() end)
            end
            hb.heartbeatTimerHandle = nil

            if hb.monitorTimerHandle and hb.monitorTimerHandle.Cancel then
                pcall(function() hb.monitorTimerHandle:Cancel() end)
            end
            hb.monitorTimerHandle = nil

            hb.lastHeartbeatAt = nil
            hb.lastCoordMessageAt = nil
            hb.missedHeartbeats = 0
            hb.takeoverAttemptedAt = nil
            hb.lastCatchupAt = nil
        end
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Session state reset (reason: %s)", tostring(reason or "unknown"))
    end

    self:_ClearPersistedSessionState(reason or "ResetSessionState")
end

-- Function End the active session (optional broadcast).
-- @param reason string|nil Human-readable reason ("raid ended", "manual", etc.)
-- @param broadcast boolean|nil True to broadcast session end, false to skip broadcast
-- @return nil
function Sync:EndSession(reason, broadcast)
    reason = reason or "ended"
    if not self.state.active then return false end
    
    -- Only coordinator should explicitly end session
    if not self.state.isCoordinator then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Non-coordinator attempted to end session")
        end
        return false
    end

    -- Default behavior:
    -- - Coordinator broadcasts unless explicitly disabled
    -- - Non-coordinator just clears local state
    if broadcast == nil then
        broadcast = self.state.isCoordinator == true
    end

    if SF.Debug then
        SF.Debug:Info("SYNC", "Ending session (reason=%s, broadcast=%s, wasCoordinator=%s)",
            tostring(reason), tostring(broadcast), tostring(self.state.isCoordinator))
    end

    -- A backfill may have written outcomes and yielded before this end.
    -- Advertise that frontier once, while this client is still coordinator,
    -- at the same ALERT priority as SES_END so the heartbeat cannot be
    -- overtaken and resurrect the session.
    if self.state.isCoordinator and SF.LootHelperComm and self.BroadcastSessionHeartbeat then
        local endingProfile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
        if endingProfile and endingProfile._autoBisFrontierPending then
            self:BroadcastSessionHeartbeat({ prio = "ALERT" })
            endingProfile._autoBisFrontierPending = nil
        end
    end

    local dist = self:_EnforceGroupedSessionActive("EndSession")

    if broadcast and self.state.isCoordinator and dist and SF.LootHelperComm then
        local payload = {
            sessionId   = self.state.sessionId,
            profileId   = self.state.profileId,
            coordinator = self.state.coordinator,
            coordEpoch  = self.state.coordEpoch,
            reason      = reason,
            endAt       = self:_Now(),
        }

        SF.LootHelperComm:Send("CONTROL", self.MSG.SES_END, payload, dist, nil, "ALERT")
    end

    -- Always end locally
    self:_ResetSessionState("local_end" .. tostring(reason))

    if SF.PrintInfo then
        SF:PrintInfo(("Loot Helper session ended (%s)."):format(tostring(reason)))
    end

    return true
end

-- Function Take over an existing session after raid leader changes (Sequence 4).
-- @param sessionId string Current session id to take over.
-- @param profileId string Session profile id.
-- @param reason string|nil Why takeover happened (Raid leader change, old coord offline, ect.)
-- @param opts table|nil Options: { rerunAdminConvergence = true/false }
-- @return nil
function Sync:TakeoverSession(sessionId, profileId, reason, opts)
    opts = opts or {}

    -- Replay from this function calls TakeoverSession again. That nested call
    -- must not publish a second takeover; the outer call commits after replay.
    if self._takeoverAuthRebuild then
        return false
    end

    local dist = self:_EnforceGroupedSessionActive("TakeoverSession")
    if not dist then return false end
    if type(sessionId) ~= "string" or sessionId == "" then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end

    -- CanSelfCoordinate reads the persisted admin list. History can already
    -- have demoted this client. Replay before coordinator state or
    -- COORD_TAKEOVER is published, and abort if that replay removes self.
    self._takeoverAuthRebuild = true
    if self.RebuildProfile then
        self:RebuildProfile(profileId, "takeover")
    end
    self._takeoverAuthRebuild = nil

    local ok, why = self:CanSelfCoordinate(profileId)
    if not ok then
        if SF.PrintError then
            SF:PrintError(("Cannot takeover session: %s"):format(tostring(why or "unknown reason")))
        end
        return false
    end

    -- Clear convergence state so we don't inherit stale admin statuses / pending convergence
    self.state.adminStatuses = {}
    self.state._adminConvergence = nil
    self.state._bisRestoreBackfillHold = nil
    self.state.handshake = nil
    self.state._sessionAnnounced = nil
    self.state._reannounceRetry = nil
    self.state._reannounceExhaustedFor = nil
    self.state.containedExactWindows = {}

    local me = self:_SelfId()
    local oldEpoch = tonumber(self.state.coordEpoch) or 0
    if self._RememberUnprovenCatchUpRelease then
        self:_RememberUnprovenCatchUpRelease(self.state.coordinator, me)
    end

    self.state.active = true
    self.state.sessionId = sessionId
    self.state.profileId = profileId
    self.state.coordinator = me
    self.state.isCoordinator = true

    -- Ensure a strictly increasing epoch before Early Preparation adopts
    -- transferred warning claims. Adopting under the predecessor epoch lets the
    -- following persist path expire those leases immediately.
    local newEpoch = self:_Now()
    if newEpoch <= oldEpoch then
        newEpoch = oldEpoch + 1
    end
    self.state.coordEpoch = newEpoch

    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.Notify then
        earlyPrep:Notify("takeover")
    end

    -- Adopt this client's last accepted RC seq so the first post-takeover
    -- SET continues from local accepted state. Peers compare (coordEpoch, seq),
    -- so a colliding seq after a missed SET is still accepted under the new epoch.
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if profile then
        self.state.rcConfigSeq = tonumber(profile._rcConfigSeq) or 0
        if profile.NormalizePersistedLegacyBonusRolls then
            profile:NormalizePersistedLegacyBonusRolls()
        end
    end
    self:_PersistSessionState("TakeoverSession")

    if SF.Debug then
        SF.Debug:Info("SYNC", "Takeover session (sessionId=%s, profileId=%s, reason=%s, oldEpoch=%s, newEpoch=%s)",
            tostring(sessionId), tostring(profileId), tostring(reason), tostring(oldEpoch), tostring(newEpoch))
    end

    self:UpdatePeersFromRoster()
    self:TouchPeer(me, { inGroup = true, isAdmin = true })

    -- Member requests may have been holding an empty route while the previous
    -- coordinator was still stored. Rebuild targets now that this client is coordinator.
    if self._RefreshOutstandingRequestTargets then
        self:_RefreshOutstandingRequestTargets()
    end

    self:BroadcastCoordinatorTakeover()

    if not opts.rerunAdminConvergence then
        self.state._bisBackfillPendingReason = nil
        if self.BackfillAutomaticBisOnPromotion then
            self:BackfillAutomaticBisOnPromotion(false, "TakeoverSession")
        end
        if self._OnBecameConsumablesCoordinator then
            self:_OnBecameConsumablesCoordinator(false, "TakeoverSession")
        end
        self:ReannounceSession()
        return true
    end

    self.state._bisBackfillPendingReason = "TakeoverSession"

    -- Rerun admin convergence, but finish with SES_REANNOUNCE instead of SES_START
    self:BeginAdminConvergence(sessionId, profileId, {
        onComplete = function()
            self:ReannounceSession()
        end
    })

    return true
end

local REANNOUNCE_RETRY_MAX = 3
local REANNOUNCE_RETRY_DELAY = 2

-- Arm one retry after a rejected SES_REANNOUNCE. One timer at a time, and only
-- while this client is still coordinator of that unannounced session.
-- @param sessionId string
-- @return string "schedule"|"wait"|"stop"|"exhausted"
function Sync:_ScheduleReannounceRetry(sessionId)
    if type(sessionId) ~= "string" or sessionId == "" then
        return "stop"
    end
    self.state = self.state or {}
    local retry = self.state._reannounceRetry
    local attempts = 0
    local pending = false
    if type(retry) == "table" and retry.sessionId == sessionId then
        attempts = tonumber(retry.attempts) or 0
        pending = retry.pending == true
    end
    local decision = "stop"
    if type(Sync.ReannounceRetryDecision) == "function" then
        decision = Sync.ReannounceRetryDecision(
            self.state.active == true,
            self.state.isCoordinator == true,
            sessionId,
            self.state._sessionAnnounced,
            attempts,
            pending,
            REANNOUNCE_RETRY_MAX
        )
    end
    if decision ~= "schedule" then
        return decision
    end
    if type(self.RunAfter) ~= "function" then
        return "exhausted"
    end
    local scheduledAttempt = attempts + 1
    self.state._reannounceRetry = {
        sessionId = sessionId,
        attempts = scheduledAttempt,
        pending = true,
    }
    self:RunAfter(REANNOUNCE_RETRY_DELAY, function()
        local state = self.state
        local current = state and state._reannounceRetry
        if type(current) ~= "table" or current.sessionId ~= sessionId or current.attempts ~= scheduledAttempt then
            return
        end
        current.pending = false
        if state.active ~= true or state.isCoordinator ~= true or state.sessionId ~= sessionId then
            state._reannounceRetry = nil
            return
        end
        if state._sessionAnnounced == sessionId then
            state._reannounceRetry = nil
            return
        end
        if self.ReannounceSession then
            self:ReannounceSession()
        end
    end)
    return "schedule"
end

-- Terminal path after SES_REANNOUNCE retries are exhausted. Early Preparation
-- stays closed (send was never accepted). Heartbeat and handshake finalization
-- still run so the coordinator is not left silent with an open handshake.
-- @param sessionId string
-- @return nil
function Sync:_HandleExhaustedReannounce(sessionId)
    if type(sessionId) ~= "string" or sessionId == "" then
        return
    end
    local state = self.state
    if type(state) ~= "table" then
        return
    end
    if state.active ~= true or state.isCoordinator ~= true or state.sessionId ~= sessionId then
        return
    end
    if state._sessionAnnounced == sessionId then
        return
    end
    state._reannounceRetry = nil
    state._reannounceExhaustedFor = sessionId
    if SF.Debug then
        SF.Debug:Error("SYNC", "SES_REANNOUNCE retries exhausted (sessionId=%s); heartbeat continues without early preparation",
            tostring(sessionId))
    end
    local sid = sessionId
    if type(self.RunAfter) == "function" and type(self.FinalizeHandshakeWindow) == "function" then
        self:RunAfter(self.cfg.handshakeCollectSec or 3, function()
            if not self.state.active or not self.state.isCoordinator then return end
            if self.state.sessionId ~= sid then return end
            self:FinalizeHandshakeWindow()
        end)
    else
        state.handshake = nil
    end
    if self.EnsureHeartbeatSender then
        self:EnsureHeartbeatSender("ReannounceExhausted")
    end
end

-- Function Re-announce session state to raid (typically after takeover or helper refresh).
-- @param none
-- @return nil
function Sync:ReannounceSession()
    if not self.state.active or not self.state.isCoordinator then return end
    if self._ProfileAuthorizationKnown and self:_ProfileAuthorizationKnown()
        and not self:IsSenderAuthorized(self.state.profileId, self:_SelfId())
    then
        if self.RelinquishUnauthorizedCoordination then
            self:RelinquishUnauthorizedCoordination("reannounce_not_authorized")
        end
        return
    end

    local dist = self:_EnforceGroupedSessionActive("ReannounceSession")
    if not dist then return end
    if not SF.LootHelperComm then return end

    local profileId = self.state.profileId
    self:_RefreshAdvertisedAuthorMax(profileId)

    local payload = {
        sessionId   = self.state.sessionId,
        profileId   = profileId,
        coordinator = self.state.coordinator,
        coordEpoch  = self.state.coordEpoch,
        authorMax   = self.state.authorMax,
        helpers     = self.state.helpers or {},
        safeMode    = self:_GetSessionSafeModePayload(),
    }
    if self._AttachRCConfigGeneration then
        self:_AttachRCConfigGeneration(payload, profileId)
    end
    local earlyPrepAttach = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrepAttach and earlyPrepAttach.AttachToPayload then
        earlyPrepAttach:AttachToPayload(payload)
    end

    local announcedProfile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if announcedProfile and self.BroadcastConsumablesConfig then
        self:BroadcastConsumablesConfig(announcedProfile)
    end
    if self._AttachConsumablesDescriptor then
        self:_AttachConsumablesDescriptor(payload, profileId)
    end
    if self._AttachExternalRowDigest then
        self:_AttachExternalRowDigest(payload, profileId)
    end

    if SF.Debug then
        local helpersCount = type(self.state.helpers) == "table" and #self.state.helpers or 0
        local authorMaxCount = 0
        if type(self.state.authorMax) == "table" then
            for _ in pairs(self.state.authorMax) do authorMaxCount = authorMaxCount + 1 end
        end
        local safeModeEnabled = self:IsSessionSafeModeEnabled()
        SF.Debug:Info("SYNC", "Reannouncing session (sessionId=%s, profileId=%s, coordinator=%s, epoch=%s, helpers=%d, authorMaxAuthors=%d, safeMode=%s)",
            tostring(self.state.sessionId), tostring(profileId), tostring(self.state.coordinator),
            tostring(self.state.coordEpoch), helpersCount, authorMaxCount, tostring(safeModeEnabled))
    end

    self:_PersistSessionState("ReannounceSession")

    -- restart handshake bookkeeping window
    self.state.handshake = {
        sessionId   = self.state.sessionId,
        startedAt   = self:_Now(),
        deadlineAt  = self:_Now() + (self.cfg.handshakeCollectSec or 3),
        replies     = {},
    }

    local sendOk = SF.LootHelperComm:Send("CONTROL", self.MSG.SES_REANNOUNCE, payload, dist, nil, "ALERT") and true or false
    local accepted = false
    if type(Sync.ApplySesStartSendResult) == "function" then
        accepted = Sync.ApplySesStartSendResult(self.state, self.state.sessionId, sendOk) and true or false
    elseif sendOk and self.state and self.state.active == true and type(self.state.sessionId) == "string" and self.state.sessionId ~= "" then
        -- The shared helper is loaded with admin convergence. Keep the same
        -- send-accepted boundary if this file is exercised before that module.
        self.state._sessionAnnounced = self.state.sessionId
        accepted = true
    end
    if not accepted then
        if SF.Debug then
            SF.Debug:Error("SYNC", "SES_REANNOUNCE send was not accepted (sessionId=%s); early preparation stays closed",
                tostring(self.state.sessionId))
        end
        local decision = "stop"
        if self._ScheduleReannounceRetry then
            decision = self:_ScheduleReannounceRetry(self.state.sessionId)
        end
        if decision == "exhausted" and self._HandleExhaustedReannounce then
            self:_HandleExhaustedReannounce(self.state.sessionId)
        end
        return
    end

    self.state._reannounceRetry = nil
    self.state._reannounceExhaustedFor = nil
    -- Mark that we've announced this session at least once (used by OnGroupRosterUpdate)
    self.state._sessionAnnounced = self.state.sessionId
    self:_MarkRosterAnnounced(self.state.sessionId)
    local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
    if earlyPrep and earlyPrep.Notify then
        earlyPrep:Notify("session_reannounced")
    end
    
    if self._FlushUnsentConsumablesEvents and self.FindLocalProfileById then
        local announcedProfile = self:FindLocalProfileById(profileId)
        if announcedProfile then
            self:_FlushUnsentConsumablesEvents(announcedProfile)
            if self._FlushPendingConsumableObservations then
                self:_FlushPendingConsumableObservations(announcedProfile)
            end
        end
    end

    -- Start/re-ensure coordinator heartbeat sender (ticker)
    self:EnsureHeartbeatSender("ReannounceSession")

    local sid = self.state.sessionId
    self:RunAfter(self.cfg.handshakeCollectSec or 3, function()
        if not self.state.active or not self.state.isCoordinator then return end
        if self.state.sessionId ~= sid then return end
        self:FinalizeHandshakeWindow()
    end)
end
