import CryptoKit
import Foundation
import HealthCore

enum HealthExportDestinationKind: String, Codable, CaseIterable, Sendable {
    case github
    case telegram
    case webhook
}

enum HealthExportDestinationIdentity: Codable, Equatable, Sendable {
    case github(owner: String, repo: String, branch: String, subdir: String)
    case telegram(chatID: String, messageThreadID: Int?)
    case webhook(scheme: String, host: String, port: Int?, pathSHA256: String)

    init(webhook identity: WebhookConsentIdentity) {
        let digest = SHA256.hash(data: Data(identity.path.utf8)).map { String(format: "%02x", $0) }.joined()
        self = .webhook(scheme: identity.scheme, host: identity.host, port: identity.port, pathSHA256: digest)
    }

    var kind: HealthExportDestinationKind {
        switch self {
        case .github: return .github
        case .telegram: return .telegram
        case .webhook: return .webhook
        }
    }

    var displayName: String {
        switch self {
        case .github(let owner, let repo, let branch, let subdir):
            let base = "\(owner)/\(repo) @ \(branch)"
            return subdir.isEmpty ? base : "\(base) / \(subdir)"
        case .telegram(let chatID, let messageThreadID):
            guard let messageThreadID else { return "chat \(chatID)" }
            return "chat \(chatID) · topic \(messageThreadID)"
        case .webhook(_, let host, let port, _):
            guard let port else { return host }
            return "\(host):\(port)"
        }
    }
}

enum TelegramExportFormat: String, Codable, Equatable, Sendable {
    case textAndZIP = "text_and_zip"
    case textOnly = "text_only"

    init(attachesZIP: Bool) {
        self = attachesZIP ? .textAndZIP : .textOnly
    }
}

struct HealthExportConsentScope: Codable, Equatable, Sendable, Identifiable {
    static func currentDisclosureVersion(for kind: HealthExportDestinationKind) -> String {
        switch kind {
        case .github, .telegram: return "1"
        case .webhook: return "3"
        }
    }

    let destination: HealthExportDestinationIdentity
    let enabledCategoryIds: [String]
    let disclosureVersion: String
    let telegramFormat: TelegramExportFormat?

    init(
        destination: HealthExportDestinationIdentity,
        enabledCategoryIds: Set<String>,
        disclosureVersion: String? = nil,
        telegramFormat: TelegramExportFormat? = nil
    ) {
        self.destination = destination
        self.enabledCategoryIds = enabledCategoryIds.sorted()
        self.disclosureVersion = disclosureVersion ?? Self.currentDisclosureVersion(for: destination.kind)
        self.telegramFormat = destination.kind == .telegram ? telegramFormat ?? .textAndZIP : nil
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        destination = try container.decode(HealthExportDestinationIdentity.self, forKey: .destination)
        enabledCategoryIds = try container.decode([String].self, forKey: .enabledCategoryIds)
        disclosureVersion = try container.decode(String.self, forKey: .disclosureVersion)
        if destination.kind == .telegram {
            telegramFormat = container.contains(.telegramFormat)
                ? try container.decode(TelegramExportFormat.self, forKey: .telegramFormat)
                : .textAndZIP
        } else {
            telegramFormat = nil
        }
    }

    var id: String {
        let base = "\(destination.kind.rawValue):\(destination.displayName):\(enabledCategoryIds.joined(separator: ",")):\(disclosureVersion)"
        return telegramFormat == .textOnly ? "\(base):text_only" : base
    }

    func replacingTelegramFormat(_ format: TelegramExportFormat) -> HealthExportConsentScope {
        HealthExportConsentScope(
            destination: destination,
            enabledCategoryIds: Set(enabledCategoryIds),
            disclosureVersion: disclosureVersion,
            telegramFormat: format
        )
    }
}

struct HealthExportConsentRecord: Codable, Equatable, Sendable {
    let scope: HealthExportConsentScope
    let acceptedAt: Date
}

struct ConsentRequirement: Equatable, Sendable {
    let sinkID: String
    let destination: HealthExportDestinationIdentity
    let telegramFormat: TelegramExportFormat?

    init(
        sinkID: String,
        destination: HealthExportDestinationIdentity,
        telegramFormat: TelegramExportFormat? = nil
    ) {
        self.sinkID = sinkID
        self.destination = destination
        self.telegramFormat = destination.kind == .telegram ? telegramFormat ?? .textAndZIP : nil
    }

    func scope(for enabledCategoryIds: Set<String>) -> HealthExportConsentScope {
        HealthExportConsentScope(
            destination: destination,
            enabledCategoryIds: enabledCategoryIds,
            telegramFormat: telegramFormat
        )
    }
}

struct HealthExportDisclosure: Equatable, Sendable {
    let title: String
    let target: String
    let categorySummary: String
    let formats: String
    let readers: String
    let retention: String
    let deletion: String
    let version: String
    let webhookNotice: [String]

    init(scope: HealthExportConsentScope) {
        target = scope.destination.displayName
        categorySummary = scope.enabledCategoryIds.joined(separator: ", ")
        version = scope.disclosureVersion
        switch scope.destination {
        case .github:
            title = "Allow Health export to GitHub?"
            webhookNotice = []
            formats = "summary.json, summary.md, raw samples/*.json, workout files, and route files"
            readers = "Repository collaborators and organization members with access may read the export. If the repository is public, anyone can read it."
            retention = "GitHub keeps commits according to the repository and account settings."
            deletion = "Disable this destination to stop future exports. Delete remote commits and files in GitHub; resetting Pulse Commit removes only local data."
        case .telegram:
            title = "Allow Health export to Telegram?"
            webhookNotice = []
            formats = scope.telegramFormat == .textOnly
                ? "A Markdown summary of the selected Health data, sent as text messages. No file is attached."
                : "A Markdown summary and ZIP attachment containing the selected Health data"
            readers = "Chat members, bot operators, and Telegram may process the export. An AI service may also process it only if you chose an AI-backed bot or chat; Pulse Commit has no AI integration."
            retention = "Telegram and the chosen bot or chat retain messages according to their own settings."
            deletion = "Disable this destination to stop future exports. Delete remote messages in Telegram and with the bot operator; resetting Pulse Commit removes only local data."
        case .webhook:
            title = "Allow Health export to a webhook?"
            formats = Self.webhookFormats
            readers = ""
            retention = ""
            deletion = "Disable this destination to stop future exports. Ask the server operator to delete data already sent; resetting Pulse Commit removes only local data."
            webhookNotice = Self.webhookNotice(host: target)
        }
    }
}

extension HealthExportDisclosure {
    static let webhookFormats = [
        "One JSON request per exported day: summary.json and the summary.md text for the selected categories, plus a list of the files in the export.",
        "The summary has daily values and baselines per category, State of Mind entries, and workout details: Health ID, type, start and end time, recorded, elapsed and moving time, distance, pace or speed, energy, heart rate, effort, 1-minute heart rate recovery, zones, laps and segments, and whether route points were available for the export.",
        "It names the app or device behind each workout, your energy totals and your wrist temperature, by source name and bundle identifier.",
        "It also has this iPhone's device name, time zone, app version, export time and latest sample time, and any categories that could not be read.",
        "The file list has the path and size of each file. Workout and route file names contain the workout's Health ID and type.",
        "Raw sample files, workout files and GPX routes are not sent."
    ].joined(separator: " ")

    static func webhookNotice(host: String) -> [String] {
        [
            "Pulse Commit will send the Health categories you selected to \(host) over HTTPS each time you export to this destination.",
            "Pulse Commit does not run this server. Whoever operates it can read, keep and share what it receives. Pulse Commit cannot delete data after it is sent.",
            "If this address belongs to an AI agent or an automation service, that service will process your Health data."
        ]
    }
}

final class HealthExportConsentStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var shareDayInvalidation: (@Sendable () -> Void)?
    private var telegramRecordToNarrow: HealthExportConsentRecord?

    init(defaults: UserDefaults = .standard, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults
        self.clock = clock
    }

    static func storageKey(for destination: HealthExportDestinationKind) -> String {
        "healthExportConsent.\(destination.rawValue)"
    }

    func accept(_ scope: HealthExportConsentScope) {
        let record = HealthExportConsentRecord(scope: scope, acceptedAt: clock())
        guard let data = try? JSONEncoder().encode(record) else { return }
        lock.withLock {
            if scope.destination.kind == .telegram { telegramRecordToNarrow = nil }
            defaults.set(data, forKey: Self.storageKey(for: scope.destination.kind))
        }
    }

    func withdrawTelegramZIP() {
        lock.withLock {
            guard let record = storedRecord(for: .telegram), record.scope.telegramFormat == .textAndZIP else { return }
            telegramRecordToNarrow = record
            defaults.removeObject(forKey: Self.storageKey(for: .telegram))
        }
    }

    @discardableResult
    func narrowWithdrawnTelegramConsent(matching scope: HealthExportConsentScope?) -> Bool {
        lock.withLock {
            guard let record = telegramRecordToNarrow else { return false }
            telegramRecordToNarrow = nil
            guard record.scope == scope else { return false }
            let narrowed = HealthExportConsentRecord(
                scope: record.scope.replacingTelegramFormat(.textOnly),
                acceptedAt: record.acceptedAt
            )
            guard let data = try? JSONEncoder().encode(narrowed) else { return false }
            defaults.set(data, forKey: Self.storageKey(for: .telegram))
            return true
        }
    }

    func hasCurrentConsent(for scope: HealthExportConsentScope) -> Bool {
        record(for: scope.destination.kind)?.scope == scope
    }

    func record(for destination: HealthExportDestinationKind) -> HealthExportConsentRecord? {
        lock.withLock { storedRecord(for: destination) }
    }

    private func storedRecord(for destination: HealthExportDestinationKind) -> HealthExportConsentRecord? {
        guard let data = defaults.data(forKey: Self.storageKey(for: destination)) else { return nil }
        return try? JSONDecoder().decode(HealthExportConsentRecord.self, from: data)
    }

    func invalidate(_ destination: HealthExportDestinationKind) {
        lock.withLock { removeRecord(for: destination) }
    }

    private func removeRecord(for destination: HealthExportDestinationKind) {
        switch destination {
        case .github:
            break
        case .telegram:
            telegramRecordToNarrow = nil
        case .webhook:
            if let approved = storedRecord(for: .webhook)?.scope.destination {
                defaults.set(approved.ledgerFingerprint, forKey: Self.webhookApprovalHistoryKey)
            }
        }
        defaults.removeObject(forKey: Self.storageKey(for: destination))
    }

    static let webhookApprovalHistoryKey = "healthExportConsent.webhook.previouslyApproved"

    func webhookWasApproved(_ destination: HealthExportDestinationIdentity) -> Bool {
        lock.withLock {
            storedRecord(for: .webhook)?.scope.destination == destination
                || defaults.string(forKey: Self.webhookApprovalHistoryKey) == destination.ledgerFingerprint
        }
    }

    func rememberWebhookApproval(_ destination: HealthExportDestinationIdentity) {
        lock.withLock { defaults.set(destination.ledgerFingerprint, forKey: Self.webhookApprovalHistoryKey) }
    }

    func forgetWebhookApproval() {
        lock.withLock {
            defaults.removeObject(forKey: Self.storageKey(for: .webhook))
            defaults.removeObject(forKey: Self.webhookApprovalHistoryKey)
        }
    }

    func reset() {
        lock.withLock {
            for destination in HealthExportDestinationKind.allCases {
                removeRecord(for: destination)
            }
            defaults.removeObject(forKey: Self.shareDayStorageKey)
            defaults.removeObject(forKey: Self.shortcutsOutputStorageKey)
        }
        let handler = lock.withLock { shareDayInvalidation }
        handler?()
    }

    func bindShareDayInvalidation(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { shareDayInvalidation = handler }
    }

    static let shareDayStorageKey = "healthExportConsent.shareDay"

    func acceptShareDay(_ scope: ShareDayConsentScope) {
        let record = ShareDayConsentRecord(scope: scope, acceptedAt: clock())
        guard let data = try? JSONEncoder().encode(record) else { return }
        lock.withLock {
            defaults.set(data, forKey: Self.shareDayStorageKey)
        }
    }

    func hasCurrentShareDayConsent(for scope: ShareDayConsentScope) -> Bool {
        shareDayRecord()?.scope == scope
    }

    func shareDayRecord() -> ShareDayConsentRecord? {
        lock.withLock {
            guard let data = defaults.data(forKey: Self.shareDayStorageKey) else { return nil }
            return try? JSONDecoder().decode(ShareDayConsentRecord.self, from: data)
        }
    }

    static let shortcutsOutputStorageKey = "healthExportConsent.shortcutsOutput"

    func acceptShortcutsOutput(_ scope: ShortcutsOutputConsentScope) {
        let record = ShortcutsOutputConsentRecord(scope: scope, acceptedAt: clock())
        guard let data = try? JSONEncoder().encode(record) else { return }
        lock.withLock {
            defaults.set(data, forKey: Self.shortcutsOutputStorageKey)
        }
    }

    func hasCurrentShortcutsOutputConsent(for scope: ShortcutsOutputConsentScope) -> Bool {
        shortcutsOutputRecord()?.scope == scope
    }

    func shortcutsOutputRecord() -> ShortcutsOutputConsentRecord? {
        lock.withLock {
            guard let data = defaults.data(forKey: Self.shortcutsOutputStorageKey) else { return nil }
            return try? JSONDecoder().decode(ShortcutsOutputConsentRecord.self, from: data)
        }
    }

    func revokeShortcutsOutput() {
        lock.withLock {
            defaults.removeObject(forKey: Self.shortcutsOutputStorageKey)
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
