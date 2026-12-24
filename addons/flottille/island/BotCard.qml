import QtQuick
import "BotText.js" as BotText

// What a click on a face unfolds: its bot, its last messages, what it waits for (a question, a
// request) and a line to write to it.
Rectangle {
  id: card
  property var host
  property var service
  property var bot
  property bool opened: false
  property real maxHeight: 600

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
  color: host.cardColor
  border.width: 1
  border.color: host.withAlpha(host.colorText, 0.08)
  clip: true

  MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onWheel: function(wheel) { wheel.accepted = true } }
  Keys.onEscapePressed: service.close()

  // The keyboard goes to what is to be written: the answer when it asks, else the message.
  function takeFocus() {
    if (!opened) return
    // A question that comes while a message is being written does not take what is typed next.
    if (asks && message.text !== "") { card.forceActiveFocus(); return }
    if (asks && askItems.itemAt(0)) askItems.itemAt(0).focusInput()
    else message.focusInput()
  }
  Component.onCompleted: Qt.callLater(takeFocus)
  onAsksChanged: Qt.callLater(takeFocus)
  onUnsureChanged: if (!unsure) Qt.callLater(takeFocus)

  // ---------------------------------------------------------------- who
  Item {
    id: header
    width: parent.width
    height: 58
    BotFace {
      x: 12; y: 10
      width: 38; height: 38
      service: card.service
      host: card.host
      bot: card.bot
    }
    Column {
      anchors.left: parent.left
      anchors.leftMargin: 60
      anchors.right: actions.left
      anchors.rightMargin: 8
      anchors.verticalCenter: parent.verticalCenter
      Text {
        width: parent.width
        text: card.bot ? card.bot.name : ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: card.host.colorText
        font.family: card.host.uiFont
        font.pixelSize: 15
        font.weight: Font.DemiBold
      }
      Text {
        width: parent.width
        text: card.bot ? [BotText.words(card.bot.expression), card.bot.machine].filter(function(t) { return t !== "" }).join(" · ") : ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: card.bot && card.bot.expression === "asking" ? card.host.colorAccent : card.dim
        font.family: card.host.uiFont
        font.pixelSize: 12
      }
    }
    Row {
      id: actions
      anchors.right: parent.right
      anchors.rightMargin: 10
      anchors.verticalCenter: parent.verticalCenter
      CardButton { host: card.host; quiet: true; label: "Open"; onClicked: card.service.openWindow(card.bot) }
      CardButton { host: card.host; quiet: true; label: "✕"; onClicked: card.service.close() }
    }
  }

  // ---------------------------------------------------------------- what it said, what it wants
  Flickable {
    id: body
    y: header.height
    width: parent.width
    height: Math.min(contentHeight, card.bodyMax)
    contentWidth: width
    contentHeight: column.implicitHeight + 10
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    // Starts at what is new or waited for, until the user scrolls.
    property bool placed: false
    onMovementStarted: placed = true
    onContentHeightChanged: Qt.callLater(place)
    onHeightChanged: Qt.callLater(place)
    function place() {
      if (placed || !card.service.loaded) return
      var at = contentHeight
      if (card.pending) at = pendingColumn.y - 4
      else if (card.service.firstUnread > 0) for (var i = 0; i < messageItems.count; i++) {
        var it = messageItems.itemAt(i)
        if (it && it.modelData.seq >= card.service.firstUnread) { at = it.y - 4; break }
      }
      contentY = Math.max(0, Math.min(at, contentHeight - height))
    }
    WheelHandler {
      acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
      target: null
      onWheel: function(event) {
        var dy = event.pixelDelta.y !== 0 ? -event.pixelDelta.y : -event.angleDelta.y / 120 * 50
        body.placed = true
        body.contentY = Math.max(0, Math.min(Math.max(0, body.contentHeight - body.height), body.contentY + dy))
      }
    }

    Column {
      id: column
      x: 12
      width: body.width - 24
      spacing: 8
      Text {
        visible: !card.service.loaded || (card.service.messages.length === 0 && !card.pending && card.service.problem === "")
        text: card.service.loaded ? "Nothing said yet" : "Reading…"
        color: card.dim
        font.family: card.host.uiFont
        font.pixelSize: 13
        leftPadding: 4
      }
      Repeater {
        id: messageItems
        // The question that waits is drawn below, with its choices.
        model: card.service.messages.filter(function(m) {
          return !card.service.questions.some(function(q) { return q.seq === m.seq })
        })
        delegate: Rectangle {
          id: bubble
          required property var modelData
          readonly property bool mine: modelData.from === "user"
          readonly property bool other: !mine && modelData.from !== "agent"
          readonly property real widest: column.width * (mine ? 0.86 : 1)
          x: mine ? column.width - width : 0
          width: Math.min(widest, Math.max(words.implicitWidth, who.visible ? who.implicitWidth : 0) + 24)
          height: lines.implicitHeight + 16
          radius: 14
          color: mine ? card.host.withAlpha(card.host.colorAccent, 0.22) : card.host.withAlpha(card.host.colorText, 0.08)
          Column {
            id: lines
            x: 12; y: 8
            Text { id: who; visible: bubble.other; text: String(bubble.modelData.from); textFormat: Text.PlainText; color: card.dim; font.family: card.host.uiFont; font.pixelSize: 11 }
            BotWords {
              id: words
              host: card.host
              width: bubble.widest - 24
              markdown: bubble.modelData.text
              onLinkOpened: card.service.close()
            }
          }
        }
      }
      Column {
        id: pendingColumn
        width: parent.width
        spacing: 14
        topPadding: 4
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
    x: 12
    width: parent.width - 24
    spacing: 6
    bottomPadding: 12
    topPadding: 2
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
      placeholder: card.unsure ? "Reading what it asks…" : card.bot ? "Write to " + card.bot.name + "…" : ""
      onSubmitted: function(text) { card.service.send(text, draft) }
      onEscaped: card.service.close()
    }
  }
}
