import QtQuick

// A damped spring, stepped frame by frame: `value` goes toward `to`. Changing `to` during the
// movement keeps the speed, so an interrupted movement goes on without a jolt. Semi-implicit
// Euler at a fixed step of 1/240 s (a long frame counts at most 0.1 s); at rest when the
// speed and the distance both fall under `precision` (in the unit of the value).
// `snap(v)` puts the spring at rest on v, without movement; `push(v)` moves it to v and lets it
// come back.
Item {
  id: spring
  visible: false

  property real to: 0
  property real value: 0
  property real velocity: 0
  property real stiffness: 170
  property real damping: 18
  property real mass: 1
  property real precision: 0.05
  readonly property bool moving: frames.running

  function snap(v) {
    frames.stop()
    to = v
    value = v
    velocity = 0
  }
  // Moves the value to v and lets it go back toward `to`, with the speed it had.
  function push(v) {
    value = v
    wake()
  }
  function wake() {
    if (!frames.running && (Math.abs(value - to) >= precision || Math.abs(velocity) >= precision)) frames.start()
  }
  onToChanged: wake()
  Component.onCompleted: wake()

  property real pending: 0
  FrameAnimation {
    id: frames
    onTriggered: {
      var h = 1 / 240
      spring.pending += Math.min(frameTime, 0.1)
      var x = spring.value
      var v = spring.velocity
      while (spring.pending >= h) {
        spring.pending -= h
        var a = (-spring.stiffness * (x - spring.to) - spring.damping * v) / spring.mass
        v += a * h
        x += v * h
      }
      if (Math.abs(v) < spring.precision && Math.abs(x - spring.to) < spring.precision) {
        x = spring.to
        v = 0
        spring.pending = 0
        stop()
      }
      spring.velocity = v
      spring.value = x
    }
  }
}
