import QtQuick
import QtTest
import "../../addons/flottille/island/Scenes.js" as Scenes

// The scenes of a bot's face: which one comes next, and the answers of older Flottilles.
TestCase {
  name: "FlottilleScenes"

  readonly property var play: [{ image: 0, ms: 100 }, { image: 1, ms: 200 }, { image: 0, ms: 50 }]

  function test_reads_scenes() {
    var told = Scenes.read({ scenes: [{ name: "taps", weight: 3, play: play }, { weight: 1, play: [] }], pause: [10, 20], tempo: [0.9, 1.2] })
    compare(told.scenes.length, 1)
    compare(told.pause, [10, 20])
    compare(told.tempo, [0.9, 1.2])
    compare(Scenes.firstLength(Object.assign({ loops: true }, told)), 300 * 1.2)
  }

  function test_reads_the_older_answer() {
    var told = Scenes.read({ play: play })
    compare(told.scenes.length, 1)
    compare(told.pause, [0, 0])
    compare(Scenes.next(told.scenes, 0, 0.5), 0)
    compare(Scenes.firstLength(Object.assign({ loops: true }, told)), 300)
    compare(Scenes.firstLength(Object.assign({ loops: false }, told)), 350)
  }

  function test_nothing_to_play() {
    compare(Scenes.read({}), null)
    compare(Scenes.read({ scenes: [] }), null)
  }

  function test_next_is_another_by_weight() {
    var scenes = [{ weight: 3 }, { weight: 2 }, { weight: 1 }]
    compare(Scenes.next(scenes, 0, 0), 1)
    compare(Scenes.next(scenes, 0, 0.6), 1)
    compare(Scenes.next(scenes, 0, 0.7), 2)
    compare(Scenes.next(scenes, 1, 0.99), 2)
    compare(Scenes.next(scenes, 2, 0), 0)
  }

  function test_no_weight_is_only_ever_first() {
    var scenes = [{ weight: 0 }, { weight: 1 }]
    compare(Scenes.next(scenes, 0, 0), 1)
    compare(Scenes.next(scenes, 1, 0), 1)
    compare(Scenes.next([{ weight: 0 }], 0, 0), -1)
    compare(Scenes.next([{ weight: 0 }, { weight: 0 }], 0, 0.5), -1)
  }
}
