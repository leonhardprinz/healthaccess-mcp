import HealthKit
import XCTest
@testable import HealthAccess

/// What 1.1.7 adds to the day files: heart rate during sleep (issue #5), medication doses (issue #3), and words where
/// Swift printed `HKStateOfMindLabel(rawValue: 17)`.
final class DayFiles117Tests: XCTestCase {
    private func at(_ iso: String) -> Date { HealthAccessJSON.date(iso)! }

    // MARK: sleep windows

    /// A nap in the afternoon must not pull the whole morning into "heart rate during sleep".
    func testTheHoursBetweenANightAndANapAreNotSleep() {
        func sample(_ value: Int, _ from: String, _ to: String) -> SleepNights.Sample {
            .init(source: "w", sourceName: "Watch", value: value, start: at(from), end: at(to))
        }
        let night = SleepNights.night(
            [sample(3, "2026-12-27T22:00:00Z", "2026-12-28T02:00:00Z"), sample(5, "2026-12-28T02:00:00Z", "2026-12-28T06:00:00Z"),
             sample(3, "2026-12-28T13:00:00Z", "2026-12-28T13:40:00Z")],
            dayStart: at("2026-12-27T23:00:00Z"), dayEnd: at("2026-12-28T23:00:00Z"))
        XCTAssertEqual(night?.windows, [DateInterval(start: at("2026-12-27T22:00:00Z"), end: at("2026-12-28T06:00:00Z")),
                                        DateInterval(start: at("2026-12-28T13:00:00Z"), end: at("2026-12-28T13:40:00Z"))])
    }

    // MARK: words

    @available(iOS 18.0, *)
    func testMoodsAreWordsAndMatchApplesOwnValues() {
        func label(_ l: HKStateOfMind.Label) -> String { HealthWords.word(l.rawValue, HealthWords.moodLabel) }
        XCTAssertEqual([label(.amazed), label(.happy), label(.surprised), label(.worried), label(.annoyed), label(.satisfied)],
                       ["amazed", "happy", "surprised", "worried", "annoyed", "satisfied"])
        func association(_ a: HKStateOfMind.Association) -> String { HealthWords.word(a.rawValue, HealthWords.moodAssociation) }
        XCTAssertEqual([association(.community), association(.currentEvents), association(.selfCare), association(.work), association(.weather)],
                       ["community", "current_events", "self_care", "work", "weather"])
        func valence(_ v: Double) -> String? {
            HKStateOfMind.ValenceClassification(valence: v).map { HealthWords.word($0.rawValue, HealthWords.valence) }
        }
        XCTAssertEqual([valence(-1), valence(0), valence(1)], ["very_unpleasant", "neutral", "very_pleasant"])
    }

    @available(iOS 18.1, *)
    func testAssessmentRisksAndTheAudiogramAreWords() {
        XCTAssertEqual(HealthWords.word(HKGAD7Assessment.Risk.severe.rawValue, HealthWords.gad7Risk), "severe")
        XCTAssertEqual(HealthWords.word(HKPHQ9Assessment.Risk.moderatelySevere.rawValue, HealthWords.phq9Risk), "moderately_severe")
        XCTAssertEqual(HealthWords.word(HKPHQ9Assessment.Risk.severe.rawValue, HealthWords.phq9Risk), "severe")
        XCTAssertEqual(HealthWords.word(HKAudiogramSensitivityTestSide.right.rawValue, ["left", "right"], first: 0), "right")
        XCTAssertEqual(HealthWords.word(HKAudiogramConductionType.air.rawValue, ["air"], first: 0), "air")
    }

    /// A value a later iOS adds stays readable and never crashes the export.
    func testAValueWeDoNotKnowIsWrittenAsItsNumber() {
        XCTAssertEqual(HealthWords.word(99, HealthWords.moodLabel), "value_99")
        XCTAssertEqual(HealthWords.word(0, HealthWords.moodLabel), "value_0")
        XCTAssertEqual(HealthWords.word(-1, HealthWords.valence), "value_-1")
    }

    // MARK: medications

    @available(iOS 26.0, *)
    func testDoseWordsMatchApplesOwnValues() {
        func status(_ s: HKMedicationDoseEvent.LogStatus) -> String { HealthWords.word(s.rawValue, HealthWords.doseStatus) }
        XCTAssertEqual([status(.notInteracted), status(.notificationNotSent), status(.snoozed), status(.taken), status(.skipped), status(.notLogged)],
                       ["not_interacted", "notification_not_sent", "snoozed", "taken", "skipped", "not_logged"])
        XCTAssertEqual(HealthWords.word(HKMedicationDoseEvent.ScheduleType.asNeeded.rawValue, HealthWords.doseSchedule), "as_needed")
        XCTAssertEqual(HealthWords.word(HKMedicationDoseEvent.ScheduleType.schedule.rawValue, HealthWords.doseSchedule), "scheduled")
    }

    func testADoseHasTheNameAndItsCodesInAFixedOrder() throws {
        let codes = [MedicationDose.Code(system: "rxnorm", code: "2"), .init(system: "rxnorm", code: "1")]
        let dose = MedicationDose(name: "Ibuprofen 200 mg", nickname: "Knee", form: "tablet", codes: codes, at: at("2026-12-28T07:05:00Z"),
                                  scheduledFor: at("2026-12-28T07:00:00Z"), status: 4, schedule: 2, dose: 1.5, scheduledDose: 2, unit: "count")
        let json = dose.json
        XCTAssertEqual(json["name"] as? String, "Ibuprofen 200 mg")
        XCTAssertEqual(json["nickname"] as? String, "Knee")
        XCTAssertEqual(json["status"] as? String, "taken")
        XCTAssertEqual(json["schedule"] as? String, "scheduled")
        XCTAssertEqual(json["dose"] as? Double, 1.5)
        XCTAssertEqual((json["codes"] as? [JSONObject])?.compactMap { $0["code"] as? String }, ["1", "2"])
        XCTAssertNoThrow(try JSONBuilder.data(["entries": [json]]))
    }

    func testADoseOfAMedicationNoLongerSharedStillHasItsTimeAndStatus() throws {
        let dose = MedicationDose(name: nil, nickname: nil, form: nil, codes: [], at: at("2026-12-28T07:05:00Z"), scheduledFor: nil,
                                  status: 5, schedule: 1, dose: nil, scheduledDose: nil, unit: "count")
        let text = try XCTUnwrap(String(data: JSONBuilder.data(dose.json), encoding: .utf8))
        XCTAssertTrue(text.contains("skipped"))
        XCTAssertTrue(dose.json["name"] is NSNull)
        XCTAssertTrue(dose.json["scheduled_for"] is NSNull)
    }

    /// Health hands the list over in any order; the file must not change because of it.
    func testTheMedicationListIsSortedWithArchivedOnesLast() {
        func med(_ name: String, archived: Bool = false) -> Medication {
            .init(name: name, nickname: nil, form: "capsule", codes: [], hasSchedule: true, archived: archived)
        }
        let names = Medication.json([med("Zinc"), med("Aspirin", archived: true), med("Iron")]).compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["Iron", "Zinc", "Aspirin"])
    }

    /// Asking for dose events with everything else makes HealthKit throw, so they must never get into that request.
    @MainActor
    func testMedicationsStayOutOfTheNormalPermissionRequest() {
        let names = HealthService().readTypes(includeReproductive: true).map(\.identifier)
        XCTAssertFalse(names.contains { $0.localizedCaseInsensitiveContains("medicationdose") || $0.localizedCaseInsensitiveContains("annotatedmedication") })
        XCTAssertTrue(names.count > 100)
    }

    // MARK: rating prompt

    func testTheRatingPromptWaitsForTheSecondPlanAndThenFourMonths() {
        let now = at("2026-12-29T12:00:00Z")
        XCTAssertFalse(RatingPrompt.due(plansOnWatch: 0, askedAt: nil, now: now))
        XCTAssertFalse(RatingPrompt.due(plansOnWatch: 1, askedAt: nil, now: now))
        XCTAssertTrue(RatingPrompt.due(plansOnWatch: 2, askedAt: nil, now: now))
        XCTAssertFalse(RatingPrompt.due(plansOnWatch: 9, askedAt: now.addingTimeInterval(-119 * 86400), now: now))
        XCTAssertTrue(RatingPrompt.due(plansOnWatch: 9, askedAt: now.addingTimeInterval(-121 * 86400), now: now))
    }
}
