import Foundation
import HealthKit
import HealthCore

public final class TimeInDaylightCategory: HealthCategory {
    public let id = "time_in_daylight"
    public let displayName = "Time in Daylight"

    private let store: any HealthStoreAuthorizing

    public init(store: any HealthStoreAuthorizing) {
        self.store = store
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchQuantitySamples(
            store: store,
            type: HKQuantityType(.timeInDaylight),
            from: from,
            to: to,
            unit: .minute(),
            categoryID: id
        )
    }

    public var isCumulative: Bool { true }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        try await fetchCumulativeTotal(
            store: store,
            type: HKQuantityType(.timeInDaylight),
            from: from,
            to: to,
            unit: .minute(),
            categoryID: id
        )
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        let total = samples
            .compactMap { $0 as? QuantitySampleDTO }
            .filter { $0.categoryID == id }
            .reduce(0.0) { $0 + $1.value }
        return SummaryFragment(metrics: ["total": .int(Int(total.rounded()))], unit: "min")
    }
}
