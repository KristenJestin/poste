//! The `tool.toml` format (see docs/tool-format.md) and the discovery of the tools of a machine.

use anyhow::{bail, Context, Result};
use poste_core::{config::Config, env::Env};
use serde::Deserialize;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

/// A tool: what a `tool.toml` declares, plus where it was found.
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Tool {
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub description: String,
    /// Glyph or icon of the launcher entries.
    #[serde(default)]
    pub icon: Option<String>,
    /// Values for the templates; `~/.config/poste/tools/<name>.toml` (`[vars]`) overrides them.
    #[serde(default)]
    pub vars: BTreeMap<String, String>,
    /// Name in a template -> entry of the keyring (`secret-tool lookup poste-tool <entry>`).
    #[serde(default)]
    pub secrets: BTreeMap<String, String>,
    /// Named authentications used by `http` steps and sources.
    #[serde(default)]
    pub auth: BTreeMap<String, Auth>,
    #[serde(default)]
    pub command: Vec<Command>,
    #[serde(default)]
    pub probe: Vec<Probe>,
    /// Folder of the `tool.toml` (not read from the file).
    #[serde(skip)]
    pub dir: PathBuf,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase", deny_unknown_fields)]
pub enum Auth {
    Bearer {
        token: String,
    },
    Basic {
        user: String,
        password: String,
    },
    Header {
        name: String,
        value: String,
    },
    /// OAuth 2 / OpenID Connect token endpoint: the access token is fetched, cached
    /// in the keyring until it expires, and sent as a bearer token.
    Oidc {
        token_url: String,
        client_id: String,
        #[serde(default)]
        client_secret: Option<String>,
        #[serde(default)]
        grant: Grant,
        #[serde(default)]
        refresh_token: Option<String>,
        #[serde(default)]
        username: Option<String>,
        #[serde(default)]
        password: Option<String>,
        #[serde(default)]
        scope: Option<String>,
    },
}

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Grant {
    #[default]
    ClientCredentials,
    RefreshToken,
    Password,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Command {
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub args: Vec<Arg>,
    /// Probes whose state must be one of their `ok` states (`probe` or `tool.probe`).
    #[serde(default)]
    pub requires: Vec<String>,
    /// Open to agents (MCP server, CLI run from an agent). Off by default.
    #[serde(default)]
    pub agent: bool,
    /// Asks before running (terminal prompt, or an Allow/Deny notification without a terminal).
    #[serde(default)]
    pub confirm: bool,
    /// Never two runs at once (on by default for `confirm` commands).
    #[serde(default)]
    pub lock: Option<bool>,
    /// Picked values given to an agent; nothing else of the responses reaches it.
    #[serde(default)]
    pub output: Vec<String>,
    /// Maximum length of what an agent receives (characters).
    #[serde(default)]
    pub max_output: Option<usize>,
    /// Text shown when the command succeeds (`{picked}` values).
    #[serde(default)]
    pub show: Option<String>,
    /// Where the result goes when run from the launcher.
    #[serde(default)]
    pub display: Display,
    /// Picked values never shown (replaced by •••).
    #[serde(default)]
    pub redact: Vec<String>,
    #[serde(default)]
    pub step: Vec<Step>,
}

impl Command {
    pub fn locks(&self) -> bool {
        self.lock.unwrap_or(self.confirm)
    }
}

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Display {
    /// A notification of the island.
    #[default]
    Notify,
    /// Copied to the clipboard (and a short notification).
    Copy,
    /// Opened (`xdg-open`): for a URL or a file.
    Open,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Arg {
    pub name: String,
    #[serde(default)]
    pub description: String,
    #[serde(default)]
    pub choices: Vec<String>,
    #[serde(default)]
    pub choices_from: Option<ChoicesFrom>,
    /// Regular expression the whole value must match.
    #[serde(default)]
    pub pattern: Option<String>,
    #[serde(default, rename = "type")]
    pub kind: ArgKind,
    #[serde(default)]
    pub default: Option<String>,
    #[serde(default)]
    pub optional: bool,
    /// Accept a value starting with `-` (refused by default: it would read as an option).
    #[serde(default)]
    pub allow_dash: bool,
}

impl Arg {
    /// Is the value constrained (safe to put on a remote shell line)?
    pub fn constrained(&self) -> bool {
        !self.choices.is_empty()
            || self.choices_from.is_some()
            || self.pattern.is_some()
            || self.kind != ArgKind::String
    }

    pub fn required(&self) -> bool {
        !self.optional && self.default.is_none()
    }
}

#[derive(Debug, Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum ArgKind {
    #[default]
    String,
    Int,
    Duration,
}

/// The choices of an argument come from another command of the tool (without arguments).
#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ChoicesFrom {
    pub command: String,
    /// Path in the command's result (`items[].name`).
    pub pick: String,
    /// How long the list is kept (`5m` by default).
    #[serde(default)]
    pub ttl: Option<String>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Step {
    #[serde(default)]
    pub http: Option<Http>,
    #[serde(default)]
    pub exec: Option<Vec<String>>,
    #[serde(default)]
    pub ssh: Option<Ssh>,
    #[serde(default)]
    pub read: Option<Read>,
    #[serde(default)]
    pub list: Option<List>,
    #[serde(default)]
    pub open: Option<String>,
    #[serde(default)]
    pub copy: Option<String>,
    #[serde(default)]
    pub notify: Option<Notify>,
    /// Environment of `exec` and `ssh` (templates: a secret goes here, never on the command line).
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// Name -> path in the step's JSON result; the values become `{name}` for what follows.
    #[serde(default)]
    pub pick: BTreeMap<String, String>,
    /// `30s` by default.
    #[serde(default)]
    pub timeout: Option<String>,
    /// Exit codes of `exec`/`ssh` that are not failures (0 always is).
    #[serde(default)]
    pub ok_exit: Vec<i32>,
}

impl Step {
    pub fn kind(&self) -> Result<&'static str> {
        let kinds = [
            ("http", self.http.is_some()),
            ("exec", self.exec.is_some()),
            ("ssh", self.ssh.is_some()),
            ("read", self.read.is_some()),
            ("list", self.list.is_some()),
            ("open", self.open.is_some()),
            ("copy", self.copy.is_some()),
            ("notify", self.notify.is_some()),
        ];
        let set: Vec<&str> = kinds.iter().filter(|k| k.1).map(|k| k.0).collect();
        match set.as_slice() {
            [one] => Ok(one),
            [] => {
                bail!("a step needs one action (http, exec, ssh, read, list, open, copy, notify)")
            }
            more => bail!("a step has one action, not {}", more.join(" and ")),
        }
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Http {
    #[serde(default)]
    pub method: Option<String>,
    pub url: String,
    #[serde(default)]
    pub auth: Option<String>,
    #[serde(default)]
    pub headers: BTreeMap<String, String>,
    /// JSON body (strings are templates).
    #[serde(default)]
    pub json: Option<toml::Value>,
    /// Form body (`application/x-www-form-urlencoded`).
    #[serde(default)]
    pub form: BTreeMap<String, String>,
    #[serde(default)]
    pub body: Option<String>,
    /// Statuses that are not failures (any 2xx when empty).
    #[serde(default)]
    pub ok: Vec<u16>,
    #[serde(default)]
    pub paginate: Option<Paginate>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Paginate {
    /// Path of the next page's address in a response (absent or empty: last page).
    pub next: String,
    /// Path of the items of a page; the result is all the items, end to end.
    pub items: String,
    /// At most this many pages (20 by default).
    #[serde(default)]
    pub max: Option<usize>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Ssh {
    pub host: String,
    pub command: Vec<String>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Read {
    pub path: String,
    /// The path must stay under this folder (after `..` and links are resolved).
    pub root: String,
    /// Only the last lines.
    #[serde(default)]
    pub tail: Option<usize>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct List {
    pub dir: String,
    pub root: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Notify {
    pub title: String,
    #[serde(default)]
    pub body: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Probe {
    pub name: String,
    #[serde(default)]
    pub description: String,
    /// One source: its facts are named as they are (`event`, `age_over`).
    #[serde(default)]
    pub source: Option<Source>,
    /// Several named sources: their facts are named `<source>.<fact>` (`client.state`,
    /// `link.age_under`), so a state can cross two lines of a log written at different times.
    #[serde(default)]
    pub sources: BTreeMap<String, Source>,
    /// Field holding the event's time, for `source` (each of `sources` has its own `time`);
    /// otherwise the file's modification time for `log`/`file`.
    #[serde(default)]
    pub time: Option<String>,
    /// With `sources`: the source whose age is the probe's (`{age}`, `age` of a reading).
    #[serde(default)]
    pub age: Option<String>,
    /// First rule that matches gives the state.
    pub states: Vec<StateRule>,
    #[serde(default = "unknown")]
    pub default: String,
    /// States that satisfy `requires`.
    #[serde(default)]
    pub ok: Vec<String>,
    /// States shown as a warning (the others not in `ok` are errors).
    #[serde(default)]
    pub warn: Vec<String>,
    /// How a state reads (`up = "Connected"`); the state's name otherwise.
    #[serde(default)]
    pub labels: BTreeMap<String, String>,
    /// Run every this long by the timer (`30s`, `5m`…).
    #[serde(default)]
    pub watch: Option<String>,
    /// A notification when the state changes to one of these.
    #[serde(default)]
    pub notify_on: Vec<String>,
    /// The notification waits until the state has lasted this long (`2m`); at once without it.
    #[serde(default)]
    pub notify_after: Option<String>,
    #[serde(default)]
    pub tile: Option<Tile>,
}

fn unknown() -> String {
    "unknown".into()
}

impl Probe {
    /// The sources with their name (empty for a single `source`) and the field of their time.
    pub fn all_sources(&self) -> Vec<(&str, &Source, Option<&String>)> {
        match &self.source {
            Some(s) => vec![("", s, s.time.as_ref().or(self.time.as_ref()))],
            None => self
                .sources
                .iter()
                .map(|(n, s)| (n.as_str(), s, s.time.as_ref()))
                .collect(),
        }
    }

    /// The source a condition or a value is about: `client.state` -> (`client`, `state`) with
    /// named sources, (``, `state`) with one source.
    pub fn split_key<'k>(&self, key: &'k str) -> Option<(&'k str, &'k str)> {
        if self.source.is_some() {
            return Some(("", key));
        }
        let (s, k) = key.split_once('.')?;
        self.sources.contains_key(s).then_some((s, k))
    }

    /// A source by the name conditions give it (`""` for a single `source`).
    pub fn source_named(&self, name: &str) -> Option<&Source> {
        match &self.source {
            Some(s) => name.is_empty().then_some(s),
            None => self.sources.get(name),
        }
    }

    pub fn label<'a>(&'a self, state: &'a str) -> &'a str {
        self.labels.get(state).map(String::as_str).unwrap_or(state)
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Source {
    /// Field holding the event's time (with `sources`).
    #[serde(default)]
    pub time: Option<String>,
    /// A log file: its last line matching `match`, read back to its start. With `*` in the file name, the newest file
    /// that matches, then the older ones (rotated logs) while no line matches.
    #[serde(default)]
    pub log: Option<String>,
    /// A whole file (up to 1 MiB): the last match of `match` in it.
    #[serde(default)]
    pub file: Option<String>,
    /// A systemd unit's journal (`user = true` for a user unit).
    #[serde(default)]
    pub journal: Option<String>,
    #[serde(default)]
    pub user: bool,
    /// A program: its exit code is `exit`, its output is read like a log.
    #[serde(default)]
    pub exec: Option<Vec<String>>,
    /// A request: its status is `status`, `pick` reads its JSON.
    #[serde(default)]
    pub http: Option<Http>,
    /// Regular expression; its named groups become fields.
    #[serde(default, rename = "match")]
    pub matches: Option<String>,
    /// Name -> path in a JSON output (`http`, `exec`).
    #[serde(default)]
    pub pick: BTreeMap<String, String>,
}

impl Source {
    pub fn kind(&self) -> Result<&'static str> {
        let kinds = [
            ("log", self.log.is_some()),
            ("file", self.file.is_some()),
            ("journal", self.journal.is_some()),
            ("exec", self.exec.is_some()),
            ("http", self.http.is_some()),
        ];
        let set: Vec<&str> = kinds.iter().filter(|k| k.1).map(|k| k.0).collect();
        match set.as_slice() {
            [one] => Ok(one),
            [] => bail!("a source needs one of log, file, journal, exec, http"),
            more => bail!("a source has one kind, not {}", more.join(" and ")),
        }
    }
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct StateRule {
    pub name: String,
    /// All the conditions must hold; no condition: always.
    #[serde(default)]
    pub when: BTreeMap<String, Cond>,
}

/// A condition on a fact: special keys `age_over`, `age_under` (durations), `missing` (bool),
/// `exit`, `status` (numbers); any other key is a field: a string (equal), a list (one of),
/// or a table `{ matches, over, under }`.
#[derive(Debug, Clone, Deserialize)]
#[serde(untagged)]
pub enum Cond {
    Bool(bool),
    Int(i64),
    Str(String),
    List(Vec<String>),
    Test(Test),
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Test {
    #[serde(default)]
    pub matches: Option<String>,
    #[serde(default)]
    pub over: Option<f64>,
    #[serde(default)]
    pub under: Option<f64>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Tile {
    pub label: String,
    #[serde(default)]
    pub glyph: String,
    /// States where the tile is lit (`ok` by default).
    #[serde(default)]
    pub lit: Option<Vec<String>>,
    /// Second line (`{state}`, `{age}`, fields); `{state} · {age}` by default.
    #[serde(default)]
    pub detail: Option<String>,
    /// A `.desktop` entry a click starts, instead of the launcher's "Tools".
    #[serde(default)]
    pub open: Option<String>,
    /// An SVG of the tool's folder shown instead of the glyph (its shape, in the tile's color).
    #[serde(default)]
    pub icon: Option<String>,
}

/// The file of a tile's `icon`: a relative path to an SVG under the tool's folder (links and `..`
/// resolved), at most 256 KiB.
pub fn tile_icon(dir: &Path, icon: &str) -> Result<PathBuf> {
    if icon.is_empty() || Path::new(icon).is_absolute() {
        bail!("{icon}: a path relative to the tool's folder");
    }
    if !icon.to_ascii_lowercase().ends_with(".svg") {
        bail!("{icon}: not an .svg file");
    }
    let root = dir
        .canonicalize()
        .with_context(|| format!("{}", dir.display()))?;
    let file = root
        .join(icon)
        .canonicalize()
        .with_context(|| format!("{icon}: no such file"))?;
    if !file.starts_with(&root) {
        bail!("{icon}: outside the tool's folder");
    }
    let meta = std::fs::metadata(&file)?;
    if !meta.is_file() || meta.len() > 256 << 10 {
        bail!("{icon}: not a file of at most 256 KiB");
    }
    let text = std::fs::read_to_string(&file).with_context(|| format!("{icon}: not text"))?;
    if !text.contains("<svg") {
        bail!("{icon}: not an SVG");
    }
    Ok(file)
}

/// A `.desktop` entry name: what `gtk-launch` is given, never a path or an option.
pub fn valid_desktop(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('-')
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
}

/// Names that are subcommands of `poste tool`, so no tool may take them.
pub const RESERVED: &[&str] = &[
    "list", "run", "check", "probe", "watch", "login", "launcher", "mcp", "help",
];

impl Tool {
    pub fn parse(text: &str, dir: &Path) -> Result<Self> {
        let mut t: Tool = toml::from_str(text)?;
        if t.name.is_empty() {
            t.name = dir
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default();
        }
        t.dir = dir.to_path_buf();
        Ok(t)
    }

    pub fn command(&self, name: &str) -> Option<&Command> {
        self.command.iter().find(|c| c.name == name)
    }

    pub fn probe(&self, name: &str) -> Option<&Probe> {
        self.probe.iter().find(|p| p.name == name)
    }

    /// The machine's own values for this tool: `[vars]` of `~/.config/poste/tools/<name>.toml`.
    pub fn apply_local(&mut self, env: &Env) -> Result<()> {
        let file = local_file(env, &self.name);
        let text = match std::fs::read_to_string(&file) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => return Err(e).with_context(|| format!("reading {}", file.display())),
        };
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Local {
            #[serde(default)]
            vars: BTreeMap<String, String>,
        }
        let local: Local =
            toml::from_str(&text).with_context(|| format!("invalid {}", file.display()))?;
        self.vars.extend(local.vars);
        Ok(())
    }
}

/// `~/.config/poste/tools/<name>.toml`: values of one machine, never in a repository.
pub fn local_file(env: &Env, name: &str) -> PathBuf {
    env.config_home.join(format!("poste/tools/{name}.toml"))
}

/// Folders holding tools: `<data>/tools`, then `POSTE_TOOL_PATH` (folders separated by `:`).
/// Whether a condition key is a fact of the source rather than one of its fields: `exit` of an
/// `exec`, `status` of an `http`, `age_over`/`age_under`/`missing` of any. Elsewhere `exit` and
/// `status` are ordinary fields (a log line's `(?P<status>…)`).
pub fn is_fact(kind: &str, key: &str) -> bool {
    matches!(key, "age_over" | "age_under" | "missing")
        || (key == "exit" && kind == "exec")
        || (key == "status" && kind == "http")
}

pub fn tool_dirs(env: &Env, cfg: &Config) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(data) = cfg.data_path(env) {
        dirs.push(data.join("tools"));
    }
    if let Some(p) = std::env::var_os("POSTE_TOOL_PATH") {
        dirs.extend(std::env::split_paths(&p).filter(|d| !d.as_os_str().is_empty()));
    }
    dirs
}

/// A `tool.toml` that could not be read: kept to be reported, never fatal for the others.
#[derive(Debug)]
pub struct Broken {
    pub file: PathBuf,
    /// The tool's name when the file could be read (its folder's otherwise).
    pub name: String,
    pub error: String,
    /// A valid tool hidden by an earlier one of the same name: the earlier one stays usable.
    pub shadowed: bool,
}

/// Every tool of the machine (`<dir>/<name>/tool.toml`); the first one of a name wins.
pub fn discover(env: &Env, cfg: &Config) -> (Vec<Tool>, Vec<Broken>) {
    let mut tools: Vec<Tool> = Vec::new();
    let mut broken = Vec::new();
    for dir in tool_dirs(env, cfg) {
        let Ok(rd) = std::fs::read_dir(&dir) else {
            continue;
        };
        let mut subs: Vec<PathBuf> = rd.flatten().map(|e| e.path()).collect();
        subs.sort();
        for sub in subs {
            let file = sub.join("tool.toml");
            if !file.is_file() {
                continue;
            }
            let loaded = std::fs::read_to_string(&file)
                .map_err(anyhow::Error::from)
                .and_then(|t| Tool::parse(&t, &sub))
                .and_then(|mut t| t.apply_local(env).map(|_| t));
            match loaded {
                Ok(t) => match tools.iter().find(|o| o.name == t.name) {
                    Some(o) => broken.push(Broken {
                        error: format!(
                            "hidden by the tool {} of {}",
                            t.name,
                            env.display(&o.dir.join("tool.toml"))
                        ),
                        name: t.name.clone(),
                        file,
                        shadowed: true,
                    }),
                    None => tools.push(t),
                },
                Err(e) => broken.push(Broken {
                    name: file
                        .parent()
                        .and_then(|d| d.file_name())
                        .map(|d| d.to_string_lossy().into_owned())
                        .unwrap_or_default(),
                    file,
                    error: format!("{e:#}"),
                    shadowed: false,
                }),
            }
        }
    }
    (tools, broken)
}

/// Finds a probe by `name` or `tool.name`.
pub fn find_probe<'a>(tools: &'a [Tool], reference: &str) -> Result<(&'a Tool, &'a Probe)> {
    if let Some((t, p)) = reference.split_once('.') {
        let tool = tools
            .iter()
            .find(|x| x.name == t)
            .with_context(|| format!("no tool {t}"))?;
        let probe = tool
            .probe(p)
            .with_context(|| format!("no probe {p} in {t}"))?;
        return Ok((tool, probe));
    }
    let hits: Vec<(&Tool, &Probe)> = tools
        .iter()
        .filter_map(|t| t.probe(reference).map(|p| (t, p)))
        .collect();
    match hits.as_slice() {
        [one] => Ok(*one),
        [] => bail!("no probe {reference}"),
        _ => bail!("several tools have a probe {reference}: write <tool>.{reference}"),
    }
}

/// `30s`, `5m`, `1h30m`, `2d` in seconds.
pub fn duration(s: &str) -> Result<u64> {
    let s = s.trim();
    if s.is_empty() {
        bail!("empty duration");
    }
    let mut total = 0u64;
    let mut num = String::new();
    let mut seen = false;
    for c in s.chars() {
        if c.is_ascii_digit() {
            num.push(c);
            continue;
        }
        let unit = match c {
            's' => 1,
            'm' => 60,
            'h' => 3600,
            'd' => 86_400,
            _ => bail!("invalid duration {s:?} (30s, 5m, 1h30m, 2d)"),
        };
        if num.is_empty() {
            bail!("invalid duration {s:?} (30s, 5m, 1h30m, 2d)");
        }
        total += num.parse::<u64>()? * unit;
        num.clear();
        seen = true;
    }
    if !num.is_empty() {
        if seen {
            bail!("invalid duration {s:?}: a unit is missing at the end");
        }
        total += num.parse::<u64>()?;
    }
    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn durations() {
        assert_eq!(duration("30s").unwrap(), 30);
        assert_eq!(duration("5m").unwrap(), 300);
        assert_eq!(duration("1h30m").unwrap(), 5400);
        assert_eq!(duration("2d").unwrap(), 172_800);
        assert_eq!(duration("45").unwrap(), 45);
        assert!(duration("1h30").is_err());
        assert!(duration("m").is_err());
        assert!(duration("5x").is_err());
    }

    #[test]
    fn parses_a_tool_and_names_it_after_its_folder() {
        let t = Tool::parse(
            r#"
description = "Example"
[[command]]
name = "status"
args = [{ name = "service", choices = ["api", "worker"] }]
[[command.step]]
http = { url = "https://example.com/{service}" }
pick = { status = "status" }
"#,
            Path::new("/x/demo"),
        )
        .unwrap();
        assert_eq!(t.name, "demo");
        assert_eq!(t.command[0].step[0].kind().unwrap(), "http");
        assert!(t.command[0].args[0].constrained());
    }

    #[test]
    fn unknown_keys_are_refused() {
        let e = Tool::parse("nmae = \"x\"", Path::new("/x/demo")).unwrap_err();
        assert!(format!("{e:#}").contains("nmae"), "{e:#}");
    }

    #[test]
    fn a_step_has_exactly_one_action() {
        let s = Step::default();
        assert!(s.kind().is_err());
        let s = Step {
            open: Some("x".into()),
            copy: Some("y".into()),
            ..Step::default()
        };
        assert!(s.kind().unwrap_err().to_string().contains("open and copy"));
    }

    #[test]
    fn conditions_read_from_toml() {
        let r: StateRule = toml::from_str(
            r#"name = "x"
when = { missing = true, exit = 0, event = "up", kind = ["a", "b"], load = { over = 2.5 }, age_over = "10m" }"#,
        )
        .unwrap();
        assert!(matches!(r.when["missing"], Cond::Bool(true)));
        assert!(matches!(r.when["exit"], Cond::Int(0)));
        assert!(matches!(r.when["event"], Cond::Str(_)));
        assert!(matches!(r.when["kind"], Cond::List(_)));
        assert!(matches!(r.when["load"], Cond::Test(_)));
        assert!(matches!(r.when["age_over"], Cond::Str(_)));
    }
}
