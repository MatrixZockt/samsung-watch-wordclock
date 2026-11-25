#!/bin/sh
# Put everything back on the watch in one step.
#
#   tools/restore-watch.sh               # reinstall every app + Bluetooth power chain
#   tools/restore-watch.sh --apps        # only the apps
#   tools/restore-watch.sh --bluetooth   # only the vconf/bt power repair
#   tools/restore-watch.sh --snapshot    # save the device's current settings first
#   tools/restore-watch.sh --list        # what would be installed, and what is
#
# Written for the moment after a firmware flash: a flash replaces the system
# partition, so every app we built, the distributor trust that lets them install
# and the vconf key that keeps Bluetooth switched on are all gone. This script
# puts them back from the repository alone.
#
# Order matters and is not negotiable:
#   1. sdb must be reachable (a fresh flash also resets the sdb server, and the
#      local one keeps a stale connection: kill-server first).
#   2. tools/watch-trust.sh installs a distributor chain the firmware trusts.
#      Without it every install fails with <-3> "certificate" after a wipe.
#   3. only then can a TPK be pushed.
#   4. the Bluetooth key is last: bt-service rewrites db/bluetooth/status to 0
#      while it shuts down, so anything that restarts it undoes the repair.
set -u
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
APPS_DIR=watch-apps
DO_APPS=0; DO_BT=0; DO_SNAPSHOT=0; DO_LIST=0
[ $# -eq 0 ] && DO_APPS=1 && DO_BT=1

for arg in "$@"; do
  case "$arg" in
    --apps)      DO_APPS=1 ;;
    --bluetooth) DO_BT=1 ;;
    --snapshot)  DO_SNAPSHOT=1 ;;
    --list)      DO_LIST=1 ;;
    -h|--help)   sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

say() { printf '%s\n' "$*"; }

device_serial() {
  "$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}'
}

find_watch() {
  DEV="$(device_serial)"
  [ -n "${DEV:-}" ] && return 0

  # Cheapest first: the address this project last reached the watch on. The
  # discovery helper scans the subnet, which takes far longer than a connect to
  # an address we already know.
  if [ -f .watch-ip ]; then
    ip="$(tr -d '\r\n' < .watch-ip)"
    if [ -n "$ip" ]; then
      say "connecting to last known watch address $ip"
      # The watch's sdb daemon refuses the first connect after the local server
      # starts (it answers TCP and closes). Retrying is what makes it stick;
      # tools/watch-connect.sh documents the same behaviour.
      i=1
      while [ "$i" -le 6 ]; do
        "$SDB" connect "$ip:26101" >/dev/null 2>&1 || true
        sleep 2
        DEV="$(device_serial)"
        [ -n "${DEV:-}" ] && return 0
        i=$((i+1))
      done
    fi
  fi

  say "no watch on sdb; trying the connection helper"
  sh tools/watch-connect.sh >/dev/null 2>&1 || true
  DEV="$(device_serial)"
  [ -n "${DEV:-}" ]
}

# A flash (or even a plain reboot) leaves the local sdb server holding a dead
# socket: port 26101 answers, ping answers, and every command fails anyway.
reset_sdb() {
  "$SDB" kill-server >/dev/null 2>&1 || true
  sleep 1
  "$SDB" start-server >/dev/null 2>&1 || true
  sleep 2
}

snapshot() {
  out="backups/watch-snapshot-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$out"
  say "snapshot -> $out"
  for f in /usr/share/themes/InputColorTable.xml \
           /var/lib/connman/settings \
           /opt/usr/apps/org.matrix.wx/data/place.txt; do
    name="$(printf '%s' "$f" | tr '/' '_')"
    "$SDB" -s "$DEV" shell "cat $f" > "$out/$name" 2>/dev/null || true
  done
  # every vconf key: this is where sr/bt/wifi/display state lives
  "$SDB" -s "$DEV" shell 'vconftool get -r db 2>/dev/null; vconftool get -r memory 2>/dev/null' \
    > "$out/vconf.txt" 2>/dev/null || true
  "$SDB" -s "$DEV" shell 'pkgcmd -l 2>/dev/null' > "$out/packages.txt" 2>/dev/null || true
  "$SDB" -s "$DEV" shell 'for d in /var/lib/connman/*/; do echo "== $d"; cat "$d"settings 2>/dev/null; done' \
    > "$out/wifi.txt" 2>/dev/null || true
  say "  $(wc -l < "$out/vconf.txt" 2>/dev/null || echo 0) vconf keys, packages and wifi profiles saved"
  say "  (backups/ is gitignored: it holds this device's own state, not the project)"
}

list_apps() {
  printf '%-10s %-18s %-8s %-8s %s\n' APP PACKAGE VERSION INSTALLED TPK
  for d in "$APPS_DIR"/*/; do
    [ -f "$d/tizen-manifest.xml" ] || continue
    name="$(basename "$d")"
    pkg="$(sed -n 's/.*<manifest[^>]*[^-]package="\([^"]*\)".*/\1/p' "$d/tizen-manifest.xml" | head -1)"
    ver="$(sed -n 's/.*<manifest[^>]*[^-]version="\([^"]*\)".*/\1/p' "$d/tizen-manifest.xml" | head -1)"
    tpk="$(ls -t "$d/$pkg"-*-arm.tpk 2>/dev/null | head -1)"
    inst=no
    if [ -n "${DEV:-}" ] && [ -n "$pkg" ]; then
      "$SDB" -s "$DEV" shell "pkgcmd -l 2>/dev/null" 2>/dev/null | tr -d '\r' \
        | grep -qF "$pkg" && inst=yes
    fi
    [ -n "$tpk" ] && tpk="$(basename "$tpk")" || tpk='-'
    printf '%-10s %-18s %-8s %-8s %s\n' "$name" "$pkg" "$ver" "$inst" "$tpk"
  done
}

install_one() {  # install_one <dir> <pkg> <ver>
  d="$1"; pkg="$2"; ver="$3"
  tpk="$(ls -t "$d/$pkg"-*-arm.tpk 2>/dev/null | head -1)"

  if [ -z "$tpk" ]; then
    say "  building (no package cached)"
    sh tools/watch-app-build.sh "$d" >/dev/null 2>&1 || { say "  BUILD FAILED"; return 1; }
    tpk="$d/$pkg-$ver-arm.tpk"
    TIZEN_CERT_DIR="$PWD/tmp/certs" sh tools/tpk-sign.sh "$d" "$tpk" >/dev/null 2>&1 \
      || { say "  SIGN FAILED (is tmp/certs/author.p12 present?)"; return 1; }
  fi

  if sh tools/watch-app-install.sh "$tpk" >/tmp/restore-install.log 2>&1; then
    say "  installed $(basename "$tpk")"
    return 0
  fi
  say "  INSTALL FAILED - last lines:"
  sed -n '$p' /tmp/restore-install.log | sed 's/^/    /'
  return 1
}

reset_sdb
if ! find_watch; then
  say "no watch reachable over sdb."
  say "After a flash: enable developer mode on the watch (Settings > About watch >"
  say "Software > tap Software version 5x), turn on Debugging, then run"
  say "tools/watch-connect.sh and this script again."
  exit 1
fi
say "watch on sdb: $DEV"

if [ "$DO_LIST" = 1 ]; then list_apps; exit 0; fi

say "applying distributor trust (needed for any install after a wipe)"
WATCH_DEV="$DEV" sh tools/watch-trust.sh >/dev/null 2>&1 \
  && say "  trust ok" || say "  trust step reported a problem; continuing"

[ "$DO_SNAPSHOT" = 1 ] && snapshot

if [ "$DO_APPS" = 1 ]; then
  say "installing apps"
  ok=0; bad=0
  for d in "$APPS_DIR"/*/; do
    [ -f "$d/tizen-manifest.xml" ] || continue
    name="$(basename "$d")"
    pkg="$(sed -n 's/.*<manifest[^>]*[^-]package="\([^"]*\)".*/\1/p' "$d/tizen-manifest.xml" | head -1)"
    ver="$(sed -n 's/.*<manifest[^>]*[^-]version="\([^"]*\)".*/\1/p' "$d/tizen-manifest.xml" | head -1)"
    say "  $name ($pkg $ver)"
    if install_one "$d" "$pkg" "$ver"; then ok=$((ok+1)); else bad=$((bad+1)); fi
  done
  say "apps installed: $ok, failed: $bad"
fi

if [ "$DO_BT" = 1 ]; then
  say "restoring the Bluetooth power chain"
  # The key has to be an Int32 1; a Boolean or the string "1" reads as false and
  # bt-service exits on startup. bt-power.sh knows the whole sequence.
  WATCH_DEV="$DEV" sh tools/bt-power.sh >/tmp/restore-bt.log 2>&1 \
    && sed 's/^/  /' /tmp/restore-bt.log || { say "  bt-power reported:"; sed -n '$p' /tmp/restore-bt.log | sed 's/^/    /'; }
fi

say "done. Verify with: tools/restore-watch.sh --list"
