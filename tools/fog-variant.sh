#!/bin/sh
# Pick a fog design for the word clock.
#
#   tools/fog-variant.sh              # list the designs and what is on the dial
#   tools/fog-variant.sh banks        # put that design on the dial
#   tools/fog-variant.sh --draw       # redraw every design (tools/fog-art.py)
#
# The designs come from tools/fog-art.py. Four of them are strips -- the pane
# mists over and the mist moves, which the face engine plays by itself -- and
# `ground`/`veil` are single stills. `mixed` is the light one, kept under 2.5 %
# of the pane so the words read as being inside the mist, not behind a film.
#
# Applying a design uploads its art to the watch, records the choice in
# `.fogdesign`, and lets tools/season.sh put it under the words. The engine
# re-reads art live, so a swap needs no reinstall: the XML names `fog_000..047`
# and season.sh fills those names from the chosen design (or with the blank
# frame when the sky is not foggy).
set -u
cd "$(dirname "$0")/.."

ART="/opt/usr/media/wc"
OUT="wordclock/theme/out/com.matrixzockt.wordclock"
SDB="$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")"
DEV="$("$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
STYLES="banks drift ground wisps mixed veil"
ANIMATED="banks drift wisps mixed"

say() { printf '%s\n' "$*"; }

# The art files are the tool's output, so a missing one is simply not drawn yet.
designs() {
  for s in $STYLES; do
    [ -f "$OUT/fog_${s}_on.png" ] && printf '%s\n' "$s"
  done
}

# Mean opacity out of 255: the amount of haze, equal by design so the choice is
# about structure and not about how dark the pane gets.
haze() {
  magick "$OUT/fog_${1}_on.png" -alpha extract -format '%[fx:mean*255]' info: \
    2>/dev/null | awk '{printf "%.1f", $1}'
}

# Identity is the PIXELS, not the file: magick does not encode the same pixels
# to the same PNG bytes twice, so an md5 of the file reports "different" after a
# rebuild of art that is the same picture.
pxmd5() {
  magick "$1" -alpha on -depth 8 rgba:- 2>/dev/null | md5sum | awk '{print $1}'
}

# `sdb pull`, not `sdb shell cat`: the shell translates CR, which corrupts an
# image on the way out (it then reads as "improper image header").
pull_live() {
  mkdir -p tmp
  rm -f tmp/fog-live.png
  [ -n "${DEV:-}" ] || return 1
  timeout 60 "$SDB" -s "$DEV" pull "$ART/fog_000.png" tmp/fog-live.png \
    >/dev/null 2>&1
  [ -s tmp/fog-live.png ] || return 1
}

on_dial() {
  pull_live || return 0
  live="$(pxmd5 tmp/fog-live.png)"
  for s in $(designs); do
    [ "$(pxmd5 "$OUT/fog_${s}_on.png")" = "$live" ] && { printf '%s\n' "$s"; return; }
  done
}

if [ "${1:-}" = "--draw" ]; then
  exec python3 tools/fog-art.py "$OUT"
fi

if [ "${1:-}" = "list" ] || [ "${1:-}" = "" ]; then
  ON="$(on_dial)"
  if [ -z "${DEV:-}" ]; then
    say "watch: not on sdb (the list is still right, nothing to compare)"
  elif [ -z "$ON" ]; then
    say "watch: none of the designs -- the dial has the blank fog frames"
  else
    say "watch: $ON"
  fi
  for s in $(designs); do
    mark=" "
    [ "$s" = "$ON" ] && mark="*"
    case " $ANIMATED " in
      *" $s "*) kind="moving" ;;
      *) kind="still " ;;
    esac
    say " $mark $s	$kind	haze $(haze "$s")/255  $OUT/fog_${s}_on.png"
  done
  say ""
  say "apply one with: tools/fog-variant.sh <design>"
  exit 0
fi

STYLE="$1"
case " $(designs | tr '\n' ' ') " in
  *" $STYLE "*) ;;
  *)
    say "unknown design \"$STYLE\" -- have: $(designs | tr '\n' ' ')"
    say "redraw them with: tools/fog-variant.sh --draw"
    exit 2
    ;;
esac

[ -n "${DEV:-}" ] || {
  say "no watch on sdb: run tools/watch-connect.sh first"; exit 1; }

# One transfer, not three hundred: the strip is 300 frames, and 300 separate
# pushes over the relay is a minute of round trips for the same bytes.
#
# The list is built on ONE line. Split over two, `ls` was two commands -- the
# second ran as `fog_mixed_[0-9][0-9][0-9].png` with its output going nowhere --
# so the tar held only `_on.png`. Every push then reported success and only
# replaced the still, while the 300 live frames stayed the old art, and the
# verification below said "the dial is holding nothing" for a reason that looked
# like a pull failure.
say "uploading $STYLE"
rm -f tmp/fog-upload.tgz
FILES="$(cd "$OUT" && ls fog_${STYLE}_on.png fog_${STYLE}_[0-9][0-9][0-9].png 2>/dev/null)"
[ -n "$FILES" ] || { say "nothing to upload for $STYLE -- draw it first"; exit 1; }
# shellcheck disable=SC2086  # the list is meant to split into filenames
tar czf tmp/fog-upload.tgz -C "$OUT" $FILES || {
  say "nothing to upload for $STYLE -- draw it first"; exit 1; }
timeout 420 "$SDB" -s "$DEV" push tmp/fog-upload.tgz "$ART/fog-upload.tgz" \
  >/dev/null 2>&1 || { say "PUSH FAILED: $ART/fog-upload.tgz"; exit 1; }
OUT_T="$(timeout 420 "$SDB" -s "$DEV" shell \
  "cd $ART && tar xzf fog-upload.tgz && rm -f fog-upload.tgz && echo unpacked" \
  | tr -d '\r')"
case "$OUT_T" in
  *unpacked*) ;;
  *) say "REFUSED: the artwork did not unpack on the watch ($OUT_T)"; exit 1 ;;
esac
rm -f tmp/fog-upload.tgz

# Remember the choice: the 15-minute weather tick re-copies the strip from this
# name, so a design survives the next fog.
timeout 60 "$SDB" -s "$DEV" shell \
  "printf '%s\\n' '$STYLE' > $ART/.fogdesign" >/dev/null 2>&1

say "applying"
sh tools/season.sh --refresh 2>&1 | grep -v '^(' | sed 's/^/  /'

# Proof: frame 0 on the dial must be this design's frame 0, not the stamp's
# opinion of it.
ON="$(on_dial)"
if [ "$ON" = "$STYLE" ]; then
  say "dial now holds $STYLE"
else
  say "REFUSED: the dial is holding \"${ON:-nothing}\" after the swap"
  exit 1
fi

# Fog off the dial cannot show the design at all: turning it on is a preview, so
# say so, because the next tick puts the weather back.
if [ "$(timeout 20 "$SDB" -s "$DEV" shell "cat $ART/.fog 2>/dev/null" \
        | tr -d '\r')" != "1" ]; then
  say "fog is not the sky right now -- showing it: sh tools/season.sh fog"
  sh tools/season.sh fog 2>&1 | grep -v '^(' | sed 's/^/  /'
  sh tools/season.sh --refresh 2>&1 | grep -v '^(' | sed 's/^/  /'
fi
