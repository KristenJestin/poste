import QtQuick
import "WorkspaceGroups.js" as WorkspaceGroups

// This screen's workspaces as a thin line along the bottom of the resting island,
// under the clock: one short segment per workspace (the same ones as before, 1-5
// always, beyond them those that exist, then the visiting groups after a wider gap).
// The one displayed is the accent, those that have windows are light, the empty
// ones barely there. The hit area is taller than the line; a click shows that
// workspace on this screen.
Row {
  id: line
  required property var host
  required property string screenName
  required property int offset
  // Alone against an edge of the screen, "top" or "bottom", over any wallpaper or window
  // (IslandWindow.qml, EdgeLine): flat against it, round on the other side.
  property string edge: ""
  readonly property bool alone: edge !== ""
  spacing: 4
  height: 10

  readonly property int activeId: host.activeWorkspaces[screenName] !== undefined ? host.activeWorkspaces[screenName] : -1
  // Global ids to draw, 0 for the gap before each visiting group.
  readonly property var cells: WorkspaceGroups.cells(host.windowCounts, activeId, offset, host.visitingWorkspaces[screenName])

  Repeater {
    model: line.cells
    delegate: Item {
      id: cell
      required property int modelData
      readonly property bool divider: modelData === 0
      readonly property bool active: line.activeId === modelData
      readonly property bool occupied: (line.host.windowCounts[modelData] || 0) > 0
      // Short ticks; the shown workspace a longer one.
      width: divider ? 8 : active ? 26 : 14
      Behavior on width { NumberAnimation { duration: 260 * line.host.motionScale; easing.type: Easing.OutQuint } }
      height: line.height

      // A thin dark edge sets it off from what is under it.
      Rectangle {
        visible: line.alone && !cell.divider
        y: line.edge === "bottom" ? parent.height - height : 0
        x: -1
        width: parent.width + 2
        height: 5
        topLeftRadius: line.edge === "bottom" ? 3 : 0
        topRightRadius: topLeftRadius
        bottomLeftRadius: line.edge === "top" ? 3 : 0
        bottomRightRadius: bottomLeftRadius
        color: Qt.rgba(0, 0, 0, 0.35)
      }
      Rectangle {
        visible: !cell.divider
        // Against the bottom of the hit area, itself against the bottom edge of the island; alone,
        // against the edge of the screen.
        y: line.edge === "top" ? 0 : parent.height - height - (line.alone ? 0 : 1)
        width: parent.width
        height: 4
        topLeftRadius: line.edge === "top" ? 0 : line.alone ? 2.5 : 2
        topRightRadius: topLeftRadius
        bottomLeftRadius: line.edge === "bottom" ? 0 : line.alone ? 2.5 : 2
        bottomRightRadius: bottomLeftRadius
        color: cell.active ? line.host.colorAccent : line.host.colorText
        opacity: cell.active ? 1 : mouse.containsMouse ? 0.9 : cell.occupied ? (line.alone ? 0.75 : 0.5) : line.alone ? 0.3 : 0.16
        Behavior on color { ColorAnimation { duration: 300 * line.host.motionScale } }
        Behavior on opacity { NumberAnimation { duration: 200 * line.host.motionScale } }
      }
      MouseArea {
        id: mouse
        visible: !cell.divider
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: line.host.focusWorkspace(cell.modelData, line.screenName)
      }
    }
  }
}
