import SwiftUI

struct ShortcutsOutputConsentSheet: View {
    let scope: ShortcutsOutputConsentScope
    var notice: String? = nil
    let onAllow: () -> Void
    let onDecline: () -> Void

    private var disclosure: ShortcutsOutputDisclosure { ShortcutsOutputDisclosure(scope: scope) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("$ pulse-commit get --day")
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.dim)
                Text(disclosure.title)
                    .font(.pcTitle)
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(disclosure.notice, id: \.self) { paragraph in
                        Text(verbatim: paragraph)
                            .font(.pcBodySmall)
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("shortcutsOutput.consent.notice")

                PCCard {
                    VStack(alignment: .leading, spacing: 14) {
                        row("CATEGORIES", [disclosure.categorySummary], monospaced: true)
                        Divider().overlay(Theme.divider)
                        row("FORMATS", disclosure.formats, monospaced: true)
                        Divider().overlay(Theme.divider)
                        row("ALSO INSIDE", [disclosure.contents])
                        Divider().overlay(Theme.divider)
                        row("ASKED AGAIN", [disclosure.repeats])
                    }
                }

                Text("Disclosure version \(disclosure.version)")
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.dim)
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 4) {
                if let notice {
                    Text(notice)
                        .font(.pcCaption)
                        .foregroundStyle(Theme.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("shortcutsOutput.consent.notice.changed")
                }
                Button(disclosure.allowLabel, action: onAllow)
                    .buttonStyle(DSPrimaryButtonStyle())
                    .accessibilityIdentifier("shortcutsOutput.consent.allow")
                Button("Not now", action: onDecline)
                    .font(.pcBody)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(Theme.bg)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private func row(_ title: String, _ lines: [String], monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.pcLabel)
                .tracking(1.2)
                .foregroundStyle(Theme.muted)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(monospaced ? .pcMonoDetail : .pcBodySmall)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
