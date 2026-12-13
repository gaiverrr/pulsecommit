import Foundation

public struct SummaryJSONSerializer: Sendable {
    public init() {}

    public func serialize(_ snapshot: DailySnapshot) throws -> Data {
        try Self.makeEncoder().encode(SummaryPayload(snapshot: snapshot))
    }

    public func serializeLatest(_ snapshot: DailySnapshot, path: String) throws -> Data {
        try Self.makeEncoder().encode(LatestPayload(snapshot: snapshot, path: path))
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SummaryJSONSerializer.iso8601.string(from: date))
        }
        return encoder
    }

    static let iso8601: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func dayKey(for date: Date, timezone: String) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: timezone) ?? .gmt
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

private struct LatestPayload: Encodable {
    let snapshot: DailySnapshot
    let path: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case date
        case path
        case generatedAt = "generated_at"
        case summary
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshot.schemaVersion, forKey: .schemaVersion)
        try c.encode(SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone), forKey: .date)
        try c.encode(path, forKey: .path)
        try c.encode(snapshot.generatedAt, forKey: .generatedAt)
        try c.encode(SummaryPayload(snapshot: snapshot), forKey: .summary)
    }
}

private struct SummaryPayload: Encodable {
    let snapshot: DailySnapshot

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case date
        case timezone
        case generatedAt = "generated_at"
        case latestSampleAt = "latest_sample_at"
        case device
        case appVersion = "app_version"
        case unavailableCategories = "unavailable_categories"
        case metrics
        case workouts
        case stateOfMind = "state_of_mind"
        case sourceTotals = "source_totals"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(snapshot.schemaVersion, forKey: .schemaVersion)
        try c.encode(SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone), forKey: .date)
        try c.encode(snapshot.timezone, forKey: .timezone)
        try c.encode(snapshot.generatedAt, forKey: .generatedAt)
        try c.encodeIfPresent(snapshot.latestSampleAt, forKey: .latestSampleAt)
        try c.encode(snapshot.deviceName, forKey: .device)
        try c.encode(snapshot.appVersion, forKey: .appVersion)
        try c.encode(snapshot.unavailableCategories, forKey: .unavailableCategories)

        var metricsContainer = c.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: .metrics)
        for (categoryID, fragment) in snapshot.summaries {
            let key = DynamicCodingKey(stringValue: categoryID)!
            try metricsContainer.encode(CategoryMetricsPayload(fragment: fragment), forKey: key)
        }

        try c.encode(snapshot.workouts.map(WorkoutPayload.init), forKey: .workouts)
        try c.encode(snapshot.stateOfMind.map(StateOfMindPayload.init), forKey: .stateOfMind)

        var sourceTotals: [String: SourceTotalsPayload] = [:]
        for (categoryID, fragment) in snapshot.summaries {
            guard let totals = fragment.sourceTotals else { continue }
            let ranked = RankedSourceTotals(totals)
            guard !ranked.isEmpty else { continue }
            sourceTotals[categoryID] = SourceTotalsPayload(unit: fragment.unit, ranked: ranked)
        }
        if !sourceTotals.isEmpty {
            try c.encode(sourceTotals, forKey: .sourceTotals)
        }
    }
}

private struct SourceTotalsPayload: Encodable {
    let unit: String?
    let ranked: RankedSourceTotals

    enum CodingKeys: String, CodingKey {
        case unit
        case deduplicated
        case sources
        case omittedSources = "omitted_sources"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(unit, forKey: .unit)
        try c.encode(false, forKey: .deduplicated)
        try c.encode(ranked.sources.map(SourceTotalEntryPayload.init), forKey: .sources)
        if ranked.omittedSources > 0 {
            try c.encode(ranked.omittedSources, forKey: .omittedSources)
        }
    }
}

private struct SourceTotalEntryPayload: Encodable {
    let entry: SourceTotal

    init(_ entry: SourceTotal) { self.entry = entry }

    enum CodingKeys: String, CodingKey {
        case sourceName = "source_name"
        case sourceBundleID = "source_bundle_id"
        case total
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entry.sourceName, forKey: .sourceName)
        try c.encode(entry.sourceBundleID, forKey: .sourceBundleID)
        try c.encode(Int(entry.total), forKey: .total)
    }
}

private struct CategoryMetricsPayload: Encodable {
    let fragment: SummaryFragment

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: DynamicCodingKey.self)
        for (k, v) in fragment.metrics {
            try c.encode(v, forKey: DynamicCodingKey(stringValue: k)!)
        }
        if let unit = fragment.unit {
            try c.encode(unit, forKey: DynamicCodingKey(stringValue: "unit")!)
        }
    }
}

private struct WorkoutPayload: Encodable {
    let workout: WorkoutDTO

    init(_ workout: WorkoutDTO) { self.workout = workout }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case startDate = "start_date"
        case endDate = "end_date"
        case durationMinutes = "duration_minutes"
        case durationSeconds = "duration_seconds"
        case distanceKm = "distance_km"
        case distanceMeters = "distance_meters"
        case averagePaceSecondsPerKilometer = "average_pace_seconds_per_km"
        case averageSpeedKilometersPerHour = "average_speed_kph"
        case activeEnergyKcal = "active_energy_kcal"
        case avgHr = "avg_hr"
        case maxHr = "max_hr"
        case heartRateZones = "heart_rate_zones"
        case recordedIntervals = "recorded_intervals"
        case hasRoute = "has_route"
        case sourceName = "source_name"
        case sourceBundleID = "source_bundle_id"
        case elapsedSeconds = "elapsed_seconds"
        case movingSeconds = "moving_seconds"
        case movingTimeMethod = "moving_time_method"
        case heartRateMethod = "heart_rate_method"
        case heartRateSampleCount = "heart_rate_sample_count"
        case effortScore = "effort_score"
        case effortScoreKind = "effort_score_kind"
        case heartRateRecoveryOneMinuteBPM = "heart_rate_recovery_one_minute_bpm"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workout.id, forKey: .id)
        try c.encode(workout.type.rawValue, forKey: .type)
        try c.encode(workout.startDate, forKey: .startDate)
        try c.encode(workout.endDate, forKey: .endDate)
        try c.encode(workout.durationMinutes, forKey: .durationMinutes)
        try c.encodeIfPresent(workout.durationSeconds, forKey: .durationSeconds)
        try c.encodeIfPresent(workout.distanceKm, forKey: .distanceKm)
        try c.encodeIfPresent(workout.distanceMeters, forKey: .distanceMeters)
        try c.encodeIfPresent(workout.averagePaceSecondsPerKilometer.map(roundToSixPlaces), forKey: .averagePaceSecondsPerKilometer)
        try c.encodeIfPresent(workout.averageSpeedKilometersPerHour.map(roundToSixPlaces), forKey: .averageSpeedKilometersPerHour)
        try c.encodeIfPresent(workout.activeEnergyKcal, forKey: .activeEnergyKcal)
        try c.encodeIfPresent(workout.avgHeartRate, forKey: .avgHr)
        try c.encodeIfPresent(workout.maxHeartRate, forKey: .maxHr)
        try c.encodeIfPresent(workout.heartRateZones, forKey: .heartRateZones)
        try c.encodeIfPresent(workout.recordedIntervals, forKey: .recordedIntervals)
        try c.encode(workout.hasRoute, forKey: .hasRoute)
        try c.encodeIfPresent(workout.sourceName, forKey: .sourceName)
        try c.encodeIfPresent(workout.sourceBundleID, forKey: .sourceBundleID)
        try c.encodeIfPresent(workout.elapsedSeconds, forKey: .elapsedSeconds)
        try c.encodeIfPresent(workout.movingSeconds, forKey: .movingSeconds)
        try c.encodeIfPresent(workout.movingTimeMethod?.rawValue, forKey: .movingTimeMethod)
        try c.encodeIfPresent(workout.heartRateMethod?.rawValue, forKey: .heartRateMethod)
        try c.encodeIfPresent(workout.heartRateSampleCount, forKey: .heartRateSampleCount)
        try c.encodeIfPresent(workout.effortScore, forKey: .effortScore)
        try c.encodeIfPresent(workout.effortScoreKind?.rawValue, forKey: .effortScoreKind)
        try c.encodeIfPresent(workout.heartRateRecoveryOneMinuteBPM, forKey: .heartRateRecoveryOneMinuteBPM)
    }

    private func roundToSixPlaces(_ value: Double) -> Double {
        guard abs(value) <= Double.greatestFiniteMagnitude / 1_000_000 else { return value }
        return (value * 1_000_000).rounded() / 1_000_000
    }
}

private struct StateOfMindPayload: Encodable {
    let entry: StateOfMindEntryDTO

    init(_ entry: StateOfMindEntryDTO) { self.entry = entry }

    enum CodingKeys: String, CodingKey {
        case time, valence, labels
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entry.time, forKey: .time)
        try c.encode(entry.valence, forKey: .valence)
        try c.encode(entry.labels, forKey: .labels)
    }
}

private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
