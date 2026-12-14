# MCP server fixtures

Test data for the Pulse Commit MCP server (spec: `docs/specs/2026-11-28-mcp-server.md`, section 2.12). All of it is synthetic. No real Health data and no real coordinates are committed here.

## `export-v1/` - generated, do not edit by hand

`PulseCommitTests/MCPFixtureExportTests.swift` builds this tree with the app's own code:

- each category from `DefaultRegistryFactory` is wrapped so `fetch` and `fetchSummarySamples` return synthetic DTOs, while `id`, `isCumulative` and `summarize` come from the real category;
- the wrappers run through the real `SnapshotPipeline` and `SnapshotFileSetBuilder`, so metric keys, summary units, day bucketing, `unavailable_categories`, file paths and all four serializers are the app's;
- sleep summaries go through `SleepSessionSample.make`, respiratory rate through `RespiratoryRateCategory.sleepSamples`, and wrist temperature through `WristTemperatureCategory.summarySamples` (the real baseline code), with the same lookbacks the categories use;
- sleeping heart rate goes through `SleepHeartRateCategory.summarySamples` with the heart-rate samples inside each sleep session; resting heart rate, HRV and body mass through their `summarySamples` helpers (the real `PersonalBaseline` code) with a 28-day lookback; VO2 max through `VO2MaxCategory.summarySamples` with the same lookback;
- active and resting energy add one `<id>.by_source` total per source next to the deduplicated total, as `fetchCumulativeTotalsBySource` does, so `summary.json` gets `source_totals`.

- after each exported day, `AgentFilesBuilder` (the code the GitHub sink runs with Agent files on) merges that day into `latest.json`, `index.json`, `daily.csv` and `README.md` at the root of `export-v1/`, in run order. The same call writes the weekly digest of that day's ISO week, so the tree also has `weekly/2026-W18`, `-W19` and `-W20` as `.json` and `.md`. The server must ignore the four files and the folder; `mcp/test/agentFiles.test.ts` checks that in the local, full-tree and truncated-tree modes.

A normal test run regenerates the tree in memory and fails if any file differs from, is missing from, or is extra in `export-v1/`. A serializer or category change therefore fails the app's tests until the fixtures are regenerated.

Regenerate (rewrites `export-v1/` only):

```bash
xcodegen generate
TEST_RUNNER_UPDATE_MCP_FIXTURES=1 xcodebuild test -project PulseCommit.xcodeproj -scheme PulseCommit \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro,OS=27.0' \
  -only-testing:PulseCommitTests/MCPFixtureExportTests/test_generatedExportMatchesCommittedFixture
```

xcodebuild strips the `TEST_RUNNER_` prefix, so the test process sees `UPDATE_MCP_FIXTURES=1`.

The bytes depend on the iOS runtime: raw `unit` strings come from `HKUnit.unitString`, and `JSONEncoder` decides how doubles are printed. The committed tree was generated on the iOS 27.0 simulator. CI picks the newest available iPhone simulator, so a different runtime there can fail the compare without any app change; regenerate on iOS 27.0 or check the diff before accepting new bytes.

### Pipeline runs

Each run has one timezone and one `generated_at`, like one export from the app. No day is written by two runs.

| Run | Days | Timezone | `generated_at` | Notes |
|---|---|---|---|---|
| 1 | 2026-05-01 to 2026-05-07 | Europe/Berlin | 2026-05-08T05:30:00Z | multi-day backfill, so cumulative totals go through the Normalizer's per-day path |
| 2 | 2026-05-09 | Europe/Berlin | 2026-05-10T05:30:00Z | `vo2_max` and `state_of_mind` throw `CategoryUnavailableError` |
| 3 | 2026-05-10 to 2026-05-11 | Europe/Berlin | 2026-05-11T22:10:00Z | limited Health history from 2026-04-20, so baselines and VO2 max carry `*_history_limited: 1` |
| 4 | 2026-05-12 | America/New_York | 2026-05-13T05:00:00Z | second timezone |
| 5 | 2026-05-13 | Europe/Berlin | 2026-05-14T05:30:00Z | no sleep that night (travel day) |
| 6 | 2026-05-14 | Europe/Berlin | 2026-05-14T16:30:00Z | partial day: window ends at `generated_at`, like the app's Today export |

2026-05-08 is the gap: no run exports it.

### What each day is for

| Day | Covers |
|---|---|
| 2026-05-01 | first exported day; wrist temperature with 3 previous nights, so no `baseline_c` or `deviation_c`; body mass below its 3-day baseline minimum; body fat and lean mass; resting energy from two sources |
| 2026-05-02 | nutrition (three meals, all eight keys); sleeping heart rate |
| 2026-05-03 | outdoor run with a route (39 points), laps, VO2 max, rated effort and 1-minute heart-rate recovery; first day with a wrist temperature baseline |
| 2026-05-04 | body mass; resting energy from two sources |
| 2026-05-05 | nutrition, a State of Mind entry; first day with resting heart rate and HRV baselines (7 previous days); sleeping heart rate |
| 2026-05-06 | indoor cycling from a third-party app: heart rate from samples in the workout window, moving time from pause events, estimated effort, heart-rate zones (from the real `HeartRateZoneEstimator`) and segments; VO2 max carried from 2026-05-03 |
| 2026-05-07 | body mass; body fat without lean mass; last day of the backfill run |
| 2026-05-09 | `unavailable_categories: ["vo2_max", "state_of_mind"]`; the dataset has a VO2 max sample and a State of Mind entry that day, and neither appears |
| 2026-05-10 | traditional strength training (no distance), VO2 max, body mass with its first baseline; limited-history flags; sleeping heart rate |
| 2026-05-11 | nutrition |
| 2026-05-12 | America/New_York day, shorter activity window |
| 2026-05-13 | no sleep, respiratory rate, HRV or wrist temperature summary; raw `sleep.json` and `wrist_temperature.json` hold the next night's samples that start before midnight |
| 2026-05-14 | partial day: activity stops at 17:00 local, so no sample ends after `generated_at` (18:30 local); State of Mind entry; body mass, body fat and lean mass; sleeping heart rate |

Every day has steps from two overlapping sources and per-source raw samples. Active energy has a second source (`Fixture Jump App`) every fourth day and resting energy (`Fixture iPhone`) every third day; both overlap a Watch sample, so the deduplicated `total` is the Watch sum while `source_totals` lists both. Time in daylight is missing on every fifth day. Night heart-rate samples (one during the awake stage, which does not count) exist on 2026-05-02, 05-05, 05-10 and 05-14 only, so other days have no `sleep_heart_rate`. Every day except 2026-05-13 has a sleep night that starts before local midnight (summary dated by wake time, raw pre-midnight stages in the previous day's `samples/sleep.json` when that day is in the same run).

### Values that are hand-written, not produced by HealthKit

The HealthKit-to-DTO mapping is not exercised here. In particular:

- Raw sample `unit` strings come from `HKUnit.unitString` for the same units the categories request (`count/min`, `mL/min·kg`, `mL`, ...), computed in the test, not read from a HealthKit query.
- Sleep stage `value` integers are `HKCategoryValueSleepAnalysis` raw values (0 in bed, 2 awake, 3 core, 4 deep, 5 REM), chosen by the test.
- Watch sleep stages carry one metadata key, `HKTimeZone`, set to the day's timezone; the iPhone in-bed sample has none.
- State of Mind labels (`label_3`, `label_6`, `label_9`, `label_12`) are hand-written strings in the app's `label_<n>` format.
- Cumulative summary totals (steps, distance, active and resting energy, time in daylight, activity rings, nutrition) stand in for `HKStatisticsQuery` deduplication: the Watch sample wins where an iPhone sample overlaps it. Summing raw `samples/steps.json` therefore gives roughly twice the summary total, as it would with real data. Per-source energy totals are the plain sum of each source's raw samples, standing in for `.separateBySource`.
- Workout ids (uppercase UUID strings, as `HKWorkoutMapping` writes `uuid.uuidString`), distance, energy and the run and strength workouts' heart-rate statistics are fixed values. The indoor ride's average and maximum heart rate are computed from its own synthetic heart-rate samples. Workout source, elapsed and moving time, heart-rate method, effort and recovery are set by hand, not by `HKWorkoutMapping` or `WorkoutEnrichment`.

One real export should be checked against these before `pulsecommit-mcp` 1.0.0.

### Synthetic identities

`test_committedFixturesContainOnlySyntheticIdentities` checks every file in `export-v1/` and `stale-v1/`:

- `device`: `Fixture iPhone`
- source names: `Fixture iPhone`, `Fixture Watch`, `Fixture Scale`, `Fixture Food Log`, `Fixture Jump App`, `Fixture Ride App`
- source bundle ids: `app.pulsecommit.fixture.iphone`, `app.pulsecommit.fixture.watch`, `app.pulsecommit.fixture.scale`, `app.pulsecommit.fixture.foodlog`, `app.pulsecommit.fixture.jumpapp`, `app.pulsecommit.fixture.rideapp`
- coordinates (`lat`/`lon` in `samples/workouts.json` and `routes/*.gpx`; `workouts/*.json` carries no coordinates): 0.01 to 0.03 degrees, open sea near 0, 0

## `stale-v1/` - by hand

A copy of `export-v1/2026-05-09` with files that an earlier export could have left behind, because commits never delete files:

- `workouts/00000000-0000-4000-8000-0000000000FF-outdoor-run.json` and the matching `routes/*.gpx`: a workout whose id is not in `summary.json` `workouts`;
- `samples/vo2_max.json`: a sample file for a category listed in `unavailable_categories`.

The server must ignore all three. Regeneration does not touch this folder. If `export-v1/2026-05-09` changes, copy it again and keep the three extra files.
