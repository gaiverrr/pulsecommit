import CryptoKit
import Foundation

enum WebhookPayload {
    static let schemaVersion = "1.0"

    struct Daily {
        let body: Data
        let idempotencyKey: String
    }

    struct Workout {
        let body: Data
        let idempotencyKey: String
    }

    private struct ManifestEntry: Encodable {
        let path: String
        let bytes: Int
    }

    static func daily(snapshot: DailySnapshot, files: [FileEntry]) throws -> Daily {
        let dayKey = SummaryJSONSerializer.dayKey(for: snapshot.date, timezone: snapshot.timezone)
        let relative = files.map { entry in
            (path: relativePath(entry.path, dayKey: dayKey), data: entry.data)
        }
        guard var summary = relative.first(where: { $0.path == "summary.json" })?.data else {
            throw WebhookSinkError.missingSummary
        }
        if summary.starts(with: [0xEF, 0xBB, 0xBF]) {
            summary = summary.dropFirst(3)
        }
        guard (try? JSONSerialization.jsonObject(with: summary)) is [String: Any] else {
            throw WebhookSinkError.invalidSummary
        }
        let markdown = relative.first(where: { $0.path == "summary.md" }).map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        let digest = SHA256.hash(data: summary).map { String(format: "%02x", $0) }.joined()
        let key = "pc-\(dayKey)-\(digest.prefix(12))"
        let manifest = relative.map { ManifestEntry(path: $0.path, bytes: $0.data.count) }

        var body = Data("{".utf8)
        body.append(field("schema_version", try encode(schemaVersion)))
        body.append(Data(",".utf8))
        body.append(field("event_type", try encode("daily_export")))
        body.append(Data(",".utf8))
        body.append(field("date", try encode(dayKey)))
        body.append(Data(",".utf8))
        body.append(field("idempotency_key", try encode(key)))
        body.append(Data(",".utf8))
        body.append(field("summary", summary))
        body.append(Data(",".utf8))
        body.append(field("summary_markdown", try encode(markdown)))
        body.append(Data(",".utf8))
        body.append(field("files", try encode(manifest)))
        body.append(Data("}".utf8))
        return Daily(body: body, idempotencyKey: key)
    }

    static func workoutIdempotencyKey(workoutID: String) -> String {
        let digest = SHA256.hash(data: Data(workoutID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "pc-workout-\(digest.prefix(12))"
    }

    static func workout(_ workout: WorkoutDTO, timeZoneIdentifier: String) throws -> Workout {
        let key = workoutIdempotencyKey(workoutID: workout.id)
        let dayKey = SummaryJSONSerializer.dayKey(for: workout.endDate, timezone: timeZoneIdentifier)
        let details = WorkoutDetailFormatter(
            timeZoneIdentifier: timeZoneIdentifier,
            includesDate: true,
            includesHeartRateZones: false,
            includesSource: false,
            includesEffort: false,
            includesRecovery: false,
            remainderStyle: .omitted
        ).lines(for: workout)
        let text = (["🏁 Workout finished"] + details).joined(separator: "\n")

        var body = Data("{".utf8)
        body.append(field("schema_version", try encode(schemaVersion)))
        body.append(Data(",".utf8))
        body.append(field("event_type", try encode("workout")))
        body.append(Data(",".utf8))
        body.append(field("date", try encode(dayKey)))
        body.append(Data(",".utf8))
        body.append(field("idempotency_key", try encode(key)))
        body.append(Data(",".utf8))
        body.append(field("workout", try encode(WorkoutEventFields(workout: workout, timeZoneIdentifier: timeZoneIdentifier))))
        body.append(Data(",".utf8))
        body.append(field("workout_text", try encode(text)))
        body.append(Data("}".utf8))
        return Workout(body: body, idempotencyKey: key)
    }

    static func test(appVersion: String, sentAt: Date) throws -> Data {
        let formatter = ISO8601DateFormatter()
        let object: [String: String] = [
            "schema_version": schemaVersion,
            "event_type": "test",
            "sent_at": formatter.string(from: sentAt),
            "app_version": appVersion,
            "message": "Test request from Pulse Commit. It contains no Health data."
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func relativePath(_ path: String, dayKey: String) -> String {
        let prefix = dayKey + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    private static func field(_ name: String, _ value: Data) -> Data {
        var data = Data("\"\(name)\":".utf8)
        data.append(value)
        return data
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SummaryJSONSerializer.iso8601.string(from: date))
        }
        return try encoder.encode(value)
    }
}

private struct WorkoutEventFields: Encodable {
    let workout: WorkoutDTO
    let timeZoneIdentifier: String

    enum CodingKeys: String, CodingKey {
        case type
        case startDate = "start_date"
        case endDate = "end_date"
        case timezone
        case durationMinutes = "duration_minutes"
        case durationSeconds = "duration_seconds"
        case distanceKm = "distance_km"
        case distanceMeters = "distance_meters"
        case averagePaceSecondsPerKilometer = "average_pace_seconds_per_km"
        case averageSpeedKilometersPerHour = "average_speed_kph"
        case activeEnergyKcal = "active_energy_kcal"
        case avgHr = "avg_hr"
        case maxHr = "max_hr"
        case heartRateMethod = "heart_rate_method"
        case elapsedSeconds = "elapsed_seconds"
        case movingSeconds = "moving_seconds"
        case recordedIntervals = "recorded_intervals"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workout.type.rawValue, forKey: .type)
        try c.encode(workout.startDate, forKey: .startDate)
        try c.encode(workout.endDate, forKey: .endDate)
        try c.encode(timeZoneIdentifier, forKey: .timezone)
        try c.encode(workout.durationMinutes, forKey: .durationMinutes)
        try c.encodeIfPresent(finite(workout.durationSeconds), forKey: .durationSeconds)
        try c.encodeIfPresent(finite(workout.distanceKm), forKey: .distanceKm)
        try c.encodeIfPresent(finite(workout.distanceMeters), forKey: .distanceMeters)
        try c.encodeIfPresent(finite(workout.averagePaceSecondsPerKilometer).map(roundToSixPlaces), forKey: .averagePaceSecondsPerKilometer)
        try c.encodeIfPresent(finite(workout.averageSpeedKilometersPerHour).map(roundToSixPlaces), forKey: .averageSpeedKilometersPerHour)
        try c.encodeIfPresent(finite(workout.activeEnergyKcal), forKey: .activeEnergyKcal)
        let averageHeartRate = finite(workout.avgHeartRate)
        let maximumHeartRate = finite(workout.maxHeartRate)
        try c.encodeIfPresent(averageHeartRate, forKey: .avgHr)
        try c.encodeIfPresent(maximumHeartRate, forKey: .maxHr)
        if averageHeartRate != nil || maximumHeartRate != nil {
            try c.encodeIfPresent(workout.heartRateMethod?.rawValue, forKey: .heartRateMethod)
        }
        try c.encodeIfPresent(finite(workout.elapsedSeconds), forKey: .elapsedSeconds)
        try c.encodeIfPresent(finite(workout.movingSeconds), forKey: .movingSeconds)
        let intervals = (workout.recordedIntervals ?? []).filter { $0.durationSeconds.isFinite }
        if !intervals.isEmpty {
            try c.encode(intervals, forKey: .recordedIntervals)
        }
    }

    private func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private func roundToSixPlaces(_ value: Double) -> Double {
        guard abs(value) <= Double.greatestFiniteMagnitude / 1_000_000 else { return value }
        return (value * 1_000_000).rounded() / 1_000_000
    }
}
