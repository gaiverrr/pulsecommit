import SwiftUI

struct PrivacyView: View {
    static let policyURLString = "https://pulsecommit.app/privacy"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                PCCard {
                    VStack(alignment: .leading, spacing: 14) {
                        privacyParagraph(
                            title: "We collect nothing.",
                            body: "Pulse Commit has no server of its own, no analytics, no telemetry. It connects only to api.github.com, github.com (sign-in), api.telegram.org, and the HTTPS webhook URL you enter. We do not see your Health data, your tokens, or even know that you installed the app."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Where your data goes.",
                            body: "Before the first export to each exact GitHub repo, Telegram chat/topic or webhook URL, Pulse Commit shows the selected Health categories, formats, possible readers, and remote retention. You must allow each destination separately. Telegram gets the summary and, while Attach ZIP is on, a ZIP of the files; sending a ZIP needs consent again after you turn that setting back on. GitHub data may be visible to collaborators, organization readers, or anyone if the repo is public. Telegram data may be available to chat members and bot operators; an AI service may process it only when you chose an AI-backed bot or chat. With Daily export on, the owner of your webhook URL receives the summary, which names your source apps and devices, and the file list, can keep them, and may pass them to an AI service. Pulse Commit has no AI integration."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Share a day hands data to the app you pick.",
                            body: "Share a day passes a ZIP or summary.md to the iOS share sheet. The app or person you pick receives the selected Health categories; Pulse Commit cannot recall them. Copy as Markdown puts the summary on this iPhone's clipboard for 10 minutes. A one-time notice appears first, and again after you turn a category on or off or use Reset all data. The temporary file is deleted when the sheet closes or at the next launch."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Shortcuts output returns data to your shortcut.",
                            body: "Get Health Data and Get Health Data ZIP return one day to the shortcut that runs them: summary.json or summary.md as text, or the ZIP. Pulse Commit sends nothing itself. The shortcut decides where the data goes; Pulse Commit cannot see or recall it. You allow this in Settings → Schedule via Shortcuts, and again after you turn a category on or off or use Reset all data. Stop allowing removes it. Each run adds a History entry without the data."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Automatic workouts are a separate opt-in.",
                            body: "When enabled, Pulse Commit checks up to the last 72 hours after your opt-in and sends one text-only Telegram message per saved workout to the exact chat/topic you approved. The message has no routes, GPS, raw heart-rate samples, custom zones, daily totals, ZIP or JSON. A second, separate opt-in on the Webhook screen works with or without Daily export and sends the same fields and text as one JSON request per saved workout to the webhook URL you approved, with no source, effort, recovery, routes, GPS or raw samples. Local delivery metadata stops a delivered workout from being sent again. On Telegram an uncertain result requires a warned manual retry. A webhook request with an uncertain result is sent again with the same idempotency key, so the endpoint can receive a workout more than once."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "A delivery record stays on device.",
                            body: "For each day and destination, Pulse Commit keeps on this iPhone whether delivery was confirmed, so Home can offer to send a missed day. The record holds a hash of the destination address and no Health data. Records older than 60 days are removed the next time the app reads or writes the record. The record file is excluded from backup. If it cannot be saved, the day and the address hash are kept in the app's settings until it can. Reset all data removes the record."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Tokens stay on device.",
                            body: "GitHub OAuth tokens, Telegram bot tokens and webhook tokens live in the iOS Keychain. They are never logged and never sent to us. Each token goes only to its own service: GitHub, Telegram or your webhook URL. The Copy button on the Webhook screen puts the webhook token on this iPhone's clipboard for 2 minutes, only when you tap it."
                        )
                        Divider().background(Theme.divider)
                        privacyParagraph(
                            title: "Reset is in your hands.",
                            body: "Changing a destination or turning a category on or off requires consent again for each destination. Turning other categories on or off keeps finished-workout messages on; changing the Telegram chat, topic or bot token, or turning Workouts off, stops them. Finished-workout requests to a webhook stop when you turn them off, change or remove the webhook URL, or turn Workouts off. Turning off Daily export on the Webhook screen does not stop them; the Webhook switch in Destinations turns off both. Disabling a destination or Settings → Reset all data clears its local consent along with local state. It does not delete commits in GitHub or messages in Telegram or data at your webhook; remove those copies with the destination and, for bots and webhooks, its operator."
                        )
                    }
                }
                Text("> 0 servers · 0 trackers · 0 cookies")
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.faint)
                    .padding(.top, 4)
                Link(destination: URL(string: PrivacyView.policyURLString)!) {
                    Text("Read the full Privacy Policy")
                        .font(.pcBodySemibold)
                        .foregroundStyle(Theme.accent)
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.large)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("$ cat PRIVACY.md")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func privacyParagraph(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.pcBodySemibold)
                .foregroundStyle(Theme.text)
            Text(body)
                .font(.pcCaption)
                .foregroundStyle(Theme.muted)
        }
    }
}
