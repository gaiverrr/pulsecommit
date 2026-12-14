import CryptoKit
import Foundation
import HealthCore

struct AutomaticWorkoutWebhookConsentScope: Codable, Equatable, Sendable, Identifiable {
    static let currentDisclosureVersion = "1"
    static let currentPayloadVersion = "workout-event-v1"

    let destination: HealthExportDestinationIdentity
    let disclosureVersion: String
    let payloadVersion: String

    init(
        identity: WebhookConsentIdentity,
        disclosureVersion: String = Self.currentDisclosureVersion,
        payloadVersion: String = Self.currentPayloadVersion
    ) {
        self.destination = HealthExportDestinationIdentity(webhook: identity)
        self.disclosureVersion = disclosureVersion
        self.payloadVersion = payloadVersion
    }

    var id: String {
        "webhook:\(destinationFingerprint):\(disclosureVersion):\(payloadVersion)"
    }

    var targetDisplayName: String { destination.displayName }

    private var destinationFingerprint: String {
        guard case .webhook(let scheme, let host, let port, let pathSHA256) = destination else { return "" }
        let target = "\(scheme)://\(host):\(port.map(String.init) ?? "default")/\(pathSHA256)"
        return SHA256.hash(data: Data(target.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct AutomaticWorkoutWebhookConsentRecord: Codable, Equatable, Sendable {
    let scope: AutomaticWorkoutWebhookConsentScope
    let acceptedAt: Date
    let activationID: UUID
}

final class AutomaticWorkoutWebhookConsentStore: @unchecked Sendable {
    static let storageKey = "automaticWorkoutConsent.webhook"
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Date
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.clock = clock
    }

    @discardableResult
    func accept(_ scope: AutomaticWorkoutWebhookConsentScope) -> AutomaticWorkoutWebhookConsentRecord? {
        let record = AutomaticWorkoutWebhookConsentRecord(scope: scope, acceptedAt: clock(), activationID: UUID())
        guard let data = try? JSONEncoder().encode(record) else { return nil }
        lock.lock()
        defaults.set(data, forKey: Self.storageKey)
        lock.unlock()
        return record
    }

    func currentRecord(for scope: AutomaticWorkoutWebhookConsentScope) -> AutomaticWorkoutWebhookConsentRecord? {
        guard let record = record(), record.scope == scope else { return nil }
        return record
    }

    func record() -> AutomaticWorkoutWebhookConsentRecord? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: Self.storageKey) else { return nil }
        return try? JSONDecoder().decode(AutomaticWorkoutWebhookConsentRecord.self, from: data)
    }

    func invalidate() {
        lock.lock()
        defaults.removeObject(forKey: Self.storageKey)
        lock.unlock()
    }
}

struct AutomaticWorkoutWebhookDisclosure: Equatable, Sendable {
    let title = "Send finished workouts to this webhook?"
    let target: String
    let fields = "One JSON request per finished workout: workout type, start and end time with timezone, the local day, recorded duration, elapsed and moving time, and available distance, energy, pace or speed, average and maximum heart rate (from the workout, or from heart-rate readings recorded during it when the workout has none), laps and segments, plus the same details as one text field and an identifier made from a hash of the workout's Health ID. A failed or unanswered request is repeated with the same identifier, so the server can receive a workout more than once. No source app or device, effort, heart rate recovery, route, GPS, raw heart-rate samples, custom zones, full-day totals or files."
    let readers = "Pulse Commit does not run this server. Whoever operates it can read, keep and share what it receives. If this address belongs to an AI agent or an automation service, that service will process each workout."
    let retention = "The server keeps what it receives according to its operator's settings. Pulse Commit cannot delete data after it is sent."
    let timing = "Sent in the background without asking again each time. Only workouts that end after you turn this on are sent, and only within 72 hours of ending. Delivery can be delayed while the iPhone is locked, offline, or not given background time. A workout is given up after the server refuses it or fails to answer 3 times, or when the 72 hours have passed. While the server cannot be reached or answers with a temporary error, Pulse Commit keeps trying."
    let revocation = "Turn this off to stop future attempts. Requests already sent or in flight cannot be recalled; ask the server operator to delete them."
    let separation = "This permission is separate from daily exports and from Telegram workout messages. It applies only to the webhook URL saved on this screen; changing the URL turns it off."

    init(scope: AutomaticWorkoutWebhookConsentScope) { target = scope.targetDisplayName }
}
