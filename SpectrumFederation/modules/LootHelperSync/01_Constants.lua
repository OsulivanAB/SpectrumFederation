local addonName, SF = ...
SF.LootHelperSync = SF.LootHelperSync or {}
local Sync = SF.LootHelperSync

-- ============================================================================
-- Constants / Message Types
-- ============================================================================

Sync.PROTO_VERSION = 9

Sync.PREFIX = {
    CONTROL = "SF_LH",
    BULK = "SF_LHB"
}

Sync.MSG = {
    -- Admn convergence (Sequence 1)
    ADMIN_SYNC      = "ADMIN_SYNC",
    ADMIN_STATUS    = "ADMIN_STATUS",
    LOG_REQ         = "LOG_REQ",
    AUTH_LOGS       = "AUTH_LOGS",

    -- Session lifecycle (Sequence 2)
    SES_START       = "SES_START",
    SES_REANNOUNCE  = "SES_REANNOUNCE",
    SES_HEARTBEAT   = "SES_HEARTBEAT",
    SES_END         = "SES_END",
    HAVE_PROFILE    = "HAVE_PROFILE",
    NEED_PROFILE    = "NEED_PROFILE",
    NEED_LOGS       = "NEED_LOGS",
    PROFILE_SNAPSHOT= "PROFILE_SNAPSHOT",

    -- Live Updates (Sequence 3)
    NEW_LOG         = "NEW_LOG",

    -- Catch-up of external counter-0 rows (RC awards and bonus rolls)
    EXT_ROWS_REQ    = "EXT_ROWS_REQ",
    EXT_ROWS        = "EXT_ROWS",

    -- Coordinator handoff (Sequence 4)
    COORD_TAKEOVER  = "COORD_TAKEOVER",

    -- Safe Mode
    SAFE_MODE_REQ   = "SAFE_MODE_REQ",
    SAFE_MODE_SET   = "SAFE_MODE_SET",

    -- RC integration config (config-only; never a full profile snapshot)
    RC_CONFIG_REQ   = "RC_CONFIG_REQ",
    RC_CONFIG_SET   = "RC_CONFIG_SET",

    -- Raid Check minimum item level (config-only; not a profile snapshot)
    RAID_CHECK_ILVL_REQ = "RAID_CHECK_ILVL_REQ",
    RAID_CHECK_ILVL_SET = "RAID_CHECK_ILVL_SET",

    -- Session-scoped missing-requirements warning dedupe. Not profile history.
    PREP_NOTICE = "PREP_NOTICE",
    -- Coordinator-serialized exclusive claim before a missing-requirements whisper.
    PREP_WARN_CLAIM_REQ = "PREP_WARN_CLAIM_REQ",
    PREP_WARN_CLAIM_ACK = "PREP_WARN_CLAIM_ACK",
    PREP_WARN_CLAIM_RELEASE = "PREP_WARN_CLAIM_RELEASE",
    -- Group-visible grant replication before ACK/delivery.
    PREP_WARN_CLAIM_GRANT = "PREP_WARN_CLAIM_GRANT",
    -- Raid Consumables config and append-only accounting
    CONSUMABLES_OP = "CONSUMABLES_OP",
    CONSUMABLES_CONFIG = "CONSUMABLES_CONFIG",
    CONSUMABLES_EVENT = "CONSUMABLES_EVENT",
    CONSUMABLES_TRADE_FREEZE = "CONSUMABLES_TRADE_FREEZE",
    -- Guild Bank observation verification (Issue #366 PR2)
    CONSUMABLES_OBS_REPORT = "CONSUMABLES_OBS_REPORT",
    CONSUMABLES_REVIEW_REQ = "CONSUMABLES_REVIEW_REQ",
    CONSUMABLES_REVIEW_SUMMARY = "CONSUMABLES_REVIEW_SUMMARY",
    CONSUMABLES_OBS_DECISION = "CONSUMABLES_OBS_DECISION",
}
