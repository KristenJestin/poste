import QtQuick
import Quickshell
import Quickshell.Widgets

// One level of a tray menu (TrayMenu.qml): its rows, and the submenu open beside it, which is
// this same file again. As tall as its rows; only a menu taller than the screen scrolls.
Item {
  id: panel
  property var host
  property Item area
  property alias menu: opener.menu
  // The menu opens to the right of `fromRight`, or to the left of `fromLeft` without the room.
  property real fromLeft: 0
  property real fromRight: 0
  property real fromY: 0
  signal done()      // an entry was chosen
  signal entered()   // the pointer is on this level or a deeper one

  anchors.fill: parent

  readonly property real edge: 8
  readonly property var entries: opener.children ? opener.children.values : []
  readonly property bool hasChecks: entries.some(function(e) { return e && e.buttonType !== QsMenuButtonType.None })
  readonly property bool hasIcons: entries.some(function(e) { return e && String(e.icon || "") !== "" })
  property Item openRow: null

  QsMenuOpener { id: opener }

  function openSubmenu(row) {
    if (openRow === row) return
    closeSubmenu()
    openRow = row
    var top = row.mapToItem(panel, 0, 0).y - rows.y
    submenu.setSource("TrayMenuPanel.qml", { host: host, area: area, menu: row.modelData,
      fromLeft: card.x + 4, fromRight: card.x + card.width - 4, fromY: top - 6 })
  }
  function closeSubmenu() {
    if (submenu.item) submenu.item.closeSubmenu()
    submenu.source = ""
    openRow = null
  }
  // False when there was no submenu left to close.
  function closeDeepest() {
    if (!submenu.item) return false
    if (!submenu.item.closeDeepest()) closeSubmenu()
    return true
  }

  // A short wait before another row takes over: the way to an open submenu crosses its neighbours.
  Timer {
    id: settle
    property Item row: null
    interval: 160
    onTriggered: {
      if (!row) return
      if (row.modelData.hasChildren && row.modelData.enabled) panel.openSubmenu(row)
      else panel.closeSubmenu()
    }
  }

  HoverCard {
    id: card
    host: panel.host
    radius: 14
    // Never see-through: it lies over the island, which nothing would blur.
    color: panel.host ? Qt.rgba(panel.host.cardColor.r, panel.host.cardColor.g, panel.host.cardColor.b, 1) : "transparent"
    border.color: panel.host ? panel.host.withAlpha(panel.host.colorText, 0.14) : "transparent"
    transformOrigin: Item.TopLeft
    shown: panel.entries.length > 0

    readonly property real wantedWidth: {
      var w = 160
      for (var i = 0; i < repeater.count; i++) { var r = repeater.itemAt(i); if (r) w = Math.max(w, r.wantedWidth) }
      return Math.min(w, 360)
    }
    width: wantedWidth + 12
    height: Math.min(rows.implicitHeight + 12, panel.height - 2 * panel.edge)
    x: panel.fromRight + width <= panel.width - panel.edge ? panel.fromRight : Math.max(panel.edge, panel.fromLeft - width)
    y: Math.max(panel.edge, Math.min(panel.fromY, panel.height - panel.edge - height))

    HoverHandler { onHoveredChanged: if (hovered) panel.entered() }
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    Flickable {
      anchors.fill: parent
      anchors.margins: 6
      contentHeight: rows.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height
      onContentYChanged: panel.closeSubmenu()
      WheelScroll {}

      Column {
        id: rows
        width: parent.width
        Repeater {
          id: repeater
          model: opener.children
          delegate: Item {
            id: row
            required property var modelData
            readonly property bool separator: modelData.isSeparator
            readonly property real iconX: 10 + (panel.hasChecks ? 20 : 0)
            readonly property real textX: iconX + (panel.hasIcons ? 24 : 0)
            readonly property real wantedWidth: separator ? 0 : Math.ceil(label.implicitWidth) + textX + (modelData.hasChildren ? 30 : 14)
            width: rows.width
            height: separator ? 9 : 28
            opacity: modelData.enabled || separator ? 1 : 0.45

            Rectangle {
              visible: row.separator
              anchors.verticalCenter: parent.verticalCenter
              x: 8; width: parent.width - 16; height: 1
              color: panel.host.withAlpha(panel.host.colorText, 0.12)
            }
            Rectangle {
              visible: !row.separator
              anchors.fill: parent
              radius: 8
              color: (mouse.containsMouse && row.modelData.enabled) || panel.openRow === row ? panel.host.withAlpha(panel.host.colorText, 0.1) : "transparent"
            }
            Text {
              visible: !row.separator && row.modelData.buttonType !== QsMenuButtonType.None
              anchors.verticalCenter: parent.verticalCenter
              x: 8; width: 14
              horizontalAlignment: Text.AlignHCenter
              text: row.modelData.checkState === Qt.Checked ? "✓" : ""
              color: panel.host.colorText
              font.family: panel.host.uiFont
              font.pixelSize: 12
            }
            IconImage {
              visible: !row.separator && String(row.modelData.icon || "") !== ""
              anchors.verticalCenter: parent.verticalCenter
              x: row.iconX
              implicitSize: 16
              source: String(row.modelData.icon || "")
            }
            Text {
              id: label
              visible: !row.separator
              anchors.verticalCenter: parent.verticalCenter
              x: row.textX
              width: parent.width - x - (row.modelData.hasChildren ? 26 : 10)
              text: String(row.modelData.text || "")
              textFormat: Text.PlainText
              elide: Text.ElideRight
              color: panel.host.colorText
              font.family: panel.host.uiFont
              font.pixelSize: 12
            }
            Text {
              visible: !row.separator && row.modelData.hasChildren
              anchors.verticalCenter: parent.verticalCenter
              anchors.right: parent.right
              anchors.rightMargin: 10
              text: "›"
              color: panel.host.colorMuted
              font.family: panel.host.uiFont
              font.pixelSize: 12
            }
            MouseArea {
              id: mouse
              anchors.fill: parent
              hoverEnabled: true
              enabled: !row.separator
              acceptedButtons: Qt.LeftButton | Qt.RightButton
              cursorShape: row.modelData.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
              onEntered: { settle.row = row; settle.restart() }
              onClicked: {
                if (!row.modelData.enabled) return
                if (row.modelData.hasChildren) { settle.stop(); panel.openSubmenu(row); return }
                row.modelData.triggered()
                panel.done()
              }
            }
          }
        }
      }
    }
  }

  Loader { id: submenu; anchors.fill: parent }
  Connections {
    target: submenu.item
    function onDone() { panel.done() }
    function onEntered() { settle.stop(); panel.entered() }
  }
}
