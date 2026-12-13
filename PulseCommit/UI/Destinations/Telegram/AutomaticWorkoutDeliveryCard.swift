import SwiftUI

enum AutomaticWorkoutCardState: Equatable {
    case off
    case on
    case blocked(String)
    case delivered(Date)
    case deliveryUnknown(UUID)

    var statusText: String {
        switch self {
        case .off: return "OFF"
        case .on: return "ON · waiting for a finished workout"
        case .blocked(let reason): return reason
        case .delivered(let date): return "Last delivered \(date.formatted(date: .abbreviated, time: .shortened))"
        case .deliveryUnknown: return "Delivery unknown — check Telegram"
        }
    }
}

extension AutomaticWorkoutCardState {
    static let exhaustedMessage = "Not delivered after \(AutomaticWorkoutDeliveryCoordinator.maximumConfirmedAttempts) attempts. This workout will not be sent"

    static func isExhausted(_ record: AutomaticWorkoutAttemptRecord) -> Bool {
        guard case .rejected = record.state else { return false }
        return record.attemptCount >= AutomaticWorkoutDeliveryCoordinator.maximumConfirmedAttempts
    }

    static func telegramRejectedStatus(for record: AutomaticWorkoutAttemptRecord) -> AutomaticWorkoutCardState {
        isExhausted(record)
            ? .blocked(exhaustedMessage)
            : .blocked("Last delivery was rejected \u{2014} Pulse Commit will retry when allowed")
    }
}

struct AutomaticWorkoutCardCopy: Equatable {
    let title: String
    let detail: String
    let footnote: String
    let unknownStatus: String
    let retryButton: String
    let retryHint: String
    let retryDialogTitle: String
    let retryDialogMessage: String
    let identifierPrefix: String

    static let telegram = AutomaticWorkoutCardCopy(
        title: "Send finished workouts automatically",
        detail: "One text-only message per saved workout. Best effort; iPhone lock, sync, background time, and network can delay it.",
        footnote: "Checks the last 72 hours after your current opt-in time. Deduplication is local to this app installation.",
        unknownStatus: AutomaticWorkoutCardState.deliveryUnknown(UUID()).statusText,
        retryButton: "Retry message",
        retryHint: "May create a duplicate if Telegram received the earlier attempt",
        retryDialogTitle: "Telegram may already have the message",
        retryDialogMessage: "The earlier result was uncertain. Retrying can create a duplicate workout message.",
        identifierPrefix: "automaticWorkout"
    )

    static let webhook = AutomaticWorkoutCardCopy(
        title: "Send finished workouts",
        detail: "One JSON request per saved workout. Best effort: iPhone lock, sync, background time and network can delay it. A workout is given up after 3 refused or unanswered attempts, or after 72 hours.",
        footnote: "Covers workouts that end after you turned this on, up to 72 hours back. Each workout keeps one idempotency key across attempts. The sent-once record lives only in this app installation.",
        unknownStatus: "Delivery unknown. Check your endpoint",
        retryButton: "Retry request",
        retryHint: "May create a duplicate if the endpoint received the earlier attempt",
        retryDialogTitle: "The endpoint may already have this workout",
        retryDialogMessage: "The app stopped while this request was in flight, so the result is uncertain. Retrying sends the same idempotency key again. An endpoint that does not deduplicate records the workout twice.",
        identifierPrefix: "webhookWorkout"
    )
}

struct AutomaticWorkoutDeliveryCard: View {
    var copy: AutomaticWorkoutCardCopy = .telegram
    let isOn: Bool
    let state: AutomaticWorkoutCardState
    let onToggle: (Bool) -> Void
    let onRetry: (UUID) -> Void
    @State private var pendingRetry: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PCSectionHeader(title: "FINISHED WORKOUTS")
            PCCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(copy.title)
                                .font(.pcBodySemibold)
                                .foregroundStyle(Theme.text)
                            Text(copy.detail)
                                .font(.pcCaption)
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 12)
                        PCToggle(accessibilityLabel: copy.title, isOn: Binding(
                            get: { isOn },
                            set: onToggle
                        ))
                        .accessibilityIdentifier("\(copy.identifierPrefix).toggle")
                    }
                    Text(statusText)
                        .font(.pcCaptionMono)
                        .foregroundStyle(statusColor)
                        .accessibilityIdentifier("\(copy.identifierPrefix).status")
                    if case .deliveryUnknown(let id) = state {
                        Button(copy.retryButton) { pendingRetry = id }
                            .buttonStyle(DSPrimaryButtonStyle())
                            .accessibilityHint(copy.retryHint)
                    }
                    Text(copy.footnote)
                        .font(.pcCaption)
                        .foregroundStyle(Theme.dim)
                }
            }
        }
        .confirmationDialog(
            copy.retryDialogTitle,
            isPresented: Binding(get: { pendingRetry != nil }, set: { if !$0 { pendingRetry = nil } }),
            titleVisibility: .visible
        ) {
            if let pendingRetry {
                Button("Retry anyway") {
                    self.pendingRetry = nil
                    onRetry(pendingRetry)
                }
            }
            Button("Cancel", role: .cancel) { pendingRetry = nil }
        } message: {
            Text(copy.retryDialogMessage)
        }
    }

    private var statusText: String {
        if case .deliveryUnknown = state { return copy.unknownStatus }
        return state.statusText
    }

    private var statusColor: Color {
        switch state {
        case .on, .delivered: return Theme.success
        case .blocked, .deliveryUnknown: return Theme.warn
        case .off: return Theme.dim
        }
    }
}
