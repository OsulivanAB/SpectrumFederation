-- Runs long loot work in small slices so the game keeps drawing frames.
--
-- Jobs run one at a time, in the order posted. A job's run() executes in a
-- coroutine and may pause at any Step(), so it must only write data that nothing
-- else references yet. commit() then publishes the result on the main thread and
-- never pauses. Nothing is ever finished early: a caller that needs the result
-- waits for the commit.
--
-- Lua 5.1 cannot pause through a C frame: pcall, a hooksecurefunc wrapper, a
-- table.sort comparator or a metamethod. Code reached from run() must call Step()
-- outside those, and use Sort() for large lists.

local _, SF = ...

local Jobs = SF.LootJobs or {}
SF.LootJobs = Jobs

-- CPU spent per frame before a job pauses.
Jobs.BUDGET_MS = 2
Jobs.COMBAT_BUDGET_MS = 1

local queue = {}
local active = nil
local armed = false
-- True inside Run(), so a commit that posts more work does not recurse.
local stepping = false
local sliceStart = 0
local sliceBudget = Jobs.BUDGET_MS
local atomicDepth = 0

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
    if not job or atomicDepth > 0 or Now() - sliceStart < sliceBudget then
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

-- Run fn without pausing. Use it inside a job around changes to data other
-- code can see, so that nothing observes them half done.
function Jobs.Atomic(fn, ...)
    atomicDepth = atomicDepth + 1
    local ok, a, b = pcall(fn, ...)
    atomicDepth = atomicDepth - 1
    if not ok then
        error(a, 0)
    end
    return a, b
end

local function ReportError(message)
    if geterrorhandler then
        geterrorhandler()(message)
    elseif SF.Debug then
        SF.Debug:Error("LOOTJOBS", "%s", tostring(message))
    end
end

-- Keeps errors visible without leaving the lane half updated.
function Jobs.CallOut(fn, ...)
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

local function Complete(job, ok, result)
    active = nil
    local elapsed = job.startedAt and (Now() - job.startedAt) or 0
    if SF.Debug then
        SF.Debug:Verbose("LOOTJOBS", "Job %s %s: frames=%d cpuMs=%.0f maxSliceMs=%.1f elapsedMs=%.0f",
            tostring(job.key), ok and "done" or "failed", job.frames, job.cpuMs, job.maxSliceMs, elapsed)
    end
    -- Read by the opt-in performance probe.
    Jobs.lastJob = { key = job.key, ok = ok, frames = job.frames, cpuMs = job.cpuMs, maxSliceMs = job.maxSliceMs }
    if ok then
        if job.commit then
            Jobs.CallOut(job.commit, result)
        end
    elseif job.onError then
        Jobs.CallOut(job.onError, result)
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

local function FrameBudget()
    local busy = (InCombatLockdown and InCombatLockdown())
        or (IsEncounterInProgress and IsEncounterInProgress())
    return busy and Jobs.COMBAT_BUDGET_MS or Jobs.BUDGET_MS
end

-- Run queued work until this frame's budget is spent.
local function Run()
    stepping = true
    sliceStart = Now()
    sliceBudget = FrameBudget()
    while true do
        -- Work on a live profile goes ahead of a background job that can wait.
        -- The waiting job keeps its place and resumes afterwards.
        if active and active.background and queue[1] and queue[1].urgent then
            local i = 1
            while queue[i] and queue[i].urgent do
                i = i + 1
            end
            table.insert(queue, i, active)
            active = nil
        end
        if not active then
            active = table.remove(queue, 1)
            if not active then
                break
            end
        end
        local job = active
        Advance(job)
        if active == job or Now() - sliceStart >= sliceBudget then
            break
        end
    end
    stepping = false
    Schedule()
end

Schedule = function()
    if armed or (not active and #queue == 0) then
        return
    end
    armed = true
    C_Timer.After(0, function()
        armed = false
        if not Jobs.running then
            Run()
        end
    end)
end

-- Add a job; callers check CanSlice() first. An idle lane runs its first slice
-- now, so small work completes before Post returns.
-- opts.urgent puts the job ahead of others; opts.background lets urgent jobs
-- interrupt it between slices.
function Jobs.Post(key, run, commit, onError, opts)
    local job = { key = key, run = run, commit = commit, onError = onError, frames = 0, cpuMs = 0, maxSliceMs = 0,
        urgent = opts and opts.urgent or false, background = opts and opts.background or false }
    local idle = not active and #queue == 0 and not armed and not stepping and not Jobs.running
    if job.urgent then
        table.insert(queue, 1, job)
    else
        queue[#queue + 1] = job
    end
    if idle then
        Run()
    else
        Schedule()
    end
end

-- True while the job for this key has not been published.
function Jobs.HasJob(key)
    if active and active.key == key then
        return true
    end
    for i = 1, #queue do
        if queue[i].key == key then
            return true
        end
    end
    return false
end

-- True when no job is running or waiting.
function Jobs.IsIdle()
    return not active and #queue == 0
end
