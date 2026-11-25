#!/bin/sh
# Bluetooth from this machine:  tools/bt-cli.sh status | scan [secs] | bond <addr> | unbond <addr>
#
# Builds tools/btcl.c with the watch's toolchain, pushes it to /opt/usr (the
# watch's /tmp is noexec) and runs it there. It needs a rooted sdb session,
# because bt-service's socket is only reachable with the shell's privileges --
# see tools/watch-trust.sh for how the session gets root.
set -eu
cd "$(dirname "$0")/.."

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
RS="$SDK/platforms/tizen-4.0/wearable/rootstraps/wearable-4.0-device.core"
CC="$SDK/tools/arm-linux-gnueabi-gcc-4.9/bin/arm-linux-gnueabi-gcc"
SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh first" >&2; exit 1; }

BIN=tmp/btcl
export PKG_CONFIG_SYSROOT_DIR="$RS"
export PKG_CONFIG_PATH="$PWD/tools/tizen-pc:$RS/usr/lib/pkgconfig"
if [ ! -x "$BIN" ] || [ tools/btcl.c -nt "$BIN" ]; then
  # shellcheck disable=SC2046,SC2086
  "$CC" --sysroot="$RS" -march=armv7-a -mfpu=vfpv3 -mfloat-abi=softfp -fPIE -pie \
    -std=gnu99 -O2 $(pkg-config --cflags capi-network-bluetooth glib-2.0) -o "$BIN" tools/btcl.c \
    $(pkg-config --libs capi-network-bluetooth glib-2.0) -ldl || exit 1
fi

REMOTE=/opt/usr/clock-tools/btcl
"$SDB" -s "$DEV" shell 'mkdir -p /opt/usr/clock-tools' >/dev/null 2>&1
"$SDB" -s "$DEV" push "$BIN" "$REMOTE" >/dev/null 2>&1 || { echo "push failed" >&2; exit 1; }
"$SDB" -s "$DEV" shell "chmod 755 $REMOTE" >/dev/null 2>&1
"$SDB" -s "$DEV" shell "$REMOTE $*" 2>&1 | tr -d '\r'
