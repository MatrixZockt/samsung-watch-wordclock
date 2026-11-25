#!/bin/sh
# Bring the watch's Bluetooth power chain back, and prove each step.
#
#   tools/bt-power.sh          # repair, then report
#   tools/bt-power.sh status   # report only
#
# Why this exists: the chain is four pieces, each of which can be left broken by
# something else, and a broken one looks exactly like a broken app:
#
#   1. rfkill          bcm43xx Bluetooth soft-blocked -> no hci0 at all
#   2. hci attach      /usr/etc/bluetooth/bt-dev-start.sh (rfkill unblock, setbd,
#                      btattach) is a systemd oneshot with RemainAfterExit=yes, so
#                      after a failed boot it never runs again on its own
#   3. bluetoothd      the bluez daemon; nothing on this firmware starts it
#                      separately, it appears when bt-service powers the adapter
#   4. bt-service      reads `db/bluetooth/status` from vconf AT STARTUP and
#                      EXITS IMMEDIATELY (status 0) when it reads "not enabled"
#
# The trap that costs the most time: `db/bluetooth/status` must be an **Int32**
# 1. Stored as a Boolean true or as the string "1" bt-service reads it as
# "Enable requested(False)", unregisters its vconf handler and exits, leaving the
# radio blocked, no adapter and no bluetoothd -- with every app reporting
# BLUETOOTH off and no error anywhere. `hciconfig hci0 reset` is one way to end
# up here; so is a boot that ran bt-dev-start.sh while the radio was blocked.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh first" >&2; exit 1; }

REPORT='
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/opt/usr/bin
echo "status key: $(vconftool get db/bluetooth/status 2>&1)"
echo "rfkill:     $(/usr/sbin/rfkill list 2>/dev/null | sed -n "/bcm43xx/,+2p" | tr "\n" " ")"
echo "hci0:       $(hciconfig hci0 2>/dev/null | sed -n 3p | tr -d " \t")"
echo "bluetoothd: $(pidof bluetoothd)"
echo "bt-service: $(pidof bt-service)"
'

if [ "${1:-}" != "status" ]; then
  # 1-4 in order, built by hand rather than by restarting the systemd oneshot:
  # `systemctl restart bluetooth-hci-device.service` also runs its ExecStop
  # (/usr/etc/bluetooth/bt-dev-end.sh), which SOFT-BLOCKS the radio again, and
  # then bt-service finds no adapter, exits and writes status=0. Running the same
  # steps directly leaves every step standing.
  timeout 60 "$SDB" -s "$DEV" shell '
    export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/opt/usr/bin
    /usr/sbin/rfkill unblock bluetooth
    if ! hciconfig hci0 >/dev/null 2>&1; then
      nohup /usr/bin/btattach -B /dev/ttySAC5 -P bcm >/tmp/btattach.log 2>&1 &
      sleep 4
    fi
    hciconfig hci0 up 2>/dev/null
    if [ -z "$(pidof bluetoothd)" ]; then
      nohup /usr/libexec/bluetooth/bluetoothd -d -C >/tmp/bluetoothd.log 2>&1 &
      sleep 2
    fi
    vconftool set -t int db/bluetooth/status 1 -f
    systemctl start bluetooth-frwk.service
    sleep 5
    hciconfig hci0 piscan 2>/dev/null
  ' >/dev/null 2>&1 || true
fi

timeout 30 "$SDB" -s "$DEV" shell "$REPORT" 2>&1 | tr -d '\r'
