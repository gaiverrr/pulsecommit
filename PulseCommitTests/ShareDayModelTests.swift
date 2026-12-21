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
        var gate: CheckedContinuation<Void, Never>?
        var holdsBuild = false
        var holdsZip = false
        var payloadFiles: [FileEntry] = [
            FileEntry(path: "2026-03-09/summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8)),
            FileEntry(path: "2026-03-09/summary.md", data: Data("🫀 *Pulse Commit · 2026-03-09*\n\n• Steps: 4,321\n".utf8))
        ]

        func release() {
            gate?.resume()
            gate = nil
        }
    }

    private var root: URL!
    private var world: World!
    private let home = UUID()
    private let history = UUID()

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-model-tests-\(UUID().uuidString)", isDirectory: true)
        world = World()
    }

    override func tearDown() {
        world.release()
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
                if world.holdsBuild {
                    await withCheckedContinuation { world.gate = $0 }
                }
                world.onBuild?()
                if let error = world.buildError { throw error }
                return ShareDayPayload(dayKey: "2026-03-09", files: world.payloadFiles)
            },
            makeZip: { payload in
                if world.holdsZip {
                    await withCheckedContinuation { world.gate = $0 }
                }
                return try await payload.zipData()
            },
            isProtectedDataAvailable: { world.protectedDataAvailable },
            files: ShareTemporaryFiles(root: root),
            copy: { world.copied.append($0) }
        )
    }

    private func acceptCurrentNotice() {
        world.accepted = ShareDayConsentScope(enabledCategoryIds: world.categories)
    }

    private func waitForGate(file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<2_000 where world.gate == nil {
            await Task.yield()
        }
        XCTAssertNotNil(world.gate, "the build never reached the gate", file: file, line: line)
    }

    private func settle(_ model: ShareDayModel) async {
        for _ in 0..<200 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func shareDirectoryIsEmpty() -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).isEmpty
    }

    func test_firstUseShowsTheNoticeAndBuildsNothing() async {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)

        XCTAssertEqual(model.notice?.scope, ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        XCTAssertEqual(model.notice?.owner, home)
        XCTAssertNil(model.file)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertNil(world.accepted)
    }

    func test_copyAlsoWaitsForTheNotice() async {
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today, owner: home)
        XCTAssertNotNil(model.notice)
        XCTAssertTrue(world.copied.isEmpty)
    }

    func test_decliningTheNoticeSharesNothingAndAsksAgain() async throws {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        let id = try XCTUnwrap(model.notice?.id)
        model.declineNotice(id: id)
        model.noticeSheetDidDismiss()
        XCTAssertNil(model.notice)
        XCTAssertNil(world.accepted)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertFalse(model.isBusy)

        await model.perform(.zip, for: .today, owner: home)
        XCTAssertNotNil(model.notice)
    }

    func test_decliningAStaleNoticeIdLeavesTheCurrentNoticeAlone() async {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        model.declineNotice(id: "some-earlier-notice")
        XCTAssertNotNil(model.notice)
    }

    func test_fileIsHeldUntilTheNoticeSheetHasFinishedDismissing() async throws {
        let model = makeModel()
        await model.perform(.summaryFile, for: .day("2026-03-09"), owner: history)
        await model.allowNoticeAndWait()

        XCTAssertEqual(world.accepted, ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"]))
        XCTAssertEqual(world.builds.count, 1)
        XCTAssertNil(model.notice)
        XCTAssertNil(model.file, "the share sheet must not be requested while the notice is still on screen")
        XCTAssertTrue(model.isBusy)

        model.noticeSheetDidDismiss()

        let file = try XCTUnwrap(model.file)
        XCTAssertEqual(file.owner, history)
        XCTAssertEqual(file.url.lastPathComponent, "pulse-commit-2026-03-09-summary.md")
        XCTAssertEqual(try Data(contentsOf: file.url), world.payloadFiles[1].data)
    }

    func test_lateNoticeDismissalWritesDoNotRemoveTheFile() async throws {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        let noticeID = try XCTUnwrap(model.notice?.id)
        await model.allowNoticeAndWait()
        model.noticeSheetDidDismiss()
        let file = try XCTUnwrap(model.file)

        model.declineNotice(id: noticeID)
        model.noticeSheetDidDismiss()

        XCTAssertEqual(model.file, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
    }

    func test_closingAnotherFileSheetDoesNotRemoveTheCurrentFile() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        let file = try XCTUnwrap(model.file)

        model.finishFileShare(id: UUID())

        XCTAssertEqual(model.file, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
    }

    func test_categoriesChangedWhileTheNoticeWasOpenAreNotAccepted() async {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        world.categories = ["steps"]
        await model.allowNoticeAndWait()

        XCTAssertNil(world.accepted)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
    }

    func test_zipIsWrittenUnderTheTelegramArchiveNameAndRemovedWhenTheSheetCloses() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .yesterday, owner: home)

        let file = try XCTUnwrap(model.file)
        XCTAssertEqual(file.url.lastPathComponent, "pulse-commit-2026-03-09.zip")
        XCTAssertEqual(Array(try Data(contentsOf: file.url).prefix(2)), Array("PK".utf8))
        XCTAssertEqual(model.status, .idle)

        model.finishFileShare(id: file.id)

        XCTAssertNil(model.file)
        XCTAssertFalse(model.isBusy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.deletingLastPathComponent().path))
        model.finishFileShare(id: file.id)
    }

    func test_copyPutsThePlainMarkdownOfSummaryFileOnThePasteboardSeam() async {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today, owner: home)

        XCTAssertEqual(world.copied, ["🫀 *Pulse Commit · 2026-03-09*\n\n• Steps: 4,321\n"])
        XCTAssertEqual(model.status, .copied(.today))
        XCTAssertNil(model.file)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(shareDirectoryIsEmpty())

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

    func test_copyWritesPlainTextToARealPasteboard() throws {
        let pasteboard = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("share-day-tests-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        ShareDayPasteboard.copy("• Steps: 4,321", to: pasteboard)

        XCTAssertEqual(pasteboard.string, "• Steps: 4,321")
        XCTAssertEqual(pasteboard.numberOfItems, 1)
    }

    func test_abandonDuringTheBuildPresentsNothingAndTheNextShareWorks() async throws {
        acceptCurrentNotice()
        world.holdsBuild = true
        let model = makeModel()
        model.start(.zip, for: .day("2026-03-09"), owner: history)
        await waitForGate()
        XCTAssertEqual(model.status, .building(.day("2026-03-09")))

        model.abandon(ifOwnedBy: history)
        XCTAssertEqual(model.status, .idle)
        world.holdsBuild = false
        world.release()
        await settle(model)

        XCTAssertNil(model.file)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.status, .idle)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(shareDirectoryIsEmpty())

        await model.perform(.zip, for: .today, owner: home)
        XCTAssertEqual(model.file?.owner, home)
    }

    func test_abandonDuringTheZipStepLeavesNoFile() async {
        acceptCurrentNotice()
        world.holdsZip = true
        let model = makeModel()
        model.start(.zip, for: .today, owner: home)
        await waitForGate()

        model.abandon()
        world.release()
        await settle(model)

        XCTAssertNil(model.file)
        XCTAssertTrue(shareDirectoryIsEmpty())
        XCTAssertEqual(model.status, .idle)
    }

    func test_abandonDuringACopyBuildWritesNothingToTheClipboard() async {
        acceptCurrentNotice()
        world.holdsBuild = true
        let model = makeModel()
        model.start(.copyMarkdown, for: .today, owner: home)
        await waitForGate()

        model.abandon()
        world.release()
        await settle(model)

        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.status, .idle)
    }

    func test_cancellationThatDidNotComeFromAbandonFailsTheStatus() async {
        acceptCurrentNotice()
        let world = self.world!
        let model = ShareDayModel(
            enabledCategoryIds: { world.categories },
            hasNotice: { world.accepted == $0 },
            acceptNotice: { world.accepted = $0 },
            build: { _, _ in throw CancellationError() },
            files: ShareTemporaryFiles(root: root),
            copy: { world.copied.append($0) }
        )

        await model.perform(.zip, for: .today, owner: home)

        XCTAssertEqual(model.status, .failed(.today, ShareDayError.buildFailed.errorDescription!))
        XCTAssertFalse(model.isBusy)
    }

    func test_newShareRemovesLeftoversBeforeItWrites() async throws {
        acceptCurrentNotice()
        let leftover = try ShareTemporaryFiles(root: root).write(Data("old".utf8), named: "old.zip")
        let model = makeModel()

        await model.perform(.zip, for: .today, owner: home)

        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        let url = try XCTUnwrap(model.file?.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 1)
    }

    func test_anotherSectionAppearingKeepsAShareWhoseSheetIsOpen() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .day("2026-03-09"), owner: history)
        let file = try XCTUnwrap(model.file)

        model.sectionDidAppear(owner: home)

        XCTAssertEqual(model.file, file)
        XCTAssertTrue(model.owns(history))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.url.path))
    }

    func test_abandonByAnotherSectionIsIgnored() async {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        model.abandon(ifOwnedBy: history)
        XCTAssertNotNil(model.file)
    }

    func test_abandonRemovesAPresentedFileAndAPendingNotice() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        let url = try XCTUnwrap(model.file?.url)

        model.abandon()

        XCTAssertNil(model.file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(shareDirectoryIsEmpty())

        world.accepted = nil
        await model.perform(.zip, for: .today, owner: home)
        XCTAssertNotNil(model.notice)
        model.abandon()
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isBusy)
    }

    func test_anotherSectionAppearingAbandonsAnOrphanedShare() async {
        acceptCurrentNotice()
        world.holdsBuild = true
        let model = makeModel()
        model.start(.zip, for: .today, owner: home)
        await waitForGate()

        model.sectionDidAppear(owner: history)
        world.release()
        await settle(model)

        XCTAssertNil(model.file)
        XCTAssertEqual(model.status, .idle)
        XCTAssertFalse(model.owns(home))
    }

    func test_sectionAppearingClearsAFailedStatus() async {
        acceptCurrentNotice()
        world.buildError = .buildFailed
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.buildFailed.errorDescription!))

        model.sectionDidAppear(owner: home)

        XCTAssertEqual(model.status, .idle)
    }

    func test_categoryChangeAfterTheBuildIsCaughtWhenTheSheetAppears() async throws {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        let file = try XCTUnwrap(model.file)

        world.categories = ["steps"]
        model.fileSheetDidAppear(id: file.id)

        XCTAssertNil(model.file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path))
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
        XCTAssertTrue(model.owns(home))
    }

    func test_noticeWithdrawnOrLockBeforeTheSheetAppearsRemovesTheFile() async throws {
        for change in ["notice", "lock"] {
            world.protectedDataAvailable = true
            acceptCurrentNotice()
            let model = makeModel()
            await model.perform(.summaryFile, for: .today, owner: home)
            let file = try XCTUnwrap(model.file, change)
            if change == "notice" { world.accepted = nil } else { world.protectedDataAvailable = false }

            model.fileSheetDidAppear(id: file.id)

            XCTAssertNil(model.file, change)
            XCTAssertTrue(shareDirectoryIsEmpty(), change)
        }
    }

    func test_categoryChangeWhileTheNoticeDismissesNeverShowsTheFile() async {
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        await model.allowNoticeAndWait()
        world.categories = ["steps"]

        model.noticeSheetDidDismiss()

        XCTAssertNil(model.file)
        XCTAssertTrue(shareDirectoryIsEmpty())
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
    }

    func test_categoriesChangedDuringTheBuildHandNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.categories = ["steps"] }
        for action in ShareDayAction.allCases {
            world.categories = ["steps", "sleep"]
            let model = makeModel()
            await model.perform(action, for: .today, owner: home)
            XCTAssertNil(model.file, action.rawValue)
            XCTAssertTrue(world.copied.isEmpty, action.rawValue)
            XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!), action.rawValue)
            XCTAssertTrue(shareDirectoryIsEmpty(), action.rawValue)
        }
    }

    func test_noticeWithdrawnDuringTheBuildHandsNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.accepted = nil }
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today, owner: home)
        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.categoriesChanged.errorDescription!))
    }

    func test_lockBeforeTheHandOffHandsNothingOver() async {
        acceptCurrentNotice()
        world.onBuild = { [world] in world?.protectedDataAvailable = false }
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        XCTAssertNil(model.file)
        XCTAssertTrue(shareDirectoryIsEmpty())
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.deviceLocked.errorDescription!))
    }

    func test_secondShareIsIgnoredWhileOneIsPending() async {
        acceptCurrentNotice()
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        await model.perform(.copyMarkdown, for: .yesterday, owner: history)
        XCTAssertEqual(world.builds.count, 1)
        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.file?.owner, home)
    }

    func test_builderErrorsAreShownForTheirDay() async {
        acceptCurrentNotice()
        world.buildError = .coverage(.limitedHistory)
        let model = makeModel()
        await model.perform(.zip, for: .day("2026-03-01"), owner: history)
        XCTAssertEqual(
            model.status,
            .failed(.day("2026-03-01"), "Health history does not cover this day for an enabled category. Nothing was shared. Allow Full History in Health settings or turn that category off.")
        )
        XCTAssertNil(model.file)
        XCTAssertFalse(model.isBusy)
    }

    func test_noEnabledCategoriesFailsWithoutNoticeOrBuild() async {
        world.categories = []
        let model = makeModel()
        await model.perform(.zip, for: .today, owner: home)
        XCTAssertNil(model.notice)
        XCTAssertTrue(world.builds.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.noCategories.errorDescription!))
    }

    func test_missingSummaryFileSharesNothing() async {
        acceptCurrentNotice()
        world.payloadFiles = [FileEntry(path: "2026-03-09/summary.json", data: Data("{}".utf8))]
        let model = makeModel()
        await model.perform(.copyMarkdown, for: .today, owner: home)
        XCTAssertTrue(world.copied.isEmpty)
        XCTAssertEqual(model.status, .failed(.today, ShareDayError.buildFailed.errorDescription!))
    }

    func test_actionsUseTheIssueLabelsAndSFSymbols() {
        XCTAssertEqual(ShareDayAction.allCases.map(\.title), ["Share ZIP", "Share summary.md", "Copy as Markdown"])
        for action in ShareDayAction.allCases {
            XCTAssertNotNil(UIImage(systemName: action.systemImage), action.systemImage)
        }
    }

    func test_statusAnnouncementsForVoiceOver() {
        let label: (ShareDayTarget) -> String = { _ in "Today" }
        XCTAssertNil(ShareDayStatus.idle.announcement(label: label))
        XCTAssertEqual(ShareDayStatus.building(.today).announcement(label: label), "Reading Health for Today.")
        XCTAssertEqual(ShareDayStatus.copied(.today).announcement(label: label), "Copied. Clipboard clears in 10 minutes.")
        XCTAssertEqual(ShareDayStatus.failed(.today, "Nothing was shared.").announcement(label: label), "Nothing was shared.")
    }
}
