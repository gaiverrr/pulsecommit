import SwiftUI
import UIKit
import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class ShareDayViewTests: XCTestCase {
    private func makeModel(status: ShareDayModel.Status = .idle) -> ShareDayModel {
        let model = ShareDayModel(
            enabledCategoryIds: { ["steps"] },
            hasNotice: { _ in true },
            acceptNotice: { _ in },
            build: { _, _ in ShareDayPayload(dayKey: "2026-03-09", files: []) }
        )
        model.status = status
        return model
    }

    private func render<V: View>(_ view: V, name: String, height: CGFloat = 812) throws {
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
        XCTAssertGreaterThan(png.count, 5_000)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["SHARE_DAY_RENDER_DIR"] {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
        }
        window.isHidden = true
    }

    func test_renderNoticeAtStandardAndLargerText() throws {
        let scope = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep", "workouts"])
        for (sizeName, size) in [("standard", DynamicTypeSize.large), ("larger-text", .accessibility1)] {
            try render(
                ShareDayConsentSheet(scope: scope, onAllow: {}, onDecline: {})
                    .environment(\.dynamicTypeSize, size),
                name: "share-notice-\(sizeName)-375x812"
            )
        }
    }

    func test_renderHomeWithShareSection() throws {
        let viewModel = HomeViewModel(
            runRequest: { _, _ in .success },
            enabledCategoryIds: { ["steps"] },
            enabledSinkIds: { ["telegram"] }
        )
        let view = HomeView(
            viewModel: viewModel,
            livePreview: nil,
            deviceName: "Synthetic Phone",
            appVersion: "1.2.0",
            timezoneAbbreviation: "UTC",
            healthPermissionRequestCompleted: true,
            telegramConfigured: true,
            shareDay: makeModel()
        )
        try render(view, name: "home-share-section-375x1400", height: 1400)
    }

    func test_renderHistoryDetailWithShareSectionStates() throws {
        let entry = HistoryEntrySnapshot(
            id: UUID(),
            startedAt: Date(timeIntervalSince1970: 1_773_000_000),
            finishedAt: Date(timeIntervalSince1970: 1_773_000_009),
            status: .success,
            sinks: ["telegram"],
            daysCovered: ["2026-03-08", "2026-03-09"],
            telegramMessageReference: "4242"
        )
        let states: [(String, ShareDayModel.Status)] = [
            ("idle", .idle),
            ("building", .building(.day("2026-03-08"))),
            ("copied", .copied(.day("2026-03-09"))),
            ("failed", .failed(.day("2026-03-09"), HealthHistoryCoverageError.limitedHistory.userMessage))
        ]
        for (name, status) in states {
            try render(
                HistoryDetailView(entry: entry, shareDay: makeModel(status: status)),
                name: "history-detail-share-\(name)-375x812"
            )
        }
    }

    func test_historyDetailOffersEachCoveredDayOnce() {
        let entry = HistoryEntrySnapshot(
            id: UUID(), startedAt: Date(), finishedAt: Date(), status: .success,
            sinks: ["github"], daysCovered: ["2026-03-08", "2026-03-09", "2026-03-08"]
        )
        let rows = HistoryDetailView(entry: entry, shareDay: makeModel()).shareDayRows
        XCTAssertEqual(rows.map(\.label), ["2026-03-08", "2026-03-09"])
        XCTAssertEqual(rows.map(\.target), [.day("2026-03-08"), .day("2026-03-09")])
        XCTAssertTrue(rows.allSatisfy(\.monospaced))
    }

    func test_historyDetailOffersNothingForRunsWithoutDays() {
        let entry = HistoryEntrySnapshot(
            id: UUID(), startedAt: Date(), finishedAt: Date(), status: .failed,
            sinks: ["github"], daysCovered: [], errorMessage: "sink failed"
        )
        XCTAssertTrue(HistoryDetailView(entry: entry, shareDay: makeModel()).shareDayRows.isEmpty)
    }

    func test_homeOffersShareOnlyForTodayAndYesterdayModes() {
        func targets(_ period: HomeViewModel.Period, empty: Bool = false, permission: Bool = true) -> [ShareDayTarget] {
            HomeView.shareDayRows(
                period: period,
                isEmptyState: empty,
                healthPermissionRequestCompleted: permission
            ).map(\.target)
        }
        XCTAssertEqual(targets(.today), [.today])
        XCTAssertEqual(targets(.yesterday), [.yesterday])
        XCTAssertEqual(targets(.last7Days), [])
        XCTAssertEqual(targets(.last30Days), [])
        XCTAssertEqual(targets(.custom), [])
        XCTAssertEqual(targets(.last7Days, empty: true), [.today, .yesterday])
        XCTAssertEqual(targets(.today, empty: true, permission: false), [])
    }

    func test_shareViewsUseOnlyExistingDesignTokens() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["PulseCommit/Share/ShareDaySection.swift", "PulseCommit/Consent/ShareDayConsentSheet.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertFalse(source.contains("Color("), path)
            XCTAssertFalse(source.contains(".shadow("), path)
            XCTAssertFalse(source.contains("spring"), path)
            XCTAssertFalse(source.contains("LinearGradient"), path)
        }
    }
}
