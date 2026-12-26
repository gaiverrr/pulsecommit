import XCTest
@testable import PulseCommit

final class CategoryChangeConsentTests: XCTestCase {
    private struct Fixture {
        let preferences: PreferencesStore
        let exportConsent: HealthExportConsentStore
        let workoutConsent: AutomaticWorkoutConsentStore
        let changes: ChangeCounter
    }

    private final class ChangeCounter: @unchecked Sendable {
        var count = 0
    }

    private let workoutScope = AutomaticWorkoutConsentScope(chatID: "-1001", messageThreadID: nil, botToken: "token")
    private let githubScope = HealthExportConsentScope(
        destination: .github(owner: "octocat", repo: "health", branch: "main", subdir: ""),
        enabledCategoryIds: ["steps", "workouts"]
    )

    private func makeFixture(enabled: Set<String>) throws -> Fixture {
        let suite = "CategoryChangeConsentTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        preferences.enabledCategoryIds = enabled
        let exportConsent = HealthExportConsentStore(defaults: defaults)
        let workoutConsent = AutomaticWorkoutConsentStore(defaults: defaults)
        let changes = ChangeCounter()
        preferences.bindConsentStore(exportConsent)
        preferences.bindAutomaticWorkoutConsentStore(workoutConsent)
        preferences.bindAutomaticWorkoutConfigurationChanged { changes.count += 1 }
        exportConsent.accept(githubScope)
        XCTAssertNotNil(workoutConsent.accept(workoutScope))
        preferences.automaticWorkoutTelegramEnabled = true
        changes.count = 0
        return Fixture(
            preferences: preferences,
            exportConsent: exportConsent,
            workoutConsent: workoutConsent,
            changes: changes
        )
    }

    func test_enablingNonWorkoutCategoryResetsExportConsentAndKeepsAutomaticMessages() throws {
        let fixture = try makeFixture(enabled: ["steps", "workouts"])
        let revision = fixture.preferences.automaticWorkoutConfigurationRevision

        fixture.preferences.enabledCategoryIds = ["steps", "workouts", "basal_energy"]

        XCTAssertFalse(fixture.exportConsent.hasCurrentConsent(for: githubScope))
        XCTAssertTrue(fixture.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNotNil(fixture.workoutConsent.currentRecord(for: workoutScope))
        XCTAssertEqual(fixture.changes.count, 0)
        XCTAssertEqual(fixture.preferences.automaticWorkoutConfigurationRevision, revision)
    }

    func test_workoutsToggleBumpsAutomaticWorkoutRevision() throws {
        let fixture = try makeFixture(enabled: ["steps", "workouts"])
        let revision = fixture.preferences.automaticWorkoutConfigurationRevision

        fixture.preferences.enabledCategoryIds = ["steps"]

        XCTAssertNotEqual(fixture.preferences.automaticWorkoutConfigurationRevision, revision)
    }

    func test_disablingNonWorkoutCategoryKeepsAutomaticMessages() throws {
        let fixture = try makeFixture(enabled: ["steps", "workouts"])
        let revision = fixture.preferences.automaticWorkoutConfigurationRevision

        fixture.preferences.enabledCategoryIds = ["workouts"]

        XCTAssertEqual(fixture.preferences.automaticWorkoutConfigurationRevision, revision)
        XCTAssertFalse(fixture.exportConsent.hasCurrentConsent(for: githubScope))
        XCTAssertTrue(fixture.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNotNil(fixture.workoutConsent.currentRecord(for: workoutScope))
    }

    func test_disablingWorkoutsStopsAutomaticMessages() throws {
        let fixture = try makeFixture(enabled: ["steps", "workouts"])

        fixture.preferences.enabledCategoryIds = ["steps"]

        XCTAssertFalse(fixture.exportConsent.hasCurrentConsent(for: githubScope))
        XCTAssertFalse(fixture.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNil(fixture.workoutConsent.record())
        XCTAssertEqual(fixture.changes.count, 1)
    }

    func test_enablingWorkoutsStopsAutomaticMessages() throws {
        let fixture = try makeFixture(enabled: ["steps"])

        fixture.preferences.enabledCategoryIds = ["steps", "workouts"]

        XCTAssertFalse(fixture.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNil(fixture.workoutConsent.record())
    }

    func test_unchangedCategoriesKeepBothConsents() throws {
        let fixture = try makeFixture(enabled: ["steps", "workouts"])
        let revision = fixture.preferences.automaticWorkoutConfigurationRevision

        fixture.preferences.enabledCategoryIds = ["workouts", "steps"]

        XCTAssertTrue(fixture.exportConsent.hasCurrentConsent(for: githubScope))
        XCTAssertTrue(fixture.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertEqual(fixture.preferences.automaticWorkoutConfigurationRevision, revision)
    }

    func test_onlyWebhookExportConsentVersionChanged() {
        XCTAssertEqual(HealthExportConsentScope.currentDisclosureVersion(for: .github), "1")
        XCTAssertEqual(HealthExportConsentScope.currentDisclosureVersion(for: .telegram), "1")
        XCTAssertEqual(HealthExportConsentScope.currentDisclosureVersion(for: .webhook), "3")
        XCTAssertEqual(AutomaticWorkoutWebhookConsentScope.currentDisclosureVersion, "1")
        XCTAssertEqual(AutomaticWorkoutWebhookConsentScope.currentPayloadVersion, "workout-event-v1")
        XCTAssertEqual(AutomaticWorkoutConsentScope.currentDisclosureVersion, "1")
        XCTAssertEqual(AutomaticWorkoutConsentScope.currentPayloadVersion, "workout-text-v1")
    }

    func test_webhookFormatsListNewWorkoutFieldsAndSourceTotals() {
        let scope = HealthExportConsentScope(
            destination: .webhook(scheme: "https", host: "hooks.example.com", port: nil, pathSHA256: "synthetic"),
            enabledCategoryIds: ["workouts"]
        )
        XCTAssertEqual(
            HealthExportDisclosure(scope: scope).formats,
            "One JSON request per exported day: summary.json and the summary.md text for the selected categories, plus a list of the files in the export. The summary has daily values and baselines per category, State of Mind entries, and workout details: Health ID, type, start and end time, recorded, elapsed and moving time, distance, pace or speed, energy, heart rate, effort, 1-minute heart rate recovery, zones, laps and segments, and whether route points were available for the export. It names the app or device behind each workout, your energy totals and your wrist temperature, by source name and bundle identifier. It also has this iPhone's device name, time zone, app version, export time and latest sample time, and any categories that could not be read. The file list has the path and size of each file. Workout and route file names contain the workout's Health ID and type. Raw sample files, workout files and GPX routes are not sent."
        )
    }

    func test_automaticWorkoutFieldsClarifyHeartRateAndTimes() {
        let fields = AutomaticWorkoutDisclosure(scope: workoutScope).fields
        XCTAssertTrue(fields.contains("recorded duration, elapsed and moving time"))
        XCTAssertTrue(fields.contains("average and maximum heart rate (from the workout, or from heart-rate readings recorded during it when the workout has none)"))
        XCTAssertFalse(fields.contains("Source"))
        XCTAssertFalse(fields.contains("effort"))
        XCTAssertFalse(fields.contains("recovery"))
    }

    func test_privacyPolicyListsNewWorkoutFieldsAndCategoryRule() throws {
        let policy = try repositoryFile("docs/legal/privacy-policy.md")
        XCTAssertTrue(policy.contains("Health ID, type, source app or device, start and end time, duration, elapsed and moving time, distance, pace or speed, energy, average and maximum heart rate, effort, 1-minute heart rate recovery, heart-rate zones, laps and segments"))
        XCTAssertTrue(policy.contains("per-source energy totals, wrist temperature with its source"))
        XCTAssertTrue(policy.contains("Sources are given by name and bundle identifier."))
        XCTAssertTrue(policy.contains("Either can be on alone, and changing or removing the URL turns both off."))
        XCTAssertTrue(policy.contains("With Attach ZIP off, only the summary text is sent."))
        XCTAssertFalse(policy.contains("turned on only while the daily webhook consent is current"))
        XCTAssertFalse(policy.contains("turn the Webhook destination or the Workouts category off"))
        XCTAssertTrue(policy.contains("average and maximum heart rate (from the workout, or from heart-rate readings recorded during it when the workout has none)"))
        XCTAssertTrue(policy.contains("recorded duration, elapsed and moving time"))
        XCTAssertTrue(policy.contains("Replacing the Telegram bot token, changing the chat or topic, turning the Workouts category off, or using Reset all data also disables automatic workout delivery. Turning other categories on or off does not."))
        XCTAssertFalse(policy.contains("changing the chat or topic, changing selected categories, or using Reset all data"))
    }

    func test_privacyViewExplainsCategoryRule() throws {
        let source = try repositoryFile("PulseCommit/UI/Settings/PrivacyView.swift")
        XCTAssertTrue(source.contains("Changing a destination or turning a category on or off requires consent again for each destination. Turning other categories on or off keeps finished-workout messages on; changing the Telegram chat, topic or bot token, or turning Workouts off, stops them."))
        XCTAssertTrue(source.contains("Turning off Daily export on the Webhook screen does not stop them; the Webhook switch in Destinations turns off both."))
        XCTAssertTrue(source.contains("while Attach ZIP is on, a ZIP of the files; sending a ZIP needs consent again after you turn that setting back on."))
    }

    private func repositoryFile(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
}
