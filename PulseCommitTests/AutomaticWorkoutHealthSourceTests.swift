import HealthKit
import XCTest
@testable import PulseCommit

final class AutomaticWorkoutHealthSourceTests: XCTestCase {
    func test_limitedHistoryPreflightRequestsOnlyWorkoutAndFailsBeforeQuery() async {
        let from = Date(timeIntervalSince1970: 1_800_000_000)
        let provider = RecordingWorkoutHistoryProvider(
            result: [.workoutType(): from.addingTimeInterval(1)]
        )
        let store = HangingWorkoutHealthStore()
        let source = AutomaticWorkoutHealthSource(store: store, historyProvider: provider)

        do {
            _ = try await source.workouts(from: from, to: from.addingTimeInterval(100))
            XCTFail("Expected limited workout history")
        } catch {
            XCTAssertEqual(error as? HealthHistoryCoverageError, .limitedHistory)
        }

        let identifiers = await provider.requestedIdentifiers()
        XCTAssertEqual(identifiers, [HKObjectType.workoutType().identifier])
        XCTAssertEqual(store.executeCount, 0)
    }

    func test_hangingQueryTimesOutAndStopsHealthKitQuery() async {
        let provider = RecordingWorkoutHistoryProvider(result: nil, supportsLookup: false)
        let store = HangingWorkoutHealthStore()
        let source = AutomaticWorkoutHealthSource(
            store: store,
            historyProvider: provider,
            queryTimeoutNanoseconds: 100_000_000
        )

        do {
            _ = try await source.workouts(from: Date(), to: Date().addingTimeInterval(10))
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? AutomaticWorkoutHealthSourceError, .timedOut)
        }

        XCTAssertLessThanOrEqual(store.executeCount, 1)
        XCTAssertEqual(store.stopCount, store.executeCount)
    }

    func test_historyPreflightSharesTheWholeOperationTimeout() async {
        let provider = GatedWorkoutHistoryProvider()
        let store = HangingWorkoutHealthStore()
        let source = AutomaticWorkoutHealthSource(
            store: store,
            historyProvider: provider,
            queryTimeoutNanoseconds: 5_000_000
        )
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 10_000_000_000)
            await provider.release()
        }

        do {
            _ = try await source.workouts(from: Date(), to: Date().addingTimeInterval(10))
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? AutomaticWorkoutHealthSourceError, .timedOut)
        }

        let releasedBeforeReturn = await provider.wasReleased()
        XCTAssertFalse(releasedBeforeReturn, "the call must return while the preflight is still blocked")
        await provider.waitUntilStarted()
        let entered = await provider.wasStarted()
        XCTAssertTrue(entered, "the preflight must have been entered")
        XCTAssertEqual(store.executeCount, 0)
        watchdog.cancel()
        await provider.release()
    }
}

private actor GatedWorkoutHistoryProvider: HealthHistoryDateProviding {
    nonisolated let supportsLimitedHistoryLookup = true
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        started = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return nil
    }

    func waitUntilStarted() async {
        if started || released { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        (startWaiters + releaseWaiters).forEach { $0.resume() }
        startWaiters.removeAll()
        releaseWaiters.removeAll()
    }

    func wasStarted() -> Bool { started }

    func wasReleased() -> Bool { released }
}

private actor RecordingWorkoutHistoryProvider: HealthHistoryDateProviding {
    nonisolated let supportsLimitedHistoryLookup: Bool
    private let result: [HKObjectType: Date]?
    private var identifiers: [String] = []

    init(result: [HKObjectType: Date]?, supportsLookup: Bool = true) {
        self.result = result
        self.supportsLimitedHistoryLookup = supportsLookup
    }

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        identifiers = types.map(\.identifier).sorted()
        return result
    }

    func requestedIdentifiers() -> [String] { identifiers }
}

private final class HangingWorkoutHealthStore: HealthStoreAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var executions = 0
    private var stops = 0

    var isHealthDataAvailable: Bool { true }
    var executeCount: Int { lock.lock(); defer { lock.unlock() }; return executions }
    var stopCount: Int { lock.lock(); defer { lock.unlock() }; return stops }

    func requestAuthorization(toShare: Set<HKSampleType>?, read: Set<HKObjectType>?) async throws {}
    func execute(_ query: HKQuery) { lock.lock(); executions += 1; lock.unlock() }
    func stop(_ query: HKQuery) { lock.lock(); stops += 1; lock.unlock() }
    func cumulativeSum(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> Double? { nil }
    func statusForAuthorizationRequest(read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus { .unnecessary }
    func cumulativeSumsBySource(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> [SourceSum] { [] }
}
