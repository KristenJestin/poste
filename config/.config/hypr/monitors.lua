-- Screens: https://wiki.hypr.land/Configuring/Basics/Monitors/ (`hyprctl monitors all`
-- lists them with their modes). Loaded after Omarchy's defaults
-- (default/hypr/monitors.lua), so what is set here wins.

-- Generic example: each machine puts its real monitors.lua in place through its data
-- repository (poste-data, config/.config/hypr/monitors.lua), which replaces this one.
-- Without it: every connected screen in preferred mode. Each screen has its own
-- workspaces 1 to 10 (Omarchy, default/hypr/monitor-workspaces.lua).
hl.env("GDK_SCALE", "1")

-- A screen by port (DP-1) or by its EDID description (desc:…, start of the
-- description from `hyprctl monitors`), which recognizes it whatever the port:
-- hl.monitor({ output = "DP-1", mode = "1920x1080@144", position = "0x0", scale = 1, transform = 1 }) -- portrait
-- hl.monitor({ output = "desc:Maker Model Serial", mode = "1920x1080@144", position = "1080x420", scale = 1 })

-- Fallback for any other connected screen (projector, etc.).
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

-- SUPER+CTRL+ALT+arrow sends the window to a given screen (bindings.lua).
screen_keys = {
  -- { key = "LEFT", monitor = "DP-1", name = "left screen" },
}
