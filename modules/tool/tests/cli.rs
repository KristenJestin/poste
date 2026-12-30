//! The binary end to end, on an invented tool in a temporary HOME: a fake keyring and a fake
//! notify-send at the head of the PATH, a small HTTP server on 127.0.0.1. Never the real
//! keyring, never a real notification.

use serde_json::{json, Value};
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex};

const SECRET: &str = "tok-0123456789";

struct Fx {
    _d: tempfile::TempDir,
    home: PathBuf,
    bin: PathBuf,
    data: PathBuf,
    port: u16,
    seen: Arc<Mutex<Vec<String>>>,
}

fn write(p: &Path, s: &str) {
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(p, s).unwrap();
}

fn script(p: &Path, s: &str) {
    write(p, s);
    fs::set_permissions(p, fs::Permissions::from_mode(0o755)).unwrap();
}

/// Answers each request: `/services` a list, `/services/<x>` a status (checking the bearer
/// token), `/echo` the token back, anything else 404. Records "METHOD path auth" lines.
fn server(seen: Arc<Mutex<Vec<String>>>) -> u16 {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    let me = port;
    std::thread::spawn(move || {
        for s in l.incoming() {
            let Ok(mut s) = s else { continue };
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut first = String::new();
            r.read_line(&mut first).unwrap();
            let mut auth = String::new();
            let mut len = 0usize;
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end().to_string();
                if h.is_empty() {
                    break;
                }
                let (k, v) = h.split_once(": ").unwrap_or((&h, ""));
                if k.eq_ignore_ascii_case("authorization") {
                    auth = v.to_string();
                }
                if k.eq_ignore_ascii_case("content-length") {
                    len = v.parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let parts: Vec<&str> = first.split_whitespace().collect();
            let (method, path) = (parts[0], parts[1]);
            seen.lock().unwrap().push(format!(
                "{method} {path} {auth} {}",
                String::from_utf8_lossy(&body)
            ));
            let ok_auth = auth == format!("Bearer {SECRET}");
            let port = me;
            let (code, out) = match path {
                _ if !ok_auth => (401, json!({"error": "unauthorized"})),
                "/services" => (200, json!({"items": [{"name": "api"}, {"name": "worker"}]})),
                "/pages/1" => (
                    200,
                    json!({"items": [1, 2], "next": format!("http://127.0.0.1:{port}/pages/2")}),
                ),
                "/pages/2" => (200, json!({"items": [3], "next": "/pages/3"})),
                "/pages/3" => (
                    200,
                    json!({"items": [4], "next": "https://127.0.0.1/pages/4"}),
                ),
                "/pages/9" => (200, json!({"items": [9], "next": null})),
                "/echo" => (200, json!({"token": SECRET, "note": "ok"})),
                p if p.starts_with("/services/") => {
                    (200, json!({"status": "running", "name": &p[10..]}))
                }
                _ => (404, json!({"message": "no such thing"})),
            };
            let out = out.to_string();
            let _ = write!(
                s,
                "HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}",
                out.len()
            );
        }
    });
    port
}

fn fx() -> Fx {
    let d = tempfile::tempdir().unwrap();
    let home = d.path().join("home");
    let bin = d.path().join("bin");
    let data = d.path().join("data");
    fs::create_dir_all(&home).unwrap();
    write(
        &home.join(".config/poste/config.toml"),
        &format!("data = \"{}\"\n", data.display()),
    );
    // Keyring: one secret, `store` appends to a file.
    script(
        &bin.join("secret-tool"),
        &format!(
            "#!/bin/sh\ncase \"$1 $3\" in\n  \"lookup demo/token\") printf %s '{SECRET}' ;;\n  \"store \"*) cat >> \"$HOME/stored\" ;;\n  *) exit 1 ;;\nesac\n"
        ),
    );
    // Notifications: logged; the answer to a question is in $HOME/answer.
    script(
        &bin.join("notify-send"),
        "#!/bin/sh\nfor a; do last2=\"$last\"; last=\"$a\"; done\necho \"$last2 | $last\" >> \"$HOME/notified\"\ncase \"$*\" in *--wait*) cat \"$HOME/answer\" 2>/dev/null ;; esac\n",
    );
    let seen = Arc::new(Mutex::new(Vec::new()));
    let port = server(seen.clone());
    Fx {
        _d: d,
        home,
        bin,
        data,
        port,
        seen,
    }
}

impl Fx {
    fn tool(&self, name: &str, text: &str) {
        write(&self.data.join(format!("tools/{name}/tool.toml")), text);
    }

    fn cmd(&self, args: &[&str]) -> Command {
        let mut c = Command::new(env!("CARGO_BIN_EXE_poste-tool"));
        c.args(args)
            .env("HOME", &self.home)
            .env("PATH", format!("{}:/usr/bin:/bin", self.bin.display()))
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("XDG_DATA_HOME")
            .env_remove("XDG_STATE_HOME")
            .env_remove("XDG_CACHE_HOME")
            .env_remove("POSTE_TOOL_PATH");
        for v in [
            "CLAUDECODE",
            "CODEX_SANDBOX",
            "CODEX_SANDBOX_NETWORK_DISABLED",
            "POSTE_AGENT",
        ] {
            c.env_remove(v);
        }
        c.stdin(Stdio::null());
        c
    }

    fn run(&self, args: &[&str]) -> (i32, String, String) {
        let o = self.cmd(args).output().unwrap();
        (
            o.status.code().unwrap_or(-1),
            String::from_utf8_lossy(&o.stdout).into_owned(),
            String::from_utf8_lossy(&o.stderr).into_owned(),
        )
    }

    fn agent(&self, args: &[&str]) -> (i32, String, String) {
        let o = self.cmd(args).env("CLAUDECODE", "1").output().unwrap();
        (
            o.status.code().unwrap_or(-1),
            String::from_utf8_lossy(&o.stdout).into_owned(),
            String::from_utf8_lossy(&o.stderr).into_owned(),
        )
    }

    fn read(&self, rel: &str) -> String {
        fs::read_to_string(self.home.join(rel)).unwrap_or_default()
    }
}

fn demo(fx: &Fx) {
    fx.tool(
        "demo",
        &format!(
            r#"
description = "An invented service"

[vars]
base = "http://127.0.0.1:{port}"
logs = "~/logs"

[secrets]
token = "demo/token"

[auth.api]
type = "bearer"
token = "{{token}}"

[[command]]
name = "services"
description = "The services"
[[command.step]]
http = {{ url = "{{base}}/services", auth = "api" }}
pick = {{ names = "items[].name" }}

[[command]]
name = "status"
description = "State of a service"
agent = true
output = ["status"]
args = [{{ name = "service", choices_from = {{ command = "services", pick = "items[].name" }} }}]
show = "{{service}}: {{status}}"
[[command.step]]
http = {{ url = "{{base}}/services/{{service}}", auth = "api" }}
pick = {{ status = "status" }}

[[command]]
name = "echo"
description = "Gets something holding the token"
[[command.step]]
http = {{ url = "{{base}}/echo", auth = "api" }}
pick = {{ token_seen = "token", note = "note" }}

[[command]]
name = "pages"
[[command.step]]
http = {{ url = "{{base}}/pages/1", auth = "api", paginate = {{ next = "next", items = "items" }} }}

[[command]]
name = "short"
[[command.step]]
http = {{ url = "{{base}}/pages/1", auth = "api", paginate = {{ next = "next", items = "items", max = 2 }} }}

[[command]]
name = "broken"
description = "Fails with a message from the service"
agent = true
output = ["x"]
[[command.step]]
http = {{ url = "{{base}}/nothing", auth = "api" }}
pick = {{ x = "x" }}

[[command]]
name = "missing"
[[command.step]]
http = {{ url = "{{base}}/nothing", auth = "api" }}

[[command]]
name = "env"
description = "A secret through the environment"
[[command.step]]
exec = ["printenv", "T"]
env = {{ T = "{{token}}" }}

[[command]]
name = "restart"
description = "Restarts a service"
confirm = true
args = [{{ name = "service", choices = ["api", "worker"] }}]
[[command.step]]
http = {{ method = "POST", url = "{{base}}/services/{{service}}", auth = "api", json = {{ action = "restart", who = "{{service}}" }} }}
pick = {{ status = "status" }}

[[command]]
name = "tail"
args = [{{ name = "file", pattern = "[a-z]+\\.log" }}]
[[command.step]]
read = {{ path = "{{file}}", root = "{{logs}}", tail = 1 }}

[[command]]
name = "peek"
args = [{{ name = "path" }}]
[[command.step]]
read = {{ path = "{{path}}", root = "{{logs}}" }}

[[probe]]
name = "link"
description = "The tunnel"
source = {{ log = "{{logs}}/link-*.log", match = '^(?P<time>\S+ \S+) state=(?P<event>\w+)' }}
time = "time"
ok = ["up"]
warn = ["stale"]
labels = {{ up = "Connected", down = "Down", stale = "Stale" }}
watch = "30s"
notify_on = ["down"]
tile = {{ label = "Link", glyph = "L" }}
states = [
  {{ name = "down", when = {{ event = "down" }} }},
  {{ name = "stale", when = {{ age_over = "10m" }} }},
  {{ name = "up", when = {{ event = "up" }} }},
  {{ name = "none", when = {{ missing = true }} }},
]
"#,
            port = fx.port
        ),
    );
}

fn now_local(offset_secs: i64) -> String {
    let out = Command::new("date")
        .args([
            "-d",
            &format!("@{}", poste_now() - offset_secs),
            "+%Y-%m-%d %H:%M:%S",
        ])
        .output()
        .unwrap();
    String::from_utf8_lossy(&out.stdout).trim().to_string()
}

fn poste_now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
}

#[test]
fn check_finds_a_good_tool_and_a_broken_one() {
    let fx = fx();
    demo(&fx);
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("demo/tool.toml: ok"), "{out}");
    fx.tool("broken", "[[command]]\nname = \"x\"\nsurprise = 1\n");
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 1);
    assert!(out.contains("surprise"), "{out}");
}

#[test]
fn a_command_runs_with_its_secret_and_shows_what_it_picked() {
    let fx = fx();
    demo(&fx);
    let (code, out, err) = fx.run(&["demo", "status", "api"]);
    assert_eq!(code, 0, "{err}");
    assert_eq!(out.trim(), "api: running");
    // choices_from: the list came from the services command.
    let (code, _, err) = fx.run(&["demo", "status", "db"]);
    assert_eq!(code, 1);
    assert!(err.contains("not one of api, worker"), "{err}");
    let (_, out, _) = fx.run(&["demo", "status", "worker", "--json"]);
    assert_eq!(
        serde_json::from_str::<Value>(&out).unwrap(),
        json!({"status": "running"})
    );
    let seen = fx.seen.lock().unwrap().join("\n");
    assert!(
        seen.contains(&format!("GET /services/api Bearer {SECRET}")),
        "{seen}"
    );
}

#[test]
fn secrets_never_show() {
    let fx = fx();
    demo(&fx);
    let (code, out, err) = fx.run(&["demo", "echo"]);
    assert_eq!(code, 0, "{err}");
    assert!(!out.contains(SECRET), "{out}");
    assert!(out.contains("token_seen: •••"), "{out}");
    let (_, out, _) = fx.run(&["demo", "echo", "--json"]);
    assert!(!out.contains(SECRET));
    let (code, out, _) = fx.run(&["demo", "env"]);
    assert_eq!(code, 0);
    assert_eq!(out.trim(), "•••");
    let (_, out, _) = fx.run(&["demo", "restart", "api", "--dry-run"]);
    assert!(out.contains("http POST http://127.0.0.1"), "{out}");
    assert!(!out.contains(SECRET));
    let journal = fx.read(".local/state/poste/tool/calls.jsonl");
    assert!(journal.contains("\"command\":\"echo\""), "{journal}");
    assert!(!journal.contains(SECRET));
}

#[test]
fn http_errors_are_explained() {
    let fx = fx();
    demo(&fx);
    let (code, _, err) = fx.run(&["demo", "missing"]);
    assert_eq!(code, 1);
    assert!(err.contains("answered 404: no such thing"), "{err}");
}

#[test]
fn a_confirmed_command_asks_without_a_terminal() {
    let fx = fx();
    demo(&fx);
    write(&fx.home.join("answer"), "deny\n");
    let (code, _, err) = fx.run(&["run", "--launcher", "demo", "restart", "api"]);
    assert_eq!(code, 1);
    assert!(
        fx.read("notified").contains("Run demo restart api?"),
        "{err}"
    );
    assert!(!fx
        .seen
        .lock()
        .unwrap()
        .iter()
        .any(|l| l.starts_with("POST")));
    write(&fx.home.join("answer"), "allow\n");
    let (code, _, err) = fx.run(&["run", "--launcher", "demo", "restart", "worker"]);
    assert_eq!(code, 0, "{err}");
    let seen = fx.seen.lock().unwrap().join("\n");
    assert!(
        seen.contains("POST /services/worker") && seen.contains(r#""action":"restart""#),
        "{seen}"
    );
    // The launcher shows the result as a notification.
    assert!(fx.read("notified").contains("demo restart | running"));
    let journal = fx.read(".local/state/poste/tool/calls.jsonl");
    assert!(journal.contains("\"result\":\"denied\""), "{journal}");
}

#[test]
fn an_agent_gets_only_what_is_open_to_it() {
    let fx = fx();
    demo(&fx);
    let (code, _, err) = fx.agent(&["demo", "echo"]);
    assert_eq!(code, 1);
    assert!(err.contains("not open to agents"), "{err}");
    let (code, out, _) = fx.agent(&["demo", "status", "api"]);
    assert_eq!(code, 0);
    assert_eq!(
        serde_json::from_str::<Value>(&out).unwrap(),
        json!({"status": "running"})
    );
    let (code, _, err) = fx.agent(&["demo", "restart", "api", "--yes"]);
    assert_eq!(code, 1);
    assert!(err.contains("not open to agents"), "{err}");
    let (code, _, err) = fx.agent(&["login", "demo"]);
    assert_eq!(code, 1);
    assert!(err.contains("not for an agent"), "{err}");
}

#[test]
fn reads_stay_under_their_root() {
    let fx = fx();
    demo(&fx);
    write(&fx.home.join("logs/app.log"), "one\ntwo\n");
    write(&fx.home.join("private.txt"), "keep out");
    let (code, out, _) = fx.run(&["demo", "tail", "app.log"]);
    assert_eq!((code, out.trim()), (0, "two"));
    let (code, _, err) = fx.run(&["demo", "tail", "../private.txt"]);
    assert_eq!(code, 1);
    assert!(err.contains("does not match"), "{err}");
    let (code, _, err) = fx.run(&["demo", "peek", "../private.txt"]);
    assert_eq!(code, 1);
    assert!(err.contains("is outside"), "{err}");
    let (code, _, err) = fx.run(&["demo", "peek", "-x"]);
    assert_eq!(code, 1);
    assert!(err.contains("starting with '-'"), "{err}");
}

#[test]
fn probes_tiles_and_notifications() {
    let fx = fx();
    demo(&fx);
    let (code, out, _) = fx.run(&["probe", "link"]);
    assert_eq!((code, out.trim()), (1, "demo.link  none"));
    write(
        &fx.home.join("logs/link-1.log"),
        &format!("{} state=up\nnoise\n", now_local(120)),
    );
    let (code, out, _) = fx.run(&["probe", "--json", "demo.link"]);
    assert_eq!(code, 0);
    let v: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v[0]["state"], "up");
    assert_eq!(v[0]["label"], "Connected");
    assert!(v[0]["age"].as_u64().unwrap() >= 119);

    assert_eq!(fx.run(&["watch"]).0, 0);
    let tile: Value =
        serde_json::from_str(&fx.read(".local/state/poste/tiles/tool.demo.link.json")).unwrap();
    assert_eq!(tile["label"], "Link");
    assert_eq!(tile["lit"], true);
    assert_eq!(tile["level"], "ok");
    assert_eq!(tile["detail"], "Connected · 2 min");
    assert_eq!(
        tile["action"],
        json!({"type": "launcher", "extension": "tool"})
    );

    // Not due yet: nothing changes; forced, the new state is notified.
    write(
        &fx.home.join("logs/link-1.log"),
        &format!("{} state=down\n", now_local(5)),
    );
    fx.run(&["watch"]);
    assert!(!fx.read("notified").contains("Link"));
    fx.run(&["watch", "--all"]);
    assert!(
        fx.read("notified").contains("Link | Down"),
        "{}",
        fx.read("notified")
    );
    let tile: Value =
        serde_json::from_str(&fx.read(".local/state/poste/tiles/tool.demo.link.json")).unwrap();
    assert_eq!(
        (tile["lit"].clone(), tile["level"].clone()),
        (json!(false), json!("error"))
    );

    // The probe gone, its tile goes too.
    fx.tool("demo", "description = \"x\"\n");
    fx.run(&["watch"]);
    assert!(!fx
        .home
        .join(".local/state/poste/tiles/tool.demo.link.json")
        .exists());
}

/// Moves the start of the probe's current state back in its state file.
fn lasted(fx: &Fx, probe: &str, secs: i64) {
    let file = fx
        .home
        .join(format!(".local/state/poste/tool/probes/{probe}.json"));
    let mut v: Value = serde_json::from_str(&fs::read_to_string(&file).unwrap()).unwrap();
    v["since"] = json!(poste_now() - secs);
    fs::write(&file, v.to_string()).unwrap();
}

#[test]
fn a_notification_waits_until_the_state_lasts() {
    let fx = fx();
    fx.tool(
        "net",
        r#"
[[probe]]
name = "dns"
source = { file = "~/state", match = '(?P<event>\w+)' }
ok = ["up"]
labels = { down = "No answer" }
watch = "30s"
notify_on = ["down"]
notify_after = "2m"
states = [
  { name = "up", when = { event = "up" } },
  { name = "down", when = { event = "down" } },
]
"#,
    );
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 0, "{out}");
    let state = fx.home.join("state");
    let told = || {
        fs::read_to_string(fx.home.join("notified"))
            .unwrap_or_default()
            .matches("No answer")
            .count()
    };
    write(&state, "up");
    fx.run(&["watch", "--all"]);
    // A passing failure says nothing.
    write(&state, "down");
    fx.run(&["watch", "--all"]);
    fx.run(&["watch", "--all"]);
    write(&state, "up");
    fx.run(&["watch", "--all"]);
    assert_eq!(told(), 0);
    // One that lasts is told, once.
    write(&state, "down");
    fx.run(&["watch", "--all"]);
    lasted(&fx, "net.dns", 130);
    fx.run(&["watch", "--all"]);
    fx.run(&["watch", "--all"]);
    assert_eq!(told(), 1);
    // Then again after it worked.
    write(&state, "up");
    fx.run(&["watch", "--all"]);
    write(&state, "down");
    fx.run(&["watch", "--all"]);
    lasted(&fx, "net.dns", 130);
    fx.run(&["watch", "--all"]);
    assert_eq!(told(), 2);
}

#[test]
fn notify_after_is_checked() {
    let fx = fx();
    fx.tool(
        "net",
        r#"
[[probe]]
name = "dns"
source = { file = "~/state", match = '(?P<event>\w+)' }
watch = "30s"
notify_after = "soon"
states = [{ name = "up", when = { event = "up" } }]
"#,
    );
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 1);
    assert!(out.contains("notify_after: "), "{out}");
    assert!(out.contains("notify_after needs notify_on"), "{out}");
}

/// A tunnel whose first proof comes minutes after the connection: "starting", not "dead".
#[test]
fn a_tunnel_starts_before_it_can_be_dead() {
    let fx = fx();
    fx.tool(
        "vpn",
        r#"
[[probe]]
name = "tunnel"
sources = { client = { log = "~/client.log", match = '^(?P<time>\S+ \S+) state=(?P<state>\w+)', time = "time" }, cycle = { log = "~/client.log", match = '^(?P<time>\S+ \S+) received=(?P<received>\d+)', time = "time" } }
age = "client"
ok = ["up"]
warn = ["starting"]
watch = "30s"
notify_on = ["dead"]
states = [
  { name = "off", when = { "client.state" = "disconnected" } },
  { name = "up", when = { "client.state" = "connected", "cycle.received" = { over = 0 }, "cycle.age_under" = "3m" } },
  { name = "starting", when = { "client.state" = "connected", "client.age_under" = "5m" } },
  { name = "dead", when = { "client.state" = "connected" } },
]
"#,
    );
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 0, "{out}");
    let state = |log: &[(i64, &str)]| {
        let text: String = log
            .iter()
            .map(|(ago, l)| format!("{} {l}\n", now_local(*ago)))
            .collect();
        write(&fx.home.join("client.log"), &text);
        let (_, out, _) = fx.run(&["probe", "--json"]);
        let v: Value = serde_json::from_str(&out).unwrap();
        v[0]["state"].as_str().unwrap().to_string()
    };
    assert_eq!(state(&[(20, "state=connected")]), "starting");
    assert_eq!(
        state(&[(100, "state=connected"), (21, "received=0")]),
        "starting"
    );
    assert_eq!(
        state(&[
            (160, "state=connected"),
            (81, "received=0"),
            (11, "received=4")
        ]),
        "up"
    );
    assert_eq!(
        state(&[(400, "state=connected"), (20, "received=0")]),
        "dead"
    );
}

#[test]
fn launcher_entries() {
    let fx = fx();
    demo(&fx);
    let (_, out, _) = fx.run(&["launcher"]);
    let v: Value = serde_json::from_str(&out).unwrap();
    let by_id = |id: &str| {
        v.as_array()
            .unwrap()
            .iter()
            .find(|e| e["id"] == id)
            .cloned()
            .unwrap()
    };
    assert_eq!(
        by_id("demo.services")["action"],
        json!({"type": "command", "command": "poste tool run --launcher demo services"})
    );
    assert_eq!(
        by_id("demo.status")["action"],
        json!({"type": "submenu", "command": "poste tool launcher demo status"})
    );
    assert_eq!(by_id("demo.peek")["action"]["type"], "terminal");
    assert_eq!(
        by_id("demo.login")["action"]["command"],
        "poste tool login demo"
    );
    assert_eq!(by_id("demo.probe.link")["subtitle"], "Not read yet");

    let (_, out, _) = fx.run(&["launcher", "demo", "restart"]);
    let v: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v[0]["name"], "api");
    assert_eq!(
        v[0]["action"],
        json!({"type": "submenu", "command": "poste tool launcher demo restart api"})
    );
    let (_, out, _) = fx.run(&["launcher", "demo", "restart", "api"]);
    let v: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v[0]["name"], "Confirm: demo restart api");
    assert_eq!(
        v[0]["action"]["command"],
        "poste tool run --launcher --yes demo restart api"
    );
    let (_, out, _) = fx.run(&["launcher", "demo", "status"]);
    let v: Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v[1]["name"], "worker");
    assert_eq!(
        v[1]["action"]["command"],
        "poste tool run --launcher demo status worker"
    );
    let (code, out, _) = fx.run(&["launcher", "nope", "x"]);
    assert_eq!(code, 0);
    assert!(out.contains("no tool nope"));
}

#[test]
fn mcp_server() {
    let fx = fx();
    demo(&fx);
    assert_eq!(fx.run(&["demo", "status", "api"]).0, 0);
    let mut child = fx
        .cmd(&["mcp"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
    let mut ask = move |msg: Value| -> Value {
        writeln!(stdin, "{msg}").unwrap();
        if msg.get("id").is_none() {
            return Value::Null;
        }
        serde_json::from_str(&lines.next().unwrap().unwrap()).unwrap()
    };
    let r = ask(
        json!({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}}),
    );
    assert_eq!(r["result"]["serverInfo"]["name"], "poste-tool");
    assert_eq!(
        ask(json!({"jsonrpc": "2.0", "method": "notifications/initialized"})),
        Value::Null
    );
    let r = ask(json!({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}));
    let names: Vec<&str> = r["result"]["tools"]
        .as_array()
        .unwrap()
        .iter()
        .map(|t| t["name"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["demo_status", "demo_broken", "probe_state"]);
    assert_eq!(
        r["result"]["tools"][0]["inputSchema"]["properties"]["service"]["enum"],
        json!(["api", "worker"])
    );
    let r = ask(
        json!({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "demo_status", "arguments": {"service": "api"}}}),
    );
    assert_eq!(r["result"]["isError"], false);
    assert_eq!(r["result"]["content"][0]["text"], r#"{"status":"running"}"#);
    let r = ask(
        json!({"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "demo_echo", "arguments": {}}}),
    );
    assert_eq!(r["result"]["isError"], true);
    let r = ask(
        json!({"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "probe_state", "arguments": {"probe": "demo.link"}}}),
    );
    let state: Value =
        serde_json::from_str(r["result"]["content"][0]["text"].as_str().unwrap()).unwrap();
    assert_eq!(state["state"], "none");
    let r = ask(json!({"jsonrpc": "2.0", "id": 6, "method": "nope"}));
    assert_eq!(r["error"]["code"], -32601);
    drop(ask);
    child.wait().unwrap();
}

#[test]
fn pages_stay_on_their_origin() {
    let fx = fx();
    demo(&fx);
    let (code, _, err) = fx.run(&["demo", "pages"]);
    assert_eq!(code, 1);
    assert!(
        err.contains("pagination: the next page is not on http://127.0.0.1"),
        "{err}"
    );
    let (code, out, err) = fx.run(&["demo", "short"]);
    assert_eq!(code, 0, "{err}");
    assert_eq!(
        serde_json::from_str::<Value>(&out).unwrap(),
        json!([1, 2, 3])
    );
}

#[test]
fn an_agent_reads_what_failed_not_what_the_service_said() {
    let fx = fx();
    demo(&fx);
    let (code, _, err) = fx.run(&["demo", "broken"]);
    assert_eq!(code, 1);
    assert!(err.contains("answered 404: no such thing"), "{err}");
    let (code, _, err) = fx.agent(&["demo", "broken"]);
    assert_eq!(code, 1);
    assert!(err.contains("step 1 (http) failed: GET 127.0.0.1"), "{err}");
    assert!(
        err.contains("answered 404") && !err.contains("no such thing"),
        "{err}"
    );
    let (code, _, err) = fx.agent(&["demo", "status", "api", "--dry-run"]);
    assert_eq!(code, 1);
    assert!(err.contains("not for an agent"), "{err}");
}

#[test]
fn a_dry_run_reaches_nothing() {
    let fx = fx();
    demo(&fx);
    let (code, out, err) = fx.run(&["demo", "status", "anything", "--dry-run"]);
    assert_eq!(code, 0, "{err}");
    assert!(out.contains("/services/anything"), "{out}");
    assert!(fx.seen.lock().unwrap().is_empty());
}

#[test]
fn a_tool_breaking_a_rule_is_not_run() {
    let fx = fx();
    fx.tool(
        "loose",
        "[[command]]\nname = \"rm\"\nargs = [{ name = \"x\" }]\n[[command.step]]\nssh = { host = \"h\", command = [\"rm\", \"{x}\"] }\n",
    );
    let (code, _, err) = fx.run(&["loose", "rm", "a"]);
    assert_eq!(code, 1);
    assert!(
        err.contains("loose is not usable") && err.contains("remote shell"),
        "{err}"
    );
    let (_, out, _) = fx.run(&["launcher"]);
    assert_eq!(out.trim(), "[]");
}

#[test]
fn two_sources_and_a_rotated_log() {
    let fx = fx();
    fx.tool(
        "net",
        r#"
[vars]
logs = "~/logs"

[[probe]]
name = "tunnel"
sources = { client = { log = "{logs}/client.log*", match = 'state=(?P<state>\w+)' }, link = { log = "{logs}/link.log", match = 'pong' } }
age = "client"
ok = ["up"]
labels = { up = "Connected", dead = "Connected but dead", off = "Off" }
states = [
  { name = "off", when = { "client.state" = "disconnected" } },
  { name = "dead", when = { "client.state" = "connected", "link.age_over" = "1m" } },
  { name = "up", when = { "client.state" = "connected", "link.missing" = false } },
]
"#,
    );
    assert_eq!(fx.run(&["check"]).0, 0, "{}", fx.run(&["check"]).1);
    // The state line is in the rotated file; the current one has none.
    write(&fx.home.join("logs/client.log.1"), "state=connected\n");
    std::thread::sleep(std::time::Duration::from_millis(20));
    write(&fx.home.join("logs/client.log"), "noise only\n");
    write(&fx.home.join("logs/link.log"), "pong\n");
    let (_, out, err) = fx.run(&["probe", "--json", "tunnel"]);
    let v: Value = serde_json::from_str(&out).unwrap_or_else(|_| panic!("{out}{err}"));
    assert_eq!(v[0]["state"], "up", "{out}");
    fx.tool("bad", "[[probe]]\nname = \"p\"\nsources = { a = { log = \"/x\" } }\nstates = [{ name = \"s\", when = { missing = true } }]\n");
    let (_, out, _) = fx.run(&["check"]);
    assert!(
        out.contains("name its source (<source>.missing), one of a"),
        "{out}"
    );
}

#[test]
fn a_tool_hidden_by_one_of_the_same_name() {
    let fx = fx();
    fx.tool("demo", "description = \"data\"\n");
    let extra = fx.home.join("extra");
    write(&extra.join("demo/tool.toml"), "description = \"extra\"\n");
    let o = fx
        .cmd(&["check"])
        .env("POSTE_TOOL_PATH", &extra)
        .output()
        .unwrap();
    let out = String::from_utf8_lossy(&o.stdout);
    assert_eq!(o.status.code(), Some(1), "{out}");
    assert!(
        out.contains("extra/demo/tool.toml: hidden by the tool demo of"),
        "{out}"
    );
    // The tool that wins stays usable.
    let o = fx
        .cmd(&["demo"])
        .env("POSTE_TOOL_PATH", &extra)
        .output()
        .unwrap();
    assert_eq!(
        o.status.code(),
        Some(0),
        "{}",
        String::from_utf8_lossy(&o.stderr)
    );
    assert!(String::from_utf8_lossy(&o.stdout).contains("data"));
}

#[test]
fn a_tile_that_opens_an_application() {
    let fx = fx();
    fx.tool(
        "app",
        r#"
[[probe]]
name = "p"
source = { exec = ["true"] }
watch = "30s"
tile = { label = "App", open = "example-app.desktop-name" }
states = [{ name = "ok", when = { exit = 0 } }]
"#,
    );
    assert_eq!(fx.run(&["check"]).0, 0, "{}", fx.run(&["check"]).1);
    assert_eq!(fx.run(&["watch"]).0, 0);
    let tile: Value =
        serde_json::from_str(&fx.read(".local/state/poste/tiles/tool.app.p.json")).unwrap();
    assert_eq!(
        tile["action"],
        json!({"type": "app", "desktop": "example-app.desktop-name"})
    );
}

#[test]
fn an_optional_argument_left_out_is_empty() {
    let fx = fx();
    fx.tool(
        "opt",
        r#"
[[command]]
name = "say"
args = [{ name = "word", optional = true }]
step = [{ exec = ["echo", "[{word}]"] }]
show = "{out}"
"#,
    );
    let (code, out, err) = fx.run(&["opt", "say"]);
    assert_eq!(code, 0, "{err}");
    assert!(out.contains("[]"), "{out}");
}

#[test]
fn a_list_from_a_command_keeps_its_gates() {
    let fx = fx();
    fx.tool(
        "gates",
        r#"
[[command]]
name = "names"
confirm = true
step = [{ exec = ["echo", "[]"] }]

[[command]]
name = "pick"
agent = true
args = [{ name = "n", choices_from = { command = "names", pick = "x" } }]
step = [{ exec = ["true"] }]
"#,
    );
    let (code, out, _) = fx.run(&["check"]);
    assert_eq!(code, 1, "{out}");
    assert!(
        out.contains("choices_from needs a command without confirm"),
        "{out}"
    );
}

#[test]
fn a_broken_file_does_not_hide_a_good_tool_of_its_name() {
    let fx = fx();
    fx.tool("demo", "description = [\n");
    let extra = fx.home.join("extra");
    write(&extra.join("demo/tool.toml"), "description = \"extra\"\n");
    let o = fx
        .cmd(&["demo"])
        .env("POSTE_TOOL_PATH", &extra)
        .output()
        .unwrap();
    assert_eq!(
        o.status.code(),
        Some(0),
        "{}",
        String::from_utf8_lossy(&o.stderr)
    );
    assert!(String::from_utf8_lossy(&o.stdout).contains("extra"));
}

#[test]
fn a_tile_with_an_svg_icon() {
    let fx = fx();
    let dir = fx.data.join("tools/mark");
    write(
        &dir.join("mark.svg"),
        "<svg xmlns=\"http://www.w3.org/2000/svg\"><path d=\"M0 0h1v1z\"/></svg>",
    );
    write(&dir.join("not.svg"), "plain text");
    write(&fx.data.join("tools/outside.svg"), "<svg/>");
    let probe = |icon: &str| {
        format!(
            r#"
[[probe]]
name = "p"
source = {{ exec = ["true"] }}
watch = "30s"
tile = {{ label = "Mark", glyph = "x", icon = "{icon}" }}
states = [{{ name = "ok", when = {{ exit = 0 }} }}]
"#
        )
    };
    for (bad, why) in [
        ("../outside.svg", "outside the tool's folder"),
        ("not.svg", "not an SVG"),
        ("gone.svg", "no such file"),
    ] {
        fx.tool("mark", &probe(bad));
        let (code, out, _) = fx.run(&["check"]);
        assert_eq!(code, 1, "{bad}: {out}");
        assert!(out.contains(why), "{bad}: {out}");
    }
    fx.tool("mark", &probe("mark.svg"));
    assert_eq!(fx.run(&["check"]).0, 0, "{}", fx.run(&["check"]).1);
    assert_eq!(fx.run(&["watch"]).0, 0);
    let tile: Value =
        serde_json::from_str(&fx.read(".local/state/poste/tiles/tool.mark.p.json")).unwrap();
    let icon = tile["icon"].as_str().unwrap();
    assert!(
        icon.starts_with('/') && icon.ends_with("tools/mark/mark.svg"),
        "{icon}"
    );
}
