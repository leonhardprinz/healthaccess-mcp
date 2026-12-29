import Foundation
import HealthKit

/// `days/YYYY-MM-DD.json`: every group of docs/export-coverage.md that has data for that day. Groups are present only
/// when they hold a value; inside a present group the named fields are explicit `null` when absent. Types the catalog
/// says have no data are not queried.
struct DayExporter: Sendable {
    let health: HealthService
    /// Identifiers with data per the last catalog; nil queries everything.
    let typesWithData: Set<String>?
    let includeReproductive: Bool

    static let schema = "healthaccess.day.v1"

    enum Outcome: Sendable { case written, unchanged, empty }

    /// The keys every day file has; anything else is a group with values.
    static let headerKeys: Set<String> = ["schema", "date", "time_zone", "updated"]

    /// Writes the files for `days`, only when the content changed. Returns the number written.
    func export(days: [Date], folder: FolderStore, log: @Sendable (String) async -> Void) async -> Int {
        var written = 0
        for day in days {
            do {
                if try await exportDay(day, folder: folder) == .written { written += 1 }
            } catch {
                await log("day \(HealthAccessJSON.dayString(day)) failed: \(error.localizedDescription)")
            }
        }
        return written
    }

    /// Builds and writes one day. Throws when Health is locked, so a day read while the phone was locking is not
    /// written half empty (the group queries answer a locked Health with nothing instead of an error).
    func exportDay(_ day: Date, folder: FolderStore) async throws -> Outcome {
        let object = try await document(for: day)
        try await health.probe()
        try Task.checkCancellation()   // a cancelled read answers with nothing too
        return try Self.write(object, day: day, folder: folder)
    }

    /// A day without any group gets no file and never replaces one that has groups; a file is rewritten only when a
    /// value changed.
    static func write(_ object: JSONObject, day: Date, folder: FolderStore) throws -> Outcome {
        guard object.keys.contains(where: { !headerKeys.contains($0) }) else { return .empty }
        let path = "days/\(object["date"] as? String ?? HealthAccessJSON.dayString(day)).json"
        var comparable = object
        comparable["updated"] = nil
        if let existing = try folder.read(path), var old = try? JSONBuilder.object(existing) {
            old["updated"] = nil
            if NSDictionary(dictionary: old).isEqual(to: comparable) { return .unchanged }
        }
        try folder.write(try JSONBuilder.data(object), to: path)
        return .written
    }

    func document(for day: Date, timeZone: TimeZone = .current) async throws -> JSONObject {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let ctx = DayContext(health: health, start: start, end: end, calendar: calendar, typesWithData: typesWithData)

        var object: JSONObject = [
            "schema": Self.schema,
            "date": HealthAccessJSON.dayString(start, timeZone: timeZone),
            "time_zone": timeZone.identifier,
            "updated": HealthAccessJSON.string(Date()),
        ]
        func put(_ key: String, _ group: JSONObject?) {
            guard let group, !group.isEmpty, !JSONBuilder.isAllNull(group) else { return }
            object[key] = group
        }
        put("activity", await ctx.activity())
        put("heart", await ctx.heart())
        put("respiratory", await ctx.respiratory())
        put("sleep", await ctx.sleep())
        put("body", await ctx.body())
        put("blood", await ctx.blood())
        put("mobility", await ctx.mobility())
        put("hearing", await ctx.hearing())
        put("nutrition", await ctx.nutrition())
        put("mind", await ctx.mind())
        put("symptoms", await ctx.symptoms().map { ["entries": $0] })
        if includeReproductive { put("cycle", await ctx.cycle()) }
        put("medications", await ctx.medications().map { ["entries": $0] })
        put("hygiene", await ctx.hygiene())
        put("uv", await ctx.uv())
        put("wheelchair", await ctx.wheelchair())
        put("audiogram", await ctx.audiograms().map { ["entries": $0] })
        put("vision", await ctx.vision().map { ["entries": $0] })
        return object
    }
}

/// One day's window and the small query vocabulary the groups are written with.
struct DayContext: Sendable {
    let health: HealthService
    let start: Date
    let end: Date
    let calendar: Calendar
    let typesWithData: Set<String>?

    // MARK: vocabulary

    func spec(_ name: String) -> HealthTypeSpec? {
        HealthTypes.quantity.first { $0.name == name } ?? HealthTypes.category.first { $0.name == name }
    }

    func has(_ spec: HealthTypeSpec) -> Bool {
        guard let typesWithData else { return true }
        return typesWithData.contains(spec.identifier)
    }

    func quantity(_ name: String) -> (HKQuantityType, HealthUnits.Export)? {
        guard let found = spec(name), found.kind == .quantity, has(found),
              let type = HealthService.quantityType(found), let export = HealthUnits.export(for: found) else { return nil }
        return (type, export)
    }

    func category(_ name: String) -> (HKCategoryType, HealthTypeSpec)? {
        guard let found = spec(name), found.kind == .category, has(found), let type = HealthService.categoryType(found) else { return nil }
        return (type, found)
    }

    /// Newest sample of the day, in the file's unit.
    func latest(_ name: String) async -> Double? {
        guard let (type, export) = quantity(name),
              let sample = try? await health.quantitySamples(type, from: start, to: end, limit: 1, newestFirst: true).first else { return nil }
        return export.value(sample.quantity)
    }

    func sum(_ name: String) async -> Double? {
        guard let (type, export) = quantity(name),
              let q = try? await health.statistics(type, from: start, to: end, options: .cumulativeSum)?.sumQuantity() else { return nil }
        return export.value(q)
    }

    func average(_ name: String) async -> Double? {
        guard let (type, export) = quantity(name),
              let q = try? await health.statistics(type, from: start, to: end, options: .discreteAverage)?.averageQuantity() else { return nil }
        return export.value(q)
    }

    func minMaxAvg(_ name: String) async -> (min: Double?, avg: Double?, max: Double?) {
        guard let (type, export) = quantity(name),
              let stats = try? await health.statistics(type, from: start, to: end, options: [.discreteMin, .discreteAverage, .discreteMax]) else {
            return (nil, nil, nil)
        }
        return (stats.minimumQuantity().map(export.value), stats.averageQuantity().map(export.value), stats.maximumQuantity().map(export.value))
    }

    func samples(_ name: String) async -> [HKQuantitySample] {
        guard let (type, _) = quantity(name) else { return [] }
        return (try? await health.quantitySamples(type, from: start, to: end)) ?? []
    }

    func categorySamples(_ name: String, options: HKQueryOptions = []) async -> [HKCategorySample] {
        guard let (type, _) = category(name) else { return [] }
        return (try? await health.categorySamples(type, from: start, to: end, options: options)) ?? []
    }

    /// Entries of a category type as `[{at, end, value}]` with the value as a word.
    func categoryEntries(_ name: String, extra: ((HKCategorySample) -> JSONObject)? = nil) async -> [JSONObject]? {
        guard let (_, found) = category(name) else { return nil }
        let samples = await categorySamples(name)
        guard !samples.isEmpty else { return nil }
        return samples.map { sample in
            var entry: JSONObject = [
                "at": HealthAccessJSON.string(sample.startDate),
                "end": HealthAccessJSON.string(sample.endDate),
                "value": CategoryValues.word(sample.value, valueType: found.valueType),
            ]
            if let extra { entry.merge(extra(sample)) { _, new in new } }
            return entry
        }
    }

    func times(of samples: [HKCategorySample]) -> [String] { samples.map { HealthAccessJSON.string($0.startDate) } }

    // MARK: groups

    func activity() async -> JSONObject? {
        var g: JSONObject = [:]
        if let summary = try? await health.activitySummary(for: start, calendar: calendar) {
            // Each ring as {goal, actual}: the shape of the contract (docs/schema.md) and the one the MCP server reads.
            // Builds up to 23 wrote them flat ("move_kcal": 655, "move_kcal_goal": 600), which server 1.0.0 could not
            // parse, so it dropped the whole day.
            func ring(_ actual: HKQuantity, _ goal: HKQuantity, _ unit: HKUnit) -> JSONObject {
                ["goal": JSONBuilder.round(goal.doubleValue(for: unit), 0), "actual": JSONBuilder.round(actual.doubleValue(for: unit), 0)]
            }
            var rings: JSONObject = [
                "move_kcal": ring(summary.activeEnergyBurned, summary.activeEnergyBurnedGoal, .kilocalorie()),
                "exercise_min": ring(summary.appleExerciseTime, summary.appleExerciseTimeGoal, .minute()),
                "stand_hours": ring(summary.appleStandHours, summary.appleStandHoursGoal, .count()),
                "move_mode": summary.activityMoveMode == .appleMoveTime ? "move_time" : "active_energy",
            ]
            if summary.activityMoveMode == .appleMoveTime {
                rings["move_min"] = ring(summary.appleMoveTime, summary.appleMoveTimeGoal, .minute())
            }
            if #available(iOS 18.0, *) { rings["paused"] = summary.isPaused }
            g["rings"] = rings
        } else {
            g["rings"] = JSONBuilder.null
        }
        g["steps"] = JSONBuilder.value(await sum("StepCount"))
        g["distance_walking_running_m"] = JSONBuilder.value(await sum("DistanceWalkingRunning"))
        g["distance_cycling_m"] = JSONBuilder.value(await sum("DistanceCycling"))
        g["distance_swimming_m"] = JSONBuilder.value(await sum("DistanceSwimming"))
        for spec in HealthTypes.quantity where spec.name.hasPrefix("Distance") && has(spec) {
            let key = spec.key + "_m"
            if g[key] == nil, let value = await sum(spec.name) { g[key] = value }
        }
        g["flights_climbed"] = JSONBuilder.value(await sum("FlightsClimbed"))
        g["active_energy_kcal"] = JSONBuilder.value(await sum("ActiveEnergyBurned"))
        g["basal_energy_kcal"] = JSONBuilder.value(await sum("BasalEnergyBurned"))
        g["exercise_min"] = JSONBuilder.value(await sum("AppleExerciseTime"))
        g["stand_min"] = JSONBuilder.value(await sum("AppleStandTime"))
        g["move_min"] = JSONBuilder.value(await sum("AppleMoveTime"))
        g["time_in_daylight_min"] = JSONBuilder.value(await sum("TimeInDaylight"))
        g["physical_effort_avg_met"] = JSONBuilder.value(await average("PhysicalEffort"))
        g["push_count"] = JSONBuilder.value(await sum("PushCount"))
        return g
    }

    func heart() async -> JSONObject? {
        var g: JSONObject = [:]
        g["resting_hr"] = JSONBuilder.value(await latest("RestingHeartRate"))
        g["walking_hr_avg"] = JSONBuilder.value(await latest("WalkingHeartRateAverage"))
        let hr = await minMaxAvg("HeartRate")
        if hr.avg != nil, let (type, _) = quantity("HeartRate") {
            let count = (try? await health.count(type, from: start, to: end, cap: 100_000))?.count
            g["hr"] = ["min": JSONBuilder.value(hr.min), "avg": JSONBuilder.value(hr.avg), "max": JSONBuilder.value(hr.max), "samples": JSONBuilder.value(count)] as JSONObject
        } else {
            g["hr"] = JSONBuilder.null
        }
        // By hour, so a spike at night can be told from one at noon (issue #5). Hours without a reading are left out.
        let hours = await hourlyHeartRate()
        if !hours.isEmpty { g["hr_hourly"] = hours }
        g["hrv_sdnn_ms"] = JSONBuilder.value(await average("HeartRateVariabilitySDNN"))
        if let rmssd = await average("HeartRateVariabilityRMSSD") { g["hrv_rmssd_ms"] = rmssd }
        g["recovery_1min_bpm"] = JSONBuilder.value(await latest("HeartRateRecoveryOneMinute"))
        g["vo2max"] = JSONBuilder.value(await latest("VO2Max"))
        g["afib_burden_pct"] = JSONBuilder.value(await latest("AtrialFibrillationBurden"))
        g["peripheral_perfusion_index_pct"] = JSONBuilder.value(await latest("PeripheralPerfusionIndex"))
        var events: JSONObject = [:]
        for (key, name) in [("high_hr", "HighHeartRateEvent"), ("low_hr", "LowHeartRateEvent"), ("irregular_rhythm", "IrregularHeartRhythmEvent"),
                            ("low_cardio_fitness", "LowCardioFitnessEvent"), ("hypertension", "HypertensionEvent")] {
            let samples = await categorySamples(name)
            guard !samples.isEmpty else { continue }
            var entry: JSONObject = ["count": samples.count, "times": times(of: samples)]
            let thresholds = samples.compactMap { ($0.metadata?[HKMetadataKeyHeartRateEventThreshold] as? HKQuantity)?.doubleValue(for: HealthService.bpm) }
            if let threshold = thresholds.first { entry["threshold_bpm"] = JSONBuilder.round(threshold, 0) }
            events[key] = entry
        }
        g["events"] = events.isEmpty ? JSONBuilder.null : events
        return g
    }

    func respiratory() async -> JSONObject? {
        var g: JSONObject = [:]
        g["rate_avg"] = JSONBuilder.value(await average("RespiratoryRate"))
        let spo2 = await minMaxAvg("OxygenSaturation")
        g["spo2"] = spo2.avg == nil ? JSONBuilder.null : ["avg": JSONBuilder.value(spo2.avg), "min": JSONBuilder.value(spo2.min)] as JSONObject
        g["breathing_disturbances"] = JSONBuilder.value(await average("AppleSleepingBreathingDisturbances"))
        let apnea = await categorySamples("SleepApneaEvent")
        g["sleep_apnea_events"] = apnea.isEmpty ? JSONBuilder.null : apnea.count
        g["fev1_l"] = JSONBuilder.value(await latest("ForcedExpiratoryVolume1"))
        g["fvc_l"] = JSONBuilder.value(await latest("ForcedVitalCapacity"))
        g["peak_flow_l_min"] = JSONBuilder.value(await latest("PeakExpiratoryFlowRate"))
        g["inhaler_usage"] = JSONBuilder.value(await sum("InhalerUsage"))
        return g
    }

    func sleep() async -> JSONObject? {
        // A night counts for the day it ends on, as a whole (see SleepNights): the samples reach back a day.
        guard let (type, _) = category("SleepAnalysis"),
              let raw = try? await health.categorySamples(type, from: start.addingTimeInterval(-SleepNights.lookBack), to: end),
              let night = SleepNights.night(raw.map(SleepNights.Sample.init), dayStart: start, dayEnd: end) else { return nil }
        typealias V = SleepNights.Value
        func nonNull(_ x: Int) -> Any { x > 0 ? x : JSONBuilder.null }
        var g: JSONObject = [:]
        // Null when no source recorded time in bed: the Watch records sleep stages only.
        g["in_bed_s"] = nonNull(night.inBedS ?? 0)
        g["asleep_s"] = nonNull(night.seconds(V.asleep))
        g["core_s"] = nonNull(night.seconds([V.asleepCore]))
        g["deep_s"] = nonNull(night.seconds([V.asleepDeep]))
        g["rem_s"] = nonNull(night.seconds([V.asleepREM]))
        g["awake_s"] = nonNull(night.seconds([V.awake]))
        let sessions: [JSONObject] = night.sessions.map {
            ["start": HealthAccessJSON.string($0.start), "end": HealthAccessJSON.string($0.end), "source": night.sourceName]
        }
        g["sessions"] = sessions
        // Every recorded interval, so a client can answer "when was the first REM?" (issue #1).
        let stages: [JSONObject] = night.intervals.map {
            ["stage": SleepNights.stageName($0.value), "start": HealthAccessJSON.string($0.start),
             "end": HealthAccessJSON.string($0.end), "source": $0.sourceName]
        }
        g["stages"] = stages
        g["wrist_temperature_c"] = JSONBuilder.value(await latest("AppleSleepingWristTemperature"))
        // Heart rate, HRV, respiratory rate and SpO2 inside the sleep sessions. The hours between a night and a nap are left
        // out: the day's own heart rate would drown the sleeping one (issue #5).
        let windows = night.windows
        let hr = await asleep("HeartRate", windows, [.discreteMin, .discreteAverage])
        g["hr_avg"] = JSONBuilder.value(hr.avg)
        g["hr_min"] = JSONBuilder.value(hr.min)
        g["hrv_sdnn_ms"] = JSONBuilder.value(await asleep("HeartRateVariabilitySDNN", windows, .discreteAverage).avg)
        g["respiratory_rate_sleep"] = JSONBuilder.value(await asleep("RespiratoryRate", windows, .discreteAverage).avg)
        g["spo2_sleep"] = JSONBuilder.value(await asleep("OxygenSaturation", windows, .discreteAverage).avg)
        return g
    }

    private func asleep(_ name: String, _ windows: [DateInterval], _ options: HKStatisticsOptions) async -> (min: Double?, avg: Double?) {
        guard let (type, export) = quantity(name),
              let stats = try? await health.statistics(type, during: windows, options: options) else { return (nil, nil) }
        return (stats.minimumQuantity().map(export.value), stats.averageQuantity().map(export.value))
    }

    /// `[{hour, start, min, avg, max}]`: the local hour of the day's time zone and its start in UTC, which tells the two
    /// 2 o'clock hours apart when the clocks go back.
    private func hourlyHeartRate() async -> [JSONObject] {
        guard let (type, export) = quantity("HeartRate"),
              let hours = try? await health.hourlyStatistics(type, from: start, to: end, options: [.discreteMin, .discreteAverage, .discreteMax]) else { return [] }
        return hours.compactMap { hour in
            guard let avg = hour.averageQuantity() else { return nil }
            return ["hour": calendar.component(.hour, from: hour.startDate),
                    "start": HealthAccessJSON.string(hour.startDate),
                    "min": JSONBuilder.value(hour.minimumQuantity().map(export.value)),
                    "avg": JSONBuilder.value(export.value(avg)),
                    "max": JSONBuilder.value(hour.maximumQuantity().map(export.value))]
        }
    }

    func body() async -> JSONObject? {
        var g: JSONObject = [:]
        g["mass_kg"] = JSONBuilder.value(await latest("BodyMass"))
        g["fat_pct"] = JSONBuilder.value(await latest("BodyFatPercentage"))
        g["lean_kg"] = JSONBuilder.value(await latest("LeanBodyMass"))
        g["bmi"] = JSONBuilder.value(await latest("BodyMassIndex"))
        g["waist_cm"] = JSONBuilder.value(await latest("WaistCircumference"))
        g["height_cm"] = JSONBuilder.value(await latest("Height"))
        g["temperature_c"] = JSONBuilder.value(await latest("BodyTemperature"))
        g["basal_body_temperature_c"] = JSONBuilder.value(await latest("BasalBodyTemperature"))
        g["electrodermal_activity_s"] = JSONBuilder.value(await latest("ElectrodermalActivity"))
        return g
    }

    func blood() async -> JSONObject? {
        var g: JSONObject = [:]
        var pressure: [JSONObject] = []
        if let bp = HealthTypes.correlation.first(where: { $0.name == "BloodPressure" }), let type = HealthService.correlationType(bp),
           let sys = spec(forName: "BloodPressureSystolic"), has(sys),
           let correlations = try? await health.correlations(type, from: start, to: end) {
            let mmHg = HKUnit.millimeterOfMercury()
            for c in correlations {
                guard let s = (c.objects(for: HKQuantityType(.bloodPressureSystolic)).first as? HKQuantitySample)?.quantity.doubleValue(for: mmHg),
                      let d = (c.objects(for: HKQuantityType(.bloodPressureDiastolic)).first as? HKQuantitySample)?.quantity.doubleValue(for: mmHg) else { continue }
                pressure.append(["sys": Int(s.rounded()), "dia": Int(d.rounded()), "at": HealthAccessJSON.string(c.startDate)])
            }
        }
        g["pressure"] = pressure.isEmpty ? JSONBuilder.null : pressure
        let glucose = await samples("BloodGlucose")
        let mgdl = HKUnit.gramUnit(with: .milli).unitDivided(by: .literUnit(with: .deci))
        g["glucose"] = glucose.isEmpty ? JSONBuilder.null : glucose.map { s -> JSONObject in
            let value = s.quantity.doubleValue(for: mgdl)
            var entry: JSONObject = ["mmol_l": JSONBuilder.round(value / 18.016, 1), "mg_dl": JSONBuilder.round(value, 0), "at": HealthAccessJSON.string(s.startDate)]
            if let meal = (s.metadata?[HKMetadataKeyBloodGlucoseMealTime] as? NSNumber)?.intValue {
                entry["meal_time"] = meal == 1 ? "preprandial" : (meal == 2 ? "postprandial" : "value_\(meal)")
            } else {
                entry["meal_time"] = JSONBuilder.null
            }
            return entry
        }
        g["alcohol_pct"] = JSONBuilder.value(await latest("BloodAlcoholContent"))
        g["alcoholic_beverages"] = JSONBuilder.value(await sum("NumberOfAlcoholicBeverages"))
        let insulin = await samples("InsulinDelivery")
        g["insulin"] = insulin.isEmpty ? JSONBuilder.null : insulin.map { s -> JSONObject in
            let reason = (s.metadata?[HKMetadataKeyInsulinDeliveryReason] as? NSNumber)?.intValue
            return ["units": JSONBuilder.round(s.quantity.doubleValue(for: .internationalUnit()), 2),
                    "reason": reason.map { $0 == 1 ? "basal" : ($0 == 2 ? "bolus" : "value_\($0)") } ?? JSONBuilder.null,
                    "at": HealthAccessJSON.string(s.startDate)]
        }
        return g
    }

    private func spec(forName name: String) -> HealthTypeSpec? { spec(name) }

    func mobility() async -> JSONObject? {
        var g: JSONObject = [:]
        g["walking_speed_mps"] = JSONBuilder.value(await average("WalkingSpeed"))
        g["step_length_cm"] = JSONBuilder.value(await average("WalkingStepLength"))
        g["asymmetry_pct"] = JSONBuilder.value(await average("WalkingAsymmetryPercentage"))
        g["double_support_pct"] = JSONBuilder.value(await average("WalkingDoubleSupportPercentage"))
        g["stair_ascent_mps"] = JSONBuilder.value(await average("StairAscentSpeed"))
        g["stair_descent_mps"] = JSONBuilder.value(await average("StairDescentSpeed"))
        g["steadiness_pct"] = JSONBuilder.value(await latest("AppleWalkingSteadiness"))
        g["steadiness_events"] = await categoryEntries("AppleWalkingSteadinessEvent") ?? JSONBuilder.null
        g["six_minute_walk_m"] = JSONBuilder.value(await latest("SixMinuteWalkTestDistance"))
        g["falls"] = JSONBuilder.value(await sum("NumberOfTimesFallen"))
        g["running_stride_length_cm"] = JSONBuilder.value(await average("RunningStrideLength"))
        g["running_ground_contact_time_ms"] = JSONBuilder.value(await average("RunningGroundContactTime"))
        g["running_vertical_oscillation_cm"] = JSONBuilder.value(await average("RunningVerticalOscillation"))
        g["cycling_ftp_w"] = JSONBuilder.value(await latest("CyclingFunctionalThresholdPower"))
        return g
    }

    func hearing() async -> JSONObject? {
        var g: JSONObject = [:]
        g["environmental_exposure_db"] = JSONBuilder.value(await average("EnvironmentalAudioExposure"))
        g["headphone_exposure_db"] = JSONBuilder.value(await average("HeadphoneAudioExposure"))
        g["environmental_sound_reduction_db"] = JSONBuilder.value(await average("EnvironmentalSoundReduction"))
        var events: JSONObject = [:]
        let environmental = await categorySamples("EnvironmentalAudioExposureEvent")
        if !environmental.isEmpty { events["environmental"] = ["count": environmental.count, "times": times(of: environmental)] as JSONObject }
        let headphone = await categorySamples("HeadphoneAudioExposureEvent")
        if !headphone.isEmpty { events["headphone"] = ["count": headphone.count, "times": times(of: headphone)] as JSONObject }
        g["events"] = events.isEmpty ? JSONBuilder.null : events
        return g
    }

    /// Every `Dietary*` quantity with a sample that day, summed, keyed by identifier and unit.
    func nutrition() async -> JSONObject? {
        var g: JSONObject = [:]
        for spec in HealthTypes.quantity where spec.name.hasPrefix("Dietary") && has(spec) {
            guard let value = await sum(spec.name) else { continue }
            let suffix: String
            switch spec.unit {
            case "kcal": suffix = "_kcal"
            case "mL": suffix = "_ml"
            default: suffix = "_g"
            }
            g[spec.key + suffix] = value
        }
        return g.isEmpty ? nil : g
    }

    func mind() async -> JSONObject? {
        var g: JSONObject = [:]
        let mindful = await categorySamples("MindfulSession")
        g["mindful_minutes"] = mindful.isEmpty ? JSONBuilder.null : JSONBuilder.round(mindful.reduce(0) { $0 + $1.endDate.timeIntervalSince($1.startDate) } / 60, 1)
        var states: [JSONObject] = []
        var assessments: [JSONObject] = []
        if #available(iOS 18.0, *) {
            if typesWithData == nil || typesWithData?.contains("HKStateOfMind") == true,
               let moods = try? await health.statesOfMind(from: start, to: end) {
                states = moods.map { mood in
                    ["at": HealthAccessJSON.string(mood.startDate),
                     "kind": mood.kind == .dailyMood ? "daily_mood" : "momentary_emotion",
                     "valence": JSONBuilder.round(mood.valence, 2),
                     "valence_class": HealthWords.word(mood.valenceClassification.rawValue, HealthWords.valence),
                     "labels": mood.labels.map { HealthWords.word($0.rawValue, HealthWords.moodLabel) },
                     "associations": mood.associations.map { HealthWords.word($0.rawValue, HealthWords.moodAssociation) }]
                }
            }
            if typesWithData == nil || typesWithData?.contains("HKScoredAssessmentGAD7") == true,
               let gad7 = try? await health.gad7(from: start, to: end) {
                assessments += gad7.map { ["kind": "gad7", "score": $0.score, "risk": HealthWords.word($0.risk.rawValue, HealthWords.gad7Risk), "at": HealthAccessJSON.string($0.startDate)] }
            }
            if typesWithData == nil || typesWithData?.contains("HKScoredAssessmentPHQ9") == true,
               let phq9 = try? await health.phq9(from: start, to: end) {
                assessments += phq9.map { ["kind": "phq9", "score": $0.score, "risk": HealthWords.word($0.risk.rawValue, HealthWords.phq9Risk), "at": HealthAccessJSON.string($0.startDate)] }
            }
        }
        g["state_of_mind"] = states.isEmpty ? JSONBuilder.null : states
        g["assessments"] = assessments.isEmpty ? JSONBuilder.null : assessments
        return g
    }

    /// The symptom category types (severity, presence, appetite) logged that day.
    func symptoms() async -> [JSONObject]? {
        var out: [JSONObject] = []
        let symptomValueTypes: Set<String> = ["HKCategoryValueSeverity", "HKCategoryValuePresence", "HKCategoryValueAppetiteChanges"]
        for spec in HealthTypes.category where symptomValueTypes.contains(spec.valueType) && has(spec) {
            for s in await categorySamples(spec.name) {
                out.append(["type": spec.key, "severity": CategoryValues.word(s.value, valueType: spec.valueType),
                            "at": HealthAccessJSON.string(s.startDate), "end": HealthAccessJSON.string(s.endDate)])
            }
        }
        return out.isEmpty ? nil : out
    }

    func cycle() async -> JSONObject? {
        var g: JSONObject = [:]
        g["menstrual_flow"] = await categoryEntries("MenstrualFlow") { s in
            ["cycle_start": (s.metadata?[HKMetadataKeyMenstrualCycleStart] as? NSNumber)?.boolValue ?? false]
        } ?? JSONBuilder.null
        for name in ["IntermenstrualBleeding", "InfrequentMenstrualCycles", "IrregularMenstrualCycles", "ProlongedMenstrualPeriods",
                     "PersistentIntermenstrualBleeding", "BleedingDuringPregnancy", "BleedingAfterPregnancy", "BleedingAfterMenopause",
                     "CervicalMucusQuality", "OvulationTestResult", "PregnancyTestResult", "ProgesteroneTestResult", "Contraceptive",
                     "Pregnancy", "Lactation", "MenopausalState"] {
            if let found = spec(name), let entries = await categoryEntries(name) { g[found.key] = entries }
        }
        g["sexual_activity"] = await categoryEntries("SexualActivity") { s in
            ["protection_used": (s.metadata?[HKMetadataKeySexualActivityProtectionUsed] as? NSNumber).map { $0.boolValue } ?? JSONBuilder.null]
        } ?? JSONBuilder.null
        return g
    }

    func medications() async -> [JSONObject]? {
        guard #available(iOS 26.0, *), typesWithData?.contains(HealthService.medicationDoseName) == true,
              let events = try? await health.medicationDoseEvents(from: start, to: end), !events.isEmpty else { return nil }
        let known = (try? await health.medications()) ?? []
        return events.map { event in
            let match = known.first { $0.medication.identifier == event.medicationConceptIdentifier }
            return MedicationDose(
                name: match?.medication.displayText, nickname: match?.nickname, form: match?.medication.generalForm.rawValue,
                codes: match?.medication.relatedCodings.map { MedicationDose.Code(system: $0.system, code: $0.code) } ?? [],
                at: event.startDate, scheduledFor: event.scheduledDate, status: event.logStatus.rawValue,
                schedule: event.scheduleType.rawValue, dose: event.doseQuantity, scheduledDose: event.scheduledDoseQuantity,
                unit: event.unit.unitString).json
        }
    }

    func hygiene() async -> JSONObject? {
        var g: JSONObject = [:]
        let hands = await categorySamples("HandwashingEvent")
        g["handwashing"] = hands.isEmpty ? JSONBuilder.null : ["count": hands.count, "seconds": Int(hands.reduce(0) { $0 + $1.endDate.timeIntervalSince($1.startDate) }.rounded())] as JSONObject
        let teeth = await categorySamples("ToothbrushingEvent")
        g["toothbrushing"] = teeth.isEmpty ? JSONBuilder.null : ["count": teeth.count, "seconds": Int(teeth.reduce(0) { $0 + $1.endDate.timeIntervalSince($1.startDate) }.rounded())] as JSONObject
        return g
    }

    func uv() async -> JSONObject? {
        let uv = await minMaxAvg("UVExposure")
        guard let max = uv.max else { return nil }
        return ["uv_index_max": max]
    }

    func wheelchair() async -> JSONObject? {
        var g: JSONObject = [:]
        g["push_count"] = JSONBuilder.value(await sum("PushCount"))
        g["distance_m"] = JSONBuilder.value(await sum("DistanceWheelchair"))
        return g
    }

    func audiograms() async -> [JSONObject]? {
        guard typesWithData == nil || typesWithData?.contains("HKAudiogram") == true,
              let samples = try? await health.audiograms(from: start, to: end), !samples.isEmpty else { return nil }
        return samples.map { sample in
            var entry: JSONObject = ["at": HealthAccessJSON.string(sample.startDate), "points": sample.sensitivityPoints.count]
            if #available(iOS 18.1, *) {
                entry["tests"] = sample.sensitivityPoints.flatMap { point in
                    point.tests.map { test -> JSONObject in
                        ["frequency_hz": JSONBuilder.round(point.frequency.doubleValue(for: .hertz()), 0),
                         "sensitivity_db": JSONBuilder.round(test.sensitivity.doubleValue(for: .decibelHearingLevel()), 1),
                         "side": HealthWords.word(test.side.rawValue, ["left", "right"], first: 0), "conduction": HealthWords.word(test.type.rawValue, ["air"], first: 0), "masked": test.masked]
                    }
                }
            }
            return entry
        }
    }

    func vision() async -> [JSONObject]? {
        guard typesWithData?.contains("HKVisionPrescription") == true,
              let samples = try? await health.visionPrescriptions(from: start, to: end), !samples.isEmpty else { return nil }
        return samples.map { sample in
            ["at": HealthAccessJSON.string(sample.startDate),
             "type": sample.prescriptionType == .glasses ? "glasses" : "contacts",
             "issued": HealthAccessJSON.string(sample.dateIssued),
             "expires": JSONBuilder.value(sample.expirationDate)]
        }
    }
}

extension SleepNights.Sample {
    init(_ sample: HKCategorySample) {
        self.init(source: sample.sourceRevision.source.bundleIdentifier, sourceName: sample.sourceRevision.source.name,
                  value: sample.value, start: sample.startDate, end: sample.endDate)
    }
}
