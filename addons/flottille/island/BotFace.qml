import QtQuick
import QtQuick.Effects

// A bot's face, as Flottille draws it: the face alone, nothing added beside or behind it but a
// soft shadow, which sets it off from a wallpaper of its color. The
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
  layer.enabled: true
  layer.smooth: true
  layer.textureSize: Qt.size(Math.ceil(width * 3), Math.ceil(height * 3))
  layer.effect: MultiEffect {
    shadowEnabled: true
    shadowColor: "#000000"
    shadowOpacity: 1
    shadowBlur: 1
    blurMax: 12
    shadowScale: 1.06
    shadowVerticalOffset: 1
  }
  function ask() { if (bot && drawn) service.askFace(bot, expression) }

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
