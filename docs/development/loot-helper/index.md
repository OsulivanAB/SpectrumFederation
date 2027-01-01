# Loot Helper Internals

Loot Helper is split into domain models, synchronization, UI, and Raid Check. This page documents the contracts between them rather than every method.

## Domain model

### LootProfile

`modules/LootHelper/Profiles.lua` owns profile identity, metadata, members, admins, logs, per-author counters, Raid Check consequence configuration, inert legacy equipment snapshots, serialization, and mutation permissions.

Profile IDs are stable across renames. The creator becomes author, owner, first admin, and first member. Admin and member identifiers are normalized `Name-Realm` strings.

Use the highest-level Store or domain method available for mutations so validation, logging, and refresh behavior stay together. Low-level profile mutators are not uniformly permission-guarded and some do not create logs; callers must enforce authorization and choose the log-producing path. Directly changing private fields bypasses all of those contracts.

`SF.LootHelperImpersonation` is the runtime-only Preview as Non-Admin overlay. Keep `IsCurrentUserAdmin` / `IsCurrentUserOwner` canonical. Local UI and mutators that a player can trigger should use effective local admin/owner. Do not persist impersonation, do not put it in snapshots or sync payloads, and do not let it change sender authorization, `CanSelfCoordinate`, takeover, heartbeat, restore, or inbound validation.

### Member

`modules/LootHelper/Members.lua` is the derived representation of one member. It exposes identity/class data, point balance, admin role, equipment-category state, and Raid Check whisper timestamps.

Getters read cached projected values only. They must not scan logs or resolve a globally active profile. Mutators require an explicit owning `LootProfile` and fail closed when it is missing.

Point and equipment methods append logs through that owning profile. Point changes support fractional amounts; the current roster UI uses `0.5` for manual adjustments and Raid Check permits `0`, `0.5`, or `1`.

Member caches are written by identity projection on the profile. Do not treat the saved object fields as independently authoritative.

### LootLog

`modules/LootHelper/LootLogs.lua` defines append-only events:

- `PROFILE_CREATION`
- `POINT_CHANGE`
- `ARMOR_CHANGE`
- `ROLE_CHANGE`
- `POINT_NAME_CHANGE`
- `PROFILE_NAME_CHANGE`
- `SAFEMODE_CHANGE`
- `SAFEMODE_ON_COMBAT_CHANGE`
- `ADMIN_ADDED`
- `ADMIN_REMOVED`
- `MAIN_SWAP` (legacy lineage only)
- `CHARACTER_LINK`
- `CHARACTER_UNLINK`
- `SPEC_CHANGE`
- `BIS_OUTCOME`
- `BIS_OVERRIDE`
- `MANUAL_AWARD`
- `MANUAL_AWARD_REVERSE`
- `RAID_CHECK_PRESENCE`

Each ID is `author:counter`, where the counter is allocated per profile and author. Serialization uses versioned CBOR encoded as Base64. Validation lives in `LootLogValidators.lua`.

When adding an event:

1. add its constant and data template;
2. add validation;
3. include deterministic replay behavior where it affects member/profile state;
4. include it in snapshot/log serialization;
5. add readable Loot Logs UI formatting;
6. verify sync deduplication and counter behavior.

### Linked character identities

`modules/LootHelper/Identity.lua` reconstructs profile-scoped linked identities from append-only history. Characters remain distinct members. There is no Main/Primary, no synthetic roster collapse, and no live Main Swap rewrite.

`CHARACTER_LINK` stores `memberA`, `memberB`, `adminMembersAtLink` (canonical admins in either pre-link component at that event), and `preOpAuthorMax` (the writer's observed per-author heads before this event allocated a counter). Admin evidence applies only at that LINK, is never recomputed, and is ignored when an id is outside the two components being joined. `preOpAuthorMax` is live catch-up evidence and Replay's causal predecessor set: reconstruction will not authorize an event against a prefix that excludes writer-observed predecessors merely because of a timestamp/author tie-break. `CHARACTER_UNLINK` splits one character. Historical `MAIN_SWAP` unions lineage only and does not grant admin.

Identity-wide points and Attendance are sums of retained character logs. Attendance Replay and live in-order fan-out both keep the raw identity total; displayed Attendance clamps to `>= 0`. Unmarked `ARMOR_CHANGE` stays character-local forever; new shared corrections use `scope = "identity"` and `identityMembers`. Identity-scoped `ARMOR_CHANGE` snapshots `preOpAuthorMax` through `LootLog.new` so Replay keeps writer-observed equipment order across same-timestamp authors. Identity-scoped corrections target the identity that existed at write time: Replay applies them only when those `identityMembers` were actually unified in the causal prefix, so a correction written from an incomplete relationship view cannot become active merely because those characters later link. Outsiders joining or leaving do not invalidate a correction while every original `identityMembers` character stays together. Separating any original scope member permanently expires that correction; later relinking the same characters does not resurrect it. A later correction recorded on a newly expanded current identity supersedes earlier overlapping subset-scope state for that slot or ring/trinket family. A later same-slot `USED` does not discard an earlier equal/superset `AVAILABLE`; re-using the displayed opportunity after a clear must not pack historical locals as phantom overflow. Disjoint pre-merge identities still both contribute when they later join: an older subset `AVAILABLE` does not erase another identity's scoped `USED`. A later current-identity correction on a different slot or ring/trinket opportunity does not discard those independent same-slot contributions. Equipment chronology follows `Identity.OrderLogs` causal rank (`preOpAuthorMax`, per-author counters, `sourceLogId`, `sourceLogIds`, `targetAssignmentId`), not the raw `CompareLogs` tie-break. An identity `AVAILABLE` suppresses contributions from that recorded scope only, including that scope's packed overflow for ordinary slots. Singleton identities keep original local Ring1/Ring2 and Trinket1/Trinket2. Linked identities pack currently-active local ring and trinket usages chronologically onto projected Slot 1, then Slot 2, then overflow. When previously independent scoped ring or trinket usages merge, displayed uses pack into opportunity 1 then 2 before overflow instead of preserving source slot indices. Manual identity-scoped clicks still target the displayed projected slot. Item-aware BiS reconstruction lives in `modules/LootHelper/Bis.lua`. It is a derived projection from `SPEC_CHANGE`, `RC_LOOT_COUNCIL`, `BIS_OUTCOME`, `BIS_OVERRIDE`, `MANUAL_AWARD`, and `MANUAL_AWARD_REVERSE`. Frozen `BIS_OUTCOME OVERFLOW` never backfills. Automatic `ASSIGNED` outcomes replay frozen award-time classification (`equipLoc`, item class/subclass, family, slots) rather than current `SpecWeapons` tables. Gear Override is the admin correction UI. Local `BIS_OVERRIDE` ASSIGN/REPLACE mutators check the same occupancy Replay will use (projected BiS cells plus `#278` `GetIdentityArmor`) and do not append a knowingly ineffective correction; REPLACE does not treat `#278` consumption as vacated just because the target assignment currently overlays it. `LootLog.ValidateTable` applies the existing semantic validators to known protocol-3 item-aware types (`SPEC_CHANGE`, `BIS_OUTCOME`, `BIS_OVERRIDE`, `MANUAL_AWARD`, `MANUAL_AWARD_REVERSE`) at the import boundary; unknown future event types stay forward-compatible.

`LootProfile` owns a cached identity projection. Rebuild it when identity-affecting history changes. Profile helpers such as `GetIdentityMembers`, `AreSameIdentity`, `GetIdentityPoints`, `GetIdentityAttendance`, and `GetIdentityArmor` read that cache. Live point and Attendance writes may fan out across the current identity instead of replaying all logs. Full replay remains the convergence path for relationship changes, migration, import, and sync rebuild. Automatic BiS combat assignment keeps class proficiency, spec combat-weapon subclass, and slot occupancy flags distinct. Frozen `BIS_OUTCOME ASSIGNED` rows must stay source-bound to the immutable RC item (`itemString` and `equipLoc` when present) without consulting later `GetItemInfoInstant` or `SpecWeapons` tables. During an active session, automatic `BIS_OUTCOME` writes are coordinator-authoritative, wait for admin-convergence log repairs on start and takeover, and stop once a source-consistent outcome exists for that `awardKey`. Live `BIS_OUTCOME` `NEW_LOG` traffic from anyone except the coordinator is ignored. If that ignored row sits above the local counter prefix, the missing earlier counters are still requested. Repair `AUTH_LOGS` drops a current-session non-coordinator `BIS_OUTCOME` (timestamp at or after `coordEpoch`) and remembers the counter, id, and fingerprint so gap repair and exact-window proof can finish even when other rows in that window were kept; earlier rows and direct snapshot import stay stored. That memory is not advertised. Bulk import still retains historical duplicates. Loot Logs shows the replay `outcomeWinner` under the RC Loot Council category and omits `NOT_BIS`. The displayed author is the source RC awarder when that award resolves; the stored outcome author stays the Spectrum writer. RCLC history with `responseID == "BONUS_ROLL"` is a separate external `BONUS_ROLL` event and does not create `RC_LOOT_COUNCIL` or an automatic BiS row. A legacy `RC_LOOT_COUNCIL` row with that `responseId`, and any `BIS_OUTCOME` sourced from it, is ignored by replay so it does not consume a slot. Gear Override legacy association uses the projected `displayedSlot` when it exists. Live RC integration edits do not push a full `PROFILE_SNAPSHOT`. An ordinary admin proposes `RC_CONFIG_REQ` (RC integration fields only) to the coordinator; the coordinator serializes a monotonic session `seq`, stamps accepted `(rcConfigEpoch, seq)`, and RAID-broadcasts `RC_CONFIG_SET`. Live SET keeps `coordEpoch` as the live session epoch so control admission still works; catch-up replay restates the stored accepted generation instead of rewriting it as `(liveCoordEpoch, seq)`. Peers apply a SET when that accepted generation is newer, or when they must converge an unpublished/dirty equal generation. A non-coordinator edit remains a proposal until that SET; award-time recording, BiS qualification, advertised descriptors, and helper snapshots use accepted configuration only. Unaccepted in-session proposals are discarded when that session ends and do not become `_rcConfigDirty` drafts. Out-of-session edits on an already-accepted generation stay unpublished so they cannot impersonate that generation; the next starter's accepted blob is canonical unless that starter minted their own unpublished edit. Full snapshots stay coordinator/helper-trusted (`NEED_PROFILE` / `PROFILE_SNAPSHOT`) and still carry `rcLootCouncilIntegration`, `rcConfigSeq`, and `rcConfigEpoch` for joiners.

Admin missing-grant reconciliation is coordinator-only, outside silent rebuild, and writes `ADMIN_ADDED` history that records `sourceLogId` of the LINK that implied the grant. Manual Add Admin grants have no `sourceLogId` and are independent of relationships. Replay applies a sourced grant only while that LINK was effective; a skipped/invalid LINK records rejected sourced-grant provenance so a later `adminMembersAtLink` cannot treat that member as legacy/unlogged admin evidence. Unlink does not revoke a previously valid sourced grant. Live `NEW_LOG` rebuilds do not persist unsourced implied grants. Writer-side `LinkCharacters` eager-grants with `sourceLogId`. AUTH_LOGS / snapshot / session-start rebuilds still reconcile sourced grants after advertised history is present. Legacy canonical admins that exist only in profile/snapshot `_adminUsers` (no `ADMIN_ADDED` / `ROLE_CHANGE` grant log) are frozen once as `_legacyCanonicalAdmins` so Replay can authorize their later LINKs without letting a genuinely later `ADMIN_ADDED` authorize older events. Live LINK canonical-admin implication crosses only the pre-link boundary: members joining from a non-admin side receive implied admin, and a later LINK must not blanket-grant a MAIN_SWAP-restored non-admin already on the admin side. Overflow warnings compare per-slot/family conflict counts and fire once when a live LINK increases any count. Effective owner follows the canonical owner's current identity for LINK/UNLINK and loot-mode authorization. `IsCurrentUserOwner` remains canonical. Local `CHARACTER_LINK` / `CHARACTER_UNLINK` creation still requires canonical admin, plus effective owner when the operation touches the owner's identity. Remote live relationship `NEW_LOG` requires the network sender to be the log `_author`; bulk/snapshot/`AUTH_LOGS` repair may relay history authored by other characters. `Identity.Replay` then applies or skips the stored event from the causal prefix so live receipt, bulk repair, and reload converge. Deferred live relationship work is scoped to the session that queued it and is discarded on EndSession, group leave, new session, and persisted-session restore. Same-session coordinator failover may flush that pending work. Historical awards that still name a character missing from the roster (for example RC Loot Council rows after a Main Swap whose `MAIN_SWAP` log never wrote) restore that character as an unlinked shell and note it once in the debug log (never in chat); they do not invent a target relationship.

Fingerprint repair may normalize a sequential log only when a batch/import/snapshot/`AUTH_LOGS` caller opts in. MAIN_SWAP lineage plus ancestor substitution proves the known rewrite bug. When that lineage is missing, an unrostered historical source candidate (for example an RC recipient) may prove the same stale-fingerprint rewrite by reproducing the stored fingerprint from the rewritten payload; the fingerprint is then recomputed for current content and no LINK is invented. Incoming single `NEW_LOG` validation stays strict. Unrelated mismatches and ambiguous candidates are rejected.

### Derived state and background work

Stored log rows are facts. Every writer stores its row before it returns.
Totals, attendance, gear state and BiS assignments are derived from those rows.

- A row that can be applied exactly is fanned out to the current view at once.
  Every stored row is judged, whatever its type, because any row can change the
  causal order of the others. The view records what it counted (`frontier`, saved
  with it, beside `_causalDependents`). A row that something counted depends on
  cannot be applied exactly, and neither can anything order-sensitive after it
  until a replay. Sums and award pool entries still go on at once. A saved view
  without that record is recalculated once when it is loaded.
- Anything else marks the view as updating (`_derivedStale`, saved with the
  profile). `Derivation.lua` replays a copy of the history in a background job
  and publishes the whole result in one step, then applies rows written
  meanwhile. Login finishes a recalculation that a reload interrupted.
- While updating, the last published totals stay visible. No automatic BiS
  outcome is decided, and gear overrides and manual slot toggles are refused.
  Admin, relationship and role rows apply at once, so a revocation takes effect
  before the replay does. A rebuild ends with the canonical admin replay, so a
  grant tied to a link that does not apply stays off.
- Automatic BiS outcomes follow history order. A new award waits behind a pending
  or running backfill, the backfill pauses while the view is updating, and it
  never moves past an award it could not decide.
- `JobLane.lua` runs jobs about 2 ms per frame (1 ms in combat). A job pauses
  only at `Step` points. Use `Jobs.Atomic` around changes other code can see.
  Never pause inside `pcall`, a sort comparator or a secure hook; Lua 5.1 cannot
  resume there.
- Large catch-up batches merge admin and relationship rows first, then the rest
  in steps of 100 rows, each a complete merge. A sender who loses authority stops
  the remaining steps, and a snapshot header is then not applied. One snapshot of
  a profile merges at a time. Until the last step the view counts as updating
  (`Derivation.IsUpdating`), though no replay is owed.
- A profile received for the first time is built apart and stored whole. Live
  rows are held, and RC awards and bonus rolls seen meanwhile are saved in
  `heldCaptures`. Once it is stored, the held rows are applied, a few per frame.
  Rows arriving during that join the back of the queue, so they are applied in
  arrival order. Until it is empty the profile counts as updating, and the
  coordinator's grants implied by links wait. Then the join status is sent.
- The queue is only in memory. A session that ends, or a `/reload`, leaves the
  numbered rows not yet applied to catch-up, which compares numbered rows only.
  Received RC awards and bonus rolls (counter 0) are therefore also saved in
  `heldCaptures` until history holds them.
- The same holds with no queue to join: while the session profile is not stored
  (after Reset All, or before its snapshot arrives) received awards and bonus
  rolls are saved, as this client's own captures are. Reset All or deleting the
  profile clears what was saved until then, not what arrives afterwards.
- While the session holds, the ordinary checks have the last word on a queued
  row, and its saved copy is done with.
- Everything else saved waits until this client's data is current
  (`ReplayHeldWhenCurrent`). A member checks after a session heartbeat shows
  nothing missing against what the coordinator advertised. The coordinator
  checks on its heartbeat tick and when a BiS backfill is due, and must pass
  `IsIdentityAdminReconcileReady`, which gates its other history-dependent
  decisions. Either way nothing may be importing or merging, no log request or
  repair may be open, the view must be current and, for a member, the recording
  settings advertised for this profile up to date. A login, a reload or a data
  change records nothing, and neither does anything while there is no session.
  So an award can appear a heartbeat or more after it was saved, or only at the
  next session.
- The same session, coordinator, open-work and settings conditions are checked
  again before each record, since frames pass between them. A view that is only
  recalculating does not pause a pass: recording a row often causes that.
- The coordinator holds its BiS backfill, and so the decision on new awards,
  until each saved record has been tried once in the session, so that outcomes
  follow history order. Records saved on other clients are not known to the
  coordinator, so a newer award can still be decided before them.
- A missing row that cannot be supplied does not stop automatic BiS for the
  session. Decisions stop waiting for it once every peer asked has failed to
  send it, or twice there was nobody to ask (13 to 19 seconds in the test
  fixtures; longer with more peers to try). This covers the counter ranges that
  were asked for: a row found missing later, outside them, gets the same
  attempts first. The rows are still requested, and the saved records keep waiting for complete history.
  New awards are decided without them, and those decisions stand. A recovered
  older award for the same slot is then decided after the newer one (overflow),
  the reverse of what complete history would give. A new coordinator
  term asks again first. Decisions still wait for the first attempts, admin
  convergence and imports.
- A queued repair whose rows arrive another way is dropped on the next repair
  tick, by the rule that completes a request (a checksum or exact-author repair
  needs its advertised proof). The check runs on the job lane, and only after
  history changes or the repair gains evidence. If either happens while it is
  paused, that reading is not used and the next tick checks again.
- An ignored BiS outcome from an older peer counts for that peer's advertised
  history but not for the coordinator's, which does not include it. Either form
  of an advertised window is accepted as present.
- A saved record is then judged by the data as it stands: a received row is
  added only if its sender is still an admin, and this client's own capture only
  if it is still permitted. A crash, or a client that closes without writing
  SavedVariables, can still lose saved records.
- An award handled during a session gets an automatic BiS outcome only from an
  active session coordinator, silently when it was saved. If the session ends
  before the view is ready for the decision, the next coordinator of the profile
  decides.
- A held capture is removed only once history holds it, or it can never be
  recorded (filtered by the profile's settings, or invalid). Without the admin
  grant or roster member it needs, it stays saved and is tried again on a later
  heartbeat. A capture recorded late is numbered after rows written in the
  meantime.
- There is no cap or expiry on held captures. Retries are bounded work, 25 per job
  turn, but storage is not bounded: captures that are never recordable stay. The
  debug log says when a profile's saved captures pass 100, 200, 400 and so on.
- Recording a held capture says nothing in chat, also when its BiS outcome is
  written later (after a merge or recalculation, or behind a backfill). BiS
  notices for late captures are debug lines at the 1st, 2nd, 4th and so on. A
  failed broadcast goes to the debug log.
- Saved captures belong to their profile. They are discarded when its deletion
  completes (a deferred deletion only then), not because the profile is not
  stored yet.
- A live row is held only if it is a valid row from the session's coordinator or
  a helper, or from an admin of the incoming profile (including one granted by an
  earlier held row), or, once the profile is stored, from one of its admins.
  Only the row is kept, and it passes the ordinary checks again when applied.
  Rows still waiting are capped at 2,000. Catch-up requests whatever numbered
  row is not held; an award past the cap is still saved.

Background work is only as good as what it was computed from:

- A new row is applied on top of a pending result. A replaced row (an integrity
  repair) cannot be, so a running recalculation or award scan is discarded and
  repeated, and a pending backfill checks the awards of that row again.
- Reset All cancels imports still being built; they are not stored.
- A first import is stored only if the snapshot would still be accepted when the
  build ends: same session, sender in the group and still a trusted route,
  request still pending.
- A new row does not restart a queued or running recalculation: the job copies it
  or applies it to its own result. A replaced row, or a changed header, does.
- Gear edits and other order-sensitive rows are applied directly only when they
  also sort after every stored row and name a character already on the roster.
  Otherwise replay decides order and membership.
- RC awards and bonus rolls seen while a live session's profile is not stored (before it first arrives, or after Reset All or deletion) are saved and recorded once it is. Reset All and deletion clear only what was saved by then.

The sync summaries, the scan for undecided awards and the Loot Logs list of a
large history are built the same way. Until its integrity windows are ready a
client sends none, and peers treat that as no window information. A summary pass
overtaken by a history change publishes nothing. A BiS outcome that reaches
history while the award scan runs counts for that scan, so the award is not
decided twice.

## Persistence and restoration

`modules/LootHelper/LootHelper.lua` initializes `SpectrumFederationDB.lootHelper`, fills local defaults, restores model metatables, and reconnects active-profile references.

Profiles are keyed by stable ID and `activeProfileId` stores the local selection. Snapshot import/export on `LootProfile` is the boundary used by sync; it validates metadata, logs, Raid Check config, and equipment snapshots before applying data.

## Raid Consumables

Configure needed raid materials, help members deposit them into the configured Guild Bank tab, and record successful contributions. The Settings UI for that work is **Raid Supplies → Configuration** and **Raid Supplies → Logs**. The legacy Loot Helper Consumables and Consumable Logs pages are not part of the addon. Profile-scoped `SF.Consumables` storage, writer gates, sync, reminders, and the deposit assistant remain.

`modules/LootHelper/Consumables.lua` owns profile configuration, the append-only ledger, and contribution projections. State lives on the profile as `_consumables` (guild, bank tab, `requestedItems` with per-item `goal`, generation/configSeq) plus `_consumableEvents` / archive. Raw per-actor contribution totals and raw per-item donated totals are derived together from current-generation `CONSUMABLE_DONATION` events. They are not saved as separate counters. Goal progress uses the raw per-item totals (never identity-aware member totals). Goal `0` means No Goal / unlimited donations and is excluded from overall progress; positive goals use `floor(100 × donated / goal)` per item and capped overall `floor(100 × Σ min(donated, goal) / Σ goal)`.

New accounting uses `CONSUMABLE_DONATION` (Guild Bank deposits only, `source=guildbank`) and `CONSUMABLE_CONFIG_RESET`. The depositor client is the authoritative writer for a successful observed deposit. Replay is idempotent by event id. Snapshot import merges `snapshot.consumables` from `ImportSnapshot`. Clearing configuration advances the generation, archives the previous generation including the reset, and preserves historical logs. Copying configuration creates a new profile with guild, tab, and requested items (including goals) only — no donation history. Legacy requested rows without `goal` migrate to `0`; explicit malformed goals on sync/config input are rejected.

Development-era Crafter assignments migrate once into `requestedItems` on `Ensure`. Obsolete crafters, assignments, item epochs, custody/receipt events, and pending trade freezes are discarded from live configuration. Legacy event types may remain archived but are not shown in user-facing logs and are rejected from remote writers.

`ConsumablesRouting.lua` and `ConsumablesWorkflow.lua` are pure helpers for Guild Bank access, reminder visibility, deposit quantity clamping, and deposit verification. `ConsumablesSync.lua` authorizes remote config ops (`add_item`, `remove_item`, `set_goal`, `set_guild`, `set_bank_tab`, `clear`) and donation/reset events. `modules/LootHelperSync/19_Consumables.lua` carries `CONSUMABLES_OP`, `CONSUMABLES_CONFIG`, and `CONSUMABLES_EVENT` on the existing bulk channel. Older `CONSUMABLES_TRADE_FREEZE` messages are ignored. Goal-bearing requested-item configuration and manual-adjustment ledger events require the current Loot Helper sync protocol (see Sync protocol below). Snapshots gain an optional `consumables` field; the snapshot version stays 1.

`ConsumablesRuntime.lua` listens for bag, group, and guild bank events. It does not scan bags from a frame update and does not run a trade-range ticker. The reminder is local (`lootHelper.showRaidSupplyReminders`). The banner shows carried requested supplies with a compact secure Mobile Banking icon; known Mobile Banking on cooldown keeps the reminder visible without counting as a usable deposit path. Clicking that banner icon records a short-lived navigation intent so the resulting Guild Bank open selects the configured tab once. Manual Guild Bank visits are not forced onto that tab. The deposit assistant remains available through the existing Guild Bank open flow and shows requested carried items with editable quantities and Deposit actions only. Deposits enforce the configured guild and tab, merge into partial stacks, place across multiple slots, and credit only observed successful quantity. Mobile Banking uses spell id 83958, detected via `C_SpellBook.IsSpellKnown` (not spellbook UI presence), with secure buttons on UIParent holders positioned from screen coordinates out of combat for both the Loot Helper reminder banner and the review window. Profile deletion waits for an in-flight deposit to finish, then completes.

## UI flow

`UI/LootHelper/Controller.lua` is the authority for roster-window visibility. It combines automatic eligibility (`lootHelper.enabled`, active profile, raid / `showWindowOutsideRaid`) with a runtime-only manual-hidden override. `ShowWindow` / `HideWindow` / `ToggleWindow` / `IsWindowShown` are the public visibility API. Closing the window (title-bar X or Settings **Loot Window**) sets that override and hides `EquipmentWindow`; it does not disable Loot Helper or stop sessions, sync, or heartbeat. `EvaluateVisibility` must not reopen a manually hidden window. `/sf loot` and Settings **Show Loot Window** call `ShowWindow`, which clears the override and then reapplies eligibility. The override is not persisted; `/reload` returns to automatic visibility. Minimize/expanded state is independent of close.

`UI/LootHelper/Window.lua` owns the roster window frame. The title bar includes Close, Minimize/Restore, Settings, and Start/Stop Session. Minimize and restore re-anchor the frame to its current top-left so height changes expand downward from the title bar instead of growing around a CENTER point.

`RosterModel.lua` merges:

- members from the active profile;
- live group membership and unit tokens;
- class/spec display data;
- current user's admin permission;
- the **Show Members not in raid** preference.

`RosterView.lua` renders a column roster (name, optional points, BiS used/possible, readiness, details) and delegates add-member and equipment actions to model/domain methods. Attendance and preparedness glance columns are temporarily unrequested so they reserve no width; row models still project those percentages from Raid Check history. Manual Attendance-point and loot-point adjustments live on **Loot Helper → Character**, not on roster arrows. The Points column uses the configured point name and is hidden in Reward Pot mode. `EquipmentWindow.lua` renders the profile's loot-category state and optionally overlays current Raid Check issues. The glance list refreshes from `DATA_CHANGED` and in-process troubleshooting listeners while the window is shown; it does not enable background inspect.

Feature updates should fire or reuse `LootHelperEvents` so views refresh without polling.

## Sync protocol

`modules/LootHelperSync/` is intentionally ordered by numeric filename. Its major stages are:

1. namespace, constants, state, metrics, safe mode, and scheduling;
2. peer tracking, validation, and requests;
3. admin convergence, handshake, and heartbeat;
4. live updates and message routing;
5. control/bulk handlers and profile integration;
6. debug commands and public API.

Control messages use the small `SF_LH` traffic class; snapshots and log batches use `SF_LHB`. `modules/LootHelper/Comm.lua` is the current AceComm/ChatThrottleLib transport adapter.

The current protocol version is **9**. Clients on protocol 8 and older cannot safely round-trip Raid Consumables manual-adjustment ledger events; mixed protocol interpretation of the same session is unsafe. `PROTO_MIN`, `PROTO_MAX`, `PROTO_CURRENT`, and `Sync.PROTO_VERSION` must stay aligned. Unsupported-protocol and incoming `PROTO_NACK` incompatibility information is recorded through `SF.Debug` only (not normal WoW chat), once per peer and incompatibility signature until reload; repeats stay suppressed in debug logs.

### Session lifecycle

The starting profile admin becomes coordinator. `StartSession` is a user-facing entry point: it denies Preview as Non-Admin before `CanSelfCoordinate`. `CanSelfCoordinate`, takeover, restore, heartbeat/election, admin convergence, sender authorization, and inbound protocol logic stay canonical. `EndSession` remains available for internal/automatic cleanup; slash `/sf loot session end` and the play-button Stop confirmation re-check effective local admin so a stale dialog cannot end a session after impersonation starts.

Admins exchange per-author log summaries. The coordinator requests missing ranges before selecting helpers and announcing the session. Members respond with `HAVE_PROFILE`, `NEED_PROFILE`, or `NEED_LOGS`; helpers are preferred for bulk responses with coordinator fallback. Ordinary logical catch-up (`owner-Garona:6` vs `Owner-Garona:7` requests `7-7`) still uses SameAuthor serving and logical contig satisfaction, so either historical spelling can supply the next counter. Exact immutable raw-author completeness is a separate request intent (`exactAuthor`): when local already has `Owner-Garona:1` and remote also has `owner-Garona:1`, the repair must obtain that exact `_author` row. Exact ranges prefer a provider whose raw `authorMax` / window advertised the spelling (heartbeat coordinator or an ADMIN_STATUS that claims the exact key); a helper that only has the sibling alias must not serve, validate, or satisfy the request. `HandleLogRequest`, `HandleNeedLogs`, and `HandleAuthLogs` keep SameAuthor matching for logical repair. Overlapping immutable alias counters (`Owner-Garona:1` and `owner-Garona:1`) stay distinct IDs. New writes still share one logical SameAuthor counter stream, but completeness and integrity repair are per raw historical spelling. When the local argument is a contig map, callers also pass `ComputeAuthorMax` so a present-but-behind raw spelling is not treated as complete just because SameAuthor contig was stamped to the logical head. Session `authorMax` on the wire is that same raw map: exact `_author` spelling to the highest retained counter for that spelling. Merging advertised state maxes the exact key only and never copies a higher counter onto a SameAuthor alias, so `owner-Garona:1..6` + `Owner-Garona:7` stays `owner-Garona=6` / `Owner-Garona=7` rather than fabricating `owner-Garona:7`. Logical SameAuthor maxima are derived with `CanonicalAuthorKey` / `CollapseAuthorCounterMap` / `LogicalContigForAuthor` when future-counter catch-up needs them. `BuildAdminStatus.hasGaps` uses that logical sequential presence, so alias continuation is not scored as gappy. `authorWindowSummary` stays protocol-2 per-raw-author windows with `count` / `checksum` / `maxCounter`. Integrity comparison uses logical SameAuthor contig so an unseen alias is not contig 0, compares partial/final windows at `maxCounter`, and treats a local window whose `maxCounter` is behind the remote filled frontier as a mismatch. Integrity mismatch ranges carry that advertised window `count` / `checksum` / `maxCounter` through the repair queue and AUTH_LOGS satisfaction. Exact completion recomputes local exact `_author` rows in each advertised window and requires that evidence to match, so a later retained row, empty payload, or helper subset cannot finish an earlier window. Sparse history such as `owner-Garona:1` plus `:3` completes when count/max/checksum match; `owner-Garona:2` is not required. A logical outstanding request does not cover exact missing, and exact missing does not cover exact integrity. A logical outstanding request for the same author text and counter range must not suppress an exact raw-author repair. `Identity.OrderLogs` keeps every immutable row at a logical counter; `preOpAuthorMax` and logical `N+1` depend on all retained rows at frontier `N`.

New logs are broadcast during the session. Receivers validate the session envelope, then strictly deserialize relationship `NEW_LOG` payloads (fingerprint required), require the sender to equal the relationship log author, and reject non-admin senders before pending/repair state. Remaining gaps trigger range requests rather than applying incomplete history blindly. Replay, not network arrival order, decides whether a stored relationship event is applied.

The coordinator heartbeat supports late joiners and takeover. Control messages include a monotonically increasing coordinator epoch so messages from an older coordinator cannot regain authority.

### Trust boundaries

Do not weaken:

- group-membership checks;
- sender/coordinator identity checks;
- profile-admin authorization;
- helper/coordinator restrictions for bulk data;
- session/profile ID matching;
- log validation and deduplication.

UI admin gating is not sufficient for network input.

### Safe mode

Local and session safe mode pause snapshots, log batches, and live-log transfer while preserving control traffic. Session safe-mode requests are validated and coordinated. The current settings keys for local and raid-wide safe mode are not bridged to these runtime APIs; treat that integration as incomplete.

When adding a new message type, update constants, routing, validation, handler registration, metrics/debug output, safe-mode policy, and retry/timeout behavior together.

## Raid Check integration

`modules/RaidEquipment/Policy.lua` owns current-Retail completeness and Prepared/Unprepared rules, including minimum item level and `ReadinessFromObservation` for the Loot Helper glance indicator. Policy receives the overall equipped item level on the observation and the profile requirement as an argument. It does not query unit APIs or average slot item levels. Local capture uses `C_PaperDollInfo.GetAverageItemLevel` (equipped return). Inspect capture uses `C_PaperDollInfo.GetInspectItemLevel`. An in-progress check evaluates the config frozen on `run.cfg`; live Raid Equipment and glance readiness use the current profile. Unknown item level stays incomplete rather than Unprepared, and only while the requirement is enabled. `modules/RaidEquipment/CheckRun.lua` owns frozen run identity, pause clocks, scaled inspect bounds, inspect-generation tokens, classification, session preflight, and the session-announce gate for consequences. `modules/RaidCheck.lua` owns the shared serial `NotifyInspect` queue, runtime last-good observations, the standalone audit snapshot, and Pre-Raid / Raid Check entry. `GetCachedEquipmentReadiness` reads cache/last-good/local-player data only and does not queue inspects. Consequence application is fail-closed on effective local admin: if Preview as Non-Admin becomes active during an in-flight run, awards, Reward Pot writes, logs, and admin whispers abort as a unit and the run is marked settled so it cannot replay.

Each settled Raid Check (`mode == "raid"`) is one presence opportunity, matching the existing point-award boundary: repeated UI runs create additional opportunities. Presence credit is independent of equipment preparedness. Preparedness credit is the present ∩ `CheckRun.CLASS.PREPARED` subset of the same opportunity and is stored on optional `preparedMembers`. Eligible players are the frozen profile roster at run start; present players are the frozen group. A player who was neither on the roster nor in the group is omitted from that opportunity and is not treated as absent. Players with no applicable opportunities display `—`. Older presence logs that omit `preparedMembers` display `—` for Prep. rather than inventing a 0% history. Do not derive either percentage from `POINT_CHANGE` or Reward Pot `ATTENDANCE_CHANGE` balances.

Acquisition, policy, and consequences are separate:

- Acquisition is local to the initiating client. There is no peer-assisted scan and no equipment addon-message protocol.
- A successful minimum item level edit publishes one control message. The session coordinator broadcasts `RAID_CHECK_ILVL_SET`. Any other authorized admin whispers `RAID_CHECK_ILVL_REQ`, and the coordinator broadcasts the accepted flag and threshold. Safe mode does not pause this control traffic. An in-progress check still uses the config frozen on `run.cfg`. An older `(coordEpoch, seq)` is ignored.
- Only complete trustworthy observations enter runtime last-good storage. `/reload` blanks them. Legacy `_raidCheckEquipmentSnapshots` remain inert: they are not written, not consumed, and not wiped.
- Combat and Blizzard Inspect are paused states. Paused time does not consume active acquisition bounds.
- Target membership is `profile membership ∩ current group` at run start. Roster updates only re-resolve frozen members.
- Local `StartSession()` may begin inspecting immediately. Session-backed consequences wait until the local CONTROL/ALERT `SES_START` send is accepted (`HasAnnouncedCurrentSession`). If that send is not accepted, the never-announced session is reset locally (no `SES_END`), Raid Check consequences apply once to the frozen profile with `skipBroadcast`, and the session is no longer treated as active.
- Mismatched sessions apply frozen-profile consequences locally (`skipBroadcast`) and do not send logs through an unrelated session.

The standalone **Raid Equipment** settings page consumes versioned troubleshooting snapshots through listener callbacks. Avoid rebuilding it from raw WoW APIs independently; use `GetTroubleshootingSnapshot` or `GetTroubleshootingSlotsForUnit`. The page does not require a Loot Helper profile or session. Auto Refresh remains `lootHelper.raidCheckAuditAutoRefresh`.

## Testing changes

For domain changes, test replay from logs and `/reload` metatable restoration. For sync changes, use multiple clients and cover missing-profile, missing-range, duplicate, late-join, coordinator loss, and safe-mode cases. For Raid Check, cover session preflight, announce vs consequence apply, frozen joiners/leavers, combat pause, range-only recent-good, Inspection Failed, and incomplete item data. Production-Lua policy and CheckRun coverage is `python -m pytest tests/test_raid_equipment.py`. Item-link parsing remains `python -m pytest tests/test_raid_check_item_links.py`. Settings navigation for the standalone Raid Equipment category is `python -m pytest tests/test_settings_navigation.py`. Minimize/expand anchoring and close/manual-hidden visibility for the roster window are covered by `python -m pytest tests/test_loot_helper_window.py`. Protocol mismatch chat-warning dedupe is `python -m pytest tests/test_sync_protocol.py`.
