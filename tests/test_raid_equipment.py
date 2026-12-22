"""Run production Lua Raid Equipment Policy and CheckRun tests."""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parents[1]
PARENT_TOC = REPO_ROOT / "SpectrumFederation" / "SpectrumFederation.toc"
POLICY = REPO_ROOT / "SpectrumFederation" / "modules" / "RaidEquipment" / "Policy.lua"
CHECK_RUN = REPO_ROOT / "SpectrumFederation" / "modules" / "RaidEquipment" / "CheckRun.lua"
POLICY_TESTS = REPO_ROOT / "tests" / "lua" / "raid_equipment_policy_tests.lua"
RANGED_OFFHAND_TESTS = REPO_ROOT / "tests" / "lua" / "raid_equipment_ranged_offhand_tests.lua"
RUN_TESTS = REPO_ROOT / "tests" / "lua" / "raid_check_run_tests.lua"
COMPLETION_TESTS = REPO_ROOT / "tests" / "lua" / "raid_check_completion_tests.lua"
FRESH_SNAPSHOT_TESTS = REPO_ROOT / "tests" / "lua" / "raid_equipment_fresh_snapshot_tests.lua"
STABILITY_TESTS = REPO_ROOT / "tests" / "lua" / "raid_equipment_stability_tests.lua"
EARLY_PREP_TESTS = REPO_ROOT / "tests" / "lua" / "early_preparation_tests.lua"
BACKGROUND_QUEUE_TESTS = REPO_ROOT / "tests" / "lua" / "background_inspect_queue_tests.lua"
OBSERVATION_AUTHORITY_TESTS = (
    REPO_ROOT / "tests" / "lua" / "raid_check_observation_authority_tests.lua"
)
EARLY_PREP = REPO_ROOT / "SpectrumFederation" / "modules" / "RaidEquipment" / "EarlyPreparation.lua"
PRESENCE_TESTS = REPO_ROOT / "tests" / "lua" / "raid_check_presence_tests.lua"
ITEM_LEVEL_CONFIG_TESTS = REPO_ROOT / "tests" / "lua" / "raid_check_item_level_config_tests.lua"
GLANCE_TESTS = REPO_ROOT / "tests" / "lua" / "roster_glance_tests.lua"
REFRESH_WORK_TESTS = REPO_ROOT / "tests" / "lua" / "roster_refresh_work_tests.lua"
READINESS_CACHE_TESTS = REPO_ROOT / "tests" / "lua" / "roster_readiness_cache_tests.lua"
SCHEMA = REPO_ROOT / "SpectrumFederation" / "modules" / "Settings" / "Schema.lua"
RAID_EQUIPMENT_PAGE = (
    REPO_ROOT / "SpectrumFederation" / "modules" / "UI" / "Settings" / "Pages" / "RaidEquipment.lua"
)


def _lua51() -> str:
    path = shutil.which("lua5.1")
    if path:
        return path
    pytest.fail("lua5.1 is required to execute production Raid Equipment tests")


def _run_lua(test_file: Path, label: str) -> None:
    result = subprocess.run(
        [_lua51(), str(test_file)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        pytest.fail(
            f"lua5.1 {label} tests failed\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
    assert "0 failed" in result.stdout


def test_raid_equipment_policy_production_lua():
    _run_lua(POLICY_TESTS, "Raid Equipment Policy")
    assert POLICY.exists()


def test_raid_equipment_ranged_offhand_production_lua():
    _run_lua(RANGED_OFFHAND_TESTS, "Raid Equipment ranged off hand")
    assert RANGED_OFFHAND_TESTS.exists()


def test_raid_check_run_production_lua():
    _run_lua(RUN_TESTS, "Raid Check run")
    assert CHECK_RUN.exists()


def test_raid_check_completion_production_lua():
    _run_lua(COMPLETION_TESTS, "Raid Check completion")
    assert COMPLETION_TESTS.exists()
    raid_check = (REPO_ROOT / "SpectrumFederation" / "modules" / "RaidCheck.lua").read_text(
        encoding="utf-8"
    )
    loot_helper = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "UI" / "Settings" / "Pages" / "LootHelper.lua"
    ).read_text(encoding="utf-8")
    assert "EmitAdminCompletionSummary" in raid_check
    assert "GetLastUiStatus" in raid_check
    assert "BeginUiStatusInvocation" in raid_check
    assert "RegisterUiStatusListener" in raid_check
    assert "ApplyRaidCheckButtonStatus" in loot_helper
    assert "EnsureRaidCheckUiStatusListener" in loot_helper
    assert "UiStatusBelongsToCurrentInvocation" in loot_helper
    assert "FormatCompletionSummary" in CHECK_RUN.read_text(encoding="utf-8")


def test_raid_equipment_fresh_install_snapshot_production_lua():
    _run_lua(FRESH_SNAPSHOT_TESTS, "Raid Equipment fresh snapshot")
    assert RAID_EQUIPMENT_PAGE.exists()


def test_raid_equipment_stability_production_lua():
    _run_lua(STABILITY_TESTS, "Raid Equipment stability")
    assert RAID_EQUIPMENT_PAGE.exists()


def test_raid_check_item_level_config_production_lua():
    _run_lua(ITEM_LEVEL_CONFIG_TESTS, "Raid Check item level config")
    assert ITEM_LEVEL_CONFIG_TESTS.exists()


def test_item_level_capture_uses_blizzard_equipped_value():
    raid_check = (REPO_ROOT / "SpectrumFederation" / "modules" / "RaidCheck.lua").read_text(
        encoding="utf-8"
    )
    page = RAID_EQUIPMENT_PAGE.read_text(encoding="utf-8")
    assert "C_PaperDollInfo.GetAverageItemLevel" in raid_check
    assert "C_PaperDollInfo.GetInspectItemLevel" in raid_check
    assert "CalculateAverageItemLevel" not in raid_check
    assert "overallEquippedItemLevel" in raid_check
    assert "ReevaluateFrozenRunPolicies" in raid_check
    profiles = (REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelper" / "Profiles.lua").read_text(
        encoding="utf-8"
    )
    routing = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "13_Routing.lua"
    ).read_text(encoding="utf-8")
    assert "PublishRaidCheckItemLevelPolicy(self)" in profiles
    assert "RAID_CHECK_ILVL_SET" in routing
    assert "RAID_CHECK_ILVL_REQ" in routing
    inspect_ready = raid_check.split("function RC:_HandleInspectReady", 1)[1]
    inspect_ready = inspect_ready.split("\nfunction RC:", 1)[0]
    local_capture = raid_check.split("elseif player and IsSelfUnit(unit) then", 1)[1]
    local_capture = local_capture.split("function RC:_ApplyCheckConsequences", 1)[0]
    assert "AttemptKindForIncompleteReason" in local_capture
    assert "CheckRun.MarkAttempt(player, kind, true, now)" in local_capture
    assert "AttemptCountsAsProgress" in local_capture
    assert "PlayerMayQueueInspect" in local_capture
    assert "lastLocalCaptureAt" in local_capture
    assert "_InvalidateLocalTroubleshootingSnapshot()" in local_capture
    assert "PlayerNeedsMoreInspects(player)" in local_capture
    assert "KeepKnownOverallItemLevel(" in inspect_ready
    assert inspect_ready.index("KeepKnownOverallItemLevel(") < inspect_ready.index(
        "RecalculateCapturedSummary(captured)"
    )
    assert "entry.averageItemLevel" not in inspect_ready.split("KeepKnownOverallItemLevel(", 1)[1].split(
        ")", 1
    )[0]
    assert "SetAuditItemLevelPulse(dataRow.ItemLevel, belowMinimum)" in page
    assert "SetAuditItemLevelPulse(dataRow" not in page.replace(
        "SetAuditItemLevelPulse(dataRow.ItemLevel, belowMinimum)",
        "",
    )


def test_raid_check_presence_production_lua():
    _run_lua(PRESENCE_TESTS, "Raid Check presence")
    assert PRESENCE_TESTS.exists()


def test_roster_glance_production_lua():
    _run_lua(GLANCE_TESTS, "Loot Helper glance roster")
    assert GLANCE_TESTS.exists()


def test_roster_refresh_work_production_lua():
    _run_lua(REFRESH_WORK_TESTS, "Loot Helper roster refresh work")
    assert REFRESH_WORK_TESTS.exists()


def test_raid_equipment_auto_refresh_defaults_off():
    schema = SCHEMA.read_text(encoding="utf-8")
    assert "raidCheckAuditAutoRefresh = false" in schema


def test_background_inspect_queue_stops_with_last_consumer():
    _run_lua(BACKGROUND_QUEUE_TESTS, "background inspect queue")


def test_raid_check_observation_authority_production_lua():
    _run_lua(OBSERVATION_AUTHORITY_TESTS, "Raid Check observation authority")
    raid_check = (REPO_ROOT / "SpectrumFederation" / "modules" / "RaidCheck.lua").read_text(
        encoding="utf-8"
    )
    check_run = CHECK_RUN.read_text(encoding="utf-8")
    assert "function RC:_InvalidateLastGoodForAliases(aliases)" in raid_check
    assert "clearLastGood = true" in raid_check
    assert "authoritativeComplete" in raid_check
    assert "captured.blended ~= true" in raid_check
    assert "SESSION_LAST_GOOD_SECONDS = 20 * 60" in check_run
    assert "UsableSameSessionLastGood" in check_run
    assert "IsUnscopedLastGood" in check_run


def test_early_preparation_whispers_production_lua():
    _run_lua(EARLY_PREP_TESTS, "Early Preparation")
    source = EARLY_PREP.read_text(encoding="utf-8")
    raid_check = (REPO_ROOT / "SpectrumFederation" / "modules" / "RaidCheck.lua").read_text(encoding="utf-8")
    routing = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "13_Routing.lua"
    ).read_text(encoding="utf-8")
    parent = PARENT_TOC.read_text(encoding="utf-8")
    assert "C_Timer" not in source
    assert "CreateFrame" not in source
    assert "NotifyInspect(" not in source
    assert "Policy.EvaluateObservation" in raid_check
    assert "PREP_NOTICE" in routing
    assert "modules/RaidEquipment/EarlyPreparation.lua" in parent
    assert parent.index("modules/RaidCheck.lua") < parent.index("modules/RaidEquipment/EarlyPreparation.lua")
    consequences = raid_check.split("function RC:_ApplyCheckConsequences", 1)[1]
    consequences = consequences.split("\nfunction RC:_TryReleaseCheckConsequences", 1)[0]
    unprepared, prepared = consequences.split("elseif classId == CheckRun.CLASS.PREPARED then", 1)
    assert "WasWarned" in unprepared
    assert "WasWarned" not in prepared
    assert "WhisperPrepared" in prepared
    assert "DeliverMissingRequirementsWhisper" in unprepared
    assert unprepared.index("DeliverMissingRequirementsWhisper") < unprepared.index("CommitWarned")
    equipment = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "UI" / "Settings" / "Pages" / "RaidEquipment.lua"
    ).read_text(encoding="utf-8")
    public_api = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "18_PublicAPI.lua"
    ).read_text(encoding="utf-8")
    reannounce = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "14_HandlersControl.lua"
    ).read_text(encoding="utf-8")
    session_start = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "09_AdminConvergence.lua"
    ).read_text(encoding="utf-8")
    session_start_handler = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "11_Heartbeat.lua"
    ).read_text(encoding="utf-8")
    assert 'consumerId = "equipment page"' in equipment
    assert "EarlyPrep.ConsumerId" in raid_check or "opts.consumerId" in raid_check
    assert "SessionAnnouncedForDedupe" in raid_check
    assert public_api.count("AttachToPayload") >= 2
    reannounce_fn = reannounce.split("function Sync:HandleSessionReannounce", 1)[1]
    reannounce_fn = reannounce_fn.split("\nfunction ", 1)[0]
    assert "AcceptRemotePrepNotice" in reannounce_fn
    heartbeat_fn = reannounce.split("function Sync:HandleSessionHeartbeat", 1)[1]
    heartbeat_fn = heartbeat_fn.split("\nfunction ", 1)[0]
    assert "AcceptRemotePrepNotice" in heartbeat_fn
    start_fn = session_start.split("function Sync:BroadcastSessionStart", 1)[1]
    start_fn = start_fn.split("\nfunction ", 1)[0]
    assert start_fn.index("AttachToPayload") < start_fn.index("SES_START")
    start_handler = session_start_handler.split("function Sync:HandleSessionStart", 1)[1]
    start_handler = start_handler.split("\nfunction ", 1)[0]
    assert "AcceptRemotePrepNotice" in start_handler
    assert start_handler.index("AcceptRemotePrepNotice") < start_handler.index('_PersistSessionState("HandleSessionStart")')
    assert "ApplySesStartSendResult" in public_api
    assert "entry.blended" in raid_check
    evaluate = source.split("function EarlyPrep:EvaluateMember", 1)[1]
    evaluate = evaluate.split("\nfunction ", 1)[0]
    assert evaluate.count(":GetAuthoritativePreparation") == 1
    assert evaluate.index("GetPreparationObservationStamp") < evaluate.index(":GetAuthoritativePreparation")
    record_at = evaluate.index("WarningRecordable")
    claim_at = evaluate.index("BeginMissingWhisper")
    deliver_at = evaluate.index(":DeliverMissingRequirementsWhisper")
    assert record_at < claim_at < deliver_at
    deliver = raid_check.split("function RC:DeliverMissingRequirementsWhisper", 1)[1]
    deliver = deliver.split("\nfunction ", 1)[0]
    assert deliver.index("InChatMessagingLockdown") < deliver.index("WhisperMissing")
    stamp = raid_check.split("function RC:GetPreparationObservationStamp", 1)[1]
    stamp = stamp.split("\nfunction ", 1)[0]
    assert "PreparationFromCaptured" not in stamp
    reannounce_send = public_api.split("function Sync:ReannounceSession", 1)[1]
    assert reannounce_send.index("if not accepted") < reannounce_send.index("_ScheduleReannounceRetry")
    assert "_HandleExhaustedReannounce" in reannounce_send
    assert "function Sync.ReannounceRetryDecision" in session_start
    assert "coordinator_lost" in reannounce
    reset = source.split("function EarlyPrep:OnSessionReset", 1)[1]
    reset = reset.split("\nfunction ", 1)[0]
    assert "_evaluating = false" in reset
    assert "_refreshing = false" in reset
    assert "IsRequesterInGroup" in source
    assert "deferredPrepNotices" in source
    assert "function EarlyPrep.RemoteCoversLocal" in source
    assert "RetryOutboundNotice" in source
    roster = raid_check.split('elseif event == "GROUP_ROSTER_UPDATE" then', 1)[1]
    roster = roster.split("\n\tend)", 1)[0]
    assert roster.index('RC.CallEarlyPrep("Notify", "roster")') < roster.index("self:_ProcessInspectQueue()")
    assert roster.index('RC.CallEarlyPrep("Notify", "roster")') < roster.index("self:_RunBackgroundInspectPass()")
    assert "deferredPrepNotices" in public_api
    assert "function RC.CallEarlyPrep" in raid_check
    assert "function RC.InspectFallbackEntry" in raid_check
    tick = raid_check.split("local function BackgroundInspectTick()", 1)[1]
    tick = tick.split("\n\tend", 1)[0]
    assert "pcall" in tick
    assert tick.index('RC.CallEarlyPrep("OnBackgroundPass")') < tick.index("C_Timer.After")
    inspect_ready_fn = raid_check.split("function RC:_HandleInspectReady", 1)[1]
    inspect_ready_fn = inspect_ready_fn.split("\nfunction RC:", 1)[0]
    assert "RC.InspectFallbackEntry(entry)" in inspect_ready_fn
    assert "RC.InspectUnresolvedEntry(entry)" in inspect_ready_fn
    assert "entry and entry.slotsByInventory" not in inspect_ready_fn
    assert "entry and entry.overallEquippedItemLevel" not in inspect_ready_fn
    assert "Every tracked blank must be noted" in inspect_ready_fn
    assert "INDEPENDENT_BLANK_CONFIRMATIONS" in inspect_ready_fn
    assert "SenderIsCoordinator" in source
    assert "OUTBOUND_BACKOFF_HEARTBEATS" in source
    assert "MAX_OUTBOUND_BURST" in source
    assert "MAX_OUTBOUND_RETRIES" not in source
    stamp_fn = raid_check.split("function RC:GetPreparationObservationStamp", 1)[1]
    stamp_fn = stamp_fn.split("\nfunction RC:", 1)[0]
    assert "GetItemDataGeneration()" in stamp_fn
    assert "GetLocalEquipmentGeneration()" in stamp_fn
    assert "GetTroubleshootingVersion()" not in stamp_fn
    assert 'RC.CallEarlyPrep("InvalidateObservationSkips"' in raid_check
    assert "_InvalidateLocalTroubleshootingSnapshot()" in raid_check.split(
        "function RC:_ApplyTooltipDataRefresh", 1
    )[1].split("\nfunction ", 1)[0]
    assert "_BumpItemDataGeneration()" in raid_check
    assert "localEquipmentGeneration" in raid_check
    assert "function EarlyPrep:RestoreOutboundPending" in source
    assert "function EarlyPrep:InvalidateObservationSkips" in source
    assert "function EarlyPrep:BeginMissingWhisper" in source
    assert "CLAIM_FAILSAFE_SECONDS" in source
    assert "ReleaseClaimsForWarned" in source
    assert "IsEffectiveAdmin" in source.split("function EarlyPrep:CompleteClaimedWhisper", 1)[1].split(
        "\nfunction ", 1
    )[0]
    assert "PROTO_CURRENT = 9" in (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelper" / "SyncProtocol.lua"
    ).read_text(encoding="utf-8")
    assert "PROTO_VERSION = 9" in (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "01_Constants.lua"
    ).read_text(encoding="utf-8")
    constants = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "01_Constants.lua"
    ).read_text(encoding="utf-8")
    assert "PREP_WARN_CLAIM_REQ" in constants
    assert "PREP_WARN_CLAIM_RELEASE" in constants
    assert "PREP_WARN_CLAIM_GRANT" in constants
    routing = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "13_Routing.lua"
    ).read_text(encoding="utf-8")
    assert "HandlePrepWarnClaimRequest" in routing
    assert "HandlePrepWarnClaimAck" in routing
    assert "HandlePrepWarnClaimRelease" in routing
    assert "HandlePrepWarnClaimGrant" in routing
    assert "function EarlyPrep:AbandonWarningClaim" in source
    assert "function EarlyPrep:AdoptRemoteClaims" in source
    assert "function EarlyPrep:ClaimsSnapshot" in source
    assert "function EarlyPrep:MergeRemoteClaims" in source
    assert "function EarlyPrep:_FinalizeGrantedClaim" in source
    assert "expiresAtWall" in source
    assert "function EarlyPrep:_WallNow" in source
    assert 'RC.CallEarlyPrep("Notify", "world")' in raid_check
    assert "reannounceExhausted" in raid_check
    public_api = (
        REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelperSync" / "18_PublicAPI.lua"
    ).read_text(encoding="utf-8")
    takeover = public_api.split("function Sync:TakeoverSession", 1)[1].split("\nfunction ", 1)[0]
    assert takeover.index("self.state.coordEpoch = newEpoch") < takeover.index('earlyPrep:Notify("takeover")')


def test_parent_toc_loads_raid_equipment_modules():
    parent = PARENT_TOC.read_text(encoding="utf-8")
    assert "modules/RaidEquipment/Policy.lua" in parent
    assert "modules/RaidEquipment/CheckRun.lua" in parent
    assert parent.index("modules/RaidEquipment/Policy.lua") < parent.index("modules/RaidCheck.lua")
    assert parent.index("modules/RaidEquipment/CheckRun.lua") < parent.index("modules/RaidCheck.lua")
    assert "modules/UI/Settings/Pages/RaidEquipment.lua" in parent


def test_raid_check_does_not_consume_persisted_equipment_snapshots():
    raid_check = (REPO_ROOT / "SpectrumFederation" / "modules" / "RaidCheck.lua").read_text(
        encoding="utf-8"
    )
    profiles = (REPO_ROOT / "SpectrumFederation" / "modules" / "LootHelper" / "Profiles.lua").read_text(
        encoding="utf-8"
    )
    policy = POLICY.read_text(encoding="utf-8")
    check_run = CHECK_RUN.read_text(encoding="utf-8")

    persist = raid_check.split("local function PersistProfileEquipmentSnapshot", 1)[1]
    persist = persist.split("local function GetProfileEquipmentSnapshot", 1)[0]
    assert "return false" in persist
    assert "_raidCheckEquipmentSnapshots" not in persist
    assert "SetRaidCheckEquipmentSnapshot" not in persist

    assert "function LootProfile:SetRaidCheckEquipmentSnapshot(memberId, snapshot)" in profiles
    assert "self._raidCheckEquipmentSnapshots[memberId] = snapshotCopy" in profiles

    assert "GetRaidCheckEquipmentSnapshot" not in policy
    assert "GetRaidCheckEquipmentSnapshot" not in check_run
    assert "_raidCheckEquipmentSnapshots" not in policy
    assert "_raidCheckEquipmentSnapshots" not in check_run
    assert "local frozenLastGood = ReevaluateFrozenRunPolicies(run, state.lastGood)" in raid_check
    assert "CheckRun.ClassifyRun(run, now, frozenLastGood)" in raid_check
    assert "sessionId = GetActiveLootHelperSessionId()" in raid_check
    assert "sessionId = good.sessionId" in raid_check
    assert "function CheckRun.SameSessionLastGood(good, expectedSessionId)" in check_run
    assert "CheckRun.UsableSameSessionLastGood" in check_run
    assert "CheckRun.ClassifyPlayer(player, now, lastGoodById[id], expectedSessionId)" in check_run
    assert "GetProfileEquipmentSnapshot(" not in raid_check.split(
        "function RC:_SettleAdhocRun", 1
    )[1]
    assert "GetRaidCheckEquipmentSnapshot" not in raid_check.split(
        "function RC:_SettleAdhocRun", 1
    )[1]


def test_roster_readiness_reuse_and_member_lookup_production_lua():
    result = subprocess.run(
        [_lua51(), str(READINESS_CACHE_TESTS)],
        cwd=REPO_ROOT,
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        pytest.fail(
            "lua5.1 roster readiness cache tests failed\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
    assert "0 failed" in result.stdout
