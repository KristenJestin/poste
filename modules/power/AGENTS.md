# Rules for the power module

- Light daemon: one pass every 60 s, never a busy loop, no heavy dependency (serde, toml, libc).
- No test reads the real `/sys/class/power_supply` or sends a real notification: `POSTE_POWER_SUPPLY_DIR` and `POSTE_POWER_NOTIFY` (reserved for tests) replace them; the state goes in a temporary `XDG_RUNTIME_DIR`. Never a load test.
- The alert logic is in `engine::step` (pure function, tested): do not put any input/output in it. One alert per threshold crossing, re-armed when the condition goes away.
- Peripheral batteries (`scope` = `Device`) are never the system battery.
- The systemd unit is in `systemd/` and declared by `units` in `module.toml`: `poste sys setup` enables it; do not run `systemctl enable` by hand from the module's code.
- The history (`~/.local/state/poste/power/`) has a single writer, the daemon. Never a serial number in it: a device is named by its model. No root: what needs it is not recorded.
- Reading must never wake or load the hardware: a sleeping GPU is left asleep, SMART comes from UDisks2's own readings (never `SmartUpdate`, never a self-test). Every outside program goes through `hardware::output` (cut after 10 s): the alerts wait behind it.
- `units` watches what `installed.json` lists: it names no module and repairs nothing.
- Thresholds = user config (`~/.config/poste/power.toml`): never overwrite it.
