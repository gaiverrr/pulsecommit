import Foundation

enum AgentIndexFile {
    private struct Document: Decodable {
        let schemaVersion: String
        let days: [AgentIndexDay]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case days
        }
    }

    static func parse(_ data: Data) -> [String: AgentIndexDay]? {
        guard let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schemaVersion.hasPrefix("1.") else { return nil }
        var days: [String: AgentIndexDay] = [:]
        for day in document.days {
            guard AgentDay.isDayKey(day.date), day.workouts >= 0, days[day.date] == nil else { return nil }
            days[day.date] = day
        }
        return days
    }

    static func serialize(days: [String: AgentIndexDay], generatedAt: Date) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var lines: [String] = []
        for key in days.keys.sorted() {
            guard let day = days[key] else { continue }
            lines.append("    " + String(decoding: try encoder.encode(day), as: UTF8.self))
        }
        let stamp = SummaryJSONSerializer.iso8601.string(from: generatedAt)
        var text = "{\n"
        text += "  \"schema_version\": \"\(SchemaVersion.current)\",\n"
        text += "  \"generated_at\": \"\(stamp)\",\n"
        text += lines.isEmpty ? "  \"days\": []\n" : "  \"days\": [\n" + lines.joined(separator: ",\n") + "\n  ]\n"
        text += "}\n"
        return Data(text.utf8)
    }
}
