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
    static let unreachableDelay: TimeInterval = 5 * 60
    private static let unreachableCodes: Set<Int> = [
        URLError.Code.notConnectedToInternet.rawValue,
        URLError.Code.cannotFindHost.rawValue,
        URLError.Code.cannotConnectToHost.rawValue,
        URLError.Code.dnsLookupFailed.rawValue,
        URLError.Code.dataNotAllowed.rawValue,
        URLError.Code.internationalRoamingOff.rawValue,
        URLError.Code.secureConnectionFailed.rawValue,
        URLError.Code.serverCertificateHasBadDate.rawValue,
        URLError.Code.serverCertificateUntrusted.rawValue,
        URLError.Code.serverCertificateHasUnknownRoot.rawValue,
        URLError.Code.serverCertificateNotYetValid.rawValue,
        URLError.Code.clientCertificateRejected.rawValue,
        URLError.Code.clientCertificateRequired.rawValue
    ]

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
            return .rejected(retryAfter: nil)
        }
        let currentTarget = self.currentTarget
        let identity = target.configuration.consentIdentity
        do {
            let delivery = try await deliver(target.configuration, candidate.workout, timeZoneIdentifier) {
                guard let current = await currentTarget() else { return false }
                return current.scopeID == scopeID && current.configuration.consentIdentity == identity
            }
            return .delivered(messageID: delivery.statusCode)
        } catch is CancellationError {
            return .deliveryUnknown
        } catch is HealthExportAuthorizationError {
            return .rejected(retryAfter: nil)
        } catch is EncodingError {
            return .rejected(retryAfter: nil)
        } catch let error as WebhookSinkError {
            switch error {
            case .httpStatus, .redirectRefused:
                return .rejected(retryAfter: clock().addingTimeInterval(Self.rejectionDelay))
            case .transportFailure(let code) where Self.unreachableCodes.contains(code):
                return .rejected(retryAfter: clock().addingTimeInterval(Self.unreachableDelay))
            case .transportFailure, .invalidResponse, .missingSummary, .invalidSummary:
                return .deliveryUnknown
            }
        } catch {
            return .deliveryUnknown
        }
    }
}
