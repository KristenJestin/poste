import QtQuick

// One ask of a bot: its questions with their choices, and a written answer for each. A single
// question with one choice to make is answered by the click; otherwise the choices are lit and
// Send gives them all at once, as Flottille takes them. The single choice is made from the keyboard
// too (`key`): its number lights it, Enter gives it, anything else goes to the written answer.
Column {
  id: block
  required property var host
  required property var service
  required property var ask
  required property string botKey
  signal escaped()
  readonly property bool quick: ask.questions.length === 1 && !ask.questions[0].multiple
  spacing: 12

  // The choice lit by its number, and the character that key would have written.
  property int lit: -1
  property string litText: ""
  readonly property bool keyed: quick && !!ask.questions[0].options && ask.questions[0].options.length > 0 && ask.questions[0].options.length < 10
  function key(event) {
    if (!keyed || service.sending || (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) return
    var options = ask.questions[0].options
    // By its place on the keyboard: a French one writes `é` there without Shift.
    var n = /^[1-9]$/.test(event.text) ? Number(event.text) : event.nativeScanCode >= 10 && event.nativeScanCode <= 18 ? event.nativeScanCode - 9 : 0
    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
      if (lit === -1) return
      service.answer(ask, [String(options[lit].label || options[lit])], "")
    } else if (n > 0 && n <= options.length) { lit = n - 1; litText = event.text }
    else if (event.key === Qt.Key_Backspace) lit = -1
    else if (event.text >= " ") { items.itemAt(0).type((lit !== -1 ? litText : "") + event.text); lit = -1 }
    else return
    event.accepted = true
  }
  function focusInput() { if (items.count) items.itemAt(0).focusInput() }
  // The answer of each question, "" while there is none.
  property int rev: 0
  readonly property var answers: {
    rev
    var out = []
    for (var i = 0; i < items.count; i++) out.push(items.itemAt(i) ? items.itemAt(i).answer : "")
    return out
  }

  Repeater {
    id: items
    model: block.ask.questions
    delegate: Column {
      id: item
      required property var modelData
      required property int index
      readonly property var options: modelData.options || []
      property var picked: []
      readonly property bool multiple: modelData.multiple === true
      // Several choices: the lit ones and what is written. One: either, never both lit and written.
      readonly property string answer: picked.concat(written.text !== "" ? [written.text] : []).join(", ")
      onAnswerChanged: block.rev++
      function focusInput() { written.focusInput() }
      function type(text) { written.type(text) }
      function pick(label) {
        if (block.quick) { block.service.answer(block.ask, [label], ""); return }
        var on = picked.indexOf(label) !== -1
        if (multiple) picked = on ? picked.filter(function(l) { return l !== label }) : picked.concat([label])
        else {
          picked = on ? [] : [label]
          written.clear()
        }
      }
      width: block.width
      spacing: 7
      BotWords {
        host: block.host
        x: 4
        width: parent.width - 8
        markdown: item.modelData.question
        onLinkOpened: block.service.close()
      }
      Repeater {
        model: item.options
        delegate: CardButton {
          required property var modelData
          required property int index
          host: block.host
          width: item.width
          hint: block.keyed ? String(index + 1) : ""
          wide: true
          label: String(modelData.label || modelData)
          detail: String(modelData.description || "")
          chosen: item.picked.indexOf(label) !== -1 || block.lit === index
          enabled: !block.service.sending
          onClicked: item.pick(label)
        }
      }
      AnswerField {
        id: written
        width: parent.width
        host: block.host
        service: block.service
        draft: block.botKey + " " + block.ask.seq + " " + item.index
        placeholder: item.options.length ? "Another answer…" : "Your answer…"
        sends: block.quick
        onTextChanged: if (text !== "" && !item.multiple && item.picked.length) item.picked = []
        onSubmitted: function(text) { block.service.answer(block.ask, [text], draft) }
        onEscaped: block.escaped()
      }
    }
  }
  CardButton {
    visible: !block.quick
    host: block.host
    main: true
    label: "Send"
    enabled: !block.service.sending && block.answers.length > 0 && block.answers.every(function(a) { return a !== "" })
    onClicked: block.service.answer(block.ask, block.answers, "")
  }
}
