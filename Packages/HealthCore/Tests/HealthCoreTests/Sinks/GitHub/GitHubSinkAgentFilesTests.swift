import XCTest
@testable import HealthCore

final class GitHubSinkAgentFilesTests: XCTestCase {
    private var repository: FakeGitHubRepository!

    override func setUp() {
        super.setUp()
        GitHubMockTransport.register()
        repository = FakeGitHubRepository()
        repository.install()
    }

    override func tearDown() {
        GitHubMockTransport.unregister()
        super.tearDown()
    }

    private func provider(subdir: String = "") -> StaticCredentialProvider {
        StaticCredentialProvider(token: "ghp_test", owner: "alice", repo: "health", branch: "main", subdir: subdir)
    }

    private func sink(subdir: String = "", agentFiles: Bool = true) -> GitHubSink {
        GitHubSink(credentialProvider: provider(subdir: subdir), session: .shared, agentFiles: agentFiles)
    }

    private func snapshot(_ day: String, steps: Int = 1000) -> DailySnapshot {
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("\(day)T22:30:12Z").addingTimeInterval(86_400),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        snap.summaries = ["steps": SummaryFragment(metrics: ["total": .int(steps)], unit: "count")]
        return snap
    }

    private func dayFiles(_ day: String) -> [FileEntry] {
        [FileEntry(path: "\(day)/summary.json", data: Data("{\"day\":\"\(day)\"}".utf8))]
    }

    @discardableResult
    private func deliver(_ sink: GitHubSink, _ day: String, steps: Int = 1000) async throws -> SinkResult {
        try await sink.deliver(snapshot: snapshot(day, steps: steps), files: dayFiles(day))
    }

    private func requests(_ method: String, containing fragment: String) -> [URLRequest] {
        GitHubMockTransport.captured.filter {
            $0.httpMethod == method && ($0.url?.path.contains(fragment) ?? false)
        }
    }

    private func csvDates(_ path: String = "daily.csv") -> [String] {
        (repository.text(path) ?? "")
            .components(separatedBy: "\r\n")
            .dropFirst()
            .filter { !$0.isEmpty }
            .map { String($0.prefix(10)) }
    }

    func testOffByDefaultWritesOnlyDayFiles() async throws {
        let plain = GitHubSink(credentialProvider: provider(), session: .shared)
        _ = try await plain.deliver(snapshot: snapshot("2026-05-14"), files: dayFiles("2026-05-14"))

        XCTAssertNotNil(repository.file("2026-05-14/summary.json"))
        XCTAssertNil(repository.file("index.json"))
        XCTAssertEqual(requests("GET", containing: "/git/trees/").count, 0)
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0)
    }

    func testFirstExportCommitsRootFilesWithTheDayFolder() async throws {
        let before = repository.headSha
        try await deliver(sink(), "2026-05-14")

        XCTAssertNotNil(repository.file("2026-05-14/summary.json"))
        XCTAssertNotNil(repository.file("latest.json"))
        XCTAssertNotNil(repository.file("index.json"))
        XCTAssertEqual(csvDates(), ["2026-05-14"])
        XCTAssertTrue(repository.text("README.md")?.hasPrefix(AgentReadme.marker) ?? false)
        XCTAssertNotEqual(repository.headSha, before)
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, 1)
        XCTAssertEqual(requests("GET", containing: "/git/trees/").count, 1)
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0)
    }

    func testSubdirHoldsTheRootFiles() async throws {
        try await deliver(sink(subdir: "/health/data/"), "2026-05-14")

        XCTAssertNil(repository.file("index.json"))
        XCTAssertNotNil(repository.file("health/data/index.json"))
        XCTAssertNotNil(repository.file("health/data/latest.json"))
        XCTAssertNotNil(repository.file("health/data/README.md"))
        XCTAssertEqual(csvDates("health/data/daily.csv"), ["2026-05-14"])
    }

    func testSubdirIsWalkedOnTheSecondRun() async throws {
        try await deliver(sink(subdir: "health/data"), "2026-05-13")
        let reads = requests("GET", containing: "/git/trees/").count
        try await deliver(sink(subdir: "health/data"), "2026-05-14")

        XCTAssertEqual(requests("GET", containing: "/git/trees/").count - reads, 3 + 1, "two subdir segments, the export folder and weekly/")
        XCTAssertEqual(csvDates("health/data/daily.csv"), ["2026-05-13", "2026-05-14"])
    }

    func testMultiDayRunReadsTheRepositoryOnce() async throws {
        let sink = sink()
        try await deliver(sink, "2026-05-12")
        try await deliver(sink, "2026-05-13")
        try await deliver(sink, "2026-05-14")

        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-14"])
        XCTAssertEqual(requests("GET", containing: "/git/trees/").count, 1)
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0)
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, 3)
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-14\"") ?? false)
    }

    func testNextRunMergesWithFilesInTheRepository() async throws {
        try await deliver(sink(), "2026-05-12")
        try await deliver(sink(), "2026-05-14")
        try await deliver(sink(), "2026-05-13")

        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-14"])
        let index = try XCTUnwrap(repository.text("index.json"))
        XCTAssertEqual(index.components(separatedBy: "\"date\":").count - 1, 3)
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-14\"") ?? false)
        XCTAssertTrue(repository.text("README.md")?.contains("Day folders: 3, first 2026-05-12, last 2026-05-14. Listed in index.json: 3, in daily.csv: 3.") ?? false)
    }

    func testReRunGivesTheSameBytes() async throws {
        try await deliver(sink(), "2026-05-13")
        try await deliver(sink(), "2026-05-14")
        let names = ["latest.json", "index.json", "daily.csv", "README.md"]
        let first = names.map { repository.file($0) }

        try await deliver(sink(), "2026-05-14")

        XCTAssertEqual(names.map { repository.file($0) }, first)
    }

    func testReExportReplacesTheRowForThatDay() async throws {
        try await deliver(sink(), "2026-05-13", steps: 100)
        try await deliver(sink(), "2026-05-14", steps: 200)
        try await deliver(sink(), "2026-05-13", steps: 300)

        let csv = try XCTUnwrap(repository.text("daily.csv"))
        XCTAssertTrue(csv.contains("2026-05-13,false,300,"))
        XCTAssertFalse(csv.contains("2026-05-13,false,100,"))
        XCTAssertTrue(csv.contains("2026-05-14,false,200,"))
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-14\"") ?? false)
    }

    func testLatestStaysWhenNewerDayFolderExistsWithoutAnIndex() async throws {
        repository.commitDirectly(files: ["2026-05-20/summary.json": Data("{}".utf8)])
        try await deliver(sink(), "2026-05-14")

        XCTAssertNil(repository.file("latest.json"))
        XCTAssertEqual(csvDates(), ["2026-05-14"])
    }

    private func assertStops(
        _ sink: GitHubSink,
        _ day: String,
        _ expected: AgentFilesError,
        line: UInt = #line
    ) async {
        let head = repository.headSha
        let posts = requests("POST", containing: "/git/").count
        do {
            try await deliver(sink, day)
            XCTFail("expected the run to stop", line: line)
        } catch {
            XCTAssertEqual(error as? AgentFilesError, expected, line: line)
        }
        XCTAssertEqual(repository.headSha, head, line: line)
        XCTAssertEqual(requests("POST", containing: "/git/").count, posts, "nothing may be uploaded", line: line)
    }

    func testForeignIndexStopsTheRunAndIsLeftUnchanged() async throws {
        let foreign = Data("{\"name\":\"something else\"}".utf8)
        repository.commitDirectly(files: ["index.json": foreign])
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "index.json"))
        XCTAssertEqual(repository.file("index.json"), foreign)
        XCTAssertNil(repository.file("2026-05-14/summary.json"))
        XCTAssertNil(repository.file("daily.csv"))
    }

    func testForeignCSVStopsTheRunAndIsLeftUnchanged() async throws {
        let foreign = Data("date,mood\n2026-05-01,fine\n".utf8)
        repository.commitDirectly(files: ["daily.csv": foreign])
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "daily.csv"))
        XCTAssertEqual(repository.file("daily.csv"), foreign)
    }

    func testForeignLatestStopsTheRunAndIsLeftUnchanged() async throws {
        let foreign = Data("{\"version\":\"2026.5\"}".utf8)
        repository.commitDirectly(files: ["latest.json": foreign])
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "latest.json"))
        XCTAssertEqual(repository.file("latest.json"), foreign)
    }

    func testForeignFileInsideTheSubdirOnlyCountsThere() async throws {
        repository.commitDirectly(files: ["index.json": Data("[]".utf8)])
        try await deliver(sink(subdir: "health"), "2026-05-14")
        XCTAssertEqual(repository.text("index.json"), "[]")
        XCTAssertNotNil(repository.file("health/index.json"))
    }

    func testCaseVariantsOfTheThreeNamesStopTheRun() async throws {
        repository.commitDirectly(files: ["Daily.CSV": Data("a,b\n".utf8)])
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "Daily.CSV"))
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0)
    }

    func testAFolderNamedLikeAnAgentFileStopsTheRun() async throws {
        repository.commitDirectly(files: ["index.json/notes.txt": Data("x".utf8)])
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "index.json"))
    }

    func testOversizedFileIsForeignWithoutBeingDownloaded() async throws {
        repository.commitDirectly(files: ["daily.csv": Data("x".utf8)])
        repository.sizeOverrides = ["daily.csv": 64 * 1024 * 1024]
        await assertStops(sink(), "2026-05-14", .foreignFile(name: "daily.csv"))
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0)
    }

    func testFileFromAnotherMajorVersionStopsTheRun() async throws {
        let newer = Data("{\"schema_version\":\"2.0\",\"days\":[]}".utf8)
        repository.commitDirectly(files: ["index.json": newer])
        await assertStops(sink(), "2026-05-14", .unsupportedVersion(name: "index.json", version: "2.0"))
        XCTAssertEqual(repository.file("index.json"), newer)
    }

    func testSupersetFilesFromANewerMinorVersionAreMergedNotWiped() async throws {
        try await deliver(sink(), "2026-05-13")
        let csv = try XCTUnwrap(repository.text("daily.csv")).components(separatedBy: "\r\n")
        let newerCSV = [csv[0] + ",mood_score", csv[1] + ",7", ""].joined(separator: "\r\n")
        let newerIndex = try XCTUnwrap(repository.text("index.json"))
            .replacingOccurrences(of: "\"schema_version\": \"1.0\"", with: "\"schema_version\": \"1.3\"")
            .replacingOccurrences(of: "\"workouts\":0}", with: "\"workouts\":0,\"zones\":[1,2]}")
        repository.commitDirectly(files: ["daily.csv": Data(newerCSV.utf8), "index.json": Data(newerIndex.utf8)])

        let sink = sink()
        try await deliver(sink, "2026-05-14")

        let merged = try XCTUnwrap(repository.text("daily.csv")).components(separatedBy: "\r\n")
        XCTAssertEqual(merged[0], csv[0] + ",mood_score")
        XCTAssertEqual(merged[1], csv[1] + ",7")
        XCTAssertTrue(merged[2].hasPrefix("2026-05-14,false,1000,"))
        XCTAssertTrue(merged[2].hasSuffix(",,"))
        XCTAssertEqual(merged[2].split(separator: ",", omittingEmptySubsequences: false).count, DailyCSVFile.columns.count + 1)
        let index = try XCTUnwrap(repository.text("index.json"))
        XCTAssertTrue(index.contains("\"schema_version\": \"1.3\""))
        XCTAssertTrue(index.contains("\"date\":\"2026-05-13\",\"partial\":false,\"timezone\":\"UTC\",\"workouts\":0,\"zones\":[1,2]}"))
        XCTAssertTrue(index.contains("\"date\":\"2026-05-14\""))
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [])
    }

    func testRowsWithoutAValidDateAreLeftOutAndReportedOnce() async throws {
        try await deliver(sink(), "2026-05-13")
        let csv = try XCTUnwrap(repository.text("daily.csv"))
        repository.commitDirectly(files: ["daily.csv": Data((csv + "someday,false\r\n").utf8)])

        let sink = sink()
        try await deliver(sink, "2026-05-14")
        try await deliver(sink, "2026-05-15")

        XCTAssertEqual(csvDates(), ["2026-05-13", "2026-05-14", "2026-05-15"])
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].hasPrefix("daily.csv: 1 row with a missing, invalid or repeated date was left out."))
        let again = await sink.drainNotices()
        XCTAssertEqual(again, [])
    }

    func testUserReadmeIsLeftUnchanged() async throws {
        let own = Data("# My repository\n".utf8)
        repository.commitDirectly(files: ["README.md": own])
        let sink = sink()
        try await deliver(sink, "2026-05-14")

        XCTAssertEqual(repository.file("README.md"), own)
        XCTAssertNotNil(repository.file("index.json"))
        try await deliver(sink, "2026-05-15")
        XCTAssertEqual(repository.file("README.md"), own)
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [])
    }

    func testUserReadmeUnderAnotherNameKeepsTheAppFromAddingItsOwn() async throws {
        for name in ["readme.md", "README.rst", "README", "Readme.MD"] {
            GitHubMockTransport.register()
            repository = FakeGitHubRepository()
            repository.install()
            repository.commitDirectly(files: [name: Data("mine".utf8)])
            try await deliver(sink(), "2026-05-14")
            XCTAssertEqual(repository.text(name), "mine", name)
            if name != "README.md" { XCTAssertNil(repository.file("README.md"), name) }
            XCTAssertNotNil(repository.file("index.json"), name)
        }
    }

    func testRepositoryReadmeOutsideTheSubdirIsNotTouched() async throws {
        let own = Data("# My repository\n".utf8)
        repository.commitDirectly(files: ["README.md": own])
        let sink = sink(subdir: "health")
        try await deliver(sink, "2026-05-14")

        XCTAssertEqual(repository.file("README.md"), own)
        XCTAssertTrue(repository.text("health/README.md")?.hasPrefix(AgentReadme.marker) ?? false)
    }

    func testStaleLatestIsRemovedInTheSameCommit() async throws {
        try await deliver(sink(), "2026-05-10")
        try await deliver(sink(agentFiles: false), "2026-05-15")
        try await deliver(sink(agentFiles: false), "2026-05-20")
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-10\"") ?? false)
        let commits = requests("POST", containing: "/git/commits").count

        try await deliver(sink(), "2026-05-15")

        XCTAssertNil(repository.file("latest.json"))
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, commits + 1)
        XCTAssertEqual(csvDates(), ["2026-05-10", "2026-05-15"])
        XCTAssertNotNil(repository.file("2026-05-20/summary.json"))
        XCTAssertTrue(repository.text("README.md")?.contains("Day folders: 3, first 2026-05-10, last 2026-05-20. Listed in index.json: 2, in daily.csv: 2.") ?? false)

        try await deliver(sink(), "2026-05-20")
        XCTAssertTrue(repository.text("latest.json")?.contains("\"date\" : \"2026-05-20\"") ?? false)
    }

    func testSecondRunReadsTheFourFilesOnce() async throws {
        try await deliver(sink(), "2026-05-13")
        let trees = requests("GET", containing: "/git/trees/").count
        let sink = sink()
        try await deliver(sink, "2026-05-14")
        try await deliver(sink, "2026-05-15")
        XCTAssertEqual(requests("GET", containing: "/git/trees/").count - trees, 2, "export root and weekly/")
        XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 4 + 2)
    }

    func testFirstExportIntoAnEmptyRepository() async throws {
        for subdir in ["", "health/data"] {
            GitHubMockTransport.register()
            repository = FakeGitHubRepository(empty: true)
            repository.install()
            let prefix = subdir.isEmpty ? "" : subdir + "/"
            let sink = sink(subdir: subdir)
            let day = "2026-05-14"
            _ = try await sink.deliver(snapshot: snapshot(day), files: [
                FileEntry(path: "\(day)/summary.json", data: Data("{}".utf8)),
                FileEntry(path: "\(day)/summary.md", data: Data("# day".utf8))
            ])

            XCTAssertEqual(requests("PUT", containing: "/contents/").count, 1, subdir)
            XCTAssertEqual(repository.text("\(prefix)\(day)/summary.md"), "# day", subdir)
            XCTAssertNotNil(repository.file("\(prefix)\(day)/summary.json"), subdir)
            for name in ["latest.json", "index.json", "daily.csv", "README.md"] {
                XCTAssertNotNil(repository.file(prefix + name), "\(subdir) \(name)")
            }
            XCTAssertEqual(csvDates(prefix + "daily.csv"), [day], subdir)
            XCTAssertEqual(requests("POST", containing: "/git/commits").count, 1, subdir)
            XCTAssertEqual(requests("GET", containing: "/git/blobs/").count, 0, subdir)

            let reads = requests("GET", containing: "/git/trees/").count
            try await deliver(sink, "2026-05-15")
            XCTAssertEqual(requests("GET", containing: "/git/trees/").count, reads, subdir)
            XCTAssertEqual(csvDates(prefix + "daily.csv"), [day, "2026-05-15"], subdir)
        }
    }

    func testReadFailureFailsTheRunBeforeAnyCommit() async throws {
        try await deliver(sink(), "2026-05-13")
        let head = repository.headSha
        let commits = requests("POST", containing: "/git/commits").count
        repository.blobReadStatus = 502

        do {
            try await deliver(sink(), "2026-05-14")
            XCTFail("expected a failure")
        } catch let error as AgentFilesError {
            XCTAssertEqual(error, .readFailed(statusCode: 502))
            XCTAssertTrue(error.localizedDescription.contains("This day was not committed"))
        }

        XCTAssertEqual(repository.headSha, head)
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, commits)
        XCTAssertEqual(requests("POST", containing: "/git/blobs").count, 1 + 4 + 2)
        XCTAssertEqual(csvDates(), ["2026-05-13"])
    }

    func testTruncatedListingFailsTheRun() async throws {
        repository.truncatedTrees = true
        do {
            try await deliver(sink(), "2026-05-14")
            XCTFail("expected a failure")
        } catch let error as AgentFilesError {
            XCTAssertEqual(error, .listingTruncated)
        }
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, 0)
    }

    func testNonFastForwardRetryMergesAgainstTheNewParent() async throws {
        let first = sink()
        try await deliver(first, "2026-05-12")

        let other = FakeOtherWriter(repository: repository)
        repository.onNextPatch {
            other.addDay("2026-05-13")
            return nil
        }
        try await deliver(first, "2026-05-14")

        XCTAssertEqual(csvDates(), ["2026-05-12", "2026-05-13", "2026-05-14"])
        XCTAssertNotNil(repository.file("2026-05-13/summary.json"))
    }
}

private struct FakeOtherWriter {
    let repository: FakeGitHubRepository

    func addDay(_ day: String) {
        let existingIndex = AgentFilesExisting(
            index: repository.file("index.json"),
            dailyCSV: repository.file("daily.csv"),
            latest: repository.file("latest.json"),
            readme: repository.file("README.md"),
            dayFolders: ["2026-05-12"]
        )
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("\(day)T22:30:12Z").addingTimeInterval(86_400),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        snap.summaries = ["steps": SummaryFragment(metrics: ["total": .int(5)], unit: "count")]
        let output = try! AgentFilesBuilder().build(snapshot: snap, state: try! AgentFilesState.load(existingIndex).state)
        var files: [String: Data] = ["\(day)/summary.json": Data("{}".utf8)]
        for file in output.files { files[file.path] = file.data }
        repository.commitDirectly(files: files)
    }
}
