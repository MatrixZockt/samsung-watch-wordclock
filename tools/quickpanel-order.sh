#!/bin/sh
# Set the order of the watch's quick panel — and actually make it stick.
#
# The panel list is NOT in an XML or a vconf key. com.samsung.windicator keeps one
# file per slot in
#   /opt/usr/apps/com.samsung.windicator/data/.pref/<sha1("<index>")>
# with the record layout  u32 key_len | key | u32 type(1=string) | value
# and keys are plain "0", "1", ... in panel order.
#
# Why a naive write does nothing (23 Nov): the app runs as uid 5001 with the Smack
# label User::Pkg::com.samsung.windicator. Files created from an sdb shell carry
# User::Shell, so the app cannot read them, silently falls back to
# res/quick_setting_default_items.xml, and then cannot save that factory list
# either:
#   preference_set_string : key(6/theater_mode) error (13 / Permission denied)
# Every write here fixes owner and label, restarts the app, and proves it read.
#
# Undo: each write backs the slot files up to
# /opt/usr/media/qp-pref-backup-<timestamp> on the watch; use `restore`.
#
# Usage:
#   tools/quickpanel-order.sh show
#   tools/quickpanel-order.sh set brightness sound_mode do_not_disturb wifi \
#       bt_headset power_saving_mode find_my_mobile good_night [always_on_display]
#   tools/quickpanel-order.sh restore /opt/usr/media/qp-pref-backup-20261123-103818
set -eu
cd "$(dirname "$0")/.."

DEVICE_SCRIPT=/opt/usr/media/qp-order.sh

# Every tile name the firmware knows (res/quick_setting_default_items.xml). A name
# outside this list draws nothing, so refuse it instead of writing a blank tile.
VALID="power_saving_mode flight_mode volume do_not_disturb always_on_display
brightness theater_mode settings sound_mode battery_management touch_sensitivity
location wifi nfc music find_my_mobile good_night bt_headset swim_mode"
VALID="$(echo $VALID)"   # one line, so the space-padded match below works

# Hard limit, measured: the loader reads slots in a loop bounded by
#   cmp r4, #0x8 / bne loop      (windicator, quick_setting insert/load path)
# so slots 0..7 only. There is no second page on this firmware: eight tiles,
# four columns by two rows, one page. A ninth slot is written and then ignored.
MAX=8

usage() {
  echo "usage: tools/quickpanel-order.sh show" >&2
  echo "       tools/quickpanel-order.sh set <tile> ... (max 8, first is top-left)" >&2
  echo "       tools/quickpanel-order.sh restore <backup-dir-on-watch>" >&2
  exit 2
}

dev() { # dev <local script> <args...>
  timeout 20 sdb -s "$DEV" push "$1" "$DEVICE_SCRIPT" >/dev/null || {
    echo "could not push the script to the watch" >&2; return 1; }
  shift
  timeout 120 sdb -s "$DEV" shell sh "$DEVICE_SCRIPT" "$@" 2>&1 | tr -d '\r'
}

CMD="${1:-}"
[ -n "$CMD" ] || usage

DEV="$(sh tools/watch-relay.sh)" || { echo "watch not reachable through the phone" >&2; exit 1; }
echo "sdb device: $DEV"

case "$CMD" in
show)
  cat > /tmp/qp-show.sh <<'EOS'
P=/opt/usr/apps/com.samsung.windicator/data/.pref
for i in 0 1 2 3 4 5 6 7 8 9; do
  f="$P/$(printf '%s' "$i" | sha1sum | cut -c1-40)"
  [ -f "$f" ] && printf '%s: %s\n' "$i" "$(tail -c +10 "$f")"
done
EOS
  dev /tmp/qp-show.sh
  exit 0
  ;;

restore)
  shift
  BK="${1:-}"
  [ -n "$BK" ] || usage
  cat > /tmp/qp-restore.sh <<'EOS'
P=/opt/usr/apps/com.samsung.windicator/data/.pref
LBL='User::Pkg::com.samsung.windicator'
BK="$1"
[ -d "$BK" ] || { echo "no such backup on the watch: $BK" >&2; exit 1; }
for f in "$P"/*; do rm -f "$f"; done
for f in "$BK"/*; do
  n="$(basename "$f")"
  cp -p "$f" "$P/$n" || exit 1
  chown 5001:1051 "$P/$n"
  chmod 644 "$P/$n"
  chsmack -a "$LBL" "$P/$n" 2>/dev/null
done
echo "restored $(ls "$BK" | wc -l) slot files from $BK"
dlogutil -c >/dev/null 2>&1
kill -KILL "$(pidof windicator)" 2>/dev/null
i=0
while [ "$i" -lt 25 ]; do sleep 1; i=$((i + 1)); [ -n "$(pidof windicator)" ] && break; done
[ -n "$(pidof windicator)" ] && echo "panel app restarted" || echo "reboot the watch to reload the panel" >&2
EOS
  dev /tmp/qp-restore.sh "$BK"
  exit $?
  ;;

set)
  shift
  [ "$#" -ge 1 ] || usage
  [ "$#" -le "$MAX" ] || {
    echo "the panel holds exactly $MAX tiles (it reads slots 0..7 only) — drop one" >&2
    exit 2
  }
  for n in "$@"; do
    case " $VALID " in
      *" $n "*) ;;
      *) echo "unknown tile '$n' — valid: $(echo $VALID)" >&2; exit 2 ;;
    esac
  done
  ;;

*) usage ;;
esac

# --- set: write slots, fix owner + label, restart, verify -------------------
{
  cat <<'EOS'
P=/opt/usr/apps/com.samsung.windicator/data/.pref
LBL='User::Pkg::com.samsung.windicator'
BK=/opt/usr/media/qp-pref-backup-$(date +%Y%m%d-%H%M%S)

w() { # w <index> <tile name>
  k="$1"; v="$2"
  f="$P/$(printf '%s' "$k" | sha1sum | cut -c1-40)"
  printf '\001\000\000\000%s\001\000\000\000%s' "$k" "$v" > "$f.new" || return 1
  chmod 644 "$f.new"
  mv -f "$f.new" "$f" || return 1
  # owner + label are the whole point: without them the app cannot read the file
  chown 5001:1051 "$f"
  chsmack -a "$LBL" "$f" 2>/dev/null
  [ "$(chsmack "$f" | sed 's/.*access="//;s/"$//')" = "$LBL" ] || {
    echo "FAILED to label slot $k" >&2; return 1; }
}

mkdir -p "$P" "$BK" || exit 1
cp -p "$P"/* "$BK"/ 2>/dev/null
echo "backup: $BK ($(ls "$BK" 2>/dev/null | wc -l) files)"

# Clear every slot first: a leftover higher index keeps a dead tile alive.
i=0
while [ "$i" -lt 16 ]; do
  rm -f "$P/$(printf '%s' "$i" | sha1sum | cut -c1-40)"
  i=$((i + 1))
done

EOS
  i=0
  for n in "$@"; do
    printf 'w %s %s || exit 1\n' "$i" "$n"
    i=$((i + 1))
  done
  cat <<'EOS'

echo "== slots written"
for i in 0 1 2 3 4 5 6 7 8 9; do
  f="$P/$(printf '%s' "$i" | sha1sum | cut -c1-40)"
  [ -f "$f" ] && printf '%s: %s\n' "$i" "$(tail -c +10 "$f")"
done

# The app holds the list in memory; only a restart makes it re-read. The system
# respawns it within a couple of seconds.
dlogutil -c >/dev/null 2>&1
kill -KILL "$(pidof windicator)" 2>/dev/null
n=0
while [ "$n" -lt 25 ]; do
  sleep 1; n=$((n + 1))
  [ -n "$(pidof windicator)" ] && break
done
[ -n "$(pidof windicator)" ] || { echo "panel app did not respawn — reboot the watch" >&2; exit 3; }
sleep 4

# If the app rejects a slot the fallback is a permission error, which is exactly
# how the silent "nothing happened" showed up before.
errs=$(dlogutil -d 2>/dev/null | grep -c 'preference_set_string.*error' || true)
echo "preference errors after restart: ${errs:-0}"
if [ "${errs:-0}" != 0 ]; then
  echo "the panel could not read a slot — owner or label is wrong" >&2
  dlogutil -d 2>/dev/null | grep 'preference_set_string.*error' | tail -5 >&2
  exit 4
fi
echo "panel loaded the new order"
EOS
} > /tmp/qp-set.sh

dev /tmp/qp-set.sh
