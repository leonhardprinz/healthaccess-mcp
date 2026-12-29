import Foundation

/// One dose event of the day file's `medications.entries`, built from plain values so it can be tested: Health gives apps
/// no way to make a dose event.
struct MedicationDose: Sendable, Equatable {
    struct Code: Sendable, Equatable {
        let system: String   // for example RxNorm's address
        let code: String
    }

    /// Apple's name for the medication; nil when the app may no longer read it.
    let name: String?
    /// The name the person gave it in Health.
    let nickname: String?
    let form: String?
    let codes: [Code]
    let at: Date
    let scheduledFor: Date?
    let status: Int
    let schedule: Int
    let dose: Double?
    let scheduledDose: Double?
    let unit: String

    /// The codes are sorted: Health hands them over as a set, and a new order would rewrite the file for nothing.
    var json: JSONObject {
        ["name": name ?? JSONBuilder.null,
         "nickname": nickname ?? JSONBuilder.null,
         "form": form ?? JSONBuilder.null,
         "codes": Self.json(codes),
         "at": HealthAccessJSON.string(at),
         "scheduled_for": JSONBuilder.value(scheduledFor),
         "status": HealthWords.word(status, HealthWords.doseStatus),
         "schedule": HealthWords.word(schedule, HealthWords.doseSchedule),
         "dose": JSONBuilder.value(dose),
         "scheduled_dose": JSONBuilder.value(scheduledDose),
         "unit": unit]
    }

    static func json(_ codes: [Code]) -> [JSONObject] {
        codes.sorted { ($0.system, $0.code) < ($1.system, $1.code) }.map { ["system": $0.system, "code": $0.code] }
    }
}

/// One medication of `profile.json`: what the person takes, also on days without a dose.
struct Medication: Sendable, Equatable {
    let name: String
    let nickname: String?
    let form: String?
    let codes: [MedicationDose.Code]
    let hasSchedule: Bool
    let archived: Bool

    var json: JSONObject {
        ["name": name,
         "nickname": nickname ?? JSONBuilder.null,
         "form": form ?? JSONBuilder.null,
         "codes": MedicationDose.json(codes),
         "has_schedule": hasSchedule,
         "archived": archived]
    }

    static func json(_ list: [Medication]) -> [JSONObject] {
        list.sorted { ($0.archived ? 1 : 0, $0.name, $0.nickname ?? "") < ($1.archived ? 1 : 0, $1.name, $1.nickname ?? "") }.map(\.json)
    }
}
