.pragma library

// The body of a notification, from the freedesktop markup (<b> <i> <u> <a> <img>, entities) to
// what Text.StyledText draws. The text comes from any application, so nothing of it reaches Qt as
// it is: only bold, italic, underline and line breaks are written out again, bare, images and
// links lose their tag (a link keeps its text), and every other `<`, `>` and `&` is escaped. A
// broken or unknown tag therefore shows as text, and no address is ever fetched.
var KEPT = { b: "b", strong: "b", i: "i", em: "i", u: "u" }
var ENTITIES = { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", nbsp: "\u00a0" }
// A quoted value may hold a `>`.
var TOKEN = /<(\/?)(b|strong|i|em|u|br|a|img)(?:\s(?:"[^"]*"|'[^']*'|[^<>"'])*|\/)?>/gi

function decode(text) {
  return text.replace(/&(?:#(\d{1,7})|#x([0-9a-f]{1,6})|([a-z]+));/gi, function(whole, dec, hex, name) {
    if (name) return ENTITIES[name.toLowerCase()] || whole
    var code = dec ? parseInt(dec, 10) : parseInt(hex, 16)
    if (code === 9 || code === 10 || code === 13) return String.fromCharCode(code)
    var valid = code >= 32 && code <= 0x10ffff && !(code >= 0xd800 && code <= 0xdfff)
    return valid ? String.fromCodePoint(code) : whole
  })
}

function escape(text) {
  return decode(text)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
    .replace(/\r\n|\r|\n/g, "<br/>")
    // StyledText folds tabs and runs of spaces, a bare U+00A0 included: only the entity holds
    // its place.
    .replace(/\t/g, "    ")
    .replace(/ {2,}/g, function(run) { return " " + "&nbsp;".repeat(run.length - 1) })
    .replace(/\u00a0/g, "&nbsp;")
}

function styled(body) {
  var text = String(body || "")
  var out = ""
  var open = []
  var last = 0
  var match
  TOKEN.lastIndex = 0
  while ((match = TOKEN.exec(text)) !== null) {
    out += escape(text.slice(last, match.index))
    last = match.index + match[0].length
    var name = match[2].toLowerCase()
    if (name === "br") { out += "<br/>"; continue }
    var tag = KEPT[name]
    if (!tag) continue
    if (!match[1]) {
      open.push(tag)
      out += "<" + tag + ">"
      continue
    }
    // Closed in order, whatever the sender did: the ones opened inside are closed, then reopened.
    var at = open.lastIndexOf(tag)
    if (at < 0) continue
    var inner = open.slice(at + 1)
    for (var i = inner.length - 1; i >= 0; i--) out += "</" + inner[i] + ">"
    out += "</" + tag + ">"
    for (var j = 0; j < inner.length; j++) out += "<" + inner[j] + ">"
    open = open.slice(0, at).concat(inner)
  }
  out += escape(text.slice(last))
  while (open.length) out += "</" + open.pop() + ">"
  // Nothing to read: no line at all.
  if (out.replace(/<[^>]*>|&nbsp;|\s/g, "") === "") return ""
  // A space at the start of a line is folded too.
  return out.replace(/(^|<br\/>) /g, "$1&nbsp;")
}
