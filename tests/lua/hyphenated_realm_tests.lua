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

finish()
