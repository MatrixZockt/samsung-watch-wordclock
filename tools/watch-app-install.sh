#!/bin/sh
# Install a built TPK on the watch and report whether it really landed.
#
#   tools/watch-app-install.sh watch-apps/weather/org.matrix.wx-1.0.0-arm.tpk
#
# Needs a rooted sdb session (tools/watch-relay.sh or tools/watch-connect.sh).
# The package is pushed to /opt/usr/media first because the watch's own /tmp is
# too small for anything but the smallest package.
set -u
cd "$(dirname "$0")/.."

TPK="${1:-}"
[ -f "$TPK" ] || { echo "usage: $0 <file.tpk>" >&2; exit 2; }

DEV="$(timeout 20 sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-relay.sh first" >&2; exit 1; }

# pkgmgr needs a distributor chain it trusts. This is idempotent and cheap; after
# a reboot the bind mounts are gone and the install would fail with <-3>.
WATCH_DEV="$DEV" sh tools/watch-trust.sh >/dev/null 2>&1 \
  || echo "warning: local distributor trust not applied (expect a certificate error)" >&2

BASE="$(basename "$TPK")"
REMOTE="/opt/usr/media/$BASE"

echo "pushing $BASE ($(wc -c < "$TPK") bytes)"
timeout 120 sdb -s "$DEV" push "$TPK" "$REMOTE" || exit 1
timeout 30 sdb -s "$DEV" shell "chsmack -a User::Shell $REMOTE 2>/dev/null; ls -l $REMOTE"

# -q is quiet; the result still goes to the shell's stdout as "Processing result".
# The output is captured first: piping sdb into tr would leave $? holding tr's
# status, which is always 0 -- that is how a refused install read as a success.
echo "installing"
OUT="$(timeout 180 sdb -s "$DEV" shell "pkgcmd -i -t tpk -p $REMOTE -q" 2>&1)"
RC=$?
printf '%s\n' "$OUT" | tr -d '\r'
# pkgcmd exits 0 even when it refuses the package, so its exit status says
# nothing about the install. Every failure path reports val[fail] and a
# key[error] line in the callback stream; read the verdict from there, or a
# refused install is reported as "exit: 0".
case "$OUT" in
  *"val[fail]"*|*"key[error]"*) RC=1 ;;
esac
case "$OUT" in
  *"different certificate"*)
    echo "\nrefused: the copy on the watch was signed with another author certificate." >&2
    echo "pkgmgr will not update across a key change. Back the app's data up, then" >&2
    echo "uninstall once and install again:" >&2
    echo "  sdb shell 'cp -a /opt/usr/apps/<pkgid>/data /opt/usr/media/bak-<pkgid>'" >&2
    echo "  sdb shell 'pkgcmd -u -n <pkgid>' && $0 $TPK" >&2
    echo "and copy the data back afterwards (chsmack -a User::Pkg::<pkgid>)." >&2
    RC=1 ;;
esac

echo
echo "installed packages matching the id in the manifest:"
ID="$(sed -n 's/.*appid="\([^"]*\)".*/\1/p' "$(dirname "$TPK")"/../tizen-manifest.xml 2>/dev/null | head -1)"
[ -n "$ID" ] || ID="$(unzip -p "$TPK" tizen-manifest.xml 2>/dev/null | sed -n 's/.*appid="\([^"]*\)".*/\1/p' | head -1)"
timeout 60 sdb -s "$DEV" shell "pkgcmd -l" 2>/dev/null | tr -d '\r' | grep -F "$ID" || echo "  (not in pkgcmd -l)"
echo
echo "exit: $RC"
