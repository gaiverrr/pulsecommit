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

    func test_sharedPipelinePassesTheHeartRateZoneConfigurationToWorkouts() throws {
        let container = try makeContainer()
        let zones = try XCTUnwrap(HeartRateZoneConfiguration(lowerBoundsBPM: [110, 130, 150, 170]))
        container.preferences.heartRateZoneConfiguration = zones

        for pipeline in [
            AppContainer.defaultSnapshotPipeline(container: container, timezone: .current),
            container.shareDayBuilder().pipeline
        ] {
            let workouts = try XCTUnwrap(pipeline.registry.all.first { $0.id == "workouts" })
            let stored = Mirror(reflecting: workouts).children.first { $0.label == "zoneConfiguration" }?.value
            XCTAssertEqual(stored as? HeartRateZoneConfiguration, zones)
        }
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
        XCTAssertTrue(policy.contains("deleted when the sheet closes or at the next launch."))
        XCTAssertTrue(policy.contains("The ZIP archive is built in memory, and routes inside it are GPS tracks."))
        XCTAssertTrue(policy.contains("The app or person you pick there receives the selected Health categories and can read, keep and pass them on."))
        XCTAssertTrue(policy.contains("Pulse Commit cannot recall them"))
        XCTAssertTrue(policy.contains("marked local-only so it does not sync to your other devices, with a 10 minute expiry"))
        XCTAssertTrue(policy.contains("Sharing a day adds no History entry."))

        let view = try String(contentsOf: root.appendingPathComponent("PulseCommit/UI/Settings/PrivacyView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("Share a day hands data to the app you pick."))
        XCTAssertTrue(view.contains("deleted when the sheet closes or at the next launch."))
        XCTAssertTrue(view.contains("Copy as Markdown puts the summary on this iPhone's clipboard for 10 minutes."))

        let listing = try String(contentsOf: root.appendingPathComponent("docs/store/listing.md"), encoding: .utf8)
        XCTAssertTrue(listing.contains("Share a day sends that ZIP or summary.md via the iOS share sheet, or copies the summary."))
        XCTAssertTrue(listing.contains("sent only for manual exports you trigger, a day you share, or automatic finished-workout delivery you separately authorize."))
        XCTAssertTrue(listing.contains("Remote copies remain until you delete them with the destination service."))
        XCTAssertTrue(policy.contains("or handed to the app or person you pick when you share a day."))
        XCTAssertFalse(policy.contains("\nOnly to destinations you set up yourself:"))

        let home = try String(contentsOf: root.appendingPathComponent("PulseCommit/UI/Home/HomeView.swift"), encoding: .utf8)
        XCTAssertTrue(home.contains("Health data leaves this iPhone only during an export or when you share a day;"))
    }
}
