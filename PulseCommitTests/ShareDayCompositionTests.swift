import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class ShareDayCompositionTests: XCTestCase {
    private func makeContainer() throws -> AppContainer {
        let suite = "ShareDayCompositionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let healthStore = HealthStoreClient()
        return AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: PreferencesStore(defaults: defaults),
            history: try HistoryStore.inMemory(),
            healthStore: healthStore,
            registry: DefaultRegistryFactory.make(store: healthStore),
            consentStore: HealthExportConsentStore(defaults: defaults),
            orchestratorFactory: AppContainer.defaultOrchestratorFactory(
                runGate: ExportRunGate(),
                healthStore: healthStore
            )
        )
    }

    func test_sharedPipelineKeepsTheExportConfiguration() throws {
        let container = try makeContainer()
        let timezone = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))

        let pipeline = AppContainer.defaultSnapshotPipeline(container: container, timezone: timezone)

        XCTAssertEqual(pipeline.timezone, timezone)
        XCTAssertEqual(pipeline.deviceName, UIDevice.current.name)
        XCTAssertEqual(
            pipeline.appVersion,
            (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        )
        XCTAssertEqual(
            pipeline.registry.all.map(\.id),
            DefaultRegistryFactory.make(
                store: container.healthStore,
                timezone: timezone,
                zoneConfiguration: container.preferences.heartRateZoneConfiguration
            ).all.map(\.id)
        )
    }

    func test_shareBuilderUsesTheSamePipelineConfigurationAsTheExporter() throws {
        let container = try makeContainer()
        let timezone = try XCTUnwrap(TimeZone(identifier: "Europe/Lisbon"))
        let exporter = AppContainer.defaultSnapshotPipeline(container: container, timezone: timezone)

        let share = container.shareDayBuilder(timezone: timezone).pipeline

        XCTAssertEqual(share.timezone, exporter.timezone)
        XCTAssertEqual(share.deviceName, exporter.deviceName)
        XCTAssertEqual(share.appVersion, exporter.appVersion)
        XCTAssertEqual(share.registry.all.map(\.id), exporter.registry.all.map(\.id))
    }

    func test_orchestratorFactoryAndShareBuildTheirPipelineInOnePlace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let composition = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/Composition/AppContainer+default.swift"),
            encoding: .utf8
        )
        XCTAssertEqual(composition.components(separatedBy: " SnapshotPipeline(").count - 1, 1)
        XCTAssertTrue(composition.contains("let pipeline = defaultSnapshotPipeline(container: container, timezone: tz)"))
        let share = try String(
            contentsOf: root.appendingPathComponent("PulseCommit/Share/AppContainer+Share.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(share.contains("AppContainer.defaultSnapshotPipeline(container: self, timezone: timezone)"))
        XCTAssertFalse(share.contains("Orchestrator("))
        XCTAssertFalse(share.contains("historyStore"))
    }

    func test_privacyTextsDescribeTheShareHandOff() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let policy = try String(contentsOf: root.appendingPathComponent("docs/legal/privacy-policy.md"), encoding: .utf8)
        XCTAssertTrue(policy.contains("Share a day and Copy as Markdown hand a day over without a destination."))
        XCTAssertTrue(policy.contains("The app or person you pick there receives the selected Health categories and can read, keep and pass them on."))
        XCTAssertTrue(policy.contains("Pulse Commit cannot recall them"))
        XCTAssertTrue(policy.contains("marked local-only so it does not sync to your other devices, with a 10 minute expiry"))
        XCTAssertTrue(policy.contains("The file handed to the share sheet uses iOS complete file protection and is deleted when the sheet closes."))
        XCTAssertTrue(policy.contains("Sharing a day adds no History entry."))

        let view = try String(contentsOf: root.appendingPathComponent("PulseCommit/UI/Settings/PrivacyView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("Sharing a day is your hand-off."))
        XCTAssertTrue(view.contains("Copy as Markdown puts the summary on this iPhone's clipboard for 10 minutes."))

        let listing = try String(contentsOf: root.appendingPathComponent("docs/store/listing.md"), encoding: .utf8)
        XCTAssertTrue(listing.contains("Share a day hands that ZIP or summary.md to the app or person you pick in the iOS share sheet, or copies the summary."))
        XCTAssertTrue(listing.contains("automatic finished-workout delivery you separately authorize, or a day you share."))
        XCTAssertTrue(policy.contains("or handed to the app or person you pick when you share a day."))
        XCTAssertFalse(policy.contains("\nOnly to destinations you set up yourself:"))

        let home = try String(contentsOf: root.appendingPathComponent("PulseCommit/UI/Home/HomeView.swift"), encoding: .utf8)
        XCTAssertTrue(home.contains("Health data leaves this iPhone only during an export or when you share a day;"))
    }
}
