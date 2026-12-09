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


---------------------------------------------------------------------------
-- #498: rename + add (and related) propagation through the production pipeline
-- Production RS mutation APIs -> Guild Gossip announce/pull -> authenticated
-- ValidateAndApply -> durable merge -> UI listener. Time is simulated; figures
-- are harness figures, not Retail measurements.
---------------------------------------------------------------------------

local wireStats = { msgs = 0, bytes = 0, kinds = {}, drop = nil }
do
    local origDeliver = deliverWire
    deliverWire = function()
        local keep = {}
        for _, m in ipairs(world.wire) do
            local kind = m.text:match("GG_%u+") or "?"
            if wireStats.drop and wireStats.drop(m, kind) then
                -- dropped in transit
            else
                wireStats.msgs = wireStats.msgs + 1
                wireStats.bytes = wireStats.bytes + #m.text
                wireStats.kinds[kind] = (wireStats.kinds[kind] or 0) + 1
                keep[#keep + 1] = m
            end
        end
        world.wire = keep
        return origDeliver()
    end
end
local function wireReset()
    wireStats.msgs, wireStats.bytes, wireStats.kinds, wireStats.drop = 0, 0, {}, nil
end

local function stubOfficer(SF)
    -- Officer policy storage is out of scope here; ranks 1-2 are officers.
    SF.GuildOfficer = { RankMeetsThreshold = function(_, rank) return rank <= 2 end }
end

local function bootRaid(names, db)
    resetWorld()
    wireReset()
    local clients = {}
    for _, n in ipairs(names) do
        actAs(n)
        local SF = makeClient(n)
        stubOfficer(SF)
        SF.RaidSignup:Initialize(deepCopy(db))
        -- Production mints a random per-install writer nonce; the harness RNG
        -- is deterministic, so give each simulated client a distinct one or
        -- equal-revision tie-breaks can never be exercised.
        local nonce = ""
        for i = 1, #n do nonce = nonce .. string.format("%02x", n:byte(i)) end
        nonce = (nonce .. string.rep("0", 24)):sub(1, 24)
        SF.RaidSignup.GetRoot().localWriter = { nonce = nonce, nextSeq = 1 }
        clients[n] = SF
    end
    return clients
end

local function raidDb(nPlans, nEntries)
    local db = makeRaidDb(false)
    local rec = db.raidSignup.guilds["club:42"]
    rec.plans, rec.entries = {}, {}
    for p = 1, nPlans do
        local pid = "plan-" .. p
        rec.plans[pid] = { planId = pid, name = "Sheet " .. p, archived = false, createdBy = "Player-1-Alice",
            ver = { n = 1, w = "aaaaaaaaaaaaaaaaaaaaaaaa" }, at = 900, createdAt = 900 + p }
        for e = 1, nEntries do
            local eid = string.format("entry-%d-%03d", p, e)
            rec.entries[eid] = { entryId = eid, planId = pid, nickname = "P" .. p .. "_" .. e, mainClass = "MAGE",
                mainSpec = 62, notes = "", creatorGuid = "Player-1-Alice", deleted = false,
                ver = { n = 1, w = "bbbbbbbbbbbbbbbbbbbbbbbb" }, at = 901 }
        end
    end
    rec.selectedPlanId = "plan-1"
    return db
end

local function recOf(clients, name)
    actAs(name)
    return raidGuild(clients[name])
end

local function planNameOf(clients, name, pid)
    local p = recOf(clients, name).plans[pid]
    return p and p.name
end

local function liveEntry(clients, name, eid)
    local e = recOf(clients, name).entries[eid]
    return e ~= nil and not e.deleted
end

local function setOnlineFlag(name, online)
    for _, m in ipairs(world.guild.members) do
        if m.name == name .. "-Garona" then m.online = online end
    end
    for cname, SF in pairs(world.clients) do
        actAs(cname)
        SF.GuildGossip.RefreshGuildState()
    end
    runSteps(5)
end

-- Returns seconds until every predicate holds (per key), nil when the limit passes.
local function trackSeen(preds, limit)
    local t0, seen, left = world.time, {}, 0
    for _ in pairs(preds) do left = left + 1 end
    while left > 0 and world.time - t0 < limit do
        runSteps(1)
        for k, f in pairs(preds) do
            if seen[k] == nil and f() then
                seen[k] = world.time - t0
                left = left - 1
            end
        end
    end
    return seen
end

local function engineIdle(SF)
    local e = SF.GuildGossip._engine
    return e.outPull == nil and e.inPull == nil
end

-- 1. Exact incident: officer renames an existing sheet and adds a member while
-- two healthy peers have the page open.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 0))
    local ui = { Bob = 0, Carol = 0 }
    for _, n in ipairs({ "Bob", "Carol" }) do
        actAs(n)
        c[n].RaidSignup.RegisterUIListener(function() ui[n] = ui[n] + 1 end)
    end
    runSteps(600) -- peers settle (discovery)
    wireReset()
    for _, n in ipairs({ "Alice", "Bob", "Carol" }) do c[n].RaidSignup.ClearTrace() end
    actAs("Alice")
    local s1 = c.Alice.RaidSignup:RenamePlan("plan-1", "Mythic Night")
    local s2, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    assertEq(s1, "accepted", "incident: officer rename accepted")
    assertEq(s2, "accepted", "incident: officer add accepted")
    local preds = {}
    for _, n in ipairs({ "Bob", "Carol" }) do
        preds[n] = function() return planNameOf(c, n, "plan-1") == "Mythic Night" and liveEntry(c, n, eid) end
    end
    local seen = trackSeen(preds, 60)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 15, "incident: Bob sees rename+add within 15s (got " .. tostring(seen.Bob) .. ")")
    assertTrue(seen.Carol ~= nil and seen.Carol <= 15, "incident: Carol sees rename+add within 15s (got " .. tostring(seen.Carol) .. ")")
    assertTrue(ui.Bob >= 1 and ui.Carol >= 1, "incident: open page was notified (stale-UI check)")
    runSteps(200)
    for _, n in ipairs({ "Alice", "Bob", "Carol" }) do
        assertTrue(engineIdle(c[n]), "incident: " .. n .. " holds no pull slot once converged")
    end
    -- Saved state, not just the view: durable record on every peer.
    for _, n in ipairs({ "Bob", "Carol" }) do
        local e = recOf(c, n).entries[eid]
        assertTrue(e ~= nil, "incident: " .. n .. " has the saved entry")
        assertEq(e and e.nickname, "Newbie", "incident: " .. n .. " saved entry nickname")
        assertEq(e and e.creatorGuid, "Player-1-Alice", "incident: " .. n .. " original author preserved")
    end
    -- Traffic bound: baseline main sent ~815 messages / ~895 KB for this change.
    assertTrue(wireStats.msgs < 250, "incident: message volume bounded (" .. wireStats.msgs .. ")")
    assertTrue(wireStats.bytes < 250000, "incident: byte volume bounded (" .. wireStats.bytes .. ")")
    assertEq(#c.Bob.chat, 0, "incident: no normal-chat output on peers")
    -- Opt-in trace stays empty while debug is disabled.
    assertEq(#c.Bob.RaidSignup.GetTrace(), 0, "incident: trace empty when debug disabled")
end

-- 1b. Equal-revision, distinct-writer concurrent edits converge to one winner.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 0))
    runSteps(600)
    actAs("Alice")
    local wa = c.Alice.RaidSignup.GetRoot().localWriter.nonce
    actAs("Bob")
    local wb = c.Bob.RaidSignup.GetRoot().localWriter.nonce
    assertTrue(wa ~= wb, "tie: clients have distinct writer nonces")
    -- Bob (member) owns an entry; both writers then edit it from the same base
    -- revision before any sync (officer Alice may edit any entry).
    actAs("Bob")
    local sb, _, eid = c.Bob.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Base", mainClass = "MAGE", mainSpec = 62 })
    assertEq(sb, "accepted", "tie: Bob creates entry")
    runSteps(900)
    assertTrue(liveEntry(c, "Alice", eid), "tie: Alice received Bob's entry")
    local base = recOf(c, "Alice").entries[eid]
    local function edit(name, nick)
        actAs(name)
        local e = recOf(c, name).entries[eid]
        return c[name].RaidSignup:UpsertEntry({ entryId = eid, planId = "plan-1", nickname = nick,
            mainClass = e.mainClass, mainSpec = e.mainSpec, notes = "" }, { expectedVer = e.ver })
    end
    assertEq(edit("Alice", "AliceNick"), "accepted", "tie: Alice edit accepted")
    assertEq(edit("Bob", "BobNick"), "accepted", "tie: Bob edit accepted")
    local va, vb = recOf(c, "Alice").entries[eid].ver, recOf(c, "Bob").entries[eid].ver
    assertEq(va.n, vb.n, "tie: concurrent edits share the same revision number")
    assertTrue(va.w ~= vb.w, "tie: concurrent edits have distinct writers")
    local winner = (va.w > vb.w) and "AliceNick" or "BobNick"
    runSteps(900)
    assertEq(recOf(c, "Alice").entries[eid].nickname, winner, "tie: Alice converges to the higher-writer edit")
    assertEq(recOf(c, "Bob").entries[eid].nickname, winner, "tie: Bob converges to the higher-writer edit")
    for _, n in ipairs({ "Alice", "Bob" }) do
        assertTrue(engineIdle(c[n]), "tie: " .. n .. " idle once converged")
    end
end

-- 2. Opt-in trace: bounded, hashed ids, no names/notes.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 0))
    for _, n in ipairs({ "Alice", "Bob" }) do c[n].debugEnabled = true end
    runSteps(600)
    actAs("Alice")
    c.Alice.RaidSignup.ClearTrace(); c.Bob.RaidSignup.ClearTrace()
    c.Alice.RaidSignup:RenamePlan("plan-1", "SecretSheetName")
    c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "SecretNickname", notes = "SecretNote", mainClass = "MAGE", mainSpec = 62 })
    runSteps(200)
    local at = c.Alice.RaidSignup.GetTrace()
    local bt = c.Bob.RaidSignup.GetTrace()
    assertTrue(#at >= 2 and #bt >= 2, "trace: local mutations and remote applies recorded")
    local blob = {}
    for _, row in ipairs(at) do blob[#blob + 1] = table.concat({ row.kind, tostring(row.id), tostring(row.detail) }, " ") end
    for _, row in ipairs(bt) do blob[#blob + 1] = table.concat({ row.kind, tostring(row.id), tostring(row.detail) }, " ") end
    local text = table.concat(blob, "\n")
    assertTrue(not text:find("Secret", 1, true), "trace: no names or notes")
    assertTrue(not text:find("plan-1", 1, true), "trace: record ids hashed")
    for i = 1, 300 do c.Alice.RaidSignup.Trace("synthetic", "x" .. i, { n = i }, "d") end
    assertEq(#c.Alice.RaidSignup.GetTrace(), 64, "trace: ring is bounded")
end

-- 3. Burst: rename, several adds, delete, edit, archive.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(2, 40))
    runSteps(600); wireReset()
    actAs("Alice")
    local A = c.Alice.RaidSignup
    A:RenamePlan("plan-1", "Burst Night")
    local ids = {}
    for i = 1, 5 do
        local _, _, eid = A:UpsertEntry({ planId = "plan-1", nickname = "Add" .. i, mainClass = "MAGE", mainSpec = 62 })
        ids[i] = eid
    end
    A:DeleteEntry("entry-1-001")
    A:UpsertEntry({ entryId = "entry-1-002", planId = "plan-1", nickname = "Edited", mainClass = "MAGE", mainSpec = 62, notes = "n" })
    A:SetPlanArchived("plan-2", true)
    local preds = {}
    for _, n in ipairs({ "Bob", "Carol" }) do
        preds[n] = function()
            local r = recOf(c, n)
            if r.plans["plan-1"].name ~= "Burst Night" or not r.plans["plan-2"].archived then return false end
            for i = 1, 5 do if not liveEntry(c, n, ids[i]) then return false end end
            return r.entries["entry-1-001"].deleted == true and r.entries["entry-1-002"].nickname == "Edited"
        end
    end
    local seen = trackSeen(preds, 90)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 60, "burst: Bob converges within 60s (got " .. tostring(seen.Bob) .. ")")
    assertTrue(seen.Carol ~= nil and seen.Carol <= 60, "burst: Carol converges within 60s (got " .. tostring(seen.Carol) .. ")")
    runSteps(600)
    for _, n in ipairs({ "Bob", "Carol" }) do
        local t = recOf(c, n).entries["entry-1-001"]
        assertTrue(t ~= nil and t.deleted == true, "burst: " .. n .. " deletion persists")
    end
end

-- 4. New sheet plus entries (entry may arrive before its plan).
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 5))
    runSteps(600)
    actAs("Alice")
    local st, _, planId = c.Alice.RaidSignup:CreatePlan("Fresh Sheet")
    assertEq(st, "accepted", "new sheet: created")
    local ids = {}
    for i = 1, 3 do
        local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = planId, nickname = "New" .. i, mainClass = "MAGE", mainSpec = 62 })
        ids[i] = eid
    end
    local preds = {}
    for _, n in ipairs({ "Bob", "Carol" }) do
        preds[n] = function()
            if not recOf(c, n).plans[planId] then return false end
            for i = 1, 3 do if not liveEntry(c, n, ids[i]) then return false end end
            return true
        end
    end
    local seen = trackSeen(preds, 90)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 30, "new sheet: Bob within 30s (got " .. tostring(seen.Bob) .. ")")
    assertTrue(seen.Carol ~= nil and seen.Carol <= 30, "new sheet: Carol within 30s (got " .. tostring(seen.Carol) .. ")")
end

-- 5. Dropped announcement heals at the next periodic reconciliation, no re-edit.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 0))
    runSteps(600)
    local dropUntil = world.time + 60
    wireStats.drop = function(m, kind) return kind == "GG_DISC" and m.sender == "Alice-Garona" and world.time < dropUntil end
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Dropped Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    local preds = {}
    for _, n in ipairs({ "Bob", "Carol" }) do
        preds[n] = function() return planNameOf(c, n, "plan-1") == "Dropped Night" and liveEntry(c, n, eid) end
    end
    -- Bound: next periodic discovery (<= DISCOVERY_INTERVAL max) plus pull time.
    local bound = c.Alice.GuildGossip.DISCOVERY_INTERVAL[2] + 30
    local seen = trackSeen(preds, bound + 60)
    assertTrue(seen.Bob ~= nil and seen.Bob <= bound, "dropped announcement: Bob heals within " .. bound .. "s (got " .. tostring(seen.Bob) .. ")")
    assertTrue(seen.Carol ~= nil and seen.Carol <= bound, "dropped announcement: Carol heals within " .. bound .. "s (got " .. tostring(seen.Carol) .. ")")
end

-- 6. Offline client logs back in; author offline, ordinary member relays.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 3))
    runSteps(600)
    actAs("Carol")
    local carolRoot = deepCopy(c.Carol.RaidSignup.GetRoot())
    world.clients.Carol = nil
    setOnlineFlag("Carol", false)
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Relay Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    local s1 = trackSeen({ Bob = function() return planNameOf(c, "Bob", "plan-1") == "Relay Night" and liveEntry(c, "Bob", eid) end }, 60)
    assertTrue(s1.Bob ~= nil and s1.Bob <= 15, "offline peer: healthy peer unaffected (got " .. tostring(s1.Bob) .. ")")
    -- Author logs off; Carol returns and can only learn from Bob.
    world.clients.Alice = nil
    setOnlineFlag("Alice", false)
    runSteps(3000)
    setOnlineFlag("Carol", true)
    actAs("Carol")
    local carol = makeClient("Carol")
    stubOfficer(carol)
    carol.RaidSignup:Initialize({ raidSignup = carolRoot })
    c.Carol = carol
    local s2 = trackSeen({ Carol = function() return planNameOf(c, "Carol", "plan-1") == "Relay Night" and liveEntry(c, "Carol", eid) end }, 120)
    assertTrue(s2.Carol ~= nil and s2.Carol <= 45, "relay: late client converges from an ordinary member within 45s (got " .. tostring(s2.Carol) .. ")")
    local relayed = recOf(c, "Carol").entries[eid]
    assertEq(relayed and relayed.creatorGuid, "Player-1-Alice", "relay: original author preserved")
end

-- A verified officer can propagate sheet deletion, including after the
-- original author logs off. Stale clients and other sheets are independent.
do
    local seed = raidDb(2, 3)
    local c = bootRaid({ "Alice", "Bob", "Carol" }, seed)
    world.guild.members[2].rankOrder = 2
    for name, sf in pairs(c) do
        actAs(name)
        sf.GuildGossip.RefreshGuildState()
    end
    runSteps(60)
    actAs("Carol")
    local memberResult = c.Carol.RaidSignup.DeletePlan
        and c.Carol.RaidSignup:DeletePlan("plan-1")
    assertEq(memberResult, "rejected", "sheet delete: member cannot delete")
    actAs("Alice")
    local result = c.Alice.RaidSignup.DeletePlan
        and c.Alice.RaidSignup:DeletePlan("plan-1")
    assertEq(result, "accepted", "sheet delete: officer can delete")
    local seen = trackSeen({
        Bob = function() return planNameOf(c, "Bob", "plan-1") == nil end,
        Carol = function() return planNameOf(c, "Carol", "plan-1") == nil end,
    }, 100)
    assertTrue(seen.Bob ~= nil and seen.Carol ~= nil, "sheet delete: officer propagates to officer and member")
    assertEq(recOf(c, "Carol").entries["entry-1-001"], nil, "sheet delete: signup payload removed")
    assertEq(planNameOf(c, "Carol", "plan-2"), "Sheet 2", "sheet delete: other sheet unchanged")
    world.clients.Alice = nil
    setOnlineFlag("Alice", false)
    setOnlineFlag("Bob", false)
    setOnlineFlag("Dave", true)
    actAs("Dave")
    c.Dave = makeClient("Dave")
    stubOfficer(c.Dave)
    c.Dave.RaidSignup:Initialize(deepCopy(seed))
    runSteps(210)
    assertEq(planNameOf(c, "Dave", "plan-1"), "Sheet 1",
        "sheet delete: regular relay cannot authorize permanent deletion")
    setOnlineFlag("Bob", true)
    local relay = trackSeen({ Dave = function() return planNameOf(c, "Dave", "plan-1") == nil end }, 120)
    assertTrue(relay.Dave ~= nil, "sheet delete: a different officer relays to stale late client")
    assertEq(planNameOf(c, "Bob", "plan-1"), nil, "sheet delete: stale client never resurrects sheet")
    actAs("Dave")
    local saved = deepCopy(c.Dave.RaidSignup.GetRoot())
    c.Dave = makeClient("Dave")
    stubOfficer(c.Dave)
    c.Dave.RaidSignup:Initialize({ raidSignup = saved })
    local stale = seed.raidSignup.guilds["club:42"]
    local dave = recOf(c, "Dave")
    local rs = c.Dave.RaidSignup
    assertEq(rs.MergePlan(dave, stale.plans["plan-1"], { remote = true }), "duplicate",
        "sheet delete: reloaded client ignores stale plan")
    assertEq(rs.MergeEntry(dave, stale.entries["entry-1-001"], { remote = true }), "duplicate",
        "sheet delete: reloaded client ignores stale signup")
    assertEq(dave.plans["plan-1"], nil, "sheet delete: reload persists marker")
    assertEq(dave.selectedPlanId, "plan-2", "sheet delete: selection falls back")
end

-- Rollback coexistence (Devin r4860824405): a save that holds a deletion marker
-- AND the stale sheet, rows and selection (an older build ignored the marker and
-- re-synced them) is reconciled once on load, before UI/export read it.
do
    local seed = raidDb(2, 3)
    local rec = seed.raidSignup.guilds["club:42"]
    rec.deletedPlans = { ["plan-1"] = true }      -- marker coexists with stale payloads
    rec.selectedPlanId = "plan-1"
    local c = bootRaid({ "Alice" }, seed)
    actAs("Alice")
    local RSm = c.Alice.RaidSignup
    local plans = RSm:GetSortedPlans(true)
    local ids = {}
    for _, p in ipairs(plans) do ids[#ids + 1] = p.planId end
    assertEq(table.concat(ids, ","), "plan-2", "rollback: stale deleted sheet hidden on reopen")
    assertEq(#RSm:GetSortedEntries("plan-1"), 0, "rollback: stale rows of deleted sheet purged")
    assertEq(RSm:GetSelectedPlanId(), "plan-2", "rollback: selection falls back off the deleted sheet")
    assertEq(#RSm:GetSortedEntries("plan-2"), 3, "rollback: unrelated sheet and rows preserved")
    assertEq(raidGuild(c.Alice).deletedPlans["plan-1"], true, "rollback: marker kept")
    -- Confirming deletion again must not report a stale no-op: nothing left to purge.
    c.Alice.GuildGossip.RefreshGuildState()
    runSteps(60)
    assertEq(table.concat({RSm:DeletePlan("plan-1")}, ":"), "duplicate:plan_deleted", "rollback: repeat delete is an idempotent duplicate")
    -- A marker plus a stale copy that appears at runtime is purged by the idempotent path.
    local g = raidGuild(c.Alice)
    g.plans["plan-1"] = { planId = "plan-1", name = "Back", archived = false, createdBy = "Player-1-Alice",
        ver = { n = 1, w = "aaaaaaaaaaaaaaaaaaaaaaaa" }, at = 900, createdAt = 901 }
    g.entries["entry-1-x"] = { entryId = "entry-1-x", planId = "plan-1", nickname = "X", mainClass = "MAGE",
        mainSpec = 62, notes = "", creatorGuid = "Player-1-Alice", ver = { n = 1, w = "b" }, at = 1 }
    assertEq(RSm.ApplyPlanDeletion(g, "plan-1"), "accepted", "rollback: marker + stale copy purges and reports accepted")
    assertEq(g.plans["plan-1"], nil, "rollback: stale sheet removed")
    assertEq(g.entries["entry-1-x"], nil, "rollback: stale row removed")
    assertEq(RSm.ApplyPlanDeletion(g, "plan-1"), "duplicate", "rollback: second apply is duplicate")
end

-- 7. A peer that vanished but is still listed online must not stall healthy peers.
do
    math.randomseed(1) -- deterministic peer rotation (main: 383s with this seed)
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 3))
    runSteps(600)
    world.clients.Carol = nil -- reload/logout before the roster notices
    wireReset()
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Ghost Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    local seen = trackSeen({ Bob = function() return planNameOf(c, "Bob", "plan-1") == "Ghost Night" and liveEntry(c, "Bob", eid) end }, 200)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 60, "ghost peer: healthy peer converges within 60s (got " .. tostring(seen.Bob) .. "; main: ~383s)")
end

-- 8. Fresh client catch-up of a realistically sized roster stays bounded.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(4, 100))
    runSteps(600)
    actAs("Dave")
    local dave = makeClient("Dave")
    stubOfficer(dave)
    dave.RaidSignup:Initialize(makeRaidDb(false))
    local drec = raidGuild(dave)
    drec.plans, drec.entries = {}, {}
    c.Dave = dave
    dave.RaidSignup.ResetExportPerfCounters()
    wireReset()
    local function daveCount() local n = 0 for _ in pairs(recOf(c, "Dave").entries) do n = n + 1 end return n end
    local seen = trackSeen({ Dave = function() return daveCount() >= 400 end }, 150)
    assertTrue(seen.Dave ~= nil and seen.Dave <= 90, "catch-up: 400 entries within 90s (got " .. tostring(seen.Dave) .. "; main: not converged in 600s)")
    actAs("Dave")
    local perf = dave.RaidSignup.GetExportPerfCounters()
    assertTrue(perf.bumps <= 5, "catch-up: appends do not bump the index epoch per page (bumps=" .. perf.bumps .. ", main: 87)")
    assertTrue(wireStats.bytes < 900000, "catch-up: transfer bounded (" .. wireStats.bytes .. " bytes)")
    runSteps(600)
    assertTrue(engineIdle(dave), "catch-up: idle afterwards")
end

-- 9. Concurrent edits/deletes converge deterministically; deletes stay deleted.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 6))
    runSteps(600)
    actAs("Alice"); c.Alice.RaidSignup:RenamePlan("plan-1", "Alice Name")
    actAs("Bob")
    local bobRename = c.Bob.RaidSignup:RenamePlan("plan-1", "Bob Name")
    assertEq(bobRename, "rejected", "concurrent: ordinary member cannot rename a sheet")
    actAs("Alice"); c.Alice.RaidSignup:DeleteEntry("entry-1-001")
    actAs("Bob")
    local resurrect = c.Bob.RaidSignup:UpsertEntry({ entryId = "entry-1-001", planId = "plan-1", nickname = "Resurrect", mainClass = "MAGE", mainSpec = 62 })
    assertEq(resurrect, "rejected", "concurrent: deleted entry cannot be re-edited")
    actAs("Carol"); c.Carol.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "CarolNew", mainClass = "MAGE", mainSpec = 62 })
    local function signature(n)
        local r = recOf(c, n)
        local ids = {}
        for id, e in pairs(r.entries) do ids[#ids + 1] = id .. ":" .. (e.deleted and "D" or e.nickname) .. ":" .. e.ver.n end
        table.sort(ids)
        return r.plans["plan-1"].name .. "|" .. table.concat(ids, ",")
    end
    local seen = trackSeen({ all = function()
        local a = signature("Alice")
        return a == signature("Bob") and a == signature("Carol") and a:find("Alice Name", 1, true) ~= nil and a:find("CarolNew", 1, true) ~= nil
    end }, 90)
    assertTrue(seen.all ~= nil and seen.all <= 30, "concurrent: all peers identical within 30s (got " .. tostring(seen.all) .. ")")
    local tomb = recOf(c, "Bob").entries["entry-1-001"]
    assertTrue(tomb ~= nil and tomb.deleted == true, "concurrent: tombstone persists")
end

-- 10. Idle means idle: converged peers exchange only periodic discovery.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(2, 20))
    runSteps(900)
    wireReset()
    local ui = 0
    for _, n in ipairs({ "Bob" }) do actAs(n); c[n].RaidSignup.RegisterUIListener(function() ui = ui + 1 end) end
    runSteps(3000) -- 300s idle
    assertEq(wireStats.kinds["GG_VIEW"] or 0, 0, "idle: no VIEW traffic")
    assertEq(wireStats.kinds["GG_BODY"] or 0, 0, "idle: no BODY traffic")
    assertTrue(wireStats.msgs <= 12, "idle: only discovery messages (" .. wireStats.msgs .. ")")
    assertEq(ui, 0, "idle: no UI notifications")
    for _, n in ipairs({ "Alice", "Bob", "Carol" }) do assertTrue(engineIdle(c[n]), "idle: " .. n .. " has no active pull") end
end

-- 11. Mass login does not amplify discovery (first-contact reply is rate limited).
do
    local c = bootRaid({ "Alice", "Bob", "Carol", "Dave" }, raidDb(1, 3))
    runSteps(600)
    wireReset()
    for _, n in ipairs({ "Alice", "Bob", "Carol", "Dave" }) do
        actAs(n)
        local old = deepCopy(c[n].RaidSignup.GetRoot())
        world.clients[n] = nil
        local fresh = makeClient(n)
        stubOfficer(fresh)
        fresh.RaidSignup:Initialize({ raidSignup = old })
        c[n] = fresh
    end
    runSteps(600) -- 60s
    local discs = wireStats.kinds["GG_DISC"] or 0
    assertTrue(discs <= 4 * 4, "mass login: discovery bounded (" .. discs .. " in 60s for 4 clients)")
end

-- 12. Engine: aborting a pull releases the serving peer's single served slot.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 40))
    runSteps(600)
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Abort Night")
    local bobPull = false
    for _ = 1, 80 do
        runSteps(1)
        actAs("Bob")
        local pull = c.Bob.GuildGossip._engine.outPull
        if pull and pull.phase ~= "wait_view" and pull.peer == "Alice-Garona" then bobPull = true; break end
    end
    assertTrue(bobPull, "abort: Bob's pull reached a post-VIEW phase while Alice served it")
    actAs("Alice")
    local servedBefore = c.Alice.GuildGossip._engine.inPull
    assertTrue(servedBefore ~= nil and servedBefore.peer == "Bob-Garona", "abort: Alice is serving Bob before the abort")
    actAs("Bob")
    local entry = c.Bob.GuildGossip.GetProvider("sf.raidsignup.roster")
    c.Bob.GuildGossip.BumpIndexEpoch(entry.index) -- same invalidation a replaced record triggers
    runSteps(30)
    actAs("Alice")
    local served = c.Alice.GuildGossip._engine.inPull
    assertTrue(served == nil or served.peer ~= "Bob-Garona" or served.viewId ~= servedBefore.viewId,
        "abort: Alice's served slot is released within 3s of Bob's abort (main holds it ~120s)")
end

-- 13. Exact incident with the page CLOSED on one peer (no UI listener) and open
-- on the other: no manual action, no re-edit, and opening the page later shows
-- the saved data.
do
    local c = bootRaid({ "Alice", "Bob", "Carol" }, raidDb(1, 0))
    local carolUi = 0
    actAs("Carol")
    c.Carol.RaidSignup.RegisterUIListener(function() carolUi = carolUi + 1 end)
    runSteps(600)
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Closed Page Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    local preds = {}
    for _, n in ipairs({ "Bob", "Carol" }) do
        preds[n] = function() return planNameOf(c, n, "plan-1") == "Closed Page Night" and liveEntry(c, n, eid) end
    end
    local seen = trackSeen(preds, 60)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 15, "closed page: Bob (no listener) converges within 15s (got " .. tostring(seen.Bob) .. ")")
    assertTrue(seen.Carol ~= nil and seen.Carol <= 15, "closed page: Carol (page open) converges within 15s")
    assertTrue(carolUi >= 1, "closed page: open page notified")
    -- Opening the page later registers a listener and reads durable state: nothing to re-fetch.
    actAs("Bob")
    local lateUi = 0
    c.Bob.RaidSignup.RegisterUIListener(function() lateUi = lateUi + 1 end)
    assertEq(planNameOf(c, "Bob", "plan-1"), "Closed Page Night", "closed page: rename present when page opens")
    assertTrue(liveEntry(c, "Bob", eid), "closed page: added member present when page opens")
end

-- 14. Reload before first sync: a peer reloads (saved state only) after the
-- change was announced and catches up with no manual action.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 0))
    runSteps(600)
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Reload Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    actAs("Bob")
    local persisted = deepCopy(c.Bob.RaidSignup.GetRoot())
    world.clients.Bob = nil
    local B2 = makeClient("Bob")
    stubOfficer(B2)
    B2.RaidSignup:Initialize({ raidSignup = persisted })
    c.Bob = B2
    local seen = trackSeen({ Bob = function()
        return planNameOf(c, "Bob", "plan-1") == "Reload Night" and liveEntry(c, "Bob", eid)
    end }, 120)
    assertTrue(seen.Bob ~= nil and seen.Bob <= 30, "reload: Bob converges within 30s of reload (got " .. tostring(seen.Bob) .. ")")
    -- Deletion persists across a second reload and a member relay.
    actAs("Alice")
    c.Alice.RaidSignup:DeleteEntry(eid)
    local gone = trackSeen({ Bob = function() return not liveEntry(c, "Bob", eid) end }, 60)
    assertTrue(gone.Bob ~= nil and gone.Bob <= 15, "reload: deletion reaches the reloaded peer")
    actAs("Bob")
    local persisted2 = deepCopy(c.Bob.RaidSignup.GetRoot())
    world.clients.Bob = nil
    local B3 = makeClient("Bob")
    stubOfficer(B3)
    B3.RaidSignup:Initialize({ raidSignup = persisted2 })
    c.Bob = B3
    runSteps(900)
    assertTrue(not liveEntry(c, "Bob", eid), "reload: deleted entry is not resurrected after reload and later sync")
    assertTrue(not liveEntry(c, "Alice", eid), "reload: deleted entry stays deleted on the author")
end

-- 15. Retry: VIEW replies are lost in transit for 20s (peer answered, requester
-- never saw it). The requester retries on the short wait_view bound instead of
-- idling for the long page timeout, and no pull slot stays held.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 0))
    runSteps(600)
    local dropped = 0
    local dropUntil = world.time + 20
    wireStats.drop = function(m, kind)
        if kind == "GG_VIEW" and m.sender == "Alice-Garona" and world.time < dropUntil then
            dropped = dropped + 1
            return true
        end
        return false
    end
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Retry Night")
    local _, _, eid = c.Alice.RaidSignup:UpsertEntry({ planId = "plan-1", nickname = "Newbie", mainClass = "MAGE", mainSpec = 62 })
    local seen = trackSeen({ Bob = function()
        return planNameOf(c, "Bob", "plan-1") == "Retry Night" and liveEntry(c, "Bob", eid)
    end }, 120)
    wireStats.drop = nil
    assertTrue(dropped >= 1, "retry: at least one VIEW reply was dropped")
    assertTrue(seen.Bob ~= nil and seen.Bob <= 60, "retry: Bob converges within 60s despite a lost VIEW reply (got " .. tostring(seen.Bob) .. ")")
    runSteps(200)
    for _, n in ipairs({ "Alice", "Bob" }) do
        assertTrue(engineIdle(c[n]), "retry: " .. n .. " holds no pull slot afterwards")
    end
end

-- 16. Abort because the local provider was removed mid-pull: the teardown ACK
-- must still reach the serving peer (it is not gated on the removed provider's
-- eligibility), so the server's single served slot is released promptly.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 40))
    actAs("Bob")
    c.Bob.GuildGossip:EnableSynthetic({ id = "sf.synthetic.keepalive", instanceKey = "keep-b" }) -- keeps Bob's engine active
    runSteps(600)
    actAs("Alice")
    c.Alice.RaidSignup:RenamePlan("plan-1", "Removed Provider Night")
    local reached = false
    for _ = 1, 80 do
        runSteps(1)
        actAs("Bob")
        local pull = c.Bob.GuildGossip._engine.outPull
        if pull and pull.phase ~= "wait_view" and pull.peer == "Alice-Garona" then reached = true; break end
    end
    assertTrue(reached, "provider removal: Bob's pull reached a post-VIEW phase")
    actAs("Alice")
    local before = c.Alice.GuildGossip._engine.inPull
    assertTrue(before ~= nil and before.peer == "Bob-Garona", "provider removal: Alice is serving Bob")
    actAs("Bob")
    local ackBefore = wireStats.kinds["GG_ACK"] or 0
    c.Bob.GuildGossip.UnregisterProvider("sf.raidsignup.roster")
    runSteps(30)
    assertTrue((wireStats.kinds["GG_ACK"] or 0) - ackBefore <= 2,
        "provider removal: teardown ACKs bounded (" .. ((wireStats.kinds["GG_ACK"] or 0) - ackBefore) .. ")")
    actAs("Alice")
    local after = c.Alice.GuildGossip._engine.inPull
    assertTrue(after == nil or after.peer ~= "Bob-Garona" or after.viewId ~= before.viewId,
        "provider removal: Alice's served slot is released within 3s (main holds it ~120s)")
end

-- 17. Teardown ACK route keeps the transport gates: same-guild target, known
-- online, guild ready, unchanged send generation; and it is bounded to one ACK
-- per closed pull even when the provider is gone.
do
    local c = bootRaid({ "Alice", "Bob" }, raidDb(1, 5))
    actAs("Bob")
    c.Bob.GuildGossip:EnableSynthetic({ id = "sf.synthetic.keepalive", instanceKey = "keep-b" })
    runSteps(600)
    actAs("Bob")
    local GG = c.Bob.GuildGossip
    -- Non-member and offline targets are refused at admission (same-guild gate unchanged).
    local okNon, errNon = GG.SendGossip(GG.MSG.ACK, { viewId = "x", done = true, providerId = "sf.raidsignup.roster" },
        "WHISPER", "Mallory-Garona", { ignoreStreamBusy = true, controlAck = true })
    assertTrue(okNon == false and errNon == "target_not_member", "teardown ACK: non-guild target refused (" .. tostring(errNon) .. ")")
    setOnlineFlag("Alice", false)
    actAs("Bob")
    local okOff, errOff = GG.SendGossip(GG.MSG.ACK, { viewId = "x", done = true, providerId = "sf.raidsignup.roster" },
        "WHISPER", "Alice-Garona", { ignoreStreamBusy = true, controlAck = true })
    assertTrue(okOff == false and errOff == "target_offline", "teardown ACK: offline target refused (" .. tostring(errOff) .. ")")
    setOnlineFlag("Alice", true)
    runSteps(50)
    -- A queued teardown ACK is dropped if the send generation changes before it drains.
    actAs("Bob")
    local before = wireStats.kinds["GG_ACK"] or 0
    local sent = GG.SendGossip(GG.MSG.ACK, { viewId = "gen-test", done = true, providerId = "sf.raidsignup.roster" },
        "WHISPER", "Alice-Garona", { ignoreStreamBusy = true, controlAck = true })
    assertTrue(sent == true, "teardown ACK: accepted for queueing while healthy")
    c.Bob.GuildGossip._engine.generation = (c.Bob.GuildGossip._engine.generation or 0) + 1
    runSteps(30)
    local after = wireStats.kinds["GG_ACK"] or 0
    assertEq(after - before, 0, "teardown ACK: queued ACK dropped after generation change")
end

io.stdout:write(string.format("%d passed, %d failed\n", passes, failures))
if failures > 0 then
    os.exit(1)
end
io.stdout:write("raid_signup_gossip_tests: ok\n")
