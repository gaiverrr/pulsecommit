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

        XCTAssertEqual(requests("GET", containing: "/git/trees/").count - reads, 3)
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
        XCTAssertTrue(repository.text("README.md")?.contains("2026-05-12 to 2026-05-14") ?? false)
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

    func testForeignFilesAreReplacedAndReportedOnce() async throws {
        repository.commitDirectly(files: [
            "index.json": Data("{\"name\":\"something else\"}".utf8),
            "daily.csv": Data("date,mood\n2026-05-01,fine\n".utf8)
        ])
        let sink = sink()
        try await deliver(sink, "2026-05-13")
        try await deliver(sink, "2026-05-14")

        XCTAssertEqual(csvDates(), ["2026-05-13", "2026-05-14"])
        XCTAssertTrue(repository.text("index.json")?.contains("\"schema_version\": \"1.0\"") ?? false)
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices.count, 2)
        XCTAssertTrue(notices[0].hasPrefix("index.json"))
        XCTAssertTrue(notices[1].hasPrefix("daily.csv"))
        let again = await sink.drainNotices()
        XCTAssertEqual(again, [])
    }

    func testForeignReadmeIsLeftUnchanged() async throws {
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

    func testRepositoryReadmeOutsideTheSubdirIsNotTouched() async throws {
        let own = Data("# My repository\n".utf8)
        repository.commitDirectly(files: ["README.md": own])
        let sink = sink(subdir: "health")
        try await deliver(sink, "2026-05-14")

        XCTAssertEqual(repository.file("README.md"), own)
        XCTAssertTrue(repository.text("health/README.md")?.hasPrefix(AgentReadme.marker) ?? false)
        let notices = await sink.drainNotices()
        XCTAssertEqual(notices, [])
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
            XCTAssertTrue(error.localizedDescription.contains("Nothing was committed"))
        }

        XCTAssertEqual(repository.headSha, head)
        XCTAssertEqual(requests("POST", containing: "/git/commits").count, commits)
        XCTAssertEqual(requests("POST", containing: "/git/blobs").count, 5)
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
            readme: repository.file("README.md")
        )
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("\(day)T22:30:12Z").addingTimeInterval(86_400),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        snap.summaries = ["steps": SummaryFragment(metrics: ["total": .int(5)], unit: "count")]
        let output = try! AgentFilesBuilder().build(snapshot: snap, state: AgentFilesState.load(existingIndex).state)
        var files: [String: Data] = ["\(day)/summary.json": Data("{}".utf8)]
        for file in output.files { files[file.path] = file.data }
        repository.commitDirectly(files: files)
    }
}
