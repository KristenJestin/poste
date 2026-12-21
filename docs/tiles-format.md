# Tiles format

The island's control center shows, in the grid of its connections (network, Bluetooth, VPN,
Tailscale) and after them, tiles that programs put there, without knowing them. The grid has three
columns; a machine with more tiles widens it in `~/.config/poste-island/control-center.json`
(`{ "connections": { "columns": 4 } }`, 2 to 6, read live), a file its data repository links
there. A click whose action leaves the island (`app`, `command`, `url`) closes the control center
first. A program writes one JSON file per tile; the island
watches the folder and redraws. This document is the contract. The reference implementation is
`components/StateTiles.qml` of the island, and `poste tool watch` writes the tiles of the probes
(docs/tool-format.md).

## Where

`$XDG_STATE_HOME/poste/tiles/<id>.json` (`~/.local/state/poste/tiles/` by default). One object per
file. Write a temporary file then rename it, so the island never reads half a file. A program
removes its tiles when they are gone; `poste tool` owns the files whose name starts with `tool.`.

## A tile

```json
{
  "id": "tool.demo.link",
  "label": "Link",
  "glyph": "󰖂",
  "detail": "Connected · 3 min",
  "lit": true,
  "level": "ok",
  "updated": 1767225600,
  "staleAfter": 90,
  "action": { "type": "launcher", "extension": "tool" }
}
```

| Field | Meaning |
| --- | --- |
| `id` | unique; tiles are sorted by it. Without `id` or `label`, the file is ignored |
| `label` | first line |
| `glyph` | a glyph of the icon font |
| `icon` | absolute path of an SVG shown instead of the glyph, in the tile's text color (its own colors dropped: draw filled paths); the glyph shows when it cannot be read |
| `detail` | second line, muted |
| `lit` | lit like an active tile |
| `level` | `ok`, `warn` or `error` (for programs that read the tiles; the island shows `lit`) |
| `updated` | when the program wrote it, in seconds since 1970 |
| `staleAfter` | seconds after `updated` past which the tile reads "Stale" and goes dark (300 by default): the program that wrote it has stopped |
| `action` | what a click does (below) |

## Actions

| `type` | Fields | Does |
| --- | --- | --- |
| `launcher` | `extension` | opens the launcher in that extension |
| `command` | `command` | runs `bash -c <command>`, detached |
| `url` | `url` | opens the address |
| `app` | `desktop` | starts the application of that `.desktop` entry (`gtk-launch`, no shell); the name is letters, digits, `.`, `_`, `-` (not first) |

A file that is not a JSON object is ignored, the others still show.
