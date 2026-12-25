import QtQuick

// Where the user writes in a bot's card: Enter sends, Shift+Enter goes to the line, Escape closes
// the card. What is written is kept by the service (`draft`), so a closed card loses nothing.
Rectangle {
  id: field
  required property var host
  required property var service
  required property string draft
  property string placeholder: ""
  // Without it, the field is one part of a longer answer that a button sends.
  property bool sends: true
  readonly property string text: input.text.trim()
  signal submitted(string text)
  signal escaped()
  // Nothing can be written for now.
  property bool locked: false
  function clear() { input.text = "" }
  function focusInput() { input.forceActiveFocus() }
  // Goes on with what was typed before it had the keyboard.
  function type(text) { focusInput(); input.insert(input.cursorPosition, text) }
  implicitHeight: Math.min(input.implicitHeight, 96) + 18
  radius: 14
  color: host.withAlpha(host.colorText, 0.07)

  Flickable {
    id: scroll
    anchors.fill: parent
    anchors.margins: 9
    anchors.leftMargin: 12
    anchors.rightMargin: field.sends ? 40 : 12
    contentHeight: input.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    TextEdit {
      id: input
      width: scroll.width
      height: Math.max(implicitHeight, scroll.height)
      wrapMode: TextEdit.Wrap
      textFormat: TextEdit.PlainText
      color: field.host.colorText
      selectionColor: field.host.withAlpha(field.host.colorAccent, 0.5)
      selectByMouse: true
      font.family: field.host.uiFont
      font.pixelSize: 13
      // Not disabled: that would take the keyboard away, Escape with it.
      readOnly: field.service.sending || field.locked
      opacity: readOnly ? 0.5 : 1
      onTextChanged: field.service.drafts[field.draft] = text
      onCursorRectangleChanged: {
        if (cursorRectangle.y < scroll.contentY) scroll.contentY = cursorRectangle.y
        else if (cursorRectangle.y + cursorRectangle.height > scroll.contentY + scroll.height) scroll.contentY = cursorRectangle.y + cursorRectangle.height - scroll.height
      }
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) { event.accepted = true; field.escaped() }
        else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && !(event.modifiers & Qt.ShiftModifier)) { event.accepted = true; field.submit() }
      }
      Component.onCompleted: { text = field.service.drafts[field.draft] || ""; cursorPosition = text.length }
      Connections {
        target: field.service
        function onDraftCleared(name) { if (name === field.draft) input.text = "" }
      }
    }
  }
  function submit() {
    if (!sends || text === "" || service.sending || locked) return
    submitted(text)
  }
  Text {
    x: 12
    width: scroll.width
    anchors.verticalCenter: parent.verticalCenter
    visible: input.text === "" && input.preeditText === ""
    text: field.placeholder
    textFormat: Text.PlainText
    elide: Text.ElideRight
    color: field.host.withAlpha(field.host.colorText, 0.5)
    font: input.font
  }
  Rectangle {
    visible: field.sends
    anchors.right: parent.right
    anchors.rightMargin: 5
    anchors.bottom: parent.bottom
    anchors.bottomMargin: 5
    width: 26; height: 26; radius: 13
    opacity: field.text === "" || field.service.sending ? 0.4 : 1
    color: field.host.withAlpha(field.host.colorText, sendMouse.containsMouse ? 0.18 : 0.1)
    Text { anchors.centerIn: parent; text: "󰒊"; color: field.host.colorText; font.family: field.host.fontFamily; font.pixelSize: 14 }
    MouseArea { id: sendMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: field.submit() }
  }
}
