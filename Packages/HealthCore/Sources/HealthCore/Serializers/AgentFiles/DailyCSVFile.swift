import Foundation

public enum DailyCSVFile {
    public struct Column: Sendable {
        enum Value: Sendable {
            case date
            case partial
            case metric(category: String, key: String)
            case workoutMinutes
        }

        public let name: String
        public let unit: String
        let value: Value

        public var source: String {
            switch value {
            case .date: return "`date`"
            case .partial: return "`generated_at` before the end of the local day"
            case .metric(let category, let key): return "`metrics.\(category).\(key)`"
            case .workoutMinutes: return "sum of `workouts[].duration_minutes`"
            }
        }
    }

    public static let columns: [Column] = [
        Column(name: "date", unit: "local day, YYYY-MM-DD", value: .date),
        Column(name: "partial", unit: "true or false", value: .partial),
        metric("steps_count", "steps", "total", unit: "count"),
        metric("active_energy_kcal", "active_energy", "total", unit: "kcal"),
        metric("resting_energy_kcal", "basal_energy", "total", unit: "kcal"),
        metric("energy_intake_kcal", "nutrition", "energy_kcal", unit: "kcal"),
        metric("walk_run_distance_km", "distance_walking_running", "total", unit: "km"),
        metric("exercise_min", "activity_rings", "exercise_minutes", unit: "min"),
        metric("stand_time_h", "activity_rings", "stand_hours", unit: "h"),
        metric("daylight_min", "time_in_daylight", "total", unit: "min"),
        metric("sleep_min", "sleep", "duration_minutes", unit: "min"),
        metric("sleep_deep_min", "sleep", "stage_deep", unit: "min"),
        metric("sleep_core_min", "sleep", "stage_core", unit: "min"),
        metric("sleep_rem_min", "sleep", "stage_rem", unit: "min"),
        metric("sleep_awake_min", "sleep", "stage_awake", unit: "min"),
        metric("resting_hr_bpm", "resting_heart_rate", "value", unit: "bpm"),
        metric("hrv_sdnn_ms", "hrv_sdnn", "avg", unit: "ms"),
        metric("respiratory_rate_breaths_per_min", "respiratory_rate", "sleep_avg", unit: "breaths/min"),
        metric("weight_kg", "body_mass", "value", unit: "kg"),
        metric("vo2_max_ml_per_kg_min", "vo2_max", "value", unit: "ml/kg·min"),
        metric("workouts_count", "workouts", "count", unit: "workouts"),
        Column(name: "workouts_min", unit: "min", value: .workoutMinutes)
    ]

    public static let header = columns.map(\.name).joined(separator: ",")

    static let lineBreak = "\r\n"

    struct Parsed {
        var header: String
        var rows: [String: String]
        var dropped: Int
    }

    static func parse(_ data: Data) throws -> Parsed {
        guard var text = String(data: data, encoding: .utf8) else {
            throw AgentFilesError.foreignFile(name: AgentFileName.dailyCSV)
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard let first = lines.first, first == header || first.hasPrefix(header + ",") else {
            throw AgentFilesError.foreignFile(name: AgentFileName.dailyCSV)
        }
        var parsed = Parsed(header: first, rows: [:], dropped: 0)
        var dataRows = 0
        for line in lines.dropFirst() where !line.isEmpty {
            dataRows += 1
            let date = String(line.prefix { $0 != "," })
            guard AgentDay.isDayKey(date), parsed.rows[date] == nil, !line.contains("\r") else {
                parsed.dropped += 1
                continue
            }
            parsed.rows[date] = line
        }
        if dataRows > 0, parsed.rows.isEmpty {
            throw AgentFilesError.foreignFile(name: AgentFileName.dailyCSV)
        }
        return parsed
    }

    static func row(cells: [String], header: String) -> String {
        let width = header.split(separator: ",", omittingEmptySubsequences: false).count
        let padding = Array(repeating: "", count: max(0, width - cells.count))
        return (cells + padding).joined(separator: ",")
    }

    static func serialize(header: String, rows: [String: String]) -> Data {
        var text = header + lineBreak
        for key in rows.keys.sorted() {
            guard let row = rows[key] else { continue }
            text += row + lineBreak
        }
        return Data(text.utf8)
    }

    private static func metric(_ name: String, _ category: String, _ key: String, unit: String) -> Column {
        Column(name: name, unit: unit, value: .metric(category: category, key: key))
    }

    static func cell(_ value: MetricValue) -> String {
        switch value {
        case .int(let int):
            return String(int)
        case .double(let double):
            guard double.isFinite else { return "" }
            if double == double.rounded(), abs(double) < 1e15 { return String(Int(double)) }
            let text = "\(double)"
            guard text.contains("e") else { return text.hasSuffix(".0") ? String(text.dropLast(2)) : text }
            let fixed = fixedPoint(double)
            return fixed == "-0" ? "0" : fixed
        case .string:
            return ""
        }
    }

    private static func fixedPoint(_ value: Double) -> String {
        var text = String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
