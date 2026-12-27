import Foundation
import Observation

@MainActor
@Observable
final class DayGapModel {
    private(set) var gaps: [DayLedgerGap] = []
    private(set) var notSentKey: DayLedgerKey?
    private var failed: DayLedgerGap?
    var awaitingConfirmation: DayLedgerGap?
    var failedKey: DayLedgerKey? { failed?.key }

    private var revision: UInt64 = 0
    private var generation: UInt64 = 0
    private let currentGeneration: @MainActor () async -> UInt64
    private let load: @MainActor (DayLedgerGap?) async -> [DayLedgerGap]
    private let send: @MainActor (DayGapSend) async -> Void
    private let dismissDay: @MainActor (DayLedgerGap) async -> Void

    init(
        generation: @escaping @MainActor () async -> UInt64,
        load: @escaping @MainActor (DayLedgerGap?) async -> [DayLedgerGap],
        send: @escaping @MainActor (DayGapSend) async -> Void,
        dismiss: @escaping @MainActor (DayLedgerGap) async -> Void
    ) {
        self.currentGeneration = generation
        self.load = load
        self.send = send
        self.dismissDay = dismiss
    }

    convenience init(container: AppContainer, viewModel: HomeViewModel) {
        self.init(
            generation: { await container.dayLedger.generation },
            load: { await container.dayGaps(retaining: $0) },
            send: { await viewModel.sendGap($0) },
            dismiss: { await container.dayLedger.dismiss($0) }
        )
        viewModel.gapSendFinished = { [weak self] gap, end in
            await self?.finished(gap, end)
        }
        viewModel.consentRestored = { [weak self] in
            await self?.refresh()
        }
    }

    func refresh() async {
        revision &+= 1
        let current = revision
        var latest = await currentGeneration()
        var loaded: [DayLedgerGap] = []
        repeat {
            guard current == revision else { return }
            forgetRows(before: latest)
            loaded = await load(failed)
            latest = await currentGeneration()
        } while latest != generation
        guard current == revision else { return }
        gaps = loaded
        if let failed, !loaded.contains(where: { $0.key == failed.key }) { self.failed = nil }
    }

    func send(_ gap: DayLedgerGap) async {
        notSentKey = nil
        if gap.reason == .unknown {
            awaitingConfirmation = gap
        } else {
            await send(DayGapSend(key: gap.key, acknowledgedUnknown: false, generation: gap.generation))
        }
    }

    func sendAgain(_ gap: DayLedgerGap) async {
        awaitingConfirmation = nil
        notSentKey = nil
        await send(DayGapSend(key: gap.key, acknowledgedUnknown: true, generation: gap.generation))
    }

    func dismiss(_ gap: DayLedgerGap) async {
        if failed?.key == gap.key { failed = nil }
        await dismissDay(gap)
        await refresh()
    }

    func dismissNotSent() {
        notSentKey = nil
    }

    func finished(_ gap: DayGapSend, _ end: DayGapSendEnd) async {
        switch end {
        case .failed:
            failed = DayLedgerGap(key: gap.key, reason: .failed, generation: gap.generation)
        case .aborted(.needsAcknowledgement):
            awaitingConfirmation = DayLedgerGap(key: gap.key, reason: .unknown, generation: gap.generation)
        case .delivered:
            if failed?.key == gap.key { failed = nil }
        case .aborted(.superseded), .declined:
            break
        }
        await refresh()
        if end == .aborted(.superseded) { notSentKey = gap.key }
    }

    private func forgetRows(before latest: UInt64) {
        if generation != latest {
            generation = latest
            notSentKey = nil
        }
        gaps.removeAll { $0.generation != latest }
        if failed?.generation != latest { failed = nil }
        if awaitingConfirmation?.generation != latest { awaitingConfirmation = nil }
    }
}
