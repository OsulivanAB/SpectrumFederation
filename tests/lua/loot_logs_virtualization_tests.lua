-- Settings > Loot Logs: virtualized log table, scroll/filter/resize/profile
-- behavior, row equivalence, and bounded member-lookup work.
-- Run from the repository root: lua5.1 tests/lua/loot_logs_virtualization_tests.lua

local failures = 0
local passes = 0

local function fail(message)
    failures = failures + 1
    io.stderr:write("FAIL: " .. tostring(message) .. "\n")
end

local function pass(message)
    passes = passes + 1
    io.stdout:write("ok: " .. tostring(message or "") .. "\n")
end

local function assertTrue(cond, message)
    if cond then
        pass(message)
    else
        fail(message)
    end
end

local function assertFalse(cond, message)
    assertTrue(not cond, message)
end

local function assertEq(actual, expected, message)
    if actual == expected then
        pass(message)
    else
        fail(string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
    end
end

local AWARDER = "Vanncint-Garona"
local WRITER = "Ursully-Garona"
local WINNER = "Tyndara-Garona"
local PLAYER = WRITER

function strtrim(s)
    return tostring(s or ""):match("^%s*(.-)%s*$") or ""
end

function string.trim(s)
    return strtrim(s)
end

function GetRealmName()
    return "Garona"
end

function UnitName(unit)
    if unit == "player" then
        return PLAYER:match("^([^%-]+)")
    end
    return "Unknown"
end

function UnitFullName(unit)
    if unit == "player" then
        return PLAYER:match("^([^%-]+)"), "Garona"
    end
    return "Unknown", "Garona"
end

function UnitClass()
    return "Warrior", "WARRIOR"
end

function GetServerTime()
    return 1700007000
end

function time()
    return 1700007000
end

function date(fmt, timestamp)
    return os.date(fmt, timestamp)
end

function GetTime()
    return 0
end

function GetItemInfoInstant(link)
    local id = tostring(link):match("item:(%d+)")
    if id == "19001" or id == "19010" then
        return tonumber(id), "Armor", "Plate", "INVTYPE_HEAD", 134400, 4, 4
    end
    return nil
end

SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
SpectrumFederationDebugDB = { enabled = false, logs = {} }

local SF = {}

local function noop()
end

SF.Debug = setmetatable({
    Info = noop,
    Warn = noop,
    Error = noop,
    Verbose = noop,
    Log = noop,
}, {
    __call = function()
    end,
})

local function loadModule(relative)
    local chunk = assert(loadfile(relative))
    chunk("SpectrumFederation", SF)
end

loadModule("SpectrumFederation/modules/NameUtil.lua")
loadModule("SpectrumFederation/modules/core.lua")
loadModule("SpectrumFederation/modules/RaidEquipment/CheckRun.lua")
loadModule("SpectrumFederation/modules/LootHelper/Members.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogValidators.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootLogs.lua")
loadModule("SpectrumFederation/modules/LootHelper/JobLane.lua")
loadModule("SpectrumFederation/modules/LootHelper/Identity.lua")
loadModule("SpectrumFederation/modules/LootHelper/SpecWeapons.lua")
loadModule("SpectrumFederation/modules/LootHelper/Bis.lua")
loadModule("SpectrumFederation/modules/LootHelper/Profiles.lua")
loadModule("SpectrumFederation/modules/LootHelper/Derivation.lua")
loadModule("SpectrumFederation/modules/LootHelper/LootHelper.lua")

function SF:GetPlayerFullIdentifier()
    return PLAYER
end

function SF:GetPlayerClass()
    return "WARRIOR"
end

GameTooltip = {
    Hide = function() end,
    SetOwner = function() end,
    SetText = function() end,
    AddLine = function() end,
    Show = function() end,
}

local function fireEvent(region, event, ...)
    local script = region.scripts and region.scripts[event]
    if script then
        script(region, ...)
    end
    for _, hook in ipairs((region.hooks and region.hooks[event]) or {}) do
        hook(region, ...)
    end
end

REGION_COUNT = 0
local function makeRegion(kind, name, parent, template)
    REGION_COUNT = REGION_COUNT + 1
    local region = {
        kind = kind,
        name = name,
        parent = parent,
        shown = true,
        height = 0,
        width = 0,
        alpha = 1,
        points = {},
        scripts = {},
        hooks = {},
        children = {},
        text = "",
        enabled = true,
        value = 0,
    }
    if parent and parent.children then
        parent.children[#parent.children + 1] = region
    end

    function region:GetObjectType()
        return self.kind or "Frame"
    end

    function region:SetPoint(point, relativeTo, relativePoint, x, y)
        if type(relativeTo) == "number" then
            x, y = relativeTo, relativePoint
            relativeTo, relativePoint = nil, point
        elseif type(relativePoint) == "number" then
            x, y = relativePoint, x
            relativePoint = point
        end
        table.insert(self.points, {
            point = point,
            relativeTo = relativeTo,
            relativePoint = relativePoint,
            x = x or 0,
            y = y or 0,
        })
    end

    function region:ClearAllPoints()
        self.points = {}
    end

    function region:SetAllPoints(target)
        self.allPoints = target or self.parent
        if self.allPoints then
            self.width = self.allPoints.width or self.width
            self.height = self.allPoints.height or self.height
        end
    end

    function region:SetHeight(height)
        height = tonumber(height) or 0
        local oldHeight = self.height
        self.height = height
        if oldHeight ~= height then
            fireEvent(self, "OnSizeChanged", self.width, height)
        end
    end

    function region:GetHeight()
        return self.height
    end

    function region:SetWidth(width)
        width = tonumber(width) or 0
        local oldWidth = self.width
        self.width = width
        if oldWidth ~= width then
            fireEvent(self, "OnSizeChanged", width, self.height)
        end
    end

    function region:GetWidth()
        return self.width
    end

    function region:SetSize(width, height)
        self:SetWidth(width)
        self:SetHeight(height)
    end

    function region:Show()
        self.shown = true
    end

    function region:Hide()
        self.shown = false
    end

    function region:IsShown()
        return self.shown and true or false
    end

    function region:SetShown(shown)
        self.shown = shown and true or false
    end

    function region:SetAlpha(alpha)
        self.alpha = alpha
    end

    function region:SetScript(event, fn)
        self.scripts[event] = fn
    end

    function region:HookScript(event, fn)
        self.hooks[event] = self.hooks[event] or {}
        table.insert(self.hooks[event], fn)
    end

    function region:EnableMouse()
    end

    function region:SetHitRectInsets()
    end

    function region:SetEnabled(enabled)
        self.enabled = enabled and true or false
    end

    function region:IsEnabled()
        return self.enabled
    end

    function region:Enable()
        self.enabled = true
    end

    function region:Disable()
        self.enabled = false
    end

    function region:SetText(text)
        -- Mirror WoW FontString:SetText — reject non-string/number so callable
        -- emptyText must be resolved before the first SetText (#453).
        local valueType = type(text)
        if valueType ~= "string" and valueType ~= "number" and text ~= nil then
            error("FontString:SetText invalid argument type: " .. valueType, 2)
        end
        self.text = text == nil and "" or tostring(text)
    end

    function region:SetTextColor()
    end

    function region:SetJustifyH()
    end

    function region:SetJustifyV()
    end

    function region:SetWordWrap()
    end

    function region:GetStringWidth()
        return math.max(1, #(self.text or "") * 7)
    end

    function region:GetStringHeight()
        return 12
    end

    function region:SetColorTexture()
    end

    function region:SetTexture()
    end

    function region:SetTexCoord()
    end

    function region:SetVertexColor()
    end

    function region:SetBlendMode()
    end

    function region:SetVerticalScroll(offset)
        self.verticalScroll = tonumber(offset) or 0
        fireEvent(self, "OnVerticalScroll", self.verticalScroll)
    end

    function region:GetVerticalScroll()
        return self.verticalScroll or 0
    end

    function region:SetScrollChild(child)
        self.scrollChild = child
    end

    function region:CreateTexture()
        return makeRegion("Texture", nil, self)
    end

    function region:CreateFontString()
        return makeRegion("FontString", nil, self)
    end

    function region:CreateFrame()
        return makeRegion("Frame", nil, self)
    end

    if template == "UIPanelScrollFrameTemplate" then
        region.ScrollBar = makeRegion("Slider", nil, region)
        region.ScrollBar:SetWidth(20)
        function region.ScrollBar:GetValue()
            return self.value or 0
        end
        function region.ScrollBar:SetValue(v)
            self.value = tonumber(v) or 0
        end
    end

    return region
end

function CreateFrame(frameType, name, parent, template)
    return makeRegion(frameType or "Frame", name, parent, template)
end


SF.SettingsUI = { pagesById = {}, pages = {}, DefinitionRenderer = {} }
for _, rel in ipairs({
    "SpectrumFederation/modules/UI/Settings/Style.lua",
    "SpectrumFederation/modules/UI/Settings/Widgets/Section.lua",
    "SpectrumFederation/modules/UI/Settings/PageBuilder.lua",
    "SpectrumFederation/modules/UI/Settings/Control/Controls.lua",
}) do
    loadModule(rel)
end
function SF.SettingsUI:RegisterPage(page)
    self.pagesById[page.id] = page
    self.pages[#self.pages + 1] = page
end
function SF.SettingsUI.DefinitionRenderer:Build(panel, def)
    panel.__capturedDef = def
end
function SF.SettingsUI.DefinitionRenderer:Refresh() end

-- LOOTLOGS_PAGE lets a reviewer point the same suite at another revision of
-- the page (for example the pre-change file) to compare behavior and counts.
local PAGE_PATH = os.getenv("LOOTLOGS_PAGE") or "SpectrumFederation/modules/UI/Settings/Pages/LootLogs.lua"
loadModule(PAGE_PATH)
local view = SF.LootLogsView

local ROW_HEIGHT, ROW_SPACING, HEADER_HEIGHT = 22, 1, 24
local STRIDE = ROW_HEIGHT + ROW_SPACING
local VIEWPORT_ROWS = 20
local MEMBER_COUNT = 40

local function plain(text)
    return (tostring(text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

local classes = { "WARRIOR", "PRIEST", "MAGE", "ROGUE" }
local memberNames = {}
for i = 1, MEMBER_COUNT do
    memberNames[i] = string.format("Member%02d-Garona", i)
end
local authorNames = { "Ursully-Garona", "Vanncint-Garona", "Raid Check", "Unknownwriter-Garona" } -- last two are not members

local function newDb()
    SF.lootHelperDB = { enabled = true, profiles = {}, activeProfileId = nil, activeProfile = nil, window = {}, syncSession = {} }
    SpectrumFederationDB.lootHelper = SF.lootHelperDB
end

local function makeProfile(name, logCount, seedOffset)
    local profile = SF.LootProfile.new(name)
    assert(profile, "profile created")
    for i = 1, MEMBER_COUNT do
        local member = SF.Member.new(memberNames[i], "member", classes[(i % #classes) + 1])
        assert(profile:AddMember(member), "member added")
    end
    SF.lootHelperDB.profiles[profile:GetProfileId()] = profile
    local types = { "POINT_CHANGE", "ARMOR_CHANGE", "ATTENDANCE_CHANGE", "ROLE_CHANGE" }
    for i = 1, logCount do
        local eventType = types[(i % #types) + 1]
        local member = memberNames[((i * 7 + (seedOffset or 0)) % MEMBER_COUNT) + 1]
        local data
        if eventType == "POINT_CHANGE" then
            data = { member = member, change = (i % 2 == 0) and "INCREMENT" or "DECREMENT" }
        elseif eventType == "ARMOR_CHANGE" then
            data = { member = member, slot = "Head", action = "USED" }
        elseif eventType == "ATTENDANCE_CHANGE" then
            data = { member = member, change = "INCREMENT" }
        else
            data = { member = member, newRole = "member" }
        end
        local log = SF.LootLog.new(SF.LootLogEventTypes[eventType], data, {
            profile = profile,
            author = authorNames[(i % #authorNames) + 1],
            timestamp = 1700000000 + i * 10 + (seedOffset or 0),
            counter = i,
            skipPermission = true,
        })
        assert(log, "log created " .. i)
        -- AddLootLog re-derives identity state per insert (quadratic over a large
        -- history); append directly, as a loaded SavedVariables history would be.
        profile._lootLogs[#profile._lootLogs + 1] = log
    end
    return profile
end

local function setActive(profile)
    SF.lootHelperDB.activeProfileId = profile:GetProfileId()
    SF.lootHelperDB.activeProfile = profile
end

-- Count member lookups on the active profile.
local lookup = { calls = 0, distinct = {} }
local function instrument(profile)
    if profile.__instrumented then return end
    profile.__instrumented = true
    local original = profile.GetMemberByID
    function profile:GetMemberByID(id)
        lookup.calls = lookup.calls + 1
        lookup.distinct[tostring(id)] = true
        return original(self, id)
    end
end
local function resetLookup()
    lookup.calls = 0
    lookup.distinct = {}
end
local function distinctCount()
    local n = 0
    for _ in pairs(lookup.distinct) do n = n + 1 end
    return n
end

-- Independent reference for the visible history: filter, newest-first sort,
-- and BuildRow with no memo context (the pre-change per-row behavior).
local function referenceRows(profile, filters)
    local filtered = {}
    local hidden = profile:HiddenLootLogIds() or {}
    for _, log in ipairs(profile:GetLootLogs()) do
        local include = not hidden[log:GetID()]
        if include and not view.MatchesEventTypeFilter(log:GetEventType(), filters.eventType) then include = false end
        if include and filters.author and view.DisplayAuthor(log) ~= filters.author then include = false end
        if include and filters.member then
            local data = log:GetEventData() or {}
            if data.member ~= filters.member then include = false end
        end
        if include then filtered[#filtered + 1] = log end
    end
    table.sort(filtered, function(a, b) return a:GetTimestamp() > b:GetTimestamp() end)
    local rows = {}
    for _, log in ipairs(filtered) do rows[#rows + 1] = view.BuildRow(log) end
    return rows
end

local function sameRow(a, b)
    return a and b and a.date == b.date and a.changeType == b.changeType and a.author == b.author
        and a.member == b.member and a.action == b.action
end

local function rowsEqual(actual, expected)
    if #actual ~= #expected then return false end
    for i = 1, #expected do
        if not sameRow(actual[i], expected[i]) then return false end
    end
    return true
end

local function findLogTableRow(section)
    for _, r in ipairs(section._rows or {}) do
        if type(r.__sfLogTableRefresh) == "function" then return r end
    end
    return nil
end

local function findScroll(node)
    if not node then return nil end
    if node.kind == "ScrollFrame" then return node end
    for i = 1, #(node.children or {}) do
        local found = findScroll(node.children[i])
        if found then return found end
    end
    return nil
end

local function boundRows(row)
    local scroll = row.__sfLogTableScroll
    local content = scroll and scroll.scrollChild
    local bound = {}
    for _, child in ipairs(content and content.children or {}) do
        if child.kind == "Button" and child:IsShown() and child.__sfRowData then
            bound[#bound + 1] = child.__sfRowData
        end
    end
    return bound
end

local function textOfFirstCellMatches(rowsFrames, value) end

-- Every row the page would show, built through the table's row source.
local function allRows(tableDef)
    local count, rowAt = tableDef.getRowSource()
    local rows = {}
    for index = 1, count do
        rows[index] = rowAt(index)
    end
    return rows
end

-- Open the real page definition through the real AddLogTable control.
local function openPage(profile)
    setActive(profile)
    instrument(profile)
    resetLookup()
    local regionsBefore = REGION_COUNT
    local panel = CreateFrame("Frame")
    panel:SetSize(900, 500)
    panel.__sfPageLayout = { disablePageScroll = true }
    local pageBuilder = SF.SettingsUI:CreatePage(panel)
    local section = pageBuilder:AddSection("Loot Logs")
    section.Content:SetWidth(860)
    local page = SF.SettingsUI.pagesById.lootLogs
    local captured = {}
    page:Build(captured)
    local def = captured.__capturedDef
    local controls = def.sections[1].items[1].items
    local logTableDef = def.sections[1].items[2]
    local getRowsCalls = 0
    local innerGetRowSource = logTableDef.getRowSource
    local opened = os.clock()
    local wrapped = {}
    for k, v in pairs(logTableDef) do wrapped[k] = v end
    wrapped.getRowSource = function()
        getRowsCalls = getRowsCalls + 1
        return innerGetRowSource()
    end
    SF.SettingsUI.Controls:AddLogTable(section, wrapped)
    local row = findLogTableRow(section)
    local scroll = findScroll(section)
    scroll:SetSize(860, VIEWPORT_ROWS * STRIDE)
    -- Filter dropdown callbacks refresh through the page builder, as in game.
    captured.__sfPageBuilder = { Refresh = function() row.__sfLogTableRefresh() end }
    pageBuilder:Finalize()
    row.__sfLogTableRefresh()
    local ctx = {
        panel = captured, row = row, scroll = scroll, controls = controls, def = logTableDef,
        regionsAfterOpen = REGION_COUNT - regionsBefore,
        openSeconds = os.clock() - opened,
        getRowsCalls = function() return getRowsCalls end,
        pageBuilder = pageBuilder,
    }
    return ctx
end

local function applyFilter(ctx, control, value)
    control.set(value)
    control.onValueChanged()
end

local function stateFilters(ctx)
    return {
        eventType = ctx.panel.__sfSelectedEventType,
        author = ctx.panel.__sfSelectedAuthor,
        member = ctx.panel.__sfSelectedMember,
    }
end

local function maxFramesFor(viewportRows)
    return math.ceil((viewportRows * STRIDE - 2) / STRIDE) + 2
end

local function checkWindow(ctx, profile, label, expected)
    local bound = boundRows(ctx.row)
    local offset = ctx.row.__sfLogTableGetVerticalScroll()
    -- Timestamps are unique, so the first bound row's date locates the window.
    local first = 0
    for i = 1, #expected do
        if bound[1] and expected[i].date == bound[1].date then first = i break end
    end
    local expectedFirst = math.floor(offset / STRIDE) + 1
    local ok = (#expected == 0 and #bound == 0) or (#bound > 0 and first > 0)
    -- The window must cover BOTH ends of the viewport: the first row at the scroll offset
    -- (the last page may start earlier) and the last row that intersects the viewport.
    local viewportHeight = math.max(1, ctx.scroll:GetHeight() - 2)
    local lastVisible = math.min(#expected, math.floor((offset + viewportHeight - 1) / STRIDE) + 1)
    if first > 0 and first > expectedFirst then ok = false end
    if #expected > 0 and first > 0 and first + #bound - 1 < lastVisible then ok = false end
    for i, data in ipairs(bound) do
        if not sameRow(data, expected[first + i - 1]) then ok = false end
    end
    -- Pool is bounded by the viewport, never by history.
    if #bound > math.ceil(viewportHeight / STRIDE) + 2 then ok = false end
    assertTrue(ok, label .. ": bound rows match reference rows " .. first .. ".." .. (first + #bound - 1) .. " (" .. #bound .. " frames bound)")
    return bound, first
end

-- Run per size.
local report = {}
for _, size in ipairs({ 1000, 10000 }) do
    newDb()
    local profile = makeProfile("Loot Logs " .. size, size, 0)
    setActive(profile)
    local expectedAll = referenceRows(profile, {})
    local total = #profile:GetLootLogs() -- includes the profile-creation row
    assertTrue(#expectedAll == total and total >= size, size .. ": reference history has every row (" .. total .. ")")

    -- Reference lookup cost with no per-build memo (one BuildRow per row).
    setActive(profile)
    instrument(profile)
    resetLookup()
    for _, log in ipairs(profile:GetLootLogs()) do view.BuildRow(log) end
    local unmemoCalls = lookup.calls

    local opened0 = os.clock()
    local ctx = openPage(profile)
    local openSeconds = os.clock() - opened0
    local row = ctx.row

    -- Row equivalence for the full history through the page's own row source.
    resetLookup()
    local pageRows = allRows(ctx.def)
    local buildCalls, buildDistinct = lookup.calls, distinctCount()
    assertTrue(rowsEqual(pageRows, expectedAll), size .. ": page rows equal reference rows (all " .. size .. ")")
    assertTrue(buildCalls <= buildDistinct, size .. ": member lookups per build (" .. buildCalls .. ") are bounded by distinct names (" .. buildDistinct .. ")")
    assertTrue(buildDistinct <= MEMBER_COUNT + #authorNames, size .. ": distinct names stay small (" .. buildDistinct .. ")")
    assertTrue(unmemoCalls > buildCalls, size .. ": memo removes repeated lookups (" .. unmemoCalls .. " -> " .. buildCalls .. ")")

    -- Frame/region bounds.
    local poolAfterOpen = row.__sfLogTableRowCount()
    assertTrue(poolAfterOpen <= math.ceil((VIEWPORT_ROWS * STRIDE - 2) / STRIDE) + 2, size .. ": row pool follows the viewport, not history (" .. poolAfterOpen .. " frames for " .. size .. " rows)")
    assertTrue(row.__sfLogTableVirtualize == true, size .. ": Loot Logs table is virtualized")

    -- Scrolling: top, middle, last row.
    checkWindow(ctx, profile, size .. " top", expectedAll)
    local contentHeight = total * STRIDE - ROW_SPACING
    local maxScroll = contentHeight - (ctx.scroll:GetHeight() - 2)
    row.__sfLogTableSetVerticalScroll(math.floor(total / 2) * STRIDE)
    checkWindow(ctx, profile, size .. " middle", expectedAll)
    row.__sfLogTableSetVerticalScroll(maxScroll)
    local bound, first = checkWindow(ctx, profile, size .. " bottom", expectedAll)
    assertTrue(first + #bound - 1 == total, size .. ": last row reachable at max scroll (window ends at " .. (first + #bound - 1) .. " of " .. total .. ")")
    assertTrue(sameRow(bound[#bound], expectedAll[total]), size .. ": last bound row is the oldest entry")

    -- Filter: event type, author, member, clear. Filter change resets scroll.
    local typeDropdown, authorDropdown, memberDropdown, clearButton = ctx.controls[1], ctx.controls[2], ctx.controls[3], ctx.controls[4]
    applyFilter(ctx, typeDropdown, "POINT_CHANGE")
    local expectedType = referenceRows(profile, stateFilters(ctx))
    assertEq(ctx.row.__sfLogTableGetVerticalScroll(), 0, size .. ": filter change resets scroll")
    checkWindow(ctx, profile, size .. " type filter", expectedType)
    assertTrue(rowsEqual(allRows(ctx.def), expectedType), size .. ": filtered page rows equal reference (" .. #expectedType .. ")")

    applyFilter(ctx, authorDropdown, "Ursully-Garona")
    local expectedAuthor = referenceRows(profile, stateFilters(ctx))
    checkWindow(ctx, profile, size .. " type+author filter", expectedAuthor)
    assertTrue(rowsEqual(allRows(ctx.def), expectedAuthor), size .. ": type+author rows equal reference (" .. #expectedAuthor .. ")")

    -- Pick a member that actually appears in the type+author results.
    local pickedMember
    for _, name in ipairs(memberNames) do
        local probe = stateFilters(ctx)
        probe.member = name
        if #referenceRows(profile, probe) > 0 then pickedMember = name break end
    end
    assertTrue(pickedMember ~= nil, size .. ": a member exists for the combined filter")
    applyFilter(ctx, memberDropdown, pickedMember)
    local expectedMember = referenceRows(profile, stateFilters(ctx))
    checkWindow(ctx, profile, size .. " type+author+member filter", expectedMember)
    assertTrue(#expectedMember > 0 and rowsEqual(allRows(ctx.def), expectedMember), size .. ": three-filter rows equal reference (" .. #expectedMember .. ")")

    clearButton.onClick()
    checkWindow(ctx, profile, size .. " cleared", expectedAll)
    assertEq(ctx.row.__sfLogTableGetVerticalScroll(), 0, size .. ": clear resets scroll")

    -- Same context keeps the offset (resize/refresh while scrolled).
    row.__sfLogTableSetVerticalScroll(100 * STRIDE)
    local beforeOffset = row.__sfLogTableGetVerticalScroll()
    row.__sfLogTableRefresh()
    assertEq(row.__sfLogTableGetVerticalScroll(), beforeOffset, size .. ": refresh with unchanged filters keeps scroll offset")

    -- Resize: pool grows only with the viewport, never with history; repeats are stable.
    local regionsBeforeResize = REGION_COUNT
    ctx.scroll:SetSize(860, 30 * STRIDE)
    local poolTall = row.__sfLogTableRowCount()
    assertTrue(poolTall <= math.ceil((30 * STRIDE - 2) / STRIDE) + 2, size .. ": taller viewport pool follows the viewport (" .. poolTall .. ")")
    checkWindow(ctx, profile, size .. " after resize", expectedAll)
    local regionsAfterFirstResize = REGION_COUNT
    for i = 1, 25 do
        ctx.scroll:SetSize(860, (i % 2 == 0 and 30 or 20) * STRIDE)
        ctx.scroll:SetSize(860, 30 * STRIDE)
    end
    row.__sfLogTableSetVerticalScroll(100 * STRIDE)
    row.__sfLogTableSetVerticalScroll(0)
    assertEq(REGION_COUNT, regionsAfterFirstResize, size .. ": repeated resize/scroll creates no further frames/regions")
    assertTrue(row.__sfLogTableRowCount() == poolTall, size .. ": pool stable after 25 resize cycles")

    -- Tall window (taller than the old 48-row cap allowed): every row stays reachable,
    -- the window covers both viewport ends mid-scroll, and frames track the viewport only.
    do
        local TALL_ROWS = 70
        ctx.scroll:SetSize(860, TALL_ROWS * STRIDE)
        local tallPool = row.__sfLogTableRowCount()
        local tallMax = maxFramesFor(TALL_ROWS)
        assertTrue(tallPool > 48 and tallPool <= tallMax, size .. ": tall viewport pool follows the viewport (" .. tallPool .. " frames, bound " .. tallMax .. ")")
        row.__sfLogTableSetVerticalScroll(0)
        checkWindow(ctx, profile, size .. " tall top", expectedAll)
        row.__sfLogTableSetVerticalScroll(math.floor(total / 2) * STRIDE + 7)
        checkWindow(ctx, profile, size .. " tall middle", expectedAll)
        local tallContent = total * STRIDE - ROW_SPACING
        row.__sfLogTableSetVerticalScroll(tallContent - (ctx.scroll:GetHeight() - 2))
        local tb, tf = checkWindow(ctx, profile, size .. " tall bottom", expectedAll)
        assertTrue(tf + #tb - 1 == total and sameRow(tb[#tb], expectedAll[total]), size .. ": oldest entry reachable in a tall window")
        ctx.scroll:SetSize(860, 30 * STRIDE)
    end

    -- Resize also rebuilds rows each time (existing refresh contract): record work per resize.
    resetLookup()
    local callsBefore = ctx.getRowsCalls()
    ctx.scroll:SetSize(860, 24 * STRIDE)
    local resizeGetRows = ctx.getRowsCalls() - callsBefore
    local resizeLookups = lookup.calls

    report[#report + 1] = {
        size = size, pool = poolAfterOpen, poolTall = poolTall, regionsOpen = ctx.regionsAfterOpen,
        unmemo = unmemoCalls, memo = buildCalls, distinct = buildDistinct,
        resizeGetRows = resizeGetRows, resizeLookups = resizeLookups, openSeconds = openSeconds,
    }
end

-- Profile change: rows, lookups, and scroll follow the newly shown profile.
do
    newDb()
    local first = makeProfile("Profile A", 300, 0)
    local second = makeProfile("Profile B", 120, 3)
    local ctx = openPage(first)
    local expectedA = referenceRows(first, {})
    checkWindow(ctx, first, "profile A open", expectedA)
    ctx.row.__sfLogTableSetVerticalScroll(100 * STRIDE)
    assertTrue(ctx.row.__sfLogTableGetVerticalScroll() > 0, "profile A scrolled")
    setActive(second)
    instrument(second)
    ctx.row.__sfLogTableRefresh()
    local expectedB = referenceRows(second, {})
    assertEq(ctx.row.__sfLogTableGetVerticalScroll(), 0, "profile change resets scroll")
    checkWindow(ctx, second, "profile B shown", expectedB)
    assertTrue(rowsEqual(allRows(ctx.def), expectedB), "profile B rows equal reference")
    setActive(first)
    ctx.row.__sfLogTableRefresh()
    checkWindow(ctx, first, "profile A restored", expectedA)

    -- A member's class change between builds is picked up (memo is per build, never retained).
    local member = first:GetMemberByID(memberNames[1])
    local before = allRows(ctx.def)
    local colored = before[1]
    local original = member.class
    member.class = (original == "MAGE") and "ROGUE" or "MAGE"
    local after = allRows(ctx.def)
    local changed = false
    for i = 1, #after do
        if after[i].member ~= before[i].member or after[i].author ~= before[i].author then changed = true break end
    end
    assertTrue(changed, "class color change is visible on the next build (no cross-build memo)")
    member.class = original

    -- Empty profile / no profile
    SF.lootHelperDB.activeProfile = nil
    ctx.row.__sfLogTableRefresh()
    assertEq(#boundRows(ctx.row), 0, "no active profile shows no rows")
end

-- Open/close style repetition: no growth per cycle.
do
    newDb()
    local profile = makeProfile("Cycles", 500, 0)
    local ctx = openPage(profile)
    local before = REGION_COUNT
    for _ = 1, 30 do
        ctx.row.__sfLogTableRefresh()
        ctx.row.__sfLogTableSetVerticalScroll(200 * STRIDE)
        ctx.row.__sfLogTableSetVerticalScroll(0)
    end
    assertEq(REGION_COUNT, before, "30 refresh/scroll cycles create no further regions")
end

-- Issue #515: rows are formatted as they come into view, and the filtered list
-- is reused until something it was made from changes.
do
    newDb()
    local profile = makeProfile("First open", 3000, 0)
    local previousFormat = SF.FormatTimestampForUser
    local formatted = 0
    SF.FormatTimestampForUser = function(self, timestamp)
        formatted = formatted + 1
        return previousFormat and previousFormat(self, timestamp) or tostring(timestamp)
    end
    local hiddenScans = 0
    local realHidden = SF.LootProfile.HiddenLootLogIds
    profile.HiddenLootLogIds = function(...)
        hiddenScans = hiddenScans + 1
        return realHidden(...)
    end

    local ctx = openPage(profile)
    local total = #profile:GetLootLogs()
    assertTrue(formatted > 0 and formatted <= 3 * ctx.row.__sfLogTableRowCount(),
        "opening formats the rows on screen, not the history (" .. formatted .. " of " .. total .. ")")
    assertEq(hiddenScans, 1, "opening filters the history once")

    hiddenScans, formatted = 0, 0
    ctx.row.__sfLogTableRefresh()
    ctx.scroll:SetSize(860, 26 * STRIDE)
    ctx.scroll:SetSize(860, VIEWPORT_ROWS * STRIDE)
    assertEq(hiddenScans, 0, "refreshing and resizing reuse the filtered list")

    formatted = 0
    ctx.row.__sfLogTableSetVerticalScroll(1500 * STRIDE)
    assertTrue(formatted > 0 and formatted <= ctx.row.__sfLogTableRowCount(),
        "scrolling formats only the rows that came into view (" .. formatted .. ")")
    checkWindow(ctx, profile, "after scrolling", referenceRows(profile, {}))

    local added = SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
        { member = memberNames[1], change = "INCREMENT" },
        { profile = profile, author = authorNames[1], timestamp = 1800000000, counter = 90001,
            skipPermission = true })
    hiddenScans = 0
    profile._lootLogs[#profile._lootLogs + 1] = added
    profile:_NoteLootLogMutation()
    ctx.row.__sfLogTableSetVerticalScroll(0)
    ctx.row.__sfLogTableRefresh()
    assertEq(hiddenScans, 1, "a new log is filtered again")
    checkWindow(ctx, profile, "after a new log", referenceRows(profile, {}))

    hiddenScans = 0
    applyFilter(ctx, ctx.controls[1], "POINT_CHANGE")
    assertEq(hiddenScans, 1, "a filter change is filtered again")
    checkWindow(ctx, profile, "filtered", referenceRows(profile, stateFilters(ctx)))

    -- The same list in any stored order is shown newest first.
    profile._lootLogs[1], profile._lootLogs[#profile._lootLogs] = profile._lootLogs[#profile._lootLogs], profile._lootLogs[1]
    profile:_NoteLootLogMutation()
    applyFilter(ctx, ctx.controls[1], nil)
    local rows = allRows(ctx.def)
    local expected = referenceRows(profile, {})
    assertTrue(rowsEqual(rows, expected), "a history out of timestamp order is still shown newest first")
    SF.FormatTimestampForUser = previousFormat
end

io.stdout:write("\nLoot Logs open at synthetic sizes (member lookups per row build; frames; getRows per resize)\n")
io.stdout:write(string.format("%7s | %9s %10s | %12s %11s %9s | %12s %14s | %9s\n",
    "rows", "pool", "regions", "lookups:old", "lookups:new", "distinct", "resize rows", "resize lookups", "open s*"))
for _, r in ipairs(report) do
    io.stdout:write(string.format("%7d | %9d %10d | %12d %11d %9d | %12d %14d | %9.3f\n",
        r.size, r.pool, r.regionsOpen, r.unmemo, r.memo, r.distinct, r.resizeGetRows, r.resizeLookups, r.openSeconds))
end
io.stdout:write("* synthetic wall time of the Lua simulator (not WoW client time)\n")

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
