import XCTest
@testable import HealthCore

final class WeeklyDigestTests: XCTestCase {
    struct Planned {
        var type: WorkoutDTO.WorkoutType = .outdoorRun
        var minutes = 30
        var km: Double? = 5.5
    }

    static func snapshot(
        _ day: String,
        steps: Int? = 4000,
        sleep: Int? = nil,
        weight: Double? = nil,
        workouts: [Planned] = [],
        generatedAt: String? = nil
    ) -> DailySnapshot {
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: "UTC",
            generatedAt: generatedAt.map(SampleFixtures.iso) ?? SampleFixtures.iso("\(day)T23:59:59Z").addingTimeInterval(3600),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        if let steps { snap.summaries["steps"] = SummaryFragment(metrics: ["total": .int(steps)], unit: "count") }
        if let sleep {
            snap.summaries["sleep"] = SummaryFragment(metrics: ["duration_minutes": .int(sleep), "stage_deep": .int(sleep / 6)], unit: "min")
        }
        if let weight { snap.summaries["body_mass"] = SummaryFragment(metrics: ["value": .double(weight)], unit: "kg") }
        if !workouts.isEmpty {
            snap.summaries["workouts"] = SummaryFragment(metrics: ["count": .int(workouts.count)], unit: "workouts")
            snap.workouts = workouts.enumerated().map { index, planned in
                WorkoutDTO(
                    id: "w\(index)",
                    type: planned.type,
                    startDate: SampleFixtures.iso("\(day)T07:00:00Z"),
                    endDate: SampleFixtures.iso("\(day)T07:30:00Z"),
                    durationMinutes: planned.minutes,
                    distanceKm: planned.km,
                    activeEnergyKcal: nil,
                    avgHeartRate: nil,
                    maxHeartRate: nil,
                    route: []
                )
            }
        }
        return snap
    }

    private func record(_ day: String, steps: Int? = 4000, sleep: Int? = nil, weight: Double? = nil, workouts: [Planned] = [], generatedAt: String? = nil) throws -> AgentDayRecord {
        try AgentDayRecord(snapshot: Self.snapshot(day, steps: steps, sleep: sleep, weight: weight, workouts: workouts, generatedAt: generatedAt))
    }

    private func build(_ records: [AgentDayRecord], state: AgentFilesState = AgentFilesState(), supplement: [AgentDayRecord] = []) -> AgentFilesBuilder.Output {
        AgentFilesBuilder().build(records: records, state: state, supplement: supplement)
    }

    private func text(_ path: String, in output: AgentFilesBuilder.Output) -> String? {
        output.files.first { $0.path == path }.map { String(decoding: $0.data, as: UTF8.self) }
    }

    private func json(_ week: String, in output: AgentFilesBuilder.Output) throws -> [String: Any] {
        let data = try XCTUnwrap(output.files.first { $0.path == "weekly/\(week).json" }?.data, week)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func weekPaths(_ output: AgentFilesBuilder.Output) -> [String] {
        output.files.map(\.path).filter { $0.hasPrefix("weekly/") }
    }

    private func reloaded(_ output: AgentFilesBuilder.Output, weeks: [String]) throws -> AgentFilesState {
        var state = try AgentFilesState.load(AgentFilesExisting(
            index: output.files.first { $0.path == AgentFileName.index }?.data,
            dailyCSV: output.files.first { $0.path == AgentFileName.dailyCSV }?.data,
            latest: output.files.first { $0.path == AgentFileName.latest }?.data,
            readme: output.files.first { $0.path == AgentFileName.readme }?.data,
            dayFolders: Array(output.state.dayFolders)
        )).state
        for name in weeks {
            let week = try XCTUnwrap(ISOWeek(name: name))
            try state.loadWeek(
                week,
                json: output.files.first { $0.path == "weekly/\(name).json" }?.data,
                markdown: output.files.first { $0.path == "weekly/\(name).md" }?.data
            )
        }
        return state
    }

    // MARK: - ISO weeks

    func testWeekFiftyThreeRunsIntoJanuary() throws {
        for day in ["2026-12-28", "2026-12-31", "2027-01-01", "2027-01-03"] {
            XCTAssertEqual(ISOWeek(dayKey: day)?.name, "2026-W53", day)
        }
        XCTAssertEqual(ISOWeek(dayKey: "2027-01-04")?.name, "2027-W01")
        XCTAssertEqual(ISOWeek(dayKey: "2026-12-27")?.name, "2026-W52")
        let week = try XCTUnwrap(ISOWeek(name: "2026-W53"))
        XCTAssertEqual(week.days, ["2026-12-28", "2026-12-29", "2026-12-30", "2026-12-31", "2027-01-01", "2027-01-02", "2027-01-03"])
        XCTAssertEqual(ISOWeek(name: "2027-W01")?.previous?.name, "2026-W53")
    }

    func testJanuaryFirstCanBelongToThePreviousWeekYearAndDecemberToTheNext() {
        XCTAssertEqual(ISOWeek(dayKey: "2021-01-01")?.name, "2020-W53")
        XCTAssertEqual(ISOWeek(dayKey: "2022-01-02")?.name, "2021-W52")
        XCTAssertEqual(ISOWeek(dayKey: "2023-01-01")?.name, "2022-W52")
        XCTAssertEqual(ISOWeek(dayKey: "2024-12-30")?.name, "2025-W01")
        XCTAssertEqual(ISOWeek(dayKey: "2025-12-29")?.name, "2026-W01")
        XCTAssertEqual(ISOWeek(dayKey: "2026-01-01")?.name, "2026-W01")
    }

    func testWeeksStartOnMonday() {
        XCTAssertEqual(ISOWeek(dayKey: "2026-05-10")?.name, "2026-W19")
        XCTAssertEqual(ISOWeek(dayKey: "2026-05-11")?.name, "2026-W20")
        XCTAssertEqual(ISOWeek(name: "2026-W20")?.days.first, "2026-05-11")
        XCTAssertEqual(ISOWeek(name: "2026-W20")?.days.last, "2026-05-17")
    }

    func testWeekNamesAreStrict() {
        for name in ["2025-W53", "2026-W00", "2026-W54", "2026-w20", "2026-W2", "2026-W020", "26-W20", "2026W20", "2026-W2a"] {
            XCTAssertNil(ISOWeek(name: name), name)
        }
        XCTAssertNil(ISOWeek(dayKey: "2026-02-30"))
        XCTAssertNotNil(ISOWeek(name: "2026-W53"))
        XCTAssertNotNil(ISOWeek(name: "2020-W53"))
    }

    func testWeekComesFromTheDayKeyNotFromTheInstant() throws {
        var snap = Self.snapshot("2026-05-11")
        snap = DailySnapshot(
            date: SampleFixtures.iso("2026-05-10T12:00:00Z"),
            timezone: "Pacific/Kiritimati",
            generatedAt: SampleFixtures.iso("2026-05-12T12:00:00Z"),
            deviceName: snap.deviceName,
            appVersion: snap.appVersion
        )
        snap.summaries["steps"] = SummaryFragment(metrics: ["total": .int(1)], unit: "count")
        let record = try AgentDayRecord(snapshot: snap)
        XCTAssertEqual(record.date, "2026-05-11")
        XCTAssertEqual(weekPaths(build([record])), ["weekly/2026-W20.json", "weekly/2026-W20.md"])
    }

    // MARK: - Content

    func testStatisticsCountOnlyDaysWithData() throws {
        let output = build([
            try record("2026-05-11", steps: 1000, sleep: 420, weight: 78.4),
            try record("2026-05-12", steps: 2000, sleep: nil),
            try record("2026-05-13", steps: nil, sleep: 480),
            try record("2026-05-15", steps: 4001, sleep: 450, weight: 78.15)
        ])
        let digest = try json("2026-W20", in: output)
        XCTAssertEqual(digest["schema_version"] as? String, "1.0")
        XCTAssertEqual(digest["week"] as? String, "2026-W20")
        XCTAssertEqual(digest["start_date"] as? String, "2026-05-11")
        XCTAssertEqual(digest["end_date"] as? String, "2026-05-17")
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-11", "2026-05-12", "2026-05-13", "2026-05-15"])
        XCTAssertEqual(digest["missing_days"] as? [String], ["2026-05-14", "2026-05-16", "2026-05-17"])
        XCTAssertEqual(digest["partial"] as? Bool, true)
        XCTAssertNil(digest["previous_week"])

        let metrics = try XCTUnwrap(digest["metrics"] as? [String: [String: Any]])
        XCTAssertEqual(metrics["steps_count"]?["value_days"] as? Int, 3)
        XCTAssertNil(metrics["steps_count"]?["days"])
        XCTAssertEqual(metrics["steps_count"]?["mean"] as? Double, 2333.67)
        XCTAssertEqual(metrics["steps_count"]?["min"] as? Int, 1000)
        XCTAssertEqual(metrics["steps_count"]?["max"] as? Int, 4001)
        XCTAssertEqual(metrics["steps_count"]?["unit"] as? String, "count")
        XCTAssertNil(metrics["steps_count"]?["change"])
        XCTAssertEqual(metrics["sleep_min"]?["value_days"] as? Int, 3)
        XCTAssertEqual(metrics["sleep_min"]?["mean"] as? Int, 450)
        XCTAssertEqual(metrics["sleep_deep_min"]?["mean"] as? Int, 75)
        XCTAssertEqual(metrics["weight_kg"]?["mean"] as? Double, 78.28)
        XCTAssertEqual(metrics["weight_kg"]?["min"] as? Double, 78.15)
        XCTAssertNil(metrics["hrv_sdnn_ms"], "a metric without data is absent, never 0")
        XCTAssertNil(metrics["workouts_count"])
        XCTAssertNil(metrics["workouts_min"])
    }

    func testFileIsHandWrittenWithAFixedKeyOrderAndNoExponent() throws {
        let output = build([try record("2026-05-11", steps: 123_456_789, weight: 0.000_012_5)])
        let file = try XCTUnwrap(text("weekly/2026-W20.json", in: output))
        XCTAssertTrue(file.hasPrefix("{\n  \"schema_version\": \"1.0\",\n  \"week\": \"2026-W20\",\n  \"start_date\": \"2026-05-11\",\n  \"end_date\": \"2026-05-17\",\n  \"generated_at\": \"2026-05-12T00:59:59Z\",\n  \"partial\": true,\n"))
        XCTAssertTrue(file.contains("    \"steps_count\": {\"unit\": \"count\", \"value_days\": 1, \"mean\": 123456789, \"min\": 123456789, \"max\": 123456789}"))
        XCTAssertTrue(file.contains("\"weight_kg\": {\"unit\": \"kg\", \"value_days\": 1, \"mean\": 0, \"min\": 0.0000125, \"max\": 0.0000125}"))
        XCTAssertTrue(file.hasSuffix("  \"workouts\": [],\n  \"workout_totals\": []\n}\n"))
        XCTAssertFalse(file.contains("e-"))
    }

    func testFullWeekOfFinalDaysIsNotPartialAndAPartialDayMakesItPartial() throws {
        let days = ISOWeek(name: "2026-W20")!.days
        let complete = build(try days.map { try record($0) })
        XCTAssertEqual(try json("2026-W20", in: complete)["partial"] as? Bool, false)
        XCTAssertEqual(try json("2026-W20", in: complete)["missing_days"] as? [String], [])

        var records = try days.dropLast().map { try record($0) }
        records.append(try record("2026-05-17", generatedAt: "2026-05-17T18:00:00Z"))
        let open = build(records)
        let digest = try json("2026-W20", in: open)
        XCTAssertEqual(digest["partial"] as? Bool, true)
        XCTAssertEqual(digest["partial_days"] as? [String], ["2026-05-17"])
        XCTAssertEqual(digest["generated_at"] as? String, "2026-05-17T18:00:00Z")
    }

    func testAWeekThatEndedWithADayNeverExportedStaysPartial() throws {
        let days = ISOWeek(name: "2026-W20")!.days.dropLast()
        var output = build(try days.map { try record($0) })
        output = build([try record("2026-05-25")], state: output.state)
        let again = build([try record("2026-05-12")], state: output.state)
        let digest = try json("2026-W20", in: again)
        XCTAssertEqual(digest["partial"] as? Bool, true)
        XCTAssertEqual(digest["missing_days"] as? [String], ["2026-05-17"])
    }

    func testGeneratedAtIsTakenFromTheNewestDayOfTheWeek() throws {
        let output = build([
            try record("2026-05-12", generatedAt: "2026-06-01T10:00:00Z"),
            try record("2026-05-13", generatedAt: "2026-05-14T06:00:00Z")
        ])
        XCTAssertEqual(try json("2026-W20", in: output)["generated_at"] as? String, "2026-05-14T06:00:00Z")
    }

    func testWorkoutsAreListedWithTotalsByType() throws {
        let output = build([
            try record("2026-05-11", workouts: [Planned(type: .outdoorRun, minutes: 38, km: 6.2)]),
            try record("2026-05-12", workouts: [Planned(type: .traditionalStrengthTraining, minutes: 45, km: nil)]),
            try record("2026-05-14", workouts: [Planned(type: .outdoorRun, minutes: 31, km: 5.13), Planned(type: .indoorCycling, minutes: 60, km: nil)])
        ])
        let digest = try json("2026-W20", in: output)
        let workouts = try XCTUnwrap(digest["workouts"] as? [[String: Any]])
        XCTAssertEqual(workouts.map { $0["date"] as? String }, ["2026-05-11", "2026-05-12", "2026-05-14", "2026-05-14"])
        XCTAssertEqual(workouts.map { $0["type"] as? String }, ["outdoor_run", "traditional_strength_training", "outdoor_run", "indoor_cycling"])
        XCTAssertEqual(workouts[0]["duration_minutes"] as? Int, 38)
        XCTAssertEqual(workouts[0]["distance_km"] as? Double, 6.2)
        XCTAssertNil(workouts[1]["distance_km"], "no distance is absent, never 0")

        let totals = try XCTUnwrap(digest["workout_totals"] as? [[String: Any]])
        XCTAssertEqual(totals.map { $0["type"] as? String }, ["indoor_cycling", "outdoor_run", "traditional_strength_training"])
        XCTAssertEqual(totals[1]["count"] as? Int, 2)
        XCTAssertEqual(totals[1]["duration_minutes"] as? Int, 69)
        XCTAssertEqual(totals[1]["distance_km"] as? Double, 11.33)
        XCTAssertNil(totals[0]["distance_km"])
    }

    // MARK: - Previous week

    func testChangeAgainstThePreviousWeekWhenItsRowsExist() throws {
        let first = build([
            try record("2026-05-05", steps: 1000, sleep: 400),
            try record("2026-05-07", steps: 2000)
        ])
        XCTAssertNil(try json("2026-W19", in: first)["previous_week"])

        let second = build([try record("2026-05-11", steps: 1800, sleep: 430, weight: 78)], state: first.state)
        XCTAssertEqual(weekPaths(second), ["weekly/2026-W20.json", "weekly/2026-W20.md"])
        let digest = try json("2026-W20", in: second)
        XCTAssertEqual(digest["previous_week"] as? String, "2026-W19")
        let metrics = try XCTUnwrap(digest["metrics"] as? [String: [String: Any]])
        XCTAssertEqual(metrics["steps_count"]?["previous_mean"] as? Int, 1500)
        XCTAssertEqual(metrics["steps_count"]?["previous_value_days"] as? Int, 2)
        XCTAssertNil(metrics["steps_count"]?["previous_days"])
        XCTAssertEqual(metrics["steps_count"]?["change"] as? Int, 300)
        XCTAssertEqual(metrics["sleep_min"]?["change"] as? Int, 30)
        XCTAssertNil(metrics["weight_kg"]?["change"], "no value last week, no change")
        XCTAssertNil(metrics["weight_kg"]?["previous_mean"])

        let markdown = try XCTUnwrap(text("weekly/2026-W20.md", in: second))
        XCTAssertTrue(markdown.contains("Days with data: 1 of 7. Missing: 2026-05-12, 2026-05-13, 2026-05-14, 2026-05-15, 2026-05-16, 2026-05-17. Change: mean minus the 2026-W19 mean (2 days listed there).\n"))
        XCTAssertTrue(markdown.contains("| steps_count | 1800 | 1800 | 1800 | 1 | +300 |"))
        XCTAssertTrue(markdown.contains("| weight_kg | 78 | 78 | 78 | 1 |  |"))
    }

    func testNoPreviousWeekNoChange() throws {
        let output = build([try record("2026-05-11", steps: 1800)])
        let file = try XCTUnwrap(text("weekly/2026-W20.json", in: output))
        XCTAssertFalse(file.contains("previous"))
        XCTAssertFalse(file.contains("change"))
        let markdown = try XCTUnwrap(text("weekly/2026-W20.md", in: output))
        XCTAssertFalse(markdown.contains("Change"))
        XCTAssertTrue(markdown.contains("| Metric | Mean | Min | Max | Days |\n|---|---|---|---|---|\n| steps_count | 1800 | 1800 | 1800 | 1 |\n"))
    }

    func testChangeIsTheDifferenceOfThePrintedMeans() throws {
        let first = build([
            try record("2026-05-04", steps: 999),
            try record("2026-05-05", steps: 1000),
            try record("2026-05-06", steps: 1000)
        ])
        let second = build([
            try record("2026-05-11", steps: 1000),
            try record("2026-05-12", steps: 1000),
            try record("2026-05-13", steps: 1001)
        ], state: first.state)
        let steps = try XCTUnwrap((try json("2026-W20", in: second)["metrics"] as? [String: [String: Any]])?["steps_count"])
        XCTAssertEqual(steps["mean"] as? Double, 1000.33)
        XCTAssertEqual(steps["previous_mean"] as? Double, 999.67)
        XCTAssertEqual(steps["change"] as? Double, 0.66)
        XCTAssertTrue(try XCTUnwrap(text("weekly/2026-W20.md", in: second)).contains("| steps_count | 1000.33 | 1000 | 1001 | 3 | +0.66 |"))
    }

    func testCompleteWeekKeepsItsWordAndNamesThePreviousWeek() throws {
        let first = build([try record("2026-05-07", steps: 1000)])
        let second = build(try ISOWeek(name: "2026-W20")!.days.map { try record($0) }, state: first.state)
        XCTAssertTrue(try XCTUnwrap(text("weekly/2026-W20.md", in: second)).contains(
            "Days with data: 7 of 7. Complete week. Change: mean minus the 2026-W19 mean (1 day listed there).\n"
        ))
    }

    func testPreviousWeekAcrossTheWeekYearBoundary() throws {
        let first = build([try record("2026-12-30", steps: 1000)])
        let second = build([try record("2027-01-04", steps: 900)], state: first.state)
        let digest = try json("2027-W01", in: second)
        XCTAssertEqual(digest["previous_week"] as? String, "2026-W53")
        XCTAssertEqual((digest["metrics"] as? [String: [String: Any]])?["steps_count"]?["change"] as? Int, -100)
    }

    // MARK: - Which weeks are written

    func testOnlyTheWeeksOfTheRecordsAreWritten() throws {
        let first = build([try record("2026-05-04"), try record("2026-05-12"), try record("2026-05-19")])
        XCTAssertEqual(weekPaths(first), [
            "weekly/2026-W19.json", "weekly/2026-W19.md",
            "weekly/2026-W20.json", "weekly/2026-W20.md",
            "weekly/2026-W21.json", "weekly/2026-W21.md"
        ])
        let again = build([try record("2026-05-12", steps: 9000)], state: first.state)
        XCTAssertEqual(weekPaths(again), ["weekly/2026-W20.json", "weekly/2026-W20.md"])
    }

    // MARK: - Same input, same bytes

    func testDayByDayBuildEqualsOneBuildOfAllDays() throws {
        let records = [
            try record("2026-05-06", steps: 5000, workouts: [Planned()]),
            try record("2026-05-11", steps: 1000, sleep: 420, workouts: [Planned(type: .outdoorRun, minutes: 38, km: 6.2)]),
            try record("2026-05-12", steps: 2000, weight: 78.4),
            try record("2026-05-14", steps: 3000, workouts: [Planned(type: .yoga, minutes: 20, km: nil)])
        ]
        var state = AgentFilesState()
        var files: [String: Data] = [:]
        for record in records {
            let output = build([record], state: state)
            XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [record], state: state), [])
            state = output.state
            for file in output.files { files[file.path] = file.data }
        }
        let once = build(records)
        for file in once.files where file.path.hasPrefix("weekly/") {
            XCTAssertEqual(files[file.path], file.data, file.path)
        }
        XCTAssertEqual(weekPaths(once).count, 4)
    }

    func testReExportFromRepositoryBytesGivesTheSameBytes() throws {
        let records = [
            try record("2026-05-11", steps: 1000, workouts: [Planned(type: .outdoorRun, minutes: 38, km: 6.2)]),
            try record("2026-05-12", steps: 2000),
            try record("2026-05-14", steps: 3000, workouts: [Planned(type: .walking, minutes: 20, km: 1.25)])
        ]
        let first = build(records)
        for index in records.indices {
            let state = try reloaded(first, weeks: ["2026-W20"])
            XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [records[index]], state: state), [], "\(index)")
            let again = build([records[index]], state: state)
            XCTAssertEqual(text("weekly/2026-W20.json", in: again), text("weekly/2026-W20.json", in: first), "\(index)")
            XCTAssertEqual(text("weekly/2026-W20.md", in: again), text("weekly/2026-W20.md", in: first), "\(index)")
        }
    }

    // MARK: - Days the week file does not describe

    func testListedDaysTheWeekFileDoesNotDescribeAreAskedFor() throws {
        let first = build([
            try record("2026-05-11", workouts: [Planned(minutes: 38)]),
            try record("2026-05-12")
        ])
        var state = first.state
        state.weeks = [:]
        let third = try record("2026-05-13")
        XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [third], state: state), ["2026-05-11", "2026-05-12"])

        let without = build([third], state: state)
        let bare = try json("2026-W20", in: without)
        XCTAssertEqual(bare["days"] as? [String], ["2026-05-11", "2026-05-12", "2026-05-13"])
        XCTAssertEqual((bare["workouts"] as? [Any])?.count, 0)

        let supplied = build([third], state: state, supplement: [
            try record("2026-05-11", workouts: [Planned(minutes: 38)]),
            try record("2026-05-12")
        ])
        XCTAssertEqual(text("weekly/2026-W20.json", in: supplied), text("weekly/2026-W20.json", in: build([third], state: first.state)))
        XCTAssertEqual(((try json("2026-W20", in: supplied))["workouts"] as? [Any])?.count, 1)
    }

    func testNewestDayOutsideTheRunNeedsItsGeneratedAt() throws {
        let first = build([try record("2026-05-11"), try record("2026-05-14", generatedAt: "2026-05-15T05:00:00Z")])
        var state = first.state
        state.weeks["2026-W20"]?.generatedAt = nil
        let older = try record("2026-05-12", generatedAt: "2026-06-01T05:00:00Z")
        XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [older], state: state), ["2026-05-14"])
        XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [older], state: first.state), [])
        XCTAssertEqual(try json("2026-W20", in: build([older], state: first.state))["generated_at"] as? String, "2026-05-15T05:00:00Z")
    }

    func testCarriedWorkoutsThatDisagreeWithTheRowAreNotUsed() throws {
        let first = build([try record("2026-05-11", workouts: [Planned(minutes: 38)]), try record("2026-05-12")])
        var state = first.state
        state.weeks["2026-W20"]?.workouts = [WeeklyDigestFile.Workout(date: "2026-05-11", type: "yoga", durationMinutes: 5, distanceKm: nil)]
        let next = try record("2026-05-13")
        XCTAssertEqual(AgentFilesBuilder().weekDaysToRead(records: [next], state: state), ["2026-05-11"])
        XCTAssertEqual(((try json("2026-W20", in: build([next], state: state)))["workouts"] as? [Any])?.count, 0)
    }

    func testRowsAreReadDefensively() throws {
        var state = AgentFilesState()
        state.csvRows = [
            "2026-05-11": "2026-05-11,false,1000",
            "2026-05-12": "2026-05-12,false,7000,abc,0x10,1e3,nan",
            "2026-05-15": "2026-05-15,false,\"9,5\",111,222,333,4.5,60",
            "2026-05-13": "2026-05-13,true,3000,250.5,,,,,,,,,,,,,,,,,,,future"
        ]
        state.csvHeader = DailyCSVFile.header + ",future_column"
        let output = build([try record("2026-05-14", steps: 5000)], state: state, supplement: [
            try record("2026-05-11"), try record("2026-05-12"), try record("2026-05-13"), try record("2026-05-15")
        ])
        let digest = try json("2026-W20", in: output)
        let metrics = try XCTUnwrap(digest["metrics"] as? [String: [String: Any]])
        XCTAssertEqual(digest["days"] as? [String], ["2026-05-11", "2026-05-12", "2026-05-13", "2026-05-14", "2026-05-15"])
        XCTAssertEqual(metrics["steps_count"]?["value_days"] as? Int, 4, "the row with a quoted cell gives no value: its columns cannot be trusted")
        XCTAssertEqual(metrics["steps_count"]?["mean"] as? Int, 4000)
        XCTAssertEqual(metrics["steps_count"]?["max"] as? Int, 7000)
        XCTAssertEqual(metrics["active_energy_kcal"]?["value_days"] as? Int, 1)
        XCTAssertEqual(metrics["active_energy_kcal"]?["mean"] as? Double, 250.5)
        XCTAssertNil(metrics["resting_energy_kcal"])
        XCTAssertNil(metrics["energy_intake_kcal"])
        XCTAssertNil(metrics["walk_run_distance_km"])
        XCTAssertNil(metrics["future_column"])
        XCTAssertEqual(digest["partial_days"] as? [String], ["2026-05-13"])
    }

    // MARK: - Files that are already there

    private func assertStops(_ json: String?, markdown: String? = nil, _ expected: AgentFilesError, line: UInt = #line) {
        var state = AgentFilesState()
        XCTAssertThrowsError(try state.loadWeek(ISOWeek(name: "2026-W20")!, json: json.map { Data($0.utf8) }, markdown: markdown.map { Data($0.utf8) }), line: line) {
            XCTAssertEqual($0 as? AgentFilesError, expected, line: line)
        }
    }

    func testForeignWeekFilesStopTheRun() {
        let json = AgentFilesError.foreignFile(name: "weekly/2026-W20.json")
        assertStops("my notes", json)
        assertStops("[1, 2]", json)
        assertStops("{\"week\": \"2026-W20\"}", json)
        assertStops("{\"schema_version\": \"1.0\"}", json)
        assertStops("{\"schema_version\": \"1.0\", \"week\": \"2026-W19\"}", json)
        assertStops("{\"schema_version\": \"one\", \"week\": \"2026-W20\"}", json)
        assertStops(nil, markdown: "# My week\n", .foreignFile(name: "weekly/2026-W20.md"))
        assertStops("{\"schema_version\": \"1.0\", \"week\": \"2026-W20\"}", markdown: "notes", .foreignFile(name: "weekly/2026-W20.md"))
        assertStops("{\"schema_version\": \"2.0\", \"week\": \"2026-W20\"}", .unsupportedVersion(name: "weekly/2026-W20.json", version: "2.0"))
        XCTAssertTrue(json.errorDescription?.contains("weekly/2026-W20.json") ?? false)
    }

    func testOwnWeekFilesAndFilesFromANewerMinorVersionAreAccepted() throws {
        let output = build([try record("2026-05-11", workouts: [Planned(minutes: 38)])])
        var state = AgentFilesState()
        try state.loadWeek(
            ISOWeek(name: "2026-W20")!,
            json: output.files.first { $0.path == "weekly/2026-W20.json" }?.data,
            markdown: output.files.first { $0.path == "weekly/2026-W20.md" }?.data
        )
        XCTAssertEqual(state.weeks["2026-W20"], output.state.weeks["2026-W20"])

        var newer = AgentFilesState()
        try newer.loadWeek(ISOWeek(name: "2026-W20")!, json: Data("""
        {"schema_version": "1.7", "week": "2026-W20", "generated_at": "2026-05-12T00:59:59Z", "days": ["2026-05-11", "2026-06-01", 5],
         "mood": {"mean": 3}, "workouts": [{"date": "2026-05-11", "type": "outdoor_run", "duration_minutes": 38, "distance_km": 5.5, "effort": 6}]}
        """.utf8), markdown: nil)
        XCTAssertEqual(newer.weeks["2026-W20"], output.state.weeks["2026-W20"])
    }

    func testWeekFileWithWorkoutsThisVersionCannotReadIsNotUsedAsASource() throws {
        var state = AgentFilesState()
        try state.loadWeek(ISOWeek(name: "2026-W20")!, json: Data("""
        {"schema_version": "1.0", "week": "2026-W20", "days": ["2026-05-11"], "workouts": [{"date": "2026-05-11"}]}
        """.utf8), markdown: nil)
        XCTAssertEqual(state.weeks["2026-W20"]?.days, [])
    }

    // MARK: - Markdown

    func testMarkdownIsShortPlainAndCarriesTheMarker() throws {
        let output = build([
            try record("2026-05-11", steps: 1000, sleep: 420, workouts: [Planned(type: .outdoorRun, minutes: 38, km: 6.2)]),
            try record("2026-05-12", steps: 2000, generatedAt: "2026-05-12T12:00:00Z")
        ])
        XCTAssertEqual(text("weekly/2026-W20.md", in: output), """
        <!-- pulsecommit:weekly -->
        # Week 2026-W20: 2026-05-11 to 2026-05-17

        Days with data: 2 of 7. Missing: 2026-05-13, 2026-05-14, 2026-05-15, 2026-05-16, 2026-05-17. Not final, in the means as exported: 2026-05-12.

        | Metric | Mean | Min | Max | Days |
        |---|---|---|---|---|
        | steps_count | 1500 | 1000 | 2000 | 2 |
        | sleep_min | 420 | 420 | 420 | 1 |
        | sleep_deep_min | 70 | 70 | 70 | 1 |

        Workouts: 1 (outdoor_run 1, 38 min, 6.2 km).

        - 2026-05-11 outdoor_run 38 min 6.2 km

        """)
    }

    func testMarkdownOfAWeekWithoutWorkouts() throws {
        let output = build(try ISOWeek(name: "2026-W20")!.days.map { try record($0) })
        let markdown = try XCTUnwrap(text("weekly/2026-W20.md", in: output))
        XCTAssertTrue(markdown.contains("Days with data: 7 of 7. Complete week."))
        XCTAssertTrue(markdown.hasSuffix("\nWorkouts: none listed.\n"))
    }

    func testMarkdownStaysSmallWithEveryMetricAndManyWorkouts() throws {
        func full(_ day: String, _ offset: Int, workouts: [Planned]) throws -> AgentDayRecord {
            var snap = Self.snapshot(day, steps: 12_345 + offset, workouts: workouts)
            snap.summaries["active_energy"] = SummaryFragment(metrics: ["total": .int(612 + offset)], unit: "kcal")
            snap.summaries["basal_energy"] = SummaryFragment(metrics: ["total": .int(1712 + offset)], unit: "kcal")
            snap.summaries["nutrition"] = SummaryFragment(metrics: ["energy_kcal": .int(2140 + offset)], unit: "mixed")
            snap.summaries["distance_walking_running"] = SummaryFragment(metrics: ["total": .double(10.41 + Double(offset))], unit: "km")
            snap.summaries["activity_rings"] = SummaryFragment(metrics: ["exercise_minutes": .int(45 + offset), "stand_hours": .double(1.6)], unit: "mixed")
            snap.summaries["time_in_daylight"] = SummaryFragment(metrics: ["total": .int(95 + offset)], unit: "min")
            snap.summaries["sleep"] = SummaryFragment(metrics: [
                "duration_minutes": .int(448 + offset), "stage_deep": .int(75), "stage_core": .int(298), "stage_rem": .int(75 + offset), "stage_awake": .int(17)
            ], unit: "min")
            snap.summaries["resting_heart_rate"] = SummaryFragment(metrics: ["value": .int(53 + offset)], unit: "bpm")
            snap.summaries["hrv_sdnn"] = SummaryFragment(metrics: ["avg": .double(44.5 + Double(offset))], unit: "ms")
            snap.summaries["respiratory_rate"] = SummaryFragment(metrics: ["sleep_avg": .double(14.1)], unit: "breaths/min")
            snap.summaries["body_mass"] = SummaryFragment(metrics: ["value": .double(78.45)], unit: "kg")
            snap.summaries["vo2_max"] = SummaryFragment(metrics: ["value": .double(44.6)], unit: "ml/kg·min")
            return try AgentDayRecord(snapshot: snap)
        }
        let previous = build(try ISOWeek(name: "2026-W19")!.days.enumerated().map { try full($1, $0 * 3, workouts: []) })
        let typical = build(try ISOWeek(name: "2026-W20")!.days.enumerated().map { index, day in
            try full(day, index, workouts: index % 2 == 0 ? [Planned(type: .outdoorRun, minutes: 38, km: 6.21)] : [])
        }, state: previous.state)
        let typicalSize = try XCTUnwrap(typical.files.first { $0.path == "weekly/2026-W20.md" }).data.count
        XCTAssertLessThan(typicalSize, 1500, "all 18 metrics with a change, 4 workouts")

        let busy = build(try ISOWeek(name: "2026-W20")!.days.enumerated().map { index, day in
            try full(day, index, workouts: [
                Planned(type: .traditionalStrengthTraining, minutes: 61, km: nil),
                Planned(type: .outdoorRun, minutes: 38, km: 6.21),
                Planned(type: .indoorCycling, minutes: 45, km: 21.75)
            ])
        }, state: previous.state)
        let markdown = try XCTUnwrap(text("weekly/2026-W20.md", in: busy))
        XCTAssertLessThan(markdown.utf8.count, 2000, "21 workouts: the list stops at \(WeeklyDigestFile.markdownWorkoutLimit)")
        XCTAssertTrue(markdown.contains("- 13 more in 2026-W20.json"))
        XCTAssertEqual(markdown.components(separatedBy: "\n- 2026-05-").count - 1, 8)
        XCTAssertEqual(((try json("2026-W20", in: busy))["workouts"] as? [Any])?.count, 21)
    }
}
