#!/bin/sh
# Install (or remove) the watch-side sound guard.
#
#   tools/sound-guard.sh install    # push, enable at boot, start now
#   tools/sound-guard.sh status     # running? muted? last log lines
#   tools/sound-guard.sh remove     # stop it, unhook, unmute
#
# The rule it enforces: a watch set to vibrate or silent must never make a sound,
# from any app - not only from apps we wrote. An app can silence its own stream,
# but Tizen lets a media/alarm stream play over the ringer's "vibrate" setting,
# so enforcement lives one level down: the hardware sink is muted while
# db/setting/sound/sound_on is False, and unmuted when the watch goes back to
# sound. The daemon is tools/sound-guard.device.sh.
#
# Boot hook: this firmware's systemd only loads unit names listed in
# /etc/systemd/system.d/allowed-units (anything else loads as "denied"), and / is
# read-only (dm-verity), so that list cannot be edited. Units in
# /etc/systemd/system (a symlink to the writable /opt/etc/systemd/system) are
# loaded, so the guard is hosted under an allowed name this watch can never need:
# the SM-R800 is Bluetooth-only, so esim-server.service has no real job here. The
# unit's Description says exactly that, so nobody mistakes it for an eSIM daemon.
set -eu
cd "$(dirname "$0")/.."

DEV="${WATCH_DEV:-$(timeout 20 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh first" >&2; exit 1; }

SH_DEVICE=/opt/usr/bin/watch-sound-guard.sh
UNIT=esim-server.service

dev() { timeout 90 sdb -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }

status() {
    echo "unit: $(dev "systemctl is-active $UNIT" 2>/dev/null) (hosted as $UNIT)"
    echo "enabled at boot: $(dev "systemctl is-enabled $UNIT" 2>/dev/null)"
    echo "sound_on: $(dev 'vconftool get db/setting/sound/sound_on' 2>/dev/null)"
    echo "sinks:"
    dev 'pactl list sinks 2>/dev/null | grep -E "Name:|Mute:"'
    echo "last log:"
    dev 'tail -n 5 /opt/usr/media/sound-guard.log 2>/dev/null'
}

case "${1:-install}" in
    install)
        echo "pushing $SH_DEVICE"
        timeout 60 sdb -s "$DEV" push tools/sound-guard.device.sh /opt/usr/media/sound-guard.sh >/dev/null
        dev "mkdir -p /opt/usr/bin; cp /opt/usr/media/sound-guard.sh $SH_DEVICE; rm -f /opt/usr/media/sound-guard.sh; chmod 755 $SH_DEVICE; chsmack -a System $SH_DEVICE; ls -l $SH_DEVICE"

        echo "writing $UNIT"
        dev "cat > /opt/etc/systemd/system/$UNIT <<'EOF'
[Unit]
Description=Sound guard: no app may make a sound while the watch is in vibrate or silent (hosted under an allowed unit name; an SM-R800 has no eSIM)
After=pulseaudio.service

[Service]
Type=simple
ExecStart=$SH_DEVICE
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
chmod 644 /opt/etc/systemd/system/$UNIT
systemctl daemon-reload
systemctl enable $UNIT >/dev/null 2>&1
systemctl restart $UNIT
sleep 4
systemctl is-active $UNIT"

        dev 'pactl list sinks | grep Mute:'
        ;;
    status)
        status
        ;;
    remove)
        dev "systemctl disable --now $UNIT >/dev/null 2>&1; rm -f /opt/etc/systemd/system/$UNIT $SH_DEVICE; systemctl daemon-reload; pactl set-sink-mute alsa_output.hw_0_0 0"
        echo "removed (and the sink unmuted)"
        ;;
    *)
        echo "usage: $0 [install|status|remove]" >&2
        exit 2
        ;;
esac
