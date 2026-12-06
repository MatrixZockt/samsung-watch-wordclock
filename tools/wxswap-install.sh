#!/bin/sh
# Install the on-watch weather swapper and its timer.
#
#   tools/wxswap-install.sh
#
# What it does, and why it is a timer on the watch rather than anything on this
# PC: the watch suspends when its screen goes dark, and a suspended watch answers
# no sdb at all, so a PC-side push only lands in the short windows when someone
# is looking at the wrist. The swap itself is a handful of local file copies, so
# it belongs on the device, where it needs no network, no PC and no session.
#
# / will not take new files (dm-verity, mounted ro), but /etc/systemd/system is
# a symlink to /opt/etc/systemd/system on the writable /opt partition, so a unit
# and its timer survive a reboot.
#
# Idempotent: rerunning this replaces the script and the two units, reloads
# systemd, and leaves the timer enabled and active.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "${DEV:-}" ] || { echo "no watch on sdb: wake it, tap Allow, then rerun" >&2; exit 1; }

ART=/opt/usr/media/wc
w() { timeout 60 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }

[ -f tools/wxswap.sh ] || { echo "tools/wxswap.sh is missing" >&2; exit 1; }
"$SDB" -s "$DEV" push tools/wxswap.sh "$ART/wxswap.sh" >/dev/null 2>&1 \
  || { echo "push of wxswap.sh failed" >&2; exit 1; }
w "chmod 755 $ART/wxswap.sh"

# The units. Type=oneshot, and the timer is monotonic (OnUnitInactiveSec) so a
# missed run -- the watch was busy, or booted late -- does not pile up.
w "cat > /etc/systemd/system/wxswap.service <<'EOF'
[Unit]
Description=Match the word clock strip to the watch's own Weather app

[Service]
Type=oneshot
ExecStart=/bin/sh $ART/wxswap.sh
EOF"

w "cat > /etc/systemd/system/wxswap.timer <<'EOF'
[Unit]
Description=Check the word clock's weather every 15 minutes, on the watch

[Timer]
OnBootSec=3min
OnUnitInactiveSec=15min
AccuracySec=30s
Unit=wxswap.service

[Install]
WantedBy=timers.target
EOF"

w "systemctl daemon-reload"
w "systemctl enable wxswap.timer" >/dev/null
w "systemctl start wxswap.timer"

echo "== timer state:"
w "systemctl is-enabled wxswap.timer; systemctl is-active wxswap.timer; systemctl list-timers wxswap.timer --no-pager | head -3"
echo "== one run now:"
w "systemctl start wxswap.service; sleep 1; tail -2 $ART/.wxswap.log 2>/dev/null"
