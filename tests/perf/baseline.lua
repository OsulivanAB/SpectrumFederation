-- Synthetic Loot Helper baseline (issue #514). Loads the production modules
-- through tests/lua/support/peer_harness.lua and times units of addon work.
--
-- Usage, from the repository root:
--   lua5.1 tests/perf/baseline.lua <rows> [equal|skew]
--
-- A unit is one thing the client would run without yielding: a direct call, a
-- timer callback (one frame of a background job) or a delivered addon message.
--
-- These are CPU times of plain Lua 5.1 on this machine. They are not WoW frame
-- times. Encoding and decoding (C_EncodingUtil), item data, UI widgets and the
-- game engine are not included. Use them to compare two revisions on one
-- machine and to see how a path grows with history. Retail figures come from
-- /sf perf, see docs/development/performance.md.

local H = dofile("tests/lua/support/peer_harness.lua")

local ROWS = tonumber(arg and arg[1]) or 500
local SKEW = (arg and arg[2]) == "skew" and 3600 or 0
local UNDECIDED_AWARDS = 25 -- awards left without a BiS outcome, for backfill
local BEHIND_ROWS = 150 -- about one raid night

local w = H.NewWorld()

local function Plain(value)
    if type(value) ~= "table" then
        if type(value) == "function" then return nil end
        return value
    end
    local out = {}
    for k, v in pairs(value) do out[k] = Plain(v) end
    return out
end

-- Measurement ----------------------------------------------------------------

local bucket
local nesting = 0 -- a unit inside a unit is the same stretch of work

local function Unit(fn, ...)
    nesting = nesting + 1
    local started = os.clock()
    fn(...)
    nesting = nesting - 1
    if bucket and nesting == 0 then bucket[#bucket + 1] = (os.clock() - started) * 1000 end
end

local function Watch(peer)
    local env = peer.env
    env.debugprofilestop = function() return os.clock() * 1000 end
    for _, name in ipairs({ "After", "NewTimer", "NewTicker" }) do
        local original = env.C_Timer[name]
        env.C_Timer[name] = function(delay, fn)
            return original(delay, function(...) Unit(fn, ...) end)
        end
    end
    for _, name in ipairs({ "OnControlMessage", "OnBulkMessage" }) do
        local original = peer.Sync[name]
        peer.Sync[name] = function(...) Unit(original, ...) end
    end
    return peer
end

-- Scenarios time a watched handler from outside as well. One delivery must
-- still be one unit, or its time is counted twice.
do
    local none = function() end
    local fake = Watch({
        env = { C_Timer = { After = none, NewTimer = none, NewTicker = none } },
        Sync = { OnControlMessage = none, OnBulkMessage = none },
    })
    bucket = {}
    Unit(fake.Sync.OnBulkMessage, fake.Sync)
    assert(#bucket == 1, "one delivery was recorded " .. #bucket .. " times")
    bucket = nil
end

local function Quantile(sorted, q)
    return sorted[math.max(1, math.ceil(#sorted * q))] or 0
end

local function Report(name, units, note)
    local sorted, total, over2, over5 = {}, 0, 0, 0
    for i, ms in ipairs(units) do
        sorted[i], total = ms, total + ms
        if ms > 2 then over2 = over2 + 1 end
        if ms > 5 then over5 = over5 + 1 end
    end
    table.sort(sorted)
    print(string.format("%-22s units=%-5d worst=%9.2f p95=%8.2f p50=%7.2f total=%9.1f over2ms=%d over5ms=%d%s",
        name, #sorted, Quantile(sorted, 1), Quantile(sorted, 0.95), Quantile(sorted, 0.5), total, over2, over5,
        note and ("  " .. note) or ""))
end

local function Measure(name, body, note)
    collectgarbage("collect")
    bucket = {}
    body()
    local units = bucket
    bucket = nil
    Report(name, units, note)
    assert(#w.errors == 0, name .. ": " .. tostring(w.errors[1]))
end

-- Dataset --------------------------------------------------------------------

local a = Watch(w:Peer("Alpha-Garona"))
local members = { "Alpha-Garona", "Bravo-Garona", "Carol-Garona", "Delta-Garona" }
for i = 5, 40 do members[i] = "M" .. i .. "-Garona" end
a:CreateProfile("Raid", members, { "Bravo-Garona", "Carol-Garona", "Delta-Garona" })
local SF, profile = a.SF, a:Profile()
local Identity = SF.LootHelperIdentity
local pid = profile:GetProfileId()

local rows, counter = {}, {}
local at = math.floor(w.now) - 2 * ROWS - 1000

local function Make(eventType, data, author, c, when)
    profile._authorCounters = counter
    return assert(SF.LootLog.new(eventType, data, {
        profile = profile, author = author, counter = c, timestamp = when, skipPermission = true,
        externalId = eventType == "RC_LOOT_COUNCIL" and data.awardKey or nil,
    }), eventType)
end

-- One real award of each item kind supplies the shape of an outcome's data.
for n, itemId in ipairs({ 19001, 30001, 40001 }) do
    assert(a:Award("Alpha-Garona", "M5-Garona", a:History((at - 5) .. "-" .. n, "M5-Garona", itemId)))
end
w:Run(1) -- outcomes are written once any background recalculation publishes
local templates = {}
for _, log in ipairs(profile._lootLogs) do
    if log:GetEventType() == "BIS_OUTCOME" then
        local data = log:ToTable()._data
        templates[data.equipLoc] = data
    end
end
for k, v in pairs(profile._authorCounters) do counter[k] = v end
for i = 1, 4 do
    counter[members[i]] = (counter[members[i]] or 0) + 1
    rows[#rows + 1] = Make("ATTENDANCE_CHANGE", { member = members[i], change = "INCREMENT" },
        members[i], counter[members[i]], at):ToTable()
end

local t = 0
while #rows < ROWS do
    t = t + 1
    local author = members[t % 4 + 1]
    counter[author] = (counter[author] or 0) + 1
    -- "skew": one writer's clock is an hour ahead.
    local skew = author == members[2] and SKEW or 0
    if t % 3 == 0 then
        rows[#rows + 1] = Make("ATTENDANCE_CHANGE", { member = members[t % 40 + 1], change = "INCREMENT" },
            author, counter[author], at + t + skew):ToTable()
    else
        local who = members[t % 40 + 1]
        local history = a:History((at + t) .. "-" .. t, who, ({ 19000, 30000, 40000 })[t % 3 + 1] + t % 500)
        local canonical = assert(SF.LootLog.BuildRCLootCouncilCanonical("Alpha-Garona", who, history))
        counter[author] = counter[author] - 1
        local eventData = SF.LootLog.BuildRCLootCouncilEventData(canonical)
        eventData.member = who
        local source = Make("RC_LOOT_COUNCIL", eventData, "Alpha-Garona", 0, at + t)
        rows[#rows + 1] = source:ToTable()
        counter[author] = counter[author] + 1
        local template = assert(templates[eventData.equipLoc], "no outcome to copy")
        local outcome = H.Copy(template)
        outcome.awardKey, outcome.sourceLogId, outcome.awardMember = eventData.awardKey, source:GetID(), who
        outcome.assignmentScopeMembers = { who }
        outcome.itemString, outcome.itemLink = eventData.itemString, eventData.itemLink
        profile._authorCounters = counter
        outcome.preOpAuthorMax = Identity.SnapshotPreOpAuthorMax(profile)
        -- An outcome the addon would not accept makes login and backfill
        -- measure a history that no client has.
        assert(SF.LootHelperBis.IsOutcomeSourceConsistent(outcome, source), "outcome does not match its award")
        rows[#rows + 1] = Make("BIS_OUTCOME", outcome, author, counter[author], at + t + skew):ToTable()
    end
end
profile:MergeLogTables(rows)
if SF.LootDerivation then
    SF.LootDerivation.Request(profile)
    w:Run(1)
    assert(not SF.LootDerivation.IsStale(profile), "dataset view is not current")
end

local types = {}
for _, log in ipairs(profile._lootLogs) do
    types[log:GetEventType()] = (types[log:GetEventType()] or 0) + 1
end
local mix = {}
for k, v in pairs(types) do mix[#mix + 1] = k .. "=" .. v end
table.sort(mix)

print(string.format("DATASET rows=%d clocks=%s members=%d writers=4 %s",
    #profile._lootLogs, SKEW > 0 and "skew" or "equal", #members, table.concat(mix, " ")))

-- Helpers --------------------------------------------------------------------

local SNAPSHOT = H.Copy(profile:ExportSnapshot())
local SESSION = "SES:baseline"

-- A snapshot without the rows `drop` returns true for.
local function Filtered(drop)
    local snapshot = H.Copy(SNAPSHOT)
    local kept = {}
    for _, row in ipairs(snapshot.lootLogs) do
        if not drop(row) then kept[#kept + 1] = row end
    end
    snapshot.lootLogs = kept
    return snapshot
end

local function Join(peer, coordinatorId)
    local state = peer.Sync.state
    state.active, state.sessionId, state.profileId = true, SESSION, pid
    state.coordinator, state.coordEpoch = coordinatorId, math.floor(w.now)
    state.isCoordinator = peer.id == coordinatorId
    state.heartbeat = state.heartbeat or {}
    return peer
end

local function Give(peer, snapshot)
    local copy = assert(peer.Sync:CreateProfileFromMeta(snapshot.meta))
    assert(copy:ImportSnapshot(H.Copy(snapshot), { allowUnknownEventType = true }))
    peer.profileId = pid
    peer.SF.lootHelperDB.profiles[pid] = copy
    peer.SF:SetActiveProfileById(pid)
    peer.Sync:RebuildProfile(pid, "baseline_setup")
    w:Run(1) -- finish any background recalculation the setup started
    return peer
end

local function SnapshotPayload()
    return { sessionId = SESSION, requestId = "baseline", profileId = pid, snapshot = H.Copy(SNAPSHOT) }
end

local function LastSent(msgType)
    for i = #w.sent, 1, -1 do
        if w.sent[i].msgType == msgType and w.sent[i].from == a.id then return w.sent[i].payload end
    end
end

local function Retire(peer)
    peer.online = false
end

-- Scenarios ------------------------------------------------------------------

Join(a, a.id)

Measure("login", function()
    local peer = w:Peer("M9-Garona")
    peer.env.SpectrumFederationDB.lootHelper.profiles = { [pid] = Plain(profile) }
    peer.env.SpectrumFederationDB.lootHelper.activeProfileId = pid
    Watch(peer)
    peer.SF.LootHelperComm.Init = function() end -- no transport to register here
    Unit(peer.SF.InitializeLootHelperDatabase, peer.SF)
    w:Run(1) -- work that login hands to later frames
    assert(peer.SF.lootHelperDB.profiles[pid]._lootLogs[1].GetID, "not loaded")
    Retire(peer)
end, "database load and rebuild")

local member = Watch(w:Peer("M5-Garona"))
Join(Give(member, SNAPSHOT), a.id)

-- The data work behind the first open of Loot Logs, through the page's own
-- definition: the filter lists and the rows on screen. Widgets are not included.
-- A page without a row source formats every row, as before issue #515.
do
    local ROWS_ON_SCREEN = 22
    local env, msf = member.env, member.SF
    msf.SettingsUI = {
        pagesById = {}, pages = {},
        DefinitionRenderer = { Build = function(_, panel, def) panel.def = def end },
        RegisterPage = function(self, page) self.pagesById[page.id] = page end,
    }
    local chunk = assert(loadfile("SpectrumFederation/modules/UI/Settings/Pages/LootLogs.lua"))
    setfenv(chunk, env)
    chunk("SpectrumFederation", msf)
    local panel = {}
    msf.SettingsUI.pagesById.lootLogs:Build(panel)
    local items = panel.def.sections[1].items
    local controls, logTable = items[1].items, items[2]
    local function Open()
        controls[2].options() -- authors
        controls[3].options() -- members
        if logTable.getRowSource then
            local count, rowAt = logTable.getRowSource()
            for index = 1, math.min(count, ROWS_ON_SCREEN) do rowAt(index) end
        else
            logTable.getRows()
        end
    end
    Measure("first UI data", function()
        Unit(Open)
        w:Run(1) -- a large list is built over later frames
        Unit(Open)
    end, "Loot Logs filter lists and table rows; no widgets")
    Measure("repeat UI data", function() Unit(Open) end)
end

Measure("publish (first)", function()
    Unit(a.Sync.BuildProfileSnapshot, a.Sync, pid)
end, "snapshot build, encoding excluded")
Measure("publish (repeat)", function()
    for _ = 1, 3 do Unit(a.Sync.BuildProfileSnapshot, a.Sync, pid) end
end)

Measure("heartbeat (first)", function()
    Unit(a.Sync.BroadcastSessionHeartbeat, a.Sync)
    w:Run(1)
end, "sender and one receiver")
Measure("heartbeat (next 3)", function()
    for _ = 1, 3 do
        w:Run(30)
        Unit(a.Sync.BroadcastSessionHeartbeat, a.Sync)
        w:Run(1)
    end
end)

local serial = 0
local function NextAward()
    serial = serial + 1
    w:Run(1)
    local who = members[10 + serial % 20]
    return who, a:History(math.floor(w.now) .. "-L" .. serial, who, 19900 + serial)
end

Measure("live awards x5", function()
    for _ = 1, 5 do
        local who, history = NextAward()
        Unit(a.Award, a, "Alpha-Garona", who, history)
        w:Run(2)
    end
end, "writer's call and receiver's messages")

local heartbeat = assert(LastSent("SES_HEARTBEAT"), "no heartbeat captured")
local newLog = assert(LastSent("NEW_LOG"), "no live log captured")
Retire(member)

Measure("first-time import", function()
    local peer = Join(Watch(w:Peer("M6-Garona")), a.id)
    Unit(peer.Sync.OnBulkMessage, peer.Sync, a.id, "PROFILE_SNAPSHOT", SnapshotPayload(), "WHISPER")
    w:Run(1)
    assert(peer.SF.lootHelperDB.profiles[pid], "not imported")
    Retire(peer)
end, "profile the client did not have")

Measure("import + live", function()
    local peer = Join(Watch(w:Peer("M7-Garona")), a.id)
    Unit(peer.Sync.OnBulkMessage, peer.Sync, a.id, "PROFILE_SNAPSHOT", SnapshotPayload(), "WHISPER")
    peer.Sync:OnControlMessage(a.id, "SES_HEARTBEAT", H.Copy(heartbeat), "RAID")
    peer.Sync:OnBulkMessage(a.id, "NEW_LOG", H.Copy(newLog), "RAID")
    w:Run(1)
    assert(peer.SF.lootHelperDB.profiles[pid], "not imported")
    Retire(peer)
end, "a heartbeat and a newer live log during it, and the catch-up that follows")

Measure("catch-up into profile", function()
    local missing, total = {}, #SNAPSHOT.lootLogs
    for i = math.max(1, total - BEHIND_ROWS + 1), total do missing[SNAPSHOT.lootLogs[i]._id] = true end
    local peer = w:Peer("M8-Garona")
    Join(Give(peer, Filtered(function(row) return missing[row._id] == true end)), a.id)
    local before = #peer:Profile()._lootLogs
    Watch(peer)
    Unit(peer.Sync.OnBulkMessage, peer.Sync, a.id, "PROFILE_SNAPSHOT", SnapshotPayload(), "WHISPER")
    w:Run(1)
    assert(#peer:Profile()._lootLogs > before, "nothing merged")
    Retire(peer)
end, "snapshot over a profile missing the newest rows")

Measure("BiS backfill", function()
    -- The newest awards lost their outcomes, as when no coordinator was on.
    local undecided, found = {}, 0
    for i = #SNAPSHOT.lootLogs, 1, -1 do
        local row = SNAPSHOT.lootLogs[i]
        if found < UNDECIDED_AWARDS and row._eventType == "BIS_OUTCOME" then
            undecided[row._data.awardKey] = true
            found = found + 1
        end
    end
    local peer = w:Peer("Carol-Garona")
    Join(Give(peer, Filtered(function(row)
        return row._eventType == "BIS_OUTCOME" and undecided[row._data.awardKey] == true
    end)), peer.id)
    local before = #peer:Profile()._lootLogs
    Watch(peer)
    Unit(peer.Sync.BackfillAutomaticBisOnPromotion, peer.Sync, false, "baseline")
    w:Run(10)
    assert(#peer:Profile()._lootLogs > before, "nothing backfilled")
    Retire(peer)
end, UNDECIDED_AWARDS .. " awards without an outcome")
