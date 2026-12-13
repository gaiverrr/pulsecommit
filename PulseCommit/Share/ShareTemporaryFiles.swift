import Foundation

struct ShareTemporaryFiles: Sendable {
    typealias DirectoryMaker = @Sendable (URL, [FileAttributeKey: Any]) throws -> Void
    typealias FileWriter = @Sendable (Data, URL, Data.WritingOptions) throws -> Void

    static let directoryAttributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete]
    static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtection]

    let root: URL
    private let makeDirectory: DirectoryMaker
    private let writeFile: FileWriter

    init(
        root: URL = FileManager.default.temporaryDirectory.appendingPathComponent("share-day", isDirectory: true),
        makeDirectory: @escaping DirectoryMaker = {
            try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true, attributes: $1)
        },
        writeFile: @escaping FileWriter = { try $0.write(to: $1, options: $2) }
    ) {
        self.root = root
        self.makeDirectory = makeDirectory
        self.writeFile = writeFile
    }

    func write(_ data: Data, named filename: String) throws -> URL {
        purge()
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try makeDirectory(directory, Self.directoryAttributes)
        let url = directory.appendingPathComponent(filename, isDirectory: false)
        do {
            try writeFile(data, url, Self.writingOptions)
        } catch {
            try? FileManager.default.removeItem(at: directory)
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
