# Rules of the flottille module

- Flottille stays a separate program: nothing of poste goes into its repository, and it owes poste
  nothing. The contract is its public one: `docs/cli.md`, `docs/events.md`, `docs/design.md` (the
  `x-flottille-*` hints).
- `--no-start` on every call but `open`: the island never starts a Flottille the user stopped.
- The state of a bot is Flottille's `expression`, never computed nor read from a notification, and
  shown as it is but for one rule decided by the user: a message not seen (`unread_since`) shows the
  unread face even while its bot works. Nothing is drawn beside or behind a face but its thin dark edge and its light shadow: no count, no sign but
  the dot at its top right, amber when it waits for the user, white for a message not seen (decided by
  the user; the colors are those of Flottille's window). A face drawn here comes from `flottille bot face`,
  its moves too (`--sheet`): never a copy of its model, never a move invented here. A face
  that changes in Flottille changes nothing here, and a bot never has to change its look to be seen here.
- The mouse on a face shows the beginning of what it has to say, for the eyes only (asked by the
  user): nothing to click, nothing marked seen. Nothing else opens without a click. The card is to see and answer at once, not a chat: no history, one
  thing at a time, the rest in Flottille's window (decided by the user). Only what it showed whole is
  marked seen.
- What a bot writes is untrusted text: always through `BotText.markdown` and `BotWords.qml`, which
  leave Qt no tag and no picture to fetch. An Allow gives back the `words` of what was shown.
- Never answer, write to or approve anything of the user's real bots to test: turn on the
  "Examples" of the settings page (`examples.py`, invented bots) in a headless island, and add there
  each new state or card. `bot list`, `bot face` and
  `watch --no-start` are harmless.
- The module knows the island only through `island/` (slot `beside`, contract in `Island.qml`).
- `poste-flottille` stays a short shell script, without dependency.
