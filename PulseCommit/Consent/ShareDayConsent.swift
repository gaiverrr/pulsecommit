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

    let title = "Hand this day to another app?"
    let notice = [
        "The system share sheet hands the Health categories you selected to the app or person you pick.",
        "Pulse Commit cannot recall them after that. Whoever receives the file or text can read, keep and pass it on.",
        "Copy as Markdown puts the summary on this iPhone's clipboard for 10 minutes. Any app you paste into receives it."
    ]
    let categorySummary: String
    let formats = "A ZIP archive with summary.json, summary.md, raw samples/*.json, workout files and route files; summary.md alone; or the summary as Markdown text."
    let repeats = "Shown once. Pulse Commit asks again when you turn a category on or off, or after Reset all data."
    let version: String

    init(scope: ShareDayConsentScope) {
        categorySummary = scope.enabledCategoryIds.joined(separator: ", ")
        version = scope.disclosureVersion
    }
}
