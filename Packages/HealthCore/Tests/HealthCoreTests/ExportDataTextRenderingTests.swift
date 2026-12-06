import XCTest
@testable import HealthCore

final class ExportDataTextRenderingTests: XCTestCase {
    private let day = SampleFixtures.iso("2026-05-14T00:00:00Z")

    private func snapshot(_ summaries: [String: SummaryFragment], workouts: [WorkoutDTO] = []) -> DailySnapshot {
        var snap = DailySnapshot(
            date: day,
            timezone: "UTC",
            generatedAt: SampleFixtures.iso("2026-05-14T22:00:00Z"),
            deviceName: "Synthetic iPhone",
            appVersion: "1.1.0"
        )
        snap.summaries = summaries
        snap.workouts = workouts
        return snap
    }

    private func sources(_ pairs: [(String, Double)]) -> [SourceTotal] {
        pairs.map { SourceTotal(sourceName: $0.0, sourceBundleID: "com.example.\($0.0.lowercased().replacingOccurrences(of: " ", with: "."))", total: $0.1) }
    }

    private var full: [String: SummaryFragment] {
        [
            "active_energy": SummaryFragment(
                metrics: ["total": .int(500)], unit: "kcal",
                sourceTotals: sources([("Synthetic Watch", 500), ("Example Jump App", 100)])
            ),
            "basal_energy": SummaryFragment(
                metrics: ["total": .int(1600)], unit: "kcal",
                sourceTotals: sources([("Synthetic Watch", 1500), ("Example Scale", 90), ("Example Phone", 50), ("Example Ring", 20), ("Example Band", 10)])
            ),
            "time_in_daylight": SummaryFragment(metrics: ["total": .int(45)], unit: "min"),
            "resting_heart_rate": SummaryFragment(
                metrics: ["value": .int(50), "baseline_bpm": .double(52), "deviation_bpm": .double(-2), "baseline_days": .int(20)],
                unit: "bpm"
            ),
            "hrv_sdnn": SummaryFragment(
                metrics: ["avg": .int(60), "sample_count": .int(3), "baseline_ms": .double(55), "deviation_ms": .double(5)],
                unit: "ms"
            ),
            "vo2_max": SummaryFragment(
                metrics: ["latest_value": .double(45), "latest_measured_at": .string("2026-05-11T08:40:00Z"), "latest_age_days": .int(3)],
                unit: "ml/kg·min"
            ),
            "sleep_heart_rate": SummaryFragment(
                metrics: ["min": .int(45), "avg": .int(52), "sample_count": .int(40), "min_at": .string("2026-05-14T03:10:00Z")],
                unit: "bpm"
            ),
            "body_mass": SummaryFragment(
                metrics: [
                    "value": .double(80), "measured_at": .string("2026-05-14T07:10:00Z"),
                    "baseline_kg": .double(80.5), "deviation_kg": .double(-0.5)
                ],
                unit: "kg"
            ),
            "body_composition": SummaryFragment(
                metrics: ["body_fat_percent": .double(20), "lean_mass_kg": .double(60)],
                unit: "mixed"
            )
        ]
    }

    private var bare: [String: SummaryFragment] {
        [
            "active_energy": SummaryFragment(
                metrics: ["total": .int(500)], unit: "kcal",
                sourceTotals: sources([("Synthetic Watch", 500)])
            ),
            "resting_heart_rate": SummaryFragment(
                metrics: ["value": .int(50), "baseline_days": .int(3), "baseline_minimum_days": .int(7)],
                unit: "bpm"
            ),
            "hrv_sdnn": SummaryFragment(metrics: ["avg": .int(60), "sample_count": .int(3)], unit: "ms"),
            "vo2_max": SummaryFragment(
                metrics: ["value": .double(44.6), "latest_value": .double(44.6), "latest_measured_at": .string("2026-05-14T08:40:00Z"), "latest_age_days": .int(0)],
                unit: "ml/kg·min"
            ),
            "body_mass": SummaryFragment(metrics: ["value": .double(78.4)], unit: "kg")
        ]
    }

    private func github(_ snap: DailySnapshot) -> String {
        SummaryMarkdownSerializer().serialize(snap, verbosity: .standard, flavor: .github)
    }

    private func telegram(_ snap: DailySnapshot) -> String {
        SummaryMarkdownSerializer().serialize(snap, verbosity: .standard, flavor: .telegramV2)
    }

    private func telegramRow(_ out: String, _ label: String) -> String? {
        out.components(separatedBy: "\n").first { $0.hasPrefix("  \(label)  ") || $0.hasPrefix("  \(label) ") }
            .map { String($0.dropFirst(2 + label.count)).trimmingCharacters(in: .whitespaces) }
    }

    func test_github_rendersEveryNewRow() {
        let out = github(snapshot(full))
        XCTAssertTrue(out.contains("• Active energy: 500 kcal\n• Per source (not additive): Synthetic Watch 500 · Example Jump App 100 kcal\n"), out)
        XCTAssertTrue(out.contains("• Resting energy: 1600 kcal\n• Per source (not additive): Synthetic Watch 1500 · Example Scale 90 · Example Phone 50 kcal · +2 more\n"), out)
        XCTAssertTrue(out.contains("• Total energy: 2100 kcal"), out)
        XCTAssertTrue(out.contains("• Daylight: 45 min"), out)
        XCTAssertTrue(out.contains("• Resting HR: 50 bpm · 28d baseline 52.0 (-2.0)"), out)
        XCTAssertTrue(out.contains("• HRV (SDNN): 60 ms · 28d baseline 55.0 (+5.0)"), out)
        XCTAssertTrue(out.contains("• VO₂ max: 45.0 (measured 2026-05-11, 3 d ago)"), out)
        XCTAssertTrue(out.contains("• Sleeping HR: min 45 · avg 52 bpm"), out)
        XCTAssertTrue(out.contains("• Weight: 80 kg at 07:10 · 28d baseline 80.50 (-0.50)"), out)
        XCTAssertTrue(out.contains("• Body fat: 20.0 % · Lean mass: 60.00 kg"), out)
    }

    func test_github_omitsNewRowsWithoutTheirKeys() {
        let out = github(snapshot(bare))
        XCTAssertFalse(out.contains("Per source"), out)
        XCTAssertFalse(out.contains("Resting energy"), out)
        XCTAssertFalse(out.contains("Total energy"), out)
        XCTAssertFalse(out.contains("Daylight"), out)
        XCTAssertFalse(out.contains("baseline"), out)
        XCTAssertFalse(out.contains("measured"), out)
        XCTAssertFalse(out.contains("Sleeping HR"), out)
        XCTAssertFalse(out.contains("Body fat"), out)
        XCTAssertFalse(out.contains("Lean mass"), out)
        XCTAssertTrue(out.contains("• Resting HR: 50 bpm\n"), out)
        XCTAssertTrue(out.contains("• HRV (SDNN): 60 ms\n"), out)
        XCTAssertTrue(out.contains("• VO₂ max: 44.6\n"), out)
        XCTAssertTrue(out.contains("• Weight: 78.4 kg\n"), out)
    }

    func test_github_bodySectionRendersWithoutWeight() {
        let out = github(snapshot(["body_composition": SummaryFragment(metrics: ["lean_mass_kg": .double(60.123)], unit: "mixed")]))
        XCTAssertTrue(out.contains("⚖️ *Body*\n• Lean mass: 60.12 kg"), out)
        XCTAssertFalse(out.contains("Weight"), out)
        XCTAssertFalse(out.contains("Body fat"), out)
    }

    func test_github_heartSectionRendersCarriedVO2Alone() {
        let out = github(snapshot(["vo2_max": full["vo2_max"]!]))
        XCTAssertTrue(out.contains("❤️ *Heart*\n• VO₂ max: 45.0 (measured 2026-05-11, 3 d ago)"), out)
    }

    func test_github_carriedVO2MeasuredBeforeFromSaysToday() {
        let fragment = SummaryFragment(
            metrics: ["latest_value": .double(45.2), "latest_measured_at": .string("2026-05-14T00:10:00Z"), "latest_age_days": .int(0)],
            unit: "ml/kg·min"
        )
        XCTAssertTrue(github(snapshot(["vo2_max": fragment])).contains("• VO₂ max: 45.2 (measured 2026-05-14, today)"))
    }

    func test_telegram_rendersEveryNewRow() {
        let out = telegram(snapshot(full))
        XCTAssertEqual(telegramRow(out, "Resting energy"), "1600 kcal", out)
        XCTAssertEqual(telegramRow(out, "Total energy"), "2100 kcal", out)
        XCTAssertEqual(telegramRow(out, "Daylight"), "45 min", out)
        XCTAssertEqual(telegramRow(out, "Resting HR"), "50 bpm · 28d baseline 52.0 (-2.0)", out)
        XCTAssertEqual(telegramRow(out, "HRV (SDNN)"), "60 ms · 3 measurements · 28d baseline 55.0 (+5.0)", out)
        XCTAssertEqual(telegramRow(out, "VO₂ max"), "45.0 (measured 2026-05-11, 3 d ago)", out)
        XCTAssertEqual(telegramRow(out, "Sleeping HR"), "min 45 · avg 52 bpm", out)
        XCTAssertEqual(telegramRow(out, "Weight"), "80 kg at 07:10 · 28d baseline 80.50 (-0.50)", out)
        XCTAssertEqual(telegramRow(out, "Body fat"), "20.0 %", out)
        XCTAssertEqual(telegramRow(out, "Lean mass"), "60.00 kg", out)
        let perSource = out.components(separatedBy: "\n").filter { $0.hasPrefix("  Per source (not additive)") }
        XCTAssertEqual(perSource.count, 2, out)
        XCTAssertTrue(out.contains("Active energy"), out)
        let lines = out.components(separatedBy: "\n")
        let active = lines.firstIndex { $0.hasPrefix("  Active energy") }!
        let resting = lines.firstIndex { $0.hasPrefix("  Resting energy") }!
        XCTAssertTrue(lines[active + 1].hasSuffix("Synthetic Watch 500 · Example Jump App 100 kcal"), out)
        XCTAssertTrue(lines[resting + 1].hasSuffix("Synthetic Watch 1500 · Example Scale 90 · Example Phone 50 kcal · +2 more"), out)
    }

    func test_telegram_omitsNewRowsWithoutTheirKeys() {
        let out = telegram(snapshot(bare))
        XCTAssertFalse(out.contains("Per source"), out)
        XCTAssertFalse(out.contains("Resting energy"), out)
        XCTAssertFalse(out.contains("Total energy"), out)
        XCTAssertFalse(out.contains("Daylight"), out)
        XCTAssertFalse(out.contains("baseline"), out)
        XCTAssertFalse(out.contains("measured 2026"), out)
        XCTAssertFalse(out.contains("Sleeping HR"), out)
        XCTAssertFalse(out.contains("Body fat"), out)
        XCTAssertFalse(out.contains("Lean mass"), out)
        XCTAssertEqual(telegramRow(out, "Resting HR"), "50 bpm", out)
        XCTAssertEqual(telegramRow(out, "VO₂ max"), "44.6", out)
        XCTAssertEqual(telegramRow(out, "Weight"), "78.4 kg", out)
    }

    func test_omittedSourcesCountTowardMore() {
        let many = (1...22).map { ("Source \($0)", Double(100 - $0)) }
        let fragment = SummaryFragment(metrics: ["total": .int(1800)], unit: "kcal", sourceTotals: sources(many))
        let out = github(snapshot(["active_energy": fragment]))
        XCTAssertTrue(out.contains("Source 1 99 · Source 2 98 · Source 3 97 kcal · +19 more"), out)
    }

    private func workout(
        heartRateMethod: WorkoutDTO.HeartRateMethod? = .workoutStatistics,
        elapsed: Double? = 4_200,
        moving: Double? = 3_300
    ) -> WorkoutDTO {
        let start = SampleFixtures.iso("2026-05-14T07:00:00Z")
        return WorkoutDTO(
            id: "00000000-0000-4000-8000-000000000001", type: .outdoorCycling,
            startDate: start, endDate: start.addingTimeInterval(4_200), durationMinutes: 60,
            distanceKm: 20, activeEnergyKcal: 500, avgHeartRate: 140, maxHeartRate: 170, route: [],
            durationSeconds: 3_600, distanceMeters: 20_000,
            sourceName: "Synthetic Watch", sourceBundleID: "com.example.watch",
            elapsedSeconds: elapsed, movingSeconds: moving, movingTimeMethod: moving == nil ? nil : .workoutEvents,
            heartRateMethod: heartRateMethod, heartRateSampleCount: heartRateMethod == .samplesInWindow ? 12 : nil,
            effortScore: 7, effortScoreKind: .rated, heartRateRecoveryOneMinuteBPM: 20
        )
    }

    func test_dailyWorkoutLinesIncludeSourceTimesEffortAndRecovery() {
        let out = github(snapshot([:], workouts: [workout(heartRateMethod: .samplesInWindow)]))
        let lines = out.components(separatedBy: "\n")
        let title = lines.firstIndex { $0.hasPrefix("• Outdoor Cycling") }!
        XCTAssertEqual(Array(lines[(title + 1)...(title + 7)]), [
            "  Time (UTC): 07:00–08:10",
            "  Source: Synthetic Watch",
            "  Duration: 1h 0m 0s · Distance: 20 km",
            "  Elapsed: 1h 10m 0s · Moving: 55m 0s",
            "  Avg speed: 20 km/h · Active energy: 500 kcal",
            "  Heart rate: avg 140 bpm · max 170 bpm (samples in workout window)",
            "  Effort: 7.0 (rated)"
        ], out)
        XCTAssertEqual(lines[title + 8], "  HR recovery (1 min): 20 bpm", out)
        let telegramOut = telegram(snapshot([:], workouts: [workout()]))
        XCTAssertTrue(telegramOut.contains("    Source: Synthetic Watch"), telegramOut)
        XCTAssertTrue(telegramOut.contains("    Effort: 7.0 (rated)"), telegramOut)
        XCTAssertTrue(telegramOut.contains("    HR recovery (1 min): 20 bpm"), telegramOut)
        XCTAssertTrue(telegramOut.contains("    Heart rate: avg 140 bpm · max 170 bpm\n"), telegramOut)
    }

    func test_elapsedAndMovingNeedASixtySecondDifference() {
        let close = github(snapshot([:], workouts: [workout(elapsed: 3_659, moving: 3_541)]))
        XCTAssertFalse(close.contains("Elapsed"), close)
        XCTAssertFalse(close.contains("Moving"), close)
        let elapsedOnly = github(snapshot([:], workouts: [workout(elapsed: 3_660, moving: nil)]))
        XCTAssertTrue(elapsedOnly.contains("  Elapsed: 1h 1m 0s\n"), elapsedOnly)
        let movingOnly = github(snapshot([:], workouts: [workout(elapsed: 3_600, moving: 3_540)]))
        XCTAssertTrue(movingOnly.contains("  Moving: 59m 0s\n"), movingOnly)
    }

    func test_estimatedEffortIsLabelled() {
        let estimated = workout().replacing(effortScore: 4.5, effortScoreKind: .estimated)
        XCTAssertTrue(github(snapshot([:], workouts: [estimated])).contains("  Effort: 4.5 (estimated)"))
    }

    func test_workoutWithoutNewFieldsRendersAsBefore() {
        let start = SampleFixtures.iso("2026-05-14T07:00:00Z")
        let plain = WorkoutDTO(
            id: "id", type: .walking, startDate: start, endDate: start.addingTimeInterval(1_800), durationMinutes: 30,
            distanceKm: nil, activeEnergyKcal: nil, avgHeartRate: nil, maxHeartRate: nil, route: [], durationSeconds: 1_800
        )
        let out = github(snapshot([:], workouts: [plain]))
        for absent in ["Source", "Elapsed", "Moving", "Effort", "HR recovery", "samples in workout window"] {
            XCTAssertFalse(out.contains(absent), "\(absent): \(out)")
        }
    }

    func test_instantMessageNeverContainsSourceEffortOrRecovery() {
        let message = AutomaticWorkoutMessageRenderer().render(
            workout: workout(heartRateMethod: .samplesInWindow),
            timeZoneIdentifier: "UTC"
        )
        XCTAssertFalse(message.contains("Source"), message)
        XCTAssertFalse(message.contains("Synthetic Watch"), message)
        XCTAssertFalse(message.contains("Effort"), message)
        XCTAssertFalse(message.contains("HR recovery"), message)
        XCTAssertFalse(message.contains("recovery"), message)
        XCTAssertTrue(message.contains("Elapsed: 1h 10m 0s · Moving: 55m 0s"), message)
        XCTAssertTrue(message.contains("\\(samples in workout window\\)"), message)
    }
}
