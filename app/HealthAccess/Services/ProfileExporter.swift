import Foundation
import HealthKit

/// `profile.json`: the characteristics, read once per sync, written when they change. Age and birth year only, never
/// the full date of birth. With the medication permission it also lists the medications the person chose to share.
enum ProfileExporter {
    static let file = "profile.json"

    static func export(health: HealthService, folder: FolderStore, medications: Bool, now: Date = Date()) async throws -> Bool {
        let c = health.characteristics(now: now)
        var object: JSONObject = [
            "schema": "healthaccess.profile.v1",
            "age": JSONBuilder.value(c.age),
            "birth_year": JSONBuilder.value(c.birthYear),
            "biological_sex": JSONBuilder.value(c.biologicalSex),
            "blood_type": JSONBuilder.value(c.bloodType),
            "wheelchair_use": JSONBuilder.value(c.wheelchairUse),
            "activity_move_mode": JSONBuilder.value(c.activityMoveMode),
            "fitzpatrick_skin_type": JSONBuilder.value(c.fitzpatrickSkinType),
        ]
        let existing = try folder.read(file).flatMap { try? JSONBuilder.object($0) }
        if medications, #available(iOS 26.0, *) {
            // A query that fails (Health locked) keeps the list the file has.
            if let list = try? await health.medications() {
                object["medications"] = Medication.json(list.map(Medication.init))
            } else if let old = existing?["medications"] {
                object["medications"] = old
            }
        }
        if var old = existing {
            old["updated"] = nil
            if NSDictionary(dictionary: old).isEqual(to: object) { return false }
        }
        object["updated"] = HealthAccessJSON.string(now)
        try folder.write(try JSONBuilder.data(object), to: file)
        return true
    }
}

@available(iOS 26.0, *)
extension Medication {
    init(_ m: HKUserAnnotatedMedication) {
        self.init(name: m.medication.displayText, nickname: m.nickname, form: m.medication.generalForm.rawValue,
                  codes: m.medication.relatedCodings.map { MedicationDose.Code(system: $0.system, code: $0.code) },
                  hasSchedule: m.hasSchedule, archived: m.isArchived)
    }
}
