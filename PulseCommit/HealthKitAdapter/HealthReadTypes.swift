import Foundation
import HealthKit

enum HealthReadTypes {
    static let categoryIds: [String] = [
        "steps",
        "distance_walking_running",
        "heart_rate",
        "resting_heart_rate",
        "hrv_sdnn",
        "vo2_max",
        "active_energy",
        "basal_energy",
        "activity_rings",
        "time_in_daylight",
        "sleep",
        "respiratory_rate",
        "wrist_temperature",
        "sleep_heart_rate",
        "workouts",
        "body_mass",
        "body_composition",
        "state_of_mind",
        "nutrition"
    ]

    static func all() -> Set<HKObjectType> {
        types(for: Set(categoryIds))
    }

    static func types(for categoryIds: Set<String>) -> Set<HKObjectType> {
        categoryIds.reduce(into: Set<HKObjectType>()) { result, id in
            result.formUnion(types(for: id))
        }
    }

    static func types(for categoryID: String) -> Set<HKObjectType> {
        switch categoryID {
        case "steps":
            return quantities(.stepCount)
        case "distance_walking_running":
            return quantities(.distanceWalkingRunning)
        case "heart_rate":
            return quantities(.heartRate)
        case "resting_heart_rate":
            return quantities(.restingHeartRate)
        case "hrv_sdnn":
            return quantities(.heartRateVariabilitySDNN)
        case "vo2_max":
            return quantities(.vo2Max)
        case "active_energy":
            return quantities(.activeEnergyBurned)
        case "basal_energy":
            return quantities(.basalEnergyBurned)
        case "activity_rings":
            return quantities(.appleStandTime, .appleExerciseTime)
        case "time_in_daylight":
            return quantities(.timeInDaylight)
        case "sleep":
            return [sleepAnalysis]
        case "respiratory_rate":
            return quantities(.respiratoryRate).union([sleepAnalysis])
        case "wrist_temperature":
            return quantities(.appleSleepingWristTemperature)
        case "sleep_heart_rate":
            return quantities(.heartRate).union([sleepAnalysis])
        case "workouts":
            return workoutTypes()
        case "body_mass":
            return quantities(.bodyMass)
        case "body_composition":
            return quantities(.bodyFatPercentage, .leanBodyMass)
        case "state_of_mind":
            if #available(iOS 18.0, *) {
                return [HKObjectType.stateOfMindType()]
            }
            return []
        case "nutrition":
            return Set(NutritionCategory.subtypes.compactMap { HKQuantityType.quantityType(forIdentifier: $0.identifier) })
        default:
            return []
        }
    }

    private static var sleepAnalysis: HKObjectType {
        HKCategoryType.categoryType(forIdentifier: .sleepAnalysis)!
    }

    private static func quantities(_ identifiers: HKQuantityTypeIdentifier...) -> Set<HKObjectType> {
        Set(identifiers.compactMap { HKQuantityType.quantityType(forIdentifier: $0) })
    }

    private static func workoutTypes() -> Set<HKObjectType> {
        var types: Set<HKObjectType> = [HKObjectType.workoutType(), HKSeriesType.workoutRoute()]
        types.formUnion(quantities(.heartRate, .heartRateRecoveryOneMinute))
        if #available(iOS 18.0, *) {
            types.formUnion(quantities(.workoutEffortScore, .estimatedWorkoutEffortScore))
        }
        return types
    }
}
