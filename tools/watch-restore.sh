#!/bin/sh
# One command after a reboot: reconnect through the phone and put the word clock
# back.
#
# The watch's root filesystem is mounted read-only and cannot be remounted, so
# there is nowhere to install a boot hook and a cold boot always comes back on the
# stock dial. Everything the face needs lives on /opt, which survives, so the fix
# is an apply. See docs/AGENT-PLAYBOOK.md 6.9.
set -u
cd "$(dirname "$0")/.."

DEV="$(sh tools/watch-relay.sh)" || { echo "watch not reachable through the phone" >&2; exit 1; }
echo "sdb device: $DEV"

sh tools/watch-apply.sh

echo
echo "watch: $(sdb shell 'cat /sys/class/backlight/*/brightness' 2>/dev/null | tr -d '\r') brightness, loader $(sdb shell 'pidof watchface-loader' 2>/dev/null | tr -d '\r')"
