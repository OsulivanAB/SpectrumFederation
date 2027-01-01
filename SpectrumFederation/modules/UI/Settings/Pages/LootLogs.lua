-- modules/UI/Settings/Pages/LootLogs.lua
local _, SF = ...

local Page = {
	id = "lootLogs",
	name = "Loot Logs",
	navLabel = "Loot Logs",
	group = "Raid Tools",
	description = "Review loot history, filter activity, and audit profile changes.",
	order = 26,
	layout = {
		windowWidth = 1350,
		disablePageScroll = true,
	},
}
local GetEventTypeLabel
local DisplayAuthor
local PersistedAuthor

-- ==================================================================
-- Helpers
-- ==================================================================

-- Get all loot logs from the active profile
-- @return table Array of LootLog objects
local function GetAllLogs()
	local profile = SF:GetActiveProfile()
	if not profile or type(profile.GetLootLogs) ~= "function" then
		return {}
	end
	return profile:GetLootLogs() or {}
end

-- Get unique authors from logs
-- @param logs table Array of LootLog objects
-- @return table Array of {value, label} for dropdown
-- Histories above this size are filtered over several frames.
local SLICE_ROWS = 500

local function Pause()
	local Jobs = SF.LootJobs
	if Jobs and Jobs.running then
		Jobs.Step()
	end
end

local function GetUniqueAuthors(logs)
	local authorsSet = {}
	for _, log in ipairs(logs) do
		Pause()
		-- A BiS outcome is shown under its writer or under its source award's
		-- author, and that award is listed for its own row. Only a writer that
		-- is not listed yet needs the lookup.
		local persisted = PersistedAuthor(log)
		if not (persisted and authorsSet[persisted]) then
			local author = DisplayAuthor(log)
			if type(author) == "string" and author ~= "" then
				authorsSet[author] = true
			end
		end
	end
	
	local options = {}
	for author in pairs(authorsSet) do
		table.insert(options, { value = author, label = author })
	end
	
	table.sort(options, function(a, b) return a.label < b.label end)
	return options
end

local function AddMemberId(membersSet, id)
	if type(id) == "string" and id ~= "" then
		membersSet[id] = true
	end
end

-- Adds the members named by one log's data to membersSet (or a new set).
local function CollectLogMemberIds(data, membersSet)
	membersSet = membersSet or {}
	if type(data) ~= "table" then
		return membersSet
	end
	AddMemberId(membersSet, data.member)
	AddMemberId(membersSet, data.memberA)
	AddMemberId(membersSet, data.memberB)
	AddMemberId(membersSet, data.sourceMember)
	AddMemberId(membersSet, data.awardMember)
	AddMemberId(membersSet, data.viewMember)
	if type(data.identityMembers) == "table" then
		for _, id in ipairs(data.identityMembers) do
			AddMemberId(membersSet, id)
		end
	end
	return membersSet
end

-- Get unique member names from logs
-- @param logs table Array of LootLog objects
-- @return table Array of {value, label} for dropdown
local function GetUniqueMembers(logs)
	local membersSet = {}
	for _, log in ipairs(logs) do
		Pause()
		if type(log.GetEventData) == "function" then
			CollectLogMemberIds(log:GetEventData(), membersSet)
		end
	end
	
	local options = {}
	for member in pairs(membersSet) do
		table.insert(options, { value = member, label = member })
	end
	
	table.sort(options, function(a, b) return a.label < b.label end)
	return options
end

-- Get event type options for dropdown
-- @return table Array of {value, label} for dropdown
local function GetEventTypeOptions()
	if not SF.LootLogEventTypes then
		return {}
	end
	
	local options = {}
	for _, eventType in pairs(SF.LootLogEventTypes) do
		-- BIS_OUTCOME is grouped into the RC Loot Council filter. A second
		-- option with the same label would look like a duplicate category.
		if eventType ~= "BIS_OUTCOME" then
			table.insert(options, { value = eventType, label = GetEventTypeLabel(eventType) })
		end
	end
	
	table.sort(options, function(a, b) return a.label < b.label end)
	return options
end

local function ToWoWHexColor(color)
	if type(color) == "string" then
		return color
	end
	if type(color) == "table" then
		local r = tonumber(color.r or color[1] or 1) or 1
		local g = tonumber(color.g or color[2] or 1) or 1
		local b = tonumber(color.b or color[3] or 1) or 1
		r = math.min(math.max(r, 0), 1)
		g = math.min(math.max(g, 0), 1)
		b = math.min(math.max(b, 0), 1)
		return string.format("|cff%02x%02x%02x", r * 255, g * 255, b * 255)
	end
	return "|cffffffff"
end

-- One row build resolves the active profile once and remembers each name's
-- class color (misses included) so repeated names cost one member lookup per
-- build. The context is local to a single BuildLogRows call and is never kept:
-- member/class data can change between builds, and nothing mutates it mid-build.
local function NewRowBuildContext()
	return {
		profile = SF:GetActiveProfile(),
		classColors = {},
	}
end

local function GetPlayerClassColor(playerName, ctx)
	if not playerName or playerName == "Unknown" or playerName == "?" then
		return "|cffffffff"
	end

	local memoKey = (ctx and type(playerName) == "string") and playerName or nil
	if memoKey then
		local cached = ctx.classColors[memoKey]
		if cached then
			return cached
		end
	end

	local color = "|cffffff00"
	local profile
	if ctx then
		profile = ctx.profile
	else
		profile = SF:GetActiveProfile()
	end
	if profile and type(profile.GetMemberByID) == "function" then
		local member = profile:GetMemberByID(playerName)
		if member and member.class and SF.WOW_CLASSES and SF.WOW_CLASSES[member.class] then
			color = ToWoWHexColor(SF.WOW_CLASSES[member.class].colorCode)
		end
	end

	if memoKey then
		ctx.classColors[memoKey] = color
	end
	return color
end

local EVENT_TYPE_COLORS = {
	PROFILE_CREATION = "|cff00ff00",
	POINT_CHANGE = "|cff00ccff",
	ARMOR_CHANGE = "|cffffa500",
	ROLE_CHANGE = "|cffff00ff",
	POINT_NAME_CHANGE = "|cffffcc00",
	PROFILE_NAME_CHANGE = "|cff00ff00",
	SAFEMODE_CHANGE = "|cffff6600",
	SAFEMODE_ON_COMBAT_CHANGE = "|cffff6600",
	ADMIN_ADDED = "|cff66ff66",
	ADMIN_REMOVED = "|cffff6666",
	MAIN_SWAP = "|cff9966ff",
	CHARACTER_LINK = "|cff66ccff",
	CHARACTER_UNLINK = "|cff6699cc",
	LOOT_MODE_CHANGE = "|cffcc99ff",
	REWARD_POT_CONFIG_CHANGE = "|cffffcc66",
	REWARD_POT_CHANGE = "|cffffd700",
	ATTENDANCE_CHANGE = "|cff66ccff",
	RAID_CHECK_PRESENCE = "|cff99cc66",
	RC_LOOT_COUNCIL = "|cffff99cc",
	BONUS_ROLL = "|cffcc99ff",
	SPEC_CHANGE = "|cff99ccff",
	BIS_OVERRIDE = "|cffffcc66",
	MANUAL_AWARD = "|cffccff66",
	MANUAL_AWARD_REVERSE = "|cffff9966",
}

local EVENT_TYPE_LABELS = {
	PROFILE_CREATION = "Profile Creation",
	POINT_CHANGE = "Point Change",
	ARMOR_CHANGE = "Armor Change",
	ROLE_CHANGE = "Role Change",
	POINT_NAME_CHANGE = "Point Name Change",
	PROFILE_NAME_CHANGE = "Profile Name Change",
	SAFEMODE_CHANGE = "Raid Safe Mode",
	SAFEMODE_ON_COMBAT_CHANGE = "Combat Safe Mode",
	ADMIN_ADDED = "Admin Added",
	ADMIN_REMOVED = "Admin Removed",
	MAIN_SWAP = "Main Swap",
	CHARACTER_LINK = "Character Link",
	CHARACTER_UNLINK = "Character Unlink",
	LOOT_MODE_CHANGE = "Loot Mode Change",
	REWARD_POT_CONFIG_CHANGE = "Reward Pot Config",
	REWARD_POT_CHANGE = "Reward Pot Change",
	ATTENDANCE_CHANGE = "Attendance Change",
	RAID_CHECK_PRESENCE = "Raid Check Presence",
	RC_LOOT_COUNCIL = "RC Loot Council",
	BONUS_ROLL = "Bonus Roll",
	SPEC_CHANGE = "Spec Change",
	BIS_OVERRIDE = "Gear Override",
	MANUAL_AWARD = "Manual Award",
	MANUAL_AWARD_REVERSE = "Manual Award Reverse",
}

-- Visible BIS_OUTCOME rows share the RC Loot Council category and color.
-- The stored event type stays BIS_OUTCOME. NOT_BIS remains hidden by
-- HiddenLootLogIds and never becomes its own filter option.
function GetEventTypeLabel(eventType)
	if eventType == "BIS_OUTCOME" then
		return EVENT_TYPE_LABELS.RC_LOOT_COUNCIL
	end
	return EVENT_TYPE_LABELS[eventType] or tostring(eventType or "Unknown")
end

local function GetEventTypeColor(eventType)
	if eventType == "BIS_OUTCOME" then
		return EVENT_TYPE_COLORS.RC_LOOT_COUNCIL
	end
	return EVENT_TYPE_COLORS[eventType] or "|cffffffff"
end

local function LogMatchesEventTypeFilter(eventType, selected)
	if selected == nil or selected == "" then
		return true
	end
	if selected == "BIS_OUTCOME" then
		selected = "RC_LOOT_COUNCIL"
	end
	if selected == "RC_LOOT_COUNCIL" then
		return eventType == "RC_LOOT_COUNCIL" or eventType == "BIS_OUTCOME"
	end
	return eventType == selected
end

function PersistedAuthor(log)
	if type(log) == "table" and type(log.GetAuthor) == "function" then
		return log:GetAuthor()
	end
	return nil
end

-- Display-only. Does not read or write log._author except through GetAuthor.
-- A missing or inconsistent source RC award falls back to the stored writer.
local function SourceAwardAuthor(log)
	if type(log) ~= "table" or type(log.GetEventType) ~= "function" or log:GetEventType() ~= "BIS_OUTCOME" then
		return nil
	end
	local profile = SF.GetActiveProfile and SF:GetActiveProfile() or nil
	if type(profile) ~= "table" or type(profile.GetLogById) ~= "function" then
		return nil
	end
	local data = type(log.GetEventData) == "function" and log:GetEventData() or nil
	if type(data) ~= "table" then
		return nil
	end
	local sourceId = data.sourceLogId
	if type(sourceId) ~= "string" or sourceId == "" then
		return nil
	end
	local Bis = SF.LootHelperBis
	if not (Bis and type(Bis.IsOutcomeSourceConsistent) == "function") then
		return nil
	end
	local rcLog = profile:GetLogById(sourceId)
	if type(rcLog) ~= "table" or not Bis.IsOutcomeSourceConsistent(data, rcLog) then
		return nil
	end
	if type(rcLog.GetAuthor) ~= "function" then
		return nil
	end
	local author = rcLog:GetAuthor()
	if type(author) ~= "string" or author == "" then
		return nil
	end
	return author
end

function DisplayAuthor(log)
	local persisted = PersistedAuthor(log)
	return SourceAwardAuthor(log) or persisted
end

local function ColorizeName(name, ctx)
	if not name or name == "" then
		return ""
	end
	local reset = "|r"
	return string.format("%s%s%s", GetPlayerClassColor(name, ctx), name, reset)
end

local function FormatLabel(value)
	local text = tostring(value or "")
	if text == "" then
		return ""
	end

	text = text:gsub("_", " "):lower()
	text = text:gsub("(%a)([%w']*)", function(first, rest)
		return string.upper(first) .. rest
	end)
	return text
end

local function FormatPointAmount(amount)
	amount = tonumber(amount) or 1
	if amount == math.floor(amount) then
		return tostring(amount)
	end

	local text = string.format("%.2f", amount)
	text = text:gsub("0+$", ""):gsub("%.$", "")
	return text
end

local function FormatCopperAmount(amount)
	amount = math.floor(tonumber(amount) or 0)
	if SF.FormatMoney then
		return SF.FormatMoney(amount)
	end
	return tostring(amount)
end

local function FormatLootMode(mode)
	if mode == (SF.LootModes and SF.LootModes.REWARD_POT) or mode == "reward_pot" then
		return "Reward Pot"
	end
	if mode == (SF.LootModes and SF.LootModes.POINT_BASED) or mode == "point_based" then
		return "Point Based"
	end
	return FormatLabel(mode)
end

local function GetArmorSlotLabel(slot)
	if slot == nil or slot == "" then
		return "Armor Spot"
	end
	return FormatLabel(slot) .. " Armor Spot"
end

local function BuildActionText(eventType, data, author)
	data = data or {}

	if eventType == "POINT_CHANGE" then
		local isRaidCheck = (data.reason == "RAID_CHECK") or (author == "Raid Check")
		local amount = (SF.LootLog and SF.LootLog.GetPointChangeAmount and SF.LootLog.GetPointChangeAmount(data)) or 1
		if isRaidCheck and data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
			return string.format("Raid Check prepared (+%s)", FormatPointAmount(amount))
		elseif isRaidCheck then
			return string.format("Raid Check change (%s)", FormatLabel(data.change or "?"))
		end

		if data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
			return string.format("Points Increased (+%s)", FormatPointAmount(amount))
		elseif data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.DECREMENT) then
			return string.format("Points Decreased (-%s)", FormatPointAmount(amount))
		end

		return FormatLabel(data.change or "?")
	elseif eventType == "ARMOR_CHANGE" then
		local slotLabel = GetArmorSlotLabel(data.slot)
		local suffix = ""
		if data.scope == "identity" then
			suffix = " (linked identity)"
		end
		if data.action == (SF.LootLogArmorActions and SF.LootLogArmorActions.USED) then
			return slotLabel .. " Used" .. suffix
		elseif data.action == (SF.LootLogArmorActions and SF.LootLogArmorActions.AVAILABLE) then
			return slotLabel .. " Available" .. suffix
		end
		return slotLabel .. " " .. FormatLabel(data.action or "") .. suffix
	elseif eventType == "ROLE_CHANGE" then
		return string.format("Role -> %s", tostring(data.newRole or "?"))
	elseif eventType == "PROFILE_CREATION" then
		return string.format("Created profile %s", tostring(data.profileId or "?"))
	elseif eventType == "POINT_NAME_CHANGE" then
		return string.format("%s -> %s", tostring(data.oldName or "?"), tostring(data.newName or "?"))
	elseif eventType == "PROFILE_NAME_CHANGE" then
		return string.format("%s -> %s", tostring(data.oldName or "?"), tostring(data.newName or "?"))
	elseif eventType == "SAFEMODE_CHANGE" then
		return data.enabled and "Enabled" or "Disabled"
	elseif eventType == "SAFEMODE_ON_COMBAT_CHANGE" then
		return data.enabled and "Enabled" or "Disabled"
	elseif eventType == "ADMIN_ADDED" then
		return "Added as admin"
	elseif eventType == "ADMIN_REMOVED" then
		return "Removed from admins"
	elseif eventType == "MAIN_SWAP" then
		local sourceName = data.sourceMember or "Unknown"
		-- Strip realm for cleaner display if present
		local shortName = sourceName:match("^([^%-]+)") or sourceName
		return string.format("Consolidated from %s", shortName)
	elseif eventType == "CHARACTER_LINK" then
		return "Linked"
	elseif eventType == "CHARACTER_UNLINK" then
		return "Unlinked"
	elseif eventType == "LOOT_MODE_CHANGE" then
		return string.format("%s -> %s", FormatLootMode(data.oldMode), FormatLootMode(data.newMode))
	elseif eventType == "REWARD_POT_CONFIG_CHANGE" then
		local starting = FormatCopperAmount(data.startingPotCopper)
		local deductionType = data.deductionType
		if deductionType == (SF.RewardPotDeductionTypes and SF.RewardPotDeductionTypes.PERCENT) or deductionType == "percent" then
			return string.format("Starting %s; deduct %s%%", starting, FormatPointAmount(data.deductionValue or 0))
		end
		return string.format("Starting %s; deduct %s", starting, FormatCopperAmount(data.deductionValue))
	elseif eventType == "REWARD_POT_CHANGE" then
		local amount = (SF.LootLog and SF.LootLog.GetRewardPotChangeAmount and SF.LootLog.GetRewardPotChangeAmount(data)) or 0
		local money = FormatCopperAmount(amount)
		if data.reason == "RAID_DEDUCTION" or author == "Raid Check" then
			if data.deductionType == (SF.RewardPotDeductionTypes and SF.RewardPotDeductionTypes.PERCENT) or data.deductionType == "percent" then
				return string.format("Raid Check deducted %s (%s%%)", money, FormatPointAmount(data.percent or 0))
			end
			return string.format("Raid Check deducted %s", money)
		end
		if data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
			return string.format("Pot Increased (+%s)", money)
		elseif data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.DECREMENT) then
			return string.format("Pot Decreased (-%s)", money)
		end
		return FormatLabel(data.change or "?")
	elseif eventType == "ATTENDANCE_CHANGE" then
		local isRaidCheck = (data.reason == "RAID_CHECK") or (author == "Raid Check")
		local amount = (SF.LootLog and SF.LootLog.GetAttendanceChangeAmount and SF.LootLog.GetAttendanceChangeAmount(data)) or 1
		if isRaidCheck and data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
			return string.format("Raid Check prepared (+%s)", FormatPointAmount(amount))
		elseif isRaidCheck then
			return string.format("Raid Check change (%s)", FormatLabel(data.change or "?"))
		end

		if data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.INCREMENT) then
			return string.format("Attendance Increased (+%s)", FormatPointAmount(amount))
		elseif data.change == (SF.LootLogPointChangeTypes and SF.LootLogPointChangeTypes.DECREMENT) then
			return string.format("Attendance Decreased (-%s)", FormatPointAmount(amount))
		end

		return FormatLabel(data.change or "?")
	elseif eventType == "RAID_CHECK_PRESENCE" then
		local present = type(data.presentMembers) == "table" and #data.presentMembers or 0
		local eligible = type(data.eligibleMembers) == "table" and #data.eligibleMembers or 0
		local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
		local preparedCount = nil
		if type(data.preparedMembers) == "table" then
			preparedCount = #data.preparedMembers
		end
		if CheckRun and CheckRun.FormatPresenceLogSummary then
			return CheckRun.FormatPresenceLogSummary(present, eligible, preparedCount)
		end
		-- Fallback when CheckRun is unavailable (should not happen in TOC order).
		if preparedCount ~= nil then
			return string.format(
				"Raid Check: %d present · %d eligible profile members · %d verified prepared",
				present,
				eligible,
				preparedCount
			)
		end
		return string.format("Raid Check: %d present · %d eligible profile members", present, eligible)
	elseif eventType == "RC_LOOT_COUNCIL" then
		local item = tostring(data.itemLink or "")
		local response = tostring(data.response or "")
		if response ~= "" then
			return string.format("%s (%s)", item, response)
		end
		return item
	elseif eventType == "BONUS_ROLL" then
		return tostring(data.itemLink or "")
	elseif eventType == "SPEC_CHANGE" then
		local spec = data.specName or data.specId or "?"
		return string.format("Spec -> %s", tostring(spec))
	elseif eventType == "BIS_OUTCOME" then
		local item = tostring(data.itemLink or data.awardKey or "")
		local outcome = tostring(data.outcome or "?")
		if outcome == "ASSIGNED" then
			local slots = table.concat(data.assignedSlots or {}, ", ")
			return string.format("BiS assigned %s%s", item ~= "" and (item .. " ") or "", slots ~= "" and ("[" .. slots .. "]") or "")
		elseif outcome == "OVERFLOW" then
			return string.format("BiS overflow %s", item)
		elseif outcome == "UNRESOLVED" then
			return string.format("BiS unresolved %s", item)
		elseif outcome == "NOT_BIS" then
			return string.format("Not BiS %s", item)
		end
		return outcome
	elseif eventType == "BIS_OVERRIDE" then
		local action = tostring(data.action or "?")
		if action == "ASSIGN" then
			return "Gear Override assign"
		elseif action == "CLEAR" then
			return "Gear Override clear"
		elseif action == "REPLACE" then
			return "Gear Override replace"
		elseif action == "ASSOCIATE_LEGACY" then
			return "Gear Override associate legacy"
		end
		return "Gear Override " .. action
	elseif eventType == "MANUAL_AWARD" then
		return string.format("Manually added %s", tostring(data.itemLink or data.itemString or "loot"))
	elseif eventType == "MANUAL_AWARD_REVERSE" then
		return "Manual loot reversed"
	end

	return ""
end

local function BuildLogRow(log, ctx)
	if type(log) ~= "table" or type(log.GetTimestamp) ~= "function" then
		return nil
	end

	local timestamp = log:GetTimestamp()
	local eventType = log:GetEventType() or "Unknown"
	local data = type(log.GetEventData) == "function" and (log:GetEventData() or {}) or {}
	local author = DisplayAuthor(log) or "Unknown"
	local eventColor = GetEventTypeColor(eventType)
	local reset = "|r"

	local dateText = type(SF.FormatTimestampForUser) == "function"
		and SF:FormatTimestampForUser(timestamp)
		or tostring(timestamp)

	local memberText = ColorizeName(data.member or data.awardMember or data.viewMember, ctx)
	if type(data.memberA) == "string" and type(data.memberB) == "string" then
		memberText = ColorizeName(data.memberA, ctx) .. " / " .. ColorizeName(data.memberB, ctx)
	end

	return {
		date = dateText,
		changeType = string.format("%s%s%s", eventColor, GetEventTypeLabel(eventType), reset),
		author = ColorizeName(author, ctx),
		member = memberText,
		action = BuildActionText(eventType, data, author),
	}
end

local function TimestampOf(log)
	return type(log.GetTimestamp) == "function" and log:GetTimestamp() or 0
end

-- Newest first. The profile keeps its history in timestamp order, so this is
-- usually one pass and a reversal rather than a sort.
local function SortNewestFirst(logs)
	for i = 2, #logs do
		if TimestampOf(logs[i - 1]) > TimestampOf(logs[i]) then
			table.sort(logs, function(a, b)
				return TimestampOf(a) > TimestampOf(b)
			end)
			return
		end
	end
	local low, high = 1, #logs
	while low < high do
		logs[low], logs[high] = logs[high], logs[low]
		low, high = low + 1, high - 1
	end
end

-- ==================================================================
-- Page Definition
-- ==================================================================

function Page:Build(panel)
	if SF.Debug then
		SF.Debug:Verbose("UI", "Building LootLogs settings page")
	end

	local renderer = SF.SettingsUI.DefinitionRenderer
	local store = SF.SettingsStore

	-- UI state (not persisted)
	panel.__sfSelectedEventType = panel.__sfSelectedEventType or nil
	panel.__sfSelectedAuthor = panel.__sfSelectedAuthor or nil
	panel.__sfSelectedMember = panel.__sfSelectedMember or nil

	local function Selection()
		return {
			eventType = panel.__sfSelectedEventType,
			author = panel.__sfSelectedAuthor,
			member = panel.__sfSelectedMember,
		}
	end

	-- A copy, so rows written while a background pass pauses do not move under it.
	local function CopyAllLogs()
		local copy = {}
		for i, log in ipairs(GetAllLogs()) do
			copy[i] = log
		end
		return copy
	end

	local function GetFilteredLogs(logs, selection)
		local filtered = {}
		
		local profile = SF:GetActiveProfile()
		local hidden = (profile and profile.HiddenLootLogIds and profile:HiddenLootLogIds()) or {}
		for _, log in ipairs(logs) do
			Pause()
			-- Safety check: ensure log is a valid object with required methods
			if type(log) == "table" and 
			   type(log.GetEventType) == "function" and
			   type(log.GetAuthor) == "function" and
			   type(log.GetTimestamp) == "function" then
				
				local include = true
				local logId = type(log.GetID) == "function" and log:GetID() or nil
				if type(logId) == "string" and hidden[logId] then
					include = false
				end
				
				-- RC Loot Council also includes visible BIS_OUTCOME rows.
				-- Hidden NOT_BIS and duplicate outcomes are already excluded.
				if not LogMatchesEventTypeFilter(log:GetEventType(), selection.eventType) then
					include = false
				end
				
				-- Filter by the author shown in the table.
				if include and selection.author and DisplayAuthor(log) ~= selection.author then
					include = false
				end
				
				-- Filter by member
					if selection.member then
					local data = type(log.GetEventData) == "function" and (log:GetEventData() or {}) or {}
					local ids = CollectLogMemberIds(data)
					if not ids[selection.member] then
						include = false
					end
				end
				
				if include then
					table.insert(filtered, log)
				end
			else
				-- Skip malformed log entry
				if SF.Debug then
					SF.Debug:Warn("LOOTLOGS", "Skipping malformed log entry")
				end
			end
		end
		
		SortNewestFirst(filtered)
		
		return filtered
	end

	-- Scroll identity: the shown profile plus every active filter. A change
	-- resets scroll to the newest entries; ordinary refreshes (resize, new
	-- rows under the same filters) keep the user's offset.
	local function ScrollContextKey()
		local profile = SF:GetActiveProfile()
		local profileId = profile and type(profile.GetProfileId) == "function" and profile:GetProfileId() or ""
		return table.concat({
			tostring(profileId),
			tostring(panel.__sfSelectedEventType or ""),
			tostring(panel.__sfSelectedAuthor or ""),
			tostring(panel.__sfSelectedMember or ""),
		}, "|")
	end

	-- Everything the filtered list is made from. Every log write bumps the
	-- revision, and a replay or a live append changes the projection the hidden
	-- rows are read from.
	local function FilterInputs()
		local profile = SF:GetActiveProfile()
		local logs = GetAllLogs()
		local projection = profile and profile._identityProjection
		local ordered = projection and projection.orderedLogs
		return {
			logs,
			#logs,
			profile and profile._lootLogRevision or 0,
			projection or false,
			ordered and #ordered or 0,
			panel.__sfSelectedEventType or false,
			panel.__sfSelectedAuthor or false,
			panel.__sfSelectedMember or false,
		}
	end

	-- Opening the page and resizing it refresh the table several times; the
	-- filtered list is kept until one of its inputs changes.
	local lastInputs, lastFiltered, lastContext
	-- Filter lists from the last background pass, and the profile they describe.
	local options
	local preparing, updating

	local function InputsMatch(inputs)
		if not lastInputs then
			return false
		end
		for i = 1, #inputs do
			if inputs[i] ~= lastInputs[i] then
				return false
			end
		end
		return true
	end

	local function ShouldSlice()
		local Jobs = SF.LootJobs
		return Jobs ~= nil and Jobs.CanSlice() and not Jobs.InJob() and #GetAllLogs() > SLICE_ROWS
	end

	-- Filter the history and collect the filter choices over several frames,
	-- then refresh the page once.
	local function Prepare()
		local Jobs = SF.LootJobs
		if preparing or Jobs.HasJob("lootlogs") then
			return
		end
		preparing = true
		Jobs.Post("lootlogs", function()
			local profile = SF:GetActiveProfile()
			local inputs, context, selection = FilterInputs(), ScrollContextKey(), Selection()
			local logs = CopyAllLogs()
			return {
				inputs = inputs,
				context = context,
				rows = GetFilteredLogs(logs, selection),
				options = {
					profile = profile,
					authors = GetUniqueAuthors(logs),
					members = GetUniqueMembers(logs),
				},
			}
		end, function(result)
			lastInputs, lastContext, lastFiltered = result.inputs, result.context, result.rows
			options = result.options
			-- A pass that finished within the call that started it is used there.
			if not preparing and panel.__sfPageBuilder and (not panel.IsShown or panel:IsShown()) then
				panel.__sfPageBuilder:Refresh()
			end
		end, nil, { urgent = true })
		preparing = false
	end

	local function FilterOptions(name, build)
		if not ShouldSlice() then
			return build(GetAllLogs())
		end
		local profile = SF:GetActiveProfile()
		if not (options and options.profile == profile) then
			Prepare()
		end
		return options and options.profile == profile and options[name] or {}
	end

	local function FilteredLogsForTable()
		updating = false
		local inputs = FilterInputs()
		if InputsMatch(inputs) then
			return lastFiltered
		end
		if ShouldSlice() then
			Prepare()
			if InputsMatch(FilterInputs()) then
				return lastFiltered
			end
			-- The same filters keep their list until the new one is ready.
			if lastContext == ScrollContextKey() then
				return lastFiltered
			end
			updating = true
			return {}
		end
		lastFiltered = GetFilteredLogs(GetAllLogs(), Selection())
		-- Read again: filtering can rebuild a stale projection.
		lastInputs, lastContext = FilterInputs(), ScrollContextKey()
		return lastFiltered
	end

	local function EmptyText()
		if updating then
			return SF.LocaleText and SF.LocaleText("LOOT_VIEW_UPDATING") or "Updating"
		end
		return "No logs found matching the selected filters.\n\nCreate a profile and perform actions to see logs here."
	end

	-- The history is filtered and ordered up front, and a row is formatted the
	-- first time it scrolls into view, so a long history is not formatted to
	-- show one screen of it.
	local function GetRowSource()
		local logs = FilteredLogsForTable()
		local ctx = NewRowBuildContext()
		local built = {}
		return #logs, function(index)
			local row = built[index]
			if not row and logs[index] then
				row = BuildLogRow(logs[index], ctx)
				built[index] = row
			end
			return row
		end
	end

	local def = {
		sections = {
			{
				id = "logs",
				title = "Loot Logs",
				tooltip = "Review a history of Loot Helper changes, including profile edits, session events, point adjustments, and admin actions.",
				fillHeight = true,
				items = {
					{
						type = "inlineControls",
						spacing = 10,
						items = {
							{
								type = "dropdown",
								tooltip = "Show only log entries for a specific kind of event, such as point changes or profile updates.",
								defaultText = "All Types",
								width = 190,
								options = function()
									return GetEventTypeOptions()
								end,
								get = function()
									local selected = panel.__sfSelectedEventType
									if selected == "BIS_OUTCOME" then
										return "RC_LOOT_COUNCIL"
									end
									return selected
								end,
								set = function(value)
									panel.__sfSelectedEventType = value
								end,
								onValueChanged = function()
									if panel.__sfPageBuilder then
										panel.__sfPageBuilder:Refresh()
									end
								end,
							},
							{
								type = "dropdown",
								tooltip = "Show only log entries created by a specific player.",
								defaultText = "All Authors",
								width = 190,
								options = function()
									return FilterOptions("authors", GetUniqueAuthors)
								end,
								get = function()
									return panel.__sfSelectedAuthor
								end,
								set = function(value)
									panel.__sfSelectedAuthor = value
								end,
								onValueChanged = function()
									if panel.__sfPageBuilder then
										panel.__sfPageBuilder:Refresh()
									end
								end,
							},
							{
								type = "dropdown",
								tooltip = "Show only log entries about a specific member when the event includes one.",
								defaultText = "All Members",
								width = 190,
								options = function()
									return FilterOptions("members", GetUniqueMembers)
								end,
								get = function()
									return panel.__sfSelectedMember
								end,
								set = function(value)
									panel.__sfSelectedMember = value
								end,
								onValueChanged = function()
									if panel.__sfPageBuilder then
										panel.__sfPageBuilder:Refresh()
									end
								end,
							},
							{
								type = "button",
								buttonText = "Clear",
								tooltip = "Clear every active Loot Log filter and show the full history again.",
								width = 100,
								onClick = function()
									panel.__sfSelectedEventType = nil
									panel.__sfSelectedAuthor = nil
									panel.__sfSelectedMember = nil
									if panel.__sfPageBuilder then
										panel.__sfPageBuilder:Refresh()
									end
								end,
							},
						},
					},
					{
						type = "logTable",
						fillHeight = true,
						minHeight = 320,
						rowHeight = 22,
						virtualize = true,
						columns = {
							{ key = "date", label = "Date", width = 155 },
							{ key = "changeType", label = "Type of Change", width = 180 },
							{ key = "member", label = "Member", width = 150 },
							{ key = "action", label = "Action" },
							{ key = "author", label = "Author", width = 165 },
						},
						emptyText = EmptyText,
						getScrollContextKey = ScrollContextKey,
						getRowSource = GetRowSource,
					},
				},
			},
		},
	}

	renderer:Build(panel, def)
end

SF.LootLogsView = {
	EventTypeLabel = GetEventTypeLabel,
	EventTypeColor = GetEventTypeColor,
	EventTypeOptions = GetEventTypeOptions,
	MatchesEventTypeFilter = LogMatchesEventTypeFilter,
	DisplayAuthor = DisplayAuthor,
	BuildRow = BuildLogRow,
}

function Page:Refresh(panel)
	SF.SettingsUI.DefinitionRenderer:Refresh(panel)
end

SF.SettingsUI:RegisterPage(Page)
