import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class MCPFixtureExportTests: XCTestCase {
    func test_generatedExportMatchesCommittedFixture() async throws {
        let generated = try await MCPFixture.generate()
        let directory = MCPFixture.exportDirectory

        if ProcessInfo.processInfo.environment["UPDATE_MCP_FIXTURES"] == "1" {
            try MCPFixture.write(generated, to: directory)
        }

        let committed = try MCPFixture.readTree(at: directory)
        let missing = Set(generated.keys).subtracting(committed.keys).sorted()
        let extra = Set(committed.keys).subtracting(generated.keys).sorted()
        let changed = generated.keys.filter { committed[$0] != nil && committed[$0] != generated[$0] }.sorted()
        XCTAssertTrue(
            missing.isEmpty && extra.isEmpty && changed.isEmpty,
            """
            mcp/fixtures/export-v1 is out of date. Regenerate with TEST_RUNNER_UPDATE_MCP_FIXTURES=1.
            missing: \(missing)
            extra: \(extra)
            changed: \(changed)
            """
        )
    }

    func test_generationIsStableAcrossRuns() async throws {
        let first = try await MCPFixture.generate()
        let second = try await MCPFixture.generate()
        XCTAssertEqual(first, second)
    }

    func test_everyRegistryCategoryHasSyntheticData() {
        let registry = DefaultRegistryFactory.make(store: NullStore(), timezone: MCPFixture.berlin)
        let dataset = MCPFixture.dataset()
        for category in registry.all where category.id != "sleep_heart_rate" {
            XCTAssertFalse(dataset.raw[category.id, default: []].isEmpty, category.id)
        }
        XCTAssertTrue(dataset.raw["sleep_heart_rate", default: []].isEmpty)
    }

    func test_fixtureCoversTheNewExportData() async throws {
        let tree = try await MCPFixture.generate()
        let summaries = try tree.filter { $0.key.hasSuffix("/summary.json") }
            .mapValues { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }

        let sourceTotals = summaries.values.compactMap { $0["source_totals"] as? [String: [String: Any]] }
        XCTAssertTrue(sourceTotals.contains { ($0["active_energy"]?["sources"] as? [Any])?.count ?? 0 >= 2 })
        XCTAssertTrue(sourceTotals.contains { ($0["basal_energy"]?["sources"] as? [Any])?.count ?? 0 >= 2 })
        XCTAssertTrue(sourceTotals.contains { ($0["basal_energy"]?["sources"] as? [Any])?.count == 1 })
        XCTAssertFalse(sourceTotals.contains { $0["time_in_daylight"] != nil })

        let workouts = summaries.values.flatMap { $0["workouts"] as? [[String: Any]] ?? [] }
        for workout in workouts {
            XCTAssertEqual(workout["avg_hr"] != nil, workout["heart_rate_method"] != nil, "\(workout["id"] ?? "")")
            XCTAssertNotNil(workout["source_name"])
            XCTAssertNotNil(workout["elapsed_seconds"])
        }
        XCTAssertEqual(Set(workouts.compactMap { $0["heart_rate_method"] as? String }), ["workout_statistics", "samples_in_window"])
        XCTAssertEqual(Set(workouts.compactMap { $0["effort_score_kind"] as? String }), ["rated", "estimated"])
        XCTAssertTrue(workouts.contains { $0["moving_seconds"] != nil && $0["moving_time_method"] as? String == "workout_events" })
        XCTAssertTrue(workouts.contains { $0["heart_rate_recovery_one_minute_bpm"] != nil })

        let markdown = tree.filter { $0.key.hasSuffix("/summary.md") }.values.compactMap { String(data: $0, encoding: .utf8) }.joined()
        for row in ["Per source (not additive)", "Resting energy", "Total energy", "Daylight", "28d baseline", "Sleeping HR", "Body fat", "Lean mass", "Source: Fixture Watch", "(samples in workout window)", "Effort: ", "HR recovery (1 min)", "Moving: "] {
            XCTAssertTrue(markdown.contains(row), row)
        }
    }

    func test_fixtureCoversTheSpecDataset() async throws {
        let tree = try await MCPFixture.generate()
        let summaries = try tree.filter { $0.key.hasSuffix("/summary.json") }
            .mapValues { try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }

        XCTAssertEqual(summaries.keys.sorted().map { String($0.prefix(10)) }, MCPFixture.exportedDayKeys)

        var metricKeys: [String: Set<String>] = [:]
        for summary in summaries.values {
            let metrics = summary["metrics"] as? [String: [String: Any]] ?? [:]
            for (category, values) in metrics {
                metricKeys[category, default: []].formUnion(values.keys)
            }
        }
        for (category, keys) in MCPFixture.catalog {
            XCTAssertEqual(metricKeys[category], keys.union(["unit"]), category)
        }

        XCTAssertTrue(summaries.values.contains { !($0["unavailable_categories"] as? [String] ?? []).isEmpty })
        XCTAssertEqual(Set(summaries.values.compactMap { $0["timezone"] as? String }), ["Europe/Berlin", "America/New_York"])
        XCTAssertTrue(summaries.values.contains { !($0["state_of_mind"] as? [Any] ?? []).isEmpty })

        let partial = summaries.values.filter { summary in
            guard let timezone = (summary["timezone"] as? String).flatMap(TimeZone.init(identifier:)),
                  let date = summary["date"] as? String,
                  let generatedAt = (summary["generated_at"] as? String).flatMap(MCPFixture.iso8601.date(from:)) else { return false }
            return generatedAt < MCPFixture.local(date, minutes: 24 * 60, timezone)
        }
        XCTAssertEqual(partial.compactMap { $0["date"] as? String }, ["2026-05-14"])
        let partialGeneratedAt = try XCTUnwrap(
            (partial.first?["generated_at"] as? String).flatMap(MCPFixture.iso8601.date(from:))
        )
        for (path, data) in tree where path.hasPrefix("2026-05-14/samples/") {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            for sample in json["samples"] as? [[String: Any]] ?? [] {
                let end = (sample["endDate"] as? String).flatMap(MCPFixture.iso8601.date(from:))
                    ?? ((sample["entry"] as? [String: Any])?["time"] as? String).flatMap(MCPFixture.iso8601.date(from:))
                let endDate = try XCTUnwrap(end, path)
                XCTAssertLessThanOrEqual(endDate, partialGeneratedAt, path)
            }
        }

        let workouts = summaries.values.flatMap { $0["workouts"] as? [[String: Any]] ?? [] }
        XCTAssertGreaterThanOrEqual(Set(workouts.compactMap { $0["type"] as? String }).count, 3)
        XCTAssertTrue(workouts.contains { $0["has_route"] as? Bool == true })
        XCTAssertTrue(workouts.contains { $0["heart_rate_zones"] != nil && $0["recorded_intervals"] != nil })
        XCTAssertTrue(tree.keys.contains { $0.contains("/routes/") && $0.hasSuffix(".gpx") })

        let sleepCrossesMidnight = summaries.values.contains { summary in
            guard let sleep = (summary["metrics"] as? [String: [String: Any]])?["sleep"],
                  let start = (sleep["sleep_start"] as? String).flatMap(MCPFixture.iso8601.date(from:)),
                  let timezone = (summary["timezone"] as? String).flatMap(TimeZone.init(identifier:)) else { return false }
            return DateBucketing.dayKey(start, in: timezone) != summary["date"] as? String
        }
        XCTAssertTrue(sleepCrossesMidnight)

        let stepFiles = tree.filter { $0.key.hasSuffix("/samples/steps.json") }.values
        let multiSource = try stepFiles.contains { data in
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let samples = json["samples"] as? [[String: Any]] ?? []
            return Set(samples.compactMap { $0["sourceName"] as? String }).count > 1
        }
        XCTAssertTrue(multiSource)
    }

    func test_fixtureHoldsTheAgentFilesOfItsSixRuns() async throws {
        let tree = try await MCPFixture.generate()
        let days = Set(tree.keys.compactMap { $0.contains("/") && !$0.hasPrefix("weekly/") ? String($0.prefix(10)) : nil })
        XCTAssertEqual(days.count, 13)

        let csv = try XCTUnwrap(tree[AgentFileName.dailyCSV].map { String(decoding: $0, as: UTF8.self) })
        let rows = csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        XCTAssertEqual(rows.first, DailyCSVFile.header)
        XCTAssertEqual(Set(rows.dropFirst().map { String($0.prefix(10)) }), days)
        XCTAssertEqual(rows.dropFirst().map { String($0.prefix(10)) }, days.sorted())
        XCTAssertTrue(rows.last?.hasPrefix("2026-05-14,true,") ?? false)

        let index = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(tree[AgentFileName.index])) as? [String: Any])
        let entries = try XCTUnwrap(index["days"] as? [[String: Any]])
        XCTAssertEqual(entries.compactMap { $0["date"] as? String }, days.sorted())
        XCTAssertEqual(entries.filter { $0["partial"] as? Bool == true }.compactMap { $0["date"] as? String }, ["2026-05-14"])

        let latest = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(tree[AgentFileName.latest])) as? [String: Any])
        XCTAssertEqual(latest["date"] as? String, "2026-05-14")
        XCTAssertEqual(latest["path"] as? String, "2026-05-14/summary.json")
        let summary = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(tree["2026-05-14/summary.json"])) as? NSDictionary)
        XCTAssertEqual(latest["summary"] as? NSDictionary, summary)

        let readme = try XCTUnwrap(tree[AgentFileName.readme].map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(readme.contains("Day folders: 13, first 2026-05-01, last 2026-05-14. Listed in index.json: 13, in daily.csv: 13."))
        XCTAssertEqual(latest["partial"] as? Bool, true)
        XCTAssertEqual(entries.first?["timezone"] as? String, "Europe/Berlin")
        XCTAssertEqual(entries.first { $0["date"] as? String == "2026-05-12" }?["timezone"] as? String, "America/New_York")
    }

    func test_fixtureHoldsTheWeeklyDigestsOfItsThreeWeeks() async throws {
        let tree = try await MCPFixture.generate()
        XCTAssertEqual(tree.keys.filter { $0.hasPrefix("weekly/") }.sorted(), [
            "weekly/2026-W18.json", "weekly/2026-W18.md",
            "weekly/2026-W19.json", "weekly/2026-W19.md",
            "weekly/2026-W20.json", "weekly/2026-W20.md"
        ])
        func week(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(tree["weekly/\(name).json"])) as? [String: Any])
        }
        XCTAssertEqual(try week("2026-W18")["days"] as? [String], ["2026-05-01", "2026-05-02", "2026-05-03"])
        XCTAssertEqual(try week("2026-W19")["missing_days"] as? [String], ["2026-05-08"])
        XCTAssertEqual(try week("2026-W19")["partial"] as? Bool, true)
        XCTAssertEqual(try week("2026-W19")["previous_week"] as? String, "2026-W18")
        XCTAssertEqual(try week("2026-W20")["partial_days"] as? [String], ["2026-05-14"])
        XCTAssertEqual(try week("2026-W20")["generated_at"] as? String, "2026-05-14T16:30:00Z")
        let types = try ["2026-W18", "2026-W19"].flatMap { try XCTUnwrap(try week($0)["workouts"] as? [[String: Any]]) }.compactMap { $0["type"] as? String }
        XCTAssertEqual(types, ["outdoor_run", "indoor_cycling", "traditional_strength_training"])
        let sleep = try XCTUnwrap((try week("2026-W20")["metrics"] as? [String: [String: Any]])?["sleep_min"])
        XCTAssertEqual(sleep["value_days"] as? Int, 3, "2026-05-13 has no sleep and is not counted as 0")
        XCTAssertEqual(sleep["mean"] as? Int, 448)
        for name in ["2026-W18", "2026-W19", "2026-W20"] {
            let markdown = try XCTUnwrap(tree["weekly/\(name).md"])
            XCTAssertLessThan(markdown.count, 1500, name)
            XCTAssertTrue(String(decoding: markdown, as: UTF8.self).hasPrefix(WeeklyDigestFile.marker), name)
        }
    }

    func test_agentFilesRebuiltFromCommittedSummariesEqualTheGeneratedOnes() async throws {
        let tree = try await MCPFixture.generate()
        let summaries = tree.filter { $0.key.hasSuffix("/summary.json") }
        XCTAssertEqual(summaries.count, 13)
        let records = try summaries.keys.sorted().map { try AgentDayRecord(summaryJSON: try XCTUnwrap(tree[$0])) }
        let rebuilt = AgentFilesBuilder().build(records: records, state: AgentFilesState())
        XCTAssertEqual(rebuilt.files.map(\.path).sorted(), [
            "README.md", "daily.csv", "index.json", "latest.json",
            "weekly/2026-W18.json", "weekly/2026-W18.md", "weekly/2026-W19.json", "weekly/2026-W19.md", "weekly/2026-W20.json", "weekly/2026-W20.md"
        ])
        for file in rebuilt.files where file.path != AgentFileName.index {
            XCTAssertEqual(file.data, tree[file.path], file.path)
        }
        let index = try XCTUnwrap(rebuilt.files.first { $0.path == AgentFileName.index }?.data)
        XCTAssertEqual(
            String(decoding: index, as: UTF8.self).components(separatedBy: "\n").filter { $0.hasPrefix("    {") },
            String(decoding: try XCTUnwrap(tree[AgentFileName.index]), as: UTF8.self).components(separatedBy: "\n").filter { $0.hasPrefix("    {") }
        )
    }

    func test_staleFixtureSharesItsExportDayBytes() throws {
        let stale = try MCPFixture.readTree(at: MCPFixture.staleDirectory)
        let export = try MCPFixture.readTree(at: MCPFixture.exportDirectory).filter { $0.key.hasPrefix("2026-05-09/") }
        XCTAssertFalse(export.isEmpty)
        XCTAssertEqual(Set(export.keys).subtracting(stale.keys), [])
        for (path, data) in export {
            XCTAssertEqual(stale[path], data, "stale-v1/\(path) differs from export-v1; copy the day again")
        }
        XCTAssertEqual(Set(stale.keys).subtracting(export.keys), [
            "2026-05-09/workouts/00000000-0000-4000-8000-0000000000FF-outdoor-run.json",
            "2026-05-09/routes/00000000-0000-4000-8000-0000000000FF-outdoor-run.gpx",
            "2026-05-09/samples/vo2_max.json"
        ])
    }

    func test_committedFixturesContainOnlySyntheticIdentities() throws {
        var checkedDevices = 0
        var checkedSources = 0
        var checkedCoordinates = 0

        for directory in [MCPFixture.exportDirectory, MCPFixture.staleDirectory] {
            let tree = try MCPFixture.readTree(at: directory)
            XCTAssertFalse(tree.isEmpty, directory.path)
            for (path, data) in tree {
                if path.hasSuffix(".json") {
                    let json = try JSONSerialization.jsonObject(with: data)
                    MCPFixture.visit(json) { key, value in
                        switch key {
                        case "device":
                            checkedDevices += 1
                            XCTAssertEqual(value as? String, MCPFixture.deviceName, path)
                        case "sourceName", "source_name":
                            checkedSources += 1
                            XCTAssertTrue(MCPFixture.sourceNames.contains(value as? String ?? ""), "\(path): \(value)")
                        case "sourceBundleId", "source_bundle_id":
                            checkedSources += 1
                            XCTAssertTrue(MCPFixture.sourceBundleIDs.contains(value as? String ?? ""), "\(path): \(value)")
                        case "lat", "lon":
                            checkedCoordinates += 1
                            XCTAssertTrue(MCPFixture.coordinateRange.contains(value as? Double ?? .nan), "\(path): \(key)=\(value)")
                        default:
                            break
                        }
                    }
                } else if path.hasSuffix(".gpx") {
                    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
                    let regex = try NSRegularExpression(pattern: #"(lat|lon)="([^"]*)""#)
                    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                        checkedCoordinates += 1
                        let value = Double(String(text[Range(match.range(at: 2), in: text)!])) ?? .nan
                        XCTAssertTrue(MCPFixture.coordinateRange.contains(value), "\(path): \(value)")
                    }
                } else if path == AgentFileName.dailyCSV || path == AgentFileName.readme {
                    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
                    XCTAssertFalse(text.contains("Fixture"), "\(path) holds no device or source names")
                } else if path.hasSuffix(".md") {
                    let text = try XCTUnwrap(String(data: data, encoding: .utf8))
                    for line in text.split(separator: "\n") where line.contains("iPhone") || line.contains("Watch") {
                        XCTAssertTrue(line.contains("Fixture "), "\(path): \(line)")
                    }
                } else {
                    XCTFail("unexpected fixture file \(path)")
                }
            }
        }

        XCTAssertGreaterThan(checkedDevices, 0)
        XCTAssertGreaterThan(checkedSources, 0)
        XCTAssertGreaterThan(checkedCoordinates, 0)
    }
}

private struct FixtureCategory: HealthCategory {
    let base: any HealthCategory
    let raw: [any SampleDTO]
    let summary: @Sendable (Date, Date) -> [any SampleDTO]
    let unavailable: Bool

    var id: String { base.id }
    var displayName: String { base.displayName }
    var isCumulative: Bool { base.isCumulative }

    func fetch(from: Date, to: Date) async throws -> [any SampleDTO] {
        if unavailable { throw CategoryUnavailableError(categoryID: id, reason: "fixture: not authorized") }
        return MCPFixture.window(raw, from: from, to: to)
    }

    func fetchSummarySamples(from: Date, to: Date) async throws -> [any SampleDTO] {
        if unavailable { throw CategoryUnavailableError(categoryID: id, reason: "fixture: not authorized") }
        return summary(from, to)
    }

    func summarize(_ samples: [any SampleDTO]) -> SummaryFragment {
        base.summarize(samples)
    }
}

private struct FixtureSource {
    let name: String
    let bundleID: String
}

private struct FixtureDay {
    let key: String
    let index: Int
    let timezone: TimeZone
    let lastHour: Int
    let sleeps: Bool

    func at(_ minutes: Int) -> Date {
        MCPFixture.local(key, minutes: minutes, timezone)
    }
}

private struct FixtureRun {
    let timezone: TimeZone
    let fromDay: String
    let toDay: String?
    let generatedAt: String
    let unavailable: Set<String>
    var historyBoundary: Date? = nil
}

private struct FixtureDataset {
    var raw: [String: [any SampleDTO]] = [:]

    mutating func add(_ sample: any SampleDTO, to category: String) {
        raw[category, default: []].append(sample)
    }
}

private enum MCPFixture {
    static let deviceName = "Fixture iPhone"
    static let appVersion = "1.0.2"
    static let phone = FixtureSource(name: "Fixture iPhone", bundleID: "app.pulsecommit.fixture.iphone")
    static let watch = FixtureSource(name: "Fixture Watch", bundleID: "app.pulsecommit.fixture.watch")
    static let scale = FixtureSource(name: "Fixture Scale", bundleID: "app.pulsecommit.fixture.scale")
    static let foodLog = FixtureSource(name: "Fixture Food Log", bundleID: "app.pulsecommit.fixture.foodlog")
    static let jumpApp = FixtureSource(name: "Fixture Jump App", bundleID: "app.pulsecommit.fixture.jumpapp")
    static let rideApp = FixtureSource(name: "Fixture Ride App", bundleID: "app.pulsecommit.fixture.rideapp")
    static let sources = [phone, watch, scale, foodLog, jumpApp, rideApp]
    static let sourceNames = Set(sources.map(\.name))
    static let sourceBundleIDs = Set(sources.map(\.bundleID))
    static let coordinateRange: ClosedRange<Double> = 0.01...0.03

    static let berlin = TimeZone(identifier: "Europe/Berlin")!
    static let newYork = TimeZone(identifier: "America/New_York")!
    static let zones = HeartRateZoneConfiguration(lowerBoundsBPM: [110, 130, 150, 170])!

    static let exportedDayKeys = [
        "2026-05-01", "2026-05-02", "2026-05-03", "2026-05-04", "2026-05-05", "2026-05-06", "2026-05-07",
        "2026-05-09", "2026-05-10", "2026-05-11", "2026-05-12", "2026-05-13", "2026-05-14"
    ]

    static let catalog: [String: Set<String>] = [
        "steps": ["total"],
        "active_energy": ["total"],
        "distance_walking_running": ["total"],
        "activity_rings": ["stand_hours", "exercise_minutes"],
        "basal_energy": ["total"],
        "time_in_daylight": ["total"],
        "heart_rate": ["avg", "max"],
        "resting_heart_rate": [
            "value", "baseline_bpm", "deviation_bpm", "baseline_days", "baseline_window_days",
            "baseline_minimum_days", "baseline_method", "baseline_history_limited"
        ],
        "hrv_sdnn": [
            "avg", "sample_count", "baseline_ms", "deviation_ms", "baseline_days", "baseline_window_days",
            "baseline_minimum_days", "baseline_method", "baseline_history_limited"
        ],
        "vo2_max": ["value", "latest_value", "latest_measured_at", "latest_age_days", "latest_history_limited"],
        "sleep_heart_rate": ["min", "avg", "sample_count", "min_at"],
        "respiratory_rate": ["sleep_avg", "sample_count"],
        "sleep": ["duration_minutes", "stage_deep", "stage_rem", "stage_core", "stage_awake", "sleep_start", "sleep_end"],
        "body_mass": [
            "value", "measured_at", "baseline_kg", "deviation_kg", "baseline_days", "baseline_window_days",
            "baseline_minimum_days", "baseline_method", "baseline_history_limited"
        ],
        "body_composition": ["body_fat_percent", "body_fat_measured_at", "lean_mass_kg", "lean_mass_measured_at"],
        "wrist_temperature": [
            "avg_c", "baseline_c", "deviation_c", "sample_count", "baseline_nights", "baseline_window_days",
            "baseline_minimum_nights", "baseline_method", "source_name", "source_bundle_id"
        ],
        "nutrition": ["energy_kcal", "protein_g", "carbs_g", "fat_g", "fiber_g", "sugar_g", "water_ml", "caffeine_mg"],
        "state_of_mind": ["count", "avg_valence"],
        "workouts": ["count"]
    ]

    static let runs: [FixtureRun] = [
        FixtureRun(timezone: berlin, fromDay: "2026-05-01", toDay: "2026-05-08", generatedAt: "2026-05-08T05:30:00Z", unavailable: []),
        FixtureRun(timezone: berlin, fromDay: "2026-05-09", toDay: "2026-05-10", generatedAt: "2026-05-10T05:30:00Z", unavailable: ["vo2_max", "state_of_mind"]),
        FixtureRun(
            timezone: berlin, fromDay: "2026-05-10", toDay: "2026-05-12", generatedAt: "2026-05-11T22:10:00Z", unavailable: [],
            historyBoundary: local("2026-04-20", minutes: 0, berlin)
        ),
        FixtureRun(timezone: newYork, fromDay: "2026-05-12", toDay: "2026-05-13", generatedAt: "2026-05-13T05:00:00Z", unavailable: []),
        FixtureRun(timezone: berlin, fromDay: "2026-05-13", toDay: "2026-05-14", generatedAt: "2026-05-14T05:30:00Z", unavailable: []),
        FixtureRun(timezone: berlin, fromDay: "2026-05-14", toDay: nil, generatedAt: "2026-05-14T16:30:00Z", unavailable: [])
    ]

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    static var exportDirectory: URL {
        repositoryRoot.appendingPathComponent("mcp/fixtures/export-v1", isDirectory: true)
    }

    static var staleDirectory: URL {
        repositoryRoot.appendingPathComponent("mcp/fixtures/stale-v1", isDirectory: true)
    }

    static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    static func local(_ dayKey: String, minutes: Int, _ timezone: TimeZone) -> Date {
        let parts = dayKey.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let midnight = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))!
        return calendar.date(byAdding: .minute, value: minutes, to: midnight)!
    }

    static func generate() async throws -> [String: Data] {
        let dataset = dataset()
        var tree: [String: Data] = [:]
        var agentFiles = AgentFilesState()
        for run in runs {
            let generatedAt = iso8601.date(from: run.generatedAt)!
            let from = local(run.fromDay, minutes: 0, run.timezone)
            let to = run.toDay.map { local($0, minutes: 0, run.timezone) } ?? generatedAt
            let registry = DefaultRegistryFactory.make(store: NullStore(), timezone: run.timezone, zoneConfiguration: zones)
            let wrapped = registry.all.map { category in
                wrap(
                    category, dataset: dataset, timezone: run.timezone,
                    unavailable: run.unavailable.contains(category.id), boundary: run.historyBoundary
                )
            }
            let pipeline = SnapshotPipeline(
                registry: CategoryRegistry(categories: wrapped),
                timezone: run.timezone,
                deviceName: deviceName,
                appVersion: appVersion,
                clock: { generatedAt }
            )
            let days = try await pipeline.run(from: from, to: to, enabledCategoryIds: Set(registry.all.map(\.id)))
            for day in days {
                for file in day.files {
                    precondition(tree[file.path] == nil, "fixture runs overlap at \(file.path)")
                    tree[file.path] = file.data
                }
                let output = try AgentFilesBuilder().build(snapshot: day.snapshot, state: agentFiles)
                agentFiles = output.state
                for file in output.files {
                    tree[file.path] = file.data
                }
            }
        }
        return tree
    }

    private static func wrap(
        _ category: any HealthCategory,
        dataset: FixtureDataset,
        timezone: TimeZone,
        unavailable: Bool,
        boundary: Date?
    ) -> any HealthCategory {
        let raw = dataset.raw[category.id, default: []]
        let summary: @Sendable (Date, Date) -> [any SampleDTO]
        switch category.id {
        case "active_energy", "basal_energy":
            let id = category.id
            summary = { from, to in
                let day = window(raw, from: from, to: to)
                return deduplicatedTotals(day, from: from, to: to) + totalsBySource(day, categoryID: id, from: from, to: to)
            }
        case "sleep_heart_rate":
            let stages = dataset.raw["sleep", default: []]
            let rates = dataset.raw["heart_rate", default: []]
            summary = { from, to in
                let sessions = sleepSessions(stages, from: from, to: to)
                let inSessions = sessions.flatMap { session in
                    window(rates, from: session.sleepStart, to: session.sleepEnd).compactMap { $0 as? QuantitySampleDTO }.map {
                        QuantitySampleDTO(
                            categoryID: "sleep_heart_rate", startDate: $0.startDate, endDate: $0.endDate, value: $0.value,
                            unit: $0.unit, sourceName: $0.sourceName, sourceBundleID: $0.sourceBundleID
                        )
                    }
                }
                return SleepHeartRateCategory.summarySamples(rates: inSessions, sessions: sessions, timezone: timezone)
            }
        case "resting_heart_rate", "hrv_sdnn", "body_mass":
            let id = category.id
            summary = { from, to in
                let samples = lookbackWindow(raw, from: from, to: to, timezone: timezone, boundary: boundary)
                guard samples.contains(where: { $0.startDate >= from }) else { return [] }
                switch id {
                case "resting_heart_rate":
                    return RestingHeartRateCategory.summarySamples(samples, from: from, to: to, timezone: timezone, boundary: boundary)
                case "hrv_sdnn":
                    return HRVCategory.summarySamples(samples, from: from, to: to, timezone: timezone, boundary: boundary)
                default:
                    return BodyMassCategory.summarySamples(samples, from: from, to: to, timezone: timezone, boundary: boundary)
                }
            }
        case "vo2_max":
            summary = { from, to in
                let samples = lookbackWindow(raw, from: from, to: to, timezone: timezone, boundary: boundary)
                return VO2MaxCategory.summarySamples(samples, from: from, to: to, timezone: timezone, boundary: boundary)
            }
        case "sleep":
            summary = { from, to in sleepSessions(raw, from: from, to: to) }
        case "respiratory_rate":
            let stages = dataset.raw["sleep", default: []]
            summary = { from, to in
                let sessions = sleepSessions(stages, from: from, to: to)
                guard let earliest = sessions.map(\.sleepStart).min() else { return [] }
                let rates = window(raw, from: earliest, to: to).compactMap { $0 as? QuantitySampleDTO }
                return RespiratoryRateCategory.sleepSamples(rates, sessions: sessions)
            }
        case "wrist_temperature":
            summary = { from, to in
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = timezone
                let lookback = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: from))!
                let samples = window(raw, from: lookback, to: to).compactMap { $0 as? QuantitySampleDTO }
                return WristTemperatureCategory.summarySamples(samples, from: from, to: to, timezone: timezone)
            }
        default:
            if category.isCumulative {
                summary = { from, to in deduplicatedTotals(window(raw, from: from, to: to), from: from, to: to) }
            } else {
                summary = { from, to in window(raw, from: from, to: to) }
            }
        }
        return FixtureCategory(base: category, raw: raw, summary: summary, unavailable: unavailable)
    }

    static func window(_ samples: [any SampleDTO], from: Date, to: Date) -> [any SampleDTO] {
        samples.filter { $0.startDate >= from && $0.startDate < to }
    }

    private static func lookbackWindow(
        _ samples: [any SampleDTO], from: Date, to: Date, timezone: TimeZone, boundary: Date?
    ) -> [QuantitySampleDTO] {
        let lookback = DateBucketing.startOfDay(byAdding: -PersonalBaseline.windowDays, to: from, in: timezone)
        let start = max(lookback, boundary ?? lookback)
        return window(samples, from: start, to: to).compactMap { $0 as? QuantitySampleDTO }
    }

    private static func totalsBySource(_ samples: [any SampleDTO], categoryID: String, from: Date, to: Date) -> [any SampleDTO] {
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }.filter { $0.categoryID == categoryID }
        let order = quantities.reduce(into: [String]()) { order, sample in
            if !order.contains(sample.sourceBundleID) { order.append(sample.sourceBundleID) }
        }
        return order.map { bundleID in
            let group = quantities.filter { $0.sourceBundleID == bundleID }
            return QuantitySampleDTO(
                categoryID: SourceTotal.bySourceCategoryID(for: categoryID), startDate: from, endDate: to,
                value: group.reduce(0.0) { $0 + $1.value }, unit: group[0].unit,
                sourceName: group[0].sourceName, sourceBundleID: bundleID
            )
        }
    }

    private static func sleepSessions(_ raw: [any SampleDTO], from: Date, to: Date) -> [SleepSessionSample] {
        let stages = window(raw, from: from.addingTimeInterval(-24 * 3600), to: to).compactMap { $0 as? CategorySampleDTO }
        return SleepSessionSample.make(from: stages).filter { $0.sleepEnd >= from && $0.sleepEnd < to }
    }

    private static func deduplicatedTotals(_ samples: [any SampleDTO], from: Date, to: Date) -> [any SampleDTO] {
        let quantities = samples.compactMap { $0 as? QuantitySampleDTO }
        var order: [String] = []
        for sample in quantities where !order.contains(sample.categoryID) {
            order.append(sample.categoryID)
        }
        return order.map { categoryID in
            let group = quantities.filter { $0.categoryID == categoryID }
            let preferred = group.filter { $0.sourceBundleID == watch.bundleID }
            let others = group.filter { sample in
                sample.sourceBundleID != watch.bundleID && !preferred.contains {
                    $0.startDate < sample.endDate && sample.startDate < $0.endDate
                }
            }
            let total = (preferred + others).reduce(0.0) { $0 + $1.value }
            return QuantitySampleDTO(
                categoryID: categoryID, startDate: from, endDate: to, value: total, unit: group[0].unit,
                sourceName: "HealthKit (deduplicated)", sourceBundleID: "com.apple.health"
            )
        }
    }

    static func dataset() -> FixtureDataset {
        var dataset = FixtureDataset()
        let keys = ["2026-04-28", "2026-04-29", "2026-04-30"] + (1...14).map { String(format: "2026-05-%02d", $0) }
        for (index, key) in keys.enumerated() {
            let inNewYork = key == "2026-05-12"
            let day = FixtureDay(
                key: key,
                index: index,
                timezone: inNewYork ? newYork : berlin,
                lastHour: inNewYork || key == "2026-05-14" ? 16 : 20,
                sleeps: key != "2026-05-13"
            )
            addActivity(day, to: &dataset)
            if day.sleeps { addNight(day, to: &dataset) }
        }
        addOccasional(to: &dataset)
        addWorkouts(to: &dataset)
        for category in dataset.raw.keys {
            dataset.raw[category] = dataset.raw[category]!.enumerated().sorted {
                $0.element.startDate == $1.element.startDate ? $0.offset < $1.offset : $0.element.startDate < $1.element.startDate
            }.map(\.element)
        }
        return dataset
    }

    private static func quantity(
        _ categoryID: String, _ start: Date, _ end: Date, _ value: Double, _ unit: HKUnit, _ source: FixtureSource
    ) -> QuantitySampleDTO {
        QuantitySampleDTO(
            categoryID: categoryID, startDate: start, endDate: end, value: value, unit: unit.unitString,
            sourceName: source.name, sourceBundleID: source.bundleID
        )
    }

    private static let bpm = HKUnit.count().unitDivided(by: .minute())

    private static func addActivity(_ day: FixtureDay, to dataset: inout FixtureDataset) {
        let n = day.index
        dataset.add(quantity("steps", day.at(7 * 60), day.at(7 * 60 + 20), Double(380 + n * 7), .count(), phone), to: "steps")
        dataset.add(
            quantity("distance_walking_running", day.at(7 * 60), day.at(7 * 60 + 20), 0.27, .meterUnit(with: .kilo), phone),
            to: "distance_walking_running"
        )
        dataset.add(
            quantity("resting_heart_rate", day.at(7 * 60 + 5), day.at(7 * 60 + 5), Double(50 + n % 6), bpm, watch),
            to: "resting_heart_rate"
        )
        dataset.add(
            quantity(ActivityRingsCategory.exerciseSubId, day.at(12 * 60 + 10), day.at(12 * 60 + 25), 15, .minute(), watch),
            to: "activity_rings"
        )
        for hour in stride(from: 8, through: day.lastHour, by: 2) {
            let start = day.at(hour * 60)
            let end = day.at(hour * 60 + 59)
            let watchSteps = 600 + (n * 53 + hour * 29) % 500
            dataset.add(quantity("steps", start, end, Double(watchSteps), .count(), watch), to: "steps")
            dataset.add(quantity("steps", start, end, Double(watchSteps - 40 - (hour % 3) * 10), .count(), phone), to: "steps")
            dataset.add(
                quantity("distance_walking_running", start, end, Double(watchSteps * 72 / 100) / 1000, .meterUnit(with: .kilo), watch),
                to: "distance_walking_running"
            )
            dataset.add(
                quantity("active_energy", start, end, Double(25 + (n * 7 + hour * 3) % 30), .kilocalorie(), watch),
                to: "active_energy"
            )
            dataset.add(
                quantity("basal_energy", start, end, Double(120 + (n * 3 + hour) % 9), .kilocalorie(), watch),
                to: "basal_energy"
            )
            dataset.add(
                quantity(ActivityRingsCategory.standSubId, day.at(hour * 60 + 50), day.at(hour * 60 + 54 + hour % 3), Double(4 + hour % 3), .minute(), watch),
                to: "activity_rings"
            )
            let rate = day.at(hour * 60 + 15)
            dataset.add(quantity("heart_rate", rate, rate, Double(62 + (n * 5 + hour * 3) % 25), bpm, watch), to: "heart_rate")
        }
        if n % 4 == 1 {
            dataset.add(
                quantity("active_energy", day.at(14 * 60 + 10), day.at(14 * 60 + 40), Double(80 + n), .kilocalorie(), jumpApp),
                to: "active_energy"
            )
        }
        if n % 3 == 0 {
            dataset.add(
                quantity("basal_energy", day.at(10 * 60 + 5), day.at(10 * 60 + 50), Double(70 + n), .kilocalorie(), phone),
                to: "basal_energy"
            )
        }
        if n % 5 != 2 {
            dataset.add(
                quantity("time_in_daylight", day.at(12 * 60), day.at(12 * 60 + 20 + n % 4 * 5), Double(20 + n % 4 * 5), .minute(), watch),
                to: "time_in_daylight"
            )
            dataset.add(
                quantity("time_in_daylight", day.at(15 * 60 + 30), day.at(15 * 60 + 45), 15, .minute(), watch),
                to: "time_in_daylight"
            )
        }
    }

    private static func addNight(_ day: FixtureDay, to dataset: inout FixtureDataset) {
        let n = day.index
        let s = (n % 3) * 5
        let stages: [(Int, Int, HKCategoryValueSleepAnalysis)] = [
            (-45, 40, .asleepCore), (40, 90, .asleepDeep), (90, 170, .asleepCore), (170, 215, .asleepREM),
            (215, 222, .awake), (222, 310, .asleepCore), (310, 335, .asleepDeep), (335, 365, .asleepREM),
            (365, 410, .asleepCore)
        ]
        dataset.add(
            CategorySampleDTO(
                categoryID: "sleep", startDate: day.at(-55 + s), endDate: day.at(415 + s),
                value: HKCategoryValueSleepAnalysis.inBed.rawValue, sourceName: phone.name, sourceBundleID: phone.bundleID
            ),
            to: "sleep"
        )
        for (start, end, stage) in stages {
            dataset.add(
                CategorySampleDTO(
                    categoryID: "sleep", startDate: day.at(start + s), endDate: day.at(end + s),
                    value: stage.rawValue, metadata: [HKMetadataKeyTimeZone: day.timezone.identifier],
                    sourceName: watch.name, sourceBundleID: watch.bundleID
                ),
                to: "sleep"
            )
        }
        for k in 0..<13 {
            let at = day.at(15 + 30 * k + s)
            let value = 13.5 + Double((n + k) % 6) * 0.25
            dataset.add(quantity("respiratory_rate", at, at, value, bpm, watch), to: "respiratory_rate")
        }
        for (k, minutes) in [120, 240, 360].enumerated() {
            let value = Double(38 + (n * 7 + k * 5) % 20)
            dataset.add(
                quantity("hrv_sdnn", day.at(minutes + s), day.at(minutes + s + 1), value, .secondUnit(with: .milli), watch),
                to: "hrv_sdnn"
            )
        }
        if ["2026-05-02", "2026-05-05", "2026-05-10", "2026-05-14"].contains(day.key) {
            for (k, minutes) in [30, 60, 95, 130, 180, 218, 260, 330].enumerated() {
                let at = day.at(minutes + s)
                dataset.add(quantity("heart_rate", at, at, Double(47 + (n + k * 3) % 9), bpm, watch), to: "heart_rate")
            }
        }
        let delta = (n * 7) % 9 - 4
        dataset.add(
            quantity("wrist_temperature", day.at(-45 + s), day.at(410 + s), Double(3620 + delta * 5) / 100, .degreeCelsius(), watch),
            to: "wrist_temperature"
        )
    }

    private static func addOccasional(to dataset: inout FixtureDataset) {
        let vo2Unit = HKUnit.literUnit(with: .milli).unitDivided(by: HKUnit.gramUnit(with: .kilo).unitMultiplied(by: .minute()))
        for (key, value) in [("2026-05-03", 44.6), ("2026-05-09", 44.9), ("2026-05-10", 45.1)] {
            let at = local(key, minutes: 8 * 60 + 40, berlin)
            dataset.add(quantity("vo2_max", at, at, value, vo2Unit, watch), to: "vo2_max")
        }

        for (key, value) in [("2026-05-01", 78.4), ("2026-05-04", 78.3), ("2026-05-07", 78.1), ("2026-05-10", 78.2), ("2026-05-14", 77.9)] {
            let at = local(key, minutes: 7 * 60 + 2, berlin)
            dataset.add(quantity("body_mass", at, at, value, .gramUnit(with: .kilo), scale), to: "body_mass")
        }

        for (key, fat, lean) in [("2026-05-01", 0.214, 61.2), ("2026-05-07", 0.211, nil), ("2026-05-14", 0.208, 61.45)] {
            let at = local(key, minutes: 7 * 60 + 3, berlin)
            dataset.add(
                QuantitySampleDTO(
                    categoryID: BodyCompositionCategory.bodyFatID, startDate: at, endDate: at, value: fat,
                    unit: BodyCompositionCategory.bodyFatSampleUnit, sourceName: scale.name, sourceBundleID: scale.bundleID
                ),
                to: "body_composition"
            )
            if let lean {
                dataset.add(quantity(BodyCompositionCategory.leanMassID, at, at, lean, .gramUnit(with: .kilo), scale), to: "body_composition")
            }
        }

        let meals: [(Int, [String: Double])] = [
            (8 * 60 + 30, ["energy_kcal": 520, "protein_g": 28, "carbs_g": 60, "fat_g": 18, "fiber_g": 6, "sugar_g": 12, "water_ml": 250, "caffeine_mg": 95]),
            (13 * 60, ["energy_kcal": 740, "protein_g": 41, "carbs_g": 80, "fat_g": 25, "fiber_g": 9, "sugar_g": 15, "water_ml": 500]),
            (19 * 60 + 30, ["energy_kcal": 680, "protein_g": 35, "carbs_g": 70, "fat_g": 22, "fiber_g": 8, "sugar_g": 10, "water_ml": 330])
        ]
        for key in ["2026-05-02", "2026-05-05", "2026-05-11"] {
            for (minutes, values) in meals {
                let at = local(key, minutes: minutes, berlin)
                for subtype in NutritionCategory.subtypes {
                    guard let value = values[subtype.metricKey] else { continue }
                    dataset.add(quantity(subtype.subId, at, at, value, subtype.unit, foodLog), to: "nutrition")
                }
            }
        }

        let moods: [(String, Int, Double, [String])] = [
            ("2026-05-05", 21 * 60, 0.45, ["label_3", "label_12"]),
            ("2026-05-09", 20 * 60, 0.1, ["label_6"]),
            ("2026-05-14", 12 * 60, -0.2, ["label_9"])
        ]
        for (key, minutes, valence, labels) in moods {
            dataset.add(
                StateOfMindSampleDTO(
                    categoryID: "state_of_mind", sourceName: phone.name, sourceBundleID: phone.bundleID,
                    entry: StateOfMindEntryDTO(time: local(key, minutes: minutes, berlin), valence: valence, labels: labels)
                ),
                to: "state_of_mind"
            )
        }
    }

    private static func addWorkouts(to dataset: inout FixtureDataset) {
        let runStart = local("2026-05-03", minutes: 7 * 60 + 30, berlin)
        let route = (0...38).map { (i: Int) -> RoutePointDTO in
            let latitude = Double(15000 + i * 4) / 1_000_000
            let longitude = Double(12000 + i * 3) / 1_000_000
            return RoutePointDTO(
                time: runStart.addingTimeInterval(Double(i * 60)),
                latitude: latitude,
                longitude: longitude,
                elevationMeters: Double(12 + i % 5)
            )
        }
        let laps = (0..<6).map { (k: Int) -> WorkoutRecordedIntervalDTO in
            WorkoutRecordedIntervalDTO(
                kind: .lap,
                startDate: runStart.addingTimeInterval(Double(k * 380)),
                endDate: runStart.addingTimeInterval(Double((k + 1) * 380)),
                durationSeconds: 380
            )
        }
        let run = WorkoutDTO(
            id: "00000000-0000-4000-8000-0000000000A1", type: .outdoorRun,
            startDate: runStart, endDate: runStart.addingTimeInterval(2280), durationMinutes: 38,
            distanceKm: 6.2, activeEnergyKcal: 410, avgHeartRate: 152, maxHeartRate: 174, route: route,
            durationSeconds: 2280, distanceMeters: 6200, recordedIntervals: laps,
            sourceName: watch.name, sourceBundleID: watch.bundleID, elapsedSeconds: 2280,
            heartRateMethod: .workoutStatistics, effortScore: 6.5, effortScoreKind: .rated,
            heartRateRecoveryOneMinuteBPM: 24
        )

        let rideStart = local("2026-05-06", minutes: 17 * 60, berlin)
        let rideEnd = rideStart.addingTimeInterval(3600)
        let rideRates = (0..<120).map { (i: Int) -> QuantitySampleDTO in
            let at = rideStart.addingTimeInterval(Double(i * 30))
            return quantity("heart_rate", at, at, Double(105 + (i * 7) % 70), bpm, watch)
        }
        for rate in rideRates { dataset.add(rate, to: "heart_rate") }
        let rideZones = HeartRateZoneEstimator.estimate(
            samples: rideRates, configuration: zones,
            workout: DateInterval(start: rideStart, end: rideEnd),
            activeIntervals: [DateInterval(start: rideStart, end: rideEnd)]
        )
        let segments = (0..<2).map { (k: Int) -> WorkoutRecordedIntervalDTO in
            WorkoutRecordedIntervalDTO(
                kind: .segment,
                startDate: rideStart.addingTimeInterval(Double(k * 1800)),
                endDate: rideStart.addingTimeInterval(Double((k + 1) * 1800)),
                durationSeconds: 1800
            )
        }
        let ride = WorkoutDTO(
            id: "00000000-0000-4000-8000-0000000000B2", type: .indoorCycling,
            startDate: rideStart, endDate: rideEnd, durationMinutes: 60,
            distanceKm: 24.5, activeEnergyKcal: 560,
            avgHeartRate: (rideRates.reduce(0.0) { $0 + $1.value } / Double(rideRates.count)).rounded(),
            maxHeartRate: rideRates.map(\.value).max(), route: [],
            heartRateZones: rideZones, durationSeconds: 3600, distanceMeters: 24500, recordedIntervals: segments,
            sourceName: rideApp.name, sourceBundleID: rideApp.bundleID, elapsedSeconds: 3600,
            movingSeconds: 3300, movingTimeMethod: .workoutEvents,
            heartRateMethod: .samplesInWindow, heartRateSampleCount: rideRates.count,
            effortScore: 5, effortScoreKind: .estimated
        )

        let liftStart = local("2026-05-10", minutes: 18 * 60, berlin)
        let lift = WorkoutDTO(
            id: "00000000-0000-4000-8000-0000000000C3", type: .traditionalStrengthTraining,
            startDate: liftStart, endDate: liftStart.addingTimeInterval(2700), durationMinutes: 45,
            distanceKm: nil, activeEnergyKcal: 220, avgHeartRate: 118, maxHeartRate: 151, route: [],
            durationSeconds: 2700, sourceName: watch.name, sourceBundleID: watch.bundleID, elapsedSeconds: 2700,
            heartRateMethod: .workoutStatistics
        )

        for workout in [run, ride, lift] {
            dataset.add(
                WorkoutSampleDTO(
                    categoryID: "workouts", sourceName: workout.sourceName ?? watch.name,
                    sourceBundleID: workout.sourceBundleID ?? watch.bundleID, workout: workout
                ),
                to: "workouts"
            )
            dataset.add(
                quantity(ActivityRingsCategory.exerciseSubId, workout.startDate, workout.endDate, Double(workout.durationMinutes), .minute(), watch),
                to: "activity_rings"
            )
        }
    }

    static func write(_ tree: [String: Data], to directory: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: directory.path) {
            try manager.removeItem(at: directory)
        }
        for (path, data) in tree {
            let url = directory.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }

    static func readTree(at directory: URL) throws -> [String: Data] {
        let root = directory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return [:] }
        var tree: [String: Data] = [:]
        for case let url as URL in enumerator {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  url.lastPathComponent != ".DS_Store" else { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            tree[String(path.dropFirst(root.count))] = try Data(contentsOf: url)
        }
        return tree
    }

    static func visit(_ json: Any, _ body: (String, Any) -> Void) {
        if let object = json as? [String: Any] {
            for (key, value) in object {
                body(key, value)
                visit(value, body)
            }
        } else if let array = json as? [Any] {
            for element in array { visit(element, body) }
        }
    }
}
