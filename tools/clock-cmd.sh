#!/bin/sh
# Send one action to the Clock app and show what it did.
#
#   tools/clock-cmd.sh probeall
#   tools/clock-cmd.sh mode:timer
#   tools/clock-cmd.sh probe:180,54
#
# The app reads data/cmd.txt one line at a time and deletes it. sdb writes files
# labelled User::Shell and the app runs as User::Pkg::org.matrix.clock, and SMACK
# refuses the read -- the file sits there forever and the app looks deaf. The
# file is therefore relabelled to the app's own domain on the way in.
#
# This is the control channel, not the UI: taps are the UI. Use it to drive a
# check (see "probeall") when a finger is not on the watch.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh or tools/watch-relay.sh" >&2; exit 1; }

DATA=/opt/usr/apps/org.matrix.clock/data
LOG=$DATA/clock.txt
BEFORE="$(timeout 10 "$SDB" -s "$DEV" shell "wc -l < $LOG" 2>/dev/null | tr -d '\r ')"

# sdb shell does not reliably pass stdin through, so the line is staged as a
# file, pushed, then moved and relabelled on the watch.
printf '%s\n' "$*" > tmp/clock-cmd.txt
timeout 20 "$SDB" -s "$DEV" push tmp/clock-cmd.txt /opt/usr/clock-tools/cmd.txt >/dev/null 2>&1 || {
  echo "could not stage the command" >&2; exit 1; }
timeout 15 "$SDB" -s "$DEV" shell "cp /opt/usr/clock-tools/cmd.txt $DATA/cmd.txt; chsmack -a User::Pkg::org.matrix.clock $DATA/cmd.txt" || {
  echo "could not queue the command" >&2; exit 1; }

sleep 2
timeout 15 "$SDB" -s "$DEV" shell "tail -n +${BEFORE:-1} $LOG" 2>&1 | tr -d '\r' | grep -v '^$'
