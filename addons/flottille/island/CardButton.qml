import QtQuick

// A button of a bot's card. `detail`: a second, quieter line (the description of a choice); `hint`:
// the key that picks it, at its right.
Rectangle {
  id: button
  required property var host
  property string label
  property string detail: ""
  property string hint: ""
  property bool main: false
  property bool quiet: false
  property bool chosen: false
  property bool wide: false
  signal clicked()
  implicitWidth: Math.ceil(labelText.implicitWidth) + 26
  implicitHeight: lines.implicitHeight + 14
  radius: 11
  color: main ? (mouse.containsMouse ? Qt.lighter(host.colorAccent, 1.12) : host.colorAccent)
    : chosen ? host.withAlpha(host.colorAccent, mouse.containsMouse ? 0.42 : 0.32)
    : host.withAlpha(host.colorText, mouse.containsMouse ? 0.17 : quiet ? 0 : 0.09)
  scale: mouse.pressed ? 0.98 : 1
  opacity: enabled ? 1 : 0.45
  Behavior on color { ColorAnimation { duration: 120 } }
  Column {
    id: lines
    x: 13
    width: button.width - 26 - (button.hint !== "" ? 18 : 0)
    anchors.verticalCenter: parent.verticalCenter
    spacing: 1
    Text {
      id: labelText
      width: parent.width
      horizontalAlignment: button.wide ? Text.AlignLeft : Text.AlignHCenter
      text: button.label
      textFormat: Text.PlainText
      wrapMode: button.wide ? Text.Wrap : Text.NoWrap
      color: button.main ? button.host.colorAccentText : button.quiet && !mouse.containsMouse ? button.host.withAlpha(button.host.colorText, 0.6) : button.host.colorText
      font.family: button.host.uiFont
      font.pixelSize: 13
      font.weight: Font.DemiBold
    }
    Text {
      visible: button.detail !== ""
      width: parent.width
      text: button.detail
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      color: button.host.withAlpha(button.host.colorText, 0.65)
      font.family: button.host.uiFont
      font.pixelSize: 12
    }
  }
  Text {
    visible: button.hint !== ""
    anchors.right: parent.right
    anchors.rightMargin: 13
    anchors.verticalCenter: parent.verticalCenter
    text: button.hint
    color: button.host.withAlpha(button.host.colorText, 0.5)
    font.family: button.host.uiFont
    font.pixelSize: 11
  }
  MouseArea { id: mouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: button.clicked() }
}
