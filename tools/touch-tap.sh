#!/bin/sh
# Tap the watch screen from this machine, through the kernel's own input stack.
#
#   tools/touch-tap.sh 180 54        # tap the TIMER tab
#   tools/touch-tap.sh 180 54 200    # the same tap, held longer
#
# sdb has no touch injection, so this is how a layout is checked: tools/touch-inject.c
# creates a virtual digitizer on /dev/uinput, which libinput hands to enlightenment
# and then to the app window -- the same path a finger takes.
set -eu
cd "$(dirname "$0")/.."

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
CC="$SDK/tools/arm-linux-gnueabi-gcc-4.9/bin/arm-linux-gnueabi-gcc"
SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="$("$SDB" devices | awk '/\tdevice/{print $1; exit}')"
[ -n "$DEV" ] || { echo "no watch: run tools/watch-connect.sh first" >&2; exit 1; }

BIN=tmp/touch-inject
# --sysroot is not optional: this toolchain was built with its own sysroot path
# baked in, and refuses every include without this one overriding it.
RS="$SDK/platforms/tizen-4.0/wearable/rootstraps/wearable-4.0-device.core"
if [ ! -x "$BIN" ] || [ tools/touch-inject.c -nt "$BIN" ]; then
  "$CC" --sysroot="$RS" -O2 -static -o "$BIN" tools/touch-inject.c || exit 1
fi

# Not /tmp: that tmpfs is mounted noexec, so the binary would be pushed and then
# refused with "Permission denied" by the shell. /opt/usr is the writable ext4
# root of the installed apps and will execute it.
REMOTE=/opt/usr/clock-tools/touch-inject
"$SDB" -s "$DEV" shell 'mkdir -p /opt/usr/clock-tools' >/dev/null 2>&1
"$SDB" -s "$DEV" push "$BIN" "$REMOTE" >/dev/null 2>&1 || {
  echo "push failed" >&2; exit 1; }
"$SDB" -s "$DEV" shell "chmod 755 $REMOTE" >/dev/null 2>&1
"$SDB" -s "$DEV" shell "$REMOTE $*" 2>&1 | tr -d '\r'
