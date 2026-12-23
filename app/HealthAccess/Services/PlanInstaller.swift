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
    /// Same list as `SPORTS` in core/src/model/plan.rs.
    static let supportedSports = ["run", "indoor_run", "walk", "hike", "cycle", "indoor_cycle",
                                  "pool_swim", "open_water_swim", "indoor_row", "hiit", "elliptical", "strength"]
    /// Sports the Watch measures no distance for: time or open goals.
    static let noDistanceSports = ["hiit", "elliptical", "strength"]
    /// Sports a plan can be a pacer for (one distance in one time). Same as `PACER_SPORTS` in core.
    static let pacerSports = ["run", "cycle"]
    /// Sports whose steps can carry a pace alert. Same as `PACE_SPORTS` in core.
    static let paceSports = ["run", "indoor_run", "cycle", "indoor_cycle"]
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
        guard supportedSports.contains(plan.sport) else { throw HealthAccessError("sport must be one of \(supportedSports.joined(separator: ", ")), got \(plan.sport)") }
        let allSteps = [plan.warmup, plan.cooldown].compactMap { $0 } + plan.blocks.flatMap(\.steps)
        if noDistanceSports.contains(plan.sport), allSteps.contains(where: { $0.goal.type == "distance_m" }) {
            throw HealthAccessError("the Watch measures no distance for \(plan.sport)")
        }
        if !paceSports.contains(plan.sport), allSteps.contains(where: { $0.paceSPerKm != nil }) {
            throw HealthAccessError("pace alerts work for run and cycle only")
        }
        if let pacer = plan.pacer {
            guard pacerSports.contains(plan.sport) else { throw HealthAccessError("a pacer works for run and cycle only") }
            guard plan.blocks.isEmpty, plan.warmup == nil, plan.cooldown == nil else {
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
        if let pace = step.paceSPerKm {
            guard pace.count == 2, pace.allSatisfy({ $0.isFinite && $0 >= 30 && $0 <= 1800 }), pace[0] != pace[1] else {
                throw HealthAccessError("\(context): a pace alert is two different paces in seconds per km")
            }
            guard step.zone == nil else { throw HealthAccessError("\(context): one alert per step, a zone or a pace") }
        }
        if let metric = step.paceMetric {
            guard PaceAlertMetric(rawValue: metric) != nil else {
                throw HealthAccessError("\(context): pace_metric must be current or average, got \(metric)")
            }
            guard step.paceSPerKm != nil else { throw HealthAccessError("\(context): pace_metric goes with pace_s_per_km") }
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
        switch sport {
        case "run": return (.running, .outdoor)
        case "indoor_run": return (.running, .indoor)
        case "walk": return (.walking, .outdoor)
        case "hike": return (.hiking, .outdoor)
        case "cycle": return (.cycling, .outdoor)
        case "indoor_cycle": return (.cycling, .indoor)
        case "open_water_swim": return (.swimming, .outdoor)
        case "indoor_row": return (.rowing, .indoor)
        case "hiit": return (.highIntensityIntervalTraining, .indoor)
        case "elliptical": return (.elliptical, .indoor)
        case "strength": return (.traditionalStrengthTraining, .indoor)
        default: return (.swimming, .indoor)
        }
    }

    /// The activity code the exported workout will carry for a plan of this sport, for the ±2 h fallback match.
    static func exportActivity(for sport: String) -> String {
        switch sport {
        case "indoor_run": return "run"
        case "indoor_cycle": return "cycle"
        case "hike", "hiit", "elliptical", "strength": return "other:\(activity(for: sport).type.rawValue)"
        default: return sport
        }
    }

    struct Built: Sendable {
        let plan: WorkoutPlan
        let warnings: [String]
    }

    /// Verified against WorkoutKit.swiftinterface (iOS 27.1 SDK): CustomWorkout(activity:location:displayName:warmup:blocks:cooldown:),
    /// IntervalBlock(steps:iterations:), IntervalStep(_:step:), WorkoutStep(goal:alert:displayName:) (displayName iOS 18+),
    /// WorkoutGoal.distance/.time/.open, HeartRateZoneAlert(zone:), SpeedRangeAlert.speed(_:unit:metric:) (iOS 27.2 SDK).
    /// Pool length is not expressible; the Watch uses its own setting.
    /// `paceMetric`: the app's setting, for pace alerts on steps whose plan names no `pace_metric`.
    static func build(_ plan: PlanDoc, paceMetric: PaceAlertMetric = .current) throws -> Built {
        let (type, location) = activity(for: plan.sport)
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
        let goal: WorkoutGoal
        switch step.goal.type {
        case "distance_m": goal = .distance(step.goal.value, .meters)
        case "open": goal = .open
        default: goal = .time(step.goal.value, .seconds)
        }
        guard CustomWorkout.supportsGoal(goal, activity: type, location: location) else {
            throw HealthAccessError("\(context): a \(step.goal.type) goal is not supported for \(type.humanName)")
        }
        var alert: (any WorkoutAlert)?
        if let pace = step.paceRange {
            // Seconds per km to metres per second: the slow end is the low speed. The step's own pace_metric wins over
            // the app's setting. Average pace smooths the GPS jumps that make current-pace alerts tap all the time.
            let speeds = (1000 / pace.slow)...(1000 / pace.fast)
            let metric = step.paceMetric.flatMap(PaceAlertMetric.init(rawValue:)) ?? paceMetric
            var paceAlert = SpeedRangeAlert.speed(speeds, unit: .metersPerSecond, metric: metric.workoutKit)
            if metric == .average, !CustomWorkout.supportsAlert(paceAlert, activity: type, location: location) {
                paceAlert = SpeedRangeAlert.speed(speeds, unit: .metersPerSecond, metric: .current)
                warnings.append("\(context): average pace alert not supported for \(type.humanName), current pace used")
            }
            if CustomWorkout.supportsAlert(paceAlert, activity: type, location: location) {
                alert = paceAlert
            } else {
                warnings.append("\(context): pace alert not supported for \(type.humanName), dropped")
            }
        }
        if let zone = step.zone {
            let zoneAlert = HeartRateZoneAlert(zone: zone)
            if CustomWorkout.supportsAlert(zoneAlert, activity: type, location: location) {
                alert = zoneAlert
            } else {
                warnings.append("\(context): heart-rate zone alert not supported for \(type.humanName), dropped")
            }
        }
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
