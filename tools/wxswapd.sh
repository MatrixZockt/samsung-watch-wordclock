#!/bin/sh
# Keep the word clock's weather correct, on the watch, without a PC.
#
#   sh wxswapd.sh              # loop forever, one swap every 5 minutes
#   INTERVAL=60 sh wxswapd.sh  # for testing
#
# Started at boot by the unit tools/wxswap-install.sh installs on the Tizen 5.5
# watch. On this SM-R800 (Tizen 4.0) there is no writable boot path and no root,
# so nothing starts it at boot: tools/wxswap-keepalive.sh (a 20 s PC user timer,
# tools/wxswap-timer.sh install), tools/season.sh and tools/watch-apply.sh start
# it whenever they find it missing. It is deliberately idempotent: a second copy
# waits for the first instead of fighting it for the dial.
#
# The 5.5 unit is NOT called wxswap.service: that firmware runs only the unit
# names in /etc/systemd/system.d/allowed-units, and a new name is enabled and then
# never executed, silently. The installer picks an allowed name and records it in
# .unit; see docs/AGENT-PLAYBOOK.md, "the allow-list nobody mentions".
#
# Five minutes, not fifteen: a pass is two md5sums and, only on a change, file
# copies on local disk, so looking often costs nothing -- and a weather change
# should not wait a quarter of an hour to reach the glass.
ART="${ART:-/opt/usr/media/wc}"
INTERVAL="${INTERVAL:-300}"
PID="$ART/.wxswapd.pid"
LOG="$ART/.wxswapd.log"

# Is the loop in the PID file still us? A PID can be reused by an unrelated
# process after a reboot, and then "somebody owns that number" would silently
# keep the dial frozen for good.
running_self() {
  [ -f "$PID" ] || return 1
  old="$(head -1 "$PID" 2>/dev/null)"
  case "${old:-}" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$old" 2>/dev/null || return 1
  # dd, not a shell redirect: a process that dies between the two checks has no
  # /proc entry, and the shell's "cannot open" would not be silenced by the
  # command's own 2>/dev/null.
  case "$(dd if="/proc/$old/cmdline" bs=4096 count=1 2>/dev/null | tr '\000' ' ')" in
    *wxswapd*) return 0 ;;
  esac
  return 1
}

logline() {
  printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"
  # Restart=always makes a crash loop fast, and this file lives on a small
  # partition: keep it short.
  tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
}

if running_self; then
  # Another loop already owns the dial. Wait rather than exit: this unit runs
  # with Restart=always, and exiting here would restart it every RestartSec while
  # the other loop keeps the dial.
  logline "another wxswapd (pid $(head -1 "$PID")) is running; waiting"
  while running_self; do sleep 60; done
fi

# `exit` in the handler matters: a trap that only removes the PID file lets TERM
# kill the bookkeeping but not the loop, so a restart found the old process still
# sleeping and called the start a failure. KILL was the only way out.
echo $$ > "$PID"
trap 'rm -f "$PID"; exit 0' EXIT INT TERM
logline "started, every ${INTERVAL}s"

# One pass immediately: after a reboot the dial may be a day behind.
while :; do
  sh "$ART/wxswap.sh" >/dev/null 2>&1
  sleep "$INTERVAL"
done
