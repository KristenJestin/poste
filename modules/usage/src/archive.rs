//! Archive of the calls: `~/.local/state/poste/usage/calls/YYYY-MM.jsonl.gz`, one file per month
//! (UTC). Claude Code and Codex may delete their old logs; the lines kept here outlive them. A
//! single writer: `poste usage archive` (the timer `poste-usage-archive.timer`, once a day).
//!
//! A line is the one of `poste usage calls --json`, plus `key`, which recognises the same call in
//! the logs and in the archive. Never anything of the content of the messages.
//!
//! A month that cannot be read is never written again: it may hold the only copy of its calls.

use crate::calls::{self, Agent, Call, Sources};
use crate::time;
use anyhow::{bail, Context, Result};
use flate2::{read::MultiGzDecoder, write::GzEncoder, Compression};
use std::collections::BTreeMap;
use std::fs::File;
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};

/// Read again before the last archived call: a call still being written, a clock put right.
const OVERLAP: i64 = 2 * 24 * 3600;
const SUFFIX: &str = ".jsonl.gz";

#[derive(Debug, Default, PartialEq, Eq)]
pub struct Report {
    pub added: usize,
    pub total: usize,
}

/// `2026-01`, in UTC: a call never changes month with the time zone.
fn month(t: i64) -> String {
    time::iso(t)[..7].to_string()
}

/// The archived months, oldest first.
fn months(dir: &Path) -> Result<Vec<(String, PathBuf)>> {
    let rd = match std::fs::read_dir(dir) {
        Ok(rd) => rd,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(e).with_context(|| format!("reading {}", dir.display())),
    };
    let mut out = Vec::new();
    for e in rd {
        let p = e?.path();
        let name = p.file_name().unwrap_or_default().to_string_lossy();
        if let Some(m) = name.strip_suffix(SUFFIX).filter(|m| m.len() == 7) {
            out.push((m.to_string(), p.clone()));
        }
    }
    out.sort();
    Ok(out)
}

fn read_month(path: &Path) -> Result<Vec<Call>> {
    let what = || format!("reading {}", path.display());
    let f = File::open(path).with_context(what)?;
    let mut out = Vec::new();
    for line in BufReader::new(MultiGzDecoder::new(f)).lines() {
        let v = serde_json::from_str(&line.with_context(what)?).with_context(what)?;
        match Call::from_json(&v) {
            Some(c) => out.push(c),
            None => bail!("{}: unreadable call", path.display()),
        }
    }
    Ok(out)
}

/// Written beside, then renamed: an interruption leaves the previous file whole.
fn write_month(path: &Path, calls: &[Call]) -> Result<()> {
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    let write = || -> Result<()> {
        let mut gz = GzEncoder::new(File::create(&tmp)?, Compression::default());
        let mut buf = String::new();
        for c in calls {
            let mut v = c.to_json();
            v["key"] = c.key.as_str().into();
            buf.push_str(&v.to_string());
            buf.push('\n');
        }
        gz.write_all(buf.as_bytes())?;
        gz.finish()?.sync_all()?;
        std::fs::rename(&tmp, path)?;
        Ok(())
    };
    write()
        .inspect_err(|_| {
            let _ = std::fs::remove_file(&tmp);
        })
        .with_context(|| format!("writing {}", path.display()))
}

/// Adds to the archive the calls of the logs it does not have yet.
pub fn update(dir: &Path, src: &Sources, now: i64) -> Result<Report> {
    let known = months(dir)?;
    // The whole logs the first time, then from the last archived call. Capped at now: a call dated
    // in the future must not stop the archive until that day.
    let since = match known.last() {
        Some((_, p)) => read_month(p)?
            .iter()
            .map(|c| c.t)
            .max()
            .map_or(0, |t| t.min(now) - OVERLAP),
        None => 0,
    };
    let mut fresh: BTreeMap<String, Vec<Call>> = BTreeMap::new();
    for c in calls::load(src, None, since, i64::MAX) {
        fresh.entry(month(c.t)).or_default().push(c);
    }
    let mut report = Report::default();
    if fresh.is_empty() {
        return Ok(report);
    }
    std::fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
    // Oldest month first: after a failure, the next run starts again from what was written.
    for (m, new) in fresh {
        let path = dir.join(format!("{m}{SUFFIX}"));
        let old = if path.exists() {
            read_month(&path)?
        } else {
            Vec::new()
        };
        let mut all = calls::dedup(old.iter().cloned().chain(new).collect());
        calls::sort(&mut all);
        if all != old {
            write_month(&path, &all)?;
        }
        report.added += all.len().saturating_sub(old.len());
        report.total += all.len();
    }
    Ok(report)
}

/// The archived calls of the months that `[since, until)` touches. An unreadable month is said on
/// stderr and skipped: the logs may still have its calls.
pub fn load(dir: &Path, since: i64, until: i64) -> Vec<Call> {
    let list = months(dir).unwrap_or_else(|e| {
        eprintln!("poste usage: {e:#}");
        Vec::new()
    });
    let (first, last) = (month(since.max(0)), month(until.max(0)));
    list.into_iter()
        .filter(|(m, _)| *m >= first && *m <= last)
        .flat_map(|(_, p)| {
            read_month(&p).unwrap_or_else(|e| {
                eprintln!("poste usage: archive skipped: {e:#}");
                Vec::new()
            })
        })
        .collect()
}

/// The calls of `[since, until)`, from the logs and from the archive.
pub fn with_logs(
    dir: &Path,
    src: &Sources,
    agent: Option<Agent>,
    since: i64,
    until: i64,
) -> Vec<Call> {
    let mut all = load(dir, since, until);
    all.retain(|c| agent.is_none_or(|a| a.name() == c.agent) && c.t >= since && c.t < until);
    all.extend(calls::load(src, agent, since, until));
    let mut all = calls::dedup(all);
    calls::sort(&mut all);
    all
}
