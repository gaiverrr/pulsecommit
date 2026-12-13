# Agent files in the GitHub export - design notes

Date: 2026-12-13, revised after two reviews of PR #118. Issue #111. Target: `release/1.2.0`. All example values are synthetic.

## What is written

With the GitHub setting "Agent files" on, the export keeps four files at the export root (the subdir when one is set):

| File | Content |
|---|---|
| `latest.json` | `schema_version`, `date`, `partial`, `path` (`<date>/summary.json`, relative to the export root), `generated_at`, `summary` (the same object as that day's `summary.json`) |
| `index.json` | `schema_version`, `generated_at`, `days`: one compact line per day with `date`, `timezone`, `partial`, `categories` (ids with a summary that day, sorted), `workouts` (count) |
| `daily.csv` | header plus one row per day, sorted by date, CRLF. 22 columns: README, "Agent files (GitHub)" |
| `README.md` | marker line, day counts, what to read first, layout, column table, reading rules |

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

The app makes one commit per exported day (`Orchestrator` calls `GitHubSink.deliver` once per day). The orchestrator tells run-aware sinks the number of days first (`RunAwareSink.beginRun(dayCount:)`).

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

Requests added by the setting: first day of a run 1 tree GET + 1 per subdir segment + up to 4 blob GETs; 3 or 4 blob POSTs in each commit that uploads the files; nothing in the other commits. The nightly one-day cost grows with history and is stated in the README.

## What the index covers

`index.json` and `daily.csv` list days exported while the setting was on. Earlier day folders are not read back. Exporting a range again fills them in. The README in the export shows the number of day folders next to the number of listed days.

All devices that write to one repository should run versions with the same major schema. A 1.2.0 device keeps what a newer 1.x device wrote, except for the day it exports itself.

## Setting

`pulse_commit.github.agent_files_enabled`. On for new installs, off after an update: the default is fixed when `preferences.seeded` flips on a fresh install (the same moment the 1.1.0 category defaults are seeded). Toggling it does not touch export consent: same destination, same categories, same data. Turning it off leaves the files in the repository as they are. Reset all data returns it to the new-install default.

## History note

Sinks may implement `SinkNoticeReporting.drainNotices()`. The notices are rows or entries left out of a file that is ours, and recovered days whose `summary.json` could not be read. A successful run stores them in its entry (`errorMessage`, `errorKind = "destinationNotice"`); History detail shows them under NOTE. A run that fails at a sink, or is interrupted by a consent change, appends the notices of days already committed to its failure text. No SwiftData schema change.

## MCP server

`mcp/` lists days from `YYYY-MM-DD` directories that hold a `summary.json`, so root files are never days and never fetched. `mcp/fixtures/export-v1/` holds the four files, generated by the app's builder. `mcp/test/agentFiles.test.ts` covers local, full-tree and truncated-tree modes, broken and misleading root files, and checks every metric cell of `daily.csv` and every `partial` and `timezone` against the server's own answers.
