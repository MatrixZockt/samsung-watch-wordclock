#!/bin/sh
# Run tools/wxswap-keepalive.sh on a user-level timer, so the watch's weather
# loop comes back by itself after a watch reboot.
#
#   tools/wxswap-timer.sh install   # every 20 s, user-level, no sudo
#   tools/wxswap-timer.sh status
#   tools/wxswap-timer.sh remove
#
# No root is involved anywhere: not on this PC (a --user unit), and not on the
# watch (the loop is an ordinary `owner` process started over sdb). That is the
# point -- this SM-R800 has no root, and nothing on it runs at boot.
#
# The tick is cheap: one `sdb devices`, one `ps` when the watch answers, and no
# output at all when the loop is alive. The 20 s interval is the gap between the
# watch being reachable again and the loop being back.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"   # systemd rejects a WorkingDirectory that is not normalised
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE="$UNIT_DIR/wxswap-keepalive.service"
TIMER="$UNIT_DIR/wxswap-keepalive.timer"

write_units() {
  mkdir -p "$UNIT_DIR"
  cat > "$SERVICE" <<EOF
[Unit]
Description=Restart the Gear S3 word clock weather loop after a watch reboot

[Service]
Type=oneshot
# A first connection after a reboot can wait on the Allow tap and the discovery
# chain; the normal tick exits in well under a second.
TimeoutStartSec=120
WorkingDirectory=$ROOT
ExecStart=/bin/sh "$HERE/wxswap-keepalive.sh"
EOF
  cat > "$TIMER" <<EOF
[Unit]
Description=Check the Gear S3 weather loop every 20 seconds

[Timer]
OnBootSec=20
# OnUnitInactiveSec keeps ticking whether or not this service has ever run in
# this boot (OnUnitActiveSec alone leaves "Trigger: n/a" and never fires).
OnUnitInactiveSec=20
AccuracySec=1s
Unit=wxswap-keepalive.service

[Install]
WantedBy=timers.target
EOF
}

case "${1:-}" in
  install)
    write_units
    systemctl --user daemon-reload
    systemctl --user enable --now wxswap-keepalive.timer
    echo "installed: ${TIMER/#$HOME/~}"
    echo "the loop is restarted within 20 s of the watch becoming reachable again"
    ;;
  status)
    systemctl --user status --no-pager wxswap-keepalive.timer 2>&1 | sed -n '1,8p'
    echo
    sh "$HERE/wxswap-keepalive.sh" --status
    ;;
  remove)
    systemctl --user disable --now wxswap-keepalive.timer 2>/dev/null
    rm -f "$SERVICE" "$TIMER"
    systemctl --user daemon-reload
    echo "removed: the loop is now started only by hand or by tools/season.sh"
    ;;
  *)
    sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
