import QtQuick
import Quickshell
import Quickshell.Io
import "Scenes.js" as Scenes

// The bots of Flottille (flottille add-on), provided to the 'beside' slot of the island
// (island/island.json; contract in Island.qml): their list, their faces and what an opened one
// says. One for the whole island; Bots.qml draws it on the screens of the slot.
//
// Everything goes through the `flottille` command, as its docs/cli.md says for "a program that
// follows Flottille": `watch --hello --no-start`, then `bot list --json`, then each `bot.*` event.
// `--no-start` everywhere: a Flottille the user stopped is never started again from here. The
// state of a bot is never read from a notification: one rings only on the machine the user is at.
Item {
  id: root

  readonly property url view: Qt.resolvedUrl("Bots.qml")

  // What a bot says or waits for is told by its face and its card. Any other news of it (a pull
  // request, a failure), a session without a bot, a hidden bot: an ordinary notification. A bot that
  // shows only at times is told by its face too: what it says brings the face.
  readonly property var told: ["message", "question", "request", "vault"]
  function claims(hints) {
    var id = String(hints["x-flottille-bot"] || "")
    return id !== "" && told.indexOf(String(hints["x-flottille-kind"] || "")) !== -1 && bots.some(function(b) { return b.id === id })
  }

  // ---------------------------------------------------------------- the command
  // Flottille, or the invented bots of examples.py ("asks" or "states"), turned on in the settings.
  property string examples: ""
  readonly property var program: examples === "" ? ["flottille"]
    : ["python3", decodeURIComponent(String(Qt.resolvedUrl("examples.py")).replace("file://", "")), examples]
  onExamplesChanged: {
    close()
    setBots([])
    retry.interval = 300
    if (watch.running) watch.running = false
    else retry.restart()
  }
  // Runs `flottille <args>` on a bot's machine ("" for this one); `done(ok, text)` gets its output,
  // or the sentence of its error.
  function call(machine, args, done) {
    var full = ["timeout", "40"].concat(program, ["--no-start"])
    if (machine) full.push("--machine", machine)
    callComponent.createObject(root, { command: full.concat(args), done: done, running: true })
  }
  Component {
    id: callComponent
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
        var said = code === 0 ? out.text
          : code === 124 ? "Flottille did not answer"
          : err.text.trim().replace(/^flottille: /, "") || "Flottille failed (" + code + ")"
        if (done) done(code === 0, said)
        destroy()
      }
    }
  }
  function json(text) { try { return JSON.parse(text) } catch (e) { return null } }

  // ---------------------------------------------------------------- the list
  // Shown bots, in Flottille's order: { key, id, name, machine, expression, unread_since, appearance }.
  property var bots: []
  // Their keys alone, set only when they change: what the views repeat on.
  property var keys: []
  function find(key) {
    for (var i = 0; i < bots.length; i++) if (bots[i].key === key) return bots[i]
    return null
  }
  function setBots(list) {
    bots = list
    var next = list.map(function(b) { return b.key })
    if (next.join("\n") !== keys.join("\n")) keys = next
    if (openKey !== "" && !find(openKey)) close()
  }

  // When a bot shows on this machine, by its id: "awake" (not while it sleeps or is out of reach) or
  // "calls" (only with something for the user); not named: all the time. Written by settings.py.
  property var show: ({})
  FileView {
    path: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/poste/flottille.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.follow(root.json(text()) || {})
    onLoadFailed: root.follow({})
  }
  function follow(doc) {
    show = doc.show || {}
    examples = doc.examples === "asks" || doc.examples === "states" ? doc.examples : ""
  }
  // Something for the user: a question or a request, or a message not seen yet, even if the bot went
  // back to work since.
  function calls(bot) { return bot.expression === "asking" || bot.expression === "unread" || !!bot.unread_since }
  function present(bot) {
    if (!bot) return false
    var when = show[bot.id]
    if (when !== "awake" && when !== "calls") return true
    return calls(bot) || (when === "awake" && bot.expression !== "asleep" && bot.expression !== "offline")
  }

  property var hiddenIds: []
  property bool listing: false
  property bool listAgain: false
  function readList() {
    if (listing) { listAgain = true; return }
    listing = true
    call("", ["bot", "list", "--json"], function(ok, text) {
      root.listing = false
      var doc = ok ? root.json(text) : null
      if (doc && Array.isArray(doc.bots)) root.hiddenIds = doc.bots.filter(function(b) { return b && b.hidden }).map(function(b) { return String(b.id) })
      if (doc && Array.isArray(doc.bots) && watch.running) root.setBots(doc.bots
        .filter(function(b) { return b && b.id && !b.hidden })
        .map(function(b) {
          return { key: String(b.id) + "@" + (b.machine || ""), id: String(b.id), name: String(b.name || ""), machine: String(b.machine || ""),
                   expression: String(b.expression || "awake"), unread_since: b.unread_since || null, appearance: b.appearance || {} }
        }))
      if (root.listAgain) { root.listAgain = false; root.readList() }
    })
  }
  Timer { id: listSoon; interval: 250; onTriggered: root.readList() }

  // ---------------------------------------------------------------- the events
  // The lines of the watch, thousands while agents work: only the names used here are parsed.
  readonly property var watched: /"name": ?"(watch\.started|bot\.(created|updated|state|reaction|removed|hidden_changed)|remote\.(connected|disconnected)|agent\.(told|asked|prompted|turn_ended)|approval\.[a-z_]+)"/
  function handle(line) {
    var match = watched.exec(line.slice(0, 160))
    if (!match) return
    var ev = json(line)
    if (!ev) return
    var data = ev.data || {}
    if (ev.name === "watch.started") {
      retry.interval = 5000
      faces = ({})
      sheets = ({})
      sheetRun = Date.now()
      readList()
    } else if (ev.name === "bot.state") {
      setState(data)
      var asking = find(openKey)
      if (asking && data.bot === asking.id && data.expression === "asking") waitsRead = false
    } else if (ev.name === "bot.reaction") {
      react(data)
    } else if (ev.name.indexOf("bot.") === 0 || ev.name.indexOf("remote.") === 0) {
      listSoon.restart()
    }
    var open = find(openKey)
    if (open && (ev.name.indexOf("approval.") === 0 || data.agent === open.id || (ev.name === "bot.state" && data.bot === open.id))) detailSoon.restart()
  }
  function setState(data) {
    var id = String(data.bot || ""), machine = String(data.machine || "")
    if (hiddenIds.indexOf(id) !== -1) return
    // The list being read may be older than this event: read it once more after.
    if (listing) listAgain = true
    var known = false
    var next = bots.map(function(b) {
      if (b.id !== id || (machine !== "" && b.machine !== machine)) return b
      known = true
      var copy = Object.assign({}, b)
      copy.expression = String(data.expression || b.expression)
      copy.unread_since = data.unread_since || null
      return copy
    })
    if (known) bots = next
    else listSoon.restart()
  }

  Process {
    running: true
    command: ["sh", "-c", 'rm -rf -- "$1" && mkdir -p -- "$1"', "sh", root.sheetFolder]
    onExited: watch.running = true
  }
  Process {
    id: watch
    command: root.program.concat(["--no-start", "watch", "--hello"])
    stdout: SplitParser { onRead: function(line) { root.handle(line) } }
    // No daemon (stopped by the user, or restarting on an update): no bots, and another look later.
    onExited: {
      root.setBots([])
      retry.start()
    }
  }
  Timer {
    id: retry
    interval: 5000
    onTriggered: { interval = Math.min(30000, interval * 1.5); watch.running = true }
  }

  // A moment played over the face (`done`, `error`), a few seconds, as Flottille's window does.
  property var reactions: ({})
  function react(data) {
    var id = String(data.bot || "")
    var machine = String(data.machine || "")
    var bot = bots.find(function(b) { return b.id === id && (machine === "" || b.machine === machine) })
    if (!bot) return
    var expression = String(data.reaction || "")
    askSheet(bot, expression, function(sheet) {
      var now = Object.assign({}, root.reactions)
      now[id] = { expression: expression, until: Date.now() + (sheet ? Scenes.firstLength(sheet) : 3500) }
      root.reactions = now
      reactionEnd.start()
    })
  }
  Timer {
    id: reactionEnd
    interval: 200
    repeat: true
    onTriggered: {
      var left = {}, more = false, ended = false
      for (var id in root.reactions) {
        if (root.reactions[id].until > Date.now()) { left[id] = root.reactions[id]; more = true }
        else ended = true
      }
      if (ended) root.reactions = left
      if (!more) stop()
    }
  }
  function reacts(bot) { return !!reactions[bot.id] && bot.expression !== "asking" && bot.expression !== "offline" }
  // A message not seen goes before what its bot does meanwhile (decided by the user): away from
  // Flottille's window, that it said something matters more than that it works on. Its card and what
  // the mouse shows still say what it does.
  function lasting(bot) {
    return bot.unread_since && ["busy", "waiting", "loading", "awake", "asleep"].indexOf(bot.expression) !== -1 ? "unread" : bot.expression
  }
  function shownExpression(bot) { return reacts(bot) ? reactions[bot.id].expression : lasting(bot) }

  // ---------------------------------------------------------------- the faces
  // Drawn by Flottille (`bot face --svg`), kept in memory until its next start: { <face key>: data url },
  // "" when it draws none (a look that is not a face).
  property var faces: ({})
  property var asked: ({})
  function faceKey(bot, expression) { return bot.key + " " + expression + " " + JSON.stringify(bot.appearance) }
  function face(bot, expression) {
    var drawn = faces[faceKey(bot, expression)]
    return drawn === undefined ? "" : drawn
  }
  function askFace(bot, expression) {
    if (!bot || !bot.appearance || bot.appearance.kind !== "face") return
    var key = faceKey(bot, expression)
    if (faces[key] !== undefined || asked[key]) return
    asked[key] = true
    call("", ["bot", "face", bot.id, "--size", "36", "--expression", expression, "--svg"], function(ok, text) {
      delete root.asked[key]
      // An expression this Flottille does not know, or a failure: the face shown before stays.
      if (!ok || text.indexOf("<svg") !== 0) return
      var next = Object.assign({}, root.faces)
      next[key] = "data:image/svg+xml;utf8," + encodeURIComponent(text)
      root.faces = next
    })
  }

  // Their moves (`bot face --sheet`): { <face key>: { source, width, height, columns, loops, scenes, pause, tempo } },
  // null when Flottille gives none. The pictures are files, in memory (runtime folder), under a
  // new name at each start of Flottille: Qt keeps a picture by its name.
  readonly property string sheetFolder: (Quickshell.env("XDG_RUNTIME_DIR") || "/nonexistent") + "/poste-flottille"
  property var sheets: ({})
  property real sheetRun: 0
  // { key, name, args, done: [] }, the first one being drawn: one at a time, a start asks for all.
  property var sheetQueue: []
  function sheet(bot, expression) { return sheets[faceKey(bot, expression)] || null }
  function askSheet(bot, expression, done) {
    if (!bot || !bot.appearance || bot.appearance.kind !== "face") { if (done) done(null); return }
    var key = faceKey(bot, expression)
    if (sheets[key] !== undefined) { if (done) done(sheets[key]); return }
    var waiting = sheetQueue.find(function(q) { return q.key === key && q.run === root.sheetRun })
    if (waiting) { if (done) waiting.done.push(done); return }
    var file = sheetFolder + "/" + sheetRun + "-" + Qt.md5(key) + ".png"
    sheetQueue.push({ key: key, run: sheetRun, file: file, done: done ? [done] : [],
      args: ["bot", "face", bot.id, "--sheet", file, "--size", "36", "--scale", "2", "--expression", expression, "--json"] })
    if (sheetQueue.length === 1) drawSheet()
  }
  function drawSheet() {
    var asked = sheetQueue[0]
    call("", asked.args, function(ok, text) {
      root.sheetQueue.shift()
      // Asked before Flottille started again: its new version may draw another face.
      if (asked.run === root.sheetRun) {
        var doc = ok ? root.json(text) : null
        var told = doc && doc.columns > 0 && doc.width > 0 && doc.height > 0 ? Scenes.read(doc) : null
        var next = Object.assign({}, root.sheets)
        next[asked.key] = told ? { source: "file://" + asked.file, width: doc.width, height: doc.height, columns: doc.columns,
                                   loops: doc.loops === true, scenes: told.scenes, pause: told.pause, tempo: told.tempo } : null
        root.sheets = next
        asked.done.forEach(function(done) { done(next[asked.key]) })
      }
      if (root.sheetQueue.length > 0) root.drawSheet()
    })
  }

  // ---------------------------------------------------------------- the opened bot
  // One card at a time, on one screen.
  property string openKey: ""
  property string openScreen: ""
  property bool peek: false      // only looked at, the mouse on its face (BotPeek.qml): not its card
  // What it said that was not seen when the card opened, or came since: { seq, text }, oldest first.
  // The card shows the last one; the conversation itself is read in Flottille.
  property var news: []
  property var latest: null      // the last thing it said, seen or not: { seq, text }
  property var unseen: []        // its notifications not read yet: { id, seq }
  property var questions: []     // the asks that wait: { seq, questions: [{ question, options, multiple }] }
  property var requests: []      // the approvals that wait, of the bot and of the sessions it leads
  property bool loaded: false
  property string problem: ""    // what Flottille said of the last action or reading
  property bool waitsRead: false // what it waits for is known: until then, nothing is written to a bot that asks
  // The bots an action is on its way to, by key: closing the card does not forget it.
  property var acting: ({})
  // Enough is known to say in a line what it has to say.
  readonly property bool sayable: loaded && (waitsRead || problem !== "" || (find(openKey) || {}).expression !== "asking")
  readonly property bool sending: acting[openKey] === true
  // What was being written, by field, kept while the card is closed.
  property var drafts: ({})

  function open(key, screen) { turnTo(key, screen, false) }
  function look(key, screen) { if (openKey === "" || peek) turnTo(key, screen, true) }
  function lookAway(key) { if (peek && openKey === key) close() }
  function turnTo(key, screen, only) {
    // Looked at, then clicked: what was read is there already.
    if (openKey === key && openScreen === screen) { peek = only; return }
    news = []
    latest = null
    unseen = []
    questions = []
    requests = []
    loaded = false
    problem = ""
    waitsRead = false
    peek = only   // first: who sees the bot open knows how
    openScreen = screen
    openKey = key
    var bot = find(key)
    watchFar(bot && bot.expression !== "offline" ? bot.machine : "")
    readDetail()
  }
  function close() {
    openKey = ""
    openScreen = ""
    peek = false
    watchFar("")
  }
  function keep(name, value) { if (JSON.stringify(root[name]) !== JSON.stringify(value)) root[name] = value }

  Timer { id: detailSoon; interval: 250; onTriggered: root.readDetail() }
  // The events of a bot's conversation are said on its own machine only: that one is watched too
  // while the card of a bot of it is open.
  property var farWatch: null
  function watchFar(machine) {
    if (farWatch) farWatch.destroy()
    farWatch = machine === "" ? null
      : farComponent.createObject(root, { command: program.concat(["--no-start", "--machine", machine, "watch"]), running: true })
  }
  Component {
    id: farComponent
    Process {
      stdout: SplitParser {
        onRead: function(line) {
          var bot = root.find(root.openKey)
          var match = bot ? root.watched.exec(line.slice(0, 160)) : null
          if (match && (match[1].indexOf("approval.") === 0 || (match[1].indexOf("agent.") === 0 && line.indexOf(bot.id) !== -1))) detailSoon.restart()
        }
      }
    }
  }

  function readDetail() {
    var bot = find(openKey)
    if (!bot) return
    var key = openKey
    var here = function() { return root.openKey === key }
    call(bot.machine, ["notifications", "--unread", "--json"], function(ok, text) {
      if (!here()) return
      var doc = ok ? root.json(text) : null
      if (!doc) { root.problem = ok ? "Its messages could not be read" : text; root.loaded = true; return }
      root.keep("unseen", (doc.notifications || []).filter(function(n) { return n.session === bot.id && (n.event || n.question) })
        .map(function(n) { return { id: n.id, seq: n.event || n.question } }))
      root.call(bot.machine, ["agent", "messages", bot.id, "--last", String(Math.min(60, Math.max(12, root.unseen.length + 6))), "--json"], function(ok, text) {
        if (!here()) return
        var doc = ok ? root.json(text) : null
        if (!doc || !Array.isArray(doc.messages)) { root.problem = ok ? "Its messages could not be read" : text; root.loaded = true; return }
        var seqs = root.unseen.concat(root.news).map(function(n) { return n.seq })
        root.keep("news", doc.messages.filter(function(m) { return m.from === "agent" && m.kind !== "question" && seqs.indexOf(m.seq) !== -1 })
          .map(function(m) { return { seq: m.seq, text: String(m.text || "") } }))
        var said = doc.messages.filter(function(m) { return m.from === "agent" }).pop()
        // A question: its words, without the list of its choices.
        root.keep("latest", said ? { seq: said.seq, text: said.questions && said.questions.length
          ? said.questions.map(function(q) { return q.question }).join("\n\n") : String(said.text || "") } : null)
        root.loaded = true
      })
    })
    call(bot.machine, ["agent", "tree", bot.id, "--json"], function(ok, text) {
      if (!here()) return
      var doc = ok ? root.json(text) : null
      if (!doc || !Array.isArray(doc.agents)) { root.problem = ok ? "What it waits for could not be read" : text; return }
      var ids = {}
      doc.agents.forEach(function(a) {
        ids[a.agent.id] = a.agent.title || ""
        if (a.agent.id === bot.id) root.keep("questions", (a.questions || []).map(function(q) {
          return { seq: q.seq, questions: q.questions && q.questions.length ? q.questions : [{ question: q.question }] }
        }))
      })
      root.call(bot.machine, ["approvals", "--json"], function(ok, text) {
        if (!here()) return
        var doc = ok ? root.json(text) : null
        if (!doc || !Array.isArray(doc.requests)) { root.problem = ok ? "Its requests could not be read" : text; return }
        root.waitsRead = true
        root.keep("requests", doc.requests.filter(function(r) { return ids[r.agent] !== undefined })
          .map(function(r) { return Object.assign({ session: r.agent === bot.id ? "" : ids[r.agent] }, r) }))
      })
    })
  }

  // Told by the card once the user could read it whole, never of a text it cut or did not show: its
  // face keeps calling for that one.
  function seen(seqs) {
    var bot = find(openKey)
    if (!bot) return
    markRead(bot, unseen.filter(function(n) { return seqs.indexOf(n.seq) !== -1 }))
  }
  function markRead(bot, list) {
    list.forEach(function(n) { root.call(bot.machine, ["notifications", "read", String(n.id)], null) })
    if (openKey === bot.key) unseen = unseen.filter(function(n) { return !list.some(function(m) { return m.id === n.id }) })
  }

  // One action at a time; done, the card closes unless the bot waits for something else; when Flottille refuses it, its sentence shows in the card and what was
  // written stays.
  function setActing(key, on) {
    var next = Object.assign({}, acting)
    if (on) next[key] = true
    else delete next[key]
    acting = next
  }
  // `done`: called once Flottille took it.
  function act(args, draft, answers, done) {
    var bot = find(openKey)
    if (!bot || sending) return
    var written = drafts[draft]
    var last = questions.length + requests.length <= (answers ? 1 : 0)
    setActing(bot.key, true)
    problem = ""
    call(bot.machine, args, function(ok, text) {
      root.setActing(bot.key, false)
      if (ok && done) done()
      if (ok && draft && root.drafts[draft] === written) root.clearDraft(draft)
      if (root.openKey !== bot.key) return
      if (!ok) root.problem = text
      else if (last) { root.close(); return }
      root.readDetail()
    })
  }
  signal draftCleared(string name)
  function clearDraft(name) {
    delete drafts[name]
    draftCleared(name)
  }
  function send(text, draft) {
    var bot = find(openKey), waiting = unseen
    if (!bot) return
    // Answered, so read; refused, its face keeps calling.
    act(["bot", "send", "--", bot.id, text], draft, false, function() { root.markRead(bot, waiting) })
  }
  function answer(ask, answers, draft) {
    var args = ["agent", "answer", find(openKey).id, "--question", String(ask.seq)]
    answers.forEach(function(a, i) { args.push("--answer=" + (answers.length > 1 ? (i + 1) + "=" : "") + a) })
    act(args, draft, true)
  }
  // Allowed as read: `words` names what was shown, Flottille refuses when the request changed since.
  function allow(request) { act(["approve", String(request.number), "--read", String(request.words)], "", true) }
  function deny(request) { act(["deny", String(request.number)], "", true) }

  // Its page in Flottille's window, of whichever machine it is.
  function openWindow(bot) {
    if (examples === "") Quickshell.execDetached(["sh", "-c", "command -v uwsm-app >/dev/null && exec uwsm-app -- flottille open \"$1\"; exec flottille open \"$1\"", "sh", bot.id])
    close()
  }
}
