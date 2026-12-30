// One island per screen. Adapted in part from Island
// (https://github.com/Guilhermerisu/island), MIT License,
// Copyright (c) 2026 Guilherme Pimenta. See ../LICENSE-island.
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Widgets
import QtQuick.Shapes

PanelWindow {
  id: window
  required property var host
  // Full-screen, transparent window that reserves no room: without these
  // three lines, it covers the screens in white and goes under the bar.
  color: "transparent"
  surfaceFormat.opaque: false
  exclusionMode: ExclusionMode.Ignore

  readonly property string screenName: screen ? String(screen.name) : ""
  readonly property bool focusedScreen: host.focusedScreen === screenName
  readonly property int offset: host.workspaceOffset(screenName)
  // At rest, the workspaces alone (Island.qml, lineOnly): the island comes only for a view or an OSD.
  readonly property bool lineOnly: host.lineOnly(screenName)
  readonly property bool covered: host.barHidden || host.fullscreenScreens[screenName] === true

  // "rest", "player" or "controls"; per screen.
  property string view: "rest"
  readonly property bool playerOpen: view === "player"
  readonly property bool controlsOpen: view === "controls"
  readonly property bool notificationsOpen: view === "notifications"
  readonly property bool launcherOpen: view === "launcher"
  readonly property bool menuOpen: view === "menu"
  readonly property bool wifiOpen: view === "wifi"
  readonly property bool bluetoothOpen: view === "bluetooth"
  readonly property bool audioOpen: view === "audio"
  readonly property bool vpnOpen: view === "vpn"
  readonly property bool tailscaleOpen: view === "tailscale"
  readonly property bool askOpen: view === "ask"
  readonly property bool usageOpen: view === "usage"
  readonly property bool settingsOpen: view === "settings"
  // Control-center modules grown inside the island (level 2).
  readonly property bool moduleOpen: wifiOpen || bluetoothOpen || audioOpen || vpnOpen || tailscaleOpen || settingsOpen
  readonly property bool surfaceOpen: playerOpen || controlsOpen || notificationsOpen || launcherOpen || menuOpen || moduleOpen || askOpen || usageOpen
  readonly property bool restPill: !surfaceOpen
  // A bar OSD (volume, brightness), when this screen is one that shows it: the resting island turns into it for a moment.
  readonly property var osd: host.bandeau.osd
  readonly property bool osdIn: restPill && host.bandeau.osdOpen && !!osd.hasProgress && host.bandeau.showsOn(host.bandeau.osdKind, screenName)

  Connections {
    target: window.host
    function onCloseAll() { window.view = "rest" }
    function onOpenPlayerOn(name) { if (name === window.screenName && window.host.player) window.view = "player" }
    function onToggleControlsOn(name) { if (name === window.screenName) window.view = window.controlsOpen ? "rest" : "controls" }
    function onOpenModuleOn(name, module) { if (name === window.screenName) window.view = window.view === module ? "rest" : module }
    function onToggleMenuOn(name) { if (name === window.screenName) window.view = window.menuOpen ? "rest" : "menu" }
    function onOpenAskOn(name, text, sendNow) {
      if (name !== window.screenName) return
      // New conversation first, view afterwards: otherwise the view shows for a
      // moment the old current conversation and marks it 'read' (a pinned
      // answer lost its 'Answer ready').
      askView.start(text, sendNow)
      window.view = "ask"
    }
    function onToggleLauncherOn(name) { if (name === window.screenName) window.view = window.launcherOpen ? "rest" : "launcher" }
    function onOpenLauncherExtOn(name, ext) {
      if (name !== window.screenName) return
      window.view = "launcher"
      // After the launcher's reset when it opens.
      Qt.callLater(function() { launcherView.enterExtension(ext) })
    }
    function onToggleNotificationsOn(name) { if (name === window.screenName) window.view = window.notificationsOpen ? "rest" : "notifications" }
  }

  // 'Advanced settings…' of a module: Omarchy's own panel, under the island.
  function openNative(id) {
    view = "rest"
    host.toggleNativePanel(id, screenName)
  }

  // Tell the notification service where this island ends and what is open.
  readonly property real reportedBottom: island.y + island.targetHeight
  function report() { host.reportState(screenName, view, Math.max(lineOnly ? 0 : host.restTop + host.restHeight, reportedBottom)) }
  onViewChanged: report()
  onReportedBottomChanged: report()
  onLineOnlyChanged: report()
  Component.onCompleted: {
    report()
    host.reportEdge(screenName, edge)
  }

  // Bottom edge of the island as it is drawn (spring included): the banner's stack
  // (notifications, OSD, dictated text) sits just below and follows it frame by frame.
  readonly property real edge: island.y + island.height
  onEdgeChanged: host.reportEdge(screenName, edge)

  // The whole screen, transparent: usually only the bubble takes the mouse
  // (mask), but a view with exclusive keyboard captures the whole screen (see catcher).
  anchors { top: true; bottom: true; left: true; right: true }
  WlrLayershell.namespace: "poste-island"
  // Overlay, above the dim (Top) whatever order the two surfaces mapped in.
  WlrLayershell.layer: WlrLayer.Overlay
  // The launcher needs the keyboard the moment it opens (a mapped surface
  // switched to OnDemand isn't focused by Hyprland), so it takes it exclusively.
  // Exclusive only at opening (the time for Hyprland to give the keyboard),
  // then 'on demand' under the focus grab: it keeps the keyboard on the island
  // and closes on an outside click on any screen (exclusive blocks
  // clicks everywhere and disables the grab).
  WlrLayershell.keyboardFocus: (exclusiveOpen && !focusGrab.armed) || (besideOpened && !besideGrab.armed) ? WlrKeyboardFocus.Exclusive
    : surfaceOpen || besideOpened ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
  // Views with exclusive keyboard (to type right at opening): Hyprland then
  // gives the mouse to no other surface, neither window nor veil, and does not
  // report the outside click to the focus grab. The island therefore captures
  // the whole screen itself, and a click outside the bubble closes it.
  readonly property bool exclusiveOpen: launcherOpen || menuOpen || moduleOpen || controlsOpen || askOpen || usageOpen
  readonly property bool dimWanted: surfaceOpen
  // Mouse areas: the island and the activity strip; plus the unfolded card
  // when an activity is unfolded.
  // Mouse areas: the island, the two activity strips and their unfolded card
  // (an empty element when nothing is unfolded).
  Region {
    id: islandRegion
    item: island
    Region { item: besideLeft }
    Region { item: besideClock }
    Region { item: besideEdge }
    Region { item: capture }
    Region { item: topLine }
    Region { item: bottomLine }
    Region { x: capture.x + recCard.x; y: capture.y + recCard.y; width: recCard.visible ? recCard.width : 0; height: recCard.visible ? recCard.height : 0 }
    Region { x: besideClock.cardRect.x; y: besideClock.cardRect.y; width: besideClock.cardRect.width; height: besideClock.cardRect.height }
    Region { x: besideEdge.cardRect.x; y: besideEdge.cardRect.y; width: besideEdge.cardRect.width; height: besideEdge.cardRect.height }
    Region { x: besideLeft.cardRect.x; y: besideLeft.cardRect.y; width: besideLeft.cardRect.width; height: besideLeft.cardRect.height }
  }
  Region { id: screenRegion; item: catcher }
  mask: exclusiveOpen ? screenRegion : islandRegion
  MouseArea {
    id: catcher
    anchors.fill: parent
    z: -1
    enabled: window.exclusiveOpen
    acceptedButtons: Qt.AllButtons
    onPressed: window.view = "rest"
  }

  // Click elsewhere, on any screen: the island closes.
  HyprlandFocusGrab {
    id: focusGrab
    windows: [window]
    property bool armed: false
    active: window.surfaceOpen && armed
    onCleared: window.view = "rest"
  }
  Timer {
    interval: 120
    running: window.surfaceOpen
    onTriggered: focusGrab.armed = true
  }
  onSurfaceOpenChanged: if (!surfaceOpen) focusGrab.armed = false
  // A bubble's card opened by a click (music, battery…): a click elsewhere, on any screen, closes it.
  readonly property bool stripCardPinned: besideLeft.cardPinned || besideClock.cardPinned || besideEdge.cardPinned
  HyprlandFocusGrab {
    windows: [window]
    active: window.stripCardPinned && !window.surfaceOpen && !window.besideOpened
    onCleared: { besideClock.closeCard(); besideEdge.closeCard(); besideLeft.closeCard() }
  }

  // A card opened beside the clock (slot 'beside'): the keyboard, then a click elsewhere closes it.
  HyprlandFocusGrab {
    id: besideGrab
    windows: [window]
    property bool armed: false
    active: window.besideOpened && armed
    onCleared: { window.closeBeside(); besideLeft.closeCard(); besideClock.closeCard(); besideEdge.closeCard() }
  }
  Timer { interval: 120; running: window.besideOpened; onTriggered: besideGrab.armed = true }

  // The bar, behind everything (Island.qml, bar).
  Rectangle {
    id: bar
    visible: window.host.bar && !window.lineOnly && y > -height
    y: window.covered ? -height : 0
    width: parent.width
    height: window.host.restHeight
    color: window.host.barColor
    Behavior on y { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutCubic } }
    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: window.host.withAlpha(window.host.colorText, 0.07) }
  }

  // Screen recording (OBS): a
  // separate pill, just to the left of the island, within the height of the bar (does not
  // overflow onto the windows). The lasting states (music, battery)
  // come after it, further left. Hover over the OBS part: its card.
  Item {
    id: capture
    readonly property bool rec: !!window.host.obs && window.host.obs.active
    readonly property bool shown: rec && !window.surfaceOpen && !island.tucked && !window.lineOnly
    readonly property real overlap: 0
    x: island.x - width - (shown ? 26 : 0)
    y: island.y + window.host.pillTop
    height: window.host.pillHeight
    width: shown ? captureRow.implicitWidth + 26 : 0
    opacity: shown ? 1 : 0
    scale: shown ? 1 : 0.6
    Behavior on opacity { NumberAnimation { duration: 200 } }
    Behavior on scale { NumberAnimation { duration: 380 * window.host.motionScale; easing.type: Easing.OutBack; easing.overshoot: 1.4 } }
    Behavior on width { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
    visible: opacity > 0.01

    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: window.host.bar ? "transparent" : window.host.pillColor
      border.width: window.host.bar ? 0 : 1
      border.color: window.host.withAlpha(window.host.colorText, 0.07)
    }
    Row {
      id: captureRow
      x: 13
      anchors.verticalCenter: parent.verticalCenter
      spacing: 10
      opacity: capture.shown ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: 180 } }
      Row {
        id: recPart
        anchors.verticalCenter: parent.verticalCenter
        visible: capture.rec
        spacing: 7
        Rectangle {
          id: capDot
          anchors.verticalCenter: parent.verticalCenter
          width: 9; height: 9; radius: 4.5
          color: window.host.obs && window.host.obs.paused ? "#ffd60a" : "#ff453a"
          SequentialAnimation on opacity {
            running: capture.rec && !(window.host.obs && window.host.obs.paused)
            loops: Animation.Infinite
            onRunningChanged: if (!running) capDot.opacity = 1
            NumberAnimation { to: 0.3; duration: 650; easing.type: Easing.InOutSine }
            NumberAnimation { to: 1; duration: 650; easing.type: Easing.InOutSine }
          }
        }
        Text {
          anchors.verticalCenter: parent.verticalCenter
          text: !window.host.obs ? "" : window.host.obs.recording
            ? (window.host.obs.paused ? "Paused" : window.host.formatLeft(window.host.obs.recordElapsed))
            : "LIVE " + window.host.formatLeft(window.host.obs.streamElapsed)
          color: window.host.obs && window.host.obs.paused ? "#ffd60a" : "#ff453a"
          font.family: window.host.uiFont
          font.pixelSize: 13
          font.weight: Font.DemiBold
          font.features: { "tnum": 1 }
        }
      }
    }
    // OBS card on hover (for a moment) of the pill; stays as long as the
    // mouse is on the pill or the card.
    HoverHandler { id: captureHover }
    property bool cardOpen: false
    Timer { interval: 320; running: captureHover.hovered && capture.rec && !capture.cardOpen; onTriggered: capture.cardOpen = true }
    Timer { interval: 380; running: capture.cardOpen && !captureHover.hovered && !recCard.hovered; onTriggered: capture.cardOpen = false }
    onRecChanged: if (!rec) cardOpen = false
    ActivityCard {
      id: recCard
      host: window.host
      activity: ({ kind: "obs" })
      x: Math.max(-capture.x + 8, (capture.width - width) / 2)
      y: capture.height + window.host.cardGap
      readonly property bool shownNow: capture.cardOpen && capture.shown
      shown: shownNow
      onDone: capture.cardOpen = false
    }
  }

  // The workspaces alone, against an edge of the screen.
  component EdgeLine: Item {
    id: edgeLine
    required property string edge
    property bool shown: false
    x: (parent.width - width) / 2
    y: edge === "bottom" ? parent.height - height : 0
    width: shown ? workspaces.implicitWidth : 0
    height: shown ? workspaces.height : 0
    WorkspaceLine {
      id: workspaces
      anchors.horizontalCenter: parent.horizontalCenter
      edge: edgeLine.edge
      host: window.host
      screenName: window.screenName
      offset: window.offset
      opacity: edgeLine.shown ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
    }
  }
  EdgeLine { id: topLine; edge: "top"; shown: window.lineOnly && !window.host.workspacesBelow && island.tucked && !window.covered }
  EdgeLine { id: bottomLine; edge: "bottom"; shown: window.host.workspacesBelow && !window.surfaceOpen && !window.covered }

  Rectangle {
    id: island
    x: (parent.width - width) / 2
    // Hidden (slid up) when the bar is toggled off, or over a fullscreen
    // window on this screen, unless a view is open.
    readonly property bool tucked: window.restPill && (window.covered || (window.lineOnly && !window.osdIn))
    y: tucked ? -height - 12 : window.host.restTop
    opacity: tucked ? 0 : 1
    Behavior on opacity { NumberAnimation { duration: 260 * window.host.motionScale; easing.type: Easing.OutCubic } }
    Behavior on y { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutCubic } }

    readonly property real targetWidth: window.menuOpen ? 520
      : window.askOpen ? 620
      : window.settingsOpen ? 690
      : window.usageOpen ? 600
      : window.launcherOpen ? 580
      : window.notificationsOpen ? 440
      : window.controlsOpen ? 400
      : window.wifiOpen || window.bluetoothOpen || window.vpnOpen || window.tailscaleOpen ? 400
      : window.audioOpen ? 420
      : window.playerOpen ? 420
      : window.osdIn ? osdRow.implicitWidth + 36
      : Math.max(restRow.implicitWidth + 60, window.host.workspacesBelow ? 0 : workspaceLine.implicitWidth + 48, window.host.workspacesBelow ? 130 : 150)
    // 16 px above the launcher, 12 px below its footer.
    readonly property real targetHeight: window.menuOpen ? menuView.implicitHeight + 32
      : window.askOpen ? askView.implicitHeight + 16
      : window.usageOpen ? usageView.implicitHeight + 32
      : window.launcherOpen ? launcherView.implicitHeight + 16
      : window.notificationsOpen ? notificationList.implicitHeight + 36
      : window.controlsOpen ? controlCenter.implicitHeight + 40
      : window.wifiOpen ? wifiView.implicitHeight + 36
      : window.bluetoothOpen ? bluetoothView.implicitHeight + 36
      : window.audioOpen ? audioView.implicitHeight + 36
      : window.vpnOpen ? vpnView.implicitHeight + 36
      : window.tailscaleOpen ? tailscaleView.implicitHeight + 36
      : window.settingsOpen ? settingsView.implicitHeight + 32
      : window.playerOpen ? playerView.implicitHeight + 44
      : window.host.restHeight

    readonly property real springStiffness: 6.5 / window.host.motionScale
    property real springWidth: targetWidth
    property real springHeight: targetHeight
    Behavior on springWidth { SpringAnimation { spring: island.springStiffness; damping: 0.4; mass: 1; epsilon: 0.2 } }
    Behavior on springHeight { SpringAnimation { spring: island.springStiffness; damping: 0.4; mass: 1; epsilon: 0.2 } }
    width: Math.max(40, springWidth)
    height: Math.max(26, springHeight)

    property real radiusCap: window.surfaceOpen ? 28 : 36
    Behavior on radiusCap { NumberAnimation { duration: 390 * window.host.motionScale; easing.type: Easing.OutQuint } }
    // Stuck to the top of the screen: square on top, round below; two concave
    // ears (islandEars below) join it to the edge.
    radius: Math.min(height / 2, radiusCap)
    topLeftRadius: 0
    topRightRadius: 0

    // Tinted glass where the machine blurs (Island.qml, glass): see-through at rest, near opaque under the pointer or unfolded.
    // Only the hover fades (hoverGlass); opening a view makes it dense at once, so the island
    // still visibly grows into the view instead of fading in as a see-through shape.
    property real hoverGlass: hover.hovered ? 1 : 0
    Behavior on hoverGlass { NumberAnimation { duration: 350 * window.host.motionScale; easing.type: Easing.InOutQuad } }
    color: !window.host.glass || window.host.bar ? window.host.colorIsland
      : window.host.withAlpha(window.host.glassBase, window.restPill
          ? window.host.glassRestAlpha + (window.host.glassActiveAlpha - window.host.glassRestAlpha) * hoverGlass
          : window.host.glassActiveAlpha)
    clip: true

    HoverHandler { id: hover }

    // At rest, a click anywhere on the island opens the control center (the
    // workspace ticks, above, keep theirs).
    MouseArea {
      anchors.fill: parent
      enabled: window.restPill
      cursorShape: Qt.PointingHandCursor
      onClicked: window.view = "controls"
    }

    // ---------------------------------------------------------------- rest
    Row {
      id: restRow
      // Pinned to the resting strip (not the island's center) and faded out
      // in every unfolded view, so it never shows through a panel.
      anchors.horizontalCenter: parent.horizontalCenter
      // A little above the middle when the workspace line runs under it.
      y: (window.host.restHeight - height) / 2 - (window.host.workspacesBelow ? 0 : 1)
      spacing: 14
      opacity: window.restPill && !window.osdIn && !window.lineOnly ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: window.restPill && !window.osdIn ? 220 * window.host.motionScale : 90; easing.type: Easing.InOutQuad } }

      Row {
        anchors.verticalCenter: parent.verticalCenter
        spacing: 5
      // Only while a VPN tunnel is up.
      Glyph {
        anchors.verticalCenter: parent.verticalCenter
        visible: window.host.vpnConnected
        glyph: "󰌾"
        color: window.host.withAlpha(window.host.colorText, 0.55)
        fontFamily: window.host.fontFamily
        pixelSize: 12
      }
      Text {
        id: clockLabel
        anchors.verticalCenter: parent.verticalCenter
        MouseArea {
          anchors.fill: parent
          anchors.margins: -6
          cursorShape: Qt.PointingHandCursor
          onClicked: window.view = "controls"
        }
        text: Qt.formatDateTime(window.host.clockDate, "HH:mm")
        color: window.host.colorText
        font.family: window.host.uiFont
        font.pixelSize: 15
        font.weight: Font.DemiBold
        font.features: { "tnum": 1, "case": 1 }
        font.letterSpacing: -0.3
      }
      }

      // OBS: pill on the left (capture). Music and other
      // activities: on either side of the island (ActivityStrip.qml).
    }

    // The bar OSD (volume, brightness) in place of the clock: the icon in the accent, the bar, the value.
    Row {
      id: osdRow
      anchors.horizontalCenter: parent.horizontalCenter
      y: (window.host.restHeight - height) / 2
      height: window.host.restHeight
      spacing: 12
      opacity: window.osdIn ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: window.osdIn ? 200 : 140; easing.type: Easing.InOutQuad } }
      Glyph {
        anchors.verticalCenter: parent.verticalCenter
        glyph: window.osd.icon || ""
        color: window.host.colorAccent
        pixelSize: 16
        fontFamily: window.host.fontFamily
      }
      Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: 120; height: 5; radius: 2.5
        color: window.host.withAlpha(window.host.colorText, 0.14)
        Rectangle {
          height: parent.height
          radius: parent.radius
          width: parent.width * (window.osd.maxValue > 0 ? Math.min(1, window.osd.value / window.osd.maxValue) : 0)
          color: window.osd.dim ? window.host.colorMuted : window.host.colorAccent
          Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        }
      }
      Text {
        anchors.verticalCenter: parent.verticalCenter
        width: 34
        horizontalAlignment: Text.AlignRight
        text: window.osd.message || ""
        color: window.host.colorText
        font.family: window.host.uiFont
        font.pixelSize: 13
        font.weight: Font.DemiBold
        font.features: { "tnum": 1 }
      }
    }

    // The workspaces, a thin line along the bottom of the resting island, clear of the clock.
    WorkspaceLine {
      id: workspaceLine
      anchors.horizontalCenter: parent.horizontalCenter
      // Stuck to the bottom edge of the island.
      y: window.host.restHeight - height
      host: window.host
      screenName: window.screenName
      offset: window.offset
      opacity: restRow.opacity
      visible: restRow.visible && !window.host.workspacesBelow
    }

    // ---------------------------------------------------------------- controls
    ControlCenter {
      id: controlCenter
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 20
      host: window.host
      screenName: window.screenName
      active: window.controlsOpen
      trayMenu: trayMenuLayer
      opacity: window.controlsOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.controlsOpen || window.moduleOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      // Slides out to the left while a module (Wi-Fi) grows in its place.
      transform: Translate {
        x: window.moduleOpen ? -40 : 0
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onCloseRequested: window.view = "rest"
      onModuleRequested: function(name) { window.view = name }
    }

    // ---------------------------------------------------------------- modules (from the control center)
    // Each view is clipped to the island while it morphs, so nothing hangs
    // out of the shape during the spring.
    WifiView {
      id: wifiView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 36)
      clip: true
      maxListHeight: (window.screen ? window.screen.height * 0.45 : 360)
      host: window.host
      active: window.wifiOpen
      opacity: window.wifiOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.wifiOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
      onAdvancedRequested: window.openNative("omarchy.network")
    }
    BluetoothView {
      id: bluetoothView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 36)
      clip: true
      maxListHeight: (window.screen ? window.screen.height * 0.45 : 360)
      host: window.host
      active: window.bluetoothOpen
      opacity: window.bluetoothOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.bluetoothOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
      onAdvancedRequested: window.openNative("omarchy.bluetooth")
    }
    AudioView {
      id: audioView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 36)
      clip: true
      maxListHeight: (window.screen ? window.screen.height * 0.5 : 420)
      host: window.host
      active: window.audioOpen
      opacity: window.audioOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.audioOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
      onAdvancedRequested: window.openNative("omarchy.audio")
    }
    VpnView {
      id: vpnView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 36)
      clip: true
      maxListHeight: (window.screen ? window.screen.height * 0.35 : 300)
      host: window.host
      active: window.vpnOpen
      opacity: window.vpnOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.vpnOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
      onAdvancedRequested: window.openNative(window.host.vpnId)
    }
    TailscaleView {
      id: tailscaleView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 36)
      clip: true
      maxListHeight: (window.screen ? window.screen.height * 0.35 : 300)
      host: window.host
      active: window.tailscaleOpen
      opacity: window.tailscaleOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.tailscaleOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
      onCloseRequested: window.view = "rest"
      onAdvancedRequested: window.openNative(window.host.tsId)
    }

    SettingsView {
      id: settingsView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      height: Math.max(0, island.height - 32)
      clip: true
      pageHeight: Math.min(420, (window.screen ? window.screen.height * 0.62 : 600) - 90)
      host: window.host
      active: window.settingsOpen
      opacity: window.settingsOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 90 : 200 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transform: Translate {
        x: window.settingsOpen ? 0 : 40
        Behavior on x { NumberAnimation { duration: 300 * window.host.motionScale; easing.type: Easing.OutQuint } }
      }
      onBackRequested: window.view = "controls"
    }

    // ---------------------------------------------------------------- Omarchy menu
    MenuView {
      id: menuView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 16
      height: implicitHeight
      maxHeight: (window.screen ? window.screen.height * 0.62 : 600) - 32
      host: window.host
      active: window.menuOpen
      opacity: window.menuOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.menuOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
      onOpenLauncher: window.view = "launcher"
    }

    // ---------------------------------------------------------------- launcher
    Launcher {
      id: launcherView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 16
      height: implicitHeight
      // ~62 % of the screen height, minus the island's top offset and padding.
      maxHeight: (window.screen ? window.screen.height * 0.62 : 600) - 16
      host: window.host
      active: window.launcherOpen
      opacity: window.launcherOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.launcherOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
    }

    // ---------------------------------------------------------------- ask (IA)
    AskView {
      id: askView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 16
      height: implicitHeight
      maxHeight: (window.screen ? window.screen.height * 0.7 : 640) - 16
      host: window.host
      active: window.askOpen
      opacity: window.askOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.askOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
    }

    // ---------------------------------------------------------------- usage (Claude Code)
    UsageView {
      id: usageView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 16
      height: implicitHeight
      maxHeight: (window.screen ? window.screen.height * 0.75 : 700) - 32
      host: window.host
      active: window.usageOpen
      opacity: window.usageOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.usageOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
    }

    // ---------------------------------------------------------------- notifications
    // Every notification, opened from the control center (or its shortcut).
    NotificationList {
      id: notificationList
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 18
      host: window.host
      active: window.notificationsOpen
      opacity: window.notificationsOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.notificationsOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
    }

    // ---------------------------------------------------------------- player
    PlayerView {
      id: playerView
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: 22
      host: window.host
      active: window.playerOpen
      opacity: window.playerOpen ? 1 : 0
      visible: opacity > 0.01
      Behavior on opacity { NumberAnimation { duration: opacity > 0.5 ? 70 : 180 * window.host.motionScale; easing.type: Easing.InOutQuad } }
      transformOrigin: Item.Top
      scale: window.playerOpen ? 1 : 0.96
      Behavior on scale { NumberAnimation { duration: 320 * window.host.motionScale; easing.type: Easing.OutQuint } }
      onCloseRequested: window.view = "rest"
    }
  }

  // Ongoing activities (ActivityStrip.qml), on either side of the island: on the
  // right what works in the background (timers, AI), on the left what lasts
  // (music, battery, the other machine of a work-from-home mode). They fade when the island
  // shows a view.
  // The island's ears: concave corners from the top edge of the screen into its
  // sides, so the island reads as part of the edge. Same color as the island
  // (the glass included: the layer rule blurs them too).
  Repeater {
    id: islandEars
    model: 2
    delegate: Shape {
      required property int index
      readonly property bool isLeft: index === 0
      readonly property real size: 16
      x: isLeft ? island.x - size : island.x + island.width
      y: island.y
      width: size
      height: size
      opacity: island.opacity
      preferredRendererType: Shape.CurveRenderer
      ShapePath {
        strokeWidth: -1
        fillColor: island.color
        // Left ear: the square minus the quarter circle centered at its bottom-left
        // corner; the right ear mirrors it.
        startX: isLeft ? 0 : size; startY: 0
        PathLine { x: isLeft ? size : 0; y: 0 }
        PathLine { x: isLeft ? size : 0; y: size }
        PathArc { x: isLeft ? 0 : size; y: 0; radiusX: size; radiusY: size; direction: isLeft ? PathArc.Counterclockwise : PathArc.Clockwise }
      }
    }
  }

  // What shows left or right of the clock, or at the right edge of the screen (Island.qml, besideNames).
  component BesideRow: Item {
    id: group
    required property string side
    readonly property bool hidden: window.surfaceOpen || island.tucked
    readonly property string line: window.host.besideLine(side, window.screenName)
    readonly property var names: line === "" ? [] : line.split("\n")
    // `opened`: a module's card, or the notifications: they take the keyboard (an answer to write).
    // A module's card, and the card of an activity or of a module that says where it floats
    // (`cardRect`, in its own frame): their rectangle on the screen.
    property bool opened: false
    property var cardStrip: null
    property var cardPlace: null
    readonly property rect cardRect: cardStrip ? Qt.rect(cardStrip.originX + cardStrip.cardRect.x, y + window.host.pillTop + cardStrip.cardRect.y,
      cardStrip.cardRect.width, cardStrip.cardRect.height)
      : cardPlace && cardPlace.view ? Qt.rect(x + cardPlace.x + cardPlace.view.cardRect.x, y + cardPlace.view.cardRect.y,
      cardPlace.view.cardRect.width, cardPlace.view.cardRect.height) : Qt.rect(0, 0, 0, 0)
    readonly property bool cardPinned: !!cardStrip && cardStrip.openPinned
    // The width the modules take, and what is kept for the strips of activities that share the rest.
    property real modulesWidth: 0
    property real stripsWidth: 0
    y: island.y
    width: besideRow.width
    height: besideRow.height
    opacity: hidden ? 0 : 1
    visible: opacity > 0.01
    Behavior on opacity { NumberAnimation { duration: 200 } }
    function each(f) { for (var i = 0; i < places.count; i++) { var it = places.itemAt(i); if (it) f(it) } }
    function refresh() {
      var any = false, w = 0, kept = 0, card = null, floating = null
      each(function(p) {
        if (p.kinds) { kept += p.kept; if (p.view && p.view.cardOpen) { card = p.view; if (p.view.openKey === "notifications") any = true } return }
        if (p.view && p.view.opened === true) { any = true; if (p.view.cardRect !== undefined) floating = p }
        if (p.width > 0) w += p.width + besideRow.spacing
      })
      opened = any
      modulesWidth = w
      stripsWidth = kept
      cardStrip = card
      cardPlace = floating
    }
    function close() { each(function(p) { if (!p.kinds && p.view && p.view.opened === true) p.view.close() }) }
    function closeCard() { each(function(p) { if (p.kinds && p.view && p.view.cardOpen) p.view.close() }) }
    // One card at a time on this side; the mouse passing over a bubble does not take a pinned one's place.
    function cardOpened(view) {
      if (!view || !view.cardOpen) return
      var others = []
      each(function(p) { if (p.kinds && p.view && p.view !== view && p.view.cardOpen) others.push(p.view) })
      if (!view.openPinned && others.some(function(v) { return v.openPinned })) view.close()
      else others.forEach(function(v) { v.close() })
    }
    onHiddenChanged: if (hidden) close()
    Row {
      id: besideRow
      spacing: 10
      Repeater {
        id: places
        model: group.names
        // One place; for a module, the `area` its view is given.
        delegate: Item {
          id: place
          required property string modelData
          readonly property var kinds: window.host.besideKinds[modelData] || null
          readonly property var view: loader.item
          // What the other strips leave to this one: all it shows, up to one short bubble or two.
          readonly property real kept: kinds && view && view.fullWidth > 0 ? Math.min(200, view.fullWidth + besideRow.spacing) : 0
          onKeptChanged: group.refresh()
          readonly property string screenName: window.screenName
          readonly property real rowHeight: window.host.restHeight
          readonly property bool atEdge: group.side === "edge" || (group.side === "left" && !window.host.bar)   // the row grows to the left
          readonly property real room: window.width - 12 - group.x - x
          readonly property real maxHeight: window.height * 0.7
          width: loader.width
          height: kinds ? rowHeight : loader.height
          z: group.cardStrip && group.cardStrip === view ? 1 : 0
          onWidthChanged: group.refresh()
          Component.onCompleted: draw()
          property var service: null
          function draw() {
            if (kinds) { loader.sourceComponent = strip; return }
            var item = window.host.besideItem(modelData)
            if (item === service) return
            service = item
            loader.source = ""
            if (item && item.view) loader.setSource(item.view, { host: window.host, service: item, area: place })
          }
          Loader { id: loader; y: place.kinds ? window.host.pillTop : 0 }
          Component {
            id: strip
            ActivityStrip {
              host: window.host
              kinds: place.kinds
              side: group.side === "left" && !window.host.bar ? "left" : "right"
              originX: group.x + place.x
              screenWidth: window.width
              // Between the clock and the edge, less the modules and what the other strips keep.
              roomRight: Math.max(0, place.kept + (group.side === "left"
                ? window.besideLeftEnd - 8 - (window.host.bar ? window.barMargin : 0) - besideLeft.modulesWidth - besideLeft.stripsWidth
                : window.width - besideClock.x - besideClock.modulesWidth - besideEdge.modulesWidth - 24
                - besideClock.stripsWidth - besideEdge.stripsWidth))
              hidden: group.hidden
              // After the change: closing a strip while it tells it opened is a loop.
              onCardOpenChanged: { if (cardOpen) Qt.callLater(group.cardOpened, this); group.refresh() }
              onOpenConversation: function(c) { askView.resume(c); window.view = "ask" }
              onOpenPlayer: if (window.host.player) window.view = "player"
            }
          }
          // The module was put in place again: its element is another one.
          Connections {
            target: place.kinds ? null : window.host
            function onBesideItemsChanged() { place.draw() }
          }
          Connections {
            target: loader.item
            ignoreUnknownSignals: true
            function onOpenedChanged() { group.refresh() }
          }
        }
        onItemRemoved: Qt.callLater(group.refresh)
      }
    }
  }
  // On a bar what lies at an edge goes up to it: its own padding is inside.
  readonly property int barMargin: 0
  readonly property real besideLeftEnd: capture.visible ? capture.x - 8 : island.x - 24
  BesideRow {
    id: besideLeft
    side: "left"
    x: window.host.bar ? window.barMargin : window.besideLeftEnd - width
  }
  BesideRow {
    id: besideClock
    side: "right"
    // Clear of the island's ears (16 px).
    x: island.x + island.width + 24
  }
  BesideRow {
    id: besideEdge
    side: "edge"
    x: window.width - width - (window.host.bar ? 6 : 12)
  }
  readonly property bool besideOpened: besideLeft.opened || besideClock.opened || besideEdge.opened
  onBesideOpenedChanged: if (!besideOpened) besideGrab.armed = false
  function closeBeside() { besideLeft.close(); besideClock.close(); besideEdge.close() }

  // The menu of a tray item, over everything: the island is only as tall as its panel.
  TrayMenu {
    id: trayMenuLayer
    anchors.fill: parent
    z: 10
    host: window.host
    onClosed: if (window.controlsOpen) controlCenter.forceActiveFocus()
  }
  onControlsOpenChanged: if (!controlsOpen) trayMenuLayer.close()
}
