import QtQuick

// The card that unfolds under a bubble, the same everywhere: its color, its edge, its roundness and
// the way it comes and goes. Used by the island's own (ActivityCard, "+N" list) and, through
// `host.hoverCard` (its address), by the modules (slot "beside").
Rectangle {
  id: frame
  property var host
  property bool shown: false
  radius: host && host.cardRadius ? host.cardRadius : 16
  color: host ? host.cardColor : "transparent"
  border.width: 1
  border.color: host ? host.withAlpha(host.colorText, 0.08) : "transparent"
  opacity: shown ? 1 : 0
  scale: shown ? 1 : 0.94
  transformOrigin: Item.Top
  visible: opacity > 0.01
  Behavior on opacity { NumberAnimation { duration: frame.shown ? 180 : 130; easing.type: Easing.OutCubic } }
  Behavior on scale { NumberAnimation { duration: frame.shown ? 320 * (frame.host ? frame.host.motionScale : 1) : 140; easing.type: frame.shown ? Easing.OutBack : Easing.InCubic; easing.overshoot: 1.2 } }
}
