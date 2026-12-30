-- Runs long loot work in small slices so the game keeps drawing frames.
--
-- Jobs run one at a time, in the order posted. A job's run() executes in a
-- coroutine and may pause at any Step(), so it must only write data that nothing
-- else references yet. commit() then publishes the result on the main thread and
-- never pauses. Work that arrives for a pending job is queued behind it.
--
-- Lua 5.1 cannot pause through a C frame: pcall, a hooksecurefunc wrapper, a
-- table.sort comparator or a metamethod. Code reached from run() must call Step()
-- outside those, and use Sort() for large lists.

local _, SF = ...

local Jobs = SF.LootJobs or {}
SF.LootJobs = Jobs

-- CPU spent per frame before a job pauses.
Jobs.BUDGET_MS = 2
-- Entries held behind one job. Past this the job is finished at once instead,
-- so nothing is ever dropped.
Jobs.MAX_WAITING = 500

local queue, head, tail = {}, 1, 0
local active = nil
local armed = false
-- True inside Run(), so a commit that posts more work does not recurse.
local stepping = false
local draining = false
-- Key of the held call that is running now.
local replaying = nil
local sliceStart = 0

local function Now()
    return debugprofilestop()
end

-- Slicing needs a next-frame timer and a millisecond clock. Without them the
-- caller does the work directly.
function Jobs.CanSlice()
    return C_Timer ~= nil and C_Timer.After ~= nil and debugprofilestop ~= nil
end

local function InJob()
    local job = Jobs.running
    return job ~= nil and coroutine.running() == job.co
end
Jobs.InJob = InJob

-- Pause the running job when it has used its share of this frame.
function Jobs.Step()
    local job = Jobs.running
    if not job or draining then
        return
    end
    if Now() - sliceStart < Jobs.BUDGET_MS then
        return
    end
    if coroutine.running() ~= job.co then
        return
    end
    coroutine.yield()
end

-- table.sort that can pause. The result matches table.sort for a total order.
function Jobs.Sort(list, less)
    if not InJob() then
        return table.sort(list, less)
    end
    less = less or function(a, b) return a < b end
    local n = #list
    local source, target, width = list, {}, 1
    while width < n do
        for low = 1, n, width * 2 do
            local mid = math.min(low + width, n + 1)
            local high = math.min(low + width * 2, n + 1)
            local i, j = low, mid
            for k = low, high - 1 do
                Jobs.Step()
                if i < mid and (j >= high or not less(source[j], source[i])) then
                    target[k] = source[i]
                    i = i + 1
                else
                    target[k] = source[j]
                    j = j + 1
                end
            end
        end
        source, target, width = target, source, width * 2
    end
    if source ~= list then
        -- Never pause here: the list would hold some rows twice.
        for i = 1, n do
            list[i] = source[i]
        end
    end
end

local function ReportError(message)
    if geterrorhandler then
        geterrorhandler()(message)
    elseif SF.Debug then
        SF.Debug:Error("LOOTJOBS", "%s", tostring(message))
    end
end

-- Keeps errors visible without leaving the lane half updated.
local function CallOut(fn, ...)
    local args, count = { ... }, select("#", ...)
    xpcall(function() return fn(unpack(args, 1, count)) end, ReportError)
end

-- Module values that replay sets while it works. A job keeps its own copy, so
-- code that runs between slices never sees them.
local function SwapModuleState(values)
    local Identity = SF.LootHelperIdentity
    if Identity and Identity.SwapJobState then
        return Identity.SwapJobState(values)
    end
    return values
end

local function Pop()
    if head > tail then
        return nil
    end
    local item = queue[head]
    queue[head] = nil
    head = head + 1
    return item
end

-- Run a held call. It must not be queued again behind itself.
local function Execute(item)
    local outer = replaying
    replaying = item.key
    CallOut(item.call)
    replaying = outer
end

local function Complete(job, ok, result)
    active = nil
    local elapsed = job.startedAt and (Now() - job.startedAt) or 0
    if SF.Debug then
        SF.Debug:Verbose("LOOTJOBS", "Job %s %s: frames=%d cpuMs=%.0f maxSliceMs=%.1f elapsedMs=%.0f",
            tostring(job.key), ok and "done" or "failed", job.frames, job.cpuMs, job.maxSliceMs, elapsed)
    end
    Jobs.lastJob = { key = job.key, ok = ok, frames = job.frames, cpuMs = job.cpuMs, maxSliceMs = job.maxSliceMs }
    if ok then
        if job.commit then
            CallOut(job.commit, result)
        end
    elseif job.onError then
        CallOut(job.onError, result)
    end
end

-- Resume the active job for the rest of this frame.
local function Advance(job)
    job.co = job.co or coroutine.create(job.run)
    local started = Now()
    job.startedAt = job.startedAt or started
    local outer = SwapModuleState(job.moduleState)
    Jobs.running = job
    local ok, result = coroutine.resume(job.co)
    Jobs.running = nil
    job.moduleState = SwapModuleState(outer)
    local slice = Now() - started
    job.frames = job.frames + 1
    job.cpuMs = job.cpuMs + slice
    if slice > job.maxSliceMs then
        job.maxSliceMs = slice
    end
    if not ok then
        local trace = debugstack and debugstack(job.co) or debug and debug.traceback(job.co) or ""
        ReportError(tostring(result) .. "\n" .. trace)
        Complete(job, false, result)
    elseif coroutine.status(job.co) == "dead" then
        Complete(job, true, result)
    end
end

local Schedule

-- Run queued work until this frame's budget is spent.
local function Run()
    stepping = true
    sliceStart = Now()
    while true do
        if not active then
            local item = Pop()
            if not item then
                break
            end
            if item.run then
                active = item
            else
                Execute(item)
            end
        end
        if active then
            local job = active
            Advance(job)
            if active == job then
                break
            end
        end
        if Now() - sliceStart >= Jobs.BUDGET_MS then
            break
        end
    end
    stepping = false
    Schedule()
end

Schedule = function()
    if armed or (not active and head > tail) then
        return
    end
    armed = true
    C_Timer.After(0, function()
        armed = false
        if not draining and not Jobs.running then
            Run()
        end
    end)
end

local function Push(item)
    tail = tail + 1
    queue[tail] = item
end

local function NewJob(key, run, commit, onError)
    return { key = key, run = run, commit = commit, onError = onError, frames = 0, cpuMs = 0, maxSliceMs = 0 }
end

-- Add a job; callers check CanSlice() first. An idle lane runs its first slice
-- now, so small work completes before Post returns.
function Jobs.Post(key, run, commit, onError)
    local idle = not active and head > tail and not armed and not draining and not stepping
    Push(NewJob(key, run, commit, onError))
    if idle then
        Run()
    else
        Schedule()
    end
end

-- True while the job for this key has not been published.
function Jobs.HasJob(key)
    if key == nil then
        return false
    end
    if active and active.key == key then
        return true
    end
    for i = head, tail do
        local item = queue[i]
        if item and item.key == key and item.run then
            return true
        end
    end
    return false
end

-- True while a job or a held call for this key is queued.
function Jobs.IsPending(key)
    if key == nil then
        return false
    end
    if active and active.key == key then
        return true
    end
    for i = head, tail do
        if queue[i] and queue[i].key == key then
            return true
        end
    end
    return false
end

-- True while a held call is running.
function Jobs.IsReplaying()
    return replaying ~= nil
end

-- True when this held call is the last thing queued.
function Jobs.IsLast(call)
    return tail >= head and queue[tail].call == call
end

-- Drop one held call that has not run.
function Jobs.Remove(call)
    for i = head, tail do
        if queue[i] and queue[i].call == call then
            for j = i, tail - 1 do
                queue[j] = queue[j + 1]
            end
            queue[tail] = nil
            tail = tail - 1
            return true
        end
    end
    return false
end

-- Complete every queued item up to the last one for this key, in order, now.
-- For callers that cannot wait: it blocks for the remaining work.
function Jobs.Finish(key)
    if draining or Jobs.running or (key ~= nil and replaying == key) or not Jobs.IsPending(key) then
        return
    end
    draining = true
    local later = {}
    while Jobs.IsPending(key) do
        if active then
            Advance(active)
        else
            local item = Pop()
            if not item then
                break
            end
            if item.run then
                active = item
            elseif item.later then
                later[#later + 1] = item
            else
                Execute(item)
            end
        end
    end
    for i = 1, #later do
        Push(later[i])
    end
    draining = false
    Schedule()
end

-- True while a held call is queued.
function Jobs.HasWaiting()
    for i = head, tail do
        if queue[i] and not queue[i].run then
            return true
        end
    end
    return false
end

-- The key of the last queued item. A call deferred behind it runs after
-- everything queued now.
function Jobs.TailKey()
    if tail >= head then
        return queue[tail].key
    end
    return active and active.key or nil
end

-- Finish every job that has calls held behind it. Used before a change that
-- those calls must be applied ahead of. Bounded calls alone force nothing.
function Jobs.FinishWaiting()
    -- A held call already runs at its place in the queue; what follows it
    -- must wait its turn.
    if replaying ~= nil then
        return
    end
    local keys = {}
    for i = head, tail do
        local item = queue[i]
        if item and not item.run and not item.bounded then
            keys[item.key] = true
        end
    end
    for key in pairs(keys) do
        Jobs.Finish(key)
    end
end

-- Queue a call behind the job for this key. Returns false when nothing is
-- pending, so the caller should run it now.
function Jobs.Defer(key, call)
    if replaying == key or not Jobs.IsPending(key) then
        return false
    end
    local waiting = 0
    for i = head, tail do
        local item = queue[i]
        if item and item.key == key and not item.run and not item.bounded then
            waiting = waiting + 1
        end
    end
    if waiting >= Jobs.MAX_WAITING then
        Jobs.Finish(key)
        return false
    end
    Push({ key = key, call = call })
    Schedule()
    return true
end

-- Queue a call that nothing waits for, behind everything queued now. It never
-- runs inside a forced drain, and runs on a later frame even when nothing is
-- pending. The caller limits how many it queues.
function Jobs.Later(key, call)
    Push({ key = key, call = call, bounded = true, later = true })
    Schedule()
end

-- Like Defer for calls whose number the caller limits. They do not count
-- toward MAX_WAITING and never finish a job on their own.
function Jobs.DeferBounded(key, call)
    if replaying == key or not Jobs.IsPending(key) then
        return false
    end
    Push({ key = key, call = call, bounded = true })
    Schedule()
    return true
end
