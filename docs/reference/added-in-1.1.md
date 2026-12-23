# Added in 1.1

Version 1.1.0 was not published on the App Store. Everything here ships with 1.2.0.

New categories are off after the update. Turning one on asks again before the next export to each destination. Finished-workout messages stay on.

The four new categories are on by default for new installs:

- Resting Energy: `metrics.basal_energy.total` (kcal), `samples/basal_energy.json`.
- Time in Daylight: `metrics.time_in_daylight.total` (min), `samples/time_in_daylight.json`.
- Sleeping Heart Rate: `metrics.sleep_heart_rate` with `min`, `avg`, `sample_count` and `min_at`, from heart-rate readings during asleep stages, dated by the day you woke up like sleep. No samples file; the readings are in `samples/heart_rate.json` when Heart Rate is on.
- Body Fat & Lean Mass: `metrics.body_composition` with `body_fat_percent` (0 to 100), `lean_mass_kg` and the `*_measured_at` time of each. In `samples/body_composition.json` body fat stays HealthKit's 0.0 to 1.0 with unit `fraction`.

Existing categories get new keys, never new meanings:

- `resting_heart_rate`, `hrv_sdnn` and `body_mass` add a PulseCommit baseline (`baseline_bpm`, `baseline_ms`, `baseline_kg`) and the day's deviation from it. It is the mean (median for weight) of daily values from the previous 28 local days, excluding the day itself, and needs 7, 7 or 3 days with a value. `baseline_days`, `baseline_window_days`, `baseline_minimum_days` and `baseline_method` describe it; `baseline_history_limited: 1` means limited Health history cut the window. `body_mass.measured_at` is the time of the weight that gives `value`.
- `vo2_max.value` is still only a measurement made that day. `latest_value`, `latest_measured_at` and `latest_age_days` repeat the latest measurement from the previous 28 days, so a day without a new measurement still shows one; `latest_history_limited: 1` works like the baseline flag.
- A top-level `source_totals` lists active and resting energy per source app or device. Per-source totals as HealthKit reports them; they may not add up to total. Use total for energy balance.
- Workouts add `source_name` and `source_bundle_id` (the name of the app or device that saved the workout; a Watch name can include your name), `elapsed_seconds`, `moving_seconds` when the workout has pause events, `heart_rate_method` (`workout_statistics`, or `samples_in_window` with `heart_rate_sample_count` when the workout had no heart-rate statistics), `effort_score` and `effort_score_kind` on iOS 18 and later, and `heart_rate_recovery_one_minute_bpm`. Details: [workout export details](../operations/workout-export-details.md). The finished-workout message adds elapsed and moving time and the fallback heart rate, never the source, effort or recovery.

A synthetic `summary.json` excerpt:

```json
{
  "metrics": {
    "active_energy": { "total": 600, "unit": "kcal" },
    "basal_energy": { "total": 1600, "unit": "kcal" },
    "resting_heart_rate": {
      "value": 50, "baseline_bpm": 52.0, "deviation_bpm": -2.0, "baseline_days": 20,
      "baseline_window_days": 28, "baseline_minimum_days": 7,
      "baseline_method": "pulsecommit_mean_of_previous_daily_values", "unit": "bpm"
    },
    "vo2_max": {
      "latest_value": 45.0, "latest_measured_at": "2026-05-03T06:40:00Z", "latest_age_days": 3,
      "unit": "ml/kg·min"
    }
  },
  "source_totals": {
    "active_energy": {
      "unit": "kcal",
      "deduplicated": false,
      "sources": [
        { "source_name": "Synthetic Watch", "source_bundle_id": "com.example.watch", "total": 500 },
        { "source_name": "Example Jump App", "source_bundle_id": "com.example.jump", "total": 100 }
      ]
    }
  }
}
```

The summary text adds matching rows, for example `Resting energy: 1600 kcal`, `Total energy: 2200 kcal`, `Per source (not additive): Synthetic Watch 500 · Example Jump App 100 kcal`, `Resting HR: 50 bpm · 28d baseline 52.0 (-2.0)` and, for a workout, `Source: Synthetic Watch` and `Effort: 7.0 (rated)`.

Workouts can read more Health types in 1.1: 1-minute heart rate recovery and, on iOS 18 and later, both effort scores. After the update, if Workouts is on, Home shows a "More Health data available" card with a "Review Health access" button while those types have not been asked for. The app never asks at launch, during an export or in a Shortcuts or background run. Until you answer, effort and recovery are expected to be left out.
