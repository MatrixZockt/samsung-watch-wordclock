#!/bin/sh
# Put the word clock back when a watch reboot has taken it away.
#
#   tools/watch-repair.sh          # act only if the face is actually missing
#   tools/watch-repair.sh --force  # re-apply unconditionally
#
# Made for a timer that ticks every few seconds: it does a handful of cheap sdb
# reads and exits in under a second when there is nothing to do, and it does
# nothing at all when the phone is not plugged into this machine.
#
# It must never fight a deliberate choice of face. What counts as broken:
#   * our face is selected but not drawing, or the idle provider is not the face
#     (that is the boot case: the firmware puts its engineering clock back);
#   * some other face is selected and the engineering page is on screen anyway.
# If another face is selected and nothing is wrong, this exits silently.
set -u
cd "$(dirname "$0")/.."

LOG="tmp/watch-repair.log"
mkdir -p tmp
say() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

MINE="com.samsung.watchface-galileo-u6"
PROVIDER="com.samsung.watchface"

# One repair at a time: the timer ticks every few seconds and a full apply takes
# ~20 s, so a manual run must not stack on top of the timer's.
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
state() { timeout 12 sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
vget() {
  state "vconftool get -f -t string $1" \
    | grep -v 'Server is not running' \
    | sed -e 's/.*value = //' -e 's/ (.*//' -e 's/[[:space:]]*$//'
}

# A session that is reachable but not root is useless here: every vconf write is
# refused and the values read back as error text. That is exactly what happens when
# the sdb transport reconnects by itself after a watch reboot, so insist on uid 0.
connect() {
  i=0
  while [ "$i" -lt 2 ]; do
    DEV="$(sh tools/watch-relay.sh 2>/dev/null)" || DEV=""
    if [ -n "$DEV" ] && [ "$(state 'id -u')" = "0" ]; then
      return 0
    fi
    i=$((i + 1))
    sleep 2
  done
  return 1
}

# pidof cannot see the loader (the kernel truncates the task name), so ask ps.
# 0 = nothing to do, 1 = repair, 2 = cannot read the watch (not our business).
probe() {
  LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
  ENG_CLOCK="$(state 'ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"')"
  SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
  IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"
  UPTIME="$(state 'cut -d. -f1 /proc/uptime')"

  case "${UPTIME:-}" in ''|*[!0-9]*) return 2 ;; esac
  case "$SELECTED$IDLE_PROVIDER" in *Permission*|*Server*) return 2 ;; esac

  if [ "$SELECTED" = "$MINE" ]; then
    # ours: fine only when it is drawing, the idle clock is the face, and the
    # engineering clock is not alive to repaint its page over it
    [ "${LOADER:-0}" -gt 0 ] && [ "$IDLE_PROVIDER" = "$PROVIDER" ] && [ "${ENG_CLOCK:-0}" -eq 0 ]
    return $?
  fi
  # someone else's face is selected: leave it alone unless the engineering clock
  # is what the watch is showing
  [ "$IDLE_PROVIDER" = "$PROVIDER" ] && [ "${ENG_CLOCK:-0}" -eq 0 ]
}

connect || exit 0                                   # no phone / no watch: nothing to do

probe
STATE=$?
[ "$STATE" -eq 2 ] && exit 0                        # cannot read it yet: leave it alone
if [ "$STATE" -eq 0 ] && [ "$FORCE" -eq 0 ]; then
  exit 0                                            # nothing wrong, or a face you chose
fi

# quick         = provider + neuter + one home restart (rebuilds whichever face is
#                 selected, so it is safe on a face the user picked)
# full          = the ~20 s reinstall, which also sets the selection: only ever for
#                 our own face
# provider_only = the engineering page is up while another face is selected: fix the
#                 provider, never touch the selection
if [ "$SELECTED" = "$MINE" ]; then
  if [ "${LOADER:-0}" -gt 0 ] && [ "$IDLE_PROVIDER" = "$PROVIDER" ]; then
    PATH_MODE=full
  else
    PATH_MODE=quick
  fi
else
  PATH_MODE=provider_only
fi

say "repairing ($PATH_MODE): loader=${LOADER:-none} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown} uptime=${UPTIME:-?}s"

quick() {
  timeout 20 sdb -s "$DEV" push tools/face-quick.device.sh /opt/usr/media/face-quick.sh >/dev/null 2>&1 || return 1
  state 'chsmack -a User::Shell /opt/usr/media/face-quick.sh 2>/dev/null; sh /opt/usr/media/face-quick.sh'
  return 0
}

attempt=1
while [ "$attempt" -le 3 ]; do
  if [ "$PATH_MODE" = full ]; then
    sh tools/watch-restore.sh >>"$LOG" 2>&1 || say "attempt $attempt: apply failed"
  else
    quick >>"$LOG" 2>&1 || say "attempt $attempt: push failed"
  fi

  sleep 2
  if connect; then
    probe
    if [ $? -eq 0 ]; then
      say "repaired (attempt $attempt, $PATH_MODE)"
      exit 0
    fi
  fi
  say "attempt $attempt ($PATH_MODE): loader=${LOADER:-0} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown}"

  # a quick fix that did not stick may mean the art or the selection is gone, and
  # only the full install can recover that — but only for our own face
  [ "$PATH_MODE" = quick ] && PATH_MODE=full
  attempt=$((attempt + 1))
  [ "$attempt" -le 3 ] || break
  sleep 2
  connect || exit 0
done

say "repair FAILED after 3 attempts (see $LOG)"
exit 1
