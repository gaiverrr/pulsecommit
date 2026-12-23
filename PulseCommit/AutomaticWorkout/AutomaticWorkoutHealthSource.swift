import Foundation
import HealthCore
import HealthKit

struct AutomaticWorkoutHealthSource: AutomaticWorkoutQuerying {
    typealias WorkoutFetch = @Sendable (any HealthStoreAuthorizing, NSPredicate) async throws -> [HKWorkout]

    static let defaultQueryTimeoutNanoseconds: UInt64 = 10_000_000_000

    let store: any HealthStoreAuthorizing
    let historyProvider: any HealthHistoryDateProviding
    let queryTimeoutNanoseconds: UInt64
    let enrichment: WorkoutEnrichment
    let fetchWorkouts: WorkoutFetch

    init(
        store: any HealthStoreAuthorizing,
        historyProvider: any HealthHistoryDateProviding,
        queryTimeoutNanoseconds: UInt64 = Self.defaultQueryTimeoutNanoseconds
    ) {
        self.init(
            store: store,
            historyProvider: historyProvider,
            queryTimeoutNanoseconds: queryTimeoutNanoseconds,
            enrichment: WorkoutEnrichment(store: store, historyProvider: historyProvider),
            fetchWorkouts: { store, predicate in
                try await WorkoutQueryOperation(store: store, predicate: predicate).value()
            }
        )
    }

    init(
        store: any HealthStoreAuthorizing,
        historyProvider: any HealthHistoryDateProviding,
        queryTimeoutNanoseconds: UInt64,
        enrichment: WorkoutEnrichment,
        fetchWorkouts: @escaping WorkoutFetch
    ) {
        self.store = store
        self.historyProvider = historyProvider
        self.queryTimeoutNanoseconds = queryTimeoutNanoseconds
        self.enrichment = enrichment
        self.fetchWorkouts = fetchWorkouts
    }

    func workouts(from: Date, to: Date) async throws -> [AutomaticWorkoutCandidate] {
        let predicate = HKQuery.predicateForSamples(
            withStart: from,
            end: to,
            options: .strictEndDate
        )
        let operation = TimedWorkoutFetchOperation(
            store: store,
            historyProvider: historyProvider,
            predicate: predicate,
            coverageStart: from,
            timeoutNanoseconds: queryTimeoutNanoseconds,
            enrichment: enrichment,
            fetchWorkouts: fetchWorkouts
        )
        return try await operation.value()
    }
}

enum AutomaticWorkoutHealthSourceError: Error, Equatable {
    case timedOut
}

private final class TimedWorkoutFetchOperation: @unchecked Sendable {
    private let lock = NSLock()
    private let store: any HealthStoreAuthorizing
    private let historyProvider: any HealthHistoryDateProviding
    private let predicate: NSPredicate
    private let coverageStart: Date
    private let timeoutNanoseconds: UInt64
    private let enrichment: WorkoutEnrichment
    private let fetchWorkouts: AutomaticWorkoutHealthSource.WorkoutFetch
    private var continuation: CheckedContinuation<[AutomaticWorkoutCandidate], Error>?
    private var workTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var unenriched: [AutomaticWorkoutCandidate]?
    private var finished = false

    init(
        store: any HealthStoreAuthorizing,
        historyProvider: any HealthHistoryDateProviding,
        predicate: NSPredicate,
        coverageStart: Date,
        timeoutNanoseconds: UInt64,
        enrichment: WorkoutEnrichment,
        fetchWorkouts: @escaping AutomaticWorkoutHealthSource.WorkoutFetch
    ) {
        self.store = store
        self.historyProvider = historyProvider
        self.predicate = predicate
        self.coverageStart = coverageStart
        self.timeoutNanoseconds = timeoutNanoseconds
        self.enrichment = enrichment
        self.fetchWorkouts = fetchWorkouts
    }

    func value() async throws -> [AutomaticWorkoutCandidate] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()
                start()
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    private func start() {
        let store = store
        let historyProvider = historyProvider
        let predicate = predicate
        let coverageStart = coverageStart
        let enrichment = enrichment
        let fetchWorkouts = fetchWorkouts
        let work = Task { [weak self] in
            do {
                if historyProvider.supportsLimitedHistoryLookup {
                    let workoutType = HKObjectType.workoutType()
                    let boundaries: [HKObjectType: Date]?
                    do {
                        boundaries = try await historyProvider.earliestAuthorizedSampleDates(for: [workoutType])
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        throw HealthHistoryCoverageError.checkFailed
                    }
                    if let boundary = boundaries?[workoutType], boundary > coverageStart {
                        throw HealthHistoryCoverageError.limitedHistory
                    }
                }
                try Task.checkCancellation()
                let workouts = try await fetchWorkouts(store, predicate)
                let mapped = workouts.map { (workout: $0, dto: HKWorkoutMapping.map($0)) }
                self?.recordUnenriched(mapped.map {
                    AutomaticWorkoutCandidate(
                        id: $0.workout.uuid,
                        workout: $0.dto,
                        isHeartRateSettled: $0.dto.avgHeartRate != nil
                    )
                })
                let enriched = try await enrichment.applyingHeartRateFallbackWhenSettled(mapped)
                self?.finish(.success(zip(workouts, enriched).map {
                    AutomaticWorkoutCandidate(id: $0.uuid, workout: $1.dto, isHeartRateSettled: $1.isSettled)
                }))
            } catch {
                self?.finish(.failure(error))
            }
        }
        let timeoutNanoseconds = timeoutNanoseconds
        let timeout = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                self?.finishAtDeadline()
            } catch {}
        }
        install(work: work, timeout: timeout)
    }

    private func recordUnenriched(_ candidates: [AutomaticWorkoutCandidate]) {
        lock.lock()
        unenriched = candidates
        lock.unlock()
    }

    private func finishAtDeadline() {
        lock.lock()
        let candidates = unenriched
        lock.unlock()
        if let candidates {
            finish(.success(candidates))
        } else {
            finish(.failure(AutomaticWorkoutHealthSourceError.timedOut))
        }
    }

    private func install(work: Task<Void, Never>, timeout: Task<Void, Never>) {
        lock.lock()
        if finished {
            lock.unlock()
            work.cancel()
            timeout.cancel()
            return
        }
        workTask = work
        timeoutTask = timeout
        lock.unlock()
    }

    private func finish(_ result: Result<[AutomaticWorkoutCandidate], Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation
        let work = workTask
        let timeout = timeoutTask
        self.continuation = nil
        workTask = nil
        timeoutTask = nil
        lock.unlock()
        work?.cancel()
        timeout?.cancel()
        continuation?.resume(with: result)
    }
}

final class WorkoutQueryOperation: @unchecked Sendable {
    private let lock = NSLock()
    private let store: any HealthStoreAuthorizing
    private let predicate: NSPredicate
    private var executedQuery: HKQuery?
    private var continuation: CheckedContinuation<[HKWorkout], Error>?
    private var finished = false
    private var stopRequested = false

    init(store: any HealthStoreAuthorizing, predicate: NSPredicate) {
        self.store = store
        self.predicate = predicate
    }

    func value() async throws -> [HKWorkout] {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKSampleQuery(
                    sampleType: HKObjectType.workoutType(),
                    predicate: predicate,
                    limit: HKObjectQueryNoLimit,
                    sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: true)]
                ) { [weak self] _, samples, error in
                    if let error { self?.finish(.failure(error)); return }
                    self?.finish(.success((samples as? [HKWorkout]) ?? []))
                }
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()
                store.execute(query)
                lock.lock()
                if finished {
                    let shouldStop = stopRequested
                    lock.unlock()
                    if shouldStop { store.stop(query) }
                } else {
                    executedQuery = query
                    lock.unlock()
                }
            }
        } onCancel: {
            cancel()
        }
    }

    private func cancel() {
        finish(.failure(CancellationError()), stopQuery: true)
    }

    private func finish(_ result: Result<[HKWorkout], Error>, stopQuery: Bool = false) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        stopRequested = stopQuery
        let continuation = self.continuation
        let query = executedQuery
        self.continuation = nil
        executedQuery = nil
        lock.unlock()
        if stopQuery, let query { store.stop(query) }
        continuation?.resume(with: result)
    }
}
