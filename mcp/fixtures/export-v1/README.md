<!-- pulsecommit:agent-files -->
# Pulse Commit export

Apple Health data written by the Pulse Commit iOS app. Days in this folder: 2026-05-01 to 2026-05-14. Pulse Commit rewrites this file on every export.

## Layout

```
latest.json            newest exported day: date, path, generated_at, summary
index.json             one entry per day: date, partial, categories, workouts
daily.csv              one row per day, columns below
<YYYY-MM-DD>/
  summary.json         authority for what the day contains
  summary.md           the same day as text
  samples/<category>.json
  workouts/<id>-<type>.json
  routes/<id>-<type>.gpx
```

The folder name is the local day in the export timezone (`timezone` in summary.json). Every JSON file carries `schema_version`; this layout is 1.x.

## daily.csv columns

RFC 4180, comma separated, `.` decimal separator, sorted by date.

| Column | Unit | From summary.json |
|---|---|---|
| `date` | local day, YYYY-MM-DD | `date` |
| `partial` | true or false | `generated_at before the end of the local day` |
| `steps_count` | count | `metrics.steps.total` |
| `active_energy_kcal` | kcal | `metrics.active_energy.total` |
| `resting_energy_kcal` | kcal | `metrics.basal_energy.total` |
| `distance_km` | km | `metrics.distance_walking_running.total` |
| `exercise_min` | min | `metrics.activity_rings.exercise_minutes` |
| `stand_hours` | h | `metrics.activity_rings.stand_hours` |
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
| `workouts_min` | min | `sum of workouts[].duration_minutes` |

## Reading rules

- An empty cell or an absent key is missing data, never 0. The category was off, had no data that day, or could not be read (`unavailable_categories`).
- `partial` is true when the day was exported before it ended. Totals for that day are not final.
- `index.json` and `daily.csv` hold the days exported while Agent files was on. A day folder that is not listed there was exported before that; read its summary.json or export the day again.
- A re-export replaces that day's row and entry. Files inside a day folder are never deleted, so summary.json decides which workout and sample files count.
- Totals in summary.json are deduplicated by HealthKit. Raw samples are per source; summing them across iPhone and Watch double counts.
- `sleep`, `respiratory_rate`, `sleep_heart_rate` and `wrist_temperature` are dated by wake time.
- `vo2_max_ml_per_kg_min` and `weight_kg` are measurements taken that day. Carried-forward values (`vo2_max.latest_value`) and baselines are in summary.json only.
- `workouts_count` and `workouts_min` are empty on a day without workouts.
- Timestamps are ISO 8601 UTC.
