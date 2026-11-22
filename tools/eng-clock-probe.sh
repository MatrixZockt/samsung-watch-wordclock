#!/bin/sh
# Read-only reconnaissance for the engineering idle clock, so the disable can be
# chosen from evidence instead of guesses.
#
#   sh tools/eng-clock-probe.sh            (prints, changes nothing)
set -u
cd "$(dirname "$0")/.."

DEV="$(sh tools/watch-relay.sh)" || { echo "no watch through the phone" >&2; exit 1; }

cat > tmp/eng-probe.device.sh <<'INNER'
APP=org.tizen.idle-clock-digital
echo "== running =="
ps -ef | grep "$APP/bin" | grep -v grep | awk '{print $2, $8, $9}'
echo "== idle provider =="
vconftool get -f -t string db/wms/clocks_set_idle 2>/dev/null | grep -v Server | tail -1
echo "== label of the app process =="
for p in $(ps -ef | grep "$APP/bin" | grep -v grep | awk '{print $2}'); do
  echo -n "pid $p: "; cat /proc/$p/attr/current 2>/dev/null
done
echo "== data dir (persistent) =="
ls -la /opt/usr/apps/$APP 2>/dev/null | head -8
echo "-- inside data --"
ls -la /opt/usr/apps/$APP/data 2>/dev/null | head -12
echo "== package layout (read-only) =="
ls /usr/apps/$APP 2>/dev/null
echo "== smack rules mentioning this app =="
grep -n "$APP" /opt/var/security-manager/rules-merged/rules.merged 2>/dev/null | head -12
echo "-- rules.merged shape --"
head -3 /opt/var/security-manager/rules-merged/rules.merged 2>/dev/null
echo "lines: $(wc -l < /opt/var/security-manager/rules-merged/rules.merged 2>/dev/null)"
echo "== writable policy dirs =="
ls -la /opt/var/security-manager 2>/dev/null | head -8
ls -la /opt/var/security-manager/rules-merged 2>/dev/null | head -5
echo "== who references it on /opt =="
grep -rl "$APP" /opt/etc /opt/dbspace 2>/dev/null | head -6
echo "== dlog mentions (last 6) =="
dlogutil -d 2>/dev/null | grep -i "$APP" | tail -6
INNER

timeout 20 sdb -s "$DEV" push tmp/eng-probe.device.sh /opt/usr/media/eng-probe.sh >/dev/null 2>&1 \
  || { echo "push failed" >&2; exit 1; }
sdb -s "$DEV" shell 'sh /opt/usr/media/eng-probe.sh' 2>&1 | tr -d '\r'
