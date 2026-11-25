#!/bin/sh
# Draw the Weather widget's picker tile (res/wx-preview.png).
#
# Same reasoning as the Music tile: <support-size preview="..."> is what the
# widget picker shows, and it should show the widget -- a reading with its drawn
# icon -- not the launcher icon. ImageMagick only.
set -eu
cd "$(dirname "$0")"

DEG=$(printf '\302\260')      # UTF-8 degree sign, built here so the script
                              # does not depend on the file's own encoding

# sun with a halo behind a three-lobe cloud, in wxdraw.h's palette
magick -size 360x360 xc:black \
  -fill 'rgba(255,176,64,0.22)' -draw "circle 142,116 142,76" \
  -fill 'rgb(255,196,92)' -draw "circle 142,116 142,86" \
  -fill 'rgb(206,216,226)' \
  -draw "circle 166,146 166,128" \
  -draw "circle 198,138 198,116" \
  -draw "circle 224,150 224,134" \
  -draw "rectangle 148,146 234,170" \
  -draw "circle 160,170 160,159" \
  -draw "circle 222,170 222,159" \
  -font DejaVu-Sans -fill white -pointsize 62 -gravity north -annotate +0+198 "2$DEG" \
  -fill 'rgba(214,220,228,1)' -pointsize 15 -annotate +0+276 "Partly cloudy" \
  -fill 'rgba(140,148,158,1)' -pointsize 12 -annotate +0+304 "Berlin" \
  shared/res/wx-preview.png
mkdir -p shared/res/eng-US
cp shared/res/wx-preview.png shared/res/eng-US/wx-preview.png

echo "wrote $(pwd)/res/wx-preview.png"
