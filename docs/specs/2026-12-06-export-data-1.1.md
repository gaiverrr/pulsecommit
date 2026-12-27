# Export data additions for 1.1 - requirements spec

Date: 2026-12-06. Status: decisions taken below, revised after two reviews; implementation tracked in GitHub issues split from section 9. Source request: issue #79. Target branch: `release/1.1.0` (rebased on `21dea0a`, which contains #78).

Marking used throughout:

- **[F]** fact - read today in this repository (path given) or in the installed iPhoneOS 27.2 SDK headers (`HealthKit.framework/Headers`).
- **[D]** design decision of this spec, with the reason. **[D, owner may override]** marks the decisions taken by the release coordinator during review (D1 to D4); the owner can reverse any of them.
- **[I]** inference, not confirmed by code, headers or a device.
- **[U]** needs on-device confirmation. Each one names the default that ships until the owner's device says otherwise.

All example values in this file are synthetic. No real health values, workout ids, source names or device names appear here; examples use `Synthetic Watch`, `com.example.*` and round numbers.

---

## 1. Summary

- Four new categories: `basal_energy`, `time_in_daylight`, `sleep_heart_rate`, `body_composition`. On by default for new installs, off after an upgrade, as Sleep Respiratory Rate and Wrist Temperature shipped (README, "on by default for new installs").
- Existing categories get new keys, never new meanings: baselines on `resting_heart_rate`, `hrv_sdnn` and `body_mass`; `measured_at` on `body_mass`; a clearly separate carried-forward VO2 max (`latest_*`) on `vo2_max`; per-source energy in a new top-level `source_totals` object.
- Workouts get source, elapsed and moving time, a heart-rate fallback for workouts without statistics, effort score (iOS 18+) and 1-minute heart rate recovery, in the daily export only. The instant finished-workout message gets only elapsed/moving time and the heart-rate fallback, both inside its disclosed fields, so its consent is unchanged.
- `schema_version` stays `"1.0"`.
- Lookbacks for baselines and VO2 carry-forward are best effort and add no limited-history requirement. Turning on a category still re-asks export consent but no longer switches off automatic workout messages, unless the category is Workouts.

## 2. What the code does today

All [F], read on `release/1.1.0` at `21dea0a`.

- `HealthCategory` (`Packages/HealthCore/Sources/HealthCore/Protocols/HealthCategory.swift`): `fetch` gives raw samples for `samples/<id>.json`; `fetchSummarySamples` gives the summary input; `summarize` folds a day's samples into a `SummaryFragment` whose `metrics` hold only `int`, `double` or `string`.
- `Normalizer` buckets summary samples by `startDate` in the export timezone. Cumulative categories are queried one day at a time. A category whose summary fetch throws is listed in `unavailable_categories` for every day of the run. A day only gets a fragment for a category if at least one summary sample lands on it.
- `SnapshotPipeline` builds `samples/*.json` and `latest_sample_at` only from `category.fetch(from:to:)` results (`SnapshotPipeline.swift`, `latestSampleAt` from `samplesByCategory`). Summary samples never reach either.
- Wake-dated categories (`sleep`, `respiratory_rate`, `wrist_temperature`) return synthetic summary samples anchored at the wake time (`SleepSessionSample`, `RespiratoryRateCategory.sleepSamples`, `WristTemperatureSummarySample`). Sleep sessions are split by a 3-hour gap; a session belongs to the day of its `sleepEnd`; the sleep fetch looks back 24 h.
- `WristTemperatureBaseline`: window 28 days, minimum 5 nights, mean of previous nights from the same source as the latest sample, keys `baseline_c`, `deviation_c`, `baseline_nights`, `baseline_window_days`, `baseline_minimum_nights`, `baseline_method`, `source_name`, `source_bundle_id`.
- `vo2_max`, `resting_heart_rate`, `body_mass`: `value` is the latest sample of the day by `startDate`. `hrv_sdnn.avg` is the plain mean of the day's samples.
- `active_energy.total` comes from `HKStatisticsQuery(.cumulativeSum)` through `fetchCumulativeTotal`. `ActiveEnergyCategory.summarize` sums every `QuantitySampleDTO` it receives.
- Workouts: `HKWorkoutMapping.map` sets `duration_seconds` from `HKWorkout.duration` and `avg_hr`/`max_hr` from `workout.statistics(for: heartRate)`, unrounded. The header says `duration` "takes into account periods that the workout was paused ... based off of the workoutEvents property". `workoutActiveIntervals(start:end:events:)` (`HKWorkoutHeartRate.swift`) removes `.pause` and `.motionPaused` spans. Source name and bundle id exist only on `WorkoutSampleDTO`. `WorkoutDTO` has no `CodingKeys` of its own (synthesized); its nested route and interval types do.
- `AutomaticWorkoutHealthSource` calls only the synchronous `HKWorkoutMapping.map` under a 15 s timeout. `AutomaticWorkoutMessageRenderer` uses `WorkoutDetailFormatter(includesDate: true, includesHeartRateZones: false, remainderStyle: .omitted)`.
- Read types: `HealthAuthorizationView.readTypes()` is the only list; requested in onboarding and from the first-run Home card. `CategoriesView.toggle` requests types only for `respiratory_rate` and `wrist_temperature`.
- `PreferencesStore.enabledCategoryIds` is seeded once from `defaultCategoryIds`. Any change through the setter calls `consentStore.reset()` (every destination) and `invalidateAutomaticWorkoutDelivery()` (consent removed, `automaticWorkoutTelegramEnabled = false`) (`PreferencesStore.swift`, setter at about line 110). Automatic delivery separately requires `workouts` to be enabled (`AppContainer.resolvedAutomaticWorkoutScope`).
- `HealthExportConsentScope` binds consent to the sorted category id list plus `currentDisclosureVersion` (`"1"`). `AutomaticWorkoutConsentScope` binds to chat, topic, token fingerprint, `"1"` and `currentPayloadVersion` (`"workout-text-v1"`).
- The `Orchestrator` checks consent before anything else and records a consent-required failure when it is missing, including in unattended Shortcuts runs.
- `HealthHistoryCoverageChecker.requirements` (`HealthStoreClient.swift`) maps each enabled category id to HealthKit types and a required start; unknown ids hit `default: throw .checkFailed`, which stops every export on iOS 27. Wrist temperature requires `startOfDay(from) - 29 days`; sleep and respiratory rate `from - 24 h`.
- `getEarliestAuthorizedSampleDateForTypes` (iOS 27, `HKHealthStore.h`) returns a date only for types with limited access, omits all others, and is documented as the way "to clamp the startDate of a query predicate".
- `PulseCommitTests/MCPFixtureExportTests.swift` byte-compares `mcp/fixtures/export-v1/**`, requires synthetic data for every registry category, checks summary keys against its own catalog, and re-implements each special summary path in its wrapper switch.
- MCP: `mcp/src/export.ts` reads only known top-level keys. `metricInfo` gives an unknown numeric key its category's unit.
- Privacy texts that enumerate fields: `docs/legal/privacy-policy.md` (webhook paragraph, automatic-message paragraph), the webhook `formats` sentence in `HealthExportConsent.swift`, `AutomaticWorkoutDisclosure.fields`, `PulseCommit/UI/Settings/PrivacyView.swift`, `NSHealthShareUsageDescription` in `project.yml`.

## 3. Item table

"Where": `SJ` summary.json, `MD` summary.md and the Telegram daily message, `IM` instant workout message, `WF` workouts/*.json, `SA` samples/*.json. "Verify": `syn` means covered by synthetic-DTO tests on the simulator (the app has no Health write entitlement, so the simulator cannot seed HealthKit); `dev` means the HealthKit behaviour needs the owner's iPhone and Watch.

| # | #79 item | HealthKit (min iOS, from headers) | New read permission | Coverage requirement | JSON (unit) | Where | Toggle | Verify |
|---|---|---|---|---|---|---|---|---|
| 1 | Resting (basal) energy | `basalEnergyBurned` (iOS 8, kcal, cumulative) | yes | `from` | `metrics.basal_energy.total` (int, kcal) | SJ, MD, SA | new: Resting Energy (Activity) | syn |
| 2a | Source of a workout | `HKWorkout.sourceRevision.source` | no | - | workout `source_name`, `source_bundle_id` | SJ, WF, SA, MD (not IM) | part of Workouts | syn |
| 2b | Source of energy | `HKStatisticsQuery` `.cumulativeSum` + `.separateBySource`, `sumQuantity(for:)` | no | `from` (same as total) | top-level `source_totals.active_energy`, `source_totals.basal_energy` | SJ, MD (both categories) | part of Active Energy / Resting Energy | syn; dev compare (4.5) |
| 3 | HR for third-party workouts | `heartRate` samples in the workout window, any source | no | - | workout `avg_hr`, `max_hr`, `heart_rate_method`, `heart_rate_sample_count` | SJ, WF, SA, MD, IM | part of Workouts | syn; dev for sync timing |
| 4 | Moving vs elapsed time | `workoutEvents` `.pause`, `.resume`, `.motionPaused`, `.motionResumed` (iOS 10) | no | - | workout `elapsed_seconds`, `moving_seconds`, `moving_time_method` | SJ, WF, SA, MD, IM | part of Workouts | syn; dev for `duration` semantics |
| 5 | Workout effort score | `workoutEffortScore`, `estimatedWorkoutEffortScore` (iOS 18), `HKWorkoutEffortRelationshipQuery` (iOS 18) | yes, iOS 18+ | none (D2) | workout `effort_score`, `effort_score_kind` | SJ, WF, SA, MD (not IM) | part of Workouts | syn; dev for the query |
| 6 | HR recovery (1 min) | `heartRateRecoveryOneMinute` (iOS 16, count/min) | yes | none (D2) | workout `heart_rate_recovery_one_minute_bpm` | SJ, WF, SA, MD (not IM) | part of Workouts | syn; dev for timing |
| 7 | VO2 max every day | `vo2Max` (iOS 11) | no | `from` (lookback best effort, D1) | `metrics.vo2_max.latest_value`, `latest_measured_at`, `latest_age_days`, `latest_history_limited` | SJ, MD | part of VO2 Max | syn |
| 8 | Lowest HR during sleep | `heartRate` + `sleepAnalysis` | listed for the new category | `from - 24 h` (sleep, HR) | `metrics.sleep_heart_rate.min`, `avg`, `sample_count`, `min_at` | SJ, MD | new: Sleeping Heart Rate (Heart) | syn |
| 9a | Resting HR baseline | `restingHeartRate` (iOS 11) | no | `from` (D1) | `baseline_bpm`, `deviation_bpm` + meta | SJ, MD | part of Resting HR | syn |
| 9b | HRV baseline | `heartRateVariabilitySDNN` (iOS 11) | no | `from` (D1) | `baseline_ms`, `deviation_ms` + meta | SJ, MD | part of HRV | syn |
| 9c | Weight baseline | `bodyMass` (iOS 8) | no | `from` (D1) | `baseline_kg`, `deviation_kg` + meta | SJ, MD | part of Body Mass | syn |
| 10 | Body fat %, lean mass | `bodyFatPercentage` (iOS 8, `%` as 0.0-1.0), `leanBodyMass` (iOS 8, kg) | yes | `from` | `metrics.body_composition.*` (4.12) | SJ, MD, SA | new: Body Fat & Lean Mass (Sleep · Body · Mind) | syn |
| 11 | Time of weight measurement | `bodyMass` sample `startDate` | no | - | `metrics.body_mass.measured_at` | SJ, MD | part of Body Mass | syn |
| 12 | Time in daylight | `timeInDaylight` (iOS 17, min, cumulative) | yes | `from` | `metrics.time_in_daylight.total` (int, min) | SJ, MD, SA | new: Time in Daylight (Activity) | syn |

Availability guards [F]: the app's minimum is iOS 17, so only the effort types, `appleEffortScoreUnit` and `HKWorkoutEffortRelationshipQuery` (iOS 18) need `if #available(iOS 18.0, *)`. `HKUnit.percentUnit` is documented as `% (0.0 - 1.0)`.

## 4. Decisions

Each decision is [D] unless marked otherwise.

### 4.1 Schema version and older readers

- `schema_version` stays `"1.0"` in every file. All changes are new categories, new keys in existing categories, new optional workout fields and one new optional top-level key (`source_totals`). No existing key changes name, type, unit or meaning; `vo2_max.value`, `body_mass.value`, `resting_heart_rate.value`, `hrv_sdnn.avg`, `duration_seconds`, `avg_hr`, `max_hr`, pace and speed keep today's definition.
- Older MCP servers (before issue H) label an unknown numeric key with its category's unit, so `resting_heart_rate.baseline_days` would show as bpm and `vo2_max.latest_age_days` as ml/kg·min. This is accepted: it affects only servers older than the 1.1 catalog, and renaming keys would not change it because the unit comes from the category, not the key. The key names follow the existing `baseline_nights` and `sample_count` pattern.

### 4.2 New categories versus new keys

A new data type becomes a new category when it is a separate kind of health data a user may want to keep private (basal energy, daylight, sleeping heart rate, body composition): export consent is bound to category ids, so the consent sheet stays honest and the user can leave it off. Values derived from data the category already reads (baselines, `measured_at`, carry-forward, per-source energy) and workout details stay inside their category. Effort and recovery are read under Workouts because they describe the workout and Apple shows them on it.

`sleep_heart_rate` is its own category: under `sleep` it would export heart-rate data while Heart Rate is off; under `heart_rate` it would mix a wake-dated value into a start-dated category. It follows `respiratory_rate`.

### 4.3 VO2 max every day: carry forward in separate keys

- `vo2_max.value` keeps its meaning: the latest sample whose `startDate` falls on that local day.
- For every exported day `d`, the window is `[max(startOfDay(d) - 28 days, boundary), end of d)`, where `boundary` is the iOS 27 earliest authorized date for `vo2Max` if one is reported (D1), and end of `d` is the run's `to` for the last day. If the window has a sample:
  - `latest_value`: the sample with the greatest `startDate`, rounded to 0.1.
  - `latest_measured_at`: that sample's `startDate`, ISO 8601 UTC.
  - `latest_age_days`: whole local calendar days between the local day of `latest_measured_at` and `d`; `0` when measured that day.
  - `latest_history_limited: 1` (int) only when `boundary > startOfDay(d) - 28 days`; absent otherwise. It is an int flag because `MetricValue` and the MCP `ValueType` have no boolean.
- The lookback is a separate query from the `[from, to)` day query and fails soft: if it or the boundary lookup throws, only the `latest_*` keys are dropped; `value` and the category stay.
- No sample in the window: no `latest_*` keys; with no `value` either, the day has no `vo2_max` fragment, as today.
- Produced only on the summary-sample path: `fetchSummarySamples` reads the clamped window and returns one synthetic summary sample per day with `startDate = endDate = startOfDay(d)`, carrying the finished fragment. Static helper: `VO2MaxCategory.summarySamples(_ samples: [QuantitySampleDTO], from:to:timezone:boundary:)`. `summarize` on raw samples keeps today's output exactly.
- `samples/vo2_max.json` still holds only samples from `[from, to)`; lookback samples never reach any samples file or `latest_sample_at` (section 2).
- Reason: a carried value must never be mistaken for a new measurement, so it gets its own keys with date and age, and trends keep using `value`.

### 4.4 Moving versus elapsed time

- `elapsed_seconds` = `end_date - start_date` in seconds, unrounded double, present when positive and finite.
- `moving_seconds` = summed length of `workoutActiveIntervals(start:end:events:)`, unrounded double. Present only when the workout has at least one `.pause` or `.motionPaused` event inside `[start_date, end_date]` and the result is positive and not greater than `elapsed_seconds + 1`. Then `moving_time_method` is `"workout_events"`.
- No such events (typical for apps that save a finished workout in one go): `moving_seconds` and `moving_time_method` are omitted. Moving time is never guessed from speed, route or heart rate.
- `duration_seconds`, pace and speed are unchanged. When `moving_seconds` and `duration_seconds` disagree both are exported as measured.
- `workoutActiveIntervals(start:end:events:)` keeps its signature; issues F and G call it as is.
- [U] Whether `HKWorkout.duration` already subtracts `.motionPaused` spans. Default: export both and let them differ; text shows `Moving` only when it differs from the duration by 60 s or more.

### 4.5 Source attribution

Workouts:

- `source_name` and `source_bundle_id` from `HKWorkout.sourceRevision.source`, set in `HKWorkoutMapping.map`.
- Meaning, used in every doc that mentions it: "the name of the app or device that saved the workout (a Watch name can include your name)".
- JSON: summary.json `workouts[]` and workouts/*.json carry both; samples/workouts.json carries `sourceName` and `sourceBundleId` inside `workout` (4.5a).
- Text: a `Source:` line in summary.md and the Telegram daily message. Not in the instant message (D3).
- The workout's `source_name` next to its `active_energy_kcal` is the direct answer to "which app wrote these calories" for a workout; `source_totals` answers it for the whole day.

Energy per source:

```json
"source_totals": {
  "active_energy": {
    "unit": "kcal",
    "deduplicated": false,
    "sources": [
      { "source_name": "Synthetic Watch", "source_bundle_id": "com.example.watch", "total": 500 },
      { "source_name": "Example Jump App", "source_bundle_id": "com.example.jump", "total": 100 }
    ]
  },
  "basal_energy": { "unit": "kcal", "deduplicated": false, "sources": [ ] }
}
```

- One entry per `HKSource` from `HKStatisticsQuery` with `[.cumulativeSum, .separateBySource]` over the same local-day predicate as the category's `total`; `total` is `sumQuantity(for:)` in kcal rounded to an integer. Entries that round to 0 are dropped.
- Order: `total` descending, then `source_bundle_id`, then `source_name`. At most 20 entries; with more, the first 20 are kept and `"omitted_sources": <count>` is added.
- A category appears only when enabled, available that day and with at least one entry; `source_totals` is absent when none qualifies. `time_in_daylight` has no `source_totals`.
- Meaning, used verbatim in SKILL.md and the MCP schema resource: "Per-source totals as HealthKit reports them; they may not add up to total. Use total for energy balance." The header documents `sumQuantity(for:)` only as "the sum quantity for the given source"; how it relates to HealthKit's cross-source deduplication is not documented [I], which is why `deduplicated` is `false` and the sum is not promised to match.
- Top-level rather than inside `metrics`: `metrics` values are scalars by design, and older MCP servers ignore unknown top-level keys [F].
- Failure is soft: if the by-source query throws, `total` is still exported and the category gets no entry.
- Seam (issues A1, B, H): `fetchCumulativeTotalsBySource(store:type:from:to:unit:categoryID:) async throws -> [QuantitySampleDTO]` next to `fetchCumulativeTotal` returns one DTO per source with `categoryID = "<categoryID>.by_source"`, `startDate = from`, `endDate = to`, `value` = that source's sum, the unit string and the real `sourceName`/`sourceBundleID`. `fetchSummarySamples` returns the deduplicated DTO plus these; `summarize` uses only DTOs whose `categoryID` equals the category id for `total` and turns the `.by_source` DTOs into `SummaryFragment.sourceTotals: [SourceTotal]?` (`SourceTotal { sourceName, sourceBundleID, total }`). They never reach `samples/*.json`.

### 4.5a Workout field keys

`WorkoutDTO` gains explicit `CodingKeys` listing every existing stored property with its current synthesized name (`id`, `type`, `startDate`, `endDate`, `durationMinutes`, `distanceKm`, `activeEnergyKcal`, `avgHeartRate`, `maxHeartRate`, `route`, `heartRateZones`, `durationSeconds`, `distanceMeters`, `recordedIntervals`) plus the new ones below, so samples/workouts.json keys follow the `sourceBundleId` convention of `SampleDTO.swift`. All new properties are optional and omitted when `nil`; both snake_case payloads use `encodeIfPresent`. Existing keys stay byte-identical (checked by the MCP fixture compare).

| Swift property | summary.json / workouts/*.json | samples/workouts.json | Type | Set by issue |
|---|---|---|---|---|
| `sourceName` | `source_name` | `sourceName` | String | F |
| `sourceBundleID` | `source_bundle_id` | `sourceBundleId` | String | F |
| `elapsedSeconds` | `elapsed_seconds` | `elapsedSeconds` | Double (s) | F |
| `movingSeconds` | `moving_seconds` | `movingSeconds` | Double (s) | F |
| `movingTimeMethod` | `moving_time_method` | `movingTimeMethod` | enum, raw `"workout_events"` | F |
| `heartRateMethod` | `heart_rate_method` | `heartRateMethod` | enum, raw `"workout_statistics"` or `"samples_in_window"` | F (statistics), G (samples) |
| `heartRateSampleCount` | `heart_rate_sample_count` | `heartRateSampleCount` | Int | G |
| `effortScore` | `effort_score` | `effortScore` | Double | G |
| `effortScoreKind` | `effort_score_kind` | `effortScoreKind` | enum, raw `"rated"` or `"estimated"` | G |
| `heartRateRecoveryOneMinuteBPM` | `heart_rate_recovery_one_minute_bpm` | `heartRateRecoveryOneMinuteBpm` | Int (bpm) | G |

Issue A1 adds a copy helper on `WorkoutDTO` that returns a new value with selected optional fields replaced and every other field kept. G uses it so F's fields survive enrichment.

### 4.6 Heart-rate fallback for workouts without statistics

- Invariant: `heart_rate_method` is present exactly when `avg_hr` is. F sets `"workout_statistics"` in `HKWorkoutMapping.map` whenever the average comes from statistics; G sets `"samples_in_window"`. H gives every fixture workout with `avg_hr` a method.
- Statistics without an average: query `heartRate` samples from any source with `startDate` in `[start_date, end_date)` (`.strictStartDate`). With pause or motion-pause events (4.4), keep samples whose `startDate` lies in an active interval. Drop non-finite and non-positive values.
- At least 3 samples: `avg_hr` = arithmetic mean, `max_hr` = maximum, both unrounded doubles like the statistics path; `heart_rate_method: "samples_in_window"`, `heart_rate_sample_count` = number used. Fewer than 3: no heart-rate fields.
- The window can include samples of an overlapping workout or source; that is what `samples_in_window` says. With background sampling every few minutes, `max_hr` can understate the real peak; SKILL.md and the workout export doc say so.
- Zones keep using the workout's associated samples only. Out of scope.
- Instant message: the fallback shares the workout fetch's 10 s deadline. On timeout or error the workout waits like one whose samples have not arrived, until 10 minutes after its end. With too few samples after that wait, the message is sent without heart rate. The query start is clamped to the iOS 27 boundary for `heartRate` when one is reported.
- [U] Whether Watch heart-rate samples are on the phone when a third-party phone app saves its workout. Since 1.2.0 the finished-workout message waits for those samples until 10 minutes after the workout end; it can still lack heart rate that the evening export has when they arrive later.
- Failure is soft everywhere.

### 4.7 Effort score

- iOS 18 and later. One `HKWorkoutEffortRelationshipQuery` per run, predicate `HKQuery.predicateForObjects(with:)` on the run's workout UUIDs, `anchor: nil`, options `.default`. Stopped after the first results handler call; 10 s timeout.
- Selection is ours, not `.mostRelevant`: among a relationship's `samples`, prefer `workoutEffortScore` (`effort_score_kind: "rated"`) over `estimatedWorkoutEffortScore` (`"estimated"`); within a kind take the latest `endDate`. Value in `HKUnit.appleEffortScore()`, rounded to 0.1.
- `relationship.samples` are documented as "related to the workout but not any sub-activities" [F]; scores attached to a sub-activity (`relationship.activity`) are ignored.
- Fallback if the UUID predicate is rejected: per workout, an `HKSampleQuery` for each effort type with `HKQuery.predicateForWorkoutEffortSamplesRelated(workout:activity: nil)` (iOS 18 [F]), same selection rule.
- Query start clamped to the iOS 27 boundary for each effort type; never a coverage requirement (D2).
- Omitted on iOS 17, when nothing is related, on timeout and on error. Not in the instant message (D3).
- [U] That the UUID predicate works for the relationship query. Default: the fallback above.

### 4.8 Heart rate recovery (1 minute)

- Query `heartRateRecoveryOneMinute` samples with `startDate` in `[max(from, boundary), min(to + 1 h, now))`; never a coverage requirement (D2).
- Accept a sample only if `HKMetadataKeyHeartRateRecoveryTestType` is absent or is `maxExercise` (1) or `predictionSubMaxExercise` (2) [F, `HKMetadataEnums.h`]; `predictionNonExercise` and `stepTest` are not workout recoveries.
- Match each accepted sample to the run's workout with the latest `end_date` such that `end_date <= sample.startDate + 120 s` and `sample.startDate - end_date <= 30 min`. If `HKMetadataKeyHeartRateRecoveryActivityType` is present it must equal the workout's `HKWorkoutActivityType` raw value. A workout matched by several samples keeps the latest `startDate`.
- Field `heart_rate_recovery_one_minute_bpm`, integer, one name in export and MCP. Unmatched samples are not exported.
- Neutral label "HR recovery (1 min)"; no claim whether the value is a drop or a rate.
- [U] The real offset between workout end and sample. Default: the 120 s / 30 min window.

### 4.9 Lowest heart rate during sleep (`sleep_heart_rate`)

- Sessions from `SleepCategory.fetchSummarySamples(from:to:)` (24 h lookback, 3 h gap rule, dated by `sleepEnd`). Heart rate is queried only within each session's `[sleepStart, sleepEnd]`, any source.
- A heart-rate sample counts if its original `startDate` lies inside an asleep stage interval (core, deep, REM, unspecified) of one of those sessions. Each sample counts once, even when overlapping stage samples from several sleep sources cover it. All sessions ending on the day count, naps included, as for respiratory rate.
- Keys: `min` (int, rounded), `avg` (int, rounded mean), `sample_count`, `min_at` (original `startDate` of the lowest sample, earliest on ties, ISO 8601 UTC, computed before any re-dating). Unit `bpm`, deliberately the same string as `resting_heart_rate` (not `heart_rate`'s `count/min`). Fewer than 3 samples: no fragment.
- Output: one synthetic summary sample per wake day with `startDate = endDate = sleepEnd` of that day's latest session, carrying the finished fragment, like `WristTemperatureSummarySample`. Static helper: `SleepHeartRateCategory.summarySamples(rates: [QuantitySampleDTO], sessions: [SleepSessionSample]) -> [any SampleDTO]`.
- No raw samples file (`fetch` returns `[]`): the inputs are already in `samples/heart_rate.json` when Heart Rate is on.

### 4.10 Baselines for resting HR, HRV and weight

Shared `PersonalBaseline` in `Packages/HealthCore/Sources/HealthCore/Analysis/`. Wrist temperature is unchanged.

| | `resting_heart_rate` | `hrv_sdnn` | `body_mass` |
|---|---|---|---|
| Daily value | latest sample of the day by `startDate` (unrounded) | mean of the day's samples (unrounded) | latest sample of the day by `startDate` (unrounded) |
| Window | previous 28 local days, excluding the day, clamped (D1) | same | same |
| Minimum days with a value | 7 | 7 | 3 |
| Baseline | mean of daily values | mean of daily values | median of daily values |
| Keys | `baseline_bpm`, `deviation_bpm` | `baseline_ms`, `deviation_ms` | `baseline_kg`, `deviation_kg` |
| Rounding | 0.1 | 0.1 | 0.01 |
| `baseline_method` | `pulsecommit_mean_of_previous_daily_values` | same | `pulsecommit_median_of_previous_daily_values` |

- Mean for heart values keeps one method with wrist temperature; median for weight because one mistyped entry or another person on the scale would move a mean of 3 to 10 values a lot.
- `deviation_*` = unrounded daily value minus unrounded baseline, then rounded. Days are local days by `startDate`, as today. All sources count.
- Present on every day with a value: `baseline_days` (days in the clamped window with a value), `baseline_window_days` (`28`), `baseline_minimum_days`, `baseline_method`; `baseline_history_limited: 1` (int flag, no boolean exists in `MetricValue`) only when the iOS 27 boundary is later than `startOfDay(d) - 28 days`, absent otherwise. `baseline_*`/`deviation_*` only when `baseline_days >= baseline_minimum_days`. `baseline_days` counts calendar days by sample start, while wrist temperature's `baseline_nights` counts wake-dated nights.
- The lookback is a separate query from the `[from, to)` day query and fails soft: if it or the boundary lookup throws, only the baseline keys (`baseline_*`, `deviation_*`) are dropped; the day's `value`/`avg`, `measured_at` and the category stay.
- `body_mass.measured_at`: `startDate` of the sample that gives `value`, ISO 8601 UTC.
- Produced only on the summary-sample path: one synthetic summary sample per day with `startDate = endDate = startOfDay(d)` carrying the fragment. `summarize` on raw samples produces exactly today's keys. Static helpers: `RestingHeartRateCategory.summarySamples(_:from:to:timezone:boundary:)`, `HRVCategory.summarySamples(...)`, `BodyMassCategory.summarySamples(...)`, each taking `[QuantitySampleDTO]` including the lookback.
- `samples/*.json` still hold only `[from, to)`; lookback samples never reach a samples file or `latest_sample_at`.

### 4.11 Resting energy and time in daylight

- `basal_energy`: `BasalEnergyCategory`, `isCumulative: true`, `fetchSummarySamples` through `fetchCumulativeTotal` per local day (the Normalizer already splits multi-day runs), plus `fetchCumulativeTotalsBySource` for `source_totals`. `summarize`: `total` = sum of DTOs with its own id, rounded to an integer; unit `kcal`. `fetch`: raw samples for `samples/basal_energy.json`. Today's value grows until midnight like active energy.
- `time_in_daylight`: `TimeInDaylightCategory`, same shape without by-source totals; `total` integer minutes, unit `min`; `samples/time_in_daylight.json`.

### 4.12 Body composition

- `BodyCompositionCategory` reads `bodyFatPercentage` (sub-id `body_composition.body_fat`) and `leanBodyMass` (sub-id `body_composition.lean_mass`), like the nutrition sub-ids.
- Per day and per type, the latest sample by `startDate`:
  - `body_fat_percent` = value in `HKUnit.percent()` times 100, rounded to 0.1; `body_fat_measured_at` = its `startDate`.
  - `lean_mass_kg` rounded to 0.01; `lean_mass_measured_at` = its `startDate`.
  - Each `*_measured_at` only when its value exists.
- Fragment unit `"mixed"`. In `samples/body_composition.json` the body fat value stays HealthKit's 0.0-1.0 with `unit` written as `"fraction"` (not HealthKit's `"%"` string, which would invite a 0-100 reading); lean mass has `unit` `"kg"`.

### 4.13 Text in summary.md and Telegram

Rendered by `SummaryMarkdownSerializer` and `WorkoutDetailFormatter`. Compact verbosity is unchanged.

| Section | Row (synthetic example) | Rule |
|---|---|---|
| Activity | `Resting energy: 1600 kcal` | `basal_energy.total` |
| Activity | `Total energy: 2100 kcal` | only when both `active_energy.total` and `basal_energy.total` exist |
| Activity | `Per source (not additive): Synthetic Watch 500 · Example Jump App 100 kcal` | after the Active energy row, only with 2 or more sources; first 3, then `+N more` where N = remaining listed sources + `omitted_sources` |
| Activity | same row after Resting energy | `source_totals.basal_energy`, same rule |
| Activity | `Daylight: 45 min` | `time_in_daylight.total` |
| Heart | `Resting HR: 50 bpm · 28d baseline 52.0 (-2.0)` | baseline part only when `baseline_bpm` exists |
| Heart | `HRV (SDNN): 60 ms · 28d baseline 55.0 (+5.0)` | same |
| Heart | `VO₂ max: 45.0 (measured 2026-05-03, 3 d ago)` | when `value` is absent and `latest_value` exists; the date is the local date of `latest_measured_at` in the export timezone |
| Heart | `Sleeping HR: min 45 · avg 52 bpm` | `sleep_heart_rate` |
| Body | `Weight: 80.0 kg at 07:10 · 28d baseline 80.50 (-0.50)` | time in the export timezone |
| Body | `Body fat: 20.0 % · Lean mass: 60.00 kg` | each part only when present |

Values that exist today keep their number format (`Weight: 80 kg`, `VO₂ max: 45.1`); fixed decimals apply only to the new parts. A carried VO2 max measured on the exported day before `from` shows `(measured <date>, today)`. Per-source rows list `+N more` after the unit (`... 100 kcal · +2 more`). In the Telegram report the per-source label does not widen the aligned value column (#90).

Workout lines in the daily summary and Telegram, after the existing title and time lines:

- `Source: Synthetic Watch`.
- `Elapsed: 1h 10m 0s · Moving: 55m 0s` after the duration line. `Elapsed` only when `elapsed_seconds - duration_seconds >= 60`; `Moving` only when present and differing from `duration_seconds` by 60 s or more.
- Heart rate line as today; for `samples_in_window` append ` (samples in workout window)`.
- `Effort: 7.0 (rated)` or `(estimated)`.
- `HR recovery (1 min): 20 bpm`.

`WorkoutDetailFormatter` gets flags next to `includesHeartRateZones`: `includesSource`, `includesEffort`, `includesRecovery`. The daily summary sets all to `true`; `AutomaticWorkoutMessageRenderer` sets all three to `false` (D3). A test asserts the instant message never contains `Source:`, `Effort:` or `HR recovery`.

## 5. Consent, privacy texts and upgrade behaviour

### 5.1 D4 - category changes and the two consents [D, owner may override]

- Export consent: unchanged behaviour. Any change of `enabledCategoryIds` resets export consent for every destination, because a new category is new data going to each destination. The next manual export shows the consent sheet per destination; scheduled Shortcuts runs fail with "consent required" until then [F, Orchestrator].
- Automatic workout messages: the setter calls `invalidateAutomaticWorkoutDelivery()` only when `workouts` is added or removed. Turning `basal_energy` or any other non-workout category on or off no longer switches the finished-workout messages off, because their content does not depend on those categories. The automatic-workout configuration revision increments only when `workouts` is added or removed (changed in #90): other category changes cannot change the message, and bumping the revision for them made a toggle during the two Keychain reads of an in-flight scope resolution drop or misreport an approved message. Resolution still rechecks that `workouts` is enabled after those reads. The existing `test_topicCategoryMasterAndResetInvalidationsImmediatelyStopRegistration` still holds (it removes `workouts`); a new test covers adding a non-workout category with messages staying on.
- New categories are not enabled by a migration: a write would reset every destination's consent and break the next unattended run.
- README and release notes say: "New categories are off after the update. Turning one on asks again before the next export to each destination. Finished-workout messages stay on."
- `PrivacyView` "Reset is in your hands" body changes its first sentence to: "Changing a destination or turning a category on or off requires consent again for each destination. Turning other categories on or off keeps finished-workout messages on; changing the Telegram chat, topic or bot token, or turning Workouts off, stops them."

### 5.2 HealthKit read authorization

- New `PulseCommit/HealthKitAdapter/HealthReadTypes.swift`: `types(for categoryID: String) -> Set<HKObjectType>` and `all() -> Set<HKObjectType>`, with the iOS 18 guard for effort types. `HealthAuthorizationView.readTypes()` returns `all()`. `CategoriesView.toggle` requests `types(for:)` whenever a category is turned on.
- Workouts gains `heartRateRecoveryOneMinute` and, on iOS 18+, both effort types. Upgraded users see a Home card when onboarding is complete, Workouts is enabled and `statusForAuthorizationRequest(read: types(for: "workouts"))` is `.shouldRequest`; `Review Health access` requests the same types. The check covers only Workouts types (changed in #90) so the card body stays true when another enabled category has undetermined types, for example State of Mind after an iOS 18 update; other categories ask for their types when turned on (`CategoriesView.toggle`). Verbatim:
  - Title: `More Health data available`
  - Body: `This version can read more workout data for the Workouts category.` (one string on every iOS version)
  - Button: `Review Health access`
  - The card disappears once the status is `.unnecessary` (any answer, including "skip"). No prompt at launch, during an export, or in a Shortcuts or background run.
- Until the user answers, those types return no samples [I] and the fields are omitted. Every new query inside an existing category fails soft: an error or empty result omits that field, never marks the category unavailable, never fails the run.
- `HealthStoreAuthorizing` gains two methods:
  - `statusForAuthorizationRequest(read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus`
  - `cumulativeSumsBySource(of: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> [SourceSum]` with `SourceSum { name: String, bundleIdentifier: String, value: Double }`
- `HealthHistoryDateProviding` (already implemented by `HealthStoreClient`) gains `earliestAuthorizedSampleDate(for type: HKObjectType) async throws -> Date?`, built on the existing `earliestAuthorizedSampleDates(for:)`: `nil` means not limited or pre-iOS 27; errors are thrown and callers treat them as in 4.3 and 4.10. No duplicate on `HealthStoreAuthorizing`. `DefaultRegistryFactory` passes the provider to the categories that clamp (C, D, G).

### 5.3 Export consent text

- The daily export consent version is per destination: `"1"` for GitHub and Telegram, `"2"` for the webhook. Owner decision, 2026-12-25, replacing the earlier choice to keep `"1"` everywhere: the webhook now sends source app and device names that the 1.0.2 disclosure did not list. After the update a webhook user must approve again; until then Home asks and runs aimed at the webhook stop. "All configured destinations" exports to the approved destinations and then fails with an error that names the webhook.
- The webhook `formats` sentence (`HealthExportConsent.swift`) becomes: "One JSON request per exported day: summary.json and the summary.md text for the selected categories, including workout details (times, source app or device, elapsed and moving time, distance, pace, energy, heart rate, effort, 1-minute heart rate recovery, zones, laps and segments), per-source energy totals and State of Mind entries, plus a file list. Raw sample files, workout files and GPX routes are not sent."
- The webhook payload carries `summary.json` and `summary.md` as built [F, `WebhookPayload.daily`], so it needs no code change.

### 5.4 D3 - automatic finished-workout message [D, owner may override]

- `currentPayloadVersion` stays `"workout-text-v1"` and `currentDisclosureVersion` stays `"1"`. No re-approval, no new UI state.
- Fields added to the message and why they are inside the disclosed list ("local start and end time ..., recorded duration, ... average and maximum heart rate"): elapsed time is the difference of the disclosed start and end; moving time is a recorded duration from the workout's own pause events; fallback heart rate sends only an average and a maximum, and no raw samples, as disclosed.
- Not added: source, effort, recovery; enforced by the formatter flags in 4.13.
- Data changes reach the message through F (mapping) and G (fallback); the text change is in H.

### 5.5 Privacy texts

- `docs/legal/privacy-policy.md`, webhook paragraph: the workout list becomes "type, source app or device, start and end time, duration, elapsed and moving time, distance, pace, energy, average and maximum heart rate, effort, 1-minute heart rate recovery, heart-rate zones, laps and segments", plus "per-source energy totals".
- Same file, automatic-message paragraph: "average and maximum heart rate" becomes "average and maximum heart rate (from the workout, or from heart-rate readings recorded during it when the workout has none)", and "recorded duration" becomes "recorded duration, elapsed and moving time". `AutomaticWorkoutDisclosure.fields` gets the same two clarifications; neither version changes (5.4).
- Same file, "How to revoke" (line 42): the second sentence becomes "Replacing the Telegram bot token, changing the chat or topic, turning the Workouts category off, or using Reset all data also disables automatic workout delivery. Turning other categories on or off does not." The hosted policy PR carries the same change.
- `PrivacyView`: the sentence in 5.1. Its other paragraphs list no workout fields and stay.
- `NSHealthShareUsageDescription` (`project.yml`): the second sentence becomes "If you separately turn on finished-workout messages, it also reads recently saved workouts and their heart-rate readings in the background and sends one text summary to the Telegram chat and optional topic you approve." The first sentence already covers new categories ("data you select").
- The hosted policy at pulsecommit.app/privacy is a separate pulsecommit-web PR and needs the owner's explicit authorization to publish.

## 6. Lookbacks and the limited-history stop rule

### 6.1 D1 and D2 [D, owner may override]

The 2026-09-23 owner rule stops the whole export when iOS 27 positively reports insufficient history for an enabled category. This spec reads it as applying to the data of the exported days themselves (their samples, and the 24 h sleep lookback that decides which night belongs to a day), not to derived keys that summarize earlier days:

- D1: the baseline and VO2 carry-forward lookbacks add no coverage requirement. Required start for `resting_heart_rate`, `hrv_sdnn`, `vo2_max` and `body_mass` stays `from`. The lookback query starts at `max(startOfDay(from) - 28 days, earliestAuthorizedSampleDate(for: type))`, as `HKHealthStore.h` recommends. Minimums apply to the clamped window, `baseline_days` reports the real count, and `baseline_history_limited` / `latest_history_limited` say when the window was cut.
- D2: `heartRateRecoveryOneMinute`, `workoutEffortScore` and `estimatedWorkoutEffortScore` are never coverage requirements; their queries are clamped to the boundary; the field is absent when nothing is found.
- Wrist temperature keeps its existing 29-day coverage stop, which is inconsistent with D1. Aligning it is out of scope for 1.1; a follow-up issue is to be filed.
- Last-N-days presets (Home and Shortcuts, 7 and 30 days) may drop up to 2 of the oldest days when limited history does not cover them, and the run carries a visible note in History (#105). Every other mode still stops.

### 6.2 Required starts in 1.1

`D0` is `startOfDay(from)` in the export timezone.

| Category id | Type(s) | Required start |
|---|---|---|
| `basal_energy` (new) | `basalEnergyBurned` | `from` |
| `time_in_daylight` (new) | `timeInDaylight` | `from` |
| `body_composition` (new) | `bodyFatPercentage`, `leanBodyMass` | `from` |
| `sleep_heart_rate` (new) | `sleepAnalysis`, `heartRate` | `from - 24 h` |
| `resting_heart_rate`, `hrv_sdnn`, `body_mass`, `vo2_max` | unchanged | `from` (unchanged, D1) |
| `workouts` | `workoutType`, `workoutRoute`, `heartRate` | `from` (unchanged; recovery and effort excluded, D2) |
| `active_energy` | `activeEnergyBurned` | `from` (unchanged) |
| `wrist_temperature` | `appleSleepingWristTemperature` | `D0 - 29 d` (unchanged) |

- The four new ids must be in the switch before they are registered, or iOS 27 hits `default: throw .checkFailed`. A test asserts that every id in `DefaultRegistryFactory` and `PreferencesStore.defaultCategoryIds` has a case.
- The recovery query reaches up to 1 h past `to`; that is after the window and not a requirement.

## 7. MCP server and docs

### 7.1 `mcp/src/schema/catalog.ts`

- New aggregation `last` (the value of the latest day in the bucket), next to `sum`, `mean`, `max`, `min`; add `min` and `last` helpers.
- `CATALOG`: `basal_energy.total` (kcal, sum); `time_in_daylight.total` (min, sum); `sleep_heart_rate` (`wakeDated: true`): `min` (bpm, min), `avg` (bpm, mean), `sample_count` (count, mean), `min_at` (timestamp); `body_composition`: `body_fat_percent` (%, mean), `lean_mass_kg` (kg, mean), both `*_measured_at` (timestamp); `resting_heart_rate`: `baseline_bpm`, `deviation_bpm` (bpm, mean), `baseline_days`, `baseline_window_days`, `baseline_minimum_days` (days, mean), `baseline_method` (text), `baseline_history_limited` (int flag `1`, no unit, aggregation max); the same for `hrv_sdnn` (ms) and `body_mass` (kg) plus `body_mass.measured_at` (timestamp); `vo2_max`: `latest_value` (ml/kg·min, last), `latest_measured_at` (timestamp), `latest_age_days` (days, last), `latest_history_limited` (int flag `1`, no unit, aggregation max).
- `SAMPLE_CATALOG`: `basal_energy` (kcal, additive), `time_in_daylight` (min, additive), `body_composition` (not additive; `subUnits`: `body_fat` = `fraction`, `lean_mass` = `kg`).
- `list_workouts` and `get_day` workout columns add `source_name` and `moving_min` (`moving_seconds / 60` rounded to the nearest integer, like `duration_minutes`). `get_workout` adds `source` (name and bundle id), `elapsed` and `moving` (seconds, with `moving_time_method`), `heart_rate.method`, `heart_rate.sample_count`, `effort` (score, kind), `heart_rate_recovery_one_minute_bpm`.
- `get_day` adds a `source_totals` table (`category`, `source_name`, `source_bundle_id`, `total`, unit per category, `deduplicated`) with the meaning sentence of 4.5.
- Schema resource: use `vo2_max.value` for trends, `latest_value` repeats an older measurement; baselines are Pulse Commit's arithmetic, not Apple's; `*_history_limited` is `1` when the window was cut by limited Health history and absent otherwise.

### 7.2 Fixtures

`MCPFixtureExportTests.swift` gains synthetic data for the four new categories, wrapper cases calling the static helpers named in 4.3, 4.9 and 4.10 and the by-source path of 4.5, catalog keys for new metric keys, workouts with source, events, both heart-rate methods, effort and recovery, and the new synthetic source names in its allowlist. `export-v1` is then regenerated. `stale-v1/2026-05-09` is copied again from `export-v1` with its three extra files kept, as `mcp/fixtures/README.md` requires when that day changes (#90).

### 7.3 Docs

- `SKILL.md`: new categories and keys; `source_totals` with the meaning sentence; the workout fields, with `source_name` described as in 4.5 and the note that it answers "which app wrote this workout's calories"; `max_hr` from samples may understate; VO2 `value` versus `latest_*`; baselines and `*_history_limited`.
- `docs/operations/workout-export-details.md`: source, elapsed and moving time, heart-rate method and its limits, effort, recovery; the instant message adds elapsed/moving and fallback heart rate, and never source, effort or recovery.
- `README.md`: export example, "what is exported", and the upgrade note of 5.1 plus the Home card.
- `mcp/README.md`: new columns and fields; the privacy line about source names covers workouts.
- `scripts/verify-tone.sh` passes; it does not scan `docs/specs`, so this file is checked by hand.

## 8. Shared files and merge rules

1. A1 owns the HealthCore contract files and the `HealthStoreAuthorizing` protocol with all fakes; A2 owns the app-side read types, Home card, coverage switch, consent and privacy texts. After B to G, H owns every remaining shared file (`DefaultRegistryFactory`, `CategoryCatalog`, `defaultCategoryIds`, `SummaryMarkdownSerializer`, `WorkoutDetailFormatter`, `MCPFixtureExportTests`, fixtures, `catalog.ts`). Feature issues own only their new files and the existing files named in their scope.
2. Feature issues do not register categories; H does, together with fixture data.
3. Each category exposes its summary logic as the static pure helper named in section 4.
4. Before H, no issue changes a category's raw-sample `summarize` output; new keys on existing categories arrive only through the summary-sample path, which the fixture wrapper does not call until H. Feature issues leave `MCPFixtureExportTests.swift` and `mcp/fixtures/**` untouched.
5. A PR that changes fixture bytes regenerates them with the README command; fixture files are never merged by hand.
6. #78 is merged (`21dea0a`); `WorkoutDTO.WorkoutType` is now the full list and its decoder maps unknown raw values to `other`.

## 9. Proposed issue split

Order: A1, then A2 and B to G in parallel (B to G need only A1), then H. Every issue: tests first, `swift test --package-path Packages/HealthCore`, the app suite on the iOS 27.0 simulator (serialized), `scripts/verify-tone.sh`, PR into `release/1.1.0`, synthetic data only.

### A1 - HealthCore and protocol contracts

- Scope: `SummaryFragment.sourceTotals` and the top-level `source_totals` serializer (4.5); `WorkoutDTO` new fields, explicit `CodingKeys`, both payloads with `encodeIfPresent`, copy helper (4.5a); the two `HealthStoreAuthorizing` methods with live implementations and `HealthHistoryDateProviding.earliestAuthorizedSampleDate(for:)` (5.2); `fetchCumulativeTotalsBySource`.
- Files: `SummaryFragment.swift`, `SummaryJSONSerializer.swift`, `WorkoutDTO.swift`, `WorkoutFilesSerializer.swift`, `HealthStoreAuthorizing.swift`, `HealthStoreClient.swift` (methods only), `HKQuantitySampleMapping.swift`, and every fake: `PulseCommitTests/PlanSmokeTests/FakeHealthStore.swift`, `StepsCategoryDeduplicationTests.swift`, `QuantityCategorySummarizationTests.swift`, `AutomaticWorkoutHealthSourceTests.swift`.
- Tests: `source_totals` shape, order, cap, `omitted_sources`, `deduplicated`, absence; workout payloads with all new fields and with none (none is byte-identical to today); samples/workouts.json keys; "copy keeps every unspecified field"; by-source helper DTO shape.
- Out of scope: categories, text, read types, coverage, consent.

### A2 - App: read types, Home card, coverage, consent and privacy texts

- Depends on: A1.
- Scope: `HealthReadTypes`, onboarding and `CategoriesView.toggle` (5.2); Home card with the verbatim strings and `HomeViewModel` status check; coverage cases for the four new ids (6.2) and the registry-id test; D4 change in `PreferencesStore` (5.1); webhook `formats` sentence and `AutomaticWorkoutDisclosure.fields` clarifications (5.3, 5.5); `PrivacyView`, `privacy-policy.md`, `NSHealthShareUsageDescription`.
- Files: `HealthReadTypes.swift` (new), `HealthAuthorizationView.swift`, `CategoriesView.swift`, `HomeView.swift`, `HomeContainerView.swift`, `HomeViewModel.swift`, `HealthStoreClient.swift` (coverage switch only), `PreferencesStore.swift` (setter only), `HealthExportConsent.swift`, `AutomaticWorkoutConsent.swift` (text only, versions unchanged), `PrivacyView.swift`, `docs/legal/privacy-policy.md`, `project.yml`.
- Tests: every default and registry id has read types and a coverage case; required starts unchanged for existing ids; enabling a non-workout category resets export consent and keeps automatic messages; toggling Workouts still invalidates them; card shown for `.shouldRequest`, hidden for `.unnecessary`; payload versions unchanged; only the webhook export disclosure version is `"2"`.
- Out of scope: category logic, markdown, registration, the hosted privacy page (separate pulsecommit-web PR with owner authorization).

### B - Resting energy, daylight and per-source energy

- Depends on: A1.
- Scope: 4.11 and the by-source part of 4.5 for `active_energy` and `basal_energy`.
- Files: `BasalEnergyCategory.swift` (new), `TimeInDaylightCategory.swift` (new), `ActiveEnergyCategory.swift`.
- Tests: per-day totals over a multi-day window; by-source DTOs never change `total`; by-source failure keeps `total`.
- Out of scope: registration, text, MCP.

### C - Personal baselines and weight time

- Depends on: A1.
- Scope: 4.10 with D1 clamping.
- Files: `Analysis/PersonalBaseline.swift` (new), `RestingHeartRateCategory.swift`, `HRVCategory.swift`, `BodyMassCategory.swift`.
- Tests: below, at and above minimum; gaps; day excluded; clamped window with `baseline_history_limited`; mean versus median; rounding; DST in the window; raw `summarize` unchanged; no lookback sample in `fetch` output.
- Out of scope: wrist temperature, registration, text.

### D - VO2 max carry-forward

- Depends on: A1.
- Scope: 4.3 with D1 clamping.
- Files: `VO2MaxCategory.swift`.
- Tests: measured day, carried day with age, older than 28 days, clamped window, multi-day run, `value` never set on a carried day, raw `summarize` unchanged.
- Out of scope: text, MCP.

### E - Sleeping heart rate and body composition

- Depends on: A1.
- Scope: 4.9 and 4.12.
- Files: `SleepHeartRateCategory.swift` (new), `BodyCompositionCategory.swift` (new).
- Tests: wake-date attribution across midnight; awake and in-bed excluded; overlapping sleep sources count a sample once; `min_at` keeps the original time; nap counted; fewer than 3 samples; fraction to percent; each body value alone; `"fraction"` unit in raw samples.
- Out of scope: registration, read types, text.

### F - Workout source, elapsed and moving time

- Depends on: A1.
- Scope: `HKWorkoutMapping.map` sets source, `elapsed_seconds`, `moving_seconds`, `moving_time_method` and `heart_rate_method: "workout_statistics"` (4.4, 4.5, 4.6). `workoutActiveIntervals` keeps its signature.
- Files: `HKWorkoutMapping.swift`.
- Tests: pause, motion pause, both, none, events outside the window, moving longer than elapsed, zero-length workout, method set exactly when `avg_hr` is.
- Out of scope: async queries, text.

### G - Workout enrichment: heart-rate fallback, effort, recovery

- Depends on: A1. Parallel with F.
- Scope: new `WorkoutEnrichment` used by `WorkoutsCategory.fetch` (fallback, effort, recovery) and by `AutomaticWorkoutHealthSource` (fallback only, inside the shared 15 s deadline, clamped). Uses the copy helper. `WorkoutsCategory.fetch` runs on both the summary and the samples path; both must produce the same fields (cache per run or accept two queries).
- Files: `WorkoutEnrichment.swift` (new), `WorkoutsCategory.swift`, `AutomaticWorkoutHealthSource.swift`.
- Tests: method and count rules, fewer than 3 samples, pause filtering, effort preference and sub-activity exclusion, iOS 17 path, UUID-predicate fallback, recovery window, test-type and activity-type checks, every query failing soft, deadline in the instant path.
- Out of scope: zones, text, coverage.

### H - Registration, text, fixtures, MCP and docs

- Depends on: A2 and B to G.
- Scope: register the four categories (`DefaultRegistryFactory`, `CategoryCatalog` rows with SF Symbols chosen there, `defaultCategoryIds`); text of 4.13 including the three formatter flags; fixtures (7.2); MCP (7.1); docs (7.3) and release notes (5.1).
- Files: `DefaultRegistryFactory.swift`, `CategoryCatalog.swift`, `PreferencesStore.swift` (defaults only), `SummaryMarkdownSerializer.swift`, `WorkoutDetailFormatter.swift`, `AutomaticWorkoutMessageRenderer.swift`, `MCPFixtureExportTests.swift`, `mcp/fixtures/**`, `mcp/src/**`, `mcp/test/**`, `mcp/README.md`, `README.md`, `SKILL.md`, `workout-export-details.md`.
- Tests: every row of 4.13 present and absent in both flavors; instant message never has `Source:`, `Effort:` or `HR recovery`; fixture compare; MCP golden outputs for new metrics, `last` aggregation, `source_totals` table and workout fields.
- Out of scope: new data logic. May be split into H1 (registration, text, fixtures) and H2 (MCP and docs).

## 10. Needs on-device confirmation

Each ships with the stated default; the owner's iPhone and Watch confirm or adjust it after merge, before release.

1. `HKWorkout.duration` and `.motionPaused` (4.4): an outdoor cycle with auto-pause, comparing `duration_seconds`, `moving_seconds` and `elapsed_seconds`. A workout without pause events, such as one saved in one go by another app, gets no `moving_seconds`; that applies to the ride described in #79 if its source wrote no pause events.
2. Per-source energy (4.5): compare `source_totals.active_energy` with the Health app's per-source view on a day with a third-party workout.
3. Heart-rate fallback timing (4.6): third-party phone-app workout with a Watch on, instant message versus evening export.
4. Effort query (4.7): a rated and an unrated Watch strength workout; whether the UUID predicate or the fallback is needed.
5. Recovery sample timing (4.8): an outdoor run or walk.
6. Undetermined read types after the upgrade and the Home card showing and clearing (5.2).

Known inconsistency, not a device check: wrist temperature still stops the export with its 29-day coverage requirement while D1 makes the other lookbacks best effort. Follow-up issue to be filed.

## 11. What was not verified

- No HealthKit query in this spec was run. Identifiers, availability, units, metadata enums and API names come from the iPhoneOS 27.2 SDK headers; behaviour beyond the header text is marked [U] or [I].
- The relation between per-source sums and HealthKit's deduplicated total.
- That HealthKit shows its sheet only for undetermined types when the full union is requested [I].
