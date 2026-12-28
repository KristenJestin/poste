import QtQuick

// Plays a list of pictures cut out of one sheet, then says it is over. What to play, and what
// comes after, is chosen by the user of this item. Between two pictures nothing is drawn: a pause
// is a picture that stays.
Item {
  id: player
  // { source, width, height, columns } of the sheet, `width` and `height` those of a picture in it.
  property var sheet: null
  // [{ image, ms }], in order.
  property var list: []
  // The times of the list are multiplied by it.
  property real tempo: 1
  property bool running: true
  readonly property bool ready: !!sheet && list.length > 0 && image.status === Image.Ready
  signal finished()

  property int at: 0
  readonly property var step: list[at] || null
  property bool over: false
  function play() { at = 0; over = false }
  onListChanged: play()

  clip: true
  Image {
    id: image
    readonly property int columns: player.sheet ? player.sheet.columns : 1
    readonly property int picture: player.step ? player.step.image : 0
    source: player.sheet ? player.sheet.source : ""
    visible: player.ready
    asynchronous: true
    smooth: true
    mipmap: true
    width: player.width * columns
    height: player.sheet ? player.height * Math.round(implicitHeight / player.sheet.height) : 0
    x: -(picture % columns) * player.width
    y: -Math.floor(picture / columns) * player.height
  }
  Timer {
    interval: player.step ? Math.max(1, player.step.ms * player.tempo) : 1000
    running: player.running && player.ready && player.visible && !player.over
    repeat: true
    onTriggered: {
      if (player.at + 1 < player.list.length) player.at++
      else { player.over = true; player.finished() }
    }
  }
}
