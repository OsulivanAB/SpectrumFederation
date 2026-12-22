-- The /sflhsync status and requests output must report this client and real ages.
-- Run from the repository root: lua5.1 tests/lua/sync_debug_status_tests.lua

local failures, passes = 0, 0
local function check(cond, message)
    if cond then
        passes = passes + 1
        io.stdout:write("ok: " .. message .. "\n")
    else
        failures = failures + 1
        io.stderr:write("FAIL: " .. message .. "\n")
    end
end

local SF = { LootHelperSync = {} }
assert(loadfile("SpectrumFederation/modules/LootHelperSync/17_DebugSlash.lua"))("SpectrumFederation", SF)

local Sync = SF.LootHelperSync
Sync.state = { requests = { r1 = { id = "r1", kind = "NEED", createdAt = 100 } } }
function Sync:_SelfId() return "Owner-Garona" end
function Sync:_Now() return 130 end
function Sync:_EnsureSafeModeState() return {} end

local lines = {}
function Sync:_DebugPrintLine(fmt, ...)
    lines[#lines + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt
end
local function output(fn)
    lines = {}
    fn(Sync)
    return table.concat(lines, "\n")
end

local status = output(Sync._DebugPrintStatus)
check(status:find("Self=Owner-Garona", 1, true), "status reports the local player")
check(status:find("age=30.0s", 1, true), "status reports request age")
check(output(Sync._DebugPrintRequests):find("age=30.0s", 1, true), "requests report request age")

print(string.format("%d passed, %d failed", passes, failures))
os.exit(failures == 0 and 0 or 1)
