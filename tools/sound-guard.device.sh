#!/bin/sh
# watch-sound-guard - runs on the watch, as root, from a systemd unit.
#
# The rule it enforces: when the watch is set to vibrate or silent, no
# application may produce sound - not ours, not Samsung's, not a future one.
# Apps normally only quieten their own stream, and a media/alarm stream is
# allowed to play over the ringer's "vibrate" setting, which is exactly the hole
# this closes: the hardware sink itself is muted, so every stream on the watch
# goes silent regardless of what the app asked for.
#
# The watch keeps that switch in vconf: db/setting/sound/sound_on. False means
# vibrate (if db/setting/sound/vibration_on is also True) or silent.
#
# Muting is idempotent and re-applied to every sink, because PulseAudio
# re-creates sinks (a call, a reboot of pulseaudio) with mute off.
KEY=db/setting/sound/sound_on
LOG=/opt/usr/media/sound-guard.log
SINK_LOG=/opt/usr/media/sound-guard.sinks

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG"
    # keep the file from growing without bound on a watch
    if [ "$(wc -l < "$LOG" 2>/dev/null || echo 0)" -gt 500 ]; then
        tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
}

# "True" -> sound allowed; anything else, including a failed read, -> no sound.
sound_on() {
    out=$(vconftool get "$KEY" 2>/dev/null)
    case "$out" in
        *"value = True"*) return 0 ;;
        *"value = False"*) return 1 ;;
        *) return 1 ;;
    esac
}

set_mute() {
    # $1 = 1 mute, 0 unmute. Applies to every sink, by name.
    for s in $(pactl list short sinks 2>/dev/null | awk '{print $2}'); do
        pactl set-sink-mute "$s" "$1" >/dev/null 2>&1
    done
}

current_mute() {
    # every sink muted -> "yes"; any unmuted -> "no"
    # busybox grep has no \s, so match the word itself.
    out=$(pactl list short sinks >/dev/null 2>&1 && pactl list sinks 2>/dev/null \
          | grep 'Mute:' | awk '{print $2}' | sort -u)
    [ -n "$out" ] || { echo unknown; return; }
    if [ "$out" = "yes" ]; then echo yes; else echo no; fi
}

# At boot this runs before PulseAudio has a socket; muting has to wait for it.
for i in $(seq 1 60); do
    pactl info >/dev/null 2>&1 && break
    sleep 1
done

log "start: guarding $KEY (pulse: $(pactl info >/dev/null 2>&1 && echo up || echo down))"
applied=""
while true; do
    if sound_on; then
        want=no
    else
        want=yes
    fi

    # Re-assert on a change (so the log stays readable), and also once a minute
    # in case something else unmuted the sink behind our back.
    now=$(date +%s)
    if [ "$want" != "$applied" ] || [ $((now % 60)) -lt 2 ]; then
        if [ "$want" = yes ]; then
            set_mute 1
        else
            set_mute 0
        fi
        got=$(current_mute)
        if [ "$want" != "$applied" ] || [ "$got" != "$want" ]; then
            log "sound_on=$([ "$want" = no ] && echo yes || echo no) mute=$got"
            pactl list short sinks > "$SINK_LOG" 2>/dev/null
        fi
        applied="$want"
    fi
    sleep 2
done
