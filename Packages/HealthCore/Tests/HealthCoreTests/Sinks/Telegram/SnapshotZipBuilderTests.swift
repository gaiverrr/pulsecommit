import XCTest
import ZIPFoundation
@testable import HealthCore

final class SnapshotZipBuilderTests: XCTestCase {
    func test_build_producesArchiveWithExpectedEntries() throws {
        let files: [FileEntry] = [
            FileEntry(path: "summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8)),
            FileEntry(path: "summary.md", data: Data("# hi".utf8)),
            FileEntry(path: "samples/steps.json", data: Data("[]".utf8))
        ]

        let zipData = try SnapshotZipBuilder().build(files: files)
        XCTAssertFalse(zipData.isEmpty)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("zipbuilder-test-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try zipData.write(to: tmp)

        let archive = try Archive(url: tmp, accessMode: .read)
        let paths = archive.map { $0.path }.sorted()
        XCTAssertEqual(paths, ["samples/steps.json", "summary.json", "summary.md"])

        guard let entry = archive["summary.md"] else {
            XCTFail("missing summary.md entry")
            return
        }
        var collected = Data()
        _ = try archive.extract(entry) { chunk in collected.append(chunk) }
        XCTAssertEqual(collected, Data("# hi".utf8))
    }

    func test_build_emptyFiles_producesValidArchive() throws {
        let zipData = try SnapshotZipBuilder().build(files: [])
        XCTAssertFalse(zipData.isEmpty)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("zipbuilder-empty-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try zipData.write(to: tmp)

        let archive = try Archive(url: tmp, accessMode: .read)
        XCTAssertEqual(archive.map { $0.path }.count, 0)
    }

    private func entries(of zipData: Data) throws -> [String: Data] {
        let archive = try Archive(data: zipData, accessMode: .read)
        var result: [String: Data] = [:]
        for entry in archive {
            var collected = Data()
            _ = try archive.extract(entry) { collected.append($0) }
            result[entry.path] = collected
        }
        return result
    }

    private func leftoverArchives() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("pulse-commit-") && $0.hasSuffix(".zip") })
    }

    func test_inMemoryBuild_holdsTheSameEntriesAsTheOnDiskBuild() throws {
        let files: [FileEntry] = [
            FileEntry(path: "2026-03-09/summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8)),
            FileEntry(path: "2026-03-09/summary.md", data: Data(String(repeating: "synthetic line\n", count: 500).utf8)),
            FileEntry(path: "2026-03-09/samples/steps.json", data: Data("[]".utf8))
        ]

        let onDisk = try SnapshotZipBuilder().build(files: files)
        let inMemory = try SnapshotZipBuilder().build(files: files, inMemory: true)

        let expected = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.data) })
        XCTAssertEqual(try entries(of: onDisk), expected)
        XCTAssertEqual(try entries(of: inMemory), expected)
        let diskOrder = try Archive(data: onDisk, accessMode: .read).map(\.path)
        let memoryOrder = try Archive(data: inMemory, accessMode: .read).map(\.path)
        XCTAssertEqual(memoryOrder, diskOrder)
        XCTAssertEqual(inMemory.count, onDisk.count)
    }

    func test_inMemoryBuild_leavesNoArchiveInTheTemporaryDirectory() throws {
        let leftoversBefore = try leftoverArchives()
        _ = try SnapshotZipBuilder().build(files: [FileEntry(path: "a.txt", data: Data("a".utf8))], inMemory: true)
        XCTAssertTrue(try leftoverArchives().isSubset(of: leftoversBefore))
    }

    func test_defaultBuild_staysOnDiskAndCleansUp() throws {
        let leftoversBefore = try leftoverArchives()
        let data = try SnapshotZipBuilder().build(files: [FileEntry(path: "a.txt", data: Data("a".utf8))])
        XCTAssertEqual(try entries(of: data), ["a.txt": Data("a".utf8)])
        XCTAssertTrue(try leftoverArchives().isSubset(of: leftoversBefore))
    }
}
