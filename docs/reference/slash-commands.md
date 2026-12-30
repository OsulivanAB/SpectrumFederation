# Slash Command Reference

Most commands lowercase the entire command line. Commands are therefore case-insensitive, but profile-name arguments are also lowercased before lookup. Use a profile ID when a profile's displayed name contains capital letters. `/sf trade` is the exception for item arguments: it preserves item-link casing so bag matching stays exact.

## Settings and help

| Command | Result |
| --- | --- |
| `/sf` | Toggle the standalone settings window. The first open in a session starts on General. Later toggles restore this session's category and tab. |
| `/sf help` | Print all registered commands and short descriptions. |

## Profile commands

| Command | Result |
| --- | --- |
| `/sf profiles` | List local loot profiles, their IDs, and the active profile. |
| `/sf activeprofile` | Show metadata and member/log counts for the active profile. |
| `/sf createprofile <name>` | Create a profile and make it active. |
| `/sf switchprofile <name-or-id>` | Select a profile by exact name or stable ID. |
| `/sf deleteprofile <name-or-id>` | Delete a local profile. If it was active, clear the active selection. |

Profile names may contain spaces. Profiles created by slash command receive a lowercase name because of command normalization.

## Loot Helper and sync

| Command | Result |
| --- | --- |
| `/sf loot` | Enable Loot Helper if needed and show the roster window. Reopens a window closed with X. Does not toggle a visible window off. Eligibility rules still apply. |
| `/sf loot session start` | Start a sync session for the active profile. Requires a party or raid and profile-admin permission. Denied while Preview as Non-Admin is active. |
| `/sf loot session end` | End the active session. Only its coordinator can end it explicitly. Denied while Preview as Non-Admin is active. |
| `/sf loot sync` | Ask the current coordinator to compare and catch up this client. Not available to the coordinator. |

Any other text after `/sf loot` currently performs the same default action as `/sf loot`; it does not produce a subcommand error.

## Preview as Non-Admin

| Command | Result |
| --- | --- |
| `/sf impersonate` | Print whether Preview as Non-Admin is on and the usage line. Does not toggle. |
| `/sf impersonate status` | Print the same status summary. Does not toggle. |
| `/sf impersonate on` | Preview the active profile as a non-admin on this client. Requires a canonical admin of the active profile. |
| `/sf impersonate off` | End the local preview. Always safe if it is already off. |

Unsupported arguments such as `admin` or `as-admin` are rejected. This command never grants admin or owner authority. Other clients still see your real role. Switching, clearing, deleting, or resetting the active profile, losing admin on it, or `/reload` ends the preview.

## Raid Check

| Command | Aliases | Result |
| --- | --- | --- |
| `/sf raidcheck pre` | `pre-raid`, `preraid` | Run a non-awarding preparation check. |
| `/sf raidcheck raid` | `start`, no argument | Run the awarding Raid Check. |

Both modes require an active profile and profile-admin permission. Entering another argument prints the supported syntax.

## Trade Assistant

| Command | Result |
| --- | --- |
| `/sf trade` | Open the Trade Assistant window. Closing the window with X hides only the UI; the queue remains until reload/logout or manual removal. |
| `/sf trade [item link] [quantity]` | Add the item to the runtime trade queue for every other online raid member. Quantity defaults to 1. Repeating the command adds more item entries; each player still appears once and receives the queued items that fit in the trade window. |

Names are green when the player is in trade range and red when they are not. Click a name to open a trade and prefill the queued items, or click the row X to remove that player. A successfully completed trade settles the accepted item quantities, including manual edits made before accepting; the player is removed once nothing remains queued. If the trade window cannot hold every queued entry, unoffered entries stay queued unless they are added manually. The queue is runtime-only and is lost on reload.

## Addon versions

| Command | Result |
| --- | --- |
| `/sf version` | Open a resizable window listing current raid or party members and the Spectrum Federation version each one is running. Players who do not respond receive a red X. |

The window remembers its size and position, and it can be closed with the title-bar X. Use the command again to refresh the list. Solo players see only themselves.

## Debugging

| Command | Aliases | Result |
| --- | --- | --- |
| `/sf debug on` | `enable` | Enable diagnostic logging. |
| `/sf debug off` | `disable` | Disable diagnostic logging. |
| `/sf debug show` | `logs`, no argument | Open the Debugging category. |
| `/sf debug clear` | — | Remove all diagnostic entries. |

Debug logs are not Loot Logs and clearing them does not change profile history.

## Sync diagnostics

`/sflhsync` and `/lhsync` are equivalent low-level diagnostic commands. They are not listed by `/sf help`.

| Command | Result |
| --- | --- |
| `/sflhsync` | Print the current sync/session status. |
| `/sflhsync status` | Print the same status summary. |
| `/sflhsync requests` | List outstanding sync requests. Alias: `req`. |
| `/sflhsync metrics [text]` | Print sync counters, gauges, and statistics, optionally filtered by text. |
| `/sflhsync help` | Print the diagnostic command list. Alias: `?`. |

These commands inspect state; they do not start, stop, or repair a session.

## Cursed Surge Tracker diagnostics

`/sfcst` and `/sfcursedsurge` are equivalent opt-in diagnostic commands for the Cursed Surge Tracker child addon. `/sf cst` registers the same dump through the parent slash dispatcher when Spectrum Federation is loaded.

| Command | Result |
| --- | --- |
| `/sfcst` | Print zone, map, schedule, ring, and timer state for the five Curse Surge locations. |
| `/sfcst status` | Print the same dump. Aliases: `debug`, `dump`. |
| `/sfcst help` | Print the diagnostic command list. Alias: `?`. |

These commands inspect state; they do not enable or disable the tracker. Use WoW's AddOns checkbox to toggle the child addon.

## Unknown commands

An unknown top-level command prints an error and points to `/sf help`. Command execution is protected so a handler error is reported instead of stopping the entire slash-command dispatcher.

## Developer

`/sf help` does not list these.

| Command | Result |
| --- | --- |
| `/sf perf start`, `stop`, `report`, `reset`, `login` | Opt-in performance measurement. Off unless started. See [Performance measurement](../development/performance.md). |
