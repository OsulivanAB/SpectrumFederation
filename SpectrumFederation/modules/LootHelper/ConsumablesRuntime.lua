-- Event-driven Raid Consumables reminder, review, and guild bank deposit actions.
-- Accounting stays in the domain. This file only observes WoW and asks the domain to record it.
local _, SF = ...

SF.ConsumablesRuntime = SF.ConsumablesRuntime or {}
local Runtime = SF.ConsumablesRuntime

local MAX_DEPOSIT_PLACES = 6
local MAX_GUILD_BANK_SLOTS = 98
-- Compact Loot Helper scale (roster Equipment is 20; title icons are 18).
local BANNER_MOBILE_SIZE = 22
-- Mobile Banking is a 3s cast; bound pending navigation so a cancelled cast
-- cannot leak into a later manual Guild Bank visit.
local BANNER_BANK_NAV_TTL = 12

local function Loc(key, default)
    if SF.LocaleText then
        return SF.LocaleText(key, default)
    end
    return default or key
end

local function Debug(level, fmt, ...)
    if not SF.Debug then return end
    local fn = SF.Debug[level]
    if fn then
        fn(SF.Debug, "CONSUMABLES", fmt, ...)
    end
end

local function Warn(text)
    Debug("Warn", "%s", tostring(text))
    -- Live Guild Supplies deposit/reminder paths stay chat-free (#389), even when
    -- an unrelated Loot Helper profile is selected. Gate on the active accounting
    -- context (GS proxy / current guild), not merely GetActiveProfile().
    local GS = SF.GuildSupplies
    if GS and GS.IsLiveActiveForCurrentGuild and GS:IsLiveActiveForCurrentGuild() then
        return
    end
    local C = SF.Consumables
    local profile = (Runtime.AccountingProfile and Runtime:AccountingProfile())
        or (Runtime.Profile and Runtime:Profile())
        or nil
    if C and C.LegacyWritersAllowed and not C.LegacyWritersAllowed(profile) then
        return
    end
    if SF.PrintWarning then
        SF:PrintWarning(text)
    end
end

local function InCombat()
    return InCombatLockdown and InCombatLockdown()
end

local function TryRegister(frame, event)
    pcall(frame.RegisterEvent, frame, event)
end

function Runtime:Profile()
    if SF.GetActiveProfile then
        return SF:GetActiveProfile()
    end
    return nil
end

function Runtime:GuildSuppliesProxy()
    local GS = SF.GuildSupplies
    if not GS or not GS.IsLiveActiveForCurrentGuild or not GS:IsLiveActiveForCurrentGuild() then
        return nil
    end
    local record = select(1, GS:GetCurrentRecord())
    if not record or type(record.accounting) ~= "table" then
        return nil
    end
    local cfg = record.accounting._consumables
    if type(cfg) ~= "table" then
        return nil
    end
    return {
        _sfGuildSuppliesProxy = true,
        _profileId = "guildSupplies:" .. tostring(record.datasetId or "unknown"),
        _consumables = cfg,
        _consumableEvents = record.accounting._consumableEvents or {},
        _consumableEventArchive = record.accounting._consumableEventArchive or {},
    }
end

function Runtime:AccountingProfile()
    -- Guild Supplies live authority does not require a Loot Helper profile/session.
    local gsProxy = self:GuildSuppliesProxy()
    if gsProxy then
        return gsProxy
    end
    local active = self:Profile()
    local sync = SF.LootHelperSync
    local state = sync and sync.state
    if not (state and state.active and type(state.profileId) == "string" and state.profileId ~= "") then
        return active
    end
    local sessionProfile = self:ProfileById(state.profileId)
    if not sessionProfile then
        local activeId = nil
        if type(active) == "table" then
            if active.GetProfileId then
                activeId = active:GetProfileId()
            else
                activeId = active._profileId
            end
        end
        if activeId == state.profileId then
            return active
        end
        return nil
    end
    local activeId = nil
    if type(active) == "table" then
        if active.GetProfileId then
            activeId = active:GetProfileId()
        else
            activeId = active._profileId
        end
    end
    return sessionProfile
end

function Runtime:ProfileById(profileId)
    if type(profileId) ~= "string" or profileId == "" then return nil end
    local db = SF.lootHelperDB
    if type(db) == "table" and type(db.profiles) == "table" and db.profiles[profileId] then
        return db.profiles[profileId]
    end
    local sync = SF.LootHelperSync
    if sync and sync.FindLocalProfileById then
        return sync:FindLocalProfileById(profileId)
    end
    return nil
end

function Runtime:SelfId()
    if SF.NameUtil and SF.NameUtil.GetSelfId then
        return SF.NameUtil.GetSelfId()
    end
    return nil
end

function Runtime:RemindersEnabled()
    local store = SF.SettingsStore
    if store and store.Get then
        local value = store:Get("lootHelper.showRaidSupplyReminders")
        if value == nil then return true end
        return value and true or false
    end
    return true
end

-- Production Loot Helper UI owns the frame and reminder API on the Window child
-- (`SF.LootHelperWindow.Window`), not on the parent namespace table.
function Runtime:LootHelperWindow()
    local lh = SF.LootHelperWindow
    return lh and lh.Window or nil
end

function Runtime:WindowShown()
    local window = self:LootHelperWindow()
    local frame = window and window._frame
    if not (frame and frame.IsShown and frame:IsShown()) then
        return false
    end
    -- Minimized keeps the outer frame shown while hiding Content; treat that as not shown.
    if window.IsMinimized and window:IsMinimized() then
        return false
    end
    return true
end

function Runtime:ItemName(itemId)
    if C_Item and C_Item.GetItemInfo then
        local name = C_Item.GetItemInfo(itemId)
        if type(name) == "string" and name ~= "" then
            return name
        end
    end
    if GetItemInfo then
        local name = GetItemInfo(itemId)
        if type(name) == "string" and name ~= "" then
            return name
        end
    end
    return "item " .. tostring(itemId)
end

function Runtime:BindType(itemId)
    if C_Item and C_Item.GetItemInfo then
        local bindType = select(14, C_Item.GetItemInfo(itemId))
        if bindType ~= nil then
            return tonumber(bindType)
        end
    end
    if GetItemInfo then
        return tonumber(select(14, GetItemInfo(itemId)))
    end
    return nil
end

-- Configuration admission for Add Item: item-template BindType only.
-- Instance binding (soulbound stacks / BoE that later bound) is enforced at
-- deposit time by PlaceNextDeposit, which skips each bound source stack.
function Runtime:Transferable(itemId)
    self.pendingItemLoads = self.pendingItemLoads or {}
    local C = SF.Consumables
    itemId = C and C.ItemIdFromText and C.ItemIdFromText(itemId) or tonumber(itemId)
    if not itemId then
        return false, "Enter an item ID or item link."
    end
    local bindType = self:BindType(itemId)
    if bindType == nil then
        if C_Item and C_Item.RequestLoadItemDataByID and not self.pendingItemLoads[itemId] then
            self.pendingItemLoads[itemId] = true
            C_Item.RequestLoadItemDataByID(itemId)
        end
        return nil, "Item data is not ready. Try again."
    end
    local Routing = SF.ConsumablesRouting
    local transferable = Routing and Routing.TransferableBindType and Routing.TransferableBindType(bindType)
    if transferable == nil then
        transferable = not (bindType == 1 or bindType == 4 or bindType == 7 or bindType == 8 or bindType == 9)
    end
    if not transferable then
        return false, "That item is not transferable."
    end
    return true
end

function Runtime:CurrentGuild()
    local clubId = nil
    if C_Club and C_Club.GetGuildClubId then
        clubId = C_Club.GetGuildClubId()
    end
    if clubId == nil or clubId == 0 or clubId == "0" or clubId == "" then
        return nil, nil, "Could not read a stable guild id."
    end
    local name, realm = nil, nil
    if GetGuildInfo then
        local guildName, _, _, guildRealm = GetGuildInfo("player")
        name, realm = guildName, guildRealm
    end
    return {
        guid = tostring(clubId),
        name = type(name) == "string" and name or "",
        realm = type(realm) == "string" and realm or "",
    }
end

function Runtime:ScanBags()
    self.bagCounts = {}
    self.bagStacks = {}
    local container = C_Container
    local Routing = SF.ConsumablesRouting
    if not container or not container.GetContainerNumSlots or not container.GetContainerItemInfo then
        return
    end
    for bag = 0, 5 do
        if not Routing or Routing.IsCarriedBag(bag) then
            local slots = container.GetContainerNumSlots(bag) or 0
            for slot = 1, slots do
                local info = container.GetContainerItemInfo(bag, slot)
                local itemId = type(info) == "table" and tonumber(info.itemID) or nil
                local count = type(info) == "table" and tonumber(info.stackCount) or nil
                if itemId and count and count > 0 then
                    self.bagCounts[itemId] = (self.bagCounts[itemId] or 0) + count
                    local stacks = self.bagStacks[itemId]
                    if not stacks then
                        stacks = {}
                        self.bagStacks[itemId] = stacks
                    end
                    stacks[#stacks + 1] = { bag = bag, slot = slot, count = count }
                end
            end
        end
    end
end

function Runtime:ProfileOperationPending(profileId)
    if type(profileId) ~= "string" or profileId == "" then return false end
    if type(self.depositIntent) == "table" and self.depositIntent.profileId == profileId then
        return true
    end
    if type(self.depositWork) == "table" and self.depositWork.profileId == profileId then
        return true
    end
    return false
end

function Runtime:DeferProfileDelete(profile)
    if type(profile) ~= "table" then return false end
    local profileId = profile.GetProfileId and profile:GetProfileId() or profile._profileId
    if not self:ProfileOperationPending(profileId) then return false end
    profile._sfConsumablesDeleteAfter = true
    return true
end

function Runtime:CompleteDeferredProfileDeletes()
    local db = SF.lootHelperDB
    if type(db) ~= "table" or type(db.profiles) ~= "table" then return end
    if type(SF.DeleteLootHelperProfile) ~= "function" then return end
    local pending = {}
    for id, profile in pairs(db.profiles) do
        if type(profile) == "table" and profile._sfConsumablesDeleteAfter and not self:ProfileOperationPending(id) then
            pending[#pending + 1] = id
        end
    end
    for i = 1, #pending do
        local id = pending[i]
        local profile = db.profiles[id]
        if type(profile) == "table" then
            profile._sfConsumablesDeleteAfter = nil
        end
        SF:DeleteLootHelperProfile(id)
    end
end

local MOBILE_BANKING_SPELL_ID = 83958

-- Mobile Banking is a guild perk. Prefer "does the player know this spell"
-- (`C_SpellBook.IsSpellKnown` / `IsPlayerSpell`) over "is it listed in the
-- spellbook UI" (`IsSpellInSpellBook`), which can return false for perks the
-- player can still cast.
function Runtime:MobileSpellKnown()
    local spellBank = Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
    if C_SpellBook and C_SpellBook.IsSpellKnown and spellBank ~= nil then
        return C_SpellBook.IsSpellKnown(MOBILE_BANKING_SPELL_ID, spellBank) and true or false
    end
    if type(IsPlayerSpell) == "function" then
        return IsPlayerSpell(MOBILE_BANKING_SPELL_ID) and true or false
    end
    if C_SpellBook and C_SpellBook.IsSpellInSpellBook and spellBank ~= nil then
        return C_SpellBook.IsSpellInSpellBook(MOBILE_BANKING_SPELL_ID, spellBank) and true or false
    end
    if type(IsSpellKnown) == "function" then
        return IsSpellKnown(MOBILE_BANKING_SPELL_ID) and true or false
    end
    return nil
end

function Runtime:MobileSpell()
    local known = self:MobileSpellKnown()
    if known == false then return nil end
    if C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(MOBILE_BANKING_SPELL_ID)
        if type(info) == "table" and type(info.name) == "string" and info.name ~= "" then
            return info.name
        end
        if not info then return nil end
    end
    if GetSpellInfo then
        local spellName = GetSpellInfo(MOBILE_BANKING_SPELL_ID)
        if type(spellName) == "string" and spellName ~= "" then
            return spellName
        end
        if type(spellName) == "table" and type(spellName.name) == "string" and spellName.name ~= "" then
            return spellName.name
        end
    end
    return nil
end

function Runtime:MobileOnCooldown(spell)
    if not spell or not C_Spell or not C_Spell.GetSpellCooldown then return false end
    local first, second = C_Spell.GetSpellCooldown(spell)
    if type(first) == "table" then
        -- Prefer NeverSecret isActive under SecretWhenCooldownsRestricted.
        if first.isActive ~= nil then
            return first.isActive and true or false
        end
        local duration = tonumber(first.duration)
        return duration ~= nil and duration > 0
    end
    local duration = tonumber(second)
    return duration ~= nil and duration > 0
end

-- Remaining cooldown seconds when start/duration are safely readable.
-- Returns nil when values are unavailable or secret-restricted.
function Runtime:MobileCooldownRemaining(spell)
    if not spell or not C_Spell or not C_Spell.GetSpellCooldown then return nil end
    local first, second = C_Spell.GetSpellCooldown(spell)
    local startTime, duration, modRate
    if type(first) == "table" then
        if first.isActive == false then return 0 end
        startTime = tonumber(first.startTime)
        duration = tonumber(first.duration)
        modRate = tonumber(first.modRate) or 1
    else
        startTime = tonumber(first)
        duration = tonumber(second)
        modRate = 1
    end
    if not startTime or not duration or duration <= 0 then return nil end
    if modRate <= 0 then modRate = 1 end
    local now = (GetTime and GetTime()) or 0
    local remaining = (startTime + duration - now) / modRate
    if remaining < 0 then remaining = 0 end
    return remaining
end

function Runtime:CancelMobileCooldownWatch()
    if self.mobileCooldownTimer then
        if self.mobileCooldownTimer.Cancel then
            self.mobileCooldownTimer:Cancel()
        end
        self.mobileCooldownTimer = nil
    end
    self.mobileCooldownWatchGen = (self.mobileCooldownWatchGen or 0) + 1
end

function Runtime:ScheduleMobileCooldownWatch(spell)
    self:CancelMobileCooldownWatch()
    if not spell or not self:MobileOnCooldown(spell) then return end
    local remaining = self:MobileCooldownRemaining(spell)
    if remaining == nil or remaining <= 0 then return end
    -- Mobile Banking is a 1-hour cooldown; bound runaway values.
    if remaining > 3700 then remaining = 3700 end
    if not (C_Timer and C_Timer.NewTimer) then return end
    local gen = self.mobileCooldownWatchGen or 0
    self.mobileCooldownTimer = C_Timer.NewTimer(remaining + 0.05, function()
        if (self.mobileCooldownWatchGen or 0) ~= gen then return end
        self.mobileCooldownTimer = nil
        if InCombat() then
            self.reviewRefreshPending = true
            return
        end
        self:RefreshReminder()
    end)
end

function Runtime:UpdateMobileCooldownWatch(collected)
    local access = collected and collected.access
    local spell = self:MobileSpell()
    local need = spell
        and access
        and access.reason == "cooldown"
        and self:RemindersEnabled()
        and self:WindowShown()
        and collected.profile
        and self:CarriedRequestedCount(collected.profile) > 0
    if not need then
        self:CancelMobileCooldownWatch()
        return
    end
    self:ScheduleMobileCooldownWatch(spell)
end

function Runtime:MobileSpellIcon()
    if C_Spell and C_Spell.GetSpellTexture then
        local texture = C_Spell.GetSpellTexture(MOBILE_BANKING_SPELL_ID)
        if texture then return texture end
    end
    if type(GetSpellTexture) == "function" then
        local texture = GetSpellTexture(MOBILE_BANKING_SPELL_ID)
        if texture then return texture end
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

function Runtime:MobileCooldownTiming(spell)
    if not spell or not C_Spell or not C_Spell.GetSpellCooldown then return nil, nil end
    local first, second = C_Spell.GetSpellCooldown(spell)
    if type(first) == "table" then
        if first.isActive == false then return 0, 0 end
        local startTime = tonumber(first.startTime)
        local duration = tonumber(first.duration)
        if startTime and duration then return startTime, duration end
        return nil, nil
    end
    local startTime = tonumber(first)
    local duration = tonumber(second)
    if startTime and duration then return startTime, duration end
    return nil, nil
end

function Runtime:BankIsOpen()
    if GuildBankFrame and GuildBankFrame.IsShown and GuildBankFrame:IsShown() then
        return true
    end
    if C_PlayerInteractionManager and C_PlayerInteractionManager.IsInteractingWithNpcOfType and Enum and Enum.PlayerInteractionType then
        return C_PlayerInteractionManager.IsInteractingWithNpcOfType(Enum.PlayerInteractionType.GuildBanker) and true or false
    end
    return false
end

function Runtime:GuildBankSlotCount(tab)
    -- Retail guild-bank tabs are fixed-size; Blizzard UI iterates a constant.
    -- Prefer a live API when a shim/test provides one, otherwise use the cap.
    local slots = MAX_GUILD_BANK_SLOTS
    if type(GetGuildBankNumSlots) == "function" then
        local live = tonumber(GetGuildBankNumSlots(tab))
        if live and live > 0 then
            slots = live
        end
    end
    if slots > MAX_GUILD_BANK_SLOTS then slots = MAX_GUILD_BANK_SLOTS end
    if slots < 0 then slots = 0 end
    return slots
end

function Runtime:TabItemCounts(tab)
    local counts = {}
    if not tab or not GetGuildBankItemLink then return counts end
    local slots = self:GuildBankSlotCount(tab)
    local C = SF.Consumables
    for slot = 1, slots do
        local link = GetGuildBankItemLink(tab, slot)
        local itemId = C and C.ItemIdFromText and C.ItemIdFromText(link) or nil
        if itemId then
            local count = 1
            if GetGuildBankItemInfo then
                local _, stack = GetGuildBankItemInfo(tab, slot)
                count = tonumber(stack) or 1
            end
            counts[itemId] = (counts[itemId] or 0) + count
        end
    end
    return counts
end

function Runtime:SlotItemCount(tab, slot, itemId)
    tab = tonumber(tab)
    slot = tonumber(slot)
    itemId = tonumber(itemId)
    if not tab or not slot or not itemId or not GetGuildBankItemLink then return 0 end
    local link = GetGuildBankItemLink(tab, slot)
    local C = SF.Consumables
    local slotItem = link and C and C.ItemIdFromText and C.ItemIdFromText(link) or nil
    if slotItem ~= itemId then return 0 end
    if not GetGuildBankItemInfo then return 1 end
    local _, stack = GetGuildBankItemInfo(tab, slot)
    return tonumber(stack) or 1
end

function Runtime:ItemStackLimit(itemId)
    itemId = tonumber(itemId)
    if not itemId then return nil end
    if C_Item and type(C_Item.GetItemMaxStackSizeByID) == "function" then
        local maxStack = tonumber(C_Item.GetItemMaxStackSizeByID(itemId))
        if maxStack and maxStack > 1 then
            return math.floor(maxStack)
        end
    end
    if type(GetItemInfo) ~= "function" then return nil end
    local first, _, _, _, _, _, _, stack = GetItemInfo(itemId)
    if type(first) == "table" then
        stack = first.stackCount
    end
    stack = tonumber(stack)
    if stack and stack > 1 then
        return math.floor(stack)
    end
    return nil
end

function Runtime:DepositTargets(tab, itemId, limit)
    local targets = {}
    tab = tonumber(tab)
    itemId = tonumber(itemId)
    limit = tonumber(limit) or MAX_DEPOSIT_PLACES
    if limit < 1 then limit = 1 end
    if limit > MAX_DEPOSIT_PLACES then limit = MAX_DEPOSIT_PLACES end
    if not tab or not itemId or not GetGuildBankItemLink then
        return targets
    end
    local C = SF.Consumables
    local maxStack = self:ItemStackLimit(itemId)
    local slotCount = self:GuildBankSlotCount(tab)
    if maxStack then
        for slot = 1, slotCount do
            if #targets >= limit then break end
            local link = GetGuildBankItemLink(tab, slot)
            local slotItem = link and C and C.ItemIdFromText and C.ItemIdFromText(link) or nil
            if slotItem == itemId and GetGuildBankItemInfo then
                local _, count = GetGuildBankItemInfo(tab, slot)
                count = tonumber(count) or 0
                local room = maxStack - count
                if room > 0 then
                    targets[#targets + 1] = { slot = slot, room = room }
                end
            end
        end
    end
    for slot = 1, slotCount do
        if #targets >= limit then break end
        if not GetGuildBankItemLink(tab, slot) then
            targets[#targets + 1] = { slot = slot, room = maxStack }
        end
    end
    return targets
end

function Runtime:FreeSlots(tab)
    if not tab or not GetGuildBankItemLink then return 0 end
    local slots = self:GuildBankSlotCount(tab)
    local free = 0
    for slot = 1, slots do
        if not GetGuildBankItemLink(tab, slot) then
            free = free + 1
        end
    end
    return free
end

function Runtime:FirstEmptySlot(tab)
    if not tab or not GetGuildBankItemLink then return nil end
    local slots = self:GuildBankSlotCount(tab)
    for slot = 1, slots do
        if not GetGuildBankItemLink(tab, slot) then
            return slot
        end
    end
    return nil
end

function Runtime:ConfiguredBankTabReady(cfg)
    local tab = cfg and tonumber(cfg.bankTab) or nil
    if not tab then return false, nil end
    if type(GetCurrentGuildBankTab) ~= "function" then
        return true, tab
    end
    local current = tonumber(GetCurrentGuildBankTab())
    if current ~= tab then
        return false, current
    end
    return true, current
end

function Runtime:BankAccess(profile)
    local C = SF.Consumables
    local Routing = SF.ConsumablesRouting
    local cfg = C.Ensure(profile)
    local guild = self:CurrentGuild()
    local same = guild and cfg.guild and guild.guid == cfg.guild.guid
    local bankOpen = self:BankIsOpen()
    local canDeposit = false
    local freeSlots = 0
    local tabReady = false
    if bankOpen and cfg.bankTab then
        tabReady = self:ConfiguredBankTabReady(cfg)
    end
    if bankOpen and tabReady and cfg.bankTab and GetGuildBankTabInfo then
        local _, _, _, deposit = GetGuildBankTabInfo(cfg.bankTab)
        canDeposit = deposit and true or false
        freeSlots = self:FreeSlots(cfg.bankTab)
    end
    local mergeRoom = false
    if bankOpen and tabReady and cfg.bankTab and freeSlots <= 0 and type(self.bagCounts) == "table"
        and GetGuildBankItemLink then
        local carried = {}
        local carriedCount = 0
        local ids = C.RequestedItemIds(profile)
        for i = 1, #ids do
            if carriedCount >= C.MAX_REQUESTED_ITEMS then break end
            local itemId = ids[i]
            if (tonumber(self.bagCounts[itemId]) or 0) > 0 then
                carried[itemId] = true
                carriedCount = carriedCount + 1
            end
        end
        if carriedCount > 0 then
            local slotCount = self:GuildBankSlotCount(cfg.bankTab)
            for slot = 1, slotCount do
                local link = GetGuildBankItemLink(cfg.bankTab, slot)
                local slotItem = link and C.ItemIdFromText and C.ItemIdFromText(link) or nil
                if slotItem and carried[slotItem] and GetGuildBankItemInfo then
                    local maxStack = self:ItemStackLimit(slotItem)
                    if maxStack then
                        local _, count = GetGuildBankItemInfo(cfg.bankTab, slot)
                        if maxStack - (tonumber(count) or 0) > 0 then
                            mergeRoom = true
                            break
                        end
                    end
                end
            end
        end
    end
    local spell = self:MobileSpell()
    return Routing.GuildBankAccess({
        configured = cfg.guild ~= nil and cfg.bankTab ~= nil,
        sameGuild = same and true or false,
        bankOpen = bankOpen,
        wrongTab = bankOpen and cfg.bankTab ~= nil and not tabReady or false,
        canDeposit = canDeposit,
        freeSlots = freeSlots,
        mergeRoom = mergeRoom,
        mobileKnown = spell ~= nil,
        mobileCooldown = spell ~= nil and self:MobileOnCooldown(spell) or false,
    })
end

function Runtime:Collect()
    local C = SF.Consumables
    local Routing = SF.ConsumablesRouting
    local profile = self:AccountingProfile()
    if not C or not Routing or not profile then return nil end
    local ids = C.RequestedItemIds(profile)
    -- Bag contents only matter for requested items, or to verify a deposit that
    -- is still in flight. Cooldown, roster and bag events land here often.
    if #ids > 0 or self.depositWork or self.depositIntent then
        self:ScanBags()
    else
        self.bagCounts, self.bagStacks = {}, {}
    end
    local access = self:BankAccess(profile)
    local usable = Routing.GuildBankUsable(access)
    local carried = {}
    local Workflow = SF.ConsumablesWorkflow
    self.qtyOverrides = self.qtyOverrides or {}
    for i = 1, #ids do
        local itemId = ids[i]
        local have = self.bagCounts[itemId] or 0
        if have > 0 then
            carried[#carried + 1] = {
                itemId = itemId,
                available = have,
                quantity = have,
                name = self:ItemName(itemId),
            }
        end
    end
    local plan = C.BuildDonationPlan(profile, carried, {
        guildBankUsable = usable,
    })
    -- Visit-scoped manual overrides adjust the deposit quantity without a
    -- goal-based hard cap. Completed finite goals drop their override and stay
    -- non-depositable.
    for i = 1, #(plan.lines or {}) do
        local line = plan.lines[i]
        if line.goalComplete then
            if self.qtyOverrides[line.itemId] ~= nil then
                self.qtyOverrides[line.itemId] = nil
            end
            line.quantity = 0
        else
            local edited = self.qtyOverrides[line.itemId]
            if edited and Workflow and Workflow.ClampDonationQuantity then
                line.quantity = Workflow.ClampDonationQuantity(edited, line.available or 0)
            end
        end
    end
    return {
        profile = profile,
        access = access,
        usable = usable,
        plan = plan,
    }
end

function Runtime:CarriedRequestedCount(profile)
    local C = SF.Consumables
    if not C or not profile or type(self.bagCounts) ~= "table" then return 0 end
    local ids = C.RequestedItemIds(profile)
    local total = 0
    for i = 1, #ids do
        total = total + (tonumber(self.bagCounts[ids[i]]) or 0)
    end
    return total
end

function Runtime:ReminderState()
    local reviewShown = self.review and self.review.IsShown and self.review:IsShown()
    if not self:WindowShown() and not reviewShown then
        self:LogReminderDecision(nil, false, "window_hidden")
        return false
    end
    local Routing = SF.ConsumablesRouting
    local collected = self:Collect()
    if not collected then
        self:LogReminderDecision(nil, false, "no_profile")
        return false
    end
    local carriedCount = self:CarriedRequestedCount(collected.profile)
    local carries = carriedCount > 0
    local path = Routing.HasReminderPath(collected.access)
    local visible = Routing.ReminderVisible({
        remindersEnabled = self:RemindersEnabled(),
        windowAllowed = self:WindowShown(),
        carriesRequested = carries,
        hasReminderPath = path,
    })
    self:LogReminderDecision(collected, visible, nil, carriedCount)
    return visible, collected
end

function Runtime:LogReminderDecision(collected, visible, earlyReason, carriedCount)
    local access = collected and collected.access or nil
    local profile = collected and collected.profile or nil
    local profileId = nil
    if type(profile) == "table" then
        if profile.GetProfileId then
            profileId = profile:GetProfileId()
        else
            profileId = profile._profileId
        end
    end
    local cfg = profile and SF.Consumables and SF.Consumables.Ensure and SF.Consumables.Ensure(profile) or nil
    local spell = self:MobileSpell()
    local fingerprint = table.concat({
        tostring(profileId or ""),
        tostring(self:RemindersEnabled()),
        tostring(self:WindowShown()),
        tostring(carriedCount or 0),
        tostring(cfg and cfg.guild and cfg.guild.guid or ""),
        tostring(cfg and cfg.bankTab or ""),
        tostring(access and access.action or ""),
        tostring(access and access.reason or ""),
        tostring(access and access.enabled or false),
        tostring(spell ~= nil),
        tostring(spell ~= nil and self:MobileOnCooldown(spell) or false),
        tostring(visible and true or false),
        tostring(earlyReason or ""),
    }, "|")
    if fingerprint == self._reminderDebugFingerprint then
        return
    end
    self._reminderDebugFingerprint = fingerprint
    Debug("Info",
        "reminder decision profile=%s enabled=%s window=%s carried=%s guildTab=%s access=%s/%s mobile=%s cooldown=%s visible=%s%s",
        tostring(profileId or ""),
        tostring(self:RemindersEnabled()),
        tostring(self:WindowShown()),
        tostring(carriedCount or 0),
        tostring(cfg and cfg.bankTab or ""),
        tostring(access and access.action or "none"),
        tostring(access and (access.reason or (access.enabled and "ok" or "disabled")) or earlyReason or "n/a"),
        tostring(spell ~= nil),
        tostring(spell ~= nil and self:MobileOnCooldown(spell) or false),
        tostring(visible and true or false),
        earlyReason and (" early=" .. earlyReason) or "")
end

function Runtime:RefreshReminder()
    self:WatchWindow()
    local visible, collected = self:ReminderState()
    self.reminderShown = visible and true or false
    self.lastAccess = collected and collected.access or nil
    local access = self.lastAccess
    local spell = self:MobileSpell()
    local mobileState = nil
    if visible and spell and access and (access.action == "mobile" or access.action == "cooldown") then
        local onCooldown = access.action == "cooldown" or self:MobileOnCooldown(spell)
        local startTime, duration = nil, nil
        if onCooldown then
            startTime, duration = self:MobileCooldownTiming(spell)
        end
        mobileState = {
            visible = true,
            spell = spell,
            spellId = MOBILE_BANKING_SPELL_ID,
            onCooldown = onCooldown and true or false,
            cooldownStart = startTime,
            cooldownDuration = duration,
        }
    end
    local window = self:LootHelperWindow()
    if window and window.SetSupplyReminder then
        window:SetSupplyReminder(visible, mobileState)
    end
    self:SyncBannerMobileButton(mobileState)
    self:UpdateMobileCooldownWatch(collected)
end

function Runtime:WatchWindow()
    local window = self:LootHelperWindow()
    local frame = window and window._frame
    if not frame or frame.__sfConsumablesHook then return end
    frame.__sfConsumablesHook = true
    frame:HookScript("OnShow", function()
        self:RefreshReminder()
    end)
    frame:HookScript("OnHide", function()
        self.reminderShown = false
        self:CancelMobileCooldownWatch()
        self:SyncBannerMobileButton(nil)
    end)
    frame:HookScript("OnSizeChanged", function()
        if InCombat() then
            self.bannerMobilePending = true
            return
        end
        if self.bannerMobileHolder and self.bannerMobileHolder.IsShown and self.bannerMobileHolder:IsShown() then
            self:PlaceBannerMobileHolder()
        end
    end)
    local title = frame.Title
    if title and title.HookScript then
        title:HookScript("OnDragStop", function()
            if InCombat() then
                self.bannerMobilePending = true
                return
            end
            self:PlaceBannerMobileHolder()
        end)
    end
end

function Runtime:BannerMobileAnchor()
    local window = self:LootHelperWindow()
    local reminder = window and window._frame and window._frame.Content and window._frame.Content.SupplyReminder
    return reminder and reminder.MobileAnchor or nil
end

function Runtime:PlaceBannerMobileHolder()
    local holder = self.bannerMobileHolder
    local anchor = self:BannerMobileAnchor()
    if not holder or not anchor or InCombat() then return end
    local left = anchor.GetLeft and anchor:GetLeft()
    local bottom = anchor.GetBottom and anchor:GetBottom()
    if not left or not bottom then return end
    if holder.ClearAllPoints then holder:ClearAllPoints() end
    -- Screen coordinates only. Anchoring to the Loot Helper window would protect it in combat.
    holder:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
end

function Runtime:CancelBannerBankNavigation(reason)
    if self.bannerBankNavTimer then
        if self.bannerBankNavTimer.Cancel then
            self.bannerBankNavTimer:Cancel()
        end
        self.bannerBankNavTimer = nil
    end
    self.bannerBankNavGen = (self.bannerBankNavGen or 0) + 1
    if self.bannerBankNav then
        Debug("Info", "banner bank navigation cleared reason=%s", tostring(reason or "cancel"))
    end
    self.bannerBankNav = nil
end

function Runtime:BannerBankNavigationIdentity(profile)
    local C = SF.Consumables
    if not C or not profile then return nil end
    local cfg = C.Ensure(profile)
    if not (cfg and cfg.guild and cfg.guild.guid and cfg.bankTab) then return nil end
    local profileId = nil
    if profile.GetProfileId then
        profileId = profile:GetProfileId()
    else
        profileId = profile._profileId
    end
    if type(profileId) ~= "string" or profileId == "" then return nil end
    return {
        profileId = profileId,
        guildGuid = tostring(cfg.guild.guid),
        bankTab = tonumber(cfg.bankTab),
        configSeq = tonumber(cfg.configSeq) or 0,
    }
end

function Runtime:BeginBannerBankNavigation()
    local profile = self:AccountingProfile()
    local identity = self:BannerBankNavigationIdentity(profile)
    if not identity then
        self:CancelBannerBankNavigation("no_identity")
        return
    end
    self:CancelBannerBankNavigation("replace")
    local gen = self.bannerBankNavGen or 0
    self.bannerBankNav = identity
    Debug("Info",
        "banner bank navigation pending profile=%s guild=%s tab=%s configSeq=%s",
        tostring(identity.profileId),
        tostring(identity.guildGuid),
        tostring(identity.bankTab),
        tostring(identity.configSeq))
    if C_Timer and C_Timer.NewTimer then
        self.bannerBankNavTimer = C_Timer.NewTimer(BANNER_BANK_NAV_TTL, function()
            if (self.bannerBankNavGen or 0) ~= gen then return end
            self.bannerBankNavTimer = nil
            self:CancelBannerBankNavigation("expired")
        end)
    end
end

function Runtime:ConfiguredTabViewable(tab)
    tab = tonumber(tab)
    if not tab or type(GetGuildBankTabInfo) ~= "function" then return false end
    local name, _, isViewable = GetGuildBankTabInfo(tab)
    if type(name) ~= "string" or name == "" then return false end
    if isViewable == false then return false end
    return true
end

function Runtime:SelectConfiguredBankTab(tab)
    tab = tonumber(tab)
    if not tab or type(SetCurrentGuildBankTab) ~= "function" then return false end
    if not self:ConfiguredTabViewable(tab) then return false end
    SetCurrentGuildBankTab(tab)
    if type(QueryGuildBankTab) == "function" then
        QueryGuildBankTab(tab)
    end
    if type(GuildBankFrame_UpdateTabs) == "function" then
        pcall(GuildBankFrame_UpdateTabs)
    end
    if type(GuildBankFrame_Update) == "function" then
        pcall(GuildBankFrame_Update)
    end
    return true
end

-- Consume a banner-initiated navigation intent once for this Guild Bank opening.
-- Returns true only when the configured tab was selected. Always clears pending
-- state so duplicate open events and later manual visits cannot reuse it.
function Runtime:ConsumeBannerBankNavigation()
    local pending = self.bannerBankNav
    if not pending then return false end
    self:CancelBannerBankNavigation("consume")
    local profile = self:AccountingProfile()
    local identity = self:BannerBankNavigationIdentity(profile)
    if not identity then
        Debug("Warn", "banner bank navigation aborted: configuration no longer valid")
        return false
    end
    if identity.profileId ~= pending.profileId
        or identity.guildGuid ~= pending.guildGuid
        or identity.bankTab ~= pending.bankTab
        or identity.configSeq ~= pending.configSeq then
        Debug("Warn", "banner bank navigation aborted: destination identity changed")
        return false
    end
    local guild = self:CurrentGuild()
    if not (guild and guild.guid and guild.guid == pending.guildGuid) then
        Debug("Warn", "banner bank navigation aborted: guild mismatch")
        return false
    end
    if not self:SelectConfiguredBankTab(pending.bankTab) then
        Debug("Warn", "banner bank navigation aborted: tab %s not selectable", tostring(pending.bankTab))
        return false
    end
    Debug("Info", "banner bank navigation selected tab=%s", tostring(pending.bankTab))
    return true
end

function Runtime:EnsureBannerMobileButton()
    if self.bannerMobileButton then return self.bannerMobileButton end
    if InCombat() then
        self.bannerMobilePending = true
        return nil
    end
    self.bannerMobilePending = nil
    local holder = self.bannerMobileHolder
    if not holder then
        holder = CreateFrame("Frame", "SpectrumFederationRaidSuppliesBannerMobile", UIParent)
        holder:SetSize(BANNER_MOBILE_SIZE, BANNER_MOBILE_SIZE)
        if holder.SetFrameStrata then holder:SetFrameStrata("MEDIUM") end
        holder:Hide()
        self.bannerMobileHolder = holder
    end
    -- Match the Loot Helper window strata so other windows can cover the detached icon.
    if holder.SetFrameStrata then holder:SetFrameStrata("MEDIUM") end
    -- Detached SecureActionButton only. Do not protect the movable Loot Helper window.
    local button = CreateFrame("Button", nil, holder, "SecureActionButtonTemplate")
    button:SetSize(BANNER_MOBILE_SIZE, BANNER_MOBILE_SIZE)
    if button.SetAllPoints then button:SetAllPoints(holder) end
    if button.RegisterForClicks then
        button:RegisterForClicks("AnyUp", "AnyDown")
    end
    local icon = button:CreateTexture(nil, "ARTWORK")
    if icon.SetAllPoints then icon:SetAllPoints(button) end
    button.Icon = icon
    local highlight = button:CreateTexture(nil, "HIGHLIGHT")
    if highlight.SetAllPoints then highlight:SetAllPoints(button) end
    if highlight.SetColorTexture then
        highlight:SetColorTexture(1, 1, 1, 0.15)
    end
    local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
    if cooldown.SetAllPoints then cooldown:SetAllPoints(button) end
    button.Cooldown = cooldown
    button:SetScript("PreClick", function()
        if button.sfOnCooldown then return end
        self:BeginBannerBankNavigation()
    end)
    button:SetScript("OnEnter", function(selfBtn)
        if not GameTooltip then return end
        GameTooltip:SetOwner(selfBtn, "ANCHOR_RIGHT")
        if GameTooltip.SetSpellByID then
            GameTooltip:SetSpellByID(MOBILE_BANKING_SPELL_ID)
        else
            GameTooltip:SetText(selfBtn.sfSpellName or "Mobile Banking")
        end
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)
    button:Hide()
    self.bannerMobileButton = button
    return button
end

function Runtime:SyncBannerMobileButton(mobileState)
    local show = mobileState and mobileState.visible and mobileState.spell ~= nil
    -- SecureActionButton show/hide/attributes are protected; defer the whole sync in combat.
    if InCombat() then
        self.bannerMobilePending = true
        return
    end
    if not show then
        if self.bannerMobileHolder then self.bannerMobileHolder:Hide() end
        if self.bannerMobileButton then self.bannerMobileButton:Hide() end
        self.bannerMobilePending = nil
        return
    end
    if not self:EnsureBannerMobileButton() then
        return
    end
    self.bannerMobilePending = nil
    self:PlaceBannerMobileHolder()
    local button = self.bannerMobileButton
    local holder = self.bannerMobileHolder
    if holder then holder:Show() end
    button:SetShown(true)
    button.sfSpellName = mobileState.spell
    button:SetAttribute("type", "spell")
    button:SetAttribute("spell", mobileState.spell)
    if button.Icon then
        if button.Icon.SetTexture then
            button.Icon:SetTexture(self:MobileSpellIcon())
        end
        if button.Icon.SetDesaturated then
            button.Icon:SetDesaturated(mobileState.onCooldown and true or false)
        end
    end
    local cooldown = button.Cooldown
    if cooldown then
        if mobileState.onCooldown
            and type(mobileState.cooldownStart) == "number"
            and type(mobileState.cooldownDuration) == "number"
            and mobileState.cooldownDuration > 0
            and cooldown.SetCooldown then
            cooldown:SetCooldown(mobileState.cooldownStart, mobileState.cooldownDuration)
        elseif cooldown.Clear then
            cooldown:Clear()
        elseif cooldown.SetCooldown then
            cooldown:SetCooldown(0, 0)
        end
    end
    button.sfOnCooldown = mobileState.onCooldown and true or false
    if mobileState.onCooldown then
        button:Disable()
    else
        button:Enable()
    end
end

function Runtime:QueueReviewIconRefresh()
    local frame = self.review
    if not (frame and frame.IsShown and frame:IsShown()) then
        return
    end
    if InCombat() then
        self.reviewRefreshPending = true
        return
    end
    if self.reviewIconRefreshQueued then
        return
    end
    self.reviewIconRefreshQueued = true
    local function run()
        self.reviewIconRefreshQueued = false
        local shown = self.review and self.review.IsShown and self.review:IsShown()
        if not shown then
            return
        end
        if InCombat() then
            self.reviewRefreshPending = true
            return
        end
        self:RebuildReview()
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, run)
    else
        run()
    end
end

function Runtime:EnsureItemIconWatch()
    if self.itemIconWatchReady then
        return
    end
    local display = SF.ItemDisplay
    if not display or type(display.RegisterRefresh) ~= "function" then
        return
    end
    self.itemIconWatchReady = true
    display.RegisterRefresh("consumablesRuntimeReview", function()
        self:QueueReviewIconRefresh()
    end)
end

-- Question marks came from consulting only the deprecated global GetItemIcon.
-- That global is missing on current Retail, and when it still exists it can
-- return nil until item info is cached. C_Item.GetItemIconByID and
-- GetItemInfoInstant read the local item database without that cache.
function Runtime:ItemIcon(itemId)
    local display = SF.ItemDisplay
    if display and type(display.IconOrFallback) == "function" then
        return display.IconOrFallback(itemId)
    end
    if C_Item and itemId and type(C_Item.GetItemIconByID) == "function" then
        local ok, tex = pcall(C_Item.GetItemIconByID, itemId)
        if ok and tex and tex ~= 0 and tex ~= "" then
            return tex
        end
    end
    if C_Item and itemId and type(C_Item.GetItemInfoInstant) == "function" then
        local ok, _, _, _, _, icon = pcall(C_Item.GetItemInfoInstant, itemId)
        if ok and icon and icon ~= 0 and icon ~= "" then
            return icon
        end
    end
    if GetItemIcon and itemId then
        local ok, tex = pcall(GetItemIcon, itemId)
        if ok and tex and tex ~= 0 and tex ~= "" then
            return tex
        end
    end
    return "Interface\\Icons\\INV_Misc_QuestionMark"
end

function Runtime:WatchGuildBankFrame()
    local gb = GuildBankFrame
    if not gb or gb.__sfConsumablesSizeHook then return end
    if type(gb.HookScript) ~= "function" then return end
    gb.__sfConsumablesSizeHook = true
    gb:HookScript("OnSizeChanged", function()
        if not (self.review and self.review.IsShown and self.review:IsShown()) then
            return
        end
        self:MatchReviewHeightToGuildBank()
    end)
end

function Runtime:MatchReviewHeightToGuildBank()
    local frame = self.review
    local gb = GuildBankFrame
    if not frame or not gb or type(gb.GetHeight) ~= "function" then return end
    local height = tonumber(gb:GetHeight())
    if not height or height <= 0 then return end
    local current = type(frame.GetHeight) == "function" and tonumber(frame:GetHeight()) or nil
    if current and math.abs(current - height) < 0.5 then return end
    frame:SetHeight(height)
    if not InCombat() then
        self:PlaceMobileHolder()
    else
        self.mobileButtonPending = true
    end
end

-- Blizzard GuildBankTabTemplate (vertical side tabs GuildBankTab1-8, also
-- GuildBankFrame.BankTabs): clickable frame is 42 wide, but the BACKGROUND
-- texture is 64x64. Tab1 anchors TOPLEFT to GuildBankFrame TOPRIGHT at x=-1,
-- so the visible tab art extends ~63 UI units past the bank frame. Clear that
-- decorative overhang plus ~10 units of spacing. Distinct from the bottom
-- mode tabs GuildBankFrameTab1-4.
local GUILD_BANK_SIDE_TAB_CLEARANCE = 74

-- Compact donation helper (~half the previous 480). Slightly above 240 so a
-- single item row (icon + progress + qty + Deposit) stays readable without
-- clipping beside the Guild Bank side tabs.
local REVIEW_WIDTH = 256
local REVIEW_DEFAULT_HEIGHT = 380
local REVIEW_PAD_X = 12
local REVIEW_SCROLL_LEFT = 10
local REVIEW_SCROLL_RIGHT = 26
local REVIEW_SCROLL_TOP = -118
local REVIEW_SCROLL_BOTTOM = 44
local REVIEW_CONTENT_WIDTH = REVIEW_WIDTH - REVIEW_SCROLL_LEFT - REVIEW_SCROLL_RIGHT
local REVIEW_ROW_WIDTH = REVIEW_CONTENT_WIDTH - 8
local REVIEW_ROW_HEIGHT = 26
local REVIEW_ICON_SIZE = 18
local REVIEW_PROGRESS_WIDTH = 56
local REVIEW_EDIT_WIDTH = 34
local REVIEW_DEPOSIT_WIDTH = 72
-- Quick Withdraw hides the per-item Deposit button, so craft-count inputs sit
-- near the right edge and the recipe-name column expands into the freed space.
-- Keep a small pad before the row's right edge (scroll gutter is outside the row).
local REVIEW_QW_RIGHT_PAD = 4
local REVIEW_QW_NAME_WIDTH = REVIEW_ROW_WIDTH
    - REVIEW_ICON_SIZE - 4 - 4 - REVIEW_EDIT_WIDTH - REVIEW_QW_RIGHT_PAD
local REVIEW_MOBILE_WIDTH = 140
-- Square Rankings shortcut (about the size of a standard close control).
local REVIEW_RANKINGS_BTN_SIZE = 24
local REVIEW_RANKINGS_BTN_INSET_X = 14
local REVIEW_RANKINGS_BTN_INSET_Y = -10
-- Keep the chart graphic inset inside the red button chrome (breathing room).
local REVIEW_RANKINGS_ICON_INSET = 6
-- Packaged chart icon: three separated horizontal ranking bars (ivory for gold tint).
local REVIEW_RANKINGS_ICON =
    "Interface\\AddOns\\SpectrumFederation\\media\\Icons\\RaidSuppliesRankings.tga"
-- WoW-style gold accent (matches Settings section/title accents) for contrast on red.
local REVIEW_RANKINGS_ICON_R, REVIEW_RANKINGS_ICON_G, REVIEW_RANKINGS_ICON_B = 1.00, 0.82, 0.18
local REVIEW_RANKINGS_ICON_PRESSED_R = 0.82
local REVIEW_RANKINGS_ICON_PRESSED_G = 0.66
local REVIEW_RANKINGS_ICON_PRESSED_B = 0.12
-- Blizzard SharedXML red three-slice chrome (128-RedButton art kit).
local REVIEW_RANKINGS_BTN_TEMPLATE = "SharedButtonExtraSmallTemplate"

local function TintRankingsIcon(icon, pressed)
    if not icon or not icon.SetVertexColor then
        return
    end
    if pressed then
        icon:SetVertexColor(
            REVIEW_RANKINGS_ICON_PRESSED_R,
            REVIEW_RANKINGS_ICON_PRESSED_G,
            REVIEW_RANKINGS_ICON_PRESSED_B,
            1
        )
    else
        icon:SetVertexColor(
            REVIEW_RANKINGS_ICON_R,
            REVIEW_RANKINGS_ICON_G,
            REVIEW_RANKINGS_ICON_B,
            1
        )
    end
end

-- Same effective Rankings gate as Settings page `guildSuppliesRankings`
-- (`available` / CanViewRankings): shared Guild Supplies canEdit, fail closed.
function Runtime:CanViewRankingsShortcut()
    local g = SF.GuildSupplies
    if not g or type(g.GetCapabilities) ~= "function" then
        return false
    end
    local caps = g:GetCapabilities()
    return type(caps) == "table" and caps.canEdit == true
end

function Runtime:SyncRankingsShortcut()
    local frame = self.review
    local btn = frame and frame.RankingsButton
    if not btn then
        return
    end
    local show = self:CanViewRankingsShortcut()
    if btn.SetShown then
        btn:SetShown(show and true or false)
    elseif show then
        btn:Show()
    else
        btn:Hide()
    end
end

-- Listen for the same access-change paths Rankings/Settings already use.
-- No polling; SyncRankingsShortcut is a cheap canEdit + SetShown.
function Runtime:EnsureRankingsShortcutWatch()
    if self._rankingsShortcutWatch then
        return
    end
    self._rankingsShortcutWatch = true

    local function sync()
        self:SyncRankingsShortcut()
    end

    local impersonation = SF.LootHelperImpersonation
    if impersonation and type(impersonation.RegisterCallback) == "function" then
        impersonation:RegisterCallback(sync)
    end

    local supplies = SF.GuildSupplies
    if supplies and type(supplies.RegisterUIListener) == "function" then
        supplies.RegisterUIListener(sync)
    end

    local officer = SF.GuildOfficer
    if officer and type(officer.RegisterUIListener) == "function" then
        officer.RegisterUIListener(sync)
    end

    if type(CreateFrame) == "function" then
        local watch = CreateFrame("Frame")
        self._rankingsAuthFrame = watch
        if watch.RegisterEvent then
            pcall(watch.RegisterEvent, watch, "GUILD_ROSTER_UPDATE")
            pcall(watch.RegisterEvent, watch, "PLAYER_GUILD_UPDATE")
        end
        watch:SetScript("OnEvent", function()
            sync()
        end)
    end
end

function Runtime:OpenRankingsFromReview()
    -- Fail closed if access disappeared between show and click.
    if not self:CanViewRankingsShortcut() then
        self:SyncRankingsShortcut()
        return
    end
    local win = SF.SettingsWindow
    if win and type(win.ShowPage) == "function" then
        -- Established Settings navigation; respects page availability.
        -- Must not close the guild bank or Raid Supplies panel. Elevate Settings
        -- to FULLSCREEN_DIALOG so the whole window clears bank-side chrome that
        -- can sit at or above DIALOG (same-strata Raise is not enough in Retail).
        if type(win.ElevateAboveBankChrome) == "function" then
            win:ElevateAboveBankChrome()
        end
        win:ShowPage("guildSuppliesRankings")
    end
end

local function PlaceRankingsIcon(icon, btn, pressed)
    if not icon or not btn then
        return
    end
    local inset = REVIEW_RANKINGS_ICON_INSET
    local dx, dy = 0, 0
    if pressed then
        dx, dy = 1, -1
    end
    if icon.ClearAllPoints then
        icon:ClearAllPoints()
    end
    if icon.SetPoint then
        icon:SetPoint("TOPLEFT", btn, "TOPLEFT", inset + dx, -(inset) + dy)
        icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -(inset) + dx, inset + dy)
    elseif icon.SetAllPoints then
        icon:SetAllPoints(btn)
    end
end

local function BindRankingsScript(btn, script, fn, preferHook)
    if not btn or type(fn) ~= "function" then
        return
    end
    if preferHook and type(btn.HookScript) == "function" then
        btn:HookScript(script, fn)
        return
    end
    if type(btn.SetScript) == "function" then
        btn:SetScript(script, fn)
    end
end

local function ApplyRankingsRedChromeFallback(btn)
    if not btn then
        return
    end
    -- Approximate Blizzard's shared red action chrome when the template is unavailable.
    if btn.SetBackdrop then
        btn:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true,
            tileSize = 8,
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
    end
    if btn.SetBackdropColor then
        btn:SetBackdropColor(0.45, 0.06, 0.06, 0.95)
    end
    if btn.SetBackdropBorderColor then
        btn:SetBackdropBorderColor(0.85, 0.22, 0.18, 1)
    end
    local highlight = btn:CreateTexture(nil, "HIGHLIGHT")
    if highlight.SetAllPoints then
        highlight:SetAllPoints(btn)
    end
    if highlight.SetColorTexture then
        highlight:SetColorTexture(1, 0.35, 0.28, 0.22)
    end
    btn.Highlight = highlight
end

function Runtime:EnsureRankingsShortcut(frame)
    if not frame then
        return nil
    end
    if frame.RankingsButton then
        return frame.RankingsButton
    end

    -- Prefer Blizzard SharedXML red three-slice chrome (128-RedButton), the same
    -- art kit behind SharedButton*Template / Talent red buttons.
    local btn
    local usedTemplate = false
    if type(CreateFrame) == "function" then
        local ok, created = pcall(CreateFrame, "Button", nil, frame, REVIEW_RANKINGS_BTN_TEMPLATE)
        if ok and created then
            btn = created
            usedTemplate = true
        end
    end
    if not btn then
        btn = CreateFrame("Button", nil, frame, "BackdropTemplate")
        ApplyRankingsRedChromeFallback(btn)
    end

    btn:SetSize(REVIEW_RANKINGS_BTN_SIZE, REVIEW_RANKINGS_BTN_SIZE)
    btn:SetPoint(
        "TOPRIGHT",
        frame,
        "TOPRIGHT",
        -REVIEW_RANKINGS_BTN_INSET_X,
        REVIEW_RANKINGS_BTN_INSET_Y
    )
    if btn.EnableMouse then
        btn:EnableMouse(true)
    end
    if btn.RegisterForClicks then
        btn:RegisterForClicks("LeftButtonUp")
    end
    if btn.SetText then
        -- Shared red templates are text buttons; keep chrome and show only the chart.
        btn:SetText("")
    end
    btn:Hide()
    btn.__sfRankingsRedTemplate = usedTemplate and REVIEW_RANKINGS_BTN_TEMPLATE or "BackdropFallback"

    local icon = btn:CreateTexture(nil, "ARTWORK")
    if icon.SetTexture then
        icon:SetTexture(REVIEW_RANKINGS_ICON)
    end
    if icon.SetTexCoord then
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end
    PlaceRankingsIcon(icon, btn, false)
    TintRankingsIcon(icon, false)
    btn.Icon = icon

    -- Hook mouse scripts so Blizzard three-slice pressed/highlight chrome still runs.
    BindRankingsScript(btn, "OnMouseDown", function()
        TintRankingsIcon(icon, true)
        PlaceRankingsIcon(icon, btn, true)
    end, true)
    BindRankingsScript(btn, "OnMouseUp", function()
        TintRankingsIcon(icon, false)
        PlaceRankingsIcon(icon, btn, false)
    end, true)
    BindRankingsScript(btn, "OnEnter", function(owner)
        if not GameTooltip then
            return
        end
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
        GameTooltip:SetText(
            Loc("RAID_SUPPLIES_OPEN_RANKINGS", "Open Raid Supplies Rankings"),
            1,
            1,
            1
        )
        GameTooltip:Show()
    end, true)
    BindRankingsScript(btn, "OnLeave", function()
        TintRankingsIcon(icon, false)
        PlaceRankingsIcon(icon, btn, false)
        if GameTooltip and GameTooltip.Hide then
            GameTooltip:Hide()
        end
    end, true)
    btn:SetScript("OnClick", function()
        self:OpenRankingsFromReview()
    end)

    frame.RankingsButton = btn
    self:EnsureRankingsShortcutWatch()
    self:SyncRankingsShortcut()
    return btn
end

-- Deposit/progress layout (default AcquireRow geometry). Call when a pooled row
-- leaves Quick Withdraw item layout so edit/button/goal-met stay in panel.
function Runtime:ApplyDepositRowLayout(row)
    if not row then return end
    local iconBtn = row.IconButton
    local progress = row.Progress
    local edit = row.Edit
    local button = row.Button
    local goalMet = row.GoalMet
    if progress then
        if progress.ClearAllPoints then progress:ClearAllPoints() end
        if iconBtn then
            progress:SetPoint("LEFT", iconBtn, "RIGHT", 4, 0)
        else
            progress:SetPoint("LEFT", row, "LEFT", 0, 0)
        end
        progress:SetWidth(REVIEW_PROGRESS_WIDTH)
        if progress.SetWordWrap then progress:SetWordWrap(false) end
    end
    if edit then
        if edit.ClearAllPoints then edit:ClearAllPoints() end
        if progress then
            edit:SetPoint("LEFT", progress, "RIGHT", 4, 0)
        else
            edit:SetPoint("LEFT", row, "LEFT", 0, 0)
        end
        if edit.SetSize then
            edit:SetSize(REVIEW_EDIT_WIDTH, 18)
        else
            if edit.SetWidth then edit:SetWidth(REVIEW_EDIT_WIDTH) end
            if edit.SetHeight then edit:SetHeight(18) end
        end
    end
    if button then
        if button.ClearAllPoints then button:ClearAllPoints() end
        if edit then
            button:SetPoint("LEFT", edit, "RIGHT", 4, 0)
        else
            button:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        end
        if button.SetSize then
            button:SetSize(REVIEW_DEPOSIT_WIDTH, 18)
        else
            if button.SetWidth then button:SetWidth(REVIEW_DEPOSIT_WIDTH) end
            if button.SetHeight then button:SetHeight(18) end
        end
    end
    if goalMet then
        if goalMet.ClearAllPoints then goalMet:ClearAllPoints() end
        if progress then
            goalMet:SetPoint("LEFT", progress, "RIGHT", 4, 0)
        else
            goalMet:SetPoint("LEFT", row, "LEFT", 0, 0)
        end
        goalMet:SetWidth(REVIEW_EDIT_WIDTH + 4 + REVIEW_DEPOSIT_WIDTH)
        if goalMet.SetJustifyH then goalMet:SetJustifyH("CENTER") end
    end
    row._reviewLayout = "deposit"
end

-- Quick Withdraw recipe rows: name uses the freed Deposit-button space; craft
-- count sits in a consistent right-edge column. Button stays parked for reuse.
function Runtime:ApplyQuickWithdrawItemRowLayout(row)
    if not row then return end
    local iconBtn = row.IconButton
    local progress = row.Progress
    local edit = row.Edit
    local button = row.Button
    local goalMet = row.GoalMet
    if edit then
        if edit.ClearAllPoints then edit:ClearAllPoints() end
        edit:SetPoint("RIGHT", row, "RIGHT", -REVIEW_QW_RIGHT_PAD, 0)
        if edit.SetSize then
            edit:SetSize(REVIEW_EDIT_WIDTH, 18)
        else
            if edit.SetWidth then edit:SetWidth(REVIEW_EDIT_WIDTH) end
            if edit.SetHeight then edit:SetHeight(18) end
        end
    end
    if progress then
        if progress.ClearAllPoints then progress:ClearAllPoints() end
        if iconBtn then
            progress:SetPoint("LEFT", iconBtn, "RIGHT", 4, 0)
        else
            progress:SetPoint("LEFT", row, "LEFT", 0, 0)
        end
        progress:SetWidth(REVIEW_QW_NAME_WIDTH)
        if progress.SetWordWrap then progress:SetWordWrap(false) end
        if progress.SetJustifyH then progress:SetJustifyH("LEFT") end
    end
    if button then
        if button.ClearAllPoints then button:ClearAllPoints() end
        if edit then
            button:SetPoint("LEFT", edit, "RIGHT", 4, 0)
        end
        if button.SetSize then
            button:SetSize(REVIEW_DEPOSIT_WIDTH, 18)
        end
    end
    if goalMet then
        if goalMet.ClearAllPoints then goalMet:ClearAllPoints() end
        goalMet:SetPoint("RIGHT", row, "RIGHT", -REVIEW_QW_RIGHT_PAD, 0)
        goalMet:SetWidth(REVIEW_EDIT_WIDTH)
        if goalMet.SetJustifyH then goalMet:SetJustifyH("CENTER") end
    end
    row._reviewLayout = "quickWithdraw"
end

-- Align beside the Guild Bank on opening. Height keeps following afterward;
-- manual drag is preserved until the next ShowReview opening.
function Runtime:AlignReviewToGuildBank(forcePosition)
    local frame = self.review
    local gb = GuildBankFrame
    if not frame or not gb then return end
    self:MatchReviewHeightToGuildBank()
    if not forcePosition then return end
    if type(frame.ClearAllPoints) == "function" then
        frame:ClearAllPoints()
    end
    frame:SetPoint("TOPLEFT", gb, "TOPRIGHT", GUILD_BANK_SIDE_TAB_CLEARANCE, 0)
end

function Runtime:EnsureReview()
    if self.review then return self.review end
    local frame = CreateFrame("Frame", "SpectrumFederationRaidSupplies", UIParent, "BackdropTemplate")
    frame:SetSize(REVIEW_WIDTH, REVIEW_DEFAULT_HEIGHT)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:EnableMouse(true)
    frame:SetMovable(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function(selfFrame)
        if InCombat() then return end
        selfFrame:StartMoving()
    end)
    frame:SetScript("OnDragStop", function(selfFrame)
        selfFrame:StopMovingOrSizing()
        if InCombat() then
            self.mobileButtonPending = true
            return
        end
        self:PlaceMobileHolder()
    end)
    frame:SetScript("OnHide", function()
        self:SyncMobileButton()
    end)
    if frame.SetBackdrop then
        -- Same opaque WHITE8X8 foundation as Settings / recipe editor so
        -- global.settingsWindowOpacity produces matching backdrop alpha.
        -- Keep DialogBox border and existing insets/edge geometry.
        frame:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
    end
    -- Share the account-local Settings window opacity (backdrop only).
    local settingsWindow = SF.SettingsWindow
    if settingsWindow and settingsWindow.RegisterSettingsWindowOpacityTarget then
        settingsWindow:RegisterSettingsWindowOpacityTarget(frame)
    end
    if settingsWindow and settingsWindow.ApplySettingsWindowOpacity then
        settingsWindow:ApplySettingsWindowOpacity()
    elseif frame.SetBackdropColor then
        frame:SetBackdropColor(0, 0, 0, 0.90)
    end
    local title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    title:SetPoint("TOP", frame, "TOP", 0, -12)
    title:SetText("Raid supplies")
    frame.Title = title
    -- No X/close control: visibility follows Guild Bank + configured-tab lifecycle.
    -- Officer Rankings shortcut (#466): top-right chart button; title stays centered.
    self:EnsureRankingsShortcut(frame)
    local status = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", frame, "TOPLEFT", REVIEW_PAD_X, -34)
    status:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -REVIEW_PAD_X, -34)
    status:SetJustifyH("LEFT")
    if status.SetWordWrap then status:SetWordWrap(true) end
    status:SetText("")
    frame.Status = status

    local progressLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    progressLabel:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -6)
    progressLabel:SetText(Loc("RAID_SUPPLIES_OVERALL_PROGRESS", "Overall progress"))
    frame.ProgressLabel = progressLabel
    local progressEmpty = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    progressEmpty:SetPoint("TOPLEFT", progressLabel, "BOTTOMLEFT", 0, -4)
    progressEmpty:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -REVIEW_PAD_X, 0)
    progressEmpty:SetJustifyH("LEFT")
    progressEmpty:SetText(Loc("RAID_SUPPLIES_NO_GOALS_CONFIGURED", "No goals configured."))
    frame.ProgressEmpty = progressEmpty
    local progressBar = CreateFrame("StatusBar", nil, frame)
    progressBar:SetHeight(14)
    progressBar:SetPoint("TOPLEFT", progressLabel, "BOTTOMLEFT", 0, -4)
    progressBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -REVIEW_PAD_X, 0)
    if progressBar.SetMinMaxValues then progressBar:SetMinMaxValues(0, 100) end
    if progressBar.SetValue then progressBar:SetValue(0) end
    if progressBar.SetStatusBarTexture then
        progressBar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    end
    if progressBar.SetStatusBarColor then
        progressBar:SetStatusBarColor(0.2, 0.7, 0.3, 1)
    end
    local barBg = progressBar:CreateTexture(nil, "BACKGROUND")
    if barBg.SetAllPoints then barBg:SetAllPoints(progressBar) end
    if barBg.SetTexture then barBg:SetTexture("Interface\\Buttons\\WHITE8x8") end
    if barBg.SetVertexColor then barBg:SetVertexColor(0.15, 0.15, 0.15, 0.8) end
    local barText = progressBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    barText:SetPoint("CENTER", progressBar, "CENTER", 0, 0)
    progressBar.Text = barText
    frame.ProgressBar = progressBar

    local scroll = CreateFrame("ScrollFrame", nil, frame, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", frame, "TOPLEFT", REVIEW_SCROLL_LEFT, REVIEW_SCROLL_TOP)
    scroll:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -REVIEW_SCROLL_RIGHT, REVIEW_SCROLL_BOTTOM)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(REVIEW_CONTENT_WIDTH, 1)
    scroll:SetScrollChild(child)
    frame.Child = child
    frame.Rows = {}
    -- Start hidden so the first ShowReview counts as an opening (alignment).
    frame:Hide()
    self.review = frame
    self:EnsureMobileButton()
    self:WatchGuildBankFrame()
    return frame
end

function Runtime:PlaceMobileHolder()
    local frame = self.review
    local holder = frame and frame.MobileHolder
    if not frame or not holder or InCombat() then return end
    local left = frame.GetLeft and frame:GetLeft()
    local bottom = frame.GetBottom and frame:GetBottom()
    if not left or not bottom then return end
    if holder.ClearAllPoints then holder:ClearAllPoints() end
    -- Screen coordinates only. Anchoring to the review would protect it in combat.
    holder:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left + REVIEW_PAD_X, bottom + 12)
end

function Runtime:EnsureMobileButton()
    local frame = self.review
    if not frame then return nil end
    if frame.Mobile then return frame.Mobile end
    if InCombat() then
        self.mobileButtonPending = true
        return nil
    end
    self.mobileButtonPending = nil
    local holder = self.mobileHolder
    if not holder then
        holder = CreateFrame("Frame", "SpectrumFederationRaidSuppliesMobile", UIParent)
        holder:SetSize(REVIEW_MOBILE_WIDTH, 20)
        if holder.SetFrameStrata then holder:SetFrameStrata("DIALOG") end
        holder:Hide()
        self.mobileHolder = holder
    end
    local mobile = CreateFrame("Button", nil, holder, "SecureActionButtonTemplate,UIPanelButtonTemplate")
    mobile:SetSize(REVIEW_MOBILE_WIDTH, 20)
    if mobile.SetAllPoints then mobile:SetAllPoints(holder) end
    mobile:SetText("Mobile Banking")
    mobile:Hide()
    frame.Mobile = mobile
    frame.MobileHolder = holder
    self:PlaceMobileHolder()
    return mobile
end

function Runtime:SyncMobileButton()
    local frame = self.review
    if not frame then return end
    if InCombat() then
        self.mobileButtonPending = true
        return
    end
    if not frame.Mobile and not self:EnsureMobileButton() then
        return
    end
    self.mobileButtonPending = nil
    self:PlaceMobileHolder()
    local button = frame.Mobile
    local holder = frame.MobileHolder
    local spell = self:MobileSpell()
    local access = self.lastAccess
    local reviewShown = frame.IsShown and frame:IsShown()
    local show = reviewShown and access and access.action == "mobile" and spell ~= nil
    if holder then
        if show then holder:Show() else holder:Hide() end
    end
    button:SetShown(show and true or false)
    if not show then return end
    button:SetAttribute("type", "spell")
    button:SetAttribute("spell", spell)
    if self:MobileOnCooldown(spell) then
        button:Disable()
        button:SetText("On cooldown")
    else
        button:Enable()
        button:SetText("Mobile Banking")
    end
end

local function StatusText(access)
    if not access or not access.visible then
        if access and access.reason == "wrong_guild" then
            return "Guild bank actions are hidden for this guild."
        end
        return ""
    end
    if access.reason == "no_permission" then
        return "You cannot deposit to the configured guild bank tab."
    end
    if access.reason == "wrong_tab" then
        return "Open the configured guild bank tab to deposit."
    end
    if access.reason == "tab_full" then
        return "The configured guild bank tab is full."
    end
    if access.reason == "cooldown" then
        return "Mobile Banking is on cooldown."
    end
    if access.reason == "bank_closed" then
        return "Open the configured guild bank to deposit."
    end
    if access.action == "deposit" and access.enabled then
        return "The configured guild bank tab can take deposits."
    end
    return ""
end

function Runtime:ClearRows()
    local frame = self.review
    if not frame then return end
    for i = 1, #frame.Rows do
        frame.Rows[i]:Hide()
    end
end

function Runtime:AcquireRow(index)
    local frame = self.review
    local row = frame.Rows[index]
    if row then
        row:Show()
        return row
    end
    row = CreateFrame("Frame", nil, frame.Child)
    row:SetSize(REVIEW_ROW_WIDTH, REVIEW_ROW_HEIGHT)
    local iconBtn = CreateFrame("Button", nil, row)
    iconBtn:SetSize(REVIEW_ICON_SIZE, REVIEW_ICON_SIZE)
    iconBtn:SetPoint("LEFT", row, "LEFT", 0, 0)
    local icon = iconBtn:CreateTexture(nil, "ARTWORK")
    if icon.SetAllPoints then icon:SetAllPoints(iconBtn) end
    iconBtn.Icon = icon
    row.IconButton = iconBtn
    row.Icon = icon
    local progress = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    progress:SetJustifyH("LEFT")
    if progress.SetWordWrap then progress:SetWordWrap(false) end
    row.Progress = progress
    local text = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    text:SetPoint("LEFT", row, "LEFT", 0, 0)
    text:SetWidth(REVIEW_ROW_WIDTH)
    text:SetJustifyH("LEFT")
    row.Text = text
    local edit = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    edit:SetAutoFocus(false)
    edit:SetNumeric(true)
    row.Edit = edit
    local button = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.Button = button
    -- Noninteractive label occupies the qty + Deposit space when a finite goal is met.
    local goalMet = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    goalMet:Hide()
    row.GoalMet = goalMet
    self:ApplyDepositRowLayout(row)
    frame.Rows[index] = row
    return row
end

local function ProgressLabelText(line)
    if not line or line.noGoal then
        return Loc("RAID_SUPPLIES_NO_GOAL", "No Goal")
    end
    return string.format("%d%%", tonumber(line.percent) or 0)
end

function Runtime:BindItemTooltip(iconBtn, itemId)
    if not iconBtn then return end
    iconBtn:SetScript("OnEnter", function(owner)
        if not GameTooltip or not itemId then return end
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
        local shown = false
        if GameTooltip.SetItemByID then
            local ok = pcall(GameTooltip.SetItemByID, GameTooltip, itemId)
            shown = ok and true or false
        end
        if not shown and GameTooltip.SetHyperlink then
            local link = string.format("item:%d", itemId)
            local ok = pcall(GameTooltip.SetHyperlink, GameTooltip, link)
            shown = ok and true or false
        end
        if not shown and GameTooltip.SetText then
            GameTooltip:SetText(self:ItemName(itemId))
        end
        GameTooltip:Show()
    end)
    iconBtn:SetScript("OnLeave", function()
        if GameTooltip and GameTooltip.Hide then
            GameTooltip:Hide()
        end
    end)
end

function Runtime:UpdateOverallProgress(progress)
    local frame = self.review
    if not frame then return end
    progress = progress or {}
    if frame.ProgressLabel then
        frame.ProgressLabel:Show()
        frame.ProgressLabel:SetText(Loc("RAID_SUPPLIES_OVERALL_PROGRESS", "Overall progress"))
    end
    if progress.hasPositiveGoal then
        if frame.ProgressEmpty then frame.ProgressEmpty:Hide() end
        if frame.ProgressBar then
            frame.ProgressBar:Show()
            local pct = tonumber(progress.overallPercent) or 0
            if frame.ProgressBar.SetValue then
                frame.ProgressBar:SetValue(math.max(0, math.min(100, pct)))
            end
            if frame.ProgressBar.Text then
                frame.ProgressBar.Text:SetText(string.format("%d%%", pct))
            end
        end
    else
        if frame.ProgressBar then frame.ProgressBar:Hide() end
        if frame.ProgressEmpty then
            frame.ProgressEmpty:Show()
            frame.ProgressEmpty:SetText(
                progress.overallEmptyText
                    or Loc("RAID_SUPPLIES_NO_GOALS_CONFIGURED", "No goals configured.")
            )
        end
    end
end

function Runtime:ShowReview()
    local frame = self:EnsureReview()
    self:WatchGuildBankFrame()
    local wasShown = frame.IsShown and frame:IsShown()
    frame:Show()
    -- Re-apply current backdrop opacity on every open (create or reopen),
    -- including when the main Settings window has never been opened.
    if SF.SettingsWindow and SF.SettingsWindow.ApplySettingsWindowOpacity then
        SF.SettingsWindow:ApplySettingsWindowOpacity()
    end
    -- Realign only when the helper opens again; keep manual drag while visible.
    self:AlignReviewToGuildBank(not wasShown)
    self:SyncRankingsShortcut()
    self:RebuildReview()
end

function Runtime:RebuildReview()
    local frame = self:EnsureReview()
    if not frame:IsShown() then return end
    self:EnsureItemIconWatch()
    -- Keep Rankings shortcut visibility aligned with canEdit (Preview / roster).
    self:SyncRankingsShortcut()
    local collected = self:Collect()
    self:ClearRows()
    if not collected then return end
    self.lastAccess = collected.access
    frame.Status:SetText(StatusText(collected.access))
    local progress = collected.plan and collected.plan.progress
    if not progress and SF.Consumables and SF.Consumables.GoalProgress then
        progress = SF.Consumables.GoalProgress(collected.profile)
    end
    self:UpdateOverallProgress(progress)
    -- Height can change with Guild Bank while the helper stays open.
    self:MatchReviewHeightToGuildBank()
    local y = 0
    local index = 0
    local groups = {}
    local planGroups = collected.plan.groups or {}
    for g = 1, #planGroups do
        local group = planGroups[g]
        if type(group) == "table" and type(group.lines) == "table" and #group.lines > 0 then
            groups[#groups + 1] = group
        end
    end
    local maxRows = 512
    local itemCap = SF.Consumables and tonumber(SF.Consumables.MAX_REQUESTED_ITEMS) or nil
    if itemCap and itemCap >= 1 then
        maxRows = itemCap * 2
    end
    local stop = false
    for g = 1, #groups do
        if index >= maxRows then break end
        local group = groups[g]
        index = index + 1
        local header = self:AcquireRow(index)
        self:ApplyDepositRowLayout(header)
        header:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 0, -y)
        header.Text:SetText(tostring(group.key))
        header.Text:Show()
        header.boundItemId = nil
        if header.IconButton then header.IconButton:Hide() end
        if header.Progress then header.Progress:Hide() end
        header.Edit:Hide()
        header.Edit:SetScript("OnEnterPressed", nil)
        header.Button:Hide()
        header.Button:SetScript("OnClick", nil)
        if header.GoalMet then header.GoalMet:Hide() end
        y = y + 22
        for i = 1, #group.lines do
            if index >= maxRows then
                stop = true
                break
            end
            local line = group.lines[i]
            index = index + 1
            local row = self:AcquireRow(index)
            -- Restore deposit geometry when a pooled Quick Withdraw row is reused.
            self:ApplyDepositRowLayout(row)
            row:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
            row.Text:Hide()
            if row.IconButton then
                row.IconButton:Show()
                if row.Icon then
                    row.Icon:SetTexture(self:ItemIcon(line.itemId))
                end
                self:BindItemTooltip(row.IconButton, line.itemId)
            end
            if row.Progress then
                row.Progress:Show()
                row.Progress:SetText(ProgressLabelText(line))
            end
            local depositable = not line.goalComplete
            if depositable then
                if row.GoalMet then row.GoalMet:Hide() end
                -- Clear pooled Quick Withdraw handlers before programmatic text so
                -- deposit SetText cannot mutate craft drafts via retained scripts.
                row.Edit:SetScript("OnTextChanged", nil)
                row.Edit:SetScript("OnEnterPressed", nil)
                row.Button:SetScript("OnClick", nil)
                row._qwDraftKey = nil
                row._qwAvailable = nil
                row.Edit:Show()
                local editing = row.Edit.HasFocus and row.Edit:HasFocus()
                local sameItem = row.boundItemId == line.itemId
                -- Preserve focused text only while the pooled row still binds the
                -- same item. After list changes, clear stale edits and show the
                -- new item's suggestion so Deposit cannot apply the wrong qty.
                if editing and sameItem then
                    -- keep in-progress text
                else
                    if editing and not sameItem and row.Edit.ClearFocus then
                        row.Edit:ClearFocus()
                    end
                    row.Edit:SetText(tostring(line.quantity))
                end
                row.boundItemId = line.itemId
                row.Edit:SetScript("OnEnterPressed", function(edit)
                    local Workflow = SF.ConsumablesWorkflow
                    local have = (self.bagCounts and self.bagCounts[line.itemId]) or line.available or line.quantity
                    local qty = tonumber(edit:GetText()) or line.quantity
                    if Workflow and Workflow.ClampDonationQuantity then
                        qty = Workflow.ClampDonationQuantity(qty, have)
                    end
                    self.qtyOverrides[line.itemId] = qty
                    edit:ClearFocus()
                    self:RebuildReview()
                end)
                local button = row.Button
                button:Show()
                button:SetText("Deposit")
                if collected.access and collected.access.action == "deposit" and collected.access.enabled then
                    button:Enable()
                else
                    button:Disable()
                end
                button:SetScript("OnClick", function()
                    local Workflow = SF.ConsumablesWorkflow
                    local have = (self.bagCounts and self.bagCounts[line.itemId]) or line.available or line.quantity
                    local qty = tonumber(row.Edit:GetText()) or line.quantity
                    if Workflow and Workflow.ClampDonationQuantity then
                        qty = Workflow.ClampDonationQuantity(qty, have)
                    end
                    self.qtyOverrides[line.itemId] = qty
                    local depositLine = {
                        itemId = line.itemId,
                        quantity = qty,
                        name = line.name,
                        generation = line.generation,
                        quality = line.quality,
                        guildBank = line.guildBank,
                    }
                    self:BeginDeposit(depositLine, collected)
                end)
            else
                row.boundItemId = line.itemId
                row.Edit:Hide()
                row.Edit:SetScript("OnEnterPressed", nil)
                row.Button:Hide()
                row.Button:SetScript("OnClick", nil)
                if row.GoalMet then
                    row.GoalMet:SetText(Loc("RAID_SUPPLIES_GOAL_MET", "Goal Met"))
                    row.GoalMet:Show()
                end
            end
            y = y + 26
        end
        if stop then break end
    end
    if index == 0 then
        index = 1
        local empty = self:AcquireRow(index)
        self:ApplyDepositRowLayout(empty)
        empty:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 0, 0)
        empty.Text:SetText("No raid supplies to deposit.")
        empty.Text:Show()
        empty.boundItemId = nil
        if empty.IconButton then empty.IconButton:Hide() end
        if empty.Progress then empty.Progress:Hide() end
        empty.Edit:Hide()
        empty.Edit:SetScript("OnEnterPressed", nil)
        empty.Button:Hide()
        empty.Button:SetScript("OnClick", nil)
        if empty.GoalMet then empty.GoalMet:Hide() end
        y = 24
    end
    -- #457 Quick Withdraw section below deposits (independent eligibility).
    y, index = self:AppendQuickWithdrawSection(frame, y, index)
    frame.Child:SetHeight(math.max(1, y))
    self:SyncMobileButton()
end

function Runtime:FormatQuickWithdrawSettlement(result)
    result = type(result) == "table" and result or {}
    local function SumMap(m)
        local n = 0
        if type(m) ~= "table" then return 0 end
        for _, v in pairs(m) do
            n = n + (tonumber(v) or 0)
        end
        return n
    end
    local requested = SumMap(result.requested)
    local authorized = SumMap(result.authorized)
    if authorized < 1 and type(result.authorized) ~= "table" then
        -- Fall back when older settle payloads omit authorized.
        authorized = requested - SumMap(result.remaining) + SumMap(result.confirmed)
        if authorized < SumMap(result.confirmed) then
            authorized = SumMap(result.confirmed)
        end
    end
    local confirmed = SumMap(result.confirmed)
    local remaining = SumMap(result.remaining) -- unfilled of original request
    local unresolved = result.unresolved and true or false
    local parts = {
        Loc("GUILD_SUPPLIES_WITHDRAW_SETTLE_FMT",
            "Withdraw settled: requested %d, authorized %d, confirmed %d, remaining %d.")
            :format(requested, authorized, confirmed, remaining),
    }
    if unresolved then
        parts[#parts + 1] = Loc("GUILD_SUPPLIES_WITHDRAW_UNRESOLVED",
            "Some movements are unresolved and were not retried.")
    end
    if result.receiptError then
        parts[#parts + 1] = Loc("GUILD_SUPPLIES_WITHDRAW_RECEIPT_FAILED_FMT",
            "Movement finished, but recording failed (%s). History was not repaired by another withdrawal.")
            :format(tostring(result.receiptError))
    end
    return table.concat(parts, " ")
end

-- Session-only unresolved-notice state. Pending holds unseen failures until an
-- existing UI lifecycle can retry; recent is a bounded ring of delivered ops.
local UNRESOLVED_WITHDRAW_PENDING_MAX = 4
local UNRESOLVED_WITHDRAW_RECENT_MAX = 8

local function UnresolvedWithdrawRecentHas(self, opKey)
    local recent = self._unresolvedWithdrawRecent
    if type(recent) ~= "table" or opKey == nil then return false end
    for i = 1, #recent do
        if recent[i] == opKey then return true end
    end
    return false
end

local function UnresolvedWithdrawRememberRecent(self, opKey)
    if opKey == nil then return end
    local recent = self._unresolvedWithdrawRecent
    if type(recent) ~= "table" then
        recent = {}
        self._unresolvedWithdrawRecent = recent
    end
    for i = #recent, 1, -1 do
        if recent[i] == opKey then
            table.remove(recent, i)
        end
    end
    recent[#recent + 1] = opKey
    while #recent > UNRESOLVED_WITHDRAW_RECENT_MAX do
        table.remove(recent, 1)
    end
end

local function UnresolvedWithdrawPendingIndex(self, opKey)
    local pending = self._unresolvedWithdrawPending
    if type(pending) ~= "table" or opKey == nil then return nil end
    for i = 1, #pending do
        local row = pending[i]
        if type(row) == "table" and row.opKey == opKey then
            return i
        end
    end
    return nil
end

local function UnresolvedWithdrawRetainPending(self, notice)
    if type(notice) ~= "table" then return end
    local pending = self._unresolvedWithdrawPending
    if type(pending) ~= "table" then
        pending = {}
        self._unresolvedWithdrawPending = pending
    end
    local existing = UnresolvedWithdrawPendingIndex(self, notice.opKey)
    if existing then
        pending[existing] = notice
        return
    end
    pending[#pending + 1] = notice
    while #pending > UNRESOLVED_WITHDRAW_PENDING_MAX do
        table.remove(pending, 1)
    end
end

local function UnresolvedWithdrawClearPending(self, opKey)
    local idx = UnresolvedWithdrawPendingIndex(self, opKey)
    if idx then
        table.remove(self._unresolvedWithdrawPending, idx)
    end
end

local function UnresolvedWithdrawBuildMessage(self, notice)
    local text = type(notice.text) == "string" and notice.text or ""
    local current = self._quickWithdrawVisitToken
    local origin = notice.visitToken
    if origin ~= nil and current ~= nil and tostring(origin) ~= tostring(current) then
        return Loc("GUILD_SUPPLIES_WITHDRAW_PRIOR_OP_UNRESOLVED_FMT",
            "An earlier withdrawal finished with unresolved movement (not this bank visit):\n%s")
            :format(text)
    end
    return text
end

--- Present unresolved bank-close settlement on a visible dialog surface.
-- Helper status text alone is not delivery: OnBankClosed can settle while the
-- review is still briefly shown, then hide/clear it before the player reads it.
-- Acknowledgement only — no movement, receipt, or handoff side effects.
-- A refused popup does not count as delivery: the notice is retained (bounded)
-- and retried from an existing UI lifecycle (bank open).
function Runtime:PresentUnresolvedQuickWithdrawSettlement(result, text)
    result = type(result) == "table" and result or {}
    local opKey = result.operationId ~= nil and tostring(result.operationId) or nil
    if opKey and UnresolvedWithdrawRecentHas(self, opKey) then
        return false
    end
    text = type(text) == "string" and text or self:FormatQuickWithdrawSettlement(result)
    local notice = {
        opKey = opKey,
        operationId = result.operationId,
        visitToken = result.visitToken,
        text = text,
    }
    local message = UnresolvedWithdrawBuildMessage(self, notice)
    local Dialogs = SF.SettingsUI and SF.SettingsUI.Dialogs
    if not (Dialogs and Dialogs.Confirm) then
        UnresolvedWithdrawRetainPending(self, notice)
        return false
    end
    local shown = Dialogs:Confirm(
        message,
        Loc("GUILD_SUPPLIES_WITHDRAW_UNRESOLVED_ACK", "OK"),
        nil
    )
    if shown then
        UnresolvedWithdrawClearPending(self, opKey)
        UnresolvedWithdrawRememberRecent(self, opKey)
        return true
    end
    -- Native StaticPopup_Show can return nil; keep unseen notice recoverable.
    UnresolvedWithdrawRetainPending(self, notice)
    return false
end

--- Retry unseen unresolved notices at an existing UI opportunity (bank open).
-- Rebuilds prior-visit labeling from current visit token; does not overwrite
-- current-visit status, drafts, or tokens. No timers or polling.
-- Multiple retained rows are combined into one SF_SETTINGS_CONFIRM acknowledgement:
-- native StaticPopup_Show reuses that key, so a synchronous series would replace
-- earlier messages and clear them as "delivered" while only the last stayed visible.
function Runtime:FlushPendingUnresolvedWithdrawNotices()
    local pending = self._unresolvedWithdrawPending
    if type(pending) ~= "table" or #pending < 1 then
        return
    end
    local snapshot = {}
    for i = 1, #pending do
        local notice = pending[i]
        if type(notice) == "table" then
            local opKey = notice.opKey
            if opKey == nil or not UnresolvedWithdrawRecentHas(self, opKey) then
                snapshot[#snapshot + 1] = notice
            end
        end
    end
    if #snapshot < 1 then
        return
    end
    if #snapshot == 1 then
        local notice = snapshot[1]
        self:PresentUnresolvedQuickWithdrawSettlement({
            operationId = notice.operationId,
            visitToken = notice.visitToken,
        }, notice.text)
        return
    end
    local parts = {}
    for i = 1, #snapshot do
        parts[#parts + 1] = UnresolvedWithdrawBuildMessage(self, snapshot[i])
    end
    local message = table.concat(parts, "\n\n")
    local Dialogs = SF.SettingsUI and SF.SettingsUI.Dialogs
    if not (Dialogs and Dialogs.Confirm) then
        return
    end
    local shown = Dialogs:Confirm(
        message,
        Loc("GUILD_SUPPLIES_WITHDRAW_UNRESOLVED_ACK", "OK"),
        nil
    )
    if not shown then
        -- Keep every unseen row pending for a later opportunity.
        return
    end
    for i = 1, #snapshot do
        local notice = snapshot[i]
        local opKey = notice and notice.opKey
        UnresolvedWithdrawClearPending(self, opKey)
        UnresolvedWithdrawRememberRecent(self, opKey)
    end
end

function Runtime:SetQuickWithdrawStatus(text, opts)
    opts = type(opts) == "table" and opts or {}
    -- Scope status to the visit/operation that produced it. A late settlement
    -- from an earlier bank visit must not overwrite a newer visit's feedback.
    local token = opts.visitToken
    if token ~= nil then
        -- Require an active matching visit token. Nil current token means the
        -- visit ended (or never started); reject stale writes.
        if self._quickWithdrawVisitToken == nil
            or tostring(token) ~= tostring(self._quickWithdrawVisitToken) then
            return
        end
        self._quickWithdrawStatusVisitToken = token
    end
    self._quickWithdrawStatus = text
    if self.review and self.review.Status and type(text) == "string" then
        self.review.Status:SetText(text)
    end
end

function Runtime:QuickWithdrawHasPositiveDraft(ctx)
    local WR = SF.ConsumablesWithdrawRuntime
    local GS = SF.GuildSupplies
    if not WR or not WR.craftDrafts or not ctx then return false end
    for k, v in pairs(WR.craftDrafts) do
        if (tonumber(v) or 0) > 0 then
            local recipe = ctx.recipes and ctx.recipes[tostring(k)]
            if recipe and GS and GS.RecipeAvailability
                and GS.RecipeAvailability(ctx.record, recipe) then
                return true
            end
        end
    end
    return false
end

function Runtime:SyncQuickWithdrawButton(actionRow, ctx, access)
    local WR = SF.ConsumablesWithdrawRuntime
    if not actionRow or not actionRow.Button then return end
    local busy = (WR and WR.IsBusy and WR.IsBusy())
        or self.depositWork or self.depositIntent
    local anyPositive = self:QuickWithdrawHasPositiveDraft(ctx)
    if busy or not anyPositive or (access and not access.canWithdraw) then
        actionRow.Button:Disable()
    else
        actionRow.Button:Enable()
    end
end

function Runtime:AppendQuickWithdrawSection(frame, y, index)
    local WR = SF.ConsumablesWithdrawRuntime
    if not WR or not WR.ShouldShowHelper then
        return y, index
    end
    local show, reason, ctx, access = WR.ShouldShowHelper()
    if not show and reason ~= "allowance_exhausted" then
        return y, index
    end
    if not ctx then
        return y, index
    end
    y = y + 8
    index = index + 1
    local header = self:AcquireRow(index)
    self:ApplyDepositRowLayout(header)
    header:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 0, -y)
    header.Text:SetText(Loc("GUILD_SUPPLIES_QUICK_WITHDRAW", "Quick Withdraw"))
    header.Text:Show()
    header.boundItemId = nil
    if header.IconButton then header.IconButton:Hide() end
    if header.Progress then header.Progress:Hide() end
    header.Edit:Hide()
    header.Edit:SetScript("OnEnterPressed", nil)
    header.Edit:SetScript("OnTextChanged", nil)
    header.Button:Hide()
    header.Button:SetScript("OnClick", nil)
    if header.GoalMet then header.GoalMet:Hide() end
    y = y + 22

    if type(self._quickWithdrawStatus) == "string" and self._quickWithdrawStatus ~= "" then
        index = index + 1
        local statusRow = self:AcquireRow(index)
        self:ApplyDepositRowLayout(statusRow)
        statusRow:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
        statusRow.Text:SetText(self._quickWithdrawStatus)
        statusRow.Text:Show()
        statusRow.boundItemId = nil
        if statusRow.IconButton then statusRow.IconButton:Hide() end
        if statusRow.Progress then statusRow.Progress:Hide() end
        statusRow.Edit:Hide()
        statusRow.Edit:SetScript("OnTextChanged", nil)
        statusRow.Button:Hide()
        statusRow.Button:SetScript("OnClick", nil)
        if statusRow.GoalMet then statusRow.GoalMet:Hide() end
        y = y + 22
    end

    if access and access.reason == "allowance_exhausted" then
        index = index + 1
        local note = self:AcquireRow(index)
        self:ApplyDepositRowLayout(note)
        note:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
        note.Text:SetText(Loc("GUILD_SUPPLIES_WITHDRAW_ALLOWANCE",
            "Daily withdrawal allowance exhausted."))
        note.Text:Show()
        note.boundItemId = nil
        if note.IconButton then note.IconButton:Hide() end
        if note.Progress then note.Progress:Hide() end
        note.Edit:Hide()
        note.Edit:SetScript("OnTextChanged", nil)
        note.Button:Hide()
        note.Button:SetScript("OnClick", nil)
        if note.GoalMet then note.GoalMet:Hide() end
        y = y + 22
        return y, index
    end

    local GS = SF.GuildSupplies
    local recipes = GS and GS.ListCampaignRecipes and GS.ListCampaignRecipes(ctx.record) or {}
    -- Reconcile UI drafts to the current visit/context and eligible recipes
    -- before binding rows so deleted/unavailable selections cannot hide.
    if WR.ReconcileCraftDrafts then
        WR.ReconcileCraftDrafts(ctx)
    elseif WR.EnsureDraftOwner then
        WR.EnsureDraftOwner()
    end
    local draftOwnerKey = WR.DraftOwnerFingerprint
        and WR.DraftOwnerFingerprint(WR.craftDraftOwner) or nil
    local maxRows = 512
    local actionRow = nil
    for i = 1, #recipes do
        if index >= maxRows then break end
        local recipe = recipes[i]
        local itemId = tonumber(recipe.itemId)
        local available = true
        if GS and GS.RecipeAvailability then
            available = GS.RecipeAvailability(ctx.record, {
                itemId = itemId,
                reagents = recipe.reagents,
            }) and true or false
        end
        index = index + 1
        local row = self:AcquireRow(index)
        -- Clear pooled deposit/withdraw handlers before rebinding.
        row.Button:SetScript("OnClick", nil)
        row.Edit:SetScript("OnEnterPressed", nil)
        row.Edit:SetScript("OnTextChanged", nil)
        -- Local Quick Withdraw geometry: expand name; craft count near right edge.
        self:ApplyQuickWithdrawItemRowLayout(row)
        row:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
        row.Text:Hide()
        if row.IconButton then
            row.IconButton:Show()
            if row.Icon then
                row.Icon:SetTexture(self:ItemIcon(itemId))
            end
            self:BindItemTooltip(row.IconButton, itemId)
        end
        if row.Progress then
            row.Progress:Show()
            local name = self:ItemName(itemId) or tostring(itemId)
            if not available then
                name = name .. " " .. Loc("GUILD_SUPPLIES_RECIPE_UNAVAILABLE_MARK", "(unavailable)")
            end
            row.Progress:SetText(name)
        end
        row.boundItemId = itemId
        row.Edit:Show()
        row.Edit:SetNumeric(true)
        local draftKey = tostring(itemId)
        local editing = row.Edit.HasFocus and row.Edit:HasFocus()
        -- Focused text survives only for the same draft key AND draft owner.
        -- After visit/context replacement, same-ID focus must not keep old text.
        if not (editing and row._qwDraftKey == draftKey
            and row._qwDraftOwnerKey == draftOwnerKey) then
            local draft = WR.craftDrafts and WR.craftDrafts[draftKey]
            row.Edit:SetText(tostring(draft or 0))
        end
        row._qwDraftKey = draftKey
        row._qwDraftOwnerKey = draftOwnerKey
        row._qwAvailable = available
        row.Edit:SetScript("OnTextChanged", function(edit)
            if not row._qwAvailable then return end
            local key = row._qwDraftKey
            if not key then return end
            local ownerNow = WR.DraftOwnerFingerprint
                and WR.DraftOwnerFingerprint(WR.craftDraftOwner) or nil
            if row._qwDraftOwnerKey ~= ownerNow then
                return
            end
            local n = tonumber(edit:GetText()) or 0
            if n < 0 then n = 0 end
            WR.craftDrafts = WR.craftDrafts or {}
            WR.craftDrafts[key] = math.floor(n)
            -- Enable/disable Withdraw immediately when craft counts change.
            if actionRow then
                self:SyncQuickWithdrawButton(actionRow, ctx, access)
            end
        end)
        row.Button:Hide()
        if row.GoalMet then
            if available then
                row.GoalMet:Hide()
            else
                row.GoalMet:SetText(Loc("GUILD_SUPPLIES_RECIPE_UNAVAILABLE_MARK", "(unavailable)"))
                row.GoalMet:Show()
                row.Edit:Hide()
            end
        end
        if not available then
            row.Edit:Disable()
        else
            row.Edit:Enable()
        end
        y = y + 26
    end

    index = index + 1
    actionRow = self:AcquireRow(index)
    -- Withdraw action uses deposit button geometry so the control stays in-panel.
    self:ApplyDepositRowLayout(actionRow)
    actionRow:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
    actionRow.Text:Hide()
    actionRow.boundItemId = nil
    if actionRow.IconButton then actionRow.IconButton:Hide() end
    if actionRow.Progress then actionRow.Progress:Hide() end
    actionRow.Edit:Hide()
    actionRow.Edit:SetScript("OnTextChanged", nil)
    if actionRow.GoalMet then actionRow.GoalMet:Hide() end
    actionRow.Button:Show()
    actionRow.Button:SetText(Loc("GUILD_SUPPLIES_WITHDRAW_BUTTON", "Withdraw"))
    self:SyncQuickWithdrawButton(actionRow, ctx, access)
    actionRow.Button:SetScript("OnClick", function()
        self:BeginQuickWithdraw()
    end)
    y = y + 26

    -- Pending trade handoff status / clear in the helper.
    local H = SF.ConsumablesTradeHandoff
    if H and H.PendingSnapshot then
        local totals = H.PendingSnapshot()
        local pendingAny = false
        for _ in pairs(totals) do pendingAny = true break end
        if pendingAny then
            index = index + 1
            local pending = self:AcquireRow(index)
            self:ApplyDepositRowLayout(pending)
            pending:SetPoint("TOPLEFT", frame.Child, "TOPLEFT", 8, -y)
            pending.Text:SetText(Loc("GUILD_SUPPLIES_TRADE_PENDING_SHORT",
                "Pending trade handoff active."))
            pending.Text:Show()
            pending.boundItemId = nil
            if pending.IconButton then pending.IconButton:Hide() end
            if pending.Progress then pending.Progress:Hide() end
            pending.Edit:Hide()
            pending.Edit:SetScript("OnTextChanged", nil)
            pending.Button:Show()
            pending.Button:SetText(Loc("GUILD_SUPPLIES_TRADE_CLEAR", "Clear"))
            pending.Button:Enable()
            pending.Button:SetScript("OnClick", function()
                if H.ClearPending then H.ClearPending() end
                self:RebuildReview()
            end)
            if pending.GoalMet then pending.GoalMet:Hide() end
            y = y + 26
        end
    end
    return y, index
end

function Runtime:BeginQuickWithdraw()
    local WR = SF.ConsumablesWithdrawRuntime
    if not WR or not WR.BeginWithdraw then return end
    local ctx = WR.CurrentContext and select(1, WR.CurrentContext()) or nil
    if WR.ReconcileCraftDrafts then
        WR.ReconcileCraftDrafts(ctx)
    end
    local selections = {}
    if WR.craftDrafts then
        for k, v in pairs(WR.craftDrafts) do
            local qty = tonumber(v) or 0
            if qty > 0 then
                selections[tostring(k)] = qty
            end
        end
    end
    local boundSelections = WR.CopyCraftSelections and WR.CopyCraftSelections(selections) or selections
    local function SettleHandler(result)
        result = type(result) == "table" and result or {}
        local text = self:FormatQuickWithdrawSettlement(result)
        -- Visit-scoped status may no-op for a prior visit or be cleared on the
        -- next open. Unresolved outcomes always use an independent visible
        -- acknowledgement so bank-close hide/clear cannot erase them.
        self:SetQuickWithdrawStatus(text, {
            visitToken = result.visitToken,
            operationId = result.operationId,
        })
        self:RebuildReview()
        if result.unresolved then
            self:PresentUnresolvedQuickWithdrawSettlement(result, text)
        end
    end
    local function StartWithdraw(opts)
        opts = opts or {}
        opts.onSettle = SettleHandler
        local ok, err, plan = WR.BeginWithdraw(boundSelections, opts)
        if ok then
            self:RebuildReview()
            return true
        end
        return false, err, plan
    end
    local ok, err, detail = StartWithdraw({})
    if ok then
        return
    end
    if err == "shortage" and detail and SF.SettingsUI and SF.SettingsUI.Dialogs then
        local Dialogs = SF.SettingsUI.Dialogs
        -- BeginWithdraw returns the full preview on shortage. Do not use
        -- `fn and fn(...)` — that collapses multi-returns so preview becomes nil.
        local preview = detail
        if type(detail) == "table" and detail.plan == nil and WR.PreviewWithdrawPlan then
            local _, _, refreshed = WR.PreviewWithdrawPlan(boundSelections, {})
            if type(refreshed) == "table" then
                preview = refreshed
            end
        end
        local plan = (preview and preview.plan) or detail
        local ctx = preview and preview.ctx
        local lines = {
            Loc("GUILD_SUPPLIES_WITHDRAW_SHORTAGE_TITLE",
                "There aren’t enough reagents to fulfill your request."),
        }
        for i = 1, #(plan.shortages or {}) do
            local s = plan.shortages[i]
            local name = self:ItemName(s.itemId) or tostring(s.itemId)
            lines[#lines + 1] = string.format("%s: %d / %d (missing %d)",
                name, s.available, s.requested, s.missing)
        end
        local shortageFingerprint = table.concat(lines, "\n")
        local takeMap = (plan and plan.take) or {}
        -- Bind the confirmation to the bank visit that opened it. A retained
        -- popup callback after close/reopen must not validate or admit into a
        -- later visit, and must not overwrite that visit's status.
        local originVisitToken = self._quickWithdrawVisitToken
        local bound = {
            guildKey = ctx and ctx.guildKey,
            datasetId = ctx and ctx.datasetId,
            campaignId = ctx and ctx.campaignId,
            bankTab = ctx and ctx.bankTab,
            generation = ctx and ctx.generation,
            selections = WR.CopyCraftSelections and WR.CopyCraftSelections(boundSelections) or boundSelections,
            recipeFingerprints = (preview and preview.recipeFingerprints) or {},
            requested = (preview and preview.requested and WR.CopyStringKeyQtyMap)
                and WR.CopyStringKeyQtyMap(preview.requested) or {},
            take = WR.CopyStringKeyQtyMap and WR.CopyStringKeyQtyMap(takeMap) or takeMap,
            shortagesFingerprint = shortageFingerprint,
            visitToken = originVisitToken,
        }
        if Dialogs.ConfirmChoice then
            Dialogs:ConfirmChoice(
                shortageFingerprint,
                Loc("GUILD_SUPPLIES_WITHDRAW_ANYWAY", "Withdraw anyway"),
                Loc("GUILD_SUPPLIES_WITHDRAW_EDIT", "Edit quantities"),
                function()
                    local token = bound.visitToken
                    if token == nil
                        or self._quickWithdrawVisitToken == nil
                        or tostring(token) ~= tostring(self._quickWithdrawVisitToken) then
                        -- Different (or ended) visit: reject before validation /
                        -- admission. Any scoped write would no-op on the new visit.
                        return
                    end
                    local valid = WR.QuickWithdrawConfirmationStillValid
                        and WR.QuickWithdrawConfirmationStillValid(bound)
                    if not valid then
                        self:SetQuickWithdrawStatus(Loc("GUILD_SUPPLIES_REASON_STALE_HANDLE",
                            "the page is out of date — refresh and try again"), {
                            visitToken = token,
                        })
                        self:RebuildReview()
                        return
                    end
                    local freshOk, freshErr = StartWithdraw({
                        allowPartial = true,
                        acceptedTake = bound.take,
                    })
                    if not freshOk then
                        self:SetQuickWithdrawStatus(Loc("GUILD_SUPPLIES_WITHDRAW_BLOCKED",
                            "Withdraw blocked: %s"):format(tostring(freshErr or "unknown")), {
                            visitToken = token,
                        })
                        self:RebuildReview()
                    end
                end,
                function()
                    -- Edit quantities: preserve craft drafts; no movement.
                end,
                function()
                    -- Escape / Cancel: preserve craft drafts; no movement.
                end
            )
        end
        return
    end
    self:SetQuickWithdrawStatus(Loc("GUILD_SUPPLIES_WITHDRAW_BLOCKED",
        "Withdraw blocked: %s"):format(tostring(err or "unknown")), {
        visitToken = self._quickWithdrawVisitToken,
    })
end

function Runtime:Commit(profile, token, events)
    local sync = SF.LootHelperSync
    local ok, err
    if sync and sync.CommitConsumablesEvents then
        ok, err = sync:CommitConsumablesEvents(profile, token, events)
    else
        ok, err = SF.Consumables.CommitEvents(profile, token, events)
    end
    if not ok and err then
        Warn(err)
    end
    return ok, err
end

function Runtime:NextToken(kind)
    self.tokenSeq = (self.tokenSeq or 0) + 1
    local who = self:SelfId()
    if type(who) ~= "string" or who == "" then
        who = "player"
    end
    return string.format("%s-%s-%s-%d", kind, who, tostring(GetTime and GetTime() or self.tokenSeq), self.tokenSeq)
end

function Runtime:CancelDepositWork()
    local hadWork = self.depositWork ~= nil
    self.depositContinueGen = (self.depositContinueGen or 0) + 1
    if hadWork then
        self:FinalizeDepositWork()
        -- Cancellation stops future cursor work, but still settles any slot
        -- increases already observed under the captured transaction context.
        if self.depositIntent and (tonumber(self.depositIntent.bestActual) or 0) > 0 then
            self:FinishDeposit(true)
        end
    end
    if hadWork then
        self:CompleteDeferredProfileDeletes()
    end
end

function Runtime:ScheduleDepositContinue(delay)
    self.depositContinueGen = (self.depositContinueGen or 0) + 1
    local gen = self.depositContinueGen
    delay = tonumber(delay) or 0
    if delay < 0 then delay = 0 end
    if C_Timer and C_Timer.After then
        C_Timer.After(delay, function()
            if self.depositContinueGen ~= gen then return end
            self:PlaceNextDeposit()
        end)
        return
    end
    self:PlaceNextDeposit()
end

function Runtime:DepositConfigStillValid(work)
    if type(work) ~= "table" then return false end
    local C = SF.Consumables
    local profile = work.profile
    if type(profile) ~= "table" then
        profile = self:ProfileById(work.profileId)
    end
    if not profile or not C then return false end
    local cfg = C.Ensure(profile)
    if (tonumber(cfg.configSeq) or 0) ~= (tonumber(work.configSeq) or 0) then
        return false
    end
    if tonumber(cfg.bankTab) ~= tonumber(work.tab) then
        return false
    end
    local itemId = work.line and tonumber(work.line.itemId) or tonumber(work.itemId)
    if work.requested == true and itemId and not C.IsRequested(profile, itemId) then
        return false
    end
    return true
end

function Runtime:FinalizeDepositWork()
    local work = self.depositWork
    self.depositWork = nil
    if type(work) ~= "table" or (tonumber(work.placed) or 0) <= 0 then
        Warn("Could not deposit into the configured guild bank tab.")
        self:CompleteDeferredProfileDeletes()
        return
    end
    local line = work.line
    self.depositIntent = {
        itemId = line.itemId,
        tab = work.tab,
        observedTab = work.observedTab or work.tab,
        guildGuid = work.guildGuid,
        generation = work.generation,
        configSeq = work.configSeq,
        requested = work.requested == true,
        intended = work.intended - (tonumber(work.remaining) or 0),
        beforeTab = work.beforeTab,
        beforeBags = work.beforeBags,
        places = work.places,
        bestActual = tonumber(work.bestActual) or 0,
        token = self:NextToken("deposit"),
        profileId = work.profileId,
        profile = work.profile,
    }
    self:ObserveDepositIntent(self.depositIntent)
    if self.depositTimer and self.depositTimer.Cancel then
        self.depositTimer:Cancel()
    end
    if C_Timer and C_Timer.NewTimer then
        self.depositTimer = C_Timer.NewTimer(1.5, function()
            self.depositTimer = nil
            self:FinishDeposit(true)
        end)
    end
end

function Runtime:ObserveDepositIntent(intent)
    if type(intent) ~= "table" then return 0 end
    local guild = self:CurrentGuild()
    if not (guild and intent.guildGuid and guild.guid == intent.guildGuid) then
        return tonumber(intent.bestActual) or 0
    end
    local placedSlots = intent.places
    if type(placedSlots) ~= "table" then return tonumber(intent.bestActual) or 0 end
    local actual = 0
    for i = 1, #placedSlots do
        local row = placedSlots[i]
        if type(row) == "table" then
            local after = self:SlotItemCount(intent.tab, row.slot, intent.itemId)
            local increase = after - (tonumber(row.before) or 0)
            if increase > (tonumber(row.observedIncrease) or 0) then
                row.observedIncrease = increase
                row.after = (tonumber(row.before) or 0) + increase
            end
            actual = actual + math.max(0, tonumber(row.observedIncrease) or 0)
        end
    end
    intent.bestObservedSlots = math.min(actual, tonumber(intent.intended) or actual)
    return intent.bestObservedSlots
end

function Runtime:VerifyDepositIntent(intent)
    if type(intent) ~= "table" then return 0, nil end
    self:ScanBags()
    self:ObserveDepositIntent(intent)
    local Workflow = SF.ConsumablesWorkflow
    if not Workflow then return 0, nil end
    local guild = self:CurrentGuild()
    local afterTab = (self:TabItemCounts(intent.tab)[intent.itemId]) or 0
    local afterBags = (self.bagCounts and self.bagCounts[intent.itemId]) or 0
    return Workflow.InterpretDeposit({
        guildOk = guild and intent.guildGuid and guild.guid == intent.guildGuid,
        configuredTab = intent.tab,
        observedTab = intent.observedTab or intent.tab,
        intendedQty = intent.intended,
        beforeTab = intent.beforeTab,
        afterTab = afterTab,
        beforeBags = intent.beforeBags,
        afterBags = afterBags,
        placedSlots = intent.places,
    })
end

local MAX_DEPOSIT_LOCK_WAITS = 20

function Runtime:PlaceNextDeposit()
    local work = self.depositWork
    if type(work) ~= "table" then return end
    if not self:DepositConfigStillValid(work) then
        -- Stop future movement, then settle confirmed placements against the
        -- immutable profile/guild/tab/generation captured at start.
        self.depositContinueGen = (self.depositContinueGen or 0) + 1
        self:FinalizeDepositWork()
        Warn("Raid supplies configuration changed during the deposit.")
        if self.depositIntent and (tonumber(self.depositIntent.bestActual) or 0) > 0 then
            self:FinishDeposit(true)
        end
        return
    end
    local container = C_Container
    if not container or not PickupGuildBankItem then
        self:FinalizeDepositWork()
        return
    end
    local remaining = tonumber(work.remaining) or 0
    local placed = tonumber(work.placed) or 0
    local stacks = work.stacks
    local targets = work.targets
    if remaining <= 0 or placed >= MAX_DEPOSIT_PLACES or type(stacks) ~= "table" or type(targets) ~= "table" then
        self:FinalizeDepositWork()
        return
    end
    local stackIndex = tonumber(work.stackIndex) or 1
    local stackLeft = tonumber(work.stackLeft)
    while stackIndex <= #stacks do
        local stack = stacks[stackIndex]
        if stackLeft == nil then
            stackLeft = tonumber(stack and stack.count) or 0
        end
        if stackLeft > 0 and remaining > 0 and placed < MAX_DEPOSIT_PLACES then
            local take = math.min(remaining, stackLeft)
            local target = targets[placed + 1]
            if not target or take <= 0 then
                break
            end
            if type(target.room) == "number" and take > target.room then
                take = target.room
            end
            if take <= 0 then
                break
            end
            -- One place per frame: Retail can lock the source slot until the
            -- server confirms. Residual targets continue on the next tick.
            local info = container.GetContainerItemInfo and container.GetContainerItemInfo(stack.bag, stack.slot)
            if type(info) == "table" and info.isLocked then
                work.lockWaits = (tonumber(work.lockWaits) or 0) + 1
                if work.lockWaits > MAX_DEPOSIT_LOCK_WAITS then
                    self:FinalizeDepositWork()
                    return
                end
                self:ScheduleDepositContinue(0.1)
                return
            end
            work.lockWaits = 0
            -- Continuations (and any later place) can race other bank activity or
            -- a tab change. Recheck before touching the bag stack so a failed
            -- target cannot swap a foreign bank item onto the cursor.
            do
                local ready = self:ConfiguredBankTabReady({ bankTab = work.tab })
                local link = GetGuildBankItemLink and GetGuildBankItemLink(work.tab, target.slot)
                local C = SF.Consumables
                local slotItem = link and C and C.ItemIdFromText and C.ItemIdFromText(link) or nil
                local itemId = tonumber(work.line.itemId)
                local maxStack = self:ItemStackLimit(itemId)
                local current = self:SlotItemCount(work.tab, target.slot, itemId)
                local empty = link == nil
                local sameRoom = slotItem == itemId and maxStack and (maxStack - current) >= take
                if not ready or (not empty and not sameRoom) then
                    self:FinalizeDepositWork()
                    return
                end
                if type(target.room) == "number" and not empty then
                    local liveRoom = maxStack - current
                    if liveRoom < take then
                        take = liveRoom
                    end
                    if take <= 0 then
                        self:FinalizeDepositWork()
                        return
                    end
                end
            end
            -- Skip soulbound stacks (or BoE that later bound) without advancing
            -- remaining or touching the cursor.
            local skipBound = false
            if C_Item and C_Item.IsBound and ItemLocation and ItemLocation.CreateFromBagAndSlot then
                local loc = ItemLocation:CreateFromBagAndSlot(stack.bag, stack.slot)
                if loc and C_Item.IsBound(loc) then
                    skipBound = true
                end
            end
            if skipBound then
                stackIndex = stackIndex + 1
                stackLeft = nil
                work.stackIndex = stackIndex
                work.stackLeft = nil
            else
                -- Recheck on every continuation immediately before source pickup.
                -- Never clear or move a cursor payload supplied by the player.
                if not self:DepositCursorEmpty() then
                    Warn("Put down the cursor item before depositing raid supplies.")
                    self:CancelDepositWork()
                    return
                end
                if take < stackLeft and container.SplitContainerItem then
                    container.SplitContainerItem(stack.bag, stack.slot, take)
                elseif container.PickupContainerItem then
                    container.PickupContainerItem(stack.bag, stack.slot)
                end
                if self:CursorItemId() ~= tonumber(work.line.itemId) then
                    -- Nothing on the cursor: picking the bank slot would withdraw it.
                    self:FinalizeDepositWork()
                    return
                end
                work.places[#work.places + 1] = {
                    slot = target.slot,
                    before = self:SlotItemCount(work.tab, target.slot, work.line.itemId),
                }
                PickupGuildBankItem(work.tab, target.slot)
                remaining = remaining - take
                stackLeft = stackLeft - take
                placed = placed + 1
                work.remaining = remaining
                work.placed = placed
                work.stackIndex = stackIndex
                work.stackLeft = stackLeft
                if remaining > 0 and placed < MAX_DEPOSIT_PLACES and (stackLeft > 0 or stackIndex < #stacks) then
                    self:ScheduleDepositContinue(0)
                    return
                end
                self:FinalizeDepositWork()
                return
            end
        else
            stackIndex = stackIndex + 1
            stackLeft = nil
            work.stackIndex = stackIndex
            work.stackLeft = nil
        end
    end
    self:FinalizeDepositWork()
end

function Runtime:BeginDeposit(line, collected)
    local C = SF.Consumables
    local Routing = SF.ConsumablesRouting
    local profile = collected and collected.profile
    local current = self:AccountingProfile()
    local profileId = profile and (profile.GetProfileId and profile:GetProfileId() or profile._profileId)
    local currentId = current and (current.GetProfileId and current:GetProfileId() or current._profileId)
    if not profileId or profileId ~= currentId then
        Warn("Raid supplies profile changed. Review the donation again.")
        self:RebuildReview()
        return
    end
    if not self:DepositCursorEmpty() then
        Warn("Put down the cursor item before depositing raid supplies.")
        return
    end
    -- Recompute live bank access at click time; the review model can be stale.
    local access = self:BankAccess(profile)
    local usable = Routing and Routing.GuildBankUsable(access) or false
    if not usable then
        if access and access.reason == "wrong_tab" then
            Warn("Open the configured guild bank tab to deposit.")
        elseif access and access.reason == "no_permission" then
            Warn("You cannot deposit to the configured guild bank tab.")
        elseif access and access.reason == "tab_full" then
            Warn("The configured guild bank tab is full.")
        elseif access and access.reason == "wrong_guild" then
            Warn("Open the configured guild bank to deposit.")
        else
            Warn("No Guild Bank donation path is available.")
        end
        return
    end
    local have = (self.bagCounts and self.bagCounts[line.itemId]) or 0
    local ok, err = C.RevalidateDonation(profile, line, {
        guildBankUsable = usable,
    }, have)
    if not ok then
        Warn(err or "Review the donation again.")
        return
    end
    if InCombat() then
        Warn("Leave combat before moving raid supplies.")
        return
    end
    local cfg = C.Ensure(profile)
    local tab = cfg.bankTab
    local container = C_Container
    if not tab or not container or not PickupGuildBankItem then
        Warn("The configured guild bank tab is not available.")
        return
    end
    local tabReady, observedTab = self:ConfiguredBankTabReady(cfg)
    if not tabReady then
        Warn("Open the configured guild bank tab to deposit.")
        return
    end
    if self.depositIntent or self.depositWork then
        Warn("A deposit is already in progress.")
        return
    end
    local WR = SF.ConsumablesWithdrawRuntime
    if WR and WR.IsBusy and WR.IsBusy() then
        Warn("Finish the quick withdraw before depositing raid supplies.")
        return
    end
    local beforeTab = (self:TabItemCounts(tab)[line.itemId]) or 0
    local beforeBags = have
    local stacks = (self.bagStacks and self.bagStacks[line.itemId]) or {}
    local targets = self:DepositTargets(tab, line.itemId, MAX_DEPOSIT_PLACES)
    self:CancelDepositWork()
    self.depositWork = {
        line = line,
        profile = profile,
        profileId = profileId,
        tab = tab,
        observedTab = observedTab or tab,
        guildGuid = cfg.guild and cfg.guild.guid or nil,
        generation = cfg.generation,
        configSeq = tonumber(cfg.configSeq) or 0,
        requested = C.IsRequested(profile, line.itemId) == true,
        intended = line.quantity,
        remaining = line.quantity,
        beforeTab = beforeTab,
        beforeBags = beforeBags,
        places = {},
        placed = 0,
        stacks = stacks,
        stackIndex = 1,
        stackLeft = nil,
        targets = targets,
        lockWaits = 0,
    }
    self:PlaceNextDeposit()
end

function Runtime:FinishDeposit(fromTimer)
    local intent = self.depositIntent
    if not intent then return end
    local profile = self:ProfileById(intent.profileId)
    local C = SF.Consumables
    local Workflow = SF.ConsumablesWorkflow
    if not profile or not C or not Workflow then
        self.depositIntent = nil
        if self.depositTimer and self.depositTimer.Cancel then
            self.depositTimer:Cancel()
            self.depositTimer = nil
        end
        Debug("Warn", "Skipped deposit commit because profile %s is gone", tostring(intent.profileId))
        self:CompleteDeferredProfileDeletes()
        return
    end
    local actual, reason = self:VerifyDepositIntent(intent)
    if reason == "wrong_guild" or reason == "wrong_tab" then
        self.depositIntent = nil
        if self.depositTimer and self.depositTimer.Cancel then
            self.depositTimer:Cancel()
            self.depositTimer = nil
        end
        Warn("That deposit was not in the configured guild bank tab.")
        self:CompleteDeferredProfileDeletes()
        return
    end
    if actual > (intent.bestActual or 0) then
        intent.bestActual = actual
    end
    local action = Workflow.DepositDisposition(intent.bestActual, intent.intended, fromTimer)
    if action == "wait" then
        return
    end
    self.depositIntent = nil
    if self.depositTimer and self.depositTimer.Cancel then
        self.depositTimer:Cancel()
        self.depositTimer = nil
    end
    if action == "drop" then
        self:CompleteDeferredProfileDeletes()
        return
    end
    actual = intent.bestActual or actual
    -- Issue #366 PR2: deposit assistant no longer creates CONSUMABLE_DONATION
    -- events. Guild Bank transaction observation/verification is authoritative.
    -- Successful deposits stay silent in normal chat (user-visible messaging is
    -- opt-in). Diagnostics only go through SF.Debug.
    if actual < intent.intended then
        Debug("Info", "deposit settled partial actual=%s intended=%s; credit awaits Guild Bank verification",
            tostring(actual), tostring(intent.intended))
    elseif actual > 0 then
        Debug("Info", "deposit settled actual=%s; credit awaits Guild Bank verification", tostring(actual))
    end
    self:CompleteDeferredProfileDeletes()
end

function Runtime:DepositCursorEmpty()
    -- A nil item ID is not proof of emptiness: spell/money payloads and item
    -- payloads with unresolved IDs must not reach the item-moving APIs either.
    return type(GetCursorInfo) == "function" and GetCursorInfo() == nil
end

function Runtime:CursorItemId()
    if type(GetCursorInfo) ~= "function" then return nil end
    local kind, itemId, link = GetCursorInfo()
    if kind ~= "item" then return nil end
    local C = SF.Consumables
    return tonumber(itemId) or (C and C.ItemIdFromText(link))
end

function Runtime:HideReviewForBankLifecycle()
    if self.review and self.review.IsShown and self.review:IsShown() then
        self.review:Hide()
    end
end

function Runtime:IsConfiguredBankTabActive()
    local C = SF.Consumables
    local profile = self:AccountingProfile()
    if not C or not profile then return false end
    local cfg = C.Ensure(profile)
    return self:ConfiguredBankTabReady(cfg) and true or false
end

-- Keep the standalone Raid Supplies window aligned with Guild Bank open/close
-- and the configured deposit tab. Leaving the configured tab is lifecycle hide,
-- not user dismissal, so auto-review may run again when that tab returns.
function Runtime:SyncReviewWithGuildBank()
    if not self.bankOpen then
        self:HideReviewForBankLifecycle()
        return
    end
    if not self:IsConfiguredBankTabActive() then
        self:HideReviewForBankLifecycle()
        self.autoReviewedThisOpen = false
        return
    end
    self:MaybeAutoReview()
    if self.review and self.review.IsShown and self.review:IsShown() then
        self:RebuildReview()
    end
end

function Runtime:OnBankOpened()
    local first = not self.bankOpen
    self.bankOpen = true
    if first then
        self.autoReviewedThisOpen = false
        -- Fresh visit: do not reuse prior manual quantity overrides or prior
        -- visit status. Rotate the visit token so a late settle from the prior
        -- visit cannot overwrite this visit's feedback.
        self.qtyOverrides = {}
        self._quickWithdrawVisitSeq = (tonumber(self._quickWithdrawVisitSeq) or 0) + 1
        self._quickWithdrawVisitToken = "visit:" .. tostring(self._quickWithdrawVisitSeq)
        self._quickWithdrawStatus = nil
        self._quickWithdrawStatusVisitToken = nil
        if self.review and self.review.Status then
            self.review.Status:SetText("")
        end
        -- Banner-initiated tab selection must run before SyncReviewWithGuildBank
        -- so BankAccess can see the configured tab as usable when appropriate.
        self:ConsumeBannerBankNavigation()
        -- Bind draft ownership to this visit. Idle close already cleared drafts;
        -- EnsureDraftOwner also drops stale drafts if identity changed mid-session.
        local WROpen = SF.ConsumablesWithdrawRuntime
        if WROpen and WROpen.EnsureDraftOwner then
            WROpen.EnsureDraftOwner()
        end
    elseif self.bannerBankNav then
        -- Duplicate open signal while already open: never select twice.
        self:CancelBannerBankNavigation("duplicate_open")
    end
    self:WatchGuildBankFrame()
    self:RefreshReminder()
    self:SyncReviewWithGuildBank()
    -- Retry unseen unresolved notices after visit token/status reset so a
    -- refused earlier popup can surface with prior-operation labeling without
    -- overwriting this visit's drafts or status.
    self:FlushPendingUnresolvedWithdrawNotices()
end

function Runtime:OnBankClosed()
    self.autoReviewedThisOpen = false
    if self.bannerBankNav then
        self:CancelBannerBankNavigation("bank_closed")
    end
    if self.depositWork then
        self:CancelDepositWork()
    elseif self.depositIntent then
        self:ObserveDepositIntent(self.depositIntent)
        if (tonumber(self.depositIntent.bestActual) or 0) > 0 then
            self:FinishDeposit(true)
        end
    end
    local WR = SF.ConsumablesWithdrawRuntime
    if WR and WR.OnBankClosed then
        WR.OnBankClosed()
    end
    -- Craft drafts are bank-visit scoped (#457). Clear UI drafts at the actual
    -- close boundary; captured in-flight work.selections remain on the work.
    -- Do not ClearDrafts from late StopWork — that path is owner-scoped.
    if WR then
        if WR.ClearDrafts then
            WR.ClearDrafts()
        end
        WR.craftDraftOwner = nil
    end
    self.bankOpen = false
    -- Quantity overrides end with the visit. Keep the visit token while closed
    -- so a settle-while-closed callback can still publish originating-operation
    -- status; the next OnBankOpened rotates the token and clears status.
    self.qtyOverrides = {}
    self:HideReviewForBankLifecycle()
    self:RefreshReminder()
end

function Runtime:MaybeAutoReview()
    if self.autoReviewedThisOpen then return end
    local Routing = SF.ConsumablesRouting
    if not SF.Consumables or not Routing then return end

    -- #457: Quick Withdraw can open the helper without depositable items,
    -- deposit permission, or free bank slots. Deposit reminder preference does
    -- not suppress withdrawal visibility when withdraw access + recipes exist.
    local WR = SF.ConsumablesWithdrawRuntime
    local withdrawShow = WR and WR.ShouldShowHelper and select(1, WR.ShouldShowHelper())
    if withdrawShow then
        self.autoReviewedThisOpen = true
        self:ShowReview()
        return
    end

    if not self:RemindersEnabled() then
        self.autoReviewedThisOpen = true
        return
    end
    local collected = self:Collect()
    if not collected then return end
    -- Carried requested items remain eligible even when every finite goal is
    -- already complete (display-only rows, no deposit controls).
    local carries = collected.plan and collected.plan.lines and #collected.plan.lines > 0
    if not carries then return end
    if not Routing.HasActionablePath(collected.usable) then return end
    self.autoReviewedThisOpen = true
    self:ShowReview()
end

function Runtime:OnProfileChanged(profile)
    local id = nil
    if type(profile) == "table" then
        if profile.GetProfileId then
            id = profile:GetProfileId()
        else
            id = profile._profileId
        end
    end
    if id ~= nil and id == self._seenProfileId then
        self:RefreshReminder()
        -- Same profile id: consumables config edits are covered by
        -- Consumables.RegisterUIListener. Still nudge the bank-log observer so
        -- an ineligible open → later activation path is not missed when the
        -- active profile pointer is refreshed without an id change.
        if SF.ConsumablesBankLog and SF.ConsumablesBankLog.OnProfileMaybeChanged then
            SF.ConsumablesBankLog:OnProfileMaybeChanged()
        end
        return
    end
    self._seenProfileId = id
    self:CancelBannerBankNavigation("profile_changed")
    if self.review then
        self.review:Hide()
    end
    self.qtyOverrides = {}
    self:RefreshReminder()
    if SF.ConsumablesBankLog and SF.ConsumablesBankLog.OnProfileMaybeChanged then
        SF.ConsumablesBankLog:OnProfileMaybeChanged()
    end
end

function Runtime:OnEvent(event, arg1)
    if event == "PLAYER_REGEN_ENABLED" then
        if self.mobileButtonPending then
            self:SyncMobileButton()
        end
        if self.reviewRefreshPending then
            self.reviewRefreshPending = nil
            self:RefreshReminder()
            if self.bankOpen then
                self:SyncReviewWithGuildBank()
            elseif self.review and self.review:IsShown() then
                self:RebuildReview()
            end
        elseif self.bannerMobilePending or self.reminderShown then
            self:RefreshReminder()
        end
        return
    end
    if event == "BAG_UPDATE_DELAYED" or event == "GROUP_ROSTER_UPDATE" then
        if event == "BAG_UPDATE_DELAYED" and self.depositWork then
            local work = self.depositWork
            local attempted = (tonumber(work.intended) or 0) - (tonumber(work.remaining) or 0)
            local verified = self:VerifyDepositIntent({
                guildGuid = work.guildGuid, tab = work.tab, observedTab = work.observedTab,
                itemId = work.line and work.line.itemId, places = work.places,
                intended = attempted, beforeTab = work.beforeTab, beforeBags = work.beforeBags,
            })
            if verified > (tonumber(work.bestActual) or 0) then work.bestActual = verified end
        elseif event == "BAG_UPDATE_DELAYED" and self.depositIntent then
            self:FinishDeposit(false)
        end
        local WR = SF.ConsumablesWithdrawRuntime
        if event == "BAG_UPDATE_DELAYED" and WR and WR.OnBagOrBankUpdate then
            WR.OnBagOrBankUpdate()
        end
        if InCombat() then
            self.reviewRefreshPending = true
            return
        end
        self:RefreshReminder()
        if self.bankOpen then
            self:SyncReviewWithGuildBank()
        elseif self.review and self.review:IsShown() then
            self:RebuildReview()
        end
    elseif event == "SPELL_UPDATE_COOLDOWN" then
        -- Does not fire when a cooldown ends; use it to (re)arm the one-shot expiry watch.
        local spellId = tonumber(arg1)
        if spellId ~= nil and spellId ~= MOBILE_BANKING_SPELL_ID then
            return
        end
        if InCombat() then
            self.reviewRefreshPending = true
            return
        end
        self:RefreshReminder()
    elseif event == "ITEM_DATA_LOAD_RESULT" then
        local itemId = tonumber(arg1)
        if itemId then
            self.pendingItemLoads[itemId] = nil
        end
    elseif event == "GUILDBANKFRAME_OPENED" then
        self:OnBankOpened()
    elseif event == "GUILDBANKFRAME_CLOSED" then
        self:OnBankClosed()
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" then
        if Enum and Enum.PlayerInteractionType and arg1 == Enum.PlayerInteractionType.GuildBanker then
            self:OnBankOpened()
        end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        if Enum and Enum.PlayerInteractionType and arg1 == Enum.PlayerInteractionType.GuildBanker then
            self:OnBankClosed()
        end
    elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
        if self.depositWork then
            -- Capture confirmed slot increases even while more cursor work is
            -- pending; cancellation must not erase those observations.
            local work = self.depositWork
            local shadow = {
                guildGuid = work.guildGuid, tab = work.tab, observedTab = work.observedTab,
                itemId = work.line and work.line.itemId, places = work.places,
                intended = (tonumber(work.intended) or 0) - (tonumber(work.remaining) or 0),
                beforeTab = work.beforeTab, beforeBags = work.beforeBags,
            }
            local verified = self:VerifyDepositIntent(shadow)
            if verified > (tonumber(work.bestActual) or 0) then work.bestActual = verified end
        elseif self.depositIntent then
            self:FinishDeposit(false)
        end
        local WR = SF.ConsumablesWithdrawRuntime
        if WR and WR.OnBagOrBankUpdate then
            WR.OnBagOrBankUpdate()
        end
        -- Always resync after deposit bookkeeping. Tab changes during an
        -- in-flight deposit or confirmation intent still take this event, and
        -- skipping lifecycle sync can leave the review visible on the wrong tab.
        if InCombat() then
            self.reviewRefreshPending = true
            return
        end
        self:RefreshReminder()
        if self.bankOpen then
            self:SyncReviewWithGuildBank()
        elseif self.review and self.review:IsShown() then
            self:RebuildReview()
        end
    end
end

function Runtime:Init()
    if self.frame then return end
    self.qtyOverrides = {}
    self.pendingItemLoads = {}
    self.bagCounts = {}
    self.bagStacks = {}
    self.bannerBankNav = nil
    local frame = CreateFrame("Frame")
    self.frame = frame
    frame:SetScript("OnEvent", function(_, event, ...)
        self:OnEvent(event, ...)
    end)
    TryRegister(frame, "BAG_UPDATE_DELAYED")
    TryRegister(frame, "GROUP_ROSTER_UPDATE")
    TryRegister(frame, "SPELL_UPDATE_COOLDOWN")
    TryRegister(frame, "ITEM_DATA_LOAD_RESULT")
    TryRegister(frame, "GUILDBANKFRAME_OPENED")
    TryRegister(frame, "GUILDBANKFRAME_CLOSED")
    TryRegister(frame, "GUILDBANKBAGSLOTS_CHANGED")
    TryRegister(frame, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
    TryRegister(frame, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
    TryRegister(frame, "PLAYER_REGEN_ENABLED")
    self:EnsureItemIconWatch()
    if SF.Consumables and SF.Consumables.RegisterUIListener then
        local reviewUiQueued = false
        SF.Consumables.RegisterUIListener(function()
            if InCombat() then
                self.reviewRefreshPending = true
                return
            end
            if reviewUiQueued then return end
            reviewUiQueued = true
            local function run()
                reviewUiQueued = false
                if InCombat() then
                    self.reviewRefreshPending = true
                    return
                end
                self:RefreshReminder()
                if self.bankOpen then
                    self:SyncReviewWithGuildBank()
                elseif self.review and self.review.IsShown and self.review:IsShown() then
                    self:RebuildReview()
                end
            end
            if C_Timer and C_Timer.After then
                C_Timer.After(0, run)
            else
                run()
            end
        end)
    end
    if SF.SettingsStore and SF.SettingsStore.RegisterCallback then
        SF.SettingsStore:RegisterCallback("lootHelper.showRaidSupplyReminders", function()
            self:RefreshReminder()
        end)
    end
    if C_Timer and C_Timer.After then
        C_Timer.After(0, function()
            self:WatchWindow()
            self:RefreshReminder()
        end)
    end
    self:CompleteDeferredProfileDeletes()
    if SF.ConsumablesBankLog and SF.ConsumablesBankLog.Init then
        SF.ConsumablesBankLog:Init()
    end
    Debug("Info", "Raid Consumables runtime initialized")
end
