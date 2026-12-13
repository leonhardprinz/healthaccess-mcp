import WorkoutKit
import XCTest
@testable import HealthAccess

/// The tidy after each Put on Watch, Put on Watch again, plan joins after a plan left the Watch, and the workout file.
/// Apple's scheduler does not work on the simulator, so these test the decisions, not WorkoutKit's schedule.
@MainActor
final class WatchTidyTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 818_000_000)
    private func at(hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }
    private func entry(_ id: UUID, _ hours: Double?) -> PlanInstaller.ScheduledEntry {
        PlanInstaller.ScheduledEntry(id: id, date: hours.map(at(hours:)))
    }

    private func plan(_ name: String, scheduledFor: String?) throws -> PlanDoc {
        let time = scheduledFor.map { "\"scheduled_for\": \"\($0)\"," } ?? ""
        let json = """
        {"schema": "healthaccess.plan.v1", "id": "2026-12-08T10:08:21Z-\(name.lowercased())", "created_at": "2026-12-08T10:08:21Z",
         "name": "\(name)", "sport": "pool_swim", \(time)
         "warmup": {"goal": {"type": "distance_m", "value": 200}, "label": "Warm-up 200"},
         "blocks": [{"repeat": 2, "steps": [
           {"goal": {"type": "distance_m", "value": 100}, "kind": "work", "label": "100 @1:55", "zone": 3},
           {"goal": {"type": "time_s", "value": 20}, "kind": "recovery", "label": "Rest"}]}],
         "cooldown": {"goal": {"type": "distance_m", "value": 200}, "label": "Cool-down"}}
        """
        return try HealthAccessJSON.decode(PlanDoc.self, from: Data(json.utf8))
    }

    // MARK: tidy

    func testTidyKeepsEverythingAheadAndTheLastOne() {
        let old = UUID(), older = UUID(), last = UUID(), justNow = UUID(), tomorrow = UUID(), nextWeek = UUID(), new = UUID()
        let entries = [entry(old, -24 * 10), entry(older, -48), entry(last, -26), entry(justNow, -1),
                       entry(tomorrow, 24), entry(nextWeek, 24 * 7), entry(new, 0.5)]
        let leaving = PlanInstaller.tidySelection(entries, keep: [new], now: now)
        XCTAssertEqual(leaving, [old, older])
    }

    func testTidyNeverTakesTheKeptPlan() {
        // Put on Watch again for a time that has passed: the plan itself stays, the last other one stays, the rest goes.
        let again = UUID(), last = UUID(), old = UUID()
        let entries = [entry(again, -30), entry(last, -50), entry(old, -200)]
        XCTAssertEqual(PlanInstaller.tidySelection(entries, keep: [again], now: now), [old])
    }

    func testTidyLeavesASingleOldPlan() {
        let only = UUID(), new = UUID()
        XCTAssertTrue(PlanInstaller.tidySelection([entry(only, -100), entry(new, 2)], keep: [new], now: now).isEmpty)
        XCTAssertTrue(PlanInstaller.tidySelection([], keep: [], now: now).isEmpty)
    }

    func testTidyCountsAnEntryWithoutADateAsOldest() {
        let undated = UUID(), last = UUID(), new = UUID()
        let leaving = PlanInstaller.tidySelection([entry(undated, nil), entry(last, -5), entry(new, 1)], keep: [new], now: now)
        XCTAssertEqual(leaving, [undated])
    }

    // MARK: Put on Watch again

    func testAgainUsesThePlanTimeWhileItIsAhead() throws {
        let model = AppModel.shared
        let doc = try plan("Ahead", scheduledFor: "2030-01-01T10:00:00Z")
        XCTAssertEqual(model.againDate(for: doc, now: now), doc.scheduledFor)
    }

    func testAgainForAPassedPlanIsInTwoMinutesOnAFullMinute() throws {
        let model = AppModel.shared
        for doc in [try plan("Passed", scheduledFor: "2020-01-01T10:00:00Z"), try plan("NoTime", scheduledFor: nil)] {
            let start = Date(timeIntervalSinceReferenceDate: 818_000_017)
            let date = model.againDate(for: doc, now: start)
            XCTAssertGreaterThanOrEqual(date.timeIntervalSince(start), 120)
            XCTAssertLessThan(date.timeIntervalSince(start), 180)
            XCTAssertEqual(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60), 0)
        }
    }

    // MARK: joins after the tidy

    func testAPlanThatLeftTheWatchJoinsByIdButNotByTime() throws {
        let doc = try plan("Gone", scheduledFor: "2026-12-08T11:00:00Z")
        let wk = UUID()
        func item(_ state: String, id: UUID?) -> PlanItem {
            PlanItem(id: doc.id, file: "plans/\(doc.id).json", statusFile: "plans/\(doc.id).status.json", doc: doc, parseError: nil,
                     status: PlanStatus(planId: doc.id, state: state, at: now, error: nil, method: "schedule",
                                        workoutkitId: id?.uuidString, scheduledFor: doc.scheduledFor))
        }
        let cancelled = PlanInstaller.installed(from: [item("cancelled", id: wk)])
        XCTAssertEqual(cancelled.plans.count, 1)
        XCTAssertFalse(cancelled.plans[0].active)
        let start = try XCTUnwrap(doc.scheduledFor)
        XCTAssertEqual(cancelled.match(workoutPlanID: wk, start: start, activity: "pool_swim")?.planId, doc.id)
        XCTAssertNil(cancelled.match(workoutPlanID: nil, start: start, activity: "pool_swim"))

        XCTAssertTrue(PlanInstaller.installed(from: [item("cancelled", id: nil)]).plans.isEmpty)
        let scheduled = PlanInstaller.installed(from: [item("scheduled", id: wk)])
        XCTAssertTrue(scheduled.plans[0].active)
        XCTAssertEqual(scheduled.match(workoutPlanID: nil, start: start, activity: "pool_swim")?.planId, doc.id)
    }

    // MARK: workout file

    func testWorkoutFileIsApplesFormatAndReadsBack() async throws {
        let doc = try plan("W1 Pyramid 1.4k Tue 08.12", scheduledFor: "2026-12-08T11:00:00Z")
        let built = try PlanInstaller.build(doc)
        let url = try await PlanInstaller.workoutFile(built.plan, name: "W1/Pyramid: test")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.pathExtension, "workout")
        XCTAssertEqual(url.lastPathComponent, "W1-Pyramid- test.workout")
        let back = try WorkoutPlan(from: Data(contentsOf: url))
        guard case .custom(let custom) = back.workout else { return XCTFail("not a custom workout") }
        XCTAssertEqual(custom.displayName, doc.name)
        XCTAssertEqual(custom.blocks.count, 1)
        XCTAssertEqual(custom.blocks[0].iterations, 2)
        XCTAssertEqual(back.id, built.plan.id)
    }
}
