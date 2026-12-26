import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class WebhookDisclosureFixtureTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_778_716_800)

    private func snapshot() throws -> (DailySnapshot, [String: [any SampleDTO]]) {
        let start = day.addingTimeInterval(36_000)
        let end = start.addingTimeInterval(1_800)
        let zones = try JSONDecoder().decode(WorkoutHeartRateZones.self, from: Data(
            #"{"lower_bounds_bpm":[110,130,150,170],"seconds_by_zone":[60,60,60,60,60],"active_seconds":300,"method":"test"}"#.utf8
        ))
        let night = QuantitySampleDTO(
            categoryID: "wrist_temperature", startDate: day, endDate: day.addingTimeInterval(21_600),
            value: 35.5, unit: "degC", sourceName: "Test Watch", sourceBundleID: "com.example.watch"
        )
        var snapshot = DailySnapshot(
            date: day, timezone: "UTC", generatedAt: day.addingTimeInterval(80_000), deviceName: "Test iPhone", appVersion: "1.3.0"
        )
        snapshot.latestSampleAt = end
        snapshot.unavailableCategories = ["vo2_max"]
        snapshot.summaries["wrist_temperature"] = try XCTUnwrap(WristTemperatureBaseline.summaries(
            samples: [night], from: day, to: day.addingTimeInterval(86_400), timezone: XCTUnwrap(TimeZone(identifier: "UTC"))
        ).first).fragment
        snapshot.summaries["active_energy"] = SummaryFragment(
            metrics: ["total_kcal": .double(400)], unit: "kcal",
            sourceTotals: [SourceTotal(sourceName: "Test Watch", sourceBundleID: "com.example.watch", total: 400)]
        )
        snapshot.stateOfMind = [StateOfMindEntryDTO(time: start, valence: 0.5, labels: ["calm"])]
        snapshot.workouts = [WorkoutDTO(
            id: "11111111-2222-3333-4444-555555555555", type: .outdoorRun, startDate: start, endDate: end,
            durationMinutes: 30, distanceKm: 5, activeEnergyKcal: 400, avgHeartRate: 150, maxHeartRate: 170,
            route: [RoutePointDTO(time: start, latitude: 1, longitude: 2, elevationMeters: 3)],
            heartRateZones: zones, durationSeconds: 1_800, distanceMeters: 5_000,
            recordedIntervals: [WorkoutRecordedIntervalDTO(kind: .lap, startDate: start, endDate: end, durationSeconds: 1_800)],
            sourceName: "Test Watch", sourceBundleID: "com.example.watch", elapsedSeconds: 1_800, movingSeconds: 1_700,
            movingTimeMethod: .workoutEvents, heartRateMethod: .workoutStatistics, heartRateSampleCount: 300,
            effortScore: 6, effortScoreKind: .rated, heartRateRecoveryOneMinuteBPM: 30
        )]
        return (snapshot, ["wrist_temperature": [night]])
    }

    private func body() async throws -> [String: Any] {
        let session = ScopeURLProtocol.session { _, _ in (200, "{}") }
        let configuration = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: ScopeFixture.endpoint)), token: nil)
        let (snapshot, samples) = try snapshot()
        let files = try SnapshotFileSetBuilder().build(snapshot: snapshot, samplesByCategory: samples)
        _ = try await WebhookSink(configuration: configuration, session: session).deliver(snapshot: snapshot, files: files)
        let sent = try XCTUnwrap(ScopeURLProtocol.sent.first)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
    }

    private func assertKeys(_ object: Any?, _ expected: [String: String], _ name: String) throws {
        let keys = Set(try XCTUnwrap(object as? [String: Any], name).keys)
        XCTAssertEqual(keys, Set(expected.keys), "\(name) and the disclosure must change together")
        for phrase in expected.values {
            XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains(phrase), "\(name): \(phrase)")
        }
    }

    func test_everyFieldOfASerializedDayIsCoveredByTheDisclosure() async throws {
        let body = try await body()
        let request = "One JSON request per exported day"
        try assertKeys(body, [
            "schema_version": request, "event_type": request, "date": request, "idempotency_key": request,
            "summary": "summary.json", "summary_markdown": "summary.md text", "files": "a list of the files in the export"
        ], "body")
        let summary = try XCTUnwrap(body["summary"] as? [String: Any])
        try assertKeys(summary, [
            "schema_version": "summary.json", "date": request, "timezone": "time zone", "generated_at": "export time",
            "latest_sample_at": "latest sample time", "device": "this iPhone's device name", "app_version": "app version",
            "unavailable_categories": "any categories that could not be read", "metrics": "daily values and baselines per category",
            "workouts": "workout details", "state_of_mind": "State of Mind entries", "source_totals": "your energy totals"
        ], "summary")
        let metrics = try XCTUnwrap(summary["metrics"] as? [String: Any])
        let wrist = try XCTUnwrap(metrics["wrist_temperature"] as? [String: Any])
        XCTAssertEqual(wrist["source_name"] as? String, "Test Watch")
        XCTAssertEqual(wrist["source_bundle_id"] as? String, "com.example.watch")
        XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains("your wrist temperature, by source name and bundle identifier"))
    }

    func test_workoutFieldsAndFileListAreCoveredByTheDisclosure() async throws {
        let body = try await body()
        let summary = try XCTUnwrap(body["summary"] as? [String: Any])
        let workout = try XCTUnwrap((summary["workouts"] as? [[String: Any]])?.first)
        let source = "It names the app or device behind each workout"
        let phrases: [(String, String)] = [
            ("source", source), ("route", "whether a route was recorded"), ("zone", "zones"), ("interval", "laps and segments"),
            ("recovery", "1-minute heart rate recovery"), ("effort", "effort"), ("hr", "heart rate"), ("heart", "heart rate"),
            ("energy", "energy"), ("kcal", "energy"), ("distance", "distance"), ("pace", "pace"), ("speed", "pace or speed"),
            ("moving", "elapsed and moving time"), ("elapsed", "elapsed and moving time"), ("duration", "recorded, elapsed and moving time"),
            ("start", "start and end time"), ("end", "start and end time"), ("type", "type"), ("id", "Health ID")
        ]
        for key in workout.keys {
            let match = phrases.first { key.contains($0.0) }
            XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains(try XCTUnwrap(match, "undisclosed field \(key)").1), key)
        }
        XCTAssertNotNil(workout["id"])
        XCTAssertNotNil(workout["source_bundle_id"])

        let files = try XCTUnwrap(body["files"] as? [[String: Any]])
        XCTAssertTrue(files.allSatisfy { Set($0.keys) == ["path", "bytes"] })
        let paths = files.compactMap { $0["path"] as? String }
        let named = paths.filter { $0.contains("11111111-2222-3333-4444-555555555555-outdoor-run") }
        XCTAssertTrue(named.contains { $0.hasPrefix("workouts/") })
        XCTAssertTrue(named.contains { $0.hasPrefix("routes/") })
        XCTAssertTrue(paths.contains { $0.hasPrefix("samples/wrist_temperature") })
        for phrase in ["path and size of each file", "file names contain the workout's Health ID and type", "GPX routes are not sent"] {
            XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains(phrase), phrase)
        }
        XCTAssertFalse(String(describing: body).contains("\"lat\""))
    }
}
