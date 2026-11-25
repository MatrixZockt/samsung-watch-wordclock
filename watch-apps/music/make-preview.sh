#!/bin/sh
# Draw the Music widget's picker tile (res/mu-preview.png).
#
# The watch's widget picker shows <support-size preview="...">, and a tile that
# is just the launcher icon reads as "another app". This draws what the widget
# itself draws -- a progress ring, a pause glyph, the track and the time -- so
# the tile looks like the thing it adds. ImageMagick only: no image library, and
# no font file has to travel inside the package.
set -eu
cd "$(dirname "$0")"

magick -size 360x360 xc:black \
  -stroke 'rgba(255,255,255,0.20)' -strokewidth 7 -fill none \
  -draw "circle 180,150 180,58" \
  -stroke 'rgba(255,255,255,0.95)' -strokewidth 7 \
  -draw "stroke-dasharray 290 288 circle 180,150 180,58" \
  -stroke none -fill white \
  -draw "rectangle 160,118 168,152" \
  -draw "rectangle 176,118 184,152" \
  -font DejaVu-Sans \
  -fill 'rgba(240,246,252,1)' -pointsize 19 -gravity north -annotate +0+254 "Over the Horizon" \
  -fill 'rgba(140,150,164,1)' -pointsize 13 -annotate +0+284 "1:12 / 3:34" \
  shared/res/mu-preview.png
mkdir -p shared/res/eng-US
cp shared/res/mu-preview.png shared/res/eng-US/mu-preview.png

echo "wrote $(pwd)/res/mu-preview.png"
