# Rules of the rature module

- Rature stays a separate program: nothing of the island, theme or Hyprland goes into its
  repository, and this module reimplements nothing of Rature. It is the install steps, the
  desktop entry and icon, the Markdown default, the SUPER+SHIFT+W binding and the one-line
  `poste-rature` relay.
- The icon in `bootstrap/files/` is a copy of Rature's `packaging/linux/icons`: when Rature
  changes its icon, copy it again.
- Never open Rature's window on the user's screens to test: a window test runs in a headless
  nested compositor, with temporary `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`.
- Never touch the user's Rature config, state or drafts (`~/.config/rature`,
  `~/.local/state/rature`).
