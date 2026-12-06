import Foundation
import HealthKit
import HealthCore

public final class BodyCompositionCategory: HealthCategory {
    public let id = "body_composition"
    public let displayName = "Body Fat & Lean Mass"
    static let bodyFatID = "body_composition.body_fat"
    static let leanMassID = "body_composition.lean_mass"
    static let bodyFatSampleUnit = "fraction"

    private let store: any HealthStoreAuthorizing

    public init(store: any HealthStoreAuthorizing) {
        self.store = store
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        async let bodyFat = fetchQuantitySamples(
            store: store, type: HKQuantityType.quantityType(forIdentifier: .bodyFatPercentage)!,
            from: from, to: to, unit: .percent(), categoryID: Self.bodyFatID
        )
        async let leanMass = fetchQuantitySamples(
            store: store, type: HKQuantityType.quantityType(forIdentifier: .leanBodyMass)!,
            from: from, to: to, unit: .gramUnit(with: .kilo), categoryID: Self.leanMassID
        )
        return try await Self.exportSamples(bodyFat: bodyFat, leanMass: leanMass)
    }

    static func exportSamples(bodyFat: [QuantitySampleDTO], leanMass: [QuantitySampleDTO]) -> [QuantitySampleDTO] {
        bodyFat.map {
            QuantitySampleDTO(
                categoryID: $0.categoryID, startDate: $0.startDate, endDate: $0.endDate, value: $0.value,
                unit: bodyFatSampleUnit, sourceName: $0.sourceName, sourceBundleID: $0.sourceBundleID
            )
        } + leanMass
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }.filter(\.value.isFinite)
        func latest(_ subID: String) -> QuantitySampleDTO? {
            quantities.filter { $0.categoryID == subID }.max { $0.startDate < $1.startDate }
        }
        let formatter = ISO8601DateFormatter()
        var metrics: [String: MetricValue] = [:]
        if let bodyFat = latest(Self.bodyFatID) {
            metrics["body_fat_percent"] = .double((bodyFat.value * 1000).rounded() / 10)
            metrics["body_fat_measured_at"] = .string(formatter.string(from: bodyFat.startDate))
        }
        if let leanMass = latest(Self.leanMassID) {
            metrics["lean_mass_kg"] = .double((leanMass.value * 100).rounded() / 100)
            metrics["lean_mass_measured_at"] = .string(formatter.string(from: leanMass.startDate))
        }
        return SummaryFragment(metrics: metrics, unit: "mixed")
    }
}
