import Foundation

struct ShortcutsOutputConsentScope: Codable, Equatable, Sendable, Identifiable {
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
        "shortcuts:\(enabledCategoryIds.joined(separator: ",")):\(disclosureVersion)"
    }
}

struct ShortcutsOutputConsentRecord: Codable, Equatable, Sendable {
    let scope: ShortcutsOutputConsentScope
    let acceptedAt: Date
}

struct ShortcutsOutputDisclosure: Equatable, Sendable {
    static let screenPath = "Settings → Schedule via Shortcuts"
    static let sectionPath = "\(screenPath) → Return data to a shortcut"

    let title = "Return Health data to Shortcuts?"
    let allowLabel = "Allow Shortcuts output"
    let notice = [
        "Get Health Data and Get Health Data ZIP return one day of your selected Health categories to the shortcut that runs them. Pulse Commit sends nothing itself.",
        "The shortcut you build decides where the data goes: a file, a message, a web request, another app. Pulse Commit cannot see where it goes and cannot recall it.",
        "A shortcut someone else gave you can use these actions too. Check what a shortcut does with the result before you run it."
    ]
    let categorySummary: String
    let formats = [
        "summary.json as text",
        "summary.md as text",
        "ZIP: summary.json, summary.md, samples, workouts, routes"
    ]
    let contents = "Routes in the ZIP are GPS tracks. The summary names the apps and devices your data came from, for example \"Anna's Apple Watch\"."
    let repeats = "When you turn a category on or off, or after Reset all data."
    let version: String

    init(scope: ShortcutsOutputConsentScope) {
        categorySummary = scope.enabledCategoryIds.joined(separator: ", ")
        version = scope.disclosureVersion
    }
}
