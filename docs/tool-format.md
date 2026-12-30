# Tool format

A tool is a `tool.toml` file that `poste tool` turns into a command line, launcher entries,
island tiles and MCP tools for agents. It holds no code and runs no shell: each command is a list
of typed steps that poste runs itself. A tool that needs real logic (loops, conditions, computed
values) becomes a poste module in Rust, never a script.

This document is the contract. The reference implementation is `modules/tool/`, and a change to
the format is a change to this file.

## Where tools live

- `<data>/tools/<name>/tool.toml`: the data repository of the machine (`data` in
  `~/.config/poste/config.toml`). The tools belong to the machine, not to the poste repository.
- `~/.config/poste/tools/<name>.toml`: the values of this machine (`[vars]` only), never in a
  repository: hosts, addresses, paths.
- The secrets are in the keyring (Secret Service), stored by `poste tool login <name>`.
- `POSTE_TOOL_PATH` (folders separated by `:`) adds folders, for trying a tool out. A tool
  there with the name of one of `<data>` is hidden by it: `poste tool check` says so.

`poste tool check` checks every file. A file that cannot be read, or that breaks a rule of
`check` (an agent command without `output`, a free value sent to a remote shell…), is reported,
never run nor offered, and leaves the other tools working.

## A whole example

```toml
description = "Actions on the example service"
icon = "󰒍"

[vars]
base = "https://example.com/api"      # replaced by ~/.config/poste/tools/demo.toml on the machine
host = "192.0.2.10"
logs = "~/logs/demo"

[secrets]
token = "demo/token"                  # secret-tool lookup poste-tool demo/token

[auth.api]
type = "bearer"
token = "{token}"

[[command]]
name = "services"
description = "The services"
[[command.step]]
http = { url = "{base}/services", auth = "api" }
pick = { names = "items[].name" }

[[command]]
name = "status"
description = "State of a service"
agent = true                          # offered to agents (MCP)
output = ["status"]                   # all an agent receives
requires = ["link"]                   # the probe must be in one of its ok states
args = [{ name = "service", choices_from = { command = "services", pick = "items[].name" } }]
show = "{service}: {status}"
[[command.step]]
http = { url = "{base}/services/{service}", auth = "api" }
pick = { status = "status" }

[[command]]
name = "restart"
description = "Restarts a service"
confirm = true
args = [{ name = "service", choices = ["api", "worker"] }]
[[command.step]]
http = { method = "POST", url = "{base}/services/{service}/restart", auth = "api" }

[[command]]
name = "logs"
description = "Last lines of a service's journal"
args = [{ name = "service", choices = ["api", "worker"] }, { name = "since", default = "1h", type = "duration" }]
[[command.step]]
ssh = { host = "{host}", command = ["journalctl", "-u", "{service}", "--since", "-{since}", "--no-pager"] }

[[probe]]
name = "link"
description = "The tunnel to the service"
source = { log = "{logs}/link-*.log", match = '^(?P<time>\S+ \S+) .*state=(?P<event>\w+)' }
time = "time"
ok = ["up"]
warn = ["stale"]
labels = { up = "Connected", down = "Down", stale = "Stale", none = "No log" }
watch = "30s"
notify_on = ["down"]
tile = { label = "Link", glyph = "󰖂" }
states = [
  { name = "none",  when = { missing = true } },
  { name = "down",  when = { event = "disconnected" } },
  { name = "stale", when = { age_over = "10m" } },
  { name = "up",    when = { event = "connected" } },
]
```

Running it: `poste tool demo status api`, `poste tool demo logs worker 2h`,
`poste tool demo restart api --dry-run`.

## Top level

| Key | Meaning |
| --- | --- |
| `name` | the tool's name (the folder's name by default). Not a subcommand of `poste tool` (`list`, `run`, `check`, `probe`, `watch`, `login`, `launcher`, `mcp`, `help`) |
| `description`, `icon` | shown in `poste tool list` and the launcher |
| `[vars]` | values for the templates; the machine's file overrides them |
| `[secrets]` | name in a template -> keyring entry |
| `[auth.<name>]` | authentications for `http` (below) |
| `[[command]]`, `[[probe]]` | below |

## Templates

`{name}` in a string is replaced by a value: a var, a secret, an argument, a value picked by an
earlier step, or `{out}` (the previous step's output). `{{` and `}}` are literal braces. A template
always gives **one** string: one argument of a program, one header, one URL, never split nor given
to a shell. An unknown name is an error (`poste tool check` finds it).

A secret is read from the keyring only when a template uses it. Its value is masked (`•••`) in
everything that leaves poste: output, notifications, errors, the journal, a dry run.

## Commands

| Key | Meaning |
| --- | --- |
| `name`, `description` | |
| `args` | below; given in order or as `--name value` |
| `step` | the steps, run in order; the first failure stops the command |
| `requires` | probes (`name` or `tool.name`) that must be in one of their `ok` states |
| `agent` | offered to agents (MCP server, and a shell where an agent runs). `false` by default |
| `output` | the picked values an agent receives (required with `agent`, or `show`) |
| `max_output` | at most this many characters for an agent (4000) |
| `show` | the text shown on success (`{picked}` values); otherwise the picked values, or the last output |
| `display` | from the launcher: `notify` (default), `copy`, `open` |
| `confirm` | asks first: `[y/N]` in a terminal, otherwise an Allow/Deny notification (60 s, Deny by default) |
| `lock` | never two runs at once (on by default with `confirm`) |
| `redact` | picked values never shown (`•••`) |

### Arguments

| Key | Meaning |
| --- | --- |
| `name`, `description` | |
| `choices` | the allowed values |
| `choices_from` | `{ command, pick, ttl }`: the values come from another command of the tool (without arguments), at `pick` in its result, kept `ttl` (`5m`). That command runs to fill the list, after the probes it and the asking command require, under its lock: it cannot be a `confirm` one |
| `pattern` | a regular expression the whole value must match |
| `type` | `string` (default), `int`, `duration` (`30s`, `5m`, `1h30m`, `2d`) |
| `default`, `optional` | an argument with neither is required; a required one cannot follow an optional one. An optional one left out, without a default, is empty in the steps |
| `allow_dash` | accept a value starting with `-` (refused by default: it would read as an option) |

A value never holds a line break.

### Steps

Each step has exactly one action:

| Action | Fields | Does |
| --- | --- | --- |
| `http` | `url`, `method`?, `auth`?, `headers`?, `json`? \| `form`? \| `body`?, `ok`?, `paginate`? | a request through curl, its options given on stdin (no secret in the process list). `http://` and `https://` only, no redirect followed. A status outside `ok` (any 2xx by default) fails with the `message`/`error` of the answer |
| `exec` | a list: the program and its arguments | runs it, without a shell. The program is never a template. A secret goes in `env`, never on the command line |
| `ssh` | `host`, `command` (list) | `ssh -o BatchMode=yes host <line>`: each argument quoted for the remote shell. A value from an argument must be constrained (`choices`, `choices_from`, `pattern`, a `type`) |
| `read` | `path`, `root`, `tail`? | reads a file (up to 1 MiB, its end); the path, `..` and links resolved, must stay under `root` |
| `list` | `dir`, `root` | the names in a folder, under `root` likewise |
| `open` | a string | `xdg-open` |
| `copy` | a string | to the clipboard |
| `notify` | `title`, `body`? | a notification |

Common fields: `pick` (name -> path in the step's JSON result; the values are then `{name}`),
`timeout` (`30s`), `env` (`exec` only), `ok_exit` (exit codes of `exec`/`ssh` that are not
failures).

Paths in a result: `a.b`, `a[0]`, `a[].b` (that field of each item), `.` (the whole result).
Nothing more: no filters, no expressions.

`paginate = { next, items, max }`: the request is repeated on the address found at `next` (an
address on the same scheme and host, or a path starting with `/`) until it is empty or `max`
pages (20); the result is all the `items` end to end.

### Authentications

| `type` | Fields |
| --- | --- |
| `bearer` | `token` |
| `basic` | `user`, `password` |
| `header` | `name`, `value` |
| `oidc` | `token_url`, `client_id`, `client_secret`?, `grant` (`client_credentials` by default, `refresh_token`, `password`), `refresh_token`?, `username`?, `password`?, `scope`? |

`oidc` (any OpenID Connect server) fetches an access token, keeps it in the keyring until it
expires, and sends it as a bearer token. A refresh token the server sends back replaces the one
stored (servers that rotate them revoke the old one); `poste tool login` drops the cached tokens.

## Probes

A probe reads a source, draws facts from it and gives a state: the first rule whose conditions
all hold. It only reads.

| Key | Meaning |
| --- | --- |
| `name`, `description` | |
| `source` | one source (below) |
| `sources` | several named sources instead (`{ client = { … }, link = { … } }`), each with its own `time` |
| `time` | the field holding the event's time; otherwise the file's modification time (`log`, `file`) or the journal line's time |
| `age` | with `sources`: the source whose age is the probe's (`{age}`, the tile, `probe_state`) |
| `states` | `[{ name, when }]`, the first that matches wins; no `when`: always |
| `default` | when no rule matches (`unknown`) |
| `ok`, `warn` | states that satisfy `requires`; states shown as a warning (the others are errors) |
| `labels` | how a state reads (`up = "Connected"`) |
| `watch` | the timer runs it this often (`30s`) and writes its state and tile |
| `notify_on` | a notification when the state changes to one of these (needs `watch`) |
| `notify_after` | the notification waits until the state has lasted this long (`2m`): a passing failure says nothing (at once without it) |
| `tile` | `{ label, glyph, icon?, lit?, detail?, open? }`: an island tile (needs `watch`). `icon`: an SVG of the tool's folder (`icon = "mark.svg"`, a relative path that stays under it, at most 256 KiB), shown instead of the glyph in the tile's color: only its shape counts, so filled paths (no mask nor filter); the glyph stays the fallback. `lit`: states where it is lit (`ok` by default); `detail`: `{state} · {age}` by default, fields allowed; `open`: a click starts the application of this `.desktop` entry (`open = "example-app"`: letters, digits, `.`, `_`, `-`, not first) instead of opening the launcher's "Tools" |

Sources (one kind each):

| Source | Facts |
| --- | --- |
| `log` | a file: its last line matching `match`, whose named groups become fields. The file is read back from its end to its start (64 MiB at most), so a line written once, long ago, is found. With `*` in the file name, the newest file that matches, then the older ones (a rotated log, up to 5, compressed ones left out) until a line matches. No match: `missing` |
| `file` | a whole file (its last 1 MiB): the last match of `match` |
| `journal` | a unit's journal (`user = true` for a user unit), like `log` |
| `exec` | a program: `exit`, and its output like `log`, or `pick` on its JSON |
| `http` | a request (like a step): `status`, and `pick` on its JSON. No answer: `missing` |

Conditions (`when`), all of which must hold:

| Key | Holds when |
| --- | --- |
| `age_over`, `age_under` | the event is older / younger than a duration |
| `missing` | `true`: nothing was found; `false`: something was |
| `exit` | the exit code of an `exec` source is this number |
| `status` | the HTTP status of an `http` source is this number |
| any field (`exit` and `status` too, on other sources) | a string: equal; a list: one of them; `{ matches, over, under }`: a regular expression, numeric bounds |

With `sources`, every condition names its source: `client.state`, `link.age_under`,
`link.missing`. A state can then cross two lines written at different times: a client that says
"connected" only when it changes, and a check that proves the link every few seconds:

```toml
[[probe]]
name = "tunnel"
sources = { client = { log = "{logs}/client.log*", match = '^(?P<time>\S+ \S+) state=(?P<state>\w+)', time = "time" }, link = { log = "{logs}/link.log", match = '^(?P<time>\S+ \S+) pong', time = "time" } }
age = "client"
ok = ["up"]
states = [
  { name = "off",  when = { "client.state" = "disconnected" } },
  { name = "up",       when = { "client.state" = "connected", "link.age_under" = "1m" } },
  { name = "starting", when = { "client.state" = "connected", "client.age_under" = "3m" } },
  { name = "dead",     when = { "client.state" = "connected" } },
]
```

A link often proves itself only some time after "connected". The age of the source that says it
(`client.age_under`) gives a "starting" state, placed after `up` and before `dead`, and left out of
`notify_on`.

In a tile's `detail`, the fields of a source are `{client.state}`, and its age `{link.age}`.

This is a decision table, not a language: no variables, no loops, no actions.

The fields of a probe never leave it (they come from logs that may hold anything): the
command line, the launcher and agents get the state, its label, `ok` and the age only.

## What uses a tool

- **Command line**: `poste tool <tool> <command> [args] [--json] [--dry-run] [--yes]`. A dry run
  reaches nothing (no probe, no `choices_from`, no keyring): it prints the steps.
- **Launcher**: the "Tools" extension (`tool` keyword, `poste tool launcher`). Each command is an
  entry; an argument with choices opens a sub-list of them; a free argument opens a terminal that
  asks for it; a `confirm` command ends on a "Confirm" entry; the result shows as `display` says.
  Each probe is an entry (its last state; Enter reads it again), and a tool with secrets has a
  "login" entry.
- **Island**: the probes with a `tile` (docs/tiles-format.md).
- **Agents**: `poste tool mcp` is an MCP server on stdio. It offers the commands with
  `agent = true` (`<tool>_<command>`, arguments typed from their declaration; the values of
  `choices_from` are the last list known, never fetched to list the tools) and `probe_state`.
  An agent receives the `output` values or the `show` text, cut at `max_output`, never a raw
  answer nor a secret. A failure tells it which step failed and the HTTP status or exit code,
  never the service's message nor a program's error output. A `confirm` command asks the user with an Allow/Deny notification.
  In a shell where an agent runs (`CLAUDECODE`, `CODEX_SANDBOX`, `POSTE_AGENT`), the command
  line applies the same rules and refuses `--yes`, `--dry-run` and `login`: a guard against mistakes, not a
  boundary. The boundary is the agent's sandbox: it must not read the tools' files, the machine
  values, the keyring nor reach the services, so that `poste tool` (outside the sandbox, through
  the MCP server) is its only way in.
- **Journal**: each run adds a line to `~/.local/state/poste/tool/calls.jsonl` (time, tool,
  command, arguments, who, result), secrets masked.
