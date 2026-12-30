-- Multi-peer harness for Loot Helper sync tests.
--
-- Every peer loads the production addon modules into its own Lua environment,
-- so peers share no state. Addon messages travel through a stubbed
-- SF.LootHelperComm into one queue and are delivered to the receiver's real
-- Sync:OnControlMessage / Sync:OnBulkMessage routing. Timers run on a shared
-- virtual clock.
--
-- Load with: local H = dofile("tests/lua/support/peer_harness.lua")

local H = {}

local Encoding = dofile("tests/lua/support/wow_encoding.lua")
H.Encoding = Encoding

-- world:NewWorld({ realTransport = true }) runs the shipped Comm.lua, AceComm
-- and ChatThrottleLib. Messages are split, throttled and reassembled, with a
-- conservative model of the client's per-prefix limit applied to every send
-- (10 messages, one back per second).
local TRANSPORT = {
    "SpectrumFederation/Libs/LibStub/LibStub.lua",
    "SpectrumFederation/Libs/CallbackHandler/CallbackHandler-1.0.lua",
    "SpectrumFederation/Libs/AceComm/ChatThrottleLib.lua",
    "SpectrumFederation/Libs/AceComm/AceComm-3.0.lua",
    "SpectrumFederation/modules/LootHelper/Comm.lua",
}
local PREFIX_BURST, PREFIX_PER_SEC = 10, 1

function strtrim(s)
    return tostring(s or ""):match("^%s*(.-)%s*$") or ""
end

function string.trim(s)
    return strtrim(s)
end

function strsplit(delim, text)
    local left, right = string.match(text, "^(.-)" .. delim .. "(.*)$")
    return left, right
end

local JOB_LANE = "SpectrumFederation/modules/LootHelper/JobLane.lua"

local MODULES = {
    "SpectrumFederation/modules/NameUtil.lua",
    "SpectrumFederation/modules/core.lua",
    "SpectrumFederation/modules/LootHelper/SyncProtocol.lua",
    "SpectrumFederation/modules/LootHelper/Members.lua",
    "SpectrumFederation/modules/LootHelper/LootLogValidators.lua",
    "SpectrumFederation/modules/LootHelper/LootLogs.lua",
    JOB_LANE,
    "SpectrumFederation/modules/LootHelper/Identity.lua",
    "SpectrumFederation/modules/LootHelper/SpecWeapons.lua",
    "SpectrumFederation/modules/LootHelper/Bis.lua",
    "SpectrumFederation/modules/LootHelper/Profiles.lua",
    "SpectrumFederation/modules/LootHelper/LootHelper.lua",
    "SpectrumFederation/modules/LootHelper/Impersonation.lua",
}

-- The sync modules come from the shipped TOC, so a new module is exercised in
-- its packaged load order.
local function SyncModules()
    local out = {}
    local toc = assert(io.open("SpectrumFederation/SpectrumFederation.toc", "r"))
    for line in toc:lines() do
        local path = line:match("^(modules/LootHelperSync/[%w_]+%.lua)%s*$")
        if path then
            out[#out + 1] = "SpectrumFederation/" .. path
        end
    end
    toc:close()
    assert(#out > 10, "sync modules not found in the TOC")
    return out
end

local chunkCache = {}
local function LoadInto(env, path, namespace)
    local source = chunkCache[path]
    if not source then
        local f = assert(io.open(path, "r"), "missing " .. path)
        source = f:read("*a")
        f:close()
        chunkCache[path] = source
    end
    local chunk = assert(loadstring(source, "@" .. path))
    setfenv(chunk, env)
    chunk("SpectrumFederation", namespace)
end

-- A wire copy. Addon messages carry plain data only.
local function WireCopy(value, seen)
    local kind = type(value)
    if kind == "string" or kind == "number" or kind == "boolean" or kind == "nil" then
        return value
    end
    assert(kind == "table", "unserializable value on the wire: " .. kind)
    assert(getmetatable(value) == nil, "a metatable object was put on the wire")
    seen = seen or {}
    assert(not seen[value], "cycle on the wire")
    seen[value] = true
    local out = {}
    for k, v in pairs(value) do
        out[WireCopy(k)] = WireCopy(v, seen)
    end
    seen[value] = nil
    return out
end

local function WireSize(value)
    local kind = type(value)
    if kind == "string" then return #value + 2 end
    if kind == "number" then return 6 end
    if kind == "boolean" or kind == "nil" then return 1 end
    local total = 2
    for k, v in pairs(value) do
        total = total + WireSize(k) + WireSize(v)
    end
    return total
end

H.Copy = WireCopy

function H.NewWorld(opts)
    opts = opts or {}
    local world = {
        now = opts.start or 1800000000,
        timers = {},
        queue = {},
        peers = {},
        order = {},
        sent = {},
        errors = {},
        -- drop(message) returning true loses that message.
        drop = nil,
        -- Deliver same-realm senders and roster names without the realm, the
        -- way Ambiguate(sender, "none") does in the client.
        shortSameRealm = opts.shortSameRealm == true,
    }

    local function AddTimer(peer, delay, fn, interval)
        local timer = { at = world.now + (delay or 0), fn = fn, peer = peer, interval = interval }
        function timer:Cancel() self.cancelled = true end
        function timer:IsCancelled() return self.cancelled == true end
        world.timers[#world.timers + 1] = timer
        return timer
    end

    function world:Peer(fullName, peerOpts)
        peerOpts = peerOpts or {}
        local short, realm = fullName:match("^([^%-]+)%-(.+)$")
        assert(short and realm, "peer names are Name-Realm")
        local peer = {
            id = fullName,
            short = short,
            realm = realm,
            online = true,
            world = self,
            printed = {},
        }

        local env = setmetatable({}, { __index = _G })
        env._G = env
        env.SpectrumFederationDB = { lootHelper = { profiles = {}, syncSession = {}, window = {} } }
        env.SpectrumFederationDebugDB = { enabled = false, logs = {} }
        env.GetRealmName = function() return peerOpts.realmName or realm end
        env.GetNormalizedRealmName = function() return peerOpts.normalizedRealm or realm end
        env.UnitFullName = function(unit)
            if unit == "player" then return short, peerOpts.normalizedRealm or realm end
            return nil
        end
        env.UnitName = function(unit)
            if unit == "player" then return short end
            return nil
        end
        env.UnitClass = function() return "Warrior", "WARRIOR" end
        env.UnitIsConnected = function() return true end
        env.GetServerTime = function() return math.floor(world.now + (peerOpts.clockOffset or 0)) end
        env.time = function() return math.floor(world.now + (peerOpts.clockOffset or 0)) end
        env.GetTime = function() return world.now - 1800000000 end
        env.date = os.date
        env.C_Timer = {
            NewTimer = function(delay, fn) return AddTimer(peer, delay, fn) end,
            After = function(delay, fn) AddTimer(peer, delay, fn) end,
            NewTicker = function(delay, fn) return AddTimer(peer, delay, fn, delay) end,
        }
        env.InCombatLockdown = function() return false end
        env.IsInRaid = function() return true end
        env.IsInGroup = function() return true end
        local function roster()
            local out = {}
            for _, id in ipairs(world.order) do
                if world.peers[id].online then out[#out + 1] = id end
            end
            return out
        end
        env.GetNumGroupMembers = function() return #roster() end
        env.GetNumSubgroupMembers = function() return 0 end
        env.GetRaidRosterInfo = function(i)
            local id = roster()[i]
            if not id then return nil end
            local other = world.peers[id]
            if (world.shortSameRealm or world.shortRoster) and other.realm == realm then id = other.short end
            return id, 0, 1, 80, "Warrior", "WARRIOR", "Raid", true, false, nil
        end
        peer.frames = {}
        env.CreateFrame = function()
            local frame = { scripts = {}, shown = true }
            function frame:SetScript(event, fn) self.scripts[event] = fn end
            function frame:RegisterEvent() end
            function frame:UnregisterEvent() end
            function frame:UnregisterAllEvents() end
            function frame:Show() self.shown = true end
            function frame:Hide() self.shown = false end
            function frame:IsShown() return self.shown end
            peer.frames[#peer.frames + 1] = frame
            return frame
        end
        env.C_EncodingUtil = Encoding
        env.hooksecurefunc = function() end
        -- Test items are plate helms, rings (3xxxx) or trinkets (4xxxx).
        env.GetItemInfoInstant = function(item)
            local id = tonumber(item) or tonumber(tostring(item):match("item:(%d+)")) or 0
            if id >= 40000 then return id, "Armor", "Miscellaneous", "INVTYPE_TRINKET", 0, 4, 0 end
            if id >= 30000 then return id, "Armor", "Miscellaneous", "INVTYPE_FINGER", 0, 4, 0 end
            return id, "Armor", "Plate", "INVTYPE_HEAD", 0, 4, 4
        end
        env.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end

        local SF = {}
        peer.env = env
        peer.SF = SF

        local function note(level)
            return function(_, category, message, ...)
                if level == "ERROR" then
                    local ok, text = pcall(string.format, tostring(message), ...)
                    world.errors[#world.errors + 1] = fullName .. " " .. tostring(category) .. ": "
                        .. (ok and text or tostring(message))
                end
            end
        end
        SF.Debug = setmetatable({
            Verbose = note("VERBOSE"),
            Info = note("INFO"),
            Warn = note("WARN"),
            Error = note("ERROR"),
            Log = function() end,
        }, { __call = function() end })
        SF.PrintWarning = function(_, message) peer.printed[#peer.printed + 1] = tostring(message) end
        SF.PrintInfo = SF.PrintWarning
        SF.PrintError = SF.PrintWarning
        SF.PrintSuccess = SF.PrintWarning

        local realTransport = opts.realTransport == true
        if realTransport then
            local buckets = {}
            local function send(prefix, text, distribution, target)
                assert(#text <= 255, "addon message over 255 bytes")
                local bucket = buckets[prefix] or { tokens = PREFIX_BURST, at = world.now }
                buckets[prefix] = bucket
                bucket.tokens = math.min(PREFIX_BURST, bucket.tokens + (world.now - bucket.at) * PREFIX_PER_SEC)
                bucket.at = world.now
                if bucket.tokens < 1 then
                    return 3 -- Enum.SendAddonMessageResult.AddonMessageThrottle
                end
                bucket.tokens = bucket.tokens - 1
                peer.chunkBytes = (peer.chunkBytes or 0) + #text
                world.queue[#world.queue + 1] = { chunk = true, from = fullName, prefix = prefix,
                    text = text, distribution = distribution, target = target }
                return 0
            end
            env.C_ChatInfo = {
                SendAddonMessage = send,
                SendAddonMessageLogged = send,
                SendChatMessage = function() end,
                RegisterAddonMessagePrefix = function() return true end,
            }
            env.Enum = { SendAddonMessageResult = { Success = 0, AddonMessageThrottle = 3,
                NotInGroup = 5, ChannelThrottle = 8, GeneralError = 9 } }
            env.securecallfunction = function(fn, ...) return fn(...) end
            env.geterrorhandler = function()
                return function(err) world.errors[#world.errors + 1] = fullName .. ": " .. tostring(err) end
            end
            -- The client's xpcall passes arguments through; Lua 5.1's does not.
            env.xpcall = function(fn, handler, ...)
                local args, n = { ... }, select("#", ...)
                return xpcall(function() return fn(unpack(args, 1, n)) end, handler)
            end
            env.GetFramerate = function() return 60 end
            env.Ambiguate = function(name) return name end
            env.strlen, env.strsub, env.strfind, env.format = string.len, string.sub, string.find, string.format
            env.tinsert, env.tremove = table.insert, table.remove
            env.table = setmetatable({ wipe = env.wipe }, { __index = table })
            env.issecurevariable = function() return false end
            for _, path in ipairs(TRANSPORT) do
                LoadInto(env, path, SF)
            end
            SF.LootHelperComm:Init()
            -- Record each logical message with its envelope size.
            local comm = SF.LootHelperComm
            local realSend = comm.Send
            comm.Send = function(self, kind, msgType, payload, distribution, target, prio, sendOpts)
                local realRaw = self.SendCommMessage
                local bytes = 0
                local wire = env.C_EncodingUtil.SerializeCBOR(payload or {})
                bytes = math.ceil(#wire / 3) * 4
                if sendOpts and sendOpts.enc == "B64CBORZ" then bytes = nil end
                world.sent[#world.sent + 1] = { from = fullName, kind = kind, msgType = msgType,
                    payload = WireCopy(payload), distribution = distribution, target = target, bytes = bytes or 0 }
                return realSend(self, kind, msgType, payload, distribution, target, prio, sendOpts)
            end
            AddTimer(peer, 0.1, function()
                for _, frame in ipairs(peer.frames) do
                    if frame.shown and frame.scripts.OnUpdate then
                        frame.scripts.OnUpdate(frame, 0.1)
                    end
                end
            end, 0.1)
        end

        if not realTransport then SF.LootHelperComm = {
            Send = function(_, kind, msgType, payload, distribution, target, _, sendOpts)
                local message = {
                    from = fullName,
                    kind = kind,
                    msgType = msgType,
                    payload = WireCopy(payload),
                    distribution = distribution,
                    target = target,
                }
                message.bytes = WireSize(message.payload)
                world.sent[#world.sent + 1] = message
                world.queue[#world.queue + 1] = message
                local callback = sendOpts and sendOpts.callback
                if callback then callback(nil, message.bytes, message.bytes, true) end
                return true
            end,
        } end

        for _, path in ipairs(MODULES) do
            -- The job lane is newer than some revisions the baseline is run on.
            local present = path ~= JOB_LANE or io.open(path, "r")
            if present then
                if type(present) == "userdata" then present:close() end
                LoadInto(env, path, SF)
            end
        end
        for _, path in ipairs(SyncModules()) do
            LoadInto(env, path, SF)
        end

        SF.lootHelperDB = env.SpectrumFederationDB.lootHelper
        SF.lootHelperDB.enabled = true
        SF.GetPlayerClass = function() return "WARRIOR" end
        SF.LootHelperSync.cfg.adminReplyJitterMsMin = 0
        SF.LootHelperSync.cfg.adminReplyJitterMsMax = 0
        SF.LootHelperSync.cfg.memberReplyJitterMsMin = 0
        SF.LootHelperSync.cfg.memberReplyJitterMsMax = 0
        SF.LootHelperSync.cfg.requestRetryJitterMsMin = 600
        SF.LootHelperSync.cfg.requestRetryJitterMsMax = 600
        peer.Sync = SF.LootHelperSync

        self.peers[fullName] = peer
        self.order[#self.order + 1] = fullName
        setmetatable(peer, { __index = H.PeerMethods })
        return peer
    end

    local function Find(name)
        if world.peers[name] then return world.peers[name] end
        for _, id in ipairs(world.order) do
            local peer = world.peers[id]
            if peer.short == name then return peer end
        end
        return nil
    end

    local function Deliver(message)
        local targets = {}
        if message.distribution == "WHISPER" then
            targets[1] = Find(message.target)
        else
            for _, id in ipairs(world.order) do
                if id ~= message.from then targets[#targets + 1] = world.peers[id] end
            end
        end
        local sender = world.peers[message.from]
        if message.chunk then
            for _, peer in ipairs(targets) do
                if peer.online and sender.online and not (world.dropChunk and world.dropChunk(message, peer)) then
                    local ace = peer.env.LibStub("AceComm-3.0")
                    ace.frame.scripts.OnEvent(ace.frame, "CHAT_MSG_ADDON", message.prefix,
                        message.text, message.distribution, message.from)
                end
            end
            return
        end
        for _, peer in ipairs(targets) do
            if peer.online and sender.online and not (world.drop and world.drop(message, peer)) then
                local payload = WireCopy(message.payload)
                local from = message.from
                if world.shortSameRealm and sender.realm == peer.realm then from = sender.short end
                if message.kind == "BULK" then
                    peer.Sync:OnBulkMessage(from, message.msgType, payload, message.distribution)
                else
                    peer.Sync:OnControlMessage(from, message.msgType, payload, message.distribution)
                end
            end
        end
    end

    function world:Deliver()
        local guard = 0
        while #self.queue > 0 do
            guard = guard + 1
            assert(guard < 5000, "message storm: queue does not drain")
            Deliver(table.remove(self.queue, 1))
        end
    end

    -- Advance virtual time, delivering messages and firing due timers in order.
    function world:Run(seconds)
        local deadline = self.now + (seconds or 0)
        local guard = 0
        self:Deliver()
        while true do
            guard = guard + 1
            assert(guard < (opts.realTransport and 5000000 or 100000), "timer storm")
            local nextIndex, nextTimer
            for i = #self.timers, 1, -1 do
                if self.timers[i].cancelled then
                    table.remove(self.timers, i)
                end
            end
            for i, timer in ipairs(self.timers) do
                if timer.at <= deadline and (not nextTimer or timer.at < nextTimer.at) then
                    nextIndex, nextTimer = i, timer
                end
            end
            if not nextTimer then break end
            if nextTimer.at > self.now then self.now = nextTimer.at end
            if nextTimer.interval then
                nextTimer.at = self.now + nextTimer.interval
            else
                table.remove(self.timers, nextIndex)
            end
            if nextTimer.peer.online then
                nextTimer.fn()
            end
            self:Deliver()
        end
        self.now = deadline
    end

    function world:Count(msgType, from)
        local n, bytes = 0, 0
        for _, message in ipairs(self.sent) do
            if message.msgType == msgType and (not from or message.from == from) then
                n = n + 1
                bytes = bytes + message.bytes
            end
        end
        return n, bytes
    end

    return world
end

H.PeerMethods = {}
local P = H.PeerMethods

function P:Profile()
    return self.SF.lootHelperDB.profiles[self.profileId]
end

-- Owner creates the profile with production mutators. "Need" qualifies for
-- BiS and every member has a stored specialization, so awards consume slots.
function P:CreateProfile(name, members, admins)
    local SF = self.SF
    local profile = assert(SF.LootProfile.new(name), "profile")
    self.profileId = profile:GetProfileId()
    SF.lootHelperDB.profiles[self.profileId] = profile
    SF:SetActiveProfileById(self.profileId)
    for _, id in ipairs(members) do
        if not profile:getMemberByID(id) then
            assert(profile:AddMember(SF.Member.new(id, "member", "WARRIOR")), "member " .. id)
        end
    end
    for _, id in ipairs(admins or {}) do
        profile:AddAdminMemberId(id, {})
    end
    for _, id in ipairs(members) do
        assert(profile:SetMemberSpec(id, 71))
    end
    assert(profile:AddRCLootCouncilBisResponse("Need"))
    return profile
end

-- Another peer receives the profile through the production snapshot path.
function P:ImportFrom(source)
    local SF = self.SF
    local snapshot = WireCopy(source:Profile():ExportSnapshot())
    local profile = assert(self.Sync:CreateProfileFromMeta(snapshot.meta))
    local ok, _, err = profile:ImportSnapshot(snapshot, { allowUnknownEventType = true })
    assert(ok, "import: " .. tostring(err))
    self.profileId = source.profileId
    SF.lootHelperDB.profiles[self.profileId] = profile
    SF:SetActiveProfileById(self.profileId)
    self.Sync:RebuildProfile(self.profileId, "test_import")
    return profile
end

-- What a /reload keeps: the saved profile and session descriptor survive; the
-- sync runtime starts empty. The caller runs the production restore.
function P:Reload()
    local saved = WireCopy(self.SF.lootHelperDB.syncSession)
    self.Sync:_ResetSessionState("test_reload")
    self.SF.lootHelperDB.syncSession = saved
end

function P:History(historyId, winner, itemId, extra)
    local history = {
        id = historyId,
        lootWon = "|cffa335ee|Hitem:" .. itemId .. "::::::::80:259:::::::::|h[Item " .. itemId .. "]|h|r",
        response = "Need",
        responseID = 1,
        equipLoc = itemId >= 40000 and "INVTYPE_TRINKET"
            or itemId >= 30000 and "INVTYPE_FINGER" or "INVTYPE_HEAD",
        class = "WARRIOR",
    }
    for k, v in pairs(extra or {}) do history[k] = v end
    return history
end

-- The production ingestion call the RC integration makes on an admin client.
function P:Award(awarder, winner, history)
    local SF = self.SF
    local canonical = assert(SF.LootLog.BuildRCLootCouncilCanonical(awarder, winner, history), "canonical")
    local ok, err = self:Profile():TryAddRCLootCouncilAward(canonical)
    return ok, err, canonical.awardKey
end

function P:BonusRoll(awarder, winner, history)
    local SF = self.SF
    history.responseID = "BONUS_ROLL"
    local canonical = assert(SF.LootLog.BuildBonusRollCanonical(awarder, winner, history), "canonical bonus")
    local ok, err = self:Profile():TryAddBonusRoll(canonical)
    return ok, err, canonical.awardKey
end

function P:Has(logId)
    local profile = self:Profile()
    return profile ~= nil and profile._logIndex ~= nil and profile._logIndex[logId] == true
end

function P:Rows(eventType, predicate)
    local out = {}
    for _, log in ipairs(self:Profile()._lootLogs or {}) do
        if log:GetEventType() == eventType and (not predicate or predicate(log:GetEventData(), log)) then
            out[#out + 1] = log
        end
    end
    return out
end

function P:OutcomeFor(awardKey)
    local rows = self:Rows("BIS_OUTCOME", function(data) return data.awardKey == awardKey end)
    if #rows == 0 then return nil, 0 end
    return rows[1]:GetEventData().outcome, #rows
end

function H.Assertions()
    local state = { passes = 0, failures = 0 }
    local function check(cond, message)
        if cond then
            state.passes = state.passes + 1
            io.stdout:write("ok: " .. message .. "\n")
        else
            state.failures = state.failures + 1
            io.stderr:write("FAIL: " .. message .. "\n")
        end
    end
    local function equal(actual, expected, message)
        check(actual == expected,
            message .. (actual == expected and "" or
                string.format(" (expected %s, got %s)", tostring(expected), tostring(actual))))
    end
    local function finish()
        io.stdout:write(string.format("\n%d passed, %d failed\n", state.passes, state.failures))
        os.exit(state.failures == 0 and 0 or 1)
    end
    return check, equal, finish
end

return H
