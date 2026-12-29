import QtQuick

// The card that unfolds under a bubble, the same everywhere: its color, its edge, its roundness and
// the way it comes and goes. Used by the island's own (ActivityCard, "+N" list) and, through
// `host.hoverCard` (its address), by the modules (slot "beside").
// Under a bar (Island.qml, bar) it is not a card below the bubble: the black of the bar grows from
// the bubble, down to the end of the card. Who places it says where it comes from: `hang`, how far
// above it the top of the screen is, `seedX` and `seedWidth`, the bubble in the card's frame. Its
// `z` then goes below the bubbles', which stay in sight on the black.
Rectangle {
  id: frame
  default property alias content: inner.data
  readonly property alias body: inner
  property var host
  property bool shown: false
  property real hang: 0
  property real seedX: width / 2 - 20
  property real seedWidth: 40
  readonly property bool hung: !!host && host.bar === true && hang > 0
  radius: 28
  color: !host || hung ? "transparent" : host.cardColor
  border.width: 1
  border.color: host && !hung ? host.withAlpha(host.colorText, 0.08) : "transparent"
  opacity: hung ? (grown > 0.01 ? 1 : 0) : shown ? 1 : 0
  scale: shown || hung ? 1 : 0.94
  transformOrigin: Item.Top
  visible: opacity > 0.01
  Behavior on opacity { enabled: !frame.hung; NumberAnimation { duration: frame.shown ? 180 : 130; easing.type: Easing.OutCubic } }
  Behavior on scale { NumberAnimation { duration: frame.shown ? 320 * (frame.host ? frame.host.motionScale : 1) : 140; easing.type: frame.shown ? Easing.OutBack : Easing.InCubic; easing.overshoot: 1.2 } }

  // 0: the bubble alone; 1: the whole card.
  property real grown: shown ? 1 : 0
  Behavior on grown { NumberAnimation { duration: (frame.shown ? 360 : 190) * (frame.host ? frame.host.motionScale : 1); easing.type: frame.shown ? Easing.OutBack : Easing.InOutCubic; easing.overshoot: 0.7 } }
  function between(a, b) { return a + (b - a) * grown }
  BarShape {
    visible: frame.hung
    x: frame.between(frame.seedX, 0)
    y: -frame.hang
    width: frame.between(frame.seedWidth, frame.width)
    height: frame.between(frame.host ? frame.host.restHeight : 0, frame.hang + frame.height)
    opacity: Math.min(1, frame.grown * 5)
    radius: Math.min(height / 2, frame.radius)
  }
  Item {
    id: inner
    anchors.fill: parent
    opacity: frame.hung ? Math.max(0, Math.min(1, (frame.grown - 0.5) * 2)) : 1
  }
}
