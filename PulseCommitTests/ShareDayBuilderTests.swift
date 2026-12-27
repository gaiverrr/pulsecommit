import XCTest
import HealthCore
@testable import PulseCommit

private struct ShareStubCategory: HealthCategory {
    let id: String
    var displayName: String { id }
    var fails = false

    func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        if fails { throw NSError(domain: "share-test", code: 1) }
        return [QuantitySampleDTO(
            categoryID: id,
            startDate: from.addingTimeInterval(3600),
            endDate: from.addingTimeInterval(3660),
            value: 4321,
            unit: "count",
            sourceName: "Synthetic Phone",
            sourceBundleID: "com.example.synthetic"
        )]
    }

    func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        SummaryFragment(metrics: ["count": .int(samples.count)], unit: "count")
    }
}

private actor RecordingSinkStorage {
    private(set) var files: [[FileEntry]] = []
    func append(_ entry: [FileEntry]) { files.append(entry) }
}

private struct RecordingSink: Sink {
    let id = "github"
    let storage = RecordingSinkStorage()

    func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        await storage.append(files)
        return .success(reference: "ref", url: nil)
    }
}

private actor CallLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool]
    init(_ values: [Bool]) { self.values = values }
    func next() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return values.count > 1 ? values.removeFirst() : (values.first ?? true)
    }
}

final class ShareDayBuilderTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T15:30:00Z")!

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func makePipeline(_ categories: [any HealthCategory] = [
        ShareStubCategory(id: "steps"), ShareStubCategory(id: "sleep")
    ]) -> SnapshotPipeline {
        let fixed = now
        return SnapshotPipeline(
            registry: CategoryRegistry(categories: categories),
            timezone: utc,
            deviceName: "Synthetic Phone",
            appVersion: "1.2.0",
            clock: { fixed }
        )
    }

    private func makeBuilder(
        pipeline: SnapshotPipeline? = nil,
        historyValidator: @escaping Orchestrator.HistoryValidator = { _, _, _ in },
        isProtectedDataAvailable: @escaping @Sendable () async -> Bool = { true }
    ) -> ShareDayBuilder {
        let fixed = now
        return ShareDayBuilder(
            pipeline: pipeline ?? makePipeline(),
            historyValidator: historyValidator,
            isProtectedDataAvailable: isProtectedDataAvailable,
            clock: { fixed }
        )
    }

    func test_windowsMatchExportModes() throws {
        let builder = makeBuilder()
        let resolver = ExportWindowResolver(timezone: utc)

        let today = try builder.window(for: .today, now: now)
        XCTAssertEqual(resolver.resolve(mode: .todayLive, cursor: nil, now: now), .proceed(from: today.from, to: today.to))

        let yesterday = try builder.window(for: .yesterday, now: now)
        XCTAssertEqual(resolver.resolve(mode: .lastDayOnly, cursor: nil, now: now), .proceed(from: yesterday.from, to: yesterday.to))

        let past = try builder.window(for: .day("2026-03-05"), now: now)
        XCTAssertEqual(past.from, date("2026-03-05T00:00:00Z"))
        XCTAssertEqual(past.to, date("2026-03-06T00:00:00Z"))

        let historyToday = try builder.window(for: .day("2026-03-10"), now: now)
        XCTAssertEqual(historyToday.from, today.from)
        XCTAssertEqual(historyToday.to, now)
    }

    func test_windowRejectsFutureAndMalformedDays() {
        let builder = makeBuilder()
        for key in ["2026-03-11", "2026-3-5", "not-a-day", "2026-02-30", ""] {
            XCTAssertThrowsError(try builder.window(for: .day(key), now: now), key) { error in
                XCTAssertEqual(error as? ShareDayError, .invalidDay)
            }
        }
    }

    func test_filesAreByteIdenticalToWhatAnExportDelivers() async throws {
        let pipeline = makePipeline()
        let sink = RecordingSink()
        let history = try await MainActor.run { try HistoryStore.inMemory() }
        let fixed = now
        let orchestrator = Orchestrator(
            windowResolver: ExportWindowResolver(timezone: utc),
            pipeline: pipeline,
            sinks: [sink],
            historyStore: history,
            clock: { fixed }
        )
        let categories: Set<String> = ["steps", "sleep"]

        for (mode, target) in [
            (ExportRequest.Mode.lastDayOnly, ShareDayTarget.yesterday),
            (.todayLive, .today),
            (.range(from: date("2026-03-05T12:00:00Z"), to: date("2026-03-05T12:00:00Z")), .day("2026-03-05"))
        ] {
            let before = await sink.storage.files.count
            let status = await orchestrator.run(
                ExportRequest(mode: mode, enabledCategoryIds: categories, enabledSinkIds: ["github"])
            )
            XCTAssertEqual(status, .success)
            let delivered = await sink.storage.files
            XCTAssertEqual(delivered.count, before + 1)
            let exported = try XCTUnwrap(delivered.last)

            let payload = try await makeBuilder(pipeline: pipeline).build(target, enabledCategoryIds: categories)

            XCTAssertEqual(payload.files.map(\.path), exported.map(\.path))
            XCTAssertEqual(payload.files.map(\.data), exported.map(\.data))
            XCTAssertFalse(payload.files.isEmpty)
        }
    }

    func test_payloadNamesAndMarkdownComeFromTheExportFiles() async throws {
        let payload = try await makeBuilder().build(.yesterday, enabledCategoryIds: ["steps"])

        XCTAssertEqual(payload.dayKey, "2026-03-09")
        XCTAssertEqual(payload.zipFilename, "pulse-commit-2026-03-09.zip")
        XCTAssertEqual(payload.summaryFilename, "pulse-commit-2026-03-09-summary.md")
        let summary = try XCTUnwrap(payload.files.first { $0.path == "2026-03-09/summary.md" })
        XCTAssertEqual(payload.summaryMarkdownData, summary.data)

        let markdown = String(decoding: summary.data, as: UTF8.self)
        XCTAssertTrue(markdown.hasPrefix("🫀 *Pulse Commit · 2026-03-09*"), markdown)
        XCTAssertFalse(markdown.contains("\\"), "plain Markdown carries no Telegram MarkdownV2 escapes")
        XCTAssertFalse(markdown.contains("```"), "the Telegram monospace report is not used")

        let zip = try await payload.zipData()
        XCTAssertEqual(Array(zip.prefix(2)), Array("PK".utf8))
    }

    func test_lockedDeviceStopsBeforeReadingHealth() async {
        let log = CallLog()
        let builder = makeBuilder(
            historyValidator: { _, _, _ in await log.add("validate") },
            isProtectedDataAvailable: { false }
        )
        await assertBuild(builder, throws: .deviceLocked)
        let entries = await log.entries
        XCTAssertTrue(entries.isEmpty)
    }

    func test_lockDuringBuildStopsTheShare() async {
        let flag = Flag([true, false])
        let builder = makeBuilder(isProtectedDataAvailable: { flag.next() })
        await assertBuild(builder, throws: .deviceLocked)
    }

    func test_emptyAndUnknownCategoriesAreRejected() async {
        await assertBuild(makeBuilder(), categories: [], throws: .noCategories)
        await assertBuild(makeBuilder(), categories: ["steps", "zzz", "aaa"], throws: .unknownCategories(["aaa", "zzz"]))
    }

    func test_limitedHistoryStopsTheShareLikeAnExport() async {
        let log = CallLog()
        let builder = makeBuilder(historyValidator: { from, to, ids in
            await log.add("validate")
            throw HealthHistoryCoverageError.limitedHistory
        })
        await assertBuild(builder, throws: .coverage(.limitedHistory))
        let entries = await log.entries
        XCTAssertEqual(entries, ["validate"])
        XCTAssertEqual(
            ShareDayError.coverage(.limitedHistory).errorDescription,
            "Health history does not cover this day for an enabled category. Nothing was shared. Allow Full History in Health settings or turn that category off."
        )
        XCTAssertEqual(
            ShareDayError.coverage(.checkFailed).errorDescription,
            "Health history access couldn't be verified. Nothing was shared. Try again, or allow Full History in Health settings."
        )
        for error in [ShareDayError.coverage(.limitedHistory), .coverage(.checkFailed)] {
            XCTAssertFalse(error.errorDescription!.contains("range"), "a single-day share has no range to choose")
        }
    }

    func test_unexpectedValidatorErrorBecomesCheckFailed() async {
        let builder = makeBuilder(historyValidator: { _, _, _ in throw NSError(domain: "x", code: 2) })
        await assertBuild(builder, throws: .coverage(.checkFailed))
    }

    func test_historyIsValidatedBeforeAndAfterThePipelineWithTheExportWindow() async throws {
        let log = CallLog()
        let builder = makeBuilder(historyValidator: { from, to, ids in
            await log.add("\(from.timeIntervalSince1970)-\(to.timeIntervalSince1970)-\(ids.sorted().joined(separator: ","))")
        })
        _ = try await builder.build(.yesterday, enabledCategoryIds: ["steps"])
        let expected = "\(date("2026-03-09T00:00:00Z").timeIntervalSince1970)-\(date("2026-03-10T00:00:00Z").timeIntervalSince1970)-steps"
        let entries = await log.entries
        XCTAssertEqual(entries, [expected, expected])
    }

    func test_limitedHistoryFoundAfterThePipelineStopsTheShare() async {
        let flag = Flag([true, false])
        let builder = makeBuilder(historyValidator: { _, _, _ in
            if !flag.next() { throw HealthHistoryCoverageError.limitedHistory }
        })
        await assertBuild(builder, throws: .coverage(.limitedHistory))
    }

    func test_fullyUnreadableDayIsNotShared() async {
        let pipeline = makePipeline([ShareStubCategory(id: "steps", fails: true)])
        await assertBuild(makeBuilder(pipeline: pipeline), throws: .healthUnreadable)
    }

    func test_partlyUnreadableDayIsSharedWithoutTheUnreadableCategory() async throws {
        let pipeline = makePipeline([
            ShareStubCategory(id: "steps"), ShareStubCategory(id: "sleep", fails: true)
        ])
        let payload = try await makeBuilder(pipeline: pipeline).build(.yesterday, enabledCategoryIds: ["steps", "sleep"])
        XCTAssertTrue(payload.files.contains { $0.path == "2026-03-09/samples/steps.json" })
        XCTAssertFalse(payload.files.contains { $0.path == "2026-03-09/samples/sleep.json" })
    }

    func test_cancelledBuildThrowsCancellationInsteadOfAFailureMessage() async {
        let builder = makeBuilder()
        let task = Task { () -> Error? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await builder.build(.yesterday, enabledCategoryIds: ["steps"])
                return nil
            } catch {
                return error
            }
        }
        let error = await task.value
        XCTAssertTrue(error is CancellationError, String(describing: error))
    }

    private func assertBuild(
        _ builder: ShareDayBuilder,
        categories: Set<String> = ["steps"],
        throws expected: ShareDayError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await builder.build(.yesterday, enabledCategoryIds: categories)
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ShareDayError, expected, file: file, line: line)
        }
    }
}
