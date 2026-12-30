-- Grab the namespace
local addonName, SF = ...

-- ============================================================================
-- LootLog
-- ============================================================================

local LOG_FORMAT_VERSION = 2
local DEFAULT_POINT_CHANGE_AMOUNT = 1
local FINGERPRINT_MODULO = 2147483647

local EVENT_TYPES = {
    PROFILE_CREATION            = "PROFILE_CREATION",
    POINT_CHANGE                = "POINT_CHANGE",
    ARMOR_CHANGE                = "ARMOR_CHANGE",
    ROLE_CHANGE                 = "ROLE_CHANGE",
    POINT_NAME_CHANGE           = "POINT_NAME_CHANGE",
    PROFILE_NAME_CHANGE         = "PROFILE_NAME_CHANGE",
    SAFEMODE_CHANGE             = "SAFEMODE_CHANGE",
    SAFEMODE_ON_COMBAT_CHANGE   = "SAFEMODE_ON_COMBAT_CHANGE",
    ADMIN_ADDED                 = "ADMIN_ADDED",
    ADMIN_REMOVED               = "ADMIN_REMOVED",
    MAIN_SWAP                   = "MAIN_SWAP",
    CHARACTER_LINK              = "CHARACTER_LINK",
    CHARACTER_UNLINK            = "CHARACTER_UNLINK",
    LOOT_MODE_CHANGE            = "LOOT_MODE_CHANGE",
    REWARD_POT_CONFIG_CHANGE    = "REWARD_POT_CONFIG_CHANGE",
    REWARD_POT_CHANGE           = "REWARD_POT_CHANGE",
    ATTENDANCE_CHANGE           = "ATTENDANCE_CHANGE",
    RAID_CHECK_PRESENCE         = "RAID_CHECK_PRESENCE",
    RC_LOOT_COUNCIL             = "RC_LOOT_COUNCIL",
    BONUS_ROLL                  = "BONUS_ROLL",
    SPEC_CHANGE                = "SPEC_CHANGE",
    BIS_OUTCOME                = "BIS_OUTCOME",
    BIS_OVERRIDE              = "BIS_OVERRIDE",
    MANUAL_AWARD              = "MANUAL_AWARD",
    MANUAL_AWARD_REVERSE      = "MANUAL_AWARD_REVERSE",
}

local BIS_OUTCOMES = {
    NOT_BIS = "NOT_BIS",
    ASSIGNED = "ASSIGNED",
    OVERFLOW = "OVERFLOW",
    UNRESOLVED = "UNRESOLVED",
}

local BIS_BINDINGS = {
    PACKABLE = "PACKABLE",
    BOUND = "BOUND",
}

local BIS_OVERRIDE_ACTIONS = {
    ASSIGN = "ASSIGN",
    CLEAR = "CLEAR",
    REPLACE = "REPLACE",
    ASSOCIATE_LEGACY = "ASSOCIATE_LEGACY",
}

local POINT_CHANGE_TYPES = {
    INCREMENT   = "INCREMENT",
    DECREMENT   = "DECREMENT"
}

local ARMOR_ACTIONS = {
    USED        = "USED",
    AVAILABLE   = "AVAILABLE"
}

local EVENT_DATA_TEMPLATES = {
    [EVENT_TYPES.PROFILE_CREATION] = {
        profileId = ""
    },
    [EVENT_TYPES.POINT_CHANGE] = {
        member = "", -- "Name-Realm"
        change = "" -- INCREMENT/DECREMENT
    },
    [EVENT_TYPES.ARMOR_CHANGE] = {
        member  = "",
        slot    = "",
        action  = ""
        -- @field source string|nil Integration name
        -- @field reason string|nil Machine-readable reason
        -- @field rollType string|nil Upstream response text
        -- @field itemLink string|nil WoW item link
    },
    [EVENT_TYPES.ROLE_CHANGE] = {
        member  = "",
        newRole = ""
    },
    [EVENT_TYPES.POINT_NAME_CHANGE] = {
        oldName = "",
        newName = ""
    },
    [EVENT_TYPES.PROFILE_NAME_CHANGE] = {
        oldName = "",
        newName = ""
    },
    [EVENT_TYPES.SAFEMODE_CHANGE] = {
        enabled = false -- true or false
    },
    [EVENT_TYPES.SAFEMODE_ON_COMBAT_CHANGE] = {
        enabled = false -- true or false
    },
    [EVENT_TYPES.ADMIN_ADDED] = {
        member = "" -- "Name-Realm"
    },
    [EVENT_TYPES.ADMIN_REMOVED] = {
        member = "" -- "Name-Realm"
    },
    [EVENT_TYPES.MAIN_SWAP] = {
        member = "", -- "Name-Realm" (the new/target character)
        sourceMember = "" -- "Name-Realm" (the old character that was consolidated)
    },
    [EVENT_TYPES.CHARACTER_LINK] = {
        memberA = "",
        memberB = "",
        adminMembersAtLink = {},
        preOpAuthorMax = {},
    },
    [EVENT_TYPES.CHARACTER_UNLINK] = {
        member = "",
        preOpAuthorMax = {},
    },
    [EVENT_TYPES.LOOT_MODE_CHANGE] = {
        oldMode = "",
        newMode = ""
    },
    [EVENT_TYPES.REWARD_POT_CONFIG_CHANGE] = {
        startingPotCopper = 0,
        deductionType = "",
        deductionValue = 0
    },
    [EVENT_TYPES.REWARD_POT_CHANGE] = {
        change = "", -- INCREMENT/DECREMENT
        amount = 0 -- copper
        -- @field reason string|nil MANUAL or RAID_DEDUCTION
        -- @field deductionType string|nil flat or percent at the time of a raid deduction
        -- @field percent number|nil percent used when deductionType is percent
    },
    [EVENT_TYPES.ATTENDANCE_CHANGE] = {
        member = "",
        change = "" -- INCREMENT/DECREMENT
        -- @field amount number|nil positive attendance amount
        -- @field reason string|nil RAID_CHECK or MANUAL
    },
    [EVENT_TYPES.RAID_CHECK_PRESENCE] = {
        opportunityId = "",
        presentMembers = {},
        eligibleMembers = {},
        preparedMembers = {},
    },
    [EVENT_TYPES.RC_LOOT_COUNCIL] = {
        member = "",
        itemLink = "",
        response = "",
        rcAwardId = "",
        awardKey = ""
        -- @field itemString string|nil stable item identity
        -- @field owner string|nil RC item owner
        -- @field responseId number|nil RC response id
        -- @field isAwardReason boolean|nil RC award-reason flag
        -- @field typeCode string|nil RCLC button-group / response context
        -- @field equipLoc string|nil RC item equip loc when provided
    },
    [EVENT_TYPES.BONUS_ROLL] = {
        member = "",
        itemLink = "",
        itemString = "",
        rcAwardId = "",
        awardKey = ""
        -- @field owner string|nil RC history owner when provided
        -- @field responseId string|nil always BONUS_ROLL for this event
    },
    [EVENT_TYPES.SPEC_CHANGE] = {
        member = "",
        specId = 0,
        preOpAuthorMax = {},
    },
    [EVENT_TYPES.BIS_OUTCOME] = {
        sourceLogId = "",
        awardKey = "",
        awardMember = "",
        qualified = false,
        outcome = "",
        assignedSlots = {},
        preOpAuthorMax = {},
        -- @field itemFamily string|nil classified item family; distinct from RCLC typeCode
        -- @field typeCode string|nil RCLC button-group / response context copied from the award
    },
    [EVENT_TYPES.BIS_OVERRIDE] = {
        action = "",
        preOpAuthorMax = {},
        -- @field forced boolean|nil explicit force-assignment; logged slots stay authoritative
    },
    [EVENT_TYPES.MANUAL_AWARD] = {
        member = "",
        itemLink = "",
        itemString = "",
        preOpAuthorMax = {},
    },
    [EVENT_TYPES.MANUAL_AWARD_REVERSE] = {
        sourceLogId = "",
        preOpAuthorMax = {},
    },
}

-- Generates a unique log ID based on author and a counter
-- @param author string Author of the log
-- @param counter number Counter to ensure uniqueness
-- @return string logID Unique log ID
local function GenerateLogID(author, counter)
    return ("%s:%d"):format(author, counter)
end

local byte = string.byte

-- checksum = (checksum * 33 + byte) % modulo over every byte, four bytes per
-- step (33^4, 33^3, 33^2). The value is the same as the byte-by-byte loop, and
-- the largest intermediate stays below 2^53, so it is exact in doubles.
local function RollChecksum(checksum, text)
    local length = #text
    local whole = length - length % 4
    for i = 1, whole, 4 do
        local a, b, c, d = byte(text, i, i + 3)
        checksum = (checksum * 1185921 + a * 35937 + b * 1089 + c * 33 + d) % FINGERPRINT_MODULO
    end
    for i = whole + 1, length do
        checksum = (checksum * 33 + byte(text, i)) % FINGERPRINT_MODULO
    end
    return checksum
end

local function _FingerprintAppend(checksum, text)
    return RollChecksum(checksum, tostring(text or ""))
end

local function _FingerprintValue(checksum, value)
    local valueType = type(value)
    checksum = _FingerprintAppend(checksum, valueType)

    if valueType == "table" then
        local keys = {}
        for key in pairs(value) do
            keys[#keys + 1] = key
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)

        for _, key in ipairs(keys) do
            checksum = _FingerprintAppend(checksum, key)
            checksum = _FingerprintValue(checksum, value[key])
        end
        return checksum
    end

    if valueType == "boolean" then
        return _FingerprintAppend(checksum, value and "true" or "false")
    end

    return _FingerprintAppend(checksum, value)
end

local function ComputeFingerprintFromFields(timestamp, author, counter, eventType, eventData)
    local checksum = 5381
    checksum = _FingerprintAppend(checksum, "timestamp")
    checksum = _FingerprintValue(checksum, tonumber(timestamp) or 0)
    checksum = _FingerprintAppend(checksum, "author")
    checksum = _FingerprintValue(checksum, author or "")
    checksum = _FingerprintAppend(checksum, "counter")
    checksum = _FingerprintValue(checksum, tonumber(counter) or 0)
    checksum = _FingerprintAppend(checksum, "eventType")
    checksum = _FingerprintValue(checksum, eventType or "")
    checksum = _FingerprintAppend(checksum, "data")
    checksum = _FingerprintValue(checksum, eventData or {})
    return checksum
end

local LootLog = {}
LootLog.__index = LootLog

-- Integrity windows are re-checked on every heartbeat, and most of them have
-- not changed. A window checksum depends only on its rows, so it is remembered
-- under the rows themselves and needs no invalidation: a changed row is a
-- different key. Two generations bound the memory.
local ROW_MEMO_GENERATION_BYTES = 2 * 1024 * 1024
local rowMemo, previousRowMemo, rowMemoBytes = {}, {}, 0

-- A key is every row's length, then every row. The header holds only digits and
-- commas, so two different row sequences never share a key, whatever the rows
-- contain. Length texts are kept so a key formats no numbers after first use.
local lengthText = setmetatable({}, {
    __index = function(texts, length)
        texts[length] = tostring(length)
        return texts[length]
    end,
})
local keyLengths = {}

local function RowsKey(rows)
    local count = #rows
    for i = 1, count do
        keyLengths[i] = lengthText[#rows[i]]
    end
    return table.concat(keyLengths, ",", 1, count) .. ":" .. table.concat(rows)
end

-- Checksum of the rows in sorted order. May leave `rows` in any order.
function LootLog.RowsChecksum(rows)
    local key = RowsKey(rows)
    local checksum = rowMemo[key]
    if checksum then
        return checksum
    end
    checksum = previousRowMemo[key]
    if not checksum then
        table.sort(rows)
        checksum = 5381
        for i = 1, #rows do
            checksum = RollChecksum(checksum, rows[i])
        end
    end
    if rowMemoBytes >= ROW_MEMO_GENERATION_BYTES then
        previousRowMemo, rowMemo, rowMemoBytes = rowMemo, {}, 0
    end
    rowMemo[key] = checksum
    rowMemoBytes = rowMemoBytes + #key
    return checksum
end

function LootLog.IsSequentialCounter(counter)
    return type(counter) == "number" and counter >= 1 and counter == math.floor(counter)
end

function LootLog.IsExternalLogTable(t)
    return type(t) == "table" and type(t._externalId) == "string" and t._externalId ~= ""
end

function LootLog.ExtractItemString(link)
    if type(link) ~= "string" or link == "" then
        return nil
    end
    local itemString = link:match("(item:[%-%d:]+)")
    if type(itemString) == "string" and itemString ~= "" then
        return itemString
    end
    return nil
end

function LootLog.ExtractItemHyperlink(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local colored = text:match("(|c%x+|Hitem:[^|]+|h.-|h|r)")
    if colored then
        return colored
    end
    local plain = text:match("(|Hitem:[^|]+|h.-|h)")
    if plain then
        return plain
    end
    return LootLog.ExtractItemString(text)
end

-- Inner item token for SetItemRef. Chat-frame clicks pass the payload between
-- |H and |h (for example item:12345:...), not the colored display string.
function LootLog.ExtractItemRef(text)
    if type(text) ~= "string" or text == "" then
        return nil
    end
    local fromHyperlink = text:match("|H(item:[^|]+)|h")
    if type(fromHyperlink) == "string" and fromHyperlink ~= "" then
        return fromHyperlink
    end
    return LootLog.ExtractItemString(text)
end

function LootLog.ParseHistoryTimestamp(historyId)
    if type(historyId) ~= "string" or historyId == "" then
        return nil
    end
    local prefix = historyId:match("^(%d+)")
    local timestamp = tonumber(prefix)
    if type(timestamp) == "number" and timestamp > 0 then
        return math.floor(timestamp)
    end
    return nil
end

function LootLog.NormalizePlayerId(nameOrNameRealm)
    if type(nameOrNameRealm) ~= "string" or nameOrNameRealm == "" then
        return nil
    end
    if SF.NameUtil and SF.NameUtil.NormalizeNameRealm then
        return SF.NameUtil.NormalizeNameRealm(nameOrNameRealm)
    end
    return strtrim(nameOrNameRealm)
end

-- External history identities are a narrow exception for RC awards and
-- RCLC bonus rolls. Other event types stay on author:counter ids.
function LootLog.IsExternalHistoryEvent(eventType)
    return eventType == EVENT_TYPES.RC_LOOT_COUNCIL or eventType == EVENT_TYPES.BONUS_ROLL
end

function LootLog.MakeHistoryExternalId(prefix, awarder, historyId, winner, itemLink, owner)
    local normalizedAwarder = LootLog.NormalizePlayerId(awarder)
    local normalizedWinner = LootLog.NormalizePlayerId(winner)
    local itemString = LootLog.ExtractItemString(itemLink)
    local normalizedOwner = LootLog.NormalizePlayerId(owner) or ""
    if type(prefix) ~= "string" or prefix == ""
        or not normalizedAwarder or not normalizedWinner
        or type(historyId) ~= "string" or historyId == ""
        or not itemString then
        return nil
    end
    return table.concat({
        prefix,
        normalizedAwarder,
        historyId,
        normalizedWinner,
        itemString,
        normalizedOwner,
    }, "|")
end

function LootLog.MakeRCAwardExternalId(awarder, historyId, winner, itemLink, owner)
    return LootLog.MakeHistoryExternalId("RCLootCouncil", awarder, historyId, winner, itemLink, owner)
end

function LootLog.MakeBonusRollExternalId(awarder, historyId, winner, itemLink, owner)
    return LootLog.MakeHistoryExternalId("BonusRoll", awarder, historyId, winner, itemLink, owner)
end

function LootLog.BuildRCLootCouncilCanonical(awarder, winner, history)
    if type(history) ~= "table" then
        return nil
    end
    local normalizedAwarder = LootLog.NormalizePlayerId(awarder)
    local normalizedWinner = LootLog.NormalizePlayerId(winner)
    local itemLink = history.lootWon
    if type(itemLink) ~= "string" or itemLink == "" then
        return nil
    end
    local response = history.response
    if type(response) ~= "string" or strtrim(response) == "" then
        return nil
    end
    local rcAwardId = history.id
    if type(rcAwardId) ~= "string" or rcAwardId == "" then
        return nil
    end
    local awardKey = LootLog.MakeRCAwardExternalId(normalizedAwarder, rcAwardId, normalizedWinner, itemLink, history.owner)
    if not awardKey then
        return nil
    end
    local timestamp = LootLog.ParseHistoryTimestamp(rcAwardId)
    if not timestamp then
        return nil
    end
    return {
        awarder = normalizedAwarder,
        winner = normalizedWinner,
        itemLink = itemLink,
        response = response,
        rcAwardId = rcAwardId,
        owner = LootLog.NormalizePlayerId(history.owner),
        itemString = LootLog.ExtractItemString(itemLink),
        responseId = history.responseID,
        typeCode = history.typeCode,
        equipLoc = history.equipLoc,
        isAwardReason = history.isAwardReason and true or false,
        timestamp = timestamp,
        awardKey = awardKey,
    }
end

function LootLog.BuildRCLootCouncilEventData(canonical)
    if type(canonical) ~= "table" then
        return nil
    end
    return {
        member = canonical.winner,
        itemLink = canonical.itemLink,
        response = canonical.response,
        rcAwardId = canonical.rcAwardId,
        awardKey = canonical.awardKey,
        itemString = canonical.itemString,
        owner = canonical.owner,
        responseId = canonical.responseId,
        isAwardReason = canonical.isAwardReason and true or false,
        typeCode = canonical.typeCode,
        equipLoc = canonical.equipLoc,
    }
end

function LootLog.IsBonusRollHistory(history)
    return type(history) == "table" and history.responseID == "BONUS_ROLL"
end

function LootLog.BuildBonusRollCanonical(awarder, winner, history)
    if type(history) ~= "table" or not LootLog.IsBonusRollHistory(history) then
        return nil
    end
    local normalizedAwarder = LootLog.NormalizePlayerId(awarder)
    local normalizedWinner = LootLog.NormalizePlayerId(winner)
    local itemLink = history.lootWon
    if type(itemLink) ~= "string" or itemLink == "" then
        return nil
    end
    local rcAwardId = history.id
    if type(rcAwardId) ~= "string" or rcAwardId == "" then
        return nil
    end
    local awardKey = LootLog.MakeBonusRollExternalId(normalizedAwarder, rcAwardId, normalizedWinner, itemLink, history.owner)
    if not awardKey then
        return nil
    end
    local timestamp = LootLog.ParseHistoryTimestamp(rcAwardId)
    if not timestamp then
        return nil
    end
    local itemString = LootLog.ExtractItemString(itemLink)
    if type(itemString) ~= "string" or itemString == "" then
        return nil
    end
    return {
        awarder = normalizedAwarder,
        winner = normalizedWinner,
        itemLink = itemLink,
        itemString = itemString,
        rcAwardId = rcAwardId,
        owner = LootLog.NormalizePlayerId(history.owner),
        responseId = "BONUS_ROLL",
        timestamp = timestamp,
        awardKey = awardKey,
    }
end

function LootLog.BuildBonusRollEventData(canonical)
    if type(canonical) ~= "table" then
        return nil
    end
    return {
        member = canonical.winner,
        itemLink = canonical.itemLink,
        itemString = canonical.itemString,
        rcAwardId = canonical.rcAwardId,
        awardKey = canonical.awardKey,
        owner = canonical.owner,
        responseId = "BONUS_ROLL",
    }
end

-- Constructor for creating a new log entry
-- @param eventType string Type of event (from EVENT_TYPES)
-- @param eventData table Data associated with the event
-- @param opts table|nil optional:
--     opts.author string override author (used for imports / special cases)
--     opts.counter number override counter (used for imports / special cases)
--     opts.timestamp number override timestamp (used for imports)
--     opts.profile LootProfile owning profile for permission and counters
--     opts.skipPermission boolean bypass admin check (used for profile creation/import)
-- @return LootLog instance or nil if failed
function LootLog.new(eventType, eventData, opts)
    opts = opts or {}

    local owningProfile = opts.profile
    if not owningProfile and not opts.skipPermission then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "Owning profile is required to create a loot log entry")
        end
        return nil
    end

    -- Permission enforcement
    if not opts.skipPermission then
        local ap = owningProfile
        local Imp = SF.LootHelperImpersonation
        local isAdmin
        if Imp and Imp.IsEffectiveLocalAdmin then
            isAdmin = Imp:IsEffectiveLocalAdmin(ap)
        else
            isAdmin = ap and ap.IsCurrentUserAdmin and ap:IsCurrentUserAdmin()
        end
        if not ap or (not Imp and not ap.IsCurrentUserAdmin) then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "Owning profile missing or IsCurrentUserAdmin not found; cannot create log entry")
            end
            return nil
        end

        local isLootMode = eventType == EVENT_TYPES.LOOT_MODE_CHANGE
        local isOwner
        if type(ap.IsCurrentUserEffectiveOwner) == "function" then
            isOwner = ap:IsCurrentUserEffectiveOwner()
            if Imp and Imp.IsEffectiveLocalOwner and ap.IsCurrentUserOwner and ap:IsCurrentUserOwner() then
                isOwner = Imp:IsEffectiveLocalOwner(ap)
            elseif Imp and Imp.IsActive and Imp:IsActive() then
                isOwner = false
            end
        elseif Imp and Imp.IsEffectiveLocalOwner then
            isOwner = Imp:IsEffectiveLocalOwner(ap)
        else
            isOwner = type(ap.IsCurrentUserOwner) == "function" and ap:IsCurrentUserOwner()
        end

        local isRelationship = eventType == EVENT_TYPES.CHARACTER_LINK
            or eventType == EVENT_TYPES.CHARACTER_UNLINK
        if isLootMode then
            if not isOwner then
                if SF.Debug then
                    SF.Debug:Warn("LOOTLOG", "Current user is not an effective owner; cannot change loot mode")
                end
                return nil
            end
        elseif isRelationship then
            if not isAdmin then
                if SF.Debug then
                    SF.Debug:Warn("LOOTLOG", "Current user is not an admin; cannot create log entry")
                end
                return nil
            end
            local Identity = SF.LootHelperIdentity
            local owner = (ap.GetOwnerId and ap:GetOwnerId()) or ap._owner
            local logs = (ap.GetLootLogs and ap:GetLootLogs()) or ap._lootLogs or {}
            local touchesOwner = false
            if Identity and Identity.PreOpTouchesOwner then
                touchesOwner = Identity.PreOpTouchesOwner(logs, eventType, eventData, owner)
            elseif ap.IsEffectiveOwner then
                if eventType == EVENT_TYPES.CHARACTER_LINK then
                    touchesOwner = ap:IsEffectiveOwner(eventData.memberA) or ap:IsEffectiveOwner(eventData.memberB)
                else
                    touchesOwner = ap:IsEffectiveOwner(eventData.member)
                end
            end
            if touchesOwner and not isOwner then
                if SF.Debug then
                    SF.Debug:Warn("LOOTLOG", "Current user is not an effective owner; cannot change the owner's linked identity")
                end
                return nil
            end
        elseif not isAdmin then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "Current user is not an admin; cannot create log entry")
            end
            return nil
        end
    end

    -- Validate event type
    if not EVENT_TYPES[eventType] then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "Invalid event type provided: %s", tostring(eventType))
        end
        return nil
    end

    -- Validate eventData keys
    local template = EVENT_DATA_TEMPLATES[eventType]
    for key, _ in pairs(template) do
        if eventData[key] == nil then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "Missing event data key '%s' for event type '%s'", tostring(key), tostring(eventType))
            end
            return nil
        end
    end

    -- Additional validation based on event type
    if eventType == EVENT_TYPES.POINT_CHANGE then
        if not SF.LootLogValidators.ValidatePointChangeData(eventData, POINT_CHANGE_TYPES, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.ARMOR_CHANGE then
        if not SF.LootLogValidators.ValidateArmorChangeData(eventData, ARMOR_ACTIONS, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.ROLE_CHANGE then
        if not SF.LootLogValidators.ValidateRoleChangeData(eventData, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.POINT_NAME_CHANGE then
        if not SF.LootLogValidators.ValidatePointNameChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.PROFILE_NAME_CHANGE then
        if not SF.LootLogValidators.ValidateProfileNameChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.SAFEMODE_CHANGE then
        if not SF.LootLogValidators.ValidateSafemodeChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.SAFEMODE_ON_COMBAT_CHANGE then
        if not SF.LootLogValidators.ValidateSafemodeOnCombatChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.ADMIN_ADDED then
        if not SF.LootLogValidators.ValidateAdminAddedData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.ADMIN_REMOVED then
        if not SF.LootLogValidators.ValidateAdminRemovedData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.MAIN_SWAP then
        if not SF.LootLogValidators.ValidateMainSwapData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.CHARACTER_LINK then
        if not SF.LootLogValidators.ValidateCharacterLinkData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.CHARACTER_UNLINK then
        if not SF.LootLogValidators.ValidateCharacterUnlinkData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.LOOT_MODE_CHANGE then
        if not SF.LootLogValidators.ValidateLootModeChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.REWARD_POT_CONFIG_CHANGE then
        if not SF.LootLogValidators.ValidateRewardPotConfigChangeData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.REWARD_POT_CHANGE then
        if not SF.LootLogValidators.ValidateRewardPotChangeData(eventData, POINT_CHANGE_TYPES) then
            return nil
        end
    elseif eventType == EVENT_TYPES.ATTENDANCE_CHANGE then
        if not SF.LootLogValidators.ValidateAttendanceChangeData(eventData, POINT_CHANGE_TYPES, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.RAID_CHECK_PRESENCE then
        if not SF.LootLogValidators.ValidateRaidCheckPresenceData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.RC_LOOT_COUNCIL then
        if not SF.LootLogValidators.ValidateRCLootCouncilData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.BONUS_ROLL then
        if not SF.LootLogValidators.ValidateBonusRollData(eventData) then
            return nil
        end
    elseif eventType == EVENT_TYPES.SPEC_CHANGE then
        if not SF.LootLogValidators.ValidateSpecChangeData(eventData, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.BIS_OUTCOME then
        if not SF.LootLogValidators.ValidateBisOutcomeData(eventData, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.BIS_OVERRIDE then
        if not SF.LootLogValidators.ValidateBisOverrideData(eventData, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.MANUAL_AWARD then
        if not SF.LootLogValidators.ValidateManualAwardData(eventData, owningProfile) then
            return nil
        end
    elseif eventType == EVENT_TYPES.MANUAL_AWARD_REVERSE then
        if not SF.LootLogValidators.ValidateManualAwardReverseData(eventData, owningProfile) then
            return nil
        end
    end

    -- Snapshot contemporaneous author heads before this event allocates a counter.
    local isIdentityArmor = eventType == EVENT_TYPES.ARMOR_CHANGE and eventData.scope == "identity"
    local needsPreOp = eventType == EVENT_TYPES.CHARACTER_LINK
        or eventType == EVENT_TYPES.CHARACTER_UNLINK
        or isIdentityArmor
        or eventType == EVENT_TYPES.SPEC_CHANGE
        or eventType == EVENT_TYPES.BIS_OUTCOME
        or eventType == EVENT_TYPES.BIS_OVERRIDE
        or eventType == EVENT_TYPES.MANUAL_AWARD
        or eventType == EVENT_TYPES.MANUAL_AWARD_REVERSE
    if needsPreOp then
        if type(eventData.preOpAuthorMax) ~= "table" or #eventData.preOpAuthorMax == 0 then
            local Identity = SF.LootHelperIdentity
            if Identity and Identity.SnapshotPreOpAuthorMax then
                eventData.preOpAuthorMax = Identity.SnapshotPreOpAuthorMax(owningProfile)
            else
                eventData.preOpAuthorMax = {}
            end
        end
        if eventType == EVENT_TYPES.CHARACTER_LINK then
            if not SF.LootLogValidators.ValidateCharacterLinkData(eventData) then
                return nil
            end
        elseif eventType == EVENT_TYPES.CHARACTER_UNLINK then
            if not SF.LootLogValidators.ValidateCharacterUnlinkData(eventData) then
                return nil
            end
        elseif isIdentityArmor then
            if not SF.LootLogValidators.ValidateArmorChangeData(eventData, ARMOR_ACTIONS, owningProfile) then
                return nil
            end
        elseif eventType == EVENT_TYPES.SPEC_CHANGE then
            if not SF.LootLogValidators.ValidateSpecChangeData(eventData, owningProfile) then
                return nil
            end
        elseif eventType == EVENT_TYPES.BIS_OUTCOME then
            if not SF.LootLogValidators.ValidateBisOutcomeData(eventData, owningProfile) then
                return nil
            end
        elseif eventType == EVENT_TYPES.BIS_OVERRIDE then
            if not SF.LootLogValidators.ValidateBisOverrideData(eventData, owningProfile) then
                return nil
            end
        elseif eventType == EVENT_TYPES.MANUAL_AWARD then
            if not SF.LootLogValidators.ValidateManualAwardData(eventData, owningProfile) then
                return nil
            end
        elseif eventType == EVENT_TYPES.MANUAL_AWARD_REVERSE then
            if not SF.LootLogValidators.ValidateManualAwardReverseData(eventData, owningProfile) then
                return nil
            end
        end
    end

    local timestamp = opts.timestamp or GetServerTime()
    local author = opts.author or SF:GetPlayerFullIdentifier()
    local externalId = opts.externalId
    local isExternal = type(externalId) == "string" and externalId ~= ""

    -- External IDs are a narrow exception for RC awards and RCLC bonus rolls.
    if isExternal then
        if not LootLog.IsExternalHistoryEvent(eventType) then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "externalId is only valid for RC_LOOT_COUNCIL and BONUS_ROLL")
            end
            return nil
        end
        if type(eventData.awardKey) ~= "string" or eventData.awardKey == "" then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "external history logs require data.awardKey")
            end
            return nil
        end
        if externalId ~= eventData.awardKey then
            if SF.Debug then
                SF.Debug:Warn("LOOTLOG", "externalId must match data.awardKey")
            end
            return nil
        end
    elseif LootLog.IsExternalHistoryEvent(eventType) then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "RC_LOOT_COUNCIL and BONUS_ROLL logs require an externalId")
        end
        return nil
    end

    -- Counter allocation: must be per-profile per-author to avoid collisions.
    -- External RC awards use sentinel counter 0 and never allocate a sequence.
    local counter = opts.counter
    if isExternal then
        counter = 0
    elseif type(counter) ~= "number" then
        local ap = owningProfile
        if ap and ap.AllocateNextCounter then
            counter = ap:AllocateNextCounter(author)
        end
    end

    if type(counter) ~= "number" then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "No counter available. Pass opts.counter or ensure the owning profile supports AllocateNextCounter().")
        end
        return nil
    end

    if isExternal then
        counter = 0
    elseif not LootLog.IsSequentialCounter(counter) then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "Ordinary logs require a positive integer counter")
        end
        return nil
    end

    local instance = setmetatable({}, LootLog)
    instance._timestamp = timestamp
    instance._author = author
    instance._counter = counter
    instance._eventType = eventType
    instance._data = eventData
    if isExternal then
        instance._externalId = externalId
        instance._id = externalId
    else
        instance._id = GenerateLogID(author, counter)
    end
    instance._fingerprint = ComputeFingerprintFromFields(timestamp, author, counter, eventType, eventData)

    if SF.Debug then
        SF.Debug:Verbose("LOOTLOG", "Created log %s: %s", instance._id, instance._eventType)
    end

    return instance
end

-- Constructor for creating a log entry from serialized data
-- @param serializedData string Base64 encoded CBOR serialized log data
-- @return LootLog instance or nil if failed
function LootLog.newFromSerialized(serializedData)
    if type(serializedData) ~= "string" or serializedData == "" then
        return nil
    end

    local decoded = C_EncodingUtil.DecodeBase64(serializedData)
    if not decoded then return nil end

    local ok, t = pcall(C_EncodingUtil.DeserializeCBOR, decoded)
    if not ok or type(t) ~= "table" then return nil end

    local log, err = LootLog.FromTable(t, { allowUnknownEventType = true })
    if not log and SF.Debug then
        SF.Debug:Warn("LOOTLOG", "FromTable failed: %s", tostring(err))
    end

    return log
end

-- ============================================================================
-- Getter Methods
-- ============================================================================

-- Functionn to get event data template for a given event type
-- @param eventType string Type of event (from EVENT_TYPES)
-- @return table|nil event data template or nil if unknown event type
function LootLog.GetEventDataTemplate(eventType)
    if not EVENT_DATA_TEMPLATES[eventType] then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "Unknown event type for template: %s", tostring(eventType))
        end
        return nil
    end

    local function copyValue(value)
        if type(value) ~= "table" then
            return value
        end
        local copy = {}
        for nestedKey, nestedValue in pairs(value) do
            copy[nestedKey] = copyValue(nestedValue)
        end
        return copy
    end

    local template = {}
    for key, value in pairs(EVENT_DATA_TEMPLATES[eventType]) do
        template[key] = copyValue(value)
    end
    return template
end

function LootLog.GetPointChangeAmount(eventData)
    if type(eventData) ~= "table" then
        return DEFAULT_POINT_CHANGE_AMOUNT
    end

    local amount = tonumber(eventData.amount)
    if amount and amount > 0 then
        return amount
    end

    return DEFAULT_POINT_CHANGE_AMOUNT
end

function LootLog.GetAttendanceChangeAmount(eventData)
    if type(eventData) ~= "table" then
        return 1
    end

    local amount = tonumber(eventData.amount)
    if amount and amount > 0 then
        return amount
    end

    return 1
end

function LootLog.GetRewardPotChangeAmount(eventData)
    if type(eventData) ~= "table" then
        return 0
    end

    local amount = math.floor(tonumber(eventData.amount) or 0)
    if amount < 0 then
        return 0
    end
    return amount
end

-- Function to get the Unique ID of this log entry
-- @return string log ID
function LootLog:GetID()
    return self._id
end

-- Function to get the timestamp of this log entry
-- @return number timestamp
function LootLog:GetTimestamp()
    return self._timestamp
end

-- Function to get the author of this log entry
-- @return string author
function LootLog:GetAuthor()
    return self._author
end

-- Function to get the counter of this log entry
-- @return number counter
function LootLog:GetCounter()
    return self._counter
end

-- Function to get the deterministic content fingerprint of this log entry
-- @return number fingerprint
function LootLog:GetFingerprint()
    if type(self._fingerprint) ~= "number" then
        self._fingerprint = ComputeFingerprintFromFields(
            self._timestamp,
            self._author,
            self._counter,
            self._eventType,
            self._data
        )
    end
    return self._fingerprint
end

-- Function to get the event type of this log entry
-- @return string event type
function LootLog:GetEventType()
    return self._eventType
end

-- Function to get the event data of this log entry
-- @return table event data
function LootLog:GetEventData()
    return self._data
end

-- Function to serialize this log entry to a Base64 encoded CBOR string
-- @return string|nil serialized data or nil if failed
function LootLog:GetSerializedData()
    local t = self:ToTable()

    local ok, cborData = pcall(C_EncodingUtil.SerializeCBOR, t)
    if not ok or not cborData then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "SerializeCBOR failed for %s", tostring(self._id))
        end
        return nil
    end

    local encoded = C_EncodingUtil.EncodeBase64(cborData)
    if not encoded then
        if SF.Debug then
            SF.Debug:Warn("LOOTLOG", "EncodeBase64 failed for %s", tostring(self._id))
        end
        return nil
    end

    return encoded
end

-- Function Convert this log to a network-safe plain table.
-- Goal: single source of truth for wire format.
-- @param none
-- @return table logTable Plain table representation of the log
function LootLog:ToTable()
    local t = {
        version     = LOG_FORMAT_VERSION,
        _id         = self._id,
        _timestamp  = self._timestamp,
        _author     = self._author,
        _counter    = self._counter,
        _eventType  = self._eventType,
        _data       = self._data,
        _fingerprint= self:GetFingerprint(),
    }
    if type(self._externalId) == "string" and self._externalId ~= "" then
        t._externalId = self._externalId
    end
    return t
end

-- Function Validate a log wire table (structural validation).
-- @param t table logTable Plain table representation of the log
-- @param opts table|nil optional:
--     opts.allowUnknownEventType boolean (defaul true)
-- @return boolean ok
-- @return string|nil errMsg
function LootLog.ValidateTable(t, opts)
    opts = opts or {}
    local allowUnknown  = (opts.allowUnknownEventType ~= false)

    if type(t) ~= "table" then return false, "log is not a table" end
    if type(t.version) ~= "number" then return false, "log.version must be a number" end
    if t.version ~= LOG_FORMAT_VERSION then
        return false, ("unsupported log version %s (expected %s)"):format(tostring(t.version), tostring(LOG_FORMAT_VERSION))
    end
    if type(t._id) ~= "string" or t._id == "" then return false, "log._id must be a non-empty string" end
    if type(t._timestamp) ~= "number" then return false, "log._timestamp must be a number" end
    if type(t._author) ~= "string" or t._author == "" then return false, "log._author must be a non-empty string" end
    if type(t._eventType) ~= "string" or t._eventType == "" then
        return false, "log._eventType must be a non-empty string"
    end
    if type(t._data) ~= "table" then return false, "log._data must be a table" end

    local isExternal = LootLog.IsExternalLogTable(t)
    if isExternal then
        if not LootLog.IsExternalHistoryEvent(t._eventType) then
            return false, "external logs are only valid for RC_LOOT_COUNCIL and BONUS_ROLL"
        end
        if t._id ~= t._externalId then
            return false, "log._id must match _externalId"
        end
        if type(t._counter) ~= "number" or t._counter ~= 0 then
            return false, "external log._counter must be 0"
        end
        if type(t._data.awardKey) ~= "string" or t._data.awardKey == "" then
            return false, "external history log requires data.awardKey"
        end
        if t._externalId ~= t._data.awardKey then
            return false, "log._externalId must match data.awardKey"
        end
    else
        if LootLog.IsExternalHistoryEvent(t._eventType) then
            return false, "RC_LOOT_COUNCIL and BONUS_ROLL logs must use an external id"
        end
        if type(t._counter) ~= "number" or t._counter < 1 or t._counter ~= math.floor(t._counter) then
            return false, "log._counter must be a positive integer"
        end
        local expectedId = ("%s:%d"):format(t._author, t._counter)
        if t._id ~= expectedId then
            return false, ("log._id mismatch (expected %s, got %s)"):format(expectedId, tostring(t._id))
        end
    end

    local computedFingerprint = ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, t._data)
    if opts.requireFingerprint and type(t._fingerprint) ~= "number" then
        return false, "log._fingerprint is required"
    end
    if t._fingerprint ~= nil then
        if type(t._fingerprint) ~= "number" then
            return false, "log._fingerprint must be a number when provided"
        end
        if t._fingerprint ~= computedFingerprint then
            if opts.allowMainSwapFingerprintNormalize and LootLog.TryNormalizeMainSwapStaleFingerprintTable(t, opts.mainSwapLineage) then
                computedFingerprint = t._fingerprint
            elseif opts.allowMainSwapFingerprintNormalize
                and LootLog.TryNormalizeOrphanRewriteStaleFingerprintTable(t, opts.orphanRewriteCandidates)
            then
                computedFingerprint = t._fingerprint
            else
                return false, ("log._fingerprint mismatch (expected %s, got %s)"):format(
                    tostring(computedFingerprint),
                    tostring(t._fingerprint)
                )
            end
        end
    end

    -- Semantic enforcement (off by default for forward compatibility)
    if not allowUnknown  then
        if not EVENT_TYPES[t._eventType] then
            return false, ("unknown event type %s"):format(tostring(t._eventType))
        end
    end

    -- Known item-aware events still fail closed at the import boundary even
    -- when unknown event types are otherwise permitted. Genuinely unknown
    -- future event types remain forward-compatible when allowUnknownEventType.
    if t._eventType == EVENT_TYPES.SPEC_CHANGE then
        local specId = tonumber(t._data and t._data.specId)
        local SpecWeapons = SF.LootHelperBis and SF.LootHelperBis.SpecWeapons
        if not specId or specId < 1 or specId ~= math.floor(specId) then
            return false, "SPEC_CHANGE specId is invalid"
        end
        if not (SpecWeapons and SpecWeapons.IsKnownSpec and SpecWeapons.IsKnownSpec(specId)) then
            return false, "SPEC_CHANGE specId is not a supported Retail specialization"
        end
        if opts.profile and SF.LootLogValidators.ValidateSpecChangeData then
            if not SF.LootLogValidators.ValidateSpecChangeData(t._data, opts.profile) then
                return false, "SPEC_CHANGE spec does not belong to the member's class"
            end
        end
    elseif t._eventType == EVENT_TYPES.BIS_OVERRIDE then
        if SF.LootLogValidators.ValidateBisOverrideData
            and not SF.LootLogValidators.ValidateBisOverrideData(t._data, opts.profile)
        then
            return false, "BIS_OVERRIDE data is invalid"
        end
    elseif t._eventType == EVENT_TYPES.BONUS_ROLL then
        if SF.LootLogValidators.ValidateBonusRollData
            and not SF.LootLogValidators.ValidateBonusRollData(t._data)
        then
            return false, "BONUS_ROLL data is invalid"
        end
    elseif t._eventType == EVENT_TYPES.BIS_OUTCOME then
        if SF.LootLogValidators.ValidateBisOutcomeData
            and not SF.LootLogValidators.ValidateBisOutcomeData(t._data, opts.profile)
        then
            return false, "BIS_OUTCOME data is invalid"
        end
    elseif t._eventType == EVENT_TYPES.MANUAL_AWARD then
        if SF.LootLogValidators.ValidateManualAwardData
            and not SF.LootLogValidators.ValidateManualAwardData(t._data, opts.profile)
        then
            return false, "MANUAL_AWARD data is invalid"
        end
    elseif t._eventType == EVENT_TYPES.MANUAL_AWARD_REVERSE then
        if SF.LootLogValidators.ValidateManualAwardReverseData
            and not SF.LootLogValidators.ValidateManualAwardReverseData(t._data, opts.profile)
        then
            return false, "MANUAL_AWARD_REVERSE data is invalid"
        end
    elseif t._eventType == EVENT_TYPES.RAID_CHECK_PRESENCE then
        -- Probe a copy so import validation cannot rewrite fingerprinted lists.
        if SF.LootLogValidators.ValidateRaidCheckPresenceData
            and not SF.LootLogValidators.ValidateRaidCheckPresenceData(t._data, { mutate = false })
        then
            return false, "RAID_CHECK_PRESENCE data is invalid"
        end
    end

    return true, nil
end

-- Function Create a LootLog instance from a wire table.
-- @param t table logTable Plain table representation of the log
-- @param opts table|nil optional:
--     opts.allowUnknownEventType boolean (defaul true)
-- @return LootLog|nil instance
-- @return string|nil errMsg
function LootLog.FromTable(t, opts)
    local ok, errMsg = LootLog.ValidateTable(t, opts)
    if not ok then return nil, errMsg end

    -- Build without permission checks since this is deserialization/import
    local instance = setmetatable({}, LootLog)
    instance._id        = t._id
    instance._timestamp = t._timestamp
    instance._author    = t._author
    instance._counter   = t._counter
    instance._eventType = t._eventType
    instance._data      = t._data
    if LootLog.IsExternalLogTable(t) then
        instance._externalId = t._externalId
    end
    instance._fingerprint = t._fingerprint or ComputeFingerprintFromFields(
        t._timestamp,
        t._author,
        t._counter,
        t._eventType,
        t._data
    )

    return instance, nil
end

function LootLog.ComputeFingerprintFromTable(t)
    if type(t) ~= "table" then return nil end
    return ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, t._data)
end

local function CopyEventData(data)
    local copy = {}
    if type(data) ~= "table" then
        return copy
    end
    for key, value in pairs(data) do
        copy[key] = value
    end
    return copy
end

function LootLog.TryNormalizeMainSwapStaleFingerprintTable(t, lineage)
    if type(t) ~= "table" then
        return false
    end
    if LootLog.IsExternalLogTable(t) or LootLog.IsExternalHistoryEvent(t._eventType) then
        return false
    end
    if type(t._fingerprint) ~= "number" then
        return false
    end
    if type(t._data) ~= "table" or type(t._data.member) ~= "string" then
        return false
    end
    if type(lineage) ~= "table" or #lineage == 0 then
        return false
    end
    local computed = ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, t._data)
    if computed == t._fingerprint then
        return false
    end
    local Identity = SF.LootHelperIdentity
    if not Identity or not Identity.MainSwapAncestors then
        return false
    end
    local ancestors = Identity.MainSwapAncestors(lineage, t._data.member)
    for i = 1, #ancestors do
        local candidate = ancestors[i]
        if candidate and candidate ~= t._data.member then
            local trial = CopyEventData(t._data)
            trial.member = candidate
            local trialFp = ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, trial)
            if trialFp == t._fingerprint then
                t._fingerprint = computed
                return true
            end
        end
    end
    return false
end

function LootLog.TryNormalizeMainSwapStaleFingerprint(log, lineage)
    if type(log) ~= "table" then
        return false
    end
    if type(log._externalId) == "string" and log._externalId ~= "" then
        return false
    end
    local eventType = log.GetEventType and log:GetEventType() or log._eventType
    if LootLog.IsExternalHistoryEvent(eventType) then
        return false
    end
    if type(log._fingerprint) ~= "number" then
        return false
    end
    local data = log.GetEventData and log:GetEventData() or log._data
    if type(data) ~= "table" or type(data.member) ~= "string" then
        return false
    end
    if type(lineage) ~= "table" or #lineage == 0 then
        return false
    end
    local timestamp = log.GetTimestamp and log:GetTimestamp() or log._timestamp
    local author = log.GetAuthor and log:GetAuthor() or log._author
    local counter = log.GetCounter and log:GetCounter() or log._counter
    local computed = ComputeFingerprintFromFields(timestamp, author, counter, eventType, data)
    if computed == log._fingerprint then
        return false
    end
    local Identity = SF.LootHelperIdentity
    if not Identity or not Identity.MainSwapAncestors then
        return false
    end
    local ancestors = Identity.MainSwapAncestors(lineage, data.member)
    for i = 1, #ancestors do
        local candidate = ancestors[i]
        if candidate and candidate ~= data.member then
            local trial = CopyEventData(data)
            trial.member = candidate
            local trialFp = ComputeFingerprintFromFields(timestamp, author, counter, eventType, trial)
            if trialFp == log._fingerprint then
                log._fingerprint = computed
                return true
            end
        end
    end
    if SF.Debug then
        SF.Debug:Warn("LOOTLOG", "Unrelated sequential fingerprint mismatch left unnormalized (id=%s)", tostring(log._id))
    end
    return false
end

function LootLog.TryNormalizeOrphanRewriteStaleFingerprintTable(t, candidates)
    if type(t) ~= "table" then
        return false
    end
    if LootLog.IsExternalLogTable(t) or LootLog.IsExternalHistoryEvent(t._eventType) then
        return false
    end
    if type(t._fingerprint) ~= "number" then
        return false
    end
    if type(t._data) ~= "table" or type(t._data.member) ~= "string" then
        return false
    end
    if type(candidates) ~= "table" or #candidates == 0 then
        return false
    end
    local computed = ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, t._data)
    if computed == t._fingerprint then
        return false
    end
    local current = t._data.member
    local matchCount = 0
    local seen = {}
    for i = 1, #candidates do
        local candidate = candidates[i]
        if type(candidate) == "string" and candidate ~= "" then
            local seenKey = string.lower(candidate)
            if not seen[seenKey] and candidate ~= current then
                seen[seenKey] = true
                local trial = CopyEventData(t._data)
                trial.member = candidate
                local trialFp = ComputeFingerprintFromFields(t._timestamp, t._author, t._counter, t._eventType, trial)
                if trialFp == t._fingerprint then
                    matchCount = matchCount + 1
                    if matchCount > 1 then
                        return false
                    end
                end
            end
        end
    end
    if matchCount ~= 1 then
        return false
    end
    t._fingerprint = computed
    return true
end

function LootLog.TryNormalizeOrphanRewriteStaleFingerprint(log, candidates)
    if type(log) ~= "table" then
        return false
    end
    if type(log._externalId) == "string" and log._externalId ~= "" then
        return false
    end
    local eventType = log.GetEventType and log:GetEventType() or log._eventType
    if LootLog.IsExternalHistoryEvent(eventType) then
        return false
    end
    local t = {
        _fingerprint = log._fingerprint,
        _timestamp = log.GetTimestamp and log:GetTimestamp() or log._timestamp,
        _author = log.GetAuthor and log:GetAuthor() or log._author,
        _counter = log.GetCounter and log:GetCounter() or log._counter,
        _eventType = eventType,
        _data = log.GetEventData and log:GetEventData() or log._data,
    }
    if not LootLog.TryNormalizeOrphanRewriteStaleFingerprintTable(t, candidates) then
        return false
    end
    log._fingerprint = t._fingerprint
    return true
end

-- ============================================================================
-- Export to Namespace
-- ============================================================================
SF.LootLog = LootLog
SF.LootLogEventTypes = EVENT_TYPES
SF.LootLogPointChangeTypes = POINT_CHANGE_TYPES
SF.LootLogArmorActions = ARMOR_ACTIONS
SF.LootLogBisOutcomes = BIS_OUTCOMES
SF.LootLogBisBindings = BIS_BINDINGS
SF.LootLogBisOverrideActions = BIS_OVERRIDE_ACTIONS
