import HealthKit
import XCTest
@testable import PulseCommit

final class HealthKitQueryOperationTests: XCTestCase {
    func test_cancelDuringExecuteStopsOnlyAfterExecuteReturns() async {
        let store = ScriptedQueryStore()
        store.holdExecute()
        let operation = makeOperation(store: store, timeout: nil, stopsAfterFirstResult: false)
        let task = Task { try await operation.operation.value() }
        await store.waitForEvents(1)
        task.cancel()
        store.releaseExecute()

        await assertThrowsCancellation { try await task.value }
        await store.waitForEvents(3)

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_timeoutDuringExecuteStopsOnlyAfterExecuteReturns() async {
        let store = ScriptedQueryStore()
        store.executeDelay = 0.3
        let operation = makeOperation(store: store, timeout: 50_000_000, stopsAfterFirstResult: false)

        do {
            _ = try await operation.operation.value()
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? WorkoutEnrichmentError, .timedOut)
        }
        await store.waitForEvents(3)

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_cancelBeforeExecuteNeverTouchesTheStore() async {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: nil, stopsAfterFirstResult: false)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await operation.operation.value()
        }

        await assertThrowsCancellation { try await task.value }

        XCTAssertEqual(store.events, [])
    }

    func test_cancelAfterExecuteStopsTheQueryOnce() async {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: nil, stopsAfterFirstResult: false)
        let task = Task { try await operation.operation.value() }
        await store.waitForEvents(2)
        task.cancel()

        await assertThrowsCancellation { try await task.value }

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_resultDuringExecuteIsReturnedAndStopsWhenRequested() async throws {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: 5_000_000_000, stopsAfterFirstResult: true)
        store.onExecute = { operation.complete(.success(7)) }

        let value = try await operation.operation.value()
        await store.waitForEvents(3)

        XCTAssertEqual(value, 7)
        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_resultDuringExecuteDoesNotStopASampleQuery() async throws {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: nil, stopsAfterFirstResult: false)
        store.onExecute = { operation.complete(.success(3)) }

        let value = try await operation.operation.value()
        await store.waitForEvents(2)

        XCTAssertEqual(value, 3)
        XCTAssertEqual(store.events, ["execute:start", "execute:end"])
    }

    func test_resultAfterTheTimeoutIsIgnored() async {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: 50_000_000, stopsAfterFirstResult: true)

        do {
            _ = try await operation.operation.value()
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? WorkoutEnrichmentError, .timedOut)
        }
        operation.complete(.success(9))

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_resultBeforeTheTimeoutWinsAndStopsOnce() async throws {
        let store = ScriptedQueryStore()
        let operation = makeOperation(store: store, timeout: 60_000_000_000, stopsAfterFirstResult: true)
        let task = Task { try await operation.operation.value() }
        await store.waitForEvents(2)
        operation.complete(.success(5))

        let value = try await task.value

        XCTAssertEqual(value, 5)
        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_workoutQueryCancelledDuringExecuteStopsOnlyAfterExecuteReturns() async {
        let store = ScriptedQueryStore()
        store.holdExecute()
        let operation = WorkoutQueryOperation(store: store, predicate: HKQuery.predicateForSamples(withStart: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600), options: .strictEndDate))
        let task = Task { try await operation.value() }
        await store.waitForEvents(1)
        task.cancel()
        store.releaseExecute()

        await assertThrowsCancellation { try await task.value }
        await store.waitForEvents(3)

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_workoutQueryCancelledAfterExecuteStopsTheQueryOnce() async {
        let store = ScriptedQueryStore()
        let operation = WorkoutQueryOperation(store: store, predicate: HKQuery.predicateForSamples(withStart: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600), options: .strictEndDate))
        let task = Task { try await operation.value() }
        await store.waitForEvents(2)
        task.cancel()

        await assertThrowsCancellation { try await task.value }
        await store.waitForEvents(3)

        XCTAssertEqual(store.events, ["execute:start", "execute:end", "stop"])
    }

    func test_workoutQueryCancelledBeforeExecuteNeverTouchesTheStore() async {
        let store = ScriptedQueryStore()
        let operation = WorkoutQueryOperation(store: store, predicate: HKQuery.predicateForSamples(withStart: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600), options: .strictEndDate))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await operation.value()
        }

        await assertThrowsCancellation { try await task.value }

        XCTAssertEqual(store.events, [])
    }

    private func makeOperation(store: ScriptedQueryStore, timeout: UInt64?, stopsAfterFirstResult: Bool) -> ScriptedOperation {
        let box = CompletionBox()
        let operation = HealthKitQueryOperation<Int>(
            store: store,
            timeoutNanoseconds: timeout,
            stopsAfterFirstResult: stopsAfterFirstResult
        ) { complete in
            box.set(complete)
            return HKSampleQuery(
                sampleType: HKQuantityType(.heartRate),
                predicate: nil,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: nil
            ) { _, _, _ in }
        }
        return ScriptedOperation(operation: operation, box: box)
    }

    private func assertThrowsCancellation<T>(_ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await body()
            XCTFail("Expected cancellation", file: file, line: line)
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)", file: file, line: line)
        }
    }
}

private struct ScriptedOperation {
    let operation: HealthKitQueryOperation<Int>
    let box: CompletionBox

    func complete(_ result: Result<Int, Error>) { box.complete(result) }
}

private final class CompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: (@Sendable (Result<Int, Error>) -> Void)?

    func set(_ completion: @escaping @Sendable (Result<Int, Error>) -> Void) {
        lock.withLock { self.completion = completion }
    }

    func complete(_ result: Result<Int, Error>) {
        lock.withLock { completion }?(result)
    }
}

private final class ScriptedQueryStore: HealthStoreAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var executeGate: DispatchSemaphore?
    var executeDelay: TimeInterval = 0
    var onExecute: () -> Void = {}

    var events: [String] { lock.withLock { log } }
    var isHealthDataAvailable: Bool { true }

    func waitForEvents(_ count: Int) async {
        for _ in 0..<200 where events.count < count {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func holdExecute() {
        lock.withLock { executeGate = DispatchSemaphore(value: 0) }
    }

    func releaseExecute() {
        lock.withLock { executeGate }?.signal()
    }

    func requestAuthorization(toShare: Set<HKSampleType>?, read: Set<HKObjectType>?) async throws {}

    func execute(_ query: HKQuery) {
        lock.withLock { log.append("execute:start") }
        if executeDelay > 0 { Thread.sleep(forTimeInterval: executeDelay) }
        if let gate = lock.withLock({ executeGate }), gate.wait(timeout: .now() + 10) == .timedOut {
            lock.withLock { log.append("execute:gate-timeout") }
        }
        onExecute()
        lock.withLock { log.append("execute:end") }
    }

    func stop(_ query: HKQuery) {
        lock.withLock { log.append("stop") }
    }

    func cumulativeSum(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> Double? { nil }
    func statusForAuthorizationRequest(read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus { .unnecessary }
    func cumulativeSumsBySource(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> [SourceSum] { [] }
}
