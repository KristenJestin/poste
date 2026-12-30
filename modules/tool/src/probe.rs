//! Probes: a source read, facts drawn from it, the first state rule that matches. Read only.
//!
//! `watch` writes, for the probes that are due, their state (`~/.local/state/poste/tool/probes/`)
//! and their island tile (`~/.local/state/poste/tiles/`, docs/tiles-format.md), and notifies
//! the state changes listed in `notify_on`.

use crate::proc;
use crate::run;
use crate::spec::{self, Cond, Probe, Tool};
use crate::template::{self, Ctx};
use anyhow::{bail, Context, Result};
use poste_core::env::Env;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

/// What a source gave.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Facts {
    pub fields: BTreeMap<String, String>,
    /// Time of the event (seconds since 1970).
    pub time: Option<i64>,
    pub exit: Option<i32>,
    pub status: Option<u16>,
    /// Nothing found: no file, no matching line, no answer.
    pub missing: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Reading {
    pub state: String,
    pub label: String,
    pub ok: bool,
    /// `ok`, `warn` or `error`.
    pub level: &'static str,
    /// Seconds since the event (of the source named by `age` with several sources).
    pub age: Option<u64>,
    /// The facts of each source (`""` for a single `source`).
    pub facts: BTreeMap<String, Facts>,
}

fn now() -> i64 {
    poste_core::time::now_secs() as i64
}

/// Reads a probe now: each of its sources.
pub fn read(env: &Env, tool: &Tool, p: &Probe) -> Result<Reading> {
    let mut facts = BTreeMap::new();
    for (name, src, time) in p.all_sources() {
        let f = gather(env, tool, src, time).with_context(|| {
            let at = if name.is_empty() {
                String::new()
            } else {
                format!(" (source {name})")
            };
            format!("probe {}.{}{at}", tool.name, p.name)
        })?;
        facts.insert(name.to_string(), f);
    }
    Ok(classify(p, facts, now()))
}

/// The state of a probe given the facts of its sources (`""` for a single `source`).
pub fn classify(p: &Probe, facts: BTreeMap<String, Facts>, now: i64) -> Reading {
    let age_of = |f: &Facts| f.time.map(|t| (now - t).max(0) as u64);
    // With several sources, a condition names its source (`link.age_under`).
    let cond = |k: &str, c: &Cond| match p.split_key(k) {
        Some((s, key)) => {
            let kind = p.source_named(s).and_then(|x| x.kind().ok()).unwrap_or("");
            facts
                .get(s)
                .is_some_and(|f| holds(kind, key, c, f, age_of(f)))
        }
        None => false,
    };
    let age = match &p.source {
        Some(_) => facts.get("").and_then(age_of),
        None => p.age.as_ref().and_then(|n| facts.get(n)).and_then(age_of),
    };
    let state = p
        .states
        .iter()
        .find(|r| r.when.iter().all(|(k, c)| cond(k, c)))
        .map(|r| r.name.clone())
        .unwrap_or_else(|| p.default.clone());
    let ok = p.ok.contains(&state);
    let level = if ok {
        "ok"
    } else if p.warn.contains(&state) {
        "warn"
    } else {
        "error"
    };
    Reading {
        label: p.label(&state).to_string(),
        state,
        ok,
        level,
        age,
        facts,
    }
}

fn holds(kind: &str, key: &str, c: &Cond, f: &Facts, age: Option<u64>) -> bool {
    let fact = if spec::is_fact(kind, key) { key } else { "" };
    match fact {
        "age_over" | "age_under" => {
            let (Cond::Str(d), Some(age)) = (c, age) else {
                return false;
            };
            let Ok(limit) = spec::duration(d) else {
                return false;
            };
            if key == "age_over" {
                age > limit
            } else {
                age < limit
            }
        }
        "missing" => matches!(c, Cond::Bool(b) if *b == f.missing),
        "exit" => matches!((c, f.exit), (Cond::Int(i), Some(e)) if *i == i64::from(e)),
        "status" => matches!((c, f.status), (Cond::Int(i), Some(s)) if *i == i64::from(s)),
        _ => {
            let Some(v) = f.fields.get(key) else {
                return false;
            };
            match c {
                Cond::Str(s) => v == s,
                Cond::Int(i) => v.trim().parse::<i64>().ok() == Some(*i),
                Cond::Bool(b) => v == if *b { "true" } else { "false" },
                Cond::List(l) => l.contains(v),
                Cond::Test(t) => {
                    if let Some(re) = &t.matches {
                        match regex::Regex::new(re) {
                            Ok(re) if re.is_match(v) => {}
                            _ => return false,
                        }
                    }
                    if t.over.is_some() || t.under.is_some() {
                        let Ok(n) = v.trim().parse::<f64>() else {
                            return false;
                        };
                        if t.over.is_some_and(|o| n <= o) || t.under.is_some_and(|u| n >= u) {
                            return false;
                        }
                    }
                    true
                }
            }
        }
    }
}

fn gather(env: &Env, tool: &Tool, src: &spec::Source, time: Option<&String>) -> Result<Facts> {
    let lookup = |entry: &str| -> Result<String> {
        proc::secret_lookup(entry)?
            .with_context(|| format!("secret {entry} missing: poste tool login {}", tool.name))
    };
    let mut ctx = Ctx::new(&tool.secrets, Some(&lookup));
    for (k, v) in &tool.vars {
        ctx.set_str(k, v);
    }
    let re = src
        .matches
        .as_deref()
        .map(regex::Regex::new)
        .transpose()
        .context("invalid match")?;
    let mut facts = Facts::default();
    match src.kind()? {
        "log" | "file" => {
            let path = env.expand(&ctx.expand(src.log.as_ref().or(src.file.as_ref()).unwrap())?);
            let files = candidates(&path);
            let Some(first) = files.first() else {
                facts.missing = true;
                return Ok(facts);
            };
            let mtime_of = |p: &Path| {
                std::fs::metadata(p)
                    .and_then(|m| m.modified())
                    .ok()
                    .and_then(|m| m.duration_since(UNIX_EPOCH).ok())
                    .map(|d| d.as_secs() as i64)
            };
            let mut mtime = mtime_of(first);
            let found = if src.log.is_some() {
                // Each file read back to its start before the older one: a line written once
                // (a state that only changes now and then) is found under megabytes of others.
                let mut hit = None;
                let mut budget = MAX_SCAN;
                for f in files.iter().take(MAX_ROTATED) {
                    match last_match_back(f, re.as_ref(), &mut budget)? {
                        Back::Found(fields) => {
                            mtime = mtime_of(f);
                            hit = Some(fields);
                            break;
                        }
                        Back::None => {}
                        // An older file would only give an older line than the unread part.
                        Back::OutOfBudget => break,
                    }
                }
                hit
            } else {
                let text = run::read_tail(first, 1 << 20)?;
                Some(match &re {
                    Some(re) => match re.captures_iter(&text).last() {
                        Some(c) => captures(re, &c),
                        None => {
                            facts.missing = true;
                            BTreeMap::new()
                        }
                    },
                    None => BTreeMap::new(),
                })
            };
            match found {
                Some(fields) => facts.fields = fields,
                None => facts.missing = true,
            }
            facts.time = mtime;
        }
        "journal" => {
            let unit = ctx.expand(src.journal.as_ref().unwrap())?;
            let mut c = std::process::Command::new("journalctl");
            if src.user {
                c.arg("--user");
            }
            c.args([
                "-u",
                &unit,
                "-n",
                "500",
                "-o",
                "short-unix",
                "--no-pager",
                "-q",
            ]);
            let out = proc::run(&mut c, None, Duration::from_secs(10))?;
            let text = out.stdout_text();
            // Each line starts with its time: `1700000000.123456 host process[pid]: message`.
            let mut hit = None;
            for line in text.lines().rev() {
                let (t, msg) = line.split_once(' ').unwrap_or(("", line));
                let fields = match &re {
                    Some(re) => re.captures(msg).map(|c| captures(re, &c)),
                    None if !msg.trim().is_empty() => Some(BTreeMap::new()),
                    None => None,
                };
                if let Some(f) = fields {
                    hit = Some((t.split('.').next().and_then(|s| s.parse::<i64>().ok()), f));
                    break;
                }
            }
            match hit {
                Some((t, f)) => {
                    facts.time = t;
                    facts.fields = f;
                }
                None => facts.missing = true,
            }
        }
        "exec" => {
            let argv = src
                .exec
                .as_ref()
                .unwrap()
                .iter()
                .map(|a| ctx.expand(a))
                .collect::<Result<Vec<_>>>()?;
            let Some((prog, rest)) = argv.split_first() else {
                bail!("exec: empty command");
            };
            let out = proc::run(
                std::process::Command::new(prog).args(rest),
                None,
                Duration::from_secs(10),
            )?;
            facts.exit = out.code;
            let text = out.stdout_text();
            if src.pick.is_empty() {
                match last_line(&text, re.as_ref()) {
                    Some(f) => facts.fields = f,
                    None => facts.missing = true,
                }
            } else {
                let v: Value = serde_json::from_str(text.trim()).unwrap_or(Value::Null);
                facts.fields = picks(&v, &src.pick)?;
                facts.missing = v.is_null();
            }
        }
        "http" => {
            let h = src.http.as_ref().unwrap();
            let req = run::http_request(env, &mut ctx, tool, h, Duration::from_secs(10))?;
            match proc::http(&req) {
                Ok(resp) => {
                    facts.status = Some(resp.status);
                    let v: Value = serde_json::from_str(&resp.body).unwrap_or(Value::Null);
                    facts.fields = picks(&v, &src.pick)?;
                    if let Some(re) = &re {
                        if let Some(c) = re.captures(&resp.body) {
                            facts.fields.extend(captures(re, &c));
                        }
                    }
                }
                Err(_) => facts.missing = true,
            }
        }
        other => bail!("unknown source {other}"),
    }
    if let Some(field) = time {
        facts.time = facts.fields.get(field).and_then(|t| parse_time(t));
    }
    Ok(facts)
}

fn picks(v: &Value, pick: &BTreeMap<String, String>) -> Result<BTreeMap<String, String>> {
    let mut out = BTreeMap::new();
    for (name, path) in pick {
        let x = template::pick(v, path)?;
        if !x.is_null() {
            out.insert(name.clone(), template::text(&x));
        }
    }
    Ok(out)
}

fn captures(re: &regex::Regex, c: &regex::Captures) -> BTreeMap<String, String> {
    re.capture_names()
        .flatten()
        .filter_map(|n| c.name(n).map(|m| (n.to_string(), m.as_str().to_string())))
        .collect()
}

/// The last line matching `re` (or the last non-empty line), with its named groups.
fn last_line(text: &str, re: Option<&regex::Regex>) -> Option<BTreeMap<String, String>> {
    for line in text.lines().rev() {
        match re {
            Some(re) => {
                if let Some(c) = re.captures(line) {
                    return Some(captures(re, &c));
                }
            }
            None if !line.trim().is_empty() => return Some(BTreeMap::new()),
            None => {}
        }
    }
    None
}

/// How many files of a rotated log are read, newest first, to find a matching line.
const MAX_ROTATED: usize = 5;

/// How many bytes of a log, all files together, are read back to find a matching line.
const MAX_SCAN: u64 = 64 << 20;

/// The size of the blocks a log is read back in.
const BLOCK: u64 = 1 << 20;

enum Back {
    Found(BTreeMap<String, String>),
    /// The whole file was read: no line matches.
    None,
    /// The budget ran out before the file's start.
    OutOfBudget,
}

/// The last line of a file matching `re` (or the last non-empty line), read from the end in
/// blocks, taking what it reads from `budget`.
fn last_match_back(path: &Path, re: Option<&regex::Regex>, budget: &mut u64) -> Result<Back> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(path).with_context(|| format!("reading {}", path.display()))?;
    let mut pos = f.metadata()?.len();
    // The start of a line cut by a block's edge, kept for the next (earlier) block.
    let mut carry: Vec<u8> = Vec::new();
    loop {
        if pos == 0 {
            // The file's first line, whole.
            let text = String::from_utf8_lossy(&carry);
            return Ok(match last_line(&text, re) {
                Some(fields) => Back::Found(fields),
                None => Back::None,
            });
        }
        if *budget == 0 {
            return Ok(Back::OutOfBudget);
        }
        let n = BLOCK.min(pos).min(*budget);
        *budget -= n;
        pos -= n;
        f.seek(SeekFrom::Start(pos))?;
        let mut buf = vec![0; n as usize];
        f.read_exact(&mut buf)?;
        buf.extend_from_slice(&carry);
        // Before the first newline: a line whose start is in the earlier block.
        let cut = if pos == 0 {
            0
        } else {
            match buf.iter().position(|&b| b == b'\n') {
                Some(i) => i + 1,
                None => {
                    carry = buf;
                    continue;
                }
            }
        };
        if let Some(fields) = last_line(&String::from_utf8_lossy(&buf[cut..]), re) {
            return Ok(Back::Found(fields));
        }
        if pos == 0 {
            return Ok(Back::None);
        }
        buf.truncate(cut);
        carry = buf;
    }
}

/// The path, or with a `*` in its file name, the files that match, newest first (compressed
/// ones left out: they cannot be read as text).
fn candidates(path: &Path) -> Vec<PathBuf> {
    let Some(name) = path.file_name().map(|n| n.to_string_lossy().into_owned()) else {
        return Vec::new();
    };
    if !name.contains('*') {
        return if path.is_file() {
            vec![path.to_path_buf()]
        } else {
            Vec::new()
        };
    }
    let (Some((pre, post)), Some(dir)) = (name.split_once('*'), path.parent()) else {
        return Vec::new();
    };
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut found: Vec<(Option<std::time::SystemTime>, PathBuf)> = rd
        .flatten()
        .filter(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.len() >= pre.len() + post.len()
                && n.starts_with(pre)
                && n.ends_with(post)
                && ![".gz", ".xz", ".zst", ".bz2"]
                    .iter()
                    .any(|z| n.ends_with(z))
        })
        .filter_map(|e| {
            let m = e.metadata().ok()?;
            m.is_file().then(|| (m.modified().ok(), e.path()))
        })
        .collect();
    found.sort_by_key(|f| std::cmp::Reverse(f.0));
    found.into_iter().map(|(_, p)| p).collect()
}

/// A time in a log: seconds or milliseconds since 1970, RFC 3339 (`Z` or an offset), or a local
/// `YYYY-MM-DD HH:MM:SS` (`T` or space, `/` or `-`, fraction ignored).
pub fn parse_time(s: &str) -> Option<i64> {
    let s = s.trim();
    if !s.is_empty() && s.chars().all(|c| c.is_ascii_digit()) {
        let n: i64 = s.parse().ok()?;
        return Some(if s.len() >= 13 { n / 1000 } else { n });
    }
    let b = s.as_bytes();
    if b.len() < 19 {
        return None;
    }
    let num = |a: usize, z: usize| s.get(a..z)?.parse::<i64>().ok();
    let (y, mo, d, h, mi, se) = (
        num(0, 4)?,
        num(5, 7)?,
        num(8, 10)?,
        num(11, 13)?,
        num(14, 16)?,
        num(17, 19)?,
    );
    if !matches!(b[4], b'-' | b'/') || b[7] != b[4] || !matches!(b[10], b'T' | b' ') {
        return None;
    }
    let mut rest = &s[19..];
    if let Some(r) = rest.strip_prefix(['.', ',']) {
        rest = r.trim_start_matches(|c: char| c.is_ascii_digit());
    }
    let rest = rest.trim();
    let offset = if rest.is_empty() {
        None
    } else if rest == "Z" || rest == "z" {
        Some(0)
    } else {
        let sign = match rest.as_bytes()[0] {
            b'+' => 1,
            b'-' => -1,
            _ => return None,
        };
        let digits: String = rest[1..].chars().filter(|c| c.is_ascii_digit()).collect();
        if digits.len() != 4 {
            return None;
        }
        let oh: i64 = digits[..2].parse().ok()?;
        let om: i64 = digits[2..].parse().ok()?;
        Some(sign * (oh * 3600 + om * 60))
    };
    match offset {
        Some(off) => Some(
            poste_core::time::days_from_civil(y, mo, d) * 86_400 + h * 3600 + mi * 60 + se - off,
        ),
        None => local(y, mo, d, h, mi, se),
    }
}

fn local(y: i64, mo: i64, d: i64, h: i64, mi: i64, s: i64) -> Option<i64> {
    // SAFETY: mktime reads and normalises a tm we own; the TZ comes from the environment.
    unsafe {
        let mut tm: libc::tm = std::mem::zeroed();
        tm.tm_year = (y - 1900) as i32;
        tm.tm_mon = (mo - 1) as i32;
        tm.tm_mday = d as i32;
        tm.tm_hour = h as i32;
        tm.tm_min = mi as i32;
        tm.tm_sec = s as i32;
        tm.tm_isdst = -1;
        let t = libc::mktime(&mut tm);
        (t != -1).then_some(t)
    }
}

/// `12 s`, `3 min`, `2 h`, `4 d`.
pub fn age_text(age: u64) -> String {
    match age {
        0..=59 => format!("{age} s"),
        60..=3599 => format!("{} min", age / 60),
        3600..=86_399 => format!("{} h", age / 3600),
        _ => format!("{} d", age / 86_400),
    }
}

/// The tile's second line.
pub fn detail(p: &Probe, r: &Reading) -> String {
    let template = p
        .tile
        .as_ref()
        .and_then(|t| t.detail.clone())
        .unwrap_or_else(|| "{state} · {age}".into());
    let empty = BTreeMap::new();
    let mut ctx = Ctx::new(&empty, None);
    // One source: its fields as they are; several: `<source>.<field>` and `<source>.age`.
    for (source, f) in &r.facts {
        let prefix = if source.is_empty() {
            String::new()
        } else {
            format!("{source}.")
        };
        for (k, v) in &f.fields {
            ctx.set_str(&format!("{prefix}{k}"), v);
        }
        if !source.is_empty() {
            let age = f.time.map(|t| age_text((now() - t).max(0) as u64));
            ctx.set_str(&format!("{source}.age"), &age.unwrap_or_default());
        }
    }
    ctx.set_str("state", &r.label);
    ctx.set_str("age", &r.age.map(age_text).unwrap_or_default());
    let text = ctx.expand(&template).unwrap_or_else(|_| r.label.clone());
    let parts: Vec<&str> = text
        .split(" · ")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    parts.join(" · ")
}

/// The JSON a probe gives (`poste tool probe --json`, MCP): never its fields, which come from
/// logs and may hold anything.
pub fn summary(tool: &Tool, p: &Probe, r: &Reading) -> Value {
    json!({
        "tool": tool.name,
        "probe": p.name,
        "state": r.state,
        "label": r.label,
        "ok": r.ok,
        "level": r.level,
        "age": r.age,
    })
}

/// The last state the timer wrote: its label, and the event's age now.
pub fn last(env: &Env, tool: &Tool, p: &Probe) -> Option<(String, Option<u64>)> {
    let file = states_dir(env).join(format!("{}.{}.json", tool.name, p.name));
    let v: Value = serde_json::from_str(&std::fs::read_to_string(file).ok()?).ok()?;
    let label = v.get("label")?.as_str()?.to_string();
    let updated = v.get("updated").and_then(Value::as_i64).unwrap_or(0);
    let age = v
        .get("age")
        .and_then(Value::as_u64)
        .map(|a| a + (now() - updated).max(0) as u64);
    Some((label, age))
}

pub fn tiles_dir(env: &Env) -> PathBuf {
    env.state_dir().join("tiles")
}

fn states_dir(env: &Env) -> PathBuf {
    env.state_dir().join("tool/probes")
}

fn write_atomic(path: &Path, text: &str) -> Result<()> {
    if let Some(d) = path.parent() {
        std::fs::create_dir_all(d)?;
    }
    let tmp = path.with_extension("tmp");
    std::fs::write(&tmp, text)?;
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// Runs the probes with `watch` that are due (all of them with `force`), writes their state and
/// tile, notifies changes, and removes the tiles of probes that are gone. Errors are per probe.
pub fn watch(env: &Env, tools: &[Tool], force: bool) -> Vec<String> {
    let mut errors = Vec::new();
    let mut tiles: Vec<String> = Vec::new();
    let t_now = now();
    for tool in tools {
        for p in &tool.probe {
            let Some(every) = p.watch.as_deref() else {
                continue;
            };
            let every = spec::duration(every).unwrap_or(60);
            let id = format!("tool.{}.{}", tool.name, p.name);
            if p.tile.is_some() {
                tiles.push(id.clone());
            }
            let state_file = states_dir(env).join(format!("{}.{}.json", tool.name, p.name));
            let prev: Option<Value> = std::fs::read_to_string(&state_file)
                .ok()
                .and_then(|t| serde_json::from_str(&t).ok());
            let updated = prev
                .as_ref()
                .and_then(|v| v.get("updated"))
                .and_then(Value::as_i64)
                .unwrap_or(0);
            // A little slack so a 30 s timer runs a 30 s probe each time.
            if !force && t_now - updated + 3 < every as i64 {
                continue;
            }
            let reading = match read(env, tool, p) {
                Ok(r) => r,
                Err(e) => {
                    errors.push(format!("{e:#}"));
                    let mut r = classify(p, BTreeMap::new(), t_now);
                    r.state = "error".into();
                    r.label = "Error".into();
                    r.ok = false;
                    r.level = "error";
                    r.age = None;
                    r
                }
            };
            let prev_state = prev
                .as_ref()
                .and_then(|v| v.get("state"))
                .and_then(Value::as_str)
                .map(str::to_string);
            let since = match (&prev_state, prev.as_ref().and_then(|v| v.get("since"))) {
                (Some(s), Some(t)) if *s == reading.state => t.as_i64().unwrap_or(t_now),
                _ => t_now,
            };
            // A state is told once, when it has lasted long enough. The first reading of a probe
            // tells nothing (there is no change), and a state file written before `told` existed
            // counts as told.
            let same = prev_state.as_deref() == Some(&reading.state);
            let mut told = match (&prev_state, prev.as_ref().and_then(|v| v.get("told"))) {
                (None, _) => true,
                (Some(_), t) if same => t.and_then(Value::as_bool).unwrap_or(true),
                _ => false,
            };
            let wait = p
                .notify_after
                .as_deref()
                .and_then(|d| spec::duration(d).ok())
                .unwrap_or(0);
            if !told && p.notify_on.contains(&reading.state) && t_now - since >= wait as i64 {
                told = true;
                let title = p
                    .tile
                    .as_ref()
                    .map(|t| t.label.clone())
                    .unwrap_or_else(|| format!("{} {}", tool.name, p.name));
                proc::notify(&title, &reading.label);
            }
            let state = json!({
                "state": reading.state,
                "label": reading.label,
                "ok": reading.ok,
                "since": since,
                "told": told,
                "updated": t_now,
                "age": reading.age,
            });
            if let Err(e) = write_atomic(&state_file, &state.to_string()) {
                errors.push(format!("{}: {e:#}", state_file.display()));
            }
            if let Some(tile) = &p.tile {
                let lit = match &tile.lit {
                    Some(l) => l.contains(&reading.state),
                    None => reading.ok,
                };
                let doc = json!({
                    "id": id,
                    "label": tile.label,
                    "glyph": tile.glyph,
                    "detail": detail(p, &reading),
                    "lit": lit,
                    "level": reading.level,
                    "icon": tile.icon.as_deref()
                        .and_then(|i| spec::tile_icon(&tool.dir, i).ok())
                        .map(|f| f.to_string_lossy().into_owned()),
                    "updated": t_now,
                    "staleAfter": (every * 3).max(90),
                    "action": match tile.open.as_deref().filter(|d| spec::valid_desktop(d)) {
                        Some(d) => json!({ "type": "app", "desktop": d }),
                        None => json!({ "type": "launcher", "extension": "tool" }),
                    },
                });
                let file = tiles_dir(env).join(format!("{id}.json"));
                if let Err(e) = write_atomic(&file, &doc.to_string()) {
                    errors.push(format!("{}: {e:#}", file.display()));
                }
            }
        }
    }
    // Tiles of this module whose probe is gone.
    if let Ok(rd) = std::fs::read_dir(tiles_dir(env)) {
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().into_owned();
            if let Some(id) = name
                .strip_prefix("tool.")
                .and_then(|n| n.strip_suffix(".json"))
            {
                if !tiles.contains(&format!("tool.{id}")) {
                    let _ = std::fs::remove_file(e.path());
                }
            }
        }
    }
    errors
}

#[cfg(test)]
mod tests {
    use super::*;

    fn probe(text: &str) -> Probe {
        toml::from_str(text).unwrap()
    }

    #[test]
    fn times() {
        assert_eq!(parse_time("1700000000"), Some(1_700_000_000));
        assert_eq!(parse_time("1700000000123"), Some(1_700_000_000));
        assert_eq!(parse_time("2023-11-14T22:13:20Z"), Some(1_700_000_000));
        assert_eq!(
            parse_time("2023-11-14T23:13:20.5+01:00"),
            Some(1_700_000_000)
        );
        assert_eq!(parse_time("2023-11-14 21:13:20-0100"), Some(1_700_000_000));
        assert!(parse_time("2023-11-14 22:13:20").is_some());
        assert_eq!(parse_time("yesterday"), None);
        assert_eq!(parse_time("2023-11-14X22:13:20"), None);
    }

    #[test]
    fn first_matching_rule_gives_the_state() {
        let p = probe(
            r#"
name = "link"
source = { log = "/x" }
ok = ["up"]
warn = ["stale"]
labels = { up = "Connected" }
states = [
  { name = "down", when = { event = "disconnected" } },
  { name = "stale", when = { age_over = "10m" } },
  { name = "up", when = { event = ["connected", "resumed"] } },
  { name = "busy", when = { load = { over = 2.0 } } },
  { name = "none", when = { missing = true } },
]
"#,
        );
        let at = |event: &str, age: i64| Facts {
            fields: [("event".to_string(), event.to_string())].into(),
            time: Some(1000 - age),
            ..Facts::default()
        };
        let one = |f: Facts| BTreeMap::from([(String::new(), f)]);
        let r = classify(&p, one(at("connected", 5)), 1000);
        assert_eq!(
            (r.state.as_str(), r.label.as_str(), r.ok, r.level),
            ("up", "Connected", true, "ok")
        );
        assert_eq!(r.age, Some(5));
        assert_eq!(classify(&p, one(at("resumed", 5)), 1000).state, "up");
        assert_eq!(classify(&p, one(at("connected", 900)), 1000).state, "stale");
        assert_eq!(classify(&p, one(at("connected", 900)), 1000).level, "warn");
        assert_eq!(
            classify(&p, one(at("disconnected", 900)), 1000).state,
            "down"
        );
        assert_eq!(classify(&p, one(at("other", 5)), 1000).state, "unknown");
        assert_eq!(classify(&p, one(at("other", 5)), 1000).level, "error");
        let busy = Facts {
            fields: [("load".to_string(), "3.5".to_string())].into(),
            ..Facts::default()
        };
        assert_eq!(classify(&p, one(busy), 1000).state, "busy");
        let none = Facts {
            missing: true,
            ..Facts::default()
        };
        assert_eq!(classify(&p, one(none), 1000).state, "none");
    }

    #[test]
    fn last_matching_line_of_a_log() {
        let re = regex::Regex::new(r"^(?P<time>\S+) state=(?P<event>\w+)").unwrap();
        let text =
            "2023-11-14T22:00:00Z state=up\nnoise\n2023-11-14T22:10:00Z state=down\nmore noise\n";
        let f = last_line(text, Some(&re)).unwrap();
        assert_eq!(f["event"], "down");
        assert_eq!(f["time"], "2023-11-14T22:10:00Z");
        assert!(last_line("nothing", Some(&re)).is_none());
        assert!(last_line("\n\n", None).is_none());
    }

    #[test]
    fn details() {
        let p = probe(
            r#"name = "x"
source = { log = "/x" }
states = []
tile = { label = "X" }"#,
        );
        let mut r = classify(&p, BTreeMap::new(), 0);
        r.label = "Up".into();
        r.age = Some(180);
        assert_eq!(detail(&p, &r), "Up · 3 min");
        r.age = None;
        assert_eq!(detail(&p, &r), "Up");
        assert_eq!(age_text(7200), "2 h");
        assert_eq!(age_text(200_000), "2 d");
    }

    #[test]
    fn files_of_a_pattern_newest_first() {
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("app-1.log"), "a").unwrap();
        std::thread::sleep(Duration::from_millis(20));
        std::fs::write(d.path().join("app-2.log"), "b").unwrap();
        std::fs::write(d.path().join("app-0.log.gz"), "c").unwrap();
        std::fs::write(d.path().join("other.txt"), "c").unwrap();
        assert_eq!(
            candidates(&d.path().join("app-*")),
            [d.path().join("app-2.log"), d.path().join("app-1.log")]
        );
        assert!(candidates(&d.path().join("none-*.log")).is_empty());
        assert!(candidates(&d.path().join("missing.log")).is_empty());
    }

    #[test]
    fn two_sources_cross_their_facts() {
        let p = probe(
            r#"
name = "tunnel"
sources = { client = { log = "/x" }, link = { log = "/y" } }
age = "client"
ok = ["up"]
states = [
  { name = "off", when = { "client.state" = "disconnected" } },
  { name = "dead", when = { "client.state" = "connected", "link.age_over" = "1m" } },
  { name = "up", when = { "client.state" = "connected", "link.age_under" = "1m" } },
  { name = "stray", when = { event = "x" } },
]
"#,
        );
        let f = |state: &str, age: i64| Facts {
            fields: [("state".to_string(), state.to_string())].into(),
            time: Some(1000 - age),
            ..Facts::default()
        };
        let both = |client: Facts, link: Facts| {
            BTreeMap::from([("client".to_string(), client), ("link".to_string(), link)])
        };
        // Connected for eight hours, the link proves itself every few seconds.
        let r = classify(&p, both(f("connected", 28_800), f("", 14)), 1000);
        assert_eq!((r.state.as_str(), r.age), ("up", Some(28_800)));
        assert_eq!(
            classify(&p, both(f("connected", 28_800), f("", 300)), 1000).state,
            "dead"
        );
        assert_eq!(
            classify(&p, both(f("disconnected", 5), f("", 5)), 1000).state,
            "off"
        );
        // An unqualified key matches nothing with several sources.
        assert_eq!(
            classify(&p, both(f("other", 5), f("", 5)), 1000).state,
            "unknown"
        );
    }

    #[test]
    fn a_log_is_read_back_to_its_start() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("app.log");
        let re = regex::Regex::new(r"state=(?P<state>\w+)").unwrap();
        // The one state line, then three blocks of noise; a long line across block edges.
        let mut text = String::from("state=connected\n");
        text.push_str(&"x".repeat(BLOCK as usize + 10));
        text.push('\n');
        for i in 0..40_000 {
            text.push_str(&format!("noise line {i} with a few words in it\n"));
        }
        std::fs::write(&f, &text).unwrap();
        assert!(text.len() as u64 > 2 * BLOCK);
        let mut budget = MAX_SCAN;
        match last_match_back(&f, Some(&re), &mut budget).unwrap() {
            Back::Found(fields) => assert_eq!(fields["state"], "connected"),
            _ => panic!("not found"),
        }
        // A line cut by a block's edge is read whole.
        let cut = d.path().join("cut.log");
        let mut text = "a".repeat(BLOCK as usize - 3);
        text.push_str("\nhead state=up tail\n");
        text.push_str(&"b".repeat(BLOCK as usize - 5));
        text.push('\n');
        std::fs::write(&cut, &text).unwrap();
        let re2 = regex::Regex::new(r"^head state=(?P<state>\w+) tail$").unwrap();
        let mut budget = MAX_SCAN;
        assert!(matches!(
            last_match_back(&cut, Some(&re2), &mut budget).unwrap(),
            Back::Found(f) if f["state"] == "up"
        ));
        // No match: the whole file was read; a budget too small: said so.
        let none = regex::Regex::new("never").unwrap();
        let mut budget = MAX_SCAN;
        assert!(matches!(
            last_match_back(&f, Some(&none), &mut budget).unwrap(),
            Back::None
        ));
        let mut budget = BLOCK;
        assert!(matches!(
            last_match_back(&f, Some(&re), &mut budget).unwrap(),
            Back::OutOfBudget
        ));
        let empty = d.path().join("empty.log");
        std::fs::write(&empty, "").unwrap();
        let mut budget = MAX_SCAN;
        assert!(matches!(
            last_match_back(&empty, None, &mut budget).unwrap(),
            Back::None
        ));
    }

    #[test]
    fn exit_and_status_are_fields_of_a_log() {
        let p = probe(
            r#"
name = "api"
source = { log = "/x" }
states = [{ name = "down", when = { status = 503 } }]
"#,
        );
        let f = Facts {
            fields: [("status".to_string(), "503".to_string())].into(),
            ..Facts::default()
        };
        let r = classify(&p, BTreeMap::from([(String::new(), f)]), 0);
        assert_eq!(r.state, "down");
    }
}
