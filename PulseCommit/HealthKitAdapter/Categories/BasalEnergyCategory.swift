import Foundation
import HealthKit
import HealthCore

public final class BasalEnergyCategory: HealthCategory {
    public let id = "basal_energy"
    public let displayName = "Resting Energy"

    private let store: any HealthStoreAuthorizing

    public init(store: any HealthStoreAuthorizing) {
        self.store = store
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchQuantitySamples(
            store: store,
            type: HKQuantityType(.basalEnergyBurned),
            from: from,
            to: to,
            unit: .kilocalorie(),
            categoryID: id
        )
    }

    public var isCumulative: Bool { true }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchEnergyTotalWithSourceTotals(
            store: store,
            type: HKQuantityType(.basalEnergyBurned),
            from: from,
            to: to,
            categoryID: id
        )
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        summarizeEnergy(samples, categoryID: id)
    }
}
