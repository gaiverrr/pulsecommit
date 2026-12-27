import HealthCore
import HealthKit
import XCTest
@testable import PulseCommit

final class AutomaticWorkoutHeartRateFallbackTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func test_instantPathAppliesHeartRateFallbackOnly() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [
            WorkoutHeartRateReading(startDate: start.addingTimeInterval(60), bpm: 100),
            WorkoutHeartRateReading(startDate: start.addingTimeInterval(600), bpm: 120),
            WorkoutHeartRateReading(startDate: start.addingTimeInterval(1200), bpm: 140)
        ]
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [
                WorkoutEffortReading(kind: .rated, value: 7, startDate: start, endDate: start.addingTimeInterval(1900))
            ])
        ]
        queries.recoveries = [HeartRateRecoveryReading(startDate: start.addingTimeInterval(1860), bpm: 20, testType: nil, activityType: nil)]
        let source = makeSource(workouts: [workout], queries: queries)

        let candidates = try await source.workouts(from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(candidates.map(\.id), [workout.uuid])
        XCTAssertEqual(candidates.first?.workout.avgHeartRate, 120)
        XCTAssertEqual(candidates.first?.workout.maxHeartRate, 140)
        XCTAssertEqual(candidates.first?.workout.heartRateMethod, .samplesInWindow)
        XCTAssertEqual(candidates.first?.workout.heartRateSampleCount, 3)
        XCTAssertNil(candidates.first?.workout.effortScore)
        XCTAssertNil(candidates.first?.workout.heartRateRecoveryOneMinuteBPM)
        XCTAssertTrue(queries.relationshipRequests.isEmpty)
        XCTAssertTrue(queries.recoveryRequests.isEmpty)
    }

    func test_fallbackHangingPastTheSharedDeadlineReturnsUnsettledWorkout() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRateDelayNanoseconds = 10_000_000_000
        let source = makeSource(workouts: [workout], queries: queries, timeoutNanoseconds: 2_000_000_000)
        let started = ContinuousClock.now

        let candidates = try await source.workouts(from: start, to: start.addingTimeInterval(3600))

        XCTAssertLessThan(started.duration(to: .now), .seconds(5))
        XCTAssertEqual(candidates, [AutomaticWorkoutCandidate(id: workout.uuid, workout: HKWorkoutMapping.map(workout), isHeartRateSettled: false)])
        XCTAssertEqual(queries.heartRateRequests.count, 1)
    }

    func test_heartRateBoundaryClampsTheQueryWithoutStoppingDelivery() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        let boundary = start.addingTimeInterval(900)
        let history = StubEnrichmentHistoryProvider(boundaries: [HKQuantityTypeIdentifier.heartRate.rawValue: boundary])
        let source = makeSource(workouts: [workout], queries: queries, history: history)

        let candidates = try await source.workouts(from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(queries.heartRateRequests, [DateInterval(start: boundary, end: workout.endDate)])
    }

    func test_heartRateFailureReturnsUnsettledWorkout() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRateError = SyntheticEnrichmentError.failed
        let source = makeSource(workouts: [workout], queries: queries)

        let candidates = try await source.workouts(from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(candidates, [AutomaticWorkoutCandidate(id: workout.uuid, workout: HKWorkoutMapping.map(workout), isHeartRateSettled: false)])
    }

    func test_workoutQueryPastTheDeadlineStillTimesOut() async {
        let queries = FakeWorkoutEnrichmentQueries()
        let source = AutomaticWorkoutHealthSource(
            store: FakeHealthStore(),
            historyProvider: StubEnrichmentHistoryProvider(supportsLimitedHistoryLookup: false),
            queryTimeoutNanoseconds: 50_000_000,
            enrichment: WorkoutEnrichment(queries: queries, historyProvider: nil),
            fetchWorkouts: { _, _ in
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return []
            }
        )

        do {
            _ = try await source.workouts(from: start, to: start.addingTimeInterval(3600))
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? AutomaticWorkoutHealthSourceError, .timedOut)
        }
        XCTAssertTrue(queries.heartRateRequests.isEmpty)
    }

    private func makeSource(
        workouts: [HKWorkout],
        queries: FakeWorkoutEnrichmentQueries,
        history: StubEnrichmentHistoryProvider = StubEnrichmentHistoryProvider(),
        timeoutNanoseconds: UInt64 = 5_000_000_000
    ) -> AutomaticWorkoutHealthSource {
        AutomaticWorkoutHealthSource(
            store: FakeHealthStore(),
            historyProvider: history,
            queryTimeoutNanoseconds: timeoutNanoseconds,
            enrichment: WorkoutEnrichment(queries: queries, historyProvider: history),
            fetchWorkouts: { _, _ in workouts }
        )
    }
}
