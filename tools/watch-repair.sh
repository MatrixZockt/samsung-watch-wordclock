#!/bin/sh
# Put the word clock back when a watch reboot has taken it away.
#
#   tools/watch-repair.sh          # act only if the face is actually missing
#   tools/watch-repair.sh --force  # re-apply unconditionally
#
# Made for a timer that ticks every few seconds: it does a handful of cheap sdb
# reads and exits in under a second when the face is fine, and it does nothing at
# all when the phone is not plugged into this machine.
#
# Two different jobs, because they cost very different amounts:
#   * quick — the face is fine, the firmware just rewrote the idle clock provider
#     so home puts the engineering page on top. Undone in about 5 s by
#     face-quick.device.sh (provider, neuter, one home restart).
#   * full  — art or selection actually missing: the ~20 s reinstall.
# A boot is nearly always the quick case, and the length of that quick case is the
# ugly flash you see after a reboot.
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
# bounded: a shell call against a watch that is mid-reboot can hang for minutes,
# and one hung call used to hold the repair lock until the next reboot
state() { timeout 12 sdb -s "$DEV" shell "$1" 2>/dev/null | tr -d '\r'; }
# vconf sometimes answers with its own error banner ("Server is not running"); that
# must never be read as a value, or the health check flaps and repairs in a loop.
vget() {
  state "vconftool get -f -t string $1" \
    | grep -v 'Server is not running' \
    | sed -e 's/.*value = //' -e 's/ (.*//' -e 's/[[:space:]]*$//'
}

# pidof cannot see the loader (the kernel truncates the task name), so ask ps.
probe() {
  LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
  ENG_CLOCK="$(state 'ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"')"
  SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
  IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"
  UPTIME="$(state 'cut -d. -f1 /proc/uptime')"
  # 2 = could not read the watch at all (booting, session gone, not root yet). That
  # is not "unhealthy": repairing then is what fired a pointless full reinstall in
  # the middle of a boot and made the whole thing look like a loop.
  case "${UPTIME:-}" in ''|*[!0-9]*) return 2 ;; esac
  case "$SELECTED$IDLE_PROVIDER" in *Permission*|*Server*) return 2 ;; esac
  [ "${LOADER:-0}" -gt 0 ] && [ "$SELECTED" = "$MINE" ] && [ "$IDLE_PROVIDER" = "$PROVIDER" ]
}

connect || exit 0                                   # no phone / no watch: nothing to do

probe
STATE=$?
[ "$STATE" -eq 2 ] && exit 0                        # cannot read it yet: leave it alone
[ "$STATE" -eq 0 ] && [ "$FORCE" -eq 0 ] && exit 0  # healthy: say nothing

# Our face is still the selected one => the art on /opt is intact and a home
# restart alone rebuilds the loader, so the quick path is enough even when the
# loader is missing (it always is at boot: home has not drawn the face yet).
# Only a lost selection needs the full install.
PATH_MODE=full
if [ "$SELECTED" = "$MINE" ]; then
  PATH_MODE=quick
fi

say "repairing ($PATH_MODE): loader=${LOADER:-none} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown} uptime=${UPTIME:-?}s"

quick() {
  timeout 20 sdb -s "$DEV" push tools/face-quick.device.sh /opt/usr/media/face-quick.sh >/dev/null 2>&1 || return 1
  state 'chsmack -a User::Shell /opt/usr/media/face-quick.sh 2>/dev/null; sh /opt/usr/media/face-quick.sh'
  return 0
}

attempt=1
while [ "$attempt" -le 3 ]; do
  if [ "$PATH_MODE" = quick ]; then
    quick >>"$LOG" 2>&1 || say "attempt $attempt: push failed"
  else
    sh tools/watch-restore.sh >>"$LOG" 2>&1 || say "attempt $attempt: apply failed"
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

  # a quick fix that did not stick means something more than the provider is wrong
  PATH_MODE=full
  attempt=$((attempt + 1))
  [ "$attempt" -le 3 ] || break
  sleep 2
  connect || exit 0
done

say "repair FAILED after 3 attempts (see $LOG)"
exit 1
