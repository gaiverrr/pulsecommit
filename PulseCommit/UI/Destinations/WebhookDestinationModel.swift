import Foundation
import HealthCore

enum WebhookTestStatus: Equatable {
    case idle
    case sending
    case delivered(host: String, statusCode: Int)
    case checked(host: String, reply: WebhookTestReply)
    case failed(String)
}

@MainActor
final class WebhookDestinationModel: ObservableObject {
    typealias TestSender = @Sendable (WebhookConfiguration, String) async throws -> Int
    typealias ConnectionChecker = @Sendable (WebhookConfiguration, String) async throws -> WebhookTestReply

    enum ConsentStatus: Equatable {
        case current
        case reviewRequired
    }

    static let workoutEventsNotTurnedOnMessage = "Not turned on. Needs a saved URL and the Workouts category on"
    static let unsavedChangesMessage = "Not turned on. Save your changes with Continue first"
    static let settingsChangedMessage = "Webhook settings changed while the sheet was open. Turn this on again to review"
    static let loadErrorMessage = "Could not read the webhook settings from Keychain. Go back and open Webhook again."

    @Published var endpoint: String { didSet { draftChanged() } }
    @Published var token: String { didSet { draftChanged() } }
    @Published var tokenHeader: String { didSet { draftChanged() } }
    @Published private(set) var testStatus: WebhookTestStatus
    @Published private(set) var saveError: String?
    @Published private(set) var loadError: String?
    @Published var presentedConsent: HealthExportConsentScope?
    @Published private(set) var consentScope: HealthExportConsentScope?
    @Published private(set) var consentIsCurrent = false
    @Published private(set) var stored: WebhookSettingsDraft?
    @Published private(set) var loaded: Bool
    @Published private(set) var dailyExportEnabled = false
    @Published private(set) var dailyExportNotice: String?
    @Published var presentedWorkoutConsent: AutomaticWorkoutWebhookConsentScope?
    @Published private(set) var workoutEventsEnabled = false
    @Published private(set) var workoutEventsState: AutomaticWorkoutCardState = .off

    private let checkConnection: ConnectionChecker
    private let appVersion: String
    private var container: AppContainer?
    private var generation: UInt64 = 0
    private var testRun = 0
    private var applyingLoad = false
    private var workoutEventsNotice: String?
    private var workoutRefresh = 0

    init(
        initialDraft: WebhookSettingsDraft? = nil,
        initialTestStatus: WebhookTestStatus = .idle,
        appVersion: String = WebhookDestinationModel.bundleVersion,
        checkConnection: @escaping ConnectionChecker
    ) {
        let draft = initialDraft ?? .empty
        _endpoint = Published(initialValue: draft.endpoint)
        _token = Published(initialValue: draft.token)
        _tokenHeader = Published(initialValue: draft.tokenHeader)
        _testStatus = Published(initialValue: initialTestStatus)
        _loaded = Published(initialValue: initialDraft != nil)
        self.appVersion = appVersion
        self.checkConnection = checkConnection
    }

    convenience init(
        initialDraft: WebhookSettingsDraft? = nil,
        initialTestStatus: WebhookTestStatus = .idle,
        appVersion: String = WebhookDestinationModel.bundleVersion,
        sendTest: @escaping TestSender
    ) {
        self.init(
            initialDraft: initialDraft,
            initialTestStatus: initialTestStatus,
            appVersion: appVersion,
            checkConnection: { configuration, appVersion in
                WebhookTestReply(statusCode: try await sendTest(configuration, appVersion), outcome: .unverified)
            }
        )
    }

    nonisolated static func liveCheck(session: URLSession) -> ConnectionChecker {
        { configuration, appVersion in
            try await WebhookSink(configuration: configuration, session: session)
                .checkConnection(appVersion: appVersion)
        }
    }

    nonisolated static var bundleVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    var draft: WebhookSettingsDraft {
        WebhookSettingsDraft(endpoint: endpoint, token: token, tokenHeader: tokenHeader)
    }

    var validatedConfiguration: WebhookConfiguration? {
        try? draft.configuration()
    }

    var endpointValidationMessage: String? {
        guard let error = draft.validationError, error != .invalidToken else { return nil }
        return error.localizedDescription
    }

    var tokenValidationMessage: String? {
        guard draft.validationError == .invalidToken else { return nil }
        return WebhookConfigurationError.invalidToken.localizedDescription
    }

    var canSendTest: Bool {
        validatedConfiguration != nil && testStatus != .sending
    }

    var canContinue: Bool {
        loaded && validatedConfiguration != nil
    }

    var hasStoredSettings: Bool {
        stored != nil
    }

    var consentStatus: ConsentStatus? {
        guard consentScope != nil else { return nil }
        guard consentIsCurrent,
              let draftIdentity = draft.consentIdentity,
              draftIdentity == stored?.consentIdentity else { return .reviewRequired }
        return .current
    }

    func attach(_ container: AppContainer) {
        guard self.container == nil else { return }
        self.container = container
        generation = container.resetGeneration
    }

    func load() async {
        guard let container else { return }
        if loaded && generation == container.resetGeneration {
            await refresh()
            return
        }
        await container.webhookWritesSettled()
        let currentGeneration = container.resetGeneration
        do {
            let value = try await container.loadWebhookSettings()
            let draft = value ?? .empty
            applyingLoad = true
            endpoint = draft.endpoint
            token = draft.token
            tokenHeader = draft.tokenHeader
            applyingLoad = false
            stored = value
            testRun += 1
            testStatus = .idle
            saveError = nil
            loadError = nil
            presentedConsent = nil
            generation = currentGeneration
            loaded = true
            await refresh()
        } catch {
            loaded = false
            loadError = Self.loadErrorMessage
        }
    }

    func sendTest() async {
        guard let configuration = validatedConfiguration, testStatus != .sending else { return }
        testRun += 1
        let run = testRun
        testStatus = .sending
        let result: WebhookTestStatus
        do {
            let reply = try await checkConnection(configuration, appVersion)
            result = reply.outcome == .unverified
                ? .delivered(host: configuration.host, statusCode: reply.statusCode)
                : .checked(host: configuration.host, reply: reply)
        } catch {
            result = .failed(error.localizedDescription)
        }
        guard run == testRun else { return }
        testStatus = result
    }

    func continueToConsent() async {
        guard canContinue else { return }
        let workoutEventsWereOn = container?.preferences.automaticWorkoutWebhookEnabled ?? false
        let receivedWorkoutsOnly = workoutEventsWereOn && container?.preferences.webhookExportEnabled == false
        dailyExportNotice = nil
        guard await persist() else { return }
        if workoutEventsWereOn, container?.preferences.automaticWorkoutWebhookEnabled == false {
            workoutEventsNotice = "Turned off: the webhook URL changed. Turn on to review again"
        }
        await refresh()
        guard !receivedWorkoutsOnly else { return }
        guard let scope = consentScope else {
            saveError = "Turn on at least one category to continue."
            return
        }
        presentedConsent = scope
    }

    func reviewConsent() async {
        await continueToConsent()
    }

    func setDailyExport(enabled: Bool) async {
        guard let container else { return }
        dailyExportNotice = nil
        guard enabled else {
            container.turnOffWebhookDailyExport()
            await refresh()
            return
        }
        guard let stored, draft.normalized == stored.normalized else {
            dailyExportNotice = Self.unsavedChangesMessage
            return
        }
        await refresh()
        guard let scope = consentScope else {
            dailyExportNotice = "Not turned on. Needs a saved URL and at least one category on"
            return
        }
        presentedConsent = scope
    }

    var dailyExportStatus: String {
        if let dailyExportNotice { return dailyExportNotice }
        guard dailyExportEnabled else { return "OFF" }
        return consentStatus == .current ? "ON" : "ON · review Export consent before the next export"
    }

    func allowConsent(_ scope: HealthExportConsentScope) async {
        guard let container else { return }
        let accepted = await container.acceptConsentIfCurrent(scope)
        presentedConsent = nil
        dailyExportNotice = accepted ? nil : Self.settingsChangedMessage
        await refresh()
    }

    func declineConsent() {
        presentedConsent = nil
    }

    func setWorkoutEvents(enabled: Bool) async {
        guard let container else { return }
        workoutEventsNotice = nil
        workoutRefresh += 1
        guard enabled else {
            container.disableAutomaticWorkoutWebhookDelivery()
            workoutEventsEnabled = false
            workoutEventsState = .off
            return
        }
        if let stored, draft.normalized != stored.normalized {
            showWorkoutEventsNotice(Self.unsavedChangesMessage)
            return
        }
        guard stored != nil,
              let scope = await container.automaticWorkoutWebhookDraftScope() else {
            showWorkoutEventsNotice(Self.workoutEventsNotTurnedOnMessage)
            return
        }
        presentedWorkoutConsent = scope
    }

    func allowWorkoutConsent(_ scope: AutomaticWorkoutWebhookConsentScope) async {
        guard let container else { return }
        let enabled = await container.enableAutomaticWorkoutWebhookDelivery(ifCurrent: scope)
        presentedWorkoutConsent = nil
        guard enabled else {
            showWorkoutEventsNotice(Self.settingsChangedMessage)
            return
        }
        workoutEventsNotice = nil
        await refreshWorkoutEvents()
    }

    func declineWorkoutConsent() {
        presentedWorkoutConsent = nil
    }

    func retryWorkoutEvent(_ id: UUID) async {
        guard let container else { return }
        await container.automaticWorkoutWebhookCoordinator?.retryUnknown(
            workoutID: id,
            duplicateRiskAcknowledged: true
        )
        container.automaticWorkoutObserverController?.reconcile()
        await refreshWorkoutEvents()
    }

    func refreshWorkoutEvents() async {
        guard let container else { return }
        workoutRefresh += 1
        let run = workoutRefresh
        workoutEventsEnabled = container.preferences.automaticWorkoutWebhookEnabled
        guard workoutEventsEnabled else {
            workoutEventsState = workoutEventsNotice.map(AutomaticWorkoutCardState.blocked) ?? .off
            return
        }
        if container.preferences.automaticWorkoutRegistrationFailed {
            workoutEventsState = .blocked("Background registration failed. Close and reopen Pulse Commit to register again")
            return
        }
        let configuration = await container.currentAutomaticWorkoutWebhookConfiguration()
        guard run == workoutRefresh else { return }
        guard let configuration else {
            workoutEventsState = .blocked(container.preferences.webhookPausedByInvalidEdit
                ? "Paused. The webhook URL on this screen is not valid"
                : "Paused. Turn this off and on to review again")
            return
        }
        let latest = await container.automaticWorkoutWebhookAttempts.latest(scopeID: configuration.scopeID)
        guard run == workoutRefresh else { return }
        switch latest {
        case .unavailable:
            workoutEventsState = .blocked("Delivery state unavailable. Close and reopen Pulse Commit")
        case .missing:
            workoutEventsState = .on
        case .found(let record):
            let expired = record.workoutEndDate < Date().addingTimeInterval(-AutomaticWorkoutDeliveryCoordinator.catchUpInterval)
            switch record.state {
            case .delivered: workoutEventsState = .delivered(record.updatedAt)
            case .deliveryUnknown, .sending:
                if expired {
                    workoutEventsState = .blocked("Result unknown. This workout will not be sent")
                } else if record.state == .sending {
                    workoutEventsState = .blocked("Sending now")
                } else {
                    workoutEventsState = .deliveryUnknown(record.workoutID)
                }
            case .rejected(let retryAfter):
                if AutomaticWorkoutCardState.isExhausted(record) {
                    workoutEventsState = .blocked(AutomaticWorkoutCardState.exhaustedMessage)
                } else if expired {
                    workoutEventsState = .blocked("Not delivered within 72 hours. This workout will not be sent")
                } else if let retryAfter, retryAfter > Date() {
                    workoutEventsState = .blocked("Not delivered yet. Next try after \(retryAfter.formatted(date: .omitted, time: .shortened))")
                } else {
                    workoutEventsState = .blocked("Not delivered yet. Next try on the next background check")
                }
            }
        }
    }

    private func showWorkoutEventsNotice(_ message: String) {
        workoutEventsNotice = message
        workoutEventsEnabled = false
        workoutEventsState = .blocked(message)
    }

    func remove() async {
        guard let container else { return }
        workoutEventsNotice = nil
        workoutRefresh += 1
        workoutEventsEnabled = false
        workoutEventsState = .off
        endpoint = ""
        token = ""
        tokenHeader = WebhookConfiguration.defaultTokenHeader
        testStatus = .idle
        stored = nil
        consentScope = nil
        consentIsCurrent = false
        dailyExportEnabled = false
        dailyExportNotice = nil
        await container.clearWebhookSettings()
    }

    func leave() {
        guard loaded, loadError == nil, let container else { return }
        container.applyWebhookDraftOnLeave(draft, stored: stored, generation: generation)
    }

    private func persist() async -> Bool {
        guard let container else { return false }
        do {
            let configuration = try await container.saveWebhookSettings(
                endpoint: endpoint,
                token: token,
                tokenHeader: tokenHeader
            )
            stored = WebhookSettingsDraft(
                endpoint: configuration.endpoint.absoluteString,
                token: configuration.token ?? "",
                tokenHeader: configuration.tokenHeader
            )
            saveError = nil
            return true
        } catch let error as WebhookConfigurationError {
            saveError = error.localizedDescription
        } catch {
            saveError = "Could not save to Keychain. Try again."
        }
        return false
    }

    private func refresh() async {
        guard let container else { return }
        await container.webhookWritesSettled()
        if let result = try? Optional(await container.loadWebhookSettings()) {
            stored = result
        }
        await refreshDailyExport()
        await refreshWorkoutEvents()
    }

    func refreshDailyExport() async {
        guard let container else { return }
        consentScope = await container.webhookConsentScope()
        consentIsCurrent = await container.webhookExportIsReady()
        dailyExportEnabled = container.preferences.webhookExportEnabled
    }

    private func draftChanged() {
        guard !applyingLoad else { return }
        testRun += 1
        if testStatus != .idle { testStatus = .idle }
        if saveError != nil { saveError = nil }
    }
}
