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
        XCTAssertEqual(disclosure.title, "Share this day outside Pulse Commit?")
        XCTAssertEqual(disclosure.allowLabel, "Allow sharing")
        XCTAssertEqual(disclosure.notice[0], "The iOS share sheet hands a file with your selected Health categories to the app or person you pick.")
        XCTAssertTrue(disclosure.notice[1].contains("Pulse Commit cannot recall it"))
        XCTAssertTrue(disclosure.notice[2].contains("clipboard for 10 minutes"))
        XCTAssertEqual(disclosure.formats, [
            "ZIP: summary.json, summary.md, samples/*.json, workouts, routes",
            "summary.md",
            "Markdown text on the clipboard"
        ])
        XCTAssertTrue(disclosure.contents.contains("Routes are GPS tracks."))
        XCTAssertTrue(disclosure.contents.contains("this iPhone's name"))
        XCTAssertTrue(disclosure.contents.contains("source app and device names"))
        XCTAssertEqual(disclosure.repeats, "Asked again when you turn a category on or off, or after Reset all data.")
        XCTAssertEqual(ShareDayDisclosure.clipboardLifetime, 600)
    }

    func test_resetNotifiesTheBoundShareInvalidation() throws {
        let (preferences, store) = try makeStores()
        final class Counter: @unchecked Sendable { var count = 0 }
        let counter = Counter()
        store.bindShareDayInvalidation { counter.count += 1 }

        store.acceptShareDay(ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        store.invalidate(.telegram)
        XCTAssertEqual(counter.count, 0)

        preferences.enabledCategoryIds = ["steps"]
        XCTAssertEqual(counter.count, 1)
        preferences.enabledCategoryIds = ["steps"]
        XCTAssertEqual(counter.count, 1)
        store.reset()
        XCTAssertEqual(counter.count, 2)
    }
}
