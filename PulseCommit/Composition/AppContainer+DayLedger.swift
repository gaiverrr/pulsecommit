import Foundation

extension AppContainer {
    func currentDayLedgerAddresses() async -> [DayLedgerAddress] {
        guard !preferences.enabledCategoryIds.isEmpty else { return [] }
        var addresses: [DayLedgerAddress] = []
        for kind in [HealthExportDestinationKind.github, .telegram] {
            if let scope = await currentConsentScope(for: kind) {
                addresses.append(DayLedgerAddress(sinkID: kind.rawValue, destination: scope.destination))
            }
        }
        if let webhook = await configuredWebhookTarget() {
            addresses.append(DayLedgerAddress(
                sinkID: WebhookDestinationSink.sinkID,
                destination: webhook.requirement.destination
            ))
        }
        return addresses
    }

    func dayGaps(
        retaining retained: DayLedgerGap? = nil,
        now: Date = Date(),
        timezone: TimeZone = .current
    ) async -> [DayLedgerGap] {
        let addresses = await currentDayLedgerAddresses()
        let gaps = await dayLedger.gaps(for: addresses, now: now, timezone: timezone)
        guard let retained, addresses.contains(retained.key.address),
              !gaps.contains(where: { $0.key == retained.key }),
              let gap = await dayLedger.gap(for: retained.key),
              gap.generation == retained.generation else { return gaps }
        return [gap] + gaps
    }

    func clearHistoryAndDayLedger() async {
        try? history.deleteAll()
        await dayLedger.reset()
    }
}
