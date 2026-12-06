import XCTest
import HealthKit
import HealthCore
@testable import PulseCommit

final class HKWorkoutMappingTests: XCTestCase {
    func test_map_preservesExactMeasurementsAndOnlyValidRecordedIntervals() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(3_900)
        let events = [
            HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: start.addingTimeInterval(900), duration: 300), metadata: nil),
            HKWorkoutEvent(type: .lap, dateInterval: DateInterval(start: start.addingTimeInterval(60), duration: 600), metadata: nil),
            HKWorkoutEvent(type: .lap, dateInterval: DateInterval(start: start.addingTimeInterval(700), duration: 0), metadata: nil),
            HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: start.addingTimeInterval(800), duration: 0), metadata: nil),
            HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: start.addingTimeInterval(1_000), duration: 300), metadata: nil)
        ]
        let workout = HKWorkout(
            activityType: .running,
            start: start,
            end: end,
            workoutEvents: events,
            totalEnergyBurned: HKQuantity(unit: .kilocalorie(), doubleValue: 612.4),
            totalDistance: HKQuantity(unit: .meter(), doubleValue: 8_001.25),
            metadata: nil
        )

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertEqual(try XCTUnwrap(dto.durationSeconds), workout.duration, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(dto.distanceMeters), 8_001.25, accuracy: 0.001)
        XCTAssertEqual(dto.activeEnergyKcal, 612)
        XCTAssertEqual(dto.recordedIntervals, [
            WorkoutRecordedIntervalDTO(kind: .lap, startDate: start.addingTimeInterval(60), endDate: start.addingTimeInterval(660), durationSeconds: 600),
            WorkoutRecordedIntervalDTO(kind: .segment, startDate: start.addingTimeInterval(900), endDate: start.addingTimeInterval(1_200), durationSeconds: 300),
            WorkoutRecordedIntervalDTO(kind: .segment, startDate: start.addingTimeInterval(1_000), endDate: start.addingTimeInterval(1_300), durationSeconds: 300)
        ])
    }

    func test_mapRecordedIntervals_rejectsOutOfRangeIntervals() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(600)
        let intervals = HKWorkoutMapping.mapRecordedIntervals([
            HKWorkoutEvent(type: .lap, dateInterval: DateInterval(start: start.addingTimeInterval(-1), duration: 30), metadata: nil),
            HKWorkoutEvent(type: .segment, dateInterval: DateInterval(start: end.addingTimeInterval(-10), duration: 20), metadata: nil)
        ], workoutStart: start, workoutEnd: end)

        XCTAssertNil(intervals)
    }

    func test_map_omitsNonFiniteOrNonPositiveMeasurements() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(
            activityType: .cycling,
            start: start,
            end: start.addingTimeInterval(60),
            duration: 60,
            totalEnergyBurned: HKQuantity(unit: .kilocalorie(), doubleValue: -.infinity),
            totalDistance: HKQuantity(unit: .meter(), doubleValue: -1),
            metadata: nil
        )

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertEqual(dto.durationSeconds, 60)
        XCTAssertNil(dto.distanceMeters)
        XCTAssertNil(dto.distanceKm)
        XCTAssertNil(dto.activeEnergyKcal)
    }

    func test_map_outdoorRun_producesExpectedDTO() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(3600)
        let distance = HKQuantity(unit: .meterUnit(with: .kilo), doubleValue: 10.0)
        let energy = HKQuantity(unit: .kilocalorie(), doubleValue: 720)
        let workout = HKWorkout(
            activityType: .running,
            start: start,
            end: end,
            duration: 3600,
            totalEnergyBurned: energy,
            totalDistance: distance,
            metadata: [HKMetadataKeyIndoorWorkout: false]
        )

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertEqual(dto.type, .outdoorRun)
        XCTAssertEqual(dto.startDate, start)
        XCTAssertEqual(dto.endDate, end)
        XCTAssertEqual(dto.durationMinutes, 60)
        XCTAssertEqual(dto.distanceKm, 10.0)
        XCTAssertEqual(dto.activeEnergyKcal, 720)
        XCTAssertFalse(dto.hasRoute)
        XCTAssertNil(dto.avgHeartRate)
        XCTAssertNil(dto.maxHeartRate)
    }

    func test_map_indoorRun_classifiedFromMetadata() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let workout = HKWorkout(
            activityType: .running,
            start: start,
            end: start.addingTimeInterval(1800),
            duration: 1800,
            totalEnergyBurned: nil,
            totalDistance: nil,
            metadata: [HKMetadataKeyIndoorWorkout: true]
        )

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertEqual(dto.type, .indoorRun)
        XCTAssertNil(dto.distanceKm)
        XCTAssertNil(dto.activeEnergyKcal)
    }

    func test_mapType_unknownActivityFallsBackToOther() throws {
        let future = try XCTUnwrap(HKWorkoutActivityType(rawValue: 9_999))
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: future, isIndoor: false), .other)
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .other, isIndoor: false), .other)
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .other, isIndoor: true), .other)
    }

    func test_mapType_namedSportsGetTheirOwnType() {
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .basketball, isIndoor: false), .basketball)
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .basketball, isIndoor: false).rawValue, "basketball")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .jumpRope, isIndoor: true).rawValue, "jump_rope")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .highIntensityIntervalTraining, isIndoor: true).rawValue, "high_intensity_interval_training")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .pickleball, isIndoor: false).rawValue, "pickleball")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .americanFootball, isIndoor: false).rawValue, "american_football")
    }

    func test_mapType_runningAndCyclingKeepIndoorOutdoorSplit() {
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .running, isIndoor: false).rawValue, "outdoor_run")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .running, isIndoor: true).rawValue, "indoor_run")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .cycling, isIndoor: false).rawValue, "outdoor_cycling")
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: .cycling, isIndoor: true).rawValue, "indoor_cycling")
    }

    func test_mapType_existingTypeStringsAreUnchanged() {
        let expected: [(HKWorkoutActivityType, String)] = [
            (.functionalStrengthTraining, "functional_strength_training"),
            (.traditionalStrengthTraining, "traditional_strength_training"),
            (.walking, "walking"),
            (.hiking, "hiking"),
            (.yoga, "yoga"),
            (.swimming, "swimming")
        ]
        for (activity, raw) in expected {
            XCTAssertEqual(HKWorkoutMapping.mapType(activity: activity, isIndoor: false).rawValue, raw)
            XCTAssertEqual(HKWorkoutMapping.mapType(activity: activity, isIndoor: true).rawValue, raw)
        }
    }

    func test_mapType_deprecatedActivitiesMapToTheirReplacement() throws {
        let dance = try XCTUnwrap(HKWorkoutActivityType(rawValue: 14))
        let danceInspired = try XCTUnwrap(HKWorkoutActivityType(rawValue: 15))
        let mixedMetabolic = try XCTUnwrap(HKWorkoutActivityType(rawValue: 30))
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: dance, isIndoor: false), .cardioDance)
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: danceInspired, isIndoor: false), .cardioDance)
        XCTAssertEqual(HKWorkoutMapping.mapType(activity: mixedMetabolic, isIndoor: false), .mixedCardio)
    }

    func test_mapType_everyCurrentActivityHasAUniqueType() {
        let activities: [HKWorkoutActivityType] = [
            .americanFootball, .archery, .australianFootball, .badminton, .baseball, .basketball, .bowling, .boxing,
            .climbing, .cricket, .crossTraining, .curling, .cycling, .elliptical, .equestrianSports, .fencing, .fishing,
            .functionalStrengthTraining, .golf, .gymnastics, .handball, .hiking, .hockey, .hunting, .lacrosse,
            .martialArts, .mindAndBody, .paddleSports, .play, .preparationAndRecovery, .racquetball, .rowing, .rugby,
            .running, .sailing, .skatingSports, .snowSports, .soccer, .softball, .squash, .stairClimbing, .surfingSports,
            .swimming, .tableTennis, .tennis, .trackAndField, .traditionalStrengthTraining, .volleyball, .walking,
            .waterFitness, .waterPolo, .waterSports, .wrestling, .yoga, .barre, .coreTraining, .crossCountrySkiing,
            .downhillSkiing, .flexibility, .highIntensityIntervalTraining, .jumpRope, .kickboxing, .pilates,
            .snowboarding, .stairs, .stepTraining, .wheelchairWalkPace, .wheelchairRunPace, .taiChi, .mixedCardio,
            .handCycling, .discSports, .fitnessGaming, .cardioDance, .socialDance, .pickleball, .cooldown, .swimBikeRun,
            .transition, .underwaterDiving
        ]
        XCTAssertEqual(activities.count, 80)
        var mapped: [WorkoutDTO.WorkoutType] = []
        for activity in activities {
            let outdoor = HKWorkoutMapping.mapType(activity: activity, isIndoor: false)
            let indoor = HKWorkoutMapping.mapType(activity: activity, isIndoor: true)
            XCTAssertNotEqual(outdoor, .other, "\(activity.rawValue)")
            XCTAssertNotEqual(indoor, .other, "\(activity.rawValue)")
            mapped.append(outdoor)
            if indoor != outdoor { mapped.append(indoor) }
        }
        XCTAssertEqual(mapped.count, 82)
        XCTAssertEqual(Set(mapped).count, mapped.count)
        XCTAssertEqual(Set(mapped), Set(WorkoutDTO.WorkoutType.allCases).subtracting([.other]))
    }
}
