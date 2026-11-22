#!/usr/bin/env bash
# Pin the Galaxy Watch's Wi-Fi address, so sdb never loses it to a DHCP change.
#
#   tools/watch-static-ip.sh                 # uses PINNED_IP / HOTSPOT_GW from .env.local
#   tools/watch-static-ip.sh 192.0.2.68 192.0.2.172    # example addresses
#   tools/watch-static-ip.sh --dhcp          # undo: back to DHCP
#   tools/watch-static-ip.sh --status        # what is configured right now
#
# Tizen's watch Wi-Fi screen only *shows* the address — there is no static IP
# field in the UI — so this has to be done through connman, which means root:
# the script refuses to run until `sdb shell id` reports uid=0.
#
# How it works: connman keeps one directory per saved network under
# /var/lib/connman; its `settings` file holds the manual configuration in the
# documented form  IPv4.Configuration = { Method=manual Address=… Netmask=… Gateway=… }.
# We back the file up first, then restart connman and check the address stuck.
#
# REQUIREMENT: the watch must already be reachable over sdb (run
# tools/watch-connect.sh first). If this leaves Wi-Fi dead, the watch falls back
# to DHCP on the next connman start only if you run --dhcp; otherwise recover by
# setting the watch's Wi-Fi profile to DHCP, or re-pairing Wi-Fi in Settings.

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# Your own addresses belong in .env.local (gitignored), never in the repo.
[ -f "$HERE/../.env.local" ] && . "$HERE/../.env.local"
IP="${PINNED_IP:-${1:-}}"
GW="${HOTSPOT_GW:-${2:-}}"
NETMASK="${NETMASK:-255.255.255.0}"
MODE="static"
SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"

log() { printf '%s\n' "$*"; }
sh_() { "$SDB" shell "$@" 2>&1; }

for a in "$@"; do
  case "$a" in
    --dhcp) MODE="dhcp" ;;
    --status) MODE="status" ;;
    -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) ;;
  esac
done
case "${1:-}" in
  --dhcp|--status|-h|--help) ;;
  "") ;;
  *) IP="$1"; GW="${2:-$GW}" ;;
esac

# --- preflight: is the watch there, and are we root? -------------------------
if ! "$SDB" devices 2>/dev/null | grep -qE ':[0-9]+[[:space:]]+device'; then
  log "FAILED: no authorized watch over sdb. Run tools/watch-connect.sh first."
  exit 1
fi

"$SDB" root on >/dev/null 2>&1
UID_LINE="$(sh_ id)"
if ! printf '%s' "$UID_LINE" | grep -q 'uid=0'; then
  log "FAILED: not root on the watch (got: ${UID_LINE:-no output})."
  log "Pinning the address needs root; on stock firmware there is no root yet."
  exit 1
fi

# --- find the saved Wi-Fi profile -------------------------------------------
PROFILES="$(sh_ 'ls -d /var/lib/connman/wifi_* 2>/dev/null')"
COUNT="$(printf '%s\n' "$PROFILES" | grep -c '/var/lib/connman/wifi_')"
if [ "$COUNT" -eq 0 ]; then
  log "FAILED: no saved Wi-Fi profile found under /var/lib/connman."
  exit 1
fi
if [ "$COUNT" -gt 1 ]; then
  log "More than one saved network — pick one and pass it as the third argument:"
  printf '%s\n' "$PROFILES"
  exit 1
fi
SERVICE="$PROFILES"
SETTINGS="$SERVICE/settings"

if [ "$MODE" = "status" ]; then
  log "profile: $SERVICE"
  sh_ "cat $SETTINGS 2>/dev/null | grep -E '^(Name|IPv4)'"
  sh_ "ifconfig wlan0 2>/dev/null | grep -E 'inet addr|Mask'"
  exit 0
fi

# --- back up, then write the configuration ------------------------------
STAMP="$(date +%Y%m%d-%H%M%S)"
sh_ "cp -a $SETTINGS $SETTINGS.bak-$STAMP" >/dev/null
if ! sh_ "test -f $SETTINGS.bak-$STAMP && echo ok" | grep -q ok; then
  log "FAILED: could not back up $SETTINGS — aborting without changes."
  exit 1
fi

if [ "$MODE" = "dhcp" ]; then
  LINE='IPv4.Configuration = { Method=dhcp }'
else
  LINE="IPv4.Configuration = { Method=manual Address=$IP Netmask=$NETMASK Gateway=$GW }"
fi

sh_ "sed -i '/^IPv4.Configuration[[:space:]]*=/d' $SETTINGS" >/dev/null
sh_ "printf '%s\n' '$LINE' >> $SETTINGS" >/dev/null
sh_ "grep -q 'Method=${MODE/static/manual}' $SETTINGS && echo written" | grep -q written || {
  log "FAILED: could not write the configuration line."
  log "Restore with: sdb shell \"cp -a $SETTINGS.bak-$STAMP $SETTINGS\""
  exit 1
}

log "applying — restarting connman on the watch"
sh_ "systemctl restart connman 2>/dev/null || killall connman"
sleep 8

if [ "$MODE" = "dhcp" ]; then
  log "now: $(sh_ "ifconfig wlan0 | grep 'inet addr'" | head -1)"
  exit 0
fi

if sh_ "ifconfig wlan0 2>/dev/null | grep -q '$IP'"; then
  log "done: the watch now holds $IP (netmask $NETMASK, gateway $GW)."
  log "Restarting connman may drop sdb for a moment; rerun tools/watch-connect.sh."
else
  log "WARNING: wrote the config but $IP is not on wlan0 yet."
  log "Current: $(sh_ "ifconfig wlan0 | grep 'inet addr'" | head -1)"
  log "Undo with: tools/watch-static-ip.sh --dhcp"
fi
