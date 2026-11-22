#!/bin/sh
# Stop the engineering idle clock from ever drawing its yellow/blue page.
#
#   sh tools/eng-clock-off.sh off      # disable it (persistent bits live on /opt)
#   sh tools/eng-clock-off.sh status   # what state is it in
#   sh tools/eng-clock-off.sh on       # put it back exactly as it was
#
# Why this instead of the bind: the bind is volatile and only hits a *new* launch,
# and the page it already painted is a panel layer that survives the process, so a
# reboot always brings the page back. Everything writable that survives a reboot
# lives on /opt, and the app's own data directory there is the one thing it needs in
# order to start and draw. Take that away and there is no page to clear in the
# first place — which also means no boot flash.
#
# It is reversible: the original modes and owner are written to
# /opt/usr/media/wc/eng-data.modes before anything is touched, and `on` restores
# them. `/` stays read-only throughout.
set -u
cd "$(dirname "$0")/.."

MODE="${1:-status}"
case "$MODE" in off|on|status) ;; *) echo "usage: $0 [off|on|status]" >&2; exit 2 ;; esac

DEV="$(sh tools/watch-relay.sh)" || { echo "no watch through the phone" >&2; exit 1; }

cat > tmp/eng-off.device.sh <<'INNER'
MODE="$1"
APP=org.tizen.idle-clock-digital
BIN=/usr/apps/$APP/bin/idle-clock-digital
DATA=/opt/usr/apps/$APP/data
BAK=/opt/usr/media/wc
MODES="$BAK/eng-data.modes"
mkdir -p "$BAK" 2>/dev/null

running() { ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"; }
show() {
  echo "running=$(running) bind=$(mountpoint -q "$BIN" && echo yes || echo no) data=$(stat -c '%a %U:%G' "$DATA" 2>/dev/null)"
}

case "$MODE" in
status)
  show
  echo "saved: $(cat "$MODES" 2>/dev/null || echo '(none)')"
  ;;

off)
  # 1. remember how it was, once
  if [ ! -f "$MODES" ]; then
    stat -c '%a %U:%G' "$DATA" > "$MODES" 2>/dev/null
    echo "saved original state: $(cat "$MODES" 2>/dev/null)"
  fi

  # 2. the persistent half: the app cannot open its own state, so it exits before
  #    it can paint. /opt survives a reboot, so this is the part that lasts.
  chmod 000 "$DATA" 2>/dev/null && echo "data dir closed"

  # 3. the volatile half, for this boot only: a bound /bin/true cannot draw either
  mountpoint -q "$BIN" || mount --bind /bin/true "$BIN" 2>/dev/null

  for p in $(ps -ef | grep "[o]rg.tizen.idle-clock-digital/bin" | awk '{print $2}'); do
    kill -KILL "$p" 2>/dev/null
  done

  # 4. prove it: ask the launcher to start it and see whether anything comes up
  sleep 1
  app_launcher -s "$APP" >/dev/null 2>&1
  sleep 4
  if [ "$(running)" -gt 0 ]; then
    echo "STILL RUNNING after the launcher asked for it — data dir alone is not enough"
  else
    echo "app cannot start (launcher refused, or it exits immediately)"
  fi
  show
  ;;

on)
  while mountpoint -q "$BIN"; do umount "$BIN" || break; done
  if [ -f "$MODES" ]; then
    m="$(awk '{print $1}' "$MODES")"; o="$(awk '{print $2}' "$MODES")"
    chown "$o" "$DATA" 2>/dev/null && echo "owner back to $o"
    chmod "$m" "$DATA" 2>/dev/null && echo "modes back to $m"
    rm -f "$MODES"
  fi
  app_launcher -s "$APP" >/dev/null 2>&1
  sleep 3
  show
  ;;
esac
INNER

timeout 20 sdb -s "$DEV" push tmp/eng-off.device.sh /opt/usr/media/eng-off.sh >/dev/null 2>&1 \
  || { echo "push failed" >&2; exit 1; }
timeout 60 sdb -s "$DEV" shell "sh /opt/usr/media/eng-off.sh $MODE" 2>&1 | tr -d '\r'

case "$MODE" in
off) echo
     echo "Persistent half is in place. It only proves itself across a reboot:"
     echo "  sdb shell 'reboot'   then watch for the page after it comes up." ;;
esac
