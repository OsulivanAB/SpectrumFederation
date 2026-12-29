-- The loot job lane, and the background import of a profile a joining client
-- does not have yet. Two or three clients run the shipped sync modules; the
-- joiner's continuations are held so each test advances it one frame at a time.
-- Run from the repository root: lua5.1 tests/lua/loot_job_lane_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD = "Alpha-Garona"
local JOINER = "Bravo-Garona"
local CONTROL = "Charlie-Garona"
local WINNER = "Winner-Garona"
local FILLER = "Filler-Garona"
local MEMBERS = { COORD, JOINER, CONTROL, WINNER, FILLER }

local function LoadInto(peer, path, addon, namespace)
    local chunk = assert(loadfile(path), path)
    setfenv(chunk, peer.env)
    chunk(addon or "SpectrumFederation", namespace or peer.SF)
end

-- The client's hooksecurefunc is a C frame, which a coroutine cannot yield
-- through. pcall is one too in Lua 5.1, so this fails in the same places.
local function CBoundaryHook(env)
    env.hooksecurefunc = function(tbl, name, hook)
        if type(tbl) ~= "table" then tbl, name, hook = env, tbl, name end
        local original = tbl[name]
        tbl[name] = function(...)
            local results = { pcall(original, ...) }
            if not results[1] then error(results[2], 0) end
            hook(...)
            return unpack(results, 2)
        end
    end
end

-- Give a client the lane, a clock that advances on every reading, and held
-- next-frame callbacks. tickMs above the budget pauses at every Step().
local function Sliced(peer, tickMs)
    local env, SF = peer.env, peer.SF
    peer.clock, peer.tickMs, peer.nextFrame = 0, tickMs or 3, {}
    env.debugprofilestop = function()
        peer.clock = peer.clock + peer.tickMs
        return peer.clock
    end
    local after = env.C_Timer.After
    env.C_Timer.After = function(delay, fn)
        if delay == 0 then
            peer.nextFrame[#peer.nextFrame + 1] = fn
        else
            after(delay, fn)
        end
    end
    CBoundaryHook(env)
    LoadInto(peer, "SpectrumFederation/modules/LootHelper/Events.lua")
    SF.LootHelperEvents:_TryHookLootProfile()
    SF.LootHelperEvents:_TryHookMember()
    SF.LootHelperImpersonation:InstallHooks()
    peer.changes = {}
    SF.LootHelperEvents:Register("DATA_CHANGED", function(_, _, reason)
        peer.changes[#peer.changes + 1] = reason
    end, peer)
    return SF.LootJobs
end

local function Frame(w, peer)
    local due = peer.nextFrame
    peer.nextFrame = {}
    for _, fn in ipairs(due) do fn() end
    w:Deliver()
end

local function Drain(w, peer)
    local frames = 0
    while #peer.nextFrame > 0 do
        Frame(w, peer)
        frames = frames + 1
        assert(frames < 500000, "the lane does not go idle")
    end
    return frames
end

local function NoErrors(w, label)
    equal(#w.errors, 0, label .. ": no errors" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

local function Has(list, value)
    for _, v in ipairs(list) do
        if v == value then return true end
    end
    return false
end

-- Content equality for stored profiles.
local function Canon(value, seen)
    local kind = type(value)
    if kind == "number" then return string.format("%.17g", value) end
    if kind == "function" then return "fn" end
    if kind ~= "table" then return kind .. ":" .. tostring(value) end
    seen = seen or {}
    if seen[value] then return "cycle" end
    seen[value] = true
    local parts = {}
    for k, v in pairs(value) do
        parts[#parts + 1] = Canon(k, seen) .. "=" .. Canon(v, seen)
    end
    seen[value] = nil
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

local function Differences(a, b)
    local out, keys = {}, {}
    for k in pairs(a) do keys[k] = true end
    for k in pairs(b) do keys[k] = true end
    for k in pairs(keys) do
        if Canon(a[k]) ~= Canon(b[k]) then out[#out + 1] = tostring(k) end
    end
    table.sort(out)
    return table.concat(out, " ")
end

-- History that exercises replay: awards that take slots, a bonus roll, point
-- and attendance changes, a link between characters and several writers.
local function History(w, a, rounds)
    local profile = a:Profile()
    local SF = a.SF
    for i = 1, rounds do
        w.now = w.now + 1
        local item = (i % 3 == 0 and 30000 or i % 3 == 1 and 10000 or 40000) + i
        a:Award(COORD, MEMBERS[(i % #MEMBERS) + 1], a:History("1700000000-" .. i, WINNER, item))
        local member = profile:getMemberByID(MEMBERS[((i * 3) % #MEMBERS) + 1])
        member:IncrementPoints(profile)
        if i % 4 == 0 then member:IncrementAttendance(profile) end
        if i % 7 == 0 then
            a:BonusRoll(COORD, FILLER, a:History("1700000001-" .. i, FILLER, 10500 + i))
        end
    end
    assert(profile:LinkCharacters(WINNER, FILLER, { skipPermission = true }))
    assert(SF.LootLog)
end

-- A coordinator with a profile, and a joiner that has never seen it.
local function Raid(opts)
    opts = opts or {}
    local w = H.NewWorld()
    local a = w:Peer(COORD)
    local b = w:Peer(JOINER)
    local c = opts.control and w:Peer(CONTROL) or nil
    local jobs = Sliced(b, opts.tickMs)
    a:CreateProfile("Raid", MEMBERS, { JOINER, CONTROL })
    History(w, a, opts.rounds or 24)
    a.Sync:Enable()
    b.Sync:Enable()
    if c then c.Sync:Enable() end
    b.profileId = a.profileId
    if c then c.profileId = a.profileId end
    return w, a, b, jobs, c
end

-- Run until the joiner holds a paused import.
local function StartJoin(w, a)
    assert(a.Sync:StartSession(a.profileId))
    w:Run(15)
end

local function NeedProfileCount(w)
    local n = 0
    for _, message in ipairs(w.sent) do
        if message.from == JOINER and message.msgType == "NEED_PROFILE" and not message.payload.statusOnly then
            n = n + 1
        end
    end
    return n
end

local function Points(peer, id)
    return peer:Profile():getMemberByID(id).pointBalance
end

------------------------------------------------------------------------------
-- Lane
------------------------------------------------------------------------------
do
    local w = H.NewWorld()
    local peer = w:Peer(JOINER)
    local jobs = Sliced(peer, 3)
    local step = jobs.Step

    local order = {}
    local function job(name, steps)
        return function()
            for i = 1, steps do
                step()
                order[#order + 1] = name .. i
            end
            return name
        end
    end
    jobs.Post("a", job("a", 3), function(r) order[#order + 1] = "commit " .. r end)
    check(jobs.HasJob("a") and jobs.IsPending("a"), "a long job is pending after Post")
    jobs.Post("b", job("b", 1), function(r) order[#order + 1] = "commit " .. r end)
    check(jobs.Defer("a", function() order[#order + 1] = "held a" end), "a call is held behind its job")
    check(not jobs.Defer("zzz", function() end), "nothing to hold behind: the caller runs it")
    step()
    check(true, "Step outside a job returns")
    local frames = Drain(w, peer)
    check(frames >= 3, "the work was spread over frames: " .. frames)
    equal(table.concat(order, ","), "a1,a2,a3,commit a,b1,commit b,held a", "jobs and held calls run in order")
    check(not jobs.IsPending("a"), "the lane is idle")

    -- Finish completes in order, including calls held behind the job.
    order = {}
    jobs.Post("a", job("a", 4), function() order[#order + 1] = "commit" end)
    jobs.Defer("a", function()
        order[#order + 1] = "first"
        check(not jobs.Defer("a", function() end), "a held call is not held again behind itself")
    end)
    jobs.Defer("a", function() order[#order + 1] = "second" end)
    jobs.Finish("a")
    equal(table.concat(order, ","), "a1,a2,a3,a4,commit,first,second", "Finish runs everything now")
    Drain(w, peer)
    equal(#order, 7, "the leftover frame callback does nothing")

    -- A full hold list finishes the job instead of dropping anything.
    order, jobs.MAX_WAITING = {}, 2
    jobs.Post("a", job("a", 3))
    jobs.Defer("a", function() order[#order + 1] = "one" end)
    jobs.Defer("a", function() order[#order + 1] = "two" end)
    check(not jobs.Defer("a", function() end), "the third call is left to the caller")
    equal(table.concat(order, ","), "a1,a2,a3,one,two", "and everything before it has already run")
    jobs.MAX_WAITING = 500
    Drain(w, peer)

    -- Errors are reported and the lane carries on.
    local failed
    jobs.Post("bad", function() step() error("boom") end, function() failed = "committed" end,
        function() failed = "reported" end)
    jobs.Post("next", job("n", 1), function() order[#order + 1] = "next done" end)
    Drain(w, peer)
    equal(failed, "reported", "a failed job calls onError, not commit")
    check(#w.errors == 1 and w.errors[1]:find("boom", 1, true) ~= nil, "the error is reported")
    equal(order[#order], "next done", "the next job still runs")
    w.errors = {}

    -- Sort pauses and matches table.sort.
    local expected, got = {}, {}
    local seed = 7
    for i = 1, 500 do
        seed = (seed * 1103515245 + 12345) % 2147483648
        expected[i], got[i] = seed, seed
    end
    table.sort(expected)
    jobs.Post("sort", function() jobs.Sort(got) end)
    check(Drain(w, peer) > 100, "the sort was split")
    equal(table.concat(got, ","), table.concat(expected, ","), "and sorted the same")
    NoErrors(w, "lane")
end

------------------------------------------------------------------------------
-- Background import of an unknown profile
------------------------------------------------------------------------------

-- The same snapshot, imported in slices and at once, gives the same profile.
for _, tickMs in ipairs({ 3, 0.05 }) do
    local label = "parity tick " .. tickMs
    local w, a, b, jobs, c = Raid({ control = true, tickMs = tickMs })
    StartJoin(w, a)

    check(c:Profile() ~= nil, label .. ": the unsliced client imported at once")
    check(b:Profile() == nil, label .. ": nothing is stored while the import runs")
    check(jobs.HasJob("profile:" .. a.profileId), label .. ": the import is pending")
    check(b.Sync:IsReceivingSessionProfile(), label .. ": and reported as receiving")
    check(b.SF:GetActiveProfile() == nil, label .. ": no half built profile is selected")
    check(Has(b.changes, "SYNC:IMPORT_PENDING"), label .. ": the UI is told")

    local frames = Drain(w, b)
    check(b:Profile() ~= nil, label .. ": published")
    check(tickMs < 1 and frames >= 1 or frames > 100, label .. ": over " .. frames .. " frames")
    equal(Differences(b:Profile(), c:Profile()), "", label .. ": identical stored profile")
    equal(b.SF.lootHelperDB.activeProfileId, a.profileId, label .. ": the session profile is selected")
    check(Has(b.changes, "LP:ImportSnapshot") and Has(b.changes, "SYNC:REBUILD"),
        label .. ": change listeners hear about it")
    w:Run(10)
    equal(NeedProfileCount(w), 1, label .. ": the snapshot was requested once")
    equal(next(b.Sync.state.requests or {}), nil, label .. ": the request is closed")
    NoErrors(w, label)
end

-- A long import does not stall the session, and is not asked for again.
do
    local w, a, b = Raid()
    StartJoin(w, a)
    check(b:Profile() == nil, "slow: still importing")
    w:Run(120) -- well past the 5s request timeout and several heartbeats
    equal(NeedProfileCount(w), 1, "slow: no retry while the answer is being imported")
    local hb = b.Sync.state.heartbeat
    check(hb and b.Sync:_Now() - (hb.lastHeartbeatAt or 0) <= 30, "slow: heartbeats are still handled")
    check(b.Sync.state.active and b.Sync.state.coordinator == a.id and not b.Sync.state.isCoordinator,
        "slow: still following the same coordinator")
    local need = 0
    for _, message in ipairs(w.sent) do
        if message.from == JOINER and message.msgType == "NEED_PROFILE" then need = need + 1 end
    end
    equal(need, 2, "slow: only the request and the one status notice sent before the answer")
    Drain(w, b)
    check(b:Profile() ~= nil, "slow: completes")
    NoErrors(w, "slow")
end

-- Resuming paused requests, as leaving safe mode does, does not fetch again.
do
    local w, a, b = Raid()
    StartJoin(w, a)
    b.Sync:_PauseBulkRequests("test")
    b.Sync:_ResumePausedRequests("test")
    w:Run(30)
    equal(NeedProfileCount(w), 1, "resume: the answered request is not sent again")
    Drain(w, b)
    check(b:Profile() ~= nil, "resume: the import completes")
    NoErrors(w, "resume")
end

-- Live awards and config that arrive mid-import are applied after it, in order.
do
    local w, a, b, jobs, c = Raid({ control = true })
    StartJoin(w, a)
    Frame(w, b)
    local keys = {}
    for i = 1, 4 do
        w.now = w.now + 1
        local _, _, key = a:Award(COORD, WINNER, a:History("1700000500-" .. i, WINNER, 10900 + i))
        keys[i] = key
        a:Profile():getMemberByID(FILLER):IncrementPoints(a:Profile())
        w:Run(1)
        Frame(w, b)
    end
    check(jobs.HasJob("profile:" .. a.profileId), "live: awards arrived while importing")
    Drain(w, b)
    w:Run(20)
    Drain(w, b)
    local missing = 0
    for _, log in ipairs(c:Profile()._lootLogs) do
        if not b:Has(log:GetID()) then missing = missing + 1 end
    end
    equal(missing, 0, "live: no award was lost")
    equal(#b:Profile()._lootLogs, #c:Profile()._lootLogs, "live: and none applied twice")
    equal(Points(b, FILLER), Points(c, FILLER), "live: points match a client that never paused")
    equal(Canon(b:Profile():getMemberByID(WINNER).armor), Canon(c:Profile():getMemberByID(WINNER).armor),
        "live: slots match")
    NoErrors(w, "live")
end

-- The same snapshot delivered twice is imported once.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    local snapshot
    for _, message in ipairs(w.sent) do
        if message.msgType == "PROFILE_SNAPSHOT" then snapshot = message end
    end
    b.Sync:OnBulkMessage(a.id, "PROFILE_SNAPSHOT", H.Copy(snapshot.payload), "WHISPER")
    Frame(w, b)
    b.Sync:OnBulkMessage(a.id, "PROFILE_SNAPSHOT", H.Copy(snapshot.payload), "WHISPER")
    Drain(w, b)
    local imports = 0
    for _, reason in ipairs(b.changes) do
        if reason == "LP:ImportSnapshot" then imports = imports + 1 end
    end
    equal(imports, 1, "duplicate: published once")
    check(not jobs.IsPending("profile:" .. a.profileId), "duplicate: nothing left queued")
    NoErrors(w, "duplicate")
end

-- The session ending mid-import does not block when nothing is waiting.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    assert(a.Sync:EndSession())
    w:Run(2)
    check(not b.Sync.state.active, "end: the session ended")
    check(jobs.HasJob("profile:" .. a.profileId), "end: the import keeps its own pace")
    local sent = #w.sent
    Drain(w, b)
    w:Run(10)
    check(b:Profile() ~= nil, "end: the received profile is still stored")
    equal(#w.sent, sent, "end: nothing is sent for the ended session")
    equal(b.Sync.state.rcConfigSeq or 0, 0, "end: ended session state is not written")
    NoErrors(w, "end")
end

-- When something is waiting, the import finishes before the session changes.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    local _, _, key = a:Award(COORD, WINNER, a:History("1700000600-1", WINNER, 10950))
    w:Run(1)
    check(b:Profile() == nil, "end with waiting: still importing")
    assert(a.Sync:EndSession())
    w:Run(2)
    check(b:Profile() ~= nil and not jobs.IsPending("profile:" .. a.profileId),
        "end with waiting: finished at once")
    check(b:Profile()._rcAwardIndex[key] ~= nil, "end with waiting: the award received first is applied first")
    Drain(w, b)
    NoErrors(w, "end with waiting")
end

-- A newer session for the same profile still hears from the joiner.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    local first = b.Sync.state.sessionId
    assert(a.Sync:EndSession())
    w:Run(2)
    w.now = w.now + 5
    assert(a.Sync:StartSession(a.profileId))
    w:Run(10)
    check(b.Sync.state.active and b.Sync.state.sessionId ~= first, "new session: joined it")
    check(jobs.HasJob("profile:" .. a.profileId), "new session: still importing")
    local from = #w.sent
    Drain(w, b)
    w:Run(10)
    Drain(w, b)
    local have = 0
    for i = from + 1, #w.sent do
        local message = w.sent[i]
        if message.from == JOINER and message.msgType == "HAVE_PROFILE"
            and message.payload.sessionId == b.Sync.state.sessionId then
            have = have + 1
        end
    end
    equal(have, 1, "new session: it reports the profile once")
    equal(NeedProfileCount(w), 1, "new session: without asking for it again")
    NoErrors(w, "new session")
end

-- An error while publishing leaves the request to retry.
do
    local w, a, b = Raid()
    local complete = b.Sync._CompleteProfileSnapshot
    local calls = 0
    b.Sync._CompleteProfileSnapshot = function(...)
        calls = calls + 1
        if calls == 1 then error("simulated publish failure") end
        return complete(...)
    end
    StartJoin(w, a)
    Drain(w, b)
    equal(#w.errors, 1, "publish failure: reported")
    w.errors = {}
    w:Run(30)
    Drain(w, b)
    check(b:Profile() ~= nil, "publish failure: the retried request imports the profile")
    NoErrors(w, "publish failure retry")
end

-- A reload drops the unpublished work; the session asks again.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    for _ = 1, 5 do Frame(w, b) end
    local saved = b.SF.lootHelperDB.syncSession
    equal(next(b.SF.lootHelperDB.profiles), nil, "reload: SavedVariables hold no partial profile")
    -- A reload forgets everything that was only in memory.
    b.nextFrame = {}
    LoadInto(b, "SpectrumFederation/modules/LootHelper/JobLane.lua") -- empties the lane
    b.Sync._profileImports = nil
    b:Reload()
    assert(type(saved) == "table")
    b.Sync:Enable()
    b.Sync:TryRestorePersistedSession("test_reload")
    w:Run(40)
    Drain(w, b)
    w:Run(40)
    Drain(w, b)
    check(b:Profile() ~= nil, "reload: the profile is fetched and imported again")
    equal(#b:Profile()._lootLogs, #a:Profile()._lootLogs, "reload: complete")
    NoErrors(w, "reload")
end

-- Resetting Loot Helper data mid-import discards the import.
do
    local w, a, b = Raid()
    StartJoin(w, a)
    b.SF:ResetAllLootHelperSettings()
    Drain(w, b)
    equal(next(b.SF.lootHelperDB.profiles), nil, "reset: the reset stands")
    NoErrors(w, "reset")
end

-- A profile the player picks meanwhile stays selected.
do
    local w, a, b = Raid()
    local own = b.SF.LootProfile.new("Mine")
    b.SF.lootHelperDB.profiles[own:GetProfileId()] = own
    StartJoin(w, a)
    b.SF:SetActiveProfileById(own:GetProfileId())
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, own:GetProfileId(), "selection: the player's choice stays")
    check(b:Profile() ~= nil, "selection: the session profile is stored")
    NoErrors(w, "selection")
end

-- Other replay work between frames is not affected by a paused import, and does
-- not affect it.
do
    local w, a, b, _, c = Raid({ control = true })
    StartJoin(w, a)
    local snapshot = H.Copy(a:Profile():ExportSnapshot())
    local function Elsewhere()
        local profile = b.Sync:CreateProfileFromMeta(H.Copy(snapshot.meta))
        assert(profile:ImportSnapshot(H.Copy(snapshot), { allowUnknownEventType = true }))
        b.Sync:_RebuildProfileData(profile, "profile_snapshot_new")
        return profile
    end
    local expected = Canon(c:Profile()._identityProjection)
    local Identity = b.SF.LootHelperIdentity
    local frames, wrong, leaked = 0, 0, 0
    while #b.nextFrame > 0 do
        Frame(w, b)
        frames = frames + 1
        -- Code between frames must not see the paused job's replay values.
        local seen = Identity.SwapJobState()
        Identity.SwapJobState(seen)
        if seen[1] ~= nil or seen[2] ~= nil then leaked = leaked + 1 end
        if frames % 97 == 0 then
            if Canon(Elsewhere()._identityProjection) ~= expected then wrong = wrong + 1 end
        end
    end
    check(frames > 300, "interleave: replay ran between frames of the import")
    equal(wrong, 0, "interleave: and computed the same projection")
    equal(leaked, 0, "interleave: replay values stay inside the job")
    equal(Differences(b:Profile(), c:Profile()), "", "interleave: the paused import is unchanged")
    NoErrors(w, "interleave")
end

-- A failed import is reported, publishes nothing and is retried.
do
    local w, a, b = Raid()
    local original = b.SF.LootProfile._originals.ImportSnapshot
    local calls = 0
    b.SF.LootProfile._originals.ImportSnapshot = function(...)
        calls = calls + 1
        if calls == 1 then
            b.SF.LootJobs.Step()
            error("simulated import failure")
        end
        return original(...)
    end
    StartJoin(w, a)
    Drain(w, b)
    equal(#w.errors, 1, "failure: the error is reported")
    check(b:Profile() == nil, "failure: nothing is stored")
    w.errors = {}
    w:Run(30)
    Drain(w, b)
    check(b:Profile() ~= nil, "failure: the retried request imports the profile")
    equal(NeedProfileCount(w), 2, "failure: one retry")
    NoErrors(w, "failure retry")
end

-- An RC award captured while importing is recorded, not dropped.
do
    local w, a, b, jobs = Raid()
    b.env.SpectrumFederation = b.SF
    local ns = {}
    LoadInto(b, "SpectrumFederation_RCLootCouncilIntegration/Integration.lua",
        "SpectrumFederation_RCLootCouncilIntegration", ns)
    local Integration = ns.RCLootCouncilIntegration
    StartJoin(w, a)
    check(jobs.HasJob("profile:" .. a.profileId), "capture: importing")
    local history = b:History("1700000700-1", WINNER, 10960)
    local canonical = assert(b.SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER, history))
    equal(Integration.ProcessCanonicalAward(canonical, "test"), "recorded", "capture: the award is recorded")
    check(b:Profile() ~= nil and b:Profile()._rcAwardIndex[canonical.awardKey] ~= nil,
        "capture: in the finished profile")
    Drain(w, b)
    equal(#w.errors, 0, "capture: no errors")
end

-- Losing the coordinator mid-import does not stop it.
do
    local w, a, b = Raid()
    StartJoin(w, a)
    a.online = false
    w:Run(30)
    Drain(w, b)
    check(b:Profile() ~= nil, "disconnect: the received snapshot is imported")
    NoErrors(w, "disconnect")
end

finish()
