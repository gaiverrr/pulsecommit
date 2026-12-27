import SwiftUI
import UIKit

@MainActor
struct ShortcutsOutputAccess {
    let enabledCategoryIds: @MainActor () -> Set<String>
    let isAllowed: @MainActor (ShortcutsOutputConsentScope) -> Bool
    let allow: @MainActor (ShortcutsOutputConsentScope) -> Bool
    let revoke: @MainActor () -> Void

    static func make(container: AppContainer) -> ShortcutsOutputAccess {
        ShortcutsOutputAccess(
            enabledCategoryIds: { [weak container] in container?.preferences.enabledCategoryIds ?? [] },
            isAllowed: { [weak container] in container?.consentStore.hasCurrentShortcutsOutputConsent(for: $0) ?? false },
            allow: { [weak container] scope in
                guard let container,
                      container.preferences.enabledCategoryIds == Set(scope.enabledCategoryIds) else { return false }
                container.consentStore.acceptShortcutsOutput(scope)
                return true
            },
            revoke: { [weak container] in container?.consentStore.revokeShortcutsOutput() }
        )
    }

    var currentScope: ShortcutsOutputConsentScope? {
        let categories = enabledCategoryIds()
        return categories.isEmpty ? nil : ShortcutsOutputConsentScope(enabledCategoryIds: categories)
    }

    var isCurrentlyAllowed: Bool {
        currentScope.map(isAllowed) ?? false
    }
}

struct ShortcutsHelpView: View {
    static let outputIntro = "These actions return one day to your shortcut instead of sending it. The shortcut you build decides where the data goes. Pulse Commit cannot see where it goes and cannot recall it."
    static let outputNoCategories = "Turn on at least one category in Categories first."
    static let outputFootnote = "> Both Get actions need an unlocked iPhone and stop after \(ShortcutsOutputRunner.deadlineSeconds) s if Health is slow. Nothing is returned then; History shows why."
    static let outputLimitsPrefix = "Needs an unlocked iPhone. Stops after "
    static let outputLimitsSuffix = "; nothing is returned then."
    static let outputNoCategoriesPill = "NO CATEGORIES"
    static let outputScopeChanged = "Categories changed. Review again."

    var output: ShortcutsOutputAccess? = nil
    @State private var outputAllowed = false
    @State private var pendingOutputScope: ShortcutsOutputConsentScope?
    @State private var outputScopeNotice: String?

    private var outputNeedsAction: Bool {
        guard let output else { return false }
        return !outputAllowed && output.currentScope != nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let output, outputNeedsAction {
                    outputConsentCard(output)
                }
                lockedPhoneNote
                PCSectionHeader(title: "Recipes", hint: "PERSONAL AUTOMATION")
                VStack(spacing: 14) {
                    recipeCard(
                        title: "Evening Today",
                        tag: "LIVE",
                        description: Text("Exports the current local day from ")
                            + Text("00:00").font(.pcCaptionMono)
                            + Text(" to the time the action runs."),
                        snippet: "$ 21:00 daily → Export Health Data · Today"
                    )
                    recipeCard(
                        title: "Morning Yesterday",
                        tag: "COMPLETE",
                        description: Text("Exports the completed local calendar day before the action runs."),
                        snippet: "$ 08:30 daily → Export Last Day"
                    )
                }
                PCSectionHeader(title: "App Intents", hint: "OPEN IN SHORTCUTS")
                VStack(spacing: 14) {
                    intentCard(
                        title: "Export Last Day",
                        tag: "CRON",
                        description: Text("Yesterday · enabled categories · configured destinations"),
                        snippet: "$ pulse-commit export-last-day"
                    )
                    intentCard(
                        title: "Export Health Data",
                        tag: "FLEX",
                        description: Text("Today / ")
                            + Text("1d / 7d / 30d").font(.pcCaptionMono)
                            + Text(" · enabled categories · destination picker"),
                        snippet: "$ pulse-commit export --window=today"
                    )
                    intentCard(
                        title: "Backfill Range",
                        tag: "RANGE",
                        description: Text("Date range · enabled categories · configured destinations"),
                        snippet: "$ pulse-commit backfill --from=…"
                    )
                }
                if let output {
                    PCSectionHeader(title: "Return data to a shortcut", hint: "RETURNS A VALUE")
                    VStack(spacing: 14) {
                        if !outputNeedsAction {
                            outputConsentCard(output)
                        }
                        intentCard(
                            title: "Get Health Data",
                            tag: "TEXT",
                            description: Text("Today / Yesterday / Date · ")
                                + Text("summary.json").font(.pcCaptionMono)
                                + Text(" or ")
                                + Text("summary.md").font(.pcCaptionMono)
                                + Text(" as text for the next action. Pass it to Append to Note, Get Contents of URL, or an AI app's Shortcuts action."),
                            snippet: "$ pulse-commit get --day=yesterday --output=summary.json"
                        )
                        intentCard(
                            title: "Get Health Data ZIP",
                            tag: "FILE",
                            description: Text("Today / Yesterday / Date · the ZIP a Telegram export sends with Attach ZIP on, as a file for the next action. Pass it to Save File."),
                            snippet: "$ pulse-commit get --day=yesterday --output=zip"
                        )
                    }
                }
                footer
            }
            .padding(16)
        }
        .onAppear { refreshOutputAllowed() }
        .sheet(item: $pendingOutputScope) { scope in
            ShortcutsOutputConsentSheet(
                scope: scope,
                notice: outputScopeNotice,
                onAllow: { allowOutput(scope) },
                onDecline: {
                    outputScopeNotice = nil
                    pendingOutputScope = nil
                }
            )
            .presentationDetents([.large])
        }
        .background(Theme.bg.ignoresSafeArea())
        .navigationTitle("Automate")
        .navigationBarTitleDisplayMode(.large)
    }

    private func allowOutput(_ scope: ShortcutsOutputConsentScope) {
        if output?.allow(scope) == false, let current = output?.currentScope {
            outputScopeNotice = Self.outputScopeChanged
            pendingOutputScope = current
        } else {
            outputScopeNotice = nil
            pendingOutputScope = nil
        }
        refreshOutputAllowed()
    }

    private func refreshOutputAllowed() {
        outputAllowed = output?.isCurrentlyAllowed ?? false
    }

    private func outputConsentCard(_ output: ShortcutsOutputAccess) -> some View {
        let scope = output.currentScope
        return PCCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "square.2.layers.3d")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text("Shortcuts output")
                        .font(.pcBodySemibold)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    PCPill(
                        text: scope == nil ? Self.outputNoCategoriesPill : (outputAllowed ? "CURRENT" : "REVIEW REQUIRED"),
                        monospaced: true,
                        foreground: scope == nil ? Theme.muted : (outputAllowed ? Theme.success : Theme.warn),
                        background: Theme.elevated
                    )
                }
                Text(Self.outputIntro)
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                (Text(Self.outputLimitsPrefix)
                    + Text("\(ShortcutsOutputRunner.deadlineSeconds) s").font(.pcCaptionMono)
                    + Text(Self.outputLimitsSuffix))
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if scope == nil {
                    Text(Self.outputNoCategories)
                        .font(.pcCaption)
                        .foregroundStyle(Theme.warn)
                } else if outputAllowed {
                    Button {
                        output.revoke()
                        refreshOutputAllowed()
                    } label: {
                        Text("Stop allowing")
                            .font(.pcBodySemibold)
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Theme.hairline, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shortcutsOutput.revoke")
                } else {
                    Button {
                        pendingOutputScope = scope
                    } label: {
                        Text("Review and allow")
                            .font(.pcBodySemibold)
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Theme.accent, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("shortcutsOutput.review")
                }
            }
        }
    }

    private var header: some View {
        Text("Build a Time of Day automation in Apple's Shortcuts app. Pulse Commit provides the actions; iOS runs the schedule.")
            .font(.pcCaptionMono)
            .foregroundStyle(Theme.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var lockedPhoneNote: some View {
        PCCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.warn)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Locked iPhone")
                        .font(.pcBodySemibold)
                        .foregroundStyle(Theme.text)
                    Text("When iPhone is locked, automation may not run or finish. Unlock, open Pulse Commit, and retry.")
                        .font(.pcCaption)
                        .foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func recipeCard(
        title: String,
        tag: String,
        description: Text,
        snippet: String
    ) -> some View {
        PCCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "clock")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text(title)
                        .font(.pcBodySemibold)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    PCPill(text: tag, foreground: Theme.muted, background: Theme.elevated)
                }
                description
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
                PCCodeBlock(content: snippet, padding: 10, cornerRadius: 8)
            }
        }
    }

    private func intentCard(
        title: String,
        tag: String,
        description: Text,
        snippet: String
    ) -> some View {
        PCCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.accent)
                    Text(title)
                        .font(.pcBodySemibold)
                        .foregroundStyle(Theme.text)
                    Spacer()
                    PCPill(text: tag, foreground: Theme.muted, background: Theme.elevated)
                }
                description
                    .font(.pcCaption)
                    .foregroundStyle(Theme.muted)
                PCCodeBlock(content: snippet, padding: 10, cornerRadius: 8)
                Button {
                    if let url = URL(string: "shortcuts://"), UIApplication.shared.canOpenURL(url) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                        Text("Open Shortcuts")
                            .font(.pcBodySemibold)
                    }
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("> Today is still in progress.")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.faint)
            Text("> Generated/Latest sample are timestamps, not proof Apple Watch sync is complete.")
                .font(.pcCaptionMono)
                .foregroundStyle(Theme.faint)
            if output != nil {
                Text(Self.outputFootnote)
                    .font(.pcCaptionMono)
                    .foregroundStyle(Theme.faint)
            }
        }
        .padding(.top, 4)
    }
}
