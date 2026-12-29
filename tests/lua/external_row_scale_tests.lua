-- Catch-up with more history than one message can carry: pagination keeps the
-- coordinator's automatic BiS backfill held, and every message stays small
-- enough for the real comm stack to deliver before its request expires.
-- Run from the repository root: lua5.1 tests/lua/external_row_scale_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD = "Alpha-Garona"
local ADMIN = "Bravo-Garona"
local RAIDER = "Charlie-Garona"
local WINNER = "Winner-Garona"
local FILLER = "Filler-Garona"
local MEMBERS = { COORD, ADMIN, RAIDER, WINNER, FILLER }

local function Raid(opts, raider)
    local w = H.NewWorld(opts)
    local a = w:Peer(COORD)
    local b = w:Peer(ADMIN)
    local c = raider and w:Peer(RAIDER) or nil
    a:CreateProfile("Raid", MEMBERS, { ADMIN })
    b:ImportFrom(a)
    if c then c:ImportFrom(a) end
    return w, a, b, c
end

local function StartSession(w, a, ...)
    a.Sync:Enable()
    for i = 1, select("#", ...) do select(i, ...).Sync:Enable() end
    assert(a.Sync:StartSession(a.profileId))
    w:Run(30)
end

-- Historical external rows as wire tables, built by the production builders.
-- Bonus rolls have no automatic outcome, so they only add history.
local function BonusRows(peer, count, from)
    local SF, rows = peer.SF, {}
    for i = from, from + count - 1 do
        local history = peer:History("1700000000-" .. i, FILLER, 19000 + (i % 500))
        history.responseID = "BONUS_ROLL"
        local canonical = assert(SF.LootLog.BuildBonusRollCanonical(COORD, FILLER, history))
        local log = assert(SF.LootLog.new("BONUS_ROLL", SF.LootLog.BuildBonusRollEventData(canonical), {
            profile = peer:Profile(), author = COORD, timestamp = canonical.timestamp,
            externalId = canonical.awardKey, counter = 0, skipPermission = true,
        }))
        rows[#rows + 1] = log:ToTable()
    end
    return rows
end

local function Load(peer, rows)
    peer:Profile():MergeLogTables(rows)
end

local function Count(peer)
    return #peer:Rows("BONUS_ROLL")
end

-- Largest request and response, in encoded payload bytes.
local function Largest(w, msgType)
    local largest, n = 0, 0
    for _, message in ipairs(w.sent) do
        if message.msgType == msgType then
            n = n + 1
            local bytes = math.ceil(#H.Encoding.SerializeCBOR(message.payload) / 3) * 4
            if bytes > largest then largest = bytes end
        end
    end
    return largest, n
end

local function MaxHave(w)
    local most = 0
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" then most = math.max(most, #message.payload.have) end
    end
    return most
end

local function NoErrors(w, label)
    equal(#w.errors, 0, label .. ": no Lua errors logged" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

-- Same hash and bucket rule as the catch-up module, used only to place two
-- awards on known pages.
local function Bucket(id)
    local a = 0
    for i = 1, #id do a = (a * 31 + id:byte(i)) % 2147483647 end
    return (a % 16) + 1
end

local function HistoryInBucket(peer, ts, itemId, wanted)
    for n = 1, 2000 do
        local history = peer:History(ts .. "-" .. n, WINNER, itemId)
        local canonical = peer.SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER, history)
        if Bucket(canonical.awardKey) == wanted then return history end
    end
    error("no history id lands in bucket " .. wanted)
end

-- The coordinator missed every award. The admin recorded them, including two
-- helms for one player where the later one travels on the first page.
local function CoordinatorMiss()
    local w, a, b = Raid()
    StartSession(w, a, b)
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and peer.id == COORD
    end
    local earlyTs, lateTs = math.floor(w.now), math.floor(w.now) + 600
    local early = HistoryInBucket(b, earlyTs, 19001, 16)
    local late = HistoryInBucket(b, lateTs, 19002, 1)
    local _, _, earlyKey = b:Award(COORD, WINNER, early)
    local _, _, lateKey = b:Award(COORD, WINNER, late)
    Load(b, BonusRows(b, 120, 1))
    w:Run(1)
    w.drop = nil
    return w, a, b, earlyKey, lateKey
end

local function PageOf(w, key)
    local page = 0
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS" and message.target == COORD then
            page = page + 1
            for _, row in ipairs(message.payload.rows) do
                if row._id == key then return page end
            end
        end
    end
    return nil
end

do -- The backfill waits for the whole pull, not for one page.
    local w, a, b, earlyKey, lateKey = CoordinatorMiss()
    w:Run(1200)
    local latePage, earlyPage = PageOf(w, lateKey), PageOf(w, earlyKey)
    check(latePage and earlyPage and latePage < earlyPage, "paging: the later award really arrives on an earlier page")
    equal(Count(a), 120, "paging: the coordinator recovers every row")
    equal(a:OutcomeFor(earlyKey), "ASSIGNED", "paging: the earlier award takes the slot")
    equal(a:OutcomeFor(lateKey), "OVERFLOW", "paging: the later award is OVERFLOW")
    equal(b:OutcomeFor(earlyKey), "ASSIGNED", "paging: the admin agrees")
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "paging: the hold is released")
    NoErrors(w, "paging")
end

local function RunUntil(w, done)
    for _ = 1, 1200 do
        w:Run(1)
        if done() then return end
    end
    error("the pages did not arrive")
end

local function RunUntilFirstPage(w, a)
    RunUntil(w, function() return Count(a) > 0 end)
end

do -- A live award during the pull also waits, then keeps history order.
    local w, a, b, earlyKey = CoordinatorMiss()
    RunUntilFirstPage(w, a)
    local history = a:History(tostring(math.floor(w.now) + 900) .. "-live", WINNER, 19003)
    local _, _, liveKey = a:Award(COORD, WINNER, history)
    equal(a:OutcomeFor(liveKey), nil, "live: the outcome is deferred while history is incomplete")
    w:Run(1200)
    equal(a:OutcomeFor(earlyKey), "ASSIGNED", "live: the recovered earlier award is assigned")
    equal(a:OutcomeFor(liveKey), "OVERFLOW", "live: the live award follows it")
    NoErrors(w, "live")
end

do -- The source disappears mid-pull: the hold is released, not leaked.
    local w, a, b, _, lateKey = CoordinatorMiss()
    RunUntil(w, function() return a:Has(lateKey) end)
    check(a.Sync:_AutomaticBisBackfillBlocked(), "offline source: held between pages")
    equal(a:OutcomeFor(lateKey), nil, "offline source: not yet decided")
    b.online = false
    w:Run(600)
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "offline source: the failed pull releases the hold")
    check(a:OutcomeFor(lateKey) ~= nil, "offline source: the deferred backfill runs on what arrived")
    NoErrors(w, "offline source")
end

do -- Safe mode pauses the pull without releasing the hold.
    local w, a, b, earlyKey, lateKey = CoordinatorMiss()
    RunUntilFirstPage(w, a)
    a.Sync:SetLocalSafeModeEnabled(true, "test")
    w:Run(400)
    check(a.Sync:_AutomaticBisBackfillBlocked(), "safe mode: still held while paused")
    equal(a:OutcomeFor(lateKey), nil, "safe mode: nothing was decided on partial history")
    a.Sync:SetLocalSafeModeEnabled(false, "test")
    w:Run(1200)
    equal(a:OutcomeFor(earlyKey), "ASSIGNED", "safe mode: the pull resumes and completes")
    equal(a:OutcomeFor(lateKey), "OVERFLOW", "safe mode: order is preserved")
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "safe mode: released")
    NoErrors(w, "safe mode")
end

do -- Ending the session cancels the pull and its hold.
    local w, a = CoordinatorMiss()
    RunUntilFirstPage(w, a)
    a.Sync:EndSession()
    w:Run(10)
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "session end: released")
    local before = w:Count("EXT_ROWS_REQ")
    w:Run(600)
    equal(w:Count("EXT_ROWS_REQ"), before, "session end: nothing further is requested")
end

do -- Real comm stack: a raid's worth of history and a few missed rows.
    local w, a, b, c = Raid({ realTransport = true }, true)
    b.online = false
    local shared = BonusRows(a, 600, 1)
    Load(a, shared)
    Load(c, shared)
    Load(a, BonusRows(a, 30, 1001))
    StartSession(w, a, c)
    w:Run(900)
    equal(Count(c), 630, "transport: the raider converges")
    local requestBytes = Largest(w, "EXT_ROWS_REQ")
    local responseBytes, pages = Largest(w, "EXT_ROWS")
    check(requestBytes > 0 and requestBytes <= 2048, "transport: requests stay bounded (" .. requestBytes .. " bytes)")
    check(responseBytes <= 4096, "transport: responses stay bounded (" .. responseBytes .. " bytes)")
    check(pages < 80, "transport: the pull finishes in a bounded number of pages (" .. pages .. ")")
    local before = w:Count("EXT_ROWS_REQ")
    w:Run(600)
    equal(w:Count("EXT_ROWS_REQ"), before, "transport: idle once converged")
    NoErrors(w, "transport")
end

do -- Real comm stack, reverse direction: the coordinator recovers from an admin.
    local w, a, b = Raid({ realTransport = true })
    local shared = BonusRows(a, 2000, 1)
    Load(a, shared)
    Load(b, shared)
    Load(b, BonusRows(b, 3, 5001))
    StartSession(w, a, b)
    w:Run(900)
    equal(Count(a), 2003, "large: the coordinator recovers the admin's rows")
    check(Largest(w, "EXT_ROWS_REQ") <= 2048, "large: requests stay bounded")
    check(Largest(w, "EXT_ROWS") <= 4096, "large: responses stay bounded")
    NoErrors(w, "large")
end

-- Safe mode starts while a catch-up message is still in the send queue.
for _, case in ipairs({
    { label = "queued request", msgType = "EXT_ROWS_REQ", sender = 1 },
    { label = "queued response", msgType = "EXT_ROWS", sender = 2 },
}) do
    local w, a, b = Raid({ realTransport = true })
    local peers = { a, b }
    local shared = BonusRows(a, 200, 1)
    Load(a, shared)
    Load(b, shared)
    Load(b, BonusRows(b, 3, 5001))
    local comm = peers[case.sender].SF.LootHelperComm
    local send, handoff = comm.Send, comm.SendCommMessage
    local stopped, envelope, leaked = false, nil, 0
    comm.Send = function(self, kind, msgType, ...)
        local result = send(self, kind, msgType, ...)
        if msgType == case.msgType and not stopped then
            stopped = true
            local q = self.state.byKey
            for _, items in pairs(q) do
                for _, item in ipairs(items) do envelope = item.msg end
            end
            for _, peer in ipairs(peers) do peer.Sync:SetLocalSafeModeEnabled(true, "test") end
        end
        return result
    end
    comm.SendCommMessage = function(self, prefix, text, ...)
        if stopped and envelope and text == envelope and peers[case.sender].Sync:IsSafeModeEnabled() then
            leaked = leaked + 1
        end
        return handoff(self, prefix, text, ...)
    end
    StartSession(w, a, b)
    w:Run(120)
    check(stopped and envelope ~= nil, case.label .. ": it was queued when safe mode started")
    equal(leaked, 0, case.label .. ": it does not leave in safe mode")
    equal(Count(a), 200, case.label .. ": nothing was transferred")
    for _, peer in ipairs(peers) do peer.Sync:SetLocalSafeModeEnabled(false, "test") end
    w:Run(600)
    equal(Count(a), 203, case.label .. ": the exchange resumes and completes")
    check(not a.Sync:_AutomaticBisBackfillBlocked(), case.label .. ": no hold is left")
    NoErrors(w, case.label)
end

-- Each request id the peer sent, and how often.
local function Retries(w, from)
    local seen, retries = {}, 0
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" and message.from == from then
            local id = message.payload.requestId
            if seen[id] then retries = retries + 1 end
            seen[id] = true
        end
    end
    return retries
end

do -- Real comm stack: the request waits behind other traffic for longer than
   -- the exchange timeout, and the deadline starts when it leaves.
    local w, a, b, c = Raid({ realTransport = true }, true)
    b.online = false
    Load(a, BonusRows(a, 10, 1))
    a.Sync:Enable(); c.Sync:Enable()
    local send = c.SF.LootHelperComm.Send
    local filled, queuedAt, sentAt
    c.SF.LootHelperComm.Send = function(self, kind, msgType, payload, distribution, target, prio, opts)
        if msgType == "EXT_ROWS_REQ" and not filled then
            filled, queuedAt = true, w.now
            send(self, "BULK", "TEST_FILLER", { data = string.rep("x", 9000) }, "WHISPER", COORD, "BULK")
            opts = opts or {}
            local callback = opts.callback
            opts.callback = function(arg, sent, total, didSend)
                if sent >= total then sentAt = w.now end
                if callback then return callback(arg, sent, total, didSend) end
            end
        end
        return send(self, kind, msgType, payload, distribution, target, prio, opts)
    end
    assert(a.Sync:StartSession(a.profileId))
    w:Run(400)
    equal(Count(c), 10, "congested: the raider converges")
    check(sentAt and sentAt - queuedAt > 30, "congested: the request really left after the timeout")
    equal(Retries(w, RAIDER), 0, "congested: nothing is sent twice")
    NoErrors(w, "congested")
end

do -- Real comm stack: several raiders catch up at once.
    local w = H.NewWorld({ realTransport = true })
    local names = { COORD, "R1-Garona", "R2-Garona", "R3-Garona", "R4-Garona", "R5-Garona" }
    local peers = {}
    for i, name in ipairs(names) do peers[i] = w:Peer(name) end
    local a = peers[1]
    a:CreateProfile("Raid", names, {})
    for i = 2, #peers do peers[i]:ImportFrom(a) end
    Load(a, BonusRows(a, 20, 1))
    StartSession(w, a, unpack(peers, 2))
    w:Run(1200)
    for i = 2, #peers do
        equal(Count(peers[i]), 20, "raid: " .. names[i] .. " converges")
    end
    local before = w:Count("EXT_ROWS_REQ")
    w:Run(600)
    equal(w:Count("EXT_ROWS_REQ"), before, "raid: idle once converged")
    NoErrors(w, "raid")
end

do -- More held rows than the receiver accepts in one inventory.
    local w, a, _, c = Raid({}, true)
    local shared = BonusRows(a, 21000, 1)
    Load(a, shared)
    Load(c, shared)
    Load(a, BonusRows(a, 40, 30001))
    StartSession(w, a, c)
    w:Run(3600)
    equal(Count(c), 21040, "oversize: the raider converges")
    check(MaxHave(w) <= 200, "oversize: no inventory exceeds the accepted size (" .. MaxHave(w) .. " values)")
    NoErrors(w, "oversize")
end

local function RowsInBucket(peer, wanted, count, from)
    local out = {}
    for _, row in ipairs(BonusRows(peer, count * 24, from)) do
        if Bucket(row._id) == wanted then
            out[#out + 1] = row
            if #out == count then return out end
        end
    end
    error("not enough ids in bucket " .. wanted)
end

local function CoordinatorRequests(w)
    local n = 0
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" and message.from == COORD then n = n + 1 end
    end
    return n
end

-- Both hold `shared` rows in bucket 1. Only the admin holds two helms for one
-- player: the later in bucket 1, the earlier in bucket 16. The admin's own
-- catch-up therefore lists the earlier one on a later request than the first.
local function AdminHoldsBoth(shared, coordOnly)
    local w, a, b = Raid()
    StartSession(w, a, b)
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and peer.id == COORD
    end
    local earlyTs, lateTs = math.floor(w.now), math.floor(w.now) + 600
    local early = HistoryInBucket(b, earlyTs, 19001, 16)
    local late = HistoryInBucket(b, lateTs, 19002, 1)
    local _, _, earlyKey = b:Award(COORD, WINNER, early)
    local _, _, lateKey = b:Award(COORD, WINNER, late)
    local rows = RowsInBucket(a, 1, shared, 1)
    Load(a, rows)
    Load(b, rows)
    if coordOnly then Load(a, BonusRows(a, coordOnly, 90001)) end
    w:Run(1)
    w.drop = nil
    return w, a, b, earlyKey, lateKey
end

-- Runs to completion, checking every second that the later award is never
-- decided while the earlier one is still missing.
local function Watch(w, a, earlyKey, lateKey, seconds)
    local early
    for _ = 1, seconds do
        w:Run(1)
        if not a:Has(earlyKey) and a:OutcomeFor(lateKey) then early = true end
    end
    return not early
end

for _, shared in ipairs({ 99, 350 }) do
    local label = "known exchange (" .. shared .. " shared)"
    local w, a, b, earlyKey, lateKey = AdminHoldsBoth(shared)
    check(Watch(w, a, earlyKey, lateKey, 1200), label .. ": nothing is decided before the earlier award arrives")
    local listedLater = false
    local first
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" and message.from == ADMIN then
            first = first or message
        end
    end
    local hash = 0
    for i = 1, #earlyKey do hash = (hash * 31 + earlyKey:byte(i)) % 2147483647 end
    for i = 1, #first.payload.have, 2 do
        if first.payload.have[i] == hash then listedLater = true end
    end
    check(not listedLater, label .. ": the admin's first request does not list the earlier award")
    equal(a:OutcomeFor(earlyKey), "ASSIGNED", label .. ": the earlier award takes the slot")
    equal(a:OutcomeFor(lateKey), "OVERFLOW", label .. ": the later award is OVERFLOW")
    check(not a.Sync:_AutomaticBisBackfillBlocked(), label .. ": released")
    NoErrors(w, label)
end

do -- An admin that is only behind is checked once, then the exchange is quiet.
    local w, a, b = Raid()
    local shared = BonusRows(a, 100, 1)
    Load(a, shared)
    Load(b, shared)
    Load(a, BonusRows(a, 200, 1001))
    StartSession(w, a, b)
    w:Run(900)
    equal(Count(b), 300, "behind: the admin converges")
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "behind: released")
    local before = CoordinatorRequests(w)
    check(before > 0 and before <= 6, "behind: one bounded check of the admin's rows (" .. before .. ")")
    w:Run(900)
    equal(CoordinatorRequests(w), before, "behind: nothing further once converged")
    NoErrors(w, "behind")
end

do -- A repeated digest that was already checked does not hold again.
    local w, a, b, earlyKey, lateKey = AdminHoldsBoth(99)
    w:Run(1200)
    local asked = w:Count("EXT_ROWS_REQ")
    local offer
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" and message.from == ADMIN then offer = offer or message.payload end
    end
    offer = H.Copy(offer)
    offer.requestId = offer.requestId .. "-again"
    a.Sync:HandleExternalRowsRequest(ADMIN, offer)
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "repeat: no new hold")
    w:Run(30)
    equal(CoordinatorRequests(w) > 0 and w:Count("EXT_ROWS_REQ"), asked, "repeat: nothing is asked again")
end

do -- A raider's digest creates no obligation.
    local w, a, _, c = Raid({}, true)
    StartSession(w, a, c)
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and peer.id == COORD
    end
    Load(c, BonusRows(c, 5, 1))
    local offer = {
        sessionId = a.Sync.state.sessionId, profileId = a.profileId, requestId = "raider-1",
        buckets = { 1 }, have = {},
    }
    c.Sync:_AttachExternalRowDigest(offer, c.profileId)
    a.Sync:HandleExternalRowsRequest(RAIDER, offer)
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "raider: no hold")
    w:Run(60)
    equal(CoordinatorRequests(w), 0, "raider: the coordinator asks for nothing")
end

do -- The admin leaves right after advertising: released, not held for good.
    local w, a, b, _, lateKey = AdminHoldsBoth(350)
    for _ = 1, 600 do
        w:Run(1)
        if a.Sync:_AutomaticBisBackfillBlocked() then break end
    end
    check(a.Sync:_AutomaticBisBackfillBlocked(), "gone: held once advertised")
    b.online = false
    w:Run(600)
    check(not a.Sync:_AutomaticBisBackfillBlocked(), "gone: released")
    NoErrors(w, "gone")
end

finish()
