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
        readonly property bool unread: !!bot && bots.service.lasting(bot) === "unread"
        readonly property bool present: open || bots.service.present(bot)
        // Smaller beside a lower island, not to hang over the windows.
        // On a bar, within it.
        readonly property real size: bots.host.bar ? Math.min(bots.area.rowHeight - 2, calls || unread ? 30 : 28)
          : (calls ? 46 : unread ? 44 : 42) - (bots.area.rowHeight < 36 ? 4 : 0)
        readonly property real cardBottom: card.visible ? card.y + card.height : 0

        height: bots.area.rowHeight
        // Out of the row once closed up: a bot that does not show leaves no gap.
        width: open ? bots.cardWidth : present ? size : 0
        visible: present || width > 0.5
        // Under a bar what the mouse shows goes behind the other faces.
        z: open ? 1 : peek.on || leaving.running ? (bots.host.bar ? -1 : 1) : 0
        Behavior on width { NumberAnimation { duration: 300 * bots.host.motionScale; easing.type: Easing.OutQuint } }

        BotFace {
          id: face
          property real side: slot.size
          Behavior on side { NumberAnimation { duration: 320 * bots.host.motionScale; easing.type: Easing.OutBack } }
          width: side
          height: side
          // Taller than the row, which touches the top of the screen: the rest hangs below it.
          y: Math.max(bots.host.bar ? 1 : 2, (parent.height - height) / 2)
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
          height: Math.max(parent.height, face.y + face.height)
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
          x: Math.min((slot.size - width) / 2, bots.area.room - slot.x - width)
          y: (bots.host.bar ? bots.area.rowHeight : face.y + slot.size) + 6
          z: bots.host.bar ? -1 : 0
          active: on || leaving.running   // kept while the card goes
          onOnChanged: if (!on) leaving.restart()
          Timer { id: leaving; interval: 300 }
          sourceComponent: BotPeek {
            host: bots.host; service: bots.service; bot: slot.bot; shown: peek.on
            hang: bots.host.bar ? peek.y : 0
            seedX: -peek.x
            seedWidth: slot.size
          }
        }

        Item {
          id: card
          // Unfolds from the face, and stays on the screen.
          x: Math.min(0, bots.area.room - slot.x - bots.cardWidth)
          y: bots.host.bar ? 0 : 5
          width: bots.cardWidth
          height: content.item ? content.item.height : 0
          transformOrigin: bots.area.atEdge ? Item.TopRight : Item.TopLeft
          opacity: slot.open ? 1 : 0
          scale: slot.open || bots.host.bar ? 1 : 0.9
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: bots.host.bar ? (slot.open ? 60 : 200) : slot.open ? 180 : 120; easing.type: Easing.OutCubic } }
          Behavior on scale { NumberAnimation { duration: slot.open ? 300 * bots.host.motionScale : 130; easing.type: Easing.OutQuint } }
          // On a bar, its black grows from the face, like that of the other cards; what it says comes after.
          Loader {
            active: bots.host.bar && card.visible
            source: bots.host.hoverCard
            y: bots.area.rowHeight
            width: card.width
            height: Math.max(0, card.height - y)
            onLoaded: {
              item.host = bots.host
              item.hang = bots.area.rowHeight
              item.radius = 22
              item.width = Qt.binding(function() { return width })
              item.height = Qt.binding(function() { return height })
              item.seedX = Qt.binding(function() { return -card.x })
              item.seedWidth = Qt.binding(function() { return slot.size })
              item.shown = Qt.binding(function() { return slot.open })
            }
          }
          Loader {
            id: content
            opacity: slot.open || !bots.host.bar ? 1 : 0
            Behavior on opacity {
              enabled: bots.host.bar
              SequentialAnimation {
                PauseAnimation { duration: slot.open ? 140 * bots.host.motionScale : 0 }
                NumberAnimation { duration: slot.open ? 160 : 90 }
              }
            }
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
