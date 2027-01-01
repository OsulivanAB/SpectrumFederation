-- Developer-only performance probe (issue #514). Off unless a developer runs
-- /sf perf start, or /sf perf login before a reload.
--
-- While off it installs nothing: no wrappers, no frame script, no events. While
-- on it replaces the listed addon functions with timing wrappers and samples
-- frame durations; stopping restores the originals. It reads nothing from the
-- arguments except a known message type, keeps everything in memory, records no
-- character or profile names, and prints nothing to chat. A report is written
-- to the debug log, which the Debugging page shows and can copy.
--
-- Timings are of instrumented calls only and include whatever they call. Frame
-- durations are the client's own and include the engine and every other addon.

local addonName, SF = ...

SF.PerfProbe = SF.PerfProbe or {}
local Probe = SF.PerfProbe

Probe.active = false

-- Upper edges, in milliseconds, of the histogram bins.
local EDGES = {
    0.1, 0.25, 0.5, 1, 2, 3, 4, 5, 6, 8, 10, 12, 16, 20, 25, 33, 40, 50, 66,
    100, 150, 200, 300, 500, 750, 1000, 2000, 5000,
}
-- Diagnostic marks only, not pass/fail limits.
local UNIT_MARKS = { 2, 5 }
local FRAME_MARKS = { 33, 100 }
local WORST_KEPT = 10
local REPORT_UNITS = 30

local data
local installed = {}
local missing = {}
local depth = 0
local frameAddonMs = 0
local responseFor = nil
local builtPage = false -- a settings page was built during the current action
local session = nil -- shared by the wrappers of one Start, dead after Stop
local sampler

local function Clock()
    if GetTimePreciseSec then
        return GetTimePreciseSec() * 1000
    end
    return debugprofilestop()
end

local function NewStat(marks)
    local stat = { n = 0, total = 0, max = 0, first = nil, bins = {}, marks = marks, over = {} }
    for i = 1, #marks do stat.over[i] = 0 end
    return stat
end

local function Add(stat, ms)
    stat.n = stat.n + 1
    stat.total = stat.total + ms
    if stat.first == nil then stat.first = ms end
    if ms > stat.max then stat.max = ms end
    for i = 1, #stat.marks do
        if ms > stat.marks[i] then stat.over[i] = stat.over[i] + 1 end
    end
    local bin = #EDGES + 1
    for i = 1, #EDGES do
        if ms <= EDGES[i] then
            bin = i
            break
        end
    end
    stat.bins[bin] = (stat.bins[bin] or 0) + 1
end

-- The upper edge of the bin holding this quantile, never above the maximum.
local function Quantile(stat, q)
    local rank, seen = math.max(1, math.ceil(stat.n * q)), 0
    for i = 1, #EDGES + 1 do
        seen = seen + (stat.bins[i] or 0)
        if seen >= rank then
            return math.min(EDGES[i] or stat.max, stat.max)
        end
    end
    return stat.max
end

local function StatIn(map, key, marks)
    local stat = map[key]
    if not stat then
        stat = NewStat(marks)
        map[key] = stat
    end
    return stat
end

local function Context()
    if data.encounter then return "encounter" end
    if InCombatLockdown and InCombatLockdown() then return "combat" end
    return "other"
end

local function NoteWorst(label, ms)
    local worst = data.worst
    if #worst >= WORST_KEPT and ms <= worst[#worst].ms then return end
    local at = #worst + 1
    for i = 1, #worst do
        if ms > worst[i].ms then
            at = i
            break
        end
    end
    table.insert(worst, at, { label = label, ms = ms, context = Context(), at = Clock() - data.startedAt })
    worst[WORST_KEPT + 1] = nil
end

local function Reset()
    data = {
        startedAt = Clock(),
        units = {},
        responses = {},
        frames = {},
        frameAddon = NewStat(UNIT_MARKS),
        worst = {},
        encounters = 0,
        encounter = false,
        jobs = NewStat(UNIT_MARKS),
        lastJob = SF.LootJobs and SF.LootJobs.lastJob or nil,
    }
    depth, frameAddonMs, responseFor = 0, 0, nil
end

-- `respond` marks a user action, whose next frame is sampled: true to name the
-- sample after the unit, or a function that names it from where the action led.
local function Finish(own, label, started, respond, ...)
    local ms = Clock() - started
    if depth > 0 then depth = depth - 1 end
    -- A clock another addon reset can read backwards.
    if own.on and ms >= 0 then
        Add(StatIn(data.units, label, UNIT_MARKS), ms)
        if depth == 0 then
            frameAddonMs = frameAddonMs + ms
            NoteWorst(label, ms)
            if respond then
                responseFor = type(respond) == "function" and respond(label) or label
            end
        end
    end
    return ...
end

-- A hook installed over a wrapper keeps it alive after Stop. It checks its own
-- session, not whether the probe is on, so a later Start cannot revive it.
local function Wrap(own, target, original)
    local label, respond = target.label, target.respond
    return function(...)
        local jobs = SF.LootJobs
        -- Inside a background job a call can pause, and its time would include
        -- the frames it waited. The lane's own slice times cover that work.
        if not own.on or Probe.quiet or (jobs and jobs.running) then
            return original(...)
        end
        local name = type(label) == "function" and label(...) or label
        if respond and depth == 0 then builtPage = false end
        if target.builds then builtPage = true end
        depth = depth + 1
        local started = Clock()
        return Finish(own, name, started, respond, original(...))
    end
end

-- A settings click: the page it led to, and whether that page had to be built.
local function NavigationResponse(label)
    local window = SF.SettingsWindow
    if not (window.frame and window.frame:IsShown()) then return label .. " close" end
    return string.format("%s %s %s", label, tostring(window.currentPageId), builtPage and "first" or "repeat")
end

-- /sf loot and the toggle call ShowWindow even when the window may not open,
-- outside a raid for one. Keep those frames apart from real opens.
local function ShowResponse(label)
    if SF.LootHelperWindow.Controller:IsWindowShown() then return label end
    return label .. " rejected"
end

local function MessageLabel(prefix, position)
    local known = {}
    local sync = SF.LootHelperSync
    for _, value in pairs(sync and sync.MSG or {}) do known[value] = true end
    return function(...)
        local msgType = select(position, ...)
        if msgType ~= nil and known[msgType] then return prefix .. msgType end
        return prefix .. "other"
    end
end

-- { owner, function name, label, user action response, builds a settings page }
local function Targets()
    local list = {}
    local function add(owner, ownerName, name, label, respond, builds)
        list[#list + 1] = {
            owner = owner, ownerName = ownerName, name = name,
            label = label, respond = respond, builds = builds,
        }
    end

    add(SF, "SF", "InitializeLootHelperDatabase", "login:database")

    local comm, codec, sync, profile = SF.LootHelperComm, SF.SyncProtocol, SF.LootHelperSync, SF.LootProfile
    add(comm, "Comm", "Send", MessageLabel("send:", 3))
    add(comm, "Comm", "OnCommReceived", "comm:receive")
    add(codec, "SyncProtocol", "EncodePayloadTable", "codec:encode")
    add(codec, "SyncProtocol", "DecodePayloadTable", "codec:decode")

    add(sync, "Sync", "OnControlMessage", MessageLabel("recv:", 3))
    add(sync, "Sync", "OnBulkMessage", MessageLabel("recv:", 3))
    local syncCalls = {
        "StartSession", "ReannounceSession", "TakeoverSession", "EndSession", "BroadcastSessionHeartbeat",
        "SendJoinStatus", "BuildProfileSnapshot", "PublishRCIntegrationConfig", "RebuildProfile",
        "BackfillAutomaticBisOnPromotion", "_DrainAutomaticBisBackfill",
    }
    for i = 1, #syncCalls do
        add(sync, "Sync", syncCalls[i], "sync:" .. syncCalls[i])
    end
    local profileCalls = {
        "TryAddRCLootCouncilAward", "TryAddBonusRoll", "AddLootLog", "MergeLogTables",
        "ImportSnapshot", "ExportSnapshot",
        -- One batch of the BiS backfill. Later batches run from a timer.
        "_PumpAutomaticBisBackfill",
    }
    for i = 1, #profileCalls do
        add(profile, "LootProfile", profileCalls[i], "loot:" .. profileCalls[i])
    end

    local settings = SF.SettingsWindow
    -- The ways a player moves around the settings window. Refreshes the addon
    -- runs on its own do not come through these.
    local navigation = {
        { "Toggle", "ui:settingsToggle" },
        { "ShowPage", "ui:settingsShowPage" },
        { "SelectCategory", "ui:settingsSelectCategory" },
        { "SelectTab", "ui:settingsSelectTab" },
        { "ActivateSearchEnter", "ui:settingsSearchEnter" },
    }
    for i = 1, #navigation do
        add(settings, "SettingsWindow", navigation[i][1], navigation[i][2], NavigationResponse)
    end
    -- Every show and hide goes through these two, the toggle included.
    local window = SF.LootHelperWindow and SF.LootHelperWindow.Controller
    add(window, "LootWindow", "ShowWindow", "ui:lootWindowShow", ShowResponse)
    add(window, "LootWindow", "HideWindow", "ui:lootWindowHide", true)
    add(window, "LootWindow", "RefreshRoster", "ui:lootWindowRefresh")
    for id, page in pairs(SF.SettingsUI and SF.SettingsUI.pagesById or {}) do
        add(page, "page " .. id, "Build", "page:" .. id .. ":build", nil, true)
        if page.Refresh then
            add(page, "page " .. id, "Refresh", "page:" .. id .. ":refresh")
        end
    end
    return list
end

local function Install()
    missing = {}
    session = { on = true }
    for _, target in ipairs(Targets()) do
        local owner = target.owner
        local original = owner and owner[target.name]
        if type(original) == "function" then
            local wrapper = Wrap(session, target, original)
            installed[#installed + 1] = {
                owner = owner, name = target.name, original = original, wrapper = wrapper,
                -- A method found through a metatable is shadowed, then removed.
                own = rawget(owner, target.name),
            }
            owner[target.name] = wrapper
        else
            missing[#missing + 1] = tostring(target.ownerName) .. "." .. target.name
        end
    end
end

local function Uninstall()
    if session then session.on = false end
    for i = #installed, 1, -1 do
        local entry = installed[i]
        -- Leave a later replacement alone; the wrapper left under it is dead.
        if rawget(entry.owner, entry.name) == entry.wrapper then
            entry.owner[entry.name] = entry.own
        end
        installed[i] = nil
    end
end

local function OnUpdate(_, elapsed)
    if not Probe.active then return end
    local ms = (elapsed or 0) * 1000
    local addonMs, response = frameAddonMs, responseFor
    frameAddonMs, responseFor, depth = 0, nil, 0
    Probe.quiet = false

    local job = SF.LootJobs and SF.LootJobs.lastJob
    if job and job ~= data.lastJob then
        data.lastJob = job
        if job.maxSliceMs then Add(data.jobs, job.maxSliceMs) end
    end

    -- A loading screen is the client loading, not a hitch during play.
    if data.loading then return end
    if data.skipFrame then
        data.skipFrame = false
        return
    end

    local context = Context()
    Add(StatIn(data.frames, context, FRAME_MARKS), ms)
    if addonMs > 0 then Add(data.frameAddon, addonMs) end
    if response then Add(StatIn(data.responses, response, FRAME_MARKS), ms) end
end

local function OnEvent(_, event)
    if not data then return end
    if event == "ENCOUNTER_START" then
        data.encounter = true
        data.encounters = data.encounters + 1
    elseif event == "ENCOUNTER_END" then
        data.encounter = false
    elseif event == "LOADING_SCREEN_ENABLED" then
        data.loading = true
    elseif event == "LOADING_SCREEN_DISABLED" then
        data.loading = false
        data.skipFrame = true
    end
end

local EVENTS = { "ENCOUNTER_START", "ENCOUNTER_END", "LOADING_SCREEN_ENABLED", "LOADING_SCREEN_DISABLED" }

-- Function Append a line to the debug log, whether or not debug logging is on.
-- @param line string
-- @return nil
local function Emit(line)
    local db = SF.debugDB
    if not (db and db.logs) then return end
    local logs = db.logs
    logs[#logs + 1] = {
        timestamp = GetServerTime and GetServerTime() or 0,
        level = "INFO",
        category = "PERF",
        message = line,
    }
    local max = db.maxEntries or 500
    while #logs > max do table.remove(logs, 1) end
end

-- Function Start measuring. Clears anything measured before.
-- @param duringLogin boolean|nil True when the client is still loading
-- @return boolean False when already on
function Probe:Start(duringLogin)
    if self.active then return false end
    Reset()
    data.loading = duringLogin == true
    data.skipFrame = true
    Install()
    self.active = true
    if not sampler then
        sampler = CreateFrame("Frame")
    end
    sampler:SetScript("OnUpdate", OnUpdate)
    sampler:SetScript("OnEvent", OnEvent)
    for i = 1, #EVENTS do sampler:RegisterEvent(EVENTS[i]) end
    sampler:Show()
    Emit("PERF started")
    return true
end

-- Function Stop measuring and restore the original functions. Data is kept.
-- @return boolean False when already off
function Probe:Stop()
    if not self.active then return false end
    self.active = false
    data.endedAt = Clock()
    Uninstall()
    sampler:SetScript("OnUpdate", nil)
    sampler:SetScript("OnEvent", nil)
    for i = 1, #EVENTS do sampler:UnregisterEvent(EVENTS[i]) end
    sampler:Hide()
    Emit("PERF stopped")
    return true
end

local function Sorted(map, field)
    local keys = {}
    for key in pairs(map) do keys[#keys + 1] = key end
    table.sort(keys, function(a, b)
        if map[a][field] ~= map[b][field] then return map[a][field] > map[b][field] end
        return a < b
    end)
    return keys
end

local function Summary(stat)
    return string.format("n=%d p50<=%.1f p95<=%.1f p99<=%.1f max=%.1f over%d=%d over%d=%d",
        stat.n, Quantile(stat, 0.5), Quantile(stat, 0.95), Quantile(stat, 0.99), stat.max,
        stat.marks[1], stat.over[1], stat.marks[2], stat.over[2])
end

local function DatasetLine()
    local db = SF.lootHelperDB
    local profile = db and db.profiles and db.profiles[db.activeProfileId]
    local rows, members = 0, 0
    if profile then
        rows = type(profile._lootLogs) == "table" and #profile._lootLogs or 0
        members = profile.GetMemberList and #profile:GetMemberList() or 0
    end
    local version = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(addonName, "Version")
    local build = GetBuildInfo and GetBuildInfo()
    return string.format("PERF data: activeProfileRows=%d members=%d group=%d client=%s addon=%s",
        rows, members, GetNumGroupMembers and GetNumGroupMembers() or 0, tostring(build), tostring(version))
end

-- Function The measurements so far, one string per line.
-- @return table lines
function Probe:Report()
    if not data then return { "PERF no data: run /sf perf start first" } end
    local lines = {}
    local function line(text, ...)
        lines[#lines + 1] = string.format(text, ...)
    end
    line("PERF report: %.1f s measured, %d encounter(s), times in ms",
        ((data.endedAt or Clock()) - data.startedAt) / 1000, data.encounters)
    lines[#lines + 1] = DatasetLine()
    for _, context in ipairs({ "encounter", "combat", "other" }) do
        local stat = data.frames[context]
        if stat then line("PERF frame time [%s]: %s", context, Summary(stat)) end
    end
    if data.frameAddon.n > 0 then
        line("PERF addon time per frame (frames with measured work): %s", Summary(data.frameAddon))
    end
    local units = Sorted(data.units, "max")
    for i = 1, math.min(#units, REPORT_UNITS) do
        local stat = data.units[units[i]]
        line("PERF unit %s: %s total=%.1f first=%.1f", units[i], Summary(stat), stat.total, stat.first)
    end
    if #units > REPORT_UNITS then line("PERF %d further unit(s) with smaller maxima", #units - REPORT_UNITS) end
    for _, label in ipairs(Sorted(data.responses, "max")) do
        line("PERF frame after %s: %s", label, Summary(data.responses[label]))
    end
    for i = 1, #data.worst do
        local w = data.worst[i]
        line("PERF worst %d: %s %.1f [%s] at +%.0f s", i, w.label, w.ms, w.context, w.at / 1000)
    end
    if data.jobs.n > 0 then line("PERF background job worst slice: %s", Summary(data.jobs)) end
    if #missing > 0 then line("PERF not present, so not measured: %s", table.concat(missing, ", ")) end
    return lines
end

-- Opening the report is not part of what is measured.
local function ShowDebugPage()
    if SF.SettingsWindow and SF.SettingsWindow.ShowPage then
        Probe.quiet = Probe.active
        if data then data.skipFrame = true end
        SF.SettingsWindow:ShowPage("debugging")
        Probe.quiet = false
    end
end

-- Function /sf perf start | stop | report | reset | login
-- @param args string
-- @return nil
function Probe:Command(args)
    args = tostring(args or ""):match("^%s*(.-)%s*$"):lower()
    if args == "start" then
        if not self:Start() then Emit("PERF already on") end
    elseif args == "stop" then
        if not self:Stop() then Emit("PERF already off") end
    elseif args == "reset" then
        if data then
            -- A pull that is running when the figures are cleared goes on.
            local pull = self.active and data.encounter
            Reset()
            if pull then data.encounter, data.encounters = true, 1 end
            data.endedAt = not self.active and data.startedAt or nil
        end
        Emit("PERF data cleared")
    elseif args == "login" then
        if SF.debugDB then SF.debugDB.perfNextLogin = true end
        Emit("PERF will start at the next login or /reload, once")
        ShowDebugPage()
    elseif args == "report" then
        -- Read before opening the page, so the page is not in the figures.
        for _, text in ipairs(self:Report()) do Emit(text) end
        ShowDebugPage()
    else
        Emit("PERF " .. (self.active and "on" or "off") .. ". Use: /sf perf start, stop, report, reset, login")
        ShowDebugPage()
    end
end

-- Function Honour a one-time /sf perf login request. Called once at login,
-- before the Loot Helper database is loaded.
-- @return nil
function Probe:StartIfRequested()
    local db = SF.debugDB
    if db and db.perfNextLogin then
        db.perfNextLogin = nil
        self:Start(true)
    end
end

-- Function Register /sf perf, left out of /sf help.
-- @return nil
function Probe:RegisterCommand()
    if SF.RegisterSlashCommand then
        SF:RegisterSlashCommand("perf", function(args) Probe:Command(args) end,
            "Developer performance measurement", { hidden = true })
    end
end
