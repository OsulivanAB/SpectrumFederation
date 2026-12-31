-- Grab the namespace
local addonName, SF = ...

-- Note: Will need a reset profile, delete profile, create profile, rename profile, manage admins, get/set for both safe modes for UI to use

-- ============================================================================
-- Loot Profile
-- ============================================================================

local LootProfile = {}
LootProfile.__index = LootProfile

-- Long loops pause inside a background job. JobLane.lua loads first.
local lane = SF.LootJobs or {}

local function SortRows(list, less)
    -- Not tail calls: the caller stays on the stack for error traces.
    if lane.running then
        lane.Sort(list, less)
    else
        table.sort(list, less)
    end
end

local function GearUpdatingText()
    local fallback = "Gear data is still updating. Try again in a moment."
    return SF.LocaleText and SF.LocaleText("LOOT_GEAR_UPDATING", fallback) or fallback
end

local PROFILE_META_VERSION = 1
local PROFILE_SNAPSHOT_VERSION = 1

local function CopyTableShallow(src)
	if type(src) ~= "table" then return {} end
	local dst = {}
	for k, v in pairs(src) do
		dst[k] = v
	end
	return dst
end

local RAID_CHECK_SLOT_DEFAULTS = {
	head = true,
	neck = true,
	shoulders = true,
	back = true,
	chest = true,
	wrist = true,
	hands = true,
	belt = true,
	legs = true,
	boots = true,
	rings = true,
	trinkets = true,
	weapon = true,
	offHand = true,
}

local RAID_CHECK_DEFAULTS = {
	enableWhispersPreRaid = false,
	enableWhispersRaid = false,
	enableWhispersRaidPrepared = true,
	whisperTemplatePreRaidMissing = "Spectrum Federation: You're missing the following requirements: {missing}.",
	whisperTemplateRaidMissing = "Spectrum Federation: You're missing the following requirements: {missing}. No new {point_name} awarded.",
	whisperTemplateRaidPrepared = "Spectrum Federation: You've been awarded {points_awarded} {point_name}. Thanks for showing up prepared and on time!",
	pointsAwardPerRaidCheck = 0.5,
	checkGemsInSockets = true,
	requireMetaGem = false,
	requireMinimumItemLevel = false,
	minimumItemLevel = nil,
	itemLevelWhisperDefaultsApplied = true,
	slots = RAID_CHECK_SLOT_DEFAULTS,
}

local LOOT_MODE_POINT_BASED = "point_based"
local LOOT_MODE_REWARD_POT = "reward_pot"
local DEDUCTION_TYPE_FLAT = "flat"
local DEDUCTION_TYPE_PERCENT = "percent"

local REWARD_POT_DEFAULTS = {
	startingPotCopper = 0,
	deductionType = DEDUCTION_TYPE_FLAT,
	deductionValue = 0,
}

local RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS = {
	recordAwards = true,
	recordAllAwardTypes = true,
	allowedResponses = {},
	bisResponses = {},
}

local function CopyRCLootCouncilIntegrationDefaults()
	return {
		recordAwards = RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS.recordAwards,
		recordAllAwardTypes = RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS.recordAllAwardTypes,
		allowedResponses = {},
		bisResponses = {},
	}
end

local function IsSequentialLogCounter(counter)
	if SF.LootLog and SF.LootLog.IsSequentialCounter then
		return SF.LootLog.IsSequentialCounter(counter)
	end
	return type(counter) == "number" and counter >= 1 and counter == math.floor(counter)
end

local function NormalizeAllowedResponse(value)
	if type(value) ~= "string" then
		return nil
	end
	local trimmed = strtrim(value)
	if trimmed == "" then
		return nil
	end
	return trimmed
end

local function CopyAllowedResponses(values)
	local copied = {}
	local seen = {}
	if type(values) ~= "table" then
		return copied
	end
	for _, value in ipairs(values) do
		local trimmed = NormalizeAllowedResponse(value)
		if trimmed then
			local key = string.lower(trimmed)
			if not seen[key] then
				seen[key] = true
				copied[#copied + 1] = trimmed
			end
		end
	end
	return copied
end

local function CopyBisResponses(values)
	local copied = {}
	local seen = {}
	if type(values) ~= "table" then
		return copied
	end
	for _, value in ipairs(values) do
		local entry
		if type(value) == "string" then
			local trimmed = NormalizeAllowedResponse(value)
			if trimmed then
				entry = {
					key = "text:" .. string.lower(trimmed),
					text = trimmed,
				}
			end
		elseif type(value) == "table" then
			local text = NormalizeAllowedResponse(value.text or value.label)
			local responseId = value.responseId
			if responseId == nil then
				responseId = value.responseID
			end
			local typeCode = value.typeCode
			if type(typeCode) ~= "string" or strtrim(typeCode) == "" then
				typeCode = nil
			else
				typeCode = strtrim(typeCode)
			end
			local isAwardReason = value.isAwardReason and true or false
			if isAwardReason and responseId ~= nil then
				entry = {
					key = string.format("ctx:awardReason|%s|1", tostring(responseId)),
					text = text or tostring(responseId),
					responseId = responseId,
					isAwardReason = true,
				}
			elseif responseId ~= nil then
				entry = {
					key = string.format("ctx:%s|%s|0", tostring(typeCode or "default"), tostring(responseId)),
					text = text or tostring(responseId),
					typeCode = typeCode or "default",
					responseId = responseId,
					isAwardReason = false,
				}
			elseif text then
				entry = {
					key = "text:" .. string.lower(text),
					text = text,
				}
			end
		end
		if entry and entry.key and not seen[entry.key] then
			seen[entry.key] = true
			copied[#copied + 1] = entry
		end
	end
	return copied
end

local function BisResponseDisplayId(entry)
	if type(entry) == "table" then
		return entry.key or entry.text
	end
	return entry
end

local function BisEntryMatchesCanonical(entry, response, meta)
	if type(entry) ~= "table" then
		return false
	end
	meta = meta or {}
	if entry.responseId ~= nil then
		if meta.responseId == nil then
			return false
		end
		if tostring(entry.responseId) ~= tostring(meta.responseId) then
			return false
		end
		local entryAward = entry.isAwardReason and true or false
		local metaAward = meta.isAwardReason and true or false
		if entryAward ~= metaAward then
			return false
		end
		if entryAward then
			return true
		end
		local entryCode = entry.typeCode or "default"
		local metaCode = meta.typeCode or "default"
		return entryCode == metaCode
	end
	local text = NormalizeAllowedResponse(response)
	if not text or type(entry.text) ~= "string" then
		return false
	end
	return string.lower(entry.text) == string.lower(text)
end

local function NormalizeLootMode(value)
	if value == LOOT_MODE_REWARD_POT then
		return LOOT_MODE_REWARD_POT
	end
	return LOOT_MODE_POINT_BASED
end

local function NormalizeDeductionType(value)
	if value == DEDUCTION_TYPE_PERCENT then
		return DEDUCTION_TYPE_PERCENT
	end
	return DEDUCTION_TYPE_FLAT
end

-- Local user-facing mutators use effective admin/owner. Canonical
-- IsCurrentUserAdmin / IsCurrentUserOwner remain membership queries.
local function CurrentUserHasEffectiveLocalAdmin(profile)
    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalAdmin then
        return Imp:IsEffectiveLocalAdmin(profile)
    end
    return profile:IsCurrentUserAdmin()
end

local function CurrentUserHasEffectiveLocalOwner(profile)
    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalOwner and profile.IsCurrentUserOwner and profile:IsCurrentUserOwner() then
        return Imp:IsEffectiveLocalOwner(profile)
    end
    if Imp and Imp.IsActive and Imp:IsActive() then
        local active = SF.lootHelperDB and SF.lootHelperDB.activeProfile
        if active and profile and active.GetProfileId and profile.GetProfileId then
            if active:GetProfileId() == profile:GetProfileId() then
                return false
            end
        elseif active == profile then
            return false
        end
    end
    if profile.IsCurrentUserEffectiveOwner then
        return profile:IsCurrentUserEffectiveOwner()
    end
    return profile:IsCurrentUserOwner()
end

local function NormalizeNonNegativeNumber(value, defaultValue)
	local amount = tonumber(value)
	if amount == nil then
		amount = tonumber(defaultValue) or 0
	end
	if amount < 0 then
		amount = 0
	end
	return amount
end

local function NormalizeCopper(value)
	return math.floor(NormalizeNonNegativeNumber(value, 0))
end

local function NormalizeMinimumItemLevel(value)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.NormalizeMinimumItemLevel then
		return Policy.NormalizeMinimumItemLevel(value)
	end
	local amount = tonumber(value)
	if not amount then
		return nil
	end
	if amount < 0 then
		amount = 0
	end
	amount = math.floor(amount + 0.5)
	if amount > 99999 then
		amount = 99999
	end
	return amount
end

local function NoteItemLevelPolicyChanged()
	local raidCheck = SF.RaidCheck
	if raidCheck and raidCheck.NoteEquipmentPolicyConfigChanged then
		raidCheck:NoteEquipmentPolicyConfigChanged()
	end
end

-- One control message per actual edit. No session means the local write stands.
local function PublishRaidCheckItemLevelPolicy(self)
	local Sync = SF.LootHelperSync
	if Sync and Sync.PublishRaidCheckItemLevelPolicy and self.GetProfileId then
		Sync:PublishRaidCheckItemLevelPolicy(self:GetProfileId())
	end
end

local function NormalizeRaidCheckPointsAward(value)
	local amount = tonumber(value)
	if amount == nil then
		amount = RAID_CHECK_DEFAULTS.pointsAwardPerRaidCheck
	end

	amount = math.max(0, math.min(1, amount))
	amount = math.floor((amount / 0.5) + 0.5) * 0.5
	return amount
end

local function CopyRaidCheckDefaults()
	return {
		enableWhispersPreRaid = RAID_CHECK_DEFAULTS.enableWhispersPreRaid,
		enableWhispersRaid = RAID_CHECK_DEFAULTS.enableWhispersRaid,
		enableWhispersRaidPrepared = RAID_CHECK_DEFAULTS.enableWhispersRaidPrepared,
		whisperTemplatePreRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplatePreRaidMissing,
		whisperTemplateRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplateRaidMissing,
		whisperTemplateRaidPrepared = RAID_CHECK_DEFAULTS.whisperTemplateRaidPrepared,
		pointsAwardPerRaidCheck = RAID_CHECK_DEFAULTS.pointsAwardPerRaidCheck,
		checkGemsInSockets = RAID_CHECK_DEFAULTS.checkGemsInSockets,
		requireMetaGem = RAID_CHECK_DEFAULTS.requireMetaGem,
		requireMinimumItemLevel = RAID_CHECK_DEFAULTS.requireMinimumItemLevel,
		minimumItemLevel = RAID_CHECK_DEFAULTS.minimumItemLevel,
		itemLevelWhisperDefaultsApplied = RAID_CHECK_DEFAULTS.itemLevelWhisperDefaultsApplied,
		slots = CopyTableShallow(RAID_CHECK_DEFAULTS.slots),
	}
end

local function NormalizeSlotKey(key)
	if type(key) ~= "string" then return nil end
	if key == "mainHand" then
		return "weapon"
	end
	return key
end

function LootProfile:_EnsureRaidCheckConfig()
	if type(self._raidCheckConfig) ~= "table" then
		self._raidCheckConfig = CopyRaidCheckDefaults()
	end

	local cfg = self._raidCheckConfig

	if type(cfg.slots) ~= "table" then
		cfg.slots = CopyTableShallow(RAID_CHECK_DEFAULTS.slots)
	end

	if cfg.slots.mainHand ~= nil then
		if cfg.slots.weapon == nil then
			cfg.slots.weapon = not not cfg.slots.mainHand
		end
		cfg.slots.mainHand = nil
	end

	for slotKey, defaultEnabled in pairs(RAID_CHECK_SLOT_DEFAULTS) do
		if cfg.slots[slotKey] == nil then
			cfg.slots[slotKey] = defaultEnabled
		end
	end

	cfg.enableWhispersPreRaid = cfg.enableWhispersPreRaid and true or false
	cfg.enableWhispersRaid = cfg.enableWhispersRaid and true or false
	cfg.enableWhispersRaidPrepared = cfg.enableWhispersRaidPrepared ~= false
	if type(cfg.whisperTemplatePreRaidMissing) ~= "string" or cfg.whisperTemplatePreRaidMissing == "" then
		cfg.whisperTemplatePreRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplatePreRaidMissing
	end
	if type(cfg.whisperTemplateRaidMissing) ~= "string" or cfg.whisperTemplateRaidMissing == "" then
		cfg.whisperTemplateRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplateRaidMissing
	end
	if type(cfg.whisperTemplateRaidPrepared) ~= "string" or cfg.whisperTemplateRaidPrepared == "" then
		cfg.whisperTemplateRaidPrepared = RAID_CHECK_DEFAULTS.whisperTemplateRaidPrepared
	end
	cfg.pointsAwardPerRaidCheck = NormalizeRaidCheckPointsAward(cfg.pointsAwardPerRaidCheck)
	cfg.checkGemsInSockets = cfg.checkGemsInSockets ~= false
	cfg.requireMetaGem = cfg.requireMetaGem and true or false
	cfg.requireMinimumItemLevel = cfg.requireMinimumItemLevel and true or false
	cfg.minimumItemLevel = NormalizeMinimumItemLevel(cfg.minimumItemLevel)
	if not cfg.itemLevelWhisperDefaultsApplied then
		local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
		local isLegacy = Policy and Policy.IsLegacyEnchantGemWhisper
		if isLegacy then
			if isLegacy(cfg.whisperTemplatePreRaidMissing, "pre") then
				cfg.whisperTemplatePreRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplatePreRaidMissing
			end
			if isLegacy(cfg.whisperTemplateRaidMissing, "raid") then
				cfg.whisperTemplateRaidMissing = RAID_CHECK_DEFAULTS.whisperTemplateRaidMissing
			end
			cfg.itemLevelWhisperDefaultsApplied = true
		end
	end
end

function LootProfile:_EnsureRewardPotConfig()
	self._lootMode = NormalizeLootMode(self._lootMode)
	self._rewardPotStartingCopper = NormalizeCopper(self._rewardPotStartingCopper)
	self._rewardPotDeductionType = NormalizeDeductionType(self._rewardPotDeductionType)
	self._rewardPotDeductionValue = NormalizeNonNegativeNumber(self._rewardPotDeductionValue, REWARD_POT_DEFAULTS.deductionValue)
	if self._rewardPotDeductionType == DEDUCTION_TYPE_FLAT then
		self._rewardPotDeductionValue = math.floor(self._rewardPotDeductionValue)
	end
end

function LootProfile:_EnsureRaidCheckEquipmentSnapshots()
	if type(self._raidCheckEquipmentSnapshots) ~= "table" then
		self._raidCheckEquipmentSnapshots = {}
	end
end

local function CopyArray(arr)
    local out = {}
    for i = 1, #(arr or {}) do out[i] = arr[i] end
    return out
end

local function CopyRaidCheckEquipmentSlots(slotsByInventory)
	local copy = {}
	for inventorySlot, slotData in pairs(slotsByInventory or {}) do
		if type(slotData) == "table" then
			copy[inventorySlot] = {
				link = type(slotData.link) == "string" and slotData.link or nil,
				itemId = tonumber(slotData.itemId) or nil,
				texture = slotData.texture,
				itemLevel = tonumber(slotData.itemLevel) or nil,
				hasItem = slotData.hasItem and true or nil,
			}
		end
	end
	return copy
end

local function CopyRaidCheckEquipmentSnapshot(snapshot)
	if type(snapshot) ~= "table" then
		return nil
	end

	return {
		capturedAt = tonumber(snapshot.capturedAt) or nil,
		averageItemLevel = tonumber(snapshot.averageItemLevel) or nil,
		slotsByInventory = CopyRaidCheckEquipmentSlots(snapshot.slotsByInventory),
	}
end

-- Local helper functions for member ID normalization and comparison
-- @param string id Member full identifier "Name-Realm"
-- @return string normalizedId
local function NormalizeMemberId(id)
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        return SF.NameUtil.NormalizeNameRealm(id) or id
    end
    return id
end

-- Local helper function to compare two member IDs
-- @param string a Member full identifier "Name-Realm"
-- @param string b Member full identifier "Name-Realm"
-- @return boolean equal
local function SameMember(a, b)
    if SF.NameUtil and SF.NameUtil.SamePlayer then
        return SF.NameUtil.SamePlayer(a, b)
    end
    return a == b
end

-- Local helper: generate a short, very-low-collision profileId
-- We use multiple random 31-bit chunks + server time.
-- math.random is backed by WoW's securerandom RNG in modern clients.
-- @return string profileId
local function GenerateProfileId()
    local time = GetServerTime() or time()
    local ran1 = math.random(0, 0x7fffffff)
    local ran2 = math.random(0, 0x7fffffff)
    -- Format: "p_" prefix + three 8-digit zero-padded hex values (time + 2 random numbers)
    return ("p_%08x%08x%08x"):format(time, ran1, ran2)
end

local function _GetIntegrityWindowSize()
    local cfg = SF.LootHelperSync and SF.LootHelperSync.cfg
    local size = tonumber(cfg and cfg.integrityWindowSize) or 25
    size = math.floor(size)
    if size < 1 then
        size = 25
    end
    return size
end

-- ========================================================================
-- Identity + Counters (FOUNDATION)
-- ========================================================================

-- Function: Return stable profileId for this profile
-- @param none
-- @return string profileId
function LootProfile:GetProfileId()
    return self._profileId
end

-- Function: Set profileId if it is currently nil (useful for imports/migrations)
-- @param string profileId Stable profile identifier
-- @return nil
function LootProfile:SetProfileIdIfNil(profileId)
    if self._profileId ~= nil then
        return  
    end

    if type(profileId) ~= "string" or profileId == "" then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "SetProfileIdIfNil called with invalid profileId:", profileId)
        end
        return
    end

    self._profileId = profileId
end

function LootProfile:_AuthorsMatch(a, b)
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

function LootProfile:_LogicalAuthorCounterMax(author)
    local maxSeen = 0
    for existing, counter in pairs(self._authorCounters or {}) do
        local n = tonumber(counter)
        if n and n > maxSeen and self:_AuthorsMatch(existing, author) then
            maxSeen = n
        end
    end
    return maxSeen
end

-- Function: allocate and return the next counter for a given author (used when creating new logs locally).
-- IMPORTANT: This is per-profile, per-author. That's what prevents multi-writer collissions.
-- SamePlayer-equivalent author strings share one counter stream.
-- @param author string "Name-Realm" of author
-- @return number nextCounter
function LootProfile:AllocateNextCounter(author)
    if type(author) ~= "string" or author == "" then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "AllocateNextCounter called with invalid author:", author)
        end
        return nil
    end

    self._authorCounters = self._authorCounters or {}
    local nextCounter = self:_LogicalAuthorCounterMax(author) + 1
    self._authorCounters[author] = nextCounter
    return nextCounter
end

-- Runtime only, so none of it reaches SavedVariables. `rows` holds each
-- window's checksum inputs; `authorMax` matches history at `maxRevision`.
local integrityCache = setmetatable({}, { __mode = "k" })

local function IntegrityCache(profile)
    local cache = integrityCache[profile]
    if not cache then
        cache = {}
        integrityCache[profile] = cache
    end
    return cache
end

function LootProfile:_MarkIntegritySummaryDirty()
    self._authorWindowSummaryDirty = true
    integrityCache[self] = nil
end

function LootProfile:_NoteSnapshotMutation()
    self._snapshotRevision = (tonumber(self._snapshotRevision) or 0) + 1
end

-- Bump when log contents change so sync can drop a cached history scan.
-- Index rebuilds do not call this. A replaced row and an appended row do.
function LootProfile:_NoteLootLogMutation()
    self._lootLogRevision = (tonumber(self._lootLogRevision) or 0) + 1
    self:_NoteSnapshotMutation()
end

-- @param from number|nil First position that may have moved
function LootProfile:_RefreshLogPositionIndex(from)
    if not from or not self._logPositionIndex then
        from = 1
        self._logPositionIndex = {}
    end
    local logs = self._lootLogs or {}
    for i = from, #logs do
        local log = logs[i]
        local id = log.GetID and log:GetID() or log._id
        if type(id) == "string" and id ~= "" then
            self._logPositionIndex[id] = i
        end
    end
end

function LootProfile:GetLogFingerprintById(logId)
    if type(logId) ~= "string" or logId == "" then return nil end
    self._logFingerprintIndex = self._logFingerprintIndex or {}
    return self._logFingerprintIndex[logId]
end

function LootProfile:GetLogById(logId)
    if type(logId) ~= "string" or logId == "" then return nil end
    self._logById = self._logById or {}
    return self._logById[logId]
end

-- @return string|nil author, number counter, string row
local function WindowRow(log)
    local author = log.GetAuthor and log:GetAuthor() or log._author
    local counter = log.GetCounter and log:GetCounter() or log._counter
    local id = log.GetID and log:GetID() or log._id
    local fingerprint = (log.GetFingerprint and log:GetFingerprint()) or log._fingerprint
    if type(author) == "string"
        and author ~= ""
        and type(counter) == "number"
        and counter >= 1
        and type(id) == "string"
        and id ~= ""
    then
        return author, math.floor(counter), ("%s=%s"):format(id, tostring(fingerprint or 0))
    end
end

local function NewWindow(author, counter, windowSize)
    local fromCounter = math.floor((counter - 1) / windowSize) * windowSize + 1
    return {
        author = author,
        fromCounter = fromCounter,
        toCounter = fromCounter + windowSize - 1,
        count = 0,
        maxCounter = 0,
    }
end

local function CountIntoWindow(window, rows, counter, row)
    window.count = window.count + 1
    if counter > window.maxCounter then
        window.maxCounter = counter
    end
    rows[#rows + 1] = row
end

local function BuildWindowSummary(logs, windowSize)
    local buckets, windowRows = {}, {}
    for i = 1, #logs do
        if lane.running then lane.Step() end
        local author, counter, row = WindowRow(logs[i])
        if author then
            local bucketIndex = math.floor((counter - 1) / windowSize)
            local authorBuckets = buckets[author]
            if not authorBuckets then
                authorBuckets = {}
                buckets[author] = authorBuckets
            end
            local window = authorBuckets[bucketIndex]
            if not window then
                window = NewWindow(author, counter, windowSize)
                authorBuckets[bucketIndex] = window
                windowRows[window] = {}
            end
            CountIntoWindow(window, windowRows[window], counter, row)
        end
    end

    local summary = {}
    for author, authorBuckets in pairs(buckets) do
        local windows = {}
        for _, window in pairs(authorBuckets) do
            if lane.running then lane.Step() end
            window.checksum = SF.LootLog.RowsChecksum(windowRows[window])
            windows[#windows + 1] = window
        end
        table.sort(windows, function(a, b)
            return a.fromCounter < b.fromCounter
        end)
        summary[author] = windows
    end
    return summary, windowRows
end

local function IsSummaryCurrent(profile, windowSize)
    return not profile._authorWindowSummaryDirty
        and profile._authorWindowSummarySize == windowSize
        and type(profile._authorWindowSummary) == "table"
end

-- Per raw `_author` integrity windows. `maxCounter` is the highest counter
-- actually present in the window so protocol-2 peers can compare a partial
-- final window (for example 1 of 1-25) instead of waiting until it is full.
-- SameAuthor aliases stay distinct keys; missing-history repair uses that
-- exact spelling rather than rewriting `_author`.
function LootProfile:ComputeAuthorWindowSummary(windowSize)
    windowSize = tonumber(windowSize) or _GetIntegrityWindowSize()
    windowSize = math.max(1, math.floor(windowSize))

    if IsSummaryCurrent(self, windowSize) then
        return self._authorWindowSummary
    end

    local cache = IntegrityCache(self)
    local logs = self._lootLogs or {}
    local building
    if lane.running then
        -- Rows can land while this pauses: read a copy and add those after.
        local copy = {}
        for i = 1, #logs do
            copy[i] = logs[i]
        end
        logs = copy
        building = { added = {} }
        cache.building = building
    end

    local summary, windowRows = BuildWindowSummary(logs, windowSize)

    if building and (integrityCache[self] ~= cache or cache.building ~= building) then
        -- A row changed underneath this pass, or a newer pass replaced it.
        return nil
    end
    -- A pass that ran to completion also supersedes one still paused.
    cache.building = nil
    self._authorWindowSummary = summary
    self._authorWindowSummaryDirty = false
    self._authorWindowSummarySize = windowSize
    cache.rows = windowRows
    if building then
        self:_AddRowsToWindowSummary(building.added)
    end
    return self._authorWindowSummary
end

-- Recompute only the windows that gained a row.
function LootProfile:_AddRowsToWindowSummary(logs)
    if #logs == 0 then
        return
    end
    local cache = IntegrityCache(self)
    local size = self._authorWindowSummarySize
    if self._authorWindowSummaryDirty or not (cache.rows and size) then
        self._authorWindowSummaryDirty = true
        return
    end
    local touched = {}
    for i = 1, #logs do
        local author, counter, row = WindowRow(logs[i])
        if author then
            local windows = self._authorWindowSummary[author]
            if not windows then
                windows = {}
                self._authorWindowSummary[author] = windows
            end
            local fromCounter = math.floor((counter - 1) / size) * size + 1
            local at = #windows
            while at > 0 and windows[at].fromCounter > fromCounter do
                at = at - 1
            end
            local window = windows[at]
            if not window or window.fromCounter ~= fromCounter then
                window = NewWindow(author, counter, size)
                table.insert(windows, at + 1, window)
                cache.rows[window] = {}
            end
            if not cache.rows[window] then
                self._authorWindowSummaryDirty = true
                return
            end
            CountIntoWindow(window, cache.rows[window], counter, row)
            touched[window] = true
        end
    end
    for window in pairs(touched) do
        window.checksum = SF.LootLog.RowsChecksum(cache.rows[window])
    end
end

-- Keep the sync summaries in step with rows just added to history.
function LootProfile:_NoteRowsForSyncSummaries(logs)
    local cache = integrityCache[self]
    if cache and cache.building then
        local added = cache.building.added
        for i = 1, #logs do
            added[#added + 1] = logs[i]
        end
    else
        self:_AddRowsToWindowSummary(logs)
    end
    if cache and cache.authorMax and cache.maxRevision == (self._lootLogRevision or 0)
        and cache.maxLogs == self._lootLogs
    then
        for i = 1, #logs do
            local log = logs[i]
            local author = log.GetAuthor and log:GetAuthor() or log._author
            local counter = log.GetCounter and log:GetCounter() or log._counter
            if type(author) == "string" and IsSequentialLogCounter(counter)
                and counter > (cache.authorMax[author] or 0)
            then
                cache.authorMax[author] = counter
            end
        end
        -- The caller bumps the revision next.
        cache.maxRevision = (self._lootLogRevision or 0) + 1
        cache.maxCount = cache.maxCount + #logs
    end
end

-- Function Compute a large history's summaries over several frames, so the next
-- sync message finds them ready.
-- @return boolean true when a pass is queued or running
function LootProfile:WarmSyncSummaries()
    local Jobs = SF.LootJobs
    if not (Jobs and Jobs.CanSlice()) or #(self._lootLogs or {}) <= self.SUMMARY_SLICE_ROWS then
        return false
    end
    if IsSummaryCurrent(self, math.max(1, math.floor(_GetIntegrityWindowSize()))) then
        return false
    end
    local key = "summary:" .. tostring(self._profileId)
    if not Jobs.HasJob(key) then
        Jobs.Post(key, function()
            self:ComputeAuthorWindowSummary()
            self:ComputeAuthorMax()
        end, nil, nil, { background = true })
    end
    return true
end

function LootProfile:_ReplaceLogById(logId, replacementLog)
    if type(logId) ~= "string" or logId == "" then return false end
    if getmetatable(replacementLog) ~= SF.LootLog then return false end

    self._logPositionIndex = self._logPositionIndex or {}
    local idx = self._logPositionIndex[logId]

    if type(idx) ~= "number" or idx < 1 or idx > #(self._lootLogs or {}) then
        for i, log in ipairs(self._lootLogs or {}) do
            local existingId = log.GetID and log:GetID() or log._id
            if existingId == logId then
                idx = i
                break
            end
        end
    end

    if type(idx) ~= "number" then
        return false
    end

    local previous = self._lootLogs[idx]
    self._lootLogs[idx] = replacementLog
    self._logIndex = self._logIndex or {}
    self._logById = self._logById or {}
    self._logFingerprintIndex = self._logFingerprintIndex or {}
    self._logIndex[logId] = true
    self._logById[logId] = replacementLog
    self._logFingerprintIndex[logId] = replacementLog:GetFingerprint()
    local Identity = SF.LootHelperIdentity
    if type(self._causalDependents) == "table" and Identity then
        if Identity.ForgetLogCausalDependents then
            Identity.ForgetLogCausalDependents(self, previous)
        end
        if Identity.NoteLogCausalDependents then
            Identity.NoteLogCausalDependents(self, replacementLog)
        end
    end
    self:_MarkIntegritySummaryDirty()
    self:_NoteLootLogMutation()
    self:_InvalidateForReplacedRow(previous, replacementLog)
    return true
end

-- A replaced row makes what was computed from the old one out of date: a running
-- derivation or award scan is discarded and repeated, and a backfill job checks
-- the awards either row names against history again.
function LootProfile:_InvalidateForReplacedRow(previous, replacement)
    local Derivation = SF.LootDerivation
    local Identity = SF.LootHelperIdentity
    local types = SF.LootLogEventTypes or {}
    local job, scan = self._autoBisBackfill, self._autoBisScan
    local rows = { previous, replacement }
    for i = 1, 2 do
        local row = rows[i]
        local eventType = row.GetEventType and row:GetEventType() or row._eventType
        -- Any swapped row can change the causal order.
        if Derivation then
            Derivation.Supersede(self)
        end
        if (job or scan) and (eventType == types.BIS_OUTCOME or eventType == types.RC_LOOT_COUNCIL) then
            if scan then
                scan.superseded = true
            end
            local data = row.GetEventData and row:GetEventData() or row._data
            local awardKey = type(data) == "table" and data.awardKey or nil
            if job and type(awardKey) == "string" then
                job.covered = job.covered or {}
                job.unchecked = job.unchecked or {}
                job.covered[awardKey] = nil
                job.unchecked[awardKey] = true
                job.keys[#job.keys + 1] = awardKey -- it may already have been passed
                job._awardTailDirty = true
            end
        end
    end
end

-- ========================================================================
-- Constructor
-- ========================================================================

-- Constructor for creating a new loot profile
-- @param profileName string Human-readable name for this profile
-- @return LootProfile instance or nil if failed
function LootProfile.new(profileName)
    -- Validate profile Name
    if type(profileName) ~= "string" or profileName == "" then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Invalid profile name provided: %s", tostring(profileName))
        end
        return nil
    end

    local instance = setmetatable({}, LootProfile)

    instance._profileName = profileName
    instance._profileId = GenerateProfileId()
    instance._author = SF:GetPlayerFullIdentifier() -- "Name-Realm" of creator
    instance._owner = instance._author -- Initially owned by creator
    instance._lootLogs = {}
    instance._logIndex = {}
    instance._logById = {}
    instance._logPositionIndex = {}
    instance._logFingerprintIndex = {}
    instance._authorWindowSummary = {}
    instance._authorWindowSummaryDirty = true
    instance._authorWindowSummarySize = nil
    instance._members = {}
    instance._adminUsers = {}
    instance._activeProfile = false
    instance._authorCounters = {}
    instance._pointName = "Points"
    instance._raidWideSafeMode = false
    instance._raidWideSafeModeOnCombat = false
    instance._raidCheckConfig = CopyRaidCheckDefaults()
    instance._raidCheckEquipmentSnapshots = {}
    instance._lootMode = LOOT_MODE_POINT_BASED
    instance._rewardPotStartingCopper = REWARD_POT_DEFAULTS.startingPotCopper
    instance._rewardPotDeductionType = REWARD_POT_DEFAULTS.deductionType
    instance._rewardPotDeductionValue = REWARD_POT_DEFAULTS.deductionValue
    instance._rcLootCouncilIntegration = CopyRCLootCouncilIntegrationDefaults()
    instance._rcAwardIndex = {}
    -- Create member instance for author
    local class = SF:GetPlayerClass()
    local adminRole = (SF.MemberRoles and SF.MemberRoles.ADMIN) or "admin"
    local authorMember = SF.Member.new(instance._author, adminRole, class or "UNKNOWN")
    if not authorMember then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Failed to create member instance for author:", instance._author)
        end
        return nil
    end

    table.insert(instance._members, authorMember)
    table.insert(instance._adminUsers, instance._author)


    -- Create Log Entry for profile creation
    local logEventType = SF.LootLogEventTypes.PROFILE_CREATION
    local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
    if not logEventData then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Failed to get log event data template for profile creation")
        end
        return nil
    end

    -- Put profileId into the creation log so profile identity is log-backed
    logEventData.profileId = instance._profileId

    local creationCounter = instance:AllocateNextCounter(instance._author)
    local logEntry = SF.LootLog.new(logEventType, logEventData, {
        profile = instance,
        author = instance._author,
        counter = creationCounter,
        skipPermission = true, -- creation is special; no session yet
    })

    if not logEntry then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Failed to create log entry for profile creation")
        end
        return nil
    end

    table.insert(instance._lootLogs, logEntry)

    instance:_EnsureOwnerIsAdmin()

    if instance.EnsureConsumables then
        instance:EnsureConsumables()
    end

    return instance
end

-- Function Compute max counter per author found in this profile's logs.
-- This is the sync summary: { [author] = maxCounterSeen }
-- @param none
-- @return table authorMaxCounters
function LootProfile:ComputeAuthorMax()
    local cache = IntegrityCache(self)
    local logs = self._lootLogs or {}
    local revision, count = self._lootLogRevision or 0, #logs
    if cache.authorMax and cache.maxRevision == revision
        and cache.maxLogs == logs and cache.maxCount == count
    then
        local out = {}
        for author, counter in pairs(cache.authorMax) do
            out[author] = counter
        end
        return out
    end

    local authorMax = {}
    for i = 1, count do
        if lane.running then lane.Step() end
        local log = logs[i]
        local author = log.GetAuthor and log:GetAuthor() or log._author
        local counter = log.GetCounter and log:GetCounter() or log._counter

        if type(author) == "string" and IsSequentialLogCounter(counter) then
            local prev = authorMax[author] or 0
            if counter > prev then
                authorMax[author] = counter
            end
        end
    end

    -- Kept only when nothing landed while this paused.
    if (self._lootLogRevision or 0) == revision and #logs == count then
        local kept = {}
        for author, counter in pairs(authorMax) do
            kept[author] = counter
        end
        integrityCache[self] = integrityCache[self] or cache
        integrityCache[self].authorMax = kept
        integrityCache[self].maxRevision = revision
        integrityCache[self].maxLogs = logs
        integrityCache[self].maxCount = count
    end

    return authorMax
end

-- Function Compute number of logs per author (debug only; not used for sync decisions)
-- @param none
-- @return table counts { [author] = numberOfLogs }
function LootProfile:ComputeAuthorCounts()
    local counts = {}

    for _, log in ipairs(self._lootLogs or {}) do
        local author = log.GetAuthor and log:GetAuthor() or log._author

        if type(author) == "string" then
            counts[author] = (counts[author] or 0) + 1
        end
    end

    return counts
end

-- Function Bring stored rows' fingerprints up to date after a main swap or a
-- member rename. Rows the history already agrees with are unchanged.
-- @param opts table|nil { reuseVerifiedFingerprintScan = true } as in RebuildLogIndex
-- @return table rows whose fingerprint changed
function LootProfile:NormalizeStoredFingerprints(opts)
    local changed = {}
    local function normalize(fn, log, arg)
        local before = log._fingerprint
        fn(log, arg)
        if log._fingerprint ~= before then
            changed[#changed + 1] = log
        end
        if lane.running then lane.Step() end
    end

    local lineage = nil
    if SF.LootHelperIdentity and SF.LootHelperIdentity.BuildMainSwapLineage then
        lineage = SF.LootHelperIdentity.BuildMainSwapLineage(self._lootLogs)
    end
    if lineage and #lineage > 0 and SF.LootLog and SF.LootLog.TryNormalizeMainSwapStaleFingerprint then
        for _, log in ipairs(self._lootLogs or {}) do
            normalize(SF.LootLog.TryNormalizeMainSwapStaleFingerprint, log, lineage)
        end
    end
    if SF.LootLog and SF.LootLog.TryNormalizeOrphanRewriteStaleFingerprint
        and SF.LootHelperIdentity and SF.LootHelperIdentity.AttributedMemberIds
    then
        local candidates = SF.LootHelperIdentity.AttributedMemberIds(self._lootLogs)
        if #candidates > 0 then
            -- The scan recomputes every log's fingerprint, which dominated startup.
            -- Its outcome depends only on the stored logs and this candidate set, so a
            -- persisted signature of the set it last completed with lets reload skip it.
            -- Logs added later are created or import-validated with correct fingerprints.
            local signature = table.concat(candidates, "\n")
            local skip = opts and opts.reuseVerifiedFingerprintScan
                and self._orphanFingerprintScanSignature == signature
            if not skip then
                for _, log in ipairs(self._lootLogs or {}) do
                    normalize(SF.LootLog.TryNormalizeOrphanRewriteStaleFingerprint, log, candidates)
                end
                self._orphanFingerprintScanSignature = signature
            end
        else
            self._orphanFingerprintScanSignature = nil
        end
    end
    return changed
end

-- Function Rebuild log index and refresh max counters from the current log list
-- @param opts table|nil { reuseVerifiedFingerprintScan = true } lets login/reload skip the
--   per-log orphan-rewrite fingerprint recheck when this profile already completed it for
--   the identical attributed-member candidate set. Every other caller rescans.
-- @return nil
function LootProfile:RebuildLogIndex(opts)
    self._logIndex = {}
    self._logById = {}
    self._logPositionIndex = {}
    self._logFingerprintIndex = {}
    self._authorCounters = {}
    self._rcAwardIndex = {}
    self._causalDependents = nil

    self:NormalizeStoredFingerprints(opts)

    for i, log in ipairs(self._lootLogs or {}) do
        if lane.running then lane.Step() end
        local id = log.GetID and log:GetID() or log._id
        if type(id) == "string" and id ~= "" then
            self._logIndex[id] = true
            self._logById[id] = log
            self._logPositionIndex[id] = i
            self._logFingerprintIndex[id] = (log.GetFingerprint and log:GetFingerprint()) or log._fingerprint
        end

        local author = log.GetAuthor and log:GetAuthor() or log._author
        local counter = log.GetCounter and log:GetCounter() or log._counter
        if type(author) == "string" and IsSequentialLogCounter(counter) then
            local prev = self._authorCounters[author] or 0
            if counter > prev then
                self._authorCounters[author] = counter
            end
        end

        local eventType = log.GetEventType and log:GetEventType() or log._eventType
        local data = log.GetEventData and log:GetEventData() or log._data
        if eventType == (SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL)
            and type(data) == "table"
            and type(data.awardKey) == "string"
            and data.awardKey ~= ""
            and type(id) == "string"
        then
            self._rcAwardIndex[data.awardKey] = id
        end
    end

    self:_MarkIntegritySummaryDirty()
end

-- Function Compare two logs for stable deterministic ordering
-- Primary key: timestamp
-- Tie-breaks: author, counter, id
-- @param a LootLog instance A
-- @param b LootLog instance B
-- @return boolean true if a < b
function LootProfile:_CompareLogs(a, b)
    local aTime = a.GetTimestamp and a:GetTimestamp() or a._timestamp
    local bTime = b.GetTimestamp and b:GetTimestamp() or b._timestamp
    if aTime ~= bTime then
        return aTime < bTime
    end

    local aAuthor = a.GetAuthor and a:GetAuthor() or a._author
    local bAuthor = b.GetAuthor and b:GetAuthor() or b._author
    if aAuthor ~= bAuthor then
        return aAuthor < bAuthor
    end

    local aCounter = a.GetCounter and a:GetCounter() or a._counter
    local bCounter = b.GetCounter and b:GetCounter() or b._counter
    if aCounter ~= bCounter then
        return aCounter < bCounter
    end

    local aId = a.GetID and a:GetID() or a._id
    local bId = b.GetID and b:GetID() or b._id
    return aId < bId
end

-- ========================================================================
-- Getter Methods
-- ========================================================================

-- Function to get creation time by finding the PROFILE_CREATION log
-- @return number Creation timestamp or nil if not found
function LootProfile:GetCreationTime()
    for _, logEntry in ipairs(self._lootLogs or {}) do
        if logEntry:GetEventType() == SF.LootLogEventTypes.PROFILE_CREATION then
            return logEntry:GetTimestamp()
        end
    end
    return nil
end

-- Function to get the profile's human-readable name
-- @return string profileName
function LootProfile:GetProfileName()
    return self._profileName
end

-- Function to check if this profile is the active profile
-- @return boolean isActive
function LootProfile:IsActive()
    return self._activeProfile
end

-- Function to get the profile's author ("Name-Realm")
-- @return string author
function LootProfile:GetAuthor()
    return self._author
end

-- Function to get the profile's owner ("Name-Realm")
-- @return string owner
function LootProfile:GetOwnerId()
    return self._owner
end

-- Function to check if a given memberId is the owner of this profile
-- @param memberId (string) - Member full identifier "Name-Realm"
-- @return (boolean) - True if memberId is the owner, false otherwise
function LootProfile:IsOwner(memberId)
    if type(memberId) ~= "string" or memberId == "" then return false end
    return SameMember(NormalizeMemberId(memberId), self._owner)
end

function LootProfile:IsEffectiveOwner(memberId)
    if self:IsOwner(memberId) then
        return true
    end
    return self:AreSameIdentity(self._owner, memberId)
end

function LootProfile:IsCurrentUserEffectiveOwner()
    local currentUser = SF:GetPlayerFullIdentifier()
    if not currentUser then
        return false
    end
    return self:IsEffectiveOwner(currentUser)
end

local function ProjectionId(profile, memberId)
    local Identity = SF.LootHelperIdentity
    if Identity and Identity.RosterId then
        return Identity.RosterId(profile, memberId)
    end
    return NormalizeMemberId(memberId)
end

function LootProfile:GetIdentityProjection()
    if self._identityProjection then
        return self._identityProjection
    end
    local Derivation = SF.LootDerivation
    if not Derivation.IsBusy(self) then
        Derivation.MarkStale(self)
    end
    -- Until the first replay finishes, only relationships are known.
    return self._identityProjection or Derivation.Authority(self)
end

function LootProfile:GetIdentityMembers(memberId)
    local Identity = SF.LootHelperIdentity
    memberId = ProjectionId(self, memberId)
    if not memberId then
        return {}
    end
    local result = self:_IdentityView() or self:GetIdentityProjection()
    if Identity and Identity.ComponentMembers then
        return Identity.ComponentMembers(self._lootLogs, memberId, result)
    end
    return { memberId }
end

function LootProfile:AreSameIdentity(memberA, memberB)
    local Identity = SF.LootHelperIdentity
    if not Identity or not Identity.SameIdentity then
        return SameMember(NormalizeMemberId(memberA), NormalizeMemberId(memberB))
    end
    return Identity.SameIdentity(self._lootLogs, ProjectionId(self, memberA), ProjectionId(self, memberB),
        self:_IdentityView() or self:GetIdentityProjection())
end

function LootProfile:GetIdentityPoints(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.points then
        return result.points[memberId] or 0
    end
    return 0
end

function LootProfile:GetIdentityAttendance(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.attendance then
        local total = result.attendance[memberId] or 0
        if total < 0 then
            return 0
        end
        return total
    end
    return 0
end

function LootProfile:GetRaidCheckAttendanceDisplay(memberId)
    local Identity = SF.LootHelperIdentity
    if not (Identity and Identity.FormatRaidCheckAttendance) then
        return "—"
    end
    return Identity.FormatRaidCheckAttendance(self:GetIdentityProjection(), memberId)
end

function LootProfile:GetRaidCheckPreparednessDisplay(memberId)
    local Identity = SF.LootHelperIdentity
    if not (Identity and Identity.FormatRaidCheckPreparedness) then
        return "—"
    end
    return Identity.FormatRaidCheckPreparedness(self:GetIdentityProjection(), memberId)
end

function LootProfile:HasRaidCheckPresenceOpportunity(opportunityId)
    local Identity = SF.LootHelperIdentity
    if not (Identity and Identity.HasRaidCheckPresenceOpportunity) then
        return false
    end
    if SF.LootDerivation.IsStale(self) then
        -- The view may not include a recorded check yet, so read the rows.
        local presence = SF.LootLogEventTypes and SF.LootLogEventTypes.RAID_CHECK_PRESENCE
        for _, log in ipairs(self._lootLogs or {}) do
            local eventType = log.GetEventType and log:GetEventType() or log._eventType
            if eventType == presence then
                local data = log.GetEventData and log:GetEventData() or log._data
                if type(data) == "table" and data.opportunityId == opportunityId then
                    return true
                end
            end
        end
        return false
    end
    return Identity.HasRaidCheckPresenceOpportunity(self:GetIdentityProjection(), opportunityId)
end

local function CopySortedUniqueIds(ids)
    local out = {}
    local seen = {}
    if type(ids) ~= "table" then
        return out
    end
    for i = 1, #ids do
        local id = NormalizeMemberId(ids[i])
        if id and not seen[id] then
            seen[id] = true
            out[#out + 1] = id
        end
    end
    table.sort(out)
    return out
end

function LootProfile:RecordRaidCheckPresence(opts)
    opts = opts or {}
    local opportunityId = opts.opportunityId
    if type(opportunityId) ~= "string" or opportunityId == "" then
        return false
    end
    if self:HasRaidCheckPresenceOpportunity(opportunityId) then
        return false
    end
    local types = SF.LootLogEventTypes
    if not (types and types.RAID_CHECK_PRESENCE and SF.LootLog and SF.LootLog.new) then
        return false
    end
    local eventData = SF.LootLog.GetEventDataTemplate(types.RAID_CHECK_PRESENCE)
    if type(eventData) ~= "table" then
        return false
    end
    eventData.opportunityId = opportunityId
    eventData.presentMembers = CopySortedUniqueIds(opts.presentMembers)
    eventData.eligibleMembers = CopySortedUniqueIds(opts.eligibleMembers)
    eventData.preparedMembers = CopySortedUniqueIds(opts.preparedMembers)
    local logOpts = {
        profile = self,
        skipPermission = opts.skipPermission,
    }
    if type(opts.logAuthor) == "string" and opts.logAuthor ~= "" then
        logOpts.author = opts.logAuthor
    end
    local logEntry = SF.LootLog.new(types.RAID_CHECK_PRESENCE, eventData, logOpts)
    if not logEntry then
        return false
    end
    local ok, err = self:AddLootLog(logEntry, {
        skipBroadcast = opts.skipBroadcast,
        skipPermission = opts.skipPermission,
    })
    if ok and SF.Debug then
        SF.Debug:Info(
            "LootProfile",
            "Recorded RAID_CHECK_PRESENCE %s (present=%d eligible=%d prepared=%d)",
            tostring(opportunityId),
            #eventData.presentMembers,
            #eventData.eligibleMembers,
            #eventData.preparedMembers
        )
    elseif not ok and SF.Debug then
        SF.Debug:Warn("LootProfile", "Failed to record RAID_CHECK_PRESENCE %s: %s", tostring(opportunityId), tostring(err))
    end
    return ok, err
end

function LootProfile:GetIdentityArmor(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.armor then
        return result.armor[memberId] or {}
    end
    return {}
end

function LootProfile:GetIdentityBisSlots(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.bis and result.bis.slotsByMember then
        return result.bis.slotsByMember[memberId]
    end
    return nil
end

function LootProfile:GetIdentityAwardPool(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.bis and result.bis.poolByMember then
        return result.bis.poolByMember[memberId] or {}
    end
    return {}
end

function LootProfile:GetIdentityLegacyOrigins(memberId)
    memberId = ProjectionId(self, memberId)
    local result = self:GetIdentityProjection()
    if memberId and result and result.bis and result.bis.legacyOriginsByMember then
        return result.bis.legacyOriginsByMember[memberId] or {}
    end
    return {}
end

function LootProfile:IsLiveBisAutomationActive()
    local cfg = self:GetRCLootCouncilIntegrationConfig()
    return cfg.recordAwards == true and type(cfg.bisResponses) == "table" and #cfg.bisResponses > 0
end

function LootProfile:IsItemAwareEquipmentPopup()
    local bisConfigured = self:IsLiveBisAutomationActive()
    local result = self._identityProjection
    local Bis = SF.LootHelperBis
    if Bis and Bis.IsItemAwarePopup then
        return Bis.IsItemAwarePopup(result and result.bis and result.bis.state, bisConfigured)
    end
    return bisConfigured
end

function LootProfile:GetGearOverrideCompatibleAwards(memberId, slot)
    memberId = ProjectionId(self, memberId)
    local options = {}
    if type(slot) ~= "string" or not memberId then
        return options
    end
    local Bis = SF.LootHelperBis
    if not (Bis and Bis.ClassifyItem and Bis.ItemFitsSlot) then
        return options
    end
    local result = self:GetIdentityProjection()
    local state = result and result.bis and result.bis.state
    local board = result and result.bis and result.bis.slotsByMember and result.bis.slotsByMember[memberId]
    local cell = board and board[slot]
    local pool = self:GetIdentityAwardPool(memberId) or {}
    for i = 1, #pool do
        local award = pool[i]
        if type(award) == "table" and award.kind and award.id then
            local classif = Bis.ClassifyItem(award.itemLink or award.itemString)
            local owner = award.member and self:getMemberByID(award.member)
            local specId = owner and owner.GetSpecId and owner:GetSpecId() or nil
            local fits = classif and Bis.ItemFitsSlot(classif, slot, specId)
            local forceAssignment = not classif
            if fits or forceAssignment then
                local key = Bis.AwardRefKey(award.kind, award.id)
                local activeId = state and state.activeByAward and key and state.activeByAward[key]
                local occupyingClicked = activeId and cell and cell.assignmentId == activeId
                local destEmpty = not (cell and cell.state and cell.state ~= "AVAILABLE")
                if not activeId or occupyingClicked or destEmpty then
                    local display = tostring(award.itemLink or award.itemString or "[item]")
                    local label
                    if forceAssignment then
                        label = string.format("%s — Unresolved / Force Assignment", display)
                    else
                        label = string.format("%s %s (%s)", display, award.kind, award.member or "")
                    end
                    options[#options + 1] = {
                        value = award.kind .. ":" .. award.id,
                        label = label,
                        awardRef = { kind = award.kind, id = award.id },
                        forceAssignment = forceAssignment or nil,
                    }
                end
            end
        end
    end
    return options
end

function LootProfile:PlaceGearOverrideAward(memberId, slot, awardRef)
    memberId = NormalizeMemberId(memberId)
    if type(slot) ~= "string" or type(awardRef) ~= "table" then
        return false, "Select loot for an equipment slot."
    end
    if SF.LootDerivation.IsUpdating(self) then
        return false, GearUpdatingText()
    end
    local result = self:GetIdentityProjection()
    local state = result and result.bis and result.bis.state
    local board = self:GetIdentityBisSlots(memberId)
    local cell = board and board[slot]
    local key = SF.LootHelperBis and SF.LootHelperBis.AwardRefKey and SF.LootHelperBis.AwardRefKey(awardRef.kind, awardRef.id)
    local activeId = state and state.activeByAward and key and state.activeByAward[key]
    if cell and cell.state == "LEGACY_UNKNOWN" then
        local origins = self:GetIdentityLegacyOrigins(memberId) or {}
        local rec = SF.LootHelperBis and SF.LootHelperBis.LegacyOriginForDisplayedSlot
            and SF.LootHelperBis.LegacyOriginForDisplayedSlot(origins, slot)
        local originId = rec and rec.originLogId
        if not originId then
            return false, "No active legacy origin for that slot."
        end
        return self:ApplyBisOverride("ASSOCIATE_LEGACY", {
            viewMember = memberId,
            awardRef = awardRef,
            legacyOriginLogId = originId,
            assignedSlots = { slot },
        })
    end
    if activeId and (not cell or not cell.assignmentId or cell.assignmentId == activeId or cell.state == "AVAILABLE") then
        return self:ApplyBisOverride("REPLACE", {
            viewMember = memberId,
            targetAssignmentId = activeId,
            awardRef = awardRef,
            assignedSlots = { slot },
            slotBinding = "BOUND",
        })
    end
    if cell and cell.assignmentId then
        return self:ApplyBisOverride("REPLACE", {
            viewMember = memberId,
            targetAssignmentId = cell.assignmentId,
            awardRef = awardRef,
            assignedSlots = { slot },
            slotBinding = "BOUND",
        })
    end
    return self:ApplyBisOverride("ASSIGN", {
        viewMember = memberId,
        awardRef = awardRef,
        assignedSlots = { slot },
        slotBinding = "BOUND",
    })
end

-- Consume or restore an opportunity when the awarded item is unknown.
-- This writes ARMOR_CHANGE only. It does not invent a loot award.
function LootProfile:SetOpportunityConsumedUnknown(memberId, slot, consumed)
    memberId = NormalizeMemberId(memberId)
    if type(memberId) ~= "string" or memberId == "" or type(slot) ~= "string" or slot == "" then
        return false, "Select an equipment slot."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change Gear Override."
    end
    if SF.LootDerivation.IsUpdating(self) then
        return false, GearUpdatingText()
    end
    local member = self:getMemberByID(memberId)
    if not member or not member.ToggleEquipment or not member.armor or member.armor[slot] == nil then
        return false, "Select a character."
    end
    local board = self:GetIdentityBisSlots(memberId)
    local cell = board and board[slot]
    local state = cell and cell.state or "AVAILABLE"
    if consumed then
        if state ~= "AVAILABLE" or member.armor[slot] == true then
            return false, "That equipment slot is already occupied."
        end
    else
        if state ~= "LEGACY_UNKNOWN" or member.armor[slot] ~= true then
            return false, "That slot is not an unknown consumed opportunity."
        end
    end
    local ok = member:ToggleEquipment(slot, { profile = self })
    if not ok then
        return false, "Could not update equipment history."
    end
    if SF.Debug then
        SF.Debug:Info(
            "LootProfile",
            "Unknown consumption %s for %s %s",
            consumed and "USED" or "AVAILABLE",
            tostring(memberId),
            tostring(slot)
        )
    end
    return true, nil
end

-- Function to get the list of members in this profile
-- @return table members List of LootProfileMember instances
function LootProfile:GetMemberList()
    return self._members
end

-- Function to get the list of loot logs in this profile
-- @return table lootLogs List of LootLog instances
function LootProfile:GetLootLogs()
    return self._lootLogs
end

-- Function to get the list of admin users in this profile
-- @return table adminUsers List of "Name-Realm" strings
function LootProfile:GetAdminUsers()
    return self._adminUsers
end

-- Function to get the last modified time of the profile by checking all log entries
-- @return number latest timestamp or nil if no logs
function LootProfile:GetLastModifiedTime()
    local latestTime = nil
    for _, logEntry in ipairs(self._lootLogs or {}) do
        local ts = logEntry:GetTimestamp()
        if not latestTime or ts > latestTime then
            latestTime = ts
        end
    end
    return latestTime
end

-- Function to check if the current user is an admin of this profile
-- @return boolean isAdmin
function LootProfile:IsCurrentUserAdmin()
    local currentUser = SF:GetPlayerFullIdentifier()
    if not currentUser then return false end
    
    for _, admin in ipairs(self._adminUsers) do
        -- Use NameUtil for case-insensitive comparison if available
        if SF.NameUtil and SF.NameUtil.SamePlayer then
            if SF.NameUtil.SamePlayer(admin, currentUser) then
                return true
            end
        elseif admin == currentUser then
            return true
        end
    end
    return false
end

-- Function to check if the current user is the owner of this profile
-- @return boolean isOwner
function LootProfile:IsCurrentUserOwner()
    local currentUser = SF:GetPlayerFullIdentifier()
    if not currentUser then return false end
    return self:IsOwner(currentUser)
end

-- Function to get the loot mode for this profile
-- @return string lootMode
function LootProfile:GetLootMode()
    self:_EnsureRewardPotConfig()
    return self._lootMode
end

-- Function to check whether Reward Pot mode is active
-- @return boolean
function LootProfile:IsRewardPotMode()
    return self:GetLootMode() == LOOT_MODE_REWARD_POT
end

-- Function to check whether Point Based mode is active
-- @return boolean
function LootProfile:IsPointBasedMode()
    return self:GetLootMode() == LOOT_MODE_POINT_BASED
end

-- Function to get Reward Pot configuration
-- @return table
function LootProfile:GetRewardPotConfig()
    self:_EnsureRewardPotConfig()
    return {
        startingPotCopper = self._rewardPotStartingCopper,
        deductionType = self._rewardPotDeductionType,
        deductionValue = self._rewardPotDeductionValue,
    }
end

-- Function to compute the current Reward Pot from starting amount plus logged deltas
-- @return number copper
function LootProfile:GetCurrentRewardPotCopper()
    self:_EnsureRewardPotConfig()
    local copper = self._rewardPotStartingCopper
    local logs = self._lootLogs or {}
    for i = 1, #logs do
        local log = logs[i]
        local eventType = (log.GetEventType and log:GetEventType()) or log._eventType
        if eventType == (SF.LootLogEventTypes and SF.LootLogEventTypes.REWARD_POT_CHANGE) then
            local data = (log.GetEventData and log:GetEventData()) or log._data or {}
            local amount = (SF.LootLog and SF.LootLog.GetRewardPotChangeAmount and SF.LootLog.GetRewardPotChangeAmount(data)) or 0
            if data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
                copper = copper + amount
            elseif data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.DECREMENT) then
                copper = copper - amount
            end
        end
    end
    if copper < 0 then
        copper = 0
    end
    return copper
end

-- Function to compute a Raid Check pot deduction from the current pot
-- @return number copper
-- @return string|nil deductionType
-- @return number|nil percent
function LootProfile:ComputeRewardPotDeductionCopper()
    self:_EnsureRewardPotConfig()
    local current = self:GetCurrentRewardPotCopper()
    if self._rewardPotDeductionType == DEDUCTION_TYPE_PERCENT then
        local percent = tonumber(self._rewardPotDeductionValue) or 0
        if percent <= 0 or current <= 0 then
            return 0, DEDUCTION_TYPE_PERCENT, percent
        end
        local deducted = math.floor(current * percent / 100)
        if deducted > current then
            deducted = current
        end
        return deducted, DEDUCTION_TYPE_PERCENT, percent
    end

    local amount = math.floor(tonumber(self._rewardPotDeductionValue) or 0)
    if amount > current then
        amount = current
    end
    return amount, DEDUCTION_TYPE_FLAT, nil
end

local function AppendProfileLog(self, eventType, eventData, opts)
    if not SF.LootLog then
        return false, "Loot logs are unavailable."
    end
    opts = opts or {}
    if opts.profile == nil then
        opts.profile = self
    end
    local logEntry = SF.LootLog.new(eventType, eventData, opts)
    if not logEntry then
        return false, "Failed to create loot log entry."
    end
    if self.AddLootLog then
        local addOpts = nil
        if opts.skipBroadcast then
            addOpts = { skipBroadcast = true }
        end
        self:AddLootLog(logEntry, addOpts)
    end
    return true, nil
end

-- Function to set loot mode. Owner only.
-- @param string mode
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetLootMode(mode)
    self:_EnsureRewardPotConfig()
    if not CurrentUserHasEffectiveLocalOwner(self) then
        return false, "Only the profile owner can change loot mode."
    end

    mode = NormalizeLootMode(mode)
    local oldMode = self._lootMode
    if oldMode == mode then
        return true, nil
    end

    local eventType = SF.LootLogEventTypes.LOOT_MODE_CHANGE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.oldMode = oldMode
    eventData.newMode = mode
    local ok, err = AppendProfileLog(self, eventType, eventData)
    if not ok then
        return false, err
    end

    self._lootMode = mode
    if SF.Debug then
        SF.Debug:Info("LootProfile", "Loot mode changed: %s -> %s", tostring(oldMode), tostring(mode))
    end
    return true, nil
end

-- Function to set Reward Pot configuration. Admin or owner.
-- @param table cfg
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRewardPotConfig(cfg)
    self:_EnsureRewardPotConfig()
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change Reward Pot settings."
    end

    cfg = type(cfg) == "table" and cfg or {}
    local startingPotCopper = cfg.startingPotCopper
    if startingPotCopper == nil then
        startingPotCopper = self._rewardPotStartingCopper
    end
    local deductionType = cfg.deductionType
    if deductionType == nil then
        deductionType = self._rewardPotDeductionType
    end
    local deductionValue = cfg.deductionValue
    if deductionValue == nil then
        deductionValue = self._rewardPotDeductionValue
    end

    startingPotCopper = NormalizeCopper(startingPotCopper)
    deductionType = NormalizeDeductionType(deductionType)
    deductionValue = NormalizeNonNegativeNumber(deductionValue, 0)
    if deductionType == DEDUCTION_TYPE_FLAT then
        deductionValue = math.floor(deductionValue)
    end

    if startingPotCopper == self._rewardPotStartingCopper
        and deductionType == self._rewardPotDeductionType
        and deductionValue == self._rewardPotDeductionValue then
        return true, nil
    end

    local eventType = SF.LootLogEventTypes.REWARD_POT_CONFIG_CHANGE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.startingPotCopper = startingPotCopper
    eventData.deductionType = deductionType
    eventData.deductionValue = deductionValue
    local ok, err = AppendProfileLog(self, eventType, eventData)
    if not ok then
        return false, err
    end

    self._rewardPotStartingCopper = startingPotCopper
    self._rewardPotDeductionType = deductionType
    self._rewardPotDeductionValue = deductionValue
    return true, nil
end

-- Function to add or subtract gold from the Reward Pot. Admin or owner.
-- Amount is clamped so the pot never goes below zero; the log stores the applied copper.
-- @param string change INCREMENT or DECREMENT
-- @param number amountCopper
-- @param string|nil reason
-- @param table|nil extra
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:AdjustRewardPot(change, amountCopper, reason, extra)
    self:_EnsureRewardPotConfig()
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to adjust the Reward Pot."
    end

    amountCopper = NormalizeCopper(amountCopper)
    if amountCopper <= 0 then
        return false, "Enter an amount greater than zero."
    end

    local increment = SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT or "INCREMENT"
    local decrement = SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.DECREMENT or "DECREMENT"
    if change ~= increment and change ~= decrement then
        return false, "Invalid Reward Pot adjustment."
    end

    if change == decrement then
        local current = self:GetCurrentRewardPotCopper()
        if current <= 0 then
            return false, "The Reward Pot is already empty."
        end
        if amountCopper > current then
            amountCopper = current
        end
    end

    local eventType = SF.LootLogEventTypes.REWARD_POT_CHANGE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.change = change
    eventData.amount = amountCopper
    eventData.reason = reason or "MANUAL"
    extra = type(extra) == "table" and extra or nil
    if extra and extra.deductionType then
        eventData.deductionType = extra.deductionType
    end
    if extra and extra.percent ~= nil then
        eventData.percent = extra.percent
    end

    local logOpts = {}
    if extra and extra.logAuthor then
        logOpts.author = extra.logAuthor
    end
    if extra and extra.skipBroadcast then
        logOpts.skipBroadcast = true
    end
    local ok, err = AppendProfileLog(self, eventType, eventData, logOpts)
    if not ok then
        return false, err
    end
    return true, nil
end

-- Function to get the point name for this profile
-- @return string pointName
function LootProfile:GetPointName()
    local name = self._pointName
    if name == nil or name == "" then
        return "Points"
    end
    return name
end

-- Function to get the raid-wide safe mode setting
-- @return boolean raidWideSafeMode
function LootProfile:GetRaidWideSafeMode()
	return self._raidWideSafeMode and true or false
end

-- Function to get the raid-wide safe mode on combat setting
-- @return boolean raidWideSafeModeOnCombat
function LootProfile:GetRaidWideSafeModeOnCombat()
	return self._raidWideSafeModeOnCombat and true or false
end

-- Function get Raid Check configuration (copy)
-- @return table raidCheckConfig
function LootProfile:GetRaidCheckConfig()
	self:_EnsureRaidCheckConfig()

	return {
		enableWhispersPreRaid = self._raidCheckConfig.enableWhispersPreRaid and true or false,
		enableWhispersRaid = self._raidCheckConfig.enableWhispersRaid and true or false,
		enableWhispersRaidPrepared = self._raidCheckConfig.enableWhispersRaidPrepared ~= false,
		whisperTemplatePreRaidMissing = type(self._raidCheckConfig.whisperTemplatePreRaidMissing) == "string" and self._raidCheckConfig.whisperTemplatePreRaidMissing or RAID_CHECK_DEFAULTS.whisperTemplatePreRaidMissing,
		whisperTemplateRaidMissing = type(self._raidCheckConfig.whisperTemplateRaidMissing) == "string" and self._raidCheckConfig.whisperTemplateRaidMissing or RAID_CHECK_DEFAULTS.whisperTemplateRaidMissing,
		whisperTemplateRaidPrepared = type(self._raidCheckConfig.whisperTemplateRaidPrepared) == "string" and self._raidCheckConfig.whisperTemplateRaidPrepared or RAID_CHECK_DEFAULTS.whisperTemplateRaidPrepared,
		pointsAwardPerRaidCheck = NormalizeRaidCheckPointsAward(self._raidCheckConfig.pointsAwardPerRaidCheck),
		checkGemsInSockets = self._raidCheckConfig.checkGemsInSockets ~= false,
		requireMetaGem = self._raidCheckConfig.requireMetaGem and true or false,
		requireMinimumItemLevel = self._raidCheckConfig.requireMinimumItemLevel and true or false,
		minimumItemLevel = NormalizeMinimumItemLevel(self._raidCheckConfig.minimumItemLevel),
		itemLevelWhisperDefaultsApplied = self._raidCheckConfig.itemLevelWhisperDefaultsApplied and true or false,
		slots = CopyTableShallow(self._raidCheckConfig.slots),
	}
end

function LootProfile:GetRaidCheckEquipmentSnapshot(memberId)
	self:_EnsureRaidCheckEquipmentSnapshots()
	if type(memberId) ~= "string" or memberId == "" then
		return nil
	end

	memberId = NormalizeMemberId(memberId)
	if not self:GetMemberByID(memberId) then
		return nil
	end
	local snapshot = self._raidCheckEquipmentSnapshots[memberId]
	if type(snapshot) ~= "table" then
		return nil
	end

	snapshot.preparedSlotsByConfig = snapshot.preparedSlotsByConfig or {}
	return snapshot
end

function LootProfile:GetRaidCheckEquipmentSnapshotIds()
	self:_EnsureRaidCheckEquipmentSnapshots()
	local ids = {}
	for memberId, snapshot in pairs(self._raidCheckEquipmentSnapshots) do
		if type(memberId) == "string" and memberId ~= "" and type(snapshot) == "table" and self:GetMemberByID(memberId) then
			table.insert(ids, memberId)
		end
	end
	table.sort(ids)
	return ids
end

function LootProfile:SetRaidCheckEquipmentSnapshot(memberId, snapshot)
	self:_EnsureRaidCheckEquipmentSnapshots()
	if type(memberId) ~= "string" or memberId == "" or type(snapshot) ~= "table" then
		return false
	end

	memberId = NormalizeMemberId(memberId)
	if not self:GetMemberByID(memberId) then
		return false
	end

	local snapshotCopy = CopyRaidCheckEquipmentSnapshot(snapshot)
	if not snapshotCopy then
		return false
	end

	snapshotCopy.preparedSlotsByConfig = {}
	self._raidCheckEquipmentSnapshots[memberId] = snapshotCopy
	self:_NoteSnapshotMutation()
	return true
end

-- Function check if a Raid Check slot is enabled
-- @param string slotKey
-- @return boolean enabled
function LootProfile:IsRaidCheckSlotEnabled(slotKey)
	self:_EnsureRaidCheckConfig()
	slotKey = NormalizeSlotKey(slotKey)
	if not slotKey then return false end
	return self._raidCheckConfig.slots[slotKey] and true or false
end

-- Function toggle Raid Check slot expectation
-- @param string slotKey
-- @param boolean enabled
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckSlotEnabled(slotKey, enabled)
	self:_EnsureRaidCheckConfig()
	slotKey = NormalizeSlotKey(slotKey)
	if not slotKey then
		return false, "Invalid slot key."
	end

	if self._raidCheckConfig.slots[slotKey] == nil then
		return false, "Unknown slot key."
	end

	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	self._raidCheckConfig.slots[slotKey] = enabled and true or false
	self:_NoteSnapshotMutation()
	return true, nil
end

-- Function toggle Raid Check whisper settings
-- @param string mode "pre" or "raid"
-- @param boolean enabled
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckWhispers(mode, enabled)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	if mode == "pre" then
		self._raidCheckConfig.enableWhispersPreRaid = enabled and true or false
	elseif mode == "raid" then
		self._raidCheckConfig.enableWhispersRaid = enabled and true or false
	else
		return false, "Invalid whisper mode."
	end

	self:_NoteSnapshotMutation()
	return true, nil
end

-- Function toggle whether prepared players are whispered during Raid Check
-- @param boolean enabled
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckWhisperPrepared(enabled)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	self._raidCheckConfig.enableWhispersRaidPrepared = enabled and true or false
	self:_NoteSnapshotMutation()
	return true, nil
end

local RAID_CHECK_WHISPER_TEMPLATE_KEYS = {
	pre_raid_missing = "whisperTemplatePreRaidMissing",
	raid_missing = "whisperTemplateRaidMissing",
	raid_prepared = "whisperTemplateRaidPrepared",
}

function LootProfile:SetRaidCheckWhisperTemplate(key, template)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	local field = RAID_CHECK_WHISPER_TEMPLATE_KEYS[key]
	if not field then
		return false, "Invalid whisper template key."
	end

	if type(template) ~= "string" or template == "" then
		self._raidCheckConfig[field] = RAID_CHECK_DEFAULTS[field]
	else
		self._raidCheckConfig[field] = template
	end

	self:_NoteSnapshotMutation()
	return true, nil
end

function LootProfile:ResetRaidCheckWhisperTemplate(key)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	local field = RAID_CHECK_WHISPER_TEMPLATE_KEYS[key]
	if not field then
		return false, "Invalid whisper template key."
	end

	self._raidCheckConfig[field] = RAID_CHECK_DEFAULTS[field]
	self:_NoteSnapshotMutation()
	return true, nil
end

-- Function set points awarded for prepared players during Raid Check
-- @param number amount
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckPointsAwardPerCheck(amount)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	self._raidCheckConfig.pointsAwardPerRaidCheck = NormalizeRaidCheckPointsAward(amount)
	self:_NoteSnapshotMutation()
	return true, nil
end

-- Function toggle gem socket validation during Raid Check
-- @param boolean enabled
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckGemSocketsEnabled(enabled)
    self:_EnsureRaidCheckConfig()
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change Raid Check settings."
    end

    self._raidCheckConfig.checkGemsInSockets = enabled and true or false
    self:_NoteSnapshotMutation()
    return true, nil
end

-- Function toggle meta gem requirement during Raid Check
-- @param boolean enabled
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidCheckMetaGemRequired(enabled)
    self:_EnsureRaidCheckConfig()
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change Raid Check settings."
    end

    self._raidCheckConfig.requireMetaGem = enabled and true or false
    self:_NoteSnapshotMutation()
    return true, nil
end

function LootProfile:SetRaidCheckMinimumItemLevelRequired(enabled)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	local nextValue = enabled and true or false
	if self._raidCheckConfig.requireMinimumItemLevel == nextValue then
		return true, nil
	end

	self._raidCheckConfig.requireMinimumItemLevel = nextValue
	if SF.Debug then
		SF.Debug:Info("LootProfile", "Minimum item level requirement %s", nextValue and "enabled" or "disabled")
	end
	NoteItemLevelPolicyChanged()
	PublishRaidCheckItemLevelPolicy(self)
	self:_NoteSnapshotMutation()
	return true, nil
end

function LootProfile:SetRaidCheckMinimumItemLevel(amount)
	self:_EnsureRaidCheckConfig()
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	local nextValue = NormalizeMinimumItemLevel(amount)
	if self._raidCheckConfig.minimumItemLevel == nextValue then
		return true, nil
	end

	self._raidCheckConfig.minimumItemLevel = nextValue
	if SF.Debug then
		SF.Debug:Info("LootProfile", "Minimum item level set to %s", tostring(nextValue))
	end
	NoteItemLevelPolicyChanged()
	PublishRaidCheckItemLevelPolicy(self)
	self:_NoteSnapshotMutation()
	return true, nil
end

-- Inbound session apply. Does not publish, so a SET cannot echo another SET.
function LootProfile:ApplyRaidCheckItemLevelPolicy(enabled, minimum, options)
	options = options or {}
	self:_EnsureRaidCheckConfig()
	if not options.skipPermission and not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid Check settings."
	end

	local nextEnabled = enabled and true or false
	local nextMinimum = NormalizeMinimumItemLevel(minimum)
	local changed = (self._raidCheckConfig.requireMinimumItemLevel and true or false) ~= nextEnabled
		or self._raidCheckConfig.minimumItemLevel ~= nextMinimum
	if not changed then
		return true, nil
	end

	self._raidCheckConfig.requireMinimumItemLevel = nextEnabled
	self._raidCheckConfig.minimumItemLevel = nextMinimum
	NoteItemLevelPolicyChanged()
	self:_NoteSnapshotMutation()
	return true, nil
end

local function CopyRCLootCouncilIntegrationConfig(cfg)
	if type(cfg) ~= "table" then
		return CopyRCLootCouncilIntegrationDefaults()
	end
	return {
		recordAwards = cfg.recordAwards ~= false,
		recordAllAwardTypes = cfg.recordAllAwardTypes ~= false,
		allowedResponses = CopyAllowedResponses(cfg.allowedResponses),
		bisResponses = CopyBisResponses(cfg.bisResponses),
	}
end

local function NormalizeRCConfigGeneration(epoch, seq)
	epoch = tonumber(epoch) or 0
	seq = tonumber(seq) or 0
	return epoch, math.floor(seq)
end

-- Coordinator-assigned RC config generation is (coordEpoch, seq). A newer
-- coordinator epoch wins even when seq collides after takeover; the same
-- epoch still requires a strictly greater seq.
function LootProfile.IsNewerRCConfigGeneration(incomingEpoch, incomingSeq, localEpoch, localSeq)
	incomingEpoch, incomingSeq = NormalizeRCConfigGeneration(incomingEpoch, incomingSeq)
	localEpoch, localSeq = NormalizeRCConfigGeneration(localEpoch, localSeq)
	if incomingEpoch ~= localEpoch then
		return incomingEpoch > localEpoch
	end
	return incomingSeq > localSeq
end

function LootProfile.IsOlderRCConfigGeneration(incomingEpoch, incomingSeq, localEpoch, localSeq)
	incomingEpoch, incomingSeq = NormalizeRCConfigGeneration(incomingEpoch, incomingSeq)
	localEpoch, localSeq = NormalizeRCConfigGeneration(localEpoch, localSeq)
	if incomingEpoch ~= localEpoch then
		return incomingEpoch < localEpoch
	end
	return incomingSeq < localSeq
end

-- Accepted (epoch, seq) identity compares the four RC integration fields only.
function LootProfile.RCLootCouncilIntegrationConfigsEqual(a, b)
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	if (a.recordAwards and true or false) ~= (b.recordAwards and true or false) then
		return false
	end
	if (a.recordAllAwardTypes and true or false) ~= (b.recordAllAwardTypes and true or false) then
		return false
	end
	local aAllow, bAllow = a.allowedResponses or {}, b.allowedResponses or {}
	if #aAllow ~= #bAllow then
		return false
	end
	for i = 1, #aAllow do
		if aAllow[i] ~= bAllow[i] then
			return false
		end
	end
	local aBis, bBis = a.bisResponses or {}, b.bisResponses or {}
	if #aBis ~= #bBis then
		return false
	end
	for i = 1, #aBis do
		local left, right = aBis[i], bBis[i]
		if type(left) ~= "table" or type(right) ~= "table" then
			return false
		end
		if (left.key or left.text) ~= (right.key or right.text) then
			return false
		end
	end
	return true
end

function LootProfile:_EnsureRCLootCouncilIntegrationConfig()
	if type(self._rcLootCouncilIntegration) ~= "table" then
		self._rcLootCouncilIntegration = CopyRCLootCouncilIntegrationDefaults()
		return
	end
	local cfg = self._rcLootCouncilIntegration
	if cfg.recordAwards == nil then
		cfg.recordAwards = RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS.recordAwards
	end
	if cfg.recordAllAwardTypes == nil then
		cfg.recordAllAwardTypes = RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS.recordAllAwardTypes
	end
	cfg.allowedResponses = CopyAllowedResponses(cfg.allowedResponses)
	if type(cfg.bisResponses) ~= "table" then
		cfg.bisResponses = CopyBisResponses(RC_LOOT_COUNCIL_INTEGRATION_DEFAULTS.bisResponses)
	end
	cfg.bisResponses = CopyBisResponses(cfg.bisResponses)
end

-- Live-session followers and out-of-session editors keep unaccepted edits on
-- a pending copy. Award recording, BiS qualification, PROFILE_SNAPSHOT, and
-- advertised (epoch, seq) always read accepted `_rcLootCouncilIntegration`.
-- Coordinator / skipSync apply write accepted.
local function IsRCConfigAuthoritativeLocally(self)
	local Sync = SF.LootHelperSync
	if not Sync or type(Sync.state) ~= "table" then
		return true, nil
	end
	local state = Sync.state
	if state.active ~= true then
		-- Once a generation exists, out-of-session edits stay unpublished so they
		-- cannot impersonate the accepted blob for that (epoch, seq). Fresh
		-- profiles still at (0, 0) have no accepted generation yet; local Settings
		-- write accepted and mark dirty for the first session mint.
		local seq = tonumber(self._rcConfigSeq) or 0
		local epoch = tonumber(self._rcConfigEpoch) or 0
		if seq ~= 0 or epoch ~= 0 then
			return false, state
		end
		return true, state
	end
	local profileId = self.GetProfileId and self:GetProfileId() or nil
	if state.profileId ~= nil and profileId ~= nil and state.profileId ~= profileId then
		return true, state
	end
	return state.isCoordinator == true, state
end

local function GetMutableRCLootCouncilIntegration(self)
	self:_EnsureRCLootCouncilIntegrationConfig()
	if IsRCConfigAuthoritativeLocally(self) then
		self._pendingRCLootCouncilIntegration = nil
		return self._rcLootCouncilIntegration, false
	end
	if type(self._pendingRCLootCouncilIntegration) ~= "table" then
		self._pendingRCLootCouncilIntegration = CopyRCLootCouncilIntegrationConfig(self._rcLootCouncilIntegration)
	end
	return self._pendingRCLootCouncilIntegration, true
end

local function ConfigIsBisQualifyingResponse(cfg, response, meta)
	if type(cfg) ~= "table" then
		return false
	end
	if type(response) == "table" and meta == nil then
		meta = response
		response = response.response or response.text
	end
	for _, existing in ipairs(cfg.bisResponses or {}) do
		if BisEntryMatchesCanonical(existing, response, meta) then
			return true
		end
	end
	return false
end

local function DiscardPendingRCLootCouncilIntegration(self, reason)
	if type(self._pendingRCLootCouncilIntegration) ~= "table" then
		return
	end
	self._pendingRCLootCouncilIntegration = nil
	if SF.Debug then
		SF.Debug:Verbose("LootProfile", "Discarded unaccepted RC config proposal (%s)", tostring(reason or "unknown"))
	end
end

local function PushRCIntegrationConfig(self)
	local Sync = SF.LootHelperSync
	if not (Sync and Sync.PublishRCIntegrationConfig) then
		DiscardPendingRCLootCouncilIntegration(self, "sync unavailable")
		return true
	end
	local ok, err = Sync:PublishRCIntegrationConfig(self:GetProfileId())
	if ok then
		self._rcConfigDirty = nil
		return true
	end
	-- No Spectrum session: keep the unpublished proposal. Do not discard it,
	-- and do not pretend it is the accepted blob for the current generation.
	if err == "no session" then
		self._rcConfigDirty = true
		return true
	end
	if self._pendingRCLootCouncilIntegration then
		-- Followers must not keep an unaccepted proposal that never left this client.
		DiscardPendingRCLootCouncilIntegration(self, err)
		return false, err
	end
	return true
end

function LootProfile:GetRCLootCouncilIntegrationConfig()
	self:_EnsureRCLootCouncilIntegrationConfig()
	return CopyRCLootCouncilIntegrationConfig(self._rcLootCouncilIntegration)
end

function LootProfile:GetProposedRCLootCouncilIntegrationConfig()
	if type(self._pendingRCLootCouncilIntegration) ~= "table" then
		return nil
	end
	return CopyRCLootCouncilIntegrationConfig(self._pendingRCLootCouncilIntegration)
end

-- Settings editors show unpublished out-of-session / follower proposals.
-- Award-time, snapshots, and advertised generations always use accepted state.
function LootProfile:GetEditableRCLootCouncilIntegrationConfig()
	if type(self._pendingRCLootCouncilIntegration) == "table" then
		return CopyRCLootCouncilIntegrationConfig(self._pendingRCLootCouncilIntegration)
	end
	return self:GetRCLootCouncilIntegrationConfig()
end

-- In-session follower proposals belong to the live coordinator pipeline.
-- When that session ends they must not remain the Settings/editable view of a
-- later session. Out-of-session `_rcConfigDirty` drafts are kept.
function LootProfile:DiscardInSessionRCProposal(reason)
	if self._rcConfigDirty == true then
		return false
	end
	if type(self._pendingRCLootCouncilIntegration) ~= "table" then
		return false
	end
	DiscardPendingRCLootCouncilIntegration(self, reason or "session ended")
	return true
end

-- Apply a strictly validated RC integration config table. Extra keys are ignored.
-- This is the only authority an ordinary admin has over RC settings: the four
-- RC integration fields, never owner/admins/members/logs/loot mode/Reward Pot/Raid Check.
-- @param config table
-- @param options table|nil { skipPermission = bool, skipSync = bool }
-- @return boolean success
-- @return string|nil errorMessage
local function ApplyRCLootCouncilIntegrationFields(target, config)
	if config.recordAwards ~= nil then
		target.recordAwards = config.recordAwards and true or false
	end
	if config.recordAllAwardTypes ~= nil then
		target.recordAllAwardTypes = config.recordAllAwardTypes and true or false
	end
	if config.allowedResponses ~= nil then
		target.allowedResponses = CopyAllowedResponses(config.allowedResponses)
	end
	if config.bisResponses ~= nil then
		target.bisResponses = CopyBisResponses(config.bisResponses)
	end
end

local function NoteAcceptedRCConfigMutation(self, target)
	if target == self._rcLootCouncilIntegration then
		self:_NoteSnapshotMutation()
	end
end

function LootProfile:ApplyRCLootCouncilIntegrationConfig(config, options)
	options = options or {}
	if type(config) ~= "table" then
		return false, "invalid-config"
	end
	self:_EnsureRCLootCouncilIntegrationConfig()
	if not options.skipPermission and not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	if config.allowedResponses ~= nil and type(config.allowedResponses) ~= "table" then
		return false, "invalid-allowed-responses"
	end
	if config.bisResponses ~= nil and type(config.bisResponses) ~= "table" then
		return false, "invalid-bis-responses"
	end
	-- Coordinator SET/REQ apply, and coordinator/local edits, write accepted
	-- state. A live follower proposal stays on the pending copy until SET.
	local target
	if options.skipSync or IsRCConfigAuthoritativeLocally(self) then
		target = self._rcLootCouncilIntegration
		self._pendingRCLootCouncilIntegration = nil
	else
		target = GetMutableRCLootCouncilIntegration(self)
	end
	ApplyRCLootCouncilIntegrationFields(target, config)
	NoteAcceptedRCConfigMutation(self, target)
	if not options.skipSync then
		return PushRCIntegrationConfig(self)
	end
	return true, nil
end

function LootProfile:SetRCLootCouncilRecordAwards(enabled)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	cfg.recordAwards = enabled and true or false
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:SetRCLootCouncilRecordAllAwardTypes(enabled)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	cfg.recordAllAwardTypes = enabled and true or false
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:AddRCLootCouncilAllowedResponse(value)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local trimmed = NormalizeAllowedResponse(value)
	if not trimmed then
		return false, "Enter a non-empty award type."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	local key = string.lower(trimmed)
	for _, existing in ipairs(cfg.allowedResponses) do
		if string.lower(existing) == key then
			return false, "That award type is already in the list."
		end
	end
	cfg.allowedResponses[#cfg.allowedResponses + 1] = trimmed
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:RemoveRCLootCouncilAllowedResponse(value)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local trimmed = NormalizeAllowedResponse(value)
	if not trimmed then
		return false, "Select an award type to remove."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	if ConfigIsBisQualifyingResponse(cfg, trimmed) then
		return false, "BiS-qualified responses cannot be filtered out of recorded award history."
	end
	local key = string.lower(trimmed)
	local filtered = {}
	local removed = false
	for _, existing in ipairs(cfg.allowedResponses) do
		if string.lower(existing) == key then
			removed = true
		else
			filtered[#filtered + 1] = existing
		end
	end
	if not removed then
		return false, "That award type is not in the list."
	end
	cfg.allowedResponses = filtered
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:MatchBisQualifyingResponse(response, meta)
	self:_EnsureRCLootCouncilIntegrationConfig()
	if type(response) == "table" and meta == nil then
		meta = response
		response = response.response or response.text
	end
	for _, existing in ipairs(self._rcLootCouncilIntegration.bisResponses or {}) do
		if BisEntryMatchesCanonical(existing, response, meta) then
			return existing
		end
	end
	return nil
end

function LootProfile:IsBisQualifyingResponse(response, meta)
	return self:MatchBisQualifyingResponse(response, meta) ~= nil
end

function LootProfile:AddRCLootCouncilBisResponse(value)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local copied = CopyBisResponses({ value })
	local entry = copied[1]
	if not entry then
		return false, "Enter a non-empty BiS response."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	cfg.bisResponses = cfg.bisResponses or {}
	for _, existing in ipairs(cfg.bisResponses) do
		if existing.key == entry.key then
			return false, "That BiS response is already in the list."
		end
	end
	cfg.bisResponses[#cfg.bisResponses + 1] = entry
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:RemoveRCLootCouncilBisResponse(value)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change RC Loot Council settings."
	end
	local needle
	if type(value) == "table" then
		needle = value.key or (CopyBisResponses({ value })[1] and CopyBisResponses({ value })[1].key)
	else
		needle = type(value) == "string" and value or nil
	end
	if type(needle) ~= "string" or needle == "" then
		return false, "Select a BiS response to remove."
	end
	local cfg = GetMutableRCLootCouncilIntegration(self)
	local filtered = {}
	local removed = false
	for _, existing in ipairs(cfg.bisResponses or {}) do
		local id = BisResponseDisplayId(existing)
		if id == needle or existing.key == needle or (existing.text and string.lower(existing.text) == string.lower(needle)) then
			removed = true
		else
			filtered[#filtered + 1] = existing
		end
	end
	if not removed then
		return false, "That BiS response is not in the list."
	end
	cfg.bisResponses = filtered
	NoteAcceptedRCConfigMutation(self, cfg)
	return PushRCIntegrationConfig(self)
end

function LootProfile:ShouldRecordRCResponse(response, meta)
	local cfg = self:GetRCLootCouncilIntegrationConfig()
	if not cfg.recordAwards then
		return false
	end
	if cfg.recordAllAwardTypes then
		return true
	end
	if self:IsBisQualifyingResponse(response, meta) then
		return true
	end
	if type(response) == "table" then
		meta = meta or response
		response = response.response or response.text
	end
	if type(response) ~= "string" then
		return false
	end
	local needle = string.lower(strtrim(response))
	if needle == "" then
		return false
	end
	for _, allowed in ipairs(cfg.allowedResponses) do
		if string.lower(allowed) == needle then
			return true
		end
	end
	return false
end

function LootProfile:GetRCAwardLogId(awardKey)
	if type(awardKey) ~= "string" or awardKey == "" then
		return nil
	end
	self._rcAwardIndex = self._rcAwardIndex or {}
	return self._rcAwardIndex[awardKey]
end

function LootProfile:ShouldRecordBonusRoll()
	local cfg = self:GetRCLootCouncilIntegrationConfig()
	return cfg.recordAwards == true
end

-- An active Loot Helper session for this profile is the only time automatic
-- BiS outcomes have a single Spectrum writer. Outside that session the
-- recording admin remains the writer, matching single-client recording.
function LootProfile:SessionControlsAutomaticBis()
	local Sync = SF.LootHelperSync
	if not Sync or type(Sync.state) ~= "table" or Sync.state.active ~= true then
		return false
	end
	local state = Sync.state
	local profileId = self.GetProfileId and self:GetProfileId() or nil
	if state.profileId ~= nil and profileId ~= nil and state.profileId ~= profileId then
		return false
	end
	return true
end

function LootProfile:IsActiveSessionCoordinator()
	if not self:SessionControlsAutomaticBis() then
		return false
	end
	return SF.LootHelperSync.state.isCoordinator == true
end

-- Awards handled during a session, or saved from one (profileId -> awardKey).
-- Memory only: every path that could decide one later sets it again.
local sessionAwards = {}

function LootProfile:_MarkSessionAward(awardKey)
	if type(awardKey) ~= "string" then
		return
	end
	local keys = sessionAwards[self._profileId] or {}
	sessionAwards[self._profileId] = keys
	keys[awardKey] = true
end

-- During a session only its coordinator decides. With no session the recording
-- admin does, but never for an award that came from a session: deferred or
-- queued work keeps the award and leaves the outcome to the next coordinator.
function LootProfile:MayWriteAutomaticBisOutcome(awardKey)
	if self:SessionControlsAutomaticBis() then
		return self:IsActiveSessionCoordinator()
	end
	local keys = sessionAwards[self._profileId]
	return not (keys and keys[awardKey])
end

function LootProfile:_CanonicalFromRCAwardLog(rcLog)
	if type(rcLog) ~= "table" then
		return nil
	end
	local data = rcLog.GetEventData and rcLog:GetEventData() or rcLog._data
	if type(data) ~= "table" then
		return nil
	end
	if type(data.awardKey) ~= "string" or data.awardKey == "" then
		return nil
	end
	if type(data.member) ~= "string" or data.member == "" then
		return nil
	end
	return {
		awardKey = data.awardKey,
		winner = data.member,
		response = data.response,
		itemLink = data.itemLink,
		itemString = data.itemString,
		responseId = data.responseId,
		typeCode = data.typeCode,
		isAwardReason = data.isAwardReason and true or false,
		equipLoc = data.equipLoc,
		awarder = (rcLog.GetAuthor and rcLog:GetAuthor()) or rcLog._author,
		timestamp = (rcLog.GetTimestamp and rcLog:GetTimestamp()) or rcLog._timestamp,
		rcAwardId = data.rcAwardId,
		owner = data.owner,
	}
end

-- One linear pass. Bulk reconcile must not call HasSourceConsistentBisOutcome
-- once per award; that rescans the whole log for every missing key.
-- @param rows table|nil history to read; defaults to the stored one
function LootProfile:_IndexSourceConsistentBisOutcomes(rows)
	local types = SF.LootLogEventTypes or {}
	local Bis = SF.LootHelperBis
	local logs = rows or self._lootLogs or {}
	local covered = {}
	local rcByKey = {}
	for i = 1, #logs do
		if lane.running then lane.Step() end
		local log = logs[i]
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		local data = log.GetEventData and log:GetEventData() or log._data
		if eventType == types.RC_LOOT_COUNCIL and type(data) == "table" and type(data.awardKey) == "string" and data.awardKey ~= "" then
			rcByKey[data.awardKey] = log
		end
	end
	for i = 1, #logs do
		if lane.running then lane.Step() end
		local log = logs[i]
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		if eventType == types.BIS_OUTCOME then
			local data = log.GetEventData and log:GetEventData() or log._data
			local awardKey = type(data) == "table" and data.awardKey or nil
			if type(awardKey) == "string" and not covered[awardKey]
				and Bis and Bis.IsOutcomeSourceConsistent
				and Bis.IsOutcomeSourceConsistent(data, rcByKey[awardKey]) then
				covered[awardKey] = true
			end
		end
	end
	return covered
end

function LootProfile:HasSourceConsistentBisOutcome(awardKey)
	if type(awardKey) ~= "string" or awardKey == "" then
		return false
	end
	local Bis = SF.LootHelperBis
	if not (Bis and Bis.IsOutcomeSourceConsistent) then
		return false
	end
	local rcId = self:GetRCAwardLogId(awardKey)
	local rcLog = rcId and self._logById and self._logById[rcId] or nil
	local outcomeType = SF.LootLogEventTypes and SF.LootLogEventTypes.BIS_OUTCOME
	for _, log in ipairs(self._lootLogs or {}) do
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		if eventType == outcomeType then
			local data = log.GetEventData and log:GetEventData() or log._data
			if type(data) == "table" and data.awardKey == awardKey and Bis.IsOutcomeSourceConsistent(data, rcLog) then
				return true
			end
		end
	end
	return false
end

-- Replay can reject an earlier source-consistent ASSIGNED when the slot is
-- already occupied and accept a later OVERFLOW. The visible row is that
-- outcomeWinner. A fresh identity projection is reused; a stale one is
-- rebuilt once for this pass. NOT_BIS winners stay stored and hidden.
-- Historical rows are left in place.
function LootProfile:_AutomaticBisDisplayWinners()
	local function winnersOf(result)
		local state = result and result.bis and result.bis.state
		if state and type(state.outcomeWinner) == "table" then
			return state.outcomeWinner
		end
		return nil
	end
	local Derivation = SF.LootDerivation
	local projection = self._identityProjection
	if not projection then
		return winnersOf(self:GetIdentityProjection()), Derivation.IsUpdating(self)
	end
	if not self:IsIdentityViewCurrent() and not Derivation.IsStale(self) then
		Derivation.MarkStale(self)
		projection = self._identityProjection
	end
	return winnersOf(projection), Derivation.IsUpdating(self)
end

function LootProfile:HiddenLootLogIds()
	local hidden = {}
	local winners, updating = self:_AutomaticBisDisplayWinners()
	local useReplayWinners = type(winners) == "table"
	if not useReplayWinners then
		winners = {}
	end
	local rcByKey = {}
	local replacedBonusKeys = {}
	local bonusIds = {}
	local Bis = SF.LootHelperBis
	local types = SF.LootLogEventTypes or {}
	local notBis = Bis and Bis.OUTCOME and Bis.OUTCOME.NOT_BIS or "NOT_BIS"
	local logs = self._lootLogs or {}
	if lane.running then
		-- Rows written while this pauses are picked up by the next pass.
		local copy = {}
		for i = 1, #logs do
			copy[i] = logs[i]
		end
		logs = copy
	end
	local Identity = SF.LootHelperIdentity
	local LootLog = SF.LootLog
	-- Causal order only picks the winner when replay has none to offer. While
	-- the view is updating, history order stands in until it publishes.
	local ordered = logs
	if not useReplayWinners and not updating and Identity and Identity.OrderLogs then
		ordered = Identity.OrderLogs(logs)
	end
	-- Awards newer than an updating view show their first consistent outcome.
	local shown = {}
	-- Index every RC source first. Outcome timestamps can sort ahead of the
	-- history timestamp, and source consistency still has to see that RC row.
	for i = 1, #logs do
		if lane.running then lane.Step() end
		local log = logs[i]
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		local id = log.GetID and log:GetID() or log._id
		if eventType == types.BONUS_ROLL and type(id) == "string" then
			bonusIds[id] = true
		end
	end
	for i = 1, #logs do
		if lane.running then lane.Step() end
		local log = logs[i]
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		local data = log.GetEventData and log:GetEventData() or log._data
		if eventType == types.RC_LOOT_COUNCIL and type(data) == "table" and type(data.awardKey) == "string" then
			local replaced = false
			if data.responseId == "BONUS_ROLL" and LootLog and LootLog.MakeBonusRollExternalId then
				local author = (log.GetAuthor and log:GetAuthor()) or log._author
				local replacement = LootLog.MakeBonusRollExternalId(author, data.rcAwardId, data.member, data.itemLink or data.itemString, data.owner)
				replaced = type(replacement) == "string" and bonusIds[replacement] == true
			end
			if replaced then
				local id = log.GetID and log:GetID() or log._id
				if type(id) == "string" then
					hidden[id] = true
				end
				replacedBonusKeys[data.awardKey] = true
			else
				rcByKey[data.awardKey] = log
			end
		end
	end
	for i = 1, #ordered do
		if lane.running then lane.Step() end
		local log = ordered[i]
		local eventType = log.GetEventType and log:GetEventType() or log._eventType
		if eventType == types.BIS_OUTCOME then
			local data = log.GetEventData and log:GetEventData() or log._data
			local id = log.GetID and log:GetID() or log._id
			if type(id) == "string" and type(data) == "table" then
				local awardKey = data.awardKey
				local rcLog = type(awardKey) == "string" and rcByKey[awardKey] or nil
				local rcData = rcLog and ((rcLog.GetEventData and rcLog:GetEventData()) or rcLog._data)
				local bonusSource = type(rcData) == "table" and rcData.responseId == "BONUS_ROLL"
				if type(awardKey) == "string" and (replacedBonusKeys[awardKey] or bonusSource) then
					hidden[id] = true
				else
					local consistent = Bis and Bis.IsOutcomeSourceConsistent
						and type(awardKey) == "string"
						and Bis.IsOutcomeSourceConsistent(data, rcLog)
					if useReplayWinners and not (updating and winners[awardKey] == nil) then
						-- Only the replay winner is visible. An earlier
						-- ASSIGNED that lost the slot stays in history.
						if not consistent or winners[awardKey] ~= id or data.outcome == notBis then
							hidden[id] = true
						end
					elseif not consistent or winners[awardKey] or shown[awardKey] then
						hidden[id] = true
					else
						shown[awardKey] = true
						if not useReplayWinners then
							winners[awardKey] = id
						end
						if data.outcome == notBis then
							hidden[id] = true
						end
					end
				end
			end
		end
	end
	return hidden
end

function LootProfile:TryAddRCLootCouncilAward(canonical)
	if type(canonical) ~= "table" then
		return false, "invalid_award"
	end
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "not_admin"
	end
	if type(canonical.equipLoc) ~= "string" or canonical.equipLoc == "" then
		local classif = SF.LootHelperBis and SF.LootHelperBis.ClassifyItem
			and SF.LootHelperBis.ClassifyItem(canonical.itemLink or canonical.itemString)
		if classif then
			canonical.equipLoc = classif.equipLoc
		end
	end
	if not self:ShouldRecordRCResponse(canonical.response, canonical) then
		return false, "filtered"
	end
	local awardKey = canonical.awardKey
	if type(awardKey) ~= "string" or awardKey == "" then
		return false, "invalid_award"
	end
	local existingId = self:GetRCAwardLogId(awardKey)
	local existing = existingId and self._logById and self._logById[existingId] or nil
	if existing or (self._logIndex and self._logIndex[awardKey]) then
		-- A follower may already have stored the RC row. Becoming coordinator
		-- and seeing the award again still has to freeze the missing outcome.
		-- Open log repairs defer that freeze until the missing history arrives.
		if existing and existing.GetEventData then
			local existingData = existing:GetEventData()
			if type(existingData) == "table" and existingData.responseId == "BONUS_ROLL" then
				if self:_MaybeWriteAutomaticBisOutcome(existing) then
					return true, nil
				end
			elseif self:_DeferAutomaticBisWhileRepairsOpen("TryAddRCLootCouncilAward") then
				return false, "duplicate"
			elseif self:_MaybeWriteAutomaticBisOutcome(existing) then
				return true, nil
			end
		elseif existing and self:_MaybeWriteAutomaticBisOutcome(existing) then
			return true, nil
		end
		return false, "duplicate"
	end

	local memberId = canonical.winner
	if type(memberId) ~= "string" or memberId == "" then
		return false, "invalid_award"
	end
	if not self.getMemberByID or not self:getMemberByID(memberId) then
		return false, "not_member"
	end

	local eventType = SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL
	local eventData = SF.LootLog and SF.LootLog.BuildRCLootCouncilEventData and SF.LootLog.BuildRCLootCouncilEventData(canonical)
	if not eventType or not eventData then
		return false, "invalid_award"
	end

	-- skipPermission is required here: LootLog.new() otherwise checks the
	-- UI-selected lootHelperDB.activeProfile, which can differ from this
	-- session profile. Admin authorization was already verified on self
	-- above, and AddLootLog/_InsertLog still require admin on this profile.
	local logEntry = SF.LootLog.new(eventType, eventData, {
		profile = self,
		author = canonical.awarder,
		timestamp = canonical.timestamp,
		externalId = awardKey,
		counter = 0,
		skipPermission = true,
	})
	if not logEntry then
		return false, "create_failed"
	end

	local inserted = self:AddLootLog(logEntry)
	if not inserted then
		return false, "duplicate"
	end
	if eventData.responseId == "BONUS_ROLL" or not self:_DeferAutomaticBisWhileRepairsOpen("TryAddRCLootCouncilAward") then
		self:_MaybeWriteAutomaticBisOutcome(logEntry)
	end
	return true, nil
end

function LootProfile:TryAddBonusRoll(canonical)
	if type(canonical) ~= "table" then
		return false, "invalid_award"
	end
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "not_admin"
	end
	if not self:ShouldRecordBonusRoll() then
		return false, "filtered"
	end
	local awardKey = canonical.awardKey
	if type(awardKey) ~= "string" or awardKey == "" then
		return false, "invalid_award"
	end
	if self._logIndex and self._logIndex[awardKey] then
		return false, "duplicate"
	end
	local memberId = canonical.winner
	if type(memberId) ~= "string" or memberId == "" then
		return false, "invalid_award"
	end
	if not self.getMemberByID or not self:getMemberByID(memberId) then
		return false, "not_member"
	end
	local eventType = SF.LootLogEventTypes and SF.LootLogEventTypes.BONUS_ROLL
	local eventData = SF.LootLog and SF.LootLog.BuildBonusRollEventData and SF.LootLog.BuildBonusRollEventData(canonical)
	if not eventType or not eventData then
		return false, "invalid_award"
	end
	local logEntry = SF.LootLog.new(eventType, eventData, {
		profile = self,
		author = canonical.awarder,
		timestamp = canonical.timestamp,
		externalId = awardKey,
		counter = 0,
		skipPermission = true,
	})
	if not logEntry then
		return false, "create_failed"
	end
	local inserted = self:AddLootLog(logEntry)
	if not inserted then
		return false, "duplicate"
	end
	return true, nil
end

-- Held captures recorded late, by profile. Session memory only: after a reload
-- the backfill scan that finds their undecided awards is silent anyway.
local lateCaptures = {}

local function IsLateCapture(self, awardKey)
    local keys = lateCaptures[self._profileId]
    return keys ~= nil and keys[awardKey] == true
end

-- A late recording is a retry, not a live award. Whatever is written for it,
-- now or after the view settles, stays out of chat.
function LootProfile:MarkLateCapture(awardKey)
    if type(awardKey) ~= "string" or awardKey == "" or not self._profileId then
        return
    end
    self:_MarkSessionAward(awardKey)
    local keys = lateCaptures[self._profileId]
    if not keys then
        keys = { notices = 0, mark = 1 }
        lateCaptures[self._profileId] = keys
    end
    keys[awardKey] = true
end

local function WarnLiveBisConflict(self, awardKey, message)
    if type(awardKey) ~= "string" or awardKey == "" then
        return
    end
    if IsLateCapture(self, awardKey) then
        -- The first, then the 2nd, 4th, 8th: a backlog must not fill the log.
        local late = lateCaptures[self._profileId]
        late.notices = late.notices + 1
        if late.notices == late.mark and SF.Debug then
            late.mark = late.mark * 2
            SF.Debug:Info("LootProfile", "BiS notices for late captures: %d. Latest (%s): %s",
                late.notices, awardKey, message)
        end
        return
    end
    self._warnedBisKeys = self._warnedBisKeys or {}
    if self._warnedBisKeys[awardKey] then
        return
    end
    self._warnedBisKeys[awardKey] = true
    if SF.PrintWarning then
        SF:PrintWarning(message)
    end
end

-- Read-only BiS opportunity check shared by automatic award recording and
-- RC double-roll protection. Does not consume a slot, write a log, or mutate
-- equipment state. excludeAwardKey omits slots assigned by that RC award so
-- a win is not compared against itself.
function LootProfile:EvaluateRCBisConflict(opts)
    opts = type(opts) == "table" and opts or {}
    -- Occupancy from an unfinished view would decide from incomplete history.
    if SF.LootDerivation.IsUpdating(self) then
        return nil, "updating"
    end
    local Bis = SF.LootHelperBis
    if not (Bis and Bis.DecideAutomaticOutcome and Bis.ClassifyItem) then
        return nil, "unavailable"
    end
    local awardMember = opts.memberId or opts.awardMember
    -- Occupancy and spec are keyed by the roster's spelling; logs keep the caller's.
    awardMember = awardMember and ProjectionId(self, awardMember) or awardMember
    local response = opts.response
    local meta = opts.meta
    if meta == nil and (opts.responseId ~= nil or opts.typeCode ~= nil or opts.isAwardReason ~= nil) then
        meta = {
            responseId = opts.responseId,
            typeCode = opts.typeCode,
            isAwardReason = opts.isAwardReason and true or false,
        }
    end
    local entry = self:MatchBisQualifyingResponse(response, meta)
    local qualified = entry ~= nil
    local classif = Bis.ClassifyItem(opts.itemLink or opts.itemString)
    local member = awardMember and self.getMemberByID and self:getMemberByID(awardMember) or nil
    local storedSpec = member and member.GetSpecId and member:GetSpecId() or nil
    local specId = Bis.ResolveRecipientSpec(awardMember, storedSpec)
    local identityMembers = {}
    if awardMember and self.GetIdentityMembers then
        identityMembers = self:GetIdentityMembers(awardMember)
    end
    local occupancy = {}
    if awardMember and Bis.LiveOccupancyFromProjection then
        occupancy = Bis.LiveOccupancyFromProjection(
            self:GetIdentityProjection(),
            awardMember,
            opts.excludeAwardKey
        )
    end
    local decided = Bis.DecideAutomaticOutcome({
        qualified = qualified,
        classif = classif,
        specId = specId,
        occupancy = occupancy,
        identityMembers = identityMembers,
        awardMember = awardMember,
    })
    local slotLabel = Bis.FriendlyOpportunityLabel and Bis.FriendlyOpportunityLabel(classif) or nil
    local responseLabel = entry and entry.text or nil
    if type(responseLabel) ~= "string" or responseLabel == "" then
        responseLabel = type(response) == "string" and response or nil
    end
    local uncertain = member == nil
        or classif == nil
        or decided.outcome == Bis.OUTCOME.UNRESOLVED
        or (decided.outcome == Bis.OUTCOME.OVERFLOW and (type(slotLabel) ~= "string" or slotLabel == ""))
    local conflict = qualified and decided.outcome == Bis.OUTCOME.OVERFLOW and not uncertain
    return {
        qualified = qualified,
        conflict = conflict,
        uncertain = uncertain,
        slotLabel = slotLabel,
        responseLabel = responseLabel,
        decided = decided,
        classif = classif,
        specId = specId,
        identityMembers = identityMembers,
    }
end

function LootProfile:_BuildLegacyBonusRollLog(rcLog)
    local data = rcLog and ((rcLog.GetEventData and rcLog:GetEventData()) or rcLog._data)
    if type(data) ~= "table" or data.responseId ~= "BONUS_ROLL" then
        return nil, "not_bonus"
    end
    local LootLog = SF.LootLog
    if not (LootLog and LootLog.MakeBonusRollExternalId and LootLog.BuildBonusRollEventData and LootLog.new) then
        return nil, "unavailable"
    end
    local author = (rcLog.GetAuthor and rcLog:GetAuthor()) or rcLog._author
    local itemLink = data.itemLink
    local itemString = data.itemString
    if type(itemString) ~= "string" or itemString == "" then
        itemString = LootLog.ExtractItemString and LootLog.ExtractItemString(itemLink) or nil
    end
    local awardKey = LootLog.MakeBonusRollExternalId(author, data.rcAwardId, data.member, itemLink or itemString, data.owner)
    if type(awardKey) ~= "string" or awardKey == "" then
        return nil, "invalid_award"
    end
    if self._logIndex and self._logIndex[awardKey] then
        return nil, "duplicate"
    end
    local eventType = SF.LootLogEventTypes and SF.LootLogEventTypes.BONUS_ROLL
    local eventData = LootLog.BuildBonusRollEventData({
        winner = data.member,
        itemLink = itemLink,
        itemString = itemString,
        rcAwardId = data.rcAwardId,
        awardKey = awardKey,
        owner = data.owner,
    })
    if not eventType or not eventData then
        return nil, "invalid_award"
    end
    local logEntry = LootLog.new(eventType, eventData, {
        profile = self,
        author = author,
        timestamp = (rcLog.GetTimestamp and rcLog:GetTimestamp()) or rcLog._timestamp,
        externalId = awardKey,
        counter = 0,
        skipPermission = true,
    })
    if not logEntry then
        return nil, "create_failed"
    end
    return logEntry, nil
end

function LootProfile:_InsertLegacyBonusRollLogs(logs)
    if type(logs) ~= "table" or #logs == 0 then
        return 0
    end
    if #logs == 1 then
        local inserted = self:AddLootLog(logs[1], { skipPermission = true, skipBroadcast = true })
        return inserted and 1 or 0
    end
    -- Historical bonus ids sort before the RC rows they replace. One merge
    -- sorts and reindexes once instead of once per row.
    local tables = {}
    local seen = {}
    for i = 1, #logs do
        local row = logs[i]
        local id = row and row.GetID and row:GetID() or nil
        if row and row.ToTable and type(id) == "string" and not seen[id] then
            seen[id] = true
            tables[#tables + 1] = row:ToTable()
        end
    end
    if #tables == 0 then
        return 0
    end
    if #tables == 1 then
        local inserted = self:AddLootLog(logs[1], { skipPermission = true, skipBroadcast = true })
        return inserted and 1 or 0
    end
    local inserted = self:MergeLogTables(tables)
    if type(inserted) ~= "number" then
        return 0
    end
    return inserted
end

function LootProfile:NormalizeLegacyBonusRollRC(rcLog)
    local logEntry, err = self:_BuildLegacyBonusRollLog(rcLog)
    if not logEntry then
        return false, err
    end
    local inserted = self:_InsertLegacyBonusRollLogs({ logEntry })
    if inserted < 1 then
        return false, "duplicate"
    end
    return true, nil
end

function LootProfile:_CollectLegacyBonusRollLogs(rcLogs)
    local pending = {}
    local seen = {}
    if type(rcLogs) ~= "table" then
        return pending
    end
    for i = 1, #rcLogs do
        local logEntry = self:_BuildLegacyBonusRollLog(rcLogs[i])
        local id = logEntry and logEntry.GetID and logEntry:GetID() or nil
        if logEntry and type(id) == "string" and not seen[id] then
            seen[id] = true
            pending[#pending + 1] = logEntry
        end
    end
    return pending
end

function LootProfile:NormalizeInsertedLegacyBonusRolls(awardKeys)
    if type(awardKeys) ~= "table" then
        return 0
    end
    local rcLogs = {}
    for i = 1, #awardKeys do
        local awardKey = awardKeys[i]
        local rcId = self:GetRCAwardLogId(awardKey)
        local rcLog = rcId and self._logById and self._logById[rcId] or nil
        local data = rcLog and ((rcLog.GetEventData and rcLog:GetEventData()) or rcLog._data)
        if type(data) == "table" and data.responseId == "BONUS_ROLL" then
            rcLogs[#rcLogs + 1] = rcLog
        end
    end
    return self:_InsertLegacyBonusRollLogs(self:_CollectLegacyBonusRollLogs(rcLogs))
end

-- One pass over rows already stored. Merge dedupe never reports those keys,
-- and followers are not the automatic BiS writer, so load and session join
-- both use this scan. Replacements are inserted together so a large history
-- is sorted once. A second pass finds the synthesized bonus rolls and stops.
function LootProfile:NormalizePersistedLegacyBonusRolls()
    local types = SF.LootLogEventTypes or {}
    local logs = self._lootLogs or {}
    local rcLogs = {}
    for i = 1, #logs do
        local log = logs[i]
        local eventType = log.GetEventType and log:GetEventType() or log._eventType
        local data = log.GetEventData and log:GetEventData() or log._data
        if eventType == types.RC_LOOT_COUNCIL and type(data) == "table" and data.responseId == "BONUS_ROLL" then
            rcLogs[#rcLogs + 1] = log
        end
    end
    -- Drop a wrong saved view first, so the new rows are not judged against it.
    self:_DropProjectionThatKeepsBonusRollOutcome()
    local inserted = self:_InsertLegacyBonusRollLogs(self:_CollectLegacyBonusRollLogs(rcLogs))
    return inserted
end

-- A 1.5.4 SavedVariables projection can still count a bonus-roll BIS_OUTCOME
-- as the slot winner. BONUS_ROLL inserts do not replay that cache. Drop it
-- so the next projection rebuild skips the bonus source. One pass over the
-- cached winners, not a full log replay, and only from the normalize callers.
function LootProfile:_DropProjectionThatKeepsBonusRollOutcome()
    local projection = self._identityProjection
    local state = projection and projection.bis and projection.bis.state
    local winners = state and state.outcomeWinner
    if type(winners) ~= "table" or type(self._logById) ~= "table" then
        return false
    end
    for awardKey, logId in pairs(winners) do
        local source = self._logById[awardKey]
        if type(source) ~= "table" and type(logId) == "string" then
            local outcome = self._logById[logId]
            local outcomeData = outcome and ((outcome.GetEventData and outcome:GetEventData()) or outcome._data)
            local sourceId = type(outcomeData) == "table" and outcomeData.sourceLogId or nil
            if type(sourceId) == "string" then
                source = self._logById[sourceId]
            end
        end
        local sourceData = source and ((source.GetEventData and source:GetEventData()) or source._data)
        if type(sourceData) == "table" and sourceData.responseId == "BONUS_ROLL" then
            -- The saved view is wrong, not merely old: drop it. The next
            -- reader or rebuild replays it.
            self._identityProjection = nil
            self._derivedStale = true
            return true
        end
    end
    return false
end

function LootProfile:ClearTransientAutomaticBisBackfill()
    -- The yielded timer does not survive /reload. A saved armed flag would
    -- block the next batch forever, so reload rebuilds the scan from logs.
    self._autoBisBackfill = nil
    self._autoBisBackfillArmed = nil
    self._autoBisBackfillPumping = nil
    self._autoBisScan = nil
    self._autoBisFrontierPending = nil
    self._writingAutoBis = nil
end

function LootProfile:_DeferAutomaticBisWhileRepairsOpen(reason)
    local Sync = SF.LootHelperSync
    if not (Sync and Sync._AutomaticBisBackfillBlocked and Sync:_AutomaticBisBackfillBlocked()) then
        return false
    end
    if Sync._ScheduleAutomaticBisBackfill then
        Sync:_ScheduleAutomaticBisBackfill(reason or "deferred")
    end
    return true
end

-- A yielded promotion backfill still has older awards queued. A live award
-- has to wait behind those keys so it cannot take a BiS slot first.
-- The key is appended here. The next continuation batch orders the
-- unprocessed tail before it writes. The pump itself is the writer.
function LootProfile:_QueueAwardBehindAutomaticBisBackfill(awardKey)
    if self._autoBisBackfillPumping or type(awardKey) ~= "string" or awardKey == "" then
        return false
    end
    if not self:_AutomaticBisBackfillJobIsCurrent() then
        return self:_HoldAwardsForAutomaticBisScan({ awardKey })
    end
    local job = self._autoBisBackfill
    local keys = job.keys
    if type(keys) ~= "table" then
        keys = {}
        job.keys = keys
    end
    for i = 1, #keys do
        if keys[i] == awardKey then
            return true
        end
    end
    keys[#keys + 1] = awardKey
    job._awardTailDirty = true
    return true
end

-- The scan for undecided awards is owed or still running. It decides older
-- awards first, so a newer one waits for it.
-- @return boolean true when the scan will decide these awards
function LootProfile:_HoldAwardsForAutomaticBisScan(awardKeys)
    local Sync = SF.LootHelperSync
    local state = Sync and Sync.state
    if not (state and state.isCoordinator == true and self:IsActiveSessionCoordinator())
        or state.profileId ~= self:GetProfileId()
    then
        return false
    end
    local owed = type(state._bisBackfillPendingReason) == "string"
    if owed then
        -- Starts the scan unless repairs are still open. It reads history, so
        -- it finds these awards either way.
        Sync:_DrainAutomaticBisBackfill()
    end
    local scan = self._autoBisScan
    if scan and scan.sessionId == state.sessionId then
        for i = 1, #awardKeys do
            local awardKey = awardKeys[i]
            if type(awardKey) == "string" and not scan.seen[awardKey] then
                scan.seen[awardKey] = true
                scan.keys[#scan.keys + 1] = awardKey
            end
        end
        return true
    end
    return owed
end

function LootProfile:_MaybeWriteAutomaticBisOutcome(rcLog, opts)
    if self._writingAutoBis then
        return false, "reentrant"
    end
    local eventType = rcLog and ((rcLog.GetEventType and rcLog:GetEventType()) or rcLog._eventType)
    if eventType ~= (SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL) then
        return false, "not_rc"
    end
    local rcData = (rcLog.GetEventData and rcLog:GetEventData()) or rcLog._data
    if type(rcData) == "table" and rcData.responseId == "BONUS_ROLL" then
        return self:NormalizeLegacyBonusRollRC(rcLog)
    end
    local awardKey = type(rcData) == "table" and rcData.awardKey or nil
    if self:SessionControlsAutomaticBis() then
        self:_MarkSessionAward(awardKey)
    end
    if not self:MayWriteAutomaticBisOutcome(awardKey) then
        return false, "not_coordinator"
    end
    local canonical = self:_CanonicalFromRCAwardLog(rcLog)
    if not canonical then
        return false, "invalid_award"
    end
    if SF.LootDerivation.IsUpdating(self) then
        SF.LootDerivation.DeferOutcome(self, canonical.awardKey)
        return false, "updating"
    end
    local covered = opts and opts.covered
    if type(covered) == "table" then
        if covered[canonical.awardKey] then
            return false, "outcome_exists"
        end
    elseif self:HasSourceConsistentBisOutcome(canonical.awardKey) then
        return false, "outcome_exists"
    end
    if self:_QueueAwardBehindAutomaticBisBackfill(canonical.awardKey) then
        return false, "queued_behind_backfill"
    end
    self._writingAutoBis = true
    local ok, err = self:ApplyRCAutoBisOutcome(rcLog, canonical, opts)
    self._writingAutoBis = false
    return ok, err
end

function LootProfile:_RCLogForAutomaticBisAwardKey(awardKey)
    local rcId = self.GetRCAwardLogId and self:GetRCAwardLogId(awardKey) or nil
    if type(rcId) ~= "string" or type(self._logById) ~= "table" then
        return nil
    end
    return self._logById[rcId]
end

-- Awards whose outcome waited for the view, in history order.
function LootProfile:WriteDeferredBisOutcomes(keys)
    if self:IsActiveSessionCoordinator() then
        return self:ReconcileInsertedRCAwards(keys)
    end
    self:_OrderUnprocessedAutomaticBisAwardKeys(keys, 1)
    local wrote = 0
    for i = 1, #keys do
        local rcLog = self:_RCLogForAutomaticBisAwardKey(keys[i])
        if rcLog and self:_MaybeWriteAutomaticBisOutcome(rcLog) then
            wrote = wrote + 1
        end
    end
    return wrote
end

-- The rows in causal order, when the current view holds exactly that order.
function LootProfile:_CausalHistory()
    local projection = self._identityProjection
    if projection and not projection.unordered and self:IsIdentityViewCurrent()
        and not SF.LootDerivation.IsStale(self)
    then
        return projection.orderedLogs
    end
    return nil
end

-- Orders only the unprocessed tail. Keys before startIndex were already
-- evaluated and must stay put. Called once after a new key is appended,
-- using the same timestamp, author, counter, and id order as Identity.CompareLogs.
function LootProfile:_OrderUnprocessedAutomaticBisAwardKeys(keys, startIndex, byHistory)
    local n = type(keys) == "table" and #keys or 0
    startIndex = tonumber(startIndex) or 1
    if startIndex < 1 or startIndex >= n then
        return
    end
    local identity = SF.LootHelperIdentity
    local compare = identity and identity.CompareLogs
    if type(compare) ~= "function" then
        return
    end
    local tail = {}
    for i = startIndex, n do
        tail[#tail + 1] = keys[i]
    end
    local profile = self
    -- A job that has written nothing yet follows the order replay gives history.
    local position = {}
    local ordered = byHistory and self:_CausalHistory() or nil
    if ordered then
        local rcType = SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL
        for i = 1, #ordered do
            local log = ordered[i]
            local eventType = log.GetEventType and log:GetEventType() or log._eventType
            local data = log.GetEventData and log:GetEventData() or log._data
            local awardKey = eventType == rcType and type(data) == "table" and data.awardKey or nil
            if awardKey and not position[awardKey] then
                position[awardKey] = i
            end
        end
    end
    table.sort(tail, function(a, b)
        if position[a] and position[b] then
            return position[a] < position[b]
        end
        return compare(
            profile:_RCLogForAutomaticBisAwardKey(a),
            profile:_RCLogForAutomaticBisAwardKey(b)
        )
    end)
    for i = 1, #tail do
        keys[startIndex + i - 1] = tail[i]
    end
end

-- Writes at most one batch per call, and ends the batch early once it has used
-- its time budget. A larger backlog continues on a short timer so session start
-- does not walk and broadcast every historical award on the UI thread. Without
-- a timer the rest of the backlog still finishes in this call, bounded by the
-- key list.
LootProfile.AUTO_BIS_BACKFILL_BATCH = 25
LootProfile.AUTO_BIS_BACKFILL_BUDGET_MS = 2
-- Above this many awards, existing outcomes are indexed once.
LootProfile.AUTO_BIS_UNINDEXED_MAX = 5
-- Above this many rows, the scan for undecided awards runs over several frames.
LootProfile.AUTO_BIS_SLICE_ROWS = 500
-- Above this many rows, sync summaries are computed ahead of use.
LootProfile.SUMMARY_SLICE_ROWS = 500

function LootProfile:_ResumeAutomaticBisBackfillWhenCurrent()
    SF.LootDerivation.WhenCurrent(self, "bisbackfill", function(profile)
        if not profile._autoBisBackfill then
            return
        end
        if profile:_AutomaticBisBackfillCanYield() then
            profile:_ArmAutomaticBisBackfill()
        else
            profile:_PumpAutomaticBisBackfill()
        end
    end)
end

function LootProfile:_AutomaticBisBackfillCanYield()
    return C_Timer ~= nil and type(C_Timer.NewTimer) == "function"
end

function LootProfile:_ArmAutomaticBisBackfill()
    if self._autoBisBackfillArmed or not self._autoBisBackfill then
        return
    end
    if not self:_AutomaticBisBackfillCanYield() then
        return
    end
    self._autoBisBackfillArmed = true
    local Sync = SF.LootHelperSync
    local function step()
        self._autoBisBackfillArmed = false
        if self._autoBisBackfill then
            self:_PumpAutomaticBisBackfill()
        end
    end
    if Sync and Sync.RunAfter then
        Sync:RunAfter(0.05, step)
    else
        self._autoBisBackfillArmed = false
    end
end

function LootProfile:_PumpAutomaticBisBackfill()
    if self._autoBisBackfillPumping then
        return 0
    end
    self._autoBisBackfillPumping = true
    local wroteNow = 0
    local guard = 0
    while self._autoBisBackfill do
        guard = guard + 1
        if guard > 10000 then
            self._autoBisBackfill = nil
            if SF.Debug then
                SF.Debug:Warn("LootProfile", "Automatic BiS backfill stopped after the batch guard")
            end
            break
        end
        local job = self._autoBisBackfill
        local Sync = SF.LootHelperSync
        local state = Sync and Sync.state
        if not self:IsActiveSessionCoordinator()
            or type(state) ~= "table"
            or state.sessionId ~= job.sessionId
            or (self.GetProfileId and self:GetProfileId()) ~= job.profileId
        then
            self._autoBisBackfill = nil
            break
        end
        -- A repair can open between batches. Do not freeze the next batch
        -- against incomplete history. The deferred drain resumes this job.
        if Sync._AutomaticBisBackfillBlocked and Sync:_AutomaticBisBackfillBlocked() then
            if Sync._ScheduleAutomaticBisBackfill then
                Sync:_ScheduleAutomaticBisBackfill("BackfillPaused")
            end
            break
        end
        -- No award is decided from a view that lacks rows already received.
        -- The job keeps its place and resumes when the view is current.
        if SF.LootDerivation.IsUpdating(self) then
            self:_ResumeAutomaticBisBackfillWhenCurrent()
            break
        end
        local keys = job.keys or {}
        local covered = job.covered or {}
        -- A yielded batch must see outcomes that arrived while this client waited:
        -- each one marks its award as unchecked, so history is read for it.
        -- A delayed award is appended at the end. Order that tail once, then
        -- leave later batches alone until another key is appended.
        if job._awardTailDirty then
            self:_OrderUnprocessedAutomaticBisAwardKeys(keys, job.index, job.index == 1)
            job._awardTailDirty = nil
        end
        job.covered = covered
        local opts = job.opts or {}
        local batch = tonumber(self.AUTO_BIS_BACKFILL_BATCH) or 25
        if batch < 1 then
            batch = 1
        end
        local processed = 0
        local bonusLogs = {}
        local started = self:_AutomaticBisBackfillCanYield() and type(debugprofilestop) == "function"
            and debugprofilestop() or nil
        local budget = tonumber(self.AUTO_BIS_BACKFILL_BUDGET_MS) or 8
        while job.index <= #keys and processed < batch and not SF.LootDerivation.IsUpdating(self) do
            -- Every turn makes progress. A turn with legacy bonus rows keeps its
            -- batch: they are merged once per turn, and each merge replays history.
            if started and processed > 0 and #bonusLogs == 0 and debugprofilestop() - started >= budget then
                break
            end
            local awardKey = keys[job.index]
            job.index = job.index + 1
            processed = processed + 1
            local rcId = self:GetRCAwardLogId(awardKey)
            local rcLog = rcId and self._logById and self._logById[rcId] or nil
            local rcData = rcLog and ((rcLog.GetEventData and rcLog:GetEventData()) or rcLog._data)
            if type(rcData) == "table" and rcData.responseId == "BONUS_ROLL" then
                local built = self:_BuildLegacyBonusRollLog(rcLog)
                if built then
                    bonusLogs[#bonusLogs + 1] = built
                end
            elseif rcLog and not covered[awardKey] then
                local quiet = opts.silent == true or #keys > 1
                local writeOpts = {
                    silent = quiet,
                    covered = (job.indexed and not (job.unchecked and job.unchecked[awardKey])) and covered or nil,
                    skipBroadcast = quiet,
                }
                local ok = self:_MaybeWriteAutomaticBisOutcome(rcLog, writeOpts)
                if ok then
                    covered[awardKey] = true
                    job.wrote = (job.wrote or 0) + 1
                    wroteNow = wroteNow + 1
                end
            end
        end
        if #bonusLogs > 0 then
            self:_InsertLegacyBonusRollLogs(bonusLogs)
        end
        if job.index > #keys then
            self._autoBisBackfill = nil
            break
        end
        if self:_AutomaticBisBackfillCanYield() then
            self:_ArmAutomaticBisBackfill()
            break
        end
    end
    -- Silent batches skip NEW_LOG. Publishing every batch recomputes author
    -- maxima and integrity windows over the whole history. One heartbeat when
    -- the job finishes is enough for peers to request the new counters.
    -- A yielded job only marks the frontier pending.
    local jobRemains = self._autoBisBackfill ~= nil
    if wroteNow > 0 and jobRemains then
        self._autoBisFrontierPending = true
    end
    if not jobRemains and self:IsActiveSessionCoordinator()
        and (wroteNow > 0 or self._autoBisFrontierPending)
    then
        local heartbeatSync = SF.LootHelperSync
        if heartbeatSync and heartbeatSync.BroadcastSessionHeartbeat and SF.LootHelperComm then
            heartbeatSync:BroadcastSessionHeartbeat()
        end
        self._autoBisFrontierPending = nil
    elseif not jobRemains then
        self._autoBisFrontierPending = nil
    end
    self._autoBisBackfillPumping = false
    return wroteNow
end

function LootProfile:_AutomaticBisBackfillJobIsCurrent()
    local job = self._autoBisBackfill
    if type(job) ~= "table" then
        return false
    end
    local Sync = SF.LootHelperSync
    local state = Sync and Sync.state
    if not self:IsActiveSessionCoordinator() or type(state) ~= "table" then
        return false
    end
    if state.sessionId ~= job.sessionId then
        return false
    end
    local profileId = self.GetProfileId and self:GetProfileId() or nil
    return profileId == job.profileId
end

function LootProfile:_ClearStaleAutomaticBisBackfill()
    if not self._autoBisBackfill or self:_AutomaticBisBackfillJobIsCurrent() then
        return false
    end
    self:ClearTransientAutomaticBisBackfill()
    return true
end

function LootProfile:ReconcileInsertedRCAwards(awardKeys, opts)
    if self._writingAutoBis or self._autoBisBackfillPumping or type(awardKeys) ~= "table" then
        return 0
    end
    if not self:IsActiveSessionCoordinator() then
        return 0
    end
    self:_ClearStaleAutomaticBisBackfill()
    if self._autoBisBackfill then
        local job = self._autoBisBackfill
        local seen = {}
        job.keys = job.keys or {}
        job.unchecked = job.unchecked or {}
        -- Only keys still to run count: one already passed may have no outcome,
        -- and history is checked again before writing.
        for i = job.index, #job.keys do
            seen[job.keys[i]] = true
        end
        for i = 1, #awardKeys do
            local awardKey = awardKeys[i]
            if type(awardKey) == "string" and not seen[awardKey] then
                job.keys[#job.keys + 1] = awardKey
                job.unchecked[awardKey] = true
                seen[awardKey] = true
                job._awardTailDirty = true
            end
        end
        return self:_PumpAutomaticBisBackfill()
    end
    opts = type(opts) == "table" and opts or {}
    if not opts.scanned and self:_HoldAwardsForAutomaticBisScan(awardKeys) then
        return 0
    end
    -- With a complete index of existing outcomes, a key is checked by lookup.
    -- A few awards are cheaper to check one at a time than indexing history.
    local covered = opts.covered
    local indexed = type(covered) == "table"
    if not indexed and #awardKeys > self.AUTO_BIS_UNINDEXED_MAX then
        covered = self:_IndexSourceConsistentBisOutcomes()
        indexed = true
    end
    local Sync = SF.LootHelperSync
    self._autoBisBackfill = {
        keys = awardKeys,
        covered = covered or {},
        indexed = indexed,
        -- Keys the index cannot answer for; each is checked against history.
        unchecked = opts.unchecked or {},
        opts = opts,
        index = 1,
        wrote = 0,
        -- Keys from the scan arrive already ordered.
        _awardTailDirty = not opts.scanned and #awardKeys > 1 or nil,
        sessionId = Sync and Sync.state and Sync.state.sessionId,
        profileId = self.GetProfileId and self:GetProfileId() or nil,
    }
    return self:_PumpAutomaticBisBackfill()
end

-- Awards that arrived after a backfill batch started are not in that job yet.
-- One pass appends them before the next pump. Covered awards stay out.
function LootProfile:_AppendMissingAwardsToAutomaticBisBackfill(scanned)
    local job = self._autoBisBackfill
    if not job then
        return
    end
    job.keys = job.keys or {}
    job.covered = job.covered or {}
    job.unchecked = job.unchecked or {}
    local seen = {}
    for i = 1, #job.keys do
        seen[job.keys[i]] = true
    end
    local types = SF.LootLogEventTypes or {}
    -- A job without a full index takes the caller's scan as its index.
    local covered = job.indexed and job.covered or scanned or self:_IndexSourceConsistentBisOutcomes()
    local logs = self._lootLogs or {}
    for i = 1, #logs do
        local log = logs[i]
        local eventType = log.GetEventType and log:GetEventType() or log._eventType
        local data = log.GetEventData and log:GetEventData() or log._data
        local awardKey = type(data) == "table" and data.awardKey or nil
        local isLegacyBonus = eventType == types.RC_LOOT_COUNCIL and type(data) == "table" and data.responseId == "BONUS_ROLL"
        if eventType == types.RC_LOOT_COUNCIL and type(awardKey) == "string" and not seen[awardKey]
            and (isLegacyBonus or not covered[awardKey]) then
            seen[awardKey] = true
            job.keys[#job.keys + 1] = awardKey
            job.unchecked[awardKey] = true
            job._awardTailDirty = true
        end
    end
    if not job.indexed then
        for awardKey, present in pairs(covered) do
            if present then
                job.covered[awardKey] = true
            end
        end
        job.indexed = true
    end
end

-- An outcome that reaches history during a backfill, or during the scan that will
-- create one, answers for its award. One that does not match its award here is
-- checked against history instead.
function LootProfile:_NoteRowForAutomaticBisBackfill(log)
    local job, scan = self._autoBisBackfill, self._autoBisScan
    -- A row replaced again within the same batch no longer answers for anything.
    if (not job and not scan) or (self._logById and self._logById[log:GetID()] ~= log) then
        return
    end
    local eventType = log.GetEventType and log:GetEventType() or log._eventType
    local data = log.GetEventData and log:GetEventData() or log._data
    if eventType ~= (SF.LootLogEventTypes and SF.LootLogEventTypes.BIS_OUTCOME)
        or type(data) ~= "table" or type(data.awardKey) ~= "string"
    then
        return
    end
    local Bis = SF.LootHelperBis
    local rcLog = self:_RCLogForAutomaticBisAwardKey(data.awardKey)
    local set = rcLog and Bis and Bis.IsOutcomeSourceConsistent and Bis.IsOutcomeSourceConsistent(data, rcLog)
        and "covered" or "unchecked"
    if job then
        job[set] = job[set] or {}
        job[set][data.awardKey] = true
    end
    if scan then
        scan[set] = scan[set] or {}
        scan[set][data.awardKey] = true
    end
end

-- One indexed pass when this client becomes the session coordinator. Awards
-- that already have a source-consistent outcome are skipped. The pass is
-- silent and does not broadcast one sync message per historical award.
function LootProfile:ReconcileMissingAutomaticBisOutcomes()
    if self._writingAutoBis or self._autoBisBackfillPumping or not self:IsActiveSessionCoordinator() then
        return 0
    end
    self:_ClearStaleAutomaticBisBackfill()
    if self._autoBisBackfill and self._autoBisBackfill.indexed then
        self._autoBisScan = nil
        self:_AppendMissingAwardsToAutomaticBisBackfill()
        return self:_PumpAutomaticBisBackfill()
    end
    local Jobs = SF.LootJobs
    local logs = self._lootLogs or {}
    if not (Jobs and Jobs.CanSlice() and not Jobs.InJob() and #logs > self.AUTO_BIS_SLICE_ROWS) then
        self._autoBisScan = nil
        return self:_StartMissingAutomaticBisBackfill(self:_ScanMissingAutomaticBisOutcomes(logs))
    end
    local key = "bisscan:" .. tostring(self._profileId)
    -- Only the scan that still holds the record counts; a replaced or cleared one
    -- is discarded when it finishes.
    if self._autoBisScan and self._autoBisScan.posted and Jobs.HasJob(key) then
        return 0
    end
    local Sync = SF.LootHelperSync
    local sessionId = Sync and Sync.state and Sync.state.sessionId
    -- Live awards wait behind the scan from now on.
    local pending = { sessionId = sessionId, keys = {}, seen = {}, posted = true }
    self._autoBisScan = pending
    local function release()
        if self._autoBisScan == pending then
            self._autoBisScan = nil
        end
    end
    Jobs.Post(key, function()
        -- Rows that arrive during the scan are handled as they are merged.
        local rows = {}
        local stored = self._lootLogs or {}
        for i = 1, #stored do
            rows[i] = stored[i]
        end
        return self:_ScanMissingAutomaticBisOutcomes(rows)
    end, function(scan)
        -- A later reconcile or a session end replaces the record; what this scan
        -- read is then out of date.
        local current = self._autoBisScan == pending
        release()
        if current and self:IsActiveSessionCoordinator()
            and Sync and Sync.state and Sync.state.sessionId == sessionId
        then
            if pending.superseded then
                -- A row the copy was read from was replaced: read history again.
                self:ReconcileMissingAutomaticBisOutcomes()
                return
            end
            -- Outcomes that arrived during the scan outrank what its copy showed.
            for awardKey in pairs(pending.covered or {}) do
                scan.covered[awardKey] = true
            end
            scan.unchecked = pending.unchecked
            local queued = {}
            for i = 1, #scan.keys do
                queued[scan.keys[i]] = true
            end
            for i = 1, #pending.keys do
                local awardKey = pending.keys[i]
                if not queued[awardKey] and not scan.covered[awardKey] then
                    scan.keys[#scan.keys + 1] = awardKey
                end
            end
            self:_StartMissingAutomaticBisBackfill(scan)
        end
    end, release, { background = true })
    return 0
end

-- @return table { covered, keys }
function LootProfile:_ScanMissingAutomaticBisOutcomes(logs)
    local types = SF.LootLogEventTypes or {}
    local covered = self:_IndexSourceConsistentBisOutcomes(logs)
    local keys = {}
    local queued = {}
    for i = 1, #logs do
        if lane.running then lane.Step() end
        local log = logs[i]
        local eventType = log.GetEventType and log:GetEventType() or log._eventType
        local data = log.GetEventData and log:GetEventData() or log._data
        local awardKey = type(data) == "table" and data.awardKey or nil
        local isLegacyBonus = eventType == types.RC_LOOT_COUNCIL and type(data) == "table" and data.responseId == "BONUS_ROLL"
        if eventType == types.RC_LOOT_COUNCIL and type(awardKey) == "string" and not queued[awardKey]
            and (isLegacyBonus or not covered[awardKey]) then
            queued[awardKey] = true
            keys[#keys + 1] = awardKey
        end
    end
    return { covered = covered, keys = keys }
end

function LootProfile:_StartMissingAutomaticBisBackfill(scan)
    local covered, keys = scan.covered, scan.keys
    if self._autoBisBackfill then
        self:_AppendMissingAwardsToAutomaticBisBackfill(covered)
        local job = self._autoBisBackfill
        for awardKey in pairs(scan.unchecked or {}) do
            job.unchecked[awardKey] = true
        end
        return self:_PumpAutomaticBisBackfill()
    end
    -- Causal order only matters between two or more awards, and usually there
    -- are none. The current view already holds it, so no extra sort runs.
    if #keys > 1 then
        local ordered = self:_CausalHistory()
        if not ordered then
            SF.LootDerivation.MarkStale(self)
            ordered = self:_CausalHistory()
        end
        if not ordered then
            local Sync = SF.LootHelperSync
            self._autoBisScan = { sessionId = Sync and Sync.state and Sync.state.sessionId, keys = {}, seen = {} }
            SF.LootDerivation.Request(self, { onPublished = function(profile)
                profile:ReconcileMissingAutomaticBisOutcomes()
            end })
            return 0
        end
        local wanted = {}
        for i = 1, #keys do
            wanted[keys[i]] = true
        end
        local types = SF.LootLogEventTypes or {}
        local sorted = {}
        for i = 1, #ordered do
            local log = ordered[i]
            local eventType = log.GetEventType and log:GetEventType() or log._eventType
            local data = log.GetEventData and log:GetEventData() or log._data
            local awardKey = type(data) == "table" and data.awardKey or nil
            if eventType == types.RC_LOOT_COUNCIL and awardKey and wanted[awardKey] then
                wanted[awardKey] = nil
                sorted[#sorted + 1] = awardKey
            end
        end
        keys = sorted
    end
    return self:ReconcileInsertedRCAwards(keys,
        { silent = true, covered = covered, unchecked = scan.unchecked, scanned = true })
end

function LootProfile:ApplyRCAutoBisOutcome(rcLog, canonical, opts)
    if type(rcLog) ~= "table" or type(canonical) ~= "table" then
        return false, "invalid_award"
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "not_admin"
    end
    if not self:MayWriteAutomaticBisOutcome(canonical.awardKey) then
        return false, "not_coordinator"
    end
    local Bis = SF.LootHelperBis
    if not (Bis and Bis.DecideAutomaticOutcome) then
        return false, "unavailable"
    end
    local awardKey = canonical.awardKey
    local covered = opts and opts.covered
    if type(covered) == "table" then
        if covered[awardKey] then
            return false, "outcome_exists"
        end
    elseif self:HasSourceConsistentBisOutcome(awardKey) then
        return false, "outcome_exists"
    end
    local awardMember = canonical.winner
    local response = canonical.response
    local evaluation = self:EvaluateRCBisConflict({
        memberId = awardMember,
        itemLink = canonical.itemLink,
        itemString = canonical.itemString,
        response = response,
        responseId = canonical.responseId,
        typeCode = canonical.typeCode,
        isAwardReason = canonical.isAwardReason,
    })
    if not evaluation then
        return false, "unavailable"
    end
    local decided = evaluation.decided
    local classif = evaluation.classif
    local eventType = SF.LootLogEventTypes.BIS_OUTCOME
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.sourceLogId = awardKey
    eventData.awardKey = awardKey
    eventData.awardMember = awardMember
    eventData.qualified = decided.qualified
    eventData.outcome = decided.outcome
    eventData.assignedSlots = decided.assignedSlots or {}
    if decided.outcome == Bis.OUTCOME.ASSIGNED then
        eventData.slotBinding = decided.slotBinding
        eventData.assignmentScopeMembers = decided.assignmentScopeMembers
    end
    eventData.specIdUsed = decided.specIdUsed
    eventData.unresolvedReason = decided.unresolvedReason
    eventData.response = response
    eventData.responseId = canonical.responseId
    eventData.isAwardReason = canonical.isAwardReason and true or false
    eventData.typeCode = canonical.typeCode
    eventData.itemLink = canonical.itemLink
    eventData.itemString = canonical.itemString
    if decided.frozen then
        eventData.equipLoc = decided.frozen.equipLoc
        eventData.itemClass = decided.frozen.itemClass
        eventData.itemSubClass = decided.frozen.itemSubClass
        eventData.itemFamily = classif and classif.family
        eventData.isTwoHand = decided.frozen.isTwoHand
    end
    local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
    if not logEntry then
        return false, "create_failed"
    end
    local insertOpts = nil
    if opts and (opts.skipBroadcast or opts.silent) then
        insertOpts = { skipBroadcast = true }
    end
    local inserted = self:AddLootLog(logEntry, insertOpts)
    if not inserted then
        return false, "duplicate"
    end
    if not (opts and opts.silent) and (decided.outcome == Bis.OUTCOME.OVERFLOW or decided.outcome == Bis.OUTCOME.UNRESOLVED) then
        WarnLiveBisConflict(self, awardKey, string.format(
            "BiS tracking for %s awarded to %s: %s.",
            tostring(canonical.itemLink or "[item]"),
            tostring(awardMember),
            decided.outcome == Bis.OUTCOME.OVERFLOW and "opportunity already consumed" or "could not classify safely"
        ))
    end
    return true, nil
end

function LootProfile:SetMemberSpec(memberId, specId, opts)
    opts = opts or {}
    memberId = NormalizeMemberId(memberId)
    specId = tonumber(specId)
    if type(memberId) ~= "string" or memberId == "" then
        return false, "Select a character."
    end
    if not specId or specId < 1 or specId ~= math.floor(specId) then
        return false, "Select a specialization."
    end
    if not self:getMemberByID(memberId) then
        return false, "That character is not a member of this profile."
    end
    local member = self:getMemberByID(memberId)
    local classToken = member and member.GetClass and member:GetClass()
    if type(classToken) ~= "string" or classToken == "" then
        return false, "That character's class is unknown."
    end
    local SpecWeapons = SF.LootHelperBis and SF.LootHelperBis.SpecWeapons
    if not (SpecWeapons and SpecWeapons.IsKnownSpec and SpecWeapons.IsKnownSpec(specId)) then
        return false, "Select a supported Retail specialization."
    end
    if not SpecWeapons.IsSpecValidForClass(specId, classToken) then
        return false, "That specialization does not belong to this character's class."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change specialization."
    end
    local eventType = SF.LootLogEventTypes.SPEC_CHANGE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.member = memberId
    eventData.specId = specId
    eventData.class = classToken
    if SpecWeapons.SpecName then
        eventData.specName = SpecWeapons.SpecName(specId)
    end
    local logEntry = SF.LootLog.new(eventType, eventData, {
        profile = self,
        skipPermission = opts.skipPermission,
    })
    if not logEntry then
        return false, "Failed to record specialization."
    end
    local inserted = self:AddLootLog(logEntry, {
        skipPermission = opts.skipPermission,
        skipBroadcast = opts.skipBroadcast,
    })
    if not inserted then
        return false, "Failed to record specialization."
    end
    return true, nil
end

function LootProfile:AddManualAward(memberId, itemLink, opts)
    opts = opts or {}
    memberId = NormalizeMemberId(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        return false, "Select a character."
    end
    if not self:getMemberByID(memberId) then
        return false, "That character is not a member of this profile."
    end
    if type(itemLink) ~= "string" or itemLink == "" then
        return false, "Enter an item ID or item link."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to add loot."
    end
    local canonicalLink, itemString, itemId, normalizeErr
    if SF.LootHelperBis and SF.LootHelperBis.NormalizeAwardItemInput then
        canonicalLink, itemString, itemId, normalizeErr = SF.LootHelperBis.NormalizeAwardItemInput(itemLink)
        if not canonicalLink then
            return false, normalizeErr or "Enter a valid item ID or item link."
        end
    else
        canonicalLink = itemLink
        itemString = (SF.LootLog and SF.LootLog.ExtractItemString and SF.LootLog.ExtractItemString(itemLink)) or itemLink
        itemId = tonumber(itemString and itemString:match("item:(%d+)"))
    end
    local eventType = SF.LootLogEventTypes.MANUAL_AWARD
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.member = memberId
    eventData.itemLink = canonicalLink
    eventData.itemString = itemString
    if itemId then
        eventData.itemId = itemId
    end
    local logEntry = SF.LootLog.new(eventType, eventData, {
        profile = self,
        skipPermission = opts.skipPermission,
    })
    if not logEntry then
        return false, "Failed to add loot."
    end
    local inserted = self:AddLootLog(logEntry, {
        skipPermission = opts.skipPermission,
        skipBroadcast = opts.skipBroadcast,
    })
    if not inserted then
        return false, "Failed to add loot."
    end
    return true, nil
end

function LootProfile:ReverseManualAward(manualAwardId, opts)
    opts = opts or {}
    if type(manualAwardId) ~= "string" or manualAwardId == "" then
        return false, "Select loot to reverse."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to reverse loot."
    end
    local eventType = SF.LootLogEventTypes.MANUAL_AWARD_REVERSE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.sourceLogId = manualAwardId
    local logEntry = SF.LootLog.new(eventType, eventData, {
        profile = self,
        skipPermission = opts.skipPermission,
    })
    if not logEntry then
        return false, "Failed to reverse loot."
    end
    local inserted = self:AddLootLog(logEntry, {
        skipPermission = opts.skipPermission,
        skipBroadcast = opts.skipBroadcast,
    })
    if not inserted then
        return false, "Failed to reverse loot."
    end
    return true, nil
end

local function SortedIdentityMembers(profile, memberId)
    local members = profile:GetIdentityMembers(memberId)
    table.sort(members)
    return members
end

function LootProfile:ApplyBisOverride(action, opts)
    opts = opts or {}
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to change Gear Override."
    end
    local actions = SF.LootLogBisOverrideActions or {}
    if action ~= actions.ASSIGN and action ~= actions.CLEAR
        and action ~= actions.REPLACE and action ~= actions.ASSOCIATE_LEGACY then
        return false, "Invalid Gear Override action."
    end
    if SF.LootDerivation.IsUpdating(self) then
        return false, GearUpdatingText()
    end
    local eventType = SF.LootLogEventTypes.BIS_OVERRIDE
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.action = action
    if type(opts.viewMember) == "string" and opts.viewMember ~= "" then
        eventData.viewMember = NormalizeMemberId(opts.viewMember)
    end
    if action == actions.CLEAR or action == actions.REPLACE then
        if type(opts.targetAssignmentId) ~= "string" or opts.targetAssignmentId == "" then
            return false, "Select an assignment to change."
        end
        eventData.targetAssignmentId = opts.targetAssignmentId
    end
    if action == actions.ASSIGN or action == actions.REPLACE or action == actions.ASSOCIATE_LEGACY then
        local ref = opts.awardRef
        if type(ref) ~= "table" or (ref.kind ~= "RC" and ref.kind ~= "MANUAL")
            or type(ref.id) ~= "string" or ref.id == "" then
            return false, "Select loot to assign."
        end
        eventData.awardRef = { kind = ref.kind, id = ref.id }
        eventData.sourceLogId = ref.id
        local result = self:GetIdentityProjection()
        local state = result and result.bis and result.bis.state
        local key = SF.LootHelperBis and SF.LootHelperBis.AwardRefKey and SF.LootHelperBis.AwardRefKey(ref.kind, ref.id)
        local award = state and key and state.awards and state.awards[key]
        if not award then
            return false, "That loot is not in the award pool."
        end
        if award.reversed or (state.reversedManual and ref.kind == "MANUAL" and state.reversedManual[ref.id]) then
            return false, "That loot was reversed."
        end
        local activeId = state.activeByAward and state.activeByAward[key]
        if action == actions.ASSIGN and activeId then
            return false, "That loot is already assigned."
        end
        if action == actions.REPLACE then
            local existing = state.assignments and state.assignments[opts.targetAssignmentId]
            if not existing or existing.active ~= true then
                return false, "Select an active assignment to replace."
            end
            local movingSame = key == (SF.LootHelperBis.AwardRefKey(existing.awardRef.kind, existing.awardRef.id))
            if activeId and not movingSame then
                return false, "That loot is already assigned."
            end
        end
        if action == actions.ASSOCIATE_LEGACY then
            if activeId then
                return false, "That loot is already assigned."
            end
        end
    end
    if action == actions.ASSIGN or action == actions.REPLACE then
        eventData.assignedSlots = opts.assignedSlots
        eventData.slotBinding = opts.slotBinding
        local ownerMember
        local award
        local result = self:GetIdentityProjection()
        local state = result and result.bis and result.bis.state
        if state and state.awards then
            local key = SF.LootHelperBis.AwardRefKey(opts.awardRef.kind, opts.awardRef.id)
            award = key and state.awards[key]
            ownerMember = award and award.member
        end
        eventData.assignmentScopeMembers = opts.assignmentScopeMembers
            or SortedIdentityMembers(self, ownerMember or opts.viewMember)
        if type(eventData.assignedSlots) ~= "table" or not SF.LootHelperBis then
            return false, "Select a compatible equipment slot."
        end
        local specId
        local owner = ownerMember and self:getMemberByID(ownerMember)
        if owner and owner.GetSpecId then
            specId = owner:GetSpecId()
        end
        local resolved, resolveErr, forcedAssign
        if SF.LootHelperBis.ResolveGearOverrideSlots then
            resolved, resolveErr, forcedAssign = SF.LootHelperBis.ResolveGearOverrideSlots(
                eventData.assignedSlots,
                award and (award.itemLink or award.itemString),
                specId
            )
        elseif SF.LootHelperBis.ResolveOverrideSlots then
            resolved, resolveErr = SF.LootHelperBis.ResolveOverrideSlots(
                eventData.assignedSlots,
                award and (award.itemLink or award.itemString),
                specId
            )
        else
            resolved = eventData.assignedSlots
        end
        if not resolved then
            if resolveErr == "MISSING_SPEC" then
                return false, "Set the award owner's specialization before assigning a weapon."
            end
            if resolveErr == "UNKNOWN_COMPAT" then
                return false, "That item cannot be assigned to the selected slot for this specialization."
            end
            if resolveErr == "INCOMPATIBLE_SLOT" or resolveErr == "INVALID_SLOTS" then
                return false, "That item does not fit the selected equipment slot."
            end
            return false, "That item cannot be assigned to the selected slot."
        end
        eventData.assignedSlots = resolved
        local ownerId = ownerMember or opts.viewMember
        local board = self:GetIdentityBisSlots(ownerId)
        -- #278 occupancy is independent of BiS overlay. Replay rejects ASSIGN
        -- and REPLACE via SlotOccupied even when the displayed cell is the
        -- assignment being replaced.
        local armor = self:GetIdentityArmor(ownerId)
        for i = 1, #resolved do
            local slot = resolved[i]
            local cell = board and board[slot]
            if cell and cell.state and cell.state ~= "AVAILABLE" then
                local replacingSelf = action == actions.REPLACE
                    and opts.targetAssignmentId
                    and cell.assignmentId == opts.targetAssignmentId
                if not replacingSelf then
                    return false, "That equipment slot is already occupied."
                end
            end
            if armor and armor[slot] then
                return false, "That equipment slot already has a recorded equipment use."
            end
        end
        if forcedAssign then
            eventData.forced = true
            if SF.Debug then
                SF.Debug:Info(
                    "LootProfile",
                    "Gear Override force-assign %s:%s",
                    tostring(opts.awardRef and opts.awardRef.kind),
                    tostring(opts.awardRef and opts.awardRef.id)
                )
            end
        end
    end
    if action == actions.ASSOCIATE_LEGACY then
        if type(opts.legacyOriginLogId) ~= "string" or opts.legacyOriginLogId == "" then
            return false, "Select a legacy opportunity."
        end
        local result = self:GetIdentityProjection()
        local state = result and result.bis and result.bis.state
        local ownerMember
        local award
        if state and state.awards and opts.awardRef then
            local key = SF.LootHelperBis and SF.LootHelperBis.AwardRefKey
                and SF.LootHelperBis.AwardRefKey(opts.awardRef.kind, opts.awardRef.id)
            award = key and state.awards[key]
            ownerMember = award and award.member
        end
        local origins = self:GetIdentityLegacyOrigins(ownerMember or opts.viewMember)
        local rec
        for i = 1, #origins do
            if origins[i].originLogId == opts.legacyOriginLogId then
                rec = origins[i]
                break
            end
        end
        if not rec then
            return false, "That legacy opportunity is not active."
        end
        if rec.isOverflow then
            return false, "Overflow origins cannot be associated as a displayed opportunity."
        end
        if state and state.associationByOrigin and state.associationByOrigin[opts.legacyOriginLogId] then
            return false, "That legacy opportunity is already associated."
        end
        eventData.legacyOriginLogId = opts.legacyOriginLogId
        eventData.sourceLogIds = { opts.legacyOriginLogId }
        eventData.assignmentScopeMembers = opts.assignmentScopeMembers
            or SortedIdentityMembers(self, ownerMember or opts.viewMember)
        local originSlot = (type(rec.displayedSlot) == "string" and rec.displayedSlot ~= "") and rec.displayedSlot or rec.slot
        local assigned = opts.assignedSlots
        if type(assigned) ~= "table" or #assigned == 0 then
            assigned = originSlot and { originSlot } or nil
        elseif originSlot and (#assigned ~= 1 or assigned[1] ~= originSlot) then
            return false, "That loot does not match the displayed legacy opportunity."
        end
        if not assigned then
            return false, "That legacy opportunity has no equipment slot."
        end
        local specId
        local owner = ownerMember and self:getMemberByID(ownerMember)
        if owner and owner.GetSpecId then
            specId = owner:GetSpecId()
        end
        local resolved, resolveErr, forcedAssign
        if SF.LootHelperBis and SF.LootHelperBis.ResolveGearOverrideSlots then
            resolved, resolveErr, forcedAssign = SF.LootHelperBis.ResolveGearOverrideSlots(
                assigned,
                award and (award.itemLink or award.itemString),
                specId
            )
        elseif SF.LootHelperBis and SF.LootHelperBis.ResolveOverrideSlots then
            resolved, resolveErr = SF.LootHelperBis.ResolveOverrideSlots(
                assigned,
                award and (award.itemLink or award.itemString),
                specId
            )
        else
            resolved = assigned
        end
        if not resolved then
            return false, resolveErr == "UNKNOWN_COMPAT"
                and "That item cannot be assigned to the selected slot for this specialization."
                or "That item does not fit the selected legacy opportunity."
        end
        eventData.assignedSlots = resolved
        if forcedAssign then
            eventData.forced = true
            if SF.Debug then
                SF.Debug:Info("LootProfile", "Gear Override force-associate %s:%s", tostring(opts.awardRef and opts.awardRef.kind), tostring(opts.awardRef and opts.awardRef.id))
            end
        end
        eventData.slotBinding = opts.slotBinding or (SF.LootLogBisBindings and SF.LootLogBisBindings.BOUND) or "BOUND"
        local board = self:GetIdentityBisSlots(ownerMember or opts.viewMember)
        local originDisplayed = originSlot
        for i = 1, #resolved do
            local cell = board and board[resolved[i]]
            if cell and cell.state and cell.state ~= "AVAILABLE" then
                local originCell = resolved[i] == originDisplayed and cell.state == "LEGACY_UNKNOWN"
                if not originCell then
                    return false, "That equipment slot is already occupied."
                end
            end
        end
    end
    local logEntry = SF.LootLog.new(eventType, eventData, {
        profile = self,
        skipPermission = opts.skipPermission,
    })
    if not logEntry then
        return false, "Gear Override was rejected."
    end
    local inserted = self:AddLootLog(logEntry, {
        skipPermission = opts.skipPermission,
        skipBroadcast = opts.skipBroadcast,
    })
    if not inserted then
        return false, "Failed to record Gear Override."
    end
    return true, nil
end

-- Function Get list of admin member IDs
-- @return table adminMemberIds List of "Name-Realm" strings
function LootProfile:getAdminMemberIds()
    return CopyArray(self._adminUsers or {})
end

-- Function Get list of all member IDs
-- @return table memberIds List of "Name-Realm" strings
function LootProfile:getMemberIds()
    local out = {}
    for _, m in ipairs(self._members or {}) do
        local id = m.GetFullIdentifier and m:GetFullIdentifier() or m.identifier
        if type(id) == "string" and id ~= "" then
            table.insert(out, id)
        end
    end
    table.sort(out)
    return out
end

function LootProfile:GetMemberIds()
	if self.getMemberIds then
		return self:getMemberIds()
	end
	return {}
end

-- Function Get member by their ID
-- @param string id "Name-Realm" of member
-- @return LootProfileMember|nil member Instance or nil if not found
function LootProfile:getMemberByID(id)
    if type(id) ~= "string" or id == "" then return nil end
    id = NormalizeMemberId(id)

    for _, m in ipairs(self._members or {}) do
        local mid = m.GetFullIdentifier and m:GetFullIdentifier() or m.identifier
        if type(mid) == "string" and mid ~= "" and SameMember(id, mid) then
            return m
        end
    end
    return nil
end

-- Every member id with the member getMemberByID would return for it, in
-- getMemberIds order. One pass over _members instead of a scan per id.
-- @return table entries List of { id = "Name-Realm", member = LootProfileMember }
function LootProfile:getMemberEntries()
    -- Same equivalence as SameMember: normalized, case-insensitive names.
    local nameUtil = SF.NameUtil
    local normalize = nameUtil and nameUtil.SamePlayer and nameUtil.NormalizeNameRealm
    local function Key(id)
        if not normalize then return id end
        local normalized = normalize(id)
        return normalized and normalized:lower() or nil
    end

    local firstByKey = {}
    for _, m in ipairs(self._members or {}) do
        local mid = m.GetFullIdentifier and m:GetFullIdentifier() or m.identifier
        if type(mid) == "string" and mid ~= "" then
            local key = Key(mid)
            if key and not firstByKey[key] then
                firstByKey[key] = m
            end
        end
    end

    local entries = {}
    for _, id in ipairs(self:getMemberIds()) do
        local key = Key(NormalizeMemberId(id))
        entries[#entries + 1] = { id = id, member = key and firstByKey[key] or nil }
    end
    return entries
end

-- Alias for capitalized method name used by some callers
function LootProfile:GetMemberByID(id)
    if self.getMemberByID then
        return self:getMemberByID(id)
    end
    return nil
end

-- ========================================================================
-- Setter Methods
-- ========================================================================

-- Function to set this profile as active or inactive
-- @param boolean isActive
-- @return nil
function LootProfile:SetActive(isActive)
    self._activeProfile = isActive
end

-- Function to set a new profile name
-- @param string newName New human-readable name for this profile
-- @return nil
function LootProfile:SetProfileName(newName)
    if type(newName) == "string" and newName ~= "" then
        local oldName = self._profileName
        self._profileName = newName
        
        -- Create log entry for profile name change
        if SF.LootLog and oldName and oldName ~= newName then
            local eventType = SF.LootLogEventTypes.PROFILE_NAME_CHANGE
            local eventData = SF.LootLog.GetEventDataTemplate(eventType)
            eventData.oldName = oldName
            eventData.newName = newName
            
            local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
            if logEntry and self.AddLootLog then
                self:AddLootLog(logEntry)
            end
        end
    else
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to set invalid profile name: %s", tostring(newName))
        end
    end
    self:_NoteSnapshotMutation()
end

-- Function to set a new owner for this profile
-- @param string newOwner "Name-Realm" of new owner
-- @return nil
function LootProfile:SetOwner(newOwner)
    -- Normalize owner name using NameUtil
    local normalized = nil
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        normalized = SF.NameUtil.NormalizeNameRealm(newOwner)
    elseif type(newOwner) == "string" and newOwner:match("^[^%-]+%-[^%-]+$") then
        normalized = newOwner
    end
    
    if normalized then
        self._owner = normalized
    else
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to set invalid owner: %s", tostring(newOwner))
        end
    end
    self:_NoteSnapshotMutation()
end

-- Runtime-only notice latch. Kept off the profile table so it is not saved.
local unsyncedChangeNoted = {}

-- Function Apply admins and member roles from the relationship and admin rows.
-- Only those rows are replayed, so this stays small on a long history.
-- @param controlRows table|nil Derivation.ControlRows of this history, if the caller has them
-- @return nil
function LootProfile:ApplyControlRows(controlRows)
    local Identity = SF.LootHelperIdentity
    local Derivation = SF.LootDerivation
    if not (Identity and Identity.ApplyCanonicalAdmins and Derivation) then
        return
    end
    Identity.ApplyCanonicalAdmins(self, Derivation.Authority(self, controlRows))
end

-- Function Apply role, admin, loot mode and Reward Pot rows in history order,
-- keeping admins already listed. Members named by those rows are added.
-- @return nil
function LootProfile:ApplyRowRoles()
    local Derivation = SF.LootDerivation
    local types = SF.LootLogEventTypes or {}
    local roles = SF.MemberRoles
    local rows = Derivation.ControlRows(self._lootLogs)

    local adminSet = {}
    for _, admin in ipairs(self._adminUsers or {}) do
        local norm = NormalizeMemberId(admin)
        if norm then adminSet[norm] = true end
    end

    local members = {}
    for _, member in ipairs(self._members or {}) do
        local id = NormalizeMemberId((member.GetFullIdentifier and member:GetFullIdentifier()) or member.identifier)
        if id then members[id] = member end
    end
    local added = false
    local function ensureMember(id)
        local norm = NormalizeMemberId(id)
        if not norm then return nil end
        if not members[norm] and SF.Member and SF.Member.new then
            local member = SF.Member.new(norm)
            if member then
                members[norm] = member
                self._members = self._members or {}
                self._members[#self._members + 1] = member
                added = true
            end
        end
        return members[norm]
    end

    local lootMode = self._lootMode
    local startingPot = tonumber(self._rewardPotStartingCopper) or 0
    local deductionType = self._rewardPotDeductionType
    local deductionValue = tonumber(self._rewardPotDeductionValue) or 0

    for i = 1, #rows do
        local log = rows[i]
        local eventType = (log.GetEventType and log:GetEventType()) or log._eventType
        local data = (log.GetEventData and log:GetEventData()) or log._data
        if type(data) == "table" then
            if eventType == types.LOOT_MODE_CHANGE then
                if type(data.newMode) == "string" then
                    lootMode = data.newMode
                end
            elseif eventType == types.REWARD_POT_CONFIG_CHANGE then
                if data.startingPotCopper ~= nil then
                    startingPot = math.max(0, math.floor(tonumber(data.startingPotCopper) or 0))
                end
                if type(data.deductionType) == "string" then
                    deductionType = data.deductionType
                end
                if data.deductionValue ~= nil then
                    deductionValue = math.max(0, tonumber(data.deductionValue) or 0)
                end
            elseif eventType == types.ROLE_CHANGE then
                local member = ensureMember(data.member)
                if member and data.newRole and roles then
                    if data.newRole == roles.ADMIN then
                        adminSet[NormalizeMemberId(data.member)] = true
                    elseif data.newRole == roles.MEMBER then
                        adminSet[NormalizeMemberId(data.member)] = nil
                    end
                end
            elseif eventType == types.ADMIN_ADDED then
                ensureMember(data.member)
                adminSet[NormalizeMemberId(data.member) or data.member] = true
            elseif eventType == types.ADMIN_REMOVED then
                adminSet[NormalizeMemberId(data.member) or data.member] = nil
            elseif eventType == types.MAIN_SWAP then
                ensureMember(data.member)
                ensureMember(data.sourceMember)
            elseif eventType == types.CHARACTER_LINK then
                ensureMember(data.memberA)
                ensureMember(data.memberB)
            elseif eventType == types.CHARACTER_UNLINK then
                ensureMember(data.member)
            end
        end
    end

    if added then
        table.sort(self._members, function(a, b)
            local aid = (a.GetFullIdentifier and a:GetFullIdentifier()) or a.identifier or ""
            local bid = (b.GetFullIdentifier and b:GetFullIdentifier()) or b.identifier or ""
            return aid < bid
        end)
        self._memberById = nil
    end

    self._adminUsers = {}
    for adminId in pairs(adminSet) do
        self._adminUsers[#self._adminUsers + 1] = adminId
    end
    table.sort(self._adminUsers)

    if roles then
        for _, member in ipairs(self._members or {}) do
            local id = NormalizeMemberId((member.GetFullIdentifier and member:GetFullIdentifier()) or member.identifier)
            member.role = (id and adminSet[id]) and roles.ADMIN or roles.MEMBER
        end
    end

    if self._EnsureOwnerIsAdmin then
        self:_EnsureOwnerIsAdmin()
    end
    -- A grant tied to a link that no longer holds does not count. The admin and
    -- relationship replay has the last word.
    if Derivation.InvalidateAuthority then
        Derivation.InvalidateAuthority(self)
        self:ApplyControlRows(rows)
    end

    self._lootMode = lootMode
    self._rewardPotStartingCopper = startingPot
    self._rewardPotDeductionType = deductionType
    self._rewardPotDeductionValue = deductionValue
    if self._EnsureRewardPotConfig then
        self:_EnsureRewardPotConfig()
    end
end

-- Function Account for one newly stored row in the current view, without
-- replaying history. Every inserted row comes through here, whatever its type:
-- any row can change the causal order of the others.
-- @param lootLog table The stored row
-- @param inOrder boolean True when no stored row sorts after it
-- @return boolean True when the view still matches a full replay
function LootProfile:ApplyRowToView(lootLog, inOrder)
    local Identity = SF.LootHelperIdentity
    if not (Identity and Identity.AffectsProjection) then
        return true
    end
    -- False when something already counted causally follows the row, or the
    -- view cannot tell. Only sums and award pool entries still go on top.
    local absorbs = Identity.NoteRowOrder(self, lootLog)
    local eventType = lootLog.GetEventType and lootLog:GetEventType() or lootLog._eventType
    local projection = self._identityProjection
    if not Identity.AffectsProjection(eventType) then
        -- A row replay never reads (a bonus roll, say) is only counted, so it
        -- is not mistaken for a row the view missed.
        if projection then
            projection.unprojected = (tonumber(projection.unprojected) or 0) + 1
        end
        return absorbs
    end
    if not projection then
        return false
    end
    local types = SF.LootLogEventTypes or {}
    if not absorbs then
        inOrder = false
    end
    local applied = false
    if Identity.CanFanOutBalance and Identity.CanFanOutBalance(eventType) then
        -- Balances are sums, so their place in history does not change them.
        applied = Identity.FanOutBalance and Identity.FanOutBalance(self, lootLog) or false
    elseif eventType == types.RAID_CHECK_PRESENCE then
        applied = Identity.FanOutPresence and Identity.FanOutPresence(self, lootLog, inOrder) or false
    elseif Identity.CanFanOutItemAware and Identity.CanFanOutItemAware(eventType)
        -- An award only joins its member's pool, wherever it sorts. Without the
        -- dependency index that would take a scan of history: leave it to replay.
        and (inOrder or ((eventType == types.RC_LOOT_COUNCIL or eventType == types.MANUAL_AWARD)
            and type(self._causalDependents) == "table"))
    then
        applied = Identity.FanOutItemAware and Identity.FanOutItemAware(self, lootLog) or false
    elseif eventType == types.ARMOR_CHANGE and inOrder
        -- A stored row can already be waiting on this one, such as a gear
        -- association that arrived before its origin. Replay applies both.
        and Identity.ItemAwareFanOutSafe and Identity.ItemAwareFanOutSafe(self, lootLog)
    then
        applied = Identity.FanOutArmor and Identity.FanOutArmor(self, lootLog) or false
    end
    -- Sums and presence counts leave the causal order of awards alone.
    if applied and not inOrder and Identity.CanFanOutItemAware and Identity.CanFanOutItemAware(eventType) then
        projection.unordered = true
    end
    if not (applied and absorbs) then
        Identity.MarkViewBehind(self)
        return false
    end
    return true
end

-- True when the index describes the stored rows.
function LootProfile:HasCurrentLogIndex()
    local logs = self._lootLogs or {}
    local n = #logs
    if n == 0 then
        return true
    end
    local last = logs[n]
    local id = last.GetID and last:GetID() or last._id
    return self._logIndex ~= nil and self._logPositionIndex ~= nil and self._logPositionIndex[id] == n
end

-- True when every stored row is counted in the identity view.
function LootProfile:IsIdentityViewCurrent()
    local projection = self._identityProjection
    return projection ~= nil and type(projection.orderedLogs) == "table"
        and #projection.orderedLogs + (tonumber(projection.unprojected) or 0) == #(self._lootLogs or {})
end

-- The view for relationship questions: the current one, or the relationship
-- rows alone while the full view is catching up.
function LootProfile:_IdentityView()
    local projection = self._identityProjection
    local Derivation = SF.LootDerivation
    if not Derivation or (projection and not Derivation.IsStale(self)) then
        return projection
    end
    return Derivation.Authority(self)
end

-- Where a row belongs in an ordered history.
function LootProfile:_InsertionIndex(lootLog)
    local logs = self._lootLogs
    local low, high = 1, #logs + 1
    while low < high do
        local mid = math.floor((low + high) / 2)
        if self:_CompareLogs(lootLog, logs[mid]) then
            high = mid
        else
            low = mid + 1
        end
    end
    return low
end

-- Function to add a loot log entry to this profile
-- @param LootLog lootLog Instance of LootLog to add
-- @return boolean success
function LootProfile:AddLootLog(lootLog, opts)
    opts = opts or {}
    local requireAdmin = opts.skipPermission ~= true
    local ok, err = self:_InsertLog(lootLog, { requireAdmin = requireAdmin })
    if ok then
        -- If Sync is loaded, ask it to broadcast this log.
        -- Sync will no-op unless there is an active session AND the profileId matches.
        -- Callers that already know sync is ineligible (mismatch, unannounced
        -- Yes-path session) pass skipBroadcast so we do not hit the wrong-profile path.
        local data = lootLog and (lootLog.GetEventData and lootLog:GetEventData() or lootLog._data)
        local late = type(data) == "table" and IsLateCapture(self, data.awardKey)
        -- Without a session for this profile there is nothing to send a late
        -- capture to, and a backlog would log one refusal per row.
        local state = SF and SF.LootHelperSync and SF.LootHelperSync.state
        local unsendable = late and not (state and state.active == true and state.profileId == self._profileId)
        if not opts.skipBroadcast
            and not unsendable
            and SF
            and SF.LootHelperSync
            and SF.LootHelperSync.BroadcastNewLog
            and self.GetProfileId
            and lootLog
            and lootLog.ToTable
        then
            local broadcastOk, broadcastErr = SF.LootHelperSync:BroadcastNewLog(self:GetProfileId(), lootLog:ToTable())
            if not broadcastOk then
                local profileId = self.GetProfileId and self:GetProfileId() or ""
                local reason = tostring(broadcastErr or "unknown error")
                -- Editing/recording logs outside an active session is expected.
                -- Do not present that as a synchronization failure to the player.
                -- "missing sessionId" is expected offline only when sync is inactive;
                -- an active session with a missing ID is a genuine sync defect.
                local syncState = SF.LootHelperSync and SF.LootHelperSync.state
                local syncActive = syncState and syncState.active == true
                local expectedOffline = reason == "no active session"
                    or (reason == "missing sessionId" and not syncActive)
                if SF.Debug then
                    SF.Debug:Warn(
                        "LootProfile",
                        "Local change was not broadcast: %s%s",
                        reason,
                        expectedOffline and " (expected offline; no chat warning)" or ""
                    )
                end
                -- A held capture recorded late reaches peers by catch-up.
                if not expectedOffline and not late then
                    unsyncedChangeNoted[profileId] = unsyncedChangeNoted[profileId] or false
                    if not unsyncedChangeNoted[profileId] and SF.PrintWarning then
                        unsyncedChangeNoted[profileId] = true
                        SF:PrintWarning("Change saved locally, but it could not be synchronized to the raid.")
                    end
                end
            elseif self.GetProfileId then
                unsyncedChangeNoted[self:GetProfileId() or ""] = nil
            end
        end
    end
    return ok, err
end

-- Function Insert a log entry with dedupe + stable ordering
-- opts.requireAdmin: if true, enforce current user admin check (local writes).
-- @param lootLog LootLog instance to insert
-- @param opts table|nil optional:
--     opts.requireAdmin boolean enforce admin check (default: true)
-- @return boolean inserted True if new, false if duplicate/invalid
function LootProfile:_InsertLog(lootLog, opts)
    opts = opts or {}

    if getmetatable(lootLog) ~= SF.LootLog then
        if SF.Debug then
            SF.Debug("LootProfile", "_InsertLog: Invalid LootLog instance provided:", tostring(lootLog))
        end
        return false
    end

    if opts.requireAdmin then
        local eventType = lootLog.GetEventType and lootLog:GetEventType() or lootLog._eventType
        local isLootMode = eventType == (SF.LootLogEventTypes and SF.LootLogEventTypes.LOOT_MODE_CHANGE)
        if isLootMode then
            if not CurrentUserHasEffectiveLocalOwner(self) then
                if SF.Debug then
                    SF.Debug("LootProfile", "_InsertLog: Current user is not an effective owner; cannot add loot mode entries")
                end
                return false
            end
        elseif not CurrentUserHasEffectiveLocalAdmin(self) then
            if SF.Debug then
                SF.Debug("LootProfile", "_InsertLog: Current user is not an admin; cannot add loot log entries")
            end
            return false
        end
    end

    self._lootLogs = self._lootLogs or {}
    self._logIndex = self._logIndex or {}
    self._logById = self._logById or {}
    self._logPositionIndex = self._logPositionIndex or {}
    self._logFingerprintIndex = self._logFingerprintIndex or {}
    self._authorCounters = self._authorCounters or {}

    local id = lootLog:GetID()
    if type(id) ~= "string" or id == "" then
        return false
    end

    -- Dedupe
    if self._logIndex[id] then
        return false
    end

    self._logIndex[id] = true
    self._logById[id] = lootLog
    self._logFingerprintIndex[id] = lootLog:GetFingerprint()
    local previousLast = self._lootLogs[#self._lootLogs]
    local appendedInOrder = not previousLast or self:_CompareLogs(previousLast, lootLog)
    local position = appendedInOrder and #self._lootLogs + 1 or self:_InsertionIndex(lootLog)
    table.insert(self._lootLogs, position, lootLog)
    self:_NoteRowForAutomaticBisBackfill(lootLog)
    -- Keep authorCounters synced to max seen
    local author = lootLog:GetAuthor()
    local counter = lootLog:GetCounter()
    if type(author) == "string" and IsSequentialLogCounter(counter) then
        local prev = self:_LogicalAuthorCounterMax(author)
        if counter > prev then
            self._authorCounters[author] = counter
        elseif (self._authorCounters[author] or 0) < prev then
            self._authorCounters[author] = prev
        end
    end

    local eventType = lootLog.GetEventType and lootLog:GetEventType() or lootLog._eventType
    local data = lootLog.GetEventData and lootLog:GetEventData() or lootLog._data
    if eventType == (SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL)
        and type(data) == "table"
        and type(data.awardKey) == "string"
        and data.awardKey ~= ""
    then
        self._rcAwardIndex = self._rcAwardIndex or {}
        self._rcAwardIndex[data.awardKey] = id
    end

    local Identity = SF.LootHelperIdentity
    if type(self._causalDependents) == "table" and Identity and Identity.NoteLogCausalDependents then
        Identity.NoteLogCausalDependents(self, lootLog)
    end

    if appendedInOrder then
        self._logPositionIndex[id] = #self._lootLogs
    else
        self:_RefreshLogPositionIndex(position)
    end
    self:_NoteRowsForSyncSummaries({ lootLog })
    self:_NoteLootLogMutation()

    local Derivation = SF.LootDerivation
    local isControl = Derivation and Derivation.IsControlType(eventType)
    if Derivation then
        if isControl then
            Derivation.InvalidateAuthority(self)
        end
        Derivation.NoteRow(self, lootLog, appendedInOrder)
    end
    if not self:ApplyRowToView(lootLog, appendedInOrder) then
        -- Admin and relationship changes take effect now; totals follow.
        if isControl and Identity.AffectsProjection(eventType) then
            self:ApplyControlRows()
        end
        Derivation.MarkStale(self, { covered = true })
    end

    return true
end

-- True when this profile already recorded an admin grant or removal for memberId.
-- A later roster add must not grant admin again.
function LootProfile:_HasPriorAdminHistory(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        return false
    end
    local logs = self.GetLootLogs and self:GetLootLogs() or self._lootLogs or {}
    if type(logs) ~= "table" then
        return false
    end
    local types = SF.LootLogEventTypes or {}
    local added = types.ADMIN_ADDED or "ADMIN_ADDED"
    local removed = types.ADMIN_REMOVED or "ADMIN_REMOVED"
    local roleChange = types.ROLE_CHANGE or "ROLE_CHANGE"
    for i = 1, #logs do
        local log = logs[i]
        if type(log) == "table" then
            local eventType = (log.GetEventType and log:GetEventType()) or log._eventType
            local data = (log.GetEventData and log:GetEventData()) or log._data
            if type(data) == "table" and type(data.member) == "string" then
                local same = false
                if SF.NameUtil and SF.NameUtil.SamePlayer then
                    same = SF.NameUtil.SamePlayer(data.member, memberId) and true or false
                else
                    same = data.member == memberId
                end
                if same and (eventType == added or eventType == removed or eventType == roleChange) then
                    return true
                end
            end
        end
    end
    return false
end

-- One-time shared-officer grant for a character that was not already on the profile.
-- Unknown or ineligible guild rank leaves the character as a regular member.
function LootProfile:_MaybeGrantSharedOfficerAdmin(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        return
    end
    if self:IsAdminMemberId(memberId) then
        return
    end
    if self:_HasPriorAdminHistory(memberId) then
        return
    end
    local GO = SF.GuildOfficer
    if not GO or type(GO.EvaluateCharacter) ~= "function" then
        return
    end
    local eligible = GO:EvaluateCharacter(memberId)
    if eligible ~= true then
        if SF.Debug and SF.Debug.Info and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
            SF.Debug:Info("GUILD_OFFICER", "loot helper member %s stays non-admin", tostring(memberId))
        end
        return
    end
    if SF.Debug and SF.Debug.Info and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
        SF.Debug:Info("GUILD_OFFICER", "one-time loot helper admin grant for %s", tostring(memberId))
    end
    self:AddAdminMemberId(memberId)
end

-- Function to add a member to this profile
-- @param Member member Instance of Member to add
-- @param table|nil opts skipOfficerGrant/import/replay suppress the one-time officer grant
-- @return boolean success
function LootProfile:AddMember(member, opts)
    opts = opts or {}
    local mt = getmetatable(member)
    if mt == SF.Member or mt == SF.LootProfileMember then
        local id = member.GetFullIdentifier and member:GetFullIdentifier() or member.identifier
        local already = (type(id) == "string" and self.getMemberByID) and self:getMemberByID(id) or nil
        self._members = self._members or {}
        table.insert(self._members, member)
        self._memberById = nil
        self:_NoteSnapshotMutation()
        if not already and not opts.skipOfficerGrant and not opts.import and not opts.replay then
            self:_MaybeGrantSharedOfficerAdmin(id)
        end
        return true
    else
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to add invalid LootProfileMember instance: %s", tostring(member))
        end
        return false
    end
end

-- Function to remove a member from this profile by member ID
-- @param string memberId "Name-Realm" of member to remove
-- @return boolean removed True if a member was removed, false otherwise
function LootProfile:RemoveMemberById(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        return false
    end

    memberId = NormalizeMemberId(memberId)
    local members = self._members or {}
    local removed = false

    for i = #members, 1, -1 do
        local member = members[i]
        local existingId = member and ((member.GetFullIdentifier and member:GetFullIdentifier()) or member.identifier)
        if type(existingId) == "string" and SameMember(existingId, memberId) then
            table.remove(members, i)
            removed = true
        end
    end

    if removed then
        self._memberById = nil
    end

    self:_NoteSnapshotMutation()
    return removed
end

-- Function to add an admin user to this profile
-- @param Member member Instance of Member to add as admin
-- @return boolean success
function LootProfile:AddAdminUser(member)
    local mt = getmetatable(member)
    if mt == SF.Member or mt == SF.LootProfileMember then
        local id = member.GetFullIdentifier and member:GetFullIdentifier() or member.identifier
        return self:AddAdminMemberId(id)
    else
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to add invalid LootProfileMember instance as admin: %s", tostring(member))
        end
        return false
    end
end

-- Function to set the point name for this profile
-- @param string name New point name
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetPointName(name)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Point Name."
	end
	name = tostring(name or ""):match("^%s*(.-)%s*$")
	if name == "" then
		return false, "Point Name cannot be empty."
	end
	
	local oldName = self._pointName or "Points"
	self._pointName = name
	
	-- Create log entry for point name change
	if SF.LootLog then
		local eventType = SF.LootLogEventTypes.POINT_NAME_CHANGE
		local eventData = SF.LootLog.GetEventDataTemplate(eventType)
		eventData.oldName = oldName
		eventData.newName = name
		
		local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
		if logEntry and self.AddLootLog then
			self:AddLootLog(logEntry)
		end
	end
	
	return true
end

-- Function to set the raid-wide safe mode setting
-- @param boolean v New raid-wide safe mode value
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidWideSafeMode(v)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid-Wide Safemode."
	end
	
	local enabled = v and true or false
	self._raidWideSafeMode = enabled
	
	-- Create log entry for safemode change
	if SF.LootLog then
		local eventType = SF.LootLogEventTypes.SAFEMODE_CHANGE
		local eventData = SF.LootLog.GetEventDataTemplate(eventType)
		eventData.enabled = enabled
		
		local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
		if logEntry and self.AddLootLog then
			self:AddLootLog(logEntry)
		end
	end
	
	return true
end

-- Function to set the raid-wide safe mode on combat setting
-- @param boolean v New raid-wide safe mode on combat value
-- @return boolean success
-- @return string|nil errorMessage
function LootProfile:SetRaidWideSafeModeOnCombat(v)
	if not CurrentUserHasEffectiveLocalAdmin(self) then
		return false, "You must be an admin to change Raid-Wide Safemode on Combat."
	end
	
	local enabled = v and true or false
	self._raidWideSafeModeOnCombat = enabled
	
	-- Create log entry for safemode on combat change
	if SF.LootLog then
		local eventType = SF.LootLogEventTypes.SAFEMODE_ON_COMBAT_CHANGE
		local eventData = SF.LootLog.GetEventDataTemplate(eventType)
		eventData.enabled = enabled
		
		local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
		if logEntry and self.AddLootLog then
			self:AddLootLog(logEntry)
		end
	end
	
	return true
end

-- ========================================================================
-- Admin Management
-- ========================================================================

-- Function to check if a member ID is an admin of this profile
-- @param string memberId "Name-Realm" of member to check
-- @return boolean isAdmin
function LootProfile:IsAdminMemberId(memberId)
    if type(memberId) ~= "string" or memberId == "" then return false end
    memberId = NormalizeMemberId(memberId)

    for _, id in ipairs(self._adminUsers or {}) do
        if SameMember(id, memberId) then
            return true
        end
    end
    return false
end

-- Function to add an admin member ID to this profile
-- @param string memberId "Name-Realm" of member to add as admin
-- @return boolean success, string|nil errorMessage
function LootProfile:AddAdminMemberId(memberId, opts)
    opts = opts or {}
    if SF.Debug then
        SF.Debug:Info("LootProfile", "AddAdminMemberId called with memberId: %s", tostring(memberId))
    end
    
    if type(memberId) ~= "string" or memberId == "" then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to add invalid memberId as admin: %s", tostring(memberId))
        end
        return false, "Invalid member id."
    end
    memberId = NormalizeMemberId(memberId)
    
    if SF.Debug then
        SF.Debug:Info("LootProfile", "Normalized memberId: %s", tostring(memberId))
    end

    if not opts.skipPermission and not CurrentUserHasEffectiveLocalAdmin(self) then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Current user is not an admin; cannot add admin member IDs")
        end
        return false, "You must be an admin to add admins."
    end

    if not self:getMemberByID(memberId) then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to add non-member as admin: %s", tostring(memberId))
        end
        return false, "That member is not a part of this profile"
    end

    if self:IsAdminMemberId(memberId) then
        if SF.Debug then
            SF.Debug:Info("LootProfile", "Member is already an admin: %s", tostring(memberId))
        end
        return false, "That member is already an admin"
    end

    if not SF.LootLog then
        return false, "Failed to create admin added log."
    end

    local eventType = SF.LootLogEventTypes.ADMIN_ADDED
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.member = memberId
    if type(opts.sourceLogId) == "string" and opts.sourceLogId ~= "" then
        eventData.sourceLogId = opts.sourceLogId
    end
    local logEntry = SF.LootLog.new(eventType, eventData, { profile = self, skipPermission = opts.skipPermission })
    if not logEntry then
        return false, "Failed to create admin added log."
    end
    local inserted = self:AddLootLog(logEntry, {
        skipPermission = opts.skipPermission,
        skipBroadcast = opts.skipBroadcast,
    })
    if not inserted then
        return false, "Failed to record admin added."
    end

    if SF.Debug then
        SF.Debug:Info("LootProfile", "Successfully added admin: %s", tostring(memberId))
        SF.Debug:Info("ADMIN_STATUS", "User %s granted admin in profile %s",
            tostring(memberId), tostring(self._profileName))
    end

    local sync = SF.LootHelperSync
    if sync and sync.ReconcileSessionAuthorization and self.GetProfileId then
        sync:ReconcileSessionAuthorization(self:GetProfileId(), "local_admin_added")
    end

    return self:IsAdminMemberId(memberId)
end

-- Function to remove an admin member ID from this profile
-- @param string memberId "Name-Realm" of member to remove as admin
-- @return boolean success, string|nil errorMessage
function LootProfile:RemoveAdminMemberId(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to remove invalid memberId from admins: %s", tostring(memberId))
        end
        return false, "Invalid member id."
    end
    memberId = NormalizeMemberId(memberId)

    if not CurrentUserHasEffectiveLocalAdmin(self) then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Current user is not an admin; cannot remove admin member IDs")
        end
        return false, "You must be an admin to remove admins."
    end

    if SameMember(memberId, self._owner) then
        if SF.Debug then
            SF.Debug:Warn("LootProfile", "Attempted to remove owner from admins: %s", tostring(memberId))
        end
        return false, "Cannot remove the owner from admins."
    end

    local admins = self._adminUsers or {}
    local removeIndex = nil
    for i = #admins, 1, -1 do
        if SameMember(admins[i], memberId) then
            removeIndex = i
            break
        end
    end
    if not removeIndex then
        return false, "That member is not an admin."
    end

    if not SF.LootLog then
        return false, "Failed to create admin removed log."
    end

    local eventType = SF.LootLogEventTypes.ADMIN_REMOVED
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.member = memberId
    local logEntry = SF.LootLog.new(eventType, eventData, { profile = self })
    if not logEntry then
        return false, "Failed to create admin removed log."
    end
    local inserted = self:AddLootLog(logEntry)
    if not inserted then
        return false, "Failed to record admin removed."
    end

    table.remove(admins, removeIndex)

    if SF.Debug then
        SF.Debug:Info("LootProfile", "Removed admin: %s", tostring(memberId))
        SF.Debug:Info("ADMIN_STATUS", "User %s admin revoked in profile %s",
            tostring(memberId), tostring(self._profileName))
    end

    local sync = SF.LootHelperSync
    if sync and sync.ReconcileSessionAuthorization and self.GetProfileId then
        sync:ReconcileSessionAuthorization(self:GetProfileId(), "local_admin_removed")
    end

    return true
end

-- Live Main Swap is retired. Historical MAIN_SWAP logs remain as lineage during identity replay.
function LootProfile:TransferMemberHistory()
    return false, "Main Swap has been replaced by Linked Characters."
end

function LootProfile:ApplyIdentityProjection(opts)
    opts = opts or {}
    local Identity = SF.LootHelperIdentity
    if not Identity or not Identity.ApplyToProfileMembers then
        return nil
    end
    -- force replays now, on this thread. Production code leaves it to the job.
    if opts.force then
        return Identity.ApplyToProfileMembers(self)
    end
    if self._identityProjection then
        if Identity.WriteProjection then
            Identity.WriteProjection(self, self._identityProjection)
        end
        -- A view saved without its order record cannot judge later rows.
        -- Recalculate it once.
        if SF.LootDerivation and Identity.ViewHasOrderProof and not Identity.ViewHasOrderProof(self) then
            Identity.MarkViewBehind(self)
            SF.LootDerivation.MarkStale(self, { covered = true })
        end
        return self._identityProjection
    end
    return self:GetIdentityProjection()
end

local function TouchesOwnerIdentity(profile, memberA, memberB)
    if profile:IsEffectiveOwner(memberA) or profile:IsEffectiveOwner(memberB) then
        return true
    end
    return false
end

function LootProfile:LinkCharacters(memberA, memberB, opts)
    opts = opts or {}
    memberA = NormalizeMemberId(memberA)
    memberB = NormalizeMemberId(memberB)
    if type(memberA) ~= "string" or memberA == "" or type(memberB) ~= "string" or memberB == "" then
        return false, "Select two characters."
    end
    if SameMember(memberA, memberB) then
        return false, "Select two different characters."
    end
    if not self:getMemberByID(memberA) or not self:getMemberByID(memberB) then
        return false, "Both characters must be members of this profile."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to link characters."
    end
    if TouchesOwnerIdentity(self, memberA, memberB) then
        if not CurrentUserHasEffectiveLocalOwner(self) then
            return false, "Only the owner may change the owner's linked identity."
        end
    end

    local Identity = SF.LootHelperIdentity
    if self:AreSameIdentity(memberA, memberB) then
        return false, "Those characters are already linked."
    end

    local before = self._identityProjection
    local conflictCountsA = Identity and Identity.ComponentConflictCounts and Identity.ComponentConflictCounts(before, memberA)
    local conflictCountsB = Identity and Identity.ComponentConflictCounts and Identity.ComponentConflictCounts(before, memberB)

    local adminMembersAtLink = {}
    if Identity and Identity.ComponentAdmins then
        adminMembersAtLink = Identity.ComponentAdmins(self, memberA, memberB)
    end

    local eventType = SF.LootLogEventTypes.CHARACTER_LINK
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.memberA = memberA
    eventData.memberB = memberB
    eventData.adminMembersAtLink = adminMembersAtLink
    local logOpts = {
        profile = self,
        skipPermission = opts.skipPermission,
    }
    local logEntry = SF.LootLog.new(eventType, eventData, logOpts)
    if not logEntry then
        return false, "Failed to create character link log."
    end
    local ok = self:AddLootLog(logEntry, {
        skipBroadcast = opts.skipBroadcast,
        skipPermission = opts.skipPermission,
    })
    if not ok then
        return false, "Failed to record character link."
    end

    -- Equipment overlap needs the full view, which may still be updating.
    local function warnOverlap(profile)
        local view = profile._identityProjection
        if view and Identity and Identity.IntroducedNewConflict
            and Identity.IntroducedNewConflict(
                conflictCountsA,
                conflictCountsB,
                Identity.ComponentConflictCounts and Identity.ComponentConflictCounts(view, memberA)
            )
            and SF.PrintWarning
        then
            SF:PrintWarning("Linked characters share equipment history with overlapping slot usage.")
        end
    end
    if SF.LootDerivation.IsStale(self) then
        SF.LootDerivation.Request(self, { onPublished = warnOverlap })
    else
        warnOverlap(self)
    end

    local result = SF.LootDerivation.Authority(self)
    local linkedIds = (Identity and Identity.ComponentMembers)
        and Identity.ComponentMembers(self._lootLogs, memberA, result)
        or { memberA, memberB }
    local linkedSet = {}
    for i = 1, #linkedIds do
        linkedSet[linkedIds[i]] = true
    end
    local linkId = logEntry.GetID and logEntry:GetID() or logEntry._id
    if result and result.simulatedAdmins then
        for memberId in pairs(result.simulatedAdmins) do
            if linkedSet[memberId] and not self:IsAdminMemberId(memberId) then
                local sourceLogId = (result.impliedAdminSource and result.impliedAdminSource[memberId]) or linkId
                self:AddAdminMemberId(memberId, {
                    skipPermission = true,
                    skipBroadcast = opts.skipBroadcast,
                    sourceLogId = sourceLogId,
                })
            end
        end
    end

    return true, nil
end

function LootProfile:UnlinkCharacter(memberId, opts)
    opts = opts or {}
    memberId = NormalizeMemberId(memberId)
    if type(memberId) ~= "string" or memberId == "" then
        return false, "Select a character to unlink."
    end
    if not self:getMemberByID(memberId) then
        return false, "That character is not part of this profile."
    end
    if not CurrentUserHasEffectiveLocalAdmin(self) then
        return false, "You must be an admin to unlink characters."
    end
    if self:IsEffectiveOwner(memberId) then
        if not CurrentUserHasEffectiveLocalOwner(self) then
            return false, "Only the owner may change the owner's linked identity."
        end
    end

    local Identity = SF.LootHelperIdentity
    local group = self:GetIdentityMembers(memberId)
    if not group or #group < 2 then
        return false, "That character is not linked to another character."
    end

    local eventType = SF.LootLogEventTypes.CHARACTER_UNLINK
    local eventData = SF.LootLog.GetEventDataTemplate(eventType)
    eventData.member = memberId
    local logEntry = SF.LootLog.new(eventType, eventData, {
        profile = self,
        skipPermission = opts.skipPermission,
    })
    if not logEntry then
        return false, "Failed to create character unlink log."
    end
    local ok = self:AddLootLog(logEntry, {
        skipBroadcast = opts.skipBroadcast,
        skipPermission = opts.skipPermission,
    })
    if not ok then
        return false, "Failed to record character unlink."
    end
    return true, nil
end

function LootProfile:ReconcileIdentityAdmins(opts)
    opts = opts or {}
    local Identity = SF.LootHelperIdentity
    if not Identity or not Identity.Replay then
        return 0
    end
    local result = SF.LootDerivation.Authority(self)
    local added = 0
    for memberId in pairs(result.simulatedAdmins or {}) do
        if memberId and not self:IsAdminMemberId(memberId) then
            local sourceLogId = result.impliedAdminSource and result.impliedAdminSource[memberId]
            if type(sourceLogId) == "string" and sourceLogId ~= "" then
                if not self:getMemberByID(memberId) and SF.Member and SF.Member.new then
                    local created = SF.Member.new(memberId)
                    if created then
                        self._members = self._members or {}
                        self._members[#self._members + 1] = created
                    end
                end
                local ok = self:AddAdminMemberId(memberId, {
                    skipPermission = true,
                    skipBroadcast = opts.skipBroadcast,
                    sourceLogId = sourceLogId,
                })
                if ok then
                    added = added + 1
                end
            end
        end
    end
    return added
end


-- ========================================================================
-- Exports and Imports
-- ========================================================================

-- Function Export profile header/meta as a network-safe table
function LootProfile:ExportMeta()
    return {
        version         = PROFILE_META_VERSION,
        _profileId      = self._profileId,
        _profileName    = self._profileName,
        _author         = self._author,
        _owner          = self._owner,
    }
end

-- Function Export a full profile snapshot (meta + admins + logs + members + settings) as a network-safe table
-- @param none
-- @return table snapshot
function LootProfile:ExportSnapshot()
    local logsOut = {}
    for i, log in ipairs(self._lootLogs or {}) do
        logsOut[i] = log:ToTable()
    end
    
    local membersOut = {}
    for i, member in ipairs(self._members or {}) do
        if member and type(member.ToTable) == "function" then
            membersOut[i] = member:ToTable()
        end
    end

	self:_EnsureRaidCheckEquipmentSnapshots()
	local equipmentSnapshotsOut = {}
	for memberId, snapshot in pairs(self._raidCheckEquipmentSnapshots) do
		local snapshotCopy = CopyRaidCheckEquipmentSnapshot(snapshot)
		if type(memberId) == "string" and memberId ~= "" and snapshotCopy then
			equipmentSnapshotsOut[memberId] = snapshotCopy
		end
	end

	return {
        version         = PROFILE_SNAPSHOT_VERSION,
        meta            = self:ExportMeta(),
		adminUsers      = CopyArray(self._adminUsers),
		legacyCanonicalAdmins = type(self._legacyCanonicalAdmins) == "table"
			and CopyArray(self._legacyCanonicalAdmins)
			or nil,
		lootLogs        = logsOut,
		members         = membersOut,
		equipmentSnapshots = equipmentSnapshotsOut,
		pointName       = self._pointName or "Points",
		raidCheck       = self:GetRaidCheckConfig(),
		lootMode        = self:GetLootMode(),
		rewardPot       = self:GetRewardPotConfig(),
		rcLootCouncilIntegration = self:GetRCLootCouncilIntegrationConfig(),
		rcConfigSeq     = tonumber(self._rcConfigSeq) or 0,
		rcConfigEpoch   = tonumber(self._rcConfigEpoch) or 0,
		consumables     = (SF.Consumables and SF.Consumables.ExportSnapshot and SF.Consumables.ExportSnapshot(self)) or nil,
	}
end

-- Function Validate profile meta table (structural)
-- @param table meta Profile meta table to validate
-- @return boolean ok
-- @return string|nil errMsg
function LootProfile.ValidateMeta(meta)
    if type(meta) ~= "table" then return false, "Meta is not a table" end
    if meta.version  ~= PROFILE_META_VERSION then
        return false, ("Unsupported meta version %s"):format(tostring(meta.version))
    end

    if type(meta._profileId) ~= "string" or meta._profileId == "" then return false, "Invalid or missing _profileId" end
    if type(meta._profileName) ~= "string" or meta._profileName == "" then return false, "Invalid or missing _profileName" end
    if type(meta._author) ~= "string" or meta._author == "" then return false, "Invalid or missing _author" end
    if type(meta._owner) ~= "string" or meta._owner == "" then return false, "Invalid or missing _owner" end

    return true, nil
end

-- Function Validate snapshot table (structural)
-- @param table snapshot Profile snapshot table to validate
-- @return boolean ok
-- @return string|nil errMsg
function LootProfile.ValidateSnapshot(snapshot)
    if type(snapshot) ~= "table" then return false, "Snapshot is not a table" end
    if snapshot.version ~= PROFILE_SNAPSHOT_VERSION then
        return false, ("Unsupported snapshot version %s"):format(tostring(snapshot.version))
    end

    local ok, err = LootProfile.ValidateMeta(snapshot.meta)
    if not ok then return false, ("Invalid meta in snapshot: %s"):format(err) end

    if type(snapshot.adminUsers) ~= "table" then return false, "Invalid or missing adminUsers" end
    for i, admin in ipairs(snapshot.adminUsers) do
        if type(admin) ~= "string" or admin == "" then
            return false, ("snapshot.adminUsers[%d] is invalid"):format(i)
        end
    end
    if snapshot.legacyCanonicalAdmins ~= nil then
        if type(snapshot.legacyCanonicalAdmins) ~= "table" then
            return false, "snapshot.legacyCanonicalAdmins must be a table or nil"
        end
        for i, admin in ipairs(snapshot.legacyCanonicalAdmins) do
            if type(admin) ~= "string" or admin == "" then
                return false, ("snapshot.legacyCanonicalAdmins[%d] is invalid"):format(i)
            end
        end
    end

    if type(snapshot.lootLogs) ~= "table" then return false, "snapshot.logs must be a table" end
    
    -- Validate optional members array (new in this version)
    if snapshot.members ~= nil then
        if type(snapshot.members) ~= "table" then return false, "snapshot.members must be a table or nil" end
    end

	if snapshot.equipmentSnapshots ~= nil then
		if type(snapshot.equipmentSnapshots) ~= "table" then
			return false, "snapshot.equipmentSnapshots must be a table or nil"
		end
		for memberId, equipmentSnapshot in pairs(snapshot.equipmentSnapshots) do
			if type(memberId) ~= "string" or memberId == "" then
				return false, "snapshot.equipmentSnapshots contains an invalid member id"
			end
			if type(equipmentSnapshot) ~= "table" then
				return false, "snapshot.equipmentSnapshots contains an invalid snapshot"
			end
			if equipmentSnapshot.capturedAt ~= nil and type(equipmentSnapshot.capturedAt) ~= "number" then
				return false, "snapshot.equipmentSnapshots.capturedAt must be a number when provided"
			end
			if equipmentSnapshot.averageItemLevel ~= nil and type(equipmentSnapshot.averageItemLevel) ~= "number" then
				return false, "snapshot.equipmentSnapshots.averageItemLevel must be a number when provided"
			end
			if type(equipmentSnapshot.slotsByInventory) ~= "table" then
				return false, "snapshot.equipmentSnapshots.slotsByInventory must be a table"
			end
		end
	end
    
	-- Validate optional pointName (new in this version)
	if snapshot.pointName ~= nil then
		if type(snapshot.pointName) ~= "string" then return false, "snapshot.pointName must be a string or nil" end
	end

	-- Validate optional raidCheck config
	if snapshot.raidCheck ~= nil then
		if type(snapshot.raidCheck) ~= "table" then return false, "snapshot.raidCheck must be a table or nil" end

		if snapshot.raidCheck.pointsAwardPerRaidCheck ~= nil and type(snapshot.raidCheck.pointsAwardPerRaidCheck) ~= "number" then
			return false, "snapshot.raidCheck.pointsAwardPerRaidCheck must be a number when provided"
		end
		if snapshot.raidCheck.slots ~= nil and type(snapshot.raidCheck.slots) ~= "table" then
			return false, "snapshot.raidCheck.slots must be a table when provided"
		end
	end

	if snapshot.lootMode ~= nil then
		if type(snapshot.lootMode) ~= "string" then
			return false, "snapshot.lootMode must be a string when provided"
		end
	end

	if snapshot.rewardPot ~= nil then
		if type(snapshot.rewardPot) ~= "table" then
			return false, "snapshot.rewardPot must be a table or nil"
		end
		if snapshot.rewardPot.startingPotCopper ~= nil and type(snapshot.rewardPot.startingPotCopper) ~= "number" then
			return false, "snapshot.rewardPot.startingPotCopper must be a number when provided"
		end
		if snapshot.rewardPot.deductionType ~= nil and type(snapshot.rewardPot.deductionType) ~= "string" then
			return false, "snapshot.rewardPot.deductionType must be a string when provided"
		end
		if snapshot.rewardPot.deductionValue ~= nil and type(snapshot.rewardPot.deductionValue) ~= "number" then
			return false, "snapshot.rewardPot.deductionValue must be a number when provided"
		end
	end

	-- Legacy compatibility only: older snapshots may still carry rcLootCouncil
	-- metadata. This is not an active RC Loot Council integration.
	if snapshot.rcLootCouncil ~= nil then
		if type(snapshot.rcLootCouncil) ~= "table" then return false, "snapshot.rcLootCouncil must be a table or nil" end
		if snapshot.rcLootCouncil.rollType ~= nil and type(snapshot.rcLootCouncil.rollType) ~= "string" then
			return false, "snapshot.rcLootCouncil.rollType must be a string when provided"
		end
	end

	if snapshot.rcLootCouncilIntegration ~= nil then
		if type(snapshot.rcLootCouncilIntegration) ~= "table" then
			return false, "snapshot.rcLootCouncilIntegration must be a table or nil"
		end
		if snapshot.rcLootCouncilIntegration.allowedResponses ~= nil
			and type(snapshot.rcLootCouncilIntegration.allowedResponses) ~= "table"
		then
			return false, "snapshot.rcLootCouncilIntegration.allowedResponses must be a table when provided"
		end
		if snapshot.rcLootCouncilIntegration.bisResponses ~= nil
			and type(snapshot.rcLootCouncilIntegration.bisResponses) ~= "table"
		then
			return false, "snapshot.rcLootCouncilIntegration.bisResponses must be a table when provided"
		end
	end

	if snapshot.rcConfigSeq ~= nil and type(snapshot.rcConfigSeq) ~= "number" then
		return false, "snapshot.rcConfigSeq must be a number when provided"
	end

	if snapshot.consumables ~= nil then
		if type(snapshot.consumables) ~= "table" then
			return false, "snapshot.consumables must be a table or nil"
		end
		if SF.Consumables and SF.Consumables.ValidateSnapshot then
			local consumablesOk, consumablesErr = SF.Consumables.ValidateSnapshot(snapshot.consumables)
			if not consumablesOk then
				return false, consumablesErr
			end
		end
	end

	return true, nil
end

-- Function Import a snapshot into this profile instance
-- Behavior:
--  - If self has no profileId yet, adopt snapshot meta.
--  - If self has a different profileId, reject.
--  - Replace adminUsers with snapshot adminUsers (authoritative list for now)
--  - Replace members with snapshot members (if provided)
--  - Replace pointName with snapshot pointName (if provided)
--  - Merge logs idempotently (dedupe by logId).
-- @param table snapshot Profile snapshot table
-- @param opts table|nil optional:
--     opts.allowUnknownEventType boolean (default true)
-- @return boolean success
-- @return number insertedLogs Number of logs newly inserted
-- @return string|nil errMsg
function LootProfile:ImportSnapshot(snapshot, opts)
    local success, err = LootProfile.ValidateSnapshot(snapshot)
    if not success then return false, 0, err end

    local meta = snapshot.meta

    -- Adopt or validate identity
    if not self._profileId then
        self._profileId = meta._profileId
    elseif self._profileId ~= meta._profileId then
        return false, 0, "Snapshot profileId does not match existing profileId"
    end

    -- Update label/ownership fields (these are not the identity)
    self._profileName   = meta._profileName
    self._author        = meta._author
    self._owner         = meta._owner

    -- Replace admin list (later we may derive this from logs; for now keep it explicit)
    self._adminUsers = CopyArray(snapshot.adminUsers)
    if type(snapshot.legacyCanonicalAdmins) == "table" then
        self._legacyCanonicalAdmins = CopyArray(snapshot.legacyCanonicalAdmins)
    else
        self._legacyCanonicalAdmins = nil
    end

    self:_EnsureOwnerIsAdmin()
    
    -- Import members (if provided in snapshot)
    if type(snapshot.members) == "table" then
        self._members = {}
        for _, memberData in ipairs(snapshot.members) do
            if type(memberData) == "table" then
                local m = nil
                if SF.Member and type(SF.Member.FromTable) == "function" then
                    m = SF.Member.FromTable(memberData)
                end
                if m then
                    table.insert(self._members, m)
                end
            end
        end
        
        if SF.Debug then
            SF.Debug:Info("LootProfile", "Imported %d members from snapshot", #self._members)
        end
    end

	self._raidCheckEquipmentSnapshots = {}
	if type(snapshot.equipmentSnapshots) == "table" then
		for memberId, equipmentSnapshot in pairs(snapshot.equipmentSnapshots) do
			local snapshotCopy = CopyRaidCheckEquipmentSnapshot(equipmentSnapshot)
			if type(memberId) == "string" and memberId ~= "" and snapshotCopy then
				snapshotCopy.preparedSlotsByConfig = {}
				self._raidCheckEquipmentSnapshots[NormalizeMemberId(memberId)] = snapshotCopy
			end
		end
	end
    
	-- Import pointName (if provided in snapshot)
	if type(snapshot.pointName) == "string" then
		self._pointName = snapshot.pointName
		
		if SF.Debug then
			SF.Debug:Info("LootProfile", "Imported pointName: %s", self._pointName)
		end
	end

	-- Import raid check settings (if provided)
	local previousItemLevelRequired = false
	local previousMinimumItemLevel = nil
	if type(self._raidCheckConfig) == "table" then
		previousItemLevelRequired = self._raidCheckConfig.requireMinimumItemLevel and true or false
		previousMinimumItemLevel = NormalizeMinimumItemLevel(self._raidCheckConfig.minimumItemLevel)
	end
	local importedRaidCheck = type(snapshot.raidCheck) == "table"
	if importedRaidCheck then
		self._raidCheckConfig = CopyRaidCheckDefaults()

		if snapshot.raidCheck.enableWhispersPreRaid ~= nil then
			self._raidCheckConfig.enableWhispersPreRaid = snapshot.raidCheck.enableWhispersPreRaid and true or false
		end
		if snapshot.raidCheck.enableWhispersRaid ~= nil then
			self._raidCheckConfig.enableWhispersRaid = snapshot.raidCheck.enableWhispersRaid and true or false
		end
		if snapshot.raidCheck.enableWhispersRaidPrepared ~= nil then
			self._raidCheckConfig.enableWhispersRaidPrepared = snapshot.raidCheck.enableWhispersRaidPrepared and true or false
		end
		if type(snapshot.raidCheck.whisperTemplatePreRaidMissing) == "string" then
			self._raidCheckConfig.whisperTemplatePreRaidMissing = snapshot.raidCheck.whisperTemplatePreRaidMissing
		end
		if type(snapshot.raidCheck.whisperTemplateRaidMissing) == "string" then
			self._raidCheckConfig.whisperTemplateRaidMissing = snapshot.raidCheck.whisperTemplateRaidMissing
		end
		if type(snapshot.raidCheck.whisperTemplateRaidPrepared) == "string" then
			self._raidCheckConfig.whisperTemplateRaidPrepared = snapshot.raidCheck.whisperTemplateRaidPrepared
		end
		if snapshot.raidCheck.pointsAwardPerRaidCheck ~= nil then
			self._raidCheckConfig.pointsAwardPerRaidCheck = NormalizeRaidCheckPointsAward(snapshot.raidCheck.pointsAwardPerRaidCheck)
		end
		if snapshot.raidCheck.checkGemsInSockets ~= nil then
			self._raidCheckConfig.checkGemsInSockets = snapshot.raidCheck.checkGemsInSockets and true or false
		end
		if snapshot.raidCheck.requireMetaGem ~= nil then
			self._raidCheckConfig.requireMetaGem = snapshot.raidCheck.requireMetaGem and true or false
		end
		-- A snapshot that includes the enabled flag understands this policy.
		-- Apply that flag and threshold together, including an explicit clear.
		-- Older clients omit the flag. Keep the local policy so their snapshot
		-- does not disable a minimum this client already has, and do not invent
		-- one when this client has none.
		if snapshot.raidCheck.requireMinimumItemLevel ~= nil then
			self._raidCheckConfig.requireMinimumItemLevel = snapshot.raidCheck.requireMinimumItemLevel and true or false
			self._raidCheckConfig.minimumItemLevel = NormalizeMinimumItemLevel(snapshot.raidCheck.minimumItemLevel)
		else
			self._raidCheckConfig.requireMinimumItemLevel = previousItemLevelRequired
			self._raidCheckConfig.minimumItemLevel = previousMinimumItemLevel
		end
		if snapshot.raidCheck.itemLevelWhisperDefaultsApplied == nil then
			-- Older snapshots have not been through the default-whisper upgrade.
			self._raidCheckConfig.itemLevelWhisperDefaultsApplied = nil
		else
			self._raidCheckConfig.itemLevelWhisperDefaultsApplied = snapshot.raidCheck.itemLevelWhisperDefaultsApplied and true or false
		end
		if type(snapshot.raidCheck.slots) == "table" then
			for slotKey, enabled in pairs(snapshot.raidCheck.slots) do
				local normalizedSlotKey = NormalizeSlotKey(slotKey)
				if normalizedSlotKey and RAID_CHECK_SLOT_DEFAULTS[normalizedSlotKey] ~= nil then
					self._raidCheckConfig.slots[normalizedSlotKey] = enabled and true or false
				end
			end
		end
	end

	self:_EnsureRaidCheckConfig()
	if importedRaidCheck then
		local nextRequired = self._raidCheckConfig.requireMinimumItemLevel and true or false
		local nextMinimum = self._raidCheckConfig.minimumItemLevel
		if nextRequired ~= previousItemLevelRequired or nextMinimum ~= previousMinimumItemLevel then
			NoteItemLevelPolicyChanged()
		end
	end
	self:_EnsureRewardPotConfig()
	self:_EnsureRCLootCouncilIntegrationConfig()

	local incomingSeq = 0
	if type(snapshot.rcConfigSeq) == "number" then
		incomingSeq = math.floor(snapshot.rcConfigSeq)
	end
	local incomingEpoch = 0
	if type(snapshot.rcConfigEpoch) == "number" then
		incomingEpoch = math.floor(snapshot.rcConfigEpoch)
	end
	local localSeq = tonumber(self._rcConfigSeq) or 0
	local localEpoch = tonumber(self._rcConfigEpoch) or 0
	-- Trusted snapshots remain authoritative for joiners, but must not rewind
	-- a newer coordinator-serialized RC_CONFIG_SET already applied locally.
	-- Compare (coordEpoch, seq) so a post-takeover snapshot with a colliding
	-- seq is not treated as equal to a previous coordinator generation.
	if not LootProfile.IsOlderRCConfigGeneration(incomingEpoch, incomingSeq, localEpoch, localSeq) then
		if type(snapshot.rcLootCouncilIntegration) == "table" then
			if snapshot.rcLootCouncilIntegration.recordAwards ~= nil then
				self._rcLootCouncilIntegration.recordAwards = snapshot.rcLootCouncilIntegration.recordAwards and true or false
			end
			if snapshot.rcLootCouncilIntegration.recordAllAwardTypes ~= nil then
				self._rcLootCouncilIntegration.recordAllAwardTypes = snapshot.rcLootCouncilIntegration.recordAllAwardTypes and true or false
			end
			if type(snapshot.rcLootCouncilIntegration.allowedResponses) == "table" then
				self._rcLootCouncilIntegration.allowedResponses = CopyAllowedResponses(snapshot.rcLootCouncilIntegration.allowedResponses)
			end
			if type(snapshot.rcLootCouncilIntegration.bisResponses) == "table" then
				self._rcLootCouncilIntegration.bisResponses = CopyBisResponses(snapshot.rcLootCouncilIntegration.bisResponses)
			end
		end
		self._rcConfigSeq = incomingSeq
		self._rcConfigEpoch = incomingEpoch
		self._pendingRCLootCouncilIntegration = nil
		self._rcConfigDirty = nil
	end

	-- Import loot mode / Reward Pot config only when the snapshot actually contains them.
	-- Older clients omit these fields; keeping local values prevents clobbering.
	if type(snapshot.lootMode) == "string" then
		self._lootMode = NormalizeLootMode(snapshot.lootMode)
	end
	if type(snapshot.rewardPot) == "table" then
		if snapshot.rewardPot.startingPotCopper ~= nil then
			self._rewardPotStartingCopper = NormalizeCopper(snapshot.rewardPot.startingPotCopper)
		end
		if snapshot.rewardPot.deductionType ~= nil then
			self._rewardPotDeductionType = NormalizeDeductionType(snapshot.rewardPot.deductionType)
		end
		if snapshot.rewardPot.deductionValue ~= nil then
			self._rewardPotDeductionValue = NormalizeNonNegativeNumber(snapshot.rewardPot.deductionValue, 0)
			if self._rewardPotDeductionType == DEDUCTION_TYPE_FLAT then
				self._rewardPotDeductionValue = math.floor(self._rewardPotDeductionValue)
			end
		end
	end
	self:_EnsureRewardPotConfig()

	if SF.Consumables and SF.Consumables.MergeSnapshot and snapshot.consumables ~= nil then
		SF.Consumables.MergeSnapshot(self, snapshot.consumables, opts)
	end

	-- Merge Logs
	opts = opts or {}
	if opts.allowMainSwapFingerprintNormalize == nil then
		opts = CopyTableShallow(opts)
		opts.allowMainSwapFingerprintNormalize = true
	end
	local inserted = self:MergeLogTables(snapshot.lootLogs, opts)
	if self.NormalizePersistedLegacyBonusRolls then
		self:NormalizePersistedLegacyBonusRolls()
	end
	self:_NoteSnapshotMutation()

	return true, inserted, nil
end

-- Add new rows to an ordered history. A replaced row may now belong somewhere
-- else, so it is taken out and merged back with the new ones.
-- @return number|nil first position that moved; nil means all of them
function LootProfile:_MergeOrdered(rows, compare, replacedRows, sorted)
    local logs = self._lootLogs
    local incoming = rows
    if #replacedRows > 0 then
        local moving = {}
        incoming = {}
        for i = 1, #replacedRows do
            moving[replacedRows[i]] = true
            incoming[#incoming + 1] = replacedRows[i]
        end
        for i = 1, #rows do
            incoming[#incoming + 1] = rows[i]
        end
        local kept = 0
        for i = 1, #logs do
            local row = logs[i]
            logs[i] = nil
            if not moving[row] then
                kept = kept + 1
                logs[kept] = row
            end
        end
        sorted = false
    end
    if not sorted then
        SortRows(incoming, compare)
    end
    local i, j = #logs, #incoming
    local k = i + j
    for n = i + 1, k do
        logs[n] = false
    end
    while j > 0 do
        if i > 0 and compare(incoming[j], logs[i]) then
            logs[k] = logs[i]
            i = i - 1
        else
            logs[k] = incoming[j]
            j = j - 1
        end
        k = k - 1
    end
    if #replacedRows > 0 then
        return nil
    end
    return i + 1
end

-- Function Options for parsing wire rows into this profile: the rename and
-- main swap history that lets an older fingerprint be recognised.
function LootProfile:PrepareMergeOptions(logTables, opts)
    opts = opts or {}
    if opts.profile == nil then
        opts = CopyTableShallow(opts)
        opts.profile = self
    end
    if opts.allowMainSwapFingerprintNormalize and SF.LootHelperIdentity then
        local lineageSource = {}
        for _, log in ipairs(self._lootLogs or {}) do
            lineageSource[#lineageSource + 1] = log
        end
        for _, t in ipairs(logTables) do
            lineageSource[#lineageSource + 1] = t
        end
        if SF.LootHelperIdentity.BuildMainSwapLineage
            and (type(opts.mainSwapLineage) ~= "table" or #opts.mainSwapLineage == 0)
        then
            local lineage = SF.LootHelperIdentity.BuildMainSwapLineage(lineageSource)
            if lineage and #lineage > 0 then
                opts = CopyTableShallow(opts)
                opts.mainSwapLineage = lineage
            end
        end
        if type(opts.orphanRewriteCandidates) ~= "table" or #opts.orphanRewriteCandidates == 0 then
            if SF.LootHelperIdentity.AttributedMemberIds then
                opts = CopyTableShallow(opts)
                opts.orphanRewriteCandidates = SF.LootHelperIdentity.AttributedMemberIds(lineageSource)
            end
        end
    end
    return opts
end

-- Function Merge a list of LootLog wire tables into this profile
-- Dedupe by logId; stable sort at the end; update logIndex + authorCounters.
-- @param logTables table array of LootLog wire tables
-- @param opts table|nil passed to LootLog.FromTable/ValidateTable.
--     parsed = rows already built from logTables, in history order.
-- @return number insertedLogs Number of logs newly inserted
function LootProfile:MergeLogTables(logTables, opts)
    if type(logTables) ~= "table" then return 0 end

    opts = opts or {}
    -- A background job may have parsed and sorted the rows already.
    local parsed = opts.parsed
    if not parsed then
        opts = self:PrepareMergeOptions(logTables, opts)
    end
    self._lootLogs = self._lootLogs or {}
    self._logIndex = self._logIndex or {}
    self._logById = self._logById or {}
    self._logPositionIndex = self._logPositionIndex or {}
    self._logFingerprintIndex = self._logFingerprintIndex or {}
    self._authorCounters = self._authorCounters or {}

    local inserted = 0
    local replaced = 0
    local dirtySort = false
    local identityDirty = false
    local controlDirty = false
    local mismatches = {}
    local insertedRcAwardKeys = {}
    local newRows = {}
    local Identity = SF.LootHelperIdentity
    local Derivation = SF.LootDerivation
    local replacedRows = {}
    local authorMax = {}

    for index, t in ipairs(logTables) do
        local log, err
        if parsed then
            log = parsed[index]
        else
            log, err = SF.LootLog.FromTable(t, opts)
        end
        if log then
            local id = log:GetID()
            local incomingFingerprint = log:GetFingerprint()
            if not self._logIndex[id] then
                self._logIndex[id] = true
                self._logById[id] = log
                self._logFingerprintIndex[id] = incomingFingerprint
                newRows[#newRows + 1] = log
                inserted = inserted + 1
                dirtySort = true
                local incomingEventType = log.GetEventType and log:GetEventType() or log._eventType
                if SF.LootHelperIdentity and SF.LootHelperIdentity.AffectsProjection
                    and SF.LootHelperIdentity.AffectsProjection(incomingEventType)
                then
                    identityDirty = true
                end

                -- Keep authorCounters synced to max seen
                local author = log:GetAuthor()
                local counter = log:GetCounter()
                if type(author) == "string" and IsSequentialLogCounter(counter) then
                    -- Once per author in this batch: it compares every author.
                    local prev = authorMax[author] or self:_LogicalAuthorCounterMax(author)
                    authorMax[author] = math.max(prev, counter)
                    if counter > prev then
                        self._authorCounters[author] = counter
                    elseif (self._authorCounters[author] or 0) < prev then
                        self._authorCounters[author] = prev
                    end
                end

                local eventType = log.GetEventType and log:GetEventType() or log._eventType
                local data = log.GetEventData and log:GetEventData() or log._data
                if Derivation and Derivation.IsControlType(eventType) then
                    controlDirty = true
                end
                if eventType == (SF.LootLogEventTypes and SF.LootLogEventTypes.RC_LOOT_COUNCIL)
                    and type(data) == "table"
                    and type(data.awardKey) == "string"
                    and data.awardKey ~= ""
                then
                    self._rcAwardIndex = self._rcAwardIndex or {}
                    self._rcAwardIndex[data.awardKey] = id
                    insertedRcAwardKeys[#insertedRcAwardKeys + 1] = data.awardKey
                end
            else
                local existingFingerprint = self._logFingerprintIndex[id]
                if existingFingerprint ~= incomingFingerprint then
                    mismatches[#mismatches + 1] = {
                        id = id,
                        author = log:GetAuthor(),
                        counter = log:GetCounter(),
                        localFingerprint = existingFingerprint,
                        remoteFingerprint = incomingFingerprint,
                    }

                    local previous = self._logById[id]
                    if opts.allowReplaceExisting and self:_ReplaceLogById(id, log) then
                        replaced = replaced + 1
                        dirtySort = true
                        replacedRows[#replacedRows + 1] = log
                        -- The row that went matters as much as the one that came:
                        -- two writers' rows can share an id and differ in type.
                        local both = { log, previous }
                        for i = 1, #both do
                            local row = both[i]
                            local rowType = row.GetEventType and row:GetEventType() or row._eventType
                            if SF.LootHelperIdentity and SF.LootHelperIdentity.AffectsProjection
                                and SF.LootHelperIdentity.AffectsProjection(rowType)
                            then
                                identityDirty = true
                            end
                            if Derivation and Derivation.IsControlType(rowType) then
                                controlDirty = true
                            end
                        end
                    end
                end
            end
        else
            if SF.Debug then
                SF.Debug:Warn("LootProfile", "Skipping invalid log table: %s", tostring(err))
            end
        end
    end

    if self._autoBisBackfill or self._autoBisScan then
        for i = 1, #newRows do
            self:_NoteRowForAutomaticBisBackfill(newRows[i])
        end
        for i = 1, #replacedRows do
            self:_NoteRowForAutomaticBisBackfill(replacedRows[i])
        end
    end
    if dirtySort then
        local function compare(a, b) return self:_CompareLogs(a, b) end
        self:_RefreshLogPositionIndex(self:_MergeOrdered(newRows, compare, replacedRows, parsed ~= nil))
        if #replacedRows > 0 then
            self:_MarkIntegritySummaryDirty()
        else
            self:_NoteRowsForSyncSummaries(newRows)
        end
        self:_NoteLootLogMutation()
        if type(self._causalDependents) == "table" and Identity and Identity.NoteLogCausalDependents then
            for i = 1, #newRows do
                Identity.NoteLogCausalDependents(self, newRows[i])
            end
        end
        if Derivation then
            if controlDirty then
                Derivation.InvalidateAuthority(self)
            end
            for i = 1, #newRows do
                Derivation.NoteRow(self, newRows[i], false)
            end
        end
        if Derivation then
            -- A small batch of sums and awards applies to the current view.
            -- Rows that change nothing by themselves are only judged for order,
            -- however many there are. Anything else is replayed in the
            -- background, as is any swapped row.
            local current = replaced == 0 and (not identityDirty
                or (self._identityProjection ~= nil and #newRows <= Derivation.MAX_TAIL_ROWS))
            if current then
                for i = 1, #newRows do
                    if not self:ApplyRowToView(newRows[i], false) then
                        current = false
                        break
                    end
                end
            end
            if not current then
                if Identity and Identity.MarkViewBehind then
                    Identity.MarkViewBehind(self)
                end
                if controlDirty and identityDirty then
                    self:ApplyControlRows()
                end
                if replaced > 0 then
                    Derivation.MarkStale(self)
                else
                    Derivation.MarkStale(self, { covered = true })
                end
            end
        end
    end

    return inserted, {
        inserted = inserted,
        replaced = replaced,
        mismatchCount = #mismatches,
        mismatches = mismatches,
        insertedRcAwardKeys = insertedRcAwardKeys,
    }
end

-- ========================================================================
-- Private/Helper Methods
-- ========================================================================

-- Function Normalize a profileId using NameUtil (if available)
-- @param string id ProfileId to normalize
-- @return string normalizedId
function LootProfile:_NormalizeId(id)
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        return SF.NameUtil.NormalizeNameRealm(id) or id
    end
    return id
end

-- Function Compare two profileIds for equality using NameUtil (if available)
-- @param string a ProfileId A
-- @param string b ProfileId B
-- @return boolean equal
function LootProfile:_SamePlayer(a, b)
    if SF.NameUtil and SF.NameUtil.SamePlayer then
        return SF.NameUtil.SamePlayer(a, b)
    end
    return a == b
end

-- Function Ensure memberById index is built
-- @param none
-- @return nil
function LootProfile:_EnsureMemberIndex()
    if self._memberById then return end
    self._memberById = {}

    for _, m in ipairs(self._members or {}) do
        local id = (m.GetFullIdentifier and m:GetFullIdentifier() or m.identifier)
        if type(id) == "string" and id ~= "" then
            self._memberById[id] = m
        end
    end
end

-- Function to ensure the owner is in the admin users list
-- @param none
-- @return nil
function LootProfile:_EnsureOwnerIsAdmin()
    self._adminUsers = self._adminUsers or {}
    for _, id in ipairs(self._adminUsers) do
        if SameMember(id, self._owner) then
            return
        end
    end
    table.insert(self._adminUsers, self._owner)
end

-- ========================================================================
-- Export to Namespace
-- ========================================================================
SF.LootProfile = LootProfile
SF.LootModes = {
	POINT_BASED = LOOT_MODE_POINT_BASED,
	REWARD_POT = LOOT_MODE_REWARD_POT,
}
SF.RewardPotDeductionTypes = {
	FLAT = DEDUCTION_TYPE_FLAT,
	PERCENT = DEDUCTION_TYPE_PERCENT,
}
