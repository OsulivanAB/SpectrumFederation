-- The developer performance probe (issue #514): off by default, transparent
-- when on, and gone when stopped.
-- Run from the repository root: lua5.1 tests/lua/perf_probe_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD, MEMBER, WINNER = "Alpha-Garona", "Bravo-Garona", "Winner-Garona"
local PROBE = "SpectrumFederation/modules/Diagnostics/PerfProbe.lua"

local function LoadInto(peer, path)
    local chunk = assert(loadfile(path), path)
    setfenv(chunk, peer.env)
    chunk("SpectrumFederation", peer.SF)
end

local function Plain(value)
    if type(value) == "function" then return nil end
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = Plain(v) end
    return out
end

local function Same(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do
        if not Same(v, b[k]) then return false end
    end
    for k in pairs(b) do
        if a[k] == nil then return false end
    end
    return true
end

-- A clock only the test moves, so timings are exact.
local function Clocked(peer)
    local clock = { ms = 0 }
    peer.env.GetTimePreciseSec = function() return clock.ms / 1000 end
    return clock
end

local function Lines(peer)
    local out = {}
    for _, entry in ipairs(peer.env.SpectrumFederationDebugDB.logs) do
        if entry.category == "PERF" then out[#out + 1] = entry.message end
    end
    return out
end

local function Find(lines, pattern)
    for _, line in ipairs(lines) do
        if line:find(pattern) then return line end
    end
end

-- The sampler is the last frame the probe made.
local function Sampler(peer)
    for i = #peer.frames, 1, -1 do
        if peer.frames[i].scripts.OnUpdate then return peer.frames[i] end
    end
end

local function Snapshot(peer)
    local out = {}
    local functions = {
        { peer.Sync, "OnControlMessage" }, { peer.Sync, "OnBulkMessage" }, { peer.Sync, "BuildProfileSnapshot" },
        { peer.SF.LootProfile, "TryAddRCLootCouncilAward" }, { peer.SF.LootProfile, "MergeLogTables" },
        { peer.SF.LootProfile, "_PumpAutomaticBisBackfill" },
        { peer.SF, "InitializeLootHelperDatabase" }, { peer.SF.LootHelperComm, "Send" },
    }
    for i, entry in ipairs(functions) do
        out[i] = { entry[1], entry[2], entry[1][entry[2]] }
    end
    return out
end

local function Unchanged(snapshot)
    for _, entry in ipairs(snapshot) do
        if entry[1][entry[2]] ~= entry[3] then return false, entry[2] end
    end
    return true
end

local function World()
    local w = H.NewWorld()
    local a, b = w:Peer(COORD), w:Peer(MEMBER)
    a.SF.SettingsUI = { pagesById = {} }
    -- PLAYER_LOGIN points the addon at the saved debug log.
    a.SF.debugDB = a.env.SpectrumFederationDebugDB
    b.SF.debugDB = b.env.SpectrumFederationDebugDB
    a:CreateProfile("Raid", { COORD, MEMBER, WINNER }, {})
    b:ImportFrom(a)
    a.SF.SettingsUI.pagesById = {}
    assert(a.Sync:StartSession(a.profileId))
    w:Run(5)
    return w, a, b
end

-- Disabled by default ---------------------------------------------------------

do
    local w, a = World()
    local before = Snapshot(a)
    local frames = #a.frames
    local debugBefore = #a.env.SpectrumFederationDebugDB.logs
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    equal(Probe.active, false, "the probe is off when loaded")
    check(Unchanged(before), "loading it replaces no function")
    equal(#a.frames, frames, "loading it makes no frame")
    Probe:StartIfRequested()
    equal(Probe.active, false, "a login without a request leaves it off")
    check(Unchanged(before), "and replaces nothing")
    equal(#a.env.SpectrumFederationDebugDB.logs, debugBefore, "and writes nothing")
    equal(a.env.SpectrumFederationDebugDB.perfNextLogin, nil, "no request is stored by default")
    equal(Find(Probe:Report(), "no data") ~= nil, true, "a report before any start says there is no data")
    equal(#w.errors, 0, "no errors")
end

-- Off again, and a later replacement is left alone ----------------------------

do
    local _, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    Clocked(a)
    local before = Snapshot(a)
    check(Probe:Start(), "starts")
    equal(Probe:Start(), false, "a second start does nothing")
    check(a.Sync.OnControlMessage ~= before[1][3], "entry points are wrapped while on")
    check(Probe:Stop(), "stops")
    equal(Probe:Stop(), false, "a second stop does nothing")
    local ok, name = Unchanged(before)
    check(ok, "stopping restores the original functions " .. tostring(name or ""))
    equal(Sampler(a), nil, "no frame script is left running")

    check(Probe:Start(), "starts again")
    local replacement = function() end
    a.Sync.BuildProfileSnapshot = replacement
    Probe:Stop()
    equal(a.Sync.BuildProfileSnapshot, replacement, "a function replaced after starting is not undone")
end

-- The same work gives the same result -----------------------------------------

local function Scripted(measured)
    local w, a, b = World()
    local clock
    if measured then
        for _, peer in ipairs({ a, b }) do
            LoadInto(peer, PROBE)
            clock = Clocked(peer)
            peer.SF.PerfProbe:Start()
        end
    end
    for i = 1, 3 do
        assert(a:Award(COORD, WINNER, a:History("100-" .. i, WINNER, 19000 + i)))
        w:Run(2)
    end
    a.Sync:BroadcastSessionHeartbeat()
    w:Run(40)
    local function Logs(peer)
        local out = {}
        for i, log in ipairs(peer:Profile()._lootLogs) do
            local row = Plain(log:ToTable())
            if row._eventType ~= "PROFILE_CREATION" then out[#out + 1] = row end
        end
        return out
    end
    local types = {}
    for _, message in ipairs(w.sent) do types[#types + 1] = message.from .. " " .. message.msgType end
    assert(#w.errors == 0, tostring(w.errors[1]))
    return { a = Logs(a), b = Logs(b), sent = types, printed = #a.printed + #b.printed }, a, b, clock
end

do
    local plain = Scripted(false)
    local measured = Scripted(true)
    check(#plain.a > 5 and #plain.b > 5, "the script writes and syncs rows")
    check(Same(plain.a, measured.a), "the writer stores the same rows with the probe on")
    check(Same(plain.b, measured.b), "the receiver stores the same rows with the probe on")
    check(Same(plain.sent, measured.sent), "the same messages are sent in the same order")
    equal(measured.printed, plain.printed, "the probe prints nothing to chat")
end

-- What is recorded, and what is not -------------------------------------------

do
    local w, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    local clock = Clocked(a)
    local page = {
        id = "slow",
        Build = function(_, ms, ...)
            clock.ms = clock.ms + ms
            return ...
        end,
    }
    a.SF.SettingsUI = { pagesById = { slow = page } }
    local build = page.Build
    local saved = Plain(a.env.SpectrumFederationDB)
    Probe:Start()
    check(page.Build ~= build, "registered settings pages are measured")

    local x, y, z = page:Build(7, 1, nil, 3)
    check(x == 1 and y == nil and z == 3, "arguments and every return value pass through")
    page:Build(1)
    local ok, err = pcall(page.Build, page, "not a number")
    check(not ok and tostring(err):find("arithmetic") ~= nil, "an error still reaches the caller")

    local frame = Sampler(a)
    frame.scripts.OnUpdate(frame, 0.050) -- the frame after start is not counted
    page:Build(9)
    frame.scripts.OnUpdate(frame, 0.040)
    frame.scripts.OnUpdate(frame, 0.016)
    a.env.InCombatLockdown = function() return true end
    frame.scripts.OnUpdate(frame, 0.016)
    a.env.InCombatLockdown = function() return false end
    frame.scripts.OnEvent(frame, "ENCOUNTER_START")
    frame.scripts.OnUpdate(frame, 0.120)
    frame.scripts.OnEvent(frame, "ENCOUNTER_END")
    frame.scripts.OnEvent(frame, "LOADING_SCREEN_ENABLED")
    frame.scripts.OnUpdate(frame, 4)
    frame.scripts.OnEvent(frame, "LOADING_SCREEN_DISABLED")
    frame.scripts.OnUpdate(frame, 4)

    a.Sync:OnControlMessage(MEMBER, "SES_HEARTBEAT", {}, "RAID")
    a.Sync:OnControlMessage(MEMBER, "MADE_UP_TYPE_" .. MEMBER, {}, "RAID")

    Probe:Stop()

    equal(#w.errors, 0, "no errors")
    check(Same(saved, Plain(a.env.SpectrumFederationDB)), "saved addon data is untouched")
end

do
    local _, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    local clock = Clocked(a)
    local page = { Build = function(_, ms) clock.ms = clock.ms + ms end }
    a.SF.SettingsUI = { pagesById = { slow = page } }
    Probe:Start()
    local frame = Sampler(a)
    frame.scripts.OnUpdate(frame, 0.050)
    page:Build(7)
    page:Build(1)
    frame.scripts.OnUpdate(frame, 0.040)
    page:Build(9)
    frame.scripts.OnUpdate(frame, 0.016)
    frame.scripts.OnEvent(frame, "ENCOUNTER_START")
    frame.scripts.OnUpdate(frame, 0.120)
    frame.scripts.OnEvent(frame, "LOADING_SCREEN_ENABLED")
    frame.scripts.OnUpdate(frame, 4)
    a.Sync:OnControlMessage(MEMBER, "MADE_UP_TYPE_" .. MEMBER, {}, "RAID")
    local lines = Probe:Report()
    local unit = Find(lines, "PERF unit page:slow:build")
    check(unit and unit:find("n=3 ") and unit:find("max=9.0") and unit:find("total=17.0")
        and unit:find("first=7.0") and unit:find("over2=2 ") and unit:find("over5=2"),
        "a unit reports count, worst, total, first call and the marks: " .. tostring(unit))
    local other = Find(lines, "PERF frame time %[other%]")
    check(other and other:find("n=2 ") and other:find("max=40.0") and other:find("over33=1"),
        "frame times exclude the first frame: " .. tostring(other))
    check(Find(lines, "PERF frame time %[encounter%]: n=1 "), "encounter frames are kept apart")
    equal(Find(lines, "max=4000"), nil, "loading screen frames are not counted")
    local perFrame = Find(lines, "PERF addon time per frame")
    check(perFrame and perFrame:find("max=9.0") and perFrame:find("n=2 "),
        "addon time is summed per frame: " .. tostring(perFrame))
    equal(Find(lines, "PERF frame after"), nil, "a page built outside a click is not a response")
    check(Find(lines, "PERF worst 1: page:slow:build 9.0"), "the worst single units are listed")
    check(Find(lines, "PERF unit recv:other"), "an unknown message type does not make its own label")
    local named = false
    for _, line in ipairs(lines) do
        for _, name in ipairs({ "Alpha", "Bravo", "Winner", "Garona" }) do
            if line:find(name) then named = true end
        end
    end
    check(not named, "the report names no character")
end

-- A hook installed over a wrapper keeps that wrapper underneath ---------------

do
    local _, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    local clock = Clocked(a)
    local page = { Build = function(_, ms) clock.ms = clock.ms + ms end }
    a.SF.SettingsUI = { pagesById = { hooked = page } }
    -- What hooksecurefunc does: replace the method with one that calls it.
    local function Hook()
        local under = page.Build
        page.Build = function(...) under(...) end
    end

    for _ = 1, 2 do
        Probe:Start()
        Hook()
        Probe:Stop()
    end
    page:Build(3)
    Probe:Start()
    page:Build(5)
    local unit = Find(Probe:Report(), "PERF unit page:hooked:build")
    check(unit and unit:find("n=1 ") and unit:find("total=5.0"),
        "after restarting, a hooked call is counted once: " .. tostring(unit))
    Probe:Stop()
end

-- The loot window is shown and hidden by more than the toggle -----------------

do
    local _, a = World()
    a.SF.LootHelperWindow = a.SF.LootHelperWindow or {}
    LoadInto(a, "SpectrumFederation/modules/UI/LootHelper/Controller.lua")
    local window = a.SF.LootHelperWindow.Controller
    local inRaid = false
    a.env.IsInRaid = function() return inRaid end
    a.SF.lootHelperDB = { enabled = true, showWindowOutsideRaid = false }
    a.SF.GetActiveProfile = function() return {} end
    -- Only the widgets are stubbed; eligibility, showing, hiding and closing
    -- are production.
    local frame = { shown = false }
    function frame:Show() self.shown = true end
    function frame:Hide() self.shown = false end
    function frame:IsShown() return self.shown end
    window.GetFrame = function() return frame end
    for _, name in ipairs({ "RefreshTitle", "RequestRefresh", "_SyncReadinessListener", "_UnbindReadinessListener" }) do
        window[name] = function() end
    end
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    Clocked(a)
    Probe:Start()
    local sampler = Sampler(a)
    local function Frame() sampler.scripts.OnUpdate(sampler, 0.016) end
    Frame()

    -- Outside a raid the window may not open.
    local eligible, why = window:ShowWindow("Slash:/sf loot")
    Frame()
    check(eligible == false and why == "not_in_raid", "a refused show still returns why")
    eligible, why = window:ToggleWindow()
    Frame()
    check(eligible == false and why == "not_in_raid", "so does a refused toggle")
    equal(frame.shown, false, "nothing opened")
    local lines = Probe:Report()
    check(Find(lines, "PERF frame after ui:lootWindowShow rejected: n=2 "), "a refused open is labelled")
    equal(Find(lines, "PERF frame after ui:lootWindowShow: "), nil, "and is not counted as an open")
    check(Find(lines, "PERF unit ui:lootWindowShow: n=2 "), "the refused call is still timed")

    inRaid = true
    eligible, why = window:ShowWindow("Slash:/sf loot") -- /sf loot and the Settings button
    Frame()
    check(eligible == true and why == "in_raid", "an allowed show returns the same as before")
    window:OnCloseClicked() -- the X button
    Frame()
    window:ToggleWindow()
    Frame()
    equal(frame.shown, true, "the toggle opened it")
    equal(window:ToggleWindow(), false, "and closes it again")
    Frame()

    lines = Probe:Report()
    check(Find(lines, "PERF frame after ui:lootWindowHide: n=2 "), "every way of hiding the window is sampled")
    check(Find(lines, "PERF frame after ui:lootWindowShow: n=2 "), "every way of showing it is sampled")
    check(Find(lines, "PERF frame after ui:lootWindowShow rejected: n=2 "), "apart from the refused opens")
    equal(Find(lines, "lootWindowToggle"), nil, "a toggle is not counted a second time")
    Probe:Stop()
end

-- Settings navigation: first and repeat visits, and automatic refreshes ------

do
    local w, a = World()
    local UI = "SpectrumFederation/modules/UI/Settings/"
    local create = a.env.CreateFrame
    a.env.CreateFrame = function(...)
        local frame = create(...)
        frame.SetAllPoints = frame.SetAllPoints or function() end
        frame.Raise = frame.Raise or function() end
        return frame
    end
    a.SF.SettingsUI = nil
    LoadInto(a, UI .. "NavigationModel.lua")
    LoadInto(a, UI .. "Registry.lua")
    local refreshed = 0
    for _, id in ipairs({ "lootHelper", "debugging" }) do
        a.SF.SettingsUI:RegisterPage({
            id = id, name = id,
            Build = function() end,
            Refresh = function() refreshed = refreshed + 1 end,
        })
    end
    LoadInto(a, UI .. "StandaloneWindow.lua")
    local window = a.SF.SettingsWindow
    -- Only the chrome is stubbed; selection, panels and refreshes are production.
    for _, name in ipairs({
        "ApplyPreferredWindowMin", "UpdateContentChrome", "UpdateNavButtonStates",
        "UpdateImpersonationBanner", "RefreshEnablementIfNeeded", "RestoreNormalFrameStrata",
    }) do
        window[name] = function() end
    end
    window.frame, window.contentHost = a.env.CreateFrame(), a.env.CreateFrame()
    local first = a.SF.SettingsUI.pagesById.lootHelper.categoryId
    local second = a.SF.SettingsUI.pagesById.debugging.categoryId

    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    Clocked(a)
    Probe:Start()
    local sampler = Sampler(a)
    local function Frame() sampler.scripts.OnUpdate(sampler, 0.016) end
    local function Samples()
        local count = 0
        for _, line in ipairs(Probe:Report()) do
            count = count + (tonumber(line:match("^PERF frame after .-: n=(%d+) ")) or 0)
        end
        return count
    end
    Frame()

    window:SelectCategory(first) -- the sidebar
    Frame()
    window:SelectCategory(second)
    Frame()
    window:SelectCategory(first)
    Frame()
    local lines = Probe:Report()
    check(Find(lines, "PERF frame after ui:settingsSelectCategory lootHelper first: n=1 "),
        "a first visit from the sidebar is sampled")
    check(Find(lines, "PERF frame after ui:settingsSelectCategory lootHelper repeat: n=1 "),
        "so is a repeat visit")
    equal(Samples(), 3, "one sample for each click")

    local before = refreshed
    window:OnImpersonationChanged()
    Frame()
    window:RevalidateSelection()
    window:RefreshCurrentPage()
    Frame()
    check(refreshed > before, "the pages did refresh")
    equal(Samples(), 3, "an automatic refresh is not a response")
    check(Find(Probe:Report(), "PERF unit page:lootHelper:refresh"), "but its cost is still measured")

    window:Toggle()
    Frame()
    window:Toggle()
    Frame()
    window:ShowPage("debugging")
    Frame()
    window:SelectTab("debugging")
    Frame()
    lines = Probe:Report()
    check(Find(lines, "PERF frame after ui:settingsToggle close: n=1 "), "closing is told apart")
    check(Find(lines, "PERF frame after ui:settingsToggle lootHelper repeat: n=1 "), "from reopening")
    check(Find(lines, "PERF frame after ui:settingsShowPage debugging repeat: n=1 "), "a link to a page is sampled")
    check(Find(lines, "PERF frame after ui:settingsSelectTab debugging repeat: n=1 "), "and a tab click")
    equal(Samples(), 7, "nested calls are not sampled twice")
    Probe:Stop()
    equal(#w.errors, 0, "no errors")
end

-- Clearing the figures during a pull ------------------------------------------

do
    local _, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    Clocked(a)
    Probe:Start()
    local sampler = Sampler(a)
    local function Frame() sampler.scripts.OnUpdate(sampler, 0.016) end
    sampler.scripts.OnEvent(sampler, "ENCOUNTER_START")
    Probe:Command("reset")
    Frame()
    Frame()
    check(Find(Probe:Report(), "PERF frame time %[encounter%]: n=2 "), "a reset keeps the pull that is running")
    check(Find(Probe:Report(), "1 encounter%(s%)"), "and counts it")
    sampler.scripts.OnEvent(sampler, "ENCOUNTER_END")
    Probe:Stop()
    sampler.scripts.OnEvent = nil
    Probe:Start()
    sampler = Sampler(a)
    Frame()
    Frame()
    equal(Find(Probe:Report(), "frame time %[encounter%]"), nil, "a later start does not inherit it")
    Probe:Stop()
end

-- Background jobs are reported by their longest slice -------------------------

do
    local w, a = World()
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    Clocked(a)
    local now = 0
    a.env.debugprofilestop = function()
        now = now + 0.9
        return now
    end
    Probe:Start()
    local sampler = Sampler(a)
    local profile = a:Profile()
    a.SF.LootDerivation.MarkStale(profile)
    a.SF.LootDerivation.Request(profile)
    check(not a.SF.LootJobs.IsIdle(), "the job pauses")
    w:Run(1)
    sampler.scripts.OnUpdate(sampler, 0.016)
    check(a.SF.LootJobs.IsIdle() and a.SF.LootJobs.lastJob.frames > 1, "it ran over several frames")
    check(Find(Probe:Report(), "PERF background job worst slice: n=1 "), "its longest slice is reported")
    Probe:Stop()
    equal(#w.errors, 0, "no errors")
end

-- A backfill goes on from timers, outside every other measured call -----------

do
    local w, a = World()
    local Profile = a.SF.LootProfile
    Profile.AUTO_BIS_BACKFILL_BATCH = 2
    local write = Profile._MaybeWriteAutomaticBisOutcome
    -- Five awards that nobody has given a BiS outcome yet.
    Profile._MaybeWriteAutomaticBisOutcome = function() return false end
    local awards = {}
    for i = 1, 5 do
        local ok, err, key = a:Award(COORD, WINNER, a:History("1800000000-" .. i, WINNER, 19000 + i))
        assert(ok, err)
        awards[i] = key
    end
    w:Run(5)
    LoadInto(a, PROBE)
    local Probe = a.SF.PerfProbe
    local clock = Clocked(a)
    -- Later awards cost more, so the last slice, which only a timer reaches,
    -- is the worst: slices of 2, 6 and 20 ms.
    local costs, written = { 1, 1, 3, 3, 20 }, 0
    Profile._MaybeWriteAutomaticBisOutcome = function(...)
        written = written + 1
        clock.ms = clock.ms + (costs[written] or 0)
        return write(...)
    end
    Probe:Start()
    local sampler = Sampler(a)
    local function Frame() sampler.scripts.OnUpdate(sampler, 0.016) end
    Frame()

    equal(a.Sync:BackfillAutomaticBisOnPromotion(false, "test"), 2, "the first slice reports what it wrote")
    Frame()
    check(a:Profile()._autoBisBackfill ~= nil, "the rest is left for timers")
    local first = Find(Probe:Report(), "PERF addon time per frame")
    check(first and first:find("n=1 ") and first:find("max=2.0 "),
        "the nested first slice adds to its frame once: " .. tostring(first))
    for _ = 1, 2 do
        w:Run(0.05)
        Frame()
    end

    equal(written, 5, "the timers finished the backfill")
    equal(a:Profile()._autoBisBackfill, nil, "nothing is left queued")
    local outcomes = 0
    for i = 1, #awards do
        local _, count = a:OutcomeFor(awards[i])
        outcomes = outcomes + count
    end
    equal(outcomes, 5, "one outcome for each award")

    local lines = Probe:Report()
    local pump = Find(lines, "PERF unit loot:_PumpAutomaticBisBackfill")
    check(pump and pump:find("n=3 ") and pump:find("max=20.0 ") and pump:find("total=28.0 first=2.0"),
        "every slice is timed, the deferred ones too: " .. tostring(pump))
    local promotion = Find(lines, "PERF unit sync:BackfillAutomaticBisOnPromotion")
    check(promotion and promotion:find("n=1 ") and promotion:find("total=2.0 "),
        "the call that started it holds only the first slice: " .. tostring(promotion))
    local frames = Find(lines, "PERF addon time per frame")
    check(frames and frames:find("n=3 ") and frames:find("max=20.0 "),
        "each slice is in its own frame: " .. tostring(frames))
    check(Find(lines, "PERF worst 1: loot:_PumpAutomaticBisBackfill 20%.0 "), "the worst slice is listed")
    check(Find(lines, "PERF worst 2: loot:_PumpAutomaticBisBackfill 6%.0 "), "then the other deferred one")
    check(Find(lines, "PERF worst 3: sync:BackfillAutomaticBisOnPromotion 2%.0 "),
        "and the first counts under its caller")
    Probe:Stop()
    equal(#w.errors, 0, "no errors")
end

-- The slash command ----------------------------------------------------------

do
    local _, a = World()
    LoadInto(a, "SpectrumFederation/modules/SlashCommands.lua")
    LoadInto(a, PROBE)
    a.env.SlashCmdList = {}
    local printed = {}
    for _, name in ipairs({ "PrintSuccess", "PrintInfo", "PrintError", "PrintWarning" }) do
        a.SF[name] = function(_, message) printed[#printed + 1] = tostring(message) end
    end
    local shown = {}
    a.SF.SettingsWindow = { ShowPage = function(_, id) shown[#shown + 1] = id end, Toggle = function() end }
    a.env.string.trim = string.trim
    a.SF:InitializeSlashCommands()
    a.SF.PerfProbe:RegisterCommand()
    local run = a.env.SlashCmdList["SPECFED"]
    Clocked(a)

    run("help")
    check(not Find(printed, "perf"), "/sf help does not list the developer command")
    local helpLines = #printed

    run("perf start")
    equal(a.SF.PerfProbe.active, true, "/sf perf start turns it on")
    run("perf report")
    equal(shown[#shown], "debugging", "the report opens the Debugging page")
    check(Find(Lines(a), "PERF report"), "and is written to the debug log while debug logging is off")
    check(not Find(a.SF.PerfProbe:Report(), "settingsShowPage"), "opening the report is not measured")
    run("perf stop")
    equal(a.SF.PerfProbe.active, false, "/sf perf stop turns it off")
    run("perf login")
    equal(a.env.SpectrumFederationDebugDB.perfNextLogin, true, "/sf perf login stores a one-time request")
    a.SF.PerfProbe:StartIfRequested()
    equal(a.SF.PerfProbe.active, true, "the next login starts it")
    equal(a.env.SpectrumFederationDebugDB.perfNextLogin, nil, "and clears the request")
    a.SF.PerfProbe:Stop()
    equal(#printed, helpLines, "the command prints nothing to chat")

    a.env.SpectrumFederationDebugDB.maxEntries = 20
    for _ = 1, 10 do run("perf report") end
    equal(#a.env.SpectrumFederationDebugDB.logs, 20, "the debug log stays within its limit")
end

-- Packaging order ------------------------------------------------------------

do
    local function Read(path)
        local file = assert(io.open(path, "r"))
        local text = file:read("*a")
        file:close()
        return text
    end
    check(Read("SpectrumFederation/SpectrumFederation.toc"):find("modules/Diagnostics/PerfProbe.lua", 1, true),
        "the TOC loads the probe")
    local main = Read("SpectrumFederation/SpectrumFederation.lua")
    local requested = main:find("PerfProbe:StartIfRequested", 1, true)
    local database = main:find("SF:InitializeLootHelperDatabase()", 1, true)
    check(requested and database and requested < database,
        "a requested login measurement starts before the database loads")
end

finish()
