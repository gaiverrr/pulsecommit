<!-- pulsecommit:agent-files -->
# Pulse Commit export

Apple Health data written by the Pulse Commit iOS app. Day folders: 13, first 2026-05-01, last 2026-05-14. Listed in index.json: 13, in daily.csv: 13. Pulse Commit rewrites this file while Agent files is on; delete the first line to keep your own edits.

## Read first

- Newest day: latest.json. If a day folder has a later date than its `date`, or latest.json is absent, read the summary.json of the newest day folder.
- Short context: <date>/summary.md is about 1 KB; latest.json is 4 KB or more.
- Trends: daily.csv. For the last N days read the last N lines.
- One week in one small file: weekly/<ISO week>.md is 1 to 2 KB, weekly/<ISO week>.json has the same numbers with units.
- Which days are listed and what they hold: index.json.
- Detail: <date>/summary.json, then samples and workouts.

## Layout

```
latest.json            newest day exported with Agent files on: date, partial, path, generated_at, summary
index.json             one entry per listed day: date, timezone, partial, categories, workouts
daily.csv              one row per listed day, columns below
weekly/<YYYY>-W<ww>.json   one ISO week: per metric mean, min, max, days with data and change, workouts, totals by type
weekly/<YYYY>-W<ww>.md     the same week as text
<YYYY-MM-DD>/
  summary.json         authority for what the day contains
  summary.md           the same day as text
  samples/<category>.json
  workouts/<id>-<type-slug>.json
  routes/<id>-<type-slug>.gpx
```

The folder name is the local day in the export timezone (`timezone` in summary.json). `<type-slug>` is the workout `type` with `_` replaced by `-`. Every JSON file carries `schema_version`; this layout is 1.x.

## daily.csv columns

RFC 4180, CRLF line breaks, comma separated, `.` decimal separator, sorted by date.

| Column | Unit | From summary.json |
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

## Reading rules

- An empty cell or an absent key is missing data, never 0. The category was off, had no data that day, or could not be read (`unavailable_categories`).
- `partial` is true when the day was exported before it ended. Totals for that day are not final.
- index.json and daily.csv hold only the days exported while Agent files was on. A day folder that is not listed is still valid: read its summary.json, or export the day again to add it. In a multi-day export they are updated at the end of the run and every 30 days.
- A re-export replaces that day's row and entry. Files inside a day folder are never deleted, so summary.json decides which workout and sample files count.
- Totals in summary.json are deduplicated by HealthKit. Raw samples are per source; summing them across iPhone and Watch double counts.
- `sleep`, `respiratory_rate`, `sleep_heart_rate` and `wrist_temperature` are dated by wake time. `sleep_min` is time asleep; `sleep_awake_min` is not included.
- `walk_run_distance_km` is walking and running only. `stand_time_h` is minutes of standing divided by 60, not the Stand ring's hour count.
- `vo2_max_ml_per_kg_min` and `weight_kg` are measurements taken that day. Carried-forward values (`vo2_max.latest_value`) and baselines are in summary.json only.
- `categories` in index.json lists a category when summary.json has any key for it; `vo2_max` appears on carry-forward days too.
- `workouts_count` and `workouts_min` are empty, and `workouts` in index.json is 0, on a day without workouts and on a day when Workouts was off or unreadable. The export cannot tell these apart. In a sheet, average `workouts_min` with empty as 0 only if Workouts was on the whole time.
- weekly/ has one digest per ISO 8601 week: Monday to Sunday, named by the week-year, so 2027-01-01 is in 2026-W53. It is built from the daily.csv rows of that week and uses the daily.csv column names. `days` is the number of days with a value; a day without one is left out of `mean`, never counted as 0. `mean` and `change` are rounded to 2 decimals. `partial` is true while fewer than 7 days are listed or a listed day is partial; `missing_days` and `partial_days` name them.
- `change` is the mean of this week minus `previous_mean`, the mean of the week before, as daily.csv had it when this file was written. A week file is rewritten only when one of its days is exported, so after a later re-export of the week before, compare the two files' `mean` values. `workouts` lists every workout of the listed days; the .md stops after 8.
- Timestamps are ISO 8601 UTC, ending in Z; convert to `timezone` before grouping by day.
- Spreadsheets: with a decimal-comma system locale, import with locale English (United States) and delimiter comma. Otherwise values such as 14.1 are read as dates. Do not save daily.csv back from a spreadsheet: with reformatted dates Pulse Commit stops the export until the file is moved. To recover, restore daily.csv from the commit before the edit.
