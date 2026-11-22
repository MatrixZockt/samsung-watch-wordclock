#!/usr/bin/env bash
# Watch faces from tizen-archive.com onto the watch, in one command.
#
#   tools/install-face.sh list [words]        # search installable watch faces
#   tools/install-face.sh info  <packageId>   # what it is, whether it installs
#   tools/install-face.sh install <packageId> # download, verify, push, install
#   tools/install-face.sh remove <packageId>
#
# Why this exists: the Galaxy Store for Tizen is gone, and `sdb install` returns
# -27 for store-signed packages. They install only through pkgcmd -w, which is
# what this wraps. Every download is checked against the archive's SHA-256
# before it goes anywhere near the watch, and the temporary file on the watch is
# deleted afterwards.
#
# Nothing here needs root, and nothing here touches system files: installing and
# removing an app is reversible with `remove <packageId>`.

set -uo pipefail

SDB="${SDB:-$HOME/.local/bin/sdb}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CACHE="$ROOT/tmp/faces"
MCP="https://mcp.tizen-archive.com/mcp"
REMOTE_DIR="/opt/usr/media"

log()  { printf '%s\n' "$*"; }
die()  { log ""; log "FAILED: $*"; exit 1; }

serial() { "$SDB" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}'; }
dev()    { "$SDB" -s "$(serial)" "$@"; }

need_session() {
  [ -n "$(serial)" ] || {
    log "no authorised session — run tools/watch-connect.sh first"
    exit 1
  }
}

mcp() {
  local tool="$1" args="$2"
  curl -s --max-time 30 "$MCP" \
    -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"$tool\",\"arguments\":$args}}"
}

# MCP wraps its answer as result.content[0].text containing JSON. Unwrap it.
unwrap() {
  python3 -c '
import sys, json
d = json.load(sys.stdin)
if "error" in d:
    print(json.dumps({"error": d["error"]})); sys.exit(0)
r = d.get("result", {})
c = r.get("content")
if isinstance(c, list) and c and "text" in c[0]:
    print(c[0]["text"])
else:
    print(json.dumps(r))
'
}

cmd_list() {
  local q="${1:-}" args
  if [ -n "$q" ]; then
    args="{\"kind\":\"watchface\",\"installable\":true,\"page\":1,\"q\":$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$q")}"
  else
    args='{"kind":"watchface","installable":true,"page":1}'
  fi
  mcp search_packages "$args" | unwrap | python3 -c '
import sys, json
d = json.load(sys.stdin)
items = d.get("packages") or d.get("items") or (d if isinstance(d, list) else [])
if not items:
    print("nothing found"); sys.exit()
for p in items:
    print("%-38s %-9s %s" % (str(p.get("packageId"))[:38], p.get("version") or p.get("latestVersion") or "", p.get("name") or ""))
print("-- %d shown --" % len(items))
'
}

cmd_info() {
  local id="${1:?usage: install-face.sh info <packageId>}"
  local pkg ver
  pkg="$(mcp get_package "{\"packageId\":\"$id\"}" | unwrap)"
  ver="$(printf '%s' "$pkg" | python3 -c 'import sys,json;d=json.load(sys.stdin);print((d.get("versions") or [{}])[0].get("version",""))')"
  [ -n "$ver" ] || die "no version found for $id"
  printf '%s' "$pkg" | python3 -c '
import sys, json
d = json.load(sys.stdin)
print("name:      ", d.get("name") or d.get("packageId"))
print("package:   ", d.get("packageId"))
print("kind:      ", d.get("kind"))
print("latest:    ", (d.get("versions") or [{}])[0].get("version"))
print("url:       https://tizen-archive.com/packages/%s" % d.get("packageId"))
'
  # the build details (size, verdict, hash) only exist on the version record
  mcp get_version "{\"packageId\":\"$id\",\"version\":\"$ver\"}" | unwrap | python3 -c '
import sys, json
d = json.load(sys.stdin)
b = (d.get("builds") or [{}])[0]
f = (b.get("files") or [{}])[0]
print("type:      ", d.get("type"))
print("size:      ", f.get("size"), "bytes")
print("verdict:   ", b.get("verdict"), "(%s)" % b.get("verdictReason"))
print("methods:   ", ", ".join(b.get("installMethods") or []))
print("sha256:    ", f.get("sha256"))
if b.get("verdict") != "installable":
    print("note:      cannot be installed as-is")
'
}

cmd_install() {
  local id="${1:?usage: install-face.sh install <packageId>}"
  need_session
  local meta type sha size name ver
  meta="$(mcp get_package "{\"packageId\":\"$id\"}" | unwrap)"
  ver="$(printf '%s' "$meta" | python3 -c 'import sys,json;d=json.load(sys.stdin);print((d.get("versions") or [{}])[0].get("version",""))')"
  [ -n "$ver" ] || die "no version found for $id"
  meta="$(mcp get_version "{\"packageId\":\"$id\",\"version\":\"$ver\"}" | unwrap)"

  read -r type sha size name <<EOF
$(printf '%s' "$meta" | python3 -c '
import sys, json
d = json.load(sys.stdin)
b = (d.get("builds") or [{}])[0]
f = (b.get("files") or [{}])[0]
if b.get("verdict") != "installable":
    sys.stderr.write("not installable: %s (%s)\n" % (b.get("verdict"), b.get("verdictReason")))
    sys.exit(3)
print(d.get("type","tpk"), f.get("sha256",""), f.get("size",""), (d.get("name") or d.get("packageId","")).replace(" ","_"))
')
EOF
  [ -n "${sha:-}" ] || die "could not resolve a downloadable file for $id (or it is not installable)"
  log "package:   $id ($name $ver)"
  log "type:      $type, $size bytes"
  log "fetching…"

  mkdir -p "$CACHE"
  local file="$CACHE/${name}-${ver}.${type}"
  curl -fsSL --max-time 300 -o "$file" "https://tizen-archive.com/api/artifacts/$sha/download" \
    || die "download failed"

  local got; got="$(sha256sum "$file" | awk '{print $1}')"
  [ "$got" = "$sha" ] || { rm -f "$file"; die "SHA-256 mismatch — refusing to install (got $got)"; }
  log "checksum:  OK"

  local remote="$REMOTE_DIR/.face_tmp.${type}"
  dev push "$file" "$remote" >/dev/null 2>&1 || die "push to the watch failed"
  log "installing…"
  dev shell "pkgcmd -i -t $type -p $remote -w" 2>&1 | tr -d '\r' | tail -2
  dev shell "rm -f $remote" >/dev/null 2>&1

  local count
  count="$(dev shell "pkgcmd -l 2>/dev/null | grep -c '$id'" 2>/dev/null | tr -d '\r')"
  if [ "${count:-0}" != "0" ]; then
    log "installed: $id"
    log "open it on the watch: Settings → Watch faces → (it is listed there), or long-press the current face and swipe."
  else
    die "pkgcmd reported nothing; check on the watch whether '$name' appears"
  fi
}

cmd_remove() {
  local id="${1:?usage: install-face.sh remove <packageId>}"
  need_session
  dev shell "pkgcmd -u -n $id" 2>&1 | tr -d '\r' | tail -2
  # The package manager uninstalls asynchronously: poll instead of checking once.
  local i count
  for i in $(seq 1 15); do
    count="$(dev shell "pkgcmd -l 2>/dev/null | grep -c '$id'" 2>/dev/null | tr -d '\r')"
    [ "${count:-1}" = "0" ] && { log "removed: $id"; return 0; }
    sleep 1
  done
  die "still listed after uninstall"
}

case "${1:-}" in
  list)    shift; cmd_list "${1:-}" ;;
  info)    shift; cmd_info "${1:-}" ;;
  install) shift; cmd_install "${1:-}" ;;
  remove)  shift; cmd_remove "${1:-}" ;;
  -h|--help|"") sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  *) die "unknown command $1 (list|info|install|remove)" ;;
esac
