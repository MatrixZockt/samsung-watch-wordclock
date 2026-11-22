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
# images as R01/... because that was the original graft. Leave R01/ in place and
# every image 404s -> the loader silently falls back to the static preview and
# the dial stays black.
#
# The prefix is a RELATIVE TRAVERSAL into the persistent /opt tree, not the ROM
# theme code (U06/). Verified on the device: the engine resolves
# `../../../../../../opt/...` from res/theme/<CODE>/ and renders it, while an
# ABSOLUTE /opt path is rejected and gives a black face. That matters because
# the art then lives on the one partition that survives a reboot, so the face no
# longer needs the bind mount below to be visible.
ART_REL="../../../../../../opt/usr/apps/com.samsung.watchface/shared/res/theme/WC/"
sed "s|com.matrixzockt.wordclock|$U6|g; s|R01/|$ART_REL|g" "$W/watchface.xml" > "$W/watchface-$U6.xml"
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

# The combination firmware's engineering page (AIRCOMMAND / PDA / BATT_LEVEL) is
# drawn by org.tizen.idle-clock-digital, which w-home runs as its idle/AOD clock.
# Two things are needed, and only together:
#   1. point the idle clock provider at the watch face, or the engineering app is
#      what the screen falls back to (and killing it leaves a dead black screen);
#   2. bind /bin/true over that app's binary so a relaunch can never paint the
#      page again — the page is a stale layer that survives killing the process,
#      so the only clean state is one where it never drew.
vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface >/dev/null 2>&1
vconftool set -f -t int memory/idle-screen/is_idle_screen_launched 0 >/dev/null 2>&1
if ! mountpoint -q /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital; then
  mount --bind /bin/true /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital 2>/dev/null
fi
for p in $(ps -ef | grep "org.tizen.idle-clock-digital/bin" | grep -v grep | awk '{print $2}'); do
  kill -KILL "$p" 2>/dev/null
done

# A journal left by a hard kill makes watchface-service fail every 10 s.
rm -f /opt/dbspace/.clock_list_order.db-journal

# Home and its loader take ~10 s to come back; the panel keeps the last frame
# until then, which looks exactly like a face that failed to load. The reload is
# retried because it races the idle clock: if that app still owns the clock
# window when home restarts, home lands on its dashboard page and never creates
# the watchface page (so no loader, black panel, stock dial).
# NB: never test the loader with `pidof watchface-loader` — the kernel truncates the
# task name to 15 chars, so pidof answers nothing even while it is running and the
# old loop declared success with a stock face on screen.
loader_running() { ps -ef 2>/dev/null | grep -q '[w]atchface-loader/bin\|[w]atchface-loader'; }
selected_is_ours() {
  vconftool get -f -t string file/private/com.samsung.watchface/watchface_name 2>/dev/null \
    | grep -q "$U6"
}

# Right after a boot w-home may not exist yet: killing "it" is then a no-op, no
# loader is ever created and the fresh w-home rewrites the idle provider behind us.
# Waiting for it here is what turns a failed first attempt into a working one.
w=0
while [ "$w" -lt 40 ] && [ -z "$(pidof w-home)" ]; do sleep 1; w=$((w + 1)); done

# Always reload at least once, even when everything already looks healthy: the
# engineering page is a stale layer, and only a full w-home restart with the
# engineering app neutered gets it off the panel.
ATTEMPT=0
while :; do
  ATTEMPT=$((ATTEMPT + 1))
  vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface >/dev/null 2>&1
  if ! mountpoint -q /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital; then
    mount --bind /bin/true /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital 2>/dev/null
  fi
  for p in $(ps -ef | grep "org.tizen.idle-clock-digital/bin" | grep -v grep | awk '{print $2}'); do
    kill -KILL "$p" 2>/dev/null
  done
  kill -KILL $(pidof watchface-loader) 2>/dev/null
  kill -KILL $(pidof w-home) 2>/dev/null
  i=0
  while [ "$i" -lt 20 ] && ! loader_running; do sleep 1; i=$((i + 1)); done
  sleep 3   # the engine silently reverts the selection to a stock face if the
            # face cannot be built, so give it a moment before checking
  loader_running && selected_is_ours && break
  [ "$ATTEMPT" -ge 3 ] && break
  sleep 3
done

# Last word on the idle provider: the w-home that comes back during the reload
# above re-writes it to the engineering clock a second or two later, and that flip
# costs a whole second apply. Setting it after home has settled stops the flip.
vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface >/dev/null 2>&1
for p in $(ps -ef | grep "org.tizen.idle-clock-digital/bin" | grep -v grep | awk '{print $2}'); do
  kill -KILL "$p" 2>/dev/null
done
sleep 2

# art_bind is belt-and-braces now (the XML points at /opt directly); xml_imgs
# counts the traversal references, which is what actually has to be right.
echo "art_bind=$(mount | grep -c 'res/theme/U06') xml_imgs=$(grep -c 'theme/WC/' "$U/watchface.xml") stale_prefix=$(grep -c 'R01/' "$U/watchface.xml") icon=$(ls -l "$U/$U6.png" | awk '{print $5}')"
vconftool get -f -t string file/private/com.samsung.watchface/watchface_name | tail -1
date "+%H:%M %Z"
