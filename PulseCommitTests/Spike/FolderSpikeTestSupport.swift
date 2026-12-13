#if SPIKE_FILES_FOLDER
import XCTest
@testable import PulseCommit

final class FolderSpikeFakeBookmarking: FolderSpikeBookmarking {
    var failingOptions: [URL.BookmarkCreationOptions] = []
    var staleOnResolve = false
    var resolveError: Error?
    var startAccessingResult = true
    private(set) var created = 0
    private(set) var stopCalls = 0

    func startAccessing(_ url: URL) -> Bool { startAccessingResult }

    func stopAccessing(_ url: URL) { stopCalls += 1 }

    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) throws -> Data {
        if failingOptions.contains(options) {
            throw NSError(domain: NSCocoaErrorDomain, code: 256)
        }
        created += 1
        return Data("\(created)|\(url.path)".utf8)
    }

    func resolve(_ data: Data) throws -> FolderSpikeResolution {
        if let resolveError { throw resolveError }
        let text = String(decoding: data, as: UTF8.self)
        let path = String(text.split(separator: "|", maxSplits: 1).last ?? "")
        return FolderSpikeResolution(url: URL(fileURLWithPath: path, isDirectory: true), isStale: staleOnResolve)
    }
}

struct FolderSpikeFakeEnvironment: FolderSpikeEnvironment {
    var protectedDataAvailable = true

    func snapshot() async -> FolderSpikeEnvironmentSnapshot {
        FolderSpikeEnvironmentSnapshot(protectedDataAvailable: protectedDataAvailable, appState: "background")
    }

    var header: String { "ios=test" }
}

struct FolderSpikeTimingOutCoordinator: FolderSpikeCoordinating {
    var cancelEnded = true

    func coordinate(
        _ access: FolderSpikeCoordinationAccess,
        at url: URL,
        timeout: TimeInterval,
        body: @escaping (URL) throws -> Void
    ) throws -> FolderSpikeCoordinationTiming {
        throw FolderSpikeCoordinationError.timedOut(waitedMs: 10_000, cancelEndedRequest: cancelEnded)
    }
}

class FolderSpikeTestCase: XCTestCase {
    var root: URL!
    var defaults: UserDefaults!
    var log: FolderSpikeLogStore!
    private var suiteName: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("folder-spike-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        suiteName = "folder-spike-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        log = FolderSpikeLogStore(fileURL: root.appendingPathComponent("log/spike.jsonl"))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }

    func makeFolder(_ name: String = "Picked") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func steps(_ name: String) -> [FolderSpikeLogEntry] {
        log.entries().filter { $0.step == name }
    }
}
#endif
