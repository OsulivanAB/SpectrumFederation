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

    -- A call inside a lane job may yield; it is passed through untimed.
    local jobs = a.SF.LootJobs or {}
    a.SF.LootJobs = jobs
    local yielding = { Build = function() coroutine.yield("paused") return "done" end }
    a.SF.SettingsUI.pagesById.yielding = yielding
    Probe:Stop()
    Probe:Start()
    jobs.running = {}
    local co = coroutine.create(function() return yielding:Build() end)
    local _, first = coroutine.resume(co)
    local _, second = coroutine.resume(co)
    jobs.running = nil
    check(first == "paused" and second == "done", "a measured function can still yield inside a job")
    equal(Find(Probe:Report(), "page:yielding"), nil, "and is not timed there")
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
    check(Find(lines, "PERF frame after page:slow:build: n=2 "), "the frame after a UI action is recorded")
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
