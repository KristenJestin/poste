import QtQuick
import QtQuick.Effects
import "../components"
import "../components/NotificationMarkup.js" as NotificationMarkup

// The banner's notifications, centered under the island, in the manner of the Ding
// notification library: each card comes in from above as a 44 px circle holding only its
// icon, then opens on a spring into a pill sized to its text, which comes in out of a blur. A
// card whose content changes (sender update, same text again) morphs in place instead of
// leaving: the same text sent again shows "×2" on the card already there.
//
// Three cards at most on a screen, in a column: the most recent on top, the others slide down
// to make room for it, first for its circle, then for the card it opens into. Hovering the
// column pauses every countdown. A card shows its sender's buttons and, when it takes one, a
// written answer. A request (`stays`) does not expire: after bandeau.requestOpenTime it folds back
// into its circle, and a click unfolds it. The oldest wait, hidden and without a countdown, for a place
// to free up.
//
// The service (see Bandeau.qml) gives the model, the screen of each toast and, by present(row),
// what the card shows: { title, body, icon (image URL or ""), crop (image to crop),
// glyph, tile (tile background of a brand or ""), ink (glyph color on that tile),
// critical, buttons ([{ id, text }]), reply (takes a written answer), placeholder,
// stays (a request) }.
//
// The view keeps its own list of the displayed cards (`cards`), kept up to date from the
// service's model: a card that has left stays there for the time of its exit, then the view
// removes it. Each card reports its natural size; the view places them (`layout`) and each card
// follows its place on springs, so a movement interrupted by another goes on without a jolt.
Item {
  id: view
  required property var bandeau
  required property string screenName

  readonly property var source: bandeau.source
  // Ding's measures: the circle, the width a text may take.
  readonly property int circle: 44
  readonly property int maxTextWidth: 300
  // How far above its place a card starts: short, the island is right above.
  readonly property int rise: 20
  // "left" or "right": the cards are aligned on that edge of the view (the pill opens toward the
  // other side); otherwise centered.
  property string align: "center"
  // A longer body, once unfolded, scrolls.
  property real maxBodyHeight: 420

  // The window stays there as long as a card is displayed or leaving.
  readonly property bool live: cards.count > 0
  // Area taken by the cards, from the top of the view (area that takes the mouse).
  readonly property real cardsHeight: layout.height
  width: Math.max(circle, layout.width)
  height: layout.height

  // ---------------------------------------------------------------- the displayed list
  ListModel { id: cards }
  property int nextUid: 1
  property int cardsRev: 0

  // The rows of this screen grouped by what they show (same application, title and text: the
  // same notification sent again), three at most. A group keeps the key of its oldest row
  // (`anchor`): its card stays the same when a copy comes in, and in the same place (the groups
  // are ordered by their oldest row, the most recent first), so it never crosses the others.
  function wanted() {
    var src = source
    var out = []
    if (!src || !src.popupModel) return out
    var m = src.popupModel
    var byLook = {}
    // The card being written in keeps its place, however many come in.
    var held = writerKeys()
    var room = bandeau.maxNotifications - (held.length ? 1 : 0)
    var heldIn = false
    for (var i = 0; i < m.count; i++) {
      var row = m.get(i)
      var key = src.popupKey(row)
      if (!src.popupOnScreen(key, screenName)) continue
      var look = lookOf(row)
      // Two requests are never one card: each has its own answer.
      var same = String(row.app || "") + "\n" + look.title + "\n" + look.body + (look.stays ? "\n" + key : "")
      var group = byLook[same]
      if (group) {
        group.anchor = key
        group.anchorIndex = i
        group.keys.push(key)
        group.ids.push(String(row.originalId))
        continue
      }
      if (held.indexOf(key) >= 0) heldIn = true
      else if (out.length - (heldIn ? 1 : 0) >= room) continue
      group = { anchor: key, anchorIndex: i, newest: key, keys: [key], ids: [String(row.originalId)], look: look }
      byLook[same] = group
      out.push(group)
    }
    out.sort(function(a, b) { return a.anchorIndex - b.anchorIndex })
    return out
  }
  // What the card shows of a row: everything is copied, the card no longer reads the service.
  function lookOf(row) {
    var look = source.present(row) || {}
    return {
      title: String(look.title || "Notification"),
      body: NotificationMarkup.styled(look.body),
      icon: String(look.icon || ""),
      crop: !!look.crop,
      glyph: String(look.glyph || ""),
      tile: String(look.tile || ""),
      ink: String(look.ink || ""),
      critical: !!look.critical,
      buttons: JSON.stringify(look.buttons || []),
      reply: !!look.reply,
      placeholder: String(look.placeholder || ""),
      stays: !!look.stays,
      lifetime: Number(source.durationFor(row.urgency, row.expireTimeout)) || 0
    }
  }
  function fieldsOf(group, rank) {
    var f = group.look
    f.newestKey = group.newest
    f.keys = group.keys.join("\n")
    f.ids = "," + group.ids.join(",") + ","
    f.count = group.keys.length
    f.rank = rank
    return f
  }
  function sync() {
    var want = wanted()
    var byAnchor = {}
    for (var w = 0; w < want.length; w++) byAnchor[want[w].anchor] = w
    var taken = {}
    var orphans = []
    for (var c = 0; c < cards.count; c++) {
      var e = cards.get(c)
      if (e.leaving) continue
      if (byAnchor[e.entryKey] === undefined) { orphans.push(c); continue }
      taken[byAnchor[e.entryKey]] = true
      update(c, fieldsOf(want[byAnchor[e.entryKey]], byAnchor[e.entryKey]))
    }
    // A card whose rows are all gone takes over a new group that shares one of its
    // notifications (the sender replaced it): it morphs instead of leaving.
    for (var o = 0; o < orphans.length; o++) {
      var card = cards.get(orphans[o])
      var heir = -1
      for (var k = 0; k < want.length && heir < 0; k++) {
        if (taken[k]) continue
        for (var d = 0; d < want[k].ids.length; d++)
          if (card.ids.indexOf("," + want[k].ids[d] + ",") >= 0) { heir = k; break }
      }
      if (heir < 0) {
        cards.setProperty(orphans[o], "leaving", true)
        continue
      }
      taken[heir] = true
      cards.setProperty(orphans[o], "entryKey", want[heir].anchor)
      update(orphans[o], fieldsOf(want[heir], heir))
    }
    for (var n = 0; n < want.length; n++) {
      if (taken[n]) continue
      var entry = fieldsOf(want[n], n)
      entry.uid = nextUid++
      entry.entryKey = want[n].anchor
      entry.leaving = false
      cards.append(entry)
    }
    cardsRev++
  }
  function update(index, fields) {
    var e = cards.get(index)
    for (var name in fields)
      if (e[name] !== fields[name]) cards.setProperty(index, name, fields[name])
  }
  function drop(uid) {
    for (var c = 0; c < cards.count; c++)
      if (cards.get(c).uid === uid) { cards.remove(c); break }
    delete sizes[uid]
    if (writer === uid) writer = 0
    cardsRev++
  }
  // A click: the rows of the card are found again by their key in today's model. Opening
  // invokes the most recent and closes its copies; closing and expiring take them all.
  function act(entryKey, what) {
    var src = source
    if (!src || !src.popupModel) return
    var card = null
    for (var c = 0; c < cards.count; c++)
      if (cards.get(c).entryKey === entryKey && !cards.get(c).leaving) card = cards.get(c)
    if (!card) return
    var keys = card.keys.split("\n")
    var newest = card.newestKey
    for (var k = 0; k < keys.length; k++) {
      var i = indexOfKey(keys[k])
      if (i < 0) continue
      if (what === "invoke") {
        if (keys[k] === newest) src.invokePopupDefault(i)
        else src.closePopup(i)
      } else if (what === "close") src.closePopup(i)
      else src.expirePopup(i)
    }
  }
  // A button or the written answer (`action` "") of the most recent row; its copies close.
  function answer(entryKey, action, text) {
    var src = source
    if (!src || !src.popupModel) return
    for (var c = 0; c < cards.count; c++) {
      var card = cards.get(c)
      if (card.entryKey !== entryKey || card.leaving) continue
      var keys = card.keys.split("\n")
      var newest = card.newestKey
      if (!src.answerPopup(indexOfKey(newest), action, text)) return
      // A notification its sender keeps after an answer stays; its field closes.
      if (writer === card.uid) writer = 0
      for (var k = 0; k < keys.length; k++)
        if (keys[k] !== newest) src.closePopup(indexOfKey(keys[k]))
      return
    }
  }

  // The card whose written answer is open (its uid): the window gives the keyboard then.
  property int writer: 0
  readonly property bool writing: writer !== 0
  function stopWriting() { writer = 0 }
  function writerKeys() {
    for (var c = 0; writer !== 0 && c < cards.count; c++)
      if (cards.get(c).uid === writer) return cards.get(c).keys.split("\n")
    return []
  }
  onWriterChanged: {
    var keys = writerKeys()
    bandeau.writingKey = keys.length ? cards.get(cardOf(writer)).newestKey : ""
    queueSync()
  }
  function cardOf(uid) {
    for (var c = 0; c < cards.count; c++) if (cards.get(c).uid === uid) return c
    return -1
  }

  function indexOfKey(key) {
    var m = source.popupModel
    for (var i = 0; i < m.count; i++)
      if (source.popupKey(m.get(i)) === key) return i
    return -1
  }

  // One update per loop turn, whatever the number of changes.
  property bool syncQueued: false
  function queueSync() {
    if (syncQueued) return
    syncQueued = true
    Qt.callLater(function() {
      view.syncQueued = false
      view.sync()
    })
  }
  onSourceChanged: queueSync()
  onScreenNameChanged: queueSync()
  Component.onCompleted: queueSync()
  Connections {
    target: view.source ? view.source.popupModel : null
    ignoreUnknownSignals: true
    function onCountChanged() { view.queueSync() }
    function onDataChanged() { view.queueSync() }
    function onRowsMoved() { view.queueSync() }
    function onModelReset() { view.queueSync() }
  }
  Connections {
    target: view.source
    ignoreUnknownSignals: true
    function onPopupScreensRevChanged() { view.queueSync() }
  }
  // A toast without a known screen goes to the active screen.
  Connections {
    target: view.bandeau
    function onFocusedScreenChanged() { view.queueSync() }
  }

  // ---------------------------------------------------------------- the column
  // Size of each card (uid -> { w, h }), reported by the card: its circle until it opens, then
  // its natural size.
  property var sizes: ({})
  property int sizesRev: 0
  function report(uid, w, h) {
    var s = sizes[uid]
    if (s && s.w === w && s.h === h) return
    sizes[uid] = { w: w, h: h }
    sizesRev++
  }

  HoverHandler { id: columnHover }
  readonly property bool holds: columnHover.hovered || writing
  onHoldsChanged: bandeau.holdNotifications(screenName, holds)
  Component.onDestruction: bandeau.holdNotifications(screenName, false)
  readonly property bool paused: holds || bandeau.notificationsHeld

  // The place of each card that is not leaving (uid -> { y, w, h }), and the size of the whole.
  readonly property var layout: placeCards(cardsRev, sizesRev)
  function placeCards() {
    var order = []
    for (var c = 0; c < cards.count; c++) {
      var e = cards.get(c)
      if (!e.leaving) order.push({ uid: e.uid, rank: e.rank })
    }
    order.sort(function(a, b) { return a.rank - b.rank })
    var places = {}
    var y = 0
    var width = 0
    var height = 0
    for (var i = 0; i < order.length; i++) {
      var s = sizes[order[i].uid] || { w: circle, h: circle }
      places[order[i].uid] = { y: y, w: s.w, h: s.h }
      width = Math.max(width, s.w)
      height = y + s.h
      y += s.h + bandeau.gap
    }
    return { places: places, width: width, height: height }
  }

  Repeater {
    model: cards

    delegate: Item {
      id: card
      required property int uid
      required property string entryKey
      required property string newestKey
      required property string keys
      required property string ids
      required property int count
      required property int rank
      required property bool leaving
      required property string title
      required property string body
      required property string icon
      required property bool crop
      required property string glyph
      required property string tile
      required property string ink
      required property bool critical
      required property string buttons
      required property bool reply
      required property string placeholder
      required property bool stays
      required property double lifetime

      readonly property color tint: critical ? view.bandeau.colorUrgent : view.bandeau.colorAccent

      // ---------------------------------------------------- natural size
      TextMetrics { id: titleMetrics; font: titleText.font; text: card.title }
      TextMetrics { id: countMetrics; font: countText.font; text: countText.text }
      // A Text, not a TextMetrics: the body is markup.
      Text { id: bodyMetrics; visible: false; font: bodyText.font; text: card.body; textFormat: Text.StyledText }
      readonly property real textWidth: Math.ceil(Math.min(view.maxTextWidth, Math.max(
        titleMetrics.advanceWidth + (count > 1 ? countMetrics.advanceWidth + 6 : 0),
        body === "" ? 0 : bodyMetrics.implicitWidth,
        actions.active ? actions.naturalWidth : 0))) + 1
      // On hover, the pill widens for its close button.
      readonly property real naturalWidth: 46 + textWidth + 16 + (cardHover.hovered && unfolded && !leaving ? 30 : 0)
      readonly property real naturalHeight: Math.max(view.circle, Math.ceil(texts.implicitHeight) + 24)
      // What the column makes room for: the circle, then the card once open.
      function reportSize() {
        view.report(uid, unfolded ? naturalWidth : view.circle, unfolded ? naturalHeight : view.circle)
      }
      onNaturalWidthChanged: reportSize()
      onNaturalHeightChanged: reportSize()

      // ---------------------------------------------------- springs
      // Ding's springs for the entry (lands with a hint of overshoot) and the column (tight, no
      // wobble); the pill opens on a softer one than Ding's, so the change from circle to card
      // can be followed.
      Spring { id: enter; stiffness: 320; damping: 26; precision: 0.001 }
      Spring { id: shownWidth; stiffness: 170; damping: 22; value: view.circle; to: view.circle }
      Spring { id: shownHeight; stiffness: 170; damping: 22; value: view.circle; to: view.circle }
      Spring { id: reveal; stiffness: 170; damping: 22; precision: 0.001 }
      Spring { id: descent; stiffness: 170; damping: 22; precision: 0.001 }
      Spring { id: columnY; stiffness: 400; damping: 36 }
      Spring { id: iconPop; stiffness: 400; damping: 36; precision: 0.001 }

      // The place given by the view; a leaving card keeps its last one.
      readonly property var place: view.layout.places[uid]
      property bool opened: false
      // A request that waited long enough goes back to its circle; a click unfolds it.
      property bool folded: false
      readonly property bool unfolded: opened && !folded
      // On `unfolded` itself: a handler of `opened` would still read its old value.
      onUnfoldedChanged: {
        reportSize()
        reveal.to = unfolded ? 1 : 0
        restartLife()
      }
      // The buttons answer only once the card has been there, still, for a moment: a click meant
      // for what was under the mouse before must not answer.
      property bool armed: false
      // Longer while writing: what was asked just changed under the text.
      Timer { id: armTimer; interval: view.writer === card.uid ? 1500 : 400; onTriggered: card.armed = true }
      readonly property bool still: unfolded && !leaving && !columnY.moving
      onStillChanged: {
        armed = false
        armTimer.running = still
      }
      function follow() {
        if (!place) return
        columnY.to = place.y
        shownWidth.to = place.w
        shownHeight.to = place.h
      }
      onPlaceChanged: follow()
      onOpenedChanged: descentTimer.start()
      Component.onCompleted: {
        reportSize()
        if (place) columnY.snap(place.y)
        follow()
        enter.to = 1
        openTimer.start()
        iconTimer.start()
      }
      // The circle lands, its icon pops in and makes its gesture, then the circle opens.
      Timer { id: openTimer; interval: 700; onTriggered: card.opened = true }
      Timer { id: descentTimer; interval: 180; onTriggered: descent.to = 1 }
      Timer { id: iconTimer; interval: 100; onTriggered: { iconPop.to = 1; gestureTimer.start() } }
      Timer { id: gestureTimer; interval: 380; onTriggered: card.gesture() }

      // New content in place: the text comes back out of the blur, the icon makes its gesture.
      function refresh() {
        if (!opened || leaving) return
        actions.expanded = false
        folded = false
        armed = false
        if (still) armTimer.restart()
        reveal.push(0.35)
        gesture()
        restartLife()
      }
      onTitleChanged: refresh()
      onBodyChanged: refresh()
      onIconChanged: refresh()
      onCountChanged: refresh()
      onButtonsChanged: refresh()
      onLifetimeChanged: restartLife()

      // ---------------------------------------------------- exit
      property real leave: 0
      onLeavingChanged: if (leaving) {
        if (view.writer === uid) view.writer = 0
        life.stop()
        exit.start()
      }
      SequentialAnimation {
        id: exit
        NumberAnimation { target: card; property: "leave"; to: 1; duration: 150; easing.type: Easing.OutCubic }
        ScriptAction { script: view.drop(card.uid) }
      }

      // ---------------------------------------------------- lifetime
      // An animation over the whole duration, paused while the column is hovered, restarted
      // from the beginning when the content changes.
      property real remaining: 1
      NumberAnimation {
        id: life
        target: card
        property: "remaining"
        to: 0
        duration: Math.max(1, card.stays ? view.bandeau.requestOpenTime : card.lifetime)
        paused: running && view.paused
        onFinished: {
          if (card.leaving || card.remaining > 0.001) return
          if (card.stays) card.folded = true
          else view.act(card.entryKey, "expire")
        }
      }
      function restartLife() {
        life.stop()
        remaining = 1
        if (unfolded && !leaving && (stays || lifetime > 0)) {
          life.from = 1
          life.start()
        }
      }

      // ---------------------------------------------------- the card
      x: view.align === "left" ? 0 : view.align === "right" ? view.width - shownWidth.value : (view.width - shownWidth.value) / 2
      y: columnY.value - (1 - enter.value) * view.rise - leave * 12
      width: shownWidth.value
      height: shownHeight.value
      z: leaving ? -1 : 1
      opacity: Math.max(0, Math.min(1, enter.value)) * (1 - leave)
      transform: Scale {
        origin.x: card.width / 2
        origin.y: card.height / 2
        readonly property real s: (0.5 + 0.5 * enter.value) * (1 - 0.08 * card.leave)
        xScale: s
        yScale: s
      }
      // Exit: the card blurs while it fades.
      layer.enabled: leave > 0
      layer.effect: MultiEffect {
        blurEnabled: true
        blurMax: 16
        blur: card.leave * 0.25
      }

      HoverHandler { id: cardHover }

      BandeauSurface {
        anchors.fill: parent
        bandeau: view.bandeau
        radius: 22
      }

      MouseArea {
        anchors.fill: parent
        enabled: !card.leaving
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: Qt.PointingHandCursor
        onClicked: function(mouse) {
          if (card.folded && mouse.button === Qt.LeftButton) card.folded = false
          else view.act(card.entryKey, mouse.button === Qt.RightButton ? "close" : "invoke")
        }
      }

      // The content, laid out at its natural size, clipped to the shown size.
      Item {
        anchors.fill: parent
        clip: true

        // The icon: the image or the application's icon, otherwise the accent glyph (or the
        // brand's tile, Claude Code or Codex), in a 44 px square at the leading edge.
        Item {
          id: iconBox
          width: view.circle
          height: view.circle
          property real pulse: 1
          property real shake: 0

          // The ripple of the gesture.
          Rectangle {
            id: ring
            anchors.centerIn: parent
            width: 30; height: 30; radius: 15
            color: "transparent"
            border.width: 2
            border.color: card.tint
            opacity: 0
          }

          Item {
            id: tileItem
            width: 30; height: 30
            x: (parent.width - width) / 2 + iconBox.shake
            y: (parent.height - height) / 2
            scale: (0.25 + 0.75 * iconPop.value) * iconBox.pulse
            opacity: Math.max(0, Math.min(1, iconPop.value))
            readonly property bool hasImage: tileImage.status === Image.Ready
            readonly property bool branded: card.tile !== ""
            Rectangle {
              anchors.fill: parent
              radius: width / 2
              visible: tileItem.branded || !tileItem.hasImage
              color: tileItem.branded ? card.tile : view.bandeau.withAlpha(card.tint, 0.16)
            }
            Image {
              id: tileImage
              anchors.fill: parent
              source: tileItem.branded ? "" : card.icon
              sourceSize.width: 64
              sourceSize.height: 64
              fillMode: card.crop ? Image.PreserveAspectCrop : Image.PreserveAspectFit
              asynchronous: true
              visible: false
            }
            MultiEffect {
              anchors.fill: parent
              source: tileImage
              visible: !tileItem.branded && tileItem.hasImage
              maskEnabled: true
              maskSource: tileMask
            }
            Item {
              id: tileMask
              anchors.fill: parent
              layer.enabled: true
              visible: false
              Rectangle { anchors.fill: parent; radius: width / 2 }
            }
            // Folded: something still waits for an answer.
            Rectangle {
              z: 1
              x: parent.width - 8
              y: -1
              width: 9; height: 9; radius: 4.5
              color: view.bandeau.colorAccent
              opacity: card.folded ? 1 : 0
              Behavior on opacity { NumberAnimation { duration: 180 } }
            }
            Glyph {
              anchors.centerIn: parent
              visible: tileItem.branded || !tileItem.hasImage
              glyph: card.glyph || "󰂚"
              color: tileItem.branded ? card.ink : card.tint
              pixelSize: tileItem.branded ? 18 : 16
              fontFamily: view.bandeau.fontFamily
            }
          }
        }

        // The texts, at the right of the icon: they come in out of a blur, from the left; the
        // description rises after the title.
        Column {
          id: texts
          x: 46 - (1 - reveal.value) * 12
          y: 12
          width: card.textWidth
          spacing: 3
          opacity: Math.max(0, Math.min(1, reveal.value * 1.5 - 0.25))
          layer.enabled: reveal.value < 0.999
          layer.effect: MultiEffect {
            blurEnabled: true
            blurMax: 16
            blur: Math.max(0, 1 - reveal.value) * 0.6
          }

          Row {
            width: parent.width
            spacing: 6
            Text {
              id: titleText
              width: Math.min(implicitWidth, parent.width - (countText.visible ? countText.width + 6 : 0))
              text: card.title
              textFormat: Text.PlainText
              elide: Text.ElideRight
              // A request shows all it asks before it can be answered.
              wrapMode: card.stays ? Text.Wrap : Text.NoWrap
              maximumLineCount: card.stays ? (actions.expanded ? 1000 : 3) : 1
              color: view.bandeau.colorText
              font.family: view.bandeau.fontFamily
              font.pixelSize: 14
              font.weight: Font.DemiBold
            }
            // The same notification sent again.
            Text {
              id: countText
              visible: card.count > 1
              text: "×" + card.count
              color: view.bandeau.colorText
              opacity: 0.7
              font.family: view.bandeau.fontFamily
              font.pixelSize: 13
              font.features: { "tnum": 1 }
            }
          }
          NotificationBody {
            id: bodyText
            width: parent.width
            visible: text !== ""
            text: card.body
            lines: card.stays ? 12 : 3
            expanded: card.stays && actions.expanded
            maxHeight: view.maxBodyHeight
            color: view.bandeau.colorMuted
            font.family: view.bandeau.fontFamily
            font.pixelSize: 13
            transform: Translate { y: (1 - descent.value) * 12 }
          }
          NotificationActions {
            id: actions
            width: parent.width
            topPadding: 7
            visible: active
            buttons: card.buttons
            reply: card.reply
            placeholder: card.placeholder
            request: card.stays
            truncated: card.stays && (titleText.truncated || !bodyText.complete)
            armed: card.armed
            writing: view.writer === card.uid
            colorText: view.bandeau.colorText
            colorAccent: view.bandeau.colorAccent
            colorOnAccent: view.bandeau.colorSurface
            fontFamily: view.bandeau.fontFamily
            onWriteRequested: function(on) { view.writer = on ? card.uid : 0 }
            onAnswered: function(action, text) { view.answer(card.entryKey, action, text) }
          }
        }

      }

      // Close, on hover once the card is open (the pill widens for it; on the circle it would
      // cover the icon and take its click).
      Rectangle {
        visible: card.unfolded
        anchors.right: parent.right
        anchors.rightMargin: 9
        y: 9
        width: 26; height: 26; radius: 13
        color: view.bandeau.withAlpha(view.bandeau.colorText, closeMouse.containsMouse ? 0.16 : 0.07)
        opacity: cardHover.hovered && !card.leaving ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: 150 } }
        scale: closeMouse.pressed ? 0.96 : 1
        Glyph {
          anchors.centerIn: parent
          glyph: "󰅖"
          color: view.bandeau.colorText
          pixelSize: 12
          fontFamily: view.bandeau.fontFamily
        }
        MouseArea {
          id: closeMouse
          anchors.fill: parent
          enabled: !card.leaving
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: view.act(card.entryKey, "close")
        }
      }

      // ---------------------------------------------------- gesture
      // Ding's gestures: a critical card shakes, the others pulse with a ripple.
      function gesture() {
        if (critical) shakeAnim.restart()
        else {
          pulseAnim.restart()
          rippleAnim.restart()
        }
      }
      SequentialAnimation {
        id: pulseAnim
        NumberAnimation { target: iconBox; property: "pulse"; to: 1.14; duration: 180; easing.type: Easing.OutCubic }
        NumberAnimation { target: iconBox; property: "pulse"; to: 1; duration: 270; easing.type: Easing.InOutCubic }
      }
      ParallelAnimation {
        id: rippleAnim
        NumberAnimation { target: ring; property: "scale"; from: 1; to: 1.9; duration: 700; easing.type: Easing.OutCubic }
        NumberAnimation { target: ring; property: "opacity"; from: 0.55; to: 0; duration: 700; easing.type: Easing.OutCubic }
      }
      SequentialAnimation {
        id: shakeAnim
        NumberAnimation { target: iconBox; property: "shake"; to: -2.5; duration: 105 }
        NumberAnimation { target: iconBox; property: "shake"; to: 2.5; duration: 105 }
        NumberAnimation { target: iconBox; property: "shake"; to: -1.5; duration: 105 }
        NumberAnimation { target: iconBox; property: "shake"; to: 0; duration: 105 }
      }
    }
  }
}
