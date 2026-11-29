# MCP server fixtures

Test data for the Pulse Commit MCP server (spec: `docs/specs/2026-11-28-mcp-server.md`, section 2.12). All of it is synthetic. No real Health data and no real coordinates are committed here.

## `export-v1/` - generated, do not edit by hand

`PulseCommitTests/MCPFixtureExportTests.swift` builds this tree with the app's own code:

- each category from `DefaultRegistryFactory` is wrapped so `fetch` and `fetchSummarySamples` return synthetic DTOs, while `id`, `isCumulative` and `summarize` come from the real category;
- the wrappers run through the real `SnapshotPipeline` and `SnapshotFileSetBuilder`, so metric keys, summary units, day bucketing, `unavailable_categories`, file paths and all four serializers are the app's;
- sleep summaries go through `SleepSessionSample.make`, respiratory rate through `RespiratoryRateCategory.sleepSamples`, and wrist temperature through `WristTemperatureCategory.summarySamples` (the real baseline code), with the same lookbacks the categories use.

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
| 3 | 2026-05-10 to 2026-05-11 | Europe/Berlin | 2026-05-11T22:10:00Z | |
| 4 | 2026-05-12 | America/New_York | 2026-05-13T05:00:00Z | second timezone |
| 5 | 2026-05-13 | Europe/Berlin | 2026-05-14T05:30:00Z | no sleep that night (travel day) |
| 6 | 2026-05-14 | Europe/Berlin | 2026-05-14T16:30:00Z | partial day: window ends at `generated_at`, like the app's Today export |

2026-05-08 is the gap: no run exports it.

### What each day is for

| Day | Covers |
|---|---|
| 2026-05-01 | first exported day; wrist temperature with 3 previous nights, so no `baseline_c` or `deviation_c`; body mass |
| 2026-05-02 | nutrition (three meals, all eight keys) |
| 2026-05-03 | outdoor run with a route (39 points), laps, VO2 max; first day with a wrist temperature baseline |
| 2026-05-04 | body mass |
| 2026-05-05 | nutrition, a State of Mind entry |
| 2026-05-06 | indoor cycling with heart-rate zones (from the real `HeartRateZoneEstimator`) and segments |
| 2026-05-07 | body mass; last day of the backfill run |
| 2026-05-09 | `unavailable_categories: ["vo2_max", "state_of_mind"]`; the dataset has a VO2 max sample and a State of Mind entry that day, and neither appears |
| 2026-05-10 | traditional strength training (no distance), VO2 max, body mass |
| 2026-05-11 | nutrition |
| 2026-05-12 | America/New_York day, shorter activity window |
| 2026-05-13 | no sleep, respiratory rate, HRV or wrist temperature summary; raw `sleep.json` and `wrist_temperature.json` hold the next night's samples that start before midnight |
| 2026-05-14 | partial day: activity stops at 17:00 local, so no sample ends after `generated_at` (18:30 local); State of Mind entry; body mass |

Every day has steps from two overlapping sources and per-source raw samples. Every day except 2026-05-13 has a sleep night that starts before local midnight (summary dated by wake time, raw pre-midnight stages in the previous day's `samples/sleep.json` when that day is in the same run).

### Values that are hand-written, not produced by HealthKit

The HealthKit-to-DTO mapping is not exercised here. In particular:

- Raw sample `unit` strings come from `HKUnit.unitString` for the same units the categories request (`count/min`, `mL/min·kg`, `mL`, ...), computed in the test, not read from a HealthKit query.
- Sleep stage `value` integers are `HKCategoryValueSleepAnalysis` raw values (0 in bed, 2 awake, 3 core, 4 deep, 5 REM), chosen by the test.
- Watch sleep stages carry one metadata key, `HKTimeZone`, set to the day's timezone; the iPhone in-bed sample has none.
- State of Mind labels (`label_3`, `label_6`, `label_9`, `label_12`) are hand-written strings in the app's `label_<n>` format.
- Cumulative summary totals (steps, distance, active energy, activity rings, nutrition) stand in for `HKStatisticsQuery` deduplication: the Watch sample wins where an iPhone sample overlaps it. Summing raw `samples/steps.json` therefore gives roughly twice the summary total, as it would with real data.
- Workout ids (uppercase UUID strings, as `HKWorkoutMapping` writes `uuid.uuidString`), distance, energy and the run and strength workouts' heart-rate statistics are fixed values. The indoor ride's average and maximum heart rate are computed from its own synthetic heart-rate samples.

One real export should be checked against these before `pulsecommit-mcp` 1.0.0.

### Synthetic identities

`test_committedFixturesContainOnlySyntheticIdentities` checks every file in `export-v1/` and `stale-v1/`:

- `device`: `Fixture iPhone`
- source names: `Fixture iPhone`, `Fixture Watch`, `Fixture Scale`, `Fixture Food Log`
- source bundle ids: `app.pulsecommit.fixture.iphone`, `app.pulsecommit.fixture.watch`, `app.pulsecommit.fixture.scale`, `app.pulsecommit.fixture.foodlog`
- coordinates (`lat`/`lon` in `samples/workouts.json` and `routes/*.gpx`; `workouts/*.json` carries no coordinates): 0.01 to 0.03 degrees, open sea near 0, 0

## `stale-v1/` - by hand

A copy of `export-v1/2026-05-09` with files that an earlier export could have left behind, because commits never delete files:

- `workouts/00000000-0000-4000-8000-0000000000FF-outdoor-run.json` and the matching `routes/*.gpx`: a workout whose id is not in `summary.json` `workouts`;
- `samples/vo2_max.json`: a sample file for a category listed in `unavailable_categories`.

The server must ignore all three. Regeneration does not touch this folder. If `export-v1/2026-05-09` changes, copy it again and keep the three extra files.
