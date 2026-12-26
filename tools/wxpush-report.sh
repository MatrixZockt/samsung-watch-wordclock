#!/bin/sh
# How often does the phone really send weather?  (26 Dec check)
#
#   sh tools/wxpush-report.sh            # read the watch over sdb
#   sh tools/wxpush-report.sh <logfile>  # read a local copy of .wxswapd.log
#
# wxd logs one "change: wxswap" line for every phone write to the Samsung
# weather file. This prints those times, the gaps between them, and the phone's
# own update stamps and refresh settings from the Samsung DB. It changes
# nothing.
set -u
cd "$(dirname "$0")/.."

if [ -n "${1:-}" ]; then
  LOG="$1"
  DB="${2:-}"
else
  DEV="$(sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
  if [ -z "$DEV" ]; then
    echo "no watch on sdb"
    exit 1
  fi
  sdb -s "$DEV" shell "cat /opt/usr/media/wc/.wxswapd.log" 2>/dev/null | tr -d '\r' > tmp/wxpush-report.log
  LOG=tmp/wxpush-report.log
  DB=watch
fi

[ -f "$LOG" ] || { echo "no log file: $LOG"; exit 1; }
N="$(grep -c 'change: wxswap' "$LOG" || true)"
if [ "${N:-0}" = 0 ]; then
  echo "phone writes seen: 0 (no 'change: wxswap' lines yet)"
  TIMES=""
else
  TIMES="$(grep 'change: wxswap' "$LOG" | awk '{print $1, $2}')"
  echo "phone writes seen: $N"
  printf '%s\n' "$TIMES" | awk '
    { print "  " $0 }
  '
fi

# Gaps between consecutive writes, in minutes.
if [ "${N:-0}" -ge 2 ]; then
  printf '%s\n' "$TIMES" | awk '
    NR == 1 { split($1 " " $2, t, /[- :]/); prev = mktime(t[1] " " t[2] " " t[3] " " t[4] " " t[5] " 0"); next }
    {
      split($1 " " $2, t, /[- :]/)
      cur = mktime(t[1] " " t[2] " " t[3] " " t[4] " " t[5] " 0")
      d = (cur - prev) / 60
      sum += d; n++; if (min == "" || d < min) min = d; if (d > max) max = d
      printf "  gap: %.0f min\n", d
      prev = cur
    }
    END {
      if (n > 0) printf "average gap: %.0f min (min %.0f, max %.0f)\n", sum / n, min, max
    }'
fi

echo "note: manual touches of the weather file also log a change; real phone writes come from Samsung's sync."
if [ "$DB" = watch ]; then
  DEV="$(sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
  echo "--- Samsung weather DB ---"
  sdb -s "$DEV" shell "grep -n 'SETTING_AUTO_REFRESH_TIME\|SETTING_LOCATION_ON\|SETTING_AUTO_REF_NEXT_TIME\|SETTING_GEAR_WEATHER_MODE' /opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt | head -5; echo; grep 'CITY_TODAY_DATE' /opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt | head -2; echo; stat -c 'DB last written: %y' /opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt" 2>/dev/null | tr -d '\r'
fi
