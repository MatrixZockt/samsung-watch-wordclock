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
# Neither matters here. The sky is read from the watch's OWN Weather app -- the
# forecast the user is looking at -- and the frames are swapped on local disk.
#
# The rules, from that app's own words, and nothing else:
#
#   Snow / Sleet / Hail      -> snow strip, nothing over
#   Rain / Shower / Thunder  -> rain strip, nothing over
#   Fog / Mist / Haze        -> nothing falls, fog haze on the glass
#   nothing falling, <= 0 C  -> the ice strip (the whole pane iced over), nothing
#                               falling, whatever the sky is
#   Cloudy / Overcast        -> clouds drifting past
#   Sunny / Clear            -> blossom petals
#
# THE ICE IS A STRIP OF ONE PICTURE. It used to be an overlay of its own, first
# a still and then four frames, and neither was ever re-read: the dial kept last
# night's ice over the afternoon's cloud until the face was changed by hand. The
# 600-frame strip is re-read every frame, so freezing is a strip state here:
# `ice.png` is hardlinked over the live petals_*.png names.
#
# A reading the rules cannot place leaves the dial exactly as it is: this runs
# unattended every 15 minutes, and guessing is worse than waiting one tick.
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
LOG="$ART/.wxswap.log"
STAMP="$ART/.season"
GSTAMP="$ART/.fog"
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

say() { printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG"; }

# "<temp> <sky text>" for the city the app is showing. cityId:current is the
# auto-detected entry; saved cities (Laax, Waldkirch ...) never win.
read_sky() {
  awk '
    /"CITY_LOC"/ { if (found) exit; if ($0 ~ /cityId:current/) found = 1; next }
    found && /"CITY_TODAY_TEMP"/ {
      t = $0; sub(/.*: */, "", t); sub(/,.*/, "", t); sub(/[ \t]*$/, "", t); temp = t
    }
    found && /"CITY_TODAY_WEATHER_TEXT"/ {
      s = $0; sub(/.*: *"/, "", s); sub(/".*/, "", s); sub(/[ \t]*$/, "", s); text = s
    }
    END { if (temp != "") print temp, text }
  ' "$DB" 2>/dev/null
}

# The app's wording -> one of snow|rain|fog|clouds|clear, or nothing.
cat_of() {
  case "$1" in
    *[Ss]now*|*[Ss]leet*|*[Hh]ail*)                          echo snow ;;
    *[Rr]ain*|*[Ss]hower*|*[Dd]rizzle*|*[Tt]hunder*|*[Ss]torm*) echo rain ;;
    *[Ff]og*|*[Mm]ist*|*[Hh]aze*)                             echo fog ;;
    *[Cc]loud*|*[Oo]vercast*)                                  echo clouds ;;
    *[Ss]un*|*[Cc]lear*)                                       echo clear ;;
    *)                                                          echo "" ;;
  esac
}

sky="$(read_sky)"
if [ -z "$sky" ]; then
  [ "$DRY" = 1 ] && echo "no reading in the Weather app; dial untouched"
  [ "$DRY" = 0 ] && say "no reading in the Weather app; dial untouched"
  exit 0
fi
temp="${sky%% *}"
text="${sky#* }"
cat="$(cat_of "$text")"
cold="$(awk -v t="$temp" 'BEGIN { print (t <= 0) ? 1 : 0 }' 2>/dev/null)"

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
  echo "sky     : $temp C \"$text\" -> $WISH (fog $FOG)"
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
  say "sky $temp C \"$text\" -> $WISH (fog $FOG)"
else
  say "sky $temp C \"$text\" -> $WISH, already showing it"
fi

# Keep the log small: this runs 96 times a day.
if [ -f "$LOG" ]; then
  tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
fi
exit 0
