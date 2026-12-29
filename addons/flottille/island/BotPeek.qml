import QtQuick
import "BotText.js" as BotText

// What the mouse on a face shows: who it is, how it is, and the beginning of what it has to say.
// Nothing to click, nothing marked seen: that is its card (BotCard.qml).
Item {
  id: peek
  property var host
  property var service
  property var bot
  property bool shown: false
  // Where the face is, for the bar it may grow from (HoverCard.qml).
  property real hang: 0
  property real seedX: 0
  property real seedWidth: 40

  readonly property var ask: service.questions.length ? service.questions[0].questions[0] : null
  readonly property var request: service.requests.length ? service.requests[0] : null
  readonly property bool isNew: service.news.length > 0
  readonly property var said: isNew ? service.news[service.news.length - 1] : service.latest
  readonly property string now: service.problem !== "" ? service.problem
    : request ? (request.session ? request.session + " wants" : "Wants") + " to use " + request.tool + ": " + BotText.call(request).replace(/\s+/g, " ")
    : ask ? BotText.plain(ask.question)
    : bot && bot.expression === "asking" ? "It waits for something to see in Flottille"
    : said ? BotText.plain(said.text) : "Nothing said yet"
  readonly property bool quiet: service.problem === "" && !request && !ask && !isNew
  readonly property int more: isNew && !request && !ask ? service.news.length - 1 : 0
  // Kept while it goes: the service has already turned away.
  property string line: ""
  property bool dimmed: false
  property int others: 0
  function draw() { if (shown) { line = now; dimmed = quiet; others = more } }
  onNowChanged: draw()
  onQuietChanged: draw()
  onMoreChanged: draw()
  onShownChanged: draw()
  Component.onCompleted: draw()

  // The island's own card, as under its other bubbles.
  width: 320
  height: column.implicitHeight + 30
  Loader {
    id: frame
    anchors.fill: parent
    source: peek.host.hoverCard
    onLoaded: { item.host = peek.host; item.shown = Qt.binding(function() { return peek.shown })
      item.hang = Qt.binding(function() { return peek.hang })
      item.seedX = Qt.binding(function() { return peek.seedX })
      item.seedWidth = Qt.binding(function() { return peek.seedWidth })
    }
  }

  Column {
    id: column
    parent: frame.item ? frame.item.body : peek
    visible: !!frame.item
    x: 18; y: 15
    width: peek.width - 36
    spacing: 4
    Item {
      width: parent.width
      height: name.implicitHeight
      Text {
        id: name
        width: Math.min(implicitWidth, parent.width - 60)
        text: peek.bot ? peek.bot.name : ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: peek.host.colorText
        font.family: peek.host.uiFont
        font.pixelSize: 15
        font.weight: Font.DemiBold
      }
      Text {
        anchors.left: name.right
        anchors.leftMargin: 9
        anchors.right: parent.right
        anchors.baseline: name.baseline
        text: peek.bot ? [BotText.words(peek.bot.expression), peek.bot.machine].filter(function(t) { return t !== "" }).join(" · ") : ""
        textFormat: Text.PlainText
        elide: Text.ElideRight
        color: peek.bot && peek.bot.expression === "asking" ? peek.host.colorAccent : peek.host.colorMuted
        font.family: peek.host.uiFont
        font.pixelSize: 12
      }
    }
    Text {
      width: parent.width
      text: peek.line
      textFormat: Text.PlainText
      wrapMode: Text.Wrap
      maximumLineCount: 3
      elide: Text.ElideRight
      color: peek.dimmed ? peek.host.colorMuted : peek.host.colorText
      font.family: peek.host.uiFont
      font.pixelSize: 13
    }
    Text {
      visible: peek.others > 0
      text: peek.others + (peek.others > 1 ? " more messages" : " more message")
      color: peek.host.colorMuted
      font.family: peek.host.uiFont
      font.pixelSize: 12
    }
  }
}
