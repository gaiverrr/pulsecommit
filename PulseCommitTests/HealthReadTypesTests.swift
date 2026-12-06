import XCTest
import HealthKit
@testable import PulseCommit

final class HealthReadTypesTests: XCTestCase {
    private static let newCategoryIds: Set<String> = [
        "basal_energy", "time_in_daylight", "sleep_heart_rate", "body_composition"
    ]

    private var everyCategoryId: Set<String> {
        Set(DefaultRegistryFactory.make(store: NullStore()).all.map(\.id))
            .union(PreferencesStore.defaultCategoryIds)
            .union(Self.newCategoryIds)
    }

    private func quantity(_ id: HKQuantityTypeIdentifier) -> HKObjectType {
        HKQuantityType.quantityType(forIdentifier: id)!
    }

    private var sleep: HKObjectType { HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)! }

    func test_everyRegistryDefaultAndNewCategoryHasReadTypes() {
        for id in everyCategoryId {
            XCTAssertFalse(HealthReadTypes.types(for: id).isEmpty, "no read types for \(id)")
            XCTAssertTrue(HealthReadTypes.types(for: id).isSubset(of: HealthReadTypes.all()), id)
        }
    }

    func test_unknownCategoryHasNoReadTypes() {
        XCTAssertTrue(HealthReadTypes.types(for: "not_a_category").isEmpty)
    }

    func test_allKeepsEveryTypeRequestedBefore11AndAddsTheNewOnes() {
        var expected: Set<HKObjectType> = [
            quantity(.stepCount), quantity(.distanceWalkingRunning), quantity(.heartRate),
            quantity(.restingHeartRate), quantity(.heartRateVariabilitySDNN), quantity(.respiratoryRate),
            quantity(.appleSleepingWristTemperature), quantity(.vo2Max), quantity(.activeEnergyBurned),
            quantity(.appleExerciseTime), quantity(.appleStandTime), quantity(.bodyMass),
            quantity(.dietaryEnergyConsumed), quantity(.dietaryProtein), quantity(.dietaryCarbohydrates),
            quantity(.dietaryFatTotal), quantity(.dietaryFiber), quantity(.dietarySugar),
            quantity(.dietaryWater), quantity(.dietaryCaffeine),
            sleep, HKObjectType.workoutType(), HKSeriesType.workoutRoute(),
            quantity(.basalEnergyBurned), quantity(.timeInDaylight), quantity(.bodyFatPercentage),
            quantity(.leanBodyMass), quantity(.heartRateRecoveryOneMinute)
        ]
        if #available(iOS 18.0, *) {
            expected.insert(HKObjectType.stateOfMindType())
            expected.insert(quantity(.workoutEffortScore))
            expected.insert(quantity(.estimatedWorkoutEffortScore))
        }
        XCTAssertEqual(HealthReadTypes.all(), expected)
        XCTAssertEqual(HealthAuthorizationView.readTypes(), HealthReadTypes.all())
    }

    func test_newCategoriesReadTheirOwnTypes() {
        XCTAssertEqual(HealthReadTypes.types(for: "basal_energy"), [quantity(.basalEnergyBurned)])
        XCTAssertEqual(HealthReadTypes.types(for: "time_in_daylight"), [quantity(.timeInDaylight)])
        XCTAssertEqual(HealthReadTypes.types(for: "sleep_heart_rate"), [sleep, quantity(.heartRate)])
        XCTAssertEqual(
            HealthReadTypes.types(for: "body_composition"),
            [quantity(.bodyFatPercentage), quantity(.leanBodyMass)]
        )
    }

    func test_workoutsReadRecoveryAndEffort() {
        let workouts = HealthReadTypes.types(for: "workouts")
        XCTAssertTrue(workouts.isSuperset(of: [
            HKObjectType.workoutType(), HKSeriesType.workoutRoute(),
            quantity(.heartRate), quantity(.heartRateRecoveryOneMinute)
        ]))
        if #available(iOS 18.0, *) {
            XCTAssertTrue(workouts.contains(quantity(.workoutEffortScore)))
            XCTAssertTrue(workouts.contains(quantity(.estimatedWorkoutEffortScore)))
        }
    }

    func test_setOfCategoriesIsTheUnionOfTheirTypes() {
        XCTAssertEqual(
            HealthReadTypes.types(for: ["steps", "sleep", "unknown"]),
            [quantity(.stepCount), sleep]
        )
        XCTAssertTrue(HealthReadTypes.types(for: Set<String>()).isEmpty)
    }

    func test_everyRegistryDefaultAndNewCategoryHasACoverageCase() throws {
        let checker = HealthHistoryCoverageChecker(
            provider: UnlimitedHistoryDateProvider(),
            timezone: TimeZone(identifier: "UTC")!
        )
        let from = Date(timeIntervalSince1970: 1_700_000_000)
        for id in everyCategoryId {
            XCTAssertNoThrow(try checker.requirements(from: from, enabledCategoryIds: [id]), id)
        }
    }

    func test_newCategoriesRequiredStarts() throws {
        let checker = HealthHistoryCoverageChecker(
            provider: UnlimitedHistoryDateProvider(),
            timezone: TimeZone(identifier: "UTC")!
        )
        let from = Date(timeIntervalSince1970: 1_700_000_000)
        let dayBefore = from.addingTimeInterval(-86_400)

        XCTAssertEqual(try checker.requirements(from: from, enabledCategoryIds: ["basal_energy"]),
                       [quantity(.basalEnergyBurned): from])
        XCTAssertEqual(try checker.requirements(from: from, enabledCategoryIds: ["time_in_daylight"]),
                       [quantity(.timeInDaylight): from])
        XCTAssertEqual(try checker.requirements(from: from, enabledCategoryIds: ["body_composition"]),
                       [quantity(.bodyFatPercentage): from, quantity(.leanBodyMass): from])
        XCTAssertEqual(try checker.requirements(from: from, enabledCategoryIds: ["sleep_heart_rate"]),
                       [sleep: dayBefore, quantity(.heartRate): dayBefore])
    }

    func test_existingCategoriesRequiredStartsAreUnchanged() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let checker = HealthHistoryCoverageChecker(
            provider: UnlimitedHistoryDateProvider(),
            timezone: calendar.timeZone
        )
        let from = Date(timeIntervalSince1970: 1_700_000_000)
        let dayBefore = from.addingTimeInterval(-86_400)
        let wristStart = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: from))!

        var expected: [String: [HKObjectType: Date]] = [
            "steps": [quantity(.stepCount): from],
            "distance_walking_running": [quantity(.distanceWalkingRunning): from],
            "heart_rate": [quantity(.heartRate): from],
            "resting_heart_rate": [quantity(.restingHeartRate): from],
            "hrv_sdnn": [quantity(.heartRateVariabilitySDNN): from],
            "vo2_max": [quantity(.vo2Max): from],
            "active_energy": [quantity(.activeEnergyBurned): from],
            "activity_rings": [quantity(.appleStandTime): from, quantity(.appleExerciseTime): from],
            "sleep": [sleep: dayBefore],
            "respiratory_rate": [quantity(.respiratoryRate): dayBefore, sleep: dayBefore],
            "wrist_temperature": [quantity(.appleSleepingWristTemperature): wristStart],
            "workouts": [
                HKObjectType.workoutType(): from,
                HKSeriesType.workoutRoute(): from,
                quantity(.heartRate): from
            ],
            "body_mass": [quantity(.bodyMass): from],
            "nutrition": Dictionary(uniqueKeysWithValues: [
                HKQuantityTypeIdentifier.dietaryEnergyConsumed, .dietaryProtein, .dietaryCarbohydrates,
                .dietaryFatTotal, .dietaryFiber, .dietarySugar, .dietaryWater, .dietaryCaffeine
            ].map { (quantity($0), from) })
        ]
        if #available(iOS 18.0, *) {
            expected["state_of_mind"] = [HKObjectType.stateOfMindType(): from]
        }

        for (id, starts) in expected {
            XCTAssertEqual(try checker.requirements(from: from, enabledCategoryIds: [id]), starts, id)
        }
    }

    func test_unknownCategoryStillFailsTheCoverageCheck() {
        let checker = HealthHistoryCoverageChecker(
            provider: UnlimitedHistoryDateProvider(),
            timezone: TimeZone(identifier: "UTC")!
        )
        XCTAssertThrowsError(
            try checker.requirements(from: Date(timeIntervalSince1970: 1_700_000_000), enabledCategoryIds: ["unknown"])
        )
    }
}

private struct UnlimitedHistoryDateProvider: HealthHistoryDateProviding {
    var supportsLimitedHistoryLookup: Bool { true }

    func earliestAuthorizedSampleDates(for types: Set<HKObjectType>) async throws -> [HKObjectType: Date]? {
        [:]
    }
}
