-- RC source rows and their BIS_OUTCOME rows often sort out of compare order:
-- the source carries the master looter's history time and the outcome carries
-- the writer's server time. These tests count full replays and require the
-- incrementally maintained projection to equal a full replay after every
-- insert.
-- Run from the repository root: lua5.1 tests/lua/out_of_order_projection_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD = "Alpha-Garona"
local FOLLOWER = "Bravo-Garona"
local MEMBERS = { COORD, FOLLOWER, "Cara-Garona", "Dane-Garona" }
local HEAD, RING, TRINKET = 19000, 30000, 40000

local function Setup()
    local w = H.NewWorld()
    local a = w:Peer(COORD)
    local b = w:Peer(FOLLOWER)
    a:CreateProfile("Raid", MEMBERS, { FOLLOWER })
    b:ImportFrom(a)
    a.Sync:Enable(); b.Sync:Enable()
    assert(a.Sync:StartSession(a.profileId))
    w:Run(20)
    for _, peer in ipairs({ a, b }) do
        local Identity = peer.SF.LootHelperIdentity
        local replay = Identity.Replay
        peer.replays = 0
        Identity.Replay = function(...)
            peer.replays = peer.replays + 1
            return replay(...)
        end
    end
    return w, a, b
end

-- Derived state that decides BiS, points and specializations. Ranks are only
-- meaningful relative to each other, so assignments are listed in rank order.
local function Serialize(value, out, seen)
    local kind = type(value)
    if kind ~= "table" then
        out[#out + 1] = tostring(value)
        return
    end
    seen = seen or {}
    if seen[value] then out[#out + 1] = "cycle"; return end
    seen[value] = true
    local keys = {}
    for k in pairs(value) do
        if k ~= "rank" and k ~= "log" and k ~= "earliest" then keys[#keys + 1] = k end
    end
    table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
    out[#out + 1] = "{"
    for _, k in ipairs(keys) do
        out[#out + 1] = tostring(k)
        out[#out + 1] = "="
        Serialize(value[k], out, seen)
        out[#out + 1] = ";"
    end
    out[#out + 1] = "}"
    seen[value] = nil
end

local function Derived(projection)
    local state = projection.bis.state
    local order = {}
    for id, assignment in pairs(state.assignments) do
        order[#order + 1] = { id = id, rank = assignment.rank or 0 }
    end
    table.sort(order, function(x, y) return x.rank < y.rank end)
    local ids = {}
    for i = 1, #order do ids[i] = order[i].id end
    local out = {}
    Serialize({
        awards = state.awards,
        assignments = state.assignments,
        assignmentOrder = ids,
        activeByAward = state.activeByAward,
        outcomeWinner = state.outcomeWinner,
        frozenOverflow = state.frozenOverflow,
        specs = projection.specs,
        slots = projection.bis.slotsByMember,
        pool = projection.bis.poolByMember,
        points = projection.points,
        attendance = projection.attendance,
        armor = projection.armor,
        identity = projection.identityOf,
    }, out)
    return table.concat(out)
end

-- Compare with a full replay, then restore the incremental projection so
-- errors can accumulate across later inserts.
local function MatchesReplay(peer)
    local profile = peer:Profile()
    local incremental = profile._identityProjection
    local mine = Derived(incremental)
    local count = peer.replays
    profile:ApplyIdentityProjection({ force = true })
    local replayed = Derived(profile._identityProjection)
    profile._identityProjection = incremental
    peer.replays = count
    if mine ~= replayed and not peer.reported then
        peer.reported = true
        local i = 1
        while mine:sub(i, i) == replayed:sub(i, i) do i = i + 1 end
        io.stderr:write("incremental: ..." .. mine:sub(math.max(1, i - 200), i + 200) .. "\n")
        io.stderr:write("replayed:    ..." .. replayed:sub(math.max(1, i - 200), i + 200) .. "\n")
    end
    return mine == replayed
end

local sequence = 0
local function Award(peer, awarder, winner, itemBase, skew)
    sequence = sequence + 1
    local id = tostring(math.floor(peer.world.now) + (skew or 0)) .. "-" .. sequence
    local history = peer:History(id, winner, itemBase + sequence)
    local ok, err, key = peer:Award(awarder, winner, history)
    assert(ok, tostring(err))
    return key
end

local function Rows(peer, key)
    local source, outcome
    for _, log in ipairs(peer:Profile()._lootLogs) do
        local data = log:GetEventData()
        if data.awardKey == key then
            if log:GetEventType() == "RC_LOOT_COUNCIL" then source = log:ToTable() end
            if log:GetEventType() == "BIS_OUTCOME" then outcome = log:ToTable() end
        end
    end
    return source, outcome
end

local function Insert(peer, row)
    local log = assert(peer.SF.LootLog.FromTable(row, { allowUnknownEventType = true }))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
end

local function WriterRun(label, awarder, skew, itemBase, winners, gap)
    local w, a = Setup()
    local exact, keys = true, {}
    a.replays = 0
    for i, winner in ipairs(winners) do
        keys[i] = Award(a, awarder, winner, itemBase, skew)
        exact = exact and MatchesReplay(a)
        if gap then w.now = w.now + gap end
    end
    equal(a.replays, 0, label .. ": no full replay while recording")
    check(exact, label .. ": incremental state equals a full replay")
    return a, keys
end

local TEN = {}
for i = 1, 10 do TEN[i] = MEMBERS[(i % #MEMBERS) + 1] end

do -- The master looter's clock is ahead, so each outcome sorts before its source.
    local a, keys = WriterRun("ml ahead", COORD, 3, HEAD, TEN, 30)
    equal(a:OutcomeFor(keys[1]), "ASSIGNED", "ml ahead: first helm")
    equal(a:OutcomeFor(keys[5]), "OVERFLOW", "ml ahead: the same winner's second helm")
end

do -- Equal clocks, but the master looter's name sorts after the writer's.
    WriterRun("name order", FOLLOWER, 0, HEAD, TEN, 30)
end

do -- Back-to-back awards in one second, with and without skew.
    local winners = { "Cara-Garona", "Cara-Garona", "Cara-Garona", "Dane-Garona", "Dane-Garona", "Cara-Garona" }
    local a, keys = WriterRun("burst", FOLLOWER, 0, RING, winners)
    equal(a:OutcomeFor(keys[1]), "ASSIGNED", "burst: first ring")
    equal(a:OutcomeFor(keys[2]), "ASSIGNED", "burst: second ring")
    equal(a:OutcomeFor(keys[3]), "OVERFLOW", "burst: third ring")
    WriterRun("burst, ml ahead", FOLLOWER, 2, TRINKET, winners)
    WriterRun("burst, ml behind", FOLLOWER, -2, HEAD, winners)
end

do -- A master looter clock behind: each new source sorts before older outcomes.
    WriterRun("ml behind, one second apart", COORD, -5, HEAD, TEN, 1)
end

do -- A follower receives the writer's live messages in order.
    local w, a, b = Setup()
    b.replays = 0
    local exact = true
    for i = 1, 8 do
        Award(a, FOLLOWER, TEN[i], i % 2 == 0 and RING or HEAD, 3)
        w:Run(2)
        exact = exact and MatchesReplay(b)
    end
    equal(#b:Rows("BIS_OUTCOME"), 8, "follower: every outcome arrived")
    equal(b.replays, 0, "follower: no full replay")
    check(exact, "follower: incremental state equals a full replay")
end

-- Rows produced by the writer, for delivery in other orders.
local function Produce(count, itemBase, skew, winners)
    local w, a, b = Setup()
    local rows = {}
    w.drop = function(message) return message.msgType == "NEW_LOG" end
    for i = 1, count do
        local key = Award(a, COORD, winners[i] or TEN[i], itemBase, type(skew) == "table" and skew[i] or skew)
        local source, outcome = Rows(a, key)
        rows[i] = { source = source, outcome = outcome }
    end
    return w, a, b, rows
end

local function Deliver(b, ordered)
    local exact = true
    for _, row in ipairs(ordered) do
        Insert(b, row)
        exact = exact and MatchesReplay(b)
    end
    return exact
end

do -- Sources first, outcomes afterwards, as after a deferred backfill.
    local _, _, b, r = Produce(3, HEAD, 0, { "Cara-Garona", "Cara-Garona", "Dane-Garona" })
    b.replays = 0
    check(Deliver(b, { r[1].source, r[2].source, r[3].source, r[1].outcome, r[2].outcome, r[3].outcome }),
        "deferred: state equals a full replay at every step")
    equal(b.replays, 0, "deferred: no full replay")
end

do -- Truly noncommutative orders keep the full replay.
    local _, _, b, r = Produce(2, HEAD, 0, { "Cara-Garona", "Cara-Garona" })
    b.replays = 0
    check(Deliver(b, { r[1].outcome, r[1].source }), "early outcome: state equals a full replay")
    check(b.replays >= 1, "early outcome: the source after its outcome replays")

    _, _, b, r = Produce(2, HEAD, 0, { "Cara-Garona", "Cara-Garona" })
    check(Deliver(b, { r[1].source, r[2].source, r[2].outcome }), "reversed outcomes: first step")
    b.replays = 0
    check(Deliver(b, { r[1].outcome }), "reversed outcomes: state equals a full replay")
    check(b.replays >= 1, "reversed outcomes: an earlier counter arriving late replays")
    equal(b:OutcomeFor(r[1].source._externalId), "ASSIGNED", "reversed outcomes: the earlier award holds the slot")
end

do -- A source that an override already names must replay.
    local _, a, b, r = Produce(1, HEAD, -30, { "Cara-Garona" })
    local key = r[1].source._externalId
    local override = a.SF.LootLog.new("BIS_OVERRIDE", {
        action = "ASSIGN",
        viewMember = "Cara-Garona",
        awardRef = { kind = "RC", id = key },
        sourceLogId = key,
        preOpAuthorMax = {},
        assignmentScopeMembers = { "Cara-Garona" },
        assignedSlots = { "Head" },
        slotBinding = "BOUND",
    }, { author = COORD, counter = 900, profile = a:Profile(), skipPermission = true })
    if override then
        Insert(b, override:ToTable())
        b.replays = 0
        check(Deliver(b, { r[1].source }), "override first: state equals a full replay")
        check(b.replays >= 1, "override first: the named source replays")
    else
        check(false, "override first: the override row could not be built")
    end
end

-- Another writer's newer override already holds the slot when an earlier
-- source and its outcome arrive. Replay gives the slot to the earlier outcome,
-- so the late source must not count as proof that the outcome is in order.
do
    local w, _, b, r = Produce(2, HEAD, { -10, -5 }, { "Cara-Garona", "Cara-Garona" })
    w.now = w.now + 30 -- newer override, without running the network
    local named = r[2].source._externalId
    local override = assert(b.SF.LootLog.new("BIS_OVERRIDE", {
        action = "ASSIGN",
        viewMember = "Cara-Garona",
        awardRef = { kind = "RC", id = named },
        sourceLogId = named,
        preOpAuthorMax = {},
        assignmentScopeMembers = { "Cara-Garona" },
        assignedSlots = { "Head" },
        slotBinding = "BOUND",
    }, { author = FOLLOWER, counter = 900, profile = b:Profile(), skipPermission = true }))
    Insert(b, r[2].source)
    Insert(b, override:ToTable())
    b.replays = 0
    check(Deliver(b, { r[1].source }), "newer override: the late source equals a full replay")
    check(Deliver(b, { r[1].outcome }), "newer override: its outcome equals a full replay")
    equal(b:OutcomeFor(r[1].source._externalId), "ASSIGNED", "newer override: the earlier outcome holds the slot")
    local state = b:Profile()._identityProjection.bis.state
    check(state.outcomeWinner[r[1].source._externalId] ~= nil, "newer override: the outcome is the recorded winner")
    check(state.assignments[override:GetID()] == nil, "newer override: the conflicting override is rejected")
end

do -- Random delivery orders never diverge from a full replay.
    math.randomseed(20261228)
    local diverged, inserts, replays = 0, 0, 0
    for round = 1, 60 do
        local winners, skew = {}, {}
        for i = 1, 6 do
            winners[i] = MEMBERS[math.random(1, 3)]
            skew[i] = math.random(-4, 4)
        end
        local base = ({ HEAD, RING, TRINKET })[(round % 3) + 1]
        local _, _, b, r = Produce(6, base, skew, winners)
        local ordered = {}
        for i = 1, 6 do
            ordered[#ordered + 1] = r[i].source
            ordered[#ordered + 1] = r[i].outcome
        end
        -- Mostly in order, with nearby swaps; a few rounds are fully shuffled.
        for i = #ordered, 2, -1 do
            if round % 10 == 0 or math.random() < 0.35 then
                local j = round % 10 == 0 and math.random(1, i) or math.max(1, i - math.random(1, 3))
                ordered[i], ordered[j] = ordered[j], ordered[i]
            end
        end
        b.replays = 0
        for _, row in ipairs(ordered) do
            Insert(b, row)
            inserts = inserts + 1
            if not MatchesReplay(b) then diverged = diverged + 1 break end
        end
        replays = replays + b.replays
    end
    equal(diverged, 0, "random: no divergence over " .. inserts .. " inserts")
    check(replays < inserts / 2, "random: most inserts avoid a replay (" .. replays .. " of " .. inserts .. ")")
end

-- A row that observed an author's counters waits, in replay, for that author's
-- counter-0 rows when the counted ones are missing here.
do
    local _, _, b, r = Produce(1, HEAD, 0, { "Cara-Garona" })
    local SF = b.SF
    local source, outcome = r[1].source, r[1].outcome
    local at = source._timestamp
    local function Stored(eventType, data, author, counter, timestamp)
        local log = assert(SF.LootLog.new(eventType, data, {
            profile = b:Profile(), author = author, counter = counter, timestamp = timestamp, skipPermission = true,
        }))
        assert(b:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    end
    outcome._timestamp = at + 2
    outcome._data.preOpAuthorMax = { { author = COORD, counter = outcome._counter - 1 } }
    outcome._fingerprint = SF.LootLog.ComputeFingerprintFromTable(outcome)
    Insert(b, source)
    Stored("ARMOR_CHANGE", { member = "Cara-Garona", slot = "Head", action = "USED",
        preOpAuthorMax = { { author = "Zed-Garona", counter = 3 } } }, FOLLOWER, 1, at + 1)
    Stored("ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" }, "Cara-Garona", 1, at + 4)
    Insert(b, outcome)
    b:Profile():ApplyIdentityProjection({ force = true })
    b.replays = 0
    local canonical = assert(SF.LootLog.BuildRCLootCouncilCanonical("Zed-Garona", "Dane-Garona",
        b:History((math.floor(b.world.now)) .. "-9", "Dane-Garona", RING + 1)))
    local data = SF.LootLog.BuildRCLootCouncilEventData(canonical)
    local late = assert(SF.LootLog.new("RC_LOOT_COUNCIL", data, {
        profile = b:Profile(), author = "Zed-Garona", counter = 0, timestamp = at + 3,
        externalId = canonical.awardKey, skipPermission = true,
    }))
    assert(b:Profile():AddLootLog(late, { skipPermission = true, skipBroadcast = true }))
    check(MatchesReplay(b), "missing frontier: the late counter-0 row equals a replay")
    check(b.replays >= 1, "missing frontier: and is replayed, not appended")
end

finish()
