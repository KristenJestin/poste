//! Programs run by the tools: a time limit, captured output, never a shell. The keyring
//! (`secret-tool`), HTTP (`curl`, its options given on stdin so that no secret shows in the
//! process list) and the desktop (`notify-send`, `wl-copy`, `xdg-open`).

use anyhow::{bail, Context, Result};
use std::io::{Read, Write};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

#[derive(Debug)]
pub struct Output {
    pub code: Option<i32>,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

impl Output {
    pub fn ok(&self) -> bool {
        self.code == Some(0)
    }
    pub fn stdout_text(&self) -> String {
        String::from_utf8_lossy(&self.stdout).into_owned()
    }
    pub fn stderr_text(&self) -> String {
        String::from_utf8_lossy(&self.stderr).trim().to_string()
    }
}

/// Runs `cmd`, gives it `stdin`, waits at most `timeout` (then kills it and fails).
pub fn run(cmd: &mut Command, stdin: Option<&[u8]>, timeout: Duration) -> Result<Output> {
    let prog = cmd.get_program().to_string_lossy().into_owned();
    cmd.stdin(if stdin.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    })
    .stdout(Stdio::piped())
    .stderr(Stdio::piped());
    let mut child = cmd.spawn().map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            anyhow::anyhow!("{prog}: program not found")
        } else {
            anyhow::anyhow!("{prog}: {e}")
        }
    })?;
    let writer = stdin.map(|data| {
        let data = data.to_vec();
        let mut pipe = child.stdin.take().expect("piped stdin");
        std::thread::spawn(move || {
            let _ = pipe.write_all(&data);
        })
    });
    let mut out_pipe = child.stdout.take().expect("piped stdout");
    let mut err_pipe = child.stderr.take().expect("piped stderr");
    // Readers send what they read; a background process that keeps a pipe open must not hold
    // the command past its time limit.
    let (out_tx, out_rx) = std::sync::mpsc::channel();
    let (err_tx, err_rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut v = Vec::new();
        let _ = out_pipe.read_to_end(&mut v);
        let _ = out_tx.send(v);
    });
    std::thread::spawn(move || {
        let mut v = Vec::new();
        let _ = err_pipe.read_to_end(&mut v);
        let _ = err_tx.send(v);
    });
    let start = Instant::now();
    let status = loop {
        if let Some(s) = child.try_wait()? {
            break s;
        }
        if start.elapsed() >= timeout {
            let _ = child.kill();
            let _ = child.wait();
            bail!("{prog}: no answer after {} s", timeout.as_secs());
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    if let Some(w) = writer {
        let _ = w.join();
    }
    let left = timeout
        .saturating_sub(start.elapsed())
        .max(Duration::from_secs(1));
    let deadline = Instant::now() + left;
    let wait = |rx: std::sync::mpsc::Receiver<Vec<u8>>| {
        rx.recv_timeout(deadline.saturating_duration_since(Instant::now()))
    };
    let (Ok(stdout), Ok(stderr)) = (wait(out_rx), wait(err_rx)) else {
        bail!("{prog}: its output stayed open after it ended (a process left in the background?)");
    };
    Ok(Output {
        code: status.code(),
        stdout,
        stderr,
    })
}

/// Starts a program and does not wait for it (`xdg-open`).
pub fn spawn(prog: &str, args: &[String]) -> Result<()> {
    Command::new(prog)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .with_context(|| format!("{prog}: cannot start"))?;
    Ok(())
}

/// Attribute of every entry this module puts in the keyring.
pub const KEYRING_ATTR: &str = "poste-tool";

/// A secret of the keyring; `None` when it is not there.
pub fn secret_lookup(entry: &str) -> Result<Option<String>> {
    let out = run(
        Command::new("secret-tool").args(["lookup", KEYRING_ATTR, entry]),
        None,
        Duration::from_secs(30),
    )?;
    if !out.ok() {
        return Ok(None);
    }
    let v = out.stdout_text();
    let v = v.strip_suffix('\n').unwrap_or(&v).to_string();
    Ok(if v.is_empty() { None } else { Some(v) })
}

/// Stores a secret given by the program (a cached token).
pub fn secret_store(entry: &str, label: &str, value: &str) -> Result<()> {
    let out = run(
        Command::new("secret-tool").args([
            "store",
            &format!("--label={label}"),
            KEYRING_ATTR,
            entry,
        ]),
        Some(value.as_bytes()),
        Duration::from_secs(30),
    )?;
    if !out.ok() {
        bail!("secret-tool store: {}", out.stderr_text());
    }
    Ok(())
}

/// Removes a secret (a cached token).
pub fn secret_clear(entry: &str) -> Result<()> {
    run(
        Command::new("secret-tool").args(["clear", KEYRING_ATTR, entry]),
        None,
        Duration::from_secs(30),
    )?;
    Ok(())
}

/// Stores a secret typed by the user (secret-tool asks for it, hidden, in the terminal).
pub fn secret_store_interactive(entry: &str, label: &str) -> Result<()> {
    let status = Command::new("secret-tool")
        .args(["store", &format!("--label={label}"), KEYRING_ATTR, entry])
        .status()
        .context("secret-tool: cannot start (package libsecret)")?;
    if !status.success() {
        bail!("secret-tool store failed");
    }
    Ok(())
}

pub fn notify(title: &str, body: &str) -> bool {
    poste_core::notify::send(title, body)
}

/// Asks with an Allow/Deny notification (the island shows its buttons); `false` on Deny,
/// on dismissal, after `timeout`, or without a notification server.
pub fn notify_ask(title: &str, body: &str, timeout: Duration) -> bool {
    let out = run(
        Command::new("notify-send").args([
            "--app-name=poste",
            "--urgency=critical",
            "--action=allow=Allow",
            "--action=deny=Deny",
            "--wait",
            &format!("--expire-time={}", timeout.as_millis()),
            "--",
            title,
            &poste_core::notify::escape(body),
        ]),
        None,
        timeout + Duration::from_secs(5),
    );
    matches!(out, Ok(o) if o.stdout_text().trim() == "allow")
}

pub fn copy(text: &str) -> Result<()> {
    let out = run(
        &mut Command::new("wl-copy"),
        Some(text.as_bytes()),
        Duration::from_secs(10),
    )?;
    if !out.ok() {
        bail!("wl-copy: {}", out.stderr_text());
    }
    Ok(())
}

pub struct HttpRequest {
    pub method: String,
    pub url: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<String>,
    pub timeout: Duration,
}

pub struct HttpResponse {
    pub status: u16,
    pub body: String,
}

/// A string for curl's config format (double quotes, backslash escapes).
fn curl_quote(s: &str) -> String {
    let mut out = String::from("\"");
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

const STATUS_MARK: &str = "POSTE_HTTP_STATUS ";

/// The options curl reads on stdin: the address, the headers and the body may hold secrets.
pub fn curl_config(req: &HttpRequest) -> Result<String> {
    if !(req.url.starts_with("https://") || req.url.starts_with("http://")) {
        bail!("only http:// and https:// addresses are allowed");
    }
    let mut cfg = String::new();
    cfg.push_str(&format!("url = {}\n", curl_quote(&req.url)));
    cfg.push_str(&format!("request = {}\n", curl_quote(&req.method)));
    for (k, v) in &req.headers {
        if k.contains(['\n', '\r', ':']) || v.contains(['\n', '\r']) {
            bail!("invalid header {k:?}: no line break, no ':' in the name");
        }
        cfg.push_str(&format!("header = {}\n", curl_quote(&format!("{k}: {v}"))));
    }
    if let Some(b) = &req.body {
        // data-raw: a leading @ is not read as a file name.
        cfg.push_str(&format!("data-raw = {}\n", curl_quote(b)));
    }
    Ok(cfg)
}

pub fn http(req: &HttpRequest) -> Result<HttpResponse> {
    let cfg = curl_config(req)?;
    let secs = req.timeout.as_secs().max(1);
    let out = run(
        Command::new("curl").args([
            "--silent",
            "--show-error",
            "--proto",
            "=http,https",
            "--max-time",
            &secs.to_string(),
            "--write-out",
            &format!("%{{stderr}}\n{STATUS_MARK}%{{http_code}}\n"),
            "--config",
            "-",
        ]),
        Some(cfg.as_bytes()),
        req.timeout + Duration::from_secs(5),
    )?;
    let err = String::from_utf8_lossy(&out.stderr).into_owned();
    let status = err
        .lines()
        .rev()
        .find_map(|l| l.strip_prefix(STATUS_MARK))
        .and_then(|c| c.trim().parse::<u16>().ok())
        .unwrap_or(0);
    if !out.ok() || status == 0 {
        let msg: Vec<&str> = err
            .lines()
            .filter(|l| !l.starts_with(STATUS_MARK) && !l.trim().is_empty())
            .collect();
        bail!(
            "request failed: {}",
            if msg.is_empty() {
                "no answer".to_string()
            } else {
                msg.join(" ")
            }
        );
    }
    Ok(HttpResponse {
        status,
        body: out.stdout_text(),
    })
}

/// Percent-encoding of a form value.
pub fn form_encode(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

pub fn stdin_is_tty() -> bool {
    // SAFETY: isatty only reads the file descriptor's state.
    unsafe { libc::isatty(0) == 1 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn curl_config_quotes_and_refuses_bad_input() {
        let req = HttpRequest {
            method: "POST".into(),
            url: "https://example.com/a?b=\"c\"".into(),
            headers: vec![("Authorization".into(), "Bearer x\\y".into())],
            body: Some("@not-a-file\nline".into()),
            timeout: Duration::from_secs(5),
        };
        let cfg = curl_config(&req).unwrap();
        assert!(cfg.contains("url = \"https://example.com/a?b=\\\"c\\\"\""));
        assert!(cfg.contains("header = \"Authorization: Bearer x\\\\y\""));
        assert!(cfg.contains("data-raw = \"@not-a-file\\nline\""));

        let bad = HttpRequest {
            url: "file:///etc/passwd".into(),
            ..req
        };
        assert!(curl_config(&bad).is_err());
        let bad = HttpRequest {
            url: "https://example.com".into(),
            headers: vec![("X".into(), "a\r\nInjected: 1".into())],
            ..bad
        };
        assert!(curl_config(&bad).is_err());
    }

    #[test]
    fn form_values_are_encoded() {
        assert_eq!(form_encode("a b&c=d/é"), "a%20b%26c%3Dd%2F%C3%A9");
    }

    #[test]
    fn a_program_that_hangs_is_stopped() {
        let r = run(
            Command::new("sleep").arg("5"),
            None,
            Duration::from_millis(200),
        );
        assert!(r.unwrap_err().to_string().contains("no answer"));
    }

    #[test]
    fn a_pipe_left_open_does_not_hold_the_command() {
        let start = Instant::now();
        let r = run(
            Command::new("sh").args(["-c", "sleep 5 & echo started"]),
            None,
            Duration::from_millis(300),
        );
        assert!(r.unwrap_err().to_string().contains("stayed open"));
        assert!(start.elapsed() < Duration::from_secs(3));
    }

    #[test]
    fn stdin_and_output() {
        let out = run(
            &mut Command::new("cat"),
            Some(b"hello"),
            Duration::from_secs(5),
        )
        .unwrap();
        assert!(out.ok());
        assert_eq!(out.stdout_text(), "hello");
        let e = run(
            &mut Command::new("poste-tool-no-such-program"),
            None,
            Duration::from_secs(1),
        );
        assert!(e.unwrap_err().to_string().contains("program not found"));
    }
}
