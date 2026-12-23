import HealthCore
import HealthKit
import SwiftUI
import XCTest
@testable import PulseCommit

@MainActor
final class LimitedHistoryWindowTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let workoutTypes: [HKObjectType] = [.workoutType(), HKSeriesType.workoutRoute()]
    private let sleepType = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!

    func test_last30Days_withMidDayBoundary30DaysAgo_exports29DaysWithNote() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        let outcome = try await run(
            .lastNDays(30), now: now, categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z"))
        )

        XCTAssertEqual(outcome.result.status, .success)
        XCTAssertNil(outcome.result.coverageError)
        XCTAssertEqual(outcome.entry.status, .success)
        XCTAssertEqual(outcome.entry.daysCovered.count, 29)
        XCTAssertEqual(outcome.entry.daysCovered.first, "2026-03-12")
        XCTAssertEqual(outcome.entry.daysCovered.last, "2026-04-09")
        XCTAssertEqual(outcome.entry.errorKind, HistoryErrorKind.shortenedHistoryWindow(requestedDays: 30))
        XCTAssertEqual(
            HistoryDetailView(entry: outcome.entry).successNote,
            "Exported 29 of 30 days. The oldest day was left out because Health history does not fully cover it for every enabled category. To export all 30 days, allow Full History in Health settings."
        )
        XCTAssertEqual(HistoryRowModel.from(snapshot: outcome.entry).summary, "exported 29 of 30 days")
        XCTAssertEqual(HomeContainerView.recentCommitSummary(for: outcome.entry), "exported 29 of 30 days")
        XCTAssertEqual(outcome.collected, [Window(from: iso("2026-03-12T00:00:00Z"), to: iso("2026-04-10T00:00:00Z"))])
        XCTAssertEqual(outcome.validated.last, outcome.collected.first)
        XCTAssertEqual(outcome.delivered, 29)
        XCTAssertNil(outcome.cursor)
    }

    func test_sleepLookback_movesTheStartTwoDays() async throws {
        let edge = iso("2026-03-11T14:30:00Z")
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts", "sleep"],
            boundaries: boundary(workoutTypes + [sleepType], edge)
        )

        XCTAssertEqual(outcome.result.status, .success)
        XCTAssertEqual(outcome.entry.daysCovered.count, 28)
        XCTAssertEqual(outcome.entry.daysCovered.first, "2026-03-13")
        XCTAssertTrue(outcome.entry.errorMessage?.hasPrefix("Exported 28 of 30 days. The oldest 2 days were left out") ?? false)
    }

    func test_fullyCoveredWindow_isNotShortenedAndHasNoNote() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        for (days, edge) in [(7, "2026-03-11T14:30:00Z"), (30, "2026-03-11T00:00:00Z")] {
            let outcome = try await run(
                .lastNDays(days), now: now, categories: ["workouts"],
                boundaries: boundary(workoutTypes, iso(edge))
            )
            XCTAssertEqual(outcome.result.status, .success)
            XCTAssertEqual(outcome.entry.daysCovered.count, days)
            XCTAssertNil(outcome.entry.errorMessage)
            XCTAssertNil(outcome.entry.errorKind)
            XCTAssertEqual(HistoryRowModel.from(snapshot: outcome.entry).summary, "exported \(days) days")
            XCTAssertEqual(HomeContainerView.recentCommitSummary(for: outcome.entry), "exported \(days) days")
        }
    }

    func test_boundaryMoreThanTwoDaysIntoTheWindow_stops() async throws {
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-13T00:00:01Z"))
        )
        assertStopped(outcome, .limitedHistory)
        XCTAssertEqual(outcome.validated.count, 3)
    }

    func test_wristTemperature_stillStops() async throws {
        let wrist = HKQuantityType.quantityType(forIdentifier: .appleSleepingWristTemperature)!
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts", "wrist_temperature"],
            boundaries: boundary(workoutTypes + [wrist], iso("2026-03-11T14:30:00Z"))
        )
        assertStopped(outcome, .limitedHistory)
    }

    func test_shortWindows_keepAtLeastOneDay() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        let two = try await run(
            .lastNDays(2), now: now, categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-04-08T14:30:00Z"))
        )
        XCTAssertEqual(two.entry.daysCovered, ["2026-04-09"])
        XCTAssertEqual(HistoryRowModel.from(snapshot: two.entry).summary, "exported 1 of 2 days")
        XCTAssertTrue(two.entry.errorMessage?.hasPrefix("Exported 1 of 2 days.") ?? false)

        for days in [1, 2] {
            let outcome = try await run(
                .lastNDays(days), now: now, categories: ["workouts"],
                boundaries: boundary(workoutTypes, iso("2026-04-09T14:30:00Z"))
            )
            assertStopped(outcome, .limitedHistory)
            XCTAssertEqual(outcome.validated.count, days)
        }
    }

    func test_otherModes_stopWithoutMovingTheStart() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        let cases: [(ExportRequest.Mode, String)] = [
            (.range(from: iso("2026-03-11T00:00:00Z"), to: iso("2026-04-09T00:00:00Z")), "2026-03-11T14:30:00Z"),
            (.lastDayOnly, "2026-04-09T14:30:00Z"),
            (.incremental, "2026-04-09T14:30:00Z"),
            (.todayLive, "2026-04-10T10:00:00Z"),
        ]
        for (mode, edge) in cases {
            let outcome = try await run(
                mode, now: now, categories: ["workouts"], boundaries: boundary(workoutTypes, iso(edge))
            )
            assertStopped(outcome, .limitedHistory)
            XCTAssertEqual(outcome.validated.count, 1)
        }
    }

    func test_failedHistoryLookup_isNotRetriedWithAShorterWindow() async throws {
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"], boundaries: { _ in nil }
        )
        assertStopped(outcome, .checkFailed)
        XCTAssertEqual(outcome.validated.count, 1)
    }

    func test_boundaryMovingDuringCollection_stopsBeforeDelivery() async throws {
        let early = iso("2026-03-11T14:30:00Z")
        let late = iso("2026-03-12T00:00:01Z")
        let types = workoutTypes
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: { call in Dictionary(uniqueKeysWithValues: types.map { ($0, call <= 2 ? early : late) }) }
        )
        XCTAssertEqual(outcome.result.coverageError, .limitedHistory)
        XCTAssertEqual(outcome.entry.status, .failed)
        XCTAssertEqual(outcome.collected.count, 1)
        XCTAssertEqual(outcome.delivered, 0)
        XCTAssertEqual(outcome.validated.count, 3)
    }

    func test_missingConsent_stopsBeforeTheHistoryCheck() async throws {
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z")), consented: false
        )
        XCTAssertEqual(outcome.entry.errorKind, HistoryErrorKind.consentRequired)
        XCTAssertTrue(outcome.validated.isEmpty)
        XCTAssertEqual(outcome.delivered, 0)
    }

    func test_destinationNotices_followTheWindowNote() async throws {
        let outcome = try await run(
            .lastNDays(30), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z")), notices: ["index.json was replaced."]
        )
        let lines = outcome.entry.errorMessage?.components(separatedBy: "\n") ?? []
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines.first?.hasPrefix("Exported 29 of 30 days.") ?? false)
        XCTAssertEqual(lines.last, "index.json was replaced.")
    }

    func test_shortenedStart_isLocalMidnightAcrossDaylightSavingChanges() async throws {
        let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
        let spring = try await run(
            .lastNDays(30), now: iso("2026-04-07T21:00:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-08T21:00:00Z")), timezone: losAngeles
        )
        XCTAssertEqual(spring.collected.first?.from, iso("2026-03-09T07:00:00Z"))
        XCTAssertEqual(spring.entry.daysCovered.first, "2026-03-09")
        XCTAssertEqual(spring.entry.daysCovered.count, 29)

        let autumn = try await run(
            .lastNDays(30), now: iso("2026-12-01T22:00:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-11-01T22:00:00Z")), timezone: losAngeles
        )
        XCTAssertEqual(autumn.collected.first?.from, iso("2026-11-02T08:00:00Z"))
        XCTAssertEqual(autumn.entry.daysCovered.first, "2026-11-02")
        XCTAssertEqual(autumn.entry.daysCovered.count, 29)
    }

    func test_homeRunOfAShortenedWindow_showsTheRealDayCount() async throws {
        let fixture = try makeFixture(
            now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z"))
        )
        let model = HomeViewModel(
            runRequest: { request, progress in await fixture.orchestrator.runResult(request, progress: progress) },
            enabledCategoryIds: { ["workouts"] },
            enabledSinkIds: { ["github"] },
            initialPeriod: .last30Days
        )
        await model.runExport()

        guard case .done = model.phase else { return XCTFail("expected done, got \(model.phase)") }
        let label = try XCTUnwrap(HomeView.computeButtonSubLabel(for: model, periodSubLabel: "Last 30 days"))
        XCTAssertTrue(label.hasPrefix("Last commit"))
        XCTAssertFalse(label.contains("30"))
        let entry = try XCTUnwrap(fixture.history.recentEntries(limit: 1).first)
        XCTAssertEqual(HomeContainerView.recentCommitSummary(for: entry), "exported 29 of 30 days")
    }

    func test_failedDelivery_saysTheOldestDaysWereNotAttempted() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        let one = try await run(
            .lastNDays(30), now: now, categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z")),
            notices: ["index.json was replaced."], failure: GitHubSinkError.httpError(statusCode: 500, body: nil)
        )
        XCTAssertEqual(one.entry.status, .failed)
        XCTAssertNil(one.entry.errorKind)
        XCTAssertEqual(
            one.entry.errorMessage,
            "sink failed: GitHub HTTP 500\nindex.json was replaced.\nThe oldest day was not attempted because Health history is limited for an enabled category."
        )

        let two = try await run(
            .lastNDays(30), now: now, categories: ["workouts", "sleep"],
            boundaries: boundary(workoutTypes + [sleepType], iso("2026-03-11T14:30:00Z")),
            failure: GitHubAuthError.sessionExpired
        )
        XCTAssertEqual(two.entry.errorKind, HistoryErrorKind.sessionExpired)
        XCTAssertTrue(two.entry.errorMessage?.hasSuffix("\nThe oldest 2 days were not attempted because Health history is limited for an enabled category.") ?? false)
        XCTAssertFalse(two.entry.errorMessage?.contains("Exported") ?? true)
    }

    func test_consentInterruption_saysTheOldestDayWasNotAttempted() async throws {
        let now = iso("2026-04-10T14:30:00Z")
        let edge = boundary(workoutTypes, iso("2026-03-11T14:30:00Z"))
        let fromSink = try await run(
            .lastNDays(30), now: now, categories: ["workouts"], boundaries: edge,
            failure: HealthExportAuthorizationError.consentRequired
        )
        let betweenDays = try await run(
            .lastNDays(30), now: now, categories: ["workouts"], boundaries: edge, revokeConsentAfterDeliveries: 1
        )
        let beforeDelivery = try await run(
            .lastNDays(30), now: now, categories: ["workouts"], boundaries: edge, revokeConsentAfterCollection: true
        )
        XCTAssertEqual(betweenDays.delivered, 1)
        XCTAssertEqual(beforeDelivery.delivered, 0)
        for outcome in [fromSink, betweenDays, beforeDelivery] {
            XCTAssertEqual(outcome.entry.status, .failed)
            XCTAssertEqual(outcome.entry.errorKind, HistoryErrorKind.consentRequired)
            XCTAssertTrue(outcome.entry.errorMessage?.hasPrefix("Health export consent") ?? false)
            XCTAssertTrue(outcome.entry.errorMessage?.hasSuffix("\nThe oldest day was not attempted because Health history is limited for an enabled category.") ?? false)
            XCTAssertFalse(outcome.entry.errorMessage?.contains("Exported") ?? true)
        }
    }

    func test_failedDeliveryOfAFullWindow_hasNoLimitedHistorySentence() async throws {
        let outcome = try await run(
            .lastNDays(7), now: iso("2026-04-10T14:30:00Z"), categories: ["workouts"],
            boundaries: boundary(workoutTypes, iso("2026-03-11T14:30:00Z")),
            failure: GitHubSinkError.httpError(statusCode: 500, body: nil)
        )
        XCTAssertEqual(outcome.entry.errorMessage, "sink failed: GitHub HTTP 500")
    }

    func test_rowsWithoutARequestedCount_keepTheirText() {
        for kind in [nil, HistoryErrorKind.destinationNotice, "shortenedHistoryWindow", "shortenedHistoryWindow:x", "future:30"] {
            let entry = snapshot(days: 29, kind: kind)
            XCTAssertEqual(HistoryRowModel.from(snapshot: entry).summary, "exported 29 days")
            XCTAssertEqual(HomeContainerView.recentCommitSummary(for: entry), "exported 29 days")
        }
        XCTAssertEqual(HistoryRowModel.from(snapshot: snapshot(days: 1, kind: nil)).summary, "exported 1 day")
    }

    func test_shortenedSummary_fitsHomeAndHistoryRowsAt375Points() throws {
        let entry = snapshot(days: 29, kind: HistoryErrorKind.shortenedHistoryWindow(requestedDays: 30))
        let summary = HomeContainerView.recentCommitSummary(for: entry)
        XCTAssertEqual(summary, "exported 29 of 30 days")
        let home = HomeView(
            viewModel: HomeViewModel(runRequest: { _, _ in .success }, enabledCategoryIds: { [] }, enabledSinkIds: { [] }),
            deviceName: "iPhone", appVersion: "1.0.0", timezoneAbbreviation: "UTC",
            recentCommits: [HomeView.RecentCommitRow(
                id: UUID(), shortSha: "a4f03a9", dateLabel: "2026-04-10", timeAgo: "59 min. ago", summary: summary, ok: true
            )],
            recentCommitsBranchHint: nil,
            healthPermissionRequestCompleted: true, githubConfigured: true, telegramConfigured: false
        )
        let homeWidth = idealWidth(home.recentCommitRow(home.recentCommits[0], isFirst: true, isLast: true))
        XCTAssertLessThanOrEqual(homeWidth, 375 - 2 * 20 - 2 * 16)

        let model = HistoryRowModel.from(snapshot: entry)
        XCTAssertLessThanOrEqual(idealWidth(Text(model.summary).font(.pcBody)), 375 - 2 * 20 - 2 * 14)

        let preview = VStack(spacing: 20) {
            home.recentCommitsCard
            HistoryRowView(model: model)
        }
        .padding(20).frame(width: 375).background(Theme.bg).foregroundStyle(Theme.text)
        let renderer = ImageRenderer(content: preview)
        renderer.scale = 2
        let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage))
        attachment.name = "shortened-rows-375"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func idealWidth<V: View>(_ view: V) -> CGFloat {
        UIHostingController(rootView: view.fixedSize())
            .sizeThatFits(in: CGSize(width: 2000, height: 2000)).width
    }

    private func snapshot(days: Int, kind: String?) -> HistoryEntrySnapshot {
        HistoryEntrySnapshot(
            id: UUID(), startedAt: iso("2026-04-10T14:30:00Z"), finishedAt: iso("2026-04-10T14:31:00Z"),
            status: .success, sinks: ["github"], daysCovered: (1...days).map { "day-\($0)" }, errorKind: kind
        )
    }

    private struct Window: Equatable {
        let from: Date
        let to: Date
    }

    private struct Outcome {
        let result: Orchestrator.RunResult
        let entry: HistoryEntrySnapshot
        let validated: [Window]
        let collected: [Window]
        let delivered: Int
        let cursor: Date?
    }

    private actor WindowLog {
        private(set) var windows: [Window] = []
        func add(_ from: Date, _ to: Date) { windows.append(Window(from: from, to: to)) }
    }

    private actor CountingSink: SinkNoticeReporting {
        nonisolated let id = "github"
        private let notices: [String]
        private(set) var count = 0
        private let failure: Error?
        init(notices: [String], failure: Error?) {
            self.notices = notices
            self.failure = failure
        }
        func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
            if let failure { throw failure }
            count += 1
            return .success(reference: "sha", url: nil)
        }
        func drainNotices() -> [String] { notices }
    }

    private actor BoundaryProvider: HealthHistoryDateProviding {
        struct LookupFailure: Error {}
        nonisolated let supportsLimitedHistoryLookup = true
        private let boundaries: @Sendable (Int) -> [HKObjectType: Date]?
        private var calls = 0
        init(_ boundaries: @escaping @Sendable (Int) -> [HKObjectType: Date]?) { self.boundaries = boundaries }
        func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
            calls += 1
            guard let dates = boundaries(calls) else { throw LookupFailure() }
            return dates.filter { types.contains($0.key) }
        }
    }

    private struct QuietCategory: HealthCategory {
        let id: String
        var displayName: String { id }
        func fetch(from: Date, to: Date) async throws -> [any SampleDTO] { [] }
        func summarize(_ samples: [any SampleDTO]) -> SummaryFragment { SummaryFragment() }
    }

    private func iso(_ string: String) -> Date {
        ISO8601DateFormatter().date(from: string)!
    }

    private func boundary(_ types: [HKObjectType], _ date: Date) -> @Sendable (Int) -> [HKObjectType: Date]? {
        { _ in Dictionary(uniqueKeysWithValues: types.map { ($0, date) }) }
    }

    private func assertStopped(
        _ outcome: Outcome,
        _ error: HealthHistoryCoverageError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(outcome.result.status, .failed, file: file, line: line)
        XCTAssertEqual(outcome.result.coverageError, error, file: file, line: line)
        XCTAssertEqual(outcome.entry.errorMessage, error.userMessage, file: file, line: line)
        XCTAssertTrue(outcome.entry.daysCovered.isEmpty, file: file, line: line)
        XCTAssertTrue(outcome.collected.isEmpty, file: file, line: line)
        XCTAssertEqual(outcome.delivered, 0, file: file, line: line)
    }

    private struct Fixture {
        let orchestrator: Orchestrator
        let history: HistoryStore
        let validated: WindowLog
        let collected: WindowLog
        let sink: CountingSink
    }

    private func makeFixture(
        now: Date,
        categories: Set<String>,
        boundaries: @escaping @Sendable (Int) -> [HKObjectType: Date]?,
        timezone: TimeZone? = nil,
        notices: [String] = [],
        failure: Error? = nil,
        consented: Bool = true,
        revokeConsentAfterDeliveries: Int? = nil,
        revokeConsentAfterCollection: Bool = false
    ) throws -> Fixture {
        let timezone = timezone ?? utc
        let checker = HealthHistoryCoverageChecker(provider: BoundaryProvider(boundaries), timezone: timezone)
        let validated = WindowLog()
        let collected = WindowLog()
        let sink = CountingSink(notices: notices, failure: failure)
        let history = try HistoryStore.inMemory()
        let pipeline = SnapshotPipeline(
            registry: CategoryRegistry(categories: categories.sorted().map { QuietCategory(id: $0) }),
            timezone: timezone,
            deviceName: "iPhone-Test",
            appVersion: "1.0.0",
            clock: { now }
        )
        let orchestrator = Orchestrator(
            windowResolver: ExportWindowResolver(timezone: timezone),
            pipeline: pipeline,
            sinks: [sink],
            historyStore: history,
            clock: { now },
            consentRequirements: ["github": ConsentRequirement(
                sinkID: "github",
                destination: .github(owner: "test", repo: "test", branch: "main", subdir: "")
            )],
            consentVerifier: { _, _ in
                if revokeConsentAfterCollection, await !collected.windows.isEmpty { return false }
                if let limit = revokeConsentAfterDeliveries, await sink.count >= limit { return false }
                return consented
            },
            historyValidator: { from, to, ids in
                await validated.add(from, to)
                try await checker.validate(from: from, to: to, enabledCategoryIds: ids)
            },
            pipelineDaysOverride: { from, to, ids, progress in
                await collected.add(from, to)
                return try await pipeline.run(from: from, to: to, enabledCategoryIds: ids, progress: progress)
            }
        )
        return Fixture(orchestrator: orchestrator, history: history, validated: validated, collected: collected, sink: sink)
    }

    private func run(
        _ mode: ExportRequest.Mode,
        now: Date,
        categories: Set<String>,
        boundaries: @escaping @Sendable (Int) -> [HKObjectType: Date]?,
        timezone: TimeZone? = nil,
        notices: [String] = [],
        failure: Error? = nil,
        consented: Bool = true,
        revokeConsentAfterDeliveries: Int? = nil,
        revokeConsentAfterCollection: Bool = false
    ) async throws -> Outcome {
        let fixture = try makeFixture(
            now: now, categories: categories, boundaries: boundaries, timezone: timezone,
            notices: notices, failure: failure, consented: consented,
            revokeConsentAfterDeliveries: revokeConsentAfterDeliveries,
            revokeConsentAfterCollection: revokeConsentAfterCollection
        )
        let result = await fixture.orchestrator.runResult(ExportRequest(
            mode: mode,
            enabledCategoryIds: categories,
            enabledSinkIds: ["github"]
        ))
        return Outcome(
            result: result,
            entry: try XCTUnwrap(fixture.history.recentEntries(limit: 1).first),
            validated: await fixture.validated.windows,
            collected: await fixture.collected.windows,
            delivered: await fixture.sink.count,
            cursor: try fixture.history.cursor()
        )
    }
}
