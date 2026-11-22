#!/bin/sh
# One command after a reboot: reconnect to the watch through the phone and put
# the word clock face back.
#
# Why this exists: the watch's root filesystem is mounted read-only and cannot be
# remounted (`mount -o remount,rw /` -> "is write-protected"), so there is nowhere
# to install a boot hook. Every reboot therefore drops the art bind-mount and the
# face XML in the data dir, and the watch falls back to the stock u6 dial. Files
# under /opt survive, so re-applying is all that is needed.
#
#   tools/watch-restore.sh
#
# The watch only has Wi-Fi and usually sits on the phone's hotspot, which this PC
# is not on. Rather than yanking wlan0 off its network, this borrows the phone as
# a relay: adb forward -> phone loopback -> nc -> watch:26101.
set -e
cd "$(dirname "$0")/.."

ADB="${ADB:-$(command -v adb 2>/dev/null || echo "$HOME/Android/Sdk/platform-tools/adb")}"
PORT=26102          # 26101 is sometimes already taken by a stale forward
SDB_PORT=26101

PHONE="$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
[ -n "$PHONE" ] || { echo "no phone on adb: plug the phone in (USB) and retry" >&2; exit 1; }
a() { "$ADB" -s "$PHONE" "$@"; }

# 1. The watch is a hotspot client, so it is in the phone's neighbour table.
WATCH_IP="$(a shell ip neigh 2>/dev/null | tr -d '\r' | awk '$1 ~ /^10\./ && /swlan|ap0/ {print $1}' \
            | while read -r ip; do
                if a shell "nc -z -w 2 $ip $SDB_PORT" >/dev/null 2>&1; then echo "$ip"; break; fi
              done)"
[ -n "$WATCH_IP" ] || { echo "watch not found on the phone's hotspot — is it on and joined?" >&2; exit 1; }
echo "watch ip (via phone): $WATCH_IP"

# 2. Relay: phone loopback:PORT  ->  watch:SDB_PORT, one child per connection.
a shell "pkill -f 'nc -L -p $SDB_PORT' 2>/dev/null; true" || true
a shell "nohup nc -L -p $SDB_PORT -s 127.0.0.1 nc -n $WATCH_IP $SDB_PORT >/dev/null 2>&1 &" >/dev/null
sleep 1
a forward "tcp:$PORT" "tcp:$SDB_PORT" >/dev/null

# 3. sdb over the relay.
sdb connect "127.0.0.1:$PORT" 2>&1 | tail -1
sdb root on >/dev/null 2>&1 || true
sdb devices | grep -q "127.0.0.1:$PORT[[:space:]]*device" \
  || { echo "sdb could not get a session through the relay" >&2; exit 1; }

# 4. Re-apply. This is the documented installer: art bind, face XML, selection,
#    engineering-overlay suppression, reload.
sh tools/watch-apply.sh

echo
echo "watch: $(sdb shell 'cat /sys/class/backlight/*/brightness') brightness, loader $(sdb shell 'pidof watchface-loader')"
