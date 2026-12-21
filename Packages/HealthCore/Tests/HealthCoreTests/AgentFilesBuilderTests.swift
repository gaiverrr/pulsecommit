import XCTest
@testable import HealthCore

final class AgentFilesBuilderTests: XCTestCase {
    static let header = "date,partial,steps_count,active_energy_kcal,resting_energy_kcal,energy_intake_kcal,"
        + "walk_run_distance_km,exercise_min,stand_time_h,daylight_min,sleep_min,sleep_deep_min,sleep_core_min,"
        + "sleep_rem_min,sleep_awake_min,resting_hr_bpm,hrv_sdnn_ms,respiratory_rate_breaths_per_min,weight_kg,"
        + "vo2_max_ml_per_kg_min,workouts_count,workouts_min"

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
            generatedAt: generatedAt.map(SampleFixtures.iso) ?? SampleFixtures.iso("\(day)T23:59:59Z").addingTimeInterval(3600),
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
            latest: output.files.first { $0.path == AgentFileName.latest }?.data,
            readme: output.files.first { $0.path == AgentFileName.readme }?.data,
            dayFolders: dayFolders
        )
    }

    private func emptyRow(_ day: String, _ leading: String = "false,4000") -> String {
        let used = 1 + leading.split(separator: ",", omittingEmptySubsequences: false).count
        return day + "," + leading + String(repeating: ",", count: DailyCSVFile.columns.count - used)
    }

    private func assertStops(_ existing: AgentFilesExisting, _ expected: AgentFilesError, line: UInt = #line) {
        XCTAssertThrowsError(try AgentFilesState.load(existing), line: line) { error in
            XCTAssertEqual(error as? AgentFilesError, expected, line: line)
        }
    }

    // MARK: - Content

    func testFirstExportWritesFourRootFilesAndTheWeek() throws {
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14", workouts: 1), state: AgentFilesState())

        XCTAssertEqual(output.files.map(\.path), ["latest.json", "index.json", "daily.csv", "README.md", "weekly/2026-W20.json", "weekly/2026-W20.md"])
        XCTAssertEqual(output.deletions, [])

        let latest = try json("latest.json", in: output)
        XCTAssertEqual(Set(latest.keys), ["schema_version", "date", "partial", "path", "generated_at", "summary"])
        XCTAssertEqual(latest["schema_version"] as? String, "1.0")
        XCTAssertEqual(latest["date"] as? String, "2026-05-14")
        XCTAssertEqual(latest["partial"] as? Bool, false)
        XCTAssertEqual(latest["path"] as? String, "2026-05-14/summary.json")
        XCTAssertEqual(latest["generated_at"] as? String, "2026-05-15T00:59:59Z")

        let index = try json("index.json", in: output)
        XCTAssertEqual(index["schema_version"] as? String, "1.0")
        XCTAssertEqual(index["generated_at"] as? String, "2026-05-15T00:59:59Z")
        let days = try XCTUnwrap(index["days"] as? [[String: Any]])
        XCTAssertEqual(days.count, 1)
        XCTAssertEqual(days[0]["date"] as? String, "2026-05-14")
        XCTAssertEqual(days[0]["timezone"] as? String, "UTC")
        XCTAssertEqual(days[0]["partial"] as? Bool, false)
        XCTAssertEqual(days[0]["categories"] as? [String], ["steps", "workouts"])
        XCTAssertEqual(days[0]["workouts"] as? Int, 1)
    }

    func testLatestEmbedsTheSummaryJSONBytesAndMatchesTheEncoderLayout() throws {
        var snap = snapshot(day: "2026-05-14", workouts: 1)
        snap.summaries["distance_walking_running"] = SummaryFragment(metrics: ["total": .double(3.13)], unit: "km")
        let summary = try SummaryJSONSerializer().serialize(snap)
        let output = try AgentFilesBuilder().build(snapshot: snap, state: AgentFilesState())
        let latestData = try XCTUnwrap(output.files.first { $0.path == "latest.json" }?.data)

        let embedded = try XCTUnwrap(try json("latest.json", in: output)["summary"] as? NSDictionary)
        XCTAssertEqual(embedded, try XCTUnwrap(JSONSerialization.jsonObject(with: summary) as? NSDictionary))

        let reference = try JSONSerialization.data(
            withJSONObject: try JSONSerialization.jsonObject(with: latestData),
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        XCTAssertEqual(
            String(decoding: latestData, as: UTF8.self).components(separatedBy: "\n").count,
            String(decoding: reference, as: UTF8.self).components(separatedBy: "\n").count
        )
        let text = String(decoding: latestData, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("{\n  \"date\" : \"2026-05-14\",\n  \"generated_at\" : "))
        XCTAssertTrue(text.contains("\n  \"summary\" : {\n    \"app_version\" : \"1.2.0\",\n"))
        XCTAssertTrue(text.hasSuffix("\n  }\n}"))
    }

    func testRecordFromSummaryJSONEqualsRecordFromSnapshot() throws {
        var snap = snapshot(day: "2026-05-14", generatedAt: "2026-05-14T16:30:00Z", timezone: "Europe/Berlin", workouts: 2)
        snap.summaries["body_mass"] = SummaryFragment(metrics: ["value": .double(78.0), "measured_at": .string("2026-05-14T05:02:00Z")], unit: "kg")
        snap.summaries["activity_rings"] = SummaryFragment(metrics: ["stand_hours": .double(0.4), "exercise_minutes": .int(15)], unit: "mixed")
        let fromSnapshot = try AgentDayRecord(snapshot: snap)
        let fromBytes = try AgentDayRecord(summaryJSON: try SummaryJSONSerializer().serialize(snap))
        XCTAssertEqual(fromSnapshot, fromBytes)
        XCTAssertThrowsError(try AgentDayRecord(summaryJSON: Data("{}".utf8)))
    }

    func testCSVHasFrozenHeaderCRLFAndEmptyCellsForMissingData() throws {
        XCTAssertEqual(DailyCSVFile.header, Self.header)
        XCTAssertEqual(DailyCSVFile.columns.count, 22)
        XCTAssertTrue(DailyCSVFile.header.allSatisfy { $0.isASCII })

        var snap = snapshot(day: "2026-05-14", workouts: 2)
        snap.summaries["distance_walking_running"] = SummaryFragment(metrics: ["total": .double(3.13)], unit: "km")
        snap.summaries["nutrition"] = SummaryFragment(metrics: ["energy_kcal": .int(1940), "protein_g": .int(104)], unit: "mixed")
        snap.summaries["time_in_daylight"] = SummaryFragment(metrics: ["total": .int(35)], unit: "min")
        snap.summaries["activity_rings"] = SummaryFragment(metrics: ["stand_hours": .double(0.4), "exercise_minutes": .int(15)], unit: "mixed")
        snap.summaries["vo2_max"] = SummaryFragment(
            metrics: ["latest_value": .double(45.1), "latest_age_days": .int(4)],
            unit: "ml/kg·min"
        )
        snap.summaries["body_mass"] = SummaryFragment(metrics: ["value": .double(78.0)], unit: "kg")
        let output = try AgentFilesBuilder().build(snapshot: snap, state: AgentFilesState())

        XCTAssertEqual(
            file("daily.csv", in: output),
            Self.header + "\r\n" + "2026-05-14,false,4000,,,1940,3.13,15,0.4,35,,,,,,,,,78,,2,60\r\n"
        )
    }

    func testMissingStepsIsEmptyNeverZero() throws {
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14", steps: nil), state: AgentFilesState())
        XCTAssertTrue(try XCTUnwrap(file("daily.csv", in: output)).hasSuffix("\r\n" + emptyRow("2026-05-14", "false") + "\r\n"))
    }

    func testCellFormattingUsesDotAndNoExponent() {
        XCTAssertEqual(DailyCSVFile.cell(.double(0.4)), "0.4")
        XCTAssertEqual(DailyCSVFile.cell(.double(45.0)), "45")
        XCTAssertEqual(DailyCSVFile.cell(.double(-0.0)), "0")
        XCTAssertEqual(DailyCSVFile.cell(.double(0.00001)), "0.00001")
        XCTAssertEqual(DailyCSVFile.cell(.double(1e15)), "1000000000000000")
        XCTAssertEqual(DailyCSVFile.cell(.double(-1e-12)), "0")
        XCTAssertEqual(DailyCSVFile.cell(.double(.nan)), "")
        XCTAssertEqual(DailyCSVFile.cell(.string("x")), "")
    }

    func testPartialDayIsFlaggedLikeTheMCPServerInAllThreeFiles() throws {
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
        XCTAssertFalse(try XCTUnwrap(try json("latest.json", in: try AgentFilesBuilder().build(snapshot: complete, state: AgentFilesState()))["partial"] as? Bool))

        let output = try AgentFilesBuilder().build(snapshot: berlin, state: AgentFilesState())
        XCTAssertTrue(try XCTUnwrap(file("daily.csv", in: output)).contains("2026-05-14,true,"))
        XCTAssertTrue(try XCTUnwrap(file("index.json", in: output)).contains("\"partial\":true,\"timezone\":\"Europe/Berlin\""))
        XCTAssertEqual(try json("latest.json", in: output)["partial"] as? Bool, true)
    }

    func testIndexHoldsOneCompactLinePerDay() throws {
        let builder = AgentFilesBuilder()
        let first = try builder.build(snapshot: snapshot(day: "2026-05-13"), state: AgentFilesState())
        let output = try builder.build(snapshot: snapshot(day: "2026-05-14", timezone: "Asia/Tokyo"), state: first.state)
        XCTAssertEqual(file("index.json", in: output), """
        {
          "schema_version": "1.0",
          "generated_at": "2026-05-15T00:59:59Z",
          "days": [
            {"categories":["steps"],"date":"2026-05-13","partial":false,"timezone":"UTC","workouts":0},
            {"categories":["steps"],"date":"2026-05-14","partial":false,"timezone":"Asia/Tokyo","workouts":0}
          ]
        }

        """)
    }

    // MARK: - Merge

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

    func testTheLastRecordOfADateWinsInEveryFile() throws {
        let old = try AgentDayRecord(snapshot: snapshot(day: "2026-05-13", steps: 111))
        let fresh = try AgentDayRecord(snapshot: snapshot(day: "2026-05-13", steps: 999))
        let output = AgentFilesBuilder().build(records: [old, fresh], state: AgentFilesState())
        XCTAssertTrue(try XCTUnwrap(file("daily.csv", in: output)).contains("2026-05-13,false,999,"))
        XCTAssertTrue(try XCTUnwrap(file("latest.json", in: output)).contains("\"total\" : 999"))
    }

    func testInvalidSummaryHasAReadableText() {
        XCTAssertThrowsError(try AgentDayRecord(summaryJSON: Data("{}".utf8))) { error in
            XCTAssertEqual(error.localizedDescription, "Agent files: this day's summary.json could not be read back. This day was not committed. Turn Agent files off to export without them.")
        }
    }

    func testSeveralRecordsInOneBuild() throws {
        let records = try ["2026-05-13", "2026-05-11", "2026-05-12"].map { try AgentDayRecord(snapshot: snapshot(day: $0)) }
        let output = AgentFilesBuilder().build(records: records, state: AgentFilesState())
        XCTAssertEqual(output.state.csvRows.keys.sorted(), ["2026-05-11", "2026-05-12", "2026-05-13"])
        XCTAssertEqual(try json("latest.json", in: output)["date"] as? String, "2026-05-13")
        XCTAssertEqual(try json("index.json", in: output)["generated_at"] as? String, "2026-05-14T00:59:59Z")
    }

    func testReRunFromRepositoryBytesGivesSameBytes() throws {
        let builder = AgentFilesBuilder()
        let dayOne = try builder.build(snapshot: snapshot(day: "2026-05-13"), state: AgentFilesState())
        let snap = snapshot(day: "2026-05-14", timezone: "Europe/Berlin", workouts: 1)
        let run = try builder.build(snapshot: snap, state: dayOne.state)

        let reloaded = try AgentFilesState.load(existing(from: run, dayFolders: ["2026-05-13", "2026-05-14"]))
        XCTAssertEqual(reloaded.notices, [])
        let rerun = try builder.build(snapshot: snap, state: reloaded.state)
        XCTAssertEqual(rerun.files, run.files)
        XCTAssertEqual(rerun.deletions, [])
    }

    // MARK: - latest.json

    func testLatestNeverMovesBackwards() throws {
        let builder = AgentFilesBuilder()
        let newest = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: AgentFilesState())
        let older = try builder.build(snapshot: snapshot(day: "2026-05-10"), state: newest.state)
        XCTAssertNil(file("latest.json", in: older))
        XCTAssertEqual(older.deletions, [])
        XCTAssertNotNil(file("index.json", in: older))

        let same = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: older.state)
        XCTAssertNotNil(file("latest.json", in: same))
    }

    func testLatestRespectsDayFoldersMissingFromTheIndex() throws {
        let loaded = try AgentFilesState.load(AgentFilesExisting(dayFolders: ["2026-05-20", "notes", "2026-05-2x", "9999-99-99", "2026-02-30"]))
        XCTAssertEqual(loaded.state.dayFolders, ["2026-05-20"])
        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        XCTAssertNil(file("latest.json", in: output))
        XCTAssertEqual(output.deletions, [])
        let readme = try XCTUnwrap(file("README.md", in: output))
        XCTAssertTrue(readme.contains("Day folders: 2, first 2026-05-14, last 2026-05-20. Listed in index.json: 1, in daily.csv: 1."))
    }

    func testStaleLatestIsDeletedWhenAnOlderDayIsExported() throws {
        let builder = AgentFilesBuilder()
        let may10 = try builder.build(snapshot: snapshot(day: "2026-05-10"), state: AgentFilesState())
        var existing = existing(from: may10, dayFolders: ["2026-05-10", "2026-05-15", "2026-05-20"])
        let loaded = try AgentFilesState.load(existing)
        XCTAssertEqual(loaded.state.latestDate, "2026-05-10")

        let output = try builder.build(snapshot: snapshot(day: "2026-05-15"), state: loaded.state)
        XCTAssertNil(file("latest.json", in: output))
        XCTAssertEqual(output.deletions, ["latest.json"])
        XCTAssertNil(output.state.latestDate)

        existing.dayFolders = ["2026-05-10"]
        let current = try AgentFilesState.load(existing)
        let older = try builder.build(snapshot: snapshot(day: "2026-05-09"), state: current.state)
        XCTAssertEqual(older.deletions, [], "latest.json that names the newest folder stays")
    }

    // MARK: - Files from another version

    func testSupersetCSVHeaderIsKeptAndThisDayGetsEmptyCellsForUnknownColumns() throws {
        let header = Self.header + ",mood_score,notes"
        let old = emptyRow("2026-05-01", "false,1") + ",7,\"quiet, slow\""
        let csv = Data((header + "\r\n" + old + "\r\n").utf8)
        let loaded = try AgentFilesState.load(AgentFilesExisting(dailyCSV: csv))
        XCTAssertEqual(loaded.notices, [])

        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        XCTAssertEqual(
            file("daily.csv", in: output),
            header + "\r\n" + old + "\r\n" + emptyRow("2026-05-14") + ",,\r\n"
        )
    }

    func testHeaderMustMatchOnAFieldBoundary() {
        assertStops(AgentFilesExisting(dailyCSV: Data((Self.header + "_x\r\n").utf8)), .foreignFile(name: "daily.csv"))
        assertStops(AgentFilesExisting(dailyCSV: Data("date,partial,steps_count\r\n".utf8)), .foreignFile(name: "daily.csv"))
    }

    func testUnknownIndexKeysAndNewerMinorVersionSurvive() throws {
        let index = """
        {
          "schema_version": "1.10",
          "generated_at": "2026-05-02T01:00:00Z",
          "first_date": "2026-05-01",
          "days": [
            {"categories":["steps"],"date":"2026-05-01","extra":{"note":"a/b","n":[1,2]},"partial":false,"timezone":"Europe/Berlin","workouts":0,"zz":true}
          ]
        }

        """
        let loaded = try AgentFilesState.load(AgentFilesExisting(index: Data(index.utf8)))
        XCTAssertEqual(loaded.notices, [])
        XCTAssertEqual(loaded.state.indexSchemaVersion, "1.10")

        let snap = snapshot(day: "2026-05-14")
        let output = try AgentFilesBuilder().build(snapshot: snap, state: loaded.state)
        let text = try XCTUnwrap(file("index.json", in: output))
        XCTAssertTrue(text.contains("\"schema_version\": \"1.10\""))
        XCTAssertTrue(text.contains("    {\"categories\":[\"steps\"],\"date\":\"2026-05-01\",\"extra\":{\"n\":[1,2],\"note\":\"a/b\"},\"partial\":false,\"timezone\":\"Europe/Berlin\",\"workouts\":0,\"zz\":true},\n"))

        let reloaded = try AgentFilesState.load(AgentFilesExisting(index: Data(text.utf8)))
        let again = try AgentFilesBuilder().build(snapshot: snap, state: reloaded.state)
        XCTAssertEqual(file("index.json", in: again), text)
    }

    func testMinorVersionsCompareAsNumbersAndNeverGoDown() throws {
        XCTAssertEqual(try AgentSchemaVersion.check("1.0", file: "index.json"), "1.0")
        XCTAssertEqual(try AgentSchemaVersion.check("1.9", file: "index.json"), "1.9")
        XCTAssertEqual(try AgentSchemaVersion.check("1.10", file: "index.json"), "1.10")
    }

    func testAnotherMajorVersionStopsTheRun() {
        let index = Data("{\"schema_version\":\"2.0\",\"days\":[]}".utf8)
        assertStops(AgentFilesExisting(index: index), .unsupportedVersion(name: "index.json", version: "2.0"))
        let latest = Data("{\"schema_version\":\"2.1\",\"date\":\"2026-05-01\",\"summary\":{}}".utf8)
        assertStops(AgentFilesExisting(latest: latest), .unsupportedVersion(name: "latest.json", version: "2.1"))
        XCTAssertTrue(AgentFilesError.unsupportedVersion(name: "index.json", version: "2.0").localizedDescription.contains("schema 2.0"))
    }

    // MARK: - Damaged rows in our own file

    func testShortRowBlankLineAndQuotedRowAreKeptOrSkippedWithoutCostingOtherRows() throws {
        let good = emptyRow("2026-05-01", "false,1")
        let short = "2026-05-02,false"
        let quoted = emptyRow("2026-05-03", "false,\"3\"")
        let text = Self.header + "\r\n" + good + "\r\n\r\n" + short + "\r\n" + quoted + "\r\n"
        let loaded = try AgentFilesState.load(AgentFilesExisting(dailyCSV: Data(text.utf8)))
        XCTAssertEqual(loaded.notices, [])
        XCTAssertEqual(loaded.state.csvRows, ["2026-05-01": good, "2026-05-02": short, "2026-05-03": quoted])

        let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        XCTAssertEqual(
            file("daily.csv", in: output),
            [Self.header, good, short, quoted, emptyRow("2026-05-14"), ""].joined(separator: "\r\n")
        )
    }

    func testRowsWithoutAValidDateAreLeftOutWithANotice() throws {
        let good = emptyRow("2026-05-01", "false,1")
        let text = [Self.header, good, emptyRow("5/2/2026", "false,2"), good, emptyRow("2026-02-30", "false,3"), ""].joined(separator: "\n")
        let loaded = try AgentFilesState.load(AgentFilesExisting(dailyCSV: Data(text.utf8)))
        XCTAssertEqual(loaded.state.csvRows, ["2026-05-01": good])
        XCTAssertEqual(loaded.notices, [
            "daily.csv: 3 rows with a missing, invalid or repeated date were left out. The other days were kept. The file as it was is in the repository history."
        ])
    }

    func testIndexEntriesWithoutAValidDateAreLeftOutWithANotice() throws {
        let index = "{\"schema_version\":\"1.0\",\"days\":[{\"date\":\"2026-05-01\"},{\"date\":\"soon\"},7]}"
        let loaded = try AgentFilesState.load(AgentFilesExisting(index: Data(index.utf8)))
        XCTAssertEqual(loaded.state.indexEntries, ["2026-05-01": "{\"date\":\"2026-05-01\"}"])
        XCTAssertEqual(loaded.notices, [
            "index.json: 2 day entries with a missing, invalid or repeated date were left out. The other days were kept. The file as it was is in the repository history."
        ])
    }

    func testAFileWithOurHeaderButNoValidRowStopsTheRun() {
        let resaved = [Self.header, emptyRow("5/1/2026", "FALSE,1"), emptyRow("5/2/2026", "FALSE,2"), ""].joined(separator: "\r\n")
        assertStops(AgentFilesExisting(dailyCSV: Data(resaved.utf8)), .foreignFile(name: "daily.csv"))
        let index = Data("{\"schema_version\":\"1.0\",\"days\":[{\"day\":1}]}".utf8)
        assertStops(AgentFilesExisting(index: index), .foreignFile(name: "index.json"))
    }

    func testHeaderOnlyFilesAndBOMAndLFAreAccepted() throws {
        let headerOnly = try AgentFilesState.load(AgentFilesExisting(
            index: Data("{\"schema_version\":\"1.0\",\"days\":[]}".utf8),
            dailyCSV: Data((Self.header + "\r\n").utf8)
        ))
        XCTAssertEqual(headerOnly.notices, [])
        let row = emptyRow("2026-05-01", "false,1")
        let bom = try DailyCSVFile.parse(Data(("\u{FEFF}" + Self.header + "\n" + row + "\n").utf8))
        XCTAssertEqual(bom.rows, ["2026-05-01": row])
        XCTAssertEqual(bom.header, Self.header)
    }

    // MARK: - Foreign files

    func testForeignFilesStopTheRunAndNameTheFileAndTheWaysOut() {
        assertStops(AgentFilesExisting(index: Data("[1,2,3]".utf8)), .foreignFile(name: "index.json"))
        assertStops(AgentFilesExisting(index: Data("{\"name\":\"something else\"}".utf8)), .foreignFile(name: "index.json"))
        assertStops(AgentFilesExisting(index: Data("{\"days\":[]}".utf8)), .foreignFile(name: "index.json"))
        assertStops(AgentFilesExisting(dailyCSV: Data("date,mood\r\n2026-05-01,ok\r\n".utf8)), .foreignFile(name: "daily.csv"))
        assertStops(AgentFilesExisting(dailyCSV: Data()), .foreignFile(name: "daily.csv"))
        assertStops(AgentFilesExisting(dailyCSV: Data([0xFF, 0xFE, 0x00])), .foreignFile(name: "daily.csv"))
        assertStops(AgentFilesExisting(latest: Data("{\"version\":3}".utf8)), .foreignFile(name: "latest.json"))
        assertStops(AgentFilesExisting(latest: Data("{\"schema_version\":\"1.0\",\"date\":\"tomorrow\"}".utf8)), .foreignFile(name: "latest.json"))

        let message = AgentFilesError.foreignFile(name: "daily.csv").localizedDescription
        for part in ["daily.csv", "left unchanged", "not committed", "Move or rename it, change Subdir, or turn Agent files off in Destinations - GitHub."] {
            XCTAssertTrue(message.contains(part), part)
        }
        XCTAssertFalse(message.contains("reserved"))
        for name in ["weekly", "Weekly", "weekly/2026-W20.md"] {
            XCTAssertTrue(AgentFilesError.foreignFile(name: name).localizedDescription.contains("The weekly folder name is reserved for Agent files."), name)
        }
    }

    func testReadErrorTextsSayWhatWasNotCommittedAndWhatToDo() {
        for error in [AgentFilesError.readFailed(statusCode: 502), .listingTruncated, .undecodableBlob] {
            XCTAssertTrue(error.localizedDescription.contains("This day was not committed"))
            XCTAssertFalse(error.localizedDescription.contains("Nothing was committed"))
        }
        XCTAssertTrue(AgentFilesError.readFailed(statusCode: 502).localizedDescription.contains("turn Agent files off"))
    }

    // MARK: - README

    func testUserReadmeIsLeftAloneWithoutANotice() throws {
        for existing in [
            AgentFilesExisting(readme: Data("# My notes\n".utf8)),
            AgentFilesExisting(hasOtherReadme: true),
            AgentFilesExisting(readme: Data(AgentReadme.marker.utf8), hasOtherReadme: true)
        ] {
            let loaded = try AgentFilesState.load(existing)
            XCTAssertEqual(loaded.notices, [])
            let output = try AgentFilesBuilder().build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
            XCTAssertEqual(output.files.map(\.path), ["latest.json", "index.json", "daily.csv", "weekly/2026-W20.json", "weekly/2026-W20.md"])
        }
    }

    func testReadmeNamesAreMatchedOnTheBasename() {
        for name in ["README.md", "readme.md", "Readme.MD", "README", "readme.rst", "ReadMe.txt"] {
            XCTAssertTrue(AgentFileName.isReadme(name), name)
        }
        for name in ["readme-notes", "readmes", "my-readme.md", "index.json"] {
            XCTAssertFalse(AgentFileName.isReadme(name), name)
        }
    }

    func testOwnReadmeIsRewrittenWithCountsAndEveryColumn() throws {
        let builder = AgentFilesBuilder()
        let first = try builder.build(snapshot: snapshot(day: "2026-05-10"), state: AgentFilesState())
        let loaded = try AgentFilesState.load(existing(from: first, dayFolders: ["2026-05-08", "2026-05-10"]))
        let output = try builder.build(snapshot: snapshot(day: "2026-05-14"), state: loaded.state)
        let readme = try XCTUnwrap(file("README.md", in: output))

        XCTAssertTrue(readme.hasPrefix(AgentReadme.marker + "\n# Pulse Commit export\n"))
        XCTAssertTrue(readme.contains("Day folders: 3, first 2026-05-08, last 2026-05-14. Listed in index.json: 2, in daily.csv: 2."))
        XCTAssertTrue(readme.contains("delete the first line to keep your own edits"))
        XCTAssertTrue(readme.contains("## Read first"))
        XCTAssertTrue(readme.contains("workouts/<id>-<type-slug>.json"))
        XCTAssertTrue(readme.contains("with `_` replaced by `-`"))
        XCTAssertTrue(readme.contains("A day folder that is not listed is still valid"))
        XCTAssertTrue(readme.contains("| `partial` | true or false | `generated_at` before the end of the local day |"))
        XCTAssertTrue(readme.contains("| `workouts_min` | min | sum of `workouts[].duration_minutes` |"))
        XCTAssertTrue(readme.contains("| `energy_intake_kcal` | kcal | `metrics.nutrition.energy_kcal` |"))
        XCTAssertFalse(readme.contains("replace the file"))
        XCTAssertTrue(readme.contains("To recover, restore daily.csv from the commit before the edit."))
        for column in DailyCSVFile.columns {
            XCTAssertTrue(readme.contains("| `\(column.name)` |"), column.name)
        }
        XCTAssertTrue(readme.contains("weekly/<YYYY>-W<ww>.json"))
        XCTAssertTrue(readme.contains("weekly/<YYYY>-W<ww>.md"))
        XCTAssertTrue(readme.contains("2027-01-01 is in 2026-W53"))
        XCTAssertTrue(readme.contains("never counted as 0"))
        XCTAssertLessThan(readme.utf8.count, 6144)
    }
}
