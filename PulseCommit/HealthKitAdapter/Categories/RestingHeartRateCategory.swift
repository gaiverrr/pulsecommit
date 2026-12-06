import Foundation
import HealthKit
import HealthCore

public final class RestingHeartRateCategory: HealthCategory {
    public let id = "resting_heart_rate"
    public let displayName = "Resting Heart Rate"

    private let store: any HealthStoreAuthorizing
    private let timezone: TimeZone
    private let history: (any HealthHistoryDateProviding)?
    private static let type = HKQuantityType.quantityType(forIdentifier: .restingHeartRate)!

    init(store: any HealthStoreAuthorizing, timezone: TimeZone = .current, history: (any HealthHistoryDateProviding)? = nil) {
        self.store = store
        self.timezone = timezone
        self.history = history
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await quantitySamples(from: from, to: to)
    }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await PersonalBaseline.loadSummarySamples(
            from: from, to: to, timezone: timezone,
            fetch: { try await self.quantitySamples(from: $0, to: $1) },
            boundary: { try await self.historyBoundary() },
            build: { Self.summarySamples($0, from: from, to: to, timezone: self.timezone, boundary: $1) }
        )
    }

    func historyBoundary() async throws -> Date? {
        try await history?.earliestAuthorizedSampleDate(for: Self.type)
    }

    static func summarySamples(
        _ samples: [QuantitySampleDTO], from: Date, to: Date, timezone: TimeZone, boundary: Date?
    ) -> [any SampleDTO] {
        PersonalBaseline.summarySamples(
            samples, rule: .restingHeartRate, from: from, to: to, timezone: timezone, boundary: boundary,
            dailyValue: { latest($0).value },
            dayMetrics: dayMetrics
        )
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        if let summary = samples.compactMap({ $0 as? PersonalBaselineSummarySample }).max(by: { $0.startDate < $1.startDate }) {
            return summary.fragment
        }
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }
        return SummaryFragment(metrics: quantities.isEmpty ? [:] : Self.dayMetrics(quantities), unit: "bpm")
    }

    private static func dayMetrics(_ quantities: [QuantitySampleDTO]) -> [String: MetricValue] {
        ["value": .int(Int(latest(quantities).value.rounded()))]
    }

    private static func latest(_ quantities: [QuantitySampleDTO]) -> QuantitySampleDTO {
        quantities.max(by: { $0.startDate < $1.startDate })!
    }

    private func quantitySamples(from: Date, to: Date) async throws -> [QuantitySampleDTO] {
        try await fetchQuantitySamples(
            store: store,
            type: Self.type,
            from: from,
            to: to,
            unit: HKUnit.count().unitDivided(by: .minute()),
            categoryID: id
        )
    }
}
