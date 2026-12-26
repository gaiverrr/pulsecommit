import XCTest
import HealthCore
import HealthKit
@testable import PulseCommit

@MainActor
final class AutomaticWorkoutWebhookTests: XCTestCase {
    private let endpoint = "https://hooks.example.com/pulse/secret-path"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Fixture {
        let container: AppContainer
        let defaults: UserDefaults
        let telegramConsent: AutomaticWorkoutConsentStore
        let webhookConsent: AutomaticWorkoutWebhookConsentStore
    }

    private func makeFixture(
        categories: Set<String> = ["steps", "workouts"],
        dailyConsent: Bool = true
    ) async throws -> Fixture {
        let suite = "AutomaticWorkoutWebhookTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        let healthStore = HealthStoreClient()
        let telegramConsent = AutomaticWorkoutConsentStore(defaults: defaults)
        let webhookConsent = AutomaticWorkoutWebhookConsentStore(defaults: defaults)
        let container = AppContainer(
            secrets: InMemorySecretsStore(),
            preferences: preferences,
            history: try HistoryStore.inMemory(),
            healthStore: healthStore,
            registry: DefaultRegistryFactory.make(store: healthStore),
            consentStore: HealthExportConsentStore(defaults: defaults),
            automaticWorkoutConsentStore: telegramConsent,
            automaticWorkoutWebhookConsentStore: webhookConsent,
            orchestratorFactory: AppContainer.defaultOrchestratorFactory(runGate: ExportRunGate(), healthStore: healthStore)
        )
        preferences.enabledCategoryIds = categories
        try await container.saveWebhookSettings(endpoint: endpoint, token: "token-one", tokenHeader: "Authorization")
        if dailyConsent, let scope = await container.currentConsentScope(for: .webhook) {
            _ = await container.acceptConsentIfCurrent(scope)
        }
        return Fixture(
            container: container,
            defaults: defaults,
            telegramConsent: telegramConsent,
            webhookConsent: webhookConsent
        )
    }

    private func enable(_ fixture: Fixture) async throws -> AutomaticWorkoutWebhookConsentScope {
        let draft = await fixture.container.automaticWorkoutWebhookDraftScope()
        let scope = try XCTUnwrap(draft)
        let enabled = await fixture.container.enableAutomaticWorkoutWebhookDelivery(ifCurrent: scope)
        XCTAssertTrue(enabled)
        return scope
    }

    private func workout(endingAt end: Date) -> WorkoutDTO {
        WorkoutDTO(
            id: "11111111-2222-3333-4444-555555555555",
            type: .outdoorRun,
            startDate: end.addingTimeInterval(-1_800),
            endDate: end,
            durationMinutes: 30,
            distanceKm: 5,
            activeEnergyKcal: 400,
            avgHeartRate: 150,
            maxHeartRate: 170,
            route: [],
            durationSeconds: 1_800,
            distanceMeters: 5_000
        )
    }

    func test_scopeBindsExactEndpointWithoutStoringPathOrToken() throws {
        let first = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: "token-one")
        let rotated = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: "token-two")
        let otherPath = try WebhookConfiguration(
            endpoint: XCTUnwrap(URL(string: "https://hooks.example.com/pulse/other")),
            token: "token-one"
        )
        let scope = AutomaticWorkoutWebhookConsentScope(identity: first.consentIdentity)

        XCTAssertEqual(scope, AutomaticWorkoutWebhookConsentScope(identity: rotated.consentIdentity))
        XCTAssertNotEqual(scope, AutomaticWorkoutWebhookConsentScope(identity: otherPath.consentIdentity))
        XCTAssertEqual(scope.payloadVersion, "workout-event-v1")
        XCTAssertEqual(scope.disclosureVersion, "1")
        XCTAssertEqual(scope.targetDisplayName, "hooks.example.com")
        XCTAssertFalse(scope.id.contains("secret-path"))
        XCTAssertFalse(scope.id.contains("hooks.example.com"))
        let encoded = String(decoding: try JSONEncoder().encode(scope), as: UTF8.self)
        XCTAssertFalse(encoded.contains("secret-path"))
        XCTAssertFalse(encoded.contains("token-one"))
        XCTAssertEqual(AutomaticWorkoutConsentScope.currentPayloadVersion, "workout-text-v1")
    }

    func test_defaultOffAndEnableRequiresCurrentScopeWorkoutsAndEnrolment() async throws {
        let fixture = try await makeFixture()
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        let initial = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNil(initial)

        let scope = try await enable(fixture)

        XCTAssertTrue(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutTelegramEnabled)
        let record = try XCTUnwrap(fixture.webhookConsent.currentRecord(for: scope))
        let configuration = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertEqual(configuration?.scopeID, "\(scope.id):\(record.activationID.uuidString)")
        XCTAssertEqual(configuration?.activationDate, record.acceptedAt)
        let target = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertEqual(target?.configuration.endpoint.absoluteString, endpoint)
        XCTAssertEqual(target?.configuration.token, "token-one")

        let withoutWorkouts = try await makeFixture(categories: ["steps"])
        let unavailable = await withoutWorkouts.container.automaticWorkoutWebhookDraftScope()
        XCTAssertNil(unavailable)

        let notEnrolled = try await makeFixture()
        notEnrolled.container.preferences.webhookExportEnabled = false
        let notEnrolledScope = await notEnrolled.container.automaticWorkoutWebhookDraftScope()
        XCTAssertNotNil(notEnrolledScope)
        _ = try await enable(notEnrolled)
        XCTAssertFalse(notEnrolled.container.preferences.webhookExportEnabled)
        let workoutsOnlyTarget = await notEnrolled.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNotNil(workoutsOnlyTarget)
    }

    func test_workoutsCategoryChangeTurnsBothOffAndOtherCategoriesKeepThemOn() async throws {
        let fixture = try await makeFixture()
        let scope = try await enable(fixture)
        let telegramScope = AutomaticWorkoutConsentScope(chatID: "-1001", messageThreadID: nil, botToken: "token")
        XCTAssertNotNil(fixture.telegramConsent.accept(telegramScope))
        fixture.container.preferences.automaticWorkoutTelegramEnabled = true
        let revision = fixture.container.preferences.automaticWorkoutWebhookConfigurationRevision

        fixture.container.preferences.enabledCategoryIds = ["steps", "workouts", "basal_energy"]

        XCTAssertTrue(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNotNil(fixture.webhookConsent.currentRecord(for: scope))
        XCTAssertEqual(fixture.container.preferences.automaticWorkoutWebhookConfigurationRevision, revision)
        let dailyConsentAfterCategoryChange = await fixture.container.webhookExportIsReady()
        XCTAssertFalse(dailyConsentAfterCategoryChange, "the category change reset the daily export consent")
        let stillConfigured = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNotNil(stillConfigured, "D4: workout events continue until the daily consent is reviewed")
        let stillTargeted = await fixture.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNotNil(stillTargeted)

        fixture.container.preferences.enabledCategoryIds = ["steps", "basal_energy"]

        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNil(fixture.webhookConsent.record())
        XCTAssertNil(fixture.telegramConsent.record())
        XCTAssertGreaterThan(fixture.container.preferences.automaticWorkoutWebhookConfigurationRevision, revision)

        fixture.container.preferences.enabledCategoryIds = ["steps", "basal_energy", "workouts"]
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        let afterReenable = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNil(afterReenable)
    }

    func test_telegramAndWebhookTogglesAreIndependent() async throws {
        let fixture = try await makeFixture()
        let scope = try await enable(fixture)
        let telegramScope = AutomaticWorkoutConsentScope(chatID: "-1001", messageThreadID: nil, botToken: "token")
        XCTAssertNotNil(fixture.telegramConsent.accept(telegramScope))
        fixture.container.preferences.automaticWorkoutTelegramEnabled = true
        let telegramRevision = fixture.container.preferences.automaticWorkoutConfigurationRevision

        fixture.container.preferences.telegramThreadId = 7
        fixture.container.preferences.telegramExportEnabled = false
        await fixture.container.updateTelegramSecret("other", for: "tg_bot_token").value

        XCTAssertFalse(fixture.container.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertTrue(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNotNil(fixture.webhookConsent.currentRecord(for: scope))

        XCTAssertNotNil(fixture.telegramConsent.accept(telegramScope))
        fixture.container.preferences.automaticWorkoutTelegramEnabled = true
        let revisionBeforeWebhookChange = fixture.container.preferences.automaticWorkoutConfigurationRevision
        XCTAssertGreaterThan(revisionBeforeWebhookChange, telegramRevision)

        fixture.container.disableAutomaticWorkoutWebhookDelivery()

        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(fixture.webhookConsent.record())
        XCTAssertTrue(fixture.container.preferences.automaticWorkoutTelegramEnabled)
        XCTAssertNotNil(fixture.telegramConsent.currentRecord(for: telegramScope))
        XCTAssertEqual(fixture.container.preferences.automaticWorkoutConfigurationRevision, revisionBeforeWebhookChange)
    }

    func test_endpointChangeRemovalAndDestinationOffRevokeButTokenRotationDoesNot() async throws {
        let rotated = try await makeFixture()
        let scope = try await enable(rotated)
        try await rotated.container.saveWebhookSettings(endpoint: endpoint, token: "token-two", tokenHeader: "X-Token")
        XCTAssertTrue(rotated.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNotNil(rotated.webhookConsent.currentRecord(for: scope))
        let target = await rotated.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertEqual(target?.configuration.token, "token-two")
        XCTAssertEqual(target?.configuration.tokenHeader, "X-Token")

        try await rotated.container.saveWebhookSettings(
            endpoint: "https://hooks.example.com/pulse/other",
            token: "token-two",
            tokenHeader: "X-Token"
        )
        XCTAssertFalse(rotated.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(rotated.webhookConsent.record())
        let afterEndpointChange = await rotated.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertNil(afterEndpointChange)

        let removed = try await makeFixture()
        _ = try await enable(removed)
        await removed.container.clearWebhookSettings()
        XCTAssertFalse(removed.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(removed.webhookConsent.record())

        let switchedOff = try await makeFixture()
        let keptScope = try await enable(switchedOff)
        let keptRecord = try XCTUnwrap(switchedOff.webhookConsent.record())
        switchedOff.container.preferences.webhookExportEnabled = false
        XCTAssertTrue(switchedOff.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertEqual(switchedOff.webhookConsent.currentRecord(for: keptScope), keptRecord)
        let keptTarget = await switchedOff.container.currentAutomaticWorkoutWebhookTarget()
        XCTAssertEqual(keptTarget?.scopeID, "\(keptScope.id):\(keptRecord.activationID.uuidString)")
        switchedOff.container.turnOffWebhook()
        XCTAssertFalse(switchedOff.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(switchedOff.webhookConsent.record())

        let reset = try await makeFixture()
        _ = try await enable(reset)
        reset.container.prepareForReset()
        XCTAssertFalse(reset.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(reset.webhookConsent.record())

        let preferencesReset = try await makeFixture()
        _ = try await enable(preferencesReset)
        preferencesReset.container.preferences.reset()
        XCTAssertFalse(preferencesReset.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(preferencesReset.webhookConsent.record())
    }

    func test_invalidEditPausesDeliveryWithoutRevokingConsent() async throws {
        let fixture = try await makeFixture()
        let scope = try await enable(fixture)

        fixture.container.preferences.webhookPausedByInvalidEdit = true
        let paused = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNil(paused)
        XCTAssertNotNil(fixture.webhookConsent.currentRecord(for: scope))

        fixture.container.preferences.webhookPausedByInvalidEdit = false
        let resumed = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNotNil(resumed)
    }

    func test_reEnablingCreatesNewActivationScope() async throws {
        let fixture = try await makeFixture()
        _ = try await enable(fixture)
        let first = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        fixture.container.disableAutomaticWorkoutWebhookDelivery()
        _ = try await enable(fixture)
        let second = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        XCTAssertNotNil(first)
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first?.scopeID, second?.scopeID)
    }

    func test_senderMapsOutcomes() async throws {
        let configuration = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: "token-one")
        let target = AutomaticWorkoutWebhookTarget(scopeID: "scope", activationDate: now, configuration: configuration)
        let candidate = AutomaticWorkoutCandidate(id: UUID(), workout: workout(endingAt: now))
        let clock = now

        func result(_ outcome: @escaping @Sendable () throws -> WebhookDelivery) async -> AutomaticWorkoutSendResult {
            await AutomaticWorkoutWebhookSender(
                currentTarget: { target },
                clock: { clock },
                deliver: { _, _, _, _ in try outcome() }
            ).send(candidate, scopeID: "scope", timeZoneIdentifier: "UTC")
        }

        let delivered = await result { WebhookDelivery(statusCode: 202, idempotencyKey: "pc-workout-x") }
        XCTAssertEqual(delivered, .delivered(messageID: 202))
        for error in [WebhookSinkError.httpStatus(400), .httpStatus(401), .httpStatus(404), .redirectRefused(302)] {
            let rejected = await result { throw error }
            XCTAssertEqual(rejected, .rejected(retryAfter: clock.addingTimeInterval(15 * 60)), "\(error)")
        }
        for error in [WebhookSinkError.httpStatus(408), .httpStatus(429), .httpStatus(500), .httpStatus(503)] {
            let refused = await result { throw error }
            XCTAssertEqual(refused, .notSent(retryAfter: clock.addingTimeInterval(15 * 60)), "\(error)")
        }
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .serverCertificateUntrusted] {
            let unreachable = await result { throw WebhookSinkError.transportFailure(code: code.rawValue) }
            XCTAssertEqual(unreachable, .notSent(retryAfter: clock.addingTimeInterval(5 * 60)), "\(code)")
        }
        let neverLeft = await result { throw WebhookSinkError.notSent }
        XCTAssertEqual(neverLeft, .notSent(retryAfter: clock.addingTimeInterval(5 * 60)))
        for code in [URLError.Code.timedOut, .networkConnectionLost] {
            let ambiguous = await result { throw WebhookSinkError.transportFailure(code: code.rawValue) }
            XCTAssertEqual(ambiguous, .rejected(retryAfter: clock.addingTimeInterval(5 * 60)), "\(code)")
        }
        let cancelledInFlight = await result { throw CancellationError() }
        XCTAssertEqual(cancelledInFlight, .rejected(retryAfter: clock.addingTimeInterval(5 * 60)))
        let revoked = await result { throw HealthExportAuthorizationError.consentRequired }
        XCTAssertEqual(revoked, .notSent(retryAfter: clock))
    }

    func test_senderSendsNothingWithoutCurrentTargetAndRechecksAuthorizationPerAttempt() async throws {
        let configuration = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: "token-one")
        let candidate = AutomaticWorkoutCandidate(id: UUID(), workout: workout(endingAt: now))
        let calls = LockedValues<String>()

        let missing = await AutomaticWorkoutWebhookSender(
            currentTarget: { nil },
            deliver: { _, _, _, _ in
                calls.append("deliver")
                return WebhookDelivery(statusCode: 200, idempotencyKey: "k")
            }
        ).send(candidate, scopeID: "scope", timeZoneIdentifier: "UTC")
        guard case .notSent = missing else { return XCTFail("\(missing)") }

        let otherScope = await AutomaticWorkoutWebhookSender(
            currentTarget: {
                AutomaticWorkoutWebhookTarget(scopeID: "other", activationDate: Date(), configuration: configuration)
            },
            deliver: { _, _, _, _ in
                calls.append("deliver")
                return WebhookDelivery(statusCode: 200, idempotencyKey: "k")
            }
        ).send(candidate, scopeID: "scope", timeZoneIdentifier: "UTC")
        guard case .notSent = otherScope else { return XCTFail("\(otherScope)") }
        XCTAssertEqual(calls.values, [])

        let targets = LockedValues<AutomaticWorkoutWebhookTarget?>()
        targets.append(AutomaticWorkoutWebhookTarget(scopeID: "scope", activationDate: Date(), configuration: configuration))
        let authorizations = LockedValues<Bool>()
        _ = await AutomaticWorkoutWebhookSender(
            currentTarget: { targets.values.last ?? nil },
            deliver: { _, _, _, authorize in
                authorizations.append(await authorize())
                targets.append(nil)
                authorizations.append(await authorize())
                return WebhookDelivery(statusCode: 200, idempotencyKey: "k")
            }
        ).send(candidate, scopeID: "scope", timeZoneIdentifier: "UTC")
        XCTAssertEqual(authorizations.values, [true, false])
    }

    func test_liveSenderPostsWorkoutEventToStoredEndpointWithToken() async throws {
        WorkoutWebhookStubProtocol.reset(status: 200)
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [WorkoutWebhookStubProtocol.self]
        let configuration = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: "token-one")
        let sender = AutomaticWorkoutWebhookSender(
            session: URLSession(configuration: sessionConfiguration),
            appVersion: "1.2.0",
            currentTarget: {
                AutomaticWorkoutWebhookTarget(scopeID: "scope", activationDate: Date(), configuration: configuration)
            }
        )

        let result = await sender.send(
            AutomaticWorkoutCandidate(id: UUID(), workout: workout(endingAt: now)),
            scopeID: "scope",
            timeZoneIdentifier: "UTC"
        )

        XCTAssertEqual(result, .delivered(messageID: 200))
        let request = try XCTUnwrap(WorkoutWebhookStubProtocol.request)
        XCTAssertEqual(request.url?.absoluteString, endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-one")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "pc-workout-666ff6ccaa5b")
        let body = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(WorkoutWebhookStubProtocol.body)) as? [String: Any]
        )
        XCTAssertEqual(body["event_type"] as? String, "workout")
        XCTAssertNil(body["summary"])
        XCTAssertNil(body["files"])
        XCTAssertNotNil(body["workout"])
        XCTAssertNotNil(body["workout_text"])
    }

    func test_telegramFailureDoesNotBlockWebhookDeliveryAndRecordsStaySeparate() async throws {
        let end = now.addingTimeInterval(-60)
        let candidate = AutomaticWorkoutCandidate(id: UUID(), workout: workout(endingAt: end))
        let telegramAttempts = InMemoryAutomaticWorkoutAttemptStore()
        let webhookAttempts = InMemoryAutomaticWorkoutAttemptStore()
        let clock = now
        func coordinator(
            result: AutomaticWorkoutSendResult,
            attempts: InMemoryAutomaticWorkoutAttemptStore,
            scopeID: String
        ) -> AutomaticWorkoutDeliveryCoordinator {
            AutomaticWorkoutDeliveryCoordinator(
                source: FixedWorkoutSource(candidates: [candidate]),
                sender: FixedWorkoutSender(result: result),
                attempts: attempts,
                configuration: {
                    AutomaticWorkoutDeliveryConfiguration(
                        scopeID: scopeID,
                        activationDate: clock.addingTimeInterval(-3_600),
                        timeZoneIdentifier: "UTC"
                    )
                },
                protectedDataAvailable: { true },
                clock: { clock }
            )
        }
        let telegram = coordinator(result: .deliveryUnknown, attempts: telegramAttempts, scopeID: "telegram")
        let webhook = coordinator(result: .delivered(messageID: 200), attempts: webhookAttempts, scopeID: "webhook")
        let suite = "AutomaticWorkoutWebhookTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let preferences = PreferencesStore(defaults: defaults)
        preferences.automaticWorkoutWebhookEnabled = true
        let controller = AutomaticWorkoutObserverController(
            store: SilentObserverHealthStore(),
            preferences: preferences,
            coordinators: [telegram, webhook]
        )

        controller.reconcile()
        for _ in 0..<200 {
            if await webhookAttempts.record(for: candidate.id)?.state == .delivered(messageID: 200),
               await telegramAttempts.record(for: candidate.id)?.state == .deliveryUnknown { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let webhookRecord = await webhookAttempts.record(for: candidate.id)
        let telegramRecord = await telegramAttempts.record(for: candidate.id)
        XCTAssertEqual(webhookRecord?.state, .delivered(messageID: 200))
        XCTAssertEqual(webhookRecord?.scopeID, "webhook")
        XCTAssertEqual(telegramRecord?.state, .deliveryUnknown)
        XCTAssertEqual(telegramRecord?.scopeID, "telegram")
    }

    func test_webhookAttemptFileIsSeparateFromTelegramFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutomaticWorkoutWebhookTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let telegram = AutomaticWorkoutAttemptFileStore(url: directory.appendingPathComponent("attempts-v1.json"))
        let webhook = AutomaticWorkoutAttemptFileStore(url: directory.appendingPathComponent("attempts-webhook-v1.json"))
        let id = UUID()
        let record = AutomaticWorkoutAttemptRecord(
            workoutID: id,
            workoutEndDate: now,
            scopeID: "webhook",
            attemptCount: 1,
            updatedAt: now,
            state: .delivered(messageID: 200)
        )

        let saved = await webhook.save(record)
        XCTAssertTrue(saved)
        let telegramLookup = await telegram.lookup(id)
        XCTAssertEqual(telegramLookup, .missing)
        let reopened = AutomaticWorkoutAttemptFileStore(url: directory.appendingPathComponent("attempts-webhook-v1.json"))
        let webhookLookup = await reopened.lookup(id)
        XCTAssertEqual(webhookLookup, .found(record))
    }

    func test_modelTogglePresentsConsentAndReportsWhatIsMissing() async throws {
        let fixture = try await makeFixture()
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        XCTAssertFalse(model.workoutEventsEnabled)
        XCTAssertEqual(model.workoutEventsState, .off)

        await model.setWorkoutEvents(enabled: true)
        let scope = try XCTUnwrap(model.presentedWorkoutConsent)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)

        await model.allowWorkoutConsent(scope)
        XCTAssertNil(model.presentedWorkoutConsent)
        XCTAssertTrue(model.workoutEventsEnabled)
        XCTAssertEqual(model.workoutEventsState, .on)
        XCTAssertTrue(fixture.container.preferences.automaticWorkoutWebhookEnabled)

        await model.setWorkoutEvents(enabled: false)
        XCTAssertFalse(model.workoutEventsEnabled)
        XCTAssertEqual(model.workoutEventsState, .off)
        XCTAssertNil(fixture.webhookConsent.record())

        fixture.container.preferences.enabledCategoryIds = ["steps"]
        await model.setWorkoutEvents(enabled: true)
        XCTAssertNil(model.presentedWorkoutConsent)
        XCTAssertFalse(model.workoutEventsEnabled)
        XCTAssertEqual(model.workoutEventsState, .blocked(WebhookDestinationModel.workoutEventsNotTurnedOnMessage))
        XCTAssertEqual(
            WebhookDestinationModel.workoutEventsNotTurnedOnMessage,
            "Not turned on. Needs a saved URL and the Workouts category on"
        )
        await model.refreshWorkoutEvents()
        XCTAssertEqual(model.workoutEventsState, .blocked(WebhookDestinationModel.workoutEventsNotTurnedOnMessage))
    }

    func test_enablingRequiresCurrentDailyWebhookConsent() async throws {
        let fixture = try await makeFixture(dailyConsent: false)
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        await model.setWorkoutEvents(enabled: true)
        let scope = try XCTUnwrap(model.presentedWorkoutConsent)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(fixture.webhookConsent.record())

        await model.allowWorkoutConsent(scope)
        XCTAssertTrue(model.workoutEventsEnabled)
        XCTAssertNotNil(fixture.webhookConsent.currentRecord(for: scope))
        XCTAssertFalse(fixture.container.preferences.webhookExportEnabled)
        XCTAssertNil(fixture.container.consentStore.record(for: .webhook))
        let dailyReady = await fixture.container.webhookExportIsReady()
        XCTAssertFalse(dailyReady)
    }

    func test_modelDeclinedConsentLeavesDeliveryOffAndStaleScopeIsRefused() async throws {
        let fixture = try await makeFixture()
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()

        await model.setWorkoutEvents(enabled: true)
        model.declineWorkoutConsent()
        XCTAssertNil(model.presentedWorkoutConsent)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)

        await model.setWorkoutEvents(enabled: true)
        let scope = try XCTUnwrap(model.presentedWorkoutConsent)
        try await fixture.container.saveWebhookSettings(
            endpoint: "https://hooks.example.com/pulse/other",
            token: "token-one",
            tokenHeader: "Authorization"
        )
        await model.allowWorkoutConsent(scope)
        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertNil(fixture.webhookConsent.record())
        XCTAssertEqual(
            model.workoutEventsState,
            .blocked("Webhook settings changed while the sheet was open. Turn this on again to review")
        )
    }

    func test_toggleWithUnsavedEditsSavesNothingAndAsksToContinueFirst() async throws {
        let fixture = try await makeFixture()
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        model.endpoint = "https://hooks.example.com/pulse/edited"

        await model.setWorkoutEvents(enabled: true)

        XCTAssertNil(model.presentedWorkoutConsent)
        XCTAssertEqual(model.workoutEventsState, .blocked("Not turned on. Save your changes with Continue first"))
        let stored = await fixture.container.storedWebhookSettings()
        XCTAssertEqual(stored?.endpoint, endpoint)
        let dailyConsentKept = await fixture.container.webhookExportIsReady()
        XCTAssertTrue(dailyConsentKept)
    }

    func test_continueWithChangedURLTurnsDeliveryOffAndSaysSo() async throws {
        let fixture = try await makeFixture()
        _ = try await enable(fixture)
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        XCTAssertTrue(model.workoutEventsEnabled)
        model.endpoint = "https://hooks.example.com/pulse/edited"

        await model.continueToConsent()

        XCTAssertFalse(fixture.container.preferences.automaticWorkoutWebhookEnabled)
        XCTAssertFalse(model.workoutEventsEnabled)
        XCTAssertEqual(
            model.workoutEventsState,
            .blocked("Turned off: the webhook URL changed. Turn on to review again")
        )
    }

    func test_cardStatusForEachAttemptState() async throws {
        let fixture = try await makeFixture()
        _ = try await enable(fixture)
        let model = WebhookDestinationModel(sendTest: { _, _ in 200 })
        model.attach(fixture.container)
        await model.load()
        let current = await fixture.container.currentAutomaticWorkoutWebhookConfiguration()
        let configuration = try XCTUnwrap(current)
        let workoutID = UUID()
        let limit = AutomaticWorkoutDeliveryCoordinator.maximumConfirmedAttempts

        func status(
            _ state: AutomaticWorkoutAttemptState,
            attempts: Int,
            endedAgo: TimeInterval = 600
        ) async -> AutomaticWorkoutCardState {
            _ = await fixture.container.automaticWorkoutWebhookAttempts.save(AutomaticWorkoutAttemptRecord(
                workoutID: workoutID,
                workoutEndDate: Date().addingTimeInterval(-endedAgo),
                scopeID: configuration.scopeID,
                attemptCount: attempts,
                updatedAt: now,
                state: state
            ))
            await model.refreshWorkoutEvents()
            return model.workoutEventsState
        }

        let exhausted = await status(.rejected(retryAfter: nil), attempts: limit)
        XCTAssertEqual(exhausted, .blocked("Not delivered after 3 attempts. This workout will not be sent"))
        let waiting = await status(.rejected(retryAfter: Date().addingTimeInterval(600)), attempts: 1)
        guard case .blocked(let waitingText) = waiting else { return XCTFail("\(waiting)") }
        XCTAssertTrue(waitingText.hasPrefix("Not delivered yet. Next try after "), waitingText)
        let due = await status(.rejected(retryAfter: Date().addingTimeInterval(-600)), attempts: 0)
        XCTAssertEqual(due, .blocked("Not delivered yet. Next try on the next background check"))
        let dueWithoutTime = await status(.rejected(retryAfter: nil), attempts: 2)
        XCTAssertEqual(dueWithoutTime, .blocked("Not delivered yet. Next try on the next background check"))
        let expired = await status(.rejected(retryAfter: nil), attempts: 0, endedAgo: 73 * 3_600)
        XCTAssertEqual(expired, .blocked("Not delivered within 72 hours. This workout will not be sent"))
        let almostExpired = await status(.rejected(retryAfter: nil), attempts: 0, endedAgo: 71 * 3_600)
        XCTAssertEqual(almostExpired, .blocked("Not delivered yet. Next try on the next background check"))
        let staleSending = await status(.sending, attempts: 1, endedAgo: 73 * 3_600)
        XCTAssertEqual(staleSending, .blocked("Result unknown. This workout will not be sent"))
        let staleUnknown = await status(.deliveryUnknown, attempts: 1, endedAgo: 73 * 3_600)
        XCTAssertEqual(staleUnknown, .blocked("Result unknown. This workout will not be sent"))
        let sending = await status(.sending, attempts: 1)
        XCTAssertEqual(sending, .blocked("Sending now"))
        let unknown = await status(.deliveryUnknown, attempts: limit)
        XCTAssertEqual(unknown, .deliveryUnknown(workoutID))
        let delivered = await status(.delivered(messageID: 200), attempts: 1)
        XCTAssertEqual(delivered, .delivered(now))

        fixture.container.preferences.webhookPausedByInvalidEdit = true
        await model.refreshWorkoutEvents()
        XCTAssertEqual(model.workoutEventsState, .blocked("Paused. The webhook URL on this screen is not valid"))
        XCTAssertTrue(model.workoutEventsEnabled)
        fixture.container.preferences.webhookPausedByInvalidEdit = false
        fixture.webhookConsent.accept(AutomaticWorkoutWebhookConsentScope(
            identity: configurationIdentity(),
            payloadVersion: "workout-event-v0"
        ))
        await model.refreshWorkoutEvents()
        XCTAssertEqual(model.workoutEventsState, .blocked("Paused. Turn this off and on to review again"))
    }

    private func configurationIdentity() -> WebhookConsentIdentity {
        try! WebhookConfiguration(endpoint: URL(string: endpoint)!, token: nil).consentIdentity
    }

    func test_exhaustedTextIsSharedWithTheTelegramCard() {
        let record = AutomaticWorkoutAttemptRecord(
            workoutID: UUID(),
            workoutEndDate: now,
            scopeID: "scope",
            attemptCount: 3,
            updatedAt: now,
            state: .rejected(retryAfter: nil)
        )
        var retrying = record
        retrying.attemptCount = 2
        var unknownAtCap = record
        unknownAtCap.state = .deliveryUnknown
        XCTAssertTrue(AutomaticWorkoutCardState.isExhausted(record))
        XCTAssertFalse(AutomaticWorkoutCardState.isExhausted(retrying))
        XCTAssertFalse(AutomaticWorkoutCardState.isExhausted(unknownAtCap))
        XCTAssertEqual(
            AutomaticWorkoutCardState.exhaustedMessage,
            "Not delivered after 3 attempts. This workout will not be sent"
        )
        XCTAssertEqual(
            AutomaticWorkoutCardState.telegramRejectedStatus(for: record),
            .blocked(AutomaticWorkoutCardState.exhaustedMessage)
        )
        XCTAssertEqual(
            AutomaticWorkoutCardState.telegramRejectedStatus(for: retrying),
            .blocked("Last delivery was rejected \u{2014} Pulse Commit will retry when allowed")
        )
    }

    func test_disclosureNamesHostFieldsAndExclusions() throws {
        let configuration = try WebhookConfiguration(endpoint: XCTUnwrap(URL(string: endpoint)), token: nil)
        let disclosure = AutomaticWorkoutWebhookDisclosure(
            scope: AutomaticWorkoutWebhookConsentScope(identity: configuration.consentIdentity)
        )
        XCTAssertEqual(disclosure.target, "hooks.example.com")
        XCTAssertTrue(disclosure.fields.contains("One JSON request per finished workout"))
        XCTAssertTrue(disclosure.fields.contains("the local day"))
        XCTAssertTrue(disclosure.fields.contains("an identifier made from a hash of the workout's Health ID"))
        XCTAssertTrue(disclosure.fields.contains("so the server can receive a workout more than once"))
        XCTAssertTrue(disclosure.fields.contains("No source app or device, effort, heart rate recovery, route, GPS"))
        XCTAssertTrue(disclosure.timing.contains("Sent in the background without asking again each time."))
        XCTAssertTrue(disclosure.timing.contains("Only workouts that end after you turn this on are sent, and only within 72 hours of ending."))
        XCTAssertTrue(disclosure.timing.hasSuffix("A workout is given up after the server refuses it or fails to answer 3 times, or when the 72 hours have passed. While the server cannot be reached or answers with a temporary error, Pulse Commit keeps trying."))
        XCTAssertFalse(disclosure.timing.contains("3 failed attempts"))
        XCTAssertTrue(disclosure.separation.contains("separate from daily exports and from Telegram workout messages"))
        XCTAssertTrue(disclosure.separation.contains("It applies only to the webhook URL saved on this screen; changing the URL turns it off."))
        XCTAssertFalse(disclosure.separation.contains("exact"))
        XCTAssertEqual(AutomaticWorkoutCardCopy.webhook.title, "Send finished workouts")
        XCTAssertEqual(
            AutomaticWorkoutCardCopy.webhook.detail,
            "One JSON request per saved workout. Best effort: iPhone lock, sync, background time and network can delay it. A workout is given up after 3 refused or unanswered attempts, or after 72 hours."
        )
        XCTAssertEqual(AutomaticWorkoutCardCopy.telegram.title, "Send finished workouts automatically")
        XCTAssertEqual(
            AutomaticWorkoutCardCopy.telegram.detail,
            "One text-only message per saved workout. Best effort; iPhone lock, sync, background time, and network can delay it."
        )
        XCTAssertEqual(AutomaticWorkoutWebhookConsentScope.currentDisclosureVersion, "1")
        XCTAssertTrue(WebhookTokenFormatting.workoutPayloadPreview.contains("\"event_type\": \"workout\""))
        XCTAssertEqual(WebhookTokenFormatting.payloadHint(workoutEvents: false), "1 request per day")
        XCTAssertEqual(WebhookTokenFormatting.payloadHint(workoutEvents: true), "1 per day + 1 per workout")
        for text in [
            disclosure.title, disclosure.fields, disclosure.readers, disclosure.retention, disclosure.timing,
            disclosure.revocation, disclosure.separation, AutomaticWorkoutCardCopy.webhook.detail,
            AutomaticWorkoutCardCopy.webhook.footnote, AutomaticWorkoutCardCopy.webhook.unknownStatus,
            AutomaticWorkoutCardCopy.webhook.retryDialogMessage
        ] {
            XCTAssertFalse(text.contains("\u{2014}"), text)
        }
    }
}

private final class LockedValues<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Value] = []
    func append(_ value: Value) { lock.lock(); storage.append(value); lock.unlock() }
    var values: [Value] { lock.lock(); defer { lock.unlock() }; return storage }
}

private struct FixedWorkoutSource: AutomaticWorkoutQuerying {
    let candidates: [AutomaticWorkoutCandidate]
    func workouts(from: Date, to: Date) async throws -> [AutomaticWorkoutCandidate] { candidates }
}

private struct FixedWorkoutSender: AutomaticWorkoutSending {
    let result: AutomaticWorkoutSendResult
    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult { result }
}

private final class SilentObserverHealthStore: AutomaticWorkoutObserverHealthStore, @unchecked Sendable {
    func execute(_ query: HKQuery) {}
    func stop(_ query: HKQuery) {}
    func enableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {}
    func disableWorkoutBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {}
    func enableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {}
    func disableHeartRateBackgroundDelivery(completion: @escaping @Sendable (Bool, Error?) -> Void) {}
}

private final class WorkoutWebhookStubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var request: URLRequest?
    nonisolated(unsafe) static var body: Data?

    static func reset(status: Int) {
        self.status = status
        request = nil
        body = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.request = request
        Self.body = request.httpBody ?? Self.read(request.httpBodyStream)
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    private static func read(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
