#if SPIKE_FILES_FOLDER
import Foundation

struct FolderSpikeErrorInfo: Codable, Equatable, Sendable {
    var domain: String
    var code: Int
    var underlying: String?

    init(domain: String, code: Int, underlying: String? = nil) {
        self.domain = domain
        self.code = code
        self.underlying = underlying
    }

    init(_ error: Error) {
        let nsError = error as NSError
        domain = nsError.domain
        code = nsError.code
        var chain: [String] = []
        var current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        while let next = current, chain.count < 3 {
            chain.append("\(next.domain) \(next.code)")
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        underlying = chain.isEmpty ? nil : chain.joined(separator: " <- ")
    }
}

struct FolderSpikeLogEntry: Codable, Equatable, Sendable {
    enum Outcome: String, Codable, Sendable {
        case ok, fail, info
    }

    var timestamp: Date
    var runID: String
    var trigger: String
    var location: String?
    var variant: String?
    var step: String
    var outcome: Outcome
    var durationMs: Int?
    var error: FolderSpikeErrorInfo?
    var detail: String?

    var line: String {
        var parts = [
            Self.timestampFormatter.string(from: timestamp),
            "run=\(runID)",
            trigger,
        ]
        if let location { parts.append(location) }
        if let variant { parts.append(variant) }
        parts.append(step)
        parts.append(outcome.rawValue)
        if let durationMs { parts.append("\(durationMs)ms") }
        if let error {
            parts.append("err=\(error.domain):\(error.code)")
            if let underlying = error.underlying { parts.append("under=[\(underlying)]") }
        }
        if let detail, !detail.isEmpty { parts.append(detail) }
        return parts.joined(separator: " ")
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()
}

final class FolderSpikeLogStore: @unchecked Sendable {
    static let shared = FolderSpikeLogStore(fileURL: defaultFileURL)

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("FolderSpike", isDirectory: true).appendingPathComponent("folder-spike-log.jsonl")
    }

    let fileURL: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileURL: URL) {
        self.fileURL = fileURL
        encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(Int64((date.timeIntervalSince1970 * 1000).rounded()))
        }
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let milliseconds = try decoder.singleValueContainer().decode(Int64.self)
            return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        }
    }

    func append(_ entry: FolderSpikeLogEntry) {
        guard var data = try? encoder.encode(entry) else { return }
        data.append(0x0A)
        lock.lock()
        defer { lock.unlock() }
        let manager = FileManager.default
        if !manager.fileExists(atPath: fileURL.path) {
            try? manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            manager.createFile(
                atPath: fileURL.path,
                contents: nil,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
            )
        }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data)
    }

    func entries() -> [FolderSpikeLogEntry] {
        lock.lock()
        let data = try? Data(contentsOf: fileURL)
        lock.unlock()
        guard let data else { return [] }
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(FolderSpikeLogEntry.self, from: Data($0)) }
    }

    func text() -> String {
        entries().map(\.line).joined(separator: "\n")
    }

    func exportTextFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("folder-spike-log.txt")
        try Data(text().utf8).write(to: url, options: .atomic)
        return url
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }
}
#endif
