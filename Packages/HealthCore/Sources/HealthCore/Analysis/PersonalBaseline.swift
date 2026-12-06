import Foundation

public struct PersonalBaselineRule: Sendable, Equatable {
    public enum Statistic: Sendable, Equatable {
        case mean
        case median
    }

    public let unit: String
    public let keySuffix: String
    public let minimumDays: Int
    public let statistic: Statistic
    public let roundingScale: Double

    public init(unit: String, keySuffix: String, minimumDays: Int, statistic: Statistic, roundingScale: Double) {
        self.unit = unit
        self.keySuffix = keySuffix
        self.minimumDays = minimumDays
        self.statistic = statistic
        self.roundingScale = roundingScale
    }

    public static let restingHeartRate = PersonalBaselineRule(
        unit: "bpm", keySuffix: "bpm", minimumDays: 7, statistic: .mean, roundingScale: 10
    )
    public static let hrv = PersonalBaselineRule(
        unit: "ms", keySuffix: "ms", minimumDays: 7, statistic: .mean, roundingScale: 10
    )
    public static let bodyMass = PersonalBaselineRule(
        unit: "kg", keySuffix: "kg", minimumDays: 3, statistic: .median, roundingScale: 100
    )

    var method: String {
        switch statistic {
        case .mean: return "pulsecommit_mean_of_previous_daily_values"
        case .median: return "pulsecommit_median_of_previous_daily_values"
        }
    }
}

public struct PersonalBaselineSummarySample: SampleDTO {
    public let categoryID: String
    public let startDate: Date
    public let fragment: SummaryFragment

    public init(categoryID: String, startDate: Date, fragment: SummaryFragment) {
        self.categoryID = categoryID
        self.startDate = startDate
        self.fragment = fragment
    }

    public var endDate: Date { startDate }
    public var sourceName: String { "PulseCommit baseline" }
    public var sourceBundleID: String { "app.pulsecommit" }
}

public enum PersonalBaseline {
    public static let windowDays = 28

    public static func summarySamples(
        _ samples: [QuantitySampleDTO],
        rule: PersonalBaselineRule,
        from: Date,
        to: Date,
        timezone: TimeZone,
        boundary: Date?,
        dailyValue: ([QuantitySampleDTO]) -> Double,
        dayMetrics: ([QuantitySampleDTO]) -> [String: MetricValue]
    ) -> [any SampleDTO] {
        let calendar = calendar(in: timezone)
        let valid = samples.filter { $0.value.isFinite }
        let current = Dictionary(grouping: valid.filter { $0.startDate >= from && $0.startDate < to }) {
            calendar.startOfDay(for: $0.startDate)
        }
        return current.keys.sorted().map { day in
            let daySamples = current[day]!
            let windowStart = DateBucketing.startOfDay(byAdding: -windowDays, to: day, in: timezone)
            let clampedStart = max(windowStart, boundary ?? windowStart)
            let previous = Dictionary(grouping: valid.filter { $0.startDate >= clampedStart && $0.startDate < day }) {
                calendar.startOfDay(for: $0.startDate)
            }
            let previousValues = previous.keys.sorted().map { dailyValue(previous[$0]!) }
            var metrics = dayMetrics(daySamples)
            metrics["baseline_days"] = .int(previousValues.count)
            metrics["baseline_window_days"] = .int(windowDays)
            metrics["baseline_minimum_days"] = .int(rule.minimumDays)
            metrics["baseline_method"] = .string(rule.method)
            if clampedStart > windowStart {
                metrics["baseline_history_limited"] = .int(1)
            }
            if previousValues.count >= rule.minimumDays {
                let baseline = statistic(rule.statistic, of: previousValues)
                metrics["baseline_\(rule.keySuffix)"] = .double(round(baseline, scale: rule.roundingScale))
                metrics["deviation_\(rule.keySuffix)"] = .double(round(dailyValue(daySamples) - baseline, scale: rule.roundingScale))
            }
            let categoryID = daySamples[0].categoryID
            return PersonalBaselineSummarySample(
                categoryID: categoryID, startDate: day, fragment: SummaryFragment(metrics: metrics, unit: rule.unit)
            )
        }
    }

    public static func removingBaseline(_ samples: [any SampleDTO]) -> [any SampleDTO] {
        samples.map { sample in
            guard let summary = sample as? PersonalBaselineSummarySample else { return sample }
            let metrics = summary.fragment.metrics.filter {
                !$0.key.hasPrefix("baseline_") && !$0.key.hasPrefix("deviation_")
            }
            return PersonalBaselineSummarySample(
                categoryID: summary.categoryID, startDate: summary.startDate,
                fragment: SummaryFragment(metrics: metrics, unit: summary.fragment.unit)
            )
        }
    }

    public static func lookbackRange(from: Date, timezone: TimeZone, boundary: Date?) -> Range<Date>? {
        let calendar = calendar(in: timezone)
        let end = calendar.startOfDay(for: from)
        let windowStart = DateBucketing.startOfDay(byAdding: -windowDays, to: end, in: timezone)
        let start = max(windowStart, boundary ?? windowStart)
        return start < end ? start ..< end : nil
    }

    public static func loadSummarySamples(
        from: Date,
        to: Date,
        timezone: TimeZone,
        fetch: (Date, Date) async throws -> [QuantitySampleDTO],
        boundary: () async throws -> Date?,
        build: ([QuantitySampleDTO], Date?) -> [any SampleDTO]
    ) async throws -> [any SampleDTO] {
        let daySamples = try await fetch(from, to)
        guard !daySamples.isEmpty else { return [] }
        do {
            let limit = try await boundary()
            var lookback: [QuantitySampleDTO] = []
            if let range = lookbackRange(from: from, timezone: timezone, boundary: limit) {
                lookback = try await fetch(range.lowerBound, range.upperBound)
            }
            return build(lookback + daySamples, limit)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return removingBaseline(build(daySamples, nil))
        }
    }

    private static func calendar(in timezone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        return calendar
    }

    private static func statistic(_ statistic: PersonalBaselineRule.Statistic, of values: [Double]) -> Double {
        switch statistic {
        case .mean:
            return values.reduce(0, +) / Double(values.count)
        case .median:
            let sorted = values.sorted()
            let middle = sorted.count / 2
            return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }
    }

    private static func round(_ value: Double, scale: Double) -> Double {
        let rounded = (value * scale).rounded() / scale
        return rounded == 0 ? 0 : rounded
    }
}
