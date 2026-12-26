import XCTest
@testable import HealthCore

final class WebhookRequestParityTests: XCTestCase {
    private func makeSink() throws -> WebhookSink {
        WebhookMockTransport.reset([.response(.init())])
        return WebhookSink(
            configuration: try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: "https://hooks.example.com/ingest?a=1")), token: "s3cret-token"),
            session: WebhookMockTransport.makeSession(),
            minimumInterval: 0,
            sleep: { _ in }
        )
    }

    private func recorded() throws -> String {
        XCTAssertEqual(WebhookMockTransport.captured.count, 1)
        let request = try XCTUnwrap(WebhookMockTransport.captured.first)
        let headers = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        let head = "\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "") timeout=\(Int(request.timeoutInterval))"
        return ([head] + headers + [String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)]).joined(separator: "\n")
    }

    func test_dailyRequestMatchesTheRecording() async throws {
        let sink = try makeSink()
        let snapshot = DailySnapshot(
            date: SampleFixtures.iso("2026-05-14T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-05-14T22:30:12Z"),
            deviceName: "iPhone",
            appVersion: "1.2.0"
        )
        _ = try await sink.deliver(snapshot: snapshot, files: [
            FileEntry(path: "2026-05-14/summary.json", data: Data("{\"schema_version\":\"1.0\",\"value\":1.50}".utf8)),
            FileEntry(path: "2026-05-14/summary.md", data: Data("# Pulse Commit".utf8))
        ])
        XCTAssertEqual(try recorded(), #"""
        POST https://hooks.example.com/ingest?a=1 timeout=30
        Authorization: Bearer s3cret-token
        Content-Length: 281
        Content-Type: application/json
        Idempotency-Key: pc-2026-05-14-ace4fd1cf7a5
        User-Agent: PulseCommit/1.2.0
        X-Request-ID: pc-2026-05-14-ace4fd1cf7a5
        {"schema_version":"1.0","event_type":"daily_export","date":"2026-05-14","idempotency_key":"pc-2026-05-14-ace4fd1cf7a5","summary":{"schema_version":"1.0","value":1.50},"summary_markdown":"# Pulse Commit","files":[{"bytes":37,"path":"summary.json"},{"bytes":14,"path":"summary.md"}]}
        """#)
    }

    func test_workoutRequestMatchesTheRecording() async throws {
        let sink = try makeSink()
        let start = SampleFixtures.iso("2026-10-24T22:30:00Z")
        let workout = WorkoutDTO(
            id: "11111111-2222-3333-4444-555555555555",
            type: .outdoorRun,
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            durationMinutes: 30,
            distanceKm: 5.2,
            activeEnergyKcal: 312,
            avgHeartRate: 141,
            maxHeartRate: 163,
            route: []
        )
        _ = try await sink.deliverWorkout(workout, timeZoneIdentifier: "UTC", appVersion: "1.2.0")
        XCTAssertEqual(try recorded(), #"""
        POST https://hooks.example.com/ingest?a=1 timeout=10
        Authorization: Bearer s3cret-token
        Content-Length: 526
        Content-Type: application/json
        Idempotency-Key: pc-workout-666ff6ccaa5b
        User-Agent: PulseCommit/1.2.0
        X-Request-ID: pc-workout-666ff6ccaa5b
        {"schema_version":"1.0","event_type":"workout","date":"2026-10-24","idempotency_key":"pc-workout-666ff6ccaa5b","workout":{"active_energy_kcal":312,"avg_hr":141,"distance_km":5.2,"duration_minutes":30,"end_date":"2026-10-24T23:00:00Z","max_hr":163,"start_date":"2026-10-24T22:30:00Z","timezone":"UTC","type":"outdoor_run"},"workout_text":"🏁 Workout finished\nOutdoor Run\nTime (UTC): 2026-10-24 22:30\#u{2013}2026-10-24 23:00\nDuration: 30 min · Distance: 5.2 km\nActive energy: 312 kcal\nHeart rate: avg 141 bpm · max 163 bpm"}
        """#)
    }

    func test_testRequestMatchesTheRecording() async throws {
        let sink = try makeSink()
        _ = try await sink.sendTest(appVersion: "1.2.0", now: SampleFixtures.iso("2026-05-14T21:00:00Z"))
        let requestID = try XCTUnwrap(WebhookMockTransport.captured.first?.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNotNil(requestID.range(of: "^pc-test-[0-9a-f-]{12}$", options: .regularExpression))
        XCTAssertEqual(try recorded().replacingOccurrences(of: requestID, with: "ID"), #"""
        POST https://hooks.example.com/ingest?a=1 timeout=30
        Authorization: Bearer s3cret-token
        Content-Length: 171
        Content-Type: application/json
        Idempotency-Key: ID
        User-Agent: PulseCommit/1.2.0
        X-Request-ID: ID
        {"app_version":"1.2.0","event_type":"test","message":"Test request from Pulse Commit. It contains no Health data.","schema_version":"1.0","sent_at":"2026-05-14T21:00:00Z"}
        """#)
    }
}
