import QtQuick
import Quickshell
import Quickshell.Io

// Tiles that programs put in the control center, without the island knowing them: one JSON file
// per tile in $XDG_STATE_HOME/poste/tiles/ (contract: docs/tiles-format.md of the repository).
// `poste tool watch` writes those of the probes. Read again at each change of the folder
// (inotifywait, with a short delay); a tile not updated for `staleAfter` seconds shows "Stale".
//
// Exposed: tiles [{ id, label, glyph, detail, lit, level, updated, staleAfter, action }], sorted
// by id; stale(tile); leavesIsland(tile); activate(tile, screenName).
Item {
  id: st
  required property var host
  readonly property string dir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/poste/tiles"

  property var tiles: []
  property string signature: ""
  // The `updated` of each tile, by id, apart from `tiles`: a writer that only says it is still
  // there (each run of `poste tool watch`) moves this map, not the tiles, so they are not rebuilt.
  property var updatedById: ({})
  // Seconds since 1970, moved every 30 s so that a tile can turn stale on its own.
  property real now: Date.now() / 1000
  Timer { interval: 30000; running: true; repeat: true; onTriggered: st.now = Date.now() / 1000 }

  function stale(t) {
    var after = Number(t.staleAfter) || 300
    var updated = st.updatedById[t.id]
    return !updated || st.now - Number(updated) > after
  }

  // Whether a click opens something outside the island (the launcher stays inside).
  function leavesIsland(t) {
    var a = t && t.action
    return !!a && (a.type === "app" || a.type === "command" || a.type === "url")
  }

  // What a click does: the launcher's action types that make sense here.
  function activate(t, screenName) {
    var a = t && t.action
    if (!a || !a.type) return
    if (a.type === "launcher" && a.extension) st.host.openLauncherExtOn(screenName, String(a.extension))
    else if (a.type === "command" && a.command) Quickshell.execDetached(["setsid", "-f", "bash", "-c", String(a.command)])
    else if (a.type === "url" && a.url) Qt.openUrlExternally(String(a.url))
    // An application by its .desktop entry, without a shell (the name checked like the writer does).
    else if (a.type === "app" && /^[A-Za-z0-9._][A-Za-z0-9._-]*$/.test(String(a.desktop || ""))) Quickshell.execDetached(["gtk-launch", String(a.desktop)])
  }

  // Files are separated by an ASCII record separator, so a file may hold a JSON on several lines.
  function parse(text) {
    var list = []
    var parts = String(text).split("\u001e")
    for (var i = 0; i < parts.length; i++) {
      var s = parts[i].trim()
      if (s === "") continue
      try {
        var t = JSON.parse(s)
        if (t && typeof t === "object" && t.id && t.label) list.push(t)
      } catch (e) { }
    }
    list.sort(function(a, b) { return String(a.id) < String(b.id) ? -1 : 1 })
    var updated = {}
    for (var j = 0; j < list.length; j++) updated[list[j].id] = list[j].updated
    if (JSON.stringify(updated) !== JSON.stringify(updatedById)) updatedById = updated
    var sig = JSON.stringify(list, function(k, v) { return k === "updated" ? undefined : v })
    if (sig === signature) return
    signature = sig
    tiles = list
  }

  property bool again: false
  function rescan() {
    if (scan.running) { again = true; return }
    scan.running = true
  }
  Process {
    id: scan
    command: ["sh", "-c", "for f in \"$1\"/*.json; do [ -f \"$f\" ] && cat \"$f\" && printf '\\036'; done; true", "poste-tiles", st.dir]
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: st.parse(text) }
    onExited: if (st.again) { st.again = false; running = true }
  }
  Component.onCompleted: rescan()

  // Watches the folder; while it does not exist yet, tries again later.
  Timer { id: debounce; interval: 300; onTriggered: st.rescan() }
  Process {
    id: watcher
    running: true
    command: ["inotifywait", "-m", "-q", "-e", "close_write,moved_to,moved_from,create,delete", "--format", "%f", st.dir]
    stdout: SplitParser { onRead: function(line) { debounce.restart() } }
    onExited: retry.start()
  }
  Timer { id: retry; interval: 15000; onTriggered: { watcher.running = true; st.rescan() } }
}
