import HealthCore

struct WebhookDestinationDiagnosis: Equatable {
    enum Tone: Equatable {
        case success
        case neutral
        case warning
        case failure
    }

    let tone: Tone
    let headline: String
    let details: [String]

    init?(status: WebhookTestStatus) {
        switch status {
        case .idle, .sending:
            return nil
        case .failed(let message):
            self.init(tone: .failure, headline: message)
        case .delivered(let host, let statusCode):
            self.init(
                tone: .neutral,
                headline: Self.answer(host, statusCode),
                details: ["Server responded. Test handling and subscriptions could not be verified."]
            )
        case .checked(let host, let reply):
            let headline = Self.answer(host, reply.statusCode)
            switch reply.outcome {
            case .wrongPath(let isRelay):
                self.init(
                    tone: .failure,
                    headline: headline,
                    details: ["The path in the URL looks wrong."]
                        + (isRelay ? ["This is a Pulse Commit relay. Its webhook path is /ingest."] : [])
                )
            case .relay(let report):
                self.init(tone: Self.tone(report), headline: headline, details: Self.details(report))
            case .acknowledged:
                self.init(
                    tone: .success,
                    headline: headline,
                    details: ["Test acknowledged. Subscription status unavailable."]
                )
            case .declined:
                self.init(
                    tone: .warning,
                    headline: headline,
                    details: ["Server responded but did not accept the test."]
                )
            case .unverified:
                self.init(status: .delivered(host: host, statusCode: reply.statusCode))
            }
        }
    }

    private init(tone: Tone, headline: String, details: [String] = []) {
        self.tone = tone
        self.headline = headline
        self.details = details
    }

    private static func answer(_ host: String, _ statusCode: Int) -> String {
        "\(host) · HTTP \(statusCode)"
    }

    private static func tone(_ report: WebhookTestReport) -> Tone {
        if isSubscribed(report) { return .success }
        return report.days == .unknown && report.workouts == .unknown ? .neutral : .warning
    }

    private static func isSubscribed(_ report: WebhookTestReport) -> Bool {
        if case .subscribed = report.days { return true }
        return report.workouts != .unknown && report.workouts != .nobody
    }

    private static func details(_ report: WebhookTestReport) -> [String] {
        let nobody = report.days == .nobody && report.workouts == .nobody
        var lines = [nobody ? "The address is right. Nobody is subscribed." : "The relay accepted the test."]
        switch report.days {
        case .unknown: lines.append("Days: subscription status unknown")
        case .nobody: lines.append("Days: no subscription")
        case .subscribed(let count): lines.append("Days: \(subscriptions(count))")
        }
        switch report.workouts {
        case .unknown:
            lines.append("Workouts: subscription status unknown")
        case .nobody:
            lines.append("Workouts: no subscription")
        case .everyType(let count):
            lines.append("Workouts: \(subscriptions(count)), every type")
        case .filtered(let types, let count):
            let names = types.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ")
            lines.append("Workouts: \(subscriptions(count)), only these types: \(names)")
        case .unknownFilter(let count):
            lines.append("Workouts: \(subscriptions(count)), type filter unknown")
        }
        lines.append("Tests are not forwarded to the agent, so this does not show that the agent replies.")
        switch report.history {
        case .demo: lines.append("The relay's history tools show demo data.")
        case .unavailable: lines.append("The relay's history settings are not valid. Its history tools do not work.")
        case .github, .unknown: break
        }
        return lines
    }

    private static func subscriptions(_ count: Int) -> String {
        count == 1 ? "1 subscription" : "\(count) subscriptions"
    }
}
