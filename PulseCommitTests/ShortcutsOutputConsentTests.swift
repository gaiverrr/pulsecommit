import SwiftUI
import UIKit
import XCTest
@testable import PulseCommit

@MainActor
final class ShortcutsOutputConsentTests: XCTestCase {
    private func makeStores() throws -> (PreferencesStore, HealthExportConsentStore) {
        let suite = "ShortcutsOutputConsentTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = ["steps", "sleep"]
        let store = HealthExportConsentStore(defaults: defaults)
        preferences.bindConsentStore(store)
        return (preferences, store)
    }

    private func makeAccess(_ preferences: PreferencesStore, _ store: HealthExportConsentStore) -> ShortcutsOutputAccess {
        ShortcutsOutputAccess(
            enabledCategoryIds: { preferences.enabledCategoryIds },
            isAllowed: { store.hasCurrentShortcutsOutputConsent(for: $0) },
            allow: { scope in
                guard preferences.enabledCategoryIds == Set(scope.enabledCategoryIds) else { return false }
                store.acceptShortcutsOutput(scope)
                return true
            },
            revoke: { store.revokeShortcutsOutput() }
        )
    }

    func test_consentIsMissingUntilAcceptedAndBoundToExactCategoriesAndVersion() throws {
        let (_, store) = try makeStores()
        let scope = ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep"])
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(for: scope))

        store.acceptShortcutsOutput(scope)

        XCTAssertTrue(store.hasCurrentShortcutsOutputConsent(for: scope))
        XCTAssertEqual(store.shortcutsOutputRecord()?.scope.enabledCategoryIds, ["sleep", "steps"])
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(
            for: ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep", "workouts"])
        ))
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(
            for: ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep"], disclosureVersion: "2")
        ))
        XCTAssertEqual(ShortcutsOutputConsentScope.currentDisclosureVersion, "1")
        XCTAssertEqual(HealthExportConsentStore.shortcutsOutputStorageKey, "healthExportConsent.shortcutsOutput")
    }

    func test_categoryRoundTripAndResetAllDataAskAgain() throws {
        let (preferences, store) = try makeStores()
        let scope = ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep"])
        store.acceptShortcutsOutput(scope)
        preferences.enabledCategoryIds = ["sleep", "steps"]
        XCTAssertTrue(store.hasCurrentShortcutsOutputConsent(for: scope))

        preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        preferences.enabledCategoryIds = ["steps", "sleep"]
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(for: scope))

        store.acceptShortcutsOutput(scope)
        preferences.reset()
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(for: scope))
    }

    func test_consentIsSeparateFromDestinationsAndShareDay() throws {
        let (_, store) = try makeStores()
        let scope = ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep"])
        let share = ShareDayConsentScope(enabledCategoryIds: ["steps", "sleep"])
        store.acceptShareDay(share)
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(for: scope))

        store.acceptShortcutsOutput(scope)
        store.invalidate(.telegram)
        store.invalidate(.github)
        store.invalidate(.webhook)
        XCTAssertTrue(store.hasCurrentShortcutsOutputConsent(for: scope))

        store.revokeShortcutsOutput()
        XCTAssertFalse(store.hasCurrentShortcutsOutputConsent(for: scope))
        XCTAssertTrue(store.hasCurrentShareDayConsent(for: share))
        XCTAssertEqual(HealthExportDestinationKind.allCases.map(\.rawValue), ["github", "telegram", "webhook"])
    }

    func test_disclosureSaysTheShortcutDecidesAndNamesWhatIsInside() {
        let disclosure = ShortcutsOutputDisclosure(
            scope: ShortcutsOutputConsentScope(enabledCategoryIds: ["workouts", "steps"])
        )
        XCTAssertEqual(disclosure.categorySummary, "steps, workouts")
        XCTAssertEqual(disclosure.title, "Return Health data to Shortcuts?")
        XCTAssertEqual(disclosure.allowLabel, "Allow Shortcuts output")
        XCTAssertTrue(disclosure.notice[0].contains("Pulse Commit sends nothing itself."))
        XCTAssertEqual(
            disclosure.notice[1],
            "The shortcut you build decides where the data goes: a file, a message, a web request, another app. Pulse Commit cannot see where it goes and cannot recall it."
        )
        XCTAssertTrue(disclosure.notice[2].contains("A shortcut someone else gave you can use these actions too."))
        XCTAssertEqual(disclosure.formats, [
            "summary.json as text",
            "summary.md as text",
            "ZIP: summary.json, summary.md, samples, workouts, routes"
        ])
        XCTAssertEqual(
            disclosure.contents,
            "Routes in the ZIP are GPS tracks. The summary names the apps and devices your data came from, for example \"Anna's Apple Watch\"."
        )
        XCTAssertEqual(disclosure.repeats, "When you turn a category on or off, or after Reset all data.")
        XCTAssertEqual(disclosure.version, "1")
        XCTAssertEqual(ShortcutsOutputDisclosure.screenPath, "Settings → Schedule via Shortcuts")
    }

    func test_screenPathMatchesTheSettingsRow() throws {
        let settings = try repositoryFile("PulseCommit/UI/Settings/SettingsView.swift")
        XCTAssertTrue(settings.contains("settingsRow(title: \"Schedule via\", value: \"Shortcuts\""))
        XCTAssertTrue(settings.contains("ShortcutsHelpView(output: .make(container: container))"))
    }

    func test_accessAllowsOnlyTheCategoriesShownAndRevokes() throws {
        let (preferences, store) = try makeStores()
        let access = makeAccess(preferences, store)
        let scope = try XCTUnwrap(access.currentScope)
        XCTAssertFalse(access.isCurrentlyAllowed)

        preferences.enabledCategoryIds = ["steps"]
        XCTAssertFalse(access.allow(scope), "categories changed while the sheet was open")
        XCTAssertFalse(access.isCurrentlyAllowed)

        let current = try XCTUnwrap(access.currentScope)
        XCTAssertTrue(access.allow(current))
        XCTAssertTrue(access.isCurrentlyAllowed)

        access.revoke()
        XCTAssertFalse(access.isCurrentlyAllowed)

        preferences.enabledCategoryIds = []
        XCTAssertNil(access.currentScope)
        XCTAssertFalse(access.isCurrentlyAllowed)
    }

    func test_containerAccessUsesTheContainerStores() throws {
        let suite = "ShortcutsOutputConsentTests.container.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = ["steps"]
        let container = AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: preferences,
            history: try HistoryStore.inMemory(),
            healthStore: HealthStoreClient(),
            registry: DefaultRegistryFactory.make(store: HealthStoreClient()),
            consentStore: HealthExportConsentStore(defaults: defaults),
            orchestratorFactory: AppContainer.defaultOrchestratorFactory(
                runGate: ExportRunGate(),
                healthStore: HealthStoreClient()
            )
        )
        let access = ShortcutsOutputAccess.make(container: container)
        let scope = try XCTUnwrap(access.currentScope)
        XCTAssertTrue(access.allow(scope))
        XCTAssertTrue(container.consentStore.hasCurrentShortcutsOutputConsent(for: scope))
        access.revoke()
        XCTAssertFalse(container.consentStore.hasCurrentShortcutsOutputConsent(for: scope))
    }

    func test_screenCopyAndRender() throws {
        XCTAssertEqual(
            ShortcutsHelpView.outputIntro,
            "These actions return one day to your shortcut instead of sending it. The shortcut you build decides where the data goes. Pulse Commit cannot see where it goes and cannot recall it."
        )
        XCTAssertEqual(
            ShortcutsHelpView.outputFootnote,
            "> Both Get actions need an unlocked iPhone and stop after 25 s if Health is slow. Nothing is returned then; History shows why."
        )
        XCTAssertEqual(ShortcutsHelpView.outputLimitsPrefix, "Needs an unlocked iPhone. Stops after ")
        XCTAssertEqual(ShortcutsHelpView.outputLimitsSuffix, "; nothing is returned then.")
        XCTAssertEqual(ShortcutsHelpView.outputNoCategoriesPill, "NO CATEGORIES")
        XCTAssertEqual(ShortcutsHelpView.outputScopeChanged, "Categories changed. Review again.")
        let (preferences, store) = try makeStores()
        let access = makeAccess(preferences, store)
        let pending = try render(ShortcutsHelpView(output: access), name: "shortcuts-output-review-375x1700", height: 1700)
        store.acceptShortcutsOutput(try XCTUnwrap(access.currentScope))
        let allowed = try render(ShortcutsHelpView(output: access), name: "shortcuts-output-current-375x1700", height: 1700)
        let without = try render(ShortcutsHelpView(), name: "shortcuts-without-output-375x1700", height: 1700)
        XCTAssertNotEqual(pending.pngData(), allowed.pngData())
        XCTAssertNotEqual(pending.pngData(), without.pngData())
        for size in [DynamicTypeSize.large, .accessibility1] {
            try render(
                ShortcutsOutputConsentSheet(
                    scope: ShortcutsOutputConsentScope(enabledCategoryIds: ["steps", "sleep", "workouts"]),
                    onAllow: {},
                    onDecline: {}
                )
                .environment(\.dynamicTypeSize, size),
                name: "shortcuts-output-consent-\(size)-375x812"
            )
        }
    }

    func test_privacyTextsDescribeShortcutsOutput() throws {
        let policy = try repositoryFile("docs/legal/privacy-policy.md")
        XCTAssertTrue(policy.contains("Get Health Data and Get Health Data ZIP are Shortcuts actions that return a day instead of sending it."))
        XCTAssertTrue(policy.contains("Pulse Commit cannot see where it goes and cannot recall it."))
        XCTAssertTrue(policy.contains("The actions work only after you allow Shortcuts output in Settings → Schedule via Shortcuts"))
        XCTAssertTrue(policy.contains("Each run adds one History entry with the destination Shortcuts and the output kind, not the data."))
        XCTAssertTrue(policy.contains("A day returned by the Get Health Data actions is handed only to the shortcut you run; that shortcut decides where it goes next."))
        XCTAssertTrue(policy.contains("summary.json and summary.md name the apps and devices your data came from"))
        XCTAssertFalse(policy.contains("The text names the apps"))

        let view = try repositoryFile("PulseCommit/UI/Settings/PrivacyView.swift")
        XCTAssertTrue(view.contains("Shortcuts output returns data to your shortcut."))
        XCTAssertTrue(view.contains("The shortcut decides where the data goes; Pulse Commit cannot see or recall it."))
        XCTAssertTrue(view.contains("You allow this in Settings → Schedule via Shortcuts, and again after you turn a category on or off or use Reset all data. Stop allowing removes it. Each run adds a History entry without the data."))
        XCTAssertTrue(view.contains("A one-time notice appears first, and again after you turn a category on or off or use Reset all data."))
    }

    @discardableResult
    private func render<V: View>(_ view: V, name: String, height: CGFloat = 812) throws -> UIImage {
        let host = UIHostingController(rootView: NavigationStack { view })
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
        XCTAssertGreaterThan(png.count, 10_000)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        window.isHidden = true
        return image
    }

    private func repositoryFile(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
