// What a screen's bar shows: its workspaces 1-10, then, after a separator,
// those of other screens parked here (an unplugged screen's that had no room
// in this one's block), one group per screen of origin. Each screen owns a
// block of ten global ids given by Omarchy (default/hypr/monitor-workspaces.lua):
// the block of a workspace is its tens, 1-10 block 0, 11-20 block 1, etc.
.pragma library

function numeric(a, b) { return a - b }

// Block of tens of a workspace: 0 for 1-10, 1 for 11-20…
function originSlot(id) {
  return Math.floor((id - 1) / 10)
}

// Connector -> block, from the file Omarchy keeps them in
// (~/.local/state/omarchy/monitors/workspaces): "<block>\t<connector>\t<screen>"
// per line, the connector empty for a screen unplugged.
function parseBlocks(text) {
  var blocks = {}
  var lines = String(text || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var fields = lines[i].split("\t")
    if (fields.length >= 3 && fields[1] !== "" && /^\d+$/.test(fields[0])) blocks[fields[1]] = Number(fields[0])
  }
  return blocks
}

// Block of a screen: the one Omarchy gave it, else, until Omarchy has written
// it, the block of the workspace it shows (as Omarchy's own bar does).
function screenBlock(blocks, name, activeId) {
  if (blocks && blocks[name] !== undefined) return blocks[name]
  return activeId > 0 ? originSlot(activeId) : 0
}

// Workspaces of the screen itself (global ids): 1-5 always, beyond them those that
// exist (windows) or the one displayed.
function ownIds(windowCounts, activeId, offset) {
  var list = [1, 2, 3, 4, 5]
  for (var key in windowCounts) {
    var local = Number(key) - offset
    if (local > 0 && local <= 10 && list.indexOf(local) === -1) list.push(local)
  }
  var shown = activeId - offset
  if (shown > 0 && shown <= 10 && list.indexOf(shown) === -1) list.push(shown)
  list.sort(numeric)
  return list.map(function(n) { return offset + n })
}

// Cells to draw: global ids, 0 for a separator. Each group of
// visiting workspaces starts with a separator.
function cells(windowCounts, activeId, offset, visiting) {
  var list = ownIds(windowCounts, activeId, offset)
  var guests = (visiting || []).slice().sort(numeric)
  var group = null
  for (var i = 0; i < guests.length; i++) {
    var slot = originSlot(guests[i])
    if (slot !== group) { list.push(0); group = slot }
    list.push(guests[i])
  }
  return list
}

// What to dispatch for a click on a workspace in a screen's bar. One of the
// screen's own block goes through Omarchy, which first brings it back if an
// unplug left it on another screen; a visiting one is focused where it is.
function focusExpression(id, block, screenName) {
  if (originSlot(id) === block)
    return "o.workspaces.focus(" + ((id - 1) % 10 + 1) + ", " + JSON.stringify(String(screenName)) + ")"
  return "hl.dsp.focus({ workspace = \"" + id + "\" })"
}
