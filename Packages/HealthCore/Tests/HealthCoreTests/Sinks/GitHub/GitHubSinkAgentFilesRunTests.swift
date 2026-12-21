import XCTest
@testable import HealthCore

private actor MemoryPendingStore: AgentFilesPendingStore {
    private(set) var days: [String] = []
    private(set) var saves = 0

    func pendingDays() -> [String] { days }

    func setPendingDays(_ days: [String]) {
        self.days = days
        saves += 1
    }
}

final class GitHubSinkAgentFilesRunTests: XCTestCase {
    private var repository: FakeGitHubRepository!
    private var store: MemoryPendingStore!

    override func setUp() {
        super.setUp()
        GitHubMockTransport.register()
        repository = FakeGitHubRepository()
        repository.install()
        store = MemoryPendingStore()
    }

    override func tearDown() {
        GitHubMockTransport.unregister()
        super.tearDown()
    }

    private func sink(agentFiles: Bool = true, subdir: String = "") -> GitHubSink {
        GitHubSink(
            credentialProvider: StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main", subdir: subdir),
            session: .shared,
            agentFiles: agentFiles,
            agentFilesPending: store
        )
    }

    private func snapshot(_ day: String, steps: Int = 1000) -> DailySnapshot {
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-07-01T10:00:00Z"),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        snap.summaries = [
            "steps": SummaryFragment(metrics: ["total": .int(steps)], unit: "count"),
            "distance_walking_running": SummaryFragment(metrics: ["total": .double(3.13)], unit: "km")
        ]
        return snap
    }

    private func deliver(_ sink: GitHubSink, _ day: String, steps: Int = 1000) async throws {
        let snap = snapshot(day, steps: steps)
        _ = try await sink.deliver(snapshot: snap, files: [
            FileEntry(path: "\(day)/summary.json", data: try SummaryJSONSerializer().serialize(snap))
        ])
    }

    private func blobPosts() -> Int {
        GitHubMockTransport.captured.filter { $0.httpMethod == "POST" && ($0.url?.path.hasSuffix("/git/blobs") ?? false) }.count
    }

    private func gets(_ fragment: String) -> Int {
        GitHubMockTransport.captured.filter { $0.httpMethod == "GET" && ($0.url?.path.contains(fragment) ?? false) }.count
    }

    private func csvDates(_ path: String = "daily.csv") -> [String] {
        (repository.text(path) ?? "")
            .components(separatedBy: "\r\n")
            .dropFirst()
            .filter { !$0.isEmpty }
            .map { String($0.prefix(10)) }
    }

    private func day(_ offset: Int) -> String {
        String(format: "2026-05-%02d", offset)
    }

    func testMultiDayRunUploadsTheAgentFilesOnceWithTheLastDay() async throws {
        let sink = sink()
        await sink.beginRun(dayCount: 3)

        try await deliver(sink, "2026-05-12")
        XCTAssertNil(repository.file("index.json"))
        XCTAssertNil(repository.file("latest.json"))
        XCTAssertEqual(blobPosts(), 1)
        try await deliver(sink, "2026-05-13")
        XCTAssertNil(repository.file("daily.csv"))
        XCTAssertNil(repository.file("README.md"))
        XCTAssertEqual(blobPosts(), 2)
        let pending = await store.days
        XCTAssertEqual(pending, ["2026-05-12", "2026-05-13"])

        try await deliver(sink, "2026-05-14")
        XCTAssertEqual(blobPosts(), 3 + 4 + 2)
        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-14"])
        XCTAssertEqual((repository.text("index.json") ?? "").components(separatedBy: "\"date\":").count - 1, 3)
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-14\"") ?? false)
        XCTAssertTrue(repository.text("README.md")?.contains("Day folders: 3, first 2026-05-12, last 2026-05-14. Listed in index.json: 3, in daily.csv: 3.") ?? false)
        XCTAssertEqual(gets("/git/trees/"), 1)
        XCTAssertEqual(gets("/git/blobs/"), 0)
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
    }

    func testNoCommitListsADayThatIsNotInThatCommit() async throws {
        try await deliver(sink(), "2026-05-01")
        let sink = sink()
        await sink.beginRun(dayCount: 3)
        for offset in 12...14 {
            try await deliver(sink, day(offset))
            let listed = csvDates()
            for date in listed {
                XCTAssertNotNil(repository.file("\(date)/summary.json"), "\(date) listed before it was committed")
            }
            XCTAssertEqual(listed.count, offset == 14 ? 4 : 1)
        }
    }

    func testForeignFileStopsADeferredRunBeforeItsFirstCommit() async throws {
        repository.commitDirectly(files: ["daily.csv": Data("date,mood\n".utf8)])
        let head = repository.headSha
        let sink = sink()
        await sink.beginRun(dayCount: 3)
        do {
            try await deliver(sink, "2026-05-12")
            XCTFail("expected the run to stop")
        } catch {
            XCTAssertEqual(error as? AgentFilesError, .foreignFile(name: "daily.csv"))
        }
        XCTAssertEqual(repository.headSha, head)
        XCTAssertEqual(blobPosts(), 0)
        let pending = await store.days
        XCTAssertEqual(pending, [])
    }

    func testLongRunUploadsEveryThirtyDaysAndAtTheEnd() async throws {
        let sink = sink()
        await sink.beginRun(dayCount: 31)
        for offset in 1...29 { try await deliver(sink, day(offset)) }
        XCTAssertNil(repository.file("index.json"))
        try await deliver(sink, "2026-05-30")
        XCTAssertEqual(csvDates().count, 30)
        let afterThirty = await store.days
        XCTAssertEqual(afterThirty, [])
        try await deliver(sink, "2026-05-31")
        XCTAssertEqual(csvDates().count, 31)
        XCTAssertEqual(blobPosts(), 31 + 4 + 4 + 2 * 5 + 2 * 1, "weeks W18 to W22 with day 30, W22 again with day 31")
    }

    func testFailedRunIsReconciledFromCommittedSummariesOnTheNextRun() async throws {
        let failed = sink()
        await failed.beginRun(dayCount: 4)
        try await deliver(failed, "2026-05-12", steps: 120)
        try await deliver(failed, "2026-05-13", steps: 130)
        XCTAssertNil(repository.file("index.json"))

        let next = sink()
        await next.beginRun(dayCount: 1)
        try await deliver(next, "2026-05-20", steps: 200)

        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-20"])
        XCTAssertEqual(gets("/git/trees/"), 1 + 1 + 2)
        XCTAssertEqual(gets("/git/blobs/"), 2)
        let cleared = await store.days
        XCTAssertEqual(cleared, [])

        let reference = FakeGitHubRepository()
        GitHubMockTransport.register()
        reference.install()
        let plain = GitHubSink(
            credentialProvider: StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main"),
            session: .shared,
            agentFiles: true
        )
        for (date, steps) in [("2026-05-12", 120), ("2026-05-13", 130), ("2026-05-20", 200)] {
            let snap = snapshot(date, steps: steps)
            _ = try await plain.deliver(snapshot: snap, files: [])
        }
        for name in ["index.json", "daily.csv", "latest.json", "README.md"] {
            XCTAssertEqual(repository.file(name), reference.file(name), name)
        }
    }

    func testPendingDayThatWasNeverCommittedIsDroppedSilently() async throws {
        await store.setPendingDays(["2026-05-02", "not-a-day"])
        let sink = sink()
        await sink.beginRun(dayCount: 1)
        try await deliver(sink, "2026-05-20")
        XCTAssertEqual(csvDates(), ["2026-05-20"])
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [])
    }

    func testPendingDayWithAnUnreadableSummaryIsReportedByName() async throws {
        await store.setPendingDays(["2026-05-03", "2026-05-04"])
        repository.commitDirectly(files: [
            "2026-05-03/summary.json": Data("{\"broken\":true}".utf8),
            "2026-05-04/summary.md": Data("# no json".utf8)
        ])
        let sink = sink()
        await sink.beginRun(dayCount: 2)
        try await deliver(sink, "2026-05-20")
        let early = await sink.drainNotices()
        XCTAssertEqual(early, [], "reported with the commit that uploads the files")
        try await deliver(sink, "2026-05-21")

        XCTAssertEqual(csvDates(), ["2026-05-20", "2026-05-21"])
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [
            "2026-05-03, 2026-05-04: summary.json in the repository could not be read as a Pulse Commit summary, so index.json and daily.csv do not list these days. Export them again to add them."
        ])
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
    }

    private func commitDay(_ day: String, steps: Int) throws {
        repository.commitDirectly(files: ["\(day)/summary.json": try SummaryJSONSerializer().serialize(snapshot(day, steps: steps))])
    }

    func testPendingDayIsRecoveredWhenOnlyTheRetrySeesItsFolder() async throws {
        let before = repository.headSha
        try commitDay("2026-01-05", steps: 505)
        await store.setPendingDays(["2026-01-05"])
        repository.staleRefOnce = before

        let sink = sink()
        await sink.beginRun(dayCount: 1)
        try await deliver(sink, "2026-01-10")

        XCTAssertEqual(csvDates(), ["2026-01-05", "2026-01-10"])
        XCTAssertTrue(repository.text("daily.csv")?.contains("2026-01-05,false,505,") ?? false)
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
    }

    func testPendingDayIsRecoveredInATwoDayRunWhenOnlyTheRetrySeesItsFolder() async throws {
        let before = repository.headSha
        try commitDay("2026-01-05", steps: 505)
        await store.setPendingDays(["2026-01-05"])
        repository.staleRefOnce = before

        let sink = sink()
        await sink.beginRun(dayCount: 2)
        try await deliver(sink, "2026-01-10")
        let kept = await store.days
        XCTAssertEqual(kept, ["2026-01-05", "2026-01-10"])
        try await deliver(sink, "2026-01-11")

        XCTAssertEqual(csvDates(), ["2026-01-05", "2026-01-10", "2026-01-11"])
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
    }

    func testPendingDayAbsentFromAStaleParentStaysInTheStoreUntilAnUploadSeesTheRealTree() async throws {
        let before = repository.headSha
        try commitDay("2026-01-05", steps: 505)
        await store.setPendingDays(["2026-01-05"])
        repository.staleRefOnce = before
        repository.onNextPatch { .json(["message": "Update is not a fast forward"], statusCode: 422) }
        repository.onNextPatch { .json(["message": "server error"], statusCode: 500) }

        let sink = sink()
        await sink.beginRun(dayCount: 2)
        do {
            try await deliver(sink, "2026-01-10")
            XCTFail("expected the scripted failure")
        } catch {}
        let kept = await store.days
        XCTAssertTrue(kept.contains("2026-01-05"))
    }

    func testFreshExportOfARecoveredDayWinsInEveryFile() async throws {
        let failed = sink()
        await failed.beginRun(dayCount: 5)
        try await deliver(failed, "2026-01-01")
        try await deliver(failed, "2026-01-02")
        try await deliver(failed, "2026-01-03", steps: 111)

        let next = sink()
        await next.beginRun(dayCount: 1)
        try await deliver(next, "2026-01-03", steps: 999)

        XCTAssertEqual(csvDates(), ["2026-01-01", "2026-01-02", "2026-01-03"])
        XCTAssertTrue(repository.text("daily.csv")?.contains("2026-01-03,false,999,") ?? false)
        let latest = try XCTUnwrap(repository.text("latest.json"))
        XCTAssertTrue(latest.contains("\"total\" : 999"))
        XCTAssertFalse(latest.contains("\"total\" : 111"))
        XCTAssertEqual(repository.text("2026-01-03/summary.json").map { $0.contains("999") }, true)
    }

    func testUploadIsTriggeredByTheNumberOfDaysWaitingNotByThePositionInTheRun() async throws {
        let days = (1...28).map { String(format: "2026-04-%02d", $0) }
        for day in days { try commitDay(day, steps: 100) }
        await store.setPendingDays(days)

        let sink = sink()
        await sink.beginRun(dayCount: 5)
        try await deliver(sink, "2026-05-01")
        XCTAssertNil(repository.file("index.json"), "28 recovered + 1 own stays below 30")
        try await deliver(sink, "2026-05-02")
        XCTAssertEqual(csvDates().count, 30)
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
        XCTAssertEqual(gets("/git/blobs/"), 28)
    }

    func testPendingDaysSurviveANonFastForwardRetry() async throws {
        let sink = sink()
        await sink.beginRun(dayCount: 3)
        try await deliver(sink, "2026-05-12")
        try await deliver(sink, "2026-05-13")
        repository.onNextPatch { [repository] in
            repository?.commitDirectly(files: ["notes.txt": Data("other writer".utf8)])
            return nil
        }
        try await deliver(sink, "2026-05-14")
        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-14"])
        XCTAssertEqual(repository.text("notes.txt"), "other writer")
    }

    func testReExportOfAnOlderDayInADeferredRunKeepsLatest() async throws {
        try await deliver(sink(), "2026-05-20")
        let sink = sink()
        await sink.beginRun(dayCount: 2)
        try await deliver(sink, "2026-05-10")
        try await deliver(sink, "2026-05-11")
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-20\"") ?? false)
        XCTAssertEqual(csvDates(), ["2026-05-10", "2026-05-11", "2026-05-20"])
    }

    func testWithoutBeginRunEveryDayUploadsTheFiles() async throws {
        let sink = sink()
        try await deliver(sink, "2026-05-12")
        XCTAssertEqual(csvDates(), ["2026-05-12"])
        try await deliver(sink, "2026-05-13")
        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13"])
        let saves = await store.saves
        XCTAssertEqual(saves, 0)
    }

    func testSettingOffIgnoresTheRunHookAndTheStore() async throws {
        await store.setPendingDays(["2026-05-02"])
        let sink = sink(agentFiles: false)
        await sink.beginRun(dayCount: 2)
        try await deliver(sink, "2026-05-12")
        try await deliver(sink, "2026-05-13")
        XCTAssertNil(repository.file("index.json"))
        XCTAssertEqual(gets("/git/trees/"), 0)
        XCTAssertEqual(gets("/git/blobs/"), 0)
        XCTAssertEqual(blobPosts(), 2)
        let untouched = await store.days
        XCTAssertEqual(untouched, ["2026-05-02"])
    }
}
