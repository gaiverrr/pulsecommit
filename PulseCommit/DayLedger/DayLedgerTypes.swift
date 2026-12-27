import CryptoKit
import Foundation
import HealthCore

struct DayLedgerAddress: Codable, Hashable, Sendable {
    let sinkID: String
    let fingerprint: String

    init(sinkID: String, destination: HealthExportDestinationIdentity) {
        self.sinkID = sinkID
        self.fingerprint = destination.ledgerFingerprint
    }
}

struct DayLedgerKey: Codable, Hashable, Sendable {
    let day: String
    let address: DayLedgerAddress
}

enum DayLedgerOutcome: Equatable, Sendable {
    case confirmed(partial: Bool)
    case failed
    case unknown
}

struct DayLedgerGap: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case notRecorded
        case failed
        case unknown
    }

    let key: DayLedgerKey
    let reason: Reason
    var generation: UInt64 = 0

    var id: DayLedgerKey { key }
}

extension DayLedgerKey {
    func exportMode(in timezone: TimeZone) -> ExportRequest.Mode? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        guard let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return nil
        }
        return .range(from: day, to: day)
    }
}

struct DayGapSend: Equatable, Sendable {
    let key: DayLedgerKey
    let acknowledgedUnknown: Bool
    let generation: UInt64
}

enum DayLedgerBegin: Equatable, Sendable {
    case saved
    case notSaved
    case stale
}

struct DayLedgerMarkerError: LocalizedError {
    var isStale = false

    var errorDescription: String? {
        isStale
            ? "Nothing was sent because the app data was reset."
            : "Nothing was sent because the delivery record could not be saved. Check free storage, then try again."
    }
}

enum DayGapAbort: Equatable, Sendable {
    case superseded
    case needsAcknowledgement
}

enum DayGapSendEnd: Equatable, Sendable {
    case delivered
    case failed
    case aborted(DayGapAbort)
    case declined
}

enum DayLedgerCalendar {
    static func dayKey(daysBefore offset: Int, now: Date, timezone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let today = calendar.startOfDay(for: now)
        let day = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
        return DateBucketing.dayKey(day, in: timezone)
    }

    static func dayHasEnded(_ day: Date, at now: Date, timezone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        guard let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day)) else { return false }
        return now >= end
    }
}

extension HealthExportDestinationIdentity {
    var ledgerFingerprint: String {
        let fields: [String?]
        switch self {
        case .github(let owner, let repo, let branch, let subdir):
            fields = ["github", owner, repo, branch, subdir]
        case .telegram(let chatID, let messageThreadID):
            fields = ["telegram", chatID, messageThreadID.map(String.init)]
        case .webhook(let scheme, let host, let port, let pathSHA256):
            fields = ["webhook", scheme, host, port.map(String.init), pathSHA256]
        }
        var canonical = Data()
        for field in fields {
            if let field {
                canonical.append(Data("\(field.utf8.count):".utf8))
                canonical.append(Data(field.utf8))
            } else {
                canonical.append(Data("-".utf8))
            }
        }
        return SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
    }
}
