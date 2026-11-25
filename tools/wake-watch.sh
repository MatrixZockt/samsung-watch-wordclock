#!/bin/sh
# Wake the watch's screen from this machine:  tools/wake-watch.sh [SECONDS]
#
# The app in the foreground is suspended while the panel is dark, so a UI check
# has to start by lighting it. See tools/wake-watch.c for why an alarm is the
# only wake source sdb can reach.
set -eu
cd "$(dirname "$0")/.."

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
RS="$SDK/platforms/tizen-4.0/wearable/rootstraps/wearable-4.0-device.core"
CC="$SDK/tools/arm-linux-gnueabi-gcc-4.9/bin/arm-linux-gnueabi-gcc"
SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh or tools/watch-relay.sh" >&2; exit 1; }

BIN=tmp/wake-watch
export PKG_CONFIG_SYSROOT_DIR="$RS"
export PKG_CONFIG_PATH="$PWD/tools/tizen-pc:$RS/usr/lib/pkgconfig"
if [ ! -x "$BIN" ] || [ tools/wake-watch.c -nt "$BIN" ]; then
  # shellcheck disable=SC2046,SC2086
  "$CC" --sysroot="$RS" -march=armv7-a -mfpu=vfpv3 -mfloat-abi=softfp -fPIE -pie \
    -O2 $(pkg-config --cflags capi-appfw-alarm capi-appfw-app-control) -o "$BIN" tools/wake-watch.c \
    -L"$RS/usr/lib" -lcapi-appfw-alarm -lcapi-appfw-app-control || exit 1
fi

REMOTE=/opt/usr/clock-tools/wake-watch
"$SDB" -s "$DEV" shell 'mkdir -p /opt/usr/clock-tools' >/dev/null 2>&1
"$SDB" -s "$DEV" push "$BIN" "$REMOTE" >/dev/null 2>&1 || { echo "push failed" >&2; exit 1; }
"$SDB" -s "$DEV" shell "chmod 755 $REMOTE" >/dev/null 2>&1
"$SDB" -s "$DEV" shell "$REMOTE ${1:-5}" 2>&1 | tr -d '\r'
