import Foundation
import HealthCore
import HealthKit

struct WorkoutHeartRateReading: Equatable, Sendable {
    let startDate: Date
    let bpm: Double
}

struct WorkoutEffortReading: Equatable, Sendable {
    let kind: WorkoutDTO.EffortScoreKind
    let value: Double
    let startDate: Date
    let endDate: Date
}

struct WorkoutEffortRelationshipReading: Equatable, Sendable {
    let workoutID: UUID
    let isSubActivity: Bool
    let samples: [WorkoutEffortReading]
}

struct HeartRateRecoveryReading: Equatable, Sendable {
    let startDate: Date
    let bpm: Double
    let testType: Int?
    let activityType: UInt?
}

enum WorkoutEnrichmentError: Error, Equatable {
    case timedOut
    case unavailable
}

protocol WorkoutEnrichmentQuerying: Sendable {
    func heartRates(from: Date, to: Date) async throws -> [WorkoutHeartRateReading]
    func latestHeartRateStart(from: Date) async throws -> Date?
    func effortRelationships(workoutIDs: Set<UUID>, timeoutNanoseconds: UInt64) async throws -> [WorkoutEffortRelationshipReading]
    func relatedEfforts(for workout: HKWorkout, kind: WorkoutDTO.EffortScoreKind, from: Date?) async throws -> [WorkoutEffortReading]
    func heartRateRecoveries(from: Date, to: Date) async throws -> [HeartRateRecoveryReading]
}

struct WorkoutEnrichment: Sendable {
    static let minimumHeartRateSamples = 3
    static let heartRateSettlingTolerance: TimeInterval = 120
    static let heartRateLookback: TimeInterval = 24 * 3_600
    static let effortTimeoutNanoseconds: UInt64 = 10_000_000_000
    static let recoveryQueryExtension: TimeInterval = 3_600
    static let recoveryLeadTolerance: TimeInterval = 120
    static let recoveryMaximumDelay: TimeInterval = 1_800
    static let acceptedRecoveryTestTypes: Set<Int> = [1, 2]

    static var isEffortAvailable: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    private let queries: any WorkoutEnrichmentQuerying
    private let historyProvider: (any HealthHistoryDateProviding)?
    private let effortAvailable: Bool
    private let now: @Sendable () -> Date

    init(
        queries: any WorkoutEnrichmentQuerying,
        historyProvider: (any HealthHistoryDateProviding)?,
        effortAvailable: Bool = WorkoutEnrichment.isEffortAvailable,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.queries = queries
        self.historyProvider = historyProvider
        self.effortAvailable = effortAvailable
        self.now = now
    }

    init(store: any HealthStoreAuthorizing, historyProvider: (any HealthHistoryDateProviding)?) {
        self.init(queries: HealthKitWorkoutEnrichmentQueries(store: store), historyProvider: historyProvider)
    }

    func enrich(_ items: [(workout: HKWorkout, dto: WorkoutDTO)], from: Date, to: Date) async throws -> [WorkoutDTO] {
        guard !items.isEmpty else { return [] }
        let withHeartRate = try await applyingHeartRateFallback(items)
        let workouts = items.map(\.workout)
        let efforts = try await efforts(for: workouts)
        let recoveries = try await recoveries(for: workouts, from: from, to: to)
        return zip(workouts, withHeartRate).map { workout, dto in
            var result = dto
            if let effort = efforts[workout.uuid] {
                result = result.replacing(effortScore: Self.roundedToTenth(effort.value), effortScoreKind: effort.kind)
            }
            if let recovery = recoveries[workout.uuid] {
                result = result.replacing(heartRateRecoveryOneMinuteBPM: recovery)
            }
            return result
        }
    }

    func applyingHeartRateFallback(_ items: [(workout: HKWorkout, dto: WorkoutDTO)]) async throws -> [WorkoutDTO] {
        try await heartRateFallbacks(for: items).map(\.dto)
    }

    func applyingHeartRateFallbackWhenSettled(
        _ items: [(workout: HKWorkout, dto: WorkoutDTO)]
    ) async throws -> [(dto: WorkoutDTO, isSettled: Bool)] {
        let settled = try await heartRateSettlement(for: items)
        let fallbacks = try await heartRateFallbacks(for: items)
        return zip(settled, fallbacks).map { ($1.dto, $0 && $1.wasRead) }
    }

    private func heartRateSettlement(for items: [(workout: HKWorkout, dto: WorkoutDTO)]) async throws -> [Bool] {
        guard items.contains(where: { $0.dto.avgHeartRate == nil }) else { return items.map { _ in true } }
        let boundary: Date?
        do {
            boundary = try await self.boundary(for: HKQuantityType(.heartRate))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return items.map { $0.dto.avgHeartRate != nil }
        }
        var result: [Bool] = []
        result.reserveCapacity(items.count)
        for (workout, dto) in items {
            try Task.checkCancellation()
            guard dto.avgHeartRate == nil else {
                result.append(true)
                continue
            }
            let lookbackStart = workout.endDate.addingTimeInterval(-Self.heartRateLookback)
            let queryStart = max(lookbackStart, boundary ?? lookbackStart)
            guard let latest = try await Self.softly({ try await queries.latestHeartRateStart(from: queryStart) }) else {
                result.append(false)
                continue
            }
            result.append(latest.map {
                $0 >= workout.endDate.addingTimeInterval(-Self.heartRateSettlingTolerance)
            } ?? true)
        }
        return result
    }

    private func heartRateFallbacks(
        for items: [(workout: HKWorkout, dto: WorkoutDTO)]
    ) async throws -> [(dto: WorkoutDTO, wasRead: Bool)] {
        guard items.contains(where: { $0.dto.avgHeartRate == nil }) else { return items.map { ($0.dto, true) } }
        let boundary: Date?
        do {
            boundary = try await self.boundary(for: HKQuantityType(.heartRate))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return items.map { ($0.dto, $0.dto.avgHeartRate != nil) }
        }
        var result: [(dto: WorkoutDTO, wasRead: Bool)] = []
        result.reserveCapacity(items.count)
        for (workout, dto) in items {
            try Task.checkCancellation()
            guard dto.avgHeartRate == nil else {
                result.append((dto, true))
                continue
            }
            let queryStart = max(workout.startDate, boundary ?? workout.startDate)
            guard workout.endDate > queryStart else {
                result.append((dto, true))
                continue
            }
            guard let readings = try await Self.softly({ try await queries.heartRates(from: queryStart, to: workout.endDate) }) else {
                result.append((dto, false))
                continue
            }
            let active = workoutActiveIntervals(start: workout.startDate, end: workout.endDate, events: workout.workoutEvents ?? [])
            if let fallback = Self.heartRateFallback(readings, start: workout.startDate, end: workout.endDate, activeIntervals: active) {
                result.append((dto.replacing(
                    avgHeartRate: fallback.average,
                    maxHeartRate: fallback.maximum,
                    heartRateMethod: .samplesInWindow,
                    heartRateSampleCount: fallback.count
                ), true))
            } else {
                result.append((dto, true))
            }
        }
        return result
    }

    static func heartRateFallback(
        _ readings: [WorkoutHeartRateReading],
        start: Date,
        end: Date,
        activeIntervals: [DateInterval]
    ) -> (average: Double, maximum: Double, count: Int)? {
        let values = readings.filter { reading in
            reading.bpm.isFinite && reading.bpm > 0
                && reading.startDate >= start && reading.startDate < end
                && activeIntervals.contains { $0.contains(reading.startDate) }
        }.map(\.bpm)
        guard values.count >= minimumHeartRateSamples, let maximum = values.max() else { return nil }
        let average = values.reduce(0, +) / Double(values.count)
        guard average.isFinite, average > 0 else { return nil }
        return (average, maximum, values.count)
    }

    static func selectEffort(_ readings: [WorkoutEffortReading]) -> WorkoutEffortReading? {
        let valid = readings.filter { $0.value.isFinite && $0.value >= 0 }
        for kind in [WorkoutDTO.EffortScoreKind.rated, .estimated] {
            if let latest = valid.filter({ $0.kind == kind }).max(by: { $0.endDate < $1.endDate }) {
                return latest
            }
        }
        return nil
    }

    static func efforts(
        from relationships: [WorkoutEffortRelationshipReading],
        workoutIDs: Set<UUID>,
        boundaries: [WorkoutDTO.EffortScoreKind: Date]
    ) -> [UUID: WorkoutEffortReading] {
        var samplesByWorkout: [UUID: [WorkoutEffortReading]] = [:]
        for relationship in relationships where !relationship.isSubActivity && workoutIDs.contains(relationship.workoutID) {
            samplesByWorkout[relationship.workoutID, default: []].append(contentsOf: relationship.samples)
        }
        return samplesByWorkout.compactMapValues { selectEffort(clamped($0, to: boundaries)) }
    }

    static func matchRecoveries(
        _ readings: [HeartRateRecoveryReading],
        workouts: [(id: UUID, endDate: Date, activityType: UInt)]
    ) -> [UUID: Int] {
        var matched: [UUID: HeartRateRecoveryReading] = [:]
        for reading in readings {
            guard reading.bpm.isFinite, reading.bpm > 0 else { continue }
            if let testType = reading.testType, !acceptedRecoveryTestTypes.contains(testType) { continue }
            let candidates = workouts.filter {
                $0.endDate <= reading.startDate.addingTimeInterval(recoveryLeadTolerance)
                    && reading.startDate.timeIntervalSince($0.endDate) <= recoveryMaximumDelay
                    && (reading.activityType == nil || reading.activityType == $0.activityType)
            }
            guard let workout = candidates.max(by: { $0.endDate < $1.endDate }) else { continue }
            if let existing = matched[workout.id], existing.startDate >= reading.startDate { continue }
            matched[workout.id] = reading
        }
        return matched.compactMapValues { reading in
            let rounded = reading.bpm.rounded()
            return rounded.isFinite ? Int(exactly: rounded) : nil
        }
    }

    static func effortReading(from sample: HKSample) -> WorkoutEffortReading? {
        guard #available(iOS 18.0, *), let quantity = sample as? HKQuantitySample else { return nil }
        let kind: WorkoutDTO.EffortScoreKind
        switch quantity.quantityType.identifier {
        case HKQuantityTypeIdentifier.workoutEffortScore.rawValue: kind = .rated
        case HKQuantityTypeIdentifier.estimatedWorkoutEffortScore.rawValue: kind = .estimated
        default: return nil
        }
        return WorkoutEffortReading(
            kind: kind,
            value: quantity.quantity.doubleValue(for: .appleEffortScore()),
            startDate: quantity.startDate,
            endDate: quantity.endDate
        )
    }

    static func recoveryReading(from sample: HKQuantitySample) -> HeartRateRecoveryReading {
        HeartRateRecoveryReading(
            startDate: sample.startDate,
            bpm: sample.quantity.doubleValue(for: .count().unitDivided(by: .minute())),
            testType: (sample.metadata?[HKMetadataKeyHeartRateRecoveryTestType] as? NSNumber)?.intValue,
            activityType: (sample.metadata?[HKMetadataKeyHeartRateRecoveryActivityType] as? NSNumber)?.uintValue
        )
    }

    private func efforts(for workouts: [HKWorkout]) async throws -> [UUID: WorkoutEffortReading] {
        guard effortAvailable, !workouts.isEmpty, #available(iOS 18.0, *) else { return [:] }
        var boundaries: [WorkoutDTO.EffortScoreKind: Date] = [:]
        do {
            boundaries[.rated] = try await boundary(for: HKQuantityType(.workoutEffortScore))
            boundaries[.estimated] = try await boundary(for: HKQuantityType(.estimatedWorkoutEffortScore))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [:]
        }
        let ids = Set(workouts.map(\.uuid))
        do {
            let relationships = try await queries.effortRelationships(workoutIDs: ids, timeoutNanoseconds: Self.effortTimeoutNanoseconds)
            return Self.efforts(from: relationships, workoutIDs: ids, boundaries: boundaries)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as HKError where error.code == .errorInvalidArgument {
            return try await relatedEfforts(for: workouts, boundaries: boundaries)
        } catch {
            return [:]
        }
    }

    private func relatedEfforts(
        for workouts: [HKWorkout],
        boundaries: [WorkoutDTO.EffortScoreKind: Date]
    ) async throws -> [UUID: WorkoutEffortReading] {
        var result: [UUID: WorkoutEffortReading] = [:]
        for workout in workouts {
            try Task.checkCancellation()
            do {
                var readings: [WorkoutEffortReading] = []
                for kind in [WorkoutDTO.EffortScoreKind.rated, .estimated] {
                    readings += try await queries.relatedEfforts(for: workout, kind: kind, from: boundaries[kind])
                }
                result[workout.uuid] = Self.selectEffort(Self.clamped(readings, to: boundaries))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
        }
        return result
    }

    private func recoveries(for workouts: [HKWorkout], from: Date, to: Date) async throws -> [UUID: Int] {
        guard !workouts.isEmpty else { return [:] }
        try Task.checkCancellation()
        let boundary: Date?
        do {
            boundary = try await self.boundary(for: HKQuantityType(.heartRateRecoveryOneMinute))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return [:]
        }
        let queryStart = max(from, boundary ?? from)
        let queryEnd = min(to.addingTimeInterval(Self.recoveryQueryExtension), now())
        guard queryEnd > queryStart,
              let readings = try await Self.softly({ try await queries.heartRateRecoveries(from: queryStart, to: queryEnd) }) else { return [:] }
        return Self.matchRecoveries(
            readings,
            workouts: workouts.map { ($0.uuid, $0.endDate, $0.workoutActivityType.rawValue) }
        )
    }

    private static func softly<T>(_ operation: () async throws -> T) async throws -> T? {
        do {
            return try await operation()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func boundary(for type: HKObjectType) async throws -> Date? {
        guard let historyProvider, historyProvider.supportsLimitedHistoryLookup else { return nil }
        return try await historyProvider.earliestAuthorizedSampleDate(for: type)
    }

    private static func clamped(
        _ readings: [WorkoutEffortReading],
        to boundaries: [WorkoutDTO.EffortScoreKind: Date]
    ) -> [WorkoutEffortReading] {
        readings.filter { reading in
            guard let boundary = boundaries[reading.kind] else { return true }
            return reading.startDate >= boundary
        }
    }

    private static func roundedToTenth(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}

struct HealthKitWorkoutEnrichmentQueries: WorkoutEnrichmentQuerying {
    let store: any HealthStoreAuthorizing

    func heartRates(from: Date, to: Date) async throws -> [WorkoutHeartRateReading] {
        let unit = HKUnit.count().unitDivided(by: .minute())
        let samples = try await quantitySamples(
            type: HKQuantityType(.heartRate),
            predicate: HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        )
        return samples.map { WorkoutHeartRateReading(startDate: $0.startDate, bpm: $0.quantity.doubleValue(for: unit)) }
    }

    func latestHeartRateStart(from: Date) async throws -> Date? {
        try await quantitySamples(
            type: HKQuantityType(.heartRate),
            predicate: HKQuery.predicateForSamples(withStart: from, end: nil, options: .strictStartDate),
            limit: 1,
            ascending: false
        ).first?.startDate
    }

    func effortRelationships(workoutIDs: Set<UUID>, timeoutNanoseconds: UInt64) async throws -> [WorkoutEffortRelationshipReading] {
        guard #available(iOS 18.0, *) else { throw WorkoutEnrichmentError.unavailable }
        let predicate = HKQuery.predicateForObjects(with: workoutIDs)
        let operation = HealthKitQueryOperation<[WorkoutEffortRelationshipReading]>(
            store: store,
            timeoutNanoseconds: timeoutNanoseconds,
            stopsAfterFirstResult: true
        ) { complete in
            HKWorkoutEffortRelationshipQuery(predicate: predicate, anchor: nil, options: .default) { _, relationships, _, error in
                if let error {
                    complete(.failure(error))
                    return
                }
                complete(.success((relationships ?? []).map { relationship in
                    WorkoutEffortRelationshipReading(
                        workoutID: relationship.workout.uuid,
                        isSubActivity: relationship.activity != nil,
                        samples: (relationship.samples ?? []).compactMap(WorkoutEnrichment.effortReading(from:))
                    )
                }))
            }
        }
        return try await operation.value()
    }

    func relatedEfforts(for workout: HKWorkout, kind: WorkoutDTO.EffortScoreKind, from: Date?) async throws -> [WorkoutEffortReading] {
        guard #available(iOS 18.0, *) else { throw WorkoutEnrichmentError.unavailable }
        let type = kind == .rated ? HKQuantityType(.workoutEffortScore) : HKQuantityType(.estimatedWorkoutEffortScore)
        var predicates = [HKQuery.predicateForWorkoutEffortSamplesRelated(workout: workout, activity: nil)]
        if let from {
            predicates.append(HKQuery.predicateForSamples(withStart: from, end: nil, options: .strictStartDate))
        }
        let samples = try await quantitySamples(
            type: type,
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        )
        return samples.compactMap(WorkoutEnrichment.effortReading(from:))
    }

    func heartRateRecoveries(from: Date, to: Date) async throws -> [HeartRateRecoveryReading] {
        let samples = try await quantitySamples(
            type: HKQuantityType(.heartRateRecoveryOneMinute),
            predicate: HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
        )
        return samples.map(WorkoutEnrichment.recoveryReading(from:))
    }

    private func quantitySamples(
        type: HKQuantityType,
        predicate: NSPredicate,
        limit: Int = HKObjectQueryNoLimit,
        ascending: Bool = true
    ) async throws -> [HKQuantitySample] {
        let operation = HealthKitQueryOperation<[HKQuantitySample]>(
            store: store,
            timeoutNanoseconds: nil,
            stopsAfterFirstResult: false
        ) { complete in
            HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: limit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: ascending)]
            ) { _, samples, error in
                if let error {
                    complete(.failure(error))
                    return
                }
                complete(.success((samples as? [HKQuantitySample]) ?? []))
            }
        }
        return try await operation.value()
    }
}

final class HealthKitQueryOperation<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let store: any HealthStoreAuthorizing
    private let timeoutNanoseconds: UInt64?
    private let stopsAfterFirstResult: Bool
    private let makeQuery: (@escaping @Sendable (Result<Value, Error>) -> Void) -> HKQuery
    private var executedQuery: HKQuery?
    private var continuation: CheckedContinuation<Value, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var finished = false
    private var stopRequested = false

    init(
        store: any HealthStoreAuthorizing,
        timeoutNanoseconds: UInt64?,
        stopsAfterFirstResult: Bool,
        makeQuery: @escaping (@escaping @Sendable (Result<Value, Error>) -> Void) -> HKQuery
    ) {
        self.store = store
        self.timeoutNanoseconds = timeoutNanoseconds
        self.stopsAfterFirstResult = stopsAfterFirstResult
        self.makeQuery = makeQuery
    }

    func value() async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let stopsAfterFirstResult = stopsAfterFirstResult
                let query = makeQuery { [weak self] result in
                    self?.finish(result, stopQuery: stopsAfterFirstResult)
                }
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()
                startTimeout()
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
            finish(.failure(CancellationError()), stopQuery: true)
        }
    }

    private func startTimeout() {
        guard let timeoutNanoseconds else { return }
        let task = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
                self?.finish(.failure(WorkoutEnrichmentError.timedOut), stopQuery: true)
            } catch {}
        }
        lock.lock()
        if finished {
            lock.unlock()
            task.cancel()
            return
        }
        timeoutTask = task
        lock.unlock()
    }

    private func finish(_ result: Result<Value, Error>, stopQuery: Bool) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        stopRequested = stopQuery
        let continuation = self.continuation
        let query = executedQuery
        let timeout = timeoutTask
        self.continuation = nil
        executedQuery = nil
        timeoutTask = nil
        lock.unlock()
        timeout?.cancel()
        if stopQuery, let query { store.stop(query) }
        continuation?.resume(with: result)
    }
}
