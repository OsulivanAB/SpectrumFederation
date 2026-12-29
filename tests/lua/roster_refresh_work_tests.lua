-- Production-path tests for roster refresh work (SF-PERF-002, #488).
-- Run from the repository root: lua5.1 tests/lua/roster_refresh_work_tests.lua
-- Set ROSTER_BENCH=1 to print work counts and synthetic timings.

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

local BENCH = os.getenv("ROSTER_BENCH") == "1"

local raidSize = 0
local raidMembers = {}
function IsInRaid() return raidSize > 0 end
function GetNumGroupMembers() return raidSize end
function GetRealmName() return "Garona" end
function UnitFullName(unit)
    local i = tonumber(unit:match("raid(%d+)"))
    if i and raidMembers[i] then return raidMembers[i], "Garona" end
end
function UnitClass() return "Mage", "MAGE" end

local counts
local function resetCounts()
    counts = { attendance = 0, preparedness = 0, points = 0, bis = 0, readiness = 0, projection = 0 }
end
resetCounts()

local SF = {
    LootHelperWindow = {},
    LootHelperBis = {
        SLOTS = { "Head", "Neck", "Shoulder", "Back", "Chest", "Bracers", "Hands", "Belt",
            "Pants", "Boots", "Ring1", "Ring2", "Trinket1", "Trinket2", "Weapon", "OffHand" },
        LiveOccupancyFromProjection = function(_, id)
            counts.bis = counts.bis + 1
            if id:find("^Member1%-") or id:find("^Member3%-") then return { Head = true, Chest = true } end
            return {}
        end,
    },
    RaidCheck = {
        GetCachedEquipmentReadiness = function(_, _, id)
            counts.readiness = counts.readiness + 1
            if id:find("^Member1%-") then return { state = "not_ready", tooltip = "Chest Enchant" } end
            return { state = "ready", tooltip = "ok" }
        end,
    },
    NameUtil = {
        NormalizeNameRealm = function(id) return id end,
        SamePlayer = function(a, b) return a == b end,
    },
}

-- Real identity projection so history/percent helpers are exercised for real.
local identityChunk = assert(loadfile("SpectrumFederation/modules/LootHelper/Identity.lua"))
identityChunk("SpectrumFederation", SF)

local function buildProfile(n, rewardPot)
    local members, ids, byId = {}, {}, {}
    for i = 1, n do
        local id = "Member" .. i .. "-Garona"
        local m = {
            identifier = id, class = "MAGE", className = "MAGE", pointBalance = i,
            GetPointBalance = function(self) return self.pointBalance end,
        }
        members[i], ids[i], byId[id] = m, id, m
    end
    local projection = {
        armor = {}, bis = { slotsByMember = {} },
        raidPresence = { present = {}, eligible = {}, prepared = {}, preparedEligible = {} },
    }
    for i = 1, n do
        local id = ids[i]
        projection.raidPresence.eligible[id] = 10
        projection.raidPresence.present[id] = 9
        projection.raidPresence.preparedEligible[id] = 5
        projection.raidPresence.prepared[id] = 4
    end
    local profile = {}
    function profile.IsRewardPotMode() return rewardPot and true or false end
    function profile.IsCurrentUserAdmin() return true end
    function profile.GetPointName() return "DKP" end
    function profile.GetIdentityPoints(_, id)
        counts.points = counts.points + 1
        return byId[id].pointBalance
    end
    function profile.GetIdentityProjection()
        counts.projection = counts.projection + 1
        return projection
    end
    profile.GetSlotProjection = profile.GetIdentityProjection
    -- Same shape as production LootProfile display helpers.
    function profile:GetRaidCheckAttendanceDisplay(id)
        counts.attendance = counts.attendance + 1
        return SF.LootHelperIdentity.FormatRaidCheckAttendance(self:GetIdentityProjection(), id)
    end
    function profile:GetRaidCheckPreparednessDisplay(id)
        counts.preparedness = counts.preparedness + 1
        return SF.LootHelperIdentity.FormatRaidCheckPreparedness(self:GetIdentityProjection(), id)
    end
    function profile.getMemberIds() return ids end
    function profile.getMemberByID(_, id) return byId[id] end
    profile._members = members
    return profile
end

local modelChunk = assert(loadfile("SpectrumFederation/modules/UI/LootHelper/RosterModel.lua"))
modelChunk("SpectrumFederation", SF)
local Model = SF.LootHelperWindow.RosterModel
local viewChunk = assert(loadfile("SpectrumFederation/modules/UI/LootHelper/RosterView.lua"))
viewChunk("SpectrumFederation", SF)
local View = SF.LootHelperWindow.RosterView

local function setRaid(n)
    raidSize = n
    raidMembers = {}
    -- reverse order so alphabetical sorting is exercised
    for i = 1, n do raidMembers[i] = "Member" .. (n - i + 1) end
end

local function sizes() return { 10, 25, 50 } end

local function benchBuild(n)
    setRaid(n)
    local profile = buildProfile(n, false)
    resetCounts()
    local rows = Model:Build(profile)
    local snap = {}
    for k, v in pairs(counts) do snap[k] = v end
    local iterations = 200
    local t0 = os.clock()
    for _ = 1, iterations do Model:Build(profile) end
    local perBuildMs = (os.clock() - t0) / iterations * 1000
    return rows, snap, perBuildMs
end

for _, n in ipairs(sizes()) do
    local rows, c, ms = benchBuild(n)
    if BENCH then
        io.stdout:write(string.format(
            "BENCH build members=%d attendance=%d preparedness=%d projection=%d points=%d bis=%d readiness=%d ms/build=%.4f\n",
            n, c.attendance, c.preparedness, c.projection, c.points, c.bis, c.readiness, ms))
    end
    eq(#rows, n, "build lists every displayed member (" .. n .. ")")
    eq(c.attendance, 0, "hidden attendance display is not computed per refresh (" .. n .. ")")
    eq(c.preparedness, 0, "hidden preparedness display is not computed per refresh (" .. n .. ")")
    eq(c.points, n, "identity points still computed once per member (" .. n .. ")")
    eq(c.bis, n, "BiS occupancy still computed once per member (" .. n .. ")")
    eq(c.readiness, n, "equipment readiness still computed once per member (" .. n .. ")")
end

-- Visible output equivalence and alphabetical ordering.
setRaid(12)
local profile = buildProfile(12, false)
local rows = Model:Build(profile)
local last = ""
local ordered = true
for _, row in ipairs(rows) do
    if row.sortKey < last then ordered = false end
    last = row.sortKey
end
check(ordered, "rows remain alphabetical by sortKey")
local byId = {}
for _, row in ipairs(rows) do byId[row.memberId] = row end
local r1 = byId["Member1-Garona"]
eq(r1.points, 1, "points unchanged")
eq(r1.showPoints, true, "points column shown in point mode")
eq(r1.pointName, "DKP", "point name unchanged")
eq(r1.bisText, "2/16", "BiS text unchanged")
eq(r1.readinessState, "not_ready", "readiness state unchanged")
eq(r1.readinessTooltip, "Chest Enchant", "readiness tooltip unchanged")
eq(r1.canAdmin, true, "effective admin flag unchanged")
eq(r1.inRaid, true, "in-raid flag unchanged")
eq(r1.profile, profile, "row keeps profile reference for actions")
eq(r1.member, profile.getMemberByID(nil, "Member1-Garona"), "row keeps member reference for actions")
eq(byId["Member2-Garona"].bisText, "0/16", "BiS text for empty board unchanged")
eq(byId["Member2-Garona"].readinessState, "ready", "ready state unchanged")
eq(Model:Build(buildProfile(3, true))[1].showPoints, false, "reward pot hides points column")

-- The view requests neither Att. nor Prep. for any row, so the model fields are unneeded.
local cols = View.GlanceColumns(r1)
check(not cols.attendance and not cols.preparedness, "view still does not request Att./Prep. columns")
check(cols.bis and cols.readiness and cols.points, "view still requests points/BiS/readiness")

-- Required history/projection calculations remain available on demand.
local h = buildProfile(4, false)
eq(h:GetRaidCheckAttendanceDisplay("Member1-Garona"), "90%", "attendance history still projects on demand")
eq(h:GetRaidCheckPreparednessDisplay("Member1-Garona"), "80%", "preparedness history still projects on demand")
eq(h:GetRaidCheckAttendanceDisplay("Nobody-Garona"), "—", "unknown member attendance still em dash")
check(SF.LootHelperIdentity.FormatRaidCheckAttendance ~= nil, "Identity formatting API unchanged")

-- Refresh burst: coalesced to one build; no helper work for hidden columns; no accumulation.
local timers = {}
function C_Timer_After_capture(_, fn) timers[#timers + 1] = fn end
C_Timer = { After = C_Timer_After_capture }
local activeProfile
SF.GetActiveProfile = function() return activeProfile end
SF.LootHelperWindow.Window = {
    GetFrame = function() return { IsShown = function() return true end } end,
    IsMinimized = function() return false end,
    SetProfileName = function() end, SetPointName = function() end,
    SetRewardPotHeader = function() end, SetPlayButtonVisible = function() end,
    SetSessionActive = function() end,
}
local renders = 0
local controllerChunk = assert(loadfile("SpectrumFederation/modules/UI/LootHelper/Controller.lua"))
controllerChunk("SpectrumFederation", SF)
local Controller = SF.LootHelperWindow.Controller
Controller._rosterView = { Render = function(_, r) renders = renders + 1 end }

for _, n in ipairs(sizes()) do
    setRaid(n)
    activeProfile = buildProfile(n, false)
    resetCounts()
    renders, timers = 0, {}
    local burst = 40
    for i = 1, burst do
        Controller:RequestRefresh((i % 2 == 0) and "DATA_CHANGED:x" or "equipment")
    end
    eq(#timers, 1, "burst of " .. burst .. " requests schedules one callback (" .. n .. ")")
    for _, fn in ipairs(timers) do fn() end
    eq(renders, 1, "burst renders once (" .. n .. ")")
    eq(counts.points, n, "burst computes points once per member (" .. n .. ")")
    eq(counts.attendance + counts.preparedness, 0, "burst does no hidden attendance/prep work (" .. n .. ")")
    if BENCH then
        io.stdout:write(string.format(
            "BENCH burst members=%d requests=%d callbacks=1 builds=1 attendance=%d preparedness=%d projection=%d points=%d bis=%d readiness=%d\n",
            n, burst, counts.attendance, counts.preparedness, counts.projection, counts.points, counts.bis, counts.readiness))
    end
    -- Later change schedules exactly one new callback (no accumulation).
    timers = {}
    Controller:RequestRefresh("DATA_CHANGED:later")
    Controller:RequestRefresh("DATA_CHANGED:later")
    eq(#timers, 1, "next change after drain schedules a single callback (" .. n .. ")")
    for _, fn in ipairs(timers) do fn() end
end

-- Profile/window transitions: nil profile and permission changes reflect immediately.
local nilRows, nilMeta = Model:Build(nil)
eq(#nilRows, 0, "nil profile yields empty roster")
check(type(nilMeta.emptyText) == "string", "nil profile yields empty-state copy")
SF.LootHelperImpersonation = { IsEffectiveLocalAdmin = function() return false end }
setRaid(3)
eq(Model:Build(buildProfile(3, false))[1].canAdmin, false, "impersonation effective permission still honored")
SF.LootHelperImpersonation = nil

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then os.exit(1) end
