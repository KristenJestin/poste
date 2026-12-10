import QtQuick
import Quickshell
import Quickshell.Wayland

// The banner's window on a screen: the whole screen, fixed size (a piece that arrives or
// leaves only changes the content, the compositor never resizes the surface), above
// everything, without keyboard. The mouse goes through everywhere except on the notification cards.
//
// At the top, the stack, just under the bottom edge of the island as it is drawn: it follows its
// spring frame by frame, so it goes down under a view that opens and goes up when it
// closes, without ever covering it. From top to bottom: the dictated text, then the OSD. Each
// piece keeps the place it takes (`space`, animated), those below slide when it arrives or
// leaves. The OSD and the dictated text go to the active screen.
//
// At the top left, the notifications: they come from outside, they have nothing to do with the
// island. Against the top of the screen, at the margin of the windows (Hyprland's gaps_out). A
// notification stays on the screen where it appeared (rule of the service).
//
// At the bottom of the active screen, alone: the dictation pill.
PanelWindow {
  id: win
  required property var bandeau

  readonly property string screenName: screen ? String(screen.name) : ""
  readonly property bool focused: bandeau.focusedScreen === "" || bandeau.focusedScreen === screenName

  // Top of the stack: a gap under this screen's island (the top of the screen without an island).
  readonly property real stackTop: (bandeau.islandEdges[screenName] || 0) + bandeau.islandGap
  // Margin of the notifications from the edges: the same value as Hyprland's gaps_out, set by
  // hand (change both together).
  readonly property int windowMargin: 10

  visible: dictation.live || osdView.live || notifs.live || pill.live
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore
  anchors { top: true; bottom: true; left: true; right: true }
  WlrLayershell.namespace: "poste-bandeau"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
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

  DictationView {
    id: dictation
    bandeau: win.bandeau
    active: win.focused && win.bandeau.dictTextShown
    anchors.horizontalCenter: parent.horizontalCenter
    y: win.stackTop
    maxTextWidth: Math.max(240, Math.min(900, win.width * 0.6))
  }

  OsdView {
    id: osdView
    bandeau: win.bandeau
    // An OSD with a bar (volume, brightness) shows in the island itself (IslandWindow.qml, osdRow);
    // only the message ones (music) stay here.
    active: win.focused && win.bandeau.osdOpen && !win.bandeau.osd.hasProgress
    anchors.horizontalCenter: parent.horizontalCenter
    y: win.stackTop + dictation.space
  }

  NotificationView {
    id: notifs
    bandeau: win.bandeau
    screenName: win.screenName
    align: "left"
    anchors.left: parent.left
    // A toast's icon (a 44 px circle at the card's leading edge) lands on the bell of the
    // notification island (IslandWindow.qml, notifIsland: in the corner, 50 wide, 38 high): its center at 25, 19.
    anchors.leftMargin: 3
    y: -3
  }

  DictationPill {
    id: pill
    bandeau: win.bandeau
    active: win.focused && win.bandeau.dictActive
    anchors.horizontalCenter: parent.horizontalCenter
    y: win.height - win.bandeau.bottomMargin - height
  }
}
