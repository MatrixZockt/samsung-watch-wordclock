#!/bin/sh
# Cross-compile a native watch app for the SM-R800's Tizen 4.0 wearable.
#
#   tools/watch-app-build.sh watch-apps/weather
#   tools/watch-app-build.sh watch-apps/music
#
# Needs Tizen Studio with the wearable-4.0 rootstrap and the GCC 4.9 cross
# toolchain (TIZEN_SDK, default ~/tizen-studio). Everything is linked soft-float,
# because that is what the watch's own binaries are (readelf: "soft-float ABI");
# a hard-float build would link fine here and then fail to run there.
#
# An app directory describes itself in build.conf (simple KEY=VALUE lines,
# sourced below):
#
#   BIN=muapp                       # executable name, must match exec= in the
#                                   # app's tizen-manifest.xml
#   PKGS="elementary capi-appfw-application capi-media-player"
#   WIDGET_BIN=wxwid                # optional: a second binary from widget/
#   WIDGET_PKGS="elementry ..."     # optional: defaults to PKGS + widget-appfw
#
# Without a build.conf the old weather layout is assumed, so an app that predates
# the file still builds.
#
# tools/tizen-pc holds empty .pc stubs for packages the 4.0 rootstrap never
# shipped (ecore-wayland, ecore-drm, eeze, ...). Without them pkg-config refuses
# to describe elementary at all.
set -eu
cd "$(dirname "$0")/.."

SDK="${TIZEN_SDK:-$HOME/tizen-studio}"
RS="$SDK/platforms/tizen-4.0/wearable/rootstraps/wearable-4.0-device.core"
CC="$SDK/tools/arm-linux-gnueabi-gcc-4.9/bin/arm-linux-gnueabi-gcc"
APP="${1:-}"

BIN="wxapp"
WIDGET_BIN="wxwid"
# capi-network-wifi-manager, not capi-network-wifi: the 4.0 manager symbols
# (wifi_manager_*) live in the former; the latter is the deprecated 2.x API.
PKGS="elementary capi-appfw-application capi-location-manager capi-network-wifi-manager libcurl"
WIDGET_PKGS=""

[ -n "$APP" ] || { echo "usage: $0 <app-dir>" >&2; exit 2; }
[ -d "$APP" ] || { echo "no such app: $APP" >&2; exit 2; }
# shellcheck disable=SC1090
[ -f "$APP/build.conf" ] && . "$APP/build.conf"
[ -x "$CC" ] || {
  echo "no cross toolchain at $CC" >&2
  echo "see docs/AGENT-PLAYBOOK.md section 11 for how to install just the pieces needed" >&2
  exit 1
}

export PKG_CONFIG_SYSROOT_DIR="$RS"
export PKG_CONFIG_PATH="$PWD/tools/tizen-pc:$RS/usr/lib/pkgconfig"

# Drop any -lX the rootstrap has no shared object for (libefl, libemotion):
# they are runtime dependencies of libelementary, not link-time ones, and the
# linker refuses the whole line if one of them is missing.
libs_for() {
  OUT=""
  for f in $(pkg-config --libs "$@"); do
    case "$f" in
      -l*)
        n="${f#-l}"
        if [ -e "$RS/usr/lib/lib$n.so" ] || [ -e "$RS/usr/lib/lib$n.a" ]; then
          OUT="$OUT $f"
        fi
        ;;
      *) OUT="$OUT $f" ;;
    esac
  done
  echo "$OUT -lm"
}

mkdir -p "$APP/bin"
CFLAGS="$(pkg-config --cflags $PKGS)"

# -fPIE/-pie: the widget launcher dlopens a widget binary instead of exec'ing
# it, and refuses a non-PIE executable with "cannot dynamically load". The app
# builds are harmless as PIE too, so both carry the flags.
# shellcheck disable=SC2086
"$CC" --sysroot="$RS" -std=gnu99 -march=armv7-a -mfpu=vfpv3 -mfloat-abi=softfp \
  -fPIE -pie -O2 -Wall $CFLAGS -I"$APP/src" -I"$PWD/watch-apps/theme" $(find "$APP/src" -name '*.c') \
  -o "$APP/bin/$BIN" $(libs_for $PKGS) -ldl
echo "built $APP/bin/$BIN"
readelf -h "$APP/bin/$BIN" | grep -E 'Machine|Flags'

if [ -d "$APP/widget" ] && [ -n "$WIDGET_BIN" ]; then
  [ -n "$WIDGET_PKGS" ] || WIDGET_PKGS="$PKGS capi-appfw-widget-application"
  # shellcheck disable=SC2086
  "$CC" --sysroot="$RS" -std=gnu99 -march=armv7-a -mfpu=vfpv3 -mfloat-abi=softfp \
    -fPIE -pie -O2 -Wall $(pkg-config --cflags $WIDGET_PKGS) -I"$APP/src" -I"$PWD/watch-apps/theme" $(find "$APP/widget" -name '*.c') \
    -o "$APP/bin/$WIDGET_BIN" $(libs_for $WIDGET_PKGS)
  echo "built $APP/bin/$WIDGET_BIN"
  readelf -h "$APP/bin/$WIDGET_BIN" | grep -E 'Machine|Flags'
fi
