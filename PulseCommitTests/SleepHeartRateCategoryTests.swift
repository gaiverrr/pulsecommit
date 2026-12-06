import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class SleepHeartRateCategoryTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func stage(
        _ value: HKCategoryValueSleepAnalysis, _ start: String, _ end: String, source: String = "Synthetic Watch"
    ) -> CategorySampleDTO {
        CategorySampleDTO(categoryID: "sleep", startDate: date(start), endDate: date(end),
                          value: value.rawValue, sourceName: source, sourceBundleID: "com.example.\(source.count)")
    }

    private func rates(_ values: [(String, Double)]) -> [QuantitySampleDTO] {
        values.map { time, value in
            QuantitySampleDTO(categoryID: "sleep_heart_rate", startDate: date(time), endDate: date(time),
                              value: value, unit: "count/min", sourceName: "Synthetic Watch",
                              sourceBundleID: "com.example.watch")
        }
    }

    private func fragments(_ samples: [any SampleDTO]) -> [SummaryFragment] {
        let category = SleepHeartRateCategory(store: NullStore(), timezone: utc)
        return samples.map { category.summarize([$0]) }
    }

    func test_identity() {
        let category = SleepHeartRateCategory(store: NullStore())
        XCTAssertEqual(category.id, "sleep_heart_rate")
        XCTAssertEqual(category.displayName, "Sleeping Heart Rate")
        XCTAssertFalse(category.isCumulative)
    }

    func test_fetchReturnsNoRawSamples() async throws {
        let samples = try await SleepHeartRateCategory(store: NullStore()).fetch(
            from: date("2026-05-14T00:00:00Z"), to: date("2026-05-15T00:00:00Z")
        )
        XCTAssertTrue(samples.isEmpty)
    }

    func test_overnightSessionIsAttributedToWakeDayAcrossMidnight() throws {
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T06:00:00Z")
        ])
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([("2026-05-13T23:00:00Z", 50), ("2026-05-14T01:00:00Z", 46), ("2026-05-14T04:00:00Z", 54)]),
            sessions: sessions, timezone: utc
        )
        let sample = try XCTUnwrap(samples.first)
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(sample.startDate, date("2026-05-14T06:00:00Z"))
        XCTAssertEqual(sample.endDate, date("2026-05-14T06:00:00Z"))
        XCTAssertEqual(sample.categoryID, "sleep_heart_rate")
        let fragment = SleepHeartRateCategory(store: NullStore(), timezone: utc).summarize(samples)
        XCTAssertEqual(fragment.unit, "bpm")
        XCTAssertEqual(fragment.metrics, [
            "min": .int(46), "avg": .int(50), "sample_count": .int(3),
            "min_at": .string("2026-05-14T01:00:00Z")
        ])
    }

    func test_awakeInBedAndOutsideSessionAreExcluded() throws {
        let sessions = SleepSessionSample.make(from: [
            stage(.inBed, "2026-05-13T21:30:00Z", "2026-05-14T06:30:00Z"),
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T02:00:00Z"),
            stage(.awake, "2026-05-14T02:00:00Z", "2026-05-14T03:00:00Z"),
            stage(.asleepDeep, "2026-05-14T03:00:00Z", "2026-05-14T04:00:00Z"),
            stage(.asleepREM, "2026-05-14T04:00:00Z", "2026-05-14T06:00:00Z")
        ])
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([
                ("2026-05-13T21:45:00Z", 40), ("2026-05-13T23:00:00Z", 50), ("2026-05-14T02:30:00Z", 41),
                ("2026-05-14T03:30:00Z", 48), ("2026-05-14T05:00:00Z", 52), ("2026-05-14T06:15:00Z", 42),
                ("2026-05-14T12:00:00Z", 39)
            ]),
            sessions: sessions, timezone: utc
        )
        let fragment = try XCTUnwrap(fragments(samples).first)
        XCTAssertEqual(fragment.metrics["min"], .int(48))
        XCTAssertEqual(fragment.metrics["sample_count"], .int(3))
        XCTAssertEqual(fragment.metrics["avg"], .int(50))
    }

    func test_overlappingSleepSourcesCountEachSampleOnce() throws {
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T06:00:00Z", source: "Synthetic Watch"),
            stage(.asleepUnspecified, "2026-05-13T22:10:00Z", "2026-05-14T05:50:00Z", source: "Example Sleep App"),
            stage(.asleepDeep, "2026-05-14T01:00:00Z", "2026-05-14T02:00:00Z", source: "Example Ring")
        ])
        XCTAssertEqual(sessions.count, 1)
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([("2026-05-13T23:00:00Z", 50), ("2026-05-14T01:30:00Z", 46), ("2026-05-14T04:00:00Z", 55)]),
            sessions: sessions, timezone: utc
        )
        let fragment = try XCTUnwrap(fragments(samples).first)
        XCTAssertEqual(fragment.metrics["sample_count"], .int(3))
        XCTAssertEqual(fragment.metrics["avg"], .int(50))
    }

    func test_minAtKeepsOriginalTimeAndEarliestOnTies() throws {
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T06:00:00Z")
        ])
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([
                ("2026-05-14T03:00:00Z", 45), ("2026-05-13T23:30:00Z", 45.2), ("2026-05-14T05:00:00Z", 60)
            ]),
            sessions: sessions, timezone: utc
        )
        let fragment = try XCTUnwrap(fragments(samples).first)
        XCTAssertEqual(fragment.metrics["min"], .int(45))
        XCTAssertEqual(fragment.metrics["min_at"], .string("2026-05-14T03:00:00Z"))

        let tied = SleepHeartRateCategory.summarySamples(
            rates: rates([
                ("2026-05-14T03:00:00Z", 45), ("2026-05-13T23:30:00Z", 45), ("2026-05-14T05:00:00Z", 60)
            ]),
            sessions: sessions, timezone: utc
        )
        XCTAssertEqual(fragments(tied).first?.metrics["min_at"], .string("2026-05-13T23:30:00Z"))
    }

    func test_napOnWakeDayIsCountedAndAnchorIsLatestSession() throws {
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T06:00:00Z"),
            stage(.asleepCore, "2026-05-14T14:00:00Z", "2026-05-14T14:40:00Z")
        ])
        XCTAssertEqual(sessions.count, 2)
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([("2026-05-14T01:00:00Z", 50), ("2026-05-14T03:00:00Z", 52), ("2026-05-14T14:20:00Z", 44)]),
            sessions: sessions, timezone: utc
        )
        let sample = try XCTUnwrap(samples.first)
        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(sample.startDate, date("2026-05-14T14:40:00Z"))
        let fragment = SleepHeartRateCategory(store: NullStore(), timezone: utc).summarize(samples)
        XCTAssertEqual(fragment.metrics["sample_count"], .int(3))
        XCTAssertEqual(fragment.metrics["min"], .int(44))
        XCTAssertEqual(fragment.metrics["min_at"], .string("2026-05-14T14:20:00Z"))
    }

    func test_fewerThanThreeSamplesGiveNoFragment() {
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-05-13T22:00:00Z", "2026-05-14T06:00:00Z")
        ])
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([("2026-05-13T23:00:00Z", 50), ("2026-05-14T01:00:00Z", 46), ("2026-05-14T02:00:00Z", .nan),
                          ("2026-05-14T03:00:00Z", 0)]),
            sessions: sessions, timezone: utc
        )
        XCTAssertTrue(samples.isEmpty)
        XCTAssertTrue(SleepHeartRateCategory(store: NullStore()).summarize([]).metrics.isEmpty)
    }

    func test_multiDayGivesOneSamplePerWakeDayInExportTimezone() {
        let lisbon = TimeZone(identifier: "Europe/Lisbon")!
        let sessions = SleepSessionSample.make(from: [
            stage(.asleepCore, "2026-03-28T23:00:00Z", "2026-03-29T06:00:00Z"),
            stage(.asleepCore, "2026-03-29T22:00:00Z", "2026-03-30T06:00:00Z")
        ])
        let samples = SleepHeartRateCategory.summarySamples(
            rates: rates([
                ("2026-03-29T00:00:00Z", 50), ("2026-03-29T02:00:00Z", 52), ("2026-03-29T04:00:00Z", 54),
                ("2026-03-29T23:00:00Z", 60), ("2026-03-30T01:00:00Z", 62), ("2026-03-30T03:00:00Z", 64)
            ]),
            sessions: sessions, timezone: lisbon
        )
        XCTAssertEqual(samples.map(\.startDate), [date("2026-03-29T06:00:00Z"), date("2026-03-30T06:00:00Z")])
        let category = SleepHeartRateCategory(store: NullStore(), timezone: lisbon)
        XCTAssertEqual(samples.map { category.summarize([$0]).metrics["min"] }, [.int(50), .int(60)])
    }

    func test_summarizeIgnoresRawQuantitySamples() {
        let fragment = SleepHeartRateCategory(store: NullStore()).summarize(
            rates([("2026-05-14T01:00:00Z", 50), ("2026-05-14T02:00:00Z", 51), ("2026-05-14T03:00:00Z", 52)])
        )
        XCTAssertTrue(fragment.metrics.isEmpty)
        XCTAssertEqual(fragment.unit, "bpm")
    }
}
