import Foundation

public struct AgentFilesBuilder: Sendable {
    public struct Output: Equatable, Sendable {
        public let files: [FileEntry]
        public let deletions: [String]
        public let state: AgentFilesState
    }

    public init() {}

    public func build(snapshot: DailySnapshot, state: AgentFilesState) throws -> Output {
        build(records: [try AgentDayRecord(snapshot: snapshot)], state: state)
    }

    public func build(records: [AgentDayRecord], state: AgentFilesState) -> Output {
        var next = state
        var newestRecord: AgentDayRecord?
        for record in records {
            if newestRecord.map({ record.date >= $0.date }) ?? true { newestRecord = record }
            next.indexEntries[record.date] = record.indexEntry
            next.csvRows[record.date] = DailyCSVFile.row(cells: record.cells, header: next.csvHeader)
            next.dayFolders.insert(record.date)
        }
        guard let newest = next.newestDay,
              let first = next.dayFolders.min(),
              let last = next.dayFolders.max(),
              let candidate = newestRecord,
              let generatedAt = records.map(\.generatedAt).max() else {
            return Output(files: [], deletions: [], state: state)
        }

        var files: [FileEntry] = []
        var deletions: [String] = []
        if candidate.date == newest {
            files.append(FileEntry(path: AgentFileName.latest, data: candidate.latest))
            next.latestDate = candidate.date
        } else if let stale = state.latestDate, stale < newest {
            deletions.append(AgentFileName.latest)
            next.latestDate = nil
        }
        files.append(FileEntry(
            path: AgentFileName.index,
            data: AgentIndexFile.serialize(entries: next.indexEntries, schemaVersion: next.indexSchemaVersion, generatedAt: generatedAt)
        ))
        files.append(FileEntry(
            path: AgentFileName.dailyCSV,
            data: DailyCSVFile.serialize(header: next.csvHeader, rows: next.csvRows)
        ))
        if next.ownsReadme {
            let counts = AgentReadme.Counts(
                dayFolders: next.dayFolders.count,
                firstDay: first,
                lastDay: last,
                indexDays: next.indexEntries.count,
                csvDays: next.csvRows.count
            )
            files.append(FileEntry(path: AgentFileName.readme, data: Data(AgentReadme.render(counts).utf8)))
        }
        return Output(files: files, deletions: deletions, state: next)
    }
}
