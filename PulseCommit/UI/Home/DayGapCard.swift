import SwiftUI

struct DayGapCard: View {
    let gaps: [DayLedgerGap]
    var failedKey: DayLedgerKey?
    var notSentKey: DayLedgerKey?
    var yesterday = DayLedgerCalendar.dayKey(daysBefore: 1, now: Date(), timezone: .current)
    var sendDisabled = false
    var onSend: (DayLedgerGap) -> Void = { _ in }
    var onDismiss: (DayLedgerGap) -> Void = { _ in }
    var onDismissNotSent: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static let confirmationTitle = "Send this day again?"
    static let confirmationButton = "Send again"

    static func destinationName(_ sinkID: String) -> String {
        switch sinkID {
        case HealthExportDestinationKind.github.rawValue: return "GitHub"
        case HealthExportDestinationKind.telegram.rawValue: return "Telegram"
        case HealthExportDestinationKind.webhook.rawValue: return "Webhook"
        default: return sinkID
        }
    }

    static let sendFailedNote = "This try failed. History has the reason."

    static let notSentReason = "Its status or address changed, or another export is running."

    static func notSentTitle(for key: DayLedgerKey) -> String {
        "\(key.day) · \(destinationName(key.address.sinkID)) · not sent"
    }

    static func title(for gap: DayLedgerGap, yesterday: String) -> String {
        "\(gap.key.day == yesterday ? "Yesterday" : gap.key.day) · \(destinationName(gap.key.address.sinkID)) · not confirmed"
    }

    static func detail(for gap: DayLedgerGap) -> String {
        switch gap.reason {
        case .notRecorded: return "\(gap.key.day) · no delivery recorded"
        case .failed: return "\(gap.key.day) · last export failed"
        case .unknown: return "\(gap.key.day) · may have arrived"
        }
    }

    static func confirmationMessage(for gap: DayLedgerGap, attachesZIP: Bool) -> String {
        let day = gap.key.day
        switch gap.key.address.sinkID {
        case HealthExportDestinationKind.telegram.rawValue:
            return "\(day) may already be in the chat. Sending again adds a new summary message\(attachesZIP ? " and ZIP" : ""), so Telegram may show the day twice."
        case HealthExportDestinationKind.github.rawValue:
            return "\(day) may already be in the repository. Sending again adds one more commit and replaces files with the same names in the day folder."
        default:
            return "The endpoint may already have \(day). Sending again posts the whole day with a new idempotency key, so the endpoint may store it twice."
        }
    }

    var body: some View {
        if !gaps.isEmpty || notSentKey != nil {
            PCCard {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(gaps) { gap in
                        if gap.id != gaps.first?.id { Divider().overlay(Theme.divider) }
                        row(gap)
                    }
                    if let notSentKey {
                        if !gaps.isEmpty { Divider().overlay(Theme.divider) }
                        notSentRow(notSentKey)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func notSentRow(_ key: DayLedgerKey) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.notSentTitle(for: key))
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.warn)
                Text(Self.notSentReason)
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            dismissIcon(label: "Dismiss message for \(key.day)", action: onDismissNotSent)
        }
    }

    private func row(_ gap: DayLedgerGap) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.title(for: gap, yesterday: yesterday))
                    .font(.pcBody)
                    .foregroundStyle(Theme.text)
                Text(Self.detail(for: gap))
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.muted)
                if gap.key == failedKey {
                    Text(Self.sendFailedNote)
                        .font(.pcCaption)
                        .foregroundStyle(Theme.warn)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: 4) {
                sendButton(gap)
                dismissButton(gap)
            }
        }
    }

    private func sendButton(_ gap: DayLedgerGap) -> some View {
        Button { onSend(gap) } label: {
            Text("Send")
                .font(.pcCaptionMono)
                .foregroundStyle(sendDisabled ? Theme.dim : Theme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .overlay(Capsule().stroke(sendDisabled ? Theme.dim : Theme.accent, lineWidth: 1))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sendDisabled)
        .accessibilityLabel("Send \(gap.key.day) to \(Self.destinationName(gap.key.address.sinkID))")
    }

    private func dismissButton(_ gap: DayLedgerGap) -> some View {
        dismissIcon(label: "Dismiss \(gap.key.day) for \(Self.destinationName(gap.key.address.sinkID))") {
            onDismiss(gap)
        }
    }

    private func dismissIcon(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
