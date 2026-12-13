import Foundation

struct ShareTemporaryFiles: Sendable {
    let root: URL

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("share-day", isDirectory: true)) {
        self.root = root
    }

    func write(_ data: Data, named filename: String) throws -> URL {
        purge()
        let fileManager = FileManager.default
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            try? fileManager.removeItem(at: directory)
            throw error
        }
        return url
    }

    func remove(_ url: URL) {
        let directory = url.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    func purge() {
        try? FileManager.default.removeItem(at: root)
    }
}
