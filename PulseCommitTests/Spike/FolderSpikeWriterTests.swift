#if SPIKE_FILES_FOLDER
import XCTest
@testable import PulseCommit

final class FolderSpikeFileSetTests: XCTestCase {
    func test_tree_isFourteenSyntheticFiles_withSummaryJSONLast() {
        let tree = FolderSpikeFileSet.tree(day: "2026-12-12", runID: "ab12cd")

        XCTAssertEqual(tree.count, 14)
        XCTAssertEqual(tree.last?.relativePath, "2026-12-12/summary.json")
        XCTAssertEqual(tree.dropLast().last?.relativePath, "2026-12-12/summary.md")
        XCTAssertEqual(Set(tree.map(\.relativePath)).count, 14)
        XCTAssertEqual(tree.filter { $0.relativePath.contains("/samples/") }.count, 9)
        XCTAssertEqual(tree.filter { $0.relativePath.contains("/workouts/") }.count, 2)
        XCTAssertEqual(tree.filter { $0.relativePath.contains("/routes/") }.count, 1)
        XCTAssertTrue(tree.allSatisfy { $0.relativePath.hasPrefix("2026-12-12/") })
    }

    func test_tree_orderIsSamplesWorkoutsRoutesThenSummaries() {
        let folders = FolderSpikeFileSet.tree(day: "2026-12-12", runID: "ab12cd").map {
            $0.relativePath.split(separator: "/").dropFirst().first.map(String.init) ?? ""
        }
        var collapsed: [String] = []
        for folder in folders where collapsed.last != folder { collapsed.append(folder) }
        XCTAssertEqual(collapsed, ["samples", "workouts", "routes", "summary.md", "summary.json"])
    }

    func test_tree_jsonFilesAreValidAndMarkedSynthetic_withExactSizes() throws {
        let tree = FolderSpikeFileSet.tree(day: "2026-12-12", runID: "ab12cd")
        let summary = try XCTUnwrap(tree.last)
        XCTAssertEqual(summary.data.count, 4_096)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: summary.data) as? [String: Any])
        XCTAssertEqual(object["schema_version"] as? String, "1.0")
        XCTAssertEqual(object["synthetic"] as? Bool, true)
        XCTAssertEqual(object["spike_run"] as? String, "ab12cd")
        XCTAssertEqual(tree.first { $0.relativePath.hasSuffix("heart_rate.json") }?.data.count, 262_144)
        XCTAssertTrue(tree.allSatisfy { !$0.data.isEmpty })
    }

    func test_note_carriesTheSpikeMarker_andForeignNotesDoNot() {
        let note = FolderSpikeFileSet.note(day: "2026-12-12", runID: "ab12cd")
        XCTAssertEqual(note.relativePath, "notes/2026-12-12.md")
        XCTAssertTrue(FolderSpikeFileSet.isSpikeNote(note.data))
        XCTAssertFalse(FolderSpikeFileSet.isSpikeNote(Data("# My day\n\npulse_commit_spike: true\n".utf8)))
        XCTAssertFalse(FolderSpikeFileSet.isSpikeNote(Data("---\ntags: [daily]\n---\nText\n".utf8)))
        XCTAssertFalse(FolderSpikeFileSet.isSpikeNote(Data("---\ntags: [daily]\n---\npulse_commit_spike: true\n".utf8)))
        XCTAssertFalse(FolderSpikeFileSet.isSpikeNote(Data()))
    }

    func test_days_countBackFromTheGivenDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 12)))
        XCTAssertEqual(
            FolderSpikeFileSet.days(count: 3, endingAt: date, calendar: calendar),
            ["2027-01-01", "2026-12-31", "2026-12-30"]
        )
        XCTAssertEqual(FolderSpikeFileSet.days(count: 0, endingAt: date, calendar: calendar).count, 1)
        XCTAssertEqual(FolderSpikeFileSet.days(count: 30, endingAt: date, calendar: calendar).count, 30)
    }
}

final class FolderSpikeWriterTests: FolderSpikeTestCase {
    private let day = "2026-12-12"
    private var recorded: [FolderSpikeStep] = []

    private func write(
        _ strategy: FolderSpikeStrategy,
        coordinator: FolderSpikeCoordinating = SystemFolderSpikeCoordinator(),
        runID: String = "run001"
    ) -> FolderSpikeDayResult {
        FolderSpikeWriter(coordinator: coordinator, timeout: 5).writeDay(
            root: root,
            day: day,
            runID: runID,
            strategy: strategy
        ) { [weak self] step in
            self?.recorded.append(step)
        }
    }

    private var base: URL { root.appendingPathComponent(FolderSpikeFileSet.rootFolderName) }

    private func step(_ name: String) -> FolderSpikeStep? {
        recorded.last { $0.step == name }
    }

    private func assertAllFilesOnDisk(runID: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let files = FolderSpikeFileSet.tree(day: day, runID: runID) + [FolderSpikeFileSet.note(day: day, runID: runID)]
        for item in files {
            let data = try Data(contentsOf: base.appendingPathComponent(item.relativePath))
            XCTAssertEqual(data, item.data, item.relativePath, file: file, line: line)
        }
    }

    func test_perDayStrategy_writesTreeAndNote_withOneCoordination() throws {
        let result = write(.dayCoordinated)

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.expectedFiles, 15)
        XCTAssertEqual(result.verifiedFiles, 15)
        try assertAllFilesOnDisk(runID: "run001")
        let detail = try XCTUnwrap(step("tree_write_per_day")?.detail)
        XCTAssertTrue(detail.contains("coordinations=1"))
        XCTAssertTrue(detail.contains("coordination_wait_ms="))
        XCTAssertTrue(detail.contains("write_ms="))
        XCTAssertEqual(step("verify")?.outcome, .ok)
        XCTAssertEqual(step("note_write")?.detail?.contains("replaced=false"), true)
    }

    func test_perFileStrategy_coordinatesEachFile() throws {
        let result = write(.fileCoordinated)

        XCTAssertTrue(result.succeeded)
        try assertAllFilesOnDisk(runID: "run001")
        XCTAssertEqual(step("tree_write_per_file")?.detail?.contains("coordinations=14"), true)
    }

    func test_directorySwap_movesAStagedDayIntoPlace_andLeavesNoStagingFolder() throws {
        let result = write(.directorySwap)

        XCTAssertTrue(result.succeeded)
        try assertAllFilesOnDisk(runID: "run001")
        XCTAssertEqual(step("tree_write_dir_swap")?.outcome, .ok)
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path)
        XCTAssertEqual(Set(names), [day, "notes"])
        XCTAssertEqual(step("leftover_scan")?.detail?.contains("unexpected=0"), true)
    }

    func test_directorySwap_fallsBackToPerDay_whenTheDayAlreadyExists() throws {
        XCTAssertTrue(write(.dayCoordinated).succeeded)
        recorded = []

        let result = write(.directorySwap, runID: "run002")

        XCTAssertTrue(result.succeeded)
        XCTAssertNotNil(step("swap_skipped"))
        XCTAssertNotNil(step("tree_write_per_day"))
        XCTAssertNil(step("tree_write_dir_swap"))
        try assertAllFilesOnDisk(runID: "run002")
    }

    func test_secondExport_replacesEveryFile_andReadsTheNoteMarkerFirst() throws {
        XCTAssertTrue(write(.dayCoordinated).succeeded)
        recorded = []

        let result = write(.fileCoordinated, runID: "run002")

        XCTAssertTrue(result.succeeded)
        try assertAllFilesOnDisk(runID: "run002")
        XCTAssertEqual(step("note_read_head")?.outcome, .ok)
        XCTAssertEqual(step("note_read_head")?.detail?.contains("marker=true"), true)
        XCTAssertEqual(step("note_write")?.detail?.contains("replaced=true"), true)
    }

    func test_foreignNote_isNeverReplaced_andFailsTheDay() throws {
        let noteURL = base.appendingPathComponent("notes/\(day).md")
        try FileManager.default.createDirectory(at: noteURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let own = Data("# My own daily note\n".utf8)
        try own.write(to: noteURL)

        let result = write(.dayCoordinated)

        XCTAssertFalse(result.succeeded)
        XCTAssertTrue(result.failedSteps.contains("note"))
        XCTAssertEqual(try Data(contentsOf: noteURL), own)
        XCTAssertEqual(step("note_read_head")?.outcome, .fail)
        XCTAssertNil(step("note_write"))
        XCTAssertEqual(result.verifiedFiles, 14)
    }

    func test_coordinationTimeout_failsEachStep_andLogsWhetherCancelEndedTheRequest() {
        let result = write(.dayCoordinated, coordinator: FolderSpikeTimingOutCoordinator(cancelEnded: false))

        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.verifiedFiles, 0)
        XCTAssertEqual(result.failedSteps, ["tree_write_per_day", "note", "verify"])
        let tree = step("tree_write_per_day")
        XCTAssertEqual(tree?.outcome, .fail)
        XCTAssertEqual(tree?.detail, "coordination_timed_out=true waited_ms=10000 cancel_ended_request=false")
        XCTAssertEqual(step("verify")?.detail?.contains("missing=15"), true)
    }

    func test_leftoverScan_namesFilesTheSpikeDidNotWrite() throws {
        let stray = base.appendingPathComponent("\(day)/samples/.steps.json.tmp-1234")
        try FileManager.default.createDirectory(at: stray.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: stray)

        _ = write(.dayCoordinated)

        let detail = try XCTUnwrap(step("leftover_scan")?.detail)
        XCTAssertTrue(detail.contains("listed=15"), detail)
        XCTAssertTrue(detail.contains("unexpected=1"), detail)
        XCTAssertTrue(detail.contains(".steps.json.tmp-1234"), detail)
    }

    func test_verify_flagsATruncatedFile() throws {
        XCTAssertTrue(write(.dayCoordinated).succeeded)
        let files = FolderSpikeFileSet.tree(day: day, runID: "run001") + [FolderSpikeFileSet.note(day: day, runID: "run001")]
        try Data().write(to: base.appendingPathComponent("\(day)/summary.json"))
        recorded = []
        var steps: [FolderSpikeStep] = []
        let writer = FolderSpikeWriter(coordinator: FolderSpikeTimingOutCoordinator())

        let result = writer.writeDay(root: root, day: day, runID: "run001", strategy: .dayCoordinated) { steps.append($0) }

        XCTAssertEqual(result.verifiedFiles, files.count - 1)
        let detail = try XCTUnwrap(steps.last { $0.step == "verify" }?.detail)
        XCTAssertTrue(detail.contains("zero_byte=1"), detail)
    }
}

final class FolderSpikeCoordinatorTests: FolderSpikeTestCase {
    func test_grantedWrite_reportsWaitAndBodyTimings() throws {
        let target = root.appendingPathComponent("file.txt")

        let timing = try SystemFolderSpikeCoordinator().coordinate(.writeMerging, at: target, timeout: 5) { granted in
            try Data("x".utf8).write(to: granted, options: .atomic)
        }

        XCTAssertGreaterThanOrEqual(timing.waitMs, 0)
        XCTAssertGreaterThanOrEqual(timing.bodyMs, 0)
        XCTAssertEqual(try Data(contentsOf: target), Data("x".utf8))
    }

    func test_bodyError_isRethrown() {
        let target = root.appendingPathComponent("missing/dir/file.txt")
        XCTAssertThrowsError(
            try SystemFolderSpikeCoordinator().coordinate(.writeMerging, at: target, timeout: 5) { granted in
                try Data("x".utf8).write(to: granted)
            }
        ) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
        }
    }

    func test_waitLongerThanTheBound_isCancelled_andNeverRunsTheBody() throws {
        let target = root.appendingPathComponent("busy.txt")
        let holding = expectation(description: "first writer holds the item")
        let release = DispatchSemaphore(value: 0)
        let released = expectation(description: "first writer finished")
        Thread.detachNewThread {
            var error: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: target, options: .forMerging, error: &error) { _ in
                holding.fulfill()
                release.wait()
            }
            released.fulfill()
        }
        wait(for: [holding], timeout: 5)
        var bodyRan = false

        XCTAssertThrowsError(
            try SystemFolderSpikeCoordinator(cancelGrace: 3).coordinate(.writeMerging, at: target, timeout: 0.3) { _ in
                bodyRan = true
            }
        ) { error in
            guard case let FolderSpikeCoordinationError.timedOut(waitedMs, cancelEnded) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertGreaterThanOrEqual(waitedMs, 300)
            XCTAssertLessThan(waitedMs, 3_000)
            XCTAssertTrue(cancelEnded)
        }

        XCTAssertFalse(bodyRan)
        release.signal()
        wait(for: [released], timeout: 5)
    }
}
#endif
