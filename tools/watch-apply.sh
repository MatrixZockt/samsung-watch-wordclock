#!/bin/sh
# Install / re-install the word clock as a NORMAL, SWITCHABLE watch face.
#
# The face lives in the `com.samsung.watchface-galileo-u6` slot, so it appears
# in Settings -> Style next to the stock faces, with our dial as its thumbnail.
# `galileo-r1` is left stock ("Tomcat"), so switching back is just picking it in
# the same list.
#
# Why the slot graft: the engine only renders signed face packages. Grafting
# into an existing slot needs no signature, so the face behaves like any other.
#
# Everything except the files under /opt resets on reboot: re-run this after one.
set -e
cd "$(dirname "$0")/.."

DEV=/opt/usr/media/face-install.sh

# The watch address is discovered, never stored here: pass WATCH_IP, let
# tools/watch-connect.sh cache it in .watch-ip, or use the single authorised
# device sdb already knows about.
# Prefer a session that is already authorised over anything cached: the cache
# goes stale every time the watch joins a different network.
IP="$(sdb devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
IP="${IP%:26101}"
[ -n "$IP" ] || IP="${WATCH_IP:-$(cat .watch-ip 2>/dev/null)}"
[ -n "$IP" ] || { echo "no watch: run tools/watch-connect.sh first, or set WATCH_IP" >&2; exit 1; }

# sdb shell has a short command-length limit, so the real work is a pushed file.
# Every call is bounded: mid-reboot these can otherwise hang for minutes.
timeout 20 sdb push tools/face-install.device.sh "$DEV" >/dev/null || exit 1
timeout 120 sdb shell "chsmack -a User::Shell $DEV 2>/dev/null; sh $DEV"

# A reboot takes the face AND the weather loop. The face is what this script is
# for, so it also starts the loop if it is not running -- otherwise the dial comes
# back with a strip from whenever the watch was last on. Nothing on this firmware
# runs as `owner` at boot (no root; docs/AGENT-PLAYBOOK.md 6.9), so this is the
# manual half and tools/wxswap-timer.sh install is the automatic one.
timeout 90 sh tools/wxswap-keepalive.sh || true
