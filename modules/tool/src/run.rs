//! Running a command: arguments checked, probes required, confirmation, lock, steps, journal.

use crate::probe;
use crate::proc::{self, HttpRequest};
use crate::spec::{self, Arg, ArgKind, Auth, Command, Grant, Http, Step, Tool};
use crate::template::{self, Ctx, MASK};
use anyhow::{bail, Context, Result};
use poste_core::env::Env;
use serde_json::{json, Map, Value};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Who runs the command.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Via {
    /// A terminal (`poste tool …`).
    Cli,
    /// The island launcher (no terminal: confirmation by notification).
    Launcher,
    /// An agent, through the MCP server or a shell where an agent runs.
    Agent,
}

impl Via {
    pub fn as_str(self) -> &'static str {
        match self {
            Via::Cli => "cli",
            Via::Launcher => "launcher",
            Via::Agent => "agent",
        }
    }
}

/// Is this process run by an AI agent's shell? A guard against mistakes, not a security
/// boundary: an agent can unset a variable. The boundary is the agent's sandbox.
pub fn agent_shell() -> bool {
    [
        "CLAUDECODE",
        "CODEX_SANDBOX",
        "CODEX_SANDBOX_NETWORK_DISABLED",
        "POSTE_AGENT",
    ]
    .iter()
    .any(|v| std::env::var_os(v).is_some_and(|x| !x.is_empty()))
}

#[derive(Debug, Clone, Default)]
pub struct Opts {
    pub dry_run: bool,
    /// Confirmed beforehand (`--yes`, the launcher's confirmation entry): never from an agent.
    pub yes: bool,
}

/// What a command gives back.
#[derive(Debug, Clone, Default)]
pub struct Done {
    /// Picked values, redacted ones and secrets masked.
    pub values: Map<String, Value>,
    /// The text to show (`show`, or the picked values, or the last output).
    pub text: String,
}

/// Arguments given in order, or as `--name value` / `--name=value`.
pub fn parse_args(cmd: &Command, given: &[String]) -> Result<BTreeMap<String, String>> {
    let mut out = BTreeMap::new();
    let mut positional = Vec::new();
    let mut i = 0;
    while i < given.len() {
        let g = &given[i];
        if let Some(opt) = g.strip_prefix("--") {
            if opt.is_empty() {
                positional.extend(given[i + 1..].iter().cloned());
                break;
            }
            let (name, value) = match opt.split_once('=') {
                Some((n, v)) => (n.to_string(), v.to_string()),
                None => {
                    let v = given
                        .get(i + 1)
                        .with_context(|| format!("--{opt}: value missing"))?;
                    i += 1;
                    (opt.to_string(), v.clone())
                }
            };
            if !cmd.args.iter().any(|a| a.name == name) {
                bail!("{}: no argument --{name}", cmd.name);
            }
            out.insert(name, value);
        } else {
            positional.push(g.clone());
        }
        i += 1;
    }
    let named: Vec<String> = out.keys().cloned().collect();
    let mut free = cmd.args.iter().filter(|a| !named.contains(&a.name));
    for p in positional {
        let a = free
            .next()
            .with_context(|| format!("{}: too many arguments ({p})", cmd.name))?;
        out.insert(a.name.clone(), p);
    }
    for a in &cmd.args {
        if !out.contains_key(&a.name) {
            if let Some(d) = &a.default {
                out.insert(a.name.clone(), d.clone());
            } else if !a.optional {
                bail!("{}: argument <{}> missing", cmd.name, a.name);
            }
        }
    }
    Ok(out)
}

/// Checks one value against its argument (`choices` holds the list of `choices_from` when known).
pub fn check_value(a: &Arg, v: &str, choices: &[String]) -> Result<()> {
    if v.starts_with('-') && !a.allow_dash {
        bail!("<{}>: a value starting with '-' is refused", a.name);
    }
    if v.contains(['\n', '\r', '\0']) {
        bail!("<{}>: no line break", a.name);
    }
    if !choices.is_empty() && !choices.iter().any(|c| c == v) {
        bail!("<{}>: {v:?} is not one of {}", a.name, choices.join(", "));
    }
    if let Some(p) = &a.pattern {
        let re = regex::Regex::new(&format!("^(?:{p})$"))
            .with_context(|| format!("<{}>: invalid pattern", a.name))?;
        if !re.is_match(v) {
            bail!("<{}>: {v:?} does not match {p}", a.name);
        }
    }
    match a.kind {
        ArgKind::String => {}
        ArgKind::Int => {
            v.parse::<i64>()
                .map_err(|_| anyhow::anyhow!("<{}>: {v:?} is not a whole number", a.name))?;
        }
        ArgKind::Duration => {
            spec::duration(v).with_context(|| format!("<{}>", a.name))?;
        }
    }
    Ok(())
}

pub struct Runner<'a> {
    pub env: &'a Env,
    pub tools: &'a [Tool],
}

impl<'a> Runner<'a> {
    fn state_dir(&self) -> PathBuf {
        self.env.state_dir().join("tool")
    }

    /// The probes a command requires, read now: the first one that is not ok stops it. Checked
    /// before anything reaches the service, a list of `choices_from` included.
    pub fn requires_met(&self, cmd: &Command) -> Result<()> {
        for r in &cmd.requires {
            let (pt, p) = spec::find_probe(self.tools, r)?;
            let reading = probe::read(self.env, pt, p)?;
            if !reading.ok {
                bail!("requires {r}: {}", reading.label);
            }
        }
        Ok(())
    }

    /// The last list of an argument's `choices_from`, whatever its age, without asking the service
    /// (for a listing that must not wait: the MCP server's `tools/list`).
    pub fn cached_choices(&self, tool: &Tool, a: &Arg) -> Vec<String> {
        if !a.choices.is_empty() {
            return a.choices.clone();
        }
        let Some(from) = &a.choices_from else {
            return Vec::new();
        };
        std::fs::read_to_string(self.choices_cache(tool, from))
            .ok()
            .and_then(|t| serde_json::from_str(&t).ok())
            .unwrap_or_default()
    }

    /// Where a list is kept: per command and per `pick`, two arguments may read the same command.
    fn choices_cache(&self, tool: &Tool, from: &spec::ChoicesFrom) -> PathBuf {
        let pick: String = from
            .pick
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .collect();
        self.env.cache_dir().join(format!(
            "tool/choices/{}.{}.{pick}.json",
            tool.name, from.command
        ))
    }

    /// The list of an argument's `choices_from` (cached `ttl`).
    pub fn choices(&self, tool: &Tool, a: &Arg) -> Result<Vec<String>> {
        if !a.choices.is_empty() {
            return Ok(a.choices.clone());
        }
        let Some(from) = &a.choices_from else {
            return Ok(Vec::new());
        };
        let ttl = from
            .ttl
            .as_deref()
            .map(spec::duration)
            .transpose()?
            .unwrap_or(300);
        let cache = self.choices_cache(tool, from);
        if let Ok(meta) = std::fs::metadata(&cache) {
            let fresh = meta
                .modified()
                .ok()
                .and_then(|m| m.elapsed().ok())
                .is_some_and(|age| age.as_secs() < ttl);
            if fresh {
                if let Ok(list) = std::fs::read_to_string(&cache)
                    .map_err(anyhow::Error::from)
                    .and_then(|t| Ok(serde_json::from_str::<Vec<String>>(&t)?))
                {
                    return Ok(list);
                }
            }
        }
        let cmd = tool
            .command(&from.command)
            .with_context(|| format!("choices_from: no command {}", from.command))?;
        // The listing command keeps its own gates (check refuses one that must be confirmed).
        self.requires_met(cmd)?;
        let _lock = if cmd.locks() {
            Some(Lock::take(
                &self
                    .state_dir()
                    .join(format!("locks/{}.{}.lock", tool.name, cmd.name)),
            )?)
        } else {
            None
        };
        let raw = self.steps(tool, cmd, &BTreeMap::new(), &Opts::default())?;
        let list: Vec<String> = match template::pick(&raw.last_json, &from.pick)? {
            Value::Array(a) => a
                .iter()
                .map(template::text)
                .filter(|s| !s.is_empty())
                .collect(),
            Value::Null => Vec::new(),
            one => vec![template::text(&one)],
        };
        if let Some(dir) = cache.parent() {
            let _ = std::fs::create_dir_all(dir);
        }
        let _ = std::fs::write(&cache, serde_json::to_string(&list)?);
        Ok(list)
    }

    /// Runs a command for `via`, with arguments already parsed.
    pub fn run(
        &self,
        tool: &Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        via: Via,
        opts: &Opts,
    ) -> Result<Done> {
        let result = self.run_inner(tool, cmd, args, via, opts);
        if !opts.dry_run {
            self.journal(tool, cmd, args, via, &result);
        }
        match result {
            Ok((done, _)) => Ok(done),
            // An agent reads what failed, not what the service or the program said.
            Err(e) if via == Via::Agent => match e.downcast_ref::<Masked>() {
                Some(m) => Err(anyhow::anyhow!("{}", m.public)),
                None => Err(e),
            },
            Err(e) => Err(e),
        }
    }

    fn run_inner(
        &self,
        tool: &Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        via: Via,
        opts: &Opts,
    ) -> Result<(Done, Vec<String>)> {
        if via == Via::Agent && !cmd.agent {
            bail!(
                "{} {} is not open to agents (agent = true in its tool.toml)",
                tool.name,
                cmd.name
            );
        }
        if via == Via::Agent && opts.yes {
            bail!("an agent cannot confirm in advance");
        }
        if opts.dry_run {
            if via == Via::Agent {
                bail!("a dry run shows addresses and hosts: not for an agent");
            }
            // Nothing that reaches a service or the keyring: no probe, no choices_from.
            for a in &cmd.args {
                if let Some(v) = args.get(&a.name) {
                    check_value(a, v, &a.choices)?;
                }
            }
            return Ok((self.plan(tool, cmd, args)?, Vec::new()));
        }
        // Probes first: a list from the service (choices_from) needs what they check.
        self.requires_met(cmd)?;
        for a in &cmd.args {
            if let Some(v) = args.get(&a.name) {
                let choices = self.choices(tool, a)?;
                check_value(a, v, &choices)?;
            }
        }
        if cmd.confirm && !opts.yes && !self.confirm(tool, cmd, args, via) {
            bail!("not confirmed");
        }
        let _lock = if cmd.locks() {
            Some(Lock::take(
                &self
                    .state_dir()
                    .join(format!("locks/{}.{}.lock", tool.name, cmd.name)),
            )?)
        } else {
            None
        };
        let raw = self.steps(tool, cmd, args, opts)?;
        Ok((raw.done, raw.hidden))
    }

    fn confirm(
        &self,
        tool: &Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        via: Via,
    ) -> bool {
        let what = format!(
            "{} {}{}",
            tool.name,
            cmd.name,
            args.values().map(|v| format!(" {v}")).collect::<String>()
        );
        if via == Via::Cli && proc::stdin_is_tty() {
            eprint!("{what}: run? [y/N] ");
            let mut line = String::new();
            if std::io::stdin().read_line(&mut line).is_err() {
                return false;
            }
            return matches!(line.trim(), "y" | "Y" | "yes" | "o" | "O" | "oui");
        }
        let who = match via {
            Via::Agent => "Asked by an agent",
            _ => "Asked from the launcher",
        };
        proc::notify_ask(
            &format!("Run {what}?"),
            &format!("{who}. {}", cmd.description),
            Duration::from_secs(60),
        )
    }

    fn base_ctx<'c>(
        &self,
        tool: &'c Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        lookup: Option<&'c template::Lookup<'c>>,
    ) -> Ctx<'c> {
        let mut ctx = Ctx::new(&tool.secrets, lookup);
        for (k, v) in &tool.vars {
            ctx.set_str(k, v);
        }
        // An optional argument left out, without a default, is empty in the steps.
        for a in &cmd.args {
            ctx.set_str(&a.name, "");
        }
        for (k, v) in args {
            ctx.set_str(k, v);
        }
        ctx
    }

    /// What a dry run prints: each step with its values, secrets as •••.
    fn plan(&self, tool: &Tool, cmd: &Command, args: &BTreeMap<String, String>) -> Result<Done> {
        let mut ctx = self.base_ctx(tool, cmd, args, None);
        let mut lines = Vec::new();
        for (i, step) in cmd.step.iter().enumerate() {
            let line = describe(&mut ctx, tool, step)?;
            lines.push(format!("{}. {line}", i + 1));
            for name in step.pick.keys() {
                ctx.set_str(name, &format!("<{name}>"));
            }
            ctx.set_str("out", "<out>");
        }
        Ok(Done {
            values: Map::new(),
            text: lines.join("\n"),
        })
    }

    fn steps(
        &self,
        tool: &Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        _opts: &Opts,
    ) -> Result<Raw> {
        let lookup = |entry: &str| -> Result<String> {
            proc::secret_lookup(entry)?.with_context(|| {
                format!(
                    "secret {entry} missing from the keyring: poste tool login {}",
                    tool.name
                )
            })
        };
        let mut ctx = self.base_ctx(tool, cmd, args, Some(&lookup));
        let mut picked: Vec<String> = Vec::new();
        let mut last_json = Value::Null;
        let mut last_out = String::new();
        let result = (|| -> Result<()> {
            for (index, step) in cmd.step.iter().enumerate() {
                let timeout = Duration::from_secs(
                    step.timeout
                        .as_deref()
                        .map(spec::duration)
                        .transpose()?
                        .unwrap_or(30),
                );
                let (out, json) = self.step(&mut ctx, tool, step, timeout).map_err(|e| {
                    e.context(StepAt {
                        index: index + 1,
                        kind: step.kind().unwrap_or("?"),
                    })
                })?;
                for (name, path) in &step.pick {
                    let v = template::pick(&json, path)?;
                    ctx.set(name, v);
                    if !picked.contains(name) {
                        picked.push(name.clone());
                    }
                }
                ctx.set_str("out", &out);
                last_out = out;
                last_json = json;
            }
            Ok(())
        })();
        let mut hidden: Vec<String> = ctx.secrets.values().cloned().collect();
        for r in &cmd.redact {
            if let Some(v) = ctx.values.get(r) {
                let t = template::text(v);
                if !t.is_empty() {
                    hidden.push(t);
                }
            }
        }
        if let Err(e) = result {
            return Err(Masked {
                full: template::mask_with(&format!("{e:#}"), hidden.iter()),
                public: template::mask_with(&public_error(&e), hidden.iter()),
            }
            .into());
        }
        let mut values = Map::new();
        for name in &picked {
            let v = ctx.values.get(name).cloned().unwrap_or(Value::Null);
            let v = if cmd.redact.contains(name) {
                json!(MASK)
            } else {
                mask_value(&v, &hidden)
            };
            values.insert(name.clone(), v);
        }
        let text = match &cmd.show {
            Some(t) => ctx.expand(t)?,
            None if !values.is_empty() => {
                if values.len() == 1 {
                    template::text(values.values().next().unwrap())
                } else {
                    values
                        .iter()
                        .map(|(k, v)| format!("{k}: {}", template::text(v)))
                        .collect::<Vec<_>>()
                        .join("\n")
                }
            }
            None => last_out.trim_end().to_string(),
        };
        let text = template::mask_with(&text, hidden.iter());
        Ok(Raw {
            done: Done { values, text },
            last_json,
            hidden,
        })
    }

    fn step(
        &self,
        ctx: &mut Ctx,
        tool: &Tool,
        step: &Step,
        timeout: Duration,
    ) -> Result<(String, Value)> {
        match step.kind()? {
            "http" => {
                let h = step.http.as_ref().unwrap();
                http_step(self.env, ctx, tool, h, timeout)
            }
            "exec" => {
                let argv = step.exec.as_ref().unwrap();
                let argv = argv
                    .iter()
                    .map(|a| ctx.expand(a))
                    .collect::<Result<Vec<_>>>()?;
                let Some((prog, rest)) = argv.split_first() else {
                    bail!("exec: empty command");
                };
                let mut c = std::process::Command::new(prog);
                c.args(rest);
                for (k, v) in &step.env {
                    c.env(k, ctx.expand(v)?);
                }
                let out = proc::run(&mut c, None, timeout)?;
                finish(out, &step.ok_exit, prog)
            }
            "ssh" => {
                let s = step.ssh.as_ref().unwrap();
                let host = ctx.expand(&s.host)?;
                if host.starts_with('-') || host.is_empty() {
                    bail!("ssh: invalid host");
                }
                let line = s
                    .command
                    .iter()
                    .map(|a| ctx.expand(a).map(|v| poste_core::shell::word(&v)))
                    .collect::<Result<Vec<_>>>()?
                    .join(" ");
                let mut c = std::process::Command::new("ssh");
                c.args([
                    "-o",
                    "BatchMode=yes",
                    "-o",
                    "ConnectTimeout=10",
                    "--",
                    &host,
                    &line,
                ]);
                let out = proc::run(&mut c, None, timeout)?;
                finish(out, &step.ok_exit, "ssh")
            }
            "read" => {
                let r = step.read.as_ref().unwrap();
                let path = inside(self.env, &ctx.expand(&r.path)?, &ctx.expand(&r.root)?)?;
                let text = read_tail(&path, 1 << 20)?;
                let text = match r.tail {
                    Some(n) => {
                        let lines: Vec<&str> = text.lines().collect();
                        lines[lines.len().saturating_sub(n)..].join("\n")
                    }
                    None => text,
                };
                let json = serde_json::from_str(&text).unwrap_or(Value::Null);
                Ok((text, json))
            }
            "list" => {
                let l = step.list.as_ref().unwrap();
                let dir = inside(self.env, &ctx.expand(&l.dir)?, &ctx.expand(&l.root)?)?;
                let mut names: Vec<String> = std::fs::read_dir(&dir)
                    .with_context(|| format!("reading {}", dir.display()))?
                    .flatten()
                    .map(|e| e.file_name().to_string_lossy().into_owned())
                    .collect();
                names.sort();
                Ok((names.join("\n"), json!(names)))
            }
            "open" => {
                let target = ctx.expand(step.open.as_ref().unwrap())?;
                proc::spawn("xdg-open", &[target])?;
                Ok((String::new(), Value::Null))
            }
            "copy" => {
                let text = ctx.expand(step.copy.as_ref().unwrap())?;
                proc::copy(&text)?;
                Ok((String::new(), Value::Null))
            }
            "notify" => {
                let n = step.notify.as_ref().unwrap();
                let title = ctx.expand(&n.title)?;
                let body = ctx.expand(&n.body)?;
                proc::notify(&ctx.mask(&title), &ctx.mask(&body));
                Ok((String::new(), Value::Null))
            }
            other => bail!("unknown step {other}"),
        }
    }

    fn journal(
        &self,
        tool: &Tool,
        cmd: &Command,
        args: &BTreeMap<String, String>,
        via: Via,
        result: &Result<(Done, Vec<String>)>,
    ) {
        let (status, error, hidden) = match result {
            Ok((_, hidden)) => ("ok", None, hidden.clone()),
            Err(e) => {
                let msg = format!("{e:#}");
                let status = if msg == "not confirmed" {
                    "denied"
                } else {
                    "error"
                };
                (
                    status,
                    Some(msg.chars().take(300).collect::<String>()),
                    Vec::new(),
                )
            }
        };
        let args: Map<String, Value> = args
            .iter()
            .map(|(k, v)| (k.clone(), json!(template::mask_with(v, hidden.iter()))))
            .collect();
        let mut line = json!({
            "time": poste_core::time::now_rfc3339(),
            "tool": tool.name,
            "command": cmd.name,
            "args": args,
            "via": via.as_str(),
            "result": status,
        });
        if let Some(e) = error {
            line["error"] = json!(e);
        }
        let file = self.state_dir().join("calls.jsonl");
        let _ = std::fs::create_dir_all(self.state_dir());
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&file)
        {
            use std::io::Write;
            let _ = writeln!(f, "{line}");
        }
    }
}

struct Raw {
    done: Done,
    last_json: Value,
    hidden: Vec<String>,
}

fn mask_value(v: &Value, hidden: &[String]) -> Value {
    match v {
        Value::String(s) => Value::String(template::mask_with(s, hidden.iter())),
        Value::Array(a) => Value::Array(a.iter().map(|x| mask_value(x, hidden)).collect()),
        Value::Object(o) => Value::Object(
            o.iter()
                .map(|(k, x)| (k.clone(), mask_value(x, hidden)))
                .collect(),
        ),
        other => other.clone(),
    }
}

fn finish(out: proc::Output, ok_exit: &[i32], prog: &str) -> Result<(String, Value)> {
    let code = out.code.unwrap_or(-1);
    if code != 0 && !ok_exit.contains(&code) {
        let err = out.stderr_text();
        let err: String = err.chars().take(500).collect();
        return Err(Failure {
            public: format!("{prog} exited with {code}"),
            detail: if err.is_empty() {
                String::new()
            } else {
                format!(": {err}")
            },
        }
        .into());
    }
    let text = out.stdout_text();
    let json = serde_json::from_str(text.trim()).unwrap_or(Value::Null);
    Ok((text, json))
}

/// `path`, resolved (`~`, `..`, links), if it stays under `root`.
pub fn inside(env: &Env, path: &str, root: &str) -> Result<PathBuf> {
    let root_p = env.expand(root);
    let root_c = root_p
        .canonicalize()
        .with_context(|| format!("root {} not found", root_p.display()))?;
    let p = env.expand(path);
    let p = if p.is_relative() { root_c.join(p) } else { p };
    let c = p
        .canonicalize()
        .with_context(|| format!("{} not found", p.display()))?;
    if !c.starts_with(&root_c) {
        bail!("{} is outside {}", c.display(), root_c.display());
    }
    Ok(c)
}

/// At most the last `max` bytes of a file, from a line start.
pub fn read_tail(path: &Path, max: u64) -> Result<String> {
    use std::io::{Read, Seek, SeekFrom};
    let mut f = std::fs::File::open(path).with_context(|| format!("reading {}", path.display()))?;
    let len = f.metadata()?.len();
    let start = len.saturating_sub(max);
    f.seek(SeekFrom::Start(start))?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf)?;
    let mut text = String::from_utf8_lossy(&buf).into_owned();
    if start > 0 {
        if let Some(i) = text.find('\n') {
            text = text[i + 1..].to_string();
        }
    }
    Ok(text)
}

fn json_body(ctx: &mut Ctx, v: &toml::Value) -> Result<Value> {
    Ok(match v {
        toml::Value::String(s) => Value::String(ctx.expand(s)?),
        toml::Value::Integer(i) => json!(i),
        toml::Value::Float(f) => json!(f),
        toml::Value::Boolean(b) => json!(b),
        toml::Value::Datetime(d) => json!(d.to_string()),
        toml::Value::Array(a) => Value::Array(
            a.iter()
                .map(|x| json_body(ctx, x))
                .collect::<Result<Vec<_>>>()?,
        ),
        toml::Value::Table(t) => {
            let mut m = Map::new();
            for (k, x) in t {
                m.insert(k.clone(), json_body(ctx, x)?);
            }
            Value::Object(m)
        }
    })
}

/// Builds a request from an `http` declaration (auth included).
pub fn http_request(
    env: &Env,
    ctx: &mut Ctx,
    tool: &Tool,
    h: &Http,
    timeout: Duration,
) -> Result<HttpRequest> {
    let url = ctx.expand(&h.url)?;
    let mut headers: Vec<(String, String)> = Vec::new();
    if let Some(name) = &h.auth {
        let auth = tool
            .auth
            .get(name)
            .with_context(|| format!("no auth {name}"))?;
        headers.push(auth_header(env, ctx, tool, name, auth, timeout)?);
    }
    for (k, v) in &h.headers {
        headers.push((k.clone(), ctx.expand(v)?));
    }
    let mut body = None;
    let has_ct = |hs: &[(String, String)]| {
        hs.iter()
            .any(|(k, _)| k.eq_ignore_ascii_case("content-type"))
    };
    if let Some(j) = &h.json {
        body = Some(json_body(ctx, j)?.to_string());
        if !has_ct(&headers) {
            headers.push(("Content-Type".into(), "application/json".into()));
        }
    } else if !h.form.is_empty() {
        let mut parts = Vec::new();
        for (k, v) in &h.form {
            parts.push(format!(
                "{}={}",
                proc::form_encode(k),
                proc::form_encode(&ctx.expand(v)?)
            ));
        }
        body = Some(parts.join("&"));
        if !has_ct(&headers) {
            headers.push((
                "Content-Type".into(),
                "application/x-www-form-urlencoded".into(),
            ));
        }
    } else if let Some(b) = &h.body {
        body = Some(ctx.expand(b)?);
    }
    if !headers
        .iter()
        .any(|(k, _)| k.eq_ignore_ascii_case("accept"))
    {
        headers.push(("Accept".into(), "application/json".into()));
    }
    let method = h
        .method
        .clone()
        .unwrap_or_else(|| if body.is_some() { "POST" } else { "GET" }.into())
        .to_ascii_uppercase();
    if !method.chars().all(|c| c.is_ascii_uppercase()) {
        bail!("invalid method {method}");
    }
    Ok(HttpRequest {
        method,
        url,
        headers,
        body,
        timeout,
    })
}

fn http_step(
    env: &Env,
    ctx: &mut Ctx,
    tool: &Tool,
    h: &Http,
    timeout: Duration,
) -> Result<(String, Value)> {
    let mut req = http_request(env, ctx, tool, h, timeout)?;
    let host = host_of(&req.url);
    let mut all: Vec<Value> = Vec::new();
    let pages = h.paginate.as_ref().and_then(|p| p.max).unwrap_or(20);
    let mut n = 0;
    loop {
        let resp = proc::http(&req)?;
        let ok = if h.ok.is_empty() {
            (200..300).contains(&resp.status)
        } else {
            h.ok.contains(&resp.status)
        };
        if !ok {
            return Err(Failure {
                public: format!("{} {host} answered {}", req.method, resp.status),
                detail: short_error(&resp.body),
            }
            .into());
        }
        let json: Value = serde_json::from_str(&resp.body).unwrap_or(Value::Null);
        let Some(p) = &h.paginate else {
            return Ok((resp.body, json));
        };
        match template::pick(&json, &p.items)? {
            Value::Array(items) => all.extend(items),
            Value::Null => {}
            one => all.push(one),
        }
        n += 1;
        let next = template::text(&template::pick(&json, &p.next)?);
        if next.is_empty() || n >= pages {
            break;
        }
        let origin = origin_of(&req.url);
        let next = if next.starts_with('/') && !next.starts_with("//") {
            format!("{origin}{next}")
        } else {
            next
        };
        // Same scheme and host: the credentials never go elsewhere, nor in clear text.
        if origin_of(&next) != origin {
            bail!("pagination: the next page is not on {origin}");
        }
        req.url = next;
    }
    let json = Value::Array(all);
    Ok((json.to_string(), json))
}

/// A short reason from an error body (`message`, `error`, `error_description`).
fn short_error(body: &str) -> String {
    let Ok(v) = serde_json::from_str::<Value>(body) else {
        return String::new();
    };
    for k in ["error_description", "message", "error", "detail"] {
        if let Some(s) = v.get(k).and_then(Value::as_str) {
            let s: String = s.chars().take(200).collect();
            return format!(": {s}");
        }
    }
    String::new()
}

/// `https://host:port` of an address.
pub fn origin_of(url: &str) -> String {
    let (scheme, _) = url.split_once("://").unwrap_or(("", ""));
    format!(
        "{}://{}",
        scheme.to_ascii_lowercase(),
        host_of(url).to_ascii_lowercase()
    )
}

/// A failure whose `public` part may go to an agent; `detail` comes from the service or the
/// program (its error message, its stderr) and is for a person only.
#[derive(Debug)]
pub struct Failure {
    pub public: String,
    pub detail: String,
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}{}", self.public, self.detail)
    }
}

impl std::error::Error for Failure {}

/// What an agent may read of an error from a step: its kind, and the status or exit code.
pub fn public_error(e: &anyhow::Error) -> String {
    let step = e
        .downcast_ref::<StepAt>()
        .map(|s| format!("step {} ({}) failed", s.index, s.kind));
    let Some(step) = step else {
        return format!("{e:#}");
    };
    match e.downcast_ref::<Failure>() {
        Some(f) => format!("{step}: {}", f.public),
        None => step,
    }
}

/// A failure of the steps, secrets masked: in full for a person, `public` for an agent.
#[derive(Debug)]
pub struct Masked {
    pub full: String,
    pub public: String,
}

impl std::fmt::Display for Masked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.full)
    }
}

impl std::error::Error for Masked {}

/// Marks an error as coming from a step (`kind`, position from 1).
#[derive(Debug)]
pub struct StepAt {
    pub index: usize,
    pub kind: &'static str,
}

impl std::fmt::Display for StepAt {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} step", self.kind)
    }
}

pub fn host_of(url: &str) -> String {
    let rest = url.split_once("://").map(|x| x.1).unwrap_or(url);
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    host.rsplit('@').next().unwrap_or("").to_string()
}

fn auth_header(
    env: &Env,
    ctx: &mut Ctx,
    tool: &Tool,
    name: &str,
    auth: &Auth,
    timeout: Duration,
) -> Result<(String, String)> {
    Ok(match auth {
        Auth::Bearer { token } => (
            "Authorization".into(),
            format!("Bearer {}", ctx.expand(token)?),
        ),
        Auth::Basic { user, password } => {
            let raw = format!("{}:{}", ctx.expand(user)?, ctx.expand(password)?);
            (
                "Authorization".into(),
                format!("Basic {}", base64(raw.as_bytes())),
            )
        }
        Auth::Header { name, value } => (name.clone(), ctx.expand(value)?),
        Auth::Oidc { .. } => {
            let token = oidc_token(env, ctx, tool, name, auth, timeout)?;
            ctx.secrets
                .insert(format!("{name}-access-token"), token.clone());
            ("Authorization".into(), format!("Bearer {token}"))
        }
    })
}

/// An access token: the cached one while it is valid, otherwise a new one from the endpoint.
fn oidc_token(
    _env: &Env,
    ctx: &mut Ctx,
    tool: &Tool,
    name: &str,
    auth: &Auth,
    timeout: Duration,
) -> Result<String> {
    let Auth::Oidc {
        token_url,
        client_id,
        client_secret,
        grant,
        refresh_token,
        username,
        password,
        scope,
    } = auth
    else {
        unreachable!()
    };
    let entry = format!("{}/cache/{name}", tool.name);
    let now = poste_core::time::now_secs();
    // The cache: the access token while valid, and the refresh token the server last gave
    // (a server that rotates them revokes the one stored at login after its first use).
    let mut cached_refresh: Option<String> = None;
    if ctx.lookup.is_some() {
        if let Some(cached) = proc::secret_lookup(&entry)? {
            if let Ok(v) = serde_json::from_str::<Value>(&cached) {
                cached_refresh = v.get("refresh").and_then(Value::as_str).map(str::to_string);
                if let Some(r) = &cached_refresh {
                    ctx.secrets
                        .insert(format!("{name}-refresh-token"), r.clone());
                }
                let exp = v.get("expires").and_then(Value::as_u64).unwrap_or(0);
                if let Some(t) = v.get("token").and_then(Value::as_str) {
                    if exp > now + 30 {
                        return Ok(t.to_string());
                    }
                }
            }
        }
    }
    let mut form = vec![("client_id".to_string(), ctx.expand(client_id)?)];
    if let Some(s) = client_secret {
        form.push(("client_secret".into(), ctx.expand(s)?));
    }
    match grant {
        Grant::ClientCredentials => form.push(("grant_type".into(), "client_credentials".into())),
        Grant::RefreshToken => {
            let r = refresh_token
                .as_deref()
                .context("grant refresh_token needs refresh_token")?;
            form.push(("grant_type".into(), "refresh_token".into()));
            let r = match &cached_refresh {
                Some(c) => c.clone(),
                None => ctx.expand(r)?,
            };
            form.push(("refresh_token".into(), r));
        }
        Grant::Password => {
            form.push(("grant_type".into(), "password".into()));
            form.push((
                "username".into(),
                ctx.expand(
                    username
                        .as_deref()
                        .context("grant password needs username")?,
                )?,
            ));
            form.push((
                "password".into(),
                ctx.expand(
                    password
                        .as_deref()
                        .context("grant password needs password")?,
                )?,
            ));
        }
    }
    if let Some(s) = scope {
        form.push(("scope".into(), ctx.expand(s)?));
    }
    let body = form
        .iter()
        .map(|(k, v)| format!("{}={}", proc::form_encode(k), proc::form_encode(v)))
        .collect::<Vec<_>>()
        .join("&");
    let req = HttpRequest {
        method: "POST".into(),
        url: ctx.expand(token_url)?,
        headers: vec![
            (
                "Content-Type".into(),
                "application/x-www-form-urlencoded".into(),
            ),
            ("Accept".into(), "application/json".into()),
        ],
        body: Some(body),
        timeout,
    };
    let resp = proc::http(&req)?;
    if !(200..300).contains(&resp.status) {
        bail!(
            "token endpoint of {name} answered {}{}",
            resp.status,
            short_error(&resp.body)
        );
    }
    let v: Value = serde_json::from_str(&resp.body).context("token endpoint: not JSON")?;
    let token = v
        .get("access_token")
        .and_then(Value::as_str)
        .context("token endpoint: no access_token")?
        .to_string();
    let expires = now + v.get("expires_in").and_then(Value::as_u64).unwrap_or(60);
    let refresh = v
        .get("refresh_token")
        .and_then(Value::as_str)
        .map(str::to_string)
        .or(cached_refresh);
    if let Some(r) = &refresh {
        ctx.secrets
            .insert(format!("{name}-refresh-token"), r.clone());
    }
    let cached = json!({ "token": token, "expires": expires, "refresh": refresh }).to_string();
    let _ = proc::secret_store(
        &entry,
        &format!("poste tool {} {name} token", tool.name),
        &cached,
    );
    Ok(token)
}

fn base64(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::new();
    for chunk in data.chunks(3) {
        let b = [
            chunk[0],
            *chunk.get(1).unwrap_or(&0),
            *chunk.get(2).unwrap_or(&0),
        ];
        let n = (u32::from(b[0]) << 16) | (u32::from(b[1]) << 8) | u32::from(b[2]);
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(T[((n >> (18 - 6 * i)) & 63) as usize] as char);
            } else {
                out.push('=');
            }
        }
    }
    out
}

/// One line per step for a dry run.
fn describe(ctx: &mut Ctx, tool: &Tool, step: &Step) -> Result<String> {
    Ok(match step.kind()? {
        "http" => {
            let h = step.http.as_ref().unwrap();
            let method = h
                .method
                .clone()
                .unwrap_or_else(|| {
                    if h.json.is_some() || !h.form.is_empty() || h.body.is_some() {
                        "POST".into()
                    } else {
                        "GET".into()
                    }
                })
                .to_ascii_uppercase();
            let auth = h
                .auth
                .as_ref()
                .map(|a| format!(" (auth {a})"))
                .unwrap_or_default();
            let _ = tool;
            format!("http {method} {}{auth}", ctx.expand(&h.url)?)
        }
        "exec" => format!(
            "exec {}",
            step.exec
                .as_ref()
                .unwrap()
                .iter()
                .map(|a| ctx.expand(a).map(|v| poste_core::shell::word(&v)))
                .collect::<Result<Vec<_>>>()?
                .join(" ")
        ),
        "ssh" => {
            let s = step.ssh.as_ref().unwrap();
            format!(
                "ssh {} {}",
                ctx.expand(&s.host)?,
                s.command
                    .iter()
                    .map(|a| ctx.expand(a).map(|v| poste_core::shell::word(&v)))
                    .collect::<Result<Vec<_>>>()?
                    .join(" ")
            )
        }
        "read" => format!("read {}", ctx.expand(&step.read.as_ref().unwrap().path)?),
        "list" => format!("list {}", ctx.expand(&step.list.as_ref().unwrap().dir)?),
        "open" => format!("open {}", ctx.expand(step.open.as_ref().unwrap())?),
        "copy" => format!("copy {}", ctx.expand(step.copy.as_ref().unwrap())?),
        "notify" => format!(
            "notify {}",
            ctx.expand(&step.notify.as_ref().unwrap().title)?
        ),
        other => other.to_string(),
    })
}

/// An exclusive lock, released when dropped.
struct Lock(std::fs::File);

impl Lock {
    fn take(path: &Path) -> Result<Self> {
        use std::os::unix::io::AsRawFd;
        if let Some(d) = path.parent() {
            std::fs::create_dir_all(d)?;
        }
        let f = std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(path)
            .with_context(|| format!("lock {}", path.display()))?;
        // SAFETY: flock on a file descriptor we own.
        let r = unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) };
        if r != 0 {
            bail!("already running");
        }
        Ok(Lock(f))
    }
}

impl Drop for Lock {
    fn drop(&mut self) {
        use std::os::unix::io::AsRawFd;
        // SAFETY: same descriptor, still open.
        unsafe { libc::flock(self.0.as_raw_fd(), libc::LOCK_UN) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cmd(args: Vec<Arg>) -> Command {
        toml::from_str::<Command>("name = \"c\"")
            .map(|mut c| {
                c.args = args;
                c
            })
            .unwrap()
    }

    fn arg(name: &str) -> Arg {
        Arg {
            name: name.into(),
            ..Arg::default()
        }
    }

    #[test]
    fn arguments_in_order_by_name_and_defaults() {
        let mut since = arg("since");
        since.default = Some("1h".into());
        let mut opt = arg("filter");
        opt.optional = true;
        let c = cmd(vec![arg("service"), since, opt]);
        let a = parse_args(&c, &["api".into()]).unwrap();
        assert_eq!(a["service"], "api");
        assert_eq!(a["since"], "1h");
        assert!(!a.contains_key("filter"));
        let a = parse_args(&c, &["--since=2h".into(), "api".into(), "x".into()]).unwrap();
        assert_eq!(a["since"], "2h");
        assert_eq!(a["filter"], "x");
        assert!(parse_args(&c, &[]).is_err());
        assert!(parse_args(&c, &["--nope".into(), "1".into()]).is_err());
        assert!(parse_args(&c, &["a".into(), "b".into(), "c".into(), "d".into()]).is_err());
    }

    #[test]
    fn values_are_checked() {
        let mut a = arg("service");
        assert!(check_value(&a, "-rf", &[]).is_err());
        assert!(check_value(&a, "a\nb", &[]).is_err());
        assert!(check_value(&a, "api", &["api".into()]).is_ok());
        assert!(check_value(&a, "web", &["api".into()]).is_err());
        a.pattern = Some("[a-z]+".into());
        assert!(check_value(&a, "abc", &[]).is_ok());
        assert!(check_value(&a, "abc;rm", &[]).is_err());
        a.pattern = None;
        a.kind = ArgKind::Int;
        assert!(check_value(&a, "12", &[]).is_ok());
        assert!(check_value(&a, "x", &[]).is_err());
        a.kind = ArgKind::Duration;
        assert!(check_value(&a, "5m", &[]).is_ok());
        a.allow_dash = true;
        a.kind = ArgKind::Int;
        assert!(check_value(&a, "-3", &[]).is_ok());
    }

    #[test]
    fn paths_stay_under_their_root() {
        let d = tempfile::tempdir().unwrap();
        let env = Env::with_home(d.path());
        std::fs::create_dir_all(d.path().join("logs/sub")).unwrap();
        std::fs::write(d.path().join("logs/sub/a.log"), "x").unwrap();
        std::fs::write(d.path().join("secret.txt"), "x").unwrap();
        std::os::unix::fs::symlink(d.path().join("secret.txt"), d.path().join("logs/link"))
            .unwrap();
        assert!(inside(&env, "sub/a.log", "~/logs").is_ok());
        assert!(inside(&env, "~/logs/sub/a.log", "~/logs").is_ok());
        assert!(inside(&env, "../secret.txt", "~/logs").is_err());
        assert!(inside(&env, "link", "~/logs").is_err());
        assert!(inside(&env, "/etc/passwd", "~/logs").is_err());
    }

    #[test]
    fn base64_and_hosts() {
        assert_eq!(base64(b"user:pass"), "dXNlcjpwYXNz");
        assert_eq!(base64(b"a"), "YQ==");
        assert_eq!(base64(b"ab"), "YWI=");
        assert_eq!(
            host_of("https://u:p@example.com:8443/a?b"),
            "example.com:8443"
        );
    }

    #[test]
    fn tail_starts_at_a_line() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("l");
        std::fs::write(&f, "first line\nsecond\nthird\n").unwrap();
        assert_eq!(read_tail(&f, 13).unwrap(), "third\n");
        assert_eq!(read_tail(&f, 1000).unwrap(), "first line\nsecond\nthird\n");
    }
}
