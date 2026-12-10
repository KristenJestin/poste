-- Change the default Omarchy look'n'feel.

-- https://wiki.hypr.land/Configuring/Basics/Variables/#general
-- hl.config({
--   general = {
--     -- No gaps between windows or borders.
--     gaps_in = 0,
--     gaps_out = 0,
--     border_size = 0,
--
--     -- Change to niri-like side-scrolling layout.
--     layout = "scrolling",
--   },
-- })

-- https://wiki.hypr.land/Configuring/Basics/Variables/#decoration
-- hl.config({
--   decoration = {
--     -- Use round window corners.
--     rounding = 8,
--
--     -- Dim unfocused windows (0.0 = no dim, 1.0 = fully dimmed).
--     dim_inactive = true,
--     dim_strength = 0.15,
--   },
-- })

-- https://wiki.hypr.land/Configuring/Basics/Variables/#animations
-- hl.config({
--   animations = {
--     -- Disable all animations.
--     enabled = false,
--   },
-- })

-- https://wiki.hypr.land/Configuring/Basics/Variables/#layout
-- hl.config({
--   layout = {
--     -- Avoid overly wide single-window layouts on wide screens.
--     single_window_aspect_ratio = { 1, 1 },
--   },
-- })

-- https://wiki.hypr.land/Configuring/Layouts/Scrolling-Layout/
-- hl.config({
--   scrolling = {
--     -- See only one column per screen instead of two.
--     column_width = 0.97,
--   },
-- })

-- --- Personal settings (taken from Omarchy 3) ----------------------------
-- Thin, neutral borders (colors: the theme's hyprland_active_border / inactive).
hl.config({ general = { border_size = 1 } })

-- Rounded corners and Omarchy's frosted glass (default/hypr/glass.lua), set here so
-- every machine looks the same: Omarchy turns it on only with a Glassy toggle (the
-- dock's shelf, the bar, the windows), a state of each machine. What is behind a
-- see-through window or popup is blurred, the windows included (xray off).
hl.config({
  decoration = {
    rounding = 8,
    blur = {
      enabled = true,
      size = 4,
      passes = 2,
      new_optimizations = true,
      xray = false,
      ignore_opacity = true,
      noise = 0.01,
      contrast = 1.0,
      brightness = 0.75,
      vibrancy = 0.35,
      vibrancy_darkness = 0.35,
      popups = true,
    },
  },
})

-- Slide-fade between workspaces.
hl.animation({ leaf = "workspaces", enabled = true, speed = 3.5, bezier = "easeOutQuint", style = "slidefade 15%" })

-- Strength of the dark veil (dim_around) of the menus.
hl.config({ decoration = { dim_around = 0.55 } })

-- Window transparency as under Omarchy 3 (Quattro: 0.985 / 0.96,
-- almost opaque, the Acrylic blur was no longer visible). Active / inactive.
-- Every window, as Omarchy 4.0 tagged them (4.6 leaves the others opaque), but
-- browsers, video, games, virtual machines and overlays, its own exceptions.
o.window(".*", { tag = "+default-opacity" })
o.window({ tag = "chromium-based-browser" }, { tag = "-default-opacity", opacity = "1.0 0.985" })
o.window({ tag = "firefox-based-browser" }, { tag = "-default-opacity", opacity = "1.0 0.985" })
o.window({ tag = "pip" }, { tag = "-default-opacity" })
o.window("(^steam.*|^qemu$|^com\\.libretro\\.RetroArch$|.*[Rr]esolve.*|^WebcamOverlay-.*|^.+-youtube\\.com__.*$|^.+-www\\.netflix\\.com__.*$|^.+-app\\.zoom\\.us__wc_home.*$)", { tag = "-default-opacity" })
o.window({ tag = "default-opacity" }, { opacity = "0.97 0.9" })

-- The island (poste.island): tinted glass at rest, blurred with the machine's own blur settings
-- above; only under its shape (ignore_alpha below the glass alpha at rest, 0.42).
hl.layer_rule({ match = { namespace = "^poste-island$" }, blur = true, ignore_alpha = 0.3, xray = false })

-- Banner (poste.island/bandeau: notifications, OSD, dictated text under the island, dictation
-- pill at the bottom): dark glass, blur of the windows really behind (xray off), only
-- under the pieces (ignore_alpha > alpha of the shadow 0.38, < alpha of the glass 0.86). Its
-- appearances are animated in the island, not by the compositor.
hl.layer_rule({ match = { namespace = "^poste-bandeau$" }, no_anim = true, blur = true, ignore_alpha = 0.45, xray = false })

-- Omarchy menu (SUPER+ALT+SPACE): dark veil behind.
hl.layer_rule({ match = { namespace = "^omarchy-menu$" }, dim_around = true })

-- Native panels (Network, Bluetooth, Audio, VPN…) opened from the island:
-- same veil as the unfolded island and a small appearance. The surface covers
-- the whole screen (the card is inside), hence a light popin rather than a slide.
hl.layer_rule({ match = { namespace = "^omarchy-keyboard-panel$" }, no_anim = false, animation = "popin 96%", dim_around = true })

-- Opt another application in to Omarchy's standard transparency.
-- Find its class with: hyprctl clients
-- o.transparent_window("my-app")
-- o.transparent_window("my-app", "0.9 0.85") -- Custom active/inactive opacity.
