//! `poste tool`: command line tools declared in `tool.toml` files (see docs/tool-format.md).
//!
//! poste brings the machinery, never a tool: the tools live in the data repository of a machine
//! (`<data>/tools/<name>/tool.toml`), their machine values in `~/.config/poste/tools/<name>.toml`,
//! their secrets in the keyring. One file gives a command line, launcher entries, island tiles
//! (probes) and MCP tools for agents, without a line of shell.

pub mod check;
pub mod launcher;
pub mod mcp;
pub mod probe;
pub mod proc;
pub mod run;
pub mod spec;
pub mod template;

use anyhow::{bail, Context, Result};
use poste_core::{config::Config, env::Env};
use run::{Opts, Runner, Via};
use serde_json::{json, Value};
use spec::{Command, Tool};

const USAGE: &str = "\
poste tool: command line tools declared in tool.toml files of the data repository

  poste tool <tool> <command> [args] [--json] [--dry-run] [--yes]
  poste tool <tool>                    the commands of a tool
  poste tool list [--json]             the tools of this machine
  poste tool check                     checks the tool.toml files
  poste tool probe [name…] [--json]    reads probes now
  poste tool watch [--all]             runs the probes that are due, writes their tiles (timer)
  poste tool login <tool> [secret]     stores a tool's secrets in the keyring
  poste tool launcher [tool command [args]]   launcher entries (JSON)
  poste tool mcp                       MCP server on stdio, for agents

Tools: <data>/tools/<name>/tool.toml (data = in ~/.config/poste/config.toml), and the folders of
POSTE_TOOL_PATH. Values of this machine: ~/.config/poste/tools/<name>.toml ([vars]).
Format: docs/tool-format.md of the poste repository.";

pub fn run(argv: &[String]) -> i32 {
    match main(argv) {
        Ok(code) => code,
        Err(e) => {
            eprintln!("poste tool: {e:#}");
            1
        }
    }
}

fn load_all() -> Result<(Env, Vec<Tool>, Vec<spec::Broken>)> {
    let env = Env::from_process()?;
    let cfg = Config::load(&env)?;
    let (tools, broken) = spec::discover(&env, &cfg);
    Ok((env, tools, broken))
}

/// The tools that pass `check`: a tool breaking a rule (an agent command without `output`, a
/// free value sent to a remote shell…) is never run, listed nor offered until it is fixed.
fn load() -> Result<(Env, Vec<Tool>, Vec<spec::Broken>)> {
    let (env, all, mut broken) = load_all()?;
    let mut tools = Vec::new();
    for t in &all {
        let errs = check::check(t, &all);
        if errs.is_empty() {
            tools.push(t.clone());
        } else {
            broken.push(spec::Broken {
                file: t.dir.join("tool.toml"),
                name: t.name.clone(),
                error: format!("{} (poste tool check)", errs.join("; ")),
                shadowed: false,
            });
        }
    }
    Ok((env, tools, broken))
}

fn take_flag(args: &mut Vec<String>, flag: &str) -> bool {
    let before = args.len();
    // Flags of poste tool stop at `--`: what follows belongs to the command.
    let end = args.iter().position(|a| a == "--").unwrap_or(args.len());
    let mut i = 0;
    let mut removed = 0;
    args.retain(|a| {
        let keep = !(i < end && a == flag);
        i += 1;
        if !keep {
            removed += 1;
        }
        keep
    });
    before != args.len() && removed > 0
}

fn main(argv: &[String]) -> Result<i32> {
    let mut args = argv.to_vec();
    let Some(first) = args.first().cloned() else {
        println!("{USAGE}");
        let (_, tools, _) = load()?;
        print_list(&tools);
        return Ok(0);
    };
    match first.as_str() {
        "-h" | "--help" | "help" => {
            println!("{USAGE}");
            Ok(0)
        }
        "list" => {
            let (_, tools, broken) = load()?;
            if take_flag(&mut args, "--json") {
                let v: Vec<Value> = tools.iter().map(tool_json).collect();
                println!("{}", Value::Array(v));
            } else {
                print_list(&tools);
                for b in &broken {
                    eprintln!("{}: {}", b.file.display(), b.error);
                }
            }
            Ok(0)
        }
        "check" => {
            let (env, tools, broken) = load_all()?;
            let mut bad = 0;
            for b in &broken {
                println!("{}: {}", env.display(&b.file), b.error);
                bad += 1;
            }
            for t in &tools {
                let errs = check::check(t, &tools);
                let file = env.display(&t.dir.join("tool.toml"));
                if errs.is_empty() {
                    println!("{file}: ok");
                }
                for e in &errs {
                    println!("{file}: {e}");
                }
                bad += errs.len();
            }
            if tools.is_empty() && broken.is_empty() {
                println!("no tool on this machine (<data>/tools/<name>/tool.toml)");
            }
            Ok(i32::from(bad > 0))
        }
        "probe" => {
            let (env, tools, _) = load()?;
            let json_out = take_flag(&mut args, "--json");
            let notify = take_flag(&mut args, "--notify");
            let refs: Vec<String> = args[1..].to_vec();
            let mut list = Vec::new();
            if refs.is_empty() {
                for t in &tools {
                    for p in &t.probe {
                        list.push((t, p));
                    }
                }
            } else {
                for r in &refs {
                    list.push(spec::find_probe(&tools, r)?);
                }
            }
            let mut code = 0;
            let mut out = Vec::new();
            for (t, p) in list {
                match probe::read(&env, t, p) {
                    Ok(r) => {
                        if !r.ok {
                            code = 1;
                        }
                        if notify {
                            let title = p
                                .tile
                                .as_ref()
                                .map(|x| x.label.clone())
                                .unwrap_or_else(|| format!("{} {}", t.name, p.name));
                            proc::notify(&title, &probe::detail(p, &r));
                        }
                        if json_out {
                            out.push(probe::summary(t, p, &r));
                        } else if run::agent_shell() {
                            // The detail may hold fields of a log: an agent gets the state only.
                            println!("{}.{}  {}", t.name, p.name, r.label);
                        } else {
                            println!("{}.{}  {}", t.name, p.name, probe::detail(p, &r));
                        }
                    }
                    Err(e) => {
                        code = 1;
                        if notify {
                            proc::notify(&format!("{} {}", t.name, p.name), "Error");
                        }
                        eprintln!("{e:#}");
                    }
                }
            }
            if json_out {
                println!("{}", Value::Array(out));
            }
            Ok(code)
        }
        "watch" => {
            let (env, tools, broken) = load()?;
            let force = take_flag(&mut args, "--all");
            let errors = probe::watch(&env, &tools, force);
            for b in &broken {
                eprintln!("{}: {}", b.file.display(), b.error);
            }
            for e in &errors {
                eprintln!("{e}");
            }
            Ok(i32::from(!errors.is_empty()))
        }
        "login" => {
            let (_, tools, _) = load()?;
            if run::agent_shell() {
                bail!("login is for a person in a terminal, not for an agent");
            }
            let name = args.get(1).context("poste tool login <tool> [secret]")?;
            let tool = find_tool(&tools, name)?;
            let only = args.get(2);
            let mut done = 0;
            for (secret, entry) in &tool.secrets {
                if only.is_some_and(|o| o != secret) {
                    continue;
                }
                eprintln!("{} {secret} (keyring entry {entry}):", tool.name);
                proc::secret_store_interactive(
                    entry,
                    &format!("poste tool {} {secret}", tool.name),
                )?;
                done += 1;
            }
            if done == 0 {
                bail!(
                    "{}: no secret{}",
                    tool.name,
                    only.map(|o| format!(" {o}")).unwrap_or_default()
                );
            }
            // Tokens obtained with the old secrets are dropped.
            for (auth, kind) in &tool.auth {
                if matches!(kind, spec::Auth::Oidc { .. }) {
                    proc::secret_clear(&format!("{}/cache/{auth}", tool.name))?;
                }
            }
            Ok(0)
        }
        "launcher" => {
            let (env, tools, _) = load()?;
            let runner = Runner {
                env: &env,
                tools: &tools,
            };
            let entries = match args.len() {
                1 => launcher::root(&runner),
                2 => launcher::message("poste tool launcher <tool> <command> [args]"),
                _ => {
                    let r = find_tool(&tools, &args[1]).and_then(|t| {
                        let c = find_command(t, &args[2])?;
                        launcher::sub(&runner, t, c, &args[3..])
                    });
                    r.unwrap_or_else(|e| launcher::message(&format!("{e:#}")))
                }
            };
            println!("{}", Value::Array(entries));
            Ok(0)
        }
        "mcp" => {
            let (env, tools, _) = load()?;
            let runner = Runner {
                env: &env,
                tools: &tools,
            };
            Ok(mcp::serve(&runner))
        }
        "run" => {
            args.remove(0);
            command(args)
        }
        _ => command(args),
    }
}

fn find_tool<'a>(tools: &'a [Tool], name: &str) -> Result<&'a Tool> {
    tools
        .iter()
        .find(|t| t.name == name)
        .with_context(|| format!("no tool {name} (poste tool list)"))
}

fn find_command<'a>(tool: &'a Tool, name: &str) -> Result<&'a Command> {
    tool.command(name).with_context(|| {
        format!(
            "{}: no command {name} (poste tool {})",
            tool.name, tool.name
        )
    })
}

fn tool_json(t: &Tool) -> Value {
    json!({
        "name": t.name,
        "description": t.description,
        "commands": t.command.iter().map(|c| json!({
            "name": c.name,
            "description": c.description,
            "args": c.args.iter().map(|a| json!({
                "name": a.name, "description": a.description, "choices": a.choices,
                "required": a.required(), "default": a.default,
            })).collect::<Vec<_>>(),
            "agent": c.agent,
            "confirm": c.confirm,
        })).collect::<Vec<_>>(),
        "probes": t.probe.iter().map(|p| json!({ "name": p.name, "description": p.description })).collect::<Vec<_>>(),
    })
}

fn signature(c: &Command) -> String {
    c.args
        .iter()
        .map(|a| {
            let inner = if a.choices.is_empty() {
                a.name.clone()
            } else {
                a.choices.join("|")
            };
            if a.required() {
                format!(" <{inner}>")
            } else {
                format!(" [{inner}]")
            }
        })
        .collect()
}

fn print_list(tools: &[Tool]) {
    if tools.is_empty() {
        println!("\nNo tool on this machine.");
        return;
    }
    for t in tools {
        println!("\n{}  {}", t.name, t.description);
        print_tool(t);
    }
}

fn print_tool(t: &Tool) {
    for c in &t.command {
        let marks = [(c.confirm, "confirm"), (c.agent, "agent")]
            .iter()
            .filter(|m| m.0)
            .map(|m| m.1)
            .collect::<Vec<_>>();
        let marks = if marks.is_empty() {
            String::new()
        } else {
            format!(" ({})", marks.join(", "))
        };
        println!("  {}{}  {}{marks}", c.name, signature(c), c.description);
    }
    for p in &t.probe {
        println!("  probe {}  {}", p.name, p.description);
    }
}

/// Asks in the terminal for the required arguments not given.
fn ask(runner: &Runner, tool: &Tool, cmd: &Command, given: &mut Vec<String>) -> Result<()> {
    use std::io::Write;
    while given.len() < cmd.args.len() {
        let a = &cmd.args[given.len()];
        if !a.required() {
            break;
        }
        if a.choices_from.is_some() {
            runner.requires_met(cmd)?;
        }
        let choices = runner.choices(tool, a)?;
        let hint = if choices.is_empty() {
            a.description.clone()
        } else {
            choices.join(", ")
        };
        eprint!(
            "{}{}: ",
            a.name,
            if hint.is_empty() {
                String::new()
            } else {
                format!(" ({hint})")
            }
        );
        std::io::stderr().flush()?;
        let mut line = String::new();
        if std::io::stdin().read_line(&mut line)? == 0 {
            bail!("cancelled");
        }
        let v = line.trim().to_string();
        run::check_value(a, &v, &choices)?;
        given.push(v);
    }
    Ok(())
}

fn command(mut args: Vec<String>) -> Result<i32> {
    let from_launcher = take_flag(&mut args, "--launcher");
    let asking = take_flag(&mut args, "--ask");
    let json_out = take_flag(&mut args, "--json");
    let dry_run = take_flag(&mut args, "--dry-run");
    let yes = take_flag(&mut args, "--yes");
    let (env, tools, broken) = load()?;
    let runner = Runner {
        env: &env,
        tools: &tools,
    };
    let name = args.first().context("poste tool <tool> <command>")?;
    // A usable tool of that name wins; otherwise a broken one says why there is none.
    if !tools.iter().any(|t| &t.name == name) {
        if let Some(b) = broken.iter().find(|b| !b.shadowed && &b.name == name) {
            bail!("{name} is not usable: {}", b.error);
        }
    }
    let tool = find_tool(&tools, name)?;
    let Some(cname) = args.get(1) else {
        println!("{}  {}", tool.name, tool.description);
        print_tool(tool);
        return Ok(0);
    };
    let cmd = find_command(tool, cname)?;
    let via = if run::agent_shell() {
        Via::Agent
    } else if from_launcher {
        Via::Launcher
    } else {
        Via::Cli
    };
    let mut given: Vec<String> = args[2..].to_vec();
    let result = (|| {
        if asking {
            ask(&runner, tool, cmd, &mut given)?;
        }
        let parsed = run::parse_args(cmd, &given)?;
        runner.run(tool, cmd, &parsed, via, &Opts { dry_run, yes })
    })();
    let code = match (via, result) {
        (Via::Launcher, Ok(done)) => {
            let title = format!("{} {}", tool.name, cmd.name);
            match cmd.display {
                spec::Display::Notify => {
                    proc::notify(
                        &title,
                        if done.text.is_empty() {
                            "Done"
                        } else {
                            &done.text
                        },
                    );
                }
                spec::Display::Copy => {
                    proc::copy(&done.text)?;
                    proc::notify(&title, "Copied");
                }
                spec::Display::Open => proc::spawn("xdg-open", &[done.text.trim().to_string()])?,
            }
            0
        }
        (Via::Launcher, Err(e)) => {
            proc::notify(
                &format!("{} {}: failed", tool.name, cmd.name),
                &format!("{e:#}"),
            );
            1
        }
        (Via::Agent, Ok(done)) => {
            // Same rule as the MCP server: the declared output only, cut at max_output.
            println!("{}", mcp::agent_text(cmd, done));
            0
        }
        (_, Ok(done)) => {
            if json_out && !dry_run {
                println!("{}", Value::Object(done.values));
            } else if !done.text.is_empty() {
                println!("{}", done.text);
            }
            0
        }
        (_, Err(e)) => {
            eprintln!("poste tool: {e:#}");
            1
        }
    };
    if asking {
        use std::io::Write;
        eprint!("\nEnter to close ");
        let _ = std::io::stderr().flush();
        let mut l = String::new();
        let _ = std::io::stdin().read_line(&mut l);
    }
    Ok(code)
}
