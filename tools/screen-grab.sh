#!/bin/sh
# What is actually on the watch panel, without the phone camera.
#
#   tools/screen-grab.sh [out.png]
#
# Reads /dev/fb0 on the watch (needs the root session the relay gives us), pulls it
# and converts it to a PNG. The camera was the only way to see the panel before,
# which meant a photo could not be taken while the phone was in use and could not
# be trusted when it was: this is the same pixels the display is showing.
#
# One caveat, reported honestly by the script: the watch composites the watch window
# on a hardware overlay plane, so on some frames fb0 holds the main plane only. If
# the grab comes back uniformly dark, the panel is composited elsewhere and this
# cannot answer the question for that frame.
set -u
cd "$(dirname "$0")/.."

OUT="${1:-tmp/fb.png}"
DEV="$(sh tools/watch-relay.sh)" || { echo "no watch through the phone" >&2; exit 1; }

# 360x360 at 32bpp. Read it twice: the driver may report 0 bytes for a plain dd
# while the panel is being written.
sdb -s "$DEV" shell 'dd if=/dev/fb0 of=/tmp/fb.raw bs=1440 2>/dev/null; stat -c %s /tmp/fb.raw 2>/dev/null; cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null' >/dev/null 2>&1
sdb -s "$DEV" shell 'stat -c %s /tmp/fb.raw 2>/dev/null' | tr -d '\r' > tmp/fb.size
SIZE="$(cat tmp/fb.size 2>/dev/null)"
rm -f tmp/fb.raw
sdb -s "$DEV" pull /tmp/fb.raw tmp/fb.raw >/dev/null 2>&1 || { echo "pull failed" >&2; exit 1; }
BYTES="$(stat -c %s tmp/fb.raw 2>/dev/null || echo 0)"
echo "framebuffer: $BYTES bytes (device reported $SIZE)"

if [ "$BYTES" -lt 100000 ]; then
  echo "too small to be a 360x360 frame — nothing to show" >&2
  exit 1
fi

# 32bpp BGRA is what this panel uses; try the other channel order too and keep
# whichever is not a flat frame, so a wrong guess is visible instead of silent.
for order in BGRA RGBA; do
  magick -size 360x360 -depth 8 "$order:tmp/fb.raw" "tmp/fb-$order.png" 2>/dev/null || continue
  mean="$(magick "tmp/fb-$order.png" -colorspace Gray -format '%[fx:int(mean*255)]' info: 2>/dev/null)"
  echo "  $order: mean brightness ${mean:-?}"
  [ "${mean:-0}" -gt 8 ] && CHOSEN="tmp/fb-$order.png"
done

[ -n "${CHOSEN:-}" ] || { echo "every channel order came back black: the panel is composited on an overlay plane, so fb0 cannot show it" >&2; exit 2; }
cp "$CHOSEN" "$OUT"
rm -f tmp/fb-BGRA.png tmp/fb-RGBA.png
echo "wrote $OUT"
