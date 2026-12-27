import XCTest
@testable import HealthCore

final class WebhookRelayContractTests: XCTestCase {
    private func makeWorkout() -> WorkoutDTO {
        let start = SampleFixtures.iso("2026-10-24T22:30:00Z")
        let intervals = (0..<3).map { index in
            WorkoutRecordedIntervalDTO(
                kind: .lap,
                startDate: start.addingTimeInterval(Double(index) * 600),
                endDate: start.addingTimeInterval(Double(index + 1) * 600),
                durationSeconds: 600
            )
        }
        return WorkoutDTO(
            id: "11111111-2222-3333-4444-555555555555",
            type: .outdoorRun,
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            durationMinutes: 30,
            distanceKm: 5.01,
            activeEnergyKcal: 412.4,
            avgHeartRate: 151.2,
            maxHeartRate: 174.7,
            route: [RoutePointDTO(time: start, latitude: 38.72, longitude: -9.14, elevationMeters: 2)],
            heartRateZones: WorkoutHeartRateZones(
                lowerBoundsBPM: [100, 120, 140, 160],
                secondsByZone: [10, 20, 30, 40, 50],
                activeSeconds: 1_800,
                method: "custom"
            ),
            durationSeconds: 1_800,
            distanceMeters: 5_010,
            recordedIntervals: intervals,
            sourceName: "Synthetic Watch",
            sourceBundleID: "com.example.synthetic",
            elapsedSeconds: 1_800,
            movingSeconds: 1_700,
            movingTimeMethod: .workoutEvents,
            heartRateMethod: .samplesInWindow,
            heartRateSampleCount: 42,
            effortScore: 7,
            effortScoreKind: .rated,
            heartRateRecoveryOneMinuteBPM: 20
        )
    }

    private var fixtureURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("mcp-remote/test/fixtures/app-workout-event.json")
    }

    func test_workoutEnvelopeMatchesRelayFixture() throws {
        let payload = try WebhookPayload.workout(makeWorkout(), timeZoneIdentifier: "Europe/Lisbon")
        let produced = try JSONSerialization.jsonObject(with: payload.body) as? NSDictionary
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? NSDictionary
        XCTAssertNotNil(produced)
        XCTAssertEqual(produced, fixture)

        let text = String(decoding: payload.body, as: UTF8.self)
        for absent in ["Synthetic Watch", "com.example.synthetic", "effort", "recovery", "heart_rate_zones", "source"] {
            XCTAssertFalse(text.contains(absent), absent)
        }
        let workout = try XCTUnwrap(produced?["workout"] as? NSDictionary)
        XCTAssertEqual((workout["recorded_intervals"] as? [Any])?.count, 3)
    }
}
