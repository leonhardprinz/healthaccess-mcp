//! Every sport a plan can have and what the Watch takes for it, from `docs/sports.json`,
//! the single source the app's `Sports.swift` is generated from (`scripts/sync-sports.py`).
//! The crate root carries `sports.json`, a symlink to `../docs/sports.json`, so
//! `include_str!` finds it both in the workspace and in the packaged crate.
//!
//! The capabilities are WorkoutKit's own answers (`CustomWorkout.supportsGoal` and
//! `supportsAlert`, iOS 27.3 SDK); the app's `WatchAlertTests` check them against WorkoutKit.

use serde::Deserialize;
use std::collections::BTreeMap;
use std::sync::OnceLock;

/// `docs/sports.json`, byte for byte.
pub const SPORTS_JSON: &str = include_str!("../sports.json");

/// The sport of a multisport plan (WorkoutKit's swim-bike-run workout).
pub const MULTISPORT: &str = "multisport";

/// One sport of a plan.
#[derive(Debug, Clone, Deserialize)]
pub struct SportSpec {
    /// The plan's `sport`, e.g. `cross_country_ski`.
    pub sport: String,
    /// "Cross-country ski".
    pub title: String,
    /// Apple's `HKWorkoutActivityType` raw value.
    pub hk: u32,
    /// `outdoor` or `indoor`.
    pub location: String,
    /// Steps may have distance goals.
    pub distance: bool,
    /// Steps may have pace alerts (a range or a target).
    pub pace: bool,
    /// The Watch takes pace alerts on the average pace only (wheelchair run).
    pub pace_average_only: bool,
    /// Steps may have power alerts (a range or a target).
    pub power: bool,
    /// Steps may have a cycling power zone alert.
    pub power_zone: bool,
    /// Steps may have cadence alerts (a range or a target).
    pub cadence: bool,
    /// The plan may be a pacer (one distance in one time).
    pub pacer: bool,
    /// A distance goal may carry its time (100 m on 2:00).
    pub send_off: bool,
    /// Activity codes of exported workouts that count as doing this plan.
    pub matches: Vec<String>,
}

#[derive(Debug, Deserialize)]
struct SportsDoc {
    multisport_legs: Vec<String>,
    sports: Vec<SportSpec>,
    activities: BTreeMap<String, String>,
}

fn doc() -> &'static SportsDoc {
    static DOC: OnceLock<SportsDoc> = OnceLock::new();
    DOC.get_or_init(|| serde_json::from_str(SPORTS_JSON).expect("docs/sports.json parses"))
}

/// Every sport, in the table's order.
pub fn all() -> &'static [SportSpec] {
    &doc().sports
}

/// The sport named `sport`, if plans know it.
pub fn spec(sport: &str) -> Option<&'static SportSpec> {
    all().iter().find(|s| s.sport == sport)
}

/// The sports for which `has` is true, joined for a message: "run, cycle, indoor_cycle".
pub fn names_where(has: impl Fn(&SportSpec) -> bool) -> String {
    all()
        .iter()
        .filter(|s| has(s))
        .map(|s| s.sport.as_str())
        .collect::<Vec<_>>()
        .join(", ")
}

/// The sports a multisport plan may chain: swims, rides and runs.
pub fn multisport_legs() -> &'static [String] {
    &doc().multisport_legs
}

/// A readable name for an exported workout's activity code: `run`, `pool_swim` and the other
/// codes stay as they are, `other:57` becomes `yoga`. An unknown number stays `other:<n>`.
pub fn activity_name(code: &str) -> String {
    match code.strip_prefix("other:") {
        Some(raw) => doc()
            .activities
            .get(raw)
            .cloned()
            .unwrap_or_else(|| code.to_string()),
        None => code.to_string(),
    }
}

/// Whether a workout with this activity code can be the run of a plan of this sport.
pub fn activity_fits_sport(activity: &str, sport: &str) -> bool {
    if sport == MULTISPORT {
        return activity == "other:82";
    }
    spec(sport).is_some_and(|s| s.matches.iter().any(|m| m == activity))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_table_is_whole_and_consistent() {
        let sports = all();
        assert!(sports.len() >= 80, "{}", sports.len());
        let mut seen = std::collections::BTreeSet::new();
        for s in sports {
            assert!(seen.insert(&s.sport), "{} twice", s.sport);
            assert!(
                matches!(s.location.as_str(), "outdoor" | "indoor"),
                "{}",
                s.sport
            );
            assert!(!s.matches.is_empty(), "{}", s.sport);
            assert!(!s.title.is_empty(), "{}", s.sport);
            // what the Watch takes hangs together
            if s.pacer || s.send_off {
                assert!(s.distance, "{}", s.sport);
            }
            if s.pace_average_only {
                assert!(s.pace, "{}", s.sport);
            }
            assert!(
                doc().activities.contains_key(&s.hk.to_string()),
                "{}",
                s.sport
            );
        }
        for leg in multisport_legs() {
            assert!(spec(leg).is_some(), "{leg}");
        }
        // the twelve sports of 1.1.3 are all still here
        for old in [
            "run",
            "indoor_run",
            "walk",
            "hike",
            "cycle",
            "indoor_cycle",
            "pool_swim",
            "open_water_swim",
            "indoor_row",
            "hiit",
            "elliptical",
            "strength",
        ] {
            assert!(spec(old).is_some(), "{old}");
        }
    }

    #[test]
    fn exported_workouts_get_a_name_and_find_their_plans() {
        assert_eq!(activity_name("other:57"), "yoga");
        assert_eq!(activity_name("other:35"), "row");
        assert_eq!(activity_name("other:82"), "multisport");
        assert_eq!(activity_name("pool_swim"), "pool_swim");
        assert_eq!(activity_name("other:9999"), "other:9999");
        assert!(activity_fits_sport("run", "indoor_run"));
        assert!(activity_fits_sport("other:20", "strength"));
        assert!(activity_fits_sport("other:50", "functional_strength"));
        assert!(activity_fits_sport("other:35", "row"));
        assert!(!activity_fits_sport("other:35", "indoor_row"));
        assert!(activity_fits_sport("other:82", "multisport"));
        assert!(activity_fits_sport("other:61", "downhill_ski"));
        assert!(!activity_fits_sport("run", "cycle"));
        assert!(!activity_fits_sport("run", "no_such_sport"));
    }
}
