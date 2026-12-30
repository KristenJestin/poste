import QtQuick

// One row of the settings (SettingsView.qml says what `row` holds): its title on the left, what
// changes it on the right; a list goes below its title.
Item {
  id: line
  required property var host
  property var row: ({})
  property bool busy: false
  property bool isSelected: false
  signal changed(var value)
  signal alsoSet(var value)
  signal moved(int step)
  signal released()   // the field gives the keyboard back
  function focusField() { if (body.item && body.item.focusField) body.item.focusField() }

  // Nothing moves while the row is built, only on a change after.
  property bool ready: false
  Component.onCompleted: Qt.callLater(function() { line.ready = true })

  readonly property string type: String(row.type || "")
  readonly property bool under: type === "list"
  readonly property bool note: type === "note"

  height: under ? 34 + body.height + 6 : note ? label.implicitHeight + 14 : Math.max(50, label.implicitHeight + 16)
  opacity: row.disabled ? 0.45 : 1

  Rectangle {
    anchors.fill: parent
    radius: 12
    color: line.host.withAlpha(line.host.colorText, line.isSelected ? 0.07 : 0)
  }
  Column {
    id: label
    anchors.left: parent.left
    anchors.leftMargin: 10
    anchors.right: line.under || line.note ? parent.right : arrows.visible ? arrows.left : body.left
    anchors.rightMargin: 14
    y: line.under ? 8 : (parent.height - height) / 2
    spacing: 1
    Text {
      width: parent.width
      elide: Text.ElideRight
      text: String(line.row.title || "")
      color: line.note || line.under ? line.host.colorMuted : line.host.colorText
      font.family: line.host.uiFont
      font.pixelSize: line.note || line.under ? 11 : 13
    }
    Text {
      visible: text !== ""
      width: parent.width
      wrapMode: Text.Wrap
      maximumLineCount: 2
      elide: Text.ElideRight
      text: String(line.row.subtitle || "")
      color: line.host.colorMuted
      font.family: line.host.uiFont
      font.pixelSize: 11
    }
  }
  Loader {
    id: body
    anchors.right: parent.right
    anchors.rightMargin: line.under ? 0 : 8
    y: line.under ? 30 : (parent.height - height) / 2
    width: line.under ? parent.width : line.type === "level" ? 210 : (line.implicitBody)
    enabled: !line.row.disabled && !line.busy
    sourceComponent: line.type === "switch" ? switchBody : line.type === "named" ? namedBody : line.type === "choice" ? choiceBody
      : line.type === "seconds" ? secondsBody : line.type === "level" ? levelBody : line.type === "list" ? listBody : null
  }
  Row {
    id: arrows
    visible: !!line.row.move
    anchors.right: body.left
    anchors.rightMargin: 8
    anchors.verticalCenter: parent.verticalCenter
    Repeater {
      model: [{ sign: "󰅃", step: -1, on: "up" }, { sign: "󰅀", step: 1, on: "down" }]
      delegate: Round {
        required property var modelData
        width: 24
        glyph: true
        sign: modelData.sign
        enabled: !!line.row.move && line.row.move[modelData.on] === true
        opacity: enabled ? 0.8 : 0.2
        onClicked: line.moved(modelData.step)
      }
    }
  }
  readonly property real implicitBody: body.item ? body.item.implicitWidth : 0

  Component {
    id: switchBody
    Rectangle {
      id: toggle
      readonly property bool on: line.row.value === true
      implicitWidth: 38
      implicitHeight: 22
      radius: 11
      color: on ? line.host.colorAccent : line.host.withAlpha(line.host.colorText, 0.16)
      Behavior on color { enabled: line.ready; ColorAnimation { duration: 180 } }
      // Being applied: it breathes.
      SequentialAnimation on opacity {
        running: line.busy
        loops: Animation.Infinite
        onStopped: toggle.opacity = 1
        NumberAnimation { to: 0.45; duration: 600; easing.type: Easing.InOutQuad }
        NumberAnimation { to: 1; duration: 600; easing.type: Easing.InOutQuad }
      }
      Rectangle {
        width: 18; height: 18; radius: 9
        y: 2
        x: parent.on ? parent.width - width - 2 : 2
        Behavior on x { enabled: line.ready; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        color: "#ffffff"
      }
      MouseArea { anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor; onClicked: line.changed(!parent.on) }
    }
  }

  Component {
    id: namedBody
    Row {
      spacing: 12
      function focusField() { nameField.forceActiveFocus(); nameField.selectAll() }
      Rectangle {
        width: 170; height: 28; radius: 11
        color: line.host.withAlpha(line.host.colorText, nameField.activeFocus ? 0.11 : 0.07)
        TextInput {
          id: nameField
          readonly property string kept: line.row.also ? String(line.row.also.value) : ""
          onKeptChanged: if (!activeFocus) text = kept
          Component.onCompleted: text = kept
          // Written when the field is left, by a key or by a click elsewhere.
          onActiveFocusChanged: if (!activeFocus && text.trim() !== kept) line.alsoSet(text.trim())
          anchors.fill: parent
          anchors.leftMargin: 10
          anchors.rightMargin: 10
          verticalAlignment: TextInput.AlignVCenter
          clip: true
          maximumLength: 40
          color: line.host.colorText
          selectionColor: line.host.withAlpha(line.host.colorAccent, 0.5)
          font.family: line.host.uiFont
          font.pixelSize: 13
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) { text = kept; line.released() }
            else if ([Qt.Key_Return, Qt.Key_Enter, Qt.Key_Tab].indexOf(event.key) !== -1) line.released()
            // The view's own keys stay out of the typing.
            else if ([Qt.Key_Up, Qt.Key_Down].indexOf(event.key) === -1 && (event.key !== Qt.Key_Backspace || text !== "")) return
            event.accepted = true
          }
        }
        Text {
          anchors.fill: nameField
          verticalAlignment: Text.AlignVCenter
          elide: Text.ElideRight
          visible: nameField.text === ""
          text: line.row.also ? String(line.row.also.placeholder || "") : ""
          color: line.host.colorMuted
          font.family: line.host.uiFont
          font.pixelSize: 13
        }
      }
      Loader { anchors.verticalCenter: parent.verticalCenter; sourceComponent: switchBody }
    }
  }

  component Segments: Rectangle {
    id: segments
    property var options: []
    property var value
    signal chosen(var value)
    implicitWidth: optionRow.width + 4
    implicitHeight: 28
    radius: 11
    color: line.host.withAlpha(line.host.colorText, 0.07)
    Row {
      id: optionRow
      x: 2; y: 2
      Repeater {
        model: segments.options
        delegate: Rectangle {
          required property var modelData
          readonly property bool on: modelData.value === segments.value
          width: optionText.implicitWidth + 20
          height: 24
          radius: 9
          color: line.host.withAlpha(line.host.colorText, on ? 0.15 : optionMouse.containsMouse ? 0.06 : 0)
          Text {
            id: optionText
            anchors.centerIn: parent
            text: String(modelData.label)
            color: parent.on ? line.host.colorText : line.host.withAlpha(line.host.colorText, 0.8)
            font.family: line.host.uiFont
            font.pixelSize: 12
          }
          MouseArea { id: optionMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: if (!parent.on) segments.chosen(modelData.value) }
        }
      }
    }
  }
  Component {
    id: choiceBody
    Row {
      spacing: 8
      Segments { options: line.row.options || []; value: line.row.value; onChosen: function(value) { line.changed(value) } }
      Segments {
        visible: !!line.row.also
        options: line.row.also ? line.row.also.options : []
        value: line.row.also ? line.row.also.value : undefined
        onChosen: function(value) { line.alsoSet(value) }
      }
    }
  }

  component Round: Rectangle {
    id: round
    property string sign: ""
    property bool glyph: false
    signal clicked()
    width: 28; height: 28; radius: 11
    color: line.host.withAlpha(line.host.colorText, roundMouse.containsMouse ? 0.1 : 0)
    Text {
      anchors.centerIn: parent
      visible: !round.glyph
      text: round.sign
      color: line.host.colorText
      font.family: line.host.uiFont
      font.pixelSize: 15
    }
    Glyph {
      anchors.centerIn: parent
      visible: round.glyph
      glyph: round.glyph ? round.sign : ""
      color: line.host.colorText
      fontFamily: line.host.fontFamily
      pixelSize: 15
    }
    MouseArea { id: roundMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: round.clicked() }
  }

  Component {
    id: secondsBody
    Rectangle {
      implicitWidth: 100
      implicitHeight: 28
      radius: 11
      color: line.host.withAlpha(line.host.colorText, 0.07)
      function step(by) { line.changed(Math.max(line.row.min || 1, Math.min(line.row.max || 60, Number(line.row.value) + by))) }
      Round { sign: "−"; onClicked: parent.step(-1) }
      Text {
        anchors.centerIn: parent
        text: line.row.value + " s"
        color: line.host.colorText
        font.family: line.host.uiFont
        font.pixelSize: 13
        font.features: { "tnum": 1 }
      }
      Round { sign: "+"; anchors.right: parent.right; onClicked: parent.step(1) }
    }
  }

  Component {
    id: levelBody
    LevelSlider {
      // Written once the hand stops, not at every pixel.
      property real shown: Number(line.row.value)
      host: line.host
      value: shown
      onMoved: function(v) { shown = v; settle.restart() }
      onMuteClicked: { shown = 0; settle.restart() }
      Timer { id: settle; interval: 300; onTriggered: line.changed(Math.round(parent.shown * 100) / 100) }
      Connections { target: line; function onRowChanged() { if (!settle.running) shown = Number(line.row.value) } }
    }
  }

  Component {
    id: listBody
    Column {
      id: texts
      readonly property var value: Array.isArray(line.row.value) ? line.row.value : []
      function focusField() { field.forceActiveFocus() }
      function add() {
        var t = field.text.trim()
        if (t === "") return
        if (value.indexOf(t) === -1) line.changed(value.concat([t]))
        field.text = ""
      }
      Repeater {
        model: texts.value
        delegate: Item {
          required property string modelData
          required property int index
          width: texts.width
          height: 38
          Text {
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.right: remove.left
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideMiddle
            text: modelData
            color: line.host.colorText
            font.family: line.host.uiFont
            font.pixelSize: 13
          }
          Round {
            id: remove
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            sign: "×"
            onClicked: line.changed(texts.value.filter(function(t, i) { return i !== index }))
          }
        }
      }
      Item { width: 1; height: 6 }
      Item {
        width: texts.width
        height: 32
        Rectangle {
          anchors.left: parent.left
          anchors.leftMargin: 8
          anchors.right: addButton.left
          anchors.rightMargin: 8
          height: 32
          radius: 12
          color: line.host.withAlpha(line.host.colorText, field.activeFocus ? 0.11 : 0.07)
          TextInput {
            id: field
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            color: line.host.colorText
            selectionColor: line.host.withAlpha(line.host.colorAccent, 0.5)
            font.family: line.host.uiFont
            font.pixelSize: 13
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) { text = ""; line.released() }
              else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) texts.add()
              // The view's own keys (arrows, Backspace) stay out of the typing.
              else if ([Qt.Key_Up, Qt.Key_Down, Qt.Key_Backspace].indexOf(event.key) === -1 || text !== "") return
              event.accepted = true
            }
          }
          Text {
            anchors.left: parent.left
            anchors.leftMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            visible: field.text === ""
            text: String(line.row.placeholder || "")
            color: line.host.colorMuted
            font.family: line.host.uiFont
            font.pixelSize: 13
          }
        }
        PillButton {
          id: addButton
          anchors.right: parent.right
          anchors.rightMargin: 8
          anchors.verticalCenter: parent.verticalCenter
          host: line.host
          label: "Add"
          onClicked: texts.add()
        }
      }
    }
  }
}
