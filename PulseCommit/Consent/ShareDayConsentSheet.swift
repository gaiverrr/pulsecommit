import SwiftUI

struct ShareDayConsentSheet: View {
    let scope: ShareDayConsentScope
    let onAllow: () -> Void
    let onDecline: () -> Void

    private var disclosure: ShareDayDisclosure { ShareDayDisclosure(scope: scope) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("$ pulse share --day")
                        .font(.pcCaptionMono)
                        .foregroundStyle(Theme.dim)
                    Text(disclosure.title)
                        .font(.pcTitle)
                        .foregroundStyle(Theme.text)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(disclosure.notice, id: \.self) { paragraph in
                            Text(verbatim: paragraph)
                                .font(.pcBodySmall)
                                .foregroundStyle(Theme.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityIdentifier("shareDay.consent.notice")

                    PCCard {
                        VStack(alignment: .leading, spacing: 14) {
                            row("CATEGORIES", disclosure.categorySummary, monospaced: true)
                            Divider().background(Theme.divider)
                            row("FORMATS", disclosure.formats)
                            Divider().background(Theme.divider)
                            row("ASKED AGAIN", disclosure.repeats)
                        }
                    }

                    Text("Disclosure version \(disclosure.version)")
                        .font(.pcCaptionMono)
                        .foregroundStyle(Theme.dim)

                    Button("Continue", action: onAllow)
                        .buttonStyle(DSPrimaryButtonStyle())
                        .accessibilityIdentifier("shareDay.consent.allow")
                    Button("Not now", action: onDecline)
                        .font(.pcBody)
                        .foregroundStyle(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .buttonStyle(.plain)
                }
                .padding(20)
            }
            .background(Theme.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func row(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.pcLabel)
                .tracking(1.2)
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(monospaced ? .pcMonoDetail : .pcBodySmall)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
