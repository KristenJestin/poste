import QtQuick

// What a notification lets the user answer, under its text: the buttons of its sender and a
// written answer, in the banner's card (NotificationView.qml) and in the list
// (NotificationList.qml). A request too long to show whole (`truncated`) first offers only to
// show the rest: nothing is allowed unread.
Column {
  id: actions

  // JSON of [{ id, text }]: a string, so an unchanged list never rebuilds the buttons.
  property string buttons: "[]"
  property bool reply: false
  property string placeholder: ""
  // A request: its first button is the main one.
  property bool request: false
  property bool truncated: false
  // The user asked for the whole text.
  property bool expanded: false
  property bool armed: true
  // The written answer is open: the owner gives the keyboard.
  property bool writing: false
  property color colorText
  property color colorAccent
  property color colorOnAccent
  property string fontFamily

  signal writeRequested(bool on)
  // `action` is "" for the written answer.
  signal answered(string action, string text)

  // Not `list`: it would hide the owner's id of that name in its own bindings.
  readonly property var buttonList: { try { return JSON.parse(buttons) } catch (e) { return [] } }
  readonly property bool active: buttonList.length > 0 || reply
  // Width that keeps the buttons on one line; the written answer asks for room to write.
  readonly property real naturalWidth: writing ? 300 : buttonsRow.oneLine
  spacing: 8

  function withAlpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }

  component ActionButton: Rectangle {
    id: button
    // An inline component does not see the ids around it.
    required property var owner
    property string label
    property bool main: false
    signal clicked()
    readonly property real naturalWidth: Math.ceil(labelMetrics.advanceWidth) + 25
    width: Math.min(naturalWidth, owner.width)
    height: 30
    radius: 11
    color: main ? (mouse.containsMouse ? Qt.lighter(owner.colorAccent, 1.12) : owner.colorAccent)
      : owner.withAlpha(owner.colorText, mouse.containsMouse ? 0.18 : 0.1)
    scale: mouse.pressed ? 0.97 : 1
    Behavior on color { ColorAnimation { duration: 120 } }
    TextMetrics { id: labelMetrics; font: labelText.font; text: button.label }
    Text {
      id: labelText
      anchors.fill: parent
      anchors.leftMargin: 12
      anchors.rightMargin: 12
      horizontalAlignment: Text.AlignHCenter
      verticalAlignment: Text.AlignVCenter
      text: button.label
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: button.main ? owner.colorOnAccent : owner.colorText
      font.family: owner.fontFamily
      font.pixelSize: 12
      font.weight: Font.DemiBold
    }
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      // Not armed yet: the click is taken all the same, so it does not go to the card.
      onClicked: if (owner.armed) button.clicked()
    }
  }

  Flow {
    id: buttonsRow
    width: parent.width
    spacing: 6
    readonly property real oneLine: {
      var w = 0
      for (var i = 0; i < children.length; i++)
        if (children[i].visible && children[i].naturalWidth) w += children[i].naturalWidth + (w > 0 ? spacing : 0)
      return w
    }
    Text {
      visible: actions.truncated && actions.expanded
      text: "Scroll to the end to answer"
      color: actions.withAlpha(actions.colorText, 0.6)
      font.family: actions.fontFamily
      font.pixelSize: 12
    }
    ActionButton {
      owner: actions
      visible: actions.truncated && !actions.expanded
      label: "Show all"
      onClicked: actions.expanded = true
    }
    Repeater {
      model: actions.truncated ? [] : actions.buttonList
      ActionButton {
        owner: actions
        required property var modelData
        required property int index
        label: modelData.text
        main: actions.request && index === 0
        onClicked: actions.answered(modelData.id, "")
      }
    }
    ActionButton {
      owner: actions
      visible: actions.reply && !actions.truncated && !actions.writing
      label: "Reply"
      onClicked: actions.writeRequested(true)
    }
  }

  Rectangle {
    visible: actions.writing && !actions.truncated
    width: parent.width
    height: 34
    radius: 12
    color: Qt.rgba(0, 0, 0, 0.3)
    border.width: 1
    border.color: actions.withAlpha(actions.colorAccent, 0.7)
    MouseArea { anchors.fill: parent; cursorShape: Qt.IBeamCursor; onClicked: input.forceActiveFocus() }
    Text {
      anchors.fill: input
      visible: input.text === "" && input.preeditText === ""
      verticalAlignment: Text.AlignVCenter
      text: actions.placeholder || "Write an answer"
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: actions.withAlpha(actions.colorText, 0.5)
      font: input.font
    }
    TextInput {
      id: input
      anchors.fill: parent
      anchors.leftMargin: 12
      anchors.rightMargin: 40
      clip: true
      verticalAlignment: TextInput.AlignVCenter
      color: actions.colorText
      selectionColor: actions.withAlpha(actions.colorAccent, 0.5)
      font.family: actions.fontFamily
      font.pixelSize: 13
      function send() {
        if (text.trim() === "" || !actions.writing || !actions.armed || actions.truncated) return
        actions.sent = true
        actions.answered("", text.trim())
        actions.sent = false
      }
      Keys.onReturnPressed: send()
      Keys.onEnterPressed: send()
      Keys.onEscapePressed: actions.writeRequested(false)
    }
    Rectangle {
      anchors.right: parent.right
      anchors.rightMargin: 4
      anchors.verticalCenter: parent.verticalCenter
      width: 28; height: 26; radius: 9
      opacity: input.text.trim() === "" ? 0.4 : 1
      color: actions.withAlpha(actions.colorText, sendMouse.containsMouse ? 0.18 : 0.1)
      Text {
        anchors.centerIn: parent
        text: "󰒊"
        color: actions.colorText
        font.family: "JetBrainsMono Nerd Font"
        font.pixelSize: 14
      }
      MouseArea {
        id: sendMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: input.send()
      }
    }
  }
  // An update can hide the field for a while (a longer text to read first).
  onTruncatedChanged: if (writing && !truncated) input.forceActiveFocus()
  // What was written stays when the field is closed, unless it was sent.
  property bool sent: false
  onWritingChanged: {
    if (writing) input.forceActiveFocus()
    else if (sent) input.text = ""
  }
}
