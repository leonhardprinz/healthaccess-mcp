import UIKit
import WorkoutKit
import XCTest
@testable import HealthAccess

/// Every Watch alert and goal a plan can name (1.1.4): what each becomes in WorkoutKit, current or average, the app's
/// pace setting, the checks, and the sport tables against WorkoutKit's own answers. Built plans only: the scheduler
/// does not run on the simulator.
@MainActor
final class WatchAlertTests: XCTestCase {
    private let work = #"{"goal": {"type": "time_s", "value": 600}, "kind": "work", "pace_s_per_km": [290, 310], "label": "10 min"#
    private let rest = #"{"goal": {"type": "time_s", "value": 120}, "kind": "recovery"}"#
    private let ten = #"{"goal": {"type": "time_s", "value": 600}, "#

    private func plan(_ steps: [String], sport: String = "run") throws -> PlanDoc {
        let json = """
        {"schema": "healthaccess.plan.v1", "id": "2026-12-23T07:00:00Z-3x10min", "created_at": "2026-12-23T07:00:00Z",
         "name": "3x10min", "sport": "\(sport)",
         "blocks": [{"repeat": 3, "steps": [\(steps.joined(separator: ", "))]}]}
        """
        return try HealthAccessJSON.decode(PlanDoc.self, from: Data(json.utf8))
    }

    private func built(_ doc: PlanDoc, setting: PaceAlertMetric = .current) throws -> [IntervalStep] {
        try PlanInstaller.validate(doc)
        let built = try PlanInstaller.build(doc, paceMetric: setting)
        XCTAssertEqual(built.warnings, [], "the simulator's WorkoutKit takes all of these")
        guard case .custom(let custom) = built.plan.workout else {
            XCTFail("not a custom workout")
            return []
        }
        return custom.blocks[0].steps
    }

    private func alerts(_ doc: PlanDoc, setting: PaceAlertMetric) throws -> [SpeedRangeAlert?] {
        try built(doc, setting: setting).map { $0.step.alert as? SpeedRangeAlert }
    }

    // MARK: pace, current or average (the runner's request)

    func testAStepWithoutAlertMetricFollowsTheSetting() throws {
        let doc = try plan([work + "\"}", rest])
        XCTAssertNil(doc.blocks[0].steps[0].alertMetric)
        XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.current, nil])
        XCTAssertEqual(try alerts(doc, setting: .average).map { $0?.metric }, [.average, nil])
    }

    func testTheStepsOwnMetricWinsAndPaceMetricIsReadAsAlertMetric() throws {
        let doc = try plan([work + #"", "alert_metric": "average"}"#, work + #"", "pace_metric": "current"}"#,
                            work + #"", "pace_metric": "average"}"#, rest])
        XCTAssertEqual(doc.blocks[0].steps.map(\.alertMetric), ["average", "current", "average", nil])
        XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.average, .current, .average, nil])
        XCTAssertEqual(try alerts(doc, setting: .average).map { $0?.metric }, [.average, .current, .average, nil])
    }

    func testTheRangeStaysTheSameWithAveragePace() throws {
        let doc = try plan([work + #"", "alert_metric": "average"}"#])
        let alert = try XCTUnwrap(try alerts(doc, setting: .current).first ?? nil)
        // 4:50 to 5:10 per km is 1000/310 to 1000/290 metres per second.
        XCTAssertEqual(alert.target.lowerBound.converted(to: .metersPerSecond).value, 1000 / 310, accuracy: 0.0001)
        XCTAssertEqual(alert.target.upperBound.converted(to: .metersPerSecond).value, 1000 / 290, accuracy: 0.0001)
    }

    func testARideTakesAveragePaceToo() throws {
        let ride = #"{"goal": {"type": "time_s", "value": 600}, "pace_s_per_km": [109, 120], "alert_metric": "average"}"#
        for sport in ["cycle", "indoor_cycle", "indoor_run"] {
            let doc = try plan([ride], sport: sport)
            XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.average], sport)
        }
    }

    func testThePlanFileKeepsAlertMetricAndLeavesUnsetFieldsOut() throws {
        let doc = try plan([work + #"", "pace_metric": "average"}"#, work + "\"}"])
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(doc.blocks[0].steps), encoding: .utf8))
        XCTAssertTrue(json.contains(#""alert_metric":"average""#), json)
        XCTAssertFalse(json.contains("pace_metric"), json)
        XCTAssertEqual(json.components(separatedBy: "alert_metric").count - 1, 1, json)
        XCTAssertFalse(json.contains("hr_bpm"), json)
        XCTAssertFalse(json.contains("time_s\":null"), json)
    }

    // MARK: every other alert

    func testEveryAlertBecomesItsWorkoutKitAlert() throws {
        let ride = try built(plan([
            ten + #""hr_bpm": [145, 130]}"#,
            ten + #""pace_target_s_per_km": 120, "alert_metric": "average"}"#,
            ten + #""power_w": [240, 200], "alert_metric": "average"}"#,
            ten + #""power_target_w": 220}"#,
            ten + #""power_zone": 3}"#,
            ten + #""cadence": [95, 85]}"#,
            ten + #""cadence_target": 90}"#,
        ], sport: "cycle"))
        XCTAssertEqual(ride.count, 7)
        let hr = try XCTUnwrap(ride[0].step.alert as? HeartRateRangeAlert)
        XCTAssertEqual(hr.target.lowerBound.value, 130)
        XCTAssertEqual(hr.target.upperBound.value, 145)
        let pace = try XCTUnwrap(ride[1].step.alert as? SpeedThresholdAlert)
        XCTAssertEqual(pace.target.converted(to: .metersPerSecond).value, 1000 / 120, accuracy: 0.0001)
        XCTAssertEqual(pace.metric, .average)
        let power = try XCTUnwrap(ride[2].step.alert as? PowerRangeAlert)
        XCTAssertEqual(power.target.lowerBound.converted(to: .watts).value, 200)
        XCTAssertEqual(power.target.upperBound.converted(to: .watts).value, 240)
        XCTAssertEqual(power.metric, .average)
        let target = try XCTUnwrap(ride[3].step.alert as? PowerThresholdAlert)
        XCTAssertEqual(target.target.converted(to: .watts).value, 220)
        XCTAssertEqual(target.metric, .current, "power watches the current value unless the step says average")
        XCTAssertEqual(try XCTUnwrap(ride[4].step.alert as? PowerZoneAlert).zone, 3)
        let cadence = try XCTUnwrap(ride[5].step.alert as? CadenceRangeAlert)
        XCTAssertEqual(cadence.target.lowerBound.value, 85)
        XCTAssertEqual(cadence.target.upperBound.value, 95)
        XCTAssertEqual(try XCTUnwrap(ride[6].step.alert as? CadenceThresholdAlert).target.value, 90)
    }

    func testThePaceSettingDoesNotTouchPower() throws {
        let doc = try plan([ten + #""power_w": [200, 240]}"#, ten + #""pace_target_s_per_km": 300}"#], sport: "run")
        let steps = try built(doc, setting: .average)
        XCTAssertEqual((steps[0].step.alert as? PowerRangeAlert)?.metric, .current)
        XCTAssertEqual((steps[1].step.alert as? SpeedThresholdAlert)?.metric, .average)
    }

    func testASwimSendOffIsADistanceWithItsTime() throws {
        let doc = try plan([#"{"goal": {"type": "distance_m", "value": 100, "time_s": 120}, "kind": "work", "hr_bpm": [125, 145]}"#],
                           sport: "pool_swim")
        XCTAssertEqual(doc.blocks[0].steps[0].goal.timeS, 120)
        XCTAssertEqual(doc.parts.first?.goal, "100 m in 2:00")
        XCTAssertEqual(doc.estimatedSeconds, 360, "3 × 2:00")
        let step = try XCTUnwrap(try built(doc).first)
        guard #available(iOS 18.0, *) else { return }
        guard case .poolSwimDistanceWithTime(let distance, let time) = step.step.goal else {
            return XCTFail("not a distance with a time: \(step.step.goal)")
        }
        XCTAssertEqual(distance.converted(to: .meters).value, 100)
        XCTAssertEqual(time.converted(to: .seconds).value, 120)
    }

    // MARK: checks

    func testTheChecksRefuseWhatTheWatchCannotDo() throws {
        let refused: [(String, String, String)] = [
            (work + #"", "alert_metric": "rolling"}"#, "run", "current or average"),
            (ten + #""alert_metric": "average"}"#, "run", "goes with pace_s_per_km"),
            (ten + #""zone": 2, "alert_metric": "average"}"#, "run", "goes with pace_s_per_km"),
            (ten + #""hr_bpm": [120, 140], "alert_metric": "average"}"#, "run", "goes with pace_s_per_km"),
            (work + #"", "zone": 2}"#, "run", "this one has zone and pace_s_per_km"),
            (ten + #""zone": 2, "hr_bpm": [120, 140]}"#, "run", "this one has zone and hr_bpm"),
            (ten + #""power_w": [200, 240], "cadence": [85, 95]}"#, "cycle", "this one has power_w and cadence"),
            (ten + #""power_w": [200, 240]}"#, "indoor_run", "power alerts for run, cycle, indoor_cycle only"),
            (ten + #""power_zone": 3}"#, "run", "power zone alerts for cycle, indoor_cycle only"),
            (ten + #""cadence": [170, 180]}"#, "walk", "cadence alerts for run, cycle, indoor_cycle only"),
            (ten + #""pace_target_s_per_km": 300}"#, "pool_swim", "pace alerts for run"),
            (ten + #""hr_bpm": [20, 140]}"#, "run", "hr_bpm is two different numbers from 30 to 250"),
            (ten + #""hr_bpm": [140, 140]}"#, "run", "hr_bpm is two different numbers"),
            (ten + #""power_zone": 11}"#, "cycle", "power_zone must be 1–10"),
            (ten + #""cadence_target": 0}"#, "run", "cadence_target is a number from 1 to 300"),
            (#"{"goal": {"type": "distance_m", "value": 100, "time_s": 120}}"#, "run", "a distance with a time for pool_swim"),
            (#"{"goal": {"type": "time_s", "value": 100, "time_s": 120}}"#, "pool_swim", "goes with a distance_m goal"),
        ]
        for (step, sport, says) in refused {
            XCTAssertThrowsError(try PlanInstaller.validate(plan([step], sport: sport)), says) { error in
                XCTAssertTrue("\(error)".contains(says), "\(says): \(error)")
            }
        }
    }

    /// The sport table (docs/sports.json, which the server reads too) must say what WorkoutKit says, sport by sport.
    func testTheSportTableMatchesWorkoutKit() {
        XCTAssertGreaterThanOrEqual(Sports.all.count, 80)
        for spec in Sports.all {
            let sport = spec.sport, t = spec.activity, l = spec.location
            XCTAssertEqual(t.rawValue, spec.hk, "\(sport): Apple number")
            XCTAssertNotNil(UIImage(systemName: spec.symbol), "\(sport): symbol \(spec.symbol)")
            XCTAssertEqual(PlanInstaller.activity(for: sport).type, t, sport)
            func yes(_ a: any WorkoutAlert) -> Bool { CustomWorkout.supportsAlert(a, activity: t, location: l) }
            func goal(_ g: WorkoutGoal) -> Bool { CustomWorkout.supportsGoal(g, activity: t, location: l) }
            XCTAssertTrue(goal(.time(600, .seconds)), "\(sport): time")
            XCTAssertTrue(goal(.open), "\(sport): open")
            XCTAssertEqual(goal(.distance(1000, .meters)), spec.distance, "\(sport): distance")
            XCTAssertTrue(yes(HeartRateZoneAlert(zone: 2)), "\(sport): heart-rate zone")
            XCTAssertTrue(yes(HeartRateRangeAlert.heartRate(120...140)), "\(sport): heart-rate range")
            XCTAssertEqual(yes(SpeedRangeAlert.speed(3...4, unit: .metersPerSecond, metric: .average)), spec.pace, "\(sport): average pace range")
            XCTAssertEqual(yes(SpeedRangeAlert.speed(3...4, unit: .metersPerSecond, metric: .current)), spec.pace && !spec.paceAverageOnly,
                           "\(sport): current pace range")
            XCTAssertEqual(yes(SpeedThresholdAlert.speed(3.5, unit: .metersPerSecond, metric: .current)), spec.pace && !spec.paceAverageOnly,
                           "\(sport): pace target")
            if #available(iOS 17.4, *) {
                XCTAssertEqual(yes(PowerRangeAlert.power(200...240, unit: .watts, metric: .average)), spec.power, "\(sport): power range")
                XCTAssertEqual(yes(PowerThresholdAlert.power(220, unit: .watts, metric: .average)), spec.power, "\(sport): power target")
            }
            XCTAssertEqual(yes(PowerZoneAlert(zone: 3)), spec.powerZone, "\(sport): power zone")
            XCTAssertEqual(yes(CadenceRangeAlert.cadence(85...95)), spec.cadence, "\(sport): cadence")
            XCTAssertEqual(yes(CadenceThresholdAlert.cadence(90)), spec.cadence, "\(sport): cadence target")
            if #available(iOS 18.0, *) {
                let sendOff = WorkoutGoal.poolSwimDistanceWithTime(Measurement(value: 100, unit: .meters),
                                                                   Measurement(value: 120, unit: .seconds))
                XCTAssertEqual(goal(sendOff), spec.sendOff, "\(sport): distance with a time")
            }
            // No sport takes a calorie goal in a custom workout; a single-goal plan takes one for every sport.
            XCTAssertFalse(goal(.energy(300, .kilocalories)), "\(sport): energy in steps")
            XCTAssertTrue(SingleGoalWorkout.supportsGoal(.energy(300, .kilocalories), activity: t, location: l), "\(sport): single energy")
            XCTAssertEqual(SingleGoalWorkout.supportsGoal(.distance(1000, .meters), activity: t, location: l), spec.distance,
                           "\(sport): single distance")
            if spec.pacer { XCTAssertTrue(PacerWorkout.supportsActivity(t), "\(sport): pacer") }
            XCTAssertTrue(spec.matches.allSatisfy { PlanInstaller.activityFits($0, sport: sport) }, sport)
        }
        XCTAssertEqual(Sports.activityName("other:57"), "yoga")
        XCTAssertEqual(Sports.activityName("run"), "run")
    }

    // MARK: every sport, one goal, multisport

    func testEverySportBuildsAPlanForTheWatch() throws {
        for spec in Sports.all {
            let goal = spec.distance ? #"{"type": "distance_m", "value": 1000}"# : #"{"type": "time_s", "value": 600}"#
            let doc = try plan(["{\"goal\": \(goal), \"hr_bpm\": [120, 140]}"], sport: spec.sport)
            XCTAssertEqual(try built(doc).count, 1, spec.sport)
        }
    }

    func testASingleGoalPlanTakesCalories() throws {
        func single(_ sport: String, _ goal: String) throws -> WorkoutPlan.Workout {
            let json = """
            {"schema": "healthaccess.plan.v1", "id": "2026-12-23T07:00:00Z-one", "name": "One", "sport": "\(sport)",
             "blocks": [], "single_goal": \(goal)}
            """
            let doc = try HealthAccessJSON.decode(PlanDoc.self, from: Data(json.utf8))
            try PlanInstaller.validate(doc)
            return try PlanInstaller.build(doc).plan.workout
        }
        guard case .goal(let yoga) = try single("yoga", #"{"type": "energy_kcal", "value": 300}"#) else { return XCTFail("not one goal") }
        XCTAssertEqual(yoga.activity, .yoga)
        XCTAssertEqual(yoga.goal, .energy(300, .kilocalories))
        guard case .goal(let run) = try single("run", #"{"type": "distance_m", "value": 5000}"#) else { return XCTFail("not one goal") }
        XCTAssertEqual(run.goal, .distance(5000, .meters))
        guard case .goal(let swim) = try single("open_water_swim", #"{"type": "time_s", "value": 1800}"#) else { return XCTFail("not one goal") }
        XCTAssertEqual(swim.swimmingLocation, .openWater)
        XCTAssertThrowsError(try single("yoga", #"{"type": "distance_m", "value": 1000}"#))
        XCTAssertThrowsError(try single("run", #"{"type": "steps", "value": 1000}"#))
    }

    func testAMultisportPlanChainsItsLegs() throws {
        func multi(_ legs: String) throws -> WorkoutPlan.Workout {
            let json = """
            {"schema": "healthaccess.plan.v1", "id": "2026-12-23T07:00:00Z-tri", "name": "Tri", "sport": "multisport",
             "blocks": [], "multisport": {"legs": \(legs)}}
            """
            let doc = try HealthAccessJSON.decode(PlanDoc.self, from: Data(json.utf8))
            try PlanInstaller.validate(doc)
            XCTAssertEqual(doc.summaryLine.isEmpty, false)
            return try PlanInstaller.build(doc).plan.workout
        }
        guard case .swimBikeRun(let tri) = try multi(#"["open_water_swim", "cycle", "run"]"#) else { return XCTFail("not multisport") }
        XCTAssertEqual(tri.activities, [.swimming(.openWater), .cycling(.outdoor), .running(.outdoor)])
        guard case .swimBikeRun(let brick) = try multi(#"["indoor_cycle", "indoor_run"]"#) else { return XCTFail("not multisport") }
        XCTAssertEqual(brick.activities, [.cycling(.indoor), .running(.indoor)])
        XCTAssertThrowsError(try multi(#"["run"]"#))
        XCTAssertThrowsError(try multi(#"["row", "run"]"#))
    }

    func testAWheelchairRunAlertsOnTheAveragePace() throws {
        let doc = try plan([#"{"goal": {"type": "distance_m", "value": 1000}, "pace_s_per_km": [240, 260]}"#], sport: "wheelchair_run")
        XCTAssertEqual((try built(doc, setting: .current).first?.step.alert as? SpeedRangeAlert)?.metric, .average)
    }

    // MARK: See parts and the setting

    func testSeePartsNamesEveryAlert() throws {
        let doc = try plan([work + #"", "alert_metric": "average"}"#, ten + #""hr_bpm": [130, 145]}"#,
                            ten + #""power_w": [200, 240], "alert_metric": "average"}"#, ten + #""cadence_target": 175}"#])
        let paces = doc.parts.prefix(4).map(\.pace)
        XCTAssertEqual(paces, ["4:50–5:10 per km, average", "130–145 bpm", "200–240 W, average", "175 per min"])
    }

    func testTheSettingIsCurrentUnlessChangedAndIsStored() {
        let settings = AppSettings.shared
        let before = settings.paceAlertMetric
        defer { settings.paceAlertMetric = before }
        settings.paceAlertMetric = .average
        XCTAssertEqual(UserDefaults.standard.string(forKey: AppSettings.key("paceAlertMetric")), "average")
        settings.paceAlertMetric = .current
        XCTAssertEqual(UserDefaults.standard.string(forKey: AppSettings.key("paceAlertMetric")), "current")
        XCTAssertEqual(PaceAlertMetric.allCases, [.current, .average])
    }
}
