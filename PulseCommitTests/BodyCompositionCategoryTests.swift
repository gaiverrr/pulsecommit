import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class BodyCompositionCategoryTests: XCTestCase {
    private let category = BodyCompositionCategory(store: NullStore())

    private func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    private func bodyFat(_ time: String, _ value: Double, unit: String = "fraction") -> QuantitySampleDTO {
        QuantitySampleDTO(categoryID: "body_composition.body_fat", startDate: date(time), endDate: date(time),
                          value: value, unit: unit, sourceName: "Example Scale", sourceBundleID: "com.example.scale")
    }

    private func leanMass(_ time: String, _ value: Double) -> QuantitySampleDTO {
        QuantitySampleDTO(categoryID: "body_composition.lean_mass", startDate: date(time), endDate: date(time),
                          value: value, unit: "kg", sourceName: "Example Scale", sourceBundleID: "com.example.scale")
    }

    func test_identity() {
        XCTAssertEqual(category.id, "body_composition")
        XCTAssertEqual(category.displayName, "Body Fat & Lean Mass")
        XCTAssertFalse(category.isCumulative)
    }

    func test_latestOfEachTypeWithFractionConvertedToPercent() {
        let fragment = category.summarize([
            bodyFat("2026-05-14T07:00:00Z", 0.215),
            bodyFat("2026-05-14T07:30:00Z", 0.2049),
            bodyFat("2026-05-14T06:00:00Z", 0.30),
            leanMass("2026-05-14T07:30:00Z", 60.123),
            leanMass("2026-05-14T05:00:00Z", 59.0)
        ])
        XCTAssertEqual(fragment.unit, "mixed")
        XCTAssertEqual(fragment.metrics, [
            "body_fat_percent": .double(20.5),
            "body_fat_measured_at": .string("2026-05-14T07:30:00Z"),
            "lean_mass_kg": .double(60.12),
            "lean_mass_measured_at": .string("2026-05-14T07:30:00Z")
        ])
    }

    func test_bodyFatAlone() {
        let fragment = category.summarize([bodyFat("2026-05-14T07:00:00Z", 0.2)])
        XCTAssertEqual(fragment.metrics, [
            "body_fat_percent": .double(20.0),
            "body_fat_measured_at": .string("2026-05-14T07:00:00Z")
        ])
    }

    func test_leanMassAlone() {
        let fragment = category.summarize([leanMass("2026-05-14T07:00:00Z", 60.005)])
        XCTAssertEqual(fragment.metrics["lean_mass_measured_at"], .string("2026-05-14T07:00:00Z"))
        XCTAssertNotNil(fragment.metrics["lean_mass_kg"])
        XCTAssertNil(fragment.metrics["body_fat_percent"])
        XCTAssertNil(fragment.metrics["body_fat_measured_at"])
        XCTAssertEqual(category.summarize([leanMass("2026-05-14T07:00:00Z", 60.0)]).metrics["lean_mass_kg"], .double(60.0))
    }

    func test_noSamplesGiveNoMetrics() {
        let fragment = category.summarize([])
        XCTAssertTrue(fragment.metrics.isEmpty)
        XCTAssertEqual(fragment.unit, "mixed")
    }

    func test_nonFiniteValuesAreIgnored() {
        let fragment = category.summarize([
            bodyFat("2026-05-14T07:00:00Z", 0.2),
            bodyFat("2026-05-14T08:00:00Z", .nan)
        ])
        XCTAssertEqual(fragment.metrics["body_fat_percent"], .double(20.0))
        XCTAssertEqual(fragment.metrics["body_fat_measured_at"], .string("2026-05-14T07:00:00Z"))
    }

    func test_rawBodyFatSamplesKeepFractionAndUseFractionUnit() {
        let exported = BodyCompositionCategory.exportSamples(
            bodyFat: [bodyFat("2026-05-14T07:00:00Z", 0.2, unit: HKUnit.percent().unitString)],
            leanMass: [leanMass("2026-05-14T07:00:00Z", 60.0)]
        )
        XCTAssertEqual(exported, [
            bodyFat("2026-05-14T07:00:00Z", 0.2, unit: "fraction"),
            leanMass("2026-05-14T07:00:00Z", 60.0)
        ])
    }

    func test_subIdentifiers() {
        XCTAssertEqual(BodyCompositionCategory.bodyFatID, "body_composition.body_fat")
        XCTAssertEqual(BodyCompositionCategory.leanMassID, "body_composition.lean_mass")
    }
}
