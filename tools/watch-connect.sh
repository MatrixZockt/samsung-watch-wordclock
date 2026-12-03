#!/usr/bin/env bash
# Reconnect to the Galaxy Watch (SM-R800) over Tizen sdb with as few ways to fail as possible.
#
#   tools/watch-connect.sh                 # discover the watch and connect
#   tools/watch-connect.sh 192.0.2.68      # force a known IP (example address)
#   tools/watch-connect.sh --scan          # ignore the cache, scan the subnet
#   tools/watch-connect.sh --join          # also switch this PC onto the hotspot
#
# Why this exists: the watch only has Wi-Fi (no USB data), so sdb access is the
# only lifeline. Every failure mode we can remove is removed here:
#   * the watch's address is discovered, never typed from memory, in four ways:
#     argument -> cached/pinned IP -> phone ARP table by MAC -> subnet scan
#   * the PC is moved onto the hotspot subnet if it dropped off
#   * connect is retried, because the watch's sdb daemon sometimes refuses the
#     first attempt while its screen is asleep
#
# Once the watch is rooted, tools/watch-static-ip.sh pins its address so step
# one always succeeds on the first try. Until then the scan is the fallback.

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"

# Nothing machine-specific is stored in this repository. Hotspot credentials,
# MAC addresses and pinned addresses come from .env.local (gitignored) or from
# the environment. Copy .env.example to .env.local and fill in your own.
[ -f "$HERE/../.env.local" ] && . "$HERE/../.env.local"
WATCH_BT_MAC="${WATCH_BT_MAC:-}"          # optional; the Wi-Fi MAC is usually the next address
WATCH_WIFI_MAC="${WATCH_WIFI_MAC:-}"      # optional; enables ARP lookup through the phone
PHONE_HOTSPOT_SSID="${PHONE_HOTSPOT_SSID:-}"
PHONE_HOTSPOT_PASS="${PHONE_HOTSPOT_PASS:-}"
HOTSPOT_GW="${HOTSPOT_GW:-}"              # optional; the phone's hotspot gateway
PINNED_IP="${PINNED_IP:-}"                # optional; what tools/watch-static-ip.sh set
SDB_PORT="${SDB_PORT:-26101}"
ADB="${ADB:-$(command -v adb 2>/dev/null || echo "$HOME/Android/Sdk/platform-tools/adb")}"
SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
IP_CACHE="$HERE/../.watch-ip"
FORCE_SCAN=0
# Never move the PC's own network unless asked: other work runs on this machine
# and yanking wlan0 off its network to reach the watch is not ours to decide.
JOIN_ON_DEMAND=0

log() { printf '%s\n' "$*"; }

# The network wlan0 is really on, from its own address (not from the route table:
# a leftover route for a network we have left made this script scan the wrong
# subnet once, and burned the whole discovery chain).
net_of_wlan() {
  local cidr a b c d p ip mask net
  cidr=$(ip -4 -o addr show dev wlan0 scope global 2>/dev/null \
         | awk 'NR==1 {split($4, x, "/"); print x[1] "/" x[2]}')
  [ -z "$cidr" ] && return 1
  IFS='./' read -r a b c d p <<< "$cidr"
  [ -z "$p" ] && p=32
  ip=$(( (a << 24) | (b << 16) | (c << 8) | d ))
  mask=$(( p == 0 ? 0 : (0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF ))
  net=$(( ip & mask ))
  printf '%d.%d.%d.%d/%d\n' \
    $(( (net >> 24) & 255 )) $(( (net >> 16) & 255 )) \
    $(( (net >> 8) & 255 )) $(( net & 255 )) "$p"
}

# Is something actually listening on the watch's sdb port?
probe() {
  local ip="$1"
  timeout 2 bash -c "exec 3<>/dev/tcp/$ip/$SDB_PORT" 2>/dev/null
}

# 1. Find the watch IP. First answer wins.
find_ip() {
  local forced="${1:-}" ip

  if [ -n "$forced" ]; then printf '%s' "$forced"; return; fi

  if [ "$FORCE_SCAN" -eq 0 ]; then
    # a) the pinned address, if the static config is in place
    if [ -n "$PINNED_IP" ] && probe "$PINNED_IP"; then printf '%s' "$PINNED_IP"; return; fi
    # b) whatever worked last time
    if [ -f "$IP_CACHE" ]; then
      ip="$(head -1 "$IP_CACHE")"
      if [ -n "$ip" ] && probe "$ip"; then printf '%s' "$ip"; return; fi
    fi
    # c) the phone's ARP table, matched by the watch's Wi-Fi MAC
    if [ -x "$ADB" ]; then
      ip=$("$ADB" shell ip neigh 2>/dev/null \
           | grep -i "$WATCH_WIFI_MAC" \
           | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1)
      if [ -n "$ip" ] && probe "$ip"; then printf '%s' "$ip"; return; fi
    fi
  fi

  # d) our own ARP table, by MAC. ARP is answered by the Wi-Fi chip, so this
  #    works even while the watch's sdb daemon is busy or asleep.
  ip="$(neigh_by_mac)"
  if [ -n "$ip" ]; then printf '%s' "$ip"; return; fi

  # e) last resort: ARP-ping the network, re-check the MAC, then port-scan it.
  local net
  net="$(net_of_wlan)" || return
  if [ -z "$net" ]; then return; fi

  log "arp-sweeping $net (the watch is on it, just not in our table yet)" >&2
  ping -b -c 2 -W 2 -I wlan0 "${net%/*}" >/dev/null 2>&1
  if command -v nmap >/dev/null 2>&1; then
    nmap -sn -n -T4 "$net" >/dev/null 2>&1
  fi
  ip="$(neigh_by_mac)"
  if [ -n "$ip" ]; then printf '%s' "$ip"; return; fi

  # f) still nothing: sweep the subnet for the open sdb port, retrying, because
  #    the daemon drops some SYNs and a single miss used to look like "no watch".
  if command -v nmap >/dev/null 2>&1; then
    log "scanning $net for port $SDB_PORT (takes a few seconds)" >&2
    local pass
    for pass in 1 2 3; do
      ip=$(nmap -n -Pn -p "$SDB_PORT" --open -T4 --max-retries 2 \
                --host-timeout 10s "$net" -oG - 2>/dev/null \
           | awk -F'[ :]+' '/Ports:.*open/ {print $2}' | head -1)
      [ -n "$ip" ] && { printf '%s' "$ip"; return; }
      if [ "$pass" -lt 3 ]; then
        log "no answer on pass $pass — the daemon does that; retrying" >&2
        sleep 4
      fi
    done
  fi
}

# The watch's IP from any neighbour table we can read, matched by Wi-Fi MAC.
neigh_by_mac() {
  local ip=""
  if command -v ip >/dev/null 2>&1; then
    ip=$(ip neigh show dev wlan0 2>/dev/null \
         | grep -i "$WATCH_WIFI_MAC" \
         | awk '{print $1}' | head -1)
  fi
  if [ -z "$ip" ] && [ -x "$ADB" ] && [ -n "$WATCH_WIFI_MAC" ]; then
    ip=$("$ADB" shell ip neigh 2>/dev/null \
         | grep -i "$WATCH_WIFI_MAC" \
         | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -1)
  fi
  printf '%s' "$ip"
}

# 2. Make sure the PC is really on the hotspot. A default route alone proves
#    nothing: from home Wi-Fi, `ip route get <watch-ip>` happily answers "ok"
#    and sends the packet out of the same wlan0 to the wrong gateway. Only the
#    phone itself answering is evidence.
ensure_network() {
  local ip="$1"
  if [ -z "$HOTSPOT_GW" ]; then
    log "no HOTSPOT_GW configured — skipping the network check (set it in .env.local)"
    return 0
  fi
  if ping -c 1 -W 2 -I wlan0 "$HOTSPOT_GW" >/dev/null 2>&1; then
    log "on the hotspot (gateway $HOTSPOT_GW answers)"
    return 0
  fi
  if [ "$JOIN_ON_DEMAND" -ne 1 ]; then
    log "gateway $HOTSPOT_GW does not answer: this PC is not on the hotspot."
    log "NOT switching wlan0 by itself — other work is using this machine."
    log "Join the hotspot from the network menu, or rerun with --join."
    return 1
  fi
  log "gateway $HOTSPOT_GW does not answer — moving wlan0 onto the phone hotspot (--join)"
  nmcli dev wifi connect "$PHONE_HOTSPOT_SSID" password "$PHONE_HOTSPOT_PASS" ifname wlan0 >/dev/null 2>&1 \
    || { log "FAILED: could not join the hotspot"; return 1; }
  sleep 4
  ping -c 1 -W 3 -I wlan0 "$HOTSPOT_GW" >/dev/null 2>&1 \
    || { log "FAILED: joined but the hotspot gateway still does not answer"; return 1; }
  log "on the hotspot now"
}

# 3. Connect, retrying: the watch refuses the first try while its screen is off.
connect() {
  local ip="$1" i
  for i in 1 2 3 4 5; do
    # Wake the watch first. With the screen off, the Wi-Fi chip still accepts
    # the TCP connection but the application processor never answers the sdb
    # handshake: the port looks open and every attempt times out in silence.
    ping -c 3 -W 1 -I wlan0 "$ip" >/dev/null 2>&1
    # Never disconnect a session that is already authorised: doing that throws
    # away a working session and the watch then demands a fresh Allow tap.
    if ! "$SDB" devices 2>/dev/null | grep -q "$ip:$SDB_PORT[[:space:]]*device"; then
      "$SDB" disconnect "$ip:$SDB_PORT" >/dev/null 2>&1
      "$SDB" connect "$ip:$SDB_PORT" >/dev/null 2>&1
    fi
    sleep 2
    if "$SDB" devices 2>/dev/null | grep -q "$ip:$SDB_PORT[[:space:]]*device"; then
      return 0
    fi
    log "attempt $i: watch not authorized yet — wake the watch, leave the watch face, and accept the prompt"
    sleep 4
  done
  return 1
}

main() {
  local arg="" ip
  for a in "$@"; do
    case "$a" in
      --scan) FORCE_SCAN=1 ;;
      --join) JOIN_ON_DEMAND=1 ;;
      -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) arg="$a" ;;
    esac
  done

  # The phone hotspot is ONE way to reach the watch, not the only one. The
  # watch joins the home Wi-Fi itself and then answers on that subnet, and this
  # check used to abort the run before a single address was tried -- the season
  # timer was stuck on "no watch on sdb" on a network the watch was already on.
  # A hotspot only matters when it is the network we happen to be on.
  if ! ensure_network "$PINNED_IP"; then
    log "not on the phone hotspot ($PHONE_HOTSPOT_SSID) -- going direct over this Wi-Fi"
  fi

  ip="$(find_ip "$arg")"
  if [ -z "$ip" ]; then
    log "FAILED: watch IP unknown. Is the watch on the hotspot and awake? Join it, or pass the IP as an argument."
    exit 1
  fi
  log "watch ip: $ip"
  printf '%s\n' "$ip" > "$IP_CACHE"

  if connect "$ip"; then
    log "connected:"
    "$SDB" devices
    log ""
    log "sanity: $("$SDB" shell uname -a 2>&1 | head -1)"
  else
    log "FAILED: sdb could not get an authorized session."
    log "On the watch: turn Bluetooth OFF, stay off the watch face, keep the screen on, then rerun."
    exit 1
  fi
}

main "$@"
