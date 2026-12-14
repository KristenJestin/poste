import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Widgets
import "ModulePlayers.js" as ModulePlayers

// What plays next, under a player's tile in the music card once it is opened by a click (a hover
// shows the tile alone). Only for a player whose module declares a `queue` command (`player` in
// its island.json); a click on a track plays it (`queuePlay` plus its position). Nothing after
// the current track, or no such command: nothing shown.
Item {
  id: next
  required property var host
  required property var mpris
  property bool shown: false
  readonly property var extras: host.extrasOf(mpris)
  readonly property bool able: extras.queue.length > 0
  property var tracks: []
  readonly property int maxRows: 4
  readonly property real rowH: 42

  implicitHeight: shown && tracks.length > 0 ? 34 + tracks.length * rowH + 10 : 0
  height: implicitHeight
  Behavior on height { NumberAnimation { duration: 320 * next.host.motionScale; easing.type: Easing.OutQuint } }
  clip: true
  opacity: shown && tracks.length > 0 ? 1 : 0
  Behavior on opacity { NumberAnimation { duration: 180 } }
  visible: height > 0.5

  function refresh() { if (shown && able && !proc.running) { proc.command = extras.queue; proc.running = true } }
  onShownChanged: refresh()
  Connections {
    target: next.mpris
    ignoreUnknownSignals: true
    function onTrackTitleChanged() { next.refresh() }
  }
  Process {
    id: proc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: next.tracks = ModulePlayers.upNext(text, next.maxRows,
        next.extras.coverFile.replace(/^~\//, Quickshell.env("HOME") + "/"))
    }
  }

  Rectangle {
    x: 18
    width: parent.width - 36
    height: 1
    color: next.host.withAlpha(next.host.colorText, 0.08)
  }
  Text {
    x: 18
    y: 12
    text: "Up next"
    color: next.host.colorMuted
    font.family: next.host.uiFont
    font.pixelSize: 11
    font.weight: Font.DemiBold
    font.letterSpacing: 0.4
  }
  Column {
    x: 8
    y: 32
    width: parent.width - 16
    Repeater {
      model: next.tracks
      delegate: Rectangle {
        id: row
        required property var modelData
        width: parent.width
        height: next.rowH
        radius: 10
        color: rowMouse.containsMouse ? next.host.withAlpha(next.host.colorText, 0.07) : "transparent"
        Behavior on color { ColorAnimation { duration: 140 } }
        ClippingRectangle {
          id: cover
          x: 10
          anchors.verticalCenter: parent.verticalCenter
          width: 28; height: 28; radius: 7
          color: next.host.withAlpha(next.host.colorText, 0.08)
          Image {
            id: thumb
            anchors.fill: parent
            source: row.modelData.cover !== "" ? "file://" + row.modelData.cover : ""
            sourceSize.width: 56
            sourceSize.height: 56
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: status === Image.Ready
          }
          Glyph {
            anchors.centerIn: parent
            visible: thumb.status !== Image.Ready
            glyph: "󰝚"
            color: next.host.colorMuted
            fontFamily: next.host.fontFamily
            pixelSize: 13
          }
        }
        Column {
          anchors.left: cover.right
          anchors.leftMargin: 10
          anchors.right: parent.right
          anchors.rightMargin: 10
          anchors.verticalCenter: parent.verticalCenter
          spacing: 1
          Text {
            width: parent.width
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.modelData.title
            color: next.host.colorText
            font.family: next.host.uiFont
            font.pixelSize: 13
          }
          Text {
            width: parent.width
            visible: text !== ""
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: row.modelData.artist
            color: next.host.colorMuted
            font.family: next.host.uiFont
            font.pixelSize: 11
          }
        }
        MouseArea {
          id: rowMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (next.extras.queuePlay.length > 0) {
            Quickshell.execDetached(next.extras.queuePlay.concat([String(row.modelData.pos)]))
            refreshLater.restart()
          }
        }
      }
    }
  }
  Timer { id: refreshLater; interval: 400; onTriggered: next.refresh() }
}
