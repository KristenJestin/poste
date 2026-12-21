//! Entries of the launcher's "Tools" extension (docs/launcher-format.md).
//!
//! `poste tool launcher`: one entry per command and per probe of every tool. A command whose
//! next argument has choices opens a sub-list of them (`poste tool launcher <tool> <command>
//! <given…>`); a free argument opens a terminal that asks for it; a `confirm` command ends on
//! a "Confirm" entry.

use crate::probe;
use crate::run::Runner;
use crate::spec::{Command, Tool};
use anyhow::{Context, Result};
use poste_core::shell::word;
use serde_json::{json, Value};

const DEFAULT_ICON: &str = "󱁤";

fn title(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
        None => String::new(),
    }
}

fn line(words: &[&str]) -> String {
    words.iter().map(|w| word(w)).collect::<Vec<_>>().join(" ")
}

/// What Enter does on a command, given the first arguments already chosen.
fn action(runner: &Runner, tool: &Tool, cmd: &Command, given: &[String]) -> Value {
    let mut base: Vec<&str> = vec!["poste", "tool"];
    let next = cmd.args.get(given.len());
    let needs_input = next.is_some_and(|a| a.required());
    let chooses = next.is_some_and(|a| !a.choices.is_empty() || a.choices_from.is_some());
    let mut words: Vec<&str> = vec![tool.name.as_str(), cmd.name.as_str()];
    words.extend(given.iter().map(String::as_str));
    if needs_input && chooses || (!needs_input && cmd.confirm) {
        base.push("launcher");
        base.extend(words);
        return json!({ "type": "submenu", "command": line(&base) });
    }
    if needs_input {
        // A free value: a terminal asks for the rest.
        base.extend(["run", "--ask"]);
        base.extend(words);
        return json!({
            "type": "terminal",
            "command": line(&base),
            "title": format!("{} {}", tool.name, cmd.name),
        });
    }
    let _ = runner;
    base.extend(["run", "--launcher"]);
    base.extend(words);
    json!({ "type": "command", "command": line(&base) })
}

fn command_entry(runner: &Runner, tool: &Tool, cmd: &Command) -> Value {
    let icon = tool.icon.clone().unwrap_or_else(|| DEFAULT_ICON.into());
    let subtitle = if cmd.description.is_empty() {
        tool.description.clone()
    } else {
        cmd.description.clone()
    };
    json!({
        "id": format!("{}.{}", tool.name, cmd.name),
        "name": format!("{} {}", title(&tool.name), cmd.name),
        "subtitle": subtitle,
        "icon": icon,
        "keywords": [tool.name, cmd.name],
        "verb": "Run",
        "action": action(runner, tool, cmd, &[]),
    })
}

/// The root list: every command, every probe, and a login entry for tools with secrets.
pub fn root(runner: &Runner) -> Vec<Value> {
    let mut out = Vec::new();
    for tool in runner.tools {
        for cmd in &tool.command {
            out.push(command_entry(runner, tool, cmd));
        }
        for p in &tool.probe {
            // The last state written by the timer: the list never waits for a slow source.
            let subtitle = match probe::last(runner.env, tool, p) {
                Some((label, Some(age))) => format!("{label} · {}", probe::age_text(age)),
                Some((label, None)) => label,
                None if p.watch.is_some() => "Not read yet".to_string(),
                None => p.description.clone(),
            };
            let icon = p
                .tile
                .as_ref()
                .map(|t| t.glyph.clone())
                .filter(|g| !g.is_empty())
                .unwrap_or_else(|| DEFAULT_ICON.into());
            let name = p
                .tile
                .as_ref()
                .map(|t| t.label.clone())
                .unwrap_or_else(|| format!("{} {}", title(&tool.name), p.name));
            out.push(json!({
                "id": format!("{}.probe.{}", tool.name, p.name),
                "name": name,
                "subtitle": subtitle,
                "icon": icon,
                "keywords": [tool.name, p.name, "probe"],
                "verb": "Refresh",
                "action": { "type": "command", "command": line(&["poste", "tool", "probe", "--notify", &format!("{}.{}", tool.name, p.name)]) },
            }));
        }
        if !tool.secrets.is_empty() {
            out.push(json!({
                "id": format!("{}.login", tool.name),
                "name": format!("{} login", title(&tool.name)),
                "subtitle": "Store this tool's secrets in the keyring",
                "icon": "󰌆",
                "keywords": [tool.name, "login", "secret", "password"],
                "action": { "type": "terminal", "command": line(&["poste", "tool", "login", &tool.name]), "title": format!("{} login", tool.name) },
            }));
        }
    }
    out
}

/// The sub-list of a command after the arguments `given`: the next argument's choices, or the
/// confirmation entry.
pub fn sub(runner: &Runner, tool: &Tool, cmd: &Command, given: &[String]) -> Result<Vec<Value>> {
    let icon = tool.icon.clone().unwrap_or_else(|| DEFAULT_ICON.into());
    let next = cmd.args.get(given.len()).filter(|a| a.required());
    let Some(arg) = next else {
        let mut words: Vec<&str> = vec![
            "poste",
            "tool",
            "run",
            "--launcher",
            "--yes",
            &tool.name,
            &cmd.name,
        ];
        words.extend(given.iter().map(String::as_str));
        let what = std::iter::once(cmd.name.as_str())
            .chain(given.iter().map(String::as_str))
            .collect::<Vec<_>>()
            .join(" ");
        return Ok(vec![json!({
            "id": "confirm",
            "name": format!("Confirm: {} {what}", tool.name),
            "subtitle": cmd.description,
            "icon": "󰄬",
            "verb": "Run",
            "action": { "type": "command", "command": line(&words) },
        })]);
    };
    runner.requires_met(cmd)?;
    let choices = runner
        .choices(tool, arg)
        .with_context(|| format!("choices of <{}>", arg.name))?;
    Ok(choices
        .into_iter()
        .map(|c| {
            let mut g = given.to_vec();
            g.push(c.clone());
            json!({
                "id": c,
                "name": c,
                "subtitle": arg.description,
                "icon": icon,
                "action": action(runner, tool, cmd, &g),
            })
        })
        .collect())
}

/// A one-entry list that says what went wrong (the launcher's way to show an error).
pub fn message(text: &str) -> Vec<Value> {
    vec![json!({ "id": "error", "name": text, "icon": "󰀦" })]
}
