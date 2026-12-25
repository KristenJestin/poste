.pragma library

// The state of a bot in words, for the opened card: a face says it alone.
var WORDS = {
  awake: "At rest", asleep: "Asleep", busy: "Working", thinking: "Working", waiting: "Waiting for its sessions",
  unread: "New message", asking: "Waiting for you", done: "Done", error: "Something failed",
  blocked: "Usage limit reached", loading: "Starting", offline: "Unreachable"
}
function words(expression) { return WORDS[expression] || "" }

// A bot's Markdown for Text.MarkdownText. Its words may quote anything, so no HTML tag and no
// picture is left to Qt, which would fetch its address: a character of no width after `<` and `!`
// keeps them as text, in a code block too. BotWords.qml takes it away once Qt has read them.
function markdown(text) {
  return String(text || "").replace(/</g, "<\u200b").replace(/!\[/g, "!\u200b[")
}

// Its beginning on a few lines, without the Markdown marks. For Text.PlainText only.
function plain(text) {
  return String(text || "").slice(0, 600).replace(/```\w*/g, "").replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/^\s*(#+|>|[-*+])\s+/gm, "").replace(/\*\*|__|`/g, "").replace(/\s+/g, " ").trim()
}

// The call of a request, one argument a line.
function call(request) {
  if (request.says && request.says.length) return request.says.join("\n")
  var out = []
  var call = request.call && typeof request.call === "object" ? request.call : {}
  for (var k in call) out.push((k === "line" || k === "path" ? "" : k + ": ") + (typeof call[k] === "string" ? call[k] : JSON.stringify(call[k])))
  return out.join("\n") || String(request.tool || "")
}
