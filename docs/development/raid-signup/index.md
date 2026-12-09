# Raid Signup

Raid Signup is a **guild-owned** season/tier roster planner under **Raid Tools**. It is independent of Loot Helper profiles and sessions. Issue contract: [#404](https://github.com/OsulivanAB/SpectrumFederation/issues/404).

Transport dependency: Guild Gossip ([#378](https://github.com/OsulivanAB/SpectrumFederation/issues/378)). Officer plan management uses the shared guild officer threshold ([#405](https://github.com/OsulivanAB/SpectrumFederation/issues/405)).

## Change contract

| Concern | Owner |
| --- | --- |
| Durable plans + entries | `SF.RaidSignup` State (`SpectrumFederationDB.raidSignup`) |
| Officer / creator authorization | Authority via `SF.GuildOfficer` + `creatorGuid` |
| Local mutations | Operations |
| Authenticated Gossip provider | Gossip (`sf.raidsignup.roster`) |
| Planned coverage | Coverage (mains only) |
| Settings UI | `UI/Settings/Pages/RaidSignup.lua` |

### Guarantees

- Free-text nicknames; no roster autocomplete or main/alt integration.
- Drafts are local UI state only. Nickname typing uses an Enter / focus-loss commit
  boundary so class/spec-first flows do not persist on the first nickname character.
  Persist/sync only when nickname (committed) + class + valid spec are complete;
  abandoned incomplete drafts are discarded.
- Creators and officers can edit saved nicknames with `expectedVer` stale-edit protection.
- At most one alternative; never identical main/alt class+spec.
- Sheets have an **Active / Inactive** state carried by the existing `archived`
  flag (`Active = not archived`). Inactive sheets stay fully viewable — entries,
  summaries, notes, and tooltips — but are read-only for everyone, officers
  included, until reactivated. The lock is enforced by mutation checks
  (`UpsertEntry`, `DeleteEntry`, `RemoveAlternative`, `RenamePlan` all reject
  inactive plans), not just by hidden controls; deactivating a sheet that is
  being viewed promptly discards its unsaved drafts without touching saved
  entries. Remote Gossip may still catch up already-saved historical roster
  contents/metadata onto inactive sheets.
- On the **Manage** tab, officers toggle a sheet's Active state; the toggle
  stays usable while the selected sheet is inactive, and changing one sheet
  never changes another's. Newly created sheets start active and become
  selected for their creator. There is no second persisted active flag and no
  guild-wide `activePlanId`.
- Officers can select an active or inactive sheet on **Manage** and choose
  **Delete for everyone**. The confirmation names the sheet and makes clear
  it cannot be undone. Confirmation rechecks current guild, actor, sheet
  selection, revision and officer permission. There is no personal hide.
- Sheet deletion removes its signup payloads and keeps a compact, irreversible
  per-guild sheet ID marker. It wins over delayed copies of the sheet and its
  rows, regardless of revision or delivery order. On the existing Guild
  Gossip provider, only a verified same-guild officer can supply the marker
  to another client; a different informed officer can relay it. An updated
  late client that missed the deletion can still see the old sheet until it
  syncs with an informed officer. Older addon versions ignore the new record
  and should be upgraded before relying on deletion.
- Entry deletions use versioned tombstones. There is no restore: live never overwrites a
  tombstone, and an authorized incoming tombstone wins over live for the same entry even
  when its `(n, w)` tuple is equal or lower. New Add Row uses new IDs.
- `planId` is immutable for an existing `entryId` (no move). `MergeEntry` rejects
  plan-ID changes before tombstone/mutation paths; local `UpsertEntry` returns
  `plan_immutable` for clear failure feedback.
- Concurrent live edits converge by `(n, w)` version tuples; deletion finality overrides
  that ordering for live↔tombstone conflicts.
- First-seen retention (including tombstones) is bounded by `MAX_ENTRIES` /
  `MAX_ENTRIES_PER_PLAN`. Deleting an already-retained live entry at capacity remains
  allowed. Remote revisions must stay advanceable (`n < MAX_REV`) and within
  `MAX_REV_CATCHUP` of the local revision.
- `MAX_PLANS = 32` is a lifetime creation cap that includes inactive sheets and deleted sheet
  IDs. Deleting a sheet keeps its lifetime slot; overflow returns `plans_overflow`. Revisit
  reclamation only when real usage approaches the cap or the owner requests it.
- Coverage summary uses ability/utility category icons (not class-icon stand-ins) with
  greyed missing state; the selected main-spec icon sits next to the nickname (notes do
  not separate them).
- Collapsed rows use fixed Nickname / Main / Alt / Notes columns. The column headings
  read "Main / Alt" — the slash appears only in the heading, never on rows, and the
  shared "Main"/"Alt" tooltip labels are unchanged. Standard board and summary icons
  render at about 24px; the compact role-total icons at about 16px.
- Typing does not rebuild the settings page; durable board hosts and pooled controls are
  reused so allocations plateau after warm-up. Control callbacks read live selected plan /
  permissions. Idle visible page does not poll or broadcast.

### Sheet selection and creation time

Multiple sheets can be active at once; which sheet is being viewed is a **local**
selection (`selectedPlanId`, never gossiped). Whenever Raid Signup is genuinely
opened, the page selects a default: the most recently **created** active sheet,
or — when none are active — the most recently created inactive sheet (shown
read-only with a "No active signups" notice), or the empty state when no sheets
exist. The default is applied once per opening: refreshes, resizes/rebuilds,
tab switches, and Gossip updates never reset a valid selection, and a newer
sheet arriving mid-visit only becomes the default on the next opening. If the
viewed sheet turns inactive, the page keeps showing it and transitions to
read-only. When guild data or the plan list arrives after the page first
opens, the pending default is applied once without overriding an explicit
user selection.

Plans carry an immutable `createdAt` (server time at creation), distinct from
`at` (last mutation, which rename/archive/edits update). `createdAt` flows
through clone, validation, merge, persistence, and Gossip export; merge never
erases a known creation time, so rename, activation changes, entry edits,
reload, and synchronization preserve it. New plans get `createdAt = at =
creation time`. Plans saved before this field existed (and older clients'
payloads) have `createdAt = 0`; default ordering then falls back to
deterministic plan-ID order as a stable approximation — original creation
times for legacy plans are unknowable and are not invented.

### Summary sidebar order and guidance palette

The Summary sidebar stacks, top to bottom: **role totals** → **Classes** → **Tier Tokens** → **Major Buffs/Debuffs** → **Utility**. All four groups share one content width with consistent left and right boundaries; the icon-only Major/Utility grids derive their column count from the actual sidebar width (no fixed cap), keeping full rows within the shared span and partial final rows left-aligned, while Classes and Tier Tokens keep wider count-labelled cells. The role totals (small Tank / Healer / Ranged DPS / Melee DPS icon-and-count groups) are the first content immediately beneath the Summary heading/divider; Classes starts below their actual bottom with a clear gap, and whole groups wrap onto extra lines at tight widths. Only the **numbers** use the guidance palette — **white** for good/default, **orange** for caution, **red** for bad — shared by the role totals and the tier-token counts. Class counts and the utility provider-count overlays are always white. The palette does not alter icon artwork, spacing, hover regions, gold section headings, or the missing-icon greying. Hovering a role group shows the full localized role name plus a one-line assessment of the current totals.

Colors are **roster-planning guidance**, not Blizzard requirements and not a guarantee that a composition can complete an encounter. The thresholds below are owner-selected advisory values; encounter-specific needs (mechanics, assignments, enrage timers) always take precedence. The heuristics do not model every difficulty, special raid format, player skill, gear level, or bench arrangement, and the guidance never restricts roster size, saving, or signup permissions.

### Counting rules

Totals reuse the main-only aggregation (`RS.BuildRoleTotals`): only **completed main specs** count. Alternatives and incomplete drafts are excluded. From the four role counts:

- `T` = tanks, `H` = healers, `M` = melee DPS, `R` = ranged DPS
- `D = M + R` (combined DPS)
- `N = T + H + M + R` (total signups)

Colors and tooltip text are recomputed on every totals refresh (plan switches, main-spec changes, deletions, remote updates) and reset when a count returns to its normal range. No assessment state is persisted or synchronized; everything derives from the existing signup data.

### Tanks

- Exactly **2** tanks: white.
- Any other count: red.
- Tooltip states the two-tank planning target.

### Healers

- Fewer than **2** healers: red, at any roster size.
- For rosters with **10–30** total signups (`N`), the typical band is:
  - Lower bound: `max(2, floor(N / 5 + 0.5))`
  - Upper bound: `max(lowerBound, floor(N / 4))`
- **White:** `H` inside the inclusive band. **Orange:** `H` exactly one below or one above the band, provided `H >= 2`. **Red:** anything else.
- Representative bands: N=10 → white {2}; N=14–15 → white {3}; N=20 → white 4–5; N=25 → white 5–6; N=30 → white 6–7.
- Outside 10–30 signups, the raid-size-based balance assessment is **not applied**: with 2+ healers the number stays its normal white and the tooltip explicitly says the balance assessment is not applied at this size (it is not described as optimal). Fewer than 2 healers is still red.

### Melee / ranged DPS

- If `D < 9`, **both** DPS numbers are red. This overrides the split assessment. Nine is the owner's preferred roster target, not the game's minimum raid-entry requirement — a 2/2/6 composition has six DPS and ten total players.
- When `D >= 9`, the melee share of combined DPS (`M / D`) is graded with exact integer comparisons (no display rounding at the boundaries):
  - **White:** 20% through 65% melee, inclusive.
  - **Orange:** below 20%, or above 65% through 85%.
  - **Red:** above 85% melee.
- Both DPS numbers always share the same balance color.
- The asymmetry is deliberate: a **ranged-heavy** composition receives at worst orange unless the combined-DPS minimum fails, while a heavily melee-skewed one turns red above 85%.
- For `D = 14`: 6/8 white, 9/5 white, 10/4 orange, 12/2 red, 2/12 orange, 0/14 orange.

### Tooltip wording

Each hover keeps the full localized role name and adds the current assessment, e.g. "3 healers for 20 signups. Typical range: 4–5. Slightly below the usual range.", "8 total DPS. Roster target: at least 9.", or "10 melee / 4 ranged. Melee-heavy; fewer ranged options for encounter assignments." Wording uses terms like "Typical balance", "Encounter-dependent", and "Outside the usual range" rather than claiming a composition is objectively optimal or impossible.

### Tier Tokens (Summary sidebar)

Between **Classes** and **Major Buffs/Debuffs**, the Summary sidebar shows a **Tier Tokens** group: four armor icons with adjacent counts in a compact responsive grid — **Cloth / Woven**, **Leather / Cured**, **Mail / Cast**, **Plate / Forged**. Only the number changes color; icons, sizing, and spacing match the Classes grid, and zero-count icons take the same grey treatment as zero-count classes.

**Counting.** Token counts reuse the main-only class counts (`summary.classCounts`): only completed main selections contribute, grouped by armor family. Alternatives, incomplete drafts, and deleted entries contribute nothing, and the four group counts always sum to the total eligible mains `N`:

- Cloth / Woven: Mage, Priest, Warlock
- Leather / Cured: Demon Hunter, Druid, Monk, Rogue
- Mail / Cast: Evoker, Hunter, Shaman
- Plate / Forged: Death Knight, Paladin, Warrior

This is Midnight's armor-based class-set grouping (see the [Midnight Season 1 class sets guide](https://www.icy-veins.com/wow/midnight-season-1-class-sets-guide) as background); it does not claim to apply to past or future expansions.

**Crowding assessment.** Unlike the healer heuristic, this applies at any roster size and measures **roster competition**, not actual gear need or drop probability. The assessment is deliberately asymmetric: underrepresentation is never a problem and never receives orange or red. For a category with `C` participants out of `N` total eligible mains (`N > 0`):

- `fairMax = ceil(N / 4)` (the rounded even share — with 14 signups a balanced 4/4/3/3 roster is all white)
- `wiggle = max(1, floor(N * 0.05 + 0.5))`
- **White:** `C <= fairMax`
- **Orange:** `fairMax < C <= fairMax + wiggle`
- **Red:** `C > fairMax + wiggle`

Representative boundaries: N=14 → white 0–4, orange 5, red 6+; N=20 → white 0–5, orange 6, red 7+; N=25 → white 0–7, orange 8, red 9+; N=30 → white 0–8, orange 9–10, red 11+; N=40 → white 0–10, orange 11–12, red 13+.

For `N = 0` all four icons are grey with white zero counts, and the tooltip explains there are no completed signups (no division by zero, no misleading percentages). Percentages in tooltips are rounded for display only; colors come from the integer rules above.

**Tooltips.** Hovering an icon or count shows the armor type and token family, the eligible classes, the current count/total/percentage, the even-share target, and the crowding assessment ("Slightly crowded." / "Outside the usual range." / "Within the even-share range."). Counts, colors, greying, and tooltip data refresh on every summary repaint (plan switches, main-spec changes, deletions, remote updates) and reset when crowding decreases. Everything derives from existing signup data — no persisted counters, sync fields, polling, or idle work.

### Coverage categories and provider-count overlays

Coverage categories are planned-capability booleans derived from completed main selections only; alternatives, incomplete drafts, and deleted entries never contribute. Recent category decisions:

- **Heroism** (internal id `bloodlust`): visible name is Heroism with the current Retail Heroism spell artwork; equivalent abilities (Bloodlust, Time Warp, Primal Rage, Fury of the Aspects) keep coverage through the same providers (Shaman, Mage, Hunter, Evoker).
- **Warlock utilities are separate entries**: Ritual of Summoning, Healthstone, and Demonic Gateway each have their own icon, name, tooltip, and coverage state (any warlock main). The old combined "Lock Stuff" category is gone.
- **Innervate** is eligible for **all druid specializations** as talent-dependent healer mana support (per Blizzard's Midnight class-tree notes), not Restoration only.
- **Skyfury** and **Blessing of the Bronze** sit in **Major Buffs/Debuffs** alongside the other persistent raid buffs, each exactly once. Skyfury uses the numeric FileDataID `4630367`; `RS.CategoryIconTexture` accepts numeric FileDataIDs as well as texture paths, and `iconSpell` spell IDs resolve live Retail spell artwork with the path as fallback.
- **Attack Speed Reduction** uses the actual Retail Numbing Poison artwork (spell 5760), and its title/tooltip/provider mapping all describe that same capability.

**Provider-count badges.** Three Utility icons — **Combat Res**, **Burst Move Speed**, and **Death Grip/AMZ** — show a small white number on a dark badge at the bottom-right counting **eligible signed-up mains** for that category. The badge background and border render above the icon artwork, are sized from the rendered text (about 2px horizontal and 1px vertical padding, growing for multiple digits), and hug the icon's bottom-right corner; both layers are noninteractive so the icon hover tooltip keeps working. A positive count shows badge and number; a zero count hides both while the icon keeps its grey missing-coverage treatment and hover tooltip (which still lists the zero count and what it means). Badge and number are re-anchored, resized, and shown/hidden on every repaint, and pooled icon-button reuse hides any stale badge. These counts represent mains, not charges, casts, cooldown readiness, or shared battle-res resources. They extend `RS.BuildSummary` (`providerCounts`) using the same completed-main-only aggregation as the coverage booleans: each main counts once per category even when several provider rules match. For Death Grip/AMZ the overlay counts Death Grip-capable Death Knight mains — Blood, Frost, and Unholy each count once — so Grip and AMZ never double-count one DK; coverage itself remains any Death Knight.

### Background references

The thresholds are the owner's chosen planning heuristics. Public guides illustrate that real encounter requirements vary; they informed the general shape of the bands but are **not** the source of the color policy:

- [Method.gg — March on Quel'Danas: Midnight Falls](https://www.method.gg/guides/march-on-queldanas/midnight-falls)
- [Method.gg — Nerub-ar Palace: Rashanan](https://www.method.gg/guides/nerubar-palace/rashanan)
- [Method.gg — Liberation of Undermine: Sprocketmonger Lockenstock](https://www.method.gg/guides/liberation-of-undermine/sprocketmonger-lockenstock)

## Gossip multi-hop note

Phase 1 Guild Gossip authenticates the current hop sender. Any authenticated member of the same guild may relay saved Raid Signup replicas, including previously unseen sheets, newer entry updates, officer-authored edits, alternative changes/removals, deletion records, and historical contents of inactive sheets. Relay admission is transport trust only: it does not transfer `creatorGuid`, grant local edit rights, or bypass plan/entry validation, version ordering, guild isolation, or deletion finality.

Local mutation permissions are unchanged. Members create entries and edit/delete only entries they created; officers may edit/delete any entry and manage sheets; inactive sheets remain read-only for local changes. Relaying a saved replica never makes the relay the author.

The wire schema remains `1`, so no SavedVariables or record migration is required. Mixed-version behavior is asymmetric: updated clients accept member relays, while older clients keep the previous creator/officer admission gates and may reject an ordinary member's relay of someone else's newer or previously unseen record until they receive it from the author or an officer.

## Sync pipeline and recovery (#498)

Raid Signup replication is a Guild Gossip provider (`sf.raidsignup.roster`); there is no second transport.

| Stage | Owner | Notes |
| --- | --- | --- |
| Durable commit | `RaidSignup/State.lua` / `Operations.lua` | Saved record gets `ver = {n, w}` before anything is announced. Rename = plan record; add = entry record; each is its own version. |
| Announce | `RaidSignup/Gossip.lua` -> `NotifyLocalDurableChange` -> engine change debounce | One coalesced DISC (2-5 s debounce). An *append* does not bump the index epoch; only a replaced/removed exported record does. |
| Pull | Guild Gossip VIEW / MANIFEST / BODY / ACK | Compact digest + missing-delta; one outgoing and one served pull per client. |
| Admission | `ValidateAndApply` | Sender must be a same-guild member; version ordering, tombstone finality, `creatorGuid` immutability and per-record validation are unchanged. |
| Persist + UI | Apply -> SavedVariables -> `NotifyUI` | The Settings page registers its listener once and coalesces refreshes. |

### Root causes fixed

1. **Orphaned pulls hold the peer slot.** An aborted or invalidated pull closed locally without telling the other side, so the requester waited for a long idle timeout and the server kept a slot held. Aborts now send the existing `ACK{done}` and restarts send the existing `ACK{busy}` (`controlAck`, so provider-scoped queue cancellation cannot swallow them). No wire-format change.
2. **Per-append epoch bump livelock.** Every local append bumped the physical index epoch, killing the node's own in-flight served pull, so a busy officer starved catch-up. Only replaced/removed records bump now.
3. **Locally dropped responses.** A reply dropped by the receive queue/byte cap is now retried on the existing bounded backoff instead of idling to the full timeout.
4. **Waiting for a VIEW that never comes** (peer offline/ghost) uses a short `VIEW_RESPONSE_TIMEOUT_SEC` and `VIEW_RESPONSE_RETRY_MAX`.
5. **One-directional first contact.** A DISC from a never-seen peer (or a peer whose per-load source token changed, i.e. reload) now schedules one jittered reply DISC through the existing change debounce, rate-limited (`NEW_PEER_REPLY_MIN_SEC`). It is not a periodic broadcast.

Remaining bound: a peer that misses the announcement entirely (dropped DISC) recovers on the periodic DISC (120-180 s) plus pull. That is the existing safe fallback; no hash-only comparison is used to decide what is missing.

### Diagnostics

With `SF.Debug` enabled, `RS.GetTrace()` returns a bounded ring (64 entries; hashed record ids, version, outcome) covering mutation, announce/bump, remote apply result, and UI notification. It is off when debug is off and never writes to chat.

### Measurement (harness, simulated time)

Figures come from the Lua 5.1 simulated world in `tests/lua/raid_signup_gossip_tests.lua` (virtual clock, lossless wire, throttled roster). They are **not** Retail measurements. Median over 12 seeds, main `12a7793` vs this candidate:

| Scenario | main | candidate |
| --- | --- | --- |
| Rename + add, healthy peers (incident) | rename 2.6-5 s, add ~124 s | rename 2.6-4.9 s, add 3.4-5.3 s |
| Incident traffic | 815 msgs / 0.90 MB | 87 msgs / 0.08 MB |
| Author offline, member relays | ~183 s | ~1.4-3.1 s |
| Reload | ~183 s | ~3.1 s |
| Burst of edits | not converged (12/12) | 14 s |
| Concurrent edits converge | 245 s, 7/12 never | 4.5 s, 0/12 never |
| New sheet | ~367 s, 5/12 never | 4-7 s |
| Late joiner full catch-up | not converged (12/12) | 30 s, 630 msgs / 0.5 MB |
| Idle (per minute) | 12 msgs / 2.3 KB | unchanged |
| Idle CPU / step | 0.134 ms | 0.110 ms |
| Late-joiner CPU / step | 0.40 ms (never completes) | 4.3 ms (catch-up actually runs, bounded by the existing step budgets) |

Comparable work counters (same harness, seeds 1-3, production-module Lua VM instructions sampled with `debug.sethook`, harness/mock-codec work excluded; "k" = thousand instructions, summed over all simulated clients). These are deterministic, machine-independent proxies, **not** milliseconds and **not** Retail CPU:

| Scenario (window) | main | candidate |
| --- | --- | --- |
| Idle, 600 s | 42.0M total, 12 msgs | 41.5M total, 12 msgs |
| Incident (rename + add), 600 s window | ~26.7M total, peak step 46-66k | ~11.8M total, peak step 45-47k |
| Late joiner, fresh client, 4 sheets x 100 entries | 60M over a 600 s window, **never converges**, 1565 msgs | 31M, converges in 26-30 s, 640 msgs |
| Late joiner peak single step (all clients) | 568k | 664-675k (+17-19%) |

Limits: the harness does not define `debugprofilestop`, so the engine's per-step `CPU_TARGET_MS` time cap is not exercised (only the per-step record/index/body count caps are). On Retail the time cap also applies, so catch-up there is paced by the cap and may take longer than the harness figure. Hashing (`GG.Hash32`, pure Lua) is the largest production cost during catch-up and main also peaks at 568k in the same scenario, but the peak step was not isolated to a single cause; the candidate's peak is about 18% higher in the harness and was not reduced here. A dropped announcement waits for the periodic DISC (120-180 s) before the pull starts; this is the unchanged fallback.

Dropped-DISC and some offline-return cases still depend on the periodic DISC (dropped-DISC median 76-99 s depending on seed set, max ~150 s; offline-return 10-62 s median). Millisecond rows above were taken under parallel machine load and are noisy; use the instruction counters for comparisons.

### Populated-sheet trace and budgeted-harness findings (reviewer follow-up)

Targeted trace (3 sheets x 40 entries, peers settled 600 s, officer renames then adds, 6 seeds, harness time). Ordinary conditions only; nothing was forced to last five minutes:

| Variant | main (max over seeds) | candidate (max) |
| --- | --- | --- |
| Populated, peers already known | rename 2.6-6.5 s typical, add ~125 s | rename ~6 s, add ~8 s |
| Fresh client logs in and pulls from the officer at the same moment | add 129-253 s | add 17 s |
| Officer's VIEW replies lost for 20 s | rename 124-248 s, add 244-248 s | 27 s |
| First BODY reply lost | add ~125 s | 7 s |
| Officer reloads right after editing | add ~126 s | 8.5 s |
| Contention + lost VIEW replies together | rename 124-127 s, add ~245 s in 4 of 6 seeds; in the other 2 one peer saw it at 366 s and the other not within 400 s | 32 s |

On main the add waits a full 120 s idle timeout (`VIEW_IDLE_TIMEOUT_SEC`) behind an aborted pull whose peer was never told, and two such waits stack. A state where **both** the rename and the add stay absent for more than 300 s was **not** reproduced; the longest rename-absent time seen was ~248 s and the longest add-absent time exceeded 300 s only when contention and lost replies were combined. This shows credible mechanisms; it does not establish the cause of the live report.

Late-join peak step: both trees peak at 715-720k instructions in a steady-state single change on a 400-entry store (`GG.Hash32` over every record inside `RebuildExportIndex`, ~51-68% of the step). The candidate's +17-19% late-join peak is the final apply steps, where `State.CountEntries` (the O(N) per-entry cap check in `MergeEntry`, unchanged) adds ~14% on top of the same rebuild. Main never reaches that point because its catch-up does not complete. Remote applies mark the export dirty and the rebuild runs lazily once per engine use; local edits rebuild eagerly (unchanged).

Time-budget branch (deterministic virtual clock for `debugprofilestop` that advances only with production-module instructions; 35M instr/s measured for this container, and a 5x slower sensitivity of 7M instr/s; neither is a Retail estimate):

| Scenario | main | candidate @35M | candidate @7M |
| --- | --- | --- | --- |
| Idle, 600 s | 60.0M instr, 12 msgs | 60.5M, 12 msgs | 60.5M, 12 msgs |
| Incident visible | add 125-128 s | 2.6-5.4 s | 5.7-8.4 s |
| Late joiner | never converges, 1560-1575 msgs | 28 s, 642 msgs, 45M instr, peak step 969k | 76 s, 1937 msgs / 1.07 MB, 183M instr, peak step 817k |

With a tight budget the engine serves smaller pages: BODY messages rose from 210 to 948 and total production work about 4x for the same data. Catch-up still completes and idle is unchanged. The atomic `RebuildExportIndex` (~0.7M instructions at 400 entries) is not interruptible by the per-step budget; at 5x slower than this container that single call alone would be ~100 ms. That cost exists on main and was not changed. Rosters are capped at 512 entries (`RS.MAX_ENTRIES`); real rosters are usually far smaller.

### Mixed-version note

All changes reuse existing message fields. Older clients ignore the extra ACKs and the extra first-contact DISC, so they keep their old (slow) recovery; updated peers do not depend on older peers behaving differently.

### Human Retail QA (last rollout gate, 3 clients: Officer A, Member B, Member C, same guild)

Not yet performed. Required before release:

1. A renames an existing sheet and adds a member; B and C reflect both within ~10 s with no page reopen.
2. B `/reload`s while A edits; B shows both edits without reopening the page.
3. C offline during A's edits, then logs in; C converges without manual refresh or re-editing.
4. A offline; B (who has A's edits) is online with C: C receives A's edits via B.
5. A and B edit different members at once; all three converge to the same data.
6. A deletes a member; it stays deleted on B and C after reload and after B relays.
7. No chat output at any point; no frame-rate drop in a 25+ player raid during idle and during catch-up.
8. In-progress edit preservation (page open on A and B): A opens a row's nickname/class editor (or alt picker) and types in the Name box without pressing Enter while B adds or edits a *different* row. A's editor, typed text and focus stay; pressing Enter or Done on A commits normally. Then B edits A's *same* row: A's editor closes and the page status line says the signup was changed by someone else and the edit was not applied; reopening the row and retrying works. Deleting the row on B, archiving the sheet, or losing edit rights ends A's editor.
9. Sheet deletion: with two officers and one member on the candidate, verify cancel and stale confirmation do not delete anything, then confirm a disposable sheet. After the deleting officer logs out, the other informed officer catches the missed client up; reload and stale peers cannot restore the sheet or its rows. Check an unrelated sheet still syncs.
10. Normal feedback: adding a signup to a full sheet (128 live entries) and saving over-long or invalid notes each show a clear status message instead of a raw reason code; an inactive sheet says "inactive".

### In-progress edit preservation

The page records the entry version a row editor / alt picker was opened against (`baseVer`). A durable or remote change no longer discards the editor; `ReconcileEphemeral` (one direct `RS:GetSelectedPlanEntry` lookup per open edit; no sheet enumeration or sort) keeps it while the row still exists on the open sheet, edit authority still holds, and the row version still equals `baseVer`. Commits send `expectedVer = baseVer`, so a draft can never overwrite a newer version. If the row itself changed, the editor closes with a UI status message (no chat output); deletion, an inactive sheet, or lost authority also end it.

### Known follow-up risks (not changed here)

- Whole-record last-writer-wins: two people changing *different fields* of the same signup concurrently keep only the winning record's fields. Only a still-open stale edit that sees the conflicting update gets the conflict message above; an already-committed losing edit is simply superseded. Field-level merge is a separate design.
- The 512-entry cap (`MAX_ENTRIES`) counts entry tombstones on retained sheets and there is no entry-level tombstone compaction; a very long-lived guild could hit it. Compaction needs its own protocol design.
- A member who relayed an officer's sheet deletion is ignored as a delete source (`officer_relay_required`) until a different announcement identity or officer relay appears. If that member is promoted without `/reload`, a late peer that already pulled from them reconsiders after the next Raid Signup change by anyone, a reload, an officer coming online, or periodic re-discovery (about 10 minutes in the simulated harness, not a Retail measurement). An event-driven fix needs a rank-transition hook in the shared Guild Gossip roster adapter and is deferred.

### Saved deletion markers and older builds

A build that predates sheet deletion ignores `deletedPlans`, so a save can hold both a marker and re-synced stale sheet rows and selection. `EnsureGuildRecord` reconciles each guild record once per session (bounded by `MAX_PLANS` markers and `MAX_ENTRIES` rows) before UI or export reads it, and `RS.ApplyPlanDeletion` purges stale payloads when a marker already exists (`accepted` if something was removed, `duplicate` otherwise). Unrelated sheets are untouched.

## Saved schema (`schemaVersion = 1`)

```lua
SpectrumFederationDB.raidSignup = {
  schemaVersion = 1,
  localWriter = { nonce = "<24 hex>", nextSeq = 1 },
  guilds = {
    ["club:<id>"] = {
      schemaVersion = 1,
      guildKey = "club:<id>",
      clubId = "<id>",
      selectedPlanId = "<planId>" | nil, -- local UI preference; not gossiped
      deletedPlans = { ["<planId>"] = true }, -- permanent guild sheet markers
      plans = { -- [planId] = { planId, name, archived, createdBy, ver={n,w}, at, createdAt } },
      entries = { -- [entryId] = { entryId, planId, nickname, mainClass, mainSpec,
                  --   altClass?, altSpec?, notes, creatorGuid, deleted?, ver, at } },
    },
  },
}
```

Wire kinds: `raidsignup-plan`, `raidsignup-entry`. Record IDs: `rs-p:<planId>`, `rs-e:<entryId>`.

## Validation

- `python -m pytest tests/test_raid_signup.py`
- `python3 .github/scripts/lint_all.py`
- `python3 .github/scripts/validate_packaging.py`
- Docs: `python3 .github/scripts/validate_docs.py`
- Human Retail QA after review (plan CRUD, draft/alt flows, sync with two clients)
