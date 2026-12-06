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

    private let timeStart = Date(timeIntervalSince1970: 1_700_000_000)

    private func instant(_ type: HKWorkoutEventType, _ seconds: Double) -> HKWorkoutEvent {
        HKWorkoutEvent(type: type, dateInterval: DateInterval(start: timeStart.addingTimeInterval(seconds), duration: 0), metadata: nil)
    }

    private func timedWorkout(seconds: Double, events: [HKWorkoutEvent]?) -> HKWorkout {
        HKWorkout(
            activityType: .cycling,
            start: timeStart,
            end: timeStart.addingTimeInterval(seconds),
            workoutEvents: events,
            totalEnergyBurned: nil,
            totalDistance: nil,
            metadata: nil
        )
    }

    func test_map_pauseEvents_setMovingTimeFromActiveIntervals() throws {
        let dto = HKWorkoutMapping.map(timedWorkout(seconds: 3_600, events: [instant(.pause, 600), instant(.resume, 900)]))

        XCTAssertEqual(try XCTUnwrap(dto.elapsedSeconds), 3_600, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(dto.movingSeconds), 3_300, accuracy: 0.001)
        XCTAssertEqual(dto.movingTimeMethod, .workoutEvents)
    }

    func test_map_motionPauseEvents_setMovingTime() throws {
        let dto = HKWorkoutMapping.map(timedWorkout(seconds: 3_600, events: [instant(.motionPaused, 1_200), instant(.motionResumed, 1_500)]))

        XCTAssertEqual(try XCTUnwrap(dto.elapsedSeconds), 3_600, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(dto.movingSeconds), 3_300, accuracy: 0.001)
        XCTAssertEqual(dto.movingTimeMethod, .workoutEvents)
    }

    func test_map_pauseAndMotionPause_bothExcluded() throws {
        let dto = HKWorkoutMapping.map(timedWorkout(seconds: 3_600, events: [
            instant(.pause, 600), instant(.resume, 900),
            instant(.motionPaused, 1_200), instant(.motionResumed, 1_500)
        ]))

        XCTAssertEqual(try XCTUnwrap(dto.movingSeconds), 3_000, accuracy: 0.001)
        XCTAssertEqual(dto.movingTimeMethod, .workoutEvents)
    }

    func test_map_noPauseEvents_omitsMovingTimeAndKeepsElapsed() throws {
        let lap = HKWorkoutEvent(type: .lap, dateInterval: DateInterval(start: timeStart.addingTimeInterval(60), duration: 600), metadata: nil)
        for events in [nil, [], [lap]] as [[HKWorkoutEvent]?] {
            let dto = HKWorkoutMapping.map(timedWorkout(seconds: 1_800, events: events))

            XCTAssertEqual(try XCTUnwrap(dto.elapsedSeconds), 1_800, accuracy: 0.001)
            XCTAssertNil(dto.movingSeconds)
            XCTAssertNil(dto.movingTimeMethod)
        }
    }

    func test_movingSeconds_pauseEventsOutsideWorkout_omitMovingTime() throws {
        let end = timeStart.addingTimeInterval(1_800)
        let outside = [
            instant(.pause, -120), instant(.resume, -60),
            instant(.motionPaused, 1_900), instant(.motionResumed, 1_950)
        ]

        XCTAssertNil(HKWorkoutMapping.movingSeconds(start: timeStart, end: end, events: outside, elapsedSeconds: 1_800))

        let moving = HKWorkoutMapping.movingSeconds(
            start: timeStart,
            end: end,
            events: outside + [instant(.pause, 600), instant(.resume, 900)],
            elapsedSeconds: 1_800
        )
        XCTAssertEqual(try XCTUnwrap(moving), 1_500, accuracy: 0.001)
    }

    func test_map_pausedForWholeWorkout_omitsMovingTime() {
        let dto = HKWorkoutMapping.map(timedWorkout(seconds: 1_800, events: [instant(.pause, 0)]))

        XCTAssertNil(dto.movingSeconds)
        XCTAssertNil(dto.movingTimeMethod)
    }

    func test_validMovingSeconds_rejectsMovingLongerThanElapsed() {
        XCTAssertEqual(HKWorkoutMapping.validMovingSeconds(1_801, elapsedSeconds: 1_800), 1_801)
        XCTAssertNil(HKWorkoutMapping.validMovingSeconds(1_801.5, elapsedSeconds: 1_800))
        XCTAssertNil(HKWorkoutMapping.validMovingSeconds(600, elapsedSeconds: nil))
        XCTAssertNil(HKWorkoutMapping.validMovingSeconds(0, elapsedSeconds: 1_800))
        XCTAssertNil(HKWorkoutMapping.validMovingSeconds(.infinity, elapsedSeconds: 1_800))
    }

    func test_map_zeroLengthWorkout_omitsElapsedAndMovingTime() {
        let workout = HKWorkout(
            activityType: .cycling,
            start: timeStart,
            end: timeStart,
            duration: 0,
            totalEnergyBurned: nil,
            totalDistance: nil,
            metadata: nil
        )

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertNil(dto.elapsedSeconds)
        XCTAssertNil(dto.movingSeconds)
        XCTAssertNil(dto.movingTimeMethod)
    }

    func test_map_setsSourceFromWorkoutSourceRevision() {
        let workout = timedWorkout(seconds: 600, events: nil)

        let dto = HKWorkoutMapping.map(workout)

        XCTAssertEqual(dto.sourceName, workout.sourceRevision.source.name)
        XCTAssertEqual(dto.sourceBundleID, workout.sourceRevision.source.bundleIdentifier)
    }

    func test_map_withoutHeartRateStatistics_hasNoHeartRateMethod() {
        let dto = HKWorkoutMapping.map(timedWorkout(seconds: 600, events: nil))

        XCTAssertNil(dto.avgHeartRate)
        XCTAssertNil(dto.heartRateMethod)
        XCTAssertNil(dto.heartRateSampleCount)
    }

    func test_statisticsHeartRate_methodPresentExactlyWhenAverageIs() {
        let both = HKWorkoutMapping.statisticsHeartRate(average: 142.5, maximum: 171)
        XCTAssertEqual(both.average, 142.5)
        XCTAssertEqual(both.maximum, 171)
        XCTAssertEqual(both.method, .workoutStatistics)

        let averageOnly = HKWorkoutMapping.statisticsHeartRate(average: 120, maximum: nil)
        XCTAssertEqual(averageOnly.average, 120)
        XCTAssertNil(averageOnly.maximum)
        XCTAssertEqual(averageOnly.method, .workoutStatistics)

        let maximumOnly = HKWorkoutMapping.statisticsHeartRate(average: nil, maximum: 160)
        XCTAssertNil(maximumOnly.average)
        XCTAssertEqual(maximumOnly.maximum, 160)
        XCTAssertNil(maximumOnly.method)

        for invalid in [0, -1, Double.nan, Double.infinity] {
            let result = HKWorkoutMapping.statisticsHeartRate(average: invalid, maximum: invalid)
            XCTAssertNil(result.average)
            XCTAssertNil(result.maximum)
            XCTAssertNil(result.method)
        }

        let none = HKWorkoutMapping.statisticsHeartRate(average: nil, maximum: nil)
        XCTAssertNil(none.average)
        XCTAssertNil(none.method)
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
