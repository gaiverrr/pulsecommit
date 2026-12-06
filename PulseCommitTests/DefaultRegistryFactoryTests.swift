import XCTest
import HealthCore
import HealthKit
@testable import PulseCommit

final class DefaultRegistryFactoryTests: XCTestCase {
    func test_make_returnsAllMVPCategoriesInDocumentedOrder() {
        let registry = DefaultRegistryFactory.make(store: NullStore())
        XCTAssertEqual(registry.all.map(\.id), [
            "steps",
            "distance_walking_running",
            "heart_rate",
            "resting_heart_rate",
            "hrv_sdnn",
            "vo2_max",
            "active_energy",
            "basal_energy",
            "activity_rings",
            "time_in_daylight",
            "sleep",
            "respiratory_rate",
            "wrist_temperature",
            "sleep_heart_rate",
            "workouts",
            "body_mass",
            "body_composition",
            "state_of_mind",
            "nutrition"
        ])
        XCTAssertEqual(registry.all.map(\.id), HealthReadTypes.categoryIds)
    }

    func test_make_passesTimezoneAndHistoryProviderToClampingCategories() async throws {
        let zone = TimeZone(identifier: "America/Santiago")!
        let boundary = Date(timeIntervalSince1970: 1_780_000_000)
        let store = HistoryReportingStore(boundary: boundary)
        let registry = DefaultRegistryFactory.make(store: store, timezone: zone)

        let resting = try XCTUnwrap(registry.category(withId: "resting_heart_rate") as? RestingHeartRateCategory)
        let hrv = try XCTUnwrap(registry.category(withId: "hrv_sdnn") as? HRVCategory)
        let weight = try XCTUnwrap(registry.category(withId: "body_mass") as? BodyMassCategory)
        let vo2 = try XCTUnwrap(registry.category(withId: "vo2_max") as? VO2MaxCategory)

        let sleeping = try XCTUnwrap(registry.category(withId: "sleep_heart_rate") as? SleepHeartRateCategory)
        XCTAssertEqual([resting.timezone, hrv.timezone, weight.timezone, vo2.timezone, sleeping.timezone], [zone, zone, zone, zone, zone])
        let restingBoundary = try await resting.historyBoundary()
        let hrvBoundary = try await hrv.historyBoundary()
        let weightBoundary = try await weight.historyBoundary()
        XCTAssertEqual([restingBoundary, hrvBoundary, weightBoundary], [boundary, boundary, boundary])
        XCTAssertTrue((vo2.historyProvider as AnyObject?) === store)
    }

    func test_make_lookupByIdResolvesEveryCategory() {
        let registry = DefaultRegistryFactory.make(store: NullStore())
        for id in registry.all.map(\.id) {
            XCTAssertNotNil(registry.category(withId: id), "missing category: \(id)")
        }
    }
}

final class HeartRateCategorySummarizationTests: XCTestCase {
    private let store = NullStore()

    private func hrSample(_ value: Double, at start: Date) -> QuantitySampleDTO {
        QuantitySampleDTO(
            categoryID: "heart_rate",
            startDate: start,
            endDate: start.addingTimeInterval(1),
            value: value,
            unit: "count/min",
            sourceName: "Test",
            sourceBundleID: "test.bundle"
        )
    }

    func test_emptyProducesEmptyMetrics() {
        let cat = HeartRateCategory(store: store)
        let frag = cat.summarize([])
        XCTAssertTrue(frag.metrics.isEmpty)
        XCTAssertEqual(frag.unit, "count/min")
    }

    func test_averagesAndMaxRoundedToInt() {
        let cat = HeartRateCategory(store: store)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let s = [
            hrSample(72, at: base),
            hrSample(118.4, at: base.addingTimeInterval(60)),
            hrSample(91.2, at: base.addingTimeInterval(120))
        ]
        let frag = cat.summarize(s)
        XCTAssertEqual(frag.metrics["avg"], .int(94))
        XCTAssertEqual(frag.metrics["max"], .int(118))
        XCTAssertEqual(frag.unit, "count/min")
    }

    func test_idAndDisplayName() {
        let cat = HeartRateCategory(store: store)
        XCTAssertEqual(cat.id, "heart_rate")
        XCTAssertEqual(cat.displayName, "Heart Rate")
    }
}

private final class HistoryReportingStore: HealthStoreAuthorizing, HealthHistoryDateProviding, @unchecked Sendable {
    let boundary: Date
    init(boundary: Date) { self.boundary = boundary }
    var isHealthDataAvailable: Bool { true }
    var supportsLimitedHistoryLookup: Bool { true }
    func requestAuthorization(toShare: Set<HKSampleType>?, read: Set<HKObjectType>?) async throws {}
    func execute(_ query: HKQuery) {}
    func stop(_ query: HKQuery) {}
    func cumulativeSum(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> Double? { nil }
    func statusForAuthorizationRequest(read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus { .unnecessary }
    func cumulativeSumsBySource(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> [SourceSum] { [] }
    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        Dictionary(uniqueKeysWithValues: types.map { ($0, boundary) })
    }
}
