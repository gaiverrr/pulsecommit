import Foundation
import HealthKit
import HealthCore

public final class ActiveEnergyCategory: HealthCategory {
    public let id = "active_energy"
    public let displayName = "Active Energy"

    private let store: any HealthStoreAuthorizing

    public init(store: any HealthStoreAuthorizing) {
        self.store = store
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        let type = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)!
        let samples = try await fetchQuantitySamples(
            store: store,
            type: type,
            from: from,
            to: to,
            unit: HKUnit.kilocalorie(),
            categoryID: id
        )
        return samples
    }

    /// Cumulative metric: dedup via HKStatisticsQuery (Watch + iPhone overlap).
    public var isCumulative: Bool { true }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchEnergyTotalWithSourceTotals(
            store: store,
            type: HKQuantityType(.activeEnergyBurned),
            from: from,
            to: to,
            categoryID: id
        )
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        summarizeEnergy(samples, categoryID: id)
    }
}

func fetchEnergyTotalWithSourceTotals(
    store: any HealthStoreAuthorizing,
    type: HKQuantityType,
    from: Date,
    to: Date,
    categoryID: String
) async throws -> [QuantitySampleDTO] {
    let total = try await fetchCumulativeTotal(
        store: store,
        type: type,
        from: from,
        to: to,
        unit: .kilocalorie(),
        categoryID: categoryID
    )
    guard !total.isEmpty else { return [] }
    do {
        let bySource = try await fetchCumulativeTotalsBySource(
            store: store,
            type: type,
            from: from,
            to: to,
            unit: .kilocalorie(),
            categoryID: categoryID
        )
        return total + bySource
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        return total
    }
}

func summarizeEnergy(_ samples: [any SampleDTO], categoryID: String) -> SummaryFragment {
    let total = samples
        .compactMap { $0 as? QuantitySampleDTO }
        .filter { $0.categoryID == categoryID }
        .reduce(0.0) { $0 + $1.value }
    return SummaryFragment(
        metrics: ["total": .int(Int(total.rounded()))],
        unit: "kcal",
        sourceTotals: SourceTotal.totals(from: samples, categoryID: categoryID)
    )
}
