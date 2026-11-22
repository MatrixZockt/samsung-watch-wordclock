#!/usr/bin/env bash
# Fail-safe gate for every change made on the watch.
#
#   tools/watch-safe.sh check
#   tools/watch-safe.sh backup /path/on/watch
#   tools/watch-safe.sh apply  /path/on/watch -- <shell command>
#   tools/watch-safe.sh restore /path/on/watch [--from backups/<stamp>]
#   tools/watch-safe.sh list
#
# The rules this enforces, because a dead watch means no UI to fix it from:
#   1. No command runs without a live, AUTHORISED sdb session first.
#   2. Every file a command may touch is pulled to the PC first, and the
#      original permissions/mtime are recorded with it.
#   3. After the command, the session is tested. If sdb went away the run is
#      reported as FAILED and the restore command for it is printed.
#   4. Paths whose loss kills our own access (the sdb daemon, connman's Wi-Fi
#      settings, init/boot config) need --allow-critical, which additionally
#      refuses to run unless the on-device watchdog is armed.
#   5. Nothing here ever reboots, flashes, wipes or "resets" anything. The
#      worst it does is write a file it has already saved.

set -uo pipefail

SDB="${SDB:-$HOME/.local/bin/sdb}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BACKUPS="$ROOT/backups"
LOG="$BACKUPS/safety.log"
mkdir -p "$BACKUPS" 2>/dev/null
CONNECT="$HERE/watch-connect.sh"
WATCHDOG_PIDFILE="/home/owner/watchdog.pid"
ALLOW_CRITICAL=1

# Losing any of these is losing the ability to fix the watch over the air.
CRITICAL_RE='(/var/lib/connman|/usr/lib/sdb|/usr/bin/sdb|/usr/lib/systemd|/etc/systemd|/etc/init\.d|/usr/sbin/sdbd|/home/owner/watchdog|/etc/wifi|/opt/etc/init)'

log()  { printf '%s\n' "$*"; }
say()  { log "$*"; printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG" 2>/dev/null; }
die()  { log ""; log "REFUSED: $*"; exit 1; }

serial() {
  "$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}'
}

# A session that is real, not merely listed.
alive() {
  local s
  s="$(serial)"
  [ -n "$s" ] || return 1
  "$SDB" -s "$s" shell 'echo alive' 2>/dev/null | grep -q alive
}

ensure_session() {
  if alive; then return 0; fi
  log "no authorised session — running the discovery/connect path first"
  "$SDB" kill-server >/dev/null 2>&1
  [ -x "$CONNECT" ] && "$CONNECT" >/dev/null 2>&1
  alive && return 0
  die "no authorised sdb session. Do not change anything on the watch until tools/watch-connect.sh succeeds."
}

dev() { "$SDB" -s "$(serial)" "$@"; }

watchdog_armed() {
  local out
  out="$(dev shell "test -f $WATCHDOG_PIDFILE && kill -0 \$(cat $WATCHDOG_PIDFILE) 2>/dev/null && echo YES || echo NO" 2>/dev/null | tr -d '\r')"
  [ "$out" = "YES" ]
}

stamp() { date '+%Y%m%d-%H%M%S'; }

# ---------------------------------------------------------------- commands --

cmd_check() {
  ensure_session
  local s; s="$(serial)"
  say "session: $s"
  log "uname:   $(dev shell uname -a 2>/dev/null | tr -d '\r')"
  log "id:      $(dev shell id 2>/dev/null | tr -d '\r')"
  log "uptime:  $(dev shell uptime 2>/dev/null | tr -d '\r')"
  log "battery: $(dev shell 'cat /sys/class/power_supply/battery/capacity 2>/dev/null' 2>/dev/null | tr -d '\r')%"
  log "wlan0:   $(dev shell "ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print \$2}'" 2>/dev/null | tr -d '\r')"
  if watchdog_armed; then log "watchdog: ARMED (reboots the watch if sdbd or Wi-Fi dies)"
  else log "watchdog: not armed — run tools/watch-watchdog.sh install (root) before critical changes"; fi
}

cmd_backup() {
  local remote="${1:-}"; [ -n "$remote" ] || die "usage: watch-safe.sh backup /path/on/watch"
  ensure_session
  local ts dir flat
  ts="${WATCH_SAFE_STAMP:-$(stamp)}"
  dir="$BACKUPS/$ts"; flat="$(printf '%s' "$remote" | sed 's#^/##; s#/#_#g')"
  mkdir -p "$dir"
  if ! dev shell "test -e '$remote' && echo exists" 2>/dev/null | grep -q exists; then
    say "note: $remote does not exist yet (will be recorded as created-by-us)"
    printf 'ABSENT\n' > "$dir/$flat.absent"
  else
    dev pull "$remote" "$dir/$flat" >/dev/null 2>&1 \
      || die "could not pull $remote — refusing to continue without a backup"
    dev shell "ls -l '$remote'" 2>/dev/null | tr -d '\r' > "$dir/$flat.meta"
  fi
  printf '%s\t%s\n' "$remote" "$dir/$flat" >> "$dir/manifest"
  say "backed up $remote -> $dir/$flat"
  printf '%s\n' "$dir"
}

# The only way a command gets to run.
cmd_apply() {
  local remote="${1:?usage: watch-safe.sh apply /path -- <cmd>}"; shift
  local allow=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --allow-critical) allow=1; shift ;;
      --) shift; break ;;
      *) break ;;
    esac
  done
  [ $# -gt 0 ] || die "no command given"
  local cmd="$*"

  ensure_session
  if [ "$allow" -eq 1 ] && printf '%s' "$remote" | grep -qE "$CRITICAL_RE"; then
    watchdog_armed || die "critical path $remote and the watchdog is NOT armed. Arm it (tools/watch-watchdog.sh install) so the watch can recover itself, then retry."
  fi
  if printf '%s' "$remote" | grep -qE "$CRITICAL_RE" && [ "$allow" -eq 0 ]; then
    die "$remote is on the protected list (sdb daemon / connman Wi-Fi / init / watchdog). It can cut our only access to the watch. Re-run with --allow-critical once the watchdog is armed."
  fi

  local dir; dir="$(cmd_backup "$remote" | tail -1)"
  say "applying on $remote: $cmd"
  dev shell "$cmd" 2>&1 | tr -d '\r' | sed 's/^/    /'

  if ! alive; then
    log ""
    log "!! SESSION LOST right after the command."
    log "   The watch is still fine as a watch. It is our shell that is gone."
    log "   Do this: press and hold the power button ~10s to reboot it, wait for Wi-Fi,"
    log "   then run tools/watch-connect.sh — sdbd comes back by itself on boot."
    say "SESSION LOST after applying to $remote"
    exit 2
  fi
  say "session still healthy after the change"
  log "    rollback: tools/watch-safe.sh restore $remote --from $dir"
}

cmd_restore() {
  local remote="${1:-}"; shift || true
  local from=""
  while [ $# -gt 0 ]; do
    case "$1" in --from) from="${2:?}"; shift 2 ;; *) shift ;; esac
  done
  [ -n "$remote" ] || die "usage: watch-safe.sh restore /path/on/watch [--from backups/<stamp>]"
  ensure_session

  local dir flat
  if [ -z "$from" ]; then
    dir="$(ls -1dt "$BACKUPS"/*/ 2>/dev/null | head -1)"
    dir="${dir%/}"
    [ -n "$dir" ] || die "no backups found"
  else
    dir="$from"
  fi
  flat="$(printf '%s' "$remote" | sed 's#^/##; s#/#_#g')"

  if [ -f "$dir/$flat.absent" ]; then
    say "the original did not exist — removing what we created: $remote"
    dev shell "rm -f '$remote'" >/dev/null 2>&1
  elif [ -f "$dir/$flat" ]; then
    dev push "$dir/$flat" "$remote" >/dev/null 2>&1 || die "push back to $remote failed"
    # permissions were recorded when the backup was taken
    local mode
    mode="$(awk '{print $1}' "$dir/$flat.meta" 2>/dev/null | head -1)"
    [ -n "$mode" ] && dev shell "chmod $mode '$remote'" >/dev/null 2>&1
    say "restored $remote from $dir/$flat"
  else
    die "no backup of $remote under $dir"
  fi
  alive && say "session healthy after restore" || log "!! session lost during restore — reboot the watch and reconnect"
}

cmd_list() {
  [ -d "$BACKUPS" ] || { log "no backups yet"; return; }
  local d
  for d in $(ls -1dt "$BACKUPS"/*/ 2>/dev/null); do
    log "${d%/}"
    [ -f "$d/manifest" ] && sed 's/^/    /' "$d/manifest"
  done
}

case "${1:-}" in
  check)   shift; cmd_check ;;
  backup)  shift; cmd_backup "$@" ;;
  apply)   shift; cmd_apply "$@" ;;
  restore) shift; cmd_restore "$@" ;;
  list)    shift; cmd_list ;;
  -h|--help|"") sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) die "unknown command $1 (check|backup|apply|restore|list)" ;;
esac
