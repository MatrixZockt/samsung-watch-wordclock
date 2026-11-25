# Samsung Watch JB — Gear S3 word clock

A Japanese-minimalist word clock face for the Samsung Gear S3 (SM-R800) on
combination firmware `FT40_R800XXU1ARI2`: 改善 stacked down the left edge,
`IT IS` with a thin rule beneath it, then the hour and the exact minute as
words (`ONE FORTY TWO`).

It installs as a **normal, switchable watch face**: it shows up in
Settings → Watch faces with our dial as its thumbnail, and every stock face
stays selectable next to it. The face is **data grafted into Samsung's own
engine** — no rootfs writes, no dm-verity changes, nothing irreversible. A few
`mount --bind`s and a copy of an XML file; a reboot puts the watch back to stock.

## Quick start

```sh
tools/watch-restore.sh      # after a reboot: find the watch via the phone and re-apply
tools/watch-apply.sh        # re-apply when sdb is already connected

tools/watch-repair-timer.sh install   # once: repair automatically, every 5 s
tools/watch-repair.sh                 # or do the same check by hand
```

The watch's root filesystem is read-only and cannot be remounted, so the face is
re-applied rather than installed: after a reboot it falls back to the stock dial
and the firmware's engineering clock. One of the commands above puts it back
(~30 s). With the timer installed, that happens on its own within about half a
minute of the watch booting — as long as the phone is plugged into this PC
(the watch is only reachable through it).

One thing does run at boot: the sound guard that keeps the watch silent whenever
it is set to vibrate or silent (see [docs/WATCH-APPS.md](docs/WATCH-APPS.md)). It
lives under `/opt`, and the firmware's systemd loads it because it is named after
one of the unit names the firmware allows — `/etc/systemd/system.d/allowed-units`
is on the read-only root, so a unit with a new name loads as `denied`.

**Start here:** **[docs/AGENT-PLAYBOOK.md](docs/AGENT-PLAYBOOK.md)** — connecting,
the engine's model, the install steps, how to read the watch's own logs to know
whether a face actually rendered, the full failure catalogue, and how to build
the next face from scratch.

**[docs/WATCHFACE.md](docs/WATCHFACE.md)** is the deeper reference for this
particular face: layout constants, the 10-second iteration loop, per-trap detail.

## No secrets here

Nothing machine-specific is committed. Addresses, hotspot credentials and MAC
addresses come from `.env.local`, which is gitignored:

```sh
cp .env.example .env.local && $EDITOR .env.local
```

## What is here

| path | what |
|---|---|
| `wordclock/theme/gen.py` | the face generator — the single source of truth for layout |
| `wordclock/theme/out/` | generated art: `bg.png`, `hour_00..11.png`, `mins_00..59.png`, `watchface.xml` |
| `wordclock/design/` | mocks and photos of the face on the watch |
| `tools/watch-restore.sh` | after a reboot: finds the watch via the phone, relays sdb, re-applies |
| `tools/watch-repair.sh` | the same, but only when the face is actually missing; quiet when healthy |
| `tools/watch-repair-timer.sh` | install/status/remove the 5-second user-systemd repair timer |
| `tools/watch-relay.sh` | sdb session to the watch through the phone (`adb forward` + `nc`) |
| `tools/watch-apply.sh` | host side: pushes the installer and runs it |
| `tools/face-install.device.sh` | the install itself, executed on the watch |
| `tools/quickpanel-skin.sh` | try a different quick-panel look; `off` (or a reboot) puts it back |
| `tools/quickpanel-order.sh` | set the quick-panel tile order; restarts the panel and proves it loaded |
| `watch-apps/` | native apps for the watch: `weather` (with widget), `music` — a phone remote with a widget, which plays no audio itself — `clock` (alarm, timer, stopwatch) and `bt` (Bluetooth: search for a phone and pair) |
| `tools/bt-discoverable.sh` | make the watch findable by phones, and prove it survived a reboot |
| `tools/bt-cmd.sh` | send one command to the Bluetooth app |
| `tools/bt-cli.sh` | Bluetooth from here: adapter state, scan, bond, unpair |
| `tools/bt-power.sh` | repair the Bluetooth power chain (rfkill, hci, bluetoothd, bt-service) and report it |
| `tools/sound-guard.sh` | keep the watch silent while it is set to vibrate or silent: install, status, remove |
| `tools/clock-cmd.sh` | send one action to the Clock app (relabelled so its SMACK domain can read it) |
| `tools/wake-watch.sh` | turn the watch's panel on from here — a suspended app answers nothing |
| `tools/touch-tap.sh` | tap the panel from here through `/dev/uinput`, the same path a finger takes |
| `tools/clock-layout.py` | check every Clock control sits inside the round 360 px glass |
| `tools/watch-app-catalog.sh` | list, build and install the apps; `--samples` for the SDK's wearable templates |
| `docs/AGENT-PLAYBOOK.md` | the handover: connect, install, verify, debug, next face |
| `docs/WATCHFACE.md` | layout + iteration detail for this face |
| `docs/WATCH-APPS.md` | what can be installed on this watch (and what cannot), and how |

## Requirements

* `sdb` on `PATH` (`~/.local/bin/sdb`), watch reachable at the address in
  `tools/watch-connect.sh`, `sdb root on`
* ImageMagick (`magick`), Python 3 with the `Noto Serif CJK JP` and
  `DejaVu Sans` fonts
* an Android phone with `adb` and a working camera, if you want to photograph
  the screen

## Safety

See [SAFETY.md](SAFETY.md). Nothing here writes to the root filesystem: every
change is a bind mount, a vconf value, or a file under `/opt` (which is where the
sound guard's systemd unit lives too).
