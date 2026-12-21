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

    public func weekDaysToRead(records: [AgentDayRecord], state: AgentFilesState) -> [String] {
        var rows = state.csvRows
        for record in records {
            rows[record.date] = DailyCSVFile.row(cells: record.cells, header: state.csvHeader)
        }
        return weekPlans(records: records, supplement: [], rows: rows, weeks: state.weeks).flatMap(\.unread).sorted()
    }

    private struct WeekPlan {
        let week: ISOWeek
        var days: [WeeklyDigestFile.Day] = []
        var unread: [String] = []
    }

    private func weekPlans(
        records: [AgentDayRecord],
        supplement: [AgentDayRecord],
        rows: [String: String],
        weeks: [String: WeeklyDigestFile.Existing]
    ) -> [WeekPlan] {
        var known: [String: AgentDayRecord] = [:]
        for record in supplement + records { known[record.date] = record }
        return Set(records.compactMap { ISOWeek(dayKey: $0.date) }).sorted().map { week in
            let existing = weeks[week.name]
            let listed = week.days.filter { rows[$0] != nil }
            var plan = WeekPlan(week: week)
            for day in listed {
                guard let row = rows[day] else { continue }
                if let record = known[day] {
                    plan.days.append(WeeklyDigestFile.Day(date: day, row: row, generatedAt: record.generatedAt, workouts: record.workouts))
                    continue
                }
                let carried = existing?.workouts.filter { $0.date == day } ?? []
                let covered = existing?.days.contains(day) == true && WeeklyDigestFile.workoutsMatch(row: row, workouts: carried)
                let generatedAt = covered && existing?.days.last == day ? existing?.generatedAt : nil
                if !covered || (day == listed.last && generatedAt == nil) { plan.unread.append(day) }
                plan.days.append(WeeklyDigestFile.Day(date: day, row: row, generatedAt: generatedAt, workouts: covered ? carried : []))
            }
            return plan
        }
    }

    public func build(records: [AgentDayRecord], state: AgentFilesState, supplement: [AgentDayRecord] = []) -> Output {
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
        for plan in weekPlans(records: records, supplement: supplement, rows: next.csvRows, weeks: state.weeks) {
            let previous = plan.week.previous?.days.compactMap { next.csvRows[$0] } ?? []
            let digest = WeeklyDigestFile.build(week: plan.week, days: plan.days, previousRows: previous)
            files.append(FileEntry(path: WeeklyDigestFile.jsonPath(plan.week), data: digest.json))
            files.append(FileEntry(path: WeeklyDigestFile.markdownPath(plan.week), data: digest.markdown))
            next.weeks[plan.week.name] = digest.existing
        }
        return Output(files: files, deletions: deletions, state: next)
    }
}
