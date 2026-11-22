# Watch safety rules

The watch has **no USB data path**. sdb over Wi-Fi is the only way in, so a
broken sdb or a broken Wi-Fi config means no shell at all — there is no
interface to fix it from. Every rule here exists to keep that from being
permanent.

## The one rule

**No change on the watch except through `tools/watch-safe.sh apply`.**

That wrapper refuses to run without a live authorised session, pulls a copy of
whatever it is about to touch to `backups/<stamp>/`, tests the session
afterwards, and prints the exact rollback line.

```bash
tools/watch-safe.sh check                       # session, uid, battery, watchdog state
tools/watch-safe.sh apply /path/on/watch -- '<command>'   # backup + run + verify
tools/watch-safe.sh restore /path/on/watch      # put the backup back
tools/watch-safe.sh list
```

Paths under `/var/lib/connman`, the sdb daemon, `/etc/systemd`, `/etc/init.d`
and the watchdog itself are **protected**: they need `--allow-critical`, and
that flag refuses to run unless the on-device watchdog is armed.

## Recovery ladder

Work down this list. Nothing above level 4 ever destroys data.

| Level | Situation | Fix | What it costs |
|---|---|---|---|
| 1 | sdb says `offline`, watch is on Wi-Fi | `tools/watch-connect.sh` and tap **Allow** on the watch | nothing |
| 2 | sdb daemon died, or Wi-Fi profile got stuck | reboot the watch (hold power ~10 s) — sdbd and Wi-Fi both start on boot | uptime |
| 3 | Watchdog armed and sdbd stops listening / Wi-Fi loses its lease | reboots itself within ~90 s / ~2.5 min | uptime |
| 4 | A file was changed and things misbehave | `tools/watch-safe.sh restore /path` | nothing, the backup is on the PC |
| 5 | Watch boots but Wi-Fi does not come back (settings damaged) | flash the stock/combination firmware with Odin through the charging cradle, then re-apply the static-IP pin | apps and settings on the watch |

Level 5 is the floor and it always works — it is the same path the
jailbreak itself will use. Nothing we do in levels 1–4 can make level 5
unavailable.

## Never do these

- Never write to `/var/lib/connman` by hand. That is the Wi-Fi config; a bad
  write there is the one realistic way to lose the network before root.
- Never change boot config (`/etc/systemd`, `/etc/init.d`, `sboot`) as an
  experiment. A boot loop on a watch with no USB data port is level 5.
- Never `rm` anything without the backup that `watch-safe.sh` takes.
- Never install the watchdog as a boot service. It runs per session so it can
  never become something that survives a mistake and keeps rebooting.

## Watchdog

`tools/watch-watchdog.sh install` (needs root) starts a 30-second loop on the
watch that reboots it if sdbd stops listening (3 misses) or wlan0 loses its
lease (5 misses). It dies at the next reboot; re-arm it each session with
`install`. `status` shows it and its log, `stop` removes it.
