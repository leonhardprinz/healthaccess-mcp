import WorkoutKit
import XCTest
@testable import HealthAccess

/// Pace alerts on run and ride steps (1.1.4): a step's own `pace_metric` wins, the app's setting decides for the rest,
/// and the checks refuse a wrong or lonely `pace_metric`. Built plans only: the scheduler does not run on the simulator.
@MainActor
final class PaceAlertTests: XCTestCase {
    private let work = #"{"goal": {"type": "time_s", "value": 600}, "kind": "work", "pace_s_per_km": [290, 310], "label": "10 min"#
    private let rest = #"{"goal": {"type": "time_s", "value": 120}, "kind": "recovery"}"#

    private func plan(_ steps: [String], sport: String = "run") throws -> PlanDoc {
        let json = """
        {"schema": "healthaccess.plan.v1", "id": "2026-12-23T07:00:00Z-3x10min", "created_at": "2026-12-23T07:00:00Z",
         "name": "3x10min", "sport": "\(sport)",
         "blocks": [{"repeat": 3, "steps": [\(steps.joined(separator: ", "))]}]}
        """
        return try HealthAccessJSON.decode(PlanDoc.self, from: Data(json.utf8))
    }

    private func alerts(_ doc: PlanDoc, setting: PaceAlertMetric) throws -> [SpeedRangeAlert?] {
        try PlanInstaller.validate(doc)
        let built = try PlanInstaller.build(doc, paceMetric: setting)
        XCTAssertEqual(built.warnings, [], "the simulator's WorkoutKit should take both metrics")
        guard case .custom(let custom) = built.plan.workout else {
            XCTFail("not a custom workout")
            return []
        }
        return custom.blocks[0].steps.map { $0.step.alert as? SpeedRangeAlert }
    }

    func testAStepWithoutPaceMetricFollowsTheSetting() throws {
        let doc = try plan([work + "\"}", rest])
        XCTAssertNil(doc.blocks[0].steps[0].paceMetric)
        XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.current, nil])
        XCTAssertEqual(try alerts(doc, setting: .average).map { $0?.metric }, [.average, nil])
    }

    func testTheStepsOwnPaceMetricWinsOverTheSetting() throws {
        let doc = try plan([work + #"", "pace_metric": "average"}"#, work + #"", "pace_metric": "current"}"#, rest])
        XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.average, .current, nil])
        XCTAssertEqual(try alerts(doc, setting: .average).map { $0?.metric }, [.average, .current, nil])
    }

    func testTheRangeStaysTheSameWithAveragePace() throws {
        let doc = try plan([work + #"", "pace_metric": "average"}"#])
        let alert = try XCTUnwrap(try alerts(doc, setting: .current).first ?? nil)
        // 4:50 to 5:10 per km is 1000/310 to 1000/290 metres per second.
        XCTAssertEqual(alert.target.lowerBound.converted(to: .metersPerSecond).value, 1000 / 310, accuracy: 0.0001)
        XCTAssertEqual(alert.target.upperBound.converted(to: .metersPerSecond).value, 1000 / 290, accuracy: 0.0001)
    }

    func testARideTakesAveragePaceToo() throws {
        let ride = #"{"goal": {"type": "time_s", "value": 600}, "pace_s_per_km": [109, 120], "pace_metric": "average"}"#
        for sport in ["cycle", "indoor_cycle", "indoor_run"] {
            let doc = try plan([ride], sport: sport)
            XCTAssertEqual(try alerts(doc, setting: .current).map { $0?.metric }, [.average], sport)
        }
    }

    func testThePlanFileKeepsPaceMetricAndLeavesItOutWhenUnset() throws {
        let doc = try plan([work + #"", "pace_metric": "average"}"#, work + "\"}"])
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(doc.blocks[0].steps), encoding: .utf8))
        XCTAssertTrue(json.contains(#""pace_metric":"average""#), json)
        XCTAssertEqual(json.components(separatedBy: "pace_metric").count - 1, 1, json)
    }

    func testTheChecksRefuseAWrongOrLonelyPaceMetric() throws {
        XCTAssertThrowsError(try PlanInstaller.validate(plan([work + #"", "pace_metric": "rolling"}"#]))) { error in
            XCTAssertTrue("\(error)".contains("current or average"), "\(error)")
        }
        let lonely = #"{"goal": {"type": "time_s", "value": 600}, "pace_metric": "average"}"#
        XCTAssertThrowsError(try PlanInstaller.validate(plan([lonely]))) { error in
            XCTAssertTrue("\(error)".contains("goes with pace_s_per_km"), "\(error)")
        }
    }

    func testSeePartsSaysAverage() throws {
        let doc = try plan([work + #"", "pace_metric": "average"}"#, work + "\"}"])
        let paces = doc.parts.compactMap(\.pace)
        XCTAssertEqual(paces.first, "4:50–5:10 per km, average")
        XCTAssertTrue(paces.contains("4:50–5:10 per km"))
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
