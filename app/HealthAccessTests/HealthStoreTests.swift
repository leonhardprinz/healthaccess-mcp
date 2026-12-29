import HealthKit
import XCTest
@testable import HealthAccess

/// Writes a made-up night, a nap, a day of heart rate and a mood into the simulator's Health and reads the day file back,
/// so the queries themselves are tested and not only what is built from them. Needs somebody to allow Health on Apple's
/// sheet, so it runs only when asked for: `TEST_RUNNER_HEALTH_STORE=1 xcodebuild … -only-testing:HealthAccessTests/HealthStoreTests test`.
/// Never on a real phone: it writes samples, and deletes them again at the end.
@MainActor
final class HealthStoreTests: XCTestCase {
    func testTheDayFileFromARealHealthStore() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("simulator only")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HEALTH_STORE"] == "1", "set TEST_RUNNER_HEALTH_STORE=1 to write to the simulator's Health")
        guard #available(iOS 18.0, *) else { throw XCTSkip("iOS 18") }
        let store = HKHealthStore()
        let hr = HKQuantityType(.heartRate), hrv = HKQuantityType(.heartRateVariabilitySDNN), sleep = HKCategoryType(.sleepAnalysis)
        let types: Set<HKSampleType> = [hr, hrv, sleep, .stateOfMindType()]
        try await store.requestAuthorization(toShare: types, read: Set(types))

        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -3, to: calendar.startOfDay(for: Date()))!
        func at(_ hour: Double) -> Date { day.addingTimeInterval(hour * 3600) }
        let bpm = HKUnit.count().unitDivided(by: .minute())
        func beat(_ hour: Double, _ value: Double) -> HKSample {
            HKQuantitySample(type: hr, quantity: .init(unit: bpm, doubleValue: value), start: at(hour), end: at(hour))
        }
        func variability(_ hour: Double, _ ms: Double) -> HKSample {
            HKQuantitySample(type: hrv, quantity: .init(unit: .secondUnit(with: .milli), doubleValue: ms), start: at(hour), end: at(hour))
        }
        func slept(_ from: Double, _ to: Double, _ stage: HKCategoryValueSleepAnalysis) -> HKSample {
            HKCategorySample(type: sleep, value: stage.rawValue, start: at(from), end: at(to))
        }
        let samples: [HKSample] = [
            slept(-1, 3, .asleepCore), slept(3, 6, .asleepREM), slept(14, 14.5, .asleepCore),
            beat(-0.5, 60), beat(2.2, 50), beat(2.7, 54), beat(14.2, 64),        // asleep: mean 57, lowest 50
            beat(10.1, 120), beat(10.5, 140), beat(20, 80),                      // awake
            variability(1, 40), variability(4, 60), variability(12, 10),         // asleep: mean 50
            HKStateOfMind(date: at(9), kind: .momentaryEmotion, valence: 0.7, labels: [.happy, .calm], associations: [.selfCare]),
        ]
        try await store.save(samples)
        addTeardownBlock { try await store.delete(samples) }

        let exporter = DayExporter(health: HealthService(), typesWithData: nil, includeReproductive: false)
        let written = try await exporter.document(for: day)
        let doc = try XCTUnwrap(written)
        let night = try XCTUnwrap(doc["sleep"] as? JSONObject)
        XCTAssertEqual((night["hr_avg"] as? NSNumber)?.doubleValue ?? 0, 57, accuracy: 0.01)
        XCTAssertEqual((night["hr_min"] as? NSNumber)?.doubleValue ?? 0, 50, accuracy: 0.01)
        XCTAssertEqual((night["hrv_sdnn_ms"] as? NSNumber)?.doubleValue ?? 0, 50, accuracy: 0.01)

        let hours = try XCTUnwrap((doc["heart"] as? JSONObject)?["hr_hourly"] as? [JSONObject])
        XCTAssertEqual(hours.compactMap { $0["hour"] as? Int }, [2, 10, 14, 20])
        XCTAssertEqual(hours.compactMap { ($0["avg"] as? NSNumber)?.doubleValue }, [52, 130, 64, 80])
        XCTAssertEqual(hours.compactMap { ($0["max"] as? NSNumber)?.doubleValue }, [54, 140, 64, 80])
        XCTAssertEqual(hours.first?["start"] as? String, HealthAccessJSON.string(at(2)))

        let mood = try XCTUnwrap(((doc["mind"] as? JSONObject)?["state_of_mind"] as? [JSONObject])?.first)
        XCTAssertEqual(mood["labels"] as? [String], ["happy", "calm"])
        XCTAssertEqual(mood["associations"] as? [String], ["self_care"])
        XCTAssertEqual(mood["valence_class"] as? String, "pleasant")
        XCTAssertNoThrow(try JSONBuilder.data(doc))
        #endif
    }
}
