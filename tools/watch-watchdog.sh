#!/usr/bin/env bash
# Self-recovery for the watch: a small on-device watchdog that reboots the
# watch when the thing we depend on dies. This is the last line of defence for
# "I changed something and now I cannot reach it any more".
#
#   tools/watch-watchdog.sh status
#   tools/watch-watchdog.sh install      # needs root; starts it now, no boot changes
#   tools/watch-watchdog.sh stop
#
# What it watches, on the watch, every 30s:
#   * is sdbd still listening on 26101?      -> 3 misses  -> reboot
#   * does wlan0 still hold an IPv4 address? -> 5 misses  -> reboot
# A reboot is the one action that always restores both (sdbd starts on boot,
# Wi-Fi reconnects by itself), and it destroys nothing.
#
# Deliberately NOT installed as a boot service: it is started from this script
# each session and is killed by `stop` or by any reboot, so it can never become
# an untouchable running service, and it never modifies boot config.
#
# Requires root on the watch. Without root nothing here runs.

set -uo pipefail

SDB="${SDB:-$HOME/.local/bin/sdb}"
HERE="$(cd "$(dirname "$0")" && pwd)"
CONNECT="$HERE/watch-connect.sh"
PIDFILE="/home/owner/watchdog.pid"
SCRIPT="/home/owner/watchdog.sh"
LOG="/home/owner/watchdog.log"

log() { printf '%s\n' "$*"; }
die() { log ""; log "REFUSED: $*"; exit 1; }

serial() { "$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}'; }
dev() { "$SDB" -s "$(serial)" "$@"; }

ensure_session() {
  "$SDB" devices 2>/dev/null | grep -q '[[:space:]]device[[:space:]]' || {
    log "no authorised session — trying to connect first"
    [ -x "$CONNECT" ] && "$CONNECT" >/dev/null 2>&1
  }
  [ -n "$(serial)" ] || die "no authorised sdb session"
  [ "$(dev shell id 2>/dev/null | tr -d '\r' | grep -c 'uid=0')" -eq 1 ] \
    || die "not root on the watch (uid != 0). The watchdog needs root to reboot it; nothing was changed."
}

read -r -d '' WATCHDOG_PAYLOAD <<'WATCHDOG_EOF' || true
#!/bin/sh
# Watchdog: reboot the watch if sdbd stops listening or Wi-Fi loses its lease.
# Safe by construction: it only ever reboots, and a reboot always restores us.
INTERVAL=30
LIMIT_DAEMON=3
LIMIT_LEASE=5
LOG=/home/owner/watchdog.log
note() { echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null; }

sdbd_listening() {
  awk '$4 == "0A" { n = split($2, a, ":"); if (a[n] == "65F5") f = 1 } END { exit(f ? 0 : 1) }' /proc/net/tcp
}

has_lease() {
  ip -4 addr show wlan0 2>/dev/null | grep -q 'inet '
}

echo $$ > /home/owner/watchdog.pid
note "watchdog started (pid $$)"
d=0; l=0
while :; do
  if sdbd_listening; then d=0; else d=$((d+1)); note "sdbd not listening ($d/$LIMIT_DAEMON)"; fi
  if has_lease;     then l=0; else l=$((l+1)); note "no IPv4 on wlan0 ($l/$LIMIT_LEASE)";    fi
  if [ "$d" -ge "$LIMIT_DAEMON" ]; then
    note "rebooting to restore sdbd"
    sync; reboot; sleep 30
  fi
  if [ "$l" -ge "$LIMIT_LEASE" ]; then
    note "rebooting to restore Wi-Fi"
    sync; reboot; sleep 30
  fi
  sleep "$INTERVAL"
done
WATCHDOG_EOF

cmd_status() {
  ensure_session
  local pid
  pid="$(dev shell "cat $PIDFILE 2>/dev/null" 2>/dev/null | tr -d '\r')"
  if [ -n "$pid" ] && dev shell "kill -0 $pid 2>/dev/null && echo up" 2>/dev/null | grep -q up; then
    log "watchdog: RUNNING (pid $pid)"
  else
    log "watchdog: not running"
  fi
  log "--- last log lines ---"
  dev shell "tail -n 12 $LOG 2>/dev/null" 2>/dev/null | tr -d '\r' | sed 's/^/    /'
}

cmd_install() {
  ensure_session
  log "pushing watchdog to $SCRIPT"
  printf '%s\n' "$WATCHDOG_PAYLOAD" > /tmp/watchdog.$$.sh
  dev push /tmp/watchdog.$$.sh "$SCRIPT" >/dev/null 2>&1 || die "push failed; nothing changed"
  rm -f /tmp/watchdog.$$.sh
  dev shell "chmod 755 $SCRIPT" >/dev/null 2>&1
  cmd_stop quiet
  log "starting it (this session only — it dies at the next reboot, then re-arm with install)"
  dev shell "setsid sh $SCRIPT >/dev/null 2>&1 & sleep 2; cat $PIDFILE 2>/dev/null" 2>/dev/null | tr -d '\r'
  sleep 1
  cmd_status
}

cmd_stop() {
  ensure_session
  local pid
  pid="$(dev shell "cat $PIDFILE 2>/dev/null" 2>/dev/null | tr -d '\r')"
  if [ -n "$pid" ]; then
    dev shell "kill $pid 2>/dev/null; rm -f $PIDFILE" >/dev/null 2>&1
    [ "${1:-}" = "quiet" ] || log "watchdog stopped (pid $pid)"
  fi
}

case "${1:-}" in
  status)  shift; cmd_status ;;
  install) shift; cmd_install ;;
  stop)    shift; cmd_stop ;;
  -h|--help|"") sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) die "unknown command $1 (status|install|stop)" ;;
esac
