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

finish()
