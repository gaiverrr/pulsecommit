import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class VO2MaxCarryForwardTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let berlin = TimeZone(identifier: "Europe/Berlin")!

    private func date(_ string: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)!
    }

    private func vo2(_ value: Double, at start: Date) -> QuantitySampleDTO {
        QuantitySampleDTO(
            categoryID: "vo2_max",
            startDate: start,
            endDate: start,
            value: value,
            unit: "mL/kg*min",
            sourceName: "Synthetic Watch",
            sourceBundleID: "com.example.watch"
        )
    }

    private func category(
        timezone: TimeZone,
        provider: (any HealthHistoryDateProviding)? = nil,
        fetcher: RecordingVO2Fetcher = RecordingVO2Fetcher()
    ) -> VO2MaxCategory {
        VO2MaxCategory(
            store: NullStore(),
            timezone: timezone,
            historyProvider: provider,
            fetchSamples: { try await fetcher.fetch(from: $0, to: $1) }
        )
    }

    func test_measuredDay_setsValueAndLatestWithZeroAge() {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let samples = [
            vo2(44.04, at: date("2026-05-08T06:00:00Z")),
            vo2(45.26, at: date("2026-05-10T07:10:00Z"))
        ]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].startDate, from)
        XCTAssertEqual(out[0].endDate, from)
        XCTAssertEqual(out[0].categoryID, "vo2_max")
        let fragment = category(timezone: utc).summarize(out)
        XCTAssertEqual(fragment.unit, "ml/kg·min")
        XCTAssertEqual(fragment.metrics, [
            "value": .double(45.3),
            "latest_value": .double(45.3),
            "latest_measured_at": .string("2026-05-10T07:10:00Z"),
            "latest_age_days": .int(0)
        ])
    }

    func test_carriedDay_hasLatestWithAgeAndNoValue() {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let samples = [
            vo2(43.0, at: date("2026-05-05T06:00:00Z")),
            vo2(44.06, at: date("2026-05-07T23:59:00Z"))
        ]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(category(timezone: utc).summarize(out).metrics, [
            "latest_value": .double(44.1),
            "latest_measured_at": .string("2026-05-07T23:59:00Z"),
            "latest_age_days": .int(3)
        ])
    }

    func test_windowIncludesExactly28DaysBack() {
        let from = date("2026-05-29T00:00:00Z")
        let to = date("2026-05-30T00:00:00Z")
        let edge = date("2026-05-01T00:00:00Z")

        let included = VO2MaxCategory.summarySamples([vo2(40, at: edge)], from: from, to: to, timezone: utc, boundary: nil)
        let excluded = VO2MaxCategory.summarySamples([vo2(40, at: edge.addingTimeInterval(-1))], from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertEqual(category(timezone: utc).summarize(included).metrics["latest_age_days"], .int(28))
        XCTAssertTrue(excluded.isEmpty)
    }

    func test_noSampleInWindow_producesNoSummarySample() {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-12T00:00:00Z")

        let out = VO2MaxCategory.summarySamples([], from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertTrue(out.isEmpty)
    }

    func test_boundaryClampsWindowAndFlagsHistoryLimited() {
        let from = date("2026-05-20T00:00:00Z")
        let to = date("2026-05-21T00:00:00Z")
        let boundary = date("2026-05-10T00:00:00Z")
        let samples = [
            vo2(41, at: date("2026-05-09T12:00:00Z")),
            vo2(42, at: date("2026-05-12T12:00:00Z"))
        ]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: boundary)

        XCTAssertEqual(category(timezone: utc).summarize(out).metrics, [
            "latest_value": .double(42),
            "latest_measured_at": .string("2026-05-12T12:00:00Z"),
            "latest_age_days": .int(8),
            "latest_history_limited": .int(1)
        ])
    }

    func test_boundaryBeforeWindowStart_doesNotFlag() {
        let from = date("2026-05-20T00:00:00Z")
        let to = date("2026-05-21T00:00:00Z")
        let samples = [vo2(42, at: date("2026-05-12T12:00:00Z"))]

        let atStart = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: date("2026-04-22T00:00:00Z"))
        let earlier = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: date("2026-01-01T00:00:00Z"))

        XCTAssertNil(category(timezone: utc).summarize(atStart).metrics["latest_history_limited"])
        XCTAssertNil(category(timezone: utc).summarize(earlier).metrics["latest_history_limited"])
    }

    func test_boundaryAfterAllSamples_producesNoLatestKeys() {
        let from = date("2026-05-20T00:00:00Z")
        let to = date("2026-05-21T00:00:00Z")
        let samples = [vo2(42, at: date("2026-05-12T12:00:00Z"))]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: date("2026-05-15T00:00:00Z"))

        XCTAssertTrue(out.isEmpty)
    }

    func test_multiDayRun_measurementNeverLeaksBackwardAndLimitedFlagIsPerDay() {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-13T00:00:00Z")
        let boundary = date("2026-04-13T12:00:00Z")
        let samples = [
            vo2(40, at: date("2026-05-01T08:00:00Z")),
            vo2(46.04, at: date("2026-05-11T08:00:00Z"))
        ]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: boundary)
        let vo2Category = category(timezone: utc)

        XCTAssertEqual(out.map(\.startDate), [
            date("2026-05-10T00:00:00Z"),
            date("2026-05-11T00:00:00Z"),
            date("2026-05-12T00:00:00Z")
        ])
        XCTAssertEqual(vo2Category.summarize([out[0]]).metrics, [
            "latest_value": .double(40),
            "latest_measured_at": .string("2026-05-01T08:00:00Z"),
            "latest_age_days": .int(9),
            "latest_history_limited": .int(1)
        ])
        XCTAssertEqual(vo2Category.summarize([out[1]]).metrics, [
            "value": .double(46),
            "latest_value": .double(46),
            "latest_measured_at": .string("2026-05-11T08:00:00Z"),
            "latest_age_days": .int(0),
            "latest_history_limited": .int(1)
        ])
        XCTAssertEqual(vo2Category.summarize([out[2]]).metrics, [
            "latest_value": .double(46),
            "latest_measured_at": .string("2026-05-11T08:00:00Z"),
            "latest_age_days": .int(1)
        ])
    }

    func test_lastDayWindowEndsAtTo() {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-10T12:00:00Z")
        let samples = [
            vo2(40, at: date("2026-05-09T08:00:00Z")),
            vo2(50, at: date("2026-05-10T13:00:00Z"))
        ]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertEqual(category(timezone: utc).summarize(out).metrics, [
            "latest_value": .double(40),
            "latest_measured_at": .string("2026-05-09T08:00:00Z"),
            "latest_age_days": .int(1)
        ])
    }

    func test_sampleBeforeFromOnFirstDay_feedsLatestButNotValue() {
        let from = date("2026-05-10T12:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let samples = [vo2(42, at: date("2026-05-10T06:00:00Z"))]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: utc, boundary: nil)

        XCTAssertEqual(out.map(\.startDate), [date("2026-05-10T00:00:00Z")])
        XCTAssertEqual(category(timezone: utc).summarize(out).metrics, [
            "latest_value": .double(42),
            "latest_measured_at": .string("2026-05-10T06:00:00Z"),
            "latest_age_days": .int(0)
        ])
    }

    func test_ageUsesLocalCalendarDaysInExportTimezone() {
        let from = date("2026-05-09T22:00:00Z")
        let to = date("2026-05-10T22:00:00Z")
        let samples = [vo2(42, at: date("2026-05-08T22:30:00Z"))]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: berlin, boundary: nil)

        XCTAssertEqual(out.map(\.startDate), [date("2026-05-09T22:00:00Z")])
        XCTAssertEqual(category(timezone: berlin).summarize(out).metrics, [
            "latest_value": .double(42),
            "latest_measured_at": .string("2026-05-08T22:30:00Z"),
            "latest_age_days": .int(1)
        ])
    }

    func test_windowAcrossDSTUsesCalendarDays() {
        let from = date("2026-04-04T22:00:00Z")
        let to = date("2026-04-05T22:00:00Z")
        let edge = date("2026-03-07T23:00:00Z")

        let included = VO2MaxCategory.summarySamples([vo2(40, at: edge)], from: from, to: to, timezone: berlin, boundary: nil)
        let excluded = VO2MaxCategory.summarySamples([vo2(40, at: edge.addingTimeInterval(-1))], from: from, to: to, timezone: berlin, boundary: nil)

        XCTAssertEqual(category(timezone: berlin).summarize(included).metrics["latest_age_days"], .int(28))
        XCTAssertTrue(excluded.isEmpty)
    }

    func test_santiagoSkippedMidnightCountsAgeByLocalDate() {
        let santiago = TimeZone(identifier: "America/Santiago")!
        let from = date("2026-09-07T03:00:00Z")
        let to = date("2026-09-08T03:00:00Z")
        let samples = [vo2(41, at: date("2026-09-06T15:00:00Z"))]

        let out = VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: santiago, boundary: nil)

        XCTAssertEqual(category(timezone: santiago).summarize(out).metrics["latest_age_days"], .int(1))
    }

    func test_santiagoSkippedMidnightDayKeepsItsFullLookbackWindow() {
        let santiago = TimeZone(identifier: "America/Santiago")!
        let from = date("2026-09-06T04:00:00Z")
        let to = date("2026-09-07T03:00:00Z")
        let firstWindowDay = date("2026-08-09T04:30:00Z")

        let out = VO2MaxCategory.summarySamples([vo2(41, at: firstWindowDay)], from: from, to: to, timezone: santiago, boundary: nil)

        XCTAssertEqual(category(timezone: santiago).summarize(out).metrics["latest_age_days"], .int(28))
    }

    func test_rawSummarizeKeepsTodaysOutput() {
        let vo2Category = category(timezone: utc)
        let samples: [any SampleDTO] = [
            vo2(45.34, at: date("2026-05-10T06:00:00Z")),
            vo2(48.27, at: date("2026-05-10T18:00:00Z"))
        ]

        let fragment = vo2Category.summarize(samples)

        XCTAssertEqual(fragment.metrics, ["value": .double(48.3)])
        XCTAssertEqual(fragment.unit, "ml/kg·min")
        XCTAssertEqual(vo2Category.summarize([]).metrics, [:])
    }

    func test_fetch_queriesOnlyTheRequestedRange() async throws {
        let fetcher = RecordingVO2Fetcher(result: { _, _ in [] })
        let provider = StubVO2HistoryProvider(boundary: nil)
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")

        _ = try await category(timezone: utc, provider: provider, fetcher: fetcher).fetch(from: from, to: to)

        let ranges = await fetcher.ranges
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(ranges.first?.from, from)
        XCTAssertEqual(ranges.first?.to, to)
        let calls = await provider.calls
        XCTAssertEqual(calls, 0)
    }

    func test_fetchSummarySamples_runsSeparateLookbackQueryAndCarriesForward() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let lookbackSample = vo2(43, at: date("2026-05-06T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { start, _ in start < from ? [lookbackSample] : [] })
        let provider = StubVO2HistoryProvider(boundary: nil)

        let vo2Category = category(timezone: utc, provider: provider, fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        let ranges = await fetcher.ranges
        XCTAssertEqual(ranges.map(\.from), [from, date("2026-04-12T00:00:00Z")])
        XCTAssertEqual(ranges.map(\.to), [to, from])
        let types = await provider.requestedIdentifiers
        XCTAssertEqual(types, [HKQuantityTypeIdentifier.vo2Max.rawValue])
        XCTAssertEqual(out.map(\.startDate), [from])
        XCTAssertEqual(vo2Category.summarize(out).metrics, [
            "latest_value": .double(43),
            "latest_measured_at": .string("2026-05-06T08:00:00Z"),
            "latest_age_days": .int(4)
        ])
    }

    func test_fetchSummarySamples_clampsLookbackToBoundary() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let boundary = date("2026-05-01T00:00:00Z")
        let lookbackSample = vo2(43, at: date("2026-05-06T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { start, _ in start < from ? [lookbackSample] : [] })

        let vo2Category = category(timezone: utc, provider: StubVO2HistoryProvider(boundary: boundary), fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        let ranges = await fetcher.ranges
        XCTAssertEqual(ranges.map(\.from), [from, boundary])
        XCTAssertEqual(vo2Category.summarize(out).metrics["latest_history_limited"], .int(1))
    }

    func test_fetchSummarySamples_skipsLookbackWhenBoundaryIsAtOrAfterFrom() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let measured = vo2(45, at: date("2026-05-10T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { _, _ in [measured] })

        let vo2Category = category(timezone: utc, provider: StubVO2HistoryProvider(boundary: from), fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        let ranges = await fetcher.ranges
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(vo2Category.summarize(out).metrics, [
            "value": .double(45),
            "latest_value": .double(45),
            "latest_measured_at": .string("2026-05-10T08:00:00Z"),
            "latest_age_days": .int(0),
            "latest_history_limited": .int(1)
        ])
    }

    func test_fetchSummarySamples_lookbackFailureDropsOnlyLatestKeys() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-12T00:00:00Z")
        let measured = vo2(45.26, at: date("2026-05-10T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { start, _ in
            if start < from { throw VO2SyntheticFailure() }
            return [measured]
        })

        let vo2Category = category(timezone: utc, provider: StubVO2HistoryProvider(boundary: nil), fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.startDate, measured.startDate)
        XCTAssertEqual(vo2Category.summarize(out).metrics, ["value": .double(45.3)])
    }

    func test_fetchSummarySamples_boundaryFailureDropsOnlyLatestKeysWithoutLookback() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let measured = vo2(45, at: date("2026-05-10T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { _, _ in [measured] })

        let vo2Category = category(timezone: utc, provider: StubVO2HistoryProvider(error: VO2SyntheticFailure()), fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        let ranges = await fetcher.ranges
        XCTAssertEqual(ranges.count, 1)
        XCTAssertEqual(vo2Category.summarize(out).metrics, ["value": .double(45)])
    }

    func test_fetchSummarySamples_dayQueryFailureStillThrows() async {
        let fetcher = RecordingVO2Fetcher(result: { _, _ in throw VO2SyntheticFailure() })
        let vo2Category = category(timezone: utc, provider: StubVO2HistoryProvider(boundary: nil), fetcher: fetcher)

        do {
            _ = try await vo2Category.fetchSummarySamples(from: date("2026-05-10T00:00:00Z"), to: date("2026-05-11T00:00:00Z"))
            XCTFail("expected error")
        } catch {
            XCTAssertTrue(error is VO2SyntheticFailure)
        }
    }

    func test_fetchSummarySamples_withoutProviderStillCarriesForward() async throws {
        let from = date("2026-05-10T00:00:00Z")
        let to = date("2026-05-11T00:00:00Z")
        let lookbackSample = vo2(43, at: date("2026-05-06T08:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { start, _ in start < from ? [lookbackSample] : [] })

        let vo2Category = category(timezone: utc, provider: nil, fetcher: fetcher)
        let out = try await vo2Category.fetchSummarySamples(from: from, to: to)

        XCTAssertEqual(vo2Category.summarize(out).metrics["latest_age_days"], .int(4))
    }

    func test_normalizer_bucketsCarriedFragmentsOnEachDay() async throws {
        let from = date("2026-05-09T22:00:00Z")
        let to = date("2026-05-12T22:00:00Z")
        let lookbackSample = vo2(41, at: date("2026-05-05T06:00:00Z"))
        let measured = vo2(44.04, at: date("2026-05-11T06:00:00Z"))
        let fetcher = RecordingVO2Fetcher(result: { start, _ in start < from ? [lookbackSample] : [measured] })
        let vo2Category = category(timezone: berlin, provider: StubVO2HistoryProvider(boundary: nil), fetcher: fetcher)
        let normalizer = Normalizer(
            registry: CategoryRegistry(categories: [vo2Category]),
            timezone: berlin,
            deviceName: "Synthetic iPhone",
            appVersion: "1.1.0",
            clock: { Date(timeIntervalSince1970: 1_780_000_000) }
        )

        let days = try await normalizer.snapshots(from: from, to: to)

        XCTAssertEqual(days.count, 3)
        XCTAssertEqual(days[0].summaries["vo2_max"]?.metrics, [
            "latest_value": .double(41),
            "latest_measured_at": .string("2026-05-05T06:00:00Z"),
            "latest_age_days": .int(5)
        ])
        XCTAssertEqual(days[1].summaries["vo2_max"]?.metrics, [
            "value": .double(44),
            "latest_value": .double(44),
            "latest_measured_at": .string("2026-05-11T06:00:00Z"),
            "latest_age_days": .int(0)
        ])
        XCTAssertEqual(days[2].summaries["vo2_max"]?.metrics, [
            "latest_value": .double(44),
            "latest_measured_at": .string("2026-05-11T06:00:00Z"),
            "latest_age_days": .int(1)
        ])
        XCTAssertTrue(days.allSatisfy { $0.unavailableCategories.isEmpty })
    }
}

private struct VO2SyntheticFailure: Error {}

private actor RecordingVO2Fetcher {
    struct Range: Equatable {
        let from: Date
        let to: Date
    }

    private(set) var ranges: [Range] = []
    private let result: @Sendable (Date, Date) throws -> [QuantitySampleDTO]

    init(result: @escaping @Sendable (Date, Date) throws -> [QuantitySampleDTO] = { _, _ in [] }) {
        self.result = result
    }

    func fetch(from: Date, to: Date) throws -> [QuantitySampleDTO] {
        ranges.append(Range(from: from, to: to))
        return try result(from, to)
    }
}

private actor StubVO2HistoryProvider: HealthHistoryDateProviding {
    nonisolated let supportsLimitedHistoryLookup = true
    private let boundary: Date?
    private let error: Error?
    private(set) var calls = 0
    private(set) var requestedIdentifiers: [String] = []

    init(boundary: Date?) {
        self.boundary = boundary
        self.error = nil
    }

    init(error: Error) {
        self.boundary = nil
        self.error = error
    }

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        calls += 1
        requestedIdentifiers += types.map(\.identifier).sorted()
        if let error { throw error }
        guard let boundary else { return [:] }
        return Dictionary(uniqueKeysWithValues: types.map { ($0, boundary) })
    }
}
