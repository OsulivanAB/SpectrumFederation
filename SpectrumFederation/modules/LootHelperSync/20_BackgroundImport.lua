-- Builds a profile this client does not have yet from a PROFILE_SNAPSHOT in
-- small per-frame slices, then publishes it in one step.
--
-- Until then the profile is not stored anywhere, so nothing can read it half
-- built. A reload or logout drops the work and the session asks again.
-- Messages that need the profile wait behind it, in arrival order, but only if
-- their sender and session could be accepted. While they wait, a change of
-- session or coordinator waits behind them too, so it cannot reject them.

local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- These read or write the profile, so they wait for it.
local NEEDS_PROFILE = {
    "AUTH_LOGS",
    "NEW_LOG",
    "PROFILE_SNAPSHOT",
    "RC_CONFIG_SET",
    "RAID_CHECK_ILVL_SET",
    "CONSUMABLES_CONFIG",
    "CONSUMABLES_EVENT",
    "CONSUMABLES_OP",
    "CONSUMABLES_OBS_REPORT",
    "CONSUMABLES_REVIEW_REQ",
    "CONSUMABLES_REVIEW_SUMMARY",
    "CONSUMABLES_OBS_DECISION",
}

-- These change the session or who is in charge of it.
local CHANGES_AUTHORITY = {
    "SES_START",
    "SES_REANNOUNCE",
    "SES_HEARTBEAT",
    "SES_END",
    "COORD_TAKEOVER",
}

-- At most this many different announcements wait at once. Repeats share a
-- place, and anything past the limit is dropped: heartbeats announce again.
local MAX_QUEUED_AUTHORITY = 8

local function JobKey(profileId)
    return "profile:" .. tostring(profileId)
end

local function Matches(sync, names, msgType)
    for i = 1, #names do
        if sync.MSG[names[i]] == msgType then
            return true
        end
    end
    return false
end

-- Function True while a received snapshot for this profile is being built.
-- @param profileId string|nil
-- @return boolean
function Sync:IsProfileImportPending(profileId)
    local jobs = SF.LootJobs
    return jobs ~= nil and type(profileId) == "string" and jobs.HasJob(JobKey(profileId))
end

-- Function True while the session's profile is being received for the first time.
-- @return boolean
function Sync:IsReceivingSessionProfile()
    return self.state ~= nil and self.state.active == true
        and self:IsProfileImportPending(self.state.profileId)
end

-- Function Complete a pending import now, for a caller that cannot wait.
-- @param profileId string|nil
-- @return nil
function Sync:FinishProfileImport(profileId)
    local jobs = SF.LootJobs
    if jobs and type(profileId) == "string" then
        jobs.Finish(JobKey(profileId))
    end
end

-- Function Tell the UI that a profile being received appeared, finished,
-- failed or stopped being the session's.
-- @return nil
function Sync:_NotifyImportState()
    if SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
        SF.LootHelperEvents:NotifyDataChanged("SYNC:IMPORT_STATE")
    end
end

local function SameAuthority(sync, a, b)
    return a.sessionId == b.sessionId and a.profileId == b.profileId
        and a.coordEpoch == b.coordEpoch and sync:_SamePlayer(a.coordinator, b.coordinator)
end

-- True under the current authority or one a queued announcement would set.
local function UnderAny(sync, check)
    if check(sync.state) then return true end
    local queued = sync._queuedAuthority
    for i = 1, queued and #queued or 0 do
        if check(queued[i].authority) then return true end
    end
    return false
end

-- Function Apply an announcement now, or after the accepted messages that are
-- waiting. An announcement the handler would reject changes nothing.
-- @return boolean True when this function dealt with the message
function Sync:_OrderAuthorityMessage(sender, msgType, payload, handle)
    local jobs = SF.LootJobs
    local waiting = jobs.HasWaiting()
    if not waiting then
        if next(self._profileImports) == nil then return false end
        handle()
        self:_NotifyImportState()
        return true
    end

    local queued = self._queuedAuthority or {}
    self._queuedAuthority = queued
    if not self:_AuthoritySenderOk(msgType, sender, payload) then return false end
    local ending = msgType == self.MSG.SES_END
    -- The current coordinator repeating itself changes nothing: handle it now.
    if not ending and self.state.active and SameAuthority(self, payload, self.state) then
        return false
    end
    if not UnderAny(self, function(authority)
            return self:_AuthorityEpochOk(msgType, sender, payload, authority)
        end)
        or (self._RevokedRouteBlocksIncomingSession and self:_RevokedRouteBlocksIncomingSession(payload))
    then
        return false
    end

    for i = 1, #queued do
        local entry = queued[i]
        if entry.msgType == msgType and SameAuthority(self, entry.named, payload) then
            entry.handle = handle
            return true
        end
    end
    if #queued >= MAX_QUEUED_AUTHORITY then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Dropping %s from %s: too many announcements are waiting",
                tostring(msgType), tostring(sender))
        end
        return true
    end

    local named = {
        sessionId = payload.sessionId,
        profileId = payload.profileId,
        coordinator = payload.coordinator,
        coordEpoch = payload.coordEpoch,
    }
    local entry = {
        msgType = msgType,
        handle = handle,
        named = named,
        -- What the session would be after this applies. An end resets it.
        authority = ending and { active = false } or {
            active = true,
            sessionId = named.sessionId,
            profileId = named.profileId,
            coordinator = named.coordinator,
            coordEpoch = named.coordEpoch,
        },
    }
    queued[#queued + 1] = entry
    local function apply()
        for i = 1, #queued do
            if queued[i] == entry then
                table.remove(queued, i)
                break
            end
        end
        entry.handle()
        self:_NotifyImportState()
    end
    -- A full queue finishes everything first, so this then runs in order.
    if not jobs.Defer(jobs.TailKey(), apply) then
        apply()
    end
    return true
end

-- Function True when a message that needs the profile could still be accepted
-- under this authority. It only decides whether the message may wait: its
-- handler runs every check again at its turn. Without the profile, admin checks
-- use the list in the snapshot being imported.
-- @param sender string
-- @param msgType string
-- @param payload table Has a string profileId
-- @param authority table self.state, or what a queued announcement would set
-- @return boolean
function Sync:_MayWaitForProfile(sender, msgType, payload, authority)
    local MSG = self.MSG
    local coordinator = type(authority.coordinator) == "string"
        and self:_SamePlayer(sender, authority.coordinator) or false
    local selfCoordinates = type(authority.coordinator) == "string"
        and self:_SamePlayer(self:_SelfId(), authority.coordinator) or false

    if type(msgType) == "string" and msgType:find("^CONSUMABLES_") then
        local S = SF.ConsumablesSync
        if not (S and S.SessionEnvelopeOk(authority, payload) and self:IsRequesterInGroup(sender)) then
            return false
        end
        if msgType == MSG.CONSUMABLES_OP or msgType == MSG.CONSUMABLES_OBS_REPORT
            or msgType == MSG.CONSUMABLES_REVIEW_REQ
        then
            return selfCoordinates
        end
        return coordinator or selfCoordinates
    end

    if msgType == MSG.RC_CONFIG_SET or msgType == MSG.RAID_CHECK_ILVL_SET then
        return self:_SessionCoordinatorMessageOk(sender, payload, authority)
    end
    if not self:ValidateSessionPayload(payload, authority) then return false end

    if msgType == MSG.NEW_LOG then
        if type(payload.log) ~= "table" then return false end
        if coordinator or self:IsSenderAuthorized(payload.profileId, sender) then return true end
        local profile = self:FindLocalProfileById(payload.profileId)
        if profile then
            return profile.IsEffectiveOwner ~= nil and profile:IsEffectiveOwner(sender) == true
        end
        local admins = self._importAdmins and self._importAdmins[payload.profileId]
        for i = 1, admins and #admins or 0 do
            if self:_SamePlayer(admins[i], sender) then return true end
        end
        return false
    end

    -- Snapshots and log responses: the coordinator, a helper, a peer this
    -- client asked, or for a coordinator one of the profile's admins.
    local request = type(payload.requestId) == "string" and self.state.requests
        and self.state.requests[payload.requestId] or nil
    local trusted = coordinator or self:IsHelper(sender)
        or (request and self:_ResponderMapHas(request.inflightResponders, sender))
        or (selfCoordinates and self:IsSenderAuthorized(payload.profileId, sender))
    if msgType == MSG.PROFILE_SNAPSHOT then
        local meta = type(payload.snapshot) == "table" and payload.snapshot.meta
        return type(meta) == "table" and meta._profileId == payload.profileId
            and trusted and self:IsRequesterInGroup(sender)
            and not (request and self:_ResponderMapHas(request.revokedResponders, sender))
            and true or false
    end
    if msgType == MSG.AUTH_LOGS then
        return request ~= nil and type(payload.logs) == "table" and trusted and true or false
    end
    return false
end

-- An admitted log can make another admin, whose own logs may then arrive before
-- this one is applied.
function Sync:_NoteWaitingAdminGrant(profileId, log)
    local admins = self._importAdmins and self._importAdmins[profileId]
    if not admins or type(log) ~= "table" then return end
    local data = log._data or log.data
    local eventType = log._eventType or log.eventType
    local types = SF.LootLogEventTypes or {}
    if type(data) ~= "table" or type(data.member) ~= "string" then return end
    if eventType == types.ADMIN_ADDED
        or (eventType == types.ROLE_CHANGE and SF.MemberRoles and data.newRole == SF.MemberRoles.ADMIN)
    then
        admins[#admins + 1] = data.member
    end
end

-- Function Hold a routed message until the profile it needs is published.
-- @param sender string
-- @param msgType string
-- @param payload table
-- @param handle function Runs the message's handler
-- @return boolean True when the message was held, dropped or handled here
function Sync:_HoldForProfileImport(sender, msgType, payload, handle)
    local jobs = SF.LootJobs
    local imports = self._profileImports
    if not jobs or not imports then return false end

    if Matches(self, CHANGES_AUTHORITY, msgType) then
        return self:_OrderAuthorityMessage(sender, msgType, payload, handle)
    end

    local profileId = type(payload) == "table" and payload.profileId
    if type(profileId) ~= "string" or not Matches(self, NEEDS_PROFILE, msgType) then
        return false
    end

    local key = JobKey(profileId)
    local behindAuthority = self._queuedAuthority and self._queuedAuthority[1] and jobs.HasWaiting()
    if not behindAuthority and not jobs.IsPending(key) then
        return false
    end
    if not UnderAny(self, function(authority)
            return self:_MayWaitForProfile(sender, msgType, payload, authority)
        end)
    then
        -- Its handler rejects it now. A snapshot must not start a second or a
        -- blocking import meanwhile.
        return msgType == self.MSG.PROFILE_SNAPSHOT and jobs.HasJob(key)
    end

    local import = imports[profileId]
    if import and msgType == self.MSG.PROFILE_SNAPSHOT
        and payload.requestId == import.requestId
        and self:_SamePlayer(sender, import.sender)
    then
        return true
    end
    if msgType == self.MSG.NEW_LOG then
        self:_NoteWaitingAdminGrant(profileId, payload.log)
    end
    if behindAuthority then
        key = jobs.TailKey()
    end
    return jobs.Defer(key, handle)
end

-- Function Import a snapshot for a profile this client does not have, in slices.
-- @param sender string
-- @param payload table An accepted, validated PROFILE_SNAPSHOT
-- @return boolean False when the caller should import it now instead
function Sync:_ImportNewProfileInBackground(sender, payload)
    local jobs = SF.LootJobs
    if not (jobs and jobs.CanSlice() and SF.LootProfile and SF.LootProfile._originals) then
        return false
    end

    local profileId = payload.profileId
    local profile = self:CreateProfileFromMeta(payload.snapshot.meta)
    if not profile then return false end

    local store = SF.lootHelperDB.profiles
    -- Authority as of acceptance. It can change before this publishes.
    local fromCoordinator = self.state.coordinator
        and self:_SamePlayer(sender, self.state.coordinator) and true or false
    local coordEpoch = tonumber(self.state.coordEpoch) or 0
    local replaceExisting = not (self:_ProfileAuthorizationKnown()
        and not self:IsSenderAuthorized(profileId, sender))

    -- The request stays open until the profile is published, but must not
    -- time out and fetch the same snapshot again.
    local request = type(payload.requestId) == "string" and self.state.requests
        and self.state.requests[payload.requestId] or nil
    if request then
        request.answerImporting = true
        self:_CancelRequestTimer(request)
    end

    self._profileImports = self._profileImports or {}
    local import = {
        sender = sender,
        requestId = payload.requestId,
        activeAtStart = SF.lootHelperDB.activeProfileId,
    }
    self._profileImports[profileId] = import

    local admins = {}
    local listed = payload.snapshot.adminUsers
    for i = 1, type(listed) == "table" and #listed or 0 do
        admins[#admins + 1] = listed[i]
    end
    admins[#admins + 1] = payload.snapshot.meta._owner
    self._importAdmins = self._importAdmins or {}
    self._importAdmins[profileId] = admins

    -- Give the request its timeout back. Success closes it; anything else,
    -- including an error while publishing, leaves it to retry.
    local function release()
        self._profileImports[profileId] = nil
        if request and request.answerImporting then
            request.answerImporting = nil
            if self.state.requests and self.state.requests[request.id] == request then
                self:_ArmRequestTimer(request)
            end
        end
    end

    local function giveUp(reason)
        release()
        if SF.Debug then
            SF.Debug:Warn("SYNC", "PROFILE_SNAPSHOT import failed: %s", tostring(reason or "unknown"))
        end
        self:_NotifyImportState()
    end

    local function build()
        local ok, inserted, importErr = profile:_Unhooked("ImportSnapshot")(profile, payload.snapshot, {
            allowUnknownEventType = true,
            allowReplaceExisting = replaceExisting,
            consumablesFromCoordinator = fromCoordinator,
            consumablesCoordEpoch = coordEpoch,
        })
        if not ok then
            return { error = importErr or "unknown" }
        end
        self:_RebuildProfileData(profile, "profile_snapshot_new")
        -- The join status sent after publishing needs this. It is cached.
        if profile.ComputeAuthorWindowSummary then
            profile:ComputeAuthorWindowSummary(self:GetIntegrityWindowSize())
        end
        return { inserted = inserted }
    end

    local function publish(result)
        if result.error then
            giveUp(result.error)
            return
        end
        release()
        local job = jobs.lastJob
        if job then
            self:_MObserve("sync.merge.profile_snapshot.import_ms", job.cpuMs)
        end

        -- The player reset Loot Helper data while this was building.
        if not (SF.lootHelperDB and SF.lootHelperDB.profiles == store) then
            if type(payload.requestId) == "string" then self:CompleteRequest(payload.requestId) end
            self:_NotifyImportState()
            return
        end
        -- Stored some other way meanwhile: treat it as an ordinary update.
        if self:FindLocalProfileById(profileId) then
            self:HandleProfileSnapshot(sender, payload, { coordEpoch = coordEpoch })
            self:_NotifyImportState()
            return
        end

        -- A profile the player picked while this ran stays selected.
        local activate = SF.lootHelperDB.activeProfileId == import.activeAtStart
        self:_CompleteProfileSnapshot(sender, payload, profile, {
            isNew = true,
            rebuilt = true,
            inserted = result.inserted,
            fromCoordinator = fromCoordinator,
            -- Publishing and the join status get a frame each.
            statusNextFrame = true,
            activate = activate,
        })
        -- Another import's selection is not the player's choice.
        if activate then
            for _, other in pairs(self._profileImports) do
                other.activeAtStart = profileId
            end
        end
        -- What the ImportSnapshot and RebuildProfile hooks would have done.
        if SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
            SF.LootHelperEvents:NotifyDataChanged("LP:ImportSnapshot", { profileId = profileId })
        end
        self:_NotifyImportState()
        if SF.LootHelperImpersonation and SF.LootHelperImpersonation.ValidateBoundState then
            SF.LootHelperImpersonation:ValidateBoundState("import-snapshot")
        end
    end

    jobs.Post(JobKey(profileId), build, publish, giveUp)

    if jobs.HasJob(JobKey(profileId))
        and SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged
    then
        SF.LootHelperEvents:NotifyDataChanged("SYNC:IMPORT_PENDING", { profileId = profileId })
    end
    return true
end
