#!/bin/sh
# Get an sdb session to the watch, borrowed through the phone.
#
# Prints the sdb device id on success and exits 0; exits 1 when the watch is not
# reachable. Shared by watch-restore.sh and watch-repair.sh so the relay lives in
# exactly one place.
#
# Why a relay: the watch only has Wi-Fi and normally sits on the phone's hotspot,
# which this PC is not joined to. Rather than yanking wlan0 off its network, this
# goes adb forward -> phone loopback -> nc -> watch:26101.
set -u
cd "$(dirname "$0")/.."

ADB="${ADB:-$(command -v adb 2>/dev/null || echo "$HOME/Android/Sdk/platform-tools/adb")}"
# Host side; 26101 is sometimes taken by a stale forward. Named HOST_PORT, not
# PORT: PORT is commonly exported as 0 by dev tooling and then wins the default.
HOST_PORT="${WC_RELAY_PORT:-26102}"
SDB_PORT=26101

PHONE="$(timeout 15 "$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')"
[ -n "$PHONE" ] || { echo "no phone on adb" >&2; exit 1; }
# Every call is bounded: an sdb/adb call against a watch that is mid-reboot can
# block for minutes, and one blocked call used to hold the repair lock that long.
a() { timeout 12 "$ADB" -s "$PHONE" "$@"; }

# A session that is already authorised is worth more than a fresh one: reconnecting
# throws it away and the watch may then demand a new Allow tap.
# Root, not merely reachable. The transport reconnects to the same forward after a
# watch reboot, so an existing session looks healthy while `sdb root on` has been
# lost with the reboot — and then every vconftool/vconf write fails with
# "Permission denied" and the repair quietly does nothing. Check it, don't assume.
as_root() { [ "$(timeout 8 sdb -s "$1" shell 'id -u' 2>/dev/null | tr -d '\r') " = "0 " ]; }

DEV="$(timeout 10 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
if [ -n "$DEV" ] && timeout 8 sdb -s "$DEV" shell true >/dev/null 2>&1; then
  if as_root "$DEV"; then
    echo "$DEV"; exit 0
  fi
  timeout 10 sdb -s "$DEV" root on >/dev/null 2>&1
  sleep 1
  as_root "$DEV" && { echo "$DEV"; exit 0; }
fi

# The watch is a hotspot client, so it is in the phone's neighbour table.
WATCH_IP="$(a shell ip neigh 2>/dev/null | tr -d '\r' \
            | awk '$1 ~ /^10\./ && /swlan|ap0/ {print $1}' \
            | while read -r ip; do
                if a shell "nc -z -w 2 $ip $SDB_PORT" >/dev/null 2>&1; then echo "$ip"; break; fi
              done)"
[ -n "$WATCH_IP" ] || { echo "watch not on the phone's hotspot" >&2; exit 1; }

a shell "pkill -f 'nc -L -p $SDB_PORT' 2>/dev/null; true" >/dev/null 2>&1
a shell "nohup nc -L -p $SDB_PORT -s 127.0.0.1 nc -n $WATCH_IP $SDB_PORT >/dev/null 2>&1 &" >/dev/null
sleep 1
# sdb creates its own forwards on the same phone, and theirs and ours interfere;
# after a watch reboot adb also keeps the dead one, so clear them before adding.
a forward --remove-all >/dev/null 2>&1
a forward "tcp:$HOST_PORT" "tcp:$SDB_PORT" >/dev/null
timeout 10 sdb kill-server >/dev/null 2>&1
sleep 1

# A stale sdb server keeps the old relay's socket and answers "offline" even
# though the new relay is healthy, and after a watch reboot the first few attempts
# can still find it half-initialised. So: retry, and restart the server once in
# the middle rather than giving up on the first answer.
DEV=""
try=1
while [ "$try" -le 5 ] && [ -z "$DEV" ]; do
  [ "$try" -eq 3 ] && timeout 10 sdb kill-server >/dev/null 2>&1 && sleep 2
  timeout 15 sdb connect "127.0.0.1:$HOST_PORT" >/dev/null 2>&1
  sleep 3
  DEV="$(timeout 10 sdb devices 2>/dev/null | awk -v d="127.0.0.1:$HOST_PORT" '$1 == d && $2 == "device" {print $1; exit}')"
  [ -n "$DEV" ] || { [ "$try" -ge 3 ] && { timeout 10 sdb disconnect "127.0.0.1:$HOST_PORT" >/dev/null 2>&1; a shell "pkill -f 'nc -L -p $SDB_PORT' 2>/dev/null; true" >/dev/null 2>&1; a shell "nohup nc -L -p $SDB_PORT -s 127.0.0.1 nc -n $WATCH_IP $SDB_PORT >/dev/null 2>&1 &" >/dev/null 2>&1; sleep 1; }; }
  try=$((try + 1))
done
[ -n "$DEV" ] || { echo "sdb could not get a session through the relay" >&2; exit 1; }
timeout 10 sdb -s "$DEV" root on >/dev/null 2>&1
sleep 1
as_root "$DEV" || { echo "watch reachable but sdb root is not available" >&2; exit 1; }
echo "$DEV"
