import CryptoKit
import Foundation
import HealthKit
import WorkoutKit

/// A `plans/<id>.json` file paired with its `plans/<id>.status.json`.
struct PlanItem: Identifiable, Sendable, Hashable {
    let id: String          // file base name, e.g. "2026-10-24T20:11:03Z-s26"
    let file: String        // "plans/<id>.json"
    let statusFile: String  // "plans/<id>.status.json"
    let doc: PlanDoc?
    let parseError: String?
    let status: PlanStatus?

    enum State: String { case pending, scheduled, failed, cancelled, invalid }

    var state: State {
        guard doc != nil else { return .invalid }
        guard let status else { return .pending }
        return State(rawValue: status.state) ?? .pending
    }

    var name: String { doc?.name ?? id }
}

/// plans/*.json → WorkoutKit. Validation, building, authorization, scheduling and status files.
enum PlanInstaller {
    /// The sports a plan can have and what the Watch takes for each: `Sports` (generated from docs/sports.json, the
    /// table the server reads too). `WatchAlertTests` checks it against WorkoutKit's own answers.
    static var supportedSports: [String] { Sports.all.map(\.sport) + ["multisport"] }
    /// Current schema tag plus the pre-rename alias, accepted forever.
    static let acceptedSchemas = ["healthaccess.plan.v1", "tide.plan.v1"]

    /// A plan is a handful of steps; anything bigger is not one.
    static let maxPlanBytes = 256 * 1024
    static let maxBlocks = 50
    static let maxStepsPerBlock = 50

    static func scan(folder: FolderStore) throws -> [PlanItem] {
        let names = try folder.list("plans", suffix: ".json").filter { !$0.hasSuffix(".status.json") }
        let items = names.map { name -> PlanItem in
            let base = String(name.dropLast(".json".count))
            let file = "plans/\(name)"
            let statusFile = "plans/\(base).status.json"
            var doc: PlanDoc?
            var parseError: String?
            do {
                guard let data = try folder.read(file) else { throw HealthAccessError("file not readable") }
                guard data.count <= maxPlanBytes else { throw HealthAccessError("plan file is larger than \(maxPlanBytes / 1024) KB") }
                let decoded = try HealthAccessJSON.decode(PlanDoc.self, from: data)
                try validate(decoded)
                doc = decoded
            } catch {
                parseError = error.localizedDescription
            }
            var status: PlanStatus?
            if let data = try? folder.read(statusFile), let decoded = try? HealthAccessJSON.decode(PlanStatus.self, from: data) {
                status = decoded
            }
            return PlanItem(id: base, file: file, statusFile: statusFile, doc: doc, parseError: parseError, status: status)
        }
        func sortKey(_ item: PlanItem) -> Date { item.doc?.scheduledFor ?? item.doc?.createdAt ?? .distantPast }
        return items.sorted { sortKey($0) > sortKey($1) }
    }

    static func validate(_ plan: PlanDoc) throws {
        guard acceptedSchemas.contains(plan.schema) else { throw HealthAccessError("unsupported schema \(plan.schema)") }
        guard !plan.id.isEmpty, !plan.name.isEmpty else { throw HealthAccessError("id and name are required") }
        guard plan.name.count <= 40 else { throw HealthAccessError("name is longer than 40 characters") }
        if let pool = plan.poolLengthM, !(pool.isFinite && pool > 0 && pool <= 100) { throw HealthAccessError("pool length must be 1 to 100 m") }
        let hasSteps = !plan.blocks.isEmpty || plan.warmup != nil || plan.cooldown != nil
        guard [plan.pacer != nil, plan.singleGoal != nil, plan.multisport != nil].filter({ $0 }).count <= 1 else {
            throw HealthAccessError("a plan is one kind: steps, a pacer, a single goal or multisport")
        }
        if let multi = plan.multisport {
            guard plan.sport == "multisport" else { throw HealthAccessError("a plan with multisport legs has sport multisport") }
            guard !hasSteps else { throw HealthAccessError("a multisport plan has no warm-up, blocks or cool-down") }
            guard (2...10).contains(multi.legs.count) else { throw HealthAccessError("a multisport plan has 2 to 10 legs") }
            for leg in multi.legs where !Sports.multisportLegs.contains(leg) {
                throw HealthAccessError("\(leg) is not a multisport leg (\(Sports.multisportLegs.joined(separator: ", ")))")
            }
            return
        }
        guard let spec = Sports.spec(plan.sport) else {
            throw HealthAccessError("sport \(plan.sport) is not one this app knows; an update may know it")
        }
        if let goal = plan.singleGoal {
            guard !hasSteps else { throw HealthAccessError("a single-goal plan has no warm-up, blocks or cool-down") }
            let limits: [String: Double] = ["time_s": 86_400, "distance_m": 1_000_000, "energy_kcal": 10_000]
            if goal.type == "open" { return }
            guard let limit = limits[goal.type] else { throw HealthAccessError("single goal type must be time_s, distance_m, energy_kcal or open") }
            guard goal.type != "distance_m" || spec.distance else { throw HealthAccessError("the Watch measures no distance for \(plan.sport)") }
            guard goal.value.isFinite, goal.value > 0, goal.value <= limit else { throw HealthAccessError("single goal value must be more than 0 and at most \(Int(limit))") }
            return
        }
        let allSteps = [plan.warmup, plan.cooldown].compactMap { $0 } + plan.blocks.flatMap(\.steps)
        if !spec.distance, allSteps.contains(where: { $0.goal.type == "distance_m" }) {
            throw HealthAccessError("the Watch measures no distance for \(plan.sport)")
        }
        let sportRules: [(String, (SportSpec) -> Bool, (PlanStep) -> Bool)] = [
            ("pace alerts", { $0.pace }, { $0.paceSPerKm != nil || $0.paceTargetSPerKm != nil }),
            ("power alerts", { $0.power }, { $0.powerW != nil || $0.powerTargetW != nil }),
            ("power zone alerts", { $0.powerZone }, { $0.powerZone != nil }),
            ("cadence alerts", { $0.cadence }, { $0.cadence != nil || $0.cadenceTarget != nil }),
            ("a distance with a time", { $0.sendOff }, { $0.goal.timeS != nil }),
        ]
        for (what, has, uses) in sportRules where !has(spec) && allSteps.contains(where: uses) {
            throw HealthAccessError("the Watch has \(what) for \(Sports.names(where: has)) only, not \(plan.sport)")
        }
        if spec.paceAverageOnly {
            if allSteps.contains(where: { $0.paceTargetSPerKm != nil }) {
                throw HealthAccessError("the Watch has an average pace range only on \(plan.sport), not a pace target")
            }
            if allSteps.contains(where: { $0.paceSPerKm != nil && $0.alertMetric == PaceAlertMetric.current.rawValue }) {
                throw HealthAccessError("on \(plan.sport) the Watch alerts on the average pace only")
            }
        }
        if let pacer = plan.pacer {
            guard spec.pacer else { throw HealthAccessError("a pacer works for \(Sports.names { $0.pacer }) only") }
            guard !hasSteps else {
                throw HealthAccessError("a pacer plan has no warm-up, blocks or cool-down")
            }
            guard pacer.distanceM.isFinite, pacer.distanceM > 0, pacer.distanceM <= 1_000_000,
                  pacer.timeS.isFinite, pacer.timeS > 0, pacer.timeS <= 86_400 else {
                throw HealthAccessError("pacer distance and time must be positive and plausible")
            }
            return
        }
        guard !plan.blocks.isEmpty else { throw HealthAccessError("plan has no blocks") }
        guard plan.blocks.count <= maxBlocks else { throw HealthAccessError("plan has more than \(maxBlocks) blocks") }
        for (i, block) in plan.blocks.enumerated() {
            guard (1...99).contains(block.repeatCount) else { throw HealthAccessError("block \(i + 1): repeat must be 1 to 99") }
            guard !block.steps.isEmpty else { throw HealthAccessError("block \(i + 1) has no steps") }
            guard block.steps.count <= maxStepsPerBlock else { throw HealthAccessError("block \(i + 1) has more than \(maxStepsPerBlock) steps") }
            for (j, step) in block.steps.enumerated() {
                try validate(step: step, context: "block \(i + 1) step \(j + 1)")
                if let kind = step.kind, !["work", "recovery"].contains(kind) {
                    throw HealthAccessError("block \(i + 1) step \(j + 1): kind must be work or recovery")
                }
            }
        }
        if let warmup = plan.warmup { try validate(step: warmup, context: "warmup") }
        if let cooldown = plan.cooldown { try validate(step: cooldown, context: "cooldown") }
    }

    private static func validate(step: PlanStep, context: String) throws {
        guard ["distance_m", "time_s", "open"].contains(step.goal.type) else { throw HealthAccessError("\(context): goal type must be distance_m, time_s or open") }
        // Same limits as core/src/model/plan.rs.
        func range(_ v: [Double]?, _ name: String, _ lo: Double, _ hi: Double) throws {
            guard let v else { return }
            guard v.count == 2, v.allSatisfy({ $0.isFinite && $0 >= lo && $0 <= hi }), v[0] != v[1] else {
                throw HealthAccessError("\(context): \(name) is two different numbers from \(Int(lo)) to \(Int(hi))")
            }
        }
        func value(_ v: Double?, _ name: String, _ lo: Double, _ hi: Double) throws {
            guard let v else { return }
            guard v.isFinite, v >= lo, v <= hi else { throw HealthAccessError("\(context): \(name) is a number from \(Int(lo)) to \(Int(hi))") }
        }
        try range(step.hrBpm, "hr_bpm", 30, 250)
        try range(step.paceSPerKm, "pace_s_per_km", 30, 1800)
        try value(step.paceTargetSPerKm, "pace_target_s_per_km", 30, 1800)
        try range(step.powerW, "power_w", 1, 3000)
        try value(step.powerTargetW, "power_target_w", 1, 3000)
        if let z = step.powerZone, !(1...10).contains(z) { throw HealthAccessError("\(context): power_zone must be 1–10") }
        try range(step.cadence, "cadence", 1, 300)
        try value(step.cadenceTarget, "cadence_target", 1, 300)
        let alerts = step.alertFields
        guard alerts.count <= 1 else {
            throw HealthAccessError("\(context): one alert per step, this one has \(alerts.joined(separator: " and "))")
        }
        if let metric = step.alertMetric {
            guard PaceAlertMetric(rawValue: metric) != nil else {
                throw HealthAccessError("\(context): alert_metric must be current or average, got \(metric)")
            }
            guard step.hasMetricAlert else {
                throw HealthAccessError("\(context): alert_metric goes with pace_s_per_km, pace_target_s_per_km, power_w or power_target_w")
            }
        }
        if let t = step.goal.timeS {
            guard step.goal.type == "distance_m" else { throw HealthAccessError("\(context): goal time_s goes with a distance_m goal") }
            guard t.isFinite, t > 0, t <= 86_400 else { throw HealthAccessError("\(context): goal time_s must be more than 0 and at most 24 hours") }
        }
        if step.goal.type == "open" {
            if let zone = step.zone, !(1...5).contains(zone) { throw HealthAccessError("\(context): zone must be 1–5") }
            return
        }
        guard step.goal.value.isFinite, step.goal.value > 0 else { throw HealthAccessError("\(context): goal value must be > 0") }
        let limit = step.goal.type == "distance_m" ? 1_000_000.0 : 86_400.0
        guard step.goal.value <= limit else { throw HealthAccessError("\(context): goal value is too large") }
        if let zone = step.zone, !(1...5).contains(zone) { throw HealthAccessError("\(context): zone must be 1–5") }
    }

    static func activity(for sport: String) -> (type: HKWorkoutActivityType, location: HKWorkoutSessionLocationType) {
        if sport == "multisport" { return (.swimBikeRun, .outdoor) }
        guard let spec = Sports.spec(sport) else { return (.other, .unknown) }
        return (spec.activity, spec.location)
    }

    /// Whether an exported workout with this activity code can be the run of a plan of this sport, for the ±2 h
    /// fallback match: the sport's `matches` (a strength plan takes both strength kinds; a pool swim plan an
    /// open-water swim too).
    static func activityFits(_ activity: String, sport: String) -> Bool {
        if sport == "multisport" { return activity == "other:\(HKWorkoutActivityType.swimBikeRun.rawValue)" }
        if sport == "pool_swim" || sport == "open_water_swim" { return activity == "pool_swim" || activity == "open_water_swim" }
        return Sports.spec(sport)?.matches.contains(activity) ?? false
    }

    struct Built: Sendable {
        let plan: WorkoutPlan
        let warnings: [String]
    }

    /// Verified against WorkoutKit.swiftinterface (iOS 27.1 SDK): CustomWorkout(activity:location:displayName:warmup:blocks:cooldown:),
    /// IntervalBlock(steps:iterations:), IntervalStep(_:step:), WorkoutStep(goal:alert:displayName:) (displayName iOS 18+),
    /// WorkoutGoal.distance/.time/.open, HeartRateZoneAlert(zone:), SpeedRangeAlert.speed(_:unit:metric:) (iOS 27.2 SDK).
    /// Pool length is not expressible; the Watch uses its own setting.
    /// `paceMetric`: the app's setting, for pace alerts on steps whose plan names no `alert_metric`.
    static func build(_ plan: PlanDoc, paceMetric: PaceAlertMetric = .current) throws -> Built {
        let (type, location) = activity(for: plan.sport)
        if let multi = plan.multisport {
            // WorkoutKit's swim-bike-run: the Watch moves from leg to leg and records the transitions.
            let legs: [SwimBikeRunWorkout.Activity] = try multi.legs.map { leg in
                let (t, l) = activity(for: leg)
                switch t {
                case .swimming: return .swimming(l == .outdoor ? .openWater : .pool)
                case .cycling: return .cycling(l)
                case .running: return .running(l)
                default: throw HealthAccessError("\(leg) is not a multisport leg")
                }
            }
            guard SwimBikeRunWorkout.supportsActivityOrdering(legs) else {
                throw HealthAccessError("the Watch does not take the legs \(multi.legs.joined(separator: ", ")) in this order")
            }
            let workout = SwimBikeRunWorkout(activities: legs, displayName: plan.name)
            return Built(plan: WorkoutPlan(.swimBikeRun(workout), id: stableID(plan.id)), warnings: [])
        }
        if let one = plan.singleGoal {
            // WorkoutKit's single-goal workout: the only kind that takes a calorie goal.
            let goal: WorkoutGoal
            switch one.type {
            case "distance_m": goal = .distance(one.value, .meters)
            case "energy_kcal": goal = .energy(one.value, .kilocalories)
            case "open": goal = .open
            default: goal = .time(one.value, .seconds)
            }
            guard SingleGoalWorkout.supportsGoal(goal, activity: type, location: location) else {
                throw HealthAccessError("the Watch takes no \(one.type) goal for \(plan.sport)")
            }
            let swimming: HKWorkoutSwimmingLocationType = type != .swimming ? .unknown : (location == .outdoor ? .openWater : .pool)
            let workout = SingleGoalWorkout(activity: type, location: location, swimmingLocation: swimming, goal: goal)
            return Built(plan: WorkoutPlan(.goal(workout), id: stableID(plan.id)), warnings: [])
        }
        if let pacer = plan.pacer {
            // WorkoutKit's pacer: the Watch shows ahead of or behind the even pace for the whole distance.
            guard PacerWorkout.supportsActivity(type) else { throw HealthAccessError("WorkoutKit has no pacer for \(type.humanName)") }
            let workout = PacerWorkout(activity: type, location: location,
                                       distance: Measurement(value: pacer.distanceM, unit: .meters),
                                       time: Measurement(value: pacer.timeS, unit: .seconds))
            return Built(plan: WorkoutPlan(.pacer(workout), id: stableID(plan.id)), warnings: [])
        }
        guard CustomWorkout.supportsActivity(type) else { throw HealthAccessError("WorkoutKit does not support custom \(type.humanName) workouts") }
        var warnings: [String] = []
        let warmup = try plan.warmup.map {
            try workoutStep($0, type: type, location: location, paceMetric: paceMetric, context: "warmup", warnings: &warnings)
        }
        var blocks: [IntervalBlock] = []
        for (i, block) in plan.blocks.enumerated() {
            var steps: [IntervalStep] = []
            for (j, step) in block.steps.enumerated() {
                let ws = try workoutStep(step, type: type, location: location, paceMetric: paceMetric,
                                         context: "block \(i + 1) step \(j + 1)", warnings: &warnings)
                // No kind means work, as the plan tool promises ("default work"). A rest says so.
                let kind = step.kind ?? "work"
                steps.append(IntervalStep(kind == "recovery" ? .recovery : .work, step: ws))
            }
            blocks.append(IntervalBlock(steps: steps, iterations: block.repeatCount))
        }
        let cooldown = try plan.cooldown.map {
            try workoutStep($0, type: type, location: location, paceMetric: paceMetric, context: "cooldown", warnings: &warnings)
        }
        let custom = CustomWorkout(activity: type, location: location, displayName: plan.name, warmup: warmup, blocks: blocks, cooldown: cooldown)
        return Built(plan: WorkoutPlan(.custom(custom), id: stableID(plan.id)), warnings: warnings)
    }

    /// The same plan always gets the same WorkoutKit id, so "is it on the Watch already" has a real answer and a plan
    /// whose status file was lost or unreadable is not scheduled a second time.
    static func stableID(_ planID: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("healthaccess.plan:\(planID)".utf8)))
        var b = Array(digest.prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50   // version 5 layout: a name-based id
        b[8] = (b[8] & 0x3F) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private static func workoutStep(_ step: PlanStep, type: HKWorkoutActivityType, location: HKWorkoutSessionLocationType,
                                    paceMetric: PaceAlertMetric, context: String, warnings: inout [String]) throws -> WorkoutStep {
        var goal: WorkoutGoal
        switch step.goal.type {
        case "distance_m": goal = .distance(step.goal.value, .meters)
        case "open": goal = .open
        default: goal = .time(step.goal.value, .seconds)
        }
        if let time = step.goal.timeS, step.goal.type == "distance_m" {
            // 100 m on 2:00: WorkoutKit's pool swim distance with time (iOS 18). Before that, a plain distance.
            if #available(iOS 18.0, *) {
                goal = .poolSwimDistanceWithTime(Measurement(value: step.goal.value, unit: .meters), Measurement(value: time, unit: .seconds))
            } else {
                warnings.append("\(context): a distance with a time needs iOS 18, plain distance used")
            }
        }
        guard CustomWorkout.supportsGoal(goal, activity: type, location: location) else {
            throw HealthAccessError("\(context): a \(step.goal.timeS == nil ? step.goal.type : "distance with a time") goal is not supported for \(type.humanName)")
        }
        let alert = workoutAlert(step, type: type, location: location, paceMetric: paceMetric, context: context, warnings: &warnings)
        var label = step.label
        if let text = label, text.count > 40 {
            label = String(text.prefix(40))
            warnings.append("\(context): label truncated to 40 characters")
        }
        if #available(iOS 18.0, *) {
            return WorkoutStep(goal: goal, alert: alert, displayName: label)
        }
        if label != nil { warnings.append("\(context): step labels need iOS 18, dropped") }
        return WorkoutStep(goal: goal, alert: alert)
    }

    /// The step's one alert as WorkoutKit's, or nil. A pace or power alert watches the average when the step says so (or,
    /// for pace, when the app's setting does); where WorkoutKit refuses the average it watches the current value. An
    /// alert WorkoutKit refuses for the sport is dropped. Each fallback is a warning, which lands in the app's log.
    static func workoutAlert(_ step: PlanStep, type: HKWorkoutActivityType, location: HKWorkoutSessionLocationType,
                             paceMetric: PaceAlertMetric, context: String, warnings: inout [String]) -> (any WorkoutAlert)? {
        func supported(_ a: any WorkoutAlert) -> Bool { CustomWorkout.supportsAlert(a, activity: type, location: location) }
        var named = step.alertMetric.flatMap(PaceAlertMetric.init(rawValue:))
        // A wheelchair run takes pace alerts on the average pace only.
        if let spec = Sports.all.first(where: { $0.activity == type && $0.location == location }), spec.paceAverageOnly,
           step.paceSPerKm != nil { named = .average }
        // Builds the alert with the wanted metric, falling back to current when WorkoutKit says no to the average.
        func metered(_ what: String, _ wanted: PaceAlertMetric, _ make: (WorkoutAlertMetric) -> any WorkoutAlert) -> (any WorkoutAlert)? {
            var a = make(wanted.workoutKit)
            if wanted == .average, !supported(a) {
                a = make(.current)
                warnings.append("\(context): average \(what) alert not supported for \(type.humanName), current \(what) used")
            }
            return a
        }
        func power(_ what: String, _ make: (WorkoutAlertMetric?) -> any WorkoutAlert) -> (any WorkoutAlert)? {
            if #available(iOS 17.4, *) { return metered(what, named ?? .current) { make($0) } }
            if named == .average { warnings.append("\(context): average power alerts need iOS 17.4, current power used") }
            return make(nil)
        }
        var candidate: (String, (any WorkoutAlert)?)?
        if let zone = step.zone {
            candidate = ("heart-rate zone", HeartRateZoneAlert(zone: zone))
        } else if let r = step.hrRange {
            candidate = ("heart-rate", HeartRateRangeAlert.heartRate(r.low...r.high))
        } else if let p = step.paceRange {
            // Seconds per km to metres per second: the slow end is the low speed.
            let speeds = (1000 / p.slow)...(1000 / p.fast)
            candidate = ("pace", metered("pace", named ?? paceMetric) { SpeedRangeAlert.speed(speeds, unit: .metersPerSecond, metric: $0) })
        } else if let p = step.paceTargetSPerKm {
            candidate = ("pace", metered("pace", named ?? paceMetric) { SpeedThresholdAlert.speed(1000 / p, unit: .metersPerSecond, metric: $0) })
        } else if let r = step.powerRange {
            candidate = ("power", power("power") { metric in
                if #available(iOS 17.4, *), let metric { return PowerRangeAlert.power(r.low...r.high, unit: .watts, metric: metric) }
                return PowerRangeAlert.power(r.low...r.high, unit: .watts)
            })
        } else if let w = step.powerTargetW {
            candidate = ("power", power("power") { metric in
                if #available(iOS 17.4, *), let metric { return PowerThresholdAlert.power(w, unit: .watts, metric: metric) }
                return PowerThresholdAlert.power(w, unit: .watts)
            })
        } else if let zone = step.powerZone {
            candidate = ("power zone", PowerZoneAlert(zone: zone))
        } else if let r = step.cadenceRange {
            candidate = ("cadence", CadenceRangeAlert.cadence(r.low...r.high))
        } else if let c = step.cadenceTarget {
            candidate = ("cadence", CadenceThresholdAlert.cadence(c))
        }
        guard let candidate, let alert = candidate.1 else { return nil }
        let what = candidate.0
        guard supported(alert) else {
            warnings.append("\(context): \(what) alert not supported for \(type.humanName), dropped")
            return nil
        }
        return alert
    }

    // MARK: scheduler

    static var isSupported: Bool { WorkoutScheduler.isSupported }

    struct Authorization: Sendable {
        let authorized: Bool
        let description: String
    }

    /// Current state, asking the user once when it is not determined. Returns plain values (the enum is not Sendable).
    static func authorize() async -> Authorization {
        var state = await WorkoutScheduler.shared.authorizationState
        if state != .authorized { state = await WorkoutScheduler.shared.requestAuthorization() }
        return Authorization(authorized: state == .authorized, description: describe(state))
    }

    static func currentAuthorizationDescription() async -> String {
        describe(await WorkoutScheduler.shared.authorizationState)
    }

    static func describe(_ state: WorkoutScheduler.AuthorizationState) -> String {
        switch state {
        case .authorized: return "authorized"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not determined"
        @unknown default: return "unknown"
        }
    }

    static func isScheduled(_ id: UUID) async -> Bool {
        await WorkoutScheduler.shared.scheduledWorkouts.contains { $0.plan.id == id }
    }

    /// Schedules on the Watch. Returns an error message, or nil on success (verified against the scheduler's list).
    /// `fresh`: a plan the scheduler already holds is taken off first and scheduled again at `date`, so the Watch gets
    /// it anew (Put on Watch again). Without it, a plan already there is left alone (automatic runs, a lost status file).
    static func schedule(_ plan: WorkoutPlan, at date: Date, fresh: Bool = false) async -> String? {
        guard isSupported else { return "WorkoutKit scheduling does not work on this iPhone. Check that a Watch is paired." }
        let auth = await authorize()
        guard auth.authorized else { return "WorkoutKit permission is \(auth.description)" }
        let existing = await WorkoutScheduler.shared.scheduledWorkouts
        let same = existing.filter { $0.plan.id == plan.id }
        if !same.isEmpty {
            guard fresh else { return nil }
            for old in same { await WorkoutScheduler.shared.remove(old.plan, at: old.date) }
        }
        let others = existing.count - same.count
        if others >= WorkoutScheduler.maxAllowedScheduledWorkoutCount {
            return "The Watch already has \(others) scheduled workouts (limit \(WorkoutScheduler.maxAllowedScheduledWorkoutCount)). Remove one in the Workout app."
        }
        let components = Calendar.autoupdatingCurrent.dateComponents(in: .autoupdatingCurrent, from: date)
        await WorkoutScheduler.shared.schedule(plan, at: components)
        return await isScheduled(plan.id) ? nil : "WorkoutKit took the plan, but the plan is not in its list of scheduled workouts."
    }

    /// One workout in Apple's schedule for this app, as plain values.
    struct ScheduledEntry: Sendable, Hashable {
        let id: UUID
        let date: Date?
    }

    /// What Apple's scheduler holds for this app right now. Empty where WorkoutKit does not work (the simulator).
    static func scheduledEntries() async -> [ScheduledEntry] {
        guard isSupported else { return [] }
        let calendar = Calendar.autoupdatingCurrent
        return await WorkoutScheduler.shared.scheduledWorkouts.map { ScheduledEntry(id: $0.plan.id, date: calendar.date(from: $0.date)) }
    }

    /// Tidy: which scheduled workouts leave the Watch. Everything ahead stays (a week of plans included), and so do the
    /// ids in `keep` and the most recent one whose time has passed (more than two hours ago, the same cutoff as the
    /// Import tab), so a missed session can still be done. The rest goes: the Watch keeps a scheduled workout in its
    /// list long after its day, and old plans pile up there.
    static func tidySelection(_ entries: [ScheduledEntry], keep: Set<UUID>, now: Date) -> Set<UUID> {
        let cutoff = now.addingTimeInterval(-2 * 3600)
        let past = entries
            .filter { !keep.contains($0.id) && ($0.date ?? .distantPast) < cutoff }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        return Set(past.dropFirst().map(\.id))
    }

    /// Takes the workouts `tidySelection` names off the Watch. Returns the ids that are gone afterwards.
    static func tidy(keep: Set<UUID>, now: Date = Date()) async -> Set<UUID> {
        guard isSupported else { return [] }
        let scheduled = await WorkoutScheduler.shared.scheduledWorkouts
        let calendar = Calendar.autoupdatingCurrent
        let entries = scheduled.map { ScheduledEntry(id: $0.plan.id, date: calendar.date(from: $0.date)) }
        let leaving = tidySelection(entries, keep: keep, now: now)
        guard !leaving.isEmpty else { return [] }
        for item in scheduled where leaving.contains(item.plan.id) {
            await WorkoutScheduler.shared.remove(item.plan, at: item.date)
        }
        let after = Set(await WorkoutScheduler.shared.scheduledWorkouts.map(\.plan.id))
        return leaving.subtracting(after)
    }

    /// The plan as an Apple workout file (`.workout`, Apple's own format): opened on an iPhone, it offers Add to Watch.
    /// Written to the temporary folder for the share sheet.
    static func workoutFile(_ plan: WorkoutPlan, name: String) async throws -> URL {
        let data = try plan.dataRepresentation
        let safe = String(name.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".workout")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Undo of "Put on Watch": takes the plan off the Watch's schedule again.
    /// Removes the scheduled workout whose plan id is `id`. Returns false when the scheduler has no such workout.
    static func removeScheduled(id: String) async -> Bool {
        guard isSupported else { return false }
        let scheduled = await WorkoutScheduler.shared.scheduledWorkouts
        guard let match = scheduled.first(where: { $0.plan.id.uuidString == id }) else { return false }
        await WorkoutScheduler.shared.remove(match.plan, at: match.date)
        return !(await isScheduled(match.plan.id))
    }

    static func remove(_ plan: WorkoutPlan, at date: Date) async {
        let components = Calendar.autoupdatingCurrent.dateComponents(in: .autoupdatingCurrent, from: date)
        await WorkoutScheduler.shared.remove(plan, at: components)
    }

    static func writeStatus(_ status: PlanStatus, for item: PlanItem, folder: FolderStore) throws {
        try folder.write(try HealthAccessJSON.encode(status), to: item.statusFile)
    }

    /// Plans that reached the Watch, for `plan_ref` matching and label joins. A plan taken off the Watch again
    /// (cancelled, by hand or by the tidy) still joins by its id or its steps, because it may have run before it left;
    /// it never joins by time alone.
    static func installed(from items: [PlanItem]) -> PlanLookup {
        PlanLookup(plans: items.compactMap { item in
            guard let doc = item.doc, let status = item.status else { return nil }
            let active = status.state == "scheduled"
            guard active || (status.state == "cancelled" && status.workoutkitId != nil) else { return nil }
            return InstalledPlan(planId: doc.id, name: doc.name, sport: doc.sport,
                                 workoutkitId: status.workoutkitId.flatMap(UUID.init(uuidString:)),
                                 scheduledFor: status.scheduledFor ?? doc.scheduledFor, doc: doc, active: active)
        })
    }
}

extension PaceAlertMetric {
    /// WorkoutKit's name for it (`WorkoutAlertMetric`, iOS 17).
    var workoutKit: WorkoutAlertMetric {
        switch self {
        case .current: return .current
        case .average: return .average
        }
    }
}
