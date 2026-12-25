import QtQuick
import "BotText.js" as BotText

// A bot's Markdown, which can be selected and copied; a web link opens in the browser.
TextEdit {
  id: words
  required property var host
  property string markdown: ""
  signal linkOpened()
  // Qt draws the links of a Markdown text in the blue of the application, unreadable here: the
  // text is turned into the HTML Qt makes of it, where their color is changed. Nothing of the bot
  // reaches it as HTML (BotText.markdown), so no tag of its own is ever read.
  function draw() {
    textFormat = TextEdit.MarkdownText
    text = BotText.markdown(markdown)
    textFormat = TextEdit.RichText
    var html = getFormattedText(0, length)
    // Read as HTML from here on: `<` is `&lt;` there, so the mark that kept it a text goes, and
    // what is copied is what the bot wrote.
    if (html.indexOf("<!DOCTYPE") !== 0) return
    // Lists close to the edge (Qt moves them 40 pixels in), a little air between the paragraphs.
    text = html.replace(/\u200b|&#8203;/g, "")
      .replace(/(<[uo]l style=")([^"]*)-qt-list-indent: 1;/g, "$1$2-qt-list-indent: 0;")
      .replace(/(<[uo]l style=")margin-top: ?0px; margin-bottom: ?0px;/g, "$1margin-top:0px; margin-bottom:5px;")
      .replace(/(<li [^>]*style="[^"]*?)margin-top:\d+px; margin-bottom:\d+px; margin-left:0px;/g, "$1margin-top:3px; margin-bottom:0px; margin-left:16px;")
      .replace(/(<p style="[^"]*?)margin-top:\d+px; margin-bottom:\d+px;/g, "$1margin-top:0px; margin-bottom:5px;")
      .replace(/(<a href="[^"]*"><span style="[^"]*color:)#[0-9a-f]{6}/gi, "$1" + String(host.colorAccent))
  }
  onMarkdownChanged: if (ready) draw()
  property bool ready: false
  Component.onCompleted: { ready = true; draw() }
  readOnly: true
  selectByMouse: true
  wrapMode: TextEdit.Wrap
  color: host.colorText
  selectionColor: host.withAlpha(host.colorAccent, 0.5)
  font.family: host.uiFont
  font.pixelSize: 13
  onLinkActivated: function(link) {
    if (!/^https?:\/\//i.test(link)) return
    Qt.openUrlExternally(link)
    linkOpened()
  }
  HoverHandler { cursorShape: words.hoveredLink !== "" ? Qt.PointingHandCursor : Qt.IBeamCursor }
}
