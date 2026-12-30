import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

// Hyprland's screens, asked directly on its request socket (`j/monitors`).
//
// Not Hyprland.refreshMonitors(): Quickshell removes from its list the screens missing from an
// answer, and never adds one from it. An answer made just before a screen comes back (a wake-up)
// but read just after makes it forget that screen for good: with a single screen,
// Hyprland.focusedMonitor then stays null until the shell restarts. Polling it, as the lock
// detection did, is what made the race likely.
Item {
  id: root

  // The last answer, and the screen it calls focused.
  property var monitors: []
  readonly property string focusedName: {
    for (var i = 0; i < monitors.length; i++) if (monitors[i].focused) return String(monitors[i].name)
    return ""
  }
  signal answered()

  property string buffer: ""
  // Asked again while an answer was on its way: that one may be out of date.
  property bool again: false
  function refresh() {
    if (socket.connected || giveUp.running) { again = true; return }
    again = false
    buffer = ""
    giveUp.restart()
    socket.connected = true
  }
  function finish() {
    if (!giveUp.running) return
    giveUp.stop()
    var list = null
    try { list = JSON.parse(buffer) } catch (e) {}
    buffer = ""
    if (Array.isArray(list)) { monitors = list; answered() }
    if (again) Qt.callLater(refresh)
  }

  Socket {
    id: socket
    path: Hyprland.requestSocketPath
    parser: SplitParser { splitMarker: ""; onRead: function(data) { root.buffer += data } }
    onConnectedChanged: {
      if (connected) { write("j/monitors"); flush() }
      else root.finish()
    }
    onError: root.finish()
  }
  // A compositor that does not answer must not stop the following requests.
  Timer { id: giveUp; interval: 2000; onTriggered: { socket.connected = false; root.buffer = ""; if (root.again) root.refresh() } }
}
