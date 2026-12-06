#!/bin/sh
# Prove the dial's weather switching end to end, without a watch.
#
#   tools/wxswap-test.sh
#
# Runs the REAL on-watch script (tools/wxswap.sh) against a replica of the
# watch's art directory: 600 strip frames, 300 fog frames, the frost overlay and
# the three stamps. Every file it copies is a file the watch would copy, so this
# covers the decision AND the swap, not just the rule table
# (tools/season-rules-test.sh covers the rules on their own).
#
# The two readings are staged copies of the watch's own Weather app database
# with the current city edited:
#
#   +2 C "Cloudy"  -> clouds drifting, frost off        (the 6 Dec question:
#                                                         above zero and not
#                                                         sunny is cloud)
#   -1 C "Cloudy"  -> the empty clear strip, frost on
#
# and a third run repeats the last one to prove it is idempotent.
set -eu
cd "$(dirname "$0")/.."

FACE=wordclock/theme/out/com.matrixzockt.wordclock
ART=tmp/watchart-test
DBREAL="${WATCH_WEATHER_JSON:-tmp/watch-weather.json}"

[ -f "$DBREAL" ] || { echo "no weather database at $DBREAL (run tools/season.sh --status once)" >&2; exit 1; }
[ -d "$FACE" ] || { echo "no built face at $FACE" >&2; exit 1; }

pass=0
fail=0
check() {   # <description> <expected> <actual>
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1)); printf 'PASS  %-46s %s\n' "$1" "$2"
  else
    fail=$((fail + 1)); printf 'FAIL  %-46s got %s, wanted %s\n' "$1" "$3" "$2"
  fi
}
md5() { md5sum "$1" 2>/dev/null | cut -d' ' -f1; }

# ---- the replica: the live state the watch was in before the test (frost) ----
rm -rf "$ART"
cp -r "$FACE" "$ART"
i=0
while [ "$i" -lt 600 ]; do
  n=$(printf '%03d' "$i"); cp "$ART/clear_$n.png" "$ART/petals_$n.png"; i=$((i + 1))
done
i=0
while [ "$i" -lt 300 ]; do
  n=$(printf '%03d' "$i"); cp "$ART/fog_off.png" "$ART/fog_$n.png"; i=$((i + 1))
done
cp "$ART/frost_on.png" "$ART/frost.png"
printf 'clear\n' > "$ART/.season"; echo 1 > "$ART/.frost"; echo 0 > "$ART/.fog"
echo mixed > "$ART/.fogdesign"
: > "$ART/.wxswap.log"

# ---- the two staged skies, from the real database ---------------------------
python3 - "$DBREAL" "$ART" <<'PY'
import sys
db, art = sys.argv[1], sys.argv[2]
raw = open(db, encoding='utf-8', errors='replace').read()
warm = raw.replace('"CITY_TODAY_TEMP": -1,', '"CITY_TODAY_TEMP": 2,', 1)
open(art + '/sky-warm.json', 'w', encoding='utf-8').write(warm)
open(art + '/sky-cold.json', 'w', encoding='utf-8').write(raw)
PY

# ---- 1. the dial is young-iced, the sky turns to +2 C cloud -------------------
DB="$ART/sky-warm.json" ART="$ART" sh tools/wxswap.sh >/dev/null
check "strip stamp: +2 C Cloudy"      clouds "$(head -1 "$ART/.season")"
check "frost stamp: +2 C Cloudy"      0      "$(head -1 "$ART/.frost")"
check "fog stamp: +2 C Cloudy"        0      "$(head -1 "$ART/.fog")"
check "first frame is the cloud strip" "$(md5 "$ART/clouds_000.png")" "$(md5 "$ART/petals_000.png")"
check "frame 037 is the cloud strip"  "$(md5 "$ART/clouds_037.png")"  "$(md5 "$ART/petals_037.png")"
check "last frame is the cloud strip" "$(md5 "$ART/clouds_599.png")"  "$(md5 "$ART/petals_599.png")"
check "frost overlay cleared"         "$(md5 "$ART/frost_off.png")"   "$(md5 "$ART/frost.png")"

# ---- 2. the sky falls back below zero: ice returns, nothing falls ------------
DB="$ART/sky-cold.json" ART="$ART" sh tools/wxswap.sh >/dev/null
check "strip stamp: -1 C Cloudy"      clear "$(head -1 "$ART/.season")"
check "frost stamp: -1 C Cloudy"      1     "$(head -1 "$ART/.frost")"
check "first frame is the clear strip" "$(md5 "$ART/clear_000.png")" "$(md5 "$ART/petals_000.png")"
check "last frame is the clear strip"  "$(md5 "$ART/clear_599.png")"  "$(md5 "$ART/petals_599.png")"
check "frost overlay back on"          "$(md5 "$ART/frost_on.png")"   "$(md5 "$ART/frost.png")"

# ---- 3. no change means no work, and it says so -----------------------------
DB="$ART/sky-cold.json" ART="$ART" sh tools/wxswap.sh >/dev/null
check "second run of the same sky" "sky -1 C \"Cloudy\" -> clear, already showing it" \
  "$(tail -1 "$ART/.wxswap.log" | cut -d' ' -f3-)"

printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
