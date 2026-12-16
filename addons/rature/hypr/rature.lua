-- Rature module: SUPER+SHIFT+W starts Rature, in place of Omawrite (loaded by hyprland.lua).
-- Installed by `poste sys setup` in ~/.local/share/poste/modules/rature/hypr/; when the module
-- is removed, the binding goes with it. With nothing to open, Rature shows its start page
-- (recent files and folders, drafts, a new note).
hl.unbind("SUPER + SHIFT + W")
o.bind("SUPER + SHIFT + W", "Rature (Markdown)", { launch = '"$HOME/.local/bin/rature"' })
