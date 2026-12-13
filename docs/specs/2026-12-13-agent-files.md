# Agent files in the GitHub export - design notes

Date: 2026-12-13. Issue #111. Target: `release/1.2.0`. All example values are synthetic.

## What is written

With the GitHub setting "Agent files" on, each day commit also writes, at the export root (the subdir when one is set):

| File | Content |
|---|---|
| `latest.json` | `schema_version`, `date`, `path` (`<date>/summary.json`, relative to the export root), `generated_at`, `summary` (the same object as that day's `summary.json`) |
| `index.json` | `schema_version`, `generated_at`, `days`: one entry per day with `date`, `partial`, `categories` (ids with a summary that day, sorted), `workouts` (count). One compact line per day |
| `daily.csv` | header plus one row per day, sorted by date. Columns: README, "Agent files (GitHub)" |
| `README.md` | marker line, layout, column table, reading rules, date span |

`schema_version` stays `"1.0"`. `generated_at` in `latest.json` and `index.json` is the `generated_at` of the day that was just exported, not a clock reading, so the same input gives the same bytes. `partial` uses the MCP server's rule: `generated_at` earlier than the end of the local day in the summary timezone.

`summary.json`, the Telegram ZIP and the webhook payload are unchanged: the files are built inside the GitHub sink, not by `SnapshotFileSetBuilder`.

## Commit model and merge

The app makes one commit per exported day (`Orchestrator` calls `GitHubSink.deliver` once per day; a 7-day run is 7 commits). The agent files ride in each of those commits, so every commit is consistent on its own and a run that fails on day 4 leaves days 1 to 3 indexed.

Per commit attempt:

1. The parent commit and its tree sha are known (existing flow).
2. Existing state comes from the parent tree, never from the branch name (a read by ref can be stale right after a write): `GET git/trees/<sha>`, one more per subdir segment, then `GET git/blobs/<sha>` for `index.json`, `daily.csv` and `README.md` when they exist.
3. `AgentFilesState.load` parses them. Rows and entries for other days are kept as they are (CSV rows byte for byte); the exported day is replaced; output is sorted by date.
4. The four files join the day's files in the same tree and commit.

A 422 (ref moved) retry repeats steps 1 to 4 against the new parent, so another writer's rows are kept.

### Request budget

The sink keeps the merged state in memory next to the sha it pushed last. When the next day's parent is that commit, step 2 is skipped.

| | Extra GET | Extra blob POST |
|---|---|---|
| First day of a run | 1 tree + 1 per subdir segment + up to 3 blobs | 3 or 4 |
| Each further day of the run | 0 | 3 or 4 |

Blob uploads run four at a time with the day's own files. `index.json` and `daily.csv` are uploaded whole on every commit: about 300 bytes and 75 bytes per exported day with all categories on, so roughly 135 KB a year together. A 30-day backfill into a repository with a year of history uploads about 5 MB more than without the setting. That is the cost of keeping every commit consistent; writing the files only in the last commit of a run was rejected because the sink is called per day and a failed run would leave committed days unindexed.

## Three read outcomes

| Outcome | Behaviour |
|---|---|
| File absent | start empty, no note |
| File present but not ours (`index.json`: not an object with `schema_version` 1.x and well-formed `days`; `daily.csv`: header differs from the fixed header, a row has another field count, a bad or repeated date, or a quote) or not UTF-8 | replaced; the History entry of that successful run carries a note |
| HTTP error, truncated listing or undecodable blob while reading | the run fails before any blob, tree or commit is created; a transient error must not wipe the index |

A build failure throws before the commit as well.

`README.md` differs: with an empty subdir the export root is the repository root, where a user's own README may live. The app writes `README.md` only when the file is absent or starts with `<!-- pulsecommit:agent-files -->`. Otherwise it is left unchanged, without a note: nothing was replaced, and a repository root with its own README is a normal setup that would otherwise get a note on every nightly run. The toggle caption and the README state the rule.

## latest.json

`latest.json` is written only when the exported day is not older than the newest known day: day folders in the parent tree, `index.json` entries and `daily.csv` rows. Using the folder names means an older re-export cannot pull `latest.json` back even when the setting was turned on after years of exports, or right after a foreign `index.json` was replaced.

## What the index covers

`index.json` and `daily.csv` list days exported while the setting was on. Earlier day folders are not read back (one blob read per day would not fit an App Intents run). Exporting a range again fills them in. The README in the export states this.

## Setting

`pulse_commit.github.agent_files_enabled`. On for new installs, off after an update: the default is fixed when `preferences.seeded` flips on a fresh install (the same moment the 1.1.0 category defaults are seeded); an install that already has `seeded` and no stored value reads off. Toggling it does not touch export consent: same destination, same categories, same data. Reset all data returns it to the new-install default.

## History note

Sinks may implement `SinkNoticeReporting.drainNotices()`. After a successful run the orchestrator stores the joined notices in the success entry (`errorMessage`, `errorKind = "destinationNotice"`); History detail shows them under NOTE. No SwiftData schema change. When a later day of the same run fails at a sink, the notes of the days already committed are appended to the failure text, so a replaced file is never silent.

## MCP server

`mcp/` lists days from `YYYY-MM-DD` directories that hold a `summary.json`, so root files are never days and never fetched. `mcp/fixtures/export-v1/` now holds the four files, generated by the app's builder; `mcp/test/agentFiles.test.ts` covers local, full-tree and truncated-tree modes, including broken and misleading root files.
