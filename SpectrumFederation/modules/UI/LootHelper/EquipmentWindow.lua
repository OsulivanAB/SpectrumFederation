-- modules/UI/LootHelper/EquipmentWindow.lua
local addonName, SF = ...

-- luacheck: globals INVSLOT_HEAD INVSLOT_NECK INVSLOT_SHOULDER INVSLOT_BACK INVSLOT_CHEST INVSLOT_WRIST INVSLOT_HAND INVSLOT_WAIST INVSLOT_LEGS INVSLOT_FEET
-- luacheck: globals INVSLOT_FINGER1 INVSLOT_FINGER2 INVSLOT_TRINKET1 INVSLOT_TRINKET2 INVSLOT_MAINHAND INVSLOT_OFFHAND
-- luacheck: globals GameTooltip GetItemInfoInstant GetItemIcon

SF.LootHelperWindow = SF.LootHelperWindow or {}
local LH = SF.LootHelperWindow

LH.EquipmentWindow = LH.EquipmentWindow or {}
local EquipmentWindow = LH.EquipmentWindow

-- Constants
local TITLE_HEIGHT = 28
local PADDING = 8  -- Reduced from 10 to minimize extra space
local ICON_SIZE = 32
local ICON_SPACING = 4
local NUM_ROWS = 9
local NUM_COLS = 4

-- Four-column grid (no horizontal spacing):
-- - Col 1 and 4 hold the "outer" equipment slots
-- - Col 2 and 3 are the center gap, used only on the bottom row (Weapon/OffHand)
local GRID_COL_X = {
    0,
    ICON_SIZE,
    ICON_SIZE * 2,
    ICON_SIZE * 3,
}

-- Calculate window dimensions based on content
-- Width: left padding + four columns + right padding
local CONTENT_WIDTH = (ICON_SIZE * NUM_COLS) + (PADDING * 2)
local WINDOW_WIDTH = CONTENT_WIDTH + 8  -- Minimal backdrop insets

-- Height: title bar + top gap + padding + icons + spacing + padding
local CONTENT_HEIGHT = (ICON_SIZE * NUM_ROWS) + (ICON_SPACING * (NUM_ROWS - 1))
local WINDOW_HEIGHT = TITLE_HEIGHT + 6 + PADDING + CONTENT_HEIGHT + PADDING
local ISSUE_OVERLAY_MAX_ALPHA = 0.30
local ISSUE_OVERLAY_CROP_RATIO = 0.07

-- Min/max height constraints (for dynamic sizing if needed)
local WINDOW_MIN_HEIGHT = WINDOW_HEIGHT
local WINDOW_MAX_HEIGHT = WINDOW_HEIGHT
local WINDOW_HEIGHT_RATIO = 0.5  -- 50% of main window height (used in ShowForMember)

-- Slot definitions with paperdoll textures
-- Left column slots
local LEFT_SLOTS = {
    { key = "Head",      texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Head" },
    { key = "Neck",      texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Neck" },
    { key = "Shoulder",  texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Shoulder" },
    { key = "Back",      texture = "Interface\\Icons\\INV_Misc_Cape_01" },
    { key = "Chest",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Chest" },
    { key = nil,         texture = nil },  -- EMPTY (shirt placeholder)
    { key = nil,         texture = nil },  -- EMPTY (tabard placeholder)
    { key = "Bracers",   texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Wrists" },
    { key = "Weapon",    texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-MainHand" },
}

-- Right column slots
local RIGHT_SLOTS = {
    { key = "Hands",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Hands" },
    { key = "Belt",      texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Waist" },
    { key = "Pants",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Legs" },
    { key = "Boots",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Feet" },
    { key = "Ring1",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Finger" },
    { key = "Ring2",     texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Finger" },
    { key = "Trinket1",  texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Trinket" },
    { key = "Trinket2",  texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Trinket" },
    { key = "OffHand",   texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-SecondaryHand" },
}

local SLOT_KEY_TO_INVENTORY = {
    Head = INVSLOT_HEAD,
    Neck = INVSLOT_NECK,
    Shoulder = INVSLOT_SHOULDER,
    Back = INVSLOT_BACK,
    Chest = INVSLOT_CHEST,
    Bracers = INVSLOT_WRIST,
    Hands = INVSLOT_HAND,
    Belt = INVSLOT_WAIST,
    Pants = INVSLOT_LEGS,
    Boots = INVSLOT_FEET,
    Ring1 = INVSLOT_FINGER1,
    Ring2 = INVSLOT_FINGER2,
    Trinket1 = INVSLOT_TRINKET1,
    Trinket2 = INVSLOT_TRINKET2,
    Weapon = INVSLOT_MAINHAND,
    OffHand = INVSLOT_OFFHAND,
}

-- Helper function to get class icon
local function GetClassIcon(className)
    className = className and string.upper(className) or "UNKNOWN"
    if SF.WOW_CLASSES and SF.WOW_CLASSES[className] and SF.WOW_CLASSES[className].textureFile then
        return SF.WOW_CLASSES[className].textureFile
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

-- Helper function to get spec icon
-- Supports both raid units and the player when not in raid
local function TryGetSpecIcon(unit, memberId)
    -- If no unit but memberId is provided, check if it's the player
    if not unit and memberId then
        if SF.NameUtil and SF.NameUtil.GetSelfId then
            local selfId = SF.NameUtil.GetSelfId()
            if selfId and SF.NameUtil.SamePlayer and SF.NameUtil.SamePlayer(memberId, selfId) then
                unit = "player"
            end
        end
    end

    if not unit then return nil end

    if UnitIsUnit(unit, "player") and GetSpecialization and GetSpecializationInfo then
        local specIndex = GetSpecialization()
        if specIndex then
            local _, _, _, icon = GetSpecializationInfo(specIndex)
            if icon then return icon end
        end
    end

    if GetInspectSpecialization and GetSpecializationInfoByID and CanInspect and CanInspect(unit) then
        local specID = GetInspectSpecialization(unit)
        if specID and specID > 0 then
            local _, _, _, icon = GetSpecializationInfoByID(specID)
            if icon then return icon end
        end
    end

    return nil
end

local function ResolveDisplayUnit(rowModel)
    if rowModel and rowModel.unit then
        return rowModel.unit
    end

    local memberId = rowModel and rowModel.memberId or nil
    if memberId and SF.NameUtil and SF.NameUtil.GetSelfId and SF.NameUtil.SamePlayer then
        local selfId = SF.NameUtil.GetSelfId()
        if selfId and SF.NameUtil.SamePlayer(memberId, selfId) then
            return "player"
        end
    end

    return nil
end

local function SetIssueOverlayShown(texture, shown)
    if not texture then
        return
    end

    if shown then
        texture:SetAlpha(ISSUE_OVERLAY_MAX_ALPHA)
        texture:Show()
        return
    end

    texture:Hide()
end

local function SetIssueOverlayToVisibleIconArea(texture, parent)
    local inset = math.floor((ICON_SIZE * ISSUE_OVERLAY_CROP_RATIO) + 0.5)
    if inset > 0 then
        -- Expand by one pixel so the overlay better matches the visible icon without restoring the border artifact.
        inset = inset - 1
    end
    texture:ClearAllPoints()
    texture:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, -inset)
    texture:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, inset)
end

-- Create the equipment window frame
function EquipmentWindow:Create()
    if self._frame then
        return self._frame
    end

    if SF.Debug then
        SF.Debug:Info("LH_EQUIPMENT", "Creating equipment window frame")
    end

    local frame = CreateFrame("Frame", "SF_EquipmentWindow", UIParent, "BackdropTemplate")
    frame:SetSize(WINDOW_WIDTH, WINDOW_HEIGHT)
    frame:SetClampedToScreen(true)
    frame:SetFrameStrata("MEDIUM")
    frame:SetFrameLevel(100)  -- Above main window
    frame:Hide()

    -- Backdrop (match main window style)
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true,
        tileSize = 8,
        edgeSize = 12,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    frame:SetBackdropColor(0, 0, 0, 0.60)
    frame:SetBackdropBorderColor(0.65, 0.65, 0.65, 0.65)

    -- Title bar
    local title = CreateFrame("Frame", nil, frame)
    title:SetHeight(TITLE_HEIGHT)
    title:SetPoint("TOPLEFT", frame, "TOPLEFT", 6, -6)
    title:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -6, -6)
    frame.Title = title

    local titleBG = title:CreateTexture(nil, "BACKGROUND")
    titleBG:SetAllPoints(title)
    titleBG:SetColorTexture(0.08, 0.08, 0.08, 0.85)
    title.BG = titleBG

    -- Left icon (class/spec)
    local icon = title:CreateTexture(nil, "ARTWORK")
    icon:SetSize(20, 20)
    icon:SetPoint("LEFT", title, "LEFT", 8, 0)
    title.Icon = icon

    -- Title text
    local titleText = title:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    titleText:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    titleText:SetPoint("RIGHT", title, "RIGHT", -30, 0)
    titleText:SetJustifyH("LEFT")
    titleText:SetWordWrap(false)
    titleText:SetMaxLines(1)
    titleText:SetText("Equipment")
    title.Text = titleText

    -- Close button
    local close = CreateFrame("Button", nil, title, "UIPanelCloseButton")
    close:SetPoint("RIGHT", title, "RIGHT", -4, 0)
    close:SetSize(20, 20)
    close:SetScript("OnClick", function()
        EquipmentWindow:Hide()
    end)
    title.Close = close

    -- Content area
    local content = CreateFrame("Frame", nil, frame)
    content:SetPoint("TOPLEFT", frame, "TOPLEFT", PADDING, -(TITLE_HEIGHT + 6 + PADDING))
    content:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -PADDING, PADDING)
    frame.Content = content

    -- Create gear grid
    self:_CreateGearGrid(content)

    self._frame = frame
    return frame
end

-- Create the gear slot grid
function EquipmentWindow:_CreateGearGrid(content)
    local buttons = {}

    local function CreateSlotButton(parent, slotInfo, x, y)
        if not slotInfo.key then
            -- Empty placeholder
            local placeholder = CreateFrame("Frame", nil, parent)
            placeholder:SetSize(ICON_SIZE, ICON_SIZE)
            placeholder:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
            
            -- Faint border for visual alignment
            local border = placeholder:CreateTexture(nil, "BACKGROUND")
            border:SetAllPoints(placeholder)
            border:SetColorTexture(0.3, 0.3, 0.3, 0.2)
            
            return nil
        end

        local btn = CreateFrame("Button", nil, parent)
        btn:SetSize(ICON_SIZE, ICON_SIZE)
        btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, -y)
        btn.slotKey = slotInfo.key

        -- Icon texture
        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints(btn)
        icon:SetTexture(slotInfo.texture)
        icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)  -- Crop edges
        btn.Icon = icon
        btn.defaultTexture = slotInfo.texture

        -- Hover highlight (shown on mouseover)
        local hl = btn:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints(btn)
        hl:SetColorTexture(1, 1, 1, 0.3)  -- Brighter white highlight for hover

        -- "Used" overlay (golden border, shown when slot is used)
        local overlay = btn:CreateTexture(nil, "OVERLAY")
        
        -- Border offset - adjust this value to change border appearance
        local borderOffset = 10
        overlay:SetPoint("TOPLEFT", btn, "TOPLEFT", -borderOffset, borderOffset)
        overlay:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", borderOffset, -borderOffset)
        
        overlay:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
        overlay:SetBlendMode("ADD")
        overlay:SetVertexColor(1, 0.8, 0, 0.8)  -- Golden glow
        overlay:Hide()
        btn.UsedOverlay = overlay

        local issueOverlay = btn:CreateTexture(nil, "OVERLAY")
        SetIssueOverlayToVisibleIconArea(issueOverlay, icon)
        issueOverlay:SetColorTexture(1, 0, 0, 1)
        issueOverlay:Hide()
        btn.IssueOverlay = issueOverlay

        return btn
    end

    -- Create left column
    for i = 1, NUM_ROWS do
        local y = (i - 1) * (ICON_SIZE + ICON_SPACING)
        local x = (i == NUM_ROWS) and GRID_COL_X[2] or GRID_COL_X[1]
        local btn = CreateSlotButton(content, LEFT_SLOTS[i], x, y)
        if btn then
            table.insert(buttons, btn)
        end
    end

    -- Create right column; bottom row (OffHand) is intentionally centered
    for i = 1, NUM_ROWS do
        local y = (i - 1) * (ICON_SIZE + ICON_SPACING)
        local x = (i == NUM_ROWS) and GRID_COL_X[3] or GRID_COL_X[4]
        local btn = CreateSlotButton(content, RIGHT_SLOTS[i], x, y)
        if btn then
            table.insert(buttons, btn)
        end
    end

    content.SlotButtons = buttons
end

-- Show equipment window for a specific member
function EquipmentWindow:ShowForMember(mainFrame, rowModel, memberObj, canAdmin, profile)
    self:Create()

    if SF.Debug then
        SF.Debug:Info("LH_EQUIPMENT", "ShowForMember: member=%s, canAdmin=%s", 
            tostring(rowModel and rowModel.memberId), tostring(canAdmin))
    end

    -- Check if we're already showing this member - if so, toggle off
    if self:IsShown() and self._rowModel and self._rowModel.memberId == rowModel.memberId then
        if SF.Debug then
            SF.Debug:Verbose("LH_EQUIPMENT", "ShowForMember: Toggling off (same member)")
        end
        self:Hide()
        return
    end

    -- If showing different member, continue to show new member
    self._mainFrame = mainFrame
    self._rowModel = rowModel
    self._memberObj = memberObj
    self._canAdmin = canAdmin
    self._profile = profile or (rowModel and rowModel.profile)

    -- Update member info
    self:SetMember(rowModel, memberObj, canAdmin)

    -- Position relative to main frame
    self:_UpdatePosition()

    -- Hook main window resize
    if mainFrame and not self._resizeHooked then
        mainFrame:HookScript("OnSizeChanged", function()
            if self:IsShown() then
                self:_UpdatePosition()
            end
        end)
        self._resizeHooked = true
    end

    self._frame:Show()
end

-- Update the position based on main window
function EquipmentWindow:_UpdatePosition()
    if not self._frame or not self._mainFrame then return end

    -- Fixed size window, just update position to stay anchored
    self._frame:ClearAllPoints()
    self._frame:SetPoint("TOPLEFT", self._mainFrame, "TOPRIGHT", 8, 0)
end

-- Hide the equipment window
function EquipmentWindow:Hide()
    if self._frame then
        self._frame:Hide()
    end
end

-- Check if window is shown
function EquipmentWindow:IsShown()
    return self._frame and self._frame:IsShown() or false
end

-- Set/update the member being displayed
function EquipmentWindow:SetMember(rowModel, memberObj, canAdmin)
    if not self._frame then return end

    self._rowModel = rowModel
    self._memberObj = memberObj
    self._canAdmin = canAdmin
    self._unit = ResolveDisplayUnit(rowModel)

    -- Update title icon (pass both unit and memberId for player detection when not in raid)
    local icon = TryGetSpecIcon(self._unit, rowModel.memberId) or GetClassIcon(rowModel.class)
    self._frame.Title.Icon:SetTexture(icon)

    -- Refresh sets the title, which also carries the updating status.
    -- Refresh armor state
    self:Refresh()
end

function EquipmentWindow:_GetEquipmentIssuesByInventorySlot()
    local unit = self._unit
    if not unit or not SF.RaidCheck or not SF.RaidCheck.GetTroubleshootingSlotsForUnit then
        return nil
    end

    local snapshot = SF.RaidCheck:GetTroubleshootingSlotsForUnit(unit)
    local issuesByInventory = {}

    for _, slot in ipairs(snapshot and snapshot.slots or {}) do
        if slot and slot.inventorySlot then
            issuesByInventory[slot.inventorySlot] = (slot.missingEnchant or slot.missingGems or slot.missingItem) and true or false
        end
    end

    return issuesByInventory
end

-- Refresh armor state display
function EquipmentWindow:Refresh()
    if not self._frame or not self._frame.Content then return end
    if not self._memberObj then return end

    local profile = self._profile
    if self._frame.Title and self._frame.Title.Text then
        local name = (self._rowModel and self._rowModel.displayName) or "Unknown"
        if profile and SF.LootDerivation and SF.LootDerivation.IsUpdating(profile) then
            local status = SF.LocaleText and SF.LocaleText("LOOT_VIEW_UPDATING", "Updating") or "Updating"
            name = string.format("%s (%s)", name, status)
        end
        self._frame.Title.Text:SetText(name)
    end
    local itemAware = profile and profile.IsItemAwareEquipmentPopup and profile:IsItemAwareEquipmentPopup()
    local memberId = self._rowModel and self._rowModel.memberId
    local bisSlots = nil
    if itemAware and profile and profile.GetIdentityBisSlots and memberId then
        bisSlots = profile:GetIdentityBisSlots(memberId)
    end

    local armor = nil
    if self._memberObj.GetArmorStatuses then
        armor = self._memberObj:GetArmorStatuses()
    elseif self._memberObj.armor then
        armor = self._memberObj.armor
    end

    if not armor then return end

    local function ItemIcon(link)
        if type(link) ~= "string" or link == "" then
            return nil
        end
        if GetItemInfoInstant then
            local ok, _, _, _, _, icon = pcall(GetItemInfoInstant, link)
            if ok and icon then
                return icon
            end
        end
        if GetItemIcon then
            local ok, icon = pcall(GetItemIcon, link)
            if ok then
                return icon
            end
        end
        return nil
    end

    local function SetItemTooltip(btn, itemLink)
        btn:SetScript("OnEnter", function(selfBtn)
            if GameTooltip and itemLink then
                GameTooltip:SetOwner(selfBtn, "ANCHOR_RIGHT")
                GameTooltip:SetHyperlink(itemLink)
                GameTooltip:Show()
            end
        end)
        btn:SetScript("OnLeave", function()
            if GameTooltip then
                GameTooltip:Hide()
            end
        end)
    end

    local buttons = self._frame.Content.SlotButtons or {}
    for _, btn in ipairs(buttons) do
        local slotKey = btn.slotKey
        if slotKey and armor[slotKey] ~= nil then
            local cell = bisSlots and bisSlots[slotKey]
            local used = armor[slotKey] == true
            local itemLink = cell and (cell.itemLink or cell.itemString)
            local itemAwareOccupied = itemAware and cell and cell.state and cell.state ~= "AVAILABLE"

            if itemAwareOccupied and itemLink and ItemIcon(itemLink) then
                btn.Icon:SetTexture(ItemIcon(itemLink))
                btn.Icon:SetDesaturated(false)
                btn.Icon:SetVertexColor(1, 1, 1, 1)
                if btn.UsedOverlay then
                    btn.UsedOverlay:Show()
                end
                SetItemTooltip(btn, itemLink)
            elseif itemAwareOccupied and cell.state == "LEGACY_UNKNOWN" then
                btn.Icon:SetTexture(btn.defaultTexture)
                btn.Icon:SetDesaturated(false)
                btn.Icon:SetVertexColor(1, 0.82, 0.2, 1)
                if btn.UsedOverlay then
                    btn.UsedOverlay:Show()
                end
                btn:SetScript("OnEnter", function(selfBtn)
                    if GameTooltip then
                        GameTooltip:SetOwner(selfBtn, "ANCHOR_RIGHT")
                        GameTooltip:SetText("Consumed opportunity — item unknown")
                        GameTooltip:AddLine("An administrator may associate an awarded item later through Gear Override.", 1, 1, 1, true)
                        GameTooltip:Show()
                    end
                end)
                btn:SetScript("OnLeave", function()
                    if GameTooltip then
                        GameTooltip:Hide()
                    end
                end)
            else
                btn.Icon:SetTexture(btn.defaultTexture or btn.Icon:GetTexture())
                if used or itemAwareOccupied then
                    btn.Icon:SetDesaturated(false)
                    btn.Icon:SetVertexColor(1, 1, 1, 1)
                    if btn.UsedOverlay then
                        btn.UsedOverlay:Show()
                    end
                else
                    btn.Icon:SetDesaturated(true)
                    btn.Icon:SetVertexColor(0.6, 0.6, 0.6, 0.8)
                    if btn.UsedOverlay then
                        btn.UsedOverlay:Hide()
                    end
                end
                if itemAwareOccupied and itemLink then
                    SetItemTooltip(btn, itemLink)
                else
                    btn:SetScript("OnEnter", nil)
                    btn:SetScript("OnLeave", nil)
                end
            end

            if btn.IssueOverlay then
                SetIssueOverlayShown(btn.IssueOverlay, false)
            end

            if itemAware then
                btn:EnableMouse(true)
                if self._canAdmin then
                    btn:SetScript("OnClick", function()
                        self:_OpenGearOverride(slotKey)
                    end)
                else
                    btn:SetScript("OnClick", nil)
                end
            elseif self._canAdmin then
                btn:EnableMouse(true)
                btn:SetScript("OnClick", function()
                    self:_OnSlotClicked(slotKey)
                end)
            else
                btn:EnableMouse(false)
                btn:SetScript("OnClick", nil)
            end
        end
    end
end

function EquipmentWindow:_OpenGearOverride(slotKey)
    if not self._canAdmin or not slotKey then
        return false
    end
    local memberId = self._rowModel and self._rowModel.memberId
    if type(memberId) ~= "string" or memberId == "" then
        return false
    end
    local requested = false
    if SF.LootHelperBis and SF.LootHelperBis.RequestGearOverrideFocus then
        requested = SF.LootHelperBis.RequestGearOverrideFocus(memberId, slotKey) and true or false
    end
    if not requested then
        return false
    end
    if SF.Debug then
        SF.Debug:Info("LH_EQUIPMENT", "Open Gear Override: member=%s slot=%s", tostring(memberId), tostring(slotKey))
    end
    if SF.SettingsWindow and SF.SettingsWindow.ShowPage then
        SF.SettingsWindow:ShowPage("lootHelperCharacter")
    end
    return true
end

-- Handle slot click (toggle equipment in manual mode, Gear Override when item-aware)
function EquipmentWindow:_OnSlotClicked(slotKey)
    if not self._memberObj or not self._canAdmin then return end
    if not slotKey then return end

    local profile = self._profile
    if profile and profile.IsItemAwareEquipmentPopup and profile:IsItemAwareEquipmentPopup() then
        self:_OpenGearOverride(slotKey)
        return
    end

    if SF.Debug then
        SF.Debug:Info("LH_EQUIPMENT", "ToggleSlot: member=%s, slot=%s", 
            tostring(self._rowModel and self._rowModel.memberId), tostring(slotKey))
    end

    -- Call member toggle
    if self._memberObj.ToggleEquipment then
        local ok, _, reason = pcall(function()
            return self._memberObj:ToggleEquipment(slotKey, { profile = self._profile })
        end)
        if ok and reason == "updating" and GameTooltip then
            local fallback = "Gear data is still updating. Try again in a moment."
            GameTooltip:SetOwner(self._frame, "ANCHOR_RIGHT")
            GameTooltip:SetText(SF.LocaleText and SF.LocaleText("LOOT_GEAR_UPDATING", fallback) or fallback)
            GameTooltip:Show()
        end

        if ok then
            -- DATA_CHANGED event is automatically fired via Events.lua hook
            -- Refresh immediately
            self:Refresh()
        end
    end
end
