//! What the history records, read without root: batteries (peripherals included), SSD health
//! (UDisks2 over D-Bus, which reads SMART itself every ten minutes), temperatures.
//! Never a serial number: a drive or a peripheral is named by its model.

use crate::supply::{self, Status};
use serde_json::{json, Map, Value};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// Where to read; replaced as a whole by the tests.
#[derive(Debug, Clone)]
pub struct Sources {
    pub supply: PathBuf,
    pub hwmon: PathBuf,
    pub pci: PathBuf,
    pub busctl: OsString,
    pub nvidia_smi: OsString,
}

impl Sources {
    pub fn system() -> Self {
        Self {
            supply: supply::supply_dir(),
            hwmon: "/sys/class/hwmon".into(),
            pci: "/sys/bus/pci/devices".into(),
            busctl: "busctl".into(),
            nvidia_smi: "nvidia-smi".into(),
        }
    }
}

/// Output of a program, cut after 10 s (`timeout`): the alerts share the same loop and must not
/// wait behind a stuck service.
pub fn output(program: &OsString, args: &[&str]) -> Option<String> {
    let out = Command::new("timeout")
        .arg("10")
        .arg(program)
        .args(args)
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

fn read(dir: &Path, file: &str) -> Option<String> {
    let s = std::fs::read_to_string(dir.join(file)).ok()?;
    let s = s.trim();
    (!s.is_empty()).then(|| s.to_string())
}

fn subdirs(root: &Path) -> Vec<PathBuf> {
    let mut v: Vec<_> = std::fs::read_dir(root)
        .map(|rd| rd.flatten().map(|e| e.path()).collect())
        .unwrap_or_default();
    v.sort();
    v
}

fn wh(micro: f64) -> f64 {
    (micro / 1e4).round() / 100.0
}

#[derive(Debug, Clone, PartialEq)]
pub struct Reading {
    pub name: String,
    pub value: Map<String, Value>,
}

fn reading(name: String, v: Value) -> Reading {
    Reading {
        name,
        value: v.as_object().cloned().unwrap_or_default(),
    }
}

/// Every battery: `level`, `status` (absent when the peripheral does not say it, e.g. asleep),
/// `device` (true for a peripheral). The machine's own: `energy_wh` too.
pub fn batteries(root: &Path) -> Vec<Reading> {
    let mut out = Vec::new();
    let mut names = Vec::new();
    for d in subdirs(root) {
        if read(&d, "type").as_deref() != Some("Battery") {
            continue;
        }
        let device = read(&d, "scope").as_deref() == Some("Device");
        // Named before the level is read: without one for now, it keeps its number.
        let name = numbered(&names, &battery_name(&d, device));
        names.push(name.clone());
        let Some(level) = read(&d, "capacity").and_then(|c| c.parse::<u64>().ok()) else {
            continue;
        };
        let mut v = json!({"level": level.min(100), "device": device});
        let status = Status::parse(&read(&d, "status").unwrap_or_default());
        if status != Status::Unknown {
            v["status"] = status.label().into();
        }
        if !device {
            if let Some(e) = supply::energy_uwh(&d) {
                v["energy_wh"] = wh(e as f64).into();
            }
        }
        out.push(reading(name, v));
    }
    out
}

/// Two devices of the same model: numbered (a serial number is never kept).
fn numbered(taken: &[String], model: &str) -> String {
    let more = format!("{model} #");
    match taken
        .iter()
        .filter(|n| *n == model || n.starts_with(&more))
        .count()
    {
        0 => model.to_string(),
        n => format!("{more}{}", n + 1),
    }
}

fn battery_name(d: &Path, device: bool) -> String {
    let dir = d
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    // The machine's battery keeps its slot name (BAT0), as in `status`.
    if device {
        read(d, "model_name").unwrap_or(dir)
    } else {
        dir
    }
}

/// Wear of the machine's batteries: `full_wh` against `design_wh`, `cycles` if the battery counts.
pub fn wear(root: &Path) -> Vec<Reading> {
    let mut out = Vec::new();
    for d in subdirs(root) {
        if read(&d, "type").as_deref() != Some("Battery")
            || read(&d, "scope").as_deref() == Some("Device")
        {
            continue;
        }
        let n = |f: &str| read(&d, f).and_then(|s| s.parse::<f64>().ok());
        let pair = match (n("energy_full"), n("energy_full_design")) {
            (Some(f), Some(g)) => Some((f, g)),
            // µAh x design voltage: the present voltage moves, it would look like wear.
            _ => match (
                n("charge_full"),
                n("charge_full_design"),
                n("voltage_min_design"),
            ) {
                (Some(f), Some(g), Some(v)) => Some((f * v / 1e6, g * v / 1e6)),
                _ => None,
            },
        };
        let Some((full, design)) = pair else { continue };
        let mut v = json!({"full_wh": wh(full), "design_wh": wh(design)});
        if let Some(c) = n("cycle_count").filter(|c| *c > 0.0) {
            v["cycles"] = (c as u64).into();
        }
        out.push(reading(battery_name(&d, false), v));
    }
    out
}

/// Temperatures in °C: `cpu`, `gpu`, `ssd` (the hottest). Empty if nothing can be read.
pub fn temperatures(src: &Sources) -> Map<String, Value> {
    let mut out = Map::new();
    let mut keep = |k: &str, t: f64| {
        let t = t.round() as i64;
        if out.get(k).and_then(Value::as_i64).is_none_or(|o| t > o) {
            out.insert(k.into(), t.into());
        }
    };
    for d in subdirs(&src.hwmon) {
        let kind = match read(&d, "name").as_deref() {
            Some("coretemp" | "k10temp" | "zenpower") => "cpu",
            Some("amdgpu") => "gpu",
            Some("nvme" | "drivetemp") => "ssd",
            _ => continue,
        };
        // temp1: the whole package, the edge of the GPU, the composite of the drive.
        if let Some(t) = read(&d, "temp1_input").and_then(|s| s.parse::<f64>().ok()) {
            keep(kind, t / 1000.0);
        }
    }
    // NVIDIA has no hwmon. Asked only when awake: nvidia-smi would wake a laptop's sleeping GPU.
    let awake = subdirs(&src.pci).iter().any(|d| {
        read(d, "vendor").as_deref() == Some("0x10de")
            && read(d, "class").is_some_and(|c| c.starts_with("0x03"))
            && read(d, "power/runtime_status").as_deref() == Some("active")
    });
    if awake {
        let args = ["--query-gpu=temperature.gpu", "--format=csv,noheader"];
        for l in output(&src.nvidia_smi, &args).unwrap_or_default().lines() {
            if let Ok(t) = l.trim().parse::<f64>() {
                keep("gpu", t);
            }
        }
    }
    out
}

/// `{"type": …, "data": X}` of busctl to X.
fn data<'a>(v: &'a Value, key: &str) -> Option<&'a Value> {
    v.get(key)?.get("data")
}

/// Value of a SMART attribute in the answer of `SmartGetAttributes` for a SATA drive:
/// `(id, name, flags, value, worst, threshold, pretty, unit, more)`.
fn ata_attribute(answer: &Value, id: u64) -> Option<u64> {
    answer
        .pointer("/data/0")?
        .as_array()?
        .iter()
        .find(|a| a[0] == id)?[6]
        .as_u64()
}

/// Health of the internal drives. NVMe: `errors` (media errors), `spare` and `spare_min` (% of
/// spare blocks left, and the maker's floor), `wear` (% of the rated life), `written_tb`. SATA:
/// `errors` (sectors reallocated or that cannot be corrected: they stay) and `pending` (sectors
/// waiting for a verdict: some models raise it and take it back by themselves). Both: `hours`,
/// `firmware`, `failing` (the drive says so itself).
pub fn drives(src: &Sources) -> Vec<Reading> {
    const DEST: &str = "org.freedesktop.UDisks2";
    const NVME: &str = "org.freedesktop.UDisks2.NVMe.Controller";
    const ATA: &str = "org.freedesktop.UDisks2.Drive.Ata";
    let call = |args: &[&str]| -> Option<Value> {
        let all = [&["--system", "--json=short", "call", DEST][..], args].concat();
        serde_json::from_str(&output(&src.busctl, &all)?).ok()
    };
    let Some(objects) = call(&[
        "/org/freedesktop/UDisks2",
        "org.freedesktop.DBus.ObjectManager",
        "GetManagedObjects",
    ]) else {
        return Vec::new();
    };
    let mut out: Vec<Reading> = Vec::new();
    let Some(objects) = objects.pointer("/data/0").and_then(Value::as_object) else {
        return out;
    };
    for (path, o) in objects {
        let Some(drive) = o.get("org.freedesktop.UDisks2.Drive") else {
            continue;
        };
        let mut v = Map::new();
        if let Some(ctrl) = o.get(NVME) {
            let Some(a) = call(&[path.as_str(), NVME, "SmartGetAttributes", "a{sv}", "0"]) else {
                continue;
            };
            let Some(a) = a.pointer("/data/0") else {
                continue;
            };
            for (from, to) in [
                ("media_errors", "errors"),
                ("avail_spare", "spare"),
                ("spare_thresh", "spare_min"),
                ("percent_used", "wear"),
            ] {
                if let Some(x) = data(a, from) {
                    v.insert(to.into(), x.clone());
                }
            }
            if let Some(w) = data(a, "total_data_written").and_then(Value::as_f64) {
                v.insert("written_tb".into(), ((w / 1e10).round() / 100.0).into());
            }
            if let Some(h) = data(ctrl, "SmartPowerOnHours") {
                v.insert("hours".into(), h.clone());
            }
            let warned = data(ctrl, "SmartCriticalWarning")
                .and_then(Value::as_array)
                .is_some_and(|w| !w.is_empty());
            v.insert("failing".into(), warned.into());
        } else if let Some(ata) = o.get(ATA) {
            // Never read yet, or no SMART: the counters are zeros that mean nothing.
            if data(ata, "SmartUpdated")
                .and_then(Value::as_u64)
                .unwrap_or(0)
                == 0
            {
                continue;
            }
            // Never `SmartNumBadSectors`, even when this fails: it counts the pending sectors too.
            let a = call(&[
                path.as_str(),
                ATA,
                "SmartGetAttributes",
                "a{sv}",
                "1",
                "nowakeup",
                "b",
                "true",
            ]);
            let sectors = |id: u64| ata_attribute(a.as_ref()?, id);
            if let Some(n) = [sectors(5), sectors(198)]
                .into_iter()
                .flatten()
                .reduce(|x, y| x + y)
            {
                v.insert("errors".into(), n.into());
            }
            if let Some(n) = sectors(197) {
                v.insert("pending".into(), n.into());
            }
            if let Some(s) = data(ata, "SmartPowerOnSeconds").and_then(Value::as_u64) {
                v.insert("hours".into(), (s / 3600).into());
            }
            let failing = data(ata, "SmartFailing") == Some(&Value::Bool(true));
            v.insert("failing".into(), failing.into());
        } else {
            continue;
        }
        if let Some(f) = data(drive, "Revision") {
            v.insert("firmware".into(), f.clone());
        }
        let model = data(drive, "Model")
            .and_then(Value::as_str)
            .unwrap_or("drive");
        let taken: Vec<String> = out.iter().map(|r| r.name.clone()).collect();
        let name = numbered(&taken, model);
        out.push(Reading { name, value: v });
    }
    out
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use crate::supply::tests::put;
    use std::fs;
    use std::os::unix::fs::PermissionsExt;

    pub fn script(path: &Path, body: &str) -> OsString {
        fs::write(path, format!("#!/bin/sh\n{body}\n")).unwrap();
        fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
        path.into()
    }

    /// Nothing real: empty folders, programs that fail.
    pub fn nothing(dir: &Path) -> Sources {
        Sources {
            supply: dir.join("ps"),
            hwmon: dir.join("hwmon"),
            pci: dir.join("pci"),
            busctl: "false".into(),
            nvidia_smi: "false".into(),
        }
    }

    /// busctl with an NVMe drive (`errors` media errors), a SATA drive and one without SMART.
    pub fn fake_busctl(dir: &Path, errors: u64) -> OsString {
        let p = |v: Value| json!({"type": "x", "data": v});
        let drive = |m: &str| json!({"Model": p(m.into()), "Revision": p("FW1".into())});
        let objects = json!({"data": [{
            "/drives/nvme_SERIAL1": {
                "org.freedesktop.UDisks2.Drive": drive("Example NVMe"),
                "org.freedesktop.UDisks2.NVMe.Controller": {
                    "SmartPowerOnHours": p(100.into()), "SmartCriticalWarning": p(json!([]))}},
            "/drives/sata_SERIAL2": {
                "org.freedesktop.UDisks2.Drive": drive("Example SATA"),
                "org.freedesktop.UDisks2.Drive.Ata": {
                    "SmartUpdated": p(1.into()), "SmartNumBadSectors": p(9.into()),
                    "SmartPowerOnSeconds": p(7200.into()), "SmartFailing": p(false.into())}},
            "/drives/usb_SERIAL3": {
                "org.freedesktop.UDisks2.Drive": drive("Example USB"),
                "org.freedesktop.UDisks2.Drive.Ata": {"SmartUpdated": p(0.into())}},
        }]});
        let smart = json!({"data": [{
            "avail_spare": p(90.into()), "spare_thresh": p(10.into()), "percent_used": p(7.into()),
            "media_errors": p(errors.into()), "total_data_written": p(58_917_017_088_000u64.into())}]});
        fs::write(dir.join("objects.json"), objects.to_string()).unwrap();
        fs::write(dir.join("smart.json"), smart.to_string()).unwrap();
        fake_sata(dir, 0, 0, 0);
        let d = dir.display();
        script(
            &dir.join("busctl"),
            &format!("case \"$*\" in *GetManagedObjects*) cat '{d}/objects.json';; *Drive.Ata\\ SmartGetAttributes*) cat '{d}/ata.json';; *SmartGetAttributes*) cat '{d}/smart.json';; esac"),
        )
    }

    /// What the SATA drive of `fake_busctl` answers from now on.
    pub fn fake_sata(dir: &Path, reallocated: u64, pending: u64, uncorrectable: u64) {
        let a = |id: u64, n: u64| json!([id, "name", 50, 100, 100, 0, n, 3, {}]);
        let all = json!({"data": [[
            a(5, reallocated), a(9, 2), a(197, pending), a(198, uncorrectable)]]});
        fs::write(dir.join("ata.json"), all.to_string()).unwrap();
    }

    #[test]
    fn batteries_and_wear() {
        let t = tempfile::tempdir().unwrap();
        put(t.path(), "AC", &[("type", "Mains"), ("online", "1")]);
        put(
            t.path(),
            "BAT0",
            &[
                ("type", "Battery"),
                ("capacity", "80"),
                ("status", "Discharging"),
                ("charge_now", "3000000"),
                ("voltage_now", "12000000"),
                ("charge_full", "4000000"),
                ("charge_full_design", "5000000"),
                ("voltage_min_design", "11000000"),
                ("cycle_count", "120"),
            ],
        );
        put(
            t.path(),
            "hidpp_battery_0",
            &[
                ("type", "Battery"),
                ("scope", "Device"),
                ("model_name", "Example Mouse"),
                ("capacity", "19"),
                ("status", "Unknown"),
            ],
        );
        let b = batteries(t.path());
        assert_eq!(b.len(), 2);
        assert_eq!(b[0].name, "BAT0");
        assert_eq!(b[0].value["energy_wh"], 36.0);
        assert_eq!(b[0].value["status"], "discharging");
        assert_eq!(b[1].name, "Example Mouse");
        assert_eq!(b[1].value["level"], 19);
        assert!(!b[1].value.contains_key("status"));
        // Another of the same model: a name of its own, that does not depend on the level.
        let twin = [
            ("type", "Battery"),
            ("scope", "Device"),
            ("model_name", "Example Mouse"),
        ];
        put(t.path(), "hidpp_battery_1", &twin);
        put(
            t.path(),
            "hidpp_battery_2",
            &[&twin[..], &[("capacity", "60")]].concat(),
        );
        let names: Vec<_> = batteries(t.path()).into_iter().map(|r| r.name).collect();
        assert_eq!(names, ["BAT0", "Example Mouse", "Example Mouse #3"]);
        let w = wear(t.path());
        assert_eq!(w.len(), 1);
        assert_eq!(w[0].value["full_wh"], 44.0);
        assert_eq!(w[0].value["design_wh"], 55.0);
        assert_eq!(w[0].value["cycles"], 120);
    }

    #[test]
    fn hottest_of_each_kind_and_sleeping_gpu_left_alone() {
        let t = tempfile::tempdir().unwrap();
        let mut src = nothing(t.path());
        put(
            &src.hwmon,
            "hwmon0",
            &[("name", "coretemp"), ("temp1_input", "51400")],
        );
        put(
            &src.hwmon,
            "hwmon1",
            &[("name", "nvme"), ("temp1_input", "36850")],
        );
        put(
            &src.hwmon,
            "hwmon2",
            &[("name", "nvme"), ("temp1_input", "43850")],
        );
        put(
            &src.hwmon,
            "hwmon3",
            &[("name", "other"), ("temp1_input", "99000")],
        );
        put(
            &src.pci,
            "gpu",
            &[("vendor", "0x10de"), ("class", "0x030000")],
        );
        put(&src.pci, "gpu/power", &[("runtime_status", "suspended")]);
        src.nvidia_smi = script(&t.path().join("smi"), "echo 50");
        let v = Value::Object(temperatures(&src));
        assert_eq!(v, json!({"cpu": 51, "ssd": 44}));
        put(&src.pci, "gpu/power", &[("runtime_status", "active")]);
        assert_eq!(temperatures(&src)["gpu"], 50);
    }

    #[test]
    fn drives_without_serial_numbers() {
        let t = tempfile::tempdir().unwrap();
        let mut src = nothing(t.path());
        assert!(drives(&src).is_empty(), "no UDisks2");
        src.busctl = fake_busctl(t.path(), 3);
        let d = drives(&src);
        assert_eq!(d.len(), 2, "{d:?}");
        assert_eq!(d[0].name, "Example NVMe");
        assert_eq!(
            Value::Object(d[0].value.clone()),
            json!({"errors": 3, "spare": 90, "spare_min": 10, "wear": 7, "written_tb": 58.92,
                   "hours": 100, "failing": false, "firmware": "FW1"})
        );
        fake_sata(t.path(), 2, 4, 1);
        assert_eq!(
            Value::Object(drives(&src)[1].value.clone()),
            json!({"errors": 3, "pending": 4, "hours": 2, "failing": false, "firmware": "FW1"})
        );
        fs::remove_file(t.path().join("ata.json")).unwrap();
        let blind = &drives(&src)[1].value;
        assert!(!blind.contains_key("errors") && !blind.contains_key("pending"));
        assert_eq!(blind["hours"], 2);
        assert!(!format!("{d:?}").contains("SERIAL"));
    }
}
