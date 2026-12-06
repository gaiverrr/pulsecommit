import Foundation

public struct RoutePointDTO: Codable, Equatable, Hashable, Sendable {
    public let time: Date
    public let latitude: Double
    public let longitude: Double
    public let elevationMeters: Double?

    public init(time: Date, latitude: Double, longitude: Double, elevationMeters: Double?) {
        self.time = time
        self.latitude = latitude
        self.longitude = longitude
        self.elevationMeters = elevationMeters
    }

    private enum CodingKeys: String, CodingKey {
        case time
        case latitude = "lat"
        case longitude = "lon"
        case elevationMeters
    }
}

public struct WorkoutRecordedIntervalDTO: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case lap
        case segment
    }

    public let kind: Kind
    public let startDate: Date
    public let endDate: Date
    public let durationSeconds: Double

    public init(kind: Kind, startDate: Date, endDate: Date, durationSeconds: Double) {
        self.kind = kind
        self.startDate = startDate
        self.endDate = endDate
        self.durationSeconds = durationSeconds
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case startDate = "start_date"
        case endDate = "end_date"
        case durationSeconds = "duration_seconds"
    }
}

public struct WorkoutDTO: Codable, Equatable, Hashable, Sendable {
    public enum WorkoutType: String, Codable, CaseIterable, Sendable {
        case outdoorRun = "outdoor_run"
        case indoorRun = "indoor_run"
        case outdoorCycling = "outdoor_cycling"
        case indoorCycling = "indoor_cycling"
        case functionalStrengthTraining = "functional_strength_training"
        case traditionalStrengthTraining = "traditional_strength_training"
        case walking = "walking"
        case hiking = "hiking"
        case yoga = "yoga"
        case swimming = "swimming"
        case americanFootball = "american_football"
        case archery = "archery"
        case australianFootball = "australian_football"
        case badminton = "badminton"
        case baseball = "baseball"
        case basketball = "basketball"
        case bowling = "bowling"
        case boxing = "boxing"
        case climbing = "climbing"
        case cricket = "cricket"
        case crossTraining = "cross_training"
        case curling = "curling"
        case elliptical = "elliptical"
        case equestrianSports = "equestrian_sports"
        case fencing = "fencing"
        case fishing = "fishing"
        case golf = "golf"
        case gymnastics = "gymnastics"
        case handball = "handball"
        case hockey = "hockey"
        case hunting = "hunting"
        case lacrosse = "lacrosse"
        case martialArts = "martial_arts"
        case mindAndBody = "mind_and_body"
        case paddleSports = "paddle_sports"
        case play = "play"
        case preparationAndRecovery = "preparation_and_recovery"
        case racquetball = "racquetball"
        case rowing = "rowing"
        case rugby = "rugby"
        case sailing = "sailing"
        case skatingSports = "skating_sports"
        case snowSports = "snow_sports"
        case soccer = "soccer"
        case softball = "softball"
        case squash = "squash"
        case stairClimbing = "stair_climbing"
        case surfingSports = "surfing_sports"
        case tableTennis = "table_tennis"
        case tennis = "tennis"
        case trackAndField = "track_and_field"
        case volleyball = "volleyball"
        case waterFitness = "water_fitness"
        case waterPolo = "water_polo"
        case waterSports = "water_sports"
        case wrestling = "wrestling"
        case barre = "barre"
        case coreTraining = "core_training"
        case crossCountrySkiing = "cross_country_skiing"
        case downhillSkiing = "downhill_skiing"
        case flexibility = "flexibility"
        case highIntensityIntervalTraining = "high_intensity_interval_training"
        case jumpRope = "jump_rope"
        case kickboxing = "kickboxing"
        case pilates = "pilates"
        case snowboarding = "snowboarding"
        case stairs = "stairs"
        case stepTraining = "step_training"
        case wheelchairWalkPace = "wheelchair_walk_pace"
        case wheelchairRunPace = "wheelchair_run_pace"
        case taiChi = "tai_chi"
        case mixedCardio = "mixed_cardio"
        case handCycling = "hand_cycling"
        case discSports = "disc_sports"
        case fitnessGaming = "fitness_gaming"
        case cardioDance = "cardio_dance"
        case socialDance = "social_dance"
        case pickleball = "pickleball"
        case cooldown = "cooldown"
        case swimBikeRun = "swim_bike_run"
        case transition = "transition"
        case underwaterDiving = "underwater_diving"
        case other = "other"

        public init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = WorkoutType(rawValue: raw) ?? .other
        }
    }

    public let id: String
    public let type: WorkoutType
    public let startDate: Date
    public let endDate: Date
    public let durationMinutes: Int
    public let distanceKm: Double?
    public let activeEnergyKcal: Double?
    public let avgHeartRate: Double?
    public let maxHeartRate: Double?
    public let route: [RoutePointDTO]
    public let heartRateZones: WorkoutHeartRateZones?
    public let durationSeconds: Double?
    public let distanceMeters: Double?
    public let recordedIntervals: [WorkoutRecordedIntervalDTO]?

    public var hasRoute: Bool { !route.isEmpty }

    public var averagePaceSecondsPerKilometer: Double? {
        guard [.outdoorRun, .indoorRun, .walking, .hiking].contains(type),
              let durationSeconds,
              let distanceMeters,
              durationSeconds.isFinite,
              distanceMeters.isFinite,
              durationSeconds > 0,
              distanceMeters > 0 else {
            return nil
        }
        let value = durationSeconds / (distanceMeters / 1_000)
        return value.isFinite && value > 0 ? value : nil
    }

    public var averageSpeedKilometersPerHour: Double? {
        guard [.outdoorCycling, .indoorCycling].contains(type),
              let durationSeconds,
              let distanceMeters,
              durationSeconds.isFinite,
              distanceMeters.isFinite,
              durationSeconds > 0,
              distanceMeters > 0 else {
            return nil
        }
        let value = (distanceMeters / 1_000) / (durationSeconds / 3_600)
        return value.isFinite && value > 0 ? value : nil
    }

    public init(
        id: String,
        type: WorkoutType,
        startDate: Date,
        endDate: Date,
        durationMinutes: Int,
        distanceKm: Double?,
        activeEnergyKcal: Double?,
        avgHeartRate: Double?,
        maxHeartRate: Double?,
        route: [RoutePointDTO],
        heartRateZones: WorkoutHeartRateZones? = nil,
        durationSeconds: Double? = nil,
        distanceMeters: Double? = nil,
        recordedIntervals: [WorkoutRecordedIntervalDTO]? = nil
    ) {
        self.id = id
        self.type = type
        self.startDate = startDate
        self.endDate = endDate
        self.durationMinutes = durationMinutes
        self.distanceKm = distanceKm
        self.activeEnergyKcal = activeEnergyKcal
        self.avgHeartRate = avgHeartRate
        self.maxHeartRate = maxHeartRate
        self.route = route
        self.heartRateZones = heartRateZones
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.recordedIntervals = recordedIntervals
    }
}
