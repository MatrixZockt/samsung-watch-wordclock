#!/bin/sh
# Pick the weather the word clock is showing.
#
#   tools/season.sh                 # read the weather, swap if it changed
#   tools/season.sh clouds          # force a strip:
#                                   #   blossom|snow|rain|clouds|clear|ice|wind*
#   tools/season.sh ice             # preview a freeze (alias: frost)
#   tools/season.sh fog             # preview overcast: clear strip + fog
#   tools/season.sh --status        # what is on the dial now, and what it should be
#
# WHY THIS EXISTS
#
# The face ships 600-frame strips (blossom, snow, rain, clouds, clear, ice, the
# three wind bands) and one mist overlay (fog), but the engine will not choose
# between them: a `<condition>` branch resolves to one static image and cannot
# hold an `<image-set>`. Two installs proved it -- the conditioned strips drew
# nothing at all, and not even the `<default>` branch came up. So the choice is
# made here, and it works because the engine re-reads the ART OF A STRIP live
# (only the XML needs a face re-pick): copying the chosen strip over the
# `petals_000..599.png` names changes the dial within a frame or two with no tap
# on the watch.
#
# THE ICE IS A STRIP, AND THAT IS MEASURED. It started as one still
# (`frost.png`), then as a 4-frame `<image-set>`; both stayed on the glass after
# the weather moved on -- a freeze at -1 C plus the afternoon's cloud, two
# weathers at once -- until the face was re-picked by hand, which is the whole
# bug. The 600-frame strip under it, meanwhile, updated live every single time.
# The engine answers a short set from its decode cache and only re-reads when it
# is cycling 600 paths. So freezing is a strip state now: `ice.png`, the frozen
# pane, hardlinked over the live names (gen.py ICE). Nothing draws a frost
# overlay any more, and nothing needs a face re-pick.
#
# EXACTLY ONE STATE IS SHOWN. Each run writes the strip and the mist together, so
# a rainy dial can never also be iced or misted.
#
# WHAT DECIDES IT
#
# Not the engine's `weather.type` (the face cannot read it anyway). Sources, in
# order of how close they are to the watch:
#
#   1. THE WATCH'S OWN WEATHER APP -- the forecast the user is reading on the
#      wrist, at the place the watch resolved from the phone's GPS:
#      /opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt
#      WEATHER_INFO entry with CITY_LOC == cityId:current -> TEMP, WEATHER_TEXT,
#      ICON_NUM (fresh within 3 h). This is what the dial follows. On 6 Dec the
#      app said -1 C "Cloudy" while Open-Meteo's grid claimed fog and 200 m of
#      visibility; -1 C and cloudy is FROST, and that is what the dial now says.
#   2. the watch's own wx app, when installed:
#      /opt/usr/apps/org.matrix.wx/data/cache.txt
#      <temp> <wmo code> <epoch> ... | <place>   (fresh within 6 h)
#   3. Open-Meteo from this PC, geolocated with the watch's own Weather app
#      (ip-api only as a last resort). The wx app's free source, no key.
#      Cached in tmp/ for 10 min.
#   4. the calendar alone, when none of the above is available: Dec-Feb clouds,
#      otherwise blossom. Never a guess about a sky nobody looked at.
#
# The rules, in order, for source 1 (the app's own words):
#
#   snow/rain text           -> that strip, nothing over
#   fog text                 -> NOTHING falls, fog haze over the glass
#   nothing falling, temp<=0 -> the pane ices over (the `ice` strip), whatever
#                              the sky is
#   cloudy / overcast text   -> clouds drift past
#   sunny / clear text       -> blossom petals (wind gusts if it is blowing)
#
# And for the WMO fallback (sources 2-3):
#
#   snow   71-77, 85, 86     -> snow strip, nothing over
#   fog    45, 48 or visibility < 1 km -> NOTHING falls, fog haze over the glass
#   rain   51-57, 61-67, 80-82, 95-99 WITH something falling (or murk) ->
#                              rain strip, nothing over
#   frost  temp <= 0          -> the whole pane iced over (the `ice` strip):
#                              nothing falls
#   mist   above 0, RH >= 95 % and a dew spread under 1 C -> fog haze
#   wind   wind_speed >= 7 m/s -> gusts crossing the dial, one strip per band:
#                              7-10.8 breeze, 10.8-17.2 strong, 17.2+ gale
#   cloud  2, 3, or a rain code with nothing measured -> clouds drifting past
#   sun    0, 1              -> blossom petals
#
# Fog is a fact you can measure (the model's own fog code, or the visibility
# field), never a humidity reading on its own: -1 C with 96 % RH is a clear
# freezing morning, and treating that as fog was exactly the bug that misted
# the dial over on a cloudless day. Saturated air only means mist ABOVE zero.
#
# Wind outranks the two dry states but not snow, rain or frost. It is the only
# rule that reads a second number from the API, and the only one that can be
# switched off by a bad connection: no reading means no wind state, never a
# guess.
#
# Ice overwrites cloud: below zero the pane ices over whether or not the sky is
# overcast, because clouds look exactly the same at +10 and -10 -- drifting
# cloud was no signal at all that it was freezing. It never sits under
# precipitation, and the mist overlay never accompanies it. The autumn leaf
# strip was removed on request -- two seasons of confetti was one too many.
set -u
cd "$(dirname "$0")/.."

# Local, gitignored settings: WC_PLACE / WC_LAT / WC_LON. watch-connect.sh
# already sources this; the weather rules need it too, or a pinned place would
# only exist in the shell that happened to export it.
[ -f .env.local ] && . ./.env.local

# Wind is a state of its own, and it only appears when it is really blowing. 7 m/s
# (~25 km/h, a fresh breeze -- leaves and small branches in constant motion) is
# the line where "it is windy" is true rather than a gust on a still day.
#
# It is not one-on/off state either: the art is fixed, so how many gusts cross
# the dial per loop is baked into three strips, and the reading picks one. The
# steps sit on the Beaufort bands -- B5 strong breeze from 10.8 m/s, B8 gale
# from 17.2 -- so the dial gets denser as the wind actually gets up.
WIND_MS=7.0
WIND_STRONG_MS=10.8
WIND_GALE_MS=17.2

# How many frames a fog strip has. Asked of tools/fog-art.py, because the face
# XML is built from the same number and the two must agree; the literal is the
# fallback for a machine where python3 is not on PATH.
FOG_FRAMES="$(python3 tools/fog-art.py --info 2>/dev/null | cut -d' ' -f1)"
case "${FOG_FRAMES:-}" in ''|*[!0-9]*) FOG_FRAMES=300 ;; esac

# Prints the strip name for a speed, or nothing below the windy line.
wind_level() {
  awk -v w="$1" -v t="$WIND_MS" -v s="$WIND_STRONG_MS" -v g="$WIND_GALE_MS" \
    'BEGIN { if (w >= g) print "wind_gale"; else if (w >= s) print "wind_strong";
             else if (w >= t) print "wind"; }'
}

ART="/opt/usr/media/wc"
STAMP="$ART/.season"
GSTAMP="$ART/.fog"
# The frozen pane is a STRIP state now (`ice`, see gen.py ICE): the one file
# ice.png is hardlinked over the 600 live petals_*.png names, which is the only
# layer this engine re-reads. Nothing writes a frost overlay any more, so the
# old `.frost` stamp is only read to migrate a dial that still has it set.
ICE=ice
ICE_PNG="ice.png"

say() { printf '%s\n' "$*"; }

SDB="$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")"
DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
# The timer runs every 15 min and used to fail here forever: the watch is on
# the home Wi-Fi and nothing ever connected to it, so every run since 2 Dec
# said "no watch on sdb" and the dial kept whatever it was last given -- fog
# on a foggy day stayed frost, because the frost art was never replaced. Ask the
# connect script (it discovers the watch on whatever Wi-Fi this PC is on) before
# giving up, so the swap is automatic instead of depending on a human. Its
# chatter goes to a log, not to the dial's output.
if [ -z "${DEV:-}" ]; then
  say "no watch on sdb -- trying tools/watch-connect.sh"
  sh tools/watch-connect.sh >"tmp/season-connect.log" 2>&1 || \
    say "connect: $(tail -1 tmp/season-connect.log 2>/dev/null)"
  DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
fi
# The no-watch exit lives further down, after pc_reading is defined: it still
# reads the sky when there is nobody to give it to.

# The copy loops move one file per `cp`, and the strip grew from 300 frames to
# 600: at 300 the loop fitted in the 60 s command timeout, at 600 it did not and
# the swap answered "REFUSED: the strip did not swap". So the file work gets its
# own, longer budget.
w() { timeout 60 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }
wlong() { timeout 420 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }

# The town the watch's own Weather app is showing. Samsung Weather resolves it
# from the paired phone's GPS and writes it into .json.txt, so this is the
# phone's forecast position -- the location the user is actually looking at.
# `cityId:current` is the auto-detected entry (SETTING_LAST_SEL_LOCATION), and
# the app may also hold saved cities (Laax, Waldkirch ...) that must not win.
watch_city() {
  f=/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt
  w "grep -E '\"CITY_NAME_ENG\": \"[^\"]*\"|\"CITY_LOC\": \"[^\"]*\"' $f 2>/dev/null" | awk '
    /CITY_NAME_ENG/ { sub(/.*CITY_NAME_ENG.: ./,""); sub(/".*/,""); name=$0; next }
    /CITY_LOC/      { if (index($0,"cityId:current") && name != "") { print name; exit } }
  '
}

# The state/region that goes with the current town ("Ticino", "North Carolina"
# ...), read like watch_city: the names come before CITY_LOC.
watch_state() {
  f=/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt
  w "grep -E '\"CITY_STATE_ENG\": \"[^\"]*\"|\"CITY_STATE\": \"[^\"]*\"|\"CITY_LOC\": \"[^\"]*\"' $f 2>/dev/null" | awk '
    /CITY_STATE_ENG/ { sub(/.*CITY_STATE_ENG.: ./,""); sub(/\".*/,""); state=$0; next }
    /CITY_STATE/     { if (state == "") { sub(/.*CITY_STATE.: ./,""); sub(/\".*/,""); state=$0 } next }
    /CITY_LOC/       { if (index($0,"cityId:current") && state != "") { print state; exit } state="" }
  '
}

# Place name + state -> "lat|lon|resolved name", cached per name+state and
# remembering where it came from, so --status can say it. One geocode per place,
# then every 15-minute tick is local work. The state disambiguates namesakes:
# Open-Meteo answers "Cameron" with Cameron, Texas first (North Carolina is
# further down), "London" with the UK first (Ontario second), "Paris" with
# France first (Texas second). count=10 gives the candidates; the one whose
# admin1 matches the watch's state wins, else the first result stays.
geocode() {
  pc=tmp/season-place.txt
  key="$1"
  [ -n "${2:-}" ] && key="$1, $2"
  if [ -f "$pc" ] && [ "$(cut -d'|' -f1 "$pc")" = "$key" ]; then
    cut -d'|' -f2-4 "$pc"
    return 0
  fi
  q="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1" 2>/dev/null)"
  [ -n "$q" ] || return 1
  g="$(timeout 12 curl -s "https://geocoding-api.open-meteo.com/v1/search?name=$q&count=10&language=en&format=json" 2>/dev/null)"
  gl="$(printf '%s' "$g" | python3 -c '
import json, re, sys, unicodedata
state = sys.argv[1]
def norm(s):
    s = (s or "").lower().replace("ß", "ss")
    s = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    s = s.replace("ø", "o")
    s = re.sub(r"[^a-z0-9]+", " ", s).strip()
    for p in ("the ", "canton of ", "canton ", "province of ", "province ", "region ", "department "):
        if s.startswith(p):
            s = s[len(p):].strip()
    return s
try:
    r = json.load(sys.stdin).get("results") or []
except Exception:
    r = []
if not r:
    raise SystemExit
pick = r[0]
want = norm(state)
if want:
    for c in r:
        a = norm(c.get("admin1") or "")
        if a and (a == want or want in a or a in want):
            pick = c
            break
print("%s|%s|%s" % (pick["latitude"], pick["longitude"], pick["name"]))
' "$2" 2>/dev/null)"
  [ -n "$gl" ] || return 1
  mkdir -p tmp
  printf '%s|%s|%s|%s\n' "$key" "$gl" "${3:-}" > "$pc"
  printf '%s\n' "$gl"
}

# The PC-side reading, cached so a timer can run this often without hammering
# a free service. Writes nothing outside tmp/.
pc_reading() {
  c=tmp/season-weather.txt
  want_now="$(date +%s)"
  if [ -f "$c" ]; then
    a="$(awk '{print $3}' "$c")"
    # Ten minutes, not thirty: the sky changes while the timer runs, and a
    # half-hour cache meant the dial could still show the morning's fog two
    # ticks after it had burned off.
    case "${a:-}" in ''|*[!0-9]*) ;; *) [ $((want_now - a)) -lt 600 ] && { cat "$c"; return 0; } ;; esac
  fi
  # A pinned place wins, and it is the only way to be right on a machine whose
  # public IP is a city: ip-api answers with the ISP's city (here Hanover, 25 km
  # of slop), so a foggy street and a rain cell 20 km away are the same answer.
  # WC_LAT / WC_LON in .env.local (gitignored) pin the street instead.
  lat="${WC_LAT:-}"
  lon="${WC_LON:-}"
  [ -n "$lat" ] && [ -n "$lon" ] && \
    echo "(source: WC_LAT/WC_LON pin)" >&2
  # WC_PLACE is the friendly form of the pin: a town name, geocoded once and
  # cached, so "wherever I am" is a one-line edit rather than two decimals.
  if { [ -z "$lat" ] || [ -z "$lon" ]; } && [ -n "${WC_PLACE:-}" ]; then
    if gl="$(geocode "$WC_PLACE" "" "WC_PLACE") "; then
      lat="$(printf '%s' "$gl" | cut -d'|' -f1)"
      lon="$(printf '%s' "$gl" | cut -d'|' -f2)"
      echo "(source: WC_PLACE \"$WC_PLACE\" = $(printf '%s' "$gl" | cut -d'|' -f3))" >&2
    fi
  fi
  # THE WATCH'S OWN WEATHER APP IS THE LOCATION SOURCE.
  #
  # ip-api answered Hanover for a machine in Espelkamp -- 130 km and a different
  # federal state -- so every fog and rain decision was made from the wrong sky,
  # and the dial could not be talked out of it by any rule. The watch, though,
  # already knows the right town: Samsung Weather resolves it from the paired
  # phone's GPS and stores it, so reading its database is reading the phone's
  # forecast, at the phone's position, with no key, no API and no router guess.
  # That is also what makes this follow the user around: travel, and the app's
  # city changes, and the dial follows on the next 15-minute tick.
  if [ -z "$lat" ] || [ -z "$lon" ]; then
    city="$(watch_city)"
    wstate="$(watch_state)"
    if [ -n "$city" ]; then
      if gl="$(geocode "$city" "$wstate" "the watch's Weather app")"; then
        lat="$(printf '%s' "$gl" | cut -d'|' -f1)"
        lon="$(printf '%s' "$gl" | cut -d'|' -f2)"
        echo "(source: watch Weather app \"$city${wstate:+, $wstate}\" = $(printf '%s' "$gl" | cut -d'|' -f3))" >&2
      else
        echo "(watch Weather app city \"$city${wstate:+, $wstate}\" did not geocode; falling back)" >&2
      fi
    fi
  fi
  if [ -z "$lat" ] || [ -z "$lon" ]; then
    fix="$(timeout 12 curl -s 'http://ip-api.com/json/?fields=status,lat,lon,city' 2>/dev/null)"
    lat="$(printf '%s' "$fix" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("lat") or "")' 2>/dev/null)"
    lon="$(printf '%s' "$fix" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("lon") or "")' 2>/dev/null)"
    # Say how coarse this is, because it decides which weather cell is read.
    echo "(source: ip-api, city-level -- last resort, the watch said nothing)" >&2
  fi
  [ -n "$lat" ] && [ -n "$lon" ] || return 1
  # `visibility` is the fact fog IS: a WMO code is the model's 15-min bin, so a
  # 61 can be reported over 0.0 mm of rain and 26 km of visibility, and the
  # dial then says rain on a clear, fogless morning. Both numbers are needed.
  # `visibility` alone is not the fog test, because it is a coarse grid value:
  # today's cell says 21 km while reporting 98 % humidity, a 0.3 degC dew spread
  # and code 51 -- a saturated, drizzling, 100 %-cloud sky that the phone's own
  # forecast calls fog, and that at ground level is fog or thick mist. So the
  # dew spread and humidity are read too and decide fog alongside visibility.
  wx="$(timeout 12 curl -s "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon&current=temperature_2m,weather_code,visibility,precipitation,relative_humidity_2m,dew_point_2m" 2>/dev/null)"
  # Field 6 is fog as a MEASUREMENT -- the model calls it fog (45/48) or you
  # cannot see a kilometre. Field 7 is "soggy air": saturated with a dew spread
  # under a degree, which is mist when it is mild out and merely a cold, damp
  # morning below zero. Keeping the two apart is the whole point: the old single
  # flag treated humidity as fog, so a -1 C morning with 96 % RH and 20 km of
  # visibility misted the dial over on a perfectly clear, freezing day.
  line="$(printf '%s' "$wx" | python3 -c 'import json,sys,time; c=json.load(sys.stdin)["current"]; t=c["temperature_2m"]; td=c["dew_point_2m"]; rh=c["relative_humidity_2m"]; vis=c["visibility"]; code=c["weather_code"]; fog=1 if (code in (45,48) or vis < 1000) else 0; soggy=1 if (rh >= 95 and t - td <= 1.0) else 0; print("%.1f %d %d %.0f %.1f %d %d" % (t, code, int(time.time()), vis, c["precipitation"], fog, soggy))' 2>/dev/null)"
  [ -n "$line" ] || return 1
  mkdir -p tmp
  printf '%s\n' "$line" > "$c"
  printf '%s\n' "$line"
}

# No watch is not a reason to keep a days-old reading in tmp/: the dial cannot
# be changed, but --status (and this log) should still show TODAY's sky, freshly
# read, not whatever was cached when the watch last answered. That stale cache
# is how a watch that had been asleep for a day kept looking like a working
# setup -- the timer failed quietly every 15 minutes and the dial stayed foggy.
if [ -z "${DEV:-}" ]; then
  R="$(pc_reading 2>/dev/null | tail -1)"
  [ -n "$R" ] && say "reading (not applied, no watch): temp $(printf '%s' "$R" | awk '{print $1}')C code $(printf '%s' "$R" | awk '{print $2}') vis $(printf '%s' "$R" | awk '{print $4}')m fog $(printf '%s' "$R" | awk '{print $6}') mist $(printf '%s' "$R" | awk '{print $7}')"
  say "no watch on sdb (tools/watch-connect.sh, or sdb connect <ip>:26101)"
  exit 1
fi

# THE WATCH'S OWN WEATHER APP IS THE FORECAST -- what the user reads on the
# wrist, at the place the watch resolved from the phone's GPS. Reading its
# database and following it is the fix for "the dial says fog and the watch says
# cloudy": no geocoding, no model grid, no second opinion about the sky.
#
# /opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt holds WEATHER_INFO,
# one object per city, and the entry whose CITY_LOC is `cityId:current` is the
# auto-detected one (the others are saved cities -- Laax, Waldkirch -- and must
# never win). Each carries CITY_TODAY_TEMP, CITY_TODAY_WEATHER_TEXT ("Cloudy",
# "Sunny", "Fog" ...), CITY_TODAY_ICON_NUM, humidity, wind and a date.
#
# Prints `<temp> <category> <epoch> <text>`, where category is one of
# snow|rain|fog|clouds|clear, or nothing when the app has no entry at all.
# Cached for 5 min: the app itself refreshes hourly, and every tick otherwise
# pulls 85 KB over Wi-Fi for the same answer.
WXDB=/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt
watch_reading() {
  c=tmp/season-watch.txt
  now="$(date +%s)"
  if [ -f "$c" ]; then
    a="$(awk '{print $3}' "$c")"
    case "${a:-}" in ''|*[!0-9]*) ;; *) [ $((now - a)) -lt 300 ] && { cat "$c"; return 0; } ;; esac
  fi
  mkdir -p tmp
  "$SDB" -s "$DEV" pull "$WXDB" tmp/watch-weather.json >/dev/null 2>&1 || return 1
  line="$(python3 - <<'PY' 2>/dev/null
import json
try:
    d = json.load(open('tmp/watch-weather.json', encoding='utf-8', errors='replace'))
except Exception:
    raise SystemExit
cities = d.get('WEATHER_INFO') or []
cur = next((c for c in cities if c.get('CITY_LOC') == 'cityId:current'), None)
if not cur:
    raise SystemExit
t = cur.get('CITY_TODAY_TEMP')
if t is None:
    raise SystemExit
text = str(cur.get('CITY_TODAY_WEATHER_TEXT') or '')
l = text.lower()
if any(k in l for k in ('snow', 'sleet', 'hail')):
    cat = 'snow'
elif any(k in l for k in ('rain', 'shower', 'drizzle', 'thunder', 'storm')):
    cat = 'rain'
elif any(k in l for k in ('fog', 'mist', 'haze')):
    cat = 'fog'
elif any(k in l for k in ('cloud', 'overcast', 'fair')):
    # "Fair" belongs with cloud, not with clear: Samsung uses "Clear" for a
    # clear sky, and this watch's own entry has said Fair (icon 33) for a sky
    # with broken cloud in it. wxswap.sh's cat_of() makes the same call, and the
    # two must agree or the dial flips when the PC takes over from the watch.
    cat = 'clouds'
elif any(k in l for k in ('sun', 'clear')):
    cat = 'clear'
else:
    # Fall back to the icon the app draws, for the three we have seen it use.
    cat = {20: 'fog', 26: 'clouds', 32: 'clear'}.get(cur.get('CITY_TODAY_ICON_NUM'), '')
when = cur.get('CITY_TODAY_DATE') or 0
when = int(when) // 1000 if int(when) > 10**11 else int(when)
print('%s %s %s %s' % (t, cat or '-', when, text.replace(' ', '_')))
PY
)"
  [ -n "$line" ] || return 1
  printf '%s\n' "$line" > "$c"
  printf '%s\n' "$line"
}

# KEEP THE ON-WATCH RUNNER ALIVE.
#
# The watch decides and swaps for itself (wxswap.sh, wxswapd.sh) so the dial
# follows the weather while this PC cannot reach it at all -- which is most of
# the time, because a suspended watch answers nothing on 26101. On the Tizen 5.5
# watch the user systemd service (tools/wxswap-autostart.sh) starts it at boot;
# this function pushes changed files and restarts that service, falling back to
# a manual setsid start only on the old Tizen 4.0 image (no user systemd). A
# no-op when healthy.
ensure_watch_runner() {
  pushed=0
  # Compare CONTENT, not existence: the on-watch script is the one that decides
  # the weather here, so a fixed wxswap.sh sitting on a watch that already has
  # the old one would never be picked up -- which is exactly how a broken
  # `frost.png` swap could survive a fix forever. Push on any difference.
  for f in wxswap.sh wxswapd.sh; do
    L="$(md5sum "tools/$f" 2>/dev/null | awk '{print $1}')"
    R="$(w "md5sum $ART/$f 2>/dev/null" | awk '{print $1}')"
    if [ -n "$L" ] && [ "$L" != "$R" ]; then
      say "($(printf '%s' "$f") on the watch differs from the repo -- pushing)"
      "$SDB" -s "$DEV" push "tools/$f" "$ART/$f" >/dev/null 2>&1 || return 0
      w "chmod 755 $ART/$f" >/dev/null
      pushed=1
    fi
  done
  # wxd (tools/wxd.c) waits for the phone-fed weather file with inotify;
  # wxswapd.sh hands over to it when it is there.
  L="$(md5sum tools/bin/wxd 2>/dev/null | awk '{print $1}')"
  R="$(w "md5sum $ART/bin/wxd 2>/dev/null" | awk '{print $1}')"
  if [ -n "$L" ] && [ "$L" != "$R" ]; then
    say "(wxd on the watch differs from the repo -- pushing)"
    w "mkdir -p $ART/bin" >/dev/null 2>&1
    "$SDB" -s "$DEV" push tools/bin/wxd "$ART/bin/wxd" >/dev/null 2>&1 || return 0
    w "chmod 755 $ART/bin/wxd" >/dev/null
    pushed=1
  fi
  # TLS roots for the Open-Meteo fallback (used only when the watch's own
  # Samsung Weather entry is stale or missing). Must live at $ART/ca-bundle.pem
  # on a watch without the optional org.matrix.wx weather app.
  if [ -f watch-apps/weather/res/ca-bundle.pem ]; then
    L="$(md5sum watch-apps/weather/res/ca-bundle.pem 2>/dev/null | awk '{print $1}')"
    R="$(w "md5sum $ART/ca-bundle.pem 2>/dev/null" | awk '{print $1}')"
    if [ -n "$L" ] && [ "$L" != "$R" ]; then
      "$SDB" -s "$DEV" push watch-apps/weather/res/ca-bundle.pem "$ART/ca-bundle.pem" >/dev/null 2>&1 || true
    fi
  fi
  # 5.5: the loop is the systemd user service (tools/wxswap-autostart.sh).
  # Restart that service when files changed or it is not active.
  USR="export XDG_RUNTIME_DIR=/run/user/\$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus;"
  if [ "$(w "$USR systemctl --user is-enabled wxd.service 2>/dev/null")" = enabled ]; then
    if [ "$pushed" = 1 ] || [ "$(w "$USR systemctl --user is-active wxd.service 2>/dev/null")" != active ]; then
      w "$USR systemctl --user restart wxd.service" >/dev/null 2>&1
    fi
    return 0
  fi
  # A running loop keeps the copy of wxswap.sh it reads each tick, so a changed
  # wxswapd.sh only takes effect on a restart.
  UNITNAME="$(w "cat $ART/.unit 2>/dev/null" | head -1)"
  case "${UNITNAME:-}" in
    ''|*[!a-zA-Z0-9._-]*) UNITNAME="" ;;
  esac
  if [ -n "$UNITNAME" ] && [ "$(w "systemctl is-active $UNITNAME 2>/dev/null")" = active ]; then
    [ "$pushed" = 1 ] && w "systemctl restart $UNITNAME" >/dev/null 2>&1
    return 0
  fi
  # setsid plus the trailing sleep, not a bare `nohup ... &`: measured on the
  # watch, a child backgrounded this way is killed when the sdb session ends, so
  # the "restarted" loop was gone by the next tick. Keeping the session alive a
  # moment lets the detached child reparent before the shell goes away.
  w "setsid sh $ART/wxswapd.sh >/dev/null 2>&1 </dev/null & sleep 2" >/dev/null
}
ensure_watch_runner

# ARTWORK FOLLOWS THE BUILD. The stamps say which STATE is showing, not which
# picture: after a design change (the frost was lightened from gain 0.72 to 0.45
# on 6 Dec) the dial kept the old art forever, because "frost should be 1, frost
# is 1" is a no-change. So compare the build's overlay with the watch's and push
# on a difference, then let the swap below put it up if frost is the live state.
# (`ice.png` is the whole frozen pane now -- a design change is one file, and the
# dial re-reads it every frame because it is played as the strip.)
ICE_ART="wordclock/theme/out/com.matrixzockt.wordclock/ice.png"
if [ -f "$ICE_ART" ]; then
  L="$(md5sum "$ICE_ART" | awk '{print $1}')"
  R="$(w "md5sum $ART/$ICE_PNG 2>/dev/null" | awk '{print $1}')"
  if [ -n "$R" ] && [ "$L" != "$R" ]; then
    say "(ice artwork differs from the build -- pushing)"
    "$SDB" -s "$DEV" push "$ICE_ART" "$ART/$ICE_PNG" >/dev/null 2>&1
  fi
fi

# Current wind, in m/s, from the same free source and the same place as the
# reading above. Cached for 30 min alongside it: this runs on a timer, and the
# API is a volunteer service. Prints nothing when there is no network, which is
# the honest answer -- an unknown wind is not a windy one, so the dial keeps the
# state it would have had anyway.
wind_reading() {
  c=tmp/season-wind.txt
  now="$(date +%s)"
  if [ -f "$c" ]; then
    a="$(awk '{print $2}' "$c")"
    case "${a:-}" in
      ''|*[!0-9]*) ;;
      *) [ $((now - a)) -lt 1800 ] && { awk '{print $1}' "$c"; return 0; } ;;
    esac
  fi
  f=tmp/season-latlon.txt
  lat=""; lon=""
  if [ -f "$f" ]; then
    a="$(awk '{print $3}' "$f")"
    case "${a:-}" in
      ''|*[!0-9]*) ;;
      *) [ $((now - a)) -lt 86400 ] && { lat="$(awk '{print $1}' "$f")"; lon="$(awk '{print $2}' "$f")"; } ;;
    esac
  fi
  if [ -z "$lat" ] || [ -z "$lon" ]; then
    fix="$(timeout 12 curl -s 'http://ip-api.com/json/?fields=status,lat,lon' 2>/dev/null)"
    lat="$(printf '%s' "$fix" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("lat") or "")' 2>/dev/null)"
    lon="$(printf '%s' "$fix" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("lon") or "")' 2>/dev/null)"
    [ -n "$lat" ] && [ -n "$lon" ] || return 1
    mkdir -p tmp
    printf '%s %s %s\n' "$lat" "$lon" "$now" > "$f"
  fi
  wx="$(timeout 12 curl -s "https://api.open-meteo.com/v1/forecast?latitude=$lat&longitude=$lon&current=wind_speed_10m,wind_gusts_10m&wind_speed_unit=ms" 2>/dev/null)"
  v="$(printf '%s' "$wx" | python3 -c 'import json,sys; c=json.load(sys.stdin)["current"]; print("%.1f" % float(c["wind_speed_10m"]))' 2>/dev/null)"
  [ -n "$v" ] || return 1
  printf '%s %s\n' "$v" "$now" > "$c"
  printf '%s\n' "$v"
}

# -> "<strip> <frost 0|1>"
want() {
  month="$(date +%-m)"
  tmp=""; code=""; when=""
  # 1. THE PHONE'S WEATHER: the watch's Samsung Weather app entry for the
  # current city (cityId:current), while its own stamp is under 3 h old.
  # Temperature and text are enough: snow/rain fall, fog mists over, below one
  # degree ices the pane, cloud drifts, sun petals. This is the sky the phone
  # shows, and on the watch it needs no Wi-Fi fetch at all (26 Dec).
  now="$(date +%s)"
  wl="$(watch_reading 2>/dev/null)"
  if [ -n "$wl" ]; then
    wtmp="$(printf '%s' "$wl" | awk '{print $1}')"
    wcat="$(printf '%s' "$wl" | awk '{print $2}')"
    wwhen="$(printf '%s' "$wl" | awk '{print $3}')"
    wtext="$(printf '%s' "$wl" | awk '{print $4}' | tr '_' ' ')"
    wfresh=0
    case "${wwhen:-}" in ''|*[!0-9]*) ;; *) [ $((now - wwhen)) -lt 10800 ] && wfresh=1 ;; esac
    if [ "$wfresh" = 1 ]; then
      echo "(source: the watch's Weather app -- $wtmp C, \"$wtext\", updated $(( (now - wwhen) / 60 )) min ago)" >&2
      case "$wcat" in
        snow) echo "snow 0 0"; return ;;
        rain) echo "rain 0 0"; return ;;
        fog)  echo "clear 0 1"; return ;;
      esac
      case "${wtmp:-}" in
        ''|*[!0-9.-]*) ;;
        *) [ "$(awk -v t="$wtmp" 'BEGIN { print (t < 1) ? 1 : 0 }')" = 1 ] \
             && { echo "$ICE 0 0"; return; } ;;
      esac
      case "$wcat" in
        clouds) echo "clouds 0 0"; return ;;
        clear) echo "blossom 0 0"; return ;;
      esac
    fi
  fi

  # 2. FALLBACK: the sky itself from Open-Meteo at the phone's location (the
  # watch's Weather app town, geocoded in pc_reading), or the wx cache. Used
  # only when the phone's entry is stale or missing.
  line="$(w "cat /opt/usr/apps/org.matrix.wx/data/cache.txt 2>/dev/null" | head -1)"
  from_wx=0
  if [ -z "$line" ]; then
    line="$(pc_reading)"
  else
    from_wx=1
    echo "(source: the watch's wx cache)" >&2
  fi
  if [ -n "$line" ]; then
    tmp="$(printf '%s' "$line" | awk '{print $1}')"
    code="$(printf '%s' "$line" | awk '{print $2}')"
    when="$(printf '%s' "$line" | awk '{print $3}')"
    # The wx cache is `<temp> <code> <epoch> <hour0> <hour1> <hour2> ...`: its
    # 4th field is an HOUR, not visibility. Reading it as one made every cache
    # line "vis 21 m" and misted the dial over. Only the first three fields
    # mean the same thing in both formats.
    if [ "$from_wx" = 1 ]; then
      vis=""; precip=""; fogflag=""; soggy=""
    else
      vis="$(printf '%s' "$line" | awk '{print $4}')"
      precip="$(printf '%s' "$line" | awk '{print $5}')"
      # 6th field: fog as a MEASUREMENT -- the model calls it fog (45/48) or you
      # cannot see a kilometre. 7th: saturated air (RH >= 95 % with a dew spread
      # under a degree).
      fogflag="$(printf '%s' "$line" | awk '{print $6}')"
      soggy="$(printf '%s' "$line" | awk '{print $7}')"
    fi
  fi
  fresh=0
  case "${when:-}" in ''|*[!0-9]*) ;; *) [ $((now - when)) -lt 21600 ] && fresh=1 ;; esac

  # "<strip> <frost> <fog>", and never more than one of the last two.
  if [ "$fresh" = 1 ]; then
    case "${code:-}" in
      71|72|73|74|75|76|77|85|86) echo "snow 0 0"; return ;;
    esac
    # FOG IS A MEASUREMENT, not a humidity reading: the model calls it fog
    # (45/48), or you cannot see a kilometre. Checked before rain, because
    # haze with a little drizzle in it reads as fog rather than as a wet pane.
    [ "${fogflag:-}" = 1 ] && { echo "clear 0 1"; return; }
    case "${vis:-}" in
      ''|*[!0-9.]*) ;;
      *) [ "$(awk -v v="$vis" 'BEGIN { print (v < 1000) ? 1 : 0 }')" = 1 ] \
           && { echo "clear 0 1"; return; } ;;
    esac
    # Fog beats the temperature: 45/48 IS fog, and freezing fog is still fog.
    case "${code:-}" in
      45|48) echo "clear 0 1"; return ;;
    esac
    # RAIN HAS TO BE FALLING. A 6x code is the model's 15-minute bin, not a
    # measurement: on 3 Dec it reported 61 at 6.1 C over 0.0 mm of precipitation
    # and 26.7 km of visibility -- no rain anywhere near -- and the dial still
    # poured. So a rain code over 0.0 mm in DRY air (>= 20 km) is not rain; it
    # falls through to the rules below (frost first, then cloud). Under murk
    # it IS rain: 21 Dec, code 61 over 0.0 mm at 15.6 km, raining outside, and
    # the old 8 km cut showed clouds.
    rain_code=0
    case "${code:-}" in
      51|52|53|54|55|56|57|61|62|63|64|65|66|67|80|81|82|95|96|99) rain_code=1 ;;
    esac
    if [ "$rain_code" = 1 ]; then
      case "${precip:-}" in
        ''|*[!0-9.]*) echo "rain 0 0"; return ;;
        *) [ "$(awk -v p="$precip" -v v="${vis:-0}" \
                  'BEGIN { print (p > 0 || v < 20000) ? 1 : 0 }')" = 1 ] \
             && { echo "rain 0 0"; return; } ;;
      esac
    fi
    # BELOW ONE DEGREE THE PANE ICES OVER, and this outranks every dry state.
    # Frost overwrites cloud -- an overcast at -4 is still a frosted pane, and
    # frost is the only state that says "below freezing" at all (drifting clouds
    # look identical at +10). It goes on the empty `clear` strip, because ice
    # with cloud passing behind it reads as two weathers at once.
    #
    # It sits ABOVE the saturated-air rule on purpose. That rule is a guess
    # about mist from two numbers, and on 6 Dec it guessed wrong: -1 C, 96 % RH
    # and a 0.5 C dew spread with a clear sky misted the dial over on a cold,
    # dry, cloudless morning. Frost is what -1 C looks like; mist is what
    # saturated air above freezing looks like.
    #
    # Below 1 C, not below 0: at 0.4 C the glass is frozen, and a threshold at
    # zero made the strip look like it followed the hour (cold at night, mild by
    # day) rather than the temperature.
    if [ -n "$tmp" ]; then
      cold="$(awk -v t="$tmp" 'BEGIN { print (t < 1) ? 1 : 0 }')"
      [ "$cold" = 1 ] && { echo "$ICE 0 0"; return; }
    fi
    # SATURATED MILD AIR IS MIST. Above freezing, RH >= 95 % with a dew spread
    # under a degree is air you can see through -- on 3 Dec the cell read 21 km
    # of visibility, a grid average, while the street was saturated and
    # drizzling and the phone's own forecast said fog. Below zero the same two
    # numbers are just a cold, damp morning, and the frost rule above has
    # already taken that case.
    if [ "${soggy:-}" = 1 ] \
       && [ "$(awk -v t="${tmp:-0}" 'BEGIN { print (t > 0) ? 1 : 0 }')" = 1 ]; then
      echo "clear 0 1"; return
    fi
    # Wind, when it is actually blowing. It outranks the two dry states -- a
    # windy day should show wind rather than petals or drifting cloud -- but not
    # rain or snow above: the face can only play one strip, and falling water is
    # the more urgent fact. No overlay goes with it: a gusting pane is not a
    # frosted or misted one.
    wind="$(wind_reading 2>/dev/null)"
    if [ -n "$wind" ]; then
      lvl="$(wind_level "$wind")"
      [ -n "$lvl" ] && { echo "$lvl 0 0"; return; }
    fi
    # A rain code that measured nothing is an overcast sky, not a clear one:
    # never fall through to blossoms on a grey day. After wind, so gusts still
    # show on an overcast day.
    [ "$rain_code" = 1 ] && { echo "clouds 0 0"; return; }
    # Overcast or broken cloud: clouds drifting past, nothing falls.
    case "${code:-}" in
      2|3) echo "clouds 0 0"; return ;;
    esac
    # Clear sky.
    echo "blossom 0 0"
    return
  fi

  # No usable reading: the calendar alone, never a guess about the sky.
  case "$month" in
    12|1|2) echo "clouds 0 0" ;;
    *) echo "blossom 0 0" ;;
  esac
}

CURRENT="$(w "cat $STAMP 2>/dev/null" | head -1)"
[ -n "$CURRENT" ] || CURRENT="petals"
FOG_NOW="$(w "cat $GSTAMP 2>/dev/null" | head -1)"
[ -n "$FOG_NOW" ] || FOG_NOW=0

MODE="${1:-}"
FORCE_STATE=""
case "$MODE" in
  --status|"") ;;
  --refresh) REFRESH=1 ;;   # re-copy the current art (after a rebuild)
  blossom|snow|rain|clouds|clear|ice|wind|wind_strong|wind_gale) FORCE="$MODE" ;;
  # `frost` is the old name for the ice strip -- kept so the command people have
  # in their fingers still works. `fog` stays an overlay: it is a 300-frame set,
  # which the engine does re-read.
  frost) FORCE="$ICE" ;;
  fog) FORCE="clear"; FORCE_STATE="$MODE" ;;
  *) say "usage: $0 [blossom|snow|rain|clouds|clear|ice|wind|wind_strong|wind_gale|frost|fog|--status|--refresh]"; exit 2 ;;
esac

if [ -n "${REFRESH:-}" ]; then
  # --refresh means "put the art back the way the dial has it", not "apply the
  # weather": it runs right after an install, which resets the frame files to
  # blossom. Computing the weather here would silently switch the season.
  # ... and CURRENT can be the word `mismatch` (set below when the pixels and
  # the stamp disagree), which is not a strip anybody can copy: only a real
  # strip name may become WISH here, or the refresh tries to copy a null file.
  case "$CURRENT" in
    petals) WISH=blossom ;;
    blossom|snow|rain|clouds|clear|ice|wind|wind_strong|wind_gale) WISH="$CURRENT" ;;
    *) WISH=blossom ;;
  esac
  FOG_WANT="$FOG_NOW"
fi

# --refresh only re-copies the strip the dial already shows; it must not fetch
# weather (or wait on the network) just to put the same art back.
if [ -z "${REFRESH:-}" ]; then
  RES="$(want)"
  WISH="$(printf '%s' "$RES" | awk '{print $1}')"
  FOG_WANT="$(printf '%s' "$RES" | awk '{print $3}')"
fi
[ -n "${WISH:-}" ] || WISH=blossom
[ -n "${FOG_WANT:-}" ] || FOG_WANT=0
if [ -n "${FORCE:-}" ]; then
  # A forced strip is still one state: forcing rain clears the fog, so a preview
  # can never show two skies at once.
  WISH="$FORCE"
  FOG_WANT=0
  case "${FORCE_STATE:-}" in
    fog) FOG_WANT=1 ;;
  esac
fi
# Blossom is a strip with its own frames now (gen.py), so a dial in any state can
# name it. An older dial that predates `blossom_*` still falls back to the live
# `petals_*` name, which is what it used to be.
NAME="$WISH"
if [ "$NAME" = blossom ] && [ "$(w "test -f $ART/blossom_000.png && echo y")" != y ]; then
  NAME=petals
fi
if [ "$MODE" = "--status" ]; then
  # Where the sky is being read, and how precisely. A city-level IP answer can
  # be a different weather cell from the street the watch is on, which is the
  # difference between "fog" and "rain" on the dial.
  if [ -f tmp/season-place.txt ]; then
    say "location      : $(cut -d'|' -f4 tmp/season-place.txt) ($(cut -d'|' -f2 tmp/season-place.txt), $(cut -d'|' -f3 tmp/season-place.txt)) from $(cut -d'|' -f5 tmp/season-place.txt)"
  elif [ -n "${WC_LAT:-}" ] && [ -n "${WC_LON:-}" ]; then
    say "location      : pinned $WC_LAT, $WC_LON"
  else
    say "location      : IP guess, city-level -- set WC_PLACE in .env.local"
  fi
  # want() runs in a subshell, so its variables are gone: read the cache the
  # same way the rules do, and show the two numbers the rules now decide on.
  R="$(pc_reading 2>/dev/null | tail -1)"
  say "reading       : temp $(printf '%s' "$R" | awk '{print $1}')C  code $(printf '%s' "$R" | awk '{print $2}')  visibility $(printf '%s' "$R" | awk '{print $4}')m  precip $(printf '%s' "$R" | awk '{print $5}')mm  fog $(printf '%s' "$R" | awk '{print $6}')"
fi
WIND_NOW="$(wind_reading 2>/dev/null)"
[ -n "$WIND_NOW" ] && [ "$MODE" = "--status" ] && \
  say "wind m/s      : $WIND_NOW  (bands: wind >= $WIND_MS, wind_strong >= $WIND_STRONG_MS, wind_gale >= $WIND_GALE_MS)"
[ -n "$WIND_NOW" ] && [ "$MODE" = "--status" ] && [ -n "$(wind_level "$WIND_NOW")" ] && \
  say "wind strip    : $(wind_level "$WIND_NOW")"

# The stamp can lie. tools/face-install-5.5.sh re-extracts the art tarball,
# which overwrites petals_000..299.png with the BLOSSOM strip while .season
# still names another one -- the script then reported "no change" and the dial
# quietly went back to blossoms. So trust the pixels, not the stamp: compare a
# live frame against the strip the stamp names and re-copy on any mismatch.
LIVE=""; WANT=""
[ "$MODE" = "--status" ] || {
LIVE="$(w "md5sum $ART/petals_037.png 2>/dev/null" | awk '{print $1}')"
WANT="$(w "md5sum $ART/${NAME}_037.png 2>/dev/null" | awk '{print $1}')"
}
if [ -n "$LIVE" ] && [ -n "$WANT" ] && [ "$LIVE" != "$WANT" ]; then
  say "(live frames do not match $NAME -- re-copying)"
  CURRENT="mismatch"
fi
# The ice has no frames of its own: it is ice.png linked over the live names, so
# the frame to compare is the same petals_037 against ice.png.
if [ "$NAME" = "$ICE" ] && [ "$MODE" != "--status" ]; then
  LIVE="$(w "md5sum $ART/petals_037.png 2>/dev/null" | awk '{print $1}')"
  WANT="$(w "md5sum $ART/$ICE_PNG 2>/dev/null" | awk '{print $1}')"
  if [ -n "$LIVE" ] && [ -n "$WANT" ] && [ "$LIVE" != "$WANT" ]; then
    say "(live frames are not the ice -- re-linking)"
    CURRENT="mismatch"
  fi
fi
# The fog is a strip, so the frame to compare is fog_000, and the artwork it has
# to match is the CHOSEN DESIGN's frame -- not `fog_on.png`, which is only what
# the build shipped and would report a mismatch on every tick after a design
# swap.
[ "$MODE" = "--status" ] || {
  LIVE="$(w "md5sum $ART/fog_000.png 2>/dev/null" | awk '{print $1}')"
  DESIGN_NOW="$(w "cat $ART/.fogdesign 2>/dev/null" | head -1)"
  case "${DESIGN_NOW:-}" in banks|drift|ground|wisps|mixed) ;; *) DESIGN_NOW=banks ;; esac
  if [ "$FOG_WANT" = 1 ]; then
    SRC="$ART/fog_${DESIGN_NOW}_000.png"
    [ "$(w "test -f $SRC && echo y")" = y ] || SRC="$ART/fog_${DESIGN_NOW}_on.png"
  else
    SRC="$ART/fog_off.png"
  fi
  WANT="$(w "md5sum $SRC 2>/dev/null" | awk '{print $1}')"
  if [ -n "$LIVE" ] && [ -n "$WANT" ] && [ "$LIVE" != "$WANT" ]; then
    say "(live fog does not match $DESIGN_NOW -- re-copying)"
    FOG_NOW="mismatch"
  fi
}

say "strip on dial : $CURRENT"
say "strip should  : $NAME  ($WISH)"
say "fog on dial   : $FOG_NOW"
say "fog should    : $FOG_WANT"

if [ "$MODE" = "--status" ]; then
  exit 0
fi

changed=0

# `blossom` maps to the live name itself (`petals`), so copying petals_NNN.png
# over petals_NNN.png is "cp: are the same file" and the swap refused itself.
# Nothing needs copying in that case -- only the stamp -- but after a face
# re-install the frames may hold another strip, and then petals_*.png still is
# the right source. Either way the copy loop has no work to do.
if [ "$NAME" = "petals" ]; then
  OUT="$(w "printf '%s\n' petals > $STAMP && echo swapped:petals")"
  say "$OUT"
  case "$OUT" in
    *"swapped:petals"*) changed=1 ;;
    *) say "REFUSED: the strip stamp did not take"; exit 1 ;;
  esac
# THE ICE IS A STRIP OF ONE PICTURE: ice.png linked over every live frame name.
# 600 links cost one inode instead of 132 MB of copies, and because the engine
# cycles 600 paths it decodes from disk every frame -- which is the one way this
# face has ever been seen to pick up new art without a face re-pick.
elif [ "$NAME" = "$ICE" ]; then
  OUT="$(wlong "cd $ART || exit 9
total=\$(ls petals_[0-9][0-9][0-9].png 2>/dev/null | wc -l)
[ \$total -gt 0 ] || total=600
i=0
while [ \$i -lt \$total ]; do
  n=\$(printf '%03d' \$i)
  rm -f petals_\$n.png
  ln $ICE_PNG petals_\$n.png 2>/dev/null || cp -f $ICE_PNG petals_\$n.png || { echo link-failed:\$n; exit 7; }
  i=\$((i + 1))
done
printf '%s\n' '$ICE' > $STAMP
echo swapped:$ICE")"
  say "$OUT"
  case "$OUT" in
    *"swapped:$ICE"*) changed=1 ;;
    *) say "REFUSED: the ice did not swap"; exit 1 ;;
  esac
elif [ "$CURRENT" != "$NAME" ] || [ -n "${REFRESH:-}" ]; then
  # One copy per frame, done in a single shell so nothing crosses the link but
  # the command. The count is read FROM THE DEVICE, not assumed: it was pinned at
  # 300 when the strips were 300 frames, and after they grew to 600 every frame
  # past 299 kept the old art while the script reported success.
  # The glob is three digits wide, not a star: wind_* also matches wind_strong_*
  # and wind_gale_*, so the breeze strip counted 1800 frames and the copy loop
  # died on the missing wind_600.png, refusing the swap.
  OUT="$(wlong "cd $ART || exit 9
total=\$(ls ${NAME}_[0-9][0-9][0-9].png 2>/dev/null | wc -l)
i=0
while [ \$i -lt \$total ]; do
  n=\$(printf '%03d' \$i)
  [ -f ${NAME}_\$n.png ] || { echo missing:${NAME}_\$n.png; exit 8; }
  # rm first: after the ice the live frames are HARDLINKS of ice.png, and a
  # plain cp -f over one of them would rewrite the shared inode -- every frame
  # becoming the same picture, which is exactly the two-weathers bug in a new
  # costume. Removing the link first gives the copy its own file.
  rm -f petals_\$n.png
  cp -f ${NAME}_\$n.png petals_\$n.png || { echo copy-failed:\$n; exit 7; }
  i=\$((i + 1))
done
printf '%s\n' '$NAME' > $STAMP
echo swapped:$NAME")"
  say "$OUT"
  case "$OUT" in
    *"swapped:$NAME"*) changed=1 ;;
    *) say "REFUSED: the strip did not swap"; exit 1 ;;
  esac
fi

# Fog is a STRIP now, not one still: the pane mists over and the mist moves.
# `fog_000..NNN.png` is what the XML plays, `fog_<design>_%03d.png` is the
# design's own copy (uploaded by tools/fog-variant.sh), and fog off means every
# frame is the blank one. The design is remembered on the device so the 15
# minute tick keeps whatever was chosen.
if [ "$FOG_NOW" != "$FOG_WANT" ] || [ -n "${REFRESH:-}" ]; then
  DESIGN="$(w "cat $ART/.fogdesign 2>/dev/null" | head -1)"
  case "${DESIGN:-}" in
    banks|drift|ground|wisps|mixed) ;;
    *) DESIGN=banks ;;
  esac
  OUT="$(w "cd $ART || exit 9
n=0
while [ \$n -lt $FOG_FRAMES ]; do
  p=\$(printf '%03d' \$n)
  f=\"fog_\$p.png\"
  if [ '$FOG_WANT' = 1 ] && [ -f \"fog_${DESIGN}_\$p.png\" ]; then
    cp -f \"fog_${DESIGN}_\$p.png\" \"\$f\"
  elif [ '$FOG_WANT' = 1 ] && [ -f fog_${DESIGN}_on.png ]; then
    cp -f fog_${DESIGN}_on.png \"\$f\"
  else
    cp -f fog_off.png \"\$f\"
  fi
  n=\$((n + 1))
done
printf '%s\n' '$FOG_WANT' > $GSTAMP
echo fog:$FOG_WANT")"
  say "$OUT"
  case "$OUT" in
    *"fog:$FOG_WANT"*) changed=1 ;;
    *) say "REFUSED: the fog overlay did not swap"; exit 1 ;;
  esac
fi

if [ "$changed" = 0 ]; then
  say "no change"
  exit 0
fi

# ---------- and prove the pixels changed ----------
# The ice has no frame files of its own -- the live names ARE ice.png -- so the
# source to match against is that one file.
if [ "$NAME" = "$ICE" ]; then
  SRC037="$ICE_PNG"; LAST="$ICE_PNG"
else
  SRC037="${NAME}_037.png"
  # and the LAST frame as well: a copy loop that stopped at the old 300 left
  # every frame past it on the previous strip, with 037 still matching
  LAST="$(w "ls $ART/${NAME}_[0-9][0-9][0-9].png 2>/dev/null | tail -1 | sed 's|.*/||'")"
fi
A="$(w "md5sum $ART/petals_037.png 2>/dev/null" | awk '{print $1}')"
B="$(w "md5sum $ART/$SRC037 2>/dev/null" | awk '{print $1}')"
[ -n "$A" ] && [ -n "$B" ] && [ "$A" = "$B" ] || {
  say "REFUSED: frame 037 does not hold the $WISH strip"; exit 1; }
say "frame 037 matches $NAME (dial updated)"
if [ "$NAME" = "$ICE" ]; then
  # every frame is the same inode here; the check above already compared it
  say "all ice frames are the one picture"
else
  LIVE_LAST="$(w "md5sum $ART/petals_${LAST#${NAME}_} 2>/dev/null" | awk '{print $1}')"
  SRC_LAST="$(w "md5sum $ART/$LAST 2>/dev/null" | awk '{print $1}')"
  [ -n "$LIVE_LAST" ] && [ "$LIVE_LAST" = "$SRC_LAST" ] \
    && say "last frame ${LAST#${NAME}_} matches too" \
    || { say "REFUSED: the tail of the strip is stale"; exit 1; }
fi


G="$(w "md5sum $ART/fog.png 2>/dev/null" | awk '{print $1}')"
[ -n "$G" ] && say "fog overlay: $FOG_WANT"

# A forced strip is a temporary override: the next plain run reconsiders.
[ -n "${FORCE:-}" ] && say "forced; run without an argument to go back to the weather"
exit 0
