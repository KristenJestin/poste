import QtQuick

// The body of a notification: markup already made safe (NotificationMarkup.js), cut at
// `lines` lines. `expanded` shows all of it, in at most `maxHeight`, and scrolls beyond.
// `complete`: everything was there to be read, whole on the screen or scrolled down to its end.
Flickable {
  id: body
  property string text: ""
  property int lines: 3
  property bool expanded: false
  property real maxHeight: 420
  property color color
  property alias font: content.font

  property bool reachedEnd: false
  readonly property bool overflows: contentHeight > height + 1
  readonly property bool complete: expanded ? (!overflows || reachedEnd) : !content.truncated

  implicitHeight: Math.min(content.implicitHeight, maxHeight)
  height: implicitHeight
  contentWidth: width
  contentHeight: content.implicitHeight
  clip: overflows
  interactive: overflows
  boundsBehavior: Flickable.StopAtBounds
  onContentYChanged: if (overflows && contentY + height >= contentHeight - 2) reachedEnd = true
  onTextChanged: { reachedEnd = false; contentY = 0 }

  WheelScroll { enabled: body.overflows }
  Text {
    id: content
    width: body.width
    text: body.text
    textFormat: Text.StyledText
    wrapMode: Text.Wrap
    maximumLineCount: body.expanded ? 100000 : body.lines
    elide: Text.ElideRight
    color: body.color
  }
}
