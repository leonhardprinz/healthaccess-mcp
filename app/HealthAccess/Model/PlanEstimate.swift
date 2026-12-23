import Foundation

/// What the app says about a plan before it reaches the Watch: "900 m · 5 parts · about 35 min" and the parts as text.
extension PlanDoc {
    /// One executed part per entry: the warm-up, every repeat of every block step, the cool-down.
    struct Part: Identifiable, Hashable {
        let id: String
        let section: String   // "Warm-up", "Block 2 × 3", "Cool-down"
        let label: String     // the wrist label, or the kind when the AI gave none
        let goal: String      // "200 m" | "0:45" | "until you tap"
        let zone: Int?
        /// The step's alert other than a heart-rate zone: "4:50–5:10 per km", "30.0–33.0 km/h" on a bike, "130–145 bpm",
        /// "200–240 W, average", "power zone 3", "170–180 per min".
        var pace: String? = nil

        /// "FR easy, long strokes · 200 m · zone 1"
        var line: String {
            var text = "\(label) · \(goal)"
            if let zone { text += " · zone \(zone)" }
            if let pace { text += " · \(pace)" }
            return text
        }
    }

    /// Planned metres over all distance goals (time goals excluded), repeats included.
    var plannedDistance: Double? {
        if let pacer { return pacer.distanceM }
        if let singleGoal { return singleGoal.type == "distance_m" ? singleGoal.value : nil }
        var total = 0.0
        func add(_ s: PlanStep?, times: Int = 1) {
            guard let s, s.goal.type == "distance_m" else { return }
            total += s.goal.value * Double(times)
        }
        add(warmup)
        for b in blocks { for s in b.steps { add(s, times: b.repeatCount) } }
        add(cooldown)
        return total > 0 ? total : nil
    }

    /// Seconds per metre used for distance goals, a relaxed pace per sport: 2:30 per 100 m swimming, 2:00 per 500 m
    /// rowing, 6:00 per km running, 11:00 per km walking, 13:00 per km hiking, 22 km/h cycling.
    private var secondsPerMetre: Double { Sports.spec(sport)?.secondsPerMetre ?? 1.5 }

    /// Time estimate: distance goals at the sport's pace, time goals as they are, an open step (a set) as 45 s, rests
    /// included. A pacer plan takes its own time.
    var estimatedSeconds: Int {
        if let pacer { return safeInt(pacer.timeS) ?? 0 }
        if let singleGoal {
            switch singleGoal.type {
            case "time_s": return safeInt(singleGoal.value) ?? 0
            case "distance_m": return safeInt(singleGoal.value * secondsPerMetre) ?? 0
            default: return 0
            }
        }
        if multisport != nil { return 0 }
        func seconds(_ s: PlanStep?) -> Double {
            guard let s else { return 0 }
            switch s.goal.type {
            case "distance_m": return s.goal.timeS ?? s.goal.value * secondsPerMetre
            case "open": return 45
            default: return s.goal.value
            }
        }
        var total = seconds(warmup) + seconds(cooldown)
        for b in blocks { total += b.steps.map(seconds).reduce(0, +) * Double(b.repeatCount) }
        return safeInt(total) ?? 0
    }

    /// "900 m · 5 parts · about 35 min"
    var summaryLine: String {
        if let pacer {
            return "\(Format.distance(pacer.distanceM)) in \(Format.duration(safeInt(pacer.timeS) ?? 0)) · \(pacerPace(pacer))"
        }
        if let multisport { return multisport.legs.map { Sports.spec($0)?.title ?? $0 }.joined(separator: " → ") }
        if let singleGoal { return singleGoalText(singleGoal) }
        var parts: [String] = []
        if let d = plannedDistance { parts.append(Format.distance(d)) }
        parts.append("\(totalSteps) part\(totalSteps == 1 ? "" : "s")")
        parts.append(Format.aboutMinutes(estimatedSeconds))
        return parts.joined(separator: " · ")
    }

    /// "pool swim", "indoor row": the trailing word on the card.
    var sportWords: String { sport == "multisport" ? "multisport" : (Sports.spec(sport)?.title ?? ActivityMapping.title(sport)).lowercased() }

    /// "300 kcal", "5 km", "45 min", "until you stop".
    private func singleGoalText(_ goal: PlanSingleGoal) -> String {
        switch goal.type {
        case "energy_kcal": return "\(Int(goal.value.rounded())) kcal"
        case "distance_m": return Format.distance(goal.value)
        case "open": return "until you stop"
        default: return Format.duration(safeInt(goal.value) ?? 0)
        }
    }

    /// "5:00 per km" for a run, "30 km/h" for a ride.
    private func pacerPace(_ pacer: PlanPacer) -> String {
        guard pacer.distanceM > 0, pacer.timeS > 0 else { return "" }
        if sport == "cycle" { return String(format: "%.1f km/h", pacer.distanceM / pacer.timeS * 3.6) }
        return "\(Format.duration(safeInt(pacer.timeS / pacer.distanceM * 1000) ?? 0)) per km"
    }

    var parts: [Part] {
        if let multisport {
            return multisport.legs.enumerated().map { i, leg in
                Part(id: "leg\(i)", section: "Leg \(i + 1)", label: Sports.spec(leg)?.title ?? leg, goal: "open", zone: nil)
            }
        }
        if let singleGoal {
            return [Part(id: "goal", section: "Goal", label: Sports.spec(sport)?.title ?? sport, goal: singleGoalText(singleGoal), zone: nil)]
        }
        if let pacer {
            return [Part(id: "pacer", section: "Pacer", label: "Even pace, \(pacerPace(pacer))",
                         goal: "\(Format.distance(pacer.distanceM)) in \(Format.duration(safeInt(pacer.timeS) ?? 0))", zone: nil)]
        }
        func goalText(_ s: PlanStep) -> String {
            switch s.goal.type {
            case "distance_m":
                if let t = s.goal.timeS { return "\(Format.distance(s.goal.value)) in \(Format.duration(safeInt(t) ?? 0))" }
                return Format.distance(s.goal.value)
            case "open": return "until you tap"
            default: return Format.duration(safeInt(s.goal.value) ?? 0)
            }
        }
        func kindWord(_ s: PlanStep, fallback: String) -> String {
            let kind = s.kind ?? (s.goal.type == "time_s" ? "recovery" : "work")
            switch kind {
            case "recovery": return "Rest"
            case "work": return fallback
            default: return kind.capitalized
            }
        }
        func paceText(_ s: PlanStep) -> String? {
            // Every alert but the heart-rate zone, which has its own column.
            let average = s.hasMetricAlert && s.alertMetric == PaceAlertMetric.average.rawValue ? ", average" : ""
            let ride = sport == "cycle" || sport == "indoor_cycle"
            func n(_ v: Double) -> String { String(Int(v.rounded())) }
            if let p = s.paceRange {
                if ride { return String(format: "%.1f–%.1f km/h", 3600 / p.slow, 3600 / p.fast) + average }
                return "\(Format.duration(safeInt(p.fast) ?? 0))–\(Format.duration(safeInt(p.slow) ?? 0)) per km" + average
            }
            if let p = s.paceTargetSPerKm {
                if ride { return String(format: "%.1f km/h", 3600 / p) + average }
                return "\(Format.duration(safeInt(p) ?? 0)) per km" + average
            }
            if let r = s.hrRange { return "\(n(r.low))–\(n(r.high)) bpm" }
            if let r = s.powerRange { return "\(n(r.low))–\(n(r.high)) W" + average }
            if let w = s.powerTargetW { return "\(n(w)) W" + average }
            if let z = s.powerZone { return "power zone \(z)" }
            if let r = s.cadenceRange { return "\(n(r.low))–\(n(r.high)) per min" }
            if let c = s.cadenceTarget { return "\(n(c)) per min" }
            return nil
        }
        var out: [Part] = []
        if let w = warmup {
            out.append(Part(id: "warmup", section: "Warm-up", label: w.label ?? "Warm-up", goal: goalText(w), zone: w.zone, pace: paceText(w)))
        }
        for (i, block) in blocks.enumerated() {
            let section = block.repeatCount > 1 ? "Block \(i + 1) × \(block.repeatCount)" : "Block \(i + 1)"
            for (j, step) in block.steps.enumerated() {
                out.append(Part(id: "\(i).\(j)", section: section, label: step.label ?? kindWord(step, fallback: "Work"),
                                goal: goalText(step), zone: step.zone, pace: paceText(step)))
            }
        }
        if let c = cooldown {
            out.append(Part(id: "cooldown", section: "Cool-down", label: c.label ?? "Cool-down", goal: goalText(c), zone: c.zone, pace: paceText(c)))
        }
        return out
    }
}
