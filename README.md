# Pulse Commit

Pulse Commit is an iOS 17+ app that exports Apple Health data to a GitHub repository you own, a Telegram chat, an HTTPS webhook URL you enter, or any combination. Each GitHub export is one commit; each Telegram export is a MarkdownV2 summary plus a ZIP of the JSON files. If you opt in separately, the app also sends a short text message to Telegram for every finished workout saved to Health. That message has no route, raw samples, ZIP or JSON, and the app deduplicates it locally. A second separate opt-in sends each finished workout to your webhook as one JSON request (`event_type: "workout"`) with the same fields. Pulse Commit connects only to api.github.com, github.com (sign-in), api.telegram.org, and the HTTPS webhook URL you enter. It has no server of its own, no analytics and no in-app purchase. Version 1.0 is free.

[Download on the App Store](https://apps.apple.com/app/pulse-commit/id6830329627) · [Website](https://pulsecommit.app) · [Privacy](https://pulsecommit.app/privacy)

Pull requests are welcome, for example new Health categories, export formats, destinations or bug fixes. Read [CONTRIBUTING.md](CONTRIBUTING.md) first, and for anything larger than a bug fix, open an issue so we agree on the approach before you write code. [AGENTS.md](AGENTS.md) covers the architecture, design tokens and known pitfalls.

## Example export

These come from the maintainer's own exports, minus GPS routes and raw sample files.

### Telegram

The message for 2026-11-23, sent with a ZIP of the JSON files:

```
🫀 Pulse Commit · 2026-11-23

Activity
  Steps              19 651
  Active energy      1532 kcal
  Rings              Stand 3h · Exercise 100m

Heart
  Resting HR         57 bpm
  HRV (SDNN)         35 ms · 9 measurements
  VO₂ max            65

Sleep
  Duration           6h 59m
  Stages             Deep 0h57m · REM 1h26m · Core 4h35m
  Awake              13 min
  Fell asleep        2026-11-23 00:21
  Woke up            2026-11-23 07:34

Sleep breathing
  Respiratory rate   14.5 breaths/min

Body
  Weight             78.7 kg

Wrist temperature
  Sleeping temp      36.96 °C
  Change             +0.71 °C
  Baseline           PulseCommit: 36.26 °C · 13 nights / 28d

Workouts (1)
  Outdoor Run
    Time (Europe/Lisbon): 18:44–20:20
    Duration: 1h 32m 8.9s · Distance: 17.0 km
    Avg pace: 5:25/km · Active energy: 1209 kcal
    Heart rate: avg 125 bpm · max 210 bpm
    Recorded segments (29, elapsed)
      …

Raw sample counts
  hrv_sdnn           9
  respiratory_rate   43
  wrist_temperature  1

Generated: 2026-11-23 22:21
Latest sample: 2026-11-23 22:08
Time zone: Europe/Lisbon
schema_version: 1.0

📎 pulse-commit-2026-11-23.zip · 369.1 KB · 16 files
```

### GitHub

Each export is one commit. This one is from 2026-08-28:

```
chore: pulse 2026-08-28 · 10055 steps · 2 workouts · sleep 6h54m
```

```
2026-08-28/
├── summary.json
├── summary.md
├── samples/
│   ├── active_energy.json
│   ├── activity_rings.json
│   ├── body_mass.json
│   ├── distance_walking_running.json
│   ├── heart_rate.json
│   ├── hrv_sdnn.json
│   ├── resting_heart_rate.json
│   ├── sleep.json
│   ├── steps.json
│   ├── vo2_max.json
│   └── workouts.json
├── workouts/
│   ├── B9E9A3ED-…-walking.json
│   └── C044D152-…-swimming.json
└── routes/
    └── B9E9A3ED-…-walking.gpx
```

An excerpt from `summary.json`:

```json
{
  "schema_version": "1.0",
  "date": "2026-08-28",
  "timezone": "Europe/Lisbon",
  "metrics": {
    "steps": { "total": 10055, "unit": "count" },
    "active_energy": { "total": 919, "unit": "kcal" },
    "resting_heart_rate": { "value": 53, "unit": "bpm" },
    "hrv_sdnn": { "avg": 50, "unit": "ms" },
    "vo2_max": { "value": 61.7, "unit": "ml/kg·min" },
    "sleep": {
      "duration_minutes": 414,
      "stage_deep": 45, "stage_rem": 81, "stage_core": 287, "stage_awake": 10,
      "unit": "min"
    },
    "body_mass": { "value": 77.7, "unit": "kg" }
  },
  "workouts": [
    { "type": "walking", "duration_minutes": 45, "distance_km": 4.2, "active_energy_kcal": 220, "has_route": true },
    { "type": "swimming", "duration_minutes": 35, "distance_km": 1.5, "active_energy_kcal": 363, "has_route": false }
  ],
  "unavailable_categories": ["nutrition"]
}
```

### Agent files (GitHub)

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

The `mcp/` server does not read these files or the `weekly` folder. Design notes: [docs/specs/2026-12-13-agent-files.md](docs/specs/2026-12-13-agent-files.md).

## Connect an AI agent

Guides for reading the export from your own agent (Telegram chat, GitHub repo or webhook) are in [docs/guides](docs/guides/agents-overview.md), including notes for specific agent tools, [Telegram bot-to-bot](docs/guides/telegram-bot-to-bot.md) and a [SKILL.md](docs/guides/skills/pulse-commit-health/SKILL.md) for reading the GitHub export. The OpenClaw Telegram setup (a separate agent bot reading Pulse Commit's posts in a forum topic) is in daily use by the maintainer; the other guides are not yet tested end to end.

For range questions ("average sleep over the last month") an agent can use [pulsecommit-mcp](mcp/README.md), a read-only MCP server in `mcp/` that reads a clone of the export repository or the repository through the GitHub API. Install it from a clone; it is not on npm yet and not yet tested end to end.

## Setup

Install XcodeGen once:

```bash
brew install xcodegen
```

Generate the Xcode project from `project.yml`:

```bash
xcodegen generate
open PulseCommit.xcodeproj
```

Change `project.yml` and rerun `xcodegen generate` instead of editing the generated `.xcodeproj`.

## Tests

```bash
swift test --package-path Packages/HealthCore
xcodebuild test -project PulseCommit.xcodeproj -scheme PulseCommit \
  -destination 'platform=iOS Simulator,name=<any installed iPhone simulator>'
```

## Telegram health details

Standard and verbose reports include:

- HRV SDNN average and measurement count, for example `47 ms · 20 measurements`.
- Recorded sleep duration, stages, awake minutes, and the start and end times of the main sleep session.
- Average respiratory rate during recorded sleep, when Sleep Respiratory Rate is enabled and HealthKit has both breathing and sleep data.
- Sleeping wrist temperature and its change from a baseline labelled PulseCommit, when Wrist Temperature is enabled and enough earlier nights exist.
- Estimated time in custom heart-rate zones and how much of the workout had heart-rate readings, once you set zones in Settings → Heart Rate Zones.
- Average and maximum workout heart rate from the workout's HealthKit statistics, when available.
- Generated and Latest sample timestamps in the export's time zone. Latest sample is the most recent completed measurement in the enabled raw data for that day and is left out when unknown. Neither timestamp means Apple Watch has finished syncing.

Sleep stages less than three hours apart form one session, and each session belongs to the local date you woke up, so sleep that starts the previous evening counts for the next day. To catch overnight stages, the summary reads 24 hours further back than the export window. Duration and awake minutes cover all of the day's sessions. Start and end times come from the session with the most recorded sleep, so a daytime nap does not replace your night. Raw sample files keep their original timestamps and are bucketed by start date.

Sleep Respiratory Rate and Wrist Temperature are on by default for new installs, and onboarding asks for their permissions. On an existing install, turn them on in Categories; the toggles ask for the read permissions they need, including sleep for respiratory rate. Missing or denied data is left out. Compact Telegram summaries keep their short metric list and add the timestamp footer.

These fields are additive under schema `1.0`: `metrics.hrv_sdnn.sample_count`, `metrics.sleep.sleep_start`, `metrics.sleep.sleep_end`, `metrics.respiratory_rate.sleep_avg`, `metrics.respiratory_rate.sample_count`, and an optional top-level `latest_sample_at`. Sleep timestamps are ISO 8601, and respiratory rate is in breaths/min.

### Temperature baseline and workout zones

Apple documents [sleeping wrist temperature](https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/applesleepingwristtemperature) as an absolute value, so PulseCommit computes its own baseline. It is the mean of nightly means over the previous 28 local days, needs at least five nights, and weights each night equally. Only samples with the same source bundle ID and source name as the latest sample from the current night count, and those fields do not identify a specific watch. Nights are grouped by the local end date of the measurement, and the current night is excluded from its own baseline. With fewer than five earlier nights, the report shows the absolute temperature and how many nights the baseline has so far, with no deviation. The report labels the baseline PulseCommit because it is not Apple's Health baseline.

To get workout zones, enter four increasing whole-number boundaries in Settings → Heart Rate Zones. They are the starting points of zones 2 to 5. The app assumes no default thresholds. HealthKit does not expose Apple Watch zone settings, but you can copy them from the Watch. Zone 1 is everything below the first boundary, and a value exactly on a boundary belongs to the higher zone.

Zone durations use only heart-rate samples attached to the workout. Each reading counts until the next one, for at most 30 seconds, and stops at a pause or the end of the workout. After a resume, the app waits for a fresh reading and ignores readings taken during a pause. Readings with the same timestamp are averaged. Reports label zones as custom and estimated and show heart-rate-covered time next to active workout time, so gaps are not presented as measured. If an imported workout's duration and its pause events disagree by more than one second, the app leaves zones out because it cannot tell where the pauses were. Zones are also left out when readings are missing or boundaries are not set; average and maximum heart rate still appear when available.

Schema `1.0` also has these additive fields. `metrics.wrist_temperature` holds `avg_c`, `sample_count`, baseline night, window and minimum counts, method and source labels, and `baseline_c` and `deviation_c` when available. Workout entries in `summary.json` and `workouts/*.json` can include `heart_rate_zones` with four `lower_bounds_bpm`, five `seconds_by_zone` values ordered Z1 to Z5, `active_seconds`, and the calculation `method`. Covered seconds are the sum of the zone durations. Workout JSON without zones still decodes.

### Added in 1.1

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
- Workouts add `source_name` and `source_bundle_id` (the name of the app or device that saved the workout; a Watch name can include your name), `elapsed_seconds`, `moving_seconds` when the workout has pause events, `heart_rate_method` (`workout_statistics`, or `samples_in_window` with `heart_rate_sample_count` when the workout had no heart-rate statistics), `effort_score` and `effort_score_kind` on iOS 18 and later, and `heart_rate_recovery_one_minute_bpm`. Details: [workout export details](docs/operations/workout-export-details.md). The finished-workout message adds elapsed and moving time and the fallback heart rate, never the source, effort or recovery.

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

## License

The source code is under the [MIT License](LICENSE). The license does not cover the Pulse Commit name, app icon or logo, so a fork needs its own name and icon before distributing a build.
