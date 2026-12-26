import SwiftUI
import UIKit
import XCTest
@testable import PulseCommit

@MainActor
final class DestinationScopeRenderTests: XCTestCase {
    func test_renderWorkoutsOnlyWebhook() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: true)
        try await capture("webhook-workouts-only-daily", WebhookDestinationView(), fixture, height: 1_900)
        try await capture("webhook-workouts-only-top", WebhookDestinationView(), fixture)
        try await capture("destinations-workouts-only", DestinationsView(path: .constant([])), fixture)
        fixture.secrets.setLocked(true)
        try await capture("destinations-webhook-unreadable", DestinationsView(path: .constant([])), fixture)
        fixture.secrets.setLocked(false)
        fixture.container.turnOffWebhook()
        try await capture("destinations-webhook-off", DestinationsView(path: .constant([])), fixture)
    }

    func test_renderBothWebhookPermissions() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: true, workouts: true)
        try await capture("webhook-both-daily", WebhookDestinationView(), fixture, height: 1_900)
    }

    func test_renderTelegramFormats() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureTelegram()
        fixture.store(LegacyReceipt.telegram, for: .telegram)
        try await capture("telegram-zip-on", TelegramDestinationView(initialScrollAnchor: "zip"), fixture)
        await fixture.container.turnOffTelegramZIP()
        try await capture("telegram-text-only", TelegramDestinationView(initialScrollAnchor: "zip"), fixture)
        try await capture("destinations-text-only", DestinationsView(path: .constant([])), fixture)
    }

    func test_renderConsentSheets() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: false)
        let daily = await fixture.container.webhookConsentScope()
        let workouts = await fixture.container.automaticWorkoutWebhookDraftScope()
        try await capture("consent-webhook-daily", HealthExportConsentSheet(scope: XCTUnwrap(daily), onAllow: {}, onDecline: {}), fixture)
        try await capture("consent-webhook-workouts", AutomaticWorkoutWebhookConsentSheet(scope: XCTUnwrap(workouts), onAllow: {}, onDecline: {}), fixture)
        for format in [TelegramExportFormat.textAndZIP, .textOnly] {
            let scope = HealthExportConsentScope(
                destination: .telegram(chatID: "-1001234567890", messageThreadID: nil),
                enabledCategoryIds: ["steps", "workouts"], telegramFormat: format
            )
            try await capture("consent-telegram-\(format.rawValue)", HealthExportConsentSheet(scope: scope, onAllow: {}, onDecline: {}), fixture)
        }
    }

    private func capture<V: View>(_ name: String, _ view: V, _ fixture: ScopeFixture, height: CGFloat = 874) async throws {
        let frame = CGRect(x: 0, y: 0, width: 402, height: height)
        let root = NavigationStack { view }.environmentObject(fixture.container).preferredColorScheme(.dark)
        let host = UIHostingController(rootView: root)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.windowLevel = .alert + 1
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 900_000_000)
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            host.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let png = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(png.count, 10_000)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "scope-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
