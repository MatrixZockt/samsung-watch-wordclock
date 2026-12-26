#!/bin/sh
# Start the on-watch weather trigger.
#
#   sh wxswapd.sh
#
# wxswapd.sh is now only a launcher: the real work is tools/wxd.c (built into
# tools/bin/wxd and installed as $ART/bin/wxd). wxd blocks on the kernel's
# file-change watch of the phone-fed Samsung weather file, so it wakes only when
# the phone writes (or replaces) that file, runs wxswap.sh at once, and has one
# slow safety pass every hour. It sleeps with no periodic wakeups.
#
# The old 60 s stat loop was removed (26 Dec): it kept the CPU awake every
# minute for no need. Keep this wrapper because every start path (the unit on
# 5.5, tools/season.sh, tools/wxswap-keepalive.sh) runs `sh wxswapd.sh`.
ART="${ART:-/opt/usr/media/wc}"
DB="${DB:-/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt}"
LOG="$ART/.wxswapd.log"

if [ ! -x "$ART/bin/wxd" ]; then
  printf '%s %s\n' "$(date '+%F %T')" "wxd missing at $ART/bin/wxd; cannot start" >> "$LOG" 2>/dev/null
  exit 1
fi
exec "$ART/bin/wxd" "$DB"
