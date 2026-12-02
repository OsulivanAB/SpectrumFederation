-- Production-Lua Raid Signup over Guild Gossip tests (#494).
-- Run from repository root: lua5.1 tests/lua/raid_signup_gossip_tests.lua

local failures = 0
local passes = 0

local function fail(message)
    failures = failures + 1
    io.stderr:write("FAIL: " .. message .. "\n")
end

local function pass(message)
    passes = passes + 1
    io.stdout:write("ok: " .. message .. "\n")
end

local function assertTrue(cond, message)
    if cond then pass(message) else fail(message) end
end

local function assertEq(actual, expected, message)
    if actual == expected then
        pass(message)
    else
        fail(string.format("%s (expected %s, got %s)", message, tostring(expected), tostring(actual)))
    end
end

local function assertNil(actual, message)
    if actual == nil then pass(message) else fail(message .. " (got " .. tostring(actual) .. ")") end
end

---------------------------------------------------------------------------
-- Minimal table serializer for C_EncodingUtil CBOR/Base64 mocks
---------------------------------------------------------------------------

local function ser(v, seen)
    seen = seen or {}
    local t = type(v)
    if v == nil then return "N"
    elseif t == "boolean" then return v and "T" or "F"
    elseif t == "number" then return "#" .. tostring(v) .. ";"
    elseif t == "string" then return "$" .. #v .. ":" .. v
    elseif t == "table" then
        if seen[v] then return "@"
        end
        seen[v] = true
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        local parts = {}
        for i = 1, #keys do
            local k = keys[i]
            parts[#parts + 1] = ser(k, seen) .. "=" .. ser(v[k], seen)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    return "?"
end

local function deser(s, i)
    i = i or 1
    local c = s:sub(i, i)
    if c == "N" then return nil, i + 1
    elseif c == "T" then return true, i + 1
    elseif c == "F" then return false, i + 1
    elseif c == "#" then
        local j = s:find(";", i + 1, true)
        return tonumber(s:sub(i + 1, j - 1)), j + 1
    elseif c == "$" then
        local colon = s:find(":", i + 1, true)
        local n = tonumber(s:sub(i + 1, colon - 1))
        local v = s:sub(colon + 1, colon + n)
        return v, colon + n + 1
    elseif c == "{" then
        local t = {}
        i = i + 1
        if s:sub(i, i) == "}" then return t, i + 1 end
        while true do
            local k, ni = deser(s, i)
            assert(s:sub(ni, ni) == "=", "bad ser")
            local v, nj = deser(s, ni + 1)
            t[k] = v
            i = nj
            local ch = s:sub(i, i)
            if ch == "}" then return t, i + 1 end
            assert(ch == ",", "bad ser sep")
            i = i + 1
        end
    end
    error("bad ser at " .. i)
end

---------------------------------------------------------------------------
-- Shared simulated world
---------------------------------------------------------------------------

local world = {
    time = 1000,
    fps = 60,
    combat = false,
    loading = false,
    chat = {},
    prints = {},
    guild = {
        inGuild = true,
        name = "Spectrum",
        realm = "Garona",
        clubId = 42,
        ranks = { "Guild Master", "Officer", "Veteran", "Member", "Initiate" },
        members = {
            { name = "Alice-Garona", guid = "Player-1-Alice", rankOrder = 1, online = true },
            { name = "Bob-Garona", guid = "Player-1-Bob", rankOrder = 4, online = true },
            { name = "Carol-Garona", guid = "Player-1-Carol", rankOrder = 4, online = true },
            { name = "Dave-Garona", guid = "Player-1-Dave", rankOrder = 4, online = true },
        },
    },
    wire = {}, -- queued deliveries
    clients = {},
    rosterEvents = {},
    guildRosterLastCall = {},
}

function GetTime() return world.time end
function time() return math.floor(world.time) end
function GetServerTime() return math.floor(world.time) end
function GetFramerate() return world.fps end
function UnitAffectingCombat() return world.combat end
function IsLoadingScreenShown() return world.loading end
function IsInGuild() return world.guild.inGuild end
function GetGuildInfo(unit)
    if unit == "player" and world.guild.inGuild then
        return world.guild.name, "Rank", 0, world.guild.realm
    end
end
function GetNumGuildMembers() return #world.guild.members, #world.guild.members, #world.guild.members end
function GetGuildRosterInfo(i)
    local m = world.guild.members[i]
    if not m then return end
    local rankIndex = (tonumber(m.rankOrder) or 1) - 1
    return m.name, world.guild.ranks[m.rankOrder] or "Rank", rankIndex, 80, "Warrior", "Zone",
        "", "", m.online, 0, "WARRIOR", 0, 0, false, false, 0, m.guid
end
function GuildControlGetNumRanks()
    return #world.guild.ranks
end
function GuildControlGetRankName(i)
    return world.guild.ranks[i]
end
-- timers must be declared before GuildRoster closes over it (Lua local scope).
local timers = {}
local function installTimers()
    C_Timer = {
        After = function(delay, fn)
            timers[#timers + 1] = {
                at = world.time + delay,
                fn = fn,
                kind = "after",
                owner = world._unitName,
            }
        end,
        NewTimer = function(delay, fn)
            local h = {
                at = world.time + delay,
                fn = fn,
                kind = "timer",
                cancelled = false,
                owner = world._unitName,
            }
            function h:Cancel() self.cancelled = true end
            timers[#timers + 1] = h
            return h
        end,
        NewTicker = function(interval, fn)
            local h = {
                interval = interval,
                fn = fn,
                kind = "ticker",
                cancelled = false,
                nextAt = world.time + interval,
                owner = world._unitName,
            }
            function h:Cancel() self.cancelled = true end
            timers[#timers + 1] = h
            return h
        end,
    }
end
installTimers()
C_GuildInfo = {
    GuildRoster = function()
        -- Retail ignores GuildRoster() when the last call was <10s ago; model
        -- that throttle per simulated client and deliver GUILD_ROSTER_UPDATE
        -- asynchronously only for calls that clear it.
        if world.autoRosterEvent == false then
            return
        end
        local key = world._unitName or world._sendAs or "unknown"
        world.guildRosterLastCall = world.guildRosterLastCall or {}
        local now = world.time
        local last = world.guildRosterLastCall[key]
        world.guildRosterLastCall[key] = now
        if type(last) == "number" and (now - last) < 10 then
            return
        end
        world.rosterEvents = world.rosterEvents or {}
        world.rosterEvents[#world.rosterEvents + 1] = { at = now + 0.1, key = key }
    end,
}
C_GuildInfo.GetGuildRankOrder = function(guid)
    for _, m in ipairs(world.guild.members) do
        if m.guid == guid then
            return m.rankOrder
        end
    end
    return nil
end
C_Club = { GetGuildClubId = function() return world.guild.clubId end }
function GetRealmName() return "Garona" end
function strtrim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
function UnitFullName() return world._unitName, "Garona" end
function UnitName() return world._unitName end

function CreateFrame()
    local f = { events = {} }
    function f:RegisterEvent(e) self.events[e] = true end
    function f:UnregisterAllEvents() self.events = {} end
    function f:SetScript(name, fn) self[name] = fn end
    return f
end

C_EncodingUtil = {
    SerializeCBOR = function(t) return ser(t) end,
    DeserializeCBOR = function(s) return select(1, deser(s, 1)) end,
    EncodeBase64 = function(s) return "B64" .. s end,
    DecodeBase64 = function(s)
        if s:sub(1, 3) == "B64" then return s:sub(4) end
        return s
    end,
}

C_ChatInfo = {
    RegisterAddonMessagePrefix = function() return true end,
}

local chatOutput = {}
DEFAULT_CHAT_FRAME = {
    AddMessage = function(_, msg)
        chatOutput[#chatOutput + 1] = tostring(msg)
    end,
}
function print(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
    chatOutput[#chatOutput + 1] = table.concat(parts, "\t")
end

---------------------------------------------------------------------------
-- AceComm / LibStub mock with multipart + alternate-instance support
---------------------------------------------------------------------------

local function makeAceComm(label)
    local AceComm = {
        label = label or "vendored",
        embeds = {},
        multipart_spool = {},
        callbacks_by_prefix = {},
    }
    function AceComm:Embed(target)
        target.SendCommMessage = function(self, prefix, text, distribution, targetName, prio, callbackFn, callbackArg)
            return AceComm:SendCommMessage(prefix, text, distribution, targetName, prio, callbackFn, callbackArg)
        end
        target.RegisterComm = function(self, prefix, method)
            return AceComm:RegisterComm(self, prefix, method)
        end
        AceComm.embeds[target] = true
    end
    function AceComm:RegisterComm(owner, prefix, method)
        AceComm.callbacks_by_prefix[prefix] = AceComm.callbacks_by_prefix[prefix] or {}
        local fn = method
        if type(method) == "string" then
            fn = function(_, ...) return owner[method](owner, ...) end
        end
        table.insert(AceComm.callbacks_by_prefix[prefix], { owner = owner, fn = fn })
    end
    function AceComm:Fire(prefix, text, distribution, sender)
        local list = AceComm.callbacks_by_prefix[prefix] or {}
        for _, entry in ipairs(list) do
            entry.fn(entry.owner, prefix, text, distribution, sender)
        end
    end
    function AceComm:OnReceiveMultipartFirst(prefix, message, distribution, sender)
        local key = prefix .. "\t" .. distribution .. "\t" .. sender
        AceComm.multipart_spool[key] = message
    end
    function AceComm:OnReceiveMultipartNext(prefix, message, distribution, sender)
        local key = prefix .. "\t" .. distribution .. "\t" .. sender
        local old = AceComm.multipart_spool[key]
        if not old then return end
        if type(old) ~= "table" then
            AceComm.multipart_spool[key] = { old, message }
        else
            old[#old + 1] = message
        end
    end
    function AceComm:OnReceiveMultipartLast(prefix, message, distribution, sender)
        local key = prefix .. "\t" .. distribution .. "\t" .. sender
        local old = AceComm.multipart_spool[key]
        if not old then return end
        AceComm.multipart_spool[key] = nil
        local full
        if type(old) == "table" then
            old[#old + 1] = message
            full = table.concat(old, "")
        else
            full = old .. message
        end
        AceComm:Fire(prefix, full, distribution, sender)
    end
    function AceComm:SendCommMessage(prefix, text, distribution, target, prio, callbackFn, callbackArg)
        local textlen = #text
        local sender = world._sendAs or ((world._unitName and (world._unitName .. "-Garona")) or "Unknown-Garona")
        -- Deliver through world wire to all / target clients.
        world.wire[#world.wire + 1] = {
            prefix = prefix,
            text = text,
            distribution = distribution,
            target = target,
            sender = sender,
            prio = prio,
            ace = AceComm,
        }
        -- Match AceComm callback shape: (callbackArg, sent, textlen, sendResult)
        if callbackFn then
            callbackFn(callbackArg, textlen, textlen, true)
        end
    end
    return AceComm
end

local activeAceComm = makeAceComm("vendored")
LibStub = function(name, quiet)
    if name == "AceComm-3.0" then
        return activeAceComm
    end
    if quiet then return nil end
    error("missing " .. tostring(name))
end

---------------------------------------------------------------------------
-- Client factory loading production modules
---------------------------------------------------------------------------

local MODULES = {
    "SpectrumFederation/modules/NameUtil.lua",
    "SpectrumFederation/modules/LootHelper/SyncProtocol.lua",
    "SpectrumFederation/modules/LootHelper/Comm.lua",
    "SpectrumFederation/modules/GuildGossip/01_Constants.lua",
    "SpectrumFederation/modules/GuildGossip/02_Util.lua",
    "SpectrumFederation/modules/GuildGossip/03_Codec.lua",
    "SpectrumFederation/modules/GuildGossip/04_ReceiveGuard.lua",
    "SpectrumFederation/modules/GuildGossip/05_GuildAdapter.lua",
    "SpectrumFederation/modules/GuildGossip/06_Scheduler.lua",
    "SpectrumFederation/modules/GuildGossip/07_Index.lua",
    "SpectrumFederation/modules/GuildGossip/08_Providers.lua",
    "SpectrumFederation/modules/GuildGossip/09_Engine.lua",
    "SpectrumFederation/modules/GuildGossip/10_PublicAPI.lua",
    "SpectrumFederation/modules/RaidSignup/Coverage.lua",
    "SpectrumFederation/modules/RaidSignup/State.lua",
    "SpectrumFederation/modules/RaidSignup/Authority.lua",
    "SpectrumFederation/modules/RaidSignup/Operations.lua",
    "SpectrumFederation/modules/RaidSignup/Gossip.lua",
}

local function makeClient(name)
    local SF = {
        name = name,
        debugEnabled = false,
        debugLogs = {},
        chat = {},
    }
    function SF:Now() return world.time end
    function SF:PrintSuccess(m) SF.chat[#SF.chat + 1] = m end
    function SF:PrintError(m) SF.chat[#SF.chat + 1] = m end
    function SF:PrintWarning(m) SF.chat[#SF.chat + 1] = m end
    function SF:PrintInfo(m) SF.chat[#SF.chat + 1] = m end
    function SF:SystemMessage(m) SF.chat[#SF.chat + 1] = m end
    SF.Debug = {
        IsEnabled = function() return SF.debugEnabled end,
        Verbose = function(_, _, fmt, ...)
            if SF.debugEnabled then
                SF.debugLogs[#SF.debugLogs + 1] = string.format(tostring(fmt), ...)
            end
        end,
        Info = function(_, _, fmt, ...)
            if SF.debugEnabled then
                SF.debugLogs[#SF.debugLogs + 1] = string.format(tostring(fmt), ...)
            end
        end,
        Warn = function(_, _, fmt, ...)
            if SF.debugEnabled then
                SF.debugLogs[#SF.debugLogs + 1] = string.format(tostring(fmt), ...)
            end
        end,
        Error = function(_, _, fmt, ...)
            if SF.debugEnabled then
                SF.debugLogs[#SF.debugLogs + 1] = string.format(tostring(fmt), ...)
            end
        end,
    }

    world._unitName = name
    for _, path in ipairs(MODULES) do
        local chunk = assert(loadfile(path))
        chunk("SpectrumFederation", SF)
    end
    SF.LootHelperComm:Init()
    SF.GuildGossip.Init()
    -- Force guild ready with shared roster.
    SF.GuildGossip.RefreshGuildState()
    SF._name = name
    world.clients[name] = SF
    return SF
end

local function deliverWire()
    local batch = world.wire
    world.wire = {}
    for _, msg in ipairs(batch) do
        for cname, SF in pairs(world.clients) do
            local full = cname .. "-Garona"
            local deliver = false
            if msg.distribution == "GUILD" and msg.sender ~= full then
                deliver = true
            elseif msg.distribution == "WHISPER" and msg.target == full then
                deliver = true
            end
            if deliver and SF.LootHelperComm and SF.LootHelperComm.OnCommReceived then
                world._unitName = cname
                SF.LootHelperComm:OnCommReceived(msg.prefix, msg.text, msg.distribution, msg.sender)
            end
        end
    end
end

local function pumpClient(cname, SF)
    world._unitName = cname
    world._sendAs = cname .. "-Garona"
    if SF.LootHelperComm and SF.LootHelperComm._PumpQueue then
        SF.LootHelperComm:_PumpQueue()
    end
    world._sendAs = nil
end

local function advanceTime(dt)
    local target = world.time + dt
    while world.time < target do
        world.time = world.time + 0.05
        -- Fire due timers/tickers with correct sender context when possible.
        for _, h in ipairs(timers) do
            if not h.cancelled then
                if h.kind == "ticker" and world.time >= (h.nextAt or 0) then
                    if h.owner then
                        world._unitName = h.owner
                        world._sendAs = h.owner .. "-Garona"
                    end
                    h.fn()
                    h.nextAt = world.time + h.interval
                    world._sendAs = nil
                elseif (h.kind == "timer" or h.kind == "after") and h.at and world.time >= h.at and not h.fired then
                    h.fired = true
                    if h.owner then
                        world._unitName = h.owner
                        world._sendAs = h.owner .. "-Garona"
                    end
                    h.fn()
                    world._sendAs = nil
                end
            end
        end
        if world.rosterEvents and #world.rosterEvents > 0 then
            local keep = {}
            for _, ev in ipairs(world.rosterEvents) do
                if world.time >= ev.at then
                    for cname, SF in pairs(world.clients) do
                        if cname == ev.key then
                            world._unitName = cname
                            world._sendAs = cname .. "-Garona"
                            local GG = SF.GuildGossip
                            local g = GG and GG._guild
                            local frame = g and g.frame
                            if frame and frame.OnEvent then
                                frame.OnEvent(frame, "GUILD_ROSTER_UPDATE")
                            end
                            local dr = GG and GG._demandRoster
                            local waitFrame = dr and dr.waitFrame
                            if dr and dr.waitActive and waitFrame and waitFrame.OnEvent then
                                waitFrame.OnEvent(waitFrame, "GUILD_ROSTER_UPDATE")
                            end
                        end
                    end
                else
                    keep[#keep + 1] = ev
                end
            end
            world.rosterEvents = keep
        end
        deliverWire()
        -- Pump each client and deliver immediately so sender identity stays correct.
        for cname, SF in pairs(world.clients) do
            pumpClient(cname, SF)
            deliverWire()
        end
    end
end

local function runSteps(n)
    for i = 1, n do
        for cname, SF in pairs(world.clients) do
            world._unitName = cname
            world._sendAs = cname .. "-Garona"
            local GG = SF.GuildGossip
            if GG.HasActiveProvider and GG.HasActiveProvider() then
                GG.UpdatePauseState(world.time)
                if not GG.IsSchedPaused() then
                    GG.SampleFps(world.time)
                    local limits = GG.GetStepLimits()
                    GG.OnSchedulerStep(limits, world.time)
                end
            end
            world._sendAs = nil
            pumpClient(cname, SF)
            deliverWire()
        end
        advanceTime(0.1)
    end
end

local function resetWorld()
    world.time = 1000
    world.fps = 60
    world.combat = false
    world.loading = false
    world.wire = {}
    world.clients = {}
    world.rosterEvents = {}
    world.guildRosterLastCall = {}
    world._sendAs = nil
    timers = {}
    chatOutput = {}
    activeAceComm = makeAceComm("vendored")
    installTimers()
    world.guild.members = {
        { name = "Alice-Garona", guid = "Player-1-Alice", rankOrder = 1, online = true },
        { name = "Bob-Garona", guid = "Player-1-Bob", rankOrder = 4, online = true },
        { name = "Carol-Garona", guid = "Player-1-Carol", rankOrder = 4, online = true },
        { name = "Dave-Garona", guid = "Player-1-Dave", rankOrder = 4, online = true },
    }
end

local function recordCount(SF, providerId)
    local p = SF.GuildGossip.GetProvider(providerId)
    if not p or not p.api or not p.api.GetStore then return 0 end
    return #(p.api.GetStore().order)
end



---------------------------------------------------------------------------
-- Raid Signup creator-online catch-up through production Guild Gossip
---------------------------------------------------------------------------

local function actAs(name)
    world._unitName = name
    world._sendAs = name .. "-Garona"
end

local function raidGuild(SF)
    local root = SF.RaidSignup.GetRoot()
    assertTrue(root ~= nil, "raid signup root initialized")
    local rec = root.guilds["club:42"]
    assertTrue(type(rec) == "table", "club:42 raid signup record exists")
    return rec
end

local function bindDemandRoster(SF)
    local dr = SF.GuildGossip._demandRoster
    assertTrue(dr ~= nil, "demand roster state present")
    dr.boundClubId = "42"
    dr.pendingClubId = nil
    dr.waitActive = false
    dr.waitClubId = nil
end

local function makeRaidDb(withEntry)
    local plan = {
        planId = "plan-alpha",
        name = "Alpha",
        archived = false,
        createdBy = "Player-1-Alice",
        ver = { n = 1, w = "aaaaaaaaaaaaaaaaaaaaaaaa" },
        at = 900,
        createdAt = 900,
    }
    local entries = {}
    if withEntry then
        entries["entry-1"] = {
            entryId = "entry-1",
            planId = "plan-alpha",
            nickname = "Alice",
            mainClass = "WARRIOR",
            mainSpec = 71,
            notes = "",
            creatorGuid = "Player-1-Alice",
            deleted = false,
            ver = { n = 1, w = "bbbbbbbbbbbbbbbbbbbbbbbb" },
            at = 901,
        }
    end
    return {
        raidSignup = {
            schemaVersion = 1,
            localWriter = { nonce = "cccccccccccccccccccccccc", nextSeq = 10 },
            guilds = {
                ["club:42"] = {
                    schemaVersion = 1,
                    guildKey = "club:42",
                    clubId = "42",
                    selectedPlanId = "plan-alpha",
                    plans = { ["plan-alpha"] = plan },
                    entries = entries,
                },
            },
        },
    }
end

local function entryCount(SF)
    local rec = raidGuild(SF)
    local n = 0
    for _ in pairs(rec.entries) do
        n = n + 1
    end
    return n
end

local function deepCopy(value)
    if type(value) ~= "table" then
        return value
    end
    local out = {}
    for k, v in pairs(value) do
        out[k] = deepCopy(v)
    end
    return out
end

-- Existing saved entry catches up to an empty receiver while the creator is online.
do
    resetWorld()
    actAs("Alice")
    local alice = makeClient("Alice")
    alice.RaidSignup:Initialize(makeRaidDb(true))

    actAs("Bob")
    local bob = makeClient("Bob")
    bob.RaidSignup:Initialize(makeRaidDb(false))

    actAs("Alice")
    assertEq(entryCount(alice), 1, "creator keeps saved entry")
    actAs("Bob")
    assertEq(entryCount(bob), 0, "receiver starts empty")

    -- Page-closed catch-up: no UI listener or page refresh is registered.
    runSteps(1400)

    actAs("Bob")
    local bobReady = bob.GuildGossip.IsGuildReady and bob.GuildGossip.IsGuildReady()
    local bobBound = bob.GuildGossip._demandRoster and bob.GuildGossip._demandRoster.boundClubId
    local dr = bob.GuildGossip._demandRoster or {}
    local lastCall = world.guildRosterLastCall and world.guildRosterLastCall.Bob
    assertEq(entryCount(bob), 1, "receiver caught up while page closed (guildReady=" .. tostring(bobReady)
        .. ", demandBound=" .. tostring(bobBound)
        .. ", pending=" .. tostring(dr.pendingClubId)
        .. ", waitActive=" .. tostring(dr.waitActive)
        .. ", lastReq=" .. tostring(dr.lastRequestAt)
        .. ", rosterLast=" .. tostring(lastCall) .. ")")
    local rec = raidGuild(bob)
    local entry = rec.entries["entry-1"]
    assertTrue(type(entry) == "table" and entry.deleted ~= true, "received live entry")
    assertEq(entry.creatorGuid, "Player-1-Alice", "original creator identity preserved")
    local listed = bob.RaidSignup.ListEntries(rec, "plan-alpha")
    assertEq(#listed, 1, "ListEntries shows received signup")
    assertEq(listed[1].nickname, "Alice", "received nickname")

    -- Reload/relogin: initialize a fresh client from the persisted root Bob just received.
    local persistedRoot = bob.RaidSignup.GetRoot and bob.RaidSignup.GetRoot()
    assertTrue(type(persistedRoot) == "table", "received raid signup root persists")
    world.clients.Bob = nil
    actAs("Bob")
    local bobReload = makeClient("Bob")
    bobReload.RaidSignup:Initialize({ raidSignup = deepCopy(persistedRoot) })

    actAs("Bob")
    assertEq(entryCount(bobReload), 1, "reload preserves received signup")
    local reloadRec = raidGuild(bobReload)
    local reloadEntry = reloadRec.entries["entry-1"]
    assertTrue(type(reloadEntry) == "table" and reloadEntry.deleted ~= true, "reloaded live entry")
    assertEq(reloadEntry.creatorGuid, "Player-1-Alice", "reload preserves original creator identity")
    local reloadListed = bobReload.RaidSignup.ListEntries(reloadRec, "plan-alpha")
    assertEq(#reloadListed, 1, "reloaded ListEntries shows signup")
    assertEq(reloadListed[1].nickname, "Alice", "reloaded nickname")

    -- Continued page-closed convergence does not duplicate or drop the saved entry.
    runSteps(400)
    actAs("Bob")
    assertEq(entryCount(bobReload), 1, "post-reload convergence keeps one live entry")
end

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
io.stdout:write("raid_signup_gossip_tests: ok\n")
