import Foundation

struct ShareDayConsentScope: Codable, Equatable, Sendable, Identifiable {
    static let currentDisclosureVersion = "1"

    let enabledCategoryIds: [String]
    let disclosureVersion: String

    init(
        enabledCategoryIds: Set<String>,
        disclosureVersion: String = Self.currentDisclosureVersion
    ) {
        self.enabledCategoryIds = enabledCategoryIds.sorted()
        self.disclosureVersion = disclosureVersion
    }

    var id: String {
        "share:\(enabledCategoryIds.joined(separator: ",")):\(disclosureVersion)"
    }
}

struct ShareDayConsentRecord: Codable, Equatable, Sendable {
    let scope: ShareDayConsentScope
    let acceptedAt: Date
}

struct ShareDayDisclosure: Equatable, Sendable {
    static let clipboardLifetime: TimeInterval = 600

    let title = "Share this day outside Pulse Commit?"
    let allowLabel = "Allow sharing"
    let notice = [
        "The iOS share sheet hands a file with your selected Health categories to the app or person you pick.",
        "Pulse Commit cannot recall it after that. Whoever receives the file or text can read, keep and pass it on.",
        "Copy as Markdown puts the summary on this iPhone's clipboard for 10 minutes. Any app you paste into receives it."
    ]
    let categorySummary: String
    let formats = [
        "ZIP: summary.json, summary.md, samples, workouts, routes",
        "summary.md",
        "Markdown text on the clipboard"
    ]
    let contents = "Routes are GPS tracks. The summary names the apps and devices your data came from, for example \"Anna's Apple Watch\"."
    let repeats = "When you turn a category on or off, or after Reset all data."
    let version: String

    init(scope: ShareDayConsentScope) {
        categorySummary = scope.enabledCategoryIds.joined(separator: ", ")
        version = scope.disclosureVersion
    }
}
