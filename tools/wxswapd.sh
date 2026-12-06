#!/bin/sh
# Keep the word clock's weather correct, on the watch, without a PC.
#
#   sh wxswapd.sh            # loop forever, one swap every 15 minutes
#   INTERVAL=60 sh wxswapd.sh   # for testing
#
# Why a loop and not a systemd timer: this firmware's rootfs is dm-verity
# read-only, `sdb root on` is refused, and there is no `su`, so no unit can be
# written to /etc/systemd/system and none of the app install paths are open.
# What IS available is a plain shell process in a writable directory, and the
# watchdog timer on the watch keeps ticking while the display is off.
#
# Started by tools/wxswap-install.sh (or tools/season.sh when it finds the watch
# awake); it is deliberately idempotent, so starting it twice leaves one copy.
ART="${ART:-/opt/usr/media/wc}"
INTERVAL="${INTERVAL:-900}"
PID="$ART/.wxswapd.pid"
LOG="$ART/.wxswapd.log"

if [ -f "$PID" ]; then
  old="$(cat "$PID" 2>/dev/null)"
  case "${old:-}" in
    ''|*[!0-9]*) ;;
    *) kill -0 "$old" 2>/dev/null && exit 0 ;;   # already running
  esac
fi

echo $$ > "$PID"
printf '%s started, every %ss\n' "$(date '+%F %T')" "$INTERVAL" >> "$LOG"

# One pass immediately: after a reboot the dial may be a day behind.
while :; do
  sh "$ART/wxswap.sh" >/dev/null 2>&1
  sleep "$INTERVAL"
done
