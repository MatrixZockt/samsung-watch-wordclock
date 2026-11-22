#!/bin/sh
# Keep the engineering page off the watch, for good.
#
#   sh tools/eng-clock-off.sh off      # disable it (survives a reboot)
#   sh tools/eng-clock-off.sh status   # what state is it in
#   sh tools/eng-clock-off.sh on       # undo
#
# The writer is /usr/bin/atd-server, the combination firmware's factory test daemon:
# at every boot it sets db/wms/clocks_set_idle to org.tizen.idle-clock-digital and
# starts that app, whose yellow/blue page is a panel layer that outlives the process.
# Mask the daemon and none of that happens — no page, no provider flip, no boot flash.
#
# Why this can be persisted at all: /etc/systemd/system is a symlink to
# /opt/etc/systemd/system on the rw /opt partition. (The rootfs itself is ro.)
#
# Two other barriers were tried and cut, because a reboot proved they are not what
# holds: revoking the launcher's Smack execute grant for the app (per-package rules
# under /opt/var/security-manager) and closing the app's data dir. Both persist
# across a reboot, and together they were not enough while atd-server still ran —
# the app was launched anyway and flipped the provider. With atd-server masked and
# both of them switched back off, the boot came up clean: atd=0, provider unchanged,
# engineering clock never started, repair timer nothing to do.
set -u
cd "$(dirname "$0")/.."

MODE="${1:-status}"
case "$MODE" in off|on|status) ;; *) echo "usage: $0 [off|on|status]" >&2; exit 2 ;; esac

DEV="$(sh tools/watch-relay.sh)" || { echo "no watch through the phone" >&2; exit 1; }

cat > tmp/eng-off.device.sh <<'INNER'
MODE="$1"
APP=org.tizen.idle-clock-digital
UNITS="atd-server.service atd-server-restart.path atd-server-restart.service"
BAK=/opt/usr/media/wc/units-bak

masked() { [ "$(readlink "/etc/systemd/system/$1" 2>/dev/null)" = "/dev/null" ] && echo yes || echo no; }
show() {
  echo "atd_server=$(ps -ef | grep -c '[a]td-server') engineering_clock=$(ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin")"
  echo "provider=$(vconftool get -f -t string db/wms/clocks_set_idle 2>/dev/null | grep -v Server | sed 's/.*value = //;s/ (.*//' | tail -1)"
}

case "$MODE" in
status)
  for u in $UNITS; do printf '%s=%s ' "$u" "$(masked "$u")"; done; echo
  show
  ;;

off)
  mkdir -p "$BAK" 2>/dev/null
  for u in $UNITS; do
    # remember a real unit file; a mask left from a previous run is not worth keeping
    [ -e "/etc/systemd/system/$u" ] && [ ! -L "/etc/systemd/system/$u" ] && cp -a "/etc/systemd/system/$u" "$BAK/$u" 2>/dev/null
    ln -sf /dev/null "/etc/systemd/system/$u"
  done
  systemctl daemon-reload 2>/dev/null
  rm -f /run/.atd-server-restart
  for p in $(ps -ef | grep '[a]td-server' | awk '{print $2}'); do kill -KILL "$p" 2>/dev/null; done
  sleep 2
  for u in $UNITS; do printf '%s=%s ' "$u" "$(masked "$u")"; done; echo
  show
  echo "prove it across a reboot, not before: sdb shell reboot"
  ;;

on)
  for u in $UNITS; do
    if [ -f "$BAK/$u" ]; then
      rm -f "/etc/systemd/system/$u" && cp -a "$BAK/$u" "/etc/systemd/system/$u" && echo "restored $u"
    else
      rm -f "/etc/systemd/system/$u" && echo "removed mask for $u"
    fi
  done
  systemctl daemon-reload 2>/dev/null
  systemctl start atd-server 2>/dev/null
  sleep 2
  show
  ;;
esac
INNER

timeout 20 sdb -s "$DEV" push tmp/eng-off.device.sh /opt/usr/media/eng-off.sh >/dev/null 2>&1 \
  || { echo "push failed" >&2; exit 1; }
timeout 60 sdb -s "$DEV" shell "sh /opt/usr/media/eng-off.sh $MODE" 2>&1 | tr -d '\r'
