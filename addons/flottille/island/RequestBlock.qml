import QtQuick
import "BotText.js" as BotText

// One request held for the user: what would run, why it was held, Allow and Deny. Allow only when
// the whole request is there to be read; a longer one is answered in Flottille.
Column {
  id: block
  required property var host
  required property var service
  required property var request
  signal windowRequested()
  readonly property string what: BotText.call(request)
  readonly property var why: (request.reasons || []).concat(request.judgement && request.judgement.reason ? [request.judgement.reason] : [])
    .concat((request.forwards || []).map(function(f) { return f.why }))
  // `words` names what was read, which Allow gives back; Flottille cuts a text of a call at 500.
  readonly property bool whole: !!request.words && !request.cut && !/‹\+\d+ (chars|more)›/.test(what + why.join("\n"))
    && what.length + why.join("\n").length < 1200
  spacing: 8

  Text {
    leftPadding: 4
    width: parent.width
    text: (block.request.session ? block.request.session + " wants" : "Wants") + " to use " + block.request.tool
    textFormat: Text.PlainText
    wrapMode: Text.Wrap
    color: block.host.colorText
    font.family: block.host.uiFont
    font.pixelSize: 13
    font.weight: Font.DemiBold
  }
  Rectangle {
    width: parent.width
    // Not whole: its beginning is enough, it is read in Flottille.
    height: Math.min(code.implicitHeight + 16, block.whole ? Infinity : 134)
    clip: true
    radius: 10
    color: Qt.rgba(0, 0, 0, 0.35)
    Text {
      id: code
      x: 10; y: 8
      width: parent.width - 20
      text: block.what
      textFormat: Text.PlainText
      wrapMode: Text.WrapAnywhere
      color: block.host.colorText
      font.family: block.host.fontFamily
      font.pixelSize: 12
    }
  }
  Text {
    visible: text !== ""
    leftPadding: 4
    width: parent.width
    text: block.why.join("\n")
    textFormat: Text.PlainText
    wrapMode: Text.Wrap
    color: block.host.withAlpha(block.host.colorText, 0.65)
    font.family: block.host.uiFont
    font.pixelSize: 12
  }
  Row {
    spacing: 6
    CardButton { visible: block.whole; host: block.host; main: true; label: "Allow"; enabled: !block.service.sending; onClicked: block.service.allow(block.request) }
    CardButton { visible: !block.whole; host: block.host; main: true; label: "Read it in Flottille"; onClicked: block.windowRequested() }
    CardButton { host: block.host; label: "Deny"; enabled: !block.service.sending; onClicked: block.service.deny(block.request) }
  }
}
