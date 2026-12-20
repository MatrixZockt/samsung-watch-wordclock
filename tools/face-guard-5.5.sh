#!/bin/sh
# Put the word clock face back when the watch's own colour customizer replaced it.
#
#   tools/face-guard-5.5.sh        # restore if needed; silent when healthy
#
# What happened on 16 Dec: Settings -> Watch faces -> Large -> colour belongs to
# Samsung's stock "Large" face, which owns the u6 slot. Choosing a colour makes
# com.samsung.watchface rebuild the slot from the ROM: it wrote its own
# watchface.xml, <pkg>_result.xml and icon over ours, and recorded the colour in
# /opt/usr/apps/.shared/com.samsung.watchface/data/result.xml. The dial fell back
# to the stock face and the word clock XML was no longer on the watch.
#
# Two halves keep that from being irreversible:
#   * the slot's three files are left read-only (chmod 555 dir, 444 files), so a
#     customizer run as `owner` cannot replace them;
#   * this script compares the slot with the reference copies in
#     /opt/usr/media/wc/.face and copies them back if anything did overwrite
#     them. tools/wxswap-keepalive.sh runs it every 20 s.
#
# The engine reloads a slot's XML only when the face is re-picked, so after a
# restore the dial may still show the stock face: pick Large once in
# Settings -> Watch faces.
set -u
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${FACE_DEV:-$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || exit 0

SLOT=com.samsung.watchface-galileo-u6
W=/opt/usr/apps/com.samsung.watchface/shared/data/watchlist/$SLOT
SH=/opt/usr/apps/.shared/com.samsung.watchface/data
BAK=/opt/usr/media/wc/.face
LOG="tmp/face-guard.log"
mkdir -p tmp
say() { printf '%s %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
# The timer runs this often: keep the log small.
tail -n 100 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"

state() { timeout 20 "$SDB" -s "$DEV" shell "$1" 2>&1 | tr -d '\r'; }

# 0 = every file matches its reference copy, 1 = something replaced them,
# 2 = there is no reference copy on the watch yet.
CHK="$(state "
W=$W; B=$BAK; SH=$SH; S=$SLOT
[ -f \$B/watchface.xml ] || { echo 2; exit 0; }
bad=0
for f in watchface.xml \${S}_result.xml \$S.png; do
  a=\$(md5sum \$W/\$f 2>/dev/null | awk '{print \$1}')
  b=\$(md5sum \$B/\$f 2>/dev/null | awk '{print \$1}')
  [ -n \"\$a\" ] && [ \"\$a\" = \"\$b\" ] || bad=1
done
if [ -f \$SH/result.xml ] && grep -q \$S \$SH/result.xml 2>/dev/null; then
  a=\$(md5sum \$SH/result.xml 2>/dev/null | awk '{print \$1}')
  b=\$(md5sum \$B/\${S}_result.xml 2>/dev/null | awk '{print \$1}')
  [ \"\$a\" = \"\$b\" ] || bad=1
fi
echo \$bad
" | tail -1)"

case "$CHK" in
  0) exit 0 ;;
  2) say "no reference copy in $BAK on the watch (install once with tools/face-install-5.5.sh)"; exit 0 ;;
esac

# Put the reference files back, then lock the slot again.
RESTORE="$(state "
W=$W; B=$BAK; SH=$SH; S=$SLOT
chmod 777 \$W 2>/dev/null
chmod 777 \$W/watchface.xml \$W/\${S}_result.xml \$W/\$S.png 2>/dev/null
cp \$B/watchface.xml \$W/watchface.xml &&
cp \$B/\${S}_result.xml \$W/\${S}_result.xml &&
cp \$B/\$S.png \$W/\$S.png || { echo restore-failed; exit 0; }
chmod 444 \$W/watchface.xml \$W/\${S}_result.xml \$W/\$S.png 2>/dev/null
chmod 555 \$W 2>/dev/null
if [ -f \$SH/result.xml ] && grep -q \$S \$SH/result.xml 2>/dev/null; then
  cp \$B/\${S}_result.xml \$SH/result.xml
fi
echo restored
" | tail -1)"

if [ "$RESTORE" = "restored" ]; then
  say "the colour customizer had replaced the word clock face files; restored them from $BAK (pick Large on the watch if the dial still shows the stock face)"
else
  say "FAILED to restore the word clock face files from $BAK: $RESTORE"
  exit 1
fi
