//! `days/<yyyy-MM-dd>.json`: one file per day with everything Health holds for that
//! day, in groups (`docs/export-coverage.md`). A group is present only when it has
//! data; inside a present group absent values are explicit `null`. The reader keeps
//! every key it does not model (`extra` maps and the `other` groups), so an AI sees
//! the whole file; the typed fields are the ones derived views need.
//!
//! `vitals/<yyyy-MM-dd>.json` (seven metrics) is the pre-v0.4 file and stays readable
//! as an alias: [`Day::vitals`] maps a day onto it.

use std::collections::BTreeMap;

use chrono::{DateTime, NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::vitals::{BloodPressure, Vitals};

/// Schema tag the app writes for a day file (absent on early files; any tag is accepted).
pub const SCHEMA_DAY: &str = "healthaccess.day.v1";

/// Goal and actual of one activity ring.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Ring {
    #[serde(default)]
    pub goal: Option<f64>,
    #[serde(default)]
    pub actual: Option<f64>,
}

impl Ring {
    /// `true` when the actual reached the goal (both known, goal above zero).
    pub fn hit(&self) -> Option<bool> {
        match (self.goal, self.actual) {
            (Some(g), Some(a)) if g > 0.0 => Some(a >= g),
            _ => None,
        }
    }
}

/// The three rings of `HKActivitySummary`.
///
/// Read from either shape: `{"move_kcal": {"goal": 600, "actual": 655}, …}` (the contract) or the flat one app builds
/// up to 23 wrote, `{"move_kcal": 655, "move_kcal_goal": 600, …}`. A day file with flat rings used to fail to parse,
/// and the whole day was dropped.
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Rings {
    #[serde(default)]
    pub move_kcal: Option<Ring>,
    #[serde(default)]
    pub exercise_min: Option<Ring>,
    #[serde(default)]
    pub stand_hours: Option<Ring>,
    /// `active_energy` or `move_time` (Apple's move mode).
    #[serde(default)]
    pub move_mode: Option<String>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

impl<'de> Deserialize<'de> for Rings {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let mut map = BTreeMap::<String, Value>::deserialize(deserializer)?;
        let mut ring = |name: &str| -> Option<Ring> {
            let goal_key = format!("{name}_goal");
            match map.remove(name) {
                Some(Value::Object(o)) => Some(Ring {
                    goal: o.get("goal").and_then(Value::as_f64),
                    actual: o.get("actual").and_then(Value::as_f64),
                }),
                Some(v) => {
                    let goal = map.remove(&goal_key).and_then(|g| g.as_f64());
                    match (v.as_f64(), goal) {
                        (None, None) => None,
                        (actual, goal) => Some(Ring { goal, actual }),
                    }
                }
                None => map
                    .remove(&goal_key)
                    .and_then(|g| g.as_f64())
                    .map(|goal| Ring {
                        goal: Some(goal),
                        actual: None,
                    }),
            }
        };
        let move_kcal = ring("move_kcal");
        let exercise_min = ring("exercise_min");
        let stand_hours = ring("stand_hours");
        let move_mode = match map.remove("move_mode") {
            Some(Value::String(s)) => Some(s),
            _ => None,
        };
        Ok(Rings {
            move_kcal,
            exercise_min,
            stand_hours,
            move_mode,
            extra: map,
        })
    }
}

/// `activity` group.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Activity {
    #[serde(default)]
    pub rings: Option<Rings>,
    #[serde(default)]
    pub steps: Option<f64>,
    #[serde(default)]
    pub distance_walking_running_m: Option<f64>,
    #[serde(default)]
    pub distance_cycling_m: Option<f64>,
    #[serde(default)]
    pub distance_swimming_m: Option<f64>,
    #[serde(default)]
    pub flights_climbed: Option<f64>,
    #[serde(default)]
    pub active_energy_kcal: Option<f64>,
    #[serde(default)]
    pub basal_energy_kcal: Option<f64>,
    #[serde(default)]
    pub exercise_min: Option<f64>,
    #[serde(default)]
    pub stand_min: Option<f64>,
    #[serde(default)]
    pub move_min: Option<f64>,
    #[serde(default)]
    pub time_in_daylight_min: Option<f64>,
    /// Mean physical effort of the day in MET (Apple's `PhysicalEffort`).
    #[serde(default)]
    pub physical_effort_avg_met: Option<f64>,
    #[serde(default)]
    pub push_count: Option<f64>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// Min, mean, max and sample count of the day's heart rate.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct HrStats {
    #[serde(default)]
    pub min: Option<f64>,
    #[serde(default)]
    pub avg: Option<f64>,
    #[serde(default)]
    pub max: Option<f64>,
    #[serde(default)]
    pub samples: Option<f64>,
}

/// `heart` group.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Heart {
    #[serde(default)]
    pub resting_hr: Option<f64>,
    #[serde(default)]
    pub walking_hr_avg: Option<f64>,
    #[serde(default)]
    pub hr: Option<HrStats>,
    /// Heart rate by local hour: `{hour, start, min, avg, max}`, hours without a reading left out (app 1.1.7).
    /// Absent in older files.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hr_hourly: Option<Value>,
    #[serde(default)]
    pub hrv_sdnn_ms: Option<f64>,
    #[serde(default)]
    pub hrv_rmssd_ms: Option<f64>,
    /// Apple's one-minute recovery outside workouts.
    #[serde(default)]
    pub recovery_1min_bpm: Option<f64>,
    #[serde(default)]
    pub vo2max: Option<f64>,
    #[serde(default)]
    pub afib_burden_pct: Option<f64>,
    /// High HR, low HR, irregular rhythm, low cardio fitness: counts with times.
    #[serde(default)]
    pub events: Option<Value>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// `sleep` group.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Sleep {
    #[serde(default)]
    pub in_bed_s: Option<f64>,
    #[serde(default)]
    pub asleep_s: Option<f64>,
    #[serde(default)]
    pub core_s: Option<f64>,
    #[serde(default)]
    pub deep_s: Option<f64>,
    #[serde(default)]
    pub rem_s: Option<f64>,
    #[serde(default)]
    pub awake_s: Option<f64>,
    #[serde(default)]
    pub sessions: Option<Value>,
    /// Every recorded interval of the night, oldest first: `{stage, start, end, source}` with stage `in_bed`,
    /// `asleep`, `awake`, `core`, `deep` or `rem` (app 1.1.5). Absent in older files.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stages: Option<Value>,
    /// The app writes Apple's sleeping wrist temperature as measured, in °C; examples before 1.1.5 called it a delta.
    #[serde(default, alias = "wrist_temperature_delta_c")]
    pub wrist_temperature_c: Option<f64>,
    #[serde(default)]
    pub respiratory_rate_sleep: Option<f64>,
    #[serde(default)]
    pub spo2_sleep: Option<f64>,
    /// Mean and lowest heart rate and mean HRV inside the sleep sessions, the hours between a night and a nap left out
    /// (app 1.1.7). Absent in older files.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hr_avg: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hr_min: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hrv_sdnn_ms: Option<f64>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// `body` group.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Body {
    #[serde(default)]
    pub mass_kg: Option<f64>,
    #[serde(default)]
    pub fat_pct: Option<f64>,
    #[serde(default)]
    pub lean_kg: Option<f64>,
    #[serde(default)]
    pub bmi: Option<f64>,
    #[serde(default)]
    pub waist_cm: Option<f64>,
    #[serde(default)]
    pub height_cm: Option<f64>,
    #[serde(default)]
    pub temperature_c: Option<f64>,
    #[serde(default)]
    pub basal_body_temperature_c: Option<f64>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// One blood-pressure reading of the day.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct PressureReading {
    #[serde(default)]
    pub sys: Option<f64>,
    #[serde(default)]
    pub dia: Option<f64>,
    #[serde(default)]
    pub at: Option<DateTime<Utc>>,
}

/// `blood` group.
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Blood {
    /// `null` when the day has no reading but the group is there for another value.
    #[serde(default)]
    pub pressure: Option<Vec<PressureReading>>,
    #[serde(default)]
    pub glucose: Option<Value>,
    #[serde(default)]
    pub alcohol_pct: Option<f64>,
    #[serde(default)]
    pub insulin: Option<Value>,
    #[serde(flatten)]
    pub extra: BTreeMap<String, Value>,
}

/// One day. The groups the derived views read are typed; every other group
/// (`respiratory`, `mobility`, `hearing`, `nutrition`, `mind`, `symptoms`, `cycle`,
/// `medications`, `hygiene`, `uv`, `wheelchair`, `audiogram`, `vision`, and whatever
/// a later app adds) lands in `other` under its own name.
///
/// So does a typed group in a shape this build cannot read: it is passed on as the app wrote it
/// ([`Day::untyped_groups`] names it) and the rest of the day still loads. Twice one such group
/// cost the whole day: flat rings (server 1.0.0) and a `null` blood pressure (1.1.5).
#[derive(Debug, Clone, Default, Serialize, PartialEq)]
pub struct Day {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub schema: Option<String>,
    pub date: NaiveDate,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub activity: Option<Activity>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub heart: Option<Heart>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sleep: Option<Sleep>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub body: Option<Body>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub blood: Option<Blood>,
    #[serde(flatten)]
    pub other: BTreeMap<String, Value>,
}

impl<'de> Deserialize<'de> for Day {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        use serde::de::Error;
        /// Takes a group out of the file; one that does not fit its type stays where it was.
        fn group<T: serde::de::DeserializeOwned>(
            file: &mut BTreeMap<String, Value>,
            name: &str,
        ) -> Option<T> {
            let value = file.remove(name).filter(|v| !v.is_null())?;
            match T::deserialize(&value) {
                Ok(typed) => Some(typed),
                Err(_) => {
                    file.insert(name.to_string(), value);
                    None
                }
            }
        }
        let mut file = BTreeMap::<String, Value>::deserialize(deserializer)?;
        let date = file
            .remove("date")
            .ok_or_else(|| D::Error::missing_field("date"))?;
        let date = NaiveDate::deserialize(&date).map_err(D::Error::custom)?;
        Ok(Day {
            schema: group(&mut file, "schema"),
            date,
            activity: group(&mut file, "activity"),
            heart: group(&mut file, "heart"),
            sleep: group(&mut file, "sleep"),
            body: group(&mut file, "body"),
            blood: group(&mut file, "blood"),
            other: file,
        })
    }
}

/// The group names of the contract, in its order.
pub const GROUPS: &[&str] = &[
    "activity",
    "heart",
    "respiratory",
    "sleep",
    "body",
    "blood",
    "mobility",
    "hearing",
    "nutrition",
    "mind",
    "symptoms",
    "cycle",
    "medications",
    "hygiene",
    "uv",
    "wheelchair",
    "audiogram",
    "vision",
];

impl Day {
    /// Names of the groups present in this day, contract order first, then the rest.
    pub fn groups(&self) -> Vec<String> {
        let mut out: Vec<String> = Vec::new();
        let typed: [(&str, bool); 5] = [
            ("activity", self.activity.is_some()),
            ("heart", self.heart.is_some()),
            ("sleep", self.sleep.is_some()),
            ("body", self.body.is_some()),
            ("blood", self.blood.is_some()),
        ];
        for g in GROUPS {
            let present = typed.iter().find(|(n, _)| n == g).is_some_and(|(_, p)| *p)
                || self.other.get(*g).is_some_and(|v| !v.is_null());
            if present {
                out.push((*g).to_string());
            }
        }
        for (k, v) in &self.other {
            if !GROUPS.contains(&k.as_str()) && !v.is_null() && k != "schema" && !k.starts_with('_')
            {
                out.push(k.clone());
            }
        }
        out
    }

    /// Groups this build has a type for but could not read: they pass through as written, and
    /// derived views (vitals, rings) go without them.
    pub fn untyped_groups(&self) -> Vec<String> {
        ["activity", "heart", "sleep", "body", "blood"]
            .into_iter()
            .filter(|g| self.other.contains_key(*g))
            .map(String::from)
            .collect()
    }

    /// The seven-metric `vitals` view of this day (the pre-v0.4 file shape).
    pub fn vitals(&self) -> Vitals {
        let bp = self
            .blood
            .as_ref()
            .and_then(|b| b.pressure.as_ref()?.last())
            .map(|p| BloodPressure {
                sys: p.sys,
                dia: p.dia,
                at: p.at,
            });
        Vitals {
            schema: Some(super::vitals::SCHEMA_VITALS.to_string()),
            date: self.date,
            resting_hr: self.heart.as_ref().and_then(|h| h.resting_hr),
            hrv_sdnn_ms: self.heart.as_ref().and_then(|h| h.hrv_sdnn_ms),
            body_mass_kg: self.body.as_ref().and_then(|b| b.mass_kg),
            sleep_s: self.sleep.as_ref().and_then(|s| s.asleep_s),
            steps: self.activity.as_ref().and_then(|a| a.steps),
            vo2max: self.heart.as_ref().and_then(|h| h.vo2max),
            bp,
            sleep_hr_avg: self.sleep.as_ref().and_then(|s| s.hr_avg),
            sleep_hr_min: self.sleep.as_ref().and_then(|s| s.hr_min),
            sleep_hrv_sdnn_ms: self.sleep.as_ref().and_then(|s| s.hrv_sdnn_ms),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn groups_round_trip_and_map_to_vitals() {
        let text = serde_json::json!({
            "schema": "healthaccess.day.v1", "date": "2026-10-24",
            "activity": {"rings": {"move_kcal": {"goal": 600, "actual": 655}, "exercise_min": {"goal": 30, "actual": 41},
                                   "stand_hours": {"goal": 12, "actual": 9}, "move_mode": "active_energy"},
                         "steps": 9120, "physical_effort_avg_met": 2.4, "distance_walking_running_m": null},
            "heart": {"resting_hr": 54, "hrv_sdnn_ms": 44.1, "vo2max": 46.3, "hr": {"min": 46, "avg": 70, "max": 158, "samples": 1060},
                      "events": {"high_hr": []}, "walking_hr_avg": 95},
            "sleep": {"asleep_s": 26160, "in_bed_s": 27900, "deep_s": 4200, "sessions": [{"start": "2026-10-23T22:10:00Z", "end": "2026-10-24T05:55:00Z", "source": "Watch"}]},
            "body": {"mass_kg": 78.4},
            "blood": {"pressure": [{"sys": 118, "dia": 76, "at": "2026-10-24T07:00:00Z"}]},
            "respiratory": {"rate_avg": 13.8, "spo2": {"avg": 98, "min": 95}},
            "nutrition": {"HKQuantityTypeIdentifierDietaryCaffeine": {"sum": 120, "unit": "mg"}},
            "mind": {"mindful_minutes": 10},
            "_comment": "not a group"
        })
        .to_string();
        let day: Day = serde_json::from_str(&text).unwrap();
        assert_eq!(
            day.groups(),
            [
                "activity",
                "heart",
                "respiratory",
                "sleep",
                "body",
                "blood",
                "nutrition",
                "mind"
            ]
        );
        let rings = day.activity.as_ref().unwrap().rings.as_ref().unwrap();
        assert_eq!(rings.move_kcal.as_ref().unwrap().hit(), Some(true));
        assert_eq!(rings.stand_hours.as_ref().unwrap().hit(), Some(false));
        let v = day.vitals();
        assert_eq!(v.resting_hr, Some(54.0));
        assert_eq!(v.sleep_s, Some(26160.0));
        assert_eq!(v.steps, Some(9120.0));
        assert_eq!(v.bp.unwrap().sys, Some(118.0));
        // nothing is lost on the way through
        let back: Value = serde_json::to_value(&day).unwrap();
        assert_eq!(back["respiratory"]["spo2"]["min"], 95);
        assert_eq!(back["heart"]["walking_hr_avg"], 95.0);
        assert_eq!(
            back["nutrition"]["HKQuantityTypeIdentifierDietaryCaffeine"]["sum"],
            120
        );
        assert!(back.get("mobility").is_none(), "absent groups stay absent");
    }

    #[test]
    fn sleep_stages_pass_through_and_the_old_wrist_name_still_reads() {
        let text = serde_json::json!({
            "schema": "healthaccess.day.v1", "date": "2026-10-24",
            "sleep": {"asleep_s": 2700, "wrist_temperature_delta_c": 35.2,
                      "stages": [{"stage": "in_bed", "start": "2026-10-23T22:00:00Z", "end": "2026-10-23T22:50:00Z", "source": "iPhone"},
                                 {"stage": "core", "start": "2026-10-23T22:05:00Z", "end": "2026-10-23T22:35:00Z", "source": "Watch"},
                                 {"stage": "rem", "start": "2026-10-23T22:35:00Z", "end": "2026-10-23T22:50:00Z", "source": "Watch"}]}
        })
        .to_string();
        let day: Day = serde_json::from_str(&text).unwrap();
        let sleep = day.sleep.as_ref().unwrap();
        assert_eq!(sleep.wrist_temperature_c, Some(35.2));
        assert_eq!(sleep.stages.as_ref().unwrap()[2]["stage"], "rem");
        let back = serde_json::to_value(&day).unwrap();
        assert_eq!(back["sleep"]["stages"].as_array().unwrap().len(), 3);
        assert_eq!(back["sleep"]["wrist_temperature_c"], 35.2);
        // a file from before 1.1.5 has no stages, and gets no empty key either
        let old: Day =
            serde_json::from_str(r#"{"date": "2026-10-24", "sleep": {"asleep_s": 2700}}"#).unwrap();
        assert!(serde_json::to_value(&old).unwrap()["sleep"]
            .get("stages")
            .is_none());
    }

    /// App 1.1.7: heart rate and HRV during sleep, heart rate by hour, medication doses with their names.
    #[test]
    fn sleeping_heart_rate_reaches_the_vitals_and_hours_and_doses_pass_through() {
        let day: Day = serde_json::from_str(
            r#"{"date": "2026-12-28",
                "heart": {"resting_hr": 61, "hr_hourly": [{"hour": 2, "start": "2026-12-28T01:00:00Z", "min": 55, "avg": 58.4, "max": 71}]},
                "sleep": {"asleep_s": 25200, "hr_avg": 59.2, "hr_min": 52, "hrv_sdnn_ms": 41.5},
                "medications": {"entries": [{"name": "Iron", "nickname": null, "status": "taken", "at": "2026-12-28T07:05:00Z"}]}}"#,
        )
        .unwrap();
        let vitals = day.vitals();
        assert_eq!(
            (
                vitals.sleep_hr_avg,
                vitals.sleep_hr_min,
                vitals.sleep_hrv_sdnn_ms
            ),
            (Some(59.2), Some(52.0), Some(41.5))
        );
        let back = serde_json::to_value(&day).unwrap();
        assert_eq!(back["heart"]["hr_hourly"][0]["max"], 71);
        assert_eq!(back["medications"]["entries"][0]["name"], "Iron");
        // files from before 1.1.7 get no empty keys, in the day or in the vitals
        let old: Day = serde_json::from_str(
            r#"{"date": "2026-10-24", "heart": {"resting_hr": 61}, "sleep": {"asleep_s": 2700}}"#,
        )
        .unwrap();
        let back = serde_json::to_value(&old).unwrap();
        assert!(back["heart"].get("hr_hourly").is_none());
        assert!(back["sleep"].get("hr_avg").is_none());
        assert!(serde_json::to_value(old.vitals())
            .unwrap()
            .get("sleep_hr_avg")
            .is_none());
    }

    /// The app writes `"pressure": null` when the `blood` group is there for another value (drinks, glucose).
    #[test]
    fn blood_without_a_pressure_reading_is_not_an_error() {
        let day: Day = serde_json::from_str(
            r#"{"date": "2026-10-24",
                "blood": {"alcohol_pct": null, "alcoholic_beverages": 0, "glucose": null, "insulin": null, "pressure": null},
                "nutrition": {"dietary_protein_g": 8.5}}"#,
        )
        .unwrap();
        assert_eq!(day.groups(), ["blood", "nutrition"]);
        assert!(day.vitals().bp.is_none());
        let back = serde_json::to_value(&day).unwrap();
        assert!(back["blood"]["pressure"].is_null());
        assert_eq!(back["blood"]["alcoholic_beverages"], 0);
        assert_eq!(back["nutrition"]["dietary_protein_g"], 8.5);
    }

    /// Every named value the app writes (DayExporter.swift), all `null` but one per group: the shape of a
    /// day on which Health held a single value of each group. None of them may cost the day.
    #[test]
    fn a_day_with_every_other_value_null_loads() {
        let text = r#"{"schema": "healthaccess.day.v1", "date": "2026-10-24", "time_zone": "Europe/Ljubljana", "updated": "2026-10-24T20:00:00Z",
            "activity": {"rings": null, "steps": 12, "distance_walking_running_m": null, "distance_cycling_m": null, "distance_swimming_m": null,
                "flights_climbed": null, "active_energy_kcal": null, "basal_energy_kcal": null, "exercise_min": null, "stand_min": null,
                "move_min": null, "time_in_daylight_min": null, "physical_effort_avg_met": null, "push_count": null},
            "heart": {"resting_hr": 54, "walking_hr_avg": null, "hr": null, "hrv_sdnn_ms": null, "recovery_1min_bpm": null, "vo2max": null,
                "afib_burden_pct": null, "peripheral_perfusion_index_pct": null, "events": null, "hr_hourly": null},
            "respiratory": {"rate_avg": 14, "spo2": null, "breathing_disturbances": null, "sleep_apnea_events": null, "fev1_l": null,
                "fvc_l": null, "peak_flow_l_min": null, "inhaler_usage": null},
            "sleep": {"in_bed_s": 28000, "asleep_s": null, "core_s": null, "deep_s": null, "rem_s": null, "awake_s": null, "sessions": [],
                "stages": [], "wrist_temperature_c": null, "respiratory_rate_sleep": null, "spo2_sleep": null,
                "hr_avg": null, "hr_min": null, "hrv_sdnn_ms": null},
            "body": {"mass_kg": null, "fat_pct": null, "lean_kg": null, "bmi": null, "waist_cm": null, "height_cm": null, "temperature_c": null,
                "basal_body_temperature_c": null, "electrodermal_activity_s": 0.0000052},
            "blood": {"pressure": null, "glucose": null, "alcohol_pct": null, "alcoholic_beverages": null,
                "insulin": [{"units": 4, "reason": null, "at": "2026-10-24T07:00:00Z"}]},
            "mobility": {"walking_speed_mps": 1.25, "steadiness_events": null, "falls": null},
            "hearing": {"environmental_exposure_db": 61.2, "headphone_exposure_db": null, "events": null},
            "nutrition": {"dietary_vitamin_b12_g": 0.0000024},
            "mind": {"mindful_minutes": null, "state_of_mind": null, "assessments": [{"kind": "phq9", "score": 3, "risk": "none", "at": "2026-10-24T07:00:00Z"}]},
            "hygiene": {"handwashing": null, "toothbrushing": {"count": 2, "seconds": 240}}}"#;
        let day: Day = serde_json::from_str(text).unwrap();
        assert_eq!(
            day.untyped_groups(),
            Vec::<String>::new(),
            "every typed group fits its type"
        );
        assert_eq!(
            day.groups().len(),
            13,
            "12 groups and nothing lost: {:?}",
            day.groups()
        );
        assert_eq!(day.vitals().resting_hr, Some(54.0));
    }

    /// A group in a shape this build cannot read costs that group's derived values, never the day.
    #[test]
    fn a_group_in_an_unknown_shape_passes_through_and_the_day_loads() {
        let day: Day = serde_json::from_str(
            r#"{"date": "2026-10-24",
                "heart": {"resting_hr": {"value": 54, "source": "Watch"}},
                "blood": {"pressure": {"sys": 118, "dia": 76}},
                "sleep": {"asleep_s": 26160}}"#,
        )
        .unwrap();
        assert_eq!(day.untyped_groups(), ["heart", "blood"]);
        assert_eq!(day.groups(), ["heart", "sleep", "blood"]);
        let v = day.vitals();
        assert_eq!((v.resting_hr, v.sleep_s), (None, Some(26160.0)));
        let back = serde_json::to_value(&day).unwrap();
        assert_eq!(back["heart"]["resting_hr"]["value"], 54);
        assert_eq!(back["blood"]["pressure"]["sys"], 118);
        // without a date it is not a day
        assert!(serde_json::from_str::<Day>(r#"{"heart": {"resting_hr": 54}}"#).is_err());
    }

    #[test]
    fn a_bare_day_is_valid() {
        let day: Day = serde_json::from_str(r#"{"date": "2026-10-25"}"#).unwrap();
        assert!(day.groups().is_empty());
        assert_eq!(day.vitals().resting_hr, None);
    }
}

#[cfg(test)]
mod rings_shape_tests {
    use super::*;

    #[test]
    fn rings_parse_from_the_flat_shape_and_from_goal_actual() {
        let flat: Rings = serde_json::from_str(
            r#"{"move_kcal":655,"move_kcal_goal":600,"exercise_min":41,"exercise_min_goal":30,
                "stand_hours":9,"stand_hours_goal":12,"move_mode":"active_energy","paused":false}"#,
        )
        .unwrap();
        let nested: Rings = serde_json::from_str(
            r#"{"move_kcal":{"goal":600,"actual":655},"exercise_min":{"goal":30,"actual":41},
                "stand_hours":{"goal":12,"actual":9},"move_mode":"active_energy","paused":false}"#,
        )
        .unwrap();
        assert_eq!(flat, nested);
        assert_eq!(flat.move_kcal.as_ref().and_then(Ring::hit), Some(true));
        assert_eq!(flat.stand_hours.as_ref().and_then(Ring::hit), Some(false));
        assert!(flat.extra.contains_key("paused") && !flat.extra.contains_key("move_kcal_goal"));
    }

    #[test]
    fn a_day_with_flat_rings_is_not_dropped() {
        let day: Day = serde_json::from_str(
            r#"{"schema":"healthaccess.day.v1","date":"2026-11-08","time_zone":"Europe/Ljubljana",
                "activity":{"steps":4180,"rings":{"move_kcal":655,"move_kcal_goal":600}}}"#,
        )
        .unwrap();
        assert_eq!(
            day.activity
                .unwrap()
                .rings
                .unwrap()
                .move_kcal
                .unwrap()
                .actual,
            Some(655.0)
        );
    }
}
