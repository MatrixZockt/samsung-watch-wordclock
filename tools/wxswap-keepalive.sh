#!/bin/sh
# Start the on-watch weather loop again after a watch reboot -- without root.
#
#   tools/wxswap-keepalive.sh           # start it only if it is not running
#   tools/wxswap-keepalive.sh --force   # restart it (pick up a changed script)
#   tools/wxswap-keepalive.sh --status  # say what is up, change nothing
#
# WHY THIS IS A PC SCRIPT
#
# The loop (wxswapd.sh) is what keeps the dial on the right weather while this PC
# is away, and it dies with the watch at every reboot. The watch cannot bring it
# back by itself: on this SM-R800 (Tizen 4.0) the root filesystem is read-only,
# /opt/etc is not writable, there is no user systemd, no cron, and an app needs a
# root-registered certificate to install -- so nothing runs as `owner` at boot.
# tools/wxswap-install.sh's unit recipe is for the 5.5 device, not this one; see
# docs/AGENT-PLAYBOOK.md, "6.9 Anything at all, after a reboot".
#
# So the restart comes from here: a user-level systemd timer
# (tools/wxswap-timer.sh install) runs this every 20 s. It exits in well under a
# second when the loop is alive, and does nothing at all when the watch is off or
# unreachable. A reboot is noticed as "sdb answers, but no wxswapd in ps".
#
# TWO THINGS TO KNOW
#
#   * A watch reboot also drops sdb's trust, and only a human can accept the new
#     Allow prompt. The cached address is probed here every tick, and
#     tools/watch-connect.sh is run at most once every 10 min, so the loop comes
#     back on its own as soon as that tap happens.
#   * Nothing on this firmware starts the loop while the watch is away from this
#     PC. If the watch reboots with the PC off, the dial keeps its last strip
#     until the two meet again -- that limit is the firmware's, not the timer's.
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
  state "ps -ef | grep '[w]xswapd.sh' | awk '{print \$2}' | head -1" \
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

if [ -n "$RUNNING" ] && [ "$FORCE" = 0 ] && [ "$pushed" = 0 ]; then
  exit 0                                    # healthy: no output, nothing done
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
