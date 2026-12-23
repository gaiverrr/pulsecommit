# Workout export details

Pulse Commit exports the workout values that HealthKit provides on each `HKWorkout`. Standard and verbose summaries include the workout's local start and end time, recorded duration, distance, active energy, average and maximum heart rate, and an activity-appropriate average pace or speed when the required source values exist. Compact summaries keep only the workout count.

The `type` field is the snake_case form of the HealthKit activity type (`basketball`, `jump_rope`, `high_intensity_interval_training`), 83 values in total. Running and cycling are split by the indoor flag into `outdoor_run`, `indoor_run`, `outdoor_cycling` and `indoor_cycling`. The deprecated HealthKit types Dance and Dance Inspired Training export `cardio_dance`, and Mixed Metabolic Cardio Training exports `mixed_cardio`. A workout recorded as Other, and any activity type newer than the app, exports `other`. Workout files are named `workouts/<id>-<slug>.json` and routes `routes/<id>-<slug>.gpx`, where the slug is the type with underscores replaced by hyphens (`jump_rope` becomes `jump-rope`). Exports made before version 1.1.0 used `other` for every activity outside the original 11 types. A repeat export of such a day to GitHub writes the new file names and leaves the older `workouts/<id>-other.json` and `routes/<id>-other.gpx` files in the repository; `summary.json` names the current type and is the authoritative list.

`duration_seconds` is HealthKit's recorded workout duration. It can be shorter than the wall-clock interval from `start_date` to `end_date` when the workout was paused. Running, walking, and hiking pace and cycling speed use this duration with the unrounded `distance_meters`; they are not derived from the rounded display values or route points. The existing `duration_minutes` and `distance_km` fields remain for schema 1.0 compatibility.

HealthKit may attach recorded `.lap` and `.segment` events. Pulse Commit keeps positive elapsed intervals wholly inside the workout, preserves overlapping segments, and exports all accepted records in JSON. Summary text shows at most four laps and four segments per workout and reports how many additional records remain in JSON. These are source-recorded elapsed intervals: they are not reconstructed kilometre splits, and segments are not inferred work or rest periods. Point markers, pause/resume events, zero-duration legacy laps, malformed intervals, and event metadata are omitted.

## Fields added in 1.1

- Source: `source_name` and `source_bundle_id` come from the workout's source revision: the name of the app or device that saved the workout (a Watch name can include your name). Summary text shows a `Source:` line.
- Elapsed and moving time: `elapsed_seconds` is `end_date - start_date`. `moving_seconds` is the summed length of the active intervals between pause and motion-pause events, with `moving_time_method: "workout_events"`; it is present only when the workout has at least one pause event inside its interval. Apps that save a finished workout in one go write no such events, so there is no moving time; it is never guessed from speed, route or heart rate. Summary text shows `Elapsed` only when it is at least 60 s longer than the duration, and `Moving` only when it differs from the duration by 60 s or more.
- Heart-rate method: `heart_rate_method` is present exactly when `avg_hr` is. `workout_statistics` means HealthKit's workout statistics. `samples_in_window` means the workout had no statistics, so Pulse Commit used heart-rate samples from any source that start inside the workout (and inside active intervals when it was paused); it needs at least 3 samples and records `heart_rate_sample_count`. The window can include samples of an overlapping workout, and with background sampling every few minutes `max_hr` can understate the real peak. Summary text appends `(samples in workout window)`.
- Effort: on iOS 18 and later, `effort_score` (rounded to 0.1) with `effort_score_kind` `rated` (the user's rating) or `estimated` (Apple's estimate); a rated score is preferred over an estimated one. Scores attached to a sub-activity are ignored.
- Heart rate recovery: `heart_rate_recovery_one_minute_bpm` is an integer from Apple's 1-minute heart rate recovery sample matched to the workout that ended at most 30 minutes before it. The label is neutral (`HR recovery (1 min)`); it does not say whether the value is a drop or a rate.

Every one of these reads fails soft: an error, a timeout or missing Health access omits the field and never marks Workouts unavailable. Until the user answers the Health access request for the new types, effort and recovery are expected to be absent.

All richer fields are optional. A missing distance, energy, heart-rate value, route, or recorded interval does not identify the reason; it can reflect source behavior, sync timing, association, or HealthKit access. Pulse Commit does not label missing data as denied or normal. Heart-rate averages and maxima are HealthKit workout statistics unless `heart_rate_method` is `samples_in_window`. Custom heart-rate zones remain Pulse Commit estimates based on the user's configured boundaries and retain their coverage line.

Automatic finished-workout messages reuse these display semantics for duration, distance, energy, pace or cycling speed, average/maximum heart rate, laps and segments. They add the workout's local date/time and timezone, include elapsed and moving time and the samples-in-window heart rate when present (the fallback runs inside the same 10 s deadline as the workout fetch). A workout with heart rate in its statistics is sent on the first pass. Any other workout waits until Health has a heart-rate sample that starts no earlier than 120 s before the workout end, and until the heart-rate reads succeed. The wait ends 10 minutes after the workout end: the next pass then sends the message with whatever heart rate exists, or without it. With no heart-rate samples in the 24 hours before the end there is no wait. Samples after the end never enter the average or maximum. The messages never include source, effort or recovery, omit custom zones and the “more in JSON” remainder wording, and never attach the manual daily ZIP or include routes/GPS, raw heart-rate samples, full-day data or JSON. The automatic renderer omits non-finite and out-of-range numeric values rather than inventing or overflowing display values. The optional webhook workout event (`event_type: "workout"`) carries the same fields as JSON plus this text without Markdown markup; see `docs/specs/2026-11-26-webhook-destination.md`.

Synthetic standard-summary example:

```text
Workouts (1)
  Outdoor Run
    Time (Europe/Lisbon): 18:02–18:49
    Source: Synthetic Watch
    Duration: 44m 32s · Distance: 8 km
    Elapsed: 47m 0s
    Avg pace: 5:34/km · Active energy: 612 kcal
    Heart rate: avg 152 bpm · max 176 bpm
    Effort: 7.0 (rated)
    HR recovery (1 min): 20 bpm
    Recorded laps (5, elapsed)
      Lap 1: 18:02:00–18:07:00 · 5m 0s
      Lap 2: 18:07:00–18:12:00 · 5m 0s
      Lap 3: 18:12:00–18:17:00 · 5m 0s
      Lap 4: 18:17:00–18:22:00 · 5m 0s
      +1 more lap in JSON
```

HealthKit references: [workout duration](https://developer.apple.com/documentation/healthkit/hkworkout/duration), [workout events](https://developer.apple.com/documentation/healthkit/hkworkoutevent), [laps](https://developer.apple.com/documentation/healthkit/hkworkouteventtype/lap), and [segments](https://developer.apple.com/documentation/healthkit/hkworkouteventtype/segment).
