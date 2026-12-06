import XCTest
@testable import HealthCore

final class WorkoutTypeTests: XCTestCase {
    private let originalRawValues = [
        "outdoor_run", "indoor_run", "outdoor_cycling", "indoor_cycling",
        "functional_strength_training", "traditional_strength_training",
        "walking", "hiking", "yoga", "swimming", "other"
    ]

    private func workout(_ type: WorkoutDTO.WorkoutType) -> WorkoutDTO {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return WorkoutDTO(
            id: "00000000-0000-4000-8000-000000000001",
            type: type,
            startDate: start,
            endDate: start.addingTimeInterval(1_800),
            durationMinutes: 30,
            distanceKm: nil,
            activeEnergyKcal: nil,
            avgHeartRate: nil,
            maxHeartRate: nil,
            route: []
        )
    }

    private func title(_ type: WorkoutDTO.WorkoutType) -> String? {
        WorkoutDetailFormatter(
            timeZoneIdentifier: "UTC",
            includesDate: false,
            includesHeartRateZones: false,
            includesSource: false,
            includesEffort: false,
            includesRecovery: false,
            remainderStyle: .omitted
        ).lines(for: workout(type)).first
    }

    func test_originalRawValuesAreKept() {
        for raw in originalRawValues {
            XCTAssertNotNil(WorkoutDTO.WorkoutType(rawValue: raw), raw)
        }
    }

    func test_everyRawValueIsUniqueSnakeCase() {
        let raws = WorkoutDTO.WorkoutType.allCases.map(\.rawValue)
        XCTAssertEqual(raws.count, 83)
        XCTAssertEqual(Set(raws).count, raws.count)
        for raw in raws {
            XCTAssertNotNil(raw.range(of: "^[a-z]+(_[a-z]+)*$", options: .regularExpression), raw)
        }
    }

    func test_formatterTitles() {
        XCTAssertEqual(title(.basketball), "Basketball")
        XCTAssertEqual(title(.jumpRope), "Jump Rope")
        XCTAssertEqual(title(.highIntensityIntervalTraining), "High Intensity Interval Training")
        XCTAssertEqual(title(.outdoorRun), "Outdoor Run")
        XCTAssertEqual(title(.other), "Workout")
    }

    func test_everyNamedTypeHasItsOwnTitle() {
        let named = WorkoutDTO.WorkoutType.allCases.filter { $0 != .other }
        let titles = named.compactMap(title)
        XCTAssertEqual(titles.count, named.count)
        XCTAssertFalse(titles.contains("Workout"))
        XCTAssertEqual(Set(titles).count, titles.count)
    }

    func test_decodesOldPersistedValue() throws {
        let data = Data(#"["outdoor_run","functional_strength_training","other"]"#.utf8)
        let decoded = try JSONDecoder().decode([WorkoutDTO.WorkoutType].self, from: data)
        XCTAssertEqual(decoded, [.outdoorRun, .functionalStrengthTraining, .other])
    }

    func test_unknownRawValueDecodesAsOther() throws {
        let data = Data(#"["future_sport","basketball"]"#.utf8)
        let decoded = try JSONDecoder().decode([WorkoutDTO.WorkoutType].self, from: data)
        XCTAssertEqual(decoded, [.other, .basketball])
    }

    func test_workoutWithUnknownTypeDecodesWithoutDroppingTheRecord() throws {
        let encoded = try JSONEncoder().encode(workout(.basketball))
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        let replaced = json.replacingOccurrences(of: "\"basketball\"", with: "\"future_sport\"")
        XCTAssertNotEqual(json, replaced)
        let decoded = try JSONDecoder().decode(WorkoutDTO.self, from: Data(replaced.utf8))
        XCTAssertEqual(decoded.type, .other)
        XCTAssertEqual(decoded.id, "00000000-0000-4000-8000-000000000001")
    }

    func test_encodesRawValue() throws {
        let data = try JSONEncoder().encode([WorkoutDTO.WorkoutType.jumpRope])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"["jump_rope"]"#)
    }

    func test_workoutFileUsesNewTypeSlug() throws {
        let files = try WorkoutFilesSerializer().serialize(workouts: [workout(.basketball), workout(.jumpRope)])
        XCTAssertEqual(files.map(\.path), [
            "workouts/00000000-0000-4000-8000-000000000001-basketball.json",
            "workouts/00000000-0000-4000-8000-000000000001-jump-rope.json"
        ])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: files[0].data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "basketball")
    }

    func test_newTypesDoNotDerivePaceOrSpeed() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let dto = WorkoutDTO(
            id: "x", type: .handCycling, startDate: start,
            endDate: start.addingTimeInterval(3_600), durationMinutes: 60,
            distanceKm: 20, activeEnergyKcal: nil, avgHeartRate: nil,
            maxHeartRate: nil, route: [], durationSeconds: 3_600,
            distanceMeters: 20_000
        )
        XCTAssertNil(dto.averagePaceSecondsPerKilometer)
        XCTAssertNil(dto.averageSpeedKilometersPerHour)
    }
}
