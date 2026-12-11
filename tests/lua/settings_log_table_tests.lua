-- Production-Lua tests for AddLogTable size-change reentrancy (F-03).
-- Run from the repository root: lua5.1 tests/lua/settings_log_table_tests.lua

local failures = 0
local passes = 0

local function fail(message)
    failures = failures + 1
    io.stderr:write("FAIL: " .. message .. "\n")
end

local function pass(message)
    passes = passes + 1
    io.stdout:write("ok: " .. message .. "\n")
end

local function assertTrue(cond, message)
    if cond then
        pass(message)
    else
        fail(message)
    end
end

local function assertEq(actual, expected, message)
    if actual == expected then
        pass(message)
    else
        fail(string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
    end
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

local function makeRegion(kind, name, parent, template)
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

local SF = {}
assert(loadfile("SpectrumFederation/modules/UI/Settings/Style.lua"))("SpectrumFederation", SF)
assert(loadfile("SpectrumFederation/modules/UI/Settings/Widgets/Section.lua"))("SpectrumFederation", SF)
assert(loadfile("SpectrumFederation/modules/UI/Settings/PageBuilder.lua"))("SpectrumFederation", SF)
assert(loadfile("SpectrumFederation/modules/UI/Settings/Control/Controls.lua"))("SpectrumFederation", SF)

local ROW_HEIGHT = 22
local ROW_SPACING = 1
local HEADER_HEIGHT = 24
local VIEWPORT_ROWS = 6

local function makeRows(count)
    local rows = {}
    for index = 1, count do
        rows[index] = { text = "Log " .. index }
    end
    return rows
end

local function findScroll(section)
    local function walk(node)
        if not node then
            return nil
        end
        if node.kind == "ScrollFrame" then
            return node
        end
        for i = 1, #(node.children or {}) do
            local found = walk(node.children[i])
            if found then
                return found
            end
        end
        return nil
    end
    return walk(section)
end

local function buildLogTable(rowCount)
    local panel = CreateFrame("Frame")
    panel:SetSize(600, 400)
    panel.__sfPageLayout = { disablePageScroll = true }
    local pageBuilder = SF.SettingsUI:CreatePage(panel)
    local section = pageBuilder:AddSection("Loot Logs")
    section.Content:SetWidth(560)

    local nestedFires = 0
    local getRowsCalls = 0
    local firingNested = false
    local scroll

    SF.SettingsUI.Controls:AddLogTable(section, {
        columns = { { key = "text", label = "Log" } },
        rowHeight = ROW_HEIGHT,
        rowSpacing = ROW_SPACING,
        headerHeight = HEADER_HEIGHT,
        height = 180,
        fillHeight = true,
        getRows = function()
            getRowsCalls = getRowsCalls + 1
            if getRowsCalls > 80 then
                error("AddLogTable Refresh exceeded 80 getRows calls (possible size loop)")
            end
            if firingNested and scroll then
                nestedFires = nestedFires + 1
                fireEvent(scroll, "OnSizeChanged", scroll:GetWidth() or 0, scroll:GetHeight() or 0)
            end
            return makeRows(rowCount)
        end,
    })

    scroll = findScroll(section)
    local visibleHeight = VIEWPORT_ROWS * (ROW_HEIGHT + ROW_SPACING)
    if scroll then
        scroll:SetSize(560, visibleHeight)
    end
    pageBuilder:Finalize()
    return section, scroll, function()
        return getRowsCalls
    end, function(enabled)
        firingNested = enabled
    end, function()
        return nestedFires
    end, pageBuilder
end

-- Nested OnSizeChanged during Refresh must not recurse.
do
    local _, scroll, getCalls, setNested, getNested = buildLogTable(VIEWPORT_ROWS)
    local before = getCalls()
    setNested(true)
    fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
    setNested(false)
    local after = getCalls()
    assertTrue(after - before <= 2, "nested OnSizeChanged does not recursively refresh AddLogTable")
    assertTrue(getNested() >= 1, "nested size notification was delivered during Refresh")
    assertTrue(after <= 80, "getRows stays bounded")
end

-- Scrollbar threshold: N-1, N, N+1, N+2 all terminate.
do
    for _, count in ipairs({ VIEWPORT_ROWS - 1, VIEWPORT_ROWS, VIEWPORT_ROWS + 1, VIEWPORT_ROWS + 2 }) do
        local _, scroll, getCalls = buildLogTable(count)
        local before = getCalls()
        fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
        fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
        local after = getCalls()
        assertTrue(after - before <= 3, "scrollbar-threshold refresh terminates for " .. tostring(count) .. " rows")
    end
end

-- Repeated same-size notifications remain idle after the first refresh.
do
    local _, scroll, getCalls = buildLogTable(VIEWPORT_ROWS + 1)
    fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
    local afterFirst = getCalls()
    fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
    fireEvent(scroll, "OnSizeChanged", 560, scroll:GetHeight())
    assertEq(getCalls(), afterFirst + 2, "same-size notifications still invoke Refresh but each call terminates")
    assertTrue(getCalls() <= afterFirst + 2, "repeated same-size Refresh stays bounded")
end

local function findLogTableRow(section)
    for _, row in ipairs(section._rows or {}) do
        if type(row.__sfLogTableRefresh) == "function" then
            return row
        end
    end
    return nil
end

local function visibleRowTexts(row)
    local texts = {}
    local scroll = row.__sfLogTableScroll
    local content = scroll and scroll.scrollChild
    if not content then
        return texts
    end
    for _, child in ipairs(content.children or {}) do
        if child.kind == "Button" and child:IsShown() and child.Cells then
            local cell = child.Cells[1]
            local value = cell and cell.Text and cell.Text.text or nil
            if type(value) == "string" then
                texts[#texts + 1] = value
            end
        end
    end
    return texts
end

-- #453: callable emptyText must resolve during construction (FontString rejects functions).
do
    local panel = CreateFrame("Frame")
    panel:SetSize(600, 400)
    panel.__sfPageLayout = { disablePageScroll = true }
    local pageBuilder = SF.SettingsUI:CreatePage(panel)
    local section = pageBuilder:AddSection("Callable empty")
    section.Content:SetWidth(560)
    local emptyCalls = 0
    local ok, err = pcall(function()
        SF.SettingsUI.Controls:AddLogTable(section, {
            columns = { { key = "text", label = "Log" } },
            rowHeight = ROW_HEIGHT,
            height = 180,
            emptyText = function()
                emptyCalls = emptyCalls + 1
                return "No matching logs yet."
            end,
            getRows = function()
                return {}
            end,
        })
    end)
    assertTrue(ok, "callable emptyText constructs without FontString type error: " .. tostring(err))
    assertTrue(emptyCalls >= 1, "callable emptyText invoked during construction")
    local row = findLogTableRow(section)
    assertTrue(row ~= nil, "callable emptyText log table row exists")
    pageBuilder:Finalize()
    if row and row.__sfLogTableRefresh then
        row.__sfLogTableRefresh()
    end
    assertTrue(emptyCalls >= 2, "callable emptyText resolves again on refresh")
end

-- #453: scroll context reset/clamp while preserving ordinary same-context refresh.
do
    local panel = CreateFrame("Frame")
    panel:SetSize(600, 400)
    panel.__sfPageLayout = { disablePageScroll = true }
    local pageBuilder = SF.SettingsUI:CreatePage(panel)
    local section = pageBuilder:AddSection("Scroll context")
    section.Content:SetWidth(560)

    local contextKey = "campaign-a|all|all"
    local dataCount = 40
    SF.SettingsUI.Controls:AddLogTable(section, {
        columns = { { key = "text", label = "Log" } },
        rowHeight = ROW_HEIGHT,
        rowSpacing = ROW_SPACING,
        headerHeight = HEADER_HEIGHT,
        height = 180,
        fillHeight = true,
        virtualize = true,
        getScrollContextKey = function()
            return contextKey
        end,
        getRows = function()
            return makeRows(dataCount)
        end,
    })

    local row = findLogTableRow(section)
    local scroll = row and row.__sfLogTableScroll
    assertTrue(row ~= nil and scroll ~= nil, "virtualized log table exposes scroll hooks")
    local visibleHeight = VIEWPORT_ROWS * (ROW_HEIGHT + ROW_SPACING)
    scroll:SetSize(560, visibleHeight)
    pageBuilder:Finalize()
    row.__sfLogTableRefresh()

    local stride = ROW_HEIGHT + ROW_SPACING
    local contentHeight = dataCount * stride - ROW_SPACING
    local maxScroll = math.max(0, contentHeight - visibleHeight)
    assertTrue(maxScroll > stride * 20, "40 rows require scrolling past 25 entries")

    row.__sfLogTableSetVerticalScroll(maxScroll)
    assertEq(row.__sfLogTableGetVerticalScroll(), maxScroll, "scroll reaches oldest entries")
    local bottomTexts = visibleRowTexts(row)
    local sawOldest = false
    for i = 1, #bottomTexts do
        if bottomTexts[i] == "Log 40" then
            sawOldest = true
        end
    end
    assertTrue(sawOldest, "scrolled window includes oldest entry (Log 40)")

    local beforePreserve = row.__sfLogTableGetVerticalScroll()
    row.__sfLogTableRefresh()
    assertEq(row.__sfLogTableGetVerticalScroll(), beforePreserve,
        "same-context refresh preserves scroll offset")

    contextKey = "campaign-b|all|all"
    row.__sfLogTableRefresh()
    assertEq(row.__sfLogTableGetVerticalScroll(), 0,
        "campaign/dataset context change resets scroll")

    row.__sfLogTableSetVerticalScroll(maxScroll)
    contextKey = "campaign-b|Bob|10"
    row.__sfLogTableRefresh()
    assertEq(row.__sfLogTableGetVerticalScroll(), 0,
        "filter context change resets scroll")

    row.__sfLogTableSetVerticalScroll(maxScroll)
    local beforeShrink = row.__sfLogTableGetVerticalScroll()
    dataCount = 8
    row.__sfLogTableRefresh()
    -- Match AddLogTable's viewport: scroll:GetHeight() - 2.
    local shrunkVisible = math.max(1, (scroll:GetHeight() or 0) - 2)
    local shrunkMax = math.max(0, (dataCount * stride - ROW_SPACING) - shrunkVisible)
    local afterShrink = row.__sfLogTableGetVerticalScroll()
    assertTrue(afterShrink <= shrunkMax,
        "shrinking results clamps scroll into range")
    assertTrue(afterShrink < beforeShrink,
        "shrink clamp moves offset down from the prior oversized scroll")

    dataCount = 40
    row.__sfLogTableRefresh()
    row.__sfLogTableSetVerticalScroll(maxScroll)
    dataCount = 0
    row.__sfLogTableRefresh()
    assertEq(row.__sfLogTableGetVerticalScroll(), 0, "empty results reset scroll")

    -- Pool stays bounded across large histories and open/close-style refreshes.
    dataCount = 40
    local poolBefore = row.__sfLogTableRowCount()
    for _ = 1, 6 do
        row.__sfLogTableRefresh()
        row.__sfLogTableSetVerticalScroll(maxScroll)
        row.__sfLogTableSetVerticalScroll(0)
    end
    local poolAfter = row.__sfLogTableRowCount()
    assertTrue(poolBefore > 0, "virtualize creates a row pool")
    assertTrue(poolAfter <= poolBefore + 2, "row-frame pool stays bounded across refreshes")
    assertTrue(poolAfter < 25, "pool is far smaller than a 40-row history")
end

-- Devin review on #502: a recycled cell must not keep showing its previous item
-- tooltip when scrolling rebinds it (link changed or removed). Only a tooltip
-- owned by that cell is touched, and unchanged links cause no tooltip work.
do
    local savedTooltip = GameTooltip
    local savedLootLog = SF.LootLog
    SF.LootLog = {
        ExtractItemHyperlink = function(text)
            if type(text) == "string" and text:match("^item:%d+$") then return text end
            return nil
        end,
        ExtractItemRef = function(text)
            if type(text) == "string" and text:match("^item:%d+$") then return text end
            return nil
        end,
    }
    local tip = { owner = nil, link = nil, shown = false, setLinkCalls = 0, hideCalls = 0 }
    GameTooltip = {
        SetOwner = function(_, owner) tip.owner = owner end,
        IsOwned = function(_, frame) return tip.shown and tip.owner == frame end,
        IsShown = function() return tip.shown end,
        SetHyperlink = function(_, link) tip.link = link; tip.setLinkCalls = tip.setLinkCalls + 1 end,
        SetText = function() end,
        AddLine = function() end,
        Show = function() tip.shown = true end,
        Hide = function() tip.shown = false; tip.owner = nil; tip.hideCalls = tip.hideCalls + 1 end,
    }

    local panel = CreateFrame("Frame")
    panel:SetSize(600, 400)
    panel.__sfPageLayout = { disablePageScroll = true }
    local pageBuilder = SF.SettingsUI:CreatePage(panel)
    local section = pageBuilder:AddSection("Tooltip rebind")
    section.Content:SetWidth(560)
    local function rowsFor()
        local rows = {}
        for i = 1, 40 do
            rows[i] = { text = (i == 3 or i == 7) and ("plain " .. i) or ("item:" .. i) }
        end
        return rows
    end
    SF.SettingsUI.Controls:AddLogTable(section, {
        columns = { { key = "text", label = "Log" } },
        rowHeight = ROW_HEIGHT,
        rowSpacing = ROW_SPACING,
        headerHeight = HEADER_HEIGHT,
        height = 180,
        fillHeight = true,
        virtualize = true,
        getRows = rowsFor,
    })
    local row = findLogTableRow(section)
    row.__sfLogTableScroll:SetSize(560, VIEWPORT_ROWS * (ROW_HEIGHT + ROW_SPACING))
    pageBuilder:Finalize()
    row.__sfLogTableRefresh()

    local function poolFrame(index)
        local n = 0
        for _, child in ipairs(row.__sfLogTableScroll.scrollChild.children) do
            if child.kind == "Button" and child.Cells then
                n = n + 1
                if n == index then return child end
            end
        end
    end
    local frame1 = poolFrame(1)
    local cell1 = frame1.Cells[1]
    local cell2 = poolFrame(2).Cells[1]
    assertEq(cell1.hyperlink, "item:1", "pool frame 1 starts bound to row 1")

    -- Hover once, then scroll so the same frame is rebound to row 2.
    fireEvent(cell1, "OnEnter")
    assertEq(tip.link, "item:1", "hover shows the bound item")
    assertTrue(tip.owner == cell1 and tip.shown, "tooltip is owned by the hovered cell")
    row.__sfLogTableSetVerticalScroll(ROW_HEIGHT + ROW_SPACING)
    assertEq(cell1.hyperlink, "item:2", "hovered cell was rebound to the next row")
    assertEq(tip.link, "item:2", "tooltip follows the rebound item instead of the previous one")
    assertTrue(tip.shown and tip.owner == cell1, "tooltip stays owned by the same cell")
    assertEq(cell1.itemRef, "item:2", "click target is the rebound item")

    -- Rebinding with the same link does no tooltip work (refresh, same data).
    local callsBefore, hidesBefore = tip.setLinkCalls, tip.hideCalls
    row.__sfLogTableRefresh()
    row.__sfLogTableRefresh()
    assertEq(tip.setLinkCalls, callsBefore, "unchanged links do not reset the tooltip")
    assertEq(tip.hideCalls, hidesBefore, "unchanged links do not hide the tooltip")

    -- Link removal: rebinding to a row with no item hides the tooltip.
    row.__sfLogTableSetVerticalScroll(2 * (ROW_HEIGHT + ROW_SPACING))
    assertEq(cell1.hyperlink, nil, "cell rebound to a row without an item link")
    assertTrue(not tip.shown, "tooltip is dismissed when the link is removed")
    assertEq(cell1.itemRef, nil, "click target is cleared with the link")

    -- Unrelated tooltip owner is left alone when a different cell is rebound.
    local outside = CreateFrame("Frame")
    GameTooltip:SetOwner(outside)
    GameTooltip:SetText("unrelated")
    GameTooltip:Show()
    local setBefore, hideBefore = tip.setLinkCalls, tip.hideCalls
    row.__sfLogTableSetVerticalScroll(3 * (ROW_HEIGHT + ROW_SPACING))
    assertTrue(tip.shown and tip.owner == outside, "an unrelated tooltip owner is untouched by rebinds")
    assertEq(tip.setLinkCalls, setBefore, "no hyperlink is pushed onto an unrelated tooltip")
    assertEq(tip.hideCalls, hideBefore, "an unrelated tooltip is not hidden")
    GameTooltip:Hide()

    -- A hovered cell that is NOT the tooltip owner (tooltip owned by another cell) is untouched.
    fireEvent(cell2, "OnEnter")
    local owned = tip.owner
    assertTrue(owned == cell2, "second cell owns the tooltip")
    local before = tip.setLinkCalls
    local linkBefore = tip.link
    row.__sfLogTableSetVerticalScroll(0) -- rebinds cell1 (not the owner)
    assertTrue(tip.owner == cell2, "rebinding another cell keeps the owner's tooltip")
    -- cell2 itself is rebound too (its link changes), so it is refreshed, not cell1.
    assertTrue(tip.setLinkCalls >= before and tip.link == cell2.hyperlink, "owner cell tooltip matches its own rebound item")
    assertTrue(linkBefore ~= nil, "tooltip had a link before rebind")

    GameTooltip:Hide()
    fireEvent(cell2, "OnLeave")

    -- Item -> plain text -> item with the pointer stationary (no second OnEnter),
    -- and no unrelated tooltip showing. Rows: 1,2 item; 3 plain; 4,5 item.
    row.__sfLogTableSetVerticalScroll(0)
    fireEvent(cell1, "OnEnter")
    assertEq(tip.link, "item:1", "stationary pointer: item tooltip opens on hover")
    row.__sfLogTableSetVerticalScroll(2 * (ROW_HEIGHT + ROW_SPACING)) -- plain
    assertTrue(not tip.shown, "stationary pointer: plain entry dismisses the tooltip")
    row.__sfLogTableSetVerticalScroll(3 * (ROW_HEIGHT + ROW_SPACING)) -- item 4
    assertEq(cell1.hyperlink, "item:4", "cell rebound to the next item")
    assertTrue(tip.shown and tip.owner == cell1 and tip.link == "item:4",
        "stationary pointer: tooltip returns for the next item without a new OnEnter")
    local reopenCalls = tip.setLinkCalls
    row.__sfLogTableRefresh()
    assertEq(tip.setLinkCalls, reopenCalls, "unchanged link after reopen does no tooltip work")

    -- An unrelated tooltip showing blocks the reopen (no stealing).
    row.__sfLogTableSetVerticalScroll(2 * (ROW_HEIGHT + ROW_SPACING)) -- plain again
    GameTooltip:SetOwner(outside)
    GameTooltip:SetText("unrelated")
    GameTooltip:Show()
    row.__sfLogTableSetVerticalScroll(3 * (ROW_HEIGHT + ROW_SPACING)) -- item 4, hovered cell
    assertTrue(tip.shown and tip.owner == outside, "hovered recycled cell does not steal an unrelated tooltip")
    GameTooltip:Hide()
    fireEvent(cell1, "OnLeave")

    -- Not hovered: a recycled cell never opens a tooltip on rebind.
    row.__sfLogTableSetVerticalScroll(2 * (ROW_HEIGHT + ROW_SPACING)) -- plain
    local hoverlessCalls = tip.setLinkCalls
    row.__sfLogTableSetVerticalScroll(3 * (ROW_HEIGHT + ROW_SPACING)) -- item 4
    assertEq(tip.setLinkCalls, hoverlessCalls, "no tooltip for a recycled cell outside hover")
    assertTrue(not tip.shown, "tooltip stays closed when the pointer is not on the cell")

    -- Hidden row: production must dismiss a tooltip owned by a row it hides, and a later
    -- rebind of that pooled frame to a different link (pointer elsewhere) must stay silent.
    local ROW_STRIDE = ROW_HEIGHT + ROW_SPACING
    row.__sfLogTableSetVerticalScroll(0)
    local lastIndex = row.__sfLogTableRowCount()
    local lastFrame = poolFrame(lastIndex)
    local lastCell = lastFrame.Cells[1]
    assertEq(lastCell.hyperlink, "item:" .. lastIndex, "last pool frame is bound to an item row")
    fireEvent(lastCell, "OnEnter")
    assertTrue(lastCell.__sfHovered == true and tip.shown and tip.owner == lastCell, "last pool cell is hovered and owns the tooltip")
    -- Do NOT hide the tooltip ourselves: the shrink must hide the row and dismiss it.
    row.__sfLogTableScroll:SetSize(560, 3 * ROW_STRIDE)
    row.__sfLogTableRefresh()
    assertTrue(not lastFrame:IsShown(), "shrinking the viewport hides the last pooled row")
    assertTrue(not tip.shown, "production dismisses a tooltip owned by a hidden row")
    assertTrue(lastCell.__sfHovered == false, "hiding a pooled row clears its hover")
    local calls = tip.setLinkCalls
    row.__sfLogTableSetVerticalScroll(ROW_STRIDE) -- offset shifts; hidden frame keeps its old link
    row.__sfLogTableScroll:SetSize(560, VIEWPORT_ROWS * ROW_STRIDE) -- frame reshown, bound to a different row
    assertTrue(lastFrame:IsShown() and lastCell.hyperlink ~= "item:" .. lastIndex, "pooled frame rebinds to a different link")
    assertEq(tip.setLinkCalls, calls, "rebinding a formerly hidden row opens no tooltip")
    assertTrue(not tip.shown, "no tooltip is shown for the rebound frame outside hover")
    row.__sfLogTableSetVerticalScroll(0)

    -- Pool stays bounded through the tooltip scenario.
    assertTrue(row.__sfLogTableRowCount() < 25, "virtualized pool stays bounded")

    GameTooltip = savedTooltip
    SF.LootLog = savedLootLog
end

-- Tall windows: the pool follows the viewport (never the history), the final row is
-- reachable, the bound window covers both viewport ends at every scroll position, and
-- pool growth/shrink is stable. Two configurations: Loot Logs-like (spacing 1) and
-- Guild Supplies Logs-like (rowHeight 22, default spacing, no overrides). Both pages use
-- this same AddLogTable renderer with no maxVirtualRows override.
do
    local function runConfig(label, tableOpts, stride)
        local function build(total, viewportRows)
            local panel = CreateFrame("Frame")
            panel:SetSize(600, 400)
            panel.__sfPageLayout = { disablePageScroll = true }
            local pageBuilder = SF.SettingsUI:CreatePage(panel)
            local section = pageBuilder:AddSection(label)
            section.Content:SetWidth(560)
            local def = { columns = { { key = "text", label = "Log" } }, fillHeight = true, virtualize = true,
                getRows = function() return makeRows(total) end }
            for k, v in pairs(tableOpts) do def[k] = v end
            SF.SettingsUI.Controls:AddLogTable(section, def)
            local row = findLogTableRow(section)
            row.__sfLogTableScroll:SetSize(560, viewportRows * stride)
            pageBuilder:Finalize()
            row.__sfLogTableRefresh()
            return row
        end
        local function boundIndexes(row)
            local first, last, count
            for _, text in ipairs(visibleRowTexts(row)) do
                local n = tonumber(text:match("^Log (%d+)$"))
                if n then
                    first = (first and math.min(first, n)) or n
                    last = (last and math.max(last, n)) or n
                    count = (count or 0) + 1
                end
            end
            return first, last, count or 0
        end
        local function check(row, total, viewportRows, tag)
            local vh = math.max(1, row.__sfLogTableScroll:GetHeight() - 2)
            local off = row.__sfLogTableGetVerticalScroll()
            local first, last, count = boundIndexes(row)
            local expectedFirst = math.floor(off / stride) + 1
            local lastVisible = math.min(total, math.floor((off + vh - 1) / stride) + 1)
            assertTrue(first ~= nil and first <= expectedFirst and last >= lastVisible and count == last - first + 1,
                string.format("%s %s: bound %s..%s covers viewport rows %d..%d", label, tag, tostring(first), tostring(last), expectedFirst, lastVisible))
            return first, last, count
        end
        local pools = {}
        for _, viewportRows in ipairs({ 20, 45, 70, 120 }) do
            for _, total in ipairs({ 100, 300, 5000 }) do
                local row = build(total, viewportRows)
                local contentH = total * stride - (tableOpts.rowSpacing or 1)
                local vh = row.__sfLogTableScroll:GetHeight() - 2
                local maxScroll = math.max(0, contentH - vh)
                local tag = viewportRows .. "r/" .. total
                check(row, total, viewportRows, tag .. " top")
                row.__sfLogTableSetVerticalScroll(math.floor(maxScroll / 2) + 5)
                check(row, total, viewportRows, tag .. " mid")
                row.__sfLogTableSetVerticalScroll(maxScroll)
                local _, last = check(row, total, viewportRows, tag .. " bottom")
                if maxScroll > 0 then
                    assertEq(last, total, label .. " " .. tag .. ": final row reachable at max scroll")
                end
                local pool = row.__sfLogTableRowCount()
                assertTrue(pool <= math.ceil(vh / stride) + 2, string.format("%s %s: pool %d bounded by viewport", label, tag, pool))
                pools[viewportRows] = pools[viewportRows] or {}
                pools[viewportRows][#pools[viewportRows] + 1] = pool
            end
            local p = pools[viewportRows]
            assertEq(p[3], p[2], label .. " viewport " .. viewportRows .. ": pool identical for 300 and 5000 rows")
        end
        -- Grow then shrink: frames follow the viewport, stable across cycles, no growth afterwards.
        local row = build(5000, 20)
        local small = row.__sfLogTableRowCount()
        row.__sfLogTableScroll:SetSize(560, 100 * stride)
        local big = row.__sfLogTableRowCount()
        assertTrue(big > 48 and big > small, label .. ": pool grows with the viewport (" .. small .. " -> " .. big .. ")")
        for _ = 1, 10 do
            row.__sfLogTableScroll:SetSize(560, 20 * stride)
            row.__sfLogTableScroll:SetSize(560, 100 * stride)
        end
        assertEq(row.__sfLogTableRowCount(), big, label .. ": pool is stable across resize cycles")
        local _, _, shownTall = boundIndexes(row)
        row.__sfLogTableScroll:SetSize(560, 20 * stride)
        local _, _, shownSmall = boundIndexes(row)
        assertTrue(shownSmall < shownTall and shownSmall <= math.ceil((20 * stride - 2) / stride) + 2, label .. ": shrinking hides surplus rows")
    end
    runConfig("Loot Logs-like", { rowHeight = ROW_HEIGHT, rowSpacing = ROW_SPACING, headerHeight = HEADER_HEIGHT, height = 180 }, ROW_HEIGHT + ROW_SPACING)
    runConfig("Guild Supplies Logs-like", { rowHeight = 22, minHeight = 280 }, 22 + 1)
end

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
