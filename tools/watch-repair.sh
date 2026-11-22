#!/bin/sh
# Put the word clock back when a watch reboot has taken it away.
#
#   tools/watch-repair.sh          # act only if the face is actually missing
#   tools/watch-repair.sh --force  # re-apply unconditionally
#
# Made for a timer that ticks every 10 seconds: it does a handful of cheap sdb
# reads and exits in under a second when the face is fine, and it does nothing at
# all when the phone is not plugged into this machine.
#
# Why this exists: the watch's root filesystem is read-only and cannot be
# remounted, so no boot hook can be installed. A cold boot shows the stock dial,
# and the firmware rewrites the idle clock provider back to its engineering clock,
# so the PDA/BATT_LEVEL page comes back with it. Everything the face needs lives on
# /opt (which survives), so a repair is just an apply. No hold window is needed
# here: if the firmware flips something back a second after an apply, the next tick
# ten seconds later fixes it.
set -u
cd "$(dirname "$0")/.."

LOG="tmp/watch-repair.log"
mkdir -p tmp
say() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

MINE="com.samsung.watchface-galileo-u6"
PROVIDER="com.samsung.watchface"

# One repair at a time: the timer ticks every 10 s and a repair takes ~20 s, so a
# manual run must not stack on top of the timer's.
LOCK=tmp/watch-repair.lock
if ! mkdir "$LOCK" 2>/dev/null; then
  if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +5 2>/dev/null)" ]; then
    rm -rf "$LOCK" && mkdir "$LOCK" 2>/dev/null || exit 0     # stale lock
  else
    exit 0
  fi
fi
trap 'rmdir "$LOCK" 2>/dev/null' EXIT INT TERM

DEV=""
connect() {
  DEV="$(sh tools/watch-relay.sh 2>/dev/null)" || DEV=""
  [ -n "$DEV" ] || return 1
}
state() { sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
vget() { state "vconftool get -f -t string $1" | sed -e 's/.*value = //' -e 's/ (.*//'; }

# pidof cannot see the loader (the kernel truncates the task name), so ask ps.
probe() {
  LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
  ENG_CLOCK="$(state 'ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"')"
  SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
  IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"
  UPTIME="$(state 'cut -d. -f1 /proc/uptime')"
  [ "${LOADER:-0}" -gt 0 ] && [ "$SELECTED" = "$MINE" ] && [ "$IDLE_PROVIDER" = "$PROVIDER" ]
}

connect || exit 0                                   # no phone / no watch: nothing to do

if [ "$FORCE" -eq 0 ] && probe; then
  exit 0                                            # healthy: say nothing
fi

say "repairing: loader=${LOADER:-none} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown} uptime=${UPTIME:-?}s"

# Right after a boot the engine can still fail to build the face and then quietly
# stores a stock face as the selection again, so an apply only counts once the next
# probe still sees our face.
attempt=1
while [ "$attempt" -le 3 ]; do
  if ! sh tools/watch-restore.sh >>"$LOG" 2>&1; then
    say "attempt $attempt: apply failed"
  else
    sleep 3
    if connect && probe; then
      say "repaired (attempt $attempt)"
      exit 0
    fi
    say "attempt $attempt: loader=${LOADER:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown}, retrying"
  fi
  attempt=$((attempt + 1))
  [ "$attempt" -le 3 ] || break
  sleep 3
  connect || exit 0
done

say "repair FAILED after 3 attempts (see $LOG)"
exit 1
