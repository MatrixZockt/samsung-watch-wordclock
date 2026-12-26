#!/bin/sh
# Start the on-watch weather loop again after a watch reboot -- without root.
#
#   tools/wxswap-keepalive.sh           # start it only if it is not running
#   tools/wxswap-keepalive.sh --force   # restart it (pick up a changed script)
#   tools/wxswap-keepalive.sh --status  # say what is up, change nothing
#
# ON TIZEN 5.5 IT STARTS ITSELF AT BOOT
#
# The watch runs a systemd user manager for owner from boot, and reads service
# files from ~/.config/systemd/user (on /opt, writable, no signature check).
# tools/wxswap-autostart.sh installs wxd.service there, so the loop (wxswapd.sh)
# starts by itself after a reboot with no PC and no root.
#
# This script now only pushes changed scripts and restarts that service (or, on
# the old 4.0 eng watch with no user systemd, starts the loop by hand). The PC
# keepalive timer was removed on 26 Dec; nothing here is needed at boot.
#
# TWO THINGS TO KNOW
#
#   * A watch reboot also drops sdb's trust, and only a human can accept the new
#     Allow prompt. That tap is only needed for this PC to connect again -- the
#     watch's own wxd.service starts without it.
#   * A watch that is away from this PC still runs the loop; this script is not
#     the boot hook any more.
set -u
cd "$(dirname "$0")/.."

ART=/opt/usr/media/wc
LOG="tmp/wxswap-keepalive.log"
STAMP="tmp/wxswap-keepalive.started"
CONNECT_STAMP="tmp/wxswap-keepalive.connect"
CONNECT_EVERY=600          # seconds between full discovery runs
SDB="$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")"

mkdir -p tmp
say() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
# The timer runs often, so only actions and failures are written -- a file that
# grows on every healthy tick is noise, not a log.
tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"

FORCE=0
case "${1:-}" in
  --force) FORCE=1 ;;
  --status) FORCE=2 ;;
esac

state() { timeout 20 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }
svc_state() {
  state "export XDG_RUNTIME_DIR=/run/user/\$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus; $1"
}

# A session that is already authorised is the cheap case: the timer must not run
# the whole discovery chain (ARP sweep, nmap) every 20 s. Only when sdb has no
# device is anything else tried, and then at most once every CONNECT_EVERY.
find_device() {
  DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
  [ -n "$DEV" ] && return 0

  ip="$(head -1 .watch-ip 2>/dev/null)"
  if [ -n "$ip" ]; then
    # Is the sdb port even open? One 2 s TCP probe beats a 30 s retry loop.
    if timeout 2 bash -c "exec 3<>/dev/tcp/$ip/26101" 2>/dev/null; then
      "$SDB" connect "$ip:26101" >/dev/null 2>&1
      DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
      [ -n "$DEV" ] && return 0
    fi
  fi

  # The address may have moved (DHCP) or the trust prompt was answered since the
  # last look: rediscover, but not on every tick.
  if [ -z "$(find "$CONNECT_STAMP" -maxdepth 0 -mmin -$((CONNECT_EVERY / 60)) 2>/dev/null)" ]; then
    : > "$CONNECT_STAMP"
    sh tools/watch-connect.sh >/dev/null 2>&1
    DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
  fi
  [ -n "$DEV" ]
}

# Is the loop in ps? The PID file alone is not enough: a reboot reuses PIDs, and
# `kill -0` on a recycled number would claim the loop is up forever.
loop_pid() {
  # A user-service process carries another Smack label, so the shell's ps does
  # not list it; ask systemd for its MainPID first (0 / empty means not active).
  P="$(svc_state "systemctl --user show wxd.service -p MainPID --value 2>/dev/null" \
    | tr -d '\r' | awk '/^[1-9][0-9]*$/ {print; exit}')"
  if [ -n "$P" ]; then printf '%s\n' "$P"; return; fi
  state "ps -ef | grep -E '[w]xd|[w]xswapd.sh' | awk '{print \$2}' | head -1" \
    | awk '/^[0-9]+$/ {print; exit}'
}

find_device || exit 0                       # no watch: nothing to do, say nothing
[ -n "$DEV" ] || exit 0

RUNNING="$(loop_pid)"

if [ "$FORCE" = 2 ]; then
  if [ -n "$RUNNING" ]; then
    echo "loop: running (pid $RUNNING) on $DEV"
  else
    echo "loop: not running on $DEV"
  fi
  S="$(svc_state "systemctl --user is-enabled wxd.service 2>/dev/null; systemctl --user is-active wxd.service 2>/dev/null" | tr '\n' ' ')"
  case "$S" in *enabled*|*active*) echo "service wxd.service: $S" ;; esac
  exit 0
fi

# The word clock's slot is also checked every tick: Settings -> Watch faces ->
# colour belongs to the stock face that owns the slot, and choosing a colour
# rebuilds the slot over ours. tools/face-guard-5.5.sh puts the reference copies
# back when that happens; silent when the face is intact.
sh tools/face-guard-5.5.sh >/dev/null 2>&1 || true

# Keep the scripts on the watch current, so a fix reaches the device even when
# nobody runs tools/season.sh. Compare content, not existence.
pushed=0
for f in wxswap.sh wxswapd.sh; do
  L="$(md5sum "tools/$f" 2>/dev/null | awk '{print $1}')"
  R="$(state "md5sum $ART/$f 2>/dev/null" | awk '{print $1}')"
  if [ -n "$L" ] && [ "$L" != "$R" ]; then
    say "pushing $f to $ART"
    "$SDB" -s "$DEV" push "tools/$f" "$ART/$f" >/dev/null 2>&1 || { say "push failed: $f"; exit 1; }
    state "chmod 755 $ART/$f" >/dev/null
    pushed=1
  fi
done
# wxd (tools/wxd.c) waits for the phone-fed weather file with inotify instead
# of polling; wxswapd.sh hands over to it.
if [ -f tools/bin/wxd ]; then
  L="$(md5sum tools/bin/wxd 2>/dev/null | awk '{print $1}')"
  R="$(state "md5sum $ART/bin/wxd 2>/dev/null" | awk '{print $1}')"
  if [ -n "$L" ] && [ "$L" != "$R" ]; then
    say "pushing wxd to $ART/bin"
    state "mkdir -p $ART/bin" >/dev/null 2>&1
    "$SDB" -s "$DEV" push tools/bin/wxd "$ART/bin/wxd" >/dev/null 2>&1 || { say "push failed: wxd"; exit 1; }
    state "chmod 755 $ART/bin/wxd" >/dev/null
    pushed=1
  fi
fi
# btcl (tools/btcl.c) reports adapter state and whether a bonded phone is
# connected; wxswap.sh uses it to keep the Wi-Fi fallback off while a phone is
# linked over Bluetooth.
if [ -f tools/bin/btcl ]; then
  L="$(md5sum tools/bin/btcl 2>/dev/null | awk '{print $1}')"
  R="$(state "md5sum $ART/bin/btcl 2>/dev/null" | awk '{print $1}')"
  if [ -n "$L" ] && [ "$L" != "$R" ]; then
    say "pushing btcl to $ART/bin"
    state "mkdir -p $ART/bin" >/dev/null 2>&1
    "$SDB" -s "$DEV" push tools/bin/btcl "$ART/bin/btcl" >/dev/null 2>&1 || { say "push failed: btcl"; exit 1; }
    state "chmod 755 $ART/bin/btcl" >/dev/null
    pushed=1
  fi
fi

if [ -n "$RUNNING" ] && [ "$FORCE" = 0 ] && [ "$pushed" = 0 ]; then
  exit 0                                    # healthy: no output, nothing done
fi

# 5.5: the loop is a systemd user service, so restart it there instead of
# killing and re-launching by hand.
if [ "$(svc_state "systemctl --user is-enabled wxd.service 2>/dev/null")" = enabled ]; then
  say "restarting wxd.service on $DEV"
  svc_state "systemctl --user restart wxd.service" >/dev/null
  sleep 2
  RUNNING="$(loop_pid)"
  if [ -n "$RUNNING" ]; then
    say "started the loop (pid $RUNNING) -- wxd.service"
    : > "$STAMP"
    exit 0
  fi
  say "could not start wxd.service; see $ART/.wxswapd.log on the watch"
  exit 1
fi

# A running loop keeps the wxswapd.sh it started with, so a changed script needs
# a restart; a reboot leaves no loop at all, which is the case this exists for.
OLD="$RUNNING"
if [ -n "$OLD" ]; then
  say "stopping the loop (pid $OLD) for an updated wxswapd.sh"
  state "kill $OLD 2>/dev/null" >/dev/null
  sleep 2
  if [ -n "$(loop_pid)" ]; then
    # busybox ash runs a trap only after the foreground command returns, so TERM
    # sent during `sleep 300` can sit unhandled for the rest of that sleep -- and
    # older copies of the loop trap TERM without exiting at all. KILL cannot be
    # trapped; the new loop rewrites the PID file when it starts.
    state "kill -9 $OLD 2>/dev/null" >/dev/null
    sleep 1
  fi
  # Ask about THAT pid. A loop that already replaced it is fine, not a failure.
  NOW="$(loop_pid)"
  if [ "$NOW" = "$OLD" ]; then
    say "the old loop (pid $OLD) would not stop"
    exit 1
  fi
fi

# The loop is idempotent (it waits on a live PID file instead of fighting for the
# dial), so a stray start costs a sleeper, never two loops swapping at once.
#
# setsid AND the trailing sleep are both load-bearing, measured on the watch:
# a plain `nohup ... &` leaves a child the session teardown kills in the same
# instant, so the loop was gone by the next tick (no log line, no PID); keeping
# the sdb shell alive for a moment lets setsid's child reparent and survive.
state "setsid sh $ART/wxswapd.sh >/dev/null 2>&1 </dev/null & sleep 2" >/dev/null 2>&1
sleep 1

RUNNING="$(loop_pid)"
if [ -n "$RUNNING" ]; then
  if [ "$RUNNING" = "$OLD" ]; then
    say "the loop reported the old pid $OLD; it did not start"
    exit 1
  fi
  say "started the loop (pid $RUNNING) -- the watch had none"
  : > "$STAMP"
  exit 0
fi

say "could not start the loop (pid ${RUNNING:-none}); see $ART/.wxswapd.log on the watch"
exit 1
