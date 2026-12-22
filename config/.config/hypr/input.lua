-- Keep only your personal input overrides here. Uncommented settings below
-- replace Omarchy's defaults.

-- Keyboard layout and options.
-- See https://wiki.hypr.land/Configuring/Basics/Variables/#input
-- hl.config({
--   input = {
--     -- Use multiple keyboard layouts and switch between them with Left Alt + Right Alt.
--     kb_layout = "us,dk,eu",
--     kb_options = "compose:caps,shift:both_capslock_cancel,grp:alts_toggle",
--
--     -- Use a specific keyboard variant if needed (e.g. intl for international keyboards).
--     kb_variant = "intl",
--
--     -- Change speed of keyboard repeat.
--     repeat_rate = 40,
--     repeat_delay = 250,
--
--     -- Start with numlock on by default.
--     numlock_by_default = true,
--
--     -- Increase sensitivity for mouse/trackpad (default: 0).
--     sensitivity = 0.35,
--
--     -- Turn off mouse acceleration (default: adaptive).
--     accel_profile = "flat",
--
--     touchpad = {
--       -- Use natural (inverse) scrolling.
--       natural_scroll = true,
--
--       -- Use two-finger clicks for right-click instead of lower-right corner.
--       clickfinger_behavior = true,
--
--       -- Control the speed of your scrolling.
--       scroll_factor = 0.4,
--
--       -- Enable the touchpad while typing.
--       disable_while_typing = false,
--
--       -- Left-click-and-drag with three fingers.
--       drag_3fg = 1,
--     },
--   },
-- })

-- App-specific touchpad scroll speeds.
-- o.window("(Alacritty|kitty|foot)", { scroll_touchpad = 1.5 })
-- o.window("com.mitchellh.ghostty", { scroll_touchpad = 0.2 })

-- Touchpad gestures (laptop; no effect on the desktop), as under Omarchy 3. Omarchy 4.6's
-- (default/hypr/gestures.lua) go the other way and switch only when the fingers lift; here
-- the workspace follows 3 fingers, and 4 fingers take the window along in the same sense.
-- Hyprland refuses a second gesture on the same fingers and direction: unset first.
for _, fingers in ipairs({ 3, 4 }) do
  hl.gesture({ fingers = fingers, direction = "left", action = "unset" })
  hl.gesture({ fingers = fingers, direction = "right", action = "unset" })
end
hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })
hl.gesture({ fingers = 4, direction = "left", action = function() hl.dispatch(hl.dsp.window.move({ workspace = "r+1" })) end })
hl.gesture({ fingers = 4, direction = "right", action = function() hl.dispatch(hl.dsp.window.move({ workspace = "r-1" })) end })
-- 3 fingers up: nothing (was: the AI console, qconsole).
hl.gesture({ fingers = 3, direction = "up", action = "unset" })
-- 3 fingers down: the Omarchy menu in the island, as SUPER+ALT+SPACE (was: the native menu).
hl.gesture({ fingers = 3, direction = "down", action = "unset" })
hl.gesture({ fingers = 3, direction = "down", action = function() hl.dispatch(hl.dsp.exec_cmd("omarchy-shell poste.island menu")) end })

-- --- Personal settings (taken from Omarchy 3) ----------------------------
-- Mouse a bit less sensitive, without acceleration.
hl.config({
  input = {
    sensitivity = -0.2,
    accel_profile = "flat",
  },
})

-- Built-in pointers of the laptop (no effect on the desktop): faster than the
-- desktop's mouse, still without acceleration. 0.2 validated by Kris on 2026-10-11,
-- 0.65 chosen by Kris on 2026-10-12 at the desk (0.4 too slow, 0.8 too fast).
for _, name in ipairs({
  "snsl0035:00-2c2f:0035-touchpad",
  "snsl0035:00-2c2f:0035-mouse",
  "tpps/2-synaptics-trackpoint",
}) do
  hl.device({ name = name, sensitivity = 0.65, accel_profile = "flat" })
end

-- No paste on middle click (primary selection).
hl.config({ misc = { middle_click_paste = false } })

-- Touchpad (laptop; no effect on the desktop): natural scrolling, right
-- click with two fingers, slower scrolling, and set per terminal.
hl.config({
  input = {
    touchpad = {
      natural_scroll = true,
      clickfinger_behavior = true,
      scroll_factor = 0.4,
    },
  },
})
o.window("(Alacritty|kitty|foot)", { scroll_touchpad = 1.5 })
o.window("com.mitchellh.ghostty", { scroll_touchpad = 0.2 })

-- No Caps Lock on Shift left + Shift right (triggered by accident while typing).
-- Omarchy's default is "compose:caps,shift:both_capslock_cancel"; we keep only the compose key.
hl.config({ input = { kb_options = "compose:caps" } })
