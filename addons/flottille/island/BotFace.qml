import QtQuick
import QtQuick.Effects

// A bot's face, as Flottille draws it: the face alone, nothing added beside or behind it but a
// thin white line around it, which sets it off from any wallpaper. The
// last one stays until the next is drawn. A look that is not a face (an icon, a picture): the
// first letter of its name on its color.
Item {
  id: face
  required property var service
  required property var host
  property var bot: null
  readonly property string expression: bot ? service.shownExpression(bot) : ""
  readonly property bool drawn: !!bot && !!bot.appearance && bot.appearance.kind === "face"
  readonly property string now: drawn ? service.face(bot, expression) : ""
  property string shown: ""
  onNowChanged: if (now !== "") shown = now
  // Not drawn yet, or forgotten by a new start of Flottille.
  onExpressionChanged: ask()
  onBotChanged: ask()
  Connections { target: face.service; function onFacesChanged() { face.ask() } }
  Component.onCompleted: { ask(); if (now !== "") shown = now }
  function ask() { if (bot && drawn) service.askFace(bot, expression) }

  // The line: the same drawing all white, a pixel aside each way, under it. It follows whatever
  // Flottille draws, and is kept as one picture until the drawing changes.
  Item {
    anchors.fill: parent
    visible: face.drawn && face.shown !== ""
    layer.enabled: visible
    layer.smooth: true
    layer.effect: MultiEffect { brightness: 1; colorization: 1; colorizationColor: "#ffffff" }
    Repeater {
      model: 12
      Image {
        required property int index
        x: 1.2 * Math.cos(index * Math.PI / 6)
        y: 1.2 * Math.sin(index * Math.PI / 6)
        width: parent.width
        height: parent.height
        source: face.shown
        sourceSize: Qt.size(96, 96)
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
        retainWhileLoading: true
      }
    }
  }
  Image {
    anchors.fill: parent
    visible: face.drawn
    source: face.shown
    sourceSize: Qt.size(96, 96)
    fillMode: Image.PreserveAspectFit
    smooth: true
    mipmap: true
    retainWhileLoading: true
  }
  Rectangle {
    anchors.fill: parent
    anchors.margins: parent.width * 0.1
    visible: !face.drawn && !!face.bot
    radius: width / 2
    color: face.bot && face.bot.appearance && face.bot.appearance.colour ? face.bot.appearance.colour : face.host.pillColor
    opacity: face.expression === "offline" ? 0.4 : 1
    Text {
      anchors.centerIn: parent
      text: face.bot ? face.bot.name.charAt(0).toUpperCase() : ""
      color: "#ffffff"
      font.family: face.host.uiFont
      font.pixelSize: parent.height * 0.5
      font.weight: Font.DemiBold
    }
  }
}
