import XCTest
import HealthCore
@testable import PulseCommit

private actor OutputGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var entered = 0

    func wait() async {
        entered += 1
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

private struct OutputStubCategory: HealthCategory {
    let id: String
    var displayName: String { id }
    var gate: OutputGate?
    var onFetch: (@Sendable () async -> Void)?

    func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        await gate?.wait()
        await onFetch?()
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

private actor OutputSinkStorage {
    private(set) var files: [[FileEntry]] = []
    func append(_ entry: [FileEntry]) { files.append(entry) }
}

private struct OutputRecordingSink: Sink {
    let id = "github"
    let storage = OutputSinkStorage()

    func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
        await storage.append(files)
        return .success(reference: "ref", url: nil)
    }
}

private final class OutputFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool]
    init(_ values: [Bool]) { self.values = values }
    func next() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return values.count > 1 ? values.removeFirst() : (values.first ?? true)
    }
}

@MainActor
final class ShortcutsOutputRunnerTests: XCTestCase {
    private final class Counter { var orchestrators = 0 }

    private let utc = TimeZone(identifier: "UTC")!
    private let now = ISO8601DateFormatter().date(from: "2026-03-10T15:30:00Z")!
    private var defaults: UserDefaults!
    private var counter: Counter!

    override func setUp() {
        super.setUp()
        let suite = "ShortcutsOutputRunnerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        counter = Counter()
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }

    private func makePipeline(_ categories: [any HealthCategory]? = nil) -> SnapshotPipeline {
        let fixed = now
        return SnapshotPipeline(
            registry: CategoryRegistry(categories: categories ?? [
                OutputStubCategory(id: "steps"), OutputStubCategory(id: "sleep")
            ]),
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

    private func makeContainer(
        categories: Set<String> = ["steps", "sleep"],
        allowed: Bool = true
    ) throws -> AppContainer {
        let counter = self.counter!
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = categories
        let container = AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: preferences,
            history: try HistoryStore.inMemory(),
            healthStore: HealthStoreClient(),
            registry: CategoryRegistry(categories: [OutputStubCategory(id: "steps"), OutputStubCategory(id: "sleep")]),
            consentStore: HealthExportConsentStore(defaults: defaults),
            orchestratorFactory: { container in
                counter.orchestrators += 1
                return Orchestrator(
                    windowResolver: ExportWindowResolver(),
                    pipeline: SnapshotPipeline(registry: container.registry, timezone: .current, deviceName: "x", appVersion: "x"),
                    sinks: [],
                    historyStore: container.history
                )
            }
        )
        if allowed {
            container.consentStore.acceptShortcutsOutput(ShortcutsOutputConsentScope(enabledCategoryIds: categories))
        }
        return container
    }

    private func run(
        _ target: ShareDayTarget = .yesterday,
        output: ShortcutsOutputKind = .summaryJSON,
        container: AppContainer,
        builder: ShareDayBuilder? = nil,
        deadlineNanoseconds: UInt64 = 10_000_000_000,
        isProtectedDataAvailable: @MainActor @escaping () -> Bool = { true }
    ) async throws -> ShortcutsOutputValue {
        let fixed = now
        return try await ShortcutsOutputRunner.run(
            target,
            output: output,
            container: container,
            builder: builder ?? makeBuilder(),
            deadlineNanoseconds: deadlineNanoseconds,
            isProtectedDataAvailable: isProtectedDataAvailable,
            clock: { fixed }
        )
    }

    private func assertRun(
        _ target: ShareDayTarget = .yesterday,
        output: ShortcutsOutputKind = .summaryJSON,
        container: AppContainer,
        builder: ShareDayBuilder? = nil,
        deadlineNanoseconds: UInt64 = 10_000_000_000,
        isProtectedDataAvailable: @MainActor @escaping () -> Bool = { true },
        throws expected: ShortcutsOutputError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await run(
                target,
                output: output,
                container: container,
                builder: builder,
                deadlineNanoseconds: deadlineNanoseconds,
                isProtectedDataAvailable: isProtectedDataAvailable
            )
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ShortcutsOutputError, expected, file: file, line: line)
        }
    }

    private func rows(_ container: AppContainer) throws -> [HistoryEntrySnapshot] {
        try container.history.recentEntries(limit: 10)
    }

    private func message(_ error: ShortcutsOutputError) -> String {
        String(localized: error.localizedStringResource)
    }

    func test_dayParameterResolvesTodayYesterdayAndDate() throws {
        XCTAssertEqual(try ShortcutsOutputRunner.target(day: .today, date: nil, timezone: utc), .today)
        XCTAssertEqual(try ShortcutsOutputRunner.target(day: .yesterday, date: nil, timezone: utc), .yesterday)
        XCTAssertEqual(
            try ShortcutsOutputRunner.target(day: .yesterday, date: date("2026-01-01T00:00:00Z"), timezone: utc),
            .yesterday,
            "a leftover Date value is ignored unless Day is Date"
        )
        XCTAssertEqual(
            try ShortcutsOutputRunner.target(day: .date, date: date("2026-03-05T23:59:59Z"), timezone: utc),
            .day("2026-03-05")
        )
        let tokyo = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        XCTAssertEqual(
            try ShortcutsOutputRunner.target(day: .date, date: date("2026-03-05T23:59:59Z"), timezone: tokyo),
            .day("2026-03-06"),
            "a Shortcuts date carries a time of day; the local calendar day is used"
        )
        XCTAssertThrowsError(try ShortcutsOutputRunner.target(day: .date, date: nil, timezone: utc)) {
            XCTAssertEqual($0 as? ShortcutsOutputError, .invalidDay)
        }
    }

    func test_dateResolvesToTheSameWindowsAsTheExport() async throws {
        let builder = makeBuilder()
        for (target, key) in [
            (ShareDayTarget.today, "2026-03-10"),
            (.yesterday, "2026-03-09"),
            (try ShortcutsOutputRunner.target(day: .date, date: date("2026-03-05T12:00:00Z"), timezone: utc), "2026-03-05"),
            (try ShortcutsOutputRunner.target(day: .date, date: now, timezone: utc), "2026-03-10")
        ] {
            let fresh = try makeContainer()
            _ = try await run(target, container: fresh, builder: builder)
            XCTAssertEqual(try rows(fresh).map(\.daysCovered), [[key]])
        }
    }

    func test_futureDateIsRejectedWithAHistoryRow() async throws {
        let container = try makeContainer()
        let target = try ShortcutsOutputRunner.target(day: .date, date: date("2026-03-11T00:00:01Z"), timezone: utc)

        await assertRun(target, container: container, throws: .invalidDay)

        let row = try XCTUnwrap(try rows(container).first)
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.daysCovered, [])
        XCTAssertEqual(row.errorMessage, "day is not today or an earlier date")
        XCTAssertEqual(message(.invalidDay), "Day must be today or an earlier date. Nothing was returned.")
    }

    func test_everyOutputKindReturnsTheBytesAnExportDelivers() async throws {
        let pipeline = makePipeline()
        let sink = OutputRecordingSink()
        let fixed = now
        let orchestrator = Orchestrator(
            windowResolver: ExportWindowResolver(timezone: utc),
            pipeline: pipeline,
            sinks: [sink],
            historyStore: try HistoryStore.inMemory(),
            clock: { fixed }
        )
        let categories: Set<String> = ["steps", "sleep"]
        let container = try makeContainer(categories: categories)
        let builder = makeBuilder(pipeline: pipeline)

        for (mode, target, key) in [
            (ExportRequest.Mode.lastDayOnly, ShareDayTarget.yesterday, "2026-03-09"),
            (.todayLive, .today, "2026-03-10"),
            (.range(from: date("2026-03-05T12:00:00Z"), to: date("2026-03-05T12:00:00Z")), .day("2026-03-05"), "2026-03-05")
        ] {
            let status = await orchestrator.run(
                ExportRequest(mode: mode, enabledCategoryIds: categories, enabledSinkIds: ["github"])
            )
            XCTAssertEqual(status, .success)
            let delivered = await sink.storage.files
            let exported = try XCTUnwrap(delivered.last)
            let exportedJSON = try XCTUnwrap(exported.first { $0.path == "\(key)/summary.json" })
            let exportedMarkdown = try XCTUnwrap(exported.first { $0.path == "\(key)/summary.md" })

            let json = try await run(target, output: .summaryJSON, container: container, builder: builder)
            XCTAssertEqual(json, .text(String(decoding: exportedJSON.data, as: UTF8.self)))
            guard case .text(let jsonText) = json else { return XCTFail("expected text") }
            XCTAssertEqual(Data(jsonText.utf8), exportedJSON.data)

            let markdown = try await run(target, output: .summaryMarkdown, container: container, builder: builder)
            guard case .text(let markdownText) = markdown else { return XCTFail("expected text") }
            XCTAssertEqual(Data(markdownText.utf8), exportedMarkdown.data)

            try await assertZipEqualAcrossTimestampTick(
                target,
                key: key,
                exported: exported,
                container: container,
                builder: builder
            )
        }
    }

    private func assertZipEqualAcrossTimestampTick(
        _ target: ShareDayTarget,
        key: String,
        exported: [FileEntry],
        container: AppContainer,
        builder: ShareDayBuilder
    ) async throws {
        var zipMatched = false
        for _ in 0..<3 where !zipMatched {
            let zip = try await run(target, output: .zip, container: container, builder: builder)
            let expected = try SnapshotZipBuilder().build(files: exported)
            guard case .file(let data, let filename) = zip else { return XCTFail("expected file") }
            XCTAssertEqual(filename, "pulse-commit-\(key).zip")
            XCTAssertEqual(Array(data.prefix(2)), Array("PK".utf8))
            zipMatched = data == expected
        }
        XCTAssertTrue(zipMatched, "ZIP bytes differ from the archive built from the exported files for \(key)")
    }

    func test_missingConsentFailsWithAMessageNamingTheScreenAndReadsNoHealth() async throws {
        let container = try makeContainer(allowed: false)
        let gate = OutputGate()
        let builder = makeBuilder(pipeline: makePipeline([
            OutputStubCategory(id: "steps", gate: gate), OutputStubCategory(id: "sleep", gate: gate)
        ]))

        for output in ShortcutsOutputKind.allCases {
            await assertRun(output: output, container: container, builder: builder, throws: .consentRequired)
        }

        let entered = await gate.entered
        XCTAssertEqual(entered, 0)
        XCTAssertEqual(
            message(.consentRequired),
            "Shortcuts output is not allowed for your current categories. Open Pulse Commit → Settings → Schedule via Shortcuts → Return data to a shortcut, and allow it. Nothing was returned."
        )
        let recorded = try rows(container)
        XCTAssertEqual(recorded.count, 3)
        XCTAssertEqual(Set(recorded.map(\.status)), [.failed])
        XCTAssertEqual(Set(recorded.compactMap(\.errorKind)), [HistoryErrorKind.consentRequired])
        XCTAssertEqual(
            recorded.first?.errorMessage,
            "Shortcuts output not allowed for the current categories. Allow it in Settings → Schedule via Shortcuts → Return data to a shortcut."
        )
    }

    func test_exportDestinationConsentDoesNotAllowShortcutsOutput() async throws {
        let container = try makeContainer(allowed: false)
        container.consentStore.acceptShareDay(ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        container.consentStore.accept(HealthExportConsentScope(
            destination: .telegram(chatID: "chat", messageThreadID: nil),
            enabledCategoryIds: ["steps", "sleep"]
        ))
        await assertRun(container: container, throws: .consentRequired)
    }

    func test_categoryChangeResetsConsent() async throws {
        let container = try makeContainer()
        _ = try await run(container: container)

        container.preferences.enabledCategoryIds = ["steps"]
        await assertRun(container: container, throws: .consentRequired)

        container.preferences.enabledCategoryIds = ["steps", "sleep"]
        await assertRun(container: container, throws: .consentRequired)
    }

    func test_resetAllDataResetsConsent() async throws {
        let container = try makeContainer()
        container.preferences.reset()
        container.preferences.enabledCategoryIds = ["steps", "sleep"]
        await assertRun(container: container, throws: .consentRequired)
    }

    func test_categoryChangeDuringTheBuildReturnsNothing() async throws {
        let container = try makeContainer()
        let preferences = container.preferences
        let builder = makeBuilder(pipeline: makePipeline([
            OutputStubCategory(id: "steps", onFetch: {
                await MainActor.run { preferences.enabledCategoryIds = ["steps"] }
            }),
            OutputStubCategory(id: "sleep")
        ]))

        await assertRun(container: container, builder: builder, throws: .categoriesChanged)

        let row = try XCTUnwrap(try rows(container).first)
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.errorMessage, "categories changed while the day was being built; nothing was returned")
    }

    func test_consentRevokedDuringTheBuildReturnsNothing() async throws {
        let container = try makeContainer()
        let store = container.consentStore
        let builder = makeBuilder(pipeline: makePipeline([
            OutputStubCategory(id: "steps", onFetch: { store.revokeShortcutsOutput() }),
            OutputStubCategory(id: "sleep")
        ]))
        await assertRun(container: container, builder: builder, throws: .consentRequired)
        XCTAssertEqual(try rows(container).count, 1)
    }

    func test_lockedDeviceFailsLikeAnExport() async throws {
        let container = try makeContainer()
        await assertRun(
            container: container,
            builder: makeBuilder(isProtectedDataAvailable: { false }),
            throws: .deviceLocked
        )
        let row = try XCTUnwrap(try rows(container).first)
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(row.errorKind, HistoryErrorKind.deviceLocked)
        XCTAssertEqual(row.errorMessage, "device locked: HealthKit data is protected and unavailable")
        XCTAssertEqual(row.sinks, ["shortcuts:summary.json"])
        XCTAssertEqual(
            message(.deviceLocked),
            "iPhone is locked, so Health data is protected. Unlock it and run the shortcut again. Nothing was returned."
        )
    }

    func test_lockDuringTheBuildOrRightBeforeTheReturnFails() async throws {
        let container = try makeContainer()
        let flag = OutputFlag([true, false])
        await assertRun(
            container: container,
            builder: makeBuilder(isProtectedDataAvailable: { flag.next() }),
            throws: .deviceLocked
        )
        await assertRun(container: container, isProtectedDataAvailable: { false }, throws: .deviceLocked)
        let recorded = try rows(container)
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(Set(recorded.compactMap(\.errorKind)), [HistoryErrorKind.deviceLocked])
    }

    func test_limitedHistoryFailsWithTheExportText() async throws {
        let container = try makeContainer()
        await assertRun(
            container: container,
            builder: makeBuilder(historyValidator: { _, _, _ in throw HealthHistoryCoverageError.limitedHistory }),
            throws: .limitedHealthHistory
        )
        await assertRun(
            container: container,
            builder: makeBuilder(historyValidator: { _, _, _ in throw NSError(domain: "x", code: 1) }),
            throws: .healthHistoryCheckFailed
        )
        let recorded = try rows(container)
        XCTAssertEqual(
            Set(recorded.compactMap(\.errorKind)),
            [HistoryErrorKind.limitedHealthHistory, HistoryErrorKind.healthHistoryCheckFailed]
        )
        XCTAssertEqual(
            Set(recorded.compactMap(\.errorMessage)),
            [HealthHistoryCoverageError.limitedHistory.userMessage, HealthHistoryCoverageError.checkFailed.userMessage]
        )
        XCTAssertEqual(message(.limitedHealthHistory), HealthHistoryCoverageError.limitedHistory.userMessage)
        XCTAssertEqual(
            message(.limitedHealthHistory),
            String(localized: IntentError.limitedHealthHistory(HealthHistoryCoverageError.limitedHistory.userMessage).localizedStringResource)
        )
    }

    func test_noCategoriesFailsWithTheExportText() async throws {
        let container = try makeContainer(categories: [], allowed: false)
        await assertRun(container: container, throws: .noCategoriesEnabled)
        XCTAssertEqual(
            message(.noCategoriesEnabled),
            String(localized: IntentError.noCategoriesEnabled.localizedStringResource)
        )
        let row = try XCTUnwrap(try rows(container).first)
        XCTAssertEqual(row.errorMessage, "no enabled categories")
        XCTAssertNil(row.errorKind)
    }

    func test_successAddsOneHistoryRowNamingShortcutsAndTheOutputKind() async throws {
        let container = try makeContainer()

        for (output, sink, label, summary) in [
            (ShortcutsOutputKind.summaryJSON, "shortcuts:summary.json", "Shortcuts · summary.json", "returned summary.json for 2026-03-09 to Shortcuts"),
            (.summaryMarkdown, "shortcuts:summary.md", "Shortcuts · summary.md", "returned summary.md for 2026-03-09 to Shortcuts"),
            (.zip, "shortcuts:zip", "Shortcuts · ZIP", "returned ZIP for 2026-03-09 to Shortcuts")
        ] {
            let before = try rows(container).count
            _ = try await run(output: output, container: container)
            let recorded = try rows(container)
            XCTAssertEqual(recorded.count, before + 1)
            let row = try XCTUnwrap(recorded.first { $0.sinks == [sink] })
            XCTAssertEqual(row.status, .success)
            XCTAssertEqual(row.daysCovered, ["2026-03-09"])
            XCTAssertNil(row.errorMessage)
            XCTAssertNil(row.errorKind)
            XCTAssertNil(row.githubCommitSha)
            XCTAssertNil(row.telegramMessageReference)
            XCTAssertNil(row.webhookReference)
            XCTAssertEqual(row.shortcutsOutput, output)
            XCTAssertEqual(row.sinkDisplayNames, [label])
            let model = HistoryRowModel.from(snapshot: row)
            XCTAssertEqual(model.summary, summary)
            XCTAssertEqual(model.sinkBadges, [.init(label: label, ok: true, kind: "shortcuts")])
        }
    }

    func test_runsLeaveTheCursorRatingCounterAndOrchestratorUntouched() async throws {
        let container = try makeContainer()
        let cursor = Date(timeIntervalSince1970: 1_770_000_000)
        try container.history.setCursor(cursor)

        for output in ShortcutsOutputKind.allCases {
            _ = try await run(output: output, container: container)
        }
        await assertRun(
            container: container,
            builder: makeBuilder(isProtectedDataAvailable: { false }),
            throws: .deviceLocked
        )

        XCTAssertEqual(try rows(container).count, 4)
        XCTAssertEqual(try container.history.cursor(), cursor)
        XCTAssertEqual(defaults.integer(forKey: "pulse_commit.review.successful_manual_exports"), 0)
        XCTAssertEqual(counter.orchestrators, 0)
    }

    func test_deadlineExceededFailsWithAClearMessageAndDiscardsTheLateResult() async throws {
        let container = try makeContainer()
        let gate = OutputGate()
        let builder = makeBuilder(pipeline: makePipeline([
            OutputStubCategory(id: "steps", gate: gate), OutputStubCategory(id: "sleep")
        ]))

        await assertRun(
            container: container,
            builder: builder,
            deadlineNanoseconds: 200_000_000,
            throws: .deadlineExceeded(seconds: 1)
        )
        await gate.open()
        try await Task.sleep(nanoseconds: 300_000_000)

        let recorded = try rows(container)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.status, .failed)
        XCTAssertEqual(
            recorded.first?.errorMessage,
            "reading Health took longer than 1 s, the Pulse Commit limit for this action; nothing was returned"
        )
        XCTAssertEqual(
            message(.deadlineExceeded(seconds: 25)),
            "Reading this day from Health took longer than 25 seconds, the limit Pulse Commit sets so the action finishes before iOS stops it. Nothing was returned. Run it again, or turn off categories with many samples and allow Shortcuts output again."
        )
        XCTAssertEqual(ShortcutsOutputRunner.deadlineSeconds, 25)
    }

    func test_cancellingTheActionRecordsACancelledRowAndRethrowsCancellation() async throws {
        let container = try makeContainer()
        let gate = OutputGate()
        let builder = makeBuilder(pipeline: makePipeline([
            OutputStubCategory(id: "steps", gate: gate), OutputStubCategory(id: "sleep")
        ]))

        let action = Task { @MainActor in
            try await self.run(output: .zip, container: container, builder: builder)
        }
        while await gate.entered == 0 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        action.cancel()

        do {
            _ = try await action.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        await gate.open()
        try await Task.sleep(nanoseconds: 200_000_000)

        let recorded = try rows(container)
        XCTAssertEqual(recorded.count, 1)
        XCTAssertEqual(recorded.first?.status, .failed)
        XCTAssertEqual(recorded.first?.errorMessage, "cancelled by Shortcuts; nothing was returned")
        XCTAssertNil(recorded.first?.errorKind)
    }

    func test_zipStepIsSkippedOnceTheWorkIsCancelled() async throws {
        let payload = ShareDayPayload(dayKey: "2026-03-09", files: [
            FileEntry(path: "2026-03-09/summary.json", data: Data("{}".utf8))
        ])
        let cancelled = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ShortcutsOutputRunner.value(for: .zip, from: payload)
        }
        do {
            _ = try await cancelled.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    func test_shortcutsRowsStayOutOfHomeAndExportIntentReads() async throws {
        let container = try makeContainer()
        try container.history.append(HistoryEntry(
            startedAt: now.addingTimeInterval(-600),
            finishedAt: now.addingTimeInterval(-590),
            status: .failed,
            sinks: ["github"],
            daysCovered: [],
            errorMessage: "session expired",
            errorKind: HistoryErrorKind.sessionExpired
        ))
        _ = try await run(container: container)
        container.consentStore.revokeShortcutsOutput()
        await assertRun(container: container, throws: .consentRequired)

        XCTAssertEqual(try rows(container).count, 3)
        let exports = try container.history.recentExportEntries(limit: 20)
        XCTAssertEqual(exports.map(\.sinks), [["github"]])
        XCTAssertEqual(exports.first?.errorKind, HistoryErrorKind.sessionExpired)

        let home = HomeViewModel(container: container)
        home.refreshSessionExpired()
        XCTAssertTrue(home.sessionExpired, "a Shortcuts success must not clear the GitHub session banner")
    }
}
