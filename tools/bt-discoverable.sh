#!/bin/sh
# Make the watch findable by phones, and check that it stayed that way.
#
#   tools/bt-discoverable.sh          # apply, then report
#   tools/bt-discoverable.sh status   # report only
#
# Why this exists: the 4.0 wearable CAPI can *read* the adapter's visibility
# (bt_adapter_get_visibility) and has no setter, so no app on this watch can turn
# discoverability on. bluez can: `hciconfig hci0 piscan` sets the controller's
# page+inquiry scan, and bluez writes the result into
#
#     /var/lib/bluetooth/<adapter>/settings   ->   Discoverable=true
#
# which it re-applies at boot. That is why this is a one-time fix that survives
# a reboot, where every attempt from the watch's own Settings app could not.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh first" >&2; exit 1; }

APPLY=1
[ "${1:-}" = "status" ] && APPLY=0

if [ "$APPLY" = 1 ]; then
  timeout 20 "$SDB" -s "$DEV" shell 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin; hciconfig hci0 piscan' >/dev/null 2>&1 \
    || echo "warning: hciconfig piscan failed (needs the rooted sdb session)" >&2
fi

timeout 20 "$SDB" -s "$DEV" shell '
  export PATH=/usr/sbin:/usr/bin:/sbin:/bin
  hciconfig hci0 | head -3
  echo "settings:"
  grep -E "Discoverable|Alias" /var/lib/bluetooth/*/settings 2>/dev/null
  echo "framework view (mode 1 = discoverable):"
  /opt/usr/clock-tools/btcl status 2>/dev/null | grep -E "^visible|^name|^address"
' 2>&1 | tr -d '\r'
