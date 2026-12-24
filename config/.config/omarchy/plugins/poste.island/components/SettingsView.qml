import QtQuick
import Quickshell
import Quickshell.Io
import "../bandeau"

// Settings, grown inside the island: pages on the left, the rows of the one shown on the right.
// A page is a command, whoever gives it (bin/poste-settings for the island's own, `settings` in the
// island.json of a module for the others). Alone, it prints
//   { "saved": where it is kept, "rows": [{ "id", "type", "title", "subtitle", "value", … }] }
// and with `set <id> <value in JSON>` it changes one, a failure being a sentence on stderr. Types:
// switch, choice ("options": [{ value, label }]), seconds ("min", "max"), level (0..1), list (of
// texts, "placeholder"), note (a title alone). "slow": a change that takes a while; "disabled".
// Keys: ↑↓ move, → goes to the rows, Enter or ←→ changes one, Esc goes back.
Item {
  id: settings
  required property var host
  property bool active: false
  property real pageHeight: 420
  signal backRequested()

  implicitHeight: 40 + pageHeight + 26

  readonly property string own: Quickshell.env("HOME") + "/.config/omarchy/plugins/poste.island/bin/poste-settings"
  readonly property var pages: [
    { title: "Add-ons", command: [own, "addons"] },
    { title: "Modules", command: [own, "modules"] },
    { title: "Island", command: [own, "island"] },
    { title: "Notifications", command: [own, "notifications"] },
    { title: "Sounds", command: [own, "sounds"] }
  ].concat(host.settingsPages || [])
  readonly property int ownCount: 5

  property int current: 0
  property var rows: []
  property string saved: ""
  property bool loaded: false
  property string problem: ""
  property string said: ""
  property bool inRows: false
  property int row: 0
  // Changes on their way: { "<page title> <row id>": true }.
  property var pending: ({})
  readonly property bool applying: Object.keys(pending).some(function(k) { return pending[k] === "slow" })

  onActiveChanged: {
    if (!active) return
    inRows = false
    show(Math.min(current, pages.length - 1))
    Qt.callLater(function() { settings.forceActiveFocus() })
  }
  // A module plugged in or out changes the list under the page shown.
  onPagesChanged: if (current >= pages.length) show(0)

  function show(index) {
    if (index !== current) { rows = []; loaded = false; flick.contentY = 0; row = 0 }
    current = index
    problem = ""
    said = ""
    load()
  }
  function load() {
    var page = pages[current]
    if (!active || !page) return
    run(page.command, function(ok, text) {
      if (!settings.pages[settings.current] || settings.pages[settings.current].title !== page.title) return
      var doc = null
      if (ok) try { doc = JSON.parse(text) } catch (e) {}
      settings.loaded = true
      if (!doc || !Array.isArray(doc.rows)) { settings.rows = []; settings.problem = ok ? "This page could not be read" : text; return }
      settings.saved = String(doc.saved || "")
      if (JSON.stringify(settings.rows) !== JSON.stringify(doc.rows)) settings.rows = doc.rows
      if (!settings.usable(settings.row)) settings.row = settings.next(-1, 1)
    })
  }
  // Runs a command; `done(ok, text)` gets its output, or the last line of its error.
  function run(command, done) { runner.createObject(settings, { command: command, done: done, running: true }) }
  Component {
    id: runner
    Process {
      id: process
      property var done: null
      // The end of the process may come before the end of what it wrote: all three are waited for.
      property int left: 3
      property int code: 0
      stdout: StdioCollector { id: out; onStreamFinished: process.ended() }
      stderr: StdioCollector { id: err; onStreamFinished: process.ended() }
      onExited: function(code) { process.code = code; ended() }
      function ended() {
        if (--left > 0) return
        var lines = err.text.trim().split("\n")
        if (done) done(code === 0, code === 0 ? out.text : lines[lines.length - 1].replace(/^poste( [a-z]+)?: /, "") || "It failed (" + code + ")")
        destroy()
      }
    }
  }

  function key(id) { return (pages[current] ? pages[current].title : "") + " " + id }
  function set(index, value) {
    var page = pages[current], r = rows[index]
    if (!r || r.disabled || !page) return
    var mark = key(r.id)
    if (pending[mark]) return
    var next = Object.assign({}, pending)
    next[mark] = r.slow ? "slow" : "quick"
    pending = next
    problem = ""
    // Shown at once; read again after, whatever happened.
    rows = rows.map(function(o, i) { return i === index ? Object.assign({}, o, { value: value }) : o })
    run(page.command.concat(["set", String(r.id), JSON.stringify(value)]), function(ok, text) {
      var rest = Object.assign({}, settings.pending)
      delete rest[mark]
      settings.pending = rest
      Bandeau.reloadSettings()
      if (ok) { settings.said = r.slow ? "Applied" : "Saved"; saidEnd.restart() }
      else settings.problem = text
      // Another change of this page still on its way: the last one reads it.
      if (Object.keys(rest).length === 0) settings.load()
    })
  }
  Timer { id: saidEnd; interval: 1600; onTriggered: settings.said = "" }

  function usable(i) { var r = rows[i]; return !!r && r.type !== "note" && !r.disabled }
  function next(from, step) {
    for (var i = from + step; i >= 0 && i < rows.length; i += step) if (usable(i)) return i
    return Math.max(0, from)
  }
  function goRow(i) {
    row = i
    var it = list.itemAt(i)
    if (!it) return
    if (it.y < flick.contentY) flick.contentY = it.y
    else if (it.y + it.height > flick.contentY + flick.height) flick.contentY = it.y + it.height - flick.height
  }
  // ←→ on a row: true when it changed something.
  function nudge(step) {
    var r = rows[row]
    if (!r) return false
    if (r.type === "seconds") { set(row, Math.max(r.min || 1, Math.min(r.max || 60, Number(r.value) + step))); return true }
    if (r.type === "level") { set(row, Math.max(0, Math.min(1, Math.round((Number(r.value) + step * 0.05) * 100) / 100))); return true }
    if (r.type === "choice") {
      var at = r.options.findIndex(function(o) { return o.value === r.value }) + step
      if (at < 0 || at >= r.options.length) return false
      set(row, r.options[at].value)
      return true
    }
    return false
  }
  Keys.onPressed: function(event) {
    var enter = event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space
    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace) { if (inRows) inRows = false; else backRequested() }
    else if (event.key === Qt.Key_Down) { if (inRows) goRow(next(row, 1)); else if (current < pages.length - 1) show(current + 1) }
    else if (event.key === Qt.Key_Up) { if (inRows) goRow(next(row, -1)); else if (current > 0) show(current - 1) }
    else if (!inRows && (enter || event.key === Qt.Key_Right)) { if (usable(row)) { inRows = true; goRow(row) } }
    else if (event.key === Qt.Key_Right) nudge(1)
    else if (event.key === Qt.Key_Left) { if (inRows && !nudge(-1)) inRows = false }
    else if (enter) {
      var r = rows[row], it = list.itemAt(row)
      if (r && r.type === "switch") set(row, r.value !== true)
      else if (r && r.type === "choice") { if (!nudge(1)) set(row, r.options[0].value) }
      else if (r && r.type === "list" && it) it.focusField()
    }
    else return
    event.accepted = true
  }

  ModuleHeader {
    id: header
    host: settings.host
    title: "Settings"
    status: settings.applying ? "Applying…" : settings.said
    onBackClicked: settings.backRequested()
  }

  Column {
    id: nav
    y: 40
    width: 148
    spacing: 1
    Repeater {
      model: settings.pages
      delegate: Column {
        required property var modelData
        required property int index
        readonly property bool on: index === settings.current
        width: nav.width
        Text {
          visible: index === settings.ownCount
          height: 32
          leftPadding: 16
          bottomPadding: 5
          verticalAlignment: Text.AlignBottom
          text: "From modules"
          color: settings.host.colorMuted
          font.family: settings.host.uiFont
          font.pixelSize: 11
        }
        Rectangle {
          width: parent.width
          height: 34
          radius: 12
          color: settings.host.withAlpha(settings.host.colorText, parent.on ? 0.09 : navMouse.containsMouse ? 0.05 : 0)
          Rectangle {
            x: 6
            anchors.verticalCenter: parent.verticalCenter
            width: 3; height: 16; radius: 1.5
            color: settings.host.colorAccent
            opacity: !parent.parent.on ? 0 : settings.inRows ? 0.4 : 1
          }
          Text {
            anchors.left: parent.left
            anchors.leftMargin: 16
            anchors.right: parent.right
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            text: modelData.title
            color: parent.parent.on ? settings.host.colorText : settings.host.withAlpha(settings.host.colorText, 0.8)
            font.family: settings.host.uiFont
            font.pixelSize: 13
            font.weight: parent.parent.on ? Font.DemiBold : Font.Normal
          }
          MouseArea {
            id: navMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: { settings.inRows = false; settings.show(index); settings.forceActiveFocus() }
          }
        }
      }
    }
  }

  Flickable {
    id: flick
    anchors.left: nav.right
    anchors.leftMargin: 14
    anchors.right: parent.right
    y: 40
    height: settings.pageHeight
    contentHeight: column.height
    interactive: contentHeight > height
    boundsBehavior: Flickable.StopAtBounds
    clip: true
    WheelScroll {}
    Column {
      id: column
      width: flick.width
      Repeater {
        id: list
        // By number: a value that changes does not rebuild the rows (a field being typed in stays).
        model: settings.rows.length
        delegate: SettingsRow {
          required property int index
          width: column.width
          host: settings.host
          row: settings.rows[index] || ({})
          busy: settings.pending[settings.key(row.id)] === "slow"
          isSelected: settings.inRows && settings.row === index
          onChanged: function(value) { settings.set(index, value) }
          onReleased: settings.forceActiveFocus()
        }
      }
    }
  }
  Text {
    anchors.centerIn: flick
    width: flick.width - 40
    horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.Wrap
    visible: settings.loaded && settings.rows.length === 0
    text: settings.problem || "Nothing to set here"
    color: settings.host.colorMuted
    font.family: settings.host.uiFont
    font.pixelSize: 12
  }

  Text {
    anchors.left: parent.left
    anchors.leftMargin: 4
    anchors.right: parent.right
    anchors.rightMargin: 4
    y: 40 + settings.pageHeight + 8
    elide: Text.ElideMiddle
    text: settings.problem !== "" ? settings.problem : settings.saved !== "" ? "Saved in " + settings.saved : ""
    color: settings.problem !== "" ? "#e5484d" : settings.host.colorMuted
    font.family: settings.host.uiFont
    font.pixelSize: 11
  }
}
