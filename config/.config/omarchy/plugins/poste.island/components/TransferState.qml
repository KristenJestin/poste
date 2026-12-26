import QtQuick
import Quickshell.Io

// The files being sent with Taildrop, whoever sends them (Island.qml: root.transfer), for the
// island activity: only a transfer that lasts more than `delay`. Tailscale's own event stream,
// read on its local socket, gives them about once a second; only what is going out is read.
//   omarchy-shell poste.island zipping <name> <pid>
// tells of a folder being zipped before it goes (Strata's Taildrop provider), until <pid> ends.
Item {
  id: transfer
  property bool watching: false     // Tailscale is there and on
  property int delay: 3000

  // This batch: every file seen since the last quiet moment (Tailscale keeps the finished ones).
  property var files: []
  property var past: ({})           // ids of the batches before
  readonly property var started: files.filter(function(f) { return begun(f) })
  readonly property var current: {
    for (var i = started.length - 1; i >= 0; i--) if (!started[i].Finished) return started[i]
    return null
  }
  // A file that waits for its turn has the zero date.
  function begun(f) { return String(f.Started || "").indexOf("0001-") !== 0 }

  property string zipName: ""
  readonly property bool zipping: zipName !== "" && !current
  readonly property bool busy: !!current || zipName !== ""
  property bool shown: false

  readonly property string name: {
    if (!current) return zipName
    try { return decodeURIComponent(current.Name) } catch (e) { return String(current.Name) }
  }
  readonly property string peer: current && peers[current.PeerID] ? String(peers[current.PeerID]) : ""
  readonly property int count: files.length
  readonly property int position: started.length
  function total(key) { return files.reduce(function(sum, f) { return sum + Math.max(0, Number(f[key]) || 0) }, 0) }
  readonly property real size: total("DeclaredSize")
  readonly property real sent: Math.min(size, total("Sent"))
  readonly property real progress: size > 0 ? sent / size : 0

  // Bytes per second, smoothed; 0 while unknown or when nothing moved for a while.
  property real rate: 0
  property bool stalled: false
  property real lastSent: 0
  property real lastAt: 0
  readonly property real msLeft: rate > 0 ? (size - sent) / rate * 1000 : 0
  function measure() {
    var now = Date.now()
    if (sent <= lastSent) { if (sent < lastSent) { lastSent = sent; lastAt = now } return }
    if (lastAt > 0 && now - lastAt < 500) return
    if (lastAt > 0) {
      var r = (sent - lastSent) * 1000 / (now - lastAt)
      rate = rate > 0 ? rate * 0.7 + r * 0.3 : r
    }
    lastSent = sent
    lastAt = now
    stalled = false
    still.restart()
  }
  Timer { id: still; interval: 8000; onTriggered: if (transfer.current) { transfer.stalled = true; transfer.rate = 0; transfer.lastAt = 0 } }

  function sizeText(bytes) {
    return bytes >= 1e9 ? (bytes / 1e9).toFixed(1) + " GB" : bytes >= 1e6 ? Math.round(bytes / 1e6) + " MB" : Math.round(bytes / 1e3) + " kB"
  }

  onBusyChanged: {
    if (!busy) { quiet.restart(); return }
    quiet.stop()
    if (!shown && !appear.running) appear.restart()
    if (!peersProc.running) peersProc.running = true
  }
  Timer { id: appear; interval: transfer.delay; onTriggered: if (transfer.busy) transfer.shown = true }
  // Between two files of a batch, or the zip and its sending: the same transfer.
  Timer {
    id: quiet
    interval: 1500
    onTriggered: {
      appear.stop()
      still.stop()
      transfer.shown = false
      var p = {}
      for (var k in transfer.past) p[k] = true
      transfer.files.forEach(function(f) { p[f.ID] = true })
      transfer.past = p
      transfer.files = []
      transfer.rate = 0; transfer.lastSent = 0; transfer.lastAt = 0; transfer.stalled = false
    }
  }

  // ---------------------------------------------------------------- Tailscale's events
  // NotifyInitialOutgoingFiles (1 << 6) and NotifyNoNetMap (1 << 13) of its `ipn` package. The
  // stream ends with tailscaled: opened again a little later.
  property bool first: true
  Process {
    id: bus
    running: transfer.watching && !again.running
    command: ["curl", "-sN", "--unix-socket", "/var/run/tailscale/tailscaled.sock",
      "http://local-tailscaled.sock/localapi/v0/watch-ipn-bus?mask=8256"]
    onStarted: transfer.first = true
    onExited: { transfer.files = []; again.restart() }
    stdout: SplitParser {
      onRead: function(line) {
        var opening = transfer.first
        transfer.first = false
        if (line.indexOf('"OutgoingFiles":[') === -1) return
        var list
        try { list = JSON.parse(line).OutgoingFiles } catch (e) { return }
        transfer.take(list, opening)
      }
    }
  }
  Timer { id: again; interval: 10000 }
  function take(list, opening) {
    // What was over (or never went) before the island listened.
    if (opening) {
      var p = {}
      list.forEach(function(f) { if (f.Finished || !begun(f)) p[f.ID] = true })
      past = p
    }
    files = list.filter(function(f) { return past[f.ID] !== true })
    measure()
  }

  // ---------------------------------------------------------------- names of the devices
  property var peers: ({})
  Process {
    id: peersProc
    command: ["sh", "-c", "tailscale status --json | jq -c '[(.Peer // {})[] | {key: .ID, value: (.DNSName | split(\".\")[0])}] | from_entries'"]
    stdout: StdioCollector {
      onStreamFinished: { try { transfer.peers = JSON.parse(String(text || "")) || {} } catch (e) {} }
    }
  }

  // ---------------------------------------------------------------- a folder being zipped
  function zip(folder, pid) {
    if (!/^[0-9]+$/.test(String(pid))) return "invalid pid"
    if (zipProc.running) { nextZip = { folder: folder, pid: pid }; return "ok" }
    nextZip = null
    zipProc.command = ["tail", "-s", "0.5", "--pid=" + pid, "-f", "/dev/null"]
    zipName = String(folder)
    zipProc.running = true
    return "ok"
  }
  property var nextZip: null
  Process {
    id: zipProc
    onExited: {
      var next = transfer.nextZip
      if (next) Qt.callLater(transfer.zip, next.folder, next.pid)
      else transfer.zipName = ""
    }
  }
}
