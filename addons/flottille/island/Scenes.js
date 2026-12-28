.pragma library
// The scenes of a face's sheet (`flottille bot face --sheet --json`), drawn by chance as its
// docs/reference/face.md says: each starts and ends at rest, so any may follow any other.

function between(range, chance) { return range[0] + (range[1] - range[0]) * chance }
function range(value, otherwise) {
  return Array.isArray(value) && value.length === 2 && value[0] >= 0 && value[1] >= value[0] ? value : otherwise
}

// { scenes, pause, tempo } of what Flottille answered, null when it holds nothing to play. Before
// 0.7.5 there was one `play` for the whole expression, over and over.
function read(doc) {
  var good = function(play) { return Array.isArray(play) && play.length > 0 }
  if (good(doc.play)) return { scenes: [{ weight: 1, play: doc.play }], pause: [0, 0], tempo: [1, 1] }
  var scenes = Array.isArray(doc.scenes) ? doc.scenes.filter(function(s) { return s && good(s.play) }) : []
  return scenes.length === 0 ? null : { scenes: scenes, pause: range(doc.pause, [2500, 8000]), tempo: range(doc.tempo, [1, 1]) }
}

// The scene after the one numbered `last`: another one, each as likely as its weight (0: only ever
// the first of its expression). -1 when there is none to play. `chance` is from 0 to 1, 1 left out.
function next(scenes, last, chance) {
  var weight = function(i) { return i === last ? 0 : Math.max(0, Number(scenes[i].weight) || 0) }
  var total = 0
  for (var i = 0; i < scenes.length; i++) total += weight(i)
  if (total === 0) return scenes[last] && scenes[last].weight > 0 ? last : -1
  var at = chance * total
  for (var j = 0; j < scenes.length; j++) {
    if (weight(j) === 0) continue
    at -= weight(j)
    if (at < 0) return j
  }
  return -1
}

// How long the first scene lasts at its slowest, in ms: a reaction plays it once. An older sheet
// that loops is cut where it is first back at rest.
function firstLength(sheet) {
  var play = sheet.scenes[0].play, ms = 0
  for (var i = 0; i < play.length; i++) {
    if (sheet.scenes.length === 1 && i > 0 && sheet.loops && play[i].image === 0) break
    ms += play[i].ms
  }
  return ms * sheet.tempo[1]
}
