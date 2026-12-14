#if SPIKE_FILES_FOLDER
import XCTest
@testable import PulseCommit

final class FolderSpikeRunnerTests: FolderSpikeTestCase {
    private var bookmarking: FolderSpikeFakeBookmarking!
    private var store: FolderSpikeBookmarkStore!
    private var calendar: Calendar!
    private var now: Date!

    override func setUpWithError() throws {
        try super.setUpWithError()
        bookmarking = FolderSpikeFakeBookmarking()
        store = FolderSpikeBookmarkStore(defaults: defaults, bookmarking: bookmarking)
        calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 21)))
    }

    private func runner(coordinator: FolderSpikeCoordinating = SystemFolderSpikeCoordinator()) -> FolderSpikeRunner {
        FolderSpikeRunner(
            store: store,
            log: log,
            coordinator: coordinator,
            environment: FolderSpikeFakeEnvironment(),
            timeout: 5,
            now: { [now] in now! },
            calendar: calendar
        )
    }

    private func request(
        _ locations: [FolderSpikeLocation] = [.l1],
        variant: FolderSpikeBookmarkVariant = .minimal,
        strategy: FolderSpikeStrategy = .dayCoordinated,
        days: Int = 1
    ) -> FolderSpikeRunRequest {
        FolderSpikeRunRequest(trigger: .intent, locations: locations, variant: variant, strategy: strategy, days: days)
    }

    func test_run_writesFifteenFiles_andLogsEveryStepWithTimings() async throws {
        let folder = try makeFolder()
        _ = try store.save(url: folder, for: .l1)

        let summary = await runner().run(request())

        XCTAssertTrue(summary.allSucceeded)
        XCTAssertEqual(summary.results.first?.verifiedFiles, 15)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("pulse-commit-spike/2026-12-12/summary.json").path
        ))
        XCTAssertEqual(log.entries().map(\.step), [
            "run_start", "resolve", "start_access", "folder_facts", "day_start",
            "tree_write_per_day", "note_write", "verify", "leftover_scan", "location_done", "run_end",
        ])
        for name in ["resolve", "start_access", "tree_write_per_day", "note_write", "verify", "location_done", "run_end"] {
            XCTAssertNotNil(steps(name).first?.durationMs, name)
        }
        XCTAssertTrue(log.entries().allSatisfy { $0.runID == summary.runID && $0.trigger == "intent" })
        XCTAssertTrue(log.entries().allSatisfy { $0.variant == "minimal" })
        XCTAssertEqual(steps("resolve").first?.location, "L1")
    }

    func test_runStart_recordsEnvironmentAndOptions() async throws {
        _ = try store.save(url: try makeFolder(), for: .l1)

        _ = await runner().run(request(strategy: .fileCoordinated))

        let detail = try XCTUnwrap(steps("run_start").first?.detail)
        XCTAssertEqual(detail, "ios=test protected_data=true app_state=background strategy=per-file days=1 locations=L1")
        XCTAssertEqual(steps("day_start").first?.detail, "day=2026-12-12 protected_data=true app_state=background")
    }

    func test_log_neverContainsTheFolderPath() async throws {
        let folder = try makeFolder("Vault")
        _ = try store.save(url: folder, for: .l1)

        _ = await runner().run(request())

        let text = log.text()
        XCTAssertFalse(text.contains(root.path))
        XCTAssertFalse(text.contains(root.lastPathComponent))
        let facts = try XCTUnwrap(steps("folder_facts").first?.detail)
        XCTAssertTrue(facts.contains("name=\"Vault\" name_matches_pick=true"), facts)
        XCTAssertTrue(facts.contains("ubiquitous=false"), facts)
        XCTAssertTrue(facts.contains("path_fp=\(FolderSpikeFolderFacts.fingerprint(of: folder)) path_matches_pick=true"), facts)
    }

    func test_renamedFolder_isReportedAsANameMismatch() async throws {
        let folder = try makeFolder("Before")
        _ = try store.save(url: folder, for: .l1)
        let renamed = root.appendingPathComponent("After", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: renamed)
        try store.refresh(.l1, variant: .minimal, from: renamed)

        _ = await runner().run(request())

        let facts = try XCTUnwrap(steps("folder_facts").first?.detail)
        XCTAssertTrue(facts.contains("name=\"After\" name_matches_pick=false"), facts)
        XCTAssertTrue(facts.contains("path_matches_pick=false"), facts)
    }

    func test_locationsWithoutAPick_areSkipped_andTheSummarySaysSo() async throws {
        let summary = await runner().run(request([.l1, .l2]))

        XCTAssertTrue(summary.results.isEmpty)
        XCTAssertFalse(summary.anySucceeded)
        XCTAssertEqual(steps("no_bookmark").map(\.location), ["L1", "L2"])
        XCTAssertEqual(steps("run_end").first?.outcome, .fail)
        XCTAssertTrue(summary.text.hasSuffix("no folder chosen"))
    }

    func test_resolveFailure_isLoggedWithDomainAndCode_andOtherLocationsStillRun() async throws {
        _ = try store.save(url: try makeFolder("A"), for: .l1)
        _ = try store.save(url: try makeFolder("B"), for: .l2)
        defaults.removeObject(forKey: "pulse_commit.spike.folder.l1.bookmark.minimal")

        let summary = await runner().run(request([.l1, .l2]))

        XCTAssertEqual(summary.results.map(\.succeeded), [false, true])
        XCTAssertEqual(summary.results.first?.failedStep, "resolve")
        let failure = try XCTUnwrap(steps("resolve").first { $0.location == "L1" })
        XCTAssertEqual(failure.outcome, .fail)
        XCTAssertNotNil(failure.error?.domain)
        XCTAssertNotNil(failure.error?.code)
        XCTAssertTrue(summary.anySucceeded)
        XCTAssertFalse(summary.allSucceeded)
        XCTAssertTrue(summary.text.contains("L1 FAIL(resolve) 0/0"), summary.text)
        XCTAssertTrue(summary.text.contains("L2 ok 15/15"), summary.text)
    }

    func test_staleBookmark_isRefreshed_andTheWriteStillHappens() async throws {
        _ = try store.save(url: try makeFolder(), for: .l1)
        let before = store.bookmarkData(for: .l1, variant: .minimal)
        bookmarking.staleOnResolve = true

        let summary = await runner().run(request())

        XCTAssertTrue(summary.allSucceeded)
        XCTAssertEqual(steps("resolve").first?.detail?.contains("stale=true"), true)
        XCTAssertEqual(steps("refresh_stale").first?.outcome, .ok)
        XCTAssertNotEqual(store.bookmarkData(for: .l1, variant: .minimal), before)
    }

    func test_startAccessReturningFalse_isLogged_andTheWriteIsStillAttempted() async throws {
        _ = try store.save(url: try makeFolder(), for: .l1)
        bookmarking.startAccessingResult = false

        let summary = await runner().run(request())

        XCTAssertEqual(steps("start_access").first?.detail, "returned=false")
        XCTAssertTrue(summary.allSucceeded)
        XCTAssertEqual(bookmarking.stopCalls, 0)
    }

    func test_startAccessReturningTrue_isStoppedOnceAfterTheRun() async throws {
        _ = try store.save(url: try makeFolder(), for: .l1)

        _ = await runner().run(request(days: 2))

        XCTAssertEqual(steps("start_access").first?.detail, "returned=true")
        XCTAssertEqual(bookmarking.stopCalls, 1)
    }

    func test_secondRunInTheSameProcess_isMarked() async throws {
        _ = try store.save(url: try makeFolder(), for: .l6)

        _ = await runner().run(request([.l6], variant: .empty))
        _ = await runner().run(request([.l6], variant: .empty))
        _ = await runner().run(request([.l6], variant: .minimal))

        let details = steps("resolve").compactMap(\.detail)
        XCTAssertEqual(details.count, 3)
        XCTAssertTrue(details[1].contains("prior_resolve_in_process=true"), details[1])
        XCTAssertTrue(details[2].contains("other_variant_resolved_in_process=true"), details[2])
    }

    func test_thirtyDayBackfill_writesEveryDay() async throws {
        let folder = try makeFolder()
        _ = try store.save(url: folder, for: .l1)

        let summary = await runner().run(request(days: 30))

        XCTAssertEqual(summary.results.first?.expectedFiles, 450)
        XCTAssertEqual(summary.results.first?.verifiedFiles, 450)
        XCTAssertEqual(steps("day_start").count, 30)
        let dayFolders = try FileManager.default
            .contentsOfDirectory(atPath: folder.appendingPathComponent("pulse-commit-spike").path)
            .filter { $0 != "notes" }
        XCTAssertEqual(dayFolders.count, 30)
        XCTAssertTrue(dayFolders.contains("2026-11-13"))
    }

    func test_coordinationTimeout_makesTheRunFail_withTheStepNamed() async throws {
        _ = try store.save(url: try makeFolder(), for: .l1)

        let summary = await runner(coordinator: FolderSpikeTimingOutCoordinator()).run(request())

        XCTAssertFalse(summary.anySucceeded)
        XCTAssertEqual(summary.results.first?.failedStep, "tree_write_per_day")
        XCTAssertEqual(steps("tree_write_per_day").first?.error, FolderSpikeErrorInfo(domain: "FolderSpikeCoordination", code: 1))
        XCTAssertEqual(steps("location_done").first?.outcome, .fail)
        XCTAssertEqual(steps("run_end").first?.outcome, .fail)
    }

    func test_pickRecorder_logsBookmarkCreation_andDropKeepsFiles() async throws {
        let folder = try makeFolder("Health")
        let recorder = FolderSpikePickRecorder(store: FolderSpikeBookmarkStore(defaults: defaults), log: log)

        let pick = try XCTUnwrap(recorder.recordPick(url: folder, for: .l3))

        XCTAssertEqual(pick.displayName, "Health")
        let created = try XCTUnwrap(steps("bookmark_create").first)
        XCTAssertEqual(created.outcome, .ok)
        XCTAssertEqual(created.trigger, "pick")
        XCTAssertNotNil(created.durationMs)
        XCTAssertTrue(created.detail?.contains("empty_bytes=") == true && created.detail?.contains("minimal_bytes=") == true)
        XCTAssertFalse(log.text().contains(root.path))

        let realStore = FolderSpikeBookmarkStore(defaults: defaults)
        let summary = await FolderSpikeRunner(
            store: realStore,
            log: log,
            environment: FolderSpikeFakeEnvironment(),
            now: { [now] in now! },
            calendar: calendar
        ).run(request([.l3], variant: .empty))
        XCTAssertTrue(summary.allSucceeded)

        recorder.drop(.l3)

        XCTAssertNil(realStore.pick(for: .l3))
        XCTAssertEqual(steps("drop_bookmark").first?.trigger, "reset")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("pulse-commit-spike/2026-12-12/summary.json").path
        ))
    }

    func test_pickRecorder_logsAPickerFailure() {
        FolderSpikePickRecorder(store: store, log: log)
            .recordPickFailure(NSError(domain: NSCocoaErrorDomain, code: 3072), for: .l5)

        let entry = steps("picker").first
        XCTAssertEqual(entry?.outcome, .fail)
        XCTAssertEqual(entry?.error, FolderSpikeErrorInfo(domain: NSCocoaErrorDomain, code: 3072))
        XCTAssertEqual(entry?.location, "L5")
    }
}

final class FolderSpikeIntentTests: XCTestCase {
    func test_intent_runsWithoutOpeningTheApp_andKeepsTheSpecTitle() {
        XCTAssertFalse(FolderSpikeWriteIntent.openAppWhenRun)
        XCTAssertEqual(String(localized: FolderSpikeWriteIntent.title), "Folder Spike Write")
    }

    func test_locationOption_mapsToLocations() {
        XCTAssertEqual(FolderSpikeLocationOption.all.locations, FolderSpikeLocation.allCases)
        XCTAssertEqual(FolderSpikeLocationOption.l4.locations, [.l4])
        XCTAssertEqual(FolderSpikeLocationOption.allCases.count, FolderSpikeLocation.allCases.count + 1)
    }

    func test_bookmarkOption_mapsToVariants() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(FolderSpikeBookmarkOption.empty.variant(on: date, calendar: calendar), .empty)
        XCTAssertEqual(FolderSpikeBookmarkOption.minimal.variant(on: date, calendar: calendar), .minimal)
        XCTAssertEqual(
            FolderSpikeBookmarkOption.alternateDaily.variant(on: date, calendar: calendar),
            FolderSpikeBookmarkVariant.alternating(on: date, calendar: calendar)
        )
    }

    func test_strategyOption_coversEveryStrategy() {
        XCTAssertEqual(
            Set(FolderSpikeStrategyOption.allCases.map(\.strategy)),
            Set(FolderSpikeStrategy.allCases)
        )
    }

    func test_settingsEntry_existsOnlyBehindTheSpikeFlag() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/UI/Settings/SettingsView.swift"),
            encoding: .utf8
        )
        let withoutSpike = source.components(separatedBy: "#if SPIKE_FILES_FOLDER")
            .enumerated()
            .map { index, part in index == 0 ? part : (part.components(separatedBy: "#endif").dropFirst().joined(separator: "#endif")) }
            .joined()
        XCTAssertTrue(source.contains("FolderSpikeView()"))
        XCTAssertFalse(withoutSpike.contains("FolderSpike"))
        XCTAssertFalse(withoutSpike.contains("folderSpike"))

        let spikeDirectory = root.appendingPathComponent("PulseCommit/Spike/FilesFolder")
        for name in try FileManager.default.contentsOfDirectory(atPath: spikeDirectory.path) where name.hasSuffix(".swift") {
            let text = try String(contentsOf: spikeDirectory.appendingPathComponent(name), encoding: .utf8)
            XCTAssertTrue(text.hasPrefix("#if SPIKE_FILES_FOLDER\n"), name)
            XCTAssertTrue(text.hasSuffix("#endif\n"), name)
            XCTAssertFalse(text.contains("HealthKit"), name)
            XCTAssertFalse(text.contains("HKHealthStore"), name)
        }
    }
}
#endif
