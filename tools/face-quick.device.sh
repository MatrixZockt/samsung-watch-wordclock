#!/bin/sh
# Runs ON THE WATCH (pushed by watch-repair.sh). The fast path for a boot.
#
# A cold boot leaves the face itself intact — the art and the XML are on /opt and
# the selection survives — but the firmware rewrites the idle-clock provider to
# org.tizen.idle-clock-digital, so home launches the engineering clock a few
# seconds in and its yellow/blue PDA page lands on top of the dial.
#
# This undoes exactly that and nothing else: no art copying, no XML rewrite, just
# provider + neuter + the one home restart that clears the page. Seconds, not the
# ~20 s a full reinstall takes, which is what the ugly flash is made of.
echo -n "System::Privileged" > /proc/self/attr/current 2>/dev/null

vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface >/dev/null 2>&1

if ! mountpoint -q /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital; then
  mount --bind /bin/true /usr/apps/org.tizen.idle-clock-digital/bin/idle-clock-digital 2>/dev/null
fi
for p in $(ps -ef | grep "org.tizen.idle-clock-digital/bin" | grep -v grep | awk '{print $2}'); do
  kill -KILL "$p" 2>/dev/null
done

# the page is a stale layer: only a full home restart takes it off the panel
kill -KILL $(pidof w-home) 2>/dev/null
i=0
while [ "$i" -lt 15 ] && [ -z "$(ps -ef | grep '[w]atchface-loader')" ]; do sleep 1; i=$((i + 1)); done
sleep 2

# last word, after the fresh home has had its say
vconftool set -f -t string db/wms/clocks_set_idle com.samsung.watchface >/dev/null 2>&1
vconftool get -f -t string db/wms/clocks_set_idle | tail -1
