-- Guild Supplies campaign lifecycle, archives, bank-context capture (#386 Part 2B).
-- Live bank observer / donation writer remains legacy Consumables until #389.
local addonName, SF = ...

SF.GuildSupplies = SF.GuildSupplies or {}
local GS = SF.GuildSupplies

GS.MAX_CAMPAIGNS = 64
GS.MAX_CONTEXT_ANCHORS = 16
GS.CAMPAIGN_TARGET_KEY = "campaign:lifecycle"
GS.KIND = GS.KIND or {}
GS.KIND.START_CAMPAIGN = "start-campaign"

local function DebugInfo(fmt, ...)
    if SF.Debug and SF.Debug.Info and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
        SF.Debug:Info("GUILD_SUPPLIES", fmt, ...)
    end
end

local function DebugWarn(fmt, ...)
    if SF.Debug and SF.Debug.Warn and SF.Debug.IsEnabled and SF.Debug:IsEnabled() then
        SF.Debug:Warn("GUILD_SUPPLIES", fmt, ...)
    end
end

local function Loc(key, default)
    if SF.LocaleText then
        return SF.LocaleText(key, default)
    end
    return default or key
end

local function ServerTime()
    if GetServerTime then
        local t = GetServerTime()
        if type(t) == "number" and t == t and t >= 0 then
            return math.floor(t)
        end
    end
    return nil
end

local function CountMap(t)
    local n = 0
    if type(t) ~= "table" then
        return 0
    end
    for _ in pairs(t) do
        n = n + 1
    end
    return n
end

--- Canonical requested-item row: table with finite item id, matching map key,
-- and an explicit ValidGoal (including MAX_GOAL). No defaults or silent skips.
-- @return boolean ok, string|nil err, number|nil itemId, number|nil goal
local function ValidateRequestedItemEntry(key, row)
    if type(row) ~= "table" then
        return false, "requested_items_malformed"
    end
    local itemId = tonumber(row.itemId)
    if not itemId or itemId ~= itemId or itemId == math.huge or itemId == -math.huge
        or itemId ~= math.floor(itemId) or itemId < 1 then
        return false, "requested_items_malformed"
    end
    -- Canonical production keys are tostring(itemId). Reject numeric aliases
    -- (e.g. 42 vs "42") so distinct raw rows cannot collapse during archive copy.
    local canonicalKey = tostring(itemId)
    if type(key) ~= "string" or key ~= canonicalKey then
        return false, "requested_items_malformed"
    end
    local C = SF.Consumables
    local goal
    if C and type(C.ValidGoal) == "function" then
        goal = C.ValidGoal(row.goal)
    else
        goal = tonumber(row.goal)
        local maxGoal = (C and C.MAX_GOAL) or 100000
        if not goal or goal ~= goal or goal == math.huge or goal == -math.huge
            or goal ~= math.floor(goal) or goal < 0 or goal > maxGoal then
            goal = nil
        end
    end
    if goal == nil then
        return false, "requested_items_malformed"
    end
    return true, nil, itemId, goal
end

--- Bound every raw map entry (including invalid ones). Over-cap and malformed
-- rows fail closed without returning a truncated valid-looking partial list.
-- @return table|nil copy, string|nil err
local function CopyRequestedItems(items)
    if type(items) ~= "table" then
        return {}
    end
    local C = SF.Consumables
    local maxItems = (C and C.MAX_REQUESTED_ITEMS) or 256
    local out = {}
    local n = 0
    for key, row in pairs(items) do
        n = n + 1
        if n > maxItems then
            return nil, "requested_items_overflow"
        end
        local ok, err, itemId, goal = ValidateRequestedItemEntry(key, row)
        if not ok then
            return nil, err or "requested_items_malformed"
        end
        out[tostring(itemId)] = { itemId = itemId, goal = goal }
    end
    return out
end

--- Fail closed when a retained requestedItems map exceeds the supported cap or
-- contains malformed rows. Counts/inspects every raw entry. Does not rewrite SV.
-- @return boolean ok, string|nil err
function GS.ValidateRequestedItemsMap(items)
    if type(items) ~= "table" then
        return false, "invalid_accounting"
    end
    local C = SF.Consumables
    local maxItems = (C and C.MAX_REQUESTED_ITEMS) or 256
    local n = 0
    for key, row in pairs(items) do
        n = n + 1
        if n > maxItems then
            return false, "requested_items_overflow"
        end
        local ok, err = ValidateRequestedItemEntry(key, row)
        if not ok then
            return false, err or "requested_items_malformed"
        end
    end
    return true
end

--- Ensure eligibility table shape for genuinely new/empty state only.
-- Does not replace a present non-table eligibility or items container.
local function EnsureEligibility(cfg)
    if cfg.eligibility == nil then
        cfg.eligibility = { items = {}, tabEligibleFrom = nil }
    elseif type(cfg.eligibility) ~= "table" then
        return nil
    end
    -- Supported 2A form eligibility={} may omit items; initialize that field only.
    if cfg.eligibility.items == nil then
        cfg.eligibility.items = {}
    elseif type(cfg.eligibility.items) ~= "table" then
        return nil
    end
    return cfg.eligibility
end

function GS.EnsureEligibility(cfg)
    if type(cfg) ~= "table" then
        return nil
    end
    return EnsureEligibility(cfg)
end

--- Supported shapes: absent/nil, 2A eligibility={}, or table with table/nil items.
-- Present non-table eligibility or items fails closed. Does not rewrite SV.
-- @return boolean ok, string|nil err
function GS.ValidateEligibilityContainer(eligibility)
    if eligibility == nil then
        return true
    end
    if type(eligibility) ~= "table" then
        return false, "invalid_eligibility"
    end
    if eligibility.items ~= nil and type(eligibility.items) ~= "table" then
        return false, "invalid_eligibility"
    end
    return true
end

--- Immutable live cutover floor stored on eligibility after activation/refresh.
local function LiveCutoverFloor(eligibility)
    return tonumber(eligibility and eligibility.liveCutoverAt)
end

--- Tab change establishes a campaign-local cutoff when a baseline exists.
-- Never regresses below an installed live cutover floor (#389 descriptor-first).
function GS.NoteTabEligibilityCutoff(cfg, timestamp)
    if type(cfg) ~= "table" then
        return false
    end
    local eligibility = EnsureEligibility(cfg)
    if not eligibility then
        return false
    end
    local ts = tonumber(timestamp)
    if not ts or ts ~= math.floor(ts) or ts < 0 or ts ~= ts then
        return false
    end
    if eligibility.baselineEstablished == true then
        local floor = LiveCutoverFloor(eligibility)
        if floor and ts < floor then
            ts = floor
        end
        eligibility.tabEligibleFrom = ts
        return true
    end
    return false
end

--- Item add/re-add establishes a cutoff after the campaign baseline exists.
-- Ordinary goal edits must not call this. Floors to live cutover when present.
function GS.NoteItemEligibilityCutoff(cfg, itemId, timestamp)
    if type(cfg) ~= "table" then
        return false
    end
    local id = tonumber(itemId)
    if not id or id ~= math.floor(id) or id < 1 then
        return false
    end
    local eligibility = EnsureEligibility(cfg)
    if not eligibility then
        return false
    end
    local ts = tonumber(timestamp)
    if not ts or ts ~= math.floor(ts) or ts < 0 or ts ~= ts then
        return false
    end
    if eligibility.baselineEstablished == true then
        local floor = LiveCutoverFloor(eligibility)
        if floor and ts < floor then
            ts = floor
        end
        eligibility.items[tostring(id)] = ts
        return true
    end
    return false
end

--- Establish the observation baseline for a newly started campaign.
-- Does not credit bank history; documents that future evidence needs cutoffs.
function GS.EstablishCampaignBaseline(cfg, timestamp)
    if type(cfg) ~= "table" then
        return false
    end
    local eligibility = EnsureEligibility(cfg)
    if not eligibility then
        return false
    end
    local ts = tonumber(timestamp)
    if not ts or ts ~= math.floor(ts) or ts < 0 or ts ~= ts then
        return false
    end
    eligibility.baselineEstablished = true
    eligibility.baselineAt = ts
    -- New campaign starts empty: no tab/item backfill from prior visible history
    -- until the live cutover context from #389 is applied.
    eligibility.tabEligibleFrom = ts
    eligibility.items = {}
    return true
end

---------------------------------------------------------------------------
-- Bank context capture (non-crediting; never invokes verification)
---------------------------------------------------------------------------

local function CaptureAnchorFromRow(row, index)
    if type(row) ~= "table" then
        return nil
    end
    -- Preserve original relative-age fields; do not invent absolute wall times.
    return {
        index = tonumber(index) or tonumber(row.index),
        type = type(row.type) == "string" and row.type or nil,
        year = tonumber(row.year),
        month = tonumber(row.month),
        day = tonumber(row.day),
        hour = tonumber(row.hour),
        itemLink = type(row.itemLink) == "string" and row.itemLink or nil,
        count = tonumber(row.count),
        name = type(row.name) == "string" and row.name or nil,
    }
end

--- Narrow read-only readiness for a trustworthy bank-log sample on this tab.
-- Adapts existing ConsumablesBankLog evidence; never queries, polls, or starts
-- a second observer. Tests may inject GS._BankContextReadinessProbe(tab).
-- Bounded wall-clock age for a completed sample stamp (matches BankLog WallNow).
GS.MAX_BANK_SAMPLE_AGE_SECONDS = 120
-- @return boolean ready, string|nil reason
function GS.IsBankContextSampleReady(bankTab)
    local tab = tonumber(bankTab)
    if tab == nil or tab ~= math.floor(tab) or tab < 1 or tab > GS.MAX_BANK_TAB then
        return false, "invalid_bank_tab"
    end
    if type(GS._BankContextReadinessProbe) == "function" then
        return GS._BankContextReadinessProbe(tab)
    end
    local BankLog = SF.ConsumablesBankLog
    if type(BankLog) ~= "table" then
        return false, "readiness_unavailable"
    end
    if BankLog.bankOpen ~= true then
        return false, "bank_closed"
    end
    local ctx = BankLog.activeContext
    if type(ctx) ~= "table" then
        return false, "not_observing"
    end
    if tonumber(ctx.bankTab) ~= tab then
        return false, "tab_not_ready"
    end
    if BankLog.awaitingLogUpdate then
        return false, "log_pending"
    end
    -- Require a processed GUILDBANKLOG_UPDATE stamp bound to this guild/tab.
    if tonumber(BankLog.lastFreshLogTab) ~= tab then
        return false, "log_not_updated"
    end
    if type(BankLog.lastFreshLogGuild) == "string" and BankLog.lastFreshLogGuild ~= ""
        and type(ctx.guildGuid) == "string" and ctx.guildGuid ~= ""
        and BankLog.lastFreshLogGuild ~= ctx.guildGuid then
        return false, "guild_mismatch"
    end
    -- Require a recent completed sample; stale cached logs must not activate.
    local stampedAt = tonumber(BankLog.lastFreshLogAt)
    if not stampedAt then
        return false, "log_not_updated"
    end
    -- Same wall clock as ConsumablesBankLog WallNow / lastFreshLogAt.
    local obs = SF.ConsumablesObservation
    local now = (obs and obs.Now and obs.Now()) or time()
    now = tonumber(now) or 0
    local maxAge = tonumber(GS.MAX_BANK_SAMPLE_AGE_SECONDS) or 120
    if now < stampedAt or (now - stampedAt) > maxAge then
        return false, "log_stale"
    end
    if type(ctx.guildGuid) == "string" and ctx.guildGuid ~= "" then
        local gsCtx = GS.GetCurrentContext and GS:GetCurrentContext()
        if gsCtx and type(gsCtx.guildKey) == "string" then
            local _, clubId = GS.ParseGuildKey(gsCtx.guildKey)
            if clubId and tostring(clubId) ~= tostring(ctx.guildGuid) then
                return false, "guild_mismatch"
            end
        end
    end
    -- Require current view access to the configured tab before claiming a fresh sample.
    -- Unknown or denied access is unavailable; New Campaign still proceeds.
    if type(GetGuildBankTabInfo) ~= "function" then
        return false, "tab_access_unknown"
    end
    local okTab, name, _, isViewable = pcall(GetGuildBankTabInfo, tab)
    if not okTab or type(name) ~= "string" or name == "" then
        return false, "tab_access_unknown"
    end
    if isViewable ~= true then
        if isViewable == false then
            return false, "tab_access_denied"
        end
        return false, "tab_access_unknown"
    end
    return true
end

--- Read bounded bank context without verification/crediting.
-- Distinguishes unavailable (API/open/tab/log unreadiness) from genuinely empty.
-- Campaign creation still proceeds when status is unavailable.
-- @return context table { status, observedAt, recordCount, anchors?, bankTab?, reason? }
function GS.CaptureBankContext(bankTab)
    local observedAt = ServerTime()
    local tab = tonumber(bankTab)
    if tab == nil then
        return {
            status = "unavailable",
            observedAt = observedAt,
            recordCount = nil,
            reason = "bank_tab_unset",
        }
    end
    if tab ~= math.floor(tab) or tab < 1 or tab > GS.MAX_BANK_TAB then
        return {
            status = "unavailable",
            observedAt = observedAt,
            recordCount = nil,
            reason = "invalid_bank_tab",
        }
    end

    if type(GetNumGuildBankTransactions) ~= "function"
        or type(GetGuildBankTransaction) ~= "function" then
        return {
            status = "unavailable",
            observedAt = observedAt,
            recordCount = nil,
            bankTab = tab,
            reason = "api_unavailable",
        }
    end

    local ready, readyReason = GS.IsBankContextSampleReady(tab)
    if not ready then
        return {
            status = "unavailable",
            observedAt = observedAt,
            recordCount = nil,
            bankTab = tab,
            reason = readyReason or "not_ready",
        }
    end

    local okCount, count = pcall(GetNumGuildBankTransactions, tab)
    if not okCount or type(count) ~= "number" or count < 0 or count ~= count then
        return {
            status = "unavailable",
            observedAt = observedAt,
            recordCount = nil,
            bankTab = tab,
            reason = "read_failed",
        }
    end
    count = math.floor(count)

    if count == 0 then
        return {
            status = "empty",
            observedAt = observedAt,
            recordCount = 0,
            bankTab = tab,
            anchors = {},
        }
    end

    local anchors = {}
    local limit = count
    if limit > GS.MAX_CONTEXT_ANCHORS then
        limit = GS.MAX_CONTEXT_ANCHORS
    end
    -- Prefer newest rows (highest indices) as supporting anchors.
    local startIndex = count - limit + 1
    for index = startIndex, count do
        local ok, txnType, name, itemLink, txnCount, _tab1, _tab2, year, month, day, hour =
            pcall(GetGuildBankTransaction, tab, index)
        if not ok then
            -- Partial/failed read is never "empty" or trustworthy captured evidence.
            return {
                status = "unavailable",
                observedAt = observedAt,
                recordCount = nil,
                bankTab = tab,
                reason = "partial_read",
            }
        end
        local anchor = CaptureAnchorFromRow({
            type = txnType,
            name = name,
            itemLink = itemLink,
            count = txnCount,
            year = year,
            month = month,
            day = day,
            hour = hour,
            index = index,
        }, index)
        if anchor then
            anchors[#anchors + 1] = anchor
        end
    end

    return {
        status = "captured",
        observedAt = observedAt,
        recordCount = count,
        bankTab = tab,
        anchors = anchors,
    }
end

---------------------------------------------------------------------------
-- Campaign archives (configuration snapshots for inspection)
---------------------------------------------------------------------------

function GS.ValidateCampaignArchive(archive, campaignId, record)
    if type(archive) ~= "table" then
        return false, "invalid_campaign_archive"
    end
    if tonumber(archive.schemaVersion) ~= GS.SCHEMA_VERSION then
        return false, "unsupported_schema"
    end
    if type(archive.campaignId) ~= "string" or archive.campaignId == "" then
        return false, "invalid_campaign_id"
    end
    if campaignId ~= nil and archive.campaignId ~= campaignId then
        return false, "campaign_id_mismatch"
    end
    if record and type(record.datasetId) == "string" then
        if archive.datasetId ~= record.datasetId then
            return false, "dataset_mismatch"
        end
    end
    if type(archive.requestedItems) ~= "table" then
        return false, "invalid_campaign_archive"
    end
    local itemsOk, itemsErr = GS.ValidateRequestedItemsMap(archive.requestedItems)
    if not itemsOk then
        return false, itemsErr or "invalid_campaign_archive"
    end
    -- #457 recipes optional on older archives; present maps must validate.
    if archive.recipes ~= nil then
        if type(archive.recipes) ~= "table" then
            return false, "invalid_campaign_archive"
        end
        if GS.ValidateRecipesMap then
            local recipesOk, recipesErr = GS.ValidateRecipesMap(archive.recipes)
            if not recipesOk then
                return false, recipesErr or "invalid_campaign_archive"
            end
        end
    end
    local gen = tonumber(archive.generation)
    if not gen or gen ~= math.floor(gen) or gen < 1 then
        return false, "invalid_generation"
    end
    if archive.archivedAt ~= nil and not GS.IsFiniteNonnegInt(archive.archivedAt) then
        return false, "invalid_archived_at"
    end
    return true
end

local function EnsureCampaignArchives(record)
    if type(record.campaignArchives) ~= "table" then
        record.campaignArchives = {}
    end
    return record.campaignArchives
end

local function EnsureContextRecords(record)
    if type(record.campaignContext) ~= "table" then
        record.campaignContext = {}
    end
    return record.campaignContext
end

--- Count campaign headers with an early stop at MAX_CAMPAIGNS+1 so oversized
-- retained maps cannot force an unbounded UI-thread scan during validation.
--- Count map entries with an early stop so oversized retained maps cannot force
-- unbounded UI-thread scans during capacity checks.
local function CountMapBounded(t, limit)
    local n = 0
    if type(t) ~= "table" then
        return 0
    end
    limit = tonumber(limit) or 0
    if limit < 1 then
        return CountMap(t)
    end
    for _ in pairs(t) do
        n = n + 1
        if n >= limit then
            return n
        end
    end
    return n
end

function GS.CountCampaignHeaders(record)
    if type(record) ~= "table" or type(record.campaigns) ~= "table" then
        return 0
    end
    return CountMapBounded(record.campaigns, (GS.MAX_CAMPAIGNS or 64) + 1)
end

--- Snapshot current requested items into an archive for an ending campaign.
-- Leaves prior state untouched on capacity / conflict failure.
local function ArchiveCurrentCampaignConfig(record, campaignId, timestamp)
    local cfg = record.accounting and record.accounting._consumables
    if type(cfg) ~= "table" then
        return false, "invalid_accounting"
    end
    local archives = EnsureCampaignArchives(record)
    -- A preexisting archive for the still-current campaign is not safe to treat
    -- as idempotent: it may be stale/divergent. Exact accepted retries never reach
    -- archival. Reject before clearing live configuration.
    if archives[campaignId] ~= nil then
        return false, "campaign_archive_exists"
    end
    local archiveCount = CountMapBounded(archives, (GS.MAX_CAMPAIGNS or 64) + 1)
    if archiveCount >= GS.MAX_CAMPAIGNS then
        return false, "full"
    end
    -- Never manufacture generation 1 from missing/invalid current state: that
    -- collapses distinct campaign generations and mixes ledger attribution.
    local generation = tonumber(cfg.generation)
    if not generation or generation ~= math.floor(generation) or generation < 1
        or generation ~= generation or generation == math.huge then
        return false, "invalid_generation"
    end
    local copiedItems, copyErr = CopyRequestedItems(cfg.requestedItems)
    if type(copiedItems) ~= "table" then
        return false, copyErr or "invalid_accounting"
    end
    local copiedRecipes = {}
    if GS.CopyRecipes then
        local recipesCopy, recipesErr = GS.CopyRecipes(cfg.recipes)
        if type(recipesCopy) ~= "table" then
            return false, recipesErr or "invalid_accounting"
        end
        copiedRecipes = recipesCopy
    elseif type(cfg.recipes) == "table" then
        -- Fallback shallow copy when Recipes.lua helpers are unavailable.
        for k, v in pairs(cfg.recipes) do
            if type(v) == "table" then
                local reagents = {}
                if type(v.reagents) == "table" then
                    for rk, rv in pairs(v.reagents) do
                        reagents[rk] = rv
                    end
                end
                copiedRecipes[k] = { itemId = v.itemId, reagents = reagents }
            end
        end
    end
    local eligibilityCopy = nil
    if type(cfg.eligibility) == "table" then
        eligibilityCopy = {
            baselineEstablished = cfg.eligibility.baselineEstablished,
            baselineAt = cfg.eligibility.baselineAt,
            tabEligibleFrom = cfg.eligibility.tabEligibleFrom,
            items = {},
        }
        if type(cfg.eligibility.items) == "table" then
            for k, v in pairs(cfg.eligibility.items) do
                eligibilityCopy.items[k] = v
            end
        end
    end
    archives[campaignId] = {
        schemaVersion = GS.SCHEMA_VERSION,
        campaignId = campaignId,
        datasetId = record.datasetId,
        requestedItems = copiedItems,
        recipes = copiedRecipes,
        generation = generation,
        archivedAt = timestamp,
        bankTab = tonumber(cfg.bankTab),
        eligibility = eligibilityCopy,
    }
    return true
end

local function StoreContextRecords(record, campaignId, context)
    if type(context) ~= "table" or context.status ~= "captured" then
        return
    end
    if type(context.anchors) ~= "table" or #context.anchors < 1 then
        return
    end
    local store = EnsureContextRecords(record)
    -- Bounded separate records; never embed giant snapshots in operation bodies.
    store[campaignId] = {
        schemaVersion = GS.SCHEMA_VERSION,
        campaignId = campaignId,
        observedAt = context.observedAt,
        recordCount = context.recordCount,
        bankTab = context.bankTab,
        anchors = context.anchors,
    }
end

---------------------------------------------------------------------------
-- Listing / inspection (validated views; malformed retained but not exposed)
---------------------------------------------------------------------------

--- True when a non-current campaign may be listed/read without an archive.
-- #386 new-goal campaigns always create an archive when superseded; missing
-- snapshots are unavailable (distinct from a validated empty requestedItems={}).
local function CampaignArchiveOptional(header)
    return type(header) ~= "table" or header.boundaryKind ~= "new-goal"
end

local function CampaignArchiveInspectable(record, campaignId, header)
    if record.currentCampaignId == campaignId then
        return true
    end
    local archived = record.campaignArchives and record.campaignArchives[campaignId]
    if CampaignArchiveOptional(header) then
        -- Explicit legacy/other formats only: absent remains allowed; present must validate.
        return archived == nil or GS.ValidateCampaignArchive(archived, campaignId, record)
    end
    if type(archived) ~= "table" then
        return false
    end
    return GS.ValidateCampaignArchive(archived, campaignId, record)
end

--- Build a sorted list of inspectable campaigns without mutating storage.
-- Malformed/foreign headers stay in SavedVariables but are omitted here.
function GS:ListInspectableCampaigns()
    local record, reason, ident = GS:GetCurrentRecord()
    if not record then
        return nil, reason or "not_ready"
    end
    local guildKey = ident and ident.guildKey or nil
    local list = {}
    for campaignId, header in pairs(record.campaigns) do
        if type(campaignId) == "string" and type(header) == "table" then
            local ok = GS.ValidateCampaignBoundary(header, record, guildKey)
            if ok and header.campaignId == campaignId
                and CampaignArchiveInspectable(record, campaignId, header) then
                local custom = GS.GetCampaignCustomName
                    and GS.GetCampaignCustomName(record, campaignId)
                    or ""
                local hasCustomName = type(custom) == "string" and custom ~= ""
                -- displayName keeps #424 ID fallback for internal callers/tests.
                -- friendlyName is the player-facing label (#453).
                local displayName = GS.GetCampaignDisplayName
                    and GS.GetCampaignDisplayName(record, campaignId)
                    or campaignId
                local friendlyName = GS.GetCampaignFriendlyName
                    and GS.GetCampaignFriendlyName(record, campaignId)
                    or Loc("GUILD_SUPPLIES_CAMPAIGN_UNNAMED", "Unnamed campaign")
                list[#list + 1] = {
                    campaignId = campaignId,
                    displayName = displayName,
                    friendlyName = friendlyName,
                    hasCustomName = hasCustomName,
                    startedAt = header.startedAt,
                    boundaryKind = header.boundaryKind,
                    contextStatus = header.contextStatus,
                    parentCampaignId = header.parentCampaignId,
                    isCurrent = (record.currentCampaignId == campaignId),
                    bankTabAtStart = header.bankTabAtStart,
                }
            end
        end
    end
    table.sort(list, function(a, b)
        local ta = tonumber(a.startedAt) or 0
        local tb = tonumber(b.startedAt) or 0
        if ta ~= tb then
            return ta > tb
        end
        return tostring(a.campaignId) > tostring(b.campaignId)
    end)
    return list
end

--- Dropdown label: friendly name, with " (Current)" only for the active campaign.
-- Outside dropdowns, use friendlyName / GetCampaignFriendlyName alone (#453).
function GS.FormatCampaignDropdownLabel(entry)
    if type(entry) ~= "table" then
        return Loc("GUILD_SUPPLIES_CAMPAIGN_UNNAMED", "Unnamed campaign")
    end
    local name = entry.friendlyName
    if type(name) ~= "string" or name == "" then
        if entry.hasCustomName and type(entry.displayName) == "string" and entry.displayName ~= "" then
            name = entry.displayName
        else
            name = Loc("GUILD_SUPPLIES_CAMPAIGN_UNNAMED", "Unnamed campaign")
        end
    end
    if entry.isCurrent then
        return Loc("GUILD_SUPPLIES_CAMPAIGN_DROPDOWN_CURRENT", "%s (Current)"):format(name)
    end
    return name
end

--- Tooltip body that disambiguates unnamed or duplicate-name campaigns by start time.
function GS.FormatCampaignDisambiguationTooltip(entry)
    if type(entry) ~= "table" then
        return nil
    end
    local started = tonumber(entry.startedAt)
    local when = nil
    if started and date then
        local ok, formatted = pcall(date, "%Y-%m-%d %H:%M", started)
        if ok and type(formatted) == "string" and formatted ~= "" then
            when = formatted
        end
    end
    if not when then
        when = tostring(entry.startedAt or "?")
    end
    return Loc("GUILD_SUPPLIES_CAMPAIGN_TOOLTIP_STARTED", "Started: %s"):format(when)
end

--- Read-only view of a campaign's requested items (current live or archived).
-- Never returns the live mutable table.
function GS:GetCampaignRequestedItems(campaignId)
    local record, reason = GS:GetCurrentRecord()
    if not record then
        return nil, reason or "not_ready"
    end
    if type(campaignId) ~= "string" or campaignId == "" then
        return nil, "invalid_campaign"
    end
    local _, _, ident = GS:GetCurrentRecord()
    local header = record.campaigns[campaignId]
    if type(header) ~= "table" then
        return nil, "missing_campaign"
    end
    local ok, err = GS.ValidateCampaignBoundary(header, record, ident and ident.guildKey)
    if not ok then
        return nil, err or "invalid_campaign"
    end

    if record.currentCampaignId == campaignId then
        local cfg = record.accounting._consumables
        local copied, copyErr = CopyRequestedItems(cfg and cfg.requestedItems)
        if type(copied) ~= "table" then
            return nil, copyErr or "requested_items_overflow"
        end
        return copied, nil, true
    end

    local archive = record.campaignArchives and record.campaignArchives[campaignId]
    if not CampaignArchiveOptional(header) then
        -- Required new-goal snapshot: missing/non-table is unavailable, not empty.
        if type(archive) ~= "table" then
            return nil, "missing_campaign_archive"
        end
        local aok, aerr = GS.ValidateCampaignArchive(archive, campaignId, record)
        if not aok then
            return nil, aerr or "invalid_campaign_archive"
        end
    else
        if type(archive) ~= "table" then
            return {}, nil, false
        end
        local aok, aerr = GS.ValidateCampaignArchive(archive, campaignId, record)
        if not aok then
            return nil, aerr or "invalid_campaign_archive"
        end
    end
    local copied, copyErr = CopyRequestedItems(archive.requestedItems)
    if type(copied) ~= "table" then
        return nil, copyErr or "requested_items_overflow"
    end
    return copied, nil, false
end

local function IsDonationEvent(event)
    return event.type == "donation" or event.type == "CONSUMABLE_DONATION"
end

local function IsAdjustmentEvent(event)
    return event.type == "adjustment" or event.type == "CONSUMABLE_ADJUSTMENT"
end

local function IsWithdrawalEvent(event)
    local t = event and event.type
    if t == "withdrawal" then
        return true
    end
    return GS.LEDGER_EVENT ~= nil and t == GS.LEDGER_EVENT.WITHDRAWAL
end

local function BoundedActorName(name)
    if type(name) ~= "string" then
        return nil
    end
    local trimmed = name:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" or #trimmed > 64 then
        return nil
    end
    return trimmed
end

--- Walk current + archived ledger inputs for one campaign generation.
-- Deduplicates nonempty accepted event IDs across archive+live inputs so
-- progress totals and history stay consistent. Distinct IDs still count separately.
local function ForEachCampaignLedgerEvent(record, generation, visitor)
    if type(visitor) ~= "function" or not generation or generation < 1 then
        return
    end
    local seen = {}
    local function walk(list, maxN)
        if type(list) ~= "table" then
            return
        end
        local limit = #list
        if limit > maxN then
            limit = maxN
        end
        for i = 1, limit do
            local event = list[i]
            if type(event) == "table" and tonumber(event.generation) == generation then
                local id = event.id
                if type(id) == "string" and id ~= "" then
                    if seen[id] then
                        -- Overlapping retained identity; already projected.
                    else
                        seen[id] = true
                        visitor(event)
                    end
                else
                    visitor(event)
                end
            end
        end
    end
    -- Archive first, then live list — shared identities count once.
    -- Mixed donation+withdrawal capacity: scan the supported combined ceilings
    -- so informational withdrawals and donation rows past 4096 remain visible.
    local maxLive = (GS.MAX_LEDGER_EVENTS or 4096) + (GS.MAX_WITHDRAWAL_EVENTS or 1024)
    local maxArch = (GS.MAX_ARCHIVED_EVENTS or 4096) + (GS.MAX_ARCHIVED_WITHDRAWAL_EVENTS or 1024)
    walk(record.accounting and record.accounting._consumableEventArchive, maxArch)
    walk(record.accounting and record.accounting._consumableEvents, maxLive)
end

local function ResolveCampaignGeneration(record, campaignId)
    if record.currentCampaignId == campaignId then
        local cfg = record.accounting and record.accounting._consumables
        return tonumber(cfg and cfg.generation) or 0, nil
    end
    local archive = record.campaignArchives and record.campaignArchives[campaignId]
    if type(archive) == "table" and GS.ValidateCampaignArchive(archive, campaignId, record) then
        return tonumber(archive.generation), nil
    end
    return nil, "missing_campaign_archive"
end

--- Project progress for an explicit guild record (adoption / offline admission).
function GS.ProjectCampaignProgressOnRecord(record, campaignId)
    if type(record) ~= "table" then
        return nil, "not_ready"
    end
    if type(campaignId) ~= "string" or campaignId == "" then
        return nil, "invalid_campaign"
    end

    local generation, genErr = ResolveCampaignGeneration(record, campaignId)
    if genErr then
        return nil, genErr
    end
    if not generation or generation < 1 then
        return { itemTotals = {}, contributions = {}, generation = generation or 0 }
    end

    local itemTotals = {}
    local contributions = {}
    -- Item totals stay quantity-based even when credit attribution is blocked.
    local creditUnavailable = false
    if GS.EnsureEventDeletionProjection then
        GS.EnsureEventDeletionProjection(record, nil)
    end
    if GS.EnsureCreditCorrectionProjection
        and GS.EnsureCreditCorrectionProjection(record, nil) == false then
        creditUnavailable = true
    end
    -- One read-only resolution context for the whole projection (not per event).
    local resolveCtx = (not creditUnavailable) and GS.BeginContributorProjectionContext
        and GS.BeginContributorProjectionContext(record) or nil
    ForEachCampaignLedgerEvent(record, generation, function(event)
        -- Active datasets exclude pre-activation staged accounting from live totals.
        -- Soft-deleted rows are also excluded via EventCountsTowardLiveProgress (#465).
        if GS.EventCountsTowardLiveProgress
            and not GS.EventCountsTowardLiveProgress(record, event) then
            return
        end
        local itemId = tonumber(event.itemId)
        local qty = tonumber(event.quantity) or 0
        if not itemId or qty == 0 then
            return
        end
        if IsDonationEvent(event) then
            if qty > 0 then
                itemTotals[itemId] = (itemTotals[itemId] or 0) + qty
                if creditUnavailable then
                    return
                end
                -- Effective credit (#459) then current Guild Info main projection.
                local creditName, creditGuid, _, status = event.actor,
                    event.actorGuid or event.donorGuid, nil, nil
                if GS.ResolveEffectiveCreditIdentity then
                    creditName, creditGuid, _, status =
                        GS.ResolveEffectiveCreditIdentity(record, event)
                    if status == (GS.CREDIT_UNAVAILABLE or "credit_unavailable") then
                        creditUnavailable = true
                        return
                    end
                end
                local actor = nil
                if GS.ResolveDisplayContributor then
                    actor = select(1, GS.ResolveDisplayContributor(
                        record, creditName, creditGuid, resolveCtx))
                end
                actor = BoundedActorName(actor) or BoundedActorName(creditName)
                if actor then
                    contributions[actor] = contributions[actor] or {}
                    contributions[actor][itemId] = (contributions[actor][itemId] or 0) + qty
                end
            end
        elseif IsAdjustmentEvent(event) then
            itemTotals[itemId] = (itemTotals[itemId] or 0) + qty
            if creditUnavailable then
                return
            end
            local creditName, creditGuid, _, status = event.attributed, event.attributedGuid, nil, nil
            if GS.ResolveEffectiveCreditIdentity then
                creditName, creditGuid, _, status =
                    GS.ResolveEffectiveCreditIdentity(record, event)
                if status == (GS.CREDIT_UNAVAILABLE or "credit_unavailable") then
                    creditUnavailable = true
                    return
                end
            end
            -- Legitimate Unassigned (nil credit while available) stays omitted.
            local credit = nil
            if creditName or creditGuid then
                if GS.ResolveDisplayContributor then
                    credit = select(1, GS.ResolveDisplayContributor(
                        record, creditName, creditGuid, resolveCtx))
                end
                credit = BoundedActorName(credit) or BoundedActorName(creditName)
            end
            if credit then
                contributions[credit] = contributions[credit] or {}
                contributions[credit][itemId] = (contributions[credit][itemId] or 0) + qty
            end
        end
    end)
    if creditUnavailable then
        contributions = {}
    end
    return {
        itemTotals = itemTotals,
        contributions = contributions,
        generation = generation,
        creditUnavailable = creditUnavailable or nil,
    }
end

--- Bounded progress projection for a campaign generation (read-only copies).
-- Includes archived ledger records and signed attributed/unattributed adjustments.
function GS:ProjectCampaignProgress(campaignId)
    local record, reason = GS:GetCurrentRecord()
    if not record then
        return nil, reason or "not_ready"
    end
    return GS.ProjectCampaignProgressOnRecord(record, campaignId)
end

---------------------------------------------------------------------------
-- Campaign contribution rankings (#447) — derived view only; never persisted.
---------------------------------------------------------------------------

local function RankingSortKey(name)
    if type(name) ~= "string" then
        return ""
    end
    return name:lower()
end

local function DonationRankingCopper(record, event)
    if type(GS.DescribeDonationValuation) ~= "function" then
        return 0
    end
    local described = GS.DescribeDonationValuation(record, event)
    if type(described) == "table" and described.priced
        and type(described.totalCopper) == "number" then
        return described.totalCopper
    end
    return 0
end

local function AdjustmentRankingCopper(event)
    -- Unattributed adjustments are excluded by the caller. Missing/legacy prices
    -- contribute zero without an incomplete-price indicator (#447).
    if type(GS.AdjustmentRankingCopper) == "function" then
        return GS.AdjustmentRankingCopper(event)
    end
    local unit = tonumber(event and event.unitCopper)
    local qty = tonumber(event and event.quantity)
    if unit == nil or qty == nil or qty ~= qty or unit ~= unit then
        return 0
    end
    if unit < 0 or unit ~= math.floor(unit) or qty ~= math.floor(qty) or qty == 0 then
        return 0
    end
    local absQty = math.abs(qty)
    local absTotal = unit * absQty
    if absTotal ~= math.floor(absTotal) or absTotal >= 9007199254740992 then
        return 0
    end
    if qty < 0 then
        return -absTotal
    end
    return absTotal
end

--- Derived copper contribution rankings for one campaign (#447).
-- Groups under current Guild Info mains. Counts production-credited donations
-- (saved valuation or zero) and attributed adjustments (unitCopper × signed qty
-- or zero). Unattributed adjustments are omitted. Dedupes by event id across
-- live+archive inputs. Never persists a leaderboard.
-- @return table|nil { campaignId, generation, rows, maxPositive, hasHistory,
--   emptyReason }, string|nil err
function GS.ProjectCampaignRankingsOnRecord(record, campaignId)
    if type(record) ~= "table" then
        return nil, "not_ready"
    end
    if type(campaignId) ~= "string" or campaignId == "" then
        return nil, "invalid_campaign"
    end

    local generation, genErr = ResolveCampaignGeneration(record, campaignId)
    if genErr then
        return nil, genErr
    end
    if not generation or generation < 1 then
        return {
            campaignId = campaignId,
            generation = generation or 0,
            rows = {},
            maxPositive = 0,
            hasHistory = false,
            emptyReason = "no_campaign",
        }
    end

    local creditUnavailable = false
    if GS.EnsureEventDeletionProjection then
        GS.EnsureEventDeletionProjection(record, nil)
    end
    if GS.EnsureCreditCorrectionProjection
        and GS.EnsureCreditCorrectionProjection(record, nil) == false then
        creditUnavailable = true
    end
    if creditUnavailable then
        return {
            campaignId = campaignId,
            generation = generation,
            rows = {},
            maxPositive = 0,
            hasHistory = true,
            emptyReason = GS.CREDIT_UNAVAILABLE or "credit_unavailable",
            creditUnavailable = true,
        }
    end

    local totals = {}
    local names = {}
    local hasHistory = false
    local resolveCtx = GS.BeginContributorProjectionContext
        and GS.BeginContributorProjectionContext(record) or nil

    ForEachCampaignLedgerEvent(record, generation, function(event)
        -- #465: soft-deleted rows leave Rankings (and monetary effect).
        if GS.IsEventSoftDeleted and GS.IsEventSoftDeleted(record, event) then
            return
        end
        -- Rankings require durable production credit. Do not reuse
        -- EventCountsTowardLiveProgress: that predicate deliberately includes
        -- all accepted staged rows for preparation UI (#447).
        if event.gsProductionCredit ~= true then
            return
        end
        local copper = nil
        local actorName = nil
        local actorGuid = nil
        if IsDonationEvent(event) then
            hasHistory = true
            copper = DonationRankingCopper(record, event)
            actorName = event.actor
            actorGuid = event.actorGuid or event.donorGuid
            if GS.ResolveEffectiveCreditIdentity then
                local status, _
                actorName, actorGuid, _, status =
                    GS.ResolveEffectiveCreditIdentity(record, event)
                if status == (GS.CREDIT_UNAVAILABLE or "credit_unavailable") then
                    creditUnavailable = true
                    return
                end
            end
        elseif IsAdjustmentEvent(event) then
            actorName = event.attributed
            actorGuid = event.attributedGuid
            if GS.ResolveEffectiveCreditIdentity then
                local status, _
                actorName, actorGuid, _, status =
                    GS.ResolveEffectiveCreditIdentity(record, event)
                if status == (GS.CREDIT_UNAVAILABLE or "credit_unavailable") then
                    creditUnavailable = true
                    return
                end
            end
            if not actorName and not actorGuid then
                -- Unattributed / Unassigned manual adjustments never appear on Rankings.
                return
            end
            hasHistory = true
            copper = AdjustmentRankingCopper(event)
        else
            return
        end
        if type(copper) ~= "number" then
            return
        end
        local display = nil
        if GS.ResolveDisplayContributor then
            display = select(1, GS.ResolveDisplayContributor(
                record, actorName, actorGuid, resolveCtx))
        end
        display = BoundedActorName(display) or BoundedActorName(actorName)
        if not display then
            return
        end
        totals[display] = (totals[display] or 0) + copper
        names[display] = true
    end)

    if creditUnavailable then
        return {
            campaignId = campaignId,
            generation = generation,
            rows = {},
            maxPositive = 0,
            hasHistory = true,
            emptyReason = GS.CREDIT_UNAVAILABLE or "credit_unavailable",
            creditUnavailable = true,
        }
    end

    local rows = {}
    for name in pairs(names) do
        rows[#rows + 1] = {
            name = name,
            totalCopper = totals[name] or 0,
        }
    end
    table.sort(rows, function(a, b)
        local ta = tonumber(a.totalCopper) or 0
        local tb = tonumber(b.totalCopper) or 0
        if ta ~= tb then
            return ta > tb
        end
        local ka = RankingSortKey(a.name)
        local kb = RankingSortKey(b.name)
        if ka ~= kb then
            return ka < kb
        end
        return tostring(a.name) < tostring(b.name)
    end)

    local maxPositive = 0
    for i = 1, #rows do
        local v = tonumber(rows[i].totalCopper) or 0
        if v > maxPositive then
            maxPositive = v
        end
    end

    local emptyReason = nil
    if not hasHistory then
        emptyReason = "no_contributions"
    end

    return {
        campaignId = campaignId,
        generation = generation,
        rows = rows,
        maxPositive = maxPositive,
        hasHistory = hasHistory,
        emptyReason = emptyReason,
    }
end

--- Officer-facing derived rankings for the current guild record (#447).
function GS:ProjectCampaignRankings(campaignId)
    local record, reason = GS:GetCurrentRecord()
    if not record then
        return nil, reason or "not_ready"
    end
    return GS.ProjectCampaignRankingsOnRecord(record, campaignId)
end

--- Overall / per-item goal progress matching Consumables.GoalProgress semantics.
-- Caps each positive-goal item at its own goal for the overall bar, excludes
-- goal-0 items from the overall denominator, and floors percentages. Pure math
-- over already-projected totals — does not walk the ledger again.
-- @param requestedItems table|nil map/list of { itemId, goal }
-- @param itemTotals table|nil itemId → donated quantity
-- @return table GoalProgress model
function GS.ComputeGoalProgress(requestedItems, itemTotals)
    itemTotals = type(itemTotals) == "table" and itemTotals or {}
    local items = {}
    local sumCapped = 0
    local sumGoal = 0
    if type(requestedItems) == "table" then
        local C = SF.Consumables
        for _, row in pairs(requestedItems) do
            if type(row) == "table" then
                local itemId = tonumber(row.itemId)
                if itemId and itemId == itemId and itemId == math.floor(itemId) and itemId >= 1 then
                    local goal
                    if C and type(C.ValidGoal) == "function" then
                        goal = C.ValidGoal(row.goal) or 0
                    else
                        goal = tonumber(row.goal) or 0
                        if goal ~= goal or goal ~= math.floor(goal) or goal < 0 then
                            goal = 0
                        end
                    end
                    local donated = tonumber(itemTotals[itemId]) or 0
                    local entry = {
                        itemId = itemId,
                        goal = goal,
                        donated = donated,
                        noGoal = goal == 0,
                        percent = nil,
                    }
                    if goal > 0 then
                        entry.percent = math.floor((100 * donated) / goal)
                        sumCapped = sumCapped + math.min(donated, goal)
                        sumGoal = sumGoal + goal
                    end
                    items[#items + 1] = entry
                end
            end
        end
    end
    table.sort(items, function(a, b)
        return a.itemId < b.itemId
    end)
    local hasPositiveGoal = sumGoal > 0
    local overallPercent = nil
    if hasPositiveGoal then
        overallPercent = math.floor((100 * sumCapped) / sumGoal)
    end
    return {
        items = items,
        hasPositiveGoal = hasPositiveGoal,
        overallPercent = overallPercent,
        overallEmptyText = Loc("RAID_SUPPLIES_NO_GOALS_CONFIGURED", "No goals configured."),
        sumCapped = sumCapped,
        sumGoal = sumGoal,
    }
end

--- Campaign-scoped GoalProgress from Guild Supplies accounting (live or archive).
-- Prefer ComputeGoalProgress with already-projected parts when a UI pass already
-- fetched items/totals, to avoid a second full ledger projection.
function GS:CampaignGoalProgress(campaignId)
    local items, err = self:GetCampaignRequestedItems(campaignId)
    if type(items) ~= "table" then
        return nil, err or "missing_campaign"
    end
    local progress, perr = self:ProjectCampaignProgress(campaignId)
    if type(progress) ~= "table" then
        return nil, perr or "not_ready"
    end
    return GS.ComputeGoalProgress(items, progress.itemTotals)
end

local function FormatHistoryTimestamp(event)
    local ts = tonumber(event and event.timestamp)
    if not ts or ts ~= ts or ts < 0 then
        return nil
    end
    if date then
        local ok, formatted = pcall(date, "%Y-%m-%d %H:%M", ts)
        if ok and type(formatted) == "string" and formatted ~= "" then
            return formatted
        end
    end
    return tostring(math.floor(ts))
end

local function HistoryDisplayActor(record, event)
    if type(event) == "table" and event.creditUnavailable then
        return Loc("GUILD_SUPPLIES_HISTORY_CREDIT_UNAVAILABLE", "Credit unavailable")
    end
    -- Prefer a precomputed projection on history rows; otherwise resolve live.
    local pre = BoundedActorName(event and event.displayActor)
    if pre then
        return pre
    end
    if type(record) == "table" and GS.ResolveDisplayContributor then
        local projected = select(1, GS.ResolveDisplayContributor(
            record, event and event.actor, event and (event.actorGuid or event.donorGuid)))
        projected = BoundedActorName(projected)
        if projected then
            return projected
        end
    end
    return BoundedActorName(event and event.actor)
end

local function HistoryDisplayAttribution(record, event)
    if type(event) == "table" and event.creditUnavailable then
        return Loc("GUILD_SUPPLIES_HISTORY_CREDIT_UNAVAILABLE", "Credit unavailable")
    end
    -- Explicit Unassigned correction must not fall back to durable attributed (#459).
    local hasCorrection = type(event) == "table" and type(event.creditCorrection) == "table"
    if hasCorrection then
        local pre = BoundedActorName(event.displayAttributed)
        if pre then
            return pre
        end
        return BoundedActorName(event.effectiveAttributed)
    end
    local pre = BoundedActorName(event and event.displayAttributed)
    if pre then
        return pre
    end
    if type(record) == "table" and GS.ResolveDisplayContributor
        and event and event.attributed then
        local projected = select(1, GS.ResolveDisplayContributor(
            record, event.attributed, event.attributedGuid))
        projected = BoundedActorName(projected)
        if projected then
            return projected
        end
    end
    return BoundedActorName(event and event.attributed)
end

local function FormatCampaignHistoryText(record, event, itemName, markUncredited)
    local itemId = tonumber(event.itemId)
    local qty = tonumber(event.quantity) or 0
    local name = itemName
    if type(name) ~= "string" or name == "" then
        name = Loc("GUILD_SUPPLIES_ITEM_FALLBACK", "item %s"):format(tostring(itemId or "?"))
    end
    local body
    if IsDonationEvent(event) then
        local who = HistoryDisplayActor(record, event)
            or Loc("GUILD_SUPPLIES_HISTORY_SOMEONE", "Someone")
        local described = type(record) == "table" and GS.DescribeDonationValuation
            and GS.DescribeDonationValuation(record, event) or nil
        local totalText = described and described.priced and described.totalText or nil
        local unitText = described and described.priced and described.unitText or nil
        if (type(totalText) ~= "string" or type(unitText) ~= "string")
            and type(event.valuationTotalText) == "string"
            and type(event.valuationUnitText) == "string"
            and #event.valuationTotalText > 0 and #event.valuationTotalText <= 120
            and #event.valuationUnitText > 0 and #event.valuationUnitText <= 120 then
            totalText = event.valuationTotalText
            unitText = event.valuationUnitText
        end
        if type(totalText) == "string" and type(unitText) == "string" then
            body = Loc("GUILD_SUPPLIES_HISTORY_DONATION_VALUED",
                "%s donated %d %s — %s total (%s each).")
                :format(who, qty, name, totalText, unitText)
        else
            body = Loc("GUILD_SUPPLIES_HISTORY_DONATION_UNPRICED",
                "%s donated %d %s — unpriced.")
                :format(who, qty, name)
        end
        if event.verification == "officer" then
            body = body .. " " .. Loc("GUILD_SUPPLIES_HISTORY_VERIFIED_OFFICER",
                "Verified by one officer Guild Bank observation.")
        elseif event.verification == "witnesses" then
            body = body .. " " .. Loc("GUILD_SUPPLIES_HISTORY_VERIFIED_WITNESSES",
                "Verified by three Guild Bank observers.")
        end
    elseif IsAdjustmentEvent(event) then
        local who = BoundedActorName(event.actor)
            or Loc("GUILD_SUPPLIES_HISTORY_ADMIN", "An admin")
        local credit = HistoryDisplayAttribution(record, event)
        if credit then
            body = Loc("GUILD_SUPPLIES_HISTORY_ADJUST_ATTRIBUTED",
                "%s adjusted %s by %+d (credited to %s).")
                :format(who, name, qty, credit)
        else
            body = Loc("GUILD_SUPPLIES_HISTORY_ADJUST_UNATTRIBUTED",
                "%s adjusted %s by %+d (unattributed / miscellaneous).")
                :format(who, name, qty)
        end
    elseif IsWithdrawalEvent(event) then
        -- Informational Quick Withdraw receipt (#457). No valuation/unpriced wording.
        local who = BoundedActorName(event.actor)
            or Loc("GUILD_SUPPLIES_HISTORY_SOMEONE", "Someone")
        body = Loc("GUILD_SUPPLIES_HISTORY_WITHDRAWAL",
            "%s withdrew %d %s.")
            :format(who, qty, name)
        -- Never mark withdrawals as uncredited/donation-style; they never credit.
        markUncredited = false
    else
        return nil
    end
    -- #459: correction audit (original durable credit, previous→new, officer, time).
    local corr = type(event.creditCorrection) == "table" and event.creditCorrection or nil
    if corr then
        local unassigned = Loc("GUILD_SUPPLIES_ADJUST_UNASSIGNED", "Unassigned")
        local original = BoundedActorName(corr.originalAttributed)
            or (IsDonationEvent(event) and BoundedActorName(event.actor))
            or unassigned
        local previous = BoundedActorName(corr.previousAttributed) or unassigned
        local newCredit = BoundedActorName(corr.attributed)
            or BoundedActorName(event.effectiveAttributed)
            or unassigned
        local officer = BoundedActorName(corr.actorName)
            or Loc("GUILD_SUPPLIES_HISTORY_ADMIN", "An admin")
        local corrWhen = nil
        local cts = tonumber(corr.correctedAt)
        if cts and date then
            local ok, formatted = pcall(date, "%Y-%m-%d %H:%M", cts)
            if ok and type(formatted) == "string" then
                corrWhen = formatted
            end
        end
        local whenSuffix = ""
        if corrWhen then
            whenSuffix = Loc("GUILD_SUPPLIES_HISTORY_CREDIT_CORRECTED_AT", " at %s")
                :format(corrWhen)
        end
        local audit = Loc("GUILD_SUPPLIES_HISTORY_CREDIT_CORRECTED",
            "Contribution credit corrected: original %s; %s → %s by %s%s.")
            :format(
                original,
                previous,
                newCredit,
                officer,
                whenSuffix)
        body = body .. " " .. audit
    end
    if markUncredited then
        body = Loc("GUILD_SUPPLIES_HISTORY_UNCREDITED", "[uncredited] %s"):format(body)
    end
    local when = FormatHistoryTimestamp(event)
    if when then
        return Loc("GUILD_SUPPLIES_HISTORY_WITH_TIME", "%s — %s"):format(when, body)
    end
    return body
end

local function WholeQuantity(value)
    local qty = tonumber(value) or 0
    if qty ~= qty or qty == math.huge or qty == -math.huge then
        return 0
    end
    return math.floor(qty)
end

--- Inline item texture placed immediately before the item name.
-- Display only. Rejects values that would break font-string markup.
-- @param icon number|string|nil File id or texture path
-- @return string Empty when no safe icon is available
function GS.FormatHistoryInlineIcon(icon)
    local size = 16
    if type(icon) == "number" then
        if icon ~= icon or icon <= 0 or icon == math.huge or icon ~= math.floor(icon) then
            return ""
        end
        return string.format("|T%d:%d|t", icon, size)
    end
    if type(icon) ~= "string" or icon == "" then
        return ""
    end
    if icon:find("|", 1, true) or icon:find("\n", 1, true) or icon:find("\r", 1, true) then
        return ""
    end
    return string.format("|T%s:%d|t", icon, size)
end

local function NameWithAdjacentIcon(name, icon)
    local markup = GS.FormatHistoryInlineIcon(icon)
    if markup == "" then
        return name
    end
    return markup .. " " .. name
end

--- One-line history label. Actor and quantity come first; the icon sits on the name.
-- Timestamp, verification, attribution, and uncredited status stay on the detail tooltip.
-- @param event table Structured history row or ledger event
-- @param itemName string|nil Localized name, loading placeholder, or unknown fallback
-- @param icon number|string|nil Item texture file id or path
-- @return string|nil
function GS.FormatCampaignHistoryCompact(event, itemName, icon)
    if type(event) ~= "table" then
        return nil
    end
    local name = itemName
    if type(name) ~= "string" or name == "" then
        name = Loc("GUILD_SUPPLIES_ITEM_UNKNOWN", "Unknown item")
    end
    name = NameWithAdjacentIcon(name, icon)
    local qty = WholeQuantity(event.quantity)
    if IsDonationEvent(event) then
        local who = HistoryDisplayActor(nil, event)
            or Loc("GUILD_SUPPLIES_HISTORY_SOMEONE", "Someone")
        return Loc("GUILD_SUPPLIES_HISTORY_COMPACT_DONATION", "%s ×%d — %s")
            :format(who, math.abs(qty), name)
    end
    if IsAdjustmentEvent(event) then
        local who = BoundedActorName(event.actor)
            or Loc("GUILD_SUPPLIES_HISTORY_ADMIN", "An admin")
        return Loc("GUILD_SUPPLIES_HISTORY_COMPACT_ADJUST", "%s %+d — %s")
            :format(who, qty, name)
    end
    return nil
end

--- Full history sentence for the row tooltip. Ledger text is unchanged.
-- @param event table Structured history row or ledger event
-- @param itemName string|nil Localized name
-- @return string|nil
function GS.FormatCampaignHistoryDetail(event, itemName)
    if type(event) ~= "table" then
        return nil
    end
    -- The row already carries any priced text from ListCampaignHistory. Do not
    -- read the guild record again; history paging must stay bounded.
    return FormatCampaignHistoryText(nil, event, itemName, event.uncredited == true)
end

--- Bounded read-only donation/adjustment history for one campaign.
-- Newest first. Does not mutate state or invent live verification.
-- Current live campaigns hide uncredited rows (aligned with progress). Archived
-- campaigns stay inspectable with an explicit uncredited label (#389).
-- @return rows table, total number|nil, err string|nil
function GS:ListCampaignHistory(campaignId, limit, offset, itemNameFn)
    local record, reason = GS:GetCurrentRecord()
    if not record then
        return nil, nil, reason or "not_ready"
    end
    if type(campaignId) ~= "string" or campaignId == "" then
        return nil, nil, "invalid_campaign"
    end
    local generation, genErr = ResolveCampaignGeneration(record, campaignId)
    if genErr then
        return nil, nil, genErr
    end
    if not generation or generation < 1 then
        return {}, 0, nil
    end

    local isArchived = campaignId ~= record.currentCampaignId
        and type(record.campaignArchives) == "table"
        and type(record.campaignArchives[campaignId]) == "table"
    local filterUncredited = GS.IsLiveActive(record) and not isArchived

    local ordered = {}
    local seen = {}
    if GS.EnsureEventDeletionProjection then
        GS.EnsureEventDeletionProjection(record, nil)
    end
    ForEachCampaignLedgerEvent(record, generation, function(event)
        -- #465: soft-deleted rows are hidden from normal Logs.
        if GS.IsEventSoftDeleted and GS.IsEventSoftDeleted(record, event) then
            return
        end
        local isWithdrawal = IsWithdrawalEvent(event)
        local credited = true
        if not isWithdrawal and GS.EventCountsTowardLiveProgress then
            credited = GS.EventCountsTowardLiveProgress(record, event) and true or false
        end
        -- Live current campaign: keep donation/adjustment history aligned with
        -- live progress. Informational withdrawals (#457) remain visible even
        -- though they never contribute to progress.
        if filterUncredited and not isWithdrawal and not credited then
            return
        end
        local id = event.id
        if type(id) == "string" and id ~= "" then
            if seen[id] then
                return
            end
            seen[id] = true
        end
        if IsDonationEvent(event) or IsAdjustmentEvent(event) or isWithdrawal then
            ordered[#ordered + 1] = event
        end
    end)
    table.sort(ordered, function(a, b)
        local ta = tonumber(a.timestamp) or 0
        local tb = tonumber(b.timestamp) or 0
        if ta ~= tb then
            return ta > tb
        end
        return tostring(a.id or "") > tostring(b.id or "")
    end)

    local total = #ordered
    offset = math.floor(tonumber(offset) or 0)
    if offset < 0 then offset = 0 end
    if offset > total then offset = total end
    limit = tonumber(limit)
    local last = total
    if limit and limit >= 0 then
        last = offset + math.floor(limit)
        if last > total then last = total end
    end
    local rows = {}
    local resolveCtx = GS.BeginContributorProjectionContext
        and GS.BeginContributorProjectionContext(record) or nil
    for i = offset + 1, last do
        local event = ordered[i]
        local itemName = nil
        if type(itemNameFn) == "function" and tonumber(event.itemId) then
            local ok, value = pcall(itemNameFn, event.itemId)
            if ok and type(value) == "string" then
                itemName = value
            end
        end
        local isWithdrawalRow = IsWithdrawalEvent(event)
        local markUncredited = (not isWithdrawalRow) and isArchived and GS.IsLiveActive(record)
            and event.gsProductionCredit ~= true
        local creditName, creditGuid, correctionHead, creditStatus = nil, nil, nil, nil
        -- Withdrawals do not carry contribution credit; skip correction-credit
        -- resolution so an unavailable projection cannot replace the actor (#459).
        if not isWithdrawalRow and GS.ResolveEffectiveCreditIdentity then
            creditName, creditGuid, correctionHead, creditStatus =
                GS.ResolveEffectiveCreditIdentity(record, event)
        end
        local creditUnavailable = creditStatus == (GS.CREDIT_UNAVAILABLE or "credit_unavailable")
        local hasCorrection = (not creditUnavailable) and type(correctionHead) == "table"
        local displayActor = nil
        local displayAttributed = nil
        if isWithdrawalRow then
            -- Preserve actual withdrawing character; optional main annotation only (#457).
            displayActor = BoundedActorName(event.actor)
            if GS.ResolveDisplayContributor and event.actorGuid then
                local annotated = select(1, GS.ResolveDisplayContributor(
                    record, event.actor, event.actorGuid, resolveCtx))
                -- Annotation must not rewrite the durable actor field used for filters.
                if annotated and annotated ~= event.actor then
                    displayActor = event.actor
                end
            end
        elseif creditUnavailable then
            -- Do not restore durable donor/attributed names while blocked (#459).
            displayActor = nil
            displayAttributed = nil
        elseif IsDonationEvent(event) then
            -- Keep corrected recipient name/GUID paired. Never mix a corrected
            -- name with the original donor GUID (#459).
            local srcName, srcGuid
            if hasCorrection then
                srcName, srcGuid = creditName, creditGuid
            else
                srcName = creditName or event.actor
                srcGuid = creditGuid or event.actorGuid or event.donorGuid
            end
            if (srcName or srcGuid) and GS.ResolveDisplayContributor then
                displayActor = select(1, GS.ResolveDisplayContributor(
                    record, srcName, srcGuid, resolveCtx))
            elseif srcName then
                displayActor = srcName
            end
        elseif IsAdjustmentEvent(event) then
            local srcName, srcGuid = creditName, creditGuid
            if not hasCorrection and srcName == nil and srcGuid == nil then
                -- Legitimate Unassigned while projection is available.
                srcName = event.attributed
                srcGuid = event.attributedGuid
            end
            if (srcName or srcGuid) and GS.ResolveDisplayContributor then
                displayAttributed = select(1, GS.ResolveDisplayContributor(
                    record, srcName, srcGuid, resolveCtx))
            elseif srcName then
                displayAttributed = srcName
            end
        end
        -- Project display names onto a shallow copy; keep txn/valuation fields
        -- from the durable event so priced history stays intact.
        local projected = {}
        for k, v in pairs(event) do
            projected[k] = v
        end
        projected.displayActor = displayActor
        projected.displayAttributed = displayAttributed
        projected.effectiveAttributed = creditUnavailable and nil or creditName
        projected.effectiveAttributedGuid = creditUnavailable and nil or creditGuid
        projected.creditUnavailable = creditUnavailable or nil
        if hasCorrection then
            projected.creditCorrection = correctionHead
        end
        local text = FormatCampaignHistoryText(record, projected, itemName, markUncredited)
        if text and text ~= "" then
            -- Withdrawals never receive donation valuation (#457).
            local described = (not isWithdrawalRow) and GS.DescribeDonationValuation
                and GS.DescribeDonationValuation(record, event) or nil
            local rowDisplayAttributed
            if isWithdrawalRow then
                rowDisplayAttributed = displayAttributed
            elseif creditUnavailable then
                rowDisplayAttributed = nil
            elseif hasCorrection then
                -- Preserve explicit Unassigned (nil) — do not fall back to durable.
                rowDisplayAttributed = displayAttributed or creditName
            else
                rowDisplayAttributed = displayAttributed or creditName or event.attributed
            end
            local rowDisplayActor
            if isWithdrawalRow then
                rowDisplayActor = displayActor or event.actor
            elseif creditUnavailable then
                rowDisplayActor = nil
            elseif hasCorrection then
                rowDisplayActor = displayActor or creditName
            else
                rowDisplayActor = displayActor or creditName or event.actor
            end
            local row = {
                text = text,
                id = event.id,
                type = event.type,
                itemId = event.itemId,
                quantity = event.quantity,
                actor = event.actor,
                actorGuid = event.actorGuid,
                donorGuid = event.donorGuid,
                displayActor = rowDisplayActor,
                attributed = event.attributed,
                attributedGuid = event.attributedGuid,
                displayAttributed = rowDisplayAttributed,
                effectiveAttributed = creditUnavailable and nil or creditName,
                effectiveAttributedGuid = creditUnavailable and nil or creditGuid,
                creditUnavailable = creditUnavailable or nil,
                gsProductionCredit = event.gsProductionCredit == true or nil,
                timestamp = event.timestamp,
                generation = event.generation,
                campaignId = event.campaignId,
                uncredited = markUncredited and true or nil,
                valuationTotal = described and described.priced and described.totalCopper or nil,
                valuationUnit = described and described.priced and described.unitCopper or nil,
                valuationTotalText = described and described.priced and described.totalText or nil,
                valuationUnitText = described and described.priced and described.unitText or nil,
                verification = (not isWithdrawalRow)
                    and type(event.verification) == "string" and event.verification or nil,
            }
            if hasCorrection then
                row.creditCorrection = correctionHead
            end
            rows[#rows + 1] = row
        end
    end
    return rows, total, nil
end

---------------------------------------------------------------------------
-- Mutation status feedback (never treat rejection as Saved)
---------------------------------------------------------------------------

--- Map machine-readable reason codes to localized player wording.
-- Keeps the status/reason API unchanged; diagnostics stay Debug-only.
function GS.FormatReasonText(reason)
    if reason == nil or reason == "" then
        return Loc("GUILD_SUPPLIES_REASON_UNKNOWN", "unknown reason")
    end
    local code = tostring(reason)
    local known = {
        stale_base = Loc("GUILD_SUPPLIES_REASON_STALE_BASE",
            "the page is out of date — refresh and try again"),
        not_ready = Loc("GUILD_SUPPLIES_REASON_NOT_READY",
            "guild membership or rank data is not ready yet"),
        unauthorized = Loc("GUILD_SUPPLIES_REASON_UNAUTHORIZED",
            "you are not authorized for that change"),
        not_configured = Loc("GUILD_SUPPLIES_REASON_NOT_CONFIGURED",
            "Guild Supplies is not initialized for this guild"),
        already_configured = Loc("GUILD_SUPPLIES_REASON_ALREADY_CONFIGURED",
            "this guild is already initialized"),
        threshold_unselected = Loc("GUILD_SUPPLIES_REASON_THRESHOLD_UNSELECTED",
            "choose an editor rank threshold first"),
        policy_requires_gm = Loc("GUILD_SUPPLIES_REASON_POLICY_REQUIRES_GM",
            "only the Guild Master can recover this policy"),
        preview_non_admin = Loc("GUILD_SUPPLIES_REASON_PREVIEW_NON_ADMIN",
            "Preview as Non-Admin blocks privileged changes"),
        id_conflict = Loc("GUILD_SUPPLIES_REASON_ID_CONFLICT",
            "that operation id already has a different body"),
        duplicate = Loc("GUILD_SUPPLIES_REASON_DUPLICATE",
            "that change was already admitted"),
        full = Loc("GUILD_SUPPLIES_REASON_FULL",
            "storage capacity for this guild is full"),
        bank_closed = Loc("GUILD_SUPPLIES_REASON_BANK_CLOSED",
            "the Guild Bank is closed"),
        log_not_updated = Loc("GUILD_SUPPLIES_REASON_LOG_NOT_UPDATED",
            "the Guild Bank log is not ready yet"),
        tab_not_ready = Loc("GUILD_SUPPLIES_REASON_TAB_NOT_READY",
            "the configured bank tab is not ready to read"),
        tab_access_denied = Loc("GUILD_SUPPLIES_REASON_TAB_ACCESS_DENIED",
            "this character cannot view the configured bank tab"),
        tab_access_unknown = Loc("GUILD_SUPPLIES_REASON_TAB_ACCESS_UNKNOWN",
            "bank tab access could not be verified"),
        bank_tab_unset = Loc("GUILD_SUPPLIES_REASON_BANK_TAB_UNSET",
            "no bank tab is configured"),
        api_unavailable = Loc("GUILD_SUPPLIES_REASON_API_UNAVAILABLE",
            "Guild Bank APIs are unavailable"),
        readiness_unavailable = Loc("GUILD_SUPPLIES_REASON_READINESS_UNAVAILABLE",
            "bank readiness evidence is unavailable"),
        requested_items_overflow = Loc("GUILD_SUPPLIES_REASON_REQUESTED_ITEMS_OVERFLOW",
            "requested-item configuration exceeds the supported limit"),
        requested_items_malformed = Loc("GUILD_SUPPLIES_REASON_REQUESTED_ITEMS_MALFORMED",
            "requested-item configuration is malformed"),
        invalid_eligibility = Loc("GUILD_SUPPLIES_REASON_INVALID_ELIGIBILITY",
            "eligibility configuration is malformed"),
        campaign_archive_exists = Loc("GUILD_SUPPLIES_REASON_CAMPAIGN_ARCHIVE_EXISTS",
            "this campaign already has a retained archive"),
        missing_campaign_archive = Loc("GUILD_SUPPLIES_REASON_MISSING_CAMPAIGN_ARCHIVE",
            "archived campaign goals are unavailable"),
        invalid_generation = Loc("GUILD_SUPPLIES_REASON_INVALID_GENERATION",
            "campaign generation data is malformed"),
        invalid_editor_rank_position = Loc("GUILD_SUPPLIES_REASON_INVALID_RANK",
            "choose an existing guild rank"),
        rank_unavailable = Loc("GUILD_SUPPLIES_REASON_RANK_UNAVAILABLE",
            "guild rank information is unavailable"),
        dataset_mismatch = Loc("GUILD_SUPPLIES_REASON_DATASET_MISMATCH",
            "the guild dataset changed"),
        wrong_guild = Loc("GUILD_SUPPLIES_REASON_WRONG_GUILD",
            "the active guild changed"),
        unsupported_activation = Loc("GUILD_SUPPLIES_REASON_UNSUPPORTED_ACTIVATION",
            "this dataset is not on a supported activation path"),
        already_activated = Loc("GUILD_SUPPLIES_REASON_ALREADY_ACTIVATED",
            "Guild Supplies is already active for this guild"),
        not_activated = Loc("GUILD_SUPPLIES_REASON_NOT_ACTIVATED",
            "Guild Supplies has not been activated for this guild yet"),
        missing_live_cutover = Loc("GUILD_SUPPLIES_REASON_MISSING_LIVE_CUTOVER",
            "the live cutover boundary is missing or invalid"),
        live_activation_conflict = Loc("GUILD_SUPPLIES_REASON_LIVE_ACTIVATION_CONFLICT",
            "conflicting live activation markers must be resolved by adopting one canonical source"),
        adoption_in_progress = Loc("GUILD_SUPPLIES_REASON_ADOPTION_IN_PROGRESS",
            "finish or cancel dataset adoption before activating"),
        unexpected_live_cutover = Loc("GUILD_SUPPLIES_REASON_UNEXPECTED_LIVE_CUTOVER",
            "staged datasets cannot carry a live cutover marker"),
        invalid_live_cutover = Loc("GUILD_SUPPLIES_REASON_INVALID_LIVE_CUTOVER",
            "the live cutover boundary is malformed"),
        cutover_boundary_mismatch = Loc("GUILD_SUPPLIES_REASON_CUTOVER_BOUNDARY_MISMATCH",
            "the live eligibility boundary does not match the bank sample"),
        invalid_cutover_marker = Loc("GUILD_SUPPLIES_REASON_INVALID_CUTOVER_MARKER",
            "the live cutover marker is invalid"),
        incomplete_transfer = Loc("GUILD_SUPPLIES_REASON_INCOMPLETE_TRANSFER",
            "the selected dataset transfer is incomplete — local state was left unchanged"),
        replay_in_progress = Loc("GUILD_SUPPLIES_REASON_REPLAY_IN_PROGRESS",
            "dataset adoption is still applying — wait for it to finish"),
        missing_campaign_header = Loc("GUILD_SUPPLIES_REASON_MISSING_CAMPAIGN_HEADER",
            "a required campaign header is missing from the transfer"),
        invalid_campaign_archive = Loc("GUILD_SUPPLIES_REASON_INVALID_CAMPAIGN_ARCHIVE",
            "a required campaign archive is missing or malformed"),
        no_adoption = Loc("GUILD_SUPPLIES_REASON_NO_ADOPTION",
            "no dataset adoption is in progress"),
        same_dataset = Loc("GUILD_SUPPLIES_REASON_SAME_DATASET",
            "that peer already shares this client's staged dataset"),
        divergent_edit = Loc("GUILD_SUPPLIES_REASON_DIVERGENT_EDIT",
            "conflicting edits need an explicit choice in Troubleshooting"),
        campaign_conflict = Loc("GUILD_SUPPLIES_REASON_CAMPAIGN_CONFLICT",
            "concurrent New Campaign operations need an explicit choice"),
        untrusted_relay = Loc("GUILD_SUPPLIES_REASON_UNTRUSTED_RELAY",
            "historical candidate is pending until an authorized editor confirms it"),
        missing_predecessor = Loc("GUILD_SUPPLIES_REASON_MISSING_PREDECESSOR",
            "waiting for a missing predecessor before this change can apply"),
        actor_mismatch = Loc("GUILD_SUPPLIES_REASON_ACTOR_MISMATCH",
            "the claimed author does not match the authenticated sender"),
        no_open_conflict = Loc("GUILD_SUPPLIES_REASON_NO_OPEN_CONFLICT",
            "there is no open conflict for that setting"),
        fingerprint_mismatch = Loc("GUILD_SUPPLIES_REASON_FINGERPRINT_MISMATCH",
            "the confirmed content no longer matches the retained candidate"),
        awaiting_dataset = Loc("GUILD_SUPPLIES_REASON_AWAITING_DATASET",
            "waiting for an authenticated editor's staged dataset"),
        source_changed = Loc("GUILD_SUPPLIES_REASON_SOURCE_CHANGED",
            "the selected source peer or authority changed before adoption committed"),
        stale_handle = Loc("GUILD_SUPPLIES_REASON_STALE_HANDLE",
            "the page is out of date — refresh and try again"),
        actor_changed = Loc("GUILD_SUPPLIES_REASON_ACTOR_CHANGED",
            "the active character changed"),
        no_campaign = Loc("GUILD_SUPPLIES_REASON_NO_CAMPAIGN",
            "start a New Campaign before changing requested items"),
        missing_campaign = Loc("GUILD_SUPPLIES_REASON_MISSING_CAMPAIGN",
            "that campaign is not available on this dataset"),
        invalid_campaign_name = Loc("GUILD_SUPPLIES_REASON_INVALID_CAMPAIGN_NAME",
            "enter a plain campaign name up to 64 characters, or clear the name"),
        stale_name = Loc("GUILD_SUPPLIES_REASON_STALE_NAME",
            "a newer campaign name revision already applied"),
        stale_credit = Loc("GUILD_SUPPLIES_REASON_STALE_CREDIT",
            "that contribution was corrected by another officer — refresh and try again"),
        stale_delete = Loc("GUILD_SUPPLIES_REASON_STALE_DELETE",
            "that log entry was already deleted by another officer"),
        already_deleted = Loc("GUILD_SUPPLIES_REASON_ALREADY_DELETED",
            "that log entry is already deleted"),
        stale_guild = Loc("GUILD_SUPPLIES_REASON_STALE_GUILD",
            "the guild context changed — reopen Edit and try again"),
        ambiguous_character = Loc("GUILD_SUPPLIES_REASON_AMBIGUOUS_CHARACTER",
            "choose a realm-qualified character name"),
        missing_event = Loc("GUILD_SUPPLIES_REASON_MISSING_EVENT",
            "that log entry is no longer available"),
        pending_event = Loc("GUILD_SUPPLIES_REASON_PENDING_EVENT",
            "waiting for the original contribution to arrive before applying the correction"),
        not_credited = Loc("GUILD_SUPPLIES_REASON_NOT_CREDITED",
            "only production-credited contributions can be reassigned"),
        unchanged_attribution = Loc("GUILD_SUPPLIES_REASON_UNCHANGED_ATTRIBUTION",
            "choose a different contributor before saving"),
        already_requested = Loc("GUILD_SUPPLIES_REASON_ALREADY_REQUESTED",
            "that item is already on the current campaign"),
        server_time_unavailable = Loc("GUILD_SUPPLIES_REASON_SERVER_TIME",
            "server time is unavailable right now"),
        log_pending = Loc("GUILD_SUPPLIES_REASON_LOG_PENDING",
            "the Guild Bank log is still updating"),
        not_observing = Loc("GUILD_SUPPLIES_REASON_NOT_OBSERVING",
            "the Guild Bank is not being observed yet"),
        guild_mismatch = Loc("GUILD_SUPPLIES_REASON_GUILD_MISMATCH",
            "the active guild does not match the bank sample"),
        partial_read = Loc("GUILD_SUPPLIES_REASON_PARTIAL_READ",
            "the Guild Bank log could not be read completely"),
        read_failed = Loc("GUILD_SUPPLIES_REASON_READ_FAILED",
            "the Guild Bank log could not be read"),
        invalid_bank_tab = Loc("GUILD_SUPPLIES_REASON_INVALID_BANK_TAB",
            "enter a bank tab from 1 to 8"),
        invalid_guid = Loc("GUILD_SUPPLIES_REASON_INVALID_GUID",
            "choose two distinct verified guild character identities"),
        invalid_attribution = Loc("GUILD_SUPPLIES_REASON_INVALID_ATTRIBUTION",
            "credited character name is invalid"),
        item_negative = Loc("GUILD_SUPPLIES_REASON_ITEM_NEGATIVE",
            "received quantity cannot become negative"),
        player_negative = Loc("GUILD_SUPPLIES_REASON_PLAYER_NEGATIVE",
            "that player's contribution cannot become negative"),
        credit_unavailable = Loc("GUILD_SUPPLIES_REASON_CREDIT_UNAVAILABLE",
            "contribution credit is temporarily unavailable while corrections reconcile"),
        work_budget = Loc("GUILD_SUPPLIES_REASON_WORK_BUDGET",
            "contribution credit is still reconciling — the save will finish shortly"),
        adjustment_floor = Loc("GUILD_SUPPLIES_REASON_ADJUSTMENT_FLOOR",
            "that adjustment would make totals negative"),
        item_over_goal = Loc("GUILD_SUPPLIES_REASON_ITEM_OVER_GOAL",
            "that adjustment would exceed the item's configured goal"),
        invalid_item = Loc("GUILD_SUPPLIES_REASON_INVALID_ITEM",
            "choose a requested campaign item"),
        invalid_quantity = Loc("GUILD_SUPPLIES_REASON_INVALID_QUANTITY",
            "enter a non-zero whole-number quantity without a leading plus sign"),
        stale_campaign = Loc("GUILD_SUPPLIES_REASON_STALE_CAMPAIGN",
            "the current campaign changed — refresh and try again"),
        awaiting_witnesses = Loc("GUILD_SUPPLIES_REASON_AWAITING_WITNESSES",
            "waiting for additional independent Guild Bank observers"),
        ambiguous = Loc("GUILD_SUPPLIES_REASON_AMBIGUOUS",
            "deposit evidence is ambiguous and stays uncredited until stronger observations arrive"),
        not_eligible = Loc("GUILD_SUPPLIES_REASON_NOT_ELIGIBLE",
            "that deposit is outside the current campaign eligibility window"),
        item_not_requested = Loc("GUILD_SUPPLIES_REASON_ITEM_NOT_REQUESTED",
            "that item is not on the current campaign"),
        duplicate_witness = Loc("GUILD_SUPPLIES_REASON_DUPLICATE_WITNESS",
            "that observer already contributed a witness for this deposit"),
    }
    if known[code] then
        return known[code]
    end
    -- Useful localized fallback; do not expose internal tokens to players.
    if SF.Debug and SF.Debug.IsEnabled and SF.Debug:IsEnabled() and SF.Debug.Verbose then
        SF.Debug:Verbose("GUILD_SUPPLIES", "unmapped mutation reason code=%s", code)
    end
    return Loc("GUILD_SUPPLIES_REASON_GENERIC",
        "the change could not be applied right now")
end

--- Translate staged mutation statuses for Settings banners.
-- @return message string, severity ("success"|"info"|"warn"|"error")
function GS.FormatMutationFeedback(status, reason)
    if status == "accepted" then
        if reason == "activated" then
            return Loc("GUILD_SUPPLIES_STATUS_ACTIVATED",
                "Guild Supplies is now the live guild-owned writer. Pre-activation bank rows will not be credited."),
                "success"
        end
        if GS.IsLiveActiveForCurrentGuild and GS:IsLiveActiveForCurrentGuild() then
            return Loc("GUILD_SUPPLIES_STATUS_ACCEPTED_LIVE",
                "Change admitted to the active Guild Supplies dataset."),
                "success"
        end
        return Loc("GUILD_SUPPLIES_STATUS_ACCEPTED",
            "Staged change admitted. Live bank accounting still uses Raid Consumables until activation."),
            "success"
    end
    if status == "duplicate" then
        if reason == "already_activated" then
            return Loc("GUILD_SUPPLIES_STATUS_ALREADY_ACTIVATED",
                "Guild Supplies is already active for this guild."),
                "info"
        end
        return Loc("GUILD_SUPPLIES_STATUS_DUPLICATE",
            "No new effect — that change was already admitted."),
            "info"
    end
    if status == "pending" and reason == "replay_in_progress" then
        return Loc("GUILD_SUPPLIES_STATUS_ADOPTION_REPLAY",
            "Adopting the selected dataset — this page will update when the transfer finishes."),
            "warn"
    end
    local detail = GS.FormatReasonText(reason or (status == "pending" and "stale_base") or "rejected")
    if status == "pending" then
        return Loc("GUILD_SUPPLIES_STATUS_PENDING",
            "Change is pending and was not applied yet (%s)."):format(detail),
            "warn"
    end
    -- rejected or unknown
    return Loc("GUILD_SUPPLIES_STATUS_REJECTED",
        "Change was not applied (%s)."):format(detail),
        "error"
end

---------------------------------------------------------------------------
-- Production New Campaign operation API
---------------------------------------------------------------------------

local function CurrentCampaignRevision(record)
    local head = record.operations and record.operations.heads
        and record.operations.heads[GS.CAMPAIGN_TARGET_KEY]
    if type(head) == "string" and head ~= "" then
        return head
    end
    return record.datasetId
end

local function ValidateCampaignOpShape(op)
    if type(op) ~= "table" then
        return false, "invalid_operation"
    end
    if tonumber(op.schemaVersion) ~= GS.OP_SCHEMA_VERSION then
        return false, "unsupported_schema"
    end
    if op.kind ~= GS.KIND.START_CAMPAIGN then
        return false, "invalid_kind"
    end
    if type(op.id) ~= "string" or op.id == "" or #op.id > GS.MAX_OPERATION_ID then
        return false, "invalid_id"
    end
    if not GS.ParseGuildKey(op.guildKey) then
        return false, "invalid_guild_key"
    end
    if type(op.datasetId) ~= "string" or op.datasetId == "" then
        return false, "invalid_dataset_id"
    end
    if type(op.target) ~= "string" or op.target ~= "campaign" then
        return false, "invalid_target"
    end
    if type(op.actorGuid) ~= "string" or op.actorGuid == "" then
        return false, "invalid_actor"
    end
    if type(op.actorName) ~= "string" or op.actorName == "" then
        return false, "invalid_actor"
    end
    if not GS.IsFiniteNonnegInt(op.timestamp) then
        return false, "invalid_timestamp"
    end
    if type(op.baseTargetRevision) ~= "string" or op.baseTargetRevision == "" then
        return false, "invalid_base_target"
    end
    if type(op.basePolicyRevision) ~= "string" or op.basePolicyRevision == "" then
        return false, "invalid_base_policy"
    end
    if op.campaignId ~= nil and type(op.campaignId) ~= "string" then
        return false, "invalid_campaign"
    end
    if op.baseCampaignId ~= nil and type(op.baseCampaignId) ~= "string" then
        return false, "invalid_base_campaign"
    end
    -- value is reserved for future metadata; must be nil or empty table when present.
    if op.value ~= nil and type(op.value) ~= "table" then
        return false, "invalid_value"
    end
    return true
end

function GS.ValidateCampaignOperationBody(body, guildKey, datasetId)
    local ok, err = ValidateCampaignOpShape(body)
    if not ok then
        return false, err or "invalid_operations"
    end
    if guildKey ~= nil and body.guildKey ~= guildKey then
        return false, "wrong_guild"
    end
    if datasetId ~= nil and body.datasetId ~= datasetId then
        return false, "dataset_mismatch"
    end
    return true
end

function GS:NewCampaignOperation()
    local ctx = GS:GetCurrentContext()
    if not ctx or not ctx.ready then
        return nil, "rejected", (ctx and ctx.reason) or "not_ready"
    end
    local caps = GS:GetCapabilities()
    if not caps.canEdit then
        return nil, "rejected", caps.reason or "unauthorized"
    end
    local record, recordReason = GS:GetCurrentRecord()
    if not record then
        return nil, "rejected", recordReason or "not_configured"
    end
    -- Placeholder timestamp; FinalizeCampaignStartTime sets the real start once
    -- confirmation is accepted, before first admission.
    local ts = ServerTime()
    if not ts then
        return nil, "rejected", "server_time_unavailable"
    end
    local id, idErr = GS:_AllocateOperationId(ctx.actorGuid)
    if not id then
        return nil, "rejected", idErr or "id_failed"
    end

    local policyRev = (type(record.permission) == "table"
        and record.permission.revisionId) or record.datasetId

    local op = {
        schemaVersion = GS.OP_SCHEMA_VERSION,
        id = id,
        guildKey = ctx.guildKey,
        datasetId = record.datasetId,
        campaignId = record.currentCampaignId,
        kind = GS.KIND.START_CAMPAIGN,
        target = "campaign",
        value = {},
        actorGuid = ctx.actorGuid,
        actorName = ctx.actorName,
        timestamp = ts,
        baseTargetRevision = CurrentCampaignRevision(record),
        basePolicyRevision = policyRev,
        baseCampaignId = record.currentCampaignId,
        _preparedHandleGeneration = ctx.handleGeneration,
        _startTimeFinalized = false,
    }
    local shapeOk, shapeErr = ValidateCampaignOpShape(op)
    if not shapeOk then
        return nil, "rejected", shapeErr
    end
    return op, "accepted", nil
end

--- Finalize startedAt/timestamp once when confirmation is accepted.
-- Preserves guild/dataset/actor/handle/campaign/policy/target bases.
-- Does not restamp an already accepted or pending body (exact retry/reload).
function GS:FinalizeCampaignStartTime(op)
    if type(op) ~= "table" or op.kind ~= GS.KIND.START_CAMPAIGN then
        return false, "invalid_operation"
    end
    if type(op.id) ~= "string" or op.id == "" then
        return false, "invalid_id"
    end
    local record = GS:GetCurrentRecord()
    if type(record) == "table" and type(record.operations) == "table" then
        if record.operations.records and record.operations.records[op.id] then
            return true
        end
        if record.operations.pending and record.operations.pending[op.id] then
            return true
        end
    end
    if op._startTimeFinalized == true then
        return true
    end
    local ts = ServerTime()
    if not ts then
        return false, "server_time_unavailable"
    end
    op.timestamp = ts
    op._startTimeFinalized = true
    return true
end

function GS:ValidateCampaignOperation(op, context)
    local ok, err = ValidateCampaignOpShape(op)
    if not ok then
        return false, err
    end
    context = context or GS:GetCurrentContext()
    if not context or not context.ready then
        return false, (context and context.reason) or "not_ready"
    end
    if op.guildKey ~= context.guildKey then
        return false, "wrong_guild"
    end
    if op.actorGuid ~= context.actorGuid or op.actorName ~= context.actorName then
        return false, "unauthorized"
    end
    local caps = GS:GetCapabilities()
    if not caps.canEdit then
        return false, caps.reason or "unauthorized"
    end
    local record = GS:GetCurrentRecord()
    if type(record) ~= "table" then
        return false, "not_configured"
    end
    if op.datasetId ~= record.datasetId then
        return false, "dataset_mismatch"
    end
    if op.basePolicyRevision ~= ((type(record.permission) == "table"
        and record.permission.revisionId) or record.datasetId) then
        return false, "stale_base"
    end
    if (op.baseCampaignId or nil) ~= (record.currentCampaignId or nil) then
        return false, "stale_base"
    end
    if (op.campaignId or nil) ~= (record.currentCampaignId or nil) then
        return false, "stale_base"
    end
    if op.baseTargetRevision ~= CurrentCampaignRevision(record) then
        return false, "stale_base"
    end
    return true
end

--- Apply New Campaign atomically. Capacity / validation failure leaves prior state.
function GS:ApplyStagedCampaignOperation(op, context)
    if type(op) ~= "table" then
        return "rejected", "invalid_operation"
    end
    local shapeOk, shapeErr = ValidateCampaignOpShape(op)
    if not shapeOk then
        return "rejected", shapeErr
    end

    -- SnapshotPublicOp lives on Operations; use the shared GS path via apply helper.
    local stored, snapErr
    if GS._SnapshotPublicOp then
        stored, snapErr = GS._SnapshotPublicOp(op)
    else
        -- Fallback: shallow public fields only (tests / load-order edge).
        stored = {
            schemaVersion = op.schemaVersion,
            id = op.id,
            guildKey = op.guildKey,
            datasetId = op.datasetId,
            campaignId = op.campaignId,
            kind = op.kind,
            target = op.target,
            value = type(op.value) == "table" and {} or op.value,
            actorGuid = op.actorGuid,
            actorName = op.actorName,
            timestamp = op.timestamp,
            baseTargetRevision = op.baseTargetRevision,
            basePolicyRevision = op.basePolicyRevision,
            baseCampaignId = op.baseCampaignId,
        }
    end
    if not stored then
        return "rejected", snapErr or "invalid_operation"
    end

    if GS._RecognizeExactAcceptedDuplicate then
        local dupStatus, dupReason = GS._RecognizeExactAcceptedDuplicate(op, stored)
        if dupStatus then
            return dupStatus, dupReason
        end
    end

    local prepared = {
        guildKey = op.guildKey,
        actorGuid = op.actorGuid,
        handleGeneration = op._preparedHandleGeneration,
    }
    local authOk, authReason, fresh = GS:_AuthorizeCommit(prepared)
    if not authOk then
        return "rejected", authReason or "unauthorized"
    end
    context = fresh or context or GS:GetCurrentContext()
    if op.actorName ~= (context and context.actorName) then
        return "rejected", "unauthorized"
    end

    if not GS:IsRootReady() then
        return "rejected", GS:GetRootReason() or "not_ready"
    end
    local record, recordReason = GS:GetCurrentRecord()
    if type(record) ~= "table" then
        return "rejected", recordReason or "not_configured"
    end
    if not (GS.IsSupportedActivation and GS.IsSupportedActivation(record.activation)) then
        return "rejected", "unsupported_activation"
    end
    -- Authenticated live cutover conflict fail-closes production campaign writes (#389).
    if GS.LiveAccountingWritesBlocked then
        local blocked, blockReason = GS.LiveAccountingWritesBlocked(record, context)
        if blocked then
            return "rejected", blockReason or "live_activation_conflict"
        end
    end

    local ops = record.operations
    local existing = ops.records[op.id]
    if existing then
        -- Exact canonical-body equality only; abbreviated field matches are conflicts.
        if GS._DeepEqualOps and GS._DeepEqualOps(existing, stored) then
            return "duplicate", "duplicate"
        end
        if GS._RetainConflict and not GS._RetainConflict(ops, stored) then
            return "rejected", "full"
        end
        return "rejected", "id_conflict"
    end

    if ops.pending and ops.pending[op.id] then
        local pendingBody = ops.pending[op.id].body
        if GS._DeepEqualOps and GS._DeepEqualOps(pendingBody, stored) then
            local validRetry, verrRetry = GS:ValidateCampaignOperation(op, context)
            if not validRetry then
                if verrRetry == "stale_base" then
                    return "pending", verrRetry
                end
                return "rejected", verrRetry or "unauthorized"
            end
            -- Exact pending retry: fall through to accept.
        else
            if GS._RetainConflict and not GS._RetainConflict(ops, stored) then
                return "rejected", "full"
            end
            return "rejected", "id_conflict"
        end
    elseif ops.conflicts and ops.conflicts[op.id] then
        return "rejected", "id_conflict"
    end

    local valid, verr = GS:ValidateCampaignOperation(op, context)
    if not valid then
        if verr == "stale_base" and GS._AdmitPendingOrConflict then
            local status, reason = GS._AdmitPendingOrConflict(ops, stored, verr)
            return status, reason
        end
        return "rejected", verr or "unauthorized"
    end

    -- Capacity checks BEFORE any mutation.
    local acceptedCount = CountMap(ops.records)
    if acceptedCount >= GS.MAX_ACCEPTED_OPERATIONS then
        return "rejected", "full"
    end
    if GS.CountCampaignHeaders(record) >= GS.MAX_CAMPAIGNS then
        return "rejected", "full"
    end
    if record.campaigns[op.id] ~= nil then
        -- Distinct logical reset must not collide with an existing campaign id.
        return "rejected", "id_conflict"
    end

    local cfg = record.accounting and record.accounting._consumables
    if type(cfg) ~= "table" or type(cfg.requestedItems) ~= "table" then
        return "rejected", "invalid_accounting"
    end

    local parentId = record.currentCampaignId
    local archiveExisted = parentId
        and record.campaignArchives
        and record.campaignArchives[parentId] ~= nil
    if parentId then
        local archiveOk, archiveErr = ArchiveCurrentCampaignConfig(record, parentId, op.timestamp)
        if not archiveOk then
            return "rejected", archiveErr or "full"
        end
    end
    local archiveInserted = parentId
        and not archiveExisted
        and record.campaignArchives
        and record.campaignArchives[parentId] ~= nil

    -- Capture bank context without verification (may be unavailable).
    local contextCapture = GS.CaptureBankContext(cfg.bankTab)
    local contextStatus = contextCapture.status or "unavailable"
    local contextObservedAt = contextCapture.observedAt
    local contextRecordCount = contextCapture.recordCount
    if contextStatus == "unavailable" then
        -- Honest omission of observation evidence for unavailable.
        contextObservedAt = contextCapture.observedAt
        contextRecordCount = nil
    end

    local header = {
        schemaVersion = GS.SCHEMA_VERSION,
        campaignId = op.id,
        datasetId = record.datasetId,
        guildKey = op.guildKey,
        parentCampaignId = parentId,
        resetOperationId = op.id,
        createdByGuid = op.actorGuid,
        createdByName = op.actorName,
        startedAt = op.timestamp,
        bankTabAtStart = cfg.bankTab,
        boundaryVersion = 1,
        boundaryKind = "new-goal",
        contextStatus = contextStatus,
        contextObservedAt = contextObservedAt,
        contextRecordCount = contextRecordCount,
    }
    local headerOk, headerErr = GS.ValidateCampaignBoundary(header, record, op.guildKey)
    if not headerOk then
        if archiveInserted and record.campaignArchives then
            record.campaignArchives[parentId] = nil
        end
        return "rejected", headerErr or "invalid_campaign"
    end

    -- Retain the original eligibility object for rollback. Do not walk/copy
    -- eligibility.items: install a fresh container for the new campaign instead.
    local previousItems = cfg.requestedItems
    local previousRecipes = cfg.recipes
    local previousGeneration = cfg.generation
    local previousEligibility = cfg.eligibility
    local previousConfigSeq = cfg.configSeq
    local previousCurrent = record.currentCampaignId
    local previousHead = ops.heads and ops.heads[GS.CAMPAIGN_TARGET_KEY]
    local previousPending = ops.pending and ops.pending[stored.id] or nil
    local observationExisted = record.observations
        and record.observations.byCampaign
        and record.observations.byCampaign[op.id] ~= nil
    local contextExisted = record.campaignContext and record.campaignContext[op.id] ~= nil

    cfg.requestedItems = {}
    cfg.recipes = {}
    local currentGen = tonumber(cfg.generation)
    if parentId then
        -- Current campaign generation already validated by archive/admission.
        if not currentGen or currentGen ~= math.floor(currentGen) or currentGen < 1
            or currentGen ~= currentGen or currentGen == math.huge then
            if archiveInserted and record.campaignArchives then
                record.campaignArchives[parentId] = nil
            end
            return "rejected", "invalid_generation"
        end
    else
        -- Pre-campaign setup uses generation 0; reject other malformed values.
        if currentGen == nil then
            currentGen = 0
        end
        if currentGen ~= math.floor(currentGen) or currentGen < 0
            or currentGen ~= currentGen or currentGen == math.huge then
            return "rejected", "invalid_generation"
        end
    end
    local nextGen = currentGen + 1
    cfg.generation = nextGen
    -- Fresh eligibility object so EstablishCampaignBaseline never mutates the prior map.
    cfg.eligibility = {}
    GS.EstablishCampaignBaseline(cfg, op.timestamp)
    -- Live records keep the immutable cutover as an eligibility floor even when
    -- a new campaign starts (startedAt is normally later; fail closed if not).
    if GS.RefreshLiveEligibilityFloor then
        GS.RefreshLiveEligibilityFloor(record)
    end
    -- configSeq bump for projection invalidation without gossip.
    cfg.configSeq = (tonumber(cfg.configSeq) or 0) + 1
    -- Shelve prior-generation ledger rows so the live list cannot permanently
    -- fill across campaign rollovers (projections still walk the archive).
    if GS.ShelvePriorGenerationsOnRecord then
        GS.ShelvePriorGenerationsOnRecord(record)
    end

    record.campaigns[op.id] = header
    record.currentCampaignId = op.id
    local observationInserted = false
    if record.observations.byCampaign[op.id] == nil then
        record.observations.byCampaign[op.id] = {
            schemaVersion = 1,
            seq = 0,
            scopes = {},
        }
        observationInserted = not observationExisted
    end
    StoreContextRecords(record, op.id, contextCapture)
    local contextInserted = not contextExisted
        and record.campaignContext
        and record.campaignContext[op.id] ~= nil

    if GS._StoreAccepted then
        GS._StoreAccepted(ops, stored, GS.CAMPAIGN_TARGET_KEY)
    else
        ops.records[stored.id] = stored
        ops.order[#ops.order + 1] = stored.id
        ops.heads[GS.CAMPAIGN_TARGET_KEY] = stored.id
        if ops.pending then
            ops.pending[stored.id] = nil
        end
        if GS._BumpOpsValidationGen then
            GS._BumpOpsValidationGen(ops)
        end
    end

    -- Post-condition validation: if the guild record would become unusable, roll back.
    local postOk, postErr = GS._ValidateGuildRecordStructure(op.guildKey, record)
    if not postOk then
        cfg.requestedItems = previousItems
        cfg.recipes = previousRecipes
        cfg.generation = previousGeneration
        cfg.eligibility = previousEligibility
        cfg.configSeq = previousConfigSeq
        record.currentCampaignId = previousCurrent
        record.campaigns[op.id] = nil
        if observationInserted and record.observations and record.observations.byCampaign then
            record.observations.byCampaign[op.id] = nil
        end
        if contextInserted and record.campaignContext then
            record.campaignContext[op.id] = nil
        end
        if archiveInserted and record.campaignArchives then
            record.campaignArchives[parentId] = nil
        end
        ops.records[stored.id] = nil
        if ops.order[#ops.order] == stored.id then
            ops.order[#ops.order] = nil
        end
        if ops.heads then
            ops.heads[GS.CAMPAIGN_TARGET_KEY] = previousHead
        end
        if previousPending then
            ops.pending = ops.pending or {}
            ops.pending[stored.id] = previousPending
        elseif ops.pending then
            ops.pending[stored.id] = nil
        end
        if GS._BumpOpsValidationGen then
            GS._BumpOpsValidationGen(ops)
        end
        DebugWarn("campaign apply rolled back: %s", tostring(postErr))
        return "rejected", postErr or "invalid_record"
    end

    DebugInfo("started campaign id=%s parent=%s context=%s",
        tostring(op.id), tostring(parentId), tostring(contextStatus))
    if GS._NotifyLocalDurableChange then
        GS._NotifyLocalDurableChange("campaign")
    end
    return "accepted", nil
end
