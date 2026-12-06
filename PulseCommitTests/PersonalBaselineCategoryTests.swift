import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class PersonalBaselineCategoryTests: XCTestCase {
    private let day = ISO8601DateFormatter().date(from: "2026-05-14T00:00:00Z")!
    private var nextDay: Date { day.addingTimeInterval(86400) }

    private func sample(_ id: String, day offset: Int, hour: Int = 7, minute: Int = 0, value: Double, unit: String) -> QuantitySampleDTO {
        let start = day.addingTimeInterval(TimeInterval(offset * 86400 + hour * 3600 + minute * 60))
        return QuantitySampleDTO(categoryID: id, startDate: start, endDate: start.addingTimeInterval(60), value: value,
                                 unit: unit, sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
    }

    private func only(_ samples: [any SampleDTO]) throws -> PersonalBaselineSummarySample {
        XCTAssertEqual(samples.count, 1)
        return try XCTUnwrap(samples.first as? PersonalBaselineSummarySample)
    }

    func test_restingHeartRateSummaryKeepsValueAndAddsBaseline() throws {
        var samples = (-7 ... -1).map { sample("resting_heart_rate", day: $0, value: 52, unit: "count/min") }
        samples += [sample("resting_heart_rate", day: 0, hour: 6, value: 70, unit: "count/min"),
                    sample("resting_heart_rate", day: 0, value: 49.6, unit: "count/min")]
        let summary = try only(RestingHeartRateCategory.summarySamples(samples, from: day, to: nextDay, timezone: .gmt, boundary: nil))
        XCTAssertEqual(summary.startDate, day)
        XCTAssertEqual(summary.endDate, day)
        XCTAssertEqual(summary.categoryID, "resting_heart_rate")
        XCTAssertEqual(summary.fragment, SummaryFragment(metrics: [
            "value": .int(50),
            "baseline_bpm": .double(52),
            "deviation_bpm": .double(-2.4),
            "baseline_days": .int(7),
            "baseline_window_days": .int(28),
            "baseline_minimum_days": .int(7),
            "baseline_method": .string("pulsecommit_mean_of_previous_daily_values")
        ], unit: "bpm"))
        let category = RestingHeartRateCategory(store: NullStore(), timezone: .gmt)
        XCTAssertEqual(category.summarize([summary]), summary.fragment)
    }

    func test_hrvSummaryKeepsRoundedAverageAndCountAndUsesUnroundedMean() throws {
        var samples = (-7 ... -1).map { sample("hrv_sdnn", day: $0, value: 55, unit: "ms") }
        samples += [sample("hrv_sdnn", day: 0, hour: 3, value: 60.2, unit: "ms"),
                    sample("hrv_sdnn", day: 0, hour: 5, value: 60.4, unit: "ms")]
        let summary = try only(HRVCategory.summarySamples(samples, from: day, to: nextDay, timezone: .gmt, boundary: nil))
        XCTAssertEqual(summary.fragment, SummaryFragment(metrics: [
            "avg": .int(60),
            "sample_count": .int(2),
            "baseline_ms": .double(55),
            "deviation_ms": .double(5.3),
            "baseline_days": .int(7),
            "baseline_window_days": .int(28),
            "baseline_minimum_days": .int(7),
            "baseline_method": .string("pulsecommit_mean_of_previous_daily_values")
        ], unit: "ms"))
        XCTAssertEqual(HRVCategory(store: NullStore(), timezone: .gmt).summarize([summary]), summary.fragment)
    }

    func test_bodyMassSummaryAddsMeasuredAtAndMedianBaseline() throws {
        let samples = [
            sample("body_mass", day: -3, value: 80.5, unit: "kg"),
            sample("body_mass", day: -2, value: 80.7, unit: "kg"),
            sample("body_mass", day: -1, value: 95, unit: "kg"),
            sample("body_mass", day: 0, hour: 6, value: 81, unit: "kg"),
            sample("body_mass", day: 0, hour: 7, minute: 10, value: 80.04, unit: "kg")
        ]
        let summary = try only(BodyMassCategory.summarySamples(samples, from: day, to: nextDay, timezone: .gmt, boundary: nil))
        XCTAssertEqual(summary.fragment, SummaryFragment(metrics: [
            "value": .double(80),
            "measured_at": .string("2026-05-14T07:10:00Z"),
            "baseline_kg": .double(80.7),
            "deviation_kg": .double(-0.66),
            "baseline_days": .int(3),
            "baseline_window_days": .int(28),
            "baseline_minimum_days": .int(3),
            "baseline_method": .string("pulsecommit_median_of_previous_daily_values")
        ], unit: "kg"))
        XCTAssertEqual(BodyMassCategory(store: NullStore(), timezone: .gmt).summarize([summary]), summary.fragment)
    }

    func test_boundaryReachesTheFragmentAsHistoryLimited() throws {
        let samples = (-3 ... 0).map { sample("body_mass", day: $0, value: 80, unit: "kg") }
        let boundary = day.addingTimeInterval(-2 * 86400)
        let summary = try only(BodyMassCategory.summarySamples(samples, from: day, to: nextDay, timezone: .gmt, boundary: boundary))
        XCTAssertEqual(summary.fragment.metrics["baseline_history_limited"], .int(1))
        XCTAssertEqual(summary.fragment.metrics["baseline_days"], .int(2))
        XCTAssertNil(summary.fragment.metrics["baseline_kg"])
    }

    func test_rawSummarizeOutputIsUnchanged() {
        let store = NullStore()
        let heart = (-8 ... 0).map { sample("resting_heart_rate", day: $0, value: 50.4, unit: "count/min") }
        XCTAssertEqual(RestingHeartRateCategory(store: store).summarize(heart),
                       SummaryFragment(metrics: ["value": .int(50)], unit: "bpm"))
        let hrv = (-8 ... 0).map { sample("hrv_sdnn", day: $0, value: 40.4, unit: "ms") }
        XCTAssertEqual(HRVCategory(store: store).summarize(hrv),
                       SummaryFragment(metrics: ["avg": .int(40), "sample_count": .int(9)], unit: "ms"))
        let weight = (-8 ... 0).map { sample("body_mass", day: $0, value: 80.04, unit: "kg") }
        XCTAssertEqual(BodyMassCategory(store: store).summarize(weight),
                       SummaryFragment(metrics: ["value": .double(80)], unit: "kg"))
    }

    func test_summaryPathNeverReturnsLookbackSamples() {
        let samples = (-7 ... 0).map { sample("resting_heart_rate", day: $0, value: 50, unit: "count/min") }
        let output = RestingHeartRateCategory.summarySamples(samples, from: day, to: nextDay, timezone: .gmt, boundary: nil)
        XCTAssertFalse(output.contains { $0 is QuantitySampleDTO })
        XCTAssertTrue(output.allSatisfy { $0.startDate >= day && $0.startDate < nextDay })
    }

    func test_historyBoundaryAsksForTheCategoryType() async throws {
        let heartProvider = BaselineHistoryProvider(boundary: day)
        let heart = try await RestingHeartRateCategory(store: NullStore(), history: heartProvider).historyBoundary()
        let hrvProvider = BaselineHistoryProvider(boundary: day)
        let hrv = try await HRVCategory(store: NullStore(), history: hrvProvider).historyBoundary()
        let weightProvider = BaselineHistoryProvider(boundary: day)
        let weight = try await BodyMassCategory(store: NullStore(), history: weightProvider).historyBoundary()
        XCTAssertEqual([heart, hrv, weight], [day, day, day])
        let requested = [await heartProvider.requested, await hrvProvider.requested, await weightProvider.requested]
        XCTAssertEqual(requested, [
            [HKQuantityTypeIdentifier.restingHeartRate.rawValue],
            [HKQuantityTypeIdentifier.heartRateVariabilitySDNN.rawValue],
            [HKQuantityTypeIdentifier.bodyMass.rawValue]
        ])
        let none = try await RestingHeartRateCategory(store: NullStore()).historyBoundary()
        XCTAssertNil(none)
    }
}

private actor BaselineHistoryProvider: HealthHistoryDateProviding {
    nonisolated let supportsLimitedHistoryLookup = true
    private let boundary: Date
    private(set) var requested: [String] = []

    init(boundary: Date) {
        self.boundary = boundary
    }

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        requested = types.map(\.identifier).sorted()
        return Dictionary(uniqueKeysWithValues: types.map { ($0, boundary) })
    }
}
