#!/bin/sh
# Stop the engineering idle clock from ever drawing its yellow/blue page.
#
#   sh tools/eng-clock-off.sh off      # disable it (persists across a reboot)
#   sh tools/eng-clock-off.sh status   # what state is it in
#   sh tools/eng-clock-off.sh on       # put it back exactly as it was
#
# How the page gets on screen at all: w-home asks for the idle clock, the launcher
# executes /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital, and the
# app paints the page. The launcher's right to execute that binary is a Smack rule
# ("System User::Pkg::org.tizen.idle-clock-digital::RO rwxat-"), and the rules are
# kept as per-package files under /opt/var/security-manager/rules/ — which is
# writable and survives a reboot, unlike anything under /.
#
# So: drop the x from those grants. The app cannot be executed, so it cannot start
# and cannot paint; nothing is ever drawn, which is also why there is no leftover
# layer to clear. The bind and the provider flip stay as a belt-and-braces for a
# live session, but they are no longer what makes this hold.
#
# Reversible: the original rule files are kept in /opt/usr/media/wc/rules-bak and
# `on` copies them back and re-grants the access live.
set -u
cd "$(dirname "$0")/.."

MODE="${1:-status}"
case "$MODE" in off|on|status) ;; *) echo "usage: $0 [off|on|status]" >&2; exit 2 ;; esac

DEV="$(sh tools/watch-relay.sh)" || { echo "no watch through the phone" >&2; exit 1; }

cat > tmp/eng-off.device.sh <<'INNER'
MODE="$1"
# smackfs load2 refuses writes from an unprivileged label, and sdb's shell label
# (User::Shell) is not one of the labels the rules grant it to.
echo -n System::Privileged > /proc/self/attr/current 2>/dev/null
APP=org.tizen.idle-clock-digital
LBL=User::Pkg::org.tizen.idle-clock-digital
BIN=/usr/apps/$APP/bin/idle-clock-digital
RSRC=/opt/var/security-manager/rules
BAK=/opt/usr/media/wc/rules-bak
mkdir -p "$BAK" 2>/dev/null

running() { ps -ef | grep -c "[o]rg.tizen.idle-clock-digital/bin"; }
granted() { grep -cE "^(System|System::Privileged|User) $LBL(::RO)? rwxat" /sys/fs/smackfs/load2 2>/dev/null; }
show() {
  echo "running=$(running) executable_grants=$(granted) provider=$(vconftool get -f -t string db/wms/clocks_set_idle 2>/dev/null | grep -v Server | sed 's/.*value = //;s/ (.*//' | tail -1)"
}

case "$MODE" in
status)
  show
  echo "rule file: $(grep -E "^System $LBL(::RO)? " "$RSRC/pkg_$APP" 2>/dev/null | head -2 | tr '\n' ' ')"
  echo "backup:    $(ls "$BAK" 2>/dev/null | tr '\n' ' ')"
  ;;

off)
  # 0. the root cause: /usr/bin/atd-server, the combination firmware's factory test
  #    daemon. It is what puts the engineering clock in the idle slot and starts it
  #    at every boot. /etc/systemd/system is a symlink to /opt/etc/systemd/system,
  #    which is writable and survives a reboot, so a unit can be masked for good.
  mkdir -p /opt/usr/media/wc/units-bak 2>/dev/null
  for u in atd-server.service atd-server-restart.path atd-server-restart.service; do
    [ -L "/etc/systemd/system/$u" ] || cp -a "/etc/systemd/system/$u" /opt/usr/media/wc/units-bak/ 2>/dev/null
    ln -sf /dev/null "/etc/systemd/system/$u"
  done
  systemctl daemon-reload 2>/dev/null
  rm -f /run/.atd-server-restart
  echo "masked: $(ls -l /etc/systemd/system/atd-server.service | sed 's/.*-> //') (atd-server)"

  # 1. keep the originals, once
  for f in "app_$APP" "pkg_$APP"; do
    [ -f "$BAK/$f" ] || cp -a "$RSRC/$f" "$BAK/$f" 2>/dev/null
  done
  echo "backed up: $(ls "$BAK" 2>/dev/null | tr '\n' ' ')"

  # 2. the persistent half: no execute grant for the launcher on those labels.
  #    Both the per-package sources and the merged cache are edited, so it holds
  #    whether security-manager rebuilds the merge at boot or loads it as it is.
  for f in "$RSRC/app_$APP" "$RSRC/pkg_$APP" /opt/var/security-manager/rules-merged/rules.merged; do
    [ -f "$f" ] || continue
    sed -i -E "s/^((System|System::Privileged|User) $LBL(::RO)?) rwxat-/\1 rw-at-/" "$f" 2>/dev/null
    echo "$(basename "$f"): $(grep -cE "^((System|System::Privileged|User) $LBL(::RO)?) rw-at-" "$f" 2>/dev/null) grants without x"
  done

  # 3. the live half, so it stops now without a reboot: a full "rw-at-" line
  #    replaces the grant for that subject/object pair.
  printf 'System %s rw-at-\nSystem %s::RO rw-at-\nSystem::Privileged %s rw-at-\nSystem::Privileged %s::RO rw-at-\nUser %s rw-at-\nUser %s::RO rw-at-\n' \
    "$LBL" "$LBL" "$LBL" "$LBL" "$LBL" "$LBL" > /sys/fs/smackfs/load2 2>/dev/null
  sleep 1

  for p in $(ps -ef | grep -E "[o]rg.tizen.idle-clock-digital/bin|[a]td-server" | awk '{print $2}'); do
    kill -KILL "$p" 2>/dev/null
  done

  # 4. prove it: ask the launcher for it and see if anything comes up
  sleep 1
  app_launcher -s "$APP" >/dev/null 2>&1
  sleep 4
  if [ "$(running)" -gt 0 ]; then
    echo "RESULT: still running — the revoke did not bite"
  else
    echo "RESULT: cannot start (launcher refused or it exits before drawing)"
  fi
  show
  ;;

on)
  # un-mask the factory daemon first: without it nothing re-arms the engine page
  for u in atd-server.service atd-server-restart.path atd-server-restart.service; do
    if [ -f "/opt/usr/media/wc/units-bak/$u" ]; then
      rm -f "/etc/systemd/system/$u" && cp -a "/opt/usr/media/wc/units-bak/$u" "/etc/systemd/system/$u"
      echo "unmasked $u"
    else
      rm -f "/etc/systemd/system/$u" && echo "unmasked $u (no original)"
    fi
  done
  systemctl daemon-reload 2>/dev/null
  chmod 2775 /opt/usr/apps/$APP/data 2>/dev/null && echo "data dir reopened"

  for f in "app_$APP" "pkg_$APP"; do
    [ -f "$BAK/$f" ] && cp -a "$BAK/$f" "$RSRC/$f" && echo "restored $f"
  done
  printf 'System %s rwxat-\nSystem %s::RO rwxat-\nSystem::Privileged %s rwxat-\nSystem::Privileged %s::RO rwxat-\nUser %s rwxat-\nUser %s::RO rwxat-\n' \
    "$LBL" "$LBL" "$LBL" "$LBL" "$LBL" "$LBL" > /sys/fs/smackfs/load2 2>/dev/null
  app_launcher -s "$APP" >/dev/null 2>&1
  sleep 3
  show
  ;;
esac
INNER

timeout 20 sdb -s "$DEV" push tmp/eng-off.device.sh /opt/usr/media/eng-off.sh >/dev/null 2>&1 \
  || { echo "push failed" >&2; exit 1; }
timeout 90 sdb -s "$DEV" shell "sh /opt/usr/media/eng-off.sh $MODE" 2>&1 | tr -d '\r'

[ "$MODE" = off ] && { echo; echo "Persistent half is in place. Prove it across a reboot, not before:"; echo "  sdb shell reboot"; }
exit 0
