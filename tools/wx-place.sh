#!/bin/sh
# Tell the wx app where "here" is.
#
#   tools/wx-place.sh                      # ask ip-api from this PC
#   tools/wx-place.sh 52.5200 13.4050 Berlin
#
# The app also does this itself on first run, but doing it here means the watch
# shows a real reading the first time it is opened instead of one round trip
# later. Nothing is stored in the repository: the answer is written straight to
# the app's own data directory on the watch.
set -u
cd "$(dirname "$0")/.."

LAT="${1:-}"
LON="${2:-}"
CITY="${3:-}"

if [ -z "$LAT" ]; then
  R="$(timeout 15 curl -s 'http://ip-api.com/json/?fields=status,lat,lon,city' || true)"
  [ -n "$R" ] || { echo "ip-api unreachable; pass lat lon City instead" >&2; exit 1; }
  LAT="$(printf '%s' "$R" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["lat"] if d.get("status")=="success" else "")' 2>/dev/null)"
  LON="$(printf '%s' "$R" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["lon"] if d.get("status")=="success" else "")' 2>/dev/null)"
  CITY="$(printf '%s' "$R" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("city",""))' 2>/dev/null)"
  [ -n "$LAT" ] && [ -n "$LON" ] || { echo "ip-api gave no fix" >&2; exit 1; }
fi
[ -n "$CITY" ] || CITY="here"

DEV="$(timeout 20 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-relay.sh first" >&2; exit 1; }

DIR="$(timeout 30 sdb -s "$DEV" shell "[ -d /opt/usr/apps/org.matrix.wx/data ] && echo /opt/usr/apps/org.matrix.wx/data" 2>/dev/null | tr -d '\r')"
[ -n "$DIR" ] || { echo "org.matrix.wx is not installed (no data dir yet)" >&2; exit 1; }

OWNER="$(timeout 20 sdb -s "$DEV" shell "stat -c '%u:%g' $DIR" 2>/dev/null | tr -d '\r')"
[ -n "$OWNER" ] || OWNER=5001:5001

timeout 30 sdb -s "$DEV" shell "printf '%s %s %s\n' '$LAT' '$LON' '$CITY' > $DIR/place.txt && chown $OWNER $DIR/place.txt && chsmack -a User::App \$DIR/place.txt 2>/dev/null; cat $DIR/place.txt" 2>&1 | tr -d '\r'

echo "place set: $LAT $LON $CITY"
