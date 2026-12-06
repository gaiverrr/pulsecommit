import Foundation
import HealthCore

public enum DefaultRegistryFactory {
    public static func make(store: any HealthStoreAuthorizing, timezone: TimeZone = .current, zoneConfiguration: HeartRateZoneConfiguration? = nil) -> CategoryRegistry {
        let history = store as? any HealthHistoryDateProviding
        return CategoryRegistry(categories: [
            StepsCategory(store: store),
            DistanceWalkingRunningCategory(store: store),
            HeartRateCategory(store: store),
            RestingHeartRateCategory(store: store, timezone: timezone, history: history),
            HRVCategory(store: store, timezone: timezone, history: history),
            VO2MaxCategory(store: store, timezone: timezone),
            ActiveEnergyCategory(store: store),
            BasalEnergyCategory(store: store),
            ActivityRingsCategory(store: store),
            TimeInDaylightCategory(store: store),
            SleepCategory(store: store),
            RespiratoryRateCategory(store: store),
            WristTemperatureCategory(store: store, timezone: timezone),
            SleepHeartRateCategory(store: store, timezone: timezone),
            WorkoutsCategory(store: store, zoneConfiguration: zoneConfiguration),
            BodyMassCategory(store: store, timezone: timezone, history: history),
            BodyCompositionCategory(store: store),
            StateOfMindCategory(store: store),
            NutritionCategory(store: store)
        ])
    }
}
