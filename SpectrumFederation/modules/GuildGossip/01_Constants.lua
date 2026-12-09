-- Guild Gossip Phase 1 constants (issue #378 C1 + D1).
local addonName, SF = ...

SF.GuildGossip = SF.GuildGossip or {}
local GG = SF.GuildGossip

GG.PREFIX = "SF_GG"
GG.PROTO_MIN = 1
GG.PROTO_MAX = 1
GG.PROTO_CURRENT = 1

GG.ENC_NONE = "NONE"
GG.ENC_B64CBOR = "B64CBOR"
-- Compressed gossip is rejected before decompression (owner decision).

GG.MSG = {
    DISC = "GG_DISC",
    VIEW = "GG_VIEW",
    MANIFEST = "GG_MANI",
    BODY = "GG_BODY",
    ACK = "GG_ACK",
    NACK = "GG_NACK",
}

GG.TRAFFIC_CLASS = "BACKGROUND"
GG.ACE_PRIO = "BULK"

-- C1
GG.BUCKET_COUNT = 64
GG.VIEW_IDLE_TIMEOUT_SEC = 120
-- A live peer answers a VIEW request (offer or busy) promptly. A peer that
-- vanished (reload/logout before the roster notices) would otherwise hold the
-- single outgoing pull slot for VIEW_IDLE_TIMEOUT_SEC per attempt.
GG.VIEW_RESPONSE_TIMEOUT_SEC = 15
GG.VIEW_RESPONSE_RETRY_MAX = 1
GG.PAGE_RETRY_MAX = 2
GG.PAGE_RETRY_BACKOFF = { 5, 15 }
GG.POST_EXHAUSTION_COOLDOWN_SEC = 60
-- Suspend peer/provider exchanges after pending/rejected outcomes until a
-- meaningful provider change or this deadline (whichever comes first).
GG.UNRESOLVED_BACKOFF_SEC = 30

-- D1 scheduling / FPS
GG.FPS_ENTER_SLOW = 30
GG.FPS_RETURN_NORMAL = 40
GG.FPS_ENTER_SLOW_STREAK_SEC = 2
GG.FPS_RETURN_NORMAL_STREAK_SEC = 5
GG.FPS_SAMPLE_INTERVAL_SEC = 1

GG.STEP_CADENCE = { NORMAL = 0.1, SLOW = 1.0 }
GG.CPU_TARGET_MS = { NORMAL = 0.5, SLOW = 0.25 }
GG.INCOMING_APPS_PER_STEP = { NORMAL = 8, SLOW = 1 }
GG.INDEX_ENTRIES_PER_STEP = { NORMAL = 64, SLOW = 8 }
GG.MANIFEST_ENTRIES = { NORMAL = 32, SLOW = 4 }
GG.BODIES_PER_MESSAGE = { NORMAL = 8, SLOW = 1 }

GG.MAX_ENCODED_ENVELOPE = 4096
GG.MAX_DISCOVERY_BYTES = 240
GG.MAX_RECORD_CBOR = 2048
GG.MAX_ADMITTED_OUT_BYTES = 8192

GG.MAX_CONCURRENT_PULLS_OUT = 1
GG.MAX_CONCURRENT_PULLS_IN = 1

GG.MAX_PEERS = 64
GG.PEER_EXPIRE_SEC = 600

GG.MAX_PARTIAL_MESSAGES = 4
GG.MAX_PARTIAL_BYTES_EACH = 4096
GG.MAX_PARTIAL_BYTES_TOTAL = 16384
GG.MAX_PARTIAL_FRAGMENTS = 32 -- including empty non-progress fragments
GG.REASSEMBLY_IDLE_SEC = 30
GG.MAX_UNRESOLVED = 64
GG.UNRESOLVED_TTL_SEC = 600
GG.FOREGROUND_RESERVED_SLOTS = 4
GG.FOREGROUND_RESERVED_QUEUE = 8
GG.MAX_CBOR_NODES = 256
GG.MAX_CBOR_DEPTH = 8
GG.SERVED_VIEW_IDLE_TIMEOUT_SEC = 120

GG.MAX_RECV_QUEUE_MESSAGES = 4
GG.MAX_RECV_QUEUE_BYTES = 16384

GG.CHANGE_DEBOUNCE_SEC = 2
GG.CHANGE_DEBOUNCE_MAX_SEC = 5

-- First contact with a compatible peer (login, reload, roster return) is
-- answered with one jittered discovery so the newcomer learns our state
-- without waiting for the next periodic announcement. Rate limited per client
-- so a mass login costs at most one discovery per client per window.
GG.NEW_PEER_REPLY_JITTER = { 1, 4 }
GG.NEW_PEER_REPLY_MIN_SEC = 30

GG.DISCOVERY_INITIAL_JITTER = { 3, 10 }
GG.DISCOVERY_INTERVAL = { 120, 180 }
GG.RESUME_JITTER = { 3, 10 }

GG.SYNTHETIC_PROVIDER_ID = "sf.synthetic.gossip"
GG.SYNTHETIC_SCHEMA = 1
