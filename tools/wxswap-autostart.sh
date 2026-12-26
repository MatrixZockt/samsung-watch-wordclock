#!/bin/sh
# Make wxd start by itself at watch boot, with no PC and no root.
#
#   tools/wxswap-autostart.sh            # push files, install, enable, start now
#   tools/wxswap-autostart.sh --status   # enabled? running? last log lines
#   tools/wxswap-autostart.sh --remove   # disable + delete the service
#
# Needs only sdb access as owner (sdb connect <watch-ip>:26101 + Allow). This
# pushes wxswap.sh, wxswapd.sh, bin/wxd and ca-bundle.pem to /opt/usr/media/wc,
# then installs the user unit in ~/.config/systemd/user/.
#
# Why this works on retail Tizen 5.5:
#
# The watch runs a systemd user manager for the owner account (user@5001) from
# boot, and it reads service files from the owner's home directory. That folder
# is on /opt (rw) and owned by owner, so no signature check and no root are
# needed. The unit simply runs /opt/usr/media/wc/wxswapd.sh as owner at boot and
# restarts it if it dies. Nothing here depends on the PC after install.
#
# This replaces the old PC keepalive-timer approach for reboots.
set -u
cd "$(dirname "$0")/.."

ART=/opt/usr/media/wc
UNIT=wxd.service
SDB="$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")"

DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch on sdb. Run: sdb connect <watch-ip>:26101 (tap Allow on the watch), then rerun." >&2; exit 1; }

w() { timeout 30 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }
push_if_changed() {
  local_path="$1"; dev_path="$2"; mode="${3:-644}"
  [ -f "$local_path" ] || return 0
  fname="${local_path##*/}"
  L="$(md5sum "$local_path" 2>/dev/null | awk '{print $1}')"
  R="$(w "md5sum $dev_path 2>/dev/null" | awk '{print $1}')"
  if [ "$L" != "$R" ]; then
    "$SDB" -s "$DEV" push "$local_path" "$dev_path" >/dev/null 2>&1 || {
      echo "push of $fname failed" >&2; exit 1; }
    w "chmod $mode $dev_path" >/dev/null
  fi
}
# Every systemctl --user call needs the owner runtime bus address.
usrctl() {
  w "export XDG_RUNTIME_DIR=/run/user/\$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus; $1"
}

case "${1:-install}" in
  install|"")
    w "mkdir -p $ART $ART/bin" >/dev/null
    push_if_changed tools/wxswap.sh "$ART/wxswap.sh" 755
    push_if_changed tools/wxswapd.sh "$ART/wxswapd.sh" 755
    push_if_changed tools/bin/wxd "$ART/bin/wxd" 755
    push_if_changed watch-apps/weather/res/ca-bundle.pem "$ART/ca-bundle.pem" 644
    if [ "$(w "test -x $ART/bin/wxd && echo yes")" != "yes" ]; then
      echo "wxd is not on the watch yet at $ART/bin/wxd" >&2
      exit 1
    fi
    mkdir -p tmp
    cat > tmp/wxd.service <<'EOF'
[Unit]
Description=Watch weather sky updater (wxd)
After=wait-mount@opt-usr.service

[Service]
Type=simple
Environment=ART=/opt/usr/media/wc
Environment=DB=/opt/usr/apps/.shared/com.samsung.weather/data/db/.json.txt
ExecStart=/bin/sh /opt/usr/media/wc/wxswapd.sh
Restart=always
RestartSec=10

[Install]
WantedBy=default.target
EOF
    timeout 30 "$SDB" -s "$DEV" push tmp/wxd.service "$ART/wxd.service" >/dev/null 2>&1 || {
      echo "push failed" >&2; exit 1; }
    OUT="$(w "mkdir -p ~/.config/systemd/user && cp $ART/wxd.service ~/.config/systemd/user/$UNIT && export XDG_RUNTIME_DIR=/run/user/\$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/\$(id -u)/bus; systemctl --user daemon-reload && systemctl --user enable $UNIT && systemctl --user restart $UNIT; echo rc=\$?")"
    printf '%s\n' "$OUT"
    case "$OUT" in
      *rc=0*) : ;;
      *) echo "service install failed" >&2; exit 1 ;;
    esac
    ;;
  --status)
    usrctl "systemctl --user is-enabled $UNIT; systemctl --user is-active $UNIT; systemctl --user show $UNIT -p MainPID"
    echo "pid file: $(w "cat $ART/.wxswapd.pid 2>/dev/null")"
    echo "log:"
    w "tail -n 6 $ART/.wxswapd.log 2>/dev/null"
    ;;
  --remove)
    usrctl "systemctl --user disable --now $UNIT >/dev/null 2>&1; rm -f ~/.config/systemd/user/$UNIT; systemctl --user daemon-reload; echo removed"
    ;;
  -h|--help)
    awk 'NR>1 && /^#/ {sub(/^# ?/,""); print; next} NR>1 {exit}' "$0"
    ;;
  *)
    echo "usage: $0 [install|--status|--remove]" >&2
    exit 2
    ;;
esac
