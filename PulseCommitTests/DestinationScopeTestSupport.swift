import Foundation
import XCTest
import HealthCore
@testable import PulseCommit

final class ScopeURLProtocol: URLProtocol {
    struct Sent {
        let path: String
        let body: Data
    }

    typealias Handler = @Sendable (Int, URLRequest) -> (Int, String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var log: [Sent] = []

    static var sent: [Sent] { lock.withLock { log } }

    static func session(_ handler: @escaping Handler) -> URLSession {
        lock.withLock {
            self.handler = handler
            log = []
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ScopeURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let sent = Sent(path: request.url?.lastPathComponent ?? "", body: Self.body(of: request))
        let (index, handler) = Self.lock.withLock {
            Self.log.append(sent)
            return (Self.log.count, Self.handler)
        }
        let (status, body) = handler?(index, request) ?? (500, "")
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[0..<count])
        }
    }
}

final class LockableSecretsStore: SecretsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]
    private var locked = false

    func setLocked(_ value: Bool) { lock.withLock { locked = value } }

    func get(_ key: String) async throws -> String? {
        try lock.withLock {
            if locked { throw KeychainError.unexpectedStatus(-25308) }
            return storage[key]
        }
    }

    func set(_ value: String?, for key: String) async throws {
        try lock.withLock {
            if locked { throw KeychainError.unexpectedStatus(-25308) }
            storage[key] = value
        }
    }
}

struct ScopeRecordingSink: Sink {
    let id: String
    let delivered: @Sendable () async -> Void

    func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        await delivered()
        return .success(reference: "test", url: nil)
    }
}

final class ScopeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

enum LegacyReceipt {
    static let acceptedAt = Date(timeIntervalSince1970: 1_790_000_000)
    static let telegram = #"{"scope":{"disclosureVersion":"1","destination":{"telegram":{"chatID":"-1001234567890","messageThreadID":42}},"enabledCategoryIds":["steps","workouts"]},"acceptedAt":811692800}"#
    static let github = #"{"scope":{"disclosureVersion":"1","destination":{"github":{"repo":"health","owner":"octocat","branch":"main","subdir":""}},"enabledCategoryIds":["steps","workouts"]},"acceptedAt":811692800}"#
    static let webhookV2 = #"{"scope":{"destination":{"webhook":{"scheme":"https","host":"hooks.example.com","pathSHA256":"98f985747d2d00db5f096f8439213e306c299498818a8326f762043e2aed1af2"}},"disclosureVersion":"2","enabledCategoryIds":["steps","workouts"]},"acceptedAt":811692800}"#
    static let webhookV1 = webhookV2.replacingOccurrences(of: #""disclosureVersion":"2""#, with: #""disclosureVersion":"1""#)
}

@MainActor
struct ScopeFixture {
    static let endpoint = "https://hooks.example.com/pulse"
    static let chatID = "-1001234567890"

    let container: AppContainer
    let defaults: UserDefaults
    let secrets: LockableSecretsStore
    let workoutConsent: AutomaticWorkoutWebhookConsentStore

    static func make(
        defaults: UserDefaults? = nil,
        secrets: LockableSecretsStore = LockableSecretsStore(),
        telegramSession: @escaping @Sendable () -> URLSession = { URLSession(configuration: .ephemeral) },
        factory: (@MainActor (AppContainer) async -> Orchestrator)? = nil
    ) throws -> ScopeFixture {
        let suite = "DestinationScopeTests.\(UUID().uuidString)"
        let defaults = try defaults ?? XCTUnwrap(UserDefaults(suiteName: suite))
        let healthStore = HealthStoreClient()
        let workoutConsent = AutomaticWorkoutWebhookConsentStore(defaults: defaults)
        let container = AppContainer(
            secrets: secrets,
            preferences: PreferencesStore(defaults: defaults),
            history: try HistoryStore.inMemory(),
            healthStore: healthStore,
            registry: DefaultRegistryFactory.make(store: healthStore),
            consentStore: HealthExportConsentStore(defaults: defaults),
            automaticWorkoutConsentStore: AutomaticWorkoutConsentStore(defaults: defaults),
            automaticWorkoutWebhookConsentStore: workoutConsent,
            orchestratorFactory: factory ?? AppContainer.defaultOrchestratorFactory(
                runGate: ExportRunGate(), healthStore: healthStore, telegramSession: telegramSession
            )
        )
        return ScopeFixture(container: container, defaults: defaults, secrets: secrets, workoutConsent: workoutConsent)
    }

    func configureTelegram() async throws {
        container.preferences.enabledCategoryIds = ["steps", "workouts"]
        try await secrets.set("123:TEST", for: "tg_bot_token")
        try await secrets.set(Self.chatID, for: "tg_chat_id")
        container.preferences.telegramThreadId = 42
        container.preferences.telegramExportEnabled = true
    }

    func configureWebhook(daily: Bool, workouts: Bool) async throws {
        container.preferences.enabledCategoryIds = ["steps", "workouts"]
        try await container.saveWebhookSettings(endpoint: Self.endpoint, token: "token", tokenHeader: "Authorization")
        if daily {
            let scope = await container.webhookConsentScope()
            let accepted = await container.acceptConsentIfCurrent(try XCTUnwrap(scope))
            XCTAssertTrue(accepted)
        }
        if workouts { try await enableWorkouts() }
    }

    func enableWorkouts() async throws {
        let scope = await container.automaticWorkoutWebhookDraftScope()
        let enabled = await container.enableAutomaticWorkoutWebhookDelivery(ifCurrent: try XCTUnwrap(scope))
        XCTAssertTrue(enabled)
    }

    func store(_ receipt: String, for kind: HealthExportDestinationKind) {
        defaults.set(Data(receipt.utf8), forKey: "healthExportConsent.\(kind.rawValue)")
    }

    func hasTelegramConsent(_ format: TelegramExportFormat) -> Bool {
        container.consentStore.hasCurrentConsent(for: HealthExportConsentScope(
            destination: .telegram(chatID: Self.chatID, messageThreadID: 42),
            enabledCategoryIds: container.preferences.enabledCategoryIds,
            telegramFormat: format
        ))
    }
}
