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

# ---- 4b. the phone's weather first (26 Dec): a fresh Samsung entry decides,
# even when a fresh network reading is also cached. The Open-Meteo fallback is
# used only when the phone entry is old AND Wi-Fi is on AND no Bluetooth phone
# is connected.
printf '2.7 2 %s 0 0 0 0 0 0 0 0 0|Espelkamp\n' "$(date +%s)" > "$ART/cache.txt"
printf '6.0 61 %s 2600 1.2\n' "$(date +%s)" > "$ART/.wxnet"
DB="$ART/sky-cold.json" ART="$ART" WXCACHE="$ART/cache.txt" NET=1 sh tools/wxswap.sh >/dev/null
check "fresh phone entry beats network" ice "$(head -1 "$ART/.season")"
check "and it came from the Samsung app" "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'from the Samsung app' && echo yes || echo no)"

# stale phone entry + fallback allowed (wifi on, phone not linked) -> network
DB="$ART/sky-stale.json" ART="$ART" WXCACHE=/nonexistent NET=1 WXPHONE=0 WXWIFI=1 sh tools/wxswap.sh >/dev/null
check "stale phone: network fallback decides" rain "$(head -1 "$ART/.season")"
check "and it came from Open-Meteo" "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'from Open-Meteo' && echo yes || echo no)"

# stale phone entry, phone linked by Bluetooth -> fallback must not run
DB="$ART/sky-stale.json" ART="$ART" WXCACHE=/nonexistent NET=1 WXPHONE=1 WXWIFI=1 sh tools/wxswap.sh >/dev/null
check "no fallback while phone connected" rain "$(head -1 "$ART/.season")"
check "and it said no fresh reading" "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'no fresh reading' && echo yes || echo no)"

# stale phone entry, wifi off -> fallback must not run
DB="$ART/sky-stale.json" ART="$ART" WXCACHE=/nonexistent NET=1 WXPHONE=0 WXWIFI=0 sh tools/wxswap.sh >/dev/null
check "no fallback while wifi is off" rain "$(head -1 "$ART/.season")"
check "and it said no fresh reading again" "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'no fresh reading' && echo yes || echo no)"
rm -f "$ART/.wxnet"
printf '2.7 2 %s 0 0 0 0 0 0 0 0 0|Espelkamp\n' "$(date +%s)" > "$ART/cache.txt"
DB="$ART/sky-cold.json" ART="$ART" WXCACHE="$ART/cache.txt" NET=0 sh tools/wxswap.sh >/dev/null
check "no network: fresh phone entry decides" ice   "$(head -1 "$ART/.season")"
check "and the wx cache did not"          "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'from the Samsung app' && echo yes || echo no)"

# No internet (no default route) even with Wi-Fi up: the fallback must not
# run, and a fresh cached network reading is ignored too.
printf '6.0 61 %s 2600 1.2\n' "$(date +%s)" > "$ART/.wxnet"
DB="$ART/sky-stale.json" ART="$ART" WXCACHE=/nonexistent NET=1 WXPHONE=0 WXWIFI=1 WXROUTE=0 sh tools/wxswap.sh >/dev/null
check "no internet: fallback skipped" ice "$(head -1 "$ART/.season")"
check "and it said no fresh reading" "yes" "$(tail -1 "$ART/.wxswap.log" | grep -q 'no fresh reading' && echo yes || echo no)"

# A failed fetch waits one cache period before a new try: the failure stamp
# stops the attempt and writes no .wxnet.
rm -f "$ART/.wxnet"
date +%s > "$ART/.wxnetfail"
DB="$ART/sky-stale.json" ART="$ART" WXCACHE=/nonexistent NET=1 WXPHONE=0 WXWIFI=1 WXROUTE=1 sh tools/wxswap.sh >/dev/null
[ -f "$ART/.wxnet" ] && F=created || F=none
check "failed fetch waits before retry" none "$F"
check "and the dial is unchanged" ice "$(head -1 "$ART/.season")"
rm -f "$ART/.wxnetfail"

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

STATE_WANT="$(python3 - "$DBREAL" <<'PY'
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8', errors='replace'))
cur = next((c for c in (d.get('WEATHER_INFO') or []) if c.get('CITY_LOC') == 'cityId:current'), None) or {}
print(cur.get('CITY_STATE_ENG') or '')
PY
)"
if [ -n "$STATE_WANT" ]; then
  check "current state is cityId:current" "$STATE_WANT" "$(DB="$DBREAL" ART="$ART" NET=0 sh tools/wxswap.sh --state)"
fi

# ---- 7. a name alone is ambiguous: the state picks the right town -----------
# Open-Meteo's geocoder answers "Cameron" with Cameron, Texas first (North
# Carolina is further down), "London" with the UK first (Ontario second),
# "Paris" with France first (Texas second). geo_pick() reads the watch's state
# (CITY_STATE_ENG) and keeps the result whose admin1 matches it.
GEO_CAM='{"results":[{"id":1,"name":"Cameron","latitude":30.85325,"longitude":-96.97693,"admin1":"Texas","country_code":"US"},{"id":2,"name":"Cameron","latitude":35.32682,"longitude":-79.2553,"admin1":"North Carolina","country_code":"US"}]}'
check "geocoder picks Cameron, North Carolina" "35.32682 -79.2553" \
  "$(printf '%s' "$GEO_CAM" | sh tools/wxswap.sh --geopick "North Carolina")"
check "geocoder picks Cameron, Texas" "30.85325 -96.97693" \
  "$(printf '%s' "$GEO_CAM" | sh tools/wxswap.sh --geopick "Texas")"
check "geocoder falls back to the first" "30.85325 -96.97693" \
  "$(printf '%s' "$GEO_CAM" | sh tools/wxswap.sh --geopick "")"
check "geocoder falls back on unknown state" "30.85325 -96.97693" \
  "$(printf '%s' "$GEO_CAM" | sh tools/wxswap.sh --geopick "Ontario")"
GEO_LON='{"results":[{"name":"London","latitude":51.50853,"longitude":-0.12574,"admin1":"England","country_code":"GB"},{"name":"London","latitude":42.98339,"longitude":-81.23304,"admin1":"Ontario","country_code":"CA"}]}'
check "geocoder picks London, Ontario" "42.98339 -81.23304" \
  "$(printf '%s' "$GEO_LON" | sh tools/wxswap.sh --geopick "Ontario")"
check "geocoder picks London, England" "51.50853 -0.12574" \
  "$(printf '%s' "$GEO_LON" | sh tools/wxswap.sh --geopick "England")"
GEO_PAR='{"results":[{"name":"Paris","latitude":48.85341,"longitude":2.3488,"admin1":"\u00cele-de-France","country_code":"FR"},{"name":"Paris","latitude":33.66094,"longitude":-95.55551,"admin1":"Texas","country_code":"US"}]}'
check "geocoder picks Paris, Texas" "33.66094 -95.55551" \
  "$(printf '%s' "$GEO_PAR" | sh tools/wxswap.sh --geopick "Texas")"
# Open-Meteo spells it "Baden-Wurttemberg" without the umlaut while the watch
# stores "Baden-Württemberg": the state match folds accents.
GEO_WALD='{"results":[{"name":"Waldkirch","latitude":47.46859,"longitude":9.28665,"admin1":"Canton of St. Gallen","country_code":"CH"},{"name":"Waldkirch","latitude":48.09585,"longitude":7.96371,"admin1":"Baden-Wurttemberg","country_code":"DE"}]}'
check "geocoder picks Waldkirch, St. Gallen" "47.46859 9.28665" \
  "$(printf '%s' "$GEO_WALD" | sh tools/wxswap.sh --geopick "St. Gallen")"
check "geocoder picks Waldkirch, Baden-Württemberg" "48.09585 7.96371" \
  "$(printf '%s' "$GEO_WALD" | sh tools/wxswap.sh --geopick "Baden-Württemberg")"
# San José: California is first, Costa Rica second; the watch's state is the
# province "San José" and Open-Meteo's admin1 is "Provincia de San José".
GEO_SJ='{"results":[{"name":"San Jose","latitude":37.33939,"longitude":-121.89496,"admin1":"California","country_code":"US"},{"name":"San José","latitude":9.93388,"longitude":-84.08489,"admin1":"Provincia de San José","country_code":"CR"}]}'
check "geocoder picks San José, Costa Rica" "9.93388 -84.08489" \
  "$(printf '%s' "$GEO_SJ" | sh tools/wxswap.sh --geopick "San José")"
GEO_TIC='{"results":[{"name":"Ascona","latitude":46.15451,"longitude":8.77327,"admin1":"Ticino","country_code":"CH"}]}'
check "geocoder normalises 'Canton of Ticino'" "46.15451 8.77327" \
  "$(printf '%s' "$GEO_TIC" | sh tools/wxswap.sh --geopick "Canton of Ticino")"

# ---- 8. wxswapd.sh hands over to wxd (file-change wait) ---------------------
# The old 60 s stat loop was removed. wxswapd.sh is now only a launcher for
# bin/wxd: it passes the weather DB path and exits if the binary is missing.
# The file-change wake itself is tested in tools/wxd-test.sh.
L="$ART/loop"
mkdir -p "$L/bin"
printf '#!/bin/sh\necho "wxd $1" > "%s/ran"\n' "$L" > "$L/bin/wxd"
chmod 755 "$L/bin/wxd"
ART="$L" DB="$L/weather.json" sh tools/wxswapd.sh >/dev/null 2>&1
check "wxswapd hands over to wxd with the DB" "wxd $L/weather.json" "$(cat "$L/ran" 2>/dev/null)"
rm -f "$L/bin/wxd"
RC=0
ART="$L" DB="$L/weather.json" sh tools/wxswapd.sh >/dev/null 2>&1 || RC=$?
check "wxswapd fails without wxd" yes "$([ "$RC" -ne 0 ] && echo yes || echo no)"
check "wxswapd logs the missing binary" yes "$(grep -q 'wxd missing' "$L/.wxswapd.log" 2>/dev/null && echo yes || echo no)"
rm -rf "$L"

printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
