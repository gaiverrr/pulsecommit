import HealthCore
import HealthKit
import XCTest
@testable import PulseCommit

final class AutomaticWorkoutHeartRateWaitTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var end: Date { start.addingTimeInterval(1_800) }

    func test_statisticsHeartRateIsSettledWithoutHeartRateQueries() async throws {
        let workout = makeEnrichmentWorkout(start: start, seconds: 1_800)
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100)]
        let dto = HKWorkoutMapping.map(workout).replacing(avgHeartRate: 130, maxHeartRate: 150)

        let result = try await WorkoutEnrichment(queries: queries, historyProvider: nil)
            .applyingHeartRateFallbackWhenSettled([(workout, dto)])

        XCTAssertEqual(result.map(\.isSettled), [true])
        XCTAssertEqual(result.map(\.dto), [dto])
        XCTAssertTrue(queries.heartRateRequests.isEmpty)
        XCTAssertTrue(queries.latestHeartRateRequests.isEmpty)
    }

    func test_statisticsHeartRateIsSentOnTheFirstPass() async {
        let clock = MutableClock(end.addingTimeInterval(60))
        let sender = CandidateRecordingSender()
        let dto = HKWorkoutMapping.map(makeEnrichmentWorkout(start: start, seconds: 1_800))
            .replacing(avgHeartRate: 130, maxHeartRate: 150)
        let source = CountingWorkoutSource(candidates: [AutomaticWorkoutCandidate(id: UUID(), workout: dto)])

        let outcome = await makeCoordinator(source: source, sender: sender, clock: clock).reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.map(\.avgHeartRate), [130])
        XCTAssertEqual(outcome, .nothingDeferred)
    }

    func test_missingSamplesDeferWithoutAttemptThenSendOnceWithTheFullAverage() async {
        let clock = MutableClock(end.addingTimeInterval(60))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(-7_200, 60)]
        let workout = makeEnrichmentWorkout(start: start, seconds: 1_800)
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([workout], queries), sender: sender, attempts: attempts, clock: clock
        )

        let deferred = await coordinator.reconcile()

        XCTAssertEqual(deferred, .init(deferredUntil: end.addingTimeInterval(600), isComplete: true))
        let lookup = await attempts.lookup(workout.uuid)
        XCTAssertEqual(lookup, .missing)
        let early = await sender.workouts()
        XCTAssertTrue(early.isEmpty)

        queries.heartRates += [reading(60, 100), reading(900, 120), reading(1_750, 140)]
        clock.advance(by: 60)
        let settled = await coordinator.reconcile()
        await coordinator.reconcile()

        XCTAssertEqual(settled, .nothingDeferred)
        let sent = await sender.workouts()
        XCTAssertEqual(sent.map(\.avgHeartRate), [120])
        XCTAssertEqual(sent.map(\.maxHeartRate), [140])
        let record = await attempts.record(for: workout.uuid)
        XCTAssertEqual(record?.attemptCount, 1)
    }

    func test_partialAverageIsNotSentBeforeTheLimitAndIsSentOnceAtTheLimit() async {
        let clock = MutableClock(end.addingTimeInterval(1))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(10, 80), reading(20, 90), reading(30, 100)]
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries), sender: sender, clock: clock
        )

        await coordinator.reconcile()
        clock.advance(by: 598)
        await coordinator.reconcile()
        let early = await sender.workouts()
        XCTAssertTrue(early.isEmpty)

        clock.advance(by: 1)
        let outcome = await coordinator.reconcile()
        await coordinator.reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.map(\.avgHeartRate), [90])
        XCTAssertEqual(outcome, .nothingDeferred)
    }

    func test_limitSendsOnceWithoutHeartRateWhenTheWindowHasNoSamples() async {
        let clock = MutableClock(end.addingTimeInterval(600))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(-7_200, 60)]
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries), sender: sender, clock: clock
        )

        await coordinator.reconcile()
        await coordinator.reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first?.avgHeartRate)
    }

    func test_samplesAfterTheEndSettleWithoutChangingTheValues() async throws {
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(600, 110), reading(1_200, 120)]
        let source = makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries)

        let before = try await source.workouts(from: start, to: end.addingTimeInterval(60))
        queries.heartRates.append(reading(1_830, 190))
        let after = try await source.workouts(from: start, to: end.addingTimeInterval(60))

        XCTAssertEqual(before.map(\.isHeartRateSettled), [false])
        XCTAssertEqual(after.map(\.isHeartRateSettled), [true])
        XCTAssertEqual(after.first?.workout.avgHeartRate, 110)
        XCTAssertEqual(after.first?.workout.maxHeartRate, 120)
        XCTAssertEqual(after.first?.workout.heartRateSampleCount, 3)
    }

    func test_settlingToleranceIsInclusiveAt120Seconds() async throws {
        for (offset, expected) in [(TimeInterval(1_679), false), (1_680, true)] {
            let queries = FakeWorkoutEnrichmentQueries()
            queries.heartRates = [reading(offset, 100)]
            let candidates = try await makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries)
                .workouts(from: start, to: end)
            XCTAssertEqual(candidates.map(\.isHeartRateSettled), [expected], "offset \(offset)")
        }
    }

    func test_noHeartRateInTheLast24HoursSendsAtOnce() async {
        let clock = MutableClock(end.addingTimeInterval(1))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(1_800 - 86_401, 60)]
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries), sender: sender, clock: clock
        )

        let outcome = await coordinator.reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first?.avgHeartRate)
        XCTAssertEqual(outcome, .nothingDeferred)
        XCTAssertEqual(queries.latestHeartRateRequests, [end.addingTimeInterval(-86_400)])
    }

    func test_failedSettlementQueryLeavesTheWorkoutUnsettled() async throws {
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(1_790, 100)]
        queries.latestHeartRateError = SyntheticEnrichmentError.failed

        let candidates = try await makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries)
            .workouts(from: start, to: end)

        XCTAssertEqual(candidates.map(\.isHeartRateSettled), [false])
    }

    func test_fetchDeadlineDefersThenALaterPassSends() async {
        let clock = MutableClock(end.addingTimeInterval(30))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(900, 120), reading(1_790, 140)]
        queries.heartRateDelayNanoseconds = 60_000_000_000
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries, timeoutNanoseconds: 200_000_000),
            sender: sender,
            clock: clock
        )

        let deferred = await coordinator.reconcile()
        let early = await sender.workouts()
        XCTAssertEqual(deferred.deferredUntil, end.addingTimeInterval(600))
        XCTAssertTrue(early.isEmpty)

        queries.heartRateDelayNanoseconds = 0
        await coordinator.reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.map(\.avgHeartRate), [120])
    }

    func test_fetchDeadlineAfterTheLimitSendsOnceWithoutHeartRate() async {
        let clock = MutableClock(end.addingTimeInterval(600))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100), reading(900, 120), reading(1_790, 140)]
        queries.heartRateDelayNanoseconds = 60_000_000_000
        let sender = CandidateRecordingSender()
        let coordinator = makeCoordinator(
            source: makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries, timeoutNanoseconds: 200_000_000),
            sender: sender,
            clock: clock
        )

        let outcome = await coordinator.reconcile()
        queries.heartRateDelayNanoseconds = 0
        await coordinator.reconcile()

        let sent = await sender.workouts()
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first?.avgHeartRate)
        XCTAssertEqual(outcome, .nothingDeferred)
    }

    func test_overlappingCallersKeepTheDeferralWhenTheSecondIterationFails() async {
        let source = OverlappingWorkoutSource(first: [candidate(endingAt: end, settled: false)], second: .failure)
        let outcomes = await overlappingOutcomes(source: source)

        let expected = AutomaticWorkoutReconcileOutcome(deferredUntil: end.addingTimeInterval(600), isComplete: false)
        XCTAssertEqual(outcomes, [expected, expected])
        let fetches = await source.fetchCount()
        XCTAssertEqual(fetches, 2)
    }

    func test_overlappingCallersKeepTheDeferralWhenTheSecondIterationIsCancelled() async {
        let source = OverlappingWorkoutSource(first: [candidate(endingAt: end, settled: false)], second: .hang)
        let outcomes = await overlappingOutcomes(source: source, cancelSecond: true)

        let expected = AutomaticWorkoutReconcileOutcome(deferredUntil: end.addingTimeInterval(600), isComplete: false)
        XCTAssertEqual(outcomes, [expected, expected])
    }

    func test_overlappingCallersDropTheDeferralWhenTheSecondIterationCompletes() async {
        let first = candidate(endingAt: end, settled: false)
        var settled = first
        settled.isHeartRateSettled = true
        let outcomes = await overlappingOutcomes(
            source: OverlappingWorkoutSource(first: [first], second: .workouts([settled]))
        )

        XCTAssertEqual(outcomes, [.nothingDeferred, .nothingDeferred])
    }

    private func overlappingOutcomes(
        source: OverlappingWorkoutSource,
        cancelSecond: Bool = false
    ) async -> [AutomaticWorkoutReconcileOutcome] {
        let coordinator = makeCoordinator(
            source: source, sender: CandidateRecordingSender(), clock: MutableClock(end.addingTimeInterval(60))
        )
        let first = Task { await coordinator.reconcile() }
        await source.waitForFetches(1)
        let second = Task { await coordinator.reconcile() }
        while await !coordinator.reconcileAgain { await Task.yield() }
        await source.releaseFirst()
        if cancelSecond {
            await source.waitForFetches(2)
            second.cancel()
        }
        return await [first.value, second.value]
    }

    func test_defaultFetchDeadlineEndsBeforeThePassDeadline() {
        XCTAssertLessThan(
            AutomaticWorkoutHealthSource.defaultQueryTimeoutNanoseconds,
            AutomaticWorkoutDeliveryCoordinator.defaultPassTimeoutNanoseconds
        )
    }

    func test_deferredWorkoutDoesNotBlockALaterSettledOne() async {
        let clock = MutableClock(end.addingTimeInterval(60))
        let unsettled = candidate(endingAt: end.addingTimeInterval(-60), settled: false)
        let settled = candidate(endingAt: end, settled: true)
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let sender = CandidateRecordingSender()

        let outcome = await makeCoordinator(
            source: CountingWorkoutSource(candidates: [unsettled, settled]), sender: sender, attempts: attempts, clock: clock
        ).reconcile()

        let ids = await sender.ids()
        XCTAssertEqual(ids, [settled.id])
        let lookup = await attempts.lookup(unsettled.id)
        XCTAssertEqual(lookup, .missing)
        XCTAssertEqual(outcome.deferredUntil, end.addingTimeInterval(540))
    }

    func test_deliveredWorkoutIsNotReportedAsDeferred() async {
        let clock = MutableClock(end.addingTimeInterval(60))
        let item = candidate(endingAt: end, settled: false)
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        _ = await attempts.save(.init(
            workoutID: item.id, workoutEndDate: end, scopeID: "scope", attemptCount: 1,
            updatedAt: end, state: .delivered(messageID: 1)
        ))

        let outcome = await makeCoordinator(
            source: CountingWorkoutSource(candidates: [item]),
            sender: CandidateRecordingSender(), attempts: attempts, clock: clock
        ).reconcile()

        XCTAssertEqual(outcome, .nothingDeferred)
    }

    func test_bothDestinationsDeferAndThenSendOnceEach() async {
        let clock = MutableClock(end.addingTimeInterval(60))
        let queries = FakeWorkoutEnrichmentQueries()
        queries.heartRates = [reading(60, 100)]
        let source = makeSource([makeEnrichmentWorkout(start: start, seconds: 1_800)], queries)
        let senders = [CandidateRecordingSender(), CandidateRecordingSender()]
        let coordinators = senders.map { makeCoordinator(source: source, sender: $0, clock: clock) }

        let deferred = await AutomaticWorkoutObserverController.reconcileAll(coordinators)
        XCTAssertEqual(deferred, .init(deferredUntil: end.addingTimeInterval(600), isComplete: true))

        queries.heartRates += [reading(900, 120), reading(1_790, 140)]
        let settled = await AutomaticWorkoutObserverController.reconcileAll(coordinators)
        _ = await AutomaticWorkoutObserverController.reconcileAll(coordinators)

        XCTAssertEqual(settled, .nothingDeferred)
        for sender in senders {
            let sent = await sender.workouts()
            XCTAssertEqual(sent.map(\.avgHeartRate), [120])
        }
    }

    func test_lockedPassIsInterruptedAndMissingConsentIsComplete() async {
        let clock = MutableClock(end)
        let source = CountingWorkoutSource(candidates: [])
        let locked = AutomaticWorkoutDeliveryCoordinator(
            source: source, sender: CandidateRecordingSender(), attempts: InMemoryAutomaticWorkoutAttemptStore(),
            configuration: { nil }, protectedDataAvailable: { false }, clock: { clock.now }
        )
        let off = AutomaticWorkoutDeliveryCoordinator(
            source: source, sender: CandidateRecordingSender(), attempts: InMemoryAutomaticWorkoutAttemptStore(),
            configuration: { nil }, protectedDataAvailable: { true }, clock: { clock.now }
        )

        let lockedOutcome = await locked.reconcile()
        let offOutcome = await off.reconcile()

        XCTAssertEqual(lockedOutcome, .interrupted)
        XCTAssertEqual(offOutcome, .nothingDeferred)
    }

    private func reading(_ offset: TimeInterval, _ bpm: Double) -> WorkoutHeartRateReading {
        WorkoutHeartRateReading(startDate: start.addingTimeInterval(offset), bpm: bpm)
    }

    private func candidate(endingAt end: Date, settled: Bool) -> AutomaticWorkoutCandidate {
        let workout = makeEnrichmentWorkout(start: end.addingTimeInterval(-600), seconds: 600)
        return AutomaticWorkoutCandidate(id: workout.uuid, workout: HKWorkoutMapping.map(workout), isHeartRateSettled: settled)
    }

    private func makeSource(
        _ workouts: [HKWorkout],
        _ queries: FakeWorkoutEnrichmentQueries,
        timeoutNanoseconds: UInt64 = 5_000_000_000
    ) -> AutomaticWorkoutHealthSource {
        AutomaticWorkoutHealthSource(
            store: FakeHealthStore(),
            historyProvider: StubEnrichmentHistoryProvider(),
            queryTimeoutNanoseconds: timeoutNanoseconds,
            enrichment: WorkoutEnrichment(queries: queries, historyProvider: nil),
            fetchWorkouts: { _, _ in workouts }
        )
    }

    private func makeCoordinator(
        source: any AutomaticWorkoutQuerying,
        sender: any AutomaticWorkoutSending,
        attempts: InMemoryAutomaticWorkoutAttemptStore = InMemoryAutomaticWorkoutAttemptStore(),
        clock: MutableClock
    ) -> AutomaticWorkoutDeliveryCoordinator {
        let activation = start.addingTimeInterval(-3_600)
        return AutomaticWorkoutDeliveryCoordinator(
            source: source,
            sender: sender,
            attempts: attempts,
            configuration: {
                AutomaticWorkoutDeliveryConfiguration(scopeID: "scope", activationDate: activation, timeZoneIdentifier: "UTC")
            },
            protectedDataAvailable: { true },
            clock: { clock.now }
        )
    }
}

@MainActor
final class AutomaticWorkoutHeartRateObserverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func test_deferralStartsTheObserverOnceAndDeliveryStopsIt() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        XCTAssertEqual(fixture.store.executed, [workoutType])

        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true))
        await fixture.fireWorkoutUpdate()
        await fixture.fireHeartRateUpdate()

        XCTAssertEqual(fixture.store.executed, [workoutType, heartRateType])
        XCTAssertEqual(fixture.store.heartRateEnables, 1)
        XCTAssertEqual(fixture.store.heartRateDisables, 0)
        XCTAssertEqual(fixture.preferences.automaticWorkoutHeartRateDeadline, now.addingTimeInterval(300))

        await fixture.outcomes.set(.nothingDeferred)
        await fixture.fireHeartRateUpdate()

        XCTAssertEqual(fixture.store.stopped, [heartRateType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
        XCTAssertNil(fixture.preferences.automaticWorkoutHeartRateDeadline)
        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 3)
    }

    func test_optOutStopsBothObserversAndBothDeliveries() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true))
        await fixture.fireWorkoutUpdate()

        fixture.preferences.automaticWorkoutTelegramEnabled = false
        fixture.controller.refreshRegistration()

        XCTAssertEqual(Set(fixture.store.stopped), [workoutType, heartRateType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
        XCTAssertNil(fixture.preferences.automaticWorkoutHeartRateDeadline)
    }

    func test_optOutDuringAPassDoesNotStartTheObserver() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        let preferences = fixture.preferences
        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true)) {
            await MainActor.run { preferences.automaticWorkoutTelegramEnabled = false }
        }

        await fixture.fireWorkoutUpdate()

        XCTAssertEqual(fixture.store.executed, [workoutType])
        XCTAssertEqual(fixture.store.heartRateEnables, 0)
    }

    func test_foregroundWakeReconcilesAtTheDeadlineWithoutAnyHealthUpdate() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true))
        await fixture.fireWorkoutUpdate()
        await fixture.sleeper.waitForRequests(1)
        XCTAssertEqual(fixture.sleeper.intervals, [300])

        fixture.clock.advance(by: 300)
        await fixture.outcomes.set(.nothingDeferred)
        let finished = expectation(description: "wake pass")
        fixture.backgroundTasks.onEnd = { finished.fulfill() }
        fixture.sleeper.fireLatest()
        await fulfillment(of: [finished], timeout: 5)

        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 2)
        XCTAssertEqual(fixture.store.stopped, [heartRateType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
    }

    func test_interruptedPassKeepsWaitingAndSchedulesARetry() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true))
        await fixture.fireWorkoutUpdate()
        await fixture.sleeper.waitForRequests(1)

        fixture.clock.advance(by: 300)
        await fixture.outcomes.set(.interrupted)
        await fixture.fireHeartRateUpdate()
        await fixture.sleeper.waitForRequests(2)

        XCTAssertEqual(fixture.sleeper.intervals, [300, 60])
        XCTAssertTrue(fixture.store.stopped.isEmpty)
        XCTAssertEqual(fixture.store.heartRateDisables, 0)

        fixture.clock.advance(by: 72 * 3_600)
        await fixture.fireHeartRateUpdate()

        XCTAssertEqual(fixture.store.stopped, [heartRateType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
    }

    func test_overlappingPassesArmTheWaitWhenTheSecondIterationFails() async {
        let end = now.addingTimeInterval(-60)
        let workout = makeEnrichmentWorkout(start: end.addingTimeInterval(-600), seconds: 600)
        let source = OverlappingWorkoutSource(
            first: [AutomaticWorkoutCandidate(
                id: workout.uuid, workout: HKWorkoutMapping.map(workout), isHeartRateSettled: false
            )],
            second: .failure
        )
        let clock = MutableClock(now)
        let activation = now.addingTimeInterval(-3_600)
        let coordinator = AutomaticWorkoutDeliveryCoordinator(
            source: source,
            sender: CandidateRecordingSender(),
            attempts: InMemoryAutomaticWorkoutAttemptStore(),
            configuration: { .init(scopeID: "scope", activationDate: activation, timeZoneIdentifier: "UTC") },
            protectedDataAvailable: { true },
            clock: { clock.now }
        )
        let fixture = Fixture(now: now) { await AutomaticWorkoutObserverController.reconcileAll([coordinator]) }
        fixture.controller.registerSynchronouslyIfOptedIn()

        let first = Task { await fixture.fireWorkoutUpdate() }
        await source.waitForFetches(1)
        let second = Task { await fixture.fireWorkoutUpdate() }
        while await !coordinator.reconcileAgain { await Task.yield() }
        await source.releaseFirst()
        await first.value
        await second.value
        await fixture.sleeper.waitForRequests(1)

        XCTAssertEqual(fixture.store.executed, [workoutType, heartRateType])
        XCTAssertEqual(fixture.store.heartRateEnables, 1)
        XCTAssertEqual(fixture.preferences.automaticWorkoutHeartRateDeadline, end.addingTimeInterval(600))
        XCTAssertEqual(fixture.sleeper.intervals.last, 60)
    }

    func test_interruptedPassWithoutADeadlineRetriesABoundedNumberOfTimes() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.interrupted)
        await fixture.fireWorkoutUpdate()
        await fixture.fireWorkoutUpdate()

        for (index, delay) in [TimeInterval(60), 120, 240, 480, 960].enumerated() {
            await fixture.sleeper.waitForRequests(index + 1)
            guard fixture.sleeper.intervals.last == delay else {
                return XCTFail("Unexpected retries \(fixture.sleeper.intervals)")
            }
            fixture.clock.advance(by: delay)
            await fixture.fireWake()
        }
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(fixture.sleeper.intervals, [60, 120, 240, 480, 960])
        XCTAssertEqual(fixture.store.executed, [workoutType])
        XCTAssertEqual(fixture.store.heartRateEnables, 0)
        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 7)

        fixture.controller.refreshRegistration()
        await fixture.sleeper.waitForRequests(6)
        XCTAssertEqual(fixture.sleeper.intervals.last, 60)
    }

    func test_completedPassEndsTheRetries() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.interrupted)
        await fixture.fireWorkoutUpdate()
        await fixture.sleeper.waitForRequests(1)

        await fixture.outcomes.set(.nothingDeferred)
        await fixture.fireWorkoutUpdate()

        await fixture.sleeper.waitForCancellations(1)
        XCTAssertEqual(fixture.sleeper.intervals, [60])
    }

    func test_optOutCancelsTheRetry() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.interrupted)
        await fixture.fireWorkoutUpdate()
        await fixture.sleeper.waitForRequests(1)

        fixture.preferences.automaticWorkoutTelegramEnabled = false
        fixture.controller.refreshRegistration()

        await fixture.sleeper.waitForCancellations(1)
        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 1)
    }

    func test_failedDisableIsRetriedOnTheNextCompletedPassOnly() async {
        let fixture = Fixture(now: now)
        fixture.store.heartRateDisableResults = [false, true]
        fixture.controller.registerSynchronouslyIfOptedIn()

        for expected in [1, 2, 2] {
            await fixture.fireWorkoutUpdate()
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(fixture.store.heartRateDisables, expected)
        }
    }

    func test_wakeWhileLockedKeepsTheWaitAndUnlockSends() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()
        await fixture.outcomes.set(.init(deferredUntil: now.addingTimeInterval(300), isComplete: true))
        await fixture.fireWorkoutUpdate()
        await fixture.sleeper.waitForRequests(1)

        fixture.isUnlocked = false
        fixture.clock.advance(by: 300)
        fixture.sleeper.fireLatest()
        await fixture.sleeper.waitForRequests(2)

        let lockedPasses = await fixture.outcomes.passCount()
        XCTAssertEqual(lockedPasses, 1)
        XCTAssertEqual(fixture.sleeper.intervals, [300, 60])
        XCTAssertTrue(fixture.store.stopped.isEmpty)
        XCTAssertEqual(fixture.preferences.automaticWorkoutHeartRateDeadline, now.addingTimeInterval(300))

        fixture.isUnlocked = true
        await fixture.outcomes.set(.nothingDeferred)
        let stopped = expectation(description: "wait stopped")
        fixture.store.onHeartRateDisable = { stopped.fulfill() }
        fixture.controller.refreshRegistration()
        await fulfillment(of: [stopped], timeout: 5)

        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 2)
        XCTAssertEqual(fixture.store.stopped, [heartRateType])
    }

    func test_relaunchWithAStoredDeadlineRegistersSynchronouslyAndStopsWhenNothingIsDeferred() async {
        let fixture = Fixture(now: now)
        fixture.preferences.automaticWorkoutHeartRateDeadline = now.addingTimeInterval(-60)

        fixture.controller.registerSynchronouslyIfOptedIn()
        XCTAssertEqual(fixture.store.executed, [workoutType, heartRateType])

        await fixture.fireHeartRateUpdate()

        XCTAssertEqual(fixture.store.stopped, [heartRateType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
    }

    func test_relaunchWithoutAStoredDeadlineStillTurnsHeartRateDeliveryOff() async {
        let fixture = Fixture(now: now)
        fixture.controller.registerSynchronouslyIfOptedIn()

        await fixture.fireWorkoutUpdate()

        XCTAssertEqual(fixture.store.executed, [workoutType])
        XCTAssertEqual(fixture.store.heartRateDisables, 1)
    }

    func test_heartRateObserverErrorCompletesWithoutAPass() async {
        let fixture = Fixture(now: now)
        fixture.preferences.automaticWorkoutHeartRateDeadline = now.addingTimeInterval(60)
        fixture.controller.registerSynchronouslyIfOptedIn()

        await fixture.fireHeartRateUpdate(error: NSError(domain: "HealthKit", code: 1))

        let passes = await fixture.outcomes.passCount()
        XCTAssertEqual(passes, 0)
    }

    private var workoutType: String { HKObjectType.workoutType().identifier }
    private var heartRateType: String { HKQuantityTypeIdentifier.heartRate.rawValue }

    @MainActor
    private final class Fixture {
        let preferences: PreferencesStore
        let store = TypedObserverHealthStore()
        let outcomes = ScriptedOutcomes()
        let sleeper = ManualSleeper()
        let clock: MutableClock
        let backgroundTasks = NotifyingBackgroundTasks()
        private let workoutUpdates = HandlerBox()
        private let heartRateUpdates = HandlerBox()
        private let lockState = LockState()
        let controller: AutomaticWorkoutObserverController

        var isUnlocked: Bool {
            get { lockState.isUnlocked }
            set { lockState.isUnlocked = newValue }
        }

        init(now: Date, reconcile: (@Sendable () async -> AutomaticWorkoutReconcileOutcome)? = nil) {
            let suite = "AutomaticWorkoutHeartRateObserverTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            preferences = PreferencesStore(defaults: defaults)
            preferences.automaticWorkoutTelegramEnabled = true
            let clock = MutableClock(now)
            self.clock = clock
            controller = AutomaticWorkoutObserverController(
                store: store,
                preferences: preferences,
                reconcileAction: reconcile ?? { [outcomes] in await outcomes.run() },
                observerFactory: workoutUpdates.factory(.workoutType()),
                heartRateObserverFactory: heartRateUpdates.factory(HKQuantityType(.heartRate)),
                backgroundTasks: backgroundTasks,
                protectedDataAvailable: { [lockState] in lockState.isUnlocked },
                clock: { clock.now },
                sleep: { [sleeper] in try await sleeper.sleep($0) }
            )
        }

        func fireWake() async {
            let finished = XCTestExpectation(description: "wake pass")
            backgroundTasks.onEnd = { finished.fulfill() }
            sleeper.fireLatest()
            let result = await XCTWaiter().fulfillment(of: [finished], timeout: 5)
            XCTAssertEqual(result, .completed)
            backgroundTasks.onEnd = nil
        }

        func fireWorkoutUpdate() async { await fire(workoutUpdates, error: nil) }
        func fireHeartRateUpdate(error: Error? = nil) async { await fire(heartRateUpdates, error: error) }

        private func fire(_ box: HandlerBox, error: Error?) async {
            guard let handler = box.handler else { return XCTFail("Observer is not registered") }
            await withCheckedContinuation { continuation in
                handler(error) { continuation.resume() }
            }
        }
    }
}

@MainActor
private final class LockState {
    var isUnlocked = true
}

private actor OverlappingWorkoutSource: AutomaticWorkoutQuerying {
    enum Second: Sendable {
        case failure
        case hang
        case workouts([AutomaticWorkoutCandidate])
    }

    private let first: [AutomaticWorkoutCandidate]
    private let second: Second
    private var fetches = 0
    private var released = false
    private var release: CheckedContinuation<Void, Never>?
    private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(first: [AutomaticWorkoutCandidate], second: Second) {
        self.first = first
        self.second = second
    }

    func workouts(from: Date, to: Date) async throws -> [AutomaticWorkoutCandidate] {
        fetches += 1
        let ready = waiters.filter { $0.count <= fetches }
        waiters.removeAll { $0.count <= fetches }
        ready.forEach { $0.continuation.resume() }
        if fetches == 1 {
            if !released { await withCheckedContinuation { release = $0 } }
            return first
        }
        switch second {
        case .failure:
            throw SyntheticEnrichmentError.failed
        case .hang:
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            for await _ in stream {}
            continuation.finish()
            throw CancellationError()
        case .workouts(let candidates):
            return candidates
        }
    }

    func waitForFetches(_ count: Int) async {
        if fetches >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }

    func releaseFirst() {
        released = true
        release?.resume()
        release = nil
    }

    func fetchCount() -> Int { fetches }
}

private final class HandlerBox {
    private(set) var handler: AutomaticWorkoutObserverUpdateHandler?

    func factory(_ type: HKSampleType) -> AutomaticWorkoutObserverFactory {
        { [weak self] handler in
            self?.handler = handler
            return HKObserverQuery(sampleType: type, predicate: nil) { _, completion, error in handler(error, completion) }
        }
    }
}

private actor ScriptedOutcomes {
    private var outcome = AutomaticWorkoutReconcileOutcome.nothingDeferred
    private var duringPass: (@Sendable () async -> Void)?
    private var passes = 0

    func set(_ outcome: AutomaticWorkoutReconcileOutcome, duringPass: (@Sendable () async -> Void)? = nil) {
        self.outcome = outcome
        self.duringPass = duringPass
    }

    func run() async -> AutomaticWorkoutReconcileOutcome {
        passes += 1
        await duringPass?()
        return outcome
    }

    func passCount() -> Int { passes }
}

private final class ManualSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TimeInterval] = []
    private var latest: AsyncStream<Void>.Continuation?
    private var cancellations = 0
    private var cancellationWaiters: [(count: Int, reached: XCTestExpectation)] = []
    private var waiters: [(count: Int, reached: XCTestExpectation)] = []

    var intervals: [TimeInterval] { lock.withLock { recorded } }

    func sleep(_ interval: TimeInterval) async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let ready = lock.withLock {
            recorded.append(interval)
            latest = continuation
            let ready = waiters.filter { $0.count <= recorded.count }
            waiters.removeAll { $0.count <= recorded.count }
            return ready
        }
        ready.forEach { $0.reached.fulfill() }
        for await _ in stream {}
        if Task.isCancelled {
            let cancelled = lock.withLock {
                cancellations += 1
                return cancellationWaiters.filter { $0.count <= cancellations }
            }
            cancelled.forEach { $0.reached.fulfill() }
            throw CancellationError()
        }
    }

    func waitForRequests(_ count: Int) async {
        let reached = XCTestExpectation(description: "\(count) sleep requests")
        let isReady = lock.withLock {
            if recorded.count >= count { return true }
            waiters.append((count, reached))
            return false
        }
        if isReady { reached.fulfill() }
        let result = await XCTWaiter().fulfillment(of: [reached], timeout: 5)
        XCTAssertEqual(result, .completed)
    }

    func waitForCancellations(_ count: Int) async {
        let reached = XCTestExpectation(description: "\(count) cancelled sleeps")
        let isReady = lock.withLock {
            if cancellations >= count { return true }
            cancellationWaiters.append((count, reached))
            return false
        }
        if isReady { reached.fulfill() }
        let result = await XCTWaiter().fulfillment(of: [reached], timeout: 5)
        XCTAssertEqual(result, .completed)
    }

    func fireLatest() { lock.withLock { latest }?.finish() }
}

@MainActor
private final class NotifyingBackgroundTasks: AutomaticWorkoutBackgroundTaskManaging {
    var onEnd: (() -> Void)?
    func begin(expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        UIBackgroundTaskIdentifier(rawValue: 1)
    }
    func end(_ identifier: UIBackgroundTaskIdentifier) { onEnd?() }
}

private final class TypedObserverHealthStore: AutomaticWorkoutObserverHealthStore, @unchecked Sendable {
    private(set) var executed: [String] = []
    private(set) var stopped: [String] = []
    private(set) var heartRateEnables = 0
    private(set) var heartRateDisables = 0
    var heartRateDisableResults: [Bool] = []
    var onHeartRateDisable: (() -> Void)?

    func execute(_ query: HKQuery) { executed.append(query.objectType?.identifier ?? "") }
    func stop(_ query: HKQuery) { stopped.append(query.objectType?.identifier ?? "") }
    func enableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) { completion(true, nil) }
    func disableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) { completion(true, nil) }
    func enableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {
        heartRateEnables += 1
        completion(true, nil)
    }
    func disableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {
        heartRateDisables += 1
        completion(heartRateDisableResults.isEmpty ? true : heartRateDisableResults.removeFirst(), nil)
        onHeartRateDisable?()
    }
}

private actor CandidateRecordingSender: AutomaticWorkoutSending {
    private var sent: [AutomaticWorkoutCandidate] = []

    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult {
        sent.append(candidate)
        return .delivered(messageID: 1)
    }

    func workouts() -> [WorkoutDTO] { sent.map(\.workout) }
    func ids() -> [UUID] { sent.map(\.id) }
}
