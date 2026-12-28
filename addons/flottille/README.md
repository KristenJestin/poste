# poste flottille

Shows the bots of [Flottille](https://github.com/KristenJestin/flottille) (someone you talk to,
always on, who works in your projects) right of the clock: a face each, and nothing else. Flottille
itself (its bots, its daemon, its window) is not in poste, and neither needs the other: without
this add-on, a bot's notification shows at the top left as any other.

Written for Flottille 0.7.4 and later. Not installed by poste: Flottille installs and updates
itself (`flottille update`); the add-on is plugged in once `flottille` is in the `PATH`.

## What it brings

- **The faces**, right after the clock on the main screen (or at its right edge, or on all of them:
  the island's settings, "Island"): the bots of every linked
  machine, except the ones hidden in Flottille (`flottille bot hide`). On the add-on's page in the island's settings, each one shows
  always, only while it is awake, only when it has something for you, or never. A face says its state by its
  expression and its moves; it grows a little when its bot has a message (whatever it does meanwhile) or waits for you,
  with a dot at its top right, white for a message not seen, amber when it waits for you
  (the colors of Flottille); waves go out of it for as long as it is there. A thin
  dark edge and a light shadow set it off from any wallpaper; nothing else is drawn beside or behind
  it, and nothing opens by itself.
- **The mouse on a face** shows its name, its state and the first lines of what it has to say, without
  marking anything seen.
- **A click on a face** opens its card, to see and answer at once (to talk with it, there is
  Flottille's window). It shows one thing:
  - a question: its choices as buttons, and a line for another answer. A single choice is
    answered by the click, or by its number then Enter; several questions, or several choices, by Send;
  - a request, of the bot or of a session it leads: what would run, why it was held, Allow and
    Deny. Allow only when the request is whole on the card; otherwise it is read in Flottille;
  - else its last message, quieter when it was already seen, cut when it is long, and a line to
    answer it. Enter sends, Shift+Enter goes to the line. A message shown whole is
    marked seen; one that is cut, or that only counts as "1 more", keeps the face calling until it is
    read in Flottille or answered.
  - Answered, the card closes. Escape or a click elsewhere closes it too, and what was being written
    is kept. The icon at the right brings Flottille's window forward on that bot.
- **Its notifications**: a message, a question or a request of a bot shown here is told by its
  face: no card at the top left, no history. Its other news (a pull request, a failure), a session
  without a bot, a hidden bot, a hidden bar or a fullscreen window over the faces: the ordinary
  notification. The sound is Flottille's.
- **Command**: `poste flottille <arguments>` passes them as is to `flottille`.

## How it works

`island/Flottille.qml` (slot `beside` of the island) follows Flottille by its command, as its
`docs/cli.md` says for "a program that follows Flottille": `watch --hello --no-start`, then
`bot list --json`, then each `bot.*` event; `bot face` draws each expression. An opened card
reads `agent messages`, `agent tree`, `approvals` and `notifications`, with `--machine` for a bot
of another machine, whose events are watched while its card is open. The answers are `agent answer`,
`approve --read`, `deny` and `bot send`.

`--no-start` everywhere: a Flottille you stopped stays stopped. Its faces leave, and come back
within 30 seconds of its next start.

The faces are alive. Flottille gives, for every expression, a few short scenes (`bot face --sheet`,
from 0.7.5): their pictures, how long each one shows, how often each scene comes. `BotFace.qml` plays
the first one as the expression comes, then others by chance (`Scenes.js`) after a rest; nothing of the
scenes is written here. The sheets are kept in `$XDG_RUNTIME_DIR/poste-flottille/` until Flottille
starts again. With an older Flottille, the faces are still.

When each bot shows on this machine is in `~/.config/poste/flottille.json`, written by the settings
page and followed at once: `{ "show": { "<bot id>": "awake" } }`, or `"calls"` for only with a
message not seen, a question or a request. A bot it does not name shows all the time.

"Examples", on the same page, puts invented bots in place of yours (`island/examples.py`), one for
each state or each thing a bot may ask, to see and try every card: nothing is sent anywhere, and a bot
that was answered goes back to what it shows after a moment. Meanwhile the notifications of your bots
show at the top left.

## Choose it on a machine

`addons = ["flottille"]` in the `poste.toml` of its data repository, then `poste sys setup`.
