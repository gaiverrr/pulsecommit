import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class CumulativeTotalsBySourceTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 1_715_731_200)
    private let to = Date(timeIntervalSince1970: 1_715_817_600)
    private let energy = HKQuantityType(.activeEnergyBurned)

    func test_returnsOneDTOPerSourceWithBySourceCategoryID() async throws {
        let store = StubStatisticsHealthStore(
            cumulativeSumValue: 600,
            sourceSums: [
                SourceSum(name: "Synthetic Watch", bundleIdentifier: "com.example.watch", value: 500.4),
                SourceSum(name: "Example Jump App", bundleIdentifier: "com.example.jump", value: 100.25)
            ]
        )

        let samples = try await fetchCumulativeTotalsBySource(
            store: store, type: energy, from: from, to: to, unit: .kilocalorie(), categoryID: "active_energy"
        )

        XCTAssertEqual(samples, [
            QuantitySampleDTO(
                categoryID: "active_energy.by_source", startDate: from, endDate: to,
                value: 500.4, unit: "kcal", sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch"
            ),
            QuantitySampleDTO(
                categoryID: "active_energy.by_source", startDate: from, endDate: to,
                value: 100.25, unit: "kcal", sourceName: "Example Jump App", sourceBundleID: "com.example.jump"
            )
        ])
        XCTAssertEqual(store.cumulativeSumsBySourceCallCount, 1)
        XCTAssertEqual(store.cumulativeSumCallCount, 0)
        XCTAssertEqual(store.executeCallCount, 0)
        XCTAssertEqual(store.lastBySourceQuantityTypeIdentifier, HKQuantityTypeIdentifier.activeEnergyBurned.rawValue)
        XCTAssertEqual(store.lastBySourceUnit, .kilocalorie())
        XCTAssertEqual(
            store.lastBySourcePredicate?.predicateFormat,
            HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate).predicateFormat
        )
    }

    func test_returnsEmptyWhenNoSources() async throws {
        let store = StubStatisticsHealthStore(cumulativeSumValue: nil)

        let samples = try await fetchCumulativeTotalsBySource(
            store: store, type: energy, from: from, to: to, unit: .kilocalorie(), categoryID: "basal_energy"
        )

        XCTAssertTrue(samples.isEmpty)
    }

    func test_propagatesStoreError() async {
        let store = StubStatisticsHealthStore(cumulativeSumValue: 600, sourceSumsError: SyntheticFailure())

        do {
            _ = try await fetchCumulativeTotalsBySource(
                store: store, type: energy, from: from, to: to, unit: .kilocalorie(), categoryID: "active_energy"
            )
            XCTFail("expected error")
        } catch {
            XCTAssertTrue(error is SyntheticFailure)
        }
    }

    func test_bySourceDTOsTurnIntoSourceTotals() async throws {
        let store = StubStatisticsHealthStore(
            cumulativeSumValue: 600,
            sourceSums: [SourceSum(name: "Synthetic Watch", bundleIdentifier: "com.example.watch", value: 500)]
        )
        let total = try await fetchCumulativeTotal(
            store: store, type: energy, from: from, to: to, unit: .kilocalorie(), categoryID: "active_energy"
        )
        let bySource = try await fetchCumulativeTotalsBySource(
            store: store, type: energy, from: from, to: to, unit: .kilocalorie(), categoryID: "active_energy"
        )

        XCTAssertEqual(
            SourceTotal.totals(from: total + bySource, categoryID: "active_energy"),
            [SourceTotal(sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch", total: 500)]
        )
    }

    func test_stubReportsConfiguredAuthorizationRequestStatus() async throws {
        let store = StubStatisticsHealthStore(cumulativeSumValue: nil)
        store.authorizationRequestStatus = .shouldRequest
        let read: Set<HKObjectType> = [HKQuantityType(.heartRateRecoveryOneMinute)]

        let status = try await store.statusForAuthorizationRequest(read: read)

        XCTAssertEqual(status, .shouldRequest)
        XCTAssertEqual(store.lastAuthorizationStatusReadTypes, read)
    }
}

final class EarliestAuthorizedSampleDateTests: XCTestCase {
    private let heartRate = HKQuantityType(.heartRate)
    private let vo2Max = HKQuantityType(.vo2Max)

    func test_returnsBoundaryForLimitedType() async throws {
        let boundary = Date(timeIntervalSince1970: 1_715_000_000)
        let provider = SingleTypeHistoryProvider(result: [vo2Max: boundary])

        let date = try await provider.earliestAuthorizedSampleDate(for: vo2Max)

        XCTAssertEqual(date, boundary)
        let requested = await provider.requestedIdentifiers()
        XCTAssertEqual(requested, [vo2Max.identifier])
    }

    func test_returnsNilWhenTypeIsNotLimited() async throws {
        let provider = SingleTypeHistoryProvider(result: [vo2Max: Date(timeIntervalSince1970: 1_715_000_000)])

        let date = try await provider.earliestAuthorizedSampleDate(for: heartRate)

        XCTAssertNil(date)
    }

    func test_returnsNilBeforeIOS27Lookup() async throws {
        let provider = SingleTypeHistoryProvider(result: nil)

        let date = try await provider.earliestAuthorizedSampleDate(for: heartRate)

        XCTAssertNil(date)
    }

    func test_throwsProviderError() async {
        let provider = SingleTypeHistoryProvider(error: SyntheticFailure())

        do {
            _ = try await provider.earliestAuthorizedSampleDate(for: heartRate)
            XCTFail("expected error")
        } catch {
            XCTAssertTrue(error is SyntheticFailure)
        }
    }
}

final class StatisticsNoDataContractTests: XCTestCase {
    func test_cumulativeSumTreatsNoDataAsMissingTotal() throws {
        XCTAssertNil(try HealthStoreClient.statisticsResult(nil as Double?, error: HKError(.errorNoData), noData: nil))
        let bridged = NSError(domain: HKErrorDomain, code: HKError.Code.errorNoData.rawValue)
        XCTAssertNil(try HealthStoreClient.statisticsResult(nil as Double?, error: bridged, noData: nil))
    }

    func test_cumulativeSumsBySourceTreatsNoDataAsEmpty() throws {
        let sums = try HealthStoreClient.statisticsResult([SourceSum](), error: HKError(.errorNoData), noData: [])
        XCTAssertTrue(sums.isEmpty)
    }

    func test_valuesPassThroughWithoutError() throws {
        XCTAssertEqual(try HealthStoreClient.statisticsResult(Optional(12.5), error: nil, noData: nil), 12.5)
        let sums = [SourceSum(name: "Synthetic Watch", bundleIdentifier: "com.example.watch", value: 3)]
        XCTAssertEqual(try HealthStoreClient.statisticsResult(sums, error: nil, noData: []).map(\.value), [3])
    }

    func test_otherErrorsStillThrow() {
        XCTAssertThrowsError(try HealthStoreClient.statisticsResult(nil as Double?, error: HKError(.errorAuthorizationDenied), noData: nil))
        XCTAssertThrowsError(try HealthStoreClient.statisticsResult([SourceSum](), error: SyntheticFailure(), noData: []))
    }
}

private struct SyntheticFailure: Error {}

private actor SingleTypeHistoryProvider: HealthHistoryDateProviding {
    nonisolated let supportsLimitedHistoryLookup = true
    private let result: [HKObjectType: Date]?
    private let error: Error?
    private var identifiers: [String] = []

    init(result: [HKObjectType: Date]?) {
        self.result = result
        self.error = nil
    }

    init(error: Error) {
        self.result = nil
        self.error = error
    }

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        identifiers = types.map(\.identifier).sorted()
        if let error { throw error }
        return result
    }

    func requestedIdentifiers() -> [String] { identifiers }
}
