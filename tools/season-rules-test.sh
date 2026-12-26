#!/bin/sh
# Which strip does a given sky choose?  tools/season-rules-test.sh
#
# Runs the rules out of tools/season.sh (`want()`) against a table of readings
# and checks the strip, frost and fog it returns. No watch, no network, no CPU
# weather: the reading is injected, so this is the place a rule change has to
# argue its case.
#
# The cases below are not invented. Each one is a morning that already fooled
# the dial once:
#   * -1 C, 96 % RH, a 0.5 C dew spread and a clear sky misted the whole dial
#     over on 6 Dec -- a saturated sky below zero is a freezing morning, not
#     fog. Saturation only means mist above freezing.
#   * code 61 at 6.1 C over 0.0 mm and 26.7 km of visibility poured rain on
#     3 Dec. A rain code with nothing measured is an overcast, and at -2 C it
#     is a frosted pane rather than clouds.
#   * the 3 Dec fog morning itself: 98 % RH, 0.3 C spread, 21 km of grid
#     visibility -- still mist, above freezing.
#
# A reading is `<temp> <wmo code> <epoch> <vis m> <precip mm> [fog [mist]]`,
# exactly what season.sh writes into tmp/season-weather.txt. The watch's own
# Weather app is the first source and is tried first, so its cases pass
# `<temp> <category> <epoch> <text>` -- the line watch_reading() prints.
set -u
cd "$(dirname "$0")/.."

FN=tmp/season-want-fn.sh
mkdir -p tmp
awk '/^want\(\) \{/,/^}$/' tools/season.sh > "$FN"
[ -s "$FN" ] || { echo "could not extract want() from tools/season.sh" >&2; exit 1; }

WIND_MS=7.0
WIND_STRONG_MS=10.8
WIND_GALE_MS=17.2
ICE=ice                  # the frozen pane is a strip now (gen.py ICE); want()
                         # names it, and season.sh sets this before calling it
w() { :; }              # no line from the watch's own app cache
wind_reading() { :; }   # calm: wind is its own rule, tested by its own band
# The watch's Weather app is the first source: it is stubbed so the table can
# drive it, and left empty for the Open-Meteo cases below.
WATCH=""
watch_reading() { [ -n "$WATCH" ] && printf '%s\n' "$WATCH"; return 0; }
. "$FN"

now="$(date +%s)"
pass=0
fail=0
try() {
  desc="$1"
  LINE="$2"
  exp="$3"
  WATCH=""
  pc_reading() { printf '%s\n' "$LINE"; }
  got="$(want 2>/dev/null)"
  if [ "$got" = "$exp" ]; then
    pass=$((pass + 1))
    printf 'PASS  %-46s %s\n' "$desc" "$got"
  else
    fail=$((fail + 1))
    printf 'FAIL  %-46s got "%s", wanted "%s"\n' "$desc" "$got" "$exp"
  fi
}

# strip frost fog (frost is the `ice` strip now, so its flag is always 0)
try "-1C overcast, dry, clear"        "-1.0 3 $now 30000 0.0 0 0"  "ice 0 0"
try "-1C saturated air, cloudless"    "-1.0 0 $now 30000 0.0 0 1"  "ice 0 0"
try "-1C and fog (code 45)"           "-1.0 45 $now 300 0.0 1 1"   "clear 0 1"
try "-1C and 600 m of visibility"     "-1.0 3 $now 600 0.0 0 1"    "clear 0 1"
try "+7C saturated, 21 km vis"        "7.0 3 $now 21000 0.0 0 1"   "clear 0 1"
try "+0.5C overcast, dry (frost)"      "0.5 3 $now 30000 0.0 0 0"  "ice 0 0"
try "+0.5C clear, dry (frost)"        "0.5 0 $now 30000 0.0 0 0"  "ice 0 0"
try "+1.0C overcast (not frost)"      "1.0 3 $now 30000 0.0 0 0"  "clouds 0 0"
try "+2C clear"                       "2.0 0 $now 30000 0.0 0 0"   "blossom 0 0"
try "+2C, rain code but 0.0 mm"       "2.0 61 $now 26000 0.0 0 0"  "clouds 0 0"
try "+6C rain code, 0.0 mm, 15 km"    "6.0 61 $now 15600 0.0 0 0"  "rain 0 0"
try "-2C, rain code but 0.0 mm"       "-2.0 61 $now 26000 0.0 0 0" "ice 0 0"
try "+5C real rain, 0.2 mm"           "5.0 61 $now 4000 0.2 0 0"   "rain 0 0"
try "+5C drizzle code, 3 km murk"     "5.0 51 $now 3000 0.0 0 0"   "rain 0 0"
try "+1C snow code 73"                "1.0 73 $now 5000 0.4 0 0"   "snow 0 0"
try "5-field line from the watch app" "-1.0 3 $now 30000 0.0"      "ice 0 0"
# A reading that is days old is not a reading: the calendar decides, and
# December is the only month in this suite's window that answers clouds.
case "$(date +%-m)" in 12|1|2) cal=clouds ;; *) cal=blossom ;; esac
try "days-old reading falls to calendar" "2.0 61 0 30000 0.0 0 0" "$cal 0 0"

# ---- the watch's own Weather app, which outranks the model ----
# `<temp> <category> <epoch> <text>`, as watch_reading() prints it.
watch() {
  desc="$1"
  WATCH="$2 $now $3"
  LINE="0 0 0 0 0 0 0"
  exp="$4"
  pc_reading() { printf '%s\n' "$LINE"; }
  got="$(want 2>/dev/null)"
  if [ "$got" = "$exp" ]; then
    pass=$((pass + 1))
    printf 'PASS  %-46s %s\n' "$desc" "$got"
  else
    fail=$((fail + 1))
    printf 'FAIL  %-46s got "%s", wanted "%s"\n' "$desc" "$got" "$exp"
  fi
}
# The 6 Dec case: the watch said -1 C and "Cloudy" while the model said fog.
watch "watch app: -1C Cloudy (6 Dec)"      "-1 clouds" Cloudy   "ice 0 0"
watch "watch app: -1C Sunny (still ice)"   "-1 clear"  Sunny    "ice 0 0"
watch "watch app: -1C Fog (freezing fog)"  "-1 fog"    Fog      "clear 0 1"
watch "watch app: -2C Snow"                "-2 snow"   Snow     "snow 0 0"
watch "watch app: +5C Rain"                "5 rain"    Rain     "rain 0 0"
watch "watch app: +0.5C Cloudy (frost)"    "0.5 clouds" Cloudy  "ice 0 0"
watch "watch app: +1C Cloudy (not frost)"  "1 clouds"  Cloudy   "clouds 0 0"
watch "watch app: +2C Cloudy"              "2 clouds"  Cloudy   "clouds 0 0"
watch "watch app: +2C Sunny"               "2 clear"   Sunny    "blossom 0 0"

printf '%s of %s passed, %s failed\n' "$pass" "$((pass + fail))" "$fail"
[ "$fail" = 0 ] || exit 1
