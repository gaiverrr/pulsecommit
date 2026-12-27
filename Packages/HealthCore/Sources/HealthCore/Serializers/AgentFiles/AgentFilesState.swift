import Foundation

public enum AgentFileName {
    public static let latest = "latest.json"
    public static let index = "index.json"
    public static let readme = "README.md"
    public static let dailyCSV = "daily.csv"

    public static let merged = [latest, index, dailyCSV]

    public static func isReadme(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower == "readme" || lower.hasPrefix("readme.")
    }
}

public struct AgentFilesExisting: Equatable, Sendable {
    public var index: Data?
    public var dailyCSV: Data?
    public var latest: Data?
    public var readme: Data?
    public var hasOtherReadme: Bool
    public var dayFolders: [String]

    public init(
        index: Data? = nil,
        dailyCSV: Data? = nil,
        latest: Data? = nil,
        readme: Data? = nil,
        hasOtherReadme: Bool = false,
        dayFolders: [String] = []
    ) {
        self.index = index
        self.dailyCSV = dailyCSV
        self.latest = latest
        self.readme = readme
        self.hasOtherReadme = hasOtherReadme
        self.dayFolders = dayFolders
    }
}

public struct AgentFilesState: Equatable, Sendable {
    public var indexSchemaVersion: String
    public var indexEntries: [String: String]
    public var csvHeader: String
    public var csvRows: [String: String]
    public var dayFolders: Set<String>
    public var latestDate: String?
    public var ownsReadme: Bool
    public var weeks: [String: WeeklyDigestFile.Existing]

    public init(
        indexSchemaVersion: String = SchemaVersion.current,
        indexEntries: [String: String] = [:],
        csvHeader: String = DailyCSVFile.header,
        csvRows: [String: String] = [:],
        dayFolders: Set<String> = [],
        latestDate: String? = nil,
        ownsReadme: Bool = true,
        weeks: [String: WeeklyDigestFile.Existing] = [:]
    ) {
        self.weeks = weeks
        self.indexSchemaVersion = indexSchemaVersion
        self.indexEntries = indexEntries
        self.csvHeader = csvHeader
        self.csvRows = csvRows
        self.dayFolders = dayFolders
        self.latestDate = latestDate
        self.ownsReadme = ownsReadme
    }

    public var newestDay: String? {
        dayFolders.union(indexEntries.keys).union(csvRows.keys).max()
    }

    public static func load(_ existing: AgentFilesExisting) throws -> (state: AgentFilesState, notices: [String]) {
        var notices: [String] = []
        var state = AgentFilesState()

        if let data = existing.index {
            let parsed = try AgentIndexFile.parse(data)
            state.indexSchemaVersion = parsed.schemaVersion
            state.indexEntries = parsed.entries
            if parsed.dropped > 0 {
                notices.append(Self.droppedNotice(file: AgentFileName.index, count: parsed.dropped, unit: "day entry", plural: "day entries"))
            }
        }
        if let data = existing.dailyCSV {
            let parsed = try DailyCSVFile.parse(data)
            state.csvHeader = parsed.header
            state.csvRows = parsed.rows
            if parsed.dropped > 0 {
                notices.append(Self.droppedNotice(file: AgentFileName.dailyCSV, count: parsed.dropped, unit: "row", plural: "rows"))
            }
        }
        if let data = existing.latest {
            state.latestDate = try AgentLatestFile.date(in: data)
        }
        if existing.hasOtherReadme {
            state.ownsReadme = false
        } else if let data = existing.readme, !AgentReadme.isOwned(data) {
            state.ownsReadme = false
        }
        state.dayFolders = Set(existing.dayFolders.filter(AgentDay.isDayKey))
        return (state, notices)
    }

    public mutating func loadWeek(_ week: ISOWeek, json: Data?, markdown: Data?) throws {
        if let json {
            weeks[week.name] = try WeeklyDigestFile.parse(json, week: week)
        }
        if let markdown, !WeeklyDigestFile.isOwnedMarkdown(markdown) {
            throw AgentFilesError.foreignFile(name: WeeklyDigestFile.markdownPath(week))
        }
    }

    private static func droppedNotice(file: String, count: Int, unit: String, plural: String) -> String {
        "\(file): \(count) \(count == 1 ? unit : plural) with a missing, invalid or repeated date \(count == 1 ? "was" : "were") left out. The other days were kept. The file as it was is in the repository history."
    }
}

enum AgentSchemaVersion {
    static func parts(_ value: String) -> (major: Int, minor: Int)? {
        let pieces = value.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 2, let major = Int(pieces[0]), let minor = Int(pieces[1]), major >= 0, minor >= 0 else { return nil }
        return (major, minor)
    }

    static func check(_ value: Any?, file: String) throws -> String {
        guard let text = value as? String, let found = parts(text), let ours = parts(SchemaVersion.current) else {
            throw AgentFilesError.foreignFile(name: file)
        }
        guard found.major == ours.major else {
            throw AgentFilesError.unsupportedVersion(name: file, version: text)
        }
        return found.minor > ours.minor ? text : SchemaVersion.current
    }
}

enum AgentLatestFile {
    static func assemble(date: String, generatedAt: String, partial: Bool, summaryText: String) -> Data {
        var lines = summaryText.components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        let summary = lines.enumerated().map { $0.offset == 0 ? $0.element : "  " + $0.element }.joined(separator: "\n")
        let text = """
        {
          "date" : "\(date)",
          "generated_at" : "\(generatedAt)",
          "partial" : \(partial),
          "path" : "\(date)/summary.json",
          "schema_version" : "\(SchemaVersion.current)",
          "summary" : \(summary)
        }
        """
        return Data(text.utf8)
    }

    static func date(in data: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentFilesError.foreignFile(name: AgentFileName.latest)
        }
        _ = try AgentSchemaVersion.check(object["schema_version"], file: AgentFileName.latest)
        guard let date = object["date"] as? String, AgentDay.isDayKey(date) else {
            throw AgentFilesError.foreignFile(name: AgentFileName.latest)
        }
        return date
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
        guard let year = Int(value.prefix(4)), let month = Int(value.dropFirst(5).prefix(2)), let day = Int(value.suffix(2)) else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate
    }

    static func isPartial(date: Date, timezone: String, generatedAt: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .gmt
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return false }
        return generatedAt < end
    }

    static func isPartial(_ snapshot: DailySnapshot) -> Bool {
        isPartial(date: snapshot.date, timezone: snapshot.timezone, generatedAt: snapshot.generatedAt)
    }

    static func isPartial(dayKey: String, timezone: String, generatedAt: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timezone) ?? .gmt
        let components = DateComponents(
            calendar: calendar,
            year: Int(dayKey.prefix(4)),
            month: Int(dayKey.dropFirst(5).prefix(2)),
            day: Int(dayKey.suffix(2))
        )
        guard let start = components.date else { return false }
        return isPartial(date: start, timezone: timezone, generatedAt: generatedAt)
    }
}

/// Remembers, across runs, the days a multi-day run committed before the
/// agent files were uploaded. Dates only: the rows are rebuilt from the
/// committed `summary.json` of each day.
public protocol AgentFilesPendingStore: Sendable {
    func pendingDays() async -> [String]
    func setPendingDays(_ days: [String]) async
}
