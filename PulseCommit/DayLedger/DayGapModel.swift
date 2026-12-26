import Foundation
import Observation

@MainActor
@Observable
final class DayGapModel {
    private(set) var gaps: [DayLedgerGap] = []
    private(set) var failedKey: DayLedgerKey?
    var awaitingConfirmation: DayLedgerGap?

    private var revision: UInt64 = 0
    private var generation: UInt64 = 0
    private let currentGeneration: @MainActor () async -> UInt64
    private let load: @MainActor (DayLedgerKey?) async -> [DayLedgerGap]
    private let send: @MainActor (DayGapSend) async -> Void
    private let dismissDay: @MainActor (DayLedgerKey) async -> Void

    init(
        generation: @escaping @MainActor () async -> UInt64,
        load: @escaping @MainActor (DayLedgerKey?) async -> [DayLedgerGap],
        send: @escaping @MainActor (DayGapSend) async -> Void,
        dismiss: @escaping @MainActor (DayLedgerKey) async -> Void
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
        var loaded: [DayLedgerGap] = []
        var latest = await currentGeneration()
        while true {
            guard current == revision else { return }
            if latest != generation {
                generation = latest
                failedKey = nil
                awaitingConfirmation = nil
            }
            loaded = await load(failedKey)
            latest = await currentGeneration()
            if latest == generation { break }
        }
        guard current == revision else { return }
        gaps = loaded
        if let failedKey, !loaded.contains(where: { $0.key == failedKey }) { self.failedKey = nil }
    }

    func send(_ gap: DayLedgerGap) async {
        if gap.reason == .unknown {
            awaitingConfirmation = gap
        } else {
            await start(gap, acknowledgedUnknown: false)
        }
    }

    func sendAgain(_ gap: DayLedgerGap) async {
        awaitingConfirmation = nil
        await start(gap, acknowledgedUnknown: true)
    }

    private func start(_ gap: DayLedgerGap, acknowledgedUnknown: Bool) async {
        guard gaps.contains(where: { $0.key == gap.key }) else {
            await refresh()
            return
        }
        await send(DayGapSend(key: gap.key, acknowledgedUnknown: acknowledgedUnknown, generation: generation))
    }

    func dismiss(_ gap: DayLedgerGap) async {
        if failedKey == gap.key { failedKey = nil }
        await dismissDay(gap.key)
        await refresh()
    }

    func finished(_ gap: DayGapSend, _ end: DayGapSendEnd) async {
        let key = gap.key
        guard gap.generation == generation else {
            await refresh()
            return
        }
        switch end {
        case .failed:
            failedKey = key
        case .aborted(.needsAcknowledgement):
            awaitingConfirmation = DayLedgerGap(key: key, reason: .unknown)
        case .delivered, .aborted(.superseded):
            if failedKey == key { failedKey = nil }
        case .declined:
            break
        }
        await refresh()
    }
}
