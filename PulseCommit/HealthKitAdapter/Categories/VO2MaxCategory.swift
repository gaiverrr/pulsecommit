import Foundation
import HealthKit
import HealthCore

public final class VO2MaxCategory: HealthCategory {
    typealias SampleFetcher = @Sendable (Date, Date) async throws -> [QuantitySampleDTO]

    public let id = "vo2_max"
    public let displayName = "VO₂ Max"

    static let lookbackDays = 28
    private static let fragmentUnit = "ml/kg·min"

    private let timezone: TimeZone
    private let historyProvider: (any HealthHistoryDateProviding)?
    private let fetchSamples: SampleFetcher

    public convenience init(store: any HealthStoreAuthorizing, timezone: TimeZone = .current) {
        self.init(
            store: store,
            timezone: timezone,
            historyProvider: store as? any HealthHistoryDateProviding
        )
    }

    init(
        store: any HealthStoreAuthorizing,
        timezone: TimeZone,
        historyProvider: (any HealthHistoryDateProviding)?,
        fetchSamples: SampleFetcher? = nil
    ) {
        self.timezone = timezone
        self.historyProvider = historyProvider
        self.fetchSamples = fetchSamples ?? { from, to in
            try await fetchQuantitySamples(
                store: store,
                type: HKQuantityType(.vo2Max),
                from: from,
                to: to,
                unit: VO2MaxCategory.unit,
                categoryID: "vo2_max"
            )
        }
    }

    private static var unit: HKUnit {
        HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchSamples(from, to)
    }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        let daySamples = try await fetchSamples(from, to)
        let lookback: (samples: [QuantitySampleDTO], boundary: Date?)
        do {
            lookback = try await lookbackSamples(before: from)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return daySamples
        }
        return Self.summarySamples(
            lookback.samples + daySamples,
            from: from,
            to: to,
            timezone: timezone,
            boundary: lookback.boundary
        )
    }

    private func lookbackSamples(before from: Date) async throws -> (samples: [QuantitySampleDTO], boundary: Date?) {
        let boundary = try await historyProvider?.earliestAuthorizedSampleDate(for: HKQuantityType(.vo2Max))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let windowStart = calendar.date(byAdding: .day, value: -Self.lookbackDays, to: calendar.startOfDay(for: from))!
        let start = max(windowStart, boundary ?? windowStart)
        guard start < from else { return ([], boundary) }
        return (try await fetchSamples(start, from), boundary)
    }

    static func summarySamples(
        _ samples: [QuantitySampleDTO],
        from: Date,
        to: Date,
        timezone: TimeZone,
        boundary: Date?
    ) -> [any SampleDTO] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let valid = samples.filter { $0.value.isFinite && $0.startDate < to }
        return DateBucketing.days(from: from, to: to, in: timezone).compactMap { day in
            let nextDay = calendar.date(byAdding: .day, value: 1, to: day.dayStart)!
            let dayEnd = min(nextDay, to)
            let lookbackStart = calendar.date(byAdding: .day, value: -lookbackDays, to: day.dayStart)!
            let windowStart = max(lookbackStart, boundary ?? lookbackStart)

            var metrics: [String: MetricValue] = [:]
            let measured = valid.filter { $0.startDate >= max(day.dayStart, from) && $0.startDate < dayEnd }
            if let latest = measured.max(by: { $0.startDate < $1.startDate }) {
                metrics["value"] = .double(roundedTenth(latest.value))
            }
            let window = valid.filter { $0.startDate >= windowStart && $0.startDate < dayEnd }
            if let latest = window.max(by: { $0.startDate < $1.startDate }) {
                metrics["latest_value"] = .double(roundedTenth(latest.value))
                metrics["latest_measured_at"] = .string(iso8601.string(from: latest.startDate))
                let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: latest.startDate), to: day.dayStart).day ?? 0
                metrics["latest_age_days"] = .int(age)
                if let boundary, boundary > lookbackStart {
                    metrics["latest_history_limited"] = .int(1)
                }
            }
            guard !metrics.isEmpty else { return nil }
            return VO2MaxSummarySample(
                startDate: day.dayStart,
                fragment: SummaryFragment(metrics: metrics, unit: fragmentUnit)
            )
        }
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        if let summary = samples.compactMap({ $0 as? VO2MaxSummarySample }).max(by: { $0.startDate < $1.startDate }) {
            return summary.fragment
        }
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }
        guard let latest = quantities.max(by: { $0.startDate < $1.startDate }) else {
            return SummaryFragment(metrics: [:], unit: Self.fragmentUnit)
        }
        return SummaryFragment(metrics: ["value": .double(Self.roundedTenth(latest.value))], unit: Self.fragmentUnit)
    }

    private static func roundedTenth(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

private struct VO2MaxSummarySample: SampleDTO {
    let startDate: Date
    let fragment: SummaryFragment
    var endDate: Date { startDate }
    var categoryID: String { "vo2_max" }
    var sourceName: String { "PulseCommit carry-forward" }
    var sourceBundleID: String { "app.pulsecommit" }
}
