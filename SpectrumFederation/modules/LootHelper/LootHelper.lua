-- Grab the namespace
local addonName, SF = ...

-- Database Initialization for Loot Helper Module
-- @return: none
function SF:InitializeLootHelperDatabase()
    -- Initialize loot helper settings in main database if not present
    if not SpectrumFederationDB.lootHelper then
        SpectrumFederationDB.lootHelper = {
			enabled = false,
			showWindowOutsideRaid = false,
			lockLootWindow = false,
			showMembersNotInRaid = false,
			minimizedHeaderOpacity = 100,

			window = {},
            syncSession = {}, -- Active session snapshot persisted across /reload

            profiles = {},              -- Map: profileId -> LootProfile
            activeProfileId = nil       -- Active profile's stable ID
        }
        if SF.Debug then SF.Debug:Info("DATABASE", "Initialized loot helper database with profileId-based schema") end
    else
        if SF.Debug then SF.Debug:Info("DATABASE", "Loaded existing loot helper database") end
        
        -- Migration: Detect and convert legacy schema (no-op if already clean)
        SF:MigrateLootHelperSchema()

		local lh = SpectrumFederationDB.lootHelper
		if lh.enabled == nil then lh.enabled = false end
		if lh.showWindowOutsideRaid == nil then lh.showWindowOutsideRaid = false end
		if lh.lockLootWindow == nil then lh.lockLootWindow = false end
		if lh.showMembersNotInRaid == nil then lh.showMembersNotInRaid = false end
		if lh.minimizedHeaderOpacity == nil then lh.minimizedHeaderOpacity = 100 end

		if type(lh.window) ~= "table" then
			lh.window = {}
		end
		if type(lh.syncSession) ~= "table" then
			lh.syncSession = {}
		end
    end

    SF.lootHelperDB = SpectrumFederationDB.lootHelper

    -- Restore metatables for profiles/members/logs after SavedVariables load
    if SF.RehydrateLootHelperDB then
        SF:RehydrateLootHelperDB()
    end

    -- Maintain legacy pointer
    SF.lootHelperDB.activeProfile = nil
    if SF.lootHelperDB.activeProfileId then
        SF:SetActiveProfileById(SF.lootHelperDB.activeProfileId)
    end

    -- Initialize Loot Helper Communications
    if SF.LootHelperComm then
        SF.LootHelperComm:Init()
    end

    -- Guild Gossip reuses Comm readiness; does not require an active profile,
    -- Loot Helper UI, or raid session. Synthetic provider stays disabled.
    if SF.GuildGossip and SF.GuildGossip.Init then
        SF.GuildGossip.Init()
    end

	-- Loot Helper Window
	if SF.LootHelperWindow and SF.LootHelperWindow.Controller and SF.LootHelperWindow.Controller.Init then
		SF.LootHelperWindow.Controller:Init()
	end

end

-- Migrate legacy schema to profileId-based canonical schema
-- Handles legacy patterns from development:
-- 1. Array-style: profiles[1], profiles[2], ...
-- 2. Map-by-name: profiles["ProfileName"]
-- 3. Mixed: Both array and map entries
--
-- This is a one-time migration for development data only.
-- @return: none
function SF:MigrateLootHelperSchema()
    local db = SpectrumFederationDB.lootHelper
    if not db or not db.profiles then return end
    
    -- Detect if migration is needed
    local needsMigration = false
    local legacyProfiles = {}
    
    -- Check for array-style storage (numeric keys)
    for i, profile in ipairs(db.profiles) do
        if type(profile) == "table" and profile.GetProfileId then
            needsMigration = true
            table.insert(legacyProfiles, profile)
        end
    end
    
    -- Check for map-by-name storage (string keys that aren't profileIds)
    for key, profile in pairs(db.profiles) do
        if type(key) == "string" and type(profile) == "table" then
            -- ProfileId format: "p_" prefix + hex digits
            if not key:match("^p_%x+") and profile.GetProfileId then
                needsMigration = true
                table.insert(legacyProfiles, profile)
            end
        end
    end
    
    if not needsMigration then
        if SF.Debug then SF.Debug:Verbose("DATABASE", "Schema is already up-to-date") end
        return
    end
    
    if SF.Debug then SF.Debug:Info("DATABASE", "Migrating loot helper schema to profileId-based storage") end
    
    -- Build new map keyed by profileId
    local newProfiles = {}
    for _, profile in ipairs(legacyProfiles) do
        local profileId = profile:GetProfileId()
        if profileId then
            newProfiles[profileId] = profile
            if SF.Debug then
                SF.Debug:Verbose("DATABASE", "Migrated profile: %s (ID: %s)", 
                    profile:GetProfileName() or "Unknown", profileId)
            end
        else
            if SF.Debug then
                SF.Debug:Warn("DATABASE", "Skipping profile without profileId: %s", 
                    tostring(profile:GetProfileName()))
            end
        end
    end
    
    -- Replace old profiles table with new map
    db.profiles = newProfiles
    
    -- Migrate activeProfile (pointer) to activeProfileId, then restore pointer
    if db.activeProfile and type(db.activeProfile) == "table" and db.activeProfile.GetProfileId then
        local profileId = db.activeProfile:GetProfileId()
        if profileId then
            db.activeProfileId = profileId
            -- Keep pointer for backward compatibility with existing code
            db.activeProfile = newProfiles[profileId]
            if SF.Debug then
                SF.Debug:Info("DATABASE", "Migrated active profile: %s -> %s", 
                    db.activeProfile:GetProfileName() or "Unknown", profileId)
            end
        end
    elseif db.activeProfileId and newProfiles[db.activeProfileId] then
        -- Restore pointer if activeProfileId exists but pointer was nil
        db.activeProfile = newProfiles[db.activeProfileId]
    else
        -- Clear if neither field is valid
        db.activeProfile = nil
        db.activeProfileId = nil
    end
    
    if SF.Debug then SF.Debug:Info("DATABASE", "Schema migration complete: %d profiles", 
        SF:TableSize(newProfiles)) end
end

-- Rehydrate LootHelper database by restoring metatables to instances
-- Called after loading SavedVariables to restore class methods
-- @return: none
function SF:RehydrateLootHelperDB()
	local db = self.lootHelperDB
	if not db or type(db.profiles) ~= "table" then
		if SF.Debug then
			SF.Debug:Verbose("DATABASE", "RehydrateLootHelperDB: No profiles to rehydrate")
		end
		return
	end

	local profileCount = 0
	local memberCount = 0
	local logCount = 0

	for id, profile in pairs(db.profiles) do
		if type(profile) == "table" then
			profileCount = profileCount + 1

			-- Restore LootProfile methods
			if self.LootProfile and getmetatable(profile) ~= self.LootProfile then
				setmetatable(profile, self.LootProfile)
			end
			if type(profile.ClearTransientAutomaticBisBackfill) == "function" then
				profile:ClearTransientAutomaticBisBackfill()
			end

			if type(profile._EnsureRaidCheckConfig) == "function" then
				profile:_EnsureRaidCheckConfig()
			end
			if type(profile._EnsureRaidCheckEquipmentSnapshots) == "function" then
				profile:_EnsureRaidCheckEquipmentSnapshots()
			end

			-- Restore Member methods
			if type(profile._members) == "table" and self.Member then
				-- Helper function to extract member ID for deduplication
				-- Returns nil if no valid identifier found (member will be skipped)
				local function GetMemberId(m)
					if type(m.identifier) == "string" and m.identifier ~= "" then
						return m.identifier
					elseif type(m._identifier) == "string" and m._identifier ~= "" then
						return m._identifier
					else
						-- No valid identifier - log warning with member details
						if SF.Debug then
							SF.Debug:Warn("DATABASE", "Member has no valid identifier, skipping (type=%s, has_identifier=%s, has__identifier=%s)",
								type(m), tostring(m.identifier ~= nil), tostring(m._identifier ~= nil))
						end
						return nil
					end
				end
				
				-- Same character, whatever its capitalisation or realm spacing
				-- (NameUtil.SamePlayer semantics). Used only to match rows.
				local function MatchKey(memberId)
					local nameUtil = SF.NameUtil
					local normalized = nameUtil and nameUtil.NormalizeNameRealm(memberId)
					return (normalized or memberId):lower()
				end

				-- Array entries are the normal case
				local arrayLength = 0
				local arrayById = {}
				for i, m in ipairs(profile._members) do
					arrayLength = i
					if type(m) == "table" then
						if getmetatable(m) ~= self.Member then
							setmetatable(m, self.Member)
							memberCount = memberCount + 1
						end
						local memberId = GetMemberId(m)
						if memberId then
							arrayById[MatchKey(memberId)] = m
						end
					end
				end

				-- Older builds could store members as a map. Decide per profile by
				-- looking for members outside the array part. A profile can hold
				-- both, if a member was added before it was migrated. This must
				-- happen here: the identity projection below rebuilds _members
				-- from the array part only.
				local mapKeys = {}
				local hasMapMember = false
				for key, m in pairs(profile._members) do
					local inArray = type(key) == "number" and key >= 1 and key <= arrayLength and key % 1 == 0
					if not inArray then
						mapKeys[#mapKeys + 1] = key
						if type(m) == "table" and GetMemberId(m) then
							hasMapMember = true
						end
					end
				end

				if hasMapMember then
					table.sort(mapKeys, function(a, b) return tostring(a) < tostring(b) end)

					local members = {}
					for i = 1, arrayLength do
						members[i] = profile._members[i]
					end

					local migrated = 0
					for _, key in ipairs(mapKeys) do
						local m = profile._members[key]
						local memberId = type(m) == "table" and GetMemberId(m) or nil
						local matchKey = memberId and MatchKey(memberId)
						if matchKey and arrayById[matchKey] then
							-- The array entry is newer: keep it, adding anything only the old one has.
							local kept = arrayById[matchKey]
							local keptId = GetMemberId(kept)
							for field, value in pairs(m) do
								if rawget(kept, field) == nil then
									if field == "identifier" or field == "_identifier" then
										value = keptId
									end
									kept[field] = value
								end
							end
						elseif memberId then
							if getmetatable(m) ~= self.Member then
								setmetatable(m, self.Member)
							end
							members[#members + 1] = m
							arrayById[matchKey] = m
							migrated = migrated + 1
							memberCount = memberCount + 1
						end
					end
					profile._members = members
					-- A saved projection is keyed by the old rows: rebuild it.
					profile._identityProjection = nil

					if SF.Debug then
						SF.Debug:Info("DATABASE", "Profile %s: moved %d map-stored members into the member array",
							tostring(profile._profileName or profile._profileId), migrated)
					end
				end
			end

			-- Restore LootLog methods
			if type(profile._lootLogs) == "table" and self.LootLog then
				for i, log in ipairs(profile._lootLogs) do
					if type(log) == "table" and getmetatable(log) ~= self.LootLog then
						setmetatable(log, self.LootLog)
						logCount = logCount + 1
					end
				end
			end

			-- Rebuild indexes/counters if available
			if profile.RebuildLogIndex then
				profile:RebuildLogIndex({ reuseVerifiedFingerprintScan = true })
			end
			-- A saved view judges later rows by the dependency index too, which
			-- the call above drops: restore it while still loading.
			if profile._identityProjection and self.LootHelperIdentity
				and self.LootHelperIdentity.RebuildCausalDependents
			then
				self.LootHelperIdentity.RebuildCausalDependents(profile)
			end
			-- Upgrade path: a 1.5.4 bonus row is already stored, so merge
			-- dedupe will never insert it again. Followers scan here too.
			if profile.NormalizePersistedLegacyBonusRolls then
				profile:NormalizePersistedLegacyBonusRolls()
			end
			-- A missing or unfinished view is replayed in the background.
			if profile.ApplyIdentityProjection then
				profile:ApplyIdentityProjection()
			end
			if profile._derivedStale and self.LootDerivation then
				-- Not a new change: a job started just above is not restarted.
				self.LootDerivation.Request(profile, { covered = true })
			end
			profile:WarmSyncSummaries()
			-- Captures held during an import and not yet recorded.
			if self.LootHelperSync and self.LootHelperSync.ScheduleHeldCaptureRetry then
				self.LootHelperSync:ScheduleHeldCaptureRetry()
			end

			-- Ensure owner is admin if you added that helper
			if profile._EnsureOwnerIsAdmin then
				profile:_EnsureOwnerIsAdmin()
			end
			if profile._EnsureRewardPotConfig then
				profile:_EnsureRewardPotConfig()
			end
			if id == db.activeProfileId and profile.EnsureConsumables then
				profile:EnsureConsumables()
			else
				-- Inactive profiles are indexed the first time they are used.
				profile._consumableEventIds = nil
				profile._consumableIndexCount = nil
			end
		end
	end

	if SF.Debug then
		SF.Debug:Info("DATABASE", "Rehydrated %d profiles, %d members, %d logs", profileCount, memberCount, logCount)
	end
end

-- Helper: Count entries in a table (works for maps and arrays)
-- @param t table Table to count
-- @return number Count of entries
function SF:TableSize(t)
    if not t or type(t) ~= "table" then return 0 end
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count
end

-- Set the active loot profile by profileId (canonical method)
-- @param profileId (string) - Stable ID of the profile to set as active
-- @return (boolean) - true if set successfully, false otherwise
function SF:SetActiveProfileById(profileId)
    if type(profileId) ~= "string" or profileId == "" then
        if SF.Debug then
            SF.Debug:Warn("DATABASE", "SetActiveProfileById called with invalid profileId: %s", tostring(profileId))
        end
        return false
    end

    local profile = SF.lootHelperDB.profiles[profileId]
    if not profile then
        if SF.Debug then
            SF.Debug:Warn("DATABASE", "No loot profile found with ID '%s' to set as active", profileId)
        end
        SF.lootHelperDB.activeProfile = nil
        if SF.ConsumablesRuntime and SF.ConsumablesRuntime.OnProfileChanged then
            SF.ConsumablesRuntime:OnProfileChanged(nil)
        end
        return false
    end

    -- Deactivate all profiles first
    for _, prof in pairs(SF.lootHelperDB.profiles) do
        if prof.SetActive then
            prof:SetActive(false)
        end
    end
    
    -- Set target profile as active
    if profile.SetActive then
        profile:SetActive(true)
    end

    -- Update BOTH canonical ID and legacy pointer
    -- TODO: We should probably update code to only use one or the other
    SF.lootHelperDB.activeProfileId = profileId
    SF.lootHelperDB.activeProfile = profile

    if SF.Debug then
        SF.Debug:Info("DATABASE", "Set loot profile '%s' (ID: %s) as active", 
            profile:GetProfileName() or "Unknown", profileId)
    end

    if SF.ConsumablesRuntime and SF.ConsumablesRuntime.OnProfileChanged then
        SF.ConsumablesRuntime:OnProfileChanged(profile)
    end

    return true
end

-- Clear the active loot profile (used when deleting active profile)
-- @return nil
function SF:ClearActiveProfile()
    -- Deactivate all profiles
    for _, prof in pairs(SF.lootHelperDB.profiles) do
        if prof.SetActive then
            prof:SetActive(false)
        end
    end
    
    -- Clear both fields
    SF.lootHelperDB.activeProfileId = nil
    SF.lootHelperDB.activeProfile = nil

    if SF.ConsumablesRuntime and SF.ConsumablesRuntime.OnProfileChanged then
        SF.ConsumablesRuntime:OnProfileChanged(nil)
    end
    
    if SF.Debug then
        SF.Debug:Info("DATABASE", "Cleared active profile")
    end
end

-- Get the active loot profile
-- @return (LootProfile|nil) - Active profile instance or nil
function SF:GetActiveProfile()
    return SF.lootHelperDB and SF.lootHelperDB.activeProfile or nil
end

-- Legacy function to set the active loot profile by name
-- DEPRECATED: Use SetActiveProfileById instead (kept for transition period)
-- @param profileName (string) - Name of the profile to set as active
-- @return (boolean) - true if set successfully, false otherwise
function SF:SetActiveLootProfile(profileName)
    if SF.Debug then
        SF.Debug:Warn("DATABASE", "SetActiveLootProfile (name-based) is deprecated, use SetActiveProfileById")
    end

    -- Find profile by name
    for profileId, profile in pairs(SF.lootHelperDB.profiles) do
        if profile:GetProfileName() == profileName then
            return SF:SetActiveProfileById(profileId)
        end
    end

    if SF.Debug then
        SF.Debug:Warn("DATABASE", "No loot profile found with name '%s' to set as active", profileName)
    end
    return false
end

-- function to add a loot profile to the profiles database
-- @param lootProfile (LootProfile) - Instance of LootProfile to add
-- @return (boolean) - true if added successfully, false otherwise
function SF:AddLootProfileToDatabase(lootProfile)

    if getmetatable(lootProfile) ~= SF.LootProfile then
        if SF.Debug then
            SF.Debug:Warn("DATABASE", "Attempted to add invalid LootProfile instance: %s", tostring(lootProfile))
        end
        return false
    end

    local profileId = lootProfile:GetProfileId()
    if not profileId then
        if SF.Debug then
            SF.Debug:Warn("DATABASE", "Cannot add profile without profileId")
        end
        return false
    end

    -- Check if profile already exists
    if SF.lootHelperDB.profiles[profileId] then
        if SF.Debug then
            SF.Debug:Warn("DATABASE", "Loot profile with ID '%s' already exists in database", profileId)
        end
        return false
    end

    SF.lootHelperDB.profiles[profileId] = lootProfile
    if SF.Debug then
        SF.Debug:Info("DATABASE", "Added loot profile '%s' (ID: %s) to database", 
            lootProfile:GetProfileName(), profileId)
    end

    -- Set new profile as active
    local success = self:SetActiveProfileById(profileId)

    return success
end

-- Get profile options for dropdown/UI selection
-- @return (table) - Array of { value = profileId, label = profileName }
function SF:GetLootHelperProfileOptions()
	local out = {}
	local db = self.lootHelperDB
	if not db or type(db.profiles) ~= "table" then return out end

	for id, profile in pairs(db.profiles) do
		if type(profile) ~= "table" or not profile._sfConsumablesDeleteAfter then
			local name = id
			if type(profile) == "table" then
				if profile.GetProfileName then
					name = profile:GetProfileName()
				elseif profile._profileName then
					name = profile._profileName
				end
			end
			table.insert(out, { value = id, label = tostring(name) })
		end
	end

	table.sort(out, function(a, b)
		return tostring(a.label) < tostring(b.label)
	end)

	return out
end

-- Create a new loot helper profile
-- @param profileName (string) - Name for the new profile
-- @return (boolean, string|nil) - Success status and optional error message
function SF:CreateLootHelperProfile(profileName)
	profileName = tostring(profileName or ""):match("^%s*(.-)%s*$")
	if profileName == "" then return false, "Profile name cannot be empty." end
	if profileName:find("%.") then return false, "Profile name cannot contain '.'." end

	-- Enforce unique name (per your requirement)
	for _, prof in pairs(self.lootHelperDB.profiles or {}) do
		local n = (prof and prof.GetProfileName and prof:GetProfileName()) or (prof and prof._profileName)
		if n == profileName then
			if SF.Debug then
				SF.Debug:Warn("DATABASE", "Cannot create profile - name already exists: %s", profileName)
			end
			return false, "A profile with that name already exists."
		end
	end

	if not self.LootProfile or not self.LootProfile.new then
		if SF.Debug then
			SF.Debug:Error("DATABASE", "LootProfile class not loaded")
		end
		return false, "LootProfile class not loaded."
	end

	local p = self.LootProfile.new(profileName)
	if not p then
		if SF.Debug then
			SF.Debug:Error("DATABASE", "Failed to create profile instance for: %s", profileName)
		end
		return false, "Failed to create profile."
	end

	local ok = self:AddLootProfileToDatabase(p)
	if not ok then
		if SF.Debug then
			SF.Debug:Error("DATABASE", "Failed to add profile to database: %s", profileName)
		end
		return false, "Failed to add profile to database."
	end

	if SF.Debug then
		SF.Debug:Info("DATABASE", "Created new profile: %s (ID: %s)", profileName, p:GetProfileId())
	end

	return true
end

-- Copy the active profile's Raid Consumables configuration onto a new profile.
-- Members, loot logs, points, and other profile history stay on the source.
-- @param newName string Name for the new profile
-- @return boolean success
-- @return string|nil errMsg
function SF:DuplicateLootHelperProfile(newName)
	local source = self:GetActiveProfile()
	if not source then
		return false, "No active profile."
	end

	local Imp = SF.LootHelperImpersonation
	local allowed = false
	if Imp and Imp.IsEffectiveLocalAdmin then
		allowed = Imp:IsEffectiveLocalAdmin(source) and true or false
	elseif source.IsCurrentUserAdmin then
		allowed = source:IsCurrentUserAdmin() and true or false
	end
	if not allowed then
		return false, "Only a profile admin can copy Raid Consumables configuration."
	end

	local trimmed = tostring(newName or ""):match("^%s*(.-)%s*$")
	local ok, err = self:CreateLootHelperProfile(trimmed)
	if not ok then
		return false, err
	end

	local created = nil
	for _, prof in pairs(self.lootHelperDB.profiles or {}) do
		local name = prof.GetProfileName and prof:GetProfileName()
		if name == trimmed then
			created = prof
		end
	end
	if not created then
		return false, "Failed to find the new profile."
	end

	if SF.Consumables and SF.Consumables.CopyConfiguration then
		SF.Consumables.CopyConfiguration(source, created)
	end
	if created.GetProfileId then
		self:SetActiveProfileById(created:GetProfileId())
	end
	return true
end

-- Function Forget what is kept outside a profile for it, once its deletion is
-- final: captures saved during its import, and rows an import still holds.
function SF:DiscardHeldProfileWork(profileId)
	local db = self.lootHelperDB
	if db and db.heldCaptures then
		db.heldCaptures[profileId] = nil
	end
	local sync = self.LootHelperSync
	local record = sync and sync.importing and sync.importing[profileId]
	if record then
		record.discarded = true
	end
end

-- Delete a loot helper profile by ID
-- @param profileId (string) - Profile ID to delete
-- @return (boolean, string|nil) - Success status and optional error message
function SF:DeleteLootHelperProfile(profileId)
	if type(profileId) ~= "string" or profileId == "" then
		if SF.Debug then
			SF.Debug:Warn("DATABASE", "Cannot delete profile - invalid profileId: %s", tostring(profileId))
		end
		return false, "Invalid profile id."
	end

	local db = self.lootHelperDB
	if not db or not db.profiles or not db.profiles[profileId] then
		if SF.Debug then
			SF.Debug:Warn("DATABASE", "Cannot delete profile - not found: %s", profileId)
		end
		return false, "Profile not found."
	end

	local profile = db.profiles[profileId]
	local runtime = SF.ConsumablesRuntime
	if runtime and runtime.DeferProfileDelete and runtime:DeferProfileDelete(profile) then
		if db.activeProfileId == profileId then
			self:ClearActiveProfile()
			local opts = self:GetLootHelperProfileOptions()
			if #opts > 0 then
				self:SetActiveProfileById(opts[1].value)
			end
		end
		if SF.Debug then
			SF.Debug:Info("DATABASE", "Deferred profile delete until raid supplies finish: %s", profileId)
		end
		return true
	end

	local profileName = profile:GetProfileName()
	db.profiles[profileId] = nil
	self:DiscardHeldProfileWork(profileId)

	if SF.Debug then
		SF.Debug:Info("DATABASE", "Deleted profile: %s (ID: %s)", profileName or "Unknown", profileId)
	end

	-- If we deleted the active profile, pick a new one or nil
	if db.activeProfileId == profileId then
		self:ClearActiveProfile()

		-- Pick first sorted option (nice UX, minimal logic)
		local opts = self:GetLootHelperProfileOptions()
		if #opts > 0 then
			self:SetActiveProfileById(opts[1].value)
			if SF.Debug then
				SF.Debug:Info("DATABASE", "Auto-selected new active profile: %s", opts[1].label)
			end
		else
			if SF.Debug then
				SF.Debug:Info("DATABASE", "No profiles remaining after deletion")
			end
		end
	end

	return true
end

-- Rename the active loot helper profile
-- @param newName (string) - New name for the profile
-- @return (boolean, string|nil) - Success status and optional error message
function SF:RenameActiveLootHelperProfile(newName)
	local p = self:GetActiveProfile()
	if not p then
		if SF.Debug then
			SF.Debug:Warn("DATABASE", "Cannot rename - no active profile")
		end
		return false, "No active profile."
	end

	local Imp = SF.LootHelperImpersonation
	local canRename
	if Imp and Imp.IsEffectiveLocalAdmin then
		canRename = Imp:IsEffectiveLocalAdmin(p)
	elseif p.IsCurrentUserAdmin then
		canRename = p:IsCurrentUserAdmin()
	else
		canRename = false
	end
	if not canRename then
		if SF.Debug then
			SF.Debug:Warn("DATABASE", "Cannot rename - effective local admin required")
		end
		return false, "You must be an admin to rename this profile."
	end

	local oldName = p:GetProfileName()
	newName = tostring(newName or ""):match("^%s*(.-)%s*$")
	if newName == "" then return false, "Profile name cannot be empty." end
	if newName:find("%.") then return false, "Profile name cannot contain '.'." end

	-- Unique name enforcement
	for _, prof in pairs(self.lootHelperDB.profiles or {}) do
		if prof ~= p then
			local n = (prof and prof.GetProfileName and prof:GetProfileName()) or (prof and prof._profileName)
			if n == newName then
				if SF.Debug then
					SF.Debug:Warn("DATABASE", "Cannot rename - name already exists: %s", newName)
				end
				return false, "A profile with that name already exists."
			end
		end
	end

	if p.SetProfileName then
		p:SetProfileName(newName)
		
		if SF.Debug then
			SF.Debug:Info("DATABASE", "Renamed profile: %s -> %s (ID: %s)", oldName, newName, p:GetProfileId())
		end
		return true
	end

	if SF.Debug then
		SF.Debug:Error("DATABASE", "Cannot rename - profile missing SetProfileName method")
	end
	return false, "Active profile cannot be renamed (missing SetProfileName)."
end

-- Add an admin to the active loot helper profile
-- @param memberId (string) - Member ID to add as admin
-- @return (boolean, string|nil) - Success status and optional error message
function SF:AddAdminToActiveLootHelperProfile(memberId)
	if SF.Debug then
		SF.Debug:Info("LOOTHELPER", "AddAdminToActiveLootHelperProfile called with memberId: %s", tostring(memberId))
	end
	
	local p = self:GetActiveProfile()
	if not p then 
		if SF.Debug then
			SF.Debug:Warn("LOOTHELPER", "No active profile")
		end
		return false, "No active profile." 
	end
	
	if not p.AddAdminMemberId then 
		if SF.Debug then
			SF.Debug:Warn("LOOTHELPER", "Profile missing AddAdminMemberId method")
		end
		return false, "Profile missing AddAdminMemberId." 
	end
	
	local ok, err = p:AddAdminMemberId(memberId)
	if SF.Debug then
		SF.Debug:Info("LOOTHELPER", "AddAdminMemberId returned: ok=%s, err=%s", tostring(ok), tostring(err))
	end
	return ok, err
end

-- Remove an admin from the active loot helper profile
-- @param memberId (string) - Member ID to remove from admins
-- @return (boolean, string|nil) - Success status and optional error message
function SF:RemoveAdminFromActiveLootHelperProfile(memberId)
	local p = self:GetActiveProfile()
	if not p then return false, "No active profile." end
	if not p.RemoveAdminMemberId then return false, "Profile missing RemoveAdminMemberId." end
	return p:RemoveAdminMemberId(memberId)
end

-- Transfer all member history from one member to another in the active profile
-- @param sourceMemberId (string) - Member ID to transfer history from
-- @param targetMemberId (string) - Member ID to transfer history to
-- @return (boolean, string|nil) - Success status and optional error message
function SF:TransferMemberHistoryInActiveLootHelperProfile()
	return false, "Main Swap has been replaced by Linked Characters."
end

function SF:LinkCharactersInActiveLootHelperProfile(memberA, memberB)
	local p = self:GetActiveProfile()
	if not p then return false, "No active profile." end
	if not p.LinkCharacters then return false, "Profile missing LinkCharacters." end
	return p:LinkCharacters(memberA, memberB)
end

function SF:UnlinkCharacterInActiveLootHelperProfile(memberId)
	local p = self:GetActiveProfile()
	if not p then return false, "No active profile." end
	if not p.UnlinkCharacter then return false, "Profile missing UnlinkCharacter." end
	return p:UnlinkCharacter(memberId)
end

-- Reset all loot helper settings (dangerous operation)
-- @return (boolean, string|nil) - Success status and optional error message
function SF:ResetAllLootHelperSettings()
	local db = self.lootHelperDB
	if not db then
		if SF.Debug then
			SF.Debug:Error("DATABASE", "Cannot reset - LootHelper DB not initialized")
		end
		return false, "LootHelper DB not initialized."
	end

	local profileCount = 0
	for _ in pairs(db.profiles or {}) do
		profileCount = profileCount + 1
	end

	db.heldCaptures = nil
	if self.LootHelperSync and self.LootHelperSync.CancelProfileImports then
		self.LootHelperSync:CancelProfileImports()
	end
	db.profiles = {}
	db.activeProfileId = nil
	db.activeProfile = nil

	-- Account-local window opacity is not profile data; restore the schema default
	-- and refresh a live minimized window through the SettingsStore path when available.
	local defaultOpacity = 100
	if SF.SettingsSchema
		and SF.SettingsSchema.DEFAULTS
		and SF.SettingsSchema.DEFAULTS.lootHelper
		and SF.SettingsSchema.DEFAULTS.lootHelper.minimizedHeaderOpacity ~= nil
	then
		defaultOpacity = SF.SettingsSchema.DEFAULTS.lootHelper.minimizedHeaderOpacity
	end
	-- Require an initialized store (Store.db). A loaded-but-uninitialized SettingsStore
	-- must not crash Reset All in tests or early-init paths.
	local store = SF.SettingsStore
	local storeReady = store
		and type(store.Set) == "function"
		and type(store.db) == "table"
	if storeReady then
		store:Set("lootHelper.minimizedHeaderOpacity", defaultOpacity)
	else
		db.minimizedHeaderOpacity = defaultOpacity
		local window = SF.LootHelperWindow and SF.LootHelperWindow.Window
		if window and window.ApplyMinimizedOpacity then
			window:ApplyMinimizedOpacity()
		end
	end

	if SF.Debug then
		SF.Debug:Info("DATABASE", "Reset all loot helper settings - cleared %d profiles", profileCount)
	end

	return true
end
