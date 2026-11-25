#!/bin/sh
# Send one command to the Weather app and show what it did.
#
#   tools/wx-cmd.sh probe       # tap every control on the main screen
#   tools/wx-cmd.sh probegeo    # stand-in hits, open the picker, tap its rows
#   tools/wx-cmd.sh refresh
#   tools/wx-cmd.sh back
#
# Same SMACK trap as the Clock app: a file written over sdb is labelled
# User::Shell and the app (User::Pkg::org.matrix.wx) cannot read it, silently.
# The queue file is relabelled to the app's own domain on the way in.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh or tools/watch-relay.sh" >&2; exit 1; }

DATA=/opt/usr/apps/org.matrix.wx/data
LOG=$DATA/loc.txt
BEFORE="$(timeout 10 "$SDB" -s "$DEV" shell "wc -l < $LOG" 2>/dev/null | tr -d '\r ')"

printf '%s\n' "$*" > tmp/wx-cmd.txt
timeout 20 "$SDB" -s "$DEV" push tmp/wx-cmd.txt /opt/usr/clock-tools/wxcmd.txt >/dev/null 2>&1 || {
  echo "could not stage the command" >&2; exit 1; }
timeout 15 "$SDB" -s "$DEV" shell "cp /opt/usr/clock-tools/wxcmd.txt $DATA/cmd.txt; chsmack -a User::Pkg::org.matrix.wx $DATA/cmd.txt" || {
  echo "could not queue the command" >&2; exit 1; }

sleep 2
timeout 15 "$SDB" -s "$DEV" shell "tail -n +${BEFORE:-1} $LOG" 2>&1 | tr -d '\r' | grep -v '^$'
