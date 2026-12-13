import Foundation
import HealthCore

struct AutomaticWorkoutWebhookTarget: Sendable {
    let scopeID: String
    let activationDate: Date
    let configuration: WebhookConfiguration
}

struct AutomaticWorkoutWebhookSender: AutomaticWorkoutSending {
    typealias Delivery = @Sendable (
        _ configuration: WebhookConfiguration,
        _ workout: WorkoutDTO,
        _ timeZoneIdentifier: String,
        _ authorize: @escaping @Sendable () async -> Bool
    ) async throws -> WebhookDelivery

    static let rejectionDelay: TimeInterval = 15 * 60
    static let shortDelay: TimeInterval = 5 * 60

    let currentTarget: @Sendable () async -> AutomaticWorkoutWebhookTarget?
    let clock: @Sendable () -> Date
    let deliver: Delivery

    init(
        session: URLSession = EphemeralAPISession.shared,
        appVersion: String = WebhookDestinationModel.bundleVersion,
        currentTarget: @escaping @Sendable () async -> AutomaticWorkoutWebhookTarget?,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(currentTarget: currentTarget, clock: clock) { configuration, workout, timeZoneIdentifier, authorize in
            try await WebhookSink(configuration: configuration, session: session, authorizePayload: authorize)
                .deliverWorkout(workout, timeZoneIdentifier: timeZoneIdentifier, appVersion: appVersion)
        }
    }

    init(
        currentTarget: @escaping @Sendable () async -> AutomaticWorkoutWebhookTarget?,
        clock: @escaping @Sendable () -> Date = { Date() },
        deliver: @escaping Delivery
    ) {
        self.currentTarget = currentTarget
        self.clock = clock
        self.deliver = deliver
    }

    func send(
        _ candidate: AutomaticWorkoutCandidate,
        scopeID: String,
        timeZoneIdentifier: String
    ) async -> AutomaticWorkoutSendResult {
        guard let target = await currentTarget(), target.scopeID == scopeID else {
            return .notSent(retryAfter: clock())
        }
        let currentTarget = self.currentTarget
        let identity = target.configuration.consentIdentity
        do {
            let delivery = try await deliver(target.configuration, candidate.workout, timeZoneIdentifier) {
                guard let current = await currentTarget() else { return false }
                return current.scopeID == scopeID && current.configuration.consentIdentity == identity
            }
            return .delivered(messageID: delivery.statusCode)
        } catch is HealthExportAuthorizationError {
            return .notSent(retryAfter: clock())
        } catch is EncodingError {
            return .rejected(retryAfter: nil)
        } catch let error as WebhookSinkError {
            switch error {
            case .notSent:
                return .notSent(retryAfter: clock().addingTimeInterval(Self.shortDelay))
            case .httpStatus(408), .httpStatus(429), .httpStatus(500..<600):
                return .notSent(retryAfter: clock().addingTimeInterval(Self.rejectionDelay))
            case .httpStatus, .redirectRefused:
                return .rejected(retryAfter: clock().addingTimeInterval(Self.rejectionDelay))
            case .transportFailure where error.isUnreachable:
                return .notSent(retryAfter: clock().addingTimeInterval(Self.shortDelay))
            case .transportFailure, .invalidResponse, .missingSummary, .invalidSummary:
                return .rejected(retryAfter: clock().addingTimeInterval(Self.shortDelay))
            }
        } catch {
            return .rejected(retryAfter: clock().addingTimeInterval(Self.shortDelay))
        }
    }
}
