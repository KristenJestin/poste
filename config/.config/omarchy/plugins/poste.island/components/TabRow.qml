import QtQuick
import Quickshell

// A browser tab that plays without a player of its own (BrowserTabs.qml): its title, where it
// comes from, a mute button; the wheel sets its volume. `slider` adds the volume slider (the
// player view). Click on the title: its window comes to the front.
Item {
  id: row
  required property var host
  required property var node
  property bool slider: false
  signal closeRequested()

  readonly property var tabs: host.browserTabs
  readonly property real volume: host.volumeOf(node)
  readonly property bool muted: host.mutedOf(node) || volume <= 0
  implicitHeight: slider ? 84 : 52

  WheelHandler { onWheel: function(event) { if (row.host.wheelVolumeOf(row.node, event.angleDelta.y)) volumeHint.restart() } }
  Timer { id: volumeHint; interval: 1200 }

  Column {
    id: said
    anchors.left: parent.left
    anchors.right: muteButton.left
    anchors.rightMargin: 12
    y: 26 - height / 2
    spacing: 1
    Text {
      width: parent.width
      text: row.tabs.titleOf(row.node)
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: row.host.withAlpha(row.host.colorText, row.muted ? 0.55 : 1)
      font.family: row.host.uiFont
      font.pixelSize: row.slider ? 15 : 13
      font.weight: Font.DemiBold
    }
    Text {
      width: parent.width
      text: volumeHint.running && !row.slider ? Math.round(Math.max(0, row.volume) * 100) + " %"
        : row.tabs.sourceOf(row.node) + (row.muted ? "  ·  muted" : "")
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: row.host.colorMuted
      font.family: row.host.uiFont
      font.pixelSize: row.slider ? 13 : 11
      font.features: { "tnum": 1 }
    }
  }
  MouseArea {
    anchors.fill: said
    anchors.margins: -4
    cursorShape: Qt.PointingHandCursor
    onClicked: {
      Quickshell.execDetached([Quickshell.env("HOME") + "/.config/omarchy/plugins/poste.island/bin/poste-focus-player",
        row.tabs.appOf(row.node), row.tabs.titleOf(row.node)])
      row.closeRequested()
    }
  }
  Rectangle {
    id: muteButton
    anchors.right: parent.right
    y: 26 - height / 2
    width: row.slider ? 0 : 32; height: 32; radius: 16
    visible: !row.slider
    color: muteMouse.containsMouse ? row.host.withAlpha(row.host.colorText, 0.12) : "transparent"
    Glyph {
      anchors.centerIn: parent
      glyph: row.muted ? "󰝟" : "󰕾"
      color: row.muted ? row.host.colorMuted : row.host.colorText
      fontFamily: row.host.fontFamily
      pixelSize: 16
      stroke: 1.5
    }
    MouseArea { id: muteMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: row.tabs.toggleMute(row.node) }
  }
  LevelSlider {
    visible: row.slider
    y: 52
    width: parent.width
    host: row.host
    value: Math.max(0, row.volume)
    muted: row.muted
    onMoved: function(v) { row.host.setVolumeOf(row.node, v) }
    onMuteClicked: row.tabs.toggleMute(row.node)
  }
}
