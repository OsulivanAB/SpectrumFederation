-- Grab the namespace
local addonName, SF = ...

-- luacheck: globals INVSLOT_HEAD INVSLOT_NECK INVSLOT_SHOULDER INVSLOT_BACK INVSLOT_CHEST INVSLOT_WRIST INVSLOT_HAND INVSLOT_WAIST INVSLOT_LEGS INVSLOT_FEET
-- luacheck: globals INVSLOT_FINGER1 INVSLOT_FINGER2 INVSLOT_TRINKET1 INVSLOT_TRINKET2 INVSLOT_MAINHAND INVSLOT_OFFHAND
-- luacheck: globals GetInventoryItemLink GetInventoryItemTexture GetItemInfo GetItemInfoInstant GetItemStats GetItemGem GetDetailedItemLevelInfo C_Item C_PaperDollInfo GetAverageItemLevel
-- luacheck: globals GetInventoryItemID C_TooltipInfo TooltipUtil Enum
-- luacheck: globals EMPTY_SOCKET_PRISMATIC EMPTY_SOCKET_META EMPTY_SOCKET_RED EMPTY_SOCKET_YELLOW EMPTY_SOCKET_BLUE
-- luacheck: globals EMPTY_SOCKET_HYDRAULIC EMPTY_SOCKET_COGWHEEL EMPTY_SOCKET_DOMINATION EMPTY_SOCKET_TINKER EMPTY_SOCKET_PRIMORDIAL
-- luacheck: globals GetNumGroupMembers IsInRaid IsInGroup SendChatMessage C_ChatInfo UnitFullName UnitClass GetRealmName UnitGUID UnitExists UnitIsUnit UnitIsConnected
-- luacheck: globals CreateFrame C_Timer NotifyInspect ClearInspectPlayer CanInspect CheckInteractDistance GetTime GetServerTime InCombatLockdown
-- luacheck: globals InspectFrame InspectUnit hooksecurefunc canaccessvalue geterrorhandler

SF.RaidCheck = SF.RaidCheck or {}
local RC = SF.RaidCheck

local RAID_CHECK_REASON = "RAID_CHECK"
local RAID_CHECK_POINT_AWARD_DEFAULT = 0.5
local ATTENDANCE_POINT_NAME = "Attendance Point"
local META_GEM_QUALITY = 4
local MAX_GEM_SOCKETS_TO_SCAN = 8
local INSPECT_CACHE_TTL_SECONDS = 30 -- Background recheck cadence for live inspect data.
local EQUIPMENT_SNAPSHOT_MAX_AGE_SECONDS = 24 * 60 * 60
local INSPECT_RETRY_BASE_SECONDS = 2
local INSPECT_RETRY_MAX_SECONDS = 10
local INSPECT_REQUEST_TIMEOUT_SECONDS = 1.5
-- NotifyInspect often triggers UNIT_INVENTORY_CHANGED for the inspected unit.
-- While the matching request is inside this grace window, treat that event as
-- inspect-payload noise rather than a gear-change authority invalidation.
local INSPECT_INVENTORY_GRACE_SECONDS = 2.0
-- Separate NotifyInspect generations must independently observe a blank before
-- copied prior equipped evidence for that slot is retired.
local INDEPENDENT_BLANK_CONFIRMATIONS = 2
local BACKGROUND_INSPECT_POLL_SECONDS = 5
local MANUAL_INSPECT_INTENT_PAUSE_SECONDS = 30
local MANUAL_INSPECT_POST_HIDE_PAUSE_SECONDS = 2
local SLOT_DEFS = {
	head = { label = "Head", slots = { INVSLOT_HEAD } },
	neck = { label = "Neck", slots = { INVSLOT_NECK } },
	shoulders = { label = "Shoulders", slots = { INVSLOT_SHOULDER } },
	back = { label = "Back", slots = { INVSLOT_BACK } },
	chest = { label = "Chest", slots = { INVSLOT_CHEST } },
	wrist = { label = "Wrist", slots = { INVSLOT_WRIST } },
	hands = { label = "Gloves", slots = { INVSLOT_HAND } },
	belt = { label = "Belt", slots = { INVSLOT_WAIST } },
	legs = { label = "Legs", slots = { INVSLOT_LEGS } },
	boots = { label = "Boots", slots = { INVSLOT_FEET } },
	rings = { label = "Ring", slots = { INVSLOT_FINGER1, INVSLOT_FINGER2 } },
	trinkets = { label = "Trinket", slots = { INVSLOT_TRINKET1, INVSLOT_TRINKET2 } },
	mainHand = { label = "Main Hand", slots = { INVSLOT_MAINHAND } },
	offHand = { label = "Off Hand", slots = { INVSLOT_OFFHAND } },
}

local function CalculateInspectRetryDelay(failCount)
	local attempts = math.max(1, tonumber(failCount) or 1)
	return math.min(INSPECT_RETRY_MAX_SECONDS, INSPECT_RETRY_BASE_SECONDS * attempts)
end

local function CanAccessValue(value)
	return not canaccessvalue or canaccessvalue(value)
end

local function GetAccessibleUnitGUID(unit)
	if not unit or type(unit) ~= "string" or unit == "" or not UnitGUID then
		return nil
	end

	local guid = UnitGUID(unit)
	if not CanAccessValue(guid) then
		return nil
	end
	return guid
end

local TROUBLESHOOTING_COLUMNS = {
	{ key = "head", label = "Head", shortLabel = "Hd", inventorySlot = INVSLOT_HEAD },
	{ key = "neck", label = "Neck", shortLabel = "Nk", inventorySlot = INVSLOT_NECK },
	{ key = "shoulders", label = "Shoulders", shortLabel = "Sh", inventorySlot = INVSLOT_SHOULDER },
	{ key = "back", label = "Back", shortLabel = "Bk", inventorySlot = INVSLOT_BACK },
	{ key = "chest", label = "Chest", shortLabel = "Ch", inventorySlot = INVSLOT_CHEST },
	{ key = "wrist", label = "Wrist", shortLabel = "Wr", inventorySlot = INVSLOT_WRIST },
	{ key = "hands", label = "Gloves", shortLabel = "Gl", inventorySlot = INVSLOT_HAND },
	{ key = "belt", label = "Belt", shortLabel = "Bt", inventorySlot = INVSLOT_WAIST },
	{ key = "legs", label = "Legs", shortLabel = "Lg", inventorySlot = INVSLOT_LEGS },
	{ key = "boots", label = "Boots", shortLabel = "Ft", inventorySlot = INVSLOT_FEET },
	{ key = "rings", label = "Ring 1", shortLabel = "R1", inventorySlot = INVSLOT_FINGER1 },
	{ key = "rings", label = "Ring 2", shortLabel = "R2", inventorySlot = INVSLOT_FINGER2 },
	{ key = "trinkets", label = "Trinket 1", shortLabel = "T1", inventorySlot = INVSLOT_TRINKET1 },
	{ key = "trinkets", label = "Trinket 2", shortLabel = "T2", inventorySlot = INVSLOT_TRINKET2 },
	{ key = "mainHand", label = "Weapon", shortLabel = "MH", inventorySlot = INVSLOT_MAINHAND },
	{ key = "offHand", label = "Off Hand", shortLabel = "OH", inventorySlot = INVSLOT_OFFHAND },
}

local function NormalizeNameRealm(name, realm)
	if not CanAccessValue(name) or not CanAccessValue(realm) then
		return nil
	end
	if not name or name == "" then return nil end
	realm = realm or GetRealmName()
	if not CanAccessValue(realm) then
		return nil
	end
	if realm then realm = realm:gsub("%s+", "") end
	local full = realm and (name .. "-" .. realm) or name
	if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
		return SF.NameUtil.NormalizeNameRealm(full) or full
	end
	return full
end

local function ShortName(full)
	if type(full) ~= "string" then return "Unknown" end
	return full:match("^[^%-]+") or full
end

local function ToWoWHexColor(color)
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

local function ColorizeUnitName(unit, name)
	if not unit or not name or name == "" then
		return name or "Unknown"
	end

	local _, classToken = UnitClass(unit)
	local classData = classToken and SF.WOW_CLASSES and SF.WOW_CLASSES[classToken]
	if classData and classData.colorCode then
		return string.format("%s%s|r", ToWoWHexColor(classData.colorCode), name)
	end

	return name
end

local function ColorizeProfileMemberName(profile, memberId, name)
	if not profile or type(profile.GetMemberByID) ~= "function" or not name or name == "" then
		return name or "Unknown"
	end

	local member = profile:GetMemberByID(memberId)
	local classData = member and member.class and SF.WOW_CLASSES and SF.WOW_CLASSES[member.class]
	if classData and classData.colorCode then
		return string.format("%s%s|r", ToWoWHexColor(classData.colorCode), name)
	end

	return name
end

local function ParseEnchantIdFromLink(link)
	if type(link) ~= "string" then return nil end
	local itemString = link:match("item:([%-%d:]+)")
	if not itemString then return nil end
	local _, enchantId = strsplit(":", itemString)
	if enchantId and enchantId ~= "" and enchantId ~= "0" then
		return enchantId
	end
	return nil
end

local function HasEnchant(link)
	if type(link) ~= "string" then return false end

	-- Primary: parse enchantId directly from the item link string.
	if ParseEnchantIdFromLink(link) then
		return true
	end

	-- Fallback: use C_Item.GetItemEnchantID if the client provides it.
	-- In TWW (11.0+), GetInventoryItemLink for inspected players may
	-- temporarily return a link with enchantId=0 before the full item
	-- data resolves; this API reads from the resolved item cache instead.
	if C_Item and C_Item.GetItemEnchantID then
		local ok, enchantID = pcall(C_Item.GetItemEnchantID, link)
		if ok and type(enchantID) == "number" and enchantID ~= 0 then
			return true
		end
	end

	return false
end

local function GetItemIdentity(link)
	if type(link) ~= "string" or not GetItemInfoInstant then
		return nil, nil, nil
	end
	local _, _, _, equipLoc, _, classID, subClassID = GetItemInfoInstant(link)
	if type(equipLoc) ~= "string" or equipLoc == "" then
		equipLoc = nil
	end
	return equipLoc, tonumber(classID), tonumber(subClassID)
end

local function GetItemEquipLocation(link)
	local equipLoc = GetItemIdentity(link)
	return equipLoc
end

local function GetItemStatsSafe(link)
	if type(link) ~= "string" then return nil end

	if GetItemStats then
		local ok, stats = pcall(GetItemStats, link)
		if ok and type(stats) == "table" then
			return stats
		end
	end

	if C_Item and C_Item.GetItemStats then
		local ok, stats = pcall(C_Item.GetItemStats, link)
		if ok and type(stats) == "table" then
			return stats
		end
	end

	return nil
end

local function IsGemPresentInSocket(link, i)
	-- C_Item.GetItemGemID reads the gem's item ID directly from the item link
	-- without requiring the gem's data to be loaded in item sparse.
	-- GetItemGem (C_Item.GetItemGem) may return nil for a filled socket when the
	-- gem's item data has not yet been cached, causing false missing-gem reports.
	if C_Item and C_Item.GetItemGemID then
		local ok, gemID = pcall(C_Item.GetItemGemID, link, i)
		if ok then
			return type(gemID) == "number" and gemID ~= 0
		end
	end

	-- Fallback: parse gem IDs directly from the item link string.
	-- Gem fields start at position 3 (0-indexed) in the item string:
	-- item:itemID:enchantID:gem1:gem2:gem3:gem4:...
	if type(link) == "string" then
		local itemString = link:match("item:([%-%d:]+)")
		if itemString then
			local fields = { strsplit(":", itemString) }
			-- Gem slots occupy fields 3-6 (indices 3+i-1 in the array, offset by 2 for itemId & enchant)
			local fieldIndex = 2 + i
			local gemField = fields[fieldIndex]
			if gemField and gemField ~= "" and gemField ~= "0" then
				return true
			end
		end
	end

	return (GetItemGem ~= nil) and (GetItemGem(link, i) ~= nil) or false
end

local function CountGemsFilledFromLink(link)
	-- Parse gem IDs directly from the item link to detect filled sockets
	-- without depending on GetItemGem/C_Item API calls which may fail for
	-- inspected players whose gem item data isn't locally cached.
	if type(link) ~= "string" then return 0 end
	local itemString = link:match("item:([%-%d:]+)")
	if not itemString then return 0 end
	local fields = { strsplit(":", itemString) }
	local filled = 0
	-- Gem fields are at indices 3-6 in the item string fields array
	for idx = 3, math.min(6, #fields) do
		local gemField = fields[idx]
		if gemField and gemField ~= "" and gemField ~= "0" then
			filled = filled + 1
		end
	end
	return filled
end

local function CountSocketsFromItemStats(link)
	local stats = GetItemStatsSafe(link) or {}
	local sockets = 0
	for stat, value in pairs(stats) do
		if type(stat) == "string" and stat:match("^EMPTY_SOCKET") then
			sockets = sockets + (tonumber(value) or 0)
		end
	end
	return sockets
end

local function CountItemSockets(link)
	-- Prefer the dedicated socket-count API when it accepts an item link.
	-- A zero/failed result is ignored because some clients only support
	-- ItemLocation inputs; fall back to EMPTY_SOCKET* stats in that case.
	if C_Item and C_Item.GetItemNumSockets then
		local ok, num = pcall(C_Item.GetItemNumSockets, link)
		if ok then
			num = tonumber(num)
			if num and num > 0 then
				return num
			end
		end
	end

	return CountSocketsFromItemStats(link)
end

local function GetGemSocketLineType()
	if Enum and Enum.TooltipDataLineType and Enum.TooltipDataLineType.GemSocket then
		return Enum.TooltipDataLineType.GemSocket
	end
	return 3
end

local function IsLocalizedEmptySocketText(text)
	if type(text) ~= "string" or text == "" then
		return false
	end

	if EMPTY_SOCKET_PRISMATIC and text == EMPTY_SOCKET_PRISMATIC then return true end
	if EMPTY_SOCKET_META and text == EMPTY_SOCKET_META then return true end
	if EMPTY_SOCKET_RED and text == EMPTY_SOCKET_RED then return true end
	if EMPTY_SOCKET_YELLOW and text == EMPTY_SOCKET_YELLOW then return true end
	if EMPTY_SOCKET_BLUE and text == EMPTY_SOCKET_BLUE then return true end
	if EMPTY_SOCKET_HYDRAULIC and text == EMPTY_SOCKET_HYDRAULIC then return true end
	if EMPTY_SOCKET_COGWHEEL and text == EMPTY_SOCKET_COGWHEEL then return true end
	if EMPTY_SOCKET_DOMINATION and text == EMPTY_SOCKET_DOMINATION then return true end
	if EMPTY_SOCKET_TINKER and text == EMPTY_SOCKET_TINKER then return true end
	if EMPTY_SOCKET_PRIMORDIAL and text == EMPTY_SOCKET_PRIMORDIAL then return true end

	return false
end

local function SurfaceTooltipTable(data)
	if type(data) == "table" and TooltipUtil and TooltipUtil.SurfaceArgs then
		pcall(TooltipUtil.SurfaceArgs, data)
	end
end

local function CountEmptySocketsFromTooltip(link)
	if type(link) ~= "string" or not (C_TooltipInfo and C_TooltipInfo.GetHyperlink) then
		return 0, 0, true
	end

	local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then
		return 0, 0, false
	end

	SurfaceTooltipTable(data)

	local gemSocketType = GetGemSocketLineType()
	local empty = 0
	local total = 0
	for i = 1, #data.lines do
		local line = data.lines[i]
		if type(line) == "table" then
			SurfaceTooltipTable(line)
			if line.type == gemSocketType then
				total = total + 1
				local text = line.leftText
				if IsLocalizedEmptySocketText(text) or type(text) ~= "string" or text == "" then
					empty = empty + 1
				end
			end
		end
	end

	return empty, total, #data.lines > 0
end

local function HasMissingGems(link)
	if type(link) ~= "string" then return false end

	-- The item tooltip is the same source players see, including bonus-ID
	-- prismatic sockets that may not appear in GetItemStats or gem link fields.
	local emptyFromTooltip, socketsFromTooltip = CountEmptySocketsFromTooltip(link)
	if socketsFromTooltip > 0 then
		return emptyFromTooltip > 0
	end

	-- Every socket on the item must contain a gem. Socket count comes from
	-- item stats / C_Item; fill state is checked per index so one empty
	-- socket still fails even when other sockets are filled.
	local sockets = CountItemSockets(link)
	if sockets == 0 then
		return false
	end

	for i = 1, sockets do
		if not IsGemPresentInSocket(link, i) then
			return true
		end
	end

	return false
end

local function GetDetailedItemLevelSafe(link)
	if type(link) ~= "string" then return nil end

	if GetDetailedItemLevelInfo then
		local ok, itemLevel = pcall(GetDetailedItemLevelInfo, link)
		if ok and tonumber(itemLevel) then
			return tonumber(itemLevel)
		end
	end

	if C_Item and C_Item.GetDetailedItemLevelInfo then
		local ok, itemLevel = pcall(C_Item.GetDetailedItemLevelInfo, link)
		if ok and tonumber(itemLevel) then
			return tonumber(itemLevel)
		end
	end

	return nil
end

local function IsEpicQualityLink(link)
	if type(link) ~= "string" then return false end
	local colorCode = link:match("|c(%x%x%x%x%x%x%x%x)|H")
	return colorCode ~= nil and colorCode:lower() == "ffa335ee"
end

local function IsMetaGemSocketed(gemName, gemLink, gemID)
	if IsEpicQualityLink(gemLink) or IsEpicQualityLink(gemName) then
		return true, false
	end

	local infoArg = gemLink or gemName or gemID
	if GetItemInfo and infoArg then
		local _, itemLink, quality = GetItemInfo(infoArg)
		if quality == META_GEM_QUALITY then
			return true, false
		end
		if IsEpicQualityLink(itemLink) then
			return true, false
		end
		if quality ~= nil then
			return false, false
		end
		return false, true
	end

	if gemLink or gemName or gemID then
		return false, true
	end

	return false, false
end

local function GetSocketedGemIdentity(link, gemIndex)
	local gemID = nil
	if C_Item and C_Item.GetItemGemID then
		local ok, id = pcall(C_Item.GetItemGemID, link, gemIndex)
		if ok and type(id) == "number" and id ~= 0 then
			gemID = id
		end
	end

	local gemName, gemLink = nil, nil
	if GetItemGem then
		gemName, gemLink = GetItemGem(link, gemIndex)
	end

	if not gemID and type(link) == "string" then
		local itemString = link:match("item:([%-%d:]+)")
		if itemString then
			local fields = { strsplit(":", itemString) }
			local gemField = fields[2 + gemIndex]
			local parsedId = tonumber(gemField)
			if parsedId and parsedId ~= 0 then
				gemID = parsedId
			end
		end
	end

	return gemName, gemLink, gemID
end

local function HasEquippedMetaGem(unit)
	for _, slotDef in pairs(SLOT_DEFS) do
		for idx = 1, #slotDef.slots do
			local link = GetInventoryItemLink(unit, slotDef.slots[idx])
			if type(link) == "string" then
				for gemIndex = 1, MAX_GEM_SOCKETS_TO_SCAN do
					local gemName, gemLink, gemID = GetSocketedGemIdentity(link, gemIndex)
					local isMeta = IsMetaGemSocketed(gemName, gemLink, gemID)
					if isMeta then
						return true
					end
				end
			end
		end
	end

	return false
end

-- Tri-state from RaidEquipment.Policy: true exempt, false missing, nil unresolved.
-- Nil must not become a missing Off Hand. Policy owns that verdict.
local function MainHandAllowsEmptyOffHand(link)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.MainHandAllowsEmptyOffHand then
		if type(link) ~= "string" or link == "" then
			return false
		end
		return Policy.MainHandAllowsEmptyOffHand({
			empty = false,
			link = link,
			linkComplete = true,
		})
	end
	if type(link) ~= "string" then
		return false
	end
	return GetItemEquipLocation(link) == "INVTYPE_2HWEAPON"
end

local function CanReceiveWeaponEnchant(link)
	if type(link) ~= "string" then return false end
	local equipLoc = GetItemEquipLocation(link)
	if not equipLoc then return false end
	return equipLoc == "INVTYPE_WEAPON"
		or equipLoc == "INVTYPE_WEAPONMAINHAND"
		or equipLoc == "INVTYPE_WEAPONOFFHAND"
		or equipLoc == "INVTYPE_2HWEAPON"
end

local function ShouldCheckEnchant(slotDef, link)
	if slotDef ~= SLOT_DEFS.offHand then
		return true
	end

	if CanReceiveWeaponEnchant(link) then
		return true
	end

	-- Held-in-offhand items and shields do not use weapon enchants.
	-- If item metadata is unavailable for an equipped offhand, skip the enchant
	-- warning to avoid false positives until the client can resolve the item.
	return false
end

local function GetAddonOwnedAuditConfig()
	return {
		checkGemsInSockets = true,
		requireMetaGem = false,
		slots = {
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
		},
	}
end

local function ShouldCheckTroubleshootingEnchant(slotKey, link)
	if slotKey == "head" or slotKey == "shoulders" or slotKey == "chest"
		or slotKey == "legs" or slotKey == "boots" or slotKey == "rings" or slotKey == "mainHand" then
		return true
	end
	if slotKey == "offHand" then
		return ShouldCheckEnchant(SLOT_DEFS.offHand, link)
	end
	return false
end

local function GetRaidCheckSlotConfigKey(slotKey, link)
	-- Raid Check evaluates physical equipment slots, but the settings model
	-- now exposes a logical "weapon" toggle that covers main-hand weapons and
	-- offhand weapons alike. Empty offhands and non-weapon offhands keep using
	-- the physical offhand toggle because there is no weapon item to classify.
	if slotKey == "mainHand" then
		return "weapon"
	end

	if slotKey == "offHand" and link and CanReceiveWeaponEnchant(link) then
		return "weapon"
	end

	return slotKey
end

local function IsSlotEnabledInConfig(cfg, slotKey, link)
	if not cfg or type(cfg.slots) ~= "table" then
		return false
	end

	local configKey = GetRaidCheckSlotConfigKey(slotKey, link)
	return cfg.slots[configKey] and true or false
end

local function IsSelfUnit(unit)
	if not unit then
		return false
	end

	if unit == "player" then
		return true
	end

	if UnitIsUnit then
		local isSelf = UnitIsUnit(unit, "player")
		if not CanAccessValue(isSelf) then
			return false
		end
		return isSelf and true or false
	end

	return false
end

local function GetTroubleshootingCaptureUnit(unit)
	if IsSelfUnit(unit) then
		return "player"
	end
	return unit
end

local function IsUnitInInspectRange(unit)
	if not unit then
		return false
	end

	if CheckInteractDistance then
		if InCombatLockdown and InCombatLockdown() then
			return false
		end
		return CheckInteractDistance(unit, 1) ~= false
	end
	return true
end

local function IsInspectPausedForCombat()
	return InCombatLockdown and InCombatLockdown() or false
end

local function IsInspectFrameShown()
	return InspectFrame and InspectFrame.IsShown and InspectFrame:IsShown() or false
end

local function HasActiveLootHelperSession()
	if not SF.LootHelperSync or type(SF.LootHelperSync.IsSessionActive) ~= "function" then
		return false
	end

	return SF.LootHelperSync:IsSessionActive()
end

-- Session id for stamping runtime last-good equipment observations. Nil when no
-- Loot Helper session is active so previous-session data cannot match a later check.
local function GetActiveLootHelperSessionId()
	if not HasActiveLootHelperSession() then
		return nil
	end
	local sync = SF.LootHelperSync
	if type(sync.GetSessionId) ~= "function" then
		return nil
	end
	local sessionId = sync:GetSessionId()
	if type(sessionId) ~= "string" or sessionId == "" then
		return nil
	end
	return sessionId
end

local function CanInspectUnitNow(unit)
	return unit
		and UnitExists and UnitExists(unit)
		and not IsInspectPausedForCombat()
		and CanInspect and CanInspect(unit)
		and IsUnitInInspectRange(unit)
end

-- Raid rosters can retain disconnected members. Only an explicit false is treated
-- as offline so test doubles and older API shims keep their previous behavior.
local function IsKnownOfflineUnit(unit)
	return unit ~= nil and UnitIsConnected ~= nil and UnitIsConnected(unit) == false
end

local function GetSnapshotSlotLink(slotsByInventory, inventorySlot)
	local slotData = slotsByInventory and slotsByInventory[inventorySlot]
	return slotData and slotData.link or nil
end

-- Returns true when a slot has evidence that an item is equipped (texture or
-- itemId present) but the full item link has not loaded yet.  This allows the
-- raid check to distinguish between "slot is empty" and "item data is still
-- loading" to avoid false positives.
local function IsSlotItemDataPending(slotsByInventory, inventorySlot)
	local slotData = slotsByInventory and slotsByInventory[inventorySlot]
	if type(slotData) ~= "table" then
		return false
	end
	if slotData.link then
		return false
	end
	local itemId = tonumber(slotData.itemId)
	if (itemId and itemId > 0) or slotData.texture then
		return true
	end
	return false
end

-- Returns true when a slot has a link but the link looks like it may be a
-- stub with incomplete modification data.  In TWW (11.0+), inspect responses
-- can arrive in stages: the item placement is known immediately, but enchant,
-- gem, and bonus ID data may not be populated in the link until the full item
-- resolution completes.  Detecting this avoids caching false "missing enchant"
-- or "missing gem" results.
local function IsSlotLinkPotentiallyIncomplete(slotsByInventory, inventorySlot)
	local slotData = slotsByInventory and slotsByInventory[inventorySlot]
	if type(slotData) ~= "table" or not slotData.link then
		return false
	end

	-- Player inventory links from GetInventoryItemLink("player") are authoritative.
	-- The inspect-stub heuristic must not treat an unenchanted local item without
	-- bonus IDs as still-loading; that falsely burned Raid Check attempt caps.
	if slotData.authoritative == true then
		return false
	end

	local link = slotData.link
	local itemString = link:match("item:([%-%d:]+)")
	if not itemString then
		return false
	end

	-- Split the item string and inspect modification fields.
	-- Format: itemID:enchantID:gem1:gem2:gem3:gem4:suffixID:uniqueID:level:...
	-- If ALL modification fields (enchant + gems + suffix, indices 2-7) are
	-- empty/zero, the link is likely a stub that has not fully resolved yet.
	local fields = { strsplit(":", itemString) }
	if #fields < 7 then
		-- Very short link; could be incomplete or non-standard.
		return true
	end

	for i = 2, math.min(7, #fields) do
		local v = fields[i]
		if v and v ~= "" and v ~= "0" then
			-- At least one modification field is populated; link looks complete.
			return false
		end
	end

	-- Bonus IDs / itemContext mean inspect data has resolved. An unenchanted
	-- item with empty sockets is a complete link, not a TWW inspect stub.
	-- Format after uniqueID: linkLevel:spec:modifiersMask:itemContext:numBonusIDs:...
	-- Inspect stubs often include linkLevel (field 9) plus the item's base
	-- itemLevel from GetDetailedItemLevelInfo before gems/enchants populate,
	-- so itemLevel is not a completeness signal.
	local itemContext = tonumber(fields[12])
	local numBonusIDs = tonumber(fields[13])
	if (itemContext and itemContext ~= 0) or (numBonusIDs and numBonusIDs > 0) then
		return false
	end

	-- All modification fields are zero/empty.  If the item also has a texture
	-- or itemId (meaning the server confirmed an item is equipped), the link is
	-- likely a stub awaiting full resolution.
	local itemId = tonumber(slotData.itemId)
	if (itemId and itemId > 0) or slotData.texture then
		return true
	end

	return false
end

local function SlotHasAnyItemData(slotData)
	if type(slotData) ~= "table" then
		return false
	end
	if slotData.link then
		return true
	end
	local itemId = tonumber(slotData.itemId)
	if itemId and itemId > 0 then
		return true
	end
	if slotData.texture then
		return true
	end
	return slotData.hasItem and true or false
end

local function HasEquipmentData(slotsByInventory)
	if type(slotsByInventory) ~= "table" then
		return false
	end

	-- Count any populated slot metadata as usable inspect data so raid checks do
	-- not treat an empty placeholder snapshot as a real equipment capture.
	for _, slotData in pairs(slotsByInventory) do
		local itemLevel = type(slotData) == "table" and tonumber(slotData.itemLevel) or nil
		if type(slotData) == "table" and (SlotHasAnyItemData(slotData) or itemLevel ~= nil) then
			return true
		end
	end

	return false
end

local function NormalizeSlotData(slotData)
	if type(slotData) ~= "table" then
		return slotData
	end
	if slotData.hasItem == nil then
		slotData.hasItem = SlotHasAnyItemData(slotData)
	end
	return slotData
end

-- Blizzard's overall equipped item level (character sheet / inspect), not a
-- Spectrum average of the tracked audit slots.
local function CanonicalOverallItemLevel(value)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.CanonicalOverallItemLevel then
		return Policy.CanonicalOverallItemLevel(value)
	end
	local number = tonumber(value)
	if not number or number <= 0 then
		return nil
	end
	return number
end

-- Prefer this capture's Blizzard overall item level. When that read is missing,
-- keep the cache entry's last known overall value. Do not rebuild it from slots.
local function KeepKnownOverallItemLevel(nextValue, previousValue)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.KeepKnownOverallItemLevel then
		return Policy.KeepKnownOverallItemLevel(nextValue, previousValue)
	end
	local nextCanonical = CanonicalOverallItemLevel(nextValue)
	if nextCanonical then
		return nextCanonical
	end
	return CanonicalOverallItemLevel(previousValue)
end

local function ReadAuthoritativeEquippedItemLevel(unit)
	if IsSelfUnit(unit) then
		if C_PaperDollInfo and C_PaperDollInfo.GetAverageItemLevel then
			local ok, _, equipped = pcall(C_PaperDollInfo.GetAverageItemLevel)
			if ok then
				local canonical = CanonicalOverallItemLevel(equipped)
				if canonical then
					return canonical
				end
			end
		end
		if GetAverageItemLevel then
			local ok, _, equipped = pcall(GetAverageItemLevel)
			if ok then
				return CanonicalOverallItemLevel(equipped)
			end
		end
		return nil
	end

	if C_PaperDollInfo and C_PaperDollInfo.GetInspectItemLevel then
		local ok, equipped = pcall(C_PaperDollInfo.GetInspectItemLevel, unit)
		if ok then
			return CanonicalOverallItemLevel(equipped)
		end
	end
	return nil
end

local function RecalculateCapturedSummary(captured)
	if type(captured) ~= "table" then
		return captured
	end
	if type(captured.slotsByInventory) ~= "table" then
		captured.sawAnyData = false
		captured.overallEquippedItemLevel = nil
		captured.averageItemLevel = nil
		return captured
	end

	local sawAnyData = false
	for _, slotData in pairs(captured.slotsByInventory) do
		NormalizeSlotData(slotData)
		if SlotHasAnyItemData(slotData) or slotData.texture then
			sawAnyData = true
		end
	end

	captured.sawAnyData = sawAnyData
	local overall = CanonicalOverallItemLevel(captured.overallEquippedItemLevel)
	captured.overallEquippedItemLevel = overall
	-- Keep the legacy field aligned so display and policy cannot diverge.
	captured.averageItemLevel = overall
	return captured
end

-- Collapse the raid check config into a stable cache key so prepared slot
-- results can be reused until the profile settings actually change.
local function BuildTroubleshootingConfigSignature(cfg)
	if type(cfg) ~= "table" then
		return "none"
	end

	local parts = {
		(cfg.checkGemsInSockets ~= false) and "g1" or "g0",
		(cfg.requireMetaGem and true or false) and "m1" or "m0",
	}
	local slotKeys = {}

	for key in pairs(cfg.slots or {}) do
		slotKeys[#slotKeys + 1] = tostring(key)
	end

	table.sort(slotKeys)
	for _, key in ipairs(slotKeys) do
		parts[#parts + 1] = string.format("%s=%d", key, cfg.slots[key] and 1 or 0)
	end

	return table.concat(parts, ";")
end

-- Forward-declared so early troubleshooting refresh helpers can safely call it
-- before the later shared row-building helpers are defined.
local BuildUnitInfo

local function CollectUnits()
	local units = {}

	if IsInRaid() then
		for i = 1, (GetNumGroupMembers() or 0) do
			table.insert(units, "raid" .. i)
		end
	elseif IsInGroup() then
		for i = 1, (GetNumGroupMembers() or 1) - 1 do
			table.insert(units, "party" .. i)
		end
		table.insert(units, "player")
	else
		table.insert(units, "player")
	end

	return units
end

local function GetProfile()
	return SF.GetActiveProfile and SF:GetActiveProfile() or nil
end

local function GetLiveItemLevelConfig()
	local profile = GetProfile()
	if not profile or type(profile.GetRaidCheckConfig) ~= "function" then
		return nil
	end
	return profile:GetRaidCheckConfig()
end

local function PersistProfileEquipmentSnapshot()
	-- Equipment observations are runtime-only. Legacy profile snapshots stay inert.
	return false
end

local function GetProfileEquipmentSnapshot(memberId)
	local profile = GetProfile()
	if not profile or type(profile.GetRaidCheckEquipmentSnapshot) ~= "function" then
		return nil
	end
	if type(memberId) ~= "string" or memberId == "" then
		return nil
	end
	return profile:GetRaidCheckEquipmentSnapshot(memberId)
end

local function GetEquipmentSnapshotAgeSeconds(snapshot)
	local capturedAt = snapshot and snapshot.capturedAt or nil
	if type(capturedAt) == "number" and capturedAt > 0 then
		local now = GetServerTime and GetServerTime() or nil
		if type(now) ~= "number" or now < capturedAt then
			return nil
		end

		return math.max(0, now - capturedAt)
	end

	local updatedAt = snapshot and snapshot.updatedAt or nil
	if type(updatedAt) ~= "number" or updatedAt <= 0 then
		return nil
	end

	local now = GetTime and GetTime() or nil
	if type(now) ~= "number" or now < updatedAt then
		return nil
	end

	return math.max(0, now - updatedAt)
end

local function IsEquipmentSnapshotFresh(snapshot)
	local ageSeconds = GetEquipmentSnapshotAgeSeconds(snapshot)
	return ageSeconds ~= nil and ageSeconds <= EQUIPMENT_SNAPSHOT_MAX_AGE_SECONDS
end

local function BuildSavedSnapshotMessage(snapshot, whileRefreshing)
	local baseMessage = whileRefreshing
		and "Showing the saved profile snapshot while a fresh inspect loads."
		or "Showing the last saved profile snapshot for this member."
	local ageSeconds = GetEquipmentSnapshotAgeSeconds(snapshot)
	if ageSeconds == nil then
		return baseMessage
	end
	if ageSeconds < 60 then
		return baseMessage .. " Last seen less than a minute ago."
	end
	if ageSeconds < 3600 then
		return string.format("%s Last seen %dm ago.", baseMessage, math.floor(ageSeconds / 60))
	end
	if ageSeconds < 86400 then
		return string.format("%s Last seen %dh ago.", baseMessage, math.floor(ageSeconds / 3600))
	end

	return string.format("%s Last seen %dd ago.", baseMessage, math.floor(ageSeconds / 86400))
end

local function FindUnitByGuidOrId(guid, id)
	if not CanAccessValue(guid) then
		guid = nil
	end
	if not CanAccessValue(id) then
		id = nil
	end

	if guid then
		for _, unit in ipairs(CollectUnits()) do
			local unitGUID = GetAccessibleUnitGUID(unit)
			if unitGUID and unitGUID == guid then
				return unit
			end
		end
	end

	if id then
		for _, unit in ipairs(CollectUnits()) do
			local name, realm = UnitFullName(unit)
			local unitId = NormalizeNameRealm(name, realm)
			if unitId == id then
				return unit
			end
			if unitId and SF.NameUtil and SF.NameUtil.SamePlayer and SF.NameUtil.SamePlayer(unitId, id) then
				return unit
			end
		end
	end

	return nil
end

local function CaptureTroubleshootingInventory(unit)
	unit = GetTroubleshootingCaptureUnit(unit)
	local slotsByInventory = {}
	local sawAnyData = false

	for _, column in ipairs(TROUBLESHOOTING_COLUMNS) do
		local inventorySlot = column and column.inventorySlot
		if inventorySlot and not slotsByInventory[inventorySlot] then
			local link = GetInventoryItemLink(unit, inventorySlot)
			local itemId = GetInventoryItemID and GetInventoryItemID(unit, inventorySlot) or nil
			local texture = GetInventoryItemTexture and GetInventoryItemTexture(unit, inventorySlot) or nil
			if not texture and itemId and C_Item and C_Item.GetItemIconByID then
				local ok, icon = pcall(C_Item.GetItemIconByID, itemId)
				if ok then
					texture = icon
				end
			end
			local itemLevel = GetDetailedItemLevelSafe(link)
			local slotData = {
				link = link,
				itemId = itemId,
				texture = texture,
				itemLevel = itemLevel,
				-- Local player captures are never inspect stubs.
				authoritative = IsSelfUnit(unit) and true or nil,
			}
			slotData.hasItem = SlotHasAnyItemData(slotData)
			slotsByInventory[inventorySlot] = slotData
			if slotData.hasItem or texture then
				sawAnyData = true
			end
		end
	end

	local overallEquippedItemLevel = ReadAuthoritativeEquippedItemLevel(unit)
	return {
		overallEquippedItemLevel = overallEquippedItemLevel,
		averageItemLevel = overallEquippedItemLevel,
		slotsByInventory = slotsByInventory,
		sawAnyData = sawAnyData,
	}
end

function RC:_GetInspectState()
	self._inspectState = self._inspectState or {
		cache = {},
		lastGood = {},
		queue = {},
		queueHead = 1,
		queued = {},
		listeners = {},
		active = nil,
		retired = nil,
		lastIssuedGeneration = 0,
		inspectPausedForCombat = false,
		manualInspectPauseUntil = nil,
		localSnapshot = nil,
		snapshotVersion = 0,
		itemDataGeneration = 0,
		localEquipmentGeneration = 0,
		-- Per-member runtime generation for equipment authority. Bumped on known
		-- gear-change invalidation so in-flight inspect responses stamped earlier
		-- cannot restore lastGood / freshObservation.
		equipmentAuthorityByKey = {},
		lastNotifiedVersion = -1,
		backgroundInspectEnabled = false,
		backgroundInspectConsumers = {},
		backgroundMonitorStarted = false,
		adhocRun = nil,
		preflightOpen = false,
		adhocTickerStarted = false,
		-- Settings Session status: generation scopes lastUiStatus to the current
		-- BeginCheck invocation so a failed new attempt cannot reuse prior success.
		uiStatusGeneration = 0,
		uiStatusListeners = {},
		lastUiStatus = nil,
	}
	self._inspectState.lastGood = self._inspectState.lastGood or {}
	self._inspectState.lastIssuedGeneration = self._inspectState.lastIssuedGeneration or 0
	self._inspectState.equipmentAuthorityByKey = self._inspectState.equipmentAuthorityByKey or {}
	self._inspectState.backgroundInspectConsumers = self._inspectState.backgroundInspectConsumers or {}
	self._inspectState.uiStatusListeners = self._inspectState.uiStatusListeners or {}
	self._inspectState.uiStatusGeneration = self._inspectState.uiStatusGeneration or 0
	return self._inspectState
end

-- Multiple features can require the shared scanner at once. `opts.consumerId`
-- is the stable consumer id; `reason` is only the diagnostic label. One
-- consumer turning off does not stop inspection still required by another.
-- `opts.filter` limits which units that consumer needs; a consumer without a
-- filter requests the whole group.
function RC:SetBackgroundInspectEnabled(enabled, reason, opts)
	self:EnsureInspectSupport()

	local state = self:_GetInspectState()
	state.backgroundInspectConsumers = state.backgroundInspectConsumers or {}
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	local consumerId
	if earlyPrep and earlyPrep.ConsumerId then
		consumerId = earlyPrep.ConsumerId(reason, opts)
	else
		consumerId = (type(reason) == "string" and reason ~= "") and reason or "default"
		if type(opts) == "table" and type(opts.consumerId) == "string" and opts.consumerId ~= "" then
			consumerId = opts.consumerId
		end
	end
	reason = (type(reason) == "string" and reason ~= "") and reason or consumerId
	enabled = enabled and true or false
	local filter = nil
	if enabled and type(opts) == "table" then
		filter = opts.filter
	end

	local prev = state.backgroundInspectConsumers[consumerId]
	if enabled and prev and prev.filter == filter and state.backgroundInspectEnabled then
		return
	end
	if not enabled and not prev then
		return
	end

	local consumers, any
	if earlyPrep and earlyPrep.MutateConsumers then
		local spec = nil
		if enabled then
			spec = { filter = filter }
		end
		consumers, any = earlyPrep.MutateConsumers(state.backgroundInspectConsumers, consumerId, enabled, spec)
		state.backgroundInspectConsumers = consumers
	else
		if enabled then
			state.backgroundInspectConsumers[consumerId] = { filter = filter }
		else
			state.backgroundInspectConsumers[consumerId] = nil
		end
		any = next(state.backgroundInspectConsumers) ~= nil
	end

	if state.backgroundInspectEnabled == any then
		-- A removed unfiltered consumer can leave a whole-raid queue behind a
		-- filtered one. Drop entries that consumer no longer wants.
		self:_PruneQueuedBackgroundInspects(false)
		if enabled then
			self:_RunBackgroundInspectPass()
		end
		return
	end

	state.backgroundInspectEnabled = any and true or false

	if SF.Debug then
		SF.Debug:Info("RAID_CHECK", "Background inspect %s (%s)", state.backgroundInspectEnabled and "enabled" or "disabled", tostring(reason))
	end

	if state.backgroundInspectEnabled then
		self:_StartBackgroundInspectMonitor()
		self:_RunBackgroundInspectPass()
	else
		self:_DiscardQueuedBackgroundInspects()
	end
end

function RC:_QueuedBackgroundInspectWanted(item)
	if type(item) ~= "table" or item.source ~= "background" then
		return true
	end
	local state = self:_GetInspectState()
	if not state.backgroundInspectEnabled then
		return false
	end
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	if not earlyPrep or type(earlyPrep.ConsumerWantsUnit) ~= "function" then
		return true
	end
	return earlyPrep.ConsumerWantsUnit(state.backgroundInspectConsumers, { id = item.id }) and true or false
end

-- Pending background scans belong to the shared consumer flag. Once the last
-- consumer is gone, those queue entries must not keep calling NotifyInspect.
-- While a consumer remains, drop only the entries its filter no longer wants.
function RC:_PruneQueuedBackgroundInspects(dropAll)
	local state = self:_GetInspectState()
	local queue = state.queue
	if type(queue) ~= "table" then
		return 0
	end
	local head = state.queueHead or 1
	if head < 1 then
		head = 1
	end
	local kept = {}
	local removed = 0
	for i = head, #queue do
		local item = queue[i]
		if type(item) == "table" and item.key then
			local drop = item.source == "background" and (dropAll or not self:_QueuedBackgroundInspectWanted(item))
			if drop then
				if type(state.queued) == "table" then
					state.queued[item.key] = nil
				end
				removed = removed + 1
			else
				kept[#kept + 1] = item
			end
		end
	end
	if removed > 0 then
		state.queue = kept
		state.queueHead = 1
	end
	return removed
end

function RC:_DiscardQueuedBackgroundInspects()
	return self:_PruneQueuedBackgroundInspects(true)
end

function RC:_IsInspectPausedForManual(now)
	local state = self:_GetInspectState()
	now = now or (GetTime and GetTime() or 0)
	return IsInspectFrameShown() or (state.manualInspectPauseUntil and state.manualInspectPauseUntil > now) or false
end

function RC:_PauseInspectForManualInspect(reason)
	local state = self:_GetInspectState()
	local now = GetTime and GetTime() or 0
	local pauseUntil = now + MANUAL_INSPECT_INTENT_PAUSE_SECONDS
	if not state.manualInspectPauseUntil or state.manualInspectPauseUntil < pauseUntil then
		state.manualInspectPauseUntil = pauseUntil
	end

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if state.adhocRun and CheckRun then
		CheckRun.SetPause(state.adhocRun, "manual_inspect", true)
		state.adhocRun.status = "paused"
	end

	if state.active then
		local active = state.active
		if CheckRun then
			CheckRun.RetireActive(state, "manual_inspect")
		else
			state.active = nil
		end

		if active.key and not state.queued[active.key] then
			state.queued[active.key] = true
			local insertAt = state.queueHead
			table.insert(state.queue, insertAt, {
				key = active.key,
				guid = active.guid,
				id = active.id,
				aliases = active.aliases,
				source = active.source,
			})
		end
	end

	if SF.Debug then
		SF.Debug:Verbose("RAID_CHECK", "Pausing background inspect for manual inspect (%s)", tostring(reason or "unknown"))
	end

	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()

	if C_Timer and C_Timer.After then
		local expectedUntil = state.manualInspectPauseUntil
		C_Timer.After(math.max(0.1, expectedUntil - now), function()
			if not self or not self._inspectFrame then
				return
			end
			local stillPaused = self:_IsInspectPausedForManual()
			local currentUntil = self:_GetInspectState().manualInspectPauseUntil
			if stillPaused or (currentUntil and expectedUntil and currentUntil > expectedUntil) then
				return
			end
			self:_ResumeInspectAfterManualInspect("pause window elapsed")
		end)
	end
end

function RC:_OnInspectFrameHidden()
	local state = self:_GetInspectState()
	if not state.manualInspectPauseUntil then
		return
	end

	local now = GetTime and GetTime() or 0
	local pauseUntil = now + MANUAL_INSPECT_POST_HIDE_PAUSE_SECONDS
	if state.manualInspectPauseUntil > pauseUntil then
		state.manualInspectPauseUntil = pauseUntil
	end

	if C_Timer and C_Timer.After then
		local expectedUntil = state.manualInspectPauseUntil
		C_Timer.After(math.max(0.1, expectedUntil - now), function()
			if not self or not self._inspectFrame then
				return
			end
			local stillPaused = self:_IsInspectPausedForManual()
			local currentUntil = self:_GetInspectState().manualInspectPauseUntil
			if stillPaused or (currentUntil and expectedUntil and currentUntil > expectedUntil) then
				return
			end
			self:_ResumeInspectAfterManualInspect("InspectFrame hidden")
		end)
	else
		self:_ResumeInspectAfterManualInspect("InspectFrame hidden")
	end
end

function RC:_ResumeInspectAfterManualInspect(reason)
	if self:_IsInspectPausedForManual() then
		return
	end

	local state = self:_GetInspectState()
	if not state.manualInspectPauseUntil then
		return
	end

	state.manualInspectPauseUntil = nil

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if state.adhocRun and CheckRun then
		CheckRun.SetPause(state.adhocRun, "manual_inspect", false)
		if state.adhocRun.status == "paused" and not CheckRun.IsPaused(state.adhocRun) then
			state.adhocRun.status = "running"
			state.adhocRun.lastRunningAt = GetTime and GetTime() or nil
		end
	end

	if SF.Debug then
		SF.Debug:Verbose("RAID_CHECK", "Resuming background inspect after manual inspect (%s)", tostring(reason or "unknown"))
	end

	self:_ProcessInspectQueue()
	self:_RunBackgroundInspectPass()
	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
end

function RC:_MarkTroubleshootingDirty()
	local state = self:_GetInspectState()
	state.snapshotVersion = (state.snapshotVersion or 0) + 1
	return state.snapshotVersion
end

function RC:GetTroubleshootingVersion()
	local state = self:_GetInspectState()
	return state.snapshotVersion or 0
end

-- Bumped only when asynchronous item/tooltip data may change observation
-- content without a new inspect capture. Distinct from the UI snapshot version
-- so one member's INSPECT_READY does not invalidate every Early Preparation skip.
function RC:_BumpItemDataGeneration()
	local state = self:_GetInspectState()
	state.itemDataGeneration = (state.itemDataGeneration or 0) + 1
	return state.itemDataGeneration
end

function RC:GetItemDataGeneration()
	local state = self:_GetInspectState()
	return state.itemDataGeneration or 0
end

function RC:GetLocalEquipmentGeneration()
	local state = self:_GetInspectState()
	return state.localEquipmentGeneration or 0
end

function RC:_InvalidateLocalTroubleshootingSnapshot()
	local state = self:_GetInspectState()
	state.localEquipmentGeneration = (state.localEquipmentGeneration or 0) + 1
	state.localSnapshot = nil
end

function RC:_GetLocalTroubleshootingSnapshot()
	local state = self:_GetInspectState()
	if state.localSnapshot then
		return state.localSnapshot
	end

	-- Cache the player snapshot until gear, profile state, or a manual refresh
	-- invalidates it. This avoids repeating full live inventory scans on every
	-- Equipment page redraw.
	local captured = CaptureTroubleshootingInventory("player")
	state.localSnapshot = {
		overallEquippedItemLevel = captured.overallEquippedItemLevel,
		averageItemLevel = captured.overallEquippedItemLevel,
		slotsByInventory = captured.slotsByInventory,
		sawAnyData = captured.sawAnyData,
		preparedSlotsByConfig = {},
		capturedAt = GetServerTime and GetServerTime() or nil,
	}
	if captured.sawAnyData then
		PersistProfileEquipmentSnapshot(SF:GetPlayerFullIdentifier(), captured)
	end
	return state.localSnapshot
end

function RC:_StoreInspectCacheEntry(entry, aliases)
	if type(entry) ~= "table" then
		return
	end

	local state = self:_GetInspectState()
	entry.aliases = aliases or entry.aliases or {}
	for _, key in ipairs(entry.aliases) do
		if key then
			state.cache[key] = entry
		end
	end
end

function RC:_GetInspectCacheEntryByAliases(aliases)
	local state = self:_GetInspectState()
	for _, key in ipairs(aliases or {}) do
		if key and state.cache[key] then
			return state.cache[key]
		end
	end
	return nil
end

function RC:_GetInspectAliases(unit, info)
	local aliases = {}
	local guid = GetAccessibleUnitGUID(unit)
	local id = info and info.id or nil

	if not CanAccessValue(id) then
		id = nil
	end

	if not id and unit and UnitFullName then
		local name, realm = UnitFullName(unit)
		if CanAccessValue(name) and CanAccessValue(realm) then
			id = NormalizeNameRealm(name, realm)
		end
	end

	if guid and guid ~= "" then
		aliases[#aliases + 1] = guid
	end
	if id and id ~= "" then
		aliases[#aliases + 1] = id
	end

	return aliases, guid, id
end

function RC:_NotifyTroubleshootingListeners(force, reason)
	local state = self:_GetInspectState()
	local version = state.snapshotVersion or 0
	if not force and state.lastNotifiedVersion == version then
		return version
	end

	state.lastNotifiedVersion = version
	for _, callback in pairs(state.listeners) do
		pcall(callback, version, reason)
	end
	return version
end

function RC:_ClearPreparedSlotCaches()
	local state = self:_GetInspectState()
	if state.localSnapshot then
		state.localSnapshot.preparedSlotsByConfig = {}
		state.localSnapshot.readinessObservation = nil
	end

	local seen = {}
	for _, entry in pairs(state.cache) do
		if type(entry) == "table" and not seen[entry] then
			seen[entry] = true
			entry.preparedSlotsByConfig = {}
			entry.readinessObservation = nil
		end
	end

end

function RC:_ApplyTooltipDataRefresh()
	self:_ClearPreparedSlotCaches()
	-- Recapture local gear after item data resolves; a stale incomplete link
	-- must not be reused indefinitely.
	self:_InvalidateLocalTroubleshootingSnapshot()
	self:_BumpItemDataGeneration()
	self:_MarkTroubleshootingDirty()
	-- Early Preparation memoizes non-warning observations by stamp. Item and
	-- tooltip resolution can make the same cache entry evaluable later, so
	-- drop those skips even when no Equipment-page listener is registered.
	RC.CallEarlyPrep("InvalidateObservationSkips", "tooltip")
	local state = self:_GetInspectState()
	if next(state.listeners) then
		self:_NotifyTroubleshootingListeners(false, "tooltip")
	end
end

function RC:_ScheduleTooltipDataRefresh()
	local state = self:_GetInspectState()
	if state.tooltipRefreshScheduled then
		return
	end
	if not (C_Timer and C_Timer.After) then
		self:_ApplyTooltipDataRefresh()
		return
	end

	state.tooltipRefreshScheduled = true
	C_Timer.After(0.25, function()
		local current = self:_GetInspectState()
		current.tooltipRefreshScheduled = false
		self:_ApplyTooltipDataRefresh()
	end)
end

function RC:RegisterTroubleshootingListener(key, callback)
	if not key or type(callback) ~= "function" then
		return
	end

	local state = self:_GetInspectState()
	state.listeners[key] = callback
end

function RC:UnregisterTroubleshootingListener(key)
	if not key then
		return
	end

	local state = self:_GetInspectState()
	state.listeners[key] = nil
end

function RC:CountTroubleshootingListeners()
	local state = self:_GetInspectState()
	local count = 0
	for _ in pairs(state.listeners or {}) do
		count = count + 1
	end
	return count
end

-- Equipment observation authority (runtime inspect pipeline):
-- Central fallback rule: a failed/incomplete refresh may reuse a prior complete
-- same-session observation only when no sufficiently reliable newer evidence
-- contradicts that observation.
-- 1) Authority: only a complete, non-blended capture from an inspect request
--    whose stamped equipmentAuthorityGeneration still matches the member's
--    current generation may write lastGood / freshObservation. Cache entries
--    from invalidated requests are marked authorityInvalidated and are never
--    exposed as verified equipment to Raid Check / Early Preparation / Loot
--    Helper roster readiness consumers (troubleshooting may still show them).
-- 2) Invalidation: known gear-change signals clear member-scoped lastGood/fresh
--    and bump that generation so earlier in-flight responses cannot restore
--    authority. During inventory grace and at INSPECT_READY, Spectrum retires
--    fallback when live/capture evidence conflicts on equipped identity,
--    confirmed presence, or reliably resolved policy-relevant properties
--    (enchant / gem / fresh equipped item level) against a prior complete
--    Prepared *or* Unprepared observation. First-inspect grace may retain a
--    bounded per-request reliable slot snapshot to reconcile with INSPECT_READY
--    when no baseline/lastGood exists yet (item IDs and same-ID enchant/gem/
--    fresh item-level policy evidence). Copied fills, inspect stubs,
--    unresolved gem/link data, and KeepKnownOverallItemLevel carry-forward
--    alone are not proof. Timing alone is not proof of benign inspect noise;
--    live nil is not confirmed emptiness. Residual Retail limit: same-ID swaps
--    that never expose a conflicting live link/property (or independently
--    confirmed presence change) before an obsolete ready may still look
--    consistent.
-- 3) Copied evidence / blanks: blending may copy prior equipped slots into
--    temporary blanks for troubleshooting. Every tracked blank is counted per
--    distinct inspect generation; the whole capture stays non-authoritative
--    while any blank is below INDEPENDENT_BLANK_CONFIRMATIONS. Confirmed empty
--    retires copied equipment and participates in presence-transition checks.

local function SlotItemIdentity(slotData)
	if type(slotData) ~= "table" then
		return nil
	end
	local itemId = tonumber(slotData.itemId)
	if itemId and itemId > 0 then
		return itemId
	end
	if type(slotData.link) == "string" and slotData.link ~= "" then
		return tonumber(string.match(slotData.link, "item:(%d+)"))
	end
	return nil
end

local function BuildEquipmentSlotIdentityMapFromSlots(slotsByInventory)
	local map = {}
	if type(slotsByInventory) ~= "table" then
		return map
	end
	for inventorySlot, slotData in pairs(slotsByInventory) do
		if type(inventorySlot) == "number" then
			local itemId = SlotItemIdentity(slotData)
			if itemId then
				map[inventorySlot] = itemId
			end
		end
	end
	return map
end

-- Equipped identity conflict when both sides report a positive item id.
local function EquipmentSlotIdentityConflict(baseline, observed)
	if type(baseline) ~= "table" or type(observed) ~= "table" then
		return false
	end
	for inventorySlot, baselineId in pairs(baseline) do
		local observedId = observed[inventorySlot]
		if baselineId and observedId and baselineId ~= observedId then
			return true
		end
	end
	return false
end

-- Broader evidence conflict used for authority / fallback retirement:
-- different equipped ids, confirmed-empty vs previously equipped, or newly
-- equipped vs previously confirmed-empty. Unresolved/nil blanks are not
-- confirmed emptiness and must not trigger this path alone.
local function EquipmentEvidenceConflicts(priorEquipped, priorConfirmedEmpty, observedEquipped, observedConfirmedEmpty)
	priorEquipped = priorEquipped or {}
	priorConfirmedEmpty = priorConfirmedEmpty or {}
	observedEquipped = observedEquipped or {}
	observedConfirmedEmpty = observedConfirmedEmpty or {}

	if EquipmentSlotIdentityConflict(priorEquipped, observedEquipped) then
		return true
	end
	for inventorySlot, priorId in pairs(priorEquipped) do
		if priorId and observedConfirmedEmpty[inventorySlot] then
			return true
		end
	end
	for inventorySlot in pairs(priorConfirmedEmpty) do
		if observedEquipped[inventorySlot] then
			return true
		end
	end
	return false
end

local function CopyConfirmedEmptySlots(source)
	local copy = {}
	if type(source) ~= "table" then
		return copy
	end
	for inventorySlot, confirmed in pairs(source) do
		if confirmed and type(inventorySlot) == "number" then
			copy[inventorySlot] = true
		end
	end
	return copy
end

local function MarkCacheEntryAuthorityInvalidated(entry, now)
	if type(entry) ~= "table" then
		return
	end
	entry.authorityInvalidated = true
	entry.independentBlankCounts = nil
	entry.independentBlankGenerations = nil
	entry.confirmedEmptySlots = nil
	now = now or (GetTime and GetTime() or 0)
	if not entry.nextRetryAt or entry.nextRetryAt > now + 0.25 then
		entry.nextRetryAt = now + 0.25
	end
end

function RC:_EquipmentAuthorityKeys(aliases)
	local keys = {}
	for _, alias in ipairs(aliases or {}) do
		if type(alias) == "string" and alias ~= "" then
			keys[#keys + 1] = alias
		end
	end
	return keys
end

function RC:_CurrentEquipmentAuthorityGeneration(aliases)
	local state = self:_GetInspectState()
	state.equipmentAuthorityByKey = state.equipmentAuthorityByKey or {}
	local generation = 0
	for _, key in ipairs(self:_EquipmentAuthorityKeys(aliases)) do
		local value = tonumber(state.equipmentAuthorityByKey[key]) or 0
		if value > generation then
			generation = value
		end
	end
	return generation
end

function RC:_BumpEquipmentAuthorityGeneration(aliases)
	local state = self:_GetInspectState()
	state.equipmentAuthorityByKey = state.equipmentAuthorityByKey or {}
	local nextGeneration = self:_CurrentEquipmentAuthorityGeneration(aliases) + 1
	for _, key in ipairs(self:_EquipmentAuthorityKeys(aliases)) do
		state.equipmentAuthorityByKey[key] = nextGeneration
	end
	return nextGeneration
end

function RC:_RequestMatchesUnit(request, unit)
	if type(request) ~= "table" or not unit then
		return false
	end
	if request.unit and UnitIsUnit and UnitIsUnit(request.unit, unit) then
		return true
	end
	if IsSelfUnit(unit) and request.unit and IsSelfUnit(request.unit) then
		return true
	end

	local unitAliases = self:_GetInspectAliases(unit)
	local unitGuid = GetAccessibleUnitGUID(unit) or (UnitGUID and UnitGUID(unit)) or nil
	if type(request.guid) == "string" and request.guid ~= "" and request.guid == unitGuid then
		return true
	end
	for _, requestAlias in ipairs(request.aliases or {}) do
		if type(requestAlias) == "string" and requestAlias ~= "" then
			if requestAlias == unitGuid then
				return true
			end
			for _, unitAlias in ipairs(unitAliases or {}) do
				if requestAlias == unitAlias then
					return true
				end
				if SF.NameUtil and SF.NameUtil.SamePlayer and SF.NameUtil.SamePlayer(requestAlias, unitAlias) then
					return true
				end
			end
		end
	end
	return false
end

function RC:_GetInspectInventoryGraceRequest(unit, now)
	if not unit then
		return nil
	end
	local state = self:_GetInspectState()
	now = now or (GetTime and GetTime() or 0)
	local candidates = {}
	if state.active then
		candidates[#candidates + 1] = state.active
	end
	-- Late INSPECT_READY after an ordinary timeout still binds to the retired
	-- current generation; keep its inventory grace so accompanying inspect
	-- payload notifications do not bump authority underneath it.
	if state.retired and state.retired.generation == (state.lastIssuedGeneration or 0) then
		candidates[#candidates + 1] = state.retired
	end
	for _, request in ipairs(candidates) do
		if self:_RequestMatchesUnit(request, unit) then
			local graceUntil = tonumber(request.inventoryGraceUntil)
			if graceUntil and now <= graceUntil then
				return request
			end
		end
	end
	return nil
end

function RC:_IsWithinInspectInventoryGrace(unit, now)
	return self:_GetInspectInventoryGraceRequest(unit, now) ~= nil
end

function RC:_BuildEquipmentSlotIdentityMapFromEntry(entry)
	return BuildEquipmentSlotIdentityMapFromSlots(entry and entry.slotsByInventory)
end

function RC:_SampleLiveEquipmentSlotIdentityMap(unit)
	local map = {}
	if not unit then
		return map
	end
	for _, column in ipairs(TROUBLESHOOTING_COLUMNS) do
		local inventorySlot = column and column.inventorySlot
		if type(inventorySlot) == "number" then
			local itemId = GetInventoryItemID and GetInventoryItemID(unit, inventorySlot) or nil
			itemId = tonumber(itemId)
			if (not itemId or itemId <= 0) and GetInventoryItemLink then
				local link = GetInventoryItemLink(unit, inventorySlot)
				if type(link) == "string" and link ~= "" then
					itemId = tonumber(string.match(link, "item:(%d+)"))
				end
			end
			if itemId and itemId > 0 then
				map[inventorySlot] = itemId
			end
		end
	end
	return map
end

-- Live slot evidence for grace-time policy comparison. Missing links stay
-- omitted so unresolved inspect stubs cannot invent contradictions.
function RC:_SampleLiveEquipmentSlotEvidence(unit)
	local slotsByInventory = {}
	if not unit then
		return slotsByInventory
	end
	for _, column in ipairs(TROUBLESHOOTING_COLUMNS) do
		local inventorySlot = column and column.inventorySlot
		if type(inventorySlot) == "number" then
			local link = GetInventoryItemLink and GetInventoryItemLink(unit, inventorySlot) or nil
			local itemId = GetInventoryItemID and GetInventoryItemID(unit, inventorySlot) or nil
			itemId = tonumber(itemId)
			if (not itemId or itemId <= 0) and type(link) == "string" and link ~= "" then
				itemId = tonumber(string.match(link, "item:(%d+)"))
			end
			local texture = GetInventoryItemTexture and GetInventoryItemTexture(unit, inventorySlot) or nil
			if (itemId and itemId > 0) or (type(link) == "string" and link ~= "") or texture then
				slotsByInventory[inventorySlot] = {
					link = link,
					itemId = itemId,
					texture = texture,
					hasItem = true,
				}
			end
		end
	end
	return slotsByInventory
end

function RC:_LookupCompleteLastGoodForAliases(aliases)
	local state = self:_GetInspectState()
	state.lastGood = state.lastGood or {}
	for _, alias in ipairs(aliases or {}) do
		if type(alias) == "string" and alias ~= "" then
			local good = state.lastGood[alias]
			if type(good) == "table"
				and good.complete == true
				and type(good.observation) == "table"
				and type(good.observation.slotsByInventory) == "table"
			then
				return good
			end
		end
	end
	return nil
end

-- Retain only fully resolved live slot evidence on the in-flight request.
-- Fixed tracked-slot map (overwrite, never grow); no global/persistent cache.
local function FilterReliableEquipmentSlotEvidence(slotsByInventory)
	local filtered = {}
	if type(slotsByInventory) ~= "table" then
		return filtered
	end
	local envelope = { slotsByInventory = slotsByInventory }
	for inventorySlot, slotData in pairs(slotsByInventory) do
		if type(inventorySlot) == "number" and type(slotData) == "table" then
			local hasItem = SlotHasAnyItemData(slotData) or slotData.texture or false
			if hasItem
				and type(slotData.link) == "string"
				and slotData.link ~= ""
				and not IsSlotItemDataPending(envelope.slotsByInventory, inventorySlot)
				and not IsSlotLinkPotentiallyIncomplete(envelope.slotsByInventory, inventorySlot)
			then
				local itemId = tonumber(slotData.itemId)
				if not itemId or itemId <= 0 then
					itemId = tonumber(string.match(slotData.link, "item:(%d+)"))
				end
				filtered[inventorySlot] = {
					link = slotData.link,
					itemId = itemId,
					texture = slotData.texture,
					hasItem = true,
				}
			end
		end
	end
	return filtered
end

function RC:_RetainGraceReliableEquipmentEvidence(request, liveSlots, freshItemLevel)
	if type(request) ~= "table" then
		return
	end
	local reliable = FilterReliableEquipmentSlotEvidence(liveSlots)
	if next(reliable) then
		request.graceReliableEquipmentBySlot = request.graceReliableEquipmentBySlot or {}
		for inventorySlot, slotData in pairs(reliable) do
			request.graceReliableEquipmentBySlot[inventorySlot] = slotData
		end
	end
	local canonical = CanonicalOverallItemLevel(freshItemLevel)
	if canonical then
		request.graceFreshItemLevel = canonical
	end
end

function RC:_BuildEquipmentBaselineForAliases(aliases)
	local entry = self:_GetInspectCacheEntryByAliases(aliases)
	local baseline = self:_BuildEquipmentSlotIdentityMapFromEntry(entry)
	local confirmedEmpty = CopyConfirmedEmptySlots(entry and entry.confirmedEmptySlots)
	if next(baseline) or next(confirmedEmpty) then
		return baseline, confirmedEmpty
	end
	local state = self:_GetInspectState()
	state.lastGood = state.lastGood or {}
	for _, alias in ipairs(aliases or {}) do
		local lastGood = state.lastGood[alias]
		local observation = lastGood and lastGood.observation or nil
		baseline = BuildEquipmentSlotIdentityMapFromSlots(observation and observation.slotsByInventory)
		confirmedEmpty = {}
		if type(observation) == "table" and type(observation.slotsByInventory) == "table" then
			for inventorySlot, slotData in pairs(observation.slotsByInventory) do
				-- Prefer explicit empty markers from policy observations only.
				-- Unresolved blanks must not be treated as confirmed emptiness.
				if type(inventorySlot) == "number" and type(slotData) == "table" and slotData.empty == true then
					confirmedEmpty[inventorySlot] = true
				end
			end
		end
		if next(baseline) or next(confirmedEmpty) then
			return baseline, confirmedEmpty
		end
	end
	return baseline, confirmedEmpty
end

function RC:_StampInspectRequestAuthority(request, now)
	if type(request) ~= "table" then
		return
	end
	now = now or (GetTime and GetTime() or 0)
	request.equipmentAuthorityGeneration = self:_CurrentEquipmentAuthorityGeneration(request.aliases)
	request.inventoryGraceUntil = now + INSPECT_INVENTORY_GRACE_SECONDS
	local baseline, confirmedEmpty = self:_BuildEquipmentBaselineForAliases(request.aliases)
	request.equipmentBaselineBySlot = baseline
	request.equipmentBaselineConfirmedEmpty = confirmedEmpty
	request.inventoryObservedDuringGrace = nil
	request.graceReliableEquipmentBySlot = nil
	request.graceFreshItemLevel = nil
end

function RC:_InspectRequestHasEquipmentAuthority(request)
	if type(request) ~= "table" then
		return false
	end
	local stamped = tonumber(request.equipmentAuthorityGeneration)
	if stamped == nil then
		return false
	end
	return stamped == self:_CurrentEquipmentAuthorityGeneration(request.aliases)
end

-- True when a cache entry may back readiness / Early Preparation decisions.
function RC.CacheEntryHasEquipmentAuthority(entry)
	if type(entry) ~= "table" then
		return false
	end
	if entry.authorityInvalidated == true then
		return false
	end
	if entry.blended == true then
		return false
	end
	return entry.status == "ready"
end

local function NoteIndependentBlankObservation(entry, inventorySlot, generation)
	if type(entry) ~= "table" or type(inventorySlot) ~= "number" then
		return 0
	end
	entry.independentBlankCounts = entry.independentBlankCounts or {}
	entry.independentBlankGenerations = entry.independentBlankGenerations or {}
	if generation ~= nil and entry.independentBlankGenerations[inventorySlot] == generation then
		return entry.independentBlankCounts[inventorySlot] or 0
	end
	local count = (entry.independentBlankCounts[inventorySlot] or 0) + 1
	entry.independentBlankCounts[inventorySlot] = count
	if generation ~= nil then
		entry.independentBlankGenerations[inventorySlot] = generation
	end
	return count
end

local function ClearIndependentBlankObservation(entry, inventorySlot)
	if type(entry) ~= "table" or type(inventorySlot) ~= "number" then
		return
	end
	if entry.independentBlankCounts then
		entry.independentBlankCounts[inventorySlot] = nil
	end
	if entry.independentBlankGenerations then
		entry.independentBlankGenerations[inventorySlot] = nil
	end
end

function RC:_InvalidateInspectAliases(aliases)
	local state = self:_GetInspectState()
	for _, key in ipairs(aliases or {}) do
		if key then
			state.cache[key] = nil
			state.queued[key] = nil
		end
	end
end

-- Drop reusable last-good observations for the affected member aliases only.
-- Known gear changes must not leave a stale complete observation eligible for
-- same-session Raid Check fallback.
function RC:_InvalidateLastGoodForAliases(aliases)
	local state = self:_GetInspectState()
	state.lastGood = state.lastGood or {}
	if type(aliases) ~= "table" or #aliases == 0 then
		return
	end

	local clearIds = {}
	for id in pairs(state.lastGood) do
		if type(id) == "string" and id ~= "" then
			for _, alias in ipairs(aliases) do
				if type(alias) == "string" and alias ~= "" then
					local same = id == alias
					if not same and SF.NameUtil and SF.NameUtil.SamePlayer then
						same = SF.NameUtil.SamePlayer(id, alias) and true or false
					end
					if same then
						clearIds[id] = true
						break
					end
				end
			end
		end
	end

	local adhocPlayers = state.adhocRun and state.adhocRun.players or nil
	for id in pairs(clearIds) do
		state.lastGood[id] = nil
		local player = adhocPlayers and adhocPlayers[id] or nil
		if player then
			player.lastGood = nil
			-- A known equipment change also invalidates any complete observation
			-- already attached to this run for the same member.
			player.freshObservation = nil
			player.policyResult = nil
		end
	end
end

function RC:_InvalidateLastGoodForUnit(unit)
	if not unit then
		return
	end

	local aliases = {}
	if IsSelfUnit(unit) then
		local selfId = SF.GetPlayerFullIdentifier and SF:GetPlayerFullIdentifier() or nil
		if type(selfId) == "string" and selfId ~= "" then
			aliases[#aliases + 1] = selfId
		end
		local guid = GetAccessibleUnitGUID and GetAccessibleUnitGUID("player") or nil
		if type(guid) ~= "string" or guid == "" then
			guid = UnitGUID and UnitGUID("player") or nil
		end
		if type(guid) == "string" and guid ~= "" then
			aliases[#aliases + 1] = guid
		end
	else
		aliases = self:_GetInspectAliases(unit)
	end
	self:_InvalidateLastGoodForAliases(aliases)
end

-- opts.clearLastGood:
--   true  → clear member-scoped lastGood (equipment change)
--   false → keep lastGood (bag-only local inventory noise)
--   nil   → clear for remote units; keep for self (self bag events use this path)
-- opts.forceEquipmentAuthorityInvalidate:
--   true → apply clearLastGood / generation bump even inside inspect inventory grace
function RC:_InvalidateInspectUnit(unit, opts)
	if not unit then
		return
	end
	opts = opts or {}
	local clearLastGood = opts.clearLastGood
	if clearLastGood == nil then
		clearLastGood = not IsSelfUnit(unit)
	end

	-- During inspect inventory grace, timing alone does not prove the event is
	-- benign NotifyInspect payload noise. Invalidate immediately only when live
	-- equipped identity/presence conflicts with the request baseline, or when
	-- reliably resolved live modifiers contradict a prior complete Prepared or
	-- Unprepared observation (same evidence rule as INSPECT_READY). Blank /
	-- still-loading slots and incomplete links are not treated as conflicts, so
	-- ordinary NotifyInspect-driven UNIT_INVENTORY_CHANGED stays non-destructive.
	-- When there is no baseline/lastGood yet, retain a bounded reliable grace
	-- snapshot on the request for ready-time reconciliation.
	if clearLastGood and not opts.forceEquipmentAuthorityInvalidate then
		local graceRequest = self:_GetInspectInventoryGraceRequest(unit)
		if graceRequest then
			local baseline = graceRequest.equipmentBaselineBySlot or {}
			local baselineConfirmedEmpty = graceRequest.equipmentBaselineConfirmedEmpty or {}
			local liveMap = self:_SampleLiveEquipmentSlotIdentityMap(unit)
			local liveSlots = self:_SampleLiveEquipmentSlotEvidence(unit)
			local freshItemLevel = ReadAuthoritativeEquippedItemLevel(unit)
			local identityConflict = EquipmentEvidenceConflicts(
				baseline,
				baselineConfirmedEmpty,
				liveMap,
				{}
			)
			local policyConflict = false
			if not identityConflict then
				local priorGood = self:_LookupCompleteLastGoodForAliases(graceRequest.aliases)
				if priorGood and priorGood.policy and priorGood.policy.complete == true then
					local inspectState = self:_GetInspectState()
					local policyConfig = (inspectState.adhocRun and inspectState.adhocRun.cfg)
						or GetLiveItemLevelConfig()
					policyConflict = self:_ReliableEvidenceContradictsPriorObservation(
						priorGood,
						{ slotsByInventory = liveSlots },
						freshItemLevel,
						policyConfig
					)
				end
			end
			if identityConflict or policyConflict then
				-- Fall through into the normal clearLastGood / bump path.
			else
				self:_RetainGraceReliableEquipmentEvidence(graceRequest, liveSlots, freshItemLevel)
				graceRequest.inventoryObservedDuringGrace = true
				self:_MarkTroubleshootingDirty()
				self:_NotifyTroubleshootingListeners()
				return
			end
		end
	end

	if IsSelfUnit(unit) then
		self:_InvalidateLocalTroubleshootingSnapshot()
		if clearLastGood then
			local aliases = {}
			local selfId = SF.GetPlayerFullIdentifier and SF:GetPlayerFullIdentifier() or nil
			if type(selfId) == "string" and selfId ~= "" then
				aliases[#aliases + 1] = selfId
			end
			local guid = GetAccessibleUnitGUID and GetAccessibleUnitGUID("player") or nil
			if type(guid) ~= "string" or guid == "" then
				guid = UnitGUID and UnitGUID("player") or nil
			end
			if type(guid) == "string" and guid ~= "" then
				aliases[#aliases + 1] = guid
			end
			self:_BumpEquipmentAuthorityGeneration(aliases)
			self:_InvalidateLastGoodForUnit("player")
		end
		self:_MarkTroubleshootingDirty()
		if SF.Debug then
			SF.Debug:Verbose("RAID_CHECK", "Player inventory changed; notifying troubleshooting listeners")
		end
		self:_NotifyTroubleshootingListeners()
		return
	end

	local aliases = self:_GetInspectAliases(unit)
	self:_InvalidateInspectAliases(aliases)
	if clearLastGood then
		self:_BumpEquipmentAuthorityGeneration(aliases)
		self:_InvalidateLastGoodForAliases(aliases)
	end
	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
end

-- A blended or authority-invalidated cache entry is not a source of
-- authoritative empty-slot conclusions. Blended (non-invalidated) entries may
-- still supply unresolved equipped-slot evidence for the next partial inspect.
function RC.InspectFallbackEntry(entry)
	if type(entry) ~= "table" or entry.blended == true or entry.authorityInvalidated == true then
		return nil
	end
	return entry
end

function RC.InspectUnresolvedEntry(entry)
	if type(entry) ~= "table" or entry.blended ~= true or entry.authorityInvalidated == true then
		return nil
	end
	return entry
end

-- Early Preparation evaluation must not stop the shared inspect monitor or
-- skip remaining roster/combat work. Keep unexpected errors observable.
function RC.CallEarlyPrep(method, ...)
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	if not (earlyPrep and type(earlyPrep[method]) == "function") then
		return
	end
	local ok, err = pcall(earlyPrep[method], earlyPrep, ...)
	if ok then
		return
	end
	local handler = geterrorhandler and geterrorhandler()
	if type(handler) == "function" then
		handler(err)
		return
	end
	if SF.Debug then
		SF.Debug:Error("RAID_CHECK", "Early preparation %s failed: %s", tostring(method), tostring(err))
	end
end

function RC:_PrimeBackgroundInspectQueue()
	local state = self:_GetInspectState()
	if not state.backgroundInspectEnabled then
		return
	end

	if IsInspectPausedForCombat() or self:_IsInspectPausedForManual() then
		return
	end
	if state.adhocRun and (state.adhocRun.status == "running" or state.adhocRun.status == "paused") then
		return
	end

	local now = GetTime and GetTime() or 0
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	local openedPass = false
	if earlyPrep and type(earlyPrep.BeginMembershipPass) == "function" then
		earlyPrep:BeginMembershipPass()
		openedPass = true
	end

	-- End the membership pass even when queueing throws, then surface the error.
	local ok, err = pcall(function()
		for _, unit in ipairs(CollectUnits()) do
			if not IsSelfUnit(unit) then
				local info = BuildUnitInfo(unit)
				local wanted = true
				if earlyPrep and earlyPrep.ConsumerWantsUnit then
					wanted = earlyPrep.ConsumerWantsUnit(state.backgroundInspectConsumers, info)
				end
				if info.id and wanted then
					local aliases = self:_GetInspectAliases(unit, info)
					local cacheEntry = self:_GetInspectCacheEntryByAliases(aliases)
					-- Authority-invalidated captures may look "fresh" by updatedAt
					-- but must not block background refresh for the full TTL.
					local hasFreshData = cacheEntry
						and cacheEntry.authorityInvalidated ~= true
						and cacheEntry.updatedAt
						and (now - cacheEntry.updatedAt) <= INSPECT_CACHE_TTL_SECONDS

					if not hasFreshData then
						self:_QueueInspectForUnit(unit, info, cacheEntry)
					end
				end
			end
		end
	end)
	if openedPass and type(earlyPrep.EndMembershipPass) == "function" then
		earlyPrep:EndMembershipPass()
	end
	if not ok then
		error(err, 0)
	end
end

function RC:_RunBackgroundInspectPass()
	self:_PrimeBackgroundInspectQueue()
end

function RC:_StartBackgroundInspectMonitor()
	local state = self:_GetInspectState()
	if not state.backgroundInspectEnabled or state.backgroundMonitorStarted or not (C_Timer and C_Timer.After) then
		return
	end

	state.backgroundMonitorStarted = true

	local function BackgroundInspectTick()
		if not self._inspectFrame then
			self:_GetInspectState().backgroundMonitorStarted = false
			return
		end

		if not self:_GetInspectState().backgroundInspectEnabled then
			self:_GetInspectState().backgroundMonitorStarted = false
			return
		end

		-- Keep the bounded monitor alive even when a queue or evaluation pass
		-- raises. Surface the error after the next tick is scheduled.
		local ok, err = pcall(function()
			self:_RunBackgroundInspectPass()
			RC.CallEarlyPrep("OnBackgroundPass")
		end)
		if not self:_GetInspectState().backgroundInspectEnabled then
			self:_GetInspectState().backgroundMonitorStarted = false
			if not ok then
				error(err, 0)
			end
			return
		end
		C_Timer.After(BACKGROUND_INSPECT_POLL_SECONDS, BackgroundInspectTick)
		if not ok then
			error(err, 0)
		end
	end

	C_Timer.After(BACKGROUND_INSPECT_POLL_SECONDS, BackgroundInspectTick)
end

function RC:_PauseInspectForCombat()
	local state = self:_GetInspectState()
	if state.inspectPausedForCombat then
		return
	end

	state.inspectPausedForCombat = true
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if state.adhocRun and CheckRun then
		CheckRun.SetPause(state.adhocRun, "combat", true)
		state.adhocRun.status = "paused"
	end

	if state.active then
		local active = state.active
		if CheckRun then
			CheckRun.RetireActive(state, "combat")
		else
			state.active = nil
		end

		if active.key and not state.queued[active.key] then
			state.queued[active.key] = true
			local insertAt = state.queueHead
			table.insert(state.queue, insertAt, {
				key = active.key,
				guid = active.guid,
				id = active.id,
				aliases = active.aliases,
				source = active.source,
			})
		end

		if ClearInspectPlayer then
			pcall(ClearInspectPlayer)
		end
	end

	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
end

function RC:_ResumeInspectAfterCombat()
	local state = self:_GetInspectState()
	if not state.inspectPausedForCombat then
		return
	end

	state.inspectPausedForCombat = false
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if state.adhocRun and CheckRun then
		CheckRun.SetPause(state.adhocRun, "combat", false)
		if state.adhocRun.status == "paused" and not CheckRun.IsPaused(state.adhocRun) then
			state.adhocRun.status = "running"
			state.adhocRun.lastRunningAt = GetTime and GetTime() or nil
		end
	end
	self:_ProcessInspectQueue()
	self:_RunBackgroundInspectPass()
	RC.CallEarlyPrep("OnBackgroundPass")
	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
end

function RC:EnsureInspectSupport()
	if self._inspectFrame then
		return
	end

	local frame = CreateFrame("Frame")
	self._inspectFrame = frame
	frame:RegisterEvent("ADDON_LOADED")
	frame:RegisterEvent("INSPECT_READY")
	frame:RegisterEvent("GROUP_ROSTER_UPDATE")
	frame:RegisterEvent("PLAYER_ENTERING_WORLD")
	frame:RegisterEvent("PLAYER_REGEN_DISABLED")
	frame:RegisterEvent("PLAYER_REGEN_ENABLED")
	frame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
	frame:RegisterEvent("UNIT_INVENTORY_CHANGED")
	frame:RegisterEvent("TOOLTIP_DATA_UPDATE")
	frame:SetScript("OnEvent", function(_, event, arg1)
		if event == "ADDON_LOADED" then
			if arg1 == "Blizzard_InspectUI" then
				self:_HookInspectUI()
			end
		elseif event == "INSPECT_READY" then
			self:_HandleInspectReady(arg1)
		elseif event == "PLAYER_REGEN_DISABLED" then
			self:_PauseInspectForCombat()
		elseif event == "PLAYER_REGEN_ENABLED" then
			self:_ResumeInspectAfterCombat()
		elseif event == "PLAYER_EQUIPMENT_CHANGED" then
			if SF.Debug then
				SF.Debug:Verbose("RAID_CHECK", "PLAYER_EQUIPMENT_CHANGED fired for slot %s; invalidating player inventory state and notifying troubleshooting listeners", tostring(arg1))
			end
			-- Local equipment slot changes are authoritative gear-change signals.
			self:_InvalidateInspectUnit("player", { clearLastGood = true })
		elseif event == "UNIT_INVENTORY_CHANGED" then
			-- Remote units: inventory changes are the available gear-change signal.
			-- Self: bag-only noise shares this event; keep lastGood until
			-- PLAYER_EQUIPMENT_CHANGED proves an equipped-slot change.
			self:_InvalidateInspectUnit(arg1)
		elseif event == "TOOLTIP_DATA_UPDATE" then
			self:_ScheduleTooltipDataRefresh()
		elseif event == "PLAYER_ENTERING_WORLD" then
			local state = self:_GetInspectState()
			-- Preserve cached inspect snapshots across zoning so the Equipment
			-- page can still show the last known remote gear until a fresh
			-- inspect becomes possible again. Leave state.cache intact, but
			-- clear queue-related state before resuming normal inspect flow.
			state.queue = {}
			state.queueHead = 1
			state.queued = {}
			state.active = nil
			self:_InvalidateLocalTroubleshootingSnapshot()
			self:_MarkTroubleshootingDirty()
			if ClearInspectPlayer then
				pcall(ClearInspectPlayer)
			end
			self:_NotifyTroubleshootingListeners()
			-- Close raid-only Early Preparation before priming background scans so
			-- a post-load party does not inherit a pre-zone Early Preparation queue.
			RC.CallEarlyPrep("Notify", "world")
			self:_RunBackgroundInspectPass()
		elseif event == "GROUP_ROSTER_UPDATE" then
			self:_ReconcileFrozenTargets()
			self:_MarkTroubleshootingDirty()
			self:_NotifyTroubleshootingListeners()
			-- Close or reopen the raid-only Early Preparation window before any
			-- retained queue work or background pass can inspect a party member.
			RC.CallEarlyPrep("Notify", "roster")
			self:_ProcessInspectQueue()
			self:_RunBackgroundInspectPass()
		end
	end)

	if IsInspectPausedForCombat() then
		self:_GetInspectState().inspectPausedForCombat = true
	end
	self:_HookInspectUI()
	self:_StartBackgroundInspectMonitor()
end

function RC:_HookInspectUI()
	if not self._inspectUnitHookInstalled and hooksecurefunc and type(InspectUnit) == "function" then
		self._inspectUnitHookInstalled = true
		hooksecurefunc("InspectUnit", function()
			if RC and RC._PauseInspectForManualInspect then
				RC:_PauseInspectForManualInspect("InspectUnit")
			end
		end)
	end

	if InspectFrame and InspectFrame.HookScript and not InspectFrame.__sfRaidCheckHooked then
		InspectFrame.__sfRaidCheckHooked = true

		InspectFrame:HookScript("OnShow", function()
			if RC and RC._PauseInspectForManualInspect then
				RC:_PauseInspectForManualInspect("InspectFrame shown")
			end
		end)

		InspectFrame:HookScript("OnHide", function()
			if RC and RC._OnInspectFrameHidden then
				RC:_OnInspectFrameHidden()
			end
		end)
	end
end

function RC:_ReconcileFrozenTargets()
	local state = self:_GetInspectState()
	local run = state.adhocRun
	if not run or type(run.targetIds) ~= "table" then
		return
	end

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	for _, memberId in ipairs(run.targetIds) do
		local player = run.players and run.players[memberId]
		if player then
			local unit = FindUnitByGuidOrId(player.guid, memberId)
			if unit then
				player.unitHint = unit
				player.leftGroup = false
				local guid = GetAccessibleUnitGUID(unit)
				if guid then
					player.guid = guid
				end
				-- Keep currentlyInspectable live so OOR unvisited targets do not
				-- stall InitialAcquisitionIncomplete / starve pending retries.
				local canInspectNow = CanInspectUnitNow(unit) and true or false
				if CheckRun and CheckRun.UpdateReachability then
					CheckRun.UpdateReachability(player, canInspectNow)
				else
					player.currentlyInspectable = canInspectNow
				end
			else
				player.leftGroup = true
				player.currentlyInspectable = false
			end
		end
	end
end

function RC:_HandleInspectTimeout(key, requestedAt)
	local state = self:_GetInspectState()
	local active = state.active
	if not active or active.key ~= key or active.requestedAt ~= requestedAt then
		return
	end

	local now = GetTime and GetTime() or 0
	local entry = self:_GetInspectCacheEntryByAliases(active.aliases) or {}
	local failCount = (entry.failCount or 0) + 1

	entry.status = "timeout"
	entry.failCount = failCount
	entry.lastAttemptAt = requestedAt
	-- Use a short capped linear backoff so repeated failures do not hammer
	-- NotifyInspect, while still recovering quickly once the player becomes
	-- inspectable again. The delay scales from INSPECT_RETRY_BASE_SECONDS up
	-- to INSPECT_RETRY_MAX_SECONDS.
	entry.nextRetryAt = now + CalculateInspectRetryDelay(failCount)
	self:_StoreInspectCacheEntry(entry, active.aliases)

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if CheckRun then
		CheckRun.RetireActive(state, "timeout")
	else
		state.active = nil
	end
	if state.adhocRun and CheckRun then
		local player = active.id and state.adhocRun.players and state.adhocRun.players[active.id]
		if player then
			player.lastIncompleteReason = "timeout"
			CheckRun.MarkAttempt(player, "timeout", true)
			if SF.Debug and SF.Debug.Verbose then
				SF.Debug:Verbose(
					"RAID_CHECK",
					"Inspect attempt timeout for %s (generation=%s)",
					tostring(active.id),
					tostring(active.generation)
				)
			end
		end
	end
	if ClearInspectPlayer then
		pcall(ClearInspectPlayer)
	end

	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
	-- Delay the next NotifyInspect so a late INSPECT_READY can still bind to this
	-- generation. Starting a successor immediately would make that event unsafe.
	if C_Timer and C_Timer.After then
		C_Timer.After(0.25, function()
			if self and self._ProcessInspectQueue then
				self:_ProcessInspectQueue()
			end
		end)
	else
		self:_ProcessInspectQueue()
	end
end

local function SlotSocketsFromCaptured(slotData)
	local sockets = {}
	local link = slotData and slotData.link
	if type(link) ~= "string" or link == "" then
		return sockets, true
	end

	local socketCount = CountItemSockets(link)
	local emptyFromTooltip, socketsFromTooltip, tooltipReady = CountEmptySocketsFromTooltip(link)
	if socketsFromTooltip and socketsFromTooltip > socketCount then
		socketCount = socketsFromTooltip
	end
	if socketCount <= 0 then
		return sockets, tooltipReady
	end

	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	for i = 1, socketCount do
		local _, _, gemID = GetSocketedGemIdentity(link, i)
		local filled = IsGemPresentInSocket(link, i)
		if not filled and emptyFromTooltip and emptyFromTooltip > 0 then
			-- tooltip empty count is aggregate; treat missing gem ID as empty when present checks fail
			filled = false
		end
		local uniqueness = nil
		if filled and gemID and Policy and Policy.LookupUniqueness then
			uniqueness = Policy.LookupUniqueness(gemID)
			if uniqueness == nil then
				uniqueness = false
			end
		end
		sockets[#sockets + 1] = {
			filled = filled and true or false,
			empty = not filled,
			gemId = gemID,
			uniqueness = uniqueness,
		}
	end
	return sockets, tooltipReady
end

local function BuildPolicyObservation(captured)
	local slotsByInventory = {}
	if type(captured) ~= "table" or type(captured.slotsByInventory) ~= "table" then
		return { slotsByInventory = slotsByInventory }
	end

	for inventorySlot, slotData in pairs(captured.slotsByInventory) do
		local link = slotData and slotData.link or nil
		local hasItem = slotData and (slotData.hasItem or SlotHasAnyItemData(slotData))
		local pending = IsSlotItemDataPending(captured.slotsByInventory, inventorySlot)
			or IsSlotLinkPotentiallyIncomplete(captured.slotsByInventory, inventorySlot)
		local mapped = {
			empty = not hasItem and not pending,
			itemId = slotData and slotData.itemId or nil,
			link = link,
			texture = slotData and slotData.texture or nil,
			equipLoc = nil,
			itemClass = nil,
			itemSubClass = nil,
			linkComplete = not pending,
		}
		if hasItem and (not link or link == "") then
			mapped.empty = false
			mapped.linkComplete = false
		end
		if type(link) == "string" and link ~= "" then
			local equipLoc, itemClass, itemSubClass = GetItemIdentity(link)
			mapped.equipLoc = equipLoc
			mapped.itemClass = itemClass
			mapped.itemSubClass = itemSubClass
			local enchantId = tonumber(ParseEnchantIdFromLink(link))
			mapped.enchantId = enchantId
			mapped.hasEnchant = HasEnchant(link)
			local tooltipReady
			mapped.sockets, tooltipReady = SlotSocketsFromCaptured(slotData)
			mapped.tooltipPending = not tooltipReady or nil
		elseif mapped.empty then
			mapped.sockets = {}
			mapped.hasEnchant = false
			mapped.enchantId = 0
		end
		slotsByInventory[inventorySlot] = mapped
	end

	return {
		slotsByInventory = slotsByInventory,
		overallEquippedItemLevel = captured.overallEquippedItemLevel,
	}
end

-- Whether the client already holds an item's data, so answers derived from it
-- will not change later. Clients without the query are treated as resolved.
local function IsItemDataResolved(itemId)
	if not (C_Item and C_Item.IsItemDataCachedByID) then
		return true
	end
	itemId = tonumber(itemId)
	if not itemId then
		return false
	end
	local ok, cached = pcall(C_Item.IsItemDataCachedByID, itemId)
	return ok and cached == true
end

local function IsObservationResolved(observation)
	for _, slot in pairs(observation.slotsByInventory) do
		if not slot.empty then
			if slot.linkComplete ~= true or not slot.equipLoc or slot.tooltipPending then
				return false
			end
			local itemId = slot.itemId or string.match(slot.link or "", "item:(%d+)")
			if not IsItemDataResolved(itemId) then
				return false
			end
			for _, gem in ipairs(slot.sockets or {}) do
				if gem.filled and not (gem.gemId and IsItemDataResolved(gem.gemId)) then
					return false
				end
			end
		end
	end
	return true
end

-- Policy observation for the roster glance, reused while the holder keeps the
-- same captured slot table. Scanning sockets reads item tooltips, so rebuilding
-- it per row on every roster refresh is costly. An observation that depends on
-- item data still loading is never stored. _ClearPreparedSlotCaches drops it.
local function ReadinessObservation(holder)
	local source = holder.slotsByInventory
	local cached = holder.readinessObservation
	if not cached or cached.source ~= source then
		local built = BuildPolicyObservation(holder)
		cached = { source = source, slotsByInventory = built.slotsByInventory }
		holder.readinessObservation = IsObservationResolved(built) and cached or nil
	end
	-- Item level is read live: it can change without a new slot table. The
	-- verdict is computed by the caller against the current settings.
	return {
		slotsByInventory = cached.slotsByInventory,
		overallEquippedItemLevel = holder.overallEquippedItemLevel,
	}
end

local function PreparationFromCaptured(captured, cfg)
	if type(captured) ~= "table" or type(captured.slotsByInventory) ~= "table" then
		return nil, "incomplete"
	end
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not Policy or type(Policy.EvaluateObservation) ~= "function" then
		return nil, "policy"
	end
	local result = Policy.EvaluateObservation(BuildPolicyObservation(captured), cfg)
	-- Early Preparation may warn on a confirmed miss before the observation is
	-- fully evaluated. Raid Check acquisition still requires complete=true.
	if type(result) ~= "table" then
		return nil, "incomplete"
	end
	if result.complete ~= true and result.knownUnprepared ~= true then
		return nil, "incomplete"
	end
	return result, "fresh"
end

-- Build a Policy observation from only independently observed, fully resolved
-- slots. Omits copied troubleshooting fills, pending links, and inspect stubs.
-- overallEquippedItemLevel must be a fresh read for this capture (or nil); never
-- pass a KeepKnownOverallItemLevel carry-forward alone.
local function BuildReliablePolicyObservationFromCaptured(captured, freshItemLevel)
	local slotsByInventory = {}
	if type(captured) ~= "table" or type(captured.slotsByInventory) ~= "table" then
		return {
			slotsByInventory = slotsByInventory,
			overallEquippedItemLevel = CanonicalOverallItemLevel(freshItemLevel),
		}
	end
	for inventorySlot, slotData in pairs(captured.slotsByInventory) do
		if type(inventorySlot) == "number" and type(slotData) == "table" and slotData.copiedEvidence ~= true then
			local hasItem = SlotHasAnyItemData(slotData) or slotData.texture or false
			if hasItem
				and type(slotData.link) == "string"
				and slotData.link ~= ""
				and not IsSlotItemDataPending(captured.slotsByInventory, inventorySlot)
				and not IsSlotLinkPotentiallyIncomplete(captured.slotsByInventory, inventorySlot)
			then
				slotsByInventory[inventorySlot] = slotData
			end
		end
	end
	return BuildPolicyObservation({
		slotsByInventory = slotsByInventory,
		overallEquippedItemLevel = CanonicalOverallItemLevel(freshItemLevel),
	})
end

local function SlotHadRequiredEnchantMiss(slot, def, Policy)
	if type(slot) ~= "table" or type(def) ~= "table" or type(Policy) ~= "table" then
		return false
	end
	local needsEnchant = def.enchantRequired == true
	if def.enchantRequired == "weapon" then
		local equipLoc = slot.equipLoc
		local required = Policy.RequiresOffHandEnchant and Policy.RequiresOffHandEnchant(equipLoc)
		if required == nil then
			return false
		end
		needsEnchant = required
	end
	if not needsEnchant then
		return false
	end
	if slot.hasEnchant == true or (tonumber(slot.enchantId) or 0) > 0 then
		return false
	end
	-- Unresolved enchant state is not a recorded miss.
	if slot.hasEnchant == nil and slot.enchantId == nil then
		return false
	end
	return true
end

local function SlotHadRequiredGemMiss(slot)
	if type(slot) ~= "table" or type(slot.sockets) ~= "table" or #slot.sockets == 0 then
		return false
	end
	local sawEmpty = false
	for i = 1, #slot.sockets do
		local gem = slot.sockets[i]
		if type(gem) ~= "table" or gem.filled == nil then
			return false
		end
		if gem.filled ~= true then
			sawEmpty = true
		end
	end
	return sawEmpty
end

local function SlotHasConfirmedEnchant(slot)
	return type(slot) == "table"
		and (slot.hasEnchant == true or (tonumber(slot.enchantId) or 0) > 0)
end

local function SlotHasConfirmedGemsFilled(slot)
	if type(slot) ~= "table" or type(slot.sockets) ~= "table" or #slot.sockets == 0 then
		return false
	end
	for i = 1, #slot.sockets do
		local gem = slot.sockets[i]
		if type(gem) ~= "table" or gem.filled ~= true then
			return false
		end
	end
	return true
end

-- Compare two independently built reliable Policy observations (grace vs ready).
-- Detects same-ID required enchant/gem contradictions and fresh item levels on
-- opposite sides of the active minimum. Unresolved/stub evidence never counts.
local function ReliableGraceReadyPolicyEvidenceConflicts(graceObs, readyObs, policyConfig)
	if type(graceObs) ~= "table" or type(readyObs) ~= "table" then
		return false
	end
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not Policy then
		return false
	end

	if Policy.ItemLevelRequirementActive and Policy.ItemLevelRequirementActive(policyConfig) then
		local minimum = Policy.NormalizeMinimumItemLevel(policyConfig.minimumItemLevel)
		local graceLevel = CanonicalOverallItemLevel(graceObs.overallEquippedItemLevel)
		local readyLevel = CanonicalOverallItemLevel(readyObs.overallEquippedItemLevel)
		if minimum and graceLevel and readyLevel then
			local graceBelow = graceLevel < minimum
			local readyBelow = readyLevel < minimum
			if graceBelow ~= readyBelow then
				return true
			end
		end
	end

	local graceSlots = graceObs.slotsByInventory
	local readySlots = readyObs.slotsByInventory
	if type(graceSlots) ~= "table" or type(readySlots) ~= "table" then
		return false
	end

	for _, def in ipairs(Policy.TRACKED_SLOTS or {}) do
		local inventorySlot = def.inventorySlot
		local graceSlot = graceSlots[inventorySlot]
		local readySlot = readySlots[inventorySlot]
		if type(graceSlot) == "table" and type(readySlot) == "table" then
			local gracePresence = Policy.DescribeSlotPresence and select(1, Policy.DescribeSlotPresence(graceSlot))
			local readyPresence = Policy.DescribeSlotPresence and select(1, Policy.DescribeSlotPresence(readySlot))
			if gracePresence == "equipped" and readyPresence == "equipped" then
				local graceId = tonumber(graceSlot.itemId)
				local readyId = tonumber(readySlot.itemId)
				if graceId and readyId and graceId == readyId then
					local graceHasEnchant = SlotHasConfirmedEnchant(graceSlot)
					local graceMissEnchant = SlotHadRequiredEnchantMiss(graceSlot, def, Policy)
					local readyHasEnchant = SlotHasConfirmedEnchant(readySlot)
					local readyMissEnchant = SlotHadRequiredEnchantMiss(readySlot, def, Policy)
					if (graceHasEnchant and readyMissEnchant) or (graceMissEnchant and readyHasEnchant) then
						return true
					end

					local graceGemsFilled = SlotHasConfirmedGemsFilled(graceSlot)
					local graceGemMiss = SlotHadRequiredGemMiss(graceSlot)
					local readyGemsFilled = SlotHasConfirmedGemsFilled(readySlot)
					local readyGemMiss = SlotHadRequiredGemMiss(readySlot)
					if (graceGemsFilled and readyGemMiss) or (graceGemMiss and readyGemsFilled) then
						return true
					end
				end
			end
		end
	end
	return false
end

-- Reliable evidence disproves a previously recorded complete Unprepared failure
-- (enchant/gem restored, or fresh item level restored above minimum). Unresolved
-- slots/stubs and KeepKnown carry-forward alone are never treated as a fix.
local function ReliableEvidenceDisprovesPriorUnprepared(priorGood, reliableObs, freshItemLevel, policyConfig)
	local priorPolicy = priorGood and priorGood.policy
	local priorObs = priorGood and priorGood.observation
	if type(priorPolicy) ~= "table"
		or priorPolicy.complete ~= true
		or priorPolicy.prepared ~= false
		or type(priorObs) ~= "table"
		or type(priorObs.slotsByInventory) ~= "table"
		or type(reliableObs) ~= "table"
		or type(reliableObs.slotsByInventory) ~= "table"
	then
		return false
	end
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not Policy then
		return false
	end

	if Policy.ItemLevelRequirementActive and Policy.ItemLevelRequirementActive(policyConfig) then
		local minimum = Policy.NormalizeMinimumItemLevel(policyConfig.minimumItemLevel)
		local priorLevel = CanonicalOverallItemLevel(priorObs.overallEquippedItemLevel)
		local freshLevel = CanonicalOverallItemLevel(freshItemLevel)
		if minimum and priorLevel and priorLevel < minimum and freshLevel and freshLevel >= minimum then
			return true
		end
	end

	for _, def in ipairs(Policy.TRACKED_SLOTS or {}) do
		local inventorySlot = def.inventorySlot
		local priorSlot = priorObs.slotsByInventory[inventorySlot]
		local nextSlot = reliableObs.slotsByInventory[inventorySlot]
		if type(priorSlot) == "table" and type(nextSlot) == "table" then
			local priorPresence = Policy.DescribeSlotPresence and select(1, Policy.DescribeSlotPresence(priorSlot))
			local nextPresence = Policy.DescribeSlotPresence and select(1, Policy.DescribeSlotPresence(nextSlot))
			if priorPresence == "equipped" and nextPresence == "equipped" then
				if SlotHadRequiredEnchantMiss(priorSlot, def, Policy) and SlotHasConfirmedEnchant(nextSlot) then
					return true
				end
				if SlotHadRequiredGemMiss(priorSlot) and SlotHasConfirmedGemsFilled(nextSlot) then
					return true
				end
			end
		end
	end
	return false
end

-- True when reliable current evidence contradicts a prior complete observation:
-- either a new knownUnprepared failure against Prepared, or a confirmed fix of a
-- previously recorded Unprepared requirement. Does not invent complete Prepared
-- from a partial capture; only retires contradicted fallback authority.
function RC:_ReliableEvidenceContradictsPriorObservation(priorGood, captured, freshItemLevel, policyConfig)
	if type(priorGood) ~= "table"
		or priorGood.complete ~= true
		or type(priorGood.policy) ~= "table"
		or priorGood.policy.complete ~= true
	then
		return false
	end
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not Policy or type(Policy.EvaluateObservation) ~= "function" then
		return false
	end
	local reliableObs = BuildReliablePolicyObservationFromCaptured(captured, freshItemLevel)
	if priorGood.policy.prepared == true then
		local reliableResult = Policy.EvaluateObservation(reliableObs, policyConfig)
		return type(reliableResult) == "table" and reliableResult.knownUnprepared == true
	end
	if priorGood.policy.prepared == false then
		return ReliableEvidenceDisprovesPriorUnprepared(
			priorGood,
			reliableObs,
			freshItemLevel,
			policyConfig
		)
	end
	return false
end

-- Compatibility alias used by older call sites / tests.
function RC:_ReliablePreparedEvidenceContradicted(priorGood, captured, freshItemLevel, policyConfig)
	return self:_ReliableEvidenceContradictsPriorObservation(
		priorGood,
		captured,
		freshItemLevel,
		policyConfig
	)
end

local PREPARATION_STAMP_SLOT_LIMIT = 32

local function PreparationConfigStamp(cfg)
	if type(cfg) ~= "table" then
		return "-"
	end
	local slotParts = {}
	if type(cfg.slots) == "table" then
		local keys = {}
		local count = 0
		for key in pairs(cfg.slots) do
			count = count + 1
			if count > PREPARATION_STAMP_SLOT_LIMIT then
				break
			end
			keys[count] = tostring(key)
		end
		table.sort(keys)
		for i = 1, #keys do
			local key = keys[i]
			slotParts[i] = key .. (cfg.slots[key] and "1" or "0")
		end
	end
	return table.concat({
		cfg.checkGemsInSockets ~= false and "1" or "0",
		cfg.requireMetaGem and "1" or "0",
		cfg.requireMinimumItemLevel and "1" or "0",
		tostring(tonumber(cfg.minimumItemLevel) or 0),
		table.concat(slotParts, ","),
	}, "|")
end

local function IsSelfMemberId(memberId)
	local selfId = SF.GetPlayerFullIdentifier and SF:GetPlayerFullIdentifier() or nil
	if selfId == memberId then
		return true
	end
	if selfId and SF.NameUtil and SF.NameUtil.SamePlayer then
		return SF.NameUtil.SamePlayer(selfId, memberId) and true or false
	end
	return false
end

-- Cheap identity of the observation GetAuthoritativePreparation would read.
-- It does not build a policy result or read item tooltips. Callers use it to
-- skip that work when an unchanged observation already produced no warning.
function RC:GetPreparationObservationStamp(memberId, cfg)
	if type(memberId) ~= "string" or memberId == "" then
		return nil
	end
	local configStamp = PreparationConfigStamp(cfg)
	if IsSelfMemberId(memberId) then
		-- Local equipment generation changes when PLAYER_EQUIPMENT_CHANGED (or
		-- another path) invalidates the local snapshot, so a memoized prepared
		-- self result cannot skip recapture after a real gear change.
		return table.concat({
			"self",
			tostring(self:GetLocalEquipmentGeneration()),
			tostring(self:GetItemDataGeneration()),
			configStamp,
		}, "|")
	end

	local state = self:_GetInspectState()
	local entry = state.cache and state.cache[memberId] or nil
	if not entry then
		entry = self:_GetInspectCacheEntryByAliases({ memberId })
	end
	local now = GetTime and GetTime() or 0
	local updatedAt = type(entry) == "table" and tonumber(entry.updatedAt) or nil
	local fresh = updatedAt and (now - updatedAt) <= INSPECT_CACHE_TTL_SECONDS
	local status = type(entry) == "table" and entry.status or ""
	local blended = type(entry) == "table" and entry.blended == true
	local authorityInvalidated = type(entry) == "table" and entry.authorityInvalidated == true
	-- Item-data generation invalidates memoization when tooltip/item identity
	-- resolves without a new inspect. Do not use the global UI snapshot version;
	-- that bumps on every INSPECT_READY and would reevaluate the whole roster.
	return table.concat({
		"remote",
		tostring(updatedAt or ""),
		tostring(status),
		fresh and "1" or "0",
		blended and "1" or "0",
		authorityInvalidated and "1" or "0",
		tostring(self:GetItemDataGeneration()),
		configStamp,
	}, "|")
end

-- Newest cache entry only. An older complete last-good result is not a whisper
-- source when the latest observation is incomplete, failed, or outside the
-- shared inspect freshness window.
function RC:GetAuthoritativePreparation(memberId, cfg)
	if type(memberId) ~= "string" or memberId == "" then
		return nil, "missing"
	end

	if IsSelfMemberId(memberId) then
		local captured = self:_GetLocalTroubleshootingSnapshot()
		if type(captured) ~= "table" or not captured.sawAnyData then
			return nil, "incomplete"
		end
		return PreparationFromCaptured(captured, cfg)
	end

	local state = self:_GetInspectState()
	local entry = state.cache and state.cache[memberId] or nil
	if not entry then
		entry = self:_GetInspectCacheEntryByAliases({ memberId })
	end
	local now = GetTime and GetTime() or 0
	if type(entry) ~= "table" or not entry.updatedAt or (now - entry.updatedAt) > INSPECT_CACHE_TTL_SECONDS then
		return nil, "stale"
	end
	if entry.status ~= "ready" then
		return nil, "incomplete"
	end
	if entry.authorityInvalidated == true then
		return nil, "authority_invalidated"
	end
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	if earlyPrep and earlyPrep.ObservationAuthoritative and not earlyPrep.ObservationAuthoritative(entry) then
		return nil, "incomplete"
	end
	if entry.blended == true then
		return nil, "incomplete"
	end
	if not RC.CacheEntryHasEquipmentAuthority(entry) then
		return nil, "incomplete"
	end
	return PreparationFromCaptured(entry, cfg)
end

function RC:_HandleInspectReady(guid)
	local state = self:_GetInspectState()
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CanAccessValue(guid) then
		guid = nil
	end
	if CheckRun and not CheckRun.CanAcceptInspectReady(state, guid) then
		return
	end
	local active = state.active or state.retired
	if not active then
		return
	end
	if not CanAccessValue(active.guid) then
		active.guid = nil
	end
	if guid and active.guid and guid ~= active.guid then
		return
	end

	local unit = FindUnitByGuidOrId(guid or active.guid, active.id)
	if not unit and active.unit and UnitExists and UnitExists(active.unit) then
		unit = active.unit
	end

	local entry = self:_GetInspectCacheEntryByAliases(active.aliases) or {}
	local now = GetTime and GetTime() or 0
	local captured = unit and CaptureTroubleshootingInventory(unit) or nil
	-- Fresh Blizzard overall item level for this capture only. KeepKnown may
	-- later fill captured.overallEquippedItemLevel from prior cache; contradiction
	-- checks must use this fresh value, not the carry-forward.
	local freshItemLevel = nil

	if captured and type(captured.slotsByInventory) == "table" then
		-- Occasionally, inspect responses return partial inventory data (certain
		-- slots missing link/texture temporarily). Prefer the new snapshot where
		-- it has real data, but do not overwrite a previously-known slot with a
		-- completely blank result.
		--
		-- Empty-slot authority:
		-- 1) First blank for a tracked slot stays non-authoritative (blended):
		--    inspect data may still be arriving.
		-- 2) Copying previously equipped evidence into a blank slot keeps the
		--    capture blended and marks copiedEvidence. Independent blank
		--    observations across separate inspect generations may later retire
		--    that copy so a real empty slot can become authoritative.
		-- 3) Two consecutive independent blanks for the same slot (prior blank +
		--    current blank, with no remaining copied equipped evidence) confirm
		--    the slot is empty. That confirmation alone does not force
		--    blended=true, so a legitimate empty off-hand with a two-handed
		--    main-hand can become authoritative. Policy then decides Prepared
		--    vs Unprepared.
		local blended = false
		local fallbackEntry = RC.InspectFallbackEntry(entry)
		local unresolvedEntry = RC.InspectUnresolvedEntry(entry)
		local sourceEntry = fallbackEntry or unresolvedEntry
		local fallbackSlots = sourceEntry and sourceEntry.slotsByInventory or nil
		local inspectGeneration = active.generation
		entry.confirmedEmptySlots = entry.confirmedEmptySlots or {}
		if type(fallbackSlots) == "table" then
			for inventorySlot, fallbackSlot in pairs(fallbackSlots) do
				if type(inventorySlot) == "number" and type(fallbackSlot) == "table" then
					local nextSlot = captured.slotsByInventory[inventorySlot]
					local hasNext = SlotHasAnyItemData(nextSlot) or (type(nextSlot) == "table" and nextSlot.texture) or false
					local hasFallback = SlotHasAnyItemData(fallbackSlot) or fallbackSlot.texture or false
					if hasNext then
						ClearIndependentBlankObservation(entry, inventorySlot)
						entry.confirmedEmptySlots[inventorySlot] = nil
						NormalizeSlotData(nextSlot)
					elseif hasFallback then
						local blankCount = NoteIndependentBlankObservation(entry, inventorySlot, inspectGeneration)
						if blankCount >= INDEPENDENT_BLANK_CONFIRMATIONS then
							-- Independently confirmed emptiness retires obsolete
							-- copied equipment for this slot. Leave the fresh blank
							-- in place and re-evaluate the resulting gear under Policy.
							entry.confirmedEmptySlots[inventorySlot] = true
							NormalizeSlotData(nextSlot)
						else
							-- Keep troubleshooting evidence, but never treat a single
							-- temporary blank over old gear as authoritative emptiness.
							blended = true
							local copy = {}
							for key, value in pairs(fallbackSlot) do
								copy[key] = value
							end
							copy.copiedEvidence = true
							NormalizeSlotData(copy)
							captured.slotsByInventory[inventorySlot] = copy
						end
					elseif unresolvedEntry then
						-- hasFallback is false here. Prior blank + current blank:
						-- consecutive independent empty observations for this slot.
						local blankCount = NoteIndependentBlankObservation(entry, inventorySlot, inspectGeneration)
						NormalizeSlotData(nextSlot)
						if blankCount >= INDEPENDENT_BLANK_CONFIRMATIONS then
							entry.confirmedEmptySlots[inventorySlot] = true
						else
							blended = true
						end
					else
						NormalizeSlotData(nextSlot)
					end
				end
			end
		else
			for _, slotData in pairs(captured.slotsByInventory) do
				NormalizeSlotData(slotData)
			end
		end

		-- Every tracked blank must be noted and remain non-authoritative until
		-- that slot reaches INDEPENDENT_BLANK_CONFIRMATIONS distinct inspect
		-- generations. Do not stop after the first blank. Copied fallback
		-- evidence is still an unresolved blank for confirmation purposes.
		for _, column in ipairs(TROUBLESHOOTING_COLUMNS) do
			local inventorySlot = column.inventorySlot
			local slotData = captured.slotsByInventory[inventorySlot]
			local copied = type(slotData) == "table" and slotData.copiedEvidence == true
			local hasSlot = (not copied)
				and (
					SlotHasAnyItemData(slotData)
					or (type(slotData) == "table" and slotData.texture)
					or false
				)
			if hasSlot then
				ClearIndependentBlankObservation(entry, inventorySlot)
				entry.confirmedEmptySlots[inventorySlot] = nil
			elseif entry.confirmedEmptySlots[inventorySlot] then
				-- Already independently confirmed empty; keep authority eligibility
				-- for this slot without reopening the streak.
			else
				local blankCount = NoteIndependentBlankObservation(entry, inventorySlot, inspectGeneration)
				if (not copied) and blankCount >= INDEPENDENT_BLANK_CONFIRMATIONS then
					entry.confirmedEmptySlots[inventorySlot] = true
				else
					blended = true
				end
			end
		end
		freshItemLevel = CanonicalOverallItemLevel(captured.overallEquippedItemLevel)
		captured.overallEquippedItemLevel = KeepKnownOverallItemLevel(
			captured.overallEquippedItemLevel,
			sourceEntry and sourceEntry.overallEquippedItemLevel
		)
		if not freshItemLevel and CanonicalOverallItemLevel(captured.overallEquippedItemLevel) then
			blended = true
		end
		captured.blended = blended
		RecalculateCapturedSummary(captured)
	end

	if captured and captured.sawAnyData then
		entry.guid = guid or active.guid
		entry.id = active.id
		entry.status = "ready"
		entry.failCount = 0
		entry.lastAttemptAt = active.requestedAt
		entry.nextRetryAt = nil
		entry.updatedAt = now
		entry.capturedAt = GetServerTime and GetServerTime() or nil
		entry.overallEquippedItemLevel = captured.overallEquippedItemLevel
		entry.averageItemLevel = captured.overallEquippedItemLevel
		entry.slotsByInventory = captured.slotsByInventory
		entry.blended = captured.blended == true
		entry.authorityInvalidated = nil
		PersistProfileEquipmentSnapshot(active.id, captured)

		local policyObs = BuildPolicyObservation(captured)
		local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
		local policyConfig = (state.adhocRun and state.adhocRun.cfg) or GetLiveItemLevelConfig()
		local policyResult = Policy and policyObs and Policy.EvaluateObservation(policyObs, policyConfig) or nil

		-- Reliable evidence from this capture (exclude copied troubleshooting fills).
		local reliableEquipped = {}
		for inventorySlot, slotData in pairs(captured.slotsByInventory or {}) do
			if type(inventorySlot) == "number"
				and type(slotData) == "table"
				and slotData.copiedEvidence ~= true
			then
				local itemId = SlotItemIdentity(slotData)
				if itemId then
					reliableEquipped[inventorySlot] = itemId
				end
			end
		end
		local reliableConfirmedEmpty = CopyConfirmedEmptySlots(entry.confirmedEmptySlots)

		-- Central fallback rule: retire member-scoped lastGood / attached fresh
		-- snapshots when newer trustworthy evidence contradicts the prior
		-- authoritative observation. Unresolved stubs and copied fills do not
		-- count as contradictions.
		local priorEquipped = active.equipmentBaselineBySlot or {}
		local priorConfirmedEmpty = active.equipmentBaselineConfirmedEmpty or {}
		local priorGood = active.id and state.lastGood and state.lastGood[active.id] or nil
		if priorGood and priorGood.observation and priorGood.observation.slotsByInventory then
			local fromGood = BuildEquipmentSlotIdentityMapFromSlots(priorGood.observation.slotsByInventory)
			if next(fromGood) then
				priorEquipped = fromGood
			end
			for inventorySlot, slotData in pairs(priorGood.observation.slotsByInventory) do
				if type(inventorySlot) == "number" and type(slotData) == "table" and slotData.empty == true then
					priorConfirmedEmpty[inventorySlot] = true
				end
			end
		end

		local contradictedPrior = EquipmentEvidenceConflicts(
			priorEquipped,
			priorConfirmedEmpty,
			reliableEquipped,
			reliableConfirmedEmpty
		)
		if not contradictedPrior then
			-- Same coherent rule as grace-time invalidation: independently
			-- observed, fully resolved policy failures against Prepared, or
			-- confirmed fixes of prior Unprepared requirements, retire
			-- contradicted fallback. Copied fills and KeepKnown item-level
			-- carry-forward alone never count.
			contradictedPrior = self:_ReliableEvidenceContradictsPriorObservation(
				priorGood,
				captured,
				freshItemLevel,
				policyConfig
			)
		end
		if contradictedPrior then
			local aliases = active.aliases
			if active.id then
				aliases = { active.id }
				for _, key in ipairs(active.aliases or {}) do
					aliases[#aliases + 1] = key
				end
			end
			self:_InvalidateLastGoodForAliases(aliases)
		end

		local hasEquipmentAuthority = self:_InspectRequestHasEquipmentAuthority(active)
		local function RejectReadyAuthority()
			self:_BumpEquipmentAuthorityGeneration(active.aliases)
			if active.id then
				self:_InvalidateLastGoodForAliases({ active.id })
			elseif active.aliases then
				self:_InvalidateLastGoodForAliases(active.aliases)
			end
			hasEquipmentAuthority = false
		end
		-- Ready-time reconcile: if currently observable equipped identity already
		-- disagrees with this payload, the response is obsolete relative to live
		-- gear even when the request generation was not bumped earlier.
		if hasEquipmentAuthority and unit then
			local captureIdentity = BuildEquipmentSlotIdentityMapFromSlots(captured.slotsByInventory)
			-- Ignore copied fills when comparing the capture side.
			for inventorySlot, slotData in pairs(captured.slotsByInventory or {}) do
				if type(slotData) == "table" and slotData.copiedEvidence == true then
					captureIdentity[inventorySlot] = nil
				end
			end
			local liveIdentity = self:_SampleLiveEquipmentSlotIdentityMap(unit)
			local captureConfirmedEmpty = CopyConfirmedEmptySlots(entry.confirmedEmptySlots)
			-- Live nil blanks are not confirmed emptiness. Confirmed-empty in the
			-- capture versus a newly live equipped item is a presence conflict.
			if EquipmentEvidenceConflicts(captureIdentity, captureConfirmedEmpty, liveIdentity, {}) then
				RejectReadyAuthority()
			end
		end
		-- First-inspect / no-baseline grace evidence: if a prior UNIT_INVENTORY
		-- event retained a reliably identified kit and/or a valid fresh item
		-- level that conflicts with this ready payload (different item IDs,
		-- same-ID enchant/gem contradictions, or fresh item levels on opposite
		-- sides of the active minimum), reject authority rather than guessing
		-- which snapshot is newer. Incomplete/stub metadata and absent links
		-- are never treated as confirmed missing gear.
		if hasEquipmentAuthority then
			local graceSlots = active.graceReliableEquipmentBySlot
			local hasGraceSlots = type(graceSlots) == "table" and next(graceSlots) ~= nil
			local graceItemLevel = CanonicalOverallItemLevel(active.graceFreshItemLevel)
			if hasGraceSlots or graceItemLevel then
				local rejected = false
				if hasGraceSlots then
					local graceIdentity = BuildEquipmentSlotIdentityMapFromSlots(graceSlots)
					local captureIdentity = BuildEquipmentSlotIdentityMapFromSlots(captured.slotsByInventory)
					for inventorySlot, slotData in pairs(captured.slotsByInventory or {}) do
						if type(slotData) == "table" and slotData.copiedEvidence == true then
							captureIdentity[inventorySlot] = nil
						end
					end
					if EquipmentEvidenceConflicts(graceIdentity, {}, captureIdentity, {}) then
						RejectReadyAuthority()
						rejected = true
					end
				end
				if not rejected then
					local graceObs = BuildReliablePolicyObservationFromCaptured(
						{ slotsByInventory = hasGraceSlots and graceSlots or {} },
						graceItemLevel
					)
					local readyObs = BuildReliablePolicyObservationFromCaptured(captured, freshItemLevel)
					if ReliableGraceReadyPolicyEvidenceConflicts(graceObs, readyObs, policyConfig) then
						RejectReadyAuthority()
					end
				end
			end
		end
		-- Blended captures merge prior partial evidence and must not become
		-- authoritative fresh or same-session last-good observations. In-flight
		-- responses stamped before a later equipment authority invalidation are
		-- also non-authoritative even when the capture looks complete.
		local authoritativeComplete = policyResult
			and policyResult.complete == true
			and captured.blended ~= true
			and hasEquipmentAuthority
		if not hasEquipmentAuthority then
			-- Keep troubleshooting slots, but never expose this capture as
			-- verified equipment to readiness consumers or blank confirmation.
			MarkCacheEntryAuthorityInvalidated(entry, now)
		end
		if authoritativeComplete and active.id then
			state.lastGood = state.lastGood or {}
			state.lastGood[active.id] = {
				capturedAt = now,
				complete = true,
				policy = policyResult,
				observation = policyObs,
				sessionId = GetActiveLootHelperSessionId(),
			}
			entry.authorityInvalidated = nil
		end
		if state.adhocRun and CheckRun and active.id then
			local player = state.adhocRun.players and state.adhocRun.players[active.id]
			if player then
				if authoritativeComplete then
					CheckRun.MarkAttempt(player, "complete", true, now)
					player.lastIncompleteReason = nil
					player.freshObservation = {
						complete = true,
						policy = policyResult,
						observation = policyObs,
						capturedAt = now,
					}
					player.policyResult = policyResult
					player.technicalFailure = false
					player.lastGood = state.lastGood[active.id]
					CheckRun.NoteProgress(state.adhocRun, now)
				else
					local reason = (not hasEquipmentAuthority and "authority_invalidated")
						or (captured.blended == true and "blended")
						or (policyResult and policyResult.incompleteReason)
						or "incomplete"
					player.lastIncompleteReason = reason
					local kind = CheckRun.AttemptKindForIncompleteReason
						and CheckRun.AttemptKindForIncompleteReason(reason)
						or "incomplete"
					-- Evaluate progress before MarkAttempt so first-time pending
					-- still counts as acquisition evidence.
					local countsAsProgress = not CheckRun.AttemptCountsAsProgress
						or CheckRun.AttemptCountsAsProgress(kind, player)
					CheckRun.MarkAttempt(player, kind, true, now)
					-- Repeated pending/link-loading must not refresh no-progress.
					-- Preserve the per-player retry gate across queue rebuilds.
					if countsAsProgress then
						CheckRun.NoteProgress(state.adhocRun, now)
					elseif player.nextPendingRetryAt then
						entry.nextRetryAt = player.nextPendingRetryAt
					end
					-- Authority-invalidated in-flight work should retry soon so a
					-- post-change inspect can converge without waiting a full TTL.
					if not hasEquipmentAuthority then
						MarkCacheEntryAuthorityInvalidated(entry, now)
					end
					if SF.Debug and SF.Debug.Verbose then
						SF.Debug:Verbose(
							"RAID_CHECK",
							"Inspect attempt %s for %s (reason=%s blended=%s authority=%s nextRetry=%s progress=%s)",
							tostring(kind),
							tostring(active.id),
							tostring(reason),
							tostring(entry.blended == true),
							tostring(hasEquipmentAuthority),
							tostring(player.nextPendingRetryAt or entry.nextRetryAt),
							tostring(countsAsProgress)
						)
					end
				end
			end
		end

		-- If any tracked slot has evidence of an item (texture/itemId) but the
		-- link is unavailable, or the link looks like an incomplete stub, the
		-- data is only partially loaded.  Shorten the cache freshness window so
		-- the background poll re-inspects this player sooner rather than waiting
		-- the full TTL.
		if type(captured.slotsByInventory) == "table" then
			for _, column in ipairs(TROUBLESHOOTING_COLUMNS) do
				if IsSlotItemDataPending(captured.slotsByInventory, column.inventorySlot)
					or IsSlotLinkPotentiallyIncomplete(captured.slotsByInventory, column.inventorySlot) then
					entry.updatedAt = now - (INSPECT_CACHE_TTL_SECONDS - INSPECT_RETRY_BASE_SECONDS)
					break
				end
			end
		end
	else
		entry.status = "timeout"
		entry.failCount = (entry.failCount or 0) + 1
		entry.lastAttemptAt = active.requestedAt
		-- Use a short capped linear backoff so repeated failures do not hammer
		-- NotifyInspect, while still recovering quickly once the player becomes
		-- inspectable again. The delay scales from INSPECT_RETRY_BASE_SECONDS up
		-- to INSPECT_RETRY_MAX_SECONDS.
		entry.nextRetryAt = now + CalculateInspectRetryDelay(entry.failCount)
		if state.adhocRun and CheckRun and active.id then
			local player = state.adhocRun.players and state.adhocRun.players[active.id]
			if player then
				CheckRun.NoteProgress(state.adhocRun, now)
				player.lastIncompleteReason = "no_capture_data"
				CheckRun.MarkAttempt(player, "incomplete", true)
				if SF.Debug and SF.Debug.Verbose then
					SF.Debug:Verbose(
						"RAID_CHECK",
						"Inspect attempt incomplete for %s (reason=no_capture_data)",
						tostring(active.id)
					)
				end
			end
		end
	end

	self:_StoreInspectCacheEntry(entry, active.aliases)
	state.active = nil
	state.retired = nil
	if ClearInspectPlayer then
		pcall(ClearInspectPlayer)
	end

	local observedId = active.id
	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
	self:_ProcessInspectQueue()
	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	if earlyPrep and earlyPrep.OnMemberObserved and observedId then
		earlyPrep:OnMemberObserved(observedId)
	end
end

function RC:_ProcessInspectQueue()
	local state = self:_GetInspectState()
	if state.active or state.inspectPausedForCombat or self:_IsInspectPausedForManual() then
		return
	end

	while state.queueHead <= #state.queue do
		local item = state.queue[state.queueHead]
		-- Keep the numeric keys dense until the queue drains so `#state.queue`
		-- continues to reflect the tail correctly while we advance queueHead.
		state.queue[state.queueHead] = false
		state.queueHead = state.queueHead + 1
		if item and item.key then
			state.queued[item.key] = nil
		end

		local backgroundUnwanted = item and item.source == "background" and not self:_QueuedBackgroundInspectWanted(item)
		if backgroundUnwanted or (state.adhocRun and item and item.source ~= "adhoc") then
			-- Drop background work no remaining consumer wants, and drop
			-- non-adhoc work while an ad-hoc check owns the inspect pipeline.
		else
			local unit = item and FindUnitByGuidOrId(item.guid, item.id) or nil
			if CanInspectUnitNow(unit) then
				local now = GetTime and GetTime() or 0
				local guid = (CanAccessValue(item.guid) and item.guid) or GetAccessibleUnitGUID(unit)
				local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
				if CheckRun then
					local issued = CheckRun.IssueInspect(state, {
						guid = guid,
						key = item.key,
						id = item.id,
						aliases = item.aliases,
						runId = state.adhocRun and state.adhocRun.id or nil,
						requestedAt = now,
					})
					issued.unit = unit
					issued.source = item.source
					self:_StampInspectRequestAuthority(issued, now)
				else
					state.active = {
						key = item.key,
						guid = guid,
						id = item.id,
						aliases = item.aliases,
						unit = unit,
						requestedAt = now,
						source = item.source,
					}
					self:_StampInspectRequestAuthority(state.active, now)
				end

				local entry = self:_GetInspectCacheEntryByAliases(item.aliases) or {}
				entry.lastAttemptAt = now
				self:_StoreInspectCacheEntry(entry, item.aliases)

				local waitSeconds = INSPECT_REQUEST_TIMEOUT_SECONDS
				if CheckRun and CheckRun.PER_INSPECT_ACTIVE_WAIT then
					waitSeconds = CheckRun.PER_INSPECT_ACTIVE_WAIT
				end
				NotifyInspect(unit)
				if C_Timer and C_Timer.After then
					C_Timer.After(waitSeconds, function()
						if self and self._HandleInspectTimeout then
							self:_HandleInspectTimeout(item.key, now)
						end
					end)
				end
				return
			end
		end
	end

	if state.queueHead > #state.queue then
		state.queue = {}
		state.queueHead = 1
	end
end

function RC:_QueueInspectForUnit(unit, info, cacheEntry)
	if not unit or IsSelfUnit(unit) then
		return
	end

	if not CanInspectUnitNow(unit) then
		return
	end

	local state = self:_GetInspectState()
	local aliases, guid, id = self:_GetInspectAliases(unit, info)
	local key = guid or id
	local now = GetTime and GetTime() or 0

	if not key or (cacheEntry and cacheEntry.nextRetryAt and cacheEntry.nextRetryAt > now) then
		return
	end
	if state.active and state.active.key == key then
		return
	end
	if state.queued[key] then
		return
	end

	state.queued[key] = true
	local source = (state.adhocRun and (state.adhocRun.status == "running" or state.adhocRun.status == "paused")) and "adhoc" or "background"
	local entry = {
		key = key,
		guid = guid,
		id = id,
		aliases = aliases,
		source = source,
	}
	if source == "adhoc" then
		table.insert(state.queue, state.queueHead, entry)
	else
		table.insert(state.queue, entry)
	end
	self:_ProcessInspectQueue()
end

function RC:RequestTroubleshootingRefresh()
	self:EnsureInspectSupport()
	self:_InvalidateLocalTroubleshootingSnapshot()

	for _, unit in ipairs(CollectUnits()) do
		local info = BuildUnitInfo(unit)
		if info.id then
			local aliases = self:_GetInspectAliases(unit, info)
			local cacheEntry = self:_GetInspectCacheEntryByAliases(aliases)
			if type(cacheEntry) == "table" then
				cacheEntry.updatedAt = nil
				cacheEntry.nextRetryAt = nil
				self:_StoreInspectCacheEntry(cacheEntry, aliases)
			end
			self:_QueueInspectForUnit(unit, info, cacheEntry)
		end
	end

	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners()
end

local function IsCurrentUserAdmin(profile)
	local Imp = SF.LootHelperImpersonation
	if Imp and Imp.IsEffectiveLocalAdmin then
		return Imp:IsEffectiveLocalAdmin(profile)
	end
	return profile and profile.IsCurrentUserAdmin and profile:IsCurrentUserAdmin()
end

local function AnySlotEnabled(cfg)
	if not cfg or type(cfg.slots) ~= "table" then return false end
	for _, enabled in pairs(cfg.slots) do
		if enabled then return true end
	end
	return false
end

local function BuildMissingForSlot(unit, slotKey, slotDef, idx, mainHandLink, cfg)
	local link = GetInventoryItemLink(unit, slotDef.slots[idx])
	local label = slotDef.label
	if #slotDef.slots > 1 then
		label = string.format("%s %d", label, idx)
	end

	if not link then
		if slotDef == SLOT_DEFS.offHand and mainHandLink and MainHandAllowsEmptyOffHand(mainHandLink) ~= false then
			return {}
		end
		-- Empty slots use their physical slot toggle. For offhand specifically,
		-- that means an empty offhand follows the offHand setting because there is
		-- no equipped item to classify as a weapon or non-weapon.
		if not IsSlotEnabledInConfig(cfg, slotKey, nil) then
			return {}
		end
		return { label .. " Item" }
	end

	local missing = {}

	-- Use the same completeness rules as snapshot/audit: bonus IDs and
	-- itemContext mean the inspect resolved, even when enchant/gem fields
	-- are still zero. Incomplete stubs skip both enchant and gem failures.
	local inventorySlot = slotDef.slots[idx]
	local liveItemId = GetInventoryItemID(unit, inventorySlot) or tonumber(link:match("item:(%d+)"))
	local tempSlots = {
		[inventorySlot] = {
			link = link,
			itemId = liveItemId,
			texture = GetInventoryItemTexture(unit, inventorySlot),
		},
	}
	local linkMayBeIncomplete = IsSlotLinkPotentiallyIncomplete(tempSlots, inventorySlot)

	if not linkMayBeIncomplete and IsSlotEnabledInConfig(cfg, slotKey, link) and ShouldCheckEnchant(slotDef, link) and not HasEnchant(link) then
		table.insert(missing, label .. " Enchant")
	end

	if not linkMayBeIncomplete and cfg and cfg.checkGemsInSockets ~= false and HasMissingGems(link) then
		table.insert(missing, label .. " Gem")
	end

	return missing
end

local function BuildMissingForSlotSnapshot(slotsByInventory, slotKey, slotDef, idx, mainHandLink, cfg)
	local inventorySlot = slotDef.slots[idx]
	local link = GetSnapshotSlotLink(slotsByInventory, inventorySlot)
	local label = slotDef.label
	if #slotDef.slots > 1 then
		label = string.format("%s %d", label, idx)
	end

	if not link then
		if slotDef == SLOT_DEFS.offHand and mainHandLink then
			local allowsEmpty = MainHandAllowsEmptyOffHand(mainHandLink)
			if allowsEmpty == true then
				return {}, false
			end
			if allowsEmpty == nil then
				return {}, true
			end
		end
		if not IsSlotEnabledInConfig(cfg, slotKey, nil) then
			return {}, false
		end
		-- If the slot has evidence of an equipped item (texture/itemId) but the
		-- link has not loaded yet, do not report it as definitively missing.
		-- Signal the caller that this slot is still pending item data.
		if IsSlotItemDataPending(slotsByInventory, inventorySlot) then
			return {}, true
		end
		return { label .. " Item" }, false
	end

	-- Incomplete TWW inspect stubs omit gem IDs and can still show empty
	-- sockets from the base item tooltip/stats. Keep those pending instead
	-- of treating them as definitive gem failures. Resolved items with
	-- bonus IDs or itemContext skip this branch.
	if IsSlotLinkPotentiallyIncomplete(slotsByInventory, inventorySlot) then
		return {}, true
	end

	local missing = {}
	if IsSlotEnabledInConfig(cfg, slotKey, link) and ShouldCheckEnchant(slotDef, link) and not HasEnchant(link) then
		table.insert(missing, label .. " Enchant")
	end

	if cfg and cfg.checkGemsInSockets ~= false and HasMissingGems(link) then
		table.insert(missing, label .. " Gem")
	end

	return missing, false
end

local function HasEquippedMetaGemInSnapshot(slotsByInventory)
	local unresolved = false
	for _, slotDef in pairs(SLOT_DEFS) do
		for idx = 1, #slotDef.slots do
			local link = GetSnapshotSlotLink(slotsByInventory, slotDef.slots[idx])
			if type(link) == "string" then
				for gemIndex = 1, MAX_GEM_SOCKETS_TO_SCAN do
					local gemName, gemLink, gemID = GetSocketedGemIdentity(link, gemIndex)
					local isMeta, qualityPending = IsMetaGemSocketed(gemName, gemLink, gemID)
					if isMeta then
						return true, false
					end
					if qualityPending then
						unresolved = true
					end
				end
			end
		end
	end

	return false, unresolved
end

local function EvaluateSnapshot(slotsByInventory, cfg)
	local mainHandLink = GetSnapshotSlotLink(slotsByInventory, INVSLOT_MAINHAND)
	local missing = {}
	local hasItemDataPending = false

	for slotKey, slotDef in pairs(SLOT_DEFS) do
		for idx = 1, #slotDef.slots do
			local slotMissing, slotPending = BuildMissingForSlotSnapshot(slotsByInventory, slotKey, slotDef, idx, mainHandLink, cfg)
			if slotPending then
				hasItemDataPending = true
			end
			for _, entry in ipairs(slotMissing) do
				table.insert(missing, entry)
			end
		end
	end

	if cfg and cfg.requireMetaGem then
		local hasMetaGem, metaGemPending = HasEquippedMetaGemInSnapshot(slotsByInventory)
		if metaGemPending and not hasMetaGem then
			hasItemDataPending = true
		elseif not hasMetaGem then
			table.insert(missing, "Meta Gem")
		end
	end

	return missing, hasItemDataPending
end

local function EvaluateMetaGemRowState(slotsByInventory, cfg, isKnown)
	if not (isKnown and type(slotsByInventory) == "table") then
		return false, false
	end
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not Policy then
		return false, false
	end
	local observation = BuildPolicyObservation({ slotsByInventory = slotsByInventory })
	local result = Policy.EvaluateObservation(observation)
	if not result.complete then
		return false, true
	end
	for i = 1, #(result.missing or {}) do
		if result.missing[i] == "Limited Gem" then
			return true, false
		end
	end
	return false, false
end

local function BuildTroubleshootingSlotBase(column, mainHandLink, cfg, sourceSlot, isKnown)
	local inventorySlot = column and column.inventorySlot
	local slotKey = column and column.key
	local link = sourceSlot and sourceSlot.link or nil
	local itemId = sourceSlot and sourceSlot.itemId or nil
	local hasItem = sourceSlot and (sourceSlot.hasItem or link or itemId or sourceSlot.texture) and true or false
	local configEnabled = IsSlotEnabledInConfig(cfg, slotKey, link)
	if not configEnabled and slotKey == "offHand" and hasItem and not link and cfg and type(cfg.slots) == "table" then
		-- If we can tell something is equipped in the offhand, but item metadata
		-- isn't available yet, treat the slot as tracked if either the physical
		-- offhand toggle or the logical weapon toggle is enabled.
		configEnabled = (cfg.slots.offHand or cfg.slots.weapon) and true or false
	end
	local allowsEmptyOffHand = nil
	if isKnown and slotKey == "offHand" and not hasItem and mainHandLink then
		allowsEmptyOffHand = MainHandAllowsEmptyOffHand(mainHandLink)
	end
	local twoHandExempt = allowsEmptyOffHand == true
	local offHandIdentityPending = isKnown and slotKey == "offHand" and not hasItem and mainHandLink and allowsEmptyOffHand == nil
	local shouldCheckEnchant = isKnown and link and configEnabled and ShouldCheckTroubleshootingEnchant(slotKey, link) or false
	local hasEnchant = isKnown and link and HasEnchant(link) or false

	-- Detect potentially incomplete links: if the link is a stub with all
	-- modification fields zeroed, suppress false missing-enchant/gem alerts
	-- until the data fully resolves on the next inspect cycle.
	local linkIncomplete = false
	if isKnown and link and sourceSlot then
		local tempSlots = { [inventorySlot] = sourceSlot }
		linkIncomplete = IsSlotLinkPotentiallyIncomplete(tempSlots, inventorySlot)
	end

	local missingEnchant = shouldCheckEnchant and not hasEnchant and not linkIncomplete
	-- Gem checks are independent of enchant-slot toggles, but still wait for
	-- inspect stubs to resolve. Bonus IDs / itemContext mark unenchanted
	-- empty-socket items as complete so they can blink for missing gems.
	local missingGems = isKnown and link and not linkIncomplete and cfg and cfg.checkGemsInSockets ~= false and HasMissingGems(link) or false
	local missingItem = isKnown and (not hasItem) and configEnabled and not twoHandExempt and not offHandIdentityPending
	local skippedEnchant = isKnown and link and configEnabled and not shouldCheckEnchant
	local itemDataPending = ((isKnown and hasItem and not link) or linkIncomplete or offHandIdentityPending) and true or false

	return {
		key = slotKey,
		label = column and column.label or tostring(slotKey or "Slot"),
		shortLabel = column and column.shortLabel or tostring(slotKey or "Slot"),
		inventorySlot = inventorySlot,
		configKey = GetRaidCheckSlotConfigKey(slotKey, link),
		configEnabled = configEnabled and true or false,
		known = isKnown and true or false,
		link = link,
		itemId = itemId,
		hasItem = hasItem,
		texture = sourceSlot and sourceSlot.texture or nil,
		expectedEnchant = shouldCheckEnchant and true or false,
		hasEnchant = hasEnchant and true or false,
		missingEnchant = missingEnchant and true or false,
		missingGems = missingGems and true or false,
		missingItem = missingItem and true or false,
		skippedEnchant = skippedEnchant and true or false,
		itemDataPending = itemDataPending,
	}
end

local function BuildTroubleshootingSlot(column, mainHandLink, cfg, sourceSlot, inspectState)
	local slot = BuildTroubleshootingSlotBase(
		column,
		mainHandLink,
		cfg,
		sourceSlot,
		inspectState and inspectState.isKnown and true or false
	)
	slot.inspectStatus = inspectState and inspectState.status or "ready"
	slot.inspectMessage = inspectState and inspectState.message or nil
	slot.stale = inspectState and inspectState.stale and true or false
	return slot
end

local function BuildTroubleshootingSlots(inspectState, cfg)
	local isKnown = inspectState and inspectState.isKnown and inspectState.slotsByInventory
	local cacheHolder = inspectState and inspectState.cacheHolder or nil
	local configSignature = BuildTroubleshootingConfigSignature(cfg)
	local cachedBaseSlots = nil
	local slots = {}
	local mainHandLink = nil

	if isKnown and inspectState.slotsByInventory[INVSLOT_MAINHAND] then
		mainHandLink = inspectState.slotsByInventory[INVSLOT_MAINHAND].link
	end

	if cacheHolder and isKnown then
		-- Remote inspect snapshots and the cached local-player snapshot can both
		-- reuse slot audit results until their source data or profile settings change.
		cacheHolder.preparedSlotsByConfig = cacheHolder.preparedSlotsByConfig or {}
		cachedBaseSlots = cacheHolder.preparedSlotsByConfig[configSignature]
		if not cachedBaseSlots then
			cachedBaseSlots = {}
			for index, column in ipairs(TROUBLESHOOTING_COLUMNS) do
				local sourceSlot = inspectState.slotsByInventory[column.inventorySlot]
				cachedBaseSlots[index] = BuildTroubleshootingSlotBase(column, mainHandLink, cfg, sourceSlot, true)
			end
			cacheHolder.preparedSlotsByConfig[configSignature] = cachedBaseSlots
		end
	end

	for index, column in ipairs(TROUBLESHOOTING_COLUMNS) do
		if cachedBaseSlots then
			local cached = cachedBaseSlots[index]
			local slot = {}
			if cached then
				for key, value in pairs(cached) do
					slot[key] = value
				end
			end
			slot.inspectStatus = inspectState and inspectState.status or "ready"
			slot.inspectMessage = inspectState and inspectState.message or nil
			slot.stale = inspectState and inspectState.stale and true or false
			slots[index] = slot
		else
			local sourceSlot = inspectState and inspectState.slotsByInventory and inspectState.slotsByInventory[column.inventorySlot] or nil
			slots[index] = BuildTroubleshootingSlot(column, mainHandLink, cfg, sourceSlot, inspectState)
		end
	end

	return slots
end

function RC:_GetTroubleshootingInspectState(unit, info)
	self:EnsureInspectSupport()

	if IsSelfUnit(unit) then
		local captured = self:_GetLocalTroubleshootingSnapshot()
		return {
			status = "ready",
			isKnown = true,
			overallEquippedItemLevel = captured.overallEquippedItemLevel,
			averageItemLevel = captured.overallEquippedItemLevel,
			slotsByInventory = captured.slotsByInventory,
			message = nil,
			label = nil,
			stale = false,
			cacheHolder = captured,
		}
	end

	local aliases = self:_GetInspectAliases(unit, info)
	local cacheEntry = self:_GetInspectCacheEntryByAliases(aliases)
	local now = GetTime and GetTime() or 0
	local hasFreshData = cacheEntry and cacheEntry.updatedAt and (now - cacheEntry.updatedAt) <= INSPECT_CACHE_TTL_SECONDS
	local hasFreshCachedSnapshot = cacheEntry and cacheEntry.slotsByInventory and IsEquipmentSnapshotFresh(cacheEntry)

	if hasFreshData and cacheEntry.slotsByInventory then
		return {
			status = "ready",
			isKnown = true,
			overallEquippedItemLevel = cacheEntry.overallEquippedItemLevel,
			averageItemLevel = cacheEntry.overallEquippedItemLevel,
			slotsByInventory = cacheEntry.slotsByInventory,
			entry = cacheEntry,
			cacheHolder = cacheEntry,
		}
	end

	local pausedForCombat = IsInspectPausedForCombat()
	local pausedForManual = self:_IsInspectPausedForManual()
	local inRange = pausedForCombat and false or IsUnitInInspectRange(unit)
	local canInspectNow = CanInspectUnitNow(unit)
	local state = self:_GetInspectState()
	local activeKey = state.active and state.active.key or nil
	local key = aliases[1] or aliases[2]
	local isInspectActive = activeKey == key
	local isQueued = not not (key and state.queued and state.queued[key])
	local hasInspectActivity = isInspectActive or isQueued or canInspectNow

	if canInspectNow and not pausedForManual then
		self:_QueueInspectForUnit(unit, info, cacheEntry)
	end

	if hasFreshCachedSnapshot then
		local status = "ready"
		local label = nil
		local message = nil

		if pausedForCombat then
			status = "paused"
			label = "Paused"
			message = "Showing cached inspect data until combat ends."
		elseif pausedForManual then
			status = "paused"
			label = "Paused"
			message = "Showing cached inspect data while the Inspect window is open."
		elseif isInspectActive or isQueued then
			status = "refreshing"
			label = "Refreshing"
			message = "Showing cached inspect data while a fresh snapshot loads."
		elseif not inRange then
			message = "Showing cached inspect data. Move closer to refresh this player."
		end

		return {
			status = status,
			label = label,
			message = message,
			isKnown = true,
			overallEquippedItemLevel = cacheEntry.overallEquippedItemLevel,
			averageItemLevel = cacheEntry.overallEquippedItemLevel,
			slotsByInventory = cacheEntry.slotsByInventory,
			entry = cacheEntry,
			stale = false,
			cacheHolder = cacheEntry,
		}
	end

	-- Stale-but-available runtime data: if equipment data exists (even beyond the
	-- freshness window), return it as known so the audit page can display it.
	-- Legacy persisted profile snapshots are not consumed.
	local hasStaleCachedData = cacheEntry and cacheEntry.slotsByInventory and HasEquipmentData(cacheEntry.slotsByInventory)

	if hasStaleCachedData then
		return {
			status = "stale",
			label = nil,
			message = "Showing older cached inspect data. Background refresh will update when possible.",
			isKnown = true,
			overallEquippedItemLevel = cacheEntry.overallEquippedItemLevel,
			averageItemLevel = cacheEntry.overallEquippedItemLevel,
			slotsByInventory = cacheEntry.slotsByInventory,
			entry = cacheEntry,
			stale = true,
			cacheHolder = cacheEntry,
		}
	end

	if cacheEntry and cacheEntry.nextRetryAt and cacheEntry.nextRetryAt > now then
		return {
			status = "retrying",
			label = "Retrying",
			message = "Last inspect attempt timed out. Raid Check will retry shortly.",
			isKnown = false,
			stale = false,
		}
	end

	if pausedForCombat then
		return {
			status = "paused",
			label = "Paused",
			message = "Inspect is paused during combat and will resume afterwards.",
			isKnown = false,
			stale = false,
		}
	end

	if pausedForManual then
		return {
			status = "paused",
			label = "Paused",
			message = "Inspect is paused while the Inspect window is open.",
			isKnown = false,
			stale = false,
		}
	end

	if hasInspectActivity then
		return {
			status = "loading",
			label = "Loading",
			message = "Inspect data is loading for this player.",
			isKnown = false,
			stale = false,
		}
	end

	if not inRange then
		return {
			status = "out_of_range",
			label = "Out of range",
			message = "Move closer to inspect this player.",
			isKnown = false,
			stale = false,
		}
	end

	return {
		status = "unavailable",
		label = "Unavailable",
		message = "This player cannot be inspected right now.",
		isKnown = false,
		stale = false,
	}
end

local function SendWhisper(target, message)
	if not target or target == "" or not message then return false end
	local unit = FindUnitByGuidOrId(nil, target)
	if IsKnownOfflineUnit(unit) then
		return false
	end
	SendChatMessage(message, "WHISPER", nil, target)
	return true
end

local function FindMember(profile, memberId)
	if not profile or not memberId then return nil end

	if type(profile.getMemberByID) == "function" then
		local ok, member = pcall(profile.getMemberByID, profile, memberId)
		if ok then return member end
	end

	if type(profile.GetMemberByID) == "function" then
		local ok, member = pcall(profile.GetMemberByID, profile, memberId)
		if ok then return member end
	end

	return nil
end

local function ValidateCanRun(mode)
	local profile = GetProfile()
	if not profile then
		SF:PrintError("No active loot profile selected. Set an active profile before running a raid check.")
		return nil
	end

	if not IsCurrentUserAdmin(profile) then
		SF:PrintError("Only admins can run raid checks.")
		return nil
	end

	if not profile.GetRaidCheckConfig then
		SF:PrintError("Raid Check settings are unavailable for the active profile.")
		return nil
	end

	local cfg = profile:GetRaidCheckConfig()
	if mode ~= "pre" and mode ~= "raid" then
		SF:PrintError("Invalid Raid Check mode.")
		return nil
	end

	return profile, cfg
end

local function FormatMissingList(missing)
	return table.concat(missing, ", ")
end

local function FormatPointAmount(amount)
	amount = tonumber(amount) or 0
	if amount == math.floor(amount) then
		return tostring(amount)
	end

	local text = string.format("%.2f", amount)
	text = text:gsub("0+$", ""):gsub("%.$", "")
	return text
end

local function RenderWhisperTemplate(template, vars)
	if type(template) ~= "string" or template == "" then
		return nil
	end

	vars = type(vars) == "table" and vars or {}
	return (template:gsub("%{([%w_]+)%}", function(key)
		local value = vars[key]
		if value == nil then
			return "{" .. key .. "}"
		end
		return tostring(value)
	end))
end

local function GetRaidCheckPointAward(cfg)
	if type(cfg) ~= "table" then
		return RAID_CHECK_POINT_AWARD_DEFAULT
	end

	local amount = tonumber(cfg.pointsAwardPerRaidCheck)
	if amount == nil then
		return RAID_CHECK_POINT_AWARD_DEFAULT
	end

	amount = math.max(0, math.min(1, amount))
	amount = math.floor((amount / 0.5) + 0.5) * 0.5
	return amount
end

local function AwardPrepared(profile, member, pointName, pointAward, extra)
	if not member or not member.IncrementPoints then
		return false
	end

	extra = extra or {}
	local ok = member:IncrementPoints({
		amount = pointAward,
		logAuthor = "Raid Check",
		reason = RAID_CHECK_REASON,
		profile = profile,
		skipBroadcast = extra.skipBroadcast and true or false,
	})

	if not ok then
		return false
	end

	if SF.Debug then
		local identifier = (member and member.GetFullIdentifier and member:GetFullIdentifier()) or "?"
		SF.Debug:Info("RAID_CHECK", "Awarded %s raid check points to %s", FormatPointAmount(pointAward), tostring(identifier))
	end

	return true
end

local function WhisperPrepared(target, cfg, playerName, pointName, pointAward)
	local template = type(cfg) == "table" and cfg.whisperTemplateRaidPrepared or nil
	local message = RenderWhisperTemplate(template, {
		player_name = playerName,
		point_name = pointName,
		points_awarded = FormatPointAmount(pointAward),
	})

	if not message then
		message = ("Spectrum Federation: You've been awarded %s %s. Thanks for showing up prepared and on time!"):format(FormatPointAmount(pointAward), pointName)
	end

	return SendWhisper(target, message)
end

local function WhisperMissing(target, cfg, playerName, pointName, list, mode)
	local template
	if mode == "pre" then
		template = type(cfg) == "table" and cfg.whisperTemplatePreRaidMissing or nil
	else
		template = type(cfg) == "table" and cfg.whisperTemplateRaidMissing or nil
	end

	local message = RenderWhisperTemplate(template, {
		player_name = playerName,
		missing = list,
		point_name = pointName,
	})

	if not message then
		if mode == "pre" then
			message = ("Spectrum Federation: You're missing the following requirements: %s."):format(list)
		else
			message = ("Spectrum Federation: You're missing the following requirements: %s. No new %s awarded."):format(list, pointName)
		end
	end

	return SendWhisper(target, message)
end

local function GetPointName(profile)
	if profile and profile.GetPointName then
		return profile:GetPointName()
	end
	return "Points"
end

BuildUnitInfo = function(unit)
	local name, realm = UnitFullName(unit)
	local id = NormalizeNameRealm(name, realm)
	local short = ShortName(id)
	return {
		unit = unit,
		id = id,
		short = short,
		displayName = ColorizeUnitName(unit, short),
	}
end

local function BuildProfileMemberInfo(profile, memberId)
	local short = ShortName(memberId)
	return {
		unit = nil,
		id = memberId,
		short = short,
		displayName = ColorizeProfileMemberName(profile, memberId, short),
	}
end

local function CollectTroubleshootingUnitsAndMembers()
	local items = {}
	local seen = {}

	for _, unit in ipairs(CollectUnits()) do
		local info = BuildUnitInfo(unit)
		if info.id and not seen[info.id] then
			seen[info.id] = true
			items[#items + 1] = info
		end
	end

	return items
end

local function FormatAverageItemLevel(value)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.FormatOverallItemLevel then
		return Policy.FormatOverallItemLevel(value)
	end
	if not value or value <= 0 then
		return nil
	end

	local rounded = math.floor((value * 10) + 0.5) / 10
	if math.abs(rounded - math.floor(rounded + 0.5)) < 0.05 then
		return tostring(math.floor(rounded + 0.5))
	end
	return string.format("%.1f", rounded)
end

local function ShouldWhisper(mode, cfg)
	if mode == "pre" then
		return cfg.enableWhispersPreRaid
	end
	return cfg.enableWhispersRaid
end

local function ShouldWhisperPrepared(cfg)
	if type(cfg) ~= "table" then
		return true
	end
	return cfg.enableWhispersRaidPrepared ~= false
end

local function GetWhisperDayKey(timestamp)
	local value = tonumber(timestamp)
	if not value then
		return nil
	end
	return date("%Y-%m-%d", value)
end

local function GetMostRecentWhisperTimestamp(member, mode)
	if type(member) ~= "table" then
		return nil
	end

	if mode == "pre" then
		if type(member.GetMostRecentPreRaidCheckWhisper) == "function" then
			return tonumber(member:GetMostRecentPreRaidCheckWhisper()) or nil
		end
		return tonumber(member.most_recent_pre_raid_check_whisper) or nil
	end

	if type(member.GetMostRecentRaidCheckWhisper) == "function" then
		return tonumber(member:GetMostRecentRaidCheckWhisper()) or nil
	end
	return tonumber(member.most_recent_raid_check_whisper) or nil
end

local function MarkWhisperSent(member, mode, timestamp)
	if type(member) ~= "table" then
		return
	end

	if mode == "pre" then
		if type(member.MarkPreRaidCheckWhisperSent) == "function" then
			member:MarkPreRaidCheckWhisperSent(timestamp)
		else
			member.most_recent_pre_raid_check_whisper = tonumber(timestamp) or time()
		end
		return
	end

	if type(member.MarkRaidCheckWhisperSent) == "function" then
		member:MarkRaidCheckWhisperSent(timestamp)
	else
		member.most_recent_raid_check_whisper = tonumber(timestamp) or time()
	end
end

local function HasBeenWhisperedToday(member, mode)
	local timestamp = GetMostRecentWhisperTimestamp(member, mode)
	if not timestamp then
		return false
	end

	local whisperDay = GetWhisperDayKey(timestamp)
	if not whisperDay then
		return false
	end


	local currentDay = GetWhisperDayKey(time())
	return whisperDay == currentDay
end

function RC:DeliverMissingRequirementsWhisper(target, cfg, missingList, profile, mode)
	if type(target) ~= "string" or target == "" or type(SendChatMessage) ~= "function" then
		return false
	end
	-- A lockdown send does not arrive. Leave the warning unrecorded so a later pass can retry.
	if C_ChatInfo and type(C_ChatInfo.InChatMessagingLockdown) == "function" and C_ChatInfo.InChatMessagingLockdown() then
		return false
	end
	mode = (mode == "raid") and "raid" or "pre"
	local pointName = GetPointName(profile)
	if profile and type(profile.IsRewardPotMode) == "function" and profile:IsRewardPotMode() then
		pointName = ATTENDANCE_POINT_NAME
	end
	local list = "Unprepared"
	if type(missingList) == "table" and #missingList > 0 then
		list = FormatMissingList(missingList)
	end
	local sent = WhisperMissing(target, cfg, ShortName(target), pointName, list, mode)
	if not sent then
		return false
	end
	local member = FindMember(profile, target)
	if member then
		MarkWhisperSent(member, mode, time())
	end
	return true
end

local function EmitAdminMessage(message)
	if type(message) ~= "string" or message == "" then
		return
	end
	if SF.SystemMessage then
		SF:SystemMessage(message)
	else
		SF:PrintWarning(message)
	end
end

local function EmitAdminDebug(message)
	if type(message) ~= "string" or message == "" then
		return
	end
	if SF.Debug and SF.Debug.Info then
		SF.Debug:Info("RAID_CHECK", "%s", message)
	end
end

local function CopyUiStatus(ui)
	if type(ui) ~= "table" then
		return nil
	end
	return {
		status = ui.status,
		message = ui.message,
		kind = ui.kind,
		generation = ui.generation,
		seq = ui.seq,
		mode = ui.mode,
		profileId = ui.profileId,
		runId = ui.runId,
	}
end

local function NotifyUiStatusListeners()
	local state = RC:_GetInspectState()
	local ui = CopyUiStatus(state.lastUiStatus)
	for _, callback in pairs(state.uiStatusListeners or {}) do
		if type(callback) == "function" then
			pcall(callback, ui)
		end
	end
end

-- Monotonic sequence shared by Raid Check status transitions and Session row
-- writes. Generation scopes an invocation; seq distinguishes started→completed
-- (and Session Control feedback) within or across invocations for refresh ordering.
local function NextSharedMessageSeq(state)
	state = state or RC:_GetInspectState()
	state.sharedMessageSeq = (state.sharedMessageSeq or 0) + 1
	return state.sharedMessageSeq
end

-- Begin a new Settings-visible attempt. Busy/in-flight returns must not call this:
-- only paths that attempt a new check. Clears prior success so error returns cannot
-- prefer a stale completed summary (Codex #458).
local function BeginUiStatusInvocation(mode, profileId)
	local state = RC:_GetInspectState()
	state.uiStatusGeneration = (state.uiStatusGeneration or 0) + 1
	state.lastUiStatus = {
		status = "pending",
		message = nil,
		kind = "info",
		generation = state.uiStatusGeneration,
		seq = NextSharedMessageSeq(state),
		mode = mode,
		profileId = profileId,
		runId = nil,
	}
	return state.uiStatusGeneration
end

local function SetLastUiStatus(status, message, kind, opts)
	opts = opts or {}
	local state = RC:_GetInspectState()
	local generation = opts.generation or state.uiStatusGeneration or 0
	local previous = state.lastUiStatus
	state.lastUiStatus = {
		status = status,
		message = message,
		kind = kind or "info",
		generation = generation,
		seq = NextSharedMessageSeq(state),
		mode = opts.mode or (previous and previous.mode) or nil,
		profileId = opts.profileId or (previous and previous.profileId) or nil,
		runId = opts.runId or (previous and previous.runId) or nil,
	}
	NotifyUiStatusListeners()
end

function RC:GetLastUiStatus()
	local state = self:_GetInspectState()
	return CopyUiStatus(state.lastUiStatus)
end

function RC:GetUiStatusGeneration()
	local state = self:_GetInspectState()
	return state.uiStatusGeneration or 0
end

function RC:NextSharedMessageSeq()
	return NextSharedMessageSeq(self:_GetInspectState())
end

function RC:GetSharedMessageSeq()
	local state = self:_GetInspectState()
	return state.sharedMessageSeq or 0
end

function RC:RegisterUiStatusListener(key, callback)
	if not key or type(callback) ~= "function" then
		return
	end
	local state = self:_GetInspectState()
	state.uiStatusListeners = state.uiStatusListeners or {}
	state.uiStatusListeners[key] = callback
end

function RC:UnregisterUiStatusListener(key)
	if not key then
		return
	end
	local state = self:_GetInspectState()
	if state.uiStatusListeners then
		state.uiStatusListeners[key] = nil
	end
end

function RC:CountUiStatusListeners()
	local state = self:_GetInspectState()
	local count = 0
	for _ in pairs(state.uiStatusListeners or {}) do
		count = count + 1
	end
	return count
end

local function EmitAdminCompletionSummary(modeLabel, results, run)
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun or not CheckRun.FormatCompletionSummary then
		return nil
	end
	local prepared, unprepared, inspectionFailed = 0, 0, 0
	if CheckRun.CountClassifiedResults then
		prepared, unprepared, inspectionFailed = CheckRun.CountClassifiedResults(results)
	end
	local message = CheckRun.FormatCompletionSummary(modeLabel, prepared, unprepared, inspectionFailed)
	if type(message) ~= "string" or message == "" then
		return nil
	end
	-- Always local chat for the initiating admin: not gated on debug logging or
	-- player whispers. PrintSuccess matches the historical Complete notification.
	SF:PrintSuccess(message)
	SetLastUiStatus("completed", message, "success", {
		mode = run and run.mode or nil,
		profileId = run and run.profileId or nil,
		runId = run and run.id or nil,
	})
	return message
end

local function EmitAdminMissingSummary(modeLabel, summaryMissing)
	if type(summaryMissing) ~= "table" or #summaryMissing == 0 then
		return
	end

	EmitAdminMessage(string.format("[%s] Players missing requirements:", modeLabel))
	for _, entry in ipairs(summaryMissing) do
		local suffix = ""
		if entry.whisperedMissing then
			suffix = " (whispered)"
		elseif entry.alreadyContacted then
			suffix = " (already contacted)"
		elseif entry.alreadyWhispered then
			suffix = " (already whispered today)"
		end
		EmitAdminMessage(string.format("  %s - %s%s", entry.displayName or entry.name, entry.missing, suffix))
	end
end

local function EmitAdminPendingSummary(modeLabel, summaryPending)
	if type(summaryPending) ~= "table" or #summaryPending == 0 then
		return
	end

	EmitAdminDebug(string.format("[%s] Players still waiting on inspect data:", modeLabel))
	for _, entry in ipairs(summaryPending) do
		EmitAdminDebug(string.format("  %s - %s", entry.displayName or entry.name, entry.inspectPending))
	end
end

local function EmitAdminInspectionFailedSummary(modeLabel, summaryFailed)
	if type(summaryFailed) ~= "table" or #summaryFailed == 0 then
		return
	end
	EmitAdminDebug(string.format("[%s] Inspection Failed (not awarded, not counted as Unprepared):", modeLabel))
	for _, entry in ipairs(summaryFailed) do
		EmitAdminDebug(string.format("  %s - %s", entry.displayName or entry.name, entry.inspectFailed or "Inspect could not be completed"))
	end
end

local function GetProfileById(profileId)
	if type(profileId) ~= "string" or profileId == "" then
		return nil
	end
	if SF.LootHelperSync and SF.LootHelperSync.FindLocalProfileById then
		local profile = SF.LootHelperSync:FindLocalProfileById(profileId)
		if profile then
			return profile
		end
	end
	if SF.lootHelperDB and type(SF.lootHelperDB.profiles) == "table" then
		return SF.lootHelperDB.profiles[profileId]
	end
	return nil
end

local function CollectGroupMemberIds()
	local ids = {}
	for _, unit in ipairs(CollectUnits()) do
		if not IsKnownOfflineUnit(unit) then
			local info = BuildUnitInfo(unit)
			if info.id then
				ids[#ids + 1] = info.id
			end
		end
	end
	return ids
end

function RC:CollectGroupMemberIds()
	return CollectGroupMemberIds()
end

function RC:IsGroupMember(memberId)
	if type(memberId) ~= "string" or memberId == "" then
		return false
	end
	local ids = CollectGroupMemberIds()
	for i = 1, #ids do
		local id = ids[i]
		if id == memberId then
			return true
		end
		if SF.NameUtil and SF.NameUtil.SamePlayer and SF.NameUtil.SamePlayer(id, memberId) then
			return true
		end
	end
	return false
end

local function CurrentSessionSnapshot()
	local sync = SF.LootHelperSync
	local active = sync and sync.IsSessionActive and sync:IsSessionActive() and true or false
	local sessionId = nil
	local profileId = nil
	local announced = false
	if active then
		if sync.GetSessionId then
			sessionId = sync:GetSessionId()
		end
		if sync.GetSessionProfileId then
			profileId = sync:GetSessionProfileId()
		end
		local sendAccepted = false
		if sync.HasAnnouncedCurrentSession then
			sendAccepted = sync:HasAnnouncedCurrentSession(sessionId) and true or false
		end
		local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
		if earlyPrep and earlyPrep.SessionAnnouncedForDedupe then
			local reannounceExhausted = false
			if sync.state and type(sessionId) == "string" then
				reannounceExhausted = sync.state._reannounceExhaustedFor == sessionId
			end
			announced = earlyPrep.SessionAnnouncedForDedupe(
				true,
				sendAccepted,
				sync.state and sync.state.isCoordinator,
				sessionId,
				reannounceExhausted
			)
		else
			announced = sendAccepted
		end
	end
	return {
		active = active,
		sessionId = sessionId,
		profileId = profileId,
		announced = announced,
	}
end

local function ModeLabel(mode)
	if mode == "pre" then
		return "Pre-Raid Check"
	end
	return "Raid Check"
end

-- Localized mode name for Settings-visible status and the initiating-admin
-- completion summary. Legacy debug/sync diagnostics keep ModeLabel() English.
local function LocalizedModeLabel(mode)
	if mode == "pre" then
		return (SF.LocaleText and SF.LocaleText("RAID_CHECK_MODE_PRE", "Pre-Raid Check")) or "Pre-Raid Check"
	end
	return (SF.LocaleText and SF.LocaleText("RAID_CHECK_MODE_RAID", "Raid Check")) or "Raid Check"
end

local function QueueFrozenInspectTargets(self, run)
	local now = GetTime and GetTime() or 0
	for _, memberId in ipairs(run.targetIds or {}) do
		local player = run.players and run.players[memberId]
		local unit = (player and player.unitHint) or FindUnitByGuidOrId(player and player.guid, memberId)
		if unit and not IsSelfUnit(unit) then
			local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
			local mayQueue = CheckRun
				and (
					(CheckRun.PlayerMayQueueInspect and CheckRun.PlayerMayQueueInspect(player, now, run))
					or (
						not CheckRun.PlayerMayQueueInspect
						and CheckRun.PlayerNeedsMoreInspects
						and CheckRun.PlayerNeedsMoreInspects(player)
					)
				)
			if not mayQueue then
				-- Complete, attempt-capped, pending gate, or deferred until the
				-- first inspect sweep finishes for every reachable target.
				-- Do not clear cache nextRetryAt while rebuilding the frozen queue.
			else
				local info = BuildUnitInfo(unit)
				info.id = memberId
				local aliases = self:_GetInspectAliases(unit, info)
				local cacheEntry = self:_GetInspectCacheEntryByAliases(aliases)
				-- Preserve timeout/pending backoff. Only drop a gate that has expired.
				if type(cacheEntry) == "table" and cacheEntry.nextRetryAt and cacheEntry.nextRetryAt <= now then
					cacheEntry.nextRetryAt = nil
				end
				self:_QueueInspectForUnit(unit, info, cacheEntry)
			end
		elseif player and IsSelfUnit(unit) then
			local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
			local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
			local mayQueue = CheckRun
				and (
					(CheckRun.PlayerMayQueueInspect and CheckRun.PlayerMayQueueInspect(player, now, run))
					or (
						not CheckRun.PlayerMayQueueInspect
						and CheckRun.PlayerNeedsMoreInspects
						and CheckRun.PlayerNeedsMoreInspects(player)
					)
				)
			if not mayQueue then
				-- Already complete, attempt-capped, pending gate, or deferred
				-- until the first inspect sweep finishes.
			elseif CheckRun and Policy then
				-- Space local captures like a remote inspect wait so a single
				-- unresolved item-level or socket read cannot burn the attempt
				-- cap across consecutive 0.25s ad-hoc ticks.
				local minGap = CheckRun.PER_INSPECT_ACTIVE_WAIT or 2.0
				local lastAt = tonumber(player.lastLocalCaptureAt)
				if lastAt and (now - lastAt) < minGap then
					-- Wait for the next spaced capture.
				else
					player.lastLocalCaptureAt = now
					local captured = self:_GetLocalTroubleshootingSnapshot()
					if captured then
						local observation = BuildPolicyObservation(captured)
						local policyResult = Policy.EvaluateObservation(observation, run.cfg)
						if policyResult and policyResult.complete then
							CheckRun.MarkAttempt(player, "complete", true, now)
							player.lastIncompleteReason = nil
							player.freshObservation = {
								complete = true,
								policy = policyResult,
								observation = observation,
								capturedAt = now,
							}
							player.policyResult = policyResult
							player.technicalFailure = false
							local state = self:_GetInspectState()
							state.lastGood = state.lastGood or {}
							state.lastGood[memberId] = {
								capturedAt = now,
								complete = true,
								policy = policyResult,
								observation = observation,
								sessionId = GetActiveLootHelperSessionId(),
							}
							player.lastGood = state.lastGood[memberId]
							CheckRun.NoteProgress(run, now)
						else
							-- Incomplete local data, including a missing equipped item
							-- level while the requirement is active, is an inspect
							-- failure (or pending when links are still loading).
							-- Drop the cached capture so a later spaced tick can
							-- read a usable Blizzard value. The attempt cap bounds
							-- non-pending failures; pending does not refresh progress.
							local reason = (policyResult and policyResult.incompleteReason) or "incomplete"
							player.lastIncompleteReason = reason
							local kind = CheckRun.AttemptKindForIncompleteReason
								and CheckRun.AttemptKindForIncompleteReason(reason)
								or "incomplete"
							local countsAsProgress = not CheckRun.AttemptCountsAsProgress
								or CheckRun.AttemptCountsAsProgress(kind, player)
							CheckRun.MarkAttempt(player, kind, true, now)
							if countsAsProgress then
								CheckRun.NoteProgress(run, now)
							end
							self:_InvalidateLocalTroubleshootingSnapshot()
							if SF.Debug and SF.Debug.Verbose then
								SF.Debug:Verbose(
									"RAID_CHECK",
									"Local capture attempt %s for %s (reason=%s progress=%s)",
									tostring(kind),
									tostring(memberId),
									tostring(reason),
									tostring(countsAsProgress)
								)
							end
						end
					end
				end
			end
		end
	end
end

function RC:_ApplyCheckConsequences(run)
	if not run or run.consequencesApplied then
		return
	end

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		return
	end

	local profile = GetProfileById(run.profileId)
	if not profile then
		run.consequencesApplied = true
		local err = string.format("[%s] Frozen profile is no longer available. Consequences were not applied and were not redirected.", ModeLabel(run.mode))
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", {
			mode = run.mode,
			profileId = run.profileId,
			runId = run.id,
		})
		return
	end

	-- Fail-closed: impersonation (or any loss of effective local admin) aborts
	-- awards, Reward Pot writes, logs, and admin whispers as a unit.
	if not IsCurrentUserAdmin(profile) then
		run.consequencesApplied = true
		local err
		if SF.LootHelperImpersonation and SF.LootHelperImpersonation.IsActive and SF.LootHelperImpersonation:IsActive() then
			err = "Raid Check results were not applied because you are viewing the profile as a non-admin."
		else
			err = "Raid Check results were not applied because you are not an admin of this profile."
		end
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", {
			mode = run.mode,
			profileId = run.profileId,
			runId = run.id,
		})
		return
	end

	local cfg = run.cfg or (profile.GetRaidCheckConfig and profile:GetRaidCheckConfig()) or {}
	local session = CurrentSessionSnapshot()
	local eligible, reason = CheckRun.ConsequenceSyncEligible(run, session)
	local skipBroadcast = not eligible
	local results = run.classifiedResults or {}
	local mode = run.mode
	local pointName = GetPointName(profile)
	local pointAward = GetRaidCheckPointAward(cfg)
	local whisper = ShouldWhisper(mode, cfg)
	local rewardPot = profile.IsRewardPotMode and profile:IsRewardPotMode()
	local whisperPointName = pointName
	if rewardPot then
		whisperPointName = ATTENDANCE_POINT_NAME
	end

	if run.startedSessionForCheck and reason == "announce_failed" then
		SF:PrintWarning(string.format("[%s] The check completed, but Loot Helper session synchronization could not be established. Results were saved locally.", ModeLabel(mode)))
	elseif run.startedSessionForCheck and reason == "session_changed" then
		SF:PrintWarning(string.format("[%s] The expected session is no longer active. Results are saved locally and were not synchronized.", ModeLabel(mode)))
	elseif run.sessionMismatch or reason == "mismatch" or reason == "wrong_profile" then
		SF:PrintWarning(string.format("[%s] Consequences stay on the selected profile and will not synchronize through the unrelated session.", ModeLabel(mode)))
	elseif skipBroadcast and reason ~= "no_session" then
		SF:PrintWarning(string.format("[%s] Session-backed synchronization did not complete. Results were saved locally.", ModeLabel(mode)))
	end

	local summaryMissing = {}
	local summaryFailed = {}
	local summaryRecent = {}
	local memberOpts = { profile = profile, skipBroadcast = skipBroadcast }

	for _, memberId in ipairs(run.targetIds or {}) do
		local classified = results[memberId]
		local player = run.players and run.players[memberId]
		local unit = FindUnitByGuidOrId(player and player.guid, memberId)
		local info = unit and BuildUnitInfo(unit) or { id = memberId, short = ShortName(memberId), displayName = ShortName(memberId) }
		local member = FindMember(profile, memberId)
		local displayName = info.displayName or info.short or ShortName(memberId)
		local classId = classified and classified.class or nil

		if classId == CheckRun.CLASS.INSPECTION_FAILED then
			local failDetail = "Inspect attempt failed"
			if player then
				local kind = player.lastAttemptKind
				local reason = player.lastIncompleteReason
				if kind or reason then
					failDetail = string.format(
						"Inspect attempt failed (%s%s%s)",
						tostring(kind or "unknown"),
						reason and "/" or "",
						reason and tostring(reason) or ""
					)
				end
				if SF.Debug and SF.Debug.Info then
					SF.Debug:Info(
						"RAID_CHECK",
						"Inspection Failed detail member=%s kind=%s reason=%s attempts=%s pending=%s",
						tostring(memberId),
						tostring(kind),
						tostring(reason),
						tostring(player.attemptCount or 0),
						tostring(player.pendingAttemptCount or 0)
					)
				end
			end
			summaryFailed[#summaryFailed + 1] = {
				name = info.short or ShortName(memberId),
				displayName = displayName,
				inspectFailed = failDetail,
			}
		elseif classId == CheckRun.CLASS.UNPREPARED or classId == CheckRun.CLASS.UNPREPARED_AVAILABILITY then
			local missing = classified.missing
			local list
			if type(missing) == "table" and #missing > 0 then
				list = FormatMissingList(missing)
			elseif classId == CheckRun.CLASS.UNPREPARED_AVAILABILITY then
				list = "Out of range / never inspectable"
			else
				list = "Unprepared"
			end
			local entry = {
				name = info.short or ShortName(memberId),
				displayName = displayName,
				missing = list,
				whisperedMissing = false,
				alreadyWhispered = false,
				alreadyContacted = false,
			}
			if whisper and member and classId == CheckRun.CLASS.UNPREPARED then
				local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
				local sessionDedupe = earlyPrep and earlyPrep.UsesSessionDedupe and earlyPrep:UsesSessionDedupe(run, session) and true or false
				local action = "send"
				if earlyPrep and earlyPrep.MissingWhisperAction then
					local alreadyWarned = false
					if sessionDedupe and earlyPrep.WasWarned then
						alreadyWarned = earlyPrep:WasWarned(memberId) and true or false
					end
					action = earlyPrep.MissingWhisperAction({
						whispersEnabled = true,
						sessionDedupe = sessionDedupe,
						alreadyWarned = alreadyWarned,
						alreadyToday = (not sessionDedupe) and HasBeenWhisperedToday(member, mode) or false,
					})
				elseif HasBeenWhisperedToday(member, mode) then
					action = "today"
				end
				if action == "send" and sessionDedupe and earlyPrep and earlyPrep.WarningRecordable then
					if earlyPrep.SyncNoticeToSession then
						earlyPrep:SyncNoticeToSession()
					end
					if not earlyPrep.WarningRecordable(earlyPrep.notice, memberId) then
						action = "cap"
					end
				end
				if action == "send" then
					-- Session dedupe serializes claims through the coordinator
					-- before any missing-requirements whisper is delivered.
					local claim = "granted"
					if sessionDedupe and earlyPrep and earlyPrep.BeginMissingWhisper then
						claim = earlyPrep:BeginMissingWhisper(memberId, mode, missing)
					end
					if claim == "pending" then
						-- Whisper completes when the coordinator grants the claim.
					elseif claim == "denied" then
						entry.alreadyContacted = true
					else
						-- Use the lockdown-aware sender. A blocked whisper must not
						-- mark daily/session dedupe as delivered.
						local sent = self:DeliverMissingRequirementsWhisper(memberId, cfg, missing, profile, mode)
						if sent then
							entry.whisperedMissing = true
							if sessionDedupe and earlyPrep and earlyPrep.CommitWarned then
								earlyPrep:CommitWarned(memberId, mode)
							else
								-- Non-session path has no claim to release.
							end
						elseif sessionDedupe and earlyPrep and earlyPrep.AbandonWarningClaim then
							earlyPrep:AbandonWarningClaim(memberId, "send_failed")
						elseif sessionDedupe and earlyPrep and earlyPrep.ReleaseWarningClaim then
							earlyPrep:ReleaseWarningClaim(memberId, "send_failed")
						end
					end
				elseif action == "session_contacted" then
					entry.alreadyContacted = true
				elseif action == "cap" then
					-- The session warning list is full, so this whisper cannot be recorded.
				else
					entry.alreadyWhispered = true
				end
			end
			summaryMissing[#summaryMissing + 1] = entry
		elseif classId == CheckRun.CLASS.PREPARED then
			if classified.verified == CheckRun.VERIFIED.SESSION
				or classified.verified == CheckRun.VERIFIED.RECENT
			then
				summaryRecent[#summaryRecent + 1] = {
					name = info.short or ShortName(memberId),
					displayName = displayName,
					verified = classified.verified,
				}
			end
			if mode == "raid" and member then
				local awarded = false
				if rewardPot then
					if member.IncrementAttendance then
						awarded = member:IncrementAttendance({
							amount = 1,
							logAuthor = "Raid Check",
							reason = RAID_CHECK_REASON,
							profile = profile,
							skipBroadcast = skipBroadcast,
						})
					end
				else
					awarded = AwardPrepared(profile, member, pointName, pointAward, memberOpts)
				end
				if awarded and whisper and ShouldWhisperPrepared(cfg) then
					local whisperAward = pointAward
					if rewardPot then
						whisperAward = 1
					end
					WhisperPrepared(memberId, cfg, info.short or ShortName(memberId), whisperPointName, whisperAward)
				end
			end
		end
	end

	if mode == "raid" and profile.RecordRaidCheckPresence then
		local opportunityId = tostring(run.id or "")
		if type(run.profileId) == "string" and run.profileId ~= "" then
			opportunityId = run.profileId .. ":" .. opportunityId
		end
		if opportunityId ~= "" then
			local groupMemberIds = run.groupMemberIds or {}
			local rosterMemberIds = run.rosterMemberIds or {}
			-- Identity.Replay keys present/eligible/prepared by exact string.
			-- Map profile-matching group aliases onto roster IDs so Prepared and
			-- attendance credit the canonical profile row; keep non-profile guests.
			local presentMembers = CheckRun.CanonicalizePresentMembers
					and CheckRun.CanonicalizePresentMembers(groupMemberIds, rosterMemberIds)
				or groupMemberIds
			local preparedMembers = CheckRun.CollectPreparedPresentMembers
					and CheckRun.CollectPreparedPresentMembers(results, groupMemberIds)
				or {}
			local recorded = profile:RecordRaidCheckPresence({
				opportunityId = opportunityId,
				presentMembers = presentMembers,
				eligibleMembers = rosterMemberIds,
				preparedMembers = preparedMembers,
				logAuthor = "Raid Check",
				skipBroadcast = skipBroadcast,
			})
			if SF.Debug then
				SF.Debug:Info(
					"RAID_CHECK",
					"Raid Check presence %s (present=%d eligible=%d prepared=%d skipBroadcast=%s)",
					recorded and opportunityId or "skipped",
					#presentMembers,
					#rosterMemberIds,
					#preparedMembers,
					tostring(skipBroadcast)
				)
			end
		end
	end

	if mode == "raid" and rewardPot and CheckRun.AnyUnpreparedForPot(results) and profile.AdjustRewardPot then
		local amount, deductionType, percent = profile:ComputeRewardPotDeductionCopper()
		if amount and amount > 0 then
			local ok, err = profile:AdjustRewardPot(
				SF.LootLogPointChangeTypes.DECREMENT,
				amount,
				"RAID_DEDUCTION",
				{
					logAuthor = "Raid Check",
					deductionType = deductionType,
					percent = percent,
					skipBroadcast = skipBroadcast,
				}
			)
			if ok then
				EmitAdminDebug(("[Raid Check] Reward Pot deducted %s."):format(SF.FormatMoney and SF.FormatMoney(amount) or tostring(amount)))
			elseif err then
				EmitAdminDebug(tostring(err))
			end
		end
	end

	local label = ModeLabel(mode)
	EmitAdminMissingSummary(label, summaryMissing)
	EmitAdminInspectionFailedSummary(label, summaryFailed)
	local summarySession = {}
	local summaryLegacyRecent = {}
	for _, entry in ipairs(summaryRecent) do
		if entry.verified == CheckRun.VERIFIED.SESSION then
			summarySession[#summarySession + 1] = entry
		else
			summaryLegacyRecent[#summaryLegacyRecent + 1] = entry
		end
	end
	if #summarySession > 0 then
		EmitAdminDebug(string.format(
			"[%s] Recently Verified (same-session, last-good within %dm):",
			label,
			math.floor((CheckRun.SESSION_LAST_GOOD_SECONDS or 0) / 60)
		))
		for _, entry in ipairs(summarySession) do
			EmitAdminDebug(string.format("  %s", entry.displayName or entry.name))
		end
	end
	if #summaryLegacyRecent > 0 then
		EmitAdminDebug(string.format(
			"[%s] Recently Verified (range-only, last-good within %ds):",
			label,
			tonumber(CheckRun.RECENT_GOOD_SECONDS) or 120
		))
		for _, entry in ipairs(summaryLegacyRecent) do
			EmitAdminDebug(string.format("  %s", entry.displayName or entry.name))
		end
	end

	run.consequencesApplied = true
	-- One initiating-admin completion line. consequencesApplied above prevents
	-- repeats from ticks, announce callbacks, or a second Apply call.
	EmitAdminCompletionSummary(LocalizedModeLabel(mode), results, run)
	if SF.Debug then
		SF.Debug:Info("RAID_CHECK", "%s consequences applied (missing=%d failed=%d skipBroadcast=%s reason=%s)",
			label, #summaryMissing, #summaryFailed, tostring(skipBroadcast), tostring(reason))
		SF.Debug:Info("RAID_CHECK", "%s Complete.", label)
	end
end

function RC:_TryReleaseCheckConsequences()
	local state = self:_GetInspectState()
	local run = state.adhocRun
	if not run or not run.classified or run.consequencesApplied then
		return
	end
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		return
	end
	local session = CurrentSessionSnapshot()
	local hold = CheckRun.ShouldHoldConsequences(run, session)
	if hold then
		return
	end
	self:_ApplyCheckConsequences(run)
	state.adhocRun = nil
end

function RC:OnSessionStartAnnounceFailed(sessionId)
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	local state = self:_GetInspectState()
	local run = state.adhocRun
	if not run then
		return
	end
	if run.expectedSessionId and sessionId and run.expectedSessionId ~= sessionId then
		return
	end
	if CheckRun and CheckRun.NoteSessionStartFailed then
		CheckRun.NoteSessionStartFailed(run)
	else
		run.sessionStartFailed = true
	end
	-- Release already-classified consequences locally. Do not rescan or start a replacement session.
	self:_TryReleaseCheckConsequences()
end

local function ReevaluateFrozenRunPolicies(run, lastGoodById)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	local derived = {}
	if not Policy or type(run) ~= "table" then
		return lastGoodById or derived
	end
	local cfg = run.cfg
	for _, id in ipairs(run.targetIds or {}) do
		local player = run.players and run.players[id]
		local fresh = player and player.freshObservation
		if fresh and type(fresh.observation) == "table" then
			local result = Policy.EvaluateObservation(fresh.observation, cfg)
			fresh.policy = result
			fresh.complete = result ~= nil and result.complete == true
			if fresh.complete then
				player.policyResult = result
			end
		end
		local good = lastGoodById and lastGoodById[id]
		if good and type(good.observation) == "table" then
			local result = Policy.EvaluateObservation(good.observation, cfg)
			derived[id] = {
				capturedAt = good.capturedAt,
				observation = good.observation,
				policy = result,
				complete = result ~= nil and result.complete == true,
				sessionId = good.sessionId,
			}
		else
			derived[id] = good
		end
	end
	return derived
end

function RC:_SettleAdhocRun(reason)
	local state = self:_GetInspectState()
	local run = state.adhocRun
	if not run or run.classified then
		return
	end
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		return
	end
	local now = GetTime and GetTime() or 0
	local frozenLastGood = ReevaluateFrozenRunPolicies(run, state.lastGood)
	CheckRun.ClassifyRun(run, now, frozenLastGood)
	if SF.Debug then
		SF.Debug:Info("RAID_CHECK", "%s classified (%s)", ModeLabel(run.mode), tostring(reason))
	end
	self:_TryReleaseCheckConsequences()
	if state.adhocRun and state.adhocRun.classified and not state.adhocRun.consequencesApplied then
		if SF.Debug and SF.Debug.Info then
			SF.Debug:Info(
				"RAID_CHECK",
				"%s Equipment results are ready. Waiting for session announcement before applying synchronized consequences.",
				ModeLabel(run.mode)
			)
		end
	end
end

function RC:_TickAdhocRun()
	local state = self:_GetInspectState()
	local run = state.adhocRun
	if not run then
		return
	end
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		return
	end
	local now = GetTime and GetTime() or 0
	CheckRun.AdvanceClock(run, now, {
		paused = IsInspectPausedForCombat() or self:_IsInspectPausedForManual(),
	})
	self:_ReconcileFrozenTargets()
	if not run.classified then
		QueueFrozenInspectTargets(self, run)
		local settle, why = CheckRun.ShouldSettle(run, now)
		if settle then
			self:_SettleAdhocRun(why)
		end
	end
	self:_TryReleaseCheckConsequences()
end

function RC:_EnsureAdhocTicker()
	local state = self:_GetInspectState()
	if state.adhocTickerStarted or not (C_Timer and C_Timer.After) then
		if not (C_Timer and C_Timer.After) then
			self:_TickAdhocRun()
		end
		return
	end
	state.adhocTickerStarted = true
	local function Tick()
		local current = self:_GetInspectState()
		if not current.adhocRun then
			current.adhocTickerStarted = false
			return
		end
		self:_TickAdhocRun()
		if current.adhocRun then
			C_Timer.After(0.25, Tick)
		else
			current.adhocTickerStarted = false
		end
	end
	C_Timer.After(0.25, Tick)
end

function RC:_StartAdhocRun(mode, profile, cfg, opts)
	opts = opts or {}
	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		SF:PrintError("Raid Equipment check runtime is unavailable.")
		return "error"
	end

	self:EnsureInspectSupport()
	local memberIds = {}
	if profile.GetMemberIds then
		memberIds = profile:GetMemberIds() or {}
	end
	-- Collapse SamePlayer-equivalent roster aliases onto the exact identifier of
	-- the Member getMemberByID resolves (insertion order), not the sorted
	-- GetMemberIds() spelling. Targets, eligibleMembers, and Prepared awards
	-- then share one profile row.
	if CheckRun.UniqueProfileMemberIds then
		memberIds = CheckRun.UniqueProfileMemberIds(memberIds, function(candidate)
			local member = FindMember(profile, candidate)
			if member then
				local id = member.GetFullIdentifier and member:GetFullIdentifier() or member.identifier
				if type(id) == "string" and id ~= "" then
					return id
				end
			end
			return candidate
		end)
	end
	local groupMemberIds = CollectGroupMemberIds()
	local targetIds = CheckRun.IntersectMembershipAndGroup(memberIds, groupMemberIds)
	local now = GetTime and GetTime() or 0
	local run = CheckRun.NewRun({
		id = tostring(now),
		mode = mode,
		profileId = profile:GetProfileId() or opts.profileId,
		expectedSessionId = opts.expectedSessionId,
		expectedSessionProfileId = opts.expectedSessionProfileId,
		startedSessionForCheck = opts.startedSessionForCheck and true or false,
		sessionMismatch = opts.sessionMismatch and true or false,
		targetIds = targetIds,
		groupMemberIds = groupMemberIds,
		rosterMemberIds = memberIds,
		now = now,
	})
	run.cfg = cfg
	for _, memberId in ipairs(targetIds) do
		local player = run.players[memberId]
		local unit = FindUnitByGuidOrId(nil, memberId)
		if player then
			player.unitHint = unit
			player.guid = unit and GetAccessibleUnitGUID(unit) or nil
			local canInspectNow = unit and CanInspectUnitNow(unit) and true or false
			if CheckRun.UpdateReachability then
				CheckRun.UpdateReachability(player, canInspectNow)
			elseif canInspectNow then
				player.currentlyInspectable = true
			end
		end
	end

	local state = self:_GetInspectState()
	state.adhocRun = run
	state.preflightOpen = false

	local earlyPrep = SF.RaidEquipment and SF.RaidEquipment.EarlyPreparation
	if earlyPrep and earlyPrep.ShouldNoteRaidCheckBegun and earlyPrep.NoteRaidCheckBegun and earlyPrep.ShouldNoteRaidCheckBegun(mode, opts) then
		earlyPrep:NoteRaidCheckBegun(opts.expectedSessionId, opts.expectedSessionProfileId)
	end

	local label = ModeLabel(mode)
	-- Settings status + listener path prefer lastUiStatus; localize the stored
	-- started message so translated clients are not stuck with hard-coded English.
	local startedTemplate = (SF.LocaleText and SF.LocaleText("RAID_CHECK_UI_STARTED", "%s started.")) or "%s started."
	local startedMessage = startedTemplate:format(LocalizedModeLabel(mode))
	-- Record started before inspection work so an immediate settle can replace it.
	SetLastUiStatus("started", startedMessage, "info", {
		mode = mode,
		profileId = run.profileId,
		runId = run.id,
	})
	if SF.SystemMessage then
		SF:SystemMessage(startedMessage)
	else
		SF:PrintInfo(string.format("[%s] Initiated.", label))
	end

	if IsInspectPausedForCombat() or (InCombatLockdown and InCombatLockdown()) then
		state.inspectPausedForCombat = true
		CheckRun.SetPause(run, "combat", true)
		run.status = "paused"
		SF:PrintInfo(string.format("[%s] Paused in combat. Inspection resumes when combat ends.", label))
	else
		QueueFrozenInspectTargets(self, run)
		self:_ProcessInspectQueue()
	end

	self:_EnsureAdhocTicker()
	self:_TickAdhocRun()
	-- Immediate settle (including zero targets / already-complete) must not leave
	-- callers thinking the check is still in progress.
	if run.consequencesApplied then
		return "completed"
	end
	return "started"
end

function RC:BeginCheck(mode)
	local function Loc(key, default)
		if SF.LocaleText then
			return SF.LocaleText(key, default)
		end
		return default
	end

	if mode ~= "pre" and mode ~= "raid" then
		BeginUiStatusInvocation(mode, nil)
		local err = "Invalid Raid Check mode."
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", { mode = mode })
		return "error"
	end

	local CheckRun = SF.RaidEquipment and SF.RaidEquipment.CheckRun
	if not CheckRun then
		BeginUiStatusInvocation(mode, nil)
		local err = "Raid Equipment check runtime is unavailable."
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", { mode = mode })
		return "error"
	end

	local state = self:_GetInspectState()
	local session = CurrentSessionSnapshot()
	local profile = GetProfile()
	local decision = CheckRun.DecidePreflight({
		dialogOpen = state.preflightOpen and true or false,
		runInFlight = state.adhocRun ~= nil,
		hasProfile = profile ~= nil,
		isAdmin = profile and IsCurrentUserAdmin(profile) or false,
		sessionActive = session.active,
		sessionProfileId = session.profileId,
		selectedProfileId = profile and profile.GetProfileId and profile:GetProfileId() or nil,
	})

	-- Busy must not invalidate the in-flight run's Settings status.
	if decision.action == "busy" or state.preflightOpen then
		SF:PrintInfo("A Raid Check is already in progress.")
		return "busy"
	end

	local profileId = profile and profile.GetProfileId and profile:GetProfileId() or nil
	-- New attempt: scope/clear prior success before validation or prompt work.
	local generation = BeginUiStatusInvocation(mode, profileId)
	local label = ModeLabel(mode)
	local uiLabel = LocalizedModeLabel(mode)

	if decision.action == "error" then
		ValidateCanRun(mode)
		SetLastUiStatus(
			"error",
			Loc("RAID_CHECK_UI_START_FAILED", "%s could not be started."):format(uiLabel),
			"error",
			{ generation = generation, mode = mode, profileId = profileId }
		)
		return "error"
	end

	local profileObj, cfg = ValidateCanRun(mode)
	if not profileObj then
		SetLastUiStatus(
			"error",
			Loc("RAID_CHECK_UI_START_FAILED", "%s could not be started."):format(uiLabel),
			"error",
			{ generation = generation, mode = mode, profileId = profileId }
		)
		return "error"
	end
	profile = profileObj
	profileId = profile:GetProfileId()

	if decision.action == "start" then
		if decision.warnMismatch then
			SF:PrintWarning("This check uses the selected profile. Its consequences will not synchronize through the unrelated active session.")
		end
		return self:_StartAdhocRun(mode, profile, cfg, {
			profileId = profileId,
			sessionMismatch = decision.warnMismatch and true or false,
			expectedSessionId = (not decision.warnMismatch) and session.sessionId or nil,
			expectedSessionProfileId = (not decision.warnMismatch) and session.profileId or nil,
			startedSessionForCheck = false,
		})
	end

	-- No active session: three-outcome prompt. Do not start inspect work until answered.
	local dialogs = SF.SettingsUI and SF.SettingsUI.Dialogs
	if not (dialogs and dialogs.ConfirmChoice) then
		local err = Loc("RAID_CHECK_UI_PREFLIGHT_UNAVAILABLE", "Session preflight dialog is unavailable.")
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", {
			generation = generation,
			mode = mode,
			profileId = profileId,
		})
		return "error"
	end

	state.preflightOpen = true
	local promptMessage = Loc(
		"RAID_CHECK_UI_PROMPT",
		"Choose Yes to start a session, No to run without one, or Cancel to abort."
	)
	SetLastUiStatus("prompt", promptMessage, "info", {
		generation = generation,
		mode = mode,
		profileId = profileId,
	})
	local shown = dialogs:ConfirmChoice(
		"No Loot Helper session is active. Start a session for this check?",
		YES or "Yes",
		NO or "No",
		function()
			local current = self:_GetInspectState()
			current.preflightOpen = false
			local liveProfile = GetProfile()
			if not liveProfile or (liveProfile.GetProfileId and liveProfile:GetProfileId() ~= profile:GetProfileId()) then
				-- Frozen to the profile selected when the check was invoked.
				liveProfile = profile
			end
			if not (SF.LootHelperSync and SF.LootHelperSync.StartSession) then
				local err = Loc(
					"RAID_CHECK_UI_SESSION_UNAVAILABLE",
					"Loot Helper Sync is unavailable. The check was not started."
				)
				SF:PrintError(err)
				SetLastUiStatus("error", err, "error", {
					generation = generation,
					mode = mode,
					profileId = profileId,
				})
				return
			end
			-- StartSession prints the specific failure reason when chat is warranted.
			-- Do not add a second PrintError here (duplicate session-start noise).
			local sessionId = SF.LootHelperSync:StartSession(profile:GetProfileId())
			if not sessionId then
				if SF.Debug then
					SF.Debug:Warn("RaidCheck", "Session preflight Yes-path StartSession failed; check was not started")
				end
				SetLastUiStatus(
					"error",
					Loc(
						"RAID_CHECK_UI_SESSION_START_FAILED",
						"Could not start a Loot Helper session. The check was not started."
					),
					"error",
					{ generation = generation, mode = mode, profileId = profileId }
				)
				return
			end
			local liveCfg = cfg
			if liveProfile.GetRaidCheckConfig then
				liveCfg = liveProfile:GetRaidCheckConfig() or cfg
			end
			self:_StartAdhocRun(mode, liveProfile, liveCfg, {
				profileId = profile:GetProfileId(),
				expectedSessionId = sessionId,
				expectedSessionProfileId = profile:GetProfileId(),
				startedSessionForCheck = true,
				sessionMismatch = false,
			})
		end,
		function()
			local current = self:_GetInspectState()
			current.preflightOpen = false
			self:_StartAdhocRun(mode, profile, cfg, {
				profileId = profile:GetProfileId(),
				startedSessionForCheck = false,
				sessionMismatch = false,
			})
		end,
		function()
			local current = self:_GetInspectState()
			current.preflightOpen = false
			local cancelled = Loc("RAID_CHECK_UI_CANCELLED", "%s cancelled."):format(uiLabel)
			SF:PrintInfo(string.format("[%s] Cancelled.", label))
			SetLastUiStatus("cancelled", cancelled, "info", {
				generation = generation,
				mode = mode,
				profileId = profileId,
			})
		end
	)
	if not shown then
		state.preflightOpen = false
		local err = Loc(
			"RAID_CHECK_UI_PREFLIGHT_SHOW_FAILED",
			"Could not show the session prompt. The check was not started."
		)
		SF:PrintError(err)
		SetLastUiStatus("error", err, "error", {
			generation = generation,
			mode = mode,
			profileId = profileId,
		})
		return "error"
	end
	return "prompt"
end

function RC:RunPreRaidCheck()
	return self:BeginCheck("pre")
end

function RC:RunRaidCheck()
	return self:BeginCheck("raid")
end

function RC:Run(mode)
	if mode == "pre" then
		return self:BeginCheck("pre")
	end
	return self:BeginCheck("raid")
end

function RC:GetTroubleshootingColumns()
	local columns = {}

	for index, column in ipairs(TROUBLESHOOTING_COLUMNS) do
		columns[index] = {
			key = column.key,
			label = column.label,
			shortLabel = column.shortLabel,
			inventorySlot = column.inventorySlot,
		}
	end

	return columns
end

function RC:GetTroubleshootingSnapshot()
	self:EnsureInspectSupport()
	local cfg = GetAddonOwnedAuditConfig()
	local rows = {}

	for _, info in ipairs(CollectTroubleshootingUnitsAndMembers()) do
		if info.id then
			local inspectState = self:_GetTroubleshootingInspectState(info.unit, info)
			local missingMetaGem, metaGemPending = EvaluateMetaGemRowState(
				inspectState and inspectState.slotsByInventory or nil,
				cfg,
				inspectState and inspectState.isKnown
			)
			local itemLevel = inspectState and inspectState.overallEquippedItemLevel or nil
			local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
			local itemLevelBelowMinimum = false
			if inspectState and inspectState.isKnown and Policy and Policy.ShouldWarnItemLevel then
				itemLevelBelowMinimum = Policy.ShouldWarnItemLevel(itemLevel, GetLiveItemLevelConfig())
			end
			rows[#rows + 1] = {
				unit = info.unit,
				id = info.id,
				name = info.short,
				displayName = info.displayName or info.short,
				itemLevel = itemLevel,
				itemLevelText = FormatAverageItemLevel(itemLevel),
				itemLevelBelowMinimum = itemLevelBelowMinimum,
				inspectStatus = inspectState and inspectState.status or "ready",
				inspectLabel = inspectState and inspectState.label or nil,
				inspectMessage = inspectState and inspectState.message or nil,
				missingMetaGem = missingMetaGem,
				metaGemPending = metaGemPending,
				slots = BuildTroubleshootingSlots(inspectState, cfg),
			}
		end
	end

	return {
		hasActiveProfile = GetProfile() ~= nil,
		version = self:GetTroubleshootingVersion(),
		columns = self:GetTroubleshootingColumns(),
		rows = rows,
	}
end

function RC:GetTroubleshootingSlotsForUnit(unit, cfg)
	if not unit or not UnitExists or not UnitExists(unit) then
		return nil
	end

	self:EnsureInspectSupport()
	if cfg == nil then
		cfg = GetAddonOwnedAuditConfig()
	end

	local info = BuildUnitInfo(unit)
	local inspectState = self:_GetTroubleshootingInspectState(unit, info)
	if type(inspectState) ~= "table" then
		return nil
	end

	local missingMetaGem, metaGemPending = EvaluateMetaGemRowState(
		inspectState.slotsByInventory,
		cfg,
		inspectState.isKnown
	)

	return {
		status = inspectState.status,
		label = inspectState.label,
		message = inspectState.message,
		stale = inspectState.stale and true or false,
		missingMetaGem = missingMetaGem,
		metaGemPending = metaGemPending,
		slots = BuildTroubleshootingSlots(inspectState, cfg),
	}
end

local READINESS_UNKNOWN_TOOLTIP = "Current equipment readiness could not be determined."

local function FormatReadinessTooltip(readiness)
	if type(readiness) ~= "table" then
		return READINESS_UNKNOWN_TOOLTIP
	end
	if readiness.state == "not_ready" then
		local missing = readiness.missing
		if type(missing) == "table" and #missing > 0 then
			return table.concat(missing, "\n")
		end
		return "Known equipment does not satisfy current Raid Check requirements."
	end
	if readiness.state == "ready" then
		return "Known equipment satisfies current Raid Check requirements."
	end
	return READINESS_UNKNOWN_TOOLTIP
end

local function ReadinessFromPolicyResult(policy)
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if Policy and Policy.ReadinessFromObservation and type(policy) == "table"
		and (policy.complete or policy.knownUnprepared)
	then
		local readiness = {
			state = policy.prepared and "ready" or "not_ready",
			missing = policy.missing or {},
			incompleteReason = nil,
		}
		readiness.tooltip = FormatReadinessTooltip(readiness)
		return readiness
	end
	return nil
end

-- Read-only equipment readiness for the Loot Helper glance list.
-- Uses cached inspect / last-good / local player data only. Does not queue inspects.
function RC:GetCachedEquipmentReadiness(unit, memberId)
	local unknown = {
		state = "unknown",
		missing = {},
		incompleteReason = "missing_observation",
		tooltip = READINESS_UNKNOWN_TOOLTIP,
	}
	local Policy = SF.RaidEquipment and SF.RaidEquipment.Policy
	if not (Policy and Policy.ReadinessFromObservation) then
		return unknown
	end

	local observation = nil
	local isSelf = unit and UnitIsUnit and UnitIsUnit(unit, "player")
	if not isSelf and (not unit or unit == "player") and memberId and SF.NameUtil and SF.NameUtil.GetSelfId and SF.NameUtil.SamePlayer then
		local selfId = SF.NameUtil.GetSelfId()
		if selfId and SF.NameUtil.SamePlayer(memberId, selfId) then
			isSelf = true
			unit = unit or "player"
		end
	end

	if isSelf then
		local captured = self:_GetLocalTroubleshootingSnapshot()
		if captured and captured.slotsByInventory then
			observation = ReadinessObservation(captured)
		end
	else
		local state = self:_GetInspectState()
		-- Out of raid the glance list has no unit. Do not call inspect
		-- helpers with a nil unit; Retail UnitGUID(nil) can error and abort
		-- the whole roster rebuild.
		local aliases = unit and self:_GetInspectAliases(unit, { id = memberId }) or { memberId }
		local entry = self:_GetInspectCacheEntryByAliases(aliases)
		if (not entry or not entry.slotsByInventory) and memberId then
			entry = self:_GetInspectCacheEntryByAliases({ memberId })
		end
		-- Authority-invalidated cache may still hold troubleshooting slots, but
		-- must never drive definitive Ready/Not Ready. Blended non-invalidated
		-- entries remain eligible so partial known-Unprepared can show Not Ready.
		local cacheUsable = entry
			and entry.slotsByInventory
			and HasEquipmentData(entry.slotsByInventory)
			and entry.authorityInvalidated ~= true
		if cacheUsable then
			observation = ReadinessObservation(entry)
		elseif memberId and state.lastGood and state.lastGood[memberId] then
			local lastGood = state.lastGood[memberId]
			if lastGood.complete == true and lastGood.observation then
				observation = lastGood.observation
			elseif lastGood.complete == true then
				local liveCfg = GetLiveItemLevelConfig()
				if Policy.ItemLevelRequirementActive and Policy.ItemLevelRequirementActive(liveCfg) then
					-- A policy result captured without an observation cannot be
					-- rechecked against the item-level requirement.
					return unknown
				end
				local fromPolicy = ReadinessFromPolicyResult(lastGood.policy)
				if fromPolicy then
					return fromPolicy
				end
			end
		end
	end

	local readiness = Policy.ReadinessFromObservation(observation, GetLiveItemLevelConfig())
	readiness.tooltip = FormatReadinessTooltip(readiness)
	return readiness
end

function RC:NoteEquipmentPolicyConfigChanged()
	-- Reevaluate already-captured observations. Do not queue inspects.
	self:EnsureInspectSupport()
	self:_MarkTroubleshootingDirty()
	self:_NotifyTroubleshootingListeners(false, "item_level_config")
end
