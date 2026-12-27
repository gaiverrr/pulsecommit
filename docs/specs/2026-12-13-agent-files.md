# Agent files in the GitHub export - design notes

Date: 2026-12-13, revised after two reviews of PR #118. Issue #111. Target: `release/1.2.0`. All example values are synthetic.

## What is written

With the GitHub setting "Agent files" on, the export keeps four files at the export root (the subdir when one is set):

| File | Content |
|---|---|
| `latest.json` | `schema_version`, `date`, `partial`, `path` (`<date>/summary.json`, relative to the export root), `generated_at`, `summary` (the same object as that day's `summary.json`) |
| `index.json` | `schema_version`, `generated_at`, `days`: one compact line per day with `date`, `timezone`, `partial`, `categories` (ids with a summary that day, sorted), `workouts` (count) |
| `daily.csv` | header plus one row per day, sorted by date, CRLF. 22 columns: [Agent files](../reference/agent-files.md) |
| `README.md` | marker line, day counts, what to read first, layout, column table, reading rules |

Since issue #114 the same setting also keeps `weekly/<ISO week>.json` and `.md`; see "Weekly digest" below.

`schema_version` stays `"1.0"`. `partial` uses the MCP server's rule: `generated_at` earlier than the end of the local day in the summary timezone. `generated_at` is taken from the exported day, not from a second clock.

Every value comes from the bytes of that day's `summary.json` (`AgentDayRecord(summaryJSON:)`), so a row built during the export and a row rebuilt later from the committed file are the same bytes. `summary.json`, the Telegram ZIP and the webhook payload are unchanged: the files are built inside the GitHub sink, not by `SnapshotFileSetBuilder`.

## Column set

Frozen at 1.2.0: `date`, `partial`, `steps_count`, `active_energy_kcal`, `resting_energy_kcal`, `energy_intake_kcal`, `walk_run_distance_km`, `exercise_min`, `stand_time_h`, `daylight_min`, `sleep_min`, `sleep_deep_min`, `sleep_core_min`, `sleep_rem_min`, `sleep_awake_min`, `resting_hr_bpm`, `hrv_sdnn_ms`, `respiratory_rate_breaths_per_min`, `weight_kg`, `vo2_max_ml_per_kg_min`, `workouts_count`, `workouts_min`. The header is ASCII. Later versions add columns only at the end.

## Files that are already there

Nothing that the app did not write is replaced.

| Found in the export folder | Behaviour |
|---|---|
| File absent | start empty |
| `index.json`, `daily.csv` or `latest.json` that is not ours: not UTF-8 or not JSON, no `schema_version`, no `days`, a CSV header that does not start with the fixed header on a field boundary, a file larger than 32 MiB, a folder with that name, or the same name in another letter case | the run stops before any blob, tree or commit of that day. The message names the file and the ways out: move or rename it, change Subdir, turn Agent files off |
| Ours with another major `schema_version` | the run stops the same way; the message asks to update the app or turn the setting off |
| Ours from a newer 1.x version | merged, never wiped: a CSV header that starts with the fixed header is kept as it is, other rows stay byte for byte, this day's row gets empty cells for the unknown columns; index day entries keep unknown keys (each entry is carried as serialized JSON with sorted keys); `schema_version` of `index.json` is never lowered (minors compare as numbers) |
| Ours with damaged rows | a CSV row is kept as it is when its first field is a valid, unique calendar date, whatever its field count; blank lines are skipped; rows and index entries with a missing, invalid or repeated date are left out and the History entry of that run carries a note with the count. If the header is ours and there are rows but none has a valid date (a spreadsheet saved the file with its own date format), the run stops as for a foreign file |
| HTTP error, truncated listing or undecodable blob while reading | the day is not committed; a transient error must not cost the index |

Not carried over: unknown top-level keys of `index.json` (the app cannot keep a derived value correct), and `latest.json` as a whole, which is regenerated for the newest day at this version's `schema_version`, like `summary.json` itself.

`README.md`: written only when the folder has no README or its `README.md` starts with `<!-- pulsecommit:agent-files -->`. Any other blob named `readme` or `readme.<ext>`, in any letter case, counts as the user's README: it is left unchanged, no note, and the app writes none of its own.

## latest.json

Written when the exported day is the newest known day (day folders in the parent tree, index entries, CSV rows). An older re-export leaves it alone. If the existing file names a day older than the newest day folder (the setting was off for a while) and an older day is exported, the file is removed in the same tree (`"sha": null`), so it never claims to be the newest day while it is not. The README says what to read when it is absent.

## Commit model, merge and upload cost

The app makes one commit per exported day (`Orchestrator` calls `GitHubSink.deliver` once per day). The orchestrator tells run-aware sinks the local day keys of the run first (`RunAwareSink.beginRun(days:)`; until the weekly digest it was only their number).

- One-day run: the four files are in the day's commit.
- Multi-day run: the files are uploaded once, in the commit of the last day, and earlier whenever 30 days are waiting (days of this run plus days recovered from an earlier run). The other day commits carry day files only, exactly as with the setting off. No commit lists a day that is not in that commit or an earlier one.
- First delivery of a run always reads the existing files, so a foreign file stops the run before its first commit.
- Existing state comes from the parent commit's tree by sha, never by branch name: one tree GET, one more per subdir segment, then up to four blob GETs in parallel. The sink carries the merged state next to the sha it pushed last, so later days read nothing. A 422 (ref moved) drops that cache and re-reads against the new parent; days waiting for upload are kept apart from it.
- A run that stops early: before each day commit whose files are deferred, the day's date is saved in `UserDefaults`, bound to owner, repo, branch and subdir (dates only, cleared by Reset all data). The next run with the setting on reads `<date>/summary.json` of each saved date from the repository (one tree GET and one blob GET per date, at most 4 dates at a time), rebuilds the rows and uploads them with its own files. The lookup is repeated on every fresh read of the repository, so a first read from a stale parent followed by a 422 retry still finds the folder. The store is emptied only by a commit that uploaded the files: each saved date was then merged in that commit or was absent from the tree it was built on. A day exported in the same commit always wins over its recovered copy. A saved date whose folder has no readable `summary.json` is not listed and the run carries a note naming the day.
- The store is `UserDefaults`. A process killed right after the write can in rare cases lose it; the day is then committed but not listed until it is exported again. The dates are local to the iPhone: another device does not catch up for it.

`index.json` and `daily.csv` are uploaded whole. Measured on the fixture with all categories on: 315 and 80 bytes per listed day; blobs travel base64, so a third more.

| Case | Per-day writes (first revision) | Now |
|---|---|---|
| One-day export, 1 year of history | 190 KiB up | same |
| One-day export, 3 years of history | 565 KiB up | same |
| 30-day run, 1 year of history | 6.0 MB up | 0.21 MB |
| 30-day run, 3 years of history | 17.5 MB up | 0.59 MB |
| 365-day backfill, empty index | 35 MB up | 1.4 MB |
| 365-day re-export, 3 years of history | 210 MB up | 7.5 MB |

Requests added by the setting: first day of a run 1 tree GET + 1 per subdir segment + up to 4 blob GETs; 3 or 4 blob POSTs in each commit that uploads the files; nothing in the other commits. The nightly one-day cost grows with history and is stated in [Agent files](../reference/agent-files.md).

## What the index covers

`index.json` and `daily.csv` list days exported while the setting was on. Earlier day folders are not read back. Exporting a range again fills them in. The README in the export shows the number of day folders next to the number of listed days.

All devices that write to one repository should run versions with the same major schema. A 1.2.0 device keeps what a newer 1.x device wrote, except for the day it exports itself.

## Setting

`pulse_commit.github.agent_files_enabled`. On for new installs, off after an update: the default is fixed when `preferences.seeded` flips on a fresh install (the same moment the 1.1.0 category defaults are seeded). Toggling it does not touch export consent: same destination, same categories, same data. Turning it off leaves the files in the repository as they are. Reset all data returns it to the new-install default.

## History note

Sinks may implement `SinkNoticeReporting.drainNotices()`. The notices are rows or entries left out of a file that is ours, and recovered days whose `summary.json` could not be read. A successful run stores them in its entry (`errorMessage`, `errorKind = "destinationNotice"`); History detail shows them under NOTE. A run that fails at a sink, or is interrupted by a consent change, appends the notices of days already committed to its failure text. No SwiftData schema change.

## Weekly digest

Issue #114, added 2026-12-14. Same setting, same rules as the four files above.

### Files

`weekly/<ISO year>-W<ww>.json` and `weekly/<ISO year>-W<ww>.md` at the export root (inside the subdir when one is set). Weeks are ISO 8601: Monday to Sunday, named by the week-year, so 2026-12-28 to 2027-01-03 is `2026-W53` and 2027-01-04 starts `2027-W01`. The week of a day comes from its day key (the local export day, the folder name) with plain calendar arithmetic; no instant and no device timezone is involved.

```json
{
  "schema_version": "1.0",
  "week": "2026-W20",
  "start_date": "2026-05-11",
  "end_date": "2026-05-17",
  "generated_at": "2026-05-14T16:30:00Z",
  "partial": true,
  "days": ["2026-05-11", "2026-05-12", "2026-05-13", "2026-05-14"],
  "missing_days": ["2026-05-15", "2026-05-16", "2026-05-17"],
  "partial_days": ["2026-05-14"],
  "previous_week": "2026-W19",
  "metrics": {
    "steps_count": {"unit": "count", "value_days": 4, "mean": 5332, "min": 4428, "max": 6336, "previous_value_days": 6, "previous_mean": 6511, "change": -1179}
  },
  "workouts": [
    {"date": "2026-05-12", "type": "outdoor_run", "duration_minutes": 38, "distance_km": 6.2}
  ],
  "workout_totals": [
    {"type": "outdoor_run", "count": 1, "duration_minutes": 38, "distance_km": 6.2}
  ]
}
```

- `metrics` uses the `daily.csv` column names and units, for the 18 metric columns (`steps_count` to `vo2_max_ml_per_kg_min`). `workouts_count` and `workouts_min` are not there: the workouts list and totals carry that. Sleep averages are the `mean` of the five `sleep_*` columns; there is no second sleep object.
- `value_days` counts the days of the week with a value; the top-level `days` lists the dates. A day without one is left out of `mean`, `min` and `max`. A metric without any value that week is absent. Nothing is ever 0 because it was missing.
- `previous_week`, `previous_value_days`, `previous_mean` and `change` are present only when `daily.csv` has a row for the week before and, per metric, a value in it. `change` is this week's printed mean minus the printed previous mean.
- A day in `partial_days` is in the means with its totals so far. Leaving it out would be the cleaner number, but the current week's file would then lag a day behind `daily.csv`.
- `workouts` lists every workout of the listed days in day order: `date`, `type`, `duration_minutes`, `distance_km` (absent when the workout has none). `workout_totals` has one entry per type, sorted by type: `count`, `duration_minutes`, and `distance_km` when at least one workout of the type has a distance. As in `daily.csv`, no workouts and Workouts off look the same.
- `partial` is true when fewer than 7 days of the week are listed or a listed day is partial. It is computed from the rows, never from the clock, so a week that ended with a day that was never exported stays partial; `missing_days` and `partial_days` say why.
- `generated_at` is the `generated_at` of the newest listed day of the week. No second clock: the same repository content gives the same bytes. When that day's `summary.json` cannot be read, `generated_at` is left out rather than taken from another day.
- The JSON text is written by hand in a fixed key order (like `index.json`), one line per metric and per workout.

The `.md` starts with `<!-- pulsecommit:weekly -->`, then a heading, one status line, one table row per metric with data (`Mean`, `Min`, `Max`, `Days`, and `Change` when there is a previous week), the workout totals and the first 8 workouts; more are counted and left to the `.json`. With all 18 metrics, a change column and 4 workouts it stays under 1.5 KB (tested); with 21 workouts under 2 KB. The fixture weeks are 1.1 to 1.3 KB (1,065 to 1,319 bytes).

The status line gives the days with data out of 7, the missing dates, the partial dates ("Not final, in the means as exported"), "Complete week." for 7 final days, and with a previous week "Change: mean minus the 2026-W19 mean (6 days listed there)." There is no "Partial week" wording: a finished week with a gap would keep it for good.

### Numbers

Every value is taken from the `daily.csv` cell of that day, for the days of the current run too, so a digest built during an export and one rebuilt from the repository are the same bytes. The cell is the `summary.json` value digit for digit; the export holds no finer value, so this is what "unrounded" resolves to. `min`, `max` and workout distances are printed exactly like a `daily.csv` cell. `mean`, `previous_mean`, `change` and total distances are rounded to 2 decimals, half away from zero, then printed the same way (`.` decimal separator, no exponent, no trailing zeros). `change` is the difference of the two rounded means, rounded again, so it always equals the difference of the two printed means; it can differ by 0.01 from the difference of the unrounded means.

Rows are read defensively: by position under the fixed header, so extra columns of a newer 1.x header are ignored; a short row or anything that is not a plain decimal number is missing data for that cell. A row that contains a double quote gives no metric value at all: a quoted cell can hold a comma (a spreadsheet saved `"4,34"`), which shifts every later column.

### Where the data of a week comes from

| Needed | Source | Requests |
|---|---|---|
| Metric values and `partial` of every listed day, this week and the week before | merged `daily.csv` rows, already in memory | 0 |
| Workouts and `generated_at` of days exported in this run, and of days recovered from an earlier run | their records | 0 |
| Workouts of the other listed days, `generated_at` when the newest listed day is not in the run | the existing `weekly/<week>.json`, which is read anyway for the ownership check | 0 more |
| The same, when that file is absent, does not list the day, or its workouts for the day do not add up to the row's `workouts_min` | `<day>/summary.json` | 1 tree GET + 1 blob GET per such day, 4 at a time |

Rejected: reading the other six `summary.json` files on every export (up to 12 requests inside an App Intent every evening) and adding workout columns to the frozen `daily.csv` header. The week file read costs nothing extra because the foreign-file rule needs it.

A day whose row and committed `summary.json` disagree about `workouts_min` (the day was exported again with the setting off) is read back on every export of its week, 2 requests, until it is exported again with the setting on.

If a `summary.json` that has to be read cannot be read as a Pulse Commit summary, the week is still written without that day's workouts and the History entry carries a note naming the day. A `daily.csv` row whose day folder is gone gets its own note (no day folder) and costs no request. A day is named at most once per run, however many upload commits the run makes.

### Which weeks a run writes

Every ISO week that holds a day of the run, and the weeks of days recovered from the pending store. A re-export of one old day rewrites that week only. The files go into the same commit as `index.json` and `daily.csv`: with the day in a one-day run, with the last day and every 30 waiting days in a multi-day run. A week file therefore never lists a day that is not committed. In a run longer than 30 days a week that straddles an upload is written twice.

`change` is as of the last write of the file. After a later re-export of a day in the week before, the next week's file keeps the old `previous_mean` until one of its own days is exported again. The exported README says so and points at the two `mean` values.

### Request cost per export

On top of the four files (first delivery: 1 tree GET per folder level and up to 4 blob GETs; 3 or 4 blob POSTs per upload).

| Case | Reads | Writes |
|---|---|---|
| One-day export, first day of its week | 1 tree GET for `weekly/` (0 while the folder does not exist) | 2 blob POSTs |
| One-day export, week file exists | 1 tree GET + 2 blob GETs | 2 blob POSTs |
| 30-day run, first backfill (5 or 6 ISO weeks) | 1 tree GET at most | 10 or 12 blob POSTs in the upload commit |
| 30-day run over days exported before | 1 tree GET + 10 or 12 blob GETs at the first delivery, 4 at a time | 10 or 12 blob POSTs in the upload commit |
| 365-day re-export (53 ISO weeks) | 1 tree GET + up to 106 blob GETs at the first delivery, 4 at a time | 2 per week of each 30-day upload, about 130 blob POSTs over the run |
| Any day commit of a multi-day run that does not upload the files | 0 | 0 |
| A listed day the week file does not describe | + 1 tree GET + 1 blob GET per day | - |

A week `.json` is 2.3 to 3.7 KB in the fixture and a `.md` 1.1 to 1.3 KB, so the upload size does not grow with history.

### Files that are already there

| Found | Behaviour |
|---|---|
| `weekly` at the export root that is not a folder, or the name in another letter case (file or folder) | the run stops before any blob, tree or commit, like a foreign `index.json` |
| `weekly/<week>.json` of a week the run writes that is not JSON, has no `schema_version`, or whose `week` is not the file name | the run stops; the message names the file |
| The same file with another major `schema_version` | the run stops and asks to update the app or turn the setting off |
| `weekly/<week>.md` of a week the run writes that does not start with the marker line | the run stops |
| Either name in another letter case, as a folder, or larger than 1 MiB | the run stops without downloading it |
| Ours from a newer 1.x version | read for its `days`, `generated_at` and `workouts`; rewritten whole at this version, like `latest.json`: unknown keys are not carried, because every value in the file is derived |
| Any other file in `weekly/`, and week files of weeks the run does not write | not read, not changed |
| HTTP error or undecodable blob while reading | the day is not committed. A blob GET that gets a 5xx is tried again twice, after 0.2 s and 0.6 s, before that |

The message for a foreign `weekly` name adds that the weekly folder name is reserved for Agent files.

The orchestrator now passes the local day keys of the run to run-aware sinks (`RunAwareSink.beginRun(days:)`, replacing `beginRun(dayCount:)`), so the sink checks the week files of the whole run in its first delivery and a foreign one stops the run before its first commit. The count-only `beginRun(dayCount:)` is internal and used by tests only; such a caller gets the check when the week is reached; days committed before that wait in the pending store as usual.

A 422 (ref moved) drops the checked weeks together with the rest of the carried state; they are read again against the new parent.

### Not done

No backfill of weeks whose days were exported before 1.2.0 or with the setting off: a week file appears when one of its days is exported with the setting on, and covers the days listed in `daily.csv`. No monthly digest, no charts (out of scope in the issue).

## MCP server

`mcp/` lists days from `YYYY-MM-DD` directories that hold a `summary.json`, so root files are never days and never fetched. `mcp/fixtures/export-v1/` holds the four files, generated by the app's builder. `mcp/test/agentFiles.test.ts` covers local, full-tree and truncated-tree modes, broken and misleading root files, and checks every metric cell of `daily.csv` and every `partial` and `timezone` against the server's own answers.

`weekly/` is not a `YYYY-MM-DD` directory, so the server never lists it, never descends into it and never fetches a file from it. The fixture holds the three weeks of its 13 days (`2026-W18` to `2026-W20`), generated by the app's builder. The same test file checks all three modes with the folder present, removed, and filled with broken files and a day-named subfolder, compares the request counts with and without the folder, and checks the fixture's weekly means against `get_daily_metrics`.
