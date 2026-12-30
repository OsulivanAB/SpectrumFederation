-- This file contains the Member class for loot profile members
--
-- Point System:
-- Each member has a point balance and 16 armor slots (Head, Shoulder, etc.)
-- Each armor slot can only be "used" once - meaning a member can only spend ONE point on each slot
-- When a slot is toggled to true, the member has used their point for that specific armor piece
-- When a slot is false, the member has not yet used their point for that armor piece
-- This tracks which armor pieces each member has received/claimed

-- Grab the namespace
local addonName, SF = ...

-- Define valid member roles (enforce these two options)
local MEMBER_ROLES = {
    ADMIN = "admin",
    MEMBER = "member"
}
local EQUIPMENT_AWARD_POINT_COST = 1

-- Define all armor slot names (for type safety and easy reference)
local ARMOR_SLOTS = {
    HEAD = "Head",
    SHOULDER = "Shoulder",
    NECK = "Neck",
    BACK = "Back",
    CHEST = "Chest",
    BRACERS = "Bracers",
    WEAPON = "Weapon",
    OFFHAND = "OffHand",
    HANDS = "Hands",
    BELT = "Belt",
    PANTS = "Pants",
    BOOTS = "Boots",
    RING1 = "Ring1",
    RING2 = "Ring2",
    TRINKET1 = "Trinket1",
    TRINKET2 = "Trinket2"
}

-- Local helper function to convert RGB (0-1 range) to hex color code
local function RGBToHex(r, g, b)
	r = math.max(0, math.min(1, tonumber(r) or 1))
	g = math.max(0, math.min(1, tonumber(g) or 1))
	b = math.max(0, math.min(1, tonumber(b) or 1))
	return ("|cff%02x%02x%02x"):format(
		math.floor(r * 255 + 0.5),
		math.floor(g * 255 + 0.5),
		math.floor(b * 255 + 0.5)
	)
end

local function NormalizeClassToken(class)
    if type(class) ~= "string" or class == "" then
        return nil
    end
    local normalized = class:upper():gsub("[%s%-%_]", "")
    if normalized == "" then
        return nil
    end
    return normalized
end

local SYNC_REBUILD_NOTE = "state will be reconciled from logs via sync rebuild"

local function CanCurrentUserEditActiveProfile(profile)
    if type(profile) ~= "table" then
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "No owning profile is available for member mutation")
        end
        return false
    end

    local Imp = SF.LootHelperImpersonation
    if Imp and Imp.IsEffectiveLocalAdmin then
        if not Imp:IsEffectiveLocalAdmin(profile) then
            if SF.Debug then
                SF.Debug:Warn("MEMBER", "Current user is not an effective local admin; cannot change member state")
            end
            return false
        end
        return true
    end

    if type(profile.IsCurrentUserAdmin) ~= "function" then
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "Profile does not support IsCurrentUserAdmin; cannot change member state")
        end
        return false
    end

    if not profile:IsCurrentUserAdmin() then
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "Current user is not an admin in owning profile; cannot change member state")
        end
        return false
    end

    return true
end

local function AddLootLogToActiveProfile(logEntry, opts)
    local profile = opts and opts.profile
    if profile and type(profile.AddLootLog) == "function" then
        local addOpts = nil
        if opts and (opts.skipBroadcast or opts.skipPermission) then
            addOpts = {
                skipBroadcast = opts.skipBroadcast,
                skipPermission = opts.skipPermission,
            }
        end
        profile:AddLootLog(logEntry, addOpts)
        return true
    end

    if SF.Debug then
        SF.Debug:Error("MEMBER", "Owning profile is required to persist member mutation log")
    end
    return false
end

local function SameMemberId(a, b)
    if type(a) ~= "string" or type(b) ~= "string" then return false end
    if SF.NameUtil and SF.NameUtil.SamePlayer then
        return SF.NameUtil.SamePlayer(a, b)
    end
    return a == b
end

local function ProfileOwnerId(profile)
    if type(profile) ~= "table" then return nil end
    if type(profile.GetOwnerId) == "function" then
        return profile:GetOwnerId()
    end
    return profile._owner
end

local function LogNumber(log, getter, field)
    if type(log) ~= "table" then return 0 end
    local value = log[field]
    if type(log[getter]) == "function" then
        value = log[getter](log)
    end
    return tonumber(value) or 0
end

local function LogText(log, getter, field)
    if type(log) ~= "table" then return "" end
    local value = log[field]
    if type(log[getter]) == "function" then
        value = log[getter](log)
    end
    if value == nil then return "" end
    return tostring(value)
end

-- Same order as LootProfile:_CompareLogs: timestamp, author, counter, id.
local function CompareHistoryLogs(a, b)
    local aTime = LogNumber(a, "GetTimestamp", "_timestamp")
    local bTime = LogNumber(b, "GetTimestamp", "_timestamp")
    if aTime ~= bTime then
        return aTime < bTime
    end
    local aAuthor = LogText(a, "GetAuthor", "_author")
    local bAuthor = LogText(b, "GetAuthor", "_author")
    if aAuthor ~= bAuthor then
        return aAuthor < bAuthor
    end
    local aCounter = LogNumber(a, "GetCounter", "_counter")
    local bCounter = LogNumber(b, "GetCounter", "_counter")
    if aCounter ~= bCounter then
        return aCounter < bCounter
    end
    return LogText(a, "GetID", "_id") < LogText(b, "GetID", "_id")
end

local function LogEventData(log)
    if type(log) ~= "table" then return nil end
    if type(log.GetEventData) == "function" then
        local data = log:GetEventData()
        if type(data) == "table" then
            return data
        end
    end
    if type(log._data) == "table" then
        return log._data
    end
    return nil
end

local function HistoryAdminEffect(log, memberId)
    local data = LogEventData(log)
    if type(data) ~= "table" or type(data.member) ~= "string" then return nil end
    if not SameMemberId(data.member, memberId) then return nil end
    local eventType = LogText(log, "GetEventType", "_eventType")
    local types = SF.LootLogEventTypes or {}
    local added = types.ADMIN_ADDED or "ADMIN_ADDED"
    local removed = types.ADMIN_REMOVED or "ADMIN_REMOVED"
    local roleChange = types.ROLE_CHANGE or "ROLE_CHANGE"
    if eventType == added then return "grant" end
    if eventType == removed then return "revoke" end
    if eventType == roleChange and data.newRole == MEMBER_ROLES.ADMIN then return "grant" end
    if eventType == roleChange and data.newRole == MEMBER_ROLES.MEMBER then return "revoke" end
    return nil
end

-- True when sorted history, including this new row, ends by granting admin.
-- False when it ends in a revoke. Nil when this row is not an admin effect.
local function SortedHistoryGrantsAdmin(profile, memberId, candidateLog)
    if HistoryAdminEffect(candidateLog, memberId) == nil then return nil end
    local source = nil
    if type(profile.GetLootLogs) == "function" then
        source = profile:GetLootLogs()
    elseif type(profile._lootLogs) == "table" then
        source = profile._lootLogs
    end
    local logs = {}
    local included = false
    if type(source) == "table" then
        for i = 1, #source do
            logs[#logs + 1] = source[i]
            if source[i] == candidateLog then
                included = true
            end
        end
    end
    if not included then
        logs[#logs + 1] = candidateLog
    end
    table.sort(logs, CompareHistoryLogs)
    local saw = false
    local granted = false
    for i = 1, #logs do
        local state = HistoryAdminEffect(logs[i], memberId)
        if state == "grant" then
            saw = true
            granted = true
        elseif state == "revoke" then
            saw = true
            granted = false
        end
    end
    if not saw then return nil end
    return granted
end

-- Fallback when identity projection is not loaded. AddLootLog inserts the
-- ROLE_CHANGE and, in production, replays canonical admins first. A same-second
-- grant can sort after the new row. Session reconcile reads _adminUsers, so
-- this fallback applies the last effect in history order rather than treating
-- the new row as final. The profile owner stays an admin. Do not use it to
-- overwrite a projection: a sourced ADMIN_ADDED is conditional there.
local function ApplyRoleChangeToCanonicalAdmins(profile, memberId, newRole, candidateLog)
    if type(profile) ~= "table" or type(memberId) ~= "string" or memberId == "" then
        return
    end
    local owner = ProfileOwnerId(profile)
    if newRole == MEMBER_ROLES.MEMBER and type(owner) == "string" and SameMemberId(owner, memberId) then
        return
    end
    local granted = SortedHistoryGrantsAdmin(profile, memberId, candidateLog)
    if granted == nil then
        granted = (newRole == MEMBER_ROLES.ADMIN)
    end
    local admins = profile._adminUsers
    if type(admins) ~= "table" then
        admins = {}
        profile._adminUsers = admins
    end
    if not granted then
        for i = #admins, 1, -1 do
            if SameMemberId(admins[i], memberId) then
                table.remove(admins, i)
            end
        end
        return
    end
    for i = 1, #admins do
        if SameMemberId(admins[i], memberId) then
            return
        end
    end
    admins[#admins + 1] = memberId
    table.sort(admins)
end

local function AttachIdentityArmorScope(profile, eventData)
    if type(profile) ~= "table" or type(eventData) ~= "table" then
        return
    end
    local Identity = SF.LootHelperIdentity
    local group
    if profile.GetIdentityMembers then
        group = profile:GetIdentityMembers(eventData.member)
    elseif Identity and Identity.ComponentMembers then
        group = Identity.ComponentMembers(profile._lootLogs, eventData.member, profile._identityProjection)
    end
    if type(group) == "table" and #group >= 2 then
        eventData.scope = "identity"
        eventData.identityMembers = (Identity and Identity.SortedUnique and Identity.SortedUnique(group)) or group
    end
end

-- Member class definition
local Member = {}
Member.__index = Member

-- Constructor: Create a new member instance
-- @param identifier (string) - Full character identifier in "Name-Realm" format
-- @param role (string, optional) - Member role ("admin" or "member", defaults to "member")
-- @param class (string, optional) - WoW class name (e.g., "WARRIOR", "PALADIN"), must match SF.WOW_CLASSES keys
-- @return Member instance
function Member.new(identifier, role, class)
    -- Create new instance with metatable
    local instance = setmetatable({}, Member)
    
    -- Normalize identifier using NameUtil if available
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        identifier = SF.NameUtil.NormalizeNameRealm(identifier) or identifier
    end
    
    -- Set default properties
    instance.identifier = identifier or ""
    
    -- Validate and set role (default to "member")
    if role and (role == MEMBER_ROLES.ADMIN or role == MEMBER_ROLES.MEMBER) then
        instance.role = role
    else
        instance.role = MEMBER_ROLES.MEMBER
    end
    
    -- Validate and set class (must exist in SF.WOW_CLASSES)
    local normalizedClass = NormalizeClassToken(class)
    if normalizedClass and SF.WOW_CLASSES and SF.WOW_CLASSES[normalizedClass] then
        instance.class = normalizedClass
    else
        instance.class = nil  -- Unknown or not specified
        if class and SF.Debug then
            SF.Debug:Warn("MEMBER", "Invalid class '%s' provided for member %s", tostring(class), identifier)
        end
    end

    local n, r = instance.identifier:match("^(.-)%-(.-)$")
    instance.member_name = n or instance.identifier
    instance.name = instance.member_name
    instance.member_realm = r or ""
    instance.className = instance.class
    
    instance.pointBalance = 0
    instance.attendanceBalance = 0
    instance.specId = nil
    instance.most_recent_pre_raid_check_whisper = nil
    instance.most_recent_raid_check_whisper = nil
    
    -- Initialize armor dictionary with all slots
    -- Each slot tracks whether the member has used their ONE point for that armor piece
    -- false = point not yet used for this slot, true = point has been used for this slot
    instance.armor = {
        Head = false,
        Shoulder = false,
        Neck = false,
        Back = false,
        Chest = false,
        Bracers = false,
        Weapon = false,
        OffHand = false,
        Hands = false,
        Belt = false,
        Pants = false,
        Boots = false,
        Ring1 = false,
        Ring2 = false,
        Trinket1 = false,
        Trinket2 = false
    }
    
    if SF.Debug then
        SF.Debug:Verbose("MEMBER", "Created new member: %s (role: %s)", instance:GetFullIdentifier(), instance.role)
    end
    
    return instance
end

-- Export the Member class and roles to the SF namespace
SF.Member = Member
SF.MemberRoles = MEMBER_ROLES
SF.ArmorSlots = ARMOR_SLOTS

-- Also attach constants to Member class for easy access
Member.MEMBER_ROLES = MEMBER_ROLES
Member.ARMOR_SLOTS = ARMOR_SLOTS

-- Function to update Member Role
-- @param newRole (string) - Use SF.MemberRoles.ADMIN or SF.MemberRoles.MEMBER
-- @param opts table|nil Must include opts.profile
-- @return success (boolean) - True if role updated, false otherwise
function Member:SetRole(newRole, opts)
    opts = opts or {}
    if not CanCurrentUserEditActiveProfile(opts.profile) then
        return false
    end
    
    if newRole == MEMBER_ROLES.ADMIN or newRole == MEMBER_ROLES.MEMBER then
        local logEventType = SF.LootLogEventTypes.ROLE_CHANGE
        local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
        logEventData.member = self:GetFullIdentifier()
        logEventData.newRole = newRole
        local logEntry = SF.LootLog.new(logEventType, logEventData, { profile = opts.profile })
        if not logEntry then
            SF:PrintError("Failed to create loot log entry for role change.")
            if SF.Debug then
                SF.Debug:Error("MEMBER", "Failed to create loot log entry for role change for %s", self:GetFullIdentifier())
            end
            return false
        end

        if not AddLootLogToActiveProfile(logEntry, opts) then
            return false
        end

        local oldRole = self.role
        -- Production AddLootLog already ran Identity.ApplyCanonicalAdmins,
        -- which honors sourced grants. A second grant/revoke scan would put
        -- a rejected ADMIN_ADDED back into _adminUsers.
        local identity = SF.LootHelperIdentity
        if not (type(identity) == "table" and type(identity.ApplyCanonicalAdmins) == "function") then
            ApplyRoleChangeToCanonicalAdmins(opts.profile, self:GetFullIdentifier(), newRole, logEntry)
        end
        local stillAdmin = false
        local admins = opts.profile and opts.profile._adminUsers
        if type(admins) == "table" then
            for i = 1, #admins do
                if SameMemberId(admins[i], self:GetFullIdentifier()) then
                    stillAdmin = true
                    break
                end
            end
        end
        self.role = stillAdmin and MEMBER_ROLES.ADMIN or MEMBER_ROLES.MEMBER

        -- The writer does not receive its own NEW_LOG, and a duplicate echo
        -- returns before live revocation routing. Reconcile here, as local
        -- admin add and remove already do, so helper routes and revoked
        -- coordinators update on this client.
        local sync = SF.LootHelperSync
        local profile = opts.profile
        if sync and type(sync.ReconcileSessionAuthorization) == "function"
            and profile and type(profile.GetProfileId) == "function"
        then
            local reason = stillAdmin and "local_role_promoted" or "local_role_demoted"
            sync:ReconcileSessionAuthorization(profile:GetProfileId(), reason)
        end

        if SF.Debug then
            SF.Debug:Info("MEMBER", "%s role changed: %s -> %s", self:GetFullIdentifier(), oldRole, self.role)
        end
        return true
    else
        SF:PrintError("Invalid role specified. Role not changed.")
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "Invalid role change attempted for %s: %s", self:GetFullIdentifier(), tostring(newRole))
        end
        return false
    end
end

-- Function to get Members full identifier (Name-Realm)
-- @return (string) - Full identifier
function Member:GetFullIdentifier()
    return self.identifier
end

-- Get the WoW class for this member
-- @return string|nil - Class name (e.g., "WARRIOR") or nil if not set
function Member:GetClass()
    return self.class
end

-- Wrapper for GetClass (lowercase alias for convenience)
-- @return string|nil - Class name (e.g., "WARRIOR") or nil if not set
function Member:getClass()
	return self:GetClass()
end

-- Get the color code for this member's class
-- @return table|nil - Color table with r, g, b fields (0-1 range) or nil if class not set
function Member:GetClassColor()
    if not self.class or not SF.WOW_CLASSES then
        return nil
    end
    local classData = SF.WOW_CLASSES[self.class]
    if classData and classData.colorCode then
        return classData.colorCode
    end
    return nil
end

-- Get the hex color code string for this member's class (WoW color format)
-- @return string - Hex color code in WoW format (e.g., "|cffC79C6E") or white if class not set
function Member:GetClassColorCode()
	local c = self:GetClassColor()
	if type(c) == "table" then
		return RGBToHex(c.r, c.g, c.b)
	end
	return "|cffffffff"
end

-- Get the texture file path for this member's class icon
-- @return string|nil - Texture file path or nil if class not set
function Member:GetClassTexture()
    if not self.class or not SF.WOW_CLASSES then
        return nil
    end
    local classData = SF.WOW_CLASSES[self.class]
    if classData and classData.textureFile then
        return classData.textureFile
    end
    return nil
end

-- Function to get the current point balance
-- @return (number) - Current point balance
function Member:GetPointBalance()
    return self.pointBalance
end

-- Function to get the current attendance balance
-- @return (number) - Current attendance balance
function Member:GetAttendanceBalance()
    return tonumber(self.attendanceBalance) or 0
end

function Member:GetSpecId()
    return tonumber(self.specId)
end

function Member:GetMostRecentPreRaidCheckWhisper()
    return tonumber(self.most_recent_pre_raid_check_whisper) or nil
end

function Member:GetMostRecentRaidCheckWhisper()
    return tonumber(self.most_recent_raid_check_whisper) or nil
end

function Member:MarkPreRaidCheckWhisperSent(timestamp)
    self.most_recent_pre_raid_check_whisper = tonumber(timestamp) or time()
end

function Member:MarkRaidCheckWhisperSent(timestamp)
    self.most_recent_raid_check_whisper = tonumber(timestamp) or time()
end

-- Function to get all armor slot statuses
-- @return (table) - Dictionary of armor slots with boolean values
function Member:GetArmorStatuses()
    return self.armor
end

-- Function to check if member is an admin
-- @return (boolean) - True if admin, false otherwise
function Member:IsAdmin()
    return self.role == MEMBER_ROLES.ADMIN
end

-- Function to increment point balance by 1
-- @return (boolean) - True if successful, false otherwise
function Member:IncrementPoints(opts)
    if not CanCurrentUserEditActiveProfile(opts and opts.profile) then
        return false
    end
    
    -- Create Log Entry for point increment
	local logEventType = SF.LootLogEventTypes.POINT_CHANGE
	local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
	logEventData.member = self:GetFullIdentifier()
	logEventData.change = SF.LootLogPointChangeTypes.INCREMENT
    if opts and opts.amount ~= nil then
        logEventData.amount = tonumber(opts.amount) or 1
    end
	if opts and opts.reason then
		logEventData.reason = opts.reason
	end

	local logOpts = {}
	if opts and opts.profile then
		logOpts.profile = opts.profile
	end
	if opts and opts.logAuthor then
		logOpts.author = opts.logAuthor
	end
	if opts and opts.timestamp then
		logOpts.timestamp = opts.timestamp
	end
	local logEntry = SF.LootLog.new(logEventType, logEventData, logOpts)
    -- Validate logEntry creation
    if not logEntry then
        SF:PrintError("Failed to create loot log entry for point increment.")
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create loot log entry for point increment for %s", self:GetFullIdentifier())
        end
        return false
    end

    local amount = SF.LootLog.GetPointChangeAmount(logEventData)
    local oldBalance = self.pointBalance
    self.pointBalance = self.pointBalance + amount
    if SF.Debug then
        local delta = self.pointBalance - oldBalance
        SF.Debug:Info("SYNC_POINTS", "Increment action (mode=apply_delta member=%s old=%s delta=%s new=%s)",
            self:GetFullIdentifier(), tostring(oldBalance), tostring(delta), tostring(self.pointBalance))
    end

    -- Add Log Entry to Loot Profile Table
    AddLootLogToActiveProfile(logEntry, opts)
    
    if SF.Debug then
        SF.Debug:Verbose("MEMBER", "%s points incremented: %s -> %s", self:GetFullIdentifier(), tostring(oldBalance), tostring(self.pointBalance))
        SF.Debug:Verbose("SYNC_POINTS", "Increment action (mode=recompute_on_sync member=%s note=%s)",
            self:GetFullIdentifier(), SYNC_REBUILD_NOTE)
    end
    return true
end

-- Function to decrement point balance by 1
-- Allows negative values (point debt) for edge cases like accidental gear awards
-- @param metadata table|nil Optional log metadata
-- @return (boolean) - True if successful, false otherwise
function Member:DecrementPoints(metadata)
    metadata = metadata or {}

    if not CanCurrentUserEditActiveProfile(metadata.profile) then
        return false
    end
    
    -- Create Log Entry for point decrement
    local logEventType = SF.LootLogEventTypes.POINT_CHANGE
    local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
    logEventData.member = self:GetFullIdentifier()
    logEventData.change = SF.LootLogPointChangeTypes.DECREMENT
    if metadata.amount ~= nil then
        logEventData.amount = tonumber(metadata.amount) or 1
    end
    if metadata.reason ~= nil then
        logEventData.reason = tostring(metadata.reason)
    end
    if metadata.source ~= nil then
        logEventData.source = tostring(metadata.source)
    end
    if metadata.rollType ~= nil then
        logEventData.rollType = tostring(metadata.rollType)
    end
    if metadata.itemLink ~= nil then
        logEventData.itemLink = tostring(metadata.itemLink)
    end
    local logOpts = {}
    if metadata.profile then
        logOpts.profile = metadata.profile
    end
    if metadata.logAuthor ~= nil then
        logOpts.author = tostring(metadata.logAuthor)
    end
    if metadata.timestamp ~= nil then
        logOpts.timestamp = metadata.timestamp
    end
    local logEntry = SF.LootLog.new(logEventType, logEventData, logOpts)
    -- Validate logEntry creation
    if not logEntry then
        SF:PrintError("Failed to create loot log entry for point decrement.")
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create loot log entry for point decrement for %s", self:GetFullIdentifier())
        end
        return false
    end
    
    local amount = SF.LootLog.GetPointChangeAmount(logEventData)
    local oldBalance = self.pointBalance
    self.pointBalance = self.pointBalance - amount

    -- Add Log Entry to Loot Profile Table
    AddLootLogToActiveProfile(logEntry, metadata)
    
    if SF.Debug then
        SF.Debug:Verbose("MEMBER", "%s points decremented: %s -> %s", self:GetFullIdentifier(), tostring(oldBalance), tostring(self.pointBalance))
        if self.pointBalance < 0 then
            SF.Debug:Warn("MEMBER", "%s is now in point debt: %s", self:GetFullIdentifier(), tostring(self.pointBalance))
        end
    end
    return true
end

local ATTENDANCE_STEP = 1

local function IsProfileRewardPot(profile)
    return profile and profile.IsRewardPotMode and profile:IsRewardPotMode()
end

-- Function to increment attendance by 1 (or opts.amount)
-- @param opts table|nil Optional amount, reason, and log author
-- @return (boolean) - True if successful, false otherwise
function Member:IncrementAttendance(opts)
    if not CanCurrentUserEditActiveProfile(opts and opts.profile) then
        return false
    end

    local logEventType = SF.LootLogEventTypes.ATTENDANCE_CHANGE
    local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
    logEventData.member = self:GetFullIdentifier()
    logEventData.change = SF.LootLogPointChangeTypes.INCREMENT
    if opts and opts.amount ~= nil then
        logEventData.amount = tonumber(opts.amount) or ATTENDANCE_STEP
    else
        logEventData.amount = ATTENDANCE_STEP
    end
    if opts and opts.reason then
        logEventData.reason = opts.reason
    end

    local logOpts = {}
    if opts and opts.profile then
        logOpts.profile = opts.profile
    end
    if opts and opts.logAuthor then
        logOpts.author = opts.logAuthor
    end
    if opts and opts.timestamp then
        logOpts.timestamp = opts.timestamp
    end
    local logEntry = SF.LootLog.new(logEventType, logEventData, logOpts)
    if not logEntry then
        SF:PrintError("Failed to create loot log entry for attendance increment.")
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create loot log entry for attendance increment for %s", self:GetFullIdentifier())
        end
        return false
    end

    local amount = SF.LootLog.GetAttendanceChangeAmount(logEventData)
    local oldBalance = tonumber(self.attendanceBalance) or 0
    self.attendanceBalance = oldBalance + amount

    AddLootLogToActiveProfile(logEntry, opts)

    if SF.Debug then
        SF.Debug:Verbose("MEMBER", "%s attendance incremented: %s -> %s", self:GetFullIdentifier(), tostring(oldBalance), tostring(self.attendanceBalance))
    end
    return true
end

-- Function to decrement attendance, never going below zero
-- @param opts table|nil Optional amount, reason, and log author
-- @return (boolean) - True if successful, false otherwise
function Member:DecrementAttendance(opts)
    if not CanCurrentUserEditActiveProfile(opts and opts.profile) then
        return false
    end

    local oldBalance = tonumber(self.attendanceBalance) or 0
    if oldBalance <= 0 then
        return false
    end

    local requested = ATTENDANCE_STEP
    if opts and opts.amount ~= nil then
        requested = tonumber(opts.amount) or ATTENDANCE_STEP
    end
    if requested <= 0 then
        return false
    end
    if requested > oldBalance then
        requested = oldBalance
    end

    local logEventType = SF.LootLogEventTypes.ATTENDANCE_CHANGE
    local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
    logEventData.member = self:GetFullIdentifier()
    logEventData.change = SF.LootLogPointChangeTypes.DECREMENT
    logEventData.amount = requested
    if opts and opts.reason then
        logEventData.reason = opts.reason
    end

    local logOpts = {}
    if opts and opts.profile then
        logOpts.profile = opts.profile
    end
    if opts and opts.logAuthor then
        logOpts.author = opts.logAuthor
    end
    if opts and opts.timestamp then
        logOpts.timestamp = opts.timestamp
    end
    local logEntry = SF.LootLog.new(logEventType, logEventData, logOpts)
    if not logEntry then
        SF:PrintError("Failed to create loot log entry for attendance decrement.")
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create loot log entry for attendance decrement for %s", self:GetFullIdentifier())
        end
        return false
    end

    self.attendanceBalance = oldBalance - requested

    AddLootLogToActiveProfile(logEntry, opts)

    if SF.Debug then
        SF.Debug:Verbose("MEMBER", "%s attendance decremented: %s -> %s", self:GetFullIdentifier(), tostring(oldBalance), tostring(self.attendanceBalance))
    end
    return true
end

function Member:ApplyAwardedItem(slot, metadata)
    metadata = metadata or {}

    if not CanCurrentUserEditActiveProfile(metadata.profile) then
        return false
    end

    if self.armor[slot] == nil then
        SF:PrintError("Invalid armor slot specified: " .. tostring(slot))
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Invalid award slot '%s' for %s", tostring(slot), self:GetFullIdentifier())
        end
        return false
    end

    if self.armor[slot] == true then
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "Award slot '%s' is already used for %s", tostring(slot), self:GetFullIdentifier())
        end
        return false
    end

    local armorLogEventType = SF.LootLogEventTypes.ARMOR_CHANGE
    local armorLogEventData = SF.LootLog.GetEventDataTemplate(armorLogEventType)
    armorLogEventData.member = self:GetFullIdentifier()
    armorLogEventData.slot = slot
    armorLogEventData.action = SF.LootLogArmorActions.USED
    if metadata.reason ~= nil then
        armorLogEventData.reason = tostring(metadata.reason)
    end
    if metadata.source ~= nil then
        armorLogEventData.source = tostring(metadata.source)
    end
    if metadata.rollType ~= nil then
        armorLogEventData.rollType = tostring(metadata.rollType)
    end
    if metadata.itemLink ~= nil then
        armorLogEventData.itemLink = tostring(metadata.itemLink)
    end
    AttachIdentityArmorScope(metadata.profile, armorLogEventData)

    local logOpts = {}
    if metadata.profile then
        logOpts.profile = metadata.profile
    end
    if metadata.logAuthor ~= nil then
        logOpts.author = tostring(metadata.logAuthor)
    end
    if metadata.timestamp ~= nil then
        logOpts.timestamp = metadata.timestamp
    end

    local armorLogEntry = SF.LootLog.new(armorLogEventType, armorLogEventData, logOpts)
    if not armorLogEntry then
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create armor log for awarded item for %s", self:GetFullIdentifier())
        end
        return false
    end

    local skipPoints = IsProfileRewardPot(metadata.profile)
    local pointLogEntry = nil
    local pointAmount = EQUIPMENT_AWARD_POINT_COST
    if not skipPoints then
        local pointLogEventType = SF.LootLogEventTypes.POINT_CHANGE
        local pointLogEventData = SF.LootLog.GetEventDataTemplate(pointLogEventType)
        pointLogEventData.member = self:GetFullIdentifier()
        pointLogEventData.change = SF.LootLogPointChangeTypes.DECREMENT
        pointLogEventData.amount = pointAmount
        if metadata.reason ~= nil then
            pointLogEventData.reason = tostring(metadata.reason)
        end
        if metadata.source ~= nil then
            pointLogEventData.source = tostring(metadata.source)
        end
        if metadata.rollType ~= nil then
            pointLogEventData.rollType = tostring(metadata.rollType)
        end
        if metadata.itemLink ~= nil then
            pointLogEventData.itemLink = tostring(metadata.itemLink)
        end

        pointLogEntry = SF.LootLog.new(pointLogEventType, pointLogEventData, logOpts)
        if not pointLogEntry then
            if SF.Debug then
                SF.Debug:Error("MEMBER", "Failed to create point log for awarded item for %s", self:GetFullIdentifier())
            end
            return false
        end
    end

    self.armor[slot] = true
    if not skipPoints then
        self.pointBalance = self.pointBalance - pointAmount
    end

    AddLootLogToActiveProfile(armorLogEntry, metadata)
    if pointLogEntry then
        AddLootLogToActiveProfile(pointLogEntry, metadata)
    end

    if SF.Debug then
        SF.Debug:Info(
            "MEMBER",
            "Applied awarded item for %s: slot=%s points=%s",
            self:GetFullIdentifier(),
            tostring(slot),
            tostring(self.pointBalance)
        )
    end

    return true
end

-- Function to clear a previously-awarded item from a slot and refund the point.
-- Used by award reassignment handling when an item moves from one member to another.
-- @param slot (string) - Use SF.ArmorSlots constants
-- @param metadata table|nil Optional log metadata
-- @return (boolean) - True if successful, false otherwise
function Member:ClearAwardedItem(slot, metadata)
    metadata = metadata or {}

    if not CanCurrentUserEditActiveProfile(metadata.profile) then
        return false
    end

    if self.armor[slot] == nil then
        SF:PrintError("Invalid armor slot specified: " .. tostring(slot))
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Invalid clear-award slot '%s' for %s", tostring(slot), self:GetFullIdentifier())
        end
        return false
    end

    if self.armor[slot] ~= true then
        if SF.Debug then
            SF.Debug:Warn("MEMBER", "Clear-award slot '%s' is not used for %s", tostring(slot), self:GetFullIdentifier())
        end
        return false
    end

    local armorLogEventType = SF.LootLogEventTypes.ARMOR_CHANGE
    local armorLogEventData = SF.LootLog.GetEventDataTemplate(armorLogEventType)
    armorLogEventData.member = self:GetFullIdentifier()
    armorLogEventData.slot = slot
    armorLogEventData.action = SF.LootLogArmorActions.AVAILABLE
    if metadata.reason ~= nil then
        armorLogEventData.reason = tostring(metadata.reason)
    end
    if metadata.source ~= nil then
        armorLogEventData.source = tostring(metadata.source)
    end
    if metadata.rollType ~= nil then
        armorLogEventData.rollType = tostring(metadata.rollType)
    end
    if metadata.itemLink ~= nil then
        armorLogEventData.itemLink = tostring(metadata.itemLink)
    end
    AttachIdentityArmorScope(metadata.profile, armorLogEventData)

    local logOpts = {}
    if metadata.profile then
        logOpts.profile = metadata.profile
    end
    if metadata.logAuthor ~= nil then
        logOpts.author = tostring(metadata.logAuthor)
    end
    if metadata.timestamp ~= nil then
        logOpts.timestamp = metadata.timestamp
    end

    local armorLogEntry = SF.LootLog.new(armorLogEventType, armorLogEventData, logOpts)
    if not armorLogEntry then
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create armor clear log for %s", self:GetFullIdentifier())
        end
        return false
    end

    local skipPoints = IsProfileRewardPot(metadata.profile)
    local pointLogEntry = nil
    local pointAmount = EQUIPMENT_AWARD_POINT_COST
    if not skipPoints then
        local pointLogEventType = SF.LootLogEventTypes.POINT_CHANGE
        local pointLogEventData = SF.LootLog.GetEventDataTemplate(pointLogEventType)
        pointLogEventData.member = self:GetFullIdentifier()
        pointLogEventData.change = SF.LootLogPointChangeTypes.INCREMENT
        pointLogEventData.amount = pointAmount
        if metadata.reason ~= nil then
            pointLogEventData.reason = tostring(metadata.reason)
        end
        if metadata.source ~= nil then
            pointLogEventData.source = tostring(metadata.source)
        end
        if metadata.rollType ~= nil then
            pointLogEventData.rollType = tostring(metadata.rollType)
        end
        if metadata.itemLink ~= nil then
            pointLogEventData.itemLink = tostring(metadata.itemLink)
        end

        pointLogEntry = SF.LootLog.new(pointLogEventType, pointLogEventData, logOpts)
        if not pointLogEntry then
            if SF.Debug then
                SF.Debug:Error("MEMBER", "Failed to create point clear log for %s", self:GetFullIdentifier())
            end
            return false
        end
    end

    self.armor[slot] = false
    if not skipPoints then
        self.pointBalance = self.pointBalance + pointAmount
    end

    AddLootLogToActiveProfile(armorLogEntry, metadata)
    if pointLogEntry then
        AddLootLogToActiveProfile(pointLogEntry, metadata)
    end

    if SF.Debug then
        SF.Debug:Info(
            "MEMBER",
            "Cleared awarded item for %s: slot=%s points=%s",
            self:GetFullIdentifier(),
            tostring(slot),
            tostring(self.pointBalance)
        )
    end

    return true
end

-- Function to toggle equipment slot usage (for UI button clicks)
-- Each armor slot can only be used ONCE per identity (projected slot)
-- Manual Ring1/Ring2 and Trinket1/Trinket2 clicks target the displayed slot.
-- @param slot (string) - Use SF.ArmorSlots constants
-- @param opts table|nil Must include opts.profile
-- @return (boolean) - True if successful, false otherwise
function Member:ToggleEquipment(slot, opts)
    opts = opts or {}
    if not CanCurrentUserEditActiveProfile(opts.profile) then
        return false
    end
    -- The action depends on the slot's current state, which may be out of date.
    if opts.profile and SF.LootDerivation and SF.LootDerivation.IsUpdating(opts.profile) then
        return false, "updating"
    end

    if self.armor[slot] == nil then
        SF:PrintError("Invalid armor slot specified: " .. tostring(slot))
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Invalid armor slot '%s' for %s", tostring(slot), self:GetFullIdentifier())
        end
        return false
    end

    local makingAvailable = self.armor[slot] and true or false
    local logEventType = SF.LootLogEventTypes.ARMOR_CHANGE
    local logEventData = SF.LootLog.GetEventDataTemplate(logEventType)
    logEventData.member = self:GetFullIdentifier()
    logEventData.slot = slot
    logEventData.action = makingAvailable and SF.LootLogArmorActions.AVAILABLE or SF.LootLogArmorActions.USED
    AttachIdentityArmorScope(opts.profile, logEventData)

    local logEntry = SF.LootLog.new(logEventType, logEventData, { profile = opts.profile })
    if not logEntry then
        SF:PrintError("Failed to create loot log entry for armor slot toggle.")
        if SF.Debug then
            SF.Debug:Error("MEMBER", "Failed to create loot log entry for armor slot toggle for %s", self:GetFullIdentifier())
        end
        return false
    end

    if not AddLootLogToActiveProfile(logEntry, opts) then
        return false
    end

    if SF.Debug then
        if makingAvailable then
            SF.Debug:Info("MEMBER", "%s removed equipment: %s", self:GetFullIdentifier(), slot)
        else
            SF.Debug:Info("MEMBER", "%s equipped item: %s", self:GetFullIdentifier(), slot)
        end
    end
    return true
end

-- Derived member caches are owned by LootProfile identity projection.
function Member:UpdateFromLootLog(opts)
    local profile = opts and opts.profile
    if profile and profile.ApplyIdentityProjection then
        profile:ApplyIdentityProjection()
    end
end

-- ========================================================================
-- Serialization (Export/Import for sync)
-- ========================================================================

-- Function Export member data to a network-safe table
-- @return table memberData
function Member:ToTable()
    -- Note: We manually copy armor table instead of using CopyArray since it's a dictionary, not an array
    local armorCopy = {}
    for k, v in pairs(self.armor or {}) do
        armorCopy[k] = v
    end
    
    return {
        identifier = self.identifier,
        role = self.role,
        class = self.class,
        pointBalance = self.pointBalance,
        attendanceBalance = tonumber(self.attendanceBalance) or 0,
        armor = armorCopy,
        most_recent_pre_raid_check_whisper = tonumber(self.most_recent_pre_raid_check_whisper) or nil,
        most_recent_raid_check_whisper = tonumber(self.most_recent_raid_check_whisper) or nil,
    }
end

-- Function Create a Member instance from a network table
-- @param table t Member data table
-- @return Member|nil member instance or nil if invalid
function Member.FromTable(t)
    if type(t) ~= "table" then return nil end
    if type(t.identifier) ~= "string" or t.identifier == "" then return nil end
    
    local incomingClass = t.class or t.className
    local m = Member.new(t.identifier, t.role, incomingClass)
    if not m then return nil end
    
    -- Set point balance
    m.pointBalance = tonumber(t.pointBalance) or 0
    m.attendanceBalance = tonumber(t.attendanceBalance) or 0
    m.most_recent_pre_raid_check_whisper = tonumber(t.most_recent_pre_raid_check_whisper) or nil
    m.most_recent_raid_check_whisper = tonumber(t.most_recent_raid_check_whisper) or nil
    
    -- Set armor statuses
    if type(t.armor) == "table" then
        for k, v in pairs(t.armor) do
            if m.armor[k] ~= nil then
                m.armor[k] = v and true or false
            else
                -- Warn about unknown armor slot keys from network data (possible schema mismatch)
                if SF.Debug then
                    SF.Debug:Warn("MEMBER", "Unknown armor slot '%s' in FromTable for %s (ignoring)", tostring(k), tostring(m.identifier))
                end
            end
        end
    end
    
    return m
end
