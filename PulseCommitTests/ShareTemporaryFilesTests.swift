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

    func test_writeRequestsCompleteFileProtection() throws {
        let url = try files.write(Data("synthetic".utf8), named: "summary.md")
        let protection = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey] as? FileProtectionType
        #if targetEnvironment(simulator)
        if let protection {
            XCTAssertEqual(protection, .complete)
        }
        #else
        XCTAssertEqual(protection, .complete)
        #endif
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("PulseCommit/Share/ShareTemporaryFiles.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(source.contains("options: [.atomic, .completeFileProtection]"))
        XCTAssertTrue(source.contains("attributes: [.protectionKey: FileProtectionType.complete]"))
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
