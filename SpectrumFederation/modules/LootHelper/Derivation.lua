-- Keeps a profile's derived state (totals, roles, admins, gear and BiS view) in
-- step with its history without blocking the game.
--
-- History rows are the facts. They are written synchronously by the normal
-- writers. Rows that can be applied to the current view exactly are applied
-- there. For any other change the view is marked stale, and a background job
-- replays a detached copy of the profile and then swaps the result in. Until
-- then the previous complete view stays in place, labelled as updating, and no
-- automatic BiS result or gear correction is decided from it.
--
-- Admin and relationship decisions do not wait: they depend only on the small
-- set of relationship and admin rows, which is replayed on demand.

local _, SF = ...

local Derivation = SF.LootDerivation or {}
SF.LootDerivation = Derivation

-- Rows written while a job ran are applied to its result. Past this many, the
-- job runs again instead.
Derivation.MAX_TAIL_ROWS = 50

local Jobs = SF.LootJobs

local runtime = setmetatable({}, { __mode = "k" })
-- Profiles with a batch of rows part way through merging.
local intake = setmetatable({}, { __mode = "k" })
local publishListeners = {}

local MemberId

local function State(profile)
    local st = runtime[profile]
    if not st then
        st = { callbacks = {} }
        runtime[profile] = st
    end
    return st
end

local function Step()
    if Jobs.running then
        Jobs.Step()
    end
end

local function EventTypes()
    return SF.LootLogEventTypes or {}
end

local function RowType(row)
    return row and ((row.GetEventType and row:GetEventType()) or row._eventType)
end

-- Rows that decide relationships, admins, or profile settings.
function Derivation.IsControlType(eventType)
    local types = EventTypes()
    return eventType == types.MAIN_SWAP
        or eventType == types.CHARACTER_LINK
        or eventType == types.CHARACTER_UNLINK
        or eventType == types.ADMIN_ADDED
        or eventType == types.ADMIN_REMOVED
        or eventType == types.ROLE_CHANGE
        or eventType == types.LOOT_MODE_CHANGE
        or eventType == types.REWARD_POT_CONFIG_CHANGE
end

-- The control rows of a history, in the history's order. PROFILE_CREATION is
-- kept because replay reads the owner from it when the profile has none.
function Derivation.ControlRows(logs)
    local out = {}
    local creation = EventTypes().PROFILE_CREATION
    local isControl = Derivation.IsControlType
    for i = 1, #(logs or {}) do
        local row = logs[i]
        local eventType = RowType(row)
        if isControl(eventType) or eventType == creation then
            out[#out + 1] = row
        end
    end
    return out
end

function Derivation.IsStale(profile)
    return type(profile) == "table" and profile._derivedStale == true
end

-- Function A batch merges over several frames. Until EndIntake the view lacks
-- rows already received, so it is updating.
function Derivation.BeginIntake(profile)
    local record = intake[profile] or { count = 0, outcomes = {} }
    record.count = record.count + 1
    intake[profile] = record
end

function Derivation.EndIntake(profile)
    local record = intake[profile]
    if not record then
        return
    end
    record.count = record.count - 1
    if record.count > 0 then
        return
    end
    intake[profile] = nil
    for _, waiter in pairs(record.waiters or {}) do
        Jobs.CallOut(Derivation.WhenCurrent, profile, waiter.key, waiter.fn)
    end
    local keys = {}
    for key in pairs(record.outcomes) do
        keys[#keys + 1] = key
    end
    if #keys > 0 then
        table.sort(keys)
        profile:WriteDeferredBisOutcomes(keys)
    end
end

-- True while a batch of rows is still being added, whatever the view's state.
function Derivation.IsTakingRows(profile)
    return profile ~= nil and intake[profile] ~= nil
end

-- Function True while what is shown, or what would be decided from it, can lack
-- history the client already has.
function Derivation.IsUpdating(profile)
    return Derivation.IsStale(profile) or (profile ~= nil and intake[profile] ~= nil)
end

-- Function Run fn once the view is neither stale nor part way through a merge.
-- Only the latest fn for a key waits.
function Derivation.WhenCurrent(profile, key, fn)
    local record = intake[profile]
    if record then
        record.waiters = record.waiters or {}
        record.waiters[key] = { key = key, fn = fn }
        return
    end
    if not Derivation.IsStale(profile) then
        fn(profile)
        return
    end
    local st = State(profile)
    st.waiters = st.waiters or {}
    local first = st.waiters[key] == nil
    st.waiters[key] = fn
    if first then
        Derivation.Request(profile, {
            onPublished = function(current)
                local waiting = st.waiters[key]
                st.waiters[key] = nil
                if waiting then
                    Derivation.WhenCurrent(current, key, waiting)
                end
            end,
        })
    end
end

-- The relationships and admin grants as of the latest rows, whether or not the
-- full view has caught up. controlRows saves a second scan of history when the
-- caller has just collected them.
function Derivation.Authority(profile, controlRows)
    local st = State(profile)
    if not st.authority then
        local Identity = SF.LootHelperIdentity
        local legacy = Identity.EnsureLegacyCanonicalAdmins(profile)
        local result = Identity.Replay(controlRows or Derivation.ControlRows(profile._lootLogs), {
            owner = profile._owner,
            legacyAdmins = legacy,
            members = profile._members,
            authorityOnly = true,
        })
        -- Totals are not replayed here: keep the last published ones.
        for _, member in ipairs(profile._members or {}) do
            local id = MemberId(member)
            if id and result.points then
                if not result.identityOf[id] then
                    result.identityOf[id] = { id }
                    result.members[#result.members + 1] = id
                end
                result.points[id] = member.pointBalance or 0
                result.attendance[id] = member.attendanceBalance or 0
                result.armor[id] = member.armor or result.armor[id]
            end
        end
        st.authority = result
    end
    return st.authority
end

function Derivation.InvalidateAuthority(profile)
    local st = runtime[profile]
    if st then
        st.authority = nil
    end
end

-- Function Called after a job's result has been swapped in.
-- @param fn function fn(profile, stale)
function Derivation.AddPublishListener(fn)
    publishListeners[#publishListeners + 1] = fn
end

local function CopyArray(list)
    local out = {}
    for i = 1, #(list or {}) do
        out[i] = list[i]
    end
    return out
end

local function CloneMember(member)
    local copy = setmetatable({}, getmetatable(member))
    for key, value in pairs(member) do
        copy[key] = value
    end
    if type(member.armor) == "table" then
        local armor = {}
        for slot, used in pairs(member.armor) do
            armor[slot] = used
        end
        copy.armor = armor
    end
    return copy
end

function MemberId(member)
    return (member.GetFullIdentifier and member:GetFullIdentifier()) or member.identifier
end

-- A copy that replay can write to freely. Rows are shared: they are never
-- edited, only inserted or swapped whole.
local function Shadow(profile, rows)
    -- Shared, not copied: a run that is superseded has already said what it said.
    profile._warnedUnrosteredRestore = profile._warnedUnrosteredRestore or {}
    local adminUsers = CopyArray(profile._adminUsers)
    local legacy = type(profile._legacyCanonicalAdmins) == "table"
        and CopyArray(profile._legacyCanonicalAdmins) or nil
    local roster = CopyArray(profile._members)
    local members = {}
    for i = 1, #roster do
        members[i] = CloneMember(roster[i])
        Step()
    end
    return setmetatable({
        _profileId = profile._profileId,
        _profileName = profile._profileName,
        _author = profile._author,
        _owner = profile._owner,
        _adminUsers = adminUsers,
        _legacyCanonicalAdmins = legacy,
        _warnedUnrosteredRestore = profile._warnedUnrosteredRestore,
        _lootLogs = rows,
        _logById = profile._logById,
        _members = members,
    }, getmetatable(profile))
end

local function Compute(profile)
    local Identity = SF.LootHelperIdentity
    -- No pause while copying: a row inserted midway would shift the rest.
    local rows = CopyArray(profile._lootLogs)
    local shadow = Shadow(profile, rows)
    local normalized = shadow.NormalizeStoredFingerprints and shadow:NormalizeStoredFingerprints() or nil
    Identity.ApplyToProfileMembers(shadow)
    return { shadow = shadow, normalized = normalized, last = rows[#rows] }
end

-- Swap a computed view into the live profile. No history is read here, so the
-- cost does not grow with it.
local function Publish(profile, st, result)
    if st.superseded then
        -- Computed from rows that have since been replaced: keep the previous
        -- view and compute again. Callbacks wait for that result.
        st.superseded, st.marked = nil, nil
        st.running = false
        st.tail = nil
        profile._derivedStale = true
        Derivation.Request(profile)
        return
    end
    local shadow = result.shadow
    local tail = st.tail or {}
    st.running = false
    st.tail = nil

    -- One row per character, as replay leaves the roster. Rows added while the
    -- job ran are kept.
    local roster = {}
    for _, member in ipairs(profile._members or {}) do
        local id = MemberId(member)
        if id then
            roster[id] = member
        end
    end
    for _, computed in ipairs(shadow._members or {}) do
        local id = MemberId(computed)
        local member = id and roster[id]
        if member then
            member.pointBalance = computed.pointBalance
            member.attendanceBalance = computed.attendanceBalance
            member.armor = computed.armor
            member.specId = computed.specId
            member.role = computed.role
        elseif id then
            roster[id] = computed
        end
    end
    local members = {}
    for _, member in pairs(roster) do
        members[#members + 1] = member
    end
    table.sort(members, function(a, b)
        return MemberId(a) < MemberId(b)
    end)
    profile._members = members
    profile._memberById = nil
    profile._adminUsers = shadow._adminUsers
    profile._legacyCanonicalAdmins = shadow._legacyCanonicalAdmins
    profile._warnedUnrosteredRestore = shadow._warnedUnrosteredRestore
    profile._identityProjection = shadow._identityProjection
    profile._causalDependents = shadow._causalDependents
    for _, row in ipairs(result.normalized or {}) do
        local id = row:GetID()
        if profile._logById and profile._logById[id] == row then
            profile._logFingerprintIndex[id] = row:GetFingerprint()
        end
    end
    if result.normalized and #result.normalized > 0 and profile._MarkIntegritySummaryDirty then
        profile:_MarkIntegritySummaryDirty()
        profile:WarmSyncSummaries()
    end
    Derivation.InvalidateAuthority(profile)

    -- Rows written while the job ran are not in its result yet.
    local stale = st.marked == true
    st.marked = nil
    local control = false
    for i = 1, #tail do
        control = control or Derivation.IsControlType(RowType(tail[i]))
    end
    if #tail > Derivation.MAX_TAIL_ROWS then
        stale = true
        SF.LootHelperIdentity.MarkViewBehind(profile)
    else
        local Identity = SF.LootHelperIdentity
        for i = 1, #tail do
            Identity.NoteLogCausalDependents(profile, tail[i])
        end
        local last = result.last
        for i = 1, #tail do
            local inOrder = not last or profile:_CompareLogs(last, tail[i])
            if inOrder then
                last = tail[i]
            end
            if not profile:ApplyRowToView(tail[i], inOrder) then
                stale = true
            end
        end
    end
    if control then
        profile:ApplyControlRows()
    end
    if st.overlay then
        st.overlay = nil
        profile:ApplyRowRoles()
    end
    profile._derivedStale = stale or nil

    local profileId = profile._profileId
    if not st.inline and SF.LootHelperEvents and SF.LootHelperEvents.NotifyDataChanged then
        SF.LootHelperEvents:NotifyDataChanged("DERIVED:PUBLISH", { profileId = profileId })
    end
    for i = 1, #publishListeners do
        Jobs.CallOut(publishListeners[i], profile, stale)
    end
    if stale then
        Derivation.Request(profile)
        return
    end
    local callbacks = st.callbacks
    st.callbacks = {}
    for i = 1, #callbacks do
        Jobs.CallOut(callbacks[i], profile)
    end
end

-- Function Recompute a profile's derived state in the background.
-- Without a frame timer the work is done at once.
-- @param profile table
-- @param opts table|nil { overlay = apply row role grants after publishing,
--     onPublished = fn(profile) once the view is current,
--     covered = only stored rows changed: a queued job will copy them and a
--     running one is told of each (NoteRow), so neither has to start over }
function Derivation.Request(profile, opts)
    -- A profile still being built is replayed by the job building it.
    if type(profile) ~= "table" or profile._detached then
        return
    end
    local st = State(profile)
    if opts then
        if opts.overlay then
            st.overlay = true
        end
        if opts.onPublished then
            st.callbacks[#st.callbacks + 1] = opts.onPublished
        end
    end
    -- A queued job copies the history when it starts, so it sees this change.
    if st.queued then
        return
    end
    if st.running then
        if not (opts and opts.covered) then
            st.marked = true
        end
        return
    end
    if not Jobs.CanSlice() then
        st.running = true
        st.tail = {}
        local ok, result = pcall(Compute, profile)
        if not ok then
            st.running = false
            st.tail = nil
            error(result, 0)
        end
        st.inline = true
        Publish(profile, st, result)
        st.inline = false
        return
    end
    st.queued = true
    st.inline = true
    local active = SF.lootHelperDB and SF.lootHelperDB.activeProfileId
    Jobs.Post("derive:" .. tostring(profile._profileId), function()
        st.queued = false
        st.running = true
        st.marked, st.superseded = nil, nil
        st.tail = {}
        return Compute(profile)
    end, function(result)
        Publish(profile, st, result)
    end, function()
        -- The previous view stays, still marked stale. The next change retries.
        st.running = false
        st.queued = false
        st.superseded = nil
        st.tail = nil
    end, { urgent = active ~= nil and active == profile._profileId })
    st.inline = false
end

-- Function The current view no longer matches the history.
function Derivation.MarkStale(profile, opts)
    if type(profile) ~= "table" then
        return
    end
    profile._derivedStale = true
    Derivation.Request(profile, opts)
end

-- Function A stored row was replaced. Unlike a new row, that cannot be applied on
-- top of a result computed from the old one.
function Derivation.Supersede(profile)
    local st = runtime[profile]
    if not st then
        return
    end
    st.authority = nil
    if st.running then
        st.superseded = true
    end
end

-- Function Writers report each new row, so a running job can apply it afterwards.
function Derivation.NoteRow(profile, row)
    local st = runtime[profile]
    if st and st.running and st.tail then
        st.tail[#st.tail + 1] = row
    end
end

-- Function True while a job for this profile is queued or running.
function Derivation.IsBusy(profile)
    local st = runtime[profile]
    return st ~= nil and (st.queued == true or st.running == true)
end

-- Function Decide an award's automatic BiS result once the view is current.
-- Permissions are checked again then.
function Derivation.DeferOutcome(profile, awardKey)
    local record = intake[profile]
    if record then
        record.outcomes[awardKey] = true
        return
    end
    local st = State(profile)
    if not st.outcomes then
        st.outcomes = {}
        Derivation.Request(profile, {
            onPublished = function(current)
                local keys = {}
                for key in pairs(st.outcomes or {}) do
                    keys[#keys + 1] = key
                end
                st.outcomes = nil
                table.sort(keys)
                current:WriteDeferredBisOutcomes(keys)
            end,
        })
    end
    st.outcomes[awardKey] = true
end
