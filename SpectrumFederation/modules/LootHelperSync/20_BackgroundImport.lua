-- Builds a profile this client does not have yet from a PROFILE_SNAPSHOT in
-- small per-frame slices, then publishes it in one step.
--
-- Until then the profile is not stored anywhere, so nothing can read it half
-- built. A reload or logout drops the work and the session asks again.
-- Messages that need the profile wait behind it, in arrival order, but only if
-- their sender and session could be accepted. While they wait, a change of
-- session, coordinator or session safe mode waits behind them too, so it
-- applies in the order it arrived. Captures from another addon that need the
-- profile are held here as well, and written after publish.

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

-- These change the session, who is in charge of it, or its safe mode.
local CHANGES_AUTHORITY = {
    "SES_START",
    "SES_REANNOUNCE",
    "SES_HEARTBEAT",
    "SES_END",
    "COORD_TAKEOVER",
    "SAFE_MODE_SET",
}

-- Limits for the coordinator and for each profile admin. Everyone else shares
-- one set, so they cannot crowd those out or pile up work. Past the first limit
-- an announcement is dropped: heartbeats announce again. An end is not
-- repeated, so ends have their own places and the newest is kept.
local MAX_QUEUED_AUTHORITY = 8
local MAX_QUEUED_END = 2
-- Loot-mode changes held per sender who may prove to be the owner.
local MAX_OWNER_CANDIDATES = 8
-- Captures held for a profile. Past this the newest is refused.
local MAX_HELD_CAPTURES = 200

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
        local authority = queued[i].authority
        if authority and check(authority) then return true end
    end
    return false
end

-- The safe mode an announcement carries, for the types that apply it.
local function SafeModeOf(sync, msgType, payload)
    local MSG = sync.MSG
    if msgType == MSG.SES_END or msgType == MSG.COORD_TAKEOVER then return nil end
    local mode = type(payload) == "table" and payload.safeMode
    if type(mode) ~= "table" then return nil end
    return { enabled = mode.enabled == true, rev = tonumber(mode.rev) or 0 }
end

-- True when applying it would change that state. An older revision does not.
local function ChangesSafeMode(mode, enabled, rev)
    return mode ~= nil and mode.rev >= rev and (mode.rev > rev or mode.enabled ~= enabled)
end

-- Function The session and its safe mode as they will be once everything
-- queued has applied.
-- @return table authority
-- @return boolean safeModeEnabled
-- @return number safeModeRev
function Sync:_QueuedSessionState()
    local sm = self:_EnsureSafeModeState()
    local authority = self.state
    local enabled, rev = sm.sessionEnabled == true, tonumber(sm.sessionRev) or 0
    local queued = self._queuedAuthority
    for i = 1, queued and #queued or 0 do
        local entry = queued[i]
        local named, accepted = entry.named, nil
        -- The same check its handler makes, against what is projected so far.
        if entry.msgType == self.MSG.SAFE_MODE_SET then
            accepted = self:_SafeModeSetOk(named.coordinator, named, authority)
        else
            accepted = self:_AuthorityEpochOk(entry.msgType, named.coordinator, named, authority)
        end
        if accepted then
            if entry.authority then
                -- Leaving a session resets its safe mode.
                if not entry.authority.active or entry.authority.sessionId ~= authority.sessionId then
                    enabled, rev = false, 0
                end
                authority = entry.authority
            end
            if entry.safeMode and entry.safeMode.rev >= rev then
                enabled, rev = entry.safeMode.enabled, entry.safeMode.rev
            end
        end
    end
    return authority, enabled, rev
end

local function Unqueue(queued, entry)
    for i = 1, #queued do
        if queued[i] == entry then
            table.remove(queued, i)
            return
        end
    end
end

-- True when a message was sent before the queued one it repeats.
local function SentBefore(mode, sentAt, queuedEntry)
    local held = queuedEntry.safeMode
    if held and (not mode or mode.rev < held.rev) then return true end
    return type(sentAt) == "number" and queuedEntry.sentAt ~= nil and sentAt < queuedEntry.sentAt
end

-- Function Forget queued announcements that a local end or leave replaces.
-- @return nil
function Sync:_DiscardQueuedAuthority()
    local queued = self._queuedAuthority
    local jobs = SF.LootJobs
    for i = queued and #queued or 0, 1, -1 do
        jobs.Remove(queued[i].call)
        queued[i] = nil
    end
end

-- Function Whose places a queued announcement uses.
-- @param sender string
-- @param profileId string|nil The profile it names
-- @return string The sender for the coordinator and admins, else "" (shared)
function Sync:_AnnouncerBucket(sender, profileId)
    local name = self:_NormalizeNameRealmForCompare(sender) or ""
    local coordinator = self.state.coordinator
    if coordinator and self:_SamePlayer(sender, coordinator) then
        return name
    end
    local ids = { profileId, self.state.profileId }
    for i = 1, 2 do
        local id = ids[i]
        if type(id) == "string" then
            if self:IsSenderAuthorized(id, sender) then return name end
            local admins = self._importAdmins and self._importAdmins[id]
            for j = 1, admins and #admins or 0 do
                if self:_SamePlayer(admins[j], sender) then return name end
            end
        end
    end
    return ""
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
    local modeOnly = msgType == self.MSG.SAFE_MODE_SET
    local ending = msgType == self.MSG.SES_END
    if modeOnly then
        if type(payload) ~= "table" then return false end
    elseif not self:_AuthoritySenderOk(msgType, sender, payload) then
        return false
    end

    local sm = self:_EnsureSafeModeState()
    local mode = SafeModeOf(self, msgType, payload)
    local tail, tailEnabled, tailRev = self:_QueuedSessionState()
    local changesNow = ChangesSafeMode(mode, sm.sessionEnabled == true, tonumber(sm.sessionRev) or 0)
    local changesAtTail = ChangesSafeMode(mode, tailEnabled, tailRev)
    -- The current coordinator repeating itself changes nothing: handle it now.
    if not changesNow and not changesAtTail then
        if modeOnly then return false end
        if not ending and self.state.active and SameAuthority(self, payload, self.state) then
            return false
        end
    end
    local revoked
    if modeOnly then
        revoked = self._IgnoreRevokedCoordinatorControl
            and self:_IgnoreRevokedCoordinatorControl(sender, payload.coordinator)
    else
        revoked = self._RevokedRouteBlocksIncomingSession and self:_RevokedRouteBlocksIncomingSession(payload)
    end
    if revoked or not UnderAny(self, function(authority)
            if modeOnly then return self:_SafeModeSetOk(sender, payload, authority) end
            return self:_AuthorityEpochOk(msgType, sender, payload, authority)
        end)
    then
        return false
    end

    -- Sent before an end that is waiting: stale once that applies.
    if not ending and self:_SessionEndedFor(tail, payload) then
        return true
    end

    -- It sets nothing that is not already queued last. Its newer details
    -- replace the last entry's only if nothing was held since and they were not
    -- sent before it. An end repeats only the identical end: another may be
    -- rejected at its turn.
    local last = queued[#queued]
    local repeats = not changesAtTail
    if repeats and not modeOnly then
        if ending then
            repeats = last ~= nil and last.ending and SameAuthority(self, last.named, payload)
        else
            repeats = tail.active == true and SameAuthority(self, payload, tail)
        end
    end
    if repeats then
        if last and last.msgType == msgType and jobs.IsLast(last.call)
            and not SentBefore(mode, payload.sentAt, last)
        then
            last.handle = handle
            last.sentAt = type(payload.sentAt) == "number" and payload.sentAt or nil
        end
        return true
    end

    local bucket = self:_AnnouncerBucket(sender, payload.profileId)
    local count, oldest = 0, nil
    for i = 1, #queued do
        if queued[i].bucket == bucket and queued[i].ending == ending then
            count = count + 1
            oldest = oldest or queued[i]
        end
    end
    if count >= (ending and MAX_QUEUED_END or MAX_QUEUED_AUTHORITY) then
        if not ending then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Dropping %s from %s: too many announcements are waiting",
                    tostring(msgType), tostring(sender))
            end
            return true
        end
        jobs.Remove(oldest.call)
        Unqueue(queued, oldest)
    end

    local entry = {
        msgType = msgType,
        handle = handle,
        bucket = bucket,
        ending = ending,
        safeMode = mode,
        sentAt = type(payload.sentAt) == "number" and payload.sentAt or nil,
        named = {
            sessionId = payload.sessionId,
            profileId = payload.profileId,
            coordinator = payload.coordinator,
            coordEpoch = payload.coordEpoch,
        },
    }
    -- What the session would be after this applies. An end resets it, and a
    -- safe mode change leaves it alone.
    if ending then
        entry.authority = { active = false, ended = entry.named }
    elseif not modeOnly then
        entry.authority = {
            active = true,
            sessionId = payload.sessionId,
            profileId = payload.profileId,
            coordinator = payload.coordinator,
            coordEpoch = payload.coordEpoch,
        }
    end
    entry.call = function()
        Unqueue(queued, entry)
        entry.handle()
        self:_NotifyImportState()
    end
    queued[#queued + 1] = entry
    if not jobs.DeferBounded(jobs.TailKey(), entry.call) then
        entry.call()
    end
    return true
end

-- Function Hold a loot-mode change from a sender who may prove to be the owner
-- once the profile is built. Its handler decides then. These never finish the
-- import, and each sender has few places, the newest kept.
-- @return boolean True when the message was held
function Sync:_HoldOwnerCandidate(sender, payload, handle, key)
    local jobs = SF.LootJobs
    local log = payload.log
    local types = SF.LootLogEventTypes or {}
    if type(log) ~= "table" or log._eventType ~= types.LOOT_MODE_CHANGE then return false end
    if not (SF.LootLog and SF.LootLog.ValidateTable
        and SF.LootLog.ValidateTable(log, { allowUnknownEventType = false }))
    then
        return false
    end
    if not UnderAny(self, function(authority) return self:ValidateSessionPayload(payload, authority) end) then
        return false
    end

    local bucket = self:_NormalizeNameRealmForCompare(sender)
    if not bucket then return false end
    self._ownerCandidates = self._ownerCandidates or {}
    local mine = self._ownerCandidates[bucket]
    -- The roster check is costly; a sender with changes held has passed it.
    if not (mine and mine[1]) then
        if not self:IsRequesterInGroup(sender) then return false end
        mine = {}
        self._ownerCandidates[bucket] = mine
    end
    if #mine >= MAX_OWNER_CANDIDATES then
        jobs.Remove(table.remove(mine, 1))
    end
    local call
    call = function()
        for i = 1, #mine do
            if mine[i] == call then
                table.remove(mine, i)
                break
            end
        end
        handle()
    end
    if not jobs.DeferBounded(key, call) then return false end
    mine[#mine + 1] = call
    return true
end

-- Function Write the oldest held capture for a profile, if its place in the
-- queue has passed and the profile exists. One per call, so the lane's frame
-- budget applies between these writes.
-- @param profileId string
-- @return nil
function Sync:_WriteNextCapture(profileId)
    local captures = self._heldCaptures
    for i = 1, captures and #captures or 0 do
        local capture = captures[i]
        if capture.profileId == profileId then
            -- The data it belonged to was reset.
            if capture.store ~= (SF.lootHelperDB and SF.lootHelperDB.profiles) then
                table.remove(captures, i)
                return self:_ReleaseHeldCaptures(profileId)
            end
            local profile = capture.due and self:FindLocalProfileById(profileId)
            if profile then
                table.remove(captures, i)
                self:_ReleaseHeldCaptures(profileId)
                capture.write(profile)
            end
            return
        end
    end
end

-- Function Queue a write when the oldest held capture for this profile is due.
-- @param profileId string
-- @return nil
function Sync:_ReleaseHeldCaptures(profileId)
    local captures = self._heldCaptures
    for i = 1, captures and #captures or 0 do
        local capture = captures[i]
        if capture.profileId == profileId then
            if capture.due then
                SF.LootJobs.Later(JobKey(profileId), function() self:_WriteNextCapture(profileId) end)
            end
            return
        end
    end
end

-- Function Hold something that must be written to the session's profile while
-- that profile, or a change of session ahead of it, is still waiting. It keeps
-- the profile of the session it arrived under, counting what is queued, is
-- written in arrival order, and never forces the import. /reload loses it.
-- @param key string Dedupe key
-- @param write function(profile) Writes it once
-- @return string|nil nil when the caller should write it now, else "held",
--   "duplicate", "full" or "no_session"
function Sync:HoldSessionCapture(key, write)
    local jobs = SF.LootJobs
    if not (jobs and jobs.CanSlice() and self._profileImports) then return nil end
    local queued = self._queuedAuthority ~= nil and self._queuedAuthority[1] ~= nil
    local session = self.state
    if queued then session = self:_QueuedSessionState() end
    if not (session.active and type(session.profileId) == "string") then
        return queued and "no_session" or nil
    end

    local profileId = session.profileId
    local store = SF.lootHelperDB.profiles
    self._heldCaptures = self._heldCaptures or {}
    local captures = self._heldCaptures
    local behind = queued or jobs.IsPending(JobKey(profileId))
    for i = #captures, 1, -1 do
        local held = captures[i]
        if held.store ~= store then
            table.remove(captures, i)
        elseif held.key == key then
            return "duplicate"
        elseif held.profileId == profileId then
            behind = true
        end
    end
    if not behind then return nil end

    if #captures >= MAX_HELD_CAPTURES then
        if SF.Debug then
            SF.Debug:Warn("SYNC", "Not holding a capture for %s: %d are already waiting",
                tostring(profileId), #captures)
        end
        return "full"
    end
    local capture = { key = key, profileId = profileId, store = store, write = write }
    captures[#captures + 1] = capture
    -- Filed under the profile it will be written to, so a later change to that
    -- profile waits behind it. Its place in the lane is the same either way.
    jobs.Later(JobKey(profileId), function()
        capture.due = true
        self:_WriteNextCapture(profileId)
    end)
    return "held"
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
        -- Only an answer to a log request can be applied; the handler rejects
        -- the rest, so they must not take a place among what waits.
        local kind = request and request.kind
        return (kind == "NEED_LOGS" or kind == "LOG_REQ" or kind == "ADMIN_LOG_REQ")
            and type(payload.logs) == "table" and type(payload.author) == "string" and payload.author ~= ""
            and type(payload.fromCounter) == "number" and type(payload.toCounter) == "number"
            and trusted and true or false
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
    -- A log the handler cannot read grants nothing.
    if not (SF.LootLog and SF.LootLog.ValidateTable
        and SF.LootLog.ValidateTable(log, { allowUnknownEventType = false }))
    then
        return
    end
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
    if behindAuthority then
        key = jobs.TailKey()
    end
    if not UnderAny(self, function(authority)
            return self:_MayWaitForProfile(sender, msgType, payload, authority)
        end)
    then
        if msgType == self.MSG.NEW_LOG and self:_HoldOwnerCandidate(sender, payload, handle, key) then
            return true
        end
        -- Its handler rejects it now. A snapshot must not start a second or a
        -- blocking import meanwhile.
        return msgType == self.MSG.PROFILE_SNAPSHOT and jobs.HasJob(JobKey(profileId))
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
        selectionAtStart = SF.profileSelectionSerial or 0,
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

        -- Any choice the player made while this ran stands, even one that
        -- returned to the same profile.
        local activate = SF.lootHelperDB.activeProfileId == import.activeAtStart
            and (SF.profileSelectionSerial or 0) == import.selectionAtStart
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
