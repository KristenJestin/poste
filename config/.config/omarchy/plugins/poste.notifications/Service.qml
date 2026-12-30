// Notification service for the omarchy shell.

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Services.Notifications
import qs.Commons

import "NotificationLogic.js" as NotificationLogic
import "components/AgentBrand.js" as AgentBrand
import "../poste.island/bandeau"

Item {
  id: service

  // Injected by omarchy-shell (the first-party service loader).
  property var shell: null

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  readonly property string home: Quickshell.env("HOME")
  // History + DND live under XDG_STATE_HOME: they're persistent user state
  // (the notifications received, the last-set DND preference), not
  // regeneratable cache that a `rm -rf ~/.cache` should wipe.
  readonly property string stateDir: home + "/.local/state/omarchy/"
  readonly property string settingsPath: stateDir + "notifications.json"
  // One file per on-screen popup, so live toasts survive shell restarts.
  // A file exists exactly as long as its popup is showing: written when the
  // toast appears, moved into historyDir when it expires, is dismissed, or is
  // acted upon.
  readonly property string popupStateDir: stateDir + "notifications/"
  // The notifications that already left the screen, one file each, trimmed to
  // the newest historyLimit. This directory IS the history: `showHistory`
  // replays exactly what has been moved in here.
  readonly property string historyDir: popupStateDir + "history/"
  // Copies of the avatars/images persisted entries reference - the sender's
  // originals don't outlive the notification (see persistablePopup). Each
  // copy lives and dies with the JSON file whose stem it carries.
  readonly property string imagesDir: popupStateDir + "images/"

  // Live Notification objects by originalId, kept OUT of the ListModels: a
  // QObject stored in a model role becomes a dangling C++ pointer when the
  // server destroys the notification (sender close, DND untrack, dismiss),
  // and the next read of that role segfaults in QQmlListModel::data. A JS
  // map only holds a wrapper, which degrades to a catchable error instead.
  property var liveRefs: ({})

  // PersistentProperties handles in-process QML reloads. The on-disk
  // notifications.json file is the cross-restart backstop - its `dnd` key
  // is hydrated into persisted.doNotDisturb on startup and written back via
  // a debounced save timer.
  PersistentProperties {
    id: persisted
    reloadableId: "omarchy-notifications"
    property bool doNotDisturb: false
    onDoNotDisturbChanged: {
      // Suppress the write that load-time hydration would otherwise trigger.
      if (service._hydrating) return
      service.scheduleSettingsSave()
    }
  }

  // Guards onDoNotDisturbChanged while we're hydrating from disk so the
  // hydration assignment doesn't immediately schedule a write-back.
  property bool _hydrating: false

  readonly property alias doNotDisturb: persisted.doNotDisturb

  function setDoNotDisturb(value) {
    persisted.doNotDisturb = !!value
  }

  // popupModel feeds the on-screen toast stack - the only model the service
  // keeps. Everything a toast leaves behind lives on disk under historyDir.
  //
  // Aliased as a property so consumers outside this Item's id scope can bind
  // to it. QML ids aren't visible to external consumers without the alias.
  property alias popupModel: popupModel
  ListModel { id: popupModel }

  // How many notifications the history directory keeps, and therefore how
  // many `showHistory` can replay.
  readonly property int historyLimit: 10

  readonly property int lowPopupDuration: Bandeau.notificationTime("low", 5)
  readonly property int normalPopupDuration: Bandeau.notificationTime("normal", 8)
  readonly property int maxPopupDuration: 30000
  readonly property int criticalPopupDuration: Bandeau.notificationTime("critical", 30)

  function durationFor(urgency, expireTimeout) {
    switch (urgency) {
    // Kris's patch: a critical one does not stay forever; if it is
    // missed, the island's dot turns red (unread important).
    case NotificationUrgency.Critical:
      return criticalPopupDuration
    case NotificationUrgency.Low:
      return Math.max(lowPopupDuration, Math.min(maxPopupDuration, requestedDuration(expireTimeout)))
    default:
      return Math.max(normalPopupDuration, Math.min(maxPopupDuration, requestedDuration(expireTimeout)))
    }
  }

  function requestedDuration(expireTimeout) {
    // FreeDesktop notification spec (and Quickshell) report expireTimeout in
    // milliseconds, so pass it through directly.
    var ms = Number(expireTimeout || 0)
    if (!isFinite(ms) || ms <= 0) return 0
    return Math.round(ms)
  }

  // DND bypass: only let through notifications we trust to be intentional
  // and rare.
  //   - omarchy-action: a user-action confirmation toast ("Theme changed",
  //     "Screenshot saved"). The user JUST did something - their feedback
  //     should show.
  //   - urgency=critical AND app_name=notify-send: bare-CLI emergency alerts.
  //     Trusted because it's almost always omarchy or system shell scripts -
  //     chat apps set app_name to their brand (Discord/Slack/Vesktop), which
  //     falls outside this rule.
  function shouldBypassDnd(notification) {
    return NotificationLogic.shouldBypassDnd(notification, NotificationUrgency.Critical)
  }

  function snapshotOf(notification) {
    return NotificationLogic.snapshotOf(notification, Date.now())
  }

  // A notification nobody looks back at:
  //   - the freedesktop `transient` hint is set ("popup only, don't store")
  //   - app_name is "notify-send" (the CLI default - means the sender
  //     didn't bother declaring an identity, so it's almost certainly
  //     ephemeral test/feedback noise)
  //   - app_name is "omarchy-action" (Omarchy's own user-action toasts -
  //     the user just triggered them)
  // Their toasts still land in history like any other once they've been on
  // screen; the distinction only decides whether a DND-silenced one is worth
  // recording at all.
  function isEphemeral(notification) {
    var transient = false
    try {
      transient = !!(notification.hints && notification.hints["transient"])
    } catch (e) { transient = false }
    return transient || NotificationLogic.isEphemeralApp(String(notification.appName || ""))
  }

  function handleNotification(notification) {
    // Shown by a module beside the clock: nothing here, no card, no sound, no history. It is let go
    // (never tracked): its sender is told it closed, as for one silenced by Do Not Disturb.
    if (Bandeau.claimed(notification.hints)) return
    // Without `tracked = true` the Notification object is destroyed as soon
    // as this signal handler returns, which would null out the `ref` we just
    // captured for the popup card.
    notification.tracked = true
    var snapshot = snapshotOf(notification)
    liveRefs[snapshot.originalId] = notification
    // The timestamp the popup is showing under: a retained notification that
    // its sender updates comes back as a new toast (see refreshPopup).
    var track = { timestamp: snapshot.timestamp }
    // Guard the delete: a newer notification may have reused this originalId
    // (freedesktop replaces_id) and taken over the map slot.
    notification.closed.connect(function(reason) {
      if (service.liveRefs[snapshot.originalId] === notification)
        delete service.liveRefs[snapshot.originalId]
      service.forgetRetained(notification)
      Qt.callLater(service.dropDeadRequests)
      if (reason === NotificationCloseReason.CloseRequested) service.markReadBySender(snapshot)
    })
    watchForUpdates(notification, snapshot.originalId, track)
    showNotification(notification, snapshot)
  }

  // A notification its sender takes back (CloseNotification) was read in the app: Discord,
  // T3 Code and others do it once the message is seen there, seconds or hours later. Its key
  // (the store's, NotificationLogic.imageStem) goes into a file the island reads, so it no longer
  // counts as unread; it stays in the history. The last 500 keys are kept.
  readonly property string readBySenderPath: home + "/.local/state/poste/notifications-read-by-sender"
  function markReadBySender(snapshot) {
    var key = String(snapshot.timestamp || 0) + "-" + String(snapshot.originalId || 0)
    Quickshell.execDetached(["bash", "-c",
      "mkdir -p \"$(dirname \"$1\")\" && { tail -n 499 \"$1\" 2>/dev/null; printf '%s\\n' \"$2\"; } > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"",
      "--", readBySenderPath, key])
  }

  // Put a tracked notification on screen, or into history when DND silences it.
  function showNotification(notification, snapshot) {
    // DND bypass rules: chat apps abuse urgency=critical to force
    // visibility, so critical alone isn't enough - we also require the
    // sender to be CLI-style. See shouldBypassDnd().
    if (service.doNotDisturb && !shouldBypassDnd(notification)) {
      // The toast never shows, so the only record a silenced notification
      // can leave is a history entry. Write it straight into history -
      // "what did I miss while silenced" is exactly what history is for.
      if (!isEphemeral(notification)) {
        writeSilenced(notification, snapshot)
        return
      }
      delete liveRefs[snapshot.originalId]
      notification.tracked = false
      return
    }

    // Sound (poste-sfx): only for the apps / urgencies listed in
    // ~/.config/poste-island/sounds/sounds.json; muted in Do Not Disturb mode.
    Quickshell.execDetached([Quickshell.env("HOME") + "/.config/omarchy/plugins/poste.island/bin/poste-sfx", "notification",
      "--app", String(notification.appName || ""),
      "--urgency", ["low", "normal", "critical"][Number(snapshot.urgency)] || "normal"])
    persistPopupFile(snapshot)
    // Qt.callLater avoids "QV4::Object::insertMember" crashes when a
    // Repeater is mid-incubation while we mutate its model.
    Qt.callLater(function() {
      removePopupsByOriginalId(snapshot.originalId, NotificationLogic.popupFileName(snapshot))
      service.claimScreen(snapshot)
      popupModel.insert(0, snapshot)
      // An update that arrived while the insert was deferred found no row to
      // write to, and a property that already changed will not change again.
      // Reading the object once the row exists catches up on it.
      service.refreshPopup(notification, snapshot.originalId, snapshot.timestamp)
    })
  }

  // Persist a silenced notification, held tracked until its content is
  // stable: untracking tells the sender its notification closed (Chromium
  // then deletes its avatar file), and a replaces_id update lands on this
  // object without a second onNotification - releasing on a stale snapshot
  // would drop it. Each catch-up write reuses the original file identity.
  function writeSilenced(notification, written) {
    writeHistoryFile(written, function() {
      var updated = null
      try {
        updated = NotificationLogic.replacementSnapshot(notification, written.originalId, written.timestamp)
      } catch (e) {
        // Torn down by the server while the write was queued.
      }
      if (updated && NotificationLogic.popupRowChanged(written, updated)) {
        service.writeSilenced(notification, updated)
        return
      }
      service.releaseSilenced(notification, written.originalId)
    })
  }

  // Let go of a DND-silenced notification once its history write has run.
  // The id may have been reused and the object torn down meanwhile.
  function releaseSilenced(notification, originalId) {
    if (liveRefs[originalId] === notification) delete liveRefs[originalId]
    try {
      notification.tracked = false
    } catch (e) {
      // Object already destroyed by the server - nothing left to release.
    }
  }

  // Everything the card draws. A change to any of these is a client updating
  // the notification in place, which is the only kind of update we ever hear
  // about after the popup exists.
  readonly property var updateSignals: [
    "summaryChanged", "bodyChanged", "appNameChanged", "appIconChanged",
    "imageChanged", "urgencyChanged", "expireTimeoutChanged", "hintsChanged",
    "actionsChanged", "hasInlineReplyChanged", "inlineReplyPlaceholderChanged"
  ]

  // A client that updates a notification through replaces_id does not produce
  // a second onNotification: the server writes the new content onto the object
  // we are already holding. The card draws a snapshot copied out of that
  // object - deliberately, since the object itself must stay out of the model
  // - so nothing reaches the screen until we copy it again.
  function watchForUpdates(notification, originalId, track) {
    function refresh() {
      if (!service.refreshPopup(notification, originalId, track.timestamp)) service.reshowRetained(notification, originalId, track)
    }

    for (var i = 0; i < updateSignals.length; i++) {
      var signal = notification[updateSignals[i]]
      if (signal && typeof signal.connect === "function") signal.connect(refresh)
    }
  }

  // Copy an update onto the popup still showing it. Returns false only when
  // the notification is still ours and no popup shows it any more.
  function refreshPopup(notification, originalId, timestamp) {
    // A newer notification may have taken this id over, and the object may
    // outlive its popup - in both cases there is nothing here to refresh.
    if (service.liveRefs[originalId] !== notification) return true

    var updated
    try {
      updated = NotificationLogic.replacementSnapshot(notification, originalId, timestamp)
    } catch (e) {
      // Object torn down by the server while the signal was in flight.
      return true
    }

    var roles = NotificationLogic.popupRoles()
    for (var i = 0; i < popupModel.count; i++) {
      var row = popupModel.get(i)
      if (!row || row.originalId !== originalId || row.timestamp !== timestamp) continue
      if (!NotificationLogic.popupRowChanged(row, updated)) return true
      for (var r = 0; r < roles.length; r++) popupModel.setProperty(i, roles[r], updated[roles[r]])
      // An update asks again: its time starts now, and the list reads it again.
      askedAt[popupKey(row)] = Date.now()
      offersRev++
      // The file name is the timestamp and id this popup was persisted under,
      // so the rewrite lands on the same file: a restart restores the version
      // last shown, and so does the copy that ends up in history.
      persistPopupFile(updated)
      return true
    }
    return false
  }

  // A restored row carries an id from the previous server generation, and
  // the new server hands out ids from 1 again - so a fresh notification
  // with the same originalId is a coincidence, not the same notification.
  // The timestamp (via the file name) disambiguates: it travels with the
  // row through every model and file round-trip.
  function isRestoredRow(row) {
    return !!row && !!restoredPopups[NotificationLogic.popupFileName(row)]
  }

  // A notification arriving under an originalId a popup on screen already
  // holds supersedes it, so that row leaves the screen. Its file is deleted
  // rather than archived: the row taking its place archives itself when it
  // goes, and history would otherwise hold two entries for what the sender
  // means as one notification.
  // keepFileName is the replacement's own file: a same-millisecond
  // replacement shares the replaced row's filename, and the new write is
  // already queued - deleting that path here would erase the replacement's
  // only file.
  function removePopupsByOriginalId(originalId, keepFileName) {
    for (var i = popupModel.count - 1; i >= 0; i--) {
      var row = popupModel.get(i)
      if (!row || row.originalId !== originalId) continue
      // Not a replaces_id match - see isRestoredRow. Removing it here
      // would silently kill a restored critical alert on an unrelated ping.
      if (isRestoredRow(row)) continue
      if (NotificationLogic.popupFileName(row) !== keepFileName) deletePopupFileFor(row)
      popupModel.remove(i)
    }
  }

  function dismissPopup(index) {
    removePopup(index, "dismiss")
  }

  // Kris's patch: closing a toast (cross, right click) also counts it as read,
  // like a click. Only a toast that expires by itself stays unread.
  function closePopup(index) {
    var entry = index >= 0 && index < popupModel.count ? popupModel.get(index) : null
    if (entry) markSeenUpTo(entry.timestamp)
    removePopup(index, "close")
  }

  function expirePopup(index) {
    removePopup(index, "expire")
  }

  // "over": the sender of a request stopped waiting, nothing is kept to answer.
  function removePopup(index, reason) {
    if (index < 0 || index >= popupModel.count) return
    var entry = popupModel.get(index)
    var originalId = entry ? entry.originalId : -1
    // A restored row has no live server object, and its old-generation id
    // may meanwhile belong to a fresh notification - resolving liveRefs by
    // id would dismiss that unrelated notification at the server.
    var restored = isRestoredRow(entry)
    var ref = !restored && originalId >= 0 ? liveRefs[originalId] : null
    // Read before the row goes: the model hands out a proxy, not a copy.
    var keep = !!ref && (reason === "expire" || reason === "close") && !entry.ephemeral
    var stem = entry ? NotificationLogic.imageStem(entry) : ""
    var shown = null
    if (keep) {
      shown = {}
      var roles = NotificationLogic.popupRoles()
      for (var r = 0; r < roles.length; r++) shown[roles[r]] = entry[roles[r]]
      shown.asked = askedAt[popupKey(entry)] || entry.timestamp
    }
    // The popup is leaving the screen - for any reason - so its file must not
    // survive to the next shell restart. It becomes the newest history entry
    // instead. Rows that never had a file (a history replay, the empty-history
    // placeholder) archive to nothing, which the move tolerates.
    if (entry) {
      archivePopupFileFor(entry)
      if (restored) delete restoredPopups[NotificationLogic.popupFileName(entry)]
    }
    if (entry) delete askedAt[popupKey(entry)]
    popupModel.remove(index)
    // A toast that expires or is closed, rather than clicked, keeps its
    // notification open at the server while it sits in the Notification
    // Center, so a click there can still run the sender's action (see
    // retainNotification).
    if (keep && retainNotification(stem, ref, shown)) return
    if (ref) {
      try {
        if (ref.tracked) {
          if ((reason === "expire" || reason === "over") && typeof ref.expire === "function") ref.expire()
          else ref.dismiss()
        }
      } catch (e) {
        // Object already torn down by the server - nothing to dismiss.
      }
    }
  }

  function clearPopups() {
    while (popupModel.count > 0) dismissPopup(0)
  }

  // ---------------------------------------------------- retained notifications
  //
  // Notifications whose toast left the screen without a click stay open at
  // the server, keyed by file stem (timestamp-originalId, the key the
  // Notification Center lists them under), so a click there runs the very
  // action the toast would have run. Chat apps (Discord, Slack) only open the
  // right conversation through that action, and forget it once told the
  // notification closed. So are those that can still be answered from the list
  // (buttons, a written answer), as long as their sender waits: a request, or
  // one with a time of its own. The others with buttons expire as before,
  // since a script may be waiting for that. The newest retainLimit entries; they die with the shell, after which a click
  // falls back to focusing the app.
  readonly property int retainLimit: 20
  // [{ stem, ref, shown, stale }], oldest first. `shown` is what the toast last drew. `stale`: its
  // sender asked something else since, so this entry answers nothing any more.
  // A notification its sender updated comes back under a new stem, and both
  // entries then point at the same ref: either one runs its action.
  property var retained: []

  function defaultActionOf(ref) {
    try {
      var actions = ref && ref.actions ? ref.actions : []
      for (var i = 0; i < actions.length; i++)
        if (actions[i] && actions[i].identifier === "default") return actions[i]
    } catch (e) {
      // Notification already torn down by the server.
    }
    return null
  }

  function retainNotification(stem, ref, shown) {
    try {
      var offers = NotificationLogic.parseOffers(NotificationLogic.offersOf(ref))
      var waits = !!offers && (offers.stays || Number(shown.expireTimeout) > 0)
      if (!ref.tracked || !(defaultActionOf(ref) || waits)) return false
    } catch (e) {
      return false
    }
    retained = retained.filter(function(item) { return item.stem !== stem })
      .concat([{ stem: stem, ref: ref, shown: shown }])
    while (retained.length > retainLimit) dropRetained(retained[0], true)
    return true
  }

  function retainedByStem(stem) {
    for (var i = 0; i < retained.length; i++)
      if (retained[i].stem === stem) return retained[i]
    return null
  }

  function latestRetained(ref) {
    for (var i = retained.length - 1; i >= 0; i--)
      if (retained[i].ref === ref) return retained[i]
    return null
  }

  // The notification closed at the server: nothing is left to hold.
  function forgetRetained(ref) {
    retained = retained.filter(function(item) { return item.ref !== ref })
  }

  function closeRetained(ref, expired) {
    forgetRetained(ref)
    try {
      if (ref.tracked) {
        if (expired && typeof ref.expire === "function") ref.expire()
        else ref.dismiss()
      }
    } catch (e) {
      // Object already torn down by the server - nothing to close.
    }
  }

  // Let go of one entry; the notification closes with its last entry.
  function dropRetained(item, expired) {
    retained = retained.filter(function(other) { return other !== item })
    if (!item.stale && !latestRetained(item.ref)) closeRetained(item.ref, expired)
  }

  // The sender updated a retained notification in place (replaces_id): for
  // the user that is a new message, so it comes back as a new toast, unless
  // nothing it draws changed.
  function reshowRetained(notification, originalId, track) {
    var item = latestRetained(notification)
    if (!item) return
    var snapshot
    try {
      snapshot = NotificationLogic.replacementSnapshot(notification, originalId, Date.now())
    } catch (e) {
      return
    }
    if (!NotificationLogic.popupRowChanged(item.shown, snapshot)) return
    track.timestamp = snapshot.timestamp
    retained = retained.map(function(old) {
      return old.ref === notification ? { stem: old.stem, ref: old.ref, shown: old.shown, stale: true } : old
    })
    showNotification(notification, snapshot)
  }

  // A click on an entry of the Notification Center: run what a click on its
  // toast runs. False when there is nothing left to run, and the caller
  // falls back to its own handling. A toast still on screen that carries a
  // command is left to the caller too, which only lets a file be opened.
  function invokeStored(stem) {
    stem = String(stem || "")
    for (var i = 0; i < popupModel.count; i++) {
      var row = popupModel.get(i)
      if (!row || NotificationLogic.imageStem(row) !== stem) continue
      if (NotificationLogic.parseExecArgv(row.execArgv)) return false
      invokePopupDefault(i)
      return true
    }
    var item = retainedByStem(stem)
    // Without a "default" action a click answers nothing: the buttons stay.
    if (!item || !defaultActionOf(item.ref)) return false
    var invoked = invokeDefaultAction(item.ref)
    closeRetained(item.ref, false)
    return invoked
  }

  // The entry was removed from the Notification Center.
  function releaseStored(stem) {
    var item = retainedByStem(String(stem || ""))
    if (item) dropRetained(item, false)
  }

  function releaseAllStored() {
    while (retained.length > 0) closeRetained(retained[0].ref, false)
  }

  // ---------------------------------------------------- answers
  //
  // A button or a written answer, from the card (index in popupModel) or from
  // the list (stem). True when the sender got it. The notification then
  // closes, unless its sender said it stays after an action ("resident").
  function answer(ref, id, text) {
    try {
      if (!ref || !ref.tracked) return false
      if (id === "") {
        if (!ref.hasInlineReply || String(text).trim() === "") return false
        ref.sendInlineReply(String(text))
        return true
      }
      var actions = ref.actions || []
      for (var i = 0; i < actions.length; i++) {
        if (!actions[i] || actions[i].identifier !== id) continue
        actions[i].invoke()
        return true
      }
    } catch (e) {
      console.warn("notifications: answer failed:", e)
    }
    return false
  }
  function isResident(ref) {
    try { return !!ref.resident } catch (e) { return false }
  }
  function rowOf(originalId, timestamp) {
    for (var i = 0; i < popupModel.count; i++) {
      var row = popupModel.get(i)
      if (row.originalId === originalId && row.timestamp === timestamp) return i
    }
    return -1
  }
  // `id` "" sends `text` as the written answer.
  function answerPopup(index, id, text) {
    if (index < 0 || index >= popupModel.count) return false
    var row = popupModel.get(index)
    if (isRestoredRow(row)) return false
    var entry = { originalId: row.originalId, timestamp: row.timestamp }
    var ref = liveRefs[entry.originalId]
    var resident = isResident(ref)
    if (!answer(ref, id, text)) return false
    markSeenUpTo(entry.timestamp)
    // Found again: answering closed it at the server, which may have moved the rows.
    if (!resident) dismissPopup(rowOf(entry.originalId, entry.timestamp))
    return true
  }
  function answerStored(stem, id, text) {
    stem = String(stem || "")
    for (var i = 0; i < popupModel.count; i++)
      if (NotificationLogic.imageStem(popupModel.get(i)) === stem) return answerPopup(i, id, text)
    var item = retainedByStem(stem)
    if (!item || item.stale || !item.shown.offers) return false
    var resident = isResident(item.ref)
    if (!answer(item.ref, id, text)) return false
    if (!resident) closeRetained(item.ref, false)
    return true
  }
  // What an entry of the list can still answer, with the text it answers (the list's own may be
  // older): { buttons, reply, placeholder, stays, summary, body } or null. Reads `retained`,
  // `offersRev` and the count of popupModel, so a binding on it follows them.
  property int offersRev: 0
  function storedOffers(stem) {
    var rev = offersRev
    stem = String(stem || "")
    for (var i = 0; i < popupModel.count; i++) {
      var row = popupModel.get(i)
      if (row && NotificationLogic.imageStem(row) === stem) return offersWithText(row)
    }
    var item = retainedByStem(stem)
    return item && !item.stale ? offersWithText(item.shown) : null
  }
  function offersWithText(row) {
    var offers = NotificationLogic.parseOffers(row.offers)
    if (!offers) return null
    offers.summary = String(row.summary || "")
    offers.body = NotificationLogic.sanitizeBody(row.body, row.app, row.appIcon)
    return offers
  }

  // A request stays until it is answered; when its sender gave a time, it
  // leaves at that time, from the screen or from the list, and it leaves when
  // its sender takes it back: a button nobody listens to any more must not be
  // offered. The one being answered in writing waits for the end of the writing.
  // popupKey -> when it was last asked, for those updated since they appeared.
  property var askedAt: ({})
  function dropDeadRequests() {
    var now = Date.now()
    for (var i = popupModel.count - 1; i >= 0; i--) {
      var row = popupModel.get(i)
      if (!row || !row.offers || popupKey(row) === Bandeau.writingKey) continue
      if (!isRestoredRow(row) && !liveRefs[row.originalId]) removePopup(i, "dismiss")
      else if (waitsForAnswer(row) && NotificationLogic.askOver(row, askedAt[popupKey(row)] || row.timestamp, now)) removePopup(i, "over")
    }
    var over = retained.filter(function(item) { return !item.stale && NotificationLogic.askOver(item.shown, item.shown.asked, now) })
    if (over.length === 0) return
    over.forEach(function(item) {
      // One that a click still opens (a chat) only loses its buttons.
      if (NotificationLogic.parseOffers(item.shown.offers).opens) item.shown.offers = ""
      else service.dropRetained(item, true)
    })
    offersRev++
  }
  Timer {
    interval: 2000
    repeat: true
    running: popupModel.count > 0 || service.retained.length > 0
    onTriggered: service.dropDeadRequests()
  }

  function invokeDefaultAction(ref) {
    var action = defaultActionOf(ref)
    if (!action) return false
    try {
      action.invoke()
      return true
    } catch (e) {
      console.warn("invoke default failed:", e)
      return false
    }
  }

  // Run the popup's click action, then dismiss. Omarchy's own toasts carry the
  // action as an argv vector in the `execArgv` role (see execArgvFromHints),
  // which the persistence files preserve, so restored toasts stay clickable.
  // Third-party clients register a libnotify action under the canonical
  // identifier "default" instead; that one only works while the sender is live.
  function invokePopupDefault(index) {
    if (index < 0 || index >= popupModel.count) return
    var entry = popupModel.get(index)
    if (entry) markSeenUpTo(entry.timestamp)

    // Run the argv (via Util.execArgv, no shell interpretation). Detached so it
    // outlives the shell, which installer toasts depend on: they restart it.
    var argv = NotificationLogic.parseExecArgv(entry ? entry.execArgv : "")
    if (argv) {
      Util.execArgv(argv)
      dismissPopup(index)
      return
    }
    // Restored rows have no live actions, and looking up liveRefs by their
    // old-generation id could fire an unrelated fresh notification's action.
    var ref = entry && !isRestoredRow(entry) ? liveRefs[entry.originalId] : null
    // A request without a "default" action: closing it here would answer for
    // the user, so the click only goes to the app and the card stays.
    var offers = entry ? NotificationLogic.parseOffers(entry.offers) : null
    if (offers && offers.stays && !offers.opens) {
      focusApp(entry)
      return
    }
    // A notification already torn down by the server falls through to focus.
    var invoked = invokeDefaultAction(ref)
    // Chat apps (Slack, Discord, Vesktop, etc.) rarely register a "default"
    // libnotify action - they just expect clicking the notification to
    // focus their window. Fall back to focusing the sending app by class so
    // that click-to-jump actually works.
    if (!invoked) focusApp(entry)
    dismissPopup(index)
  }

  // Try to focus an existing Hyprland window matching the notification's
  // sender. The helper handles case-insensitive class matching.
  function focusApp(entry) {
    if (!entry || !entry.app) return
    focusAppProc.command = [
      service.omarchyPath + "/bin/omarchy-hyprland-focus-app",
      String(entry.app)
    ]
    focusAppProc.running = true
  }

  Process { id: focusAppProc; running: false }

  Process {
    id: ensureDirsProc
    command: ["mkdir", "-p", service.stateDir, service.popupStateDir, service.historyDir, service.imagesDir]
    running: false
  }

  // ---------------------------------------------------- popup persistence
  //
  // Mirror every on-screen popup to its own file under popupStateDir so
  // toasts survive shell restarts (notably the restart `omarchy-update`
  // performs). Writes, moves and deletes go through one serialized queue: a
  // burst of replaces_id updates must not race a single reused Process, and
  // ordering guarantees a delete issued after a write wins.

  // Popups restored from a previous shell process, keyed by their file
  // name (timestamp-originalId) since ids alone repeat across server
  // generations. The replaces_id handling and liveRefs lookups must not
  // match these rows against fresh notifications.
  property var restoredPopups: ({})

  // Entries are either { command, done } for a file job or { read: true } for
  // a replay's directory read. Queueing the read rather than running it beside
  // the queue is what makes it a barrier: it takes its place in line, so the
  // history it sees is the one that existed when the replay was asked for.
  // Everything queued after it - a clear, an archive, a silenced write - waits
  // for it, and no amount of later traffic can push it back.
  property var popupFileQueue: []

  // Done callback of the job popupFileProc is currently running.
  property var runningPopupFileJobDone: null

  function enqueuePopupFileJob(command, done) {
    popupFileQueue = popupFileQueue.concat([{ command: command, done: done || null }])
    runNextPopupFileJob()
  }

  function enqueueHistoryRead() {
    popupFileQueue = popupFileQueue.concat([{ read: true }])
    runNextPopupFileJob()
  }

  function runNextPopupFileJob() {
    if (readHistoryProc.running || popupFileProc.running) return
    if (popupFileQueue.length === 0) return

    var job = popupFileQueue[0]
    popupFileQueue = popupFileQueue.slice(1)

    if (job.read) {
      startHistoryRead()
      return
    }

    popupFileProc.command = job.command
    service.runningPopupFileJobDone = job.done || null
    popupFileProc.running = true
  }

  Process {
    id: popupFileProc
    running: false
    onExited: {
      var done = service.runningPopupFileJobDone
      service.runningPopupFileJobDone = null
      if (done) {
        try {
          done()
        } catch (e) {
          console.warn("notifications: file job callback failed:", e)
        }
      }
      service.runNextPopupFileJob()
    }
  }

  // Consumes the remaining args as from/to pairs. Bounded read into a temp
  // file, validated, then renamed into place: the source path is
  // sender-controlled and may grow, block, or become a FIFO mid-copy, and
  // must neither hang the serialized queue nor fill the state dir.
  readonly property string copyImagesScript:
    "while (( $# >= 2 )); do\n" +
    "  if [[ -f $1 ]] && timeout 5 head -c 5242881 -- \"$1\" > \"$2.tmp\" 2>/dev/null &&\n" +
    "     (( $(stat -c%s -- \"$2.tmp\") <= 5242880 )); then mv -f -- \"$2.tmp\" \"$2\"; else rm -f -- \"$2.tmp\"; fi\n" +
    "  shift 2\n" +
    "done\n"

  // Kris's patch: clicking a toast counts it as read. The Notification Center
  // (jankeesvw) only knows a 'seen' moment: it is advanced up to this
  // toast (it and those that arrived before become read), never backwards.
  function markSeenUpTo(timestamp) {
    var ts = Math.floor(Number(timestamp) || 0)
    if (ts <= 0) return
    Quickshell.execDetached(["bash", "-c",
      "nc=\"$1\"; [ -x \"$nc\" ] || exit 0; cur=$(\"$nc\" seen | jq -r '.seen // 0'); " +
      "[ \"$2\" -gt \"${cur:-0}\" ] && \"$nc\" seen \"$2\" >/dev/null",
      "--", Quickshell.env("HOME") + "/.config/omarchy/plugins/jankeesvw.notification-center/bin/notification-center", String(ts)])
  }

  function persistPopupFile(snapshot) {
    // Kris's patch: an ephemeral notification leaves no file; the
    // Notification Center (jankeesvw) therefore does not pick it up in
    // the history, and it does not count as unread.
    if (snapshot && snapshot.ephemeral) return
    // The JSON travels as an argument, not through shell interpolation, so
    // summaries/bodies with quotes or backticks can't break the command. The
    // mkdir guards notifications that arrive before ensureDirsProc has run.
    // Copies run before the JSON referencing them, while the source exists.
    var persistable = NotificationLogic.persistablePopup(snapshot, imagesDir)
    var command = ["bash", "-c",
      "mkdir -p \"$1\" \"$2\" || exit 0\n" +
      "dir=\"$1\" json=\"$3\" name=\"$4\"\n" +
      "shift 4\n" +
      copyImagesScript +
      "printf '%s\\n' \"$json\" > \"$dir/$name\"", "--",
      popupStateDir,
      imagesDir,
      NotificationLogic.serializePopup(persistable.entry, NotificationUrgency.Normal),
      NotificationLogic.popupFileName(snapshot)]
    for (var i = 0; i < persistable.copies.length; i++)
      command.push(persistable.copies[i].from, persistable.copies[i].to)
    enqueuePopupFileJob(command)
  }

  function deletePopupFileFor(row) {
    if (!row) return
    // History replays and the "no recent notifications" placeholder never
    // had a file - rm -f on the computed paths is a harmless no-op there.
    enqueuePopupFileJob(["bash", "-c",
      "rm -f \"$1/$2.json\" \"$3/$2\"-*", "--",
      popupStateDir, NotificationLogic.imageStem(row), imagesDir])
  }

  // ---------------------------------------------------- history
  //
  // A popup that leaves the screen keeps its file - it just moves one level
  // down, into historyDir. Trimming happens right there in the same shell
  // job: the names sort numerically by their leading millisecond timestamp,
  // so everything but the newest historyLimit files is the tail to drop,
  // image copies included. Callers set $hist, $limit and $imgs first.
  readonly property string trimHistoryScript:
    "ls -1 \"$hist\" 2>/dev/null | sort -n | head -n \"-$limit\" | while IFS= read -r stale; do rm -f \"$hist/$stale\" \"$imgs/${stale%.json}\"-*; done"

  function archivePopupFileFor(row) {
    if (!row) return
    // A history replay or the empty-history placeholder has no file to move;
    // the failed mv leaves the history untouched, trimming included. Image
    // copies stay put - live and archived entries share imagesDir.
    enqueuePopupFileJob(["bash", "-c",
      "mkdir -p \"$1\" || exit 0\n" +
      "hist=\"$1\" limit=\"$2\" imgs=\"$5\"\n" +
      "mv -f \"$4/$3\" \"$1/$3\" 2>/dev/null || exit 0\n" +
      trimHistoryScript, "--",
      historyDir,
      String(historyLimit),
      NotificationLogic.popupFileName(row),
      popupStateDir,
      imagesDir])
  }

  // Record a notification that never made it to the screen (DND silenced it),
  // straight into history. Same file format as an archived popup, so the
  // replay can't tell the two apart.
  //
  // A silenced notification is untracked the moment it arrives, so the server
  // has nothing left for a later replaces_id to replace and hands the sender a
  // fresh id instead. Every update from a chatty thread is therefore its own
  // notification here, and several can sit in the ten slots together - there
  // is no id to recognize them by, and guessing from app and summary would
  // merge genuinely separate messages.
  function writeHistoryFile(entry, done) {
    if (!entry) {
      if (done) done()
      return
    }
    var persistable = NotificationLogic.persistablePopup(entry, imagesDir)
    var command = ["bash", "-c",
      "mkdir -p \"$1\" \"$5\" || exit 0\n" +
      "hist=\"$1\" limit=\"$2\" name=\"$3\" json=\"$4\" imgs=\"$5\"\n" +
      "shift 5\n" +
      copyImagesScript +
      "printf '%s\\n' \"$json\" > \"$hist/$name\" || exit 0\n" +
      trimHistoryScript, "--",
      historyDir,
      String(historyLimit),
      NotificationLogic.popupFileName(entry),
      NotificationLogic.serializePopup(persistable.entry, NotificationUrgency.Normal),
      imagesDir]
    for (var i = 0; i < persistable.copies.length; i++)
      command.push(persistable.copies[i].from, persistable.copies[i].to)
    enqueuePopupFileJob(command, done)
  }

  function clearHistory() {
    enqueuePopupFileJob(["bash", "-c",
      "for f in \"$1\"/*.json; do\n" +
      "  [[ -e $f ]] || continue\n" +
      "  stale=\"${f##*/}\"\n" +
      "  rm -f \"$f\" \"$2/${stale%.json}\"-*\n" +
      "done", "--", historyDir, imagesDir])
  }

  // A restart can kill a queued job between its cp and its JSON write,
  // leaving copies no JSON-derived cleanup can name. Swept at startup,
  // through the queue so in-flight copies aren't mistaken for orphans.
  function sweepOrphanImages() {
    enqueuePopupFileJob(["bash", "-c",
      "for img in \"$3\"/*; do\n" +
      "  [[ -e $img ]] || continue\n" +
      "  [[ $img == *.tmp ]] && { rm -f -- \"$img\"; continue; }\n" +
      "  stem=\"${img##*/}\"\n" +
      "  stem=\"${stem%-*}\"\n" +
      "  [[ -e $1/$stem.json || -e $2/$stem.json ]] || rm -f \"$img\"\n" +
      "done", "--", popupStateDir, historyDir, imagesDir])
  }

  Process {
    id: readHistoryProc
    running: false
    // Let the file queue go again, whatever the read did - a failed or empty
    // read must not leave archives and clears parked behind it forever.
    onExited: service.runNextPopupFileJob()
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.replayHistory(text)
    }
  }

  // Toasts that were on screen when the replay was asked for. The clear in
  // replayHistory archives them, but the directory read is already in flight
  // by then, so they're handed over in memory instead of being waited for.
  property var replayCarryOver: []

  // Set from the moment a read is queued until it starts, so a second
  // showHistory while one is still waiting its turn doesn't queue another.
  property bool historyReadQueued: false

  // Re-show what's in historyDir as toasts. The read goes through the file
  // queue and its own subprocess, so the replay lands in replayHistory once
  // the work queued ahead of it has finished.
  function showRecentHistory() {
    if (readHistoryProc.running || service.historyReadQueued) return "ok"
    service.replayCarryOver = liveRowsForReplay()
    service.historyReadQueued = true
    enqueueHistoryRead()
    return "ok"
  }

  function startHistoryRead() {
    service.historyReadQueued = false
    readHistoryProc.command = ["bash", "-c",
      "awk 1 \"$1\"/*.json 2>/dev/null || true", "--", historyDir]
    readHistoryProc.running = true
  }

  // Copy the on-screen rows out of the model. The placeholder from an earlier
  // empty replay carries originalId -1 and is not a notification, so it is
  // left behind rather than replayed as one. The replay dismisses these
  // notifications, and senders delete their images on close - so the carried
  // rows point at the persisted copies, like the archived files they join.
  function liveRowsForReplay() {
    var rows = []
    for (var i = 0; i < popupModel.count; i++) {
      var row = popupModel.get(i)
      if (!row || row.originalId < 0 || waitsForAnswer(row)) continue
      rows.push(NotificationLogic.persistablePopup({
        id: row.id,
        originalId: row.originalId,
        app: row.app,
        appIcon: row.appIcon,
        summary: row.summary,
        body: row.body,
        image: row.image,
        glyph: row.glyph || "",
        execArgv: row.execArgv || "",
        urgency: row.urgency,
        timestamp: row.timestamp
      }, imagesDir).entry)
    }
    return rows
  }

  function waitsForAnswer(row) {
    var offers = NotificationLogic.parseOffers(row ? row.offers : "")
    return !!offers && offers.stays
  }

  function replayHistory(raw) {
    var rows = NotificationLogic.historyRows(
      raw, service.replayCarryOver, NotificationUrgency.Normal, service.historyLimit)
    service.replayCarryOver = []

    // Replaying nothing at all looks like a dead keybinding, so say so.
    if (rows.length === 0) {
      var placeholder = {
        id: -1,
        originalId: -1,
        app: "omarchy-action",
        appIcon: "",
        summary: "No recent notifications",
        body: "",
        image: "",
        glyph: "󰂚",
        execArgv: "",
        offers: "",
        urgency: NotificationUrgency.Low,
        expireTimeout: 0,
        timestamp: Date.now()
      }
      service.claimScreen(placeholder)
      popupModel.insert(0, placeholder)
      return
    }

    // The requests stay: a replay must not answer them.
    for (var c = popupModel.count - 1; c >= 0; c--)
      if (!waitsForAnswer(popupModel.get(c))) dismissPopup(c)
    // Rows arrive newest-first, and index 0 is the top of the toast stack.
    for (var i = 0; i < rows.length; i++) {
      // Replayed rows are restored rows: their notification died with the
      // sender long ago, so they must never resolve to a live server object
      // that has since been handed their old id.
      service.restoredPopups[NotificationLogic.popupFileName(rows[i])] = true
      service.claimScreen(rows[i])
      popupModel.append(rows[i])
    }
  }

  Process {
    id: restorePopupsProc
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: service.restorePopups(text)
    }
  }

  function restorePopups(raw) {
    var entries = NotificationLogic.parsePopupFiles(raw, NotificationUrgency.Normal)
    var now = Date.now()
    var live = []
    for (var i = 0; i < entries.length; i++) {
      var entry = entries[i]
      var duration = durationFor(entry.urgency, entry.expireTimeout)
      if (NotificationLogic.popupExpired(entry, duration, now)) {
        // It would have expired on screen had the shell kept running, so it
        // gets archived exactly like an expiry that happened while it did.
        archivePopupFileFor(entry)
        continue
      }
      // Survivors restart with a full lifetime on purpose: shell restarts
      // are rare, and a full look after the restart flicker beats resuming
      // a toast with a second left on its clock. The reset is persisted as
      // an absolute deadline so a second restart while the toast is still
      // on screen judges it by the reset clock, not the original timestamp.
      if (duration > 0) {
        entry.deadline = now + duration
        persistPopupFile(entry)
        // deadline is persistence metadata, not a model role - fresh rows
        // never carry it, and ListModel roles must stay consistent.
        delete entry.deadline
      }
      live.push(entry)
    }
    if (live.length === 0) return

    Qt.callLater(function() {
      for (var j = 0; j < live.length; j++) {
        var restored = live[j]
        // A notification received while the restore was reading the dir can
        // already occupy this originalId with the same timestamp - then it
        // IS this entry, live with its own file, and must be left alone. A
        // different timestamp is indistinguishable between a genuine
        // cross-restart replaces_id and a new-generation id coincidence, so
        // show both: a briefly duplicated toast beats silently dropping a
        // restored critical alert.
        var duplicate = false
        for (var k = 0; k < popupModel.count; k++) {
          var row = popupModel.get(k)
          if (row && row.originalId === restored.originalId && row.timestamp === restored.timestamp) {
            duplicate = true
            break
          }
        }
        if (duplicate) continue
        // Append (entries are newest-first) so restored toasts stack in
        // their original order below anything that just arrived. Restored
        // popups have no liveRefs entry - the server object died with the
        // old shell - so dismissal and action fallbacks degrade gracefully.
        service.restoredPopups[NotificationLogic.popupFileName(restored)] = true
        service.claimScreen(restored)
        popupModel.append(restored)
      }
    })
  }

  // ---------------------------------------------------- settings persistence

  FileView {
    id: settingsFile
    path: service.settingsPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: service.loadSettings(text())
    // First-run: the file doesn't exist yet. Without this branch,
    // `settingsLoaded` stays false forever and `scheduleSettingsSave` becomes
    // a no-op - so the file is never created and the DND preference vanishes
    // on shell restart.
    onLoadFailed: service.loadSettings("")
  }

  Timer {
    id: settingsSaveTimer
    interval: 200
    repeat: false
    onTriggered: service.flushSettings()
  }

  function scheduleSettingsSave() {
    if (!service.settingsLoaded) return
    settingsSaveTimer.restart()
  }

  property bool settingsLoaded: false

  function loadSettings(raw) {
    // FileView can fire onLoaded more than once during startup - the implicit
    // preload when `path` resolves, plus the explicit `settingsFile.reload()`
    // in Component.onCompleted can both end up calling here.
    if (service.settingsLoaded) return

    var parsed = NotificationLogic.parseSettings(raw)
    if (parsed.error) console.warn("notifications: settings parse failed:", parsed.errorMessage || "")

    if (parsed.dnd !== null) {
      service._hydrating = true
      persisted.doNotDisturb = parsed.dnd
      service._hydrating = false
    }

    service.settingsLoaded = true
    // Versions before the history moved into its own directory kept every
    // notification in here. Rewrite once so that dead payload doesn't sit in
    // the file until the next DND toggle happens to clear it.
    if (parsed.legacy) service.scheduleSettingsSave()
  }

  function flushSettings() {
    settingsFile.setText(JSON.stringify({ version: 3, dnd: persisted.doNotDisturb }, null, 2) + "\n")
  }

  Component.onCompleted: {
    Bandeau.attachNotifications(service)
    ensureDirsProc.running = true
    // Once mkdir has had a tick, load the existing settings file. FileView
    // surfaces an empty string when the file doesn't exist; loadSettings
    // handles that path.
    Qt.callLater(function() {
      settingsFile.reload()
      // Re-show popups that were on screen when the previous shell died.
      // The glob-through-bash tolerates a missing/empty dir (first run).
      // awk 1 (not cat) so a torn file missing its trailing newline can't
      // glue itself onto the next file and take a valid popup down with it.
      restorePopupsProc.command = ["bash", "-c",
        "awk 1 \"$1\"/*.json 2>/dev/null || true", "--", service.popupStateDir]
      restorePopupsProc.running = true
      // Safe beside the restore read: it only re-persists entries whose
      // JSON exists, exactly the images the sweep keeps.
      service.sweepOrphanImages()
    })
  }

  // ---------------------------------------------------- IPC

  IpcHandler {
    target: "notifications"

    function dndState(): string {
      return service.doNotDisturb ? "on" : "off"
    }

    function toggleDnd(): string {
      service.setDoNotDisturb(!service.doNotDisturb)
      return dndState()
    }

    function setDnd(value: string): string {
      var v = String(value || "").toLowerCase()
      var on = v === "true" || v === "1" || v === "on" || v === "yes"
      service.setDoNotDisturb(on)
      return dndState()
    }

    function isDnd(): string {
      return dndState()
    }

    // Replay the notifications that have been moved into the history dir.
    function showHistory(): string {
      return service.showRecentHistory()
    }

    // `clear` forgets the recorded history; the toasts on screen stay put.
    function clear(): string {
      service.clearHistory()
      return "ok"
    }

    function dismissAll(): string {
      service.clearPopups()
      return "ok"
    }

    // Dismiss the most recent popup.
    function dismissOne(): string {
      if (popupModel.count === 0) return "none"
      service.dismissPopup(0)
      return "ok"
    }

    // Fire the default action on the most recent popup, then dismiss it.
    function invokeLast(): string {
      if (popupModel.count === 0) return "none"
      service.invokePopupDefault(0)
      return "ok"
    }

    // Take a toast off the screen by summary substring, used by the
    // first-run notifications once their action has been clicked.
    function dismiss(summary: string): string {
      var needle = String(summary || "")
      if (!needle) return "none"
      var hit = false
      for (var i = popupModel.count - 1; i >= 0; i--) {
        var row = popupModel.get(i)
        if (row && String(row.summary || "").indexOf(needle) !== -1) {
          service.dismissPopup(i)
          hit = true
        }
      }
      return hit ? "ok" : "none"
    }

    function ping(): string { return "ok" }
  }

  // ---------------------------------------------------- server

  NotificationServer {
    id: server
    keepOnReload: false
    imageSupported: true
    actionsSupported: true
    // Drawn by the banner and the list (poste.island/components/NotificationMarkup.js), where a
    // link is only its text.
    bodyMarkupSupported: true
    bodyHyperlinksSupported: false
    inlineReplySupported: true
    persistenceSupported: true

    onNotification: function(notification) {
      service.handleNotification(notification)
    }
  }

  // -------------------------------------------------------------- popup UI
  //
  // Kris: the toasts are drawn by the banner (poste.island/bandeau), stacked just under
  // the island, with the OSD and the dictated text. The service registers its model there and keeps all the
  // logic: which screen a toast goes to, how long it stays, what a click does.

  // The toasts all go to one screen, whatever has the focus, unless the island's settings say
  // otherwise (Bandeau.qml, shownScreen): the middle one from left to right, the laptop's included
  // (a laptop between two screens is the primary one); of two, the external one.
  // Virtual screens (HEADLESS, Navette's) never, nor one another machine took (Bandeau.ownScreens).
  readonly property string primaryScreenName: {
    var list = Bandeau.ownScreens.filter(function(s) { return !/^(HEADLESS|FALLBACK)/.test(String(s.name)) })
    if (!list.length) list = Bandeau.ownScreens.slice()
    if (!list.length) return ""
    list.sort(function(a, b) { return (a.x + a.width / 2) - (b.x + b.width / 2) })
    var mid = Math.floor((list.length - 1) / 2)
    // An even count: of the two middle ones, the one that is not the laptop's.
    if (list.length % 2 === 0 && String(list[mid].name).startsWith("eDP")) mid++
    return String(list[mid].name)
  }

  // A toast belongs to the screen it appeared on and stays there until it
  // leaves (its countdown keeps running), even when the screens change.
  // Kept outside the model so its roles stay unchanged.
  property var popupScreens: ({})
  property int popupScreensRev: 0
  function popupKey(row) { return String(row.originalId) + ":" + String(row.timestamp) }
  function claimScreen(row) {
    if (popupModel.count === 0) popupScreens = ({})
    popupScreens[popupKey(row)] = Bandeau.shownScreen("notifications") || "*"
    popupScreensRev++
  }
  function popupOnScreen(key, screenName) {
    var owner = popupScreens[key]
    if (owner === "*") return true
    var known = false
    for (var i = 0; i < Quickshell.screens.length; i++)
      if (String(Quickshell.screens[i].name) === owner) known = true
    // Unknown owner (screen unplugged): today's primary screen.
    if (!known) return primaryScreenName === "" || primaryScreenName === String(screenName)
    return owner === String(screenName)
  }

  // What the banner card shows for a row of the model (see NotificationView.qml):
  // the brand tile (Claude Code, Codex), otherwise the image or the application's icon, otherwise
  // the glyph; the body without image tags. An icon name the theme does not have counts as no
  // icon: Qt would draw its "missing" checkerboard.
  function present(row) {
    var brand = AgentBrand.brand(row.summary, row.app, row.appIcon)
    var image = fileUrl(String(row.image || ""))
    var offers = NotificationLogic.parseOffers(row.offers) || {}
    return {
      buttons: offers.buttons || [],
      reply: !!offers.reply,
      placeholder: String(offers.placeholder || ""),
      stays: !!offers.stays,
      title: String(row.summary || row.app || "Notification"),
      body: NotificationLogic.sanitizeBody(row.body, row.app, row.appIcon),
      icon: brand ? "" : (image.length > 0 ? image : themedIcon(row.appIcon)),
      crop: image.length > 0,
      glyph: brand ? brand.glyph : String(row.glyph || ""),
      tile: brand ? brand.tile : "",
      ink: brand ? brand.ink : "",
      critical: row.urgency === NotificationUrgency.Critical
    }
  }
  function fileUrl(value) {
    // A theme icon by name (notify-send -i gives one as the image): only if the theme has it.
    if (value.indexOf("image://icon/") === 0) return Quickshell.iconPath(value.slice(13).split("?")[0], true)
    if (value.indexOf("file://") === 0 || value.indexOf("image://") === 0) return value
    if (value.charAt(0) === "/") return Util.fileUrl(value)
    return value
  }
  function themedIcon(value) {
    value = String(value || "")
    if (value === "") return ""
    if (value.indexOf("file://") === 0 || value.indexOf("image://") === 0 || value.charAt(0) === "/") return fileUrl(value)
    return Quickshell.iconPath(value, true)
  }

  Component.onDestruction: Bandeau.detachNotifications(service)
}
