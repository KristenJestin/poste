//! `poste tool mcp`: an MCP server on stdio (JSON-RPC, one message per line) for agents.
//!
//! It offers the commands with `agent = true` and a read-only `probe_state`. An agent gets the
//! command's `output` values (or its `show` text), cut at `max_output`: never a raw response,
//! never a secret. A `confirm` command asks the user with an Allow/Deny notification.

use crate::probe;
use crate::run::{self, Opts, Runner, Via};
use crate::spec::{self, ArgKind, Command, Tool};
use serde_json::{json, Map, Value};
use std::io::{BufRead, Write};

const DEFAULT_MAX: usize = 4000;

fn tool_name(t: &Tool, c: &Command) -> String {
    format!("{}_{}", t.name, c.name)
}

/// The commands open to agents, by MCP name. Names may hold `_`, so two commands can meet on one
/// name (`db_admin` `list`, `db` `admin_list`): such a name is left out rather than run the wrong one.
fn agent_commands(tools: &[Tool]) -> Vec<(String, &Tool, &Command)> {
    let all: Vec<(String, &Tool, &Command)> = tools
        .iter()
        .flat_map(|t| {
            t.command
                .iter()
                .filter(|c| c.agent)
                .map(move |c| (tool_name(t, c), t, c))
        })
        .collect();
    all.iter()
        .filter(|(n, _, _)| all.iter().filter(|(m, _, _)| m == n).count() == 1)
        .cloned()
        .collect()
}

fn schema(runner: &Runner, tool: &Tool, cmd: &Command) -> Value {
    let mut props = Map::new();
    let mut required = Vec::new();
    for a in &cmd.args {
        let mut p = Map::new();
        p.insert(
            "type".into(),
            json!(if a.kind == ArgKind::Int {
                "integer"
            } else {
                "string"
            }),
        );
        if !a.description.is_empty() {
            p.insert("description".into(), json!(a.description));
        }
        // The last list known (never a request here: listing must not wait for a service);
        // the value is checked against the current list at run time anyway.
        let choices = runner.cached_choices(tool, a);
        if !choices.is_empty() {
            p.insert("enum".into(), json!(choices));
        }
        if let Some(pat) = &a.pattern {
            p.insert("pattern".into(), json!(format!("^(?:{pat})$")));
        }
        if let Some(d) = &a.default {
            p.insert("default".into(), json!(d));
        }
        if a.required() {
            required.push(a.name.clone());
        }
        props.insert(a.name.clone(), Value::Object(p));
    }
    json!({ "type": "object", "properties": props, "required": required, "additionalProperties": false })
}

fn list(runner: &Runner) -> Value {
    let mut tools = Vec::new();
    let mut probes = Vec::new();
    for (name, t, c) in agent_commands(runner.tools) {
        let mut desc = c.description.clone();
        if !t.description.is_empty() {
            desc = format!("{desc} ({}: {})", t.name, t.description);
        }
        if c.confirm {
            desc.push_str(" Asks the user to allow it.");
        }
        tools.push(json!({
            "name": name,
            "description": desc.trim(),
            "inputSchema": schema(runner, t, c),
        }));
    }
    for t in runner.tools {
        for p in &t.probe {
            probes.push(format!("{}.{}", t.name, p.name));
        }
    }
    if !probes.is_empty() {
        tools.push(json!({
            "name": "probe_state",
            "description": "State of a probe of this machine (read only): state, label, ok, age in seconds.",
            "inputSchema": {
                "type": "object",
                "properties": { "probe": { "type": "string", "enum": probes } },
                "required": ["probe"],
                "additionalProperties": false,
            },
        }));
    }
    json!({ "tools": tools })
}

fn text_result(text: String, is_error: bool) -> Value {
    json!({ "content": [{ "type": "text", "text": text }], "isError": is_error })
}

fn cut(s: String, max: usize) -> String {
    if s.chars().count() <= max {
        return s;
    }
    let mut out: String = s.chars().take(max).collect();
    out.push_str("\n[cut: output longer than max_output]");
    out
}

/// What an agent receives of a result: the `output` values (or the text), cut at `max_output`.
pub fn agent_text(cmd: &Command, done: run::Done) -> String {
    let text = if cmd.output.is_empty() {
        done.text
    } else {
        let picked: Map<String, Value> = cmd
            .output
            .iter()
            .map(|k| {
                (
                    k.clone(),
                    done.values.get(k).cloned().unwrap_or(Value::Null),
                )
            })
            .collect();
        Value::Object(picked).to_string()
    };
    cut(text, cmd.max_output.unwrap_or(DEFAULT_MAX))
}

fn call(runner: &Runner, params: &Value) -> Value {
    let name = params.get("name").and_then(Value::as_str).unwrap_or("");
    let args = params
        .get("arguments")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    if name == "probe_state" {
        let reference = args.get("probe").and_then(Value::as_str).unwrap_or("");
        return match spec::find_probe(runner.tools, reference)
            .and_then(|(t, p)| probe::read(runner.env, t, p).map(|r| probe::summary(t, p, &r)))
        {
            Ok(v) => text_result(v.to_string(), false),
            Err(e) => text_result(format!("{e:#}"), true),
        };
    }
    let found = agent_commands(runner.tools)
        .into_iter()
        .find(|(n, _, _)| n == name)
        .map(|(_, t, c)| (t, c));
    let Some((tool, cmd)) = found else {
        return text_result(format!("no tool {name}"), true);
    };
    let mut given = Vec::new();
    for (k, v) in &args {
        let v = match v {
            Value::String(s) => s.clone(),
            Value::Number(n) => n.to_string(),
            Value::Bool(b) => b.to_string(),
            _ => return text_result(format!("{k}: a string or a number"), true),
        };
        given.push(format!("--{k}={v}"));
    }
    let result = run::parse_args(cmd, &given)
        .and_then(|a| runner.run(tool, cmd, &a, Via::Agent, &Opts::default()));
    match result {
        Ok(done) => text_result(agent_text(cmd, done), false),
        Err(e) => text_result(cut(format!("{e:#}"), 1000), true),
    }
}

/// The answer to one message (`None` for a notification).
pub fn handle(runner: &Runner, msg: &Value) -> Option<Value> {
    let id = msg.get("id").cloned()?;
    let method = msg.get("method").and_then(Value::as_str).unwrap_or("");
    let params = msg.get("params").cloned().unwrap_or(Value::Null);
    let result = match method {
        "initialize" => {
            let version = params
                .get("protocolVersion")
                .and_then(Value::as_str)
                .unwrap_or("2025-06-18");
            json!({
                "protocolVersion": version,
                "capabilities": { "tools": {} },
                "serverInfo": { "name": "poste-tool", "version": env!("CARGO_PKG_VERSION") },
                "instructions": "Commands of this machine's tools. Results are filtered: you never get raw responses nor secrets.",
            })
        }
        "ping" => json!({}),
        "tools/list" => list(runner),
        "tools/call" => call(runner, &params),
        _ => {
            return Some(json!({
                "jsonrpc": "2.0",
                "id": id,
                "error": { "code": -32601, "message": format!("unknown method {method}") },
            }))
        }
    };
    Some(json!({ "jsonrpc": "2.0", "id": id, "result": result }))
}

/// Serves until stdin closes.
pub fn serve(runner: &Runner) -> i32 {
    let stdin = std::io::stdin();
    let mut stdout = std::io::stdout();
    for line in stdin.lock().lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        let reply = match serde_json::from_str::<Value>(&line) {
            Ok(msg) => handle(runner, &msg),
            Err(_) => Some(json!({
                "jsonrpc": "2.0",
                "id": null,
                "error": { "code": -32700, "message": "parse error" },
            })),
        };
        if let Some(r) = reply {
            if writeln!(stdout, "{r}")
                .and_then(|_| stdout.flush())
                .is_err()
            {
                break;
            }
        }
    }
    0
}
