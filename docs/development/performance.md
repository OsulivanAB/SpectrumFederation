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

No Retail measurements have been recorded yet.
