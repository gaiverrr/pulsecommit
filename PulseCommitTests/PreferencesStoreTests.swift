import XCTest
import HealthCore
@testable import PulseCommit

final class PreferencesStoreTests: XCTestCase {
    private func makeDefaults(_ name: String = #function) -> UserDefaults {
        let suite = "PreferencesStoreTests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func test_reviewPromptFiresOnlyAtSuccessfulExportMilestonesAndResetClearsTheCount() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)

        let prompts = (1...50).filter { _ in store.recordSuccessfulManualExport() }
        XCTAssertEqual(prompts, [3, 15, 50])
        XCTAssertFalse(PreferencesStore(defaults: defaults).recordSuccessfulManualExport())

        store.reset()
        XCTAssertFalse(store.recordSuccessfulManualExport())
        XCTAssertFalse(store.recordSuccessfulManualExport())
        XCTAssertTrue(store.recordSuccessfulManualExport())
    }

    func test_agentFiles_onForNewInstallWhenReadFirst() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        XCTAssertTrue(store.githubAgentFilesEnabled)
        _ = store.enabledCategoryIds
        XCTAssertTrue(PreferencesStore(defaults: defaults).githubAgentFilesEnabled)
    }

    func test_agentFiles_onForNewInstallWhenCategoriesAreReadFirst() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        _ = store.enabledCategoryIds
        XCTAssertTrue(store.githubAgentFilesEnabled)
        XCTAssertTrue(PreferencesStore(defaults: defaults).githubAgentFilesEnabled)
    }

    func test_agentFiles_onForNewInstallWhenCategoriesAreWrittenFirst() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        store.enabledCategoryIds = ["steps"]
        XCTAssertTrue(store.githubAgentFilesEnabled)
    }

    func test_agentFiles_offAfterAnUpdateUntilTurnedOn() {
        let defaults = makeDefaults()
        defaults.set(["steps"], forKey: PreferencesStore.Key.enabledCategoryIds)
        defaults.set(true, forKey: PreferencesStore.Key.seeded)
        let store = PreferencesStore(defaults: defaults)

        XCTAssertFalse(store.githubAgentFilesEnabled)
        _ = store.enabledCategoryIds
        XCTAssertFalse(store.githubAgentFilesEnabled)

        store.githubAgentFilesEnabled = true
        XCTAssertTrue(PreferencesStore(defaults: defaults).githubAgentFilesEnabled)
        store.githubAgentFilesEnabled = false
        XCTAssertFalse(PreferencesStore(defaults: defaults).githubAgentFilesEnabled)
    }

    func test_agentFiles_toggleKeepsExportConsent() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        let consent = HealthExportConsentStore(defaults: defaults)
        store.bindConsentStore(consent)
        let scope = HealthExportConsentScope(
            destination: .github(owner: "o", repo: "r", branch: "main", subdir: ""),
            enabledCategoryIds: store.enabledCategoryIds
        )
        consent.accept(scope)
        XCTAssertTrue(consent.hasCurrentConsent(for: scope))

        store.githubAgentFilesEnabled = false
        store.githubAgentFilesEnabled = true

        XCTAssertTrue(consent.hasCurrentConsent(for: scope))
    }

    func test_agentFilesPendingDays_areBoundToTheDestinationAndClearedByReset() async {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        let main = store.agentFilesPendingStore(owner: "o", repo: "r", branch: "main", subdir: "")
        let other = store.agentFilesPendingStore(owner: "o", repo: "r", branch: "main", subdir: "health")

        await main.setPendingDays(["2026-05-12", "2026-05-13"])
        let again = await PreferencesStore(defaults: defaults)
            .agentFilesPendingStore(owner: "o", repo: "r", branch: "main", subdir: "")
            .pendingDays()
        XCTAssertEqual(again, ["2026-05-12", "2026-05-13"])
        let elsewhere = await other.pendingDays()
        XCTAssertEqual(elsewhere, [])

        await other.setPendingDays(["2026-05-01"])
        await main.setPendingDays([])
        let cleared = await main.pendingDays()
        XCTAssertEqual(cleared, [])

        store.reset()
        let afterReset = await other.pendingDays()
        XCTAssertEqual(afterReset, [])
    }

    func test_agentFiles_resetReturnsToTheNewInstallDefault() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        _ = store.enabledCategoryIds
        store.githubAgentFilesEnabled = false
        store.reset()
        XCTAssertTrue(store.githubAgentFilesEnabled)
    }

    func test_enabledCategoryIds_seedsAllMVPIdsOnFirstRead() {
        let store = PreferencesStore(defaults: makeDefaults())
        let ids = store.enabledCategoryIds
        XCTAssertEqual(ids, PreferencesStore.defaultCategoryIds)
        XCTAssertEqual(ids.count, 19)
    }

    func test_healthPermissionNoticeDismissal_persistsAcrossStoresAndResetRestoresIt() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)

        XCTAssertFalse(store.healthPermissionNoticeDismissed)

        store.healthPermissionNoticeDismissed = true
        XCTAssertTrue(PreferencesStore(defaults: defaults).healthPermissionNoticeDismissed)

        store.reset()
        XCTAssertFalse(PreferencesStore(defaults: defaults).healthPermissionNoticeDismissed)
    }

    func test_zoneBoundariesRoundTripAndReset() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.heartRateZoneConfiguration)
        let configuration = HeartRateZoneConfiguration(lowerBoundsBPM: [100, 120, 140, 160])!
        store.heartRateZoneConfiguration = configuration
        XCTAssertEqual(store.heartRateZoneConfiguration, configuration)
        store.reset()
        XCTAssertNil(store.heartRateZoneConfiguration)
    }

    func test_invalidStoredZoneBoundariesAreIgnored() {
        let defaults = makeDefaults()
        defaults.set([120, 100, 140, 160], forKey: PreferencesStore.Key.heartRateZoneBounds)
        XCTAssertNil(PreferencesStore(defaults: defaults).heartRateZoneConfiguration)
    }

    func test_enabledCategoryIds_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        store.enabledCategoryIds = ["steps", "sleep"]
        XCTAssertEqual(store.enabledCategoryIds, ["steps", "sleep"])
    }

    func test_enabledCategoryIds_canBeClearedWithoutReseeding() {
        let store = PreferencesStore(defaults: makeDefaults())
        store.enabledCategoryIds = []
        XCTAssertEqual(store.enabledCategoryIds, [])
    }



    func test_telegramVerbosity_defaultsStandard_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertEqual(store.telegramVerbosity, "standard")
        store.telegramVerbosity = "compact"
        XCTAssertEqual(store.telegramVerbosity, "compact")
    }

    func test_githubOwner_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.githubOwner)
        store.githubOwner = "octocat"
        XCTAssertEqual(store.githubOwner, "octocat")
        store.githubOwner = nil
        XCTAssertNil(store.githubOwner)
    }

    func test_githubRepo_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.githubRepo)
        store.githubRepo = "health-export"
        XCTAssertEqual(store.githubRepo, "health-export")
        store.githubRepo = nil
        XCTAssertNil(store.githubRepo)
    }

    func test_githubBranch_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.githubBranch)
        store.githubBranch = "main"
        XCTAssertEqual(store.githubBranch, "main")
        store.githubBranch = nil
        XCTAssertNil(store.githubBranch)
    }

    func test_githubSubdir_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.githubSubdir)
        store.githubSubdir = "data/health"
        XCTAssertEqual(store.githubSubdir, "data/health")
        store.githubSubdir = nil
        XCTAssertNil(store.githubSubdir)
    }

    func test_telegramThreadId_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.telegramThreadId)
        store.telegramThreadId = 42
        XCTAssertEqual(store.telegramThreadId, 42)
        store.telegramThreadId = -7
        XCTAssertEqual(store.telegramThreadId, -7)
        store.telegramThreadId = nil
        XCTAssertNil(store.telegramThreadId)
    }

    func test_githubExportEnabled_defaultsTrue_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertTrue(store.githubExportEnabled)
        store.githubExportEnabled = false
        XCTAssertFalse(store.githubExportEnabled)
        store.githubExportEnabled = true
        XCTAssertTrue(store.githubExportEnabled)
    }

    func test_telegramExportEnabled_defaultsTrue_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertTrue(store.telegramExportEnabled)
        store.telegramExportEnabled = false
        XCTAssertFalse(store.telegramExportEnabled)
        store.telegramExportEnabled = true
        XCTAssertTrue(store.telegramExportEnabled)
    }

    func test_exportEnabledFlags_useDocumentedUserDefaultsKeys() {
        let defaults = makeDefaults()
        let store = PreferencesStore(defaults: defaults)
        store.githubExportEnabled = false
        store.telegramExportEnabled = false
        XCTAssertEqual(defaults.bool(forKey: "pulse_commit.github.export_enabled"), false)
        XCTAssertEqual(defaults.bool(forKey: "pulse_commit.telegram.export_enabled"), false)
    }

    func test_githubInstallationId_defaultsNil_roundTrip() {
        let store = PreferencesStore(defaults: makeDefaults())
        XCTAssertNil(store.githubInstallationId)
        store.githubInstallationId = 12345678
        XCTAssertEqual(store.githubInstallationId, 12345678)
        store.githubInstallationId = nil
        XCTAssertNil(store.githubInstallationId)
    }
}
