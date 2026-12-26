import StoreKit
import SwiftUI
import UIKit

struct HomeContainerView: View {
    @EnvironmentObject var container: AppContainer
    @Environment(\.requestReview) private var requestReview
    @Environment(\.scenePhase) private var scenePhase
    @Binding var selectedTab: RootTabView.Tab
    @Binding var destinationsPath: [RootTabView.DestinationsRoute]
    @AppStorage("onboarding_completed") private var onboardingCompleted: Bool = false
    @State private var viewModel: HomeViewModel?
    @State private var livePreview: HomeLivePreviewModel?
    @State private var dayGapModel: DayGapModel?
    @State private var githubConfigured: Bool = false
    @State private var telegramConfigured: Bool = false
    @State private var webhookConfigured: Bool = false
    @State private var healthPermissionNoticeDismissed: Bool = false
    @State private var recentCommits: [HomeView.RecentCommitRow] = []
    @State private var recentCommitsBranchHint: String?
    @State private var latestEntry: HistoryEntrySnapshot?
    @State private var purgedShareLeftovers = false

    var body: some View {
        Group {
            if let viewModel {
                HomeView(
                    viewModel: viewModel,
                    livePreview: livePreview,
                    deviceName: UIDevice.current.name,
                    appVersion: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0",
                    timezoneAbbreviation: TimeZone.current.abbreviation() ?? "UTC",
                    recentCommits: recentCommits,
                    recentCommitsBranchHint: recentCommitsBranchHint,
                    healthPermissionRequestCompleted: onboardingCompleted,
                    healthPermissionNoticeDismissed: healthPermissionNoticeDismissed,
                    githubConfigured: githubConfigured,
                    telegramConfigured: telegramConfigured,
                    webhookConfigured: webhookConfigured,
                    onGrantHealth: {
                        Task { @MainActor in
                            do {
                                try await container.healthStore.requestAuthorization(
                                    toShare: nil,
                                    read: HealthAuthorizationView.readTypes()
                                )
                                onboardingCompleted = true
                                refreshState()
                            } catch {
                                // Health data unavailable or request failed —
                                // leave the empty state so the user can retry.
                            }
                        }
                    },
                    onOpenHealthSettings: {
                        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                        UIApplication.shared.open(url)
                    },
                    onDismissHealthPermissionNotice: {
                        healthPermissionNoticeDismissed = true
                        container.preferences.healthPermissionNoticeDismissed = true
                    },
                    onReviewHealthAccess: {
                        Task { @MainActor in
                            await viewModel.reviewHealthAccess()
                        }
                    },
                    onConnectGitHub: {
                        destinationsPath = [.github]
                        selectedTab = .destinations
                    },
                    onConnectTelegram: {
                        destinationsPath = [.telegram]
                        selectedTab = .destinations
                    },
                    onReconnectGitHub: {
                        destinationsPath = [.github]
                        selectedTab = .destinations
                    },
                    onOpenEntry: { id in
                        latestEntry = try? container.history.entry(id: id)
                    },
                    onSelectPeriod: { period in
                        viewModel.currentPeriod = period
                        container.preferences.selectedPeriod = period.storageKey
                    },
                    shareDay: container.shareDay,
                    dayGaps: dayGapModel?.gaps ?? [],
                    failedDayGap: dayGapModel?.failedKey,
                    notSentDayGap: dayGapModel?.notSentKey,
                    onSendDayGap: { gap in
                        Task { await dayGapModel?.send(gap) }
                    },
                    onDismissDayGap: { gap in
                        Task { await dayGapModel?.dismiss(gap) }
                    },
                    onDismissNotSentDayGap: { dayGapModel?.dismissNotSent() }
                )
                .alert(
                    DayGapCard.confirmationTitle,
                    isPresented: Binding(
                        get: { dayGapModel?.awaitingConfirmation != nil },
                        set: { if !$0 { dayGapModel?.awaitingConfirmation = nil } }
                    ),
                    presenting: dayGapModel?.awaitingConfirmation
                ) { gap in
                    Button(DayGapCard.confirmationButton) {
                        Task { await dayGapModel?.sendAgain(gap) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: { gap in
                    Text(DayGapCard.confirmationMessage(
                        for: gap,
                        attachesZIP: container.preferences.telegramAttachesZIP
                    ))
                }
                .sheet(item: Binding(
                    get: { viewModel.pendingConsentScope },
                    set: { scope in
                        if scope == nil, viewModel.pendingConsentScope != nil {
                            viewModel.declinePendingConsent()
                        }
                    }
                )) { scope in
                    HealthExportConsentSheet(
                        scope: scope,
                        onAllow: { Task { await viewModel.allowPendingConsent() } },
                        onDecline: { viewModel.declinePendingConsent() }
                    )
                    .presentationDetents([.large])
                }
                .sheet(item: $latestEntry) { entry in
                    NavigationStack {
                        HistoryDetailView(entry: entry, shareDay: container.shareDay)
                            .navigationTitle("Run details")
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { latestEntry = nil }
                                }
                            }
                    }
                }
                .onChange(of: viewModel.phase) { _, newPhase in
                    refreshState()
                    if case .done = newPhase, container.preferences.recordSuccessfulManualExport() {
                        requestReview()
                    }
                }
            } else {
                Theme.bg.ignoresSafeArea()
            }
        }
        .onAppear {
            if viewModel == nil {
                viewModel = HomeViewModel(container: container)
            }
            if dayGapModel == nil, let viewModel {
                dayGapModel = DayGapModel(container: container, viewModel: viewModel)
            }
            if !purgedShareLeftovers {
                purgedShareLeftovers = true
                if !container.shareDay.isBusy { ShareTemporaryFiles().purge() }
            }
            if livePreview == nil {
                livePreview = HomeLivePreviewModel(registry: container.registry)
            }
            refreshState()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { @MainActor in await dayGapModel?.refresh() }
        }
    }

    private func refreshState() {
        Task { @MainActor in
            await refreshConfigured()
            await dayGapModel?.refresh()
        }
        healthPermissionNoticeDismissed = container.preferences.healthPermissionNoticeDismissed
        recentCommits = loadRecentCommits()
        recentCommitsBranchHint = buildBranchHint()
        viewModel?.refreshSessionExpired()
        if let viewModel {
            let completed = onboardingCompleted
            Task { @MainActor in
                await viewModel.refreshHealthReadAccess(onboardingCompleted: completed)
            }
        }
        // Pull persisted period in case it was changed externally (e.g. from
        // an App Intent in a future build). On first launch this also seeds
        // the view-model from prefs.
        if let viewModel {
            let persisted = HomeViewModel.Period(storageKey: container.preferences.selectedPeriod)
            if viewModel.currentPeriod != persisted {
                viewModel.currentPeriod = persisted
            }
        }
    }

    private func refreshConfigured() async {
        // Single source of truth shared with the orchestrator factory and
        // Shortcuts (`IntentRunner`): a destination counts as configured only
        // when its export toggle is on AND its credentials are present.
        let ids = await IntentRunner.configuredSinkIds(container)
        githubConfigured = ids.contains("github")
        telegramConfigured = ids.contains("telegram")
        webhookConfigured = ids.contains(WebhookDestinationSink.sinkID)
    }

    private func loadRecentCommits() -> [HomeView.RecentCommitRow] {
        let entries = (try? container.history.recentExportEntries(limit: 4)) ?? []
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .short
        return entries.map { entry in
            let shortSha = entry.githubCommitSha.map { String($0.prefix(7)) }
            let dateLabel = dateFormatter.string(from: entry.startedAt)
            let timeAgo = relative.localizedString(for: entry.startedAt, relativeTo: Date())
            return HomeView.RecentCommitRow(
                id: entry.id,
                shortSha: shortSha,
                dateLabel: dateLabel,
                timeAgo: timeAgo,
                summary: Self.recentCommitSummary(for: entry),
                ok: entry.status == .success
            )
        }
    }

    static func recentCommitSummary(for entry: HistoryEntrySnapshot) -> String {
        guard entry.status == .success else {
            return String((entry.displayErrorMessage ?? "failed").prefix(60))
        }
        return entry.exportedDaysSummary
    }

    private func buildBranchHint() -> String? {
        let prefs = container.preferences
        let branch = (prefs.githubBranch ?? "").trimmingCharacters(in: .whitespaces)
        let owner = (prefs.githubOwner ?? "").trimmingCharacters(in: .whitespaces)
        let repo = (prefs.githubRepo ?? "").trimmingCharacters(in: .whitespaces)
        guard !branch.isEmpty, !owner.isEmpty, !repo.isEmpty else { return nil }
        return "\(branch) · \(owner)/\(repo)"
    }
}
