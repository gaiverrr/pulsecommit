import HealthCore
import HealthKit
import XCTest
@testable import PulseCommit

@available(iOS 18.0, *)
final class WorkoutEnrichmentTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func test_fallback_setsMeanMaxMethodAndCountFromSamplesInWindow() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(600, 120), reading(1200, 140.5)]
        let enrichment = makeEnrichment(queries)

        let result = try await enrichment.enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.avgHeartRate ?? 0, (100 + 120 + 140.5) / 3, accuracy: 0.000_001)
        XCTAssertEqual(result.first?.maxHeartRate, 140.5)
        XCTAssertEqual(result.first?.heartRateMethod, .samplesInWindow)
        XCTAssertEqual(result.first?.heartRateSampleCount, 3)
        XCTAssertEqual(queries.heartRateRequests, [DateInterval(start: start, end: workout.endDate)])
    }

    func test_fallback_fewerThanThreeSamplesLeavesHeartRateAbsent() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(600, 120)]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result, [baseDTO(workout)])
    }

    func test_fallback_dropsNonFiniteAndNonPositiveValues() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [
            reading(10, 0), reading(20, -5), reading(30, .nan), reading(40, .infinity),
            reading(50, 90), reading(60, 100), reading(70, 110)
        ]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.avgHeartRate, 100)
        XCTAssertEqual(result.first?.maxHeartRate, 110)
        XCTAssertEqual(result.first?.heartRateSampleCount, 3)
    }

    func test_fallback_keepsOnlySamplesInActiveIntervalsWhenPaused() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800, events: [
            HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: start.addingTimeInterval(600), duration: 0), metadata: nil),
            HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: start.addingTimeInterval(1200), duration: 0), metadata: nil)
        ])
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(100, 100), reading(700, 190), reading(900, 180), reading(1300, 120), reading(1500, 110)]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.heartRateSampleCount, 3)
        XCTAssertEqual(result.first?.maxHeartRate, 120)
        XCTAssertEqual(result.first?.avgHeartRate, 110)
    }

    func test_fallback_keepsStatisticsFieldsAndSkipsTheQuery() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let statistics = baseDTO(workout).replacing(
            avgHeartRate: 150,
            maxHeartRate: 170,
            sourceName: "Synthetic Watch",
            sourceBundleID: "com.example.watch",
            elapsedSeconds: 1800,
            heartRateMethod: .workoutStatistics
        )
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(600, 120), reading(1200, 140)]

        let result = try await makeEnrichment(queries).enrich([(workout, statistics)], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result, [statistics])
        XCTAssertTrue(queries.heartRateRequests.isEmpty)
    }

    func test_fallback_clampsQueryStartToHeartRateBoundary() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        let boundary = start.addingTimeInterval(300)
        let history = StubEnrichmentHistoryProvider(boundaries: [HKQuantityTypeIdentifier.heartRate.rawValue: boundary])

        _ = try await makeEnrichment(queries, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(queries.heartRateRequests, [DateInterval(start: boundary, end: workout.endDate)])
    }

    func test_fallback_queryOrBoundaryFailureLeavesHeartRateAbsent() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let failing = FakeWorkoutEnrichmentQueries()
        failing.heartRateError = SyntheticEnrichmentError.failed
        let boundaryFailing = FakeWorkoutEnrichmentQueries()
        boundaryFailing.heartRates = [reading(60, 100), reading(600, 120), reading(1200, 140)]
        let history = StubEnrichmentHistoryProvider(failing: [HKQuantityTypeIdentifier.heartRate.rawValue])

        let first = try await makeEnrichment(failing).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))
        let second = try await makeEnrichment(boundaryFailing, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(first, [baseDTO(workout)])
        XCTAssertEqual(second, [baseDTO(workout)])
        XCTAssertTrue(boundaryFailing.heartRateRequests.isEmpty)
    }

    func test_cancellationFromAnyQueryIsRethrownInsteadOfFailingSoft() async {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let heartRate = FakeWorkoutEnrichmentQueries()
        heartRate.heartRateError = CancellationError()
        let relationship = FakeWorkoutEnrichmentQueries()
        relationship.relationshipError = CancellationError()
        let related = FakeWorkoutEnrichmentQueries()
        related.relationshipError = HKError(.errorInvalidArgument)
        related.relatedEffortError = CancellationError()
        let recovery = FakeWorkoutEnrichmentQueries()
        recovery.recoveryError = CancellationError()

        for (name, queries, effort) in [("heart rate", heartRate, false), ("relationship", relationship, true), ("related", related, true), ("recovery", recovery, false)] {
            do {
                _ = try await makeEnrichment(queries, effortAvailable: effort)
                    .enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))
                XCTFail("\(name) cancellation was swallowed")
            } catch {
                XCTAssertTrue(error is CancellationError, name)
            }
        }
    }

    func test_effort_prefersRatedOverEstimatedThenLatestEndDate() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [
                effort(.estimated, 9.0, at: 3000),
                effort(.rated, 5.0, at: 1900),
                effort(.rated, 7.04, at: 2500)
            ])
        ]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.effortScore, 7.0)
        XCTAssertEqual(result.first?.effortScoreKind, .rated)
        XCTAssertEqual(queries.relationshipRequests, [[workout.uuid]])
    }

    func test_effort_usesEstimatedWhenNoRatedScoreAndRoundsToOneDecimal() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [effort(.estimated, 6.26, at: 2000)])
        ]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.effortScore, 6.3)
        XCTAssertEqual(result.first?.effortScoreKind, .estimated)
    }

    func test_effort_ignoresSubActivityRelationships() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let other = makeEnrichmentWorkout(start: start.addingTimeInterval(4000), seconds: 600)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: true, samples: [effort(.rated, 8, at: 1000)]),
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [effort(.estimated, 4, at: 1900)]),
            WorkoutEffortRelationshipReading(workoutID: other.uuid, isSubActivity: true, samples: [effort(.rated, 3, at: 4500)])
        ]

        let result = try await makeEnrichment(queries).enrich(
            [(workout, baseDTO(workout)), (other, baseDTO(other))],
            from: start,
            to: start.addingTimeInterval(7200)
        )

        XCTAssertEqual(result[0].effortScore, 4)
        XCTAssertEqual(result[0].effortScoreKind, .estimated)
        XCTAssertNil(result[1].effortScore)
        XCTAssertNil(result[1].effortScoreKind)
    }

    func test_effort_onIOS17IsOmittedWithoutQuerying() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [effort(.rated, 8, at: 1900)])
        ]

        let result = try await makeEnrichment(queries, effortAvailable: false).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertNil(result.first?.effortScore)
        XCTAssertTrue(queries.relationshipRequests.isEmpty)
        XCTAssertTrue(queries.relatedEffortRequests.isEmpty)
    }

    func test_effort_rejectedUUIDPredicateFallsBackToRelatedSampleQueries() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationshipError = HKError(.errorInvalidArgument)
        queries.relatedEfforts = [workout.uuid: [effort(.estimated, 5, at: 1900), effort(.rated, 6, at: 1950)]]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.effortScore, 6)
        XCTAssertEqual(result.first?.effortScoreKind, .rated)
        XCTAssertEqual(Set(queries.relatedEffortRequests.map(\.kind)), [.rated, .estimated])
        XCTAssertTrue(queries.relatedEffortRequests.allSatisfy { $0.workoutID == workout.uuid })
    }

    func test_effort_timeoutOrFallbackFailureOmitsEffort() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let timedOut = FakeWorkoutEnrichmentQueries()
        timedOut.relationshipError = WorkoutEnrichmentError.timedOut
        timedOut.relatedEfforts = [workout.uuid: [effort(.rated, 6, at: 1950)]]
        let fallbackFails = FakeWorkoutEnrichmentQueries()
        fallbackFails.relationshipError = HKError(.errorInvalidArgument)
        fallbackFails.relatedEffortError = SyntheticEnrichmentError.failed

        let first = try await makeEnrichment(timedOut).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))
        let second = try await makeEnrichment(fallbackFails).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(first, [baseDTO(workout)])
        XCTAssertTrue(timedOut.relatedEffortRequests.isEmpty)
        XCTAssertEqual(second, [baseDTO(workout)])
    }

    func test_effort_authorizationAndOtherErrorsOmitEffortWithoutFallback() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let errors: [Error] = [HKError(.errorAuthorizationNotDetermined), HKError(.errorAuthorizationDenied), SyntheticEnrichmentError.failed]
        for error in errors {
            let queries = FakeWorkoutEnrichmentQueries()
            queries.relationshipError = error
            queries.relatedEfforts = [workout.uuid: [effort(.rated, 6, at: 1950)]]

            let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

            XCTAssertNil(result.first?.effortScore, "\(error)")
            XCTAssertTrue(queries.relatedEffortRequests.isEmpty, "\(error)")
        }
    }

    func test_effort_samplesBeforeTheBoundaryAreIgnored() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [
                effort(.rated, 8, at: 1900),
                effort(.estimated, 5, at: 1950)
            ])
        ]
        let history = StubEnrichmentHistoryProvider(boundaries: [
            HKQuantityTypeIdentifier.workoutEffortScore.rawValue: start.addingTimeInterval(1925)
        ])

        let result = try await makeEnrichment(queries, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.effortScore, 5)
        XCTAssertEqual(result.first?.effortScoreKind, .estimated)
    }

    func test_effort_fallbackQueriesStartAtTheBoundary() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationshipError = HKError(.errorInvalidArgument)
        let boundary = start.addingTimeInterval(100)
        let history = StubEnrichmentHistoryProvider(boundaries: [
            HKQuantityTypeIdentifier.estimatedWorkoutEffortScore.rawValue: boundary
        ])

        _ = try await makeEnrichment(queries, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        let starts = Dictionary(uniqueKeysWithValues: queries.relatedEffortRequests.map { ($0.kind, $0.from) })
        XCTAssertEqual(starts[.estimated], .some(boundary))
        XCTAssertEqual(starts[.rated], .some(nil))
    }

    func test_effort_boundaryFailureOmitsEffort() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.relationships = [
            WorkoutEffortRelationshipReading(workoutID: workout.uuid, isSubActivity: false, samples: [effort(.rated, 8, at: 1900)])
        ]
        let history = StubEnrichmentHistoryProvider(failing: [HKQuantityTypeIdentifier.workoutEffortScore.rawValue])

        let result = try await makeEnrichment(queries, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertNil(result.first?.effortScore)
    }

    func test_recovery_matchesSampleAfterTheWorkoutEndAndRoundsToInteger() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.recoveries = [recovery(at: 1860, 23.6)]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.heartRateRecoveryOneMinuteBPM, 24)
    }

    func test_recovery_windowEdges() async throws {
        let cases: [(offset: TimeInterval, matched: Bool)] = [
            (1800 - 120, true), (1800 - 121, false), (1800 + 1800, true), (1800 + 1801, false)
        ]
        for testCase in cases {
            let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
            let queries = FakeWorkoutEnrichmentQueries()
            queries.recoveries = [recovery(at: testCase.offset, 20)]

            let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(7200))

            XCTAssertEqual(result.first?.heartRateRecoveryOneMinuteBPM, testCase.matched ? 20 : nil, "offset \(testCase.offset)")
        }
    }

    func test_recovery_goesToTheWorkoutWithTheLatestEndDate() async throws {
        let first = makeEnrichmentWorkout(start: start, seconds: 1800)
        let second = makeEnrichmentWorkout(start: start.addingTimeInterval(1900), seconds: 600)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.recoveries = [recovery(at: 2560, 30)]

        let result = try await makeEnrichment(queries).enrich(
            [(first, baseDTO(first)), (second, baseDTO(second))],
            from: start,
            to: start.addingTimeInterval(7200)
        )

        XCTAssertNil(result[0].heartRateRecoveryOneMinuteBPM)
        XCTAssertEqual(result[1].heartRateRecoveryOneMinuteBPM, 30)
    }

    func test_recovery_acceptsOnlyWorkoutTestTypes() async throws {
        let cases: [(testType: Int?, matched: Bool)] = [(nil, true), (1, true), (2, true), (3, false), (4, false)]
        for testCase in cases {
            let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
            let queries = FakeWorkoutEnrichmentQueries()
            queries.recoveries = [recovery(at: 1860, 20, testType: testCase.testType)]

            let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

            XCTAssertEqual(result.first?.heartRateRecoveryOneMinuteBPM, testCase.matched ? 20 : nil, "test type \(String(describing: testCase.testType))")
        }
    }

    func test_recovery_activityTypeMustMatchWhenPresent() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800, activity: .running)
        let matching = FakeWorkoutEnrichmentQueries()
        matching.recoveries = [recovery(at: 1860, 20, activityType: HKWorkoutActivityType.running.rawValue)]
        let mismatching = FakeWorkoutEnrichmentQueries()
        mismatching.recoveries = [recovery(at: 1860, 20, activityType: HKWorkoutActivityType.cycling.rawValue)]

        let first = try await makeEnrichment(matching).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))
        let second = try await makeEnrichment(mismatching).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(first.first?.heartRateRecoveryOneMinuteBPM, 20)
        XCTAssertNil(second.first?.heartRateRecoveryOneMinuteBPM)
    }

    func test_recovery_skipsALaterWorkoutOfAnotherActivityType() async throws {
        let run = makeEnrichmentWorkout(start: start, seconds: 1800, activity: .running)
        let walk = makeEnrichmentWorkout(start: start.addingTimeInterval(1810), seconds: 300, activity: .walking)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.recoveries = [recovery(at: 2000, 28, activityType: HKWorkoutActivityType.running.rawValue)]

        let result = try await makeEnrichment(queries).enrich(
            [(run, baseDTO(run)), (walk, baseDTO(walk))],
            from: start,
            to: start.addingTimeInterval(7200)
        )

        XCTAssertEqual(result[0].heartRateRecoveryOneMinuteBPM, 28)
        XCTAssertNil(result[1].heartRateRecoveryOneMinuteBPM)
    }

    func test_recovery_keepsTheLatestMatchingSample() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.recoveries = [recovery(at: 1900, 31), recovery(at: 1860, 25), recovery(at: 1830, 19)]

        let result = try await makeEnrichment(queries).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(result.first?.heartRateRecoveryOneMinuteBPM, 31)
    }

    func test_recovery_queryWindowIsClampedToBoundaryAndNow() async throws {
        let workout = makeEnrichmentWorkout(start: start.addingTimeInterval(600), seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        let boundary = start.addingTimeInterval(300)
        let history = StubEnrichmentHistoryProvider(boundaries: [HKQuantityTypeIdentifier.heartRateRecoveryOneMinute.rawValue: boundary])
        let to = start.addingTimeInterval(7200)

        _ = try await makeEnrichment(queries, history: history, now: to.addingTimeInterval(7200))
            .enrich([(workout, baseDTO(workout))], from: start, to: to)
        _ = try await makeEnrichment(queries, now: to.addingTimeInterval(1200))
            .enrich([(workout, baseDTO(workout))], from: start, to: to)

        XCTAssertEqual(queries.recoveryRequests, [
            DateInterval(start: boundary, end: to.addingTimeInterval(3600)),
            DateInterval(start: start, end: to.addingTimeInterval(1200))
        ])
    }

    func test_recovery_queryOrBoundaryFailureOmitsRecovery() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let failing = FakeWorkoutEnrichmentQueries()
        failing.recoveryError = SyntheticEnrichmentError.failed
        let boundaryFailing = FakeWorkoutEnrichmentQueries()
        boundaryFailing.recoveries = [recovery(at: 1860, 20)]
        let history = StubEnrichmentHistoryProvider(failing: [HKQuantityTypeIdentifier.heartRateRecoveryOneMinute.rawValue])

        let first = try await makeEnrichment(failing).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))
        let second = try await makeEnrichment(boundaryFailing, history: history).enrich([(workout, baseDTO(workout))], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(first, [baseDTO(workout)])
        XCTAssertEqual(second, [baseDTO(workout)])
        XCTAssertTrue(boundaryFailing.recoveryRequests.isEmpty)
    }

    func test_everyQueryFailingKeepsTheBaseWorkouts() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRateError = SyntheticEnrichmentError.failed
        queries.relationshipError = SyntheticEnrichmentError.failed
        queries.relatedEffortError = SyntheticEnrichmentError.failed
        queries.recoveryError = SyntheticEnrichmentError.failed
        let history = StubEnrichmentHistoryProvider(failing: [
            HKQuantityTypeIdentifier.heartRate.rawValue,
            HKQuantityTypeIdentifier.heartRateRecoveryOneMinute.rawValue,
            HKQuantityTypeIdentifier.workoutEffortScore.rawValue,
            HKQuantityTypeIdentifier.estimatedWorkoutEffortScore.rawValue
        ])
        let base = baseDTO(workout).replacing(sourceName: "Synthetic Watch", elapsedSeconds: 1800)

        let withQueriesFailing = try await makeEnrichment(queries).enrich([(workout, base)], from: start, to: start.addingTimeInterval(3600))
        let withBoundariesFailing = try await makeEnrichment(queries, history: history).enrich([(workout, base)], from: start, to: start.addingTimeInterval(3600))

        XCTAssertEqual(withQueriesFailing, [base])
        XCTAssertEqual(withBoundariesFailing, [base])
    }

    func test_effortReading_mapsRatedAndEstimatedSamples() {
        let unit = HKUnit.appleEffortScore()
        let rated = HKQuantitySample(
            type: HKQuantityType(.workoutEffortScore),
            quantity: HKQuantity(unit: unit, doubleValue: 7),
            start: start,
            end: start.addingTimeInterval(1)
        )
        let estimated = HKQuantitySample(
            type: HKQuantityType(.estimatedWorkoutEffortScore),
            quantity: HKQuantity(unit: unit, doubleValue: 4),
            start: start,
            end: start.addingTimeInterval(2)
        )
        let other = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: 60),
            start: start,
            end: start
        )

        XCTAssertEqual(WorkoutEnrichment.effortReading(from: rated), WorkoutEffortReading(kind: .rated, value: 7, startDate: start, endDate: start.addingTimeInterval(1)))
        XCTAssertEqual(WorkoutEnrichment.effortReading(from: estimated)?.kind, .estimated)
        XCTAssertNil(WorkoutEnrichment.effortReading(from: other))
    }

    func test_recoveryReading_readsTestAndActivityTypeMetadata() {
        let sample = HKQuantitySample(
            type: HKQuantityType(.heartRateRecoveryOneMinute),
            quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: 22),
            start: start,
            end: start.addingTimeInterval(60),
            metadata: [
                HKMetadataKeyHeartRateRecoveryTestType: NSNumber(value: 2),
                HKMetadataKeyHeartRateRecoveryActivityType: NSNumber(value: HKWorkoutActivityType.walking.rawValue)
            ]
        )
        let bare = HKQuantitySample(
            type: HKQuantityType(.heartRateRecoveryOneMinute),
            quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: 18),
            start: start,
            end: start.addingTimeInterval(60)
        )

        XCTAssertEqual(
            WorkoutEnrichment.recoveryReading(from: sample),
            HeartRateRecoveryReading(startDate: start, bpm: 22, testType: 2, activityType: HKWorkoutActivityType.walking.rawValue)
        )
        XCTAssertEqual(WorkoutEnrichment.recoveryReading(from: bare), HeartRateRecoveryReading(startDate: start, bpm: 18, testType: nil, activityType: nil))
    }

    private func makeEnrichment(
        _ queries: FakeWorkoutEnrichmentQueries,
        history: (any HealthHistoryDateProviding)? = nil,
        effortAvailable: Bool = true,
        now: Date? = nil
    ) -> WorkoutEnrichment {
        let fixedNow = now ?? start.addingTimeInterval(86_400)
        return WorkoutEnrichment(
            queries: queries,
            historyProvider: history,
            effortAvailable: effortAvailable,
            now: { fixedNow }
        )
    }

    private func reading(_ offset: TimeInterval, _ bpm: Double) -> WorkoutHeartRateReading {
        WorkoutHeartRateReading(startDate: start.addingTimeInterval(offset), bpm: bpm)
    }

    private func effort(_ kind: WorkoutDTO.EffortScoreKind, _ value: Double, at offset: TimeInterval) -> WorkoutEffortReading {
        WorkoutEffortReading(kind: kind, value: value, startDate: start.addingTimeInterval(offset - 1), endDate: start.addingTimeInterval(offset))
    }

    private func recovery(at offset: TimeInterval, _ bpm: Double, testType: Int? = nil, activityType: UInt? = nil) -> HeartRateRecoveryReading {
        HeartRateRecoveryReading(startDate: start.addingTimeInterval(offset), bpm: bpm, testType: testType, activityType: activityType)
    }
}

func makeEnrichmentWorkout(
    start: Date,
    seconds: TimeInterval,
    activity: HKWorkoutActivityType = .running,
    events: [HKWorkoutEvent]? = nil
) -> HKWorkout {
    HKWorkout(
        activityType: activity,
        start: start,
        end: start.addingTimeInterval(seconds),
        workoutEvents: events,
        totalEnergyBurned: nil,
        totalDistance: nil,
        metadata: nil
    )
}

func baseDTO(_ workout: HKWorkout) -> WorkoutDTO {
    HKWorkoutMapping.map(workout)
}

enum SyntheticEnrichmentError: Error {
    case failed
}

final class FakeWorkoutEnrichmentQueries: WorkoutEnrichmentQuerying, @unchecked Sendable {
    struct RelatedEffortRequest: Equatable {
        let workoutID: UUID
        let kind: WorkoutDTO.EffortScoreKind
        let from: Date?
    }

    private let lock = NSLock()
    var heartRates: [WorkoutHeartRateReading] = []
    var heartRateError: Error?
    var heartRateDelayNanoseconds: UInt64 = 0
    var latestHeartRateError: Error?
    var relationships: [WorkoutEffortRelationshipReading] = []
    var relationshipError: Error?
    var relatedEfforts: [UUID: [WorkoutEffortReading]] = [:]
    var relatedEffortError: Error?
    var recoveries: [HeartRateRecoveryReading] = []
    var recoveryError: Error?
    private var heartRateLog: [DateInterval] = []
    private var latestHeartRateLog: [Date] = []
    private var relationshipLog: [Set<UUID>] = []
    private var relatedEffortLog: [RelatedEffortRequest] = []
    private var recoveryLog: [DateInterval] = []

    var heartRateRequests: [DateInterval] { lock.withLock { heartRateLog } }
    var latestHeartRateRequests: [Date] { lock.withLock { latestHeartRateLog } }
    var relationshipRequests: [Set<UUID>] { lock.withLock { relationshipLog } }
    var relatedEffortRequests: [RelatedEffortRequest] { lock.withLock { relatedEffortLog } }
    var recoveryRequests: [DateInterval] { lock.withLock { recoveryLog } }

    func heartRates(from: Date, to: Date) async throws -> [WorkoutHeartRateReading] {
        lock.withLock { heartRateLog.append(DateInterval(start: from, end: to)) }
        if heartRateDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: heartRateDelayNanoseconds)
        }
        if let heartRateError { throw heartRateError }
        return heartRates.filter { $0.startDate >= from && $0.startDate < to }
    }

    func latestHeartRateStart(from: Date) async throws -> Date? {
        lock.withLock { latestHeartRateLog.append(from) }
        if let latestHeartRateError { throw latestHeartRateError }
        return heartRates.map(\.startDate).filter { $0 >= from }.max()
    }

    func effortRelationships(workoutIDs: Set<UUID>, timeoutNanoseconds: UInt64) async throws -> [WorkoutEffortRelationshipReading] {
        lock.withLock { relationshipLog.append(workoutIDs) }
        if let relationshipError { throw relationshipError }
        return relationships
    }

    func relatedEfforts(for workout: HKWorkout, kind: WorkoutDTO.EffortScoreKind, from: Date?) async throws -> [WorkoutEffortReading] {
        lock.withLock { relatedEffortLog.append(RelatedEffortRequest(workoutID: workout.uuid, kind: kind, from: from)) }
        if let relatedEffortError { throw relatedEffortError }
        return (relatedEfforts[workout.uuid] ?? []).filter { $0.kind == kind }
    }

    func heartRateRecoveries(from: Date, to: Date) async throws -> [HeartRateRecoveryReading] {
        lock.withLock { recoveryLog.append(DateInterval(start: from, end: to)) }
        if let recoveryError { throw recoveryError }
        return recoveries.filter { $0.startDate >= from && $0.startDate < to }
    }
}

struct StubEnrichmentHistoryProvider: HealthHistoryDateProviding {
    var supportsLimitedHistoryLookup = true
    var boundaries: [String: Date] = [:]
    var failing: Set<String> = []

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        if types.contains(where: { failing.contains($0.identifier) }) { throw SyntheticEnrichmentError.failed }
        var result: [HKObjectType: Date] = [:]
        for type in types {
            if let date = boundaries[type.identifier] { result[type] = date }
        }
        return result
    }
}
