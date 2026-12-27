import SwiftUI

struct ChangelogEntry: Identifiable, Equatable {
    let version: String
    let items: [String]

    var id: String { version }
}

struct ChangelogView: View {
    static let entries: [ChangelogEntry] = [
        ChangelogEntry(version: "1.3.0", items: [
            "Home shows when yesterday did not reach a destination, or when delivery is not confirmed. You can send that day to that destination only. If it may already have arrived, the app asks first.",
            "If one destination fails, the others still get the day.",
            "Webhook: the test request now tells you when the URL path looks wrong. With the Pulse Commit relay it also shows whether anyone is subscribed to days and workouts.",
            "Telegram: Attach ZIP can be turned off to send the summary text only.",
            "Webhook: daily exports and finished workouts are now separate, so you can turn on either one.",
            "If you use a webhook for daily exports, approve it again in Destinations, Webhook, Export consent: the consent now names the wrist temperature source and describes the file list. Until then no daily data goes to the webhook."
        ]),
        ChangelogEntry(version: "1.2.0", items: [
            "New GitHub option, Agent files. Each export also writes latest.json, index.json, daily.csv and README.md to the repo root, plus a weekly summary in weekly/. Turn it on in Destinations → GitHub. On for new installs, off after an update.",
            "Two new Shortcuts actions, Get Health Data and Get Health Data ZIP, hand one day of data to the next action in your shortcut. The first time, allow it in Settings → Schedule via Shortcuts.",
            "Share a day without a destination. On Home (Today or Yesterday) or in a History entry, share the ZIP or summary.md, or copy the summary as Markdown.",
            "Webhook: new Send finished workouts option in Destinations → Webhook posts one JSON event per saved workout. Needs separate consent and Workouts on. Off by default.",
            "If you use a webhook, approve it again in Destinations, Webhook, Export consent, because daily data now includes the names of source apps and devices. Until then nothing goes to the webhook. A shortcut set to All configured destinations still exports to the others and then shows an error. Other exports that include the webhook stop.",
            "Fixed: Last 7 days and Last 30 days exports could fail when Health history is limited. They now leave out up to two of the oldest days when those are not fully covered, and History shows how many days were exported.",
            "Fixed: a finished-workout message could arrive without heart rate, or with an average from only part of the workout. The app now waits for Apple Watch readings, up to 10 minutes after the workout, and sends the message the next time iOS lets it run."
        ]),
        ChangelogEntry(version: "1.1.0", items: [
            "Every workout type is exported by name. Basketball no longer shows as other.",
            "New categories: Resting Energy, Time in Daylight, Sleeping Heart Rate, Body Fat & Lean Mass. On for new installs, off after an update.",
            "Active and resting energy per source app or device, next to the daily total.",
            "28-day baselines for resting heart rate, HRV and weight; time of the weight measurement; VO2 max adds the latest measurement from the previous 28 days on days without a new one.",
            "Workouts add the source app or device, elapsed time, moving time when the workout has pauses, heart rate from readings during the workout when the workout has none, effort (iOS 18 and later) and 1-minute heart rate recovery.",
            "Turning a new category on asks again before the next export to each destination. Changing categories other than Workouts keeps finished-workout messages on.",
            "A Home card offers to review Health access when Workouts can read more data."
        ]),
        ChangelogEntry(version: "1.0.2", items: [
            "New Webhook destination: each exported day is sent as one JSON POST to an HTTPS URL you own, with an optional token.",
            "Shortcuts exports can target \"Webhook only\" or \"All configured destinations\".",
            "The Home export button no longer shifts while an export runs.",
            "A failed export's reason opens its History entry.",
            "Destinations you have not configured show OFF."
        ]),
        ChangelogEntry(version: "1.0.1", items: [
            "Settings → About links open the website, source code, email and changelog.",
            "Workout reports list one split series. Apple Watch records kilometer and mile splits in parallel; Telegram now shows the main series, labeled km or mile splits. All splits stay in the JSON.",
            "After a few successful exports, the app may ask for an App Store rating. iOS limits how often this appears."
        ]),
        ChangelogEntry(version: "1.0", items: [
            "First release. Export Apple Health to your own GitHub repository (summary.json, summary.md, samples, workouts, GPX routes) or Telegram chat (summary plus ZIP).",
            "Today, Yesterday, 7-day and 30-day exports from Home; Export Last Day, Export Health Data and Backfill Range in Shortcuts.",
            "Optional text-only Telegram message for each finished workout.",
            "Free: no export limit, in-app purchase or subscription."
        ])
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("$ git log --oneline --tags")
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ForEach(Self.entries) { entry in
                    PCCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("v\(entry.version)")
                                .font(.pcMonoDetail)
                                .foregroundStyle(Theme.accent)
                            ForEach(entry.items, id: \.self) { item in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("›")
                                        .font(.pcCaptionMono)
                                        .foregroundStyle(Theme.dim)
                                    Text(item)
                                        .font(.pcBodySmall)
                                        .foregroundStyle(Theme.text)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Link(destination: AboutLinks.commitHistory) {
                    Text("Full history on GitHub")
                        .font(.pcBodySmall)
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(16)
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Changelog")
        .navigationBarTitleDisplayMode(.large)
    }
}

enum AboutLinks {
    static let website = URL(string: "https://pulsecommit.app")!
    static let source = URL(string: "https://github.com/gaiverrr/pulsecommit")!
    static let commitHistory = URL(string: "https://github.com/gaiverrr/pulsecommit/commits/main")!
    static let contact = URL(string: "mailto:hi@pulsecommit.app")!
}
