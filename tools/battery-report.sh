#!/bin/sh
# Sample the watch's discharge current, so a settings change can be judged
# instead of guessed.
#
#   tools/battery-report.sh              # 2 minutes, one sample every 5 s
#   tools/battery-report.sh 600 10       # 10 minutes, one sample every 10 s
#
# Run it once, change one thing on the watch, run it again in the same state
# (screen off, on the wrist or off it — but the same). The mean milliamps are
# the number to compare.
#
# Only reads sysfs, so it works over plain sdb as the owner user, with no root
# and no relay. battery/current_now is negative while discharging, which is
# reported here as a positive number.
#
# The projection uses the SM-R800's 472 mAh cell; percent-per-hour, when the
# window is long enough for the integer capacity to move at all, is the more
# trustworthy of the two.
set -u
cd "$(dirname "$0")/.."

DURATION="${1:-120}"
INTERVAL="${2:-5}"
DESIGN_MAH=472

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch: run tools/watch-connect.sh first" >&2; exit 1; }

read_sys() {
  timeout 12 "$SDB" -s "$DEV" shell \
    'cat /sys/class/power_supply/battery/current_now /sys/class/power_supply/battery/capacity /sys/class/power_supply/battery/status 2>/dev/null' \
    2>/dev/null | tr -d '\r' | tr '\n' ' '
}

echo "device $DEV — $DURATION s window, a sample every $INTERVAL s"
echo

n=0; sum=0; min=""; max=""; cap_first=""; cap_last=""; charging=0; failed=0
elapsed=0
while [ "$elapsed" -lt "$DURATION" ]; do
  set -- $(read_sys)
  cur="${1:-}"; cap="${2:-}"; stat="${3:-}"
  if [ -z "$cur" ]; then
    failed=$((failed + 1))
  else
    ma=$(( cur < 0 ? -cur : cur ))
    n=$((n + 1)); sum=$((sum + ma))
    [ -z "$min" ] || [ "$ma" -lt "$min" ] && min=$ma
    [ -z "$max" ] || [ "$ma" -gt "$max" ] && max=$ma
    [ -z "$cap_first" ] && cap_first=$cap
    cap_last=$cap
    case "$stat" in *Charging*) charging=$((charging + 1)) ;; esac
    printf '  %3d s  %4s mA  %3s%%  %s\n' "$elapsed" "$ma" "$cap" "$stat"
  fi
  sleep "$INTERVAL"
  elapsed=$((elapsed + INTERVAL))
done

echo
[ "$failed" -gt 0 ] && echo "($failed samples timed out and were skipped)"
[ "$n" -gt 0 ] || { echo "no readings — is sdb still connected?" >&2; exit 1; }

mean=$(awk -v s="$sum" -v n="$n" 'BEGIN { printf "%.1f", s / n }')
echo "samples      $n"
echo "mean         $mean mA"
echo "range        $min — $max mA"

if [ "$charging" -gt 0 ]; then
  echo
  echo "the watch was on a charger for $charging of $n samples — a drain figure"
  echo "from this window is meaningless; rerun it off the charger"
  exit 0
fi

echo "projected    $(awk -v m="$mean" -v c="$DESIGN_MAH" \
  'BEGIN { if (m <= 0) { print "n/a"; exit } printf "%.1f h at this rate (%.1f %%/h)", c / m, 100 * m / c }')"

if [ -n "$cap_first" ] && [ "$cap_last" -lt "$cap_first" ]; then
  pct=$((cap_first - cap_last))
  echo "measured     $pct% over $((DURATION / 60)) min = $(awk \
    -v p="$pct" -v t="$DURATION" 'BEGIN { printf "%.1f", p * 3600 / t }')%/h"
fi
