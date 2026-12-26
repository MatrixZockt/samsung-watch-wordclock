#!/bin/sh
# Install (or repair) the on-watch weather loop.
#
#   tools/wxswap-install.sh
#
# The watch decides its own weather: wxswap.sh reads the watch's own Weather app
# and rewrites the live strip frames, so nothing on this PC has to be awake for
# the dial to follow the sky -- which matters, because a suspended watch answers
# no sdb at all.
#
# The loop runs from a systemd unit under an allowed-but-unused unit name, chosen
# on the device and recorded in /opt/usr/media/wc/.unit. Any other name is
# accepted by `enable`/`start` and then never executed by this firmware; that is
# the whole bug this replaces. The device half is wxswap-install.device.sh; see
# docs/AGENT-PLAYBOOK.md, "the allow-list nobody mentions".
#
# Idempotent: rerunning replaces the scripts, restarts the unit, runs one swap and
# prints the log, so "installed" and "working" are the same sentence.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "${DEV:-}" ] || { echo "no watch on sdb: wake it, tap Allow, then rerun" >&2; exit 1; }

ART=/opt/usr/media/wc
# The device installer waits ~3 s per allowed name it tries, and on a watch where
# several are refused that is more than a minute of work.
w() { timeout 240 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }

# The unit lives under /opt and systemd reads it as root, so the install needs
# root: without it every write is refused and the install would "pass" doing
# nothing.
if [ "$(w 'id -u')" != 0 ]; then
  "$SDB" -s "$DEV" root on >/dev/null 2>&1 || true
  sleep 1
fi
[ "$(w 'id -u')" = 0 ] || { echo "no root shell on the watch (sdb root on was refused)" >&2; exit 1; }

w "mkdir -p $ART $ART/bin" >/dev/null
for f in wxswap.sh wxswapd.sh wxswap-install.device.sh; do
  "$SDB" -s "$DEV" push "tools/$f" "$ART/$f" >/dev/null 2>&1 \
    || { echo "push of $f failed" >&2; exit 1; }
  w "chmod 755 $ART/$f" >/dev/null
done
if [ -f tools/bin/wxd ]; then
  "$SDB" -s "$DEV" push tools/bin/wxd "$ART/bin/wxd" >/dev/null 2>&1 \
    || { echo "push of bin/wxd failed" >&2; exit 1; }
  w "chmod 755 $ART/bin/wxd" >/dev/null
fi

w "sh $ART/wxswap-install.device.sh"
