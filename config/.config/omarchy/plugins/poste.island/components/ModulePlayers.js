// Player card extras declared by modules: the `player` block of a module's island/island.json
// (see ModuleRegistry.qml). Pure functions, tested in tests/island/tst_module_players.qml.
.pragma library

function str(v) { return typeof v === "string" ? v : "" }

// The declaration of one module, or null when it is missing or has no bus name.
function declaration(module, block) {
  if (!block || typeof block !== "object" || str(block.bus) === "") return null
  return {
    module: module,
    bus: block.bus,
    quality: str(block.quality),
    starred: str(block.starred),
    like: Array.isArray(block.like) ? block.like.map(String) : [],
    launcher: str(block.launcher),
    app: str(block.app),
    queue: Array.isArray(block.queue) ? block.queue.map(String) : [],
    queuePlay: Array.isArray(block.queuePlay) ? block.queuePlay.map(String) : [],
    coverFile: str(block.coverFile)
  }
}

// What the card shows for an MPRIS player (its bus name and metadata), given the declarations.
// Without a matching declaration: no detail, no heart, no launcher.
function extras(players, bus, metadata) {
  var meta = metadata || {}
  var decl = null
  // The exact name, or the same name with an instance suffix (MPRIS allows `<name>.<instance>`).
  for (var i = 0; i < (players || []).length; i++) {
    var b = players[i].bus
    if (str(bus) !== "" && (bus === b || bus.indexOf(b + ".") === 0)) { decl = players[i]; break }
  }
  if (!decl) return { detail: "", hasAction: false, actionOn: false, like: [], launcher: "", app: "", queue: [], queuePlay: [], coverFile: "" }
  var hasAction = decl.starred !== "" && decl.like.length > 0
  return {
    detail: decl.quality !== "" ? String(meta[decl.quality] || "") : "",
    hasAction: hasAction,
    actionOn: hasAction && !!meta[decl.starred],
    like: hasAction ? decl.like : [],
    launcher: decl.launcher,
    app: decl.app,
    queue: decl.queue,
    queuePlay: decl.queuePlay,
    coverFile: decl.coverFile
  }
}

// The tracks after the current one in what the `queue` command printed
// ({ "current": <index from 0 or null>, "tracks": [{ "title", "artist", "cover", "cover_id" }] }),
// at most `max`: [{ pos (from 1, for `queuePlay`), title, artist, cover }]. A track without a
// `cover` file takes `coverFile` (a path where `%s` is its `cover_id`), if given. Anything else: [].
function upNext(text, max, coverFile) {
  var q
  try { q = JSON.parse(String(text || "")) } catch (e) { return [] }
  if (!q || !Array.isArray(q.tracks)) return []
  var cur = typeof q.current === "number" ? q.current : -1
  var out = []
  for (var i = cur + 1; i < q.tracks.length && out.length < max; i++) {
    var t = q.tracks[i] || {}
    if (str(t.title) === "") continue
    var cover = str(t.cover)
    if (cover === "" && str(coverFile).indexOf("%s") !== -1 && str(t.cover_id) !== "") cover = coverFile.replace("%s", t.cover_id)
    out.push({ pos: i + 1, title: t.title, artist: str(t.artist), cover: cover })
  }
  return out
}
