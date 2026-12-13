import XCTest
import HealthCore
@testable import PulseCommit

final class AutomaticWorkoutWebhookReliabilityTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func candidate(_ index: Int = 0, endingAt end: Date) -> AutomaticWorkoutCandidate {
        AutomaticWorkoutCandidate(
            id: UUID(),
            workout: WorkoutDTO(
                id: "00000000-0000-0000-0000-00000000000\(index)",
                type: .outdoorRun,
                startDate: end.addingTimeInterval(-1_800),
                endDate: end,
                durationMinutes: 30,
                distanceKm: 5,
                activeEnergyKcal: 400,
                avgHeartRate: 150,
                maxHeartRate: 170,
                route: [],
                durationSeconds: 1_800,
                distanceMeters: 5_000
            )
        )
    }

    private func makeCoordinator(
        candidates: [AutomaticWorkoutCandidate],
        sender: any AutomaticWorkoutSending,
        attempts: InMemoryAutomaticWorkoutAttemptStore,
        clock: MutableClock,
        source: CountingWorkoutSource? = nil,
        passTimeoutNanoseconds: UInt64 = 15_000_000_000
    ) -> AutomaticWorkoutDeliveryCoordinator {
        let activation = start.addingTimeInterval(-3_600)
        return AutomaticWorkoutDeliveryCoordinator(
            source: source ?? CountingWorkoutSource(candidates: candidates),
            sender: sender,
            attempts: attempts,
            configuration: {
                AutomaticWorkoutDeliveryConfiguration(scopeID: "scope", activationDate: activation, timeZoneIdentifier: "UTC")
            },
            protectedDataAvailable: { true },
            clock: { clock.now },
            passTimeoutNanoseconds: passTimeoutNanoseconds
        )
    }

    func test_notSentPassesDoNotCountAndALaterPassDelivers() async {
        let clock = MutableClock(start)
        let workout = candidate(endingAt: start.addingTimeInterval(-60))
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let sender = ScriptedWorkoutSender(results: [
            .notSent(retryAfter: start.addingTimeInterval(300)),
            .notSent(retryAfter: start.addingTimeInterval(900)),
            .notSent(retryAfter: start.addingTimeInterval(1_500)),
            .delivered(messageID: 200)
        ])
        let coordinator = makeCoordinator(candidates: [workout], sender: sender, attempts: attempts, clock: clock)

        for pass in 0..<3 {
            await coordinator.reconcile()
            let record = await attempts.record(for: workout.id)
            XCTAssertEqual(record?.attemptCount, 0, "pass \(pass)")
            XCTAssertEqual(record?.state, .rejected(retryAfter: start.addingTimeInterval(300 + Double(pass) * 600)))
            await coordinator.reconcile()
            let sentBeforeRetryTime = await sender.sentCount()
            XCTAssertEqual(sentBeforeRetryTime, pass + 1, "no resend before retryAfter")
            clock.advance(by: 600)
        }
        await coordinator.reconcile()

        let record = await attempts.record(for: workout.id)
        XCTAssertEqual(record?.state, .delivered(messageID: 200))
        XCTAssertEqual(record?.attemptCount, 1)
        let sent = await sender.sentCount()
        XCTAssertEqual(sent, 4)
    }

    func test_countingRejectionsStopAfterThreeAttempts() async throws {
        let clock = MutableClock(start)
        let workout = candidate(endingAt: start.addingTimeInterval(-60))
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let configuration = try WebhookConfiguration(
            endpoint: XCTUnwrap(URL(string: "https://hooks.example.com/pulse")),
            token: nil
        )
        let calls = Counter()
        let sender = AutomaticWorkoutWebhookSender(
            currentTarget: {
                AutomaticWorkoutWebhookTarget(scopeID: "scope", activationDate: Date(), configuration: configuration)
            },
            clock: { clock.now },
            deliver: { _, _, _, _ in
                calls.increment()
                throw WebhookSinkError.httpStatus(401)
            }
        )
        let coordinator = makeCoordinator(candidates: [workout], sender: sender, attempts: attempts, clock: clock)

        for _ in 0..<5 {
            await coordinator.reconcile()
            clock.advance(by: 16 * 60)
        }

        let record = await attempts.record(for: workout.id)
        XCTAssertEqual(calls.value, 3)
        XCTAssertEqual(record?.attemptCount, 3)
        XCTAssertTrue(AutomaticWorkoutCardState.isExhausted(try XCTUnwrap(record)))
    }

    func test_offlineCatchUpOfFiveWorkoutsLeavesNoUnknownRecordAndCountsNothing() async throws {
        OfflineStubProtocol.reset()
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [OfflineStubProtocol.self]
        let configuration = try WebhookConfiguration(
            endpoint: XCTUnwrap(URL(string: "https://hooks.example.com/pulse")),
            token: nil
        )
        let clock = MutableClock(start)
        let workouts = (1...5).map { candidate($0, endingAt: start.addingTimeInterval(Double(-60 * $0))) }
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let sender = AutomaticWorkoutWebhookSender(
            session: URLSession(configuration: sessionConfiguration),
            appVersion: "1.2.0",
            currentTarget: {
                AutomaticWorkoutWebhookTarget(scopeID: "scope", activationDate: Date(), configuration: configuration)
            },
            clock: { clock.now }
        )
        let coordinator = makeCoordinator(candidates: workouts, sender: sender, attempts: attempts, clock: clock)

        let began = Date()
        await coordinator.reconcile()

        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        XCTAssertEqual(OfflineStubProtocol.requestCount, 5)
        for workout in workouts {
            let record = await attempts.record(for: workout.id)
            XCTAssertEqual(record?.state, .rejected(retryAfter: start.addingTimeInterval(5 * 60)))
            XCTAssertEqual(record?.attemptCount, 0)
        }
    }

    func test_acknowledgedManualRetryAtTheCapSendsAgain() async {
        let clock = MutableClock(start)
        let workout = candidate(endingAt: start.addingTimeInterval(-60))
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        _ = await attempts.save(AutomaticWorkoutAttemptRecord(
            workoutID: workout.id,
            workoutEndDate: workout.workout.endDate,
            scopeID: "scope",
            attemptCount: AutomaticWorkoutDeliveryCoordinator.maximumConfirmedAttempts,
            updatedAt: start,
            state: .deliveryUnknown
        ))
        let sender = ScriptedWorkoutSender(results: [.delivered(messageID: 200)])
        let coordinator = makeCoordinator(candidates: [workout], sender: sender, attempts: attempts, clock: clock)

        await coordinator.reconcile()
        let sentWithoutAcknowledgement = await sender.sentCount()
        XCTAssertEqual(sentWithoutAcknowledgement, 0)
        await coordinator.retryUnknown(workoutID: workout.id, duplicateRiskAcknowledged: false)
        let sentWithoutRisk = await sender.sentCount()
        XCTAssertEqual(sentWithoutRisk, 0)

        await coordinator.retryUnknown(workoutID: workout.id, duplicateRiskAcknowledged: true)

        let record = await attempts.record(for: workout.id)
        let sent = await sender.sentCount()
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(record?.state, .delivered(messageID: 200))
        XCTAssertEqual(record?.attemptCount, AutomaticWorkoutDeliveryCoordinator.maximumConfirmedAttempts)
    }

    func test_secondCallerWaitsForTheActivePass() async throws {
        let clock = MutableClock(start)
        let workout = candidate(endingAt: start.addingTimeInterval(-60))
        let attempts = InMemoryAutomaticWorkoutAttemptStore()
        let sender = HangingWorkoutSender()
        let coordinator = makeCoordinator(
            candidates: [workout],
            sender: sender,
            attempts: attempts,
            clock: clock,
            passTimeoutNanoseconds: 10_000_000_000
        )
        let secondReturned = Counter()

        let first = Task { await coordinator.reconcile() }
        await sender.waitUntilStarted()
        let second = Task {
            await coordinator.reconcile()
            secondReturned.increment()
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(secondReturned.value, 0, "the second caller must not return while the pass is sending")

        await sender.release()
        await second.value
        await first.value

        let finished = await sender.finished()
        XCTAssertTrue(finished)
        let record = await attempts.record(for: workout.id)
        XCTAssertEqual(record?.state, .delivered(messageID: 200))
        let starts = await sender.startCount()
        XCTAssertEqual(starts, 1, "the follow-up pass finds the workout delivered")
    }

    func test_secondCallerStopsWaitingAtTheDeadlineAndThePassIsCancelled() async throws {
        let clock = MutableClock(start)
        let workout = candidate(endingAt: start.addingTimeInterval(-60))
        let sender = HangingWorkoutSender()
        let coordinator = makeCoordinator(
            candidates: [workout],
            sender: sender,
            attempts: InMemoryAutomaticWorkoutAttemptStore(),
            clock: clock,
            passTimeoutNanoseconds: 1_000_000_000
        )

        let first = Task { await coordinator.reconcile() }
        await sender.waitUntilStarted()
        let began = Date()
        await coordinator.reconcile()
        let waited = Date().timeIntervalSince(began)
        await first.value

        XCTAssertGreaterThan(waited, 0.15)
        XCTAssertLessThan(waited, 5)
        for _ in 0..<100 {
            if await sender.finished() { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let finished = await sender.finished()
        XCTAssertTrue(finished, "the deadline cancels the hanging send")
    }

    func test_coordinatorWithoutConfigurationMakesNoHealthQuery() async {
        let source = CountingWorkoutSource(candidates: [candidate(endingAt: start.addingTimeInterval(-60))])
        let sender = ScriptedWorkoutSender(results: [.delivered(messageID: 200)])
        let coordinator = AutomaticWorkoutDeliveryCoordinator(
            source: source,
            sender: sender,
            attempts: InMemoryAutomaticWorkoutAttemptStore(),
            configuration: { nil },
            protectedDataAvailable: { true }
        )

        await coordinator.reconcile()

        let queries = await source.queryCount()
        let sent = await sender.sentCount()
        XCTAssertEqual(queries, 0)
        XCTAssertEqual(sent, 0)
    }

    func test_attemptFileWrittenByVersion110StillDecodes() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomaticWorkoutWebhookReliabilityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("attempts-v1.json")
        let fixture = """
        {"version":1,"epoch":"0A0A0A0A-0000-4000-8000-000000000001","records":[\
        {"workoutID":"0A0A0A0A-0000-4000-8000-000000000011","workoutEndDate":821000000,"scopeID":"-1001:main:abc:1:workout-text-v1:0A0A0A0A-0000-4000-8000-0000000000AA","attemptCount":1,"updatedAt":821000100,"state":{"delivered":{"messageID":77}}},\
        {"workoutID":"0A0A0A0A-0000-4000-8000-000000000012","workoutEndDate":821000200,"scopeID":"s","attemptCount":2,"updatedAt":821000300,"state":{"rejected":{"retryAfter":821001200}}},\
        {"workoutID":"0A0A0A0A-0000-4000-8000-000000000013","workoutEndDate":821000400,"scopeID":"s","attemptCount":3,"updatedAt":821000500,"state":{"rejected":{}}},\
        {"workoutID":"0A0A0A0A-0000-4000-8000-000000000014","workoutEndDate":821000600,"scopeID":"s","attemptCount":1,"updatedAt":821000700,"state":{"deliveryUnknown":{}}},\
        {"workoutID":"0A0A0A0A-0000-4000-8000-000000000015","workoutEndDate":821000800,"scopeID":"s","attemptCount":1,"updatedAt":821000900,"state":{"sending":{}}}]}
        """
        try Data(fixture.utf8).write(to: url)
        let store = AutomaticWorkoutAttemptFileStore(url: url)

        func state(_ suffix: String) async -> AutomaticWorkoutAttemptState? {
            let id = UUID(uuidString: "0A0A0A0A-0000-4000-8000-0000000000\(suffix)")!
            guard case .found(let record) = await store.lookup(id) else { return nil }
            return record.state
        }
        let epoch = await store.epoch()
        XCTAssertEqual(epoch, UUID(uuidString: "0A0A0A0A-0000-4000-8000-000000000001"))
        let delivered = await state("11")
        let rejectedLater = await state("12")
        let rejected = await state("13")
        let unknown = await state("14")
        let sending = await state("15")
        XCTAssertEqual(delivered, .delivered(messageID: 77))
        XCTAssertEqual(rejectedLater, .rejected(retryAfter: Date(timeIntervalSinceReferenceDate: 821_001_200)))
        XCTAssertEqual(rejected, .rejected(retryAfter: nil))
        XCTAssertEqual(unknown, .deliveryUnknown)
        XCTAssertEqual(sending, .sending)

        let current = try JSONEncoder().encode(AutomaticWorkoutAttemptRecord(
            workoutID: UUID(uuidString: "0A0A0A0A-0000-4000-8000-000000000011")!,
            workoutEndDate: Date(timeIntervalSinceReferenceDate: 821_000_000),
            scopeID: "s",
            attemptCount: 0,
            updatedAt: Date(timeIntervalSinceReferenceDate: 821_000_100),
            state: .rejected(retryAfter: nil)
        ))
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: current) as? [String: Any])
        XCTAssertEqual(
            Set(keys.keys),
            ["workoutID", "workoutEndDate", "scopeID", "attemptCount", "updatedAt", "state"]
        )
        XCTAssertEqual(Set((keys["state"] as? [String: Any] ?? [:]).keys), ["rejected"])
    }
}

final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ value: Date) { self.value = value }
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(by interval: TimeInterval) { lock.lock(); value = value.addingTimeInterval(interval); lock.unlock() }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

actor CountingWorkoutSource: AutomaticWorkoutQuerying {
    private let candidates: [AutomaticWorkoutCandidate]
    private var queries = 0
    init(candidates: [AutomaticWorkoutCandidate]) { self.candidates = candidates }
    func workouts(from: Date, to: Date) async throws -> [AutomaticWorkoutCandidate] {
        queries += 1
        return candidates
    }
    func queryCount() -> Int { queries }
}

actor ScriptedWorkoutSender: AutomaticWorkoutSending {
    private var results: [AutomaticWorkoutSendResult]
    private var sent = 0
    init(results: [AutomaticWorkoutSendResult]) { self.results = results }
    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult {
        sent += 1
        return results.isEmpty ? .deliveryUnknown : results.removeFirst()
    }
    func sentCount() -> Int { sent }
}

actor HangingWorkoutSender: AutomaticWorkoutSending {
    private var starts = 0
    private var done = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult {
        starts += 1
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        while !released && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        done = true
        return released ? .delivered(messageID: 200) : .deliveryUnknown
    }

    func waitUntilStarted() async {
        if starts > 0 { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
    func release() { released = true }
    func startCount() -> Int { starts }
    func finished() -> Bool { done }
}

private final class OfflineStubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var count = 0

    static func reset() { lock.lock(); count = 0; lock.unlock() }
    static var requestCount: Int { lock.lock(); defer { lock.unlock() }; return count }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); Self.count += 1; Self.lock.unlock()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
