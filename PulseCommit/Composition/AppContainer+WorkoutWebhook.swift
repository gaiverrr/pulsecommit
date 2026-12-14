import Foundation
import HealthCore

extension AppContainer {
    func automaticWorkoutWebhookDraftScope() async -> AutomaticWorkoutWebhookConsentScope? {
        (await resolvedAutomaticWorkoutWebhookScope())?.scope
    }

    func enableAutomaticWorkoutWebhookDelivery(ifCurrent scope: AutomaticWorkoutWebhookConsentScope) async -> Bool {
        guard await webhookExportIsReady(),
              let current = await automaticWorkoutWebhookDraftScope(), current == scope,
              automaticWorkoutWebhookConsentStore.accept(scope) != nil else { return false }
        preferences.automaticWorkoutWebhookEnabled = true
        return true
    }

    func disableAutomaticWorkoutWebhookDelivery() {
        automaticWorkoutWebhookConsentStore.invalidate()
        preferences.automaticWorkoutWebhookEnabled = false
    }

    func currentAutomaticWorkoutWebhookConfiguration() async -> AutomaticWorkoutDeliveryConfiguration? {
        guard let target = await currentAutomaticWorkoutWebhookTarget() else { return nil }
        return AutomaticWorkoutDeliveryConfiguration(
            scopeID: target.scopeID,
            activationDate: target.activationDate,
            timeZoneIdentifier: TimeZone.current.identifier
        )
    }

    func currentAutomaticWorkoutWebhookTarget() async -> AutomaticWorkoutWebhookTarget? {
        guard preferences.automaticWorkoutWebhookEnabled,
              let resolved = await resolvedAutomaticWorkoutWebhookScope(),
              preferences.automaticWorkoutWebhookEnabled,
              let record = automaticWorkoutWebhookConsentStore.currentRecord(for: resolved.scope) else { return nil }
        return AutomaticWorkoutWebhookTarget(
            scopeID: "\(resolved.scope.id):\(record.activationID.uuidString)",
            activationDate: record.acceptedAt,
            configuration: resolved.configuration
        )
    }

    private func resolvedAutomaticWorkoutWebhookScope() async -> (
        scope: AutomaticWorkoutWebhookConsentScope,
        configuration: WebhookConfiguration
    )? {
        await webhookWritesSettled()
        await migrateWebhookEnrolmentIfNeeded()
        let preferenceRevision = preferences.automaticWorkoutWebhookConfigurationRevision
        let settingsRevision = webhookSettingsRevision
        guard automaticWorkoutWebhookPrerequisitesMet,
              let configuration = await currentWebhookConfiguration(),
              preferenceRevision == preferences.automaticWorkoutWebhookConfigurationRevision,
              settingsRevision == webhookSettingsRevision,
              automaticWorkoutWebhookPrerequisitesMet else { return nil }
        return (AutomaticWorkoutWebhookConsentScope(identity: configuration.consentIdentity), configuration)
    }

    private var automaticWorkoutWebhookPrerequisitesMet: Bool {
        preferences.webhookExportEnabled &&
            !preferences.webhookPausedByInvalidEdit &&
            preferences.enabledCategoryIds.contains("workouts")
    }
}
