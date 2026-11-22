#!/bin/sh
# Keep the face coming back by itself after a watch reboot.
#
#   tools/watch-repair-timer.sh install   # every 2 minutes, user-level, no sudo
#   tools/watch-repair-timer.sh status
#   tools/watch-repair-timer.sh remove
#
# A user systemd timer runs tools/watch-repair.sh, which does nothing unless the
# phone is plugged into this machine, the watch is reachable, and the face is
# actually missing. That combination is what makes it safe to leave running: it
# never overrides a face you picked, and it cannot touch the watch while the phone
# is unplugged or off.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"   # systemd rejects a WorkingDirectory that is not normalised
UNIT_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
SERVICE="$UNIT_DIR/watch-face-repair.service"
TIMER="$UNIT_DIR/watch-face-repair.timer"

write_units() {
  mkdir -p "$UNIT_DIR"
  cat > "$SERVICE" <<EOF
[Unit]
Description=Repair the Gear S3 word clock face after a watch reboot

[Service]
Type=oneshot
WorkingDirectory=$ROOT
ExecStart=/bin/sh "$HERE/watch-repair.sh"
EOF
  cat > "$TIMER" <<EOF
[Unit]
Description=Check the Gear S3 word clock face every two minutes

[Timer]
OnBootSec=30
# OnUnitInactiveSec keeps ticking whether or not this service has ever run in
# this boot (OnUnitActiveSec alone leaves "Trigger: n/a" and never fires).
OnUnitInactiveSec=120
AccuracySec=15s
Unit=watch-face-repair.service

[Install]
WantedBy=timers.target
EOF
}

case "${1:-}" in
  install)
    write_units
    systemctl --user daemon-reload
    systemctl --user enable --now watch-face-repair.timer
    echo "installed: ${TIMER/#$HOME/~}"
    systemctl --user list-timers watch-face-repair.timer --no-pager 2>/dev/null | head -3
    ;;
  remove)
    systemctl --user disable --now watch-face-repair.timer 2>/dev/null
    rm -f "$SERVICE" "$TIMER"
    systemctl --user daemon-reload
    echo "removed"
    ;;
  status)
    systemctl --user is-enabled watch-face-repair.timer 2>&1
    systemctl --user list-timers watch-face-repair.timer --no-pager 2>/dev/null | head -3
    echo "--- recent repairs ---"
    tail -n 6 "$HERE/../tmp/watch-repair.log" 2>/dev/null || echo "(none)"
    ;;
  *)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    ;;
esac
