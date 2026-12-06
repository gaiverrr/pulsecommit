import Foundation
import HealthKit
import HealthCore

public final class SleepHeartRateCategory: HealthCategory {
    public let id = "sleep_heart_rate"
    public let displayName = "Sleeping Heart Rate"
    static let unit = "bpm"
    static let minimumSampleCount = 3

    private let store: any HealthStoreAuthorizing
    private let timezone: TimeZone

    public init(store: any HealthStoreAuthorizing, timezone: TimeZone = .current) {
        self.store = store
        self.timezone = timezone
    }

    public func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        []
    }

    public func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        let sessions = try await SleepCategory(store: store).fetchSummarySamples(from: from, to: to)
            .compactMap { $0 as? SleepSessionSample }
        let type = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        var rates: [QuantitySampleDTO] = []
        for session in sessions {
            rates += try await fetchQuantitySamples(
                store: store, type: type, from: session.sleepStart, to: session.sleepEnd,
                unit: HKUnit.count().unitDivided(by: .minute()), categoryID: id
            )
        }
        return Self.summarySamples(rates: rates, sessions: sessions, timezone: timezone)
    }

    static func summarySamples(
        rates: [QuantitySampleDTO], sessions: [SleepSessionSample], timezone: TimeZone
    ) -> [any SampleDTO] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let sessionsByDay = Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.sleepEnd) }
        return sessionsByDay.keys.sorted().compactMap { day -> (any SampleDTO)? in
            let daySessions = sessionsByDay[day] ?? []
            let asleep = daySessions.flatMap(\.asleepSamples)
            let counted = rates.filter { rate in
                rate.value.isFinite && rate.value > 0
                    && asleep.contains { rate.startDate >= $0.startDate && rate.startDate < $0.endDate }
            }
            guard counted.count >= minimumSampleCount,
                  let anchor = daySessions.map(\.sleepEnd).max(),
                  let lowest = counted.min(by: { ($0.value, $0.startDate) < ($1.value, $1.startDate) }) else {
                return nil
            }
            let average = counted.reduce(0.0) { $0 + $1.value } / Double(counted.count)
            let fragment = SummaryFragment(metrics: [
                "min": .int(Int(lowest.value.rounded())),
                "avg": .int(Int(average.rounded())),
                "sample_count": .int(counted.count),
                "min_at": .string(ISO8601DateFormatter().string(from: lowest.startDate))
            ], unit: unit)
            return SleepHeartRateSummarySample(startDate: anchor, fragment: fragment)
        }
    }

    public func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        samples.compactMap { $0 as? SleepHeartRateSummarySample }.max { $0.startDate < $1.startDate }?.fragment
            ?? SummaryFragment(unit: Self.unit)
    }
}

struct SleepHeartRateSummarySample: SampleDTO {
    let startDate: Date
    let fragment: SummaryFragment
    var endDate: Date { startDate }
    var categoryID: String { "sleep_heart_rate" }
    var sourceName: String { "PulseCommit sleep heart rate" }
    var sourceBundleID: String { "app.pulsecommit" }
}
