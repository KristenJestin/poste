import QtQuick

// The tabs of a browser that play beside the one it announces (Island.qml: root.browserTabs).
// A browser whose tabs are all announced (bin/poste-browser-tabs) needs no line here: each has its
// player, tied to its stream the same way.
// Firefox and its family give a single MPRIS player for the whole browser, whatever the number
// of tabs playing; but each tab has its own PipeWire stream, named after the page. So the player
// is tied to the stream that bears its title, and the others are listed here: a title, a volume
// and a mute, nothing more (no pause: only the browser could do it).
Item {
  id: root
  required property var host
  property var players: []

  // The streams to show, as PipeWire nodes, in the order they started.
  property var tabs: []

  function isFamily(p) { return !!p && /^org\.mpris\.MediaPlayer2\.(firefox|poste_tab)\b/.test(String(p.dbusName || "")) }
  // The player of a single tab.
  function isTab(p) { return !!p && String(p.dbusName || "").indexOf("org.mpris.MediaPlayer2.poste_tab.") === 0 }
  function norm(s) { return String(s || "").toLowerCase().replace(/\s+/g, " ").trim() }
  function mediaName(n) { return n && n.properties ? String(n.properties["media.name"] || "") : "" }
  // A paused tab keeps its stream for a while, corked.
  function playing(n) { return !!n && !!n.properties && String(n.properties["pulse.corked"]) !== "true" }

  // "(3) Some video - YouTube": the count of unread notifications goes, the site is set apart.
  function parts(n) {
    // "AudioStream": a page that does not say its name (a private window).
    var name = mediaName(n).replace(/^\(\d+\+?\)\s*/, "").replace(/^AudioStream$/, "").trim()
    var m = name.match(/^(.*\S)\s+[-|–]\s+(YouTube|YouTube Music|Twitch|SoundCloud|Vimeo|Dailymotion|Netflix)$/)
    return m ? { title: m[1], site: m[2] } : { title: name, site: "" }
  }
  function titleOf(n) { return parts(n).title || appOf(n) }
  function appOf(n) { return n && n.properties ? String(n.properties["application.name"] || "") : "" }
  function sourceOf(n) { var s = parts(n).site; return s ? appOf(n) + "  ·  " + s : appOf(n) }

  // The stream of the tab the browser announces, null when nothing tells which one it is.
  function own(p) {
    var mine = host.appStreamsOf(p), title = norm(p.trackTitle)
    var page = norm(p.metadata && p.metadata["poste:page"])
    var named = page === "" ? [] : mine.filter(function(n) { return norm(mediaName(n)) === page })
    if (named.length === 0 && title !== "") named = mine.filter(function(n) { return norm(mediaName(n)).indexOf(title) !== -1 })
    for (var i = 0; i < named.length; i++) if (playing(named[i])) return named[i]
    if (named.length > 0) return named[0]
    // A page can announce another title than its own: alone to play, it is the one.
    var live = mine.filter(playing)
    return p.isPlaying && live.length === 1 ? live[0] : null
  }
  // What the volume of the player's card acts on.
  function streamsOf(p) {
    var one = own(p)
    return one ? [one] : p.isPlaying && !isTab(p) ? host.appStreamsOf(p) : []
  }

  readonly property var family: players.filter(isFamily)
  readonly property var all: {
    var out = []
    family.forEach(function(p) { host.appStreamsOf(p).forEach(function(n) { if (out.indexOf(n) === -1) out.push(n) }) })
    return out
  }
  readonly property var others: {
    var owned = family.map(own)
    return all.filter(function(n) { return playing(n) && owned.indexOf(n) === -1 })
  }

  // Only what lasts: a page's short sound, or a title that changes a moment before the other,
  // must not make a line appear and go.
  property int settle: 2000
  property var since: ({})          // node id → when it was first among the others
  property var known: ({})          // node id → when its stream appeared
  onOthersChanged: Qt.callLater(refresh)
  onAllChanged: Qt.callLater(refresh)
  Timer { id: again; interval: 250; onTriggered: root.refresh() }
  function refresh() {
    var now = Date.now(), next = {}, out = [], pending = false
    others.forEach(function(n) {
      next[n.id] = since[n.id] || now
      if (now - next[n.id] >= settle) out.push(n)
      else pending = true
    })
    since = next
    out.sort(function(a, b) { return next[a.id] - next[b.id] || a.id - b.id })
    if (out.length !== tabs.length || out.some(function(n, i) { return n !== tabs[i] })) tabs = out

    var seen = {}
    all.forEach(function(n) {
      seen[n.id] = known[n.id] || now
      if (now - seen[n.id] >= settle) return
      pending = true
      // PipeWire gives a new stream the last state of its application: without this, a video
      // opened after a tab was muted here would start silent, and the muted one could come back.
      if (n.audio && mutedApps[appOf(n)]) {
        var wanted = !!mutedNames[mediaName(n)]
        if (n.audio.muted !== wanted) n.audio.muted = wanted
      }
    })
    known = seen
    if (pending) again.restart()
  }

  property var mutedApps: ({})
  property var mutedNames: ({})
  function toggleMute(n) {
    if (!n || !n.audio) return
    var muted = !n.audio.muted
    n.audio.muted = muted
    if (muted) { mutedApps[appOf(n)] = true; mutedNames[mediaName(n)] = true }
    else forget(n)
  }
  function forget(n) { delete mutedNames[mediaName(n)] }
}
