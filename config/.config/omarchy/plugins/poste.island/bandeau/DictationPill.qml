import QtQuick
import "../components"

// The dictation pill, alone at the bottom of the active screen, the same for all the sources
// (SUPER+A Vocaline or voxtype, or any source of the island's 'dictation' slot). All the dictation
// is in it: the red microphone, then the red voice wave (the most recent level on the right)
// while listening, or three pulsing dots during the transcription, then the dictated text when the
// source gives some (Vocaline): the frozen sentences in normal color, the sentence in progress in
// grey, on one line; too long, it is the end that stays visible. The banner's glass, rounded into
// a pill. It comes in growing from the bottom and leaves by narrowing; it widens smoothly as the
// text grows, and keeps its last state during the exit fade.
Item {
  id: pill
  required property var bandeau
  property bool active: false
  property real maxTextWidth: 640

  // What is shown, kept as is during the exit fade (the source empties it as it stops).
  property bool transcribing: false
  property string finals: ""
  property string partial: ""
  function keep() {
    transcribing = bandeau.dictTranscribing && !bandeau.dictListening
    finals = bandeau.dictFinals
    partial = bandeau.dictPartial
  }
  onActiveChanged: if (active && bandeau) keep()
  Component.onCompleted: if (active) keep()
  // Read again one loop turn later, once all the island's values are set: when the dictation
  // stops, the text empties at the same time as it hides.
  property bool keepQueued: false
  function queueKeep() {
    if (keepQueued) return
    keepQueued = true
    Qt.callLater(function() {
      pill.keepQueued = false
      if (pill.active) pill.keep()
    })
  }
  Connections {
    target: pill.bandeau
    function onDictListeningChanged() { pill.queueKeep() }
    function onDictTranscribingChanged() { pill.queueKeep() }
    function onDictFinalsChanged() { pill.queueKeep() }
    function onDictPartialChanged() { pill.queueKeep() }
  }

  readonly property color red: bandeau.colorUrgent
  readonly property int bars: 7
  readonly property real barWidth: 2
  readonly property real waveMin: 4
  readonly property real waveMax: 16
  readonly property bool hasText: finals !== "" || partial !== ""

  height: 40
  width: row.width + 14 + 18
  Behavior on width { enabled: pill.live; NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

  readonly property bool live: opacity > 0.01
  visible: live
  opacity: active ? 1 : 0
  scale: active ? 1 : 0.7
  transformOrigin: Item.Bottom
  Behavior on opacity { NumberAnimation { duration: pill.active ? 180 : 160; easing.type: pill.active ? Easing.OutCubic : Easing.InCubic } }
  Behavior on scale { NumberAnimation { duration: pill.active ? 360 : 180; easing.type: pill.active ? Easing.OutBack : Easing.InCubic; easing.overshoot: 1.3 } }

  BandeauSurface {
    anchors.fill: parent
    bandeau: pill.bandeau
  }

  Row {
    id: row
    x: 14
    anchors.verticalCenter: parent.verticalCenter
    spacing: 12

    Glyph {
      anchors.verticalCenter: parent.verticalCenter
      glyph: "󰍬"
      color: pill.red
      fontFamily: pill.bandeau.fontFamily
      pixelSize: 16
    }

    // The wave: one bar per recent level (the banner keeps a longer history), the most recent on
    // the right.
    Row {
      anchors.verticalCenter: parent.verticalCenter
      visible: !pill.transcribing
      height: pill.waveMax
      spacing: 2
      Repeater {
        model: pill.bars
        delegate: Rectangle {
          required property int index
          readonly property int back: pill.bars - 1 - index
          readonly property var levels: pill.bandeau.dictLevels
          readonly property real level: back < levels.length ? levels[levels.length - 1 - back] : 0
          anchors.verticalCenter: parent.verticalCenter
          width: pill.barWidth
          height: pill.waveMin + (pill.waveMax - pill.waveMin) * level
          radius: pill.barWidth / 2
          color: pill.red
          Behavior on height { NumberAnimation { duration: 90; easing.type: Easing.OutQuad } }
        }
      }
    }

    // The transcription: three dots in a wave.
    Row {
      anchors.verticalCenter: parent.verticalCenter
      visible: pill.transcribing
      spacing: 4
      Repeater {
        model: 3
        delegate: Rectangle {
          id: dot
          required property int index
          width: 5; height: 5; radius: 2.5
          color: pill.bandeau.colorText
          opacity: 0.35
          SequentialAnimation on opacity {
            running: pill.transcribing && pill.live
            loops: Animation.Infinite
            PauseAnimation { duration: dot.index * 160 }
            NumberAnimation { to: 1; duration: 280; easing.type: Easing.OutQuad }
            NumberAnimation { to: 0.35; duration: 280; easing.type: Easing.InQuad }
            PauseAnimation { duration: (2 - dot.index) * 160 }
          }
        }
      }
    }

    // The dictated text, on one line: its end stays visible, what overflows on the left is
    // clipped.
    Item {
      anchors.verticalCenter: parent.verticalCenter
      visible: pill.hasText
      width: pill.hasText ? Math.min(pill.maxTextWidth, words.implicitWidth) : 0
      height: words.implicitHeight
      clip: true
      Row {
        id: words
        anchors.right: parent.right
        spacing: pill.finals !== "" && pill.partial !== "" ? 4 : 0
        Text {
          visible: text !== ""
          text: pill.finals
          textFormat: Text.PlainText
          color: pill.bandeau.colorText
          font.family: pill.bandeau.fontFamily
          font.pixelSize: 14
        }
        Text {
          visible: text !== ""
          text: pill.partial
          textFormat: Text.PlainText
          color: pill.bandeau.colorMuted
          font.family: pill.bandeau.fontFamily
          font.pixelSize: 14
        }
      }
    }
  }
}
