# tool

Command line tools declared in `tool.toml` files, without a line of shell. poste brings the
machinery; the tools belong to a machine and live in its data repository
(`<data>/tools/<name>/tool.toml`), its values in `~/.config/poste/tools/<name>.toml`, its secrets
in the keyring. One file gives:

- a command line: `poste tool <tool> <command> [args]`;
- entries of the launcher's "Tools" extension (`tool` keyword);
- island tiles for its probes (a state read from a log, a journal, a program or a request);
- MCP tools for agents, who get the declared output only.

The format is in [docs/tool-format.md](../../docs/tool-format.md), the tiles in
[docs/tiles-format.md](../../docs/tiles-format.md).

## Commands

- `poste tool <tool> <command> [args]`: runs a command. `--json` the picked values, `--dry-run`
  what would be done (secrets as •••), `--yes` already confirmed.
- `poste tool <tool>`, `poste tool list [--json]`: the tools and their commands.
- `poste tool check`: checks every `tool.toml` (exit code 1 on a problem).
- `poste tool probe [name…] [--json]`: reads probes now (exit code 1 if one is not ok).
- `poste tool watch [--all]`: runs the probes that are due (`watch`), writes their state and
  tile, notifies the changes in `notify_on`. The timer `poste-tool-watch.timer` runs it every 30 s.
- `poste tool login <tool> [secret]`: stores a tool's secrets in the keyring (typed, hidden).
- `poste tool launcher [tool command [args]]`: the launcher's entries (JSON).
- `poste tool mcp`: the MCP server on stdio.

## Plugging an agent in

```sh
claude mcp add --scope user poste-tool -- poste tool mcp
```

The MCP server is started by the agent's client, outside the sandbox of its shell commands: it holds the secrets and runs only what the
`tool.toml` declares with `agent = true`. For the boundary to hold, the agent's sandbox must deny
reading the tool files, `~/.config/poste/tools/`, `~/.local/state/poste/tool/`, the keyring
(D-Bus) and the network to the services; otherwise `agent = false` only guards against mistakes.

## Files

- `~/.local/state/poste/tool/calls.jsonl`: one line per run (time, tool, command, arguments, who,
  result), secrets masked.
- `~/.local/state/poste/tool/probes/`: the last state of each watched probe.
- `~/.local/state/poste/tiles/tool.*.json`: the tiles (removed when their probe is gone).
- `~/.cache/poste/tool/choices/`: the lists of `choices_from`.
