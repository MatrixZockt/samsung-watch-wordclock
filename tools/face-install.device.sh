#!/bin/sh
# Runs ON THE WATCH (pushed by watch-apply.sh). Never call directly from the host:
# sdb shell has a short command-length limit, which is why this is a file.
W=/opt/usr/apps/com.samsung.watchface/shared/res/theme/WC
U=/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/com.samsung.watchface-galileo-u6
R=/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/com.samsung.watchface-galileo-r1
RO="User::Pkg::com.samsung.watchface::RO"
SHARED="User::Pkg::com.samsung.watchface::SharedRO"
U6=com.samsung.watchface-galileo-u6

echo -n "System::Privileged" > /proc/self/attr/current 2>/dev/null

# writable for us while we install
chsmack -a "User::Shell" "$W" "$U" "$R" 2>/dev/null

# factory weight/battery labels
mount --bind /opt/usr/media/wc/bcf.so /usr/lib/libbincfg-factory.so 2>/dev/null

# art into the u6 slot. Unmount in a loop first: mount --bind on an
# already-bound path stacks, and four stacked copies is four binds nobody meant.
umount /usr/apps/com.samsung.watchface/res/theme/R01 2>/dev/null
ART=/usr/apps/com.samsung.watchface/res/theme/U06
while mountpoint -q "$ART" 2>/dev/null; do umount "$ART" || break; done
mount --bind "$W" "$ART"

# face XML, retargeted to this slot.
# BOTH substitutions matter: the clock-type, and the image prefix. gen.py emits
# images as R01/... because that was the original graft; the art dir for this
# slot is U06. Leave R01/ in place and every image 404s -> the loader silently
# falls back to the static preview and the dial stays black.
sed "s|com.matrixzockt.wordclock|$U6|g; s|R01/|U06/|g" "$W/watchface.xml" > "$W/watchface-$U6.xml"
chsmack -a "$RO" "$W/watchface-$U6.xml"
cp "$W/watchface-$U6.xml" "$U/watchface.xml"
chown owner:system_share "$U/watchface.xml"
chsmack -a "$SHARED" "$U/watchface.xml"

# our dial as the picker thumbnail
cp "$W/com.matrixzockt.wordclock.png" "$U/$U6.png"
chown owner:system_share "$U/$U6.png"
chsmack -a "$SHARED" "$U/$U6.png"

# our own preview description (DisplayName + no stock complications)
sed "s|com.matrixzockt.wordclock|$U6|g" "$W/com.matrixzockt.wordclock_result.xml" > "$W/${U6}_result.xml"
chsmack -a "$RO" "$W/${U6}_result.xml"
cp "$W/${U6}_result.xml" "$U/${U6}_result.xml"
chown owner:system_share "$U/${U6}_result.xml"
chsmack -a "$SHARED" "$U/${U6}_result.xml"

# our dial as the thumbnail in Settings -> Watch faces (ROM icon, bound)
cp "$W/com.matrixzockt.wordclock.png" /opt/usr/media/wc/u6icon.png
chsmack -a "$RO" /opt/usr/media/wc/u6icon.png
mount --bind /opt/usr/media/wc/u6icon.png \
  /usr/apps/com.samsung.watchface/shared/res/watchlist/$U6/$U6.png

# r1 back to stock
cp /usr/apps/com.samsung.watchface/shared/res/watchlist/com.samsung.watchface-galileo-r1/watchface.xml "$R/watchface.xml"
chown owner:system_share "$R/watchface.xml"
chsmack -a "$SHARED" "$R/watchface.xml"

# labels back
chsmack -a "$RO" "$W" 2>/dev/null
chsmack -a "$SHARED" "$U" 2>/dev/null
chsmack -a "$SHARED" "$R" 2>/dev/null

# select + reload
vconftool set -f -t string file/private/com.samsung.watchface/watchface_name "$U6" >/dev/null 2>&1
vconftool set -f -t string db/setting/timezone "+1:00" >/dev/null 2>&1
kill -KILL $(pidof watchface-loader) 2>/dev/null
kill -KILL $(pidof w-home) 2>/dev/null

# art_bind should be exactly 1 and xml_ok equals the number of images the XML
# references under this slot's prefix (all 61 of them live in $W).
echo "art_bind=$(mount | grep -c 'res/theme/U06') xml_imgs=$(grep -c "U06/" "$U/watchface.xml") stale_prefix=$(grep -c 'R01/' "$U/watchface.xml") icon=$(ls -l "$U/$U6.png" | awk '{print $5}')"
vconftool get -f -t string file/private/com.samsung.watchface/watchface_name | tail -1
date "+%H:%M %Z"
