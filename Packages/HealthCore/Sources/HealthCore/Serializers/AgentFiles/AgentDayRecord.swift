import Foundation

public struct AgentDayRecord: Equatable, Sendable {
    public let date: String
    public let generatedAt: String
    public let indexEntry: String
    public let cells: [String]
    public let latest: Data
    public let workouts: [WeeklyDigestFile.Workout]

    private struct Summary: Decodable {
        struct Workout: Decodable {
            let type: String?
            let durationMinutes: Int?
            let distanceKm: Double?

            enum CodingKeys: String, CodingKey {
                case type
                case durationMinutes = "duration_minutes"
                case distanceKm = "distance_km"
            }
        }

        let date: String
        let timezone: String
        let generatedAt: String
        let metrics: [String: [String: MetricValue]]?
        let workouts: [Workout]?

        enum CodingKeys: String, CodingKey {
            case date, timezone, metrics, workouts
            case generatedAt = "generated_at"
        }
    }

    public struct InvalidSummary: LocalizedError, Equatable, Sendable {
        public var errorDescription: String? {
            "Agent files: this day's summary.json could not be read back. This day was not committed. Turn Agent files off to export without them."
        }
    }

    public init(snapshot: DailySnapshot, summaryJSON: SummaryJSONSerializer = SummaryJSONSerializer()) throws {
        try self.init(summaryJSON: try summaryJSON.serialize(snapshot))
    }

    public init(summaryJSON data: Data) throws {
        guard let summary = try? JSONDecoder().decode(Summary.self, from: data),
              AgentDay.isDayKey(summary.date),
              let generated = SummaryJSONSerializer.iso8601.date(from: summary.generatedAt),
              let text = String(data: data, encoding: .utf8) else {
            throw InvalidSummary()
        }
        let metrics = summary.metrics ?? [:]
        let workouts = summary.workouts ?? []
        let partial = AgentDay.isPartial(dayKey: summary.date, timezone: summary.timezone, generatedAt: generated)

        date = summary.date
        generatedAt = summary.generatedAt
        indexEntry = try AgentIndexFile.line([
            "categories": metrics.keys.sorted(),
            "date": summary.date,
            "partial": partial,
            "timezone": summary.timezone,
            "workouts": workouts.count
        ])
        cells = DailyCSVFile.columns.map { column in
            switch column.value {
            case .date:
                return summary.date
            case .partial:
                return partial ? "true" : "false"
            case .metric(let category, let key):
                return metrics[category]?[key].map(DailyCSVFile.cell) ?? ""
            case .workoutMinutes:
                guard !workouts.isEmpty else { return "" }
                return String(workouts.reduce(0) { $0 + ($1.durationMinutes ?? 0) })
            }
        }
        self.workouts = workouts.map {
            WeeklyDigestFile.Workout(
                date: summary.date,
                type: $0.type ?? "unknown",
                durationMinutes: $0.durationMinutes,
                distanceKm: $0.distanceKm
            )
        }
        latest = AgentLatestFile.assemble(
            date: summary.date,
            generatedAt: summary.generatedAt,
            partial: partial,
            summaryText: text
        )
    }
}
