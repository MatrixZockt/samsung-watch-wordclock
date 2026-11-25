#!/bin/sh
# Send one command to the Bluetooth app and show what it did.
#
#   tools/bt-cmd.sh visible
#   tools/bt-cmd.sh scan
#   tools/bt-cmd.sh bond 50:5E:3A:47:CE:C4
#
# Same control channel as tools/clock-cmd.sh: the app reads data/cmd.txt one line
# at a time and deletes it. An sdb-written file carries the shell's SMACK label
# and the app (User::Pkg::org.matrix.bt) is not allowed to read it, so the file
# is relabelled on the way in -- without that the app looks deaf while nothing
# is actually wrong with it.
set -eu
cd "$(dirname "$0")/.."

SDB="${SDB:-$(command -v sdb 2>/dev/null || echo "$HOME/.local/bin/sdb")}"
DEV="${WATCH_DEV:-$("$SDB" devices | awk '$2 == "device" {print $1; exit}')}"
[ -n "$DEV" ] || { echo "no watch on sdb: run tools/watch-connect.sh first" >&2; exit 1; }

DATA=/opt/usr/apps/org.matrix.bt/data
LOG=$DATA/bt.txt
BEFORE="$(timeout 10 "$SDB" -s "$DEV" shell "wc -l < $LOG" 2>/dev/null | tr -d '\r ')"
[ -n "$BEFORE" ] || BEFORE=0

printf '%s\n' "$*" > tmp/bt-cmd.txt
timeout 20 "$SDB" -s "$DEV" push tmp/bt-cmd.txt /opt/usr/clock-tools/btcmd.txt >/dev/null 2>&1 || {
  echo "could not stage the command" >&2; exit 1; }
timeout 15 "$SDB" -s "$DEV" shell \
  "cp /opt/usr/clock-tools/btcmd.txt $DATA/cmd.txt; chsmack -a User::Pkg::org.matrix.bt $DATA/cmd.txt" || {
  echo "could not queue the command" >&2; exit 1; }

sleep "${BT_CMD_WAIT:-3}"
timeout 15 "$SDB" -s "$DEV" shell "tail -n +${BEFORE} $LOG" 2>&1 | tr -d '\r' | grep -v '^$'
