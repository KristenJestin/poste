//! `poste tool check`: what the format alone cannot say (names, references, templates, rules
//! of safety), so that a mistake shows before a run.

use crate::spec::{self, Cond, Http, Step, Tool};
use crate::template;
use std::collections::BTreeSet;

/// The problems of a tool, one line each (empty: the tool is fine).
pub fn check(tool: &Tool, all: &[Tool]) -> Vec<String> {
    let mut errs = Vec::new();
    let mut e = |s: String| errs.push(s);
    if !template::valid_name(&tool.name) || tool.name.starts_with('-') {
        e(format!("invalid tool name {:?}", tool.name));
    }
    if spec::RESERVED.contains(&tool.name.as_str()) {
        e(format!(
            "{:?} is a command of poste tool: choose another name",
            tool.name
        ));
    }
    for name in tool.secrets.keys() {
        if tool.vars.contains_key(name) {
            e(format!("{name} is both a var and a secret"));
        }
    }
    for (name, auth) in &tool.auth {
        let templates: Vec<&String> = match auth {
            spec::Auth::Bearer { token } => vec![token],
            spec::Auth::Basic { user, password } => vec![user, password],
            spec::Auth::Header { name, value } => {
                if name.contains([':', '\n', '\r']) {
                    e(format!("auth {name}: invalid header name"));
                }
                vec![value]
            }
            spec::Auth::Oidc {
                token_url,
                client_id,
                client_secret,
                grant,
                refresh_token,
                username,
                password,
                scope,
            } => {
                if *grant == spec::Grant::RefreshToken && refresh_token.is_none() {
                    e(format!(
                        "auth {name}: grant refresh_token needs refresh_token"
                    ));
                }
                if *grant == spec::Grant::Password && (username.is_none() || password.is_none()) {
                    e(format!(
                        "auth {name}: grant password needs username and password"
                    ));
                }
                [Some(token_url), Some(client_id)]
                    .into_iter()
                    .chain([
                        client_secret.as_ref(),
                        refresh_token.as_ref(),
                        username.as_ref(),
                        password.as_ref(),
                        scope.as_ref(),
                    ])
                    .flatten()
                    .collect()
            }
        };
        let known: BTreeSet<String> = tool
            .vars
            .keys()
            .chain(tool.secrets.keys())
            .cloned()
            .collect();
        for t in templates {
            refs(&format!("auth {name}"), t, &known, &mut e);
        }
    }

    let mut seen = BTreeSet::new();
    for cmd in &tool.command {
        let at = format!("command {}", cmd.name);
        if !template::valid_name(&cmd.name) || cmd.name.starts_with('-') {
            e(format!("{at}: invalid name"));
        }
        if !seen.insert(cmd.name.clone()) {
            e(format!("{at}: declared twice"));
        }
        if cmd.step.is_empty() {
            e(format!("{at}: no step"));
        }
        let mut known: BTreeSet<String> = tool
            .vars
            .keys()
            .chain(tool.secrets.keys())
            .cloned()
            .collect();
        let mut arg_names = BTreeSet::new();
        let mut loose = BTreeSet::new();
        let mut optional_seen = false;
        for a in &cmd.args {
            if !template::valid_name(&a.name) {
                e(format!("{at}: invalid argument name {:?}", a.name));
            }
            if !arg_names.insert(a.name.clone()) {
                e(format!("{at}: argument {} declared twice", a.name));
            }
            if a.required() && optional_seen {
                e(format!(
                    "{at}: <{}> is required after an optional argument",
                    a.name
                ));
            }
            if !a.required() {
                optional_seen = true;
            }
            if let Some(p) = &a.pattern {
                if regex::Regex::new(p).is_err() {
                    e(format!("{at}: <{}>: invalid pattern", a.name));
                }
            }
            if let Some(from) = &a.choices_from {
                match tool.command(&from.command) {
                    None => e(format!("{at}: <{}>: no command {}", a.name, from.command)),
                    Some(c) if !c.args.is_empty() => e(format!(
                        "{at}: <{}>: choices_from needs a command without arguments",
                        a.name
                    )),
                    // The list is filled without asking: a command that must be confirmed would
                    // run unconfirmed.
                    Some(c) if c.confirm => e(format!(
                        "{at}: <{}>: choices_from needs a command without confirm",
                        a.name
                    )),
                    _ => {}
                }
                if let Err(x) = template::check_path(&from.pick) {
                    e(format!("{at}: <{}>: {x}", a.name));
                }
                if let Some(t) = &from.ttl {
                    if let Err(x) = spec::duration(t) {
                        e(format!("{at}: <{}>: ttl: {x}", a.name));
                    }
                }
            }
            if !a.choices.is_empty() && a.choices_from.is_some() {
                e(format!(
                    "{at}: <{}>: choices or choices_from, not both",
                    a.name
                ));
            }
            if let Some(d) = &a.default {
                let choices = a.choices.clone();
                if let Err(x) = crate::run::check_value(a, d, &choices) {
                    e(format!("{at}: default: {x}"));
                }
            }
            if !a.constrained() {
                loose.insert(a.name.clone());
            }
            known.insert(a.name.clone());
        }
        for r in &cmd.requires {
            if let Err(x) = spec::find_probe(all, r) {
                e(format!("{at}: requires {r}: {x}"));
            }
        }
        for (i, step) in cmd.step.iter().enumerate() {
            let sat = format!("{at}, step {}", i + 1);
            check_step(tool, step, &sat, &known, &loose, &mut e);
            for (name, path) in &step.pick {
                if !template::valid_name(name) {
                    e(format!("{sat}: invalid pick name {name:?}"));
                }
                if let Err(x) = template::check_path(path) {
                    e(format!("{sat}: pick {name}: {x}"));
                }
                known.insert(name.clone());
            }
            known.insert("out".into());
        }
        if let Some(s) = &cmd.show {
            refs(&format!("{at}: show"), s, &known, &mut e);
        }
        let picked: BTreeSet<&String> = cmd.step.iter().flat_map(|s| s.pick.keys()).collect();
        for o in cmd.output.iter().chain(cmd.redact.iter()) {
            if !picked.contains(o) {
                e(format!("{at}: {o} is not picked by a step"));
            }
        }
        if cmd.agent && cmd.output.is_empty() && cmd.show.is_none() {
            e(format!(
                "{at}: agent = true needs output (the picked values an agent may receive) or show"
            ));
        }
        if cmd.agent && cmd.show.is_some() && cmd.output.is_empty() {
            if let Some(show) = &cmd.show {
                if show.contains("{out}") {
                    e(format!(
                        "{at}: an agent would get the raw output through {{out}} in show: use output"
                    ));
                }
            }
        }
    }

    let mut seen = BTreeSet::new();
    for p in &tool.probe {
        let at = format!("probe {}", p.name);
        if !template::valid_name(&p.name) {
            e(format!("{at}: invalid name"));
        }
        if !seen.insert(p.name.clone()) {
            e(format!("{at}: declared twice"));
        }
        match (&p.source, p.sources.is_empty()) {
            (Some(_), false) => e(format!("{at}: source or sources, not both")),
            (None, true) => e(format!(
                "{at}: a source is needed (source, or named sources)"
            )),
            _ => {}
        }
        if p.source.is_some() && p.age.is_some() {
            e(format!(
                "{at}: age names one of sources: a single source gives its age already"
            ));
        }
        if let Some(a) = &p.age {
            if p.source.is_none() && !p.sources.contains_key(a) {
                e(format!("{at}: age: no source {a}"));
            }
        }
        if !p.sources.is_empty() && p.time.is_some() {
            e(format!("{at}: with sources, time goes in each source"));
        }
        let known: BTreeSet<String> = tool
            .vars
            .keys()
            .chain(tool.secrets.keys())
            .cloned()
            .collect();
        for (sname, src, time) in p.all_sources() {
            let at = if sname.is_empty() {
                at.clone()
            } else {
                if !template::valid_name(sname) {
                    e(format!("{at}: invalid source name {sname:?}"));
                }
                format!("{at}, source {sname}")
            };
            if let Err(x) = src.kind() {
                e(format!("{at}: {x}"));
            }
            if let Some(re) = &src.matches {
                match regex::Regex::new(re) {
                    Err(_) => e(format!("{at}: invalid match")),
                    Ok(re) => {
                        if let Some(t) = time {
                            if src.pick.is_empty() && !re.capture_names().flatten().any(|n| n == t)
                            {
                                e(format!("{at}: time = {t:?} is not a group of match"));
                            }
                        }
                    }
                }
            }
            for (name, path) in &src.pick {
                if let Err(x) = template::check_path(path) {
                    e(format!("{at}: pick {name}: {x}"));
                }
            }
            for t in [&src.log, &src.file, &src.journal].into_iter().flatten() {
                refs(&at, t, &known, &mut e);
            }
            for t in src.exec.iter().flatten() {
                refs(&at, t, &known, &mut e);
            }
            if let Some(h) = &src.http {
                check_http(tool, h, &at, &known, &mut e);
            }
        }
        if p.states.is_empty() {
            e(format!("{at}: no states"));
        }
        let names: BTreeSet<&String> = p
            .states
            .iter()
            .map(|s| &s.name)
            .chain([&p.default])
            .collect();
        for s in
            p.ok.iter()
                .chain(p.warn.iter())
                .chain(p.notify_on.iter())
                .chain(p.labels.keys())
        {
            if !names.contains(s) {
                e(format!("{at}: state {s} is not declared"));
            }
        }
        if let Some(d) = p.tile.as_ref().and_then(|t| t.open.as_ref()) {
            if !spec::valid_desktop(d) {
                e(format!(
                    "{at}: tile: open: {d} is not a .desktop entry name (letters, digits, . _ -)"
                ));
            }
        }
        if let Some(i) = p.tile.as_ref().and_then(|t| t.icon.as_ref()) {
            if let Err(x) = spec::tile_icon(&tool.dir, i) {
                e(format!("{at}: tile: icon: {x:#}"));
            }
        }
        if let Some(lit) = p.tile.as_ref().and_then(|t| t.lit.as_ref()) {
            for s in lit {
                if !names.contains(s) {
                    e(format!("{at}: tile: state {s} is not declared"));
                }
            }
        }
        for r in &p.states {
            for (k, c) in &r.when {
                let Some((src, key)) = p.split_key(k) else {
                    e(format!(
                        "{at}: state {}: {k}: name its source (<source>.{k}), one of {}",
                        r.name,
                        p.sources.keys().cloned().collect::<Vec<_>>().join(", ")
                    ));
                    continue;
                };
                let kind = p
                    .source_named(src)
                    .and_then(|x| x.kind().ok())
                    .unwrap_or("");
                let fact = if spec::is_fact(kind, key) { key } else { "" };
                let bad = match (fact, c) {
                    ("age_over" | "age_under", Cond::Str(d)) => {
                        spec::duration(d).err().map(|x| x.to_string())
                    }
                    ("age_over" | "age_under", _) => Some("a duration (\"10m\")".into()),
                    ("missing", Cond::Bool(_)) => None,
                    ("missing", _) => Some("true or false".into()),
                    ("exit" | "status", Cond::Int(_)) => None,
                    ("exit" | "status", _) => Some("a number".into()),
                    (_, Cond::Test(t)) => t
                        .matches
                        .as_deref()
                        .and_then(|m| regex::Regex::new(m).err())
                        .map(|_| "invalid matches".into()),
                    _ => None,
                };
                if let Some(b) = bad {
                    e(format!("{at}: state {}: {k}: {b}", r.name));
                }
            }
        }
        if let Some(d) = &p.notify_after {
            if let Err(x) = spec::duration(d) {
                e(format!("{at}: notify_after: {x}"));
            }
            if p.notify_on.is_empty() {
                e(format!("{at}: notify_after needs notify_on"));
            }
        }
        match &p.watch {
            Some(w) => {
                if let Err(x) = spec::duration(w) {
                    e(format!("{at}: watch: {x}"));
                }
            }
            None => {
                if p.tile.is_some() {
                    e(format!(
                        "{at}: a tile needs watch (how often it is updated)"
                    ));
                }
                if !p.notify_on.is_empty() {
                    e(format!("{at}: notify_on needs watch"));
                }
            }
        }
    }
    errs
}

fn refs(at: &str, template: &str, known: &BTreeSet<String>, e: &mut impl FnMut(String)) {
    match template::names(template) {
        Err(x) => e(format!("{at}: {x}")),
        Ok(names) => {
            for n in names {
                if !known.contains(&n) {
                    e(format!("{at}: unknown value {{{n}}}"));
                }
            }
        }
    }
}

fn check_http(
    tool: &Tool,
    h: &Http,
    at: &str,
    known: &BTreeSet<String>,
    e: &mut impl FnMut(String),
) {
    refs(at, &h.url, known, e);
    if let Some(a) = &h.auth {
        if !tool.auth.contains_key(a) {
            e(format!("{at}: no auth {a}"));
        }
    }
    for (k, v) in &h.headers {
        if k.contains([':', '\n', '\r']) {
            e(format!("{at}: invalid header name {k:?}"));
        }
        refs(at, v, known, e);
    }
    for v in h.form.values() {
        refs(at, v, known, e);
    }
    if let Some(b) = &h.body {
        refs(at, b, known, e);
    }
    let bodies = usize::from(h.json.is_some())
        + usize::from(!h.form.is_empty())
        + usize::from(h.body.is_some());
    if bodies > 1 {
        e(format!("{at}: one body: json, form or body"));
    }
    if let Some(j) = &h.json {
        let mut strings = Vec::new();
        collect(j, &mut strings);
        for s in strings {
            refs(at, &s, known, e);
        }
    }
    if let Some(p) = &h.paginate {
        for path in [&p.next, &p.items] {
            if let Err(x) = template::check_path(path) {
                e(format!("{at}: paginate: {x}"));
            }
        }
    }
}

fn collect(v: &toml::Value, out: &mut Vec<String>) {
    match v {
        toml::Value::String(s) => out.push(s.clone()),
        toml::Value::Array(a) => a.iter().for_each(|x| collect(x, out)),
        toml::Value::Table(t) => t.values().for_each(|x| collect(x, out)),
        _ => {}
    }
}

fn check_step(
    tool: &Tool,
    step: &Step,
    at: &str,
    known: &BTreeSet<String>,
    loose: &BTreeSet<String>,
    e: &mut impl FnMut(String),
) {
    let kind = match step.kind() {
        Ok(k) => k,
        Err(x) => return e(format!("{at}: {x}")),
    };
    if let Some(t) = &step.timeout {
        if let Err(x) = spec::duration(t) {
            e(format!("{at}: timeout: {x}"));
        }
    }
    if !step.env.is_empty() && kind != "exec" {
        e(format!("{at}: env is for exec steps only"));
    }
    if !step.ok_exit.is_empty() && !matches!(kind, "exec" | "ssh") {
        e(format!("{at}: ok_exit is for exec and ssh steps"));
    }
    for v in step.env.values() {
        refs(at, v, known, e);
    }
    match kind {
        "http" => check_http(tool, step.http.as_ref().unwrap(), at, known, e),
        "exec" => {
            let argv = step.exec.as_ref().unwrap();
            if argv.is_empty() {
                e(format!("{at}: exec needs a program"));
            }
            for (i, a) in argv.iter().enumerate() {
                refs(at, a, known, e);
                let names = template::names(a).unwrap_or_default();
                if i == 0 && !names.is_empty() {
                    e(format!(
                        "{at}: the program of exec cannot come from a value"
                    ));
                }
                for n in names {
                    if tool.secrets.contains_key(&n) {
                        e(format!(
                            "{at}: secret {{{n}}} on a command line (visible to every process): pass it in env"
                        ));
                    }
                }
            }
        }
        "ssh" => {
            let s = step.ssh.as_ref().unwrap();
            refs(at, &s.host, known, e);
            for n in template::names(&s.host).unwrap_or_default() {
                if loose.contains(&n) {
                    e(format!(
                        "{at}: ssh host from <{n}>, an argument without choices or pattern"
                    ));
                }
            }
            if s.command.is_empty() {
                e(format!("{at}: ssh needs a command"));
            }
            for a in &s.command {
                refs(at, a, known, e);
                for n in template::names(a).unwrap_or_default() {
                    if loose.contains(&n) {
                        e(format!(
                            "{at}: <{n}> goes to a remote shell: give it choices, choices_from, a pattern or a type"
                        ));
                    }
                    if tool.secrets.contains_key(&n) {
                        e(format!("{at}: secret {{{n}}} on a remote command line"));
                    }
                }
            }
        }
        "read" => {
            let r = step.read.as_ref().unwrap();
            refs(at, &r.path, known, e);
            refs(at, &r.root, known, e);
        }
        "list" => {
            let l = step.list.as_ref().unwrap();
            refs(at, &l.dir, known, e);
            refs(at, &l.root, known, e);
        }
        "open" => refs(at, step.open.as_ref().unwrap(), known, e),
        "copy" => refs(at, step.copy.as_ref().unwrap(), known, e),
        "notify" => {
            let n = step.notify.as_ref().unwrap();
            refs(at, &n.title, known, e);
            refs(at, &n.body, known, e);
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn tool(text: &str) -> Tool {
        Tool::parse(text, Path::new("/x/demo")).unwrap()
    }

    fn problems(text: &str) -> Vec<String> {
        let t = tool(text);
        check(&t, std::slice::from_ref(&t))
    }

    #[test]
    fn a_good_tool_has_no_problem() {
        let p = problems(
            r#"
[vars]
base = "https://example.com"
[secrets]
token = "demo/token"
[auth.api]
type = "bearer"
token = "{token}"

[[command]]
name = "services"
[[command.step]]
http = { url = "{base}/services", auth = "api" }
pick = { names = "items[].name" }

[[command]]
name = "status"
agent = true
output = ["status"]
requires = ["link"]
args = [{ name = "service", choices_from = { command = "services", pick = "names" } }]
show = "{service}: {status}"
[[command.step]]
http = { url = "{base}/services/{service}", auth = "api" }
pick = { status = "status" }

[[command]]
name = "logs"
args = [{ name = "service", choices = ["api"] }, { name = "since", default = "1h", type = "duration" }]
[[command.step]]
ssh = { host = "{base}", command = ["journalctl", "-u", "{service}", "--since", "{since}"] }

[[probe]]
name = "link"
source = { log = "~/x.log", match = '^(?P<time>\S+) (?P<event>\w+)' }
time = "time"
ok = ["up"]
watch = "30s"
notify_on = ["down"]
tile = { label = "Link", glyph = "x" }
states = [{ name = "up", when = { event = "up", age_under = "10m" } }, { name = "down" }]
"#,
        );
        assert!(p.is_empty(), "{p:#?}");
    }

    #[test]
    fn mistakes_are_found() {
        let p = problems(
            r#"
[secrets]
token = "demo/token"
[[command]]
name = "bad"
agent = true
args = [{ name = "free" }, { name = "n", optional = true }, { name = "after" }]
output = ["nothing"]
[[command.step]]
exec = ["tool", "--token", "{token}", "{unknown}"]
[[command.step]]
ssh = { host = "h", command = ["rm", "{free}"] }
[[command.step]]
http = { url = "https://example.com", auth = "none" }
env = { A = "b" }
[[probe]]
name = "p"
source = { exec = ["true"], match = "(" }
ok = ["nope"]
tile = { label = "P", open = "../bin/x" }
states = [{ name = "s", when = { age_over = "soon", exit = "zero" } }]
"#,
        );
        let all = p.join("\n");
        for needle in [
            "required after an optional",
            "nothing is not picked",
            "secret {token} on a command line",
            "unknown value {unknown}",
            "<free> goes to a remote shell",
            "no auth none",
            "env is for exec steps only",
            "invalid match",
            "state nope is not declared",
            "a tile needs watch",
            "age_over",
            "exit: a number",
            "open: ../bin/x is not a .desktop entry name",
        ] {
            assert!(all.contains(needle), "missing {needle:?} in:\n{all}");
        }
    }

    #[test]
    fn reserved_names() {
        let t = Tool::parse("", Path::new("/x/check")).unwrap();
        assert!(check(&t, &[])
            .iter()
            .any(|e| e.contains("choose another name")));
    }
}
