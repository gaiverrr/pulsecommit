import Foundation

enum AgentIndexFile {
    struct Parsed {
        var schemaVersion: String
        var entries: [String: String]
        var dropped: Int
    }

    static func parse(_ data: Data) throws -> Parsed {
        guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = document["days"] as? [Any] else {
            throw AgentFilesError.foreignFile(name: AgentFileName.index)
        }
        let version = try AgentSchemaVersion.check(document["schema_version"], file: AgentFileName.index)
        var parsed = Parsed(schemaVersion: version, entries: [:], dropped: 0)
        for element in days {
            guard let entry = element as? [String: Any],
                  let date = entry["date"] as? String,
                  AgentDay.isDayKey(date),
                  parsed.entries[date] == nil,
                  let text = try? line(entry) else {
                parsed.dropped += 1
                continue
            }
            parsed.entries[date] = text
        }
        if !days.isEmpty, parsed.entries.isEmpty {
            throw AgentFilesError.foreignFile(name: AgentFileName.index)
        }
        return parsed
    }

    static func line(_ entry: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    static func serialize(entries: [String: String], schemaVersion: String, generatedAt: String) -> Data {
        let lines = entries.keys.sorted().compactMap { entries[$0] }.map { "    " + $0 }
        var text = "{\n"
        text += "  \"schema_version\": \"\(schemaVersion)\",\n"
        text += "  \"generated_at\": \"\(generatedAt)\",\n"
        text += lines.isEmpty ? "  \"days\": []\n" : "  \"days\": [\n" + lines.joined(separator: ",\n") + "\n  ]\n"
        text += "}\n"
        return Data(text.utf8)
    }
}
