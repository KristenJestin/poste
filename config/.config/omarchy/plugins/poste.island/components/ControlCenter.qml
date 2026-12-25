import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth
import Quickshell.Networking
import Quickshell.Services.Pipewire
import Quickshell.Services.SystemTray
import Quickshell.Widgets
import "file:///usr/share/omarchy/shell/plugins/panels/tailscale" as TsPanel
import "AgentBrand.js" as AgentBrand

// Opened from the clock: a month calendar, the tiles (connections on the
// first row, settings on the second), then the apps (Mail and the system tray).
Item {
  id: cc
  required property var host
  required property string screenName
  property bool active: false
  signal closeRequested()
  signal moduleRequested(string name)

  implicitHeight: column.implicitHeight

  readonly property var locale: Qt.locale("en_GB")
  // The width of a tile in a grid of `columns` (8 between tiles).
  function tileWidth(columns) { return Math.floor((width - 8 * (columns - 1)) / columns) }

  // Settings of this machine, in ~/.config/poste-island/control-center.json (put there by its
  // data repository, absent elsewhere): { "connections": { "columns": 4 } } widens the grid of
  // the connections for a machine with more of them. 3 columns by default, 2 to 6 accepted.
  property var settings: ({})
  readonly property int connectionColumns: {
    var c = settings.connections && Number(settings.connections.columns)
    return c >= 2 && c <= 6 ? Math.floor(c) : 3
  }
  FileView {
    path: Quickshell.env("HOME") + "/.config/poste-island/control-center.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: { try { cc.settings = JSON.parse(text()) || {} } catch (e) { cc.settings = {} } }
    onLoadFailed: cc.settings = {}
  }
  property int monthOffset: 0
  // The calendar: today and its week; a click on the date unfolds the month.
  property bool monthOpen: false

  // ---------------------------------------------------------------- tile states
  // A tile is lit while what it stands for is on; its second line says how.
  // Network: a connected device, Wi-Fi preferred (same lookup as Omarchy's panel).
  function findDevice(type) {
    var devices = Networking.devices ? Networking.devices.values : []
    var fallback = null
    for (var i = 0; i < devices.length; i++) {
      var d = devices[i]
      if (!d || d.type !== type) continue
      if (d.connected) return d
      if (!fallback) fallback = d
    }
    return fallback
  }
  readonly property var wifiDevice: findDevice(DeviceType.Wifi)
  readonly property var wiredDevice: findDevice(DeviceType.Wired)
  readonly property var wifiNetwork: {
    var list = wifiDevice && wifiDevice.networks ? wifiDevice.networks.values : []
    for (var i = 0; i < list.length; i++) if (list[i] && list[i].connected) return list[i]
    return null
  }
  readonly property bool netOn: !!wifiNetwork || (!!wiredDevice && wiredDevice.connected)
  readonly property string netDetail: wifiNetwork ? String(wifiNetwork.name)
    : wiredDevice && wiredDevice.connected ? "Ethernet"
    : Networking.backend !== NetworkBackendType.NetworkManager ? "Unavailable"
    : wifiDevice && !Networking.wifiEnabled ? "Off" : "Not connected"
  readonly property string netGlyph: wifiNetwork ? "󰤨" : wiredDevice && wiredDevice.connected ? "󰈀" : wifiDevice && !Networking.wifiEnabled ? "󰤮" : "󰤯"

  readonly property var btAdapter: Bluetooth.defaultAdapter
  readonly property bool btOn: !!btAdapter && btAdapter.enabled
  readonly property var btConnected: (Bluetooth.devices ? Bluetooth.devices.values : []).filter(function(d) { return d && d.connected })
  readonly property string btDetail: !btAdapter ? "No adapter" : !btOn ? "Off"
    : btConnected.length === 1 ? String(btConnected[0].name || "1 device")
    : btConnected.length > 1 ? btConnected.length + " devices" : "On"

  readonly property var sink: Pipewire.defaultAudioSink
  PwObjectTracker { objects: cc.sink ? [cc.sink] : [] }
  readonly property bool soundMuted: !!sink && !!sink.audio && sink.audio.muted
  readonly property string soundDetail: !sink || !sink.audio ? "No output" : soundMuted ? "Muted" : Math.round(sink.audio.volume * 100) + " %"

  // Tray menu shown in the panel (see trayMenuView). Each submenu level keeps its own
  // opener: an entry belongs to its parent's model, so the stack is torn down deepest first.
  property var trayMenuItem: null
  property var trayMenuStack: []
  QsMenuOpener {
    id: trayMenuOpener
    menu: cc.trayMenuItem ? cc.trayMenuItem.menu : null
  }
  Component {
    id: trayOpenerComponent
    QsMenuOpener {}
  }
  function resetTraySubmenus() {
    var stack = trayMenuStack
    trayMenuStack = []
    for (var i = stack.length - 1; i >= 0; i--) stack[i].opener.destroy()
  }
  function openTrayMenu(item) {
    var same = trayMenuItem === item
    resetTraySubmenus()
    trayMenuItem = same ? null : item
  }
  function closeTrayMenu() {
    resetTraySubmenus()
    trayMenuItem = null
  }
  function enterTraySubmenu(entry, title) {
    var opener = trayOpenerComponent.createObject(cc, { menu: entry })
    if (!opener) return
    trayMenuStack = trayMenuStack.concat([{ opener: opener, title: title }])
  }
  function leaveTraySubmenu() {
    if (trayMenuStack.length === 0) return
    var stack = trayMenuStack.slice()
    var top = stack.pop()
    trayMenuStack = stack
    top.opener.destroy()
  }

  onActiveChanged: {
    if (!active) closeTrayMenu()
    if (active) host.runAgentUpdate("limits")
    if (!active) return
    monthOffset = 0
    monthOpen = false
    Qt.callLater(function() { cc.forceActiveFocus() })
  }
  Keys.onPressed: function(event) {
    if (event.key === Qt.Key_Escape) {
      if (cc.trayMenuStack.length > 0) cc.leaveTraySubmenu()
      else if (cc.trayMenuItem) cc.closeTrayMenu()
      else if (cc.monthOpen) cc.toggleMonth()
      else cc.closeRequested()
      event.accepted = true
    }
    else if (event.key === Qt.Key_Left) { cc.monthOpen = true; cc.monthOffset--; event.accepted = true }
    else if (event.key === Qt.Key_Right) { cc.monthOpen = true; cc.monthOffset++; event.accepted = true }
  }

  readonly property date today: host.clockDate
  readonly property date shownMonth: new Date(today.getFullYear(), today.getMonth() + monthOffset, 1)
  function capitalize(text) { return text.charAt(0).toUpperCase() + text.slice(1) }

  // The row of today in the current month's six weeks (the folded calendar shows it).
  readonly property int todayRow: {
    var first = new Date(today.getFullYear(), today.getMonth(), 1)
    return Math.floor(((first.getDay() + 6) % 7 + today.getDate() - 1) / 7)
  }
  // Unfold the month, or fold it back on this month.
  function toggleMonth() {
    if (monthOpen) { monthOffset = 0; monthOpen = false }
    else monthOpen = true
  }
  // 42 cells, weeks starting on Monday.
  readonly property var cells: {
    var y = shownMonth.getFullYear(), m = shownMonth.getMonth()
    var lead = (new Date(y, m, 1).getDay() + 6) % 7
    var list = []
    for (var i = 0; i < 42; i++) {
      var d = new Date(y, m, 1 - lead + i)
      list.push({
        day: d.getDate(),
        inMonth: d.getMonth() === m,
        isToday: d.getFullYear() === today.getFullYear() && d.getMonth() === today.getMonth() && d.getDate() === today.getDate()
      })
    }
    return list
  }

  // A tile: what it is (glyph and name) and its state (lit, second line).
  component Tile: Item {
    id: tile
    property string glyph: ""
    property string label: ""
    property string detail: ""
    property bool lit: false
    property bool tailscaleMark: false   // Tailscale's own mark instead of a glyph
    property string icon: ""             // an SVG file instead of the glyph (its shape only)
    property int columns: 3              // tiles per row of its grid
    signal activated()
    width: cc.tileWidth(columns)
    height: 68
    Rectangle {
      anchors.fill: parent
      radius: 14
      color: tile.lit ? cc.host.withAlpha(cc.host.colorText, tileMouse.containsMouse ? 0.24 : 0.18)
        : cc.host.withAlpha(cc.host.colorText, tileMouse.containsMouse ? 0.1 : 0.05)
      Behavior on color { ColorAnimation { duration: 120 } }
    }
    Column {
      anchors.centerIn: parent
      width: parent.width - 10
      spacing: 2
      Item {
        anchors.horizontalCenter: parent.horizontalCenter
        width: 22; height: 22
        Glyph {
          anchors.centerIn: parent
          visible: !tile.tailscaleMark && !tileIcon.ready
          width: implicitWidth; height: 22
          glyph: tile.glyph
          color: tile.lit ? cc.host.colorText : cc.host.withAlpha(cc.host.colorText, 0.55)
          fontFamily: cc.host.fontFamily
          pixelSize: 19
        }
        TintedSvg {
          id: tileIcon
          anchors.centerIn: parent
          visible: ready
          path: tile.icon
          size: 18
          color: tile.lit ? cc.host.colorText : cc.host.withAlpha(cc.host.colorText, 0.55)
        }
        TsPanel.TailscaleIcon {
          anchors.centerIn: parent
          visible: tile.tailscaleMark
          iconSize: 16
          color: tile.lit ? cc.host.colorText : cc.host.withAlpha(cc.host.colorText, 0.55)
        }
      }
      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: tile.label
        color: cc.host.colorText
        font.family: cc.host.uiFont
        font.pixelSize: 11
        font.weight: Font.DemiBold
        elide: Text.ElideRight
      }
      Text {
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: tile.detail
        color: cc.host.withAlpha(cc.host.colorText, 0.55)
        font.family: cc.host.uiFont
        font.pixelSize: 10
        elide: Text.ElideRight
      }
    }
    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: tile.activated()
    }
  }

  // A small button (calendar arrows, Mail in the apps row).
  component IconButton: Item {
    id: button
    property string glyph: ""
    property int badge: 0
    property real size: 28
    signal activated()
    width: size
    height: size
    Rectangle {
      anchors.fill: parent
      radius: size / 2
      color: mouse.containsMouse ? cc.host.withAlpha(cc.host.colorText, 0.1) : "transparent"
      Behavior on color { ColorAnimation { duration: 120 } }
    }
    Glyph {
      anchors.centerIn: parent
      width: implicitWidth; height: 22
      glyph: button.glyph
      color: cc.host.colorText
      fontFamily: cc.host.fontFamily
      pixelSize: 16
    }
    Rectangle {
      visible: button.badge > 0
      anchors.top: parent.top
      anchors.right: parent.right
      anchors.topMargin: -3
      anchors.rightMargin: 0
      height: 15
      width: Math.max(15, badgeText.implicitWidth + 8)
      radius: 7.5
      color: cc.host.withAlpha(cc.host.colorText, 0.16)
      Text {
        id: badgeText
        anchors.centerIn: parent
        text: button.badge > 99 ? "99+" : button.badge
        color: cc.host.colorText
        font.family: cc.host.uiFont
        font.pixelSize: 9
        font.weight: Font.DemiBold
      }
    }
    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: button.activated()
    }
  }

  Column {
    id: column
    anchors.left: parent.left
    anchors.right: parent.right
    spacing: 14

    // ---------------------------------------------------------------- calendar
    // Folded: the date and today's week. A click on the header (or its chevron) unfolds the
    // whole month, the week rows opening around today's; arrows move between months, and the
    // same click folds it back (on this month again).
    Item {
      id: calHeader
      width: parent.width
      height: 28
      Text {
        anchors.left: parent.left
        anchors.leftMargin: 4
        anchors.verticalCenter: parent.verticalCenter
        text: cc.monthOpen
          ? cc.capitalize(cc.locale.standaloneMonthName(cc.shownMonth.getMonth(), Locale.LongFormat)) + " " + cc.shownMonth.getFullYear()
          : cc.capitalize(cc.locale.dayName(cc.today.getDay(), Locale.LongFormat)) + " " + cc.today.getDate()
            + " " + cc.capitalize(cc.locale.standaloneMonthName(cc.today.getMonth(), Locale.LongFormat))
        color: cc.host.colorText
        font.family: cc.host.uiFont
        font.pixelSize: 15
        font.weight: Font.DemiBold
      }
      MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: cc.toggleMonth()
      }
      Row {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        IconButton {
          glyph: "󰅁"
          opacity: cc.monthOpen ? 1 : 0
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: 180 } }
          onActivated: cc.monthOffset--
        }
        IconButton {
          glyph: "󰅂"
          opacity: cc.monthOpen ? 1 : 0
          visible: opacity > 0.01
          Behavior on opacity { NumberAnimation { duration: 180 } }
          onActivated: cc.monthOffset++
        }
        IconButton {
          glyph: "󰒓"
          onActivated: cc.moduleRequested("settings")
        }
        IconButton {
          glyph: "󰅀"
          rotation: cc.monthOpen ? 180 : 0
          Behavior on rotation { NumberAnimation { duration: 320 * cc.host.motionScale; easing.type: Easing.OutQuint } }
          onActivated: cc.toggleMonth()
        }
      }
    }

    Column {
      id: cal
      width: parent.width
      spacing: 2
      readonly property int cell: Math.floor((width - 6 * 4) / 7)
      readonly property int rowH: 30
      readonly property int rowGap: 2

      Row {
        spacing: 4
        Repeater {
          model: 7
          delegate: Text {
            required property int index
            width: cal.cell
            height: 22
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            // Monday first: Qt's dayName takes 0 = Sunday.
            text: cc.capitalize(cc.locale.dayName((index + 1) % 7, Locale.ShortFormat)).replace(".", "").slice(0, 2)
            color: cc.host.colorMuted
            font.family: cc.host.uiFont
            font.pixelSize: 11
            font.weight: Font.DemiBold
          }
        }
      }

      // The six weeks of the month in a window that shows one row when folded (today's),
      // all six unfolded; height and offset move together.
      Item {
        width: parent.width
        height: cc.monthOpen ? 6 * cal.rowH + 5 * cal.rowGap : cal.rowH
        Behavior on height { NumberAnimation { duration: 380 * cc.host.motionScale; easing.type: Easing.OutQuint } }
        clip: true
        Grid {
          id: grid
          columns: 7
          columnSpacing: 4
          rowSpacing: cal.rowGap
          y: cc.monthOpen ? 0 : -cc.todayRow * (cal.rowH + cal.rowGap)
          Behavior on y { NumberAnimation { duration: 380 * cc.host.motionScale; easing.type: Easing.OutQuint } }
          Repeater {
            model: cc.cells
            delegate: Item {
              required property var modelData
              width: cal.cell
              height: cal.rowH
              Rectangle {
                anchors.centerIn: parent
                width: 28; height: 28; radius: 14
                color: modelData.isToday ? cc.host.colorAccent : "transparent"
              }
              Text {
                anchors.centerIn: parent
                text: modelData.day
                color: modelData.isToday ? cc.host.colorAccentText
                  : modelData.inMonth || !cc.monthOpen ? cc.host.colorText : cc.host.withAlpha(cc.host.colorText, 0.25)
                Behavior on color { ColorAnimation { duration: 200 } }
                font.family: cc.host.uiFont
                font.pixelSize: 13
                font.weight: modelData.isToday ? Font.Bold : Font.Normal
                font.features: { "tnum": 1 }
              }
            }
          }
        }
      }
    }

    Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }

    // ---------------------------------------------------------------- tiles
    // Two grids: the connections, three per row unless the machine says otherwise (a click opens
    // their module inside the island), with the tiles of programs after them; then the settings,
    // three per row (Sound opens its module, the other two switch in place).
    Flow {
      id: connections
      readonly property int columns: cc.connectionColumns
      width: parent.width
      spacing: 8
      Tile {
        columns: connections.columns
        // The Wi-Fi module's 'Advanced settings…' still opens Omarchy's panel.
        glyph: cc.netGlyph; label: "Network"; detail: cc.netDetail; lit: cc.netOn
        onActivated: cc.moduleRequested("wifi")
      }
      Tile {
        columns: connections.columns
        glyph: cc.btOn ? "󰂯" : "󰂲"; label: "Bluetooth"; detail: cc.btDetail; lit: cc.btOn
        onActivated: cc.moduleRequested("bluetooth")
      }
      Tile {
        columns: connections.columns
        visible: cc.host.vpnAvailable || cc.host.vpnConnected
        glyph: cc.host.vpnConnected ? "󰌾" : "󰦝"; label: "VPN"
        detail: cc.host.vpnConnected ? "Connected" : "Off"; lit: cc.host.vpnConnected
        onActivated: cc.moduleRequested("vpn")
      }
      Tile {
        columns: connections.columns
        visible: cc.host.tsAvailable
        tailscaleMark: true; label: "Tailscale"
        detail: cc.host.tsConnected ? "Connected" : "Off"; lit: cc.host.tsConnected
        onActivated: cc.moduleRequested("tailscale")
      }
      // Tiles put by programs (StateTiles.qml, docs/tiles-format.md), with the connections: the
      // probes of the tools are mostly links (a tunnel, a service).
      Repeater {
        model: cc.host.stateTiles ? cc.host.stateTiles.tiles : []
        delegate: Tile {
          columns: connections.columns
          required property var modelData
          readonly property bool stale: cc.host.stateTiles.stale(modelData)
          glyph: String(modelData.glyph || "󰋽")
          icon: String(modelData.icon || "")
          label: String(modelData.label)
          detail: stale ? "Stale" : String(modelData.detail || "")
          lit: !stale && modelData.lit === true
          onActivated: {
            // An action that leaves the island (an application, a command, a page) closes the
            // control center first, so what it opens is not behind it.
            if (cc.host.stateTiles.leavesIsland(modelData)) cc.closeRequested()
            cc.host.stateTiles.activate(modelData, cc.screenName)
          }
        }
      }
    }
    Flow {
      width: parent.width
      spacing: 8
      Tile {
        glyph: cc.soundMuted ? "󰝟" : "󰕾"; label: "Sound"; detail: cc.soundDetail; lit: !!cc.sink && !!cc.sink.audio && !cc.soundMuted
        onActivated: cc.moduleRequested("audio")
      }
      // Power profile (PowerProfileState.qml): a click goes to the next one (Saver,
      // Balanced, Performance), remembered for the current source. A profile is never
      // "off", so the tile is never lit.
      Tile {
        visible: cc.host.powerProfile.present
        glyph: cc.host.powerProfile.glyph; label: "Power"
        detail: cc.host.powerProfile.label(cc.host.powerProfile.active)
        onActivated: cc.host.powerProfile.cycle()
      }
      // Do not disturb (Island.qml): lit while notifications are silenced.
      Tile {
        visible: cc.host.dndAvailable
        glyph: cc.host.dndGlyph; label: "Silence"
        detail: cc.host.dnd ? "On" : "Off"; lit: cc.host.dnd
        onActivated: cc.host.toggleDnd()
      }
    }

    // ---------------------------------------------------------------- music, notifications
    // The notifications (the accent count while unread; opens the list). The music playing is
    // not here: its bubble beside the island has it.
    Column {
      width: parent.width
      spacing: 2
      Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }
      Item { width: 1; height: 4 }
      visible: cc.host.notificationList.length > 0
      Repeater {
        model: [
          { id: "notifications", glyph: "󰂚", view: "notifications" }
        ]
        delegate: Rectangle {
          id: link
          required property var modelData
          readonly property var mpris: cc.host.player
          readonly property bool isMusic: modelData.id === "music"
          readonly property int unread: cc.host.unreadCount
          visible: isMusic ? !!mpris && String(mpris.trackTitle || "") !== "" : cc.host.notificationList.length > 0
          width: parent.width
          height: 40
          radius: 12
          color: linkMouse.containsMouse ? cc.host.withAlpha(cc.host.colorText, 0.07) : "transparent"
          Behavior on color { ColorAnimation { duration: 140 } }
          Text {
            id: linkGlyph
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: link.modelData.glyph
            color: link.isMusic ? cc.host.colorAccent : cc.host.colorMuted
            font.family: cc.host.fontFamily
            font.pixelSize: 15
          }
          Text {
            anchors.left: linkGlyph.right
            anchors.leftMargin: 12
            anchors.right: linkEnd.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            textFormat: Text.PlainText
            text: link.isMusic
              ? (link.mpris ? String(link.mpris.trackTitle || "") + (link.mpris.trackArtist ? "  ·  " + String(link.mpris.trackArtist) : "") : "")
              : "Notifications"
            color: cc.host.colorText
            font.family: cc.host.uiFont
            font.pixelSize: 13
          }
          Row {
            id: linkEnd
            anchors.right: parent.right
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            Rectangle {
              visible: !link.isMusic && link.unread > 0
              anchors.verticalCenter: parent.verticalCenter
              width: Math.max(18, countText.implicitWidth + 10); height: 18; radius: 9
              color: cc.host.unreadImportant ? "#ff453a" : cc.host.colorAccent
              Text {
                id: countText
                anchors.centerIn: parent
                text: String(link.unread)
                color: cc.host.colorAccentText
                font.family: cc.host.uiFont
                font.pixelSize: 11
                font.weight: Font.Bold
                font.features: { "tnum": 1 }
              }
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "󰅂"
              color: cc.host.colorMuted
              font.family: cc.host.fontFamily
              font.pixelSize: 12
            }
          }
          MouseArea {
            id: linkMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: cc.moduleRequested(link.modelData.view)
          }
        }
      }
    }

    // ---------------------------------------------------------------- AI usage
    // Claude Code / Codex limits (Session 5 h, weekly): thin bars, grey by
    // default, orange above 75 %, red above 90 %.
    Column {
      id: usage
      width: parent.width
      spacing: 10
      visible: usageRepeater.count > 0

      function windowKind(limit) {
        if (limit.title) return ""   // model-scoped limits (e.g. "Fable Weekly") are skipped
        var text = String(limit.label || "").toLowerCase()
        if (text.indexOf("week") >= 0 || text.indexOf("7-day") >= 0 || text.indexOf("7 day") >= 0) return "week"
        if (text.indexOf("session") >= 0 || /\d+\s*h/.test(text)) return "session"
        return ""
      }
      function pick(record, kind) {
        var list = record.limits || []
        for (var i = 0; i < list.length; i++)
          if (Number(list[i].percent) >= 0 && windowKind(list[i]) === kind) return list[i]
        return null
      }
      function resetText(iso) {
        var ms = new Date(String(iso || "")).getTime()
        if (!isFinite(ms)) return ""
        var left = ms - cc.host.clockDate.getTime()
        if (left <= 60000) return "resets now"
        var minutes = Math.floor(left / 60000), hours = Math.floor(minutes / 60)
        if (hours < 24) return "resets in " + (hours > 0 ? hours + " h " + String(minutes % 60).padStart(2, "0") : (minutes % 60) + " min")
        return "resets " + cc.locale.toString(new Date(ms), "ddd HH:mm")
      }
      function barColor(p) { return p > 0.9 ? "#e5484d" : p > 0.75 ? cc.host.colorAccent : cc.host.withAlpha(cc.host.colorText, 0.55) }

      Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }

      Repeater {
        id: usageRepeater
        model: cc.host.agentUsage
        delegate: Column {
          id: agentBlock
          required property var modelData
          // By id: Omarchy names them "Claude" (no longer "Claude Code") and "Codex".
          readonly property var brand: AgentBrand.brands[modelData.id] || AgentBrand.brandOrName(modelData.name, modelData.name, "", "")
          readonly property var session: usage.pick(modelData, "session")
          readonly property var week: usage.pick(modelData, "week")
          width: usage.width
          spacing: 6

          // Header; for Claude Code, a click opens the 'Usage' view (who consumes what).
          Item {
            width: parent.width
            height: 20
            Row {
              spacing: 8
              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 20; height: 20; radius: 6
                color: agentBlock.brand ? agentBlock.brand.tile : cc.host.withAlpha(cc.host.colorText, 0.1)
                // Claude / Codex logos: font glyphs, kept as they are (no Tabler equivalent).
                Text {
                  anchors.centerIn: parent
                  text: agentBlock.brand ? agentBlock.brand.glyph : "󰚩"
                  color: agentBlock.brand ? agentBlock.brand.ink : cc.host.colorText
                  font.family: cc.host.fontFamily
                  font.pixelSize: 12
                }
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                text: agentBlock.modelData.name
                color: cc.host.colorText
                font.family: cc.host.uiFont
                font.pixelSize: 13
                font.weight: Font.DemiBold
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                visible: text !== ""
                text: String(agentBlock.modelData.tierLabel || "")
                color: cc.host.colorMuted
                font.family: cc.host.uiFont
                font.pixelSize: 11
              }
            }
            MouseArea {
              id: detailsMouse
              anchors.fill: parent
              enabled: agentBlock.modelData.id === "claude" || agentBlock.modelData.id === "codex"
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: { cc.host.usageProvider = agentBlock.modelData.id; cc.moduleRequested("usage") }
            }
            Text {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              visible: detailsMouse.enabled
              text: "Details  󰅂"
              color: detailsMouse.containsMouse ? cc.host.colorText : cc.host.colorMuted
              font.family: cc.host.uiFont
              font.pixelSize: 11
            }
          }

          Repeater {
            model: [{ name: "5-hour session", limit: agentBlock.session }, { name: "Weekly", limit: agentBlock.week }]
            delegate: Item {
              required property var modelData
              readonly property real pct: modelData.limit ? Math.max(0, Math.min(1, Number(modelData.limit.percent))) : 0
              visible: !!modelData.limit
              width: agentBlock.width
              height: visible ? 26 : 0
              Text {
                anchors.left: parent.left
                anchors.top: parent.top
                text: modelData.name
                color: cc.host.colorMuted
                font.family: cc.host.uiFont
                font.pixelSize: 11
              }
              Text {
                anchors.right: parent.right
                anchors.top: parent.top
                text: Math.round(parent.pct * 100) + " %  ·  " + (modelData.limit ? usage.resetText(modelData.limit.resetsAt) : "")
                color: cc.host.colorMuted
                font.family: cc.host.uiFont
                font.pixelSize: 11
                font.features: { "tnum": 1 }
              }
              Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 4
                radius: 2
                color: cc.host.withAlpha(cc.host.colorText, 0.1)
                Rectangle {
                  width: Math.max(parent.height, parent.width * pct)
                  height: parent.height
                  radius: 2
                  color: usage.barColor(pct)
                  visible: pct > 0
                  Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
                }
              }
            }
          }
        }
      }
    }

    // ---------------------------------------------------------------- battery
    // Laptops only (BatteryState.qml): level, state, time left.
    Column {
      id: batterySection
      readonly property var bat: cc.host.battery
      width: parent.width
      spacing: 8
      visible: bat.present
      Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }
      Item {
        width: parent.width
        height: 20
        Glyph {
          id: batGlyph
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          glyph: batterySection.bat.glyph
          color: batterySection.bat.charging || batterySection.bat.level !== "ok" ? batterySection.bat.color : cc.host.colorText
          fontFamily: cc.host.fontFamily
          pixelSize: 16
        }
        Text {
          anchors.left: batGlyph.right
          anchors.leftMargin: 8
          anchors.verticalCenter: parent.verticalCenter
          text: batterySection.bat.charging ? "Charging" : "Battery"
          color: cc.host.colorText
          font.family: cc.host.uiFont
          font.pixelSize: 13
          font.weight: Font.DemiBold
        }
        Text {
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          text: Math.round(batterySection.bat.percent * 100) + " %" + (batterySection.bat.timeText() ? "  ·  " + batterySection.bat.timeText() : "")
          color: cc.host.colorMuted
          font.family: cc.host.uiFont
          font.pixelSize: 11
          font.features: { "tnum": 1 }
        }
      }
      Rectangle {
        width: parent.width
        height: 4
        radius: 2
        color: cc.host.withAlpha(cc.host.colorText, 0.1)
        Rectangle {
          width: Math.max(parent.height, parent.width * Math.max(0, Math.min(1, batterySection.bat.percent)))
          height: parent.height
          radius: 2
          color: batterySection.bat.charging || batterySection.bat.level !== "ok" ? batterySection.bat.color : cc.host.withAlpha(cc.host.colorText, 0.55)
          Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
        }
      }
      // What UPower says of it: power in or out, energy, health.
      Text {
        visible: text !== ""
        text: batterySection.bat.detailText()
        color: cc.host.colorMuted
        font.family: cc.host.uiFont
        font.pixelSize: 11
        font.features: { "tnum": 1 }
      }
    }

    // ---------------------------------------------------------------- processor, memory
    // SystemStats.qml: the value now and the last 5 minutes as a small graph, side by side.
    Column {
      id: perfSection
      readonly property var st: cc.host.stats
      width: parent.width
      spacing: 10
      visible: !!st && st.memTotal > 0
      Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }
      Row {
        width: parent.width
        spacing: 16
        Repeater {
          model: [
            { label: "Processor", key: "cpu" },
            { label: "Memory", key: "mem" }
          ]
          delegate: Column {
            id: perfCell
            required property var modelData
            readonly property bool isCpu: modelData.key === "cpu"
            readonly property real value: isCpu ? perfSection.st.cpu : perfSection.st.mem
            readonly property color tint: value > 0.9 ? "#e5484d" : value > 0.75 ? cc.host.colorAccent : cc.host.withAlpha(cc.host.colorText, 0.6)
            width: (perfSection.width - 16) / 2
            spacing: 6
            Item {
              width: parent.width
              height: 16
              Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: perfCell.modelData.label
                color: cc.host.colorText
                font.family: cc.host.uiFont
                font.pixelSize: 12
                font.weight: Font.DemiBold
              }
              Text {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: Math.round(perfCell.value * 100) + " %"
                color: cc.host.colorMuted
                font.family: cc.host.uiFont
                font.pixelSize: 11
                font.features: { "tnum": 1 }
              }
            }
            Sparkline {
              width: parent.width
              height: 28
              values: perfCell.isCpu ? perfSection.st.cpuHistory : perfSection.st.memHistory
              slots: perfSection.st.historyLength
              color: perfCell.tint
            }
            Text {
              text: perfCell.isCpu
                ? (perfSection.st.temperature > 0 ? Math.round(perfSection.st.temperature) + " °C" : "")
                : perfSection.st.memText()
              color: cc.host.colorMuted
              font.family: cc.host.uiFont
              font.pixelSize: 11
              font.features: { "tnum": 1 }
            }
          }
        }
      }
    }

    // ---------------------------------------------------------------- devices
    // Wireless devices (DevicesState.qml): one row each.
    Column {
      width: parent.width
      spacing: 6
      visible: deviceRepeater.count > 0
      Rectangle { width: parent.width; height: 1; color: cc.host.withAlpha(cc.host.colorText, 0.08) }
      Repeater {
        id: deviceRepeater
        model: cc.host.devices ? cc.host.devices.list : []
        delegate: Item {
          required property var modelData
          width: parent.width
          height: 20
          Glyph {
            id: devGlyph
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: 18
            glyph: modelData.glyph
            color: modelData.charging || modelData.low ? modelData.color : cc.host.colorText
            fontFamily: cc.host.fontFamily
            pixelSize: 15
          }
          Text {
            anchors.left: devGlyph.right
            anchors.leftMargin: 8
            anchors.right: devPct.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            text: modelData.name
            elide: Text.ElideRight
            color: cc.host.colorText
            font.family: cc.host.uiFont
            font.pixelSize: 12
          }
          Text {
            id: devPct
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: (modelData.charging ? "󱐋 " : "") + Math.round(modelData.percent * 100) + " %"
            color: modelData.charging || modelData.low ? modelData.color : cc.host.colorMuted
            font.family: cc.host.uiFont
            font.pixelSize: 11
            font.features: { "tnum": 1 }
          }
        }
      }
    }

    // ---------------------------------------------------------------- apps
    // Mail (unread count as a badge), then the system tray.
    Flow {
      id: tray
      width: parent.width
      spacing: 6
      visible: cc.host.mailAvailable || trayRepeater.count > 0
      IconButton {
        visible: cc.host.mailAvailable
        size: 32
        glyph: "󰇮"
        badge: cc.host.mailUnread
        onActivated: { cc.closeRequested(); cc.host.openMail() }
      }
      Repeater {
        id: trayRepeater
        model: SystemTray.items.values.filter(function(item) { return item.status !== Status.Passive })
        delegate: Item {
          id: trayItem
          required property var modelData
          width: 32; height: 32
          Rectangle {
            anchors.fill: parent
            radius: 10
            color: trayMouse.containsMouse ? cc.host.withAlpha(cc.host.colorText, 0.1) : "transparent"
          }
          IconImage {
            anchors.centerIn: parent
            implicitSize: 18
            source: String(trayItem.modelData.icon || "")
          }
          MouseArea {
            id: trayMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
            cursorShape: Qt.PointingHandCursor
            onClicked: function(mouse) {
              var item = trayItem.modelData
              if (mouse.button === Qt.MiddleButton) { item.secondaryActivate(); return }
              if (mouse.button === Qt.RightButton || item.onlyMenu) {
                if (item.hasMenu) cc.openTrayMenu(item)
                return
              }
              item.activate()
            }
          }
        }
      }
    }

    // Menu of a tray item, drawn here: item.display() needs a platform menu, which
    // Quickshell refuses because Omarchy's shell root has no `UseQApplication` pragma.
    // Submenus drill down in place (same approach as Omarchy's bar tray).
    Column {
      id: trayMenuView
      width: parent.width
      visible: cc.trayMenuItem !== null
      spacing: 0

      Item {
        visible: cc.trayMenuStack.length > 0
        width: parent.width
        height: visible ? 28 : 0
        Rectangle {
          anchors.fill: parent
          radius: 8
          color: backMouse.containsMouse ? cc.host.withAlpha(cc.host.colorText, 0.1) : "transparent"
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          x: 8
          width: parent.width - 16
          text: "‹  " + (cc.trayMenuStack.length > 0 ? cc.trayMenuStack[cc.trayMenuStack.length - 1].title : "")
          textFormat: Text.PlainText
          elide: Text.ElideRight
          color: cc.host.colorText
          font.family: cc.host.uiFont
          font.pixelSize: 12
        }
        MouseArea {
          id: backMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: cc.leaveTraySubmenu()
        }
      }

      Flickable {
        width: parent.width
        height: Math.min(trayMenuRows.implicitHeight, 320)
        contentHeight: trayMenuRows.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: trayMenuRows
          width: parent.width
          Repeater {
            model: cc.trayMenuStack.length > 0
              ? cc.trayMenuStack[cc.trayMenuStack.length - 1].opener.children
              : trayMenuOpener.children
            delegate: Item {
              id: row
              required property var modelData
              readonly property bool separator: modelData.isSeparator
              width: trayMenuRows.width
              height: separator ? 9 : 28
              opacity: modelData.enabled ? 1 : 0.45

              Rectangle {
                visible: row.separator
                anchors.verticalCenter: parent.verticalCenter
                x: 8; width: parent.width - 16; height: 1
                color: cc.host.withAlpha(cc.host.colorText, 0.12)
              }
              Rectangle {
                visible: !row.separator
                anchors.fill: parent
                radius: 8
                color: rowMouse.containsMouse && row.modelData.enabled ? cc.host.withAlpha(cc.host.colorText, 0.1) : "transparent"
              }
              Text {
                id: check
                visible: !row.separator && row.modelData.buttonType !== QsMenuButtonType.None
                anchors.verticalCenter: parent.verticalCenter
                x: 6; width: 14
                horizontalAlignment: Text.AlignHCenter
                text: row.modelData.checkState === Qt.Checked ? "✓" : ""
                color: cc.host.colorText
                font.family: cc.host.uiFont
                font.pixelSize: 12
              }
              IconImage {
                id: rowIcon
                visible: !row.separator && String(row.modelData.icon || "") !== ""
                anchors.verticalCenter: parent.verticalCenter
                x: 24
                implicitSize: 16
                source: String(row.modelData.icon || "")
              }
              Text {
                visible: !row.separator
                anchors.verticalCenter: parent.verticalCenter
                x: rowIcon.visible ? 46 : 24
                width: parent.width - x - 24
                text: String(row.modelData.text || "")
                textFormat: Text.PlainText
                elide: Text.ElideRight
                color: cc.host.colorText
                font.family: cc.host.uiFont
                font.pixelSize: 12
              }
              Text {
                visible: !row.separator && row.modelData.hasChildren
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right
                anchors.rightMargin: 10
                text: "›"
                color: cc.host.colorMuted
                font.family: cc.host.uiFont
                font.pixelSize: 12
              }
              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: !row.separator && row.modelData.enabled
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                  if (row.modelData.hasChildren) {
                    cc.enterTraySubmenu(row.modelData, String(row.modelData.text || ""))
                  } else {
                    row.modelData.triggered()
                    cc.closeTrayMenu()
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
