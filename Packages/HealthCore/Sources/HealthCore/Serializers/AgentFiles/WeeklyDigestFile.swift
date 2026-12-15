import Foundation

public enum WeeklyDigestFile {
    public static let folder = "weekly"
    public static let marker = "<!-- pulsecommit:weekly -->"
    public static let markdownWorkoutLimit = 8

    public struct Workout: Equatable, Sendable {
        public let date: String
        public let type: String
        public let durationMinutes: Int?
        public let distanceKm: Double?

        public init(date: String, type: String, durationMinutes: Int?, distanceKm: Double?) {
            self.date = date
            self.type = type
            self.durationMinutes = durationMinutes
            self.distanceKm = distanceKm
        }
    }

    public struct Existing: Equatable, Sendable {
        public var days: [String]
        public var generatedAt: String?
        public var workouts: [Workout]
    }

    struct Day {
        let date: String
        let row: String
        let generatedAt: String?
        let workouts: [Workout]
    }

    struct Output {
        let json: Data
        let markdown: Data
        let existing: Existing
    }

    public static func jsonPath(_ week: ISOWeek) -> String { "\(folder)/\(week.name).json" }
    public static func markdownPath(_ week: ISOWeek) -> String { "\(folder)/\(week.name).md" }

    static let metricColumns: [(index: Int, column: DailyCSVFile.Column)] = DailyCSVFile.columns.enumerated().compactMap { index, column in
        guard case .metric(let category, _) = column.value, category != "workouts" else { return nil }
        return (index, column)
    }

    private static let partialIndex = DailyCSVFile.columns.firstIndex { $0.name == "partial" } ?? 1
    private static let workoutMinutesIndex = DailyCSVFile.columns.firstIndex { $0.name == "workouts_min" } ?? 21

    static func parse(_ data: Data, week: ISOWeek) throws -> Existing {
        let path = jsonPath(week)
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AgentFilesError.foreignFile(name: path)
        }
        _ = try AgentSchemaVersion.check(object["schema_version"], file: path)
        guard object["week"] as? String == week.name else {
            throw AgentFilesError.foreignFile(name: path)
        }
        let inWeek = Set(week.days)
        let days = (object["days"] as? [Any] ?? []).compactMap { $0 as? String }.filter(inWeek.contains)
        let generatedAt = (object["generated_at"] as? String).flatMap {
            SummaryJSONSerializer.iso8601.date(from: $0) == nil ? nil : $0
        }
        let listed = object["workouts"] as? [Any] ?? []
        let workouts = listed.compactMap { element -> Workout? in
            guard let entry = element as? [String: Any],
                  let date = entry["date"] as? String, inWeek.contains(date),
                  let type = entry["type"] as? String else { return nil }
            return Workout(
                date: date,
                type: type,
                durationMinutes: entry["duration_minutes"] as? Int,
                distanceKm: entry["distance_km"] as? Double
            )
        }
        guard workouts.count == listed.count else {
            return Existing(days: [], generatedAt: nil, workouts: [])
        }
        return Existing(days: Array(Set(days)).sorted(), generatedAt: generatedAt, workouts: workouts)
    }

    static func isOwnedMarkdown(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return false }
        return text.hasPrefix(marker)
    }

    static func fields(_ row: String) -> [Substring] {
        row.split(separator: ",", omittingEmptySubsequences: false)
    }

    static func isPartial(row: String) -> Bool {
        let cells = fields(row)
        return partialIndex < cells.count && cells[partialIndex] == "true"
    }

    static func workoutsMatch(row: String, workouts: [Workout]) -> Bool {
        let cells = fields(row)
        let cell = workoutMinutesIndex < cells.count ? String(cells[workoutMinutesIndex]) : ""
        if workouts.isEmpty { return cell.isEmpty }
        return cell == String(workouts.reduce(0) { $0 + ($1.durationMinutes ?? 0) })
    }

    private static func number(_ cells: [Substring], _ index: Int) -> Double? {
        guard index < cells.count else { return nil }
        let text = cells[index]
        let plain = text.utf8.allSatisfy { ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") }
        guard !text.isEmpty, plain, let value = Double(text), value.isFinite else { return nil }
        return value
    }

    private static func values(_ rows: [String], _ index: Int) -> [Double] {
        rows.compactMap { $0.contains("\"") ? nil : number(fields($0), index) }
    }

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func rounded(_ value: Double) -> Double {
        (value * 100).rounded() / 100
    }

    private static func text(_ value: Double) -> String {
        DailyCSVFile.cell(.double(rounded(value)))
    }

    private static func change(_ mean: Double, _ previous: Double) -> Double {
        rounded(rounded(mean) - rounded(previous))
    }

    private static func exact(_ value: Double) -> String {
        DailyCSVFile.cell(.double(value))
    }

    private static func quoted(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
            return "\"\""
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func list(_ values: [String]) -> String {
        "[" + values.map(quoted).joined(separator: ", ") + "]"
    }

    private struct Stat {
        let name: String
        let unit: String
        let days: Int
        let mean: Double
        let min: Double
        let max: Double
        let previous: (days: Int, mean: Double)?
    }

    private struct Total {
        let type: String
        var count = 0
        var minutes = 0
        var distance: Double?
    }

    static func build(week: ISOWeek, days: [Day], previousRows: [String]) -> Output {
        let days = days.sorted { $0.date < $1.date }
        let weekDays = week.days
        let listed = days.map(\.date)
        let missing = weekDays.filter { !listed.contains($0) }
        let partialDays = days.filter { isPartial(row: $0.row) }.map(\.date)
        let partial = !missing.isEmpty || !partialDays.isEmpty
        let generatedAt = days.last?.generatedAt ?? days.compactMap(\.generatedAt).max()
        let previousName = previousRows.isEmpty ? nil : week.previous?.name

        let rows = days.map(\.row)
        let stats: [Stat] = metricColumns.compactMap { index, column in
            let current = values(rows, index)
            guard let low = current.min(), let high = current.max() else { return nil }
            let before = values(previousRows, index)
            return Stat(
                name: column.name,
                unit: column.unit,
                days: current.count,
                mean: mean(current),
                min: low,
                max: high,
                previous: before.isEmpty ? nil : (before.count, mean(before))
            )
        }

        let workouts = days.flatMap(\.workouts)
        var totals: [String: Total] = [:]
        for workout in workouts {
            var total = totals[workout.type] ?? Total(type: workout.type)
            total.count += 1
            total.minutes += workout.durationMinutes ?? 0
            if let distance = workout.distanceKm, distance.isFinite { total.distance = (total.distance ?? 0) + distance }
            totals[workout.type] = total
        }
        let sortedTotals = totals.values.sorted { $0.type < $1.type }

        var json = "{\n"
        json += "  \"schema_version\": \"\(SchemaVersion.current)\",\n"
        json += "  \"week\": \"\(week.name)\",\n"
        json += "  \"start_date\": \"\(weekDays.first ?? "")\",\n"
        json += "  \"end_date\": \"\(weekDays.last ?? "")\",\n"
        if let generatedAt { json += "  \"generated_at\": \(quoted(generatedAt)),\n" }
        json += "  \"partial\": \(partial),\n"
        json += "  \"days\": \(list(listed)),\n"
        json += "  \"missing_days\": \(list(missing)),\n"
        json += "  \"partial_days\": \(list(partialDays)),\n"
        if let previousName { json += "  \"previous_week\": \"\(previousName)\",\n" }
        let metricLines = stats.map { stat -> String in
            var line = "    \(quoted(stat.name)): {\"unit\": \(quoted(stat.unit)), \"value_days\": \(stat.days), \"mean\": \(text(stat.mean)), \"min\": \(exact(stat.min)), \"max\": \(exact(stat.max))"
            if let previous = stat.previous {
                line += ", \"previous_value_days\": \(previous.days), \"previous_mean\": \(text(previous.mean)), \"change\": \(text(change(stat.mean, previous.mean)))"
            }
            return line + "}"
        }
        json += block("metrics", metricLines, open: "{", close: "}") + ",\n"
        let workoutLines = workouts.map { workout -> String in
            var line = "    {\"date\": \"\(workout.date)\", \"type\": \(quoted(workout.type))"
            if let minutes = workout.durationMinutes { line += ", \"duration_minutes\": \(minutes)" }
            if let distance = workout.distanceKm, distance.isFinite { line += ", \"distance_km\": \(exact(distance))" }
            return line + "}"
        }
        json += block("workouts", workoutLines, open: "[", close: "]") + ",\n"
        let totalLines = sortedTotals.map { total -> String in
            var line = "    {\"type\": \(quoted(total.type)), \"count\": \(total.count), \"duration_minutes\": \(total.minutes)"
            if let distance = total.distance { line += ", \"distance_km\": \(text(distance))" }
            return line + "}"
        }
        json += block("workout_totals", totalLines, open: "[", close: "]") + "\n"
        json += "}\n"

        var lines = [
            marker,
            "# Week \(week.name): \(weekDays.first ?? "") to \(weekDays.last ?? "")",
            ""
        ]
        var status = "Days with data: \(listed.count) of 7."
        if !missing.isEmpty { status += " Missing: \(missing.joined(separator: ", "))." }
        if !partialDays.isEmpty { status += " Not final, in the means as exported: \(partialDays.joined(separator: ", "))." }
        if !partial { status += " Complete week." }
        if let previousName {
            let count = previousRows.count == 1 ? "1 day" : "\(previousRows.count) days"
            status += " Change: mean minus the \(previousName) mean (\(count) listed there)."
        }
        lines.append(status)
        if !stats.isEmpty {
            if previousName == nil {
                lines += ["", "| Metric | Mean | Min | Max | Days |", "|---|---|---|---|---|"]
            } else {
                lines += ["", "| Metric | Mean | Min | Max | Days | Change |", "|---|---|---|---|---|---|"]
            }
            lines += stats.map { stat in
                var line = "| \(stat.name) | \(text(stat.mean)) | \(exact(stat.min)) | \(exact(stat.max)) | \(stat.days) |"
                if previousName != nil {
                    line += " \(stat.previous.map { signed(change(stat.mean, $0.mean)) } ?? "") |"
                }
                return line
            }
        }
        lines.append("")
        if workouts.isEmpty {
            lines.append("Workouts: none listed.")
        } else {
            let summary = sortedTotals.map { total in
                var part = "\(total.type) \(total.count), \(total.minutes) min"
                if let distance = total.distance { part += ", \(text(distance)) km" }
                return part
            }
            lines.append("Workouts: \(workouts.count) (\(summary.joined(separator: "; "))).")
            lines.append("")
            lines += workouts.prefix(markdownWorkoutLimit).map { workout in
                var line = "- \(workout.date) \(workout.type)"
                if let minutes = workout.durationMinutes { line += " \(minutes) min" }
                if let distance = workout.distanceKm, distance.isFinite { line += " \(exact(distance)) km" }
                return line
            }
            if workouts.count > markdownWorkoutLimit {
                lines.append("- \(workouts.count - markdownWorkoutLimit) more in \(week.name).json")
            }
        }
        lines.append("")

        return Output(
            json: Data(json.utf8),
            markdown: Data(lines.joined(separator: "\n").utf8),
            existing: Existing(days: listed, generatedAt: generatedAt, workouts: workouts)
        )
    }

    private static func signed(_ value: Double) -> String {
        let shown = text(value)
        return shown.hasPrefix("-") || shown == "0" ? shown : "+" + shown
    }

    private static func block(_ key: String, _ lines: [String], open: String, close: String) -> String {
        lines.isEmpty
            ? "  \"\(key)\": \(open)\(close)"
            : "  \"\(key)\": \(open)\n" + lines.joined(separator: ",\n") + "\n  \(close)"
    }
}
