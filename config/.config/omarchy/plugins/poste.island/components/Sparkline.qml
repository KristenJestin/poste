import QtQuick
import QtQuick.Shapes

// A small area graph of values 0..1, the newest on the right, over a fixed number of slots
// (the graph fills from the right as the history grows).
Shape {
  id: spark
  property var values: []
  property int slots: 100
  property color color: "white"
  preferredRendererType: Shape.CurveRenderer

  readonly property string pathText: {
    var n = values.length
    if (n < 2 || width <= 0 || height <= 0) return ""
    var step = width / Math.max(1, slots - 1)
    var x0 = width - (n - 1) * step
    var d = "M " + x0.toFixed(1) + " " + height
    for (var i = 0; i < n; i++) {
      var y = height - Math.max(0, Math.min(1, values[i])) * (height - 1)
      d += " L " + (x0 + i * step).toFixed(1) + " " + y.toFixed(1)
    }
    d += " L " + width.toFixed(1) + " " + height + " Z"
    return d
  }

  ShapePath {
    strokeWidth: -1
    fillColor: Qt.rgba(spark.color.r, spark.color.g, spark.color.b, 0.22)
    PathSvg { path: spark.pathText }
  }
  ShapePath {
    strokeColor: spark.color
    strokeWidth: 1.5
    fillColor: "transparent"
    PathSvg {
      path: spark.pathText === "" ? "" : spark.pathText.replace(/^M [^L]*L /, "M ").replace(/ L [^L]* Z$/, "")
    }
  }
}
