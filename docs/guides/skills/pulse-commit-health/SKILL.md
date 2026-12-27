---
name: pulse-commit-health
description: Read Apple Health data that the Pulse Commit iOS app exported to a GitHub repository. Use when asked about the user's steps, sleep, heart rate, HRV, workouts, weight or other daily health metrics, or when a repo contains dated folders with summary.json.
---

# Pulse Commit health data

Status: not yet tested end to end.

Pulse Commit writes one commit per exported day to a GitHub repository the user owns. Read it with `git`, `gh` or the GitHub contents API. Do not guess values: if a file or field is missing, say so.

## Layout

```
[<subdir>/]<YYYY-MM-DD>/
  summary.json      daily totals and averages, start here
  summary.md        the same day as readable text
  samples/*.json    raw samples per category (steps.json, heart_rate.json, sleep.json, ...)
  workouts/*.json   one file per workout, named <id>-<slug>.json
  routes/*.gpx      GPS route for a workout, only when it has one, named <id>-<slug>.gpx
```

With "Agent files" on in the app (GitHub destination, app 1.2), the folder that holds the date folders also has `latest.json` (the newest day with its whole summary and `partial`), `index.json` (one entry per day: `date`, `timezone`, `partial`, `categories`, `workouts`), `daily.csv` (one row per day, units in the column names, empty cell means missing) and a `README.md` with the column list. They list only days exported while the setting was on; a date folder that is not listed is still valid. Check that `latest.json` `date` is the newest date folder; if not, the setting was turned off and the files are out of date. The same folder has `weekly/<ISO year>-W<ww>.json` and `.md`: one week (Monday to Sunday) with mean, min, max and days with data per `daily.csv` column, the change against the week before, and the workouts. Read the `.md` (1 to 2 KB) for a quick weekly picture; `partial: true` means days are missing or not final, and a missing day is not counted as 0. A day in `partial_days` is included in the means.

The commit message looks like `chore: pulse 2026-08-28 · 10055 steps · 2 workouts · sleep 6h54m`.

## How to read it

1. Find the date folders. The user can choose a subfolder in the app, so they may be at `<YYYY-MM-DD>/` or at `<subdir>/<YYYY-MM-DD>/`. Look for folder names matching `YYYY-MM-DD` at depth 0 to 2, then sort them to find the latest day or a range. All paths below are relative to the folder that holds the date folders.
2. For one day, read `<date>/summary.json` first (for the newest day, `latest.json` holds the same object under `summary` when it is current). Top-level keys:
   - `schema_version`, `date` (the calendar day in `timezone`), `timezone` (an IANA ID such as `Europe/Berlin`), `generated_at`, `latest_sample_at` (optional)
   - `device`, `app_version`
   - `unavailable_categories`: enabled categories whose Apple Health read failed in this export. A category with no data that day is not listed here; it is missing from `metrics`.
   - `metrics`: an object keyed by category, for example `steps.total`, `active_energy.total`, `resting_heart_rate.value`, `hrv_sdnn.avg`, `vo2_max.value`, `sleep.duration_minutes` with `stage_deep`, `stage_rem`, `stage_core`, `stage_awake`, `body_mass.value`. The `unit` key sits once per category (next to its metrics), not on each metric. From app 1.1: `basal_energy.total` (resting energy, kcal), `time_in_daylight.total` (min), `sleep_heart_rate` (`min`, `avg`, `sample_count`, `min_at`, bpm, dated by wake time like `sleep`), `body_composition` (`body_fat_percent` as 0-100, `lean_mass_kg`, each with its `*_measured_at`), `body_mass.measured_at`, baselines and VO2 max carry-forward (see below).
   - `source_totals` (optional, from app 1.1): per-source energy for `active_energy` and `basal_energy`, each with `unit`, `deduplicated: false`, `sources` (`source_name`, `source_bundle_id`, `total`, largest first, at most 20) and `omitted_sources` when more were cut. Per-source totals as HealthKit reports them; they may not add up to total. Use total for energy balance.
   - `workouts`: a list, and the authoritative list of the day's workouts. Fields: `id`, `type`, `start_date`, `end_date`, `duration_minutes`, `duration_seconds`, `distance_km`, `distance_meters`, `average_pace_seconds_per_km`, `average_speed_kph`, `active_energy_kcal`, `avg_hr`, `max_hr`, `heart_rate_zones`, `recorded_intervals`, `has_route`, and from app 1.1 `source_name`, `source_bundle_id`, `elapsed_seconds`, `moving_seconds`, `moving_time_method`, `heart_rate_method`, `heart_rate_sample_count`, `effort_score`, `effort_score_kind`, `heart_rate_recovery_one_minute_bpm`. Several are optional and absent when not recorded (see Workout fields below).
   - `state_of_mind`: a list of entries with `time`, `valence` and `labels`
3. Use `summary.md` when you need to quote or show the day as text.
4. Open `samples/<category>.json` only when the summary is not enough, for example to see heart rate over the day. Samples can be large; read one file at a time.
5. For a workout, open `workouts/<id>-<slug>.json`, where `<slug>` is the summary entry's `type` with underscores replaced by hyphens (`jump_rope` becomes `jump-rope`). Read `routes/<id>-<slug>.gpx` only if `has_route` is true. Never list or glob the `workouts/` or `routes/` directory to count or find workouts: any other `<id>-*.json` or `<id>-*.gpx` file is a leftover from an older export of that day.
6. For trends, read `daily.csv` when it exists and covers the range; otherwise read `summary.json` for each day. Do not read all samples.

Only categories the user enabled appear. A missing key means no data, a disabled category or a failed read (see `unavailable_categories`), not zero.

## Workout fields

- `source_name` / `source_bundle_id`: the name of the app or device that saved the workout (a Watch name can include your name). Next to `active_energy_kcal` it answers "which app wrote this workout's calories"; `source_totals` answers it for the whole day.
- `elapsed_seconds` is `end_date - start_date`. `moving_seconds` (with `moving_time_method: "workout_events"`) is present only when the workout has pause events; it is never guessed from speed or route. `duration_seconds` keeps HealthKit's value, and the two can differ.
- `heart_rate_method`: `workout_statistics` when `avg_hr`/`max_hr` come from the workout itself, `samples_in_window` when the workout had none and Pulse Commit used at least 3 heart-rate readings recorded during it (`heart_rate_sample_count`). Those readings can include an overlapping workout, and with background sampling every few minutes `max_hr` from samples may understate the real peak.
- `effort_score` (0.1 steps) with `effort_score_kind` `rated` (the user's rating, preferred) or `estimated` (Apple's estimate); iOS 18 and later only.
- `heart_rate_recovery_one_minute_bpm`: Apple's 1-minute heart rate recovery value matched to the workout, an integer. It does not say whether the value is a drop or a rate.

## Baselines and VO2 max

- `resting_heart_rate`, `hrv_sdnn` and `body_mass` carry `baseline_bpm`/`deviation_bpm`, `baseline_ms`/`deviation_ms` and `baseline_kg`/`deviation_kg`. This is Pulse Commit's arithmetic, not Apple's: the mean (median for weight) of daily values from the previous 28 local days, excluding the day itself, only when at least 7, 7 or 3 days had a value. `baseline_days`, `baseline_window_days`, `baseline_minimum_days` and `baseline_method` say how it was computed.
- `vo2_max.value` is a measurement made that day; use it for trends. `latest_value`, `latest_measured_at` and `latest_age_days` repeat the latest measurement from the previous 28 days and appear even on days without a new one. Do not count them as new measurements.
- `baseline_history_limited` and `latest_history_limited` are `1` when the window was cut by limited Health history and absent otherwise.

## MCP server

If the agent has the `pulsecommit` MCP server ([pulsecommit-mcp](../../../../mcp/README.md), not yet tested end to end), prefer its tools for anything spanning more than one day: `get_overview` first, then `get_daily_metrics`, `list_workouts`, `get_workout` and `get_samples`. `get_day` includes a `source_totals` table, and the workout columns of `list_workouts` and `get_day` include `source_name` and `moving_min`. They return tables with units and mark missing days, which saves opening one file per day.

## schema_version

Every JSON file carries `"schema_version"`, currently `"1.0"`. Changes within a major version are additive, so ignore unknown fields. If the major version is not `1`, stop and tell the user the format changed instead of guessing at field meanings.

## Rules

- Timestamps (`generated_at`, `latest_sample_at`, workout `start_date` and `end_date`, `state_of_mind[].time`, sample times) are ISO 8601 in UTC, ending in `Z`. The folder name and `date` are the local day in `timezone`. Convert timestamps to `timezone` before grouping them by day.
- Report units with every number. Do not give medical advice or diagnoses; this is personal tracking data.
- Do not write to the repository or copy health data to other services unless the user asks.

Format reference: the example export in the [Pulse Commit README](../../../../README.md#github).
