import Foundation
import HealthKit
import HealthCore

public final class BodyMassCategory: HealthCategory {
    public let id = "body_mass"
    public let displayName = "Body Mass"

    private let store: any HealthStoreAuthorizing
    private let timezone: TimeZone
    private let history: (any HealthHistoryDateProviding)?
    private static let type = HKQuantityType.quantityType(forIdentifier: .bodyMass)!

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
            samples, rule: .bodyMass, from: from, to: to, timezone: timezone, boundary: boundary,
            dailyValue: { latest($0).value },
            dayMetrics: { quantities in
                var metrics = dayMetrics(quantities)
                metrics["measured_at"] = .string(ISO8601DateFormatter().string(from: latest(quantities).startDate))
                return metrics
            }
        )
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        if let summary = samples.compactMap({ $0 as? PersonalBaselineSummarySample }).max(by: { $0.startDate < $1.startDate }) {
            return summary.fragment
        }
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }
        return SummaryFragment(metrics: quantities.isEmpty ? [:] : Self.dayMetrics(quantities), unit: "kg")
    }

    private static func dayMetrics(_ quantities: [QuantitySampleDTO]) -> [String: MetricValue] {
        ["value": .double((latest(quantities).value * 10).rounded() / 10)]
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
            unit: HKUnit.gramUnit(with: .kilo),
            categoryID: id
        )
    }
}
