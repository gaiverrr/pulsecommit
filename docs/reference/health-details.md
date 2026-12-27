# Telegram health details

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

## Temperature baseline and workout zones

Apple documents [sleeping wrist temperature](https://developer.apple.com/documentation/healthkit/hkquantitytypeidentifier/applesleepingwristtemperature) as an absolute value, so PulseCommit computes its own baseline. It is the mean of nightly means over the previous 28 local days, needs at least five nights, and weights each night equally. Only samples with the same source bundle ID and source name as the latest sample from the current night count, and those fields do not identify a specific watch. Nights are grouped by the local end date of the measurement, and the current night is excluded from its own baseline. With fewer than five earlier nights, the report shows the absolute temperature and how many nights the baseline has so far, with no deviation. The report labels the baseline PulseCommit because it is not Apple's Health baseline.

To get workout zones, enter four increasing whole-number boundaries in Settings → Heart Rate Zones. They are the starting points of zones 2 to 5. The app assumes no default thresholds. HealthKit does not expose Apple Watch zone settings, but you can copy them from the Watch. Zone 1 is everything below the first boundary, and a value exactly on a boundary belongs to the higher zone.

Zone durations use only heart-rate samples attached to the workout. Each reading counts until the next one, for at most 30 seconds, and stops at a pause or the end of the workout. After a resume, the app waits for a fresh reading and ignores readings taken during a pause. Readings with the same timestamp are averaged. Reports label zones as custom and estimated and show heart-rate-covered time next to active workout time, so gaps are not presented as measured. If an imported workout's duration and its pause events disagree by more than one second, the app leaves zones out because it cannot tell where the pauses were. Zones are also left out when readings are missing or boundaries are not set; average and maximum heart rate still appear when available.

Schema `1.0` also has these additive fields. `metrics.wrist_temperature` holds `avg_c`, `sample_count`, baseline night, window and minimum counts, method and source labels, and `baseline_c` and `deviation_c` when available. Workout entries in `summary.json` and `workouts/*.json` can include `heart_rate_zones` with four `lower_bounds_bpm`, five `seconds_by_zone` values ordered Z1 to Z5, `active_seconds`, and the calculation `method`. Covered seconds are the sum of the zone durations. Workout JSON without zones still decodes.
