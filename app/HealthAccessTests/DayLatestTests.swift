import HealthKit
import XCTest
@testable import HealthAccess

/// Issue #2: the day files' "latest" values (resting heart rate, walking heart rate, VO2 max…) took the oldest sample of
/// the day, because Health applied `limit: 1` to an unsorted query and the app sorted afterwards. Health cannot be
/// queried on the simulator without the athlete's permission, so these test the query the app builds and the one-time
/// rewrite of the day files already written.
final class DayLatestTests: XCTestCase {
    private let type = HKQuantityType(.restingHeartRate)
    private let start = Date(timeIntervalSinceReferenceDate: 818_000_000)

    func testTheNewestSampleIsSortedInTheQueryBeforeTheLimit() {
        let query = HealthService.quantityDescriptor(type, from: start, to: start.addingTimeInterval(86_400), limit: 1, newestFirst: true)
        XCTAssertEqual(query.limit, 1)
        XCTAssertEqual(query.sortDescriptors.count, 1, "a limited query without a sort hands back whichever sample Health finds first")
        XCTAssertEqual(query.sortDescriptors.first?.order, .reverse)
    }

    func testOldestFirstQueriesSortForward() {
        let query = HealthService.quantityDescriptor(type, from: start, to: start.addingTimeInterval(86_400), limit: nil, newestFirst: false)
        XCTAssertNil(query.limit)
        XCTAssertEqual(query.sortDescriptors.first?.order, .forward)
    }

    func testTheNewestOfThreeSamplesComesFirstInTheSortedOrder() {
        // The query's own sort, applied to three samples of one day: 06:10 (82 bpm), 07:30 (61), 22:40 (58).
        let bpm = HKUnit.count().unitDivided(by: .minute())
        let samples = [(6.1, 82.0), (22.4, 58.0), (7.3, 61.0)].map { hour, value in
            HKQuantitySample(type: type, quantity: HKQuantity(unit: bpm, doubleValue: value),
                             start: start.addingTimeInterval(hour * 3600), end: start.addingTimeInterval(hour * 3600))
        }
        let query = HealthService.quantityDescriptor(type, from: start, to: start.addingTimeInterval(86_400), limit: 1, newestFirst: true)
        let first = samples.sorted(using: query.sortDescriptors).first
        XCTAssertEqual(first?.quantity.doubleValue(for: bpm), 58)
    }

    func testEveryDayFileIsCheckedAgainOnce() {
        // A folder written since day 1000 by history import, last synced on day 2730: every day up to the day before
        // yesterday is queued; today and yesterday are written by the sync itself.
        XCTAssertEqual(AppModel.dayRewriteRange(today: 2733, lastDaySync: 2730, coverageStart: 1000, backfillDays: 60, maxDays: nil), 1000...2731)
        // The 1.0.5 sleep rewrite stays capped at a year.
        XCTAssertEqual(AppModel.dayRewriteRange(today: 2733, lastDaySync: 2730, coverageStart: 1000, backfillDays: 60, maxDays: 365), 2368...2731)
        // No coverage start stored yet: the first run's window.
        XCTAssertEqual(AppModel.dayRewriteRange(today: 2733, lastDaySync: 2730, coverageStart: nil, backfillDays: 60, maxDays: nil), 2673...2731)
    }

    func testANewInstallHasNothingToRewrite() {
        XCTAssertNil(AppModel.dayRewriteRange(today: 2733, lastDaySync: nil, coverageStart: 1000, backfillDays: 60, maxDays: nil))
        XCTAssertNil(AppModel.dayRewriteRange(today: 2733, lastDaySync: 2733, coverageStart: 2732, backfillDays: 60, maxDays: nil))
    }
}
