import XCTest
@testable import HealthCore

final class PersonalBaselineTests: XCTestCase {
    private let day = SampleFixtures.iso("2026-05-14T00:00:00Z")
    private var nextDay: Date { day.addingTimeInterval(86400) }

    private func sample(_ id: String = "resting_heart_rate", day offset: Int, hour: Double = 7, value: Double) -> QuantitySampleDTO {
        let start = day.addingTimeInterval(Double(offset) * 86400 + hour * 3600)
        return QuantitySampleDTO(categoryID: id, startDate: start, endDate: start.addingTimeInterval(60),
                                 value: value, unit: "count/min", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
    }

    private func latest(_ samples: [QuantitySampleDTO]) -> Double {
        samples.max { $0.startDate < $1.startDate }!.value
    }

    private func mean(_ samples: [QuantitySampleDTO]) -> Double {
        samples.reduce(0) { $0 + $1.value } / Double(samples.count)
    }

    private func build(
        _ samples: [QuantitySampleDTO], rule: PersonalBaselineRule = .restingHeartRate,
        from: Date? = nil, to: Date? = nil, timezone: TimeZone = .gmt, boundary: Date? = nil,
        daily: (([QuantitySampleDTO]) -> Double)? = nil
    ) -> [PersonalBaselineSummarySample] {
        PersonalBaseline.summarySamples(
            samples, rule: rule, from: from ?? day, to: to ?? nextDay, timezone: timezone, boundary: boundary,
            dailyValue: daily ?? latest, dayMetrics: { ["value": .int(Int(self.latest($0).rounded()))] }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
    }

    private func fragment(_ samples: [QuantitySampleDTO], rule: PersonalBaselineRule = .restingHeartRate,
                          boundary: Date? = nil, daily: (([QuantitySampleDTO]) -> Double)? = nil) throws -> SummaryFragment {
        try XCTUnwrap(build(samples, rule: rule, boundary: boundary, daily: daily).first).fragment
    }

    func test_belowMinimumKeepsMetaWithoutBaseline() throws {
        let samples = (-6 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 0, value: 48)]
        let metrics = try fragment(samples).metrics
        XCTAssertEqual(metrics["value"], .int(48))
        XCTAssertEqual(metrics["baseline_days"], .int(6))
        XCTAssertEqual(metrics["baseline_window_days"], .int(28))
        XCTAssertEqual(metrics["baseline_minimum_days"], .int(7))
        XCTAssertEqual(metrics["baseline_method"], .string("pulsecommit_mean_of_previous_daily_values"))
        XCTAssertNil(metrics["baseline_bpm"])
        XCTAssertNil(metrics["deviation_bpm"])
        XCTAssertNil(metrics["baseline_history_limited"])
    }

    func test_atMinimumProducesBaselineAndDeviation() throws {
        let samples = (-7 ... -1).map { sample(day: $0, value: Double(50 + $0)) } + [sample(day: 0, value: 48)]
        let metrics = try fragment(samples).metrics
        XCTAssertEqual(metrics["baseline_days"], .int(7))
        XCTAssertEqual(metrics["baseline_bpm"], .double(46))
        XCTAssertEqual(metrics["deviation_bpm"], .double(2))
    }

    func test_aboveMinimumWithGapsCountsOnlyDaysWithValues() throws {
        let days = [-27, -20, -15, -10, -8, -5, -3, -2, -1]
        let samples = days.map { sample(day: $0, value: 52) } + [sample(day: 0, value: 50)]
        let metrics = try fragment(samples).metrics
        XCTAssertEqual(metrics["baseline_days"], .int(9))
        XCTAssertEqual(metrics["baseline_bpm"], .double(52))
        XCTAssertEqual(metrics["deviation_bpm"], .double(-2))
    }

    func test_windowExcludesTheDayItselfAndDaysOlderThan28() throws {
        var samples = (-7 ... -1).map { sample(day: $0, value: 50) }
        samples += [sample(day: -29, value: 90), sample(day: -28, hour: 0.5, value: 50), sample(day: 0, hour: 6, value: 80), sample(day: 0, value: 60)]
        let metrics = try fragment(samples).metrics
        XCTAssertEqual(metrics["baseline_days"], .int(8))
        XCTAssertEqual(metrics["baseline_bpm"], .double(50))
        XCTAssertEqual(metrics["deviation_bpm"], .double(10))
        XCTAssertEqual(metrics["value"], .int(60))
    }

    func test_dailyValueUsesLatestSampleOfEachPreviousDay() throws {
        var samples = (-7 ... -1).map { sample(day: $0, hour: 20, value: 50) }
        samples += (-7 ... -1).map { sample(day: $0, hour: 6, value: 90) }
        samples.append(sample(day: 0, value: 50))
        XCTAssertEqual(try fragment(samples).metrics["baseline_bpm"], .double(50))
    }

    func test_meanWeightsDaysEquallyForHRV() throws {
        var samples = (-7 ... -2).map { sample("hrv_sdnn", day: $0, value: 40) }
        samples += (0..<10).map { _ in sample("hrv_sdnn", day: -1, hour: 9, value: 100) }
        samples.append(sample("hrv_sdnn", day: 0, value: 61))
        let metrics = try fragment(samples, rule: .hrv, daily: mean).metrics
        XCTAssertEqual(metrics["baseline_ms"], .double(48.6))
        XCTAssertEqual(metrics["deviation_ms"], .double(12.4))
        XCTAssertEqual(metrics["baseline_minimum_days"], .int(7))
        XCTAssertEqual(metrics["baseline_method"], .string("pulsecommit_mean_of_previous_daily_values"))
        XCTAssertNil(metrics["baseline_bpm"])
    }

    func test_weightUsesMedianWithMinimumThree() throws {
        let samples = [sample("body_mass", day: -3, value: 80), sample("body_mass", day: -2, value: 81),
                       sample("body_mass", day: -1, value: 120), sample("body_mass", day: 0, value: 80.4)]
        let metrics = try fragment(samples, rule: .bodyMass).metrics
        XCTAssertEqual(metrics["baseline_kg"], .double(81))
        XCTAssertEqual(metrics["deviation_kg"], .double(-0.6))
        XCTAssertEqual(metrics["baseline_minimum_days"], .int(3))
        XCTAssertEqual(metrics["baseline_method"], .string("pulsecommit_median_of_previous_daily_values"))
    }

    func test_weightMedianOfEvenCountAveragesTheMiddlePair() throws {
        let samples = [80.0, 81.0, 82.0, 90.0].enumerated().map { sample("body_mass", day: -1 - $0.offset, value: $0.element) }
            + [sample("body_mass", day: 0, value: 81)]
        let metrics = try fragment(samples, rule: .bodyMass).metrics
        XCTAssertEqual(metrics["baseline_kg"], .double(81.5))
        XCTAssertEqual(metrics["deviation_kg"], .double(-0.5))
    }

    func test_twoDaysOfWeightIsBelowMinimum() throws {
        let samples = [sample("body_mass", day: -2, value: 80), sample("body_mass", day: -1, value: 81),
                       sample("body_mass", day: 0, value: 80.4)]
        let metrics = try fragment(samples, rule: .bodyMass).metrics
        XCTAssertEqual(metrics["baseline_days"], .int(2))
        XCTAssertNil(metrics["baseline_kg"])
    }

    func test_roundingUsesUnroundedValuesForDeviation() throws {
        let heart = (-7 ... -1).map { sample(day: $0, value: $0 == -1 ? 50.36 : 50) } + [sample(day: 0, value: 50.04)]
        let heartMetrics = try fragment(heart).metrics
        XCTAssertEqual(heartMetrics["baseline_bpm"], .double(50.1))
        XCTAssertEqual(heartMetrics["deviation_bpm"], .double(0))
        let weight = [80.004, 80.006, 80.0].enumerated().map { sample("body_mass", day: -1 - $0.offset, value: $0.element) }
            + [sample("body_mass", day: 0, value: 80.0151)]
        let weightMetrics = try fragment(weight, rule: .bodyMass).metrics
        XCTAssertEqual(weightMetrics["baseline_kg"], .double(80))
        XCTAssertEqual(weightMetrics["deviation_kg"], .double(0.01))
    }

    func test_boundaryClampsWindowAndFlagsHistoryLimited() throws {
        let boundary = day.addingTimeInterval(-5 * 86400)
        let samples = (-10 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 0, value: 50)]
        let metrics = try fragment(samples, boundary: boundary).metrics
        XCTAssertEqual(metrics["baseline_days"], .int(5))
        XCTAssertEqual(metrics["baseline_history_limited"], .int(1))
        XCTAssertNil(metrics["baseline_bpm"])
    }

    func test_boundaryOlderThanWindowIsNotLimited() throws {
        let boundary = day.addingTimeInterval(-40 * 86400)
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 0, value: 50)]
        let metrics = try fragment(samples, boundary: boundary).metrics
        XCTAssertNil(metrics["baseline_history_limited"])
        XCTAssertEqual(metrics["baseline_bpm"], .double(50))
    }

    func test_boundaryExactlyAtWindowStartIsNotLimited() throws {
        let boundary = day.addingTimeInterval(-28 * 86400)
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 0, value: 50)]
        XCTAssertNil(try fragment(samples, boundary: boundary).metrics["baseline_history_limited"])
    }

    func test_multiDayRunEmitsOneSampleAtStartOfEachDayWithAValue() {
        let to = day.addingTimeInterval(3 * 86400)
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) }
            + [sample(day: 0, value: 57), sample(day: 2, value: 43)]
        let result = build(samples, to: to)
        XCTAssertEqual(result.map(\.startDate), [day, day.addingTimeInterval(2 * 86400)])
        XCTAssertEqual(result.map(\.endDate), result.map(\.startDate))
        XCTAssertEqual(result.map(\.categoryID), ["resting_heart_rate", "resting_heart_rate"])
        XCTAssertEqual(result[0].fragment.unit, "bpm")
        XCTAssertEqual(result[0].fragment.metrics["deviation_bpm"], .double(7))
        XCTAssertEqual(result[1].fragment.metrics["baseline_days"], .int(8))
        XCTAssertEqual(result[1].fragment.metrics["baseline_bpm"], .double(50.9))
        XCTAssertEqual(result[1].fragment.metrics["deviation_bpm"], .double(-7.9))
    }

    func test_onlyDaysInsideTheRunGetSamples() {
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 1, value: 50)]
        XCTAssertTrue(build(samples).isEmpty)
    }

    func test_daylightSavingWindowUsesLocalCalendarDays() throws {
        let zone = TimeZone(identifier: "America/New_York")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let runDay = calendar.date(from: DateComponents(year: 2026, month: 3, day: 20))!
        func local(_ offset: Int, hour: Int, value: Double) -> QuantitySampleDTO {
            let start = calendar.date(byAdding: DateComponents(day: offset, hour: hour), to: runDay)!
            return QuantitySampleDTO(categoryID: "resting_heart_rate", startDate: start, endDate: start, value: value,
                                     unit: "count/min", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
        }
        var samples = (-7 ... -1).map { local($0, hour: 12, value: 50) }
        samples += [local(-28, hour: 0, value: 50), local(-29, hour: 23, value: 99), local(0, hour: 8, value: 51)]
        let result = PersonalBaseline.summarySamples(
            samples, rule: .restingHeartRate, from: runDay, to: calendar.date(byAdding: .day, value: 1, to: runDay)!,
            timezone: zone, boundary: nil, dailyValue: latest, dayMetrics: { _ in [:] }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        let only = try XCTUnwrap(result.first)
        XCTAssertEqual(only.startDate, runDay)
        XCTAssertEqual(only.fragment.metrics["baseline_days"], .int(8))
        XCTAssertEqual(only.fragment.metrics["baseline_bpm"], .double(50))
    }

    func test_santiagoSkippedMidnightKeepsTheWholeFirstWindowDay() throws {
        let zone = TimeZone(identifier: "America/Santiago")!
        let runDay = SampleFixtures.iso("2026-09-06T04:00:00Z")
        func at(_ iso: String, value: Double) -> QuantitySampleDTO {
            let start = SampleFixtures.iso(iso)
            return QuantitySampleDTO(categoryID: "resting_heart_rate", startDate: start, endDate: start, value: value,
                                     unit: "count/min", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
        }
        let samples = [
            at("2026-08-09T04:30:00Z", value: 50),
            at("2026-08-09T03:59:00Z", value: 99),
            at("2026-09-06T14:00:00Z", value: 51)
        ]
        let result = PersonalBaseline.summarySamples(
            samples, rule: .restingHeartRate, from: runDay, to: SampleFixtures.iso("2026-09-07T03:00:00Z"),
            timezone: zone, boundary: nil, dailyValue: latest, dayMetrics: { _ in [:] }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        let only = try XCTUnwrap(result.first)
        XCTAssertEqual(only.startDate, runDay)
        XCTAssertEqual(only.fragment.metrics["baseline_days"], .int(1))
        XCTAssertNil(only.fragment.metrics["baseline_history_limited"])
    }

    func test_santiagoWindowEndingOnSkippedMidnightExcludesThePreviousDay() throws {
        let zone = TimeZone(identifier: "America/Santiago")!
        let runDay = SampleFixtures.iso("2026-10-04T03:00:00Z")
        func at(_ iso: String, value: Double) -> QuantitySampleDTO {
            let start = SampleFixtures.iso(iso)
            return QuantitySampleDTO(categoryID: "resting_heart_rate", startDate: start, endDate: start, value: value,
                                     unit: "count/min", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
        }
        let samples = [
            at("2026-09-06T04:30:00Z", value: 50),
            at("2026-09-06T03:30:00Z", value: 99),
            at("2026-10-04T12:00:00Z", value: 51)
        ]
        let result = PersonalBaseline.summarySamples(
            samples, rule: .restingHeartRate, from: runDay, to: SampleFixtures.iso("2026-10-05T03:00:00Z"),
            timezone: zone, boundary: SampleFixtures.iso("2026-09-06T04:00:00Z"), dailyValue: latest, dayMetrics: { _ in [:] }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        let only = try XCTUnwrap(result.first)
        XCTAssertEqual(only.fragment.metrics["baseline_days"], .int(1))
        XCTAssertNil(only.fragment.metrics["baseline_history_limited"])
    }

    func test_nonFiniteValuesAreIgnored() throws {
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) } + [sample(day: -2, hour: 9, value: .nan), sample(day: 0, value: 50)]
        XCTAssertEqual(try fragment(samples).metrics["baseline_bpm"], .double(50))
        XCTAssertTrue(build([sample(day: 0, value: .infinity)]).isEmpty)
    }

    func test_removingBaselineKeepsDayKeysOnly() {
        let samples = (-7 ... -1).map { sample(day: $0, value: 50) } + [sample(day: 0, value: 50)]
        let stripped = PersonalBaseline.removingBaseline(build(samples, boundary: day.addingTimeInterval(-86400)))
            .compactMap { $0 as? PersonalBaselineSummarySample }
        XCTAssertEqual(stripped.first?.fragment.metrics, ["value": .int(50)])
    }

    func test_lookbackRangeIsClampedToBoundary() {
        let from = day.addingTimeInterval(9 * 3600)
        XCTAssertEqual(PersonalBaseline.lookbackRange(from: from, timezone: .gmt, boundary: nil),
                       day.addingTimeInterval(-28 * 86400) ..< day)
        XCTAssertEqual(PersonalBaseline.lookbackRange(from: from, timezone: .gmt, boundary: day.addingTimeInterval(-3 * 86400)),
                       day.addingTimeInterval(-3 * 86400) ..< day)
        XCTAssertNil(PersonalBaseline.lookbackRange(from: from, timezone: .gmt, boundary: day))
    }

    func test_loadUsesSeparateLookbackQueryAndPassesBoundary() async throws {
        let recorder = QueryRecorder()
        let dayRows = [sample(day: 0, value: 50)]
        let lookbackRows = (-7 ... -1).map { sample(day: $0, value: 52) }
        let boundary = day.addingTimeInterval(-40 * 86400)
        let result = try await PersonalBaseline.loadSummarySamples(
            from: day, to: nextDay, timezone: .gmt,
            fetch: { from, to in
                await recorder.record(from ..< to)
                return from == self.day ? dayRows : lookbackRows
            },
            boundary: { boundary },
            build: { samples, limit in
                XCTAssertEqual(limit, boundary)
                return self.build(samples, boundary: limit)
            }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        let ranges = await recorder.ranges
        XCTAssertEqual(ranges, [day ..< nextDay, day.addingTimeInterval(-28 * 86400) ..< day])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].fragment.metrics["baseline_bpm"], .double(52))
    }

    func test_loadDropsOnlyBaselineKeysWhenLookbackFails() async throws {
        let result = try await PersonalBaseline.loadSummarySamples(
            from: day, to: nextDay, timezone: .gmt,
            fetch: { from, _ in
                if from == self.day { return [self.sample(day: 0, value: 50)] }
                throw SyntheticError()
            },
            boundary: { nil },
            build: { samples, limit in self.build(samples, boundary: limit) }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        XCTAssertEqual(result.first?.fragment.metrics, ["value": .int(50)])
    }

    func test_loadRethrowsCancellationFromTheLookback() async {
        do {
            _ = try await PersonalBaseline.loadSummarySamples(
                from: day, to: nextDay, timezone: .gmt,
                fetch: { from, _ in
                    if from == self.day { return [self.sample(day: 0, value: 50)] }
                    throw CancellationError()
                },
                boundary: { nil },
                build: { samples, limit in self.build(samples, boundary: limit) }
            )
            XCTFail("cancellation was swallowed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func test_loadDropsOnlyBaselineKeysWhenBoundaryLookupFails() async throws {
        let recorder = QueryRecorder()
        let result = try await PersonalBaseline.loadSummarySamples(
            from: day, to: nextDay, timezone: .gmt,
            fetch: { from, to in
                await recorder.record(from ..< to)
                return (-7 ... 0).map { self.sample(day: $0, value: 50) }.filter { $0.startDate >= from && $0.startDate < to }
            },
            boundary: { throw SyntheticError() },
            build: { samples, limit in self.build(samples, boundary: limit) }
        ).compactMap { $0 as? PersonalBaselineSummarySample }
        XCTAssertEqual(result.first?.fragment.metrics, ["value": .int(50)])
        let ranges = await recorder.ranges
        XCTAssertEqual(ranges, [day ..< nextDay])
    }

    func test_loadPropagatesDayQueryFailure() async {
        do {
            _ = try await PersonalBaseline.loadSummarySamples(
                from: day, to: nextDay, timezone: .gmt,
                fetch: { _, _ in throw SyntheticError() },
                boundary: { nil },
                build: { samples, limit in self.build(samples, boundary: limit) }
            )
            XCTFail("day query failure must propagate")
        } catch {
            XCTAssertTrue(error is SyntheticError)
        }
    }

    func test_loadSkipsLookbackWhenTheRunHasNoSamples() async throws {
        let recorder = QueryRecorder()
        let result = try await PersonalBaseline.loadSummarySamples(
            from: day, to: nextDay, timezone: .gmt,
            fetch: { from, to in
                await recorder.record(from ..< to)
                return []
            },
            boundary: { nil },
            build: { samples, limit in self.build(samples, boundary: limit) }
        )
        XCTAssertTrue(result.isEmpty)
        let ranges = await recorder.ranges
        XCTAssertEqual(ranges, [day ..< nextDay])
    }

    func test_outputNeverContainsLookbackSamples() async throws {
        let result = try await PersonalBaseline.loadSummarySamples(
            from: day, to: nextDay, timezone: .gmt,
            fetch: { from, to in
                (-7 ... 0).map { self.sample(day: $0, value: 50) }.filter { $0.startDate >= from && $0.startDate < to }
            },
            boundary: { nil },
            build: { samples, limit in self.build(samples, boundary: limit) }
        )
        XCTAssertEqual(result.count, 1)
        XCTAssertFalse(result.contains { $0 is QuantitySampleDTO })
        XCTAssertTrue(result.allSatisfy { $0.startDate >= day && $0.startDate < nextDay })
    }
}

private struct SyntheticError: Error {}

private actor QueryRecorder {
    private(set) var ranges: [Range<Date>] = []
    func record(_ range: Range<Date>) { ranges.append(range) }
}
