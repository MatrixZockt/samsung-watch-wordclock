#!/usr/bin/env bash
# Join the watch's Wireless-Download AP, start NetOdin, restore Wi-Fi afterwards.
#
#   tools/flash-combo.sh join      # switch wlan0 to the watch AP, leave it there
#   tools/flash-combo.sh netodin   # join (if needed) + start NetOdin under Wine
#   tools/flash-combo.sh restore   # go back to the previous Wi-Fi network
#   tools/flash-combo.sh status
#
# Run without arguments = netodin (join + launch) and restore on exit.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TAR="$HERE/combo/COMBINATION-FT40_R800XXU1ARI2.tar.md5"
STATE="$HERE/.wifi-previous"
WATCH_IP_RE='192\.168\.[0-9]+\.[0-9]+'
export WINEPREFIX="$HOME/.wine-netodin"

say() { printf '%s\n' "$*"; }

watch_ap() {
  nmcli -t -f SSID,SIGNAL device wifi list 2>/dev/null \
    | awk -F: '$1 ~ /^SM-?R800/ || $1 ~ /R800/ {print $2" "$1}' \
    | sort -nr | head -1 | cut -d' ' -f2-
}

current_conn() {
  nmcli -t -f NAME,TYPE connection show --active 2>/dev/null \
    | awk -F: '$2=="802-11-wireless" {print $1; exit}'
}

join() {
  [ -f "$TAR" ] || { say "REFUSED: firmware missing: $TAR"; return 1; }
  local ap prev
  ap="$(watch_ap)"
  if [ -z "$ap" ]; then
    # Hidden SSID: try the usual names.
    for cand in SM-R800 SM-R800-0000 R800; do
      nmcli device wifi connect "$cand" >/dev/null 2>&1 && ap="$cand" && break
    done
  fi
  [ -n "$ap" ] || { say "REFUSED: no watch AP visible. Is the watch in [AP Mode]?"; return 1; }

  prev="$(current_conn)"
  [ -n "$prev" ] && printf '%s\n' "$prev" > "$STATE"
  say "watch AP : $ap"
  say "leaving  : ${prev:-<none>}"

  nmcli device wifi connect "$ap" >/dev/null 2>&1 || {
    say "REFUSED: could not join '$ap'"; return 1; }

  for i in $(seq 1 20); do
    if ip -4 addr show wlan0 | grep -qE "$WATCH_IP_RE"; then break; fi
    sleep 0.5
  done
  local ip
  ip="$(ip -4 addr show wlan0 | grep -oE "$WATCH_IP_RE" | head -1)"
  if [ -z "$ip" ]; then say "REFUSED: joined but got no 192.168.x.x address"; return 1; fi
  say "PC on watch AP, address $ip (no internet until we switch back)"
}

restore() {
  local prev
  prev="$(cat "$STATE" 2>/dev/null)"
  if [ -n "${prev:-}" ]; then
    say "restoring Wi-Fi: $prev"
    nmcli connection up "$prev" >/dev/null 2>&1 && say "back online" || say "WARN: could not bring '$prev' back up — reconnect it manually"
  else
    say "no saved previous network; reconnect Wi-Fi manually"
  fi
}

netodin() {
  join || return 1
  say "starting NetOdin (load the tar into the AP slot, tick AP, press Start)"
  ( cd "$HERE/netodin" && setsid wine NetOdin3.exe >/tmp/netodin.log 2>&1 & )
  sleep 6
  pgrep -f NetOdin3.exe >/dev/null && say "NetOdin window is up" || { say "WARN: NetOdin did not start; see /tmp/netodin.log"; return 1; }
}

status() {
  say "wifi: $(current_conn)"
  ip -4 addr show wlan0 | grep -oE 'inet [0-9.]+/[0-9]+'
  say "watch AP visible: $(watch_ap || echo none)"
  say "firmware: $( [ -f "$TAR" ] && echo present || echo MISSING )"
}

case "${1:-netodin}" in
  join)    join ;;
  restore) restore ;;
  netodin) netodin ;;
  status)  status ;;
  *) say "usage: $0 [join|netodin|restore|status]"; exit 2 ;;
esac
