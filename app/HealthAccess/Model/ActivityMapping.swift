import Foundation
import HealthKit

/// Activity codes of the contract: pool_swim | open_water_swim | indoor_row | run | walk | cycle | other:<hk raw>.
enum ActivityMapping {
    static func code(for workout: HKWorkout) -> String {
        let meta = workout.metadata ?? [:]
        switch workout.workoutActivityType {
        case .swimming:
            let loc = (meta[HKMetadataKeySwimmingLocationType] as? NSNumber)?.intValue
            return loc == HKWorkoutSwimmingLocationType.openWater.rawValue ? "open_water_swim" : "pool_swim"
        case .rowing:
            // The Watch's "Indoor Row" sets HKIndoorWorkout = 1. Outdoor rowing is not in the contract's list.
            if let indoor = meta[HKMetadataKeyIndoorWorkout] as? NSNumber, !indoor.boolValue { return "other:\(HKWorkoutActivityType.rowing.rawValue)" }
            return "indoor_row"
        case .running: return "run"
        case .walking: return "walk"
        case .cycling: return "cycle"
        default: return "other:\(workout.workoutActivityType.rawValue)"
        }
    }

    /// Token used in the file name: `<date>_<token>_<uuid8>.json`.
    static func fileToken(_ code: String) -> String {
        switch code {
        case "pool_swim": return "PoolSwim"
        case "open_water_swim": return "OpenWaterSwim"
        case "indoor_row": return "IndoorRow"
        case "run": return "Run"
        case "walk": return "Walk"
        case "cycle": return "Cycle"
        default: return "Workout" + code.replacingOccurrences(of: "other:", with: "")
        }
    }

    static func title(_ code: String) -> String {
        switch code {
        case "pool_swim": return "Pool swim"
        case "open_water_swim": return "Open water swim"
        case "indoor_row": return "Indoor row"
        case "run": return "Run"
        case "walk": return "Walk"
        case "cycle": return "Cycle"
        case "multisport": return "Multisport"
        default:
            // plan sports, then other:<Apple number>
            if let spec = Sports.spec(code) { return spec.title }
            if let raw = UInt(code.replacingOccurrences(of: "other:", with: "")), let type = HKWorkoutActivityType(rawValue: raw) {
                return type.humanName
            }
            return "Workout"
        }
    }

    /// For the rating prompt: "Rate your swim".
    static func verb(_ code: String) -> String {
        switch code {
        case "pool_swim", "open_water_swim": return "swim"
        case "indoor_row": return "row"
        case "run": return "run"
        case "walk": return "walk"
        case "cycle": return "ride"
        default: return "workout"
        }
    }

    static func symbol(_ code: String) -> String {
        switch code {
        case "pool_swim": return "figure.pool.swim"
        case "open_water_swim": return "figure.open.water.swim"
        case "indoor_row": return "figure.rower"
        case "run": return "figure.run"
        case "walk": return "figure.walk"
        case "cycle": return "figure.outdoor.cycle"
        default:
            if let spec = Sports.spec(code) { return spec.symbol }
            if let raw = UInt(code.replacingOccurrences(of: "other:", with: "")),
               let spec = Sports.all.first(where: { $0.hk == raw }) { return spec.symbol }
            return "figure.mixed.cardio"
        }
    }

    /// Distance quantity types to try, most specific first, for a workout of this type.
    /// Other counts that add up over a workout of this type, summed like distance: pushes for wheelchair workouts.
    static func countTypes(for type: HKWorkoutActivityType) -> [HKQuantityType] {
        switch type {
        case .wheelchairWalkPace, .wheelchairRunPace, .handCycling: return [HKQuantityType(.pushCount)]
        default: return []
        }
    }

    /// Series only some sports record, on top of the ones every workout gets: running form for runs, speed for rides,
    /// paddling and cross-country skiing, rowing speed for rows. Key, type.
    static func sportSeries(for type: HKWorkoutActivityType) -> [(key: String, type: HKQuantityType)] {
        switch type {
        case .running, .wheelchairRunPace:
            return [("running_stride_length", HKQuantityType(.runningStrideLength)),
                    ("running_vertical_oscillation", HKQuantityType(.runningVerticalOscillation)),
                    ("running_ground_contact_time", HKQuantityType(.runningGroundContactTime))]
        case .cycling, .handCycling:
            return [("cycling_speed", HKQuantityType(.cyclingSpeed))]
        case .rowing:
            if #available(iOS 18.0, *) { return [("rowing_speed", HKQuantityType(.rowingSpeed))] }
        case .paddleSports:
            if #available(iOS 18.0, *) { return [("paddle_sports_speed", HKQuantityType(.paddleSportsSpeed))] }
        case .crossCountrySkiing:
            if #available(iOS 18.0, *) { return [("cross_country_skiing_speed", HKQuantityType(.crossCountrySkiingSpeed))] }
        default: break
        }
        return []
    }

    static func distanceTypes(for type: HKWorkoutActivityType) -> [HKQuantityType] {
        switch type {
        case .swimming: return [HKQuantityType(.distanceSwimming)]
        case .rowing:
            if #available(iOS 18.0, *) { return [HKQuantityType(.distanceRowing)] }
            return []
        case .running, .walking, .hiking: return [HKQuantityType(.distanceWalkingRunning)]
        case .cycling: return [HKQuantityType(.distanceCycling)]
        case .handCycling: return [HKQuantityType(.distanceCycling), HKQuantityType(.distanceWheelchair)]
        case .wheelchairWalkPace, .wheelchairRunPace: return [HKQuantityType(.distanceWheelchair)]
        case .downhillSkiing, .snowboarding, .snowSports: return [HKQuantityType(.distanceDownhillSnowSports)]
        case .crossCountrySkiing:
            if #available(iOS 18.0, *) { return [HKQuantityType(.distanceCrossCountrySkiing)] }
            return [HKQuantityType(.distanceDownhillSnowSports)]
        case .paddleSports:
            if #available(iOS 18.0, *) { return [HKQuantityType(.distancePaddleSports)] }
            return []
        case .skatingSports:
            if #available(iOS 18.0, *) { return [HKQuantityType(.distanceSkatingSports)] }
            return []
        default: return [HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling), HKQuantityType(.distanceSwimming)]
        }
    }
}

extension HKWorkoutActivityType {
    var humanName: String {
        // The plan sport of this activity (outdoor first), else the readable name of docs/sports.json.
        if let spec = Sports.all.first(where: { $0.activity == self && $0.location == .outdoor }) ?? Sports.all.first(where: { $0.activity == self }) {
            switch self {
            case .running, .walking, .cycling, .swimming, .rowing: break
            default: return spec.title
            }
        }
        switch self {
        case .swimming: return "Swim"
        case .rowing: return "Row"
        case .running: return "Run"
        case .walking: return "Walk"
        case .cycling: return "Cycle"
        case .swimBikeRun: return "Multisport"
        case .transition: return "Transition"
        case .underwaterDiving: return "Diving"
        default: return "Workout \(rawValue)"
        }
    }
}
