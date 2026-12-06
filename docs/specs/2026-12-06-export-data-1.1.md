# Export data additions for 1.1 - requirements spec

Date: 2026-12-06. Status: decisions taken below; implementation tracked in GitHub issues split from section 9. Source request: issue #79. Target branch: `release/1.1.0`.

Marking used throughout:

- **[F]** fact - read today in this repository (path given) or in the installed iPhoneOS 27.2 SDK headers (`HealthKit.framework/Headers`).
- **[D]** design decision of this spec, with the reason.
- **[I]** inference, not confirmed by code, headers or a device.
- **[U]** needs on-device confirmation. Each one names the default that ships until the owner's device says otherwise.

All example values in this file are synthetic. No real health values, workout ids, source names or device names appear here; examples use `Synthetic Watch`, `com.example.*` and round numbers.

---

## 1. Summary

- Four new categories: `basal_energy`, `time_in_daylight`, `sleep_heart_rate`, `body_composition`. All are additive, on by default for new installs and off after an upgrade, which is how Sleep Respiratory Rate and Wrist Temperature shipped (README, "on by default for new installs").
- Existing categories get new keys, never new meanings: baselines on `resting_heart_rate`, `hrv_sdnn` and `body_mass`; `measured_at` on `body_mass`; a clearly separate carried-forward VO2 max (`latest_*`) on `vo2_max`; per-source energy in a new top-level `source_totals` object.
- Workouts get source app, elapsed and moving time, a heart-rate fallback for workouts without statistics, effort score (iOS 18+) and 1-minute heart rate recovery.
- `schema_version` stays `"1.0"`. Every change is an added key, an added category or an added workout field.
- Export consent is not re-asked on upgrade. The automatic finished-workout message changes its disclosed field list, so its opt-in is asked again once.
- Every new lookback is added to the iOS 27 limited-history check, following the existing stop-export rule in `HealthHistoryCoverageChecker`. The longest required history stays at 29 days, the same as Wrist Temperature today.

## 2. What the code does today

All [F], read on `release/1.1.0` at `2f3ad83`.

- `HealthCategory` (`Packages/HealthCore/Sources/HealthCore/Protocols/HealthCategory.swift`): `fetch` gives raw samples for `samples/<id>.json`; `fetchSummarySamples` gives the summary input; `summarize` folds a day's samples into a `SummaryFragment` whose `metrics` hold only `int`, `double` or `string` (`SummaryFragment.swift`).
- `Normalizer` buckets summary samples by `startDate` in the export timezone. Cumulative categories are queried one day at a time. A category whose summary fetch throws is listed in `unavailable_categories` for every day of the run. A day only gets a fragment for a category if at least one summary sample lands on it.
- Wake-dated categories (`sleep`, `respiratory_rate`, `wrist_temperature`) return synthetic summary samples anchored at the wake time (`SleepSessionSample`, `RespiratoryRateCategory.sleepSamples`, `WristTemperatureBaseline`). Sleep sessions are split by a 3-hour gap; a session belongs to the day of its `sleepEnd`; the sleep fetch looks back 24 h.
- `WristTemperatureBaseline`: window 28 days, minimum 5 nights, mean of previous nights from the same source as the latest sample, each night equal weight, keys `baseline_c`, `deviation_c`, `baseline_nights`, `baseline_window_days`, `baseline_minimum_nights`, `baseline_method` (`pulsecommit_mean_of_previous_nights_same_source`), `source_name`, `source_bundle_id`.
- `vo2_max`, `resting_heart_rate`, `body_mass`: `value` is the latest sample of the day by `startDate`. `hrv_sdnn.avg` is the plain mean of the day's samples.
- `active_energy.total` comes from `HKStatisticsQuery(.cumulativeSum)` (deduplicated across sources). `ActiveEnergyCategory.summarize` sums every `QuantitySampleDTO` it receives.
- Workouts: `HKWorkoutMapping.map` sets `duration_seconds` from `HKWorkout.duration` and `avg_hr` and `max_hr` from `workout.statistics(for: heartRate)`. The header says `duration` "takes into account periods that the workout was paused ... based off of the workoutEvents property". `elapsed` is not exported. `workoutActiveIntervals` (`HKWorkoutHeartRate.swift`) already removes `.pause` and `.motionPaused` spans; `WorkoutsCategory` uses it only for zones and only when it agrees with `duration` within 1 s. Source name and bundle id exist only on `WorkoutSampleDTO`, so they reach `samples/workouts.json` but not `summary.json`, `workouts/*.json`, `summary.md` or Telegram.
- The automatic finished-workout message (`AutomaticWorkoutHealthSource`) calls only the synchronous `HKWorkoutMapping.map` under a 15 s timeout. No zones, no extra queries.
- Read types: `HealthAuthorizationView.readTypes()` is the only list; it is requested in onboarding and from the first-run Home card. `CategoriesView.toggle` requests types only for `respiratory_rate` and `wrist_temperature` (hard-coded).
- `PreferencesStore.enabledCategoryIds` is seeded once from `defaultCategoryIds`. Later default changes never reach an existing install. Any change through the setter calls `consentStore.reset()` (all destinations) and switches automatic workout delivery off.
- `HealthExportConsentScope` binds consent to the exact sorted category id list plus `currentDisclosureVersion` (`"1"`). The disclosure lists category ids, not fields.
- `AutomaticWorkoutConsentScope` binds to chat, topic, token fingerprint, `currentDisclosureVersion` (`"1"`) and `currentPayloadVersion` (`"workout-text-v1"`). Its disclosure enumerates the exact message fields. A scope mismatch makes `currentAutomaticWorkoutConfiguration()` return `nil` while `automaticWorkoutTelegramEnabled` stays `true`, so delivery stops without any visible state.
- `HealthHistoryCoverageChecker.requirements` (`HealthStoreClient.swift`) maps each enabled category id to HealthKit types and a required start. Unknown ids hit `default: throw .checkFailed`, which stops every export on iOS 27. Wrist temperature requires `startOfDay(from) - 29 days`; sleep and respiratory rate require `from - 24 h`.
- `PulseCommitTests/MCPFixtureExportTests.swift` byte-compares `mcp/fixtures/export-v1/**`, requires synthetic data for every registry category (`test_everyRegistryCategoryHasSyntheticData`), checks summary keys against its own catalog, and re-implements each special summary path (sleep, respiratory rate, wrist temperature, cumulative) in its wrapper switch.
- MCP: `mcp/src/export.ts` reads only known top-level keys, so a new top-level key is ignored by older servers. `metricInfo` gives an unknown numeric key its category's unit; an unknown array would show as a string.

## 3. Item table

One row per #79 item. "Where": `SJ` summary.json, `MD` summary.md and the Telegram daily message, `IM` instant workout message, `WF` workouts/*.json, `SA` samples/*.json. "Verify": `syn` means fully covered by synthetic-DTO tests on the simulator (the app has no Health write entitlement, so the simulator cannot seed HealthKit itself); `dev` means the HealthKit query behaviour needs the owner's iPhone and Watch.

| # | #79 item | HealthKit (min iOS, from headers) | New read permission | Lookback / required start | JSON (unit) | Where | Toggle | Verify |
|---|---|---|---|---|---|---|---|---|
| 1 | Resting (basal) energy | `basalEnergyBurned` (iOS 8, kcal, cumulative) | yes | none, `from` | `metrics.basal_energy.total` (int, `kcal`) | SJ, MD, SA `basal_energy.json` | new: Resting Energy (Activity) | syn; dev for real totals |
| 2a | Source of a workout | `HKWorkout.sourceRevision.source` (`name`, `bundleIdentifier`) | no | none | workout `source_name`, `source_bundle_id` (string) | SJ, WF, SA, MD, IM | part of Workouts | syn |
| 2b | Source of energy | `HKStatisticsQuery` with `.cumulativeSum` + `.separateBySource`, `sumQuantity(for:)` (iOS 8) | no | none, `from` | top-level `source_totals.active_energy`, `source_totals.basal_energy` (section 4.5) | SJ, MD | part of Active Energy / Resting Energy | syn for shape; dev for per-source numbers [U] |
| 3 | HR for third-party workouts | `heartRate` samples in the workout window, any source (iOS 8) | no (already read) | none | workout `avg_hr`, `max_hr` (bpm), `heart_rate_method`, `heart_rate_sample_count` | SJ, WF, SA, MD, IM | part of Workouts | syn; dev for sync timing [U] |
| 4 | Moving vs elapsed time | `HKWorkout.workoutEvents` `.pause`, `.resume`, `.motionPaused`, `.motionResumed` (iOS 10) | no | none | workout `elapsed_seconds`, `moving_seconds` (s), `moving_time_method` | SJ, WF, SA, MD, IM | part of Workouts | syn; dev for how `duration` treats motion pauses [U] |
| 5 | Workout effort score | `workoutEffortScore`, `estimatedWorkoutEffortScore` (iOS 18, `appleEffortScore`), `HKWorkoutEffortRelationshipQuery` (iOS 18) | yes, iOS 18+ only | none | workout `effort_score` (number), `effort_score_kind` | SJ, WF, SA, MD (not IM) | part of Workouts | syn for mapping; dev for the query [U] |
| 6 | Heart rate recovery (1 min) | `heartRateRecoveryOneMinute` (iOS 16, count/min) | yes | none, `from` | workout `heart_rate_recovery_one_minute_bpm` (bpm) | SJ, WF, SA, MD (not IM) | part of Workouts | syn for matching; dev for sample timing [U] |
| 7 | VO2 max every day | `vo2Max` (iOS 11) | no | `startOfDay(from) - 28 d` | `metrics.vo2_max.latest_value` (`ml/kg·min`), `latest_measured_at` (timestamp), `latest_age_days` (int) | SJ, MD | part of VO2 Max | syn |
| 8 | Lowest HR during sleep | `heartRate` + `sleepAnalysis` | no new type for upgraded users who granted HR and sleep; listed for the new category | `from - 24 h` (sleep and HR) | `metrics.sleep_heart_rate.min`, `avg` (int, `bpm`), `sample_count`, `min_at` (timestamp) | SJ, MD | new: Sleeping Heart Rate (Heart) | syn |
| 9a | Resting HR baseline | `restingHeartRate` (iOS 11) | no | `startOfDay(from) - 28 d` | `metrics.resting_heart_rate.baseline_bpm`, `deviation_bpm` + baseline meta keys | SJ, MD | part of Resting HR | syn |
| 9b | HRV baseline | `heartRateVariabilitySDNN` (iOS 11) | no | `startOfDay(from) - 28 d` | `metrics.hrv_sdnn.baseline_ms`, `deviation_ms` + meta | SJ, MD | part of HRV | syn |
| 9c | Weight baseline | `bodyMass` (iOS 8) | no | `startOfDay(from) - 28 d` | `metrics.body_mass.baseline_kg`, `deviation_kg` + meta | SJ, MD | part of Body Mass | syn |
| 10 | Body fat %, lean mass | `bodyFatPercentage` (iOS 8, `%` as 0.0-1.0), `leanBodyMass` (iOS 8, kg) | yes | none, `from` | `metrics.body_composition.body_fat_percent` (0-100), `body_fat_measured_at`, `lean_mass_kg`, `lean_mass_measured_at` | SJ, MD, SA `body_composition.json` | new: Body Fat & Lean Mass (Sleep · Body · Mind) | syn |
| 11 | Time of weight measurement | `bodyMass` sample `startDate` | no | none | `metrics.body_mass.measured_at` (timestamp) | SJ, MD | part of Body Mass | syn |
| 12 | Time in daylight | `timeInDaylight` (iOS 17, min, cumulative) | yes | none, `from` | `metrics.time_in_daylight.total` (int, `min`) | SJ, MD, SA `time_in_daylight.json` | new: Time in Daylight (Activity) | syn; dev for real totals |

Availability guards [F]: the app's minimum is iOS 17, so only the two effort types and `HKWorkoutEffortRelationshipQuery` (iOS 18) need `if #available(iOS 18.0, *)`. `timeInDaylight` (iOS 17) and `heartRateRecoveryOneMinute` (iOS 16) need none. `HKUnit.percentUnit` is documented as `% (0.0 - 1.0)` and `appleEffortScoreUnit` is iOS 18.

## 4. Decisions

Each decision is [D] unless marked otherwise.

### 4.1 Schema version

`schema_version` stays `"1.0"` in every file. All changes are new categories, new keys in existing categories, new optional workout fields and one new optional top-level key (`source_totals`). No existing key changes name, type, unit or meaning; in particular `vo2_max.value`, `body_mass.value`, `resting_heart_rate.value`, `hrv_sdnn.avg`, `duration_seconds`, `avg_hr`, `max_hr`, `average_pace_seconds_per_km` and `average_speed_kph` keep exactly today's definition. Readers already ignore unknown fields (SKILL.md "Changes within a major version are additive").

### 4.2 New categories versus new keys

A new HealthKit data type that is not already read for the category becomes a new category when it is a separate kind of health data the user may want to keep private (basal energy, daylight, sleeping heart rate, body composition). Reason: export consent is bound to category ids, so a separate category keeps the consent sheet honest and lets the user leave it off. Values derived from data the category already reads (baselines, `measured_at`, carry-forward, per-source energy) and workout details stay inside their category.

Workout effort and heart rate recovery are new HealthKit types read under the existing Workouts category. They describe the workout itself, Apple shows them on the workout, and a separate toggle for two optional workout fields would add a consent reset for little gain. The disclosure wording for GitHub and Telegram ("workout files") already covers them; the webhook wording that enumerates workout fields is updated (section 5.3).

`sleep_heart_rate` is its own category rather than a key under `sleep` or `heart_rate`: under `sleep` it would export heart-rate data when the user turned Heart Rate off; under `heart_rate` it would mix a wake-dated value into a start-dated category. It follows `respiratory_rate`, which is the same pattern for breathing.

### 4.3 VO2 max every day: carry forward, clearly separate

- `vo2_max.value` keeps its meaning: the latest sample whose `startDate` falls on that local day. Days without a measurement still have no `value`.
- New keys on every exported day that has a VO2 max sample in the window `[startOfDay(day) - 28 days, end of day)` (end of day is the run's `to` for the last day):
  - `latest_value`: the sample with the greatest `startDate` in the window, rounded to 0.1 (same rounding as `value`).
  - `latest_measured_at`: that sample's `startDate`, ISO 8601 UTC with `Z`.
  - `latest_age_days`: whole local calendar days between the local day of `latest_measured_at` and the exported day; `0` when measured that day.
- On a measured day `latest_value` equals `value` and `latest_age_days` is `0`.
- No sample in 28 days: no `latest_*` keys; if there is also no `value`, the day has no `vo2_max` fragment, as today.
- Produced only on the summary-sample path: `fetchSummarySamples` reads `[D0 - 28 d, to)` and returns one synthetic summary sample per day carrying the finished fragment; static helper `VO2MaxCategory.summarySamples(_:from:to:timezone:)`. `summarize` on raw samples keeps today's output, so the `latest_*` keys reach the MCP fixture only in issue H.
- Reason: a carried value must never be mistaken for a new measurement, so it gets its own keys with its date and age, and trends keep using `value`. 28 days keeps the lookback at the wrist-temperature level (section 6) while covering users who record an outdoor walk or run every few weeks.

### 4.4 Moving versus elapsed time

- `elapsed_seconds` = `end_date - start_date` in seconds (unrounded double), present whenever it is positive and finite.
- `moving_seconds` = the summed length of `workoutActiveIntervals(start:end:events:)`, which removes `.pause`/`.resume` and `.motionPaused`/`.motionResumed` spans. Present only when the workout has at least one `.pause` or `.motionPaused` event inside `[start_date, end_date]`, and only when the result is positive and not greater than `elapsed_seconds + 1`. Then `moving_time_method` is `"workout_events"`.
- No such events (typical for third-party apps that write a finished workout in one go): `moving_seconds` and `moving_time_method` are omitted. The export does not guess moving time from speed, route or heart rate.
- The zone code's existing 1 s agreement check stays as it is and does not gate `moving_seconds`. When `moving_seconds` and `duration_seconds` disagree, both are exported as measured; they answer different questions (HealthKit's recorded duration versus Pulse Commit's event arithmetic).
- `duration_seconds`, pace and speed are unchanged and keep using `HKWorkout.duration`.
- [U] Whether `HKWorkout.duration` already subtracts `.motionPaused` spans (the header mentions only "paused" periods). Default that ships: export both values and let them differ; the text rules in 4.11 show "Moving" only when it differs from the duration by 60 s or more.

### 4.5 Source attribution

Workouts:

- `source_name` and `source_bundle_id` from `HKWorkout.sourceRevision.source`, set in `HKWorkoutMapping.map` so the daily export and the instant message both have them. They are added to `WorkoutDTO` as optional fields.
- JSON (summary.json `workouts[]`, workouts/*.json): both. samples/workouts.json `workout` object: `sourceName`, `sourceBundleId` (camelCase like the rest of that file; the outer sample already carries the same pair).
- Text (summary.md, Telegram daily message, instant message): the name only, on a `Source:` line. The bundle id stays in JSON.
- Privacy: for Apple Watch the source name is the device name and can contain the owner's name. This is already true of every samples file and is documented in the MCP README privacy section; README and the store privacy wording need no new data type.

Energy per source:

- New optional top-level key in summary.json:

```json
"source_totals": {
  "active_energy": {
    "unit": "kcal",
    "sources": [
      { "source_name": "Synthetic Watch", "source_bundle_id": "com.example.watch", "total": 500 },
      { "source_name": "Example Jump App", "source_bundle_id": "com.example.jump", "total": 100 }
    ]
  },
  "basal_energy": { "unit": "kcal", "sources": [ ... ] }
}
```

- Per category, one entry per `HKSource` returned by `HKStatisticsQuery` with options `[.cumulativeSum, .separateBySource]` over the same local-day predicate as the category's `total`; `total` is `sumQuantity(for: source)` in kcal, rounded to an integer. Entries that round to 0 are dropped.
- Order: `total` descending, then `source_bundle_id` ascending, then `source_name` ascending. At most 20 entries; when more exist, the first 20 are kept and `"omitted_sources": <count>` is added next to `sources`.
- A category appears only when it is enabled, available that day and has at least one entry. `source_totals` is absent when no category qualifies.
- The per-source totals are each source's own sum. They are **not** deduplicated against each other, so their sum can exceed `metrics.active_energy.total`, which stays the deduplicated value. SKILL.md and the MCP schema resource say so.
- Why top-level and not inside `metrics`: `metrics` values are scalars by design (`SummaryFragment`, the MCP catalog, and the planned Files daily-note frontmatter all flatten scalars). Older MCP servers ignore unknown top-level keys [F].
- [U] What HealthKit reports per source when Watch and iPhone overlap (each source's raw sum, or the share HealthKit kept after its own deduplication). Default that ships: export what `sumQuantity(for:)` returns and document the sum as not comparable with `total`.
- Failure is soft: if the by-source query throws, `total` is still exported and the category gets no `source_totals` entry. The category is not marked unavailable.
- Seam between issues A, B and H: A adds `fetchCumulativeTotalsBySource(store:type:from:to:unit:categoryID:) async throws -> [QuantitySampleDTO]` next to `fetchCumulativeTotal`. It returns one DTO per source with `categoryID` = `"<categoryID>.by_source"`, `startDate` = `from`, `endDate` = `to`, `value` = that source's sum, `unit` = the unit string, and the real `sourceName` and `sourceBundleID`. The category's `fetchSummarySamples` returns the deduplicated DTO plus these; `summarize` sums only DTOs whose `categoryID` equals the category id for `total` and turns the `.by_source` DTOs into `SummaryFragment.sourceTotals`. Normalizer buckets them by `startDate` with the day's total, so no Normalizer change is needed. They never reach `samples/*.json` (that path calls `fetch`).
- `SummaryFragment.sourceTotals: [SourceTotal]?` with `SourceTotal { sourceName, sourceBundleID, total }`, encoded only into the top-level `source_totals` object (never inside `metrics`), `unit` taken from the fragment.

### 4.5a Workout field keys

All new `WorkoutDTO` fields are optional and absent when not set (`encodeIfPresent` in both payloads; synthesized `Codable` already omits `nil` in samples/workouts.json). Existing keys stay byte-identical; this is checked by the MCP fixture compare.

| summary.json `workouts[]` and workouts/*.json | samples/workouts.json `workout` | Type | Set by issue |
|---|---|---|---|
| `source_name` | `sourceName` | string | F |
| `source_bundle_id` | `sourceBundleId` | string | F |
| `elapsed_seconds` | `elapsedSeconds` | number (s) | F |
| `moving_seconds` | `movingSeconds` | number (s) | F |
| `moving_time_method` | `movingTimeMethod` | `"workout_events"` | F |
| `heart_rate_method` | `heartRateMethod` | `"workout_statistics"` or `"samples_in_window"` | F sets `workout_statistics` in `HKWorkoutMapping.map` whenever `avg_hr` comes from statistics; G sets `samples_in_window` |
| `heart_rate_sample_count` | `heartRateSampleCount` | int | G |
| `effort_score` | `effortScore` | number | G |
| `effort_score_kind` | `effortScoreKind` | `"rated"` or `"estimated"` | G |
| `heart_rate_recovery_one_minute_bpm` | `heartRateRecoveryOneMinuteBpm` | int (bpm) | G |

Issue A adds a copy helper on `WorkoutDTO` that returns a new value with selected optional fields replaced and every other field kept (`id`, route, zones, intervals, source and time fields included). G uses it to add heart rate, effort and recovery to a DTO built by F's mapping without dropping F's fields.

### 4.6 Heart-rate fallback for workouts without statistics

- When `workout.statistics(for: heartRate)` has an average: `avg_hr` and `max_hr` as today and `heart_rate_method: "workout_statistics"`.
- When it has no average: query `heartRate` samples from any source with `startDate` in `[start_date, end_date)` (`.strictStartDate`). If the workout has pause or motion-pause events (4.4), keep only samples whose `startDate` lies in an active interval. Drop non-finite and non-positive values.
- With at least 3 samples left: `avg_hr` = arithmetic mean rounded to 0.1, `max_hr` = maximum, `heart_rate_method: "samples_in_window"`, `heart_rate_sample_count` = number used. Fewer than 3: no heart-rate fields.
- `heart_rate_method` is present exactly when `avg_hr` is present. `heart_rate_sample_count` is present only for `samples_in_window`.
- The window can include samples that belong to a different workout or source that overlaps in time. That is the stated meaning of `samples_in_window`.
- Heart-rate zones keep using the workout's associated samples only (`predicateForObjects(from: workout)`); third-party workouts without associated samples still have no zones. Out of scope.
- Instant message: the fallback runs inside the existing 15 s fetch budget of `AutomaticWorkoutHealthSource`. On timeout, error or too few samples the message is sent without heart rate. On iOS 27 the HR query is skipped if the limited-history boundary for `heartRate` is later than the workout start (no stop: the message is per workout and heart rate is already optional).
- [U] Whether Watch heart-rate samples are in HealthKit on the phone when a third-party phone app saves its workout. Default that ships: the instant message may lack heart rate that the evening export then has.
- Failure is soft: a throwing HR query leaves the workout without heart rate; the workout and the category stay exported.

### 4.7 Effort score

- iOS 18 and later only. One `HKWorkoutEffortRelationshipQuery` per run, predicate `HKQuery.predicateForObjects(with:)` on the UUIDs of the run's workouts, `anchor: nil`, options `.mostRelevant`. The query is stopped after the first results handler call. 10 s timeout.
- For each relationship, take its `samples`. Prefer a `workoutEffortScore` sample (`effort_score_kind: "rated"`) over `estimatedWorkoutEffortScore` (`"estimated"`); among several of the same kind take the latest `endDate`. Value in `HKUnit.appleEffortScore()`, rounded to 0.1, as `effort_score`.
- Omitted on iOS 17, when nothing is related, on timeout and on error. No field means "not available", not "zero".
- Not in the instant message: a rating is usually added after the workout is saved, so it would be missing in most messages and would only change the consent text.
- [U] That the relationship query accepts a UUID predicate on workouts, that `.mostRelevant` returns the rated score when both exist, and whether read authorization for both effort types is required. Default that ships: request both types, apply the preference rule above to whatever is returned.

### 4.8 Heart rate recovery (1 minute)

- Query `heartRateRecoveryOneMinute` samples with `startDate` in `[from, min(to + 1 h, now))`.
- Match each sample to the workout from the same run with the latest `end_date` such that `end_date <= sample.startDate + 120 s` and `sample.startDate - end_date <= 30 min`. If the sample has `HKMetadataKeyHeartRateRecoveryActivityType`, the workout's `HKWorkoutActivityType` raw value must equal it. A workout matched by several samples keeps the one with the latest `startDate`.
- Workout field `heart_rate_recovery_one_minute_bpm`: the sample value in count/min, rounded to an integer. Unmatched samples are not exported (no daily metric, no samples file): the value only means something next to its workout.
- Not in the instant message, for the same reason as effort: it is written after the workout ends.
- [U] The real offset between workout end and the recovery sample's `startDate`, and whether the value is the drop or the heart rate after one minute. Default that ships: the 120 s / 30 min window above, and the label "HR recovery (1 min)" without a claim about direction.

### 4.9 Lowest heart rate during sleep (`sleep_heart_rate`)

- Same day attribution as `respiratory_rate` [F]: sessions from `SleepCategory.fetchSummarySamples(from:to:)` (24 h lookback, 3 h gap rule, session dated by its `sleepEnd`); heart-rate samples from any source whose `startDate` lies inside an asleep stage interval (core, deep, REM, unspecified; not in-bed, not awake) of one of those sessions. All sessions that end on the day count, naps included, as for respiratory rate.
- Keys: `min` (int, rounded), `avg` (int, rounded arithmetic mean), `sample_count` (int), `min_at` (the `startDate` of the lowest sample, earliest on ties, ISO 8601 UTC). Unit `bpm`. Wake-dated.
- Fewer than 3 samples on a day: no fragment for that day.
- Static helper for the fixture wrapper: `SleepHeartRateCategory.sleepSamples(_ rates: [QuantitySampleDTO], sessions: [SleepSessionSample]) -> [QuantitySampleDTO]`, the same shape as `RespiratoryRateCategory.sleepSamples`.
- No raw samples file: the inputs are heart-rate samples that `samples/heart_rate.json` already holds when Heart Rate is enabled. `fetch` returns `[]`.

### 4.10 Baselines for resting HR, HRV and weight

Generalize `WristTemperatureBaseline` into a reusable `PersonalBaseline` in `Packages/HealthCore/Sources/HealthCore/Analysis/`. Wrist temperature keeps its own keys and same-source rule; it may call the shared code only if its output stays byte-identical.

| | `resting_heart_rate` | `hrv_sdnn` | `body_mass` |
|---|---|---|---|
| Daily value | latest sample of the day by `startDate` (today's `value`, unrounded) | mean of the day's samples (today's `avg`, unrounded) | latest sample of the day by `startDate` (unrounded) |
| Window | previous 28 local days, excluding the day itself | same | same |
| Minimum days with a value | 7 | 7 | 3 |
| Baseline | mean of the daily values, each day equal weight | same | same |
| Keys | `baseline_bpm`, `deviation_bpm` | `baseline_ms`, `deviation_ms` | `baseline_kg`, `deviation_kg` |
| Rounding | 0.1 | 0.1 | 0.01 |

- `deviation_*` = unrounded daily value minus unrounded baseline, then rounded. Day assignment uses `startDate` in the export timezone, as the categories do today.
- Keys present on every day that has a value: `baseline_days` (days in the window with a value), `baseline_window_days` (`28`), `baseline_minimum_days` (7, 7 or 3), `baseline_method` (`"pulsecommit_mean_of_previous_daily_values"`). `baseline_*`/`deviation_*` only when `baseline_days >= baseline_minimum_days`.
- All sources count, unlike wrist temperature: resting HR and HRV come almost only from the Watch, and a scale change is exactly what a user wants to see.
- Implementation shape: like wrist temperature, `fetchSummarySamples` reads the lookback and returns one synthetic summary sample per day in `[from, to)` carrying the finished fragment. `summarize` given raw samples (the path the MCP fixture wrapper uses) must produce exactly today's keys and nothing new, so fixture bytes do not change before issue H (section 8, rule 6).
- Weight: `body_mass.measured_at` is the `startDate` of the sample that gives `value`, ISO 8601 UTC. It is produced on the summary-sample path only, together with the baseline keys.
- Static pure helpers for the fixture wrapper: `RestingHeartRateCategory.summarySamples(_:from:to:timezone:)`, `HRVCategory.summarySamples(_:from:to:timezone:)`, `BodyMassCategory.summarySamples(_:from:to:timezone:)`, each taking `[QuantitySampleDTO]` that already include the lookback, mirroring `WristTemperatureCategory.summarySamples`.
- Minimums: 7 days for daily Watch values gives one week of history; weight is often measured once or twice a week, so 3 values. Window 28 days matches wrist temperature so the README and text use one wording.

### 4.11 Text in summary.md and Telegram

Rendered by `SummaryMarkdownSerializer` (GitHub standard and verbose, Telegram standard and verbose) and `WorkoutDetailFormatter`. Compact verbosity is unchanged. Numbers use the existing formatters; all labels below are fixed strings.

Daily rows, shown only when the keys exist:

| Section | Row (synthetic example) | Rule |
|---|---|---|
| Activity | `Resting energy: 1600 kcal` | `basal_energy.total` |
| Activity | `Total energy: 2100 kcal` | only when both `active_energy.total` and `basal_energy.total` exist; their sum |
| Activity | `Energy sources: Synthetic Watch 500 · Example Jump App 100 kcal` | `source_totals.active_energy`, only with 2 or more sources, first 3 then `+N more` |
| Activity | `Daylight: 45 min` | `time_in_daylight.total` |
| Heart | `Resting HR: 50 bpm · 28d baseline 52.0 (-2.0)` | baseline part only when `baseline_bpm` exists |
| Heart | `HRV (SDNN): 60 ms · 28d baseline 55.0 (+5.0)` | same rule |
| Heart | `VO₂ max: 45.0 (measured 2026-05-03, 3 d ago)` | when `value` is absent and `latest_value` exists; a measured day shows today's row |
| Heart | `Sleeping HR: min 45 · avg 52 bpm` | `sleep_heart_rate` |
| Body | `Weight: 80.0 kg at 07:10 · 28d baseline 80.50 (-0.50)` | time in the export timezone; baseline part as above |
| Body | `Body fat: 20.0 % · Lean mass: 60.0 kg` | each part only when present |

Workout lines (daily summary and Telegram), in this order after the existing title and time lines:

- `Source: Synthetic Watch` (after the time line).
- `Elapsed: 1h 30m 0s · Moving: 50m 0s` (after the duration line). `Elapsed` only when `elapsed_seconds - duration_seconds >= 60`; `Moving` only when `moving_seconds` exists and differs from `duration_seconds` by 60 s or more. No line when neither applies.
- Heart rate: today's line; for `samples_in_window` append ` (samples in workout window)`.
- `Effort: 7.0 (rated)` or `(estimated)`.
- `HR recovery (1 min): 20 bpm`.

Instant message: title, time, source, duration, elapsed/moving, distance, pace or speed, energy, heart rate (with the samples note), laps, segments. No effort, no recovery, no zones (4.6 to 4.8).

## 5. Consent and upgrade behaviour

### 5.1 New categories for existing users

- `PreferencesStore.defaultCategoryIds` gains `basal_energy`, `time_in_daylight`, `sleep_heart_rate`, `body_composition`. New installs get them on, and onboarding asks for their read types.
- Existing installs are already seeded, so the new categories are off after the upgrade [F]. No migration writes `enabledCategoryIds`: a write would reset export consent for every destination and switch automatic workout delivery off, and the next unattended Shortcuts run would fail on missing consent [F: `Orchestrator` checks consent first and records a consent-required failure].
- Turning one on in Categories works as any category change does today: export consent is asked again per destination at the next manual export, and automatic workout delivery must be re-enabled. This existing behaviour is kept; changing it is out of scope.

### 5.2 HealthKit read authorization

- New file `PulseCommit/HealthKitAdapter/HealthReadTypes.swift` is the single source of read types per category id (`types(for:)`) and for all categories (`all()`), with the iOS 18 guard for effort types. `HealthAuthorizationView.readTypes()` returns `HealthReadTypes.all()`.
- `CategoriesView.toggle` requests `HealthReadTypes.types(for: id)` whenever a category is turned on (generalizing today's two hard-coded ids). HealthKit only shows its sheet for types not yet asked [I].
- Existing categories that gain new types (Workouts: recovery and, on iOS 18+, both effort types): after the upgrade, Home shows one card, "More Health data available", when onboarding is complete and `statusForAuthorizationRequest(toShare: [], read: union of types for enabled categories)` is `.shouldRequest`. Its button requests that union. The card disappears when the status is `.unnecessary`. No prompt at launch, during an export, or from a Shortcuts or background run.
- Until the user answers, HealthKit returns no samples for an undetermined type [U, default: treat as "no data", never as an error]. Every new query inside an existing category fails soft: an error or empty result omits only that field, never marks the category unavailable, never fails the run.
- `HealthStoreAuthorizing` gains `statusForAuthorizationRequest(read:)` and `cumulativeSumsBySource(of:predicate:unit:)`; every test fake implements both.

### 5.3 Export consent

- `HealthExportConsentScope.currentDisclosureVersion` stays `"1"`. New keys and workout fields belong to categories the user already approved; bumping the version would silently stop every scheduled export of every user after the update, which is worse than the change it would announce.
- The webhook payload carries `summary.json` and `summary.md` as built [F, `WebhookPayload.daily`], so it gets every new key, `source_totals` and workout field with no webhook code change.
- Text updates without a version bump: the webhook `formats` sentence adds "source app" to the workout detail list and "per-source energy totals" to the summary. GitHub and Telegram wording already covers "workout files" and "the selected Health data".

### 5.4 Automatic finished-workout message

- `AutomaticWorkoutConsentScope.currentPayloadVersion` becomes `"workout-text-v2"`. The disclosure `fields` sentence adds: source app name, elapsed and moving time, and heart rate computed from heart-rate readings recorded during the workout when the workout has no heart-rate statistics. It keeps "No route, GPS, raw heart-rate samples, ..." (only the average and maximum are sent).
- The bump lands in issue A while the message text changes in F, G and H. `release/1.1.0` is not released until all of them are merged; the transient state on the branch only means a re-approval during development.
- Every existing opt-in lapses once. Today that would be silent (section 2), so 1.1 adds a visible state: when `automaticWorkoutTelegramEnabled` is true and there is no current record for the resolved scope, the Telegram screen shows the workout-messages row as "Needs approval again" and opens the consent sheet; Home shows one line with the same text. Approving creates a new activation; workouts finished before it are not sent (existing activation-date rule).

## 6. Lookbacks and the limited-history stop rule

Existing rule [F] (`HealthHistoryCoverageChecker.validate`, called by the Orchestrator before any read): on iOS 27, when HealthKit positively reports that the authorized history of a type starts after the required start, the whole export stops; required starts include query lookbacks (sleep and wrist temperature already do this). 1.1 follows it for every new lookback. All changes go into `HealthHistoryCoverageChecker.requirements`; `D0` is `startOfDay(from)` in the export timezone.

| Category id | Type(s) | Required start today | Required start in 1.1 |
|---|---|---|---|
| `basal_energy` (new) | `basalEnergyBurned` | - | `from` |
| `time_in_daylight` (new) | `timeInDaylight` | - | `from` |
| `body_composition` (new) | `bodyFatPercentage`, `leanBodyMass` | - | `from` |
| `sleep_heart_rate` (new) | `sleepAnalysis`, `heartRate` | - | `from - 24 h` |
| `resting_heart_rate` | `restingHeartRate` | `from` | `D0 - 28 d` |
| `hrv_sdnn` | `heartRateVariabilitySDNN` | `from` | `D0 - 28 d` |
| `body_mass` | `bodyMass` | `from` | `D0 - 28 d` |
| `vo2_max` | `vo2Max` | `from` | `D0 - 28 d` |
| `workouts` | `workoutType`, `workoutRoute`, `heartRate` | `from` | unchanged, plus `heartRateRecoveryOneMinute` from `from`, plus on iOS 18+ `workoutEffortScore` and `estimatedWorkoutEffortScore` from `from` |
| `active_energy` | `activeEnergyBurned` | `from` | unchanged (per-source query uses the same window) |
| `wrist_temperature` | unchanged | `D0 - 29 d` | unchanged |

- Undetermined types after an upgrade [F, header]: `getEarliestAuthorizedSampleDateForTypes` returns a type "only when the caller has been granted limited read access to that type with a specific earliest readable date"; other types "are silently omitted". A type the user has not been asked about yet is therefore omitted and cannot stop the export; the call itself fails only with an error. So an upgraded install with Workouts on exports exactly as before until the user answers the Home card. [U] Confirm on device that asking for undetermined types does not return an error. Default if it does: issue A keeps the recovery and effort types out of `requirements` until `statusForAuthorizationRequest` reports `.unnecessary` for them.
- Which rule wins for the optional workout fields: the stop rule. If the user positively limited recovery or effort history to start after `from`, the export stops like any other enabled type. Section 5.2's "fails soft" covers query errors and empty results, not a positive limited-history report.
- The four new ids must be in the switch before any of them is registered; otherwise iOS 27 hits `default: throw .checkFailed` and stops every export. A test asserts that every id in `DefaultRegistryFactory` and in `PreferencesStore.defaultCategoryIds` has a case.
- Effect: an iOS 27 user who limited history to fewer than 28 days and has Resting HR, HRV, Body Mass or VO2 Max enabled now gets the existing "Health history is incomplete" stop, which already happens today for Wrist Temperature (on by default) with 29 days. The longest requirement stays 29 days. The existing message already suggests disabling optional categories.
- The HR-recovery query reaches past `to` by up to 1 h (4.8). That is after the export window and not a history requirement.
- The instant message path is per workout and does not stop (4.6).

## 7. MCP server and docs

### 7.1 `mcp/src/schema/catalog.ts`

- `CATALOG` additions (unit, type, aggregation): `basal_energy.total` (kcal, sum); `time_in_daylight.total` (min, sum); `sleep_heart_rate` with `wakeDated: true`: `min` (bpm, min), `avg` (bpm, mean), `sample_count` (count, mean), `min_at` (timestamp); `body_composition`: `body_fat_percent` (%, mean), `lean_mass_kg` (kg, mean), `body_fat_measured_at` and `lean_mass_measured_at` (timestamp); `resting_heart_rate`: `baseline_bpm`, `deviation_bpm` (bpm, mean), `baseline_days`, `baseline_window_days`, `baseline_minimum_days` (days, mean), `baseline_method` (text); the same for `hrv_sdnn` (ms) and `body_mass` (kg) plus `body_mass.measured_at` (timestamp); `vo2_max`: `latest_value` (ml/kg·min, mean), `latest_measured_at` (timestamp), `latest_age_days` (days, max). Add a `min` helper next to `sum`, `mean`, `max`.
- `SAMPLE_CATALOG`: `basal_energy` (kcal, additive), `time_in_daylight` (min, additive), `body_composition` (not additive, `subUnits`: `body_fat` = `fraction` because raw values are HealthKit's 0.0-1.0, `lean_mass` = `kg`).
- `WORKOUT_COLUMNS` and the `list_workouts` columns add `source_name` and `moving_min`. `get_workout` adds `source` (name and bundle id), `elapsed` and `moving` (seconds, with `moving_time_method`), `heart_rate.method` and `heart_rate.sample_count`, `effort` (score and kind), `heart_rate_recovery_one_minute` (bpm).
- `get_day` adds a `source_totals` table (`category`, `source_name`, `source_bundle_id`, `total`, unit per category) read from the new top-level key, with the note that per-source totals are not deduplicated.
- The schema resource says: use `vo2_max.value` for trends, `latest_value` repeats an older measurement; baselines are Pulse Commit's own arithmetic, not Apple's.

### 7.2 Fixtures

`PulseCommitTests/MCPFixtureExportTests.swift` gains synthetic data for the four new categories (`test_everyRegistryCategoryHasSyntheticData`), wrapper cases for the new summary paths (baselines, VO2 carry-forward, sleeping heart rate, per-source energy) that call the categories' static pure helpers the way the wrist-temperature case does, catalog keys for the new metric keys, workouts with source, events, fallback HR, effort and recovery, and the new synthetic source names in its allowlist. `export-v1` is then regenerated. The `stale-v1` fixture is unchanged.

### 7.3 Docs

- `docs/guides/skills/pulse-commit-health/SKILL.md`: new categories and keys, `source_totals` and its non-deduplicated meaning, the new workout fields, VO2 `value` versus `latest_*`, baselines.
- `docs/operations/workout-export-details.md`: source, elapsed and moving time, heart-rate method, effort, recovery, and the updated instant-message field list.
- `README.md`: export example and the "what is exported" list; the upgrade note (new categories are off on existing installs, the Home card for new Health permissions, workout messages need approval again).
- `mcp/README.md`: new columns and fields; the privacy line about source names now also covers workouts.
- `scripts/verify-tone.sh` passes; it does not scan `docs/specs`, so this file was checked by hand.

## 8. Shared files and merge rules

Files more than one item would touch: `HealthAuthorizationView.swift` (read types), `CategoriesView.swift` (toggle), `HealthStoreClient.swift` (coverage switch), `HealthStoreAuthorizing.swift` and every test fake of it, `DefaultRegistryFactory.swift`, `CategoryCatalog.swift`, `PreferencesStore.swift`, `HealthCategory`/`SummaryFragment`, `WorkoutDTO.swift`, `SummaryJSONSerializer.swift`, `WorkoutFilesSerializer.swift`, `SummaryMarkdownSerializer.swift`, `WorkoutDetailFormatter.swift`, `HKWorkoutMapping.swift`, `WorkoutsCategory.swift`, `AutomaticWorkoutConsent.swift`, `MCPFixtureExportTests.swift`, `mcp/fixtures/export-v1/**`, `mcp/src/schema/catalog.ts`.

Rules:

1. Issue A (foundation) owns every shared contract file and lands first. Feature issues own only their new files and the one existing file named in their scope.
2. Feature issues do not register new categories in `DefaultRegistryFactory`, `CategoryCatalog` or `defaultCategoryIds`; issue H does, together with the fixture data, so `test_everyRegistryCategoryHasSyntheticData` never fails in between.
3. Each category exposes its summary logic as a static pure helper (as `WristTemperatureCategory.summarySamples` does) so the fixture wrapper can call it.
4. A PR that changes bytes in `mcp/fixtures/export-v1/**` regenerates them with the README command; fixture files are never merged by hand. On a rebase conflict in them, take either side and regenerate.
5. #78 (workout type mapping, being implemented now) touches `WorkoutDTO`, `HKWorkoutMapping`, `WorkoutDetailFormatter` and `WORKOUT_TYPES`. Issue A and every workout issue start after #78 is merged.
6. Before issue H, no feature issue changes the output of a category's raw-sample `summarize` path, the path the fixture wrapper feeds for every category without a special case. New keys on existing categories (`measured_at`, baselines, `latest_*`, `source_totals`) arrive only through the new summary-sample path, which the wrapper does not call until H adds its cases. Feature issues therefore leave `MCPFixtureExportTests.swift` and `mcp/fixtures/**` untouched; `test_fixtureCoversTheSpecDataset` keeps passing because the key sets do not change.

## 9. Proposed issue split

Order: #78, then A, then B to G in parallel, then H. Every issue: tests first, `swift test --package-path Packages/HealthCore`, the app test suite on the iOS 27.0 simulator (serialized), `scripts/verify-tone.sh`, PR into `release/1.1.0`, synthetic data only.

### A - Foundation: contracts, read types, coverage, consent

- Depends on: #78.
- Scope: `HealthReadTypes` (5.2) for all existing and new ids, wired into onboarding and `CategoriesView.toggle`; Home "More Health data available" card; `HealthStoreAuthorizing.statusForAuthorizationRequest(read:)` and `cumulativeSumsBySource(of:predicate:unit:)` with the live implementation and all fakes; `fetchCumulativeTotalsBySource` helper next to `fetchCumulativeTotal`; coverage table of section 6 in full, with the registry-id test; `SummaryFragment.sourceTotals` (optional, additive) and the `source_totals` top-level serialization (4.5); all new optional `WorkoutDTO` fields with explicit coding keys that leave existing keys byte-identical, both workout payloads emitting them with `encodeIfPresent`; webhook disclosure text (5.3); automatic-workout payload version, disclosure text and the "Needs approval again" state (5.4).
- Files: `HealthReadTypes.swift` (new), `HealthAuthorizationView.swift`, `CategoriesView.swift`, `HomeView.swift`, `HomeContainerView.swift`, `HealthStoreAuthorizing.swift`, `HealthStoreClient.swift`, `HKQuantitySampleMapping.swift`, `SummaryFragment.swift`, `SummaryJSONSerializer.swift`, `WorkoutDTO.swift`, `WorkoutFilesSerializer.swift`, `HealthExportConsent.swift`, `AutomaticWorkoutConsent.swift`, `TelegramDestinationView.swift`, test fakes.
- Tests: every registry and default id has read types and a coverage case; required starts of section 6 per id; `source_totals` JSON shape, ordering, cap and absence; workout payloads with all new fields set and with none set (none set is byte-identical to today); old automatic-workout record no longer current, UI state shows; webhook text.
- Out of scope: any category logic, any markdown, registering categories.

### B - Resting energy, daylight and per-source energy

- Depends on: A.
- Scope: `BasalEnergyCategory`, `TimeInDaylightCategory` (cumulative, raw samples); `ActiveEnergyCategory` and `BasalEnergyCategory` fill `sourceTotals` from by-source DTOs; `ActiveEnergyCategory.summarize` counts only DTOs of its own id for `total`.
- Files: `BasalEnergyCategory.swift` (new), `TimeInDaylightCategory.swift` (new), `ActiveEnergyCategory.swift`.
- Tests: totals per day across a multi-day window; by-source entries never change `total`; by-source failure keeps `total`; synthetic DTOs only.

### C - Personal baselines and weight time

- Depends on: A.
- Scope: `PersonalBaseline` (4.10); `RestingHeartRateCategory`, `HRVCategory`, `BodyMassCategory` with lookback summary samples and static helpers; `body_mass.measured_at`.
- Files: `Analysis/PersonalBaseline.swift` (new), the three category files. `WristTemperatureBaseline.swift` only if its output stays byte-identical.
- Tests: below minimum, exactly at minimum, gaps in the window, the day itself excluded, all sources counted, rounding, DST change inside the window, `summarize` on raw samples gives today's keys.

### D - VO2 max carry-forward

- Depends on: A.
- Scope: 4.3 in `VO2MaxCategory`.
- Files: `VO2MaxCategory.swift`.
- Tests: measured day, carried day with age, older than 28 days, multi-day run, `value` never set on a carried day.

### E - Sleeping heart rate and body composition

- Depends on: A.
- Scope: `SleepHeartRateCategory` (4.9) reusing `SleepSessionSample`; `BodyCompositionCategory` (sub-ids `body_composition.body_fat`, `body_composition.lean_mass`, raw percent as HealthKit's fraction, summary as 0-100).
- Files: `SleepHeartRateCategory.swift` (new), `BodyCompositionCategory.swift` (new).
- Tests: wake-date attribution across midnight, awake and in-bed samples excluded, nap counted, fewer than 3 samples, tie on min; body fat fraction to percent, each half present alone.

### F - Workout source and moving time

- Depends on: #78, A.
- Scope: `HKWorkoutMapping.map` sets `source_name`, `source_bundle_id`, `elapsed_seconds`, `moving_seconds`, `moving_time_method` and, when `avg_hr` comes from statistics, `heart_rate_method: "workout_statistics"` (4.4, 4.5, 4.5a). Reaches the instant message automatically.
- Files: `HKWorkoutMapping.swift`, `HKWorkoutHeartRate.swift` (only if `workoutActiveIntervals` needs a small extraction).
- Tests: pause, motion pause, both, none, events outside the window, moving longer than elapsed, zero-length workout.

### G - Workout enrichment: heart-rate fallback, effort, recovery

- Depends on: #78, A. Parallel with F (different files).
- Scope: new `WorkoutEnrichment` used by `WorkoutsCategory.fetch` (fallback, effort, recovery) and by `AutomaticWorkoutHealthSource` (fallback only, within the 15 s budget, iOS 27 boundary check for `heartRate`). Uses the `WorkoutDTO` copy helper from A. `WorkoutsCategory.fetch` runs twice per export (summary path and samples path), so enrichment and its timeouts run twice; either accept that or cache per run inside the category, but both paths must produce the same fields.
- Files: `WorkoutEnrichment.swift` (new), `WorkoutsCategory.swift`, `AutomaticWorkoutHealthSource.swift`.
- Tests: method field rules, fewer than 3 samples, pause filtering, effort preference rule, iOS 17 path omits effort, recovery matching window and activity-type check, every query failing soft, timeout in the instant path.

### H - Registration, text, fixtures, MCP and docs

- Depends on: B to G.
- Scope: register the four categories (`DefaultRegistryFactory`, `CategoryCatalog` rows, `defaultCategoryIds`); summary.md and Telegram text (4.11) in `SummaryMarkdownSerializer` and `WorkoutDetailFormatter`; fixture data, wrappers and regeneration (7.2); MCP catalog and tools (7.1); docs (7.3).
- Files: `DefaultRegistryFactory.swift`, `CategoryCatalog.swift`, `PreferencesStore.swift` (defaults only), `SummaryMarkdownSerializer.swift`, `WorkoutDetailFormatter.swift`, `MCPFixtureExportTests.swift`, `mcp/fixtures/**`, `mcp/src/**`, `mcp/test/**`, `mcp/README.md`, `README.md`, `SKILL.md`, `workout-export-details.md`.
- Tests: text rows of 4.11 for present and absent keys in GitHub and Telegram flavors; instant message excludes effort and recovery; fixture compare; MCP golden outputs for the new metrics, `source_totals` table and workout fields; an older-catalog check that unknown keys still load.
- May be split into H1 (registration, text, fixtures) and H2 (MCP server and docs, after H1) if it is too large for one PR.

## 10. Needs on-device confirmation

Each item ships with the stated default; the owner's iPhone and Watch confirm or adjust it after merge, before release.

1. `HKWorkout.duration` and `.motionPaused` (4.4). Check an outdoor cycle with auto-pause: compare `duration_seconds`, `moving_seconds` and `elapsed_seconds`.
2. Per-source energy (4.5). Compare `source_totals.active_energy` with the Health app's per-source view on a day with a third-party workout.
3. Heart-rate fallback timing (4.6). Third-party phone-app workout with a Watch on: instant message versus evening export.
4. Effort query (4.7). A Watch strength workout rated in the Fitness app, and one not rated.
5. Recovery sample timing and meaning (4.8). An outdoor run or walk.
6. HealthKit behaviour for undetermined read types after the upgrade, and that the Home card shows and clears (5.2).
7. The "Needs approval again" path for workout messages after the upgrade (5.4).
8. That `getEarliestAuthorizedSampleDateForTypes` omits, and does not fail on, types the user has not been asked about yet (section 6). Default if it fails: keep recovery and effort out of the coverage requirements until their request status is `.unnecessary`.

## 11. What was not verified

- No HealthKit query in this spec was run. Identifiers, availability, units and API names come from the iPhoneOS 27.2 SDK headers; behaviour beyond the header text is marked [U].
- The real offset and meaning of heart-rate recovery samples, the `.mostRelevant` choice for effort, and per-source sums under Watch and iPhone overlap.
- Whether HealthKit shows the authorization sheet for only the undetermined types when the full union is requested is from Apple's documented behaviour [I], not observed.
- SF Symbol names for the new Categories rows are left to issue H.
