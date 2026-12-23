import HealthCore
import HealthKit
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
        XCTAssertEqual(outcome.entry.errorKind, HistoryErrorKind.shortenedHistoryWindow)
        XCTAssertEqual(
            HistoryDetailView(entry: outcome.entry).successNote,
            "Exported 29 of 30 days. The oldest day was left out because Health history does not fully cover it for every enabled category. To export all 30 days, allow Full History in Health settings."
        )
        XCTAssertEqual(HistoryRowModel.from(snapshot: outcome.entry).summary, "exported 29 days")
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

    func test_homeDoneLabel_doesNotClaimThePeriodLength() async throws {
        let model = HomeViewModel(
            runRequest: { _, _ in .success },
            enabledCategoryIds: { ["workouts"] },
            enabledSinkIds: { ["github"] },
            initialPeriod: .last30Days
        )
        await model.runExport()
        let label = try XCTUnwrap(HomeView.computeButtonSubLabel(for: model, periodSubLabel: "Last 30 days"))
        XCTAssertTrue(label.hasPrefix("Last commit"))
        XCTAssertFalse(label.contains("30"))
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
        init(notices: [String]) { self.notices = notices }
        func deliver(snapshot: DailySnapshot, files: [FileEntry]) async throws -> SinkResult {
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

    private func run(
        _ mode: ExportRequest.Mode,
        now: Date,
        categories: Set<String>,
        boundaries: @escaping @Sendable (Int) -> [HKObjectType: Date]?,
        timezone: TimeZone? = nil,
        notices: [String] = [],
        consented: Bool = true
    ) async throws -> Outcome {
        let timezone = timezone ?? utc
        let checker = HealthHistoryCoverageChecker(provider: BoundaryProvider(boundaries), timezone: timezone)
        let validated = WindowLog()
        let collected = WindowLog()
        let sink = CountingSink(notices: notices)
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
            consentVerifier: { _, _ in consented },
            historyValidator: { from, to, ids in
                await validated.add(from, to)
                try await checker.validate(from: from, to: to, enabledCategoryIds: ids)
            },
            pipelineDaysOverride: { from, to, ids, progress in
                await collected.add(from, to)
                return try await pipeline.run(from: from, to: to, enabledCategoryIds: ids, progress: progress)
            }
        )
        let result = await orchestrator.runResult(ExportRequest(
            mode: mode,
            enabledCategoryIds: categories,
            enabledSinkIds: ["github"]
        ))
        return Outcome(
            result: result,
            entry: try XCTUnwrap(history.recentEntries(limit: 1).first),
            validated: await validated.windows,
            collected: await collected.windows,
            delivered: await sink.count,
            cursor: try history.cursor()
        )
    }
}
