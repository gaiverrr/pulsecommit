import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

private struct SyntheticBySourceFailure: Error {}

private final class PerDayStatisticsHealthStore: HealthStoreAuthorizing, @unchecked Sendable {
    var isHealthDataAvailable: Bool { true }
    var totals: [Double?]
    var sourceSumsPerCall: [[SourceSum]]
    var sourceSumsError: Error?
    private(set) var totalCallCount = 0
    private(set) var bySourceCallCount = 0
    private(set) var totalTypeIdentifiers: [String] = []
    private(set) var bySourceTypeIdentifiers: [String] = []
    private(set) var units: [HKUnit] = []

    init(totals: [Double?], sourceSumsPerCall: [[SourceSum]] = [], sourceSumsError: Error? = nil) {
        self.totals = totals
        self.sourceSumsPerCall = sourceSumsPerCall
        self.sourceSumsError = sourceSumsError
    }

    func requestAuthorization(toShare: Set<HKSampleType>?, read: Set<HKObjectType>?) async throws {}
    func execute(_ query: HKQuery) {}
    func stop(_ query: HKQuery) {}

    func cumulativeSum(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> Double? {
        defer { totalCallCount += 1 }
        totalTypeIdentifiers.append(quantityType.identifier)
        units.append(unit)
        return totalCallCount < totals.count ? totals[totalCallCount] : nil
    }

    func statusForAuthorizationRequest(read: Set<HKObjectType>) async throws -> HKAuthorizationRequestStatus { .unnecessary }

    func cumulativeSumsBySource(of quantityType: HKQuantityType, predicate: NSPredicate, unit: HKUnit) async throws -> [SourceSum] {
        defer { bySourceCallCount += 1 }
        bySourceTypeIdentifiers.append(quantityType.identifier)
        if let sourceSumsError { throw sourceSumsError }
        return bySourceCallCount < sourceSumsPerCall.count ? sourceSumsPerCall[bySourceCallCount] : []
    }
}

private let watch = SourceSum(name: "Synthetic Watch", bundleIdentifier: "com.example.watch", value: 500.4)
private let jumpApp = SourceSum(name: "Example Jump App", bundleIdentifier: "com.example.jump", value: 100.2)

private func quantity(_ categoryID: String, _ value: Double, unit: String, at start: Date) -> QuantitySampleDTO {
    QuantitySampleDTO(
        categoryID: categoryID,
        startDate: start,
        endDate: start.addingTimeInterval(60),
        value: value,
        unit: unit,
        sourceName: "Synthetic Watch",
        sourceBundleID: "com.example.watch"
    )
}

final class BasalEnergyCategoryTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 1_715_731_200)
    private let to = Date(timeIntervalSince1970: 1_715_817_600)

    func test_identity() {
        let category = BasalEnergyCategory(store: NullStore())
        XCTAssertEqual(category.id, "basal_energy")
        XCTAssertEqual(category.displayName, "Resting Energy")
        XCTAssertTrue(category.isCumulative)
    }

    func test_fetchSummarySamples_returnsDeduplicatedTotalPlusBySourceDTOs() async throws {
        let store = PerDayStatisticsHealthStore(totals: [1600.4], sourceSumsPerCall: [[watch, jumpApp]])
        let category = BasalEnergyCategory(store: store)

        let samples = try await category.fetchSummarySamples(from: from, to: to)

        XCTAssertEqual(store.totalTypeIdentifiers, [HKQuantityTypeIdentifier.basalEnergyBurned.rawValue])
        XCTAssertEqual(store.bySourceTypeIdentifiers, [HKQuantityTypeIdentifier.basalEnergyBurned.rawValue])
        XCTAssertEqual(store.units, [.kilocalorie()])
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }
        XCTAssertEqual(quantities.map(\.categoryID), ["basal_energy", "basal_energy.by_source", "basal_energy.by_source"])
        XCTAssertEqual(quantities.map(\.unit), ["kcal", "kcal", "kcal"])
        XCTAssertTrue(quantities.allSatisfy { $0.startDate == from && $0.endDate == to })
    }

    func test_summarize_totalIgnoresBySourceDTOsAndKeepsSourceTotals() async throws {
        let store = PerDayStatisticsHealthStore(totals: [1600.4], sourceSumsPerCall: [[watch, jumpApp]])
        let category = BasalEnergyCategory(store: store)

        let fragment = category.summarize(try await category.fetchSummarySamples(from: from, to: to))

        XCTAssertEqual(fragment.metrics, ["total": .int(1600)])
        XCTAssertEqual(fragment.unit, "kcal")
        XCTAssertEqual(fragment.sourceTotals, [
            SourceTotal(sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch", total: 500.4),
            SourceTotal(sourceName: "Example Jump App", sourceBundleID: "com.example.jump", total: 100.2)
        ])
    }

    func test_bySourceFailure_keepsTotalAndDropsOnlySourceTotals() async throws {
        let store = PerDayStatisticsHealthStore(totals: [1600], sourceSumsError: SyntheticBySourceFailure())
        let category = BasalEnergyCategory(store: store)

        let samples = try await category.fetchSummarySamples(from: from, to: to)
        let fragment = category.summarize(samples)

        XCTAssertEqual(samples.count, 1)
        XCTAssertEqual(fragment.metrics, ["total": .int(1600)])
        XCTAssertEqual(fragment.unit, "kcal")
        XCTAssertNil(fragment.sourceTotals)
    }

    func test_bySourceCancellation_isRethrown() async {
        let store = PerDayStatisticsHealthStore(totals: [1600], sourceSumsError: CancellationError())
        do {
            _ = try await ActiveEnergyCategory(store: store).fetchSummarySamples(from: from, to: to)
            XCTFail("cancellation was swallowed")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func test_bySourceNoDataError_keepsTotal() async throws {
        let noData = NSError(domain: HKErrorDomain, code: HKError.Code.errorNoData.rawValue)
        let store = PerDayStatisticsHealthStore(totals: [1600], sourceSumsError: noData)
        let category = BasalEnergyCategory(store: store)

        let fragment = category.summarize(try await category.fetchSummarySamples(from: from, to: to))

        XCTAssertEqual(fragment.metrics, ["total": .int(1600)])
        XCTAssertNil(fragment.sourceTotals)
    }

    func test_emptyBySource_setsUnitAndNoSourceTotals() async throws {
        let store = PerDayStatisticsHealthStore(totals: [1600], sourceSumsPerCall: [[]])
        let category = BasalEnergyCategory(store: store)

        let fragment = category.summarize(try await category.fetchSummarySamples(from: from, to: to))

        XCTAssertEqual(fragment.unit, "kcal")
        XCTAssertNil(fragment.sourceTotals)
    }

    func test_noTotal_returnsNoSamplesAndSkipsBySourceQuery() async throws {
        let store = PerDayStatisticsHealthStore(totals: [nil], sourceSumsPerCall: [[watch]])
        let category = BasalEnergyCategory(store: store)

        let samples = try await category.fetchSummarySamples(from: from, to: to)

        XCTAssertTrue(samples.isEmpty)
        XCTAssertEqual(store.bySourceCallCount, 0)
    }

    func test_summarize_onlyBySourceDTOs_stillSetsUnit() {
        let category = BasalEnergyCategory(store: NullStore())
        let bySource = quantity("basal_energy.by_source", 300, unit: "kcal", at: from)

        let fragment = category.summarize([bySource])

        XCTAssertEqual(fragment.metrics, ["total": .int(0)])
        XCTAssertEqual(fragment.unit, "kcal")
    }

    func test_summarize_rawSamplesSumToRoundedTotal() {
        let category = BasalEnergyCategory(store: NullStore())
        let samples = [
            quantity("basal_energy", 800.4, unit: "kcal", at: from),
            quantity("basal_energy", 799.8, unit: "kcal", at: from.addingTimeInterval(3600))
        ]

        let fragment = category.summarize(samples)

        XCTAssertEqual(fragment, SummaryFragment(metrics: ["total": .int(1600)], unit: "kcal"))
    }

    func test_normalizer_perDayTotalsAndSourceTotalsOverMultiDayWindow() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let dayOne = Date(timeIntervalSince1970: 1_715_731_200)
        let store = PerDayStatisticsHealthStore(
            totals: [1500, 1700],
            sourceSumsPerCall: [[watch], [jumpApp, watch]]
        )
        let normalizer = Normalizer(
            registry: CategoryRegistry(categories: [BasalEnergyCategory(store: store)]),
            timezone: utc,
            deviceName: "Synthetic Phone",
            appVersion: "1.1.0",
            clock: { dayOne.addingTimeInterval(3 * 86_400) }
        )

        let snapshots = try await normalizer.snapshots(from: dayOne, to: dayOne.addingTimeInterval(2 * 86_400))

        XCTAssertEqual(store.totalCallCount, 2)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0].summaries["basal_energy"]?.metrics["total"], .int(1500))
        XCTAssertEqual(snapshots[1].summaries["basal_energy"]?.metrics["total"], .int(1700))
        XCTAssertEqual(snapshots[0].summaries["basal_energy"]?.sourceTotals?.count, 1)
        XCTAssertEqual(snapshots[1].summaries["basal_energy"]?.sourceTotals?.count, 2)

        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: SummaryJSONSerializer().serialize(snapshots[1])) as? [String: Any]
        )
        let sourceTotals = try XCTUnwrap(json["source_totals"] as? [String: Any])
        let basal = try XCTUnwrap(sourceTotals["basal_energy"] as? [String: Any])
        XCTAssertEqual(basal["unit"] as? String, "kcal")
        XCTAssertEqual(basal["deduplicated"] as? Bool, false)
        let sources = try XCTUnwrap(basal["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.map { $0["source_bundle_id"] as? String }, ["com.example.watch", "com.example.jump"])
        XCTAssertEqual(sources.map { $0["total"] as? Int }, [500, 100])
    }
}

final class ActiveEnergySourceTotalsTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 1_715_731_200)
    private let to = Date(timeIntervalSince1970: 1_715_817_600)

    func test_fetchSummarySamples_addsBySourceDTOsForActiveEnergy() async throws {
        let store = PerDayStatisticsHealthStore(totals: [600.3], sourceSumsPerCall: [[watch, jumpApp]])
        let category = ActiveEnergyCategory(store: store)

        let samples = try await category.fetchSummarySamples(from: from, to: to)
        let fragment = category.summarize(samples)

        XCTAssertEqual(store.bySourceTypeIdentifiers, [HKQuantityTypeIdentifier.activeEnergyBurned.rawValue])
        XCTAssertEqual(samples.map(\.categoryID), ["active_energy", "active_energy.by_source", "active_energy.by_source"])
        XCTAssertEqual(fragment.metrics, ["total": .int(600)])
        XCTAssertEqual(fragment.unit, "kcal")
        XCTAssertEqual(fragment.sourceTotals?.map(\.sourceBundleID), ["com.example.watch", "com.example.jump"])
    }

    func test_bySourceDTOsNeverChangeTotal() async throws {
        let withSources = PerDayStatisticsHealthStore(totals: [600.3], sourceSumsPerCall: [[watch, jumpApp]])
        let withoutSources = PerDayStatisticsHealthStore(totals: [600.3], sourceSumsPerCall: [[]])

        let withFragment = ActiveEnergyCategory(store: withSources)
            .summarize(try await ActiveEnergyCategory(store: withSources).fetchSummarySamples(from: from, to: to))
        let withoutFragment = ActiveEnergyCategory(store: withoutSources)
            .summarize(try await ActiveEnergyCategory(store: withoutSources).fetchSummarySamples(from: from, to: to))

        XCTAssertEqual(withFragment.metrics, withoutFragment.metrics)
        XCTAssertEqual(withFragment.metrics["total"], .int(600))
    }

    func test_bySourceFailure_keepsTotal() async throws {
        let store = PerDayStatisticsHealthStore(totals: [600], sourceSumsError: SyntheticBySourceFailure())
        let category = ActiveEnergyCategory(store: store)

        let fragment = category.summarize(try await category.fetchSummarySamples(from: from, to: to))

        XCTAssertEqual(fragment.metrics, ["total": .int(600)])
        XCTAssertEqual(fragment.unit, "kcal")
        XCTAssertNil(fragment.sourceTotals)
    }

    func test_noTotal_skipsBySourceQuery() async throws {
        let store = PerDayStatisticsHealthStore(totals: [nil], sourceSumsPerCall: [[watch]])

        let samples = try await ActiveEnergyCategory(store: store).fetchSummarySamples(from: from, to: to)

        XCTAssertTrue(samples.isEmpty)
        XCTAssertEqual(store.bySourceCallCount, 0)
    }

    func test_normalizer_perDayTotalsOverMultiDayWindow() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let store = PerDayStatisticsHealthStore(
            totals: [400, 650, 300],
            sourceSumsPerCall: [[watch], [watch, jumpApp], []]
        )
        let normalizer = Normalizer(
            registry: CategoryRegistry(categories: [ActiveEnergyCategory(store: store)]),
            timezone: utc,
            deviceName: "Synthetic Phone",
            appVersion: "1.1.0",
            clock: { self.from.addingTimeInterval(4 * 86_400) }
        )

        let snapshots = try await normalizer.snapshots(from: from, to: from.addingTimeInterval(3 * 86_400))

        XCTAssertEqual(snapshots.map { $0.summaries["active_energy"]?.metrics["total"] }, [.int(400), .int(650), .int(300)])
        XCTAssertEqual(snapshots.map { $0.summaries["active_energy"]?.sourceTotals?.count }, [1, 2, nil])
    }
}

final class TimeInDaylightCategoryTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 1_715_731_200)
    private let to = Date(timeIntervalSince1970: 1_715_817_600)

    func test_identity() {
        let category = TimeInDaylightCategory(store: NullStore())
        XCTAssertEqual(category.id, "time_in_daylight")
        XCTAssertEqual(category.displayName, "Time in Daylight")
        XCTAssertTrue(category.isCumulative)
    }

    func test_fetchSummarySamples_usesStatisticsInMinutesWithoutBySource() async throws {
        let store = PerDayStatisticsHealthStore(totals: [44.6], sourceSumsPerCall: [[watch]])
        let category = TimeInDaylightCategory(store: store)

        let samples = try await category.fetchSummarySamples(from: from, to: to)
        let fragment = category.summarize(samples)

        XCTAssertEqual(store.totalTypeIdentifiers, [HKQuantityTypeIdentifier.timeInDaylight.rawValue])
        XCTAssertEqual(store.units, [.minute()])
        XCTAssertEqual(store.bySourceCallCount, 0)
        XCTAssertEqual(samples.map(\.categoryID), ["time_in_daylight"])
        XCTAssertEqual(fragment, SummaryFragment(metrics: ["total": .int(45)], unit: "min"))
    }

    func test_noData_returnsNoSamples() async throws {
        let store = PerDayStatisticsHealthStore(totals: [nil])

        let samples = try await TimeInDaylightCategory(store: store).fetchSummarySamples(from: from, to: to)

        XCTAssertTrue(samples.isEmpty)
    }

    func test_summarize_rawSamplesSumToRoundedMinutes() {
        let category = TimeInDaylightCategory(store: NullStore())
        let samples = [
            quantity("time_in_daylight", 20.2, unit: "min", at: from),
            quantity("time_in_daylight", 25.1, unit: "min", at: from.addingTimeInterval(7200))
        ]

        XCTAssertEqual(category.summarize(samples), SummaryFragment(metrics: ["total": .int(45)], unit: "min"))
    }

    func test_normalizer_perDayTotalsOverMultiDayWindow() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let store = PerDayStatisticsHealthStore(totals: [30, nil, 75])
        let normalizer = Normalizer(
            registry: CategoryRegistry(categories: [TimeInDaylightCategory(store: store)]),
            timezone: utc,
            deviceName: "Synthetic Phone",
            appVersion: "1.1.0",
            clock: { self.from.addingTimeInterval(4 * 86_400) }
        )

        let snapshots = try await normalizer.snapshots(from: from, to: from.addingTimeInterval(3 * 86_400))

        XCTAssertEqual(snapshots.map { $0.summaries["time_in_daylight"]?.metrics["total"] }, [.int(30), nil, .int(75)])
        XCTAssertTrue(snapshots.allSatisfy { $0.summaries["time_in_daylight"]?.sourceTotals == nil })
    }
}
