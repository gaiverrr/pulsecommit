import Foundation

public struct WebhookTestReport: Equatable, Sendable {
    public enum Days: Equatable, Sendable {
        case unknown
        case nobody
        case subscribed(count: Int)
    }

    public enum Workouts: Equatable, Sendable {
        case unknown
        case nobody
        case everyType(count: Int)
        case only(types: [String], count: Int)
        case unknownFilter(count: Int)
    }

    public enum History: Equatable, Sendable {
        case unknown
        case github
        case demo
        case unavailable
    }

    public let days: Days
    public let workouts: Workouts
    public let history: History

    public init(days: Days, workouts: Workouts, history: History = .unknown) {
        self.days = days
        self.workouts = workouts
        self.history = history
    }
}

public struct WebhookTestReply: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        case wrongPath(isRelay: Bool)
        case relay(WebhookTestReport)
        case acknowledged
        case declined
        case unverified
    }

    public static let maxBodyBytes = 16 * 1024
    static let relayReceiver = "pulsecommit-relay"
    static let relayRootText = "pulsecommit-mcp remote"
    static let maxWorkoutTypes = 100

    public let statusCode: Int
    public let outcome: Outcome

    public init(statusCode: Int, outcome: Outcome) {
        self.statusCode = statusCode
        self.outcome = outcome
    }

    init(statusCode: Int, contentType: String?, body: Data) {
        self.statusCode = statusCode
        let isWhole = body.count <= Self.maxBodyBytes
        let body = body.prefix(Self.maxBodyBytes)
        let decoded = isWhole ? try? JSONDecoder().decode(Body.self, from: body) : nil
        let text = String(decoding: body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        let isRelayRoot = text.hasPrefix(Self.relayRootText)
        let isRelay = decoded?.receiver == Self.relayReceiver
        if Self.isWrongPath(statusCode) || isRelayRoot || Self.isHTML(contentType: contentType, text: text) {
            outcome = .wrongPath(isRelay: isRelayRoot || isRelay)
        } else if let decoded, decoded.isNegative {
            outcome = .declined
        } else if let decoded, decoded.isAffirmative {
            outcome = isRelay ? .relay(decoded.report) : .acknowledged
        } else {
            outcome = .unverified
        }
    }

    static func isWrongPath(_ statusCode: Int) -> Bool {
        statusCode == 404 || statusCode == 405
    }

    private static func isHTML(contentType: String?, text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let mediaType = contentType?
            .split(separator: ";").first?
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        if mediaType == "text/html" || mediaType == "application/xhtml+xml" { return true }
        let start = text.prefix(16).lowercased()
        return start.hasPrefix("<!doctype html") || start.hasPrefix("<html")
    }
}

private struct Body: Decodable {
    let receiver: String?
    let isAffirmative: Bool
    let isNegative: Bool
    let report: WebhookTestReport

    private enum CodingKeys: String, CodingKey {
        case ok
        case test
        case ignored
        case receiver
        case subscriptions
        case historySource = "history_source"
        case historyConfiguration = "history_configuration"
    }

    private enum KindKeys: String, CodingKey {
        case days = "daily_export"
        case workouts = "workout"
    }

    private enum FieldKeys: String, CodingKey {
        case count
        case workoutTypes = "workout_types"
    }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: CodingKeys.self)
        receiver = try? root.decode(String.self, forKey: .receiver)
        let ok = try? root.decode(Bool.self, forKey: .ok)
        let test = try? root.decode(Bool.self, forKey: .test)
        let ignored = try? root.decode(Bool.self, forKey: .ignored)
        isAffirmative = ok == true && test == true
        isNegative = ok == false || test == false || ignored == true
        let kinds = try? root.nestedContainer(keyedBy: KindKeys.self, forKey: .subscriptions)
        report = WebhookTestReport(
            days: Self.days(try? kinds?.nestedContainer(keyedBy: FieldKeys.self, forKey: .days)),
            workouts: Self.workouts(try? kinds?.nestedContainer(keyedBy: FieldKeys.self, forKey: .workouts)),
            history: Self.history(
                source: try? root.decode(String.self, forKey: .historySource),
                configuration: try? root.decode(String.self, forKey: .historyConfiguration)
            )
        )
    }

    private static func history(source: String?, configuration: String?) -> WebhookTestReport.History {
        switch source {
        case "github": return .github
        case "demo": return .demo
        case nil where configuration == "unavailable": return .unavailable
        default: return .unknown
        }
    }

    private static func count(_ fields: KeyedDecodingContainer<FieldKeys>?) -> Int? {
        guard let value = try? fields?.decode(Int.self, forKey: .count), value >= 0 else { return nil }
        return value
    }

    private static func days(_ fields: KeyedDecodingContainer<FieldKeys>?) -> WebhookTestReport.Days {
        guard let count = count(fields) else { return .unknown }
        return count == 0 ? .nobody : .subscribed(count: count)
    }

    private static func workouts(_ fields: KeyedDecodingContainer<FieldKeys>?) -> WebhookTestReport.Workouts {
        guard let fields, let count = count(fields) else { return .unknown }
        guard count > 0 else { return .nobody }
        if (try? fields.decodeNil(forKey: .workoutTypes)) == true { return .everyType(count: count) }
        guard let types = try? fields.decode([String].self, forKey: .workoutTypes),
              (1...WebhookTestReply.maxWorkoutTypes).contains(types.count),
              types.allSatisfy(isWorkoutType) else { return .unknownFilter(count: count) }
        return .only(types: types, count: count)
    }

    private static func isWorkoutType(_ value: String) -> Bool {
        (1...64).contains(value.utf8.count)
            && value.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }
}
