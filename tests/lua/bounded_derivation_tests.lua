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

-- 5. Repairs from the review of #521 -----------------------------------------

local function StripOutcomes(world, peer, profile)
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
end

local function Coordinator()
    local world, peer, profile = NewPeer()
    assert(peer.Sync:StartSession(peer.profileId))
    world:Run(60)
    Settle(world, peer)
    return world, peer, profile
end

local function Drain(world, peer)
    for _ = 1, 5 do
        world:Run(1)
        Settle(world, peer)
    end
end

-- Heartbeats run: a member catches up with the session's coordinator, and once
-- it finds nothing missing its saved records go in.
local function Beat(world, peer, beats)
    for _ = 1, beats or 2 do
        world:Run(31)
        Drain(world, peer)
    end
end

local function Saved(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do
        if type(v) ~= "function" then out[k] = Saved(v) end
    end
    return out
end

-- The coordinator's own client in the world a reload moved a member to, with a
-- session running for the profile.
local function Host(world, from, profileId)
    local host = world:Peer(OWNER)
    host.profileId = profileId
    host.SF.lootHelperDB = Saved(from.SF.lootHelperDB)
    host.SF:RehydrateLootHelperDB()
    assert(host.Sync:StartSession(profileId))
    return host
end

-- What replay order gives two head awards to one character.
local function HeadOutcomes()
    local world, peer = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    local _, _, second = Award(world, peer, MEMBERS[3], 1002)
    Drain(world, peer)
    local older, newer = (peer:OutcomeFor(first)), (peer:OutcomeFor(second))
    check(older ~= nil and newer ~= nil and older ~= newer, "control: two awards for one slot differ")
    return older, newer
end
local olderOutcome, newerOutcome = HeadOutcomes()

local function CheckOrderedOutcomes(peer, first, second, label)
    local older, olderCount = peer:OutcomeFor(first)
    local newer, newerCount = peer:OutcomeFor(second)
    equal(olderCount, 1, label .. ": the older award has one outcome")
    equal(newerCount, 1, label .. ": the newer award has one outcome")
    equal(older, olderOutcome, label .. ": the older award takes the slot")
    equal(newer, newerOutcome, label .. ": the newer award is decided after it")
end

-- A new award waits for the scan that will decide older ones.
do
    local world, peer, profile = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    Drain(world, peer)
    StripOutcomes(world, peer, profile)
    peer.SF.LootProfile.AUTO_BIS_SLICE_ROWS = 2
    FakeClock(peer, 0.9)
    profile:ReconcileMissingAutomaticBisOutcomes()
    check(not peer.SF.LootJobs.IsIdle(), "the scan is still running")
    local _, _, second = Award(world, peer, MEMBERS[3], 1002)
    local _, early = peer:OutcomeFor(second)
    equal(early, 0, "the new award is not decided ahead of the scan")
    Drain(world, peer)
    CheckOrderedOutcomes(peer, first, second, "pending scan")
    CheckMatchesReference(peer, "award during the scan")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- An older award added to a job that has not run yet goes first.
do
    local world, peer, profile = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    local _, _, second = Award(world, peer, MEMBERS[3], 1002)
    Drain(world, peer)
    StripOutcomes(world, peer, profile)
    peer.Sync._AutomaticBisBackfillBlocked = function() return true end
    profile:ReconcileInsertedRCAwards({ second })
    profile:ReconcileInsertedRCAwards({ first })
    peer.Sync._AutomaticBisBackfillBlocked = nil
    profile:_PumpAutomaticBisBackfill()
    Drain(world, peer)
    CheckOrderedOutcomes(peer, first, second, "paused job")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A backfill that meets a merge keeps its place; nothing is passed over.
do
    local world, peer, profile = Coordinator()
    local keys = {}
    for i = 1, 4 do
        keys[i] = select(3, Award(world, peer, MEMBERS[i + 1], 1000 + i))
    end
    Drain(world, peer)
    StripOutcomes(world, peer, profile)
    peer.SF.LootProfile.AUTO_BIS_BACKFILL_BATCH = 1
    profile:ReconcileMissingAutomaticBisOutcomes()
    peer.SF.LootDerivation.BeginIntake(profile)
    world:Run(0.06)
    peer.SF.LootDerivation.EndIntake(profile)
    Drain(world, peer)
    for i = 1, 4 do
        local _, count = peer:OutcomeFor(keys[i])
        equal(count, 1, "award " .. i .. " is decided after the merge")
    end
    CheckMatchesReference(peer, "backfill across a merge")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A manual slot toggle reads current state, so it is refused while updating.
do
    local world, peer, profile = Seeded()
    local member = profile:getMemberByID(MEMBERS[2])
    for _, phase in ipairs({ "recalculation", "merge" }) do
        if phase == "merge" then
            Settle(world, peer)
            peer.SF.LootDerivation.BeginIntake(profile)
        else
            Pause(peer)
        end
        local before = #profile._lootLogs
        local ok, reason = member:ToggleEquipment("Back", { profile = profile })
        check(ok == false and reason == "updating", "slot toggle is refused during a " .. phase)
        equal(#profile._lootLogs, before, "and writes nothing")
        member = profile:getMemberByID(MEMBERS[2])
    end
    peer.SF.LootDerivation.EndIntake(profile)
    Settle(world, peer)
    check(member:ToggleEquipment("Back", { profile = profile }), "and works once current")
end

-- A summary overtaken by a history change is not published as current.
do
    local world, peer, profile = Seeded(700)
    peer.SF.LootProfile.SUMMARY_SLICE_ROWS = 10
    FakeClock(peer, 0.9)
    profile:_MarkIntegritySummaryDirty()
    profile:WarmSyncSummaries()
    Frame(world)
    check(not peer.SF.LootJobs.IsIdle(), "the summary pass is paused")
    table.remove(profile._lootLogs, 5)
    profile:RebuildLogIndex()
    profile:_MarkIntegritySummaryDirty()
    Settle(world, peer)
    local function Counted()
        local counted = 0
        for _, windows in pairs(profile:ComputeAuthorWindowSummary()) do
            for _, window in ipairs(windows) do counted = counted + window.count end
        end
        return counted
    end
    local served = Counted()
    profile:_MarkIntegritySummaryDirty()
    equal(served, Counted(), "the served summary describes the current history")
end

-- A grant tied to a link that has not arrived does not count after a rebuild.
do
    local world, peer, profile = Seeded()
    local target = MEMBERS[4]
    local linkType = peer.SF.LootLogEventTypes.CHARACTER_LINK
    local data = peer.SF.LootLog.GetEventDataTemplate(linkType)
    data.memberA, data.memberB, data.adminMembersAtLink = ADMIN, target, { ADMIN }
    local link = assert(peer.SF.LootLog.new(linkType, data, { profile = profile, skipPermission = true }))
    world.now = world.now + 1
    profile:AddAdminMemberId(target, { skipPermission = true, skipBroadcast = true, sourceLogId = link:GetID() })
    local function Rebuilt(label, expected)
        peer.Sync:RebuildProfile(profile:GetProfileId(), "test")
        equal(profile:IsAdminMemberId(target), expected, label .. " (rebuild)")
        peer.SF.LootDerivation.MarkStale(profile, { overlay = true })
        Drain(world, peer)
        equal(profile:IsAdminMemberId(target), expected, label .. " (publication)")
        CheckMatchesReference(peer, label)
    end
    Rebuilt("without its link the grant does not apply", false)
    profile:AddLootLog(link, { skipPermission = true, skipBroadcast = true })
    Rebuilt("with its link it does", true)
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A member who holds the profile, with a session running.
local function Member(rows)
    local world, owner = Seeded(rows)
    local member = world:Peer("Bravo-Garona")
    world:Peer(ADMIN) -- in the raid, so it can serve a snapshot
    member:ImportFrom(owner)
    member.profileId = owner.profileId
    assert(owner.Sync:StartSession(owner.profileId))
    world:Run(10)
    Settle(world, member)
    Settle(world, owner)
    return world, owner, member, member:Profile()
end

local function Wire(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[k] = Wire(v) end
    return out
end

local function Snapshot(owner, member)
    local snapshot = Wire(owner:Profile():ExportSnapshot())
    return { sessionId = member.Sync.state.sessionId, profileId = owner.profileId, snapshot = snapshot }
end

-- Snapshots of one stored profile merge one at a time, and a sender that loses
-- admin authority part way does not get its header applied.
do
    local world, owner, member, profile = Member(700)
    local newer = {}
    for i = 1, 300 do
        world.now = world.now + 1
        newer[i] = i
        owner.Sync.state.active = false -- keep these rows off the wire
        Points(owner, MEMBERS[i % #MEMBERS + 1], true)
    end
    member.Sync.SLICE_HISTORY = 100
    member.Sync.state.helpers = { ADMIN }
    FakeClock(member, 0.9)
    local merges = 0
    local merge = member.Sync.MergeLogsInSlices
    member.Sync.MergeLogsInSlices = function(...)
        merges = merges + 1
        return merge(...)
    end
    local payload = Snapshot(owner, member)
    payload.snapshot.pointName = "Sparks"
    member.Sync:HandleProfileSnapshot(ADMIN, payload)
    member.Sync:HandleProfileSnapshot(ADMIN, payload)
    equal(merges, 1, "a second snapshot does not start a second merge")
    Frame(world)
    check(member.Sync:IsProfileSnapshotMerging(owner.profileId), "the merge spans frames")
    local before = profile._pointName
    local removal = owner.SF.LootLog.new(owner.SF.LootLogEventTypes.ADMIN_REMOVED, { member = ADMIN },
        { profile = owner:Profile(), skipPermission = true })
    profile:MergeLogTables({ Wire(removal:ToTable()) }, { allowUnknownEventType = true })
    Settle(world, member)
    equal(profile._pointName, before, "the header of a revoked sender is not applied")
    equal(profile:IsAdminMemberId(ADMIN), false, "and the revocation stands")
    equal(member.Sync:IsProfileSnapshotMerging(owner.profileId), false, "the merge slot is released")
    CheckMatchesReference(member, "stopped snapshot")

    local again = Snapshot(owner, member)
    again.snapshot.pointName = "Sparks"
    member.Sync:HandleProfileSnapshot(OWNER, again)
    equal(merges, 2, "a later snapshot is accepted")
    Settle(world, member)
    equal(profile._pointName, "Sparks", "and its header applies")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

local function Capture(peer, id, awarder, winner)
    local history = peer:History(id, winner, 30001)
    return peer.SF.LootLog.BuildRCLootCouncilCanonical(awarder, winner, history)
end

local function HeldCount(peer, profileId)
    local held = peer.SF.lootHelperDB.heldCaptures
    return held and held[profileId] and #held[profileId] or 0
end

-- Captures wait, however many, until they can be recorded.
do
    local world, owner, member, profile = Member()
    local profileId = owner.profileId
    local events = assert(loadfile("SpectrumFederation/modules/LootHelper/Events.lua"))
    setfenv(events, member.env)
    events("SpectrumFederation", member.SF)
    member.Sync.importing = { [profileId] = { rows = {} } }
    local keys = {}
    for i = 1, 230 do
        world.now = world.now + 1
        local canonical = Capture(member, math.floor(world.now) .. "-" .. i, "Bravo-Garona", "Charlie-Garona")
        keys[i] = canonical.awardKey
        member.Sync:HoldCapture(profileId, "award", canonical)
    end
    member.Sync.importing[profileId] = nil
    equal(HeldCount(member, profileId), 230, "no capture is dropped for room")
    Beat(world, member)
    equal(HeldCount(member, profileId), 230, "a capture without permission stays saved")
    local grant = owner.SF.LootLog.new(owner.SF.LootLogEventTypes.ADMIN_ADDED, { member = "Bravo-Garona" },
        { profile = owner:Profile(), skipPermission = true })
    profile:MergeLogTables({ Wire(grant:ToTable()) }, { allowUnknownEventType = true })
    member.SF.LootHelperEvents:NotifyDataChanged("test", { profileId = profileId })
    Drain(world, member)
    equal(HeldCount(member, profileId), 230, "a data change alone records nothing")
    FakeClock(member, 0.9)
    member.Sync:ReplayHeldWhenCurrent(profileId)
    Frame(world)
    Frame(world)
    check(HeldCount(member, profileId) > 0, "the retry spreads over frames")
    Drain(world, member)
    equal(HeldCount(member, profileId), 0, "the grant lets every capture be recorded")
    local missing = 0
    for i = 1, #keys do
        if not profile:GetRCAwardLogId(keys[i]) then missing = missing + 1 end
    end
    equal(missing, 0, "and each is in history")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- During a first import, a held admin grant applies before held captures, and
-- the coordinator hears from the member once the import is released.
do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer(ADMIN)
    a:CreateProfile("Join", MEMBERS)
    for i = 1, 420 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], true)
    end
    FakeClock(b, 0.4)
    local reported = false
    local send = b.Sync.SendJoinStatus
    b.Sync.SendJoinStatus = function(self, ...)
        if not self:IsProfileImporting(a.profileId) and b:Profile() then
            reported = true
        end
        return send(self, ...)
    end
    assert(a.Sync:StartSession(a.profileId))
    b.profileId = a.profileId
    local granted, heldKey, finished, reportedAtRelease = false, nil, false, false
    for _ = 1, 20000 do
        world:Deliver()
        world.now = world.now + 0.02
        Frame(world)
        world:Deliver()
        if b.Sync:IsProfileImporting(a.profileId) then
            if not granted then
                granted = true
                world.now = world.now + 1
                a:Profile():AddAdminMemberId(ADMIN, {})
                a.Sync:BroadcastNewLog(a.profileId, a:Profile()._lootLogs[#a:Profile()._lootLogs])
                local canonical = Capture(b, math.floor(world.now) .. "-1", ADMIN, "Charlie-Garona")
                heldKey = canonical.awardKey
                check(b.Sync:HoldCapture(a.profileId, "award", canonical), "the capture is held")
            end
        elseif granted and not finished then
            finished, reportedAtRelease = true, reported
        end
        if finished and b.SF.LootJobs.IsIdle() then break end
    end
    Beat(world, b)
    check(finished, "the import finished")
    check(reportedAtRelease, "join status is sent when the import is released")
    check(b:Profile():IsAdminMemberId(ADMIN), "the held grant applied")
    check(b:Profile():GetRCAwardLogId(heldKey) ~= nil, "the capture seen before the grant is recorded")
    equal(HeldCount(b, a.profileId), 0, "and no longer held")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- The RC integration queues behind held captures while a stored profile still
-- counts as importing, so captures keep their order.
do
    local world, owner, member = Member()
    local chunk = assert(loadfile("SpectrumFederation_RCLootCouncilIntegration/Integration.lua"))
    setfenv(chunk, member.env)
    member.env.SpectrumFederation = member.SF
    local ns = {}
    chunk("SpectrumFederation_RCLootCouncilIntegration", ns)
    member.Sync.importing = { [owner.profileId] = { rows = {} } }
    local canonical = Capture(member, math.floor(world.now) .. "-1", "Bravo-Garona", "Charlie-Garona")
    equal(ns.RCLootCouncilIntegration.ProcessCanonicalAward(canonical, "test"), "held",
        "a capture during the post-import drain is queued")
    equal(HeldCount(member, owner.profileId), 1, "behind the ones already held")
end

-- 6. Coverage, held-work ownership and held-row admission ---------------------

local function StoredRow(profile, eventType, awardKey)
    for _, row in ipairs(profile._lootLogs) do
        if row:GetEventType() == eventType and row:GetEventData().awardKey == awardKey then
            return Wire(row:ToTable())
        end
    end
    error("no " .. eventType .. " row for " .. tostring(awardKey))
end

local function RemoveAward(world, peer, profile, awardKey)
    for i = #profile._lootLogs, 1, -1 do
        local data = profile._lootLogs[i]:GetEventData()
        if data and data.awardKey == awardKey then
            table.remove(profile._lootLogs, i)
        end
    end
    profile._rcAwardIndex = {}
    for _, row in ipairs(profile._lootLogs) do
        if row:GetEventType() == "RC_LOOT_COUNCIL" then
            profile._rcAwardIndex[row:GetEventData().awardKey] = row:GetID()
        end
    end
    profile:RebuildLogIndex()
    peer.SF.LootDerivation.MarkStale(profile)
    peer.SF.LootDerivation.Request(profile)
    Settle(world, peer)
end

-- Stored outcomes arriving while the scan is paused count: on their own, beside
-- a live award, and for an award queued behind the scan.
for _, case in ipairs({ "alone", "live", "queued" }) do
    local label = "outcome imported during the scan (" .. case .. ")"
    local world, peer, profile = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    local _, _, second
    if case == "queued" then
        _, _, second = Award(world, peer, MEMBERS[3], 1002)
    end
    Drain(world, peer)
    local rows = { StoredRow(profile, "BIS_OUTCOME", first) }
    if case == "queued" then
        -- The newer award is history this client does not have yet.
        rows[2] = StoredRow(profile, "RC_LOOT_COUNCIL", second)
        rows[3] = StoredRow(profile, "BIS_OUTCOME", second)
        RemoveAward(world, peer, profile, second)
    end
    StripOutcomes(world, peer, profile)
    peer.SF.LootProfile.AUTO_BIS_SLICE_ROWS = 2
    FakeClock(peer, 0.9)
    profile:ReconcileMissingAutomaticBisOutcomes()
    check(not peer.SF.LootJobs.IsIdle(), label .. ": the scan is paused")
    if case == "live" then
        _, _, second = Award(world, peer, MEMBERS[3], 1002)
    end
    profile:MergeLogTables(rows, { allowUnknownEventType = true })
    Drain(world, peer)
    if second then
        CheckOrderedOutcomes(peer, first, second, label)
    else
        local outcome, count = peer:OutcomeFor(first)
        equal(count, 1, label .. ": the award has one outcome")
        equal(outcome, olderOutcome, label .. ": the original one")
    end
    CheckMatchesReference(peer, label)
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A scan dropped with its session does not stand in for the next one.
do
    local world, peer, profile = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    Drain(world, peer)
    StripOutcomes(world, peer, profile)
    peer.SF.LootProfile.AUTO_BIS_SLICE_ROWS = 2
    FakeClock(peer, 0.9)
    profile:ReconcileMissingAutomaticBisOutcomes()
    profile:ClearTransientAutomaticBisBackfill()
    profile:ReconcileMissingAutomaticBisOutcomes()
    Drain(world, peer)
    local _, count = peer:OutcomeFor(first)
    equal(count, 1, "the replacement scan decides the award")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

local function SaveCapture(peer, profileId, world)
    local canonical = Capture(peer, math.floor(world.now) .. "-9", "Bravo-Garona", "Charlie-Garona")
    peer.Sync.importing = { [profileId] = { rows = {} } }
    check(peer.Sync:HoldCapture(profileId, "award", canonical), "a capture is saved")
    peer.Sync.importing[profileId] = nil
    return canonical.awardKey
end

-- Deleting a profile discards its saved captures, and only its own.
do
    local world, owner, member = Member()
    local profileId = owner.profileId
    local key = SaveCapture(member, profileId, world)
    SaveCapture(member, "p_other", world)
    check(member.SF:DeleteLootHelperProfile(profileId), "the profile is deleted")
    equal(HeldCount(member, profileId), 0, "its saved captures go with it")
    equal(HeldCount(member, "p_other"), 1, "another profile's stay")
    owner:Profile():AddAdminMemberId("Bravo-Garona", { skipPermission = true, skipBroadcast = true })
    owner.Sync:RebuildProfile(profileId, "test")
    member:ImportFrom(owner) -- rejoins, now able to record
    Beat(world, member)
    check(member:Profile():GetRCAwardLogId(key) == nil, "rejoining does not replay them")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A deferred deletion discards them when it completes, not before.
do
    local world, owner, member = Member()
    local profileId = owner.profileId
    local runtimeFile = assert(loadfile("SpectrumFederation/modules/LootHelper/ConsumablesRuntime.lua"))
    setfenv(runtimeFile, member.env)
    runtimeFile("SpectrumFederation", member.SF)
    local pending = true
    member.SF.ConsumablesRuntime.ProfileOperationPending = function() return pending end
    SaveCapture(member, profileId, world)
    check(member.SF:DeleteLootHelperProfile(profileId), "the deletion is accepted")
    equal(HeldCount(member, profileId), 1, "nothing is discarded while it is deferred")
    pending = false
    member.SF.ConsumablesRuntime:CompleteDeferredProfileDeletes()
    check(member:Profile() == nil, "the deletion completes")
    equal(HeldCount(member, profileId), 0, "and discards the saved captures")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A profile not stored yet keeps its captures: a first import interrupted by a
-- reload, then completed.
do
    local world, owner, member = Member()
    local profileId = owner.profileId
    member.SF.lootHelperDB.profiles[profileId] = nil
    local key = SaveCapture(member, profileId, world)
    member.Sync.importing = nil
    member.Sync:ReplayHeldWhenCurrent(profileId)
    Drain(world, member)
    equal(HeldCount(member, profileId), 1, "provisional absence keeps the capture")
    local grant = owner.SF.LootLog.new(owner.SF.LootLogEventTypes.ADMIN_ADDED, { member = "Bravo-Garona" },
        { profile = owner:Profile(), skipPermission = true })
    owner:Profile():AddLootLog(grant, { skipPermission = true, skipBroadcast = true })
    owner.Sync:RebuildProfile(profileId, "test")
    member:ImportFrom(owner)
    Beat(world, member)
    check(member:Profile():GetRCAwardLogId(key) ~= nil, "it is recorded after the import")
    equal(HeldCount(member, profileId), 0, "and no longer held")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- Live rows held during a first import are valid rows from senders who can be
-- accepted, kept in their ordinary form.
do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer("Bravo-Garona")
    a:CreateProfile("Join", MEMBERS, { ADMIN })
    local profileId = a.profileId
    b.profileId = profileId
    b.Sync.state.active, b.Sync.state.sessionId = true, "s1"
    b.Sync.state.profileId, b.Sync.state.coordinator = profileId, OWNER
    FakeClock(b, 0.9)
    local snapshot = Wire(a:Profile():ExportSnapshot())
    local profile = assert(b.Sync:CreateProfileFromMeta(snapshot.meta))
    local done = false
    b.Sync:ImportProfileInSlices(profile, snapshot, { allowUnknownEventType = true },
        function(ok)
            done = ok
            b.SF.lootHelperDB.profiles[profileId] = profile
        end)
    check(b.Sync:IsProfileImporting(profileId), "the import spans frames")
    local record = b.Sync.importing[profileId]

    local function Row(eventType, data)
        world.now = world.now + 1
        local row = a.SF.LootLog.new(eventType, data, { profile = a:Profile(), skipPermission = true })
        a:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true })
        return Wire(row:ToTable())
    end
    local types = a.SF.LootLogEventTypes
    local function PointRow()
        local data = a.SF.LootLog.GetEventDataTemplate(types.POINT_CHANGE)
        data.member, data.change, data.amount = MEMBERS[2], a.SF.LootLogPointChangeTypes.INCREMENT, 1
        return Row(types.POINT_CHANGE, data)
    end
    local function Deliver(sender, log)
        b.Sync:HandleNewLog(sender, { sessionId = "s1", profileId = profileId, log = log, note = "x" })
        return #record.rows
    end

    local first = PointRow()
    equal(Deliver(OWNER, first), 1, "the coordinator's row is held")
    local held = record.rows[1].payload
    check(held.note == nil and held.log ~= first and held.log._id == first._id,
        "only the row is kept, rebuilt in its ordinary form")
    equal(Deliver(ADMIN, PointRow()), 2, "an admin of the incoming profile is held")
    equal(Deliver("Bravo-Garona", PointRow()), 2, "a member's row is not held")
    local incomplete = PointRow()
    incomplete._timestamp = nil
    equal(Deliver(OWNER, incomplete), 2, "an incomplete row is not held")
    equal(Deliver(OWNER, Row(types.ADMIN_ADDED, { member = "Charlie-Garona" })), 3, "a grant is held")
    local fromGrantee = PointRow()
    equal(Deliver("Charlie-Garona", fromGrantee), 4, "then the new admin's row is held")
    b.Sync.MAX_HELD_ROWS = 4
    equal(Deliver(OWNER, PointRow()), 4, "the buffer stays bounded")

    Drain(world, b)
    check(done and not b.Sync:IsProfileImporting(profileId), "the import lands and releases")
    check(b:Profile()._logIndex[first._id], "a held row is applied")
    check(b:Profile()._logIndex[fromGrantee._id], "including one that needed the held grant")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- 7. Results are only as good as what they were computed from ------------------

-- A stored row as an integrity repair would deliver its correction: the same id,
-- different content.
local function Corrected(peer, stored, change)
    local row = Wire(stored)
    change(row._data, row)
    row._fingerprint = peer.SF.LootLog.ComputeFingerprintFromTable(row)
    return row
end

local function Replace(peer, rows)
    local _, details = peer:Profile():MergeLogTables(rows, { allowUnknownEventType = true, allowReplaceExisting = true })
    return details.replaced
end

local function LastRow(peer)
    return peer:Profile()._lootLogs[#peer:Profile()._lootLogs]
end

-- A correction during a recalculation is never published over.
do
    local world, peer, profile = Seeded()
    world.now = world.now + 1
    AddRow(peer, "ADMIN_ADDED", { member = MEMBERS[3] })
    local grant = Wire(LastRow(peer):ToTable())
    world.now = world.now + 1
    Points(peer, MEMBERS[2], true)
    local point = Wire(LastRow(peer):ToTable())
    Drain(world, peer)
    check(profile:IsAdminMemberId(MEMBERS[3]), "control: the grant applies")
    Pause(peer)
    equal(Replace(peer, {
        Corrected(peer, grant, function(data) data.member = MEMBERS[4] end),
        Corrected(peer, point, function(data) data.amount = 3 end),
    }), 2, "both corrections replace their rows")
    local publications = 0
    peer.SF.LootDerivation.AddPublishListener(function()
        publications = publications + 1
        check(not profile:IsAdminMemberId(MEMBERS[3]) and profile:IsAdminMemberId(MEMBERS[4]),
            "a publication agrees with the corrected admin row")
        CheckMatchesReference(peer, "publication after a correction")
    end)
    Drain(world, peer)
    check(publications > 0, "the view is published")
    equal(peer.SF.LootDerivation.IsStale(profile), false, "and is current")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- Coverage follows the stored outcome: a correction that moves an outcome to
-- another award leaves the first to be decided, during the scan or a paused job.
for _, phase in ipairs({ "scan", "job" }) do
    local label = "outcome corrected during the " .. phase
    local world, peer, profile = Coordinator()
    local _, _, first = Award(world, peer, MEMBERS[3], 1001)
    local _, _, second = Award(world, peer, MEMBERS[4], 1002)
    Drain(world, peer)
    local one = StoredRow(profile, "BIS_OUTCOME", first)
    local two = StoredRow(profile, "BIS_OUTCOME", second)
    local correction = Corrected(peer, one, function(data, row)
        for key in pairs(data) do data[key] = nil end
        for key, value in pairs(two._data) do data[key] = Wire(value) end
        row._eventType = two._eventType
    end)
    StripOutcomes(world, peer, profile)
    if phase == "scan" then
        peer.SF.LootProfile.AUTO_BIS_SLICE_ROWS = 2
        FakeClock(peer, 0.9)
        profile:ReconcileMissingAutomaticBisOutcomes()
        profile:MergeLogTables({ one }, { allowUnknownEventType = true })
    else
        profile:MergeLogTables({ one }, { allowUnknownEventType = true })
        Drain(world, peer)
        peer.Sync._AutomaticBisBackfillBlocked = function() return true end
        profile:ReconcileMissingAutomaticBisOutcomes()
    end
    check(phase == "job" and profile._autoBisBackfill ~= nil or not peer.SF.LootJobs.IsIdle(),
        label .. ": the work is pending")
    equal(Replace(peer, { correction }), 1, label .. ": the outcome row is replaced")
    if phase == "job" then
        peer.Sync._AutomaticBisBackfillBlocked = nil
        Drain(world, peer)
        profile:_PumpAutomaticBisBackfill()
    end
    Drain(world, peer)
    local _, firstCount = peer:OutcomeFor(first)
    local _, secondCount = peer:OutcomeFor(second)
    equal(firstCount, 1, label .. ": the award that lost its outcome is decided")
    equal(secondCount, 1, label .. ": the award that gained one is not decided again")
    CheckMatchesReference(peer, label)
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A gear association that arrives before its origin applies when the origin does,
-- as replay has it, also when the origin's clock is later.
do
    local world, peer, profile = Seeded()
    local history = peer:History("900-1", MEMBERS[3], 30001, { response = "Greed", responseID = 2 })
    local _, _, awardKey = peer:Award(OWNER, MEMBERS[3], history)
    Drain(world, peer)
    world.now = world.now + 100 -- the writer of the origin has a later clock
    check(profile:getMemberByID(MEMBERS[3]):ToggleEquipment("Ring1", { profile = profile }), "an origin is written")
    local origin = LastRow(peer)
    world.now = world.now - 100
    Drain(world, peer)
    local ref
    for _, award in pairs(profile:GetIdentityProjection().bis.state.awards) do
        if award.id == awardKey or award.id == profile:GetRCAwardLogId(awardKey) then
            ref = { kind = award.kind, id = award.id }
        end
    end
    check(ref ~= nil, "the award can be associated")
    check(profile:PlaceGearOverrideAward(MEMBERS[3], "Ring1", ref), "it is associated with the origin")
    local association -- not the last row: its origin's clock is later
    for _, row in ipairs(profile._lootLogs) do
        if row:GetEventType() == "BIS_OVERRIDE" then association = row end
    end
    check(association ~= nil, "by an override row")
    Drain(world, peer)
    local expected = profile:GetIdentityBisSlots(MEMBERS[3]).Ring1.assignmentId
    check(expected ~= nil, "control: the slot shows the associated award")
    for i = #profile._lootLogs, 1, -1 do
        local row = profile._lootLogs[i]
        if row == origin or row == association then table.remove(profile._lootLogs, i) end
    end
    profile:RebuildLogIndex()
    peer.SF.LootDerivation.MarkStale(profile)
    Drain(world, peer)
    check(profile:AddLootLog(association, { skipPermission = true, skipBroadcast = true }), "the association arrives")
    Drain(world, peer)
    check(profile:AddLootLog(origin, { skipPermission = true, skipBroadcast = true }), "then its origin")
    Drain(world, peer)
    equal(profile:GetIdentityBisSlots(MEMBERS[3]).Ring1.assignmentId, expected, "the association applies")
    CheckMatchesReference(peer, "origin after its association")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- Reset All during a first import: what was being imported is not stored.
do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer("Bravo-Garona")
    a:CreateProfile("Join", MEMBERS)
    for i = 1, 300 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], true)
    end
    local profileId = a.profileId
    b.profileId = profileId
    local state = b.Sync.state
    state.active, state.sessionId, state.profileId, state.coordinator = true, "s1", profileId, OWNER
    FakeClock(b, 0.9)
    local snapshot = Wire(a:Profile():ExportSnapshot())
    state.requests = { r1 = { id = "r1", kind = "NEED_PROFILE" } }
    b.Sync:HandleProfileSnapshot(OWNER,
        { sessionId = "s1", requestId = "r1", profileId = profileId, snapshot = snapshot })
    check(b.Sync:IsProfileImporting(profileId), "the import spans frames")
    check(b.Sync:HoldCapture(profileId, "award", Capture(b, "901-1", OWNER, "Charlie-Garona")), "a capture is saved")
    local retried = 0
    b.Sync._RetryRequestSoon = function() retried = retried + 1 end
    check(b.SF:ResetAllLootHelperSettings(), "everything is reset")
    Drain(world, b)
    check(b.SF.lootHelperDB.profiles[profileId] == nil, "the import does not restore the profile")
    equal(b.SF.lootHelperDB.activeProfileId, nil, "or select it")
    equal(HeldCount(b, profileId), 0, "and no capture is left")
    check(not b.Sync:IsProfileImporting(profileId), "the import is released")
    check(state.requests.r1 == nil and retried == 0, "its request is closed, not retried")
    state.requests = {}
    b.Sync:HandleProfileSnapshot(OWNER,
        { sessionId = "s1", profileId = profileId, snapshot = Wire(a:Profile():ExportSnapshot()) })
    Drain(world, b)
    check(b.SF.lootHelperDB.profiles[profileId] ~= nil, "a profile received afterwards is stored")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- The settings-wide reset cancels pending imports too.
do
    local world = H.NewWorld()
    local peer = world:Peer(OWNER)
    local store = assert(loadfile("SpectrumFederation/modules/Settings/Store.lua"))
    setfenv(store, peer.env)
    store("SpectrumFederation", peer.SF)
    peer.SF.SettingsSchema = { DEFAULTS = { lootHelper = { profiles = { Default = {} } } } }
    peer.SF.SettingsStore.db = { lootHelper = { profiles = {} } }
    peer.SF.SettingsStore.charDb = {}
    peer.Sync.importing = { p_pending = { rows = {} } }
    check(peer.SF.SettingsStore:ResetAll(), "all settings are reset")
    check(peer.Sync.importing.p_pending.discarded, "and a pending import is cancelled")
end

-- 8. Captures seen while the session profile is not here -----------------------

-- Awards and bonus rolls after Reset All, through the RC integration: during the
-- cancelled build, after it is released, and across a reload.
do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer(ADMIN)
    a:CreateProfile("Join", MEMBERS)
    a:Profile():AddAdminMemberId(ADMIN, {})
    for i = 1, 300 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], true)
    end
    local profileId = a.profileId
    local chunk = assert(loadfile("SpectrumFederation_RCLootCouncilIntegration/Integration.lua"))
    setfenv(chunk, b.env)
    b.env.SpectrumFederation = b.SF
    local ns = {}
    chunk("SpectrumFederation_RCLootCouncilIntegration", ns)
    local RC = ns.RCLootCouncilIntegration

    local state = b.Sync.state
    local function Join()
        b.profileId = profileId
        state = b.Sync.state
        state.active, state.sessionId, state.profileId, state.coordinator = true, "s1", profileId, OWNER
    end
    local function Receive()
        b.Sync:HandleProfileSnapshot(OWNER,
            { sessionId = "s1", profileId = profileId, snapshot = Wire(a:Profile():ExportSnapshot()) })
    end
    local serial = 0
    local function Roll(bonus)
        serial = serial + 1
        world.now = world.now + 1
        local history = b:History(math.floor(world.now) .. "-" .. serial, "Charlie-Garona", 30000 + serial)
        if bonus then
            history.responseID = "BONUS_ROLL"
            return b.SF.LootLog.BuildBonusRollCanonical(ADMIN, "Charlie-Garona", history)
        end
        return b.SF.LootLog.BuildRCLootCouncilCanonical(ADMIN, "Charlie-Garona", history)
    end
    local function Rows(awardKey)
        local count = 0
        local types = b.SF.LootLogEventTypes
        for _, row in ipairs(b:Profile()._lootLogs) do
            local kind = row:GetEventType()
            if (kind == types.RC_LOOT_COUNCIL or kind == types.BONUS_ROLL) and row:GetEventData().awardKey == awardKey then
                count = count + 1
            end
        end
        return count
    end

    Join()
    FakeClock(b, 0.9)
    Receive()
    local before = Roll()
    equal(RC.ProcessCanonicalAward(before, "test"), "held", "a capture during the first import is held")
    check(b.SF:ResetAllLootHelperSettings(), "everything is reset")
    equal(HeldCount(b, profileId), 0, "including that capture")

    check(b.Sync:IsProfileImporting(profileId), "the cancelled build is still running")
    local during, duringBonus = Roll(), Roll(true)
    equal(RC.ProcessCanonicalAward(during, "test"), "held", "an award during the cancelled build is held")
    equal(RC.ProcessBonusRoll(duringBonus, "test"), "held", "and a bonus roll")
    Drain(world, b)
    check(b:Profile() == nil and not b.Sync:IsProfileImporting(profileId), "the build is released, nothing stored")

    local after, afterBonus = Roll(), Roll(true)
    equal(RC.ProcessCanonicalAward(after, "test"), "held", "an award before the profile returns is held")
    equal(RC.ProcessBonusRoll(afterBonus, "test"), "held", "and a bonus roll")
    equal(RC.ProcessCanonicalAward(during, "again"), "held", "a repeated delivery is taken")
    equal(HeldCount(b, profileId), 4, "and saved once")

    b:Reload()
    equal(RC.ProcessCanonicalAward(Roll(), "test"), "no_session", "nothing is taken without a session")
    equal(HeldCount(b, profileId), 4, "saved captures survive a reload")

    Join()
    Receive()
    Drain(world, b)
    check(b:Profile() ~= nil, "the profile returns")
    equal(HeldCount(b, profileId), 4, "and the captures wait for the history check")
    assert(a.Sync:StartSession(profileId))
    Beat(world, b)
    equal(HeldCount(b, profileId), 0, "then they are recorded")
    for _, canonical in ipairs({ during, duringBonus, after, afterBonus }) do
        equal(Rows(canonical.awardKey), 1, "once each")
    end
    equal(Rows(before.awardKey), 0, "what was cleared stays cleared")
    RC.ProcessCanonicalAward(after, "late")
    RC.ProcessBonusRoll(afterBonus, "late")
    equal(Rows(after.awardKey) + Rows(afterBonus.awardKey), 2, "a late repeat adds nothing")

    -- Deleting the session profile: later captures wait for it the same way.
    check(b.SF:DeleteLootHelperProfile(profileId), "the session profile is deleted")
    local deleted = Roll()
    equal(RC.ProcessCanonicalAward(deleted, "test"), "held", "an award after deletion is held")
    b.Sync:_ResetSessionState("ended")
    equal(RC.ProcessCanonicalAward(Roll(), "test"), "no_session", "and none once the session has ended")
    equal(HeldCount(b, profileId), 1, "only the one seen during it")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- 9. Live gear edits keep causal order and the roster -------------------------

-- Two admins and a viewer. The admin's name sorts before the owner's, so within
-- one second CompareLogs puts the admin's later edit first.
local function GearRaid()
    local world = H.NewWorld()
    local a, b, c = world:Peer(OWNER), world:Peer(ADMIN), world:Peer("Zulu-Garona")
    a:CreateProfile("Gear", MEMBERS)
    a:Profile():AddAdminMemberId(ADMIN, {})
    -- Linked characters: their gear rows record what the writer had seen.
    assert(a:Profile():LinkCharacters("Charlie-Garona", "Delta-Garona"))
    b:ImportFrom(a)
    c:ImportFrom(a)
    for _, peer in ipairs({ a, b, c }) do
        Settle(world, peer)
    end
    local function Toggle(peer, member, slot)
        check(peer:Profile():getMemberByID(member):ToggleEquipment(slot, { profile = peer:Profile() }),
            "gear edit by " .. peer.id .. " on " .. slot)
        Settle(world, peer)
        local rows = peer:Profile()._lootLogs
        for i = #rows, 1, -1 do
            local row = rows[i]
            local data = row:GetEventData()
            if row:GetEventType() == "ARMOR_CHANGE" and data.slot == slot and data.member == member
                and row:GetAuthor() == peer.id
            then
                return row
            end
        end
    end
    local function Receive(peer, row)
        peer:Profile():AddLootLog(peer.SF.LootLog.FromTable(Wire(row:ToTable())),
            { skipPermission = true, skipBroadcast = true })
        Settle(world, peer)
    end
    return world, a, b, c, Toggle, Receive
end

-- Same-second edits, then a later ordinary one: the earlier order holds.
do
    local world, a, b, c, Toggle, Receive = GearRaid()
    local who = "Charlie-Garona"
    for _, case in ipairs({ { slot = "Head", state = true }, { slot = "Back", state = false } }) do
        -- Head: clear, then use. Back: use, then clear.
        world.now = math.floor(world.now) + 1
        if case.slot == "Head" then
            local setup = Toggle(a, who, case.slot)
            Receive(b, setup)
            Receive(c, setup)
            world.now = world.now + 1
        end
        local first = Toggle(a, who, case.slot)
        Receive(b, first)
        local second = Toggle(b, who, case.slot)
        equal(second:GetTimestamp(), first:GetTimestamp(), "both are written in one second")
        Receive(c, first)
        Receive(c, second)
        world.now = world.now + 5
        local later = Toggle(a, who, case.slot == "Head" and "Chest" or "Belt")
        Receive(c, later)
        equal(c:Profile():getMemberByID(who).armor[case.slot], case.state, case.slot .. " keeps the later edit")
        CheckMatchesReference(c, "a later edit keeps the order of same-second " .. case.slot .. " edits")
    end
    -- An ordinary edit still applies without a replay.
    world.now = world.now + 5
    local row = Toggle(a, who, "Hands")
    local replays = c.SF.LootHelperIdentity.replayCount
    Receive(c, row)
    equal(c.SF.LootHelperIdentity.replayCount, replays, "an ordinary gear edit is applied directly")
    CheckMatchesReference(c, "and matches replay")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- The clear arrives before the same-second use it answered.
do
    local world, a, b, c, Toggle, Receive = GearRaid()
    local who = "Charlie-Garona"
    world.now = math.floor(world.now) + 1
    local use = Toggle(a, who, "Neck")
    Receive(b, use)
    local clear = Toggle(b, who, "Neck")
    equal(clear:GetTimestamp(), use:GetTimestamp(), "both are written in one second")
    Receive(c, clear)
    Receive(c, use)
    equal(c:Profile():getMemberByID(who).armor.Neck, false, "the clear is not undone by what it answered")
    CheckMatchesReference(c, "out of causal order arrival matches replay")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A raider added on the writer: the viewer gets the roster replay would give.
do
    local world, a, b, c, Toggle, Receive = GearRaid()
    local raider, other = "Foxtrot-Garona", "Golf-Garona"
    for _, id in ipairs({ raider, other }) do
        assert(a:Profile():AddMember(a.SF.Member.new(id, "member", "WARRIOR")))
    end
    Settle(world, a)
    world.now = world.now + 2
    Receive(c, Toggle(a, raider, "Head"))
    local seen = c:Profile():getMemberByID(raider)
    check(seen ~= nil and seen.armor.Head == true, "the raider and the used slot are shown")
    assert(a:Profile():SetMemberSpec(other, 71))
    Settle(world, a)
    local rows = a:Profile()._lootLogs
    Receive(c, rows[#rows])
    check(c:Profile():getMemberByID(other) ~= nil, "as is a raider first named by a specialization")
    equal(#c:Profile()._members, #a:Profile()._members, "and nobody else is added")
    CheckMatchesReference(c, "the roster view matches replay")
    equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
end

-- A first import is published only while its snapshot would still be accepted.
for _, case in ipairs({
    { name = "nothing changes", stored = true, change = function() end },
    { name = "the sender is no longer the coordinator",
        change = function(state) state.coordinator = "Delta-Garona" end },
    { name = "the session changes", change = function(state) state.sessionId = "s2" end },
    { name = "the session ends", change = function(state) state.active = false end },
    { name = "the request is dropped", change = function(state) state.requests = {} end },
}) do
    local world = H.NewWorld()
    local a, b = world:Peer(OWNER), world:Peer("Bravo-Garona")
    a:CreateProfile("Join", MEMBERS)
    for i = 1, 300 do
        world.now = world.now + 1
        Points(a, MEMBERS[i % #MEMBERS + 1], true)
    end
    local profileId = a.profileId
    b.profileId = profileId
    local state = b.Sync.state
    state.active, state.sessionId, state.profileId, state.coordinator = true, "s1", profileId, OWNER
    state.requests = { r1 = { id = "r1", kind = "NEED_PROFILE" } }
    local retried = 0
    b.Sync._RetryRequestSoon = function() retried = retried + 1 end
    FakeClock(b, 0.9)
    b.Sync:HandleProfileSnapshot(OWNER, { sessionId = "s1", requestId = "r1", profileId = profileId,
        snapshot = Wire(a:Profile():ExportSnapshot()) })
    check(b.Sync:IsProfileImporting(profileId), case.name .. ": the import spans frames")
    b.Sync:HoldCapture(profileId, "award", Capture(b, "901-1", OWNER, "Charlie-Garona"))
    local request = state.requests.r1
    case.change(state)
    Drain(world, b)
    equal(b.SF.lootHelperDB.profiles[profileId] ~= nil, case.stored == true,
        case.name .. ": published only if still admitted")
    check(not b.Sync:IsProfileImporting(profileId), case.name .. ": the import is released")
    if not case.stored then
        equal(HeldCount(b, profileId), 1, case.name .. ": a saved capture waits for the profile")
        if state.requests.r1 == request then
            equal(retried, 1, case.name .. ": the pending request is retried")
        end
    end
    equal(#world.errors, 0, case.name .. ": no errors: " .. tostring(world.errors[1]))
end

-- 10. A row that arrives after another row has already observed it: however it
-- is stored, the view ends up equal to full replay.
do
    local THIRD, WHO = "Yankee-Garona", "Charlie-Garona"

    local function Raid()
        local world = H.NewWorld()
        local a, b, d, c = world:Peer(OWNER), world:Peer(ADMIN), world:Peer(THIRD), world:Peer("Zulu-Garona")
        local roster = { THIRD }
        for _, id in ipairs(MEMBERS) do roster[#roster + 1] = id end
        a:CreateProfile("Order", roster)
        a:Profile():AddAdminMemberId(ADMIN, {})
        a:Profile():AddAdminMemberId(THIRD, {})
        assert(a:Profile():LinkCharacters(WHO, "Delta-Garona"))
        for _, peer in ipairs({ b, d, c }) do peer:ImportFrom(a) end
        for _, peer in ipairs({ a, b, d, c }) do Settle(world, peer) end
        return world, a, b, d, c
    end
    local function Newest(peer)
        local rows = peer:Profile()._lootLogs
        for i = #rows, 1, -1 do
            if rows[i]:GetAuthor() == peer.id then return rows[i] end
        end
    end
    local function Toggle(world, peer, slot)
        check(peer:Profile():getMemberByID(WHO):ToggleEquipment(slot, { profile = peer:Profile() }),
            "gear edit by " .. peer.id .. " on " .. slot)
        Settle(world, peer)
        return Newest(peer)
    end
    local function Give(world, peer, row, how)
        local copy = Wire(row:ToTable())
        if how == "catch-up" then
            peer:Profile():MergeLogTables({ copy })
        else
            peer:Profile():AddLootLog(peer.SF.LootLog.FromTable(copy), { skipPermission = true, skipBroadcast = true })
        end
        Settle(world, peer)
    end
    local function Row(peer, eventType, data)
        local SF = peer.SF
        local row = assert(SF.LootLog.new(SF.LootLogEventTypes[eventType], data,
            { profile = peer:Profile(), author = peer.id, skipPermission = true }), "row " .. eventType)
        assert(peer:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true }))
        return row
    end
    local WRITE = {
        ["point name"] = function(peer)
            return Row(peer, "POINT_NAME_CHANGE", { oldName = "Points", newName = "Tokens" })
        end,
        ["safe mode"] = function(peer)
            return Row(peer, "SAFEMODE_CHANGE", { enabled = true })
        end,
        ["points"] = function(peer)
            return Row(peer, "POINT_CHANGE", { member = "Echo-Garona", amount = 1,
                change = peer.SF.LootLogPointChangeTypes.INCREMENT })
        end,
    }
    -- A third admin writes a row and Alpha sees it. In one second the owner
    -- clears Head and Alpha marks it used. The viewer gets both edits first.
    local function Concurrent(world, a, b, d, c, kind)
        world.now = math.floor(world.now) + 1
        Give(world, c, Toggle(world, a, "Head"))
        world.now = world.now + 5
        local missed = WRITE[kind](d)
        Settle(world, d)
        Give(world, b, missed)
        local clear = Toggle(world, a, "Head")
        local use = Toggle(world, b, "Head")
        equal(use:GetTimestamp(), clear:GetTimestamp(), kind .. ": both edits are written in one second")
        return missed, clear, use
    end
    local function Head(peer)
        return peer:Profile():getMemberByID(WHO).armor.Head
    end
    local function Parity(peer, label)
        check(not peer.SF.LootDerivation.IsStale(peer:Profile()), label .. ": the view is current")
        equal(Head(peer), Reference(peer).armor[WHO].Head, label .. ": Head matches full replay")
        CheckMatchesReference(peer, label .. ": everything matches full replay")
    end
    local function LaterEdit(world, a, c, label)
        world.now = world.now + 5
        Give(world, c, Toggle(world, a, "Chest"))
        Parity(c, label .. ", after a later edit")
        equal(Head(c), true, label .. ": the later writer's use of Head stands")
    end

    for _, case in ipairs({ { "point name", "live" }, { "point name", "catch-up" },
        { "safe mode", "live" }, { "points", "live" } })
    do
        local kind, how = case[1], case[2]
        local label = "a missed " .. kind .. " row, " .. how
        local world, a, b, d, c = Raid()
        local missed, clear, use = Concurrent(world, a, b, d, c, kind)
        Give(world, c, clear, how)
        Give(world, c, use, how)
        Give(world, c, missed, how)
        Parity(c, label .. ", on arrival")
        LaterEdit(world, a, c, label)
        -- Rows that arrive in order replay nothing.
        local replays = c.SF.LootHelperIdentity.replayCount
        world.now = world.now + 1
        Give(world, c, WRITE["point name"](d))
        world.now = world.now + 1
        Give(world, c, WRITE["points"](d))
        equal(c.SF.LootHelperIdentity.replayCount, replays, label .. ": rows in order replay nothing")
        CheckMatchesReference(c, label .. ": and still match replay")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A saved and reloaded view.
    do
        local function Plain(value, seen)
            if type(value) ~= "table" then return value end
            seen = seen or {}
            if seen[value] then return seen[value] end
            local out = {}
            seen[value] = out
            for k, v in pairs(value) do out[Plain(k, seen)] = Plain(v, seen) end
            return out
        end
        local function Reload(world, peer)
            local SF = peer.SF
            SF.lootHelperDB.profiles = Plain(SF.lootHelperDB.profiles)
            SF:RehydrateLootHelperDB()
            Settle(world, peer)
        end
        local world, a, b, d, c = Raid()
        local missed, clear, use = Concurrent(world, a, b, d, c, "point name")
        Give(world, c, clear)
        Give(world, c, use)
        local Identity = c.SF.LootHelperIdentity
        local replays = Identity.replayCount
        Reload(world, c)
        equal(Identity.replayCount, replays, "a view saved with its order record is reused as it is")
        Give(world, c, missed)
        Parity(c, "a missed row after a reload")
        LaterEdit(world, a, c, "after a reload")

        -- A view saved without the record is recalculated, once.
        c:Profile()._identityProjection.frontier = nil
        local full, build = 0, Identity.ApplyToProfileMembers
        Identity.ApplyToProfileMembers = function(...)
            full = full + 1
            return build(...)
        end
        FakeClock(c, 1)
        Reload(world, c)
        equal(full, 1, "a view without its order record is recalculated at load")
        Reload(world, c)
        equal(full, 1, "and only once")
        Identity.ApplyToProfileMembers = build
        NoClock(c)
        Parity(c, "the recalculated view")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A stored row swapped for a different one with the same id.
    do
        local world, a, b, d, c = Raid()
        local missed, clear, use = Concurrent(world, a, b, d, c, "point name")
        for _, row in ipairs({ clear, use, missed }) do Give(world, c, row) end
        local swapped = Wire(missed:ToTable())
        swapped._data.newName = "Gems"
        swapped._fingerprint = nil
        local replays = c.SF.LootHelperIdentity.replayCount
        local _, details = c:Profile():MergeLogTables({ swapped }, { allowReplaceExisting = true })
        Settle(world, c)
        equal(details and details.replaced, 1, "the row is swapped")
        check(c.SF.LootHelperIdentity.replayCount > replays, "a swapped row recalculates the view")
        Parity(c, "after a swapped row")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- Rows that keep arriving while the recalculation runs.
    do
        local world, a, b, d, c = Raid()
        local missed, clear, use = Concurrent(world, a, b, d, c, "point name")
        Give(world, c, clear)
        Give(world, c, use)
        local profile, Identity = c:Profile(), c.SF.LootHelperIdentity
        local admins = table.concat(profile._adminUsers, ",")
        -- Full recalculations only: relationship questions meanwhile are
        -- answered by a replay of the relationship rows alone.
        local full, build = 0, Identity.ApplyToProfileMembers
        Identity.ApplyToProfileMembers = function(...)
            full = full + 1
            return build(...)
        end
        FakeClock(c, 1)
        -- A catch-up batch brings the missed row, then the handler rebuilds.
        profile:MergeLogTables({ Wire(missed:ToTable()) })
        c.Sync:RebuildProfile(c.profileId, "auth_logs")
        for _ = 1, 3 do Frame(world) end
        check(c.SF.LootDerivation.IsStale(profile) and not c.SF.LootJobs.IsIdle(), "the view is being recalculated")
        check(profile:AreSameIdentity(WHO, "Delta-Garona"), "links are still answered meanwhile")
        equal(table.concat(profile._adminUsers, ","), admins, "admins are unchanged meanwhile")
        for i, slot in ipairs({ "Chest", "Back", "Neck" }) do
            world.now = world.now + 1
            local edit = a:Profile():getMemberByID(WHO)
            check(edit:ToggleEquipment(slot, { profile = a:Profile() }), "a later edit of " .. slot)
            local row = Newest(a)
            local copy = Wire(row:ToTable())
            if i == 2 then
                profile:MergeLogTables({ copy })
            else
                profile:AddLootLog(c.SF.LootLog.FromTable(copy), { skipPermission = true, skipBroadcast = true })
            end
            Frame(world)
        end
        Settle(world, c)
        equal(full, 1, "rows that arrive meanwhile do not restart it")
        Identity.ApplyToProfileMembers = build
        NoClock(c)
        Parity(c, "after rows arrived during the recalculation")
        equal(table.concat(profile._adminUsers, ","), admins, "and admins still match")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end
end

-- 11. A first import is ready only once its held work is in ---------------------

do
    local MEMBER, HELPER = "Bravo-Garona", "Charlie-Garona"

    -- A member imports for the first time; rows from the owner, ending with a
    -- new helper's grant, arrive while the profile is built.
    local function Joining(opts)
        opts = opts or {}
        local world = H.NewWorld()
        local a, b = world:Peer(OWNER), world:Peer(MEMBER)
        a:CreateProfile("Join", MEMBERS, { MEMBER })
        local j = { world = world, owner = a, member = b, profileId = a.profileId, applied = {}, delivered = {} }
        b.profileId = a.profileId
        b.Sync.state.active, b.Sync.state.sessionId = true, "s1"
        b.Sync.state.profileId, b.Sync.state.coordinator = a.profileId, OWNER
        if opts.coordinator then
            b.Sync.state.coordinator, b.Sync.state.isCoordinator = MEMBER, true
        end
        FakeClock(b, 0.9)

        function j.Row(eventType, data)
            world.now = world.now + 1
            local row = a.SF.LootLog.new(eventType, data, { profile = a:Profile(), skipPermission = true })
            a:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true })
            return Wire(row:ToTable())
        end
        function j.PointRow()
            local data = a.SF.LootLog.GetEventDataTemplate(a.SF.LootLogEventTypes.POINT_CHANGE)
            data.member, data.change = MEMBERS[2], a.SF.LootLogPointChangeTypes.INCREMENT
            data.amount = 1
            return j.Row(a.SF.LootLogEventTypes.POINT_CHANGE, data)
        end
        function j.Deliver(sender, log)
            j.delivered[#j.delivered + 1] = log._id
            b.Sync:HandleNewLog(sender, { sessionId = "s1", profileId = a.profileId, log = log })
        end

        local handle = b.Sync.HandleNewLog
        b.Sync.HandleNewLog = function(self, sender, payload)
            local record = self.importing and self.importing[payload.profileId]
            if record and record.releasing then
                j.applied[#j.applied + 1] = payload.log._id
            end
            return handle(self, sender, payload)
        end

        local snapshot = Wire(a:Profile():ExportSnapshot())
        local profile = assert(b.Sync:CreateProfileFromMeta(snapshot.meta))
        b.Sync:ImportProfileInSlices(profile, snapshot, { allowUnknownEventType = true }, function(ok)
            j.stored = ok
            -- The snapshot handler stores nothing from a cancelled build.
            if not ok then return end
            b.SF.lootHelperDB.profiles[a.profileId] = profile
            b.SF:SetActiveProfileById(a.profileId)
            b.Sync:RebuildProfile(a.profileId, "profile_snapshot_new")
        end)
        j.record = b.Sync.importing[a.profileId]
        for _ = 1, 12 do j.Deliver(OWNER, j.PointRow()) end
        j.Deliver(OWNER, j.Row(a.SF.LootLogEventTypes.ADMIN_ADDED, { member = HELPER }))
        if opts.building then
            opts.building(j)
            return j
        end
        local frames = 0
        while not j.stored do
            Frame(world)
            frames = frames + 1
            assert(frames < 10000, "the import does not land")
        end
        return j
    end

    local function Releasing(j)
        return j.member.Sync:IsProfileImporting(j.profileId)
    end

    local function Updating(j)
        return j.member.SF.LootDerivation.IsUpdating(j.member:Profile())
    end

    local function ToggleHead(j)
        local profile = j.member:Profile()
        return profile:getMemberByID(MEMBERS[2]):ToggleEquipment("Head", { profile = profile })
    end

    local function Stored(j, log)
        return j.member:Profile()._logIndex[log._id] ~= nil
    end

    -- The owner's session runs, and the member syncs with it.
    local function Rejoin(j)
        assert(j.owner.Sync:StartSession(j.profileId))
        Beat(j.world, j.member)
    end

    local function AwardCapture(j)
        local canonical = Capture(j.member, math.floor(j.world.now) .. "-11", MEMBER, "Delta-Garona")
        check(j.member.Sync:HoldCapture(j.profileId, "award", canonical), "a capture during release is saved")
        return canonical.awardKey
    end

    local function Plain(value, seen)
        if type(value) ~= "table" then return value end
        seen = seen or {}
        if seen[value] then return seen[value] end
        local out = {}
        seen[value] = out
        for k, v in pairs(value) do out[Plain(k, seen)] = Plain(v, seen) end
        return out
    end

    -- Ordinary completion.
    do
        local j = Joining()
        check(Releasing(j), "the held rows are released over several frames")
        check(Updating(j), "the stored profile is updating until they are in")
        check(not ToggleHead(j), "so a gear change waits, as for any update")
        local mine = j.member:Profile()
        check(mine:getMemberByID(MEMBERS[3]):IncrementPoints({ profile = mine }) ~= false,
            "the member's own admin award is taken during release")
        -- The helper's own award, while their grant is still queued.
        j.member.Sync.MAX_HELD_ROWS = #j.record.rows
        Frame(j.world)
        check(Releasing(j) and (j.record.applied or 0) > 0, "part of the queue is applied")
        local fromHelper = j.PointRow()
        j.Deliver(HELPER, fromHelper)
        check(not Stored(j, fromHelper), "a later row waits behind the held ones")
        local key = AwardCapture(j)
        Drain(j.world, j.member)
        check(not Releasing(j) and not Updating(j), "the profile is ready once the queue is in")
        check(Stored(j, fromHelper), "the new helper's row is accepted after their grant")
        equal(table.concat(j.applied, " "), table.concat(j.delivered, " "), "rows are applied in arrival order")
        equal(j.member:Profile():GetRCAwardLogId(key), nil, "the capture waits for the history check")
        equal(HeldCount(j.member, j.profileId), 1, "still saved")
        equal(j.member:Profile():getMemberByID(MEMBERS[3]):GetPointBalance(),
            j.owner:Profile():getMemberByID(MEMBERS[3]):GetPointBalance() + 1,
            "the member's own award during release is kept")
        check(ToggleHead(j), "gear changes work again")
        local after = j.PointRow()
        j.Deliver(OWNER, after)
        check(Stored(j, after), "later rows apply at once")
        Rejoin(j)
        check(j.member:Profile():GetRCAwardLogId(key) ~= nil, "the capture is recorded once synced")
        equal(HeldCount(j.member, j.profileId), 0, "and no longer held")
        equal(#j.world.errors, 0, "no errors: " .. tostring(j.world.errors[1]))
    end

    -- The session ends while the queue is being released.
    do
        local j = Joining()
        local queued = j.PointRow()
        j.Deliver(OWNER, queued)
        local key = AwardCapture(j)
        j.member.Sync:_ResetSessionState("test_session_end")
        Drain(j.world, j.member)
        check(not Releasing(j) and not Updating(j), "the profile is not left updating")
        check(j.member:Profile() ~= nil, "it stays stored")
        check(not Stored(j, queued), "rows of the ended session are left to catch-up")
        equal(j.member:Profile():GetRCAwardLogId(key), nil, "and nothing saved is recorded without a session")
        Rejoin(j)
        check(Stored(j, queued), "the next session catches the row up")
        check(j.member:Profile():GetRCAwardLogId(key) ~= nil, "and then the saved capture is recorded")
        equal(#j.world.errors, 0, "no errors: " .. tostring(j.world.errors[1]))
    end

    -- A /reload while the queue is being released: only saved variables survive.
    do
        local j = Joining()
        local queued = j.PointRow()
        j.Deliver(OWNER, queued)
        local key = AwardCapture(j)
        check(Releasing(j), "the reload comes during release")

        local world = H.NewWorld()
        world.now = j.world.now
        local again = world:Peer(MEMBER)
        again.profileId = j.profileId
        again.SF.lootHelperDB = Plain(j.member.SF.lootHelperDB)
        again.SF:RehydrateLootHelperDB()
        Drain(world, again)
        check(not again.Sync:IsProfileImporting(j.profileId)
            and not again.SF.LootDerivation.IsUpdating(again:Profile()), "the saved profile loads ready")
        check(again:Profile()._logIndex[queued._id] == nil, "rows held in memory are left to catch-up")
        equal(again:Profile():GetRCAwardLogId(key), nil, "a reload or login alone records nothing")
        Host(world, j.owner, j.profileId)
        Beat(world, again)
        check(again:Profile():GetRCAwardLogId(key) ~= nil, "the saved capture is recorded once synced")
        equal(HeldCount(again, j.profileId), 0, "once")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- An RC award, a bonus roll and an award stored the old way as a bonus
    -- roll, recorded by the owner and broadcast. All are numbered 0, so catch-up
    -- never asks for them.
    local function Broadcast(j, sender)
        local a = j.owner
        local sent = {}
        local function Send(kind, key)
            local profile = a:Profile()
            local row = profile._logById[profile:GetRCAwardLogId(key) or key]
            sent[#sent + 1] = { kind = kind, key = key, log = Wire(row:ToTable()) }
            j.member.Sync:HandleNewLog(sender or OWNER, { sessionId = "s1", profileId = j.profileId, log = sent[#sent].log })
        end
        j.world.now = j.world.now + 1
        local award = Capture(a, math.floor(j.world.now) .. "-21", OWNER, "Delta-Garona")
        assert(a:Profile():TryAddRCLootCouncilAward(award))
        Send("RC_LOOT_COUNCIL", award.awardKey)

        j.world.now = j.world.now + 1
        local history = a:History(math.floor(j.world.now) .. "-22", "Delta-Garona", 30002, { responseID = "BONUS_ROLL" })
        local bonus = a.SF.LootLog.BuildBonusRollCanonical(OWNER, "Delta-Garona", history)
        assert(a:Profile():TryAddBonusRoll(bonus))
        Send("BONUS_ROLL", bonus.awardKey)

        j.world.now = j.world.now + 1
        local old = Capture(a, math.floor(j.world.now) .. "-23", OWNER, "Delta-Garona")
        old.responseId = "BONUS_ROLL"
        local row = a.SF.LootLog.new(a.SF.LootLogEventTypes.RC_LOOT_COUNCIL,
            a.SF.LootLog.BuildRCLootCouncilEventData(old), { profile = a:Profile(), author = OWNER,
                timestamp = old.timestamp, externalId = old.awardKey, counter = 0, skipPermission = true })
        assert(a:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true }))
        Send("RC_LOOT_COUNCIL", old.awardKey)
        sent[#sent].rcAwardId = old.rcAwardId
        return sent
    end

    local function Times(peer, sent)
        local out = {}
        for i = 1, #sent do
            local key = sent[i].key
            out[i] = #peer:Rows(sent[i].kind, function(data) return data.awardKey == key end)
        end
        return table.concat(out, " ")
    end

    local function Reload(j)
        local world = H.NewWorld()
        world.now = j.world.now
        local again = world:Peer(MEMBER)
        again.profileId = j.profileId
        again.SF.lootHelperDB = Plain(j.member.SF.lootHelperDB)
        again.SF:RehydrateLootHelperDB()
        return world, again
    end

    local function Settled(world, peer, sent, label)
        equal(Times(peer, sent), "1 1 1", label .. ": each award is in history once")
        equal(#peer:Rows("BONUS_ROLL", function(data) return data.rcAwardId == sent[3].rcAwardId end), 1,
            label .. ": the old-style bonus roll is normalized once")
        equal(HeldCount(peer, sent.profileId), 0, label .. ": and nothing is left saved")
        equal(#peer.printed, 0, label .. ": nothing in chat: " .. tostring(peer.printed[1]))
        equal(#world.errors, 0, label .. ": no errors: " .. tostring(world.errors[1]))
    end

    local function Sent(j, sender)
        local sent = Broadcast(j, sender)
        sent.profileId = j.profileId
        return sent
    end

    -- Received awards: the queue is released as usual.
    do
        local j = Joining()
        local sent = Sent(j)
        Drain(j.world, j.member)
        Settled(j.world, j.member, sent, "completion")
    end

    -- The session ends before the queue reaches them.
    do
        local j = Joining()
        local sent = Sent(j)
        j.member.Sync:_ResetSessionState("test_session_end")
        Drain(j.world, j.member)
        check(not Releasing(j) and not Updating(j), "session end: the profile is ready")
        equal(Times(j.member, sent), "0 0 0", "session end: they wait for the next sync")
        equal(HeldCount(j.member, j.profileId), 3, "session end: saved meanwhile")
        Rejoin(j)
        Settled(j.world, j.member, sent, "session end")
    end

    -- A /reload before the queue reaches them.
    do
        local j = Joining()
        local sent = Sent(j)
        local world, again = Reload(j)
        Drain(world, again)
        equal(HeldCount(again, j.profileId), 3, "reload: saved until synced")
        Host(world, j.owner, j.profileId)
        Beat(world, again)
        Settled(world, again, sent, "reload")
    end

    -- A /reload while the profile is still being built. They stay saved until
    -- the profile arrives, here without them.
    do
        local early
        local j = Joining({ building = function(joining)
            local snapshot = Wire(joining.owner:Profile():ExportSnapshot())
            early = Sent(joining)
            early.snapshot = snapshot
        end })
        local world, again = Reload(j)
        Drain(world, again)
        equal(HeldCount(again, j.profileId), 3, "build reload: saved until there is a profile")
        local profile = assert(again.Sync:CreateProfileFromMeta(early.snapshot.meta))
        assert(profile:ImportSnapshot(early.snapshot, { allowUnknownEventType = true }))
        again.SF.lootHelperDB.profiles[j.profileId] = profile
        again.SF:SetActiveProfileById(j.profileId)
        Host(world, j.owner, j.profileId)
        Beat(world, again)
        Settled(world, again, early, "build reload")
    end

    -- An award past the queue's limit is still saved.
    do
        local j = Joining()
        j.member.Sync.MAX_HELD_ROWS = #j.record.rows
        local sent = Sent(j)
        Drain(j.world, j.member)
        Rejoin(j)
        Settled(j.world, j.member, sent, "full queue")
    end

    -- The member's own capture of an award that is also received.
    do
        local j = Joining()
        local id = math.floor(j.world.now) .. "-25"
        local mine = Capture(j.member, id, OWNER, "Delta-Garona")
        local history = j.owner:History(id, "Delta-Garona", 30001)
        local theirs = j.owner.SF.LootLog.BuildRCLootCouncilCanonical(OWNER, "Delta-Garona", history)
        equal(theirs.awardKey, mine.awardKey, "both: one award")
        assert(j.member.Sync:HoldCapture(j.profileId, "award", mine))
        assert(j.owner:Profile():TryAddRCLootCouncilAward(theirs))
        local row = j.owner:Profile()._logById[j.owner:Profile():GetRCAwardLogId(theirs.awardKey)]
        j.Deliver(OWNER, Wire(row:ToTable()))
        local world, again = Reload(j)
        Host(world, j.owner, j.profileId)
        Beat(world, again)
        equal(#again:Rows("RC_LOOT_COUNCIL", function(data) return data.awardKey == mine.awardKey end), 1,
            "both: recorded once")
        equal(HeldCount(again, j.profileId), 0, "both: and nothing is left saved")
    end

    -- Applied from the saved copy by the session's coordinator: it decides the
    -- BiS outcome, once and without a notice.
    do
        local j = Joining({ coordinator = true })
        j.member.Sync.MAX_HELD_ROWS = #j.record.rows
        local sent = Sent(j)
        Drain(j.world, j.member)
        assert(j.member.Sync:StartSession(j.profileId))
        Beat(j.world, j.member)
        local outcome, count = j.member:OutcomeFor(sent[1].key)
        check(outcome ~= nil, "coordinator: the outcome is decided")
        equal(count, 1, "coordinator: once")
        Settled(j.world, j.member, sent, "coordinator")
    end

    -- Deleting the profile discards them with it.
    do
        local j = Joining()
        local sent = Sent(j)
        j.member.SF:DiscardHeldProfileWork(j.profileId)
        Drain(j.world, j.member)
        Rejoin(j)
        equal(HeldCount(j.member, j.profileId), 0, "deletion: nothing stays saved")
        equal(Times(j.member, sent), "0 0 0", "deletion: and nothing is applied")
    end

    -- Reset All during a first import. What was queued is cleared; awards that
    -- arrive afterwards are kept, both while the cancelled build still runs and
    -- after it, until the profile is received again.
    do
        local snapshot, cleared, building, waiting, mine
        local j = Joining({ building = function(joining)
            snapshot = Wire(joining.owner:Profile():ExportSnapshot())
            cleared = Sent(joining)
            equal(HeldCount(joining.member, joining.profileId), 3, "reset: queued awards are saved")
            joining.member.SF:ResetAllLootHelperSettings()
            equal(HeldCount(joining.member, joining.profileId), 0, "reset: and the reset clears them")
            building = Sent(joining)
        end })
        Drain(j.world, j.member)
        check(not Releasing(j) and j.member:Profile() == nil, "reset: the cancelled build stores nothing")
        waiting = Sent(j)
        mine = Capture(j.member, math.floor(j.world.now) .. "-31", MEMBER, "Delta-Garona")
        check(j.member.Sync:HoldCapture(j.profileId, "award", mine), "reset: an own capture is saved as before")
        equal(HeldCount(j.member, j.profileId), 7, "reset: everything received afterwards is saved")

        local profile = assert(j.member.Sync:CreateProfileFromMeta(snapshot.meta))
        assert(profile:ImportSnapshot(snapshot, { allowUnknownEventType = true }))
        j.member.SF.lootHelperDB.profiles[j.profileId] = profile
        j.member.SF:SetActiveProfileById(j.profileId)
        Rejoin(j)
        equal(Times(j.member, cleared), "0 0 0", "reset: cleared work does not come back")
        equal(Times(j.member, building), "1 1 1", "reset: awards during the cancelled build are recorded once")
        equal(Times(j.member, waiting), "1 1 1", "reset: and awards before the next snapshot")
        check(profile:GetRCAwardLogId(mine.awardKey) ~= nil, "reset: and the own capture")
        equal(HeldCount(j.member, j.profileId), 0, "reset: nothing is left saved")
        equal(#j.member.printed, 0, "reset: nothing in chat: " .. tostring(j.member.printed[1]))
        equal(#j.world.errors, 0, "reset: no errors: " .. tostring(j.world.errors[1]))
    end

    -- Ordinary handling keeps the last word while the session holds: an admin
    -- removed by an earlier queued row does not get their award in later.
    do
        local j = Joining()
        j.Deliver(OWNER, j.Row(j.owner.SF.LootLogEventTypes.ADMIN_REMOVED, { member = HELPER }))
        j.world.now = j.world.now + 1
        local award = Capture(j.owner, math.floor(j.world.now) .. "-24", OWNER, "Delta-Garona")
        assert(j.owner:Profile():TryAddRCLootCouncilAward(award))
        local row = j.owner:Profile()._logById[j.owner:Profile():GetRCAwardLogId(award.awardKey)]
        j.Deliver(HELPER, Wire(row:ToTable()))
        Drain(j.world, j.member)
        equal(j.member:Profile():GetRCAwardLogId(award.awardKey), nil, "refused: not recorded")
        equal(HeldCount(j.member, j.profileId), 0, "refused: not kept either")
    end

    -- An admin removal is still queued when the release is interrupted. The
    -- saved award from that admin waits until the removal has been caught up,
    -- and is then judged by it.
    for _, case in ipairs({ "session end", "reload" }) do
        local j = Joining()
        for _ = 1, 12 do j.Deliver(OWNER, j.PointRow()) end
        local frames = 0
        while not j.member:Profile():IsAdminMemberId(HELPER) do
            Frame(j.world)
            frames = frames + 1
            assert(frames < 1000, "the grant is not applied")
        end
        check(Releasing(j), case .. ": the grant is applied and later rows still wait")
        local removal = j.Row(j.owner.SF.LootLogEventTypes.ADMIN_REMOVED, { member = HELPER })
        j.Deliver(OWNER, removal)
        j.world.now = j.world.now + 1
        local award = Capture(j.owner, math.floor(j.world.now) .. "-26", OWNER, "Delta-Garona")
        assert(j.owner:Profile():TryAddRCLootCouncilAward(award))
        local row = j.owner:Profile()._logById[j.owner:Profile():GetRCAwardLogId(award.awardKey)]
        j.Deliver(HELPER, Wire(row:ToTable()))
        local world, peer = j.world, j.member
        if case == "reload" then
            world, peer = Reload(j)
            Drain(world, peer)
            Host(world, j.owner, j.profileId)
        else
            j.member.Sync:_ResetSessionState("test_session_end")
            Drain(world, peer)
            assert(j.owner.Sync:StartSession(j.profileId))
        end
        equal(peer:Profile()._logIndex[removal._id], nil, case .. ": the removal was not applied yet")
        Beat(world, peer)
        check(peer:Profile()._logIndex[removal._id] ~= nil, case .. ": the removal is caught up")
        equal(peer:Profile():GetRCAwardLogId(award.awardKey), nil, case .. ": then the award is not admitted")
        equal(HeldCount(peer, j.profileId), 1, case .. ": it stays saved")
        equal(#peer.printed, 0, case .. ": nothing in chat: " .. tostring(peer.printed[1]))
        equal(#world.errors, 0, case .. ": no errors: " .. tostring(world.errors[1]))
    end

    -- A coordinator importing: outcomes and implied grants wait for the queue.
    do
        local j = Joining({ coordinator = true })
        local key = AwardCapture(j)
        equal(j.member.Sync:IsIdentityAdminReconcileReady(j.profileId), false,
            "implied admin grants wait while rows are queued")
        Drain(j.world, j.member)
        j.world:Run(2)
        Drain(j.world, j.member)
        check(j.member.Sync:IsIdentityAdminReconcileReady(j.profileId), "and can run afterwards")
        j.member.Sync:ReplayHeldWhenCurrent(j.profileId) -- the coordinator's tick
        Drain(j.world, j.member)
        check(j.member:Profile():GetRCAwardLogId(key) ~= nil, "the capture is recorded")
        local _, outcomes = j.member:OutcomeFor(key)
        equal(outcomes, 1, "with one automatic outcome")
        equal(#j.member.printed, 0, "and nothing in chat: " .. tostring(j.member.printed[1]))
        equal(#j.world.errors, 0, "no errors: " .. tostring(j.world.errors[1]))
    end
end

-- 12. Saved captures stay until recorded, and late recording stays quiet --------

do
    local function Plain(value, seen)
        if type(value) ~= "table" then return value end
        seen = seen or {}
        if seen[value] then return seen[value] end
        local out = {}
        seen[value] = out
        for k, v in pairs(value) do out[Plain(k, seen)] = Plain(v, seen) end
        return out
    end

    local function Logged(peer)
        local lines = {}
        for _, level in ipairs({ "Verbose", "Info", "Warn" }) do
            peer.SF.Debug[level] = function(_, _, message, ...)
                lines[#lines + 1] = level .. " " .. string.format(message, ...)
            end
        end
        return function(pattern)
            local n = 0
            for _, line in ipairs(lines) do
                if line:find(pattern) then n = n + 1 end
            end
            return n
        end
    end

    local function Hold(peer, profileId, world, count)
        local captures = {}
        peer.Sync.importing = { [profileId] = { rows = {} } }
        for i = 1, count do
            world.now = world.now + 1
            captures[i] = Capture(peer, math.floor(world.now) .. "-" .. i, "Bravo-Garona", "Charlie-Garona")
            assert(peer.Sync:HoldCapture(profileId, "award", captures[i]))
        end
        peer.Sync.importing = nil
        return captures
    end

    local function Grant(owner, profile)
        local grant = owner.SF.LootLog.new(owner.SF.LootLogEventTypes.ADMIN_ADDED, { member = "Bravo-Garona" },
            { profile = owner:Profile(), skipPermission = true })
        owner:Profile():AddLootLog(grant, { skipPermission = true, skipBroadcast = true })
        profile:MergeLogTables({ Wire(grant:ToTable()) }, { allowUnknownEventType = true })
    end

    local function Recorded(peer, captures, from, to)
        local n = 0
        for i = from, to do
            if peer:Profile():GetRCAwardLogId(captures[i].awardKey) then n = n + 1 end
        end
        return n
    end

    -- A client that may not record keeps everything nobody else recorded.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        local logged = Logged(member)
        local printed = #member.printed
        local captures = Hold(member, profileId, world, 230)
        equal(logged("unrecorded captures are saved"), 2, "backlog growth is logged at 100 and 200")
        Beat(world, member, 3)
        equal(HeldCount(member, profileId), 230, "nothing is dropped")
        equal(logged("held captures wait"), 1, "waiting is said once, not once per retry")
        equal(logged("unrecorded captures are saved"), 2, "and growth not again")

        -- Another admin records some of them, and those rows arrive.
        local rows = {}
        for i = 1, 30 do
            assert(owner:Profile():TryAddRCLootCouncilAward(captures[i]))
            local stored = owner:Profile()._logById[owner:Profile():GetRCAwardLogId(captures[i].awardKey)]
            rows[i] = Wire(stored:ToTable())
        end
        profile:MergeLogTables(rows, { allowUnknownEventType = true })
        Beat(world, member)
        equal(HeldCount(member, profileId), 200, "entries history already holds are cleared")
        equal(Recorded(member, captures, 31, 230), 0, "the rest are still unrecorded")

        local later = H.NewWorld()
        later.now = world.now
        local again = later:Peer("Bravo-Garona")
        again.profileId = profileId
        again.SF.lootHelperDB = Plain(member.SF.lootHelperDB)
        again.SF:RehydrateLootHelperDB()
        Drain(later, again)
        equal(HeldCount(again, profileId), 200, "they survive a reload")

        Grant(owner, again:Profile())
        Host(later, owner, profileId)
        Beat(later, again)
        equal(HeldCount(again, profileId), 0, "and are recorded once permitted and synced")
        equal(Recorded(again, captures, 1, 230), 230, "every one of them")
        equal(#member.printed, printed, "nothing was said in chat")
        equal(#again.printed, 0, "before or after the reload: " .. tostring(again.printed[1]))
        equal(#world.errors + #later.errors, 0, "no errors: " .. tostring(world.errors[1] or later.errors[1]))
    end

    -- A large backlog is recorded in batches, with other work let in between. If
    -- the session ends part way, the rest wait for the next one.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        local captures = Hold(member, profileId, world, 120)
        Grant(owner, profile)
        local printed = #member.printed
        local waiting
        FakeClock(member, 0.9)
        member.Sync:ReplayHeldWhenCurrent(profileId)
        member.SF.LootJobs.Post("probe", function()
            waiting = HeldCount(member, profileId)
            member.Sync:_ResetSessionState("test_session_end")
        end)
        Settle(world, member)
        check(waiting and waiting > 0 and waiting < 120, "other work runs before the backlog is finished: "
            .. tostring(waiting))
        equal(HeldCount(member, profileId), waiting, "session ended: the rest stay saved")
        member.Sync:ReplayHeldWhenCurrent(profileId)
        Settle(world, member)
        equal(HeldCount(member, profileId), waiting, "and wait without a session")
        NoClock(member)
        Beat(world, member)
        equal(HeldCount(member, profileId), 0, "the next heartbeat finishes them")
        equal(Recorded(member, captures, 1, 120), 120, "every one of them")
        local keys, rows = {}, 0
        for i = 1, #captures do keys[captures[i].awardKey] = true end
        rows = #member:Rows("RC_LOOT_COUNCIL", function(data) return keys[data.awardKey] end)
        equal(rows, 120, "once")
        equal(#member.printed, printed, "and nothing in chat: " .. tostring(member.printed[printed + 1]))
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- Behind on the recording settings the coordinator advertised, or with a log
    -- request open, saved captures wait.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        local captures = Hold(member, profileId, world, 3)
        Grant(owner, profile)
        Drain(world, member)
        member.Sync.state.advertisedRcConfigSeq = (profile._rcConfigSeq or 0) + 1
        member.Sync:ReplayHeldWhenCurrent(profileId)
        Drain(world, member)
        equal(HeldCount(member, profileId), 3, "settings behind: they wait")
        member.Sync.state.advertisedRcConfigSeq = profile._rcConfigSeq
        member.Sync.state.requests.open = { kind = "LOG_REQ" }
        member.Sync:ReplayHeldWhenCurrent(profileId)
        Drain(world, member)
        equal(HeldCount(member, profileId), 3, "log request open: they wait")
        member.Sync.state.requests.open = nil
        member.Sync:ReplayHeldWhenCurrent(profileId)
        Drain(world, member)
        equal(Recorded(member, captures, 1, 3), 3, "then they are recorded")
    end

    local function Coordinate(member, profileId)
        member.Sync.state.active, member.Sync.state.profileId = true, profileId
        member.Sync.state.sessionId = member.Sync.state.sessionId or "s2"
        member.Sync.state.coordinator, member.Sync.state.isCoordinator = "Bravo-Garona", true
        member.Sync.state._bisRestoreBackfillHold = nil
    end

    local function Outcomes(member, captures)
        local out = {}
        for i = 1, #captures do
            local _, count = member:OutcomeFor(captures[i].awardKey)
            out[i] = count or 0
        end
        return table.concat(out, " ")
    end

    -- With no session nothing saved is recorded. The next coordinator records
    -- each and decides it, once and quietly.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        local captures = Hold(member, profileId, world, 6)
        Grant(owner, profile)
        member.Sync:_ResetSessionState("test_session_end")
        local printed = #member.printed
        member.Sync:ReplayHeldWhenCurrent(profileId)
        member.Sync:RetryHeldCaptures(profileId)
        Drain(world, member)
        equal(HeldCount(member, profileId), 6, "after the session: the captures wait")
        equal(Recorded(member, captures, 1, 6), 0, "after the session: none is recorded")
        Coordinate(member, profileId)
        FakeClock(member, 0.9)
        member.Sync:ReplayHeldWhenCurrent(profileId)
        equal(HeldCount(member, profileId), 6, "the coordinator's history check runs over frames")
        Drain(world, member)
        NoClock(member)
        equal(Recorded(member, captures, 1, 6), 6, "the next coordinator records each")
        equal(Outcomes(member, captures), "1 1 1 1 1 1", "the next coordinator decides each once")
        equal(#member.printed, printed, "quietly: " .. tostring(member.printed[printed + 1]))
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- Frames pass between one saved record and the next. A session that ends
    -- there, or history that starts arriving, stops the pass within the batch.
    for _, case in ipairs({ "session ends", "catch-up opens", "rows arrive" }) do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        Grant(owner, profile)
        Drain(world, member)
        -- No timer runs between saving them and the pass under test.
        local captures = Hold(member, profileId, world, 20)
        FakeClock(member, 0.9)
        member.Sync:ReplayHeldWhenCurrent(profileId)
        local frames = 0
        while HeldCount(member, profileId) > 18 do
            Frame(world)
            frames = frames + 1
            assert(frames < 1000, "nothing is recorded")
        end
        local waiting = HeldCount(member, profileId)
        check(waiting > 0, case .. ": the batch is still running")
        if case == "session ends" then
            member.Sync:_ResetSessionState("test_session_end")
        elseif case == "catch-up opens" then
            member.Sync.state.requests.open = { kind = "LOG_REQ" }
        else
            member.SF.LootDerivation.BeginIntake(profile)
        end
        Drain(world, member)
        equal(HeldCount(member, profileId), waiting, case .. ": the rest stay saved")
        if case == "catch-up opens" then
            member.Sync.state.requests.open = nil
        elseif case == "rows arrive" then
            member.SF.LootDerivation.EndIntake(profile)
        end
        NoClock(member)
        if case == "session ends" then
            Beat(world, member) -- the next heartbeat rejoins
        else
            member.Sync:ReplayHeldWhenCurrent(profileId)
            Drain(world, member)
        end
        equal(Recorded(member, captures, 1, 20), 20, case .. ": and are recorded later, each")
        equal(HeldCount(member, profileId), 0, case .. ": nothing is left")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- Recording settings advertised for another profile say nothing about this one.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        peer.Sync:_RememberAdvertisedRCConfigGeneration(
            { profileId = "another-profile", rcConfigSeq = 50, rcConfigEpoch = 50 })
        equal(peer.Sync:_NeedsRCConfigCatchUp(profile), false, "another profile's settings are not awaited")
        local captures = Hold(peer, profileId, world, 2)
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        equal(Recorded(peer, captures, 1, 2), 2, "a later host records its saved awards")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- The coordinator's saved award is older than a live one: it takes the slot,
    -- whether the live award lands while the session is starting or just after.
    for _, case in ipairs({ { "while starting", 0 }, { "after starting", 12 } }) do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        world.now = world.now + 1
        local saved = peer.SF.LootLog.BuildRCLootCouncilCanonical(OWNER, MEMBERS[3],
            peer:History(math.floor(world.now) .. "-901", MEMBERS[3], 1001))
        peer.SF.lootHelperDB.heldCaptures = { [profileId] = { { kind = "award", canonical = saved } } }
        assert(peer.Sync:StartSession(profileId))
        if case[2] > 0 then
            world:Run(case[2])
            Settle(world, peer)
        end
        local _, _, live = Award(world, peer, MEMBERS[3], 1002)
        world:Run(60)
        Drain(world, peer)
        CheckOrderedOutcomes(peer, saved.awardKey, live, "saved " .. case[1])
        equal(HeldCount(peer, profileId), 0, "saved " .. case[1] .. ": nothing is left")
        CheckMatchesReference(peer, "saved " .. case[1])
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A view still recalculating when the session starts delays the saved award
    -- only until it is current, not until a later heartbeat tick.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local captures = Hold(peer, profileId, world, 1)
        assert(peer.Sync:StartSession(profileId))
        peer.SF.LootDerivation.BeginIntake(profile)
        world:Run(12)
        Settle(world, peer)
        equal(HeldCount(peer, profileId), 1, "view not current: the saved award waits")
        peer.SF.LootDerivation.EndIntake(profile)
        Drain(world, peer)
        equal(Recorded(peer, captures, 1, 1), 1, "and goes in once it is, before the next tick")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- An admin's row arrives whose predecessor nobody can supply. The repair is
    -- kept and retried, and new awards are still decided.
    for _, saved in ipairs({ false, true }) do
        local label = saved and "gap with a saved award" or "gap"
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        local captures = saved and Hold(peer, profileId, world, 1) or {}
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        local counter = 1
        local function FromAdmin()
            world.now = world.now + 1
            counter = counter + 1
            local row = assert(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[4], change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
            peer.Sync:HandleNewLog("Alpha-Garona",
                { sessionId = peer.Sync.state.sessionId, profileId = profileId, log = Wire(row:ToTable()) })
        end
        if saved then
            captures = Hold(peer, profileId, world, 1)
        end
        FromAdmin()
        local _, _, first = Award(world, peer, MEMBERS[3], 1001)
        local _, early = peer:OutcomeFor(first)
        equal(early, 0, label .. ": a new award waits while the row is first asked for")
        world:Run(120)
        Drain(world, peer)
        local function Decided(key)
            local _, count = peer:OutcomeFor(key)
            return count or 0
        end
        equal(Decided(first), 1, label .. ": and is decided once nobody has supplied it")
        -- Their next row widens the same gap; that does not hold awards again.
        FromAdmin()
        local _, _, second = Award(world, peer, MEMBERS[5], 1002)
        Drain(world, peer)
        equal(Decided(second), 1, label .. ": a later award is decided at once")
        check(#peer.Sync.state.repairQueue.order > 0 or next(peer.Sync.state.requests) ~= nil,
            label .. ": the missing row is still being asked for")
        if saved then
            equal(HeldCount(peer, profileId), 1, label .. ": the saved award waits for complete history")
            -- The row turns up after all.
            counter = 0
            FromAdmin()
            world:Run(600)
            Drain(world, peer)
            Beat(world, peer)
            print("DBG", #peer.Sync.state.repairQueue.order, next(peer.Sync.state.requests) ~= nil, HeldCount(peer, profileId), peer.Sync:_ComputeContigCounter(profileId, "Alpha-Garona"))
            for _, k in ipairs(peer.Sync.state.repairQueue.order) do print("DBG", k) end
        end
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A helper who lacks the row cannot supply it either. Once they can, the row
    -- arrives and the saved award is reconciled.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        local admin = world:Peer("Alpha-Garona")
        admin:ImportFrom(peer)
        admin.profileId = profileId
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        local function AdminRow(counter)
            world.now = world.now + 1
            local row = assert(admin.SF.LootLog.new(admin.SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[4], change = admin.SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = admin:Profile(), author = "Alpha-Garona", counter = counter, skipPermission = true }))
            assert(admin:Profile():AddLootLog(row, { skipPermission = true, skipBroadcast = true }))
            return row
        end
        world.now = world.now + 1
        local saved = SF.LootLog.BuildRCLootCouncilCanonical(OWNER, MEMBERS[3],
            peer:History(math.floor(world.now) .. "-901", MEMBERS[3], 1001))
        peer.SF.lootHelperDB.heldCaptures = { [profileId] = { { kind = "award", canonical = saved } } }
        peer.Sync:HandleNewLog("Alpha-Garona",
            { sessionId = peer.Sync.state.sessionId, profileId = profileId, log = Wire(AdminRow(2):ToTable()) })
        local _, _, key = Award(world, peer, MEMBERS[3], 1002)
        for _ = 1, 6 do
            world:Run(20)
            Drain(world, admin)
            Drain(world, peer)
        end
        local _, count = peer:OutcomeFor(key)
        equal(count, 1, "helper without the row: the new award is decided")
        equal(HeldCount(peer, profileId), 1, "helper without the row: the saved award waits")
        AdminRow(1)
        for _ = 1, 20 do
            Beat(world, peer, 1)
            Drain(world, admin)
        end
        equal(peer.Sync:_ComputeContigCounter(profileId, "Alpha-Garona"), 2, "the row arrives later")
        equal(HeldCount(peer, profileId), 0, "and the saved award is then recorded")
        local _, after = peer:OutcomeFor(key)
        equal(after, 1, "without deciding the new award again")
        -- The tradeoff: the newer award was decided first and keeps the slot.
        equal((peer:OutcomeFor(key)), olderOutcome, "the newer award keeps the slot")
        equal((peer:OutcomeFor(saved.awardKey)), newerOutcome, "the recovered older one does not take it back")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A row missing further on is asked for like any other, though an older gap
    -- was given up on.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        local function FromAdmin(counter)
            world.now = world.now + 5
            local row = assert(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[4], change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
            peer.Sync:HandleNewLog("Alpha-Garona",
                { sessionId = peer.Sync.state.sessionId, profileId = profileId, log = Wire(row:ToTable()) })
        end
        local function Decided(key)
            local _, count = peer:OutcomeFor(key)
            return count or 0
        end
        FromAdmin(2) -- 1 is missing and stays so
        world:Run(120)
        Drain(world, peer)
        FromAdmin(3) -- nothing new is missing
        local _, _, first = Award(world, peer, MEMBERS[3], 1001)
        Drain(world, peer)
        equal(Decided(first), 1, "new gap: widening the old one holds nothing")
        FromAdmin(5) -- 4 is newly missing
        local _, _, second = Award(world, peer, MEMBERS[5], 1002)
        Drain(world, peer)
        equal(Decided(second), 0, "new gap: a newly missing row is waited for")
        world:Run(120)
        Drain(world, peer)
        equal(Decided(second), 1, "new gap: until nobody has supplied it either")
        FromAdmin(6)
        local _, _, third = Award(world, peer, MEMBERS[6], 1003)
        Drain(world, peer)
        equal(Decided(third), 1, "new gap: then neither holds a later award")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- The missing row arrives by itself while there is nobody to ask. Its queued
    -- repair is done with and the saved award is recorded.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        local function FromAdmin(counter)
            world.now = world.now + 5
            local row = assert(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[4], change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
            peer.Sync:HandleNewLog("Alpha-Garona",
                { sessionId = peer.Sync.state.sessionId, profileId = profileId, log = Wire(row:ToTable()) })
        end
        Hold(peer, profileId, world, 1)
        FromAdmin(2)
        Beat(world, peer, 4)
        equal(HeldCount(peer, profileId), 1, "filled gap: the saved award waits while a row is missing")
        check(#peer.Sync.state.repairQueue.order > 0, "filled gap: the repair is queued")
        FromAdmin(1)
        Beat(world, peer, 4)
        equal(#peer.Sync.state.repairQueue.order, 0, "filled gap: the repair is done with")
        equal(HeldCount(peer, profileId), 0, "filled gap: the saved award is recorded")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A queued checksum repair is retired by the same proof that completes its
    -- request, and stays while the proof fails.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Drain(world, peer)
        local rows = {}
        for counter = 1, 2 do
            world.now = world.now + 5
            rows[counter] = assert(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[4], change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
        end
        local parts = {}
        for i, row in ipairs(rows) do
            parts[i] = ("%s=%s"):format(row:GetID(), tostring(row:GetFingerprint()))
        end
        local range = { author = "Alpha-Garona", fromCounter = 1, toCounter = 2, mode = "integrity",
            expectedFromCounter = 1, expectedToCounter = 2, expectedCount = 2, expectedMaxCounter = 2,
            expectedChecksum = SF.LootLog.RowsChecksum(parts) }
        assert(peer.Sync:QueueRepairRanges(profileId, { range }, { mode = "integrity" }))
        local function Deliver(row)
            assert(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }))
            world:Run(20)
            Drain(world, peer)
        end
        Deliver(rows[1])
        equal(#peer.Sync.state.repairQueue.order, 1, "checksum repair: it stays while a row is missing")
        Deliver(rows[2])
        equal(#peer.Sync.state.repairQueue.order, 0, "checksum repair: it is retired once proven")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- The retirement check reads history over several frames. Whatever changes
    -- while it is paused, it retires nothing on the old reading.
    for _, change in ipairs({ "row replaced", "newer evidence", "row added" }) do
        local pauses, pause = 0, 0
        repeat
            pause = pause + 1
            local world, peer, profile = NewPeer()
            local profileId = peer.profileId
            local SF = peer.SF
            AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
            assert(peer.Sync:StartSession(profileId))
            world:Run(60)
            Drain(world, peer)
            local function Row(counter, amount)
                world.now = world.now + 5
                return assert(SF.LootLog.new(SF.LootLogEventTypes.POINT_CHANGE,
                    { member = MEMBERS[4], change = SF.LootLogPointChangeTypes.INCREMENT, amount = amount },
                    { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
            end
            local function Evidence(rows)
                local parts = {}
                for i, row in ipairs(rows) do
                    parts[i] = ("%s=%s"):format(row:GetID(), tostring(row:GetFingerprint()))
                end
                return { author = "Alpha-Garona", fromCounter = 1, toCounter = 2, mode = "integrity",
                    expectedFromCounter = 1, expectedToCounter = 2, expectedCount = #rows,
                    expectedMaxCounter = 2, expectedChecksum = SF.LootLog.RowsChecksum(parts) }
            end
            local rows = { Row(1, 1), Row(2, 1) }
            -- The second repair stays open; judging it comes after the first.
            assert(peer.Sync:QueueRepairRanges(profileId, { Evidence(rows) }, { mode = "integrity" }))
            assert(peer.Sync:QueueRepairRanges(profileId,
                { { author = "Alpha-Garona", fromCounter = 10, toCounter = 11 } }, { mode = "missing" }))
            for _, row in ipairs(rows) do
                assert(profile:AddLootLog(row, { skipPermission = true, skipBroadcast = true }))
            end
            local queue = peer.Sync.state.repairQueue
            Settle(world, peer)
            FakeClock(peer, 0.9)
            peer.Sync:_RetireSatisfiedRepairs()
            for _ = 2, pause do Frame(world) end
            local paused = not peer.SF.LootJobs.IsIdle()
            if paused then
                pauses = pauses + 1
                local newer = Row(2, 2)
                if change == "row replaced" then
                    local id = rows[2]:GetID()
                    local wire = Wire(newer:ToTable())
                    wire._id = id
                    peer.Sync:MergeLogs(profileId, { wire }, { allowReplaceExisting = true })
                    check(profile:GetLogById(id):GetFingerprint() ~= rows[2]:GetFingerprint(),
                        change .. ": control: the row was replaced")
                elseif change == "newer evidence" then
                    peer.Sync:QueueRepairRanges(profileId, { Evidence({ rows[1], newer }) }, { mode = "integrity" })
                else
                    Points(peer, MEMBERS[5], true, world.now)
                end
                Settle(world, peer)
                local function Label(text)
                    return ("%s at pause %d: %s"):format(change, pause, text)
                end
                -- An added row leaves the first repair satisfied; the other two
                -- changes mean it is not.
                if change ~= "row added" then
                    equal(#queue.order, 2, Label("the old reading retires nothing"))
                end
                peer.Sync:_RetireSatisfiedRepairs()
                Settle(world, peer)
                equal(#queue.order, change == "row added" and 1 or 2,
                    Label("the next pass judges current history"))
            end
            equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
        until not paused or pause >= 60
        check(pauses > 1 and pause < 60, change .. ": control: the pass paused and then finished (" .. pauses .. ")")
    end

    -- History that cannot be completed keeps saved awards waiting, and does not
    -- hold back the decision on new ones.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local captures = Hold(peer, profileId, world, 1)
        assert(peer.Sync:StartSession(profileId))
        peer.Sync.state.adminStatuses["Alpha-Garona"] = { authorMax = { ["Alpha-Garona"] = 5 } }
        local _, _, live = Award(world, peer, MEMBERS[4], 1002)
        world:Run(60)
        Drain(world, peer)
        -- Nothing is left to fetch from anyone, and rows are still missing.
        peer.Sync.state.adminStatuses["Alpha-Garona"] = { authorMax = { ["Alpha-Garona"] = 5 } }
        peer.Sync.state.repairQueue.order, peer.Sync.state.repairQueue.items = {}, {}
        peer.Sync.state.requests = {}
        peer.Sync:ReplayHeldWhenCurrent(profileId)
        Drain(world, peer)
        equal(HeldCount(peer, profileId), 1, "incomplete history: the saved award waits")
        print("DBG", peer.Sync.state._bisBackfillPendingReason, peer.Sync.state._savedSettledSessionId, peer.Sync.state.sessionId,
            peer.Sync:_AutomaticBisBackfillBlocked(), peer.Sync.state._adminConvergence and peer.Sync.state._adminConvergence.finished,
            peer.Sync:IsIdentityAdminReconcileReady(profileId))
        local _, count = peer:OutcomeFor(live)
        equal(count, 1, "incomplete history: a new award is still decided")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- An older peer's BiS outcome is ignored, and a later row of theirs lands in
    -- the same window. History is still complete.
    do
        local world, peer, profile = NewPeer()
        local profileId = peer.profileId
        local SF = peer.SF
        AddRow(peer, "ADMIN_ADDED", { member = "Alpha-Garona" })
        assert(peer.Sync:StartSession(profileId))
        world:Run(60)
        Settle(world, peer)
        local _, _, first = Award(world, peer, MEMBERS[3], 1001)
        Drain(world, peer)
        local data
        for _, row in ipairs(profile._lootLogs) do
            if row:GetEventType() == "BIS_OUTCOME" then data = row:GetEventData() end
        end
        local function Send(kind, eventData, counter)
            world.now = world.now + 1
            local row = assert(SF.LootLog.new(SF.LootLogEventTypes[kind], eventData,
                { profile = profile, author = "Alpha-Garona", counter = counter, skipPermission = true }))
            peer.Sync:HandleNewLog("Alpha-Garona",
                { sessionId = peer.Sync.state.sessionId, profileId = profileId, log = Wire(row:ToTable()) })
        end
        Send("BIS_OUTCOME", data, 1)
        Send("POINT_CHANGE", { member = MEMBERS[3], change = SF.LootLogPointChangeTypes.INCREMENT, amount = 1 }, 2)
        Drain(world, peer)
        check(peer.Sync:_SuppressedBisRows(profileId) ~= nil, "the older peer's outcome is ignored")
        peer.Sync:BroadcastSessionHeartbeat()
        Drain(world, peer)
        check(peer.Sync:IsIdentityAdminReconcileReady(profileId), "ignored row: history is still complete")
        local captures = Hold(peer, profileId, world, 1)
        Beat(world, peer)
        equal(Recorded(peer, captures, 1, 1), 1, "ignored row: a saved award is recorded")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- An award taken while the view is updating, in a session that ends before
    -- the view is ready, is recorded without a BiS decision.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        Grant(owner, profile)
        Drain(world, member)
        Coordinate(member, profileId)
        world.now = world.now + 1
        local capture = Capture(member, math.floor(world.now) .. "-41", "Bravo-Garona", "Charlie-Garona")
        member.SF.LootDerivation.BeginIntake(profile)
        assert(profile:TryAddRCLootCouncilAward(capture))
        member.Sync:_ResetSessionState("test_session_end")
        member.SF.LootDerivation.EndIntake(profile)
        Drain(world, member)
        check(profile:GetRCAwardLogId(capture.awardKey) ~= nil, "ended while updating: the award is recorded")
        equal(member:OutcomeFor(capture.awardKey), nil, "ended while updating: no BiS outcome is decided")
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A coordinator recording a backlog late gets its BiS notices in the debug
    -- log, not in chat.
    do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        Hold(member, profileId, world, 6)
        Grant(owner, profile)
        Drain(world, member)
        Coordinate(member, profileId)
        local logged = Logged(member)
        local printed = #member.printed
        member.Sync:RetryHeldCaptures(profileId)
        Drain(world, member)
        equal(HeldCount(member, profileId), 0, "the captures are recorded")
        -- Five conflicts: said at the 1st, 2nd and 4th.
        equal(logged("^Info BiS notices for late captures"), 3, "the live notices are rate-limited debug lines")
        equal(#member.printed, printed, "not in chat: " .. tostring(member.printed[printed + 1]))
        equal(#world.errors, 0, "no errors: " .. tostring(world.errors[1]))
    end

    -- A coordinator records one held capture while the view is updating, so its
    -- outcome is written later. The raid cannot be sent to at that moment. A live
    -- award through the same overlap still tells the player both things.
    for _, case in ipairs({ "late", "live" }) do
        local world, owner, member, profile = Member()
        local profileId = owner.profileId
        Grant(owner, profile)
        Drain(world, member)
        member.Sync.state.active, member.Sync.state.profileId = true, profileId
        member.Sync.state.coordinator, member.Sync.state.isCoordinator = "Bravo-Garona", true
        member.Sync.state._bisRestoreBackfillHold = nil
        local function Next(i)
            world.now = world.now + 1
            return Capture(member, math.floor(world.now) .. "-" .. i, "Bravo-Garona", "Charlie-Garona")
        end
        for i = 1, 2 do
            assert(profile:TryAddRCLootCouncilAward(Next(i)))
            Drain(world, member)
        end
        local third = Next(3)
        if case == "late" then
            member.Sync.importing = { [profileId] = { rows = {} } }
            assert(member.Sync:HoldCapture(profileId, "award", third))
            member.Sync.importing = nil
        end
        local printed = #member.printed
        local logged = Logged(member)
        local allowed = member.Sync.IsBulkTransferAllowed
        member.SF.LootDerivation.BeginIntake(profile)
        if case == "late" then
            -- The writer itself: a pass pauses while rows are still arriving.
            check(member.Sync:ReplayHeldCapture(profileId, 1), "late: recorded while the view is updating")
        else
            assert(profile:TryAddRCLootCouncilAward(third))
        end
        Drain(world, member)
        equal(member:OutcomeFor(third.awardKey), nil, case .. ": the outcome waits for the view")
        printed = #member.printed
        member.Sync.IsBulkTransferAllowed = function() return false end
        -- The fixture's real coordinator takes the role back while frames run.
        member.Sync.state.coordinator, member.Sync.state.isCoordinator = "Bravo-Garona", true
        member.SF.LootDerivation.EndIntake(profile)
        Drain(world, member)
        member.Sync.IsBulkTransferAllowed = allowed
        check(member:OutcomeFor(third.awardKey) ~= nil, case .. ": the outcome is written")
        equal(HeldCount(member, profileId), 0, case .. ": nothing is left waiting")
        check(logged("Local change was not broadcast") > 0, case .. ": the failed send is in the debug log")
        if case == "late" then
            equal(#member.printed, printed, "late: nothing in chat: " .. tostring(member.printed[printed + 1]))
            equal(logged("BiS notices for late captures"), 1, "late: the BiS notice is in the debug log")
        else
            equal(#member.printed, printed + 2, "live: the send warning and the BiS notice are unchanged")
        end
        equal(#world.errors, 0, case .. ": no errors: " .. tostring(world.errors[1]))
    end

    -- Restoring a missing character is a debug line, once, also when the
    -- recalculation that said it is restarted before it publishes.
    do
        local world, owner = NewPeer()
        local profile = owner:Profile()
        local function Historical(name)
            local row = owner.SF.LootLog.new(owner.SF.LootLogEventTypes.POINT_CHANGE,
                { member = MEMBERS[2], change = owner.SF.LootLogPointChangeTypes.INCREMENT, amount = 1 },
                { profile = profile, author = OWNER, skipPermission = true })
            local out = Wire(row:ToTable())
            out._data.member = name
            out._fingerprint = owner.SF.LootLog.ComputeFingerprintFromTable(out)
            return out
        end
        local logged = Logged(owner)
        local printed = #owner.printed
        local function Notices()
            return logged("from historical logs")
        end
        local rows = {}
        for i = 1, 60 do
            world.now = world.now + 1
            rows[i] = Historical(MEMBERS[2])
        end
        rows[#rows + 1] = Historical("Zed-Garona")
        FakeClock(owner, 0.9)
        profile:MergeLogTables(rows)
        local frames = 0
        while Notices() == 0 and not owner.SF.LootJobs.IsIdle() do
            Frame(world)
            frames = frames + 1
            assert(frames < 10000, "no notice")
        end
        check(owner.SF.LootDerivation.IsUpdating(profile), "the notice comes before the result is published")
        owner.SF.LootDerivation.Supersede(profile)
        Drain(world, owner)
        check(profile:getMemberByID("Zed-Garona") ~= nil, "the character is restored")
        equal(Notices(), 1, "and noted once")
        equal(#owner.printed, printed, "not in chat: " .. tostring(owner.printed[printed + 1]))
        NoClock(owner)
    end
end

finish()
