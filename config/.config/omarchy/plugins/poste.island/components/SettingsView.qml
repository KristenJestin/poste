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
// "also" ({ id, value, options }): a second choice on the row, with its own `set`; Tab changes it.
// named: a switch with a name to write, which is its "also" ({ id, value, placeholder }).
// "move" ({ id, up, down }) on a row that has a place among others: `set <that id> -1` or `1` moves it.
// Keys: ↑↓ move, → goes to the rows, Enter or ←→ changes one, Shift+↑↓ moves it, Esc goes back.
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
    { title: "Accounts", command: [own, "accounts"] },
    { title: "Notifications", command: [own, "notifications"] },
    { title: "Sounds", command: [own, "sounds"] }
  ].concat(host.settingsPages || [])
  readonly property int ownCount: 6

  property int current: 0
  // Every page as last read: { <title>: { rows, saved, problem } }. All are read when the settings
  // open, so going from one to another shows it whole at once.
  property var read: ({})
  property var rows: []
  // What the rows are built on, set only when it changes: a value that changes rebuilds nothing.
  property var ids: []
  property string saved: ""
  property bool loaded: false
  property string problem: ""
  property string said: ""
  property bool inRows: false
  property int row: 0
  // Changes on their way: { "<page title>\t<row id>": "slow" or "quick" }.
  property var pending: ({})
  readonly property bool applying: Object.keys(pending).some(function(k) { return pending[k] === "slow" })

  onActiveChanged: {
    if (!active) return
    inRows = false
    show(Math.min(current, pages.length - 1))
    for (var i = 0; i < pages.length; i++) if (i !== current) load(i)
    Qt.callLater(function() { settings.forceActiveFocus() })
  }
  // A module plugged in or out changes the list under the page shown: it stays, wherever it is now.
  property string shownTitle: ""
  function pageAt(title) { return pages.findIndex(function(p) { return p.title === title }) }
  onPagesChanged: {
    if (shownTitle === "") return
    var at = pageAt(shownTitle)
    if (at === -1) { inRows = false; show(0) }
    else current = at
  }

  function show(index) {
    if (index !== current) { flick.contentY = 0; row = 0 }
    current = index
    shownTitle = pages[index] ? pages[index].title : ""
    said = ""
    ids = []
    take()
    load(index)
  }
  // Shows what was last read of the current page. `again`: it was shown already, the row selected is
  // followed where its element went.
  function take(again) {
    var held = again && rows[row] ? rows[row].id : ""
    var doc = read[pages[current] ? pages[current].title : ""]
    loaded = !!doc
    saved = doc ? doc.saved : ""
    problem = doc ? doc.problem : ""
    var next = doc ? doc.rows : []
    if (JSON.stringify(rows) !== JSON.stringify(next)) rows = next
    var keys = next.map(function(r) { return r.id + " " + r.type })
    var moved = held === "" ? -1 : next.findIndex(function(r) { return r.id === held })
    if (moved !== -1) row = moved
    if (ids.join("\n") !== keys.join("\n")) {
      ids = keys
      if (again && inRows) Qt.callLater(function() { settings.goRow(settings.row) })
    }
    if (!usable(row)) row = settings.next(-1, 1)
  }
  function load(index) {
    var page = pages[index]
    if (!active || !page) return
    run(page.command, function(ok, text) {
      var doc = null
      if (ok) try { doc = JSON.parse(text) } catch (e) {}
      var good = !!doc && Array.isArray(doc.rows)
      // A change on its way: what was read may be older, the end of the change reads again.
      if (settings.changing(page.title)) return
      var next = Object.assign({}, settings.read)
      next[page.title] = { rows: good ? doc.rows : [], saved: good ? String(doc.saved || "") : "",
                           problem: good ? "" : ok ? "This page could not be read" : text }
      settings.read = next
      if (settings.shownTitle === page.title) settings.take(true)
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

  function changing(title) { return Object.keys(pending).some(function(k) { return k.indexOf(title + "\t") === 0 }) }
  function key(id) { return (pages[current] ? pages[current].title : "") + "\t" + id }
  // `id`: of what is changed, when it is not the row's value (its place).
  function set(index, value, id) {
    var page = pages[current], r = rows[index]
    if (!r || r.disabled || !page) return
    var mark = key(r.id)
    if (pending[mark]) return
    var next = Object.assign({}, pending)
    next[mark] = r.slow ? "slow" : "quick"
    pending = next
    failure = ""
    // Shown at once; read again after, whatever happened.
    if (!id) rows = rows.map(function(o, i) { return i === index ? Object.assign({}, o, { value: value }) : o })
    else if (r.also && id === r.also.id)
      rows = rows.map(function(o, i) { return i === index ? Object.assign({}, o, { also: Object.assign({}, o.also, { value: value }) }) : o })
    run(page.command.concat(["set", String(id || r.id), JSON.stringify(value)]), function(ok, text) {
      var rest = Object.assign({}, settings.pending)
      delete rest[mark]
      settings.pending = rest
      Bandeau.reloadSettings()
      if (ok) { settings.said = r.slow ? "Applied" : "Saved"; saidEnd.restart() }
      else { settings.failure = text; failureEnd.restart() }
      // Another change of this page still on its way: the last one reads it.
      var at = settings.pageAt(page.title)
      if (at !== -1) settings.load(at)
    })
  }
  // What the last change failed on, a while.
  property string failure: ""
  Timer { id: failureEnd; interval: 8000; onTriggered: settings.failure = "" }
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
  // A row that has a place among others: one up or down. Not while a change is on its way: the order
  // shown is no longer the one it moves in. The selection follows it when the page is read again.
  function move(index, step) {
    var r = rows[index]
    if (!r || !r.move || changing(shownTitle) || !(step < 0 ? r.move.up : r.move.down)) return
    set(index, step, r.move.id)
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
    var r0 = rows[row]
    if (inRows && (event.modifiers & Qt.ShiftModifier) && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
      if (r0 && r0.move) move(row, event.key === Qt.Key_Up ? -1 : 1)
    }
    else if (event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace) { if (inRows) inRows = false; else backRequested() }
    else if (event.key === Qt.Key_Down) { if (inRows) goRow(next(row, 1)); else if (current < pages.length - 1) show(current + 1) }
    else if (event.key === Qt.Key_Up) { if (inRows) goRow(next(row, -1)); else if (current > 0) show(current - 1) }
    else if (!inRows && (enter || event.key === Qt.Key_Right)) { if (usable(row)) { inRows = true; goRow(row) } }
    else if (inRows && event.key === Qt.Key_Tab) {
      if (r0 && r0.type === "named") { var named = list.itemAt(row); if (named) named.focusField() }
      else if (r0 && r0.also) {
        var o = r0.also.options, n = o.findIndex(function(x) { return x.value === r0.also.value })
        set(row, o[(n + 1) % o.length].value, r0.also.id)
      }
    }
    else if (event.key === Qt.Key_Right) nudge(1)
    else if (event.key === Qt.Key_Left) { if (inRows && !nudge(-1)) inRows = false }
    else if (enter) {
      var r = rows[row], it = list.itemAt(row)
      if (r && (r.type === "switch" || r.type === "named")) set(row, r.value !== true)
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
        model: settings.ids
        delegate: SettingsRow {
          required property int index
          width: column.width
          host: settings.host
          row: settings.rows[index] || ({})
          busy: settings.pending[settings.key(row.id)] === "slow"
          isSelected: settings.inRows && settings.row === index
          onChanged: function(value) { settings.set(index, value) }
          onAlsoSet: function(value) { settings.set(index, value, settings.rows[index].also.id) }
          onMoved: function(step) { settings.move(index, step) }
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
    readonly property string bad: settings.failure || settings.problem
    elide: Text.ElideMiddle
    text: bad !== "" ? bad : settings.saved !== "" ? "Saved in " + settings.saved : ""
    color: bad !== "" ? "#e5484d" : settings.host.colorMuted
    font.family: settings.host.uiFont
    font.pixelSize: 11
  }
}
