import XCTest
import HealthCore
@testable import PulseCommit

private struct ContainerStubCategory: HealthCategory {
    let id: String
    var displayName: String { id }

    func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        [QuantitySampleDTO(
            categoryID: id,
            startDate: from.addingTimeInterval(60),
            endDate: from.addingTimeInterval(120),
            value: 10,
            unit: "count",
            sourceName: "Synthetic Phone",
            sourceBundleID: "com.example.synthetic"
        )]
    }

    func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        SummaryFragment(metrics: ["count": .int(samples.count)], unit: "count")
    }
}

@MainActor
final class ShareDayContainerTests: XCTestCase {
    private final class Counter { var orchestrators = 0 }

    private var root: URL!
    private var defaults: UserDefaults!
    private var counter: Counter!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-container-tests-\(UUID().uuidString)", isDirectory: true)
        let suite = "ShareDayContainerTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        counter = Counter()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeContainer() throws -> AppContainer {
        let counter = self.counter!
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = ["steps"]
        return AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: preferences,
            history: try HistoryStore.inMemory(),
            healthStore: HealthStoreClient(),
            registry: CategoryRegistry(categories: [ContainerStubCategory(id: "steps")]),
            consentStore: HealthExportConsentStore(defaults: defaults),
            orchestratorFactory: { container in
                counter.orchestrators += 1
                return Orchestrator(
                    windowResolver: ExportWindowResolver(),
                    pipeline: SnapshotPipeline(registry: container.registry, timezone: .current, deviceName: "x", appVersion: "x"),
                    sinks: [],
                    historyStore: container.history
                )
            }
        )
    }

    private func makeModel(for container: AppContainer, copied: @escaping @MainActor (String) -> Void = { _ in }) -> ShareDayModel {
        let builder = ShareDayBuilder(
            pipeline: SnapshotPipeline(
                registry: container.registry,
                timezone: .current,
                deviceName: "Synthetic Phone",
                appVersion: "1.2.0"
            )
        )
        let model = ShareDayModel(
            enabledCategoryIds: { container.preferences.enabledCategoryIds },
            hasNotice: { container.consentStore.hasCurrentShareDayConsent(for: $0) },
            acceptNotice: { container.consentStore.acceptShareDay($0) },
            build: { target, ids in try await builder.build(target, enabledCategoryIds: ids) },
            files: ShareTemporaryFiles(root: root),
            copy: copied
        )
        container.consentStore.bindShareDayInvalidation { [weak model] in
            MainActor.assumeIsolated { model?.abandon() }
        }
        return model
    }

    func test_completedSharesAddNoHistoryRowCursorOrRatingCountAndBuildNoOrchestrator() async throws {
        let container = try makeContainer()
        let cursor = Date(timeIntervalSince1970: 1_770_000_000)
        try container.history.setCursor(cursor)
        var copied: [String] = []
        let model = makeModel(for: container) { copied.append($0) }
        let owner = UUID()

        await model.perform(.copyMarkdown, for: .yesterday, owner: owner)
        await model.allowNoticeAndWait()
        model.noticeSheetDidDismiss()
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(model.status, .copied(.yesterday))

        await model.perform(.zip, for: .yesterday, owner: owner)
        let file = try XCTUnwrap(model.file)
        model.finishFileShare(id: file.id)

        XCTAssertTrue(try container.history.recentEntries(limit: 5).isEmpty)
        XCTAssertEqual(try container.history.cursor(), cursor)
        XCTAssertEqual(defaults.integer(forKey: "pulse_commit.review.successful_manual_exports"), 0)
        XCTAssertEqual(counter.orchestrators, 0)
    }

    func test_turningACategoryOnInvalidatesAPresentedFileAndTheNotice() async throws {
        let container = try makeContainer()
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps"])
        container.consentStore.acceptShareDay(scope)
        let model = makeModel(for: container)
        await model.perform(.zip, for: .yesterday, owner: UUID())
        let url = try XCTUnwrap(model.file?.url)

        container.preferences.enabledCategoryIds = ["steps", "sleep"]

        XCTAssertNil(model.file)
        XCTAssertFalse(model.isBusy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertFalse(container.consentStore.hasCurrentShareDayConsent(for: scope))
    }

    func test_resetAllDataInvalidatesAPendingShareAndItsFile() async throws {
        let container = try makeContainer()
        container.consentStore.acceptShareDay(ShareDayConsentScope(enabledCategoryIds: ["steps"]))
        let model = makeModel(for: container)
        await model.perform(.summaryFile, for: .yesterday, owner: UUID())
        let url = try XCTUnwrap(model.file?.url)

        container.preferences.reset()

        XCTAssertNil(model.file)
        XCTAssertEqual(model.status, .idle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func test_containerOwnsOneModelForEveryScreen() throws {
        let container = try makeContainer()
        XCTAssertTrue(container.shareDay === container.shareDay)
        let other = try makeContainer()
        XCTAssertFalse(container.shareDay === other.shareDay)
    }

    func test_containerModelIsInvalidatedByTheConsentStoreReset() async throws {
        let container = try makeContainer()
        let model = container.shareDay
        let owner = UUID()
        model.start(.zip, for: .today, owner: owner)
        XCTAssertNotNil(model.notice)

        container.preferences.enabledCategoryIds = ["steps", "sleep"]

        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isBusy)
    }
}
