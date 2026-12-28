import QtQuick
import QtQuick.Effects
import "Scenes.js" as Scenes

// A bot's face, as Flottille draws it, alive with the scenes it gives: the face alone,
// nothing added beside or behind it but what sets it off from any wallpaper, a thin dark edge along
// its shape and a light shadow. The last one stays until the next is drawn. A look that is not a face (an icon, a picture): the
// first letter of its name on its color.
Item {
  id: face
  required property var service
  required property var host
  property var bot: null
  // A dot at its top right, in the colors of Flottille's window: it waits for the user, or it said
  // something not seen, even if it went back to work since.
  property bool dotted: false
  readonly property bool waits: !!bot && bot.expression === "asking"
  readonly property bool dot: dotted && !!bot && service.calls(bot)
  readonly property string expression: bot ? service.shownExpression(bot) : ""
  readonly property bool drawn: !!bot && !!bot.appearance && bot.appearance.kind === "face"
  readonly property string now: drawn ? service.face(bot, expression) : ""
  property string shown: ""
  onNowChanged: if (now !== "") shown = now
  // Its moves, null until they are drawn (or an older Flottille).
  readonly property var sheet: drawn ? service.sheet(bot, expression) : null
  property bool moving: true
  // The first scene as the expression comes, then others by chance after a rest: each face draws its
  // own, two of them never move together. A reaction plays its first scene alone.
  property int scene: 0
  property var playing: null
  onSheetChanged: if (sheet !== playing) begin(0)
  function begin(index) {
    still.stop()
    playing = sheet
    scene = index
    player.tempo = sheet ? Scenes.between(sheet.tempo, Math.random()) : 1
    player.list = sheet ? sheet.scenes[index].play : []
    player.play()
  }
  Timer {
    id: still
    onTriggered: {
      var next = face.sheet ? Scenes.next(face.sheet.scenes, face.scene, Math.random()) : -1
      if (next !== -1) face.begin(next)
    }
  }
  function rested() {
    if (!sheet || !sheet.loops || (service.reacts(bot) && sheet.scenes.length > 1)) return
    still.interval = Scenes.between(sheet.pause, Math.random())
    still.restart()
  }
  // Not drawn yet, or forgotten by a new start of Flottille.
  onExpressionChanged: ask()
  onBotChanged: ask()
  Connections { target: face.service; function onFacesChanged() { face.ask() } }
  Component.onCompleted: { begin(0); ask(); if (now !== "") shown = now }
  function ask() {
    if (!bot || !drawn) return
    service.askFace(bot, expression)
    service.askSheet(bot, expression, null)
    // Those that call are there before they are needed: they come with the sound.
    var calling = ["unread", "asking"]
    for (var i = 0; i < calling.length; i++) {
      service.askFace(bot, calling[i])
      service.askSheet(bot, calling[i], null)
    }
  }

  // The edge: the drawing all in black, a little to every side, under itself.
  readonly property real edge: 0.9
  Item {
    id: outline
    readonly property real room: 4
    anchors.fill: parent
    anchors.margins: -room
    opacity: 0.5
    layer.enabled: true
    layer.smooth: true
    layer.textureSize: Qt.size(Math.ceil(width * 3), Math.ceil(height * 3))
    layer.effect: MultiEffect {
      colorization: 1
      colorizationColor: "#000000"
      shadowEnabled: true
      shadowColor: "#000000"
      shadowOpacity: 0.5
      shadowBlur: 1
      blurMax: 10
      shadowVerticalOffset: 1
    }
    Repeater {
      model: 12
      delegate: ShaderEffect {
        required property int index
        property variant source: drawing
        x: outline.room + face.edge * Math.cos(index * Math.PI / 6)
        y: outline.room + face.edge * Math.sin(index * Math.PI / 6)
        width: face.width
        height: face.height
      }
    }
  }
  Item {
    id: drawing
    anchors.fill: parent
    layer.enabled: true
    layer.smooth: true
    layer.textureSize: Qt.size(Math.ceil(width * 3), Math.ceil(height * 3))

    Image {
      anchors.fill: parent
      visible: face.drawn && !player.ready
      source: face.shown
      sourceSize: Qt.size(96, 96)
      fillMode: Image.PreserveAspectFit
      smooth: true
      mipmap: true
      retainWhileLoading: true
    }
    // Every sheet starts and ends at rest, as the still face: one takes the place of the other unseen.
    FacePlayer {
      id: player
      anchors.fill: parent
      sheet: face.sheet
      running: face.moving
      onFinished: face.rested()
    }
    Rectangle {
      anchors.fill: parent
      anchors.margins: parent.width * 0.1
      visible: !face.drawn && !!face.bot
      radius: width / 2
      color: face.bot && face.bot.appearance && face.bot.appearance.colour ? face.bot.appearance.colour : face.host.pillColor
      opacity: face.expression === "offline" ? 0.4 : 1
      Text {
        anchors.centerIn: parent
        text: face.bot ? face.bot.name.charAt(0).toUpperCase() : ""
        color: "#ffffff"
        font.family: face.host.uiFont
        font.pixelSize: parent.height * 0.5
        font.weight: Font.DemiBold
      }
    }
  }
  // The wave that goes out of the dot, again and again for as long as it is there, after a rest that
  // is never quite the same. It is scaled, not resized: its center stays where it is between two
  // pixels, a size that grows would have it jump from side to side.
  Rectangle {
    id: wave
    property real t: 1
    x: dotEdge.x + dotEdge.width / 2 - width / 2
    y: dotEdge.y + dotEdge.height / 2 - height / 2
    width: 30
    height: 30
    radius: 15
    antialiasing: true
    color: light.color
    scale: 0.45 + 0.55 * t
    opacity: 0.7 * (1 - t)
    visible: t < 1 && face.dot
    readonly property bool runs: face.dot && face.moving
    onRunsChanged: if (runs) rest.restart(); else { rest.stop(); out.stop(); t = 1 }
    Component.onCompleted: if (runs) rest.restart()
    NumberAnimation { id: out; target: wave; property: "t"; from: 0; to: 1; duration: 1300; easing.type: Easing.OutCubic; onFinished: if (wave.runs) rest.restart() }
    Timer { id: rest; interval: 300; onTriggered: { interval = 1000 + Math.random() * 4000; out.start() } }
  }
  Rectangle {
    id: dotEdge
    readonly property real side: 10
    x: parent.width * 0.86 - width / 2
    y: parent.height * 0.17 - height / 2
    width: side + 4
    height: side + 4
    radius: width / 2
    color: "#c0000000"
    scale: face.dot ? 1 : 0
    visible: scale > 0.01
    Behavior on scale { NumberAnimation { duration: 260 * face.host.motionScale; easing.type: face.dot ? Easing.OutBack : Easing.InCubic } }
    Rectangle {
      id: light
      // Its last color while it leaves.
      property color last: "#ececec"
      function take() { if (face.dot) last = face.waits ? "#f5a524" : "#ececec" }
      Connections {
        target: face
        function onWaitsChanged() { light.take() }
        function onDotChanged() { light.take() }
      }
      Component.onCompleted: take()
      anchors.centerIn: parent
      anchors.alignWhenCentered: false
      width: parent.side
      height: width
      radius: width / 2
      color: last
      Behavior on color { ColorAnimation { duration: 180 } }
    }
  }
}
