import QtQuick

// Hover selection for a list: one static area laid over the rows, which reports real pointer
// moves only. Qt sends hover moves at the same position when the rows change under a still
// pointer (typing a search, entering a submenu, a list opening under the pointer), and the
// pointer entering the area is not a move either: the selection stays where the keyboard put
// it until the pointer really moves. It takes no button, so clicks reach the rows under it.
MouseArea {
  id: area
  // A real move, at (x, y) in this area's coordinates.
  signal moved(real x, real y)

  hoverEnabled: true
  acceptedButtons: Qt.NoButton
  z: 10
  property real lastX: -1
  property real lastY: -1
  onEntered: { lastX = mouseX; lastY = mouseY }
  onExited: { lastX = -1; lastY = -1 }
  onPositionChanged: function(mouse) {
    var didMove = lastX >= 0 && (mouse.x !== lastX || mouse.y !== lastY)
    lastX = mouse.x
    lastY = mouse.y
    if (didMove) area.moved(mouse.x, mouse.y)
  }
}
