import Foundation

public struct AgentFilesBuilder: Sendable {
    public struct Output: Equatable, Sendable {
        public let files: [FileEntry]
        public let state: AgentFilesState
    }

    private let summaryJSON: SummaryJSONSerializer

    public init(summaryJSON: SummaryJSONSerializer = SummaryJSONSerializer()) {
        self.summaryJSON = summaryJSON
    }

    public func build(snapshot: DailySnapshot, state: AgentFilesState) throws -> Output {
        let dayKey = SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone)
        var next = state
        next.days[dayKey] = AgentIndexDay(
            date: dayKey,
            partial: AgentDay.isPartial(snapshot),
            categories: snapshot.summaries.keys.sorted(),
            workouts: snapshot.workouts.count
        )
        next.csvRows[dayKey] = DailyCSVFile.row(for: snapshot)
        let newestBefore = state.knownDays.max()
        next.knownDays.insert(dayKey)

        var files: [FileEntry] = []
        if newestBefore.map({ dayKey >= $0 }) ?? true {
            files.append(FileEntry(
                path: AgentFileName.latest,
                data: try summaryJSON.serializeLatest(snapshot, path: "\(dayKey)/summary.json")
            ))
        }
        files.append(FileEntry(
            path: AgentFileName.index,
            data: try AgentIndexFile.serialize(days: next.days, generatedAt: snapshot.generatedAt)
        ))
        files.append(FileEntry(path: AgentFileName.dailyCSV, data: DailyCSVFile.serialize(rows: next.csvRows)))
        if next.ownsReadme, let first = next.knownDays.min(), let last = next.knownDays.max() {
            files.append(FileEntry(
                path: AgentFileName.readme,
                data: Data(AgentReadme.render(firstDay: first, lastDay: last).utf8)
            ))
        }
        return Output(files: files, state: next)
    }
}
