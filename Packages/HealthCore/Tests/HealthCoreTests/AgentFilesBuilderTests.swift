import XCTest
@testable import HealthCore

final class AgentFilesBuilderTests: XCTestCase {
    private func snapshot(
        day: String,
        generatedAt: String? = nil,
        timezone: String = "UTC",
        steps: Int? = 4000,
        workouts: Int = 0
    ) -> DailySnapshot {
        var snap = DailySnapshot(
            date: SampleFixtures.iso("\(day)T00:00:00Z"),
            timezone: timezone,
            generatedAt: SampleFixtures.iso(generatedAt ?? "\(day)T23:59:59Z").addingTimeInterval(generatedAt == nil ? 3600 : 0),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        if let steps {
            snap.summaries["steps"] = SummaryFragment(metrics: ["total": .int(steps)], unit: "count")
        }
        if workouts > 0 {
            snap.summaries["workouts"] = SummaryFragment(metrics: ["count": .int(workouts)], unit: "workouts")
            snap.workouts = (0..<workouts).map { index in
                WorkoutDTO(
                    id: "w\(index)",
                    type: .outdoorRun,
                    startDate: SampleFixtures.iso("\(day)T07:00:00Z"),
                    endDate: SampleFixtures.iso("\(day)T07:30:00Z"),
                    durationMinutes: 30,
                    distanceKm: nil,
                    activeEnergyKcal: nil,
                    avgHeartRate: nil,
                    maxHeartRate: nil,
                    route: []
                )
            }
        }
        return snap
    }

    private func file(_ name: String, in output: AgentFilesBuilder.Output) -> String? {
        output.files.first { $0.path == name }.map { String(decoding: $0.data, as: UTF8.self) }
    }

    private func json(_ name: String, in output: AgentFilesBuilder.Output) throws -> [String: Any] {
        let data = try XCTUnwrap(output.files.first { $0.path == name }?.data)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func existing(from output: AgentFilesBuilder.Output, dayFolders: [String]) -> AgentFilesExisting {
        AgentFilesExisting(
            index: output.files.first { $0.path == AgentFileName.index }?.data,
            dailyCSV: output.files.first { $0.path == AgentFileName.dailyCSV }?.data,
            readme: output.files.first { $0.path == AgentFileName.readme }?.data,
            dayFolders: dayFolders
        )
    }

    func testFirstExportWritesFourRootFiles() throws {
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14", workouts: 1), state: AgentFilesState())

        XCTAssertEqual(output.files.map(\.path), ["latest.json", "index.json", "daily.csv", "README.md"])

        let latest = try json("latest.json", in: output)
        XCTAssertEqual(latest["schema_version"] as? String, "1.0")
        XCTAssertEqual(latest["date"] as? String, "2026-05-14")
        XCTAssertEqual(latest["path"] as? String, "2026-05-14/summary.json")
        XCTAssertEqual(latest["generated_at"] as? String, "2026-05-15T00:59:59Z")
        let summary = try XCTUnwrap(latest["summary"] as? [String: Any])
        XCTAssertEqual(summary["date"] as? String, "2026-05-14")
        XCTAssertNotNil(summary["metrics"])

        let index = try json("index.json", in: output)
        XCTAssertEqual(index["schema_version"] as? String, "1.0")
        XCTAssertEqual(index["generated_at"] as? String, "2026-05-15T00:59:59Z")
        let days = try XCTUnwrap(index["days"] as? [[String: Any]])
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days[0]["date"] as? String, "2026-05-14")
        XCTAssertEqual(days[0]["partial"] as? Bool, false)
        XCTAssertEqual(days[0]["categories"] as? [String], ["steps", "workouts"])
        XCTAssertEqual(days[0]["workouts"] as? Int, 1)
    }

    func testLatestSummaryMatchesSummaryJSONBytes() throws {
        let snap = snapshot(day: "2026-05-14", workouts: 1)
        let output = try AgentFilesBuilder().build(snapshot: snap, state: AgentFilesState())
        let latest = try json("latest.json", in: output)
        let embedded = try XCTUnwrap(latest["summary"] as? NSDictionary)
        let standalone = try XCTUnwrap(
            JSONSerialization.jsonObject(with: SummaryJSONSerializer().serialize(snap)) as? NSDictionary
        )
        XCTAssertEqual(embedded, standalone)
    }

    func testCSVHasFixedHeaderCRLFAndEmptyCellsForMissingData() throws {
        var snap = snapshot(day: "2026-05-14", workouts: 2)
        snap.summaries["distance_walking_running"] = SummaryFragment(metrics: ["total": .double(3.13)], unit: "km")
        snap.summaries["vo2_max"] = SummaryFragment(
            metrics: ["latest_value": .double(45.1), "latest_age_days": .int(4)],
            unit: "ml/kg·min"
        )
        snap.summaries["body_mass"] = SummaryFragment(metrics: ["value": .double(78.0)], unit: "kg")
        let output = try AgentFilesBuilder().build(snapshot: snap, state: AgentFilesState())
        let csv = try XCTUnwrap(file("daily.csv", in: output))

        XCTAssertEqual(
            csv,
            "date,partial,steps_count,active_energy_kcal,resting_energy_kcal,distance_km,exercise_min,stand_hours,"
            + "sleep_min,sleep_deep_min,sleep_core_min,sleep_rem_min,sleep_awake_min,resting_hr_bpm,hrv_sdnn_ms,"
            + "respiratory_rate_breaths_per_min,weight_kg,vo2_max_ml_per_kg_min,workouts_count,workouts_min\r\n"
            + "2026-05-14,false,4000,,,3.13,,,,,,,,,,,78,,2,60\r\n"
        )
    }

    func testMissingStepsIsEmptyNeverZero() throws {
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14", steps: nil), state: AgentFilesState())
        let csv = try XCTUnwrap(file("daily.csv", in: output))
        XCTAssertTrue(csv.hasSuffix("2026-05-14,false,,,,,,,,,,,,,,,,,,\r\n"))
    }

    func testCellFormattingUsesDotAndNoExponent() {
        XCTAssertEqual(DailyCSVFile.cell(.double(0.4)), "0.4")
        XCTAssertEqual(DailyCSVFile.cell(.double(45.0)), "45")
        XCTAssertEqual(DailyCSVFile.cell(.double(0.00001)), "0.00001")
        XCTAssertEqual(DailyCSVFile.cell(.double(.nan)), "")
        XCTAssertEqual(DailyCSVFile.cell(.string("x")), "")
    }

    func testPartialDayIsFlaggedLikeTheMCPServer() throws {
        let berlin = DailySnapshot(
            date: SampleFixtures.iso("2026-05-13T22:00:00Z"),
            timezone: "Europe/Berlin",
            generatedAt: SampleFixtures.iso("2026-05-14T21:59:59Z"),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        XCTAssertTrue(AgentDay.isPartial(berlin))
        let complete = DailySnapshot(
            date: SampleFixtures.iso("2026-05-13T22:00:00Z"),
            timezone: "Europe/Berlin",
            generatedAt: SampleFixtures.iso("2026-05-14T22:00:00Z"),
            deviceName: "Fixture iPhone",
            appVersion: "1.2.0"
        )
        XCTAssertFalse(AgentDay.isPartial(complete))
        let output = try AgentFilesBuilder().build(snapshot: berlin, state: AgentFilesState())
        XCTAssertTrue(try XCTUnwrap(file("daily.csv", in: output)).contains("2026-05-14,true,"))
        XCTAssertTrue(try XCTUnwrap(file("index.json", in: output)).contains("\"partial\":true"))
    }

    func testMergeReplacesExportedDayKeepsOthersAndSorts() throws {
        let builder = AgentFilesBuilder()
        let first = try builder.build(snapshot: snapshot(day: "2026-05-14", steps: 100), state: AgentFilesState())
        let second = try builder.build(snapshot: snapshot(day: "2026-05-12", steps: 200), state: first.state)
        let third = try builder.build(snapshot: snapshot(day: "2026-05-14", steps: 300), state: second.state)

        let csv = try XCTUnwrap(file("daily.csv", in: third))
        let rows = csv.components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
        XCTAssertEqual(rows.map { String($0.prefix(21)) }, ["2026-05-12,false,200,", "2026-05-14,false,300,"])

        let days = try XCTUnwrap(try json("index.json", in: third)["days"] as? [[String: Any]])
        XCTAssertEqual(days.map { $0["date"] as? String }, ["2026-05-12", "2026-05-14"])
    }

    func testReRunFromRepositoryBytesGivesSameBytes() throws {
        let builder = AgentFilesBuilder()
        let dayOne = try builder.build(snapshot: snapshot(day: "2026-05-13"), state: AgentFilesState())
        let snap = snapshot(day: "2026-05-14", workouts: 1)
        let run = try builder.build(snapshot: snap, state: dayOne.state)

        let reloaded = AgentFilesState.load(existing(from: run, dayFolders: ["2026-05-13", "2026-05-14"]))
        XCTAssertEqual(reloaded.notices, [])
        let rerun = try builder.build(snapshot: snap, state: reloaded.state)

        XCTAssertEqual(rerun.files, run.files)
    }

    func testLatestNeverMovesBackwards() throws {
        let builder = AgentFilesBuilder()
        let newest = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: AgentFilesState())
        let older = try builder.build(snapshot: snapshot(day: "2026-05-10"), state: newest.state)
        XCTAssertNil(file("latest.json", in: older))
        XCTAssertNotNil(file("index.json", in: older))

        let same = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: older.state)
        XCTAssertNotNil(file("latest.json", in: same))
    }

    func testLatestRespectsDayFoldersMissingFromTheIndex() throws {
        let loaded = AgentFilesState.load(AgentFilesExisting(dayFolders: ["2026-05-20", "notes", "2026-05-2x"]))
        XCTAssertEqual(loaded.notices, [])
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        XCTAssertNil(file("latest.json", in: output))
        XCTAssertTrue(try XCTUnwrap(file("README.md", in: output)).contains("2026-05-14 to 2026-05-20"))
    }

    func testForeignIndexAndCSVAreReplacedWithNotices() throws {
        let loaded = AgentFilesState.load(AgentFilesExisting(
            index: Data("[1,2,3]".utf8),
            dailyCSV: Data("date,mood\r\n2026-05-01,ok\r\n".utf8)
        ))
        XCTAssertEqual(loaded.notices.count, 2)
        XCTAssertTrue(loaded.notices[0].hasPrefix("index.json"))
        XCTAssertTrue(loaded.notices[1].hasPrefix("daily.csv"))

        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        let csv = try XCTUnwrap(file("daily.csv", in: output))
        XCTAssertFalse(csv.contains("mood"))
        XCTAssertEqual(csv.components(separatedBy: "\r\n").count, 3)
    }

    func testUnreadableFilesCountAsForeign() {
        let badUTF8 = Data([0xFF, 0xFE, 0x00])
        let loaded = AgentFilesState.load(AgentFilesExisting(index: badUTF8, dailyCSV: badUTF8))
        XCTAssertEqual(loaded.notices.count, 2)

        let duplicateRows = DailyCSVFile.header + "\r\n2026-05-01,false,,,,,,,,,,,,,,,,,,\r\n2026-05-01,false,,,,,,,,,,,,,,,,,,\r\n"
        XCTAssertNil(DailyCSVFile.parse(Data(duplicateRows.utf8)))
        let shortRow = DailyCSVFile.header + "\r\n2026-05-01,false\r\n"
        XCTAssertNil(DailyCSVFile.parse(Data(shortRow.utf8)))
        let newerMajor = "{\"schema_version\":\"2.0\",\"days\":[]}"
        XCTAssertNil(AgentIndexFile.parse(Data(newerMajor.utf8)))
    }

    func testCSVWithLFLineEndingsIsAccepted() throws {
        let text = DailyCSVFile.header + "\n2026-05-01,false,1,,,,,,,,,,,,,,,,,\n"
        let rows = try XCTUnwrap(DailyCSVFile.parse(Data(text.utf8)))
        XCTAssertEqual(rows["2026-05-01"], "2026-05-01,false,1,,,,,,,,,,,,,,,,,")
    }

    func testForeignReadmeIsLeftAloneWithNotice() throws {
        let loaded = AgentFilesState.load(AgentFilesExisting(readme: Data("# My notes\n".utf8)))
        XCTAssertEqual(loaded.notices.count, 1)
        XCTAssertTrue(loaded.notices[0].hasPrefix("README.md"))
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        XCTAssertNil(file("README.md", in: output))
        XCTAssertEqual(output.files.map(\.path), ["latest.json", "index.json", "daily.csv"])
    }

    func testOwnReadmeIsRewrittenWithSpanAndEveryColumn() throws {
        let builder = AgentFilesBuilder()
        let first = try builder.build(snapshot: snapshot(day: "2026-05-10"), state: AgentFilesState())
        let loaded = AgentFilesState.load(existing(from: first, dayFolders: ["2026-05-10"]))
        XCTAssertEqual(loaded.notices, [])
        let output = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        let readme = try XCTUnwrap(file("README.md", in: output))
        XCTAssertTrue(readme.hasPrefix(AgentReadme.marker + "\n# Pulse Commit export\n"))
        XCTAssertTrue(readme.contains("Days in this folder: 2026-05-10 to 2026-05-14."))
        for column in DailyCSVFile.columns {
            XCTAssertTrue(readme.contains("| `\(column.name)` |"), column.name)
        }
        XCTAssertLessThan(readme.utf8.count, 4096)
    }

    func testIndexHoldsOneCompactLinePerDay() throws {
        let builder = AgentFilesBuilder()
        let first = try builder.build(snapshot: snapshot(day: "2026-05-13"), state: AgentFilesState())
        let output = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: first.state)
        let index = try XCTUnwrap(file("index.json", in: output))
        XCTAssertEqual(index, """
        {
          "schema_version": "1.0",
          "generated_at": "2026-05-15T00:59:59Z",
          "days": [
            {"categories":["steps"],"date":"2026-05-13","partial":false,"workouts":0},
            {"categories":["steps"],"date":"2026-05-14","partial":false,"workouts":0}
          ]
        }

        """)
    }
}
