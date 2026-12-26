#!/bin/sh
# Decide the word clock's weather ON THE WATCH.
#
# This is tools/season.sh with the PC taken out of it. It runs every five
# minutes from wxswapd.sh, which the unit tools/wxswap-install.sh installs starts
# at boot (hosted under an allowed unit name -- this firmware refuses any other,
# see docs/WATCHFACE.md), so the dial follows the weather whether or not this
# computer is on, awake, on the same Wi-Fi, or able to get an sdb session --
# which it often is not:
#
#   * the watch suspends when its screen goes dark, and then sdb answers
#     nothing (measured 6 Dec: ping alive, port open, handshake silent for 11
#     hours while the dial sat on the previous day's fog);
#   * after a reboot it wants its Allow tap before it will talk at all.
#
# Neither matters here. The sky is read on the watch and the frames are swapped
# on local disk.
#
# WHERE THE READING COMES FROM
#
# A reading with no freshness check is not a reading: the old code followed an
# entry that sat on "Rain" from 8 Dec for three days while the sky was partly
# cloudy. Every source below has a stamp check. Order (26 Dec -- the phone's
# own weather first, for battery and because it is the sky the phone shows):
#
#   1. SAMSUNG'S WEATHER APP, while its own update stamp is under 3 h old.
#      Its temperature and text ("Rain", "Cloudy" ...) are enough for the
#      dial: rain/snow/fog/cloud/clear, and frost below 1 C. This entry carries
#      the phone's current city (cityId:current) and is fed from the phone, so
#      nothing has to be fetched over the watch's Wi-Fi radio.
#   2. THE SKY ITSELF, fetched from Open-Meteo -- a FALLBACK ONLY, and only when
#      Wi-Fi is on AND no phone is connected over Bluetooth. It runs at the
#      phone's town (cityId:current) or the network location through ip-api
#      when the watch has travelled. curl is on this firmware and the app ships
#      the CA bundle the 2018 device store lacks. The shell has no route of its
#      own (see WXPROXY), so this goes through Tizen's loopback proxy. Cached
#      30 min.
#   3. THE WATCH'S OWN WEATHER APP (org.matrix.wx), fresh within 6 h, the same
#      limit the app itself uses.
#
# The rules, from the app's own words (and the same WMO codes for 1-2):
#
#   Snow / Sleet / Hail      -> snow strip, nothing over
#   Rain / Shower / Thunder  -> rain strip, nothing over
#   Fog / Mist / Haze        -> nothing falls, fog haze on the glass
#   nothing falling, < 1 C   -> the ice strip (the whole pane iced over), nothing
#                               falling, whatever the sky is. Below one degree
#                               is the frost rule, by day or by night: the pane
#                               freezes from the temperature, not from the hour.
#   Cloudy / Overcast        -> clouds drifting past
#   Sunny / Clear            -> blossom petals
#
# A rain CODE with nothing measured is an overcast, not rain: on 3 Dec the model
# reported 61 at 6.1 C over 0.0 mm and 26.7 km of visibility, and the dial
# poured. The direct fetch carries precipitation and visibility, so that case
# falls through to cloud.
#
# THE ICE IS A STRIP OF ONE PICTURE. It used to be an overlay of its own, first
# a still and then four frames, and neither was ever re-read: the dial kept last
# night's ice over the afternoon's cloud until the face was changed by hand. The
# 600-frame strip is re-read every frame, so freezing is a strip state here:
# `ice.png` is hardlinked over the live petals_*.png names.
#
# A reading the rules cannot place leaves the dial exactly as it is: this runs
# unattended every 5 minutes, and guessing is worse than waiting one tick.
#
#   sh wxswap.sh            # decide and apply
#   sh wxswap.sh --dry-run  # say what it would do, touch nothing
#
# Installed at /opt/usr/media/wc/wxswap.sh by tools/wxswap-install.sh.
set -u

ART="${ART:-/opt/usr/media/wc}"
DB="${DB:-/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt}"
# Test seam: while $ART/.weather-test exists it is read INSTEAD of the Weather
# app's database, so a state change can be proved end to end (decide -> swap ->
# dial) without waiting for the real sky or editing Samsung's data. Delete the
# file and the next tick is back on the real forecast.
[ -f "$ART/.weather-test" ] && DB="$ART/.weather-test"

# The watch's own Weather app. It can live under apps/ or globalapps/, so find
# the directory once and derive both files from it.
WXDIR="${WXDIR:-}"
if [ -z "$WXDIR" ]; then
  for d in /opt/usr/apps/org.matrix.wx /opt/usr/globalapps/org.matrix.wx; do
    [ -d "$d" ] && { WXDIR="$d"; break; }
  done
fi
WXCACHE="${WXCACHE:-${WXDIR:-/nonexistent}/data/cache.txt}"
# The app ships the CA bundle the 2018 device store lacks; when the app is not
# installed, the copy pushed beside the art is used instead.
WXCA="${WXCA:-${WXDIR:-/nonexistent}/res/ca-bundle.pem}"
[ -f "$WXCA" ] || WXCA="$ART/ca-bundle.pem"

# NET=0 keeps a test off the network.
NET="${NET:-1}"

# A raw connect from the shell (uid 5001, "User::Shell") never leaves the
# watch: the kernel answers every non-loopback connect with ICMP
# port-unreachable, so curl reports "Connection refused" for the router, the
# PC and Open-Meteo alike. Tizen's own HTTP proxy listens on loopback and does
# have a route, so the fetch goes through it. WXPROXY=off forces a direct
# attempt, for a shell that has a route of its own.
WXPROXY="${WXPROXY:-http://127.0.0.1:8080}"
[ "$WXPROXY" = off ] && WXPROXY=

# curl for the network readings: through the loopback proxy when there is one,
# direct when there is not.
fetch() {
  if [ -n "$WXPROXY" ] &&
     curl -s --max-time 12 --cacert "$WXCA" -x "$WXPROXY" "$@" 2>/dev/null; then
    return 0
  fi
  curl -s --max-time 12 --cacert "$WXCA" "$@" 2>/dev/null
}

LOG="$ART/.wxswap.log"
STAMP="$ART/.season"
GSTAMP="$ART/.fog"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

# How old a reading may be before it is not a reading.
SKY_MAX_AGE=10800     # Samsung's own update stamp: 3 h, as season.sh
WX_MAX_AGE=21600      # the wx app's cache: 6 h, as the app itself
NET_MAX_AGE=1800      # the direct fetch: 30 min (battery: was 15 min; weather
                      # does not change faster than that, and each fetch wakes
                      # the Wi-Fi radio through the proxy)

say() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# "<temp> <text>" for the city the app is showing, ONLY while its own update
# stamp is recent. cityId:current is the auto-detected entry; saved cities
# (Laax, Waldkirch ...) never win.
read_sky() {
  awk -v now="$(date +%s)" -v max="$SKY_MAX_AGE" '
    /"CITY_LOC"/ { if (found) exit; if ($0 ~ /cityId:current/) found = 1; next }
    found && /"CITY_TODAY_TEMP"/ {
      # the value may be bare (8) or quoted ("0.4"); the quotes must go, or
      # awk compares text to text and "1.0" sorts below 1
      t = $0; sub(/.*: */, "", t); gsub(/"/, "", t); sub(/,.*/, "", t); sub(/[ \t]*$/, "", t); temp = t
    }
    found && /"CITY_TODAY_WEATHER_TEXT"/ {
      s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); sub(/[ \t]*$/, "", s); text = s
    }
    found && /"CITY_TODAY_DATE"/ {
      d = $0; sub(/.*: *"/, "", d); sub(/".*/, "", d); sub(/[ \t]*$/, "", d); date = d
    }
    END {
      if (temp == "" || date == "") exit
      # the app stores milliseconds
      if (date + 0 > 100000000000) date = int(date / 1000)
      if (now - date > max) exit
      print temp, text
    }
  ' "$DB" 2>/dev/null
}

# "<temp> <code> <epoch>" from the watch's own Weather app, while fresh.
read_wx() {
  [ -f "$WXCACHE" ] || return 1
  head -1 "$WXCACHE" 2>/dev/null | awk -v now="$(date +%s)" -v max="$WX_MAX_AGE" '
    { when = $3 + 0; if (when == 0 || now - when > max) exit; print $1, $2, when }
  '
}

# The app's wording -> one of snow|rain|fog|clouds|clear, or nothing.
cat_of() {
  case "$1" in
    *[Ss]now*|*[Ss]leet*|*[Hh]ail*)                          echo snow ;;
    *[Rr]ain*|*[Ss]hower*|*[Dd]rizzle*|*[Tt]hunder*|*[Ss]torm*) echo rain ;;
    *[Ff]og*|*[Mm]ist*|*[Hh]aze*)                             echo fog ;;
    *[Cc]loud*|*[Oo]vercast*|*[Ff]air*)                        echo clouds ;;
    *[Ss]un*|*[Cc]lear*)                                       echo clear ;;
    *)                                                          echo "" ;;
  esac
}

# The same categories from a WMO code.
cat_of_code() {
  case "$1" in
    0|1) echo clear ;;
    2|3) echo clouds ;;
    45|48) echo fog ;;
    51|52|53|54|55|56|57|61|62|63|64|65|66|67|80|81|82|95|96|99) echo rain ;;
    71|72|73|74|75|76|77|85|86) echo snow ;;
    *) echo "" ;;
  esac
}

# One number out of Open-Meteo's compact JSON.
num_after() {
  printf '%s' "$1" | sed -n 's/.*"'"$2"'":\(-\{0,1\}[0-9][0-9.]*\).*/\1/p' | head -1
}

# The first string value of "key" in one flat JSON line.
str_after() {
  printf '%s' "$1" | sed -n 's/.*"'"$2"'":"\([^"]*\)".*/\1/p' | head -1
}

# 0 when two places are more than 200 km apart (another country/region).
far_apart() {
  awk -v a="$1" -v b="$2" -v c="$3" -v d="$4" 'BEGIN {
    pi = 3.14159265358979; r = 6371
    dlat = (c - a) * pi / 180; dlon = (d - b) * pi / 180
    h = sin(dlat/2)^2 + cos(a*pi/180)*cos(c*pi/180)*sin(dlon/2)^2
    dist = 2 * r * atan2(sqrt(h), sqrt(1 - h))
    exit !(dist > 200)
  }'
}

# The town the watch's own Weather app is showing: the name in the entry whose
# CITY_LOC is `cityId:current`. The names come BEFORE CITY_LOC in each entry,
# so they are kept while reading the entry and tested when CITY_LOC arrives.
# The old reader looked AFTER CITY_LOC and printed the NEXT city in the file --
# the first saved town (Laax, another country) instead of the current one.
db_city() {
  awk '
    /"CITY_NAME"/     { if (name == "") { s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); name = s } next }
    /"CITY_NAME_ENG"/ { s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); name = s; next }
    /"CITY_LOC"/      { if (index($0, "cityId:current") && name != "") { print name; exit } name = ""; next }
  ' "$DB" 2>/dev/null
}

# The state/region that goes with the current town ("Ticino", "North Carolina"
# ...), read the same way as db_city: the names come before CITY_LOC.
db_state() {
  awk '
    /"CITY_STATE_ENG"/ { s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); state = s; next }
    /"CITY_STATE"/     { if (state == "") { s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); state = s } next }
    /"CITY_LOC"/       { if (index($0, "cityId:current") && state != "") { print state; exit } state = ""; next }
  ' "$DB" 2>/dev/null
}

# Choose the geocoder result that belongs to the watch's state/region.
# A name alone is ambiguous: Open-Meteo answers "Cameron" with Cameron, Texas
# first (North Carolina is further down), "London" with the UK first (Ontario
# second), "Paris" with France first (Texas second). The phone also stores the
# state (CITY_STATE_ENG), so prefer the result whose admin1 matches it after
# normalisation; when none matches, keep the first result. Reads Open-Meteo
# geocoding JSON on stdin and prints "<lat> <lon>".
geo_pick() {
  tr -d '\r' | tr '{' '\n' | awk -v state="${1:-}" '
    function norm(s) {
      s = tolower(s)
      gsub(/ä|Ä|á|Á|à|À|â|Â|ã|Ã|å|Å/, "a", s)
      gsub(/ö|Ö|ó|Ó|ò|Ò|ô|Ô|õ|Õ|ø|Ø/, "o", s)
      gsub(/ü|Ü|ú|Ú|ù|Ù|û|Û/, "u", s)
      gsub(/ß/, "ss", s)
      gsub(/é|É|è|È|ê|Ê|ë|Ë/, "e", s)
      gsub(/í|Í|ì|Ì|î|Î|ï|Ï/, "i", s)
      gsub(/ç|Ç/, "c", s)
      gsub(/ñ|Ñ/, "n", s)
      gsub(/ý|Ý|ÿ|Ÿ/, "y", s)
      gsub(/[^a-z0-9]+/, " ", s)
      sub(/^ +/, "", s); sub(/ +$/, "", s)
      sub(/^the /, "", s)
      sub(/^canton of /, "", s); sub(/^canton /, "", s)
      sub(/^province of /, "", s); sub(/^province /, "", s)
      sub(/^region (of )?/, "", s); sub(/^department (of )?/, "", s)
      sub(/^ +/, "", s); sub(/ +$/, "", s)
      return s
    }
    BEGIN { want = norm(state) }
    {
      lat = ""; lon = ""; adm = ""
      if (match($0, /"latitude":-?[0-9.]+/)) { lat = substr($0, RSTART, RLENGTH); sub(/.*:/, "", lat) }
      if (match($0, /"longitude":-?[0-9.]+/)) { lon = substr($0, RSTART, RLENGTH); sub(/.*:/, "", lon) }
      if (match($0, /"admin1":"[^"]*"/)) { adm = substr($0, RSTART, RLENGTH); sub(/^[^:]*:"/, "", adm); sub(/"$/, "", adm) }
      if (lat == "" || lon == "") next
      n++
      if (n == 1) { flat = lat; flon = lon }
      if (want != "") {
        a = norm(adm)
        if (a == want || (a != "" && index(a, want)) || (want != "" && index(want, a))) {
          print lat, lon; done = 1; exit
        }
      }
    }
    END { if (!done && n > 0) print flat, flon }
  '
}

# Percent-encode a place name for the geocoder, byte by byte: spaces, accents
# and non-Latin scripts all become %XX, so a town in another country geocodes.
urlenc() {
  printf '%s' "$1" | od -An -tx1 -v | awk '
    BEGIN { hex = "0123456789abcdef" }
    {
      for (i = 1; i <= NF; i++) {
        h = $i
        v = (index(hex, substr(h, 1, 1)) - 1) * 16 + index(hex, substr(h, 2, 1)) - 1
        ch = sprintf("%c", v)
        if (ch ~ /[A-Za-z0-9._-]/) printf "%s", ch
        else printf "%%%s", toupper(h)
      }
    }'
}

# "<lat> <lon>" for the forecast: the app's own fix first, then the town
# Samsung resolved (still the right town even when its forecast is days old),
# geocoded once and kept for a day -- unless the current town changes.
place_latlon() {
  f="$ART/.wxplace"
  now="$(date +%s)"
  city="$(db_city)"
  state="$(db_state)"
  place="$city"
  [ -n "$city" ] && [ -n "$state" ] && place="$city $state"
  if [ -f "$f" ]; then
    a="$(awk '{print $3}' "$f")"
    c="$(awk '{ s = $0; sub(/^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+/, "", s); print s }' "$f")"
    case "${a:-}" in
      ''|*[!0-9]*) ;;
      *) if [ $((now - a)) -lt 86400 ] && { [ -z "$c" ] || [ -z "$city" ] || [ "$c" = "$place" ]; }; then
           awk '{print $1, $2}' "$f"; return 0
         fi ;;
    esac
  fi
  p="${WXCACHE%/*}/place.txt"
  if [ -f "$p" ]; then
    lat="$(awk 'NR==1 {print $1}' "$p")"
    lon="$(awk 'NR==1 {print $2}' "$p")"
    case "${lat:-}" in ''|*[!0-9.-]*) lat="" ;; esac
    case "${lon:-}" in ''|*[!0-9.-]*) lon="" ;; esac
    if [ -n "$lat" ] && [ -n "$lon" ]; then
      printf '%s %s %s %s\n' "$lat" "$lon" "$now" "$place" > "$f"
      printf '%s %s\n' "$lat" "$lon"
      return 0
    fi
  fi
  # Two candidates: the town Samsung stored (the phone's own fix, precise) and
  # the network the watch is on now (ip-api through the watch's proxy,
  # city-level). The phone's town wins, BUT when the two are more than 200 km
  # apart (another country or region) the network wins outright -- the travel
  # guard. It no longer waits for Samsung's entry to go stale: a wrong
  # geocode (a namesake town in another country) still disagrees with the
  # network, and the network is right.
  ilat=""; ilon=""; icity=""
  ip="$(fetch "http://ip-api.com/json/?fields=status,lat,lon,city")"
  case "$ip" in *'"status":"success"'*)
    ilat="$(num_after "$ip" lat)"; ilon="$(num_after "$ip" lon)"
    icity="$(str_after "$ip" city)" ;;
  esac
  case "${ilat:-}" in ''|*[!0-9.-]*) ilat="" ;; esac
  case "${ilon:-}" in ''|*[!0-9.-]*) ilon="" ;; esac
  glat=""; glon=""
  if [ -n "$city" ]; then
    q="$(urlenc "$city")"
    g="$(fetch "https://geocoding-api.open-meteo.com/v1/search?name=$q&count=10&language=en&format=json")"
    picked="$(printf '%s' "$g" | geo_pick "$state")"
    glat="${picked%% *}"; glon="${picked#* }"
    [ "$picked" = "$glat" ] && glon=""
    case "${glat:-}" in ''|*[!0-9.-]*) glat="" ;; esac
    case "${glon:-}" in ''|*[!0-9.-]*) glon="" ;; esac
  fi
  lat=""; lon=""
  if [ -n "$glat" ] && [ -n "$glon" ]; then lat="$glat"; lon="$glon"; fi
  if [ -n "$ilat" ] && [ -n "$ilon" ]; then
    if [ -z "$lat" ] || far_apart "$glat" "$glon" "$ilat" "$ilon"; then
      lat="$ilat"; lon="$ilon"; city="${icity:-}"; place="$city"
    fi
  fi
  [ -n "$lat" ] && [ -n "$lon" ] || return 1
  printf '%s %s %s %s\n' "$lat" "$lon" "$now" "$place" > "$f"
  printf '%s %s\n' "$lat" "$lon"
}

# Is a phone connected over Bluetooth? btcl status reports the adapter state
# and, for each bonded device, connected=0/1. WXPHONE is a test seam:
# 1 = phone connected, 0 = not, auto (default) = ask the watch.
BTCL="${BTCL:-/opt/usr/media/wc/bin/btcl}"
phone_connected() {
  case "${WXPHONE:-auto}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  [ -x "$BTCL" ] || return 1
  "$BTCL" status 2>/dev/null | awk '
    /adapter state/ { if ($0 ~ /state=1/) on = 1 }
    /connected=1/   { phone = 1 }
    END { exit !(on && phone) }
  '
}

# Is Wi-Fi on (and connected)? wlan0 is up only when the interface is on and
# associated. WXWIFI is a test seam: 1 = on, 0 = off, auto = ask the watch.
wifi_on() {
  case "${WXWIFI:-auto}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  [ -e /sys/class/net/wlan0 ] || return 1
  [ "$(cat /sys/class/net/wlan0/operstate 2>/dev/null)" = up ]
}

# Can the watch reach the internet by itself? Wi-Fi must be up AND a default
# route (gateway) must exist in /proc/net/route. Wi-Fi associated without a
# route (no gateway / no upstream) is not internet, and the fallback must not
# even try. WXROUTE is a test seam: 1 = route exists, 0 = none.
internet_up() {
  wifi_on || return 1
  case "${WXROUTE:-auto}" in
    0) return 1 ;;
    1) return 0 ;;
  esac
  awk 'NR > 1 && $2 == "00000000" && $3 != "00000000" { found = 1 }
       END { exit !found }' /proc/net/route 2>/dev/null
}

# "<temp> <code> <epoch> <visibility> <precipitation>" from Open-Meteo itself.
# FALLBACK ONLY: skipped while a Bluetooth phone is connected, Wi-Fi is off, or
# the watch has no internet route; the cached reading is ignored in those cases
# too. A failed fetch waits one cache period (.wxnetfail) before a new try, so
# no internet means no attempt on every pass.
read_net() {
  [ "$NET" = 1 ] || return 1
  phone_connected && return 1
  internet_up || return 1
  f="$ART/.wxnet"
  failf="$ART/.wxnetfail"
  now="$(date +%s)"
  if [ -f "$failf" ]; then
    fa="$(head -1 "$failf" 2>/dev/null)"
    case "${fa:-}" in
      ''|*[!0-9]*) ;;
      *) [ $((now - fa)) -lt "$NET_MAX_AGE" ] && return 1 ;;
    esac
  fi
  if [ -f "$f" ]; then
    a="$(awk '{print $3}' "$f")"
    case "${a:-}" in ''|*[!0-9]*) ;; *) [ $((now - a)) -lt "$NET_MAX_AGE" ] && { cat "$f"; return 0; } ;; esac
  fi
  [ -f "$WXCA" ] || return 1
  ll="$(place_latlon)" || { echo "$now" > "$failf" 2>/dev/null; return 1; }
  lat="${ll%% *}"
  lon="${ll#* }"
  j="$(fetch "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon&current=temperature_2m,weather_code,visibility,precipitation")"
  t="$(num_after "$j" temperature_2m)"
  c="$(num_after "$j" weather_code)"
  v="$(num_after "$j" visibility)"
  p="$(num_after "$j" precipitation)"
  [ -n "$t" ] && [ -n "$c" ] || { echo "$now" > "$failf" 2>/dev/null; return 1; }
  rm -f "$failf" 2>/dev/null
  printf '%s %s %s %s %s\n' "$t" "$c" "$now" "${v:-0}" "${p:-0}" > "$f"
  cat "$f"
}

# Diagnostics: the current town only, without touching the dial.
if [ "${1:-}" = "--city" ]; then db_city; exit 0; fi
# Diagnostics: the current state/region only.
if [ "${1:-}" = "--state" ]; then db_state; exit 0; fi
# Diagnostics: pick a geocoder result for a state (JSON on stdin).
if [ "${1:-}" = "--geopick" ]; then geo_pick "${2:-}"; exit 0; fi

temp=""; text=""; cat=""; code=""; precip=""; vis=""; src=""

# 1. The phone's weather: Samsung's entry for the current city, while its own
# update stamp is under 3 h old. Temperature and text are enough for the dial.
sky="$(read_sky)"
if [ -n "$sky" ]; then
  temp="${sky%% *}"
  text="${sky#* }"
  cat="$(cat_of "$text")"
  src="the Samsung app"
fi

# 2. Fallback only: Open-Meteo, and only when Wi-Fi is on and no phone is
# connected over Bluetooth (read_net checks both).
if [ -z "$cat" ]; then
  net="$(read_net)"
  if [ -n "$net" ]; then
    temp="$(printf '%s' "$net" | awk '{print $1}')"
    code="$(printf '%s' "$net" | awk '{print $2}')"
    vis="$(printf '%s' "$net" | awk '{print $4}')"
    precip="$(printf '%s' "$net" | awk '{print $5}')"
    cat="$(cat_of_code "$code")"
    text="code $code"
    src="Open-Meteo"
  fi
fi

# 3. the watch's own Weather app, when both above have nothing
if [ -z "$cat" ]; then
  wx="$(read_wx)"
  if [ -n "$wx" ]; then
    temp="$(printf '%s' "$wx" | awk '{print $1}')"
    code="$(printf '%s' "$wx" | awk '{print $2}')"
    cat="$(cat_of_code "$code")"
    text="code $code"
    src="the wx app"
  fi
fi

# A rain code over 0.0 mm is still rain under murk (21 Dec: code 61, 0.0 mm,
# 15.6 km visibility, raining outside). Only dry air over 20 km makes it an
# overcast -- the 3 Dec false pour was 0.0 mm at 26.7 km.
if [ "$cat" = rain ] && [ -n "$precip" ]; then
  case "$precip" in
    ''|*[!0-9.]*) ;;
    *) [ "$(awk -v p="$precip" -v v="${vis:-0}" 'BEGIN { print (p > 0 || v < 20000) ? 1 : 0 }')" = 1 ] \
         || cat=clouds ;;
  esac
fi

if [ -z "$cat" ]; then
  [ "$DRY" = 1 ] && echo "no fresh reading (wx cache stale, no network, Samsung entry stale); dial untouched"
  [ "$DRY" = 0 ] && say "no fresh reading; dial untouched"
  exit 0
fi

# Frost below one degree, not below zero: at 0.4 C the glass is already frozen,
# and two readings either side of zero looked like the hour choosing the strip.
# `t < 1` and not `t <= 1`: +1 C is not freezing.
cold="$(awk -v t="$temp" 'BEGIN { print ((t + 0) < 1) ? 1 : 0 }' 2>/dev/null)"

case "$cat" in
  snow) WISH=snow;    FOG=0 ;;
  rain) WISH=rain;    FOG=0 ;;
  fog)  WISH=clear;   FOG=1 ;;
  *)
    if [ "$cold" = 1 ]; then
      WISH=ice; FOG=0
    else
      case "$cat" in
        clouds) WISH=clouds;  FOG=0 ;;
        clear)  WISH=blossom; FOG=0 ;;
        *) [ "$DRY" = 1 ] && echo "cannot place \"$text\" at $temp C; dial untouched"
           [ "$DRY" = 0 ] && say "cannot place \"$text\" at $temp C; dial untouched"
           exit 0 ;;
      esac
    fi ;;
esac

# Blossom has its own frames (`blossom_*`, gen.py); an older dial without them
# still uses the live `petals_*` name, which is what blossom used to be.
NAME="$WISH"
if [ "$NAME" = blossom ] && [ ! -f "$ART/blossom_000.png" ]; then
  NAME=petals
fi

# What the dial is showing now, by looking at the pixels -- the stamps can lie
# (a face re-install resets the frames while .season still names the old strip).
now_strip="$(head -1 "$STAMP" 2>/dev/null)"
[ -n "$now_strip" ] || now_strip=petals
a="$(md5sum "$ART/petals_037.png" 2>/dev/null | cut -d' ' -f1)"
b="$(md5sum "$ART/${NAME}_037.png" 2>/dev/null | cut -d' ' -f1)"
if [ -n "$a" ] && [ "$a" = "$b" ]; then now_strip="$NAME"; fi
now_fog="$(head -1 "$GSTAMP" 2>/dev/null)"
[ -n "$now_fog" ] || now_fog=0

if [ "$DRY" = 1 ]; then
  echo "sky     : $temp C \"$text\" -> $WISH (fog $FOG) from $src"
  echo "on dial : $now_strip (fog $now_fog)"
  exit 0
fi

changed=0

if [ "$now_strip" != "$NAME" ]; then
  total="$(ls "$ART/petals_"[0-9][0-9][0-9].png 2>/dev/null | wc -l)"
  [ "$total" -gt 0 ] || total=600
  if [ "$NAME" = ice ]; then
    # one inode, 600 names: the pane is one picture, and hardlinks make a
    # freezing transition cost a file write instead of 132 MB of copies
    i=0
    while [ "$i" -lt "$total" ]; do
      n="$(printf '%03d' "$i")"
      rm -f "$ART/petals_$n.png"
      ln "$ART/ice.png" "$ART/petals_$n.png" 2>/dev/null \
        || cp -f "$ART/ice.png" "$ART/petals_$n.png" \
        || { say "ice link failed at $n"; exit 1; }
      i=$((i + 1))
    done
  else
    if [ ! -f "$ART/${NAME}_000.png" ]; then
      say "refused: $NAME strip is missing on the watch"; exit 1
    fi
    i=0
    while [ "$i" -lt "$total" ]; do
      n="$(printf '%03d' "$i")"
      # rm first: after the ice the live names are HARDLINKS of ice.png, and a
      # plain `cp -f` over one would rewrite the shared inode -- every frame
      # becoming the same picture, two weathers in a new costume.
      rm -f "$ART/petals_$n.png"
      cp -f "$ART/${NAME}_$n.png" "$ART/petals_$n.png" \
        || { say "copy failed at $n"; exit 1; }
      i=$((i + 1))
    done
  fi
  printf '%s\n' "$NAME" > "$STAMP"
  changed=1
fi

if [ "$now_fog" != "$FOG" ]; then
  design="$(head -1 "$ART/.fogdesign" 2>/dev/null)"
  case "${design:-}" in banks|drift|ground|wisps|mixed) ;; *) design=banks ;; esac
  # The live fog frames are the ones the XML plays; counting them (rather than
  # a hard-coded 300) keeps this right if the design ever changes length.
  total="$(ls "$ART/fog_"[0-9][0-9][0-9].png 2>/dev/null | wc -l)"
  [ "$total" -gt 0 ] || total=300
  i=0
  while [ "$i" -lt "$total" ]; do
    n="$(printf '%03d' "$i")"
    if [ "$FOG" = 1 ] && [ -f "$ART/fog_${design}_$n.png" ]; then
      cp -f "$ART/fog_${design}_$n.png" "$ART/fog_$n.png"
    elif [ "$FOG" = 1 ] && [ -f "$ART/fog_${design}_on.png" ]; then
      cp -f "$ART/fog_${design}_on.png" "$ART/fog_$n.png"
    else
      cp -f "$ART/fog_off.png" "$ART/fog_$n.png"
    fi || { say "fog copy failed at $n"; exit 1; }
    i=$((i + 1))
  done
  printf '%s\n' "$FOG" > "$GSTAMP"
  changed=1
fi

if [ "$changed" = 1 ]; then
  say "sky $temp C \"$text\" -> $WISH (fog $FOG) from $src"
else
  say "sky $temp C \"$text\" -> $WISH, already showing it (from $src)"
fi

# Keep the log small: this runs 96 times a day.
if [ -f "$LOG" ]; then
  tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
fi
exit 0
