#!/bin/sh
# Put the word clock back when a watch reboot has taken it away.
#
#   tools/watch-repair.sh          # act only if the face is actually missing
#   tools/watch-repair.sh --force  # re-apply unconditionally
#
# Safe to run from a timer: it exits quietly when the watch is healthy or absent,
# and it does nothing at all when the phone is not plugged into this machine.
#
# Why this exists: the watch's root filesystem is read-only and cannot be
# remounted, so no boot hook can be installed. A cold boot lands on the stock
# dial, and the firmware's engineering clock page comes back as the idle/AOD
# clock. Everything the face needs lives on /opt (which survives), so a repair is
# just an apply.
set -u
cd "$(dirname "$0")/.."

LOG="tmp/watch-repair.log"
mkdir -p tmp
say() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

DEV="$(sh tools/watch-relay.sh 2>/dev/null)" || exit 0   # no phone / no watch: nothing to do
[ -n "$DEV" ] || exit 0

state() { sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
vget() { state "vconftool get -f -t string $1" | sed -e 's/.*value = //' -e 's/ (.*//'; }

# pidof cannot see the loader (the kernel truncates the task name), so ask ps.
LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
ENG_CLOCK="$(state 'ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"')"
SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"

if [ "$FORCE" -eq 0 ] && [ "${LOADER:-0}" -gt 0 ] \
   && [ "$SELECTED" = "com.samsung.watchface-galileo-u6" ] \
   && [ "$IDLE_PROVIDER" = "com.samsung.watchface" ]; then
  exit 0                                                  # healthy, say nothing
fi

say "repairing: loader=${LOADER:-none} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown}"

# A cold boot is not just missing art: right afterwards the engine can still fail
# to build the face, and then quietly stores a stock face as the selection again.
# So an apply only counts when the next check still sees our face selected and a
# loader drawing — otherwise let the watch settle and apply again.
attempt=1
while [ "$attempt" -le 3 ]; do
  if ! sh tools/watch-restore.sh >>"$LOG" 2>&1; then
    say "attempt $attempt: apply failed"
  else
    sleep 10
    LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
    SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
    IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"
    if [ "${LOADER:-0}" -gt 0 ] && [ "$SELECTED" = "com.samsung.watchface-galileo-u6" ] \
       && [ "$IDLE_PROVIDER" = "com.samsung.watchface" ]; then
      say "repaired (attempt $attempt)"
      exit 0
    fi
    say "attempt $attempt: loader=${LOADER:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown}, retrying"
  fi
  attempt=$((attempt + 1))
  [ "$attempt" -le 3 ] || break
  sleep 25
  DEV="$(sh tools/watch-relay.sh 2>/dev/null)" || exit 0
  [ -n "$DEV" ] || exit 0
  state() { sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
done

say "repair FAILED after 3 attempts (see $LOG)"
exit 1
