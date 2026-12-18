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
  // The pointer's last position in the window, which covers the whole screen: it stays the same
  // while the island grows, moves or resizes the list under a still pointer, which changes the
  // position in this area.
  property real lastX: -1
  property real lastY: -1
  function remember(x, y) {
    var p = area.mapToItem(null, x, y)
    var same = lastX >= 0 && Math.abs(p.x - lastX) < 1 && Math.abs(p.y - lastY) < 1
    lastX = p.x
    lastY = p.y
    return same
  }
  onEntered: remember(mouseX, mouseY)
  onExited: { lastX = -1; lastY = -1 }
  onPositionChanged: function(mouse) {
    var first = lastX < 0
    if (!remember(mouse.x, mouse.y) && !first) area.moved(mouse.x, mouse.y)
  }
}
