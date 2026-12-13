import Foundation

public enum DailyCSVFile {
    public struct Column: Sendable {
        public let name: String
        public let source: String
        public let unit: String
        let value: @Sendable (DailySnapshot) -> String
    }

    public static let columns: [Column] = [
        Column(name: "date", source: "date", unit: "local day, YYYY-MM-DD") { snapshot in
            SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone)
        },
        Column(name: "partial", source: "generated_at before the end of the local day", unit: "true or false") { snapshot in
            AgentDay.isPartial(snapshot) ? "true" : "false"
        },
        metric("steps_count", "steps", "total", unit: "count"),
        metric("active_energy_kcal", "active_energy", "total", unit: "kcal"),
        metric("resting_energy_kcal", "basal_energy", "total", unit: "kcal"),
        metric("distance_km", "distance_walking_running", "total", unit: "km"),
        metric("exercise_min", "activity_rings", "exercise_minutes", unit: "min"),
        metric("stand_hours", "activity_rings", "stand_hours", unit: "h"),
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
        Column(name: "workouts_min", source: "sum of workouts[].duration_minutes", unit: "min") { snapshot in
            guard !snapshot.workouts.isEmpty else { return "" }
            return String(snapshot.workouts.reduce(0) { $0 + $1.durationMinutes })
        }
    ]

    public static let header = columns.map(\.name).joined(separator: ",")

    static let lineBreak = "\r\n"

    public static func row(for snapshot: DailySnapshot) -> String {
        columns.map { $0.value(snapshot) }.joined(separator: ",")
    }

    static func parse(_ data: Data) -> [String: String]? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last == "" { lines.removeLast() }
        guard lines.first == header else { return nil }
        var rows: [String: String] = [:]
        for line in lines.dropFirst() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == columns.count,
                  !line.contains("\""), !line.contains("\r"),
                  let date = fields.first.map(String.init),
                  AgentDay.isDayKey(date),
                  rows[date] == nil else { return nil }
            rows[date] = line
        }
        return rows
    }

    static func serialize(rows: [String: String]) -> Data {
        var text = header + lineBreak
        for key in rows.keys.sorted() {
            guard let row = rows[key] else { continue }
            text += row + lineBreak
        }
        return Data(text.utf8)
    }

    private static func metric(_ name: String, _ category: String, _ key: String, unit: String) -> Column {
        Column(name: name, source: "metrics.\(category).\(key)", unit: unit) { snapshot in
            guard let value = snapshot.summaries[category]?.metrics[key] else { return "" }
            return cell(value)
        }
    }

    static func cell(_ value: MetricValue) -> String {
        switch value {
        case .int(let int):
            return String(int)
        case .double(let double):
            guard double.isFinite else { return "" }
            if double == double.rounded(), abs(double) < 1e15 { return String(Int(double)) }
            let text = "\(double)"
            guard text.contains("e") else { return text }
            return fixedPoint(double)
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
