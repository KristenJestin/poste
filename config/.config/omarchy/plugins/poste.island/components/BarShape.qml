import QtQuick
import QtQuick.Shapes

// The black that hangs from the bar (Island.qml, bar): square on top, round below, two concave ears
// that join it to the edge of the screen, as the island's own.
Rectangle {
  id: shape
  property real ear: 14
  color: "black"
  radius: 24
  topLeftRadius: 0
  topRightRadius: 0
  Repeater {
    model: 2
    delegate: Shape {
      required property int index
      readonly property bool isLeft: index === 0
      readonly property real size: shape.ear
      x: isLeft ? -size : shape.width
      width: size
      height: size
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: -1
        fillColor: shape.color
        startX: isLeft ? 0 : size; startY: 0
        PathLine { x: isLeft ? size : 0; y: 0 }
        PathLine { x: isLeft ? size : 0; y: size }
        PathArc { x: isLeft ? 0 : size; y: 0; radiusX: size; radiusY: size; direction: isLeft ? PathArc.Counterclockwise : PathArc.Clockwise }
      }
    }
  }
}
