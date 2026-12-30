-- Work-count and invalidation tests for roster equipment readiness and member
-- lookup, using production RaidCheck, Policy, Profiles and RosterModel.
-- Run from the repository root: lua5.1 tests/lua/roster_readiness_cache_tests.lua
-- Counts are harness work counts, not Retail timings.

local failures, passes = 0, 0
local function check(cond, message)
    if cond then
        passes = passes + 1
        io.stdout:write("ok: " .. message .. "\n")
    else
        failures = failures + 1
        io.stderr:write("FAIL: " .. message .. "\n")
    end
end
local function eq(actual, expected, message)
    check(actual == expected, string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
end

local PLAYER = "Owner-Garona"
for slot, name in pairs({
    [1] = "HEAD", [2] = "NECK", [3] = "SHOULDER", [5] = "CHEST", [6] = "WAIST", [7] = "LEGS", [8] = "FEET",
    [9] = "WRIST", [10] = "HAND", [11] = "FINGER1", [12] = "FINGER2", [13] = "TRINKET1", [14] = "TRINKET2",
    [15] = "BACK", [16] = "MAINHAND", [17] = "OFFHAND",
}) do
    _G["INVSLOT_" .. name] = slot
end
function strsplit(delimiter, value)
    local out = {}
    for part in (value .. delimiter):gmatch("([^" .. delimiter .. "]*)" .. delimiter) do
        out[#out + 1] = part
    end
    return unpack(out)
end
function strtrim(s) return tostring(s or ""):match("^%s*(.-)%s*$") or "" end
function string.trim(s) return strtrim(s) end
function CreateFrame() return { RegisterEvent = function() end, SetScript = function() end } end
function GetRealmName() return "Garona" end
function IsInRaid() return false end
function GetNumGroupMembers() return 0 end
function UnitName() return "Owner" end
function UnitFullName() return "Owner", "Garona" end
function UnitClass() return "Warrior", "WARRIOR" end
function UnitExists() return true end
function UnitGUID(unit) return unit == "player" and "guid-owner" or nil end
function UnitIsUnit(a, b) return a == b end
function GetTime() return 1000 end
local serverNow = 1700001000
function GetServerTime() serverNow = serverNow + 1; return serverNow end

-- Item links: item:<id>:<enchant>:<gem>:...
local function link(itemId, enchantId, gemId)
    return string.format("|cffa335ee|Hitem:%d:%s:%s:::::::70::::1:1000|h[Item]|h|r",
        itemId, tostring(enchantId or ""), tostring(gemId or ""))
end

local SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 }
local SOCKETED_ITEM = 200001 -- head

local tooltipCalls = 0
local uncached = {}
local tooltipEmpty = {}
function GetItemInfoInstant(itemLink)
    local itemId = tonumber(tostring(itemLink):match("item:(%d+)"))
    local equipLoc = (itemId == 200016) and "INVTYPE_2HWEAPON" or "INVTYPE_CHEST"
    return itemId, "", "", equipLoc, 0, 4, 1
end
C_Item = {
    IsItemDataCachedByID = function(itemId) return not uncached[itemId] end,
    GetItemNumSockets = function() return 0 end,
    GetItemUniquenessByID = function() return true, nil end,
}
C_TooltipInfo = {
    GetHyperlink = function(itemLink)
        tooltipCalls = tooltipCalls + 1
        local itemId = tonumber(itemLink:match("item:(%d+)"))
        if tooltipEmpty[itemId] then return { lines = {} } end
        local lines = { { type = 0, leftText = "Name" } }
        if itemId == SOCKETED_ITEM then
            lines[2] = { type = 3, leftText = "Gem" }
        end
        return { lines = lines }
    end,
}

local playerGear = {}
function GetInventoryItemLink(unit, slot) return unit == "player" and playerGear[slot] or nil end
function GetInventoryItemID(unit, slot)
    local value = GetInventoryItemLink(unit, slot)
    return value and tonumber(value:match("item:(%d+)")) or nil
end
function GetInventoryItemTexture(unit, slot) return GetInventoryItemLink(unit, slot) and 1 or nil end

SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
SpectrumFederationDebugDB = { enabled = false, logs = {} }

local SF = { LootHelperWindow = {} }
for _, m in ipairs({
    "NameUtil", "core", "LootHelper/Members", "LootHelper/LootLogValidators", "LootHelper/LootLogs",
    "LootHelper/JobLane", "LootHelper/Identity", "LootHelper/SpecWeapons", "LootHelper/Bis", "LootHelper/Profiles",
    "LootHelper/Derivation",
    "RaidEquipment/Policy", "RaidEquipment/CheckRun", "RaidCheck", "UI/LootHelper/RosterModel",
}) do
    assert(loadfile("SpectrumFederation/modules/" .. m .. ".lua"))("SpectrumFederation", SF)
end
function SF:GetPlayerFullIdentifier() return PLAYER end
function SF:GetPlayerClass() return "WARRIOR" end

local config = { requireMinimumItemLevel = false }
local activeProfile = { GetRaidCheckConfig = function() return config end }
function SF:GetActiveProfile() return activeProfile end

local RC = SF.RaidCheck

local function gear(overrides)
    local out = {}
    for _, slot in ipairs(SLOTS) do
        local itemId = 200000 + slot
        out[slot] = link(itemId, 7000, itemId == SOCKETED_ITEM and 213000 or nil)
    end
    for slot, value in pairs(overrides or {}) do
        out[slot] = value
    end
    return out
end

local function capture(links, itemLevel)
    local slots = {}
    for slot, value in pairs(links) do
        slots[slot] = {
            link = value,
            itemId = tonumber(value:match("item:(%d+)")),
            texture = 1,
            hasItem = true,
            authoritative = true,
        }
    end
    -- Real captures carry every tracked slot, including an empty off hand.
    slots[17] = slots[17] or { hasItem = false }
    return { slotsByInventory = slots, overallEquippedItemLevel = itemLevel or 700 }
end

local function storeRemote(links, itemLevel)
    local entry = capture(links, itemLevel)
    entry.updatedAt, entry.status = 1000, "ready"
    RC:_StoreInspectCacheEntry(entry, { "Remote-Garona" })
    return entry
end

local function remote()
    tooltipCalls = 0
    local result = RC:GetCachedEquipmentReadiness(nil, "Remote-Garona")
    return result, tooltipCalls
end

local function mine()
    tooltipCalls = 0
    local result = RC:GetCachedEquipmentReadiness("player", PLAYER)
    return result, tooltipCalls
end

local function missing(result)
    return table.concat(result.missing or {}, "|")
end

local function hasMissing(result, text)
    return missing(result):find(text, 1, true) ~= nil
end

-- Unchanged remote gear: scanned once, then reused.
local entry = storeRemote(gear())
local first, firstWork = remote()
check(firstWork > 0, "first readiness scans item tooltips")
check(first.state ~= "unknown", "fixture gear is fully resolved (" .. tostring(first.incompleteReason) .. ")")
local second, secondWork = remote()
eq(secondWork, 0, "unchanged remote gear is not rescanned")
eq(second.state, first.state, "reused observation keeps the readiness state")
eq(missing(second), missing(first), "reused observation keeps the missing list")
check(not hasMissing(first, "Chest Enchant"), "enchanted chest is not reported")

-- A new capture replaces slotsByInventory: enchant change is seen.
entry.slotsByInventory = capture(gear({ [5] = link(200005) })).slotsByInventory
local noEnchant, noEnchantWork = remote()
check(noEnchantWork > 0, "a new inspect capture is rescanned")
check(hasMissing(noEnchant, "Chest Enchant"), "removed enchant is reported")

-- Gem change.
entry.slotsByInventory = capture(gear({ [1] = link(200001, 7000) })).slotsByInventory
local noGem = remote()
check(hasMissing(noGem, "Head Gem"), "removed gem is reported")
entry.slotsByInventory = capture(gear()).slotsByInventory
check(not hasMissing(remote(), "Head Gem"), "restored gem clears the report")

-- Settings verdicts change without rescanning.
config = { requireMinimumItemLevel = true, minimumItemLevel = 710 }
local tooLow, configWork = remote()
eq(configWork, 0, "a settings change does not rescan gear")
eq(tooLow.state, "not_ready", "raised item level requirement applies at once")
entry.overallEquippedItemLevel = 720
local raised, levelWork = remote()
eq(levelWork, 0, "an item level update does not rescan gear")
check(not hasMissing(raised, "Item Level") and missing(raised) ~= missing(tooLow),
    "new overall item level applies at once")
config = { requireMinimumItemLevel = false }

-- Authority invalidation still wins over a cached observation.
remote()
entry.authorityInvalidated = true
eq(remote().state, "unknown", "invalidated inspect entry is not served from cache")
entry.authorityInvalidated = nil

-- Item data that has not loaded must not stick.
local function expectRetry(label, setPending, clearPending)
    entry.slotsByInventory = capture(gear()).slotsByInventory
    setPending()
    remote()
    local _, work = remote()
    check(work > 0, label .. " is rescanned while unresolved")
    clearPending()
    remote()
    local _, after = remote()
    eq(after, 0, label .. " is reused once resolved")
end
expectRetry("uncached item data",
    function() uncached[200005] = true end, function() uncached[200005] = nil end)
expectRetry("uncached gem data",
    function() uncached[213000] = true end, function() uncached[213000] = nil end)
expectRetry("tooltip without lines",
    function() tooltipEmpty[200001] = true end, function() tooltipEmpty[200001] = nil end)

-- The existing tooltip refresh drops reused observations.
remote()
RC:_ApplyTooltipDataRefresh()
local _, afterTooltip = remote()
check(afterTooltip > 0, "tooltip data refresh rescans")

-- Local player gear.
playerGear = gear()
RC:_InvalidateLocalTroubleshootingSnapshot()
local localFirst = mine()
local _, localSecondWork = mine()
eq(localSecondWork, 0, "unchanged local gear is not rescanned")
check(localFirst.state ~= "unknown" and not hasMissing(localFirst, "Chest Enchant"), "local enchant present")
playerGear = gear({ [5] = link(200005) })
RC:_InvalidateInspectUnit("player", { clearLastGood = true })
local localChanged, localChangedWork = mine()
check(localChangedWork > 0 and hasMissing(localChanged, "Chest Enchant"),
    "equipment change event rescans and reports the missing enchant")
playerGear = gear({ [1] = link(200001, 7000) })
RC:_InvalidateInspectUnit("player")
check(hasMissing(mine(), "Head Gem"), "inventory change event reports the removed gem")

-- Member lookup: same ids, order and first match, without a scan per id.
local function addMember(profile, id)
    profile._members[#profile._members + 1] = SF.Member.new(id, "member", "WARRIOR")
    return profile._members[#profile._members]
end
local profile = SF.LootProfile.new("Roster")
profile._members = {}
for i = 60, 1, -1 do
    addMember(profile, "Raider" .. i .. "-Garona")
end
addMember(profile, "raider7-garona") -- case variant of an earlier member

local sameCalls = 0
local samePlayer = SF.NameUtil.SamePlayer
SF.NameUtil.SamePlayer = function(a, b)
    sameCalls = sameCalls + 1
    return samePlayer(a, b)
end

local expected = {}
for _, id in ipairs(profile:getMemberIds()) do
    expected[#expected + 1] = { id = id, member = profile:getMemberByID(id) }
end
sameCalls = 0
local entries = profile:getMemberEntries()
eq(#entries, #expected, "one entry per member id")
local matches = true
for i = 1, #expected do
    matches = matches and entries[i].id == expected[i].id and entries[i].member == expected[i].member
end
check(matches, "entries keep sorted order and first-match member")

SF.SettingsStore = { Get = function(_, key) return key == "lootHelper.showMembersNotInRaid" end }
SF.RaidCheck = nil
sameCalls = 0
local rows = SF.LootHelperWindow.RosterModel:Build(profile)
eq(#rows, #expected, "roster shows every member id")
check(sameCalls <= #expected, "roster build does not compare every member with every member (" .. sameCalls .. ")")

print(string.format("%d passed, %d failed", passes, failures))
os.exit(failures == 0 and 0 or 1)
