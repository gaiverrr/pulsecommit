import XCTest
@testable import PulseCommit

final class ShareDayConsentTests: XCTestCase {
    private func makeStores() throws -> (PreferencesStore, HealthExportConsentStore) {
        let suite = "ShareDayConsentTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = ["steps", "sleep"]
        let store = HealthExportConsentStore(defaults: defaults)
        preferences.bindConsentStore(store)
        return (preferences, store)
    }

    func test_noticeIsMissingUntilAccepted() throws {
        let (_, store) = try makeStores()
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"])
        XCTAssertFalse(store.hasCurrentShareDayConsent(for: scope))
        store.acceptShareDay(scope)
        XCTAssertTrue(store.hasCurrentShareDayConsent(for: scope))
        XCTAssertEqual(store.shareDayRecord()?.scope.enabledCategoryIds, ["sleep", "steps"])
    }

    func test_noticeIsBoundToExactCategories() throws {
        let (_, store) = try makeStores()
        store.acceptShareDay(ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        XCTAssertFalse(store.hasCurrentShareDayConsent(
            for: ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep", "workouts"])
        ))
    }

    func test_noticeIsBoundToDisclosureVersion() throws {
        let (_, store) = try makeStores()
        store.acceptShareDay(ShareDayConsentScope(enabledCategoryIds: ["steps"], disclosureVersion: "0"))
        XCTAssertFalse(store.hasCurrentShareDayConsent(for: ShareDayConsentScope(enabledCategoryIds: ["steps"])))
        XCTAssertEqual(ShareDayConsentScope.currentDisclosureVersion, "1")
    }

    func test_categoryRoundTripAsksAgain() throws {
        let (preferences, store) = try makeStores()
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"])
        store.acceptShareDay(scope)

        preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        preferences.enabledCategoryIds = ["steps", "sleep"]

        XCTAssertFalse(store.hasCurrentShareDayConsent(for: scope))
    }

    func test_unchangedCategoriesKeepNotice() throws {
        let (preferences, store) = try makeStores()
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"])
        store.acceptShareDay(scope)
        preferences.enabledCategoryIds = ["sleep", "steps"]
        XCTAssertTrue(store.hasCurrentShareDayConsent(for: scope))
    }

    func test_resetClearsNoticeAndKeepsItSeparateFromDestinations() throws {
        let (preferences, store) = try makeStores()
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"])
        store.acceptShareDay(scope)
        store.invalidate(.telegram)
        store.invalidate(.github)
        store.invalidate(.webhook)
        XCTAssertTrue(store.hasCurrentShareDayConsent(for: scope))

        preferences.reset()
        XCTAssertFalse(store.hasCurrentShareDayConsent(for: scope))
    }

    func test_disclosureStatesHandOffRecallAndClipboardLifetime() {
        let disclosure = ShareDayDisclosure(scope: ShareDayConsentScope(enabledCategoryIds: ["workouts", "steps"]))
        XCTAssertEqual(disclosure.categorySummary, "steps, workouts")
        XCTAssertEqual(disclosure.notice[0], "The system share sheet hands the Health categories you selected to the app or person you pick.")
        XCTAssertTrue(disclosure.notice[1].contains("Pulse Commit cannot recall them"))
        XCTAssertTrue(disclosure.notice[2].contains("clipboard for 10 minutes"))
        XCTAssertEqual(ShareDayDisclosure.clipboardLifetime, 600)
    }
}
