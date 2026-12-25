//! Are poste's own systemd units alive? The list comes from `installed.json` (what `poste sys
//! setup` enabled): no module is named here. systemd already restarts what crashes, so nothing is
//! repaired: a problem seen twice in a row is reported, once, until it goes away.

use crate::engine::{Alert, Key, Urgency};
use crate::hardware::output;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::path::Path;

/// Replaces `systemctl` (RESERVED FOR TESTS).
pub const SYSTEMCTL_VAR: &str = "POSTE_POWER_SYSTEMCTL";
const GLYPH: &str = "\u{f0026}";

/// Time left to the session to start everything.
pub const FIRST: u64 = 180;
const EVERY: u64 = 600;
/// Second look at a problem: longer than the 5 minutes of the most frequent timer, whose next run
/// may have succeeded.
const AGAIN: u64 = 360;

pub fn systemctl() -> OsString {
    std::env::var_os(SYSTEMCTL_VAR)
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "systemctl".into())
}

/// Units of the manifest; empty if it cannot be read.
pub fn installed(manifest: &Path) -> Vec<String> {
    let v: Value = std::fs::read_to_string(manifest)
        .ok()
        .and_then(|t| serde_json::from_str(&t).ok())
        .unwrap_or_default();
    v["units"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|u| u["unit"].as_str().map(str::to_string))
        .collect()
}

/// What is wrong with a unit, from `systemctl show`. `declared`: enabled by setup, so it must be
/// enabled and active; otherwise the service of a timer, which rests between two runs.
fn problem(show: &str, declared: bool) -> Option<&'static str> {
    let p: BTreeMap<&str, &str> = show.lines().filter_map(|l| l.split_once('=')).collect();
    let get = |k: &str| p.get(k).copied().unwrap_or("");
    if get("LoadState") != "loaded" {
        return Some("not found by systemd");
    }
    if get("ActiveState") == "failed" || !matches!(get("Result"), "success" | "") {
        return Some("failed");
    }
    if declared && !get("UnitFileState").starts_with("enabled") {
        return Some("no longer enabled");
    }
    if declared && get("ActiveState") == "inactive" {
        return Some("stopped");
    }
    None
}

/// `unit` to its problem. A systemctl that does not answer says nothing about the unit.
pub fn problems(systemctl: &OsString, units: &[String]) -> BTreeMap<String, &'static str> {
    let mut out = BTreeMap::new();
    let mut look = |unit: &str, declared: bool| {
        let props = "LoadState,UnitFileState,ActiveState,Result";
        let show = output(systemctl, &["--user", "show", "-p", props, unit]);
        if let Some(why) = show.and_then(|s| problem(&s, declared)) {
            out.insert(unit.to_string(), why);
        }
    };
    for u in units {
        look(u, true);
        if let Some(n) = u.strip_suffix(".timer") {
            look(&format!("{n}.service"), false);
        }
    }
    out
}

/// What the daemon remembers between two looks.
#[derive(Debug, Default)]
pub struct Watch {
    next: Option<u64>,
    seen: BTreeSet<String>,
    told: BTreeSet<String>,
}

impl Watch {
    /// `up`: seconds since the daemon started. `look` runs only when it is time.
    pub fn step(
        &mut self,
        up: u64,
        look: impl FnOnce() -> BTreeMap<String, &'static str>,
        send: &dyn Fn(&Alert) -> bool,
    ) {
        if up < self.next.unwrap_or(FIRST) {
            return;
        }
        let bad = look();
        self.told.retain(|u| bad.contains_key(u));
        for (unit, why) in &bad {
            if self.seen.contains(unit) && !self.told.contains(unit) && send(&alert(unit, why)) {
                self.told.insert(unit.clone());
            }
        }
        self.seen = bad.into_keys().collect();
        let waiting = self.seen.iter().any(|u| !self.told.contains(u));
        self.next = Some(up + if waiting { AGAIN } else { EVERY });
    }
}

fn alert(unit: &str, why: &str) -> Alert {
    Alert {
        key: Key::Unit(unit.to_string()),
        title: "A poste service is down".into(),
        body: format!("{unit}: {why}. Details: systemctl --user status {unit}"),
        urgency: Urgency::Normal,
        glyph: GLYPH,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hardware::tests::script;
    use std::cell::RefCell;

    #[test]
    fn state_of_a_unit() {
        let s = |load: &str, file: &str, active: &str, result: &str| {
            format!(
                "LoadState={load}\nUnitFileState={file}\nActiveState={active}\nResult={result}\n"
            )
        };
        assert_eq!(
            problem(&s("loaded", "enabled", "active", "success"), true),
            None
        );
        assert_eq!(
            problem(&s("loaded", "linked", "inactive", "success"), false),
            None
        );
        assert_eq!(
            problem(&s("loaded", "linked", "failed", "exit-code"), false),
            Some("failed")
        );
        assert_eq!(
            problem(&s("loaded", "disabled", "inactive", "success"), true),
            Some("no longer enabled")
        );
        assert_eq!(
            problem(&s("loaded", "enabled", "inactive", "success"), true),
            Some("stopped")
        );
        assert_eq!(
            problem(&s("not-found", "", "inactive", "success"), true),
            Some("not found by systemd")
        );
    }

    #[test]
    fn the_service_of_a_timer_is_looked_at_too() {
        let t = tempfile::tempdir().unwrap();
        let m = t.path().join("installed.json");
        std::fs::write(&m, r#"{"units":[{"unit":"a.timer","module":"a"}]}"#).unwrap();
        let ctl = script(
            &t.path().join("systemctl"),
            r#"for u; do :; done
case "$u" in
  a.timer) printf 'LoadState=loaded\nUnitFileState=enabled\nActiveState=active\nResult=success\n' ;;
  *) printf 'LoadState=loaded\nUnitFileState=linked\nActiveState=failed\nResult=exit-code\n' ;;
esac"#,
        );
        let p = problems(&ctl, &installed(&m));
        assert_eq!(
            p.into_iter().collect::<Vec<_>>(),
            [("a.service".to_string(), "failed")]
        );
        assert!(problems(&"false".into(), &["a.timer".into()]).is_empty());
        assert!(installed(&t.path().join("absent")).is_empty());
    }

    #[test]
    fn reported_once_when_seen_twice() {
        let log = RefCell::new(0);
        let send = |_: &Alert| {
            *log.borrow_mut() += 1;
            true
        };
        let bad = || BTreeMap::from([("a.service".to_string(), "failed")]);
        let mut w = Watch::default();
        w.step(60, || panic!("too early"), &send);
        w.step(180, bad, &send);
        assert_eq!(*log.borrow(), 0, "may be passing");
        w.step(300, || panic!("not yet"), &send);
        w.step(540, bad, &send);
        assert_eq!(*log.borrow(), 1);
        w.step(1200, bad, &send);
        assert_eq!(*log.borrow(), 1);
        // Gone, then back: reported again.
        w.step(1800, BTreeMap::new, &send);
        w.step(2400, bad, &send);
        w.step(2760, bad, &send);
        assert_eq!(*log.borrow(), 2);
    }
}
