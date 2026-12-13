import XCTest
import HealthCore
import UIKit
@testable import PulseCommit

@MainActor
final class ShareDayModelTests: XCTestCase {
    private final class World {
        var categories: Set<String> = ["steps", "sleep"]
        var accepted: ShareDayConsentScope?
        var builds: [(ShareDayTarget, Set<String>)] = []
        var copied: [String] = []
        var protectedDataAvailable = true
        var buildError: ShareDayError?
        var onBuild: (() -> Void)?
        var payloadFiles: [FileEntry] = [
            FileEntry(path: "2026-03-09/summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8)),
            FileEntry(path: "2026-03-09/summary.md", data: Data("# Pulse Commit · 2026-03-09\n\n- steps: 4321\n".utf8))
        ]
    }

    private var root: URL!
    private var world: World!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-model-tests-\(UUID().uuidString)", isDirectory: true)
        world = World()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeModel() -> ShareDayModel {
        let world = self.world!
        return ShareDayModel(
            enabledCategoryIds: { world.categories },
            hasNotice: { world.accepted == $0 },
            acceptNotice: { world.accepted = $0 },
            build: { target, categories in
                world.builds.append((target, categories))
                world.onBuild?()
                if let error = world.buildError { throw error }
                return ShareDayPayload(dayKey: "2026-03-09", files: world.payloadFiles)
            },
            isProtectedDataAvailable: { world.protectedDataAvailable },
            files: ShareTemporaryFiles(root: root),
            copy: { world.copied.append($0) }
        )
    }

    private func acceptCurrentNotice() {
        world.accepted = ShareDayConsentScope(enabledCategoryIds: world.categories)
    }

    private func presentedFile(_ model: ShareDayModel) -> URL? {
        if case .file(let file) = model.presentation { return file.url }
        return nil
    }

    func test_firstUseShowsTheNoticeAndBuildsNothing() async {
        let model = makeModel()
        await model.perform(.zip, for: .today)

        guard case .notice(let notice) = model.presentation else { return XCTFail("notice expected") }
        XCTAssertEqual(notice.scope, ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertNil(world.accepted)
    }

    func test_copyAlsoWaitsForTheNotice() async {
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today)
        guard case .notice = model.presentation else { return XCTFail("notice expected") }
        XCTAssertTrue(world.copied.isEmpty)
    }

    func test_decliningTheNoticeSharesNothingAndAsksAgain() async {
        let model = makeModel()
        await model.perform(.zip, for: .today)
        model.declineNotice()
        XCTAssertNil(model.presentation)
        XCTAssertNil(world.accepted)
        XCTAssertTrue(world.builds.isEmpty)

        await model.perform(.zip, for: .today)
        guard case .notice = model.presentation else { return XCTFail("notice expected again") }
    }

    func test_allowingTheNoticeContinuesWithTheChosenActionOnce() async throws {
        let model = makeModel()
        await model.perform(.summaryFile, for: .day("2026-03-09"))
        await model.allowNotice()

        XCTAssertEqual(world.accepted, ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        XCTAssertEqual(world.builds.count, 1)
        XCTAssertEqual(world.builds.first?.0, .day("2026-03-09"))
        XCTAssertEqual(world.builds.first?.1, ["steps", "sleep"])
        let url = try XCTUnwrap(presentedFile(model))
        XCTAssertEqual(url.lastPathComponent, "pulse-commit-2026-03-09-summary.md")
        XCTAssertEqual(try Data(contentsOf: url), world.payloadFiles[1].data)

        model.finishFileShare()
        await model.perform(.summaryFile, for: .day("2026-03-09"))
        XCTAssertNotNil(presentedFile(model))
        XCTAssertEqual(world.builds.count, 2)
    }

    func test_categoriesChangedWhileTheNoticeWasOpenAreNotAccepted() async {
        let model = makeModel()
        await model.perform(.zip, for: .today)
        world.categories = ["steps"]
        await model.allowNotice()

        XCTAssertNil(world.accepted)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertNil(model.presentation)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
    }

    func test_zipIsWrittenUnderTheTelegramArchiveNameAndRemovedWhenTheSheetCloses() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .yesterday)

        let url = try XCTUnwrap(presentedFile(model))
        XCTAssertEqual(url.lastPathComponent, "pulse-commit-2026-03-09.zip")
        XCTAssertEqual(Array(try Data(contentsOf: url).prefix(2)), Array("PK".utf8))
        XCTAssertEqual(model.status, .idle)

        model.finishFileShare()

        XCTAssertNil(model.presentation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        model.finishFileShare()
    }

    func test_copyPutsThePlainMarkdownOfSummaryFileOnThePasteboardSeam() async {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today)

        XCTAssertEqual(world.copied, ["# Pulse Commit · 2026-03-09\n\n- steps: 4321\n"])
        XCTAssertEqual(model.status, .copied(.today))
        XCTAssertNil(model.presentation)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))

        model.clearStatus(ifCopied: .today)
        XCTAssertEqual(model.status, .idle)
    }

    func test_pasteboardOptionsAreLocalOnlyWithTenMinuteExpiry() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let options = ShareDayPasteboard.options(now: now)
        XCTAssertEqual(options[.localOnly] as? Bool, true)
        XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(600))
        XCTAssertEqual(options.count, 2)
    }

    func test_categoriesChangedDuringTheBuildHandNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.categories = ["steps"] }
        for action in ShareDayAction.allCases {
            world.categories = ["steps", "sleep"]
            let model = makeModel()
            await model.perform(action, for: .today)
            XCTAssertNil(model.presentation, action.rawValue)
            XCTAssertTrue(world.copied.isEmpty, action.rawValue)
            XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!), action.rawValue)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func test_noticeWithdrawnDuringTheBuildHandsNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.accepted = nil }
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today)
        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
    }

    func test_lockBeforeTheHandOffHandsNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.protectedDataAvailable = false }
        let model = makeModel()
        await model.perform(.zip, for: .today)
        XCTAssertNil(model.presentation)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.deviceLocked.errorDescription!))
    }

    func test_builderErrorsAreShownForTheirDay() async {
        acceptCurrentNotice()
        world.buildError = .coverage(.limitedHistory)
        let model = makeModel()
        await model.perform(.zip, for: .day("2026-03-01"))
        XCTAssertEqual(
            model.status,
            .failed(.day("2026-03-01"), HealthHistoryCoverageError.limitedHistory.userMessage)
        )
        XCTAssertNil(model.presentation)
    }

    func test_noEnabledCategoriesFailsWithoutNoticeOrBuild() async {
        world.categories = []
        let model = makeModel()
        await model.perform(.zip, for: .today)
        XCTAssertNil(model.presentation)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.noCategories.errorDescription!))
    }

    func test_missingSummaryFileSharesNothing() async {
        acceptCurrentNotice()
        world.payloadFiles = [FileEntry(path: "2026-03-09/summary.json", data: Data("{}".utf8))]
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today)
        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.buildFailed.errorDescription!))
    }

    func test_actionsUseTheIssueLabelsAndSFSymbols() {
        XCTAssertEqual(ShareDayAction.allCases.map(\.title), ["Share ZIP", "Share summary.md", "Copy as Markdown"])
        for action in ShareDayAction.allCases {
            XCTAssertNotNil(UIImage(systemName: action.systemImage), action.systemImage)
        }
    }

    func test_containerModelSharesWithoutHistoryRowCursorChangeOrRatingCount() async throws {
        let suite = "ShareDayModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        let history = try HistoryStore.inMemory()
        let container = AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: preferences,
            history: history,
            healthStore: HealthStoreClient(),
            registry: CategoryRegistry(categories: []),
            consentStore: HealthExportConsentStore(defaults: defaults),
            orchestratorFactory: { _ in fatalError("share must not build an orchestrator") }
        )
        let model = ShareDayModel(container: container)

        await model.perform(.copyMarkdown, for: .today)

        guard case .notice(let notice) = model.presentation else { return XCTFail("notice expected") }
        XCTAssertEqual(Set(notice.scope.enabledCategoryIds), preferences.enabledCategoryIds)
        model.declineNotice()
        XCTAssertTrue(try history.recentEntries(limit: 5).isEmpty)
        XCTAssertNil(try history.cursor())
        XCTAssertFalse(container.consentStore.hasCurrentShareDayConsent(for: notice.scope))
        XCTAssertEqual(defaults.integer(forKey: "pulse_commit.review.successful_manual_exports"), 0)
    }
}
