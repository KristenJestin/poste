# poste rature

Plugs [Rature](https://github.com/KristenJestin/rature), a native Markdown reader that edits in
place, into the desktop, in place of Omarchy's Omawrite. Rature itself (its window, the reading,
the changes since the last read, the editing) is not in poste: this add-on installs it and keeps
it up to date.
It is an add-on: installed only on a machine that lists `rature` in `addons` (`poste.toml` of
its data repository), and plugged in once `rature` is in the `PATH` (`requires`).

## What it brings

- **Markdown files**: `text/markdown` and `text/x-markdown` open in Rature (`xdg-mime`), instead
  of Omawrite, Omarchy's default. Plain text stays with the editor.
- **Hyprland** (`hypr/rature.lua`): SUPER+SHIFT+W starts Rature, the key Omarchy gives to
  Omawrite. With nothing to open, Rature shows its start page.
- **App**: 'Rature' among the launcher's apps, with its icon (`bootstrap/files/`: its desktop
  entry with the explicit path `~/.local/bin/rature`, and the icon of Rature's
  `packaging/linux`).
- **Command**: `poste rature <arguments>` passes them as is to `rature` (`poste rature --new`).

## Install and updates

`bootstrap/steps.toml` downloads its latest beta (sha256 checked) and puts `rature` in
`~/.local/bin`; `poste sys update rature` moves it later. Only the betas are followed
(`prerelease_tag = "v*-beta.*"`): Rature's repository also publishes an alpha per push of a
feature branch, and prototypes, which are never installed. A stable release, once there is one,
is taken when it is the higher version. A Rature window already open keeps the old binary until it
is closed.

Omawrite is an Omarchy package: poste never removes a package. The manual step `omawrite-remove`
says to run `sudo pacman -Rns omawrite` once.

## Contract

The desktop relies on the archive `rature-<version>-x86_64-linux.tar.gz` holding
`rature-<version>/rature`, on `rature --version` printing `rature <version> (<channel>,
<commit>)`, and on its beta tags `v<version>-beta.<n>`. Rature's `docs/releases.md` is the
reference for its channels.
