import SwiftUI

struct AutomaticWorkoutWebhookConsentSheet: View {
    let scope: AutomaticWorkoutWebhookConsentScope
    let onAllow: () -> Void
    let onDecline: () -> Void

    var body: some View {
        let disclosure = AutomaticWorkoutWebhookDisclosure(scope: scope)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(disclosure.title)
                        .font(.pcLargeTitle)
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    disclosureRow("TARGET", disclosure.target, mono: true)
                    disclosureRow("FIELDS", disclosure.fields)
                    disclosureRow("WHO MAY READ IT", disclosure.readers)
                    disclosureRow("RETENTION", disclosure.retention)
                    disclosureRow("TIMING", disclosure.timing)
                    disclosureRow("STOPPING", disclosure.revocation)
                    Text(disclosure.separation)
                        .font(.pcCaption)
                        .foregroundStyle(Theme.warn)
                    Button("Allow finished workout requests", action: onAllow)
                        .buttonStyle(DSPrimaryButtonStyle())
                        .accessibilityIdentifier("webhookWorkout.consent.allow")
                    Button(action: onDecline) {
                        Text("Not now")
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .foregroundStyle(Theme.muted)
                }
                .padding(20)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Workout requests")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func disclosureRow(_ title: String, _ body: String, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.pcLabel).tracking(1.2).foregroundStyle(Theme.dim)
            Text(body).font(mono ? .pcMonoDetail : .pcBody).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
