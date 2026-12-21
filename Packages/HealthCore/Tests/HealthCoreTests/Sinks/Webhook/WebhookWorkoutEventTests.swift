import XCTest
@testable import HealthCore

final class WebhookWorkoutEventTests: XCTestCase {
    private let endpoint = URL(string: "https://hooks.example.com/hooks/pulse")!
    private let workoutID = "11111111-2222-3333-4444-555555555555"

    private final class SleepLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _values: [UInt64] = []
        func append(_ value: UInt64) { lock.lock(); _values.append(value); lock.unlock() }
        var values: [UInt64] { lock.lock(); defer { lock.unlock() }; return _values }
    }

    private func makeSink(
        sleeps: SleepLog = SleepLog(),
        minimumInterval: TimeInterval = 0,
        cancelSleeps: Bool = false,
        authorize: @escaping @Sendable () async -> Bool = { true }
    ) throws -> WebhookSink {
        WebhookSink(
            configuration: try WebhookConfiguration(endpoint: endpoint, token: "s3cret-token"),
            session: WebhookMockTransport.makeSession(),
            minimumInterval: minimumInterval,
            sleep: {
                sleeps.append($0)
                if cancelSleeps { throw CancellationError() }
            },
            authorizePayload: authorize
        )
    }

    private func workoutError(_ sink: WebhookSink) async -> Error? {
        do {
            _ = try await sink.deliverWorkout(makeWorkout(), timeZoneIdentifier: "UTC", appVersion: "1.2.0")
            return nil
        } catch {
            return error
        }
    }

    private func makeWorkout(
        id: String? = nil,
        heartRateMethod: WorkoutDTO.HeartRateMethod? = .samplesInWindow
    ) -> WorkoutDTO {
        let start = SampleFixtures.iso("2026-10-24T22:30:00Z")
        let intervals = (0..<6).map { index in
            WorkoutRecordedIntervalDTO(
                kind: .lap,
                startDate: start.addingTimeInterval(Double(index) * 300),
                endDate: start.addingTimeInterval(Double(index + 1) * 300),
                durationSeconds: 300
            )
        }
        return WorkoutDTO(
            id: id ?? workoutID,
            type: .outdoorRun,
            startDate: start,
            endDate: start.addingTimeInterval(2_100),
            durationMinutes: 30,
            distanceKm: 5.01,
            activeEnergyKcal: 412.4,
            avgHeartRate: 151.2,
            maxHeartRate: 174.7,
            route: [RoutePointDTO(time: start, latitude: 38.72, longitude: -9.14, elevationMeters: 2)],
            heartRateZones: WorkoutHeartRateZones(
                lowerBoundsBPM: [100, 120, 140, 160],
                secondsByZone: [10, 20, 30, 40, 50],
                activeSeconds: 1_845.4,
                method: "custom"
            ),
            durationSeconds: 1_845.4,
            distanceMeters: 5_010,
            recordedIntervals: intervals,
            sourceName: "Synthetic Watch",
            sourceBundleID: "com.example.synthetic",
            elapsedSeconds: 2_100,
            movingSeconds: 1_700,
            movingTimeMethod: .workoutEvents,
            heartRateMethod: heartRateMethod,
            heartRateSampleCount: 42,
            effortScore: 7,
            effortScoreKind: .rated,
            heartRateRecoveryOneMinuteBPM: 20
        )
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }

    func test_envelopeHasWorkoutEventFieldsAndNoDailyFields() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 202))])
        let sink = try makeSink()

        let delivery = try await sink.deliverWorkout(
            makeWorkout(),
            timeZoneIdentifier: "Europe/Lisbon",
            appVersion: "1.2.0"
        )

        let request = try XCTUnwrap(WebhookMockTransport.captured.first)
        let json = try body(request)
        XCTAssertEqual(
            Set(json.keys),
            ["schema_version", "event_type", "date", "idempotency_key", "workout", "workout_text"]
        )
        XCTAssertEqual(json["schema_version"] as? String, "1.0")
        XCTAssertEqual(json["event_type"] as? String, "workout")
        XCTAssertEqual(json["date"] as? String, "2026-10-25")
        XCTAssertEqual(json["idempotency_key"] as? String, "pc-workout-666ff6ccaa5b")
        XCTAssertEqual(delivery, WebhookDelivery(statusCode: 202, idempotencyKey: "pc-workout-666ff6ccaa5b"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "pc-workout-666ff6ccaa5b")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Request-ID"), "pc-workout-666ff6ccaa5b")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer s3cret-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "PulseCommit/1.2.0")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.timeoutInterval, 10)
    }

    func test_dateIsLocalDayOfWorkoutEnd() throws {
        let utc = try WebhookPayload.workout(makeWorkout(), timeZoneIdentifier: "UTC")
        let tokyo = try WebhookPayload.workout(makeWorkout(), timeZoneIdentifier: "Asia/Tokyo")
        let utcJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: utc.body) as? [String: Any])
        let tokyoJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: tokyo.body) as? [String: Any])
        XCTAssertEqual(utcJSON["date"] as? String, "2026-10-24")
        XCTAssertEqual(tokyoJSON["date"] as? String, "2026-10-25")
    }

    func test_workoutObjectCarriesOnlyTheInstantMessageFieldSet() throws {
        let payload = try WebhookPayload.workout(makeWorkout(), timeZoneIdentifier: "Europe/Lisbon")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payload.body) as? [String: Any])
        let workout = try XCTUnwrap(json["workout"] as? [String: Any])

        XCTAssertEqual(Set(workout.keys), [
            "type", "start_date", "end_date", "timezone", "duration_minutes", "duration_seconds",
            "distance_km", "distance_meters", "average_pace_seconds_per_km", "active_energy_kcal",
            "avg_hr", "max_hr", "heart_rate_method", "elapsed_seconds", "moving_seconds", "recorded_intervals"
        ])
        XCTAssertEqual(workout["type"] as? String, "outdoor_run")
        XCTAssertEqual(workout["start_date"] as? String, "2026-10-24T22:30:00Z")
        XCTAssertEqual(workout["end_date"] as? String, "2026-10-24T23:05:00Z")
        XCTAssertEqual(workout["timezone"] as? String, "Europe/Lisbon")
        XCTAssertEqual(workout["duration_minutes"] as? Int, 30)
        XCTAssertEqual(workout["duration_seconds"] as? Double, 1_845.4)
        XCTAssertEqual(workout["distance_km"] as? Double, 5.01)
        XCTAssertEqual(workout["distance_meters"] as? Double, 5_010)
        XCTAssertEqual(workout["avg_hr"] as? Double, 151.2)
        XCTAssertEqual(workout["max_hr"] as? Double, 174.7)
        XCTAssertEqual(workout["heart_rate_method"] as? String, "samples_in_window")
        XCTAssertEqual(workout["elapsed_seconds"] as? Double, 2_100)
        XCTAssertEqual(workout["moving_seconds"] as? Double, 1_700)
        let intervals = try XCTUnwrap(workout["recorded_intervals"] as? [[String: Any]])
        XCTAssertEqual(intervals.count, 6)
        XCTAssertEqual(Set(intervals[0].keys), ["kind", "start_date", "end_date", "duration_seconds"])
        XCTAssertEqual(intervals[0]["start_date"] as? String, "2026-10-24T22:30:00Z")

        let raw = String(decoding: payload.body, as: UTF8.self)
        for excluded in [
            workoutID, "Synthetic Watch", "com.example.synthetic", "source_name", "source_bundle_id",
            "effort_score", "heart_rate_recovery", "heart_rate_zones", "has_route", "route", "38.72",
            "heart_rate_sample_count", "summary", "files"
        ] {
            XCTAssertFalse(raw.contains(excluded), excluded)
        }
    }

    func test_workoutValuesMatchSummaryJSONForSharedKeys() throws {
        let workout = makeWorkout()
        var snapshot = DailySnapshot(
            date: SampleFixtures.iso("2026-10-24T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-10-24T23:30:00Z"),
            deviceName: "Synthetic iPhone",
            appVersion: "1.2.0"
        )
        snapshot.workouts = [workout]
        let summary = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try SummaryJSONSerializer().serialize(snapshot)) as? [String: Any]
        )
        let daily = try XCTUnwrap((summary["workouts"] as? [[String: Any]])?.first)
        let payload = try WebhookPayload.workout(workout, timeZoneIdentifier: "UTC")
        let event = try XCTUnwrap(
            (JSONSerialization.jsonObject(with: payload.body) as? [String: Any])?["workout"] as? [String: Any]
        )

        for (key, value) in event where key != "timezone" {
            XCTAssertEqual(value as? NSObject, daily[key] as? NSObject, key)
        }
    }

    func test_workoutTextIsTheInstantMessageWithoutMarkdownEscaping() throws {
        let workout = makeWorkout()
        let payload = try WebhookPayload.workout(workout, timeZoneIdentifier: "Europe/Lisbon")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payload.body) as? [String: Any])
        let text = try XCTUnwrap(json["workout_text"] as? String)
        let telegram = AutomaticWorkoutMessageRenderer().render(workout: workout, timeZoneIdentifier: "Europe/Lisbon")

        let plainLines = text.components(separatedBy: "\n")
        let telegramLines = telegram.components(separatedBy: "\n")
        XCTAssertEqual(plainLines.first, "🏁 Workout finished")
        XCTAssertEqual(telegramLines.first, "🏁 *Workout finished*")
        XCTAssertEqual(plainLines.dropFirst().map(MarkdownV2Escaper.escape), Array(telegramLines.dropFirst()))
        XCTAssertTrue(text.contains("Duration: 30m 45.4s"))
        XCTAssertFalse(text.contains("\\"))
        XCTAssertFalse(text.contains("Source:"))
        XCTAssertFalse(text.contains("Effort:"))
        XCTAssertFalse(text.contains("HR recovery"))
        XCTAssertFalse(text.contains("HR zones"))
    }

    func test_idempotencyKeyDependsOnlyOnWorkoutID() throws {
        let first = try WebhookPayload.workout(makeWorkout(), timeZoneIdentifier: "UTC")
        let sameWorkoutLater = try WebhookPayload.workout(
            makeWorkout(heartRateMethod: nil),
            timeZoneIdentifier: "Asia/Tokyo"
        )
        let other = try WebhookPayload.workout(
            makeWorkout(id: "99999999-2222-3333-4444-555555555555"),
            timeZoneIdentifier: "UTC"
        )
        XCTAssertEqual(first.idempotencyKey, "pc-workout-666ff6ccaa5b")
        XCTAssertEqual(first.idempotencyKey, sameWorkoutLater.idempotencyKey)
        XCTAssertNotEqual(first.idempotencyKey, other.idempotencyKey)
        XCTAssertEqual(WebhookPayload.workoutIdempotencyKey(workoutID: workoutID), "pc-workout-666ff6ccaa5b")
    }

    func test_nonFiniteOptionalValuesAreOmitted() throws {
        let start = SampleFixtures.iso("2026-10-24T09:00:00Z")
        let workout = WorkoutDTO(
            id: workoutID,
            type: .yoga,
            startDate: start,
            endDate: start.addingTimeInterval(600),
            durationMinutes: 10,
            distanceKm: .nan,
            activeEnergyKcal: .infinity,
            avgHeartRate: nil,
            maxHeartRate: nil,
            route: []
        )
        let payload = try WebhookPayload.workout(workout, timeZoneIdentifier: "UTC")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: payload.body) as? [String: Any])
        let event = try XCTUnwrap(json["workout"] as? [String: Any])
        XCTAssertEqual(Set(event.keys), ["type", "start_date", "end_date", "timezone", "duration_minutes"])
    }

    func test_workoutUsesDailyRetryRulesAndStableKey() async throws {
        WebhookMockTransport.reset([
            .response(.init(statusCode: 503)),
            .failure(.networkConnectionLost),
            .response(.init(statusCode: 200))
        ])
        let sleeps = SleepLog()
        let sink = try makeSink(sleeps: sleeps)

        let delivery = try await sink.deliverWorkout(makeWorkout(), timeZoneIdentifier: "UTC", appVersion: "1.2.0")

        XCTAssertEqual(delivery.statusCode, 200)
        XCTAssertEqual(WebhookMockTransport.captured.count, 3)
        XCTAssertEqual(
            Set(WebhookMockTransport.captured.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }),
            ["pc-workout-666ff6ccaa5b"]
        )
        XCTAssertEqual(sleeps.values, [1_000_000_000, 2_000_000_000])
    }

    func test_workoutClientErrorAndRedirectFailWithoutRetry() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 401))])
        do {
            _ = try await makeSink().deliverWorkout(makeWorkout(), timeZoneIdentifier: "UTC", appVersion: "1.2.0")
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? WebhookSinkError, .httpStatus(401))
        }
        XCTAssertEqual(WebhookMockTransport.captured.count, 1)

        WebhookMockTransport.reset([
            .response(.init(statusCode: 302, headers: ["Location": "https://elsewhere.example.net/x"]))
        ])
        do {
            _ = try await makeSink().deliverWorkout(makeWorkout(), timeZoneIdentifier: "UTC", appVersion: "1.2.0")
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? WebhookSinkError, .redirectRefused(302))
        }
        XCTAssertEqual(WebhookMockTransport.captured.map { $0.url?.host }, ["hooks.example.com"])
    }

    func test_workoutIsNotSentWhenAuthorizationIsDenied() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 200))])
        let sink = try makeSink(authorize: { false })
        do {
            _ = try await sink.deliverWorkout(makeWorkout(), timeZoneIdentifier: "UTC", appVersion: "1.2.0")
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? HealthExportAuthorizationError, .consentRequired)
        }
        XCTAssertTrue(WebhookMockTransport.captured.isEmpty)
    }

    func test_cancelDuringBackoffReportsTheDefiniteAnswerAlreadyReceived() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 503)), .response(.init(statusCode: 200))])
        let sleeps = SleepLog()

        let error = await workoutError(try makeSink(sleeps: sleeps, cancelSleeps: true))

        XCTAssertEqual(error as? WebhookSinkError, .httpStatus(503))
        XCTAssertEqual(WebhookMockTransport.captured.count, 1)
        XCTAssertEqual(sleeps.values.count, 1)
    }

    func test_cancelWhileWaitingForTheFirstAttemptReportsNotSent() async throws {
        WebhookMockTransport.reset([.response(.init(statusCode: 200)), .response(.init(statusCode: 200))])
        let sink = try makeSink(minimumInterval: 60, cancelSleeps: true)
        let first = await workoutError(sink)
        XCTAssertNil(first)

        let second = await workoutError(sink)

        XCTAssertEqual(second as? WebhookSinkError, .notSent)
        XCTAssertEqual(WebhookMockTransport.captured.count, 1)
    }

    func test_unreachableEndpointStopsRetriesInsideThePass() async throws {
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .serverCertificateUntrusted] {
            WebhookMockTransport.reset([.failure(code), .response(.init(statusCode: 200))])
            let sleeps = SleepLog()

            let error = await workoutError(try makeSink(sleeps: sleeps))

            XCTAssertEqual(error as? WebhookSinkError, .transportFailure(code: code.rawValue), "\(code)")
            XCTAssertEqual(WebhookMockTransport.captured.count, 1, "\(code)")
            XCTAssertEqual(sleeps.values, [], "\(code)")
            XCTAssertTrue(WebhookSinkError.transportFailure(code: code.rawValue).isUnreachable)
        }
        XCTAssertFalse(WebhookSinkError.transportFailure(code: URLError.Code.timedOut.rawValue).isUnreachable)
        XCTAssertFalse(WebhookSinkError.httpStatus(503).isUnreachable)
    }

    func test_firstAmbiguousFailureIsReportedInPreferenceToLaterDefiniteOnes() async throws {
        WebhookMockTransport.reset([.failure(.timedOut), .failure(.notConnectedToInternet), .response(.init(statusCode: 200))])
        let offlineAfterTimeout = await workoutError(try makeSink())
        XCTAssertEqual(offlineAfterTimeout as? WebhookSinkError, .transportFailure(code: URLError.Code.timedOut.rawValue))
        XCTAssertEqual(WebhookMockTransport.captured.count, 2)

        WebhookMockTransport.reset([
            .response(.init(statusCode: 503)), .failure(.networkConnectionLost), .response(.init(statusCode: 503))
        ])
        let serverErrorAfterLostConnection = await workoutError(try makeSink())
        XCTAssertEqual(
            serverErrorAfterLostConnection as? WebhookSinkError,
            .transportFailure(code: URLError.Code.networkConnectionLost.rawValue)
        )
        XCTAssertEqual(WebhookMockTransport.captured.count, 3)

        WebhookMockTransport.reset([.failure(.timedOut), .response(.init(statusCode: 200))])
        let cancelledAfterTimeout = await workoutError(try makeSink(cancelSleeps: true))
        XCTAssertEqual(cancelledAfterTimeout as? WebhookSinkError, .transportFailure(code: URLError.Code.timedOut.rawValue))
    }

    func test_dailyExportKeepsRetryingUnreachableEndpointAndReportsCancellation() async throws {
        WebhookMockTransport.reset([
            .failure(.notConnectedToInternet), .failure(.notConnectedToInternet), .response(.init(statusCode: 200))
        ])
        let snapshot = DailySnapshot(
            date: SampleFixtures.iso("2026-05-14T00:00:00Z"),
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-05-14T22:30:12Z"),
            deviceName: "Synthetic iPhone",
            appVersion: "1.2.0"
        )
        let files = [FileEntry(path: "2026-05-14/summary.json", data: Data("{\"schema_version\":\"1.0\"}".utf8))]
        let delivery = try await makeSink().deliverDaily(snapshot: snapshot, files: files, onAttempt: nil)
        XCTAssertEqual(delivery.statusCode, 200)
        XCTAssertEqual(WebhookMockTransport.captured.count, 3)

        WebhookMockTransport.reset([.response(.init(statusCode: 503)), .response(.init(statusCode: 200))])
        do {
            _ = try await makeSink(cancelSleeps: true).deliverDaily(snapshot: snapshot, files: files, onAttempt: nil)
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
