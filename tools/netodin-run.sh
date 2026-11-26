#!/usr/bin/env bash
# Drive NetOdin3 from a script: headless X server + typed file paths.
#
#   tools/netodin-run.sh start            # Xvfb :77 + NetOdin (log: /tmp/netodin.log)
#   tools/netodin-run.sh slot BL  <file>  # load a firmware part into BL/AP/CSC
#   tools/netodin-run.sh slot AP  <file>
#   tools/netodin-run.sh slot CSC <file>
#   tools/netodin-run.sh start-flash      # press Start
#   tools/netodin-run.sh shot [png]       # screenshot the whole virtual screen
#   tools/netodin-run.sh stop
#
# Why this exists (both problems were observed, not guessed):
#
#  * NetOdin's picker is Wine's classic shell dialog, which faults on this
#    prefix ("Unhandled page fault on read access to 00000000") once its shell
#    browser is used, taking NetOdin down with it. So the picker is never
#    browsed: it is opened, the full path is typed into "File name:", Enter.
#
#  * This desktop's WM steals input focus back to the app window, so keystrokes
#    never reached the dialog. On its own Xvfb display there is no WM: windows
#    land at fixed coordinates, nothing steals focus, and everything is
#    capturable. NetOdin sits at 195,222 (890x606) at 1280x1024 — the click
#    coordinates below depend on that, so do not resize the screen.
#
#  * A path with a space in it never commits in that dialog: typing
#    Z:\home\matrix\My Projects\...\BL_....tar.md5 leaves the picker open
#    through both Enter and a click on Open, while the same file reached via
#    /tmp/fw-flash (no spaces) loads at once. Files are therefore symlinked
#    into a space-free staging directory and that path is the one typed.
#
# The watch side is unchanged: the watch must be in Download (wireless) AP mode
# and this PC joined to its AP (tools/flash-combo.sh join). Wireless download
# cannot change the PIT, so Re-Partition must stay off (NetOdin3.ini does that).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
export WINEPREFIX="$HOME/.wine-netodin"
export WINEDEBUG="${WINEDEBUG:--all}"
DISP=":77"
SCREEN="1280x1024x24"
LOG="/tmp/netodin.log"
XVFB_PID="/tmp/netodin-xvfb.pid"

# UI coordinates in the 1280x1024 screen (no window manager, so they are stable).
SLOT_Y_BL=508; SLOT_Y_AP=546; SLOT_Y_CSC=621
SLOT_X=624
FILENAME_X=690; FILENAME_Y=727
OPEN_X=870; OPEN_Y=754
START_X=712; START_Y=800
STAGE="${FWFLASH_STAGE:-/tmp/fw-flash}"

say() { printf '%s\n' "$*"; }

xvfb_up() { pgrep -f "Xvfb $DISP " >/dev/null 2>&1; }

start() {
  xvfb_up || {
    nohup setsid Xvfb "$DISP" -screen 0 "$SCREEN" -ac -nolisten tcp \
      >/tmp/netodin-xvfb.log 2>&1 &
    printf '%s\n' "$!" > "$XVFB_PID"
    sleep 2
  }
  xvfb_up || { say "REFUSED: Xvfb $DISP did not start; see /tmp/netodin-xvfb.log"; return 1; }

  # A stale instance would hold the TCP port the watch connects to.
  pkill -f 'NetOdin3\.exe' 2>/dev/null && sleep 2
  : > "$LOG"
  # NetOdin reads NetOdin3.ini from the *current directory*: launched from
  # anywhere else it shows a Korean "NetOdin3.ini ..." warning and quits.
  pushd "$HERE/netodin" >/dev/null || return 1
  nohup setsid env DISPLAY="$DISP" wine NetOdin3.exe >>"$LOG" 2>&1 &
  popd >/dev/null || true

  for _ in $(seq 1 30); do
    [ -n "$(window)" ] && break
    sleep 1
  done
  [ -n "$(window)" ] || { say "REFUSED: NetOdin window never appeared; see $LOG"; return 1; }
  say "NetOdin is up on $DISP"
}

window() {
  DISPLAY="$DISP" xdotool search --name '^NetOdin3' 2>/dev/null | head -1
}

# Point the keyboard at NetOdin. Without a WM nothing else ever does.
focus() {
  local w; w="$(window)"
  [ -n "$w" ] && DISPLAY="$DISP" xdotool windowfocus "$w" 2>/dev/null
}

# Somewhere without spaces: see the header note. Symlinks, so no copying.
stage() {
  local abs; abs="$(readlink -f "$1")"
  mkdir -p "$STAGE"
  # Absolute target: a relative one would resolve inside $STAGE and dangle,
  # which NetOdin reports as "md5 error! Binary is invalid".
  ln -sfn "$abs" "$STAGE/$(basename "$abs")"
  printf '%s\n' "$STAGE/$(basename "$abs")"
}

dialog() { DISPLAY="$DISP" xdotool search --name '^Open$' 2>/dev/null | head -1; }

slot() {  # slot <BL|AP|CSC> <file>
  local name="$1" file="$2" y staged
  case "$name" in
    BL)  y=$SLOT_Y_BL  ;;
    AP)  y=$SLOT_Y_AP  ;;
    CSC) y=$SLOT_Y_CSC ;;
    *) say "usage: $0 slot BL|AP|CSC <file>"; return 2 ;;
  esac
  [ -f "$file" ] || { say "REFUSED: no such file: $file"; return 1; }
  staged="$(stage "$file")"
  focus

  # Open the picker with a click on the slot button, then type into "File name:".
  DISPLAY="$DISP" xdotool mousemove "$SLOT_X" "$y" click 1
  sleep 3
  DISPLAY="$DISP" xdotool mousemove "$FILENAME_X" "$FILENAME_Y" click 1
  sleep 1
  # One paste-like burst: the first keystrokes after a click can be swallowed
  # while the field takes focus, and the field scrolls, so judge by the tail.
  DISPLAY="$DISP" xdotool type --delay 35 -- "$(winepath_p "$staged")"
  sleep 1
  DISPLAY="$DISP" xdotool key --clearmodifiers Return
  sleep 3
  if [ -n "$(dialog)" ]; then
    DISPLAY="$DISP" xdotool mousemove "$OPEN_X" "$OPEN_Y" click 1
    sleep 4
  fi
  [ -z "$(dialog)" ] || { say "REFUSED: picker would not accept $(basename "$file")"; return 1; }
  say "loaded into $name: $(basename "$file")"
}

# Z:\-style path, because the picker's filename field is a Windows control.
winepath_p() { printf 'Z:%s\n' "$(printf '%s' "$1" | sed 's|/|\\|g')"; }

start_flash() {
  focus
  DISPLAY="$DISP" xdotool mousemove "$START_X" "$START_Y" click 1
  say "Start pressed — watch the log; a full BL+AP+CSC takes ~13 min at 2-3 MB/s"
}

shot() {
  local out="${1:-/tmp/netodin-shot.png}"
  DISPLAY="$DISP" import -window root "$out" && say "wrote $out"
}

stop() {
  pkill -f 'NetOdin3\.exe' 2>/dev/null
  if [ -f "$XVFB_PID" ]; then kill "$(cat "$XVFB_PID")" 2>/dev/null; rm -f "$XVFB_PID"; fi
  sleep 1
  say stopped
}

case "${1:-start}" in
  start)       start ;;
  slot)        slot "${2:-}" "${3:-}" ;;
  start-flash) start_flash ;;
  shot)        shot "${2:-}" ;;
  stop)        stop ;;
  *) say "usage: $0 [start|slot BL|AP|CSC <file>|start-flash|shot|stop]"; exit 2 ;;
esac
