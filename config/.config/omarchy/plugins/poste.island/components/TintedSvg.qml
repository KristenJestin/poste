import QtQuick
import Quickshell.Io

// An SVG file drawn in one color: only its shape is kept, its own colors are not (a tile's icon,
// docs/tiles-format.md). Every fill and stroke that is not "none" takes the color, and the root
// gets it as the default fill, so a path without a fill follows too. Stick to filled paths: Qt's
// SVG renderer has no mask nor filter.
Item {
  id: svg
  property string path: ""
  property color color: "white"
  property int size: 18

  implicitWidth: size
  implicitHeight: size
  readonly property bool ready: image.status === Image.Ready

  property string raw: ""
  FileView {
    path: svg.path
    printErrors: false
    onLoaded: svg.raw = text()
    onLoadFailed: svg.raw = ""
  }

  function hex(v) { var h = Math.round(v * 255).toString(16); return h.length < 2 ? "0" + h : h }
  readonly property string source: {
    var text = raw
    if (text === "") return ""
    var rgb = "#" + hex(color.r) + hex(color.g) + hex(color.b)
    var paint = function(m, attr, value) { return value.trim() === "none" ? m : attr + '="' + rgb + '"' }
    text = text.replace(/<!--[\s\S]*?-->/g, "")
      .replace(/\b(fill|stroke)="([^"]*)"/g, paint)
      .replace(/\b(fill|stroke)\s*:\s*([^;"']+)/g, function(m, attr, value) {
        return value.trim() === "none" ? m : attr + ":" + rgb
      })
      .replace(/<svg\b([^>]*)>/, function(m, attrs) {
        return /\bfill=/.test(attrs) ? m : '<svg fill="' + rgb + '"' + attrs + '>'
      })
    return "data:image/svg+xml;charset=utf-8," + encodeURIComponent(text)
  }

  Image {
    id: image
    anchors.fill: parent
    source: svg.source
    sourceSize: Qt.size(svg.size * 2, svg.size * 2)
    fillMode: Image.PreserveAspectFit
    smooth: true
    opacity: svg.color.a
  }
}
