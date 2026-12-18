import QtQuick
import QtTest
import "../../config/.config/omarchy/plugins/poste.island/components"

// HoverSelect reports real pointer moves only: not the pointer entering, not the hover moves Qt
// sends when the rows change under a still pointer, not the list moving under it (the island
// growing as the launcher opens).
Item {
  id: root
  width: 400
  height: 400
  property int moves: 0

  Item {
    id: card
    x: 50
    y: 50
    width: 200
    height: 200
    HoverSelect {
      anchors.fill: parent
      onMoved: root.moves++
    }
  }

  TestCase {
    name: "HoverSelect"
    when: windowShown

    function test_only_real_moves() {
      mouseMove(root, 100, 100)
      wait(20)
      compare(root.moves, 0, "entering is not a move")
      mouseMove(root, 100, 100)
      wait(20)
      compare(root.moves, 0, "the same position is not a move")
      card.x = 70
      card.y = 40
      mouseMove(root, 100, 100)
      wait(20)
      compare(root.moves, 0, "the area moving under a still pointer is not a move")
      mouseMove(root, 110, 100)
      wait(20)
      compare(root.moves, 1, "a real move")
    }
  }
}
