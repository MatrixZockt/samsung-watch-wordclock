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
#
# And it must never churn. Measured on the watch: until `atd-server` is masked
# AND the watch has booted again, the factory daemon relaunches the neutered
# engineering clock about a minute after every home restart. "The engineering
# process is alive" is therefore not something a repair can fix live, and the old
# rule (any live engineering process => full reinstall) rewrote the face every
# ~60 s, killed home each time, and held the panel awake. What it does now: one
# quick repair per watch boot, then a logged note that the next boot clears it.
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

# A repair that already failed is not retried on the very next tick: three failed
# attempts plus a 5 s timer is a repair running forever, and every attempt kills
# home on the watch.
COOLDOWN=tmp/watch-repair.cooldown
FULL_STAMP=tmp/watch-repair.full.stamp
ENG_DIR=tmp/watch-repair.eng
if [ "$FORCE" -eq 0 ] && [ -n "$(find "$COOLDOWN" -maxdepth 0 -mmin -1 2>/dev/null)" ]; then
  exit 0
fi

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

# A live engineering process cannot be repainted over the face while the idle
# provider is the face, and before the mask takes effect at boot it comes back
# whatever we do. Once home has been restarted for it in this boot, treat it as
# settled instead of repairing again; a newer boot gets its own one repair.
eng_settled() {
  [ "${ENG_CLOCK:-0}" -eq 0 ] && return 0
  [ -z "${BOOT_ID:-}" ] && return 0        # cannot tell boots apart: do not churn
  [ -f "$ENG_DIR/$BOOT_ID" ] && return 0
  return 1
}

# The face itself: is it drawing, and is the idle provider pointed at it?
face_ok() {
  if [ "$SELECTED" = "$MINE" ]; then
    [ "${LOADER:-0}" -gt 0 ] && [ "$IDLE_PROVIDER" = "$PROVIDER" ]
  else
    [ "$IDLE_PROVIDER" = "$PROVIDER" ]
  fi
}

# pidof cannot see the loader (the kernel truncates the task name), so ask ps.
# 0 = nothing to do, 1 = repair, 2 = cannot read the watch (not our business).
probe() {
  LOADER="$(state 'ps -ef | grep -c "[w]atchface-loader"')"
  ENG_CLOCK="$(state 'ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"')"
  SELECTED="$(vget file/private/com.samsung.watchface/watchface_name)"
  IDLE_PROVIDER="$(vget db/wms/clocks_set_idle)"
  UPTIME="$(state 'cut -d. -f1 /proc/uptime')"
  BOOT_ID=""
  [ "${ENG_CLOCK:-0}" -gt 0 ] && BOOT_ID="$(state 'cat /proc/sys/kernel/random/boot_id 2>/dev/null' | tr -d '-')"

  case "${UPTIME:-}" in ''|*[!0-9]*) return 2 ;; esac
  case "$SELECTED$IDLE_PROVIDER" in *Permission*|*Server*) return 2 ;; esac

  face_ok && eng_settled
}

connect || exit 0                                   # no phone / no watch: nothing to do

probe
STATE=$?
[ "$STATE" -eq 2 ] && exit 0                        # cannot read it yet: leave it alone
if [ "$STATE" -eq 0 ]; then
  # nothing wrong, or a face you chose. An engineering process that has gone for
  # good also clears its marker, so a later relaunch gets one repair again.
  [ "${ENG_CLOCK:-0}" -eq 0 ] && rm -f "$ENG_DIR"/* 2>/dev/null
  [ "$FORCE" -eq 0 ] && exit 0
fi

# quick         = provider + neuter + one home restart (rebuilds whichever face is
#                 selected, so it is safe on a face the user picked). It is the
#                 first thing to try in every case: ~9 s, no art copied.
# full          = the ~20 s reinstall, which also sets the selection and rewrites
#                 the XML: only when a quick repair left the face itself down,
#                 and never more than once every ten minutes.
# provider_only = the engineering page is up while another face is selected: fix the
#                 provider, never touch the selection.
PATH_MODE=quick
[ "$SELECTED" = "$MINE" ] || PATH_MODE=provider_only

say "repairing ($PATH_MODE): loader=${LOADER:-none} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown} uptime=${UPTIME:-?}s"
if [ "${ENG_CLOCK:-0}" -gt 0 ]; then
  say "note: the factory daemon relaunches the engineering clock until the watch boots with atd-server masked (tools/eng-clock-off.sh off); one quick repair per boot, then it is left alone"
fi

quick() {
  timeout 20 sdb -s "$DEV" push tools/face-quick.device.sh /opt/usr/media/face-quick.sh >/dev/null 2>&1 || return 1
  state 'chsmack -a User::Shell /opt/usr/media/face-quick.sh 2>/dev/null; sh /opt/usr/media/face-quick.sh'
  return 0
}

attempt=1
while [ "$attempt" -le 3 ]; do
  if [ "$PATH_MODE" = full ]; then
    if [ -n "$(find "$FULL_STAMP" -maxdepth 0 -mmin -10 2>/dev/null)" ]; then
      say "a full install ran less than 10 min ago and the face is still not up: leaving the watch alone this run"
      : > "$COOLDOWN"
      exit 0
    fi
    sh tools/watch-restore.sh >>"$LOG" 2>&1 || say "attempt $attempt: apply failed"
    : > "$FULL_STAMP"
  else
    quick >>"$LOG" 2>&1 || say "attempt $attempt: push failed"
  fi

  sleep 2
  if connect; then
    probe
    STATE=$?
    [ "$STATE" -eq 2 ] && exit 0                    # cannot read it now: leave it
    if face_ok; then
      # the repair did its job. If the engineering process came back anyway, the
      # mask plus a boot is the only thing left, so record it for this boot and
      # stop restarting home over it.
      if [ "${ENG_CLOCK:-0}" -gt 0 ] && [ -n "${BOOT_ID:-}" ]; then
        mkdir -p "$ENG_DIR"
        : > "$ENG_DIR/$BOOT_ID"
        say "repaired (attempt $attempt, $PATH_MODE); engineering process is back on boot ${BOOT_ID}: it clears at the next watch reboot"
      else
        say "repaired (attempt $attempt, $PATH_MODE)"
      fi
      exit 0
    fi
  fi

  say "attempt $attempt ($PATH_MODE): loader=${LOADER:-0} eng_clock=${ENG_CLOCK:-0} idle_provider=${IDLE_PROVIDER:-unknown} selected=${SELECTED:-unknown}"

  # only the face itself being down escalates; a quick repair that merely leaves
  # the engineering process alive is finished, not a failure
  [ "$PATH_MODE" = quick ] && PATH_MODE=full
  attempt=$((attempt + 1))
  [ "$attempt" -le 3 ] || break
  sleep 2
  connect || exit 0
done

say "repair FAILED after 3 attempts (see $LOG)"
: > "$COOLDOWN"
exit 1
