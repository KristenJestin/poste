import QtQuick

// The bots beside the clock, on a screen: their faces alone, each when the settings say so
// (`present` in Flottille.qml) or while its card is open. A face changes when its bot has something
// to say, grows a little, and never opens by itself: the mouse on it shows what it has to say
// (BotPeek.qml), a click unfolds its card (BotCard.qml).
Item {
  id: bots
  property var host
  property var service
  property var area

  readonly property string shownKey: service.openScreen === area.screenName ? service.openKey : ""
  readonly property string openKey: service.peek ? "" : shownKey
  readonly property string peekKey: service.peek ? shownKey : ""
  readonly property bool opened: openKey !== ""
  function close() { service.close() }

  readonly property real cardWidth: 340
  width: row.width
  height: {
    var h = area.rowHeight
    for (var i = 0; i < row.children.length; i++) h = Math.max(h, row.children[i].cardBottom || 0)
    return h
  }

  // Between the faces, while a card is open: a click there is a click elsewhere.
  MouseArea { anchors.fill: parent; enabled: bots.opened; onClicked: bots.close() }

  Row {
    id: row
    spacing: 6
    Repeater {
      model: bots.service.keys
      delegate: Item {
        id: slot
        required property string modelData
        readonly property var bot: bots.service.find(modelData)
        readonly property bool open: bots.openKey === modelData
        readonly property string expression: bot ? bot.expression : ""
        readonly property bool calls: expression === "asking"
        readonly property bool present: open || bots.service.present(bot)
        readonly property real size: calls ? 46 : expression === "unread" ? 44 : 42
        readonly property real cardBottom: card.visible ? card.y + card.height : 0

        height: bots.area.rowHeight
        // Out of the row once closed up: a bot that does not show leaves no gap.
        width: open ? bots.cardWidth : present ? size : 0
        visible: present || width > 0.5
        z: open || peek.on ? 1 : 0
        Behavior on width { NumberAnimation { duration: 300 * bots.host.motionScale; easing.type: Easing.OutQuint } }

        BotFace {
          id: face
          property real side: slot.size
          Behavior on side { NumberAnimation { duration: 320 * bots.host.motionScale; easing.type: Easing.OutBack } }
          width: side
          height: side
          // Taller than the row, which touches the top of the screen: the rest hangs below it.
          y: Math.max(2, (parent.height - height) / 2)
          service: bots.service
          host: bots.host
          bot: slot.bot
          dotted: true
          opacity: slot.present && !slot.open ? 1 : 0
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: 120 } }
          scale: mouse.pressed ? 0.94 : mouse.containsMouse ? 1.08 : 1
          Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
          moving: slot.present && !slot.open && bots.visible && bots.host.motionScale > 0
        }
        MouseArea {
          id: mouse
          width: slot.size
          height: parent.height
          enabled: slot.present && !slot.open
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onContainsMouseChanged: if (!containsMouse) bots.service.lookAway(slot.modelData)
          onClicked: bots.service.open(slot.modelData, bots.area.screenName)
          // As the island's own bubbles (ActivityStrip.qml).
          Timer {
            interval: 320
            running: mouse.containsMouse
            onTriggered: bots.service.look(slot.modelData, bots.area.screenName)
          }
        }

        // Under the face, for the eyes only: the mouse goes through it.
        Loader {
          id: peek
          readonly property bool on: bots.peekKey === slot.modelData && bots.service.sayable
          x: Math.min(0, bots.area.room - slot.x - width)
          y: face.y + slot.size + 6
          active: on || opacity > 0.01
          opacity: on ? 1 : 0
          scale: on ? 1 : 0.94
          transformOrigin: bots.area.atEdge ? Item.TopRight : Item.TopLeft
          Behavior on opacity { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
          Behavior on scale { NumberAnimation { duration: peek.on ? 260 * bots.host.motionScale : 120; easing.type: Easing.OutQuint } }
          sourceComponent: BotPeek { host: bots.host; service: bots.service; bot: slot.bot; shown: peek.on }
        }

        Item {
          id: card
          // Unfolds from the face, and stays on the screen.
          x: Math.min(0, bots.area.room - slot.x - bots.cardWidth)
          y: 5
          width: bots.cardWidth
          height: content.item ? content.item.height : 0
          transformOrigin: bots.area.atEdge ? Item.TopRight : Item.TopLeft
          opacity: slot.open ? 1 : 0
          scale: slot.open ? 1 : 0.9
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: slot.open ? 180 : 120; easing.type: Easing.OutCubic } }
          Behavior on scale { NumberAnimation { duration: slot.open ? 300 * bots.host.motionScale : 130; easing.type: Easing.OutQuint } }
          Loader {
            id: content
            active: slot.open || card.visible
            sourceComponent: BotCard {
              width: bots.cardWidth
              maxHeight: bots.area.maxHeight
              host: bots.host
              service: bots.service
              bot: slot.bot
              opened: slot.open
            }
          }
        }
      }
    }
  }
}
