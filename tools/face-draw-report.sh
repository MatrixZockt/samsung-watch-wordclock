#!/bin/sh
# Sample what the watch spends with the panel ON and the watch face on screen --
# the only state in which the petals animate, and so the state a frame-rate
# change is about.
#
#   tools/face-draw-report.sh              # 2 minutes, a sample every 2 s
#   tools/face-draw-report.sh 300 5        # 5 minutes
#
# Two numbers per window:
#
#   mA        pack current from battery/current_now. On this hardware that file
#             is MILLIamps, not microamps: two pegged cores move it from -37 to
#             -77, i.e. ~20 mA per core. It also quantises to ~1 mA and drifts
#             in 10 mA steps as the fuel gauge updates, so read the mean of a
#             window, never a single sample.
#   busy      CPU busy as a share of one core, from the per-CPU lines of
#             /proc/stat. Per-process ticks are NOT available: /proc is mounted
#             so that only our own processes and the kernel threads are visible,
#             which is why pidof/ps show nothing and why this sums the whole
#             (2-core) machine instead. The per-CPU lines are used because the
#             aggregate "cpu" line is not monotonic on this kernel -- it drops
#             by ~180k ticks periodically, which makes its deltas meaningless.
#
# Compare two windows taken in the same conditions: same face, same brightness,
# panel lit for all of both. Set Settings -> Display -> Screen timeout as long as
# it goes and start while the screen is awake. The watch also drops Wi-Fi when it
# sleeps, which kills the sdb session mid-run -- a short "target not found" is
# the watch asleep, not a dead sampler.
set -u
cd "$(dirname "$0")/.."

DURATION="${1:-120}"
INTERVAL="${2:-2}"

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$(timeout 15 "$SDB" devices 2>/dev/null \
       | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch: run tools/watch-connect.sh first" >&2; exit 1; }

# One sdb call for the whole window: a call per sample makes a dropped session
# look like a failed sample.
read_window() {
  timeout $((DURATION + 90)) "$SDB" -s "$DEV" shell "
    t=0
    while [ \$t -lt $DURATION ]; do
      ma=\$(cat /sys/class/power_supply/battery/current_now 2>/dev/null)
      cap=\$(cat /sys/class/power_supply/battery/capacity 2>/dev/null)
      bl=\$(cat /sys/class/backlight/*/brightness 2>/dev/null | head -1)
      [ -n \"\$bl\" ] || bl=0
      line=\"\"
      for c in cpu0 cpu1 cpu2 cpu3; do
        set -- \$(grep \"^\$c \" /proc/stat 2>/dev/null)
        [ -n \"\${2:-}\" ] || continue
        b=\$(( \$2 + \$3 + \$4 + \$7 + \$8 + \$9 ))
        a=\$(( \$2 + \$3 + \$4 + \$5 + \$6 + \$7 + \$8 + \$9 ))
        line=\"\$line \$b:\$a\"
      done
      echo \"\$t \$ma \$cap \$bl\$line\"
      sleep $INTERVAL
      t=\$((t + $INTERVAL))
    done
  " 2>&1 | tr -d '\r'
}

echo "device $DEV — $DURATION s window, a sample every $INTERVAL s"
echo "          face on screen, panel lit, watch off the charger"
echo
raw="$(read_window)"
if [ -z "$raw" ]; then
  echo "no samples — is sdb still connected?" >&2
  exit 1
fi

printf '%s\n' "$raw" | awk -v tick=100 '
  # fields: t ma cap bl  then "busy:total" per visible cpu
  {
    t[NR] = $1; ma[NR] = $2; cap[NR] = $3; bl[NR] = $4
    n = NR
    for (i = 5; i <= NF; i++) {
      split($i, p, ":")
      b[NR, i - 4] = p[1]; a[NR, i - 4] = p[2]
    }
    ncpu = NF - 4
  }
  END {
    bad = 0; lit = 0; msum = 0; mn = 0; mnv = 1e9; mxv = -1e9
    busy_ticks = 0; total_ticks = 0
    for (r = 2; r <= n; r++) {
      if (bl[r] > 0) lit++
      else bad++
      dt = t[r] - t[r - 1]
      if (dt <= 0) continue
      for (c = 1; c <= ncpu; c++) {
        if (a[r, c] == "" || a[r - 1, c] == "") continue   # cpu was offline
        da = a[r, c] - a[r - 1, c]; db = b[r, c] - b[r - 1, c]
        if (da <= 0) continue                              # counter reset
        busy_ticks += db; total_ticks += da
      }
    }
    for (r = 1; r <= n; r++) {
      if (ma[r] == "") continue
      v = ma[r] < 0 ? -ma[r] : ma[r]
      msum += v; mn++
      if (v < mnv) mnv = v
      if (v > mxv) mxv = v
      printf "  %4d s  %5d mA  %3s%%  %s\n", t[r], v, cap[r], (bl[r] > 0 ? "lit" : "dark")
    }
    printf "\n"
    printf "samples      %d (%d with the panel lit)\n", n, lit
    if (mn) printf "mean         %.1f mA  (%d — %d mA over the window)\n", msum / mn, mnv, mxv
    if (total_ticks > 0)
      printf "cpu busy     %.1f%% of one core (%d of %d ticks over %d s)\n", \
             100 * busy_ticks / total_ticks, busy_ticks, total_ticks, t[n]
    if (bad) printf "note         %d samples had the panel dark\n", bad
  }
'
