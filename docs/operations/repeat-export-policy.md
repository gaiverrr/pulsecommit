# Repeat Export Policy

Pulse Commit's "Export Now" button is intentionally **side-effecting on every tap**. There is no client-side dedup, no diff-based skip, and no cooldown.

## What every tap does

Every tap of Export Now (or any option from the long-press menu) produces:

- **GitHub:** one new commit. Every file the new snapshot produces (`summary.json`, `summary.md`, `samples/*.json`, `workouts/*.json`, `routes/*.gpx`) replaces the file at the same path in the day folder `YYYY-MM-DD/`. Nothing is deleted. A workout whose type changed, or a workout deleted from Health, keeps its old `workouts/<id>-<oldtype>.json` and `routes/<id>-<oldtype>.gpx` from the earlier export. `summary.json` is the authoritative list of the day's workouts. The commit message keeps the form `Pulse Commit · YYYY-MM-DD · ...`.
- **Telegram:** one new summary message + one new ZIP attachment. No dedup.
- **History:** one row per tap.

The commit history therefore shows the **progression** of a day's data as the user re-exports throughout the afternoon. This is intentional — users asked to see how their day evolved rather than collapse into a single end-of-day commit.

## Cursor advancement

Only the smart modes advance the cursor:

| Mode | Source | Advances cursor? |
|---|---|---|
| `.todayLive` | Smart default (PM) | Yes → `startOfDay(now)` |
| `.lastDayOnly` | Smart default (AM) | Yes → `startOfDay(now)` |
| `.incremental` | App Intent backfill | Yes → `startOfDay(now)` |
| `.lastNDays(N)` | Long-press → Last 7 / 30 days | **No** |
| `.range(from:to:)` | Long-press → Custom range | **No** |
| `.range(from:to:)` | Home → Send in the row for yesterday | **No** |

Backfill modes (`lastNDays`, `range`) are explicit one-shot operations and do not move the cursor — they are diagnostic / catch-up workflows, not the regular daily sync.

## Several destinations in one run

Each destination finishes the current day on its own. When one fails, the others still complete that day, then the run stops before the next day. History records the run as failed and lists only the days that were attempted. The cursor does not move.

## Yesterday on Home

The app keeps a small file with the result per day and destination address. It holds the day, the destination type, a SHA-256 fingerprint of the address, the state and the time of the first confirmation. It holds no address, token, category, metric or error text. The file is excluded from backup, keeps 60 days (older days are removed when the file is read) and is deleted by Reset all data. Rows, open questions and sends from before a reset are dropped. An export that is still running during a reset may finish, but adds nothing to the file. If the file cannot be deleted, the app ignores it from then on.

| State | Meaning |
|---|---|
| confirmed | The destination accepted the whole day. A day sent before it ended is marked partial and still counts as delivered. |
| failed | No part of the day can have become visible at the destination. |
| unknown | Some or all of the day may have arrived. Any doubt is recorded as unknown, and only a confirmation replaces it. |

Home shows a row such as `Yesterday · GitHub · not confirmed` when:

- yesterday is recorded as failed or unknown for the address configured now, or
- yesterday has no record, and one of the 7 days before it was confirmed for the same address before yesterday ended.

A new or changed address is not offered days it missed. The row can be dismissed for that day.

Nothing is sent without a tap. **Send** exports only the day in the row to only that destination, even after midnight, and does not move the cursor. The app checks the address and the state again just before the export; if either changed, it sends nothing, refreshes the row and says so. An open duplicate question stays valid after midnight and still means the day it names. A failed send returns to the row and never becomes an export to all destinations.

If consent is withdrawn while an export is being delivered, the app asks for consent again with the current categories and address. Allowing only restores the consent and refreshes the rows. Nothing is sent until the next tap. The answer to the duplicate question covers one send.

**Send** starts only after the day is saved as being sent. If the file cannot be written, nothing is sent and History has the reason. A regular export still runs in that case. The app then keeps the day and the address fingerprint in its preferences until the file can be written again, and treats that day as unknown. The next time Home checks the rows it tries to save that state, and shows no rows until it can.

For an unknown day the app asks first, because a repeat is visible:

- **GitHub:** one more commit. Files with the same names in the day folder are replaced.
- **Telegram:** a new summary message and a new ZIP, so the day may appear twice.
- **Webhook:** the whole day is posted again with a new idempotency key, because `summary.json` contains the time of the export. The endpoint may store it twice.

## Idempotency

There is none, by design. Repeat taps create repeat commits. If a user wants to avoid duplicates they should not tap the button.

## Future work (out of scope)

- A post-tap cooldown (e.g. 10 s) to prevent accidental double-tap spam.
- A skip-if-identical optimisation comparing the new snapshot against the most-recent commit tree.

Neither is shipping in v1.0.
