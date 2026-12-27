import XCTest
@testable import PulseCommit

final class CategoryCatalogTests: XCTestCase {
    func test_sectionTotalsMatchHandoff() {
        XCTAssertEqual(CategoryCatalog.totalCount(in: .activity), 6)
        XCTAssertEqual(CategoryCatalog.totalCount(in: .heart), 5)
        XCTAssertEqual(CategoryCatalog.totalCount(in: .sleepBodyMind), 6)
        XCTAssertEqual(CategoryCatalog.totalCount(in: .workouts), 2)
        XCTAssertEqual(CategoryCatalog.totalCount(in: .nutrition), 2)
        XCTAssertEqual(CategoryCatalog.totalCount(in: .lab), 2)
    }

    func test_enabledCount_reflectsEnabledIdsForRegistryAndBundledRows() {
        let enabled: Set<String> = ["steps", "active_energy", "workouts"]
        XCTAssertEqual(CategoryCatalog.enabledCount(in: .activity, enabledIds: enabled), 2)
        XCTAssertEqual(CategoryCatalog.enabledCount(in: .workouts, enabledIds: enabled), 2)
    }

    func test_labSection_alwaysReportsZeroEnabled() {
        let enabled: Set<String> = ["blood_oxygen", "respiratory_rate", "mindful_minutes"]
        XCTAssertEqual(CategoryCatalog.enabledCount(in: .lab, enabledIds: enabled), 0)
    }

    func test_nutritionSection_excludesPlaceholderHydration() {
        let enabled: Set<String> = ["nutrition", "hydration"]
        XCTAssertEqual(CategoryCatalog.enabledCount(in: .nutrition, enabledIds: enabled), 1)
    }

    func test_allDefaultMVPCategoryIdsAppearInCatalog() {
        let catalogIds = Set(CategoryCatalog.sections.flatMap { $0.1 }.compactMap { spec -> String? in
            if case .registry(let id) = spec.kind { return id }
            return nil
        })
        XCTAssertEqual(PreferencesStore.defaultCategoryIds.subtracting(catalogIds), [])
    }

    func test_newCategoriesHaveRowsInTheirSections() {
        func ids(_ section: CategorySectionKind) -> [String] {
            (CategoryCatalog.sections.first { $0.0 == section }?.1 ?? []).compactMap { spec -> String? in
                if case .registry(let id) = spec.kind { return id }
                return nil
            }
        }
        XCTAssertTrue(ids(.activity).contains("basal_energy"))
        XCTAssertTrue(ids(.activity).contains("time_in_daylight"))
        XCTAssertTrue(ids(.heart).contains("sleep_heart_rate"))
        XCTAssertTrue(ids(.sleepBodyMind).contains("body_composition"))
        let names = Dictionary(uniqueKeysWithValues: CategoryCatalog.sections.flatMap { $0.1 }.map { ($0.id, $0.displayName) })
        XCTAssertEqual(names["registry:basal_energy"], "Resting Energy")
        XCTAssertEqual(names["registry:time_in_daylight"], "Time in Daylight")
        XCTAssertEqual(names["registry:sleep_heart_rate"], "Sleeping Heart Rate")
        XCTAssertEqual(names["registry:body_composition"], "Body Fat & Lean Mass")
    }

    func test_everyRegistryCategoryHasACatalogRow() {
        let catalogIds = Set(CategoryCatalog.sections.flatMap { $0.1 }.compactMap { spec -> String? in
            if case .registry(let id) = spec.kind { return id }
            return nil
        })
        let registryIds = Set(DefaultRegistryFactory.make(store: NullStore()).all.map(\.id))
        XCTAssertEqual(registryIds, catalogIds)
        XCTAssertEqual(registryIds, PreferencesStore.defaultCategoryIds)
    }
}
