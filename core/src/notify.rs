//! Desktop notifications through `notify-send`.

use std::process::{Command, Stdio};

/// A plain text as a notification body: servers read the body as markup (`<b>`, `&amp;`), so its
/// own `&`, `<` and `>` are escaped. The summary is never markup.
pub fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

/// Builds the `notify-send` command (separate from sending so it can be tested).
pub fn command(summary: &str, body: &str) -> Command {
    let mut c = Command::new("notify-send");
    c.arg("--app-name=poste")
        .arg("--")
        .arg(summary)
        .arg(escape(body));
    c
}

/// Sends a notification. Returns `false` if `notify-send` is missing or fails:
/// a missed notification must never make a module fail.
pub fn send(summary: &str, body: &str) -> bool {
    command(summary, body)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map(|s| s.success())
        .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn command_arguments() {
        let c = command("A & B", "<b> & c");
        assert_eq!(c.get_program(), "notify-send");
        let args: Vec<_> = c
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            args,
            ["--app-name=poste", "--", "A & B", "&lt;b&gt; &amp; c"]
        );
    }
}
