# poste power

Battery, disk and service alerts, and the history of the hardware, through a small user daemon (`poste-power watch`, started by the systemd
unit `poste-power.service` that `poste sys setup` enables). It replaces the hasty waybar scripts of
the old work laptop (`waybar-battery-ac-warn`, `waybar-disk-warn`, `omarchy-battery-monitor-plus` and
its systemd drop-in). Meant for the laptop; on a machine without a battery it only does the disk
alert (see "Not installing it on a machine" below).

## Alerts

Each one is sent ONCE per threshold crossing, and re-armed when the condition goes away. Notification
through `omarchy-notification-send` (island style, application 'Power').

| Alert | Condition | Urgency | Re-arming |
| --- | --- | --- | --- |
| Low battery | level <= 20 % and the battery is not charging | normal | it charges, or level > 20 % |
| Critical battery | level <= 10 % and the battery is not charging | urgent | it charges, or level > 10 % |
| Plugged in, but the battery is draining | mains plugged in AND (status 'Discharging' OR real loss > 12 W) for 2 passes in a row | urgent | the loss stops |
| Drive errors | an SSD counts more errors than last time (NVMe media errors; SATA sectors reallocated or that cannot be corrected) | urgent | at the next rise |
| Drive to watch | a SATA drive has kept pending sectors for 24 h of use | normal | none is pending any more |
| Drive failing | the drive says so (SMART), or its spare blocks reach the maker's floor | urgent | the condition stops |
| A poste service is down | a unit enabled by `poste sys setup` failed, stopped or is no longer enabled, twice in a row (3 min after the session opens, then every 10 min) | normal | it works again |
| Disk almost full | usage >= 90 % on `/` and `/home` (ignored if `/home` is on the same disk as `/`) | normal | usage < threshold - 2 points (hysteresis) |

- 'Not charging' = status other than `Charging` and `Full` (`Not charging` counts: a laptop's USB-C
  charger may not keep up).
- The real loss is measured on `energy_now` (or `charge_now` x `voltage_now`) between two passes: the
  status and `power_now` sometimes lie (lesson from the old laptop, unstable USB-C charger). A
  measure after a long sleep is ignored.
- A direct jump below 10 % only triggers 'critical'. An alert whose sending fails is retried at the
  next pass.
- Only the system's supplies count (`scope` other than `Device`: a mouse battery
  `hidpp_battery_*` is never 'the battery'). Mains = type `Mains` online.
- Without a battery: only the disk alert.
- No plug / unplug alert: the references had none (the noise is useless).

- Errors a drive already has at the first reading are reported once.
- A pending sector is not damage yet: the drive could not read it and waits for the next write to
  decide. Some models (the Crucial MX500 is known for it) say 1 and go back to 0 by themselves, which
  is why only one that stays is told. The 24 h are those the machine was on, across restarts.
- The services are never repaired: systemd already restarts what crashes. `poste power` cannot say
  that it is itself stopped: `poste sys status` does.

## History

The daemon writes to `~/.local/state/poste/power/history/YYYY-MM.jsonl` (month in UTC), a few MB a
year, without root:

| Kind | What | When |
| --- | --- | --- |
| `battery` | level, status, of the machine and of the peripherals (mouse, keyboard) | when it changes |
| `wear` | capacity left of the machine's battery against its capacity when new, cycles | when it changes |
| `ssd` | errors, pending sectors (SATA), spare blocks, wear, TB written, hours, firmware (UDisks2) | when it changes, else once a day |
| `temp` | processor, graphics card, hottest SSD | every 5 min |
| `disk` | space used on the watched `paths` | every hour |

- A sleeping NVIDIA card is not asked (it would wake up). No serial number is ever written.
- `poste power history ssd --since '3 months ago'`; `--json` for `jq`.

## Commands

- `poste power status`: battery, mains, disks, thresholds, alerts already sent.
- `poste power test`: sends a sample notification.
- `poste power check`: one pass (what the daemon does every minute).
- `poste power watch`: the daemon.
- `poste power history [battery|wear|ssd|temp|disk] [--since <date>] [--json]`: what was recorded.
- `poste power services`: state of poste's own units (exit code 1 if one has a problem).

## Settings: `~/.config/poste/power.toml`

Optional; each missing key keeps its default value. Read again at each pass (no restart).

```toml
interval = 60            # seconds between two passes (10 at least)

[battery]
low = 20
critical = 10
drain_w = 12.0           # loss (W) that counts as 'draining on mains'
drain_samples = 2        # consecutive passes before alerting

[disk]
percent = 90
free_gb = 0              # also alert below this number of free GB (0: no)
paths = ["/", "/home"]
```

## Light daemon

One pass every 60 s: a few reads of `/sys/class/power_supply/*` and one `statvfs` per disk, then
`sleep`. No udev (the 60 s polling is enough and stays simple). The 'already alerted' state is in
`$XDG_RUNTIME_DIR/poste-power/state.json` (lost at the machine's restart, kept when the daemon
restarts). The unit (`systemd/poste-power.service`) runs with `Nice=19` and `MemoryMax=128M`.

## Not installing it on a machine

In this machine's `~/.config/poste/config.toml`: `poste sys module disable power` (the next
`poste sys setup` then removes files and unit, with a preview).

## Development

Variables RESERVED FOR TESTS: `POSTE_POWER_SUPPLY_DIR` (fake `power_supply` in a temporary folder) and
`POSTE_POWER_NOTIFY` (replaces `omarchy-notification-send`), `POSTE_POWER_SYSTEMCTL`. The tests (`cargo test -p poste-power`):
thresholds and re-arming (`src/engine.rs`), reading of a fake tree (`src/supply.rs`), successive
passes (`src/lib.rs`), complete binary with fake notifications (`tests/cli.rs`).
