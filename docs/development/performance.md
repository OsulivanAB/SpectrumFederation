# Performance measurement

Gameplay performance and responsiveness are the number one design priority
(`AGENTS.md`, Quality Priorities). This page covers the two ways to measure it.

| | `/sf perf` in Retail | `tests/perf/baseline.lua` |
| --- | --- | --- |
| Runs | In the game client | Plain Lua 5.1 on a developer machine |
| Measures | Real frames and real addon calls | CPU time of addon Lua paths |
| Includes | Engine, other addons, encoding, UI | None of those |
| Answers | Does the player notice it? | How does a path grow with history? Did a change move it? |

Only Retail measurements say anything about frame times or hitches. Treat the
synthetic figures as relative.

As working targets, aim for about 2 ms per background slice and about 5 ms of
addon work per frame. They are diagnostic marks, not pass/fail limits.

## The Retail probe

The probe is developer-only and off unless you turn it on. While off it adds no
wrappers, frame scripts or events. While on it times a fixed list of addon entry
points and samples every frame. It keeps data in memory, records no character or
profile names, and prints nothing to chat.

| Command | Does |
| --- | --- |
| `/sf perf start` | Clears earlier data and starts measuring. Does nothing while already on |
| `/sf perf stop` | Stops and restores the original functions |
| `/sf perf report` | Writes the report to the debug log and opens the Debugging page |
| `/sf perf reset` | Clears the data |
| `/sf perf login` | Starts measuring at the next login or `/reload`, once |

`/sf perf` is not listed in `/sf help`. The report works while debug logging is
off. Copy it from the Debugging page. It stays in the debug log across a
`/reload`, but unreported data does not, so report before reloading. The debug
log keeps 500 entries.

### Before measuring

- Leave debug logging off (`/sf debug off`) unless it is what you are measuring.
  It adds work to the paths being timed.
- Note the frame rate cap, other addons enabled, and the raid size. Keep them the
  same between the runs you compare.
- Use a copy of your real data. Record the row and member counts from the
  report's `PERF data` line.

### Scenarios

For each one run `/sf perf start`, do it, then `/sf perf report` and
`/sf perf stop`. Without the stop the next start does not clear the figures and
the two scenarios mix. Record the report and what you felt.

| Scenario | How | Read |
| --- | --- | --- |
| Login or reload | `/sf perf login`, then `/reload` | `login:database`, worst units |
| First and repeat Loot Logs visit | Open Settings, click Loot Logs, click another category, click Loot Logs again | `frame after ui:settingsSelectCategory ... first` and `... repeat`, `page:...:build` and `:refresh` |
| Loot window | Close it with X or the Settings button, reopen it with `/sf loot` or the button, several times | `ui:lootWindowHide`, `ui:lootWindowShow` |
| Start a session | As coordinator, with the raid grouped | `sync:StartSession`, `sync:BuildProfileSnapshot`, `codec:encode` |
| Joiner without the profile | A second client joins while you play | On the joiner: `recv:PROFILE_SNAPSHOT`, `codec:decode` |
| Idle in raid, 5 minutes | Stand still, out of combat | `recv:SES_HEARTBEAT`, `sync:BroadcastSessionHeartbeat` |
| Trash with awards | Normal RC Loot Council awards and bonus rolls | `loot:TryAddRCLootCouncilAward`, `recv:NEW_LOG`, frame time `[combat]` |
| Boss encounter | A real pull | frame time `[encounter]` |
| Coordinator handover or reload | Take over, or `/reload` mid-raid | `sync:BackfillAutomaticBisOnPromotion`, `loot:_PumpAutomaticBisBackfill`, `sync:TakeoverSession` |
| Reconnect behind | Join after missing part of a raid | `recv:AUTH_LOGS`, `loot:MergeLogTables` |

### Work that runs in the background

A large history is replayed, merged, imported, scanned for undecided awards and
listed in Loot Logs over several frames, about 2 ms of each (1 ms in combat or an
encounter). Until a large merge finishes and a recalculation publishes, the loot
window title shows **Updating**. Gear overrides are refused and no automatic BiS
outcome is decided meanwhile. While a profile arrives for the
first time it shows **Receiving profile**.

`PERF background job worst slice` is the longest single frame's share of a job.
Calls made inside a job are not listed as units.

Retail checks for this, with a large profile. None has been run yet.

1. Join without the profile. Play while **Receiving profile** shows. Expect no
   hitch, then the roster. Awards made meanwhile must appear once, each with one
   BiS outcome.
2. Reconnect after missing part of a raid. Compare points, attendance, gear
   slots and Loot Logs with the coordinator once **Updating** clears.
3. Record a point change and an RC award while **Updating** shows. Both must be
   stored at once. A gear override is refused with a message until it clears.
4. Remove an admin while another client is updating. That client must reject the
   removed admin at once.
5. Take over as coordinator with undecided awards. Each gets one outcome, after
   admin convergence.
6. `/reload` while **Updating** shows. It must finish after login.
7. Open Loot Logs on the large profile, change filters while it says
   **Updating**, and scroll. Expect no hitch and the final list to match the
   filters.
8. Repeat 1 and 2 during a boss pull. Note how long **Updating** stayed.

Also note, for each run:

- any hitch you noticed, and what you did just before it;
- whether abilities, camera turning or typing lagged;
- the frame rate shown by Ctrl+R before and during the action.

### Reading the report

- `PERF unit` lines are single calls, including what they call. `max` is the
  worst, `p99` the tail, `total` the sum, `first` the cold call.
- `loot:_PumpAutomaticBisBackfill` is one batch of the automatic BiS backfill.
  The first runs inside the call that started it and is also part of that unit's
  time. Later batches run from a timer and appear only under this name.
- `PERF addon time per frame` sums the measured calls in each frame. Work outside
  the listed entry points, such as other timers, is not in it.
- `PERF frame time` is the client's own frame duration, split into encounter,
  combat and other. Loading screens are left out. A slow frame here is not by
  itself the addon's: compare with `PERF worst` and with a run where the addon is
  disabled.
- `PERF frame after ...` is the frame following a UI action, an approximation of
  how long the click took to show. Settings actions also name the page reached:
  `first` when that click built it, `repeat` when it already existed, `close`
  when the window closed. Refreshes the addon runs by itself are timed as units
  but have no such line. A loot window show that could not open it, such as
  `/sf loot` outside a raid, is listed as `ui:lootWindowShow rejected`.
- If an addon error is raised inside a measured call, the per-frame, worst and
  frame-after figures can miss other calls in that frame. Repeat the scenario.
- A minimized or background client is frame capped. Do not record from one.

## The synthetic baseline

From the repository root:

```bash
lua5.1 tests/perf/baseline.lua 4000 equal
```

Arguments are the stored row count and `equal` or `skew` (one writer's clock an
hour ahead). The history has 40 members and four writers: RC awards with their
BiS outcomes, attendance changes and specialization rows.

| Rows | Stands for |
| --- | --- |
| 500 | a young profile |
| 4000 | a typical 60 days |
| 17000 | a heavy 60 days |
| 21000 | a large whole history |

The 60-day sizes are estimates, not counts from a real profile. Replace them when
a real count is available.

Each line reports the units of one scenario: a direct call, a timer callback or a delivered addon message. `worst` is the longest
single unit and is the figure that relates to a hitch. `total` is the CPU spent.
A unit that runs inside another is counted once, as part of the outer one.

Not included: `C_EncodingUtil` encoding and decoding, item data, widgets,
consumables, the RC Loot Council child addon, the engine and garbage collection
behaviour of the client.

## Recorded baseline

Synthetic, not Retail: CPU milliseconds in plain Lua 5.1 on a shared 4-core
Linux container. Each figure is the median of three runs. The code measured is
that of `beta` at `e5a4eeae` (1.5.29): adding the probe did not change the paths
the harness runs. Frame times and input response need the Retail probe.

Each cell is the **worst single unit (total)**.

Equal writer clocks:

| Scenario | 500 rows | 4,000 rows | 17,000 rows | 21,000 rows |
| --- | --- | --- | --- | --- |
| login | 5.5 (5.5) | 34 (34) | 157 (157) | 205 (205) |
| first UI data | 11 (11) | 80 (80) | 333 (333) | 412 (412) |
| repeat UI data | 10 (10) | 75 (75) | 329 (329) | 400 (400) |
| publish (first) | 0.8 (0.8) | 6.8 (6.8) | 34 (34) | 42 (42) |
| publish (repeat) | 0.6 (1.8) | 5.7 (14) | 30 (77) | 37 (95) |
| heartbeat (first) | 3.0 (4.6) | 23 (40) | 117 (186) | 148 (235) |
| heartbeat (next 3) | 3.1 (9.9) | 23 (78) | 117 (384) | 149 (485) |
| live awards x5 | 7.4 (79) | 35 (364) | 206 (2043) | 284 (2703) |
| first-time import | 122 (122) | 870 (870) | 4006 (4006) | 4919 (4919) |
| import + live | 122 (228) | 886 (1753) | 3869 (8160) | 4806 (9990) |
| catch-up into profile | 118 (118) | 873 (874) | 3760 (3760) | 4805 (4805) |
| BiS backfill | 107 (192) | 458 (962) | 2921 (5068) | 3258 (5922) |

One writer's clock an hour ahead:

| Scenario | 500 rows | 4,000 rows | 21,000 rows |
| --- | --- | --- | --- |
| login | 5.4 (5.4) | 35 (35) | 202 (202) |
| first UI data | 12 (12) | 75 (75) | 412 (412) |
| repeat UI data | 11 (11) | 73 (73) | 403 (403) |
| publish (first) | 0.8 (0.8) | 7.2 (7.2) | 43 (43) |
| publish (repeat) | 0.6 (1.7) | 6.0 (15) | 39 (99) |
| heartbeat (first) | 3.0 (4.7) | 23 (37) | 148 (242) |
| heartbeat (next 3) | 3.0 (9.7) | 23 (76) | 152 (496) |
| live awards x5 | 86 (1011) | 34 (357) | 361 (3803) |
| first-time import | 123 (123) | 869 (869) | 5234 (5235) |
| import + live | 121 (228) | 881 (1759) | 4890 (9960) |
| catch-up into profile | 115 (115) | 875 (875) | 4751 (4751) |
| BiS backfill | 1201 (1290) | 436 (928) | 3275 (5986) |

Most single units grow with the stored history. A few cells depend heavily on
clock skew at 500 rows (live awards, BiS backfill).

Long units are noisy on a shared machine: single runs of the same cell have
differed by up to 1.7 times. Repeat a measurement before reading a difference
as real.

## Stage 1 before and after

Synthetic, not Retail, and measured the same way as the baseline above:
median of three runs, CPU milliseconds, each cell the **worst single unit
(total)**. *Before* is the Stage 0 code at `2455972506`, *after* is the Stage 1
branch (#515). Both ran with the current harness, whose Loot Logs scenario
drives the page's own definition and so includes work the older UI figures
above left out. Do not compare these cells with the table above.

Equal writer clocks:

| Scenario | 500 before | 500 after | 4,000 before | 4,000 after | 17,000 before | 17,000 after | 21,000 before | 21,000 after |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| login | 5.8 (5.8) | 7.2 (7.2) | 57 (57) | 29 (29) | 245 (245) | 142 (142) | 216 (216) | 265 (265) |
| first UI data | 47 (46) | 12 (12) | 358 (358) | 65 (65) | 1117 (1117) | 332 (332) | 1432 (1432) | 396 (396) |
| repeat UI data | 44 (44) | 4.8 (4.8) | 364 (364) | 13 (13) | 1130 (1130) | 40 (40) | 1547 (1547) | 49 (49) |
| publish (first) | 2.0 (2.0) | 1.2 (1.2) | 16 (16) | 7.1 (7.1) | 55 (55) | 27 (27) | 69 (69) | 49 (48) |
| publish (repeat) | 1.2 (3.0) | 1.1 (3.0) | 12 (29) | 10 (26) | 33 (80) | 32 (78) | 41 (98) | 54 (145) |
| heartbeat (first) | 4.9 (7.6) | 3.5 (5.9) | 43 (68) | 20 (39) | 131 (211) | 108 (190) | 161 (263) | 183 (312) |
| heartbeat (next 3) | 5.0 (16) | 2.9 (10) | 44 (143) | 26 (89) | 145 (431) | 96 (317) | 174 (563) | 169 (548) |
| live awards x5 | 13 (110) | 10 (79) | 70 (646) | 41 (262) | 338 (2986) | 136 (774) | 587 (5476) | 151 (871) |
| first-time import | 187 (187) | 169 (169) | 1411 (1411) | 1266 (1266) | 3951 (3951) | 4589 (4589) | 5806 (5806) | 5630 (5630) |
| import + live | 190 (353) | 188 (339) | 1405 (2632) | 1273 (2511) | 5935 (12040) | 4487 (9585) | 7074 (14901) | 6117 (12218) |
| catch-up into profile | 214 (214) | 162 (162) | 1409 (1409) | 850 (850) | 5613 (5614) | 4763 (4763) | 7343 (7343) | 4506 (4506) |
| BiS backfill | 168 (302) | 102 (254) | 787 (1466) | 439 (813) | 3738 (7130) | 2223 (4306) | 4259 (7776) | 3314 (6137) |

One writer's clock an hour ahead:

| Scenario | 500 before | 500 after | 4,000 before | 4,000 after | 21,000 before | 21,000 after |
| --- | --- | --- | --- | --- | --- | --- |
| login | 5.9 (5.9) | 5.3 (5.3) | 39 (38) | 42 (42) | 204 (204) | 178 (178) |
| first UI data | 29 (29) | 8.1 (8.1) | 281 (281) | 75 (75) | 1266 (1266) | 366 (366) |
| repeat UI data | 29 (29) | 2.4 (2.4) | 291 (291) | 16 (16) | 1345 (1345) | 66 (66) |
| publish (first) | 1.3 (1.3) | 0.9 (0.9) | 14 (14) | 10 (10) | 67 (68) | 33 (33) |
| publish (repeat) | 0.7 (1.7) | 0.6 (1.6) | 11 (26) | 9.2 (22) | 43 (113) | 40 (112) |
| heartbeat (first) | 3.1 (4.9) | 2.1 (3.5) | 35 (59) | 22 (40) | 199 (308) | 135 (229) |
| heartbeat (next 3) | 3.0 (9.8) | 1.8 (6.4) | 32 (106) | 22 (77) | 158 (521) | 159 (476) |
| live awards x5 | 98 (1108) | 126 (1207) | 52 (517) | 43 (241) | 446 (3940) | 184 (1049) |
| first-time import | 122 (122) | 111 (111) | 1277 (1277) | 958 (958) | 5082 (5083) | 6358 (6358) |
| import + live | 133 (246) | 116 (217) | 1130 (2485) | 883 (1746) | 5967 (13280) | 6900 (13836) |
| catch-up into profile | 131 (131) | 115 (115) | 975 (975) | 798 (798) | 6043 (6043) | 6751 (6751) |
| BiS backfill | 1308 (1430) | 132 (1487) | 486 (1029) | 433 (801) | 5001 (9246) | 2738 (4656) |

Reading it:

- The clear gains are the first and repeat Loot Logs data work, live awards
  from 4,000 rows, and BiS backfill.
- Import and catch-up still replay the whole history in one unit (#516). This
  stage did not set out to change them, and at 21,000 rows their runs fall into
  two groups about 2 s apart. Skewed-clock cells that looked worse after
  (import, import + live and catch-up at 21,000 rows, live awards at 500) were
  rerun in the opposite order and did not show a consistent difference: eight
  repeated imports per side took 4.7-6.7 s before and 4.5-7.2 s after.
- Other small reversals, such as login and repeat publish at 21,000 rows, are
  within the run-to-run spread.
- At 500 rows with a skewed clock a live award still costs about 100 ms, before
  and after.
- At 4,000 rows the BiS backfill worst unit is not the deferred batch but the
  other client's catch-up merge.

Still on the UI thread in one piece: the replay after catch-up merges,
out-of-order rows and imports, and the causal sort in the first backfill turn
when two or more awards are undecided. A large history is therefore still far
above the working targets.

## Stage 2 before and after

Synthetic, not Retail: CPU milliseconds, each cell the **worst single unit
(total)**. *Before* is the Stage 1 code at `c2f64db8`, *after* is the Stage 2
branch (#516), both with the current harness, which now lets background work
drain between scenarios. 500 and 4,000 rows are medians of three runs, 21,000
rows one run. Compare these cells only with each other.

A unit is a direct call, a delivered message or one timer callback. A
background job is one unit per frame, so *after* the worst unit is the longest
frame's share and the total adds every frame. A job takes more frames than the
single call it replaces and often more CPU in total.

Equal writer clocks:

| Scenario | 500 before | 500 after | 4,000 before | 4,000 after | 21,000 before | 21,000 after |
| --- | --- | --- | --- | --- | --- | --- |
| login | 4.5 (4.5) | 7.0 (7.0) | 27 (27) | 54 (79) | 177 (178) | 187 (282) |
| first UI data | 8.4 (8.4) | 2.6 (11) | 50 (50) | 7.1 (79) | 270 (270) | 38 (426) |
| repeat UI data | 3.4 (3.4) | 2.5 (2.5) | 11 (11) | 4.4 (4.4) | 46 (46) | 6.6 (6.6) |
| publish (first) | 0.7 (0.7) | 0.7 (0.7) | 5.0 (5.0) | 5.9 (5.9) | 29 (29) | 37 (37) |
| publish (repeat) | 0.7 (1.7) | 0.7 (1.8) | 6.2 (15) | 7.4 (18) | 36 (90) | 43 (98) |
| heartbeat (first) | 1.5 (1.6) | 2.1 (2.1) | 15 (15) | 7.1 (20) | 90 (90) | 34 (114) |
| heartbeat (next 3) | 0.4 (1.1) | 0.2 (0.5) | 3.7 (10) | 1.1 (2.4) | 23 (58) | 5.9 (10) |
| live awards x5 | 5.6 (46) | 1.7 (15) | 24 (154) | 9.9 (71) | 126 (750) | 47 (354) |
| first-time import | 109 (109) | 2.4 (114) | 751 (751) | 5.8 (1036) | 4080 (4080) | 28 (4836) |
| import + live | 109 (204) | 5.1 (318) | 752 (1596) | 29 (2855) | 4681 (9155) | 105 (10586) |
| catch-up into profile | 100 (101) | 3.1 (115) | 764 (764) | 14 (1401) | 3931 (3931) | 43 (4686) |
| BiS backfill | 69 (165) | 9.9 (154) | 399 (725) | 9.5 (797) | 2053 (3748) | 30 (2612) |

One writer's clock an hour ahead:

| Scenario | 500 before | 500 after | 4,000 before | 4,000 after | 21,000 before | 21,000 after |
| --- | --- | --- | --- | --- | --- | --- |
| login | 5.3 (5.4) | 10 (12) | 27 (27) | 34 (49) | 168 (168) | 183 (281) |
| first UI data | 6.9 (6.9) | 2.7 (15) | 52 (52) | 4.0 (80) | 283 (283) | 29 (400) |
| repeat UI data | 1.7 (1.7) | 1.9 (1.9) | 10 (10) | 4.3 (4.3) | 45 (45) | 6.8 (6.8) |
| publish (first) | 0.7 (0.7) | 1.1 (1.1) | 5.4 (5.4) | 7.3 (7.3) | 29 (30) | 38 (38) |
| publish (repeat) | 0.7 (1.8) | 1.1 (3.0) | 7.0 (17) | 8.0 (20) | 34 (87) | 42 (102) |
| heartbeat (first) | 1.5 (1.6) | 2.6 (3.0) | 16 (16) | 8.4 (27) | 91 (91) | 32 (107) |
| heartbeat (next 3) | 0.5 (1.2) | 0.3 (0.8) | 3.4 (8.6) | 1.5 (3.0) | 24 (61) | 5.4 (10) |
| live awards x5 | 108 (1087) | 14 (1027) | 24 (146) | 14 (101) | 130 (755) | 49 (353) |
| first-time import | 110 (110) | 2.5 (188) | 779 (779) | 5.7 (1004) | 4153 (4153) | 23 (4605) |
| import + live | 107 (244) | 6.4 (491) | 774 (1653) | 27 (2223) | 4209 (9301) | 134 (11646) |
| catch-up into profile | 115 (115) | 3.9 (145) | 857 (857) | 11 (1310) | 4356 (4356) | 36 (4833) |
| BiS backfill | 118 (1362) | 22 (1973) | 398 (731) | 10 (750) | 2132 (3875) | 35 (4675) |

### Without garbage collection

The same harness with the Lua collector paused during each scenario (equal
clocks, one run, **worst single unit** only). This separates addon work from
collector pauses, which land in whichever unit is running. The harness keeps
several clients in one Lua state, so its collector pauses are not a client's.

| Scenario | 4,000 before | 4,000 after | 21,000 before | 21,000 after |
| --- | --- | --- | --- | --- |
| login | 26 | 28 | 159 | 157 |
| first UI data | 52 | 7.5 | 290 | 42 |
| repeat UI data | 11 | 4.0 | 48 | 2.6 |
| publish (first) | 5.7 | 5.9 | 30 | 41 |
| publish (repeat) | 6.8 | 7.8 | 40 | 40 |
| heartbeat (first) | 17 | 6.3 | 93 | 32 |
| heartbeat (next 3) | 3.6 | 1.0 | 24 | 5.4 |
| live awards x5 | 28 | 8.2 | 141 | 46 |
| first-time import | 778 | 6.8 | 4310 | 26 |
| import + live | 815 | 6.1 | 4324 | 25 |
| catch-up into profile | 737 | 7.1 | 4015 | 37 |
| BiS backfill | 362 | 7.5 | 2079 | 47 |

Reading it:

- Import, catch-up, the undecided-award scan and the first Loot Logs list no
  longer replay the whole history in one unit. At 4,000 rows every unit but
  login is 8 ms or less without the collector.
- With the collector running, units at 4,000 rows reach about 30 ms (55 ms for
  login), and import + live reaches 105-134 ms at 21,000 rows.
- Publication of a background result is included in these units.
- Login still rebuilds the log index in one call. It runs behind the loading
  screen, and writes need that index, so it was left. It now also runs the first
  slice of the sync summaries.
- At 21,000 rows units of 25-50 ms remain without the collector: the live award
  writer, the snapshot build for a joiner, the first heartbeat, the step between
  index and replay in an import, the last step of a large merge, the end of the
  undecided-award scan and the first Loot Logs list. Login takes about 160 ms.
- The snapshot build was not changed. It reads higher after at 21,000 rows, but
  the repeat publish without the collector is the same, so this is probably
  collector work on a larger heap. That is not proven.
- Live awards at 500 rows with a skewed clock went from about 110 ms to about
  14 ms.

### After the review repairs

The repairs to #521 were measured against the previous Stage 2 head
(`621c4901`) on one machine in one sitting, equal and skewed clocks. Worst
single unit in CPU ms, median of three runs. The 21,000-row cells show equal /
skewed clocks.

| Scenario | 4,000 previous | 4,000 repaired | 21,000 previous | 21,000 repaired |
| --- | --- | --- | --- | --- |
| login | 31 | 30 | 177 / 174 | 172 / 165 |
| live awards x5 | 7.9 | 8.0 | 57 / 47 | 44 / 45 |
| first-time import | 4.0 | 6.0 | 26 / 26 | 27 / 25 |
| import + live | 22 | 24 | 95 / 101 | 97 / 96 |
| catch-up into profile | 7.9 | 8.6 | 39 / 34 | 35 / 38 |
| BiS backfill | 7.2 | 7.9 | 29 / 26 | 27 / 28 |

The 4,000 cells use equal clocks and predate the last change, which only removes
a second history scan from a rebuild. No scenario is consistently slower: the
differences are inside the spread between runs. A member now sends the join
status when a first import is released, which was skipped before and is part of
that import's work.

A second set of repairs (BiS coverage, saved captures and held live rows) was
measured against `66c7991a` the same way. At 4,000 rows no scenario is
consistently slower. At 21,000 rows with equal clocks, import + live read higher
(median of seven runs: 96 ms before, 107 ms after; skewed clocks, three runs: 94
and 102). With the collector paused the same unit was 34 ms before and 38 ms
after (four runs), while live awards, a path these repairs do not change,
differed by 10 ms. The difference is not attributed to the change, and these
runs cannot rule out a small one.

The invalidation repairs after `e17a2034` were measured against it (three runs:
4,000 rows with equal and skewed clocks, and 21,000 rows with equal clocks and
the collector paused). No scenario outside login is consistently slower. Login
at 21,000 rows read 238 ms against 154 ms in one set; measured alone and
alternating, both versions gave runs near 165 ms and near 262 ms.

No Retail measurements have been recorded yet.
