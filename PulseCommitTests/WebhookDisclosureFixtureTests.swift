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

    private static let request = "One JSON request per exported day"
    private static let sources = "by source name and bundle identifier"
    private static let disclosed: [String: String] = [
        "schema_version": request, "event_type": request, "date": request, "idempotency_key": request,
        "summary_markdown": "summary.md text",
        "files[].path": "path and size of each file", "files[].bytes": "path and size of each file",
        "summary.schema_version": "summary.json", "summary.date": request, "summary.timezone": "time zone",
        "summary.generated_at": "export time", "summary.latest_sample_at": "latest sample time",
        "summary.device": "this iPhone's device name", "summary.app_version": "app version",
        "summary.unavailable_categories[]": "any categories that could not be read",
        "summary.metrics.active_energy.total_kcal": "daily values", "summary.metrics.active_energy.unit": "daily values",
        "summary.metrics.wrist_temperature.avg_c": "daily values", "summary.metrics.wrist_temperature.unit": "daily values",
        "summary.metrics.wrist_temperature.sample_count": "daily values",
        "summary.metrics.wrist_temperature.baseline_nights": "baselines per category",
        "summary.metrics.wrist_temperature.baseline_window_days": "baselines per category",
        "summary.metrics.wrist_temperature.baseline_minimum_nights": "baselines per category",
        "summary.metrics.wrist_temperature.baseline_method": "baselines per category",
        "summary.metrics.wrist_temperature.source_name": "your wrist temperature, by source name",
        "summary.metrics.wrist_temperature.source_bundle_id": sources,
        "summary.state_of_mind[].time": "State of Mind entries", "summary.state_of_mind[].valence": "State of Mind entries",
        "summary.state_of_mind[].labels[]": "State of Mind entries",
        "summary.source_totals.active_energy.unit": "your energy totals",
        "summary.source_totals.active_energy.deduplicated": "your energy totals",
        "summary.source_totals.active_energy.sources[].source_name": sources,
        "summary.source_totals.active_energy.sources[].source_bundle_id": sources,
        "summary.source_totals.active_energy.sources[].total": "your energy totals",
        "summary.workouts[].id": "Health ID", "summary.workouts[].type": "type",
        "summary.workouts[].start_date": "start and end time", "summary.workouts[].end_date": "start and end time",
        "summary.workouts[].duration_minutes": "recorded, elapsed and moving time",
        "summary.workouts[].duration_seconds": "recorded, elapsed and moving time",
        "summary.workouts[].elapsed_seconds": "recorded, elapsed and moving time",
        "summary.workouts[].moving_seconds": "recorded, elapsed and moving time",
        "summary.workouts[].moving_time_method": "recorded, elapsed and moving time",
        "summary.workouts[].distance_km": "distance", "summary.workouts[].distance_meters": "distance",
        "summary.workouts[].average_pace_seconds_per_km": "pace or speed", "summary.workouts[].average_speed_kph": "pace or speed",
        "summary.workouts[].active_energy_kcal": "energy",
        "summary.workouts[].avg_hr": "heart rate", "summary.workouts[].max_hr": "heart rate",
        "summary.workouts[].heart_rate_method": "heart rate", "summary.workouts[].heart_rate_sample_count": "heart rate",
        "summary.workouts[].effort_score": "effort", "summary.workouts[].effort_score_kind": "effort",
        "summary.workouts[].heart_rate_recovery_one_minute_bpm": "1-minute heart rate recovery",
        "summary.workouts[].heart_rate_zones.lower_bounds_bpm[]": "zones",
        "summary.workouts[].heart_rate_zones.seconds_by_zone[]": "zones",
        "summary.workouts[].heart_rate_zones.active_seconds": "zones", "summary.workouts[].heart_rate_zones.method": "zones",
        "summary.workouts[].recorded_intervals[].kind": "laps and segments",
        "summary.workouts[].recorded_intervals[].start_date": "laps and segments",
        "summary.workouts[].recorded_intervals[].end_date": "laps and segments",
        "summary.workouts[].recorded_intervals[].duration_seconds": "laps and segments",
        "summary.workouts[].has_route": "whether route points were available for the export",
        "summary.workouts[].source_name": "the app or device behind each workout", "summary.workouts[].source_bundle_id": sources
    ]

    private func fieldPaths(_ value: Any, _ path: String = "") -> Set<String> {
        if let object = value as? [String: Any] {
            return object.reduce(into: []) { $0.formUnion(fieldPaths($1.value, path.isEmpty ? $1.key : "\(path).\($1.key)")) }
        }
        if let array = value as? [Any] {
            return array.reduce(into: []) { $0.formUnion(fieldPaths($1, path + "[]")) }
        }
        return [path]
    }

    private func undisclosed(in body: [String: Any]) -> [String] {
        fieldPaths(body).subtracting(Self.disclosed.keys).sorted()
    }

    func test_everyFieldOfASerializedDayIsCoveredByTheDisclosure() async throws {
        let body = try await body()
        XCTAssertEqual(undisclosed(in: body), [])
        XCTAssertEqual(
            Set(Self.disclosed.keys).subtracting(fieldPaths(body)).sorted(), ["summary.workouts[].average_speed_kph"],
            "a run has a pace and no speed; every other listed field is in the fixture"
        )
        for (path, phrase) in Self.disclosed {
            XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains(phrase), "\(path): \(phrase)")
        }
    }

    func test_workoutFieldsAndFileListAreCoveredByTheDisclosure() async throws {
        let body = try await body()
        let files = try XCTUnwrap(body["files"] as? [[String: Any]])
        let paths = files.compactMap { $0["path"] as? String }
        let slug = "11111111-2222-3333-4444-555555555555-outdoor-run"
        XCTAssertTrue(paths.contains("workouts/\(slug).json"))
        XCTAssertTrue(paths.contains("routes/\(slug).gpx"))
        XCTAssertTrue(paths.contains { $0.hasPrefix("samples/wrist_temperature") })
        for phrase in ["file names contain the workout's Health ID and type", "GPX routes are not sent"] {
            XCTAssertTrue(HealthExportDisclosure.webhookFormats.contains(phrase), phrase)
        }
    }

    func test_rawReadingsAndCoordinatesAreRejected() async throws {
        var body = try await body()
        var summary = try XCTUnwrap(body["summary"] as? [String: Any])
        var workouts = try XCTUnwrap(summary["workouts"] as? [[String: Any]])
        var zones = try XCTUnwrap(workouts[0]["heart_rate_zones"] as? [String: Any])
        zones["samples"] = [150]
        workouts[0]["heart_rate_zones"] = zones
        workouts[0]["raw_heart_rate_samples"] = [["value": 150]]
        workouts[0]["route_points"] = [["latitude": 1, "longitude": 2]]
        summary["workouts"] = workouts
        body["summary"] = summary
        XCTAssertEqual(undisclosed(in: body), [
            "summary.workouts[].heart_rate_zones.samples[]",
            "summary.workouts[].raw_heart_rate_samples[].value",
            "summary.workouts[].route_points[].latitude",
            "summary.workouts[].route_points[].longitude"
        ])
    }

    func test_aWorkoutWhoseRouteCouldNotBeReadIsDescribedAsUnavailable() throws {
        let start = day.addingTimeInterval(36_000)
        var snapshot = DailySnapshot(date: day, timezone: "UTC", generatedAt: start, deviceName: "Test iPhone", appVersion: "1.3.0")
        snapshot.workouts = [WorkoutDTO(
            id: "11111111-2222-3333-4444-555555555555", type: .outdoorRun, startDate: start, endDate: start.addingTimeInterval(600),
            durationMinutes: 10, distanceKm: 2, activeEnergyKcal: nil, avgHeartRate: nil, maxHeartRate: nil, route: []
        )]
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: SummaryJSONSerializer().serialize(snapshot)) as? [String: Any])
        let workout = try XCTUnwrap((json["workouts"] as? [[String: Any]])?.first)
        XCTAssertEqual(workout["has_route"] as? Bool, false)
        let policy = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("docs/legal/privacy-policy.md"), encoding: .utf8
        )
        for text in [HealthExportDisclosure.webhookFormats, policy] {
            XCTAssertTrue(text.contains("whether route points were available for the export"))
            XCTAssertFalse(text.contains("whether a route was recorded"))
        }
    }
}
