import XCTest
@testable import PulseCommit

final class ShareTemporaryFilesTests: XCTestCase {
    private var root: URL!
    private var files: ShareTemporaryFiles!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-day-tests-\(UUID().uuidString)", isDirectory: true)
        files = ShareTemporaryFiles(root: root)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func test_defaultRootIsInsideTheTemporaryDirectory() {
        let defaultRoot = ShareTemporaryFiles().root.standardizedFileURL.path
        XCTAssertTrue(defaultRoot.hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path))
        XCTAssertEqual(ShareTemporaryFiles().root.lastPathComponent, "share-day")
    }

    func test_writeKeepsTheFilenameInsideAPrivateDirectory() throws {
        let url = try files.write(Data("synthetic".utf8), named: "pulse-commit-2026-03-09.zip")
        XCTAssertEqual(url.lastPathComponent, "pulse-commit-2026-03-09.zip")
        XCTAssertEqual(url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: url), Data("synthetic".utf8))
    }

    func test_writeAsksForCompleteFileProtectionOnTheDirectoryAndTheFile() throws {
        final class Recorder: @unchecked Sendable {
            var directories: [(URL, [FileAttributeKey: Any])] = []
            var writes: [(URL, Data.WritingOptions)] = []
        }
        let recorder = Recorder()
        let recording = ShareTemporaryFiles(
            root: root,
            makeDirectory: { url, attributes in
                recorder.directories.append((url, attributes))
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
            },
            writeFile: { data, url, options in
                recorder.writes.append((url, options))
                try data.write(to: url, options: options)
            }
        )

        let url = try recording.write(Data("synthetic".utf8), named: "summary.md")

        XCTAssertEqual(recorder.directories.count, 1)
        XCTAssertEqual(recorder.directories.first?.0, url.deletingLastPathComponent())
        XCTAssertEqual(recorder.directories.first?.1[.protectionKey] as? FileProtectionType, .complete)
        XCTAssertEqual(recorder.writes.count, 1)
        XCTAssertEqual(recorder.writes.first?.0, url)
        let options = try XCTUnwrap(recorder.writes.first?.1)
        XCTAssertTrue(options.contains(.completeFileProtection))
        XCTAssertTrue(options.contains(.atomic))
        XCTAssertEqual(try Data(contentsOf: url), Data("synthetic".utf8))
    }

    func test_failedWriteLeavesNoDirectoryBehind() {
        let failing = ShareTemporaryFiles(root: root, writeFile: { _, _, _ in throw CocoaError(.fileWriteOutOfSpace) })
        XCTAssertThrowsError(try failing.write(Data("synthetic".utf8), named: "summary.md"))
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        XCTAssertTrue(remaining.isEmpty)
    }

    func test_removeDeletesTheFileAndItsDirectory() throws {
        let url = try files.write(Data("synthetic".utf8), named: "summary.md")
        files.remove(url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func test_removeIgnoresFilesOutsideTheShareRoot() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let file = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: file)

        files.remove(file)

        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func test_nextWritePurgesLeftoversFromAnInterruptedShare() throws {
        let first = try files.write(Data("one".utf8), named: "a.zip")
        let second = try files.write(Data("two".utf8), named: "b.zip")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(remaining.count, 1)
    }
}
