#!/bin/bash
# Watches the phone hotspot for the watch (sdb port 26101), then connects + roots it.
# Usage: nohup tools/watch-reconnect.sh >/tmp/watch-reconnect.log 2>&1 &
set -u
LOG=/tmp/watch-reconnect.log
NET=10.44.5

probe() {
  # $1 = last octet
  timeout 1 bash -c "echo > /dev/tcp/$NET.$1/26101" 2>/dev/null
}

attach() {
  local ip=$1
  echo "$(date +%H:%M:%S) found watch at $ip"
  sdb connect "$ip:26101" 2>&1 | tail -1
  sleep 2
  sdb root on 2>&1 | tail -1
  sdb shell id 2>&1 | tr -d '\r' | tail -1
  echo "$(date +%H:%M:%S) READY $ip" | tee -a "$LOG.ready"
}

echo "$(date +%H:%M:%S) watcher start" | tee -a "$LOG"
while true; do
  if probe 68; then attach $NET.68; sleep 5; fi
  # full-ish sweep every pass for a changed DHCP lease
  for i in $(seq 2 254); do
    [ "$i" = 68 ] && continue
    ( probe "$i" && echo "HIT $NET.$i" >> "$LOG" ) &
  done
  wait
  if grep -q '^HIT ' "$LOG" 2>/dev/null; then
    ip=$(grep '^HIT ' "$LOG" | tail -1 | awk '{print $2}')
    sed -i '/^HIT /d' "$LOG"
    attach "$ip"
  fi
  sleep 3
done
