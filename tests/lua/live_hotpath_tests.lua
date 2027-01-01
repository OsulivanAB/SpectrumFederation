-- Regressions for issue #515: the live Loot Helper paths do less work and give
-- the same results. Production modules, loaded through the peer harness.

local H = dofile("tests/lua/support/peer_harness.lua")
local check, equal, finish = H.Assertions()

local COORD, MEMBER, WINNER = "Alpha-Garona", "Bravo-Garona", "Carol-Garona"

local function World()
    local w = H.NewWorld()
    local a, b = w:Peer(COORD), w:Peer(MEMBER)
    a:CreateProfile("Raid", { COORD, MEMBER, WINNER }, {})
    b:ImportFrom(a)
    assert(a.Sync:StartSession(a.profileId))
    w:Run(5)
    return w, a, b
end

-- Order-independent rendering of nested tables, for equality.
local function Dump(value)
    if type(value) ~= "table" then
        return type(value) .. ":" .. tostring(value)
    end
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = key end
    table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
    local out = {}
    for _, key in ipairs(keys) do
        out[#out + 1] = tostring(key) .. "=" .. Dump(value[key])
    end
    return "{" .. table.concat(out, ",") .. "}"
end

-- The byte-by-byte checksum every released client computes.
local function ByteChecksum(checksum, text)
    for i = 1, #text do
        checksum = (checksum * 33 + text:byte(i)) % 2147483647
    end
    return checksum
end

local function ReferenceRows(rows)
    local sorted = {}
    for i = 1, #rows do sorted[i] = rows[i] end
    table.sort(sorted)
    local checksum = 5381
    for i = 1, #sorted do checksum = ByteChecksum(checksum, sorted[i]) end
    return checksum
end

local function ReferenceValue(checksum, value)
    local kind = type(value)
    checksum = ByteChecksum(checksum, kind)
    if kind == "table" then
        local keys = {}
        for key in pairs(value) do keys[#keys + 1] = key end
        table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
        for _, key in ipairs(keys) do
            checksum = ByteChecksum(checksum, tostring(key))
            checksum = ReferenceValue(checksum, value[key])
        end
        return checksum
    end
    return ByteChecksum(checksum, tostring(value))
end

local function ReferenceFingerprint(log)
    local checksum = 5381
    local fields = {
        { "timestamp", log:GetTimestamp() },
        { "author", log:GetAuthor() },
        { "counter", log:GetCounter() },
        { "eventType", log:GetEventType() },
        { "data", log:GetEventData() },
    }
    for _, field in ipairs(fields) do
        checksum = ByteChecksum(checksum, field[1])
        checksum = ReferenceValue(checksum, field[2])
    end
    return checksum
end

-- Checksums and fingerprints are compared between clients --------------------

do
    local w, a = World()
    local LootLog = a.SF.LootLog

    math.randomseed(515)
    local mismatch = nil
    for round = 1, 300 do
        local rows = {}
        for i = 1, math.random(0, 30) do
            local chars = {}
            for c = 1, math.random(0, 41) do chars[c] = string.char(math.random(1, 255)) end
            rows[i] = table.concat(chars)
        end
        local expected = ReferenceRows(rows)
        local again = {}
        for i = 1, #rows do again[i] = rows[i] end
        local first, second = LootLog.RowsChecksum(rows), LootLog.RowsChecksum(again)
        if first ~= expected or second ~= expected then
            mismatch = mismatch or (round .. ": " .. first .. " / " .. second .. " ~= " .. expected)
        end
    end
    equal(mismatch, nil, "window checksums match the byte-by-byte value, remembered or not")
    check(LootLog.RowsChecksum({ "a=1", "b=2" }) ~= LootLog.RowsChecksum({ "a=1", "b=3" }),
        "a changed row is a different window")
    equal(LootLog.RowsChecksum({ "b=2", "a=1" }), ReferenceRows({ "a=1", "b=2" }),
        "row order does not matter")

    assert(a:Award(COORD, WINNER, a:History("1800000000-1", WINNER, 19001)))
    assert(a:BonusRoll(COORD, MEMBER, a:History("1800000000-2", MEMBER, 40002)))
    w:Run(2)
    local checked, wrong = 0, 0
    for _, log in ipairs(a:Profile():GetLootLogs()) do
        checked = checked + 1
        if log:GetFingerprint() ~= ReferenceFingerprint(log) then wrong = wrong + 1 end
    end
    check(checked > 5 and wrong == 0, "stored fingerprints match the byte-by-byte value (" .. checked .. " logs)")
end

-- A remembered checksum belongs to exactly one sequence of rows.
do
    local _, a = World()
    local LootLog = a.SF.LootLog
    local function copy(rows)
        local out = {}
        for i = 1, #rows do out[i] = rows[i] end
        return out
    end
    local cases = {
        { "a window", { "Alice-Realm:2=1987654", "Alice-Realm:1=22", "Alice-Realm:10=3" } },
        { "one row changed", { "Alice-Realm:2=1987654", "Alice-Realm:1=23", "Alice-Realm:10=3" } },
        { "the same rows reordered", { "Alice-Realm:10=3", "Alice-Realm:2=1987654", "Alice-Realm:1=22" } },
        { "one row fewer", { "Alice-Realm:2=1987654", "Alice-Realm:1=22" } },
        { "no rows", {} },
        { "one empty row", { "" } },
        { "short and long rows", { "a", string.rep("Bob-Realm:7=1234567890;", 12), "", "bc" } },
        { "the same text split elsewhere", { "b", "a1" } },
        { "and split the other way", { "a", "b1" } },
    }
    local wrong = nil
    for pass = 1, 3 do
        for _, case in ipairs(cases) do
            local expected = ReferenceRows(copy(case[2]))
            local got = LootLog.RowsChecksum(copy(case[2]))
            if got ~= expected then
                wrong = wrong or (case[1] .. ", pass " .. pass .. ": " .. got .. " ~= " .. expected)
            end
        end
    end
    equal(wrong, nil, "each sequence keeps its own checksum, first time and repeated")

    local first, again = { "Carol-Realm:2=5", "Carol-Realm:1=4" }, { "Carol-Realm:2=5", "Carol-Realm:1=4" }
    LootLog.RowsChecksum(first)
    LootLog.RowsChecksum(again)
    equal(again[1], "Carol-Realm:2=5", "a repeated window is answered from memory, without sorting")
end

-- One slot map visits each award and assignment once -------------------------

do
    local _, a = World()
    local Bis = a.SF.LootHelperBis
    local SLOTS = { "Head", "Neck", "Ring1", "Ring2", "Trinket1", "Trinket2", "Weapon", "OffHand" }
    local FAMILY = { Ring1 = "ring", Ring2 = "ring", Trinket1 = "trinket", Trinket2 = "trinket",
        Weapon = "weapon", OffHand = "weapon" }

    local function RandomState()
        local names, identityOf = {}, {}
        for i = 1, 9 do names[i] = "Member" .. i .. "-Garona" end
        local i = 1
        while i <= #names do
            local size = math.random(1, 3)
            local group = {}
            for j = i, math.min(#names, i + size - 1) do group[#group + 1] = names[j] end
            for _, name in ipairs(group) do identityOf[name] = group end
            i = i + size
        end
        local state = { awards = {}, assignments = {}, occupancyOrigins = {}, specs = {} }
        for o = 1, math.random(0, 6) do
            local slot = SLOTS[math.random(#SLOTS)]
            state.occupancyOrigins["origin" .. o] = {
                kind = "local", member = names[math.random(#names)], slot = slot,
                displayedSlot = slot, isOverflow = math.random() < 0.2,
            }
        end
        for n = 1, math.random(0, 40) do
            local owner = names[math.random(#names)]
            local slot = SLOTS[math.random(#SLOTS)]
            state.awards["RC:" .. n] = { id = "award" .. n, member = owner, reversed = math.random() < 0.15 }
            if math.random() < 0.8 then
                local scope = math.random() < 0.7 and identityOf[owner] or { owner, names[math.random(#names)] }
                state.assignments["asg" .. n] = {
                    id = "asg" .. n, rank = math.random(1, 12), awardOwner = owner,
                    active = math.random() < 0.85, assignedSlots = { slot },
                    slotBinding = math.random() < 0.5 and Bis.BINDING.BOUND or Bis.BINDING.PACKABLE,
                    family = FAMILY[slot] or "ordinary", assignmentScopeMembers = scope,
                    source = math.random() < 0.2 and "OVERRIDE" or "AUTO",
                    legacyOriginLogId = math.random() < 0.15 and "origin" .. math.random(1, 6) or nil,
                }
            end
        end
        return state, identityOf
    end

    math.randomseed(516)
    local differing, compared = nil, 0
    for round = 1, 400 do
        local state, identityOf = RandomState()
        local slots, pools = Bis.BuildMemberSlotMap(state, identityOf)
        for member, group in pairs(identityOf) do
            compared = compared + 1
            local full = Bis.ProjectComponent(state, group) -- scans everything
            if Dump(slots[member]) ~= Dump(full.slots) or Dump(pools[member]) ~= Dump(full.pool) then
                differing = differing or (round .. " " .. member)
            end
        end
    end
    equal(differing, nil, "the indexed slot map matches a full scan (" .. compared .. " member views)")

    -- 40 single identities and 800 awards: each row is read a bounded number of
    -- times, not once per identity.
    local identityOf, reads = {}, 0
    local state = { awards = {}, assignments = {}, occupancyOrigins = {}, specs = {} }
    local function Counted(row)
        return setmetatable({}, { __index = function(_, key)
            if key == "member" or key == "awardOwner" then reads = reads + 1 end
            return row[key]
        end })
    end
    for i = 1, 40 do identityOf["M" .. i .. "-Garona"] = { "M" .. i .. "-Garona" } end
    for n = 1, 800 do
        local owner = "M" .. (n % 40 + 1) .. "-Garona"
        state.awards["RC:" .. n] = Counted({ id = "award" .. n, member = owner })
        state.assignments["asg" .. n] = Counted({ id = "asg" .. n, rank = n, awardOwner = owner,
            active = true, assignedSlots = { "Head" }, family = "ordinary",
            assignmentScopeMembers = { owner }, source = "AUTO" })
    end
    Bis.BuildMemberSlotMap(state, identityOf)
    check(reads <= 1600 * 6, "a slot map reads each row a few times, not once per identity (" .. reads .. " reads)")
end

-- Contiguity scans resolve each author spelling once -------------------------

do
    local w, a = World()
    for i = 1, 30 do
        assert(a:Award(COORD, WINNER, a:History("1800000000-" .. i, WINNER, 19000 + i)))
    end
    w:Run(2)
    local profile = a:Profile()
    local Identity = a.SF.LootHelperIdentity

    local function ReferenceContig(author)
        local seen = {}
        for _, log in ipairs(profile:GetLootLogs()) do
            if Identity.SameAuthor(log:GetAuthor(), author) then seen[log:GetCounter()] = true end
        end
        local n = 0
        while seen[n + 1] do n = n + 1 end
        return n
    end

    local expected = ReferenceContig(COORD)
    check(expected > 30, "the writer has a long contiguous history")

    local real, calls = Identity.SameAuthor, 0
    Identity.SameAuthor = function(...) calls = calls + 1 return real(...) end
    equal(a.Sync:_ComputeContigCounter(a.profileId, COORD), expected, "the frontier is unchanged")
    equal(a.Sync:_ComputeContigCounter(a.profileId, COORD:lower()), expected, "a case alias reaches the same frontier")
    check(calls <= 4, "one author match per spelling, not per log (" .. calls .. " calls)")
    Identity.SameAuthor = real

    local realKey, keys = Identity.CanonicalAuthorKey, 0
    Identity.CanonicalAuthorKey = function(...) keys = keys + 1 return realKey(...) end
    local contig = a.Sync:ComputeContigAuthorMax(a.profileId)
    equal(contig[COORD], expected, "the per-author map is unchanged")
    check(keys <= 3, "one author key per spelling, not per log (" .. keys .. " calls)")
    Identity.CanonicalAuthorKey = realKey

    local hasGap, from, to = a.Sync:DetectGap(a.profileId, { _author = COORD, _counter = expected + 3 })
    check(hasGap and from == expected + 1 and to == expected + 2, "a gap is still reported")
end

-- The deferred backfill yields on time and still sees what arrived meanwhile --

do
    local w, a = World()
    local Profile = a.SF.LootProfile
    local write = Profile._MaybeWriteAutomaticBisOutcome
    Profile._MaybeWriteAutomaticBisOutcome = function() return false end
    local keys = {}
    for i = 1, 6 do
        local ok, err, key = a:Award(COORD, WINNER, a:History("1800000000-" .. i, WINNER, 19000 + i))
        assert(ok, err)
        keys[i] = key
    end
    w:Run(5)

    local clock = 0
    a.env.debugprofilestop = function() return clock end
    local attempts = 0
    Profile._MaybeWriteAutomaticBisOutcome = function(...)
        attempts = attempts + 1
        clock = clock + 20 -- more than one turn's budget
        return write(...)
    end
    local index, scans = Profile._IndexSourceConsistentBisOutcomes, 0
    Profile._IndexSourceConsistentBisOutcomes = function(...) scans = scans + 1 return index(...) end

    local profile = a:Profile()
    equal(profile:ReconcileMissingAutomaticBisOutcomes(), 1, "the first turn writes one outcome and yields")
    equal(attempts, 1, "a turn over budget takes no further award")
    check(profile._autoBisBackfill ~= nil, "the rest is left for timers")

    scans = 0
    w:Run(0.05)
    equal(attempts, 2, "the next timer continues with one award")
    equal(scans, 0, "no outcome rescan while no log changed")

    -- An outcome for a waiting award arrives between turns.
    local waiting = keys[5]
    local rcLog = profile:GetLogById(profile:GetRCAwardLogId(waiting))
    assert(profile:ApplyRCAutoBisOutcome(rcLog, profile:_CanonicalFromRCAwardLog(rcLog), { silent = true }))
    w:Run(5)
    equal(scans, 0, "an arriving outcome is noted without rescanning history")
    equal(profile._autoBisBackfill, nil, "the backfill finishes")
    local single = 0
    for i = 1, #keys do
        local _, count = a:OutcomeFor(keys[i])
        if count == 1 then single = single + 1 end
    end
    equal(single, #keys, "every award has exactly one outcome")
    equal(attempts, #keys - 1, "the award that was covered meanwhile is not attempted again")

    -- Nothing undecided: the history is not causally sorted.
    local Identity = a.SF.LootHelperIdentity
    local order, sorts = Identity.OrderLogs, 0
    Identity.OrderLogs = function(...) sorts = sorts + 1 return order(...) end
    equal(profile:ReconcileMissingAutomaticBisOutcomes(), 0, "a later promotion has nothing to write")
    equal(sorts, 0, "and does not sort the history to find that out")
    Identity.OrderLogs = order
end

-- Loot Logs hidden rows after a row replay never reads ------------------------

do
    local w, a = World()
    for i = 1, 4 do
        assert(a:Award(COORD, WINNER, a:History("1800000000-" .. i, WINNER, 19000 + i)))
    end
    w:Run(2)
    local profile = a:Profile()
    profile:HiddenLootLogIds()

    local Identity = a.SF.LootHelperIdentity
    local replay, replays = Identity.ApplyToProfileMembers, 0
    Identity.ApplyToProfileMembers = function(...) replays = replays + 1 return replay(...) end
    local order, sorts = Identity.OrderLogs, 0
    Identity.OrderLogs = function(...) sorts = sorts + 1 return order(...) end

    local before = #profile:GetLootLogs()
    assert(a:BonusRoll(COORD, MEMBER, a:History("1800000000-9", MEMBER, 40009)))
    check(#profile:GetLootLogs() > before, "the bonus roll is stored")
    replays, sorts = 0, 0
    local hidden = Dump(profile:HiddenLootLogIds())
    equal(replays, 0, "a bonus roll does not force a replay when Loot Logs opens")
    equal(sorts, 0, "nor a causal sort")

    profile:ApplyIdentityProjection({ force = true })
    equal(Dump(profile:HiddenLootLogIds()), hidden, "a full replay hides the same rows")

    -- A row the projection did miss still rebuilds it.
    profile._identityProjection.orderedLogs[#profile._identityProjection.orderedLogs] = nil
    replays = 0
    profile:HiddenLootLogIds()
    equal(replays, 1, "a projection that misses a row is still rebuilt")
    Identity.ApplyToProfileMembers, Identity.OrderLogs = replay, order
end

-- Login name scan ------------------------------------------------------------

do
    local _, a = World()
    local Identity = a.SF.LootHelperIdentity
    local rows = {}
    for i = 1, 200 do
        rows[i] = { _data = { member = i % 2 == 0 and WINNER or "carol", memberA = "Bad-", memberB = MEMBER } }
    end
    local real, calls = a.SF.NameUtil.NormalizeNameRealm, 0
    a.SF.NameUtil.NormalizeNameRealm = function(...) calls = calls + 1 return real(...) end
    local ids = Identity.AttributedMemberIds(rows)
    a.SF.NameUtil.NormalizeNameRealm = real
    local found = {}
    for _, id in ipairs(ids) do found[id] = true end
    check(found[WINNER] and found[MEMBER], "named members are found")
    check(calls < 250, "a repeated name is normalized once (" .. calls .. " calls for 600 names)")
end

do
    local _, a = World()
    local Identity = a.SF.LootHelperIdentity
    local rows = {
        -- Valid: full names, a name without a realm, and repeats of both.
        { _data = { member = WINNER, memberA = MEMBER, memberB = "Carol-Realm",
            sourceMember = "Dave", awardMember = WINNER, viewMember = "Dave" } },
        -- Invalid values are ignored; the valid name beside them is kept.
        { _data = { member = 42, memberA = true, memberB = false,
            sourceMember = {}, awardMember = "", viewMember = "Erin-Realm" } },
        { _data = {} },
        { _data = "not a table" },
        {},
    }
    local expected = { WINNER, MEMBER, "Carol-Realm", a.SF.NameUtil.NormalizeNameRealm("Dave"), "Erin-Realm" }
    table.sort(expected)

    local ids = Identity.AttributedMemberIds(rows)
    equal(table.concat(ids, ","), table.concat(expected, ","), "valid names, normalized, once each, in order")

    local reversed = {}
    for i = #rows, 1, -1 do reversed[#reversed + 1] = rows[i] end
    equal(table.concat(Identity.AttributedMemberIds(reversed), ","), table.concat(expected, ","),
        "the result does not depend on row order")
    equal(#Identity.AttributedMemberIds(nil), 0, "no history gives no names")
end

finish()
