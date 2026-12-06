import Foundation
import HealthKit
import HealthCore

public enum HKWorkoutMapping {
    public static func mapType(activity: HKWorkoutActivityType, isIndoor: Bool) -> WorkoutDTO.WorkoutType {
        switch activity.rawValue {
        case 14, 15: return .cardioDance
        case 30: return .mixedCardio
        default: break
        }
        switch activity {
        case .running:
            return isIndoor ? .indoorRun : .outdoorRun
        case .cycling:
            return isIndoor ? .indoorCycling : .outdoorCycling
        case .functionalStrengthTraining:
            return .functionalStrengthTraining
        case .traditionalStrengthTraining:
            return .traditionalStrengthTraining
        case .walking:
            return .walking
        case .hiking:
            return .hiking
        case .yoga:
            return .yoga
        case .swimming:
            return .swimming
        case .americanFootball: return .americanFootball
        case .archery: return .archery
        case .australianFootball: return .australianFootball
        case .badminton: return .badminton
        case .baseball: return .baseball
        case .basketball: return .basketball
        case .bowling: return .bowling
        case .boxing: return .boxing
        case .climbing: return .climbing
        case .cricket: return .cricket
        case .crossTraining: return .crossTraining
        case .curling: return .curling
        case .elliptical: return .elliptical
        case .equestrianSports: return .equestrianSports
        case .fencing: return .fencing
        case .fishing: return .fishing
        case .golf: return .golf
        case .gymnastics: return .gymnastics
        case .handball: return .handball
        case .hockey: return .hockey
        case .hunting: return .hunting
        case .lacrosse: return .lacrosse
        case .martialArts: return .martialArts
        case .mindAndBody: return .mindAndBody
        case .paddleSports: return .paddleSports
        case .play: return .play
        case .preparationAndRecovery: return .preparationAndRecovery
        case .racquetball: return .racquetball
        case .rowing: return .rowing
        case .rugby: return .rugby
        case .sailing: return .sailing
        case .skatingSports: return .skatingSports
        case .snowSports: return .snowSports
        case .soccer: return .soccer
        case .softball: return .softball
        case .squash: return .squash
        case .stairClimbing: return .stairClimbing
        case .surfingSports: return .surfingSports
        case .tableTennis: return .tableTennis
        case .tennis: return .tennis
        case .trackAndField: return .trackAndField
        case .volleyball: return .volleyball
        case .waterFitness: return .waterFitness
        case .waterPolo: return .waterPolo
        case .waterSports: return .waterSports
        case .wrestling: return .wrestling
        case .barre: return .barre
        case .coreTraining: return .coreTraining
        case .crossCountrySkiing: return .crossCountrySkiing
        case .downhillSkiing: return .downhillSkiing
        case .flexibility: return .flexibility
        case .highIntensityIntervalTraining: return .highIntensityIntervalTraining
        case .jumpRope: return .jumpRope
        case .kickboxing: return .kickboxing
        case .pilates: return .pilates
        case .snowboarding: return .snowboarding
        case .stairs: return .stairs
        case .stepTraining: return .stepTraining
        case .wheelchairWalkPace: return .wheelchairWalkPace
        case .wheelchairRunPace: return .wheelchairRunPace
        case .taiChi: return .taiChi
        case .mixedCardio: return .mixedCardio
        case .handCycling: return .handCycling
        case .discSports: return .discSports
        case .fitnessGaming: return .fitnessGaming
        case .cardioDance: return .cardioDance
        case .socialDance: return .socialDance
        case .pickleball: return .pickleball
        case .cooldown: return .cooldown
        case .swimBikeRun: return .swimBikeRun
        case .transition: return .transition
        case .underwaterDiving: return .underwaterDiving
        default:
            return .other
        }
    }

    public static func map(_ workout: HKWorkout, route: [RoutePointDTO] = [], heartRateZones: WorkoutHeartRateZones? = nil) -> WorkoutDTO {
        let isIndoor = (workout.metadata?[HKMetadataKeyIndoorWorkout] as? Bool) ?? false
        let type = mapType(activity: workout.workoutActivityType, isIndoor: isIndoor)
        let elapsedSeconds = workout.endDate.timeIntervalSince(workout.startDate)
        let durationSeconds = positiveFinite(workout.duration).flatMap {
            $0 <= elapsedSeconds + 1 ? $0 : nil
        }
        let durationMinutes = durationSeconds.flatMap { safeRoundedInt($0 / 60) } ?? 0

        let distanceMeters = positiveFinite(workout.totalDistance?.doubleValue(for: .meter()))
        let distanceKm = distanceMeters.map { (($0 / 1_000) * 100).rounded() / 100 }

        let energyKcal = positiveFinite(workout.totalEnergyBurned?.doubleValue(for: .kilocalorie()))?.rounded()

        let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate)!
        let statistics = workout.statistics(for: heartRateType)
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let heartRate = statisticsHeartRate(
            average: statistics?.averageQuantity()?.doubleValue(for: bpm),
            maximum: statistics?.maximumQuantity()?.doubleValue(for: bpm)
        )
        let moving = movingSeconds(
            start: workout.startDate,
            end: workout.endDate,
            events: workout.workoutEvents ?? [],
            elapsedSeconds: positiveFinite(elapsedSeconds)
        )
        let source = workout.sourceRevision.source

        return WorkoutDTO(
            id: workout.uuid.uuidString,
            type: type,
            startDate: workout.startDate,
            endDate: workout.endDate,
            durationMinutes: durationMinutes,
            distanceKm: distanceKm,
            activeEnergyKcal: energyKcal,
            avgHeartRate: heartRate.average,
            maxHeartRate: heartRate.maximum,
            route: route,
            heartRateZones: heartRateZones,
            durationSeconds: durationSeconds,
            distanceMeters: distanceMeters,
            recordedIntervals: mapRecordedIntervals(
                workout.workoutEvents,
                workoutStart: workout.startDate,
                workoutEnd: workout.endDate
            ),
            sourceName: source.name,
            sourceBundleID: source.bundleIdentifier,
            elapsedSeconds: positiveFinite(elapsedSeconds),
            movingSeconds: moving,
            movingTimeMethod: moving == nil ? nil : .workoutEvents,
            heartRateMethod: heartRate.method
        )
    }

    static func statisticsHeartRate(
        average: Double?,
        maximum: Double?
    ) -> (average: Double?, maximum: Double?, method: WorkoutDTO.HeartRateMethod?) {
        let average = positiveFinite(average)
        return (average, positiveFinite(maximum), average == nil ? nil : .workoutStatistics)
    }

    static func movingSeconds(start: Date, end: Date, events: [HKWorkoutEvent], elapsedSeconds: Double?) -> Double? {
        let hasPause = events.contains { event in
            let time = event.dateInterval.start
            return (event.type == .pause || event.type == .motionPaused) && time >= start && time <= end
        }
        guard hasPause else { return nil }
        let total = workoutActiveIntervals(start: start, end: end, events: events).reduce(0) { $0 + $1.duration }
        return validMovingSeconds(total, elapsedSeconds: elapsedSeconds)
    }

    static func validMovingSeconds(_ seconds: Double, elapsedSeconds: Double?) -> Double? {
        guard let elapsedSeconds, let seconds = positiveFinite(seconds), seconds <= elapsedSeconds + 1 else { return nil }
        return seconds
    }

    private static func positiveFinite(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private static func safeRoundedInt(_ value: Double) -> Int? {
        guard value.isFinite else { return nil }
        return Int(exactly: value.rounded())
    }

    static func mapRecordedIntervals(
        _ events: [HKWorkoutEvent]?,
        workoutStart: Date,
        workoutEnd: Date
    ) -> [WorkoutRecordedIntervalDTO]? {
        guard let events else { return nil }
        let intervals = events.enumerated().compactMap { index, event -> (Int, WorkoutRecordedIntervalDTO)? in
            let kind: WorkoutRecordedIntervalDTO.Kind
            switch event.type {
            case .lap: kind = .lap
            case .segment: kind = .segment
            default: return nil
            }

            let interval = event.dateInterval
            guard interval.start >= workoutStart,
                  interval.end <= workoutEnd,
                  interval.end > interval.start,
                  interval.duration.isFinite,
                  interval.duration > 0 else {
                return nil
            }
            return (
                index,
                WorkoutRecordedIntervalDTO(
                    kind: kind,
                    startDate: interval.start,
                    endDate: interval.end,
                    durationSeconds: interval.duration
                )
            )
        }
        .sorted { lhs, rhs in
            if lhs.1.startDate != rhs.1.startDate { return lhs.1.startDate < rhs.1.startDate }
            return lhs.0 < rhs.0
        }
        .map(\.1)

        return intervals.isEmpty ? nil : intervals
    }
}

public func fetchWorkouts(
    store: HealthStoreAuthorizing,
    from: Date,
    to: Date
) async throws -> [HKWorkout] {
    let predicate = HKQuery.predicateForSamples(withStart: from, end: to, options: .strictStartDate)
    return try await withCheckedThrowingContinuation { continuation in
        let query = HKSampleQuery(
            sampleType: HKObjectType.workoutType(),
            predicate: predicate,
            limit: HKObjectQueryNoLimit,
            sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
        ) { _, samples, error in
            if let error {
                continuation.resume(throwing: error)
                return
            }
            continuation.resume(returning: (samples as? [HKWorkout]) ?? [])
        }
        store.execute(query)
    }
}
