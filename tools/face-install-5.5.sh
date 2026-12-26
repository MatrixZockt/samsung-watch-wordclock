#!/usr/bin/env bash
# Put the word clock into the `u6` watch-face slot on Tizen 5.5 (retail firmware).
#
#   tools/face-install-5.5.sh               # install / re-install
#   tools/face-install-5.5.sh --ip 1.2.3.4 # connect to this watch over Wi-Fi first
#   tools/face-install-5.5.sh --check       # verify only, change nothing
#   tools/face-install-5.5.sh --slot u1     # use a different slot (see SLOTS below)
#
# The watch must be reachable with sdb (<watch-ip>:26101) and the Allow prompt
# accepted. If it is not connected yet, pass --ip to connect, or run
# `sdb connect <watch-ip>:26101` yourself before this script.
# Also installs wxd.service, the small updater that starts at boot and changes
# the sky strip when the phone's weather changes (no PC needed after install).
#
# Then pick the face once on the watch: Settings -> Watch faces -> "Large".
# The selection lives in vconf, which this firmware refuses us (see below), so
# that one tap is the only step with no software path.
#
# WHY THIS IS DIFFERENT FROM tools/watch-apply.sh (the 4.0 runbook)
#
# The 4.0 image was an engineering build: sdb gave root, `echo System::Privileged
# > /proc/self/attr/current` transitioned Smack, art was bind-mounted over
# /usr/apps/com.samsung.watchface/res/theme/U06, and `vconftool` set the face.
# Retail 5.5 refuses every one of those:
#
#   sdb root on            -> Permission denied
#   echo System::Privileged-> write error: Operation not permitted
#   chsmack -a <label>     -> needs SMACK_MAC_ADMIN we do not have
#   vconftool              -> /usr/bin/vconftool: Permission denied
#   mkdir /opt/usr/apps/.../shared/res -> Permission denied
#
# What IS allowed, measured on the device:
#
#   /opt/usr/media                       world-writable (drwxrwsrwx), 1.6 GB free
#   .../shared/data/watchlist            writable, access="User::App::Shared"
#                                        transmute="TRUE" so pushed files inherit
#                                        a label the engine can read
#   pkgcmd -l                            runs as owner
#
# So the face works without any privilege at all: the art lives under
# /opt/usr/media and the XML points at it by RELATIVE traversal from the theme
# dir, which is what the 4.0 graft also had to do for the same reason (an
# absolute /opt path is rejected and renders black).
#
# One cosmetic limit: the thumbnail beside the name in the picker is Samsung's
# stock dial, because that PNG lives on the read-only system partition.
set -uo pipefail
cd "$(dirname "$0")/.."

SLOT="com.samsung.watchface-galileo-u6"     # shows as "Large" (WDS_CLOCK_MBODY_LARGE)
SHELL_NAME="U6"                              # the slot's <watchface name="...">
CODE="U06"                                   # /usr/apps/.../res/theme/<CODE>
ART_HOST="wordclock/theme/out/com.matrixzockt.wordclock"
ART_DEV="/opt/usr/media/wc"                  # writable, no spaces, survives reboot
DATA="/opt/usr/apps/com.samsung.watchface/shared/data/watchlist"
CHECK=0
WATCH_IP=""

say() { printf '%s\n' "$*"; }
usage() { say "usage: $0 [--check] [--ip <watch-ip>] [--slot <pkgid>]"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --slot)  [ $# -ge 2 ] || { usage; exit 2; }; SLOT="$2"; SHELL_NAME="$(printf '%s' "$2" | sed 's/.*-//' | tr 'a-z' 'A-Z')"; shift ;;
    --slot=*) SLOT="${1#*=}"; SHELL_NAME="$(printf '%s' "$SLOT" | sed 's/.*-//' | tr 'a-z' 'A-Z')" ;;
    --ip)    [ $# -ge 2 ] || { usage; exit 2; }; WATCH_IP="$2"; shift ;;
    --ip=*)  WATCH_IP="${1#*=}" ;;
    -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"; exit 0 ;;
    -*) usage; exit 2 ;;
    *) WATCH_IP="$1" ;;
  esac
  shift
done

SDB="$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")"
SDB_PORT="${SDB_PORT:-26101}"
# A cached address from tools/watch-connect.sh is a safe default for --ip.
if [ -z "$WATCH_IP" ] && [ -f .watch-ip ]; then WATCH_IP="$(head -1 .watch-ip 2>/dev/null)"; fi
DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
if [ -z "${DEV:-}" ] && [ -n "${WATCH_IP:-}" ]; then
  say "connecting to $WATCH_IP:$SDB_PORT ..."
  "$SDB" connect "$WATCH_IP:$SDB_PORT" >/dev/null 2>&1 || true
  i=0
  while [ $i -lt 8 ]; do
    sleep 2
    DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
    [ -n "${DEV:-}" ] && break
    i=$((i + 1))
  done
fi
if [ -z "${DEV:-}" ]; then
  say "No watch is connected to sdb."
  say "  1. On the watch: Settings -> About watch -> Software, tap Software version 5 times (Developer mode)."
  say "  2. Turn Debugging ON and note the IP address the watch shows."
  say "  3. Run: sdb connect <watch-ip>:$SDB_PORT   and tap Allow on the watch."
  say "  4. Run this script again (or pass the IP: $0 $WATCH_IP)."
  exit 1
fi

w() { timeout 60 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }
# The art is 6.5k files now (the fog strips are 300 frames and the falling
# strips 600), and unpacking that is file work, not a query: it does not fit
# the 60 s the small calls get.
wl() { timeout 420 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }
W="$DATA/$SLOT"

# Face XML + icon, built locally so --check can compare against the device.
# Three things must change and each fails silently if missed:
#   * clock-type -> the slot's pkgid, or the engine ignores the file;
#   * every R01/ image prefix -> the relative path to the art (446 of them);
#   * the root element needs 5.5's schema_version / name / size attributes.
# ../.. from res/theme/U06 reaches / ; absolute /opt paths render black.
build_payload() {
  local art_rel="../../../../../../opt/usr/media/wc/" icon_src="$ART_HOST/com.matrixzockt.wordclock.png"
  [ -d "$ART_HOST" ] || { say "REFUSED: $ART_HOST missing (run: cd wordclock/theme && python3 gen.py)"; return 1; }
  rm -rf "/tmp/$SLOT"; mkdir -p "/tmp/$SLOT"
  sed "s|R01/|$art_rel|g; s|com.matrixzockt.wordclock|$SLOT|g" "$ART_HOST/watchface.xml" \
    | sed "1,/^<watchface/{s|^<watchface[^>]*>|<watchface schema_version=\"0.1\" name=\"$SHELL_NAME\" width=\"360\" height=\"360\">|}" \
    > "/tmp/$SLOT/watchface.xml"
  sed "s|com.matrixzockt.wordclock|$SLOT|g" "$ART_HOST/com.matrixzockt.wordclock_result.xml" \
    > "/tmp/$SLOT/${SLOT}_result.xml"
  # The engine's PNG decoder takes colour type 2 or 6 only; the face's own
  # preview is grayscale (type 0) and would draw nothing.
  if command -v magick >/dev/null 2>&1; then
    magick "$icon_src" -define png:color-type=6 "/tmp/$SLOT/${SLOT}.png" 2>/dev/null \
      || cp "$icon_src" "/tmp/$SLOT/${SLOT}.png"
  else
    cp "$icon_src" "/tmp/$SLOT/${SLOT}.png"
  fi
}

verify() {
  local want got
  want="$(md5sum "/tmp/$SLOT/watchface.xml" 2>/dev/null | cut -d' ' -f1)"
  got="$(w "md5sum $W/watchface.xml" | awk '{print $1}' | head -1)"
  say "xml on device : ${got:-<missing>}"
  say "xml expected  : ${want:-<not built locally>}"
  [ -n "$want" ] && [ "$want" = "$got" ] || return 1
  # Counts, not thresholds: the petal strip follows the fps in gen.py (90 frames
  # now, 300 before), so a fixed ">400 references" would refuse a shorter strip
  # that is perfectly complete. Compare against what is being installed.
  local want_n got_n
  want_n="$(grep -c "$ART_DEV/" "/tmp/$SLOT/watchface.xml")"
  got_n="$(w "grep -c '$ART_DEV/' $W/watchface.xml")"
  say "art references: $got_n (expected $want_n)"
  [ "$want_n" -gt 0 ] && [ "$got_n" = "$want_n" ] || return 1
  local want_a got_a
  want_a="$(ls "$ART_HOST" | wc -l)"
  got_a="$(w "ls $ART_DEV 2>/dev/null | wc -l")"
  say "art files     : $got_a (expected $want_a)"
  [ "$want_a" -gt 0 ] && [ "$got_a" -ge "$want_a" ] || return 1
  say "OK — face is staged in $SLOT"
}

build_payload || exit 1
if [ "$CHECK" = 1 ]; then verify; exit $?; fi

# 1. Artwork. One tar, not 1123 pushes. The drift strips are cleared first: their
# frame counts follow the fps in gen.py, so a shorter strip would otherwise
# leave the frames beyond it behind on the device for good.
say "staging artwork -> $ART_DEV"
tar -czf /tmp/wc.tgz -C "$ART_HOST" . || exit 1
timeout 420 "$SDB" -s "$DEV" push /tmp/wc.tgz /opt/usr/media/wc.tgz >/dev/null || exit 1
# `frost*.png` goes too: the frozen pane is a strip state now (`ice.png`,
# linked over the live frames), and stale overlay art nothing reads is worse
# than absent -- it is what a later "just copy frost.png, it changed before"
# fix would grab.
wl "mkdir -p $ART_DEV && rm -f $ART_DEV/petals_*.png $ART_DEV/snow_*.png $ART_DEV/leaf_*.png $ART_DEV/frost*.png && cd $ART_DEV && tar xzf ../wc.tgz && rm -f ../wc.tgz" >/dev/null

# 2. Push the built payload into the writable data tree. Labels come from the directory's
#    transmute rule (User::App::Shared), which the engine can read.
say "installing into $W"
# The slot is kept read-only so the watch's own colour customizer (which belongs
# to the stock "Large" face that owns this slot) cannot rebuild it over ours:
# open it for this write, then lock it again below. The reference copies in
# $ART_DEV/.face are what tools/face-guard-5.5.sh restores from.
w "mkdir -p $W; chmod 777 $W 2>/dev/null; chmod 777 $W/watchface.xml $W/${SLOT}_result.xml $W/${SLOT}.png 2>/dev/null" >/dev/null
for f in "watchface.xml" "${SLOT}_result.xml" "${SLOT}.png"; do
  timeout 60 "$SDB" -s "$DEV" push "/tmp/$SLOT/$f" "$W/$f" >/dev/null || { say "REFUSED: push of $f failed"; exit 1; }
done
# /opt/usr/apps/.shared/com.samsung.watchface/data/result.xml holds the colour and
# complication choice of the face the picker last customized. If it still names
# this slot with Samsung's choice, put ours back with the slot.
wl "SH=/opt/usr/apps/.shared/com.samsung.watchface/data; if [ -f \$SH/result.xml ] && grep -q $SLOT \$SH/result.xml; then cp $W/${SLOT}_result.xml \$SH/result.xml; fi" >/dev/null
# Reference copies live under /opt/usr/media, which the customizer never writes.
wl "mkdir -p $ART_DEV/.face && cp $W/watchface.xml $W/${SLOT}_result.xml $W/${SLOT}.png $ART_DEV/.face/ && chmod 444 $W/watchface.xml $W/${SLOT}_result.xml $W/${SLOT}.png 2>/dev/null; chmod 555 $W 2>/dev/null" >/dev/null

# 3. Put the dial back in the state it was in. The tarball above carries the
#    BLOSSOM strip as petals_000..299.png, so extracting it silently reverts a
#    snowy, rainy or frosted dial while .season still says otherwise -- which
#    is exactly what happened: the watch went back to blossoms and season.sh
#    reported "no change". Re-apply whatever the stamps say.
HERE="$(cd "$(dirname "$0")" && pwd)"
# Weather loop at boot: Tizen 5.5 starts wxd.service as the owner user, with no
# PC, no root and no signature. It also pushes the scripts, wxd and the TLS
# bundle the updater needs.
if [ -f "$HERE/wxswap-autostart.sh" ]; then
  say "installing weather auto-start (wxd.service)"
  sh "$HERE/wxswap-autostart.sh" install || say "WARNING: weather auto-start not installed -- the face still works; run: sh tools/wxswap-autostart.sh"
fi
function refresh_live() { timeout 240 sh "$HERE/season.sh" --refresh; }
if [ -f "$HERE/season.sh" ]; then
  refresh_live || say "WARNING: live strip/overlays not re-applied"
fi

verify || exit 1
say ""
say "next: on the watch pick Settings -> Watch faces -> the slot's stock name"
say "      (galileo-u6 is called \"Large\"). Only that tap can write the vconf"
say "      key on retail 5.5, and the engine reloads the slot when it changes."
