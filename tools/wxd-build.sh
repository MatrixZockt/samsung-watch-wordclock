#!/bin/sh
# Build wxd (tools/wxd.c): the on-watch file-change weather trigger.
#
#   tools/wxd-build.sh          # watch binary (tools/bin/wxd) and PC binary (tmp/wxd-pc)
#   tools/wxd-build.sh watch    # watch binary only
#   tools/wxd-build.sh pc       # PC binary only (for tools/wxd-test.sh)
set -eu
cd "$(dirname "$0")/.."

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
RS="$SDK/platforms/tizen-4.0/wearable/rootstraps/wearable-4.0-device.core"
CC="$SDK/tools/arm-linux-gnueabi-gcc-4.9/bin/arm-linux-gnueabi-gcc"

want_watch=1
want_pc=1
case "${1:-}" in
  watch) want_pc=0 ;;
  pc) want_watch=0 ;;
esac

if [ "$want_watch" = 1 ]; then
  [ -x "$CC" ] || { echo "no cross toolchain at $CC" >&2; exit 1; }
  mkdir -p tools/bin
  # Same flags as tools/bt-cli.sh: soft-float, PIE, link what the 4.0 watch has.
  "$CC" --sysroot="$RS" -march=armv7-a -mfpu=vfpv3 -mfloat-abi=softfp -fPIE -pie \
    -std=gnu99 -O2 -o tools/bin/wxd tools/wxd.c
  chmod 755 tools/bin/wxd
  echo "built tools/bin/wxd"
fi
if [ "$want_pc" = 1 ]; then
  mkdir -p tmp
  gcc -std=gnu99 -O2 -Wall -Wextra -o tmp/wxd-pc tools/wxd.c
  echo "built tmp/wxd-pc"
fi
