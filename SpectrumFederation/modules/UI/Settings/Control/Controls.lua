-- modules/UI/Settings/Controls/Controls.lua
local _, SF = ...

SF.SettingsUI = SF.SettingsUI or {}
local UI = SF.SettingsUI
UI.Controls = UI.Controls or {}
local Controls = UI.Controls

local Store = SF.SettingsStore
local Style = UI.Style or {}
local OpaqueMenu = UI.OpaqueMenu or {}
local R = Style.Row or {}

local LABEL_WIDTH   = R.labelWidth or 220
local GUTTER        = R.gutter or 16
local CONTROL_WIDTH = R.controlWidth or 240
local ADMIN_ONLY_SUFFIX = "|cffff4040(Admin Only)|r"
local OWNER_ONLY_SUFFIX = "|cffff4040(Owner Only)|r"

local function ApplyOpaqueDropdownMenuStyle(dropdown)
	if OpaqueMenu.ApplyDropdownMenuStyle then
		OpaqueMenu.ApplyDropdownMenuStyle(dropdown)
	end
end

-- Evaluate a value or thunk to a boolean with default
-- @param v any Boolean, function returning boolean, or nil
-- @param defaultValue boolean Default to use if v is nil or errors
-- @return boolean Resolved boolean
local function EvalBool(v, defaultValue)
	if v == nil then return defaultValue end
	if type(v) == "function" then
		local ok, res = pcall(v)
		if ok then
			return res and true or false
		end
		return defaultValue
	end
	return v and true or false
end

-- Request a layout reflow for a section or its page builder
-- @param section table Section frame/table containing reflow methods
-- @return nil
local function RequestSectionReflow(section)
	if not section then return end
	if section.RequestReflow then
		section:RequestReflow()
		return
	end
	if section.ReflowRows then
		section:ReflowRows()
		return
	end
	local pb = section.__sfPageBuilder
	if pb and pb.Reflow then
		pb:Reflow()
	end
end

local function IsAdminForSection(section)
	local predicate = section and section.__sfAdminPredicate
	if type(predicate) ~= "function" then
		return true
	end

	local ok, result = pcall(predicate)
	if not ok then
		return true
	end

	return result and true or false
end

local function IsOwnerForSection(section)
	local predicate = section and section.__sfOwnerPredicate
	if type(predicate) ~= "function" then
		return true
	end

	local ok, result = pcall(predicate)
	if not ok then
		return true
	end

	return result and true or false
end

local function EvalEnabled(section, opts)
	opts = opts or {}
	local enabled = EvalBool(opts.enabled, true)
	if opts.adminOnly then
		enabled = enabled and IsAdminForSection(section)
	end
	if opts.ownerOnly then
		enabled = enabled and IsOwnerForSection(section)
	end
	return enabled
end

local function FormatTooltipTitle(title, adminOnly, ownerOnly)
	title = title or ""
	local suffix
	if ownerOnly then
		suffix = OWNER_ONLY_SUFFIX
	elseif adminOnly then
		suffix = ADMIN_ONLY_SUFFIX
	end
	if not suffix then
		return title
	end
	if title ~= "" then
		return string.format("%s %s", title, suffix)
	end
	return suffix
end

local function HasAdminOnlyItems(items)
	for _, item in ipairs(items or {}) do
		if type(item) == "table" and item.adminOnly then
			return true
		end
	end
	return false
end

-- Resolve a stable tooltip title for a control definition.
local function ResolveTooltipTitle(opts)
	opts = opts or {}
	local title = opts.buttonText or opts.label or opts.defaultText or ""
	if type(title) == "function" then
		local ok, res = pcall(title)
		if ok and type(res) == "string" then
			return res
		end
		return opts.label or ""
	end
	return tostring(title)
end

-- Disabled WoW widgets often swallow mouse enter without firing scripts.
-- A transparent overlay covers the widget only while it is disabled so the
-- explanatory tooltip still appears; the overlay never enables the action.
-- @param widget Region Interactive control widget
-- @param enabled boolean Current enabled state after EvalEnabled
-- @param opts table Control options (may include getDisabledTooltip)
-- @return nil
local function SyncDisabledTooltipOverlay(widget, enabled, opts)
	if not widget then
		return
	end
	opts = opts or {}
	local getDisabled = opts.getDisabledTooltip
	local overlay = widget.__sfDisabledTipOverlay

	if type(getDisabled) ~= "function" then
		if overlay then
			local wasCatching = overlay.__sfMouseCatching
			overlay.__sfMouseCatching = false
			if overlay.EnableMouse then
				overlay:EnableMouse(false)
			end
			if overlay.Hide then
				overlay:Hide()
			end
			if wasCatching and GameTooltip and GameTooltip.Hide then
				GameTooltip:Hide()
			end
		end
		return
	end

	if not overlay then
		local parent = (widget.GetParent and widget:GetParent()) or widget
		overlay = CreateFrame("Frame", nil, parent)
		local baseLevel = (widget.GetFrameLevel and widget:GetFrameLevel()) or 0
		if overlay.SetFrameLevel then
			overlay:SetFrameLevel(baseLevel + 5)
		end
		if overlay.SetAllPoints then
			overlay:SetAllPoints(widget)
		end
		if overlay.EnableMouse then
			overlay:EnableMouse(false)
		end
		if overlay.Hide then
			overlay:Hide()
		end
		overlay.__sfMouseCatching = false
		overlay:SetScript("OnEnter", function(self)
			local fn = self.__sfGetDisabledTooltip
			local text = type(fn) == "function" and fn() or nil
			if type(text) ~= "string" or text == "" then
				return
			end
			if not GameTooltip then
				return
			end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(
				FormatTooltipTitle(self.__sfTipTitle, self.__sfAdminOnly, self.__sfOwnerOnly),
				1, 1, 1)
			GameTooltip:AddLine(text, nil, nil, nil, true)
			GameTooltip:Show()
		end)
		overlay:SetScript("OnLeave", function()
			if GameTooltip and GameTooltip.Hide then
				GameTooltip:Hide()
			end
		end)
		widget.__sfDisabledTipOverlay = overlay
	end

	overlay.__sfGetDisabledTooltip = getDisabled
	overlay.__sfTipTitle = ResolveTooltipTitle(opts)
	overlay.__sfAdminOnly = opts.adminOnly and true or false
	overlay.__sfOwnerOnly = opts.ownerOnly and true or false

	if enabled then
		local wasCatching = overlay.__sfMouseCatching
		overlay.__sfMouseCatching = false
		if overlay.EnableMouse then
			overlay:EnableMouse(false)
		end
		if overlay.Hide then
			overlay:Hide()
		end
		if wasCatching and GameTooltip and GameTooltip.Hide then
			GameTooltip:Hide()
		end
		return
	end

	-- Decide whether a tip is available before intercepting the mouse.
	local text = getDisabled()
	if type(text) ~= "string" or text == "" then
		local wasCatching = overlay.__sfMouseCatching
		overlay.__sfMouseCatching = false
		if overlay.EnableMouse then
			overlay:EnableMouse(false)
		end
		if overlay.Hide then
			overlay:Hide()
		end
		if wasCatching and GameTooltip and GameTooltip.Hide then
			GameTooltip:Hide()
		end
		return
	end

	if overlay.ClearAllPoints and overlay.SetAllPoints then
		overlay:ClearAllPoints()
		overlay:SetAllPoints(widget)
	end
	if overlay.Show then
		overlay:Show()
	end
	if overlay.EnableMouse then
		overlay:EnableMouse(true)
	end
	overlay.__sfMouseCatching = true
end

-- Apply visibility/enabled state to a row and its widgets
-- @param row Frame Row frame to update
-- @param section table Section containing the row
-- @param opts table Options with visible/enabled toggles
-- @param widgets table|nil Array of widgets to enable/disable
-- @return boolean visible, boolean enabled
function Controls:_ApplyRowState(row, section, opts, widgets)
	opts = opts or {}
	local visible = EvalBool(opts.visible, true)
	local enabled = EvalEnabled(section, opts)

	local wasShown = row:IsShown()
	if visible ~= wasShown then
		row:SetShown(visible)
		RequestSectionReflow(section)
	end

	-- Disabled "greyed-out" UX
	row:SetAlpha(enabled and 1 or 0.45)

	-- Disable any widgets we were given
	if widgets then
		for _, w in ipairs(widgets) do
			if w then
				if w.SetEnabled then
					w:SetEnabled(enabled)
				elseif w.Disable and not enabled then
					w:Disable()
				elseif w.Enable and enabled then
					w:Enable()
				elseif w.EnableMouse then
					w:EnableMouse(enabled)
				end
				-- Optional disabled-state tip: overlay catches hover without
				-- enabling the widget. No-op when getDisabledTooltip is absent.
				SyncDisabledTooltipOverlay(w, enabled, opts)
			end
		end
	end

	return visible, enabled
end

-- Resolve get/set functions from opts or path binding
-- @param opts table Options containing get/set or path
-- @return function get, function set
local function ResolveGetSet(opts)
	-- Either opts.get/opts.set OR opts.path
	local get = opts.get
	local set = opts.set

	if not get and opts.path then
		get = function() return Store:Get(opts.path) end
	end
	if not set and opts.path then
		set = function(v) Store:Set(opts.path, v) end
	end

	assert(type(get) == "function", "Control requires opts.get or opts.path")
	assert(type(set) == "function", "Control requires opts.set or opts.path")

	return get, set
end

-- Resolve get function from opts or path binding
-- @param opts table Options containing get or path
-- @return function get
local function ResolveGetOnly(opts)
	local get = opts.get
	if not get and opts.path then
		get = function() return Store:Get(opts.path) end
	end
	assert(type(get) == "function", "Control requires opts.get or opts.path")
	return get
end

-- Create a simple icon button with highlight
-- @param parent Frame Parent frame
-- @param atlas string|nil Atlas name for texture
-- @param size number|nil Size of button (width/height)
-- @param texture string|nil Fallback file texture when atlas is nil
-- @return Button The created button
local function CreateIconButton(parent, atlas, size, texture)
	local btn = CreateFrame("Button", nil, parent)
	btn:SetSize(size or 20, size or 20)

	local icon = btn:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints(btn)
	btn.Icon = icon

	if type(atlas) == "string" and atlas ~= "" then
		icon:SetAtlas(atlas, true)
	elseif type(texture) == "string" and texture ~= "" then
		icon:SetTexture(texture)
	end

	local hl = btn:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints(btn)
	hl:SetColorTexture(1, 1, 1, 0.18)
	btn.Highlight = hl

	return btn
end

-- Attach tooltip handlers to a region
-- @param region Region UI region to attach tooltip to
-- @param title string|nil Tooltip title
-- @param text string|nil Tooltip body text
-- @return nil
local function AttachTooltip(region, title, text, adminOnly, ownerOnly)
	if not text or text == "" then return end
	region:EnableMouse(true)

	region:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(FormatTooltipTitle(title, adminOnly, ownerOnly), 1, 1, 1)
		GameTooltip:AddLine(text, nil, nil, nil, true)
		GameTooltip:Show()
	end)

	region:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
end

-- Register a refresh callback on the page builder for a section
-- @param section table Section containing __sfPageBuilder
-- @param fn function Callback to run on refresh
-- @return nil
local function RegisterRefresh(section, fn)
	local pb = section.__sfPageBuilder
	if pb and pb.RegisterRefresh then
		pb:RegisterRefresh(fn)
	end
end

local function EnsureCheckboxRowHeight(section, row, checkbox)
	if not row or not checkbox then return end

	local checkboxHeight = checkbox:GetHeight() or 0
	local minHeight = math.max(row:GetHeight() or 0, checkboxHeight + 2)
	if minHeight > (row:GetHeight() or 0) then
		row:SetHeight(minHeight)
		RequestSectionReflow(section)
	end
end

local function ScheduleCheckboxGridHeight(section, row, checkboxes)
	if not row or row.__sfCheckboxGridHeightScheduled then return end
	row.__sfCheckboxGridHeightScheduled = true

	local function Update()
		row.__sfCheckboxGridHeightScheduled = false
		for _, checkbox in ipairs(checkboxes or {}) do
			if checkbox then
				EnsureCheckboxRowHeight(section, row, checkbox)
			end
		end
	end

	if C_Timer and C_Timer.After then
		C_Timer.After(0, Update)
	else
		Update()
	end
end

-- ---------------------------------------
-- Button Row (two buttons)
-- ---------------------------------------
function Controls:AddButtonRow(section, opts)
	return section:AddRow(26, function(row)
		local btns = {}
		local defs = {}
		local rowOpts = opts
		if not opts.adminOnly and HasAdminOnlyItems(opts) then
			rowOpts = CopyTable(opts)
			rowOpts.adminOnly = true
		end
		for i = 1, 2 do
			local def = opts[i]
			if def then
				defs[#defs + 1] = def
				local btn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
				btn:SetSize(def.width or 140, def.height or 22)
				if i == 1 then
					btn:SetPoint("LEFT", row, "LEFT", 0, 0)
				else
					btn:SetPoint("LEFT", row, "LEFT", (def.offsetX or 200), 0)
				end
				local function ApplyText()
					if type(def.text) == "function" then
						btn:SetText(def.text() or "")
					else
						btn:SetText(def.text or "")
					end
				end
				ApplyText()
				if def.onClick then
					btn:SetScript("OnClick", function()
						if btn:IsEnabled() then
							def.onClick(btn)
						end
					end)
				end
				btns[#btns + 1] = btn
				btn.ApplyText = ApplyText
			end
		end

		local function Refresh()
			local _, enabled = self:_ApplyRowState(row, section, rowOpts, nil)
			for idx, b in ipairs(btns) do
				if b.SetEnabled then b:SetEnabled(enabled) end
				b:SetAlpha(enabled and 1 or 0.45)
				local def = defs[idx]
				if def and b.ApplyText then
					b:ApplyText()
				end
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

	function Controls:AddInlineControls(section, opts)
		opts = opts or {}
		local items = opts.items or {}
		local spacing = opts.spacing or 10

		return section:AddRow(opts.height or 30, function(row)
			local widgets = {}

			local function BuildDropdown(parent, def, previous)
				local dropdown = CreateFrame("DropdownButton", nil, parent, "WowStyle1DropdownTemplate")
				dropdown:SetWidth(def.width or 180)
				dropdown:SetDefaultText(def.defaultText or "Select...")
				ApplyOpaqueDropdownMenuStyle(dropdown)

				if previous then
					dropdown:SetPoint("LEFT", previous, "RIGHT", spacing, 0)
				else
					dropdown:SetPoint("LEFT", parent, "LEFT", 0, 0)
				end

				local function GetOptions()
					local value = def.options
					if type(value) == "function" then
						return value()
					end
					return value or {}
				end

				local function IsSelected(value)
					return def.get and def.get() == value
				end

				local function SetSelected(value)
					if def.set then
						def.set(value)
					end
					if def.onValueChanged then
						def.onValueChanged(value)
					end
				end

				dropdown:SetupMenu(function(owner, rootDescription)
					for _, option in ipairs(GetOptions()) do
						local value
						local label
						local tip

						if type(option) == "table" then
							value = option.value
							label = option.label
							tip = option.tooltip
						else
							value = option
							label = tostring(option)
						end

						if value ~= nil then
							local radio = rootDescription:CreateRadio(
								tostring(label or value), IsSelected, SetSelected, value)
							if radio and tip and type(tip) == "string" and tip ~= ""
								and type(radio.SetTooltip) == "function" then
								local tipText = tip
								local tipTitle = tostring(label or value)
								radio:SetTooltip(function(tooltip)
									if type(GameTooltip_SetTitle) == "function" then
										GameTooltip_SetTitle(tooltip, tipTitle)
									elseif tooltip and tooltip.SetText then
										tooltip:SetText(tipTitle, 1, 1, 1)
									end
									if type(GameTooltip_AddNormalLine) == "function" then
										GameTooltip_AddNormalLine(tooltip, tipText, true)
									elseif tooltip and tooltip.AddLine then
										tooltip:AddLine(tipText, nil, nil, nil, true)
									end
								end)
							end
						end
					end
				end)

				if def.tooltip then
					AttachTooltip(dropdown, def.defaultText or "", def.tooltip, def.adminOnly or opts.adminOnly, def.ownerOnly or opts.ownerOnly)
				end

				widgets[#widgets + 1] = dropdown
				return dropdown
			end

			local function BuildButton(parent, def, previous)
				local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
				button:SetSize(def.width or 100, def.height or 22)
				button:SetText(def.buttonText or def.text or "Button")

				if previous then
					button:SetPoint("LEFT", previous, "RIGHT", spacing, 0)
				else
					button:SetPoint("LEFT", parent, "LEFT", 0, 0)
				end

				button:SetScript("OnClick", function()
					if button.IsEnabled and not button:IsEnabled() then return end
					if def.onClick then
						def.onClick(button)
					end
				end)

				if def.tooltip then
					AttachTooltip(button, def.buttonText or def.text or "", def.tooltip, def.adminOnly or opts.adminOnly, def.ownerOnly or opts.ownerOnly)
				end

				widgets[#widgets + 1] = button
				return button
			end

			local previous
			for _, def in ipairs(items) do
				if def.type == "dropdown" then
					previous = BuildDropdown(row, def, previous)
				elseif def.type == "button" then
					previous = BuildButton(row, def, previous)
				end
			end

			local function Refresh()
				self:_ApplyRowState(row, section, opts, widgets)
				for _, widget in ipairs(widgets) do
					if widget.GenerateMenu then
						widget:GenerateMenu()
					end
				end
			end

			Refresh()
			RegisterRefresh(section, Refresh)
		end)
	end

-- ---------------------------------------
-- Checkbox Row (multi-column)
-- ---------------------------------------
-- Add a single row with multiple checkboxes laid out horizontally
-- @param section table Section to add row into
-- @param opts table Options including items (array of entries with label/get/set), spacing, visible/enabled
-- @return Frame The created row
function Controls:AddCheckboxRow(section, opts)
	local items = opts.items or {}
	local spacing = opts.spacing or 140
	local rowOpts = opts
	if not opts.adminOnly and HasAdminOnlyItems(items) then
		rowOpts = CopyTable(opts)
		rowOpts.adminOnly = true
	end

	return section:AddRow(opts.height or 26, function(row)
		local checkboxes = {}

		local function BuildCheckbox(idx, def)
			if not def then return nil end
			local cb = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
			if idx == 1 then
				cb:SetPoint("LEFT", row, "LEFT", 0, 0)
			else
				cb:SetPoint("LEFT", checkboxes[idx - 1] or row, "LEFT", spacing, 0)
			end

			if cb.Text then
				cb.Text:SetText("")
				cb.Text:Hide()
			end

			local label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
			label:SetText(def.label or "")

			if def.tooltip then
				AttachTooltip(label, def.label, def.tooltip, def.adminOnly or rowOpts.adminOnly, def.ownerOnly or rowOpts.ownerOnly)
			end

			cb:SetScript("OnClick", function(selfBtn)
				if not selfBtn:IsEnabled() then return end
				if def.set then
					def.set(selfBtn:GetChecked() and true or false)
				end
			end)

			EnsureCheckboxRowHeight(section, row, cb)

			checkboxes[idx] = cb
			return cb
		end

		for idx, def in ipairs(items) do
			BuildCheckbox(idx, def)
		end

		local function Refresh()
			for idx, def in ipairs(items) do
				local cb = checkboxes[idx]
				if cb and def.get then
					cb:SetChecked(def.get() and true or false)
				end
			end
			Controls:_ApplyRowState(row, section, rowOpts, checkboxes)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Resolve get/set binding helpers (alias of ResolveGetSet)
-- @param opts table Options containing get/set or path
-- @return function get, function set
local function ResolveBinding(opts)
	local get = opts.get
	local set = opts.set

	if not get and opts.path then
		get = function() return Store:Get(opts.path) end
	end
	if not set and opts.path then
		set = function(v) Store:Set(opts.path, v) end
	end

	assert(type(get) == "function", "Control requires opts.get or opts.path")
	assert(type(set) == "function", "Control requires opts.set or opts.path")

	return get, set
end

-- Initialize a row with label and control container
-- @param row Frame Row to initialize
-- @param opts table Options containing label and tooltip
-- @return FontString label, Frame control
function Controls:InitRow(row, opts)
	-- Label (fixed column)
	local label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	row.Label = label
	label:SetPoint("LEFT", row, "LEFT", 0, 0)
	label:SetWidth(LABEL_WIDTH)
	label:SetJustifyH("LEFT")
	label:SetText(opts.label or "")

	-- Control container (right column)
	local control = CreateFrame("Frame", nil, row)
	row.Control = control
	control:SetPoint("LEFT", row, "LEFT", LABEL_WIDTH + GUTTER, 0)
	control:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	control:SetPoint("TOP", row, "TOP", 0, 0)
	control:SetPoint("BOTTOM", row, "BOTTOM", 0, 0)

	AttachTooltip(row, opts.label, opts.tooltip, opts.adminOnly, opts.ownerOnly)
	return label, control
end

-- ---------------------------------------
-- Checkbox
-- ---------------------------------------
-- Add a checkbox control row bound to settings
-- @param section table Section to add row into
-- @param opts table Options including label, path/get/set, tooltip, visible/enabled
-- @return Frame The created row
function Controls:AddCheckbox(section, opts)
	local get, set = ResolveGetSet(opts)

	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local cb = CreateFrame("CheckButton", nil, control, "UICheckButtonTemplate")
		cb:SetPoint("LEFT", control, "LEFT", 0, 0)

		if cb.Text then
			cb.Text:SetText("")
			cb.Text:Hide()
		end

		cb:SetScript("OnClick", function(selfBtn)
			if not selfBtn:IsEnabled() then return end
			local value = selfBtn:GetChecked() and true or false
			set(value)
			if opts.onValueChanged then
				opts.onValueChanged(value)
			end
		end)

		EnsureCheckboxRowHeight(section, row, cb)

		local function Refresh()
			cb:SetChecked(get() and true or false)
			self:_ApplyRowState(row, section, opts, {cb})
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		row:EnableMouse(true)
		row:SetScript("OnMouseDown", function()
			if cb:IsEnabled() then
				cb:Click()
			end
		end)
	end)
end

-- ---------------------------------------
-- Checkbox Grid (2 columns per row)
-- ---------------------------------------
-- Add a two-cell checkbox row for compact layouts
-- @param section table Section to add row into
-- @param opts table Options including items (array of up to 2 entries with label/get/set), visible/enabled
-- @return Frame The created row
function Controls:AddCheckboxGrid(section, opts)
	local items = opts.items or {}
	local rowOpts = opts
	if not opts.adminOnly and HasAdminOnlyItems(items) then
		rowOpts = CopyTable(opts)
		rowOpts.adminOnly = true
	end

	return section:AddRow(opts.height or 26, function(row)
		local cells = {}
		for i = 1, 2 do
			local cell = CreateFrame("Frame", nil, row)
			cells[i] = cell
			if i == 1 then
				cell:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
				cell:SetPoint("BOTTOM", row, "BOTTOM", 0, 0)
				cell:SetPoint("RIGHT", row, "CENTER", -6, 0)
			else
				cell:SetPoint("TOPLEFT", row, "CENTER", 6, 0)
				cell:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
			end
		end

		local checkboxes = {}

		local function BuildCell(idx, def)
			if not def then return end
			local cell = cells[idx]
			local cb = CreateFrame("CheckButton", nil, cell, "UICheckButtonTemplate")
			cb:SetPoint("LEFT", cell, "LEFT", 0, 0)

			if cb.Text then
				cb.Text:SetText("")
				cb.Text:Hide()
			end

			local label = cell:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			label:SetPoint("LEFT", cb, "RIGHT", 4, 0)
			label:SetText(def.label or "")

			if def.tooltip then
				AttachTooltip(cell, def.label, def.tooltip, def.adminOnly or rowOpts.adminOnly, def.ownerOnly or rowOpts.ownerOnly)
			end

			cb:SetScript("OnClick", function(selfBtn)
				if not selfBtn:IsEnabled() then return end
				if def.set then
					def.set(selfBtn:GetChecked() and true or false)
				end
			end)

			EnsureCheckboxRowHeight(section, row, cb)

			checkboxes[#checkboxes + 1] = cb
			return cb
		end

		local cb1 = BuildCell(1, items[1])
		local cb2 = BuildCell(2, items[2])

		local function Refresh()
			if cb1 and items[1] and items[1].get then
				cb1:SetChecked(items[1].get() and true or false)
			end
			if cb2 and items[2] and items[2].get then
				cb2:SetChecked(items[2].get() and true or false)
			end
			ScheduleCheckboxGridHeight(section, row, checkboxes)
			self:_ApplyRowState(row, section, rowOpts, checkboxes)
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		row:EnableMouse(true)
		row:SetScript("OnMouseDown", function()
			if cb1 and cb1:IsMouseOver() and cb1:IsEnabled() then
				cb1:Click()
			elseif cb2 and cb2:IsMouseOver() and cb2:IsEnabled() then
				cb2:Click()
			end
		end)
	end)
end

-- ---------------------------------------
-- Button (action)
-- ---------------------------------------
-- Add a button control row
-- @param section table Section to add row into
-- @param opts table Options including label, buttonText, width, onClick, visible/enabled
-- @return Frame The created row
function Controls:AddButton(section, opts)
	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local btn = CreateFrame("Button", nil, control, "UIPanelButtonTemplate")
		btn:SetPoint("LEFT", control, "LEFT", 0, 0)
		btn:SetSize(opts.width or 140, 22)
		
		-- Support dynamic button text (function or string)
		local function GetButtonText()
			local text = (type(opts.buttonText) == "function") and opts.buttonText() or opts.buttonText
			return text or "Button"
		end
		btn:SetText(GetButtonText())

		btn:SetScript("OnClick", function()
			if not btn:IsEnabled() then return end
			if opts.onClick then
				opts.onClick(btn)
			end
		end)

		local function Refresh()
			-- Update button text on refresh
			btn:SetText(GetButtonText())
			self:_ApplyRowState(row, section, opts, {btn})
		end
		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- ---------------------------------------
-- EditBox + Button
-- ---------------------------------------
-- Add an edit box with adjacent button
-- @param section table Section to add row into
-- @param opts table Options including label, onSubmit, buttonText, widths, visible/enabled
-- @return Frame The created row
function Controls:AddEditBoxWithButton(section, opts)
	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local bound = false
		local displayFromGet = false
		local get, set
		if opts.path or (type(opts.get) == "function" and type(opts.set) == "function") then
			bound = true
			get, set = ResolveGetSet(opts)
		elseif type(opts.get) == "function" then
			-- Display the current value; commit only through onSubmit / button.
			displayFromGet = true
			get = opts.get
		end

		local edit = CreateFrame("EditBox", nil, control, "InputBoxTemplate")
		edit:SetAutoFocus(false)
		edit:SetSize(opts.editWidth or 150, 22)
		edit:SetPoint("LEFT", control, "LEFT", 0, 0)
		edit:SetText("")
		edit:SetTextColor(1, 1, 1)
		if edit.SetHighlightColor then
			edit:SetHighlightColor(0.25, 0.5, 1, 0.35)
		end

		if opts.maxLetters then
			edit:SetMaxLetters(opts.maxLetters)
		end

		if opts.hint and edit.Instructions then
			edit.Instructions:SetText(opts.hint)
		end

		local btn = CreateFrame("Button", nil, control, "UIPanelButtonTemplate")
		btn:SetSize(opts.buttonWidth or 90, 22)
		btn:SetText(opts.buttonText or "OK")
		btn:SetPoint("LEFT", edit, "RIGHT", 8, 0)

		local ignore = false
		-- Getter-only rename fields: keep unfinished drafts across unrelated
		-- refreshes; reload when the backing selection key changes.
		local lastLoadedText = nil
		local lastSelectionKey = nil

		local function CurrentSelectionKey()
			if type(opts.getSelectionKey) == "function" then
				return opts.getSelectionKey()
			end
			return nil
		end

		local function LoadFromGet()
			local nextText = tostring(get() or "")
			ignore = true
			edit:SetText(nextText)
			if edit.SetCursorPosition then
				edit:SetCursorPosition(0)
			end
			ignore = false
			lastLoadedText = nextText
		end

		local function Commit()
			if not bound then return end
			if ignore then return end
			if edit.IsEnabled and not edit:IsEnabled() then return end

			local text = edit:GetText() or ""
			set(text)

			if opts.onCommit then
				opts.onCommit(text, edit)
			end
		end

		local function DoSubmit()
			if (btn.IsEnabled and not btn:IsEnabled()) then return end
			-- Getter-only fields with getSelectionKey: if the backing selection
			-- changed before a deferred Refresh ran, the edit still holds the
			-- previous campaign's text. Reload and abort rather than submitting
			-- that text against the newly resolved target (#434 / #428).
			if displayFromGet and type(opts.getSelectionKey) == "function" then
				local selectionKey = CurrentSelectionKey()
				if selectionKey ~= lastSelectionKey then
					LoadFromGet()
					lastSelectionKey = selectionKey
					return
				end
			end
			local text = edit:GetText()
			if opts.onSubmit then
				opts.onSubmit(text, edit, btn)
			elseif bound then
				Commit()
			end
			if displayFromGet then
				-- After an explicit submit, converge to the durable getter value
				-- (success) or keep a failed draft only when get() still differs.
				local fromGet = tostring(get() or "")
				local cur = edit:GetText() or ""
				if cur == fromGet or not (edit.HasFocus and edit:HasFocus()) then
					LoadFromGet()
					if type(opts.getSelectionKey) == "function" then
						lastSelectionKey = CurrentSelectionKey()
					end
				else
					lastLoadedText = cur
				end
			end
		end

		local function SyncButtonEnabled(text)
			-- Row-level enabled still gates the edit box. Optional buttonEnabled
			-- lets Apply stay disabled for invalid text while the input remains
			-- editable (#426 / #430).
			local _, rowEnabled = self:_ApplyRowState(row, section, opts, { edit })
			local buttonOk = rowEnabled and true or false
			if buttonOk and type(opts.buttonEnabled) == "function" then
				buttonOk = opts.buttonEnabled(text or (edit:GetText() or "")) and true or false
			end
			if btn.SetEnabled then
				btn:SetEnabled(buttonOk)
			elseif buttonOk and btn.Enable then
				btn:Enable()
			elseif (not buttonOk) and btn.Disable then
				btn:Disable()
			end
			btn:SetAlpha(buttonOk and 1 or 0.45)
			-- Disabled-tip overlay follows the Apply button when present.
			SyncDisabledTooltipOverlay(btn, buttonOk, opts)
			local c = rowEnabled and 1 or 0.6
			edit:SetTextColor(c, c, c)
			return rowEnabled, buttonOk
		end

		btn:SetScript("OnClick", DoSubmit)
		edit:SetScript("OnEnterPressed", function(selfEdit)
			-- Prefer explicit submit handlers over silent set() commits.
			if opts.onSubmit then
				DoSubmit()
			elseif bound then
				Commit()
			else
				DoSubmit()
			end
			selfEdit:ClearFocus()
		end)
		edit:SetScript("OnEditFocusLost", function()
			if bound and not opts.onSubmit then
				Commit()
			end
		end)
		edit:SetScript("OnTextChanged", function(selfEdit, userInput)
			if ignore then
				return
			end
			local text = selfEdit:GetText() or ""
			if userInput and type(opts.onTextChanged) == "function" then
				opts.onTextChanged(text, selfEdit, btn)
			end
			if type(opts.buttonEnabled) == "function" then
				SyncButtonEnabled(text)
			end
		end)

		local function Refresh()
			if bound then
				LoadFromGet()
			elseif displayFromGet then
				local selectionKey = CurrentSelectionKey()
				local selectionChanged = selectionKey ~= lastSelectionKey
				local focused = edit.HasFocus and edit:HasFocus()
				local cur = edit:GetText() or ""
				local dirty = cur ~= (lastLoadedText or "")
				if selectionChanged then
					LoadFromGet()
					lastSelectionKey = selectionKey
				elseif focused or dirty then
					-- Preserve unfinished text under roster/durable/item refreshes.
					if selectionKey ~= nil then
						lastSelectionKey = selectionKey
					end
					if not focused and dirty and cur == tostring(get() or "") then
						lastLoadedText = cur
					end
				else
					LoadFromGet()
					if selectionKey ~= nil then
						lastSelectionKey = selectionKey
					end
				end
			end

			if type(opts.buttonEnabled) == "function" then
				SyncButtonEnabled(edit:GetText() or "")
			else
				local _, enabled = self:_ApplyRowState(row, section, opts, {edit, btn})
				local c = enabled and 1 or 0.6
				edit:SetTextColor(c, c, c)
			end
		end
		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- ---------------------------------------
-- Slider
-- ---------------------------------------
-- Add a slider control row bound to settings
-- @param section table Section to add row into
-- @param opts table Options including label, min, max, step, path/get/set, visible/enabled
-- @return Frame The created row
function Controls:AddSlider(section, opts)
	local get, set = ResolveGetSet(opts)

	return section:AddRow(46, function(row)
		local _, control = self:InitRow(row, opts)

		local minValue = opts.min or 0
		local maxValue = opts.max or 100
		local step = opts.step or 1

		local slider = CreateFrame("Slider", nil, control, "UISliderTemplate")
		slider:SetSize(opts.width or CONTROL_WIDTH, 16)
		slider:SetPoint("LEFT", control, "LEFT", 0, 0)
		slider:SetMinMaxValues(minValue, maxValue)
		slider:SetValueStep(step)
		if slider.SetObeyStepOnDrag then
			slider:SetObeyStepOnDrag(true)
		end

		local valueText = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		valueText:SetPoint("BOTTOMLEFT", slider, "TOPLEFT", 0, 2)

		local low = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		low:SetPoint("TOPLEFT", slider, "BOTTOMLEFT", 0, -2)
		low:SetText(tostring(minValue))

		local high = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		high:SetPoint("TOPRIGHT", slider, "BOTTOMRIGHT", 0, -2)
		high:SetText(tostring(maxValue))

		slider.__sfIgnore = false
		slider:SetScript("OnValueChanged", function(selfSlider, val)
			if selfSlider.__sfIgnore then return end
			if selfSlider.IsEnabled and not selfSlider:IsEnabled() then return end
			val = tonumber(val) or minValue
			set(val)
			valueText:SetText(tostring(val))
		end)

		local function Refresh()
			slider.__sfIgnore = true
			local val = tonumber(get()) or minValue
			slider:SetValue(val)
			valueText:SetText(tostring(val))
			slider.__sfIgnore = false

			self:_ApplyRowState(row, section, opts, {slider})
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- ---------------------------------------
-- Dropdown using Blizzard_Menu DropdownButton
-- ---------------------------------------
-- Add a dropdown control row using Blizzard dropdown template
-- @param section table Section to add row into
-- @param opts table Options including label, options, path/get/set, defaultText, onValueChanged
-- @return Frame The created row
function Controls:AddDropdown(section, opts)
	local get, set = ResolveGetSet(opts)

	return section:AddRow(30, function(row)
		local _, control = self:InitRow(row, opts)

		local dropdown = CreateFrame("DropdownButton", nil, control, "WowStyle1DropdownTemplate")
		dropdown:SetPoint("LEFT", control, "LEFT", 0, 0)
		dropdown:SetWidth(opts.width or CONTROL_WIDTH)
		ApplyOpaqueDropdownMenuStyle(dropdown)

		local function ResolveDefaultText()
			local d = opts.defaultText
			if type(d) == "function" then
				return d()
			end
			return d or "Select..."
		end

		dropdown:SetDefaultText(ResolveDefaultText())

		local function GetOptions()
			local o = opts.options
			if type(o) == "function" then
				return o()
			end
			return o or {}
		end

		local function IsSelected(value)
			return get() == value
		end

		local function SetSelected(value)
			set(value)
			if opts.onValueChanged then
				opts.onValueChanged(value)
			end
		end

		local function Generator(owner, rootDescription)
			for _, opt in ipairs(GetOptions()) do
				local value, label, tip

				if type(opt) == "table" then
					value = opt.value
					label = opt.label
					tip = opt.tooltip
				else
					value = opt
					label = tostring(opt)
				end

				if value ~= nil then
					local radio = rootDescription:CreateRadio(
						tostring(label or value), IsSelected, SetSelected, value)
					if radio and tip and type(tip) == "string" and tip ~= ""
						and type(radio.SetTooltip) == "function" then
						local tipText = tip
						local tipTitle = tostring(label or value)
						radio:SetTooltip(function(tooltip)
							if type(GameTooltip_SetTitle) == "function" then
								GameTooltip_SetTitle(tooltip, tipTitle)
							elseif tooltip and tooltip.SetText then
								tooltip:SetText(tipTitle, 1, 1, 1)
							end
							if type(GameTooltip_AddNormalLine) == "function" then
								GameTooltip_AddNormalLine(tooltip, tipText, true)
							elseif tooltip and tooltip.AddLine then
								tooltip:AddLine(tipText, nil, nil, nil, true)
							end
						end)
					end
				end
			end
		end

		-- SetupMenu is the intended pattern for dropdown buttons. 
		dropdown:SetupMenu(Generator)

		local function Refresh()
			dropdown:SetDefaultText(ResolveDefaultText())
			self:_ApplyRowState(row, section, opts, {dropdown})
			if dropdown.GenerateMenu then
				dropdown:GenerateMenu()
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		row.__sfDropdown = dropdown
	end)
end

-- Add a read-only display row
-- @param section table Section to add row into
-- @param opts table Options including label, get/path, tooltip, visible/enabled
-- @return Frame The created row
function Controls:AddDisplay(section, opts)
	local get = ResolveGetOnly(opts)

	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local fs = control:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		fs:SetPoint("LEFT", control, "LEFT", 0, 0)
		fs:SetPoint("RIGHT", control, "RIGHT", 0, 0)
		fs:SetJustifyH("LEFT")
		fs:SetText("")

		local function Refresh()
			local v = get()
			fs:SetText(v == nil and "" or tostring(v))
			self:_ApplyRowState(row, section, opts, {fs})
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Add an edit box control row bound to settings
-- @param section table Section to add row into
-- @param opts table Options including label, path/get/set, maxLetters, onCommit
-- @return Frame The created row
function Controls:AddEditBox(section, opts)
	local get, set = ResolveGetSet(opts)

	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local edit = CreateFrame("EditBox", nil, control, "InputBoxTemplate")
		edit:SetAutoFocus(false)
		edit:SetSize(opts.width or 180, 22)
		edit:SetPoint("LEFT", control, "LEFT", 0, 0)
		edit:SetTextColor(1, 1, 1)
		if edit.SetHighlightColor then
			edit:SetHighlightColor(0.25, 0.5, 1, 0.35)
		end

		if opts.maxLetters then
			edit:SetMaxLetters(opts.maxLetters)
		end

		local ignore = false

		local function Commit()
			if ignore then return end
			if edit.IsEnabled and  not edit:IsEnabled() then return end

			local text = edit:GetText() or ""
			set(text)

			if opts.onCommit then
				opts.onCommit(text, edit)
			end
		end

		edit:SetScript("OnEnterPressed", function(selfEdit)
			Commit()
			selfEdit:ClearFocus()
		end)

		edit:SetScript("OnEditFocusLost", function(selfEdit)
			Commit()
		end)

		local function Refresh()
			ignore = true
			edit:SetText(tostring(get() or ""))
			if edit.SetCursorPosition then
				edit:SetCursorPosition(0)
			end
			ignore = false

			local _, enabled = self:_ApplyRowState(row, section, opts, {edit})
			local c = enabled and 1 or 0.6
			edit:SetTextColor(c, c, c)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Add gold/silver/copper money editors bound to a copper getter/setter.
-- @param section table Section to add row into
-- @param opts table Options including get/set copper
-- @return Frame The created row
function Controls:AddMoneyEdit(section, opts)
	local get, set = ResolveGetSet(opts)

	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)
		local boxes = {}
		local ignore = false

		local function MakeBox(parent, width)
			local edit = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
			edit:SetAutoFocus(false)
			edit:SetSize(width, 22)
			edit:SetNumeric(true)
			edit:SetMaxLetters(8)
			edit:SetTextColor(1, 1, 1)
			return edit
		end

		local goldBox = MakeBox(control, 70)
		goldBox:SetPoint("LEFT", control, "LEFT", 0, 0)
		local goldLabel = control:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		goldLabel:SetPoint("LEFT", goldBox, "RIGHT", 4, 0)
		goldLabel:SetText("g")

		local silverBox = MakeBox(control, 44)
		silverBox:SetPoint("LEFT", goldLabel, "RIGHT", 8, 0)
		local silverLabel = control:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		silverLabel:SetPoint("LEFT", silverBox, "RIGHT", 4, 0)
		silverLabel:SetText("s")

		local copperBox = MakeBox(control, 44)
		copperBox:SetPoint("LEFT", silverLabel, "RIGHT", 8, 0)
		local copperLabel = control:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		copperLabel:SetPoint("LEFT", copperBox, "RIGHT", 4, 0)
		copperLabel:SetText("c")

		boxes[1] = goldBox
		boxes[2] = silverBox
		boxes[3] = copperBox

		local function Commit()
			if ignore then return end
			if goldBox.IsEnabled and not goldBox:IsEnabled() then return end
			local copper = SF.MoneyFromCoins(goldBox:GetText(), silverBox:GetText(), copperBox:GetText())
			set(copper)
			if opts.onCommit then
				opts.onCommit(copper)
			end
		end

		local function RefreshFromValue()
			ignore = true
			local gold, silver, remain = SF.MoneyToCoins(get() or 0)
			goldBox:SetText(tostring(gold))
			silverBox:SetText(tostring(silver))
			copperBox:SetText(tostring(remain))
			ignore = false
		end

		for i = 1, #boxes do
			boxes[i]:SetScript("OnEnterPressed", function(selfEdit)
				Commit()
				selfEdit:ClearFocus()
			end)
			boxes[i]:SetScript("OnEditFocusLost", function()
				Commit()
			end)
		end

		local function Refresh()
			RefreshFromValue()
			local _, enabled = self:_ApplyRowState(row, section, opts, boxes)
			local c = enabled and 1 or 0.6
			for i = 1, #boxes do
				boxes[i]:SetTextColor(c, c, c)
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Add a dropdown with an adjacent icon button
-- @param section table Section to add row into
-- @param opts table Options including label, options, iconAtlas, iconTooltip, onIconClick
-- @return Frame The created row
function Controls:AddDropdownWithIconButton(section, opts)
	local get, set = ResolveGetSet(opts)
	return section:AddRow(30, function(row)
		local _, control = self:InitRow(row, opts)

		local iconSize = opts.iconSize or 20
		local gap = opts.iconGap or 6

		local dropdown = CreateFrame("DropdownButton", nil, control, "WowStyle1DropdownTemplate")
		dropdown:SetPoint("LEFT", control, "LEFT", 0, 0)
		dropdown:SetWidth((opts.width or CONTROL_WIDTH) - iconSize - gap)
		dropdown:SetDefaultText(opts.defaultText or "Select...")
		ApplyOpaqueDropdownMenuStyle(dropdown)

		local iconBtn = CreateIconButton(control, opts.iconAtlas or "common-icon-trash", iconSize)
		iconBtn:SetPoint("LEFT", dropdown, "RIGHT", gap, 0)

		local iconTooltip = opts.iconTooltip or opts.iconToolTip
		if iconTooltip then
			AttachTooltip(iconBtn, opts.label or "", iconTooltip, opts.adminOnly, opts.ownerOnly)
		end

		local function GetOptions()
			local o = opts.options
			if type(o) == "function" then
				return o()
			end
			return o or {}
		end

		local function IsSelected(value)
			return get() == value
		end

		local Refresh  -- Forward declaration

		local function SetSelected(value)
			set(value)
			if opts.onValueChanged then
				opts.onValueChanged(value)
			end
			-- Trigger refresh to update icon button enabled state
			if Refresh then
				Refresh()
			end
		end

		local function Generator(owner, rootDescription)
			for _, opt in ipairs(GetOptions()) do
				local value, label
				if type(opt) == "table" then
					value = opt.value
					label = opt.label
				else
					value = opt
					label = tostring(opt)
				end
				if value ~= nil then
					rootDescription:CreateRadio(tostring(label or value), IsSelected, SetSelected, value)
				end
			end
		end

		dropdown:SetupMenu(Generator)

		-- Add custom IsEnabled method to track enabled state
		iconBtn._enabled = true
		iconBtn.IsEnabled = function(self)
			return self._enabled
		end

		iconBtn:SetScript("OnClick", function()
			if iconBtn.IsEnabled and not iconBtn:IsEnabled() then return end
			if opts.onIconClick then
				opts.onIconClick(iconBtn)
			end
		end)

		Refresh = function()  -- Define Refresh function
			local options = GetOptions()
			local hasOptions = type(options) == "table" and #options > 0

			local _, enabled = self:_ApplyRowState(row, section, opts, {dropdown})
			local effectiveEnabled = enabled and hasOptions
			if dropdown.SetEnabled then
				dropdown:SetEnabled(effectiveEnabled)
			elseif dropdown.EnableMouse then
				dropdown:EnableMouse(effectiveEnabled)
			end
			dropdown:SetAlpha(effectiveEnabled and 1 or 0.45)
			row:SetAlpha(effectiveEnabled and 1 or 0.45)

			local iconEnabled = EvalBool(opts.iconEnabled, effectiveEnabled)
			-- Store enabled state in custom property
			iconBtn._enabled = iconEnabled
			-- Always keep mouse enabled so clicks can be detected
			iconBtn:EnableMouse(true)
			iconBtn:SetAlpha(iconEnabled and 1 or 0.45)

			if dropdown.GenerateMenu then
				dropdown:GenerateMenu()
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		row.__sfDropdown = dropdown
		row.__sfIconButton = iconBtn
	end)
end

-- Function to add a scrollable list of items with optional remove buttons
-- @Param section: The settings section to add the scroll list to
-- @Param opts: Table of options
--   - getItems: Function that returns a list of items to display. Each item is a table with:
--       - text: The text to display for the item. (e.g. "|cFF00FF00Osully|r")
--       - canRemove: Boolean indicating if the remove button should be shown
--   - onRemove: Function(item) called when an item's remove button is clicked
--   - onAction: Function(item) optional secondary icon action (e.g. promote)
--   - actionAtlas / actionTexture: icon for the optional action button
--   - actionTooltip: optional tooltip for the action button
--   - height: Height of the scroll list control (default: 160)
--   - rowHeight: Height of each row in the list (default: 20)
--   - removeAtlas: Atlas name for the remove button icon (default: "common-icon-redx")
--   - emptyText: string|function shown when getItems returns no rows
-- Defaults for the opt-in shared leading column on AddScrollList (#440).
-- textRightInset matches the non-compact Text RIGHT anchor (-24) so the clamp
-- reserves drawable remainder after that inset, not only contentWidth - textLeft.
Controls.SCROLL_LIST_LEADING_DEFAULTS = {
	gap = 6,
	minWidth = 0,
	edgePad = 4,
	minRemainderWidth = 40,
	textRightInset = 24,
}

--- Shared leading-column width for opt-in scroll lists (#440).
-- Right-justified leading labels share one width (widest measured string).
-- Clamped on narrow viewports so the remainder text keeps a usable budget
-- after gap, edge pad, and the non-compact text right inset.
-- @param maxLeadingWidth number Widest unconstrained leading label width among rows
-- @param availableWidth number Visible content width for the list
-- @param sizes table|nil Overrides for SCROLL_LIST_LEADING_DEFAULTS fields
-- @return number leadingWidth, number gap
function Controls.ScrollListLeadingColumnWidth(maxLeadingWidth, availableWidth, sizes)
	sizes = sizes or {}
	local d = Controls.SCROLL_LIST_LEADING_DEFAULTS
	local gap = sizes.gap or d.gap
	local minWidth = sizes.minWidth or d.minWidth
	local edgePad = sizes.edgePad or d.edgePad
	local minRemainder = sizes.minRemainderWidth or d.minRemainderWidth
	local textRightInset = sizes.textRightInset
	if textRightInset == nil then
		textRightInset = d.textRightInset
	end
	local measured = math.max(minWidth, tonumber(maxLeadingWidth) or 0)
	local avail = tonumber(availableWidth) or 0
	if avail <= 0 then
		return measured, gap
	end
	-- Prefer the full remainder budget when the viewport can honor it. On
	-- extremely narrow widths, fall back to minWidth (never negative).
	local reserved = gap + minRemainder + edgePad + textRightInset
	local maxAllowed = avail - reserved
	if maxAllowed < minWidth then
		maxAllowed = minWidth
	end
	if maxAllowed < 0 then
		maxAllowed = 0
	end
	return math.min(measured, maxAllowed), gap
end

-- @Return The created scroll list control
-- Add a scrollable list control with optional remove buttons
-- @param section table Section to add row into
-- @param opts table Options with getItems, onRemove, sizing, and display settings
-- @return Frame The created row
function Controls:AddScrollList(section, opts)
	opts = opts or {}

	local getItems = opts.getItems
	if type(getItems) ~= "function" then
		getItems = function() return {} end
	end

	local rowHeight = opts.rowHeight or 20
	local rowSpacing = opts.rowSpacing or 2
	local compactColumns = opts.compactColumns and true or false
	local removeColumnGap = opts.removeColumnGap or 4
	local removeButtonSize = opts.removeButtonSize or 18
	local actionButtonSize = opts.actionButtonSize or removeButtonSize
	local actionColumnGap = opts.actionColumnGap or removeColumnGap
	local compactTextPadding = opts.compactTextPadding or 10
	local hasActionSupport = type(opts.onAction) == "function"
		or type(opts.actionAtlas) == "string"
		or type(opts.actionTexture) == "string"
	-- Opt-in. Lists that omit showItemIcons keep the previous text-only layout.
	local showItemIcons = opts.showItemIcons and true or false
	local itemIconSize = opts.itemIconSize or 16
	local itemIconGap = opts.itemIconGap or 4
	local iconReserve = showItemIcons and (itemIconSize + itemIconGap) or 0
	-- Opt-in shared leading column (right-justified). Goals percent uses this (#440).
	-- Lists that omit leadingColumn keep a single text FontString.
	local leadingColumn = opts.leadingColumn and true or false
	local leadingDefaults = Controls.SCROLL_LIST_LEADING_DEFAULTS
	local leadingColumnGap = opts.leadingColumnGap or leadingDefaults.gap
	local leadingColumnMinWidth = opts.leadingColumnMinWidth or leadingDefaults.minWidth
	-- History uses an inline texture and a tooltip instead of a leading icon column.
	local singleLine = opts.singleLine and true or false
	local showDetailTooltip = opts.showDetailTooltip and true or false

	local resize = (opts.resize ~= false)	-- Default to true
	local border = (opts.border == true)	-- Default to false
	local borderInset = border and (opts.borderInset or 4) or 0

	local fixedHeight = opts.height or 160
	local maxHeight = opts.maxHeight or fixedHeight

	local minRowHeight = rowHeight + (borderInset * 2)
	if fixedHeight < minRowHeight then fixedHeight = minRowHeight end
	if maxHeight < minRowHeight then maxHeight = minRowHeight end

	local initialHeight = resize and minRowHeight or fixedHeight

	return section:AddRow(initialHeight, function(row)
		local _, control = self:InitRow(row, opts)

		local parent = control
		if border then
			local box = CreateFrame("Frame", nil, control, "BackdropTemplate")
			box:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
			box:SetPoint("BOTTOMRIGHT", control, "BOTTOMRIGHT", 0, 0)

			if box.SetBackdrop then
				box:SetBackdrop({
					bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
					edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
					tile = true,
					tileSize = 8,
					edgeSize = 12,
					insets = { 
						left = borderInset, 
						right = borderInset, 
						top = borderInset, 
						bottom = borderInset
					 }
				})
				
				box:SetBackdropColor(0, 0, 0, 0.12)	-- semi-transparent bg
				box:SetBackdropBorderColor(0.5, 0.5, 0.5, 1) -- light grey border
			end

			parent = box
		end

		local scroll = CreateFrame("ScrollFrame", nil, parent, "UIPanelScrollFrameTemplate")
		scroll:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
		scroll:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)

		local content = CreateFrame("Frame", nil, scroll)
		content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
		content:SetHeight(1)
		scroll:SetScrollChild(content)

		local emptyText = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
		emptyText:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -8)
		emptyText:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, -8)
		emptyText:SetJustifyH("LEFT")
		emptyText:Hide()

		local rows = {}

		local function ResolveEmptyText()
			local empty = opts.emptyText
			if type(empty) == "function" then
				local ok, value = pcall(empty)
				if ok then
					empty = value
				else
					empty = nil
				end
			end
			if type(empty) ~= "string" then
				empty = ""
			end
			return empty
		end

		local function EnsureRow(i)
			if rows[i] then return rows[i] end

			local r = CreateFrame("Button", nil, content)
			r:SetHeight(rowHeight)
			r:RegisterForClicks("LeftButtonUp")
			r:EnableMouse(true)

			local selected = r:CreateTexture(nil, "BACKGROUND")
			selected:SetAllPoints()
			selected:SetColorTexture(0.2, 0.55, 1.0, 0.22)
			selected:Hide()
			r.Selected = selected

			local function ApplySingleLine(fs)
				if fs.SetWordWrap then fs:SetWordWrap(false) end
				if fs.SetNonSpaceWrap then fs:SetNonSpaceWrap(false) end
				if fs.SetMaxLines then fs:SetMaxLines(1) end
				if fs.SetJustifyV then fs:SetJustifyV("MIDDLE") end
			end

			if leadingColumn then
				local leading = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
				leading:SetJustifyH("RIGHT")
				ApplySingleLine(leading)
				r.Leading = leading
			end

			local fs = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			fs:SetPoint("LEFT", r, "LEFT", 0, 0)
			fs:SetJustifyH("LEFT")
			if showItemIcons or singleLine or leadingColumn then
				ApplySingleLine(fs)
			end
			if showItemIcons then
				local icon = r:CreateTexture(nil, "ARTWORK")
				icon:SetSize(itemIconSize, itemIconSize)
				r.Icon = icon
			end
			r.Text = fs

			local remove = CreateIconButton(r, opts.removeAtlas or "common-icon-redx", removeButtonSize)
			remove:SetPoint("RIGHT", r, "RIGHT", 0, 0)
			r.Remove = remove

			if hasActionSupport then
				local action = CreateIconButton(
					r,
					opts.actionAtlas,
					actionButtonSize,
					opts.actionTexture
						or "Interface\\AddOns\\SpectrumFederation\\media\\Icons\\PromoteUpArrow.tga"
				)
				action:SetPoint("RIGHT", remove, "LEFT", -actionColumnGap, 0)
				r.Action = action
			end

			rows[i] = r
			return r
		end

		local function SetScrollBarShown(show)
			local sb = scroll.ScrollBar
			if not sb then return 0 end

			sb:SetShown(show)

			if not show then
				scroll:SetVerticalScroll(0)
				if sb.SetValue then sb:SetValue(0) end
				if sb.Disable then sb:Disable() end
				return 0
			end

			if sb.Enable then sb:Enable() end
			return sb:GetWidth() or 20
		end

		local function Refresh()
			if row.__sfScrollListRefreshing then return end
			row.__sfScrollListRefreshing = true

			local _, enabled = self:_ApplyRowState(row, section, opts, {scroll})

			local items = getItems() or {}
			local selectedKey = nil
			if type(opts.getSelectedKey) == "function" then
				selectedKey = opts.getSelectedKey()
			end

			local y = 0
			local maxTextWidth = 0
			local maxLeadingWidth = 0

			for i = 1, #items do
				local item = items[i]
				local r = EnsureRow(i)

				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
				r:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)

				if leadingColumn and r.Leading then
					r.Leading:SetText(item.leadingText or "")
					-- Prefer unconstrained width: Leading keeps the prior refresh's
					-- SetWidth, so GetStringWidth() can report truncated text and
					-- block short→long percent expansion (#440 / Codex).
					local leadingMeasure
					if type(r.Leading.GetUnboundedStringWidth) == "function" then
						leadingMeasure = r.Leading:GetUnboundedStringWidth() or 0
					else
						leadingMeasure = r.Leading:GetStringWidth() or 0
					end
					maxLeadingWidth = math.max(maxLeadingWidth, leadingMeasure)
				end
				r.Text:SetText(item.text or "")
				maxTextWidth = math.max(maxTextWidth, r.Text:GetStringWidth() or 0)
				r:Show()
				y = y + rowHeight + rowSpacing
			end

			for i = #items + 1, #rows do
				rows[i]:Hide()
			end

			local emptyMessage = ResolveEmptyText()
			local contentH
			if #items == 0 and emptyMessage ~= "" then
				emptyText:SetText(emptyMessage)
				emptyText:Show()
				contentH = math.max(rowHeight, (emptyText:GetStringHeight() or 0) + 16)
			else
				emptyText:Hide()
				contentH = (y > 0) and (y - rowSpacing) or 0
			end
			content:SetHeight(math.max(1, contentH))

			-- Resolve scrollbar before measuring width so the leading-column
			-- clamp uses the live viewport, not a stale content:GetWidth() (#440).
			local sbw = 0
			if resize then
				local maxVisible = math.max(rowHeight, maxHeight - (borderInset * 2))
				local needVisible = math.max(rowHeight, contentH)

				local showScroll = needVisible > maxVisible
				sbw = SetScrollBarShown(showScroll)

				local targetVisible = math.min(needVisible, maxVisible)
				local targetRowH = targetVisible + (borderInset * 2)

				-- Only apply if changed, then request reflow so stacking updates
				if math.abs((row:GetHeight() or 0) - targetRowH) > 0.5 then
					row:SetHeight(targetRowH)
					if section.RequestReflow then
						section:RequestReflow()
					end
				end
			else
				SetScrollBarShown(true)

				if math.abs((row:GetHeight() or 0) - fixedHeight) > 0.5 then
					row:SetHeight(fixedHeight)
					if section.RequestReflow then
						section:RequestReflow()
					end
				end

				local sb = scroll.ScrollBar
				sbw = (sb and sb:GetWidth()) or 20
			end

			-- Measure from the live scroll viewport (minus scrollbar). Initial
			-- zero-width layout keeps availableWidth at 0 so clamping is a no-op
			-- until OnSizeChanged supplies a real viewport.
			local w = scroll:GetWidth() or 0
			local availableWidth = 0
			if w > 0 then
				availableWidth = math.max(1, w - sbw - 4)
				content:SetWidth(availableWidth)
			end

			local leadingWidth, leadingGap = 0, leadingColumnGap
			if leadingColumn then
				-- Compact lists size text explicitly; non-compact Goals text uses
				-- RIGHT=-24, which must be reserved in the leading clamp.
				local textRightInset = 0
				if not compactColumns then
					textRightInset = leadingDefaults.textRightInset or 24
				end
				leadingWidth, leadingGap = Controls.ScrollListLeadingColumnWidth(
					maxLeadingWidth,
					availableWidth,
					{
						gap = leadingColumnGap,
						minWidth = leadingColumnMinWidth,
						textRightInset = textRightInset,
					}
				)
			end
			local leadingReserve = leadingColumn and (leadingWidth + leadingGap) or 0

			local textBudget = availableWidth
			if leadingReserve > 0 and textBudget > 0 then
				textBudget = math.max(1, textBudget - leadingReserve)
			end
			if showItemIcons and textBudget > 0 then
				textBudget = math.max(1, textBudget - iconReserve)
			end
			local trailingReserve = removeButtonSize + removeColumnGap
			if hasActionSupport then
				trailingReserve = trailingReserve + actionButtonSize + actionColumnGap
			end
			local compactTextWidth = maxTextWidth + compactTextPadding
			if compactColumns and textBudget > 0 then
				compactTextWidth = math.min(compactTextWidth, math.max(1, textBudget - trailingReserve))
			end

			for i = 1, #items do
				local item = items[i]
				local r = rows[i]

				r.Text:ClearAllPoints()
				r.Remove:ClearAllPoints()
				if r.Action then
					r.Action:ClearAllPoints()
				end
				if r.Leading then
					r.Leading:ClearAllPoints()
				end

				local canRemove = item.canRemove and true or false
				r.Remove:SetShown(canRemove)
				r:SetAlpha(enabled and 1 or 0.45)

				if canRemove then
					local removeEnabled = enabled
					r.Remove:EnableMouse(true)
					r.Remove:SetAlpha(removeEnabled and 1 or 0.45)
					r.Remove:SetScript("OnClick", function()
						if not removeEnabled then return end
						if opts.onRemove then
							opts.onRemove(item)
						end
					end)
				else
					r.Remove:SetAlpha(0.45)
					r.Remove:SetScript("OnClick", nil)
				end

				local canAction = hasActionSupport and item.canAction and true or false
				if r.Action then
					r.Action:SetShown(canAction)
					if canAction then
						local actionEnabled = enabled
						r.Action:EnableMouse(true)
						r.Action:SetAlpha(actionEnabled and 1 or 0.45)
						r.Action:SetScript("OnClick", function()
							if not actionEnabled then return end
							if opts.onAction then
								opts.onAction(item)
							end
						end)
						local tip = opts.actionTooltip
						if type(tip) == "function" then
							local ok, value = pcall(tip, item)
							tip = ok and value or nil
						end
						if type(tip) == "string" and tip ~= "" then
							AttachTooltip(r.Action, tip, tip)
						end
					else
						r.Action:SetAlpha(0.45)
						r.Action:SetScript("OnClick", nil)
					end
				end

				local itemKey = item.clusterId or item.id or item.key or i
				local isSelected = selectedKey ~= nil and selectedKey == itemKey
				if r.Selected then
					if isSelected then r.Selected:Show() else r.Selected:Hide() end
				end
				if type(opts.onSelect) == "function" then
					r:SetScript("OnClick", function()
						if not enabled then return end
						opts.onSelect(item, i)
					end)
				else
					r:SetScript("OnClick", nil)
				end

				if leadingColumn and r.Leading then
					r.Leading:SetPoint("LEFT", r, "LEFT", 0, 0)
					r.Leading:SetWidth(leadingWidth)
					r.Leading:Show()
				elseif r.Leading then
					r.Leading:Hide()
				end

				local iconLeft = leadingReserve
				if showItemIcons and r.Icon then
					r.Icon:ClearAllPoints()
					r.Icon:SetSize(itemIconSize, itemIconSize)
					r.Icon:SetPoint("LEFT", r, "LEFT", iconLeft, 0)
					if item.icon ~= nil and item.icon ~= false and item.icon ~= "" then
						r.Icon:SetTexture(item.icon)
						r.Icon:Show()
					else
						r.Icon:Hide()
					end
				end

				if showDetailTooltip then
					local tip = item.tooltip
					if type(tip) == "string" and tip ~= "" then
						r.tooltipText = tip
						r:SetScript("OnEnter", function(self)
							if not GameTooltip or not GameTooltip.SetOwner or not GameTooltip.SetText then
								return
							end
							GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
							GameTooltip:SetText(self.tooltipText, 1, 1, 1, 1, true)
							if GameTooltip.Show then
								GameTooltip:Show()
							end
						end)
						r:SetScript("OnLeave", function()
							if GameTooltip and GameTooltip.Hide then
								GameTooltip:Hide()
							end
						end)
					else
						r.tooltipText = nil
						r:SetScript("OnEnter", nil)
						r:SetScript("OnLeave", nil)
					end
				end

				local textLeft = leadingReserve + iconReserve
				local rightInset = 24
				if hasActionSupport then
					rightInset = removeButtonSize + actionButtonSize + actionColumnGap + removeColumnGap + 4
				end
				if compactColumns and availableWidth > 0 then
					r.Text:SetPoint("LEFT", r, "LEFT", textLeft, 0)
					r.Text:SetWidth(compactTextWidth)
					r.Remove:SetPoint("RIGHT", r, "RIGHT", 0, 0)
					if r.Action then
						r.Action:SetPoint("RIGHT", r.Remove, "LEFT", -actionColumnGap, 0)
					end
				else
					r.Text:SetPoint("LEFT", r, "LEFT", textLeft, 0)
					r.Text:SetPoint("RIGHT", r, "RIGHT", -rightInset, 0)
					r.Remove:SetPoint("RIGHT", r, "RIGHT", 0, 0)
					if r.Action then
						r.Action:SetPoint("RIGHT", r.Remove, "LEFT", -actionColumnGap, 0)
					end
				end
			end

			row.__sfScrollListRefreshing = false
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		scroll:HookScript("OnSizeChanged", Refresh)
	end)
end

--- Two independently scrollable side-by-side lists with panel titles (#468).
-- Full-width row (no InitRow label column) so Main/Alts panels share the
-- Assignments section evenly. Each panel reuses AddScrollList semantics via
-- nested opts tables (`left` / `right`).
function Controls:AddSideBySideScrollLists(section, opts)
	opts = opts or {}
	local gap = opts.gap or 12
	local titleHeight = opts.titleHeight or 18
	local panelHeight = opts.panelHeight or opts.height or 220
	local totalHeight = titleHeight + panelHeight
	local leftOpts = opts.left or {}
	local rightOpts = opts.right or {}

	return section:AddRow(totalHeight, function(row)
		local function BuildPanel(parent, panelOpts, side)
			local title = parent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
			title:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
			title:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)
			title:SetJustifyH("LEFT")
			title:SetHeight(titleHeight)
			title:SetText(panelOpts.title or "")

			local host = CreateFrame("Frame", nil, parent)
			host:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -titleHeight)
			host:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)

			-- Reuse AddScrollList by building into a temporary section-like shim
			-- that mounts a single fixed-height bordered list without the label column.
			local listOpts = CopyTable(panelOpts)
			listOpts.label = nil
			listOpts.resize = false
			listOpts.border = listOpts.border ~= false
			listOpts.height = panelHeight
			listOpts.maxHeight = panelHeight

			local getItems = listOpts.getItems
			if type(getItems) ~= "function" then
				getItems = function() return {} end
			end

			local rowHeight = listOpts.rowHeight or 20
			local rowSpacing = listOpts.rowSpacing or 2
			local compactColumns = listOpts.compactColumns and true or false
			local removeColumnGap = listOpts.removeColumnGap or 4
			local removeButtonSize = listOpts.removeButtonSize or 18
			local actionButtonSize = listOpts.actionButtonSize or removeButtonSize
			local actionColumnGap = listOpts.actionColumnGap or removeColumnGap
			local compactTextPadding = listOpts.compactTextPadding or 10
			local hasActionSupport = type(listOpts.onAction) == "function"
				or type(listOpts.actionAtlas) == "string"
				or type(listOpts.actionTexture) == "string"
			local hasCopySupport = type(listOpts.onCopy) == "function"
			local copyButtonSize = listOpts.copyButtonSize or 16
			local copyColumnGap = listOpts.copyColumnGap or removeColumnGap
			local borderInset = 4

			local box = CreateFrame("Frame", nil, host, "BackdropTemplate")
			box:SetAllPoints(host)
			if box.SetBackdrop then
				box:SetBackdrop({
					bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
					edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
					tile = true,
					tileSize = 8,
					edgeSize = 12,
					insets = {
						left = borderInset,
						right = borderInset,
						top = borderInset,
						bottom = borderInset,
					},
				})
				box:SetBackdropColor(0, 0, 0, 0.12)
				box:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
			end

			-- UIPanelScrollFrameTemplate places ScrollBar outside the scroll
			-- frame to the right. Adjacent panels need an internal gutter, and
			-- the bar must sit inside the backdrop edgeFile (edgeSize 12) — not
			-- flush to the outer frame — or arrow/thumb art still bleeds past
			-- the visible border. Right offset is slightly less inset than the
			-- content chrome pad so the bar sits a few pixels farther right
			-- while remaining inside the border stroke.
			local chromePad = borderInset + 4 -- clears border stroke + small art pad
			local scrollBarWidth = 18
			local scrollBarGap = 2
			local SCROLLBAR_RIGHT_OFFSET = -(borderInset + 2) -- 2px right of chromePad
			local SCROLLBAR_INSET = (-SCROLLBAR_RIGHT_OFFSET) + scrollBarWidth + scrollBarGap
			-- Arrow buttons are ~16px; keep the whole bar (arrows+track) inside
			-- the bordered content area rather than overlapping the edgeFile.
			local SCROLLBAR_BUTTON_CLEARANCE = 16

			local scroll = CreateFrame("ScrollFrame", nil, box, "UIPanelScrollFrameTemplate")
			scroll:SetPoint("TOPLEFT", box, "TOPLEFT", chromePad, -chromePad)
			scroll:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -SCROLLBAR_INSET, chromePad)

			local sb = scroll.ScrollBar
			if sb then
				sb:ClearAllPoints()
				sb:SetPoint(
					"TOPRIGHT",
					box,
					"TOPRIGHT",
					SCROLLBAR_RIGHT_OFFSET,
					-(chromePad + SCROLLBAR_BUTTON_CLEARANCE)
				)
				sb:SetPoint(
					"BOTTOMRIGHT",
					box,
					"BOTTOMRIGHT",
					SCROLLBAR_RIGHT_OFFSET,
					chromePad + SCROLLBAR_BUTTON_CLEARANCE
				)
				if sb.SetWidth then
					sb:SetWidth(scrollBarWidth)
				end
			end

			local content = CreateFrame("Frame", nil, scroll)
			content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
			content:SetHeight(1)
			scroll:SetScrollChild(content)

			local emptyText = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
			emptyText:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -8)
			emptyText:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, -8)
			emptyText:SetJustifyH("LEFT")
			emptyText:Hide()

			local listRows = {}

			local function ResolveEmptyText()
				local empty = listOpts.emptyText
				if type(empty) == "function" then
					local ok, value = pcall(empty)
					empty = ok and value or nil
				end
				if type(empty) ~= "string" then
					empty = ""
				end
				return empty
			end

			local function EnsureRow(i)
				if listRows[i] then
					return listRows[i]
				end
				local r = CreateFrame("Button", nil, content)
				r:SetHeight(rowHeight)
				r:RegisterForClicks("LeftButtonUp")
				r:EnableMouse(true)

				local selected = r:CreateTexture(nil, "BACKGROUND")
				selected:SetAllPoints()
				selected:SetColorTexture(0.2, 0.55, 1.0, 0.22)
				selected:Hide()
				r.Selected = selected

				local fs = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
				fs:SetPoint("LEFT", r, "LEFT", 4, 0)
				fs:SetJustifyH("LEFT")
				if fs.SetWordWrap then fs:SetWordWrap(false) end
				if fs.SetMaxLines then fs:SetMaxLines(1) end
				r.Text = fs

				local remove = CreateIconButton(r, listOpts.removeAtlas or "common-icon-redx", removeButtonSize)
				remove:SetPoint("RIGHT", r, "RIGHT", -2, 0)
				r.Remove = remove

				if hasActionSupport then
					local action = CreateIconButton(
						r,
						listOpts.actionAtlas,
						actionButtonSize,
						listOpts.actionTexture
							or "Interface\\AddOns\\SpectrumFederation\\media\\Icons\\PromoteUpArrow.tga"
					)
					action:SetPoint("RIGHT", remove, "LEFT", -actionColumnGap, 0)
					r.Action = action
				end

				if hasCopySupport then
					-- Always allocated so showing on hover never shifts text/layout.
					local copy = CreateIconButton(
						r,
						listOpts.copyAtlas,
						copyButtonSize,
						listOpts.copyTexture or "Interface\\Buttons\\UI-GuildButton-PublicNote-Up"
					)
					local copyAnchor = r.Action or remove
					copy:SetPoint("RIGHT", copyAnchor, "LEFT", -copyColumnGap, 0)
					copy:SetAlpha(0)
					copy:EnableMouse(true)
					r.Copy = copy
				end

				listRows[i] = r
				return r
			end

			local function SetScrollBarShown(show)
				local sb = scroll.ScrollBar
				if not sb then
					return 0
				end
				sb:SetShown(show)
				if not show then
					scroll:SetVerticalScroll(0)
					if sb.SetValue then sb:SetValue(0) end
					if sb.Disable then sb:Disable() end
					return 0
				end
				if sb.Enable then sb:Enable() end
				return sb:GetWidth() or 20
			end

			local function RefreshPanel()
				if host.__sfSidePanelRefreshing then
					return
				end
				host.__sfSidePanelRefreshing = true

				local _, enabled = self:_ApplyRowState(row, section, opts, {scroll})
				local items = getItems() or {}
				local selectedKey = nil
				if type(listOpts.getSelectedKey) == "function" then
					selectedKey = listOpts.getSelectedKey()
				end

				local y = 0
				local maxTextWidth = 0
				for i = 1, #items do
					local item = items[i]
					local r = EnsureRow(i)
					r:ClearAllPoints()
					r:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
					r:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
					r.Text:SetText(item.text or "")
					maxTextWidth = math.max(maxTextWidth, r.Text:GetStringWidth() or 0)
					r:Show()
					y = y + rowHeight + rowSpacing
				end
				for i = #items + 1, #listRows do
					listRows[i]:Hide()
				end

				local emptyMessage = ResolveEmptyText()
				local contentH
				if #items == 0 and emptyMessage ~= "" then
					emptyText:SetText(emptyMessage)
					emptyText:Show()
					contentH = math.max(rowHeight, (emptyText:GetStringHeight() or 0) + 16)
				else
					emptyText:Hide()
					contentH = (y > 0) and (y - rowSpacing) or 0
				end
				content:SetHeight(math.max(1, contentH))

				-- Scroll frame already reserves a right gutter for the bar, so
				-- do not subtract ScrollBar width again from content width.
				local visibleH = math.max(1, (scroll:GetHeight() or 0))
				local showScroll = contentH > visibleH
				SetScrollBarShown(showScroll)
				local w = scroll:GetWidth() or 0
				local availableWidth = 0
				if w > 0 then
					availableWidth = math.max(1, w - 4)
					content:SetWidth(availableWidth)
				end

				local trailingReserve = removeButtonSize + removeColumnGap
				if hasActionSupport then
					trailingReserve = trailingReserve + actionButtonSize + actionColumnGap
				end
				if hasCopySupport then
					-- Reserve space even while alpha=0 so hover cannot reflow text.
					trailingReserve = trailingReserve + copyButtonSize + copyColumnGap
				end
				local compactTextWidth = maxTextWidth + compactTextPadding
				if compactColumns and availableWidth > 0 then
					compactTextWidth = math.min(compactTextWidth, math.max(1, availableWidth - trailingReserve - 8))
				end

				for i = 1, #items do
					local item = items[i]
					local r = listRows[i]
					r.Text:ClearAllPoints()
					r.Remove:ClearAllPoints()
					if r.Action then
						r.Action:ClearAllPoints()
					end
					if r.Copy then
						r.Copy:ClearAllPoints()
					end

					local canRemove = item.canRemove and true or false
					r.Remove:SetShown(canRemove)
					r:SetAlpha(enabled and 1 or 0.45)
					if canRemove then
						r.Remove:EnableMouse(true)
						r.Remove:SetAlpha(enabled and 1 or 0.45)
						r.Remove:SetScript("OnClick", function()
							if not enabled then return end
							if listOpts.onRemove then
								listOpts.onRemove(item)
							end
						end)
					else
						r.Remove:SetAlpha(0.45)
						r.Remove:SetScript("OnClick", nil)
					end

					local canAction = hasActionSupport and item.canAction and true or false
					if r.Action then
						r.Action:SetShown(canAction)
						if canAction then
							r.Action:EnableMouse(true)
							r.Action:SetAlpha(enabled and 1 or 0.45)
							r.Action:SetScript("OnClick", function()
								if not enabled then return end
								if listOpts.onAction then
									listOpts.onAction(item)
								end
							end)
							local tip = listOpts.actionTooltip
							if type(tip) == "function" then
								local ok, value = pcall(tip, item)
								tip = ok and value or nil
							end
							if type(tip) == "string" and tip ~= "" then
								AttachTooltip(r.Action, tip, tip)
							end
						else
							r.Action:SetAlpha(0.45)
							r.Action:SetScript("OnClick", nil)
						end
					end

					if r.Copy then
						-- Keep the button shown (layout reserved) but invisible until hover.
						r.Copy:Show()
						r.Copy:SetAlpha(0)
						r.Copy:EnableMouse(enabled and true or false)
						r.Copy:SetScript("OnClick", function()
							if not enabled then return end
							if listOpts.onCopy then
								listOpts.onCopy(item)
							end
						end)
						local copyTip = listOpts.copyTooltip
						if type(copyTip) == "function" then
							local ok, value = pcall(copyTip, item)
							copyTip = ok and value or nil
						end
						if type(copyTip) ~= "string" or copyTip == "" then
							copyTip = "Copy name"
						end
						r.Copy:SetScript("OnEnter", function(self)
							self:SetAlpha(1)
							if GameTooltip then
								GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
								GameTooltip:SetText(copyTip, 1, 1, 1)
								GameTooltip:Show()
							end
						end)
						r.Copy:SetScript("OnLeave", function(self)
							if GameTooltip then
								GameTooltip:Hide()
							end
							if not (r.IsMouseOver and r:IsMouseOver()) then
								self:SetAlpha(0)
							end
						end)
						r:SetScript("OnEnter", function()
							if r.Copy then
								r.Copy:SetAlpha(1)
							end
						end)
						r:SetScript("OnLeave", function()
							if r.Copy and not (r.Copy.IsMouseOver and r.Copy:IsMouseOver()) then
								r.Copy:SetAlpha(0)
							end
						end)
					end

					-- Prefer guid so Alts-panel rows can highlight a single alt
					-- without selecting every sibling that shares clusterId/mainGuid.
					local itemKey = item.guid or item.clusterId or item.id or item.key or i
					local isSelected = selectedKey ~= nil and selectedKey == itemKey
					if r.Selected then
						if isSelected then r.Selected:Show() else r.Selected:Hide() end
					end
					if type(listOpts.onSelect) == "function" then
						r:SetScript("OnClick", function()
							if not enabled then return end
							listOpts.onSelect(item, i)
						end)
					else
						r:SetScript("OnClick", nil)
					end

					local rightInset = trailingReserve + 4
					r.Remove:SetPoint("RIGHT", r, "RIGHT", -2, 0)
					if r.Action then
						r.Action:SetPoint("RIGHT", r.Remove, "LEFT", -actionColumnGap, 0)
					end
					if r.Copy then
						local copyAnchor = r.Action or r.Remove
						r.Copy:SetPoint("RIGHT", copyAnchor, "LEFT", -copyColumnGap, 0)
					end
					r.Text:SetPoint("LEFT", r, "LEFT", 4, 0)
					if compactColumns and availableWidth > 0 then
						r.Text:SetWidth(compactTextWidth)
					else
						r.Text:SetPoint("RIGHT", r, "RIGHT", -rightInset, 0)
					end
				end

				host.__sfSidePanelRefreshing = false
			end

			RefreshPanel()
			RegisterRefresh(section, RefreshPanel)
			scroll:HookScript("OnSizeChanged", RefreshPanel)
			return RefreshPanel
		end

		local left = CreateFrame("Frame", nil, row)
		local right = CreateFrame("Frame", nil, row)
		left:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
		left:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
		right:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
		right:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)

		local function LayoutPanels()
			local width = row:GetWidth() or 0
			if width <= 0 then
				return
			end
			local panelWidth = math.max(80, math.floor((width - gap) / 2))
			left:SetWidth(panelWidth)
			right:SetWidth(panelWidth)
			right:ClearAllPoints()
			right:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
			right:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
			left:ClearAllPoints()
			left:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
			left:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
			left:SetPoint("RIGHT", right, "LEFT", -gap, 0)
		end

		BuildPanel(left, leftOpts, "left")
		BuildPanel(right, rightOpts, "right")
		LayoutPanels()

		local function Refresh()
			self:_ApplyRowState(row, section, opts, nil)
			LayoutPanels()
		end
		Refresh()
		RegisterRefresh(section, Refresh)
		row:HookScript("OnSizeChanged", function()
			LayoutPanels()
		end)
	end)
end


-- Pure gate for consumable goal edits. Used by AddConsumableRequestedList and tests.
-- Returns true only when a genuine, still-bound edit should invoke onGoalCommit.
-- @param state table { ignore, cancel, boundItemId, lastCommittedText }
-- @param text string Current edit-box text
-- @param commitItemId number|nil Item id the commit callback would target
-- @return boolean
function Controls.ShouldCommitConsumableGoal(state, text, commitItemId)
	state = state or {}
	if state.ignore or state.cancel then
		return false
	end
	if state.boundItemId == nil or commitItemId == nil then
		return false
	end
	if state.boundItemId ~= commitItemId then
		return false
	end
	text = tostring(text or "")
	if text == tostring(state.lastCommittedText or "") then
		return false
	end
	return true
end

-- Requested Items row: Item Name → Goal label → Goal input → Remove.
-- Name column width is shared across rows (longest label, clamped to viewport)
-- so Goal/input/X align in consistent columns. Helpers stay unit-testable.
Controls.CONSUMABLE_REQUESTED_CONTROL_ORDER = { "text", "goalLabel", "goalEdit", "remove" }

Controls.CONSUMABLE_REQUESTED_DEFAULTS = {
	removeButtonSize = 18,
	removeColumnGap = 6,
	goalWidth = 56,
	goalLabelGap = 8,
	goalLabelWidth = 36,
	-- Clear space between Goal text and the visible InputBox border.
	goalEditGap = 8,
	-- InputBoxTemplate left decoration sits inside the edit-box frame bounds;
	-- include it so the ~8px visual gap is not eaten by the Left texture.
	goalEditInputInset = 8,
	edgePad = 4,
	minTextWidth = 40,
}

-- Effective Goal→input gap: desired clear pixels plus InputBoxTemplate left inset.
-- @param sizes table|nil Overrides for CONSUMABLE_REQUESTED_DEFAULTS fields
-- @return number effectiveGap, number visualGap, number inputInset
function Controls.ConsumableRequestedGoalEditGap(sizes)
	sizes = sizes or {}
	local d = Controls.CONSUMABLE_REQUESTED_DEFAULTS
	local visualGap = sizes.goalEditGap or d.goalEditGap
	local inputInset = sizes.goalEditInputInset or d.goalEditInputInset
	return visualGap + inputInset, visualGap, inputInset
end

-- Max item-name width after reserving Goal/remove controls.
-- @param availableWidth number Visible content width for the list
-- @param sizes table|nil Overrides for CONSUMABLE_REQUESTED_DEFAULTS fields
-- @return number textMaxWidth, number reservedControls
function Controls.ConsumableRequestedTextMaxWidth(availableWidth, sizes)
	sizes = sizes or {}
	local d = Controls.CONSUMABLE_REQUESTED_DEFAULTS
	local removeButtonSize = sizes.removeButtonSize or d.removeButtonSize
	local removeColumnGap = sizes.removeColumnGap or d.removeColumnGap
	local goalWidth = sizes.goalWidth or d.goalWidth
	local goalLabelGap = sizes.goalLabelGap or d.goalLabelGap
	local goalLabelWidth = sizes.goalLabelWidth or d.goalLabelWidth
	local goalEditGap = Controls.ConsumableRequestedGoalEditGap(sizes)
	local edgePad = sizes.edgePad or d.edgePad
	local minTextWidth = sizes.minTextWidth or d.minTextWidth
	local iconReserve = tonumber(sizes.iconReserve) or 0
	if iconReserve < 0 then iconReserve = 0 end

	-- Name → Goal → Input → X: reserve trailing controls so names cannot overlap.
	-- iconReserve is 0 unless the list opted into a leading item icon.
	local reservedControls = iconReserve + goalLabelGap + goalLabelWidth + goalEditGap + goalWidth
		+ removeColumnGap + removeButtonSize + edgePad
	local width = tonumber(availableWidth) or 0
	return math.max(minTextWidth, width - reservedControls), reservedControls
end

-- Shared name-column width: longest label, clamped to available space.
-- @param availableWidth number Visible content width for the list
-- @param maxStringWidth number Widest FontString:GetStringWidth() among rows
-- @param sizes table|nil Overrides for CONSUMABLE_REQUESTED_DEFAULTS fields
-- @return number nameColumnWidth
function Controls.ConsumableRequestedNameColumnWidth(availableWidth, maxStringWidth, sizes)
	local textMaxWidth = Controls.ConsumableRequestedTextMaxWidth(availableWidth, sizes)
	return math.min(textMaxWidth, math.max(1, (tonumber(maxStringWidth) or 0) + 4))
end

-- Alias for single-string clamp; shared-column layout prefers NameColumnWidth.
-- @param availableWidth number Visible content width for the list
-- @param stringWidth number FontString:GetStringWidth() for the item text
-- @param sizes table|nil Overrides for CONSUMABLE_REQUESTED_DEFAULTS fields
-- @return number textWidth
function Controls.ConsumableRequestedTextWidth(availableWidth, stringWidth, sizes)
	return Controls.ConsumableRequestedNameColumnWidth(availableWidth, stringWidth, sizes)
end

-- Consumables-specific requested-item list: item label, editable Goal, remove X
-- with a shared name column so Goal/input/X align across rows.
-- @param section table Section to add row into
-- @param opts table Options with getItems, onRemove, onGoalCommit, sizing
-- @return Frame The created row
function Controls:AddConsumableRequestedList(section, opts)
	opts = opts or {}

	local getItems = opts.getItems
	if type(getItems) ~= "function" then
		getItems = function() return {} end
	end

	local defaults = Controls.CONSUMABLE_REQUESTED_DEFAULTS
	local rowHeight = opts.rowHeight or 24
	local rowSpacing = opts.rowSpacing or 2
	local removeButtonSize = opts.removeButtonSize or defaults.removeButtonSize
	local removeColumnGap = opts.removeColumnGap or defaults.removeColumnGap
	local goalWidth = opts.goalWidth or defaults.goalWidth
	local goalLabelGap = opts.goalLabelGap or defaults.goalLabelGap
	local goalLabelWidth = opts.goalLabelWidth or defaults.goalLabelWidth
	local goalEditGap = opts.goalEditGap or defaults.goalEditGap
	local goalEditInputInset = opts.goalEditInputInset or defaults.goalEditInputInset
	local showItemIcons = opts.showItemIcons and true or false
	local itemIconSize = opts.itemIconSize or 16
	local itemIconGap = opts.itemIconGap or 4
	local iconReserve = showItemIcons and (itemIconSize + itemIconGap) or 0
	local fixedHeight = opts.height or 180
	local maxHeight = opts.maxHeight or fixedHeight
	local resize = (opts.resize ~= false)
	local layoutSizes = {
		removeButtonSize = removeButtonSize,
		removeColumnGap = removeColumnGap,
		goalWidth = goalWidth,
		goalLabelGap = goalLabelGap,
		goalLabelWidth = goalLabelWidth,
		goalEditGap = goalEditGap,
		goalEditInputInset = goalEditInputInset,
		iconReserve = iconReserve,
	}
	local effectiveGoalEditGap = Controls.ConsumableRequestedGoalEditGap(layoutSizes)

	local minRowHeight = rowHeight
	if fixedHeight < minRowHeight then fixedHeight = minRowHeight end
	if maxHeight < minRowHeight then maxHeight = minRowHeight end
	local initialHeight = resize and minRowHeight or fixedHeight

	return section:AddRow(initialHeight, function(row)
		local _, control = self:InitRow(row, opts)

		local scroll = CreateFrame("ScrollFrame", nil, control, "UIPanelScrollFrameTemplate")
		scroll:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
		scroll:SetPoint("BOTTOMRIGHT", control, "BOTTOMRIGHT", 0, 0)

		local content = CreateFrame("Frame", nil, scroll)
		content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
		content:SetHeight(1)
		scroll:SetScrollChild(content)

		local rows = {}

		local function EnsureRow(i)
			if rows[i] then return rows[i] end

			local r = CreateFrame("Frame", nil, content)
			r:SetHeight(rowHeight)

			local remove = CreateIconButton(r, opts.removeAtlas or "common-icon-redx", removeButtonSize)
			r.Remove = remove

			local goalEdit = CreateFrame("EditBox", nil, r, "InputBoxTemplate")
			goalEdit:SetAutoFocus(false)
			goalEdit:SetSize(goalWidth, 20)
			goalEdit:SetNumeric(true)
			goalEdit:SetMaxLetters(6)
			goalEdit:SetTextColor(1, 1, 1)
			if goalEdit.SetHighlightColor then
				goalEdit:SetHighlightColor(0.25, 0.5, 1, 0.35)
			end
			r.GoalEdit = goalEdit

			local goalLabel = r:CreateFontString(nil, "ARTWORK", "GameFontNormal")
			goalLabel:SetText("Goal")
			goalLabel:SetJustifyH("RIGHT")
			if goalLabel.SetJustifyV then
				goalLabel:SetJustifyV("MIDDLE")
			end
			r.GoalLabel = goalLabel

			local fs = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			fs:SetJustifyH("LEFT")
			if fs.SetJustifyV then
				fs:SetJustifyV("MIDDLE")
			end
			if fs.SetWordWrap then
				fs:SetWordWrap(false)
			end
			if fs.SetNonSpaceWrap then
				fs:SetNonSpaceWrap(false)
			end
			if fs.SetMaxLines then
				fs:SetMaxLines(1)
			end
			r.Text = fs

			if showItemIcons then
				local icon = r:CreateTexture(nil, "ARTWORK")
				icon:SetSize(itemIconSize, itemIconSize)
				r.Icon = icon
			end

			rows[i] = r
			return r
		end

		local function SetScrollBarShown(show)
			local sb = scroll.ScrollBar
			if not sb then return 0 end
			sb:SetShown(show)
			if not show then
				scroll:SetVerticalScroll(0)
				if sb.SetValue then sb:SetValue(0) end
				if sb.Disable then sb:Disable() end
				return 0
			end
			if sb.Enable then sb:Enable() end
			return sb:GetWidth() or 20
		end

		-- Column layout after content width accounts for the scrollbar.
		-- All rows share nameColumnWidth so Goal/input/X start at the same x.
		-- Goal label stays vertically centered on its input box.
		local function LayoutRowColumns(r, nameColumnWidth)
			r.Text:ClearAllPoints()
			r.GoalLabel:ClearAllPoints()
			r.GoalEdit:ClearAllPoints()
			r.Remove:ClearAllPoints()
			if r.Icon then
				r.Icon:ClearAllPoints()
				r.Icon:SetPoint("LEFT", r, "LEFT", 0, 0)
			end

			r.Text:SetPoint("LEFT", r, "LEFT", iconReserve, 0)
			r.Text:SetWidth(nameColumnWidth)
			r.GoalEdit:SetPoint(
				"LEFT",
				r.Text,
				"RIGHT",
				goalLabelGap + goalLabelWidth + effectiveGoalEditGap,
				0
			)
			r.GoalLabel:SetWidth(goalLabelWidth)
			r.GoalLabel:SetPoint("RIGHT", r.GoalEdit, "LEFT", -effectiveGoalEditGap, 0)
			r.Remove:SetPoint("LEFT", r.GoalEdit, "RIGHT", removeColumnGap, 0)
		end

		local function Refresh()
			if row.__sfConsumableListRefreshing then return end
			row.__sfConsumableListRefreshing = true

			local _, enabled = self:_ApplyRowState(row, section, opts, {scroll})
			local items = getItems() or {}
			local y = 0

			for i = 1, #items do
				local item = items[i]
				local r = EnsureRow(i)
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
				r:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)

				r.Text:SetText(item.text or "")
				if showItemIcons and r.Icon then
					if item.icon ~= nil and item.icon ~= false and item.icon ~= "" then
						r.Icon:SetTexture(item.icon)
						r.Icon:Show()
					else
						r.Icon:Hide()
					end
				end

				local canRemove = item.canRemove and true or false
				r.Remove:SetShown(canRemove)
				if canRemove then
					r.Remove:SetAlpha(enabled and 1 or 0.45)
					r.Remove:SetScript("OnClick", function()
						if not enabled then return end
						if opts.onRemove then
							opts.onRemove(item)
						end
					end)
				else
					r.Remove:SetAlpha(0.45)
					r.Remove:SetScript("OnClick", nil)
				end

				local canEditGoal = item.canEditGoal and true or false
				r.GoalLabel:SetShown(true)
				r.GoalEdit:SetShown(true)
				local editing = r.GoalEdit.HasFocus and r.GoalEdit:HasFocus()
				local newItemId = item.itemId
				local boundId = r.__sfBoundItemId
				if editing and boundId ~= nil and boundId ~= newItemId then
					-- Row was rebound to a different item while focused: cancel the
					-- in-progress edit rather than committing old text to the new id.
					r.GoalEdit.__sfCancelCommit = true
					r.GoalEdit.__sfIgnore = true
					if r.GoalEdit.ClearFocus then
						r.GoalEdit:ClearFocus()
					end
					r.GoalEdit:SetText(tostring(item.goal or 0))
					if r.GoalEdit.SetCursorPosition then
						r.GoalEdit:SetCursorPosition(0)
					end
					r.GoalEdit.__sfIgnore = false
					r.GoalEdit.__sfCancelCommit = false
					r.__sfBoundItemId = newItemId
					r.__sfLastCommittedText = tostring(item.goal or 0)
				elseif not editing then
					r.GoalEdit.__sfIgnore = true
					r.GoalEdit:SetText(tostring(item.goal or 0))
					if r.GoalEdit.SetCursorPosition then
						r.GoalEdit:SetCursorPosition(0)
					end
					r.GoalEdit.__sfIgnore = false
					r.__sfBoundItemId = newItemId
					r.__sfLastCommittedText = tostring(item.goal or 0)
				else
					-- Same item still focused: keep typed text and binding.
					r.__sfBoundItemId = newItemId
				end
				if canEditGoal and enabled then
					r.GoalEdit:Enable()
					r.GoalEdit:SetTextColor(1, 1, 1)
					r.GoalLabel:SetTextColor(1, 0.82, 0)
				else
					r.GoalEdit:Disable()
					r.GoalEdit:SetTextColor(0.6, 0.6, 0.6)
					r.GoalLabel:SetTextColor(0.6, 0.6, 0.6)
				end

				local commitItem = item
				local function CommitGoal()
					if not (canEditGoal and enabled) then return end
					local text = r.GoalEdit:GetText() or ""
					local allowed = Controls.ShouldCommitConsumableGoal({
						ignore = r.GoalEdit.__sfIgnore and true or false,
						cancel = r.GoalEdit.__sfCancelCommit and true or false,
						boundItemId = r.__sfBoundItemId,
						lastCommittedText = r.__sfLastCommittedText,
					}, text, commitItem and commitItem.itemId)
					if not allowed then
						return
					end
					-- Record before invoking onGoalCommit so a successful focus-loss
					-- submit is not repeated for the same text. Enter only clears
					-- focus and relies on this path, so a rejected submit can retry.
					r.__sfLastCommittedText = text
					if opts.onGoalCommit then
						opts.onGoalCommit(commitItem, text)
					end
				end
				r.GoalEdit:SetScript("OnEnterPressed", function(selfEdit)
					selfEdit:ClearFocus()
				end)
				r.GoalEdit:SetScript("OnEditFocusLost", function()
					CommitGoal()
				end)

				r:SetAlpha(enabled and 1 or 0.45)
				r:Show()
				y = y + rowHeight + rowSpacing
			end

			for i = #items + 1, #rows do
				rows[i]:Hide()
			end

			local contentH = (y > 0) and (y - rowSpacing) or 0
			content:SetHeight(math.max(1, contentH))

			local function ApplyScrollAndColumns()
				local sbw = 0
				if resize then
					local maxVisible = math.max(rowHeight, maxHeight)
					local needVisible = math.max(rowHeight, contentH)
					local showScroll = needVisible > maxVisible
					sbw = SetScrollBarShown(showScroll)
					local targetVisible = math.min(needVisible, maxVisible)
					if math.abs((row:GetHeight() or 0) - targetVisible) > 0.5 then
						row:SetHeight(targetVisible)
						if section.RequestReflow then
							section:RequestReflow()
						end
					end
				else
					SetScrollBarShown(true)
					if math.abs((row:GetHeight() or 0) - fixedHeight) > 0.5 then
						row:SetHeight(fixedHeight)
						if section.RequestReflow then
							section:RequestReflow()
						end
					end
					local sb = scroll.ScrollBar
					sbw = (sb and sb:GetWidth()) or 20
				end

				-- Measure from the live scroll viewport (minus scrollbar), not a
				-- stale content:GetWidth() from a previous pass.
				local w = scroll:GetWidth() or 0
				local availableWidth = 0
				if w > 0 then
					availableWidth = math.max(1, w - sbw - 4)
					content:SetWidth(availableWidth)
				else
					availableWidth = content:GetWidth() or 0
				end

				local maxStringWidth = 0
				for i = 1, #items do
					local r = rows[i]
					if r and r:IsShown() then
						maxStringWidth = math.max(maxStringWidth, r.Text:GetStringWidth() or 0)
					end
				end
				local nameColumnWidth = Controls.ConsumableRequestedNameColumnWidth(
					availableWidth,
					maxStringWidth,
					layoutSizes
				)

				for i = 1, #items do
					local r = rows[i]
					if r and r:IsShown() then
						LayoutRowColumns(r, nameColumnWidth)
					end
				end
			end

			-- Two passes so scrollbar show/hide can settle while nested
			-- OnSizeChanged is ignored by the reentrancy guard.
			ApplyScrollAndColumns()
			ApplyScrollAndColumns()

			row.__sfConsumableListRefreshing = false
		end

		Refresh()
		RegisterRefresh(section, Refresh)
		scroll:HookScript("OnSizeChanged", Refresh)
	end)
end

-- Consumables Logs goal/progress summary: overall bar + per-item icon/percent.
-- @param section table Section to add row into
-- @param opts table Options with getProgress returning GoalProgress model
-- @return Frame The created row
function Controls:AddConsumableGoalSummary(section, opts)
	opts = opts or {}

	local getProgress = opts.getProgress
	if type(getProgress) ~= "function" then
		getProgress = function() return nil end
	end

	local rowHeight = opts.itemRowHeight or 22
	local iconSize = opts.iconSize or 18
	local maxItems = opts.maxItems or 64
	local barHeight = opts.barHeight or 16
	local fixedHeight = opts.height or 160

	return section:AddRow(fixedHeight, function(row)
		local _, control = self:InitRow(row, opts)

		local overallLabel = control:CreateFontString(nil, "ARTWORK", "GameFontNormal")
		overallLabel:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
		overallLabel:SetJustifyH("LEFT")
		overallLabel:SetText("Overall progress")

		local emptyText = control:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		emptyText:SetPoint("TOPLEFT", overallLabel, "BOTTOMLEFT", 0, -4)
		emptyText:SetJustifyH("LEFT")
		emptyText:SetText("No goals configured.")

		local bar = CreateFrame("StatusBar", nil, control)
		bar:SetPoint("TOPLEFT", overallLabel, "BOTTOMLEFT", 0, -6)
		bar:SetSize(opts.barWidth or 280, barHeight)
		bar:SetMinMaxValues(0, 100)
		bar:SetValue(0)
		if bar.SetStatusBarTexture then
			bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
		end
		if bar.SetStatusBarColor then
			bar:SetStatusBarColor(0.2, 0.7, 0.3, 1)
		end
		local barBg = bar:CreateTexture(nil, "BACKGROUND")
		barBg:SetAllPoints(bar)
		barBg:SetTexture("Interface\\Buttons\\WHITE8x8")
		barBg:SetVertexColor(0.15, 0.15, 0.15, 0.8)
		local barText = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		barText:SetPoint("CENTER", bar, "CENTER", 0, 0)

		local itemAnchor = CreateFrame("Frame", nil, control)
		itemAnchor:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -10)
		itemAnchor:SetPoint("TOPRIGHT", control, "TOPRIGHT", 0, -10)
		itemAnchor:SetHeight(1)

		local itemRows = {}

		local function EnsureItemRow(i)
			if itemRows[i] then return itemRows[i] end
			local r = CreateFrame("Frame", nil, itemAnchor)
			r:SetHeight(rowHeight)
			local icon = r:CreateTexture(nil, "ARTWORK")
			icon:SetSize(iconSize, iconSize)
			icon:SetPoint("LEFT", r, "LEFT", 0, 0)
			r.Icon = icon
			local label = r:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			label:SetPoint("LEFT", icon, "RIGHT", 6, 0)
			label:SetJustifyH("LEFT")
			r.Label = label
			itemRows[i] = r
			return r
		end

		local function ItemIcon(itemId)
			if GetItemIcon and itemId then
				local ok, tex = pcall(GetItemIcon, itemId)
				if ok and tex then return tex end
			end
			return "Interface\\Icons\\INV_Misc_QuestionMark"
		end

		local function Refresh()
			self:_ApplyRowState(row, section, opts, {bar})
			local progress = getProgress() or {}
			local items = progress.items or {}
			local hasPositive = progress.hasPositiveGoal and true or false

			if hasPositive then
				emptyText:Hide()
				bar:Show()
				local pct = tonumber(progress.overallPercent) or 0
				bar:SetValue(math.max(0, math.min(100, pct)))
				barText:SetText(string.format("%d%%", pct))
				overallLabel:SetText("Overall progress")
				itemAnchor:ClearAllPoints()
				itemAnchor:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -10)
				itemAnchor:SetPoint("TOPRIGHT", control, "TOPRIGHT", 0, -10)
			else
				bar:Hide()
				emptyText:Show()
				emptyText:SetText(progress.overallEmptyText or "No goals configured.")
				overallLabel:SetText("Overall progress")
				itemAnchor:ClearAllPoints()
				itemAnchor:SetPoint("TOPLEFT", emptyText, "BOTTOMLEFT", 0, -10)
				itemAnchor:SetPoint("TOPRIGHT", control, "TOPRIGHT", 0, -10)
			end

			local y = 0
			local limit = #items
			if limit > maxItems then limit = maxItems end
			for i = 1, limit do
				local entry = items[i]
				local r = EnsureItemRow(i)
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", itemAnchor, "TOPLEFT", 0, -y)
				r:SetPoint("TOPRIGHT", itemAnchor, "TOPRIGHT", 0, -y)
				r.Icon:SetTexture(ItemIcon(entry.itemId))
				if entry.noGoal then
					r.Label:SetText("No Goal")
				else
					r.Label:SetText(string.format("%d%%", tonumber(entry.percent) or 0))
				end
				r:Show()
				y = y + rowHeight + 2
			end
			for i = limit + 1, #itemRows do
				itemRows[i]:Hide()
			end

			local headerH = 22 + (hasPositive and (barHeight + 16) or 28)
			local need = headerH + math.max(rowHeight, y)
			if math.abs((row:GetHeight() or 0) - need) > 0.5 then
				row:SetHeight(need)
				if section.RequestReflow then
					section:RequestReflow()
				end
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Read-only overall progress bar only (no per-item summary). Matches Guild Bank
-- assistant bar appearance/percentage clamp for Raid Supplies Logs (#429).
-- @param section table Section to add row into
-- @param opts table Options with getProgress returning GoalProgress model
-- @return Frame The created row
function Controls:AddOverallProgressBar(section, opts)
	opts = opts or {}

	local getProgress = opts.getProgress
	if type(getProgress) ~= "function" then
		getProgress = function() return nil end
	end

	local barHeight = opts.barHeight or 14
	local rowHeight = opts.height or (barHeight + 12)

	local function Loc(key, default)
		if SF.LocaleText then
			return SF.LocaleText(key, default)
		end
		return default or key
	end

	return section:AddRow(rowHeight, function(row)
		local _, control = self:InitRow(row, opts)

		local emptyText = control:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		emptyText:SetPoint("LEFT", control, "LEFT", 0, 0)
		emptyText:SetPoint("RIGHT", control, "RIGHT", 0, 0)
		emptyText:SetJustifyH("LEFT")
		emptyText:SetText(Loc("RAID_SUPPLIES_NO_GOALS_CONFIGURED", "No goals configured."))

		local bar = CreateFrame("StatusBar", nil, control)
		bar:SetPoint("LEFT", control, "LEFT", 0, 0)
		bar:SetPoint("RIGHT", control, "RIGHT", 0, 0)
		bar:SetHeight(barHeight)
		if bar.SetMinMaxValues then bar:SetMinMaxValues(0, 100) end
		if bar.SetValue then bar:SetValue(0) end
		if bar.SetStatusBarTexture then
			bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
		end
		if bar.SetStatusBarColor then
			bar:SetStatusBarColor(0.2, 0.7, 0.3, 1)
		end
		local barBg = bar:CreateTexture(nil, "BACKGROUND")
		if barBg.SetAllPoints then barBg:SetAllPoints(bar) end
		if barBg.SetTexture then barBg:SetTexture("Interface\\Buttons\\WHITE8x8") end
		if barBg.SetVertexColor then barBg:SetVertexColor(0.15, 0.15, 0.15, 0.8) end
		local barText = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		barText:SetPoint("CENTER", bar, "CENTER", 0, 0)
		bar.Text = barText

		local function Refresh()
			self:_ApplyRowState(row, section, opts, { bar, emptyText })
			local progress = getProgress() or {}
			if progress.hasPositiveGoal then
				emptyText:Hide()
				bar:Show()
				local pct = tonumber(progress.overallPercent) or 0
				pct = math.max(0, math.min(100, pct))
				if bar.SetValue then bar:SetValue(pct) end
				if bar.Text then
					bar.Text:SetText(string.format("%d%%", pct))
				end
			else
				bar:Hide()
				emptyText:Show()
				emptyText:SetText(
					progress.overallEmptyText
						or Loc("RAID_SUPPLIES_NO_GOALS_CONFIGURED", "No goals configured.")
				)
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

--- Horizontally proportional contribution ranking chart (#447/#450).
-- Names on the left, bars fill plotting width relative to maxPositive, amount
-- labels sit above the bar with BOTTOMRIGHT at the bar's TOPRIGHT. Short, zero,
-- and negative bars clamp amount text into the plot area so names stay clear.
-- Omitting opts.label skips InitRow's reserved label column and uses full row
-- width. Vertically scrolls; does not shrink rows to fit.
-- @param section table Section to add into
-- @param opts table getRankings() → { rows, maxPositive, emptyReason, emptyText }
-- @return Frame The created row
function Controls:AddContributionRankingChart(section, opts)
	opts = opts or {}

	local getRankings = opts.getRankings
	if type(getRankings) ~= "function" then
		getRankings = function() return nil end
	end

	local rowHeight = opts.rowHeight or 28
	local nameWidth = opts.nameWidth or 140
	-- Amounts sit above bars (#450); keep a small end pad for scrollbar/clipping
	-- instead of the prior large right label gutter.
	local endPad = opts.endPad or opts.labelGutter or 8
	local barHeight = opts.barHeight or 12
	local minHeight = opts.minHeight or opts.height or 280
	local nameGap = opts.nameGap or 8
	local coinIconHeight = opts.coinIconHeight or 12
	-- Amount BOTTOMRIGHT sits on the bar top and draws upward. Without a top
	-- inset the first row's coin value is clipped by the ScrollFrame at y=0.
	-- Include the same inset in scroll content height so the last row stays
	-- reachable after the shift.
	local amountTopPad = opts.amountTopPad
	if amountTopPad == nil then
		amountTopPad = coinIconHeight + 2
	end
	amountTopPad = math.max(0, tonumber(amountTopPad) or 0)
	local hasLabel = opts.label and opts.label ~= ""

	local function Loc(key, default)
		if SF.LocaleText then
			return SF.LocaleText(key, default)
		end
		return default or key
	end

	--- Prefer Retail C_CurrencyInfo coin icons; legacy GetCoinTextureString was
	-- removed in 12.1.5. Scope this formatter to Rankings only (#450).
	local function FormatSignedCopper(copper)
		copper = math.floor(tonumber(copper) or 0)
		local negative = copper < 0
		local absCopper = negative and -copper or copper
		local text
		local currency = C_CurrencyInfo
		if currency and type(currency.GetCoinTextureString) == "function" then
			text = currency.GetCoinTextureString(absCopper, coinIconHeight)
		elseif GetCoinTextureString then
			text = GetCoinTextureString(absCopper, coinIconHeight)
		else
			local gold = math.floor(absCopper / 10000)
			local remain = absCopper - (gold * 10000)
			local silver = math.floor(remain / 100)
			remain = remain - (silver * 100)
			text = string.format("%dg %ds %dc", gold, silver, remain)
		end
		if negative then
			return "-" .. tostring(text)
		end
		return text
	end

	return section:AddRow(minHeight, function(row)
		local control
		if hasLabel then
			local _
			_, control = self:InitRow(row, opts)
		else
			-- Full-width chart: reclaim InitRow's reserved label column (#450).
			control = CreateFrame("Frame", nil, row)
			control:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
			control:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
			row.Control = control
		end

		local emptyText = control:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		emptyText:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
		emptyText:SetPoint("TOPRIGHT", control, "TOPRIGHT", 0, 0)
		emptyText:SetJustifyH("LEFT")
		emptyText:SetWordWrap(true)

		local scroll = CreateFrame("ScrollFrame", nil, control, "UIPanelScrollFrameTemplate")
		scroll:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
		scroll:SetPoint("BOTTOMRIGHT", control, "BOTTOMRIGHT", -24, 0)

		local content = CreateFrame("Frame", nil, scroll)
		content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
		content:SetWidth(1)
		content:SetHeight(1)
		scroll:SetScrollChild(content)

		-- Viewport-sized reusable row pool (#447). Pool slots are reused across
		-- scroll/resize; allocation stays O(viewport), not O(contributor count).
		local pool = {}
		local ROW_OVERSCAN = 2
		-- Ephemeral display model from the last authoritative Refresh only.
		-- OnSizeChanged / OnVerticalScroll recalculate geometry against this
		-- cache without rebuilding aggregation (#447).
		local cachedRankings = nil
		local layoutPass = 0
		local dataPass = 0

		local function AcquirePoolSlot(index)
			local entry = pool[index]
			if entry then
				entry.frame:Show()
				return entry
			end
			local frame = CreateFrame("Frame", nil, content)
			frame:SetHeight(rowHeight)
			local nameFS = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
			nameFS:SetPoint("LEFT", frame, "LEFT", 0, 0)
			nameFS:SetWidth(nameWidth)
			nameFS:SetJustifyH("LEFT")
			nameFS:SetWordWrap(false)
			if nameFS.SetMaxLines then
				nameFS:SetMaxLines(1)
			end
			local bar = CreateFrame("StatusBar", nil, frame)
			bar:SetHeight(barHeight)
			bar:SetPoint("LEFT", nameFS, "RIGHT", nameGap, -2)
			if bar.SetMinMaxValues then bar:SetMinMaxValues(0, 1) end
			if bar.SetValue then bar:SetValue(0) end
			if bar.SetStatusBarTexture then
				bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
			end
			if bar.SetStatusBarColor then
				bar:SetStatusBarColor(0.25, 0.55, 0.9, 1)
			end
			local barBg = bar:CreateTexture(nil, "BACKGROUND")
			if barBg.SetAllPoints then barBg:SetAllPoints(bar) end
			if barBg.SetTexture then barBg:SetTexture("Interface\\Buttons\\WHITE8x8") end
			if barBg.SetVertexColor then barBg:SetVertexColor(0.15, 0.15, 0.15, 0.8) end
			local amountFS = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			-- BOTTOMRIGHT of the amount at the bar's TOPRIGHT (#450). Short bars
			-- re-anchor in BindRow so text stays in the plot area.
			amountFS:SetPoint("BOTTOMRIGHT", bar, "TOPRIGHT", 0, 0)
			amountFS:SetJustifyH("RIGHT")
			entry = {
				frame = frame,
				name = nameFS,
				bar = bar,
				amount = amountFS,
			}
			pool[index] = entry
			return entry
		end

		local function HideUnused(fromIndex)
			for i = fromIndex, #pool do
				if pool[i] and pool[i].frame then
					pool[i].frame:Hide()
				end
			end
		end

		local function ViewportHeight()
			local h = 0
			if scroll.GetHeight then
				h = scroll:GetHeight() or 0
			end
			if h < 1 and control.GetHeight then
				h = control:GetHeight() or 0
			end
			if h < 1 then
				h = minHeight
			end
			return h
		end

		local function ComputePlotWidth()
			local width = control:GetWidth() or 0
			if width < 1 and row.GetWidth then
				width = row:GetWidth() or 0
			end
			local plotWidth = width - nameWidth - nameGap - endPad - 24
			if plotWidth < 40 then
				plotWidth = 40
			end
			content:SetWidth(math.max(1, width - 24))
			return plotWidth
		end

		local function BindRow(entry, rowData, y, plotWidth, maxPositive)
			local total = tonumber(rowData.totalCopper) or 0
			entry.frame:ClearAllPoints()
			entry.frame:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
			entry.frame:SetPoint("RIGHT", content, "RIGHT", 0, 0)
			entry.name:SetText(tostring(rowData.name or ""))
			entry.amount:SetText(FormatSignedCopper(total))
			local frac = 0
			if maxPositive > 0 and total > 0 then
				frac = total / maxPositive
				if frac > 1 then frac = 1 end
				if frac < 0 then frac = 0 end
			end
			local barW = math.floor(plotWidth * frac + 0.5)
			if barW < 0 then barW = 0 end
			-- Keep a measurable bar edge for amount anchoring on nonpositive rows.
			local drawnBarW = math.max(barW, 0.001)
			entry.bar:SetWidth(drawnBarW)
			if entry.bar.SetValue then
				entry.bar:SetValue(frac > 0 and 1 or 0)
			end
			entry.bar:Show()

			-- Place amount above the bar end; clamp short/zero/negative bars so
			-- the label stays inside the plot and clear of contributor names.
			local textW = 0
			if entry.amount.GetStringWidth then
				textW = tonumber(entry.amount:GetStringWidth()) or 0
			end
			local anchorX = math.max(drawnBarW, textW)
			entry.amount:ClearAllPoints()
			entry.amount:SetPoint("BOTTOMRIGHT", entry.bar, "TOPLEFT", anchorX, 0)
			entry.amount:SetJustifyH("RIGHT")
			entry._sfAmountAnchorX = anchorX
			entry._sfBarWidth = drawnBarW
			entry._sfAmountText = entry.amount:GetText()
			entry.frame:Show()
		end

		local function LayoutBars(rankings, plotWidth)
			layoutPass = layoutPass + 1
			local rows = type(rankings) == "table" and rankings.rows or nil
			if type(rows) ~= "table" or #rows == 0 then
				HideUnused(1)
				content:SetHeight(1)
				if scroll.SetVerticalScroll then
					scroll:SetVerticalScroll(0)
				end
				return
			end
			local totalRows = #rows
			local contentHeight = math.max(1, amountTopPad + totalRows * rowHeight)
			content:SetHeight(contentHeight)

			local viewportH = ViewportHeight()
			local scrollY = 0
			if scroll.GetVerticalScroll then
				scrollY = tonumber(scroll:GetVerticalScroll()) or 0
			end
			local maxScroll = math.max(0, contentHeight - viewportH)
			if scrollY < 0 then
				scrollY = 0
			elseif scrollY > maxScroll then
				scrollY = maxScroll
			end
			if scroll.SetVerticalScroll and (scroll.GetVerticalScroll == nil
					or (tonumber(scroll:GetVerticalScroll()) or 0) ~= scrollY) then
				-- Clamp without re-entering LayoutBars via OnVerticalScroll.
				local priorBusy = row.__sfRankingLayoutBusy
				row.__sfRankingLayoutBusy = true
				scroll:SetVerticalScroll(scrollY)
				row.__sfRankingLayoutBusy = priorBusy
			end

			local firstIdx = math.floor(math.max(0, scrollY - amountTopPad) / rowHeight)
				+ 1 - ROW_OVERSCAN
			if firstIdx < 1 then
				firstIdx = 1
			end
			local visibleSlots = math.ceil(viewportH / rowHeight) + (ROW_OVERSCAN * 2)
			if visibleSlots < 1 then
				visibleSlots = 1
			end
			local lastIdx = firstIdx + visibleSlots - 1
			if lastIdx > totalRows then
				lastIdx = totalRows
			end
			if firstIdx > totalRows then
				HideUnused(1)
				return
			end

			local maxPositive = tonumber(rankings.maxPositive) or 0
			local poolIdx = 1
			for i = firstIdx, lastIdx do
				local entry = AcquirePoolSlot(poolIdx)
				BindRow(entry, rows[i], amountTopPad + (i - 1) * rowHeight, plotWidth, maxPositive)
				poolIdx = poolIdx + 1
			end
			HideUnused(poolIdx)
		end

		local function ApplyEmptyOrBars(rankings)
			local rows = type(rankings) == "table" and rankings.rows or {}
			local emptyReason = rankings and rankings.emptyReason
			local customEmpty = rankings and rankings.emptyText
			local plotWidth = ComputePlotWidth()

			if type(customEmpty) == "string" and customEmpty ~= "" then
				scroll:Hide()
				emptyText:Show()
				emptyText:SetText(customEmpty)
				HideUnused(1)
				content:SetHeight(1)
				return
			end
			-- No active campaign: blank content area; retain page navigation (#450).
			if emptyReason == "no_campaign" then
				scroll:Hide()
				emptyText:Hide()
				emptyText:SetText("")
				HideUnused(1)
				content:SetHeight(1)
				return
			end
			if #rows == 0 and emptyReason == "credit_unavailable" then
				scroll:Hide()
				emptyText:Show()
				emptyText:SetText(Loc("GUILD_SUPPLIES_RANKINGS_CREDIT_UNAVAILABLE",
					"Contribution credit is temporarily unavailable while corrections reconcile."))
				HideUnused(1)
				content:SetHeight(1)
				return
			end
			if #rows == 0 and emptyReason == "no_contributions" then
				scroll:Hide()
				emptyText:Show()
				emptyText:SetText(Loc("GUILD_SUPPLIES_RANKINGS_NO_HISTORY",
					"No credited contributions are recorded for this campaign yet."))
				HideUnused(1)
				content:SetHeight(1)
				return
			end
			if #rows == 0 then
				scroll:Hide()
				emptyText:Show()
				emptyText:SetText(Loc("GUILD_SUPPLIES_RANKINGS_NO_HISTORY",
					"No credited contributions are recorded for this campaign yet."))
				HideUnused(1)
				content:SetHeight(1)
				return
			end
			emptyText:Hide()
			scroll:Show()
			LayoutBars(rankings, plotWidth)
		end

		--- Authoritative data refresh (section RegisterRefresh / initial build).
		local function Refresh()
			self:_ApplyRowState(row, section, opts, { scroll, emptyText })
			dataPass = dataPass + 1
			local rankings = getRankings() or {}
			cachedRankings = rankings
			ApplyEmptyOrBars(rankings)
		end

		--- Resize/scroll layout against the cached ephemeral model. Never walks
		-- the ledger again outside a page render pass (#447).
		local function LayoutOnly()
			if row.__sfRankingLayoutBusy then
				return
			end
			row.__sfRankingLayoutBusy = true
			local ok, err = pcall(function()
				self:_ApplyRowState(row, section, opts, { scroll, emptyText })
				ApplyEmptyOrBars(cachedRankings or {})
			end)
			row.__sfRankingLayoutBusy = false
			if not ok then
				error(tostring(err or "ranking layout failed"), 0)
			end
		end

		-- Test hooks (nil in production consumers).
		control.__sfRankingDataPass = function() return dataPass end
		control.__sfRankingLayoutPass = function() return layoutPass end
		control.__sfRankingPoolCount = function() return #pool end
		control.__sfRankingScroll = scroll
		control.__sfRankingContent = content
		control.__sfRankingEmptyText = emptyText
		control.__sfRankingHasLabel = hasLabel and true or false
		control.__sfRankingAmountTopPad = amountTopPad
		control.__sfRankingFormatCopper = FormatSignedCopper
		control.__sfRankingVisibleNames = function()
			local names = {}
			for i = 1, #pool do
				local entry = pool[i]
				if entry and entry.frame and entry.frame:IsShown() and entry.name then
					names[#names + 1] = entry.name:GetText()
				end
			end
			return names
		end
		control.__sfRankingVisibleAmounts = function()
			local amounts = {}
			for i = 1, #pool do
				local entry = pool[i]
				if entry and entry.frame and entry.frame:IsShown() then
					amounts[#amounts + 1] = {
						text = entry._sfAmountText or (entry.amount and entry.amount:GetText()) or "",
						anchorX = entry._sfAmountAnchorX,
						barWidth = entry._sfBarWidth,
					}
				end
			end
			return amounts
		end

		if control.HookScript and not control.__sfRankingSizeHook then
			control.__sfRankingSizeHook = true
			control:HookScript("OnSizeChanged", function()
				LayoutOnly()
			end)
		end
		-- Hook rather than SetScript so UIPanelScrollFrameTemplate's inherited
		-- ScrollFrame_OnVerticalScroll still syncs ScrollBar value and arrow
		-- button enabled state (#447).
		if scroll.HookScript and not scroll.__sfRankingScrollHook then
			scroll.__sfRankingScrollHook = true
			scroll:HookScript("OnVerticalScroll", function()
				LayoutOnly()
			end)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end, { fillHeight = opts.fillHeight })
end

function Controls:AddLogTable(section, opts)
	opts = opts or {}

	local getRows = opts.getRows
	if type(getRows) ~= "function" then
		getRows = function() return {} end
	end

	local columns = opts.columns or {}
	local rowHeight = opts.rowHeight or 22
	local rowSpacing = opts.rowSpacing or 1
	local headerHeight = opts.headerHeight or 24
	local columnGap = opts.columnGap or 8
	local minHeight = opts.minHeight or opts.height or 260

	return section:AddRow(minHeight, function(row)
		local container = CreateFrame("Frame", nil, row)
		container:SetAllPoints(row)

		local tableArea = CreateFrame("Frame", nil, container)
		tableArea:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
		tableArea:SetPoint("TOPRIGHT", container, "TOPRIGHT", 0, 0)
		tableArea:SetHeight(headerHeight)

		local header = CreateFrame("Frame", nil, tableArea)
		header:SetAllPoints(tableArea)

		local headerBg = header:CreateTexture(nil, "BACKGROUND")
		headerBg:SetAllPoints(header)
		headerBg:SetColorTexture(1, 1, 1, 0.08)

		local scroll = CreateFrame("ScrollFrame", nil, container, "UIPanelScrollFrameTemplate")
		scroll:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -4)
		scroll:SetPoint("BOTTOMRIGHT", container, "BOTTOMRIGHT", 0, 0)

		local content = CreateFrame("Frame", nil, scroll)
		content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
		content:SetHeight(1)
		scroll:SetScrollChild(content)

		local emptyText = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
		emptyText:SetPoint("TOPLEFT", content, "TOPLEFT", 8, -8)
		emptyText:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, -8)
		emptyText:SetJustifyH("LEFT")
		emptyText:Hide()

		--- Resolve opts.emptyText whether it is a string or a callable (#453).
		-- Must run before the first SetText so FontString never receives a function.
		local function ResolveEmptyText()
			local empty = opts.emptyText
			if type(empty) == "function" then
				local ok, value = pcall(empty)
				if ok then
					empty = value
				else
					empty = nil
				end
			end
			if type(empty) ~= "string" or empty == "" then
				empty = "No logs found matching the selected filters."
			end
			return empty
		end
		emptyText:SetText(ResolveEmptyText())

		local headerCells = {}
		for index, column in ipairs(columns) do
			local cell = CreateFrame("Frame", nil, header)
			local label = cell:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
			label:SetPoint("LEFT", cell, "LEFT", 4, 0)
			label:SetPoint("RIGHT", cell, "RIGHT", -4, 0)
			label:SetJustifyH(column.justifyH or "LEFT")
			label:SetText(column.label or "")
			if label.SetWordWrap then
				label:SetWordWrap(false)
			end
			headerCells[index] = cell
			cell.Text = label
		end

		local rows = {}
		-- When virtualize is set, only a bounded pool of row frames is created and
		-- rebound to the visible scroll window. Full-history access remains via scroll.
		local virtualize = opts.virtualize and true or false
		-- A virtualized table may supply getRowSource() -> count, rowAt(index)
		-- in place of getRows, so only rows that come into view are built.
		local getRowSource = virtualize and type(opts.getRowSource) == "function" and opts.getRowSource or nil
		local stride = rowHeight + rowSpacing
		local cachedCount, cachedRowAt = 0, nil
		local cachedEnabled = true
		local lastAvailableWidth = 0
		-- Scroll identity for campaign/dataset/filter changes (#453).
		local lastScrollContextKey = nil

		local function LayoutCells(parent, cells, availableWidth)
			local fixedWidth = 0
			local flexibleColumns = 0
			for _, column in ipairs(columns) do
				if column.width then
					fixedWidth = fixedWidth + column.width
				else
					flexibleColumns = flexibleColumns + 1
				end
			end

			local totalGap = math.max(0, (#columns - 1) * columnGap)
			local flexibleWidth = 0
			if flexibleColumns > 0 then
				flexibleWidth = math.floor(math.max(1, availableWidth - fixedWidth - totalGap) / flexibleColumns)
			end

			local xOffset = 0
			for index, column in ipairs(columns) do
				local width = column.width or flexibleWidth
				local cell = cells[index]
				if cell then
					cell:ClearAllPoints()
					cell:SetPoint("TOPLEFT", parent, "TOPLEFT", xOffset, 0)
					cell:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", xOffset, 0)
					cell:SetWidth(width)
				end
				xOffset = xOffset + width + columnGap
			end
		end

		local function ShowRowTooltip(dataRow)
			local tip = dataRow.__sfTooltip
			if type(tip) ~= "string" or tip == "" then
				return
			end
			if not GameTooltip then
				return
			end
			GameTooltip:SetOwner(dataRow, "ANCHOR_RIGHT")
			GameTooltip:SetText(tip, 1, 1, 1, 1, true)
			GameTooltip:Show()
		end

		local function EnsureRow(index)
			if rows[index] then
				return rows[index]
			end

			local dataRow = CreateFrame("Button", nil, content)
			dataRow:SetHeight(rowHeight)
			dataRow:EnableMouse(true)

			local hover = dataRow:CreateTexture(nil, "BACKGROUND")
			hover:SetAllPoints(dataRow)
			hover:SetColorTexture(1, 1, 1, 0.10)
			hover:Hide()
			dataRow.Hover = hover

			dataRow:SetScript("OnEnter", function(self)
				self.Hover:Show()
				ShowRowTooltip(self)
			end)
			dataRow:SetScript("OnLeave", function(self)
				self.Hover:Hide()
				if GameTooltip and GameTooltip.Hide then
					GameTooltip:Hide()
				end
			end)

			dataRow.Cells = {}
			for columnIndex, column in ipairs(columns) do
				local cell = CreateFrame("Frame", nil, dataRow)
				-- Opt-in action cells (#459). Default columns stay text-only so
				-- Loot Logs and other consumers are unchanged.
				if column.kind == "action" then
					local button = CreateFrame("Button", nil, cell, "UIPanelButtonTemplate")
					button:SetPoint("LEFT", cell, "LEFT", 2, 0)
					button:SetPoint("RIGHT", cell, "RIGHT", -2, 0)
					button:SetHeight(math.max(16, (rowHeight or 22) - 6))
					button:Hide()
					cell.ActionButton = button
					cell:EnableMouse(false)
				else
					local text = cell:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
					text:SetPoint("LEFT", cell, "LEFT", 4, 0)
					text:SetPoint("RIGHT", cell, "RIGHT", -4, 0)
					text:SetJustifyH(column.justifyH or "LEFT")
					if text.SetWordWrap then
						text:SetWordWrap(false)
					end
					if text.SetMaxLines then
						text:SetMaxLines(1)
					end
					cell.Text = text
					cell:EnableMouse(true)
					cell:SetScript("OnEnter", function()
						cell.__sfHovered = true
						dataRow.Hover:Show()
						if cell.hyperlink and GameTooltip and GameTooltip.SetHyperlink then
							GameTooltip:SetOwner(cell, "ANCHOR_RIGHT")
							GameTooltip:SetHyperlink(cell.hyperlink)
							GameTooltip:Show()
						elseif dataRow.__sfTooltip then
							ShowRowTooltip(dataRow)
						end
					end)
					cell:SetScript("OnLeave", function()
						cell.__sfHovered = false
						dataRow.Hover:Hide()
						if GameTooltip and GameTooltip.Hide then
							GameTooltip:Hide()
						end
					end)
					cell:SetScript("OnMouseUp", function()
						local itemRef = cell.itemRef
						if type(itemRef) ~= "string" or itemRef == "" then
							return
						end
						if type(SetItemRef) == "function" then
							SetItemRef(itemRef, cell.itemLinkText or cell.hyperlink or itemRef, "LeftButton")
						end
					end)
				end
				dataRow.Cells[columnIndex] = cell
			end

			rows[index] = dataRow
			return dataRow
		end

		-- Hiding a pooled row ends any hover on it (WoW may not deliver OnLeave),
		-- so a stale flag cannot open a tooltip when the frame is rebound later.
		local function HideDataRow(dataRow)
			for _, cell in ipairs(dataRow.Cells or {}) do
				if cell.__sfHovered then
					cell.__sfHovered = false
					if GameTooltip and GameTooltip.IsOwned and GameTooltip:IsOwned(cell) and GameTooltip.Hide then
						GameTooltip:Hide()
					end
				end
			end
			dataRow:Hide()
		end

		local function BindRow(dataRow, rowData, enabled, availableWidth)
			dataRow:SetAlpha(enabled and 1 or 0.45)
			dataRow.__sfTooltip = type(rowData) == "table" and rowData.tooltip or nil
			-- Bind against the current row payload (event id), never the pool index.
			dataRow.__sfRowData = rowData
			for columnIndex, column in ipairs(columns) do
				local cell = dataRow.Cells[columnIndex]
				if column.kind == "action" then
					local button = cell.ActionButton
					if button then
						button:SetScript("OnClick", nil)
						-- Optional per-column field names so a table can host
						-- more than one action (Edit + Delete) (#465).
						local showKey = column.showKey or "showAction"
						local actionKey = column.actionKey or "onAction"
						local labelKey = column.labelKey or "actionLabel"
						local show = enabled and type(rowData) == "table"
							and rowData[showKey] == true
							and type(rowData[actionKey]) == "function"
						if show then
							local label = rowData[labelKey]
							if type(label) ~= "string" or label == "" then
								label = column.label or "Edit"
							end
							button:SetText(label)
							-- Capture durable id at bind time so recycled frames
							-- always invoke the newly bound entry.
							local boundId = rowData.id
							local boundAction = rowData[actionKey]
							button:SetScript("OnClick", function()
								if type(boundAction) == "function" then
									boundAction(boundId, dataRow.__sfRowData)
								end
							end)
							button:Show()
							if button.Enable then
								button:Enable()
							end
						else
							button:Hide()
						end
					end
				else
					local value = rowData and rowData[column.key]
					if cell.Text then
						cell.Text:SetText(value or "")
					end
					local hyperlink
					local itemRef
					if SF.LootLog and SF.LootLog.ExtractItemHyperlink then
						hyperlink = SF.LootLog.ExtractItemHyperlink(value)
					end
					if SF.LootLog and SF.LootLog.ExtractItemRef then
						itemRef = SF.LootLog.ExtractItemRef(value)
					end
					local previousHyperlink = cell.hyperlink
					cell.hyperlink = hyperlink
					cell.itemRef = itemRef
					cell.itemLinkText = hyperlink and value or nil
					-- A recycled cell under a stationary cursor must not keep
					-- describing its previous item. Act only when the link changed
					-- and the pointer is on this cell: replace or hide a tooltip
					-- this cell owns, or open one when nothing else is showing
					-- (e.g. item -> plain text -> item, with no new OnEnter).
					if previousHyperlink ~= hyperlink and GameTooltip then
						local owned = GameTooltip.IsOwned and GameTooltip:IsOwned(cell)
						if owned then
							if hyperlink and GameTooltip.SetHyperlink then
								GameTooltip:SetOwner(cell, "ANCHOR_RIGHT")
								GameTooltip:SetHyperlink(hyperlink)
								GameTooltip:Show()
							elseif GameTooltip.Hide then
								GameTooltip:Hide()
							end
						elseif hyperlink and cell.__sfHovered and GameTooltip.SetHyperlink
							and not (GameTooltip.IsShown and GameTooltip:IsShown())
						then
							GameTooltip:SetOwner(cell, "ANCHOR_RIGHT")
							GameTooltip:SetHyperlink(hyperlink)
							GameTooltip:Show()
						end
					end
				end
			end
			if availableWidth and availableWidth > 0 then
				LayoutCells(dataRow, dataRow.Cells, availableWidth)
			end
			dataRow:Show()
		end

		local function SetScrollBarShown(show)
			local scrollBar = scroll.ScrollBar
			if not scrollBar then return 0 end

			scrollBar:SetShown(show)
			if not show then
				scroll:SetVerticalScroll(0)
				if scrollBar.SetValue then
					scrollBar:SetValue(0)
				end
				if scrollBar.Disable then
					scrollBar:Disable()
				end
				return 0
			end

			if scrollBar.Enable then
				scrollBar:Enable()
			end
			return scrollBar:GetWidth() or 20
		end

		local function ResolveScrollContextKey()
			local keyFn = opts.getScrollContextKey
			if type(keyFn) ~= "function" then
				return nil
			end
			local ok, value = pcall(keyFn)
			if not ok or type(value) ~= "string" then
				return ""
			end
			return value
		end

		--- Reset scroll on context change; otherwise clamp to the valid range.
		-- Ordinary refreshes with an unchanged context keep the user's offset.
		local function SyncScrollOffset(contentHeight, forceReset)
			local visibleHeight = math.max(1, (scroll:GetHeight() or 0) - 2)
			local maxScroll = math.max(0, (tonumber(contentHeight) or 0) - visibleHeight)
			local scrollOffset = 0
			if not forceReset and scroll.GetVerticalScroll then
				scrollOffset = tonumber(scroll:GetVerticalScroll()) or 0
			end
			if scrollOffset < 0 then
				scrollOffset = 0
			elseif scrollOffset > maxScroll then
				scrollOffset = maxScroll
			end
			if scroll.SetVerticalScroll then
				local current = scroll.GetVerticalScroll and (tonumber(scroll:GetVerticalScroll()) or 0) or nil
				if current == nil or current ~= scrollOffset then
					scroll:SetVerticalScroll(scrollOffset)
				end
			end
			local scrollBar = scroll.ScrollBar
			if scrollBar and scrollBar.SetValue and (forceReset or scrollOffset == 0 or scrollOffset == maxScroll) then
				local barValue = scrollBar.GetValue and tonumber(scrollBar:GetValue()) or nil
				if barValue == nil or barValue ~= scrollOffset then
					scrollBar:SetValue(scrollOffset)
				end
			end
			return scrollOffset
		end

		local function RenderVirtualWindow(availableWidth)
			local total = cachedCount
			local visibleHeight = math.max(1, (scroll:GetHeight() or 0) - 2)
			local contentHeight = (total > 0) and (total * stride - rowSpacing) or 1
			local scrollOffset = SyncScrollOffset(contentHeight, false)
			local firstIndex = 1
			if stride > 0 then
				firstIndex = math.floor(scrollOffset / stride) + 1
			end
			if firstIndex < 1 then
				firstIndex = 1
			end
			-- One extra row above/below so scrolling stays continuous.
			local visibleCount = math.ceil(visibleHeight / math.max(1, stride)) + 2
			if visibleCount < 4 then
				visibleCount = 4
			end
			-- The pool is sized from the viewport (never from history length), so
			-- frames stay bounded by window height while every row stays reachable.
			-- A fixed default cap would hide the oldest rows in tall windows;
			-- maxVirtualRows is an explicit per-table opt-in only.
			if opts.maxVirtualRows and visibleCount > opts.maxVirtualRows then
				visibleCount = opts.maxVirtualRows
			end
			if firstIndex > total then
				firstIndex = math.max(1, total - visibleCount + 1)
			end
			local lastIndex = math.min(total, firstIndex + visibleCount - 1)
			local poolIndex = 0
			for dataIndex = firstIndex, lastIndex do
				poolIndex = poolIndex + 1
				local dataRow = EnsureRow(poolIndex)
				local yOffset = (dataIndex - 1) * stride
				dataRow:ClearAllPoints()
				dataRow:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yOffset)
				dataRow:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -yOffset)
				BindRow(dataRow, cachedRowAt(dataIndex), cachedEnabled, availableWidth)
			end
			for index = poolIndex + 1, #rows do
				HideDataRow(rows[index])
			end
		end

		local function RefreshVirtualWindowOnly()
			if row.__sfLogTableRefreshing then
				return
			end
			if not virtualize then
				return
			end
			row.__sfLogTableRefreshing = true
			local ok, err = pcall(function()
				RenderVirtualWindow(lastAvailableWidth)
			end)
			row.__sfLogTableRefreshing = false
			if not ok then
				error(tostring(err or "AddLogTable virtual window failed"), 0)
			end
		end

		local function Refresh()
			if row.__sfLogTableRefreshing then
				return
			end
			row.__sfLogTableRefreshing = true
			local ok, err = pcall(function()
			local _, enabled = self:_ApplyRowState(row, section, opts, {scroll})
			local dataRows, total
			if getRowSource then
				total, cachedRowAt = getRowSource()
				total = tonumber(total) or 0
			else
				dataRows = getRows() or {}
				total = #dataRows
				cachedRowAt = function(index)
					return dataRows[index]
				end
			end
			cachedCount = total
			cachedEnabled = enabled and true or false

			local contentHeight
			if virtualize then
				contentHeight = (total > 0) and (total * stride - rowSpacing) or 1
				content:SetHeight(math.max(1, contentHeight))
			else
				local yOffset = 0
				for index, rowData in ipairs(dataRows) do
					local dataRow = EnsureRow(index)
					dataRow:ClearAllPoints()
					dataRow:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -yOffset)
					dataRow:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -yOffset)
					BindRow(dataRow, rowData, enabled, nil)
					yOffset = yOffset + stride
				end
				for index = #dataRows + 1, #rows do
					HideDataRow(rows[index])
				end
				contentHeight = (#dataRows > 0) and (yOffset - rowSpacing) or 1
				content:SetHeight(math.max(1, contentHeight))
			end

			-- Campaign/dataset/filter identity changes reset scroll; shrinking
			-- results only clamp. Unchanged-context refreshes keep the offset.
			local ctxKey = ResolveScrollContextKey()
			local forceReset = (total == 0)
			if ctxKey ~= nil then
				if lastScrollContextKey ~= nil and ctxKey ~= lastScrollContextKey then
					forceReset = true
				end
				lastScrollContextKey = ctxKey
			end
			SyncScrollOffset(contentHeight, forceReset)

			emptyText:SetText(ResolveEmptyText())
			emptyText:SetShown(total == 0)

			local function ApplyScrollAndColumns()
				local visibleHeight = math.max(1, (scroll:GetHeight() or 0) - 2)
				local showScrollbar = contentHeight > visibleHeight
				local scrollBarWidth = SetScrollBarShown(showScrollbar)

				tableArea:ClearAllPoints()
				tableArea:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)
				tableArea:SetPoint("TOPRIGHT", container, "TOPRIGHT", -(showScrollbar and (scrollBarWidth + 4) or 0), 0)
				tableArea:SetHeight(headerHeight)

				local availableWidth = math.max(1, tableArea:GetWidth() or ((scroll:GetWidth() or 0) - scrollBarWidth - 4))
				content:SetWidth(availableWidth)
				lastAvailableWidth = availableWidth

				LayoutCells(header, headerCells, availableWidth)
				if virtualize then
					RenderVirtualWindow(availableWidth)
				else
					for index = 1, #dataRows do
						local dataRow = rows[index]
						if dataRow and dataRow:IsShown() then
							LayoutCells(dataRow, dataRow.Cells, availableWidth)
						end
					end
				end
			end

			-- Two passes so showing or hiding the scrollbar can settle while
			-- nested OnSizeChanged is ignored by the reentrancy guard.
			ApplyScrollAndColumns()
			ApplyScrollAndColumns()
			end)
			row.__sfLogTableRefreshing = false
			if not ok then
				error(tostring(err or "AddLogTable refresh failed"), 0)
			end
		end

		Refresh()
		RegisterRefresh(section, Refresh)
		row:HookScript("OnSizeChanged", Refresh)
		scroll:HookScript("OnSizeChanged", Refresh)
		if virtualize then
			-- Rebind the pooled rows as the user scrolls without rebuilding getRows().
			if scroll.HookScript then
				scroll:HookScript("OnVerticalScroll", function()
					RefreshVirtualWindowOnly()
				end)
			end
			local scrollBar = scroll.ScrollBar
			if scrollBar and scrollBar.HookScript then
				scrollBar:HookScript("OnValueChanged", function()
					RefreshVirtualWindowOnly()
				end)
			end
		end
		-- Expose pool/scroll hooks for lifecycle and #453 behavioral tests.
		row.__sfLogTableRowCount = function()
			return #rows
		end
		row.__sfLogTableVirtualize = virtualize
		row.__sfLogTableScroll = scroll
		row.__sfLogTableGetVerticalScroll = function()
			if scroll.GetVerticalScroll then
				return tonumber(scroll:GetVerticalScroll()) or 0
			end
			return 0
		end
		row.__sfLogTableSetVerticalScroll = function(offset)
			if scroll.SetVerticalScroll then
				scroll:SetVerticalScroll(tonumber(offset) or 0)
			end
			if virtualize then
				RefreshVirtualWindowOnly()
			end
		end
		row.__sfLogTableRefresh = Refresh
	end, { fillHeight = opts.fillHeight })
end

-- =======================================
-- Help Text
-- =======================================
-- Add a help text row with optional indentation and dynamic height
-- @param section table Section to add row into
-- @param opts table Options including text, indent, padding, minHeight
-- @return Frame The created row
function Controls:AddHelpText(section, opts)
	opts = opts or {}

	-- indent can be:
	--  "label"   -> starts at far left
	--  "control" -> starts where controls begin (after label column)
	--  number    -> explicit px indent
	local indent = opts.indent or "label"
	local indentX = 0
	if indent == "control" then
		indentX = LABEL_WIDTH + GUTTER
	elseif type(indent) == "number" then
		indentX = indent
	end

	local padTop = opts.padTop or 2
	local padBottom = opts.padBottom or 2
	local minHeight = opts.minHeight or 14

	return section:AddRow(minHeight + padTop + padBottom, function(row)
		local fs = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		fs:SetPoint("TOPLEFT", row, "TOPLEFT", indentX, -padTop)
		fs:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, -padTop)
		fs:SetJustifyH("LEFT")
		fs:SetJustifyV("TOP")
		fs:SetWordWrap(true)
		local function ResolveText()
			if type(opts.getText) == "function" then
				local ok, value = pcall(opts.getText)
				if ok and value ~= nil then
					return tostring(value)
				end
				return ""
			end
			return opts.text or ""
		end
		fs:SetText(ResolveText())

		local function UpdateHeight()
			-- Width is sometimes 0 during the first layout pass; try again later.
			local w = row:GetWidth() or 0
			if w < 60 then return end

			-- With left+right anchors set, the fontstring already has width.
			local textH = fs:GetStringHeight() or 0
			local wanted = math.max(minHeight, textH) + padTop + padBottom

			if math.abs((row:GetHeight() or 0) - wanted) > 0.5 then
				row:SetHeight(wanted)

				-- IMPORTANT: request a deferred reflow, never synchronous reflow here
				if section.RequestReflow then
					section:RequestReflow()
				end
			end
		end

		local function Refresh()
			if type(opts.getText) == "function" then
				fs:SetText(ResolveText())
			end
			self:_ApplyRowState(row, section, opts, {})
			UpdateHeight()
		end

		Refresh()
		RegisterRefresh(section, Refresh)

		local function ScheduleUpdate()
			-- Coalesce multiple size changes into one next-frame calc
			if row.__sfHelpScheduled then return end
			row.__sfHelpScheduled = true

			if C_Timer and C_Timer.After then
				C_Timer.After(0, function()
					row.__sfHelpScheduled = false
					UpdateHeight()
				end)
			else
				row.__sfHelpScheduled = false
				UpdateHeight()
			end
		end

		-- Resize after the row gets a real width (and on future resizes)
		row:HookScript("OnSizeChanged", ScheduleUpdate)

		-- Run at least once after build; next-frame ensures the row has a width
		ScheduleUpdate()
	end)
end

-- =======================================
-- Key/Value Box
-- =======================================
-- Add a key/value table-style box (no borders, subtle background)
-- @param section table Section to add row into
-- @param opts table Options including items (array of {key=, value=}), keyWidth, rowHeight
-- @return Frame The created row
function Controls:AddKeyValueBox(section, opts)
	opts = opts or {}
	local items = type(opts.items) == "table" and opts.items or {}
	local rowHeight = tonumber(opts.rowHeight) or 18
	local rowGap = tonumber(opts.rowGap) or 2
	local padX = tonumber(opts.padX) or 10
	local padY = tonumber(opts.padY) or 8
	local keyWidth = tonumber(opts.keyWidth) or 160
	local keyGap = tonumber(opts.keyGap) or 12

	local count = #items
	local height = (padY * 2) + (count * rowHeight) + (math.max(0, count - 1) * rowGap)
	height = math.max(24, height)

	return section:AddRow(height, function(row)
		local container = CreateFrame("Frame", nil, row)
		container:SetAllPoints(row)

		local bg = container:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints(container)
		bg:SetColorTexture(0, 0, 0, 0.25)

		local keyFont = opts.keyFontObject or "GameFontHighlightSmall"
		local valueFont = opts.valueFontObject or "GameFontDisableSmall"

		local widgets = { container }
		local y = -padY
		for i = 1, count do
			local entry = items[i]
			if type(entry) == "table" then
				local keyText = entry.key or entry[1] or ""
				local valueText = entry.value or entry[2] or ""

				local keyFs = container:CreateFontString(nil, "ARTWORK", keyFont)
				keyFs:SetPoint("TOPLEFT", container, "TOPLEFT", padX, y)
				keyFs:SetWidth(keyWidth)
				keyFs:SetJustifyH("LEFT")
				keyFs:SetText(tostring(keyText))

				local valueFs = container:CreateFontString(nil, "ARTWORK", valueFont)
				valueFs:SetPoint("TOPLEFT", keyFs, "TOPRIGHT", keyGap, 0)
				valueFs:SetPoint("TOPRIGHT", container, "TOPRIGHT", -padX, y)
				valueFs:SetJustifyH("LEFT")
				valueFs:SetText(tostring(valueText))

				widgets[#widgets + 1] = keyFs
				widgets[#widgets + 1] = valueFs
				y = y - (rowHeight + rowGap)
			end
		end

		local function Refresh()
			self:_ApplyRowState(row, section, opts, widgets)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- =======================================
-- Spacer Row (with visibility/admin options)
-- =======================================
function Controls:AddSpacerRow(section, opts)
	opts = opts or {}
	local height = tonumber(opts.height) or 8

	return section:AddRow(height, function(row)
		local function Refresh()
			self:_ApplyRowState(row, section, opts, nil)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- =======================================
-- Title Divider Row (center title + lines)
-- =======================================
function Controls:AddTitleDivider(section, opts)
	opts = opts or {}
	local height = tonumber(opts.height) or 22

	return section:AddRow(height, function(row)
		local divider
		if UI.TitleDivider and UI.TitleDivider.Create then
			divider = UI.TitleDivider:Create(row, opts.text, opts.tooltip, opts)
			divider:SetAllPoints(row)
		end

		local function Refresh()
			self:_ApplyRowState(row, section, opts, {divider})
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- =======================================
-- Template Editor (Label + EditBox + Button)
-- =======================================
-- Add a 3-row editor: label row, full-width edit box row, and a button row.
-- Useful for settings that feel too cramped as a single inline row.
-- @param section table Section to add rows into
-- @param opts table Options including label, get/set or path, buttonText, onReset, visible/enabled/adminOnly
-- @return table rows {labelRow=Frame, editRow=Frame, buttonRow=Frame}
function Controls:AddTemplateEditor(section, opts)
	opts = opts or {}
	local get, set = ResolveGetSet(opts)

	local labelRow = section:AddRow(opts.labelHeight or 18, function(row)
		local fs = row:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
		fs:SetPoint("LEFT", row, "LEFT", 0, 0)
		fs:SetPoint("RIGHT", row, "RIGHT", 0, 0)
		fs:SetJustifyH("LEFT")
		fs:SetText(opts.label or "")

		local function Refresh()
			self:_ApplyRowState(row, section, opts, {fs})
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)

	local editRow = section:AddRow(opts.editHeight or 26, function(row)
		local edit = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
		edit:SetAutoFocus(false)
		edit:SetPoint("LEFT", row, "LEFT", 0, 0)
		edit:SetPoint("RIGHT", row, "RIGHT", 0, 0)
		edit:SetHeight(22)
		edit:SetTextColor(1, 1, 1)
		if edit.SetHighlightColor then
			edit:SetHighlightColor(0.25, 0.5, 1, 0.35)
		end

		if opts.maxLetters then
			edit:SetMaxLetters(opts.maxLetters)
		end

		local ignore = false

		local function Commit()
			if ignore then return end
			if edit.IsEnabled and not edit:IsEnabled() then return end

			local text = edit:GetText() or ""
			set(text)

			if opts.onCommit then
				opts.onCommit(text, edit)
			end
		end

		edit:SetScript("OnEnterPressed", function(selfEdit)
			Commit()
			selfEdit:ClearFocus()
		end)

		edit:SetScript("OnEditFocusLost", function()
			Commit()
		end)

		local function Refresh()
			ignore = true
			edit:SetText(tostring(get() or ""))
			if edit.SetCursorPosition then
				edit:SetCursorPosition(0)
			end
			ignore = false

			local _, enabled = self:_ApplyRowState(row, section, opts, {edit})
			local c = enabled and 1 or 0.6
			edit:SetTextColor(c, c, c)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)

	local buttonRow = section:AddRow(opts.buttonHeight or 26, function(row)
		local btn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		btn:SetPoint("LEFT", row, "LEFT", 0, 0)
		btn:SetSize(opts.buttonWidth or 120, 22)
		btn:SetText(opts.buttonText or "Reset")

		btn:SetScript("OnClick", function()
			if btn.IsEnabled and not btn:IsEnabled() then return end
			if opts.onReset then
				opts.onReset(btn)
			end
		end)

		local function Refresh()
			self:_ApplyRowState(row, section, opts, {btn})
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)

	return {
		labelRow = labelRow,
		editRow = editRow,
		buttonRow = buttonRow,
	}
end

-- Add a scrollable text box (read-only, multiline, copyable)
-- @param section table Section to add row into
-- @param opts table Options including label, height, get
-- @return Frame The created row
function Controls:AddScrollableText(section, opts)
	opts = opts or {}
	local get = opts.get or function() return "" end
	local height = opts.height or 200
	local hasLabel = opts.label and opts.label ~= ""
	
	return section:AddRow(height + 4, function(row)
		local scrollFrame, editBox
		
		if hasLabel then
			-- Normal layout with label
			local label, control = self:InitRow(row, opts)
			
			scrollFrame = CreateFrame("ScrollFrame", nil, control, "UIPanelScrollFrameTemplate")
			scrollFrame:SetPoint("TOPLEFT", control, "TOPLEFT", 0, 0)
			scrollFrame:SetPoint("BOTTOMRIGHT", control, "BOTTOMRIGHT", -4, 0)
			
			editBox = CreateFrame("EditBox", nil, scrollFrame)
			editBox:SetWidth(CONTROL_WIDTH - 24)
		else
			-- Full-width layout without label
			scrollFrame = CreateFrame("ScrollFrame", nil, row, "UIPanelScrollFrameTemplate")
			scrollFrame:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
			scrollFrame:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -4, 0)
			
			editBox = CreateFrame("EditBox", nil, scrollFrame)
			-- Set initial width (fallback before OnSizeChanged fires)
			local INITIAL_WIDTH = 400
			editBox:SetWidth(INITIAL_WIDTH)
			
			-- Update width when scrollFrame gets its actual size
			-- Subtract 24px for scrollbar width
			local SCROLLBAR_WIDTH = 24
			scrollFrame:SetScript("OnSizeChanged", function(self, width)
				if width and width > SCROLLBAR_WIDTH then
					editBox:SetWidth(width - SCROLLBAR_WIDTH)
				end
			end)
		end
		
		-- Common edit box setup
		editBox:SetMultiLine(true)
		editBox:SetFontObject(ChatFontNormal)
		editBox:SetAutoFocus(false)
		editBox:SetTextColor(1, 1, 1)
		
		-- Make it read-only by preventing text changes
		-- Keep EditBox enabled so users can select and copy text
		editBox:EnableMouse(true)
		editBox:EnableKeyboard(true)
		
		-- Store the current text to prevent modifications
		local currentText = ""
		local isUpdating = false  -- Prevent recursion
		
		-- Helper to revert text changes
		local function RevertText()
			if not isUpdating then
				isUpdating = true
				editBox:SetText(currentText)
				editBox:HighlightText(0, 0)
				isUpdating = false
			end
		end
		
		-- Block all text input to make it read-only
		editBox:SetScript("OnChar", function() RevertText() end)
		editBox:SetScript("OnTextChanged", function(self, userInput)
			if userInput and not isUpdating then
				-- User tried to type - revert to stored text
				RevertText()
			end
		end)
		editBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
		
		scrollFrame:SetScrollChild(editBox)
		
		local function Refresh()
			isUpdating = true
			local text = get()
			currentText = tostring(text or "")
			editBox:SetText(currentText)
			editBox:HighlightText(0, 0)
			editBox:SetCursorPosition(0)
			isUpdating = false
			
			self:_ApplyRowState(row, section, opts)
		end
		
		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- Character-equipment slot board for Gear Override.
-- luacheck: globals GameTooltip GetItemInfoInstant GetItemIcon
function Controls:AddEquipmentBoard(section, opts)
	opts = opts or {}
	local ICON = tonumber(opts.iconSize) or 36
	local GAP = 4
	local leftSlots = opts.leftSlots or {
		{ key = "Head", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Head" },
		{ key = "Neck", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Neck" },
		{ key = "Shoulder", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Shoulder" },
		{ key = "Back", texture = "Interface\\Icons\\INV_Misc_Cape_01" },
		{ key = "Chest", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Chest" },
		{ key = "Bracers", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Wrists" },
		{ key = "Weapon", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-MainHand" },
	}
	local rightSlots = opts.rightSlots or {
		{ key = "Hands", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Hands" },
		{ key = "Belt", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Waist" },
		{ key = "Pants", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Legs" },
		{ key = "Boots", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Feet" },
		{ key = "Ring1", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Finger" },
		{ key = "Ring2", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Finger" },
		{ key = "Trinket1", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Trinket" },
		{ key = "Trinket2", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-Trinket" },
		{ key = "OffHand", texture = "Interface\\PaperDoll\\UI-PaperDoll-Slot-SecondaryHand" },
	}
	local rows = math.max(#leftSlots, #rightSlots)
	local height = (ICON * rows) + (GAP * (rows - 1)) + 8
	return section:AddRow(height, function(row)
		local buttons = {}

		local function ItemIcon(cell)
			local link = cell and (cell.itemLink or cell.itemString)
			if not link then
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

		local function ShowTooltip(owner, cell)
			if not GameTooltip or not cell then
				return
			end
			GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
			local link = cell.itemLink or cell.itemString
			if link and GameTooltip.SetHyperlink then
				local ok = pcall(GameTooltip.SetHyperlink, GameTooltip, link)
				if ok then
					GameTooltip:Show()
					return
				end
			end
			if cell.state == "LEGACY_UNKNOWN" then
				GameTooltip:SetText("Consumed opportunity — item unknown")
				if GameTooltip.AddLine then
					GameTooltip:AddLine("An administrator may associate an awarded item later through Gear Override.", 1, 1, 1, true)
				end
			else
				GameTooltip:SetText(cell.state or "Empty")
			end
			GameTooltip:Show()
		end

		local function HideTooltip()
			if GameTooltip then
				GameTooltip:Hide()
			end
		end

		local function MakeSlot(parent, spec)
			if not spec.key then
				return
			end
			local btn = CreateFrame("Button", nil, parent)
			btn:SetSize(ICON, ICON)
			btn:SetAllPoints(parent)
			local bg = btn:CreateTexture(nil, "BACKGROUND")
			bg:SetAllPoints()
			bg:SetTexture(spec.texture)
			btn.bg = bg
			local icon = btn:CreateTexture(nil, "ARTWORK")
			icon:SetAllPoints()
			btn.icon = icon
			local glow = btn:CreateTexture(nil, "OVERLAY")
			glow:SetAllPoints()
			glow:SetColorTexture(0.85, 0.65, 0.15, 0.35)
			glow:Hide()
			btn.legacyGlow = glow
			local selected = btn:CreateTexture(nil, "OVERLAY")
			selected:SetAllPoints()
			selected:SetColorTexture(0.2, 0.55, 1.0, 0.28)
			selected:Hide()
			btn.selected = selected
			local clear = CreateFrame("Button", nil, btn)
			clear:SetSize(14, 14)
			clear:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 2, 2)
			if clear.SetNormalAtlas then
				pcall(clear.SetNormalAtlas, clear, "common-icon-redx")
			else
				local clearTex = clear:CreateTexture(nil, "ARTWORK")
				clearTex:SetAllPoints()
				clearTex:SetColorTexture(0.85, 0.15, 0.15, 0.95)
			end
			clear:Hide()
			btn.clear = clear
			btn.slotKey = spec.key
			buttons[#buttons + 1] = btn
			btn:SetScript("OnEnter", function(self)
				ShowTooltip(self, self.cell)
			end)
			btn:SetScript("OnLeave", HideTooltip)
			btn:SetScript("OnClick", function(self)
				if type(opts.onSlotClick) == "function" then
					opts.onSlotClick(self.slotKey, self.cell)
				end
			end)
			clear:SetScript("OnClick", function()
				if type(opts.onClear) == "function" then
					opts.onClear(btn.slotKey, btn.cell)
				end
			end)
			return btn
		end

		local leftCol = CreateFrame("Frame", nil, row)
		leftCol:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
		leftCol:SetSize(ICON, height)
		local rightCol = CreateFrame("Frame", nil, row)
		rightCol:SetPoint("TOPLEFT", leftCol, "TOPRIGHT", ICON + GAP * 4, 0)
		rightCol:SetSize(ICON, height)

		for i = 1, #leftSlots do
			local holder = CreateFrame("Frame", nil, leftCol)
			holder:SetSize(ICON, ICON)
			holder:SetPoint("TOPLEFT", leftCol, "TOPLEFT", 0, -((i - 1) * (ICON + GAP)))
			MakeSlot(holder, leftSlots[i])
		end
		for i = 1, #rightSlots do
			local holder = CreateFrame("Frame", nil, rightCol)
			holder:SetSize(ICON, ICON)
			holder:SetPoint("TOPLEFT", rightCol, "TOPLEFT", 0, -((i - 1) * (ICON + GAP)))
			MakeSlot(holder, rightSlots[i])
		end

		local function Refresh()
			local slots = {}
			if type(opts.getSlots) == "function" then
				local ok, result = pcall(opts.getSlots)
				if ok and type(result) == "table" then
					slots = result
				end
			end
			local selectedSlot
			if type(opts.getSelectedSlot) == "function" then
				selectedSlot = opts.getSelectedSlot()
			end
			for i = 1, #buttons do
				local btn = buttons[i]
				local cell = slots[btn.slotKey] or { state = "AVAILABLE" }
				btn.cell = cell
				local assigned = cell.state and cell.state ~= "AVAILABLE"
				local iconTex = assigned and ItemIcon(cell)
				if iconTex then
					btn.icon:SetTexture(iconTex)
					btn.icon:Show()
				else
					btn.icon:Hide()
				end
				if cell.state == "LEGACY_UNKNOWN" then
					btn.legacyGlow:Show()
				else
					btn.legacyGlow:Hide()
				end
				if selectedSlot == btn.slotKey then
					btn.selected:Show()
				else
					btn.selected:Hide()
				end
				if assigned and cell.assignmentId and cell.state ~= "LEGACY_UNKNOWN" then
					btn.clear:Show()
				else
					btn.clear:Hide()
				end
			end
			self:_ApplyRowState(row, section, opts)
		end

		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end

-- ---------------------------------------
-- Roster autocomplete (Settings-local typeahead; #402)
-- Filters an in-memory suggestion list — callers must not rescan the guild
-- roster inside getSuggestions on every keystroke.
-- ---------------------------------------
-- @param section table Section to add row into
-- @param opts table Options: label, get/set or unbound getText/setText,
--   getSuggestions(prefix)->[{value,label,text}], onResolved(item|nil),
--   maxSuggestions, maxDropdownHeight (default 220, clamped 80–250),
--   emptySuggestionsText, allowEmptyPrefix, width, visible/enabled
-- @return Frame The created row
function Controls:AddAutocomplete(section, opts)
	opts = opts or {}
	-- Cap raised to 64 so Assignments list-search can return more matches;
	-- the dropdown itself is height-capped and scrollable.
	local maxSuggestions = math.max(1, math.min(tonumber(opts.maxSuggestions) or 8, 64))
	local maxDropdownHeight = tonumber(opts.maxDropdownHeight) or 220
	if maxDropdownHeight < 80 then
		maxDropdownHeight = 80
	elseif maxDropdownHeight > 250 then
		maxDropdownHeight = 250
	end
	local allowEmptyPrefix = opts.allowEmptyPrefix and true or false
	local function Loc(key, default)
		if SF.LocaleText then
			return SF.LocaleText(key, default)
		end
		return default or key
	end
	local suggestionRowHeight = 20
	local dropPad = 4
	local scrollBarWidth = 18
	local scrollBarGap = 2
	local bound = false
	local get, set
	if opts.path or (type(opts.get) == "function" and type(opts.set) == "function") then
		bound = true
		get, set = ResolveGetSet(opts)
	end

	local function TrimmedPrefix(prefix)
		if type(prefix) ~= "string" then
			return ""
		end
		if strtrim then
			return strtrim(prefix)
		end
		return (prefix:match("^%s*(.-)%s*$")) or prefix
	end

	local function IsBlankPrefix(prefix)
		return TrimmedPrefix(prefix) == ""
	end

	return section:AddRow(26, function(row)
		local _, control = self:InitRow(row, opts)

		local edit = CreateFrame("EditBox", nil, control, "InputBoxTemplate")
		edit:SetAutoFocus(false)
		edit:SetSize(opts.width or CONTROL_WIDTH, 22)
		edit:SetPoint("LEFT", control, "LEFT", 0, 0)
		edit:SetTextColor(1, 1, 1)
		if edit.SetHighlightColor then
			edit:SetHighlightColor(0.25, 0.5, 1, 0.35)
		end
		if opts.maxLetters then
			edit:SetMaxLetters(opts.maxLetters)
		end
		if opts.hint and edit.Instructions then
			edit.Instructions:SetText(opts.hint)
		end

		local drop = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		if drop.SetFrameStrata then
			drop:SetFrameStrata("TOOLTIP")
		end
		if drop.SetClampedToScreen then
			drop:SetClampedToScreen(true)
		end
		drop:Hide()
		-- Fully opaque WHITE8X8 backing; dialog-box textures stay translucent.
		if OpaqueMenu.ApplyAutocompleteBackdrop then
			OpaqueMenu.ApplyAutocompleteBackdrop(drop)
		elseif drop.SetBackdrop then
			drop:SetBackdrop({
				bgFile = "Interface\\Buttons\\WHITE8X8",
				edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
				tile = true,
				tileSize = 8,
				edgeSize = 12,
				insets = { left = 3, right = 3, top = 3, bottom = 3 },
			})
			drop:SetBackdropColor(0, 0, 0, 1)
			drop:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
		end

		local scroll = CreateFrame("ScrollFrame", nil, drop, "UIPanelScrollFrameTemplate")
		scroll:SetPoint("TOPLEFT", drop, "TOPLEFT", dropPad, -dropPad)
		scroll:SetPoint("BOTTOMRIGHT", drop, "BOTTOMRIGHT", -dropPad, dropPad)

		local content = CreateFrame("Frame", nil, scroll)
		content:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
		content:SetHeight(1)
		scroll:SetScrollChild(content)

		local emptyLabel = content:CreateFontString(nil, "ARTWORK", "GameFontDisable")
		emptyLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 6, -4)
		emptyLabel:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, -4)
		emptyLabel:SetJustifyH("LEFT")
		emptyLabel:Hide()

		local suggestionButtons = {}
		local ignore = false
		local resolvedValue = nil
		local selectingSuggestion = false

		local function ResetSuggestionScroll()
			if scroll.SetVerticalScroll then
				scroll:SetVerticalScroll(0)
			end
			local sb = scroll.ScrollBar
			if sb and sb.SetValue then
				sb:SetValue(0)
			end
		end

		local function HideDrop()
			drop:Hide()
			ResetSuggestionScroll()
		end

		-- Clear the MouseDown selection guard. Used after a completed click and
		-- after a cancelled press (drag off / release without OnClick).
		local function ClearSelectingSuggestion(hideIfUnfocused)
			if not selectingSuggestion then
				if hideIfUnfocused and not (edit.HasFocus and edit:HasFocus()) then
					HideDrop()
				end
				return
			end
			selectingSuggestion = false
			if hideIfUnfocused and not (edit.HasFocus and edit:HasFocus()) then
				HideDrop()
			end
		end

		local function SetScrollBarShown(show)
			local sb = scroll.ScrollBar
			if not sb then
				return 0
			end
			if sb.SetShown then
				sb:SetShown(show)
			elseif show and sb.Show then
				sb:Show()
			elseif (not show) and sb.Hide then
				sb:Hide()
			end
			if not show then
				ResetSuggestionScroll()
				if sb.Disable then
					sb:Disable()
				end
				return 0
			end
			if sb.Enable then
				sb:Enable()
			end
			return sb.GetWidth and sb:GetWidth() or scrollBarWidth
		end

		local function NotifyResolved(item)
			resolvedValue = item and (item.value or item.id or item.guid) or nil
			if type(opts.onResolved) == "function" then
				opts.onResolved(item)
			end
		end

		local function SelectItem(item)
			if not item then
				return
			end
			-- Guard focus-loss hide so ClearFocus after click cannot race the
			-- selection (dropdown click steals edit focus on Retail).
			selectingSuggestion = true
			ignore = true
			local text = item.text or item.label or tostring(item.value or "")
			edit:SetText(text)
			if edit.SetCursorPosition then
				edit:SetCursorPosition(0)
			end
			ignore = false
			if bound then
				set(text)
			end
			NotifyResolved(item)
			HideDrop()
			edit:ClearFocus()
			selectingSuggestion = false
		end

		local function EnsureSuggestionButton(i)
			if suggestionButtons[i] then
				return suggestionButtons[i]
			end
			local btn = CreateFrame("Button", nil, content)
			btn:SetHeight(suggestionRowHeight)
			local fs = btn:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
			fs:SetPoint("LEFT", btn, "LEFT", 6, 0)
			fs:SetPoint("RIGHT", btn, "RIGHT", -6, 0)
			fs:SetJustifyH("LEFT")
			btn.Text = fs
			local hl = btn:CreateTexture(nil, "BACKGROUND")
			hl:SetAllPoints()
			hl:SetColorTexture(0.2, 0.55, 1.0, 0.25)
			hl:Hide()
			btn.Highlight = hl
			btn:SetScript("OnEnter", function()
				hl:Show()
			end)
			btn:SetScript("OnLeave", function()
				hl:Hide()
			end)
			-- MouseDown arms the focus-loss guard before EditBox blur runs.
			btn:SetScript("OnMouseDown", function()
				selectingSuggestion = true
			end)
			-- MouseUp always follows a press, even when the pointer is released
			-- outside the button (no OnClick). Defer so a successful OnClick /
			-- SelectItem can clear the guard first in the same release.
			btn:SetScript("OnMouseUp", function()
				local function afterRelease()
					ClearSelectingSuggestion(true)
				end
				if C_Timer and C_Timer.After then
					C_Timer.After(0, afterRelease)
				else
					afterRelease()
				end
			end)
			suggestionButtons[i] = btn
			return btn
		end

		local function LayoutDrop(contentHeight)
			local fieldWidth = edit:GetWidth() or CONTROL_WIDTH
			local innerHeight = math.max(suggestionRowHeight, contentHeight)
			local frameHeight = math.min(innerHeight + (dropPad * 2), maxDropdownHeight)
			local showScroll = (innerHeight + (dropPad * 2)) > maxDropdownHeight
			drop:SetWidth(fieldWidth)
			drop:SetHeight(frameHeight)
			drop:ClearAllPoints()
			drop:SetPoint("TOPLEFT", edit, "BOTTOMLEFT", 0, -2)
			drop:SetPoint("TOPRIGHT", edit, "BOTTOMRIGHT", 0, -2)

			local sbWidth = SetScrollBarShown(showScroll)
			local rightInset = dropPad
			if showScroll then
				rightInset = dropPad + sbWidth + scrollBarGap
				local sb = scroll.ScrollBar
				if sb then
					sb:ClearAllPoints()
					sb:SetPoint("TOPRIGHT", drop, "TOPRIGHT", -2, -(dropPad + 14))
					sb:SetPoint("BOTTOMRIGHT", drop, "BOTTOMRIGHT", -2, dropPad + 14)
					if sb.SetWidth then
						sb:SetWidth(scrollBarWidth)
					end
				end
			end
			scroll:ClearAllPoints()
			scroll:SetPoint("TOPLEFT", drop, "TOPLEFT", dropPad, -dropPad)
			scroll:SetPoint("BOTTOMRIGHT", drop, "BOTTOMRIGHT", -rightInset, dropPad)

			local contentWidth = math.max(1, fieldWidth - dropPad - rightInset)
			content:SetWidth(contentWidth)
			content:SetHeight(math.max(1, innerHeight))
		end

		local function ShowSuggestions(prefix)
			local getSuggestions = opts.getSuggestions
			if type(getSuggestions) ~= "function" then
				HideDrop()
				return
			end
			-- Default autocomplete UX: empty/whitespace focus does not open a
			-- full-roster popup. Opt in with allowEmptyPrefix (e.g. attribution).
			if IsBlankPrefix(prefix) and not allowEmptyPrefix then
				HideDrop()
				return
			end

			local items = getSuggestions(prefix) or {}
			local count = math.min(#items, maxSuggestions)
			emptyLabel:Hide()
			-- Always restart at the top when suggestion contents change so a
			-- scrolled large set cannot hide leading matches of the next query.
			ResetSuggestionScroll()

			if count == 0 then
				if IsBlankPrefix(prefix) then
					HideDrop()
					return
				end
				-- Nonempty query with no matches: compact empty state.
				for i = 1, #suggestionButtons do
					suggestionButtons[i]:Hide()
				end
				local emptyText = opts.emptySuggestionsText
				if type(emptyText) ~= "string" or emptyText == "" then
					emptyText = Loc("SETTINGS_AUTOCOMPLETE_NO_MATCHES", "No matches")
				end
				emptyLabel:SetText(emptyText)
				emptyLabel:Show()
				local emptyHeight = math.max(
					suggestionRowHeight,
					(emptyLabel.GetStringHeight and emptyLabel:GetStringHeight()) or suggestionRowHeight
				) + 8
				LayoutDrop(emptyHeight)
				drop:Show()
				return
			end

			local y = 0
			for i = 1, count do
				local item = items[i]
				local btn = EnsureSuggestionButton(i)
				btn:ClearAllPoints()
				btn:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
				btn:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, -y)
				btn.Text:SetText(item.label or item.text or tostring(item.value or ""))
				btn:SetScript("OnClick", function()
					SelectItem(item)
				end)
				btn:Show()
				y = y + suggestionRowHeight
			end
			for i = count + 1, #suggestionButtons do
				suggestionButtons[i]:Hide()
			end
			LayoutDrop(y)
			drop:Show()
		end

		edit:SetScript("OnTextChanged", function(selfEdit, userInput)
			if ignore or not userInput then
				return
			end
			-- Typing invalidates any prior resolved selection.
			NotifyResolved(nil)
			local text = selfEdit:GetText() or ""
			if bound then
				set(text)
			end
			if type(opts.onTextChanged) == "function" then
				opts.onTextChanged(text, selfEdit)
			end
			ShowSuggestions(text)
		end)

		edit:SetScript("OnEditFocusGained", function(selfEdit)
			ShowSuggestions(selfEdit:GetText() or "")
		end)

		edit:SetScript("OnEditFocusLost", function()
			-- Delay hide so suggestion clicks register. Keep an active
			-- MouseDown press protected until MouseUp/OnClick; cancelled
			-- releases clear via OnMouseUp → ClearSelectingSuggestion.
			if C_Timer and C_Timer.After then
				C_Timer.After(0.15, function()
					if selectingSuggestion then
						-- Press still held: do not clear or hide yet.
						return
					end
					if not edit:HasFocus() then
						HideDrop()
					end
				end)
			elseif not selectingSuggestion then
				HideDrop()
			end
			if bound then
				local text = edit:GetText() or ""
				set(text)
			end
		end)

		edit:SetScript("OnEnterPressed", function(selfEdit)
			HideDrop()
			selfEdit:ClearFocus()
			if type(opts.onEnterPressed) == "function" then
				opts.onEnterPressed(selfEdit:GetText() or "", selfEdit)
			end
		end)

		edit:SetScript("OnEscapePressed", function(selfEdit)
			HideDrop()
			selfEdit:ClearFocus()
		end)

		local function Refresh()
			local focused = edit.HasFocus and edit:HasFocus()
			local cursor = nil
			if focused and edit.GetCursorPosition then
				cursor = edit:GetCursorPosition()
			end
			local priorText = edit.GetText and (edit:GetText() or "") or ""
			local text = ""
			if bound then
				text = tostring(get() or "")
			elseif type(opts.getText) == "function" then
				text = tostring(opts.getText() or "")
			elseif type(opts.get) == "function" then
				text = tostring(opts.get() or "")
			end
			-- Preserve caret/focus during typing: avoid rewriting identical text
			-- and never force the cursor to the start while the box is focused.
			if not (focused and text == priorText) then
				ignore = true
				edit:SetText(text)
				if edit.SetCursorPosition then
					if focused and cursor ~= nil then
						local maxPos = #text
						if cursor > maxPos then
							cursor = maxPos
						end
						edit:SetCursorPosition(cursor)
					elseif not focused then
						edit:SetCursorPosition(0)
					end
				end
				ignore = false
			end
			local _, enabled = self:_ApplyRowState(row, section, opts, { edit })
			local c = enabled and 1 or 0.6
			edit:SetTextColor(c, c, c)
			-- Clear / external refresh with blank text must dismiss suggestions.
			if (not enabled) or (IsBlankPrefix(text) and not allowEmptyPrefix) then
				HideDrop()
			end
		end

		row.__sfAutocompleteEdit = edit
		row.__sfAutocompleteHide = HideDrop
		row.__sfAutocompleteDrop = drop
		row.__sfAutocompleteShow = ShowSuggestions
		row.__sfAutocompleteScroll = scroll
		row.__sfAutocompleteResetScroll = ResetSuggestionScroll
		Refresh()
		RegisterRefresh(section, Refresh)
	end)
end
