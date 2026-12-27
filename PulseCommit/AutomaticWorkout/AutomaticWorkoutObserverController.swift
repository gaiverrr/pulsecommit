import Foundation
import HealthKit
import UIKit

protocol AutomaticWorkoutObserverHealthStore: Sendable {
    func execute(_ query: HKQuery)
    func stop(_ query: HKQuery)
    func enableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void)
    func disableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void)
    func enableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void)
    func disableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void)
}

extension HealthStoreClient: AutomaticWorkoutObserverHealthStore {}

typealias AutomaticWorkoutObserverCompletion = () -> Void
typealias AutomaticWorkoutObserverUpdateHandler = @Sendable (
    _ error: Error?,
    _ completion: @escaping AutomaticWorkoutObserverCompletion
) -> Void
typealias AutomaticWorkoutObserverFactory = (
    _ handler: @escaping AutomaticWorkoutObserverUpdateHandler
) -> HKObserverQuery

@MainActor
protocol AutomaticWorkoutBackgroundTaskManaging: AnyObject {
    func begin(expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ identifier: UIBackgroundTaskIdentifier)
}

@MainActor
final class ApplicationAutomaticWorkoutBackgroundTaskManager: AutomaticWorkoutBackgroundTaskManaging {
    func begin(expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: "Automatic workout", expirationHandler: expiration)
    }

    func end(_ identifier: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

@MainActor
final class AutomaticWorkoutObserverController {
    static let interruptedRetryDelays: [TimeInterval] = [60, 120, 240, 480, 960]
    static let minimumWakeInterval: TimeInterval = 1

    private let store: any AutomaticWorkoutObserverHealthStore
    private let preferences: PreferencesStore
    private let reconcileAction: @Sendable () async -> AutomaticWorkoutReconcileOutcome
    private let observerFactory: AutomaticWorkoutObserverFactory
    private let heartRateObserverFactory: AutomaticWorkoutObserverFactory
    private let backgroundTasks: any AutomaticWorkoutBackgroundTaskManaging
    private let protectedDataAvailable: @MainActor () -> Bool
    private let callbackTimeoutNanoseconds: UInt64
    private let clock: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var observer: HKObserverQuery?
    private var heartRateObserver: HKObserverQuery?
    private var scheduledWake: Task<Void, Never>?
    private var scheduledWakeDate: Date?
    private var retryDate: Date?
    private var retriesUsed = 0
    private var heartRateDeliveryIsOff = false
    private var latestRun: UInt64 = 0
    private var latestAppliedRun: UInt64 = 0

    init(
        store: any AutomaticWorkoutObserverHealthStore,
        preferences: PreferencesStore,
        reconcileAction: @escaping @Sendable () async -> AutomaticWorkoutReconcileOutcome,
        observerFactory: @escaping AutomaticWorkoutObserverFactory = { handler in
            HKObserverQuery(sampleType: .workoutType(), predicate: nil) { _, completion, error in
                handler(error, completion)
            }
        },
        heartRateObserverFactory: @escaping AutomaticWorkoutObserverFactory = { handler in
            HKObserverQuery(sampleType: HKQuantityType(.heartRate), predicate: nil) { _, completion, error in
                handler(error, completion)
            }
        },
        backgroundTasks: (any AutomaticWorkoutBackgroundTaskManaging)? = nil,
        protectedDataAvailable: @escaping @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable },
        callbackTimeoutNanoseconds: UInt64 = 17_000_000_000,
        clock: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.store = store
        self.preferences = preferences
        self.reconcileAction = reconcileAction
        self.observerFactory = observerFactory
        self.heartRateObserverFactory = heartRateObserverFactory
        self.backgroundTasks = backgroundTasks ?? ApplicationAutomaticWorkoutBackgroundTaskManager()
        self.protectedDataAvailable = protectedDataAvailable
        self.callbackTimeoutNanoseconds = callbackTimeoutNanoseconds
        self.clock = clock
        self.sleep = sleep
    }

    convenience init(
        store: any AutomaticWorkoutObserverHealthStore,
        preferences: PreferencesStore,
        coordinators: [AutomaticWorkoutDeliveryCoordinator]
    ) {
        self.init(store: store, preferences: preferences, reconcileAction: {
            await Self.reconcileAll(coordinators)
        })
    }

    nonisolated static func reconcileAll(_ coordinators: [AutomaticWorkoutDeliveryCoordinator]) async -> AutomaticWorkoutReconcileOutcome {
        await withTaskGroup(of: AutomaticWorkoutReconcileOutcome.self) { group in
            for coordinator in coordinators {
                group.addTask { await coordinator.reconcile() }
            }
            return await group.reduce(.nothingDeferred) { $0.merging($1) }
        }
    }

    /// Called directly from application(_:didFinishLaunchingWithOptions:).
    /// Query registration itself is synchronous so HealthKit can deliver a
    /// background launch before SwiftUI creates its first scene.
    func registerSynchronouslyIfOptedIn() {
        guard preferences.automaticWorkoutDeliveryEnabled else { return }
        registerObserverIfNeeded()
        enableBackgroundDelivery()
        if preferences.automaticWorkoutHeartRateDeadline != nil { startHeartRateObserverIfNeeded() }
    }

    func refreshRegistration() {
        if preferences.automaticWorkoutDeliveryEnabled {
            resetRetries()
            registerObserverIfNeeded()
            enableBackgroundDelivery()
            reconcile()
        } else {
            stopObserver()
        }
    }

    func reconcile() {
        guard preferences.automaticWorkoutDeliveryEnabled,
              protectedDataAvailable() else { return }
        Task { await reconcileAndUpdateHeartRateWait() }
    }

    private func registerObserverIfNeeded() {
        guard observer == nil else { return }
        let query = observerFactory(makeUpdateHandler())
        observer = query
        store.execute(query)
    }

    private func makeUpdateHandler() -> AutomaticWorkoutObserverUpdateHandler {
        { [weak self] error, completion in
            let once = ObserverCompletionOnce(completion)
            guard error == nil else { once.call(); return }
            Task { @MainActor [weak self] in
                guard let self else { once.call(); return }
                guard self.preferences.automaticWorkoutDeliveryEnabled,
                      self.protectedDataAvailable() else {
                    once.call()
                    return
                }
                await self.runInBackgroundTask(completion: once)
            }
        }
    }

    private func runInBackgroundTask(completion: ObserverCompletionOnce) async {
        let run = ObserverBackgroundRun(completion: completion, manager: backgroundTasks)
        let work = Task { await self.reconcileAndUpdateHeartRateWait() }
        run.start(task: work, timeoutNanoseconds: callbackTimeoutNanoseconds)
        await run.waitUntilFinished()
    }

    private func reconcileAndUpdateHeartRateWait() async {
        latestRun += 1
        let run = latestRun
        let outcome = await reconcileAction()
        guard preferences.automaticWorkoutDeliveryEnabled, run > latestAppliedRun else { return }
        if let deadline = outcome.deferredUntil {
            latestAppliedRun = run
            preferences.automaticWorkoutHeartRateDeadline = deadline
            startHeartRateObserverIfNeeded()
            if outcome.isComplete {
                resetRetries()
                scheduleWake(at: deadline)
            }
        } else if outcome.isComplete {
            latestAppliedRun = run
            stopHeartRateWait()
        }
        if !outcome.isComplete { retryAfterInterruption() }
    }

    private func retryAfterInterruption() {
        let now = clock()
        if let deadline = preferences.automaticWorkoutHeartRateDeadline,
           now >= deadline.addingTimeInterval(AutomaticWorkoutDeliveryCoordinator.catchUpInterval) {
            stopHeartRateWait()
            return
        }
        let deadline = preferences.automaticWorkoutHeartRateDeadline.flatMap { $0 > now ? $0 : nil }
        guard let next = [deadline, nextRetryDate(after: now)].compactMap({ $0 }).min() else { return }
        scheduleWake(at: next)
    }

    private func nextRetryDate(after now: Date) -> Date? {
        if let retryDate, retryDate > now { return retryDate }
        guard retriesUsed < Self.interruptedRetryDelays.count else { return nil }
        let date = now.addingTimeInterval(Self.interruptedRetryDelays[retriesUsed])
        retriesUsed += 1
        retryDate = date
        return date
    }

    private func resetRetries() {
        retriesUsed = 0
        retryDate = nil
    }

    private func startHeartRateObserverIfNeeded() {
        guard heartRateObserver == nil else { return }
        heartRateDeliveryIsOff = false
        let query = heartRateObserverFactory(makeUpdateHandler())
        heartRateObserver = query
        store.execute(query)
        store.enableHeartRateBackgroundDelivery { _, _ in }
    }

    private func scheduleWake(at date: Date) {
        guard scheduledWake == nil || scheduledWakeDate != date else { return }
        scheduledWake?.cancel()
        scheduledWakeDate = date
        let interval = max(date.timeIntervalSince(clock()), Self.minimumWakeInterval)
        let sleep = sleep
        scheduledWake = Task { [weak self] in
            do { try await sleep(interval) }
            catch { return }
            guard !Task.isCancelled else { return }
            await self?.reconcileAfterWake()
        }
    }

    private func reconcileAfterWake() async {
        scheduledWake = nil
        guard preferences.automaticWorkoutDeliveryEnabled else { return }
        guard protectedDataAvailable() else {
            retryAfterInterruption()
            return
        }
        await runInBackgroundTask(completion: ObserverCompletionOnce {})
    }

    private func stopHeartRateWait() {
        resetRetries()
        scheduledWake?.cancel()
        scheduledWake = nil
        if let heartRateObserver { store.stop(heartRateObserver) }
        heartRateObserver = nil
        preferences.automaticWorkoutHeartRateDeadline = nil
        guard !heartRateDeliveryIsOff else { return }
        store.disableHeartRateBackgroundDelivery { [weak self] success, _ in
            Task { @MainActor in
                guard let self, success, self.heartRateObserver == nil else { return }
                self.heartRateDeliveryIsOff = true
            }
        }
    }

    private func enableBackgroundDelivery() {
        store.enableWorkoutBackgroundDelivery { [weak self] success, _ in
            Task { @MainActor in
                self?.preferences.automaticWorkoutRegistrationFailed = !success
            }
        }
    }

    private func stopObserver() {
        if let observer { store.stop(observer) }
        observer = nil
        store.disableWorkoutBackgroundDelivery { _, _ in }
        stopHeartRateWait()
    }
}

@MainActor
private final class ObserverBackgroundRun {
    private let completion: ObserverCompletionOnce
    private let manager: any AutomaticWorkoutBackgroundTaskManaging
    private var task: Task<Void, Never>?
    private var completionMonitor: Task<Void, Never>?
    private var deadlineTask: Task<Void, Never>?
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(completion: ObserverCompletionOnce, manager: any AutomaticWorkoutBackgroundTaskManaging) {
        self.completion = completion
        self.manager = manager
    }

    func start(task: Task<Void, Never>, timeoutNanoseconds: UInt64) {
        self.task = task
        completionMonitor = Task { [weak self] in
            await task.value
            self?.finish()
        }
        deadlineTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
            catch { return }
            self?.task?.cancel()
            self?.finish()
        }
        let identifier = manager.begin { [weak self] in
            Task { @MainActor in
                self?.task?.cancel()
                self?.finish()
            }
        }
        if finished {
            if identifier != .invalid { manager.end(identifier) }
            task.cancel()
            return
        }
        backgroundID = identifier
        if identifier == .invalid {
            task.cancel()
            finish()
        }
    }

    func waitUntilFinished() async {
        if finished { return }
        await withCheckedContinuation { continuation in
            if finished { continuation.resume() }
            else { waiters.append(continuation) }
        }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        completion.call()
        if backgroundID != .invalid { manager.end(backgroundID) }
        backgroundID = .invalid
        task = nil
        deadlineTask?.cancel()
        deadlineTask = nil
        completionMonitor = nil
        let waiters = waiters
        self.waiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private final class ObserverCompletionOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: (() -> Void)?
    init(_ completion: @escaping () -> Void) { self.completion = completion }
    func call() {
        lock.lock()
        let value = completion
        completion = nil
        lock.unlock()
        value?()
    }
}
