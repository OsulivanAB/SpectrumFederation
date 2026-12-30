-- Stage 2 (#516): derived loot state is computed in bounded background slices
-- and published whole. Production modules, production writers.
--
-- Every comparison is against a full replay of the same stored rows.

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local OWNER = "Owner-Garona"
local MEMBERS = { OWNER, "Alpha-Garona", "Bravo-Garona", "Charlie-Garona", "Delta-Garona", "Echo-Garona" }

-- A millisecond clock that moves every time it is read, so a job pauses often.
local function FakeClock(peer, stepMs)
    local now = 0
    peer.env.debugprofilestop = function()
        now = now + stepMs
        return now
    end
end

local function NoClock(peer)
    peer.env.debugprofilestop = nil
end

local function NewPeer()
    local world = H.NewWorld()
    local peer = world:Peer(OWNER)
    local profile = peer:CreateProfile("Derivation", MEMBERS)
    world:Run(1)
    return world, peer, profile
end

-- Fire the next-frame timers that are due now, and only those.
local function Frame(world)
    local due = {}
    for i = #world.timers, 1, -1 do
        local timer = world.timers[i]
        if not timer.cancelled and not timer.interval and timer.at <= world.now then
            table.insert(due, 1, timer)
            table.remove(world.timers, i)
        end
    end
    for _, timer in ipairs(due) do
        timer.fn()
    end
    return #due
end

local function Settle(world, peer)
    local frames = 0
    while not peer.SF.LootJobs.IsIdle() do
        frames = frames + 1
        assert(frames < 100000, "job lane does not drain")
        Frame(world)
    end
    return frames
end

local function SortedKeys(map)
    local keys = {}
    for key in pairs(map or {}) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

local function Describe(SF, result, ids)
    local lines = {}
    local slotNames = SF.LootHelperBis.SLOTS
    local bis = result.bis or {}
    for _, id in ipairs(ids) do
        local armor = {}
        for _, slot in ipairs(SortedKeys(result.armor[id])) do
            if result.armor[id][slot] then armor[#armor + 1] = slot end
        end
        local slots = {}
        for _, slot in ipairs(slotNames) do
            local cell = bis.slotsByMember and bis.slotsByMember[id] and bis.slotsByMember[id][slot]
            if cell and cell.state ~= "AVAILABLE" then
                slots[#slots + 1] = slot .. "=" .. tostring(cell.state) .. ":" .. tostring(cell.assignmentId)
            end
        end
        local pool = {}
        for _, award in ipairs(bis.poolByMember and bis.poolByMember[id] or {}) do
            pool[#pool + 1] = tostring(award.id)
        end
        local presence = result.raidPresence or {}
        lines[#lines + 1] = string.format("%s p=%s a=%s armor=%s slots=%s pool=%s spec=%s seen=%s/%s link=%s",
            id, tostring(result.points[id] or 0), tostring(math.max(0, result.attendance[id] or 0)),
            table.concat(armor, ","), table.concat(slots, ","), table.concat(pool, ","),
            tostring(result.specs and result.specs[id]),
            tostring((presence.present or {})[id] or 0), tostring((presence.eligible or {})[id] or 0),
            table.concat(result.identityOf[id] or { id }, "+"))
    end
    local winners = bis.state and bis.state.outcomeWinner or {}
    for _, key in ipairs(SortedKeys(winners)) do
        lines[#lines + 1] = "winner " .. key .. "=" .. tostring(winners[key])
    end
    return table.concat(lines, "\n")
end

local function Reference(peer)
    local SF = peer.SF
    local profile = peer:Profile()
    local rows = {}
    for i, row in ipairs(profile._lootLogs) do rows[i] = row end
    return SF.LootHelperIdentity.Replay(rows, {
        owner = profile._owner,
        legacyAdmins = profile._legacyCanonicalAdmins,
        members = profile._members,
    })
end

local function Ids(profile)
    local ids = {}
    for _, member in ipairs(profile._members) do
        ids[#ids + 1] = member:GetFullIdentifier()
    end
    table.sort(ids)
    return ids
end

local function FirstDifference(a, b)
    local left, right = {}, {}
    for line in (a .. "\n"):gmatch("(.-)\n") do left[#left + 1] = line end
    for line in (b .. "\n"):gmatch("(.-)\n") do right[#right + 1] = line end
    for i = 1, math.max(#left, #right) do
        if left[i] ~= right[i] then
            return "\n  view:      " .. tostring(left[i]) .. "\n  reference: " .. tostring(right[i])
        end
    end
    return ""
end

local function CheckMatchesReference(peer, message)
    local SF = peer.SF
    local profile = peer:Profile()
    local projection = profile._identityProjection
    if not projection then
        check(false, message .. " (no view)")
        return
    end
    local ids = Ids(profile)
    local view = Describe(SF, projection, ids)
    local reference = Describe(SF, Reference(peer), ids)
    check(view == reference, message .. (view == reference and "" or FirstDifference(view, reference)))
    local drift
    for _, member in ipairs(profile._members) do
        local id = member:GetFullIdentifier()
        if member.pointBalance ~= (projection.points[id] or 0)
            or member.attendanceBalance ~= math.max(0, projection.attendance[id] or 0)
        then
            drift = id
        end
    end
    check(drift == nil, message .. ": roster totals follow the view" .. (drift and (" (" .. drift .. ")") or ""))
end

-- Writers --------------------------------------------------------------------

local function AddRow(peer, eventType, data, at)
    local SF = peer.SF
    local row = assert(SF.LootLog.new(SF.LootLogEventTypes[eventType], data, {
        profile = peer:Profile(), author = OWNER, skipPermission = true, timestamp = at,
    }), "row " .. eventType)
    return peer:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true })
end

local function Points(peer, member, up, at)
    local SF = peer.SF
    return AddRow(peer, "POINT_CHANGE", {
        member = member,
        change = up and SF.LootLogPointChangeTypes.INCREMENT or SF.LootLogPointChangeTypes.DECREMENT,
        amount = 1,
    }, at)
end

local function Attendance(peer, member, up, at)
    local SF = peer.SF
    return AddRow(peer, "ATTENDANCE_CHANGE", {
        member = member,
        change = up and SF.LootLogPointChangeTypes.INCREMENT or SF.LootLogPointChangeTypes.DECREMENT,
        amount = 1,
    }, at)
end

local awardSerial = 0
local function Award(world, peer, winner, itemId)
    awardSerial = awardSerial + 1
    world.now = world.now + 1
    local history = peer:History(string.format("%d-%d", math.floor(world.now), awardSerial), winner, itemId)
    return peer:Award(OWNER, winner, history)
end

local ITEMS = { 1001, 30001, 40001, 30002, 40002 }

local function RandomOperation(world, peer, random, manualAwards)
    local profile = peer:Profile()
    local member = MEMBERS[random(#MEMBERS)]
    local other = MEMBERS[random(#MEMBERS)]
    local kind = random(13)
    local past = random(4) == 1 and (math.floor(world.now) - random(200)) or nil
    world.now = world.now + 1
    if kind == 1 then
        Points(peer, member, random(2) == 1, past)
    elseif kind == 2 then
        Attendance(peer, member, random(2) == 1, past)
    elseif kind == 3 or kind == 4 then
        Award(world, peer, member, ITEMS[random(#ITEMS)] + random(50) * 3)
    elseif kind == 5 then
        profile:AddManualAward(member, "item:" .. tostring(ITEMS[random(#ITEMS)] + random(50)), {
            skipPermission = true, skipBroadcast = true })
        local row = profile._lootLogs[#profile._lootLogs]
        manualAwards[#manualAwards + 1] = row:GetID()
    elseif kind == 6 and #manualAwards > 0 then
        profile:ReverseManualAward(table.remove(manualAwards, random(#manualAwards)), {
            skipPermission = true, skipBroadcast = true })
    elseif kind == 7 then
        local target = profile:getMemberByID(member)
        local slots = { "Head", "Chest", "Ring1", "Trinket1", "Pants" }
        if target then
            target:ToggleEquipment(slots[random(#slots)], { profile = profile })
        end
    elseif kind == 8 then
        profile:RecordRaidCheckPresence({
            opportunityId = "raid-" .. random(6),
            presentMembers = { member, other },
            eligibleMembers = { member, other, OWNER },
            preparedMembers = { member },
            skipPermission = true, skipBroadcast = true,
        })
    elseif kind == 9 and member ~= other and member ~= OWNER and other ~= OWNER then
        profile:LinkCharacters(member, other)
    elseif kind == 10 and member ~= OWNER then
        profile:UnlinkCharacter(member)
    elseif kind == 11 then
        profile:SetMemberSpec(member, 71 + random(2))
    elseif kind == 12 then
        local slots = profile:GetIdentityBisSlots(member) or {}
        for _, slot in ipairs(SortedKeys(slots)) do
            if slots[slot].assignmentId then
                profile:ApplyBisOverride(peer.SF.LootLogBisOverrideActions.CLEAR, {
                    viewMember = member, targetAssignmentId = slots[slot].assignmentId })
                break
            end
        end
    else
        Points(peer, member, true, past)
    end
end

local function Random(seed)
    local state = seed
    return function(n)
        state = (state * 1103515245 + 12345) % 2147483648
        return (math.floor(state / 65536) % n) + 1
    end
end

-- 1. Applied without slicing: each writer leaves the view equal to replay.
do
    local world, peer = NewPeer()
    NoClock(peer)
    local random, manual = Random(7), {}
    for i = 1, 140 do
        RandomOperation(world, peer, random, manual)
        world:Run(1)
        if i % 20 == 0 then
            CheckMatchesReference(peer, "unsliced operations " .. i)
        end
    end
    equal(peer.SF.LootDerivation.IsStale(peer:Profile()), false, "unsliced writers leave nothing updating")
    equal(#world.errors, 0, "unsliced writers raise no errors: " .. tostring(world.errors[1]))
end

-- 2. The same with every job paused often, and writes landing between frames.
for _, seed in ipairs({ 3, 11, 23 }) do
    local world, peer = NewPeer()
    FakeClock(peer, 0.4)
    local random, manual = Random(seed), {}
    local paused = 0
    for _ = 1, 200 do
        RandomOperation(world, peer, random, manual)
        for _ = 1, random(4) - 1 do
            Frame(world)
        end
        if not peer.SF.LootJobs.IsIdle() then
            paused = paused + 1
        end
    end
    Settle(world, peer)
    world:Run(2)
    Settle(world, peer)
    check(paused > 20, "seed " .. seed .. ": writes landed while a job was paused (" .. paused .. ")")
    equal(peer.SF.LootDerivation.IsStale(peer:Profile()), false, "seed " .. seed .. ": nothing left updating")
    CheckMatchesReference(peer, "seed " .. seed .. " interleaved")
    equal(#world.errors, 0, "seed " .. seed .. ": no errors: " .. tostring(world.errors[1]))
end

-- 3. A large profile arrives for the first time, and a large catch-up later.
--    Both merge over frames while the owner keeps recording.
do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer("Alpha-Garona")
    a:CreateProfile("Intake", MEMBERS, { "Alpha-Garona" })
    for i = 1, 420 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], true)
    end
    for i = 1, 12 do
        Award(world, a, MEMBERS[i % #MEMBERS + 1], 1001 + i)
    end
    FakeClock(b, 0.4)

    local sliced = 0
    local originalImport = b.Sync.ImportProfileInSlices
    b.Sync.ImportProfileInSlices = function(...)
        sliced = sliced + 1
        return originalImport(...)
    end
    local releaseFrames, releaseCount, frames = {}, 0, 0
    local originalHandle = b.Sync.HandleNewLog
    b.Sync.HandleNewLog = function(...)
        if b.SF.LootJobs.InJob() then
            releaseCount = releaseCount + 1
            releaseFrames[frames] = true
            for _ = 1, 10 do b.env.debugprofilestop() end -- an expensive row
        end
        return originalHandle(...)
    end
    assert(a.Sync:StartSession(a.profileId))
    b.profileId = a.profileId
    local sawImporting, partial, liveWhileImporting = false, false, 0
    local heldKey
    while frames < 20000 do
        frames = frames + 1
        -- One frame at a time, so work lands between slices.
        world:Deliver()
        world.now = world.now + 0.02
        Frame(world)
        world:Deliver()
        if b.Sync:IsProfileImporting(a.profileId) then
            sawImporting = true
            partial = partial or (b:Profile() ~= nil and #b:Profile()._lootLogs < 420)
            if liveWhileImporting < 3 then
                liveWhileImporting = liveWhileImporting + 1
                world.now = world.now + 1
                Points(a, "Bravo-Garona", true)
                a.Sync:BroadcastNewLog(a.profileId, a:Profile()._lootLogs[#a:Profile()._lootLogs])
                local history = b:History(math.floor(world.now) .. "-900" .. liveWhileImporting,
                    "Charlie-Garona", 30001)
                local canonical = b.SF.LootLog.BuildRCLootCouncilCanonical("Alpha-Garona", "Charlie-Garona", history)
                check(b.Sync:HoldCapture(a.profileId, "award", canonical), "a capture seen while importing is held")
                heldKey = canonical.awardKey
            end
        end
        if sawImporting and not b.Sync:IsProfileImporting(a.profileId) and b.SF.LootJobs.IsIdle() then
            break
        end
    end
    world:Run(30)
    Settle(world, b)
    local distinct = 0
    for _ in pairs(releaseFrames) do distinct = distinct + 1 end
    check(releaseCount >= 3 and distinct >= 3, "held rows are applied a few per frame, not all at once")
    equal(sliced, 1, "the first snapshot is imported once, in slices")
    check(sawImporting, "the import spans frames")
    check(not partial, "the profile is not visible until the import is complete")
    check(b:Profile() ~= nil, "the imported profile is stored")
    equal(b.SF.lootHelperDB.heldCaptures and b.SF.lootHelperDB.heldCaptures[a.profileId], nil,
        "held captures are consumed")
    check(b:Profile():GetRCAwardLogId(heldKey) ~= nil, "the held award is recorded after import")
    local missing = 0
    for _, row in ipairs(a:Profile()._lootLogs) do
        if not b:Has(row:GetID()) then missing = missing + 1 end
    end
    equal(missing, 0, "no row is lost, including rows written during the import")
    equal(b.SF.LootDerivation.IsStale(b:Profile()), false, "imported view is current")
    CheckMatchesReference(b, "first import")
    equal(#world.errors, 0, "first import raises no errors: " .. tostring(world.errors[1]))

    -- Catch-up: rows the member has not seen.
    b.online = false
    for i = 1, 400 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], i % 3 ~= 0)
    end
    for i = 1, 10 do
        Award(world, a, MEMBERS[i % #MEMBERS + 1], 40001 + i)
    end
    b.online = true
    local merges = 0
    local originalMerge = b.Sync.MergeLogsInSlices
    b.Sync.MergeLogsInSlices = function(...)
        merges = merges + 1
        return originalMerge(...)
    end
    local steps, marked = 0, 0
    local held = b:Profile()
    local mergeTables = held.MergeLogTables
    held.MergeLogTables = function(self, ...)
        if b.SF.LootJobs.InJob() then -- a step of a chunked merge
            steps = steps + 1
            if b.SF.LootDerivation.IsUpdating(self) then marked = marked + 1 end
        end
        return mergeTables(self, ...)
    end
    a.Sync:BroadcastSessionHeartbeat()
    for i = 1, 600 do
        world:Run(1)
        local done = true
        for _, row in ipairs(a:Profile()._lootLogs) do
            if not b:Has(row:GetID()) then done = false break end
        end
        if done and b.SF.LootJobs.IsIdle() then break end
    end
    Settle(world, b)
    missing = 0
    for _, row in ipairs(a:Profile()._lootLogs) do
        if not b:Has(row:GetID()) then missing = missing + 1 end
    end
    equal(missing, 0, "catch-up delivers every row")
    check(merges > 0, "catch-up merged a large batch in slices (" .. merges .. ")")
    check(steps > 1 and marked == steps, "every step of a chunked merge is marked updating")
    held.MergeLogTables = nil
    equal(b.SF.LootDerivation.IsUpdating(held), false, "and the mark is gone afterwards")
    local ordered = true
    local rows = b:Profile()._lootLogs
    for i = 2, #rows do
        if not b:Profile():_CompareLogs(rows[i - 1], rows[i]) then ordered = false end
        if b:Profile()._logPositionIndex[rows[i]:GetID()] ~= i then ordered = false end
    end
    check(ordered, "merged history is ordered and indexed")
    equal(b.SF.LootDerivation.IsStale(b:Profile()), false, "caught-up view is current")
    CheckMatchesReference(b, "catch-up")
    equal(#world.errors, 0, "catch-up raises no errors: " .. tostring(world.errors[1]))

    -- A few missing rows of a long history also merge over frames.
    b.Sync.SLICE_HISTORY = 100
    b.online = false
    for i = 1, 3 do
        world.now = world.now + 1
        Points(a, MEMBERS[i], true)
    end
    b.online = true
    merges = 0
    a.Sync:BroadcastSessionHeartbeat()
    for _ = 1, 600 do
        world:Run(1)
        if b.SF.LootJobs.IsIdle() and #b:Profile()._lootLogs == #a:Profile()._lootLogs then break end
    end
    Settle(world, b)
    equal(#b:Profile()._lootLogs, #a:Profile()._lootLogs, "a small repair arrives")
    check(merges > 0, "and merges in slices into a long history")
    CheckMatchesReference(b, "small repair")
    equal(#world.errors, 0, "small repair raises no errors: " .. tostring(world.errors[1]))
end

-- 4. A history with awards and a second admin, used by the lifecycle cases.
local ADMIN = "Alpha-Garona"

local function Seeded(rows)
    local world = H.NewWorld()
    local peer = world:Peer(OWNER)
    peer:CreateProfile("Lifecycle", MEMBERS, { ADMIN })
    for i = 1, rows or 60 do
        world.now = world.now + 1
        Points(peer, MEMBERS[i % #MEMBERS + 1], true)
    end
    for i = 1, 6 do
        Award(world, peer, MEMBERS[i % #MEMBERS + 1], 1001 + i)
    end
    world:Run(1)
    return world, peer, peer:Profile()
end

-- Start a recalculation that stays paused.
local function Pause(peer)
    FakeClock(peer, 0.9)
    peer.SF.LootDerivation.MarkStale(peer:Profile())
    peer.SF.LootDerivation.Request(peer:Profile())
    assert(peer.SF.LootDerivation.IsStale(peer:Profile()) and not peer.SF.LootJobs.IsIdle(), "job did not pause")
end

-- A revocation that arrives during a recalculation applies at once, and the
-- publication does not bring the admin back.
do
    local world, peer, profile = Seeded()
    check(peer.Sync:IsSenderAuthorized(profile:GetProfileId(), ADMIN), "admin before revocation")
    Pause(peer)
    AddRow(peer, "ADMIN_REMOVED", { member = ADMIN })
    check(not peer.Sync:IsSenderAuthorized(profile:GetProfileId(), ADMIN),
        "revocation applies while the view is updating")
    local publications, restored = 0, false
    peer.SF.LootDerivation.AddPublishListener(function()
        publications = publications + 1
        restored = restored or peer.Sync:IsSenderAuthorized(profile:GetProfileId(), ADMIN)
    end)
    Settle(world, peer)
    check(publications > 0 and not restored, "no publication restores the revoked admin")
    world:Run(1)
    Settle(world, peer)
    check(not peer.Sync:IsSenderAuthorized(profile:GetProfileId(), ADMIN), "publication keeps the revocation")
    equal(peer.SF.LootDerivation.IsStale(profile), false, "view is current after revocation")
    CheckMatchesReference(peer, "revocation during recalculation")
end

-- While updating, no decision is made from the incomplete view: overrides are
-- refused, and an award is recorded at once with its outcome added on publish.
do
    local world, peer, profile = Seeded()
    assert(peer.Sync:StartSession(peer.profileId))
    world:Run(3)
    Settle(world, peer)
    Pause(peer)
    local ok, err = profile:ApplyBisOverride(peer.SF.LootLogBisOverrideActions.CLEAR, {
        viewMember = MEMBERS[2], targetAssignmentId = "none" })
    check(not ok and tostring(err):find("updating", 1, true) ~= nil,
        "gear override is refused while updating: " .. tostring(err))
    local added, addErr, key = Award(world, peer, MEMBERS[3], 30004)
    check(added, "the award itself is recorded while updating: " .. tostring(addErr))
    check(profile:GetRCAwardLogId(key) ~= nil, "the award row is stored at once")
    local _, count = peer:OutcomeFor(key)
    equal(count, 0, "no outcome is decided from an updating view")
    Settle(world, peer)
    world:Run(2)
    Settle(world, peer)
    _, count = peer:OutcomeFor(key)
    equal(count, 1, "the outcome is written once the view is current")
    CheckMatchesReference(peer, "award during recalculation")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- Part way through a chunked merge the view has not all received rows either.
do
    local world, peer, profile = Seeded()
    peer.SF.LootDerivation.BeginIntake(profile)
    local ok, err = profile:ApplyBisOverride(peer.SF.LootLogBisOverrideActions.CLEAR, {
        member = MEMBERS[1], slot = "Back",
    })
    check(not ok and tostring(err):find("updating", 1, true) ~= nil,
        "gear override is refused during a merge: " .. tostring(err))
    local added, addErr, key = Award(world, peer, MEMBERS[3], 30005)
    check(added, "an award during a merge is stored: " .. tostring(addErr))
    local _, count = peer:OutcomeFor(key)
    equal(count, 0, "no outcome is decided during a merge")
    peer.SF.LootDerivation.EndIntake(profile)
    Settle(world, peer)
    _, count = peer:OutcomeFor(key)
    equal(count, 1, "the outcome is written when the merge ends")
    CheckMatchesReference(peer, "award during a merge")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A failed job leaves the view marked updating, and the next change retries.
do
    local world, peer, profile = Seeded()
    local Identity = peer.SF.LootHelperIdentity
    local apply = Identity.ApplyToProfileMembers
    Identity.ApplyToProfileMembers = function() error("injected failure") end
    FakeClock(peer, 0.9)
    peer.SF.LootDerivation.MarkStale(profile)
    peer.SF.LootDerivation.Request(profile)
    local before = #profile._lootLogs
    Settle(world, peer)
    check(#world.errors > 0, "the failure is reported")
    equal(peer.SF.LootDerivation.IsStale(profile), true, "a failed pass is not shown as current")
    equal(peer.SF.LootDerivation.IsBusy and peer.SF.LootDerivation.IsBusy(profile) or false, false,
        "nothing is left queued")
    equal(#profile._lootLogs, before, "history is untouched")
    Identity.ApplyToProfileMembers = apply
    for i = #world.errors, 1, -1 do world.errors[i] = nil end
    peer.SF.LootDerivation.Request(profile)
    Settle(world, peer)
    equal(peer.SF.LootDerivation.IsStale(profile), false, "the retry publishes")
    CheckMatchesReference(peer, "after a failed pass")
end

-- A reload while updating: the saved flag makes login recalculate.
do
    local world, peer, profile = Seeded()
    Pause(peer)
    local function Plain(value)
        if type(value) ~= "table" then
            if type(value) == "function" then return nil end
            return value
        end
        local out = {}
        for k, v in pairs(value) do out[k] = Plain(v) end
        return out
    end
    equal(profile._derivedStale, true, "the updating flag is stored with the profile")
    local saved = Plain(profile)
    local id = profile:GetProfileId()
    local reloaded = world:Peer("Bravo-Garona")
    FakeClock(reloaded, 0.9)
    reloaded.env.SpectrumFederationDB.lootHelper.profiles = { [id] = saved }
    reloaded.env.SpectrumFederationDB.lootHelper.activeProfileId = id
    reloaded.SF.LootHelperComm.Init = function() end
    reloaded.SF:InitializeLootHelperDatabase()
    reloaded.profileId = id
    Settle(world, reloaded)
    world:Run(2)
    Settle(world, reloaded)
    equal(reloaded.SF.LootDerivation.IsStale(reloaded:Profile()), false, "login finishes the recalculation")
    CheckMatchesReference(reloaded, "after reload")
end

-- Losing coordination while the scan for undecided awards is paused writes
-- nothing; the new coordinator owns those decisions.
do
    local world, peer, profile = Seeded()
    local Profile = peer.SF.LootProfile
    Profile.AUTO_BIS_SLICE_ROWS = 5
    for i = #profile._lootLogs, 1, -1 do
        if profile._lootLogs[i]:GetEventType() == "BIS_OUTCOME" then
            table.remove(profile._lootLogs, i)
        end
    end
    profile:RebuildLogIndex()
    peer.SF.LootDerivation.MarkStale(profile)
    peer.SF.LootDerivation.Request(profile)
    Settle(world, peer)
    assert(peer.Sync:StartSession(peer.profileId))
    world:Run(60) -- past the wait for the other admin
    Settle(world, peer)
    for i = #profile._lootLogs, 1, -1 do
        if profile._lootLogs[i]:GetEventType() == "BIS_OUTCOME" then
            table.remove(profile._lootLogs, i)
        end
    end
    profile._autoBisBackfill = nil
    profile:RebuildLogIndex()
    peer.SF.LootDerivation.MarkStale(profile)
    peer.SF.LootDerivation.Request(profile)
    Settle(world, peer)
    FakeClock(peer, 0.9)
    local before = #profile._lootLogs
    profile:ReconcileMissingAutomaticBisOutcomes()
    if not peer.SF.LootJobs.IsIdle() then
        peer.Sync.state.isCoordinator = false
        Settle(world, peer)
        world:Run(3)
        equal(#profile._lootLogs, before, "a former coordinator writes no outcomes")
        peer.Sync.state.isCoordinator = true
    end
    profile:ReconcileMissingAutomaticBisOutcomes()
    Settle(world, peer)
    world:Run(60) -- past the wait for the other admin
    Settle(world, peer)
    local outcomes, awards = 0, 0
    for _, row in ipairs(profile._lootLogs) do
        local kind = row:GetEventType()
        if kind == "BIS_OUTCOME" then outcomes = outcomes + 1 end
        if kind == "RC_LOOT_COUNCIL" then awards = awards + 1 end
    end
    equal(outcomes, awards, "each undecided award gets exactly one outcome")
    CheckMatchesReference(peer, "after the backfill")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A sender losing authority stops a sliced merge between steps. What was
-- merged stays ordered and indexed; the rest is left to be requested again.
do
    local world, source = Seeded(700)
    local target = world:Peer("Bravo-Garona")
    target:CreateProfile("Target", MEMBERS)
    local profile = target:Profile()
    local wire = {}
    for _, row in ipairs(source:Profile()._lootLogs) do
        if row:GetEventType() == "POINT_CHANGE" then wire[#wire + 1] = row:ToTable() end
    end
    local before = #profile._lootLogs
    FakeClock(target, 0.9)
    local checks, result = 0, nil
    target.Sync:MergeLogsInSlices(profile:GetProfileId(), wire, {}, function()
        checks = checks + 1
        return checks <= 2
    end, function(changed, totals, complete)
        result = { changed = changed, inserted = totals.inserted, complete = complete }
    end)
    Settle(world, target)
    world:Run(1)
    Settle(world, target)
    check(result and result.complete == false, "the merge reports that it stopped")
    equal(result and result.inserted, 2 * target.Sync.MERGE_CHUNK, "only the steps before revocation merged")
    equal(#profile._lootLogs, before + 2 * target.Sync.MERGE_CHUNK, "no partial or duplicate rows")
    local ordered = true
    for i = 2, #profile._lootLogs do
        ordered = ordered and profile:_CompareLogs(profile._lootLogs[i - 1], profile._lootLogs[i])
    end
    check(ordered, "history stays ordered")
    equal(target.SF.LootDerivation.IsStale(profile), false, "view catches up with what was merged")
    CheckMatchesReference(target, "stopped merge")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

finish()
