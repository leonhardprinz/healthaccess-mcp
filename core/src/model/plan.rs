//! `plans/<plan_id>.json` (written by MCP/CLI, consumed by the app) and
//! `plans/<plan_id>.status.json` (written by the app).

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::util::slug;
use crate::{Error, Result};

/// Schema tag of a plan file.
pub const SCHEMA_PLAN: &str = "healthaccess.plan.v1";
/// Pre-rename tag of a plan file, accepted forever as an alias of [`SCHEMA_PLAN`].
pub const SCHEMA_PLAN_LEGACY: &str = "tide.plan.v1";
// The sports a plan can have, what the Watch takes for each and the activity names live in
// `docs/sports.json`, read by `crate::sports`.
use crate::sports::{self, SportSpec, MULTISPORT};
/// Fastest and slowest pace an alert may name, in seconds per km (120 km/h and 2 km/h).
pub const PACE_LIMITS_S_PER_KM: (f64, f64) = (30.0, 1800.0);
/// How the Watch measures pace or power for an alert (WorkoutKit's `WorkoutAlertMetric`):
/// `current` is the live value, `average` the step's average so far.
pub const ALERT_METRICS: [&str; 2] = ["current", "average"];
/// Lowest and highest heart rate an alert may name, beats per minute.
pub const HR_LIMITS_BPM: (f64, f64) = (30.0, 250.0);
/// Lowest and highest power an alert may name, watts.
pub const POWER_LIMITS_W: (f64, f64) = (1.0, 3000.0);
/// Lowest and highest cadence an alert may name, per minute.
pub const CADENCE_LIMITS_PER_MIN: (f64, f64) = (1.0, 300.0);
/// Highest power zone a plan may name (the Watch has 6 by default; the athlete can change it).
pub const MAX_POWER_ZONE: u8 = 10;
/// Highest calorie goal of a one-goal plan, kilocalories.
pub const MAX_GOAL_KCAL: f64 = 10_000.0;
/// Most legs of a multisport plan.
pub const MAX_LEGS: usize = 10;
/// Goal types of a one-goal plan.
pub const SINGLE_GOAL_TYPES: [&str; 4] = ["time_s", "distance_m", "energy_kcal", "open"];
/// Maximum label length shown on the Watch.
pub const MAX_LABEL_CHARS: usize = 40;
/// Maximum plan name length (same Watch constraint).
pub const MAX_NAME_CHARS: usize = 40;

/// A structured workout plan. Fields the writer fills (`schema`, `id`,
/// `created_at`, `created_by`) are optional on input.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Plan {
    #[serde(default)]
    pub schema: String,
    #[serde(default)]
    pub id: String,
    pub name: String,
    /// A sport of `docs/sports.json` (`run`, `pool_swim`, `yoga`, `cross_country_ski` …), or
    /// `multisport` with [`Plan::multisport`].
    pub sport: String,
    #[serde(default)]
    pub pool_length_m: Option<f64>,
    #[serde(default)]
    pub warmup: Option<PlanStep>,
    /// The steps. Empty for a pacer plan.
    #[serde(default)]
    pub blocks: Vec<PlanBlock>,
    #[serde(default)]
    pub cooldown: Option<PlanStep>,
    #[serde(default)]
    pub notes: Option<String>,
    #[serde(default)]
    pub created_by: Option<String>,
    #[serde(default)]
    pub created_at: Option<DateTime<Utc>>,
    #[serde(default)]
    pub scheduled_for: Option<DateTime<Utc>>,
    /// A race-pace target instead of steps: the Watch paces the whole distance against one
    /// time (WorkoutKit's pacer workout). Run and cycle only; a pacer plan has no blocks.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pacer: Option<Pacer>,
    /// One goal for the whole workout instead of steps: a time, a distance, calories or open
    /// (WorkoutKit's single-goal workout, the only kind that takes a calorie goal).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub single_goal: Option<SingleGoal>,
    /// Swims, rides and runs one after the other, for a triathlon, a duathlon or a brick
    /// (WorkoutKit's swim-bike-run workout). `sport` is `multisport`; no steps.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub multisport: Option<Multisport>,
}

/// The one goal of a single-goal plan.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SingleGoal {
    /// `time_s`, `distance_m`, `energy_kcal` or `open`.
    #[serde(rename = "type")]
    pub kind: String,
    /// Seconds, metres or kilocalories; none for `open`.
    #[serde(default)]
    pub value: f64,
}

/// The legs of a multisport plan, in order.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Multisport {
    /// `pool_swim`, `open_water_swim`, `cycle`, `indoor_cycle`, `run` or `indoor_run`.
    pub legs: Vec<String>,
}

/// One distance in one time, paced evenly by the Watch.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Pacer {
    pub distance_m: f64,
    pub time_s: f64,
}

/// A repeated group of steps.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlanBlock {
    #[serde(default = "one")]
    pub repeat: u32,
    pub steps: Vec<PlanStep>,
}

fn one() -> u32 {
    1
}

/// One step of a plan.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlanStep {
    /// `work | recovery` (ignored for warm-up / cool-down; defaults to work).
    #[serde(default)]
    pub kind: Option<String>,
    pub goal: Goal,
    /// Watch HR zone 1–5 to alert on. A step has one alert: this or one of the fields below.
    #[serde(default)]
    pub zone: Option<u8>,
    /// Heart-rate range to alert on, beats per minute, low first: `[130, 145]`. Every sport.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hr_bpm: Option<Vec<f64>>,
    /// Pace range to alert on, seconds per km, fast end first: `[290, 310]` is 4:50 to
    /// 5:10 per km. Run and cycle only.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pace_s_per_km: Option<Vec<f64>>,
    /// One pace to alert around, seconds per km (WorkoutKit's speed threshold alert). Run and
    /// cycle only.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pace_target_s_per_km: Option<f64>,
    /// Power range to alert on, watts, low first: `[200, 240]`. Outdoor run and both rides.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub power_w: Option<Vec<f64>>,
    /// One power to alert around, watts (WorkoutKit's power threshold alert). Outdoor run
    /// and both rides.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub power_target_w: Option<f64>,
    /// The Watch's cycling power zone to alert on, 1 to the athlete's number of zones (6
    /// unless changed). Rides only.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub power_zone: Option<u8>,
    /// Cadence range to alert on, per minute, low first: steps on a run (`[170, 180]`),
    /// pedal turns on a ride (`[85, 95]`). Outdoor run and both rides.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cadence: Option<Vec<f64>>,
    /// One cadence to alert around, per minute (WorkoutKit's cadence threshold alert).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cadence_target: Option<f64>,
    /// Which value a pace or power alert watches: `current` (the live value) or `average`
    /// (the step's average so far, steadier with GPS). Left out on a pace alert, the app's
    /// setting decides (Import tab → Sync to Watch → Pace alerts, current unless changed);
    /// on a power alert, current. `pace_metric` is read as the same field.
    #[serde(
        default,
        alias = "pace_metric",
        skip_serializing_if = "Option::is_none"
    )]
    pub alert_metric: Option<String>,
    #[serde(default)]
    pub label: Option<String>,
}

/// Step goal.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Goal {
    /// `time_s | distance_m | open`. An open step ends when the athlete taps on the Watch
    /// (a strength set, a rest until ready); it has no value.
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default)]
    pub value: f64,
    /// With a `distance_m` goal on a swim: the time the distance has, for sets like 100 m
    /// on 2:00 (WorkoutKit's pool swim distance-with-time goal, iOS 18).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub time_s: Option<f64>,
}

impl Goal {
    /// A time goal.
    pub fn time(seconds: f64) -> Self {
        Goal {
            kind: "time_s".into(),
            value: seconds,
            time_s: None,
        }
    }

    /// A distance goal.
    pub fn distance(metres: f64) -> Self {
        Goal {
            kind: "distance_m".into(),
            value: metres,
            time_s: None,
        }
    }

    /// An open goal: the step lasts until the athlete taps.
    pub fn open() -> Self {
        Goal {
            kind: "open".into(),
            value: 0.0,
            time_s: None,
        }
    }

    /// `true` for a time goal.
    pub fn is_time(&self) -> bool {
        self.kind == "time_s"
    }

    /// `true` for an open goal.
    pub fn is_open(&self) -> bool {
        self.kind == "open"
    }
}

impl PlanStep {
    /// The pace alert as (fast, slow) seconds per km, whichever order the plan gave them.
    pub fn pace_range(&self) -> Option<(f64, f64)> {
        match self.pace_s_per_km.as_deref() {
            Some([a, b]) => Some((a.min(*b), a.max(*b))),
            _ => None,
        }
    }

    /// Any two-value range as (low, high), whichever order the plan gave them.
    fn ordered(v: Option<&[f64]>) -> Option<(f64, f64)> {
        match v {
            Some([a, b]) => Some((a.min(*b), a.max(*b))),
            _ => None,
        }
    }

    /// The heart-rate alert as (low, high) beats per minute.
    pub fn hr_range(&self) -> Option<(f64, f64)> {
        Self::ordered(self.hr_bpm.as_deref())
    }

    /// The power alert as (low, high) watts.
    pub fn power_range(&self) -> Option<(f64, f64)> {
        Self::ordered(self.power_w.as_deref())
    }

    /// The cadence alert as (low, high) per minute.
    pub fn cadence_range(&self) -> Option<(f64, f64)> {
        Self::ordered(self.cadence.as_deref())
    }

    /// The alert fields this step sets. The Watch takes one per step.
    pub fn alert_fields(&self) -> Vec<&'static str> {
        [
            ("zone", self.zone.is_some()),
            ("hr_bpm", self.hr_bpm.is_some()),
            ("pace_s_per_km", self.pace_s_per_km.is_some()),
            ("pace_target_s_per_km", self.pace_target_s_per_km.is_some()),
            ("power_w", self.power_w.is_some()),
            ("power_target_w", self.power_target_w.is_some()),
            ("power_zone", self.power_zone.is_some()),
            ("cadence", self.cadence.is_some()),
            ("cadence_target", self.cadence_target.is_some()),
        ]
        .into_iter()
        .filter_map(|(name, set)| set.then_some(name))
        .collect()
    }

    /// `true` when the step's alert can watch the current or the average value: pace and power.
    pub fn has_metric_alert(&self) -> bool {
        self.pace_s_per_km.is_some()
            || self.pace_target_s_per_km.is_some()
            || self.power_w.is_some()
            || self.power_target_w.is_some()
    }

    /// `true` when the step's alert watches the average (`alert_metric: "average"`).
    pub fn alert_is_average(&self) -> bool {
        self.alert_metric.as_deref() == Some("average")
    }

    /// `true` when the step uses something the app reads from version 1.1.4 on: a heart-rate
    /// range, a pace target, power, cadence, `alert_metric` or a distance with a time.
    pub fn needs_app_114(&self) -> bool {
        self.alert_metric.is_some()
            || self.goal.time_s.is_some()
            || self
                .alert_fields()
                .iter()
                .any(|f| !matches!(*f, "zone" | "pace_s_per_km"))
    }

    /// `true` when the step is a recovery step.
    pub fn is_recovery(&self) -> bool {
        self.kind.as_deref() == Some("recovery")
    }

    /// Compact one-line rendering, e.g. `4×50 m` style pieces are rendered per step.
    pub fn describe(&self) -> String {
        use crate::util::{fmt_duration, fmt_pace, round_to};
        let goal = if self.goal.is_open() {
            "open".to_string()
        } else if self.goal.is_time() {
            fmt_duration(self.goal.value)
        } else if let Some(t) = self.goal.time_s {
            format!("{} m in {}", round_to(self.goal.value, 1), fmt_duration(t))
        } else {
            format!("{} m", round_to(self.goal.value, 1))
        };
        let mut s = goal;
        if let Some(z) = self.zone {
            s.push_str(&format!(" Z{z}"));
        }
        if let Some((lo, hi)) = self.hr_range() {
            s.push_str(&format!(" HR {}-{}", round_to(lo, 0), round_to(hi, 0)));
        }
        if let Some((fast, slow)) = self.pace_range() {
            s.push_str(&format!(" @{}-{}/km", fmt_pace(fast), fmt_pace(slow)));
        }
        if let Some(p) = self.pace_target_s_per_km {
            s.push_str(&format!(" @{}/km", fmt_pace(p)));
        }
        if let Some((lo, hi)) = self.power_range() {
            s.push_str(&format!(" {}-{} W", round_to(lo, 0), round_to(hi, 0)));
        }
        if let Some(w) = self.power_target_w {
            s.push_str(&format!(" {} W", round_to(w, 0)));
        }
        if let Some(z) = self.power_zone {
            s.push_str(&format!(" PZ{z}"));
        }
        if let Some((lo, hi)) = self.cadence_range() {
            s.push_str(&format!(" {}-{}/min", round_to(lo, 0), round_to(hi, 0)));
        }
        if let Some(c) = self.cadence_target {
            s.push_str(&format!(" {}/min", round_to(c, 0)));
        }
        if self.has_metric_alert() && self.alert_is_average() {
            s.push_str(" avg");
        }
        if let Some(l) = &self.label {
            s.push_str(&format!(" \"{l}\""));
        }
        s
    }
}

/// Largest distance goal of one step (1000 km); keeps hostile numbers out of the app.
pub const MAX_GOAL_DISTANCE_M: f64 = 1_000_000.0;
/// Largest time goal of one step (24 hours).
pub const MAX_GOAL_TIME_S: f64 = 86_400.0;

fn check_step(prefix: &str, step: &PlanStep, problems: &mut Vec<String>) {
    if !matches!(step.goal.kind.as_str(), "time_s" | "distance_m" | "open") {
        problems.push(format!(
            "{prefix}: goal.type must be time_s, distance_m or open, got {:?}",
            step.goal.kind
        ));
    }
    if step.goal.is_open() {
        // no value: the athlete ends the step
    } else if !(step.goal.value.is_finite() && step.goal.value > 0.0) {
        problems.push(format!("{prefix}: goal.value must be a positive number"));
    } else if step.goal.kind == "distance_m" && step.goal.value > MAX_GOAL_DISTANCE_M {
        problems.push(format!(
            "{prefix}: a distance goal is at most {MAX_GOAL_DISTANCE_M} m"
        ));
    } else if step.goal.kind == "time_s" && step.goal.value > MAX_GOAL_TIME_S {
        problems.push(format!(
            "{prefix}: a time goal is at most {MAX_GOAL_TIME_S} s (24 hours)"
        ));
    }
    if let Some(t) = step.goal.time_s {
        if step.goal.kind != "distance_m" {
            problems.push(format!(
                "{prefix}: goal.time_s goes with a distance_m goal (100 m on 2:00), not with {:?}",
                step.goal.kind
            ));
        } else if !(t.is_finite() && t > 0.0 && t <= MAX_GOAL_TIME_S) {
            problems.push(format!(
                "{prefix}: goal.time_s must be more than 0 and at most {MAX_GOAL_TIME_S} s"
            ));
        }
    }
    if let Some(z) = step.zone {
        if !(1..=5).contains(&z) {
            problems.push(format!("{prefix}: zone must be 1–5, got {z}"));
        }
    }
    if let Some(hr) = &step.hr_bpm {
        check_range(
            prefix,
            "hr_bpm",
            hr,
            HR_LIMITS_BPM,
            "beats per minute, e.g. [130, 145]",
            problems,
        );
    }
    if let Some(pace) = &step.pace_s_per_km {
        check_range(
            prefix,
            "pace_s_per_km",
            pace,
            PACE_LIMITS_S_PER_KM,
            "seconds per km, fast end first, e.g. [290, 310] for 4:50 to 5:10",
            problems,
        );
    }
    if let Some(p) = step.pace_target_s_per_km {
        check_value(
            prefix,
            "pace_target_s_per_km",
            p,
            PACE_LIMITS_S_PER_KM,
            "seconds per km, e.g. 300 for 5:00",
            problems,
        );
    }
    if let Some(w) = &step.power_w {
        check_range(
            prefix,
            "power_w",
            w,
            POWER_LIMITS_W,
            "watts, e.g. [200, 240]",
            problems,
        );
    }
    if let Some(w) = step.power_target_w {
        check_value(
            prefix,
            "power_target_w",
            w,
            POWER_LIMITS_W,
            "watts, e.g. 220",
            problems,
        );
    }
    if let Some(z) = step.power_zone {
        if !(1..=MAX_POWER_ZONE).contains(&z) {
            problems.push(format!(
                "{prefix}: power_zone must be 1–{MAX_POWER_ZONE} (the Watch has 6 power zones unless the athlete changed it), got {z}"
            ));
        }
    }
    if let Some(c) = &step.cadence {
        check_range(
            prefix,
            "cadence",
            c,
            CADENCE_LIMITS_PER_MIN,
            "per minute, e.g. [170, 180] steps or [85, 95] pedal turns",
            problems,
        );
    }
    if let Some(c) = step.cadence_target {
        check_value(
            prefix,
            "cadence_target",
            c,
            CADENCE_LIMITS_PER_MIN,
            "per minute, e.g. 175",
            problems,
        );
    }
    let alerts = step.alert_fields();
    if alerts.len() > 1 {
        problems.push(format!(
            "{prefix}: a step has one alert on the Watch, this one has {}: keep one",
            alerts.join(" and ")
        ));
    }
    if let Some(metric) = &step.alert_metric {
        if !ALERT_METRICS.contains(&metric.as_str()) {
            problems.push(format!(
                "{prefix}: alert_metric must be current or average, got {metric:?}"
            ));
        } else if !step.has_metric_alert() {
            problems.push(format!(
                "{prefix}: alert_metric (or pace_metric) goes with pace_s_per_km, pace_target_s_per_km, power_w or power_target_w; this step has none of them"
            ));
        }
    }
    if let Some(label) = &step.label {
        let n = label.chars().count();
        if n > MAX_LABEL_CHARS {
            problems.push(format!(
                "{prefix}: label is {n} chars, max {MAX_LABEL_CHARS}"
            ));
        }
    }
    if let Some(kind) = &step.kind {
        if kind != "work" && kind != "recovery" {
            problems.push(format!(
                "{prefix}: kind must be work or recovery, got {kind:?}"
            ));
        }
    }
}

/// The checks that depend on the sport: distance goals, the alerts the Watch takes for it.
fn check_step_for_sport(at: &str, s: &PlanStep, spec: &SportSpec, problems: &mut Vec<String>) {
    let sport = spec.sport.as_str();
    if !spec.distance && s.goal.kind == "distance_m" {
        problems.push(format!(
            "{at}: the Watch measures no distance for {sport} in a custom workout; use time_s or open (sports with distance: {})",
            sports::names_where(|x| x.distance)
        ));
    }
    type Rule = (bool, &'static str, fn(&SportSpec) -> bool);
    let rules: [Rule; 5] = [
        (
            s.pace_s_per_km.is_some() || s.pace_target_s_per_km.is_some(),
            "pace alerts",
            |x| x.pace,
        ),
        (
            s.power_w.is_some() || s.power_target_w.is_some(),
            "power alerts",
            |x| x.power,
        ),
        (s.power_zone.is_some(), "power zone alerts", |x| {
            x.power_zone
        }),
        (
            s.cadence.is_some() || s.cadence_target.is_some(),
            "cadence alerts",
            |x| x.cadence,
        ),
        (s.goal.time_s.is_some(), "a distance with a time", |x| {
            x.send_off
        }),
    ];
    for (set, what, has) in rules {
        if set && !has(spec) {
            problems.push(format!(
                "{at}: the Watch has {what} for {} only, not {sport}; use zone or hr_bpm",
                sports::names_where(has)
            ));
        }
    }
    if spec.pace_average_only {
        if s.pace_target_s_per_km.is_some() {
            problems.push(format!(
                "{at}: the Watch has an average pace range only on {sport}, not a pace target"
            ));
        }
        if s.pace_s_per_km.is_some() && s.alert_metric.as_deref() == Some("current") {
            problems.push(format!(
                "{at}: on {sport} the Watch alerts on the average pace only; leave alert_metric out or set average"
            ));
        }
    }
}

fn check_multisport(sport: &str, m: &Multisport, has_steps: bool, problems: &mut Vec<String>) {
    if sport != MULTISPORT {
        problems.push(format!(
            "a plan with multisport legs has sport multisport, got {sport:?}"
        ));
    }
    if has_steps {
        problems.push(
            "a multisport plan has no warmup, blocks or cooldown: the Watch moves from leg to leg"
                .to_string(),
        );
    }
    let legs = sports::multisport_legs();
    if !(2..=MAX_LEGS).contains(&m.legs.len()) {
        problems.push(format!(
            "multisport.legs needs 2 to {MAX_LEGS} legs, got {}",
            m.legs.len()
        ));
    }
    for leg in &m.legs {
        if !legs.contains(leg) {
            problems.push(format!(
                "multisport.legs: {leg:?} is not a leg the Watch takes ({})",
                legs.join(", ")
            ));
        }
    }
    for pair in m.legs.windows(2) {
        let kind = |l: &str| {
            l.trim_start_matches("indoor_")
                .replace("open_water_", "pool_")
        };
        if kind(&pair[0]) == kind(&pair[1]) {
            problems.push(format!(
                "multisport.legs: {} then {} is one leg; the Watch needs a change of sport",
                pair[0], pair[1]
            ));
        }
    }
}

fn check_range(
    prefix: &str,
    name: &str,
    v: &[f64],
    (lo, hi): (f64, f64),
    example: &str,
    problems: &mut Vec<String>,
) {
    if v.len() != 2 || v.iter().any(|x| !(x.is_finite() && *x >= lo && *x <= hi)) {
        problems.push(format!(
            "{prefix}: {name} must be two numbers from {lo} to {hi}, {example}"
        ));
    } else if v[0] == v[1] {
        problems.push(format!(
            "{prefix}: {name} needs a range of two different numbers, {example}; the Watch taps whenever you leave it"
        ));
    }
}

fn check_value(
    prefix: &str,
    name: &str,
    v: f64,
    (lo, hi): (f64, f64),
    example: &str,
    problems: &mut Vec<String>,
) {
    if !(v.is_finite() && v >= lo && v <= hi) {
        problems.push(format!(
            "{prefix}: {name} must be a number from {lo} to {hi}, {example}"
        ));
    }
}

impl Plan {
    fn check_single_goal(
        &self,
        goal: &SingleGoal,
        spec: Option<&SportSpec>,
        has_steps: bool,
        problems: &mut Vec<String>,
    ) {
        if has_steps {
            problems.push(
                "a single_goal plan has no warmup, blocks or cooldown: the Watch runs one goal"
                    .to_string(),
            );
        }
        if !SINGLE_GOAL_TYPES.contains(&goal.kind.as_str()) {
            problems.push(format!(
                "single_goal.type must be time_s, distance_m, energy_kcal or open, got {:?}",
                goal.kind
            ));
            return;
        }
        if goal.kind == "distance_m" && spec.is_some_and(|s| !s.distance) {
            problems.push(format!(
                "single_goal: the Watch measures no distance for {}; use time_s, energy_kcal or open",
                self.sport
            ));
        }
        let max = match goal.kind.as_str() {
            "time_s" => MAX_GOAL_TIME_S,
            "distance_m" => MAX_GOAL_DISTANCE_M,
            "energy_kcal" => MAX_GOAL_KCAL,
            _ => return,
        };
        if !(goal.value.is_finite() && goal.value > 0.0 && goal.value <= max) {
            problems.push(format!(
                "single_goal.value must be more than 0 and at most {max}"
            ));
        }
    }

    /// Every step with its place in the plan (`warmup`, `blocks[0].steps[1]`, `cooldown`).
    pub fn all_steps(&self) -> Vec<(String, &PlanStep)> {
        let mut steps: Vec<(String, &PlanStep)> = Vec::new();
        if let Some(w) = &self.warmup {
            steps.push(("warmup".to_string(), w));
        }
        for (bi, b) in self.blocks.iter().enumerate() {
            for (si, s) in b.steps.iter().enumerate() {
                steps.push((format!("blocks[{bi}].steps[{si}]"), s));
            }
        }
        if let Some(c) = &self.cooldown {
            steps.push(("cooldown".to_string(), c));
        }
        steps
    }

    /// Validate against the contract. Every problem is reported at once.
    pub fn validate(&self) -> Result<()> {
        let mut problems = Vec::new();
        let name_len = self.name.trim().chars().count();
        if name_len == 0 {
            problems.push("name must not be empty".to_string());
        } else if name_len > MAX_NAME_CHARS {
            problems.push(format!("name is {name_len} chars, max {MAX_NAME_CHARS}"));
        }
        let spec = sports::spec(&self.sport);
        if spec.is_none() && self.sport != MULTISPORT {
            problems.push(format!(
                "sport must be one of the sports in docs/sports.json ({} …) or multisport, got {:?}",
                sports::names_where(|s| s.distance)
                    .split(", ")
                    .take(8)
                    .collect::<Vec<_>>()
                    .join(", "),
                self.sport
            ));
        }
        if let Some(spec) = spec {
            for (at, s) in self.all_steps() {
                check_step_for_sport(&at, s, spec, &mut problems);
            }
        }
        if let Some(p) = self.pool_length_m {
            if !(p.is_finite() && p > 0.0 && p <= 100.0) {
                problems.push("pool_length_m must be a number from 1 to 100".to_string());
            }
        }
        if !self.schema.is_empty()
            && self.schema != SCHEMA_PLAN
            && self.schema != SCHEMA_PLAN_LEGACY
        {
            problems.push(format!(
                "schema must be {SCHEMA_PLAN}, got {:?}",
                self.schema
            ));
        }
        if let Some(w) = &self.warmup {
            check_step("warmup", w, &mut problems);
        }
        if let Some(c) = &self.cooldown {
            check_step("cooldown", c, &mut problems);
        }
        let kinds = [
            self.pacer.is_some(),
            self.single_goal.is_some(),
            self.multisport.is_some(),
        ];
        if kinds.iter().filter(|k| **k).count() > 1 {
            problems.push(
                "a plan is one kind: steps, a pacer, a single_goal or a multisport".to_string(),
            );
        }
        let has_steps = !self.blocks.is_empty() || self.warmup.is_some() || self.cooldown.is_some();
        if let Some(goal) = &self.single_goal {
            self.check_single_goal(goal, spec, has_steps, &mut problems);
        }
        if let Some(m) = &self.multisport {
            check_multisport(&self.sport, m, has_steps, &mut problems);
        } else if self.sport == MULTISPORT {
            problems.push(
                "a multisport plan needs multisport.legs, e.g. [\"open_water_swim\", \"cycle\", \"run\"]"
                    .to_string(),
            );
        }
        if let Some(pacer) = &self.pacer {
            if !spec.is_some_and(|s| s.pacer) {
                problems.push(format!(
                    "pacer works for {} only, got {:?}",
                    sports::names_where(|s| s.pacer),
                    self.sport
                ));
            }
            if !self.blocks.is_empty() || self.warmup.is_some() || self.cooldown.is_some() {
                problems.push(
                    "a pacer plan has no warmup, blocks or cooldown: the Watch paces the whole distance"
                        .to_string(),
                );
            }
            if !(pacer.distance_m.is_finite()
                && pacer.distance_m > 0.0
                && pacer.distance_m <= MAX_GOAL_DISTANCE_M)
            {
                problems.push(format!(
                    "pacer.distance_m must be more than 0 and at most {MAX_GOAL_DISTANCE_M}"
                ));
            }
            if !(pacer.time_s.is_finite() && pacer.time_s > 0.0 && pacer.time_s <= MAX_GOAL_TIME_S)
            {
                problems.push(format!(
                    "pacer.time_s must be more than 0 and at most {MAX_GOAL_TIME_S}"
                ));
            }
        } else if self.blocks.is_empty() && self.single_goal.is_none() && self.multisport.is_none()
        {
            problems.push(
                "blocks must contain at least one block (or a pacer, a single_goal or a multisport)"
                    .to_string(),
            );
        }
        for (bi, block) in self.blocks.iter().enumerate() {
            if !(1..=99).contains(&block.repeat) {
                problems.push(format!(
                    "blocks[{bi}]: repeat must be 1–99, got {}",
                    block.repeat
                ));
            }
            if block.steps.is_empty() {
                problems.push(format!("blocks[{bi}]: steps must not be empty"));
            }
            for (si, step) in block.steps.iter().enumerate() {
                check_step(&format!("blocks[{bi}].steps[{si}]"), step, &mut problems);
            }
        }
        if problems.is_empty() {
            Ok(())
        } else {
            Err(Error::Validation(problems))
        }
    }

    /// Build the contract id: `<RFC3339 UTC seconds>-<slug(name)>`.
    pub fn make_id(name: &str, at: DateTime<Utc>) -> String {
        format!("{}-{}", at.format("%Y-%m-%dT%H:%M:%SZ"), slug(name))
    }

    /// Fill `schema`, `id`, `created_at`, `created_by` when missing. A pre-rename
    /// `schema` tag is upgraded to [`SCHEMA_PLAN`]; the app accepts both.
    pub fn finalize(&mut self, created_by_default: &str, now: DateTime<Utc>) {
        if self.schema.is_empty() || self.schema == SCHEMA_PLAN_LEGACY {
            self.schema = SCHEMA_PLAN.to_string();
        }
        if self.id.trim().is_empty() {
            self.id = Plan::make_id(&self.name, now);
        }
        // "default work": written out, because a reader that sees no kind has to guess (the app took a time goal
        // without one for a rest).
        for block in &mut self.blocks {
            for step in &mut block.steps {
                if step.kind.as_deref().map(str::is_empty).unwrap_or(true) {
                    step.kind = Some("work".to_string());
                }
            }
        }
        if self.created_at.is_none() {
            self.created_at = Some(now);
        }
        if self
            .created_by
            .as_deref()
            .map(str::is_empty)
            .unwrap_or(true)
        {
            self.created_by = Some(created_by_default.to_string());
        }
    }

    /// Total planned distance in metres (distance goals only), including repeats.
    pub fn planned_distance_m(&self) -> f64 {
        if let Some(p) = &self.pacer {
            return p.distance_m;
        }
        if let Some(g) = &self.single_goal {
            return if g.kind == "distance_m" { g.value } else { 0.0 };
        }
        let step_d = |s: &PlanStep| if s.goal.is_time() { 0.0 } else { s.goal.value };
        let mut d = self.warmup.as_ref().map(step_d).unwrap_or(0.0);
        d += self.cooldown.as_ref().map(step_d).unwrap_or(0.0);
        for b in &self.blocks {
            d += f64::from(b.repeat) * b.steps.iter().map(step_d).sum::<f64>();
        }
        d
    }

    /// Total planned time in seconds (time goals, and the time of a distance with a time),
    /// including repeats.
    pub fn planned_time_s(&self) -> f64 {
        if let Some(p) = &self.pacer {
            return p.time_s;
        }
        if let Some(g) = &self.single_goal {
            return if g.kind == "time_s" { g.value } else { 0.0 };
        }
        let step_t = |s: &PlanStep| {
            if s.goal.is_time() {
                s.goal.value
            } else {
                s.goal.time_s.unwrap_or(0.0)
            }
        };
        let mut t = self.warmup.as_ref().map(step_t).unwrap_or(0.0);
        t += self.cooldown.as_ref().map(step_t).unwrap_or(0.0);
        for b in &self.blocks {
            t += f64::from(b.repeat) * b.steps.iter().map(step_t).sum::<f64>();
        }
        t
    }

    /// Look up the plan step for a HealthKit key path `block.rep.step`:
    /// block 0 = warm-up, 1..=n = blocks, n+1 = cool-down.
    pub fn step_for_key(
        &self,
        block: u32,
        step: u32,
    ) -> Option<(&PlanStep, crate::model::StepKind)> {
        use crate::model::StepKind;
        if block == 0 {
            return self.warmup.as_ref().map(|s| (s, StepKind::Warmup));
        }
        let n = self.blocks.len() as u32;
        if block <= n {
            let s = self.blocks[(block - 1) as usize].steps.get(step as usize)?;
            let kind = if s.is_recovery() {
                StepKind::Recovery
            } else {
                StepKind::Work
            };
            return Some((s, kind));
        }
        if block == n + 1 {
            return self.cooldown.as_ref().map(|s| (s, StepKind::Cooldown));
        }
        None
    }
}

/// `plans/<plan_id>.status.json`, written by the app. `method`, `workoutkit_id` and
/// `scheduled_for` are optional additions of the iOS app (v0.2.0).
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlanStatus {
    pub plan_id: String,
    /// `scheduled | failed | cancelled`.
    pub state: String,
    #[serde(default)]
    pub at: Option<DateTime<Utc>>,
    #[serde(default)]
    pub error: Option<String>,
    /// `schedule` (WorkoutScheduler) or `preview` (Apple's "Add to Watch" sheet).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub method: Option<String>,
    /// UUID of the WorkoutKit `WorkoutPlan`; the app matches executed workouts on it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub workoutkit_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scheduled_for: Option<DateTime<Utc>>,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> Plan {
        serde_json::from_value(serde_json::json!({
            "name": "S26", "sport": "pool_swim", "pool_length_m": 50,
            "warmup": {"goal": {"type": "time_s", "value": 120}, "zone": 1},
            "blocks": [{"repeat": 3, "steps": [
                {"kind": "work", "goal": {"type": "distance_m", "value": 50}, "zone": 2, "label": "6-3-6 drill"},
                {"kind": "recovery", "goal": {"type": "time_s", "value": 25}}
            ]}],
            "cooldown": {"goal": {"type": "distance_m", "value": 100}, "zone": 1},
            "notes": "aerobic", "scheduled_for": "2026-10-25T10:00:00Z"
        }))
        .unwrap()
    }

    #[test]
    fn valid_plan_passes_and_finalizes() {
        let mut p = sample();
        p.validate().unwrap();
        let now = "2026-10-24T20:11:03Z".parse().unwrap();
        p.finalize("healthaccess-cli", now);
        assert_eq!(p.id, "2026-10-24T20:11:03Z-s26");
        assert_eq!(p.schema, SCHEMA_PLAN);
        assert_eq!(p.created_by.as_deref(), Some("healthaccess-cli"));
        assert_eq!(p.planned_distance_m(), 250.0);
        assert_eq!(p.planned_time_s(), 195.0);
    }

    #[test]
    fn validator_lists_every_problem() {
        let mut p = sample();
        p.sport = "skiing".into();
        p.blocks[0].steps[0].label = Some("x".repeat(41));
        p.blocks[0].steps[0].zone = Some(7);
        p.blocks[0].steps[1].goal.value = -3.0;
        p.blocks.push(PlanBlock {
            repeat: 0,
            steps: vec![],
        });
        let err = p.validate().unwrap_err();
        match err {
            Error::Validation(problems) => {
                assert_eq!(problems.len(), 6, "{problems:?}");
                assert!(problems.iter().any(|m| m.contains("sport")));
                assert!(problems.iter().any(|m| m.contains("41 chars")));
                assert!(problems.iter().any(|m| m.contains("zone must be 1–5")));
                assert!(problems.iter().any(|m| m.contains("positive number")));
                assert!(problems.iter().any(|m| m.contains("repeat must be")));
                assert!(problems
                    .iter()
                    .any(|m| m.contains("steps must not be empty")));
            }
            other => panic!("unexpected {other:?}"),
        }
    }

    #[test]
    fn step_lookup_by_key_path() {
        let p = sample();
        assert!(matches!(
            p.step_for_key(0, 0),
            Some((_, crate::model::StepKind::Warmup))
        ));
        assert!(matches!(
            p.step_for_key(1, 1),
            Some((_, crate::model::StepKind::Recovery))
        ));
        assert!(matches!(
            p.step_for_key(2, 0),
            Some((_, crate::model::StepKind::Cooldown))
        ));
        assert!(p.step_for_key(3, 0).is_none());
    }

    #[test]
    fn legacy_schema_tag_is_accepted_and_upgraded_on_write() {
        let mut p = sample();
        p.schema = SCHEMA_PLAN_LEGACY.to_string();
        p.validate().unwrap();
        p.finalize("healthaccess-cli", "2026-10-25T08:00:00Z".parse().unwrap());
        assert_eq!(p.schema, SCHEMA_PLAN);
        let mut other = sample();
        other.schema = "somebody.plan.v1".into();
        assert!(other.validate().is_err());
    }
}

#[cfg(test)]
mod sport_tests {
    use super::*;

    fn sports_where(has: fn(&SportSpec) -> bool) -> Vec<&'static str> {
        sports::all()
            .iter()
            .filter(|s| has(s))
            .map(|s| s.sport.as_str())
            .collect()
    }

    fn plan(sport: &str, kind: &str) -> Plan {
        serde_json::from_value(serde_json::json!({
            "name": "T1", "sport": sport,
            "blocks": [{"repeat": 2, "steps": [{"goal": {"type": kind, "value": 60}}]}]
        }))
        .unwrap()
    }

    #[test]
    fn every_listed_sport_validates_with_time_goals() {
        for sport in sports_where(|_| true) {
            assert!(plan(sport, "time_s").validate().is_ok(), "{sport}");
        }
    }

    #[test]
    fn no_distance_sports_reject_distance_goals() {
        for sport in sports_where(|s| !s.distance) {
            let err = plan(sport, "distance_m").validate().unwrap_err();
            assert!(
                err.to_string().contains("measures no distance"),
                "{sport}: {err}"
            );
        }
        assert!(plan("run", "distance_m").validate().is_ok());
    }

    #[test]
    fn strength_sets_are_open_steps_without_a_value() {
        let p: Plan = serde_json::from_value(serde_json::json!({
            "name": "Legs A", "sport": "strength",
            "blocks": [{"repeat": 5, "steps": [
                {"goal": {"type": "open"}, "label": "Squat 5 x 60 kg"},
                {"kind": "recovery", "goal": {"type": "time_s", "value": 120}}
            ]}]
        }))
        .unwrap();
        p.validate().unwrap();
        assert_eq!(p.planned_time_s(), 600.0);
        assert_eq!(p.blocks[0].steps[0].describe(), "open \"Squat 5 x 60 kg\"");
        let bad = plan("strength", "rest_until_ready");
        assert!(bad
            .validate()
            .unwrap_err()
            .to_string()
            .contains("time_s, distance_m or open"));
    }

    fn paced(sport: &str, pace: serde_json::Value, zone: Option<u8>) -> Plan {
        serde_json::from_value(serde_json::json!({
            "name": "6x1k", "sport": sport,
            "blocks": [{"repeat": 6, "steps": [
                {"goal": {"type": "distance_m", "value": 1000}, "pace_s_per_km": pace, "zone": zone, "label": "1k"},
                {"kind": "recovery", "goal": {"type": "time_s", "value": 90}}
            ]}]
        }))
        .unwrap()
    }

    #[test]
    fn pace_alerts_are_a_range_on_run_and_cycle_steps_only() {
        for sport in sports_where(|s| s.pace && !s.pace_average_only) {
            paced(sport, serde_json::json!([290, 310]), None)
                .validate()
                .unwrap();
        }
        let p = paced("run", serde_json::json!([310, 290]), None);
        assert_eq!(p.blocks[0].steps[0].pace_range(), Some((290.0, 310.0)));
        assert_eq!(
            p.blocks[0].steps[0].describe(),
            "1000 m @4:50-5:10/km \"1k\""
        );
        for (sport, pace, zone, says) in [
            (
                "walk",
                serde_json::json!([600, 660]),
                None,
                "pace alerts for run",
            ),
            (
                "pool_swim",
                serde_json::json!([100, 110]),
                None,
                "pace alerts for run",
            ),
            ("run", serde_json::json!([300]), None, "two numbers"),
            ("run", serde_json::json!([5, 310]), None, "two numbers"),
            ("run", serde_json::json!([300, 300]), None, "needs a range"),
            (
                "run",
                serde_json::json!([290, 310]),
                Some(3),
                "one alert on the Watch, this one has zone and pace_s_per_km",
            ),
        ] {
            let err = paced(sport, pace, zone).validate().unwrap_err().to_string();
            assert!(err.contains(says), "{sport}: {err}");
        }
        // written back without the field when a step has none
        let plain = serde_json::to_value(plan("run", "time_s")).unwrap();
        assert!(plain["blocks"][0]["steps"][0]
            .get("pace_s_per_km")
            .is_none());
    }

    fn paced_with_metric(pace: Option<serde_json::Value>, metric: &str) -> Plan {
        let mut step = serde_json::json!({"goal": {"type": "distance_m", "value": 1000}, "pace_metric": metric, "label": "1k"});
        if let Some(p) = pace {
            step["pace_s_per_km"] = p;
        }
        serde_json::from_value(serde_json::json!({
            "name": "6x1k", "sport": "run",
            "blocks": [{"repeat": 6, "steps": [step, {"kind": "recovery", "goal": {"type": "time_s", "value": 90}}]}]
        }))
        .unwrap()
    }

    #[test]
    fn pace_metric_picks_average_or_current_pace_for_the_alert() {
        let avg = paced_with_metric(Some(serde_json::json!([290, 310])), "average");
        avg.validate().unwrap();
        let step = &avg.blocks[0].steps[0];
        assert!(step.alert_is_average());
        assert_eq!(step.describe(), "1000 m @4:50-5:10/km avg \"1k\"");
        // kept when the plan is written back
        let back = serde_json::to_value(&avg).unwrap();
        // written back under its general name; pace_metric is read as the same field
        assert_eq!(back["blocks"][0]["steps"][0]["alert_metric"], "average");
        assert!(back["blocks"][0]["steps"][0].get("pace_metric").is_none());

        let cur = paced_with_metric(Some(serde_json::json!([290, 310])), "current");
        cur.validate().unwrap();
        assert!(!cur.blocks[0].steps[0].alert_is_average());
        assert_eq!(
            cur.blocks[0].steps[0].describe(),
            "1000 m @4:50-5:10/km \"1k\""
        );

        let wrong = paced_with_metric(Some(serde_json::json!([290, 310])), "rolling")
            .validate()
            .unwrap_err()
            .to_string();
        assert!(
            wrong.contains("alert_metric must be current or average"),
            "{wrong}"
        );
        let alone = paced_with_metric(None, "average")
            .validate()
            .unwrap_err()
            .to_string();
        assert!(alone.contains("goes with pace_s_per_km"), "{alone}");

        // a plan without the field stays without it, so older plans and apps see no change
        let plain = paced("run", serde_json::json!([290, 310]), None);
        assert!(!plain.blocks[0].steps[0].alert_is_average());
        assert!(!plain.blocks[0].steps[0].needs_app_114());
        let plain = serde_json::to_value(&plain).unwrap();
        assert!(plain["blocks"][0]["steps"][0].get("pace_metric").is_none());
        assert!(plain["blocks"][0]["steps"][0].get("alert_metric").is_none());
    }

    fn one_step(sport: &str, step: serde_json::Value) -> Plan {
        serde_json::from_value(serde_json::json!({
            "name": "alerts", "sport": sport,
            "blocks": [{"repeat": 2, "steps": [step]}]
        }))
        .unwrap()
    }

    fn problems(sport: &str, step: serde_json::Value) -> String {
        match one_step(sport, step).validate() {
            Ok(()) => String::new(),
            Err(e) => e.to_string(),
        }
    }

    #[test]
    fn every_watch_alert_has_its_sports_and_limits() {
        let ten = serde_json::json!({"type": "time_s", "value": 600});
        // (field, value, sports that take it, describe() piece)
        let cases = [
            (
                "hr_bpm",
                serde_json::json!([145, 130]),
                sports_where(|_| true),
                " HR 130-145",
            ),
            (
                "pace_target_s_per_km",
                serde_json::json!(300),
                sports_where(|s| s.pace && !s.pace_average_only),
                " @5:00/km",
            ),
            (
                "power_w",
                serde_json::json!([240, 200]),
                sports_where(|s| s.power),
                " 200-240 W",
            ),
            (
                "power_target_w",
                serde_json::json!(220),
                sports_where(|s| s.power),
                " 220 W",
            ),
            (
                "power_zone",
                serde_json::json!(3),
                sports_where(|s| s.power_zone),
                " PZ3",
            ),
            (
                "cadence",
                serde_json::json!([180, 170]),
                sports_where(|s| s.cadence),
                " 170-180/min",
            ),
            (
                "cadence_target",
                serde_json::json!(175),
                sports_where(|s| s.cadence),
                " 175/min",
            ),
        ];
        for (field, value, sports, piece) in cases {
            for sport in sports_where(|_| true) {
                let mut step = serde_json::json!({"goal": ten.clone()});
                step[field] = value.clone();
                let err = problems(sport, step.clone());
                if sports.contains(&sport) {
                    assert!(err.is_empty(), "{field} on {sport}: {err}");
                    let p = one_step(sport, step);
                    let st = &p.blocks[0].steps[0];
                    assert_eq!(st.describe(), format!("10:00{piece}"), "{field}");
                    assert_eq!(st.alert_fields(), vec![field]);
                    assert!(st.needs_app_114(), "{field}");
                    // written back as given
                    let back = serde_json::to_value(&p).unwrap();
                    assert_eq!(
                        back["blocks"][0]["steps"][0][field]
                            .to_string()
                            .replace(".0", ""),
                        value.to_string(),
                        "{field}"
                    );
                } else {
                    assert!(err.contains("the Watch has"), "{field} on {sport}: {err}");
                    assert!(err.contains(sport), "{err}");
                }
            }
        }
        // limits and shapes
        for (field, value, says) in [
            (
                "hr_bpm",
                serde_json::json!([20, 140]),
                "hr_bpm must be two numbers from 30 to 250",
            ),
            (
                "hr_bpm",
                serde_json::json!([140, 140]),
                "hr_bpm needs a range",
            ),
            (
                "hr_bpm",
                serde_json::json!([140]),
                "hr_bpm must be two numbers",
            ),
            (
                "pace_target_s_per_km",
                serde_json::json!(10),
                "pace_target_s_per_km must be a number from 30 to 1800",
            ),
            (
                "power_w",
                serde_json::json!([0, 200]),
                "power_w must be two numbers from 1 to 3000",
            ),
            (
                "power_target_w",
                serde_json::json!(5000),
                "power_target_w must be a number from 1 to 3000",
            ),
            (
                "power_zone",
                serde_json::json!(0),
                "power_zone must be 1–10",
            ),
            (
                "power_zone",
                serde_json::json!(11),
                "power_zone must be 1–10",
            ),
            (
                "cadence",
                serde_json::json!([90, 400]),
                "cadence must be two numbers from 1 to 300",
            ),
            (
                "cadence_target",
                serde_json::json!(0),
                "cadence_target must be a number from 1 to 300",
            ),
        ] {
            let mut step = serde_json::json!({"goal": ten.clone()});
            step[field] = value;
            let err = problems("cycle", step);
            assert!(err.contains(says), "{field}: {err}");
        }
        // one alert per step, whichever two
        let err = problems(
            "cycle",
            serde_json::json!({"goal": ten.clone(), "power_w": [200, 240], "cadence": [85, 95]}),
        );
        assert!(
            err.contains("this one has power_w and cadence: keep one"),
            "{err}"
        );
        // a zone or a pace range alone stays readable by older apps
        let zone = one_step("run", serde_json::json!({"goal": ten.clone(), "zone": 2}));
        assert!(!zone.blocks[0].steps[0].needs_app_114());
    }

    #[test]
    fn average_works_for_pace_and_power_alerts_only() {
        let ten = serde_json::json!({"type": "time_s", "value": 600});
        for (field, value) in [
            ("pace_s_per_km", serde_json::json!([290, 310])),
            ("pace_target_s_per_km", serde_json::json!(300)),
            ("power_w", serde_json::json!([200, 240])),
            ("power_target_w", serde_json::json!(220)),
        ] {
            let mut step = serde_json::json!({"goal": ten.clone(), "alert_metric": "average"});
            step[field] = value;
            let p = one_step("cycle", step);
            p.validate().unwrap();
            assert!(p.blocks[0].steps[0].alert_is_average(), "{field}");
            assert!(p.blocks[0].steps[0].describe().ends_with(" avg"), "{field}");
        }
        for (field, value) in [
            ("zone", serde_json::json!(2)),
            ("hr_bpm", serde_json::json!([130, 145])),
            ("power_zone", serde_json::json!(3)),
            ("cadence", serde_json::json!([85, 95])),
            ("cadence_target", serde_json::json!(90)),
        ] {
            let mut step = serde_json::json!({"goal": ten.clone(), "alert_metric": "average"});
            step[field] = value;
            let err = problems("cycle", step);
            assert!(
                err.contains(
                    "goes with pace_s_per_km, pace_target_s_per_km, power_w or power_target_w"
                ),
                "{field}: {err}"
            );
        }
        // Christian's spelling is read as the same field
        let p = one_step(
            "run",
            serde_json::json!({"goal": ten, "pace_s_per_km": [290, 310], "pace_metric": "average"}),
        );
        assert_eq!(
            p.blocks[0].steps[0].alert_metric.as_deref(),
            Some("average")
        );
    }

    #[test]
    fn a_swim_distance_can_carry_its_time() {
        let step = serde_json::json!({"goal": {"type": "distance_m", "value": 100, "time_s": 120}, "zone": 2});
        for sport in sports_where(|s| s.send_off) {
            let p = one_step(sport, step.clone());
            p.validate().unwrap();
            let st = &p.blocks[0].steps[0];
            assert_eq!(st.describe(), "100 m in 2:00 Z2");
            assert!(st.needs_app_114());
            // 2 × 100 m, and 2 × 2:00 of planned time
            assert_eq!(p.planned_distance_m(), 200.0);
            assert_eq!(p.planned_time_s(), 240.0);
            let back = serde_json::to_value(&p).unwrap();
            assert_eq!(back["blocks"][0]["steps"][0]["goal"]["time_s"], 120.0);
        }
        let err = problems("run", step.clone());
        assert!(
            err.contains("a distance with a time for pool_swim, open_water_swim only"),
            "{err}"
        );
        let err = problems(
            "pool_swim",
            serde_json::json!({"goal": {"type": "time_s", "value": 100, "time_s": 120}}),
        );
        assert!(
            err.contains("goal.time_s goes with a distance_m goal"),
            "{err}"
        );
        let err = problems(
            "pool_swim",
            serde_json::json!({"goal": {"type": "distance_m", "value": 100, "time_s": 0}}),
        );
        assert!(err.contains("goal.time_s must be more than 0"), "{err}");
        // a plain distance goal is written back without time_s
        let plain = serde_json::to_value(one_step(
            "pool_swim",
            serde_json::json!({"goal": {"type": "distance_m", "value": 100}}),
        ))
        .unwrap();
        assert!(plain["blocks"][0]["steps"][0]["goal"]
            .get("time_s")
            .is_none());
    }

    fn whole(v: serde_json::Value) -> std::result::Result<Plan, String> {
        let p: Plan = serde_json::from_value(v).unwrap();
        match p.validate() {
            Ok(()) => Ok(p),
            Err(e) => Err(e.to_string()),
        }
    }

    #[test]
    fn every_sport_of_the_watch_and_its_distance() {
        // the row the Watch counts outdoors only, and the new ones
        let dist = |sport: &str| {
            whole(serde_json::json!({"name": "x", "sport": sport,
                "blocks": [{"repeat": 1, "steps": [{"goal": {"type": "distance_m", "value": 2000}}]}]}))
        };
        assert!(dist("indoor_row")
            .unwrap_err()
            .contains("measures no distance for indoor_row"));
        for sport in [
            "row",
            "paddle",
            "cross_country_ski",
            "downhill_ski",
            "snowboard",
            "indoor_walk",
            "wheelchair_walk",
            "golf",
        ] {
            dist(sport).unwrap_or_else(|e| panic!("{sport}: {e}"));
        }
        for sport in [
            "yoga",
            "pilates",
            "tennis",
            "functional_strength",
            "core",
            "jump_rope",
            "other",
        ] {
            assert!(
                dist(sport).unwrap_err().contains("measures no distance"),
                "{sport}"
            );
        }
        let err = whole(serde_json::json!({"name": "x", "sport": "curling_on_mars",
            "blocks": [{"repeat": 1, "steps": [{"goal": {"type": "time_s", "value": 60}}]}]}))
        .unwrap_err();
        assert!(
            err.contains("sport must be one of the sports in docs/sports.json"),
            "{err}"
        );
    }

    #[test]
    fn a_wheelchair_run_alerts_on_the_average_pace_only() {
        let step = |extra: serde_json::Value| {
            let mut st = serde_json::json!({"goal": {"type": "distance_m", "value": 1000}});
            for (k, v) in extra.as_object().unwrap() {
                st[k] = v.clone();
            }
            whole(serde_json::json!({"name": "x", "sport": "wheelchair_run",
                "blocks": [{"repeat": 1, "steps": [st]}]}))
        };
        step(serde_json::json!({"pace_s_per_km": [240, 260]})).unwrap();
        step(serde_json::json!({"pace_s_per_km": [240, 260], "alert_metric": "average"})).unwrap();
        let err = step(serde_json::json!({"pace_s_per_km": [240, 260], "alert_metric": "current"}))
            .unwrap_err();
        assert!(err.contains("average pace only"), "{err}");
        let err = step(serde_json::json!({"pace_target_s_per_km": 250})).unwrap_err();
        assert!(err.contains("not a pace target"), "{err}");
        // and it can be a pacer
        whole(serde_json::json!({"name": "x", "sport": "wheelchair_run",
            "pacer": {"distance_m": 5000, "time_s": 1500}}))
        .unwrap();
    }

    #[test]
    fn a_single_goal_plan_has_one_goal_and_calories_work() {
        let one = |sport: &str, goal: serde_json::Value| {
            whole(serde_json::json!({"name": "x", "sport": sport, "single_goal": goal}))
        };
        let p = one(
            "yoga",
            serde_json::json!({"type": "energy_kcal", "value": 300}),
        )
        .unwrap();
        assert_eq!(p.planned_distance_m(), 0.0);
        let p = one(
            "run",
            serde_json::json!({"type": "distance_m", "value": 5000}),
        )
        .unwrap();
        assert_eq!(p.planned_distance_m(), 5000.0);
        let p = one(
            "cycle",
            serde_json::json!({"type": "time_s", "value": 2700}),
        )
        .unwrap();
        assert_eq!(p.planned_time_s(), 2700.0);
        one("tennis", serde_json::json!({"type": "open"})).unwrap();
        let back = serde_json::to_value(&p).unwrap();
        assert_eq!(back["single_goal"]["type"], "time_s");
        assert!(back.get("multisport").is_none());
        for (sport, goal, says) in [
            (
                "yoga",
                serde_json::json!({"type": "distance_m", "value": 1000}),
                "measures no distance for yoga",
            ),
            (
                "run",
                serde_json::json!({"type": "steps", "value": 1000}),
                "single_goal.type must be",
            ),
            (
                "run",
                serde_json::json!({"type": "energy_kcal", "value": 0}),
                "single_goal.value must be more than 0",
            ),
            (
                "run",
                serde_json::json!({"type": "energy_kcal", "value": 20000}),
                "at most 10000",
            ),
        ] {
            let err = one(sport, goal).unwrap_err();
            assert!(err.contains(says), "{says}: {err}");
        }
        let err = whole(serde_json::json!({"name": "x", "sport": "run",
            "single_goal": {"type": "time_s", "value": 600},
            "blocks": [{"repeat": 1, "steps": [{"goal": {"type": "time_s", "value": 60}}]}]}))
        .unwrap_err();
        assert!(
            err.contains("a single_goal plan has no warmup, blocks or cooldown"),
            "{err}"
        );
        let err = whole(serde_json::json!({"name": "x", "sport": "run",
            "single_goal": {"type": "time_s", "value": 600},
            "pacer": {"distance_m": 5000, "time_s": 1500}}))
        .unwrap_err();
        assert!(err.contains("a plan is one kind"), "{err}");
    }

    #[test]
    fn a_multisport_plan_chains_swims_rides_and_runs() {
        let multi = |sport: &str, legs: serde_json::Value| {
            whole(serde_json::json!({"name": "x", "sport": sport, "multisport": {"legs": legs}}))
        };
        multi(
            "multisport",
            serde_json::json!(["open_water_swim", "cycle", "run"]),
        )
        .unwrap();
        multi("multisport", serde_json::json!(["run", "cycle", "run"])).unwrap();
        multi(
            "multisport",
            serde_json::json!(["indoor_cycle", "indoor_run"]),
        )
        .unwrap();
        for (sport, legs, says) in [
            (
                "run",
                serde_json::json!(["cycle", "run"]),
                "has sport multisport",
            ),
            (
                "multisport",
                serde_json::json!(["run"]),
                "needs 2 to 10 legs",
            ),
            (
                "multisport",
                serde_json::json!(["cycle", "row"]),
                "\"row\" is not a leg",
            ),
            (
                "multisport",
                serde_json::json!(["cycle", "indoor_cycle", "run"]),
                "cycle then indoor_cycle is one leg",
            ),
        ] {
            let err = multi(sport, legs).unwrap_err();
            assert!(err.contains(says), "{says}: {err}");
        }
        let err = whole(serde_json::json!({"name": "x", "sport": "multisport",
            "blocks": [{"repeat": 1, "steps": [{"goal": {"type": "time_s", "value": 60}}]}]}))
        .unwrap_err();
        assert!(err.contains("needs multisport.legs"), "{err}");
    }

    fn pacer(sport: &str) -> Plan {
        serde_json::from_value(serde_json::json!({
            "name": "10K race", "sport": sport,
            "pacer": {"distance_m": 10000, "time_s": 3000}
        }))
        .unwrap()
    }

    #[test]
    fn a_pacer_plan_has_no_steps_and_counts_its_distance_and_time() {
        let p = pacer("run");
        p.validate().unwrap();
        assert_eq!(p.planned_distance_m(), 10000.0);
        assert_eq!(p.planned_time_s(), 3000.0);
        assert!(pacer("cycle").validate().is_ok());
        let swim = pacer("pool_swim").validate().unwrap_err().to_string();
        assert!(
            swim.contains("pacer works for run, wheelchair_run, cycle only"),
            "{swim}"
        );
        let mut mixed = pacer("run");
        mixed.blocks = plan("run", "time_s").blocks;
        assert!(mixed
            .validate()
            .unwrap_err()
            .to_string()
            .contains("no warmup, blocks or cooldown"));
        let mut zero = pacer("run");
        zero.pacer.as_mut().unwrap().time_s = 0.0;
        assert!(zero.validate().is_err());
        let empty =
            serde_json::from_value::<Plan>(serde_json::json!({"name": "x", "sport": "run"}))
                .unwrap();
        assert!(empty
            .validate()
            .unwrap_err()
            .to_string()
            .contains("or a pacer"));
    }
}
