import QtQuick
import Quickshell.Io

// Processor and memory, for the control center (Island.qml: root.stats): read from /proc every
// 3 s (one short `cat`, no daemon), with the last 5 minutes kept for the small graphs, and the
// hottest temperature sensor (hwmon). Processor: the share of time not idle (idle + iowait out)
// between two readings. Memory: used = total - available (the cache is not counted).
Item {
  id: stats
  readonly property int interval: 3000
  readonly property int historyLength: 100

  property real cpu: 0                 // 0..1
  property real memUsed: 0             // bytes
  property real memTotal: 0
  readonly property real mem: memTotal > 0 ? memUsed / memTotal : 0
  property real temperature: 0         // °C, 0 when no sensor
  property var cpuHistory: []
  property var memHistory: []

  property var lastBusy: -1
  property var lastTotal: -1

  function push(list, v) {
    var next = list.concat([v])
    if (next.length > historyLength) next = next.slice(next.length - historyLength)
    return next
  }

  // "6.1 / 31.2 GB"
  function memText() {
    function gb(b) { return (b / 1073741824).toFixed(1) }
    return memTotal > 0 ? gb(memUsed) + " / " + gb(memTotal) + " GB" : ""
  }

  Process {
    id: reader
    command: ["sh", "-c", "head -n1 /proc/stat; grep -E '^(MemTotal|MemAvailable):' /proc/meminfo; t=0; for f in /sys/class/hwmon/hwmon*/temp*_input; do [ -r \"$f\" ] && read v < \"$f\" && [ \"$v\" -gt \"$t\" ] && [ \"$v\" -lt 125000 ] && t=$v; done 2>/dev/null; echo temp $t"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text).split("\n")
        var mem = {}
        for (var i = 0; i < lines.length; i++) {
          var f = lines[i].trim().split(/\s+/)
          if (f[0] === "cpu") {
            var v = f.slice(1).map(Number)
            var total = 0
            for (var k = 0; k < v.length; k++) total += v[k] || 0
            var idle = (v[3] || 0) + (v[4] || 0)
            var busy = total - idle
            if (stats.lastTotal >= 0 && total > stats.lastTotal) {
              stats.cpu = Math.max(0, Math.min(1, (busy - stats.lastBusy) / (total - stats.lastTotal)))
              stats.cpuHistory = stats.push(stats.cpuHistory, stats.cpu)
            }
            stats.lastBusy = busy
            stats.lastTotal = total
          } else if (f[0] === "MemTotal:" || f[0] === "MemAvailable:") {
            mem[f[0]] = Number(f[1]) * 1024
          } else if (f[0] === "temp") {
            stats.temperature = Number(f[1]) / 1000
          }
        }
        if (mem["MemTotal:"]) {
          stats.memTotal = mem["MemTotal:"]
          stats.memUsed = mem["MemTotal:"] - (mem["MemAvailable:"] || 0)
          stats.memHistory = stats.push(stats.memHistory, stats.mem)
        }
      }
    }
  }
  Timer {
    interval: stats.interval
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!reader.running) reader.running = true
  }
}
