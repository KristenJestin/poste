import QtQuick

// The menu of a tray item, floating over the island at the pointer, like any context menu.
// Drawn here: item.display() needs a platform menu, which Quickshell refuses because Omarchy's
// shell root has no `UseQApplication` pragma. Fills the island's window: a press outside closes
// the menu, and only it.
Item {
  id: menu
  property var host
  property QtObject item: null
  readonly property bool opened: item !== null
  signal closed()

  visible: opened

  function open(trayItem, x, y) {
    close()
    item = trayItem
    panel.setSource("TrayMenuPanel.qml", { host: host, area: menu, menu: Qt.binding(function() { return menu.item ? menu.item.menu : null }),
      fromLeft: x - 2, fromRight: x + 2, fromY: y })
    forceActiveFocus()
  }
  // Deepest submenu first: its entry belongs to its parent's model.
  function close() {
    if (panel.item) panel.item.closeSubmenu()
    panel.source = ""
    if (item === null) return
    item = null
    closed()
  }
  // The app left with its menu open.
  onOpenedChanged: if (!opened && panel.item) { close(); closed() }

  // The keyboard is the menu's while it is open: Escape goes back one level.
  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape && !(panel.item && panel.item.closeDeepest())) close()
    event.accepted = true
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.AllButtons
    onPressed: menu.close()
    onWheel: function(wheel) { wheel.accepted = true }
  }
  Loader { id: panel; anchors.fill: parent }
  Connections {
    target: panel.item
    function onDone() { menu.close() }
  }
}
