# Rules of the tool module

- poste knows no tool: nothing in this module names a service, a host, a VPN or a company. The
  tools live in a data repository, their values in `~/.config/poste/tools/`; examples and tests
  are invented (`example.com`, `192.0.2.10`, `demo`).
- No shell, ever: a template gives one argument; `exec` takes a list; `ssh` quotes each argument
  and refuses values that are not constrained. Do not add a step that runs a script or a string
  through `sh -c`. A need for logic (loops, conditions, computed values) is a Rust module, not a
  new feature of the format.
- Secrets: read from the keyring only when a template uses them, passed to curl on stdin and to
  `exec` through `env`, never on a command line; masked in every output, notification, error and
  journal line. Never print a secret in a test, a log or an answer.
- Agents receive the declared `output` (or `show`) only, cut at `max_output`; a probe's fields
  never leave it. `agent` is `false` by default. `--yes` and `login` are refused from an agent's
  shell.
- The format is a contract (`docs/tool-format.md`, `docs/tiles-format.md`): a change to the format
  changes those files, and `poste tool check` learns it.
- Tests: a temporary HOME, a fake `secret-tool` and `notify-send` at the head of the PATH, a
  server on 127.0.0.1. Never the real keyring, never a real notification, never a real service.
  Clear `CLAUDECODE` and the other agent variables in the tests that run the binary.
- No heavy dependency: curl does HTTP, `secret-tool` the keyring.
