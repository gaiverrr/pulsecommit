import SwiftUI
import UIKit
import XCTest
import HealthCore
@testable import PulseCommit

@MainActor
final class WebhookPermissionSplitTests: XCTestCase {
    private let enrolmentKey = PreferencesStore.Key.webhookExportEnabled

    private func upgraded(receipt: String?, workouts: Bool = false, categories: Set<String>? = nil) async throws -> ScopeFixture {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: workouts)
        if let categories { fixture.container.preferences.enabledCategoryIds = categories }
        if let receipt { fixture.store(receipt, for: .webhook) }
        fixture.defaults.removeObject(forKey: enrolmentKey)
        return fixture
    }

    func test_legacyReceiptsKeepDailyEnrolledAndAskForReview() async throws {
        for receipt in [LegacyReceipt.webhookV1, LegacyReceipt.webhookV2] {
            let fixture = try await upgraded(receipt: receipt)
            for _ in 0..<2 {
                await fixture.container.migrateWebhookEnrolmentIfNeeded()
                XCTAssertTrue(fixture.container.preferences.webhookExportEnabled)
                let ready = await fixture.container.webhookExportIsReady()
                XCTAssertFalse(ready)
                let lost = await fixture.container.webhookDailyApprovalWasLost(categoryIDs: ["steps", "workouts"])
                XCTAssertTrue(lost)
                XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
                XCTAssertNil(fixture.workoutConsent.record())
            }
        }
    }

    func test_upgradeWithoutAMatchingReceiptStaysOff() async throws {
        let otherAddress = LegacyReceipt.webhookV2.replacingOccurrences(of: "98f985", with: "000000")
        let otherCategories = LegacyReceipt.webhookV2.replacingOccurrences(of: #""steps","#, with: "")
        for receipt in [nil, otherAddress, otherCategories] {
            let fixture = try await upgraded(receipt: receipt)
            await fixture.container.migrateWebhookEnrolmentIfNeeded()
            await fixture.container.migrateWebhookEnrolmentIfNeeded()
            XCTAssertTrue(fixture.container.preferences.webhookExportEnabledIsSet)
            XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)
            XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        }
    }

    func test_explicitChoicesSurviveTheUpdate() async throws {
        let enrolled = try ScopeFixture.make()
        try await enrolled.configureWebhook(daily: false, workouts: false)
        enrolled.container.preferences.webhookExportEnabled = true
        await enrolled.container.migrateWebhookEnrolmentIfNeeded()
        XCTAssertTrue(enrolled.container.preferences.webhookExportEnabled)

        let off = try ScopeFixture.make()
        try await off.configureWebhook(daily: false, workouts: false)
        off.store(LegacyReceipt.webhookV2, for: .webhook)
        await off.container.migrateWebhookEnrolmentIfNeeded()
        XCTAssertFalse(off.container.preferences.webhookExportEnabled)
    }

    func test_migrationKeepsWorkoutConsentAndThePause() async throws {
        let fixture = try await upgraded(receipt: LegacyReceipt.webhookV2, workouts: true)
        let record = try XCTUnwrap(fixture.workoutConsent.record())
        fixture.container.preferences.webhookPausedByInvalidEdit = true

        await fixture.container.migrateWebhookEnrolmentIfNeeded()

        XCTAssertTrue(fixture.container.preferences.webhookPausedByInvalidEdit)
        let paused = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNil(paused)
        XCTAssertEqual(fixture.workoutConsent.record(), record)
        fixture.container.preferences.webhookPausedByInvalidEdit = false
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertTrue(try XCTUnwrap(target).scopeID.hasSuffix(record.activationID.uuidString))
        XCTAssertEqual(target?.activationDate, record.acceptedAt)
    }

    func test_unavailableKeychainDelaysTheMigrationAndEveryDelivery() async throws {
        let fixture = try await upgraded(receipt: LegacyReceipt.webhookV2, workouts: true)
        fixture.secrets.setLocked(true)

        let lockedTarget = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNil(lockedTarget)
        let lockedSinks = await IntentRunner.configuredSinkIds(fixture.container)
        XCTAssertFalse(lockedSinks.contains("webhook"))
        XCTAssertFalse(fixture.container.preferences.webhookExportEnabledIsSet)
        XCTAssertNotNil(fixture.container.consentStore.record(for: .webhook))

        fixture.secrets.setLocked(false)
        let sinks = await IntentRunner.configuredSinkIds(fixture.container)
        XCTAssertTrue(sinks.contains("webhook"))
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNotNil(target)
    }

    func test_dailyApprovalNeverGrantsWorkouts() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: true, workouts: false)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(fixture.workoutConsent.record())
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNil(target)
    }

    func test_dailyOffKeepsWorkoutsAndLeavesExports() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: true, workouts: true)
        let record = try XCTUnwrap(fixture.workoutConsent.record())

        fixture.container.turnOffWebhookDailyExport()

        XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
        XCTAssertEqual(fixture.workoutConsent.record(), record)
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNotNil(target)
        let ids = await IntentRunner.configuredSinkIds(fixture.container)
        XCTAssertFalse(ids.contains("webhook"))
        let orchestrator = await fixture.container.orchestratorFactory()
        let sink = await orchestrator.configuredSink("webhook")
        XCTAssertNil(sink, "no daily summary may be sent under the workout permission")
        let ledgerTarget = await fixture.container.configuredWebhookTarget()
        XCTAssertNil(ledgerTarget)
    }

    func test_newAddressAndRemovalClearBothPermissionsAndTheHistory() async throws {
        let replaced = try ScopeFixture.make()
        try await replaced.configureWebhook(daily: true, workouts: true)
        let oldDestination = try XCTUnwrap(replaced.container.consentStore.record(for: .webhook)).scope.destination
        try await replaced.container.saveWebhookSettings(endpoint: "https://hooks.example.com/other", token: "token", tokenHeader: "Authorization")

        let removed = try ScopeFixture.make()
        try await removed.configureWebhook(daily: true, workouts: true)
        await removed.container.clearWebhookSettings()

        let reset = try ScopeFixture.make()
        try await reset.configureWebhook(daily: true, workouts: true)
        reset.container.preferences.reset()

        for fixture in [replaced, removed, reset] {
            XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)
            XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
            XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
            XCTAssertNil(fixture.workoutConsent.record())
            XCTAssertFalse(fixture.container.consentStore.webhookWasApproved(oldDestination))
        }
    }

    func test_historyOutlivesTheReceiptAndTokenRotationKeepsEverything() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: true, workouts: true)
        try await fixture.container.saveWebhookSettings(endpoint: ScopeFixture.endpoint, token: "rotated", tokenHeader: "Authorization")
        let ready = await fixture.container.webhookExportIsReady()
        XCTAssertTrue(ready)
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertEqual(target?.configuration.token, "rotated")

        fixture.container.preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
        let lost = await fixture.container.webhookDailyApprovalWasLost(categoryIDs: ["steps", "sleep", "workouts"])
        XCTAssertTrue(lost)
        let raw = fixture.defaults.string(forKey: HealthExportConsentStore.webhookApprovalHistoryKey)
        XCTAssertFalse(try XCTUnwrap(raw).contains("hooks.example.com/pulse"))
    }

    private func intentFixture(
        _ deliveries: ScopeCounter,
        duringDelivery: @escaping @MainActor @Sendable (AppContainer) -> Void = { _ in }
    ) async throws -> ScopeFixture {
        let github = HealthExportDestinationIdentity.github(owner: "octocat", repo: "health", branch: "main", subdir: "")
        var snapshot = DailySnapshot(date: Date(), timezone: "UTC", generatedAt: Date(), deviceName: "Test", appVersion: "1.3.0")
        snapshot.summaries["steps"] = SummaryFragment(metrics: ["count": .int(1)], unit: "count")
        let day = SnapshotPipelineDay(snapshot: snapshot, files: [], samplesByCategory: [:])
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let fixture = try ScopeFixture.make(factory: { container in
            let consentStore = container.consentStore
            return Orchestrator(
                windowResolver: ExportWindowResolver(timezone: utc),
                pipeline: SnapshotPipeline(registry: container.registry, timezone: utc, deviceName: "Test", appVersion: "1.3.0"),
                sinks: [ScopeRecordingSink(id: "github", delivered: {
                    deliveries.add()
                    await duringDelivery(container)
                })],
                historyStore: container.history,
                consentRequirements: ["github": ConsentRequirement(sinkID: "github", destination: github)],
                consentVerifier: { consentStore.hasCurrentConsent(for: $0.scope(for: $1)) },
                pipelineDaysOverride: { _, _, _, _ in [day] }
            )
        })
        fixture.container.preferences.enabledCategoryIds = ["steps", "workouts"]
        fixture.container.preferences.githubOwner = "octocat"
        fixture.container.preferences.githubRepo = "health"
        fixture.container.preferences.githubBranch = "main"
        try await KeychainTokenVault(secrets: fixture.secrets).save(StoredTokens(
            accessToken: "gho_test", refreshToken: nil,
            accessExpiresAt: Date().addingTimeInterval(3600), refreshExpiresAt: Date().addingTimeInterval(3600)
        ))
        return fixture
    }

    private func approveGitHub(_ fixture: ScopeFixture) async throws {
        let scope = await fixture.container.currentConsentScope(for: .github)
        fixture.container.consentStore.accept(try XCTUnwrap(scope))
    }

    private func runAll(_ fixture: ScopeFixture, _ option: DestinationOption = .allEnabled) async throws {
        _ = try await IntentRunner.run(
            mode: .lastDayOnly, sinkFilter: option.sinkIds,
            consentedOnly: option == .allEnabled, container: fixture.container
        )
    }

    private func assertSkippedWebhook(_ fixture: ScopeFixture, line: UInt = #line) async {
        do {
            try await runAll(fixture)
            XCTFail("expected webhookSkippedNeedsConsent", line: line)
        } catch IntentError.webhookSkippedNeedsConsent {
        } catch {
            XCTFail("unexpected \(error)", line: line)
        }
    }

    func test_allConfiguredDeliversOnceThenReportsAnApprovalLostToACategoryChange() async throws {
        let deliveries = ScopeCounter()
        let fixture = try await intentFixture(deliveries)
        try await fixture.configureWebhook(daily: true, workouts: false)
        fixture.container.preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        try await approveGitHub(fixture)
        await assertSkippedWebhook(fixture)
        XCTAssertEqual(deliveries.value, 1)
    }

    func test_allConfiguredReportsAnApprovalLostToSwitchingOffAndOn() async throws {
        let deliveries = ScopeCounter()
        let fixture = try await intentFixture(deliveries)
        try await fixture.configureWebhook(daily: true, workouts: false)
        try await approveGitHub(fixture)
        fixture.container.preferences.webhookExportEnabled = false
        fixture.container.preferences.webhookExportEnabled = true
        await assertSkippedWebhook(fixture)
        XCTAssertEqual(deliveries.value, 1)
    }

    func test_allConfiguredIsSilentForDailyOffWithWorkoutsOnAndForNeverApproved() async throws {
        let deliveries = ScopeCounter()
        let workoutsOnly = try await intentFixture(deliveries)
        try await workoutsOnly.configureWebhook(daily: true, workouts: true)
        workoutsOnly.container.turnOffWebhookDailyExport()
        try await approveGitHub(workoutsOnly)
        try await runAll(workoutsOnly)

        let neverApproved = try await intentFixture(deliveries)
        try await neverApproved.configureWebhook(daily: false, workouts: false)
        neverApproved.container.preferences.webhookExportEnabled = true
        try await approveGitHub(neverApproved)
        try await runAll(neverApproved)
        XCTAssertEqual(deliveries.value, 2)
    }

    func test_allConfiguredWithNothingApprovedAsksBeforeDelivery() async throws {
        let deliveries = ScopeCounter()
        let fixture = try await intentFixture(deliveries)
        try await fixture.configureWebhook(daily: true, workouts: false)
        fixture.container.preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        do {
            try await runAll(fixture)
            XCTFail("expected consentRequired")
        } catch IntentError.consentRequired {
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertEqual(deliveries.value, 0)
    }

    func test_webhookOnlyExplainsWorkoutsOnlyAndOnlyWhileWorkoutsAreOn() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: true)
        do {
            try await runAll(fixture, .webhookOnly)
            XCTFail("expected webhookReceivesWorkoutsOnly")
        } catch IntentError.webhookReceivesWorkoutsOnly {
        } catch {
            XCTFail("unexpected \(error)")
        }
        let message = String(localized: IntentError.webhookReceivesWorkoutsOnly.localizedStringResource)
        XCTAssertTrue(message.contains("finished workouts only"))
        XCTAssertTrue(message.contains("Destinations, Webhook"))

        fixture.container.disableAutomaticWorkoutWebhookDelivery()
        do {
            try await runAll(fixture, .webhookOnly)
            XCTFail("expected webhookNotConfigured")
        } catch IntentError.webhookNotConfigured {
        } catch {
            XCTFail("unexpected \(error)")
        }
    }

    func test_modelSwitchesDailyOnlyThroughConsentAndLeavesWorkoutsAlone() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: true)
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        XCTAssertFalse(model.dailyExportEnabled)

        await model.continueToConsent()
        XCTAssertNil(model.presentedConsent, "saving a workouts-only webhook must not ask for the daily export")

        await model.setDailyExport(enabled: true)
        let scope = try XCTUnwrap(model.presentedConsent)
        XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)
        await model.allowConsent(scope)
        XCTAssertTrue(model.dailyExportEnabled)
        XCTAssertEqual(model.dailyExportStatus, "ON")

        await model.setDailyExport(enabled: false)
        XCTAssertFalse(model.dailyExportEnabled)
        XCTAssertTrue(model.workoutEventsEnabled)

        model.token = "unsaved"
        await model.setDailyExport(enabled: true)
        XCTAssertNil(model.presentedConsent)
        XCTAssertEqual(model.dailyExportStatus, WebhookDestinationModel.unsavedChangesMessage)
    }

    func test_listSwitchOffRevokesBothPermissions() async throws {
        for (daily, workouts) in [(true, true), (true, false), (false, true)] {
            let fixture = try ScopeFixture.make()
            try await fixture.configureWebhook(daily: daily, workouts: workouts)
            XCTAssertTrue(fixture.container.webhookIsSwitchedOn)

            fixture.container.turnOffWebhook()

            XCTAssertFalse(fixture.container.webhookIsSwitchedOn)
            XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
            XCTAssertNil(fixture.workoutConsent.record())
            let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
            XCTAssertNil(target)

            let enrolled = fixture.container.turnOnWebhookIfItSentDailyExportsOnly()
            XCTAssertEqual(enrolled, !workouts)
            XCTAssertEqual(fixture.container.preferences.webhookExportEnabled, !workouts)
            XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
            let ready = await fixture.container.webhookExportIsReady()
            XCTAssertFalse(ready)
        }
    }

    func test_listSwitchOnOpensTheScreenAfterBothWereTurnedOffThere() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: true, workouts: true)
        fixture.container.turnOffWebhookDailyExport()
        XCTAssertTrue(fixture.container.webhookIsSwitchedOn)
        fixture.container.disableAutomaticWorkoutWebhookDelivery()
        XCTAssertFalse(fixture.container.webhookIsSwitchedOn)
        XCTAssertFalse(fixture.container.turnOnWebhookIfItSentDailyExportsOnly())
        XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)

        try await fixture.container.saveWebhookSettings(endpoint: "https://hooks.example.com/other", token: "token", tokenHeader: "Authorization")
        XCTAssertFalse(fixture.container.preferences.webhookSentDailyOnly)
    }

    func test_listSwitchOpensTheScreenOnlyWhenWorkoutsWereSent() async throws {
        for workouts in [true, false] {
            let fixture = try ScopeFixture.make()
            try await fixture.configureWebhook(daily: true, workouts: workouts)
            var path: [RootTabView.DestinationsRoute] = []
            let binding = Binding(get: { path }, set: { path = $0 })
            DestinationsView.switchWebhook(false, container: fixture.container, path: binding)
            XCTAssertFalse(fixture.container.webhookIsSwitchedOn)
            XCTAssertTrue(path.isEmpty)
            DestinationsView.switchWebhook(true, container: fixture.container, path: binding)
            XCTAssertEqual(path, workouts ? [.webhook] : [])
            XCTAssertEqual(fixture.container.webhookIsSwitchedOn, !workouts)
        }
    }

    func test_listSwitchOnWithoutProofOfDailyOnlyOpensTheScreen() async throws {
        let switchedOffIn120 = try ScopeFixture.make()
        try await switchedOffIn120.configureWebhook(daily: true, workouts: true)
        switchedOffIn120.container.turnOffWebhook()
        for key in switchedOffIn120.defaults.dictionaryRepresentation().keys
        where key == PreferencesStore.Key.webhookSentDailyOnly || key == PreferencesStore.Key.webhookApprovalHistoryMigrated {
            switchedOffIn120.defaults.removeObject(forKey: key)
        }
        await switchedOffIn120.container.migrateWebhookEnrolmentIfNeeded()
        await switchedOffIn120.container.migrateWebhookEnrolmentIfNeeded()

        let newURL = try ScopeFixture.make()
        try await newURL.configureWebhook(daily: true, workouts: false)
        newURL.container.turnOffWebhook()
        try await newURL.container.saveWebhookSettings(endpoint: "https://hooks.example.com/other", token: "token", tokenHeader: "Authorization")

        for fixture in [switchedOffIn120, newURL] {
            var path: [RootTabView.DestinationsRoute] = []
            DestinationsView.switchWebhook(true, container: fixture.container, path: Binding(get: { path }, set: { path = $0 }))
            XCTAssertEqual(path, [.webhook])
            XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)
            XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
            XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
            XCTAssertNil(fixture.workoutConsent.record())
        }
    }

    func test_listSwitchStaysOnAndUsableWhileTheKeychainIsUnreadable() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: true)
        fixture.secrets.setLocked(true)
        let view = DestinationsView(path: .constant([])).environmentObject(fixture.container)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: view.preferredColorScheme(.dark))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 700_000_000)
        let locked = try accentPixelsInSwitchColumn(of: window)
        XCTAssertGreaterThan(locked, 200, "the switch must look on and enabled")

        DestinationsView.switchWebhook(false, container: fixture.container, path: .constant([]))
        fixture.secrets.setLocked(false)
        XCTAssertNil(fixture.workoutConsent.record())
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNil(target)
        try await Task.sleep(nanoseconds: 700_000_000)
        let switchedOff = try accentPixelsInSwitchColumn(of: window)
        XCTAssertLessThan(switchedOff, 50)
    }

    private func accentPixelsInSwitchColumn(of window: UIWindow) throws -> Int {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.rootViewController?.view.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let source = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: source.width * source.height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: source.width, height: source.height, bitsPerComponent: 8, bytesPerRow: source.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        return (0..<source.width * source.height).filter { index in
            let (red, green, blue) = (pixels[index * 4], pixels[index * 4 + 1], pixels[index * 4 + 2])
            return index % source.width > 280 && red > 140 && green > 210 && blue < 120
        }.count
    }

    func test_reviewWarningUsesTheCategoriesOfTheMomentAfterDelivery() async throws {
        let deliveries = ScopeCounter()
        let changed: Set<String> = ["steps", "workouts"]
        let destination = HealthExportDestinationIdentity(webhook: try WebhookConfiguration(
            endpoint: XCTUnwrap(URL(string: ScopeFixture.endpoint)), token: nil
        ).consentIdentity)
        let fixture = try await intentFixture(deliveries, duringDelivery: { container in
            container.preferences.enabledCategoryIds = changed
            container.consentStore.accept(HealthExportConsentScope(destination: destination, enabledCategoryIds: changed))
        })
        try await fixture.configureWebhook(daily: true, workouts: false)
        fixture.container.preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
        try await approveGitHub(fixture)
        try await runAll(fixture)
        XCTAssertEqual(deliveries.value, 1)
        let ready = await fixture.container.webhookExportIsReady()
        XCTAssertTrue(ready)
    }

    func test_onlyTheWebhookOnlyChoiceGetsTheWorkoutsOnlyError() async throws {
        let fixture = try ScopeFixture.make()
        try await fixture.configureWebhook(daily: false, workouts: true)
        func error(_ filter: Set<String>?) async -> String {
            do {
                _ = try await IntentRunner.run(mode: .lastDayOnly, sinkFilter: filter, container: fixture.container)
                return "ok"
            } catch { return String(describing: error) }
        }
        let all = await error(DestinationOption.allEnabled.sinkIds)
        let unfiltered = await error(nil)
        let both = await error(DestinationOption.both.sinkIds)
        let webhookOnly = await error(DestinationOption.webhookOnly.sinkIds)
        XCTAssertEqual(all, "noDestinationsConfigured")
        XCTAssertEqual(unfiltered, "noDestinationsConfigured")
        XCTAssertEqual(both, "noGitHubOrTelegramConfigured")
        XCTAssertEqual(webhookOnly, "webhookReceivesWorkoutsOnly")
    }

    private func updatedFrom120WithoutItsDailyReceipt(_ deliveries: ScopeCounter) async throws -> ScopeFixture {
        let fixture = try await intentFixture(deliveries)
        try await fixture.configureWebhook(daily: false, workouts: true)
        fixture.defaults.set(true, forKey: enrolmentKey)
        fixture.defaults.removeObject(forKey: HealthExportConsentStore.webhookApprovalHistoryKey)
        fixture.defaults.removeObject(forKey: PreferencesStore.Key.webhookApprovalHistoryMigrated)
        try await approveGitHub(fixture)
        return fixture
    }

    func test_updateRecordsTheApprovalThatAWorkoutReceiptProves() async throws {
        let deliveries = ScopeCounter()
        let fixture = try await updatedFrom120WithoutItsDailyReceipt(deliveries)
        let record = try XCTUnwrap(fixture.workoutConsent.record())

        await fixture.container.migrateWebhookEnrolmentIfNeeded()
        await fixture.container.migrateWebhookEnrolmentIfNeeded()

        XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
        XCTAssertEqual(fixture.workoutConsent.record(), record)
        await assertSkippedWebhook(fixture)
        XCTAssertEqual(deliveries.value, 1)
    }

    func test_updateRecordsNoApprovalForAnotherURLOrAfterTheMigration() async throws {
        let deliveries = ScopeCounter()
        let otherURL = try await updatedFrom120WithoutItsDailyReceipt(deliveries)
        try await otherURL.secrets.set("https://hooks.example.com/other", for: "webhook_url")
        try await runAll(otherURL)

        let locked = try await updatedFrom120WithoutItsDailyReceipt(deliveries)
        locked.secrets.setLocked(true)
        await locked.container.migrateWebhookEnrolmentIfNeeded()
        locked.secrets.setLocked(false)
        await assertSkippedWebhook(locked)

        let current = try await intentFixture(deliveries)
        try await current.configureWebhook(daily: false, workouts: true)
        current.container.preferences.webhookExportEnabled = true
        try await approveGitHub(current)
        try await runAll(current)
        XCTAssertEqual(deliveries.value, 3)
    }

    func test_reviewWarningIsCheckedAgainAfterTheDelivery() async throws {
        for turnsDailyOff in [true, false] {
            let deliveries = ScopeCounter()
            let fixture = try await intentFixture(deliveries, duringDelivery: { container in
                if turnsDailyOff { container.turnOffWebhookDailyExport() }
            })
            try await fixture.configureWebhook(daily: true, workouts: false)
            fixture.container.preferences.enabledCategoryIds = ["steps", "sleep", "workouts"]
            try await approveGitHub(fixture)
            if turnsDailyOff {
                try await runAll(fixture)
            } else {
                await assertSkippedWebhook(fixture)
            }
            XCTAssertEqual(deliveries.value, 1)
        }
    }

    func test_consentSheetShowsTheHostAndThePolicySaysSo() throws {
        let scopes = try ["/a", "/b"].map { path in
            HealthExportConsentScope(
                destination: HealthExportDestinationIdentity(webhook: try WebhookConfiguration(
                    endpoint: XCTUnwrap(URL(string: "https://hooks.example.com" + path)), token: nil
                ).consentIdentity),
                enabledCategoryIds: ["steps"]
            )
        }
        XCTAssertNotEqual(scopes[0], scopes[1])
        XCTAssertEqual(HealthExportDisclosure(scope: scopes[0]).target, "hooks.example.com")
        XCTAssertEqual(HealthExportDisclosure(scope: scopes[1]).target, "hooks.example.com")
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let policy = try String(contentsOf: root.appendingPathComponent("docs/legal/privacy-policy.md"), encoding: .utf8)
        XCTAssertTrue(policy.contains("or the webhook host and port. For a webhook the sheet does not show the rest of the URL, but the consent applies only to the exact URL you saved."))
        XCTAssertFalse(policy.contains("or the webhook URL. A changed destination"))
    }

    func test_privacyTextsDescribeTheSwitchAndTheDeliveryRecord() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let policy = try String(contentsOf: root.appendingPathComponent("docs/legal/privacy-policy.md"), encoding: .utf8)
        let view = try String(contentsOf: root.appendingPathComponent("PulseCommit/UI/Settings/PrivacyView.swift"), encoding: .utf8)
        XCTAssertTrue(policy.contains("The Webhook switch in Destinations turns off both daily exports and finished workouts"))
        XCTAssertTrue(view.contains("the Webhook switch in Destinations turns off both"))
        for text in [policy, view] {
            XCTAssertTrue(text.contains("a hash of the destination address"))
            XCTAssertTrue(text.contains("Records older than \(DayLedgerStore.retentionDays) days are removed the next time the app reads or writes the record."))
            XCTAssertTrue(text.contains("The record file is excluded from backup. If it cannot be saved, the day and the address hash are kept in the app's settings until it can."))
            XCTAssertFalse(text.contains("days, excluded from backup"))
        }
    }

    func test_textsSayThatSendingAZIPNeedsConsentAgain() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for path in ["docs/legal/privacy-policy.md", "PulseCommit/UI/Settings/PrivacyView.swift", "PulseCommit/UI/Destinations/TelegramDestinationView.swift"] {
            let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            XCTAssertTrue(text.localizedCaseInsensitiveContains("sending a ZIP needs consent again after"), path)
            XCTAssertFalse(text.localizedCaseInsensitiveContains("turning it on again asks"), path)
        }
    }

    func test_listStatusAndPreviewsForNarrowConfigurations() {
        typealias Status = DestinationsView.WebhookStatus
        func status(_ configured: Bool, _ daily: Bool, _ ready: Bool, _ workouts: Bool, _ paused: Bool = false) -> Status {
            Status(configured: configured, dailyEnabled: daily, dailyReady: ready, receivesWorkouts: workouts, paused: paused)
        }
        XCTAssertEqual(status(false, false, false, false), .notSet)
        XCTAssertEqual(status(false, false, false, true), .unreadable)
        XCTAssertEqual(Status.unreadable.subtitle(host: nil), "Could not read the settings from Keychain")
        XCTAssertEqual(status(true, false, false, false), .off)
        XCTAssertEqual(status(true, false, false, true), .workoutsOnly)
        XCTAssertEqual(status(true, true, false, true), .review)
        XCTAssertEqual(status(true, true, true, false), .connected)
        XCTAssertEqual(status(true, false, false, true, true), .paused)
        XCTAssertEqual(Status.workoutsOnly.subtitle(host: "hooks.example.com"), "hooks.example.com · finished workouts only")

        XCTAssertEqual(DestinationsView.telegramSubtitle(chatID: "-1001", verbosity: "standard", attachesZIP: false), "chat -1001 · standard · text only")
        XCTAssertEqual(DestinationsView.telegramSubtitle(chatID: "-1001", verbosity: "standard", attachesZIP: true), "chat -1001 · standard")
        XCTAssertFalse(TelegramDestinationView.attachmentPreview(attachesZIP: false).localizedCaseInsensitiveContains("zip"))
        XCTAssertTrue(TelegramDestinationView.attachmentPreview(attachesZIP: true).contains(".zip"))

        let preview = WebhookTokenFormatting.payloadPreview(header: "Authorization", hasToken: true, workoutsOnly: true)
        XCTAssertTrue(preview.contains(WebhookTokenFormatting.workoutPayloadPreview))
        XCTAssertFalse(preview.contains("summary"))
        XCTAssertEqual(WebhookTokenFormatting.payloadHint(workoutEvents: true, workoutsOnly: true), "1 request per workout")
    }
}
