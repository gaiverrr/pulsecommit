import Foundation
import ZIPFoundation

public struct SnapshotZipBuilder {
    public init() {}

    public func build(files: [FileEntry], inMemory: Bool = false) throws -> Data {
        guard inMemory else { return try buildOnDisk(files: files) }
        let archive = try Archive(data: Data(), accessMode: .create)
        try Self.add(files, to: archive)
        guard let data = archive.data else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }

    private func buildOnDisk(files: [FileEntry]) throws -> Data {
        let fm = FileManager.default
        let tmpURL = fm.temporaryDirectory.appendingPathComponent("pulse-commit-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tmpURL) }

        let archive = try Archive(url: tmpURL, accessMode: .create)
        try Self.add(files, to: archive)

        return try Data(contentsOf: tmpURL)
    }

    private static func add(_ files: [FileEntry], to archive: Archive) throws {
        for entry in files {
            let data = entry.data
            try archive.addEntry(
                with: entry.path,
                type: .file,
                uncompressedSize: Int64(data.count),
                compressionMethod: .deflate,
                provider: { position, size in
                    let start = Int(position)
                    let end = min(start + size, data.count)
                    return data.subdata(in: start..<end)
                }
            )
        }
    }
}
