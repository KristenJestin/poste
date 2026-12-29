import QtQuick
import QtQuick.Effects
import "BotText.js" as BotText

// What a click on a face unfolds, to see and answer at once: what the bot waits for (a question, a
// request), or its last message not seen, and a line to write to it. Not a chat: what came before,
// and a long message, are read in Flottille.
Rectangle {
  id: card
  property var host
  property var service
  property var bot
  property bool opened: false
  property real maxHeight: 600

  // What it said last: its last message not seen or, with nothing new, the last one, quieter.
  readonly property bool isNew: service.news.length > 0
  readonly property var fresh: isNew ? service.news[service.news.length - 1] : service.latest
  // What was shown whole is told seen, once laid out and a moment before the eyes.
  Timer {
    id: seen
    interval: 700
    onTriggered: {
      if (!card.opened) return
      var seqs = card.service.questions.map(function(q) { return q.seq })
      if (last.visible && !last.cut) seqs.push(card.fresh.seq)
      card.service.seen(seqs)
    }
  }
  Connections {
    target: card.service
    function onNewsChanged() { seen.restart() }
    function onUnseenChanged() { seen.restart() }
    function onQuestionsChanged() { seen.restart() }
  }

  readonly property bool asks: service.questions.length > 0
  // It waits for something the card cannot show (an entry of the vault).
  readonly property bool elsewhere: !!bot && bot.expression === "asking" && service.waitsRead && !asks && service.requests.length === 0
  readonly property bool pending: asks || service.requests.length > 0 || elsewhere
  // Its question is not read yet: a message would close it unanswered.
  readonly property bool unsure: !!bot && bot.expression === "asking" && !service.waitsRead
  readonly property color dim: host.withAlpha(host.colorText, 0.62)
  readonly property real bodyMax: Math.max(120, maxHeight - header.height - footer.height)
  height: header.height + body.height + footer.height
  Behavior on height { enabled: card.service.loaded; NumberAnimation { duration: 220; easing.type: Easing.OutQuint } }
  radius: 22
  color: host.bar ? "transparent" : host.cardColor   // on a bar, the black it grows from is behind (Bots.qml)
  border.width: host.bar ? 0 : 1
  border.color: host.withAlpha(host.colorText, 0.08)
  clip: true

  MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onWheel: function(wheel) { wheel.accepted = true } }
  Keys.onEscapePressed: service.close()

  // The keyboard goes to what is to be written: the answer when it asks, else the message.
  function takeFocus() {
    if (!opened) return
    // A question that comes while a message is being written does not take what is typed next.
    if (asks && message.text !== "") { typing = true; card.forceActiveFocus(); return }
    // Its choices are picked by their number: the keyboard stays on the card until something else is typed.
    if (asks && askItems.itemAt(0)) { if (askItems.itemAt(0).keyed) card.forceActiveFocus(); else askItems.itemAt(0).focusInput() }
    else message.focusInput()
  }
  property bool typing: false
  Keys.onPressed: function(event) { if (asks && !typing && askItems.itemAt(0)) askItems.itemAt(0).key(event) }
  // What it shows may have been read before it opened (Flottille.qml, `look`).
  Component.onCompleted: { Qt.callLater(takeFocus); seen.restart() }
  onAsksChanged: { if (!asks) typing = false; Qt.callLater(takeFocus) }
  onUnsureChanged: if (!unsure) Qt.callLater(takeFocus)

  // ---------------------------------------------------------------- who
  Item {
    id: header
    width: parent.width
    height: 52
    BotFace {
      x: 11; y: 8
      width: 36; height: 36
      service: card.service
      host: card.host
      bot: card.bot
    }
    Text {
      id: name
      x: 57
      width: Math.min(implicitWidth, open.x - x - 8)
      anchors.verticalCenter: parent.verticalCenter
      text: card.bot ? card.bot.name : ""
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: card.host.colorText
      font.family: card.host.uiFont
      font.pixelSize: 14
      font.weight: Font.DemiBold
    }
    Text {
      anchors.left: name.right
      anchors.leftMargin: 9
      anchors.right: open.left
      anchors.rightMargin: 6
      anchors.baseline: name.baseline
      text: card.bot ? [BotText.words(card.bot.expression), card.bot.machine].filter(function(t) { return t !== "" }).join(" · ") : ""
      textFormat: Text.PlainText
      elide: Text.ElideRight
      color: card.bot && card.bot.expression === "asking" ? card.host.colorAccent : card.dim
      font.family: card.host.uiFont
      font.pixelSize: 12
    }
    // Its page in Flottille.
    Rectangle {
      id: open
      anchors.right: parent.right
      anchors.rightMargin: 9
      anchors.verticalCenter: parent.verticalCenter
      width: 30; height: 30; radius: 11
      color: card.host.withAlpha(card.host.colorText, openMouse.containsMouse ? 0.12 : 0)
      Text { anchors.centerIn: parent; text: "󰏌"; color: openMouse.containsMouse ? card.host.colorText : card.dim; font.family: card.host.fontFamily; font.pixelSize: 15 }
      MouseArea { id: openMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.service.openWindow(card.bot) }
    }
  }

  // ---------------------------------------------------------------- what it said, what it wants
  Flickable {
    id: body
    y: header.height
    width: parent.width
    height: Math.min(contentHeight, card.bodyMax)
    contentWidth: width
    contentHeight: column.implicitHeight > 0 ? column.implicitHeight + 10 : 0
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    WheelHandler {
      acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
      target: null
      onWheel: function(event) {
        var dy = event.pixelDelta.y !== 0 ? -event.pixelDelta.y : -event.angleDelta.y / 120 * 50
        body.contentY = Math.max(0, Math.min(Math.max(0, body.contentHeight - body.height), body.contentY + dy))
      }
    }

    Column {
      id: column
      x: 9
      width: body.width - 18
      spacing: 8
      // Its last message: whole when it is short, else its beginning.
      Item {
        id: last
        visible: !card.pending && card.fresh !== null
        width: parent.width
        readonly property bool cut: words.implicitHeight > 170
        height: cut ? 118 : words.implicitHeight
        clip: true
        BotWords {
          id: words
          x: 4
          width: parent.width - 8
          host: card.host
          markdown: card.fresh ? card.fresh.text : ""
          opacity: card.isNew ? 1 : 0.72
          onLinkOpened: card.service.close()
        }
        // The text fades where it is cut.
        layer.enabled: cut
        layer.effect: MultiEffect { maskEnabled: true; maskSource: fade; maskThresholdMin: 0.5; maskSpreadAtMin: 1 }
        onVisibleChanged: seen.restart()
      }
      Item {
        id: fade
        visible: false
        width: last.width
        height: last.height
        layer.enabled: true
        Rectangle {
          anchors.fill: parent
          gradient: Gradient {
            GradientStop { position: 0.55; color: "#ffffffff" }
            GradientStop { position: 1; color: "#00ffffff" }
          }
        }
      }
      Text {
        id: rest
        visible: text !== ""
        x: 4
        readonly property int more: card.service.news.length - (last.visible && card.isNew ? 1 : 0)
        readonly property string count: more === 0 ? "" : more + (last.visible ? " more" : " new") + (more > 1 ? " messages" : " message")
        text: last.visible && last.cut ? "Read it in Flottille" + (more > 0 ? ", with " + count : "") : count === "" ? "" : count + " in Flottille"
        textFormat: Text.PlainText
        color: restMouse.containsMouse ? card.host.colorText : card.dim
        font.family: card.host.uiFont
        font.pixelSize: 12
        font.weight: Font.Medium
        MouseArea { id: restMouse; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: card.service.openWindow(card.bot) }
      }
      Column {
        id: pendingColumn
        width: parent.width
        spacing: 14
        visible: card.pending
        Repeater {
          model: card.service.requests
          delegate: RequestBlock {
            required property var modelData
            width: pendingColumn.width
            host: card.host
            service: card.service
            request: modelData
            onWindowRequested: card.service.openWindow(card.bot)
          }
        }
        Repeater {
          id: askItems
          model: card.service.questions
          delegate: AskBlock {
            required property var modelData
            width: pendingColumn.width
            host: card.host
            service: card.service
            ask: modelData
            botKey: card.bot ? card.bot.key : ""
            onEscaped: card.service.close()
          }
          onItemAdded: Qt.callLater(card.takeFocus)
        }
        CardButton {
          visible: card.elsewhere
          host: card.host
          main: true
          label: "See what it waits for in Flottille"
          onClicked: card.service.openWindow(card.bot)
        }
      }
    }
  }

  // ---------------------------------------------------------------- to write to it
  // Not while it asks: a message would close its question unanswered.
  Column {
    id: footer
    anchors.bottom: parent.bottom
    x: 9
    width: parent.width - 18
    spacing: 6
    bottomPadding: card.asks && card.service.problem === "" ? 0 : 9
    Text {
      visible: card.service.problem !== ""
      width: parent.width
      text: card.service.problem
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      maximumLineCount: 4
      elide: Text.ElideRight
      color: "#ff6b61"
      font.family: card.host.uiFont
      font.pixelSize: 12
    }
    AnswerField {
      id: message
      visible: !card.asks
      locked: card.unsure
      width: parent.width
      host: card.host
      service: card.service
      draft: card.bot ? card.bot.key : ""
      placeholder: card.unsure ? "Reading what it asks…" : card.bot ? (card.fresh ? "Reply…" : "Write to " + card.bot.name + "…") : ""
      onSubmitted: function(text) { card.service.send(text, draft) }
      onEscaped: card.service.close()
    }
  }
}
