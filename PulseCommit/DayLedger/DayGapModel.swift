import Foundation
import Observation

@MainActor
@Observable
final class DayGapModel {
    private(set) var gaps: [DayLedgerGap] = []
    private(set) var failedKey: DayLedgerKey?
    var awaitingConfirmation: DayLedgerGap?

    private var revision: UInt64 = 0
    private let load: @MainActor (DayLedgerKey?) async -> [DayLedgerGap]
    private let send: @MainActor (DayGapSend) async -> Void
    private let dismissDay: @MainActor (DayLedgerKey) async -> Void

    init(
        load: @escaping @MainActor (DayLedgerKey?) async -> [DayLedgerGap],
        send: @escaping @MainActor (DayGapSend) async -> Void,
        dismiss: @escaping @MainActor (DayLedgerKey) async -> Void
    ) {
        self.load = load
        self.send = send
        self.dismissDay = dismiss
    }

    convenience init(container: AppContainer, viewModel: HomeViewModel) {
        self.init(
            load: { await container.dayGaps(retaining: $0) },
            send: { await viewModel.sendGap($0) },
            dismiss: { await container.dayLedger.dismiss($0) }
        )
        viewModel.gapSendFinished = { [weak self] key, end in
            await self?.finished(key, end)
        }
    }

    func refresh() async {
        revision &+= 1
        let current = revision
        let loaded = await load(failedKey)
        guard current == revision else { return }
        gaps = loaded
        if let failedKey, !loaded.contains(where: { $0.key == failedKey }) { self.failedKey = nil }
    }

    func send(_ gap: DayLedgerGap) async {
        if gap.reason == .unknown {
            awaitingConfirmation = gap
        } else {
            await send(DayGapSend(key: gap.key, acknowledgedUnknown: false))
        }
    }

    func sendAgain(_ gap: DayLedgerGap) async {
        awaitingConfirmation = nil
        await send(DayGapSend(key: gap.key, acknowledgedUnknown: true))
    }

    func dismiss(_ gap: DayLedgerGap) async {
        if failedKey == gap.key { failedKey = nil }
        await dismissDay(gap.key)
        await refresh()
    }

    func finished(_ key: DayLedgerKey, _ end: DayGapSendEnd) async {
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
