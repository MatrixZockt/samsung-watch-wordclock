#!/bin/sh
# Give the watch a working DNS resolver again.
#
# The phone's hotspot hands the watch only IPv6 (RDNSS) DNS servers, and those
# time out: every hostname lookup on the device fails, which is what "the weather
# app says no data" really looked like (see docs/AGENT-PLAYBOOK.md, "Why the
# watch had no data at all"). The PC on the same hotspot gets IPv4 DNS and works.
#
# Two changes, both reverted by a reboot, so re-run this after one:
#   1. IPv6.method=off for the saved Wi-Fi service, so the dead IPv6 resolvers
#      are not the only nameservers the service has;
#   2. FallbackNameservers in connman's main.conf. /etc is read-only, so a copy
#      with the line appended lives in /opt/usr/media and is bind-mounted over
#      the original (the same trick as tools/watch-trust.sh).
#
#   tools/watch-dns.sh                  # apply
#   tools/watch-dns.sh --check          # report only, change nothing
#
# Needs root sdb (tools/watch-relay.sh or a direct `sdb connect <ip>:26101`).
set -u
cd "$(dirname "$0")/.."

CHECK=0
[ "${1:-}" = "--check" ] && CHECK=1

DEV="$(timeout 20 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch on sdb (sdb connect <ip>:26101 first)" >&2; exit 1; }
w() { timeout 60 sdb -s "$DEV" shell "$@" 2>&1 | tr -d '\r'; }

[ "$(w 'id -u')" = "0" ] || { w 'root on' >/dev/null; sleep 2; }
[ "$(w 'id -u')" = "0" ] || { echo "sdb root is not available" >&2; exit 1; }

FALLBACK_DNS="${FALLBACK_DNS:-1.1.1.1}"
SRC=/opt/usr/media/wx-connman-main.conf
MOUNTED="$(w "grep -c '^FallbackNameservers' /etc/connman/main.conf")"

if [ "$CHECK" = 1 ]; then
    echo "resolv.conf: $(w 'head -3 /opt/etc/resolv.conf' | tr '\n' ' ')"
    echo "fallback in /etc/connman/main.conf: $([ "${MOUNTED:-0}" -gt 0 ] && echo yes || echo no)"
    echo "ipv6 method: $(w 'grep "^IPv6.method" /var/lib/connman/*/settings')"
    echo "last fetch:  $(w 'cat /home/owner/apps_rw/org.matrix.wx/data/last.txt 2>/dev/null')"
    exit 0
fi

# 1. the config copy, built once from the real file
if ! w "test -s $SRC"; then
    w "cp /etc/connman/main.conf $SRC" >/dev/null
fi
w "grep -q '^FallbackNameservers' $SRC || printf '\nFallbackNameservers = $FALLBACK_DNS\n' >> $SRC" >/dev/null

# 2. bind-mount it over the read-only original (idempotent)
if [ "${MOUNTED:-0}" -gt 0 ]; then
    echo "main.conf already carries FallbackNameservers"
else
    w "mount --bind $SRC /etc/connman/main.conf" >/dev/null
    echo "bind-mounted $SRC over /etc/connman/main.conf"
fi

# 3. no dead IPv6 resolvers on the saved Wi-Fi service
for F in $(w "ls /var/lib/connman/*/settings" | tr -d '\r'); do
    w "sed -i 's/^IPv6.method=.*/IPv6.method=off/' $F" >/dev/null
done
echo "IPv6.method=off on the saved wifi service(s)"

echo "restarting connman (sdb will drop; reconnect after)"
w 'systemctl restart connman' >/dev/null
sleep 25
for i in 1 2 3 4 5; do
    timeout 20 sdb connect "${DEV%:*}:26101" >/dev/null 2>&1
    if timeout 10 sdb devices 2>/dev/null | awk '$2=="device"{f=1} END{exit !f}'; then
        echo "reconnected"
        break
    fi
    sleep 6
done
echo "now: $(timeout 30 sdb -s "$DEV" shell 'cat /home/owner/apps_rw/org.matrix.wx/data/last.txt 2>/dev/null' 2>/dev/null | tr -d '\r')"
