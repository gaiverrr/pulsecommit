import XCTest
@testable import HealthCore

final class SourceTotalsTests: XCTestCase {
    private let day = SampleFixtures.iso("2026-05-14T00:00:00Z")

    private func snapshot(_ summaries: [String: SummaryFragment]) -> DailySnapshot {
        var snapshot = DailySnapshot(date: day, timezone: "UTC", generatedAt: day, deviceName: "Synthetic Phone", appVersion: "1.0")
        snapshot.summaries = summaries
        return snapshot
    }

    private func root(_ snapshot: DailySnapshot) throws -> [String: Any] {
        let data = try SummaryJSONSerializer().serialize(snapshot)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func total(_ name: String, _ bundle: String, _ value: Double) -> SourceTotal {
        SourceTotal(sourceName: name, sourceBundleID: bundle, total: value)
    }

    func test_sourceTotals_shapeMatchesSpec() throws {
        let fragment = SummaryFragment(
            metrics: ["total": .int(600)],
            unit: "kcal",
            sourceTotals: [
                total("Example Jump App", "com.example.jump", 100.4),
                total("Synthetic Watch", "com.example.watch", 499.6)
            ]
        )
        let json = try root(snapshot(["active_energy": fragment]))
        let sourceTotals = try XCTUnwrap(json["source_totals"] as? [String: Any])
        let active = try XCTUnwrap(sourceTotals["active_energy"] as? [String: Any])
        XCTAssertEqual(Set(active.keys), ["unit", "deduplicated", "sources"])
        XCTAssertEqual(active["unit"] as? String, "kcal")
        XCTAssertEqual(active["deduplicated"] as? Bool, false)
        let sources = try XCTUnwrap(active["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.count, 2)
        XCTAssertEqual(Set(sources[0].keys), ["source_name", "source_bundle_id", "total"])
        XCTAssertEqual(sources[0]["source_name"] as? String, "Synthetic Watch")
        XCTAssertEqual(sources[0]["source_bundle_id"] as? String, "com.example.watch")
        XCTAssertEqual(sources[0]["total"] as? Int, 500)
        XCTAssertEqual(sources[1]["source_name"] as? String, "Example Jump App")
        XCTAssertEqual(sources[1]["total"] as? Int, 100)
        let metrics = try XCTUnwrap(json["metrics"] as? [String: Any])
        let activeMetrics = try XCTUnwrap(metrics["active_energy"] as? [String: Any])
        XCTAssertEqual(Set(activeMetrics.keys), ["total", "unit"])
    }

    func test_sourceTotals_totalIsEncodedAsInteger() throws {
        let fragment = SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: [total("Synthetic Watch", "com.example.watch", 500)])
        let text = String(decoding: try SummaryJSONSerializer().serialize(snapshot(["basal_energy": fragment])), as: UTF8.self)
        XCTAssertTrue(text.contains("\"total\" : 500\n"), text)
        XCTAssertTrue(text.contains("\"deduplicated\" : false"), text)
    }

    func test_ranked_ordersByTotalDescendingThenBundleThenName() {
        let ranked = RankedSourceTotals([
            total("B", "com.example.b", 100),
            total("Z", "com.example.a", 100),
            total("A", "com.example.a", 100.2),
            total("Big", "com.example.z", 300)
        ])
        XCTAssertEqual(ranked.sources, [
            total("Big", "com.example.z", 300),
            total("A", "com.example.a", 100),
            total("Z", "com.example.a", 100),
            total("B", "com.example.b", 100)
        ])
        XCTAssertEqual(ranked.omittedSources, 0)
    }

    func test_ranked_dropsEntriesThatRoundToZeroAndNonFinite() {
        let ranked = RankedSourceTotals([
            total("Tiny", "com.example.tiny", 0.49),
            total("Negative", "com.example.neg", -0.4),
            total("NaN", "com.example.nan", .nan),
            total("Inf", "com.example.inf", .infinity),
            total("Kept", "com.example.kept", 0.5)
        ])
        XCTAssertEqual(ranked.sources, [total("Kept", "com.example.kept", 1)])
        XCTAssertEqual(ranked.omittedSources, 0)
    }

    func test_ranked_capsAtTwentyAndCountsOmitted() {
        let totals = (1...23).map { total("Source \($0)", "com.example.s\($0)", Double($0)) }
        let ranked = RankedSourceTotals(totals)
        XCTAssertEqual(RankedSourceTotals.limit, 20)
        XCTAssertEqual(ranked.sources.count, 20)
        XCTAssertEqual(ranked.sources.first?.total, 23)
        XCTAssertEqual(ranked.sources.last?.total, 4)
        XCTAssertEqual(ranked.omittedSources, 3)
    }

    func test_sourceTotals_withMoreThanTwentySources_addsOmittedSources() throws {
        let totals = (1...22).map { total("Source \($0)", "com.example.s\($0)", Double($0 * 10)) }
        let fragment = SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: totals)
        let json = try root(snapshot(["active_energy": fragment]))
        let active = try XCTUnwrap((json["source_totals"] as? [String: Any])?["active_energy"] as? [String: Any])
        XCTAssertEqual((active["sources"] as? [Any])?.count, 20)
        XCTAssertEqual(active["omitted_sources"] as? Int, 2)
    }

    func test_sourceTotals_absentWhenNoFragmentHasThem() throws {
        let json = try root(snapshot(["active_energy": SummaryFragment(metrics: ["total": .int(1)], unit: "kcal")]))
        XCTAssertNil(json["source_totals"])
        let text = String(decoding: try SummaryJSONSerializer().serialize(snapshot([:])), as: UTF8.self)
        XCTAssertFalse(text.contains("source_totals"))
    }

    func test_sourceTotals_categoryOmittedWhenEmptyOrAllZero() throws {
        let json = try root(snapshot([
            "active_energy": SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: []),
            "basal_energy": SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: [total("Zero", "com.example.zero", 0.2)])
        ]))
        XCTAssertNil(json["source_totals"])
    }

    func test_sourceTotals_onlyQualifyingCategoriesAppear() throws {
        let json = try root(snapshot([
            "active_energy": SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: []),
            "basal_energy": SummaryFragment(metrics: [:], unit: "kcal", sourceTotals: [total("Synthetic Watch", "com.example.watch", 1_600)])
        ]))
        let sourceTotals = try XCTUnwrap(json["source_totals"] as? [String: Any])
        XCTAssertEqual(Set(sourceTotals.keys), ["basal_energy"])
    }

    func test_bySourceCategoryID() {
        XCTAssertEqual(SourceTotal.bySourceCategoryID(for: "active_energy"), "active_energy.by_source")
    }

    func test_totalsFromSamples_readsOnlyBySourceDTOsOfTheCategory() {
        let own = QuantitySampleDTO(categoryID: "active_energy", startDate: day, endDate: day, value: 600, unit: "kcal", sourceName: "HealthKit (deduplicated)", sourceBundleID: "com.apple.health")
        let watch = QuantitySampleDTO(categoryID: "active_energy.by_source", startDate: day, endDate: day, value: 500.4, unit: "kcal", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
        let other = QuantitySampleDTO(categoryID: "basal_energy.by_source", startDate: day, endDate: day, value: 1_600, unit: "kcal", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch")
        XCTAssertEqual(
            SourceTotal.totals(from: [own, watch, other], categoryID: "active_energy"),
            [total("Synthetic Watch", "com.example.watch", 500.4)]
        )
        XCTAssertNil(SourceTotal.totals(from: [own], categoryID: "active_energy"))
    }

    func test_summaryFragment_defaultsToNoSourceTotals() {
        XCTAssertNil(SummaryFragment(metrics: ["total": .int(1)], unit: "kcal").sourceTotals)
    }
}
