import XCTest
@testable import HealthAccess

/// Issue #1: the day file lists every recorded interval of the night, so a client can answer "when was the first REM?".
/// The intervals come from the source the night's totals come from, plus time in bed from another source, oldest first.
final class SleepStageTests: XCTestCase {
    typealias V = SleepNights.Value
    private let dayStart = Date(timeIntervalSinceReferenceDate: 818_035_200)   // a midnight, UTC
    private var dayEnd: Date { dayStart.addingTimeInterval(86_400) }
    /// Minutes from the day's midnight; negative is the evening before.
    private func at(_ minutes: Double) -> Date { dayStart.addingTimeInterval(minutes * 60) }
    private func watch(_ value: Int, _ from: Double, _ to: Double) -> SleepNights.Sample {
        SleepNights.Sample(source: "com.apple.health.watch", sourceName: "Apple Watch", value: value, start: at(from), end: at(to))
    }
    private func phone(_ value: Int, _ from: Double, _ to: Double) -> SleepNights.Sample {
        SleepNights.Sample(source: "com.apple.health.phone", sourceName: "iPhone", value: value, start: at(from), end: at(to))
    }

    private var night: [SleepNights.Sample] {
        [watch(V.asleepCore, -115, -85), watch(V.asleepDeep, -85, -60), watch(V.asleepREM, -60, -40),
         watch(V.awake, -40, -35), watch(V.asleepCore, -35, 360),
         phone(V.inBed, -125, 365)]
    }

    func testEveryIntervalOfTheNightInOrderWithTimeInBedFromThePhone() throws {
        let n = try XCTUnwrap(SleepNights.night(night, dayStart: dayStart, dayEnd: dayEnd))
        XCTAssertEqual(n.sourceName, "Apple Watch")
        let stages = n.intervals.map { SleepNights.stageName($0.value) }
        XCTAssertEqual(stages, ["in_bed", "core", "deep", "rem", "awake", "core"])
        XCTAssertEqual(n.intervals.first?.sourceName, "iPhone")
        XCTAssertEqual(n.intervals.first?.start, at(-125))
        // the first REM, as a client reads it
        let rem = try XCTUnwrap(n.intervals.first { $0.value == V.asleepREM })
        XCTAssertEqual(rem.start, at(-60))
        XCTAssertEqual(rem.end, at(-40))
        // the totals are untouched by the in-bed record from the phone
        XCTAssertEqual(n.seconds(V.asleep), (30 + 25 + 20 + 395) * 60)
        XCTAssertEqual(n.inBedS, 490 * 60)
    }

    func testGapsStayGaps() throws {
        // The Watch lost the wrist for 20 minutes: no interval fills the gap.
        let samples = [watch(V.asleepCore, -60, -30), watch(V.asleepDeep, -10, 20)]
        let n = try XCTUnwrap(SleepNights.night(samples, dayStart: dayStart, dayEnd: dayEnd))
        XCTAssertEqual(n.intervals.count, 2)
        XCTAssertEqual(n.intervals[0].end, at(-30))
        XCTAssertEqual(n.intervals[1].start, at(-10))
    }

    func testTimeInBedFromTheSameSourceIsNotListedTwice() throws {
        // An app that records both stages and time in bed: its in-bed record is one of its own intervals.
        let samples = [SleepNights.Sample(source: "app", sourceName: "Sleep App", value: V.inBed, start: at(-120), end: at(400)),
                       SleepNights.Sample(source: "app", sourceName: "Sleep App", value: V.asleepUnspecified, start: at(-100), end: at(390))]
        let n = try XCTUnwrap(SleepNights.night(samples, dayStart: dayStart, dayEnd: dayEnd))
        XCTAssertTrue(n.inBed.isEmpty)
        XCTAssertEqual(n.intervals.map { SleepNights.stageName($0.value) }, ["in_bed", "asleep"])
    }

    func testTheNightBeforeBelongsToTheDayBefore() throws {
        // A night that ended yesterday morning is in the samples (they reach back a day) but not in today's intervals.
        let yesterday = [watch(V.asleepCore, -1500, -1100)]
        let n = try XCTUnwrap(SleepNights.night(yesterday + night, dayStart: dayStart, dayEnd: dayEnd))
        XCTAssertFalse(n.intervals.contains { $0.start == at(-1500) })
        XCTAssertEqual(n.intervals.count, 6)
    }

    func testEveryStageHasAName() {
        XCTAssertEqual([V.inBed, V.asleepUnspecified, V.awake, V.asleepCore, V.asleepDeep, V.asleepREM, 99].map(SleepNights.stageName),
                       ["in_bed", "asleep", "awake", "core", "deep", "rem", "unknown"])
    }
}
