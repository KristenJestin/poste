// Poste Island: a floating, per-monitor island that replaces the Omarchy bar.
//
// Parts of this plugin (the morphing pill, the sound wave, the media and
// volume pill, the player view) are adapted from Island
// (https://github.com/Guilhermerisu/island), MIT License,
// Copyright (c) 2026 Guilherme Pimenta. See LICENSE-island.
//
// One island per screen shows that screen's workspaces, the clock, and the
// now-playing cover + wave; clicking the music opens a player on that screen.
// What passes (notifications, volume, OSD) is shown in the banner (bandeau/), stacked just under
// the island; only the dictation pill (microphone, wave, dictated text) goes at the bottom of the
// active screen. The island does not transform to show it.
import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import Quickshell.Wayland
import qs.Commons
import "components"
import "components/ModulePlayers.js" as ModulePlayers
import "components/WorkspaceGroups.js" as WorkspaceGroups
import "bandeau"

Item {
  id: root

  // Injected by the shell (see configureBar in shell.qml).
  property var shell: null
  property var manifest: null
  property var pluginRegistry: null
  property var barWidgetRegistry: null
  property var barConfig: ({})
  property string omarchyPath: ""

  // ---------------------------------------------------------------- bar API
  // Other plugins (notification placement, panels) read these off shell.bar.
  // Less tall when it only holds the clock, without the workspace line under it.
  readonly property int restHeight: workspacesBelow ? 32 : 38
  // The pills beside the island: a little lower than it, `pillTop` under the top edge. On a bar, its whole height.
  readonly property int pillHeight: bar ? restHeight : workspacesBelow ? 28 : 32
  readonly property int pillTop: bar ? 0 : workspacesBelow ? 2 : 3
  // 0: the island is stuck to the top edge of the screen (its ears join it there).
  readonly property int restTop: 0
  readonly property int barSize: barHidden ? 0 : restHeight + restTop - 1
  // What a screen shows at rest: "island", or "line", its workspaces alone against the top edge,
  // over the windows. The views open the same way on both. Setting of this machine (settings.json,
  // key "rest", Bandeau.qml): { "others": "line" }, every screen but the main one; an output's name
  // instead of "others" is for that one. "bottom": true, the workspaces against the bottom
  // edge instead, on every screen: under the clock and against the top edge, nothing.
  readonly property var restSettings: Bandeau.section("rest")
  readonly property bool workspacesBelow: restSettings.bottom === true
  // The top of a screen with the whole island as one see-through bar ("bar": true): what shows left
  // and right of the clock lies flat on it, from the edges of the screen, in the color of the text (a
  // color says something: low, recording, late). The clock alone is black, and what it opens; the
  // cards of the rest float under the bar, in its glass or in black ("cards": "black").
  readonly property bool bar: restSettings.bar === true
  readonly property color barColor: glass ? withAlpha("black", 0.34) : colorIsland
  function lineOnly(screenName) {
    var name = String(screenName)
    var set = restSettings[name] || (name === primaryScreenName ? "island" : restSettings.others)
    return set === "line"
  }
  readonly property string position: "top"
  readonly property string fontFamily: "JetBrainsMono Nerd Font"
  readonly property bool vertical: false
  readonly property string home: Quickshell.env("HOME")
  readonly property bool barHidden: barOffFlag.count > 0
  FolderListModel {
    id: barOffFlag
    folder: "file://" + root.home + "/.local/state/omarchy/toggles"
    nameFilters: ["bar-off"]
    showDirs: false
    showHidden: true
  }

  // ---------------------------------------------------------------- poste modules
  // Island pieces provided by the modules (launcher, QML elements): see ModuleRegistry.qml.
  ModuleRegistry { id: moduleRegistry }
  readonly property var modules: moduleRegistry
  // Tiles that programs put in the control center (components/StateTiles.qml).
  StateTiles { id: stateTilesReg; host: root }
  readonly property var stateTiles: stateTilesReg

  // ---------------------------------------------------------------- style
  readonly property color colorIsland: bar ? "black" : Qt.darker(Color.background, 1.9)
  readonly property color colorText: Qt.lighter(Color.foreground, 1.08)
  readonly property color colorMuted: withAlpha(Color.foreground, 0.45)
  readonly property color colorAccent: Color.accent
  readonly property color colorAccentText: luminance(Color.accent) > 0.45 ? "#0b0b0c" : "#ffffff"
  readonly property string uiFont: "Adwaita Sans"
  readonly property real motionScale: 1.2

  function withAlpha(c, a) { return Qt.rgba(c.r, c.g, c.b, a) }
  function luminance(c) { return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b }

  // ---------------------------------------------------------------- clock
  SystemClock { id: clock; precision: SystemClock.Minutes }
  readonly property var clockDate: clock.date

  // ---------------------------------------------------------------- media
  readonly property var media: shell ? shell.firstPartyServiceFor("omarchy.media") : null
  // Every player with a track, without the playerctld proxy that repeats one of them.
  readonly property var mediaPlayers: (media && media.sourcePlayers || []).filter(function(p) {
    var proxy = String(p.dbusName || "").toLowerCase().indexOf("playerctld") !== -1
      || String(p.desktopEntry || "").toLowerCase() === "playerctld"
    return !proxy && String(p.trackTitle || "") !== ""
  })
  readonly property var player: media ? media.activePlayer : null
  // The player view and the music card show every player, in the order they appeared:
  // the cards never swap places when one is paused.
  property var playerOrder: []
  onMediaPlayersChanged: {
    var alive = mediaPlayers.map(function(p) { return media.playerKey(p) })
    var next = playerOrder.filter(function(k) { return alive.indexOf(k) !== -1 })
    alive.forEach(function(k) { if (next.indexOf(k) === -1) next.push(k) })
    if (next.join("\n") !== playerOrder.join("\n")) playerOrder = next
  }
  readonly property var shownPlayers: {
    var keyed = mediaPlayers.map(function(p) { return { p: p, i: playerOrder.indexOf(media.playerKey(p)) } })
    keyed.sort(function(a, b) { return a.i - b.i })
    return keyed.length > 0 ? keyed.map(function(e) { return e.p }) : (player ? [player] : [])
  }
  // Playing players besides the shown one (also right when the shown one is the proxy).
  readonly property int otherPlayingCount: Math.max(0, mediaPlayers.filter(function(p) { return p.isPlaying }).length - (mediaPlaying ? 1 : 0))
  readonly property bool mediaPlaying: !!(player && player.isPlaying)
  readonly property string reportedArt: player && player.trackArtUrl ? String(player.trackArtUrl) : ""
  readonly property string mediaTitle: player ? String(player.trackTitle || "") : ""
  // Some players drop the cover URL between tracks; keep the last one for the
  // same title so the pill doesn't flicker to the placeholder.
  property string keptArt: ""
  property string keptArtTitle: ""
  onReportedArtChanged: if (reportedArt) { keptArt = reportedArt; keptArtTitle = mediaTitle }
  onMediaTitleChanged: if (mediaTitle !== keptArtTitle) { keptArt = reportedArt; keptArtTitle = mediaTitle }
  readonly property string mediaArt: reportedArt || (mediaTitle === keptArtTitle ? keptArt : "")

  ColorQuantizer {
    id: coverColors
    // Local images only: ColorQuantizer cannot load
    // HTTP(S) covers (online players) and then logs the full
    // URL, Subsonic authentication token included. The wave keeps
    // the accent when the cover is remote.
    source: /^(file:|\/)/.test(root.mediaArt) ? root.mediaArt : ""
    depth: 2
    rescaleSize: 64
  }
  // The wave takes the cover's most vivid color, the theme accent otherwise.
  function tintOf(colors) {
    var best = null, bestScore = -1
    colors = colors || []
    for (var i = 0; i < colors.length; i++) {
      var c = colors[i]
      var score = c.hsvSaturation * 0.7 + c.hsvValue * 0.3
      if (score > bestScore) { bestScore = score; best = c }
    }
    if (!best || best.hsvSaturation < 0.12) return colorAccent
    return Qt.hsva(best.hsvHue, Math.min(1, best.hsvSaturation), Math.max(0.75, best.hsvValue), 1)
  }
  readonly property color mediaTint: tintOf(coverColors.colors)
  function actionOf(p, name) { if (media && p) media.runAction(name, false, media.playerKey(p)) }
  // Cover of a player: the shown one keeps its last cover between tracks (mediaArt).
  function artOf(p) { return !p ? "" : p === player ? mediaArt : String(p.trackArtUrl || "") }

  // Player card extras declared by a module (`player` in its island/island.json, see
  // components/ModuleRegistry.qml): the quality line, the heart and the launcher extension of
  // the player whose MPRIS bus name matches. Without such a module, the card stays generic.
  function extrasOf(p) { return ModulePlayers.extras(moduleRegistry.players, p ? String(p.dbusName || "") : "", p ? p.metadata : null) }
  // Brings to the front the window a player's sound comes from (its launcher extension for a player
  // without a window). A browser selects the tab it announces first: its window then bears its title.
  function goToPlayer(p) {
    if (!p) return
    var e = extrasOf(p), app = e.app !== "" ? e.app : String(p.desktopEntry || "")
    if (app === "" && e.launcher !== "") { openLauncherExtOn(focusedScreen, e.launcher); return }
    var tab = browserTabs.isFamily(p) && p.canRaise
    if (tab) p.raise()
    focusPlayerProc.player = p
    focusPlayerProc.app = app
    focusPlayerProc.command = ["sh", "-c", 'sleep "$1"; shift; exec "$@"', "sh", tab ? "0.3" : "0",
      Quickshell.env("HOME") + "/.config/omarchy/plugins/poste.island/bin/poste-focus-player",
      app || String(p.identity || ""), String(p.trackTitle || ""), String((p.metadata || {})["xesam:url"] || "")]
    focusPlayerProc.running = true
  }
  // No window (minimized to the task bar, for example a desktop player):
  // the player is asked to show itself again, otherwise the app is relaunched.
  Process {
    id: focusPlayerProc
    property var player: null
    property string app: ""
    onExited: function(code) {
      if (code !== 3) return
      var entry = app !== "" ? DesktopEntries.heuristicLookup(app) : null
      if (player && player.canRaise) player.raise()
      else if (entry) entry.execute()
    }
  }
  function actionGlyph(extras) { return extras.hasAction ? (extras.actionOn ? "󰋑" : "󰋕") : "" }
  function playerActionOf(p) { var e = extrasOf(p); if (e.hasAction) Quickshell.execDetached(e.like) }

  // ---------------------------------------------------------------- player volume
  // Volume of a player's application: its PipeWire stream(s)
  // (nodes 'Stream/Output/Audio' whose `application.name` matches
  // the MPRIS identity or desktop entry: 'Music', 'Zen'...), otherwise
  // the MPRIS `volume` property if the player handles it, otherwise -1 (nothing to adjust).
  readonly property var pwAllStreams: (Pipewire.nodes ? Pipewire.nodes.values : []).filter(function(n) { return n && n.isStream })
  PwObjectTracker { objects: root.pwAllStreams }

  function streamMatchesPlayer(n, p) {
    if (!n.ready || !n.properties) return false
    var props = n.properties
    if (String(props["media.class"] || "") !== "Stream/Output/Audio") return false
    var names = [String(props["application.name"] || ""), String(props["application.process.binary"] || "")]
    var keys = [String(p.identity || ""), String(p.desktopEntry || "")]
    for (var i = 0; i < names.length; i++) {
      var a = names[i].toLowerCase()
      if (a === "") continue
      for (var j = 0; j < keys.length; j++) {
        var k = keys[j].toLowerCase()
        if (k === "") continue
        if (a === k || (a.length >= 3 && k.indexOf(a) >= 0) || (k.length >= 3 && a.indexOf(k) >= 0)) return true
      }
    }
    return false
  }
  // A browser has one stream per tab (BrowserTabs.qml): its player only gets its own tab's.
  // A stream given for a player stands for itself.
  function streamsOf(p) {
    if (!p) return []
    if (p.isStream) return p.audio ? [p] : []
    return browserTabs.isFamily(p) ? browserTabs.streamsOf(p) : appStreamsOf(p)
  }
  function appStreamsOf(p) {
    return pwAllStreams.filter(function(n) { return n.audio && streamMatchesPlayer(n, p) })
  }
  function mprisVolumeOf(p) { return !!p && !!p.canControl && !!p.volumeSupported }
  function volumeOf(p) {
    var s = streamsOf(p)
    if (s.length > 0) {
      var m = 0
      for (var i = 0; i < s.length; i++) m = Math.max(m, s[i].audio.volume)
      return m
    }
    return mprisVolumeOf(p) ? Number(p.volume) : -1
  }
  function mutedOf(p) {
    var s = streamsOf(p)
    if (s.length > 0) return s.every(function(n) { return n.audio.muted })
    return mprisVolumeOf(p) && Number(p.volume) <= 0
  }
  function setVolumeOf(p, v) {
    v = Math.max(0, Math.min(1, v))
    var s = streamsOf(p)
    if (s.length > 0) {
      for (var i = 0; i < s.length; i++) {
        s[i].audio.volume = v
        // A muted tab can become the one its browser announces: its card has no mute button.
        if (v > 0 && s[i].audio.muted) { s[i].audio.muted = false; browserTabs.forget(s[i]) }
      }
    } else if (mprisVolumeOf(p)) {
      p.volume = v
    }
  }
  // Wheel: 120 units = one notch = 5 % (touchpads accumulate their small steps).
  // Returns true when the level changed.
  property real wheelAccum: 0
  property var wheelTarget: null
  function wheelVolumeOf(p, dy) {
    if (p !== wheelTarget) { wheelTarget = p; wheelAccum = 0 }
    var level = volumeOf(p)
    if (level < 0) { wheelAccum = 0; return false }
    wheelAccum += dy
    var notches = Math.trunc(wheelAccum / 120)
    if (notches === 0) return false
    wheelAccum -= notches * 120
    setVolumeOf(p, Math.round((level + notches * 0.05) * 100) / 100)
    return true
  }

  // Browser tabs that play beside the players: the browser only announces one of its tabs.
  BrowserTabs { id: browserTabsState; host: root; players: root.mediaPlayers }
  readonly property var browserTabs: browserTabsState
  readonly property var playingTabs: browserTabs.tabs
  readonly property bool onlyTabsPlay: !mediaPlaying && otherPlayingCount === 0 && playingTabs.length > 0
  // What else plays than what the pill shows.
  readonly property int otherSoundCount: otherPlayingCount + playingTabs.length - (onlyTabsPlay ? 1 : 0)

  // What the pill shows: the player, or the tab that plays while it is paused.
  readonly property string musicTitle: onlyTabsPlay ? String(browserTabs.titleOf(playingTabs[0]) || "") : player ? String(player.trackTitle || "") : ""
  readonly property var pillSound: onlyTabsPlay ? playingTabs[0] : player
  readonly property real playerVolume: volumeOf(pillSound)
  function wheelPlayerVolume(dy) { if (wheelVolumeOf(pillSound, dy)) playerVolumeHint.restart() }
  // Brief 'NN %' pill after a wheel notch (pill and card).
  readonly property bool playerVolumeHintShown: playerVolumeHint.running
  Timer { id: playerVolumeHint; interval: 1200 }

  // ---------------------------------------------------------------- focus
  // Never the name of a screen that is gone: what opens there would open nowhere (Bandeau.focusedScreen).
  readonly property string focusedScreen: Bandeau.focusedScreen || primaryScreenName
  HyprMonitors { id: hyprMonitors; onAnswered: root.readLock() }
  Binding { target: Bandeau; property: "askedFocus"; value: hyprMonitors.focusedName }

  Component.onCompleted: {
    Bandeau.claimer = root
    lookUpServices()
    lockKnown = true
    blurProc.running = true
    refreshWorkspaces()
    refreshUnread()
  }

  // ---------------------------------------------------------------- workspaces
  // Per-monitor workspaces come from Omarchy (default/hypr/monitor-workspaces.lua):
  // each screen owns a block of ten global ids (1-10, 11-20...) and keeps it
  // across plugs, listed in ~/.local/state/omarchy/monitors/workspaces. The
  // rest of the state comes straight from hyprctl on every workspace/window event.
  property var screenBlocks: ({})
  FileView {
    id: blocksFile
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/monitors/workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.screenBlocks = WorkspaceGroups.parseBlocks(text())
    onLoadFailed: root.screenBlocks = ({})
  }
  // `active` (screen -> shown workspace id) defaults to the current state.
  function workspaceSlot(screenName, active) {
    return WorkspaceGroups.screenBlock(screenBlocks, screenName, (active || activeWorkspaces)[screenName] || -1)
  }
  function workspaceOffset(screenName) {
    return workspaceSlot(screenName) * 10
  }
  // Screen name -> ids of workspaces it holds outside its own 1-10: those of
  // an unplugged screen, which Hyprland parks here until it comes back.
  property var visitingWorkspaces: ({})
  property var activeWorkspaces: ({})
  // Screens whose shown workspace has a fullscreen window: their island hides.
  property var fullscreenScreens: ({})
  property var windowCounts: ({})
  property bool workspacesPending: false
  function refreshWorkspaces() {
    if (workspaceProc.running) { workspacesPending = true; return }
    workspacesPending = false
    workspaceProc.running = true
  }
  Connections {
    target: Hyprland
    function onRawEvent(event) {
      // watchChanges follows the file once it exists; before that (first
      // start), Omarchy writes it when a screen comes or goes.
      if (/^monitor(added|removed)/.test(event.name)) blocksFile.reload()
      if (/workspace|window|monitor|focus|fullscreen/.test(event.name)) root.refreshWorkspaces()
      if (event.name === "configreloaded") blurProc.running = true
    }
  }

  // ---------------------------------------------------------------- glass
  // The island is tinted glass only where the machine blurs (Hyprland's
  // decoration:blur:enabled, read at start and after each config reload; the
  // blur itself, its size and strength, is the machine's, through the layer rule
  // of poste-island in looknfeel.lua). See-through at rest, near opaque under the
  // pointer or unfolded. Without blur the island stays opaque, as before.
  property bool glass: false
  // The glass is the banner's surface (the theme's background a little toward the text, lighter than
  // colorIsland, which is near black and read as opaque even see-through), clear at rest.
  readonly property color glassBase: Bandeau.colorSurface
  readonly property real glassRestAlpha: 0.32
  readonly property real glassActiveAlpha: 0.86
  // The pills beside the island (a little denser than it at rest, for their text) and the cards they unfold.
  readonly property color pillColor: glass ? withAlpha(glassBase, glassRestAlpha + 0.12) : colorIsland
  readonly property real cardAlpha: restSettings.glass >= 0.2 && restSettings.glass <= 1 ? restSettings.glass : 0.75
  // Lighter than the bar: black, even see-through, reads as opaque over a dark window.
  readonly property color cardColor: bar ? (glass && restSettings.cards !== "black" ? withAlpha(Qt.tint(Color.background, withAlpha(Color.foreground, 0.14)), cardAlpha) : colorIsland) : glass ? withAlpha(glassBase, glassActiveAlpha) : colorIsland
  readonly property color cardEdge: withAlpha(colorText, bar ? 0.16 : 0.08)
  // Between what is beside the clock and its card.
  readonly property int cardGap: 8
  Process {
    id: blurProc
    command: ["hyprctl", "-j", "getoption", "decoration:blur:enabled"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var o
        try { o = JSON.parse(text) } catch (e) { root.glass = false; return }
        root.glass = o.bool === true || o.int === 1
      }
    }
  }

  Process {
    id: workspaceProc
    command: ["sh", "-c", "printf '{\"monitors\":'; hyprctl -j monitors; printf ',\"workspaces\":'; hyprctl -j workspaces; printf '}'"]
    onRunningChanged: if (!running && root.workspacesPending) root.refreshWorkspaces()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var state
        try { state = JSON.parse(text) } catch (e) { return }
        var active = {}
        for (var i = 0; i < state.monitors.length; i++)
          active[state.monitors[i].name] = state.monitors[i].activeWorkspace.id
        var counts = {}
        var fullscreenWs = {}
        var visiting = {}
        for (var j = 0; j < state.workspaces.length; j++) {
          var ws = state.workspaces[j]
          counts[ws.id] = ws.windows
          if (ws.hasfullscreen) fullscreenWs[ws.id] = true
          // The new active ids, not root.activeWorkspaces, which is still the old state.
          var own = root.workspaceSlot(ws.monitor, active) * 10
          if (ws.id > 0 && (ws.id <= own || ws.id > own + 10) && (ws.windows > 0 || active[ws.monitor] === ws.id)) {
            if (!visiting[ws.monitor]) visiting[ws.monitor] = []
            visiting[ws.monitor].push(ws.id)
          }
        }
        for (var name in visiting) visiting[name].sort(function(a, b) { return a - b })
        root.visitingWorkspaces = visiting
        var fullscreen = {}
        for (var m in active) if (fullscreenWs[active[m]]) fullscreen[m] = true
        root.activeWorkspaces = active
        root.windowCounts = counts
        root.fullscreenScreens = fullscreen
      }
    }
  }
  function focusWorkspace(id, screenName) {
    Quickshell.execDetached(["hyprctl", "dispatch", WorkspaceGroups.focusExpression(id, workspaceSlot(screenName), screenName)])
  }

  // ---------------------------------------------------------------- native panels
  // The island is shell.bar, so the shell routes summon/hide/toggle of
  // bar-widget panels (omarchy.network/audio/bluetooth, SUPER+CTRL+W/A) here.
  // Those widgets are mounted invisibly in each screen's reserve strip and
  // get this object as their `bar`; the members below are the part of the
  // bar surface they use.
  readonly property string vpnId: "io.github.grichard99.omaproton-vpn"
  readonly property string tsId: "omarchy.tailscale"
  readonly property var nativePanelIds: ["omarchy.network", "omarchy.bluetooth", "omarchy.audio", vpnId, tsId]
  // Widgets that carry their own service (the VPN one connects, notifies,
  // forwards ports) are mounted once, on the middle screen, not per screen.
  readonly property var singleScreenPanelIds: [vpnId, tsId]
  readonly property string primaryScreenName: {
    // Never one another machine took: the menu to take it back would be under its desktop.
    var list = Bandeau.ownScreens.slice().sort(function(a, b) { return a.x - b.x })
    return list.length ? String(list[Math.floor((list.length - 1) / 2)].name) : ""
  }
  // The VPN and Tailscale panels (and their tiles) only where the machine placed them in its bar
  // (shell.json, generated per machine): installed somewhere is not wanted there.
  function nativePanelIdsFor(screenName) {
    return nativePanelIds.filter(function(id) {
      return singleScreenPanelIds.indexOf(id) < 0
        || (String(screenName) === primaryScreenName && barEntrySettings(id).id === id)
    })
  }
  readonly property color foreground: Color.bar.text
  readonly property color barForeground: Color.bar.text
  readonly property color background: Color.bar.background
  readonly property color urgent: Color.urgent
  readonly property bool transparent: false
  readonly property bool foregroundAnimationEnabled: true
  readonly property var layoutConfig: ({})
  property var clickTargets: []
  property var activePopout: null
  function requestPopout(owner) {
    if (activePopout === owner) return
    if (activePopout) {
      if ("closeForPopoutSwitch" in activePopout) activePopout.closeForPopoutSwitch()
      else if ("close" in activePopout) activePopout.close()
    }
    activePopout = owner
  }
  function releasePopout(owner) { if (activePopout === owner) activePopout = null }
  function switchPanelFrom(owner, direction) { return false }
  function targetBelongsToWindow(target, window) { return false }
  function registerClickTarget(target) { }
  function unregisterClickTarget(target) { }
  function showTooltip(target, text) { }
  function hideTooltip(target) { }
  function run(command) { if (command) Util.execDetached(command) }

  property var nativeWidgets: []
  // A native panel's component, compiled by the island from its plugin folder rather than taken
  // from Omarchy's registry: Omarchy only compiles the widgets placed in its bar, and the registry
  // handed to the island can go away when Omarchy reloads its plugins (around a screen lock), which
  // left the panel's tile gone until the island restarted. Built once per id.
  property var panelComponents: ({})
  function panelComponentOf(id) {
    if (id in panelComponents) return panelComponents[id]
    var base = id.indexOf("omarchy.") === 0
      ? (omarchyPath || "/usr/share/omarchy") + "/shell/plugins/panels/" + id.slice(8)
      : Quickshell.env("HOME") + "/.config/omarchy/plugins/" + id
    var url = "file://" + base + "/Panel.qml"
    var comp = Qt.createComponent(url)
    if (comp.status !== Component.Ready) {
      // A plugin that is not installed here is no error.
      var error = comp.errorString()
      if (error.indexOf("No such file") < 0) console.warn("poste.island: panel " + id + ": " + error)
      comp = null
    }
    panelComponents[id] = comp
    return comp
  }
  // A panel mounted again looks for its service again, even after the lookups ran out.
  onNativeWidgetsChanged: { serviceLookups = 0; lookUpServices() }
  // A widget reloaded in the same place (plugin registry read again) replaces the old one.
  function registerNativeWidget(id, screenName, item) {
    nativeWidgets = nativeWidgets.filter(function(w) {
      return w.item !== item && !(w.id === id && w.screen === screenName)
    }).concat([{ id: id, screen: screenName, item: item }])
  }
  function unregisterNativeWidget(item) {
    nativeWidgets = nativeWidgets.filter(function(w) { return w.item !== item })
  }
  function moduleWidgets(id) {
    return nativeWidgets.filter(function(w) { return w.id === id }).map(function(w) { return w.item })
  }
  function nativeWidgetOn(id, screenName) {
    var list = nativeWidgets.filter(function(w) { return w.id === id })
    for (var i = 0; i < list.length; i++) if (list[i].screen === screenName) return list[i].item
    return list.length ? list[0].item : null
  }
  function summonBarWidget(id) {
    var item = nativeWidgetOn(id, focusedScreen)
    if (!item || typeof item.open !== "function") return false
    item.open()
    return true
  }
  function hideBarWidget(id) {
    var items = moduleWidgets(id)
    for (var i = 0; i < items.length; i++) if (items[i].opened) items[i].close()
    return items.length > 0
  }
  function isBarWidgetOpen(id) {
    var items = moduleWidgets(id)
    for (var i = 0; i < items.length; i++) if (items[i].opened === true) return true
    return false
  }
  // A widget's own settings, from its entry in the bar layout (the VPN widget
  // writes them back there through shell.updateEntryInline).
  function barEntrySettings(id) {
    var layout = barConfig && barConfig.layout ? barConfig.layout : {}
    var sections = ["left", "center", "right"]
    for (var s = 0; s < sections.length; s++) {
      var list = layout[sections[s]] || []
      for (var i = 0; i < list.length; i++) if (list[i] && list[i].id === id) return list[i]
    }
    return ({})
  }

  // VPN (OmaProton): its panel keeps the Proton CLI state in a child Service
  // object, found once the widget is mounted. The tile shows once the CLI is
  // installed (or a tunnel is up), the lock only while connected.
  // Read from the list of mounted widgets rather than held by hand: when the
  // middle screen changes (screen unplugged, Navette screens), the new screen's widget can
  // load before the old one is destroyed; the binding follows in every order.
  // The children of a widget (`data`) cannot be watched (no binding may read them): the lookups
  // run when the list of widgets or the middle screen changes and, while a service is still
  // missing, every 5 s for 5 min.
  property int serviceLookups: 0
  Timer {
    interval: 5000
    repeat: true
    running: (!root.vpnService || !root.tsService) && root.serviceLookups < 60
    onTriggered: { root.serviceLookups++; root.lookUpServices() }
  }
  function lookUpServices() {
    vpnService = findVpnService(nativeWidgetOn(vpnId, primaryScreenName))
    tsService = findTsService(nativeWidgetOn(tsId, primaryScreenName))
  }
  onPrimaryScreenNameChanged: lookUpServices()
  property var vpnService: null
  function findVpnService(item) {
    var kids = item && item.data ? item.data : []
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i]
      if (k && "installed" in k && "statusConnected" in k && "connected" in k) return k
    }
    return null
  }
  readonly property bool vpnAvailable: !!vpnService && vpnService.installed === true
  readonly property bool vpnConnected: !!vpnService && vpnService.connected === true

  // Tailscale (Omarchy's own widget): same idea, its Service child holds the
  // CLI state. The tile shows once tailscale is installed.
  property var tsService: null
  function findTsService(item) {
    var kids = item && item.data ? item.data : []
    for (var i = 0; i < kids.length; i++) {
      var k = kids[i]
      if (k && "fileSharing" in k && "peers" in k && "selfIp" in k) return k
    }
    return null
  }
  readonly property bool tsAvailable: !!tsService && tsService.installed === true
  readonly property bool tsConnected: !!tsService && tsService.active === true

  // For the `connections` IPC: where a widget is mounted, and what its service says.
  function serviceState(id, service, on) {
    return {
      mounted: nativeWidgets.filter(function(w) { return w.id === id }).map(function(w) { return w.screen }),
      service: !!service,
      installed: !!service && service.installed === true,
      on: on
    }
  }

  function toggleNativePanel(id, screenName) {
    var item = nativeWidgetOn(id, screenName)
    if (!item) return
    if (item.opened) item.close()
    else item.open()
  }

  // ---------------------------------------------------------------- island edge
  // Each island gives the banner its drawn bottom edge (IslandWindow.qml, `edge`): the banner's
  // stack sits just below, on the same screen.
  function reportEdge(screenName, bottom) { Bandeau.setIslandEdge(screenName, bottom) }
  // The banner, for the islands: a bar OSD (volume, brightness) shows in the island itself.
  readonly property var bandeau: Bandeau

  // ---------------------------------------------------------------- notifications list
  // Unread count and the list both come from the Notification Center
  // plugin's store (its CLI), so "read" and "cleared" mean the same thing as
  // in its own panel. Opening the list marks everything read, and a notification its sender
  // took back (read in the app, poste.notifications/Service.qml) no longer counts as unread.
  readonly property string ncScript: home + "/.config/omarchy/plugins/jankeesvw.notification-center/bin/notification-center"
  readonly property string ncStore: home + "/.local/state/omarchy-notification-center"
  property int unreadCount: 0
  property double seenAt: 0
  // An unread critical notification: the island's dot turns red.
  readonly property bool unreadImportant: {
    for (var i = 0; i < notificationList.length; i++) {
      var n = notificationList[i]
      if (n && Number(n.urgency) === 2 && isUnread(n)) return true
    }
    return false
  }
  property var notificationList: []
  property var readBySender: ({})
  function isUnread(n) { return Number(n.timestamp) > seenAt && !readBySender[String(n.key)] }
  property bool storePending: false
  function refreshStore() {
    if (storeProc.running) { storePending = true; return }
    storePending = false
    storeProc.running = true
  }
  // Kept name for callers.
  function refreshUnread() { refreshStore() }
  Process {
    id: storeProc
    // `list` can print a trailing second array; keep only the first value.
    command: ["sh", "-c", "[ -x \"$1\" ] || exit 0; u=$(\"$1\" unread); s=$(\"$1\" seen); l=$(\"$1\" list 60 | jq -cs '.[0] // []'); r=$(jq -Rsc 'split(\"\\n\") | map(select(length > 0))' \"$2\" 2>/dev/null) || r='[]'; printf '{\"unread\":%s,\"seen\":%s,\"list\":%s,\"read\":%s}' \"$u\" \"$s\" \"$l\" \"${r:-[]}\"", "store", root.ncScript, root.home + "/.local/state/poste/notifications-read-by-sender"]
    onRunningChanged: if (!running && root.storePending) root.refreshStore()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var data
        try { data = JSON.parse(text) } catch (e) { return }
        root.seenAt = Number(data.seen && data.seen.seen) || 0
        var read = {}
        if (Array.isArray(data.read)) data.read.forEach(function(k) { read[String(k)] = true })
        root.readBySender = read
        // Kept: what someone may look back at. Dropped: the low-urgency ones (a screenshot
        // saved, a setting changed), Omarchy's own action toasts and bare notify-send.
        var all = Array.isArray(data.list) ? data.list : []
        root.notificationList = all.filter(function(n) {
          var app = String(n.app || "")
          return Number(n.urgency) !== 0 && app !== "omarchy-action" && app !== "notify-send"
        })
        root.unreadCount = root.notificationList.filter(root.isUnread).length
      }
    }
  }
  FileView { path: root.ncStore + "/archive.jsonl"; watchChanges: true; printErrors: false; onFileChanged: root.refreshStore() }
  FileView { path: root.ncStore + "/seen"; watchChanges: true; printErrors: false; onFileChanged: root.refreshStore() }
  FileView { path: root.ncStore + "/dismissed"; watchChanges: true; printErrors: false; onFileChanged: root.refreshStore() }
  // The store rewrites its files by rename, which a file watch can miss.
  Timer { interval: 4000; running: true; repeat: true; onTriggered: root.refreshStore() }

  function markAllRead() {
    unreadCount = 0
    Quickshell.execDetached(["sh", "-c", "[ -x \"$1\" ] && exec \"$1\" seen \"$(date +%s%3N)\"", "seen", ncScript])
  }
  function removeNotification(key) {
    notificationList = notificationList.filter(function(n) { return n.key !== key })
    var service = Bandeau.notifications
    if (service && typeof service.releaseStored === "function") service.releaseStored(String(key))
    Quickshell.execDetached([ncScript, "remove", String(key)])
  }
  function clearNotifications() {
    notificationList = []
    var service = Bandeau.notifications
    if (service && typeof service.releaseAllStored === "function") service.releaseAllStored()
    Quickshell.execDetached([ncScript, "clear"])
  }
  // Open the picture a notification pointed at; otherwise run what a click on
  // its toast runs, while poste.notifications still holds it open at its sender
  // (a chat app opens the right conversation only that way); otherwise the file
  // its toast opened on click (a Taildrop file: `xdg-open <file>`); otherwise
  // focus the app that sent it. Any other stored command is never run: an old toast's
  // action (restart the shell, install) must not fire again from the list.
  // The Notification Center's archive keeps no command, so it is read back
  // from poste.notifications' own files, named by the same key: the toast
  // while it shows, then the history (its newest ten).
  readonly property string toastStateDir: home + "/.local/state/omarchy/notifications"
  function activateStoredNotification(n) {
    if (!n) return
    if (n.file) { Quickshell.execDetached(["xdg-open", String(n.file)]); return }
    var service = Bandeau.notifications
    if (service && typeof service.invokeStored === "function" && service.invokeStored(String(n.key || ""))) return
    if (!/^[0-9]+-[0-9]+$/.test(String(n.key || ""))) { focusNotificationApp(n); return }
    toastCommandComponent.createObject(root, { note: n }).running = true
  }
  function focusNotificationApp(n) {
    if (n && n.app) Quickshell.execDetached(["omarchy-hyprland-focus-app", String(n.app)])
  }
  // The file a stored toast opened: `xdg-open` and one absolute path (or file://
  // URI), nothing else. Not NotificationLogic.parseExecArgv: importing another
  // plugin's file would take the whole island down if it were missing.
  function openedFileOf(execArgv) {
    var argv
    try { argv = JSON.parse(execArgv) } catch (e) { return "" }
    if (!Array.isArray(argv) || argv.length !== 2 || argv[0] !== "xdg-open") return ""
    var target = typeof argv[1] === "string" ? argv[1] : ""
    if (target.indexOf("file:///") === 0) target = decodeURIComponent(target.slice(7))
    return target.charAt(0) === "/" ? target : ""
  }
  // One reader per click, so two quick clicks never mix their answers: the
  // toast's file first, the history copy when it holds no command. Destroyed
  // once its output is read and the process has ended, whichever comes last.
  Component {
    id: toastCommandComponent
    Process {
      id: reader
      property var note
      property bool handled: false
      command: ["sh", "-c", "for f in \"$1/$2.json\" \"$1/history/$2.json\"; do jq -er 'first(.execArgv | strings | select(length > 0))' \"$f\" 2>/dev/null && exit; done; true",
        "toast", root.toastStateDir, String(note ? note.key : "")]
      onRunningChanged: if (!running && handled) destroy()
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: {
          var file = root.openedFileOf(text.trim())
          if (file) Quickshell.execDetached(["xdg-open", file])
          else root.focusNotificationApp(reader.note)
          reader.handled = true
          if (!reader.running) reader.destroy()
        }
      }
    }
  }
  function relativeTime(ms) {
    var d = (Date.now() - Number(ms || 0)) / 1000
    if (d < 60) return "now"
    if (d < 3600) return Math.floor(d / 60) + " min ago"
    if (d < 86400) return Math.floor(d / 3600) + " h ago"
    if (d < 172800) return "yesterday"
    return Qt.formatDateTime(new Date(Number(ms)), "d MMM")
  }

  // 'dictation' slot: an add-on provides the dictation source (vocaline or voxtype).
  // Contract of the loaded element: read properties `listening` (microphone open),
  // `transcribing` (ending in progress), `level` (current level from 0 to 1;
  // the source updates it at its own pace and smooths it if it is slow), `finals` (frozen text
  // of the dictation) and `partial` (sentence in progress). The microphone, the wave and the text, if any,
  // go in the pill at the bottom of the screen (the banner, bandeau/).
  property var dictationItems: []
  function collectDictations() {
    var list = []
    for (var i = 0; i < dictationLoaders.count; i++) {
      var ld = dictationLoaders.itemAt(i)
      if (ld && ld.item) list.push(ld.item)
    }
    dictationItems = list
  }
  Repeater {
    id: dictationLoaders
    model: moduleRegistry.slots["dictation"] || []
    delegate: Loader {
      required property string modelData
      source: modelData
      onLoaded: root.collectDictations()
    }
    onItemAdded: Qt.callLater(root.collectDictations)
    onItemRemoved: Qt.callLater(root.collectDictations)
  }
  readonly property var dictation: {
    var list = dictationItems
    for (var i = 0; i < list.length; i++) if (list[i].listening || list[i].transcribing) return list[i]
    return null
  }

  // The dictation in progress: the source of the slot that is dictating.
  readonly property bool voxListening: !!dictation && dictation.listening
  readonly property bool voxTranscribing: !!dictation && dictation.transcribing
  // A single wave for all the sources: each only gives its current level, which the
  // banner samples at a fixed rate (bandeau/Bandeau.qml, 'dictation').
  readonly property real voxLevel: dictation && dictation.listening ? Number(dictation.level) || 0 : 0
  readonly property string dictationFinals: dictation ? String(dictation.finals || "") : ""
  readonly property string dictationPartial: dictation ? String(dictation.partial || "") : ""
  // The dictation shows in the banner: the pill at the bottom, with the text in it.
  Binding { target: Bandeau; property: "dictationListening"; value: root.voxListening }
  Binding { target: Bandeau; property: "dictationTranscribing"; value: root.voxTranscribing }
  Binding { target: Bandeau; property: "dictationLevel"; value: root.voxLevel }
  Binding { target: Bandeau; property: "dictationFinals"; value: root.dictationFinals }
  Binding { target: Bandeau; property: "dictationPartial"; value: root.dictationPartial }

  // Dictation sounds (poste-sfx): loop while listening, 'stop' at the end.
  readonly property string sfx: root.home + "/.config/omarchy/plugins/poste.island/bin/poste-sfx"
  // Lock / unlock (Omarchy lock screen, shortcut
  // as well as automatic sleep): 'lock' and 'unlock' sounds. The lock
  // service is not exposed to plugins; like omarchy-hyprland-
  // session-locked, we read 'LOCK' in solitaryBlockedBy of the Hyprland screens.
  // SUPER+L goes through the island (lockNow): immediate sound, then lock. The
  // detection is only used for the automatic lock and the unlock:
  // read again every 60 ms while locked (700 ms otherwise), and at
  // each Hyprland event.
  property bool sessionLocked: false
  property bool lockKnown: false
  property bool lockAnnounced: false
  function lockNow() {
    lockAnnounced = true
    Quickshell.execDetached(["omarchy-system-lock"])
    lockSoundDelay.restart()   // the sound follows the appearance of the lock screen
  }
  Timer { id: lockSoundDelay; interval: 175; onTriggered: Quickshell.execDetached([root.sfx, "lock"]) }
  function readLock() {
    var mons = hyprMonitors.monitors
    var locked = false
    for (var i = 0; i < mons.length; i++)
      if ((mons[i].solitaryBlockedBy || []).indexOf("LOCK") !== -1) locked = true
    if (locked !== root.sessionLocked) root.sessionLocked = locked
  }
  Timer {
    interval: root.sessionLocked ? 60 : 700
    repeat: true
    running: true
    onTriggered: hyprMonitors.refresh()
  }
  Connections {
    target: Hyprland
    function onRawEvent(event) { if (root.sessionLocked || /monitor|focusedmon/.test(event.name)) hyprMonitors.refresh() }
  }
  onSessionLockedChanged: {
    if (lockKnown && !(sessionLocked && lockAnnounced))
      Quickshell.execDetached([root.sfx, sessionLocked ? "lock" : "unlock"])
    if (!sessionLocked) lockAnnounced = false
    lockKnown = true
  }
  Process {
    id: voxLoop
    running: root.voxListening
    command: ["sh", "-c", 'while :; do "$1" dictation-start || exit; done', "vox-loop", root.sfx]
  }
  // The listening sound loops (voxLoop); at the stop, 'stop'. For any source of the
  // 'dictation' slot.
  onVoxListeningChanged: if (!voxListening) Quickshell.execDetached([root.sfx, "dictation-stop"])

  // ---------------------------------------------------------------- AI usage
  // Records written by omarchy-agent-usage-update into
  // ~/.local/state/omarchy/agents/usage/<id>.json (one per agent): limits are
  // [{ label, percent (0..1), resetsAt (ISO), title? }]. The native agents
  // widget that ran the updater isn't mounted without the bar, so the island
  // runs it: every 5 minutes, and a cheaper --limits-only pass when the
  // control center opens. A run in progress absorbs further requests.
  // OBS: recording / streaming (ObsState.qml, bin/poste-obs).
  ObsState { id: obsState }
  // 'capture' slot: a module can provide its own recording source (element
  // with the same interface as ObsState: active, recording, paused, recordElapsed, request…).
  // The capture pill and its card follow the one that is recording, OBS otherwise.
  property var captureItems: []
  function collectCaptures() {
    var list = []
    for (var i = 0; i < captureLoaders.count; i++) {
      var ld = captureLoaders.itemAt(i)
      if (ld && ld.item) list.push(ld.item)
    }
    captureItems = list
  }
  Repeater {
    id: captureLoaders
    model: moduleRegistry.slots["capture"] || []
    delegate: Loader {
      required property string modelData
      source: modelData
      onLoaded: root.collectCaptures()
    }
    onItemAdded: Qt.callLater(root.collectCaptures)
    onItemRemoved: Qt.callLater(root.collectCaptures)
  }
  // Target framed while choosing in a launcher extension that asks for it
  // ('highlight': true): { x, y, w, h, window } in global Hyprland coordinates, or null.
  property var recordHighlight: null
  readonly property var obs: {
    var list = captureItems
    for (var i = 0; i < list.length; i++) if (list[i].active) return list[i]
    if (obsState.active) return obsState
    return list.length > 0 ? list[0] : obsState
  }

  // 'remote' slot: a link to another machine whose screens this desk can drive (a work-from-home
  // mode). Contract of the loaded element: read properties `shown` (something to show: the other
  // machine is there, or a session runs), `role` (desk, remote), `phase` (linked, starting, mode,
  // stopping, incompatible…), `peer` (the other machine's label), `peerVersion`, `mode`,
  // `version` (this machine's), `monitors`, `modes` ([{ name, monitors }], on the desk, name "" for
  // the unnamed mode), `mic` (desk, remote, failed, off); functions `behind()` ("here", "peer" or ""),
  // `start(name)`, `stop()`, `toggleMic()`. The bubble, left of the island, follows the
  // first one that has something to show.
  property var remoteItems: []
  function collectRemotes() {
    var list = []
    for (var i = 0; i < remoteLoaders.count; i++) {
      var ld = remoteLoaders.itemAt(i)
      if (ld && ld.item) list.push(ld.item)
    }
    remoteItems = list
  }
  Repeater {
    id: remoteLoaders
    model: moduleRegistry.slots["remote"] || []
    delegate: Loader {
      required property string modelData
      source: modelData
      onLoaded: root.collectRemotes()
    }
    onItemAdded: Qt.callLater(root.collectRemotes)
    onItemRemoved: Qt.callLater(root.collectRemotes)
  }
  readonly property var remote: {
    var list = remoteItems
    for (var i = 0; i < list.length; i++) if (list[i].shown) return list[i]
    return null
  }

  // The screens it has: the main one is chosen among the others meanwhile (Bandeau.ownScreens).
  Binding {
    target: Bandeau
    property: "awayScreens"
    value: root.remote && root.remote.role === "desk" && (root.remote.phase === "mode" || root.remote.phase === "stopping")
      ? root.remote.monitors : []
  }

  // 'beside' slot: a module's own things right of the clock.
  // Contract of the loaded element (one for the whole island): `view`, the url of what is drawn on
  // each screen of the slot, and `claims(hints)`, optional: true when the notification with these hints is
  // shown there, so it neither shows at the left nor enters the list.
  // The view is created with `host` (this object: colors, fonts), `service` (the element) and
  // `area` (its place: `screenName`, `room`, `maxHeight`, `rowHeight`). It gives its own size, and
  // `opened` (a card it unfolded, which gets the keyboard) with `close()`. A view that does not
  // load leaves the rest of the island alone.
  property var besideItems: []   // [{ name, item }]
  // What shows around the clock: the elements above, by the name of their module, and the island's
  // own activities (ActivityStrip.qml), by the names below. Settings of this machine
  // (settings.json, key "beside", Bandeau.qml):
  //   "order"    their names, from left to right (the ones it does not name: after, in this order);
  //   "places"   { <name>: "left" or "right" of the clock, or "edge", the right edge of the screen };
  //              by default "left" for "remote", "music" and "battery", "right" for the rest; with a
  //              bar, "left" is the left edge of the screen, and the default of them all;
  //   "screens"  { <name>: "main" (the middle one), "all" or an output's name (one that is not
  //              plugged in, or away: the main one), "none" }; by default "main" for a module and "unread",
  //              "all" for the rest.
  readonly property var besideKinds: ({ remote: ["remote"], music: ["music"], battery: ["battery", "device"], transfers: ["transfer"], timers: ["timer"], unread: ["notifications", "mail"] })
  readonly property var besideSettings: Bandeau.section("beside")
  readonly property var besideNames: {
    var order = Array.isArray(besideSettings.order) ? besideSettings.order : []
    var place = function(n) { var i = order.indexOf(n); return i === -1 ? order.length : i }
    var names = ["remote", "music", "battery"].concat(besideItems.map(function(b) { return b.name }), ["transfers", "timers"])
    // What waits to be read: on a bar only, first of its side; elsewhere the control center says it.
    if (bar) names.unshift("unread")
    return names.map(function(n, i) { return { name: n, at: place(n), i: i } })
      .sort(function(a, b) { return a.at - b.at || a.i - b.i }).map(function(o) { return o.name })
  }
  // The card a module unfolds under what it shows there: the island's own (HoverCard.qml; set its `host` and `shown`).
  readonly property url hoverCard: Qt.resolvedUrl("components/HoverCard.qml")
  function besideSide(name) {
    var set = besideSettings.places ? besideSettings.places[name] : ""
    if (set === "left" || set === "right" || set === "edge") return set
    if (name === "unread") return "edge"
    return bar || ["remote", "music", "battery"].indexOf(name) !== -1 ? "left" : "right"
  }
  function besideOn(name, screenName) {
    if (lineOnly(screenName)) return false
    var set = besideSettings.screens ? besideSettings.screens[name] : null
    if (!set) set = besideKinds[name] && name !== "unread" ? "all" : "main"
    if (set === "none") return false
    if (set === "all") return true
    return String(screenName) === (Bandeau.ownScreens.some(function(s) { return String(s.name) === set }) ? set : primaryScreenName)
  }
  // The names on a side ("left", "right", "edge") of a screen, as a text: a binding on it changes
  // only when they do.
  function besideLine(side, screenName) {
    return besideNames.filter(function(n) { return besideSide(n) === side && besideOn(n, screenName) }).join("\n")
  }
  function besideItem(name) {
    for (var i = 0; i < besideItems.length; i++) if (besideItems[i].name === name) return besideItems[i].item
    return null
  }
  // The pages modules add to the settings (SettingsView.qml).
  readonly property var settingsPages: moduleRegistry.settings
  function collectBeside() {
    var list = []
    for (var i = 0; i < besideLoaders.count; i++) {
      var ld = besideLoaders.itemAt(i)
      // The module's name, from the place of its file: …/modules/<name>/island/<file>.
      if (ld && ld.item) list.push({ name: String(ld.modelData).split("/").slice(-3)[0], item: ld.item })
    }
    besideItems = list
  }
  Repeater {
    id: besideLoaders
    model: moduleRegistry.slots["beside"] || []
    delegate: Loader {
      required property string modelData
      source: modelData
      onLoaded: root.collectBeside()
    }
    onItemAdded: Qt.callLater(root.collectBeside)
    onItemRemoved: Qt.callLater(root.collectBeside)
  }
  // Asked by the notification service (through the banner). No bar to see it on (hidden, or a
  // fullscreen window on every screen of the slot): nobody claims, the notification shows as any other.
  function claimsNotification(hints) {
    if (barHidden) return false
    return besideItems.some(function(b) {
      var item = b.item
      if (!Quickshell.screens.some(function(s) { return besideOn(b.name, s.name) && fullscreenScreens[String(s.name)] !== true })) return false
      try { return !!item && typeof item.claims === "function" && item.claims(hints) === true }
      catch (e) { console.warn("poste-island: beside.claims:", e); return false }
    })
  }

  // Batteries of wireless devices (keyboard, mouse, headset): DevicesState.qml.
  DevicesState { id: devicesState }
  readonly property var devices: devicesState

  // The battery (island activity, laptops only): BatteryState.qml.
  BatteryState { id: batteryState; profile: powerProfileState }
  readonly property var battery: batteryState
  // The files being sent with Taildrop (island activity): TransferState.qml.
  TransferState { id: transferState; watching: root.tsConnected }
  readonly property var transfer: transferState
  // Processor and memory (control center): SystemStats.qml.
  SystemStats { id: systemStats }
  readonly property var stats: systemStats

  // The power profile (control center, battery activity):
  // PowerProfileState.qml. Each change, wherever it comes from, shows as an OSD in the banner.
  PowerProfileState {
    id: powerProfileState
    onSwitched: function(name) { Bandeau.showOsd(powerProfileState.glyphOf(name), powerProfileState.label(name), "", "100", "", "1600") }
  }
  readonly property var powerProfile: powerProfileState

  // The conversation with the AI, common to all screens (AskService.qml).
  AskService { id: aiService }
  readonly property var ai: aiService

  // Provider shown by the 'Usage' view (claude or codex).
  property string usageProvider: "claude"
  // The Claude account it is about: its folder (bin/poste-claude-accounts).
  property string usageAccount: ".claude"
  readonly property string claudeAccounts: home + "/.config/omarchy/plugins/poste.island/bin/poste-claude-accounts"
  readonly property string claudeAccountsDir: home + "/.local/state/poste-island/claude-accounts"
  readonly property string agentUsageDir: home + "/.local/state/omarchy/agents/usage"
  // Every record as read, then those shown: one per agent, and one per Claude account of this
  // machine, with the name given in the settings ("accounts" in settings.json), minus those hidden.
  property var agentRecords: []
  readonly property var accountSettings: Bandeau.section("accounts")
  readonly property var agentUsage: {
    var several = agentRecords.some(function(r) { return !!r.folder })
    var out = []
    for (var i = 0; i < agentRecords.length; i++) {
      var r = agentRecords[i], limits = Array.isArray(r.limits) ? r.limits : []
      if (r.id === "claude") {
        var folder = r.folder || ".claude"
        var mine = accountSettings[folder] || {}
        if (mine.hidden === true) continue
        // Among several, one that cannot be read now stays, with what was last known of it.
        if (!several && (r.ready === false || String(r.usageStatusText || "") !== "" || !limits.length)) continue
        out.push(Object.assign({}, r, { folder: folder, limits: limits, several: several, title: String(mine.name || r.title || r.name) }))
        continue
      }
      // Unavailable agents (e.g. no account) and ones without limits are skipped.
      if (r.ready === false || String(r.usageStatusText || "") !== "" || !limits.length) continue
      out.push(r)
    }
    out.sort(function(a, b) {
      return String(a.name).localeCompare(String(b.name)) || (a.folder === b.folder ? 0 : a.folder === ".claude" ? -1 : b.folder === ".claude" ? 1 : String(a.folder) < String(b.folder) ? -1 : 1)
    })
    return out
  }
  // An account shown again has not been read while it was hidden.
  readonly property string accountsHidden: Object.keys(accountSettings).filter(function(k) { return accountSettings[k] && accountSettings[k].hidden === true }).sort().join(" ")
  onAccountsHiddenChanged: accountsUpdate.running = true
  property string agentPending: ""
  function runAgentUpdate(kind) {
    if (agentUpdate.running) { if (agentPending === "") agentPending = kind; return }
    agentUpdate.command = kind === "limits" ? ["omarchy-agent-usage-update", "--limits-only"] : ["omarchy-agent-usage-update"]
    agentUpdate.running = true
  }
  Process {
    id: agentUpdate
    onExited: {
      agentRead.running = true
      accountsUpdate.running = true
      if (root.agentPending !== "") { var k = root.agentPending; root.agentPending = ""; root.runAgentUpdate(k) }
    }
  }
  Process {
    id: accountsUpdate
    command: [root.claudeAccounts, "update"]
    onExited: agentRead.running = true
  }
  Timer { interval: 300000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.runAgentUpdate("normal") }
  Process {
    id: agentRead
    command: ["sh", "-c", "for f in \"$1\"/*.json \"$2\"/.*.json; do jq -c . \"$f\" 2>/dev/null; done", "read", root.agentUsageDir, root.claudeAccountsDir]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var out = []
        var lines = String(text || "").split("\n")
        for (var i = 0; i < lines.length; i++) {
          var r
          try { r = JSON.parse(lines[i]) } catch (e) { continue }
          if (r) out.push(r)
        }
        root.agentRecords = out
      }
    }
  }
  Timer { interval: 50; running: true; onTriggered: agentRead.running = true }

  // ---------------------------------------------------------------- do not disturb
  // The notification service (poste.notifications, attached to the bandeau) holds the mode.
  // It is switched by Omarchy's shortcut (SUPER+CTRL+ALT+comma) or by the control center's tile. Every switch
  // shows in the OSD and, on the bar, the bell stays crossed out as long as it is on.
  readonly property bool dndAvailable: !!Bandeau.notifications
  readonly property bool dnd: !!Bandeau.notifications && !!Bandeau.notifications.doNotDisturb
  readonly property string dndGlyph: dnd ? "󰂛" : "󰂚"
  function toggleDnd() {
    if (Bandeau.notifications) Bandeau.notifications.setDoNotDisturb(!Bandeau.notifications.doNotDisturb)
  }
  Connections {
    target: Bandeau.notifications
    ignoreUnknownSignals: true
    // Not while the service reads the saved mode at startup (settingsLoaded still false).
    function onDoNotDisturbChanged() {
      if (!Bandeau.notifications || !Bandeau.notifications.settingsLoaded) return
      Bandeau.showOsd(root.dndGlyph, root.dnd ? "Notifications silenced" : "Notifications back on", "", "100", "", "1600")
    }
  }

  // ---------------------------------------------------------------- mail (Omamail)
  // Omamail publishes a detached, credential-free snapshot through its
  // bar/Bridge.js library for replacement bars. It is loaded at runtime so the
  // island still works when the plugin is absent.
  readonly property string mailBridgeUrl: "file://" + home + "/.config/omarchy/plugins/omamail/ui/bar/Bridge.js"
  property var mailBridge: null
  property bool mailAvailable: false
  property int mailUnread: 0
  function openMail() {
    if (shell && typeof shell.toggle === "function") shell.toggle("omamail", "{}")
    else Quickshell.execDetached(["omarchy-shell", "shell", "toggle", "omamail", "{}"])
  }
  Timer {
    interval: 2000; running: true; repeat: true; triggeredOnStart: true
    onTriggered: {
      if (!root.mailBridge) {
        try {
          root.mailBridge = Qt.createQmlObject('import QtQuick; import "' + root.mailBridgeUrl
            + '" as B; QtObject { function current() { return B.current() } }', root, "mailBridge")
        } catch (e) { root.mailAvailable = false; root.mailUnread = 0; return }
      }
      var api = root.mailBridge.current()
      var snap = api ? api.snapshot() : null
      root.mailAvailable = true
      root.mailUnread = snap && snap.ready ? snap.unreadTotal : 0
    }
  }

  // ---------------------------------------------------------------- shared state
  // Each screen's open view and island bottom edge, written to
  // $XDG_RUNTIME_DIR/poste-island.json (reset on unload). The toasts do not
  // read it (the bandeau gets the edge directly, reportEdge); the island still uses
  // the views to refresh the list while it is open.
  readonly property string statePath: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/poste-island.json"
  property var islandStates: ({})
  function reportState(screenName, view, bottom) {
    var next = {}
    for (var k in islandStates) next[k] = islandStates[k]
    next[screenName] = { view: view, bottom: Math.round(bottom) }
    islandStates = next
    stateWriteTimer.restart()
  }
  Timer {
    id: stateWriteTimer
    interval: 16
    onTriggered: stateFile.setText(JSON.stringify({ screens: root.islandStates }))
  }
  FileView { id: stateFile; path: root.statePath; printErrors: false }
  Component.onDestruction: {
    stateFile.setText(JSON.stringify({ screens: {} }))
    Bandeau.dictationListening = false
    Bandeau.dictationTranscribing = false
    Bandeau.islandEdges = ({})
    if (Bandeau.claimer === root) Bandeau.claimer = null
  }
  // Refresh the list quickly while it is open, so arrivals slide in.
  readonly property bool anyListOpen: {
    for (var k in islandStates) if (islandStates[k].view === "notifications") return true
    return false
  }
  Timer { interval: 900; running: root.anyListOpen; repeat: true; onTriggered: root.refreshStore() }

  // ---------------------------------------------------------------- timers
  // Timers started from the launcher ('timer 10m pasta') or by IPC
  // (omarchy-shell poste.island timer "10m pasta"). Each one shows in its own
  // small island to the right of the main island (TimerPill), whose background empties
  // with time. End: looping sound and a pill that pulses until clicked. They survive a restart
  // of the shell (~/.local/state/poste-island/timers.json).
  // Omarchy's reminders (omarchy-reminder) are added to the display
  // (allTimers) without being stored: systemd remains their source of truth.
  property var timers: []
  property var omarchyReminders: []
  readonly property var allTimers: timers.concat(omarchyReminders)
  property double now: Date.now()
  readonly property string timersPath: root.home + "/.local/state/poste-island/timers.json"
  readonly property bool timersTicking: {
    if (omarchyReminders.length > 0) return true
    for (var i = 0; i < timers.length; i++) if (!timers[i].paused && !timers[i].done) return true
    return false
  }
  Timer {
    interval: 250
    repeat: true
    running: root.timersTicking
    onTriggered: { root.now = Date.now(); root.checkTimers() }
  }
  FileView {
    id: timersFile
    path: root.timersPath
    printErrors: false
    onLoaded: {
      try { var list = JSON.parse(text()); if (Array.isArray(list)) root.timers = list } catch (e) {}
      root.now = Date.now()
      root.checkTimers()
    }
  }
  function saveTimers() { timersFile.setText(JSON.stringify(timers)) }
  function setTimers(list) { timers = list; saveTimers() }
  function timerLeft(t) { return t.done ? 0 : t.paused ? t.left : Math.max(0, t.end - now) }
  // '10m', '1h30', '90s', '1:30', '25' (minutes), '2 min'…
  function parseDuration(text) {
    var m = String(text || "").trim().match(/^((?:\d+(?:[.,]\d+)?\s*(?:h|hr|hrs|hours?|m|mn|min|mins?|minutes?|s|sec|secs?|seconds?)?\s*)+|\d+:\d{1,2}(?::\d{1,2})?)(?:\s+(.*))?$/i)
    if (!m) return null
    var spec = m[1].trim(), ms = 0
    if (/^\d+:\d/.test(spec)) {
      var parts = spec.split(":").map(Number)
      ms = parts.length === 3 ? ((parts[0] * 60 + parts[1]) * 60 + parts[2]) * 1000 : (parts[0] * 60 + parts[1]) * 1000
    } else {
      var re = /(\d+(?:[.,]\d+)?)\s*([a-z]*)/gi, g, lastUnit = ""
      while ((g = re.exec(spec)) !== null) {
        var n = Number(g[1].replace(",", ".")), u = g[2].toLowerCase()
        if (!u) u = lastUnit === "h" ? "m" : lastUnit === "m" ? "s" : "m"   // '1h30', '5m30', '25'
        var unit = u.charAt(0)
        ms += n * (unit === "h" ? 3600000 : unit === "s" ? 1000 : 60000)
        lastUnit = unit
      }
    }
    if (!(ms >= 1000) || ms > 24 * 3600000) return null
    return { ms: Math.round(ms), label: String(m[2] || "").trim() }
  }
  function formatLeft(ms) {
    var s = Math.ceil(ms / 1000), h = Math.floor(s / 3600), mm = Math.floor((s % 3600) / 60), ss = s % 60
    return (h ? h + ":" + (mm < 10 ? "0" : "") : "") + mm + ":" + (ss < 10 ? "0" : "") + ss
  }
  function startTimer(ms, label) {
    now = Date.now()
    setTimers(timers.concat([{ id: String(now), label: String(label || ""), duration: ms, end: now + ms,
                              paused: false, left: ms, done: false }]))
  }
  function updateTimer(id, fn) {
    setTimers(timers.map(function(t) { if (t.id !== id) return t; var c = {}; for (var k in t) c[k] = t[k]; fn(c); return c }))
  }
  function cancelTimer(id) {
    if (isReminder(id)) { cancelReminder(id); return }
    setTimers(timers.filter(function(t) { return t.id !== id }))
  }
  function togglePause(id) {
    if (isReminder(id)) return   // a systemd timer cannot be paused
    now = Date.now()
    updateTimer(id, function(t) {
      if (t.done) return
      if (t.paused) { t.end = now + t.left; t.paused = false }
      else { t.left = Math.max(0, t.end - now); t.paused = true }
    })
  }
  function addToTimer(id, ms) {
    if (isReminder(id)) return   // nor extended: the systemd unit is not ours
    now = Date.now()
    updateTimer(id, function(t) {
      if (t.done) { t.done = false; t.end = now + ms; t.duration = ms; return }
      if (t.paused) t.left += ms; else t.end += ms
      t.duration += ms
    })
  }
  function checkTimers() {
    var changed = false
    var list = timers.map(function(t) {
      if (t.done || t.paused || t.end > now) return t
      changed = true
      var c = {}; for (var k in t) c[k] = t[k]
      c.done = true
      root.ringTimer(c)
      return c
    })
    if (changed) setTimers(list)
    // A reminder whose time has passed disappears right away, without waiting for
    // the next read: the unit has rung, its notification is the alert.
    var live = omarchyReminders.filter(function(r) { return r.end > now })
    if (live.length !== omarchyReminders.length) omarchyReminders = live
  }
  function ringTimer(t) { }  // the sound starts by itself (ringProc) as long as a timer is finished
  // Finished: 'complete' (cinematic set, uisfx, CC0) looping until the click
  // that closes the pill, 2 min at most.
  readonly property bool timerRinging: {
    for (var i = 0; i < timers.length; i++) if (timers[i].done) return true
    return false
  }
  Process {
    id: ringProc
    running: root.timerRinging
    command: ["timeout", "120", "sh", "-c", 'while :; do "$1" timer-done; sleep 1.4; done', "ring", root.sfx]
  }

  // ---------------------------------------------------------------- Omarchy reminders
  // `omarchy-reminder <minutes> [message]` creates a transient systemd unit
  // omarchy-reminder-<N>m-<instant>.timer; its message, if there is one, is
  // in $XDG_RUNTIME_DIR/omarchy-reminders/<unit>.message. Omarchy
  // showed them in its bar, which the island replaces: so we read them here and
  // show them as timers (same bubble, same card). Nothing is written to
  // timers.json, systemd remains the source of truth. No pause or +1 min
  // (a systemd timer cannot be suspended, and recreating the unit would make
  // the island depend on Omarchy's internal command); no ring at the end
  // either: the unit sends its own notification, which is the alert, and the
  // bubble disappears at the due time. Without systemctl or a unit, there is nothing.
  // Read every 5 s (one `systemctl list-timers`; no signal to
  // listen to for a transient unit), and right after a cancellation.
  property var remindersGone: []   // units cancelled from here, ignored until systemd has let go of them
  readonly property string remindersMarker: "--messages--"
  function isReminder(id) { return String(id).indexOf("omarchy:") === 0 }
  function pollReminders() { if (!remindersProc.running) remindersProc.running = true }
  function applyReminders(out) {
    var cut = out.indexOf(remindersMarker + "\n")
    var json = cut < 0 ? out : out.substring(0, cut)
    var msgs = {}
    if (cut >= 0) out.substring(cut + remindersMarker.length + 1).split("\n").forEach(function(line) {
      var tab = line.indexOf("\t")
      if (tab > 0) msgs[line.substring(0, tab)] = line.substring(tab + 1).trim()
    })
    var units = []
    try { units = JSON.parse(json) } catch (e) {}
    if (!Array.isArray(units)) units = []
    var at = Date.now(), list = [], seen = []
    units.forEach(function(u) {
      var unit = String(u.unit || "").replace(/\.timer$/, "")
      if (!/^omarchy-reminder-[A-Za-z0-9_.-]+$/.test(unit)) return
      seen.push(unit)
      var end = Number(u.next) / 1000      // microseconds since the epoch
      if (!(end > at) || remindersGone.indexOf(unit) !== -1) return
      var m = unit.match(/^omarchy-reminder-(\d+)m-/)
      list.push({ id: "omarchy:" + unit, unit: unit, label: msgs[unit + ".message"] || "Reminder",
                  duration: Math.max(m ? Number(m[1]) * 60000 : 0, end - at), end: end,
                  paused: false, left: 0, done: false, omarchy: true })
    })
    remindersGone = remindersGone.filter(function(u) { return seen.indexOf(u) !== -1 })
    // No new list if nothing changed: the activity strip is not rebuilt for nothing.
    var sig = function(l) { return l.map(function(r) { return r.id + "|" + r.end + "|" + r.label + "|" + r.duration }).join("\n") }
    if (sig(list) !== sig(omarchyReminders)) { now = at; omarchyReminders = list }
  }
  // Cancels a reminder: stops its systemd timer and removes its message, like
  // `omarchy-reminder clear` does for all of them.
  function cancelReminder(id) {
    var unit = String(id).substring(8)
    if (!/^omarchy-reminder-[A-Za-z0-9_.-]+$/.test(unit)) return
    remindersGone = remindersGone.concat([unit])
    omarchyReminders = omarchyReminders.filter(function(r) { return r.id !== id })
    Quickshell.execDetached(["sh", "-c",
      'systemctl --user stop "$1.timer" 2>/dev/null; rm -f "${XDG_RUNTIME_DIR:-/tmp}/omarchy-reminders/$1.message"',
      "reminder-stop", unit])
    remindersRecheck.restart()
  }
  Timer { id: remindersRecheck; interval: 700; onTriggered: root.pollReminders() }
  Timer { interval: 5000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.pollReminders() }
  Process {
    id: remindersProc
    command: ["sh", "-c",
      'command -v systemctl >/dev/null 2>&1 || exit 0\n' +
      'systemctl --user list-timers --all --no-pager --output=json "omarchy-reminder-*.timer" 2>/dev/null\n' +
      'printf "\\n%s\\n" "$1"\n' +
      'for f in "${XDG_RUNTIME_DIR:-/tmp}"/omarchy-reminders/omarchy-reminder-*.message; do\n' +
      '  [ -f "$f" ] || continue\n' +
      '  printf "%s\\t" "${f##*/}"; tr "\\n\\t\\r" "   " < "$f"; printf "\\n"\n' +
      'done', "reminders", root.remindersMarker]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyReminders(text)
    }
  }

  // ---------------------------------------------------------------- IPC
  // omarchy-shell poste.island player | close
  // omarchy-shell poste.island controls | notifications
  signal closeAll()
  signal openPlayerOn(string screenName)
  signal toggleControlsOn(string screenName)
  signal openModuleOn(string screenName, string module)
  signal toggleNotificationsOn(string screenName)
  signal toggleLauncherOn(string screenName)
  signal openLauncherExtOn(string screenName, string ext)
  signal toggleMenuOn(string screenName)
  // Question to the AI ('ask' view): pre-filled text, sent right away if sendNow.
  signal openAskOn(string screenName, string text, bool sendNow)
  function opened() { return focusedScreen !== "" ? "ok" : "no screen" }
  function openAsk(text, sendNow) { openAskOn(focusedScreen, text || "", !!sendNow) }
  IpcHandler {
    target: "poste.island"
    // What opens on the screen in use answers "no screen" when there is none.
    function player(): string { root.openPlayerOn(root.focusedScreen); return root.opened() }
    function controls(): string { root.toggleControlsOn(root.focusedScreen); return root.opened() }
    // Control-center modules: wifi | bluetooth | audio | vpn | tailscale.
    function wifi(): string { root.openModuleOn(root.focusedScreen, "wifi"); return root.opened() }
    function bluetooth(): string { root.openModuleOn(root.focusedScreen, "bluetooth"); return root.opened() }
    function audio(): string { root.openModuleOn(root.focusedScreen, "audio"); return root.opened() }
    function vpn(): string { root.openModuleOn(root.focusedScreen, "vpn"); return root.opened() }
    function tailscale(): string { root.openModuleOn(root.focusedScreen, "tailscale"); return root.opened() }
    function module(name: string): string { root.openModuleOn(root.focusedScreen, name); return root.opened() }
    function launcher(): string { root.toggleLauncherOn(root.focusedScreen); return root.opened() }
    // The launcher opened directly in an extension ('record', 'ssh'…).
    function launcherIn(ext: string): string { root.openLauncherExtOn(root.focusedScreen, ext); return root.opened() }
    // omarchy-shell poste.island ask "question" (empty = opens the view)
    function ask(question: string): string { root.openAsk(question, question !== ""); return "ok" }
    // omarchy-shell poste.island timer "10m pasta"
    function timer(spec: string): string {
      var d = root.parseDuration(spec)
      if (!d) return "invalid duration"
      root.startTimer(d.ms, d.label)
      return "ok"
    }
    // omarchy-shell poste.island timerStop: stops all the timers.
    // omarchy-shell poste.island lock: immediate 'lock' sound then lock (SUPER+L).
    function lock(): string { root.lockNow(); return "ok" }
    function timerStop(): string { root.setTimers([]); return "ok" }
    // omarchy-shell poste.island timerCancel <id>: cancels a single timer.
    // An Omarchy reminder is designated by 'omarchy:<unit>'.
    function timerCancel(id: string): string {
      if (root.isReminder(id)) root.cancelReminder(id)
      else root.setTimers(root.timers.filter(function(t) { return String(t.id) !== String(id) }))
      return "ok"
    }
    // omarchy-shell poste.island usage: detail of Claude Code consumption.
    // omarchy-shell poste.island zipping <folder> <pid>: a folder being zipped to be sent, until <pid> ends.
    function zipping(folder: string, pid: string): string { return root.transfer.zip(folder, pid) }
    // omarchy-shell poste.island batterySim "charging 75" | "low 15" | "critical 6" | "off":
    // simulates a battery (to see its activity on a PC that has none).
    function batterySim(spec: string): string { return root.battery.simulate(spec) }
    // omarchy-shell poste.island profileSim "power-saver" | "balanced" | "performance" | "off":
    // simulates the power profile (a choice in the control center then only changes
    // the simulation). profile: the current profile and those of the machine (JSON).
    function profileSim(spec: string): string { return root.powerProfile.simulate(spec) }
    function profile(): string {
      return JSON.stringify({ active: root.powerProfile.present ? root.powerProfile.active : "",
        profiles: root.powerProfile.shownProfiles, simulated: root.powerProfile.simulated })
    }
    // omarchy-shell poste.island obs <OBS request>: ToggleRecord, StopRecord,
    // ToggleRecordPause, SaveReplayBuffer… (for a keyboard shortcut).
    function obs(kind: string): string { root.obs.request(kind || "ToggleRecord"); return "ok" }
    // omarchy-shell poste.island devices: batteries of the devices (JSON).
    function devices(): string { return JSON.stringify(root.devices.list) }
    // omarchy-shell poste.island deviceSim "mouse 12" | "off": simulates a weak device.
    function deviceSim(spec: string): string { return root.devices.simulate(spec) }
    // omarchy-shell poste.island askBg "question" [claude|codex]: starts the
    // question in the background, in a pinned pill (view not opened).
    function askBg(question: string): string { return root.ai.spawn(question, "") ? "ok" : "empty" }
    function askBgWith(question: string, provider: string): string { return root.ai.spawn(question, provider) ? "ok" : "empty" }
    // omarchy-shell poste.island askUnpinAll: removes all the idle AI pills
    // (those that are working stay).
    function askUnpinAll(): string { return String(root.ai.unpinAll()) }
    // omarchy-shell poste.island askPin: puts the current AI conversation in
    // its right-hand pill (view closed), or removes it from there if it is already in.
    function askPin(): string {
      var c = root.ai.current
      if (!c || c.messages.count === 0) return "empty"
      if (c.pinned && !root.ai.viewOpen) { c.pinned = false; return "unpinned" }
      c.pinned = true; root.closeAll(); return "pinned"
    }
    function usage(): string { root.usageProvider = "claude"; root.usageAccount = ".claude"; root.openModuleOn(root.focusedScreen, "usage"); return root.opened() }
    function usageOf(provider: string): string { root.usageProvider = provider || "claude"; root.usageAccount = ".claude"; root.openModuleOn(root.focusedScreen, "usage"); return root.opened() }
    function settings(): string { root.openModuleOn(root.focusedScreen, "settings"); return root.opened() }
    function menu(): string { root.toggleMenuOn(root.focusedScreen); return root.opened() }
    function notifications(): string { root.toggleNotificationsOn(root.focusedScreen); return root.opened() }
    function unread(): string { return String(root.unreadCount) }
    // What the VPN and Tailscale tiles rest on, to tell why one is missing (read only).
    function connections(): string {
      return JSON.stringify({
        primaryScreen: root.primaryScreenName,
        // The screen things open on, then what each source says of it.
        focusedScreen: root.focusedScreen,
        quickshellFocus: Hyprland.focusedMonitor ? String(Hyprland.focusedMonitor.name) : "",
        hyprlandFocus: hyprMonitors.focusedName,
        screens: Quickshell.screens.map(function(s) { return String(s.name) + "@" + s.x }),
        lookups: root.serviceLookups,
        vpn: root.serviceState(root.vpnId, root.vpnService, root.vpnConnected),
        tailscale: root.serviceState(root.tsId, root.tsService, root.tsConnected)
      })
    }
    function close(): string { root.closeAll(); return "ok" }
  }

  // ---------------------------------------------------------------- windows
  Variants {
    model: Quickshell.screens
    delegate: Component {
      Item {
        id: screenScope
        required property var modelData

        // Reserves the strip the island sits in, so tiled windows start
        // below it (the island window itself ignores exclusive zones).
        PanelWindow {
          screen: screenScope.modelData
          color: "transparent"
          anchors { top: true; left: true; right: true }
          readonly property bool fullscreen: root.fullscreenScreens[String(screenScope.modelData.name)] === true
          readonly property int room: fullscreen || root.lineOnly(screenScope.modelData.name) ? 0 : root.barSize
          implicitHeight: Math.max(1, room)
          // Asked once on the screen: a change made before (the settings, read a moment after the
          // start) is lost, and the first room asked would stay.
          exclusiveZone: backingWindowVisible ? room : 0
          WlrLayershell.namespace: "poste-island-reserve"
          WlrLayershell.layer: WlrLayer.Bottom
          mask: Region {}

          // Invisible anchors for the native panels, stacked on the screen's
          // center so every card opens right under the island.
          Item {
            anchors.fill: parent
            opacity: 0
            Repeater {
              model: root.nativePanelIdsFor(screenScope.modelData.name)
              delegate: Loader {
                id: nativeLoader
                required property string modelData
                anchors.centerIn: parent
                readonly property var entry: root.barWidgetRegistry && root.barWidgetRegistry.widgets
                  ? root.barWidgetRegistry.widgets[modelData] : null
                // Listed by the registry (enabled plugin), or no registry left to ask: always the
                // island's own component, so a late compile by Omarchy never swaps the panel.
                sourceComponent: entry || !root.barWidgetRegistry ? root.panelComponentOf(modelData) : null
                onLoaded: {
                  if ("bar" in item) item.bar = root
                  if ("moduleName" in item) item.moduleName = modelData
                  if ("settings" in item) item.settings = root.barEntrySettings(modelData)
                  root.registerNativeWidget(modelData, String(screenScope.modelData.name), item)
                }
                Component.onDestruction: if (item) root.unregisterNativeWidget(item)
              }
            }
          }
        }

        DimWindow {
          screen: screenScope.modelData
          shown: islandWindow.dimWanted
          onDismissed: islandWindow.view = "rest"
        }

        // Frame around the recording target selected in the
        // launcher: above the veil, under the island, without taking the mouse.
        PanelWindow {
          id: highlightWindow
          screen: screenScope.modelData
          readonly property var hl: root.recordHighlight
          readonly property real sx: screenScope.modelData.x
          readonly property real sy: screenScope.modelData.y
          readonly property bool here: !!hl && hl.x < sx + screenScope.modelData.width && hl.x + hl.w > sx
            && hl.y < sy + screenScope.modelData.height && hl.y + hl.h > sy
          visible: here
          color: "transparent"
          surfaceFormat.opaque: false
          exclusionMode: ExclusionMode.Ignore
          anchors { top: true; left: true; right: true; bottom: true }
          WlrLayershell.namespace: "poste-island-record-target"
          WlrLayershell.layer: WlrLayer.Top
          WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
          mask: Region {}
          Rectangle {
            visible: highlightWindow.here
            readonly property real pad: highlightWindow.hl && highlightWindow.hl.window ? 3 : 0
            x: highlightWindow.here ? highlightWindow.hl.x - highlightWindow.sx - pad : 0
            y: highlightWindow.here ? highlightWindow.hl.y - highlightWindow.sy - pad : 0
            width: highlightWindow.here ? highlightWindow.hl.w + 2 * pad : 0
            height: highlightWindow.here ? highlightWindow.hl.h + 2 * pad : 0
            radius: highlightWindow.hl && highlightWindow.hl.window ? 11 : 0
            color: root.withAlpha(root.colorAccent, 0.08)
            border.width: 5
            border.color: root.colorAccent
            Behavior on x { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
            Behavior on y { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
            Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
            Behavior on height { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
          }
        }

        IslandWindow {
          id: islandWindow
          host: root
          screen: screenScope.modelData
        }
      }
    }
  }
}
