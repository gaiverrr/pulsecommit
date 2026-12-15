import SwiftUI

struct ChangelogEntry: Identifiable, Equatable {
    let version: String
    let items: [String]

    var id: String { version }
}

struct ChangelogView: View {
    static let entries: [ChangelogEntry] = [
        ChangelogEntry(version: "1.2.0", items: [
            "Agent files for the GitHub destination: latest.json, index.json, daily.csv and a README at the export root, updated in the same commit as each day, plus one weekly digest per ISO week in weekly/ (mean, min, max and change against the week before). On for new installs, off after an update.",
            "New Shortcuts actions Get Health Data and Get Health Data ZIP return a day to your shortcut as summary.json or summary.md text, or as the ZIP file. Pulse Commit sends nothing. Allow it first in Settings → Schedule via Shortcuts.",
            "Share a day without a destination: from Home (Today, Yesterday) or a History entry, share the ZIP or summary.md through the share sheet, or copy the summary as Markdown.",
            "Webhook: optional Send finished workouts posts one JSON event per saved workout, with its own consent. Off by default."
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
