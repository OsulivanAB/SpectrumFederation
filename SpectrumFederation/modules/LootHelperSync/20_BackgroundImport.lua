-- Builds a profile this client does not have yet from a PROFILE_SNAPSHOT in
-- small per-frame slices, then publishes it in one step.
--
-- Until then the profile is not stored anywhere, so nothing can read it half
-- built. A reload or logout drops the work and the session asks again.
-- Messages that need the profile wait behind it, in arrival order. A session
-- or coordinator change finishes the import first when something is waiting.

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
    "SES_END",
    "COORD_TAKEOVER",
}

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

-- Function Hold a routed message until the profile it needs is published.
-- @param sender string
-- @param msgType string
-- @param payload table
-- @param handle function Runs the message's handler
-- @return boolean True when the message was held or is a duplicate
function Sync:_HoldForProfileImport(sender, msgType, payload, handle)
    local jobs = SF.LootJobs
    local imports = self._profileImports
    if not jobs or not imports then return false end

    if Matches(self, CHANGES_AUTHORITY, msgType) then
        jobs.FinishWaiting()
        return false
    end

    local profileId = type(payload) == "table" and payload.profileId
    if type(profileId) ~= "string" or not Matches(self, NEEDS_PROFILE, msgType) then
        return false
    end

    local import = imports[profileId]
    if import and msgType == self.MSG.PROFILE_SNAPSHOT
        and payload.requestId == import.requestId
        and self:_SamePlayer(sender, import.sender)
    then
        return true
    end
    return jobs.Defer(JobKey(profileId), handle)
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
    local fromCoordinator = self.state.coordinator
        and self:_SamePlayer(sender, self.state.coordinator) and true or false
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
    end

    local function build()
        local ok, inserted, importErr = profile:_Unhooked("ImportSnapshot")(profile, payload.snapshot, {
            allowUnknownEventType = true,
            allowReplaceExisting = replaceExisting,
            consumablesFromCoordinator = fromCoordinator,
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
            return
        end
        -- Stored some other way meanwhile: treat it as an ordinary update.
        if self:FindLocalProfileById(profileId) then
            self:HandleProfileSnapshot(sender, payload)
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
