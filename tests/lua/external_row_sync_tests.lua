-- Catch-up of external counter-0 rows (RC_LOOT_COUNCIL, BONUS_ROLL) between
-- peers that already have the profile. Every step goes through production
-- session start, heartbeat, request and bulk handlers.
-- Run from the repository root: lua5.1 tests/lua/external_row_sync_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD = "Alpha-Garona"
local ADMIN = "Bravo-Garona"
local RAIDER = "Charlie-Garona"
local WINNER = "Winner-Garona"
local ML = "Alpha-Garona"
local MEMBERS = { COORD, ADMIN, RAIDER, WINNER }

-- A raid where every peer already holds the profile and a session is running
-- with Alpha as coordinator.
local function Raid(opts)
    opts = opts or {}
    local w = H.NewWorld()
    local a = w:Peer(COORD)
    local b = w:Peer(ADMIN)
    local c = w:Peer(RAIDER)
    a:CreateProfile("Raid", MEMBERS, { ADMIN })
    b:ImportFrom(a)
    c:ImportFrom(a)
    a.Sync:Enable()
    b.Sync:Enable()
    c.Sync:Enable()
    if not opts.noSession then
        assert(a.Sync:StartSession(a.profileId))
        w:Run(20)
    end
    return w, a, b, c
end

local historySeq = 0
local function History(peer, itemId)
    historySeq = historySeq + 1
    local id = tostring(math.floor(peer.world.now)) .. "-" .. historySeq
    return peer:History(id, WINNER, itemId or 19000 + historySeq)
end

local function NoErrors(w, label)
    equal(#w.errors, 0, label .. ": no Lua errors logged" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

local function ExternalCount(peer)
    return #peer:Rows("RC_LOOT_COUNCIL") + #peer:Rows("BONUS_ROLL")
end

do -- A raider who was offline gets the missed award and BiS stays consumed.
    local w, a, b, c = Raid()
    b.online = false
    c.online = false
    local ok, _, first = a:Award(ML, WINNER, History(a, 19001))
    check(ok, "offline: coordinator records the award")
    equal(a:OutcomeFor(first), "ASSIGNED", "offline: first helm is assigned")
    w:Run(5)
    b.online = true
    c.online = true
    w:Run(90)
    check(b:Has(first), "offline: the admin who missed the award receives the row")
    check(c:Has(first), "offline: the raider who missed the award receives the row")
    equal(b:OutcomeFor(first), "ASSIGNED", "offline: the admin holds the matching outcome")
    equal(ExternalCount(b), 1, "offline: no duplicate row")

    -- The recovered history consumes the slot for the next coordinator.
    a.Sync:EndSession()
    w:Run(10)
    assert(b.Sync:StartSession(b.profileId))
    w:Run(20)
    local ok2, _, second = b:Award(ML, WINNER, History(b, 19002))
    check(ok2, "offline: next raid's coordinator records the second helm")
    w:Run(30)
    equal(b:OutcomeFor(second), "OVERFLOW", "offline: second helm is OVERFLOW, not assigned twice")
    equal(a:OutcomeFor(second), "OVERFLOW", "offline: both peers agree")
    NoErrors(w, "offline")
end

do -- The live row is lost but the sequential outcome arrives first.
    local w, a, b = Raid()
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil and peer.id == ADMIN
    end
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(2)
    check(not b:Has(key), "outcome first: the source row is missing")
    equal(b:OutcomeFor(key), "ASSIGNED", "outcome first: the outcome arrived without its source")
    check(b:Profile():HiddenLootLogIds()[b:Rows("BIS_OUTCOME")[1]:GetID()], "outcome first: it is hidden while orphaned")
    w:Run(90)
    check(b:Has(key), "outcome first: catch-up delivers the source")
    check(not b:Profile():HiddenLootLogIds()[b:Rows("BIS_OUTCOME")[1]:GetID()], "outcome first: the outcome is visible again")
    local _, outcomes = b:OutcomeFor(key)
    equal(outcomes, 1, "outcome first: still exactly one outcome")
    NoErrors(w, "outcome first")
end

do -- Bonus rolls use the same path.
    local w, a, _, c = Raid()
    c.online = false
    local ok, _, key = a:BonusRoll(ML, WINNER, History(a, 19003))
    check(ok, "bonus: coordinator records the bonus roll")
    w:Run(5)
    c.online = true
    w:Run(90)
    check(c:Has(key), "bonus: the raider receives the bonus roll")
    equal(#c:Rows("BIS_OUTCOME"), 0, "bonus: no BiS outcome is invented")
    NoErrors(w, "bonus")
end

do -- The coordinator misses an award that another admin recorded.
    local w, a, b, c = Raid()
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and message.from == ADMIN and peer.id == COORD
    end
    local ok, _, key = b:Award(ML, WINNER, History(b, 19001))
    check(ok, "coordinator miss: the follower admin records the award")
    w:Run(2)
    check(not a:Has(key), "coordinator miss: the coordinator does not have it")
    check(c:Has(key), "coordinator miss: the raider saw the live row")
    w.drop = nil
    w:Run(90)
    check(a:Has(key), "coordinator miss: the coordinator pulls the admin's row")
    local outcome, count = a:OutcomeFor(key)
    equal(outcome, "ASSIGNED", "coordinator miss: the coordinator writes the outcome")
    equal(count, 1, "coordinator miss: exactly one outcome")
    local written = a:Rows("BIS_OUTCOME")[1]
    equal(written and written:GetAuthor(), COORD, "coordinator miss: authored by the coordinator only")
    equal(b:OutcomeFor(key), "ASSIGNED", "coordinator miss: the outcome reaches the admin")
    equal(c:OutcomeFor(key), "ASSIGNED", "coordinator miss: and the raider")
    local _, _, second = a:Award(ML, WINNER, History(a, 19002))
    w:Run(30)
    equal(a:OutcomeFor(second), "OVERFLOW", "coordinator miss: the next helm is OVERFLOW")
    NoErrors(w, "coordinator miss")
end

do -- Equal counts, different rows: both sides converge.
    local w, a, b, c = Raid()
    w.drop = function(message)
        return message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil
    end
    local _, _, fromCoord = a:Award(ML, WINNER, History(a, 19001))
    local _, _, fromAdmin = b:Award(ML, WINNER, History(b, 19002))
    w:Run(2)
    equal(ExternalCount(a), 1, "equal counts: coordinator has one row")
    equal(ExternalCount(b), 1, "equal counts: admin has one other row")
    w.drop = nil
    w:Run(120)
    for label, peer in pairs({ coordinator = a, admin = b, raider = c }) do
        check(peer:Has(fromCoord) and peer:Has(fromAdmin), "equal counts: the " .. label .. " holds both rows")
        equal(ExternalCount(peer), 2, "equal counts: the " .. label .. " has no duplicates")
    end
    NoErrors(w, "equal counts")
end

do -- A reload restores the saved session, then the next heartbeat repairs.
    local w, a, _, c = Raid()
    c.online = false
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(5)
    local sessionId = a.Sync.state.sessionId
    c:Reload()
    check(not c.Sync.state.active, "reload: the sync runtime starts empty")
    check(c.Sync:TryRestorePersistedSession("test"), "reload: the saved session is restored")
    equal(c.Sync.state.sessionId, sessionId, "reload: before any heartbeat")
    equal(c.Sync.state.coordinator, a.id, "reload: with its coordinator")
    c.online = true
    w:Run(90)
    check(c:Has(key), "reload: the reloaded raider receives the row")
    NoErrors(w, "reload")
end

do -- With no saved session, the heartbeat alone brings a client back.
    local w, a, _, c = Raid()
    c.online = false
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(5)
    c.Sync:_ResetSessionState("test_rejoin")
    check(not c.Sync:TryRestorePersistedSession("test"), "rejoin: nothing to restore")
    c.online = true
    w:Run(90)
    check(c:Has(key), "rejoin: the row arrives")
    NoErrors(w, "rejoin")
end

do -- A late-join announcement carries the digest and does not erase it.
    local w, a, _, c = Raid()
    a:Award(ML, WINNER, History(a, 19001))
    w:Run(90)
    check(c.Sync.state.externalRowsRemote ~= nil, "late join: the heartbeat digest is known")
    local from = #w.sent
    a.Sync:UpdatePeersFromRoster()
    a.Sync:GetPeer(c.id)._lastSessionAnnounced = nil
    a.Sync:OnGroupRosterUpdate()
    w:Run(5)
    local announced
    for i = from + 1, #w.sent do
        local message = w.sent[i]
        if message.msgType == "SES_REANNOUNCE" and message.target == c.id then announced = message end
    end
    check(announced ~= nil, "late join: announced")
    check(announced and announced.payload.externalRows ~= nil, "late join: with the digest")
    check(c.Sync.state.externalRowsRemote ~= nil, "late join: the known digest is kept")
    NoErrors(w, "late join")
end

do -- A raider joining a later session with an old profile copy.
    local w, a, b, c = Raid({ noSession = true })
    c.online = false
    assert(a.Sync:StartSession(a.profileId))
    w:Run(20)
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(5)
    a.Sync:EndSession()
    w:Run(10)
    assert(b.Sync:StartSession(b.profileId))
    w:Run(20)
    c.online = true
    b.Sync:OnGroupRosterUpdate()
    w:Run(90)
    check(c:Has(key), "late join: an old profile copy receives the earlier raid's row")
    NoErrors(w, "late join")
end

do -- Duplicate and reordered delivery.
    local w, a, _, c = Raid()
    local lostLive
    w.drop = function(message, peer)
        if message.msgType == "NEW_LOG" and message.payload.log._externalId and peer.id == RAIDER then
            lostLive = message
            return true
        end
        return false
    end
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(90)
    check(c:Has(key), "duplicates: repaired")
    local repair
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS" and message.target == RAIDER then repair = message end
    end
    check(repair ~= nil, "duplicates: the repair travelled as EXT_ROWS")
    w.drop = nil
    if repair and lostLive then
        w.queue[#w.queue + 1] = repair
        w.queue[#w.queue + 1] = lostLive
        w:Run(10)
    end
    equal(ExternalCount(c), 1, "duplicates: a replayed response and a late live row add nothing")
    NoErrors(w, "duplicates")
end

do -- A converged raid stays quiet.
    local w, a = Raid()
    a:Award(ML, WINNER, History(a, 19001))
    w:Run(60)
    local before = w:Count("EXT_ROWS_REQ")
    w:Run(900)
    equal(w:Count("EXT_ROWS_REQ") - before, 0, "idle: no repair traffic once peers agree")
    NoErrors(w, "idle")
end

do -- Safe mode skips the transfer and a later heartbeat retries it.
    local w, a, _, c = Raid()
    c.online = false
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(5)
    a.Sync:SetLocalSafeModeEnabled(true, "test")
    c.online = true
    w:Run(120)
    check(not c:Has(key), "safe mode: nothing is transferred while the coordinator is in safe mode")
    a.Sync:SetLocalSafeModeEnabled(false, "test")
    w:Run(700)
    check(c:Has(key), "safe mode: the row arrives after safe mode ends")
    NoErrors(w, "safe mode")
end

do -- A requester in safe mode does not ask until it can receive.
    local w, a, _, c = Raid()
    c.online = false
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(5)
    c.Sync:SetLocalSafeModeEnabled(true, "test")
    c.online = true
    local before = w:Count("EXT_ROWS_REQ", RAIDER)
    w:Run(120)
    equal(w:Count("EXT_ROWS_REQ", RAIDER) - before, 0, "requester safe mode: no request is sent")
    c.Sync:SetLocalSafeModeEnabled(false, "test")
    w:Run(90)
    check(c:Has(key), "requester safe mode: repaired afterwards")
    NoErrors(w, "requester safe mode")
end

do -- Lost responses back off, stay bounded, and are not abandoned.
    local w, a, _, c = Raid()
    w.drop = function(message)
        return (message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil and message.from == COORD)
            or message.msgType == "EXT_ROWS"
    end
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    local before = w:Count("EXT_ROWS_REQ", RAIDER)
    w:Run(3600)
    local sends = w:Count("EXT_ROWS_REQ", RAIDER) - before
    check(sends >= 4, "backoff: retries continue for an hour (" .. sends .. " sends)")
    check(sends <= 30, "backoff: retries are bounded (" .. sends .. " sends in an hour)")
    check(not c:Has(key), "backoff: still missing while responses are lost")
    w.drop = nil
    w:Run(900)
    check(c:Has(key), "backoff: converges once the network recovers")
    NoErrors(w, "backoff")
end

do -- A large gap is paged.
    local w, a, _, c = Raid()
    c.online = false
    for i = 1, 70 do
        a:BonusRoll(ML, WINNER, History(a, 21000 + i))
        w:Run(1)
    end
    c.online = true
    w:Run(200)
    equal(#c:Rows("BONUS_ROLL"), 70, "paging: every missed row arrives")
    local largest, pages = 0, 0
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS" and message.target == RAIDER then
            pages = pages + 1
            if #message.payload.rows > largest then largest = #message.payload.rows end
        end
    end
    check(pages >= 3, "paging: the gap is split over several responses (" .. pages .. ")")
    check(largest <= 25, "paging: a response carries at most 25 rows (" .. largest .. ")")
    NoErrors(w, "paging")
end

do -- A same-id conflict keeps the stored row and does not loop.
    local w, a, _, c = Raid()
    w.drop = function(message, peer)
        return message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil and peer.id == RAIDER
    end
    local history = History(a, 19001)
    local _, _, key = a:Award(ML, WINNER, history)
    local other = {}
    for k, v in pairs(history) do other[k] = v end
    other.response = "Greed"
    local canonical = c.SF.LootLog.BuildRCLootCouncilCanonical(ML, WINNER, other)
    local log = c.SF.LootLog.new("RC_LOOT_COUNCIL", c.SF.LootLog.BuildRCLootCouncilEventData(canonical), {
        author = canonical.awarder, timestamp = canonical.timestamp, externalId = key, counter = 0,
        skipPermission = true,
    })
    assert(c:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    w.drop = nil
    w:Run(600)
    equal(c:Rows("RC_LOOT_COUNCIL")[1]:GetEventData().response, "Greed", "conflict: the stored row is kept")
    equal(w:Count("EXT_ROWS_REQ", RAIDER), 0, "conflict: identical id sets ask for nothing")
    NoErrors(w, "conflict")
end

do -- Only a canonical admin's solicited rows, and only external rows, are stored.
    local w, a, _, c = Raid()
    w.drop = function(message)
        return message.msgType == "EXT_ROWS"
            or (message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil)
    end
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(40)
    local request
    for _, message in ipairs(w.sent) do
        if message.msgType == "EXT_ROWS_REQ" and message.from == RAIDER then request = message end
    end
    check(request ~= nil, "authority: a request is outstanding")
    local row = a:Rows("RC_LOOT_COUNCIL")[1]:ToTable()
    local sequential = a:Rows("BIS_OUTCOME")[1]:ToTable()
    local base = {
        sessionId = a.Sync.state.sessionId,
        profileId = a.profileId,
        rows = { row },
    }
    local function Deliver(from, requestId, rows)
        local payload = { sessionId = base.sessionId, profileId = base.profileId, requestId = requestId, rows = rows }
        c.Sync:OnBulkMessage(from, "EXT_ROWS", payload, "WHISPER")
    end
    Deliver(COORD, "REQ:unsolicited", { row })
    check(not c:Has(key), "authority: an unsolicited response is ignored")
    if request then
        Deliver(WINNER, request.payload.requestId, { row })
        check(not c:Has(key), "authority: a response from a non-admin is ignored")
        local outcomes = #c:Rows("BIS_OUTCOME")
        local forged = {}
        for k, v in pairs(sequential) do forged[k] = v end
        forged._id, forged._counter, forged._author = "Alpha-Garona:900", 900, COORD
        forged._fingerprint = c.SF.LootLog.ComputeFingerprintFromTable(forged)
        local valid, why = c.SF.LootLog.ValidateTable(forged, { allowUnknownEventType = true, profile = c:Profile() })
        check(valid, "authority: the sequential row is itself valid (" .. tostring(why) .. ")")
        Deliver(COORD, request.payload.requestId, { forged })
        equal(#c:Rows("BIS_OUTCOME"), outcomes, "authority: sequential rows cannot ride in EXT_ROWS")
    end
    NoErrors(w, "authority")
end

do -- A coordinator without the capability is never asked.
    local w, a, _, c = Raid()
    w.drop = function(message, peer)
        if message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil then return true end
        -- Model a legacy coordinator: its announcements carry no digest.
        if message.from == COORD then message.payload.externalRows = nil end
        return false
    end
    c.Sync.state.externalRowsRemote = nil
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    local before = w:Count("EXT_ROWS_REQ")
    w:Run(300)
    equal(w:Count("EXT_ROWS_REQ") - before, 0, "legacy: no new message is sent to a legacy coordinator")
    check(not c:Has(key), "legacy: behaviour is unchanged")
    NoErrors(w, "legacy")
end

do -- Manual sync reaches the repair without waiting for the backoff.
    local w, a, _, c = Raid()
    local lose = true
    w.drop = function(message)
        return lose and (message.msgType == "EXT_ROWS"
            or (message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil))
    end
    local _, _, key = a:Award(ML, WINNER, History(a, 19001))
    w:Run(1200)
    lose = false
    local ok, status = c.Sync:RequestManualSync("test")
    check(ok, "manual: sync starts")
    equal(status, "log_sync_requested", "manual: it reports the missing history")
    w:Run(5)
    check(c:Has(key), "manual: the row arrives at once")
    NoErrors(w, "manual")
end

do -- Safe mode: manual sync says it did not start, and claims nothing.
    for _, scope in ipairs({ "local", "session" }) do
        local label = scope .. " safe mode"
        local w, a, _, c = Raid()
        local lose = true
        w.drop = function(message)
            return lose and (message.msgType == "EXT_ROWS"
                or (message.msgType == "NEW_LOG" and message.payload.log._externalId ~= nil))
        end
        local _, _, key = a:Award(ML, WINNER, History(a, 19001))
        w:Run(1200)
        lose = false
        -- The shipped slash handler, so the reported line is the real one.
        local chunk = assert(loadfile("SpectrumFederation/modules/SlashCommands.lua"))
        setfenv(chunk, c.env)
        chunk("SpectrumFederation", c.SF)
        c.SF:RegisterLootHelperSlashCommands()
        local function SlashSync()
            local from = #c.printed
            c.SF.SlashCommands.loot.handler("sync")
            return table.concat(c.printed, "\n", from + 1)
        end
        local function Outstanding()
            local n = 0
            for _, req in pairs(c.Sync.state.requests or {}) do
                if req.kind == "EXT_ROWS_REQ" then n = n + 1 end
            end
            return n
        end
        local function Toggle(enabled)
            if scope == "local" then
                c.Sync:SetLocalSafeModeEnabled(enabled, "test")
            else
                assert(a.Sync:SetSessionSafeModeEnabled(enabled, "test"))
                w:Run(2)
            end
        end

        Toggle(true)
        check(not c.Sync:IsBulkTransferAllowed(), label .. ": the raider cannot receive")
        equal(Outstanding(), 0, label .. ": nothing is outstanding beforehand")
        local before = w:Count("EXT_ROWS_REQ", RAIDER)
        local ok, status = c.Sync:RequestManualSync("test")
        equal(ok, false, label .. ": manual sync does not report success")
        equal(status, "safe_mode", label .. ": it names the reason")
        local said = SlashSync()
        check(said:find("did not start", 1, true) ~= nil and said:find("Safe mode", 1, true) ~= nil,
            label .. ": the slash command says why (" .. said .. ")")
        check(said:find("requested", 1, true) == nil, label .. ": it does not claim a request")
        equal(Outstanding(), 0, label .. ": no request is kept")
        w:Run(5)
        equal(w:Count("EXT_ROWS_REQ", RAIDER) - before, 0, label .. ": nothing is sent")
        check(not c:Has(key), label .. ": the row is still missing")

        Toggle(false)
        ok, status = c.Sync:RequestManualSync("test")
        check(ok, label .. " over: manual sync starts")
        equal(status, "log_sync_requested", label .. " over: it reports the request")
        equal(Outstanding(), 1, label .. " over: the request is registered")
        if scope == "local" then
            -- A request that exists is kept paused, so it is still in progress.
            Toggle(true)
            ok, status = c.Sync:RequestManualSync("test")
            check(ok, label .. " again: a registered pull is not reported as blocked")
            equal(status, "log_sync_in_progress", label .. " again: it is still in progress")
            equal(Outstanding(), 1, label .. " again: the paused request is kept")
            Toggle(false)
        end
        said = SlashSync()
        check(said:find("already in progress", 1, true) ~= nil,
            label .. " over: a second command reports the pull in progress (" .. said .. ")")
        w:Run(5)
        check(c:Has(key), label .. " over: the row arrives")
        said = SlashSync()
        check(said:find("already matches", 1, true) ~= nil,
            label .. " over: then nothing is left to ask for (" .. said .. ")")
        NoErrors(w, label)
    end
end

finish()
