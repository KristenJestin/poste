import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

// The banner's window on a screen: the whole screen, fixed size (a piece that arrives or
// leaves only changes the content, the compositor never resizes the surface), above
// everything, without keyboard except while a written answer is open (a click opened it; Escape,
// sending or a click elsewhere gives it back). The mouse goes through everywhere except on the notification cards.
//
// At the top, the stack, just under the bottom edge of the island as it is drawn: it follows its
// spring frame by frame, so it goes down under a view that opens and goes up when it
// closes, without ever covering it: the OSD. Which screens show it, the notifications and the
// dictation is a setting (Bandeau.qml, showsOn).
//
// At the top left, the notifications: they come from outside, they have nothing to do with the
// island. Against the top of the screen, at the margin of the windows (Hyprland's gaps_out). A
// notification stays on the screen where it appeared (rule of the service).
//
// At the bottom of the screen, alone: the dictation pill (microphone, wave, dictated text).
PanelWindow {
  id: win
  required property var bandeau

  readonly property string screenName: screen ? String(screen.name) : ""

  // Top of the stack: a gap under this screen's island (the top of the screen without an island).
  readonly property real stackTop: (bandeau.islandEdges[screenName] || 0) + bandeau.islandGap
  // Margin of the notifications from the edges: the same value as Hyprland's gaps_out, set by
  // hand (change both together).
  readonly property int windowMargin: 10

  visible: osdView.live || notifs.live || pill.live
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  anchors { top: true; bottom: true; left: true; right: true }
  WlrLayershell.namespace: "poste-bandeau"
  WlrLayershell.layer: WlrLayer.Overlay
  // Exclusive first (Hyprland does not give the keyboard to a mapped surface that only turns
  // OnDemand), then on demand under the grab, as the island does.
  WlrLayershell.keyboardFocus: !notifs.writing ? WlrKeyboardFocus.None
    : focusGrab.armed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive
  HyprlandFocusGrab {
    id: focusGrab
    windows: [win]
    property bool armed: false
    active: notifs.writing && armed
    onCleared: notifs.stopWriting()
  }
  Timer { interval: 120; running: notifs.writing; onTriggered: focusGrab.armed = true }
  Connections {
    target: notifs
    function onWritingChanged() { if (!notifs.writing) focusGrab.armed = false }
  }
  mask: Region { item: hitArea }

  // Only area that takes the mouse: the column of notification cards. Direct child of the
  // window, so that the mask follows when the column grows or shrinks.
  Item {
    id: hitArea
    x: notifs.x
    y: notifs.y
    width: notifs.width
    height: notifs.cardsHeight
  }

  OsdView {
    id: osdView
    bandeau: win.bandeau
    // An OSD with a bar (volume, brightness) shows in the island itself (IslandWindow.qml, osdRow);
    // only the message ones (music) stay here.
    active: win.bandeau.showsOn("messages", win.screenName) && win.bandeau.osdOpen && !win.bandeau.osd.hasProgress
    anchors.horizontalCenter: parent.horizontalCenter
    y: win.stackTop
  }

  NotificationView {
    id: notifs
    // Room for the longest request, its title and its buttons.
    maxBodyHeight: Math.max(120, win.height - 260)
    bandeau: win.bandeau
    screenName: win.screenName
    align: "left"
    anchors.left: parent.left
    // Off the edges: a card is never stuck to the screen.
    anchors.leftMargin: 8
    y: 8
  }

  DictationPill {
    id: pill
    bandeau: win.bandeau
    active: win.bandeau.showsOn("dictation", win.screenName) && win.bandeau.dictActive
    maxTextWidth: Math.max(200, Math.min(640, win.width * 0.5))
    anchors.horizontalCenter: parent.horizontalCenter
    y: win.height - win.bandeau.bottomMargin - height
  }
}
