import Foundation
import HealthCore

final class AgentFilesPendingDefaults: AgentFilesPendingStore, @unchecked Sendable {
    static let keyPrefix = "pulse_commit.github.agent_files_pending."

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults, owner: String, repo: String, branch: String, subdir: String) {
        self.defaults = defaults
        self.key = Self.keyPrefix + [owner, repo, branch, subdir].joined(separator: "\n")
    }

    func pendingDays() async -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    func setPendingDays(_ days: [String]) async {
        if days.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(days, forKey: key)
        }
    }

    static func clearAll(in defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
