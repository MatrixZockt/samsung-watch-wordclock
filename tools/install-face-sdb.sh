#!/usr/bin/env bash
# Push wordclock.face onto the watch and make the Facer watch app load it.
#
# The watch app renders faces/facer.face from inside its own package. We
# replace that file (keeping a one-time .orig backup), then restart the app so
# it re-reads the face. No phone, no pairing, no certificate.
set -euo pipefail

SDB="${SDB:-$HOME/.local/bin/sdb}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FACE="$ROOT/wordclock/wordclock.face"
APP="WHacpW7DCN.FaceriOS"
die() { echo "ERROR: $*" >&2; exit 1; }

# The address is discovered, not stored: .watch-ip is written by watch-connect.sh.
IP="${WATCH_IP:-$(cat "$ROOT/.watch-ip" 2>/dev/null)}"
[ -n "$IP" ] || die "watch address unknown - run tools/watch-connect.sh first, or set WATCH_IP"

[ -f "$FACE" ] || die "build it first: python3 tools/make-face.py"

"$SDB" connect "$IP:26101" >/dev/null 2>&1 || true
STATE="$("$SDB" devices | awk -v ip="$IP:26101" '$1==ip{print $2}')"
[ "$STATE" = "device" ] || die "watch not ready (state: ${STATE:-none}) — approve the debugging prompt on the watch, then rerun"

# locate the package's face directory
FACEDIR="$("$SDB" shell "ls -d /opt/usr/apps/$APP/res/wgt/faces 2>/dev/null || ls -d /opt/usr/apps/*$APP*/res/wgt/faces 2>/dev/null" | tr -d '\r' | head -1)"
[ -n "$FACEDIR" ] || die "package face directory not found"
echo "face dir : $FACEDIR"

TARGET="$FACEDIR/facer.face"
ls_out="$("$SDB" shell "ls -la '$TARGET' 2>&1")"
echo "current  : $ls_out"

# one-time backup of the shipped starter face
if ! "$SDB" shell "test -f '${TARGET}.orig'" 2>/dev/null; then
  "$SDB" shell "cp '$TARGET' '${TARGET}.orig'" || die "could not back up the original face"
  echo "backup   : ${TARGET}.orig"
fi

"$SDB" push "$FACE" "/home/owner/wordclock.face" >/dev/null || die "push failed"
if ! "$SDB" shell "cp /home/owner/wordclock.face '$TARGET'" 2>&1; then
  die "could not write $TARGET (read-only package dir?)"
fi

LOCAL_MD5="$(md5sum "$FACE" | cut -d' ' -f1)"
REMOTE_MD5="$("$SDB" shell "md5sum '$TARGET'" | awk '{print $1}' | tr -d '\r')"
[ "$LOCAL_MD5" = "$REMOTE_MD5" ] || die "checksum mismatch: local $LOCAL_MD5 remote $REMOTE_MD5"
echo "verified : md5 $LOCAL_MD5"

# restart the app so it re-reads the face
"$SDB" shell "app_launcher -k $APP" >/dev/null 2>&1 || true
sleep 2
"$SDB" shell "app_launcher -s $APP" >/dev/null 2>&1 || true
echo "restarted: $APP"
echo
echo "Now put the watch on its face screen: if Facer is not the current face,"
echo "long-press the current face and pick Facer."
