import Foundation
import HealthCore

struct AutomaticWorkoutCandidate: Equatable, Sendable {
    let id: UUID
    let workout: WorkoutDTO
    var isHeartRateSettled = true
}

struct AutomaticWorkoutReconcileOutcome: Equatable, Sendable {
    static let nothingDeferred = Self(deferredUntil: nil, isComplete: true)
    static let interrupted = Self(deferredUntil: nil, isComplete: false)

    var deferredUntil: Date?
    var isComplete: Bool

    func merging(_ other: Self) -> Self {
        Self(
            deferredUntil: [deferredUntil, other.deferredUntil].compactMap { $0 }.min(),
            isComplete: isComplete && other.isComplete
        )
    }
}

protocol AutomaticWorkoutQuerying: Sendable {
    func workouts(from: Date, to: Date) async throws -> [AutomaticWorkoutCandidate]
}

enum AutomaticWorkoutSendResult: Equatable, Sendable {
    case delivered(messageID: Int)
    case rejected(retryAfter: Date?)
    case deliveryUnknown
    case notSent(retryAfter: Date)
}

protocol AutomaticWorkoutSending: Sendable {
    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult
}

struct AutomaticWorkoutDeliveryConfiguration: Equatable, Sendable {
    let scopeID: String
    let activationDate: Date
    let timeZoneIdentifier: String
}

enum AutomaticWorkoutAttemptState: Codable, Equatable, Sendable {
    case sending
    case delivered(messageID: Int)
    case rejected(retryAfter: Date?)
    case deliveryUnknown
}

struct AutomaticWorkoutAttemptRecord: Codable, Equatable, Sendable {
    let workoutID: UUID
    let workoutEndDate: Date
    let scopeID: String
    var attemptCount: Int
    var updatedAt: Date
    var state: AutomaticWorkoutAttemptState
}

protocol AutomaticWorkoutAttemptStoring: Sendable {
    func epoch() async -> UUID?
    func lookup(_ id: UUID) async -> AutomaticWorkoutAttemptLookup
    func latest(scopeID: String) async -> AutomaticWorkoutAttemptLookup
    func save(_ record: AutomaticWorkoutAttemptRecord) async -> Bool
    func prune(olderThan cutoff: Date) async -> Bool
    func reset() async -> Bool
}

enum AutomaticWorkoutAttemptLookup: Equatable, Sendable {
    case found(AutomaticWorkoutAttemptRecord)
    case missing
    case unavailable
}

actor InMemoryAutomaticWorkoutAttemptStore: AutomaticWorkoutAttemptStoring {
    private var records: [UUID: AutomaticWorkoutAttemptRecord] = [:]
    private var currentEpoch = UUID()

    func epoch() -> UUID? { currentEpoch }

    func lookup(_ id: UUID) -> AutomaticWorkoutAttemptLookup {
        records[id].map(AutomaticWorkoutAttemptLookup.found) ?? .missing
    }

    func record(for id: UUID) -> AutomaticWorkoutAttemptRecord? { records[id] }

    func latest(scopeID: String) -> AutomaticWorkoutAttemptLookup {
        records.values.filter { $0.scopeID == scopeID }.max(by: { $0.updatedAt < $1.updatedAt })
            .map(AutomaticWorkoutAttemptLookup.found) ?? .missing
    }

    func save(_ record: AutomaticWorkoutAttemptRecord) -> Bool {
        records[record.workoutID] = record
        return true
    }

    func prune(olderThan cutoff: Date) -> Bool {
        records = records.filter { $0.value.workoutEndDate >= cutoff }
        return true
    }

    func reset() -> Bool {
        records.removeAll()
        currentEpoch = UUID()
        return true
    }
}

actor AutomaticWorkoutDeliveryCoordinator {
    static let catchUpInterval: TimeInterval = 72 * 3_600
    static let retentionInterval: TimeInterval = 7 * 24 * 3_600
    static let maximumConfirmedAttempts = 3
    static let heartRateWaitInterval: TimeInterval = 10 * 60
    static let defaultPassTimeoutNanoseconds: UInt64 = 15_000_000_000

    private let source: any AutomaticWorkoutQuerying
    private let sender: any AutomaticWorkoutSending
    private let attempts: any AutomaticWorkoutAttemptStoring
    private let configuration: @Sendable () async -> AutomaticWorkoutDeliveryConfiguration?
    private let protectedDataAvailable: @Sendable () async -> Bool
    private let clock: @Sendable () -> Date
    private let passTimeoutNanoseconds: UInt64
    private let stateDidChange: @Sendable () async -> Void
    private final class PassProgress {
        var outcome = AutomaticWorkoutReconcileOutcome.interrupted
        var iterationDeferredUntil: Date?

        func deferDelivery(until deadline: Date) {
            iterationDeferredUntil = min(iterationDeferredUntil ?? deadline, deadline)
            outcome.deferredUntil = min(outcome.deferredUntil ?? deadline, deadline)
        }
    }

    private var activePass: (task: Task<Void, Never>, progress: PassProgress)?
    private(set) var reconcileAgain = false

    init(
        source: any AutomaticWorkoutQuerying,
        sender: any AutomaticWorkoutSending,
        attempts: any AutomaticWorkoutAttemptStoring,
        configuration: @escaping @Sendable () async -> AutomaticWorkoutDeliveryConfiguration?,
        protectedDataAvailable: @escaping @Sendable () async -> Bool,
        clock: @escaping @Sendable () -> Date = { Date() },
        passTimeoutNanoseconds: UInt64 = AutomaticWorkoutDeliveryCoordinator.defaultPassTimeoutNanoseconds,
        stateDidChange: @escaping @Sendable () async -> Void = {}
    ) {
        self.source = source
        self.sender = sender
        self.attempts = attempts
        self.configuration = configuration
        self.protectedDataAvailable = protectedDataAvailable
        self.clock = clock
        self.passTimeoutNanoseconds = passTimeoutNanoseconds
        self.stateDidChange = stateDidChange
    }

    @discardableResult
    func reconcile() async -> AutomaticWorkoutReconcileOutcome {
        if let activePass {
            reconcileAgain = true
            await AutomaticWorkoutPassWaiter.wait(
                for: activePass.task,
                timeoutNanoseconds: passTimeoutNanoseconds
            )
            return activePass.progress.outcome
        }
        let progress = PassProgress()
        let pass = Task { await self.runReconciliationPasses(progress) }
        activePass = (pass, progress)
        await AutomaticWorkoutPassWaiter.wait(
            for: pass,
            timeoutNanoseconds: passTimeoutNanoseconds
        )
        return progress.outcome
    }

    private func runReconciliationPasses(_ progress: PassProgress) async {
        repeat {
            reconcileAgain = false
            progress.outcome.isComplete = false
            progress.iterationDeferredUntil = nil
            if await performReconciliation(progress) {
                progress.outcome = .init(deferredUntil: progress.iterationDeferredUntil, isComplete: true)
            }
        } while reconcileAgain && !Task.isCancelled
        activePass = nil
    }

    func retryUnknown(workoutID: UUID, duplicateRiskAcknowledged: Bool) async {
        guard duplicateRiskAcknowledged else { return }
        guard let current = await configuration() else { return }
        guard let attemptEpoch = await attempts.epoch() else { return }
        guard case .found(var record) = await attempts.lookup(workoutID),
              record.state == .deliveryUnknown,
              record.scopeID == current.scopeID else { return }
        record.state = .rejected(retryAfter: clock())
        record.attemptCount = min(record.attemptCount, Self.maximumConfirmedAttempts - 1)
        record.updatedAt = clock()
        guard await attempts.epoch() == attemptEpoch,
              await configuration() == current else { return }
        guard await saveAndNotify(record) else { return }
        await reconcile()
    }

    private func performReconciliation(_ progress: PassProgress) async -> Bool {
        guard !Task.isCancelled, await protectedDataAvailable() else { return false }
        guard let initial = await configuration() else { return true }
        let now = clock()
        let oldestRecent = now.addingTimeInterval(-Self.catchUpInterval)
        let from = max(initial.activationDate, oldestRecent)
        guard from <= now else { return true }
        guard await attempts.prune(olderThan: now.addingTimeInterval(-Self.retentionInterval)) else { return false }

        let candidates: [AutomaticWorkoutCandidate]
        do {
            candidates = try await source.workouts(from: from, to: now)
        } catch {
            return false
        }

        for candidate in candidates.sorted(by: { $0.workout.endDate < $1.workout.endDate }) {
            guard !Task.isCancelled, await protectedDataAvailable() else { return false }
            guard eligible(candidate, from: from, through: now) else { continue }
            guard let current = await configuration(), current == initial else { return false }
            guard let attemptEpoch = await attempts.epoch() else { return false }
            let lookup = await attempts.lookup(candidate.id)
            switch lookup {
            case .unavailable:
                return false
            case .found(var existing):
                if existing.state == .sending {
                    existing.state = .deliveryUnknown
                    existing.updatedAt = now
                    guard await saveAndNotify(existing) else { return false }
                    continue
                }
                if !mayRetry(existing, at: now) { continue }
            case .missing:
                break
            }

            let heartRateDeadline = candidate.workout.endDate.addingTimeInterval(Self.heartRateWaitInterval)
            if !candidate.isHeartRateSettled, now < heartRateDeadline {
                progress.deferDelivery(until: heartRateDeadline)
                continue
            }

            let priorCount: Int
            if case .found(let existing) = lookup { priorCount = existing.attemptCount }
            else { priorCount = 0 }
            let claim = AutomaticWorkoutAttemptRecord(
                workoutID: candidate.id,
                workoutEndDate: candidate.workout.endDate,
                scopeID: current.scopeID,
                attemptCount: priorCount + 1,
                updatedAt: now,
                state: .sending
            )
            guard await saveAndNotify(claim) else { return false }
            guard await attempts.epoch() == attemptEpoch,
                  !Task.isCancelled, await protectedDataAvailable(),
                  await configuration() == current else {
                var stopped = claim
                stopped.state = .rejected(retryAfter: nil)
                if await attempts.epoch() == attemptEpoch {
                    _ = await saveAndNotify(stopped)
                }
                return false
            }

            let outcome = await sender.send(
                candidate,
                scopeID: current.scopeID,
                timeZoneIdentifier: current.timeZoneIdentifier
            )
            var completed = claim
            completed.updatedAt = clock()
            switch outcome {
            case .delivered(let messageID): completed.state = .delivered(messageID: messageID)
            case .rejected(let retryAfter): completed.state = .rejected(retryAfter: retryAfter)
            case .deliveryUnknown: completed.state = .deliveryUnknown
            case .notSent(let retryAfter):
                completed.state = .rejected(retryAfter: retryAfter)
                completed.attemptCount = priorCount
            }
            guard await attempts.epoch() == attemptEpoch,
                  await configuration() == current else { return false }
            guard await saveAndNotify(completed) else { return false }
        }
        return true
    }

    private func saveAndNotify(_ record: AutomaticWorkoutAttemptRecord) async -> Bool {
        guard await attempts.save(record) else { return false }
        await stateDidChange()
        return true
    }

    private func eligible(_ candidate: AutomaticWorkoutCandidate, from: Date, through now: Date) -> Bool {
        let workout = candidate.workout
        guard workout.startDate.timeIntervalSinceReferenceDate.isFinite,
              workout.endDate.timeIntervalSinceReferenceDate.isFinite,
              workout.endDate >= from,
              workout.endDate <= now,
              workout.endDate > workout.startDate,
              let duration = workout.durationSeconds,
              duration.isFinite,
              duration > 0 else { return false }
        return true
    }

    private func mayRetry(_ record: AutomaticWorkoutAttemptRecord, at now: Date) -> Bool {
        switch record.state {
        case .delivered, .deliveryUnknown, .sending:
            return false
        case .rejected(let retryAfter):
            guard record.attemptCount < Self.maximumConfirmedAttempts else { return false }
            return retryAfter.map { $0 <= now } ?? true
        }
    }
}

private final class AutomaticWorkoutPassWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    static func wait(for task: Task<Void, Never>, timeoutNanoseconds: UInt64) async {
        let waiter = AutomaticWorkoutPassWaiter()
        Task {
            await task.value
            waiter.finish()
        }
        Task {
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
            catch { return }
            task.cancel()
            waiter.finish()
        }
        await withTaskCancellationHandler {
            await waiter.suspend()
        } onCancel: {
            task.cancel()
            waiter.finish()
        }
    }

    private func suspend() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if finished {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    private func finish() {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume()
    }
}
