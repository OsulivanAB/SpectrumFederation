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
        assert(member:IncrementPoints({ profile = profile }))
        if i % 4 == 0 then assert(member:IncrementAttendance({ profile = profile })) end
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

    -- A held call that asks for waiting work to finish leaves what follows it.
    order = {}
    jobs.Post("a", job("a", 2))
    jobs.Post("b", job("b", 2))
    jobs.Defer("a", function()
        jobs.FinishWaiting()
        order[#order + 1] = "first"
    end)
    jobs.Defer("b", function() order[#order + 1] = "second" end)
    check(jobs.HasWaiting() and jobs.TailKey() == "b", "held calls are reported")
    Drain(w, peer)
    equal(table.concat(order, ","), "a1,a2,b1,b2,first,second", "they run in queue order")
    check(not jobs.HasWaiting() and jobs.TailKey() == nil, "and the lane is empty")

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
        assert(a:Profile():getMemberByID(FILLER):IncrementPoints({ profile = a:Profile() }))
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

------------------------------------------------------------------------------
-- Authority changes while accepted messages wait behind an import
------------------------------------------------------------------------------

local function Sent(w, from, msgType)
    local out = {}
    for _, message in ipairs(w.sent) do
        if message.from == from and message.msgType == msgType then out[#out + 1] = message end
    end
    return out
end

-- Item level policy, RC config and an award with its BiS outcome, all from coordinator a
-- while b is still importing.
local function SendWhileImporting(w, a)
    local profile = a:Profile()
    assert(profile:SetRaidCheckMinimumItemLevel(615))
    assert(profile:SetRaidCheckMinimumItemLevelRequired(true))
    assert(profile:AddRCLootCouncilBisResponse("Offspec"))
    w.now = w.now + 1
    local ok, _, key = a:Award(COORD, WINNER, a:History("1700000800-1", WINNER, 10980))
    assert(ok)
    w:Run(2)
    local _, outcomes = a:OutcomeFor(key)
    assert(outcomes == 1, "the coordinator decided an outcome")
    assert(#Sent(w, COORD, "RC_CONFIG_SET") > 0 and #Sent(w, COORD, "RAID_CHECK_ILVL_SET") > 0)
    return key
end

-- Records what each held config message actually did, so a later repair by the
-- successor cannot stand in for it.
local function Observe(b)
    local seen = {}
    local function After(name, read)
        local handler = b.Sync[name]
        b.Sync[name] = function(...)
            handler(...)
            local profile = b:Profile()
            if profile then read(profile) end
        end
    end
    After("HandleRaidCheckItemLevelSet", function(profile)
        local cfg = profile._raidCheckConfig
        if cfg.requireMinimumItemLevel == true and cfg.minimumItemLevel == 615 then seen.policy = true end
    end)
    After("HandleRCConfigSet", function(profile)
        if Canon(profile._rcLootCouncilIntegration.bisResponses):lower():find("offspec", 1, true) then seen.rc = true end
    end)
    return seen
end

local function Takeover(w, successor)
    local state = successor.Sync.state
    local epoch = state.coordEpoch
    w.now = w.now + 1
    assert(successor.Sync:TakeoverSession(state.sessionId, state.profileId, "test"))
    assert(successor.Sync.state.coordEpoch > epoch, "a newer epoch")
    return successor.Sync.state.coordEpoch
end

-- The takeover reaches the joiner only as a heartbeat, or as the takeover
-- message itself.
for _, via in ipairs({ "SES_HEARTBEAT", "COORD_TAKEOVER" }) do
    local label = "takeover by " .. via
    local w, a, b, jobs, c = Raid({ control = true })
    StartJoin(w, a)
    local seen = Observe(b)
    -- The successor never receives these: only the joiner's held copies exist.
    w.drop = function(message, peer) return peer == c and message.from == COORD end
    local key = SendWhileImporting(w, a)
    check(jobs.HasJob("profile:" .. a.profileId), label .. ": still importing")
    local oldEpoch = b.Sync.state.coordEpoch

    -- The current coordinator's heartbeat is still handled at once.
    w.now = w.now + 20
    local before = b.Sync.state.heartbeat.lastHeartbeatAt or 0
    w:Run(30)
    check((b.Sync.state.heartbeat.lastHeartbeatAt or 0) > before, label .. ": same coordinator heartbeats are not held")

    w.drop = function(message, peer)
        if peer ~= b then return false end
        if via == "SES_HEARTBEAT" then
            return message.msgType == "COORD_TAKEOVER" or message.msgType == "SES_REANNOUNCE"
        end
        return message.msgType == "SES_HEARTBEAT"
    end
    local epoch = Takeover(w, c)
    w:Run(70)
    check(jobs.HasJob("profile:" .. a.profileId), label .. ": the change does not finish the import at once")
    equal(b.Sync.state.coordinator, a.id, label .. ": and waits behind what arrived first")
    equal(b.Sync.state.coordEpoch, oldEpoch, label .. ": with the old epoch")

    -- The successor's change arrives after its takeover, so it applies after it.
    assert(c:Profile():SetRaidCheckMinimumItemLevel(630))
    assert(c:Profile():SetRaidCheckMinimumItemLevelRequired(true))
    -- The replaced coordinator's late change does not apply after it.
    local stale = H.Copy(Sent(w, COORD, "RC_CONFIG_SET")[1].payload)
    stale.seq, stale.recordAwards = stale.seq + 50, false
    b.Sync:OnControlMessage(a.id, "RC_CONFIG_SET", stale, "RAID")
    w:Run(1)

    Drain(w, b)
    equal(b.Sync.state.coordinator, c.id, label .. ": then the successor coordinates")
    equal(b.Sync.state.coordEpoch, epoch, label .. ": at its epoch")
    check(seen.policy, label .. ": the old coordinator's item level policy was applied")
    check(seen.rc, label .. ": and its RC config")
    check(b:Profile()._rcAwardIndex[key] ~= nil, label .. ": and the award")
    local _, outcomes = b:OutcomeFor(key)
    equal(outcomes, 1, label .. ": with its outcome exactly once")
    equal(#b:Rows("RC_LOOT_COUNCIL", function(data) return data.awardKey == key end), 1, label .. ": the award once")
    equal(b:Profile()._raidCheckConfig.minimumItemLevel, 630, label .. ": the successor's later policy applies")
    equal(b:Profile()._rcLootCouncilIntegration.recordAwards, true,
        label .. ": the replaced coordinator's late change does not")
    NoErrors(w, label)
end

-- Session end: the awards received first are applied first, without a stall.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    local _, _, key = a:Award(COORD, WINNER, a:History("1700000810-1", WINNER, 10981))
    w:Run(1)
    assert(a.Sync:EndSession())
    w:Run(2)
    check(jobs.HasJob("profile:" .. a.profileId), "queued end: the import is not forced to finish")
    check(b.Sync.state.active, "queued end: the session ends after what arrived first")
    Drain(w, b)
    check(not b.Sync.state.active, "queued end: the session ended")
    check(b:Profile() ~= nil and b:Profile()._rcAwardIndex[key] ~= nil, "queued end: the award is applied")
    NoErrors(w, "queued end")
end

-- A new session announced after a queued end waits for it too, and is judged
-- against the ended session, whatever its epoch.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    a:Award(COORD, WINNER, a:History("1700000815-1", WINNER, 10988))
    w:Run(1)
    local state = b.Sync.state
    local ended, profileId, epoch = state.sessionId, state.profileId, state.coordEpoch
    b.Sync:OnControlMessage(a.id, "SES_END",
        { sessionId = ended, profileId = profileId, coordinator = a.id, coordEpoch = epoch }, "RAID")
    b.Sync:OnControlMessage(a.id, "SES_START",
        { sessionId = "next", profileId = profileId, coordinator = a.id, coordEpoch = epoch - 100 }, "RAID")
    check(jobs.HasJob("profile:" .. a.profileId) and state.sessionId == ended, "end then start: both wait")
    Drain(w, b)
    check(state.active and state.sessionId == "next", "end then start: applied in order")
    NoErrors(w, "end then start")
end

-- Traffic that would not be accepted neither finishes the import nor takes a
-- place in the queue.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    local _, _, key = a:Award(COORD, WINNER, a:History("1700000820-1", WINNER, 10982))
    w:Run(1)
    local state = b.Sync.state
    local sid, pid, epoch = state.sessionId, state.profileId, state.coordEpoch
    local function P(extra)
        local payload = { sessionId = sid, profileId = pid, coordinator = a.id, coordEpoch = epoch }
        for k, v in pairs(extra or {}) do payload[k] = v end
        return payload
    end
    local function Importing(label)
        check(jobs.HasJob("profile:" .. a.profileId), "abuse: " .. label .. " does not finish the import")
        equal(state.coordinator, a.id, "abuse: " .. label .. " changes no authority")
        check(state.active, "abuse: " .. label .. " keeps the session")
    end

    b.Sync:OnControlMessage(FILLER, "SES_END", P(), "RAID")
    Importing("an end from someone else")
    b.Sync:OnControlMessage(a.id, "SES_END", P({ coordEpoch = epoch - 1 }), "RAID")
    Importing("a stale end")
    b.Sync:OnControlMessage(FILLER, "COORD_TAKEOVER", P({ coordinator = FILLER, coordEpoch = epoch - 1 }), "RAID")
    Importing("a stale takeover")
    b.Sync:OnControlMessage(FILLER, "SES_START",
        P({ coordinator = FILLER, sessionId = "other", coordEpoch = epoch - 5 }), "RAID")
    Importing("a stale session start")
    b.Sync:OnControlMessage(FILLER, "SES_REANNOUNCE", P({ coordEpoch = "9" }), "RAID")
    Importing("a malformed reannounce")
    b.Sync:OnControlMessage(a.id, "COORD_TAKEOVER", nil, "RAID")
    Importing("a missing payload")
    b.Sync:OnControlMessage(a.id, "SES_END", { sessionId = 5 }, "RAID")
    Importing("a malformed end")

    for i = 1, 20 do
        b.Sync:OnControlMessage(FILLER, "COORD_TAKEOVER",
            P({ coordinator = FILLER, coordEpoch = epoch - 1 - i }), "RAID")
    end
    Importing("a run of stale takeovers")

    local log = H.Copy(Sent(w, COORD, "NEW_LOG")[1].payload)
    for _ = 1, 600 do
        b.Sync:OnBulkMessage(WINNER, "NEW_LOG", H.Copy(log), "RAID")
    end
    Importing("a flood of logs from a non-admin")
    for _ = 1, 600 do
        b.Sync:OnControlMessage(WINNER, "RC_CONFIG_SET", P({ seq = 99, coordinator = WINNER }), "RAID")
        b.Sync:OnControlMessage(a.id, "RC_CONFIG_SET", P({ seq = 99, sessionId = "old" }), "RAID")
    end
    Importing("a flood of config from the wrong sender or session")
    local snapshot = H.Copy(Sent(w, COORD, "PROFILE_SNAPSHOT")[1].payload)
    for i = 1, 600 do
        snapshot.requestId = "forged" .. i
        b.Sync:OnBulkMessage(WINNER, "PROFILE_SNAPSHOT", snapshot, "WHISPER")
    end
    Importing("a flood of snapshots from a non-helper")
    for i = 1, 600 do
        b.Sync:OnBulkMessage(WINNER, "AUTH_LOGS",
            { sessionId = sid, profileId = pid, requestId = "forged" .. i, logs = {} }, "WHISPER")
    end
    Importing("a flood of unrequested logs")
    b.Sync:OnControlMessage(a.id, "SES_END", P(), "RAID")
    Importing("a real end")

    Drain(w, b)
    check(not state.active, "abuse: the real end still has its place and applies")
    check(b:Profile()._rcAwardIndex[key] ~= nil, "abuse: the accepted award is still applied")
    equal(#b:Profile()._lootLogs, #a:Profile()._lootLogs, "abuse: and nothing else")
    NoErrors(w, "abuse")
end

-- Repeated authority messages share one place; a long run of different ones is
-- dropped rather than finishing the import.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    a:Award(COORD, WINNER, a:History("1700000830-1", WINNER, 10983))
    w:Run(1)
    local state = b.Sync.state
    for i = 1, 1200 do
        b.Sync:OnControlMessage(FILLER, "SES_HEARTBEAT", { sessionId = state.sessionId, profileId = state.profileId,
            coordinator = FILLER, coordEpoch = state.coordEpoch + 1 + (i % 2) * i, sentAt = i }, "RAID")
    end
    check(jobs.HasJob("profile:" .. a.profileId), "bounded: a run of announcements does not finish the import")
    Drain(w, b)
    equal(state.coordinator, FILLER, "bounded: an accepted one is applied afterwards")
    NoErrors(w, "bounded")
end

-- A heartbeat timeout does not take over while accepted messages still wait.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    for i = 1, 3 do
        w.now = w.now + 1
        a:Award(COORD, WINNER, a:History("1700000840-" .. i, WINNER, 10984 + i))
        w:Run(1)
    end
    while jobs.HasJob("profile:" .. a.profileId) do Frame(w, b) end
    w:Run(35) -- a heartbeat after publishing starts the monitor
    check(jobs.IsPending("profile:" .. a.profileId), "silent: held messages remain")
    check(b.Sync:IsHeartbeatMonitorRunning(), "silent: the monitor is running")
    b.Sync.RunWithJitter = function(_, _, _, fn) fn() end
    a.online = false
    w:Run(400)
    check(not b.Sync.state.isCoordinator, "silent: no takeover ahead of them")
    Drain(w, b)
    w:Run(400)
    check(b.Sync.state.isCoordinator, "silent: takeover once they are applied")
    NoErrors(w, "silent")
end

-- Admins other than the coordinator are still accepted before the profile
-- exists, including one promoted during the import.
do
    local w = H.NewWorld()
    local a, b, c, d = w:Peer(COORD), w:Peer(JOINER), w:Peer(CONTROL), w:Peer(FILLER)
    local jobs = Sliced(b)
    a:CreateProfile("Raid", MEMBERS, { JOINER, CONTROL })
    History(w, a, 24)
    for _, peer in ipairs({ a, b, c, d }) do
        peer.profileId = a.profileId
        peer.Sync:Enable()
    end
    StartJoin(w, a)
    check(jobs.HasJob("profile:" .. a.profileId) and c:Profile() and d:Profile(), "admins: importing")
    local before = Points(c, WINNER)
    w.now = w.now + 1
    assert(c:Profile():getMemberByID(WINNER):IncrementPoints({ profile = c:Profile() }))
    w:Run(2)
    w.now = w.now + 1
    assert(a:Profile():AddAdminMemberId(FILLER, {}))
    w:Run(2)
    w.now = w.now + 1
    assert(d:Profile():getMemberByID(WINNER):IncrementPoints({ profile = d:Profile() }))
    w:Run(2)
    Drain(w, b)
    equal(Points(b, WINNER), before + 2, "admins: both changes applied after the import")
    NoErrors(w, "admins")
end

-- Consumables config received while importing is applied afterwards.
do
    local w = H.NewWorld()
    local a, b = w:Peer(COORD), w:Peer(JOINER)
    for _, peer in ipairs({ a, b }) do
        for _, name in ipairs({ "Consumables", "ConsumablesRouting", "ConsumablesWorkflow", "ConsumablesSync" }) do
            LoadInto(peer, "SpectrumFederation/modules/LootHelper/" .. name .. ".lua")
        end
    end
    local jobs = Sliced(b)
    a:CreateProfile("Raid", MEMBERS, { JOINER })
    History(w, a, 24)
    a.Sync:Enable()
    b.Sync:Enable()
    b.profileId = a.profileId
    StartJoin(w, a)
    assert(a.SF.Consumables.AddRequestedItem(a:Profile(), COORD, 404, { skipPermission = true }))
    a.Sync:BroadcastConsumablesConfig(a:Profile())
    w:Run(2)
    check(jobs.HasJob("profile:" .. a.profileId), "held config: importing")
    Drain(w, b)
    check(b.SF.Consumables.IsRequested(b:Profile(), 404), "held config: applied after the import")
    NoErrors(w, "held config")
end

------------------------------------------------------------------------------
-- The import keeps the authority it was accepted under
------------------------------------------------------------------------------
do
    local w = H.NewWorld()
    local a, b, c = w:Peer(COORD), w:Peer(JOINER), w:Peer(CONTROL)
    for _, peer in ipairs({ a, b, c }) do
        for _, name in ipairs({ "Consumables", "ConsumablesRouting", "ConsumablesWorkflow", "ConsumablesSync" }) do
            LoadInto(peer, "SpectrumFederation/modules/LootHelper/" .. name .. ".lua")
        end
    end
    Sliced(b)
    a:CreateProfile("Raid", MEMBERS, { JOINER, CONTROL })
    History(w, a, 24)
    local Consumables = a.SF.Consumables
    assert(Consumables.AddRequestedItem(a:Profile(), COORD, 201, { skipPermission = true }))
    a.Sync:Enable()
    c.Sync:Enable()
    b.online = false
    b.profileId, c.profileId = a.profileId, a.profileId
    StartJoin(w, a)
    assert(c:Profile(), "the successor has the profile")

    -- The successor misses the coordinator's last change.
    w.drop = function(message, peer) return message.msgType == "CONSUMABLES_CONFIG" and (peer == c or peer == b) end
    assert(Consumables.AddRequestedItem(a:Profile(), COORD, 202, { skipPermission = true }))
    a.Sync:BroadcastConsumablesConfig(a:Profile())
    w:Run(2)
    b.online = true
    b.Sync:Enable()
    w:Run(45)
    check(b:Profile() == nil and b.SF.LootJobs.HasJob("profile:" .. a.profileId), "provenance: importing")
    local oldEpoch = b.Sync.state.coordEpoch
    local epoch = Takeover(w, c)
    w:Run(5)
    equal(b.Sync.state.coordEpoch, epoch, "provenance: with nothing waiting the takeover applies at once")
    Drain(w, b)

    local mark = b.SF.ConsumablesSync.CoordinatorWatermark(b:Profile())
    equal(mark and mark.epoch, oldEpoch, "provenance: the import is stamped with the epoch it arrived under")
    local seq = b:Profile()._consumables.configSeq

    -- The successor changes its own copy, reaching the same sequence number.
    assert(c.SF.Consumables.AddRequestedItem(c:Profile(), CONTROL, 303, { skipPermission = true }))
    equal(c:Profile()._consumables.configSeq, seq, "provenance: equal sequence numbers")
    w.drop = nil
    c.Sync:BroadcastConsumablesConfig(c:Profile())
    w:Deliver()
    check(b.SF.Consumables.IsRequested(b:Profile(), 303) and not b.SF.Consumables.IsRequested(b:Profile(), 202),
        "provenance: the successor's config replaces the old one")
    NoErrors(w, "provenance")
end

------------------------------------------------------------------------------
-- The window shows that the profile is on its way
------------------------------------------------------------------------------
local function Window(peer)
    local env, SF = peer.env, peer.SF
    env.IsInRaid = function() return true end
    local shown = false
    local frame = { Content = {} }
    function frame:IsShown() return shown end
    function frame:Show() shown = true end
    function frame:Hide() shown = false end
    local ui = { play = false }
    SF.LootHelperWindow = SF.LootHelperWindow or {}
    local LH = SF.LootHelperWindow
    LH.Window = {
        Create = function() return frame end,
        GetFrame = function() return frame end,
        SetProfileName = function() end,
        SetPointName = function() end,
        SetRewardPotHeader = function() end,
        SetPlayButtonVisible = function(_, visible) ui.play = visible and true or false end,
        SetSessionActive = function() end,
        SetLocked = function() end,
        IsMinimized = function() return false end,
    }
    LH.RosterView = { new = function()
        return { Render = function(_, rows, meta) ui.rows, ui.text = #rows, meta and meta.emptyText end }
    end }
    SF.LocaleText = SF.LocaleText or function(_, fallback) return fallback end
    LoadInto(peer, "SpectrumFederation/modules/UI/LootHelper/RosterModel.lua")
    LoadInto(peer, "SpectrumFederation/modules/UI/LootHelper/Controller.lua")
    local Controller = LH.Controller
    Controller.ApplyStyle = function() end
    Controller:Init()
    ui.shown = function() return shown end
    return Controller, ui
end

do
    local w, a, b, jobs = Raid()
    local Controller, ui = Window(b)
    Frame(w, b)
    check(not ui.shown(), "window: hidden with no profile")
    StartJoin(w, a)
    check(jobs.HasJob("profile:" .. a.profileId), "window: importing")
    check(ui.shown(), "window: shown while the session profile is received")
    Frame(w, b)
    check(ui.text and ui.text:find("Receiving", 1, true) ~= nil, "window: says so")
    equal(ui.rows, 0, "window: with no roster from the partial profile")
    check(not ui.play, "window: and no session control")
    check(b.SF:GetActiveProfile() == nil, "window: nothing is selected yet")

    Controller:HideWindow("test")
    Frame(w, b)
    check(not ui.shown(), "window: a manual hide stands")
    Controller:ShowWindow("test")
    check(ui.shown(), "window: manual show works while receiving")

    b.SF.lootHelperDB.enabled = false
    Controller:EvaluateVisibility("test")
    check(not ui.shown(), "window: disabled stays hidden")
    b.SF.lootHelperDB.enabled = true
    b.env.IsInRaid = function() return false end
    Controller:EvaluateVisibility("test")
    check(not ui.shown(), "window: outside a raid the usual rule applies")
    b.env.IsInRaid = function() return true end
    Controller:EvaluateVisibility("test")

    Drain(w, b)
    check(ui.shown() and b.SF:GetActiveProfile() ~= nil, "window: stays, now with the profile")
    check(not tostring(ui.text):find("Receiving", 1, true), "window: redrawn from the published profile")
    NoErrors(w, "window")
end

for _, ending in ipairs({ "failure", "end", "reset" }) do
    local label = "window " .. ending
    local w, a, b = Raid()
    local _, ui = Window(b)
    if ending == "failure" then
        local original = b.SF.LootProfile._originals.ImportSnapshot
        b.SF.LootProfile._originals.ImportSnapshot = function()
            b.SF.LootJobs.Step()
            b.SF.LootProfile._originals.ImportSnapshot = original
            error("simulated import failure")
        end
    end
    StartJoin(w, a)
    check(ui.shown(), label .. ": shown while receiving")
    if ending == "failure" then
        Drain(w, b)
        w.errors = {}
    elseif ending == "end" then
        assert(a.Sync:EndSession())
        w:Run(2)
    else
        b.SF:ResetAllLootHelperSettings()
        Drain(w, b)
    end
    check(not ui.shown(), label .. ": hidden again")
    NoErrors(w, label)
end

------------------------------------------------------------------------------
-- Loot-mode changes from a linked owner who is not an admin
------------------------------------------------------------------------------
local REWARD, POINTS = "reward_pot", "point_based"

local function HeldCandidates(peer)
    local most, total = 0, 0
    for _, list in pairs(peer.Sync._ownerCandidates or {}) do
        most = math.max(most, #list)
        total = total + #list
    end
    return most, total
end

local forgedCount = 0
-- A copy of a real NEW_LOG payload with its own identity, as anyone could send.
local function Forge(payload, author, mode)
    forgedCount = forgedCount + 1
    local copy = H.Copy(payload)
    local log = copy.log
    log._author = author
    log._counter = 1000 + forgedCount
    log._id = author .. ":" .. log._counter
    log._timestamp = log._timestamp + forgedCount
    log._fingerprint = nil
    if mode then log._data = { oldMode = log._data.oldMode, newMode = mode } end
    return copy
end

local function HasLog(peer, id)
    local profile = peer:Profile()
    for _, log in ipairs(profile and profile._lootLogs or {}) do
        if log:GetID() == id then return true end
    end
    return false
end

-- Joiner b is importing; d plays a character linked to the owner whose admin
-- grant was removed. prepare(a) changes the profile before the session.
local function OwnerAltRaid(linkFirst)
    local w = H.NewWorld()
    local a, b, d = w:Peer(COORD), w:Peer(JOINER), w:Peer(CONTROL)
    w:Peer(FILLER)
    w:Peer(WINNER)
    local jobs = Sliced(b)
    a:CreateProfile("Raid", MEMBERS, { JOINER })
    History(w, a, 24)
    if linkFirst then
        assert(a:Profile():LinkCharacters(COORD, CONTROL, { skipPermission = true }))
        assert(a:Profile():RemoveAdminMemberId(CONTROL))
    end
    for _, peer in ipairs({ a, b, d }) do
        peer.profileId = a.profileId
        peer.Sync:Enable()
    end
    StartJoin(w, a)
    assert(jobs.HasJob("profile:" .. a.profileId) and d:Profile(), "importing, and the alt has the profile")
    -- No catch-up for b: what it keeps is what was held.
    w.drop = function(message, peer) return peer == b and message.msgType == "AUTH_LOGS" end
    return w, a, b, d, jobs
end

local function AdminOf(peer, id)
    return peer.Sync:IsSenderAuthorized(peer.profileId, id)
end

do
    local w, a, b, d, jobs = OwnerAltRaid(true)
    check(not AdminOf(a, CONTROL) and a:Profile():IsEffectiveOwner(CONTROL), "owner alt: linked, not an admin")
    check(d:Profile():IsEffectiveOwner(CONTROL), "owner alt: its own client agrees")

    w.now = w.now + 1
    assert(d:Profile():SetLootMode(REWARD))
    w:Run(2)
    local real = Sent(w, CONTROL, "NEW_LOG")
    equal(#real, 1, "owner alt: one change was sent")
    check(jobs.HasJob("profile:" .. a.profileId), "owner alt: still importing")

    -- An unlinked member, and the alt using an event owners have no right to.
    local unlinked = Forge(real[1].payload, FILLER, POINTS)
    b.Sync:OnBulkMessage(FILLER, "NEW_LOG", unlinked, "RAID")
    local points
    for _, log in ipairs(a:Profile()._lootLogs) do
        if log:GetEventType() == "POINT_CHANGE" then points = log:ToTable() end
    end
    local award = Forge({ sessionId = real[1].payload.sessionId, profileId = a.profileId, log = points }, CONTROL)
    b.Sync:OnBulkMessage(CONTROL, "NEW_LOG", award, "RAID")

    -- Forged and malformed candidates, from members and from outside the group.
    local ids = {}
    for i = 1, 700 do
        for _, sender in ipairs({ FILLER, WINNER, "Stranger-Garona" }) do
            local forged = Forge(real[1].payload, sender, POINTS)
            b.Sync:OnBulkMessage(sender, "NEW_LOG", forged, "RAID")
            ids[#ids + 1] = forged.log._id
        end
        local bad = Forge(real[1].payload, WINNER, POINTS)
        if i % 3 == 0 then bad.log = nil
        elseif i % 3 == 1 then bad.log._id = nil
        else bad.sessionId = "SES:other" end
        b.Sync:OnBulkMessage(WINNER, "NEW_LOG", bad, "RAID")
    end
    check(jobs.HasJob("profile:" .. a.profileId), "owner alt: a flood does not finish the import")
    local most, total = HeldCandidates(b)
    check(most <= 8 and total <= 32, "owner alt: few places per sender (" .. most .. ", " .. total .. ")")
    for sender in pairs(b.Sync._ownerCandidates or {}) do
        check(not sender:lower():find("stranger"), "owner alt: nothing kept from outside the group")
    end
    check(total > 8, "owner alt: members' candidates are held")

    Drain(w, b)
    check(HasLog(b, real[1].payload.log._id), "owner alt: the owner's change applied")
    equal(b:Profile()._lootMode, REWARD, "owner alt: the loot mode follows it")
    check(not HasLog(b, unlinked.log._id), "owner alt: an unlinked sender is refused")
    check(not HasLog(b, award.log._id), "owner alt: the alt cannot write other events")
    local applied = 0
    for _, id in ipairs(ids) do if HasLog(b, id) then applied = applied + 1 end end
    equal(applied, 0, "owner alt: no forged change applied")
    equal(select(2, HeldCandidates(b)), 0, "owner alt: nothing is left held")
    check(not jobs.IsPending("profile:" .. a.profileId), "owner alt: the lane is idle")
    NoErrors(w, "owner alt")
end

-- Many changes during one import: the newest are kept.
do
    local w, a, b, d = OwnerAltRaid(true)
    for i = 1, 13 do
        w.now = w.now + 1
        assert(d:Profile():SetLootMode(i % 2 == 1 and REWARD or POINTS))
        w:Run(1)
    end
    Drain(w, b)
    equal(b:Profile()._lootMode, REWARD, "many changes: the last one stands")
    NoErrors(w, "many changes")
end

-- Linking and unlinking during the import keep their place in the order.
do
    local w, a, b, d, jobs = OwnerAltRaid(false)
    w.now = w.now + 1
    assert(a:Profile():LinkCharacters(COORD, CONTROL))
    w:Run(2)
    w.now = w.now + 1
    assert(a:Profile():RemoveAdminMemberId(CONTROL))
    w:Run(2)
    w.now = w.now + 1
    assert(d:Profile():SetLootMode(REWARD))
    w:Run(2)
    local real = Sent(w, CONTROL, "NEW_LOG")
    local linked = real[#real].payload
    w.now = w.now + 1
    assert(a:Profile():UnlinkCharacter(CONTROL))
    w:Run(2)
    local after = Forge(linked, CONTROL, POINTS)
    b.Sync:OnBulkMessage(CONTROL, "NEW_LOG", after, "RAID")
    check(jobs.HasJob("profile:" .. a.profileId), "link order: still importing")
    Drain(w, b)
    check(HasLog(b, linked.log._id), "link order: a change after the link applied")
    check(not HasLog(b, after.log._id), "link order: a change after the unlink is refused")
    equal(b:Profile()._lootMode, REWARD, "link order: the mode is the owner's")
    NoErrors(w, "link order")
end

-- Held candidates alone never force the import, even when b leaves.
do
    local w, a, b, d, jobs = OwnerAltRaid(true)
    w.now = w.now + 1
    assert(d:Profile():SetLootMode(REWARD))
    w:Run(2)
    check(jobs.HasWaiting(), "leave: a change is held")
    b.Sync:Disable()
    check(jobs.HasJob("profile:" .. a.profileId), "leave: it does not finish the import")
    Drain(w, b)
    check(b:Profile() ~= nil and not b.Sync.state.active, "leave: the profile is kept and the session stays left")
    NoErrors(w, "leave")
end

-- A grant the handler cannot read admits nobody.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    local sid, pid = b.Sync.state.sessionId, a.profileId
    b.Sync:OnBulkMessage(a.id, "NEW_LOG", { sessionId = sid, profileId = pid,
        log = { _eventType = "ADMIN_ADDED", _data = { member = WINNER } } }, "RAID")
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    local template = Sent(w, COORD, "NEW_LOG")
    for _ = 1, 600 do
        b.Sync:OnBulkMessage(WINNER, "NEW_LOG", Forge(template[#template].payload, WINNER), "RAID")
    end
    check(jobs.HasJob("profile:" .. pid), "bad grant: a flood from the named member does not finish the import")
    Drain(w, b)
    NoErrors(w, "bad grant")
end

------------------------------------------------------------------------------
-- Safe mode applies to held bulk messages in arrival order
------------------------------------------------------------------------------
-- c is an admin whose log messages are captured and delivered by hand.
local function CapturedLogs(count)
    local w, a, b, jobs, c = Raid({ control = true })
    StartJoin(w, a)
    assert(jobs.HasJob("profile:" .. a.profileId) and c:Profile(), "importing")
    w.drop = function(message, peer)
        return peer == b and (message.msgType == "AUTH_LOGS"
            or (message.msgType == "NEW_LOG" and message.from == CONTROL))
    end
    for i = 1, count do
        w.now = w.now + 1
        assert(c:Profile():getMemberByID(MEMBERS[(i % #MEMBERS) + 1]):IncrementPoints({ profile = c:Profile() }))
    end
    w:Run(2)
    local logs = Sent(w, CONTROL, "NEW_LOG")
    assert(#logs >= count, "captured")
    local drops = { n = 0 }
    local inc = b.Sync._MInc
    b.Sync._MInc = function(self, key, n)
        if key == "sync.msg.drop.safe_mode.total" then drops.n = drops.n + (n or 1) end
        return inc(self, key, n)
    end
    local function Send(i)
        b.Sync:OnBulkMessage(c.id, "NEW_LOG", H.Copy(logs[i].payload), "RAID")
    end
    local function Applied(i) return HasLog(b, logs[i].payload.log._id) end
    return w, a, b, c, jobs, Send, Applied, drops
end

do
    local w, a, b, c, jobs, Send, Applied, drops = CapturedLogs(3)
    Send(1)
    assert(a.Sync:SetSessionSafeModeEnabled(true, "test"))
    w:Run(2)
    check(not b.Sync:IsSessionSafeModeEnabled(), "safe mode: the change waits its turn")
    Send(2)
    assert(a.Sync:SetSessionSafeModeEnabled(false, "test"))
    w:Run(2)
    Send(3)
    check(jobs.HasJob("profile:" .. a.profileId), "safe mode: still importing")
    Drain(w, b)
    check(Applied(1), "safe mode: bulk from before it applies")
    check(not Applied(2), "safe mode: bulk from during it is dropped")
    check(Applied(3), "safe mode: bulk from after it cleared applies")
    equal(drops.n, 1, "safe mode: the drop is counted once")
    check(not b.Sync:IsSessionSafeModeEnabled(), "safe mode: ends cleared")
    NoErrors(w, "safe mode")
end

-- Safe mode is on now, but the change that clears it is already queued.
do
    local w, a, b, c, jobs, Send, Applied, drops = CapturedLogs(2)
    assert(a.Sync:SetSessionSafeModeEnabled(true, "test"))
    w:Run(2)
    check(b.Sync:IsSessionSafeModeEnabled(), "queued clear: safe mode applied at once")
    Send(1)
    assert(a:Profile():SetRaidCheckMinimumItemLevel(615))
    w:Run(2)
    assert(a.Sync:SetSessionSafeModeEnabled(false, "test"))
    w:Run(2)
    Send(2)
    Drain(w, b)
    check(not Applied(1), "queued clear: bulk under safe mode is dropped")
    check(Applied(2), "queued clear: bulk after the clear applies")
    equal(drops.n, 1, "queued clear: one drop")
    NoErrors(w, "queued clear")
end

-- Heard only through the coordinator's heartbeat.
do
    local w, a, b, c, jobs, Send, Applied = CapturedLogs(2)
    Send(1)
    local previous = w.drop
    w.drop = function(message, peer)
        return previous(message, peer) or (peer == b and message.msgType == "SAFE_MODE_SET")
    end
    assert(a.Sync:SetSessionSafeModeEnabled(true, "test"))
    a.Sync:BroadcastSessionHeartbeat()
    w:Run(2)
    Send(2)
    Drain(w, b)
    check(b.Sync:IsSessionSafeModeEnabled(), "heartbeat safe mode: applied")
    check(Applied(1), "heartbeat safe mode: bulk from before it applies")
    check(not Applied(2), "heartbeat safe mode: bulk from after it is dropped")
    NoErrors(w, "heartbeat safe mode")
end

-- A successor takes over and enables it, heard through its heartbeats, all
-- behind what is already held.
do
    local w, a, b, c, jobs, Send, Applied = CapturedLogs(3)
    Send(1)
    local previous = w.drop
    w.drop = function(message, peer)
        return previous(message, peer) or (peer == b and message.msgType == "SAFE_MODE_SET")
    end
    Takeover(w, c)
    w:Run(2)
    c.Sync:BroadcastSessionHeartbeat()
    w:Run(2)
    Send(2)
    assert(c.Sync:SetSessionSafeModeEnabled(true, "test"))
    c.Sync:BroadcastSessionHeartbeat()
    w:Run(2)
    equal(b.Sync.state.coordinator, a.id, "takeover safe mode: the transition waits")
    check(jobs.HasJob("profile:" .. a.profileId), "takeover safe mode: still importing")
    Send(3)
    Drain(w, b)
    equal(b.Sync.state.coordinator, c.id, "takeover safe mode: successor applied")
    check(b.Sync:IsSessionSafeModeEnabled(), "takeover safe mode: enabled")
    check(Applied(1), "takeover safe mode: bulk from before the takeover applies")
    check(Applied(2), "takeover safe mode: bulk from before safe mode applies")
    check(not Applied(3), "takeover safe mode: bulk from after it is dropped")
    NoErrors(w, "takeover safe mode")
end

-- The player's own safe mode judges a message as it arrives.
do
    local w, a, b, c, jobs, Send, Applied = CapturedLogs(2)
    Send(1)
    b.Sync:SetLocalSafeModeEnabled(true, "test")
    Send(2)
    Drain(w, b)
    check(Applied(1), "local safe mode: what had arrived applies")
    check(not Applied(2), "local safe mode: later bulk is dropped")
    NoErrors(w, "local safe mode")
end

------------------------------------------------------------------------------
-- A choice the player makes during an import stands
------------------------------------------------------------------------------
local function Chooser()
    local w, a, b, jobs = Raid()
    LoadInto(b, "SpectrumFederation/modules/Settings/Store.lua")
    local store = b.SF.SettingsStore
    local mine, other = b.SF.LootProfile.new("Mine"), b.SF.LootProfile.new("Other")
    for _, profile in ipairs({ mine, other }) do
        b.SF.lootHelperDB.profiles[profile:GetProfileId()] = profile
    end
    assert(store:SetActiveLootHelperProfileId(mine:GetProfileId()))
    StartJoin(w, a)
    assert(jobs.HasJob("profile:" .. a.profileId), "importing")
    local function Choose(profile)
        assert(store:SetActiveLootHelperProfileId(profile and profile:GetProfileId() or nil))
    end
    return w, a, b, Choose, mine:GetProfileId(), mine, other
end

for label, choose in pairs({
    ["A, B, A"] = function(Choose, mine, other) Choose(other) Choose(mine) end,
    ["A again"] = function(Choose, mine) Choose(mine) end,
    ["A, none, A"] = function(Choose, mine) Choose(nil) Choose(mine) end,
}) do
    local w, a, b, Choose, mineId, mine, other = Chooser()
    choose(Choose, mine, other)
    Drain(w, b)
    check(b:Profile() ~= nil, label .. ": the session profile is stored")
    equal(b.SF.lootHelperDB.activeProfileId, mineId, label .. ": the player's choice stays")
    NoErrors(w, label)
end

-- The choice also stands when the import is finished at once or cancelled.
do
    local w, a, b, Choose, mineId, mine, other = Chooser()
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    Choose(other) Choose(mine)
    b.Sync:_ResetSessionState("test")
    check(b.SF.lootHelperDB.profiles[a.profileId] ~= nil, "choice then leave: the import is finished")
    equal(b.SF.lootHelperDB.activeProfileId, mineId, "choice then leave: the choice stays")
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, mineId, "choice then leave: and afterwards")
    NoErrors(w, "choice then leave")
end
do
    local w, a, b, Choose, mineId, mine, other = Chooser()
    Choose(other) Choose(mine)
    b.SF:ResetAllLootHelperSettings()
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, nil, "choice then reset: nothing is selected")
    equal(next(b.SF.lootHelperDB.profiles), nil, "choice then reset: nothing comes back")
    NoErrors(w, "choice then reset")
end
do
    local w, a, b, Choose, mineId, mine, other = Chooser()
    local publish, calls = b.Sync._CompleteProfileSnapshot, 0
    b.Sync._CompleteProfileSnapshot = function(...)
        calls = calls + 1
        if calls == 1 then error("simulated publish failure") end
        return publish(...)
    end
    Choose(other) Choose(mine)
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, mineId, "choice then failure: the choice stays")
    w.errors = {}
end

-- Choosing no profile is a choice too.
do
    local w, a, b, jobs = Raid()
    LoadInto(b, "SpectrumFederation/modules/Settings/Store.lua")
    StartJoin(w, a)
    assert(jobs.HasJob("profile:" .. a.profileId) and b.SF.lootHelperDB.activeProfileId == nil, "importing, none chosen")
    assert(b.SF.SettingsStore:SetActiveLootHelperProfileId(nil))
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, nil, "none chosen: it stays that way")
    NoErrors(w, "none chosen")
end

-- Sync selecting the same profile again is not the player choosing.
do
    local w, a, b, _, mineId = Chooser()
    b.Sync:RebuildProfile(mineId, "test")
    Drain(w, b)
    equal(b.SF.lootHelperDB.activeProfileId, a.profileId, "no choice: the session profile is selected")
    NoErrors(w, "no choice")
end

-- Two imports queued together: the second still follows when nobody chose,
-- and neither takes over after a choice.
for _, chooses in ipairs({ false, true }) do
    local label = "two imports" .. (chooses and " with a choice" or "")
    local w, a, b, Choose, mineId, mine, other = Chooser()
    local first = a.profileId
    assert(a.Sync:EndSession("test", true))
    w:Run(3)
    a:CreateProfile("Second", MEMBERS, { JOINER, CONTROL })
    History(w, a, 8)
    local second = a.profileId
    assert(a.Sync:StartSession(second))
    w:Run(15)
    local jobs = b.SF.LootJobs
    check(jobs.HasJob("profile:" .. first) and jobs.HasJob("profile:" .. second), label .. ": both are queued")
    if chooses then Choose(other) Choose(mine) end
    Drain(w, b)
    check(b.SF.lootHelperDB.profiles[first] ~= nil and b.SF.lootHelperDB.profiles[second] ~= nil,
        label .. ": both stored")
    equal(b.SF.lootHelperDB.activeProfileId, chooses and mineId or second, label .. ": selection")
    NoErrors(w, label)
end

------------------------------------------------------------------------------
-- A session end is not lost behind many accepted changes
------------------------------------------------------------------------------
do
    local w, a, b, jobs, c = Raid({ control = true })
    StartJoin(w, a)
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    check(jobs.HasWaiting(), "end: a change is held")
    -- The raid lead passes back and forth, each change announced for real.
    local holder = a
    for i = 1, 5 do
        local nextHolder = holder == a and c or a
        Takeover(w, nextHolder)
        w:Run(2)
        nextHolder.Sync:BroadcastSessionHeartbeat()
        assert(nextHolder.Sync:SetSessionSafeModeEnabled(i % 2 == 1, "test"))
        w:Run(2)
        holder = nextHolder
    end
    assert(holder.Sync:EndSession("test", true))
    w:Run(3)
    check(jobs.HasJob("profile:" .. a.profileId), "end: still importing")
    Drain(w, b)
    check(not b.Sync.state.active, "end: the session ended")
    NoErrors(w, "end")
end

-- One sender announcing without limit keeps few places and cannot crowd out
-- the coordinator's end.
for _, forged in ipairs({ "COORD_TAKEOVER", "SES_END" }) do
    local label = "crowding with " .. forged
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    local state = b.Sync.state
    local sid, pid, epoch = state.sessionId, state.profileId, state.coordEpoch
    local function P(who, at)
        return { sessionId = sid, profileId = pid, coordinator = who, coordEpoch = at }
    end
    for i = 1, 600 do
        b.Sync:OnControlMessage(FILLER, forged, P(FILLER, epoch + i), "RAID")
    end
    check(#(b.Sync._queuedAuthority or {}) <= 8,
        label .. ": few places for one sender (" .. #(b.Sync._queuedAuthority or {}) .. ")")
    check(jobs.HasJob("profile:" .. pid), label .. ": the import is not finished")
    local changes = 0
    local takeover = b.Sync.HandleCoordinatorTakeover
    b.Sync.HandleCoordinatorTakeover = function(self, sender, payload)
        if sender == a.id then changes = changes + 1 end
        return takeover(self, sender, payload)
    end
    b.Sync:OnControlMessage(a.id, "COORD_TAKEOVER", P(a.id, epoch + 900), "RAID")
    local ends = 0
    local handler = b.Sync.HandleSessionEnd
    b.Sync.HandleSessionEnd = function(self, sender, payload)
        if sender == a.id then ends = ends + 1 end
        return handler(self, sender, payload)
    end
    b.Sync:OnControlMessage(a.id, "SES_END", P(a.id, epoch + 1000), "RAID")
    Drain(w, b)
    equal(changes, 1, label .. ": the coordinator's change is delivered")
    check(not state.active, label .. ": the session ends")
    equal(ends, 1, label .. ": the coordinator's end is delivered")
    NoErrors(w, label)
end

-- Another sender's queued end does not stand in for the coordinator's.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    local state = b.Sync.state
    local sid, pid, epoch = state.sessionId, state.profileId, state.coordEpoch
    local senders = {}
    local handler = b.Sync.HandleSessionEnd
    b.Sync.HandleSessionEnd = function(self, sender, payload)
        senders[#senders + 1] = sender
        return handler(self, sender, payload)
    end
    local function End(who, at)
        b.Sync:OnControlMessage(who, "SES_END",
            { sessionId = sid, profileId = pid, coordinator = who, coordEpoch = at }, "RAID")
    end
    End(FILLER, epoch + 5)
    End(a.id, epoch + 1)
    End(a.id, epoch + 1)
    check(jobs.HasJob("profile:" .. pid), "second end: still importing")
    Drain(w, b)
    equal(table.concat(senders, ","), FILLER .. "," .. a.id, "second end: both are delivered, the repeat once")
    check(not state.active, "second end: the session ended")
    NoErrors(w, "second end")
end

-- Many members who are not admins share one set of places.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    local state = b.Sync.state
    local sid, pid, epoch = state.sessionId, state.profileId, state.coordEpoch
    for i = 1, 40 do
        local who = "Raider" .. i .. "-Garona"
        for _, msgType in ipairs({ "COORD_TAKEOVER", "SES_END" }) do
            b.Sync:OnControlMessage(who, msgType,
                { sessionId = sid, profileId = pid, coordinator = who, coordEpoch = epoch + i }, "RAID")
        end
    end
    check(#(b.Sync._queuedAuthority or {}) <= 10,
        "many senders: non-admins share their places (" .. #(b.Sync._queuedAuthority or {}) .. ")")
    check(jobs.HasJob("profile:" .. pid), "many senders: the import is not finished")
    Drain(w, b)
    NoErrors(w, "many senders")
end

-- An end has its own place: the sender's other changes all stay.
do
    local w, a, b, jobs = Raid()
    StartJoin(w, a)
    w.now = w.now + 1
    assert(a:Profile():getMemberByID(WINNER):IncrementPoints({ profile = a:Profile() }))
    w:Run(2)
    local modes, ends = 0, 0
    local onMode, onEnd = b.Sync.HandleSafeModeSet, b.Sync.HandleSessionEnd
    b.Sync.HandleSafeModeSet = function(self, ...) modes = modes + 1 return onMode(self, ...) end
    b.Sync.HandleSessionEnd = function(self, ...) ends = ends + 1 return onEnd(self, ...) end
    for i = 1, 3 do
        assert(a.Sync:SetSessionSafeModeEnabled(i % 2 == 1, "test"))
        w:Run(2)
    end
    assert(a.Sync:EndSession("test", true))
    w:Run(3)
    check(jobs.HasJob("profile:" .. a.profileId), "own changes: still importing")
    Drain(w, b)
    equal(modes, 3, "own changes: all delivered")
    equal(ends, 1, "own changes: and the end")
    check(not b.Sync.state.active, "own changes: the session ended")
    NoErrors(w, "own changes")
end

-- A repeat is never moved ahead of what arrived between the two.
do
    local w, a, b, c, jobs, Send, Applied = CapturedLogs(3)
    Send(1)
    Takeover(w, c)
    w:Run(2)
    Send(2)
    local queued = #(b.Sync._queuedAuthority or {})
    c.Sync:BroadcastSessionHeartbeat()
    c.Sync:BroadcastSessionHeartbeat()
    w:Run(2)
    check(#(b.Sync._queuedAuthority or {}) <= queued + 1, "repeats: heartbeats do not pile up")
    Send(3)
    local seen = {}
    local handler = b.Sync.HandleNewLog
    b.Sync.HandleNewLog = function(self, sender, payload)
        seen[#seen + 1] = self.state.coordinator
        return handler(self, sender, payload)
    end
    Drain(w, b)
    equal(seen[1], a.id, "repeats: what arrived first runs under the old coordinator")
    equal(seen[#seen], c.id, "repeats: what arrived later runs under the new one")
    NoErrors(w, "repeats")
end

-- A repeat with newer details replaces the queued one only while nothing else
-- has arrived since.
do
    local w, a, b, c, jobs, Send = CapturedLogs(2)
    Send(1)
    local state = b.Sync.state
    local epoch = state.coordEpoch + 1
    local function Heartbeat(marker)
        b.Sync:OnControlMessage(a.id, "SES_HEARTBEAT", { sessionId = state.sessionId, profileId = state.profileId,
            coordinator = a.id, coordEpoch = epoch, marker = marker }, "RAID")
    end
    local seen = {}
    local handler = b.Sync.HandleSessionHeartbeat
    b.Sync.HandleSessionHeartbeat = function(self, sender, payload)
        if payload.marker then seen[#seen + 1] = payload.marker end
        return handler(self, sender, payload)
    end
    Heartbeat(1)
    Heartbeat(2)
    Send(2)
    Heartbeat(3)
    Drain(w, b)
    equal(table.concat(seen, ","), "2", "repeat details: the last one before the write")
    NoErrors(w, "repeat details")
end

-- A local leave drops queued changes from others without finishing for them.
do
    local w, a, b, d, jobs = OwnerAltRaid(true)
    w.now = w.now + 1
    assert(d:Profile():SetLootMode(REWARD))
    w:Run(2)
    local state = b.Sync.state
    b.Sync:OnControlMessage(a.id, "COORD_TAKEOVER", { sessionId = state.sessionId, profileId = state.profileId,
        coordinator = a.id, coordEpoch = state.coordEpoch + 5 }, "RAID")
    check(#(b.Sync._queuedAuthority or {}) == 1, "leave with a change queued: queued")
    b.Sync:Disable()
    check(jobs.HasJob("profile:" .. a.profileId), "leave with a change queued: not finished")
    equal(#(b.Sync._queuedAuthority or {}), 0, "leave with a change queued: forgotten")
    Drain(w, b)
    check(not b.Sync.state.active, "leave with a change queued: the session is not rejoined")
    NoErrors(w, "leave with a change queued")
end

finish()
