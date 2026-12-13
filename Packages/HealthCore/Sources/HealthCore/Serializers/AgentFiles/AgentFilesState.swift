import Foundation

public enum AgentFileName {
    public static let latest = "latest.json"
    public static let index = "index.json"
    public static let readme = "README.md"
    public static let dailyCSV = "daily.csv"
}

public struct AgentIndexDay: Codable, Equatable, Sendable {
    public let date: String
    public let partial: Bool
    public let categories: [String]
    public let workouts: Int

    public init(date: String, partial: Bool, categories: [String], workouts: Int) {
        self.date = date
        self.partial = partial
        self.categories = categories
        self.workouts = workouts
    }
}

public struct AgentFilesExisting: Equatable, Sendable {
    public var index: Data?
    public var dailyCSV: Data?
    public var readme: Data?
    public var dayFolders: [String]

    public init(index: Data? = nil, dailyCSV: Data? = nil, readme: Data? = nil, dayFolders: [String] = []) {
        self.index = index
        self.dailyCSV = dailyCSV
        self.readme = readme
        self.dayFolders = dayFolders
    }
}

public struct AgentFilesState: Equatable, Sendable {
    public var days: [String: AgentIndexDay]
    public var csvRows: [String: String]
    public var knownDays: Set<String>
    public var ownsReadme: Bool

    public init(
        days: [String: AgentIndexDay] = [:],
        csvRows: [String: String] = [:],
        knownDays: Set<String> = [],
        ownsReadme: Bool = true
    ) {
        self.days = days
        self.csvRows = csvRows
        self.knownDays = knownDays
        self.ownsReadme = ownsReadme
    }

    public static func load(_ existing: AgentFilesExisting) -> (state: AgentFilesState, notices: [String]) {
        var notices: [String] = []
        var state = AgentFilesState()

        if let data = existing.index {
            if let days = AgentIndexFile.parse(data) {
                state.days = days
            } else {
                notices.append("\(AgentFileName.index) in the repository was not a Pulse Commit index. It was replaced and lists only the days of this run.")
            }
        }
        if let data = existing.dailyCSV {
            if let rows = DailyCSVFile.parse(data) {
                state.csvRows = rows
            } else {
                notices.append("\(AgentFileName.dailyCSV) in the repository did not have the Pulse Commit columns. It was replaced and holds only the days of this run.")
            }
        }
        if let data = existing.readme, !AgentReadme.isOwned(data) {
            state.ownsReadme = false
            notices.append("\(AgentFileName.readme) in the export folder was not written by Pulse Commit. It was left unchanged.")
        }
        state.knownDays = Set(existing.dayFolders.filter(AgentDay.isDayKey))
            .union(state.days.keys)
            .union(state.csvRows.keys)
        return (state, notices)
    }
}

enum AgentDay {
    static func isDayKey(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 10 else { return false }
        for (index, byte) in bytes.enumerated() {
            if index == 4 || index == 7 {
                guard byte == UInt8(ascii: "-") else { return false }
            } else {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return false }
            }
        }
        return true
    }

    static func isPartial(_ snapshot: DailySnapshot) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: snapshot.timezone) ?? .gmt
        let start = calendar.startOfDay(for: snapshot.date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return false }
        return snapshot.generatedAt < end
    }
}
