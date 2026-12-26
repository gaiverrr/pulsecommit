import Foundation
import HealthCore
@testable import PulseCommit

struct LedgerDataCategory: HealthCategory {
    let id = "steps"
    let displayName = "Steps"
    var onFetch: @Sendable () async -> Void = {}

    func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        await onFetch()
        return [QuantitySampleDTO(
            categoryID: id,
            startDate: from.addingTimeInterval(60),
            endDate: from.addingTimeInterval(120),
            value: 777_123,
            unit: "count",
            sourceName: "Fixture Watch",
            sourceBundleID: "com.apple.health"
        )]
    }

    func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        SummaryFragment(metrics: ["count": .int(samples.count)], unit: "count")
    }
}

final class LedgerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) { self.value = value }

    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); defer { lock.unlock() }; value = newValue }
    }
}

actor LedgerBarrier {
    private var isArmed = false
    private var isReached = false
    private var held: CheckedContinuation<Void, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func arm() { isArmed = true }

    func pass() async -> Bool {
        guard isArmed else { return false }
        isArmed = false
        isReached = true
        waiters.forEach { $0.resume() }
        waiters = []
        await withCheckedContinuation { held = $0 }
        return true
    }

    func waitUntilReached() async {
        if isReached { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        held?.resume()
        held = nil
    }
}

struct LedgerStubFailure: LocalizedError {
    var errorDescription: String? { "stub refused token fixture-secret" }
}

actor LedgerSink: Sink {
    nonisolated let id: String
    private var errors: [String: any Error] = [:]
    private var days: [String] = []
    private var isHeld = false
    private var released: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var onDeliver: (@Sendable () async -> Void)?

    init(_ id: String) { self.id = id }

    func fail(_ day: String, with error: (any Error)?) { errors[day] = error }
    func hold() { isHeld = true }
    func onDeliver(_ action: @escaping @Sendable () async -> Void) { onDeliver = action }
    func deliveredDays() -> [String] { days }

    func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        let day = DateBucketing.dayKey(snapshot.date, in: TimeZone(identifier: snapshot.timezone) ?? .current)
        days.append(day)
        startWaiters.forEach { $0.resume() }
        startWaiters = []
        await onDeliver?()
        if isHeld { await withCheckedContinuation { released = $0 } }
        try Task.checkCancellation()
        if let error = errors[day] { throw error }
        return .success(reference: "ref-\(id)", url: nil)
    }

    func waitUntilStarted() async {
        if !days.isEmpty { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        isHeld = false
        released?.resume()
        released = nil
    }
}

final class LedgerURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) -> Result<(Int, String), URLError>

    private static let lock = NSLock()
    private static var handler: Handler?
    private static var paths: [String] = []

    static var requests: [String] {
        lock.lock()
        defer { lock.unlock() }
        return paths
    }

    static func session(_ handler: @escaping Handler) -> URLSession {
        lock.lock()
        self.handler = handler
        paths = []
        lock.unlock()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LedgerURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.paths.append("\(request.httpMethod ?? "") \(request.url?.path ?? "")")
        let handler = Self.handler
        Self.lock.unlock()
        switch handler?(request) ?? .failure(URLError(.unknown)) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let (status, body)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

extension DayLedgerStore {
    func begin(_ key: DayLedgerKey) {
        begin(key, generation: generation)
    }

    func settle(_ key: DayLedgerKey, outcome: DayLedgerOutcome) {
        settle(key, generation: generation, outcome: outcome)
    }

    func dismiss(_ key: DayLedgerKey) {
        dismiss(DayLedgerGap(key: key, reason: .failed, generation: generation))
    }
}
