import XCTest
@testable import HealthCore

final class WorkoutContractTests: XCTestCase {
    private let start = SampleFixtures.iso("2026-05-14T07:00:00Z")

    private func baseWorkout() -> WorkoutDTO {
        WorkoutDTO(
            id: "synthetic-1", type: .outdoorRun, startDate: start,
            endDate: start.addingTimeInterval(3_900), durationMinutes: 60,
            distanceKm: 10, activeEnergyKcal: 600, avgHeartRate: 150.5, maxHeartRate: 170,
            route: [RoutePointDTO(time: start, latitude: 1.5, longitude: 2.5, elevationMeters: 10)],
            heartRateZones: nil, durationSeconds: 3_600, distanceMeters: 10_000,
            recordedIntervals: [
                WorkoutRecordedIntervalDTO(kind: .lap, startDate: start, endDate: start.addingTimeInterval(600), durationSeconds: 600)
            ]
        )
    }

    private func zones() -> WorkoutHeartRateZones {
        WorkoutHeartRateZones(
            lowerBoundsBPM: [100, 120, 140, 160],
            secondsByZone: [600, 600, 600, 600, 600],
            activeSeconds: 3_000,
            method: "synthetic"
        )
    }

    private func fullWorkout() -> WorkoutDTO {
        WorkoutDTO(
            id: "synthetic-2", type: .outdoorCycling, startDate: start,
            endDate: start.addingTimeInterval(4_200), durationMinutes: 65,
            distanceKm: 30, activeEnergyKcal: 700, avgHeartRate: 140, maxHeartRate: 165,
            route: [RoutePointDTO(time: start, latitude: 1.5, longitude: 2.5, elevationMeters: nil)],
            heartRateZones: zones(), durationSeconds: 3_900, distanceMeters: 30_000,
            recordedIntervals: [
                WorkoutRecordedIntervalDTO(kind: .segment, startDate: start, endDate: start.addingTimeInterval(900), durationSeconds: 900)
            ],
            sourceName: "Synthetic Watch",
            sourceBundleID: "com.example.watch",
            elapsedSeconds: 4_200,
            movingSeconds: 3_850.5,
            movingTimeMethod: .workoutEvents,
            heartRateMethod: .samplesInWindow,
            heartRateSampleCount: 42,
            effortScore: 7,
            effortScoreKind: .rated,
            heartRateRecoveryOneMinuteBPM: 20
        )
    }

    private func summaryJSON(_ workout: WorkoutDTO) throws -> String {
        var snapshot = DailySnapshot(date: start, timezone: "UTC", generatedAt: start, deviceName: "Synthetic Phone", appVersion: "1.0")
        snapshot.workouts = [workout]
        snapshot.summaries["active_energy"] = SummaryFragment(metrics: ["total": .int(500)], unit: "kcal")
        return String(decoding: try SummaryJSONSerializer().serialize(snapshot), as: UTF8.self)
    }

    private func samplesJSON(_ workout: WorkoutDTO) throws -> String {
        let sample = WorkoutSampleDTO(categoryID: "workouts", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch", workout: workout)
        let files = try SamplesJSONSerializer().serialize(samplesByCategory: ["workouts": [sample]])
        return String(decoding: try XCTUnwrap(files.first).data, as: UTF8.self)
    }

    private func workoutFileJSON(_ workout: WorkoutDTO) throws -> String {
        String(decoding: try WorkoutFilesSerializer.encodeWorkoutJSON(workout), as: UTF8.self)
    }

    private func object(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    func test_summaryJSON_withoutNewFields_isByteIdenticalToOneZero() throws {
        let expected = """
        {
          "app_version" : "1.0",
          "date" : "2026-05-14",
          "device" : "Synthetic Phone",
          "generated_at" : "2026-05-14T07:00:00Z",
          "metrics" : {
            "active_energy" : {
              "total" : 500,
              "unit" : "kcal"
            }
          },
          "schema_version" : "1.0",
          "state_of_mind" : [

          ],
          "timezone" : "UTC",
          "unavailable_categories" : [

          ],
          "workouts" : [
            {
              "active_energy_kcal" : 600,
              "average_pace_seconds_per_km" : 360,
              "avg_hr" : 150.5,
              "distance_km" : 10,
              "distance_meters" : 10000,
              "duration_minutes" : 60,
              "duration_seconds" : 3600,
              "end_date" : "2026-05-14T08:05:00Z",
              "has_route" : true,
              "id" : "synthetic-1",
              "max_hr" : 170,
              "recorded_intervals" : [
                {
                  "duration_seconds" : 600,
                  "end_date" : "2026-05-14T07:10:00Z",
                  "kind" : "lap",
                  "start_date" : "2026-05-14T07:00:00Z"
                }
              ],
              "start_date" : "2026-05-14T07:00:00Z",
              "type" : "outdoor_run"
            }
          ]
        }
        """
        XCTAssertEqual(try summaryJSON(baseWorkout()), expected)
    }

    func test_workoutFileJSON_withoutNewFields_isByteIdenticalToOneZero() throws {
        let expected = """
        {
          "active_energy_kcal" : 600,
          "average_pace_seconds_per_km" : 360,
          "avg_hr" : 150.5,
          "distance_km" : 10,
          "distance_meters" : 10000,
          "duration_minutes" : 60,
          "duration_seconds" : 3600,
          "end_date" : "2026-05-14T08:05:00Z",
          "has_route" : true,
          "id" : "synthetic-1",
          "max_hr" : 170,
          "recorded_intervals" : [
            {
              "duration_seconds" : 600,
              "end_date" : "2026-05-14T07:10:00Z",
              "kind" : "lap",
              "start_date" : "2026-05-14T07:00:00Z"
            }
          ],
          "schema_version" : "1.0",
          "start_date" : "2026-05-14T07:00:00Z",
          "type" : "outdoor_run"
        }
        """
        XCTAssertEqual(try workoutFileJSON(baseWorkout()), expected)
    }

    func test_samplesJSON_withoutNewFields_isByteIdenticalToOneZero() throws {
        let expected = """
        {
          "category" : "workouts",
          "samples" : [
            {
              "categoryId" : "workouts",
              "sourceBundleId" : "com.example.watch",
              "sourceName" : "Synthetic Watch",
              "workout" : {
                "activeEnergyKcal" : 600,
                "avgHeartRate" : 150.5,
                "distanceKm" : 10,
                "distanceMeters" : 10000,
                "durationMinutes" : 60,
                "durationSeconds" : 3600,
                "endDate" : "2026-05-14T08:05:00Z",
                "id" : "synthetic-1",
                "maxHeartRate" : 170,
                "recordedIntervals" : [
                  {
                    "duration_seconds" : 600,
                    "end_date" : "2026-05-14T07:10:00Z",
                    "kind" : "lap",
                    "start_date" : "2026-05-14T07:00:00Z"
                  }
                ],
                "route" : [
                  {
                    "elevationMeters" : 10,
                    "lat" : 1.5,
                    "lon" : 2.5,
                    "time" : "2026-05-14T07:00:00Z"
                  }
                ],
                "startDate" : "2026-05-14T07:00:00Z",
                "type" : "outdoor_run"
              }
            }
          ],
          "schema_version" : "1.0"
        }
        """
        XCTAssertEqual(try samplesJSON(baseWorkout()), expected)
    }

    func test_summaryJSON_carriesAllNewWorkoutFieldsInSnakeCase() throws {
        let workouts = try XCTUnwrap(try object(summaryJSON(fullWorkout()))["workouts"] as? [[String: Any]])
        try assertSnakeCaseNewFields(try XCTUnwrap(workouts.first))
    }

    func test_workoutFileJSON_carriesAllNewWorkoutFieldsInSnakeCase() throws {
        try assertSnakeCaseNewFields(try object(workoutFileJSON(fullWorkout())))
    }

    private func assertSnakeCaseNewFields(_ json: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(json["source_name"] as? String, "Synthetic Watch", file: file, line: line)
        XCTAssertEqual(json["source_bundle_id"] as? String, "com.example.watch", file: file, line: line)
        XCTAssertEqual(json["elapsed_seconds"] as? Double, 4_200, file: file, line: line)
        XCTAssertEqual(json["moving_seconds"] as? Double, 3_850.5, file: file, line: line)
        XCTAssertEqual(json["moving_time_method"] as? String, "workout_events", file: file, line: line)
        XCTAssertEqual(json["heart_rate_method"] as? String, "samples_in_window", file: file, line: line)
        XCTAssertEqual(json["heart_rate_sample_count"] as? Int, 42, file: file, line: line)
        XCTAssertEqual(json["effort_score"] as? Double, 7, file: file, line: line)
        XCTAssertEqual(json["effort_score_kind"] as? String, "rated", file: file, line: line)
        XCTAssertEqual(json["heart_rate_recovery_one_minute_bpm"] as? Int, 20, file: file, line: line)
        for camel in ["sourceName", "sourceBundleId", "elapsedSeconds", "heartRateMethod"] {
            XCTAssertNil(json[camel], camel, file: file, line: line)
        }
    }

    func test_samplesJSON_carriesAllNewWorkoutFieldsInCamelCase() throws {
        let root = try object(samplesJSON(fullWorkout()))
        let samples = try XCTUnwrap(root["samples"] as? [[String: Any]])
        let workout = try XCTUnwrap(samples.first?["workout"] as? [String: Any])
        XCTAssertEqual(workout["sourceName"] as? String, "Synthetic Watch")
        XCTAssertEqual(workout["sourceBundleId"] as? String, "com.example.watch")
        XCTAssertEqual(workout["elapsedSeconds"] as? Double, 4_200)
        XCTAssertEqual(workout["movingSeconds"] as? Double, 3_850.5)
        XCTAssertEqual(workout["movingTimeMethod"] as? String, "workout_events")
        XCTAssertEqual(workout["heartRateMethod"] as? String, "samples_in_window")
        XCTAssertEqual(workout["heartRateSampleCount"] as? Int, 42)
        XCTAssertEqual(workout["effortScore"] as? Double, 7)
        XCTAssertEqual(workout["effortScoreKind"] as? String, "rated")
        XCTAssertEqual(workout["heartRateRecoveryOneMinuteBpm"] as? Int, 20)
        XCTAssertNil(workout["sourceBundleID"])
        XCTAssertNil(workout["heartRateRecoveryOneMinuteBPM"])
    }

    func test_newWorkoutFields_roundTripThroughCodable() throws {
        let encoded = try JSONEncoder().encode(fullWorkout())
        XCTAssertEqual(try JSONDecoder().decode(WorkoutDTO.self, from: encoded), fullWorkout())
    }

    func test_enumRawValuesMatchSpec() {
        XCTAssertEqual(WorkoutDTO.MovingTimeMethod.workoutEvents.rawValue, "workout_events")
        XCTAssertEqual(WorkoutDTO.HeartRateMethod.workoutStatistics.rawValue, "workout_statistics")
        XCTAssertEqual(WorkoutDTO.HeartRateMethod.samplesInWindow.rawValue, "samples_in_window")
        XCTAssertEqual(WorkoutDTO.EffortScoreKind.rated.rawValue, "rated")
        XCTAssertEqual(WorkoutDTO.EffortScoreKind.estimated.rawValue, "estimated")
    }

    func test_replacing_withNoArguments_keepsEveryField() {
        XCTAssertEqual(fullWorkout().replacing(), fullWorkout())
        XCTAssertEqual(baseWorkout().replacing(), baseWorkout())
    }

    func test_replacing_changesOnlySelectedFields() {
        let original = fullWorkout()
        let updated = original.replacing(
            avgHeartRate: 131.5,
            maxHeartRate: 160,
            heartRateMethod: .workoutStatistics,
            heartRateSampleCount: .some(nil)
        )
        let expected = WorkoutDTO(
            id: original.id, type: original.type, startDate: original.startDate,
            endDate: original.endDate, durationMinutes: original.durationMinutes,
            distanceKm: original.distanceKm, activeEnergyKcal: original.activeEnergyKcal,
            avgHeartRate: 131.5, maxHeartRate: 160, route: original.route,
            heartRateZones: original.heartRateZones, durationSeconds: original.durationSeconds,
            distanceMeters: original.distanceMeters, recordedIntervals: original.recordedIntervals,
            sourceName: original.sourceName, sourceBundleID: original.sourceBundleID,
            elapsedSeconds: original.elapsedSeconds, movingSeconds: original.movingSeconds,
            movingTimeMethod: original.movingTimeMethod, heartRateMethod: .workoutStatistics,
            heartRateSampleCount: nil, effortScore: original.effortScore,
            effortScoreKind: original.effortScoreKind,
            heartRateRecoveryOneMinuteBPM: original.heartRateRecoveryOneMinuteBPM
        )
        XCTAssertEqual(updated, expected)
    }

    func test_replacing_canSetEveryOptionalField() {
        let updated = baseWorkout().replacing(
            distanceKm: 11,
            activeEnergyKcal: 610,
            avgHeartRate: 141,
            maxHeartRate: 171,
            heartRateZones: zones(),
            durationSeconds: 3_601,
            distanceMeters: 11_000,
            recordedIntervals: .some(nil),
            sourceName: "Example App",
            sourceBundleID: "com.example.app",
            elapsedSeconds: 3_900,
            movingSeconds: 3_500,
            movingTimeMethod: .workoutEvents,
            heartRateMethod: .samplesInWindow,
            heartRateSampleCount: 12,
            effortScore: 6.5,
            effortScoreKind: .estimated,
            heartRateRecoveryOneMinuteBPM: 25
        )
        let expected = WorkoutDTO(
            id: "synthetic-1", type: .outdoorRun, startDate: start,
            endDate: start.addingTimeInterval(3_900), durationMinutes: 60,
            distanceKm: 11, activeEnergyKcal: 610, avgHeartRate: 141, maxHeartRate: 171,
            route: baseWorkout().route, heartRateZones: zones(), durationSeconds: 3_601,
            distanceMeters: 11_000, recordedIntervals: nil,
            sourceName: "Example App", sourceBundleID: "com.example.app",
            elapsedSeconds: 3_900, movingSeconds: 3_500, movingTimeMethod: .workoutEvents,
            heartRateMethod: .samplesInWindow, heartRateSampleCount: 12, effortScore: 6.5,
            effortScoreKind: .estimated, heartRateRecoveryOneMinuteBPM: 25
        )
        XCTAssertEqual(updated, expected)
    }
}
