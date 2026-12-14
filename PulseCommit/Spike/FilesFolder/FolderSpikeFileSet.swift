#if SPIKE_FILES_FOLDER
import Foundation

struct FolderSpikeFile: Equatable, Sendable {
    var relativePath: String
    var data: Data
}

enum FolderSpikeFileSet {
    static let rootFolderName = "pulse-commit-spike"
    static let noteMarker = "pulse_commit_spike: true"
    static let noteHeadLength = 4096

    private static let treeLayout: [(path: String, bytes: Int)] = [
        ("samples/steps.json", 2_048),
        ("samples/heart_rate.json", 262_144),
        ("samples/hrv.json", 1_024),
        ("samples/resting_heart_rate.json", 512),
        ("samples/sleep.json", 8_192),
        ("samples/active_energy.json", 4_096),
        ("samples/distance_walking_running.json", 2_048),
        ("samples/respiratory_rate.json", 1_024),
        ("samples/vo2_max.json", 512),
        ("workouts/workout-01.json", 16_384),
        ("workouts/workout-02.json", 16_384),
        ("routes/route-01.gpx", 65_536),
        ("summary.md", 1_024),
        ("summary.json", 4_096),
    ]

    static func tree(day: String, runID: String) -> [FolderSpikeFile] {
        treeLayout.map { item in
            FolderSpikeFile(
                relativePath: "\(day)/\(item.path)",
                data: payload(path: item.path, day: day, runID: runID, bytes: item.bytes)
            )
        }
    }

    static func note(day: String, runID: String) -> FolderSpikeFile {
        let text = """
        ---
        \(noteMarker)
        synthetic: true
        date: \(day)
        spike_run: \(runID)
        ---

        Synthetic note written by the Pulse Commit folder spike. It holds no Health data.

        """
        return FolderSpikeFile(relativePath: "notes/\(day).md", data: Data(text.utf8))
    }

    static func isSpikeNote(_ head: Data) -> Bool {
        let text = String(decoding: head.prefix(noteHeadLength), as: UTF8.self)
        guard text.hasPrefix("---\n") else { return false }
        let body = text.dropFirst(4)
        guard let end = body.range(of: "\n---") else { return false }
        return body[..<end.lowerBound].split(separator: "\n").contains { $0 == Substring(noteMarker) }
    }

    static func days(count: Int, endingAt date: Date, calendar: Calendar) -> [String] {
        (0..<max(count, 1)).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: date) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let year = parts.year, let month = parts.month, let dayOfMonth = parts.day else { return nil }
            return "\(year)-\(pad(month))-\(pad(dayOfMonth))"
        }
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    private static func payload(path: String, day: String, runID: String, bytes: Int) -> Data {
        let header: String
        if path.hasSuffix(".json") {
            header = "{\"schema_version\":\"1.0\",\"synthetic\":true,\"day\":\"\(day)\",\"spike_run\":\"\(runID)\",\"filler\":\""
        } else {
            header = "synthetic spike file, day \(day), run \(runID)\n"
        }
        let footer = path.hasSuffix(".json") ? "\"}\n" : "\n"
        var data = Data(header.utf8)
        let fillerCount = max(bytes - data.count - footer.utf8.count, 0)
        data.append(Data(repeating: 0x78, count: fillerCount))
        data.append(Data(footer.utf8))
        return data
    }
}
#endif
