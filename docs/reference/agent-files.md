# Agent files (GitHub)

Needs Pulse Commit 1.2.0 or later.

With **Agent files** on (Destinations → GitHub), an export also keeps up to four files and a `weekly` folder next to the day folders:

```
latest.json    newest day exported with Agent files on: schema_version, date, partial, path, generated_at, summary
index.json     schema_version, generated_at, days[]: date, timezone, partial, categories, workouts
daily.csv      one row per listed day, sorted by date
README.md      what to read first, layout, units and reading rules, with day counts
weekly/2026-W20.json   one ISO week: per metric mean, min, max, days with data, change; workouts; totals by type
weekly/2026-W20.md     the same week as text, 1 to 2 KB
```

An agent or a spreadsheet reads one file instead of walking the tree. The setting is on for new installs and off after an update until you turn it on. It adds no data: the same destination, the same categories, values already in `summary.json`. Telegram and the webhook are unchanged. Turning it off leaves the files as they are; they are then out of date.

A one-day export writes them in the day's commit, with the digest of that day's week. A multi-day export writes them once, in the commit of its last day, and whenever 30 days are waiting in a longer run. If such a run stops early, the next export from the same iPhone with the setting on adds the missing days from the `summary.json` files already in the repository.

`daily.csv` is RFC 4180 (CRLF line breaks, comma separated), `.` decimal separator, units in the column names. An empty cell is missing data, never 0. The column set is fixed; later versions only add columns at the end.

| Column | Unit | From `summary.json` |
|---|---|---|
| `date` | local day, YYYY-MM-DD | `date` |
| `partial` | true or false | `generated_at` before the end of the local day |
| `steps_count` | count | `metrics.steps.total` |
| `active_energy_kcal` | kcal | `metrics.active_energy.total` |
| `resting_energy_kcal` | kcal | `metrics.basal_energy.total` |
| `energy_intake_kcal` | kcal | `metrics.nutrition.energy_kcal` |
| `walk_run_distance_km` | km | `metrics.distance_walking_running.total` |
| `exercise_min` | min | `metrics.activity_rings.exercise_minutes` |
| `stand_time_h` | h | `metrics.activity_rings.stand_hours` |
| `daylight_min` | min | `metrics.time_in_daylight.total` |
| `sleep_min` | min | `metrics.sleep.duration_minutes` |
| `sleep_deep_min` | min | `metrics.sleep.stage_deep` |
| `sleep_core_min` | min | `metrics.sleep.stage_core` |
| `sleep_rem_min` | min | `metrics.sleep.stage_rem` |
| `sleep_awake_min` | min | `metrics.sleep.stage_awake` |
| `resting_hr_bpm` | bpm | `metrics.resting_heart_rate.value` |
| `hrv_sdnn_ms` | ms | `metrics.hrv_sdnn.avg` |
| `respiratory_rate_breaths_per_min` | breaths/min | `metrics.respiratory_rate.sleep_avg` |
| `weight_kg` | kg | `metrics.body_mass.value` |
| `vo2_max_ml_per_kg_min` | ml/kg·min | `metrics.vo2_max.value` |
| `workouts_count` | workouts | `metrics.workouts.count` |
| `workouts_min` | min | sum of `workouts[].duration_minutes` |

Rules:

- `index.json` and `daily.csv` are merged, not appended: the app reads the current files from the repository, replaces the rows for the exported days, keeps the rest byte for byte and sorts by date. Exporting a day again gives the same `daily.csv` row, apart from `partial`; `generated_at` in `index.json` and `latest.json` is the time of the export.
- They list the days exported while Agent files was on. Days exported before that have a folder but no row until you export them again (Home → period, or the Backfill Range shortcut). The README in the export shows both counts.
- `latest.json` never moves backwards: exporting an older day leaves it alone. If it names a day older than the newest day folder (the setting was off for a while) and you export an older day, it is removed until the newest day is exported again.
- `walk_run_distance_km` is walking and running only. `stand_time_h` is minutes of standing divided by 60, not the Stand ring's hour count. `sleep_min` is time asleep; `sleep_awake_min` is not included.
- `vo2_max_ml_per_kg_min` and `weight_kg` are measurements taken that day. The carried-forward VO2 max and the baselines stay in `summary.json`.
- `workouts_count` and `workouts_min` are empty, and `workouts` in `index.json` is 0, on a day without workouts and on a day when Workouts was off or unreadable. The export cannot tell these apart.
- `weekly/` holds one digest per ISO 8601 week (Monday to Sunday, named by the week-year: 2027-01-01 is in `2026-W53`), for every week with a day exported while Agent files was on. It is built from the `daily.csv` rows of the week and uses the same column names. A metric's `value_days` is the number of days with a value; a missing day is left out of the mean, never counted as 0. `partial` is true while fewer than 7 days are listed or a listed day is partial; `missing_days` and `partial_days` name them. A day in `partial_days` is in the means with its totals so far. `generated_at` is that of the newest listed day (absent when its `summary.json` cannot be read), so exporting the same data again gives the same bytes.
- `change` is the week's mean minus the mean of the week before (`previous_mean`), as printed, when `daily.csv` has rows for it. The two means can cover different numbers of days (`value_days`, `previous_value_days`). A week file is rewritten only when one of its own days is exported: after re-exporting a day of the week before, compare the two files' `mean` values instead.
- The `.md` lists at most 8 workouts and says how many more are in the `.json`.
- A file in `weekly/` named like a week the export is about to write, but not written by Pulse Commit (also under another letter case), stops the export like the three files below. So does a file named `weekly`. Other files in the folder are left alone.
- Nothing of yours is replaced. If the export folder already has an `index.json`, `daily.csv` or `latest.json` that Pulse Commit did not write (also under another letter case), or one with another major `schema_version`, the export stops before the commit and History names the file. Move or rename it, change Subdir, or turn Agent files off. A `README` you wrote, under any extension, is left unchanged and Pulse Commit then writes no README of its own.
- A file written by a newer 1.x version is kept: extra columns and extra keys of other days survive, and `schema_version` is never lowered. Rows or entries with a missing, invalid or repeated date are left out, and History shows a note on that run.
- Spreadsheets: with a decimal-comma system locale, import with locale English (United States) and delimiter comma. Do not save `daily.csv` back from a spreadsheet: with reformatted dates the export stops until the file is moved. To recover, restore `daily.csv` from the commit before the edit.
- If the files cannot be read from GitHub, the day is not committed. Turning Agent files off exports without them.
- Requests: the weekly digest adds one folder listing and two small file reads to a one-day export, and two uploads of 1 to 4 KB per written week.
- Upload size: `index.json` is about 315 bytes and `daily.csv` about 80 bytes per listed day with all categories on, sent whole (base64, so a third more) each time they are written. With three years of history that is about 580 KB per export, one-day or multi-day.

The `mcp/` server does not read these files or the `weekly` folder. Design notes: [docs/specs/2026-12-13-agent-files.md](../specs/2026-12-13-agent-files.md).
