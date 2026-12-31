# Word clock for the Samsung Gear S3 (SM-R800)

A Japanese-minimalist word clock watch face for the Samsung Gear S3 on retail
Tizen 5.5. It shows 改善 stacked on the left, `IT IS` with a thin rule, then the
hour and the exact minute as words (`ONE FORTY TWO`).

The background strip moves with the weather sent to the watch by the paired
phone: petals in clear sky, clouds, rain, snow, wind, fog, or an iced pane below
1 °C. After a one-time install, no PC is needed. The face changes by itself, and
the updater starts by itself when the watch boots.

![face preview](wordclock/theme/out/com.matrixzockt.wordclock/preview_check.jpg)

## Tested on

- Watch: Samsung Gear S3 (SM-R800), retail firmware **Tizen 5.5.0.2**
  (`R800XXU1GWE2`).
- Install needs **no root** and **no Tizen certificate**. Nothing is written to
  the read-only system partition. All files live under `/opt/usr/media` and the
  writable watch-face data folder; the files survive a reboot.
- The face uses the stock **"Large"** watch-face slot
  (`com.samsung.watchface-galileo-u6`). It appears in the watch-face picker
  under that stock name. Its small picker thumbnail stays Samsung's stock
  picture. All other stock faces stay selectable.
- The firmware is old and the watch has no USB data port. Use Wi-Fi debugging.

## What you need

1. A Gear S3 (SM-R800) on Tizen 5.5 with **Developer mode** and **Debugging**
   turned on:
   - On the watch: **Settings → About watch → Software**. Tap **Software
     version** about 5 times to turn on Developer mode.
   - Turn **Debugging** on. The watch shows its IP address.
   - The watch and your computer must be on the same Wi-Fi network.
2. **Samsung `sdb`** on your computer (from Tizen Studio, or the standalone
   SDB tool). Test it with `sdb version`.
3. This repository, downloaded or cloned.

## Install in two commands

```sh
sdb connect <watch-ip>:26101
sh tools/face-install-5.5.sh
```

When the watch asks **Allow**, tap **Allow** and keep the face screen open until
the command ends. If `sdb connect` says it failed, wake the watch and try again.

The installer does these steps:

1. Copies the face art and XML into the stock "Large" slot.
2. Installs a small weather updater (`wxd.service`) that runs as the watch user
   and starts at boot. It also copies its scripts and TLS bundle to the watch.
3. Checks the files on the watch with checksums.

If you prefer, pass the IP directly; the script connects for you:

```sh
sh tools/face-install-5.5.sh --ip <watch-ip>
```

Then **pick the face once** on the watch:
**Settings → Watch faces → Large**.

That one tap is needed because the watch's firmware does not let a computer
change the selected face in its settings database.

To check an install without changing anything:

```sh
sh tools/face-install-5.5.sh --check
```

## After install

The face keeps working after the watch reboots. The weather updater runs on the
watch:

- It reads the **Samsung Weather** data that your paired phone writes to the
  watch. This needs no Wi-Fi and no PC.
- When that data is missing or old and the watch has Wi-Fi, it falls back to
  the free Open-Meteo service.
- It starts at boot through the watch's own user systemd manager. This was
  checked live (enabled, active, reacts to a weather change), but a full watch
  reboot was not re-tested after the last install. If the sky does not change
  after a reboot, run `sh tools/wxswap-autostart.sh --status` to check it.

Useful commands from a computer with sdb access:

```sh
sh tools/season.sh --status          # what the dial shows and what the weather says
sh tools/season.sh snow              # preview a strip now
sh tools/season.sh fog               # preview fog now
sh tools/season.sh --refresh         # re-copy the strip the dial already shows
sh tools/wxswap-autostart.sh --status
```

## Remove or switch back

- Pick any other stock watch face: **Settings → Watch faces**. Every stock face
  is still there.
- Stop the weather updater at boot:

  ```sh
  sh tools/wxswap-autostart.sh --remove
  ```

- To put the word clock back later, run `sh tools/face-install-5.5.sh` again and
  pick **Large**.

## Personal data and secrets

Nothing personal is committed. Wi-Fi addresses, hotspot names/passwords and MAC
addresses are read from `.env.local`, which is ignored by git. Use the template
if you need it:

```sh
cp .env.example .env.local
$EDITOR .env.local
```

Most users do not need `.env.local` at all. `sdb connect <watch-ip>:26101` is
enough for the install.

## Repository layout

| path | what it is |
|---|---|
| `tools/face-install-5.5.sh` | one-command installer for Tizen 5.5 (no root) |
| `tools/face-guard-5.5.sh` | puts the face back if a watch customizer overwrote it |
| `tools/wxswap-autostart.sh` | install / check / remove the boot weather updater |
| `tools/season.sh` | weather rules and manual sky preview from a PC |
| `tools/season-rules-test.sh` | tests for the weather rules |
| `tools/wxswap.sh`, `tools/wxswapd.sh`, `tools/wxd.c`, `tools/bin/wxd` | on-watch weather loop (source + prebuilt binary) |
| `tools/wxd-test.sh` | tests for the file-change trigger |
| `tools/face-preview.py` | draws what the round panel shows, from the art |
| `wordclock/theme/gen.py` | generator for all face art and `watchface.xml` |
| `wordclock/theme/out/` | the generated art used by the installer (already included) |
| `wordclock/design/` | older design mockups |
| `watch-apps/` | optional small watch apps (weather, music, clock, Bluetooth) |
| `docs/WATCHFACE.md` | technical reference for this face and the 5.5 slot method |
| `docs/AGENT-PLAYBOOK.md` | long engineering notes: connect, debug, old firmware |
| `docs/FLASH-TIZEN-5.5.md` | notes on flashing Tizen 5.5 to an SM-R800 |
| `docs/WATCH-APPS.md` | what can be installed on this watch, and what cannot |
| `SAFETY.md` | safety rules used during development |

## Other / old firmware

The scripts `tools/watch-apply.sh`, `tools/watch-restore.sh`,
`tools/face-install.device.sh` and the root/certificate steps in
`docs/AGENT-PLAYBOOK.md` are for the old **Tizen 4.0 engineering combination
firmware**. Retail Tizen 5.5 refuses root and custom app certificates. On 5.5,
use only `tools/face-install-5.5.sh` and, if needed,
`tools/wxswap-autostart.sh`.

## Rebuild the art (optional)

The generated art is already in the repository, so this is not needed to
install. To change the design, edit `wordclock/theme/gen.py` and run:

```sh
cd wordclock/theme
python3 gen.py
```

Requirements: Python 3, ImageMagick (`magick`), the fonts **DejaVu Sans** and
**Noto Serif CJK JP**.

## License

MIT for the project code, scripts, documentation and generated face art. See
[LICENSE](LICENSE). A few third-party items (the Mozilla CA certificate bundle,
fonts used only at build time, and the old Facer-format files) keep their own
terms and are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Notes

- Custom `.tpk` watch-face apps cannot be installed on retail 5.5 without a
  trusted Samsung certificate. This project does not install an app; it fills a
  stock face slot with new art and XML.
- Changing the colour in the stock "Large" face customizer replaces the word
  clock with the stock Large face again. Run `sh tools/face-install-5.5.sh` to
  put the word clock back, then pick **Large**.
- Use at your own risk. The install only writes under `/opt/usr/media` and the
  writable watch-face data folder.
