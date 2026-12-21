import XCTest
@testable import HealthCore

private actor WeeklyPendingStore: AgentFilesPendingStore {
    private(set) var days: [String] = []

    func pendingDays() -> [String] { days }
    func setPendingDays(_ days: [String]) { self.days = days }
}

final class GitHubSinkWeeklyDigestTests: XCTestCase {
    private typealias Planned = WeeklyDigestTests.Planned

    private var repository: FakeGitHubRepository!
    private var store: WeeklyPendingStore!

    override func setUp() {
        super.setUp()
        GitHubMockTransport.register()
        repository = FakeGitHubRepository()
        repository.install()
        store = WeeklyPendingStore()
    }

    override func tearDown() {
        GitHubMockTransport.unregister()
        super.tearDown()
    }

    private func sink(subdir: String = "", agentFiles: Bool = true) -> GitHubSink {
        GitHubSink(
            credentialProvider: StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main", subdir: subdir),
            session: .shared,
            agentFiles: agentFiles,
            agentFilesPending: store
        )
    }

    private func deliver(_ sink: GitHubSink, _ day: String, steps: Int = 1000, workouts: [Planned] = []) async throws {
        let snap = WeeklyDigestTests.snapshot(day, steps: steps, workouts: workouts)
        _ = try await sink.deliver(snapshot: snap, files: [
            FileEntry(path: "\(day)/summary.json", data: try SummaryJSONSerializer().serialize(snap))
        ])
    }

    private func count(_ method: String, _ fragment: String) -> Int {
        GitHubMockTransport.captured.filter { $0.httpMethod == method && ($0.url?.path.contains(fragment) ?? false) }.count
    }

    private func blobPosts() -> Int {
        GitHubMockTransport.captured.filter { $0.httpMethod == "POST" && ($0.url?.path.hasSuffix("/git/blobs") ?? false) }.count
    }

    private func week(_ name: String, in subdir: String = "") throws -> [String: Any] {
        let data = try XCTUnwrap(repository.file("\(subdir)weekly/\(name).json"), name)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func assertStops(_ sink: GitHubSink, _ day: String, _ expected: AgentFilesError, line: UInt = #line) async {
        let head = repository.headSha
        let posts = count("POST", "/git/")
        do {
            try await deliver(sink, day)
            XCTFail("expected the run to stop", line: line)
        } catch {
            XCTAssertEqual(error as? AgentFilesError, expected, line: line)
        }
        XCTAssertEqual(repository.headSha, head, line: line)
        XCTAssertEqual(count("POST", "/git/"), posts, "nothing may be uploaded", line: line)
    }

    func testOneDayExportWritesTheWeekInTheDayCommit() async throws {
        try await deliver(sink(), "2026-05-14", workouts: [Planned(minutes: 38, km: 6.2)])

        let digest = try week("2026-W20")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-14"])
        XCTAssertEqual((digest["workouts"] as? [[String: Any]])?.first?["type"] as? String, "outdoor_run")
        XCTAssertTrue(repository.text("weekly/2026-W20.md")?.hasPrefix(WeeklyDigestFile.marker) ?? false)
        XCTAssertEqual(count("POST", "/git/commits"), 1)
        XCTAssertEqual(count("GET", "/git/trees/"), 1, "no weekly folder yet: only the export root is listed")
        XCTAssertEqual(count("GET", "/git/blobs/"), 0)
        XCTAssertEqual(blobPosts(), 1 + 4 + 2)
    }

    func testNextDayOfTheSameWeekCostsOneListingAndTwoReads() async throws {
        try await deliver(sink(), "2026-05-13", workouts: [Planned(minutes: 38, km: 6.2)])
        let trees = count("GET", "/git/trees/")
        let blobs = blobPosts()
        try await deliver(sink(), "2026-05-14", steps: 3000)

        XCTAssertEqual(count("GET", "/git/trees/") - trees, 2, "export root and weekly/")
        XCTAssertEqual(count("GET", "/git/blobs/"), 4 + 2, "four root files, the week .json and .md")
        XCTAssertEqual(blobPosts() - blobs, 1 + 4 + 2)
        let digest = try week("2026-W20")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-13", "2026-05-14"])
        XCTAssertEqual((digest["workouts"] as? [Any])?.count, 1, "the workout of the day before comes from the week file")
        XCTAssertEqual((digest["metrics"] as? [String: [String: Any]])?["steps_count"]?["mean"] as? Int, 2000)
    }

    func testFirstDayOfANewWeekReadsNoWeekFileAndComparesWithTheRows() async throws {
        try await deliver(sink(), "2026-05-10", steps: 1000)
        try await deliver(sink(), "2026-05-11", steps: 1500)

        XCTAssertEqual(count("GET", "/git/blobs/"), 4, "the previous week comes from daily.csv, not from its file")
        let digest = try week("2026-W20")
        XCTAssertEqual(digest["previous_week"] as? String, "2026-W19")
        XCTAssertEqual((digest["metrics"] as? [String: [String: Any]])?["steps_count"]?["change"] as? Int, 500)
        XCTAssertEqual(try week("2026-W19")["days"] as? [String], ["2026-05-10"])
    }

    func testReExportOfOneDayRewritesOnlyThatWeek() async throws {
        for day in ["2026-05-06", "2026-05-12", "2026-05-13", "2026-05-20"] { try await deliver(sink(), day) }
        let before = ["2026-W19", "2026-W20", "2026-W21"].map { [repository.file("weekly/\($0).json"), repository.file("weekly/\($0).md")] }
        let reads = count("GET", "/git/blobs/")
        let posts = blobPosts()

        try await deliver(sink(), "2026-05-12", steps: 7000)

        XCTAssertEqual(count("GET", "/git/blobs/") - reads, 4 + 2, "only the files of 2026-W20 are read")
        XCTAssertEqual(blobPosts() - posts, 1 + 3 + 2, "latest.json stays with the newest day")
        let after = ["2026-W19", "2026-W20", "2026-W21"].map { [repository.file("weekly/\($0).json"), repository.file("weekly/\($0).md")] }
        XCTAssertEqual(after[0], before[0])
        XCTAssertNotEqual(after[1], before[1])
        XCTAssertEqual(after[2], before[2], "the change column of the next week is refreshed when that week is exported again")
        XCTAssertEqual((try week("2026-W20")["metrics"] as? [String: [String: Any]])?["steps_count"]?["max"] as? Int, 7000)
    }

    func testReRunGivesTheSameBytes() async throws {
        try await deliver(sink(), "2026-05-12", workouts: [Planned(minutes: 38, km: 6.2)])
        try await deliver(sink(), "2026-05-14", workouts: [Planned(type: .yoga, minutes: 20, km: nil)])
        let names = ["weekly/2026-W20.json", "weekly/2026-W20.md"]
        let first = names.map { repository.file($0) }

        try await deliver(sink(), "2026-05-12", workouts: [Planned(minutes: 38, km: 6.2)])
        XCTAssertEqual(names.map { repository.file($0) }, first)
        try await deliver(sink(), "2026-05-14", workouts: [Planned(type: .yoga, minutes: 20, km: nil)])
        XCTAssertEqual(names.map { repository.file($0) }, first)
        XCTAssertEqual(count("GET", "/git/trees/"), 1 + 2 + 2 + 2, "no summary.json is read back")
    }

    func testMultiDayRunSpanningThreeWeeksUploadsAllThreeOnce() async throws {
        let days = ["2026-05-09", "2026-05-10", "2026-05-11", "2026-05-17", "2026-05-18"]
        let sink = sink()
        await sink.beginRun(days: days)
        for day in days.dropLast() {
            try await deliver(sink, day)
            XCTAssertNil(repository.file("weekly/2026-W19.json"), day)
            XCTAssertNil(repository.file("daily.csv"), day)
        }
        XCTAssertEqual(blobPosts(), 4)
        try await deliver(sink, "2026-05-18")

        XCTAssertEqual(blobPosts(), 5 + 4 + 2 * 3)
        XCTAssertEqual(try week("2026-W19")["days"] as? [String], ["2026-05-09", "2026-05-10"])
        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-11", "2026-05-17"])
        XCTAssertEqual(try week("2026-W21")["days"] as? [String], ["2026-05-18"])
        XCTAssertEqual(try week("2026-W21")["previous_week"] as? String, "2026-W20")
        XCTAssertEqual(count("GET", "/git/trees/"), 1)
        XCTAssertEqual(count("GET", "/git/blobs/"), 0)
    }

    func testNoWeekFileListsADayThatIsNotCommitted() async throws {
        try await deliver(sink(), "2026-05-11")
        let sink = sink()
        await sink.beginRun(days: ["2026-05-12", "2026-05-13", "2026-05-14"])
        for day in ["2026-05-12", "2026-05-13", "2026-05-14"] {
            try await deliver(sink, day)
            for listed in try XCTUnwrap(try week("2026-W20")["days"] as? [String]) {
                XCTAssertNotNil(repository.file("\(listed)/summary.json"), "\(listed) listed before it was committed")
            }
        }
        XCTAssertEqual((try week("2026-W20")["days"] as? [String])?.count, 4)
    }

    func testLongRunWritesAWeekAgainWhenLaterDaysOfItArrive() async throws {
        let days = (1...31).map { String(format: "2026-05-%02d", $0) }
        let sink = sink()
        await sink.beginRun(days: days)
        for day in days.prefix(30) { try await deliver(sink, day) }
        XCTAssertEqual(try week("2026-W22")["days"] as? [String], ["2026-05-25", "2026-05-26", "2026-05-27", "2026-05-28", "2026-05-29", "2026-05-30"])
        try await deliver(sink, "2026-05-31")
        XCTAssertEqual((try week("2026-W22")["days"] as? [String])?.count, 7)
        XCTAssertEqual(try week("2026-W22")["partial"] as? Bool, false)
        XCTAssertEqual(count("GET", "/git/blobs/"), 0, "weeks written by this run are not read back")
    }

    func testSubdirHoldsTheWeeklyFolder() async throws {
        repository.commitDirectly(files: ["weekly/2026-W20.json": Data("repository notes".utf8)])
        try await deliver(sink(subdir: "health/data"), "2026-05-13")
        try await deliver(sink(subdir: "/health/data/"), "2026-05-14")

        XCTAssertEqual(repository.text("weekly/2026-W20.json"), "repository notes")
        XCTAssertEqual(try week("2026-W20", in: "health/data/")["days"] as? [String], ["2026-05-13", "2026-05-14"])
    }

    func testFirstExportIntoAnEmptyRepositoryWritesTheWeek() async throws {
        GitHubMockTransport.register()
        repository = FakeGitHubRepository(empty: true)
        repository.install()
        try await deliver(sink(), "2026-05-14")
        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-14"])
    }

    func testRecoveredDaysRefreshTheirWeeks() async throws {
        let failed = sink()
        await failed.beginRun(days: ["2026-05-08", "2026-05-09", "2026-05-11", "2026-05-12"])
        try await deliver(failed, "2026-05-08", steps: 800, workouts: [Planned(minutes: 38, km: 6.2)])
        try await deliver(failed, "2026-05-09", steps: 900)
        try await deliver(failed, "2026-05-11", steps: 1100)
        XCTAssertNil(repository.file("weekly/2026-W19.json"))

        let next = sink()
        await next.beginRun(days: ["2026-05-20"])
        try await deliver(next, "2026-05-20", steps: 2000)

        XCTAssertEqual(try week("2026-W19")["days"] as? [String], ["2026-05-08", "2026-05-09"])
        XCTAssertEqual((try week("2026-W19")["workouts"] as? [Any])?.count, 1)
        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-11"])
        XCTAssertEqual(try week("2026-W21")["days"] as? [String], ["2026-05-20"])
        let cleared = await store.days
        XCTAssertEqual(cleared, [])
        let produced = ["2026-W19", "2026-W20", "2026-W21"].flatMap { ["weekly/\($0).json", "weekly/\($0).md"] }.map { repository.file($0) }

        GitHubMockTransport.register()
        let reference = FakeGitHubRepository()
        reference.install()
        let plain = GitHubSink(
            credentialProvider: StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main"),
            session: .shared,
            agentFiles: true
        )
        _ = try await plain.deliver(snapshot: WeeklyDigestTests.snapshot("2026-05-08", steps: 800, workouts: [Planned(minutes: 38, km: 6.2)]), files: [])
        for (day, steps) in [("2026-05-09", 900), ("2026-05-11", 1100), ("2026-05-20", 2000)] {
            _ = try await plain.deliver(snapshot: WeeklyDigestTests.snapshot(day, steps: steps), files: [])
        }
        let expected = ["2026-W19", "2026-W20", "2026-W21"].flatMap { ["weekly/\($0).json", "weekly/\($0).md"] }.map { reference.file($0) }
        XCTAssertEqual(produced, expected)
        XCTAssertFalse(expected.contains(nil))
    }

    func testDeletedWeekFileIsRebuiltFromTheCommittedSummaries() async throws {
        try await deliver(sink(), "2026-05-11", workouts: [Planned(minutes: 38, km: 6.2)])
        try await deliver(sink(), "2026-05-12")
        try await deliver(sink(), "2026-05-13")
        let complete = repository.file("weekly/2026-W20.json")
        repository.commitDirectly(files: ["weekly/2026-W20.json": Data("{\"schema_version\":\"1.0\",\"week\":\"2026-W20\"}".utf8)])
        let trees = count("GET", "/git/trees/")
        let blobs = count("GET", "/git/blobs/")

        let again = sink()
        try await deliver(again, "2026-05-13")

        XCTAssertEqual(repository.file("weekly/2026-W20.json"), complete)
        XCTAssertEqual(count("GET", "/git/trees/") - trees, 2 + 2, "one day folder listing per day read back")
        XCTAssertEqual(count("GET", "/git/blobs/") - blobs, 4 + 2 + 2, "one summary.json per day read back")
        let notices = await again.drainNotices()
        XCTAssertEqual(notices, [])
    }

    func testUnreadableSummaryOfAnotherDayIsReportedAndTheWeekIsStillWritten() async throws {
        try await deliver(sink(), "2026-05-11", workouts: [Planned(minutes: 38, km: 6.2)])
        repository.commitDirectly(files: [
            "weekly/2026-W20.json": Data("{\"schema_version\":\"1.0\",\"week\":\"2026-W20\"}".utf8),
            "2026-05-11/summary.json": Data("{\"broken\":true}".utf8)
        ])
        let sink = sink()
        try await deliver(sink, "2026-05-12")
        try await deliver(sink, "2026-05-13")

        let digest = try week("2026-W20")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-11", "2026-05-12", "2026-05-13"])
        XCTAssertEqual((digest["workouts"] as? [Any])?.count, 0)
        XCTAssertEqual((digest["metrics"] as? [String: [String: Any]])?["steps_count"]?["value_days"] as? Int, 3)
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [
            "2026-05-11: summary.json in the repository could not be read as a Pulse Commit summary, so the weekly digest does not list the workouts of this day. Export it again to add them."
        ], "reported once per run")

        try await deliver(sink, "2026-05-14")
        let next = await sink.drainNotices()
        XCTAssertEqual(next.count, 1, "a new run reports it again")
    }

    func testRowWithoutADayFolderIsReportedAsSuch() async throws {
        try await deliver(sink(), "2026-05-11", workouts: [Planned(minutes: 38, km: 6.2)])
        repository.commitDirectly(files: ["weekly/2026-W20.json": Data("{\"schema_version\":\"1.0\",\"week\":\"2026-W20\"}".utf8)])
        repository.removeDirectly(paths: ["2026-05-11"])
        let sink = sink()
        try await deliver(sink, "2026-05-12")

        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-11", "2026-05-12"])
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [
            "2026-05-11: the repository has no day folder for this day, so the weekly digest does not list its workouts. Export it again to add them."
        ])
    }

    func testNewestDayWithAnUnreadableSummaryLeavesGeneratedAtOut() async throws {
        try await deliver(sink(), "2026-05-12")
        repository.commitDirectly(files: [
            "weekly/2026-W20.json": Data("{\"schema_version\":\"1.0\",\"week\":\"2026-W20\"}".utf8),
            "2026-05-12/summary.json": Data("{\"broken\":true}".utf8)
        ])
        try await deliver(sink(), "2026-05-11")

        let digest = try week("2026-W20")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-11", "2026-05-12"])
        XCTAssertNil(digest["generated_at"])
    }

    func testOneFailedReadOfAWeekFileIsRetried() async throws {
        try await deliver(sink(), "2026-05-13")
        repository.blobReadFailures = 1
        try await deliver(sink(), "2026-05-14")
        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-13", "2026-05-14"])
    }

    func testForeignWeekFilesStopTheRunAndAreLeftUnchanged() async throws {
        let cases: [(path: String, content: String, error: AgentFilesError)] = [
            ("weekly/2026-W20.json", "my training notes", .foreignFile(name: "weekly/2026-W20.json")),
            ("weekly/2026-W20.json", "{\"schema_version\":\"1.0\",\"week\":\"2026-W19\"}", .foreignFile(name: "weekly/2026-W20.json")),
            ("weekly/2026-W20.json", "{\"schema_version\":\"3.0\",\"week\":\"2026-W20\"}", .unsupportedVersion(name: "weekly/2026-W20.json", version: "3.0")),
            ("weekly/2026-W20.md", "# My week\n", .foreignFile(name: "weekly/2026-W20.md")),
            ("weekly/2026-w20.json", "{}", .foreignFile(name: "weekly/2026-w20.json")),
            ("weekly/2026-W20.MD", "x", .foreignFile(name: "weekly/2026-W20.MD")),
            ("weekly/2026-W20.json/inner.txt", "x", .foreignFile(name: "weekly/2026-W20.json")),
            ("weekly", "a file, not a folder", .foreignFile(name: "weekly")),
            ("Weekly/notes.md", "x", .foreignFile(name: "Weekly"))
        ]
        for item in cases {
            GitHubMockTransport.register()
            repository = FakeGitHubRepository()
            repository.install()
            repository.commitDirectly(files: [item.path: Data(item.content.utf8)])
            await assertStops(sink(), "2026-05-14", item.error)
            XCTAssertEqual(repository.text(item.path), item.content, item.path)
            XCTAssertNil(repository.file("2026-05-14/summary.json"), item.path)
        }
    }

    func testOversizedWeekFileIsForeignWithoutBeingDownloaded() async throws {
        repository.commitDirectly(files: ["weekly/2026-W20.json": Data("{}".utf8)])
        repository.sizeOverrides["2026-W20.json"] = 2 * 1024 * 1024
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "weekly/2026-W20.json"))
        XCTAssertEqual(count("GET", "/git/blobs/"), 0)
    }

    func testUnrelatedFilesInTheWeeklyFolderAreLeftAlone() async throws {
        let mine: [String: Data] = [
            "weekly/notes.md": Data("# plans".utf8),
            "weekly/2026-W19.json": Data("not ours, and not a week of this run".utf8),
            "weekly/2026-W20.txt": Data("x".utf8),
            "weekly/2026-W20.json.bak": Data("x".utf8),
            "weekly/archive/2026-W20.json": Data("x".utf8)
        ]
        repository.commitDirectly(files: mine)
        try await deliver(sink(), "2026-05-14")

        for (path, data) in mine { XCTAssertEqual(repository.file(path), data, path) }
        XCTAssertEqual(try week("2026-W20")["days"] as? [String], ["2026-05-14"])
        XCTAssertEqual(count("GET", "/git/blobs/"), 0, "files of other weeks and other names are not read")
    }

    func testForeignWeekFileOfALaterDayStopsTheRunBeforeItsFirstCommit() async throws {
        repository.commitDirectly(files: ["weekly/2026-W21.md": Data("# My week\n".utf8)])
        let sink = sink()
        await sink.beginRun(days: ["2026-05-16", "2026-05-17", "2026-05-18"])
        await assertStops(sink, "2026-05-16", .foreignFile(name: "weekly/2026-W21.md"))
        let pending = await store.days
        XCTAssertEqual(pending, [])
    }

    func testWithoutTheDayKeysAForeignWeekFileStopsTheRunWhenItsWeekIsReached() async throws {
        repository.commitDirectly(files: ["weekly/2026-W21.md": Data("# My week\n".utf8)])
        let sink = sink()
        await sink.beginRun(dayCount: 2)
        try await deliver(sink, "2026-05-17")
        await assertStops(sink, "2026-05-18", .foreignFile(name: "weekly/2026-W21.md"))
        XCTAssertNil(repository.file("weekly/2026-W20.json"))
        let pending = await store.days
        XCTAssertEqual(pending, ["2026-05-17"], "the committed day waits for the next run")
    }

    func testForeignWeekFileOfARecoveredDayStopsTheRun() async throws {
        let failed = sink()
        await failed.beginRun(days: ["2026-05-04", "2026-05-05", "2026-05-06"])
        try await deliver(failed, "2026-05-04")
        repository.commitDirectly(files: ["weekly/2026-W19.json": Data("mine".utf8)])

        let next = sink()
        await next.beginRun(days: ["2026-05-20"])
        await assertStops(next, "2026-05-20", .foreignFile(name: "weekly/2026-W19.json"))
        let pending = await store.days
        XCTAssertEqual(pending, ["2026-05-04"])
    }

    func testWeekFileReadFailureFailsTheRunBeforeAnyCommit() async throws {
        try await deliver(sink(), "2026-05-13")
        repository.blobReadStatus = 502
        await assertStops(sink(), "2026-05-14", .readFailed(statusCode: 502))
    }

    func testNonFastForwardRetryReadsTheWeekAgain() async throws {
        let first = sink()
        try await deliver(first, "2026-05-12")
        repository.onNextPatch { [repository] in
            guard let repository else { return nil }
            var state = AgentFilesState()
            state.csvRows = ["2026-05-12": String((repository.text("daily.csv") ?? "").components(separatedBy: "\r\n")[1])]
            let other = try! AgentFilesBuilder().build(
                snapshot: WeeklyDigestTests.snapshot("2026-05-13", steps: 5, workouts: [Planned(type: .yoga, minutes: 20, km: nil)]),
                state: state
            )
            var files: [String: Data] = ["2026-05-13/summary.json": Data("{}".utf8)]
            for file in other.files where file.path != "README.md" { files[file.path] = file.data }
            repository.commitDirectly(files: files)
            return nil
        }
        try await deliver(first, "2026-05-14")

        let digest = try week("2026-W20")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-12", "2026-05-13", "2026-05-14"])
        XCTAssertEqual((digest["workouts"] as? [[String: Any]])?.map { $0["type"] as? String }, ["yoga"])
    }

    func testSettingOffSendsTheSameBytesAsASinkBuiltWithoutTheSetting() async throws {
        let days = ["2026-05-10", "2026-05-11", "2026-05-18"]

        func recorded(_ make: () -> GitHubSink, announce: Bool) async throws -> [String] {
            GitHubMockTransport.register()
            let repository = FakeGitHubRepository()
            repository.install()
            repository.commitDirectly(files: [
                "index.json": Data("mine".utf8),
                "weekly/2026-W20.json": Data("mine".utf8),
                "weekly/2026-W21.md": Data("mine".utf8),
                "Weekly/2026-W19.json": Data("mine".utf8)
            ])
            let sink = make()
            if announce {
                await sink.beginRun(days: days)
                await sink.beginRun(dayCount: days.count)
                await sink.beginRun(days: days)
            }
            for day in days {
                let snap = WeeklyDigestTests.snapshot(day, workouts: [Planned()])
                _ = try await sink.deliver(snapshot: snap, files: [
                    FileEntry(path: "\(day)/summary.json", data: try SummaryJSONSerializer().serialize(snap))
                ])
            }
            XCTAssertEqual(repository.text("weekly/2026-W20.json"), "mine")
            XCTAssertNil(repository.file("weekly/2026-W19.json"))
            let shape = GitHubMockTransport.captured.map { request -> String in
                let path = request.url?.path ?? ""
                let tail = ["/git/ref/heads/main", "/git/refs/heads/main", "/git/commits", "/git/blobs", "/git/trees"].first { path.hasSuffix($0) }
                return "\(request.httpMethod ?? "") \(tail ?? (path.contains("/git/commits/") ? "/git/commits/<sha>" : path))"
            }
            let day = ["GET /git/commits/<sha>", "POST /git/blobs", "POST /git/trees", "POST /git/commits", "PATCH /git/refs/heads/main"]
            XCTAssertEqual(shape, ["GET /git/ref/heads/main"] + day + day + day)
            let trees = try GitHubMockTransport.captured
                .filter { $0.httpMethod == "POST" && ($0.url?.path.hasSuffix("/git/trees") ?? false) }
                .map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]) }
                .map { ($0["tree"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String } }
            XCTAssertEqual(trees, days.map { ["\($0)/summary.json"] })
            return GitHubMockTransport.captured.map { request in
                let headers = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
                return "\(request.httpMethod ?? "") \(request.url?.absoluteString ?? "") [\(headers)] \(String(decoding: request.httpBody ?? Data(), as: UTF8.self))"
            }
        }

        await store.setPendingDays(["2026-05-02"])
        let provider = StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main")
        let before = try await recorded({ GitHubSink(credentialProvider: provider, session: .shared) }, announce: false)
        let off = try await recorded({ sink(agentFiles: false) }, announce: true)

        XCTAssertEqual(off, before)
        XCTAssertEqual(off.count, 6 + 5 + 5, "ref once, then per day: parent commit, blob, tree, commit, ref update")
        XCTAssertFalse(off.contains { $0.contains("/git/trees/") || $0.contains("/git/blobs/") })
        XCTAssertFalse(off.contains { $0.lowercased().contains("weekly") })
        let untouched = await store.days
        XCTAssertEqual(untouched, ["2026-05-02"])
    }
}
