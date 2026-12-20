#!/bin/sh
# Prove the dial's weather switching end to end, without a watch.
#
#   tools/wxswap-test.sh
#
# Runs the REAL on-watch script (tools/wxswap.sh) against a replica of the
# watch's art directory: 600 live frames, the strips, ice.png and the stamps.
# Every file it copies is a file the watch would copy, so this covers the
# decision AND the swap, not just the rule table (tools/season-rules-test.sh
# covers the rules on their own).
#
# The two readings are staged copies of the watch's own Weather app database
# with the current city edited:
#
#   +2 C "Cloudy"  -> clouds drifting, no ice            (the 6 Dec question:
#                                                         above zero and not
#                                                         sunny is cloud)
#   -1 C "Cloudy"  -> the ice strip: the whole pane iced over, nothing falling
#
# and a third run repeats the last one to prove it is idempotent.
#
# THE ICE IS THE POINT OF THIS TEST. It is not an overlay any more: it is a
# strip of one picture, hardlinked over the live petals_*.png names, because
# only the 600-frame strip is ever re-read by the face engine. Two things here
# exist for that bug specifically:
#
#   * the -1 C case checks every live frame is ice (a swap that only fixed the
#     frames it copied would leave the rest on the previous weather), and
#   * the +2 C case that follows checks they are clouds again AND that they are
#     no longer the same inode as ice.png -- a `cp -f` over a hardlink rewrites
#     the shared inode, which would leave 600 copies of one picture.
set -eu
cd "$(dirname "$0")/.."

FACE=wordclock/theme/out/com.matrixzockt.wordclock
ART=tmp/watchart-test
DBREAL="${WATCH_WEATHER_JSON:-tmp/watch-weather.json}"

[ -f "$DBREAL" ] || { echo "no weather database at $DBREAL (run tools/season.sh --status once)" >&2; exit 1; }
[ -d "$FACE" ] || { echo "no built face at $FACE" >&2; exit 1; }
[ -f "$FACE/ice.png" ] || { echo "no $FACE/ice.png (run: cd wordclock/theme && python3 gen.py)" >&2; exit 1; }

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

# ---- the replica: the live state the watch was in before the test (ice) ------
rm -rf "$ART"
cp -r "$FACE" "$ART"
i=0
while [ "$i" -lt 600 ]; do
  n=$(printf '%03d' "$i")
  rm -f "$ART/petals_$n.png"
  ln "$ART/ice.png" "$ART/petals_$n.png"
  i=$((i + 1))
done
i=0
while [ "$i" -lt 300 ]; do
  n=$(printf '%03d' "$i"); cp "$ART/fog_off.png" "$ART/fog_$n.png"; i=$((i + 1))
done
printf 'ice\n' > "$ART/.season"; echo 0 > "$ART/.fog"
echo mixed > "$ART/.fogdesign"
: > "$ART/.wxswap.log"

# ---- the two staged skies, from the real database ---------------------------
# The stage the database is in changes with the real weather, so the temperature
# AND the sky text are REPLACED BY PATTERN, not by matching a literal (a dial
# reading +5 made the "cold" copy a copy of the warm one, and the test then
# proved nothing). The text matters as much as the number: on a rainy day the
# live entry says "Rain", and a cold copy of it is rain at -1 C, not the
# cloudy-at-minus-one case this test is about.
python3 - "$DBREAL" "$ART" <<'PY'
import re, sys, time
db, art = sys.argv[1], sys.argv[2]
raw = open(db, encoding='utf-8', errors='replace').read()
m = re.search(r'"CITY_TODAY_TEMP": *(-?[0-9.]+)', raw)
if not m:
    raise SystemExit('no CITY_TODAY_TEMP in ' + db)
t = re.search(r'"CITY_TODAY_WEATHER_TEXT": *"[^"]*"', raw)
d = re.search(r'"CITY_TODAY_DATE": *"[0-9]+"', raw)
def stage(temp, age=0):
    out = raw[:m.start(1)] + temp + raw[m.end(1):]
    if t:
        out = out[:t.start()] + '"CITY_TODAY_WEATHER_TEXT": "Cloudy"' + out[t.end():]
    if d:
        # The decision now checks the entry's own stamp: a staged sky has to be
        # as fresh as a real one, or it is (correctly) ignored.
        stamp = '"CITY_TODAY_DATE": "%d"' % ((int(time.time()) - age) * 1000)
        out = out[:d.start()] + stamp + out[d.end():]
    return out
open(art + '/sky-warm.json', 'w', encoding='utf-8').write(stage('2'))
open(art + '/sky-cold.json', 'w', encoding='utf-8').write(stage('-1'))
# The bug this test exists for: Samsung's app cannot refresh on this firmware,
# so its entry sat on "Rain" for three days and the dial followed it.
open(art + '/sky-stale.json', 'w', encoding='utf-8').write(stage('4', age=3 * 86400))

# Some builds quote the temperature: "1.0". The reader must drop the quotes, or
# awk compares the text "1.0" against 1 and calls a warm reading freezing.
def stage_quoted(temp, age=0):
    out = stage(temp, age)
    q = re.search(r'"CITY_TODAY_TEMP": *(-?[0-9.]+)', out)
    return out[:q.start(1)] + '"' + q.group(1) + '"' + out[q.end(1):]
open(art + '/sky-quoted-one.json', 'w', encoding='utf-8').write(stage_quoted('1.0'))
open(art + '/sky-quoted-half.json', 'w', encoding='utf-8').write(stage_quoted('0.5'))
PY

# ---- 1. the dial is iced, the sky turns to +2 C cloud ------------------------
DB="$ART/sky-warm.json" ART="$ART" NET=0 sh tools/wxswap.sh >/dev/null
check "strip stamp: +2 C Cloudy"      clouds "$(head -1 "$ART/.season")"
check "fog stamp: +2 C Cloudy"        0      "$(head -1 "$ART/.fog")"
check "first frame is the cloud strip" "$(md5 "$ART/clouds_000.png")" "$(md5 "$ART/petals_000.png")"
check "frame 037 is the cloud strip"  "$(md5 "$ART/clouds_037.png")"  "$(md5 "$ART/petals_037.png")"
check "last frame is the cloud strip" "$(md5 "$ART/clouds_599.png")"  "$(md5 "$ART/petals_599.png")"
# and the ice is gone from every frame, not just the ones that were compared
ICE_LEFT=0
for f in "$ART"/petals_*.png; do
  [ "$(md5 "$f")" = "$(md5 "$ART/ice.png")" ] && ICE_LEFT=$((ICE_LEFT + 1))
done
check "frames still holding the ice"  0 "$ICE_LEFT"

# ---- 2. the sky falls below zero: the whole pane ices over ------------------
DB="$ART/sky-cold.json" ART="$ART" NET=0 sh tools/wxswap.sh >/dev/null
check "strip stamp: -1 C Cloudy"      ice   "$(head -1 "$ART/.season")"
check "first frame is the ice"        "$(md5 "$ART/ice.png")" "$(md5 "$ART/petals_000.png")"
check "frame 037 is the ice"          "$(md5 "$ART/ice.png")" "$(md5 "$ART/petals_037.png")"
check "last frame is the ice"         "$(md5 "$ART/ice.png")" "$(md5 "$ART/petals_599.png")"
# one picture, 600 names: the link count must be high, and the frames must not
# have become 600 separate 200 KB copies
check "ice frames share one inode"    1 "$(ls -i "$ART/petals_000.png" "$ART/petals_599.png" | awk '{print $1}' | sort -u | wc -l)"

# ---- 3. no change means no work, and it says so -----------------------------
DB="$ART/sky-cold.json" ART="$ART" NET=0 sh tools/wxswap.sh >/dev/null
check "second run of the same sky" 'sky -1 C "Cloudy" -> ice, already showing it (from the Samsung app)' \
  "$(tail -1 "$ART/.wxswap.log" | cut -d' ' -f3-)"

# ---- 4. a three-day-old Samsung entry must not decide the dial -------------- 
# This is the 11 Dec bug: the app's entry still said "Rain" from 8 Dec while
# the sky was partly cloudy, and nothing read the date. The watch's own Weather
# app cache is the live source and must win.
printf '2.7 2 %s 0 0 0 0 0 0 0 0 0|Espelkamp\n' "$(date +%s)" > "$ART/cache.txt"
DB="$ART/sky-stale.json" ART="$ART" WXCACHE="$ART/cache.txt" NET=0 sh tools/wxswap.sh >/dev/null
check "stale Samsung entry is ignored"  clouds "$(head -1 "$ART/.season")"
check "the live wx cache decided it"    "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'from the wx app' && echo yes || echo no)"

# and with no live source at all, the dial is left alone rather than guessed
printf '4.0 61 0 0 0 0 0 0 0 0 0|Espelkamp\n' > "$ART/cache.txt"
DB="$ART/sky-stale.json" ART="$ART" WXCACHE="$ART/cache.txt" NET=0 sh tools/wxswap.sh >/dev/null
check "no fresh reading leaves the dial" clouds "$(head -1 "$ART/.season")"
source="$(tail -1 "$ART/.wxswap.log" | grep -q 'no fresh reading' && echo yes || echo no)"
check "and says so"                     "yes" "$source"

# ---- 4b. the phone's location (fresh Samsung entry) beats the wx cache -------
# The Samsung entry is fed over Bluetooth from the phone, so when it is fresh
# it is the phone's own location and sky. A fresh wx cache must not win.
printf '2.7 2 %s 0 0 0 0 0 0 0 0 0|Espelkamp\n' "$(date +%s)" > "$ART/cache.txt"
DB="$ART/sky-cold.json" ART="$ART" WXCACHE="$ART/cache.txt" NET=0 sh tools/wxswap.sh >/dev/null
check "fresh phone entry decides the sky" ice   "$(head -1 "$ART/.season")"
check "and the wx cache did not"          "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'from the Samsung app' && echo yes || echo no)"

# ---- 5. the one-degree line, written bare and quoted -------------------------
# The frost starts BELOW 1 C, so +1.0 is not frost and +0.5 is. Both spellings
# of the number must decide the same way.
# No wx cache here: a fresh cache would answer when the Samsung entry is stale.
DB="$ART/sky-quoted-one.json" ART="$ART" WXCACHE=/nonexistent NET=0 sh tools/wxswap.sh >/dev/null
check "quoted +1.0 C is not frost"      clouds "$(head -1 "$ART/.season")"
DB="$ART/sky-quoted-half.json" ART="$ART" WXCACHE=/nonexistent NET=0 sh tools/wxswap.sh >/dev/null
check "quoted +0.5 C is frost"          ice    "$(head -1 "$ART/.season")"

# ---- 6. the current city, not the next one ----------------------------------
# place_latlon() used to look for CITY_NAME AFTER CITY_LOC. In Samsung's file
# each entry has the name BEFORE CITY_LOC, so that read the NEXT entry's name --
# the first saved town (Laax) instead of the current one (Ascona). The dial then
# showed the weather of a town in another country. --city prints the town the
# fallback geocodes, without touching the dial.
CITY_WANT="$(python3 - "$DBREAL" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8', errors='replace'))
cur = next((c for c in (d.get('WEATHER_INFO') or []) if c.get('CITY_LOC') == 'cityId:current'), None) or {}
print(cur.get('CITY_NAME_ENG') or cur.get('CITY_NAME') or '')
PY
)"
[ -n "$CITY_WANT" ] || CITY_WANT="$(head -1 "$ART/.season")"   # DB without a current city: skip
check "fallback city is cityId:current" "$CITY_WANT" "$(DB="$DBREAL" ART="$ART" NET=0 sh tools/wxswap.sh --city)"

printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
