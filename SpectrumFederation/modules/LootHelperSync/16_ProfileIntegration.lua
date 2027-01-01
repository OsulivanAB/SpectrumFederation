local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

local function _NormalizeMemberId(id)
    if type(id) ~= "string" or id == "" then return nil end
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        return SF.NameUtil.NormalizeNameRealm(id)
    end
    return id
end

local function _MemberId(member)
    if type(member) ~= "table" then return nil end
    local id =
        (member.GetFullIdentifier and member:GetFullIdentifier())
        or member.identifier
        or member.id
    return _NormalizeMemberId(id)
end

local function _BuildPointsSummary(profile)
    local members = (type(profile) == "table" and type(profile._members) == "table") and profile._members or {}
    local count, sum = 0, 0
    local checksum = 0
    local sortable = {}

    for _, member in ipairs(members) do
        local id = _MemberId(member)
        if id then
            local points = tonumber(member.pointBalance) or 0
            count = count + 1
            sum = sum + points
            table.insert(sortable, { id = id, points = points })
        end
    end

    table.sort(sortable, function(a, b)
        return a.id < b.id
    end)

    for _, row in ipairs(sortable) do
        local s = ("%s=%d"):format(row.id, row.points)
        for i = 1, #s do
            -- Lightweight deterministic rolling checksum (djb2-inspired variant):
            -- multiplier 33 keeps low cost, modulo 2^31-1 keeps value bounded.
            checksum = (checksum * 33 + s:byte(i)) % 2147483647
        end
    end

    return {
        count = count,
        sum = sum,
        checksum = checksum,
    }
end


-- Function Get admin users from profile (tolerant to different implementations).
-- @param profile table Profile instance
-- @return table Array of admin user names (empty if unavailable)
function Sync:_GetProfileAdminUsers(profile)
    if type(profile) ~= "table" then return {} end
    
    if type(profile.GetAdminUsers) == "function" then
        local ok, result = pcall(profile.GetAdminUsers, profile)
        if ok and type(result) == "table" then
            return result
        end
    end
    
    if type(profile._adminUsers) == "table" then
        return profile._adminUsers
    end
    
    return {}
end

-- Function Get loot logs from profile (tolerant to different implementations).
-- @param profile table Profile instance
-- @return table Array of loot logs (empty if unavailable)
function Sync:_GetProfileLootLogs(profile)
    if type(profile) ~= "table" then return {} end
    
    if type(profile.GetLootLogs) == "function" then
        local ok, result = pcall(profile.GetLootLogs, profile)
        if ok and type(result) == "table" then
            return result
        end
    end
    
    if type(profile._lootLogs) == "table" then
        return profile._lootLogs
    end
    
    return {}
end

-- Function Find a local profile by stable profileId.
-- Uses canonical profileId-based schema (SF.lootHelperDB.profiles[profileId]).
-- @param profileId string Stable profile id
-- @return table|nil LootProfile instance or nil if not found
function Sync:FindLocalProfileById(profileId)
    if not SF.lootHelperDB then return nil end
    if type(profileId) ~= "string" or profileId == "" then return nil end

    -- Direct lookup in canonical profileId-based map (O(1))
    if SF.lootHelperDB.profiles and type(SF.lootHelperDB.profiles) == "table" then
        local profile = SF.lootHelperDB.profiles[profileId]
        if profile and type(profile) == "table" and profile.GetProfileId then
            local pid = profile:GetProfileId()
            if pid == profileId then
                return profile
            end
        end
        
        -- Fallback: iterate for legacy/alternate indexing
        for _, p in pairs(SF.lootHelperDB.profiles) do
            if type(p) == "table" then
                -- Try GetProfileId method
                if type(p.GetProfileId) == "function" then
                    local ok, pid = pcall(p.GetProfileId, p)
                    if ok and pid == profileId then
                        return p
                    end
                end
                
                -- Try _profileId property
                if p._profileId == profileId then
                    return p
                end
            end
        end
    end

    return nil
end

-- Function Create a new empty local profile shell from snapshot metadata (no derived state yet).
-- @param profileMeta table Metadata about the profile (from snapshot)
-- @return table|nil LootProfile instance or nil if failed
function Sync:CreateProfileFromMeta(profileMeta)
    if type(profileMeta) ~= "table" then return nil end
    if not SF.LootProfile then return nil end

    -- Validate meta
    if SF.LootProfile.ValidateMeta then
        local ok, err = SF.LootProfile.ValidateMeta(profileMeta)
        if not ok then
            if SF.Debug then
                SF.Debug:Warn("SYNC", "CreateProfileFromMeta: invalid meta: %s", tostring(err or "unknown"))
            end
            return nil
        end
    end

    -- Create a blank profile object
    local profile = setmetatable({}, SF.LootProfile)

    -- Initialize tables that other code might assume exist
    profile._lootLogs = {}
    profile._logIndex = {}
    profile._logById = {}
    profile._logPositionIndex = {}
    profile._logFingerprintIndex = {}
    profile._authorWindowSummary = {}
    profile._authorWindowSummaryDirty = true
    profile._authorWindowSummarySize = nil
    profile._authorCounters = {}
    profile._members = {}
	profile._adminUsers = {}
	profile._activeProfile = false
	profile._profileId = profileMeta._profileId
	profile._profileName = profileMeta._profileName or "Imported Profile"
	if profile._EnsureRaidCheckConfig then
		profile:_EnsureRaidCheckConfig()
	end

	return profile
end

function Sync:GetIntegrityWindowSize()
    local size = tonumber(self.cfg and self.cfg.integrityWindowSize) or 25
    size = math.floor(size)
    if size < 1 then
        size = 25
    end
    return size
end

function Sync:ComputeAuthorWindowSummary(profileId)
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return {} end
    if profile.ComputeAuthorWindowSummary then
        -- A large history is summarised over several frames. Until then this
        -- message carries no window information, which peers treat as none.
        if profile.WarmSyncSummaries and SF.LootJobs and not SF.LootJobs.InJob() and profile:WarmSyncSummaries() then
            return {}
        end
        return profile:ComputeAuthorWindowSummary(self:GetIntegrityWindowSize())
    end
    return {}
end

-- Protocol 2 authorWindowSummary is still per raw `_author` with count,
-- checksum, and maxCounter. A higher local raw max is not set containment.
-- Emit integrity whenever the advertised filled set is not proven present
-- locally. Partial windows request through maxCounter until logical contig
-- covers the whole bucket, so AUTH_LOGS can complete a filled frontier
-- without waiting for counters the advertiser never claimed.
function Sync:ComputeWindowMismatchRequests(profileId, remoteSummary, localContig)
    local mismatches = {}
    if type(remoteSummary) ~= "table" then return mismatches end

    localContig = localContig or self:ComputeContigAuthorMax(profileId)
    -- One lazily built exact-author lookup shared by every advertised window
    -- in this pass (no full-history scan per window).
    local exactIndex = self:_NewExactAuthorIndex(profileId)

    for author, windows in pairs(remoteSummary) do
        if type(author) == "string" and type(windows) == "table" then
            local authorContig = 0
            if self._LogicalContigForAuthor then
                authorContig = self:_LogicalContigForAuthor(localContig, author)
            else
                authorContig = tonumber(localContig and localContig[author]) or 0
            end
            for _, remoteWindow in ipairs(windows) do
                if type(remoteWindow) == "table"
                    and type(remoteWindow.fromCounter) == "number"
                    and type(remoteWindow.toCounter) == "number"
                then
                    local remoteCount = tonumber(remoteWindow.count) or 0
                    if remoteCount > 0
                        and not self:_IsAdvertisedExactWindowContained(profileId, author, remoteWindow, exactIndex)
                    then
                        local remoteFilledTo = tonumber(remoteWindow.maxCounter) or 0
                        local remoteChecksum = tonumber(remoteWindow.checksum)
                        local reqTo = remoteWindow.toCounter
                        if authorContig < remoteWindow.toCounter and remoteFilledTo > 0 then
                            reqTo = remoteFilledTo
                        end
                        if reqTo >= remoteWindow.fromCounter then
                            local evidence = {
                                fromCounter = remoteWindow.fromCounter,
                                toCounter = remoteWindow.toCounter,
                                count = remoteCount,
                                maxCounter = remoteFilledTo,
                                checksum = remoteChecksum,
                            }
                            mismatches[#mismatches + 1] = {
                                author = author,
                                fromCounter = remoteWindow.fromCounter,
                                toCounter = reqTo,
                                mode = "integrity",
                                exactAuthor = true,
                                expectedCount = remoteCount,
                                expectedChecksum = remoteChecksum,
                                expectedMaxCounter = (remoteFilledTo > 0) and remoteFilledTo or nil,
                                expectedFromCounter = remoteWindow.fromCounter,
                                expectedToCounter = remoteWindow.toCounter,
                                expectedWindows = { evidence },
                            }
                        end
                    end
                end
            end
        end
    end

    return mismatches
end

-- Function Export a full snapshot for a profile, suitable for PROFILE_SNAPSHOT message.
-- @param profileId string Stable profile id
-- @return table|nil Snapshot payload or nil if profile not found
function Sync:BuildProfileSnapshot(profileId)
	local profile = self:FindLocalProfileById(profileId)
	if not profile then return nil end
	if not profile.ExportSnapshot then return nil end
	if profile._EnsureRaidCheckConfig then
		profile:_EnsureRaidCheckConfig()
	end
	
	local snapshot = profile:ExportSnapshot()
    
    -- Debug: log snapshot summary
    if SF.Debug then
        local numMembers = (snapshot and snapshot.members and #snapshot.members) or 0
        local numLogs = (snapshot and snapshot.lootLogs and #snapshot.lootLogs) or 0
        local numAdmins = (snapshot and snapshot.adminUsers and #snapshot.adminUsers) or 0
        local pointName = (snapshot and snapshot.pointName) or "Points"
        SF.Debug:Info("SYNC_PROFILE", "Built snapshot for %s: %d members, %d logs, %d admins, pointName=%s",
            tostring(profileId), numMembers, numLogs, numAdmins, pointName)
    end

    return {
        sessionId   = self.state.sessionId,
        profileId   = profileId,
        snapshot    = snapshot,
        sentAt      = self:_Now(),
        sender      = self:_SelfId(),
        addonVersion= self:_GetAddonVersion(),
    }
end

-- Advertise accepted RC generation and the small config blob on session
-- descriptors. Peers apply this after accepting the session; they must not
-- need a full PROFILE_SNAPSHOT solely to catch up RC settings.
function Sync:_AttachRCConfigGeneration(payload, profileId)
    if type(payload) ~= "table" then
        return payload
    end
    local profile = nil
    if type(profileId) == "string" and profileId ~= "" and self.FindLocalProfileById then
        profile = self:FindLocalProfileById(profileId)
    end
    local seq = tonumber(profile and profile._rcConfigSeq)
    if seq == nil then
        seq = tonumber(self.state and self.state.rcConfigSeq)
    end
    -- Match ExportSnapshot: unset accepted epoch is 0, not live coordEpoch.
    -- Falling back to coordEpoch made log-complete peers request snapshots in a
    -- loop in sessions that had never published RC_CONFIG_SET.
    local epoch = tonumber(profile and profile._rcConfigEpoch) or 0
    payload.rcConfigSeq = math.floor(tonumber(seq) or 0)
    payload.rcConfigEpoch = math.floor(epoch)
    if profile and profile.GetRCLootCouncilIntegrationConfig then
        payload.rcLootCouncilIntegration = profile:GetRCLootCouncilIntegrationConfig()
    end
    return payload
end

function Sync:_RememberAdvertisedRCConfigGeneration(payload)
    if type(payload) ~= "table" then
        return
    end
    local profileId = payload.profileId or self.state.profileId
    if profileId ~= self.state.advertisedRcConfigProfileId then
        self.state.advertisedRcConfigProfileId = profileId
        self.state.advertisedRcConfigSeq, self.state.advertisedRcConfigEpoch = nil, nil
    end
    if type(payload.rcConfigSeq) == "number" then
        self.state.advertisedRcConfigSeq = math.floor(payload.rcConfigSeq)
    end
    if type(payload.rcConfigEpoch) == "number" then
        self.state.advertisedRcConfigEpoch = math.floor(payload.rcConfigEpoch)
    end
end

function Sync:_NeedsRCConfigCatchUp(profile)
    -- A coordinator's own settings are the session's. An advertisement counts
    -- only for the profile it came with.
    if not profile or (self.state and self.state.isCoordinator) then
        return false
    end
    local advertisedFor = self.state and self.state.advertisedRcConfigProfileId
    if advertisedFor and advertisedFor ~= profile:GetProfileId() then
        return false
    end
    local advSeq = tonumber(self.state and self.state.advertisedRcConfigSeq)
    local advEpoch = tonumber(self.state and self.state.advertisedRcConfigEpoch)
    if advSeq == nil and advEpoch == nil then
        return false
    end
    local LootProfile = SF.LootProfile
    if not (LootProfile and LootProfile.IsNewerRCConfigGeneration) then
        return false
    end
    local localSeq = tonumber(profile._rcConfigSeq) or 0
    local localEpoch = tonumber(profile._rcConfigEpoch) or 0
    return LootProfile.IsNewerRCConfigGeneration(advEpoch or 0, advSeq or 0, localEpoch, localSeq)
end

-- Apply coordinator-advertised RC config from SES_START / heartbeat /
-- reannounce after the receiver has accepted the session. Generation is
-- compared with (rcConfigEpoch, seq); missing blobs are not inferred.
-- Equal generations still converge: the advertised accepted blob is canonical,
-- so unpublished dirty contents cannot remain at the same (epoch, seq).
function Sync:_ApplyAdvertisedRCConfig(payload)
    if type(payload) ~= "table" then
        return false
    end
    if not (self.state and self.state.active) then
        return false
    end
    local profileId = payload.profileId or self.state.profileId
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if not profile or not profile.ApplyRCLootCouncilIntegrationConfig then
        return false
    end
    if type(payload.rcLootCouncilIntegration) ~= "table" then
        return false
    end
    local incomingSeq = math.floor(tonumber(payload.rcConfigSeq) or 0)
    local incomingEpoch = math.floor(tonumber(payload.rcConfigEpoch) or 0)
    local localSeq = tonumber(profile._rcConfigSeq) or 0
    local localEpoch = tonumber(profile._rcConfigEpoch) or 0
    local LootProfile = SF.LootProfile
    local isNewer = incomingSeq > localSeq
    local isOlder = incomingSeq < localSeq
    if LootProfile and LootProfile.IsNewerRCConfigGeneration then
        isNewer = LootProfile.IsNewerRCConfigGeneration(incomingEpoch, incomingSeq, localEpoch, localSeq)
        if LootProfile.IsOlderRCConfigGeneration then
            isOlder = LootProfile.IsOlderRCConfigGeneration(incomingEpoch, incomingSeq, localEpoch, localSeq)
        end
    end
    local unpublished = profile._rcConfigDirty == true or type(profile._pendingRCLootCouncilIntegration) == "table"
    if isOlder then
        if unpublished then
            profile._pendingRCLootCouncilIntegration = nil
            profile._rcConfigDirty = nil
        end
        return false
    end
    local accepted = profile.GetRCLootCouncilIntegrationConfig and profile:GetRCLootCouncilIntegrationConfig() or nil
    local same = LootProfile and LootProfile.RCLootCouncilIntegrationConfigsEqual
        and LootProfile.RCLootCouncilIntegrationConfigsEqual(accepted, payload.rcLootCouncilIntegration)
    if not isNewer and not unpublished and same then
        return false
    end
    local applied = profile:ApplyRCLootCouncilIntegrationConfig(payload.rcLootCouncilIntegration, {
        skipPermission = true,
        skipSync = true,
    })
    if not applied then
        return false
    end
    profile._rcConfigSeq = incomingSeq
    profile._rcConfigEpoch = incomingEpoch
    profile._rcConfigDirty = nil
    profile._pendingRCLootCouncilIntegration = nil
    self.state.rcConfigSeq = incomingSeq
    self.state._rcConfigCatchUpInFlight = nil
    return true
end

-- START and takeover/REANNOUNCE admin convergence: adopt a strictly newer
-- previously accepted generation from participating admins. Skipped when the
-- local client has an unpublished dirty draft. Does not mint a generation.
function Sync:_AdoptNewerAdminAcceptedRCConfig(profile)
    if not profile or not profile.ApplyRCLootCouncilIntegrationConfig then
        return false
    end
    if profile._rcConfigDirty == true then
        return false
    end
    local LootProfile = SF.LootProfile
    if not (LootProfile and LootProfile.IsNewerRCConfigGeneration) then
        return false
    end
    local bestEpoch = tonumber(profile._rcConfigEpoch) or 0
    local bestSeq = tonumber(profile._rcConfigSeq) or 0
    local bestCfg = nil
    local names = {}
    for name in pairs(self.state.adminStatuses or {}) do
        names[#names + 1] = name
    end
    table.sort(names)
    for i = 1, #names do
        local st = self.state.adminStatuses[names[i]]
        if type(st) == "table" and st.rcConfigDirty ~= true and type(st.rcLootCouncilIntegration) == "table" then
            local epoch = math.floor(tonumber(st.rcConfigEpoch) or 0)
            local seq = math.floor(tonumber(st.rcConfigSeq) or 0)
            if LootProfile.IsNewerRCConfigGeneration(epoch, seq, bestEpoch, bestSeq) then
                bestEpoch = epoch
                bestSeq = seq
                bestCfg = st.rcLootCouncilIntegration
            end
        end
    end
    if not bestCfg then
        return false
    end
    local applied = profile:ApplyRCLootCouncilIntegrationConfig(bestCfg, {
        skipPermission = true,
        skipSync = true,
    })
    if not applied then
        return false
    end
    profile._rcConfigSeq = bestSeq
    profile._rcConfigEpoch = bestEpoch
    profile._rcConfigDirty = nil
    profile._pendingRCLootCouncilIntegration = nil
    self.state.rcConfigSeq = bestSeq
    return true
end

-- Remember an authorized peer's accepted RC generation from join status.
-- HAVE_PROFILE and NEED_LOGS both attach accepted metadata once a local
-- profile exists; NEED_PROFILE does not. Dirty/unpublished drafts are
-- recorded so they cannot win adoption.
function Sync:_MergeJoinAcceptedRCConfig(sender, payload)
    if not (self.state and self.state.active and self.state.isCoordinator) then
        return false
    end
    if type(payload) ~= "table" or type(sender) ~= "string" or sender == "" then
        return false
    end
    if self.ValidateSessionPayload and not self:ValidateSessionPayload(payload) then
        return false
    end
    if self.IsSenderAuthorized and not self:IsSenderAuthorized(self.state.profileId, sender) then
        return false
    end
    self.state.adminStatuses = self.state.adminStatuses or {}
    local key = sender
    if self._NormalizeNameRealmForCompare then
        key = self:_NormalizeNameRealmForCompare(sender) or sender
    end
    local st = self.state.adminStatuses[key] or {}
    st.rcConfigDirty = payload.rcConfigDirty == true
    st.rcConfigEpoch = math.floor(tonumber(payload.rcConfigEpoch) or 0)
    st.rcConfigSeq = math.floor(tonumber(payload.rcConfigSeq) or 0)
    if type(payload.rcLootCouncilIntegration) == "table" then
        st.rcLootCouncilIntegration = payload.rcLootCouncilIntegration
    end
    self.state.adminStatuses[key] = st
    return true
end

-- Consume accepted RC generation/blob from a join-status payload that was
-- produced with a local profile (HAVE_PROFILE or statusOnly NEED_LOGS).
function Sync:_ConsiderJoinAcceptedRCConfig(sender, payload)
    if self._MergeJoinAcceptedRCConfig then
        self:_MergeJoinAcceptedRCConfig(sender, payload)
    end
    if self._AdoptJoinAcceptedRCConfigIfEstablished then
        return self:_AdoptJoinAcceptedRCConfigIfEstablished()
    end
    return false
end

-- After takeover establishment, a late authorized join-status can carry a
-- strictly newer previously accepted generation. Adopt it and reannounce so
-- the raid is not left with coordinator G0 vs follower G1. Skipped while
-- admin convergence is still running; finish already adopts from statuses.
function Sync:_AdoptJoinAcceptedRCConfigIfEstablished()
    if not (self.state and self.state.active and self.state.isCoordinator) then
        return false
    end
    local conv = self.state._adminConvergence
    if conv and conv.finished ~= true then
        return false
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(self.state.profileId) or nil
    if not profile or profile._rcConfigDirty == true then
        return false
    end
    if not self._AdoptNewerAdminAcceptedRCConfig then
        return false
    end
    if not self:_AdoptNewerAdminAcceptedRCConfig(profile) then
        return false
    end
    if self.ReannounceSession then
        self:ReannounceSession()
    end
    return true
end

-- Intentional out-of-session edits mint a new generation under this session's
-- coordEpoch. Do not RAID RC_CONFIG_SET before SES_START: ordinary peers have
-- not accepted the session yet, so SET cannot apply through HandleRCConfigSet.
function Sync:_MintDirtySessionRCConfig(profile)
    if not (self.state and self.state.active and self.state.isCoordinator) then
        return false
    end
    if not profile or profile._rcConfigDirty ~= true then
        return false
    end
    local pending = profile.GetProposedRCLootCouncilIntegrationConfig and profile:GetProposedRCLootCouncilIntegrationConfig() or nil
    if type(pending) == "table" and profile.ApplyRCLootCouncilIntegrationConfig then
        profile:ApplyRCLootCouncilIntegrationConfig(pending, {
            skipPermission = true,
            skipSync = true,
        })
    end
    local nextSeq = (tonumber(self.state.rcConfigSeq) or tonumber(profile._rcConfigSeq) or 0) + 1
    self.state.rcConfigSeq = nextSeq
    profile._rcConfigSeq = nextSeq
    profile._rcConfigEpoch = tonumber(self.state.coordEpoch) or 0
    profile._rcConfigDirty = nil
    profile._pendingRCLootCouncilIntegration = nil
    return true
end

function Sync:RequestRCConfigCatchUp(reason)
    if not (self.state and self.state.active) then
        return false
    end
    if self.state.isCoordinator then
        return false
    end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then
        return false
    end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return false
    end
    if self.state._rcConfigCatchUpInFlight == self.state.sessionId then
        return false
    end
    if not (SF.LootHelperComm and SF.LootHelperComm.Send) then
        return false
    end
    local sent = SF.LootHelperComm:Send("CONTROL", self.MSG.RC_CONFIG_REQ, {
        sessionId = self.state.sessionId,
        profileId = self.state.profileId,
        catchUp = true,
    }, "WHISPER", self.state.coordinator, "NORMAL")
    if sent == false then
        return false
    end
    self.state._rcConfigCatchUpInFlight = self.state.sessionId
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "RC config catch-up requested (reason=%s)", tostring(reason or "rc-config-catchup"))
    end
    return true
end

function Sync:_CatchUpRCConfigIfNeeded(profile, reason)
    if not self:_NeedsRCConfigCatchUp(profile) then
        return false
    end
    self:RequestRCConfigCatchUp(reason or "rc-config-catchup")
    return true
end

-- Push the current profile snapshot to session peers.
-- Full snapshots are coordinator/helper trust-boundary traffic (NEED_PROFILE).
-- Live RC integration edits use PublishRCIntegrationConfig instead.
function Sync:PushActiveProfileSnapshot(profileId, reason)
    if not self.state or not self.state.active then
        return false, "no session"
    end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then
        return false, "no session"
    end
    profileId = profileId or self.state.profileId
    if type(profileId) ~= "string" or profileId == "" then
        return false, "missing profileId"
    end
    if self.state.profileId and self.state.profileId ~= profileId then
        return false, "wrong profile for session"
    end
    local me = self._SelfId and self:_SelfId() or nil
    if not me or not self:IsSenderAuthorized(profileId, me) then
        return false, "not authorized"
    end
    local dist = "RAID"
    if self._EnforceGroupedSessionActive then
        dist = self:_EnforceGroupedSessionActive("PushActiveProfileSnapshot")
        if not dist then
            return false, "not in group"
        end
    end
    if not self.BuildProfileSnapshot then
        return false, "unavailable"
    end
    local payload = self:BuildProfileSnapshot(profileId)
    if not payload then
        return false, "no snapshot"
    end
    payload.reason = reason
    if SF.LootHelperComm and SF.LootHelperComm.Send then
        local opts
        if SF.SyncProtocol and SF.SyncProtocol.ENC_B64CBOR then
            opts = { enc = SF.SyncProtocol.ENC_B64CBOR }
        end
        SF.LootHelperComm:Send("BULK", self.MSG.PROFILE_SNAPSHOT, payload, dist, nil, "BULK", opts)
    end
    return true, payload
end

-- Function Publish RC integration configuration for the session profile.
-- Coordinator applies a monotonic session seq and RAID-broadcasts RC_CONFIG_SET
-- from accepted RC config. Live SET stamps accepted generation as
-- (state.coordEpoch, seq) and also carries live coordEpoch for control
-- admission. replay=true restates the stored accepted (rcConfigEpoch, seq)
-- without minting; payload.coordEpoch stays the live session epoch.
-- Non-coordinators WHISPER RC_CONFIG_REQ from the pending proposal when present.
-- Never sends a full PROFILE_SNAPSHOT.
-- @param profileId string|nil Session profile id
-- @return boolean success
-- @return table|string payloadOrError
function Sync:PublishRCIntegrationConfig(profileId, opts)
    opts = type(opts) == "table" and opts or {}
    if not self.state or not self.state.active then
        return false, "no session"
    end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then
        return false, "no session"
    end
    profileId = profileId or self.state.profileId
    if type(profileId) ~= "string" or profileId == "" then
        return false, "missing profileId"
    end
    if self.state.profileId and self.state.profileId ~= profileId then
        return false, "wrong profile for session"
    end
    local me = self._SelfId and self:_SelfId() or nil
    if not me or not self.IsSenderAuthorized or not self:IsSenderAuthorized(profileId, me) then
        return false, "not authorized"
    end
    local dist = "RAID"
    if self._EnforceGroupedSessionActive then
        dist = self:_EnforceGroupedSessionActive("PublishRCIntegrationConfig")
        if not dist then
            return false, "not in group"
        end
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if not profile or not profile.GetRCLootCouncilIntegrationConfig then
        return false, "no profile"
    end
    local config
    if self.state.isCoordinator then
        config = profile:GetRCLootCouncilIntegrationConfig()
    elseif profile.GetProposedRCLootCouncilIntegrationConfig then
        config = profile:GetProposedRCLootCouncilIntegrationConfig()
        if type(config) ~= "table" then
            config = profile:GetRCLootCouncilIntegrationConfig()
        end
    else
        config = profile:GetRCLootCouncilIntegrationConfig()
    end
    if type(config) ~= "table" then
        return false, "no config"
    end
    if not (SF.LootHelperComm and SF.LootHelperComm.Send) then
        return false, "comm not available"
    end
    if self.state.isCoordinator then
        local seq
        local epoch
        if opts.replay == true then
            seq = math.floor(tonumber(profile._rcConfigSeq) or tonumber(self.state.rcConfigSeq) or 0)
            epoch = math.floor(tonumber(profile._rcConfigEpoch) or 0)
        else
            seq = (tonumber(self.state.rcConfigSeq) or 0) + 1
            self.state.rcConfigSeq = seq
            profile._rcConfigSeq = seq
            profile._rcConfigEpoch = tonumber(self.state.coordEpoch) or 0
            profile._pendingRCLootCouncilIntegration = nil
            profile._rcConfigDirty = nil
            if profile._NoteSnapshotMutation then
                profile:_NoteSnapshotMutation()
            end
            epoch = tonumber(profile._rcConfigEpoch) or 0
        end
        local payload = {
            sessionId = self.state.sessionId,
            profileId = profileId,
            coordinator = self.state.coordinator,
            coordEpoch = tonumber(self.state.coordEpoch) or 0,
            rcConfigEpoch = epoch,
            seq = seq,
            rcLootCouncilIntegration = config,
        }
        local sent = SF.LootHelperComm:Send(
            "CONTROL",
            self.MSG.RC_CONFIG_SET,
            payload,
            dist,
            nil,
            "NORMAL"
        )
        if sent == false then
            return false, "send failed"
        end
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "RC_CONFIG_SET seq=%s rcConfigEpoch=%s coordEpoch=%s profile=%s replay=%s", tostring(seq), tostring(payload.rcConfigEpoch), tostring(payload.coordEpoch), tostring(profileId), tostring(opts.replay == true))
        end
        return true, payload
    end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return false, "no coordinator"
    end
    local req = {
        sessionId = self.state.sessionId,
        profileId = profileId,
        rcLootCouncilIntegration = config,
    }
    local sent = SF.LootHelperComm:Send(
        "CONTROL",
        self.MSG.RC_CONFIG_REQ,
        req,
        "WHISPER",
        self.state.coordinator,
        "NORMAL"
    )
    if sent == false then
        return false, "send failed"
    end
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "RC_CONFIG_REQ to %s profile=%s", tostring(self.state.coordinator), tostring(profileId))
    end
    return true, req
end

-- Publish the session profile's minimum item level.
-- The coordinator broadcasts RAID_CHECK_ILVL_SET. Any other authorized admin
-- whispers RAID_CHECK_ILVL_REQ. One send per call. Control traffic only, so
-- safe mode does not pause it, and it does not queue inspects.
function Sync:PublishRaidCheckItemLevelPolicy(profileId)
    if not self.state or not self.state.active then
        return false, "no session"
    end
    if type(self.state.sessionId) ~= "string" or self.state.sessionId == "" then
        return false, "no session"
    end
    profileId = profileId or self.state.profileId
    if type(profileId) ~= "string" or profileId == "" then
        return false, "missing profileId"
    end
    if self.state.profileId and self.state.profileId ~= profileId then
        return false, "wrong profile for session"
    end
    local me = self._SelfId and self:_SelfId() or nil
    if not me or not self.IsSenderAuthorized or not self:IsSenderAuthorized(profileId, me) then
        return false, "not authorized"
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    if not profile or not profile.GetRaidCheckConfig then
        return false, "no profile"
    end
    local cfg = profile:GetRaidCheckConfig()
    if type(cfg) ~= "table" then
        return false, "no config"
    end
    if not (SF.LootHelperComm and SF.LootHelperComm.Send) then
        return false, "unavailable"
    end
    local policy = {
        requireMinimumItemLevel = cfg.requireMinimumItemLevel and true or false,
        minimumItemLevel = cfg.minimumItemLevel,
    }
    if self.state.isCoordinator then
        local dist = "RAID"
        if self._EnforceGroupedSessionActive then
            dist = self:_EnforceGroupedSessionActive("PublishRaidCheckItemLevelPolicy")
            if not dist then
                return false, "not in group"
            end
        end
        local seq = (tonumber(profile._itemLevelPolicySeq) or 0) + 1
        local epoch = tonumber(self.state.coordEpoch) or 0
        profile._itemLevelPolicySeq = seq
        profile._itemLevelPolicyEpoch = epoch
        local payload = {
            sessionId = self.state.sessionId,
            profileId = profileId,
            coordinator = self.state.coordinator,
            coordEpoch = epoch,
            seq = seq,
            requireMinimumItemLevel = policy.requireMinimumItemLevel,
            minimumItemLevel = policy.minimumItemLevel,
        }
        local sent = SF.LootHelperComm:Send(
            "CONTROL",
            self.MSG.RAID_CHECK_ILVL_SET,
            payload,
            dist,
            nil,
            "NORMAL"
        )
        if sent == false then
            return false, "send failed"
        end
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "RAID_CHECK_ILVL_SET seq=%s epoch=%s profile=%s", tostring(seq), tostring(epoch), tostring(profileId))
        end
        return true, payload
    end
    if type(self.state.coordinator) ~= "string" or self.state.coordinator == "" then
        return false, "no coordinator"
    end
    local req = {
        sessionId = self.state.sessionId,
        profileId = profileId,
        requireMinimumItemLevel = policy.requireMinimumItemLevel,
        minimumItemLevel = policy.minimumItemLevel,
    }
    local sent = SF.LootHelperComm:Send(
        "CONTROL",
        self.MSG.RAID_CHECK_ILVL_REQ,
        req,
        "WHISPER",
        self.state.coordinator,
        "NORMAL"
    )
    if sent == false then
        return false, "send failed"
    end
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "RAID_CHECK_ILVL_REQ to %s profile=%s", tostring(self.state.coordinator), tostring(profileId))
    end
    return true, req
end

-- Function Compute authorMax summary from profile's logs.
-- @param profileId string Stable profile id
-- @return table snapshotPayload Map [author] = maxCounterSeen
function Sync:ComputeAuthorMax(profileId)
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return {} end
    if profile.ComputeAuthorMax then
        return profile:ComputeAuthorMax()
    end
    return {}
end

-- Session authorMax is the raw advertised frontier: exact `_author` spelling
-- -> actual highest retained counter for that spelling. SameAuthor aliases
-- stay independent keys. Timeout, late ADMIN_STATUS, heartbeats, and
-- coordinator changes may retain already-advertised spellings forever, but
-- must not copy a higher counter onto a different historical spelling.
-- Logical SameAuthor maxima are derived with CanonicalAuthorKey /
-- CollapseAuthorCounterMap / LogicalContigForAuthor when needed.
function Sync:_MergeAuthorMaxFrontier(incoming)
    self.state = self.state or {}
    self.state.authorMax = self.state.authorMax or {}
    if type(incoming) ~= "table" then
        return self.state.authorMax
    end
    for author, maxCounter in pairs(incoming) do
        maxCounter = tonumber(maxCounter)
        if type(author) == "string" and author ~= "" and maxCounter then
            local prev = tonumber(self.state.authorMax[author]) or 0
            if maxCounter > prev then
                self.state.authorMax[author] = maxCounter
            end
        end
    end
    return self.state.authorMax
end

function Sync:_RefreshAdvertisedAuthorMax(profileId)
    return self:_MergeAuthorMaxFrontier(self:ComputeAuthorMax(profileId))
end

-- Drop live-relationship and identity-admin bookkeeping that belongs to a
-- session that is ending, changing, or being restored from persistence.
-- Same-session coordinator failover must not call this.
function Sync:_ClearIdentitySessionBookkeeping(reason)
    self._pendingLiveRelationship = {}
    self._liveRelationshipInFlight = nil
    self._flushingLiveRelationship = nil
    self._identityAdminReconcileNeeded = {}
    self._identityAdminReconcilePending = {}
    self._consideringIdentitySideEffects = nil
    if type(self.state) == "table" then
        self.state.containedExactWindows = {}
    end
    if SF.Debug then
        SF.Debug:Verbose("SYNC", "Cleared identity session bookkeeping (reason=%s)", tostring(reason or "unknown"))
    end
end

local function AuthorsMatch(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then
        return false
    end
    local Identity = SF.LootHelperIdentity
    if Identity and Identity.SameAuthor then
        return Identity.SameAuthor(a, b)
    end
    if Identity and Identity.SamePlayer then
        return Identity.SamePlayer(a, b)
    end
    if SF.NameUtil and SF.NameUtil.SamePlayer then
        return SF.NameUtil.SamePlayer(a, b)
    end
    return a == b
end

function Sync:_LogAuthorMatches(a, b)
    return AuthorsMatch(a, b)
end

-- The contiguity scans run for every live log over the whole history, and a
-- history has only a handful of authors: resolve each spelling once per scan.
local function AuthorKeyCache()
    local keys = {}
    return function(author)
        local key = keys[author]
        if not key then
            local Identity = SF.LootHelperIdentity
            key = Identity and Identity.CanonicalAuthorKey and Identity.CanonicalAuthorKey(author) or author
            keys[author] = key
        end
        return key
    end
end

local function CollapseAuthorCounterMap(map)
    local byKey = {}
    local Identity = SF.LootHelperIdentity
    for author, counter in pairs(map or {}) do
        counter = tonumber(counter)
        if type(author) == "string" and author ~= "" and counter then
            local key = (Identity and Identity.CanonicalAuthorKey and Identity.CanonicalAuthorKey(author)) or string.lower(author)
            local cur = byKey[key]
            if not cur or counter > cur.counter then
                byKey[key] = { author = author, counter = counter }
            elseif counter == cur.counter and tostring(author) < tostring(cur.author) then
                cur.author = author
            end
        end
    end
    return byKey
end

-- Highest contiguous/advertised counter for a logical author, including
-- SameAuthor aliases and CanonicalAuthorKey entries in contig maps.
-- Exact raw spelling is not required; missing local spellings must not
-- look like contig 0 when another alias already has history.
local function LogicalContigForAuthor(localContig, author)
    if type(localContig) ~= "table" or type(author) ~= "string" or author == "" then
        return 0
    end
    local best = tonumber(localContig[author]) or 0
    local Identity = SF.LootHelperIdentity
    local key = Identity and Identity.CanonicalAuthorKey and Identity.CanonicalAuthorKey(author)
    if type(key) == "string" then
        local byKey = tonumber(localContig[key]) or 0
        if byKey > best then
            best = byKey
        end
    end
    for localAuthor, localVal in pairs(localContig) do
        if type(localAuthor) == "string" then
            local n = tonumber(localVal) or 0
            if n > best and AuthorsMatch(localAuthor, author) then
                best = n
            end
        end
    end
    return best
end

-- Exact raw-author max only. Canonical-key entries in contig maps must not
-- count as possessing that historical spelling.
local function ExactAuthorCounter(map, author)
    if type(map) ~= "table" or type(author) ~= "string" then
        return 0
    end
    return tonumber(map[author]) or 0
end

function Sync:_LogicalContigForAuthor(localContig, author)
    return LogicalContigForAuthor(localContig, author)
end

-- Exact raw-author repair is a distinct request intent from logical
-- SameAuthor catch-up. Integrity windows are also per exact `_author`.
function Sync:_IsExactAuthorRepair(meta)
    return type(meta) == "table" and (meta.exactAuthor == true or meta.integrityRepair == true)
end

function Sync:_AuthorMatchesRepairRequest(logAuthor, requestedAuthor, exactAuthor)
    if type(logAuthor) ~= "string" or logAuthor == "" then
        return false
    end
    if type(requestedAuthor) ~= "string" or requestedAuthor == "" then
        return false
    end
    if exactAuthor == true then
        return logAuthor == requestedAuthor
    end
    return AuthorsMatch(logAuthor, requestedAuthor)
end

local function ExactRangeFingerprintRollup(rows)
    return SF.LootLog.RowsChecksum(rows)
end

-- Call-local lookup for one integrity pass. ComputeWindowMismatchRequests
-- checks many advertised windows against the same unchanged profile; this
-- groups retained rows by exact `_author` once (lazily, on the first window
-- that survives the cheap early skips) and sorts each author's rows by counter
-- on demand so each window is a binary-search slice instead of a full-history
-- scan. It is never stored on Sync.state, so it cannot outlive the pass or go
-- stale after a log mutation.
function Sync:_NewExactAuthorIndex(profileId)
    return { profileId = profileId, built = false }
end

local function BuildExactAuthorIndex(self, index)
    index.built = true
    index.byAuthor = {}
    local profile = self:FindLocalProfileById(index.profileId)
    if not profile then
        return
    end
    index.hasProfile = true
    local byAuthor = index.byAuthor
    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        if a ~= nil then
            local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
            c = tonumber(c)
            if c then
                local list = byAuthor[a]
                if not list then
                    list = { sorted = false }
                    byAuthor[a] = list
                end
                list[#list + 1] = { counter = math.floor(c), log = log }
            end
        end
    end
end

local function CounterAscending(x, y)
    return x.counter < y.counter
end

-- Function The same index for the given authors only, built with pauses. Rows are
-- bucketed by counter, so no large sort has to run in one piece.
-- @param authors table set of exact author spellings
-- @param step function called between rows
function Sync:_BuildExactAuthorIndexInSteps(profileId, authors, step)
    local index = self:_NewExactAuthorIndex(profileId)
    index.built, index.byAuthor = true, {}
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return index end
    index.hasProfile = true
    local buckets, highest = {}, {}
    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        step()
        local a = (log.GetAuthor and log:GetAuthor()) or log._author
        local c = tonumber((log.GetCounter and log:GetCounter()) or log._counter)
        if a ~= nil and authors[a] and c then
            c = math.floor(c)
            local byCounter = buckets[a]
            if not byCounter then
                byCounter, highest[a] = {}, c
                buckets[a] = byCounter
            end
            local rows = byCounter[c]
            if not rows then
                rows = {}
                byCounter[c] = rows
            end
            rows[#rows + 1] = log
            highest[a] = math.max(highest[a], c)
        end
    end
    for a, byCounter in pairs(buckets) do
        local list = { sorted = true }
        for c = 0, highest[a] do
            step()
            for _, log in ipairs(byCounter[c] or {}) do
                list[#list + 1] = { counter = c, log = log }
            end
        end
        index.byAuthor[a] = list
    end
    return index
end

-- Returns the counter-sorted rows for `author` (or nil) and whether the
-- profile exists. Builds/sorts lazily.
local function ExactAuthorIndexRows(self, index, author)
    if not index.built then
        BuildExactAuthorIndex(self, index)
    end
    local list = index.byAuthor[author]
    if list and not list.sorted then
        table.sort(list, CounterAscending)
        list.sorted = true
    end
    return list, index.hasProfile == true
end

-- First position in sorted `list` whose counter >= value.
local function LowerBoundCounter(list, value)
    local lo, hi = 1, #list + 1
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if list[mid].counter < value then
            lo = mid + 1
        else
            hi = mid
        end
    end
    return lo
end

-- Exact `_author` rows inside [fromCounter, toCounter] only. A later retained
-- row (for example :30) must not complete an earlier window (1..25).
-- `index` (optional, from _NewExactAuthorIndex) replaces the full-history scan
-- with a lookup; results are identical either way.
function Sync:_ScanExactAuthorRange(profileId, author, fromCounter, toCounter, index, storedOnly)
    local count, maxInRange = 0, 0
    local rows = {}
    local seenIds = {}

    local function addStoredRow(log, c)
        count = count + 1
        if c > maxInRange then
            maxInRange = c
        end
        local id = (log.GetID and log:GetID()) or log._id or ""
        local fingerprint = (log.GetFingerprint and log:GetFingerprint()) or log._fingerprint or 0
        if id ~= "" then
            seenIds[id] = true
        end
        rows[#rows + 1] = ("%s=%s"):format(id, tostring(fingerprint))
    end

    if index then
        local list, hasProfile = ExactAuthorIndexRows(self, index, author)
        if not hasProfile then
            return 0, 0, ExactRangeFingerprintRollup(rows)
        end
        if list then
            for i = LowerBoundCounter(list, fromCounter), #list do
                local entry = list[i]
                if entry.counter > toCounter then
                    break
                end
                addStoredRow(entry.log, entry.counter)
            end
        end
    else
        local profile = self:FindLocalProfileById(profileId)
        if not profile then
            return 0, 0, ExactRangeFingerprintRollup(rows)
        end
        for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
            local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
            if a == author then
                local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
                c = tonumber(c)
                if c then
                    c = math.floor(c)
                    if c >= fromCounter and c <= toCounter then
                        addStoredRow(log, c)
                    end
                end
            end
        end
    end

    -- Current-session non-coordinator BIS_OUTCOME rows are not stored, but
    -- their id and fingerprint still belong to the advertiser's window.
    local suppressed = not storedOnly and self:_SuppressedBisRows(profileId) or nil
    if suppressed then
        for _, row in pairs(suppressed) do
            if type(row) == "table" and row.author == author and not seenIds[row.id] then
                local c = tonumber(row.counter)
                if c and type(row.id) == "string" and row.id ~= "" then
                    c = math.floor(c)
                    if c >= fromCounter and c <= toCounter then
                        count = count + 1
                        if c > maxInRange then
                            maxInRange = c
                        end
                        rows[#rows + 1] = ("%s=%s"):format(row.id, tostring(row.fingerprint or 0))
                    end
                end
            end
        end
    end

    return count, maxInRange, ExactRangeFingerprintRollup(rows)
end

function Sync:_RangeHasWindowEvidence(range)
    if type(range) ~= "table" then
        return false
    end
    if type(range.expectedWindows) == "table" and #range.expectedWindows > 0 then
        return true
    end
    if range.expectedCount ~= nil or range.expectedChecksum ~= nil then
        return true
    end
    return false
end

function Sync:_MakeExactRowWindowEvidence(author, counter, logId, fingerprint)
    counter = tonumber(counter)
    if type(author) ~= "string" or author == "" or not counter then
        return nil
    end
    counter = math.max(1, math.floor(counter))
    local row = ("%s=%s"):format(tostring(logId or ""), tostring(fingerprint or 0))
    local checksum = ExactRangeFingerprintRollup({ row })
    return {
        fromCounter = counter,
        toCounter = counter,
        count = 1,
        maxCounter = counter,
        checksum = checksum,
    }
end

function Sync:_StampExactRowWindowEvidence(range, logId, fingerprint)
    if type(range) ~= "table" or self:_RangeHasWindowEvidence(range) then
        return range
    end
    local window = self:_MakeExactRowWindowEvidence(range.author, range.fromCounter, logId, fingerprint)
    if not window then
        return range
    end
    range.expectedWindows = { window }
    range.expectedCount = window.count
    range.expectedChecksum = window.checksum
    range.expectedMaxCounter = window.maxCounter
    range.expectedFromCounter = window.fromCounter
    range.expectedToCounter = window.toCounter
    return range
end

function Sync:_UpgradeOutstandingLogRangeEvidence(profileId, author, fromCounter, toCounter, src)
    if type(src) ~= "table" or not self:_RangeHasWindowEvidence(src) then
        return false
    end
    if type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if type(author) ~= "string" or author == "" then
        return false
    end
    fromCounter = tonumber(fromCounter)
    toCounter = tonumber(toCounter)
    if not fromCounter or not toCounter then
        return false
    end

    local upgraded = false
    local function consider(dest)
        if type(dest) ~= "table" then
            return
        end
        if dest.profileId ~= profileId or dest.author ~= author then
            return
        end
        local f = tonumber(dest.fromCounter)
        local t = tonumber(dest.toCounter)
        if not f or not t then
            return
        end
        if f <= fromCounter and t >= toCounter and not self:_RangeHasWindowEvidence(dest) then
            self:_CopyExpectedWindowEvidence(src, dest)
            upgraded = true
        end
    end

    if type(self.state) == "table" and type(self.state.requests) == "table" then
        for _, req in pairs(self.state.requests) do
            if type(req) == "table"
                and (req.kind == "NEED_LOGS" or req.kind == "LOG_REQ" or req.kind == "ADMIN_LOG_REQ")
            then
                consider(req.meta)
            end
        end
    end
    local queue = self.state and self.state.repairQueue
    if type(queue) == "table" and type(queue.items) == "table" then
        for _, entry in pairs(queue.items) do
            consider(entry)
        end
    end
    return upgraded
end

function Sync:_BindSessionWindowEvidence(ranges)
    if type(ranges) ~= "table" then
        return ranges
    end
    if self.state and self.state.isCoordinator then
        return ranges
    end
    return self:_AttachExactWindowEvidence(ranges, (self.state and self.state.authorWindowSummary) or {})
end

function Sync:_IntegrityRangesFromAdvertisement(payload, sender)
    local advertisedRanges = {}
    if type(payload) ~= "table" then
        return advertisedRanges
    end
    for _, range in ipairs(payload.mutationRanges or {}) do
        if type(range) == "table"
            and type(range.author) == "string"
            and type(range.fromCounter) == "number"
            and type(range.toCounter) == "number"
        then
            local advertised = {
                author = range.author,
                fromCounter = range.fromCounter,
                toCounter = range.toCounter,
                mode = "integrity",
                exactAuthor = true,
                preferredTarget = sender,
            }
            self:_CopyExpectedWindowEvidence(range, advertised)
            advertisedRanges[#advertisedRanges + 1] = advertised
        end
    end
    local advertiserSummary = payload.authorWindowSummary or payload.localWindowSummary
    if type(advertiserSummary) == "table" then
        self:_AttachExactWindowEvidence(advertisedRanges, advertiserSummary)
    end
    self:_BindSessionWindowEvidence(advertisedRanges)
    return advertisedRanges
end

function Sync:_CollectOverlappingWindowEvidence(remoteSummary, author, fromCounter, toCounter)
    local out = {}
    if type(remoteSummary) ~= "table" or type(author) ~= "string" or author == "" then
        return out
    end
    local windows = remoteSummary[author]
    if type(windows) ~= "table" then
        return out
    end
    fromCounter = tonumber(fromCounter) or 0
    toCounter = tonumber(toCounter) or 0
    for _, window in ipairs(windows) do
        if type(window) == "table" then
            local windowFrom = tonumber(window.fromCounter)
            local windowTo = tonumber(window.toCounter)
            if windowFrom and windowTo and windowFrom <= toCounter and windowTo >= fromCounter then
                out[#out + 1] = {
                    fromCounter = windowFrom,
                    toCounter = windowTo,
                    count = tonumber(window.count) or 0,
                    maxCounter = tonumber(window.maxCounter) or 0,
                    checksum = tonumber(window.checksum),
                }
            end
        end
    end
    table.sort(out, function(a, b)
        return (tonumber(a.fromCounter) or 0) < (tonumber(b.fromCounter) or 0)
    end)
    return out
end

-- Stamp advertiser raw-window proof onto exact completeness/integrity ranges.
-- authorMax only encodes the highest retained counter; set completeness lives
-- in count / maxCounter / checksum of the overlapping raw windows.
function Sync:_AttachExactWindowEvidence(ranges, remoteSummary)
    if type(ranges) ~= "table" or type(remoteSummary) ~= "table" then
        return ranges
    end
    for _, range in ipairs(ranges) do
        if type(range) == "table"
            and (range.exactAuthor == true or range.mode == "integrity" or range.integrityRepair == true)
            and (type(range.expectedWindows) ~= "table" or #range.expectedWindows == 0)
        then
            local windows = self:_CollectOverlappingWindowEvidence(
                remoteSummary,
                range.author,
                range.fromCounter,
                range.toCounter
            )
            if #windows > 0 then
                range.expectedWindows = windows
                local first = windows[1]
                range.expectedCount = first.count
                range.expectedChecksum = first.checksum
                range.expectedMaxCounter = first.maxCounter
                range.expectedFromCounter = first.fromCounter
                range.expectedToCounter = first.toCounter
            end
        end
    end
    return ranges
end

function Sync:_NormalizeExpectedWindows(opts, fromCounter, toCounter)
    if type(opts) == "table" and type(opts.expectedWindows) == "table" and #opts.expectedWindows > 0 then
        return opts.expectedWindows
    end
    if type(opts) ~= "table" then
        return nil
    end
    if opts.expectedCount == nil and opts.expectedChecksum == nil and opts.expectedMaxCounter == nil then
        return nil
    end
    return {
        {
            fromCounter = tonumber(opts.expectedFromCounter) or fromCounter,
            toCounter = tonumber(opts.expectedToCounter) or toCounter,
            count = tonumber(opts.expectedCount),
            maxCounter = tonumber(opts.expectedMaxCounter),
            checksum = tonumber(opts.expectedChecksum),
        },
    }
end

-- Advertised maxCounter is the filled frontier of that window, not a claim
-- about later counters in the same fixed bucket. Extras after filledTo must
-- not satisfy or invalidate earlier proof.
function Sync:_AdvertisedWindowFilledTo(window)
    local fromCounter = tonumber(window and window.fromCounter) or 0
    local toCounter = tonumber(window and window.toCounter) or 0
    local maxCounter = tonumber(window and window.maxCounter)
    if maxCounter and maxCounter > 0 then
        if toCounter > 0 and maxCounter > toCounter then
            return toCounter
        end
        if fromCounter > 0 and maxCounter < fromCounter then
            return fromCounter - 1
        end
        return maxCounter
    end
    return toCounter
end

function Sync:_AdvertisedWindowProofKey(profileId, author, window)
    return table.concat({
        tostring(profileId or ""),
        tostring(author or ""),
        tostring(tonumber(window and window.fromCounter) or 0),
        tostring(tonumber(window and window.toCounter) or 0),
        tostring(tonumber(window and window.count) or 0),
        tostring(tonumber(window and window.maxCounter) or 0),
        tostring(tonumber(window and window.checksum) or 0),
    }, "|")
end

function Sync:_MarkAdvertisedWindowContained(profileId, author, window, rows)
    if type(window) ~= "table" or type(rows) ~= "table" or #rows == 0 then
        return
    end
    local copied = {}
    for i = 1, #rows do
        local row = rows[i]
        if type(row) ~= "table" or type(row.id) ~= "string" or row.id == "" then
            return
        end
        local fingerprint = tonumber(row.fingerprint)
        if not fingerprint then
            return
        end
        copied[i] = {
            id = row.id,
            fingerprint = fingerprint,
        }
    end
    self.state = self.state or {}
    if type(self.state.containedExactWindows) ~= "table" then
        self.state.containedExactWindows = {}
    end
    self.state.containedExactWindows[self:_AdvertisedWindowProofKey(profileId, author, window)] = {
        rows = copied,
    }
end

-- Cached AUTH_LOGS containment is only valid while those exact rows still
-- exist locally with the same IDs and fingerprints. A later trusted
-- replacement of the same ID must not keep a prior advertiser's proof.
function Sync:_HasContainedExactWindowProof(profileId, author, window)
    local contained = self.state and self.state.containedExactWindows
    if type(contained) ~= "table" or type(window) ~= "table" then
        return false
    end
    local key = self:_AdvertisedWindowProofKey(profileId, author, window)
    local entry = contained[key]
    if entry == true then
        contained[key] = nil
        return false
    end
    if type(entry) ~= "table" or type(entry.rows) ~= "table" or #entry.rows == 0 then
        return false
    end
    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        contained[key] = nil
        return false
    end
    for i = 1, #entry.rows do
        local row = entry.rows[i]
        if type(row) ~= "table" or type(row.id) ~= "string" or row.id == "" then
            contained[key] = nil
            return false
        end
        local expectedFp = tonumber(row.fingerprint)
        local log = profile.GetLogById and profile:GetLogById(row.id)
        local localFp = nil
        if log then
            localFp = tonumber((log.GetFingerprint and log:GetFingerprint()) or log._fingerprint)
        else
            -- A current-session non-coordinator BIS_OUTCOME is remembered
            -- instead of stored. That id still proves the advertised row.
            localFp = self:_SuppressedBisFingerprint(profileId, row.id)
        end
        if not expectedFp or not localFp or localFp ~= expectedFp then
            contained[key] = nil
            return false
        end
    end
    return true
end

-- Compact proof: local retained rows in [from, filledTo] match advertised
-- count and/or checksum. That is containment of the advertiser's filled set,
-- not equality of the whole fixed bucket. Interleaved extras inside the
-- filled frontier still require AUTH_LOGS row proof.
function Sync:_LocalFrontierMatchesAdvertisedWindow(profileId, author, window, index)
    if type(window) ~= "table" then
        return false
    end
    local fromCounter = tonumber(window.fromCounter)
    local toCounter = tonumber(window.toCounter)
    if not fromCounter or not toCounter or fromCounter <= 0 or toCounter < fromCounter then
        return false
    end
    local expectedCount = tonumber(window.count)
    local expectedChecksum = tonumber(window.checksum)
    local expectedMax = tonumber(window.maxCounter)
    if expectedCount == nil and expectedChecksum == nil then
        return false
    end
    local filledTo = self:_AdvertisedWindowFilledTo(window)
    if filledTo < fromCounter then
        return expectedCount == 0
    end
    local function matches(storedOnly)
        local count, maxInRange, checksum =
            self:_ScanExactAuthorRange(profileId, author, fromCounter, filledTo, index, storedOnly)
        return (expectedCount == nil or count == expectedCount)
            and (expectedMax == nil or expectedMax <= 0 or maxInRange == expectedMax)
            and (expectedChecksum == nil or checksum == expectedChecksum)
    end
    -- An advertiser may hold the BiS rows this client ignored, or not.
    return matches(false) or (self:_SuppressedBisRows(profileId) ~= nil and matches(true))
end

function Sync:_IsAdvertisedExactWindowContained(profileId, author, window, index)
    if self:_HasContainedExactWindowProof(profileId, author, window) then
        return true
    end
    return self:_LocalFrontierMatchesAdvertisedWindow(profileId, author, window, index)
end

function Sync:_AuthLogsProveAdvertisedWindow(profileId, author, window, payloadLogs)
    if type(window) ~= "table" or type(author) ~= "string" or author == "" then
        return nil
    end
    local advertisedCount = tonumber(window.count)
    local advertisedChecksum = tonumber(window.checksum)
    if advertisedCount == nil or advertisedChecksum == nil then
        return nil
    end
    local fromCounter = tonumber(window.fromCounter) or 0
    local filledTo = self:_AdvertisedWindowFilledTo(window)
    local matched = {}
    local evidence = {}
    for _, log in ipairs(payloadLogs or {}) do
        if type(log) == "table" then
            local logAuthor = log._author or log.author
            if logAuthor == author then
                local counter = tonumber(log._counter or log.counter)
                if counter and counter >= fromCounter and counter <= filledTo then
                    local id = log._id or log.id or ""
                    local fingerprint = tonumber(log._fingerprint or log.fingerprint)
                    if type(id) ~= "string" or id == "" or not fingerprint then
                        return nil
                    end
                    matched[#matched + 1] = ("%s=%s"):format(id, tostring(fingerprint))
                    evidence[#evidence + 1] = {
                        id = id,
                        fingerprint = fingerprint,
                    }
                end
            end
        end
    end
    if ExactRangeFingerprintRollup(matched) ~= advertisedChecksum or #matched ~= advertisedCount then
        return nil
    end
    local profile = self:FindLocalProfileById(profileId)
    if not profile then
        return nil
    end
    local byId = {}
    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        if a == author then
            local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
            c = tonumber(c)
            if c and c >= fromCounter and c <= filledTo then
                local id = (log.GetID and log:GetID()) or log._id
                if type(id) == "string" and id ~= "" then
                    byId[id] = log
                end
            end
        end
    end
    for i = 1, #evidence do
        local row = evidence[i]
        local localLog = byId[row.id]
        local localFp = nil
        if localLog then
            localFp = tonumber((localLog.GetFingerprint and localLog:GetFingerprint()) or localLog._fingerprint)
        else
            -- The repair filter omitted this current-session outcome. The
            -- remembered fingerprint still accounts for the advertised row,
            -- including when other local rows make the compact checksum differ.
            localFp = self:_SuppressedBisFingerprint(profileId, row.id)
        end
        if not localFp or localFp ~= row.fingerprint then
            return nil
        end
    end
    return evidence
end

function Sync:_ProveAdvertisedWindowsFromAuthLogs(profileId, request, payloadLogs)
    if type(request) ~= "table" or type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if not self:_IsExactAuthorRepair(request) then
        return false
    end
    local windows = request.expectedWindows
    if type(windows) ~= "table" or #windows == 0 then
        windows = self:_NormalizeExpectedWindows(request, request.fromCounter, request.toCounter)
    end
    if type(windows) ~= "table" then
        return false
    end
    local marked = false
    for i = 1, #windows do
        local window = windows[i]
        local evidence = self:_AuthLogsProveAdvertisedWindow(profileId, request.author, window, payloadLogs)
        if evidence then
            self:_MarkAdvertisedWindowContained(profileId, request.author, window, evidence)
            marked = true
        end
    end
    return marked
end

-- Advertised history is satisfied when local retained immutable rows contain
-- the advertiser's proven filled set. A later raw max is not containment.
-- Sparse holes are allowed because the checksum is over retained rows.
function Sync:_ExactAuthorEvidenceSatisfied(profileId, author, expectedWindows, index)
    if type(expectedWindows) ~= "table" or #expectedWindows == 0 then
        return false
    end
    for _, expected in ipairs(expectedWindows) do
        if not self:_IsAdvertisedExactWindowContained(profileId, author, expected, index) then
            return false
        end
    end
    return true
end

-- Exact-author satisfaction requires advertised raw-window proof. Global
-- retained max, a non-empty AUTH_LOGS payload, and SameAuthor contig are not
-- sufficient. Completeness and integrity both ask whether local exact rows
-- contain each advertiser's filled set (count / maxCounter / checksum, or a
-- proof-bearing AUTH_LOGS row set). Extra valid local rows are allowed.
function Sync:_ExactAuthorRangeSatisfied(profileId, author, fromCounter, toCounter, opts)
    if type(profileId) ~= "string" or profileId == "" then return false end
    if type(author) ~= "string" or author == "" then return false end

    fromCounter = tonumber(fromCounter)
    toCounter = tonumber(toCounter)
    if not fromCounter or not toCounter then return false end
    fromCounter = math.max(1, math.floor(fromCounter))
    toCounter = math.max(fromCounter, math.floor(toCounter))

    opts = type(opts) == "table" and opts or {}
    local expectedWindows = self:_NormalizeExpectedWindows(opts, fromCounter, toCounter)
    if not expectedWindows then
        -- Members may late-bind coordinator-advertised windows that were
        -- present in session state but not copied onto the request. The
        -- coordinator must not treat its own local summary as advertiser
        -- proof for a peer mutation or fingerprint repair.
        if self.state and self.state.isCoordinator ~= true then
            expectedWindows = self:_CollectOverlappingWindowEvidence(
                self.state.authorWindowSummary,
                author,
                fromCounter,
                toCounter
            )
        end
        if type(expectedWindows) ~= "table" or #expectedWindows == 0 then
            return false
        end
    end
    return self:_ExactAuthorEvidenceSatisfied(profileId, author, expectedWindows, opts.index)
end

-- Function Compute missing log ranges given local authorMax and remote authorMax (or detect gaps).
-- @param localAuthorMax table Map [author] = maxCounterSeen
-- @param remoteAuthorMax table Map [author] = maxCounterSeen
-- @return table missingRequests Array describing needed author/range requests.
-- Logical SameAuthor collapse is for future counter catch-up: owner-Garona:6
-- vs Owner-Garona:7 requests 7-7, not an impossible 1-6 gap.
-- Immutable raw spellings remain distinct for historical completeness: when
-- logical frontiers already match, a remote raw alias that is absent or
-- behind locally is still requested as that exact spelling.
-- localAuthorMax may be a contig map that stamps every alias with the logical
-- head. localRawAuthorMax, when provided, is ComputeAuthorMax (per exact
-- `_author`) and is the source of truth for that completeness pass.
function Sync:ComputeMissingLogRequests(localAuthorMax, remoteAuthorMax, localRawAuthorMax)
    local missing = {}
    if type(remoteAuthorMax) ~= "table" then return missing end
    localAuthorMax = localAuthorMax or {}
    local exactSource = type(localRawAuthorMax) == "table" and localRawAuthorMax or localAuthorMax
    -- Suppressed current-session outcomes count as possessed for catch-up.
    -- ComputeAuthorMax itself stays stored-logs-only so we do not advertise
    -- a counter we cannot serve.
    exactSource = self:_FoldSuppressedIntoAuthorMax(exactSource)

    local localLogical = CollapseAuthorCounterMap(localAuthorMax)
    local remoteLogical = CollapseAuthorCounterMap(remoteAuthorMax)
    for key, remote in pairs(remoteLogical) do
        local localMax = (localLogical[key] and localLogical[key].counter) or 0
        if remote.counter > localMax then
            table.insert(missing, {
                author = remote.author,
                fromCounter = localMax + 1,
                toCounter = remote.counter,
            })
        end
    end

    for author, remoteMax in pairs(remoteAuthorMax) do
        remoteMax = tonumber(remoteMax)
        if type(author) == "string" and author ~= "" and remoteMax and remoteMax >= 1 then
            local localExact = ExactAuthorCounter(exactSource, author)
            if localExact < remoteMax then
                local logicalMax = 0
                local collapsed = localLogical[ (SF.LootHelperIdentity and SF.LootHelperIdentity.CanonicalAuthorKey and SF.LootHelperIdentity.CanonicalAuthorKey(author)) or string.lower(author) ]
                if collapsed then
                    logicalMax = tonumber(collapsed.counter) or 0
                end
                if logicalMax < remoteMax then
                    logicalMax = LogicalContigForAuthor(localAuthorMax, author)
                end
                if logicalMax >= remoteMax then
                    table.insert(missing, {
                        author = author,
                        fromCounter = 1,
                        toCounter = remoteMax,
                        exactAuthor = true,
                    })
                end
            end
        end
    end
    return missing
end

-- Function Merge incoming logs (net tables) into local profile; dedupe by logId; keep chronological order.
-- @param profileId string Stable profile id
-- @param logs table Array of log tables
-- @return boolean changed True if any new logs were added, false otherwise
-- Legacy bonus rows and automatic BiS for rows a merge added.
function Sync:_AfterMergedRows(profile, insertedRcAwardKeys)
    if profile.NormalizeInsertedLegacyBonusRolls then
        profile:NormalizeInsertedLegacyBonusRolls(insertedRcAwardKeys)
    end
    local hasInsertedRc = type(insertedRcAwardKeys) == "table" and #insertedRcAwardKeys > 0
    -- A repair response can contain the RC award before a later response
    -- contains its historical BIS_OUTCOME. Writing now would freeze a
    -- second outcome. The deferred scan runs after those requests finish.
    if hasInsertedRc and self._AutomaticBisBackfillBlocked and self:_AutomaticBisBackfillBlocked() then
        if self._ScheduleAutomaticBisBackfill then
            self:_ScheduleAutomaticBisBackfill("MergeLogs")
        end
    elseif hasInsertedRc and profile.ReconcileInsertedRCAwards then
        profile:ReconcileInsertedRCAwards(insertedRcAwardKeys)
    end
end

function Sync:MergeLogs(profileId, logs, opts)
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return false end
    if type(logs) ~= "table" then return false end

    opts = opts or {}
    opts.allowUnknownEventType = true

    local inserted, details = profile:MergeLogTables(logs, opts)
    if type(details) == "table" then
        self:_AfterMergedRows(profile, details.insertedRcAwardKeys)
    end
    return inserted and inserted > 0, details or { inserted = inserted or 0, replaced = 0, mismatchCount = 0, mismatches = {} }
end

-- Large batches ------------------------------------------------------------

-- Rows above which a received batch is merged over several frames.
Sync.SLICE_ROWS = 250
-- Even a few rows merge over frames into a history this long: preparing a
-- merge reads the whole history.
Sync.SLICE_HISTORY = 2000
-- Rows merged in one step. Each step leaves the history ordered and indexed.
Sync.MERGE_CHUNK = 100

function Sync:ShouldSliceRows(logs, profile)
    local Jobs = SF.LootJobs
    if not (Jobs and Jobs.CanSlice() and type(logs) == "table" and #logs > 0) then
        return false
    end
    return #logs > self.SLICE_ROWS
        or #((profile and profile._lootLogs) or {}) > self.SLICE_HISTORY
end

local function CopyOptions(opts)
    local out = {}
    for key, value in pairs(opts or {}) do
        out[key] = value
    end
    out.allowUnknownEventType = true
    return out
end

-- Build rows from wire tables, in history order. Runs inside a job.
local function ParseRows(profile, logTables, opts)
    local Jobs = SF.LootJobs
    local parseOpts = profile:PrepareMergeOptions(logTables, opts)
    local rows = {}
    for i = 1, #logTables do
        local row, err = SF.LootLog.FromTable(logTables[i], parseOpts)
        if row then
            rows[#rows + 1] = row
        elseif SF.Debug then
            SF.Debug:Warn("LootProfile", "Skipping invalid log table: %s", tostring(err))
        end
        Jobs.Step()
    end
    Jobs.Sort(rows, function(a, b) return profile:_CompareLogs(a, b) end)
    return rows
end

-- Function Merge a large batch over several frames.
-- Each step is a complete merge, so current writes can land between steps.
-- @param profileId string
-- @param logTables table wire rows
-- @param opts table|nil MergeLogTables options
-- @param stillValid function|nil checked before each step; false stops the merge
-- @param done function done(changed, details, complete)
function Sync:MergeLogsInSlices(profileId, logTables, opts, stillValid, done)
    local Jobs = SF.LootJobs
    local profile = self:FindLocalProfileById(profileId)
    local totals = { inserted = 0, replaced = 0, mismatchCount = 0, mismatches = {}, insertedRcAwardKeys = {} }
    if not profile then
        done(false, totals, false)
        return
    end
    opts = CopyOptions(opts)

    local function merge()
        local rows = ParseRows(profile, logTables, opts)
        -- Admin and relationship rows go first and together, so later steps are
        -- checked against the authority this whole batch leaves, not a state
        -- part way through it.
        local control, rest = {}, {}
        for i = 1, #rows do
            local list = SF.LootDerivation.IsControlType(rows[i]:GetEventType()) and control or rest
            list[#list + 1] = rows[i]
            Jobs.Step()
        end
        local parts = {}
        if #control > 0 then
            parts[1] = control
        end
        for first = 1, #rest, self.MERGE_CHUNK do
            local part = {}
            for i = first, math.min(first + self.MERGE_CHUNK - 1, #rest) do
                part[#part + 1] = rest[i]
            end
            parts[#parts + 1] = part
        end
        for index = 1, #parts do
            Jobs.Step()
            if self:FindLocalProfileById(profileId) ~= profile or (stillValid and not stillValid()) then
                return false
            end
            local part = parts[index]
            local _, details = Jobs.Atomic(profile.MergeLogTables, profile, part,
                { parsed = part, allowReplaceExisting = opts.allowReplaceExisting })
            totals.inserted = totals.inserted + details.inserted
            totals.replaced = totals.replaced + details.replaced
            totals.mismatchCount = totals.mismatchCount + details.mismatchCount
            for i = 1, #details.mismatches do
                totals.mismatches[#totals.mismatches + 1] = details.mismatches[i]
            end
            for i = 1, #details.insertedRcAwardKeys do
                totals.insertedRcAwardKeys[#totals.insertedRcAwardKeys + 1] = details.insertedRcAwardKeys[i]
            end
        end
        profile:ComputeAuthorWindowSummary()
        profile:ComputeAuthorMax()
        return true
    end

    local function announce(reason)
        if SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
            SF.LootHelperEvents:NotifyDataChanged(reason, { profileId = profileId })
        end
    end

    local function finish(complete)
        SF.LootJobs.CallOut(SF.LootDerivation.EndIntake, profile)
        if totals.inserted > 0 or totals.replaced > 0 then
            self:_AfterMergedRows(profile, totals.insertedRcAwardKeys)
        end
        announce("SYNC:MERGE")
        done(totals.inserted > 0, totals, complete)
    end

    -- Between steps the view holds only part of the batch: shown as updating,
    -- and no BiS result or gear correction is decided from it.
    SF.LootDerivation.BeginIntake(profile)
    announce("SYNC:MERGING")
    Jobs.Post("merge:" .. profileId, merge, finish, function() finish(false) end)
end

-- Function A check that a sender's admin authority still holds. One that has it
-- when the data is accepted, or gains it from that data, must keep it.
function Sync:_SenderAuthorityCheck(profileId, sender)
    local held = self:IsSenderAuthorized(profileId, sender)
    return function()
        if self:IsSenderAuthorized(profileId, sender) then
            held = true
            return true
        end
        return not held
    end
end

-- Function True while a snapshot of this stored profile is being merged.
function Sync:IsProfileSnapshotMerging(profileId)
    return self.snapshotMerging ~= nil and self.snapshotMerging[profileId] == true
end

local function RosterIds(profile)
    local ids = {}
    for _, member in ipairs(profile._members or {}) do
        local id = (member.GetFullIdentifier and member:GetFullIdentifier()) or member.identifier
        if id then
            ids[id] = member
        end
    end
    return ids
end

-- Function A large snapshot of a stored profile: rows merge over several
-- frames, then the header is applied as one step.
-- @param done function done(ok, inserted, err, playerKeptSelection)
-- @param stillValid function|nil false stops the merge and drops the header
function Sync:ImportSnapshotInSlices(profile, snapshot, opts, done, stillValid)
    opts = CopyOptions(opts)
    opts.allowMainSwapFingerprintNormalize = true
    local profileId = profile:GetProfileId()
    local activeAtStart = SF.lootHelperDB and SF.lootHelperDB.activeProfileId
    local rosterAtStart = RosterIds(profile)
    self.snapshotMerging = self.snapshotMerging or {}
    self.snapshotMerging[profileId] = true
    self:MergeLogsInSlices(profileId, snapshot.lootLogs, opts, stillValid, function(_, totals, complete)
        self.snapshotMerging[profileId] = nil
        if not complete or (stillValid and not stillValid()) then
            if totals.inserted > 0 or totals.replaced > 0 then
                self:RebuildProfile(profileId, "auth_logs")
            end
            done(false, totals.inserted, "merge stopped")
            return
        end
        local header = {}
        for key, value in pairs(snapshot) do
            header[key] = value
        end
        header.lootLogs = {}
        local headerOpts = CopyOptions(opts)
        headerOpts.parsed = {}
        local rosterNow = RosterIds(profile)
        local ok, _, err = profile:ImportSnapshot(header, headerOpts)
        if ok then
            -- The header's roster predates members added while rows merged.
            local imported = RosterIds(profile)
            for id, member in pairs(rosterNow) do
                if not rosterAtStart[id] and not imported[id] then
                    profile._members[#profile._members + 1] = member
                    profile._memberById = nil
                end
            end
        end
        done(ok, totals.inserted, err, SF.lootHelperDB.activeProfileId == activeAtStart)
    end)
end

-- Function Stored data is being cleared: a profile still being built from before
-- that is not stored when it finishes.
function Sync:CancelProfileImports()
    for _, record in pairs(self.importing or {}) do
        record.discarded = true
    end
end

-- A profile received for the first time is built away from the profile map and
-- stored whole. Until then live rows and captures for it are held.
function Sync:IsProfileImporting(profileId)
    return self.importing ~= nil and self.importing[profileId] ~= nil
end

Sync.MAX_HELD_ROWS = 2000

-- Who the import's admins are, from the snapshot it is being built from.
local function SnapshotAdmins(snapshot)
    local admins = {}
    for _, admin in ipairs(snapshot.adminUsers or {}) do
        admins[#admins + 1] = admin
    end
    admins[#admins + 1] = snapshot.meta and snapshot.meta._owner or nil
    return admins
end

-- A sender worth holding a row for: on the session's trusted route, an admin of
-- the incoming profile, or granted by a row already held. This only decides what
-- is kept; applying it runs the ordinary checks against the stored profile.
function Sync:_CanHoldRowFrom(record, sender)
    if self:IsTrustedDataSender(sender) then
        return true
    end
    for _, admin in ipairs(record.admins) do
        if self:_SamePlayer(admin, sender) then
            return true
        end
    end
    return false
end

-- Catch-up compares numbered rows only, so an award or bonus roll (counter 0)
-- that leaves the queue unapplied is never asked for again.
local function IsUnnumberedAward(logTable)
    local types = SF.LootLogEventTypes or {}
    local eventType = logTable._eventType
    return (eventType == types.RC_LOOT_COUNCIL or eventType == types.BONUS_ROLL)
        and SF.LootLog.IsExternalLogTable(logTable)
end

-- Function Also save a queued award beside the captures, until history holds it:
-- the queue itself does not survive a session end or a reload.
function Sync:_SaveHeldRow(profileId, sender, logTable)
    local db = SF.lootHelperDB
    if not db then
        return nil
    end
    db.heldCaptures = db.heldCaptures or {}
    local held = db.heldCaptures[profileId] or {}
    db.heldCaptures[profileId] = held
    -- No duplicate search: one costs more than the already-recorded check that
    -- clears a second copy later.
    local entry = { kind = "row", sender = sender, row = logTable, canonical = { awardKey = logTable._id } }
    held[#held + 1] = entry
    return entry
end

-- Function Save a received award that has no queue to join and no stored profile:
-- its snapshot has not arrived, or Reset All cleared it. HoldCapture does the
-- same for this client's own captures. Applying it runs the access check.
function Sync:_SaveUnqueuedAward(sender, payload)
    if self:FindLocalProfileById(payload.profileId) or not IsUnnumberedAward(payload.log) then
        return
    end
    local row = SF.LootLog.FromTable(payload.log, { allowUnknownEventType = true })
    if row then
        self:_SaveHeldRow(payload.profileId, sender, row:ToTable())
    end
end

-- Function Add a saved row the queue never applied, as its live receipt would
-- have: the sender must be an admin of the profile, and only the coordinator
-- decides a BiS outcome. Nothing is sent or said in chat.
function Sync:_ApplyHeldRow(profile, entry)
    local awardKey = entry.canonical.awardKey
    if profile._logIndex and profile._logIndex[awardKey] then
        return false, "duplicate"
    end
    if not self:IsSenderAuthorized(profile:GetProfileId(), entry.sender) then
        return false, "sender_not_admin"
    end
    local row = SF.LootLog.FromTable(entry.row, { allowUnknownEventType = true })
    if not row then
        return false, "invalid_award"
    end
    if not profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }) then
        return false, "not_inserted"
    end
    local types = SF.LootLogEventTypes or {}
    if row:GetEventType() == types.RC_LOOT_COUNCIL then
        profile:MarkLateCapture(awardKey)
        -- A legacy bonus-roll row is normalized by every client.
        if row:GetEventData().responseId == "BONUS_ROLL"
            or not profile:_DeferAutomaticBisWhileRepairsOpen("held row")
        then
            profile:_MaybeWriteAutomaticBisOutcome(row)
        end
    end
    return true
end

-- Function Keep a live row for a first import: while the profile is built, and
-- after it is stored until the rows held before this one have been applied, so
-- rows are applied in arrival order. Only a valid row from a sender who can be
-- accepted is kept, and only the row. Before the profile is stored, anything not
-- kept is left to the ordinary catch-up. Awards and bonus rolls are also saved,
-- with or without a queue: catch-up never asks for them again.
-- @return boolean true when the message needs no further handling
function Sync:HoldLiveRow(sender, payload)
    local record = self.importing and self.importing[payload.profileId]
    -- While a held row is being applied it must reach the stored profile.
    if not record or record.releasing then
        self:_SaveUnqueuedAward(sender, payload)
        return false
    end
    -- A reset cancelled this build. What arrives now is new, not what was cleared.
    if record.discarded then
        self:_SaveUnqueuedAward(sender, payload)
        return true
    end
    local stored = self:FindLocalProfileById(payload.profileId) ~= nil
    -- Once stored, ordinary handling judges what the queue would not keep.
    if not self:_CanHoldRowFrom(record, sender)
        and not (stored and self:IsSenderAuthorized(payload.profileId, sender))
    then
        return not stored
    end
    -- Only rows still waiting count against the limit. An award past it is
    -- still saved, and applied after the queue.
    local full = #record.rows - (record.applied or 0) >= self.MAX_HELD_ROWS
    if full and not IsUnnumberedAward(payload.log) then
        return true
    end
    local types = SF.LootLogEventTypes or {}
    local eventType = payload.log._eventType
    local relationship = eventType == types.CHARACTER_LINK or eventType == types.CHARACTER_UNLINK
    local row = SF.LootLog.FromTable(payload.log, {
        allowUnknownEventType = not relationship,
        requireFingerprint = relationship,
    })
    if not row then
        return not stored
    end
    local kept = row:ToTable()
    local saved = IsUnnumberedAward(kept) and self:_SaveHeldRow(payload.profileId, sender, kept) or nil
    if full then
        return true
    end
    record.rows[#record.rows + 1] = {
        sender = sender,
        payload = { sessionId = payload.sessionId, profileId = payload.profileId, log = kept },
        saved = saved,
    }
    local data = row:GetEventData()
    if eventType == types.ADMIN_ADDED
        or (eventType == types.ROLE_CHANGE and SF.MemberRoles and data.newRole == SF.MemberRoles.ADMIN)
    then
        record.admins[#record.admins + 1] = data.member
    end
    return true
end

-- Function Keep an RC award or bonus roll seen while its profile cannot take it:
-- still importing, or the live session's profile is not stored, as after Reset
-- All until it is received again. A cancelled build does not change this; a
-- reset or deletion clears only what was saved by then.
-- Saved, and never dropped for room or age: only this client may have seen it.
-- Unrecorded captures therefore add up; only the work on them is bounded.
-- @param kind string "award" or "bonus"
function Sync:HoldCapture(profileId, kind, canonical)
    if not SF.lootHelperDB then
        return false
    end
    if not self:IsProfileImporting(profileId)
        and (self:GetSessionProfileId() ~= profileId or self:FindLocalProfileById(profileId))
    then
        return false
    end
    SF.lootHelperDB.heldCaptures = SF.lootHelperDB.heldCaptures or {}
    local held = SF.lootHelperDB.heldCaptures[profileId] or {}
    SF.lootHelperDB.heldCaptures[profileId] = held
    for i = 1, #held do
        if held[i].kind == kind and held[i].canonical.awardKey == canonical.awardKey then
            return true
        end
    end
    held[#held + 1] = { kind = kind, canonical = canonical }
    self:_NoteCaptureBacklog(profileId)
    return true
end

Sync.CAPTURE_BACKLOG_MARK = 100
Sync.CAPTURE_RETRY_BATCH = 25

-- Function Debug log only: one line each time the captures saved for a profile
-- reach the next mark (100, 200, 400, ...).
function Sync:_NoteCaptureBacklog(profileId)
    local held = SF.lootHelperDB and SF.lootHelperDB.heldCaptures and SF.lootHelperDB.heldCaptures[profileId]
    local count = held and #held or 0
    self._captureMarks = self._captureMarks or {}
    if count == 0 then
        self._captureMarks[profileId] = nil
        return
    end
    local mark = self._captureMarks[profileId] or self.CAPTURE_BACKLOG_MARK
    if count < mark then
        return
    end
    while mark <= count do
        mark = mark * 2
    end
    self._captureMarks[profileId] = mark
    if SF.Debug then
        SF.Debug:Warn("SYNC", "%d unrecorded captures are saved for profile %s. They are kept until recorded.",
            count, tostring(profileId))
    end
end

-- Function Try one held capture on the profile it was seen for, through the
-- normal writers and their permission checks. It is removed only once history
-- holds it, or it can never be recorded (filtered out, or invalid). A missing
-- admin grant or roster member can still arrive, so those stay saved. A saved
-- row is also done once ordinary handling has judged it in its session.
-- @return boolean|nil true removed, false kept, nil when there is none at index
function Sync:ReplayHeldCapture(profileId, index)
    local db = SF.lootHelperDB
    local held = db and db.heldCaptures and db.heldCaptures[profileId]
    local profile = held and self:FindLocalProfileById(profileId)
    local entry = profile and held[index]
    if not entry then
        return nil
    end
    local awardKey = entry.canonical.awardKey
    local ok, err
    if entry.kind ~= "row" then
        local write = entry.kind == "bonus" and profile.TryAddBonusRoll or profile.TryAddRCLootCouncilAward
        profile:MarkLateCapture(awardKey)
        ok, err = write(profile, entry.canonical)
    elseif not entry.judged then
        ok, err = self:_ApplyHeldRow(profile, entry)
    end
    local stored = ok
        or (profile._logIndex and awardKey and profile._logIndex[awardKey])
        or (profile.GetRCAwardLogId and profile:GetRCAwardLogId(awardKey))
    if stored or entry.judged or err == "filtered" or err == "invalid_award" then
        table.remove(held, index)
        if #held == 0 then
            db.heldCaptures[profileId] = nil
        end
        return true
    end
    self._captureWaitReason = tostring(err)
    return false
end

-- Function Try the captures still waiting for a profile, a few per frame. Each
-- job turn takes one batch and rejoins the back of the queue, so a large backlog
-- does not hold up a recalculation or a merge.
function Sync:RetryHeldCaptures(profileId)
    local db = SF.lootHelperDB
    if not (db and db.heldCaptures and db.heldCaptures[profileId])
        or self:IsProfileImporting(profileId) or not self:FindLocalProfileById(profileId)
    then
        return
    end
    local Jobs = SF.LootJobs
    self._captureAgain = self._captureAgain or {}
    self._captureRunning = self._captureRunning or {}
    self._captureAgain[profileId] = true
    if self._captureRunning[profileId] then
        return
    end
    self._captureRunning[profileId] = true
    local recorded, paused, index = false, false, nil
    local sessionId, coordinator = self.state.sessionId, self.state.coordinator
    -- @return boolean true once every capture has been tried, or replay is no
    -- longer allowed; a later heartbeat resumes
    local function turn()
        local handled = 0
        while handled < self.CAPTURE_RETRY_BATCH do
            -- Before each one: the frames between them can change the answer.
            if not self:_MayReplayHeld(profileId, sessionId, coordinator) then
                paused = true
                return true
            end
            if not index then
                if not self._captureAgain[profileId] then
                    return true
                end
                self._captureAgain[profileId] = nil
                index = 1
            end
            local removed = Jobs.Atomic(self.ReplayHeldCapture, self, profileId, index)
            if removed == nil then
                index = nil
            else
                if removed then
                    recorded = true
                else
                    index = index + 1
                end
                handled = handled + 1
                Jobs.Step()
            end
        end
        return false
    end
    local function finish()
        self._captureRunning[profileId] = nil
        self:_NoteCaptureBacklog(profileId)
        -- Said once per change in how many wait, not once per retry.
        local held = db.heldCaptures and db.heldCaptures[profileId]
        local count = held and #held or 0
        self._captureWaiting = self._captureWaiting or {}
        if count > 0 and self._captureWaiting[profileId] ~= count and SF.Debug then
            SF.Debug:Verbose("SYNC", "%d held captures wait for profile %s (%s)",
                count, tostring(profileId), tostring(self._captureWaitReason))
        end
        self._captureWaiting[profileId] = count
        -- Writes made inside a job do not notify on their own.
        if recorded and SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
            SF.LootHelperEvents:NotifyDataChanged("SYNC:CAPTURES", { profileId = profileId })
        end
        if not paused or count == 0 then
            self:_SettleSavedRecords(sessionId)
        end
    end
    if not Jobs.CanSlice() then
        Jobs.CallOut(function()
            repeat until turn()
        end)
        finish()
        return
    end
    local function post()
        Jobs.Post("captures:" .. profileId, turn, function(done)
            if done then
                finish()
            else
                post()
            end
        end, function()
            self._captureRunning[profileId] = nil
        end)
    end
    post()
end

-- Function Whether history is still on its way for a profile: it is importing or
-- merging, or a log request or repair is open. No history scan.
function Sync:_HasOpenHistoryWork(profileId)
    return self:IsProfileImporting(profileId)
        or self:IsProfileSnapshotMerging(profileId)
        or self:_AutomaticBisBackfillBlocked(true)
end

-- Function Whether saved records may be recorded at this moment: the same session
-- and coordinator, nothing still arriving and current settings. A view that is
-- only recalculating does not count: recording a saved row often causes that.
function Sync:_MayReplayHeld(profileId, sessionId, coordinator)
    local state = self.state
    if not (state.active and state.sessionId == sessionId and state.profileId == profileId
        and state.coordinator == coordinator) or self:_HasOpenHistoryWork(profileId)
    then
        return false
    end
    local profile = self:FindLocalProfileById(profileId)
    return profile ~= nil and not SF.LootDerivation.IsTakingRows(profile)
        -- The settings that decide what is recorded.
        and not self:_NeedsRCConfigCatchUp(profile)
end

-- Function Saved records the coordinator has not yet tried in this session. The
-- owed BiS backfill waits for them, so outcomes follow history order.
function Sync:_SavedRecordsOwed()
    local state = self.state
    local held = SF.lootHelperDB and SF.lootHelperDB.heldCaptures
    return state.isCoordinator == true and state._savedSettledSessionId ~= state.sessionId
        and held ~= nil and state.profileId ~= nil and held[state.profileId] ~= nil
end

-- Function Stop holding BiS decisions for saved records in this session: each was
-- tried, or history cannot currently be made complete.
function Sync:_SettleSavedRecords(sessionId)
    local state = self.state
    if state.isCoordinator and state.sessionId == sessionId and state._savedSettledSessionId ~= sessionId then
        state._savedSettledSessionId = sessionId
        self:_DrainAutomaticBisBackfill()
    end
end

-- Function The one gate for saved captures and rows: record them once this
-- client's data is current. A member calls it after a heartbeat shows nothing
-- missing. The coordinator calls it on its heartbeat tick and when a BiS
-- backfill is due, and makes its completeness check here, a few rows per frame.
-- With no session, or behind, they stay saved.
function Sync:ReplayHeldWhenCurrent(profileId)
    local db = SF.lootHelperDB
    local held = db and db.heldCaptures and db.heldCaptures[profileId]
    if not held then
        return
    end
    local function wait()
        self._historyWait = self._historyWait or {}
        if self._historyWait[profileId] ~= #held and SF.Debug then
            self._historyWait[profileId] = #held
            SF.Debug:Verbose("SYNC", "%d saved records for profile %s wait until its history is current",
                #held, tostring(profileId))
        end
        -- Only rows nobody has supplied keep them waiting: new awards are not
        -- held for them.
        if self:_AutomaticBisBackfillBlocked(true) and not self:_AutomaticBisBackfillBlocked() then
            self:_SettleSavedRecords(self.state.sessionId)
        end
    end
    local sessionId, coordinator = self.state.sessionId, self.state.coordinator
    -- A pass also starts only from a current view.
    local function ready()
        return self:_MayReplayHeld(profileId, sessionId, coordinator)
            and not SF.LootDerivation.IsUpdating(self:FindLocalProfileById(profileId))
    end
    if not ready() then
        return wait()
    end
    if not self.state.isCoordinator then
        return self:RetryHeldCaptures(profileId)
    end

    local Jobs = SF.LootJobs
    self._readyChecking = self._readyChecking or {}
    if self._readyChecking[profileId] then
        return
    end
    local function decide(complete)
        self._readyChecking[profileId] = nil
        if not ready() then
            return wait()
        end
        if complete then
            return self:RetryHeldCaptures(profileId)
        end
        -- Nothing is left to fetch and history is still incomplete. The records
        -- keep waiting; new awards are not held for them.
        wait()
        self:_SettleSavedRecords(sessionId)
    end
    if not Jobs.CanSlice() then
        return decide(self:IsIdentityAdminReconcileReady(profileId))
    end
    self._readyChecking[profileId] = true
    -- Rows arriving while it pauses can only make it find something missing.
    Jobs.Post("heldready:" .. profileId, function()
        return self:IsIdentityAdminReconcileReady(profileId, Jobs.Step)
    end, decide, function()
        self._readyChecking[profileId] = nil
    end)
end

-- Function Drop saved entries that need nothing more: history already holds
-- them, or ordinary handling judged the row while its session held. Nothing is
-- recorded here, so this does not wait for current data.
function Sync:_DropSettledCaptures(profileId)
    local db = SF.lootHelperDB
    local held = db and db.heldCaptures and db.heldCaptures[profileId]
    local profile = held and self:FindLocalProfileById(profileId)
    if not profile then
        return
    end
    local kept = {}
    for i = 1, #held do
        local entry = held[i]
        local awardKey = entry.canonical.awardKey
        if not (entry.judged
            or (profile._logIndex and profile._logIndex[awardKey])
            or (profile.GetRCAwardLogId and profile:GetRCAwardLogId(awardKey)))
        then
            kept[#kept + 1] = entry
        end
    end
    db.heldCaptures[profileId] = #kept > 0 and kept or nil
end

-- Function Build and replay a new profile over several frames.
-- @param profile table from CreateProfileFromMeta, not yet stored
-- @param snapshot table received snapshot
-- @param opts table ImportSnapshot options
-- @param done function done(ok, inserted, err, playerKeptSelection)
-- @param released function|nil called once held rows are applied and the profile
--   no longer counts as importing
-- @param stillValid function|nil false at the end: the profile is not stored
function Sync:ImportProfileInSlices(profile, snapshot, opts, done, released, stillValid)
    local Jobs = SF.LootJobs
    local profileId = profile._profileId
    self.importing = self.importing or {}
    local record = {
        rows = {},
        admins = SnapshotAdmins(snapshot),
        activeAtStart = SF.lootHelperDB and SF.lootHelperDB.activeProfileId,
    }
    self.importing[profileId] = record
    profile._detached = true
    opts = CopyOptions(opts)
    opts.allowMainSwapFingerprintNormalize = true

    local function build()
        local header = {}
        for key, value in pairs(snapshot) do
            header[key] = value
        end
        header.lootLogs = {}
        local headerOpts = CopyOptions(opts)
        headerOpts.parsed = {}
        local ok, importErr = Jobs.Atomic(function()
            local imported, _, detail = profile:ImportSnapshot(header, headerOpts)
            return imported, detail
        end)
        if not ok then
            return { err = importErr }
        end

        local rows = ParseRows(profile, snapshot.lootLogs, opts)
        local seen, unique = {}, {}
        for i = 1, #rows do
            local id = rows[i]:GetID()
            if not seen[id] then
                seen[id] = true
                unique[#unique + 1] = rows[i]
            end
            Jobs.Step()
        end
        profile._lootLogs = unique
        profile:RebuildLogIndex()
        profile:_NoteLootLogMutation()
        Jobs.Atomic(profile.NormalizePersistedLegacyBonusRolls, profile)
        -- The same order a synchronous import uses: row roles, then replay.
        profile:ApplyRowRoles()
        SF.LootHelperIdentity.ApplyToProfileMembers(profile)
        profile:ComputeAuthorWindowSummary()
        profile:ComputeAuthorMax()
        return { inserted = #unique }
    end

    -- The window shows that a profile is on its way, and stops when it lands.
    local function announce()
        if SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
            SF.LootHelperEvents:NotifyDataChanged("SYNC:IMPORTING", { profileId = profileId })
        end
    end

    local function release()
        if self.importing[profileId] == record then
            self.importing[profileId] = nil
            announce()
        end
    end

    -- Held rows in arrival order, a few per frame. Rows arriving meanwhile join
    -- the back of the queue.
    local function drain()
        local updating = true
        local function settle()
            if updating then
                updating = false
                Jobs.CallOut(SF.LootDerivation.EndIntake, profile)
            end
        end
        local function finished()
            settle()
            announce()
            -- Admin grants implied by links wait until every held row is in.
            self:ScheduleIdentityAdminReconcile(profileId)
            if released then
                released()
            end
        end
        Jobs.Post("importrelease:" .. profileId, function()
            local row = 1
            -- A profile deleted meanwhile takes no more held work.
            while not record.discarded and row <= #record.rows do
                local held = record.rows[row]
                row = row + 1
                record.releasing = true
                Jobs.Atomic(self.HandleNewLog, self, held.sender, held.payload)
                record.releasing = false
                -- While the session holds, ordinary handling has the last word
                -- on this row: the saved copy is done with.
                if held.saved and self:ValidateSessionPayload(held.payload) then
                    held.saved.judged = true
                end
                record.applied = row - 1
                Jobs.Step()
            end
            -- Anything still saved waits for the history check on a heartbeat.
            self:_DropSettledCaptures(profileId)
            -- Nothing can arrive between the last check and this.
            self.importing[profileId] = nil
        end, finished, function()
            record.releasing = false
            settle()
            release()
            if released then
                released()
            end
        end)
    end

    announce()

    Jobs.Post("import:" .. profileId, build, function(result)
        profile._detached = nil
        if record.discarded then
            release()
            done(false, 0, "cancelled")
            return
        end
        -- The build took frames. Saved captures stay for a later snapshot.
        if stillValid and not stillValid() then
            release()
            done(false, 0, "no longer accepted")
            return
        end
        if not result.inserted then
            release()
            done(false, 0, result.err)
            return
        end
        profile._derivedStale = nil
        profile._viewJustBuilt = true
        local db = SF.lootHelperDB
        -- Updating from the moment it is stored until the held work is in: no
        -- outcome or gear change is decided while received rows are missing.
        SF.LootDerivation.BeginIntake(profile)
        -- An error there must not strand the queue.
        Jobs.CallOut(done, true, result.inserted, nil, db.activeProfileId == record.activeAtStart)
        drain()
    end, function()
        release()
        done(false, 0, record.discarded and "cancelled" or "import failed")
    end, { background = true })
end

-- Ranges asked for in vain, per author and kind. A new coordinator term asks again.
function Sync:_UnsuppliedRepairKey(author, integrity)
    return ("%s|%s|%s"):format(author, tostring(integrity == true), tostring(self.state.coordEpoch))
end

-- Function Remember a range that a full attempt did not supply.
function Sync:_NoteUnsuppliedRepair(author, fromCounter, toCounter, integrity)
    local from, to = tonumber(fromCounter), tonumber(toCounter)
    if type(author) ~= "string" or not from or not to or to < from then return end
    self.state._unsuppliedRepairs = self.state._unsuppliedRepairs or {}
    local key = self:_UnsuppliedRepairKey(author, integrity)
    -- Kept sorted and apart, so one pass merges the new range in.
    local spans = {}
    for _, span in ipairs(self.state._unsuppliedRepairs[key] or {}) do
        if span.from <= from and span.to >= to then return end
        if span.to + 1 < from or span.from - 1 > to then
            spans[#spans + 1] = span
        else
            from, to = math.min(from, span.from), math.max(to, span.to)
        end
    end
    spans[#spans + 1] = { from = from, to = to }
    table.sort(spans, function(x, y) return x.from < y.from end)
    self.state._unsuppliedRepairs[key] = spans
    self.state._unsuppliedVersion = (self.state._unsuppliedVersion or 0) + 1
    if SF.Debug then
        SF.Debug:Info("SYNC", "Rows from %s in %d-%d were not supplied; automatic BiS no longer waits for them",
            tostring(author), tonumber(fromCounter), tonumber(toCounter))
    end
end

-- Function Counters held for an author, read once per memo.
-- @param exact boolean only the author's exact spelling
-- @param step function|nil called between rows
function Sync:_PresentCounters(profileId, author, exact, memo, step)
    local memoKey = (exact and "=" or "~") .. author
    local present = memo[memoKey]
    if present then return present end
    present = {}
    local matches = {}
    local function mark(rowAuthor, counter)
        if type(rowAuthor) ~= "string" then return end
        local hit = matches[rowAuthor]
        if hit == nil then
            hit = rowAuthor == author or (not exact and AuthorsMatch(rowAuthor, author)) or false
            matches[rowAuthor] = hit
        end
        counter = hit and tonumber(counter)
        if counter then present[math.floor(counter)] = true end
    end
    for _, log in ipairs(self:_GetProfileLootLogs(self:FindLocalProfileById(profileId))) do
        if step then step() end
        mark((log.GetAuthor and log:GetAuthor()) or log._author, (log.GetCounter and log:GetCounter()) or log._counter)
    end
    for _, row in pairs(self:_SuppressedBisRows(profileId) or {}) do
        mark(row.author, row.counter)
    end
    memo[memoKey] = present
    return present
end

-- Function Whether a repair has nothing left to try: whatever was not already
-- asked for in vain is here.
-- @param item table queued entry or request meta, which remembers the answer
function Sync:_IsUnsuppliedRepair(item, author, fromCounter, toCounter, integrity, exact, memo)
    local known = self.state._unsuppliedRepairs
    local from, to = tonumber(fromCounter), tonumber(toCounter)
    if not known or type(author) ~= "string" or not from or not to then return false end
    local spans = known[self:_UnsuppliedRepairKey(author, integrity)]
    if not spans then return false end
    local profileId = self.state.profileId
    local rows = #self:_GetProfileLootLogs(self:FindLocalProfileById(profileId))
    if item.settledFrom == from and item.settledTo == to and rows >= item.settledRows then
        return true
    end
    -- A no stands until history grows or more is given up on.
    local version = self.state._unsuppliedVersion
    if item.freshFrom == from and item.freshTo == to and item.freshRows == rows
        and item.freshVersion == version
    then
        return false
    end
    local function no()
        item.freshFrom, item.freshTo, item.freshRows, item.freshVersion = from, to, rows, version
        return false
    end
    local present
    local counter, i = from, 1
    while counter <= to do
        local span = spans[i]
        if span and span.to < counter then
            i = i + 1
        elseif span and span.from <= counter then
            counter = span.to + 1
        else
            -- A checksum repair has no missing counter to look for.
            if integrity then return no() end
            present = present or self:_PresentCounters(profileId, author, exact, memo)
            if not present[counter] then return no() end
            counter = counter + 1
        end
    end
    item.settledFrom, item.settledTo, item.settledRows = from, to, rows
    return true
end

-- Function Whether automatic BiS decisions should wait for history. Rows already
-- asked for without success do not hold them, though they are still asked for.
-- @param includeUnsupplied boolean|nil count those too
function Sync:_AutomaticBisBackfillBlocked(includeUnsupplied)
    local state = self.state
    if type(state) ~= "table" then
        return true
    end
    -- Restore runs from Enable, before world or roster events start convergence.
    if state._bisRestoreBackfillHold == true then
        return true
    end
    local conv = state._adminConvergence
    if type(conv) == "table" and conv.finished ~= true then
        return true
    end
    local memo = {}
    local queue = state.repairQueue
    if type(queue) == "table" and type(queue.order) == "table" then
        for _, key in ipairs(queue.order) do
            local entry = queue.items and queue.items[key]
            if includeUnsupplied or not entry
                or not self:_IsUnsuppliedRepair(entry, entry.author, entry.fromCounter, entry.toCounter,
                    entry.mode == "integrity", entry.exactAuthor == true, memo)
            then
                return true
            end
        end
    end
    if type(state.requests) == "table" then
        for _, req in pairs(state.requests) do
            local kind = type(req) == "table" and req.kind or nil
            if kind == "ADMIN_LOG_REQ" or kind == "LOG_REQ" or kind == "NEED_LOGS" then
                local meta = req.meta
                if includeUnsupplied or not (meta
                    and self:_IsUnsuppliedRepair(meta, meta.author, meta.fromCounter, meta.toCounter,
                        meta.integrityRepair == true, meta.exactAuthor == true, memo))
                then
                    return true
                end
            end
        end
    end
    return false
end

-- One-shot. Repeat calls do not scan until the previous wait has drained.
function Sync:_ScheduleAutomaticBisBackfill(reason)
    if not (self.state and self.state.isCoordinator == true) then
        return 0
    end
    if type(self.state._bisBackfillPendingReason) ~= "string" then
        self.state._bisBackfillPendingReason = reason or "deferred"
    end
    return self:_DrainAutomaticBisBackfill()
end

function Sync:_DrainAutomaticBisBackfill()
    if not (self.state and type(self.state._bisBackfillPendingReason) == "string") then
        return 0
    end
    if self.state.isCoordinator ~= true then
        self.state._bisBackfillPendingReason = nil
        return 0
    end
    if self:_AutomaticBisBackfillBlocked() then
        return 0
    end
    if self:_SavedRecordsOwed() then
        local profileId = self.state.profileId
        local profile = self:FindLocalProfileById(profileId)
        if profile and not (self._captureRunning and self._captureRunning[profileId]) then
            SF.LootDerivation.WhenCurrent(profile, "heldreplay", function()
                self:ReplayHeldWhenCurrent(profileId)
            end)
        end
        return 0
    end
    local reason = self.state._bisBackfillPendingReason
    self.state._bisBackfillPendingReason = nil
    if self.BackfillAutomaticBisOnPromotion then
        return self:BackfillAutomaticBisOnPromotion(false, reason) or 0
    end
    return 0
end

-- Runs only on the transition into coordinator. Repeat heartbeats pass
-- wasCoordinator=true and return without scanning logs.
function Sync:BackfillAutomaticBisOnPromotion(wasCoordinator, reason)
    if wasCoordinator == true or not (self.state and self.state.isCoordinator == true) then
        return 0
    end
    if type(self.state.profileId) ~= "string" or not self.FindLocalProfileById then
        return 0
    end
    local profile = self:FindLocalProfileById(self.state.profileId)
    if not (profile and profile.ReconcileMissingAutomaticBisOutcomes) then
        return 0
    end
    if self:_SavedRecordsOwed() then
        self.state._bisBackfillPendingReason = reason or "saved-records"
        self:_DrainAutomaticBisBackfill()
        return 0
    end
    local wrote = profile:ReconcileMissingAutomaticBisOutcomes() or 0
    if wrote > 0 and SF.Debug then
        SF.Debug:Info("SYNC", "Coordinator backfill wrote %d automatic BiS outcome(s) (%s)", wrote, tostring(reason or "promotion"))
    end
    return wrote
end

-- Function Rebuild derived state from logs (replay) for the given profile.
-- @param profileId string Stable profile id
-- @return nil
function Sync:RebuildProfile(profileId, reason)
    if type(profileId) ~= "string" or profileId == "" then
        return false, "invalid profileId"
    end

	local profile = self:FindLocalProfileById(profileId)
	if not profile then
		return false, "profile not found"
	end

	if profile._EnsureRaidCheckConfig then
		profile:_EnsureRaidCheckConfig()
	end
	if profile._EnsureRewardPotConfig then
		profile:_EnsureRewardPotConfig()
	end

	local rebuildReason = tostring(reason or "unknown")
	profile._lootLogs = profile._lootLogs or {}
	if SF.Debug then
		SF.Debug:Info("SYNC_PROFILE", "Rebuild start (profileId=%s, reason=%s, logs=%d)",
			tostring(profileId), rebuildReason, #profile._lootLogs)
    end

    -- 1) Writers keep order, index and counters current. Re-do them only for a
    -- history that reached the profile some other way.
    local Derivation = SF.LootDerivation
    if not profile:HasCurrentLogIndex() then
        table.sort(profile._lootLogs, function(a, b)
            return profile:_CompareLogs(a, b)
        end)
        profile:RebuildLogIndex()
        Derivation.InvalidateAuthority(profile)
        profile._derivedStale = true
    end

    -- 2) Members, admins and settings named by the history. Only relationship,
    -- admin and settings rows are read here.
    local memberCount = #(profile._members or {})
    if profile._viewJustBuilt then
        profile._viewJustBuilt = nil
    elseif profile.ApplyRowRoles then
        profile:ApplyRowRoles()
    end
    local createdMembers = #(profile._members or {}) - memberCount

    -- 3) Totals come from the identity view: write the current one, or let the
    -- background job replay the history and publish it.
    local projection = profile._identityProjection
    if projection and not profile:IsIdentityViewCurrent() then
        profile._derivedStale = true
    end
    if projection then
        profile:ApplyIdentityProjection()
    end
    -- A catch-up batch is only rows, which a job already under way will see.
    local covered = rebuildReason == "auth_logs"
    if profile.ApplyIdentityProjection and (not projection or Derivation.IsStale(profile)) then
        Derivation.MarkStale(profile, { overlay = true, covered = covered })
    end

    if SF.Debug then
        local summary = _BuildPointsSummary(profile)
        SF.Debug:Info("SYNC_PROFILE", "Rebuild done (profileId=%s, reason=%s, members=%d, admins=%d, created=%d, updating=%s, pointsMembers=%d, pointsSum=%d, pointsChecksum=%d)",
            tostring(profileId), rebuildReason, #(profile._members or {}), #(profile._adminUsers or {}), createdMembers,
            tostring(Derivation.IsStale(profile)), summary.count, summary.sum, summary.checksum)
    end

    -- 4) If profile is active, refresh cached/UI state (if your core uses this)
    if SF and SF.lootHelperDB and SF.lootHelperDB.activeProfileId == profileId
        and type(SF.SetActiveProfileById) == "function"
    then
        pcall(function()
            SF:SetActiveProfileById(profileId)
        end)
    end

    if SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
        SF.LootHelperEvents:NotifyDataChanged("SYNC:REBUILD", { profileId = profileId })
    end

    -- Live NEW_LOG rebuilds must not persist implied ADMIN_ADDED from a
    -- relationship that Identity.Replay may later skip once earlier owner
    -- history arrives. Writer-side LinkCharacters still eager-grants, and
    -- AUTH_LOGS / snapshot / session-start rebuilds still reconcile after
    -- advertised history is present.
    if rebuildReason ~= "live_update" then
        if Derivation.IsStale(profile) then
            Derivation.Request(profile, {
                covered = covered,
                onPublished = function()
                    self:ScheduleIdentityAdminReconcile(profileId)
                end,
            })
        else
            self:ScheduleIdentityAdminReconcile(profileId)
        end
    end

    if self.ReconcileSessionAuthorization then
        self:ReconcileSessionAuthorization(profileId, "rebuild:" .. rebuildReason)
    end

    return true, nil
end

function Sync:_SortedAdminStatusNames()
    local names = {}
    if type(self.state) ~= "table" or type(self.state.adminStatuses) ~= "table" then
        return names
    end
    for name in pairs(self.state.adminStatuses) do
        if type(name) == "string" and name ~= "" then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

function Sync:_ExpectedWindowsFingerprint(windows)
    if type(windows) ~= "table" or #windows == 0 then
        return ""
    end
    local parts = {}
    for _, window in ipairs(windows) do
        if type(window) == "table" then
            parts[#parts + 1] = table.concat({
                tostring(tonumber(window.fromCounter) or 0),
                tostring(tonumber(window.toCounter) or 0),
                tostring(tonumber(window.count) or 0),
                tostring(tonumber(window.maxCounter) or 0),
                tostring(tonumber(window.checksum) or 0),
            }, ":")
        end
    end
    return table.concat(parts, "|")
end

-- Providers who advertised authorMax[rawAuthor] >= toCounter.
-- Prefer the author themselves, then anyone with overlapping window proof,
-- using sorted names so Lua pair order cannot choose the advertiser.
function Sync:_ProvidersAdvertisingAuthorMax(author, fromCounter, toCounter)
    local withWindows, withoutWindows = {}, {}
    toCounter = tonumber(toCounter) or 0
    fromCounter = tonumber(fromCounter) or 1
    for _, name in ipairs(self:_SortedAdminStatusNames()) do
        local st = self.state.adminStatuses[name]
        local advertisedMax = type(st) == "table" and type(st.authorMax) == "table"
            and tonumber(st.authorMax[author])
        if advertisedMax and advertisedMax >= toCounter then
            local windows = self:_CollectOverlappingWindowEvidence(
                st.authorWindowSummary,
                author,
                fromCounter,
                toCounter
            )
            if #windows > 0 then
                withWindows[#withWindows + 1] = name
            else
                withoutWindows[#withoutWindows + 1] = name
            end
        end
    end
    local function preferAuthor(list)
        for i, name in ipairs(list) do
            if name == author then
                table.remove(list, i)
                table.insert(list, 1, name)
                break
            end
        end
        return list
    end
    preferAuthor(withWindows)
    preferAuthor(withoutWindows)
    local out = {}
    for i = 1, #withWindows do
        out[#out + 1] = withWindows[i]
    end
    for i = 1, #withoutWindows do
        out[#out + 1] = withoutWindows[i]
    end
    return out
end

-- Exact/integrity proof comparison. Empty expected windows mean "no proof
-- to match"; the caller decides whether to keep the full provider list
-- (logical catch-up) or pin to the primary (exact without advertiser windows).
function Sync:_FilterProvidersMatchingWindowProof(providers, author, fromCounter, toCounter, expectedWindows)
    local expectedFp = self:_ExpectedWindowsFingerprint(expectedWindows)
    if expectedFp == "" or type(providers) ~= "table" then
        local copy = {}
        if type(providers) == "table" then
            for i = 1, #providers do
                copy[i] = providers[i]
            end
        end
        return copy
    end
    local out = {}
    local seen = {}
    for _, name in ipairs(providers) do
        if type(name) == "string" and name ~= "" and not seen[name] then
            local st = self.state.adminStatuses and self.state.adminStatuses[name]
            local windows = self:_CollectOverlappingWindowEvidence(
                st and st.authorWindowSummary,
                author,
                fromCounter,
                toCounter
            )
            if self:_ExpectedWindowsFingerprint(windows) == expectedFp then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end
    return out
end

function Sync:_QueueAdvertisedRepair(profileId, range, mode, preferredTarget)
    if type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if type(range) ~= "table" or not self.QueueRepairRanges then
        return false
    end
    range.mode = mode or range.mode or "missing"
    range.exactAuthor = range.mode == "integrity" or range.exactAuthor == true
    range.preferredTarget = preferredTarget or range.preferredTarget
    return self:QueueRepairRanges(profileId, {
        range
    }, {
        mode = range.mode,
        reason = range.reason or "admin-convergence",
        preferredTarget = range.preferredTarget,
        exactAuthor = range.exactAuthor == true,
    })
end

-- Advertised history is unresolved until local retained rows contain that
-- advertiser's proven filled set. A larger local raw max is only a frontier
-- hint; it does not prove an earlier window is already present.
function Sync:_IsUnresolvedAdvertisedWindow(profileId, range)
    if type(range) ~= "table" or type(range.author) ~= "string" or range.author == "" then
        return false
    end
    local expectedWindows = range.expectedWindows
    if type(expectedWindows) ~= "table" or #expectedWindows == 0 then
        expectedWindows = self:_NormalizeExpectedWindows(range, range.fromCounter, range.toCounter)
    end
    if type(expectedWindows) ~= "table" or #expectedWindows == 0 then
        return true
    end
    for i = 1, #expectedWindows do
        if not self:_IsAdvertisedExactWindowContained(profileId, range.author, expectedWindows[i]) then
            return true
        end
    end
    return false
end

-- Remote ADMIN_STATUS window summaries remain authoritative even after
-- session authorWindowSummary is overwritten with coordinator-local windows.
function Sync:_HasUnresolvedRemoteWindowMismatch(profileId, contig)
    if type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if type(self.ComputeWindowMismatchRequests) ~= "function" then
        return false
    end
    contig = contig or (self.ComputeContigAuthorMax and self:ComputeContigAuthorMax(profileId)) or {}
    for _, name in ipairs(self:_SortedAdminStatusNames()) do
        local st = self.state.adminStatuses[name]
        if type(st) == "table" and type(st.authorWindowSummary) == "table" then
            local ranges = self:ComputeWindowMismatchRequests(profileId, st.authorWindowSummary, contig)
            if type(ranges) == "table" then
                for _, range in ipairs(ranges) do
                    if self:_IsUnresolvedAdvertisedWindow(profileId, range) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

function Sync:_QueueRemoteWindowMismatches(profileId, adminName, remoteSummary)
    if type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if type(adminName) ~= "string" or adminName == "" then
        return false
    end
    if type(remoteSummary) ~= "table" or type(self.ComputeWindowMismatchRequests) ~= "function" then
        return false
    end
    local contig = (self.ComputeContigAuthorMax and self:ComputeContigAuthorMax(profileId)) or {}
    local ranges = self:ComputeWindowMismatchRequests(profileId, remoteSummary, contig)
    if type(ranges) ~= "table" or #ranges == 0 then
        return false
    end
    local queued = false
    for _, range in ipairs(ranges) do
        if type(range) == "table" and self:_IsUnresolvedAdvertisedWindow(profileId, range) then
            range.reason = "late-admin-status-integrity"
            if self:_QueueAdvertisedRepair(profileId, range, "integrity", adminName) then
                queued = true
            end
        end
    end
    return queued
end

-- Coordinator-only: persist missing identity admin grants after silent rebuild.
-- Wait until contiguous history matches known author maxima and no repair
-- work remains, so implied grants are not written from incomplete logs.
function Sync:IsIdentityAdminReconcileReady(profileId, step)
    if type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if not self.state or not self.state.active or not self.state.isCoordinator then
        return false
    end
    if self.state.profileId ~= profileId then
        return false
    end
    -- A link held for a first import can still be undone by a later held row.
    if self:IsProfileImporting(profileId) then
        return false
    end

    local adminConv = self.state._adminConvergence
    if type(adminConv) == "table" and not adminConv.finished then
        return false
    end

    local queue = self.state.repairQueue
    if type(queue) == "table" and type(queue.items) == "table" then
        for _, entry in pairs(queue.items) do
            if type(entry) == "table" and entry.profileId == profileId then
                return false
            end
        end
    end

    if type(self.state.requests) == "table" then
        for _, req in pairs(self.state.requests) do
            local meta = type(req) == "table" and req.meta or nil
            local reqProfile = meta and meta.profileId or (type(req) == "table" and req.profileId) or nil
            if reqProfile == profileId then
                return false
            end
        end
    end

    local contig = (self.ComputeContigAuthorMax and self:ComputeContigAuthorMax(profileId, step)) or {}
    -- Completeness waits on advertised raw maxima. Do not copy local
    -- ComputeAuthorMax into that remote map: a later local row (:30) is not
    -- a claim that :2..:29 exist. When ADMIN_STATUS maxima are present they
    -- are the peer frontier; otherwise session authorMax is the advertised
    -- target (sequential catch-up before any admin has reported).
    local advertised = {}
    local sawAdminMax = false
    for _, name in ipairs(self:_SortedAdminStatusNames()) do
        local st = self.state.adminStatuses[name]
        if type(st) == "table" and type(st.authorMax) == "table" then
            for author, maxCounter in pairs(st.authorMax) do
                maxCounter = tonumber(maxCounter)
                if type(author) == "string" and author ~= "" and maxCounter then
                    sawAdminMax = true
                    local prev = tonumber(advertised[author]) or 0
                    if maxCounter > prev then
                        advertised[author] = maxCounter
                    end
                end
            end
        end
    end
    if not sawAdminMax and type(self.state.authorMax) == "table" then
        for author, maxCounter in pairs(self.state.authorMax) do
            maxCounter = tonumber(maxCounter)
            if type(author) == "string" and author ~= "" and maxCounter then
                advertised[author] = maxCounter
            end
        end
    end
    local localMax = (self.ComputeAuthorMax and self:ComputeAuthorMax(profileId)) or {}
    local missing = self:ComputeMissingLogRequests(contig, advertised, localMax)
    if type(missing) == "table" and #missing > 0 then
        return false
    end
    local remoteWindows = self.state.authorWindowSummary
    if type(remoteWindows) == "table" and self.ComputeWindowMismatchRequests then
        local integrity = self:ComputeWindowMismatchRequests(profileId, remoteWindows, contig)
        if type(integrity) == "table" and #integrity > 0 then
            return false
        end
    end
    if self:_HasUnresolvedRemoteWindowMismatch(profileId, contig) then
        return false
    end
    return true
end

function Sync:ConsiderIdentityAdminSideEffects(profileId)
    if type(profileId) ~= "string" or profileId == "" then
        return
    end
    if self._consideringIdentitySideEffects then
        return
    end
    self._consideringIdentitySideEffects = true

    local function finish()
        self._consideringIdentitySideEffects = nil
    end

    if not self.state or not self.state.active then
        if self._identityAdminReconcileNeeded then
            self._identityAdminReconcileNeeded[profileId] = nil
        end
        if self._pendingLiveRelationship then
            self._pendingLiveRelationship[profileId] = nil
        end
        if self._identityAdminReconcilePending then
            self._identityAdminReconcilePending[profileId] = nil
        end
        finish()
        return
    end
    -- Coordinator failover abandons pending identity-admin grants. Deferred
    -- live relationship logs still belong to every session member.
    if not self.state.isCoordinator then
        if self._identityAdminReconcileNeeded then
            self._identityAdminReconcileNeeded[profileId] = nil
        end
        if self._identityAdminReconcilePending then
            self._identityAdminReconcilePending[profileId] = nil
        end
        if self.FlushPendingLiveRelationshipLogs then
            self:FlushPendingLiveRelationshipLogs(profileId)
        end
        finish()
        return
    end
    if self.state.profileId ~= profileId then
        finish()
        return
    end

    if self.FlushPendingLiveRelationshipLogs then
        self:FlushPendingLiveRelationshipLogs(profileId)
    end

    if not (self._identityAdminReconcileNeeded and self._identityAdminReconcileNeeded[profileId]) then
        finish()
        return
    end
    if not self:IsIdentityAdminReconcileReady(profileId) then
        finish()
        return
    end
    self._identityAdminReconcileNeeded[profileId] = nil
    if self._identityAdminReconcilePending then
        self._identityAdminReconcilePending[profileId] = nil
    end
    local profile = self:FindLocalProfileById(profileId)
    if profile and profile.ReconcileIdentityAdmins then
        profile:ReconcileIdentityAdmins()
    end
    if self.ReconcileSessionAuthorization then
        self:ReconcileSessionAuthorization(profileId, "identity_admin_reconcile")
    end
    finish()
end

function Sync:ScheduleIdentityAdminReconcile(profileId)
    if type(profileId) ~= "string" or profileId == "" then
        return
    end
    if not self.state or not self.state.active or not self.state.isCoordinator then
        return
    end
    if self.state.profileId ~= profileId then
        return
    end

    self._identityAdminReconcileNeeded = self._identityAdminReconcileNeeded or {}
    self._identityAdminReconcileNeeded[profileId] = true
    self._identityAdminReconcilePending = self._identityAdminReconcilePending or {}
    if self._identityAdminReconcilePending[profileId] then
        return
    end
    self._identityAdminReconcilePending[profileId] = true

    local function run()
        if self._identityAdminReconcilePending then
            self._identityAdminReconcilePending[profileId] = nil
        end
        self:ConsiderIdentityAdminSideEffects(profileId)
    end

    if type(self.RunAfter) == "function" then
        self:RunAfter(0, run)
    else
        run()
    end
end

-- Function Emit a concise member-point summary for session lifecycle logs.
-- @param profileId string Stable profile id
-- @param context string Path/context label for diagnostics
-- @return nil
function Sync:LogSessionPointsSummary(profileId, context)
    local profile = self:FindLocalProfileById(profileId)
    if not profile or not SF.Debug then return end

    local summary = _BuildPointsSummary(profile)
    SF.Debug:Info("SYNC_SESSION", "Session state (%s): profileId=%s pointsSource=derived_logs members=%d pointsSum=%d pointsChecksum=%d",
        tostring(context or "unknown"), tostring(profileId), summary.count, summary.sum, summary.checksum)
end

-- Function Extract stable log id from net table (supports multiple field names)
-- @param t table Log table
-- @return string|nil logId
function Sync:_ExtractLogId(t)
    if type(t) ~= "table" then return nil end
    return t._logId or t.logId or t._id or t.id
end

-- Function Extract author and counter from net table (supports multiple field names)
-- @param t table Log table
-- @return string|nil author
function Sync:_ExtractAuthorCounter(t)
    if type(t) ~= "table" then return nil, nil end
    local author = t._author or t.author
    local counter = t._counter or t.counter
    if type(counter) == "string" then counter = tonumber(counter) end
    counter = tonumber(counter)
    if counter then counter = math.floor(counter) end
    return author, counter
end

-- Session-only memory for BIS_OUTCOME rows that a controlling session refused
-- to store. The author's counter still advanced, so repair has to treat the
-- row as present or it will request the same hole for the rest of the session.
-- This is not SavedVariables and is not part of the advertised author frontier.
function Sync:_SuppressedBisRows(profileId)
    local state = self.state
    if type(state) ~= "table" or type(state._suppressedBisOutcomes) ~= "table" then
        return nil
    end
    if type(profileId) ~= "string" or profileId == "" then
        return nil
    end
    local rows = state._suppressedBisOutcomes[profileId]
    if type(rows) ~= "table" then
        return nil
    end
    return rows
end

function Sync:_SuppressedBisFingerprint(profileId, logId)
    if type(logId) ~= "string" or logId == "" then
        return nil
    end
    if type(profileId) ~= "string" or profileId == "" then
        return nil
    end
    local state = self.state
    local byProfile = state and state._suppressedBisByLogId
    local byId = type(byProfile) == "table" and byProfile[profileId] or nil
    if type(byId) ~= "table" then
        return nil
    end
    return tonumber(byId[logId])
end

function Sync:_FoldSuppressedIntoAuthorMax(exactSource)
    local state = Sync.state
    local profileId = type(state) == "table" and state.profileId or nil
    local rows = Sync:_SuppressedBisRows(profileId)
    if not rows then
        return exactSource
    end
    local folded = nil
    for _, row in pairs(rows) do
        if type(row) == "table" and type(row.author) == "string" and row.author ~= "" then
            local counter = tonumber(row.counter)
            if counter and counter >= 1 then
                counter = math.floor(counter)
                if not folded then
                    folded = {}
                    if type(exactSource) == "table" then
                        for author, existing in pairs(exactSource) do
                            folded[author] = existing
                        end
                    end
                end
                local prev = tonumber(folded[row.author]) or 0
                if counter > prev then
                    folded[row.author] = counter
                end
            end
        end
    end
    return folded or exactSource
end

-- Current-session repair rows only. A missing timestamp or epoch stays
-- importable. Takeover sets coordEpoch to oldEpoch + 1 when that is still
-- ahead of server time, so a same-second row would look historical. Only
-- that one-second lead uses server time as the cutoff. A larger gap stays
-- on coordEpoch so older history is not reclassified.
function Sync:_ShouldSuppressRepairBisOutcome(profile, logTable)
    if type(logTable) ~= "table" or type(self.state) ~= "table" then
        return false
    end
    local types = SF.LootLogEventTypes
    local eventType = logTable._eventType or logTable.eventType
    if not types or eventType ~= types.BIS_OUTCOME then
        return false
    end
    if not profile or not profile.SessionControlsAutomaticBis or not profile:SessionControlsAutomaticBis() then
        return false
    end
    local coordinator = self.state.coordinator
    if type(coordinator) ~= "string" or coordinator == "" then
        return false
    end
    local epoch = tonumber(self.state.coordEpoch)
    if not epoch then
        return false
    end
    local now = self._Now and tonumber(self:_Now())
    if type(now) == "number" and epoch > now and (epoch - now) <= 1 then
        epoch = now
    end
    local timestamp = tonumber(logTable._timestamp or logTable.timestamp)
    if not timestamp or timestamp < epoch then
        return false
    end
    local author = logTable._author or logTable.author
    if self:_SamePlayer(author, coordinator) then
        return false
    end
    return true
end

function Sync:_RememberSuppressedAutomaticBisOutcome(profileId, logTable)
    if type(self.state) ~= "table" or type(profileId) ~= "string" or profileId == "" then
        return false
    end
    if type(logTable) ~= "table" then
        return false
    end
    local author = logTable._author or logTable.author
    local counter = tonumber(logTable._counter or logTable.counter)
    local id = logTable._id or logTable.id
    if type(author) ~= "string" or author == "" or not counter then
        return false
    end
    if type(id) ~= "string" or id == "" then
        return false
    end
    counter = math.floor(counter)
    if counter < 1 then
        return false
    end
    local fingerprint = tonumber(logTable._fingerprint or logTable.fingerprint)
    if not fingerprint and SF.LootLog and SF.LootLog.ComputeFingerprintFromTable then
        fingerprint = tonumber(SF.LootLog.ComputeFingerprintFromTable(logTable))
    end
    if not fingerprint then
        return false
    end
    self.state._suppressedBisOutcomes = self.state._suppressedBisOutcomes or {}
    local byProfile = self.state._suppressedBisOutcomes[profileId]
    if not byProfile then
        byProfile = {}
        self.state._suppressedBisOutcomes[profileId] = byProfile
    end
    local rowKey = author .. "\0" .. tostring(counter)
    local previous = byProfile[rowKey]
    byProfile[rowKey] = {
        author = author,
        counter = counter,
        id = id,
        fingerprint = fingerprint,
    }
    self.state._suppressedBisByLogId = self.state._suppressedBisByLogId or {}
    local byId = self.state._suppressedBisByLogId[profileId]
    if not byId then
        byId = {}
        self.state._suppressedBisByLogId[profileId] = byId
    end
    if type(previous) == "table" and type(previous.id) == "string" and previous.id ~= id then
        byId[previous.id] = nil
    end
    byId[id] = fingerprint
    return true
end

-- Structural validation only. An invalid repair row is left for MergeLogs,
-- which rejects it, instead of being remembered as a counter we never stored.
function Sync:_RepairBisOutcomeWireValid(profile, logTable)
    if not (SF.LootLog and SF.LootLog.ValidateTable) then
        return false
    end
    return SF.LootLog.ValidateTable(logTable, {
        allowUnknownEventType = false,
        profile = profile,
    }) == true
end

-- Drop current-session non-coordinator BIS_OUTCOME rows from an AUTH_LOGS
-- batch. Remember each dropped counter so the repair can complete. Direct
-- MergeLogTables and snapshot import are unchanged.
function Sync:_PartitionRepairBisOutcomes(profileId, logs)
    if type(logs) ~= "table" then
        return logs
    end
    local profile = self.FindLocalProfileById and self:FindLocalProfileById(profileId) or nil
    local kept = nil
    for i = 1, #logs do
        local row = logs[i]
        local suppress = self:_ShouldSuppressRepairBisOutcome(profile, row)
            and self:_RepairBisOutcomeWireValid(profile, row)
            and self:_RememberSuppressedAutomaticBisOutcome(profileId, row)
        if suppress then
            if not kept then
                kept = {}
                for j = 1, i - 1 do
                    kept[j] = logs[j]
                end
            end
            if SF.Debug then
                local author, counter = self:_ExtractAuthorCounter(row)
                SF.Debug:Verbose("SYNC", "Ignoring repair BIS_OUTCOME from %s counter %s; the session coordinator is the automatic writer",
                    tostring(author), tostring(counter))
            end
        elseif kept then
            kept[#kept + 1] = row
        end
    end
    return kept or logs
end

-- Function Compute highest contiguous counter prefix we have for an author (1..N with no gaps)
-- @param profileId string Stable profile id
-- @param author string Author name
-- @return number contig Highest contiguous counter (0 if none)
function Sync:_ComputeContigCounter(profileId, author)
    if type(profileId) ~= "string" or profileId == "" then return 0 end
    if type(author) ~= "string" or author == "" then return 0 end

    local profile = self:FindLocalProfileById(profileId)
    if not profile then return 0 end

    local seen = {}
    local matches = {}

    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        local matched = a ~= nil and matches[a]
        if a ~= nil and matched == nil then
            matched = AuthorsMatch(a, author) and true or false
            matches[a] = matched
        end
        if matched then
            local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
            c = tonumber(c)
            if c then
                c = math.floor(c)
                if c >= 1 then
                    seen[c] = true
                end
            end
        end
    end

    local suppressed = self:_SuppressedBisRows(profileId)
    if suppressed then
        for _, row in pairs(suppressed) do
            if type(row) == "table" and AuthorsMatch(row.author, author) then
                local c = tonumber(row.counter)
                if c and c >= 1 then
                    seen[math.floor(c)] = true
                end
            end
        end
    end

    local contig = 0
    while seen[contig +1] do
        contig = contig + 1
    end
    return contig
end

-- Function Compute highest contiguous counter prefix we have for all authors.
-- @param profileId string Stable profile id
-- @return table contig Map [author] = highest contiguous counter (0 if none)
function Sync:ComputeContigAuthorMax(profileId, step)
    local profile = self:FindLocalProfileById(profileId)
    if not profile then return {} end

    local seenByAuthor = {}
    local aliasesByKey = {}
    local authorKey = AuthorKeyCache()

    for _, log in ipairs(self:_GetProfileLootLogs(profile)) do
        if step then step() end
        local a = (log and log.GetAuthor and log:GetAuthor()) or (log and log._author)
        local c = (log and log.GetCounter and log:GetCounter()) or (log and log._counter)
        c = tonumber(c)

        if type(a) == "string" and a ~= "" and c and c >= 1 then
            c = math.floor(c)
            local key = authorKey(a)
            local set = seenByAuthor[key]
            if not set then
                set = {}
                seenByAuthor[key] = set
                aliasesByKey[key] = {}
            end
            set[c] = true
            aliasesByKey[key][a] = true
        end
    end

    local suppressed = self:_SuppressedBisRows(profileId)
    if suppressed then
        for _, row in pairs(suppressed) do
            local a = type(row) == "table" and row.author or nil
            local c = type(row) == "table" and tonumber(row.counter) or nil
            if type(a) == "string" and a ~= "" and c and c >= 1 then
                c = math.floor(c)
                local key = a
                local Identity = SF.LootHelperIdentity
                if Identity and Identity.CanonicalAuthorKey then
                    key = Identity.CanonicalAuthorKey(a) or a
                end
                local set = seenByAuthor[key]
                if not set then
                    set = {}
                    seenByAuthor[key] = set
                    aliasesByKey[key] = {}
                end
                set[c] = true
                aliasesByKey[key][a] = true
            end
        end
    end

    local contig = {}
    for key, set in pairs(seenByAuthor) do
        local n = 0
        while set[n + 1] do
            if step then step() end
            n = n + 1
        end
        contig[key] = n
        local aliases = aliasesByKey[key]
        if type(aliases) == "table" then
            for alias in pairs(aliases) do
                contig[alias] = n
            end
        end
    end

    return contig
end

-- Function Detect whether applying a log indicates a gap in the author/counter sequence.
-- @param profileId string Stable profile id
-- @param logTable table Must include author and counter fields
-- @return boolean hasGap True if gap detected, false otherwise
-- @return number|nil gapFrom If hasGap, the starting counter of the gap
-- @return number|nil gapTo If hasGap, the ending counter of the gap
function Sync:DetectGap(profileId, logTable)
    local author, counter = self:_ExtractAuthorCounter(logTable)
    if type(author) ~= "string" or author == "" then return false end
    if type(counter) ~= "number" or counter < 1 then return false end

    local contig = self:_ComputeContigCounter(profileId, author)
    if counter <= (contig + 1) then
        return false
    end

    return true, contig + 1, counter - 1
end

-- Function Check if there is an outstanding log range request for the given profile/author/range.
-- @param profileId string Stable profile id
-- @param author string Author name
-- @param fromCounter number Starting counter of range
-- @param toCounter number Ending counter of range
-- @param exactAuthor boolean|nil When true, only an exact raw-author request covers this range
-- @param integrityRepair boolean|nil When true, only an integrity request covers this range
-- @return boolean True if overlapping request exists, false otherwise
-- Returns true only if an existing request fully covers [fromCounter, toCounter]
-- Coverage strength:
--   logical missing does not cover exact missing or exact integrity
--   exact missing may cover logical missing, but not exact integrity
--   exact integrity may cover exact missing and logical missing over the same range
function Sync:_HasOutstandingLogRangeRequest(profileId, author, fromCounter, toCounter, exactAuthor, integrityRepair)
    if type(self.state) ~= "table" then return false end
    if type(self.state.requests) ~= "table" then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end
    if type(author) ~= "string" or author == "" then return false end

    fromCounter = tonumber(fromCounter)
    toCounter = tonumber(toCounter)
    if not fromCounter or not toCounter then return false end

    local neededExact = exactAuthor == true
    local neededIntegrity = integrityRepair == true

    for _, req in pairs(self.state.requests) do
        if type(req) == "table" and type(req.meta) == "table" then
            if req.kind == "NEED_LOGS" or req.kind == "LOG_REQ" or req.kind == "ADMIN_LOG_REQ" then
                local m = req.meta
                if m.profileId == profileId and m.author == author then
                    local f = tonumber(m.fromCounter)
                    local t = tonumber(m.toCounter)
                    if f and t then
                        if f <= fromCounter and t >= toCounter then
                            local outstandingIntegrity = m.integrityRepair == true
                            local outstandingExact = self:_IsExactAuthorRepair(m)
                            if neededIntegrity then
                                if outstandingIntegrity then
                                    return true
                                end
                            elseif neededExact then
                                if outstandingExact then
                                    return true
                                end
                            else
                                return true
                            end
                        end
                    end
                end
            end
        end
    end

    return false
end

-- Function send a LOG_REQ (admin-to-admin gap repair). This is like _SendAdminLogReq, but works for any admin.
-- @param req table Request state table
-- @param target string "Name-Realm" of target admin
-- @return boolean True if send succeeded, false otherwise
function Sync:_SendLogReq(req, target)
    if not self.state.active then return false end
    if not SF.LootHelperComm then return false end
    if type(target) ~= "string" or target == "" then return false end
    if type(req) ~= "table" or type(req.meta) ~= "table" then return false end

    local meta = req.meta
    local sessionId = meta.sessionId or self.state.sessionId
    local profileId = meta.profileId or self.state.profileId
    if type(sessionId) ~= "string" or sessionId == "" then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end

    -- Only admins should send LOG_REQ (receiver enforces too, but avoid noise)
    local me = self:_SelfId()
    if not self:IsSenderAuthorized(profileId, me) then return false end

    local payload = {
        sessionId   = sessionId,
        profileId   = profileId,
        requestId   = req.id,
        author      = meta.author,
        fromCounter = meta.fromCounter,
        toCounter   = meta.toCounter,
        supportsEnc = meta.supportsEnc,
        exactAuthor = self:_IsExactAuthorRepair(meta) or nil,
        integrityRepair = meta.integrityRepair == true or nil,
    }
    local grantFields = self._CatchUpRequestGrantFields and self:_CatchUpRequestGrantFields(target) or nil
    if type(grantFields) == "table" then
        if grantFields.needsAdminGrant then
            payload.needsAdminGrant = true
        end
        if type(grantFields.adminGrantMember) == "string" then
            payload.adminGrantMember = grantFields.adminGrantMember
        end
    end

    return SF.LootHelperComm:Send(
        "CONTROL",
        self.MSG.LOG_REQ,
        payload,
        "WHISPER",
        target,
        "NORMAL"
    )
end

-- Function Spam-guarded gap repair request (used by NEW_LOG handler)
-- Chooses LOG_REQ if we're an admin; otherwise uses NEED_LOGS
-- @param profileId string Stable profile id
-- @param author string Author name
-- @param gapFrom number Starting counter of gap
-- @param gapTo number Ending counter of gap
-- @param reason string|nil Optional reason for logging
-- @return boolean True if request sent, false otherwise
function Sync:RequestGapRepair(profileId, author, gapFrom, gapTo, reason)
    if not self.state.active then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end
    if self.state.profileId and self.state.profileId ~= profileId then return false end
    if type(author) ~= "string" or author == "" then return false end

    gapFrom = tonumber(gapFrom)
    gapTo = tonumber(gapTo)
    if not gapFrom or not gapTo then return false end
    gapFrom = math.max(1, math.floor(gapFrom))
    gapTo = math.max(1, math.floor(gapTo))
    if gapFrom > gapTo then return false end

    -- Suppress only if we already have a request that fully covers this range
    if self:_HasOutstandingLogRangeRequest(profileId, author, gapFrom, gapTo) then
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Gap repair suppressed (outstanding request covers %s [%d-%d])", tostring(author), gapFrom, gapTo)
        end
        return false
    end

    -- Per-author cooldown
    self.state.gapRepair = self.state.gapRepair or {}
    local key = ("%s|%s"):format(profileId, author)
    local now = self:_Now()
    local cooldown = tonumber(self.cfg.gapRepairCooldownSec) or 2

    local rec = self.state.gapRepair[key]
    if type(rec) == "table" and type(rec.lastAt) == "number" then
        if (now - rec.lastAt) < cooldown then
            if SF.Debug then
                SF.Debug:Verbose("SYNC", "Gap repair suppressed (cooldown active for %s, lastAt=%.2f, now=%.2f, cooldown=%.2f)",
                    tostring(author), rec.lastAt, now, cooldown)
            end
            return false
        end
    end

    local ok = self:QueueRepairRanges(profileId, {
        {
            author = author,
            fromCounter = gapFrom,
            toCounter = gapTo,
            mode = "missing",
        }
    }, {
        mode = "missing",
        reason = reason or "gap-repair",
        expedite = true,
    })

    if ok then
        self.state.gapRepair[key] = { lastAt = now, fromCounter = gapFrom, toCounter = gapTo }
        if SF.Debug then
            SF.Debug:Verbose("SYNC", "Gap repair queued for %s: %s [%d-%d] (%s)",
                tostring(profileId), tostring(author), gapFrom, gapTo, tostring(reason or "no reason"))
        end
    end

    return ok
end

function Sync:RequestIntegrityRepairRanges(profileId, ranges, reason, preferredTarget, opts)
    if not self.state.active then return false end
    if type(profileId) ~= "string" or profileId == "" then return false end
    if self.state.profileId and self.state.profileId ~= profileId then return false end
    if type(ranges) ~= "table" or #ranges == 0 then return false end

    opts = type(opts) == "table" and opts or {}
    self:_BindSessionWindowEvidence(ranges)

    local targets = nil
    if type(preferredTarget) == "string" and preferredTarget ~= ""
        and self._PreferredRepairTargetRoutable
        and not self:_PreferredRepairTargetRoutable(preferredTarget)
    then
        preferredTarget = nil
    end
    if type(preferredTarget) == "string" and preferredTarget ~= "" then
        targets = { preferredTarget }
    else
        -- The preferred advertiser is not a current route. Ask whoever is
        -- still authorized instead of a revoked or unproven coordinator.
        local routes = self._CurrentAuthorizedRoutingTargets and self:_CurrentAuthorizedRoutingTargets() or nil
        if type(routes) ~= "table" or #routes == 0 then
            if self._NoteMissingRoute then
                self:_NoteMissingRoute("_noIntegrityTargetWarnedFor", "Cannot request integrity repair: no targets available", reason)
            elseif SF.Debug then
                SF.Debug:Warn("SYNC", "Cannot request integrity repair: no targets available (profileId=%s reason=%s)",
                    tostring(profileId), tostring(reason))
            end
            if opts.backgroundRepair == true then
                return false, "no_targets"
            end
            if self.QueueRepairRanges then
                local rest = {}
                local maxRanges = tonumber(self.cfg and self.cfg.maxMissingRangesPerNeededLogs) or 8
                for _, range in ipairs(ranges) do
                    if type(range) == "table"
                        and type(range.author) == "string"
                        and type(range.fromCounter) == "number"
                        and type(range.toCounter) == "number"
                        and range.fromCounter >= 1
                        and range.toCounter >= 1
                    then
                        range.mode = range.mode or "integrity"
                        range.exactAuthor = true
                        rest[#rest + 1] = range
                    end
                    if #rest >= maxRanges then break end
                end
                if #rest > 0 then
                    local queued, dropped, retained = self:QueueRepairRanges(profileId, rest, {
                        mode = "integrity",
                        reason = reason or "no-route",
                        preferredTarget = preferredTarget,
                        exactAuthor = true,
                    })
                    if self.state and self.state._userInitiatedSync == true
                        and (tonumber(dropped) or 0) > 0
                        and not queued
                        and (tonumber(retained) or 0) == 0
                    then
                        self.state._userSyncRegisterRejected = true
                    end
                end
            end
            return false, "no_targets"
        end
        targets = routes
    end

    local supportsEnc =
        (SF.SyncProtocol and SF.SyncProtocol.GetSupportedEncodings)
            and SF.SyncProtocol.GetSupportedEncodings()
            or nil

    local count = 0
    for _, range in ipairs(ranges) do
        if type(range) == "table"
            and type(range.author) == "string"
            and type(range.fromCounter) == "number"
            and type(range.toCounter) == "number"
            and range.fromCounter >= 1
            and range.toCounter >= 1
        then
            self:_UpgradeOutstandingLogRangeEvidence(
                profileId,
                range.author,
                range.fromCounter,
                range.toCounter,
                range
            )
        end
        if type(range) == "table"
            and type(range.author) == "string"
            and type(range.fromCounter) == "number"
            and type(range.toCounter) == "number"
            and range.fromCounter >= 1
            and range.toCounter >= 1
            and not self:_HasOutstandingLogRangeRequest(profileId, range.author, range.fromCounter, range.toCounter, true, true)
        then
            local fallback = {}
            for i = 2, #targets do
                fallback[#fallback + 1] = targets[i]
            end

            local requestId = self:NewRequestId()
            local kind = (self.state.isCoordinator or self:CanSelfCoordinate(profileId)) and "LOG_REQ" or "NEED_LOGS"
            local meta = {
                sessionId = self.state.sessionId,
                profileId = profileId,
                author = range.author,
                fromCounter = range.fromCounter,
                toCounter = range.toCounter,
                supportsEnc = supportsEnc,
                targets = fallback,
                integrityRepair = true,
                exactAuthor = true,
                reason = reason,
                preferredTarget = preferredTarget,
                backgroundRepair = opts.backgroundRepair == true,
                queueAttempts = tonumber(opts.queueAttempts) or 0,
            }
            if self._StampUserInitiatedRequest then
                self:_StampUserInitiatedRequest(meta)
            end
            self:_CopyExpectedWindowEvidence(range, meta)
            local ok = self:RegisterRequest(requestId, kind, targets[1], meta)
            if ok then
                count = count + 1
            end
        end
    end

    if count > 0 and SF.Debug then
        SF.Debug:Info("SYNC", "Requested %d integrity repair ranges for profile %s (%s)",
            count, tostring(profileId), tostring(reason or "unknown"))
    end

    return count > 0
end

function Sync:AdvertiseProfileMutation(profileId, ranges, reason)
    if type(profileId) ~= "string" or profileId == "" then return false end
    ranges = type(ranges) == "table" and ranges or {}
    for _, range in ipairs(ranges) do
        if type(range) == "table" then
            range.mode = range.mode or "integrity"
            range.exactAuthor = true
        end
    end
    self:_AttachExactWindowEvidence(ranges, self:ComputeAuthorWindowSummary(profileId) or {})
    self.state._pendingMutationAdvertisement = {
        profileId = profileId,
        ranges = ranges,
        reason = reason,
    }
    return true
end
