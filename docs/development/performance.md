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
| `/sf perf start` | Clears earlier data and starts measuring |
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

Run `/sf perf start` before each one and `/sf perf report` after it, so figures
do not mix. Record the report and what you felt.

| Scenario | How | Read |
| --- | --- | --- |
| Login or reload | `/sf perf login`, then `/reload` | `login:database`, worst units |
| First and second Loot Logs open | Open Settings, then Loot Logs, close, open again | `frame after ui:...`, `page:...:build` and `:refresh` |
| Loot window | Toggle it open and closed several times | `ui:lootWindowToggle` |
| Start a session | As coordinator, with the raid grouped | `sync:StartSession`, `sync:BuildProfileSnapshot`, `codec:encode` |
| Joiner without the profile | A second client joins while you play | On the joiner: `recv:PROFILE_SNAPSHOT`, `codec:decode`, background job slices |
| Idle in raid, 5 minutes | Stand still, out of combat | `recv:SES_HEARTBEAT`, `sync:BroadcastSessionHeartbeat` |
| Trash with awards | Normal RC Loot Council awards and bonus rolls | `loot:TryAddRCLootCouncilAward`, `recv:NEW_LOG`, frame time `[combat]` |
| Boss encounter | A real pull | frame time `[encounter]` |
| Coordinator handover or reload | Take over, or `/reload` mid-raid | `sync:BackfillAutomaticBisOnPromotion`, `sync:TakeoverSession` |
| Reconnect behind | Join after missing part of a raid | `recv:AUTH_LOGS`, `loot:MergeLogTables` |

Also note, for each run:

- any hitch you noticed, and what you did just before it;
- whether abilities, camera turning or typing lagged;
- the frame rate shown by Ctrl+R before and during the action.

### Reading the report

- `PERF unit` lines are single calls, including what they call. `max` is the
  worst, `p99` the tail, `total` the sum, `first` the cold call.
- `PERF addon time per frame` sums the measured calls in each frame. Work outside
  the listed entry points, such as other timers, is not in it.
- `PERF frame time` is the client's own frame duration, split into encounter,
  combat and other. Loading screens are left out. A slow frame here is not by
  itself the addon's: compare with `PERF worst` and with a run where the addon is
  disabled.
- `PERF frame after ...` is the frame following a UI action, an approximation of
  how long the click took to show.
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

Each line reports the units of one scenario: a direct call, a timer callback (one
frame of a background job) or a delivered addon message. `worst` is the longest
single unit and is the figure that relates to a hitch. `total` is the CPU spent.

Not included: `C_EncodingUtil` encoding and decoding, item data, widgets,
consumables, the RC Loot Council child addon, the engine and garbage collection
behaviour of the client.

## Recorded baseline

Synthetic, not Retail: CPU milliseconds in plain Lua 5.1 on a shared 4-core
Linux container, one run per cell. `beta` is `e5a4eeae` (1.5.29), run with this
harness. Frame times and input response need the Retail probe.

Each cell is the **worst single unit (total)**.

Equal writer clocks:

| Scenario | 500 rows | 4,000 rows | 17,000 rows | 21,000 rows |
| --- | --- | --- | --- | --- |
| login | 5.2 (5.2) | 33 (33) | 162 (162) | 195 (195) |
| first UI data | 11 (11) | 71 (71) | 322 (322) | 425 (424) |
| repeat UI data | 11 (11) | 76 (76) | 317 (317) | 425 (425) |
| publish (first) | 0.8 (0.8) | 5.9 (5.9) | 32 (32) | 41 (42) |
| publish (repeat) | 0.6 (1.6) | 5.2 (13) | 30 (76) | 37 (95) |
| heartbeat (first) | 2.9 (4.3) | 22 (34) | 115 (185) | 147 (236) |
| heartbeat (next 3) | 3.0 (9.5) | 22 (74) | 121 (387) | 142 (471) |
| live awards x5 | 6.8 (74) | 32 (345) | 194 (2001) | 277 (2636) |
| first-time import | 114 (228) | 835 (1671) | 3874 (7748) | 4724 (9448) |
| import + live | 118 (337) | 848 (2503) | 3756 (11335) | 4864 (14707) |
| catch-up into profile | 110 (221) | 812 (1624) | 3704 (7409) | 5098 (10197) |
| BiS backfill | 101 (182) | 408 (860) | 2523 (4627) | 3289 (6027) |

One writer's clock an hour ahead:

| Scenario | 500 rows | 4,000 rows | 21,000 rows |
| --- | --- | --- | --- |
| login | 5.2 (5.2) | 33 (33) | 327 (326) |
| first UI data | 11 (11) | 69 (69) | 433 (433) |
| repeat UI data | 11 (11) | 71 (71) | 426 (426) |
| publish (first) | 0.7 (0.7) | 5.5 (5.5) | 43 (43) |
| publish (repeat) | 0.6 (1.5) | 4.8 (12) | 42 (115) |
| heartbeat (first) | 3.2 (4.8) | 22 (34) | 229 (330) |
| heartbeat (next 3) | 3.2 (10) | 23 (75) | 150 (502) |
| live awards x5 | 86 (969) | 34 (351) | 294 (2794) |
| first-time import | 119 (239) | 821 (1643) | 4974 (9948) |
| import + live | 117 (338) | 800 (2431) | 5270 (16402) |
| catch-up into profile | 114 (228) | 806 (1612) | 5219 (10439) |
| BiS backfill | 1141 (1221) | 411 (876) | 3416 (6371) |

Most single units grow with the stored history. A few cells depend heavily on
clock skew at 500 rows (live awards, BiS backfill).

With the import slicing of PR #513 (**worst / p95 unit (total)**, equal clocks).
The other scenarios match `beta` within run-to-run noise:

| Scenario | 500 rows | 4,000 rows | 17,000 rows | 21,000 rows |
| --- | --- | --- | --- | --- |
| first-time import | 2.8 / 2.2 (129) | 8.5 / 2.2 (956) | 42 / 2.2 (4309) | 53 / 2.2 (5368) |
| import + live | 58 / 3.1 (244) | 491 / 2.2 (1774) | 2279 / 2.2 (8400) | 3025 / 2.2 (10418) |

Run-to-run noise is large for long units. Three runs of catch-up at 21,000 skewed
rows gave 4.7 to 7.8 s for one tree. Repeat a measurement before reading a
difference below about 1.5 times as real.

No Retail measurements have been recorded yet.
