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

SYNTHETIC_RESULTS

No Retail measurements have been recorded yet.
