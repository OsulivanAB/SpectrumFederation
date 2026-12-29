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

-- Two writers who have not seen each other's award decide the same free slot,
-- all in one second. Bravo writes a counted row first; Aaron has seen it and
-- Anna has not. The master looter is Amy. Replay makes Aaron's outcome wait for
-- Bravo's row, so Anna's takes the slot.
local function Race(eventType, data, annaSetting)
    local winner = "Cara-Garona"
    local function Peer(name, source)
        local world = H.NewWorld()
        local peer = world:Peer(name)
        if source then peer:ImportFrom(source) end
        return world, peer
    end
    local wp, owner = Peer("Bravo-Garona")
    owner:CreateProfile("Raid", { "Bravo-Garona", "Aaron-Garona", "Anna-Garona", winner, "Dane-Garona" },
        { "Aaron-Garona", "Anna-Garona" })
    local _, base = Peer("Dane-Garona", owner)
    local wa, aaron = Peer("Aaron-Garona", owner)
    local wn, anna = Peer("Anna-Garona", owner)
    local second = math.floor(wp.now) + 600

    wp.now = second
    local counted = assert(owner.SF.LootLog.new(eventType, data, { profile = owner:Profile(), skipPermission = true }))
    Insert(aaron, counted:ToTable())

    local function Record(world, peer, seq)
        peer.Sync:Enable()
        assert(peer.Sync:StartSession(peer.profileId))
        world:Run(20)
        world.now = second
        local ok, err, key = peer:Award("Amy-Garona", winner,
            peer:History(second .. "-" .. seq, winner, HEAD + seq))
        assert(ok, tostring(err))
        local source, outcome = Rows(peer, key)
        assert(source._timestamp == second and outcome._timestamp == second, "one second")
        assert(outcome._data.outcome == "ASSIGNED", "each writer assigns the free slot")
        return source, outcome
    end
    local rows = { P = counted:ToTable() }
    rows.S1, rows.OA = Record(wa, aaron, 1)
    if annaSetting then
        wn.now = second
        local log = assert(anna.SF.LootLog.new("SAFEMODE_CHANGE", { enabled = true },
            { profile = anna:Profile(), skipPermission = true }))
        assert(anna:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
        rows.Q = log:ToTable()
    end
    rows.S2, rows.OB = Record(wn, anna, 2)

    local _, receiver = Peer("Echo-Garona", base)
    local replay = receiver.SF.LootHelperIdentity.Replay
    receiver.replays = 0
    receiver.SF.LootHelperIdentity.Replay = function(...)
        receiver.replays = receiver.replays + 1
        return replay(...)
    end
    return receiver, rows
end

local function HeadHolder(peer)
    for id, assignment in pairs(peer:Profile()._identityProjection.bis.state.assignments) do
        if assignment.active then return id end
    end
end

for _, case in ipairs({
    { "attendance", "ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" } },
    { "points", "POINT_CHANGE", { member = "Dane-Garona", change = "INCREMENT" } },
    { "setting change", "SAFEMODE_CHANGE", { enabled = true } },
}) do
    local label, eventType, data = case[1], case[2], case[3]

    local receiver, rows = Race(eventType, data)
    local exact = true
    for _, name in ipairs({ "P", "S1", "OA", "S2", "OB" }) do
        Insert(receiver, rows[name])
        exact = exact and MatchesReplay(receiver)
    end
    check(exact, label .. " race: awards, assignments and armor equal a full replay at every step")
    equal(HeadHolder(receiver), rows.OB._id, label .. " race: the replay winner holds the slot")

    -- The counted row arrives after the outcome that saw it. It sorts last but
    -- does not replay last, so the cached order must not be trusted.
    receiver, rows = Race(eventType, data)
    for _, name in ipairs({ "S1", "OA", "S2", "OB", "P" }) do
        Insert(receiver, rows[name])
    end
    receiver:Profile():HiddenLootLogIds()
    check(MatchesReplay(receiver), label .. " late: reading the winners replays")
    equal(HeadHolder(receiver), rows.OB._id, label .. " late: the replay winner holds the slot")
end

do -- A row the projection ignores arrives out of order. Kept at the end of the
    -- order, it would let Anna's outcome be appended where replay does not put it.
    local receiver, rows = Race("ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" }, true)
    local exact = true
    for _, name in ipairs({ "S1", "S2", "P", "OA", "Q", "OB" }) do
        Insert(receiver, rows[name])
        exact = exact and MatchesReplay(receiver)
    end
    check(exact, "late setting row: every step equals a full replay")
    equal(HeadHolder(receiver), rows.OB._id, "late setting row: the replay winner holds the slot")
end

do -- A burst of counted rows in one second stays on the fast path.
    local _, _, b, r = Produce(2, HEAD, 0, { "Cara-Garona", "Dane-Garona" })
    Insert(b, r[1].source)
    Insert(b, r[1].outcome)
    b.replays = 0
    local at = r[2].source._timestamp
    for i, member in ipairs(MEMBERS) do
        local log = assert(b.SF.LootLog.new("ATTENDANCE_CHANGE", { member = member, change = "INCREMENT" },
            { profile = b:Profile(), author = COORD, counter = r[1].outcome._counter + i,
              timestamp = at, skipPermission = true }))
        assert(b:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    end
    local profile = b:Profile()
    equal(#profile._identityProjection.orderedLogs, #profile._lootLogs, "burst rows: the order keeps every row")
    equal(b.replays, 0, "burst rows: no full replay")
    check(MatchesReplay(b), "burst rows: state equals a full replay")
end

do -- Ten live awards with an attendance change after each.
    local w, a, b = Setup()
    b.replays = 0
    local exact = true
    for i = 1, 10 do
        Award(a, COORD, TEN[i], ({ HEAD, RING, TRINKET })[i % 3 + 1], 3)
        w:Run(5)
        local log = assert(a.SF.LootLog.new("ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" },
            { profile = a:Profile(), skipPermission = true }))
        assert(a:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
        Insert(b, log:ToTable())
        w:Run(5)
        -- The reads a roster, gear board or loot log refresh makes.
        b:Profile():GetIdentityBisSlots(TEN[i])
        b:Profile():HiddenLootLogIds()
        exact = exact and MatchesReplay(b)
    end
    equal(#b:Rows("BIS_OUTCOME"), 10, "attendance between awards: every outcome arrived")
    equal(b.replays, 0, "attendance between awards: no full replay")
    check(exact, "attendance between awards: state equals a full replay")
end

-- Cara is a Holy Paladin: a two-hander takes both weapon slots, a one-hander
-- takes one and leaves the off-hand for a shield. Aaron has seen Bravo's row
-- and awards a two-hander; Anna has not and awards a one-hander in the same
-- second. Replay makes Aaron's wait, so Anna's is assigned and the off-hand
-- stays free. Bravo's clock is skew seconds ahead of everyone else's.
local TWOHAND, ONEHAND, SHIELD = 51000, 52000, 53000
local CARA = "Cara-Garona"

local function ArmedPeer(name, from)
    local world = H.NewWorld()
    local peer = world:Peer(name)
    local plain = peer.env.GetItemInfoInstant
    peer.env.GetItemInfoInstant = function(item)
        local id = tonumber(item) or tonumber(tostring(item):match("item:(%d+)")) or 0
        if id >= SHIELD and id < SHIELD + 1000 then return id, "Armor", "Shields", "INVTYPE_SHIELD", 0, 4, 6 end
        if id >= ONEHAND and id < SHIELD then return id, "Weapon", "Sword", "INVTYPE_WEAPON", 0, 2, 7 end
        if id >= TWOHAND and id < ONEHAND then return id, "Weapon", "Sword", "INVTYPE_2HWEAPON", 0, 2, 8 end
        return plain(item)
    end
    if from then peer:ImportFrom(from) end
    return peer, world
end

local function AddRow(peer, eventType, data, opts)
    opts = opts or {}
    opts.profile, opts.skipPermission = peer:Profile(), true
    if eventType == "SPEC_CHANGE" and not data.preOpAuthorMax then
        data.preOpAuthorMax = peer.SF.LootHelperIdentity.SnapshotPreOpAuthorMax(peer:Profile())
    end
    local log = assert(peer.SF.LootLog.new(eventType, data, opts))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    return log:ToTable()
end

local function WeaponAward(peer, historyId, itemId, equipLoc)
    local history = peer:History(historyId, CARA, itemId, { equipLoc = equipLoc })
    local ok, err, key = peer:Award("Amy-Garona", CARA, history)
    assert(ok, tostring(err))
    return Rows(peer, key)
end

local function WeaponRace(eventType, data, skew)
    local owner, ownerWorld = ArmedPeer("Bravo-Garona")
    owner:CreateProfile("Raid", { "Bravo-Garona", "Aaron-Garona", "Anna-Garona", "Echo-Garona", CARA, "Dane-Garona" },
        { "Aaron-Garona", "Anna-Garona", "Echo-Garona" })
    owner:Profile():getMemberByID(CARA).class = "PALADIN"
    AddRow(owner, "SPEC_CHANGE", { member = CARA, specId = 65, class = "PALADIN", specName = "Holy" })
    local base = ArmedPeer("Base-Garona", owner)
    local aaron, aaronWorld = ArmedPeer("Aaron-Garona", owner)
    local anna, annaWorld = ArmedPeer("Anna-Garona", owner)

    local second = math.floor(ownerWorld.now) + 600
    local rows = {}
    ownerWorld.now = second + skew
    local copy = {}
    for k, v in pairs(data) do copy[k] = v end
    rows.P = AddRow(owner, eventType, copy)
    Insert(aaron, rows.P)
    aaronWorld.now, annaWorld.now = second, second
    rows.S1, rows.OA = WeaponAward(aaron, (second - 1) .. "-1", TWOHAND + 1, "INVTYPE_2HWEAPON")
    rows.S2, rows.OB = WeaponAward(anna, (second - 2) .. "-2", ONEHAND + 2, "INVTYPE_WEAPON")

    -- A follower that receives the late row last, live.
    local function Receiver()
        local peer, world = ArmedPeer("Echo-Garona", base)
        world.now = second + 100
        for _, name in ipairs({ "S1", "OA", "S2", "OB", "P" }) do Insert(peer, rows[name]) end
        local Identity = peer.SF.LootHelperIdentity
        local replay = Identity.Replay
        peer.replays = 0
        Identity.Replay = function(...)
            peer.replays = peer.replays + 1
            return replay(...)
        end
        return peer
    end
    return Receiver, rows, second
end

local function Text(value)
    local out = {}
    Serialize(value, out)
    return table.concat(out)
end

local function SlotView(peer)
    local profile = peer:Profile()
    local slots = profile:GetIdentityBisSlots(CARA)
    local held = {}
    for _, slot in ipairs({ "Weapon", "OffHand" }) do
        held[#held + 1] = slot .. "=" .. tostring(slots[slot].assignmentId)
    end
    return {
        held = table.concat(held, " "),
        slots = Text(slots),
        armor = Text(profile:GetIdentityArmor(CARA)),
        hidden = Text(profile:HiddenLootLogIds()),
    }
end

local function NextAward(peer, second)
    local _, outcome = WeaponAward(peer, (second + 50) .. "-9", SHIELD + 9, "INVTYPE_SHIELD")
    local data = outcome._data
    return data.outcome .. " " .. table.concat(data.assignedSlots, ",")
end

for _, case in ipairs({
    { label = "attendance, writer clock 6s ahead", skew = 6, eventType = "ATTENDANCE_CHANGE",
        data = { member = "Dane-Garona", change = "INCREMENT" } },
    { label = "points, writer clock an hour ahead", skew = 3600, eventType = "POINT_CHANGE",
        data = { member = "Dane-Garona", change = "INCREMENT" } },
    { label = "spec change, equal clocks", skew = 0, eventType = "SPEC_CHANGE",
        data = { member = "Dane-Garona", specId = 72, class = "WARRIOR", specName = "Fury" } },
}) do
    local label = case.label
    local Receiver, rows, second = WeaponRace(case.eventType, case.data, case.skew)
    local expected = "Weapon=" .. rows.OB._id .. " OffHand=nil"

    local replayed = Receiver()
    replayed:Profile():ApplyIdentityProjection({ force = true })
    local truth = SlotView(replayed)
    equal(truth.held, expected, label .. ": a replay gives the weapon slot to the later writer only")

    local reader = Receiver()
    local view = SlotView(reader)
    equal(view.held, expected, label .. ": the gear board shows the replay assignments")
    equal(view.slots, truth.slots, label .. ": slot cells equal a replay")
    equal(view.armor, truth.armor, label .. ": armor equals a replay")
    equal(view.hidden, truth.hidden, label .. ": the listed winners equal a replay")
    check(MatchesReplay(reader), label .. ": awards and assignments equal a replay")
    equal(reader.replays, 1, label .. ": the first read replays once")
    SlotView(reader)
    reader:Profile():GetGearOverrideCompatibleAwards(CARA, "OffHand")
    equal(reader.replays, 1, label .. ": repeated reads do not replay again")

    -- The next award with no read in between: its decision is written to history.
    equal(NextAward(replayed, second), "ASSIGNED OffHand", label .. ": after a replay the shield is assigned")
    local writer = Receiver()
    equal(NextAward(writer, second), "ASSIGNED OffHand", label .. ": the next award decides as after a replay")
    check(MatchesReplay(writer), label .. ": state after the next award equals a replay")
end

local function CountReplays(peer)
    local Identity = peer.SF.LootHelperIdentity
    local replay = Identity.Replay
    peer.replays = 0
    Identity.Replay = function(...)
        peer.replays = peer.replays + 1
        return replay(...)
    end
end

local function ReadThrice(peer)
    for _ = 1, 3 do
        peer:Profile():HiddenLootLogIds()
        peer:Profile():GetIdentityBisSlots(CARA)
        peer:Profile():GetIdentityArmor(CARA)
    end
end

do -- A causal cycle: replay orders it by fallback, and reads must not loop on that.
    local peer = ArmedPeer("Echo-Garona")
    peer:CreateProfile("Raid", { "Echo-Garona", CARA })
    peer:Profile():getMemberByID(CARA).class = "PALADIN"
    local rows = {}
    for i, author in ipairs({ "Yan-Garona", "Zed-Garona" }) do
        local other = i == 1 and "Zed-Garona" or "Yan-Garona"
        rows[i] = assert(peer.SF.LootLog.new("SPEC_CHANGE", { member = CARA, specId = 65, class = "PALADIN",
            specName = "Holy", preOpAuthorMax = { { author = other, counter = 1 } } },
            { profile = peer:Profile(), author = author, counter = 1, skipPermission = true })):ToTable()
    end
    peer:Profile():MergeLogTables(rows)
    check(peer:Profile()._identityProjection.orderFellBack, "cycle: replay fell back")
    CountReplays(peer)
    ReadThrice(peer)
    equal(peer.replays, 0, "cycle: a replayed order is read as it is")
    AddRow(peer, "ATTENDANCE_CHANGE", { member = CARA, change = "INCREMENT" })
    ReadThrice(peer)
    equal(peer.replays, 1, "cycle: one replay after an append, then none")
end

do -- A projection restored from SavedVariables: plain copies of the same rows.
    local Receiver = WeaponRace("ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" }, 0)
    local peer = Receiver()
    local function Plain(value)
        if type(value) ~= "table" then return value end
        local out = {}
        for k, v in pairs(value) do out[k] = Plain(v) end
        return out
    end
    local profile = peer:Profile()
    profile:ApplyIdentityProjection({ force = true })
    AddRow(peer, "ATTENDANCE_CHANGE", { member = CARA, change = "INCREMENT" })
    peer.replays = 0
    local saved = profile._identityProjection
    check(saved.orderValidated == false, "restored: the appended order is not yet marked valid")
    profile._identityProjection = Plain(saved)
    ReadThrice(peer)
    equal(peer.replays, 0, "restored: an order that holds is accepted")
    check(profile._identityProjection.orderValidated, "restored: and marked valid")

    -- The same after a late row someone had seen: the check still finds it.
    Receiver = WeaponRace("ATTENDANCE_CHANGE", { member = "Dane-Garona", change = "INCREMENT" }, 60)
    peer = Receiver()
    profile = peer:Profile()
    profile._identityProjection = Plain(profile._identityProjection)
    ReadThrice(peer)
    equal(peer.replays, 1, "restored: an order that does not hold is replayed once")
end

do -- A replaced row voids the cached order; a row the projection ignores joins it.
    local peer = ArmedPeer("Echo-Garona")
    peer:CreateProfile("Raid", { "Echo-Garona", CARA })
    peer:Profile():ApplyIdentityProjection({ force = true })
    CountReplays(peer)
    local row = AddRow(peer, "SAFEMODE_CHANGE", { enabled = true })
    local profile = peer:Profile()
    equal(#profile._identityProjection.orderedLogs, #profile._lootLogs, "ignored row: kept in the order")
    ReadThrice(peer)
    equal(peer.replays, 0, "ignored row: no replay")
    local changed = {}
    for k, v in pairs(row) do changed[k] = v end
    changed._data = { enabled = false }
    changed._fingerprint = nil
    profile:MergeLogTables({ changed }, { allowReplaceExisting = true })
    equal(profile._identityProjection.orderedLogs, nil, "replaced row: the cached order is void")
    ReadThrice(peer)
    equal(peer.replays, 1, "replaced row: one replay, then none")
end

do -- A 40-row attendance burst, then reads: no replay.
    local _, _, b, r = Produce(2, HEAD, 0, { "Cara-Garona", "Dane-Garona" })
    Insert(b, r[1].source)
    Insert(b, r[1].outcome)
    b.replays = 0
    for i = 1, 40 do
        AddRow(b, "ATTENDANCE_CHANGE", { member = MEMBERS[(i % #MEMBERS) + 1], change = "INCREMENT" },
            { author = COORD, counter = r[1].outcome._counter + i, timestamp = r[2].source._timestamp })
    end
    for _ = 1, 3 do
        b:Profile():HiddenLootLogIds()
        b:Profile():GetIdentityBisSlots(MEMBERS[3])
    end
    equal(b.replays, 0, "40-row burst: no replay on append or read")
    check(MatchesReplay(b), "40-row burst: state equals a replay")
end

finish()
