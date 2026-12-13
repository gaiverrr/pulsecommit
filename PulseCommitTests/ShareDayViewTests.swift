import SwiftUI
import UIKit
import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class ShareDayViewTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-view-tests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    private func makeModel(buildError: ShareDayError? = nil, hold: Bool = false) -> ShareDayModel {
        ShareDayModel(
            enabledCategoryIds: { ["steps"] },
            hasNotice: { _ in true },
            acceptNotice: { _ in },
            build: { _, _ in
                if hold { try await Task.sleep(for: .seconds(30)) }
                if let buildError { throw buildError }
                return ShareDayPayload(dayKey: "2026-03-09", files: [
                    FileEntry(path: "2026-03-09/summary.md", data: Data("• Steps: 4,321".utf8))
                ])
            },
            files: ShareTemporaryFiles(root: root),
            copy: { _ in }
        )
    }

    @discardableResult
    private func render<V: View>(_ view: V, name: String, height: CGFloat = 812) throws -> UIImage {
        let host = UIHostingController(rootView: view)
        let frame = CGRect(x: 0, y: 0, width: 375, height: height)
        let window = UIWindow(frame: frame)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = frame
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: frame.size).image { _ in
            host.view.drawHierarchy(in: frame, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SHARE_DAY_RENDER_DIR"] {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        window.isHidden = true
        return image
    }

    private func homeView(configured: Bool, model: ShareDayModel) -> HomeView {
        HomeView(
            viewModel: HomeViewModel(
                runRequest: { _, _ in .success },
                enabledCategoryIds: { ["steps"] },
                enabledSinkIds: { configured ? ["telegram"] : [] }
            ),
            livePreview: nil,
            deviceName: "Synthetic Phone",
            appVersion: "1.2.0",
            timezoneAbbreviation: "UTC",
            healthPermissionRequestCompleted: true,
            telegramConfigured: configured,
            shareDay: model
        )
    }

    private func entry(days: [String], status: HistoryEntry.Status = .success) -> HistoryEntrySnapshot {
        HistoryEntrySnapshot(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_773_000_000),
            finishedAt: Date(timeIntervalSince1970: 1_773_000_009),
            status: status,
            sinks: ["telegram"],
            daysCovered: days,
            telegramMessageReference: "4242"
        )
    }

    func test_renderArtifacts() async throws {
        try render(
            ShareDayConsentSheet(
                scope: ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep", "workouts"]),
                onAllow: {},
                onDecline: {}
            ),
            name: "share-notice-375x812"
        )
        try render(homeView(configured: true, model: makeModel()), name: "home-share-section-375x1500", height: 1500)
        let longRun = (1...12).map { String(format: "2026-03-%02d", $0) }
        try render(
            HistoryDetailView(entry: entry(days: longRun), shareDay: makeModel()),
            name: "history-detail-share-12-days-375x1300",
            height: 1300
        )
    }

    func test_homeEmptyStateDrawsTheShareSectionWithBothDays() throws {
        let model = makeModel()
        var without = homeView(configured: false, model: model)
        without.shareDay = nil
        let plain = try render(without, name: "home-empty-without-share-375x1300", height: 1300)
        let shared = try render(homeView(configured: false, model: model), name: "home-empty-share-section-375x1300", height: 1300)
        XCTAssertNotEqual(plain.pngData(), shared.pngData())

        XCTAssertEqual(HomeView.shareDayHint, "VIA SHARE SHEET")
        XCTAssertEqual(
            HomeView.shareDayRows(isEmptyState: true, healthPermissionRequestCompleted: true).map(\.label),
            ["Today", "Yesterday"]
        )
    }

    func test_historyDetailSaysTheDayIsBuiltNow() throws {
        let run = entry(days: ["2026-03-08", "2026-03-09"])
        let plain = try render(HistoryDetailView(entry: run), name: "history-detail-without-share-375x812")
        let shared = try render(HistoryDetailView(entry: run, shareDay: makeModel()), name: "history-detail-share-idle-375x812")
        XCTAssertNotEqual(plain.pngData(), shared.pngData())

        XCTAssertEqual(HistoryDetailView.shareDayHint, "BUILT NOW")
        XCTAssertEqual(
            HistoryDetailView.shareDayCaption,
            "Read from Health now with your current categories. It can differ from what this run sent."
        )
        XCTAssertTrue(HistoryDetailView(entry: run).shareDayRows.allSatisfy { $0.detail == nil }, "the formats line is drawn once by the section, not per row")
    }

    func test_longRunsCollapseToTheLatestSevenDays() {
        let rows = (1...12).map { ShareDayRow(label: String(format: "2026-03-%02d", $0), target: .day(String(format: "2026-03-%02d", $0))) }

        XCTAssertEqual(ShareDaySection.visibleRows(rows, showsAll: false).map(\.label), Array(rows.suffix(7)).map(\.label))
        XCTAssertEqual(ShareDaySection.showAllLabel(for: rows, showsAll: false), "Show 5 earlier days")
        XCTAssertEqual(ShareDaySection.visibleRows(rows, showsAll: true), rows)
        XCTAssertNil(ShareDaySection.showAllLabel(for: rows, showsAll: true))

        let week = Array(rows.prefix(7))
        XCTAssertEqual(ShareDaySection.visibleRows(week, showsAll: false), week)
        XCTAssertNil(ShareDaySection.showAllLabel(for: week, showsAll: false))
    }

    func test_presentingASheetDoesNotFireOnDisappearOfThePresentingSection() throws {
        final class Probe: ObservableObject {
            @Published var presented = false
            var disappeared = 0
            var sheetAppeared = 0
        }
        struct Host: View {
            @ObservedObject var probe: Probe
            var body: some View {
                VStack { Text("section") }
                    .onDisappear { probe.disappeared += 1 }
                    .sheet(isPresented: $probe.presented) {
                        Text("sheet").onAppear { probe.sheetAppeared += 1 }
                    }
            }
        }
        let probe = Probe()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(probe: probe))
        window.makeKeyAndVisible()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        probe.presented = true
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))

        XCTAssertEqual(probe.sheetAppeared, 1, "the sheet was not presented, so this test proves nothing")
        XCTAssertEqual(probe.disappeared, 0)
        probe.presented = false
        RunLoop.main.run(until: Date().addingTimeInterval(1.0))
        window.isHidden = true
    }

    func test_cancelIsAnnounced() {
        XCTAssertEqual(ShareDaySection.cancelAnnouncement, "Sharing cancelled. Nothing was shared.")
    }

    func test_noticeKeepsBothButtonsOnScreenWithTheDefaultCategories() throws {
        let suite = "ShareDayViewTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let categories = PreferencesStore(defaults: defaults).enabledCategoryIds
        XCTAssertGreaterThan(categories.count, 10)
        let scope = ShareDayConsentScope(enabledCategoryIds: categories)
        for height in [667.0, 812.0] {
            let image = try render(
                ShareDayConsentSheet(scope: scope, onAllow: {}, onDecline: {}),
                name: "share-notice-default-categories-375x\(Int(height))",
                height: height
            )
            XCTAssertGreaterThan(accentPixels(in: image, fromY: height - 150, toY: height), 2_000, "the Allow button is not in the bottom area at \(height)pt")
        }
    }

    private func accentPixels(in image: UIImage, fromY: CGFloat, toY: CGFloat) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let scale = CGFloat(cgImage.height) / image.size.height
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        for y in Int(fromY * scale)..<min(height, Int(toY * scale)) {
            for x in 0..<width {
                let i = (y * width + x) * 4
                if pixels[i] > 130, pixels[i] < 200, pixels[i + 1] > 215, pixels[i + 2] < 120 { count += 1 }
            }
        }
        return count
    }

    func test_shareControlIsVisiblyDisabledWhileBusy() {
        XCTAssertEqual(ShareDaySection.controlColor(isBusy: false), Theme.accent)
        XCTAssertEqual(ShareDaySection.controlColor(isBusy: true), Theme.faint)
        XCTAssertNotEqual(Theme.faint, Theme.accent)
    }

    func test_buildingModelIsBusyAndCancellable() async {
        let model = makeModel(hold: true)
        let owner = UUID()
        model.start(.zip, for: .today, owner: owner)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.status, .building(.today))

        model.abandon()

        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.status, .idle)
    }

    func test_shareSheetExcludesSystemCopyAndFinishesOnlyWhenDone() {
        XCTAssertEqual(ActivityShareSheet.excludedActivityTypes, [.copyToPasteboard])
        XCTAssertTrue(ActivityShareSheet.shouldFinish(activityType: .airDrop, completed: true))
        XCTAssertTrue(ActivityShareSheet.shouldFinish(activityType: nil, completed: false))
        XCTAssertFalse(ActivityShareSheet.shouldFinish(activityType: .mail, completed: false))
    }

    func test_historyDetailOffersEachCoveredDayOnce() {
        let rows = HistoryDetailView(
            entry: entry(days: ["2026-03-08", "2026-03-09", "2026-03-08"]),
            shareDay: makeModel()
        ).shareDayRows
        XCTAssertEqual(rows.map(\.label), ["2026-03-08", "2026-03-09"])
        XCTAssertEqual(rows.map(\.target), [.day("2026-03-08"), .day("2026-03-09")])
        XCTAssertTrue(rows.allSatisfy(\.monospaced))
    }

    func test_historyDetailOffersNothingForRunsWithoutDays() {
        let run = entry(days: [], status: .failed)
        XCTAssertTrue(HistoryDetailView(entry: run, shareDay: makeModel()).shareDayRows.isEmpty)
    }

    func test_homeAlwaysOffersTodayAndYesterdayOncePermissionWasRequested() {
        let rows = HomeView.shareDayRows(isEmptyState: false, healthPermissionRequestCompleted: false)
        XCTAssertEqual(rows.map(\.target), [.today, .yesterday])
        XCTAssertEqual(rows.map(\.detail), ["since 00:00", "full day"])
        XCTAssertEqual(
            HomeView.shareDayRows(isEmptyState: true, healthPermissionRequestCompleted: true).map(\.target),
            [.today, .yesterday]
        )
        XCTAssertTrue(HomeView.shareDayRows(isEmptyState: true, healthPermissionRequestCompleted: false).isEmpty)
    }
}
