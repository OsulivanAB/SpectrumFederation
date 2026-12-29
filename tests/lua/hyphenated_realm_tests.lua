-- Player identity on a hyphenated realm. GetRealmName() is "Azjol-Nerub" while
-- UnitFullName(), cross-realm sender names and RCLootCouncil use the
-- normalized "AzjolNerub". Same-realm senders arrive without a realm.
-- Run from the repository root: lua5.1 tests/lua/hyphenated_realm_tests.lua

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local REALM = { realmName = "Azjol-Nerub", normalizedRealm = "AzjolNerub" }
local COORD = "Alpha-AzjolNerub"
local ADMIN = "Bravo-AzjolNerub"
local RAIDER = "Charlie-AzjolNerub"
local ML = "Alpha-AzjolNerub"
-- A roster row saved earlier under the display spelling of the realm.
local WINNER_STORED = "Winner-Azjol-Nerub"
local WINNER_RC = "Winner-AzjolNerub"

local function LoadIntegration(peer)
    local chunk = assert(loadfile("SpectrumFederation_RCLootCouncilIntegration/Integration.lua"))
    local ns = {}
    peer.env.SpectrumFederation = peer.SF
    setfenv(chunk, peer.env)
    chunk("SpectrumFederation_RCLootCouncilIntegration", ns)
    return ns.RCLootCouncilIntegration
end

do -- Comparison only drops the characters Blizzard's normalized form drops.
    local w = H.NewWorld()
    local SF = w:Peer(COORD, REALM).SF
    local same = SF.NameUtil.SamePlayer
    check(same("Alpha-Azjol-Nerub", "Alpha-AzjolNerub"), "compare: both spellings of Azjol-Nerub match")
    check(same("alpha-azjolnerub", "Alpha-Azjol-Nerub"), "compare: case still does not matter")
    check(same("Alpha", "Alpha-AzjolNerub"), "compare: a short same-realm sender matches")
    check(same("Alpha-Area 52", "Alpha-Area52"), "compare: spaces still match")
    check(not same("Alpha-AzjolNerub", "Alpha-Azshara"), "compare: different realms stay different")
    check(not same("Alpha-Quel'Thalas", "Alpha-QuelThalas"), "compare: apostrophes are kept")
    check(not same("Alpha-AzjolNerub", "Alphb-AzjolNerub"), "compare: different names stay different")
    equal(SF.NameUtil.NormalizeNameRealm("Alpha-Azjol-Nerub"), "Alpha-Azjol-Nerub",
        "compare: a saved id is not rewritten")
end

do -- Session sync works when same-realm senders arrive without a realm.
    local w = H.NewWorld({ shortSameRealm = true })
    local a = w:Peer(COORD, REALM)
    local b = w:Peer(ADMIN, REALM)
    local c = w:Peer(RAIDER, REALM)
    a:CreateProfile("Raid", { COORD, ADMIN, RAIDER, WINNER_STORED }, { ADMIN })
    b:ImportFrom(a)
    c:ImportFrom(a)
    a.Sync:Enable(); b.Sync:Enable(); c.Sync:Enable()
    assert(a.Sync:StartSession(a.profileId))
    w:Run(20)
    equal(b.Sync.state.sessionId, a.Sync.state.sessionId, "session: the admin accepts the announcement")
    equal(c.Sync.state.sessionId, a.Sync.state.sessionId, "session: the raider accepts the announcement")
    check(a.Sync:IsSenderAuthorized(a.profileId, "Bravo"), "session: a short admin sender is authorized")
    check(not a.Sync:IsSenderAuthorized(a.profileId, "Charlie"), "session: a short non-admin sender is not")
    check(not a.Sync:IsSenderAuthorized(a.profileId, "Bravo-Azshara"), "session: a same name elsewhere is not")

    local integrationA = LoadIntegration(a)
    local integrationB = LoadIntegration(b)
    a.env.RCLootCouncil = { masterLooter = ML }
    b.env.RCLootCouncil = { masterLooter = ML }
    check(integrationB.SenderIsCurrentMasterLooter("Alpha"), "ml: a short sender is the master looter")
    check(integrationB.SenderIsCurrentMasterLooter("Alpha-Azjol-Nerub"), "ml: the display spelling matches")
    check(not integrationB.SenderIsCurrentMasterLooter("Alpha-Azshara"), "ml: another realm does not")
    check(not integrationB.SenderIsCurrentMasterLooter("Bravo"), "ml: another player does not")

    local history = a:History("1800000100-1", WINNER_RC, 19001, { owner = WINNER_RC })
    -- The master looter client records with its own id; a second admin derives
    -- the awarder from the short AceComm sender.
    local fromLocal = a.SF.LootLog.BuildRCLootCouncilCanonical(a.SF:GetPlayerFullIdentifier(), WINNER_RC, history)
    local fromSender = b.SF.LootLog.BuildRCLootCouncilCanonical("Alpha", WINNER_RC, history)
    local fromDisplay = b.SF.LootLog.BuildRCLootCouncilCanonical("Alpha-Azjol-Nerub", WINNER_STORED, history)
    equal(fromSender.awardKey, fromLocal.awardKey, "key: sender and local paths agree")
    equal(fromDisplay.awardKey, fromLocal.awardKey, "key: both spellings agree")
    equal(fromSender.awarder, COORD, "key: the awarder uses the normalized realm")

    integrationB.HandleHistory("Alpha", WINNER_RC, history, "acecomm")
    integrationA.HandleHistory(a.SF:GetPlayerFullIdentifier(), WINNER_RC, history, "local")
    w:Run(60)
    for label, peer in pairs({ coordinator = a, admin = b, raider = c }) do
        equal(#peer:Rows("RC_LOOT_COUNCIL"), 1, "award: the " .. label .. " holds exactly one row")
    end
    local row = a:Rows("RC_LOOT_COUNCIL")[1]
    equal(row and row:GetEventData().member, WINNER_STORED, "award: recorded against the saved member id")
    equal(a:OutcomeFor(fromLocal.awardKey), "ASSIGNED", "award: the first helm is assigned")
    local outcome = a:Rows("BIS_OUTCOME")[1]
    equal(outcome and outcome:GetEventData().awardMember, WINNER_STORED,
        "award: the outcome occupies the saved member's slots")

    local second = a:History("1800000101-2", WINNER_RC, 19002)
    local secondKey = a.SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER_RC, second).awardKey
    integrationA.HandleHistory(COORD, WINNER_RC, second, "local")
    w:Run(30)
    equal(a:OutcomeFor(secondKey), "OVERFLOW", "award: the next helm is OVERFLOW")

    local ids = {}
    for _, member in ipairs(a:Profile()._members) do ids[member:GetFullIdentifier()] = true end
    check(ids[WINNER_STORED] and not ids[WINNER_RC], "data: the saved member id is unchanged")
    equal(#w.errors, 0, "no Lua errors logged" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

do -- Two rows that already differ only by the hyphen are each found exactly.
    local w = H.NewWorld()
    local a = w:Peer(COORD, REALM)
    local profile = a:CreateProfile("Raid", { COORD, WINNER_STORED })
    local extra = a.SF.Member.new(WINNER_RC, "member", "WARRIOR")
    profile._members[#profile._members + 1] = extra
    equal(profile:getMemberByID(WINNER_STORED):GetFullIdentifier(), WINNER_STORED, "duplicates: display row")
    equal(profile:getMemberByID(WINNER_RC):GetFullIdentifier(), WINNER_RC, "duplicates: normalized row")
end

-- Rows as the previous version saved them on this realm: history ids spelled
-- with the hyphen.
local OLD_AWARDER = "Alpha-Azjol-Nerub"
local function OldKey(prefix, history)
    local item = history.lootWon:match("(item:[%-%d:]+)")
    return table.concat({ prefix, OLD_AWARDER, history.id, WINNER_STORED, item, "" }, "|")
end

local function OldRow(peer, eventType, data, history)
    local SF = peer.SF
    local log = assert(SF.LootLog.new(eventType, data, {
        profile = peer:Profile(), author = OLD_AWARDER,
        timestamp = SF.LootLog.ParseHistoryTimestamp(history.id),
        externalId = data.awardKey, counter = 0, skipPermission = true,
    }))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    return log:GetID()
end

local function OldRC(peer, history)
    local SF = peer.SF
    return OldRow(peer, "RC_LOOT_COUNCIL", SF.LootLog.BuildRCLootCouncilEventData({
        winner = WINNER_STORED, itemLink = history.lootWon, response = history.response,
        rcAwardId = history.id, awardKey = OldKey("RCLootCouncil", history),
        itemString = SF.LootLog.ExtractItemString(history.lootWon),
        responseId = history.responseID, equipLoc = history.equipLoc,
    }), history)
end

local function OldBonus(peer, history)
    local SF = peer.SF
    return OldRow(peer, "BONUS_ROLL", SF.LootLog.BuildBonusRollEventData({
        winner = WINNER_STORED, itemLink = history.lootWon,
        itemString = SF.LootLog.ExtractItemString(history.lootWon),
        rcAwardId = history.id, awardKey = OldKey("BonusRoll", history),
    }), history)
end

-- A login: the saved rows lose their methods and startup rehydrates them.
local function Login(peer)
    local profile = peer:Profile()
    profile._identityProjection = nil
    for _, log in ipairs(profile._lootLogs) do setmetatable(log, nil) end
    peer.SF:RehydrateLootHelperDB()
end

local function Ids(peer, eventType)
    local ids = {}
    for _, row in ipairs(peer:Rows(eventType)) do ids[#ids + 1] = row:GetID() end
    table.sort(ids)
    return table.concat(ids, "\n")
end

local function VisibleBonus(peer)
    local hidden, n = peer:Profile():HiddenLootLogIds(), 0
    for _, row in ipairs(peer:Profile()._lootLogs) do
        local kind = row:GetEventType()
        local bonus = kind == "BONUS_ROLL"
            or (kind == "RC_LOOT_COUNCIL" and row:GetEventData().responseId == "BONUS_ROLL")
        if bonus and not hidden[row:GetID()] then n = n + 1 end
    end
    return n
end

local function UpgradedRaid()
    local w = H.NewWorld()
    local a = w:Peer(COORD, REALM)
    a:CreateProfile("Raid", { COORD, WINNER_STORED })
    local integration = LoadIntegration(a)
    a.env.RCLootCouncil = { masterLooter = ML }
    return w, a, integration
end

local function Replay(w, a, integration, history)
    a.Sync:Enable()
    assert(a.Sync:StartSession(a.profileId))
    w:Run(10)
    integration.HandleHistory(a.SF:GetPlayerFullIdentifier(), WINNER_RC, history, "local")
    w:Run(10)
end

do -- A migrated bonus roll is not migrated or recorded a second time.
    local w, a, integration = UpgradedRaid()
    local history = a:History("1800000100-7", WINNER_RC, 19003, { responseID = "BONUS_ROLL" })
    local rcId = OldRC(a, history)
    local bonusId = OldBonus(a, history)
    Login(a)
    Login(a)
    equal(Ids(a, "BONUS_ROLL"), bonusId, "legacy bonus: the saved replacement is recognized across logins")
    equal(Ids(a, "RC_LOOT_COUNCIL"), rcId, "legacy bonus: the saved RC row keeps its id")
    check(a:Profile():HiddenLootLogIds()[rcId], "legacy bonus: the migrated RC row stays hidden")
    equal(VisibleBonus(a), 1, "legacy bonus: it is listed once")
    Replay(w, a, integration, history)
    Login(a)
    equal(Ids(a, "BONUS_ROLL"), bonusId, "legacy bonus: replayed history adds nothing")
    equal(#a:Rows("RC_LOOT_COUNCIL"), 1, "legacy bonus: no second RC row")
end

do -- Migrating after the upgrade builds the id an older client would build.
    local _, a = UpgradedRaid()
    local history = a:History("1800000101-8", WINNER_RC, 19004, { responseID = "BONUS_ROLL" })
    OldRC(a, history)
    Login(a)
    equal(Ids(a, "BONUS_ROLL"), OldKey("BonusRoll", history), "migration: same id as the older client")
    equal(VisibleBonus(a), 1, "migration: listed once")
end

do -- Both spellings already stored, as after syncing with another client.
    local _, a = UpgradedRaid()
    local history = a:History("1800000102-9", WINNER_RC, 19005)
    history.responseID = "BONUS_ROLL"
    OldBonus(a, history)
    local canonical = a.SF.LootLog.BuildBonusRollCanonical(COORD, WINNER_RC, history)
    local compact = assert(a.SF.LootLog.new("BONUS_ROLL", a.SF.LootLog.BuildBonusRollEventData(canonical), {
        profile = a:Profile(), author = COORD, timestamp = canonical.timestamp,
        externalId = canonical.awardKey, counter = 0, skipPermission = true,
    }))
    assert(a:Profile():AddLootLog(compact, { skipPermission = true, skipBroadcast = true }))
    equal(#a:Rows("BONUS_ROLL"), 2, "two spellings: both rows stay stored")
    equal(VisibleBonus(a), 1, "two spellings: listed once")
end

do -- An ordinary award saved before the upgrade is not recorded again.
    local w, a, integration = UpgradedRaid()
    local history = a:History("1800000103-10", WINNER_RC, 19006)
    local rcId = OldRC(a, history)
    Login(a)
    Replay(w, a, integration, history)
    equal(Ids(a, "RC_LOOT_COUNCIL"), rcId, "legacy award: replayed history adds nothing")
    equal(#a:Rows("BIS_OUTCOME"), 1, "legacy award: the slot is taken once")
    equal(a:OutcomeFor(rcId), "ASSIGNED", "legacy award: by the saved row")
    equal(#w.errors, 0, "legacy award: no Lua errors" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

-- Two updated clients can hold one award under different stored spellings. A
-- dependent record names the writer's spelling and must still apply.
local function CompactRC(peer, history)
    local SF = peer.SF
    local canonical = assert(SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER_RC, history))
    local data = SF.LootLog.BuildRCLootCouncilEventData(canonical)
    data.member = WINNER_STORED
    local log = assert(SF.LootLog.new("RC_LOOT_COUNCIL", data, {
        profile = peer:Profile(), author = COORD, timestamp = canonical.timestamp,
        externalId = canonical.awardKey, counter = 0, skipPermission = true,
    }))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    return log:GetID()
end

local function BisState(peer)
    local profile = peer:Profile()
    local state = profile:ApplyIdentityProjection({ force = true }).bis.state
    local awards, active = 0, 0
    for _, award in pairs(state.awards) do
        if award.kind == "RC" then awards = awards + 1 end
    end
    for _, assignment in pairs(state.assignments) do
        if assignment.active then active = active + 1 end
    end
    local head = profile:GetIdentityBisSlots(WINNER_STORED).Head
    return string.format("%d award(s), %d assignment(s), head %s", awards, active, head.state)
end

local function TwoClients()
    local w = H.NewWorld()
    local a = w:Peer(COORD, REALM)
    local b = w:Peer(ADMIN, REALM)
    a:CreateProfile("Raid", { COORD, ADMIN, WINNER_STORED }, { ADMIN })
    b:ImportFrom(a)
    return w, a, b
end

local ONE = "1 award(s), 1 assignment(s), head "
local assigned

for _, case in ipairs({
    { label = "coordinator has the old spelling", coord = OldRC, other = CompactRC },
    { label = "coordinator has the new spelling", coord = CompactRC, other = OldRC },
}) do
    local label = case.label
    local w, a, b = TwoClients()
    local history = a:History("1800000200-1", WINNER_RC, 19001)
    local coordId = case.coord(a, history)
    local otherId = case.other(b, history)
    a.Sync:Enable(); b.Sync:Enable()
    assert(a.Sync:StartSession(a.profileId))
    w:Run(200)
    equal(a:OutcomeFor(coordId), "ASSIGNED", label .. ": the coordinator assigns it")
    equal(#b:Rows("BIS_OUTCOME"), 1, label .. ": the other client receives the outcome")
    assigned = BisState(a)
    equal(assigned:sub(1, #ONE), ONE, label .. ": one award and one slot")
    equal(BisState(b), assigned, label .. ": the other client applies it")
    equal(Ids(b, "RC_LOOT_COUNCIL"), otherId, label .. ": its stored id is unchanged")
    equal(Ids(a, "RC_LOOT_COUNCIL"), coordId, label .. ": no row is exchanged")
    check(b:Profile():HasSourceConsistentBisOutcome(otherId), label .. ": the award counts as decided")
    local hidden = b:Profile():HiddenLootLogIds()
    check(not hidden[b:Rows("BIS_OUTCOME")[1]:GetID()], label .. ": the outcome stays listed")
    a.online = false
    w:Run(10)
    b.Sync.state.isCoordinator = true
    b.Sync.state.coordinator = b.id
    b:Profile():ReconcileMissingAutomaticBisOutcomes()
    w:Run(30)
    equal(#b:Rows("BIS_OUTCOME"), 1, label .. ": a takeover writes no second outcome")
    equal(#w.errors, 0, label .. ": no Lua errors" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

-- A coordinator's decision, made outside the pair under test.
local function Decided(history, spell)
    local _, source = TwoClients()
    local id = spell(source, history)
    local data = source:Rows("RC_LOOT_COUNCIL")[1]:GetEventData()
    assert(source:Profile():ApplyRCAutoBisOutcome(source:Rows("RC_LOOT_COUNCIL")[1], {
        awardKey = id, winner = data.member, response = data.response,
        responseId = data.responseId, itemLink = data.itemLink, itemString = data.itemString,
    }, { silent = true }))
    return source, source:Rows("BIS_OUTCOME")[1]:ToTable()
end

local function Merge(peer, row)
    peer:Profile():MergeLogTables({ row })
end

do -- A client holding both spellings still counts one award and one slot.
    local _, a, b = TwoClients()
    local history = a:History("1800000201-2", WINNER_RC, 30001)
    OldRC(b, history)
    CompactRC(b, history)
    local source, outcomeOld = Decided(history, OldRC)
    Merge(b, outcomeOld)
    equal(BisState(b):sub(1, #ONE), ONE, "both spellings: one award and one slot")

    -- The other admin's own decision. Another ring filled Ring1 there, so it
    -- chose Ring2: only deduplication keeps this award from a second slot.
    local _, _, other = TwoClients()
    local function Decide(spell, past)
        local id = spell(other, past)
        for _, row in ipairs(other:Rows("RC_LOOT_COUNCIL")) do
            if row:GetID() == id then
                local data = row:GetEventData()
                assert(other:Profile():ApplyRCAutoBisOutcome(row, { awardKey = id, winner = data.member,
                    response = data.response, responseId = data.responseId, itemLink = data.itemLink,
                    itemString = data.itemString }, { silent = true }))
            end
        end
        for _, row in ipairs(other:Rows("BIS_OUTCOME")) do
            if row:GetEventData().awardKey == id then return row:ToTable() end
        end
    end
    Decide(CompactRC, other:History("1800000199-9", WINNER_RC, 30002))
    local second = Decide(CompactRC, history)
    equal(second._data.assignedSlots[1], "Ring2", "both spellings: the second decision names the other slot")
    equal(second._author, ADMIN, "both spellings: and is another writer's")
    Merge(b, second)
    equal(#b:Rows("BIS_OUTCOME"), 2, "both spellings: it is stored beside the first")
    equal(BisState(b):sub(1, #ONE), ONE, "both spellings: a second outcome adds no credit")
    equal(BisState(b), BisState(source), "both spellings: same result as a single-spelling client")
end

do -- The outcome arrives before this client records the award itself.
    local _, a, b = TwoClients()
    local history = a:History("1800000202-3", WINNER_RC, 19001)
    local source, outcome = Decided(history, OldRC)
    b:Profile():ApplyIdentityProjection({ force = true })
    Merge(b, outcome)
    local row = assert(b.SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER_RC, history))
    CompactRC(b, history)
    local live = b:Profile():GetIdentityProjection().bis.state
    local n = 0
    for _, assignment in pairs(live.assignments) do
        if assignment.active then n = n + 1 end
    end
    equal(n, 1, "late source: the waiting outcome applies without a forced rebuild")
    equal(BisState(b), BisState(source), "late source: matches a full replay")
    check(row.awardKey ~= outcome._data.sourceLogId, "late source: the spellings really differ")
end

do -- Both spellings stored, then an appended row: the cached order still holds,
    -- so reads must not replay.
    local _, a, b = TwoClients()
    local history = a:History("1800000209-1", WINNER_RC, 30001)
    OldRC(b, history)
    CompactRC(b, history)
    local _, outcome = Decided(history, OldRC)
    Merge(b, outcome)
    local log = assert(b.SF.LootLog.new("ATTENDANCE_CHANGE", { member = COORD, change = "INCREMENT" },
        { profile = b:Profile(), skipPermission = true, timestamp = 1900000000 }))
    assert(b:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    check(b:Profile()._identityProjection.orderValidated == false, "both spellings: the append has to be checked")
    local Identity = b.SF.LootHelperIdentity
    local replay, replays = Identity.Replay, 0
    Identity.Replay = function(...) replays = replays + 1 return replay(...) end
    for _ = 1, 3 do
        b:Profile():HiddenLootLogIds()
        b:Profile():GetIdentityBisSlots(WINNER_STORED)
    end
    equal(replays, 0, "both spellings: reads after an append do not replay")
end

do -- A gear override written against one spelling applies to the other.
    local _, a, b = TwoClients()
    local history = a:History("1800000203-4", WINNER_RC, 19001)
    local oldId = OldRC(a, history)
    CompactRC(b, history)
    assert(a:Profile():ApplyBisOverride("ASSIGN", {
        viewMember = WINNER_STORED, awardRef = { kind = "RC", id = oldId },
        assignedSlots = { "Head" }, slotBinding = "BOUND",
    }))
    Merge(b, a:Rows("BIS_OVERRIDE")[1]:ToTable())
    local expected = BisState(a)
    equal(expected:sub(1, #ONE), ONE, "override: the writer assigns the slot")
    equal(BisState(b), expected, "override: the other spelling applies it")
end

-- A login reads the profile back from SavedVariables: plain data, without
-- metatables, a shared table written once for each reference.
local function SavedVariables(value, depth)
    if type(value) ~= "table" then return value end
    depth = depth or 0
    assert(depth < 60, "saved data must not cycle")
    local out = {}
    for k, v in pairs(value) do
        if type(v) ~= "function" then
            out[SavedVariables(k, depth + 1)] = SavedVariables(v, depth + 1)
        end
    end
    return out
end

-- A new client state holding that saved profile, brought up by the startup path.
local function LoginFrom(saved, profileId, name, opts)
    local w = H.NewWorld()
    local peer = w:Peer(name or COORD, opts or REALM)
    peer.profileId = profileId
    peer.SF.lootHelperDB.profiles[profileId] = SavedVariables(saved)
    local Identity = peer.SF.LootHelperIdentity
    local replay = Identity.Replay
    peer.replays = 0
    Identity.Replay = function(...)
        peer.replays = peer.replays + 1
        return replay(...)
    end
    peer.SF:RehydrateLootHelperDB()
    peer.startupReplays = peer.replays
    peer.SF:SetActiveProfileById(profileId)
    return peer
end

-- The authoritative history and counters, as text.
local function Authoritative(peer)
    local profile, out = peer:Profile(), {}
    for _, log in ipairs(profile._lootLogs) do
        local data = log:GetEventData()
        out[#out + 1] = table.concat({ log:GetID(), tostring(log:GetAuthor()), tostring(log:GetCounter()),
            tostring(log:GetTimestamp()), tostring(data and data.awardKey), tostring(data and data.sourceLogId),
            tostring(data and data.member) }, "~")
    end
    table.sort(out)
    for author, counter in pairs(profile._authorCounters) do
        out[#out + 1] = author .. "=" .. counter
    end
    table.sort(out)
    return table.concat(out, "\n")
end

-- A profile saved before this change: awards are cached under their stored ids
-- and the cache carries no version. Comparing ids exactly is what that code did.
local function OldSave()
    local _, a = UpgradedRaid()
    local compact = a.SF.LootLog.CompactHistoryId
    a.SF.LootLog.CompactHistoryId = function(id) return id end
    local helm = a:History("1800000300-1", WINNER_RC, 19001)
    local helmId = OldRC(a, helm)
    local row = a:Rows("RC_LOOT_COUNCIL")[1]
    local data = row:GetEventData()
    assert(a:Profile():ApplyRCAutoBisOutcome(row, { awardKey = helmId, winner = WINNER_STORED,
        response = data.response, responseId = data.responseId, itemLink = data.itemLink,
        itemString = data.itemString }, { silent = true }))
    local ring = a:History("1800000301-2", WINNER_RC, 30001)
    local ringId = OldRC(a, ring)
    local result = a:Profile():ApplyIdentityProjection({ force = true })
    assert(result.bis.state.awards["RC:" .. helmId], "cached under the stored id")
    result.version = nil
    a.SF.LootLog.CompactHistoryId = compact
    return a, { helm = helm, ring = ring, helmId = helmId, ringId = ringId }
end

do -- Upgrading a saved profile rebuilds its derived cache once.
    local old, ids = OldSave()
    local history = Authoritative(old)
    local a = LoginFrom(old:Profile(), old.profileId)
    equal(a.startupReplays, 1, "upgrade: the old cache is replayed at login")
    equal(a:Profile()._identityProjection.version, a.SF.LootHelperIdentity.PROJECTION_VERSION, "upgrade: and stamped")
    equal(Authoritative(a), history, "upgrade: rows and counters are unchanged")
    local outcome = a:Rows("BIS_OUTCOME")[1]
    check(not a:Profile():HiddenLootLogIds()[outcome:GetID()], "upgrade: the outcome stays listed")
    local options = a:Profile():GetGearOverrideCompatibleAwards(WINNER_STORED, "Ring1")
    equal(#options, 1, "upgrade: the saved ring is offered")
    local ok, why = a:Profile():PlaceGearOverrideAward(WINNER_STORED, "Ring1", options[1] and options[1].awardRef)
    check(ok, "upgrade: and can be placed (" .. tostring(why) .. ")")
    equal(a:Profile():GetIdentityBisSlots(WINNER_STORED).Ring1.state, "ASSIGNED_OVERRIDE", "upgrade: the slot is filled")

    -- Rows added afterwards apply to the rebuilt cache.
    CompactRC(a, ids.ring)
    local second = a:History("1800000302-3", WINNER_RC, 19002)
    local replaysBefore = a.replays
    CompactRC(a, second)
    equal(a.replays, replaysBefore, "append: a new award appends to the rebuilt cache")
    local live = a:Profile():GetIdentityProjection().bis.state
    local awards = 0
    for _, award in pairs(live.awards) do
        if award.kind == "RC" then awards = awards + 1 end
    end
    equal(awards, 3, "append: the ring is still one award beside the new helm")
    local incremental = BisState(a)
    equal(incremental:sub(1, 12), "3 award(s), ", "append: full replay agrees")

    local before = Authoritative(a)
    local hidden = a:Profile():HiddenLootLogIds()
    local again = LoginFrom(a:Profile(), a.profileId)
    equal(again.startupReplays, 0, "reload: the current cache is reused")
    equal(Authoritative(again), before, "reload: rows and counters are unchanged")
    check(not again:Profile():HiddenLootLogIds()[outcome:GetID()], "reload: the outcome stays listed")
    equal(again:Profile():GetIdentityBisSlots(WINNER_STORED).Ring1.state, "ASSIGNED_OVERRIDE", "reload: the slot stays filled")
    equal(BisState(again), incremental, "reload: same state")
end

-- The append shortcut has to leave the same records a full replay would, not
-- only the same slot counts.
local function Records(projection)
    local out = {}
    for key, award in pairs(projection.bis.state.awards) do
        out[#out + 1] = table.concat({ "award", key, award.id, award.log:GetID(), tostring(award.member),
            tostring(award.autoOutcome) }, " ")
    end
    for id, assignment in pairs(projection.bis.state.assignments) do
        out[#out + 1] = table.concat({ "assignment", id, tostring(assignment.active),
            tostring(assignment.awardRef and assignment.awardRef.id) }, " ")
    end
    for member, slots in pairs(projection.armor) do
        for slot, used in pairs(slots) do
            if used then out[#out + 1] = "armor " .. member .. " " .. slot end
        end
    end
    table.sort(out)
    return table.concat(out, "\n")
end

local function AppendMatchesReplay(peer, message)
    local profile = peer:Profile()
    local live = Records(profile:GetIdentityProjection())
    equal(live, Records(profile:ApplyIdentityProjection({ force = true })), message)
end

local function Stored(peer, eventType, data, author, counter, timestamp)
    local log = assert(peer.SF.LootLog.new(eventType, data, {
        profile = peer:Profile(), author = author, counter = counter, timestamp = timestamp, skipPermission = true,
    }))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    return log
end

-- One award spelled two ways; `at` overrides the shared history timestamp.
local function AliasRow(peer, history, spelling, at)
    local SF = peer.SF
    local canonical = assert(SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER_RC, history))
    local data = SF.LootLog.BuildRCLootCouncilEventData(canonical)
    data.member = WINNER_STORED
    local key, author = canonical.awardKey, COORD
    if spelling == "old" then
        key = key:gsub("AzjolNerub", "Azjol-Nerub")
        author = "Alpha-Azjol-Nerub"
        data.awardKey = key
    end
    local log = assert(SF.LootLog.new("RC_LOOT_COUNCIL", data, {
        profile = peer:Profile(), author = author, timestamp = at or canonical.timestamp,
        externalId = key, counter = 0, skipPermission = true,
    }))
    assert(peer:Profile():AddLootLog(log, { skipPermission = true, skipBroadcast = true }))
    return log:GetID(), canonical.timestamp
end

for _, case in ipairs({
    { label = "same time, old then new", first = "old", second = "new" },
    { label = "same time, new then old", first = "new", second = "old" },
    { label = "earlier alias arrives second", first = "old", second = "new", offsets = { 20, 0 } },
    { label = "later alias arrives second", first = "old", second = "new", offsets = { 0, 20 } },
    { label = "earlier old alias arrives second", first = "new", second = "old", offsets = { 20, 0 } },
}) do
    local _, _, b = TwoClients()
    local history = b:History("1800000210-1", WINNER_RC, 19001)
    b:Profile():ApplyIdentityProjection({ force = true })
    local probe = assert(b.SF.LootLog.BuildRCLootCouncilCanonical(COORD, WINNER_RC, history))
    local offsets = case.offsets or { 0, 0 }
    AliasRow(b, history, case.first, probe.timestamp + offsets[1])
    Stored(b, "ARMOR_CHANGE", { member = ADMIN, slot = "Ring1", action = "USED" }, ADMIN, 1, probe.timestamp + 40)
    AliasRow(b, history, case.second, probe.timestamp + offsets[2])
    AppendMatchesReplay(b, "two aliases, " .. case.label .. ": same records as a replay")
end

do -- A later alias must not stand in for the outcome's own source.
    local _, _, b = TwoClients()
    local history = b:History("1800000211-2", WINNER_RC, 19001)
    local source, outcome = Decided(history, OldRC)
    local at = source:Rows("RC_LOOT_COUNCIL")[1]:GetTimestamp()
    outcome._timestamp = at + 10
    outcome._fingerprint = b.SF.LootLog.ComputeFingerprintFromTable(outcome)
    b:Profile():ApplyIdentityProjection({ force = true })
    AliasRow(b, history, "old", at)
    Stored(b, "ARMOR_CHANGE", { member = WINNER_STORED, slot = "Head", action = "USED" }, ADMIN, 1, at + 20)
    AliasRow(b, history, "new", at + 30)
    local live = assert(b.SF.LootLog.FromTable(outcome, { allowUnknownEventType = true }))
    assert(b:Profile():AddLootLog(live, { skipPermission = true, skipBroadcast = true }))
    AppendMatchesReplay(b, "outcome between aliases: same records as a replay")
end

-- Roster names come without the realm (read back as "Azjol-Nerub") while addon
-- senders arrive as "Name-AzjolNerub".
do
    local w = H.NewWorld()
    w.shortRoster = true
    local a = w:Peer(COORD, REALM)
    local b = w:Peer(ADMIN, REALM)
    local c = w:Peer("Cara-AzjolNerub", REALM)
    a:CreateProfile("Raid", { COORD, ADMIN, "Cara-AzjolNerub", WINNER_STORED }, { ADMIN })
    b:ImportFrom(a)
    a.Sync:Enable(); b.Sync:Enable(); c.Sync:Enable()
    assert(a.Sync:StartSession(a.profileId))
    w:Run(60)
    check(a.Sync:IsRequesterInGroup(b.id), "roster: a full sender matches a short roster name")
    check(a.Sync:IsRequesterInGroup("Cara-AzjolNerub"), "roster: and so does a raider's")
    check(not a.Sync:IsRequesterInGroup("Stranger-AzjolNerub"), "roster: someone outside the group does not")
    check(not a.Sync:IsRequesterInGroup("Bravo-Garona"), "roster: nor the same name on another realm")
    check(not a.Sync:IsSenderAuthorized(a.profileId, "Cara-AzjolNerub"), "roster: membership grants no admin rights")
    local profile = c.SF.lootHelperDB.profiles[a.profileId]
    check(profile ~= nil, "roster: a raider without the profile receives the snapshot")

    b.online = false
    local history = a:History("1800000300-1", WINNER_RC, 19001)
    local ok, _, key = a:Award(COORD, WINNER_STORED, history)
    check(ok, "roster: the award is recorded")
    w:Run(5)
    b.online = true
    check(not b:Has(key), "roster: the offline admin missed it")
    w:Run(200)
    check(b:Has(key), "roster: the admin who missed it catches up")
    equal(#w.errors, 0, "roster: no Lua errors" .. (w.errors[1] and (" " .. w.errors[1]) or ""))
end

finish()
