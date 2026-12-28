//! History of the hardware: `~/.local/state/poste/power/history/YYYY-MM.jsonl` (month in UTC).
//! A single writer, the daemon. A line: `{"t", "kind", "name"?, …}`.
//!
//! | kind      | when                                                              |
//! | --------- | ----------------------------------------------------------------- |
//! | `battery` | the level or the status changed                                   |
//! | `wear`    | the capacity or the cycles of the machine's battery changed       |
//! | `ssd`     | errors, pending, spare, wear or firmware changed, else once a day |
//! | `temp`    | every 5 minutes                                                   |
//! | `disk`    | every hour                                                        |
//!
//! `last.json`, beside: what was written last, and the drive errors already reported.

use crate::disk;
use crate::engine::{Alert, Key, Urgency, GLYPH_DISK};
use crate::hardware::{self, Reading, Sources};
use anyhow::{Context, Result};
use poste_core::time::rfc3339;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::io::Write;
use std::path::{Path, PathBuf};

pub const KINDS: [&str; 5] = ["battery", "wear", "ssd", "temp", "disk"];
const TEMP_EVERY: u64 = 300;
const HOURLY: u64 = 3600;
const DAILY: u64 = 24 * 3600;

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Last {
    /// `kind:name` to the last value written.
    values: BTreeMap<String, Value>,
    /// `kind` (last look) or `kind:name` (last line) to its time.
    at: BTreeMap<String, u64>,
    /// Drive errors already reported, by drive.
    errors: BTreeMap<String, u64>,
    /// Drives with pending sectors.
    pending: BTreeMap<String, Pending>,
    /// Drives reported as failing.
    failing: BTreeSet<String>,
}

/// Sectors a drive has kept pending, look after look.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Pending {
    /// Time of the last look.
    seen: u64,
    /// Time watched since they appeared: a night off proves nothing.
    seconds: u64,
    told: bool,
}

impl Last {
    /// True when `every` seconds went by (or the clock went back); notes the look.
    fn due(&mut self, key: &str, now: u64, every: u64) -> bool {
        // 5 s of slack: the passes drift, a 300 s period must not become 360.
        let due = self
            .at
            .get(key)
            .is_none_or(|&t| now < t || now + 5 >= t + every);
        if due {
            self.at.insert(key.into(), now);
        }
        due
    }
}

/// `(folder of the lines, last.json)`.
fn paths(dir: &Path) -> (PathBuf, PathBuf) {
    (dir.join("history"), dir.join("last.json"))
}

fn line(now: u64, kind: &str, name: Option<&str>, value: &Map<String, Value>) -> Value {
    let mut v = json!({"t": rfc3339(now), "kind": kind});
    if let Some(n) = name {
        v["name"] = n.into();
    }
    for (k, x) in value {
        v[k] = x.clone();
    }
    v
}

fn append(dir: &Path, now: u64, lines: &[Value]) -> Result<()> {
    if lines.is_empty() {
        return Ok(());
    }
    std::fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
    let file = dir.join(format!("{}.jsonl", &rfc3339(now)[..7]));
    let text: String = lines.iter().map(|l| format!("{l}\n")).collect();
    std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(&file)
        .and_then(|mut f| f.write_all(text.as_bytes()))
        .with_context(|| format!("writing {}", file.display()))
}

/// One pass: writes what changed or is due, reports the drives that get worse. `memory` is what the
/// daemon keeps between two passes: with a disk full or read-only, nothing is told or looked at
/// again every minute for want of `last.json`.
pub fn record(
    memory: &mut Option<Last>,
    dir: &Path,
    src: &Sources,
    disk_paths: &[String],
    now: u64,
    send: &dyn Fn(&Alert) -> bool,
) -> Result<usize> {
    let (folder, last_file) = paths(dir);
    let last = memory.get_or_insert_with(|| {
        std::fs::read_to_string(&last_file)
            .ok()
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default()
    });
    let mut lines = Vec::new();

    for r in hardware::batteries(&src.supply) {
        let key = format!("battery:{}", r.name);
        let old = last.values.get(&key);
        let same = |k: &str| old.and_then(|o| o.get(k)) == r.value.get(k);
        // A peripheral without a status is asleep: not a change.
        if same("level") && (same("status") || !r.value.contains_key("status")) {
            continue;
        }
        lines.push(line(now, "battery", Some(&r.name), &r.value));
        last.values.insert(key, Value::Object(r.value));
    }
    if last.due("wear", now, HOURLY) {
        for r in hardware::wear(&src.supply) {
            let key = format!("wear:{}", r.name);
            let v = Value::Object(r.value.clone());
            if last.values.get(&key) != Some(&v) {
                lines.push(line(now, "wear", Some(&r.name), &r.value));
                last.values.insert(key, v);
            }
        }
    }
    if last.due("temp", now, TEMP_EVERY) {
        let t = hardware::temperatures(src);
        if !t.is_empty() {
            lines.push(line(now, "temp", None, &t));
        }
    }
    if last.due("disk", now, HOURLY) {
        for d in disk::usages(disk_paths) {
            let gb = |b: u64| (b as f64 / 1e8).round() / 10.0;
            let v = json!({"used_percent": (d.used_pct * 10.0).round() / 10.0,
                           "free_gb": gb(d.free_bytes), "total_gb": gb(d.total_bytes)});
            lines.push(line(now, "disk", Some(&d.path), v.as_object().unwrap()));
        }
    }
    if last.due("ssd", now, HOURLY) {
        for r in hardware::drives(src) {
            watch_drive(last, &r, now, send);
            let key = format!("ssd:{}", r.name);
            let old = last.values.get(&key);
            // What could not be read this time has not changed.
            let changed = ["errors", "pending", "spare", "wear", "firmware", "failing"]
                .iter()
                .any(|k| r.value.contains_key(*k) && old.and_then(|o| o.get(k)) != r.value.get(*k));
            if last.due(&key, now, DAILY) || changed {
                last.at.insert(key.clone(), now);
                lines.push(line(now, "ssd", Some(&r.name), &r.value));
                let kept = last.values.entry(key).or_insert_with(|| json!({}));
                for (k, x) in r.value {
                    kept[k] = x;
                }
            }
        }
    }

    // What was told is kept even when the lines cannot be written.
    let written = append(&folder, now, &lines);
    let saved = save(&last_file, last);
    written.and(saved)?;
    Ok(lines.len())
}

fn save(file: &Path, last: &Last) -> Result<()> {
    if let Some(dir) = file.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = file.with_extension("json.tmp");
    std::fs::write(&tmp, serde_json::to_string(last)?)
        .and_then(|()| std::fs::rename(&tmp, file))
        .with_context(|| format!("writing {}", file.display()))
}

/// A drive whose errors go up, whose pending sectors stay, or that says it is failing. Reported once
/// per rise; an alert whose sending fails is retried at the next look.
fn watch_drive(last: &mut Last, r: &Reading, now: u64, send: &dyn Fn(&Alert) -> bool) {
    let n = |k: &str| r.value.get(k).and_then(Value::as_u64);
    let alert = |title: String, body: String| Alert {
        key: Key::Drive(r.name.clone()),
        title,
        body,
        urgency: Urgency::Critical,
        glyph: GLYPH_DISK,
    };
    let before = last.values.get(&format!("ssd:{}", r.name));
    let was = |k: &str| before.and_then(|o| o.get(k)).and_then(Value::as_u64);
    // Fewer errors than before are believed from another drive of the same model (it ran less), or
    // when the known number still counted the pending sectors (no `pending` beside it). Otherwise
    // the highest number stays: one that comes and goes is told once.
    let other = matches!((n("hours"), was("hours")), (Some(h), Some(w)) if h < w);
    let recount = n("pending").is_some() && before.is_some() && was("pending").is_none();
    if let Some(e) = n("errors") {
        let known = last.errors.get(&r.name).copied();
        let count = match known {
            Some(k) => format!("{} new error(s), {e} in all", e.saturating_sub(k)),
            None => format!("{e} error(s) already counted"),
        };
        let told = e > known.unwrap_or(0)
            && send(&alert(
                "Drive errors".into(),
                format!("{}: {count}. Check your backups.", r.name),
            ));
        if told || (e <= known.unwrap_or(0) && (known.is_none() || other || recount)) {
            last.errors.insert(r.name.clone(), e);
        }
    }
    match n("pending") {
        Some(0) => {
            last.pending.remove(&r.name);
        }
        Some(count) => {
            if other {
                last.pending.remove(&r.name);
            }
            let p = last.pending.entry(r.name.clone()).or_insert(Pending {
                seen: now,
                ..Default::default()
            });
            p.seconds += now.saturating_sub(p.seen).min(2 * HOURLY);
            p.seen = now;
            if !p.told && p.seconds >= DAILY {
                p.told = send(&Alert {
                    urgency: Urgency::Normal,
                    ..alert(
                        "Drive to watch".into(),
                        format!(
                            "{}: {count} sector(s) still pending after 24 h of use. Keep your backups up to date.",
                            r.name
                        ),
                    )
                });
            }
        }
        None => {}
    }
    let worn_out = matches!((n("spare"), n("spare_min")), (Some(s), Some(m)) if s <= m);
    if worn_out || r.value.get("failing") == Some(&Value::Bool(true)) {
        if !last.failing.contains(&r.name)
            && send(&alert(
                "Drive failing".into(),
                format!("{} reports that it is failing: back it up now.", r.name),
            ))
        {
            last.failing.insert(r.name.clone());
        }
    } else {
        last.failing.remove(&r.name);
    }
}

/// The lines since `since`, oldest first. An unreadable line (power cut) is skipped.
pub fn load(dir: &Path, kind: Option<&str>, since: u64) -> Vec<Value> {
    let since = rfc3339(since);
    let mut files: Vec<PathBuf> = std::fs::read_dir(paths(dir).0)
        .map(|rd| rd.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    files.retain(|f| {
        f.extension().is_some_and(|x| x == "jsonl")
            && f.file_stem()
                .is_some_and(|s| *s.to_string_lossy() >= since[..7])
    });
    files.sort();
    let mut out = Vec::new();
    for f in files {
        for l in std::fs::read_to_string(f).unwrap_or_default().lines() {
            let Ok(v) = serde_json::from_str::<Value>(l) else {
                continue;
            };
            // RFC 3339 in UTC, always the same width: the order of the text is that of time.
            if v["t"].as_str().is_some_and(|t| *t >= *since) && kind.is_none_or(|k| v["kind"] == k)
            {
                out.push(v);
            }
        }
    }
    out
}

/// A line for a person; `when`: its time, already formatted.
pub fn render(v: &Value, when: &str) -> String {
    let text = |k: &str| match &v[k] {
        Value::Null => "?".to_string(),
        Value::String(s) => s.clone(),
        x => x.to_string(),
    };
    let what = match v["kind"].as_str() {
        Some("battery") => {
            let status = v["status"].as_str().map(|s| format!("  {s}"));
            format!("{} %{}", text("level"), status.unwrap_or_default())
        }
        Some("wear") => format!(
            "{} Wh of {} Wh when new, {} cycles",
            text("full_wh"),
            text("design_wh"),
            text("cycles")
        ),
        Some("ssd") => {
            let mut parts = vec![format!("{} error(s)", text("errors"))];
            if v["pending"].as_u64().is_some_and(|n| n > 0) {
                parts.push(format!("{} pending", v["pending"]));
            }
            // A SATA drive does not say everything.
            for (k, before, after) in [
                ("spare", "spare ", " %"),
                ("wear", "wear ", " %"),
                ("written_tb", "", " TB written"),
                ("hours", "", " h"),
                ("firmware", "firmware ", ""),
            ] {
                if !v[k].is_null() {
                    parts.push(format!("{before}{}{after}", text(k)));
                }
            }
            if v["failing"] == true {
                parts.push("FAILING".into());
            }
            parts.join(", ")
        }
        Some("temp") => ["cpu", "gpu", "ssd"]
            .iter()
            .filter(|k| !v[**k].is_null())
            .map(|k| format!("{k} {} °C", v[*k]))
            .collect::<Vec<_>>()
            .join("  "),
        Some("disk") => format!(
            "{} % used, {} GB free",
            text("used_percent"),
            text("free_gb")
        ),
        _ => v.to_string(),
    };
    let name = v["name"].as_str().unwrap_or("");
    format!("{when}  {:<8} {name:<26} {what}", text("kind"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::hardware::tests::{fake_busctl, fake_sata, nothing};
    use crate::supply::tests::put;
    use std::cell::RefCell;

    const T0: u64 = 1_700_000_000; // 2023-11-14T22:13:20Z

    #[test]
    fn batteries_on_change_only() {
        let t = tempfile::tempdir().unwrap();
        let (dir, src) = (t.path().join("state"), nothing(t.path()));
        let mouse = |level: &str, status: &str| {
            put(
                &src.supply,
                "hidpp_battery_0",
                &[
                    ("type", "Battery"),
                    ("scope", "Device"),
                    ("model_name", "Example Mouse"),
                    ("capacity", level),
                    ("status", status),
                ],
            )
        };
        let go = |at: u64| record(&mut None, &dir, &src, &[], at, &|_| true).unwrap();
        mouse("50", "Discharging");
        assert_eq!(go(T0), 1);
        assert_eq!(go(T0 + 60), 0);
        mouse("50", "Unknown");
        assert_eq!(go(T0 + 120), 0, "asleep");
        mouse("49", "Discharging");
        assert_eq!(go(T0 + 180), 1);
        mouse("49", "Charging");
        assert_eq!(go(T0 + 240), 1);
        // The next month goes to its own file; both are read.
        mouse("60", "Charging");
        assert_eq!(go(T0 + 20 * DAILY), 1);
        assert!(dir.join("history/2023-11.jsonl").exists());
        assert!(dir.join("history/2023-12.jsonl").exists());
        assert_eq!(load(&dir, Some("battery"), T0).len(), 4);
        assert_eq!(load(&dir, None, T0 + 180).len(), 3);
        assert!(load(&dir, Some("ssd"), 0).is_empty());
        let l = render(&load(&dir, None, 0)[0], "now");
        assert!(
            l.contains("Example Mouse") && l.contains("50 %  discharging"),
            "{l}"
        );
    }

    #[test]
    fn drive_errors_reported_once_per_rise() {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("state");
        let mut src = nothing(t.path());
        src.busctl = fake_busctl(t.path(), 0);
        let log = RefCell::new(Vec::new());
        let go = |at: u64, ok: bool| {
            let send = |a: &Alert| {
                log.borrow_mut().push(a.body.clone());
                ok
            };
            record(&mut None, &dir, &src, &[], at, &send).unwrap()
        };
        assert_eq!(go(T0, true), 2, "one line per drive");
        assert!(log.borrow().is_empty());
        fake_busctl(t.path(), 5);
        assert_eq!(go(T0 + 60, true), 0, "looked at every hour");
        assert_eq!(go(T0 + 3600, false), 1, "only the drive that changed");
        assert_eq!(go(T0 + 7200, true), 0, "sending retried, line not repeated");
        assert_eq!(go(T0 + 10800, true), 0);
        assert_eq!(log.borrow().len(), 2);
        assert!(log.borrow()[1].contains("5 new error(s), 5 in all"));
        fake_busctl(t.path(), 7);
        go(T0 + 14400, true);
        assert!(log.borrow()[2].contains("2 new error(s), 7 in all"));
        // Nothing moves: one line a day all the same.
        assert_eq!(go(T0 + 14400 + DAILY, true), 2);
        assert_eq!(log.borrow().len(), 3);
    }

    /// The alerts of one look at the drives, `last.json` read again (as after a restart).
    fn alerts(dir: &Path, src: &Sources, at: u64) -> Vec<String> {
        let log = RefCell::new(Vec::new());
        let send = |a: &Alert| {
            log.borrow_mut().push(format!("{}: {}", a.title, a.body));
            true
        };
        record(&mut None, dir, src, &[], at, &send).unwrap();
        log.into_inner()
    }

    #[test]
    fn pending_sectors_told_once_when_they_stay() {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("state");
        let mut src = nothing(t.path());
        src.busctl = fake_busctl(t.path(), 0);
        // They come and go: nothing to say, whatever the time that goes by.
        for i in 0..60 {
            fake_sata(t.path(), 0, i / 10 % 2, 0);
            assert!(alerts(&dir, &src, T0 + i * HOURLY).is_empty(), "hour {i}");
        }
        fake_sata(t.path(), 0, 0, 0);
        assert!(alerts(&dir, &src, T0 + 60 * HOURLY).is_empty());
        // They stay: once, after 24 h watched. A night off counts for two hours at most.
        fake_sata(t.path(), 0, 1, 0);
        let start = T0 + 100 * HOURLY;
        let hours = (0..=12).chain(24..60);
        let told: Vec<(u64, String)> = hours
            .flat_map(|h| {
                alerts(&dir, &src, start + h * HOURLY)
                    .into_iter()
                    .map(move |a| (h, a))
            })
            .collect();
        assert_eq!(told.len(), 1, "{told:?}");
        assert_eq!(told[0].0, 34, "12 h, 2 h for the night, 10 h");
        assert!(told[0].1.contains("1 sector(s) still pending"), "{told:?}");
    }

    #[test]
    fn sata_damage_told_at_once_and_not_again() {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("state");
        let mut src = nothing(t.path());
        src.busctl = fake_busctl(t.path(), 0);
        let mut at = T0;
        let mut look = |reallocated, pending, uncorrectable| {
            fake_sata(t.path(), reallocated, pending, uncorrectable);
            at += HOURLY;
            alerts(&dir, &src, at)
        };
        assert!(look(0, 1, 0).is_empty());
        let a = look(1, 0, 0);
        assert!(
            a.len() == 1 && a[0].contains("1 new error(s), 1 in all"),
            "{a:?}"
        );
        assert_eq!(look(1, 0, 1).len(), 1);
        // An uncorrectable sector that comes and goes was told.
        assert!(look(1, 0, 0).is_empty() && look(1, 0, 1).is_empty());
        assert_eq!(look(2, 0, 1).len(), 1);
        // Attributes that cannot be read: no alert, no line, nothing forgotten.
        let lines = load(&dir, Some("ssd"), 0).len();
        std::fs::remove_file(t.path().join("ata.json")).unwrap();
        assert!(alerts(&dir, &src, T0 + 8 * HOURLY).is_empty());
        assert_eq!(load(&dir, Some("ssd"), 0).len(), lines);
        fake_sata(t.path(), 2, 0, 1);
        assert!(alerts(&dir, &src, T0 + 9 * HOURLY).is_empty());
        assert_eq!(load(&dir, Some("ssd"), 0).len(), lines);
    }

    #[test]
    fn errors_that_counted_pending_sectors_are_counted_again() {
        let t = tempfile::tempdir().unwrap();
        let dir = t.path().join("state");
        let mut src = nothing(t.path());
        src.busctl = fake_busctl(t.path(), 0);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("last.json"),
            json!({"values": {"ssd:Example SATA": {"errors": 1, "hours": 1}},
                   "errors": {"Example SATA": 1, "Example NVMe": 0}})
            .to_string(),
        )
        .unwrap();
        fake_sata(t.path(), 0, 1, 0);
        assert!(alerts(&dir, &src, T0).is_empty());
        fake_sata(t.path(), 1, 0, 0);
        let a = alerts(&dir, &src, T0 + HOURLY);
        assert!(
            a.len() == 1 && a[0].contains("1 new error(s), 1 in all"),
            "{a:?}"
        );
    }

    #[test]
    fn told_once_when_nothing_can_be_written() {
        let t = tempfile::tempdir().unwrap();
        // A file where the folder should be: neither the lines nor last.json can be written.
        let dir = t.path().join("state");
        std::fs::write(&dir, "").unwrap();
        let mut src = nothing(t.path());
        src.busctl = fake_busctl(t.path(), 5);
        let sent = RefCell::new(0);
        let send = |_: &Alert| {
            *sent.borrow_mut() += 1;
            true
        };
        let mut memory = None;
        for i in 0..3 {
            assert!(record(&mut memory, &dir, &src, &[], T0 + i * HOURLY, &send).is_err());
        }
        assert_eq!(*sent.borrow(), 1);
        // Only the lines fail: last.json is saved, a daemon started again tells nothing either.
        std::fs::remove_file(&dir).unwrap();
        std::fs::create_dir(&dir).unwrap();
        std::fs::write(dir.join("history"), "").unwrap();
        assert!(record(&mut None, &dir, &src, &[], T0, &send).is_err());
        assert!(record(&mut None, &dir, &src, &[], T0 + HOURLY, &send).is_ok());
        assert_eq!(*sent.borrow(), 2);
    }

    #[test]
    fn temperatures_every_five_minutes_and_disk_every_hour() {
        let t = tempfile::tempdir().unwrap();
        let (dir, src) = (t.path().join("state"), nothing(t.path()));
        put(
            &src.hwmon,
            "hwmon0",
            &[("name", "k10temp"), ("temp1_input", "40000")],
        );
        let root = ["/".to_string()];
        let n: usize = (0..=10)
            .map(|i| record(&mut None, &dir, &src, &root, T0 + i * 60, &|_| true).unwrap())
            .sum();
        assert_eq!(n, 4, "3 temperatures, 1 disk");
        assert_eq!(load(&dir, Some("temp"), 0)[0]["cpu"], 40);
        // Clock put back: the records do not stop until the old time comes again.
        assert_eq!(
            record(&mut None, &dir, &src, &root, T0 - DAILY, &|_| true).unwrap(),
            2
        );
    }
}
